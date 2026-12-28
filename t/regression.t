use strict;
use warnings;
use Test::More;

our (%config, %in, %text, @commands, $inventory, %acl);
our ($upgrade_list, $pool_props);
BEGIN {
    $INC{'WebminCore.pm'} = __FILE__;
    *CORE::GLOBAL::readpipe = sub {
        my ($cmd) = @_;
        push @commands, $cmd;
        $? = 0;
        return $pool_props if $cmd =~ /^zpool get /;
        if ($cmd eq 'zpool upgrade 2>/dev/null') {
            $? = 256 unless defined $upgrade_list;
            return $upgrade_list;
        }
        return "gpt/DOWN N/A ada1p2\ngpt/cache-log N/A da12p1\n" if $cmd =~ /^glabel status/;
        return <<'STATUS' if $cmd =~ /^zpool status/;
pool: DOWN
state: ONLINE
config:
        NAME STATE READ WRITE CKSUM
        DOWN ONLINE 0 0 0
          mirror-0 ONLINE 0 0 0
            gpt/DOWN ONLINE 0 0 0
            ada3 ONLINE 0 0 0
          ada4 ONLINE 0 0 0
errors: No known data errors
STATUS
        return "DOWN\t16T\t8T\t8T\n" if $cmd =~ /^zpool list/;
        return "SMART overall-health self-assessment test result: PASSED\n" if $cmd =~ /^smartctl /;
        return $inventory if $cmd =~ /^zfs list -H -p/;
        return "DOWN\tfilesystem\t8T\t8T\t8T\t/DOWN\nDOWN/vol\tvolume\t1T\t2T\t1T\t-\n"
            if $cmd eq "zfs list -H -o 'name,type,used,avail,refer,mountpoint' -t filesystem,volume -r 'DOWN'";
        return "tank\@one\t1K\t2K\n" if $cmd =~ /^zfs list -t snapshot/;
        return "tank\t1K\t2K\t3K\t/data/my files\n" if $cmd =~ /^zfs list/;
        if ($cmd =~ /^zfs diff/) { $? = 256; return 'diff failed'; }
        if ($cmd =~ /^zfs destroy/) {
            $? = 256;
            return "dependent clones\n";
        }
        return "informational output\n" if $cmd =~ /^success /;
        if ($cmd =~ /^failure /) { $? = 256; return (); }
        die "Unexpected command: $cmd";
    };
}
sub init_config {}
sub foreign_require {}
sub get_module_acl { return %acl; }
sub ReadParse {}
sub ui_print_header {}
sub ui_print_footer {}
sub ui_table_start { '' }
sub ui_table_end { '' }
sub ui_columns_start { '' }
sub ui_columns_row { join '|', @{$_[0]} }
sub ui_form_start { '' }
sub ui_form_end { '' }
sub ui_submit { $_[0] }
sub ui_checkbox { $_[2] }
sub ui_hidden { "<$_[0]=$_[1]>" }
sub ui_columns_end { '' }
sub html_escape { $_[0] }
sub urlize { $_[0] }
sub error { die $_[0] }
require './zfsmanager-lib.pl';

{
    local $^O = 'freebsd';
    for my $dev ('gpt/DOWN', '/dev/gpt/DOWN', 'ada1p2') {
        is_deeply([disk_paths($dev)], ['/dev/ada1p2', '/dev/ada1'], $dev);
    }
    is((disk_paths('ada1'))[1], '/dev/ada1', 'whole disk retains its number');
    is((disk_paths('gpt/cache-log'))[1], '/dev/da12', 'label containing group names');
    is((disk_paths('da2s1a'))[1], '/dev/da2', 'BSD slice');
    is(scalar @commands, 1, 'one glabel lookup');
    for my $group (qw(mirror-0 raidz2-1 logs cache special spares replacing-2)) {
        is((get_disk_details($group))[5], '-', $group);
    }
    is((get_disk_details('gpt/absent-test-device'))[5], '-', 'unknown disk');
}
{
    local $^O = 'linux';
    is((disk_paths('sda12'))[1], '/dev/sda', 'SATA partition');
    is((disk_paths('/dev/nvme0n1p2'))[1], '/dev/nvme0n1', 'NVMe partition');
    is((disk_paths('mmcblk0'))[1], '/dev/mmcblk0', 'whole MMC disk');
}

