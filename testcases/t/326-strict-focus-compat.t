#!perl
# vim:ts=4:sw=4:expandtab
#
# The opt-in policy must leave both legacy focus modes alone. Run the
# same scenarios with the setting omitted and explicitly disabled.
use i3test i3_autostart => 0;

my $base = <<'CONFIG';
font -misc-fixed-medium-r-normal--13-120-75-75-C-70-iso10646-1
fake-outputs 1000x700+0+0
focus_on_window_activation focus
CONFIG

sub point_at {
    $x->root->warp_pointer(@_);
    sync_with_i3;
}

sub activate {
    my ($win) = @_;
    my $msg = pack 'CCSLLLLLLL', X11::XCB::CLIENT_MESSAGE, 32, 0,
        $win->id, $x->atom(name => '_NET_ACTIVE_WINDOW')->id, 1, 0, 0, 0, 0;
    $x->send_event(0, $x->get_root_window(), X11::XCB::EVENT_MASK_SUBSTRUCTURE_REDIRECT, $msg);
    sync_with_i3;
}

for my $strict ('omitted', 'no') {
    for my $legacy ('yes', 'no') {
        subtest "strict $strict, focus_follows_mouse $legacy" => sub {
            my $config = $base . "focus_follows_mouse $legacy\n";
            $config .= "strict-focus-follows-mouse no\n" if $strict eq 'no';
            my $pid = launch_with_config($config);
            my $ws = fresh_workspace;
            point_at(750, 350);
            my $left = open_window;
            my $right = open_window;
            is($x->input_focus, $right->id, 'new window takes focus');

            point_at(250, 350);
            my $expected = $legacy eq 'yes' ? $left : $right;
            is($x->input_focus, $expected->id, 'crossing respects the legacy setting');

            cmd '[id=' . $right->id . '] focus';
            is($x->input_focus, $right->id, 'command wins over stationary pointer');
            activate($left);
            is($x->input_focus, $left->id, 'application can request focus');
            point_at(750, 350);
            cmd '[id=' . $left->id . '] focus';
            is($x->input_focus, $left->id, 'keyboard focus can differ from pointer');

            my $float = open_floating_window(rect => [50, 80, 160, 120]);
            is($x->input_focus, $float->id, 'new float can focus away from pointer');
            $float->destroy;
            sync_with_i3;
            is($x->input_focus, $left->id, 'closing it restores previous focus');

            my $other = fresh_workspace;
            my $third = open_window;
            cmd "workspace $ws";
            is($x->input_focus, $left->id, 'workspace remembers focus');
            cmd "workspace $other";
            is($x->input_focus, $third->id, 'other workspace remembers focus');

            $_->destroy for ($third, $right, $left);
            sync_with_i3;
            exit_gracefully($pid);
        };
    }
}

done_testing;
