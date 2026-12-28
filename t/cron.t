use strict;
use warnings;
use Test::More;
use File::Temp ();
use File::Path qw(make_path);
use File::Copy qw(copy);
use Cwd qw(abs_path);

BEGIN { $INC{'WebminCore.pm'} = __FILE__ }
sub init_config {}
sub foreign_require {}
sub get_module_acl { () }
require './zfsmanager-lib.pl';
require './smart-monitor.pl';

my $dir = File::Temp->newdir(DIR => '.', TEMPLATE => 'cron test XXXXXXXX');
my $base = abs_path("$dir");
local $ENV{MINISERV_CONFIG};
delete $ENV{MINISERV_CONFIG};
my $command = smart_cron_command($base, $^X, 'zfsmanager');
unlike($command, qr/webmin-\d/, 'cron does not embed a Webmin release');
unlike($command, qr/[%\r\n]/, 'single cron command without special percent signs');
like($command, qr/miniserv\.conf/, 'reads Webmin configuration');
my $generated = smart_cron_command($base, $^X, 'zfsmanager', "$base/miniserv.conf", "$base/var");
unlike($generated, qr/MINISERV_CONFIG/, 'do not export the CGI marker from the Webmin page');
like($generated, qr/WEBMIN_VAR=/, 'pass Webmin state directory to cron');

# Exercise the actual CLI entry point, including commands saved before 0.31.
my $test_module = "$base/zfsmanager";
make_path($test_module, "$base/var");
copy('smart-monitor.pl', "$test_module/smart-monitor.pl") or die $!;
open my $lib, '>', "$test_module/zfsmanager-lib.pl" or die $!;
print {$lib} <<'LIB';
die "Security Warning: CGI marker reached init_config" if exists $ENV{MINISERV_CONFIG};
our $module_var_directory = $ENV{WEBMIN_VAR};
sub pool_status_output { 'no pools available' }
1;
LIB
close $lib or die $!;
{
    local $ENV{WEBMIN_CONFIG} = $base;
    local $ENV{WEBMIN_VAR} = "$base/var";
    local $ENV{MINISERV_CONFIG} = "$base/miniserv.conf";
    local $ENV{REQUEST_METHOD};
    delete $ENV{REQUEST_METHOD};
    is(system($^X, "$test_module/smart-monitor.pl"), 0, 'old cron environment starts actual monitor');
    ok(-s "$base/var/smart-state.json", 'monitor wrote its state');
}
if ($^O eq 'MSWin32') {
    done_testing();
    exit;
}

for my $version (qw(2.680 2.700)) {
    my $module = "$base/webmin-$version/zfsmanager";
    make_path($module);
    open my $script, '>', "$module/smart-monitor.pl" or die $!;
    print {$script} 'print "'.$version.'";';
    close $script or die $!;
}
sub run_cron {
    my ($settings) = @_;
    open my $cfg, '>', "$base/miniserv.conf" or die $!;
    print {$cfg} $settings;
    close $cfg or die $!;
    return scalar `$command 2>&1`;
}
is(run_cron("root=$base/webmin-2.680\n"), '2.680', 'initial installation');
is(run_cron("root=$base/webmin-2.700\n"), '2.700', 'same cron follows upgraded Webmin');
is(run_cron("extraroot_0=$base/webmin-2.680\nroot=$base/webmin-2.700\n"), '2.700', 'primary root wins');
is(run_cron("root=$base/empty\nextraroot_0=$base/webmin-2.700\n"), '2.700', 'additional root');
like(run_cron("root=$base/missing\n"), qr/Cannot locate SMART monitor/, 'no guessing when missing');
done_testing();
