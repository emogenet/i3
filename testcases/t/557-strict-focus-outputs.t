#!perl
# vim:ts=4:sw=4:expandtab
# Real RandR monitor changes on the runner's X server, as in 533-randr15.t.
# These exercise output migration/geometry, not physical cable/driver behavior.
use i3test i3_autostart => 0;
use i3test::StrictFocus;

my @monitors;
sub randr {
    system('xrandr', @_) == 0 or die "xrandr @_ failed: $?";
}
sub split_outputs {
    my ($physical) = map { $_->{name} } grep { $_->{active} } @{i3->get_outputs->recv};
    randr('--setmonitor', 'strict-left', '640/170x800/210+0+0', $physical);
    push @monitors, 'strict-left';
    randr('--setmonitor', 'strict-right', '640/170x800/210+640+0', 'none');
    push @monitors, 'strict-right';
    # IPC here establishes the fixture, before the transition being tested.
    sf_wait(sub {
        my @active = grep { $_->{active} } @{i3->get_outputs->recv};
        return @active == 2 && (grep { $_->{name} eq 'strict-right' } @active);
    }, 'two logical monitors');
}
sub remove_monitor {
    my ($name) = @_;
    randr('--delmonitor', $name);
    @monitors = grep { $_ ne $name } @monitors;
}
sub cleanup {
    my @remove = reverse @monitors;
    remove_monitor($_) for @remove;
}
sub right_clients {
    sf_move(1000, 300);
    sf_cmd('workspace strict-b; layout splith');
    my $c = sf_window(); sf_expect($c, 'first client on right output');
    my $d = sf_window(); sf_expect($d, 'right tile on right output');
    return ($c, $d);
}

for my $legacy ('yes', 'no') {
    sf_test('monitor geometry changes under stationary pointer', $legacy, sub {
        my ($a, $b) = sf_pair();
        split_outputs();
        sf_move(450, 300); sf_expect($b, 'right tile of half-width monitor');
        sf_still(sub { remove_monitor('strict-right') }, $b, 'remove empty neighboring monitor');
        sf_still(sub { remove_monitor('strict-left') }, $a, 'full-width desktop exposes left tile');
    }, randr => 1, cleanup => \&cleanup);

    sf_test('remove occupied pointed-at output and restore geometry', $legacy, sub {
        my ($a, $b) = sf_pair();
        split_outputs();
        my ($c, $d) = right_clients();
        sf_still(sub { remove_monitor('strict-right') }, undef, 'pointer outside remaining active monitor');
        my $point = sf_point();
        remove_monitor('strict-left');
        # Workspace migration can select either surviving workspace. Inspect
        # the X hierarchy, independently of i3 focus, to identify what is visible.
        my $visible;
        sf_wait(sub {
            my %path = map { $_ => 1 } sf_path();
            ($visible) = grep { $path{$_->id} } ($a, $b, $c, $d);
            return $visible;
        }, 'restored monitor exposes a client');
        sf_expect($visible, 'restored occupied desktop follows pointer', point => $point);
    }, randr => 1, cleanup => \&cleanup);

    sf_test('cross-output requests cannot warp or steal focus', $legacy, sub {
        my ($a, $b) = sf_pair();
        split_outputs();
        my ($c, $d) = right_clients();
        sf_move(200, 300); sf_expect($a, 'pointer on left output');
        sf_still(sub { sf_cmd('focus', $d) }, $a, 'cross-output IPC focus request');
        sf_still(sub { sf_message($d, '_NET_ACTIVE_WINDOW', 2) }, $a, 'cross-output pager activation');
        sf_still(sub { sf_cmd('workspace strict-b') }, $a, 'request already-visible remote workspace');
        sf_still(sub { remove_monitor('strict-right') }, $a, 'remove occupied remote output');
    }, randr => 1, cleanup => \&cleanup);

    sf_test('global fullscreen across outputs', $legacy, sub {
        my ($a, $b) = sf_pair();
        split_outputs();
        my ($c, $d) = right_clients();
        sf_still(sub { sf_cmd('fullscreen enable global', $a) }, $a, 'fullscreen covers both outputs');
        sf_still(sub { sf_cmd('fullscreen disable', $a) }, $d, 'global fullscreen exit exposes right output');
    }, randr => 1, cleanup => \&cleanup);
}

done_testing;
