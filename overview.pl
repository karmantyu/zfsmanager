# Only the selected tab runs its queries. Keep aggregate data per pool.
use strict;
use warnings;
our (%text,%in,%config);

sub overview_styles {
    print <<'HTML';
<style>
.zm-tabs {display:flex;flex-wrap:wrap;gap:.2em;border-bottom:1px solid #8886;margin-bottom:.8em}
.zm-tabs a {display:inline-block;padding:.65em 1em;text-decoration:none}
.zm-tabs a[aria-current] {color:inherit;font-weight:600;box-shadow:inset 0 -3px #3181d8}
.zm-overview {overflow-x:auto}
.zm-sources .zm-name {overflow-wrap:anywhere}
.zm-sources tr[hidden] {display:none!important}
.zm-sources input[type=search] {margin:.3em .6em .6em;width:22em;max-width:90%}
.zm-overview .zm-cell {display:block;padding:4px 6px;line-height:1.4;text-align:left;font-variant-numeric:tabular-nums}
.zm-overview a.zm-cell {color:inherit;text-decoration:none}
.zm-overview .zm-cell.zm-number {text-align:right;white-space:nowrap}
.zm-overview .zm-cell.zm-count {text-align:center;white-space:nowrap}
.zm-overview .zm-cell.zm-devices {white-space:normal;overflow-wrap:anywhere;max-width:40em}
.zm-overview .zm-cell small {font-size:90%}
.zm-overview a.zm-pool .zm-name {color:#065bc5;font-weight:600;text-decoration:underline;text-underline-offset:.18em}
[data-bs-theme="dark"] .zm-overview .zm-pool .zm-name,body.dark .zm-overview .zm-pool .zm-name,html.dark .zm-overview .zm-pool .zm-name {color:#82bdff}
.zm-overview tr:hover td,.zm-overview tr:focus-within td {background-color:#4285db18}
</style>
HTML
}

sub overview_navigation {
    my ($mode) = @_;
    my @tabs = (['pools','tab_pools']);
    push @tabs,['snapshot','tab_snap'] if $config{show_snap} eq '1';
    overview_styles();
    print '<nav class="zm-tabs">';
    for my $tab (@tabs) {
        my ($id,$label) = @$tab;
        my $selected = $mode eq $id ? ' aria-current="page"' : '';
        print "<a href='index.cgi?mode=$id&amp;xnavigation=1'$selected>",h($text{$label}),'</a>';
    }
    print '</nav>';
}

# Reuse the same alignment and padding for each heading and its cells.
sub overview_start {
    my (@columns) = @_;
    my @headers = map { "<span class='zm-cell $_->[0]'>".h($_->[1]).'</span>' } @columns;
    print '<div class="zm-overview">',ui_columns_start(\@headers,100);
    return [map { $_->[0] } @columns];
}

sub overview_row {
    my ($classes,$href,$pool,$health,@cells) = @_;
    my $url = h($href);
    my $name = '<span class="zm-name">'.h($pool).'</span>';
    $name .= '<br><small>'.status_badge($health).'</small>' if defined $health;
    my @row = ("<a class='zm-cell zm-pool' href='$url'>$name</a>");
    for my $i (0..$#cells) {
        my $class = $classes->[$i+1];
        push @row,"<a class='zm-cell $class' href='$url' tabindex='-1'>$cells[$i]</a>";
    }
    print ui_columns_row(\@row);
}

sub overview_stream {
    open my $fh,'-|','zfs','list','-H','-p',@_ or return;
    return $fh;
}

sub overview_counts {
    my ($snapshots) = @_;
    my $fh = $snapshots ? overview_stream('-t','snapshot','-o','name,creation')
                        : overview_stream('-t','filesystem,volume','-o','name,type,used,avail');
    return unless $fh;
    my %pools;
    while (my $line=<$fh>) {
        chomp $line;
        next if $line eq '';
        my ($name,$type,$used,$avail) = split /\t/,$line;
        my ($pool) = split m{[/@]},$name,2;
        return unless is_valid_pool_name($pool) && defined $type;
        if ($snapshots) {
            return unless $name =~ /\@/ && $type =~ /^\d+$/;
            my $p = $pools{$pool} ||= {count=>0};
            $p->{count}++;
            $p->{latest} = $type if !defined $p->{latest} || $type > $p->{latest};
        } else {
            return unless defined $avail && ($type eq 'filesystem' || $type eq 'volume');
            my $p = $pools{$pool} ||= {filesystem=>0,volume=>0};
            if ($name eq $pool) {
                # Root usage includes descendants. Summing children counts data twice.
                @$p{qw(used avail)} = ($used,$avail);
            } else {
                $p->{$type}++;
            }
        }
    }
    # A failed command may still have emitted a partial inventory.
    close $fh or return;
    return \%pools;
}

sub overview_devices {
    my ($nodes) = @_;
    my (@groups,%members);
    for my $i (sort {$a <=> $b} keys %$nodes) {
        next unless $i;
        my $node = $nodes->{$i};
        next if is_vdev_group($node->{name});
        my $parent = $node->{parent};
        while ($parent ne 'pool' && $nodes->{$parent}{parent} ne 'pool') {
            $parent = $nodes->{$parent}{parent};
        }
        my $key = $parent eq 'pool' ? 'BASIC' : $nodes->{$parent}{name};
        push @groups,$key unless exists $members{$key};
        my $name = $node->{name};
        my $disk = $name =~ /^\d+$/ ? undef : (disk_paths($name))[1];
        $disk ||= $name;
        $disk =~ s{^/dev/}{};
        push @{$members{$key}},h($disk);
    }
    my @lines;
    for my $group (@groups) {
        my $label = uc $group;
        $label =~ s/^(RAIDZ\d*|MIRROR|DRAID\d*)-\d+$/$1/;
        $label =~ s/^RAIDZ/RAID-Z/;
        push @lines, '<strong>'.h($label).'</strong><br><small>'.join(' &middot; ',@{$members{$group}}).'</small>';
    }
    return join('<br>',@lines) || '-';
}

sub pool_overview {
    my %pools = list_zpools();
    unless (keys %pools) { print result_box('info',$text{empty_pools}); return }

    # One stream for both the counts and root space, one status for all layouts.
    my $datasets = overview_counts(0);
    print result_box('danger',$text{inventory_error}) unless $datasets;
    my %status;
    for my $chunk (split /(?=^ *pool:)/m,pool_status_output()) {
        next unless $chunk =~ /^ *pool:\h+(\S+)/m;
        my $pool = $1;
        $status{$pool} = { zpool_status($pool,$chunk) };
    }
    my @extra = pool_extra_properties();
    my $columns = overview_start(['zm-pool',$text{pool_name}],['zm-count',$text{sys_vol}],
        ['zm-devices',$text{placement}],map { ['zm-number',$_] } @text{qw(pool_size pool_alloc pool_free)},@extra);
    for my $name (sort keys %pools) {
        my $pool = $pools{$name};
        my $root = $datasets && $datasets->{$name};
        my $nodes = $status{$name} || {};
        my $health = $nodes->{0}{state} || $pool->{health} || 'UNKNOWN';
        my $counts = '-';
        if ($root && defined $root->{used}) {
            $counts = '<span title="'.h($text{fs_count}).'">'.$root->{filesystem}.'</span><br>'.
                      '<small title="'.h($text{vol_count}).'">'.$root->{volume}.'</small>';
        }
        overview_row($columns,'status.cgi?pool='.u($name).'&xnavigation=1',$name,$health,
            $counts,overview_devices($nodes),pool_space_cells($pool,$root,1),
            map { h($pool->{$_} // '-') } @extra);
    }
    print ui_columns_end(),'</div><p><small>',h($text{fs_hint}),'</small></p>';
}

sub dataset_pool_picker {
    my $pools = overview_counts(0);
    if (!$pools) { print result_box('danger',$text{inventory_error}); return }
    # Never construct a parent from a child alone (e.g. restricted listings).
    my @roots = sort grep { defined $pools->{$_}{used} } keys %$pools;
    unless (@roots) { print result_box('info',$text{empty_pools}); return }

    overview_styles();
    print '<p>',h($text{choose_parent_pool}),'</p>';
    my $columns = overview_start(['zm-pool',$text{pool_name}],['zm-count',$text{fs_count}],
        ['zm-count',$text{vol_count}],['zm-number',$text{fs_used}],['zm-number',$text{fs_avail}]);
    for my $pool (@roots) {
        my $root = $pools->{$pool};
        overview_row($columns,'create.cgi?create=zfs&parent='.u($pool).'&xnavigation=1',$pool,undef,
            $root->{filesystem},$root->{volume},
            map { defined && /^\d+$/ ? to_iec($_) : '-' } @$root{qw(used avail)});
    }
    print ui_columns_end(),'</div><p><small>',h($text{choose_parent_hint}),'</small></p>';
}

sub snapshot_overview {
    my ($pick_dataset) = @_;
    # A snapshot listing alone omits pools that have no snapshots.
    my %pools = list_zpools();
    unless (keys %pools) { print result_box('info',$text{empty_pools}); return }
    my $counts = overview_counts(1);
    print result_box('danger',$text{inventory_error}) unless $counts;
    my $columns = overview_start(['zm-pool',$text{pool_name}],['zm-count',$text{snap_count}],
        ['zm-number',$text{snap_latest}]);
    for my $pool (sort keys %pools) {
        my $p = $counts && $counts->{$pool};
        my $count = $counts ? ($p ? $p->{count} : 0) : '-';
        my $latest = $p ? POSIX::strftime('%Y-%m-%d %H:%M:%S',localtime $p->{latest}) : '&mdash;';
        my $page = $pick_dataset ? 'create.cgi?create=snapshot' : 'index.cgi?mode=snapshot';
        overview_row($columns,$page.'&pool='.u($pool).'&xnavigation=1',$pool,undef,$count,$latest);
    }
    print ui_columns_end(),'</div>';
}

sub snapshot_dataset_picker {
    my ($pool) = @_;
    my %rows = list_zfs("-r $pool",'type,used,avail');
    unless (exists $rows{$pool} && ($rows{$pool}{type} // '') eq 'filesystem') {
        print result_box('danger',$text{inventory_error});
        return;
    }
    print '<section class="zm-sources">';
    print '<h4>',h($text{snapshot_new}),'</h4>' unless $in{create};
    print '<label>',h($text{snap_filter}),' <input type="search" autocomplete="off" ',
        'oninput="zmFilterSources(this)"></label><span role="status"></span>';
    print <<'HTML';
<script>
function zmFilterSources(input) {
    var section = input.closest('.zm-sources');
    var names = section.querySelectorAll('a.zm-pool');
    var term = input.value.trim().toLowerCase();
    var shown = 0;
    names.forEach(function(name) {
        var match = name.textContent.toLowerCase().includes(term);
        name.closest('tr').hidden = !match;
        if (match) shown++;
    });
    section.querySelector('[role=status]').textContent = term ? shown + ' / ' + names.length : '';
}
</script>
HTML
    my $columns = overview_start(['zm-pool',$text{dataset_name}],['zm-type',$text{snap_type}],
        ['zm-number',$text{fs_used}],['zm-number',$text{fs_avail}]);
    for my $name (sort keys %rows) {
        my $row = $rows{$name};
        next unless snapshot_source_valid($name,$pool) && ($row->{type} // '') =~ /\A(?:filesystem|volume)\z/;
        my $href = 'create.cgi?create=snapshot&pool='.u($pool).'&zfs='.u($name).'&xnavigation=1';
        overview_row($columns,$href,$name,undef,h($text{'snap_'.$row->{type}}),
            h($row->{used}),h($row->{avail}));
    }
    print ui_columns_end(),'</div></section>';
}

1;
