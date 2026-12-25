/*
 * vim:ts=4:sw=4:expandtab
 *
 * i3 - an improved tiling window manager
 * © 2009 Michael Stapelberg and contributors (see also: LICENSE)
 *
 * strict_focus.c: Resolve focus from the actual, completed X11 scene.
 */
#include "all.h"
#include <string.h>

static bool suspended;
static bool watching_substructure;
static bool observed_substructure;
static xcb_window_t take_focus_window;
static xcb_timestamp_t take_focus_time;
static uint32_t take_focus_sequence;
static xcb_window_t requested_window;
static xcb_window_t requested_from;
static xcb_window_t motion_frame;
static xcb_window_t motion_client;
static bool motion_seen;

void strict_focus_invalidate(void) {
    motion_frame = motion_client = XCB_NONE;
    motion_seen = false;
}

static bool motion_target_matches(void) {
    return config.strict_focus_follows_mouse && !suspended && motion_frame != XCB_NONE &&
           focused != NULL && focused->mapped && focused->frame.id == motion_frame &&
           focused->window != NULL && focused->window->id == motion_client &&
           focused_id == motion_client;
}

void strict_focus_reconcile_events(void) {
    if (motion_seen && motion_target_matches()) {
        motion_seen = false;
        return;
    }
    strict_focus_reconcile();
}

typedef struct popup_watch {
    xcb_window_t window;
    uint32_t old_mask;
    SLIST_ENTRY(popup_watch) watches;
} popup_watch;
static SLIST_HEAD(popup_watches, popup_watch) popup_watches = SLIST_HEAD_INITIALIZER(popup_watches);

static void watch_popup(xcb_window_t window) {
    if (window == ewmh_window || con_by_frame_id(window) != NULL) {
        return;
    }
    popup_watch *watch;
    SLIST_FOREACH (watch, &popup_watches, watches) {
        if (watch->window == window) {
            return;
        }
    }
    xcb_get_window_attributes_reply_t *attrs = xcb_get_window_attributes_reply(conn, xcb_get_window_attributes(conn, window), NULL);
    if (attrs == NULL) {
        return;
    }
    if (attrs->override_redirect) {
        watch = scalloc(1, sizeof(popup_watch));
        watch->window = window;
        watch->old_mask = attrs->your_event_mask;
        SLIST_INSERT_HEAD(&popup_watches, watch, watches);
        uint32_t mask = watch->old_mask | XCB_EVENT_MASK_ENTER_WINDOW | XCB_EVENT_MASK_LEAVE_WINDOW |
                        XCB_EVENT_MASK_POINTER_MOTION | XCB_EVENT_MASK_FOCUS_CHANGE | XCB_EVENT_MASK_PROPERTY_CHANGE;
        xcb_change_window_attributes(conn, window, XCB_CW_EVENT_MASK, &mask);
    }
    free(attrs);
}

void strict_focus_handle_event(int type, xcb_generic_event_t *event) {
    /* Classify before legacy filtering, including ignored crossings, focus
     * notifications and extension events. Never trust synthetic motion or a
     * frame alone: titles can share a frame, and grabs can redirect input. */
    xcb_motion_notify_event_t *motion = (xcb_motion_notify_event_t *)event;
    if (type == XCB_MOTION_NOTIFY && !(event->response_type & 0x80) &&
        motion_target_matches() && motion->same_screen && motion->root == root &&
        motion->event == motion_frame && motion->child == motion_client &&
        !(motion->state & (XCB_BUTTON_MASK_1 | XCB_BUTTON_MASK_2 | XCB_BUTTON_MASK_3 |
                           XCB_BUTTON_MASK_4 | XCB_BUTTON_MASK_5))) {
        motion_seen = true;
    } else {
        strict_focus_invalidate();
    }

    if (type == XCB_MAP_NOTIFY && config.strict_focus_follows_mouse) {
        xcb_map_notify_event_t *map = (xcb_map_notify_event_t *)event;
        if (map->event == root && map->override_redirect) {
            watch_popup(map->window);
        }
    } else if (type == XCB_DESTROY_NOTIFY) {
        popup_watch *watch;
        SLIST_FOREACH (watch, &popup_watches, watches) {
            if (watch->window == ((xcb_destroy_notify_event_t *)event)->window) {
                SLIST_REMOVE(&popup_watches, watch, popup_watch, watches);
                free(watch);
                break;
            }
        }
    }
}

