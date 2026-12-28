# Invoked after the command handler's POST, CSRF, configuration and ACL checks.
use strict;
use warnings;
use Digest::SHA qw(hmac_sha256_hex);
our (%in,%text);

sub replacement_source {
    my ($pool, $vdev) = @_;
    zfs_error('Invalid pool or vdev') unless $pool =~ /\A[A-Za-z][A-Za-z0-9._-]*\z/ && !is_vdev_group($vdev);
    # Match the named tree to the GUID tree and verify the layout stayed stable.
    my $named = pool_status_output($pool);
    my $cmd = 'zpool status -g '.shell_quote($pool);
    my $guids = `$cmd 2>&1`;
    zfs_error('Cannot read vdev GUIDs') if $? != 0;
    my $again = pool_status_output($pool);
    my @trees;
    for my $text ($named, $guids, $again) {
        my ($body) = $text =~ /^ *config:\s*(.*?)(?:^ *errors:|\z)/ms;
        zfs_error('Cannot read pool topology') unless defined $body;
        my @rows;
        for my $line (split /\n/, $body) {
            next if $line =~ /^\s*(?:NAME\s+|$)/;
            next unless $line =~ /^(\s*)(\S+)\s+([A-Z]+)\b/;
            push @rows, [length($1), $2, $3];
        }
        zfs_error('Missing pool topology') unless @rows;
        shift @rows; # Pool root, which may be a GUID in the second view.
        push @trees, \@rows;
    }
    my ($before, $ids, $after) = @trees;
    zfs_error('Pool topology changed') unless @$before == @$ids && @$ids == @$after;
    my @matches;
    for my $i (0 .. $#$before) {
        my ($indent, $name, $state) = @{$before->[$i]};
        zfs_error('Pool topology changed') unless $name eq $after->[$i][1] &&
            $state eq $after->[$i][2] && $state eq $ids->[$i][2] && $indent == $ids->[$i][0];
        push @matches, [$ids->[$i][1], $state] if $name eq $vdev;
    }
    zfs_error('Cannot uniquely identify the selected vdev') unless @matches == 1 && $matches[0][0] =~ /^[1-9]\d*$/;
    return @{$matches[0]};
}

sub replacement_candidates {
    my ($vdev,$report) = @_;
    my (undef, $old_disk) = disk_paths($vdev);
    my %busy;
    $busy{$old_disk} = 1 if defined $old_disk;
    my $all = `zpool status -P 2>&1`;
    zfs_error('Cannot check imported pools') if $? != 0 || $all !~ /^\s*pool:/m;
    while ($all =~ /^\s+(\/dev\/\S+)\s+[A-Z]+\b/gm) {
        my (undef, $disk) = disk_paths($1);
        $busy{$disk} = 1 if $disk;
    }
    my $disks = list_disk_ids(1, 1);
    @$report{qw(blocked labelled)} = @$disks{qw(blocked labelled)} if $report;
    my %candidates;
    for my $label (keys %{$disks->{byid}}) {
        my $path = $disks->{byid}{$label};
        next unless $path =~ m{\A/dev/[\w./:+-]+\z} && $path !~ m{/\.\.?/};
        my ($device, $disk) = disk_paths($path);
        next unless $disk && !$busy{$disk} && (-b $device || ($^O eq 'freebsd' && -c $device));
        next if $label =~ /inactive|swap|in use|in ZFS pool/i;
        $candidates{$path} = $label;
    }
    return \%candidates;
}

sub device_bytes {
    my ($path) = @_;
    return 0 unless defined $path && -e $path;
    my $cmd = ($^O eq 'freebsd' ? 'diskinfo ' : 'lsblk -bdno SIZE ').shell_quote($path);
    my $out = `$cmd 2>/dev/null`;
    return 0 if $? != 0;
    my ($size) = $^O eq 'freebsd' ? $out =~ /^\S+\s+\d+\s+(\d+)/ : $out =~ /^\s*(\d+)\s*$/;
    return $size || 0;
}

sub check_replacement_media {
    my ($path) = @_;
    my $q = shell_quote($path);
    my $labels = zdb_label_info($path);
    zfs_error('A ZFS label was found or the label check failed') unless $labels && $labels->{empty};
    if ($^O eq 'linux') {
        my $out = `lsblk -nro TYPE,FSTYPE,MOUNTPOINT,RO $q 2>&1`;
        zfs_error('Replacement must be a writable disk or partition without children, signatures or mounts')
            if $? != 0 || $out !~ /\A(?:disk|part)\s+0\s*\z/;
        my $types = `wipefs -n -o TYPE --noheadings $q 2>&1`;
        zfs_error('Disk signatures found or wipefs check failed') if $? != 0 || $types =~ /\S/;
        return;
    } elsif ($^O eq 'freebsd') {
        my @identity = freebsd_idle_target($path);
        my $conflict = freebsd_conflict($path,@identity[2,3]);
        zfs_error("$path - $conflict") if length $conflict;
        return @identity;
    } else {
        zfs_error('Replacement checks require FreeBSD or Linux');
    }
}

