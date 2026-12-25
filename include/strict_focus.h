/*
 * vim:ts=4:sw=4:expandtab
 *
 * i3 - an improved tiling window manager
 * © 2009 Michael Stapelberg and contributors (see also: LICENSE)
 *
 * strict_focus.h: Pointer-owned focus, independent of the legacy focus policy.
 */
#pragma once

/**
 * Reconcile only at a completed command/event boundary, never from con_focus()
 * or tree_render(): those also run in the middle of tree mutations.
 *
 */
void strict_focus_reconcile(void);

/**
 * At an event boundary, reuse verified focus only for unchanged-client motion.
 * Empty batches and explicit reconciliation calls always perform a full check.
 *
 */
void strict_focus_reconcile_events(void);

/**
 * Discard verified motion state before changing the scene, focus or event masks.
 *
 */
void strict_focus_invalidate(void);

/**
 * Suspend or resume reconciliation while a modal move/resize loop owns input.
 * Resume after the final geometry is committed.
 *
 */
void strict_focus_suspend(bool suspend);

/**
 * Return whether strict mode has ever subscribed to root substructure events.
 * These events can remain queued after strict mode is disabled.
 *
 */
bool strict_focus_observes_root(void);

/**
 * Send WM_TAKE_FOCUS using a fresh server timestamp. Return false while that
 * timestamp is being obtained asynchronously.
 *
 */
bool strict_focus_take_focus(xcb_window_t window);

/**
 * Record the timestamp of the private property change used for WM_TAKE_FOCUS.
 *
 */
void strict_focus_property_notify(xcb_property_notify_event_t *event);

/**
 * Track native popups whose crossing events do not reach the root window.
 *
 */
void strict_focus_handle_event(int type, xcb_generic_event_t *event);
