# FreeBSD media diagnostics. Adapted from bsdfdisk b44ed57.
use strict;
use warnings;
our (%text,%config);

# An explicit negative result means no recognized signature, not proof of
# unused media. Never accept an I/O failure, a warning or mixed output.
sub freebsd_signature {
    my ($path) = @_;
    return unless $path =~ m{\A/dev/[a-z]+\d+(?:p[1-9]\d*)?\z};
    local $ENV{LC_ALL} = 'C';
    my $cmd = 'fstyp -u '.shell_quote($path).' 2>&1';
    my $out = `$cmd`;
    my $rc = $?;
    return unless defined $out;
    return '' if $rc == 256 && $out =~ /\A(?:fstyp: )?\Q$path\E: filesystem not recognized\s*\z/;
    return unless !$rc && $out =~ /\A([a-z0-9_+-]+)\s*\z/i;
    return lc $1;
}

# Read only the two exFAT boot regions on the verified GPT provider. Never
# use a path supplied by a form, or infer that a failed read means empty.
sub read_exfat_boot_regions {
    my ($dev,$ss) = @_;
    return unless $dev =~ m{\A/dev/[a-z]+[0-9]+p[1-9][0-9]*\z}
        && $ss =~ /\A(?:512|1024|2048|4096)\z/ && !-l $dev && -c $dev;
    open my $fh, '<:raw', $dev or return;
    my $length = 24 * $ss;
    my $count = sysread($fh, my $data, $length);
    close $fh;
    return unless defined $count && $count == $length;
    return $data;
}

# Microsoft exFAT specification, section 3.4. VolumeFlags and PercentInUse
# can change independently of the checksum and of the backup copy.
sub exfat_boot_checksum_ok {
    my ($region,$ss) = @_;
    my %shift = (512=>9,1024=>10,2048=>11,4096=>12);
    return 0 unless length($region) == 12*$ss && substr($region,3,8) eq 'EXFAT   '
        && substr($region,510,2) eq "\x55\xaa"
        && ord(substr($region,108,1)) == $shift{$ss};
    my $sum = 0;
    for my $i (0 .. 11*$ss-1) {
        next if $i == 106 || $i == 107 || $i == 112;
        $sum = ((($sum >> 1) | (($sum & 1) << 31)) + ord(substr($region,$i,1))) & 0xffffffff;
    }
    return substr($region,11*$ss) eq (pack('V',$sum) x ($ss/4));
}

# This diagnostic never certifies files or makes a partition safe to erase.
sub exfat_layout_state {
    my ($data,$ss,$blocks) = @_;
    return 'unknown' unless defined $data && $ss =~ /\A(?:512|1024|2048|4096)\z/
        && length($data) == 24*$ss && $blocks >= 24;
    my ($primary,$backup) = (substr($data,0,12*$ss),substr($data,12*$ss));
    return 'unknown' unless exfat_boot_checksum_ok($primary,$ss)
        && exfat_boot_checksum_ok($backup,$ss)
        && substr($primary,64,42) eq substr($backup,64,42)
        && substr($primary,108,4) eq substr($backup,108,4);
    my $length = unpack('Q<',substr($primary,72,8));
    return 'unknown' if $length < 24;
    return $length > $blocks ? 'oversize' : 'fits';
}


# Only read raw sectors when an idle, identified GPT provider matches the
# partition table. Every diagnosis here still excludes the target from use.
sub freebsd_conflict {
    my ($path,$sector,$bytes) = @_;
    my $fs = freebsd_signature($path);
    return $text{media_unknown} || 'fstyp failed' unless defined $fs;
    return '' if $fs eq '';
    my $reason = ($text{media_found} || 'Filesystem signature').' '.($fs eq 'exfat' ? 'exFAT' : $fs);
    return $reason unless $fs eq 'exfat' && $path =~ /p\d+$/ &&
        defined $sector && $sector =~ /^(?:512|1024|2048|4096)$/ &&
        defined $bytes && $bytes >= 24*$sector && $bytes % $sector == 0;
    my $data = read_exfat_boot_regions($path,$sector);
    my $state = defined $data ? exfat_layout_state($data,$sector,$bytes/$sector) : 'unreadable';
    return $reason.'. '.($text{"exfat_$state"} || $state);
}