sub replacement_details {
    my ($name) = @_;
    my ($path, $disk) = disk_paths($name);
    my ($model, $serial, $temp) = get_disk_details($name);
    return { name => $name, path => $path // '-', disk => $disk // '-', model => $model,
             serial => $serial, bytes => device_bytes($path), temp => $temp };
}

sub replacement_token {
    my ($pool, $guid, $state, $old, $new) = @_;
    zfs_error('Cannot verify replacement size or serial number') if !$new->{bytes} || !$new->{serial} || $new->{serial} eq '-';
    zfs_error('Select a different physical disk') if $old->{disk} eq $new->{disk} || $old->{serial} eq $new->{serial};
    zfs_error('The replacement is smaller than the current device') if $old->{bytes} && $new->{bytes} < $old->{bytes};
    my @identity = map { @{$_}{qw(name path disk model serial bytes)} } ($old, $new);
    return hmac_sha256_hex(join("\0", csrf_token(), $pool, $guid, $state, $new->{media} // '', @identity), get_csrf_secret());
}

sub preview_or_replace_device {
    local $ENV{LC_ALL} = 'C';
    my $lock = storage_lock() if $in{confirm} && $^O =~ /^(?:linux|freebsd)$/;
    my ($pool, $vdev, $path) = @in{qw(pool vdev new)};
    my ($guid, $state) = replacement_source($pool, $vdev);
    my %report;
    my $choices = replacement_candidates($vdev,\%report);
    print media_notices(\%report), media_label_table(\%report,0);
    my $old = replacement_details($vdev);
    print '<h3>Replace '.h($vdev).' in '.h($pool).'</h3>';
    print '<p>Vdev GUID '.h($guid).' &mdash; '.h($state).'</p>';
    my @devices = ($old);
    my ($token, $new);
    if ($path) {
        zfs_error('The selected disk is no longer available') unless exists $choices->{$path};
        $new = replacement_details($path);
        my ($media, $serial, undef, $bytes) = check_replacement_media($new->{path});
        zfs_error('Device size changed') if defined $bytes && $bytes != $new->{bytes};
        $new->{media} = $media // '';
        $new->{serial} = $serial if $serial && $new->{serial} eq '-';
        my $health = smart_health(disk_smart_output($new->{disk}, {}));
        zfs_error('Replacement failed SMART health check') if $health eq 'FAILED';
        zfs_error('Replacement disk temperature is critical') if smart_level($new->{temp}, $health) eq 'CRITICAL';
        print result_box('warning','SMART health could not be verified.') if $health eq 'Unknown';
        $token = replacement_token($pool, $guid, $state, $old, $new);
        push @devices, $new;
    }
    print ui_columns_start(['Role','Device','Disk','Model','Serial','Capacity','Temperature']);
    for my $d (@devices) {
        print ui_columns_row([$d == $old ? 'Current' : 'Replacement',
            (map { h($_) } @$d{qw(name disk model serial)}),
            $d->{bytes} ? h(to_iec($d->{bytes})) : 'Unknown', ui_disk_temperature($d->{temp})]);
    }
    print ui_columns_end();
    print result_box('warning','Current device size is unavailable. ZFS will check the minimum size.') unless $old->{bytes};
    if (!$path && !keys %$choices) {
        print result_box('warning','No eligible replacement devices were found.');
        return;
    }
    my $cmd;
    if ($path) {
        $cmd = 'zpool replace '.join(' ', map { shell_quote($_) } ($pool, $guid, $path));
        if (($in{confirm} // '') eq 'yes' && ($in{replacement_token} // '') eq $token &&
            ($in{serial} // '') eq $new->{serial}) {
            # SMART and identity probes can take time. Recheck the target
            # after them, just as pool creation does after its dry run.
            my ($fresh) = check_replacement_media($new->{path});
            zfs_error($text{review_changed}) unless ($fresh // '') eq $new->{media};
            ui_cmd("GUID $guid in $pool with $path", $cmd);
            return;
        }
        print result_box('warning',$text{review_changed}) if $in{replacement_token};
        print '<pre>'.h($cmd).'</pre>', disk_links($new->{disk},$new->{path});
    }
    print ui_form_start('cmd.cgi', 'post'), ui_csrf_hidden();
    print ui_hidden('cmd', 'replace'), ui_hidden('pool', $pool), ui_hidden('vdev', $vdev);
    if ($path) {
        print ui_hidden('new', $path), ui_hidden('replacement_token', $token);
        print '<p>Type the replacement serial number to confirm: ', ui_textbox('serial', '', 32), '</p>';
        print ui_checkbox('confirm', 'yes', 'I understand that data on the replacement device will be lost.'), '<br>';
        print ui_submit('Replace device');
    } else {
        my @options = map { [$_, $choices->{$_}] } sort keys %$choices;
        print ui_select('new', undef, \@options, 1, 0, 0), ' ', ui_submit('Preview replacement');
    }
    print ui_form_end();
}
1;
