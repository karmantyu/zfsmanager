use strict;
use warnings;
use Digest::SHA qw(hmac_sha256_hex);
our (%text, %in, $zpool_imports_error);
require './replace-device.pl';

sub review_token {
    return hmac_sha256_hex(join("\0", csrf_token(), @_), get_csrf_secret());
}

# Restore only editable properties. Never carry approval, force or CSRF data
# into a link. create.cgi intersects the selection with fresh disk inventory.
sub pool_edit_url {
    my %opts = create_opts();
    my @query = ('create=zpool','xnavigation=1','add_inherit='.($in{add_inherit} ? 1 : 0));
    for my $key (qw(pool vdev mountpoint version ashift filter_boot filter_used), sort keys %opts) {
        push @query, $key.'='.u($in{$key}) if defined $in{$key} && length $in{$key};
    }
    push @query, 'devs='.u(join(';',split /\0/,$in{devs}));
    return 'create.cgi?'.join('&',@query);
}

sub pool_review_form {
    my ($token, $force, $name) = @_;
    print result_box('warning',$text{review_changed}) if $in{review_token};
    print ui_form_start('cmd.cgi','post'), ui_csrf_hidden();
    my %opts = create_opts();
    for my $key (qw(cmd pool devs vdev mountpoint version ashift add_inherit import dir destroyed filter_boot filter_used),
                 sort keys %opts) {
        next unless defined $in{$key} && length $in{$key};
        print ui_hidden($key, $_) for split /\0/, $in{$key};
    }
    print ui_hidden('review_token',$token);
    if ($in{cmd} eq 'import') {
        print ui_checkbox('no_mount',1,$text{import_nomount},$in{no_mount}), '<br>';
        print ui_checkbox('force','-f',$text{import_force},$force), '<br>' if !$in{destroyed} && has_acl_permission('uforce_pool');
        print result_box('warning',$text{import_changes});
    } elsif ($force) {
        print ui_hidden('force','-f');
    }
    if ($force) {
        print result_box('warning',"$text{force_ack} $name"), '<p>',
            ui_textbox('typed_pool','',30),'</p>';
    }
    print ui_checkbox('confirm','yes',$text{$in{cmd} eq 'import' ? 'confirm_import' : 'confirm_create'}),
        ' ',ui_submit($text{review_apply}),ui_form_end();
}

