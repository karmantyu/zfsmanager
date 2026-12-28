#!/usr/bin/env perl
use strict;
use warnings;
use FindBin ();
use File::Temp ();
use Fcntl qw(:flock);
use JSON::PP ();
use POSIX ();
our ($module_var_directory, %text);

# Cron must resolve the module before it can load any versioned Webmin code.
sub smart_cron_command {
    my ($dir, $perl, $module, $miniserv, $var) = @_;
    $module ||= 'zfsmanager';
    die "Invalid Webmin module name" unless $module =~ /\A[\w.-]+\z/ && $module !~ /^\./;
    my $env = 'WEBMIN_CONFIG='.shell_quote($dir);
    $env .= ' WEBMIN_VAR='.shell_quote($var) if $var;
    my $code = q{open F,"<",$ARGV[1] || "$ENV{WEBMIN_CONFIG}/miniserv.conf" or die $!; }
             . q{while (<F>) { $r[defined $1 ? $1+1 : 0]=$2 if m{^(?:root|extraroot_(\d+))=(/[^\r\n]*)} } }
             . q{for (grep defined,@r) { $s="$_/$ARGV[0]/smart-monitor.pl"; next unless -f $s; exec $^X,$s or die $! } }
             . q{die "Cannot locate SMART monitor in Webmin roots\n"};
    my $command = join(' ', $env, shell_quote($perl), '-e', shell_quote($code), shell_quote($module));
    $command .= ' '.shell_quote($miniserv) if $miniserv && $miniserv ne "$dir/miniserv.conf";
    return $command;
}

sub smart_changes {
    my ($previous, $current) = @_;
    my @messages;
    for my $id (sort keys %$current) {
        my $row = $current->{$id};
        my $old = exists $previous->{$id} ? $previous->{$id}{level} : 'OK';
        next if $old eq $row->{level};
        my $label = $row->{level} eq 'OK' ? 'RECOVERED' : $row->{level};
        push @messages, "$label $id ($row->{disk}) temperature $row->{temp}, SMART $row->{health}";
    }
    return @messages;
}

