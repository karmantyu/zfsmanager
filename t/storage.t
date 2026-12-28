use strict;
use warnings;
use Test::More;
use File::Temp ();
our (%in,%config,%text,%acl,$module_var_directory,$display_probes,@calls,@writes,@logs,$probe);
BEGIN {
    $INC{'WebminCore.pm'}=1;
    *CORE::GLOBAL::readpipe = sub { backquote_command($_[0]) };
}
sub init_config {}
sub foreign_require {}
sub get_module_acl { %acl }
sub ReadParse {}
sub ui_print_header {}
sub ui_print_footer {}
sub ui_table_start { '' }
sub ui_table_row { join ' ',@_ }
sub ui_table_end { '' }
sub ui_columns_start { '' }
sub ui_columns_row { join ' ',@{$_[0]} }
sub ui_columns_end { '' }
sub ui_hidden { "<$_[0]=$_[1]>" }
sub ui_checkbox { $_[2] }
sub ui_form_start { '' }
sub ui_form_end { '' }
sub ui_submit { $_[0] }
sub ui_textbox { $_[0] }
sub html_escape { $_[0] }
sub urlize { $_[0] }
sub error { die "$_[0]\n" }
sub webmin_log { push @logs, [@_] }
sub backquote_command {
    push @calls,$_[0];
    $?=0;
    return $probe->($_[0]);
}
require './zfsmanager-lib.pl';
require './pool-review.pl';
require './growth.pl';
require './smart-monitor.pl';
open my $lang,'<','lang/en' or die $!;
while (<$lang>) { $text{$1}=$2 if /^([^=]+)=(.*)/ }
close $lang;
%config=(pool_properties=>1,csrf_secret=>'test');
my $dir=File::Temp->newdir();
$module_var_directory="$dir";
sub request {
    local %in=(csrf_token=>csrf_token(),@_);
    local $ENV{REQUEST_METHOD}='POST';
    local *STDOUT;
    my $html='';
    open STDOUT,'>',\$html or die $!;
    do './cmd.cgi';
    die $@ if $@;
    return $html;
}
no warnings qw(once redefine);
local $^O='freebsd';
local *has_command=sub {1};
my ($label,$mode,$attr,$state,$uuid,$gap)=('Data Disk','r0w0e0','','OK','12345678-1111-2222-3333-444444444444',500);
my $geom=sub {
    my $cmd=shift;
    return "=> 40 4000 da0 GPT (2M)\n    40 2000 1 $label (1M)\n    2040 $gap - free - (250K)\n" if $cmd =~ /^gpart show -l/;
    return "Geom name: da0\nscheme: GPT\nstate: $state\nmodified: false\nProviders:\n1. Name: da0p1\n   Mediasize: 1024000 (1M)\n   Sectorsize: 512\n   Mode: $mode\n   rawuuid: $uuid\n   label: $label\n   type: freebsd-zfs\n   offset: 20480\n$attr\nConsumers:\n1. Name: da0\n   Mode: r1w1e1\n" if $cmd =~ /^gpart list/;
    return "Geom name: da0\n   Mediasize: 3000000 (3M)\n   Sectorsize: 512\n   Mode: r1w1e1\n   ident: SN1\n" if $cmd =~ /^geom disk/;
    die $cmd;
};
local $probe=$geom;
for my $l ('Data Disk','0','(null)') {
    $label=$l;
    my $ds=get_disk_structure('da0');
    is($ds->{entries}[0]{label},$l eq '(null)' ? '' : $l,"label $l");
    is($ds->{partitions}{1}{mode},'r0w0e0','consumer mode ignored');
}
my $dev='/dev/da0p1';
is((freebsd_target($dev))[1],'SN1','verified partition on identified disk');
eval { freebsd_target('/dev/da0') };
like($@,qr/busy/,'busy whole disk rejected');
$mode='r1w0e0';
eval { freebsd_target($dev) };
like($@,qr/busy/,'open partition rejected');
$mode='r0w0e0';
$attr='   attrib: bootme';
eval { freebsd_target($dev) };
like($@,qr/GPT/,'boot protected');
$attr='';
$state='CORRUPT';
eval { freebsd_target($dev) };
like($@,qr/GPT/,'corrupt GPT blocked');
$state='OK';
{
    local $display_probes={};
    local @calls;
    get_disk_structure('da0') for 1..3;
    is(scalar @calls,2,'two probes for three display requests on same page');
}
{
    my $acl="owner\@:rwx:-------:allow\ngroup\@:r-x:-------:allow\neveryone\@:r-x:-------:allow\n";
    my $mounted='yes';
    local $probe=sub {
        return "acltype\tnfsv4\ncanmount\ton\nmounted\t$mounted\nmountpoint\t/tank/a\n" if $_[0]=~/^zfs get/;
        return "tank/a  /tank/a\n" if $_[0]=~/^zfs mount/;
        return $acl if $_[0]=~/^getfacl/;
        push @writes,$_[0];
        return '';
    };
    is(apply_acl_inheritance('tank/a'),undef,'set base flags');
    like($writes[0],qr/owner\@:rwx:fd:allow/,'preserve permissions');
    $acl=~s/allow/deny/;
    is(apply_acl_inheritance('tank/a'),$text{acl_complex},'deny entries protected');
    $mounted='no';
    is(apply_acl_inheritance('tank/a'),$text{acl_mount},'underlying directory protected');
    is(scalar @writes,1,'no extra ACL writes');
}
{
    local $probe=sub {
        return "SMART Health Status: OK\n" if $_[0] =~ / -d sat /;
        $?=512;
        return "Unknown USB bridge";
    };
    is(smart_health(disk_smart_output('/dev/da0',{})),'PASSED','USB bridge retry');
    local $probe=sub { $?=8<<8; return 'SMART Health Status: OK' };
    is(smart_health(disk_smart_output('/dev/da0',{})),'FAILED','failed health bit');
    local $probe=sub { $?=2<<8; return 'SMART Health Status: OK' };
    is(smart_health(disk_smart_output('/dev/da0',{})),'Unknown','open error not healthy');
    local $probe=sub { $?=127<<8; return 'smartctl: not found' };
    is(smart_health(disk_smart_output('/dev/da0',{})),'Unknown','missing binary is not disk failure');
    my $s={disk=>'da0',serial=>'ABC',temp=>'32 C'};
    my $old={};
    for (1..25) {my $new={disk=>{%$s}}; update_history($old,$new,$_); $old=$new}
    is(scalar @{$old->{disk}{history}},24,'bounded history');
    my $new={disk=>{%$s,serial=>'OTHER'}};
    update_history($old,$new,26);
    is_deeply($new->{disk}{history},[[26,32]],'new disk gets own history');
}
{
    local @writes;
    local *ui_print_footer = sub { print "<back=$_[0]>" };
    local *urlize = sub { my $s=shift; $s =~ s/([^A-Za-z0-9])/sprintf("%%%02X",ord $1)/ge; return $s };
    my $id='SN1';
    my $fail=0;
    local *pool_media=sub {return [map {+{dev=>$_,path=>$_,disk=>$_,serial=>$id,id=>$id,model=>'TEST',bytes=>1048576,sector=>512,health=>'PASSED',temp=>'30 C'}} @{$_[0]}]};
    local $probe=sub {
        if ($_[0] =~ /^zpool create -n /) { $?=256 if $fail; return $fail ? 'invalid vdev' : 'would create' }
        return "tank\t100\tONLINE\n" if $_[0]=~/^zpool list/;
        die $_[0] unless $_[0]=~/^zpool create /;
        push @writes,$_[0]; return '';
    };
    my %form=(cmd=>'createzpool',pool=>'tank',devs=>"/dev/da0\0/dev/da1",vdev=>'mirror',ashift=>12);
    my $html=request(%form,dryrun=>1);
    like($html,qr/zpool create -n .*ashift=12/,'actual dry run');
    unlike($html,qr/review_token/,'dry run has no approval');
    like($html,qr{alert-success.*Dry run passed}s,'green dry run result');
    like($html,qr{<back=create.cgi\?create=zpool&xnavigation=1&add_inherit=0&pool=tank&vdev=mirror&ashift=12&devs=%2Fdev%2Fda0%3B%2Fdev%2Fda1>},'return to populated form with both devices');
    unlike($html,qr{status\.cgi\?pool=|zpool create (?!-n )},'no nonexistent status or live command on dry run');
    $html=request(%form,dryrun=>1,mountpoint=>'/data/a&b',compression=>'lz4',add_inherit=>1,force=>'-f');
    like($html,qr{<back=[^>]+add_inherit=1.*mountpoint=%2Fdata%2Fa%26b.*compression=lz4},'escaped edit values');
    unlike($html,qr{<back=[^>]*(?:csrf_token|confirm|force|cmd=|dryrun|review_token)},'no approval in return URL');
    for my $field (qw(pool force dryrun confirm review_token)) {
        eval { request(%form,$field=>"x\0x") };
        like($@,qr/alert-danger.*Invalid repeated or multiline field \($field\)/s,"reject repeated $field with a red error");
    }
    $html=request(%form,confirm=>'yes',xnavigation=>"1\0001",dryrun=>0);
    like($html,qr{alert-warning.*Apply reviewed changes.*<back=create\.cgi\?create=zpool}s,'review requires explicit approval and offers editing');
    unlike($html,qr/<xnavigation=|<dryrun=|<confirm=|status\.cgi\?pool=/,'review does not replay control fields or link to a missing pool');
    my ($token)=$html=~/<review_token=(\w+)>/;
    ok($token,'review required');
    my %apply=(%form,confirm=>'yes',review_token=>$token);
    $id='CHANGED';
    request(%apply);
    $id='SN1';
    request(%apply,ashift=>13);
    is(scalar @writes,0,'changed identity or options blocked');
    $fail=1;
    $html=request(%apply);
    like($html,qr{alert-danger.*invalid vdev.*<back=create\.cgi\?create=zpool}s,'failed dry run returns to editing');
    is(scalar @writes,0,'failed dry run blocks execution');
    $fail=0;
    like(request(%apply),qr{<back=status\.cgi\?pool=tank&xnavigation=1>},'verified create links to pool status');
    is(scalar @writes,1,'verified approval applied once');
    is($logs[-1][0],'createzpool_verify','verification logged');
    {
        local *ui_cmd = sub { 0 };
        like(request(%apply),qr{<back=create\.cgi\?create=zpool},'failed create returns to editor');
    }
    {
        local *ui_cmd = sub { 1 };
        local *pool_result = sub { 0 };
        like(request(%apply),qr{<back=index\.cgi\?mode=pools},'unverified result returns to inventory');
    }
    local $acl{uforce_pool}=0;
    eval { request(%form,force=>'-f') };
    like($@,qr/Permission denied/,'force permission required');
}
{
    my $id=50;
    local @writes;
    local *zpool_imports=sub { (0=>{pool=>'tank',id=>$id,state=>'ONLINE'},1=>{pool=>'tank',id=>60,state=>'ONLINE'}) };
    local $probe=sub {
        return "tank\t50\tONLINE\n" if $_[0]=~/^zpool list/;
        push @writes,$_[0]; return '';
    };
    eval { request(cmd=>'import',import=>'tank') };
    like($@,qr/unique/,'duplicate names need GUID');
    my %form=(cmd=>'import',import=>50,no_mount=>1,force=>'-f');
    my ($token)=request(%form)=~/<review_token=(\w+)>/;
    my %apply=(%form,review_token=>$token,confirm=>'yes');
    request(%apply);
    is(scalar @writes,0,'force requires typed name');
    $id=70;
    eval { request(%apply,typed_pool=>'tank') };
    like($@,qr/unique/,'missing original GUID blocked');
    $id=50;
    request(%apply,typed_pool=>'tank');
    like($writes[0],qr/^zpool import -f -N 50 /,'forced unmounted GUID import');
}
{
    local @writes;
    my ($extra,$member,$scan,$alias)=(10000,500,'','');
    $mode='r1w1e1';
    local $probe=sub {
        my $c=shift;
        return $geom->($c) if $c=~/^gpart /;
        return $alias if $c=~/^glabel/;
        if ($c=~/^zpool status/) {
            my $leaf=$c=~/-g / ? $member : $dev;
            return "  pool: tank\n state: ONLINE\n$scan\nconfig:\n\n NAME STATE READ WRITE CKSUM\n tank ONLINE 0 0 0\n   $leaf ONLINE 0 0 0\n\nerrors: No known data errors\n";
        }
        return "tank 90 ONLINE off 900000 $extra -\n" if $c=~/^zpool list/;
        if ($c=~/^zpool online -e/) { push @writes,$c; $extra=0; return '' }
        die $c;
    };
    my %form=(cmd=>'expand',pool=>'tank',vdev=>$dev,expected_member=>500);
    my ($token)=request(%form)=~/<review_token=(\w+)>/;
    ok($token,'real parser recognizes available expansion');
    my %apply=(%form,review_token=>$token,confirm=>'yes',typed_pool=>$dev);
    $member=501;
    eval { request(%apply) };
    ok($@,'member replaced after preview');
    $member=500;
    $scan='scan: scrub in progress';
    ok(!growth_plan('tank',$dev),'scan prevents expansion');
    $scan='';
    $alias="gpt/Data N/A da0p1\ngpt/Data N/A da1p1\n";
    ok(!growth_plan('tank',$dev),'ambiguous alias blocked');
    $alias='';
    is(scalar @writes,0,'no unsafe growth');
    like(request(%apply),qr/size has not increased/,'no false capacity claim');
    is(scalar @writes,1,'one approved member expansion');
}
{
    local *pool_device_node=sub { 1 };
    local *get_disk_details=sub { ('Test','SN1','28 C') };
    local *disk_smart_output=sub { 'SMART Health Status: OK' };
    $mode='r0w0e0';
    my $negative="fstyp: $dev: filesystem not recognized\n";
    my ($fstyp,$fstyp_rc,$labels,$zrc)=($negative,256,'',512);
    my $boot;
    local *read_exfat_boot_regions=sub { $boot };
    local *build_zfs_devices_cache=sub { return ({},{}) };
    local @writes;
    my $change_after_dry=0;
    local $probe=sub {
        my $c=shift;
        return $geom->($c) if $c=~/^(?:geom|gpart (?:list|show -l))/;
        return "da0\n" if $c=~/^sysctl/;
        return "=> 40 4000 da0 GPT (2M)\n" if $c=~/^gpart show/;
        return '' if $c=~/^(?:glabel|mount|swapinfo|gmirror|gstripe)/;
        if ($c=~/^zdb/) { $?=$zrc; return $labels }
        if ($c eq "fstyp -u '$dev' 2>&1") { $?=$fstyp_rc; return $fstyp }
        if ($c=~/^zpool create -n /) {
            ($fstyp,$fstyp_rc)=("exfat\n",0) if $change_after_dry;
            return 'test pool';
        }
        if ($c=~/^zpool (create|replace) /) { push @writes,$c; return '' }
        die $c;
    };
    is(pool_media([$dev])->[0]{bytes},1024000,'size verified from both GPT and geometry');
    eval { pool_media([$dev,$dev]) };
    like($@,qr/different physical/,'duplicate disk rejected');
    $fstyp='cannot read device';
    eval { pool_media([$dev]) };
    like($@,qr/fstyp/,'probe errors never authorize use');
    eval { pool_media(['/dev/da2']) };
    like($@,qr/physical/,'device must still be listed');
    is(list_disk_ids(1,1)->{blocked}{$dev},$text{media_unknown},'probe error explained in device chooser');
    $fstyp=$negative;
    my $disks=list_disk_ids(1,1);
    is_deeply([values %{$disks->{byid}}],[$dev],'verified idle GPT partition remains selectable');
    my %form=(cmd=>'createzpool',pool=>'tank',devs=>$dev,vdev=>'stripe',force=>'-f');
    my ($token)=request(%form)=~/<review_token=(\w+)>/;
    ok($token,'empty media reviewed for forced creation');
    $change_after_dry=1;
    eval { request(%form,review_token=>$token,confirm=>'yes',typed_pool=>'tank') };
    like($@,qr/exFAT/,'a new signature after dry run blocks forced creation');
    is(scalar @writes,0,'no write after signature change');
    eval { check_replacement_media($dev) };
    like($@,qr/exFAT/,'replacement also rejects exFAT');
    $disks=list_disk_ids(0,0);
    is(scalar(keys %{$disks->{byid}}),0,'show used disks cannot re-enable exFAT');
    like(media_notices($disks),qr/da0p1.*\Q$text{exfat_unreadable}\E/,'unreadable boot sectors explained');
    $boot=boot_region(512) x 2;
    like(media_notices(list_disk_ids(1,1)),qr/\Q$text{exfat_oversize}\E/,'volume extends beyond reused GPT provider');
    $fstyp="ufs\n";
    like(freebsd_conflict($dev),qr/ufs/,'other signatures blocked');
    $fstyp="exfat\nunexpected\n";
    is(freebsd_conflict($dev),$text{media_unknown},'ambiguous output never accepted');
    $labels="pool_guid: 321\n";
    eval { check_replacement_media($dev) };
    like($@,qr/ZFS label/,'exit 2 with pool metadata is not empty');
    $zrc=0;
    $labels.="pool_guid: 123\n";
    is(list_disk_ids(1,1)->{blocked}{$dev},$text{media_labels},'conflicting pool GUIDs excluded');
    $labels="pool_guid: 123\npool_guid: 123\n";
    is(zdb_label_info($dev)->{guid},123,'consistent repeated pool labels');
    $labels = "hostname: 'server'\nname: 'DemoUSB'\npool_guid: 123\n";
    is(zdb_label_info($dev)->{name},'DemoUSB','pool name is not the hostname');
    eval { request(%form) };
    like($@,qr/ZFS label/,'forced creation cannot overwrite a labelled partition');
    is(scalar @writes,0,'no write to a labelled partition');
}

