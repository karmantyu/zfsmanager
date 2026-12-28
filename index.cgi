#!/usr/bin/env perl

require './zfsmanager-lib.pl';
local $display_probes = {};
local $ENV{LC_ALL} = 'C';
&ReadParse();
if ($in{refresh_smart}) {
    require_post_csrf('SMART');
    require_acl_permission('upool_properties');
    require_acl_permission('usmart_refresh');
    zfs_error('Monitoring changes disabled') unless $config{pool_properties} eq '1';
    require './smart-monitor.pl';
    my $ok = eval { run_smart_monitor($module_var_directory, 1); 1 };
    my $err = $@;
    audit_change('smart_refresh','SMART',$ok ? 'ok' : 'failed');
    zfs_error($err) unless $ok;
    redirect('index.cgi?xnavigation=1');
    exit;
}
my $can_pool_props = has_acl_permission('upool_properties');
my $can_zfs_props = has_acl_permission('uzfs_properties');
my $can_snap_destroy = has_acl_permission('usnap_destroy');
ui_print_header(undef, $text{'index_title'}, "", "intro", 1, 1, 0, "<a href='about.cgi'>About ZFS Manager</a><br />".&help_search_link("zfs, zpool", "man", "doc", "google"), undef, undef, $text{'index_version'} );

require './overview.pl';
# Old mode=zfs bookmarks open the combined Pools view.
my $mode = ($in{mode} // '') eq 'snapshot' && $config{show_snap} eq '1' ? 'snapshot' : 'pools';
overview_navigation($mode);

if ($mode eq 'snapshot') {
    if (length($in{pool} // '')) {
        zfs_error($text{error_invalid_pool} || 'Invalid pool') unless $in{pool} =~ /\A[A-Za-z][A-Za-z0-9._-]*\z/;
        print "<a href='index.cgi?mode=snapshot&amp;xnavigation=1'>",h($text{all_snap_pools}),'</a>';
        print '<h3>',h($in{pool}),'</h3>';
        my @props = grep { length } split /,/, $config{list_snap};
        push @props,'creation' unless grep { $_ eq 'creation' } @props;
        my $properties = join(',',@props);
        my $scope = '-r '.$in{pool};
        my %snaps = list_snapshots($scope,$properties);
        if (%snaps && can_create_snapshot()) {
            print "<p><a href='create.cgi?create=snapshot&amp;pool=".u($in{pool})."&amp;xnavigation=1'>",
                h($text{snapshot_new}),'</a></p>';
        }
        ui_list_snapshots($scope, $can_snap_destroy && $config{snap_destroy} eq '1', $properties, \%snaps);
        snapshot_dataset_picker($in{pool}) if !%snaps && can_create_snapshot();
    } else {
        snapshot_overview();
    }
} else {
    pool_overview();
    my @actions;
    if ($config{pool_properties} eq '1' && $can_pool_props) {
        push @actions, "<a href='create.cgi?create=zpool&amp;xnavigation=1'>$text{new_pool}</a>",
                       "<a href='create.cgi?import=1&amp;xnavigation=1'>$text{import_pool}</a>";
    }
    push @actions, "<a href='create.cgi?create=zfs&amp;xnavigation=1'>$text{new_fs}</a>"
        if $config{zfs_properties} eq '1' && $can_zfs_props;
    print join(' | ',@actions);
    print "<h3>$text{alerts}</h3>", get_alerts();
    require './smart-monitor.pl';
    if ($can_pool_props && $config{pool_properties} eq '1' && has_acl_permission('usmart_refresh')) {
        print ui_post_action_link($text{smart_refresh},'index.cgi',{refresh_smart=>1});
    }
    if (-f "$module_var_directory/smart-state.json") {
        my $readings = eval { read_smart_state($module_var_directory) };
        if (!$readings) {
            print result_box('danger',$text{smart_missing});
        } else {
            my $updated = (stat("$module_var_directory/smart-state.json"))[9];
            my $now = time;
            my $schedule = `crontab -u root -l 2>/dev/null`;
            print ui_smart_summary($readings, $updated, $now, $? == 0 ? $schedule : '');
        }
    } else {
        print result_box('info',$text{smart_wait});
    }
    my $cron = smart_cron_command($config_directory, $^X, $module_name, $ENV{'MINISERV_CONFIG'}, $var_directory);
    print '<details'.(-f "$module_var_directory/smart-state.json" ? '' : ' open').'><summary>'.h($text{smart_schedule}).'</summary>';
    print '<p>'.h($text{smart_hint}).'</p>';
    print '<pre style="white-space:pre-wrap;overflow-wrap:anywhere;user-select:all">'.h($cron).'</pre></details>';

}

ui_print_footer("index.cgi?xnavigation=1", $text{'index'});
