use strict;
use warnings;
use Test::More;
use File::Temp ();
use Digest::SHA ();

our (%in, %config, %output, @executed);
BEGIN {
    $INC{'WebminCore.pm'} = __FILE__;
    *CORE::GLOBAL::readpipe = sub {
        my ($cmd) = @_;
        die "Unexpected command: $cmd" unless exists $output{$cmd};
        my ($exit, $text) = @{$output{$cmd}};
        $? = $exit << 8;
        return $text;
    };
}
sub init_config {}
sub foreign_require {}
sub get_module_acl { () }
sub error { die $_[0] }
sub html_escape { $_[0] }
sub ui_columns_start { '' }
sub ui_columns_row { join '|', @{$_[0]} }
sub ui_columns_end { '' }
sub ui_form_start { '' }
sub ui_form_end { '' }
sub ui_hidden { "<$_[0]=$_[1]>" }
sub ui_checkbox { $_[2] }
sub ui_textbox { '' }
sub ui_submit { $_[0] }
require './zfsmanager-lib.pl';
require './snapshot-backup.pl';
require './replace-device.pl';
require './smart-monitor.pl';
$config{csrf_secret} = 'test-secret';

is(smart_temperature("194 Temperature_Celsius 0x0022 100 099 000 Old_age Always - 48 (Min/Max 12/49)"), '48 C', 'ATA');
is(smart_temperature("Temperature: 41 Celsius"), '41 C', 'NVMe');
is(smart_temperature("Current Drive Temperature:  36 C"), '36 C', 'SAS');
is(smart_level('45 C', 'PASSED'), 'WARNING', 'warning threshold');
is(smart_level('55 C', 'PASSED'), 'CRITICAL', 'critical threshold');
is(smart_level('30 C', 'FAILED'), 'FAILED', 'failed health overrides temperature');
is(smart_level('-', 'Unknown'), 'UNKNOWN', 'no fabricated temperature');
{
    local @config{qw(smart_warn smart_critical)} = (50,60);
    is(smart_level('48 C', 'PASSED'), 'OK', 'custom limits');
}
my $hot = {disk => '/dev/ada1', level => 'WARNING', temp => '47 C', health => 'PASSED'};
my $state = {'tank/ada1' => $hot};
{
    my $rows = {
        'tank/a' => $hot, 'tank/b' => {%$hot, temp => '48 C'},
        'tank/c' => {%$hot, disk => '/dev/ada2', temp => '30 C', level => 'OK'},
        'tank/d' => {%$hot, disk => '/dev/ada3', temp => '-', level => 'UNKNOWN', health => 'Unknown'},
    };
    my $s = smart_summary($rows);
    is_deeply([@$s{qw(total healthy measured average max)}], [3,1,2,'39.0',48], 'count physical disks once and exclude missing temperatures');
    is_deeply($s->{hottest}, ['/dev/ada1'], 'highest temperature identifies device');
    is_deeply($s->{alerts}, ['/dev/ada1','/dev/ada3'], 'preserve warnings and unknowns');
    my $now = 1766236800;
    my $cmd = smart_cron_command('/etc/webmin', '/usr/bin/perl', 'zfsmanager');
    my $next = next_smart_check("*/5 * * * * $cmd", $now + 67);
    is($next, $now + 300, 'next five-minute boundary after manual check');
    is(scalar next_smart_check("# */5 * * * * $cmd", $now), undef, 'disabled cron ignored');
    is(scalar next_smart_check("*/5 * * * * /other", $now), undef, 'unrelated jobs ignored');
    is(scalar next_smart_check("*/0 * * * * $cmd", $now), undef, 'invalid schedule ignored');
    is(next_smart_check("0,5,10,15,20,25,30,35,40,45,50,55 * * * * $cmd", $now), $now + 300, 'Webmin minute list');
    my $schedule = "*/5 * * * * $cmd";
    my $html = ui_smart_summary($rows, $now, $now + 1, $schedule);
    like($html, qr/SMART monitoring active/, 'fresh with confirmed schedule');
    like($html, qr/39\.0 &deg;C.*2 of 3.*48 &deg;C.*ada1/, 'summary shows sensor coverage and peak');
    like($html, qr/Next scheduled check/, 'next run visible');
    like(ui_smart_summary($rows, $now, $now + 901, $schedule), qr/readings stale/, 'old readings marked stale');
    like(ui_smart_summary($rows, $now, $now, undef), qr/Unverified/, 'no guessed schedule');
    like(ui_smart_summary({}, $now, $now, $schedule), qr/No disks reported/, 'empty data is not healthy');
    is(smart_summary({'tank/x' => $rows->{'tank/d'}})->{average}, undef, 'no fabricated zero average');
}
like((smart_changes({}, $state))[0], qr/WARNING.*47 C/, 'first alert');
is_deeply([smart_changes($state, $state)], [], 'no duplicate');
like((smart_changes($state, {'tank/ada1' => {%$hot, level => 'OK', temp => '38 C'}}))[0], qr/RECOVERED/, 'recovery');
{
    no warnings qw(once redefine);
    my $dir = File::Temp->newdir();
    local *collect_smart_readings = sub { return {'tank/ada1' => {%$hot, level => 'OK'}} };
    run_smart_monitor("$dir");
    is(read_smart_state("$dir")->{'tank/ada1'}{level}, 'OK', 'monitor persists state');
}