/* An input timestamp can be older than a client's last SetInputFocus, and
 * CurrentTime is not valid in WM_TAKE_FOCUS. Changing a private property gives
 * us a fresh server timestamp without waiting for events inside tree mutation. */
bool strict_focus_take_focus(xcb_window_t window) {
    if (take_focus_window != window) {
        take_focus_window = window;
        take_focus_time = XCB_CURRENT_TIME;
        take_focus_sequence = xcb_change_property(conn, XCB_PROP_MODE_REPLACE,
                                                  root, A_I3_SYNC, XCB_ATOM_WINDOW,
                                                  32, 1, &window)
                                  .sequence;
        return false;
    }
    if (take_focus_time == XCB_CURRENT_TIME) {
        return false;
    }
    send_take_focus(window, take_focus_time);
    return true;
}

void strict_focus_property_notify(xcb_property_notify_event_t *event) {
    if (take_focus_window != XCB_NONE && event->window == root &&
        event->atom == A_I3_SYNC && event->sequence == (uint16_t)take_focus_sequence) {
        take_focus_time = event->time;
    }
}

bool strict_focus_observes_root(void) {
    return observed_substructure;
}

void strict_focus_suspend(bool suspend) {
    strict_focus_invalidate();
    suspended = suspend;
}

/* Some toolkits keep keyboard focus on the main window while a separate
 * override-redirect menu handles the pointer, without setting WM_TRANSIENT_FOR.
 * Such a menu is not bare desktop. Never guess its owner from the window below.
 * Check the live window even if its MapNotify is still in the event queue. */
static bool strict_focus_is_menu(xcb_window_t window) {
    static const char *const names[] = {
        "_NET_WM_WINDOW_TYPE",
        "_NET_WM_WINDOW_TYPE_MENU",
        "_NET_WM_WINDOW_TYPE_POPUP_MENU",
        "_NET_WM_WINDOW_TYPE_DROPDOWN_MENU",
    };
    static xcb_atom_t atoms[sizeof(names) / sizeof(names[0])];

    /* Resolve these once, including menu types not used by the normal policy. */
    for (size_t i = 0; i < sizeof(names) / sizeof(names[0]); i++) {
        if (atoms[i] != XCB_ATOM_NONE) {
            continue;
        }
        xcb_intern_atom_reply_t *atom = xcb_intern_atom_reply(
            conn, xcb_intern_atom(conn, false, strlen(names[i]), names[i]), NULL);
        if (atom == NULL) {
            return false;
        }
        atoms[i] = atom->atom;
        free(atom);
    }

    xcb_get_window_attributes_cookie_t attrs_cookie = xcb_get_window_attributes(conn, window);
    xcb_get_property_cookie_t type_cookie = xcb_get_property(
        conn, false, window, atoms[0], XCB_ATOM_ATOM, 0, 32);
    xcb_get_window_attributes_reply_t *attrs = xcb_get_window_attributes_reply(conn, attrs_cookie, NULL);
    xcb_get_property_reply_t *prop = xcb_get_property_reply(conn, type_cookie, NULL);
    bool menu = false;
    if (attrs != NULL && attrs->override_redirect && prop != NULL &&
        prop->type == XCB_ATOM_ATOM && prop->format == 32) {
        const xcb_atom_t *types = xcb_get_property_value(prop);
        for (uint32_t i = 0; i < prop->value_len; i++) {
            if (types[i] == atoms[1] || types[i] == atoms[2] || types[i] == atoms[3]) {
                menu = true;
                break;
            }
        }
    }
    free(prop);
    free(attrs);
    return menu;
}

/* QueryPointer lets the server perform the hit test, including stacking and
 * input shapes. Testing rectangles in the tree would also find obscured windows
 * and windows on hidden workspaces. Only decorations need an i3-side hit test. */
