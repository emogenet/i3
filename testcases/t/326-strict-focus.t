#!perl
# vim:ts=4:sw=4:expandtab
# Strict focus overrides history and focus requests, with either legacy mode.
# See docs/testsuite and lib/i3test/StrictFocus.pm for synchronization details.
use i3test i3_autostart => 0;
use i3test::StrictFocus;

for my $legacy ('yes', 'no') {
    sf_test('focus requests and client lifetime', $legacy, sub {
        my ($a, $b) = sf_pair();
        sf_warm($a, 200, 300);
        sf_still(sub { sf_cmd('focus', $b) }, $a, 'explicit focus is overridden');
        sf_still(sub { sf_message($b, '_NET_ACTIVE_WINDOW', 2) }, $a, 'pager cannot steal focus');
        for my $target ($b->id, $x->get_root_window, 0) {
            sf_warm($a, 200, 300);
            sf_still(sub { $x->set_input_focus(1, $target, 0); $x->flush }, $a,
                'repair direct X focus change');
        }
        sf_move(1000, 300);
        sf_expect($b, 'hover second client');
        sf_still(sub { $b->unmap }, $a, 'unmap exposes first client');
        sf_still(sub { $b->map }, $b, 'remap beneath pointer');
        sf_still(sub { $b->destroy }, $a, 'destroy exposes first client');
        sf_still(sub { $a->destroy }, undef, 'last window closes');
    });

    sf_test('geometry, scratchpad, gaps, and no_focus', $legacy, sub {
        my ($a, $b) = sf_pair();
        sf_move(650, 300);
        sf_expect($b, 'before resizing');
        sf_still(sub { sf_cmd('resize set width 80 ppt', $a) }, $a, 'resize crosses stationary pointer');
        sf_still(sub { sf_cmd('swap container with id ' . $b->id, $a) }, $b,
            'swap crosses stationary pointer');
        sf_move(10, 300);
        sf_expect($b, 'before outer gap');
        sf_still(sub { sf_cmd('gaps outer current set 40') }, undef, 'outer gap clears focus');
        sf_still(sub { sf_cmd('gaps outer current set 0') }, $b, 'closing outer gap restores focus');
        sf_cmd('resize set width 50 ppt', $b);
        sf_move(650, 300);
        sf_expect($a, 'before inner gap');
        sf_still(sub { sf_cmd('gaps inner current set 80') }, undef, 'inner gap clears focus');
        sf_still(sub { sf_cmd('gaps inner current set 0') }, $a, 'closing inner gap restores focus');
        sf_still(sub { sf_cmd('move scratchpad', $a) }, $b, 'scratchpad hide exposes background');
        sf_move(640, 400);
        sf_still(sub { sf_cmd('scratchpad show', $a) }, $a, 'scratchpad show beneath pointer');
        sf_still(sub { sf_cmd('scratchpad show', $a) }, $b, 'scratchpad hides again');
        sf_config(extra => 'no_focus [class="StrictFocusTest"]');
        sf_move(1000, 300);
        my $c = sf_window();
        sf_expect($c, 'strict mode overrides no_focus');
    });

    sf_test('reload and restart replace stale history', $legacy, sub {
        my ($a, $b) = sf_pair();
        sf_config(strict => 'no', legacy => 'no');
        sf_move(1000, 300);
        sf_cmd('focus', $a);
        sf_expect($a, 'seed saved off-pointer focus');
        sf_still(sub { sf_config() }, $b, 'enable strict via reload');
        sf_config(strict => 'no', legacy => 'no');
        sf_cmd('focus', $a);
        sf_expect($a, 'seed focus for restart');
        sf_config(initial => 1);
        sf_still(sub { sf_cmd('restart') }, $b, 'restart repairs restored focus');
    });

    for my $strict (undef, 'no') {
        sf_test('legacy behavior with strict ' . ($strict // 'absent'), $legacy, sub {
            my $a = sf_window();
            sf_expect($a, 'legacy first client');
            my $b = sf_window();
            sf_expect($b, 'legacy new-window focus');
            sf_move(1000, 300);
            sf_move(200, 300);
            sf_expect($legacy eq 'yes' ? $a : $b, 'legacy hover policy preserved');
        }, strict => $strict);
    }
}

done_testing;
