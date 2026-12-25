#!perl
# vim:ts=4:sw=4:expandtab
#
# Watch the server directly for focus changes. Sending I3_SYNC before
# observing an event can itself cause i3 to re-evaluate the pointer.
use i3test i3_config => <<'CONFIG';
font -misc-fixed-medium-r-normal--13-120-75-75-C-70-iso10646-1
fake-outputs 1000x700+0+0
focus_follows_mouse no
strict-focus-follows-mouse yes
focus_on_window_activation focus
CONFIG
use Time::HiRes qw(time);

my $observer = X11::XCB::Connection->new;

sub expect_focus {
    my ($window, $description) = @_;
    $x->flush;
    my $until = time + 2;
    my $id = $observer->input_focus;
    while ($id != $window->id && time < $until) {
        sleep 0.01;
        $id = $observer->input_focus;
    }
    is($id, $window->id, $description);
}

sub pointer_position {
    my $reply = $x->query_pointer_reply($x->query_pointer($x->get_root_window)->{sequence});
    return [ @{$reply}{qw(root_x root_y)} ];
}

my $ws = fresh_workspace;
$x->root->warp_pointer(250, 350);
sync_with_i3;
my $left = open_window;
my $right = open_window;
is($x->input_focus, $left->id, 'mapping a window elsewhere leaves focus under pointer');

$x->root->warp_pointer(750, 350);
expect_focus($right, 'strict mode overrides focus_follows_mouse no');
cmd 'focus left';
is($x->input_focus, $right->id, 'focus command cannot pull focus away');
my $msg = pack 'CCSLLLLLLL', X11::XCB::CLIENT_MESSAGE, 32, 0,
    $left->id, $x->atom(name => '_NET_ACTIVE_WINDOW')->id, 1, 0, 0, 0, 0;
$x->send_event(0, $x->get_root_window(), X11::XCB::EVENT_MASK_SUBSTRUCTURE_REDIRECT, $msg);
is($x->input_focus, $right->id, 'client activation cannot pull focus away');

# The right tile was last focused. Cover part of each tile, then move
# within the float so the revealed tile differs from the remembered one.
my $float = open_floating_window(rect => [100, 180, 800, 350], dont_map => 1);
$float->map;
expect_focus($float, 'mapping under a stationary pointer focuses the float');
$x->root->warp_pointer(250, 350);
is($x->input_focus, $float->id, 'pointer is still over the float');
$float->destroy;
expect_focus($left, 'destroying the float focuses the newly exposed tile');
is_deeply(pointer_position(), [250, 350], 'pointer stayed still');

# Fullscreen hides the tile at the pointer until fullscreen ends.
cmd '[id=' . $right->id . '] fullscreen enable';
is_num_fullscreen($ws, 1, 'fullscreen enabled');
is($x->input_focus, $right->id, 'fullscreen window receives focus');
cmd 'fullscreen disable';
expect_focus($left, 'leaving fullscreen restores focus under the pointer');

my $other = fresh_workspace;
my $third = open_window;
$x->root->warp_pointer(750, 350);
sync_with_i3;
cmd "workspace $ws";
is($x->input_focus, $right->id, 'workspace switch ignores remembered left tile');
is_deeply(pointer_position(), [750, 350], 'workspace switch did not warp');
cmd "workspace $other";
is($x->input_focus, $third->id, 'switching back restores the visible client');

my $behind = open_floating_window(rect => [100, 100, 300, 240]);
my $above = open_floating_window(rect => [250, 150, 300, 240]);
$x->root->warp_pointer(160, 190);
expect_focus($behind, 'exposed part of lower float is focusable');
$x->root->warp_pointer(320, 220);
expect_focus($above, 'overlap still belongs to the upper float');

# A dock and uncovered root space must not leave the previous application
# receiving keystrokes, even though menus deliberately preserve focus.
my $empty = fresh_workspace;
my $only = open_floating_window(rect => [100, 100, 300, 240]);
$x->root->warp_pointer(200, 200);
is($x->input_focus, $only->id, 'floating client starts focused');
$x->root->warp_pointer(850, 400);
isnt($x->input_focus, $only->id, 'bare desktop clears client focus');
ok(get_ws($empty)->{focused}, 'workspace focused over bare desktop');

my $dock = open_window(window_type => $x->atom(name => '_NET_WM_WINDOW_TYPE_DOCK'),
                       rect => [0, 0, 1000, 36]);
$x->root->warp_pointer(200, 200);
is($x->input_focus, $only->id, 'can still focus the float with a dock present');
$x->root->warp_pointer(200, 15);
isnt($x->input_focus, $only->id, 'dock clears client focus');
isnt($x->input_focus, $dock->id, 'dock itself does not receive keyboard input');
ok(get_ws($empty)->{focused}, 'workspace focused over dock');
$dock->destroy;
sync_with_i3;

for my $layout (qw(tabbed stacked)) {
    my $titles = fresh_workspace;
    $x->root->warp_pointer(400, 400);
    sync_with_i3;
    my $first = open_window;
    cmd "layout $layout";
    my $second = open_window;
    my $container = get_ws($titles)->{nodes}[0];
    my @children = @{$container->{nodes}};
    is(scalar @children, 2, "$layout has two titles") or next;
    for my $child (@children, $children[0]) {
        my $d = $child->{deco_rect};
        ok($d->{width} && $d->{height}, "$layout title has geometry") or next;
        $x->root->warp_pointer($container->{rect}->{x} + int($d->{x} + $d->{width}/2),
                               $container->{rect}->{y} + int($d->{y} + $d->{height}/2));
        my $win = $child->{window} == $first->id ? $first : $second;
        expect_focus($win, "$layout title selects its own window");
    }
}

done_testing;
