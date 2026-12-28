use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
our (%in,%config,%text,%acl,$module_var_directory,@writes,@logs);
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
sub ui_table_end { '' }
sub ui_columns_start { '<table><tr><th>'.join('</th><th>',@{$_[0]}).'</th></tr>' }
sub ui_columns_row { '<tr><td>'.join('</td><td>',@{$_[0]}).'</td></tr>' }
sub ui_columns_end { '</table>' }
sub ui_hidden { "<input type='hidden' name='$_[0]' value='$_[1]'>" }
sub ui_checkbox { "<label><input type='checkbox' name='$_[0]' value='$_[1]'>$_[2]</label>" }
sub ui_form_start { "<form method='post' action='$_[0]'>" }
sub ui_form_end { '</form>' }
sub ui_textbox { "<input name='$_[0]'>" }
sub html_escape {
    my $s = shift;
    $s =~ s/&/&amp;/g;
    $s =~ s/</&lt;/g;
    $s =~ s/>/&gt;/g;
    return $s;
}
sub urlize { $_[0] }
sub error { die "$_[0]\n" }
sub webmin_log { push @logs,[@_] }
require './zfsmanager-lib.pl';
require './reuse.pl';
open my $lang,'<','lang/en' or die $!;
while (<$lang>) { chomp; $text{$1}=$2 if /^([^=]+)=(.*)$/ }
close $lang;
%config=(pool_properties=>1,pool_destroy=>1,csrf_secret=>'test');
$module_var_directory=tempdir(CLEANUP=>1);
no warnings qw(once redefine);
local $^O='freebsd';
local *pool_device_node=sub { 1 };
my $path='/dev/da11p1';
my $guid='12345678901234567890';
my $vdev='12810070004449000123';
my $label=<<"LABELS";
------------------------------------
LABEL 0
------------------------------------
    version: 5000
    name: 'DemoUSB'
    state: 1
    txg: 827
    pool_guid: $guid
    guid: $vdev
    vdev_tree:
        type: 'disk'
        guid: $vdev
    labels = 0 1 2 3