sub run_request {
    local %in = (csrf_token => csrf_token(), @_);
    local $ENV{REQUEST_METHOD} = 'POST';
    local $^O = 'freebsd';
    no warnings qw(redefine once);
    local *ui_cmd = sub { push @commands, $_[1] };
    my $html = '';
    local *STDOUT;
    open STDOUT, '>', \$html or die $!;
    do './cmd.cgi';
    die $@ if $@;
    return $html;
}
{
    no warnings qw(redefine once);
    local $^O = 'freebsd';
    local %in = (pool => 'DOWN');
    local %config = (list_zpool => 'size,alloc,free', list_zfs => 'used,avail,refer,mountpoint',
                     pool_properties => 1, csrf_secret => 'test-only');
    local *ui_zpool_properties = sub { return {version => {value => '-'}, 'feature@lz4_compress' => {value => 'active'}} };
    local *ui_table_row = sub { join '|', @_ };
    local *ui_columns_start = sub { join('|', @{$_[0]}) };
    local *ui_columns_row = sub { join('|', @{$_[0]}) };
    local *get_disk_details = sub {
        my (undef, $disk) = disk_paths($_[0]);
        return ('Model', 'Serial', '48C', '16T', 'DOWN', $disk || '-');
    };
    my @smart;
    local *get_smart_status = sub { push @smart, $_[0]; return ''; };
    my $page = '';
    local *STDOUT;
    open STDOUT, '>', \$page or die $!;
    do './status.cgi';
    die $@ if $@;
    like($page, qr/Device Name\|Device Path\|Label\|State/, 'pool header');
    like($page, qr{DOWN/vol</a>\|volume\|1T\|2T\|1T\|-}, 'volume shown with type and no mountpoint link');
    like($page, qr{gpt/DOWN</a>\|/dev/ada1\|DOWN\|<span class='zm-success' [^>]+>ONLINE</span>}, 'pool row');
    is($smart[1], '/dev/ada1', 'SMART uses the displayed path');
    like($page, qr/>ada4<\/a>/, 'standalone disk after mirror');
    like($page, qr/Pool already at v5000/, 'current format shown on pool page');
    unlike($page, qr/Upgrade pool/, 'no redundant upgrade button');
    is(scalar(grep { /^zpool upgrade/ } @commands), 0, 'current pool needs no extra command');
    is(scalar(grep { /^zpool status/ } @commands), 1, 'one status call for pool, topology and scrub');
    is(scalar(grep { /^zfs list/ } @commands), 1, 'one dataset list on pool page');
}
{
    my %cache;
    disk_smart_output('/dev/ada1', \%cache);
    disk_smart_output('/dev/ada1', \%cache);
    is(scalar(grep { /^smartctl / } @commands), 1, 'one SMART call per disk in a request');
    disk_smart_output('/dev/ada1', {});
    is(scalar(grep { /^smartctl / } @commands), 2, 'new request gets fresh SMART data');
}
%config = (snap_destroy => 1, list_snap => 'used,refer', list_zfs => 'used,avail,refer,mountpoint');
my %datasets = list_zfs();
is($datasets{tank}{mountpoint}, '/data/my files', 'mountpoint with spaces');
eval { diff('tank@one') };
like($@, qr/diff failed/, 'failed comparison is not an empty diff');
%text = (cmd_error => 'ERROR', cmd_success => 'SUCCESS');
$config{csrf_secret} = 'test-secret';
{
    local $config{snap_properties}=1;
    local $config{show_snap}=1;
    local $text{tab_snap}='Snapshots';
    local $text{snap_invalid}='Invalid source';
    local @commands;
    my %form=(cmd=>'snapshot',zfs=>'tank/data',snap=>'first');
    run_request(%form);
    is_deeply(\@commands,["zfs snapshot 'tank/data\@first'"],'snapshot applies only to the selected dataset');
    for my $invalid ({pool=>'tank2'}, {zfs=>'tank/data@older'}, {zfs=>'-r'}, {zfs=>'tank//data'}) {
        eval {run_request(%form,%$invalid)};
        ok($@,'invalid snapshot source blocked');
    }
    local $acl{uzfs_properties}=0;
    eval {run_request(%form)};
    ok($@,'snapshot creation checks permissions again');
    is(scalar @commands,1,'invalid requests do not execute');
}
{
    local $config{pool_properties} = 1;
    local $upgrade_list = <<'LIST';
This system supports ZFS pool feature flags.
VER  POOL
---  ------------
28   OLD
POOL  FEATURE
---------------
DOWN2
      unrelated
DOWN
      large_blocks
      optional(*)
OTHER
      another
LIST
    my $state = {pool => 'DOWN', state => 'ONLINE'};
    my $props = { version => {value => '-'}, map { 'feature@'.$_ => {value => 'disabled'} }
                  qw(large_blocks optional another unrelated) };
    my $result = pool_upgrade_info('DOWN', $props, $state);
    ok($result->{available}, 'automatic feature upgrade is available');
    like($result->{message}, qr/v5000.*large_blocks$/, 'only eligible features of this exact pool');
    unlike($result->{message}, qr/optional|another|unrelated/, 'manual-only and other pool features excluded');
    my $old = {version => {value => 28}};
    like(pool_upgrade_info('OLD', $old, {pool => 'OLD', state => 'ONLINE'})->{message}, qr/v28 to v5000/, 'legacy target');
    ok(!pool_upgrade_info('DOWN', $old, $state)->{available}, 'legacy entry must match pool');
    for my $block ({readonly => {value => 'on'}}, {compatibility => {value => 'legacy'}},
                   {compatibility => {value => 'grub2'}}) {
        ok(!pool_upgrade_info('DOWN', {%$props, %$block}, $state)->{available}, 'restricted upgrade hidden');
    }
    ok(pool_upgrade_info('DOWN', {%$props, compatibility => {value => 'grub2'}},
       {%$state, action => "Enable all features using 'zpool upgrade'."})->{available}, 'profile-approved upgrade');
    local $pool_props = "DOWN\tversion\t-\tdefault\nDOWN\tfeature\@large_blocks\tdisabled\tlocal\n";
    my %request = (cmd => 'upgrade', pool => 'DOWN', confirm => 'yes');
    run_request(%request);
    is($commands[-1], "zpool upgrade 'DOWN'", 'eligible request reaches command handler');
    $upgrade_list =~ s/large_blocks/large_blocks(*)/;
    like(run_request(%request), qr/No upgrade available/, 'manual features alone cannot trigger upgrade');
    $upgrade_list = undef;
    like(run_request(%request), qr/Unable to determine/, 'failed probe reports unknown');
    $pool_props =~ s/disabled/enabled/;
    like(run_request(%request), qr/Pool already at/, 'recheck when pool has already been upgraded');
    is(scalar(grep { /^zpool upgrade 'DOWN'/ } @commands), 1, 'stale or ineligible requests cannot execute');
}
$config{zfs_properties} = $config{zfs_destroy} = $config{pool_destroy} = 1;
$inventory = "tank\tfilesystem\t10\t1\t1024\t512\t-\t-\t/tank\n".
             "tank\@one\tsnapshot\t11\t2\t10\t512\t-\t0\t-\n";
