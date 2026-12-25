#!perl
# vim:ts=4:sw=4:expandtab
# Behavioral coverage for repeated motion and invalidating a cached hit test.
# No request counters, interposers, throughput measurements, or benchmarks.
use i3test i3_autostart => 0;
use i3test::StrictFocus;

for my $legacy ('yes', 'no') {
    sf_test('queued frame crossings and forged motion', $legacy, sub {
        my ($a, $b) = sf_pair();
        for (1 .. 8) {
            for my $direction (0, 1) {
                my ($from, $to, $start, $end) = $direction ? ($b, $a, 1000, 200) : ($a, $b, 200, 1000);
                sf_warm($from, $start, 300);
                $x->grab_server;
                # Queue on the grabbing connection, so the entire sequence is
                # ready before i3 can process it. No sleeps/IPC between moves.
                sf_queue_motion($x->get_xcb_conn, $_, 300) for ($start+1, $start, $end, $start, $end);
                $x->ungrab_server; $x->flush;
                sf_expect($to, 'queued crossings resolve final pointer', point => [$end, 300]);
            }
        }
        sf_warm($a, 200, 300);
        my $frame = $x->query_tree_reply($x->query_tree($b->id)->{sequence})->{parent};
        sf_still(sub {
            $x->send_event(0, $frame, 1 << 6,
                pack('CCSLLLLssssSCx', 6, 0, 0, 0, $x->get_root_window, $frame, $b->id,
                    1000, 300, 300, 300, 0, 1));
            $x->flush;
        }, $a, 'forged motion cannot replace actual pointer hit test');
    });

    sf_test('gap exit subscriptions survive reload', $legacy, sub {
        my ($a, $b) = sf_pair();
        for my $strict ('yes', 'no', 'yes') {
            sf_config(strict => $strict, legacy => 'yes', extra => 'gaps inner 100');
            for my $window ($x->get_root_window,
                map { $x->query_tree_reply($x->query_tree($_->id)->{sequence})->{parent} } ($a, $b)) {
                my $attrs = $x->get_window_attributes_reply($x->get_window_attributes($window)->{sequence});
                is(!!($attrs->{all_event_masks} & (1 << 5)), $strict eq 'yes' ? 1 : '',
                    'LeaveWindow subscription follows strict setting');
            }
            sf_warm($a, 400, 300);
            sf_move(640, 300);
            ok(!(grep { $_ == $a->id || $_ == $b->id } sf_path()), 'pointer is in a real gap');
            sf_expect(undef, 'leaving cached client into gap clears focus') if $strict eq 'yes';
            sf_move(1000, 300); sf_expect($b, 'crossing after reload');
        }
    });

    sf_test('overlapping floating windows and native popups', $legacy, sub {
        my ($a, $b) = sf_pair();
        sf_warm($b, 900, 250);
        my $popup = sf_window(override_redirect => 1, transient_for => $a, client_leader => $a,
            rect => [800, 100, 400, 300],
            event_mask => [qw(structure_notify key_press key_release enter_window leave_window pointer_motion)]);
        sf_expect($a, 'popup covers cached B', point => [900, 250]);
        sf_still(sub { $popup->unmap }, $b, 'unmapping popup exposes B');
        sf_still(sub { $popup->map }, $a, 'popup remaps over B');
        sf_still(sub { $x->set_input_focus(1, $popup->id, 0); $x->flush }, $popup,
            'popup may hold keyboard focus', owner => $a);
        sf_move(1100, 600); sf_expect($b, 'leave native popup');
        sf_move(900, 250); sf_expect($a, 'reenter popup owner');
        sf_still(sub { $popup->destroy }, $b, 'destroy popup exposes B');
        sf_warm($b, 900, 250);
        sf_still(sub { sf_cmd('floating enable, resize set 400 px 400 px, move position 800 px 100 px', $a) },
            $a, 'floating A covers cached B');
        sf_warm($a, 900, 250);
        sf_still(sub { sf_cmd('move position 50 px 100 px', $a) }, $b, 'floating A moves away');
    });

    sf_test('ownerless menus after repeated motion', $legacy, sub {
        my ($a, $b) = sf_pair();
        for my $type (qw(MENU POPUP_MENU DROPDOWN_MENU)) {
            my $menu = sf_window(override_redirect => 1, dont_map => 1,
                window_type => $x->atom(name => "_NET_WM_WINDOW_TYPE_$type"),
                rect => [560, 150, 300, 300]);
            # Create the unmapped window before warming the motion cache.
            # Mapping must invalidate it without IPC or additional movement.
            sf_warm($a, 600, 200);
            sf_still(sub { $menu->map }, $a, "$type appears over cached A");
            sf_move(700, 250);
            sf_expect($a, "$type retains A over the obscured B", point => [700, 250]);
            sf_move(900, 500); sf_expect($b, "leaving $type focuses visible B");
            sf_move(700, 250); sf_expect($b, "reentering $type preserves current focus");
            sf_move(600, 100); sf_expect($a, "leaving $type focuses visible A");
            sf_move(700, 250); sf_expect($a, "$type preserves A again");

            sf_grab($menu, 0);
            sf_move(701, 250);
            sf_still(sub { sf_ungrab() }, $a, "$type retains A after grab release");
            sf_still(sub {
                sf_config(strict => 'no');
                sf_config(strict => 'yes');
            }, $a, "re-enabling strict focus over $type preserves A");
            sf_still(sub { $menu->unmap }, $b, "$type unmap exposes B");
            sf_warm($b, 700, 250);
            sf_still(sub { $menu->map }, $b, "$type remaps over cached B");
            sf_still(sub { $menu->destroy }, $b, "$type destruction exposes B");
        }
    });

    sf_test('menu owners and non-menu surfaces after repeated motion', $legacy, sub {
        my ($a, $b) = sf_pair();
        my $parent = sf_window(override_redirect => 1, dont_map => 1,
            transient_for => $a, window_type => $x->atom(name => '_NET_WM_WINDOW_TYPE_MENU'),
            rect => [800, 100, 300, 300]);
        my $submenu = sf_window(override_redirect => 1, dont_map => 1,
            transient_for => $parent, window_type => $x->atom(name => '_NET_WM_WINDOW_TYPE_POPUP_MENU'),
            rect => [820, 200, 180, 150]);
        sf_warm($b, 900, 250);
        sf_still(sub { $parent->map }, $a, 'known owner overrides cached B');
        sf_still(sub { $submenu->map }, $a, 'nested menu resolves to A');
        sf_warm($b, 1000, 500);
        sf_move(900, 250); sf_expect($a, 'entering nested menu resolves owner chain');
        sf_still(sub { $submenu->destroy }, $a, 'closing submenu exposes parent menu');
        sf_still(sub { $parent->destroy }, $b, 'closing parent exposes B');

        my $plain = sf_window(override_redirect => 1, dont_map => 1,
            window_type => $x->atom(name => '_NET_WM_WINDOW_TYPE_NORMAL'),
            rect => [800, 100, 300, 300]);
        sf_warm($b, 900, 250);
        sf_still(sub { $plain->map }, undef, 'ordinary unmanaged surface clears cached focus');
        sf_still(sub { $plain->destroy }, $b, 'closing unmanaged surface exposes B');
    });

    sf_test('floating hover does not raise and shape changes invalidate hit test', $legacy, sub {
        my $background = sf_window(); sf_expect($background, 'background');
        my $rear = sf_window();
        sf_cmd('floating enable, resize set 500 px 400 px, move position 100 px 100 px', $rear);
        my $front = sf_window();
        sf_cmd('floating enable, resize set 500 px 400 px, move position 350 px 200 px, focus', $front);
        sf_move(450, 300); sf_expect($front, 'front of overlapping pair');
        sf_move(200, 300); sf_expect($rear, 'hover exposed rear window');
        sf_move(450, 300); sf_expect($front, 'hover did not raise rear window');
        sf_warm($front, 450, 300);
        for my $kind (2, 0) {
            sf_still(sub { sf_shape($x->get_xcb_conn, $front->id, $kind, 50) }, $rear,
                "shape kind $kind exposes underlying window");
            sf_still(sub { sf_shape($x->get_xcb_conn, $front->id, $kind, 1000) }, $front,
                "shape kind $kind restores window under pointer");
        }
    });

    sf_test('floating drag complete, cancel, and zero distance', $legacy, sub {
        my ($a, $b) = sf_pair();
        sf_cmd('floating enable, resize set 400 px 400 px, move position 50 px 100 px', $a);
        for my $kind ('complete', 'cancel', 'zero') {
            sf_cmd('move position 50 px 100 px', $a);
            sf_move(200, 300); sf_expect($a, "before $kind drag");
            i3test::XTEST::xtest_key_press(133);
            i3test::XTEST::xtest_button_press(1, 0, 0);
            sleep .03; # Allow the WM to acquire the asynchronous drag grab.
            if ($kind ne 'zero') {
                sf_move(300, 300); sleep .02; sf_move(950, 300); sleep .02;
            }
            sf_key(9) if $kind eq 'cancel';
            i3test::XTEST::xtest_button_release(1, 0, 0);
            i3test::XTEST::xtest_key_release(133);
            sf_expect($kind eq 'cancel' ? $b : $a, "$kind drag release resolves pointer");
        }
    });
}

done_testing;
