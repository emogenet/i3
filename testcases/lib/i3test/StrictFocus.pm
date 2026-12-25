package i3test::StrictFocus;
# vim:ts=4:sw=4:expandtab

use strict;
use warnings;
use Exporter 'import';
use Test::More;
use Time::HiRes qw(sleep clock_gettime CLOCK_MONOTONIC);
use File::Temp qw(tempfile);
use i3test ();
use i3test::XTEST;
use ExtUtils::PkgConfig;

our @EXPORT = qw(sf_test sf_config sf_window sf_pair sf_cmd sf_move sf_warm
    sf_key sf_focus sf_point sf_path sf_rect sf_node sf_wait sf_expect sf_still
    sf_message sf_atom sf_property sf_prop32 sf_pump sf_events sf_grab sf_ungrab
    sf_shape sf_watch_keys sf_queue_motion);

# X11::XCB 0.19 exposes key events only as Generic (without keycode/recipient).
# Observe KeyPress on a separate X connection, using the same Inline::C approach
# as i3test::XTEST and 301-shape.t. These are existing test/build dependencies.
my %xcb_config;
BEGIN { %xcb_config = ExtUtils::PkgConfig->find('xcb-shape xcb-xtest'); }
use Inline C => Config => LIBS => $xcb_config{libs}, CCFLAGS => $xcb_config{cflags};
use Inline C => <<'END_OF_C_CODE';
#include <stdlib.h>
#include <xcb/xcb.h>
#include <xcb/shape.h>
#include <xcb/xtest.h>

static xcb_connection_t *keys;

int sf_watch_keys(int window) {
    if (keys == NULL) {
        keys = xcb_connect(NULL, NULL);
    }
    uint32_t mask = XCB_EVENT_MASK_KEY_PRESS;
    xcb_generic_error_t *error = xcb_request_check(keys,
                                                   xcb_change_window_attributes_checked(keys, window, XCB_CW_EVENT_MASK, &mask));
    int success = (error == NULL && !xcb_connection_has_error(keys));
    free(error);
    return success;
}

void key_barrier() {
    free(xcb_get_input_focus_reply(keys, xcb_get_input_focus(keys), NULL));
}

int read_key() {
    xcb_generic_event_t *event;
    while ((event = xcb_poll_for_event(keys)) != NULL) {
        int receiver = 0;
        if ((event->response_type & 127) == XCB_KEY_PRESS) {
            xcb_key_press_event_t *key = (xcb_key_press_event_t *)event;
            if (key->detail == 74) {
                receiver = (event->response_type & 128) ? -(int)key->event : (int)key->event;
            }
        }
        free(event);
        if (receiver != 0) {
            return receiver;
        }
    }
    return 0;
}

void sf_shape(void *connptr, int window, int kind, int size) {
    xcb_connection_t *conn = connptr;
    xcb_rectangle_t rectangle = {0, 0, size, size};
    xcb_shape_rectangles(conn, XCB_SHAPE_SO_SET, kind,
                         XCB_CLIP_ORDERING_UNSORTED, window, 0, 0, 1, &rectangle);
    xcb_flush(conn);
}

void sf_queue_motion(void *connptr, int x, int y) {
    xcb_test_fake_input(connptr, XCB_MOTION_NOTIFY, 0, XCB_CURRENT_TIME,
                        XCB_NONE, x, y, XCB_NONE);
}
END_OF_C_CODE

# These helpers deliberately do not use sync_with_i3, cmd, or $x->input_focus
# when observing automatic changes. I3_SYNC itself reconciles strict focus and
# could conceal a missed event. X replies below only synchronize our client
# with the X server. Keyboard delivery is checked AFTER the raw focus assertion.
my (@windows, @events, %accept_focus, $config_file, $legacy, $randr);
sub connection { return $i3test::x; }
sub now { return clock_gettime(CLOCK_MONOTONIC); }

sub sf_atom {
    my ($name) = @_;
    my $x = connection;
    return $x->intern_atom_reply($x->intern_atom(0, length($name), $name)->{sequence})->{atom};
}

sub sf_prop32 {
    my ($window, $name, $type, @values) = @_;
    connection->change_property(0, $window, sf_atom($name), sf_atom($type),
        32, scalar @values, pack('L*', @values));
    connection->flush;
}

sub sf_property {
    my ($window, $name) = @_;
    my $x = connection;
    my $reply = $x->get_property_reply(
        $x->get_property(0, $window, sf_atom($name), 0, 0, 4096)->{sequence});
    return unpack('L*', $reply->{value});
}

