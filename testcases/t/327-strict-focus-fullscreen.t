#!perl
# vim:ts=4:sw=4:expandtab
# Fullscreen transitions and subsequent REAL frame crossings must keep focus
# following the pointer. Observe X focus before injecting the probe key.
use i3test i3_autostart => 0;
use i3test::StrictFocus;

sub fullscreen {
    my ($window, $enabled, $trigger) = @_;
    if ($trigger eq 'keyboard') {
        sf_key(133, 41); # Mod4+f, matching the reported laptop workflow
    } elsif ($trigger eq 'client') {
        sf_message($window, '_NET_WM_STATE', $enabled, sf_atom('_NET_WM_STATE_FULLSCREEN'));
    } else {
        sf_cmd('fullscreen ' . ($enabled ? 'enable' : 'disable'), $window);
    }
    sf_wait(sub { (sf_rect($window)->{width} == 1280 && sf_rect($window)->{height} == 800) == $enabled },
        'fullscreen geometry changed');
}

for my $mode ('yes', 'no', 'legacy') {
    for my $layout ('splith', 'splitv', 'nested', 'floating') {
        sf_test("fullscreen border crossings: $layout, $mode", $mode eq 'legacy' ? 'yes' : $mode, sub {
            my ($a, $b);
            if ($mode eq 'legacy') {
                $a = sf_window(); sf_expect($a, 'legacy first window');
                $b = sf_window(); sf_expect($b, 'legacy second window');
            } else { ($a, $b) = sf_pair(); }
            if ($layout eq 'splitv') { sf_cmd('layout splitv'); }
            if ($layout eq 'nested') {
                sf_move(1000, 300); sf_move(200, 300);
                sf_wait(sub { sf_focus() == $a->id }, 'nested setup focus');
                sf_cmd('split v', $a);
                my $c = sf_window();
                sf_wait(sub { sf_rect($a)->{height} < 500 }, 'nested window tiled');
            }
            if ($layout eq 'floating') {
                sf_cmd('floating enable, resize set 450 px 500 px, move position 50 px 100 px', $a);
                sf_cmd('floating enable, resize set 450 px 500 px, move position 750 px 100 px', $b);
            }
            my %points;
            for my $w ($a, $b) {
                my $r = sf_node($w)->{rect};
                $points{$w->id} = [$r->{x} + int($r->{width}/2), $r->{y} + int($r->{height}/2)];
            }
            for my $trigger ('keyboard', 'ipc', 'client') {
                for my $side ($a, $b) {
                    sf_move(@{$points{$b->id}}); sf_move(@{$points{$a->id}});
                    sf_wait(sub { sf_focus() == $a->id }, 'focus before fullscreen');
                    fullscreen($a, 1, $trigger);
                    sf_move(@{$points{$side->id}});
                    fullscreen($a, 0, $trigger);
                    # No IPC, I3_SYNC, key, or sleep between exit and crossing.
                    my @sequence = $side == $a ? ($b, $a, $b, $a) : ($a, $b, $a, $b);
                    for my $target (@sequence) {
                        my @before = sf_path();
                        sf_move(@{$points{$target->id}});
                        my @after = sf_path();
                        isnt($after[1], $before[1], 'crossed a real X frame border');
                        ok((grep { $_ == $target->id } @after), 'pointer enters visible target');
                        sf_expect($target, "$trigger fullscreen exit: crossing", point => $points{$target->id});
                    }
                }
            }
        }, strict => $mode eq 'legacy' ? 'no' : 'yes');
    }
}