sub preview_token {
    my $html = run_request(@_);
    my ($token) = $html =~ /<preview_token=([a-f0-9]+)>/;
    die "No preview token: $html" unless $token;
    return $token;
}
my %batch = (cmd => 'multisnap', select => 'tank@one;');
my $html = run_request(%batch, confirm => 'yes', preview_token => preview_token(%batch));
like($html, qr/ERROR dependent clones/, 'one-line error is reported');
is($commands[-1], "zfs destroy 'tank\@one' 2>&1", 'batch preserves dependent clones');
my %single = (cmd => 'snpdestroy', snapshot => 'tank@one');
run_request(%single, confirm => 'yes', preview_token => preview_token(%single));
is($commands[-1], "zfs destroy 'tank\@one'", 'single deletion preserves dependent clones');
my %rollback = (cmd => 'rollback', snapshot => 'tank@one');
eval { run_request(%rollback, csrf_token => 'wrong') };
like($@, qr/invalid CSRF/, 'rollback checks CSRF');
eval { run_request(%rollback, snapshot => 'tank') };
like($@, qr/Invalid target/, 'reject dataset instead of snapshot');
{
    local $config{rollback} = 0;
    eval { run_request(%rollback) };
    like($@, qr/disabled/, 'rollback switch');
}
like(run_request(%rollback, confirm => 'yes'), qr/Rollback preview/, 'confirmation cannot skip preview');
my $token = preview_token(%rollback);
run_request(%rollback, preview_token => $token, confirm => 'yes');
is($commands[-1], "zfs rollback 'tank\@one'", 'restore latest snapshot');
$inventory .= "tank\@two\tsnapshot\t12\t3\t5\t512\t-\t0\t-\n".
              "tank#later\tbookmark\t13\t4\t-\t-\t-\t-\t-\n";
