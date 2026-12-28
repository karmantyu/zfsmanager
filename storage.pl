# Storage probes are scoped to a request. Write checks always re-read the device.
use strict;
use warnings;
our (%in, %text, $module_var_directory, $display_probes);
use Fcntl qw(:flock);

sub storage_lock {
    open my $fh, '>>', "$module_var_directory/storage.lock" or zfs_error('Cannot open storage lock');
    flock($fh, LOCK_EX | LOCK_NB) or zfs_error('Another storage operation is running');
    return $fh;
}

sub geom_disk {
    my ($disk) = @_;
    my ($name) = $disk =~ m{\A/dev/([a-z]+\d+)\z} or return;
    my $out = display_probe('geom disk list '.shell_quote($name).' 2>/dev/null');
    return if $? || !$out || $out !~ /^Geom name:\h+\Q$name\E\h*$/m;
    my %info;
    while ($out =~ /^\h+(mediasize|sectorsize|stripesize|stripeoffset|mode|ident|lunid|descr|rotationrate|candelete):\h+(.+?)\h*$/gmi) {
        my ($key,$value) = (lc $1,$2);
        return if exists $info{$key};
        $value =~ s/\h.*// if $key =~ /size$/;
        $info{$key} = $value;
    }
    return \%info;
}

# Match the provider, partition table and byte geometry before relying on
# either the GPT type or the sector count. The caller checks the access mode.
sub verified_zfs_partition {
    my ($ds,$name,$idx) = @_;
    my $p = $ds->{partitions}{$idx};
    my @rows = grep { ($_->{index} // '') eq $idx } @{$ds->{entries}};
    return unless $ds->{verified} && $ds->{scheme} eq 'GPT' && $ds->{device_name} eq $name &&
        @rows == 1 && $p && $p->{name} eq $name.'p'.$idx && !$p->{boot} &&
        ($p->{type} // '') eq 'freebsd-zfs' &&
        ($p->{rawuuid} // '') =~ /\A[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\z/i &&
        ($p->{sectorsize} // '') =~ /\A[1-9]\d*\z/ && $rows[0]{size} &&
        ($p->{mediasize} // '') eq $rows[0]{size} * $p->{sectorsize} &&
        ($p->{offset} // '') eq $rows[0]{start} * $p->{sectorsize};
    return $p;
}

sub freebsd_target {
    my ($path) = @_;
    my ($name, $idx) = $path =~ m{\A/dev/([a-z]+\d+)(?:p([1-9]\d*))?\z}
        or zfs_error('Select a physical disk or GPT partition');
    my $g = geom_disk("/dev/$name") or zfs_error('Cannot identify GEOM disk');
    my ($id) = grep { defined && !/\A\h*(?:-|\(null\)|unknown|0+)?\h*\z/i } @$g{qw(ident lunid)};
    zfs_error('Cannot verify media identity or geometry') unless $id &&
        ($g->{sectorsize} // '') =~ /^[1-9]\d*$/ && ($g->{mediasize} // '') =~ /^[1-9]\d*$/;
    my $target = $g;
    if (defined $idx) {
        my $ds = get_disk_structure($name);
        my $p = verified_zfs_partition($ds,$name,$idx);
        zfs_error('Cannot verify an idle GPT data partition') unless $p && $p->{sectorsize} eq $g->{sectorsize};
        $target = $p;
    }
    zfs_error('GEOM device is busy or access counts are unknown') unless ($target->{mode} // '') eq 'r0w0e0';
    my $identity = join '|', map { $_ // '' } (@$g{qw(ident lunid mediasize sectorsize stripesize)},
        @$target{qw(rawuuid offset mediasize)});
    return ($identity, $id, $g->{sectorsize}, $target->{mediasize}, $g);
}

sub freebsd_idle_target {
    my ($path) = @_;
    my $parts = `gpart show 2>&1`;
    zfs_error('Cannot verify partition tables') if $? != 0;
    my $name = $path;
    $name =~ s{^/dev/}{};
    zfs_error('The selected disk contains a partition table')
        if $parts =~ /^\s*=>\s+\d+\s+\d+\s+\Q$name\E\s+/m;
    my $mounts = `mount -p`;
    zfs_error('Cannot check mounts') if $? != 0;
    my $swap = `swapinfo -k`;
    zfs_error('Cannot check swap') if $? != 0;
    for my $line (split /\n/, "$mounts\n$swap") {
        next unless $line =~ m{^(/dev/\S+)};
        my ($used) = disk_paths($1);
        zfs_error('Device is mounted or in use as swap') if $used eq $path;
    }
    return freebsd_target($path);
}

# Optional navigation only. Never load bsdfdisk code or use it for decisions
# about disk ownership. Webmin's access check applies to this request only.
sub bsdfdisk_root {
    return '' unless $^O eq 'freebsd' && defined(&foreign_available) && defined(&module_root_directory);
    return $display_probes->{bsdfdisk_root} if $display_probes && exists $display_probes->{bsdfdisk_root};
    my $root = foreign_available('bsdfdisk') ? (module_root_directory('bsdfdisk') || '') : '';
    $display_probes->{bsdfdisk_root} = $root if $display_probes;
    return $root;
}

sub disk_links {
    my ($disk, $path) = @_;
    return '' unless defined $disk && $disk =~ m{\A/dev/[a-z]+\d+\z};
    my $root = bsdfdisk_root() or return '';
    my $arg = '?device='.u($disk);
    my @links;
    for my $item (['edit_disk','disk_layout'], ['smart','disk_report'], ['edit_slice','disk_partition']) {
        my ($page,$key) = @$item;
        next unless -f "$root/$page.cgi";
        my $url = "../bsdfdisk/$page.cgi$arg";
        if ($page eq 'edit_slice') {
            next unless defined $path && $path =~ /^\Q$disk\E[ps](\d+)$/;
            $url .= '&slice='.$1;
        }
        push @links, "<a href='".h($url)."'>".h($text{$key}).'</a>';
    }
    return join ' &middot; ', @links;
}

sub usb_media_type {
    my ($device) = @_;
    my $name = ($device =~ m{^/dev/(\w+)$})[0];
    return unless $name =~ /\Ada\d+\z/;
    return unless has_command('camcontrol');
    local $ENV{LC_ALL} = 'C';
    my $out = display_probe('camcontrol devlist -v 2>/dev/null');
    return if $? || !defined $out;
    my %usb;
    for (split /\n/, $out) {
        $usb{$1} = 1 if /^\s*(scbus\d+)\s+on\s+(?:umass-sim|uas)\d+\b/;
        next unless /\bat (scbus\d+) target \d+ lun \d+\s+\(([^()]*)\)\s*$/;
        my ($bus,$devices) = ($1,$2);
        return 'USB' if $usb{$bus} && grep { $_ eq $name } split /\s*,\s*/, $devices;
    }
    return;
}


sub geom_access_mode {
    my ($raw) = @_;
    my ($color,$label) = ('#818b96',$text{disk_unknown});
    if (defined $raw && $raw =~ /\Ar(\d+)w(\d+)e(\d+)\z/) {
        my ($read,$write,$exclusive) = ($1,$2,$3);
        if ($read || $write || $exclusive) {
            $color = '#cb8300';
            $label = text('disk_access_counts',$read,$write,$exclusive);
        } else {
            ($color,$label) = ('#258251',$text{disk_idle});
        }
    }
    my $code = length($raw // '') ? ' <code>'.h($raw).'</code>' : '';
    return '<span title="'.h($text{disk_access_help}).'"><span aria-hidden="true" style="color:'.$color.'">&#9679;</span> '.
        h($label).$code.' <button class="zm-access" type="button" aria-label="'.h($text{disk_mode}).
        '" popovertarget="zm-access-help" aria-describedby="zm-access-help">&#9432;</button></span>';
}

sub geom_help {
    return <<'STYLE'
<style>
button.zm-access {all:unset!important;color:#2772bb!important;cursor:help!important;padding:0 .25em!important}
button.zm-access:focus-visible {outline:2px solid currentColor!important}
#zm-access-help {display:none;box-sizing:border-box;width:min(34em,calc(100vw - 2rem));padding:1em;border:1px solid #8794a5;border-radius:.5em;white-space:normal;line-height:1.55;box-shadow:0 .4em 1.5em #0003}
#zm-access-help:popover-open {display:block}
</style>
STYLE
    .'<div popover="auto" id="zm-access-help">'.h($text{disk_access_help}).'</div>';
}

sub geom_capacity {
    my ($bytes) = @_;
    return $text{disk_unknown} unless defined $bytes && $bytes =~ /^\d+$/;
    return to_iec($bytes)." ($bytes B)";
}

sub physical_details {
    my ($dev) = @_;
    return '' unless $^O eq 'freebsd';
    my ($path,$disk) = disk_paths($dev);
    return '' unless $disk && $disk =~ m{^/dev/([a-z]+\d+)$};
    my $base = $1;
    my $html = '<p>'.disk_links($disk,$path).'</p>';
    my $g = geom_disk($disk) or return $html;
    my $trim = $g->{candelete};
    my $rate = $g->{rotationrate};
    if (!defined $trim || !defined $rate) {
        my $extra = display_probe('diskinfo -v '.shell_quote($disk).' 2>/dev/null');
        if (!$? && defined $extra) {
            $trim //= $1 if $extra =~ /^\h*(yes|no)\h+#\h*TRIM\/UNMAP support\h*$/im;
            $rate //= $1 if $extra =~ /^\h*(\d+)\h+#\h*Rotation rate in RPM\h*$/im;
        }
    }
    my $support = !defined $trim ? $text{disk_unknown} :
        $trim =~ /^(?:1|yes|true)$/i ? $text{disk_supported} :
        $trim =~ /^(?:0|no|false)$/i ? $text{disk_unsupported} : $text{disk_unknown};
    my $medium = !defined $rate || $rate !~ /^\d+$/ ? $text{disk_unknown} :
        $rate ? "$rate RPM" : $text{disk_nonrotating};
    my $usb = usb_media_type($disk);
    $medium = $medium eq $text{disk_unknown} ? $usb : "$usb ($medium)" if $usb;
    my @chain = ($disk);
    unshift @chain,$path if $path ne $disk;
    unshift @chain,$dev unless $dev eq $path || "/dev/$dev" eq $path;
    my @rows = (
        [$text{disk_chain},join(' > ',@chain)],
        ["GEOM ($disk)",$g->{mode},1],
        [$text{disk_rotationrate},$medium],
        [$text{disk_trim},$support],
        [$text{disk_sector},$g->{sectorsize}],
        [$text{disk_stripesize},$g->{stripesize} || undef],
        [$text{disk_stripeoffset},$g->{stripesize} ? $g->{stripeoffset} : undef],
        [$text{disk_capacity},geom_capacity($g->{mediasize})],
        ['LUN ID',$g->{lunid}]);
    if ($path =~ /^\Q$disk\Ep(\d+)$/) {
        my $idx = $1;
        my $ds = get_disk_structure($base);
        my $p = $ds->{partitions}{$idx};
        if ($p && $p->{name} eq $base.'p'.$idx) {
            push @rows, ["GEOM ($path)",$p->{mode},1], [$text{part_capacity},geom_capacity($p->{mediasize})],
                [$text{part_type},$p->{type}], ['GPT UUID',$p->{rawuuid}];
            for my $e (@{$ds->{entries}}) {
                next unless $e->{type} eq 'free' && defined $p->{offset} && $p->{sectorsize} && $p->{mediasize};
                next unless $e->{start} * $p->{sectorsize} == $p->{offset} + $p->{mediasize};
                push @rows, [$text{disk_gap},to_iec($e->{size} * $p->{sectorsize})];
            }
        }
    }
    $html .= geom_help().ui_table_start($text{disk_info},'width=100%');
    for my $row (@rows) {
        my ($key,$value,$access) = @$row;
        next unless $access || length($value // '');
        $html .= ui_table_row(h($key),$access ? geom_access_mode($value) : h($value));
    }
    return $html.ui_table_end();
}

1;