sub sf_config {
    my (%args) = @_;
    my $strict = exists($args{strict}) ? $args{strict} : 'yes';
    open(my $fh, '>', $config_file) or die "open config: $!";
    print $fh "font -misc-fixed-medium-r-normal--13-120-75-75-C-70-iso10646-1\n",
        "focus_follows_mouse ", ($args{legacy} // $legacy), "\n",
        "mouse_warping output\nfloating_modifier Mod4\n",
        "bindsym Mod4+f fullscreen toggle\n",
        "bindsym Mod4+F1 workspace strict-a\n",
        "bindsym Mod4+F2 workspace strict-b\n";
    print $fh "fake-outputs 1280x800+0+0\n" unless $randr;
    print $fh "strict-focus-follows-mouse $strict\n" if defined $strict;
    print $fh ($args{extra} // ''), "\n";
    close($fh) or die "close config: $!";
    sf_cmd('reload') unless $args{initial};
}

sub sf_test {
    my ($name, $mode, $body, %args) = @_;
    subtest "$name (focus_follows_mouse $mode)" => sub {
        $legacy = $mode;
        $randr = delete $args{randr};
        my $cleanup = delete $args{cleanup};
        my ($fh, $path) = tempfile(UNLINK => 1);
        close $fh;
        $config_file = $path;
        sf_config(%args, initial => 1);
        my $pid = i3test::launch_with_config("include $path\n",
            ($randr ? (inject_randr15 => '') : ()));
        @windows = (); @events = (); %accept_focus = ();
        sf_cmd('workspace strict-a; layout splith');
        sf_move(200, 300);
        eval {
            $body->();
            # Inspect IPC state only after all raw observations and crossings.
            # No diagnostic request can repair focus between those steps.
            my $active = (sf_property(connection->get_root_window, '_NET_ACTIVE_WINDOW'))[0] // 0;
            my @queue = (i3test::i3()->get_tree->recv);
            my @focused;
            while (my $node = shift @queue) {
                push @focused, $node if $node->{focused};
                push @queue, @{$node->{nodes}}, @{$node->{floating_nodes}};
            }
            is(scalar @focused, 1, 'one focused node in final IPC tree');
            is($focused[0]->{window} // 0, $active, 'final IPC and EWMH focus agree');
            1;
        } or do { fail('test body completed'); diag($@); };
        connection->ungrab_server;
        connection->flush;
        $cleanup->() if $cleanup;
        sf_ungrab();
        # Never leak input state or windows to the next test on this Xephyr.
        xtest_button_release(1, 0, 0);
        xtest_key_release(133);
        for my $window (reverse @windows) {
            $window->destroy if $window->_created;
        }
        i3test::exit_gracefully($pid);
        sf_focus(); sf_pump();
    };
}

sub sf_window {
    my (%args) = @_;
    my $take = delete $args{take_focus};
    my $dont_map = delete $args{dont_map};
    my $window = i3test::open_window(dont_map => 1,
        wm_class => 'StrictFocusTest', rect => [0, 0, 300, 200],
        event_mask => [qw(structure_notify key_press key_release)], %args);
    $window->_create unless $window->_created;
    if (defined $take) {
        sf_prop32($window->id, 'WM_HINTS', 'WM_HINTS', 1, 0, (0) x 7);
        sf_prop32($window->id, 'WM_PROTOCOLS', 'ATOM', sf_atom('WM_TAKE_FOCUS'));
        $accept_focus{$window->id} = $take;
    }
    push @windows, $window;
    sf_focus(); # Flush creation before the independent observer selects input.
    die 'cannot observe client keys' unless sf_watch_keys($window->id);
    $window->map unless $dont_map;
    return $window;
}

sub sf_pair {
    my $a = sf_window();
    sf_expect($a, 'first window mapped');
    my $b = sf_window();
    sf_wait(sub { sf_rect($a)->{width} < 1000 }, 'second window tiled');
    sf_expect($a, 'new off-pointer window does not steal focus');
    return ($a, $b);
}

sub sf_cmd {
    my ($command, $window) = @_;
    # Mapping is intentionally asynchronous in sf_window. Targeted commands
    # must wait for management, or an empty criterion could silently do nothing.
    sf_wait(sub { eval { sf_node($window) } }, 'window managed before command') if $window;
    $command = '[id="' . $window->id . '"] ' . $command if $window;
    my $reply = i3test::i3()->command($command)->recv;
    die "command failed: $command" if grep { !$_->{success} } @$reply;
}

sub sf_focus {
    my $x = connection;
    return $x->get_input_focus_reply($x->get_input_focus->{sequence})->{focus};
}

sub sf_pump {
    my $x = connection;
    while (my $event = $x->poll_for_event) {
        push @events, $event;
        next unless ($event->{response_type} & 127) == 33;
        next unless $event->{type} == sf_atom('WM_PROTOCOLS');
        my ($protocol, $timestamp) = unpack('LL', $event->{data});
        next unless $protocol == sf_atom('WM_TAKE_FOCUS');
        if ($accept_focus{$event->{window}}) {
            $x->set_input_focus(1, $event->{window}, $timestamp);
            $x->flush;
        }
    }
}

sub sf_events { sf_focus(); sf_pump(); return @events; }

sub sf_wait {
    my ($predicate, $label) = @_;
    my $deadline = now() + 3;
    while (now() < $deadline) {
        sf_focus(); sf_pump();
        return 1 if $predicate->();
        sleep .002;
    }
    die "timed out: $label\n";
}

sub sf_point {
    my $x = connection;
    my $p = $x->query_pointer_reply($x->query_pointer($x->get_root_window)->{sequence});
    return [$p->{root_x}, $p->{root_y}];
}

sub sf_path {
    my $x = connection;
    my @path = ($x->get_root_window);
    while (my $child = $x->query_pointer_reply($x->query_pointer($path[-1])->{sequence})->{child}) {
        push @path, $child;
    }
    return @path;
}

sub sf_move { i3test::XTEST::xtest_input(6, 0, @_) or die 'XTEST motion failed'; }
sub sf_key {
    # Keycodes from the default Xephyr keymap, as in the existing binding tests.
    my @codes = @_;
    for my $code (@codes) { xtest_key_press($code) or die 'XTEST key press failed'; }
    for my $code (reverse @codes) { xtest_key_release($code) or die 'XTEST key release failed'; }
}

sub sf_warm {
    my ($window, $px, $py) = @_;
    sf_move($px, $py);
    sf_wait(sub { sf_focus() == $window->id }, 'focus before repeated motion');
    for (1 .. 20) { sf_move($px + $_ % 2, $py); sleep .002; }
    sf_move($px, $py);
}

sub sf_rect {
    my ($window) = @_;
    my $x = connection;
    return $x->get_geometry_reply($x->get_geometry($window->id)->{sequence});
}

sub sf_node {
    my ($window) = @_;
    my @queue = (i3test::i3()->get_tree->recv);
    while (my $node = shift @queue) {
        return $node if ($node->{window} // 0) == $window->id;
        push @queue, @{$node->{nodes}}, @{$node->{floating_nodes}};
    }
    die 'window not found in tree';
}

sub sf_expect {
    my ($window, $label, %args) = @_;
    my $wanted = $window ? $window->id : (sf_property(connection->get_root_window, '_NET_SUPPORTING_WM_CHECK'))[0];
    my $since;
    my $settled = eval {
        sf_wait(sub {
            if (sf_focus() != $wanted) { undef $since; return 0; }
            $since //= now();
            return now() - $since >= .02;
        }, $label);
    };
    is(sf_focus(), $wanted, "$label: raw X focus");
    ok($settled, "$label: focus remains stable before probe key");
    return unless $settled; # A key must never repair a failed passive check.
    is_deeply(sf_point(), $args{point}, "$label: pointer stayed put") if $args{point};
    key_barrier();
    while (read_key()) { }
    sf_key(74); # unbound F8: prove actual keyboard delivery
    key_barrier();
    my @keys;
    while (my $receiver = read_key()) { push @keys, $receiver; }
    is_deeply(\@keys, $window ? [$wanted] : [], "$label: real keyboard recipient (not SendEvent)");
    is((sf_property(connection->get_root_window, '_NET_ACTIVE_WINDOW'))[0] // 0,
        exists($args{owner}) ? $args{owner}->id : ($window ? $wanted : 0), "$label: EWMH focus");
}

sub sf_still {
    my ($action, $window, $label, %args) = @_;
    my $point = sf_point();
    $action->();
    sf_expect($window, $label, point => $point, %args);
}

sub sf_message {
    my ($window, $type, @data) = @_;
    push @data, (0) x (5 - @data);
    connection->send_event(0, connection->get_root_window, 1 << 20,
        pack('CCSLLLLLLL', 33, 32, 0, $window->id, sf_atom($type), @data));
    connection->flush;
}

sub sf_grab {
    my ($window, $owner_events) = @_;
    my $x = connection;
    my $reply = $x->grab_pointer_reply($x->grab_pointer($owner_events, $window->id,
        (1 << 2) | (1 << 3) | (1 << 6), 1, 1, 0, 0, 0)->{sequence});
    is($reply->{status}, 0, 'application pointer grab succeeded');
}
sub sf_ungrab { connection->ungrab_pointer(0); connection->flush; }

1;
