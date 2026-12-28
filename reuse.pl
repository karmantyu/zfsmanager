# Explicitly exported FreeBSD media only. Preview is read-only. The sole
# write is dispatched through cmd.cgi's POST, CSRF, ACL and configuration checks.
use strict;
use warnings;
our (%in,%text,$pool_guid_map,$display_probes);
require './pool-review.pl';

sub reuse_exported_label {
    my ($path) = @_;
    my $out = backquote_command('zdb -l '.shell_quote($path).' 2>&1');
    return if $? || !defined $out || $out =~ /failed to|bad label|checksum error/i;
    my ($name,$pool,$vdev,%slots);
    # zdb groups identical copies. Only examine the top-level GUID; a
    # vdev_tree can contain several additional GUIDs at deeper indentation.
    my @blocks = split /(?=^LABEL\h+\d+)/m,$out;
    for my $block (@blocks) {
        next unless $block =~ /^LABEL\h+/m;
        my ($first) = $block =~ /\ALABEL\h+([0-3])\h*$/m;
        return unless defined $first;
        my ($indent,$n) = $block =~ /^(\h+)name:\h+'([A-Za-z][A-Za-z0-9._:-]*)'\h*$/m;
        return unless defined $n;
        my @states = $block =~ /^\Q$indent\Estate:\h+(\S+)\h*$/mg;
        my @pools = $block =~ /^\Q$indent\Epool_guid:\h+(\S+)\h*$/mg;
        my @ids = $block =~ /^\Q$indent\Eguid:\h+(\S+)\h*$/mg;
        # POOL_STATE_EXPORTED == 1. An unknown, foreign-active or mixed
        # configuration is not permission to force a label clear.
        return unless @states == 1 && $states[0] eq '1' && @pools == 1 && @ids == 1
            && $pools[0] =~ /^[1-9]\d*$/ && $ids[0] =~ /^[1-9]\d*$/;
        return if defined $pool && ($n ne $name || $pools[0] ne $pool || $ids[0] ne $vdev);
        ($name,$pool,$vdev) = ($n,$pools[0],$ids[0]);
        my ($copies) = $block =~ /^\h*labels\h*=\h*([0-3](?:\h+[0-3])*)\h*$/m;
        my @indices = defined $copies ? split(/\h+/,$copies) : ($first);
        return unless $indices[0] eq $first;
        for my $i (@indices) { return if $slots{$i}++ }
    }
    return unless keys(%slots) == 4;
    return {name=>$name,guid=>$pool,vdev=>$vdev,raw=>$out};
}

