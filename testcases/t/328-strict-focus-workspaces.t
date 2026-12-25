#!perl
# vim:ts=4:sw=4:expandtab
# Workspace changes must resolve the current pointer instead of focus history.
use i3test i3_autostart => 0;
use i3test::StrictFocus;

sub two_workspaces {
    my ($a, $b) = sf_pair();
    sf_cmd('workspace strict-b');
    my ($c, $d) = sf_pair();
    sf_move(1000, 300); sf_expect($d, 'remember right client on workspace B');
    sf_cmd('workspace strict-a');
    sf_move(200, 300); sf_expect($a, 'pointer at left on workspace A');
    return ($a, $b, $c, $d);
}

for my $legacy ('yes', 'no') {
    sf_test('keyboard workspace history and empty desktop', $legacy, sub {
        my ($a, $b, $c, $d) = two_workspaces();
        sf_still(sub { sf_key(133, 68) }, $c, 'workspace B ignores right-window history');
        sf_still(sub { sf_key(133, 67) }, $a, 'return to workspace A');
        sf_warm($a, 200, 300);
        sf_still(sub { sf_cmd('workspace strict-empty') }, undef, 'empty workspace clears cached focus');
        sf_still(sub { sf_key(133, 67) }, $a, 'return from empty workspace');
        sf_move(1000, 300); sf_warm($b, 1000, 300);
        sf_still(sub { $b->destroy }, $a, 'destroy target after workspace switch');
    });

    sf_test('workspace and fullscreen combination', $legacy, sub {
        my ($a, $b, $c, $d) = two_workspaces();
        sf_cmd('workspace strict-b'); sf_cmd('fullscreen enable', $c);
        sf_expect($c, 'fullscreen on B');
        sf_cmd('workspace strict-a'); sf_move(1000, 300); sf_expect($b, 'right side of A');
        sf_still(sub { sf_key(133, 68) }, $c, 'fullscreen wins hit test on destination workspace');
        sf_still(sub { sf_key(133, 41) }, $d, 'fullscreen exit exposes right client');
    });

    sf_test('moving clients between workspaces', $legacy, sub {
        my ($a, $b) = sf_pair();
        sf_still(sub { sf_cmd('move container to workspace strict-b', $a) }, $b, 'move focused client away');
        sf_still(sub { sf_cmd('move container to workspace strict-b', $b) }, undef, 'move final client away');
        sf_still(sub { sf_cmd('workspace strict-b') }, $a, 'show destination under stationary pointer');
    });

    sf_test('sticky floating window follows workspace', $legacy, sub {
        my ($a, $b, $c, $d) = two_workspaces();
        sf_cmd('floating enable, resize set 400 px 400 px, move position 50 px 100 px, sticky enable', $a);
        sf_expect($a, 'sticky window under pointer');
        sf_still(sub { sf_key(133, 68) }, $a, 'sticky window remains under pointer on B');
        sf_still(sub { sf_cmd('move position 800 px 100 px', $a) }, $c, 'sticky window moves away');
        sf_still(sub { sf_cmd('move position 50 px 100 px', $a) }, $a, 'sticky window moves back');
        sf_still(sub { sf_key(133, 67) }, $a, 'sticky window returns to A');
    });

    sf_test('urgency timeout cannot restore off-pointer focus', $legacy, sub {
        my ($a, $b, $c, $d) = two_workspaces();
        $d->add_hint('urgency');
        sf_still(sub { sf_key(133, 68) }, $c, 'urgent right client does not override pointer');
        # Let the configured urgency-reset timer expire before observing again.
        sleep .2;
        sf_expect($c, 'focus still follows pointer after urgency timer');
    }, extra => 'force_display_urgency_hint 100 ms');
}

done_testing;
