# Adapted from the FreeBSD checks in bsdfdisk/bsdfdisk-lib.pl.
use strict;
use warnings;
our (%in,%config,%text);
sub live_member_guid {
    my ($info) = @_;
    my $pool = $info->{name};
    my @paths = split /,/, $info->{members};
    my @selected = grep { $paths[$_] eq $info->{path} } 0..$#paths;
    return unless @selected == 1;
    local $ENV{LC_ALL} = 'C';
    my $guid;
    for my $mode ('-g','-P') {
        my $status = backquote_command("zpool status $mode ".shell_quote($pool).' 2>/dev/null');
        return if $? || !$status || $status =~ /in progress|resilvering|suspended/i;
        return unless $status =~ /^\h*pool:\h+\Q$pool\E\h*$/m
            && $status =~ /^\h*state:\h+ONLINE\h*$/m;
        my ($table) = $status =~ /^\h*config:\s+NAME\h+STATE\h+READ\h+WRITE\h+CKSUM\s+
            (?:\Q$pool\E|\Q$info->{id}\E)\h+ONLINE\h+0\h+0\h+0\s+
            (.*?)^\h*errors:\h+No\h+known\h+data\h+errors\s*\z/msx;
        return unless $table;
        my @rows;
        for (grep { /\S/ } split /\n/,$table) {
            /^\h*(\S+)\h+ONLINE\h+0\h+0\h+0\h*$/ or return;
            push @rows,$1;
        }
        if ($info->{group}) {
            my $group = shift @rows;
            return unless $group eq $info->{group} || ($mode eq '-g' && $group =~ /^\d+$/);
        }
        return unless @rows == @paths;
        if ($mode eq '-g') {
            my %seen;
            return if grep { !/^[1-9]\d*$/ || $seen{$_}++ } @rows;
            $guid = $rows[$selected[0]];
        }
        else { return unless join(',',@rows) eq $info->{members} }
    }
    return $guid;
}
# A label is usable only if GEOM reports its exact underlying provider.
sub geom_partition_aliases {
    my ($conflicts) = @_;
    return unless has_command('glabel');
    my $out = backquote_command('glabel status -s 2>/dev/null');
    return if $?;
    my %aliases;
    for (split /\n/, $out // '') {
        next unless m{^\s*(?:/dev/)?((?:gpt(?:id)?|label)/[a-zA-Z0-9._+-]+)\s+\S+\s+(?:/dev/)?([a-z]+[0-9]+(?:p[0-9]+|s[0-9]+[a-h]?))\s*$};
        my ($path,$dev) = ("/dev/$1","/dev/$2");
        if ($conflicts && exists $aliases{$path}) {
            $conflicts->{$path}{$_} = 1 for grep { length } ($aliases{$path},$dev);
        }
        $aliases{$path} = exists $aliases{$path} ? '' : $dev;
    }
    return \%aliases;
}