like(run_request(%rollback, preview_token => $token, confirm => 'yes'), qr/updated preview/, 'stale approval rejected');
like(run_request(%rollback), qr/tank#later.*tank\@two/s, 'newer bookmarks and snapshots listed');
$token = preview_token(%rollback);
like(run_request(%rollback, preview_token => $token, confirm => 'yes'), qr/Complete all/, 'second confirmation required');
run_request(%rollback, preview_token => $token, confirm => 'yes', remove_newer => 'yes');
is($commands[-1], "zfs rollback -r 'tank\@one'", 'restore older snapshot with approval');
{
    local $acl{usnap_destroy} = 0;
    unlike(run_request(%rollback), qr/preview_token/, 'cannot remove newer snapshots without rights');
}
{
    local $acl{urollback} = 0;
    eval { run_request(%rollback) };
    like($@, qr/Access denied/, 'rollback ACL');
}
{
    local $inventory = $inventory;
    $inventory =~ s/\t5\t512\t-/\t5\t512\ttank\/clone/;
    like(run_request(%rollback), qr/dependent clones/, 'dependent clone blocks rollback');
    unlike(run_request(%rollback), qr/preview_token/, 'no confirmation when blocked');
}
my %pool = (cmd => 'pooldestroy', pool => 'tank');
{
    local $inventory = $inventory;
    $inventory =~ s/\t5\t512\t-\t0/\t5\t512\t-\t1/;
    like(run_request(%rollback), qr/active holds/, 'holds block rollback');
}
{
    local $inventory = $inventory."tank/child\tfilesystem\t15\t4\t10\t10\t-\t-\t/child\n".
        "tank/child\@one\tsnapshot\t16\t5\t5\t512\t-\t0\t-\n";
    unlike(run_request(%rollback), qr/tank\/child/, 'rollback excludes child snapshots');
    like(run_request(%single, force => '-r'), qr/tank\/child\@one/, 'recursive snapshot scope');
    unlike(run_request(%single, force => '-r'), qr/tank\@two/, 'recursive deletion excludes unrelated snapshots');
}
{
    local $inventory = 'invalid';
    eval { run_request(%pool, confirm => 'yes') };
    like($@, qr/Incomplete ZFS inventory/, 'fail closed if inventory cannot be parsed');
}
like(run_request(%pool), qr/entire pool.*tank\@one/s, 'pool inventory');
run_request(%pool, preview_token => preview_token(%pool), confirm => 'yes');
is($commands[-1], "zpool destroy 'tank'", 'pool deletion after preview');
{
    local $inventory = $inventory;
    $inventory =~ s/tank/tank\/data/g;
    my %ds = (cmd => 'zfsdestroy', zfs => 'tank/data');
    like(run_request(%ds), qr/Select recursive/, 'dependent snapshots block ordinary deletion');
    $ds{force} = '-r';
    run_request(%ds, preview_token => preview_token(%ds), confirm => 'yes');
    is($commands[-1], "zfs destroy -r 'tank/data'", 'recursive deletion after preview');
}
$config{snap_destroy} = 0;
eval { run_request(cmd => 'snpdestroy', snapshot => 'tank@one', confirm => 'yes') };
like($@, qr/disabled/, 'module configuration blocks disabled command');
{
    local *STDOUT;
    my $output = '';
    open STDOUT, '>', \$output or die $!;
    local %in = (cmd => 'test', confirm => 'yes');
    ok(ui_cmd('test', 'success'), 'output alone is not an error');
    ok(!ui_cmd('test', 'failure'), 'silent nonzero exit is an error');
}
done_testing();