static Con *pointer_target(xcb_query_pointer_reply_t *pointer) {
    Con *con = con_by_frame_id(pointer->child);
    if (con != NULL && con->parent->type != CT_DOCKAREA) {
        if (con->layout == L_TABBED || con->layout == L_STACKED) {
            Con *child;
            TAILQ_FOREACH (child, &con->nodes_head, nodes) {
                if (rect_contains(child->deco_rect,
                                  pointer->root_x - con->rect.x,
                                  pointer->root_y - con->rect.y)) {
                    /* A title represents this child, even when it is a group.
                     * Do not substitute a remembered sibling or descendant. */
                    return child;
                }
            }
        }
        return con;
    }

    /* Override-redirect popups are not managed by i3. Their transient owner
     * identifies the application whose menu is under the pointer. The toolkit
     * may keep X focus on that owner while routing keys to the popup itself. */
    xcb_window_t popup = pointer->child;
    for (int depth = 0; popup != XCB_NONE && popup != root && depth < 32; depth++) {
        xcb_window_t owner;
        if (!xcb_icccm_get_wm_transient_for_reply(conn, xcb_icccm_get_wm_transient_for(conn, popup), &owner, NULL)) {
            break;
        }
        con = con_by_window_id(owner);
        if (con != NULL && con->mapped && con->parent->type != CT_DOCKAREA) {
            return con;
        }
        if (popup == owner) {
            break;
        }
        popup = owner;
    }

    /* A NULL target tells strict_focus_reconcile() to leave both i3 and
     * X input focus alone. Unmap or pointer motion triggers a fresh query. */
    if (pointer->child != XCB_NONE && con_by_frame_id(pointer->child) == NULL &&
        strict_focus_is_menu(pointer->child)) {
        return NULL;
    }

    /* Bare desktop and docks have no application to focus. Keep the workspace
     * under the pointer current without selecting one of its remembered windows. */
    Output *output = get_output_containing(pointer->root_x, pointer->root_y);
    if (output != NULL && output->con != NULL) {
        Con *ws;
        TAILQ_FOREACH (ws, &output_get_content(output->con)->nodes_head, nodes) {
            if (workspace_is_visible(ws)) {
                return ws;
            }
        }
    }
    /* RandR can temporarily leave part of the root framebuffer outside every
     * active output. There is still no application under the pointer there. */
    return con_get_workspace(focused);
}

/* Toolkits can focus a child of their managed top-level window. Preserve that
 * child focus rather than repeatedly forcing focus back to the top level. */
static bool focus_belongs_to(xcb_window_t actual, xcb_window_t wanted) {
    for (int depth = 0; depth < 64 && actual != XCB_NONE && actual != root; depth++) {
        if (actual == wanted) {
            return true;
        }
        xcb_query_tree_reply_t *reply = xcb_query_tree_reply(conn, xcb_query_tree(conn, actual), NULL);
        if (reply == NULL) {
            return false;
        }
        actual = reply->parent;
        free(reply);
    }
    return false;
}