{
    no warnings qw(once redefine);
    my $dir = File::Temp->newdir();
    my $data = "binary\0\r\n" x 150000;
    local *open_snapshot_stream = sub {
        open my $fh, '<', \$data or die $!;
        return $fh;
    };
    my ($path, $size, $hash) = backup_snapshot('tank@one', "$dir", 'one.gz');
    is($hash, Digest::SHA::sha256_hex($data), 'verified multi-block binary stream');
    is($size, -s $path, 'reported size');
    my $restored = '';
    IO::Uncompress::Gunzip::gunzip($path => \$restored) or die 'gunzip failed';
    ok($restored eq $data, 'exact round trip');
    eval { backup_snapshot('tank@one', "$dir", 'one.gz') };
    like($@, qr/already exists/, 'no overwrite');
    eval { backup_snapshot('tank@one', "$dir", '../other.gz') };
    like($@, qr/Invalid backup filename/, 'no relative paths');
    $data = '';
    eval { backup_snapshot('tank@one', "$dir", 'empty.gz') };
    like($@, qr/Empty snapshot/, 'reject empty stream');
    local *open_snapshot_stream = sub {
        open my $fh, '-|', $^X, '-e', 'print(123);exit(1)' or die $!;
        return $fh;
    };
    eval { backup_snapshot('tank@one', "$dir", 'bad.gz') };
    like($@, qr/zfs send failed/, 'reject failed producer even with partial output');
    opendir my $dh, "$dir" or die $!;
    is_deeply([grep { !/^\.\.?$/ } readdir $dh], ['one.gz'], 'no partial or temporary files');
    closedir $dh;
}

