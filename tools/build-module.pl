use strict;
use warnings;
use Archive::Tar;
use Digest::SHA qw(sha256_hex);
my @files = qw(module.info defaultacl config config.info lang/en lang/hu LICENSE
    about.cgi cmd.cgi config-vdev.cgi create.cgi diff.cgi index.cgi property.cgi select.cgi status.cgi
    acl_security.pl zfsmanager-lib.pl operation-preview.pl smart-monitor.pl snapshot-backup.pl
    replace-device.pl storage.pl overview.pl media.pl reuse.pl pool-review.pl growth.pl log_parser.pl help/intro.html help/intro.hu.html);
my $out = Archive::Tar->new;
my %expected;
my $version;
for my $file (@files) {
    open my $fh, '<:raw', $file or die "$file: $!";
    local $/;
    my $data = <$fh>;
    $data =~ s/\r\n/\n/g;
    if ($file eq 'module.info') {
        ($version) = $data =~ /^version=(\d+\.\d+)$/m;
        die 'Invalid module version' unless $version;
    }
    die 'Version mismatch' if $file eq 'lang/en' && $data !~ /^index_version=\Q$version\E$/m;
    my $mode = $file =~ /\.cgi$|^smart-monitor\.pl$/ ? 0755 : 0644;
    my $name = "zfsmanager/$file";
    $expected{$name} = [$mode,sha256_hex($data)];
    $out->add_data($name,$data,{mode=>$mode,uid=>0,gid=>0,uname=>'root',gname=>'root'});
}
my $name = "zfsmanager-$version.wbm.gz";
$out->write($name,1) or die "Cannot write $name";
my $check = Archive::Tar->new($name,1);
for my $f ($check->get_files) {
    my $exp = delete $expected{$f->full_path} or die $f->full_path;
    die $f->full_path unless $exp->[0] == $f->mode && sha256_hex($f->get_content) eq $exp->[1];
}
die 'Missing files' if keys %expected;
print "$name verified (".scalar(@files)." files)\n";
