use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
our (%in,%config,%acl,%text,@calls,$snapshots,$alerts,$fail,$fail_counts);
our ($guids,$label,$no_datasets,$fail_snaps,$no_pools,$display_probes);
our ($module_name,$module_var_directory,$config_directory,$var_directory);
BEGIN {
    $INC{'WebminCore.pm'} = __FILE__;
    *CORE::GLOBAL::readpipe = sub { backquote_command($_[0]) };
}
sub backquote_command {
    my ($cmd) = @_;
    push @calls,$cmd;
    $? = 0;
    if ($fail || ($fail_counts && $cmd =~ /-t filesystem,volume/)) { $? = 256; return '<failed>'; }
    return "cd0 da11\n" if $cmd =~ /^sysctl -n kern.disks/;
    if ($cmd eq 'zpool list -H -o name,guid 2>/dev/null') {
        $? = 256 unless defined $guids;
        return $guids;
    }
    return '' if $cmd =~ /^(gmirror|gstripe) status/;
    return "gpt/abc N/A da0p1\n" if $cmd =~ /^glabel status/;
    return '' if $no_pools && $cmd =~ /^zpool list/;
    return "TESTPOOL\t4T\t1T\t3T\t8%\t25%\t1.00x\tONLINE\nTESTPOOL2\t8T\t4T\t4T\t3%\t50%\t1.12x\tONLINE\n"
        if $cmd eq "zpool list -H -o 'name,size,alloc,free,frag,cap,dedup,health'";
    return $alerts if $cmd eq 'zpool status -x 2>&1';
    return <<'STATUS' if $cmd eq 'zpool status 2>&1';
  pool: TESTPOOL
 state: ONLINE
config:
        NAME STATE READ WRITE CKSUM
        TESTPOOL ONLINE 0 0 0
          raidz2-0 ONLINE 0 0 0
            gpt/abc ONLINE 0 0 0
            da1p2 ONLINE 0 0 0
            da2p2 ONLINE 0 0 0
            da3p2 ONLINE 0 0 0
        logs
          da4 ONLINE 0 0 0
errors: No known data errors

  pool: TESTPOOL2
 state: ONLINE
config:
        NAME STATE READ WRITE CKSUM
        TESTPOOL2 ONLINE 0 0 0
          da5 ONLINE 0 0 0
errors: No known data errors
STATUS
    if ($cmd eq 'zfs list -H -p -t filesystem,volume -o name,type,used,avail') {
        return '' if $no_datasets;
        return "TESTPOOL\tfilesystem\t1024\t3072\nTESTPOOL2\tfilesystem\t512\t512\n".
            "TESTPOOL/vol\tvolume\t128\t512\nTESTPOOL/a\tfilesystem\t1024\t3072\n".
            join('',map {"TESTPOOL/a/child$_\tfilesystem\t512\t3072\n"} 1..10000);
    }
    if ($cmd =~ m{^zfs list -H -o 'name,type,used,avail,refer,mountpoint' '(TESTPOOL(?:/a|/vol)?)'$}) {
        my $name = $1;
        my $type = $name eq 'TESTPOOL/vol' ? 'volume' : 'filesystem';
        return "$name\t$type\t1T\t2T\t1T\t/$name\n";
    }
    if ($cmd eq 'zfs list -H -p -t snapshot -o name,creation') {
        $?=256 if $fail_snaps;
        return $snapshots;
    }
    if ($cmd =~ /^zfs list -H -o 'name,type,used,avail' -t filesystem,volume -r '(TESTPOOL2?)'$/) {
        my $pool = $1;
        return "$pool\tfilesystem\t1T\t2T\n$pool/a\tfilesystem\t8G\t2T\n".
               "$pool/a/photos\tfilesystem\t4G\t2T\n$pool/vol\tvolume\t1G\t-\n".
               "TESTPOOL22/other\tfilesystem\t1T\t2T\n";
    }
    return '' if $cmd eq "zfs list -t snapshot -H -o 'name,used,refer,creation' -s creation -r 'TESTPOOL2'";
    return '' if $cmd eq "zfs list -H -o 'name,type,used,avail,refer,mountpoint' 'TESTPOOL/gone'";
    if ($cmd =~ m{^zfs list -t snapshot -H -o 'name,used,refer,creation' -s creation -d1 '(TESTPOOL(?:/a|/vol)?)'$}) {
        return "$1\@local\t1K\t2K\tToday\n";
    }
    return "TESTPOOL/a\@one\t1K\t2K\tToday\n" if $cmd eq "zfs list -t snapshot -H -o 'name,used,refer,creation' -s creation -r 'TESTPOOL'";
    return "Geom name: da11\n   Mediasize: 8192\n   Mode: r1w1e2\n   rotationrate: 0\n   candelete: 1\n"
        if $cmd eq "geom disk list 'da11' 2>/dev/null";
    return 'done' if $cmd eq 'test-op 2>&1';
    die "Unexpected command: $cmd";
}
sub init_config {}
sub foreign_require {}
sub get_module_acl { %acl }
sub ReadParse {}
sub ui_print_header { print "<h2>$_[1]</h2>" if $in{create} }
sub ui_tabs_start { join '|',$_[2],map { $_->[1].' '.$_->[2] } @{$_[0]} }
sub ui_tabs_start_tab { '' }
sub ui_tabs_end_tab { '' }
sub ui_tabs_end { '' }
sub ui_print_footer {}
sub help_search_link { '' }
sub ui_alert_box { "<div class='$_[1]' style='$_[2]'>$_[0]</div>" }
sub ui_columns_start { '<table><thead><tr><th>'.join('</th><th>',@{$_[0]}).'</th></tr></thead><tbody>' }
sub ui_columns_row { '<tr><td>'.join('</td><td>',@{$_[0]}).'</td></tr>' }
sub ui_columns_end { '</tbody></table>' }
sub ui_table_start { $_[0] }
sub ui_table_row { ($_[0] // '').' '.$_[1] }
sub ui_table_end { '' }
sub ui_form_start { '' }
sub ui_form_end { '' }
sub ui_submit { $_[0] }
sub ui_button { "<button>$_[0]</button>" }
sub ui_filebox { '' }
sub ui_textbox { '' }
sub ui_select {
    my ($name,undef,$options) = @_;
    return '' unless $name =~ /^devs/;
    return "<select name='$name' multiple size='$_[3]' $_[7]>".join('',map {
        "<option value='$_->[0]'>".h($_->[1])."</option>"
    } @$options).'</select>';
}
sub ui_checkbox { $_[2] }
sub select_all_link { '' }
sub select_invert_link { '' }
sub ui_hidden { "<$_[0]=$_[1]>" }
sub urlize { $_[0] }
sub html_escape {
    my $s = shift;
    $s =~ s/&/&amp;/g;
    $s =~ s/</&lt;/g;
    $s =~ s/>/&gt;/g;
    return $s;
}
sub text {
    my ($key,@args) = @_;
    my $s = $text{$key};
    $s =~ s/\$(\d+)/$args[$1-1]/ge;
    return $s;
}
sub error { die $_[0] }
require './zfsmanager-lib.pl';
require './overview.pl';
open my $lang,'<','lang/en' or die $!;
while (<$lang>) { chomp; $text{$1}=$2 if /^([^=]+)=(.*)$/ }
close $lang;
%config = (show_snap=>1,pool_properties=>1,zfs_properties=>1,snap_destroy=>1,
    snap_properties=>1,list_snap=>'used,refer',list_zpool=>'size,alloc,free,frag,cap,dedup,health',
    list_zfs=>'used,avail,refer,mountpoint',csrf_secret=>'test');
$module_name = 'zfsmanager';
$module_var_directory = tempdir(CLEANUP=>1);
$config_directory = '/etc/webmin';
$var_directory = '/var/webmin';
sub render {
    local %in = @_;
    local $^O = 'freebsd';
    no warnings qw(once redefine);
    local *overview_stream = sub {
        my $data = backquote_command(join ' ','zfs list -H -p',@_);
        return if $?;
        open my $fh,'<',\$data or die $!;
        return $fh;
    };
    @calls = ();
    my $html = '';
    local *STDOUT;
    open STDOUT,'>',\$html or die $!;
    my $cgi = $in{create} ? './create.cgi' : './index.cgi';
    do $cgi;
    die $@ if $@;
    return $html;
}

sub render_chooser {
    my ($boot,$used,$idle,$selected) = @_;
    local %in = (create=>'zpool',filter_boot=>$boot,filter_used=>$used,devs=>$selected);
    local $^O = 'freebsd';
    no warnings qw(once redefine);
    local *build_zfs_devices_cache = sub { ({},{'/dev/da11p3'=>{pool=>'DemoUSB',vdev_type=>'data'}}) };
    local *_canon_device_path = sub { $_[0] };
    local *zdb_label_info = sub { $label && $_[0] eq '/dev/da11p4' ? $label : +{empty=>1} };
    local *verified_zfs_partition = sub { +{mode=>'r0w0e0'} };
    local *freebsd_conflict = sub { '' };
    local *get_disk_details = sub { ('Kingston & Co','SN-1','28 C','57.73GiB') };
    local *get_disk_structure = sub {
        die 'Optical drive queried' unless $_[0] eq 'da11';
        my @types = qw(freebsd-boot freebsd-swap freebsd-zfs);
        push @types,'freebsd-zfs' if $idle;
        return {scheme=>'GPT',entries=>[map { +{type=>'partition',index=>$_+1,part_type=>$types[$_]} } 0..$#types]};
    };
    my $html = '';
    local *STDOUT;
    open STDOUT,'>',\$html or die $!;
    do './create.cgi';
    die $@ if $@;
    return $html;
}

{
    local $ENV{REQUEST_METHOD} = 'POST';
    eval { zfs_error('Invalid <device> & path') };
    like($@,qr{class='danger'[^>]*#fbe1e3[^>]*>Invalid &lt;device&gt; &amp; path},'fatal web error is red and escaped once');
    like(status_badge('PASSED'),qr{zm-success.*#d9f3e2},'green SMART success');
    like(status_badge('FAILED'),qr{zm-danger.*#fbe1e3},'red SMART failure');
    like(ui_disk_temperature('46 C'),qr{zm-warning.*#fff0c7},'warm disk warning');
    like(ui_disk_temperature('60 C'),qr{zm-danger},'critical disk warning');
    like(ui_error_count('3'),qr{zm-danger},'disk errors highlighted');
    is(ui_error_count('0'),'0','empty counters stay unobtrusive');
    like(result_box('info','Note'),qr{#e0efff},'blue information');
}
sub check_columns {
    my ($html,$label) = @_;
    my ($head,$body) = $html =~ m{<thead>(.*?)</thead><tbody>(.*?)</tbody>}s;
    my @headers = $head =~ /class='zm-cell (zm-[a-z]+)'/g;
    for my $row ($body =~ m{<tr>(.*?)</tr>}gs) {
        my @cells = $row =~ /class='zm-cell (zm-[a-z]+)'/g;
        is_deeply(\@cells,\@headers,"$label headings and cells have matching alignment");
    }
}
$alerts = "all pools are healthy\n";
my $html = render(mode=>'pools');
is(scalar @calls,5,'single dataset, pool, status, health and label queries for both pools');
check_columns($html,'Pool');
unlike($html,qr{mode=zfs|ZFS File Systems},'two tabs without legacy Filesystems');
like($html,qr{status\.cgi\?pool=TESTPOOL&amp;xnavigation=1'><span class="zm-name">TESTPOOL</span><br><small><span class='zm-success' [^>]+>ONLINE</span>},'clickable pool name above health');
like($html,qr{zm-count'>Sys / Vol</span>.*zm-devices'>Layout</span>},'combined headings');
like($html,qr{>TESTPOOL</span>.*?title="File systems">10001</span><br><small title="Volumes">1</small>},'nested filesystems above volumes');
like($html,qr{>TESTPOOL2</span>.*?>0</span><br><small title="Volumes">0</small>},'root only');
like($html,qr{RAID-Z2</strong><br><small>da0.*da1.*da2.*da3.*LOGS.*da4},'topology above disks with log group');
like($html,qr{>4\.00KiB<br><small>\(4T\).*?>1\.00KiB<br><small>\(1T\).*?>3\.00KiB<br><small>\(3T\)},'root space above raw values');
like($html,qr/>8%<.*?>25%<.*?>1\.00x</,'configured frag, cap and dedup preserved');
unlike($html,qr{child\d+},'no individual datasets in overview');
like($html,qr/create=zpool.*import=1.*create=zfs/,'all creation links available');
like($html,qr/>Create Filesystem or Volume</,'shared creation link describes both choices');
{
    my $picker = render(create=>'zfs');
    is(scalar @calls,1,'create picker uses only the dataset stream');
    check_columns($picker,'Create');
    like($picker,qr{<h2>Create Filesystem or Volume</h2>.*File systems.*Volumes}s,'combined title and separate columns');
    like($picker,qr{create\.cgi\?create=zfs&amp;parent=TESTPOOL&amp;xnavigation=1.*?>10001</a>.*?>1</a>.*?>1\.00KiB</a>.*?>3\.00KiB</a>},'pool row links directly to the root and counts descendants');
    like($picker,qr{>TESTPOOL2</span>.*?>0</a>.*?>0</a>},'root-only pools remain available');
    unlike($picker,qr{child123|parent=TESTPOOL/|smart-state},'no global detail list');
    my $form = render(create=>'zfs',parent=>'TESTPOOL');
    is(scalar @calls,1,'selected parent fetched once');
    like($form,qr{Choose another pool.*Create Filesystem .*parent=TESTPOOL.*mode=zfs.*Create Volume .*parent=TESTPOOL.*mode=zvol}s,'tab links preserve selected parent');
    is(()=$form=~/<parent=TESTPOOL>/g,2,'both forms use the selected parent');
    like(render(create=>'zfs',parent=>'TESTPOOL/a',mode=>'zvol'),qr{zvol\|Create Filesystem.*<parent=TESTPOOL/a>}s,'nested parent and volume tab preserved');
    eval { render(create=>'zfs',parent=>'TESTPOOL/vol') };
    like($@,qr/\Q$text{invalid_parent_fs}\E/,'volumes are not parents');
    {
        local $no_datasets = 1;
        like(render(create=>'zfs'),qr/\Q$text{empty_pools}\E/,'no pools to choose');
    }
    {
        local $fail_counts = 1;
        like(render(create=>'zfs'),qr/class='danger'/,'failed picker query');
    }
    local $acl{uzfs_properties}=0;
    eval { render(create=>'zfs') };
    ok($@ && !@calls,'restricted users cannot open the picker');
}
like(render(mode=>'zfs'),qr{mode=pools&amp;xnavigation=1' aria-current="page".*Sys / Vol}s,'old bookmarks open Pools');
{
    local $acl{upool_properties}=0;
    my $limited=render();
    unlike($limited,qr/create=zpool|import=1/,'pool creation restricted');
    like($limited,qr/create=zfs/,'dataset creation independently allowed');
}
{
    local $acl{uzfs_properties}=0;
    unlike(render(),qr/create=zfs/,'dataset creation restricted');
}
{
    local $fail_counts=1;
    my $limited=render();
    like($limited,qr{class='danger'.*TESTPOOL</span>.*?zm-count'[^>]*>-</a>.*?RAID-Z2.*?>4T</a>}s,'failed inventory retains pool health, topology and raw space without false zero counts');
}
$snapshots = "TESTPOOL/a\@new\t1700000200\nTESTPOOL2\@root\t1700000300\nTESTPOOL\@old\t1700000100\n";
$html = render(mode=>'snapshot');
is(scalar @calls,2,'one pool list and one snapshot stream, regardless of pool count');
unlike($html,qr{create=snapshot|Create Snapshot},'no global create link');
check_columns($html,'Snapshot');
like($html,qr{class="zm-name">TESTPOOL</span>},'same pool name styling on snapshots');
my $latest = POSIX::strftime('%Y-%m-%d %H:%M:%S',localtime 1700000200);
like($html,qr{mode=snapshot&amp;pool=TESTPOOL&amp;xnavigation=1.*?>2</a>.*?>\Q$latest\E</a>},'counts root snapshots and uses maximum timestamp');
like($html,qr{>TESTPOOL2</span>.*?>1</a>},'pool prefix does not match');
unlike($html,qr{\@new|multisnap},'details deferred');
$html = render(mode=>'snapshot',pool=>'TESTPOOL');
is(scalar @calls,1,'scoped recursive query only');
like($html,qr{create=snapshot&amp;pool=TESTPOOL&amp;xnavigation=1'>Select a filesystem or volume},'selector is scoped to the current pool');
unlike($html,qr{Create Snapshot|<cmd=snapshot>},'no creation form on pool navigation');
like($html,qr{multisnap.*TESTPOOL/a\@one.*Today.*Destroy selected},'selection and creation time preserved');
is($config{list_snap},'used,refer','columns unchanged outside pool detail');
{
    local $acl{usnap_destroy}=0;
    unlike(render(mode=>'snapshot',pool=>'TESTPOOL'),qr{multisnap|Destroy selected},'read-only detail');
}
eval { render(mode=>'snapshot',pool=>'-r') };
ok($@ && !@calls,'reject options before listing snapshots');
{
    local $snapshots = "TESTPOOL/a\@one\t1700000200\n";
    my $mixed = render(mode=>'snapshot');
    like($mixed,qr{>TESTPOOL2</span>.*?>0</a>.*?>&mdash;</a>},'pools without snapshots have zero and no invented timestamp');
}
$snapshots = '';
$html = render(mode=>'snapshot');
is(scalar(()=$html=~m{>0</a>}g),2,'all pools remain selectable even with no snapshots');
like($html,qr{mode=snapshot&amp;pool=TESTPOOL2&amp;xnavigation=1},'link to first snapshot');
{
    local $fail_snaps=1;
    my $page=render(mode=>'snapshot');
    like($page,qr{class='danger'},'failed snapshot inventory is reported');
    unlike($page,qr{>0</a>},'failed inventory is not zero');
}
{
    local $no_pools=1;
    like(render(mode=>'snapshot'),qr/\Q$text{empty_pools}\E/,'no pools is distinct from empty pools');
    is(scalar @calls,1,'no snapshot scan without pools');
}
my $empty = render(mode=>'snapshot',pool=>'TESTPOOL2');
like($empty,qr{No snapshots found.*Filter by name.*>TESTPOOL2</span>.*TESTPOOL2/a/photos.*TESTPOOL2/vol}s,'first snapshot chooser includes root, child and volume');
unlike($empty,qr{TESTPOOL22/other|Create Snapshot|<cmd=snapshot>},'no other pools or actions before selecting a dataset');
is(scalar @calls,2,'empty detail only lists snapshots and datasets for this pool');
my $pick=render(create=>'snapshot');
like($pick,qr{create=snapshot&amp;pool=TESTPOOL2&amp;xnavigation=1},'unscoped creation bookmark starts at pool choice');
unlike($pick,qr{child123|<cmd=snapshot>|Create Snapshot},'no global dataset list');
$pick=render(create=>'snapshot',pool=>'TESTPOOL');
like($pick,qr{pool=TESTPOOL&amp;zfs=TESTPOOL/a/photos&amp;xnavigation=1},'nested dataset links carry the exact pool');
unlike($pick,qr{TESTPOOL22|<cmd=snapshot>},'sibling pool excluded');
is(scalar @calls,1,'single dataset query for picker');
for my $name ('TESTPOOL','TESTPOOL/a','TESTPOOL/vol') {
    my $page=render(create=>'snapshot',pool=>'TESTPOOL',zfs=>$name);
    like($page,qr{<csrf_token=.*<pool=TESTPOOL><zfs=\Q$name\E>.*<cmd=snapshot>.*Create Snapshot.*\Q$name\E\@local}s,'form bound to '.$name);
    is(scalar @calls,2,'only selected dataset and its snapshots queried');
}
like(render(create=>'snapshot',zfs=>'TESTPOOL/a'),qr{<zfs=TESTPOOL/a>},'legacy dataset bookmark works');
for my $name ('TESTPOOL2/a','TESTPOOL/a@one','-r','TESTPOOL/a//b') {
    eval { render(create=>'snapshot',pool=>'TESTPOOL',zfs=>$name) };
    ok($@ && !@calls,'reject wrong pool or invalid source before querying: '.$name);
}
eval { render(create=>'snapshot',pool=>'TESTPOOL',zfs=>'TESTPOOL/gone') };
ok($@ && @calls==1,'stale selection cannot open a snapshot form');
for my $flag (0,1) {
    local $config{snap_properties}=$flag;
    local $acl{uzfs_properties}=!$flag;
    unlike(render(mode=>'snapshot',pool=>'TESTPOOL2'),qr{create=snapshot|<section class="zm-sources"|<cmd=snapshot>|Create Snapshot},'read-only viewers see no picker');
    unlike(render(mode=>'snapshot',pool=>'TESTPOOL'),qr{create=snapshot|<cmd=snapshot>|Create Snapshot},'viewer has no creation link on a populated pool');
    eval { render(create=>'snapshot',pool=>'TESTPOOL') };
    ok($@ && !@calls,'direct creation URL checks module and user permissions');
    eval { render(create=>'snapshot',pool=>'TESTPOOL',zfs=>'TESTPOOL/a') };
    ok($@ && !@calls,'direct dataset form checks module and user permissions');
}
$alerts = "all pools are healthy\n";
like(render(),qr/class='success'/,'healthy pools');
is(scalar @calls,4,'pool list, dataset stream, status and health with labels already cached');
is(scalar(grep { /^zfs list / } @calls),1,'no separate query per pool or for root space');
$alerts = "  pool: TESTPOOL\n state: DEGRADED\nstatus: Device unavailable\n";
like(render(),qr/class='danger'.*TESTPOOL - DEGRADED - Device unavailable/,'health details without a per-pool query');
is(scalar @calls,4,'degraded pool has no additional queries');
{
    local $label = {guid=>'18446744073709551601',name=>'DemoUSB'};
    local $guids = "DemoUSB\t123\n";
    my $hidden = render_chooser(1,1,1,'/dev/da11p4');
    like($hidden,qr{ZFS labels without confirmed local pool membership.*da11p4.*DemoUSB.*18446744073709551601.*create\.cgi\?import=1&amp;do_search=1}s,'unmatched GUID shown even when a different pool has the same name');
    unlike($hidden,qr/Devices excluded from selection/,'no empty diagnostic table next to label report');
    unlike($hidden,qr{<option|former member|Reserved and in-use},'label-only device is protected and separate from used devices');
    my $shown = render_chooser(0,0,1,'/dev/da11p4');
    is(()=$shown=~/da11p4/g,1,'labelled device shown once even when both filters disabled');
    unlike($shown,qr{<option|<button>Dry Run},'filters cannot authorize reuse');
    $guids = "RenamedPool\t18446744073709551601\n";
    my $active = render_chooser(0,0,1,'');
    like($active,qr/da11p4.*In ZFS pool RenamedPool/s,'imported GUID takes precedence over label name');
    unlike($active,qr/Search for importable pools/,'active pool never presented as an import candidate');
    {
        local $^O = 'freebsd';
        no warnings qw(once redefine);
        local *build_zfs_devices_cache = sub { ({},{}) };
        local *get_disk_structure = sub { +{entries=>[],partitions=>{}} };
        local *get_disk_details = sub { ('Model','SERIAL','28 C','57.73GiB') };
        local *geom_disk = sub { +{mode=>'r0w0e0'} };
        local *zdb_label_info = sub { $label };
        local $guids = '';
        my $whole = list_disk_ids(1,1);
        is($whole->{labelled}[0][0],'/dev/da11','whole disk label kept when no pools are imported');
        ok(!keys %{$whole->{byid}},'whole labelled disk excluded');
        unlike(media_label_table($whole,0),qr/do_search/,'no import link for replacement');
    }
    $guids = undef;
    my $unknown = render_chooser(0,0,1,'');
    like($unknown,qr/\Q$text{media_labels}\E/,'failed GUID read produces a diagnostic');
    unlike($unknown,qr{<option|Search for importable pools},'failed discovery does not imply export or availability');
}
{
    ok(disk_sort_key('/dev/da2p3') lt disk_sort_key('/dev/da10p1'),'natural disk order');
    no warnings qw(once redefine);
    local *ui_form_start = sub { "<form action='$_[0]' method='$_[1]' $_[3]>" };
    local *ui_submit = sub { "<input type='submit' ".(defined $_[1] ? "name='$_[1]'" : '')." value='$_[0]' $_[3]>" };
    my $chooser = render_chooser(0,0,1,'/dev/da11p3');
    like($chooser,qr{action='cmd.cgi' method='post' onsubmit='return validatePool\(this\)'.*<cmd=createzpool><dryrun=0>}s,'standard Webmin submission');
    like($chooser,qr{Review new pool.*dryrun\.value='0'.*Dry Run.*dryrun\.value='1'}s,'each submit sets a single explicit mode');
    unlike($chooser,qr{<create=|name='create'|_blank|form\.submit\(\)},'no repeated create or bypass of Webmin navigation');
    like($chooser,qr{alert-danger.*box.textContent = message}s,'local validation uses a red text-only alert');
    like($chooser,qr{class='warning'.*previously selected devices}s,'unavailable devices reported on return');
    like($chooser,qr{da11p1.*Boot partition.*da11p2.*Swap device.*da11p3.*In ZFS pool DemoUSB}s,'boot, swap and ZFS members shown separately');
    unlike($chooser,qr{<option[^>]*da11p[123]|&lt;span|&amp;amp;|/dev/cd0},'busy devices, optical drives and markup excluded from choices');
    like($chooser,qr{<option value='/dev/da11p4'>/dev/da11p4 \(57.73GiB\) \(Kingston &amp; Co, SN-1\)</option>},'idle disk is plain text escaped exactly once');
    like($chooser,qr{name='devs' multiple[^>]*></select>},'cannot preselect an occupied partition');
    my $boot = render_chooser(0,1,0,'');
    like($boot,qr/Boot partition/,'boot filter independent of used filter');
    unlike($boot,qr/Swap device|DemoUSB|<select name='devs|<button>Dry Run/,'no empty selectors or submit buttons when no candidates');
    like($boot,qr/\Q$text{disk_none}\E/,'empty selector explained');
    my $used = render_chooser(1,0,1,'/dev/da11p4');
    unlike($used,qr/Boot partition/,'boot devices hidden');
    like($used,qr{Swap device.*DemoUSB.*name='devs' multiple[^>]*><option value='/dev/da11p4'}s,'used list visible and eligible selection restored');
}
{
    local $^O = 'freebsd';
    no warnings qw(once redefine);
    local *has_command = sub { 0 };
    local *get_disk_structure = sub { +{partitions=>{1=>{name=>'da11p1',mode=>'r1w1e1',mediasize=>4096,type=>'freebsd-zfs'}},entries=>[]} };
    my $report=physical_details('da11p1');
    like($report,qr{GEOM \(/dev/da11\).*?#cb8300.*?Read 1, write 1, exclusive 2.*?r1w1e2}s,'disk open counts');
    like($report,qr{GEOM \(/dev/da11p1\).*?exclusive 1.*?r1w1e1}s,'partition open counts');
    is(()=$report=~/id="zm-access-help"/g,1,'one shared help popover');
    like($report,qr{TRIM / UNMAP Supported.*4\.00KiB.*freebsd-zfs}s,'physical details');
    unlike(physical_details('da11'),qr/da11p1/,'whole device only');
    like(geom_access_mode('r0w0e0'),qr/#258251.*Idle/,'green idle');
    like(geom_access_mode(undef),qr/#818b96.*Unknown/,'grey unknown');
}
{
    no warnings qw(once redefine);
    local $^O='freebsd';
    local $display_probes={};
    is(disk_links('/dev/da11','/dev/da11p1'),'','BSDfdisk hooks not installed');
    my $root=tempdir(CLEANUP=>1);
    my ($allowed,$checks)=(0,0);
    local *foreign_available=sub { $checks++; return $allowed && $_[0] eq 'bsdfdisk' };
    local *module_root_directory=sub { die 'no access' unless $allowed; return $root };
    is(disk_links('/dev/da11','/dev/da11p1'),'','no links without access');
    unlike(render_chooser(1,1,1,''),qr{[.][.]/bsdfdisk/},'no preparation shortcut without access');
    $allowed=1;
    local $display_probes={};
    is(disk_links('/dev/da11','/dev/da11p1'),'','missing pages do not create broken links');
    unlike(render_chooser(1,1,1,''),qr{[.][.]/bsdfdisk/},'index must exist for preparation link');
    for my $page (qw(index edit_disk)) {
        open my $fh,'>',"$root/$page.cgi" or die $!;
        print $fh "die 'must never execute the module';\n";
        close $fh;
    }
    like(render_chooser(1,1,1,''),qr{[.][.]/bsdfdisk/},'preparation shortcut available');
    local $display_probes={};
    $checks=0;
    my $links=disk_links('/dev/da11','/dev/da11p1');
    like($links,qr{edit_disk\.cgi\?device=/dev/da11},'older install with disk editor only');
    unlike($links,qr{smart\.cgi|edit_slice\.cgi},'optional pages omitted');
    for my $page (qw(smart edit_slice)) {
        open my $fh,'>',"$root/$page.cgi" or die $!;
        close $fh;
    }
    $links=disk_links('/dev/da11','/dev/da11p1');
    like($links,qr{smart\.cgi.*edit_slice\.cgi\?device=/dev/da11&amp;slice=1},'optional SMART and partition links');
    is($checks,1,'one Webmin access check per request');
    {
        local $display_probes={};
        local $^O='linux';
        is(disk_links('/dev/da11','/dev/da11p1'),'','no FreeBSD links on Linux');
    }
}
for my $failed (0,1) {
    local $fail = $failed;
    local %in = (cmd=>'createzfs',confirm=>'yes');
    my $output='';
    {
        local *STDOUT;
        open STDOUT,'>',\$output or die $!;
        ui_cmd('demo','test-op');
    }
    like($output,$failed ? qr/danger.*#fbe1e3.*&lt;failed&gt;/s : qr/success.*#d9f3e2.*done/s,'command result with escaped output');
}
done_testing();