void strict_focus_reconcile(void) {
    /* Commands, empty batches and local mutations must not reuse motion state. */
    strict_focus_invalidate();
    if (suspended) {
        return;
    }

    /* Override-redirect windows (menus, tooltips, etc.) can appear/disappear
     * without a MapRequest. Observe these changes too, including after reload. */
    if (watching_substructure != config.strict_focus_follows_mouse) {
        watching_substructure = config.strict_focus_follows_mouse;
        observed_substructure |= watching_substructure;
        uint32_t mask = ROOT_EVENT_MASK |
                        (watching_substructure ? XCB_EVENT_MASK_SUBSTRUCTURE_NOTIFY : 0);
        xcb_change_window_attributes(conn, root, XCB_CW_EVENT_MASK, &mask);
        if (watching_substructure) {
            xcb_query_tree_reply_t *tree = xcb_query_tree_reply(conn, xcb_query_tree(conn, root), NULL);
            if (tree != NULL) {
                xcb_window_t *children = xcb_query_tree_children(tree);
                for (int i = 0; i < xcb_query_tree_children_length(tree); i++) {
                    watch_popup(children[i]);
                }
                free(tree);
            }
        } else {
            while (!SLIST_EMPTY(&popup_watches)) {
                popup_watch *watch = SLIST_FIRST(&popup_watches);
                /* A DestroyNotify can still be queued for this window. */
                free(xcb_request_check(conn, xcb_change_window_attributes_checked(conn, watch->window,
                                                                                  XCB_CW_EVENT_MASK, &watch->old_mask)));
                SLIST_REMOVE_HEAD(&popup_watches, watches);
                free(watch);
            }
        }
    }
    if (!config.strict_focus_follows_mouse) {
        take_focus_window = requested_window = XCB_NONE;
        return;
    }

    /* Selecting a tab can change which windows are visible. Re-query after
     * rendering it; never decide from geometry which has not reached X11 yet.
     * Bound work if the pointer/desktop keeps moving while we query. Generated
     * X events will cause another reconciliation at the next event boundary. */
    for (int attempt = 0; attempt < 16; attempt++) {
        xcb_query_pointer_reply_t *pointer = xcb_query_pointer_reply(conn, xcb_query_pointer(conn, root), NULL);
        if (pointer == NULL || !pointer->same_screen) {
            free(pointer);
            return;
        }

        Con *target = pointer_target(pointer);
        xcb_window_t under_pointer = pointer->child;
        free(pointer);
        if (target == NULL) {
            return;
        }

        /* A toolkit popup may hold keyboard focus in an unmanaged child. Its
         * focus/grab belongs to the application, not to an obscured i3 frame. */
        xcb_get_input_focus_reply_t *input = xcb_get_input_focus_reply(conn, xcb_get_input_focus(conn), NULL);
        if (input == NULL) {
            return;
        }
        xcb_window_t actual = input->focus;
        free(input);
        bool popup_has_focus = under_pointer != XCB_NONE && con_by_frame_id(under_pointer) == NULL &&
                               focus_belongs_to(actual, under_pointer);

        if (focused != target) {
            Con *old_ws = con_get_workspace(focused);
            Con *new_ws = con_get_workspace(target);
            con_focus(target);
            if (old_ws != new_ws) {
                ipc_send_workspace_event("focus", new_ws, old_ws);
                ewmh_update_current_desktop();
            }
            /* Do not raise floating windows: that would change what is under
             * the pointer as a side effect of merely focusing it. */
            tree_render();
            continue;
        }

        xcb_window_t wanted = target->window != NULL ? target->window->id : (target->mapped ? target->frame.id : ewmh_window);
        bool accepts_via_protocol = target->window != NULL &&
                                    target->window->needs_take_focus &&
                                    target->window->doesnt_accept_focus;
        bool owns_focus = popup_has_focus || focus_belongs_to(actual, wanted);
        if (accepts_via_protocol && !owns_focus && actual != ewmh_window) {
            /* Do not leave an unrelated application receiving keys while the
             * hovered client is deciding whether to accept WM_TAKE_FOCUS. */
            xcb_set_input_focus(conn, XCB_INPUT_FOCUS_POINTER_ROOT, ewmh_window, XCB_CURRENT_TIME);
            actual = ewmh_window;
        }
        if (requested_window != wanted || requested_from != actual || owns_focus) {
            requested_window = take_focus_window = XCB_NONE;
        }
        if (!owns_focus) {
            if (accepts_via_protocol) {
                if (requested_window == wanted && focused_id == wanted) {
                    /* The client has not acted on WM_TAKE_FOCUS yet. Do not
                     * generate a request/PropertyNotify feedback loop. */
                    return;
                }
                requested_window = wanted;
                requested_from = actual;
            }
            focused_id = XCB_NONE;
        }
        x_push_focus(owns_focus);
        xcb_flush(conn);
        /* Arm only after observing actual focus, not merely requesting it.
         * Exclude popups, protocol handshakes, child focus and shaped clients.
         * Any events read while querying will invalidate this on dispatch. */
        if (owns_focus && actual == wanted && under_pointer == target->frame.id &&
            target->mapped && target->window != NULL && !accepts_via_protocol &&
            !target->window->shaped && !target->window->input_shaped && focused_id == wanted) {
            motion_frame = target->frame.id;
            motion_client = wanted;
        }
        return;
    }
}