# Shared vectors with bsdfdisk/t/pool.t. Use fixed reference checksums.
sub boot_region {
    my ($ss) = @_;
    my $b = "\0" x (11*$ss);
    substr($b,3,8)='EXFAT   ';
    substr($b,72,8)=pack('Q<',8192);
    substr($b,108,1)=chr($ss == 512 ? 9 : 12);
    substr($b,510,2)="\x55\xaa";
    return $b . (pack('V',$ss == 512 ? 2149116756 : 2149165908) x ($ss/4));
}
for my $ss (512,4096) {
    my $b=boot_region($ss);
    my $copy=$b;
    substr($copy,106,2)="\1\2";
    substr($copy,112,1)=chr(10);
    is(exfat_layout_state($b.$copy,$ss,8192),'fits',"valid checksums and variable flags, $ss");
    is(exfat_layout_state($b.$copy,$ss,8191),'oversize',"one sector too long, $ss");
    substr($copy,-1,1)="\0";
    is(exfat_layout_state($b.$copy,$ss,8192),'unknown',"invalid backup checksum, $ss");
    is(exfat_layout_state($b,$ss,8192),'unknown',"short read, $ss");
}
for my $group (qw(mirror-0 raidz2-0)) {
    my $status="pool: tank\nstate: ONLINE\nconfig:\n NAME STATE READ WRITE CKSUM\n tank ONLINE 0 0 0\n $group ONLINE 0 0 0\n".
        join('',map { " /dev/da".$_."p1 ONLINE 0 0 0\n" } 0..3)."errors: No known data errors\n";
    my $leaf="1234";
    local $probe=sub {
        return '' if $_[0]=~/^glabel/;
        return $status if $_[0]=~/^zpool status/;
        return "tank 90 ONLINE off 3000000 45000 -\n" if $_[0]=~/^zpool list -Hp /;
        return "$dev\t$leaf\tONLINE\n" if $_[0]=~/^zpool list -HpvP/;
        die $_[0];
    };
    is(zfs_growth_info($dev,1024000,$uuid)->{extra},1234,"$group uses member capacity");
    $leaf='-';
    is(zfs_growth_info($dev,1024000,$uuid)->{extra},0,"$group ignores pool-wide free space");
    $status=~s/ONLINE 0 0 0/DEGRADED 0 0 0/;
    ok(!zfs_growth_info($dev,1024000,$uuid),"$group degraded layout blocked");
}
{
    my %hu;
    open my $fh,'<','lang/hu' or die $!;
    while (<$fh>) { $hu{$1}=$2 if /^([^=]+)=(.*)/ }
    ok(!(grep { !$hu{$_} } grep { /^(?:growth_|smart_|disk_|review_|probe_|acl_|media_|exfat_)/ } keys %text),'translated monitoring and review keys');
    for my $l (qw(en hu)) {
        local %text = $l eq 'en' ? %text : %hu;
        like(ui_smart_summary({'p/a'=>{disk=>'/dev/da0',level=>'OK',temp=>'22 C',health=>'PASSED'}},100,110,'20 * * * * /smart-monitor.pl'),
            qr/\Q$text{smart_active}\E/,"SMART dashboard $l");
    }
}
done_testing();