LABELS
my $uuid='12345678-1111-2222-3333-444444444444';
our ($labels,$serial,$mode,$mounted,$swap,$active,$status,$signature,$clear_error,$still_labelled,$changed,$reads,$cleared,$post_sig,$bad_read);
$labels=$label;
$serial='TEST-123';
$mode='r0w0e0';
$active="tank\t100\n";
$status="  pool: tank\n state: ONLINE\nconfig:\n  NAME STATE READ WRITE CKSUM\n   100 ONLINE 0 0 0\n     200 ONLINE 0 0 0\n";
$signature='zfs';
sub backquote_command {
    my ($cmd)=@_;
    $?=0;
    return "da11 ada0\n" if $cmd eq 'sysctl -n kern.disks 2>/dev/null';
    return "=> 40 122000000 da11 GPT (58G)\n" if $cmd eq 'gpart show 2>&1';
    return "=> 40 122000000 da11 GPT (58G)\n    40 121077680 1 USB (58G)\n" if $cmd eq "gpart show -l 'da11' 2>&1";
    return "Geom name: da11\nscheme: GPT\nstate: OK\nmodified: false\nProviders:\n1. Name: da11p1\n   Mediasize: 61991772160 (58G)\n   Sectorsize: 512\n   Mode: $mode\n   rawuuid: $uuid\n   type: freebsd-zfs\n   offset: 20480\n" if $cmd eq "gpart list 'da11' 2>&1";
    return "Geom name: da11\n   Mediasize: 61991813120 (58G)\n   Sectorsize: 512\n   Mode: r0w0e0\n   ident: $serial\n   descr: Kingston DataTraveler 3.0\n" if $cmd eq "geom disk list 'da11' 2>/dev/null";
    return $mounted // '' if $cmd eq 'mount -p';
    return $swap // '' if $cmd eq 'swapinfo -k';
    return '' if $cmd =~ /^glabel status/;
    return $active if $cmd eq 'zpool list -H -o name,guid 2>/dev/null';
    return $status if $cmd eq 'zpool status -g 2>&1';
    if ($cmd eq "zdb -l '$path' 2>&1") {
        if ($cleared && !$still_labelled) {
            $?=512;
            return "failed to read label 0\n" if $bad_read;
            return join '', map { "failed to unpack label $_\n" } 0..3;
        }
        $reads++;
        return $changed if $changed && $reads == 2;
        return $labels;
    }
    if ($cmd eq "fstyp -u '$path' 2>&1") {
        return "$signature\n" unless $cleared;
        return $post_sig if $post_sig;
        $?=256;
        return "fstyp: $path: filesystem not recognized\n";
    }
    if ($cmd =~ /^zpool labelclear/) {
        push @writes,$cmd;
        if ($clear_error) { $?=256; return '<failed>' }
        $cleared=1;
        return '';
    }
    die "Unexpected command: $cmd";
}
my %target=(reuse=>$path,reuse_guid=>$guid);
sub page {
    my ($method,$script,%params)=@_;
    local %in=%params;
    local $ENV{REQUEST_METHOD}=$method;
    local *STDOUT;
    my $html='';
    open STDOUT,'>',\$html or die $!;
    do $script;
    die $@ if $@;
    return $html;
}
sub preview { page('GET','./create.cgi',%target,@_) }
sub post { page('POST','./cmd.cgi',csrf_token=>csrf_token(),cmd=>'reuse',@_) }
my $buttons = media_label_table({labelled=>[[$path,'58G','Kingston',$serial,'DemoUSB',$guid]]},1);
like($buttons,qr/zm-search' href=.*do_search=1.*zm-danger' href=.*reuse_guid=$guid/s,'search and prepare actions adjacent');
unlike($buttons,qr/<form/,'no nested forms in the pool chooser');
{
    my $copy = $label =~ s/0 1 2 3/0 1/r;
    my $other = $label =~ s/0 1 2 3/2 3/r;
    $other =~ s/LABEL 0/LABEL 2/;
    local $labels = $copy.$other;
    like(preview(),qr/name='review_token'/,'grouped copies with matching identities');
    $labels = $copy.($other =~ s/state: 1/state: 0/r);
    eval { preview() };
    like($@,qr/\Q$text{reuse_export}\E/,'mixed export states rejected at preview');
    $labels = $copy.($other =~ s/pool_guid: \d+/pool_guid: 321/r);
    eval { preview() };
    like($@,qr/\Q$text{reuse_export}\E/,'conflicting label GUIDs rejected at preview');
}
{
    my $rows = [[$path,'58G','Disk A',$serial,'DemoUSB',$guid],['/dev/da2p1','10G','Disk B','TEST-456','Other','123']];
    like(media_label_table({labelled=>$rows},1),qr/Prepare for reuse \(\/dev\/da11p1\).*Prepare for reuse \(\/dev\/da2p1\)/s,'each target is identified when there are several');
    local $acl{upool_destroy}=0;
    my $read_only = media_label_table({labelled=>$rows},1);
    unlike($read_only,qr/href='create\.cgi\?reuse=/,'destructive action hidden without permission');
    like($read_only,qr/do_search=1/,'search still available');
}
my $html=preview(confirm=>'yes',typed_pool=>'DemoUSB');
like($html,qr{Risk of data loss.*da11p1.*TEST-123.*DemoUSB.*$guid.*zpool labelclear -f}s,'preview displays exact target and risk');
unlike($html,qr/name='serial'/,'serial checked automatically');
like($html,qr/name='typed_pool'.*name='confirm'.*Remove ZFS labels/s,'separate explicit confirmation');
my ($token)=$html =~ /name='review_token' value='(\w+)'/;
my ($issued)=$html =~ /name='issued' value='(\d+)'/;
ok($token && $issued && !@writes,'GET cannot clear media');
my %apply=(%target,review_token=>$token,issued=>$issued,typed_pool=>'DemoUSB',confirm=>'yes');
sub denied {
    my ($why,@args)=@_;
    local $reads=0;
    my $before=@writes;
    eval { post(%apply,@args) };
    ok($@ && @writes==$before,$why);
}
denied('csrf',csrf_token=>'bad');
denied('no token',review_token=>'');
denied('wrong token',review_token=>'wrong');
denied('must acknowledge',confirm=>'');
denied('must type old name',typed_pool=>'usbpool');
denied('expired plan',issued=>time-601);
denied('dry run cannot clear',dryrun=>1);
denied('path tampering',reuse=>'/dev/da11p1;true');
denied('repeated path',reuse=>"$path\0$path");
denied('different pool GUID',reuse_guid=>'567');
eval { page('GET','./cmd.cgi',cmd=>'reuse',csrf_token=>csrf_token(),%apply) };
ok($@ && !@writes,'GET on command handler refused');
for my $flag (qw(upool_destroy uforce_pool upool_properties)) {
    local $acl{$flag}=0;
    denied("ACL $flag");
    eval { preview() };
    ok($@,"preview also checks $flag");
}
for my $flag (qw(pool_destroy pool_properties)) {
    local $config{$flag}=0;
    denied("configuration $flag");
}
{ local $^O='linux'; denied('FreeBSD only') }
{ local $mode='r1w0e0'; denied('busy GEOM') }
{ local $mounted="$path /mnt ufs rw 0 0\n"; denied('mounted') }
{ local $swap="$path 1000 0\n"; denied('swap') }
{ local $serial='different'; denied('USB swapped') }
{ local $serial='unknown'; denied('missing serial') }
{ local $active="DemoUSB\t$guid\n"; denied('pool reimported') }
{ local $status="pool: tank\nconfig:\n  $vdev ONLINE 0 0 0\n"; denied('vdev in active pool') }
{ local $status=''; denied('active status unavailable') }
{ local $signature='exfat'; denied('foreign signature') }
{ local $labels=$label =~ s/state: 1/state: 0/r; denied('active or foreign label') }
{ local $labels=$label =~ s/2 3/2/r; denied('partial label set') }
{ local $labels=$label =~ s/LABEL 0/LABEL 0 (Bad label cksum)/r; denied('checksum failure') }
{ local $labels=$label =~ s/txg: 827/txg: 828/r; denied('label changed after preview') }
{ local $changed=$label =~ s/txg: 827/txg: 828/r; denied('changed after inventory') }
{ my $lock=storage_lock(); denied('concurrent write') }
is(scalar @writes,0,'all rejected cases read only');
{
    local @writes;
    local $clear_error=1;
    like(post(%apply),qr/Label removal failed.*&lt;failed&gt;/s,'command failure escaped');
    is(scalar @writes,1,'no forced retry');
}
{
    local @writes;
    local $cleared;
    local $still_labelled=1;
    like(post(%apply),qr/could not be verified/,'success exit alone is insufficient');
}
{
    local @writes;
    local $cleared;
    local $post_sig="ufs\n";
    like(post(%apply),qr/could not be verified/,'another signature after clear prevents success');
}
{
    local @writes;
    local $cleared;
    local $bad_read=1;
    like(post(%apply),qr/could not be verified/,'read error with zdb exit 2 is not verified clearance');
}
my $result=post(%apply);
like($result,qr{ZFS labels were removed.*create\.cgi\?create=zpool}s,'verified result links to new pool');
is_deeply(\@writes,["zpool labelclear -f '$path' 2>&1"],'one command, exactly the selected partition, no pool created');
is($logs[-1][3]{result},'ok','verified success logged');
denied('replay after label removal');
done_testing();
