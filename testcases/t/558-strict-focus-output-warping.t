#!perl
# vim:ts=4:sw=4:expandtab
#
# The two outputs must fit within the 1280x800 test display so the pointer
# can reach both. Check X coordinates separately from the active output.
use i3test i3_autostart => 0;

sub pointer_position {
    my $reply = $x->query_pointer_reply($x->query_pointer($x->get_root_window)->{sequence});
    return [ @{$reply}{qw(root_x root_y)} ];
}

for my $strict (qw(no yes)) {
    my $pid = launch_with_config(<<CONFIG);
font -misc-fixed-medium-r-normal--13-120-75-75-C-70-iso10646-1
fake-outputs 600x600+0+0,600x600+600+0
mouse_warping output
focus_follows_mouse yes
strict-focus-follows-mouse $strict
CONFIG

    $x->root->warp_pointer(120, 250);
    sync_with_i3;
    is(focused_output(), 'fake-0', "strict $strict starts on left output");
    my $left = open_window;
    $x->root->warp_pointer(920, 250);
    sync_with_i3;
    is(focused_output(), 'fake-1', 'pointer reaches right output');
    my $right = open_window;
    is($x->input_focus, $right->id, 'right client focused');

    $x->root->warp_pointer(120, 250);
    is($x->input_focus, $left->id, 'crossing back focuses left client');
    cmd 'focus output right';
    my $pos = pointer_position();
    if ($strict eq 'no') {
        is(focused_output(), 'fake-1', 'legacy command switches output');
        is($x->input_focus, $right->id, 'legacy command focuses right client');
        cmp_ok($pos->[0], '>=', 600, 'legacy command warps onto right output');
    } else {
        is_deeply($pos, [120, 250], 'strict mode suppresses output warp');
        is(focused_output(), 'fake-0', 'strict mode follows pointer output');
        is($x->input_focus, $left->id, 'strict mode keeps left client focused');
    }

    $left->destroy;
    $right->destroy;
    sync_with_i3;
    exit_gracefully($pid);
}
done_testing;