# Verify one healthy data vdev. Multi-device pools report expansion per
# leaf, so a pool-wide size must never be treated as one partition's size.
sub zfs_growth_info {
    my ($dev, $capacity, $uuid) = @_;
    my %conflicts;
    my $aliases = geom_partition_aliases(\%conflicts) or return;
    return undef if grep { $_->{$dev} } values %conflicts;
    my %paths = ($dev=>1);
    for my $path (keys %$aliases) {
        next unless $aliases->{$path} eq $dev;
        # A GEOM label provider can reserve space at the end of the partition.
        next if $path =~ m{^/dev/label/};
        next if $path =~ m{/gptid/} && lc($path) ne '/dev/gptid/' . lc($uuid // '');
        $paths{$path} = 1;
    }
    my $out = backquote_command('zpool status -P 2>/dev/null');
    return undef if $? || !$out;
    my @matches;
    foreach my $section (split /(?=^[ \t]*pool:)/m, $out) {
        my ($pool) = $section =~ /^[ \t]*pool:\s+([A-Za-z][A-Za-z0-9_.:-]*)\s*$/m;
        next unless $pool && $section =~ /^\s*state:\s+ONLINE\s*$/m;
        next if $section =~ /in progress|resilvering|suspended/i;
        my ($table) = $section =~ /^\s*config:\s*(.*?)^\s*errors:\s*No known data errors\s*$/ms;
        next unless $table;
        my @rows = grep { /\S/ } split /\n/, $table;
        next unless @rows >= 3 && shift(@rows) =~ /^\s*NAME\s+STATE\s+READ\s+WRITE\s+CKSUM\s*$/
          && shift(@rows) =~ /^\s*\Q$pool\E\s+ONLINE\s+0\s+0\s+0\s*$/;
        my $group = '';
        if (@rows > 1) {
            my ($g,$parity) = shift(@rows) =~ /^\s*(mirror-\d+|raidz([123])-\d+)\s+ONLINE\s+0\s+0\s+0\s*$/;
            next unless $g && @rows > ($parity || 1);
            $group = $g;
        }
        my @leaves = map { m{^\s*(/dev/(?:gpt(?:id)?/)?[a-zA-Z0-9._+-]+)\s+ONLINE\s+0\s+0\s+0\s*$} } @rows;
        next unless @rows == @leaves;
        my %seen;
        next if grep { $seen{$_}++ } @leaves;
        my @selected = grep { $paths{$_} } @leaves;
        next unless @selected == 1;
        push @matches, [$pool, $selected[0], $group, join(',',@leaves)];
    }
    return undef unless @matches == 1;
    my ($name,$path,$group,$members) = @{ $matches[0] };
    my $props = backquote_command(
        'zpool list -Hp -o name,guid,health,readonly,size,expandsize,checkpoint '
        . shell_quote($name) . ' 2>/dev/null');
    return undef if $? || !$props;
    my ($guid,$readonly,$size,$extra,$checkpoint) = $props =~
      /\A\h*\Q$name\E\h+(\d+)\h+ONLINE\h+(on|off)\h+(\d+)\h+(\d+|-)\h+(\d+|-)\s*\z/;
    return undef unless $guid && $size;
    return undef if $readonly eq 'on';
    return undef unless $checkpoint eq '-' || $checkpoint eq '0';
    if ($group) {
        my $list = backquote_command('zpool list -HpvP -o name,expandsize,health '
                                     . shell_quote($name) . ' 2>/dev/null');
        return undef if $? || !$list;
        my @values = $list =~ /^[ \t]*\Q$path\E\t(\d+|-)\tONLINE[ \t]*$/mg;
        return undef unless @values == 1;
        $extra = $values[0];
    }
    $extra = 0 if $extra eq '-';
    return undef if $extra > $capacity
      || (!$group && $size + $extra > $capacity);
    return { name => $name, id => $guid, size => $size, extra => $extra,
             path => $path, group => $group, members => $members };
}


# Expansion affects ZFS only. Partition changes belong to bsdfdisk.
sub growth_plan {
    my ($pool,$dev) = @_;
    return unless $^O eq 'freebsd' && $dev =~ m{\A/dev/([a-z]+\d+)p([1-9]\d*)\z};
    my ($base,$idx) = ($1,$2);
    my $ds = get_disk_structure($base);
    my $p = verified_zfs_partition($ds,$base,$idx) or return;
    return unless ($p->{mode} // '') =~ /^r[1-9]\d*w[1-9]\d*e\d+$/;
    my $info = zfs_growth_info($dev,$p->{mediasize},$p->{rawuuid}) or return;
    return unless $info->{name} eq $pool;
    my $guid = live_member_guid($info) or return;
    $info->{member} = $guid;
    $info->{uuid} = $p->{rawuuid};
    $info->{bytes} = $p->{mediasize};
    $info->{offset} = $p->{offset};
    return $info;
}

sub growth_view {
    my ($pool,$vdev) = @_;
    my ($dev) = disk_paths($vdev);
    return unless $dev && $dev =~ m{p\d+$};
    my $plan = growth_plan($pool,$dev);
    if (!$plan) { print result_box('warning',$text{growth_unknown}); return }
    print '<p>'.h($text{growth_extra}.' '.to_iec($plan->{extra})).'</p>';
    return unless $plan->{extra} && $config{pool_properties} eq '1' &&
        has_acl_permission('upool_properties') && has_acl_permission('uexpand');
    print ui_post_action_link($text{growth_preview},'cmd.cgi',
        {cmd=>'expand', pool=>$pool, vdev=>$dev, expected_member=>$plan->{member}});
}

sub review_growth {
    my ($pool,$dev) = @in{qw(pool vdev)};
    my $lock = storage_lock() if $in{review_token};
    my $info = growth_plan($pool,$dev);
    zfs_error($text{growth_unknown}) unless $info && $info->{extra} &&
        ($in{expected_member} // '') eq $info->{member};
    my $cmd = 'zpool online -e '.shell_quote($pool).' '.shell_quote($info->{path});
    my @keys = qw(name id size extra path group members member uuid bytes offset);
    my $token = review_token($cmd,$dev,@$info{@keys});
    if (review_approved($token,1,$dev)) {
        my $fresh = growth_plan($pool,$dev);
        zfs_error($text{review_changed}) unless $fresh && review_token($cmd,$dev,@$fresh{@keys}) eq $token;
        return unless ui_cmd($dev,$cmd);
        my $after = growth_plan($pool,$dev);
        my $ok = $after && !$after->{extra} && $after->{id} eq $info->{id}
            && $after->{member} eq $info->{member} && $after->{uuid} eq $info->{uuid};
        audit_change('expand_verify',$dev,$ok ? 'ok' : 'unverified');
        my $grew = $ok && $after->{size} > $info->{size};
        print result_box(!$ok ? 'danger' : $grew ? 'success' : 'info',
            !$ok ? $text{verify_failed} : $grew ? $text{growth_done} : $text{growth_pending});
        return;
    }
    print '<p>'.h($text{growth_extra}.' '.to_iec($info->{extra})).'</p><pre>'.h($cmd).'</pre>';
    print ui_form_start('cmd.cgi','post'),ui_csrf_hidden();
    print ui_hidden($_,$in{$_}) for qw(cmd pool vdev expected_member);
    print ui_hidden('review_token',$token);
    print '<p>'.h($text{growth_type}." $dev").' ',ui_textbox('typed_pool','',32),'</p>';
    print ui_checkbox('confirm','yes',$text{growth_ack}),ui_submit($text{review_apply}),ui_form_end();
}
1;
