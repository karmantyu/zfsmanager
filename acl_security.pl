
require 'zfsmanager-lib.pl';

# acl_security_form(&options)
sub acl_security_form
{
my ($access)=@_;
for my $flag (qw(uexpand uforce_pool usmart_refresh)) {
    print ui_table_row($text{$flag},ui_yesno_radio($flag,$access->{$flag} // $access->{upool_properties}));
}

print ui_table_row("Destructive pool features",
  ui_yesno_radio("upool_destroy", $access->{'upool_destroy'}));
print ui_table_row("Destructive file system features",
  ui_yesno_radio("uzfs_destroy", $access->{'uzfs_destroy'}));
print ui_table_row("Destructive snapshot features",
  ui_yesno_radio("usnap_destroy", $access->{'usnap_destroy'}));
print ui_table_row("Pool property administration",
  ui_yesno_radio("upool_properties", $access->{'upool_properties'}));
print ui_table_row("File system property administration",
  ui_yesno_radio("uzfs_properties", $access->{'uzfs_properties'}));
print ui_table_row("Roll back datasets to snapshots",
  ui_yesno_radio("urollback", $access->{'urollback'} // $access->{'uzfs_destroy'}));

}

sub acl_security_save
{
my ($access, $in) = @_;
for my $flag (qw(uexpand uforce_pool usmart_refresh)) {
    $access->{$flag} = ($in->{$flag} // '') eq '1' ? 1 : 0;
}
$access->{'upool_destroy'} = $in->{'upool_destroy'};
$access->{'uzfs_destroy'} = $in->{'uzfs_destroy'};
$access->{'usnap_destroy'} = $in->{'usnap_destroy'};
$access->{'upool_properties'} = $in->{'upool_properties'};
$access->{'uzfs_properties'} = $in->{'uzfs_properties'};
$access->{'urollback'} = $in->{'urollback'} eq '1' ? 1 : 0;
}