sub collect_smart_readings {
    my $out = pool_status_output();
    my (%readings, %cache);
    for my $chunk (split /(?=^ *pool:)/m, $out) {
        next unless $chunk =~ /^ *pool:\s+(\S+)/m;
        my $pool = $1;
        my %status = zpool_status($pool, $chunk);
        for my $key (keys %status) {
            next unless $key;
            my $dev = $status{$key}{name};
            next if is_vdev_group($dev) || $dev =~ m{^/(?!dev/)};
            my (undef, $disk) = disk_paths($dev);
            my $data = defined $disk && -e $disk ? disk_smart_output($disk, \%cache) : '';
            my $health = smart_health($data);
            my $temp = smart_temperature($data);
            my $level = smart_level($temp, $health);
            $level = 'UNKNOWN' if $level eq 'OK' && $health eq 'Unknown';
            my ($reason) = $data =~ /^Probe: (\w+)/;
            my ($serial) = $data =~ /^Serial Number:\h*(.+?)\h*$/mi;
            $readings{"$pool/$dev"} = {disk => $disk // '-', temp => $temp, health => $health, level => $level,
                reason => $reason || ($health eq 'Unknown' ? 'unavailable' : ''), serial => $serial // ''};
        }
    }
    die "Cannot parse pool inventory\n" if !%readings && $out !~ /no pools available/i;
    return \%readings;
}

sub read_smart_state {
    my ($dir) = @_;
    return {} unless -f "$dir/smart-state.json";
    open my $fh, '<', "$dir/smart-state.json" or die "Cannot read SMART state: $!";
    local $/;
    my $rows = JSON::PP::decode_json(<$fh>);
    die "Invalid SMART state" unless ref($rows) eq 'HASH';
    for my $row (values %$rows) {
        die "Invalid SMART reading" unless ref($row) eq 'HASH' &&
            !grep { !defined $row->{$_} || ref($row->{$_}) } qw(disk level temp health);
    }
    return $rows;
}

sub smart_summary {
    my ($rows) = @_;
    my %rank = (OK => 0, UNKNOWN => 1, WARNING => 2, CRITICAL => 3, FAILED => 4);
    my %disks;
    for my $id (sort keys %$rows) {
        my $row = $rows->{$id};
        my $path = $row->{disk};
        my $key = $path eq '-' || $path eq '' ? $id : $path;
        my $disk = $disks{$key} ||= {level => 'OK', ids => []};
        push @{$disk->{ids}}, $id;
        my $level = exists $rank{$row->{level}} ? $row->{level} : 'UNKNOWN';
        my ($temp) = $row->{temp} =~ /^(-?\d+)\s*C$/;
        $level = 'UNKNOWN' if $level eq 'OK' && (!defined $temp || $row->{health} ne 'PASSED');
        $disk->{level} = $level if $rank{$level} > $rank{$disk->{level}};
        $disk->{temp} = $temp if defined $temp && (!defined $disk->{temp} || $temp > $disk->{temp});
    }
    my ($sum, $measured, $healthy) = (0, 0, 0);
    my ($max, @hottest, @alerts);
    for my $path (sort keys %disks) {
        my $disk = $disks{$path};
        my $temp = $disk->{temp};
        if ($disk->{level} eq 'OK') { $healthy++ }
        else { push @alerts, $path }
        next unless defined $temp;
        $sum += $temp;
        $measured++;
        if (!defined $max || $temp > $max) { $max = $temp; @hottest = () }
        push @hottest, $path if $temp == $max;
    }
    return { total => scalar keys %disks, healthy => $healthy, measured => $measured,
             average => $measured ? sprintf('%.1f', $sum / $measured) : undef,
             max => $max, hottest => \@hottest, alerts => \@alerts, disks => \%disks };
}

# Parse only the numeric minute/hour schedules used by the monitoring job.
sub smart_cron_field {
    my ($field, $limit) = @_;
    my %values;
    for my $item (split /,/, $field, -1) {
        return unless $item =~ m{\A(\*|\d{1,2})(?:-(\d{1,2}))?(?:/(\d{1,2}))?\z};
        my ($start, $end, $step) = ($1, $2, $3 // 1);
        if ($start eq '*') { ($start, $end) = (0, $limit) }
        $end //= $start;
        return if !$step || $end > $limit || $start > $end;
        for (my $i = int($start); $i <= $end; $i += $step) { $values{$i} = 1 }
    }
    return \%values;
}

sub next_smart_check {
    my ($tab, $now) = @_;
    my @jobs;
    for my $line (split /\n/, $tab) {
        next if $line =~ /^\s*#/ || $line !~ m{/smart-monitor\.pl\b};
        next unless $line =~ /^\s*(\S+)\s+(\S+)\s+\*\s+\*\s+\*\s+/;
        my ($minute, $hour) = ($1, $2);
        my $minutes = smart_cron_field($minute, 59);
        my $hours = smart_cron_field($hour, 23);
        push @jobs, [$minutes, $hours] if $minutes && $hours;
    }
    return unless @jobs;
    for my $offset (1 .. 25*60) {
        my $when = (int($now / 60) + $offset) * 60;
        my ($minute, $hour) = (localtime $when)[1,2];
        for my $job (@jobs) {
            return $when if $job->[0]{$minute} && $job->[1]{$hour};
        }
    }
    return;
}

sub ui_smart_summary {
    my ($rows, $updated, $now, $schedule) = @_;
    my $next = next_smart_check($schedule // '', $now);
    my $due = $next && $updated ? next_smart_check($schedule, $updated) : undef;
    my $summary = smart_summary($rows);
    my ($total, $healthy, $measured) = @$summary{qw(total healthy measured)};
    # Anchor the deadline to the first run after the reading, even if later runs were missed.
    my $stale = !$updated || $updated > $now + 60 ||
                (defined $due ? $now >= $due + 5 * 60 : $now - $updated > 15 * 60);
    my $status = !$total ? ($text{smart_empty} || 'No disks reported') : $stale ? ($text{smart_old} || 'SMART readings stale') :
                 !$next ? ($text{smart_recent} || 'Recent SMART readings') : ($text{smart_active} || 'SMART monitoring active');
    my $level = $stale || !$total || !$next ? 'warning' : 'success';
    my $html = "<section aria-label='SMART monitoring' style='margin:12px 0;padding:12px;border:1px solid #8885;border-radius:6px'>";
    $html .= status_badge($status,$level);
    $html .= "<div style='display:grid;grid-template-columns:repeat(auto-fit,minmax(170px,1fr));gap:12px;margin:12px 0'>";
    my $format = sub { h(POSIX::strftime($_[0], localtime($_[1]))) };
    my $last = $updated ? $format->('%Y-%m-%d %H:%M:%S', $updated) : ($text{smart_missing} || 'Unavailable');
    my $same_day = $next && $format->('%Y%m%d', $next) eq $format->('%Y%m%d', $now);
    my $scheduled = $next ? $format->($same_day ? '%H:%M' : '%Y-%m-%d %H:%M', $next) : ($text{smart_unverified} || 'Unverified');
    my $avg = $measured ? "$summary->{average} &deg;C" : ($text{smart_missing} || 'Unavailable');
    $avg .= " <small>($measured of $total)</small>" if $measured && $measured < $total;
    my $peak = $measured ? "$summary->{max} &deg;C &mdash; ".h(join(', ', @{$summary->{hottest}})) : ($text{smart_missing} || 'Unavailable');
    for my $item ([($text{smart_healthy} || 'Healthy disks'), "$healthy / $total"], [($text{smart_avg} || 'Average temperature'), $avg],
                  [($text{smart_peak} || 'Highest temperature'), $peak], [($text{smart_last} || 'Last SMART check'), $last], [($text{smart_next} || 'Next scheduled check'), $scheduled]) {
        $html .= "<div style='overflow-wrap:anywhere'><small>$item->[0]</small><br><strong>$item->[1]</strong></div>";
    }
    $html .= '</div>';
    $html .= '<p>'.h($text{smart_late} || 'These are historical readings. Check the monitoring job and server clock.').'</p>' if $stale;
    $html .= '<p>'.h($text{smart_cron} || 'Could not verify the root cron schedule. Check Scheduled Cron Jobs.').'</p>' unless $next;
    for my $path (@{$summary->{alerts}}) {
        my $disk = $summary->{disks}{$path};
        my $temp = defined $disk->{temp} ? "$disk->{temp} &deg;C" : 'Temperature unavailable';
        my $ids = join(', ', @{$disk->{ids}});
        my $health = join(', ', map {
            my $r = $rows->{$_};
            $r->{health}.($r->{reason} ? ' ('.($text{'probe_'.$r->{reason}} || $r->{reason}).')' : '')
        } @{$disk->{ids}});
        $html .= '<div>'.status_badge($disk->{level}).' &nbsp; '.h($path).' &mdash; '.$temp.
                 ' &middot; SMART '.h($health).' &middot; '.h($ids).'</div>';
    }
    return $html.history_panel($rows,$summary).'</section>';
}

# Keep a bounded history in the same atomically replaced file as the sample.
sub update_history {
    my ($previous,$current,$now) = @_;
    for my $key (keys %$current) {
        my $row = $current->{$key};
        my $old = $previous->{$key};
        my @samples;
        if ($old && $old->{disk} eq $row->{disk} && ($old->{serial} // '') eq ($row->{serial} // '') &&
                ref($old->{history}) eq 'ARRAY') {
            @samples = grep { ref($_) eq 'ARRAY' && @$_ == 2 && $_->[0] =~ /^\d+$/ &&
                $_->[0] < $now && $_->[1] =~ /^-?\d+$/ } @{$old->{history}};
        }
        push @samples, [$now,0+$1] if $row->{temp} =~ /^(-?\d+)\s*C$/;
        splice @samples, 0, @samples-24 if @samples > 24;
        $row->{history} = \@samples;
    }
}

sub history_panel {
    my ($rows,$summary) = @_;
    my $html = '<details><summary>'.h($text{smart_history} || 'Temperature history').'</summary>';
    for my $disk (sort keys %{$summary->{disks}}) {
        my $row = $rows->{$summary->{disks}{$disk}{ids}[0]};
        my @samples = ref($row->{history}) eq 'ARRAY' ? @{$row->{history}} : ();
        my @points;
        for my $s (@samples) {
            next unless ref($s) eq 'ARRAY' && $s->[0] =~ /^\d{1,10}$/ && $s->[1] =~ /^-?\d+$/;
            push @points, '<span style="display:inline-block;margin:.3em">'.h(POSIX::strftime('%m-%d %H:%M', localtime $s->[0])).
                ' <b>'.h($s->[1]).' &deg;C</b></span>';
        }
        $html .= '<details><summary>'.h($disk).' &middot; '.h($row->{temp}).'</summary>';
        $html .= disk_links($disk) if defined &disk_links;
        $html .= '<p>'.join(' ',@points).'</p></details>';
    }
    return $html.'</details>';
}

sub run_smart_monitor {
    my ($dir,$manual) = @_;
    die "Missing Webmin module state directory\n" unless $dir && -d $dir;
    open my $lock, '>>', "$dir/smart-state.lock" or die "Cannot lock SMART state: $!";
    flock($lock, LOCK_EX | LOCK_NB) or die "Another SMART check is running\n";
    my $previous = read_smart_state($dir);
    my $current = collect_smart_readings();
    update_history($previous,$current,time);
    my @messages = smart_changes($previous, $current);
    my $tmp = File::Temp->new(DIR => $dir, TEMPLATE => '.smart-XXXXXXXX');
    print {$tmp} JSON::PP::encode_json($current) or die "Cannot save SMART state: $!";
    close $tmp or die "Cannot close SMART state: $!";
    rename($tmp->filename, "$dir/smart-state.json") or die "Cannot update SMART state: $!";
    for my $message (@messages) {
        print "ZFS Manager: $message\n" unless $manual;  # cron sends output to MAILTO
        system('logger', '-t', 'zfsmanager', $message);
    }
}

unless (caller) {
    die "Run from cron or the command line only\n" if exists $ENV{REQUEST_METHOD};
    # Webmin's create_wrapper also drops this CGI marker before init_config.
    # Older scheduled commands export it to locate the module.
    delete $ENV{MINISERV_CONFIG};
    chdir $FindBin::Bin or die "Cannot locate ZFS Manager: $!";
    $ENV{WEBMIN_CONFIG} ||= -d '/usr/local/etc/webmin' ? '/usr/local/etc/webmin' : '/etc/webmin';
    $ENV{PATH} = '/sbin:/usr/sbin:/bin:/usr/bin:/usr/local/sbin:/usr/local/bin';
    $ENV{LC_ALL} = 'C';
    require './zfsmanager-lib.pl';
    run_smart_monitor($module_var_directory);
}
1;