my $status = "pool: tank\nconfig:\n\n NAME STATE READ WRITE CKSUM\n tank ONLINE 0 0 0\n   mirror-0 ONLINE 0 0 0\n     ada1 ONLINE 0 0 0\n     ada2 ONLINE 0 0 0\nerrors: No known data errors\n";
$output{"zpool status 'tank' 2>&1"} = [0, $status];
$output{"zpool status -g 'tank' 2>&1"} = [0, $status =~ s/ada1/1234567890123456789/r];
is_deeply([replacement_source('tank', 'ada1')], ['1234567890123456789', 'ONLINE'], 'vdev GUID from tree');
eval { replacement_source('tank', 'missing') };
like($@, qr/uniquely identify/, 'missing vdev blocked');
my $old = {name=>'ada1',path=>'/dev/ada1',disk=>'/dev/ada1',model=>'Drive',temp=>'40 C',serial=>'OLD',bytes=>1000};
my $new = {%$old, name=>'/dev/ada3', path=>'/dev/ada3',disk=>'/dev/ada3',serial=>'NEW'};
for my $invalid ({serial=>'OLD'}, {serial=>'-'}, {bytes=>999}, {disk=>'/dev/ada1'}) {
    eval { replacement_token('tank', '123', 'ONLINE', $old, {%$new,%$invalid}) };
    ok($@, 'unsafe candidate rejected');
}
sub replace_request {
    local %in = (pool=>'tank', vdev=>'ada1', new=>'/dev/ada3', @_);
    my $html = '';
    local *STDOUT;
    open STDOUT, '>', \$html or die $!;
    preview_or_replace_device();
    return $html;
}
{
    no warnings qw(once redefine);
    local *storage_lock = sub { 1 };
    local *replacement_candidates = sub { return {'/dev/ada3'=>'Drive'} };
    local *replacement_details = sub { return $_[0] eq 'ada1' ? $old : $new };
    local *check_replacement_media = sub {};
    local *disk_smart_output = sub { 'SMART Health Status: OK' };
    local *ui_cmd = sub { push @executed, $_[1] };
    my $html = replace_request(confirm=>'yes');
    is(scalar @executed, 0, 'cannot skip preview');
    my ($token) = $html =~ /<replacement_token=([a-f0-9]+)>/;
    ok($token, 'signed preview');
    my %confirm = (confirm=>'yes', replacement_token=>$token);
    replace_request(%confirm, serial=>'wrong');
    is(scalar @executed, 0, 'typed serial required');
    $new->{serial}='CHANGED';
    replace_request(%confirm, serial=>'CHANGED');
    is(scalar @executed, 0, 'changed device rejected');
    $new->{serial}='NEW';
    {
        my $probes=0;
        local $main::text{review_changed}='Changed media';
        local *check_replacement_media = sub { ++$probes == 1 ? '' : 'new UUID' };
        eval { replace_request(%confirm,serial=>'NEW') };
        like($@,qr/Changed media/,'last media check catches change during SMART probe');
        is(scalar @executed,0,'no replacement after late media change');
    }
    replace_request(%confirm, serial=>'NEW');
    is_deeply(\@executed, ["zpool replace 'tank' '1234567890123456789' '/dev/ada3'"], 'GUID replacement without force');
}
{
    local $^O = 'freebsd';
    my $path = '/dev/ada3';
    $output{"zdb -l '$path' 2>&1"} = [2, ''];
    $output{'gpart show 2>&1'} = [0, "=> 40 12222 ada1 GPT\n"];
    $output{"fstyp -u '$path' 2>&1"} = [1, "fstyp: $path: filesystem not recognized\n"];
    no warnings qw(once redefine);
    local *geom_disk = sub { +{ident=>'DISK3', sectorsize=>512, mediasize=>8192, mode=>'r0w0e0'} };
    $output{'mount -p'} = [0, "tank / zfs rw 0 0\n"];
    $output{'swapinfo -k'} = [0, "Device 1K-blocks\n"];
    $output{'glabel status 2>/dev/null'} = [0, "gpt/BUSY N/A ada3\n"];
    ok(eval { check_replacement_media($path); 1 }, 'FreeBSD blank replacement');
    $output{'mount -p'} = [0, "/dev/gpt/BUSY /mnt ufs rw 0 0\n"];
    eval { check_replacement_media($path) };
    like($@, qr/mounted/, 'mounted GPT alias rejected');
    $output{'gpart show 2>&1'} = [0, "=> 40 12222 ada3 GPT\n"];
    eval { check_replacement_media($path) };
    like($@, qr/partition table/, 'partitioned disk rejected');
    $output{"zdb -l '$path' 2>&1"} = [0, 'pool_guid: 321'];
    eval { check_replacement_media($path) };
    like($@, qr/ZFS label/, 'inactive ZFS labels rejected');
}
{
    local $^O = 'linux';
    $output{"zdb -l '/dev/sdb' 2>&1"} = [2, ''];
    $output{"lsblk -nro TYPE,FSTYPE,MOUNTPOINT,RO '/dev/sdb' 2>&1"} = [0, "disk   0\n"];
    $output{"wipefs -n -o TYPE --noheadings '/dev/sdb' 2>&1"} = [0, ''];
    ok(eval { check_replacement_media('/dev/sdb'); 1 }, 'Linux blank replacement');
    $output{"wipefs -n -o TYPE --noheadings '/dev/sdb' 2>&1"} = [0, "gpt\n"];
    eval { check_replacement_media('/dev/sdb') };
    like($@, qr/signatures/, 'Linux signature rejected');
    $output{"lsblk -nro TYPE,FSTYPE,MOUNTPOINT,RO '/dev/sdb' 2>&1"} = [0, "disk   0\npart ext4 /mnt 0\n"];
    eval { check_replacement_media('/dev/sdb') };
    like($@, qr/children/, 'mounted partition rejected');
}
done_testing();
