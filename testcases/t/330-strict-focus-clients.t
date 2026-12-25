#!perl
# vim:ts=4:sw=4:expandtab
# Toolkit child focus, WM_TAKE_FOCUS, decorations, docks, dialogs and map bursts.
use i3test i3_autostart => 0;
use i3test::StrictFocus;

sub focus_requests {
    my ($window) = @_;
    return grep { ($_->{response_type} & 127) == 33 &&
        $_->{window} == $window->id && $_->{type} == sf_atom('WM_PROTOCOLS') &&
        (unpack('L', $_->{data}))[0] == sf_atom('WM_TAKE_FOCUS') } sf_events();
}

for my $legacy ('yes', 'no') {
    sf_test('toolkit child retains keyboard focus', $legacy, sub {
        my ($a, $b) = sf_pair();
        sf_move(1000, 300); sf_expect($b, 'parent client');
        my $child = $b->create_child(class => X11::XCB::WINDOW_CLASS_INPUT_OUTPUT,
            rect => [20, 20, 100, 100], background_color => '#ffffff');
        $child->map; sf_focus();
        ok(sf_watch_keys($child->id), 'observe toolkit child keys');
        sf_still(sub { $x->set_input_focus(1, $child->id, 0); $x->flush }, $child,
            'toolkit child may hold actual focus', owner => $b);
        sf_still(sub { sf_cmd('nop') }, $child, 'full reconciliation preserves child', owner => $b);
        sf_still(sub { $child->destroy }, $b, 'destroyed child falls back to parent');
    });

    sf_test('WM_TAKE_FOCUS handshake and late replies', $legacy, sub {
        my $a = sf_window(); sf_expect($a, 'ordinary client');
        my $b = sf_window(take_focus => 0);
        sf_move(1000, 300);
        sf_wait(sub { scalar focus_requests($b) }, 'take-focus request received');
        my ($request) = focus_requests($b);
        my (undef, $timestamp) = unpack('LL', $request->{data});
        isnt($timestamp, 0, 'WM_TAKE_FOCUS supplies a real server timestamp');
        isnt(sf_focus(), $a->id, 'off-pointer application cannot retain input while waiting');
        sf_move(200, 300); sf_expect($a, 'leave unresponsive focus client');
        sf_warm($a, 200, 300);
        for my $time ($timestamp, 0) {
            sf_still(sub { $x->set_input_focus(1, $b->id, $time); $x->flush }, $a,
                'late reply cannot reclaim off-pointer focus');
        }
        sf_move(1000, 300);
        sf_wait(sub { scalar(focus_requests($b)) >= 2 }, 'new focus handshake');
        sf_still(sub { $b->destroy }, $a, 'destroy client during negotiation');
        my $replacement = sf_window();
        sf_expect($replacement, 'replacement under stationary pointer');
    });

    sf_test('cooperative and unresponsive WM_TAKE_FOCUS clients', $legacy, sub {
        my $a = sf_window(); sf_expect($a, 'ordinary client');
        my $b = sf_window(take_focus => 1);
        for (1 .. 3) {
            sf_move(1000, 300); sf_expect($b, 'cooperative client accepts focus');
            sf_move(200, 300); sf_expect($a, 'leave cooperative client');
        }
        $b->destroy;
        my $c = sf_window(take_focus => 0);
        sf_move(1000, 300);
        sf_wait(sub { scalar focus_requests($c) }, 'unresponsive client receives request');
        my $count = scalar focus_requests($c);
        sf_cmd('nop') for 1 .. 5;
        sleep .05;
        is(scalar(focus_requests($c)), $count, 'unanswered request does not create a retry loop');
        sf_expect(undef, 'unresponsive client leaves application input neutral', owner => $c);
    });

    sf_test('tab and stack titles', $legacy, sub {
        my ($a, $b) = sf_pair();
        for my $layout ('tabbed', 'stacking') {
            sf_cmd("layout $layout");
            for my $w ($a, $b, $a) {
                my $r = sf_node($w)->{deco_rect};
                sf_move($r->{x} + int($r->{width}/2), $r->{y} + int($r->{height}/2));
                sf_expect($w, "$layout title selects its client");
            }
        }
    });

    sf_test('tab representing a split group', $legacy, sub {
        my ($a, $b) = sf_pair();
        sf_cmd('focus; split v', $a);
        my $c = sf_window();
        sf_wait(sub { sf_rect($a)->{height} < 500 }, 'nested split mapped');
        sf_cmd('focus; focus parent; focus parent; layout tabbed', $a);
        sf_move(100, 8); sf_expect(undef, 'group tab selects group, not a historical leaf');
        my $tree = i3->get_tree->recv;
        my @queue = ($tree); my $focused;
        while (my $n = shift @queue) {
            $focused = $n if $n->{focused};
            push @queue, @{$n->{nodes}}, @{$n->{floating_nodes}};
        }
        is_deeply([sort map { $_->{window} } @{$focused->{nodes}}], [sort($a->id, $c->id)],
            'the hovered split group is the focused container');
        sf_move(1000, 8); sf_expect($b, 'sibling application tab');
        sf_move(100, 8); sf_expect(undef, 'return to group title');
        sf_move(200, 650); sf_expect($c, 'enter visible lower client inside group');
    });

    sf_test('panel appearance and resizing change workarea', $legacy, sub {
        my ($a, $b) = sf_pair();
        sf_cmd('layout splitv'); sf_move(300, 450); sf_expect($b, 'lower client before panel');
        my $point = sf_point();
        my $panel = sf_window(rect => [0, 0, 1280, 160],
            window_type => $x->atom(name => '_NET_WM_WINDOW_TYPE_DOCK'),
            before_map => sub { sf_prop32($_[0]->id, '_NET_WM_STRUT_PARTIAL', 'CARDINAL',
                0, 0, 160, 0, 0, 0, 0, 0, 0, 1279, 0, 0) });
        sf_expect($a, 'panel exposes upper client', point => $point);
        sf_still(sub {
            sf_prop32($panel->id, '_NET_WM_STRUT_PARTIAL', 'CARDINAL',
                0, 0, 20, 0, 0, 0, 0, 0, 0, 1279, 0, 0);
            $x->configure_window($panel->id, 4 | 8, 1280, 20); $x->flush;
        }, $b, 'shrinking panel exposes lower client');
        sf_move(300, 10); sf_expect(undef, 'hovering dock does not focus another application');
        sf_still(sub { $panel->destroy }, $a, 'panel disappears under pointer');
    });

    sf_test('dialog above fullscreen', $legacy, sub {
        my ($a, $b) = sf_pair();
        sf_cmd('fullscreen enable', $a);
        sf_move(640, 400); sf_expect($a, 'fullscreen before dialog');
        my $dialog = sf_window(transient_for => $a);
        sf_expect($dialog, 'dialog appears under stationary pointer', point => [640, 400]);
        is(sf_node($a)->{fullscreen_mode}, 1, 'owner stays fullscreen');
        sf_still(sub { $dialog->destroy }, $a, 'closing dialog returns input to fullscreen owner');
    }, extra => 'popup_during_fullscreen smart');

    sf_test('map and destroy burst', $legacy, sub {
        my $a = sf_window(); sf_expect($a, 'persistent client');
        sf_move(1000, 300); sf_expect($a, 'before burst');
        # Prepare clients before grabbing the server: the separate key observer
        # must be able to select events. Queue only maps/destroys inside the grab.
        my @brief;
        for (1 .. 20) {
            my $w = open_window(dont_map => 1); $w->_create; push @brief, $w;
        }
        my $last = sf_window(dont_map => 1);
        $x->grab_server;
        for my $w (@brief) { $w->map; $w->destroy; }
        $last->map;
        $x->ungrab_server; $x->flush;
        sf_expect($last, 'last surviving window owns focus', point => [1000, 300]);
    });
}

done_testing;
