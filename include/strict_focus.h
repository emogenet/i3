/*
 * vim:ts=4:sw=4:expandtab
 *
 * i3 - an improved tiling window manager
 * © 2009 Michael Stapelberg and contributors (see also: LICENSE)
 *
 * strict_focus.h: Pointer-owned focus, independent of the legacy focus policy.
 */
#pragma once

/* Reconcile only at a completed command/event boundary, never from con_focus()
 * or tree_render(): those also run in the middle of tree mutations. */
void strict_focus_reconcile(void);

/* Modal move/resize loops own input until their final geometry is committed. */
void strict_focus_suspend(bool suspend);

/* Root substructure events can remain queued when strict mode is disabled. */
bool strict_focus_observes_root(void);

/* WM_TAKE_FOCUS needs a real server timestamp, obtained asynchronously. */
bool strict_focus_take_focus(xcb_window_t window);
void strict_focus_property_notify(xcb_property_notify_event_t *event);

/* Observe crossings of native popups whose input does not reach the root. */
void strict_focus_handle_event(int type, xcb_generic_event_t *event);