sub reuse_identity {
    my ($path) = @_;
    my ($disk) = ($path // '') =~ m{\A/dev/([a-z]+\d+)(?:p[1-9]\d*)?\z};
    zfs_error($text{reuse_device}) unless $disk && pool_device_node($path) && !-l $path;
    my $names = backquote_command('sysctl -n kern.disks 2>/dev/null');
    zfs_error($text{reuse_device}) if $? || !$names || !grep { $_ eq $disk } split ' ',$names;
    my ($id,undef,undef,$bytes,$g) = freebsd_idle_target($path);
    my $serial = $g && $g->{ident};
    zfs_error($text{reuse_device}) if !$serial || $serial =~ /\A\h*(?:-|\(null\)|unknown|0+)?\h*\z/i;
    return ($id,$serial,$bytes,$g->{descr} || '-');
}

sub reuse_plan {
    my ($path,$guid) = @in{qw(reuse reuse_guid)};
    zfs_error($text{reuse_device}) unless ($guid // '') =~ /\A[1-9]\d*\z/;
    local $display_probes;
    local $pool_guid_map;
    my ($identity,$serial,$bytes,$model) = reuse_identity($path);
    my $label = reuse_exported_label($path) or zfs_error($text{reuse_export});
    zfs_error($text{review_changed}) unless $label->{guid} eq $guid;
    my $signature = freebsd_signature($path);
    zfs_error($text{reuse_conflict}) unless defined $signature && ($signature eq 'zfs' || $signature eq '');
    my $active = imported_pools_by_guid();
    zfs_error($text{reuse_active}) unless $active && !exists $active->{$guid};
    if (keys %$active) {
        my $status = backquote_command('zpool status -g 2>&1');
        zfs_error($text{reuse_active}) if $? || !$status;
        my %remaining = map { $_ => 1 } values %$active;
        for my $block (split /(?=^\h*pool:)/m,$status) {
            next unless $block =~ /^\h*pool:\h+(\S+)\h*$/m;
            my $pool = $active->{$1} // $1;
            zfs_error($text{reuse_active}) unless delete $remaining{$pool};
            zfs_error($text{reuse_active}) unless $block =~ /^\h*config:\h*$/m &&
                $block =~ /^\h*\d+\h+\S+/m;
            zfs_error($text{reuse_active}) if $block =~ /^\h*\Q$label->{vdev}\E\h+/m;
        }
        zfs_error($text{reuse_active}) if keys %remaining;
    }
    return {path=>$path,identity=>$identity,serial=>$serial,bytes=>$bytes,model=>$model,
            signature=>$signature,%$label};
}

sub reuse_token {
    my ($plan,$issued) = @_;
    return review_token('reuse',$issued,@$plan{qw(path identity serial bytes model signature raw)});
}

sub reuse_preview {
    zfs_error($text{reuse_denied}) unless can_prepare_reuse();
    my $plan = reuse_plan();
    my $issued = time;
    ui_print_header(undef,$text{reuse_title},'','intro',1,0);
    print reuse_button_style(),result_box('danger',$text{reuse_warning});
    print ui_columns_start([@text{qw(media_path pool_size disk_model disk_serial label_pool label_guid)}],100);
    print ui_columns_row([map { h($_) } ($plan->{path},to_iec($plan->{bytes}),@$plan{qw(model serial name guid)})]);
    print ui_columns_end(),'<p>',h($text{reuse_scope}),'</p>';
    print '<pre>',h('zpool labelclear -f '.shell_quote($plan->{path})),'</pre>';
    print ui_form_start('cmd.cgi','post'),ui_csrf_hidden(),ui_hidden('cmd','reuse'),
        ui_hidden('reuse',$plan->{path}),ui_hidden('reuse_guid',$plan->{guid}),
        ui_hidden('issued',$issued),ui_hidden('review_token',reuse_token($plan,$issued));
    print '<p><label>',h($text{reuse_type}),' <strong>',h($plan->{name}),'</strong> ',
        ui_textbox('typed_pool','',30,undef,undef,'required autocomplete="off"'),'</label></p>';
    print ui_checkbox('confirm','yes',$text{reuse_ack},0);
    print '<div class="zm-reuse-actions">',reuse_search_button(),
        '<button class="zm-action zm-danger" type="submit">',h($text{reuse_apply}),'</button></div>',ui_form_end();
}

sub reuse_apply {
    zfs_error($text{reuse_denied}) unless can_prepare_reuse();
    my $issued = $in{issued} // '';
    zfs_error($text{reuse_confirm}) unless ($in{confirm} // '') eq 'yes' && length($in{typed_pool} // '')
        && !$in{dryrun} && length($in{review_token} // '');
    zfs_error($text{reuse_expired}) unless $issued =~ /\A\d{1,12}\z/ && $issued <= time && time-$issued <= 600;
    my $lock = storage_lock();
    local $display_probes;
    my $plan = reuse_plan();
    zfs_error($text{review_changed}) unless reuse_token($plan,$issued) eq $in{review_token};
    zfs_error($text{reuse_confirm}) unless $in{typed_pool} eq $plan->{name};
    my $path = $plan->{path};
    my $target = join ' ',@$plan{qw(path name guid)};
    # Re-check the actual provider after the potentially slow pool inventory.
    my ($id,$serial) = reuse_identity($path);
    my $label = reuse_exported_label($path);
    zfs_error($text{review_changed}) unless $id eq $plan->{identity} && $serial eq $plan->{serial}
        && $label && $label->{raw} eq $plan->{raw};

    my $out = backquote_command('zpool labelclear -f '.shell_quote($path).' 2>&1');
    if ($? || !defined $out) {
        audit_change('reuse',$target,'failed');
        print result_box('danger',$text{reuse_failed}."\n".($out // ''));
        return;
    }
    audit_change('reuse',$target,'command completed');
    my $after = zdb_label_info($path,1);
    my $sig = freebsd_signature($path);
    my ($current,$sn) = reuse_identity($path);
    if (!$after || !$after->{empty} || !defined $sig || length $sig ||
        $current ne $id || $sn ne $serial) {
        audit_change('reuse_verify',$target,'unverified');
        print result_box('warning',$text{reuse_unverified});
        return;
    }
    audit_change('reuse_verify',$target,'ok');
    print result_box('success',"$path - ".$text{reuse_done});
    print "<p><a href='create.cgi?create=zpool&amp;xnavigation=1'>",h($text{new_pool}),'</a></p>';
}
1;