sub review_approved {
    my ($token,$force,$name) = @_;
    return !$in{dryrun} && ($in{review_token} // '') eq $token &&
        ($in{confirm} // '') eq 'yes' && (!$force || ($in{typed_pool} // '') eq $name);
}

sub pool_result {
    my ($name,$expected) = @_;
    my $out = backquote_command('zpool list -Hp -o name,guid,health '.shell_quote($name).' 2>&1');
    my $ok = !$? && defined $out && $out =~ /\A\Q$name\E\t([1-9]\d*)\tONLINE\s*\z/ &&
        (!$expected || $1 eq $expected);
    audit_change($in{cmd}.'_verify',$name,$ok ? 'ok' : 'unverified');
    print result_box($ok ? 'success' : 'danger',$ok ? $text{cmd_success} : $text{verify_failed});
    return $ok;
}

sub pool_device_node {
    my ($path) = @_;
    return -c $path && $path =~ m{\A/dev/[a-z]+\d+(?:p\d+)?\z} if $^O eq 'freebsd';
    return $^O eq 'linux' && -b $path;
}

sub pool_media {
    my ($devices) = @_;
    my (%seen, @rows, %smart, %physical);
    if ($^O eq 'freebsd') {
        my $names = backquote_command('sysctl -n kern.disks 2>/dev/null');
        zfs_error('Cannot list physical disks') if $? || !$names;
        %physical = map { ("/dev/$_" => 1) } split ' ', $names;
    }
    for my $dev (@$devices) {
        zfs_error('Invalid storage path') unless $dev =~ m{\A/dev/[\w.:\-+/]+\z} && $dev !~ m{/(?:\.\.?)?(?:/|\z)};
        my ($path,$disk) = disk_paths($dev);
        zfs_error('Select a physical disk or partition') unless $path && $disk &&
            pool_device_node($path) && ($^O ne 'freebsd' || ($physical{$disk} && $dev eq $path));
        my ($id,$serial,$sector,$bytes) = check_replacement_media($path);
        my ($model,$sn,$temp) = get_disk_details($path, \%smart);
        if ($^O eq 'linux') {
            $bytes = device_bytes($path);
            $serial = $sn;
            my $info = backquote_command('lsblk -bdno LOG-SEC,PHY-SEC,PARTUUID,PARTTYPE '.shell_quote($path).' 2>/dev/null');
            zfs_error('Cannot verify Linux device geometry') if $? || !$info || $info !~ /^\s*(\d+)\s+(\d+)/;
            $sector = $1;
            zfs_error('Reserved partition') if $info =~ /(?:c12a7328|21686148|0657fd6d|e3c9e316|0xef\b|0x82\b)/i;
            $id = "$serial|$info";
        }
        zfs_error('Missing disk identity or size') unless $bytes && $serial && $serial !~ /^(?:-|unknown|0+)$/i;
        zfs_error('Select different physical disks') if $seen{"path:$disk"}++ || $seen{"id:$serial"}++;
        my $health = smart_health(disk_smart_output($disk, \%smart));
        zfs_error('Critical disk health or temperature') if $health eq 'FAILED' || smart_level($temp,$health) eq 'CRITICAL';
        push @rows, { dev=>$dev, path=>$path, disk=>$disk, id=>$id, model=>$model,
            serial=>$serial, bytes=>$bytes, sector=>$sector, health=>$health, temp=>$temp };
    }
    return \@rows;
}

sub create_signature {
    my ($cmd,$rows) = @_;
    return review_token('create',$cmd,$in{add_inherit} || 0,
        map { @$_{qw(dev path disk id model serial bytes sector health)} } @$rows);
}

sub review_pool_create {
    my ($cmd,$layout,$devices) = @_;
    my $name = $in{pool};
    zfs_error('Invalid new pool name') unless $name =~ /\A[A-Za-z][A-Za-z0-9._-]*\z/;
    zfs_error('Invalid pool command') unless $cmd && $cmd =~ /^zpool create /;
    my %minimum = (stripe=>1,mirror=>2,raidz1=>2,raidz2=>3,raidz3=>4);
    zfs_error('Insufficient devices for this topology') if !$minimum{$layout} || @$devices < $minimum{$layout};
    my $force = ($in{force} // '') eq '-f';
    my $lock = storage_lock() if $in{review_token} && !$in{dryrun};
    my $rows = pool_media($devices);
    my $token = create_signature($cmd,$rows);
    my $dry = $cmd =~ s/^zpool create /zpool create -n /r;
    my $out = backquote_command("$dry 2>&1");
    if ($? || !defined $out) {
        print result_box('danger',join("\n",$text{dry_failed},$out // ''));
        return 'failed';
    }
    if (review_approved($token,$force,$name)) {
        zfs_error($text{review_changed}) unless $token eq create_signature($cmd,pool_media($devices));
        return 'failed' unless ui_cmd($name,$cmd);
        return 'unverified' unless pool_result($name);
        finish_inheritance($name);
        return 'created';
    }
    print '<h3>'.h($in{dryrun} ? $text{dry_run} : $text{review_pool}).' &middot; '.h($name).'</h3>';
    print ui_columns_start([map { h($text{$_} || $_) } qw(device model serial capacity disk_sector SMART temperature)]);
    my ($sum,$min) = (0,undef);
    for my $r (@$rows) {
        $sum += $r->{bytes};
        $min = $r->{bytes} if !defined $min || $r->{bytes} < $min;
        print ui_columns_row([h($r->{dev}).' '.disk_links($r->{disk},$r->{path}),
            (map { h($_) } ($r->{model},$r->{serial},to_iec($r->{bytes}),$r->{sector})),
            status_badge($r->{health}), ui_disk_temperature($r->{temp})]);
    }
    print ui_columns_end();
    my ($parity) = $layout =~ /^raidz([123])$/;
    my $estimate = $layout eq 'stripe' ? $sum : $layout eq 'mirror' ? $min : $min * (@$rows - $parity);
    print '<p>'.h($layout.' / ashift '.($in{ashift} || 'auto').' / '.$text{estimated}.' '.to_iec($estimate)).'</p>';
    print result_box('success',$text{dry_ok}), '<pre>'.h("$dry\n$out").'</pre>';
    return 'dryrun' if $in{dryrun};
    print result_box('warning',$text{review_pending}), '<pre>'.h($cmd).'</pre>';
    print result_box('info',$text{acl_requested}) if $in{add_inherit};
    pool_review_form($token,$force,$name);
    return 'preview';
}

sub review_pool_import {
    my $lock = storage_lock() if $in{review_token};
    my %all = zpool_imports($in{dir}, $in{destroyed});
    zfs_error($zpool_imports_error) if $zpool_imports_error;
    my @matches = grep { ($_->{id} // '') eq $in{import} || $_->{pool} eq $in{import} } values %all;
    zfs_error('Select a unique pool GUID') unless @matches == 1;
    my ($name,$id,$state) = @{$matches[0]}{qw(pool id state)};
    zfs_error('Unverified import target') unless $id && $id =~ /^\d+$/ && is_valid_pool_name($name) && $state;
    my $force = $in{destroyed} || ($in{force} // '') eq '-f';
    my $cmd = 'zpool import'.($in{dir} ? ' -d '.shell_quote($in{dir}) : '').
        ($in{destroyed} ? ' -D' : '').($force ? ' -f' : '').($in{no_mount} ? ' -N' : '')." $id";
    my $token = review_token('import',$cmd,$name,$state);
    if (review_approved($token,$force,$name)) {
        pool_result($name,$id) if ui_cmd($name,$cmd);
        return;
    }
    print '<h3>'.h("$name / $id / ").status_badge($state).'</h3><pre>'.h($cmd).'</pre>';
    $in{import} = $id;
    pool_review_form($token,$force,$name);
}
1;