# da2p3 precedes da10p1. Preserve the original paths for display and commands.
sub disk_sort_key {
    my ($path) = @_;
    $path =~ s/(\d+)/sprintf('%04d',length($1)).$1/ge;
    return $path;
}

sub media_usage_table {
    my ($disks) = @_;
    my $rows = $disks->{in_use} or return '';
    my $html = '<details open><summary>'.h($text{media_in_use}).' ('.scalar(@$rows).')</summary>';
    $html .= ui_columns_start([@text{qw(media_path pool_size disk_model disk_serial media_usage)}],100);
    for my $item (@$rows) {
        my @cells = map { h($_ // '-') } @$item;
        $cells[0] = '<code>'.$cells[0].'</code>';
        $cells[4] = '<span aria-hidden="true" style="color:#cb8300">&#9679;</span> '.$cells[4];
        $html .= ui_columns_row(\@cells);
    }
    return $html.ui_columns_end().'</details>';
}

sub can_prepare_reuse {
    return $^O eq 'freebsd' && ($config{pool_properties} // '') eq '1'
        && ($config{pool_destroy} // '') eq '1' && has_acl_permission('upool_properties')
        && has_acl_permission('upool_destroy') && has_acl_permission('uforce_pool');
}

sub reuse_button_style {
    return <<'STYLE';
<style>
.zm-reuse-actions {display:flex;align-items:center;gap:.7em;flex-wrap:wrap;margin:.8em 0}
.zm-reuse-actions .zm-action {display:inline-block;font:inherit;font-weight:600;line-height:1.5;padding:.45em .95em;border:1px solid;border-radius:.35em;cursor:pointer;text-decoration:none!important}
.zm-reuse-actions .zm-search {background:#d9f3e2!important;border-color:#78bb91!important;color:#125b31!important}
.zm-reuse-actions .zm-danger {background:#fbe1e3!important;border-color:#db8e93!important;color:#90202b!important}
.zm-reuse-actions .zm-action:hover {filter:brightness(.94)}
.zm-reuse-actions .zm-action:focus-visible {outline:2px solid #3475cd;outline-offset:3px}
</style>
STYLE
}

sub reuse_search_button {
    return "<a class='zm-action zm-search' href='create.cgi?import=1&amp;do_search=1&amp;xnavigation=1'>".
        h($text{label_search}).'</a>';
}

sub media_label_table {
    my ($disks,$offer_search) = @_;
    my $rows = $disks->{labelled} or return '';
    my $html = '<details open><summary>'.h($text{media_labelled}).' ('.scalar(@$rows).')</summary>';
    $html .= ui_columns_start([@text{qw(media_path pool_size disk_model disk_serial label_pool label_guid)}],100);
    for my $item (@$rows) {
        my @cells = map { h($_ // '-') } @$item;
        $cells[0] = '<code>'.$cells[0].'</code>';
        $html .= ui_columns_row(\@cells);
    }
    $html .= ui_columns_end().result_box('warning',$text{label_hint});
    if ($offer_search) {
        $html .= reuse_button_style().'<div class="zm-reuse-actions">'.reuse_search_button();
        if (can_prepare_reuse()) {
            for my $item (@$rows) {
                my ($path,$guid) = @$item[0,5];
                my $url = 'create.cgi?reuse='.u($path).'&reuse_guid='.u($guid).'&xnavigation=1';
                my $label = $text{reuse_title}.(@$rows > 1 ? " ($path)" : '');
                $html .= "<a class='zm-action zm-danger' href='".h($url)."'>".h($label).'</a>';
            }
        }
        $html .= '</div>';
    }
    return $html.'</details>';
}

sub media_notices {
    my ($disks) = @_;
    my $blocked = $disks->{blocked};
    return '' unless $blocked && keys %$blocked;
    my $html = '<details open><summary>'.h($text{media_blocked}).'</summary><ul>';
    for my $path (sort keys %$blocked) {
        my ($disk) = $path =~ m{^(/dev/[a-z]+\d+)(?:p\d+)?$};
        $html .= '<li><code>'.h($path).'</code> &mdash; '.h($blocked->{$path}).' '.
            disk_links($disk,$path).'</li>';
    }
    return $html.'</ul></details>';
}
1;
