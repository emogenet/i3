#!perl
# vim:ts=4:sw=4:expandtab
#
# Change only a temporary include owned by this testcase. Keep the same
# windows and i3 process alive while switching between focus policies.
use i3test i3_autostart => 0;
use File::Temp qw(tempfile);

my ($fh, $path) = tempfile(TMPDIR => 1, UNLINK => 1);
print $fh "strict-focus-follows-mouse no\n";
close $fh or die $!;
my $pid = launch_with_config(<<CONFIG);
font -misc-fixed-medium-r-normal--13-120-75-75-C-70-iso10646-1
fake-outputs 1000x700+0+0
focus_follows_mouse no
include $path
CONFIG

sub reload_mode {
    my ($mode) = @_;
    open my $out, '>', $path or die $!;
    print $out "strict-focus-follows-mouse $mode\n" if defined $mode;
    close $out or die $!;
    cmd 'reload';
}

$x->root->warp_pointer(250, 350);
sync_with_i3;
my $left = open_window;
my $right = open_window;
is($x->input_focus, $right->id, 'legacy focus initially follows new window');
for my $mode ('no', undef) {
    reload_mode('yes');
    is($x->input_focus, $left->id, 'enabling strict mode rechecks stationary pointer');
    $x->root->warp_pointer(750, 350);
    is($x->input_focus, $right->id, 'pointer controls focus after reload');
    $x->root->warp_pointer(250, 350);
    is($x->input_focus, $left->id, 'pointer returns to left tile');

    reload_mode($mode);
    my $label = defined($mode) ? 'explicit no' : 'removed option';
    cmd '[id=' . $right->id . '] focus';
    is($x->input_focus, $right->id, "$label restores command focus");
    $x->root->warp_pointer(750, 350);
    sync_with_i3;
    $x->root->warp_pointer(250, 350);
    is($x->input_focus, $right->id, "$label restores focus_follows_mouse no");
}
exit_gracefully($pid);
done_testing;