for my $legacy ('yes', 'no') {
    sf_test('stationary fullscreen exits, closure, and repeated motion', $legacy, sub {
        my ($a, $b) = sf_pair();
        for (1 .. 6) {
            sf_warm($a, 200, 300);
            fullscreen($a, 1, 'keyboard');
            sf_warm($a, 1000, 300);
            sf_still(sub { fullscreen($a, 0, 'keyboard') }, $b, 'keyboard exit exposes B');
        }
        sf_still(sub { fullscreen($a, 1, 'client') }, $a, 'client fullscreen entry');
        sf_still(sub { fullscreen($a, 0, 'client') }, $b, 'client fullscreen exit');
        fullscreen($a, 1, 'ipc');
        sf_still(sub { $a->unmap }, $b, 'fullscreen client unmaps');
        $a->map;
        sf_wait(sub { sf_rect($b)->{width} < 1000 }, 'remapped window tiled');
        fullscreen($a, 1, 'ipc');
        sf_still(sub { $a->destroy }, $b, 'fullscreen client destroyed');
    });

    sf_test('application pointer grab release after fullscreen', $legacy, sub {
        my ($a, $b) = sf_pair();
        for my $owner_events (0, 1) {
            for my $reload (0, 1) {
                sf_move(200, 300); sf_expect($a, 'before grab');
                fullscreen($a, 1, 'ipc');
                sf_grab($a, $owner_events);
                fullscreen($a, 0, 'ipc');
                if ($reload) { sf_config(strict => 'no', legacy => 'yes'); sf_config(); }
                sf_expect($a, 'grab owner before motion');
                sf_move(1000, 300);
                ok((grep { $_ == $b->id } sf_path()), 'pointer really enters B during grab');
                is(sf_focus(), $a->id, 'fixture has stale focus while application owns grab');
                sf_still(sub { sf_ungrab() }, $b, 'release repairs focus without click or motion');
                sf_move(200, 300); sf_expect($a, 'first crossing after release');
                sf_move(1000, 300); sf_expect($b, 'second crossing after release');
            }
        }
    });

    sf_test('fullscreen after X sequence wrap', $legacy, sub {
        my ($a, $b) = sf_pair();
        # As in 556-workspace-keeps-focus-after-move.t: each acknowledged sync
        # makes i3 issue an X request, advancing its own sequence past 16 bits.
        # Sync is only used to prepare the fixture, never to observe the result.
        sync_with_i3() for 1 .. (1 << 16);
        sf_move(1000, 300); sf_expect($b, 'hover after sequence wrap');
        sf_still(sub { fullscreen($a, 1, 'ipc') }, $a, 'fullscreen after wrap');
        sf_still(sub { fullscreen($a, 0, 'ipc') }, $b, 'stationary exit after wrap');
        sf_move(200, 300); sf_expect($a, 'cross left after wrap');
        sf_move(1000, 300); sf_expect($b, 'cross right after wrap');
    });
}

sf_test('legacy stationary-fullscreen negative control', 'yes', sub {
    my $a = sf_window(); sf_expect($a, 'first legacy window');
    my $b = sf_window(); sf_expect($b, 'second legacy window');
    sf_move(1000, 300); sf_move(200, 300); sf_expect($a, 'legacy hover');
    fullscreen($a, 1, 'keyboard');
    sf_move(1000, 300);
    fullscreen($a, 0, 'keyboard');
    sf_expect($a, 'legacy retains stale fullscreen focus');
    sf_still(sub { sf_config() }, $b, 'strict reload corrects the negative control');
}, strict => 'no');

sf_test('legacy grab reproduces stuck borders until client releases on click', 'yes', sub {
    my $a = sf_window(); sf_expect($a, 'first legacy window');
    my $b = sf_window(); sf_expect($b, 'second legacy window');
    sf_move(1000, 300); sf_move(200, 300); sf_expect($a, 'legacy hover');
    fullscreen($a, 1, 'ipc'); sf_grab($a, 0); fullscreen($a, 0, 'ipc');
    for my $px (1000, 200, 1000) { sf_move($px, 300); sf_expect($a, 'legacy grab keeps stale focus'); }
    i3test::XTEST::xtest_button_press(1, 0, 0);
    sf_wait(sub { scalar grep { ($_->{response_type} & 127) == 4 } sf_events() }, 'client receives click');
    sf_ungrab(); # Simulate the application releasing its grab in response.
    i3test::XTEST::xtest_button_release(1, 0, 0);
    sf_move(200, 300); sf_expect($a, 'legacy hover after click, left');
    sf_move(1000, 300); sf_expect($b, 'legacy hover after click, right');
}, strict => 'no');

done_testing;
