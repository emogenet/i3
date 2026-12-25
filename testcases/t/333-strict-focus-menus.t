#!perl
# vim:ts=4:sw=4:expandtab
#
# Reproduce the X11 arrangement used by Chromium's application menu.
# The menu overlaps a different client. Falling back to either the workspace
# or the obscured client would make the application lose keyboard focus.
use i3test i3_config => <<'CONFIG';
font -misc-fixed-medium-r-normal--13-120-75-75-C-70-iso10646-1
fake-outputs 1000x700+0+0
focus_follows_mouse yes
strict-focus-follows-mouse yes
CONFIG
use Time::HiRes qw(time);
# X11::XCB 0.19 does not export this core X11 event constant.
use constant FOCUS_OUT => 10;

my $other = X11::XCB::Connection->new;
my $ws = fresh_workspace;
$x->root->warp_pointer(470, 200);
sync_with_i3;
my $app = open_window(event_mask => [qw(structure_notify focus_change)]);
my $neighbor = open_window;

sub popup {
    my ($type, $rect, $owner) = @_;
    my $win = open_window(
        override_redirect => 1,
        window_type => $x->atom(name => "_NET_WM_WINDOW_TYPE_$type"),
        rect => $rect,
        dont_map => 1,
    );
    $win->transient_for($owner) if defined $owner;
    $win->map;
    wait_for_map($win);
    sync_with_i3;
    return $win;
}

sub grab {
    my ($connection, $window) = @_;
    # No owner events, PointerMotionMask, asynchronous pointer and keyboard,
    # no confinement or custom cursor, CurrentTime.
    my $req = $connection->grab_pointer(0, $window, 1 << 6, 1, 1, 0, 0, 0);
    return $connection->grab_pointer_reply($req->{sequence})->{status};
}

sub check_focus {
    my ($client, $where) = @_;
    is($other->input_focus, $client->id, "X input focus $where");
    my @focused = grep { $_->{focused} } @{get_ws($ws)->{nodes}};
    is_deeply([map { $_->{window} } @focused], [$client->id], "i3 focus $where");
}

sub enter_menu {
    my ($menu, $where) = @_;
    $x->root->warp_pointer(550, 300);

    # A toolkit can dismiss a menu even on a momentary FocusOut. Inspect
    # events through the sync reply instead of sampling only the final state.
    my $nonce = sync_with_i3(dont_wait_for_event => 1);
    my $lost = 0;
    wait_for_event 4, sub {
        my ($event) = @_;
        if ($event->{response_type} == FOCUS_OUT && $event->{event} == $app->id) {
            $lost++;
        }
        return 0 unless $event->{response_type} == (X11::XCB::CLIENT_MESSAGE | 0x80);
        my (undef, $reply) = unpack 'LL', $event->{data};
        return $reply == $nonce;
    };
    my $pos = $x->query_pointer_reply($x->query_pointer($x->get_root_window)->{sequence});
    is($pos->{child}, $menu->id, "pointer actually entered $where");
    is($lost, 0, "no transient FocusOut entering $where");
    check_focus($app, "stays on application inside $where");
}

for my $type (qw(MENU POPUP_MENU DROPDOWN_MENU)) {
    $x->root->warp_pointer(470, 200);
    sync_with_i3;
    check_focus($app, 'before opening menu');
    my $menu = popup($type, [420, 230, 240, 200]);
    my $owner = $x->get_property(0, $menu->id, $x->atom(name => 'WM_TRANSIENT_FOR')->id,
                                  0, 0, 1);
    is($x->get_property_reply($owner->{sequence})->{type}, 0, "$type has no owner hint");

    check_focus($app, "after mapping $type");

    # Exercise MENU with a real application grab, and the other two without.
    if ($type eq 'MENU') {
        is(grab($x, $menu->id), 0, 'application acquired the pointer');
    }
    enter_menu($menu, $type);
    if ($type eq 'MENU') {
        my $status = grab($other, $x->get_root_window);
        is($status, 1, 'another client sees AlreadyGrabbed after menu entry');
        $other->ungrab_pointer(0) if $status == 0;
        $other->flush;
        $x->ungrab_pointer(0);
        sync_with_i3;
        check_focus($app, 'after releasing the grab over the menu');
    }
    $menu->unmap;
    $x->flush;
    # A sync would wake i3 and could mask a missed unmap notification.
    my $until = time + 2;
    while ($other->input_focus != $neighbor->id && time < $until) {
        sleep 0.01;
    }
    check_focus($neighbor, "moves to exposed tile when $type closes");
    $menu->destroy;
    sync_with_i3;
}

# Opening over the right tile with a known owner must actually switch
# focus to that owner. Ignoring every override-redirect window would fail.
my $parent = popup('MENU', [420, 230, 240, 200], $app);
check_focus($app, 'follows a known menu owner');
# Move back to the neighbor before crossing into a nested popup so that
# preserving current focus in place of following the chain also fails.
$x->root->warp_pointer(840, 500);
sync_with_i3;
check_focus($neighbor, 'leaving the parent menu returns to the other client');
my $sub = popup('POPUP_MENU', [660, 240, 140, 180], $parent);
$x->root->warp_pointer(710, 300);
sync_with_i3;
check_focus($app, 'follows the owner chain through a submenu');
$sub->destroy;
$parent->destroy;
sync_with_i3;
check_focus($neighbor, 'returns to visible tile after menu destruction');

# The exemption is specific to menus.
my $plain = popup('NORMAL', [660, 240, 140, 180]);
isnt($other->input_focus, $neighbor->id, 'ordinary unmanaged surface does not retain tile focus');
ok(get_ws($ws)->{focused}, 'workspace focused over ordinary unmanaged surface');
$plain->destroy;
sync_with_i3;
check_focus($neighbor, 'returns after unmanaged surface disappears');

done_testing;
