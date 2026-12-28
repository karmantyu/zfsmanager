#!/usr/bin/env perl

require './zfsmanager-lib.pl';
local $display_probes = {};
local $ENV{LC_ALL} = 'C';
ReadParse();
local @footer;

if ($in{'pool'} && !is_valid_pool_name($in{'pool'})) { zfs_error($text{'error_invalid_pool'} || "Invalid pool name"); }
if ($in{'parent'} && !is_valid_zfs_name($in{'parent'}) && !is_valid_pool_name($in{'parent'})) { zfs_error("Invalid parent name"); }
if ($in{'zfs'} && !is_valid_zfs_name($in{'zfs'})) { zfs_error($text{'error_invalid_zfs'} || "Invalid filesystem name"); }
if ($in{'rename'} && !is_valid_zfs_name($in{'rename'})) { zfs_error("Invalid rename target"); }
if ($in{'destroy_zfs'} && !is_valid_zfs_name($in{'destroy_zfs'})) { zfs_error("Invalid filesystem name"); }
if ($in{'destroy_pool'} && !is_valid_pool_name($in{'destroy_pool'})) { zfs_error("Invalid pool name"); }
if ($in{'clone'} && !is_valid_zfs_name($in{'clone'})) { zfs_error("Invalid snapshot name"); }
if ($in{'dir'} && $in{'dir'} =~ /[\r\n\0]/) { zfs_error("Invalid directory path"); }

my %createopts = create_opts();
my %proplist = properties_list();
my %fs_descriptions = (
	'recordsize' => {
		'128K' => '128K (General/Default)',
		'1M' => '1M (Media/Large files)',
		'4M' => '4M',
		'16K' => '16K (Database)',
		'4K' => '4K (VM)'
	},
	'compression' => {
		'lz4' => 'lz4 (Recommended)',
		'off' => 'off (None)',
		'gzip' => 'gzip (High compression)'
	},
	'atime' => {
		'off' => 'off (Performance)',
		'on' => 'on (Record access time)'
	},
	'sync' => {
		'disabled' => 'disabled (Performance)',
		'standard' => 'standard (Safety)',
		'always' => 'always (Maximum Safety)'
	},
	'acltype' => {
		'nfsv4' => 'nfsv4 (ZFS Default)',
		'posixacl' => 'posixacl (Linux Default)'
	},
	'aclinherit' => {
		'passthrough' => 'passthrough (SMB Recommended)',
		'restricted' => 'restricted (ZFS Default)'
	},
	'aclmode' => {
		'passthrough' => 'passthrough (SMB Recommended)',
		'discard' => 'discard (ZFS Default)'
	}
);
my @fs_order = ('recordsize', 'compression', 'atime', 'sync', 'exec', 'canmount', 'acltype', 'aclinherit', 'aclmode', 'xattr');
my %acl_tooltips = (
	'acltype' => 'Controls whether ACLs are enabled and if so what type of ACL to use.',
	'aclinherit' => 'Controls how ACL entries are inherited when files and directories are created.',
	'aclmode' => 'Controls how an ACL is modified during a chmod operation.'
);

sub validation_script {
    my $style = feedback_style('danger');
    return <<EOF;
<script>
function zfsFormError(form, message) {
    var box = form.querySelector('.zm-validation');
    if (!box) {
        box = document.createElement('div');
        box.className = 'zm-validation alert alert-danger';
        box.setAttribute('role','alert');
        box.style.cssText = '$style;padding:12px;margin:10px 0';
        box.tabIndex = -1;
        form.appendChild(box);
    }
    box.textContent = message;
    box.focus();
}
</script>
EOF
}

#create zpool
if (exists $in{reuse}) {
    require './reuse.pl';
    reuse_preview();
    @footer = ('create.cgi?create=zpool&xnavigation=1',$text{new_pool});
} elsif ($in{'create'} =~ "zpool")
{
	require_acl_permission('upool_properties', 'Permission denied');
	ui_print_header(undef, $text{new_pool}, "", 'intro', 1, 0);
	print ui_form_start("cmd.cgi", "post", undef, "onsubmit='return validatePool(this)'");
	print ui_csrf_hidden();
	print ui_hidden('cmd', 'createzpool');
	print ui_hidden('dryrun', '0');

	# Section 1: Pool Configuration
	print ui_table_start("Pool Configuration", 'width=100%');
	print ui_table_row($text{pool_name}, ui_textbox('pool', $in{'pool'}, 40));
	print ui_table_row('Mount Point (blank for default)', ui_filebox('mountpoint', $in{'mountpoint'}, 40, undef, undef, 1));
	if (!$in{'version'}) { $in{'version'} = 'default'; }
	print ui_table_row('Pool Version', ui_select('version', $in{'version'}, ['default', '15', '16', '17', '18', '19', '20', '21', '22', '23', '24', '25', '26', '27', '28'], 1, 0, 1));
	print ui_table_row('ashift', ui_select('ashift', $in{ashift} || 'auto', ['auto',9..16], 1, 0, 1));
    print ui_table_row($text{force_label}, ui_checkbox('force', '-f', $text{force_hint})) if has_acl_permission('uforce_pool');
	print ui_table_end();

	# Section 2: Filesystem Properties
	print ui_table_start("File System Properties", "width=100%", undef);
	foreach $key (@fs_order)
	{
		my @options;
		push(@options, ['default', 'default']);
		my @raw_opts = ($proplist{$key} eq 'boolean') ? ('on', 'off') : split(", ", $proplist{$key});
		foreach my $opt (@raw_opts) {
			my $label = $fs_descriptions{$key}{$opt} || $opt;
			push(@options, [$opt, $label]);
		}
		my $default_val = $createopts{$key} || 'default';
		my %opt_seen = map { $_->[0] => 1 } @options;
		if ($default_val ne 'default' && !$opt_seen{$default_val}) {
			my $label = $fs_descriptions{$key}{$default_val} || $default_val;
			push(@options, [$default_val, $label]);
		}
		my $help = $acl_tooltips{$key} ? "<br><small><i>$acl_tooltips{$key}</i></small>" : "";
		my $selected = defined($in{$key}) ? $in{$key} : $default_val;
		print ui_table_row($key.': ', ui_select($key, $selected, \@options, 1, 0, 1).$help);
	}
	my $add_inherit_default = defined($in{'add_inherit'}) ? $in{'add_inherit'} : 1;
	print ui_table_row('ACL inherit flags:', ui_checkbox('add_inherit', 1, 'Add :fd to base NFSv4 ACL entries', $add_inherit_default));
	print ui_table_end();

	# Section 3: Device Configuration
	print ui_table_start("Device Configuration:", "width=100%", undef);
	if (!$in{'vdev'}) { $in{'vdev'} = 'stripe'; }
    $in{filter_boot} = ($in{filter_boot} // '1') eq '0' ? 0 : 1;
    $in{filter_used} = ($in{filter_used} // '1') eq '0' ? 0 : 1;
    print ui_hidden('filter_boot',$in{filter_boot}), ui_hidden('filter_used',$in{filter_used});
    my $boot_label = $in{filter_boot} ? $text{show_boot} : $text{hide_boot};
    my $boot_val   = $in{filter_boot} ? 0 : 1;
    my $used_label = $in{filter_used} ? $text{show_used} : $text{hide_used};
	my $used_val   = $in{'filter_used'} ? 0 : 1;
	my $filter_used_js = js_escape($in{'filter_used'});
	my $filter_boot_js = js_escape($in{'filter_boot'});
	my $js_boot = "onclick='location.href=\"create.cgi?create=zpool&filter_boot=$boot_val&filter_used=$filter_used_js&xnavigation=1\"; return false;'";
	my $js_used = "onclick='location.href=\"create.cgi?create=zpool&filter_boot=$filter_boot_js&filter_used=$used_val&xnavigation=1\"; return false;'";
	my $filters = "&nbsp;&nbsp;" . ui_button($boot_label, "btn_boot", 0, $js_boot) . "&nbsp;&nbsp;" . ui_button($used_label, "btn_used", 0, $js_used);

	print ui_table_row("VDEV Type", ui_select('vdev', $in{'vdev'}, ['stripe', 'mirror', 'raidz1', 'raidz2', 'raidz3'], 1, 0, 1) . $filters);
	my $disks = list_disk_ids($in{'filter_boot'}, $in{'filter_used'});
    print ui_table_end();
    print media_notices($disks), media_label_table($disks,$config{pool_properties} eq '1'), media_usage_table($disks);
    my $bsdfdisk = bsdfdisk_root();
    if ($bsdfdisk && -f "$bsdfdisk/index.cgi") {
        print "<p><a href='../bsdfdisk/'>".h($text{disk_prepare})."</a></p>";
    }
    my @requested = split(/\0|;/, $in{devs} // '');
    my %selected;
    $selected{$requested[$_]} = $_ for 0 .. $#requested;
    my (@available,@chosen);
    for my $label (sort { disk_sort_key($disks->{byid}{$a}) cmp disk_sort_key($disks->{byid}{$b}) } keys %{$disks->{byid}}) {
        my $path = $disks->{byid}{$label};
        my $list = exists $selected{$path} ? \@chosen : \@available;
        push @$list, [$path,$label];
    }
    @chosen = sort { $selected{$a->[0]} <=> $selected{$b->[0]} } @chosen;
    print result_box('warning',$text{selection_changed}) if @chosen != @requested;
    if (@available || @chosen) {
        my $style = "style='width:100%;max-width:100%'";
        my $rows = @available + @chosen;
        $rows = 3 if $rows < 3;
        $rows = 10 if $rows > 10;
        print '<p><label for="devs_avail">',h($text{disk_available}),'</label><br>',
            ui_select('devs_avail',undef,\@available,$rows,1,0,0,"$style onclick='moveDisks(this, this.form.devs)'"),'</p>';
        print '<p><label for="devs">',h($text{disk_selected}),'</label><br>',
            ui_select('devs',undef,\@chosen,$rows,1,0,0,"$style onclick='moveDisks(this, this.form.devs_avail)'"),'</p>';
        print ui_submit($text{review_pool},undef,0,q{onclick="this.form.elements.dryrun.value='0'"}),' &nbsp; ',
            ui_submit($text{dry_run},undef,0,q{onclick="this.form.elements.dryrun.value='1'"});
    } else {
        print result_box('info',$text{disk_none});
    }
	print ui_form_end();
	@footer = ("index.cgi?mode=pools&xnavigation=1", $text{'index_return'});

	# Get existing pools for validation
	my %pools = list_zpools();
	my @pool_names = keys %pools;
	my $pool_list_js = join(",", map { "'".js_escape($_)."'" } @pool_names);

	print validation_script();
	print <<EOF;
<script type="text/javascript">
function moveDisks(src, dest) {
	for (var i = 0; i < src.options.length; i++) {
		if (src.options[i].selected) {
			var opt = src.options[i];
			var newOpt = new Option(opt.text, opt.value);
			dest.options[dest.options.length] = newOpt;
			src.options[i] = null;
			i--;
		}
	}
}
function validatePool(form) {
	var name = form.pool.value;
	var nameRegex = /^[a-zA-Z][a-zA-Z0-9_\\-.]*\$/;
	if (!name || !nameRegex.test(name)) {
		zfsFormError(form, "Invalid Pool Name. Must start with a letter and contain only alphanumeric characters, -, _, or .");
		return false;
	}
	var existingPools = [$pool_list_js];
	if (existingPools.indexOf(name) !== -1) {
		zfsFormError(form, "A pool with name '" + name + "' already exists.");
		return false;
	}
	var devs = form.devs;
    if (!devs || !devs.options.length) {
        zfsFormError(form, "$text{select_disk}");
        return false;
    }
    form.devs_avail.selectedIndex = -1;
    for (var i=0; i<devs.options.length; i++) {
        devs.options[i].selected = true;
    }
    return true;
}
</script>
EOF
} elsif (($in{create} // '') eq 'zfs' && !length($in{parent} // '')) {
    require_acl_permission('uzfs_properties', 'Permission denied');
    ui_print_header(undef,$text{new_fs},"",'intro',1,0);
    require './overview.pl';
    dataset_pool_picker();
    @footer = ('index.cgi?mode=pools&xnavigation=1', $text{index_return});
} elsif (($in{create} // '') eq 'zfs') {
    require_acl_permission('uzfs_properties', 'Permission denied');
    my $parent = $in{parent};
    zfs_error($text{invalid_parent_fs}) unless $parent =~ /\A[A-Za-z][A-Za-z0-9._:\/-]*\z/;
    my $cols = join ',', 'type', grep { length && $_ ne 'type' } split /,/, $config{list_zfs};
    my %current = list_zfs($parent,$cols);
    zfs_error($text{invalid_parent_fs}) unless ($current{$parent}{type} // '') eq 'filesystem';
    ui_print_header(undef,$text{new_fs},"",'intro',1,0);
    print '<p>',h($text{parent_fs})," &middot; <a href='create.cgi?create=zfs&amp;xnavigation=1'>",
        h($text{choose_other_pool}),'</a></p>';
    ui_zfs_list(undef,undef,undef,\%current);

    my $tab_url = 'create.cgi?create=zfs&parent='.u($parent).'&xnavigation=1&mode=';
    my @tabs = (['zfs',$text{fs_tab},$tab_url.'zfs'],['zvol',$text{vol_tab},$tab_url.'zvol']);
    print ui_tabs_start(\@tabs,'mode',($in{mode} // '') eq 'zvol' ? 'zvol' : 'zfs',1);

	print &ui_tabs_start_tab("mode", "zfs");
	
	print ui_form_start("cmd.cgi", "post", undef, "onsubmit='return validateFsForm(this)'");
	print ui_csrf_hidden();
	print ui_table_start('New File System', 'width=100%', '2');
	print ui_table_row("Name:", h($in{'parent'})."/".ui_textbox('zfs'));
	print ui_table_row("Mount point:", ui_filebox('mountpoint', '', 25, undef, undef, 1)." (blank for default)");
	print ui_hidden('parent', $in{'parent'});
	print ui_hidden('create', 'zfs');
	print ui_hidden('cmd', 'createzfs');
	print ui_table_row(undef, "<br />");
	print ui_table_end();
	print ui_table_start("File system options", "width=100%", undef);
	foreach $key (@fs_order)
	{
		my @options;
		push(@options, ['default', 'default']);
		my @raw_opts = ($proplist{$key} eq 'boolean') ? ('on', 'off') : split(", ", $proplist{$key});
		foreach my $opt (@raw_opts) {
			my $label = $fs_descriptions{$key}{$opt} || $opt;
			push(@options, [$opt, $label]);
		}
		my $default_val = $createopts{$key} || 'default';
		my %opt_seen = map { $_->[0] => 1 } @options;
		if ($default_val ne 'default' && !$opt_seen{$default_val}) {
			my $label = $fs_descriptions{$key}{$default_val} || $default_val;
			push(@options, [$default_val, $label]);
		}
		my $help = $acl_tooltips{$key} ? "<br><small><i>$acl_tooltips{$key}</i></small>" : "";
		my $selected = defined($in{$key}) ? $in{$key} : $default_val;
		print ui_table_row($key.': ', ui_select($key, $selected, \@options, 1, 0, 1).$help);
	}
	my $add_inherit_default = defined($in{'add_inherit'}) ? $in{'add_inherit'} : 1;
	print ui_table_row('ACL inherit flags:', ui_checkbox('add_inherit', 1, 'Add :fd to base NFSv4 ACL entries', $add_inherit_default));
	print ui_table_end();
	print ui_submit('Create');
	print ui_form_end();
	print &ui_tabs_end_tab("mode", "zfs");

	print &ui_tabs_start_tab("mode", "zvol");
	print ui_form_start("cmd.cgi", "post", undef, "onsubmit='return validateZvolForm(this)'");
	print ui_csrf_hidden();
	print ui_table_start('New Volume', 'width=100%', '2');
	print ui_table_row("Name:", h($in{'parent'})."/".ui_textbox('zfs'));
	print ui_table_row("Size:", ui_textbox('size', undef, 20, undef, undef, "oninput='updateRefres()'"));
	print ui_hidden('parent', $in{'parent'});
	print ui_hidden('create', 'zfs');
	print ui_hidden('cmd', 'createzfs');
	print ui_hidden('zvol', '1');
	print ui_table_row(undef, "<br />");
	print ui_table_end();
	print ui_table_start("Volume options", "width=100%", undef);
	my %zvol_createopts = (
		'volblocksize' => '16K',
		'compression' => 'lz4',
		'sync'        => 'disabled',
		'logbias'     => 'latency',
		'primarycache' => 'all',
		'secondarycache' => 'all',
		'refreservation' => 'none',
	);
	my %zvol_descriptions = (
		'volblocksize' => {
			'512' => '(512B)',
			'1K' => '(1K)',
			'2K' => '(2K)',
			'4K' => '(4K) Swap',
			'8K' => '(8K) Databases',
			'16K' => '16K (VM/Default)',
			'64K' => '64K (Backups)'
		},
		'logbias' => {
			'latency' => 'latency (databases, NFS sync)',
			'throughput' => 'throughput (VM, media/backups)'
		},
		'primarycache' => {
			'all' => 'all (filesystems)',
			'metadata' => 'metadata (VM, iSCSI)',
			'none' => 'none (Swap)'
		},
		'secondarycache' => {
			'all' => 'all (general filesystems)',
			'metadata' => 'metadata (VM, databases)',
			'none' => 'none (media)'
		}
	);
	foreach my $key (sort(keys %zvol_createopts))
	{
		next if ($key eq 'refreservation');
		my $default_val = $zvol_createopts{$key} || 'default';
		if ($proplist{$key} eq 'text') {
			print ui_table_row($key.': ', ui_textbox($key, $default_val, 20)." (default: ".$default_val.")");
		} elsif ($zvol_descriptions{$key}) {
			my @options;
			push(@options, ['default', 'default']);
			foreach my $opt (split(", ", $proplist{$key})) {
				my $label = $zvol_descriptions{$key}{$opt} || $opt;
				push(@options, [$opt, $label]);
			}
			print ui_table_row($key.': ', ui_select($key, $default_val, \@options, 1, 0, 1));
		} else {
			my @options = split(", ", $proplist{$key});
			unshift(@options, 'default');
			if ($proplist{$key} eq 'boolean') { @options = ('default', 'on', 'off'); }
			print ui_table_row($key.': ', ui_select($key, $default_val, \@options, 1, 0, 1));
		}
	}
	print validation_script();
	print <<EOF;
<script type="text/javascript">
function validateFsForm(form) {
	var name = form.zfs.value;
	var nameRegex = /^[a-zA-Z0-9_\\-.:]+\$/;
	if (!name || !nameRegex.test(name)) {
		zfsFormError(form, "Invalid Name. Please use alphanumeric characters, -, _, ., or :");
		return false;
	}
	var summary = "Create Filesystem Summary:\\n\\n";
	summary += "Name: " + form.parent.value + "/" + name + "\\n";
	summary += "Mountpoint: " + (form.mountpoint.value ? form.mountpoint.value : "Default") + "\\n";
	summary += "Recordsize: " + form.recordsize.value + "\\n";
	summary += "Compression: " + form.compression.value + "\\n";
	summary += "Atime: " + form.atime.value + "\\n";
	summary += "Sync: " + form.sync.value + "\\n";
	summary += "Exec: " + form.exec.value + "\\n";
	summary += "Canmount: " + form.canmount.value + "\\n";
	summary += "Xattr: " + form.xattr.value + "\\n";
	summary += "ACL Type: " + form.acltype.value + "\\n";
	summary += "ACL Inherit: " + form.aclinherit.value + "\\n";
	summary += "ACL Mode: " + form.aclmode.value + "\\n";
	summary += "ACL inherit flags: " + (form.add_inherit && form.add_inherit.checked ? "Yes" : "No") + "\\n";
	return confirm(summary);
}
function validateZvolForm(form) {
	var name = form.zfs.value;
	var nameRegex = /^[a-zA-Z0-9_\\-.:]+\$/;
	if (!name || !nameRegex.test(name)) {
		zfsFormError(form, "Invalid Name. Please use alphanumeric characters, -, _, ., or :");
		return false;
	}
	var size = form.size.value;
	var regex = /^\\d+(\\.\\d+)?[KMGTP]?\$/i;
	if (!size || !regex.test(size)) {
		zfsFormError(form, "Invalid size format. Please use format like 10G, 500M, etc.");
		return false;
	}
	var summary = "Create Volume Summary:\\n\\n";
	summary += "Name: " + form.parent.value + "/" + name + "\\n";
	summary += "Size: " + size + "\\n";
	summary += "Blocksize: " + form.volblocksize.value + "\\n";
	summary += "Compression: " + form.compression.value + "\\n";
	summary += "Sync: " + form.sync.value + "\\n";
	summary += "Logbias: " + form.logbias.value + "\\n";
	summary += "Primary Cache: " + form.primarycache.value + "\\n";
	summary += "Secondary Cache: " + form.secondarycache.value + "\\n";
	if (form.sparse.checked) {
		summary += "Sparse: Yes (Refreservation: " + form.refreservation.value + ")\\n";
	} else {
		summary += "Sparse: No (Thick provisioned)\\n";
	}
	return confirm(summary);
}
function updateRefres() {
	var sparse = document.getElementsByName("sparse")[0];
	var refres = document.getElementsByName("refreservation")[0];
	var size = document.getElementsByName("size")[0];
	var label = document.getElementById("refres_label");
	if (sparse.checked) {
		refres.disabled = false;
		var sVal = size.value ? size.value : "Size";
		label.innerHTML = " (maximum Size: " + sVal + "     default: none)";
	} else {
		refres.disabled = true;
		label.innerHTML = " (Volume is thick provisioned)";
	}
}
window.onload = function() { updateRefres(); };
</script>
EOF
	print ui_table_row('sparse:', ui_checkbox('sparse', '1', ' Create as sparse volume - reservation only', "onclick='updateRefres()'"));
	print ui_table_row('refreservation:', ui_textbox('refreservation', 'none', 20)."<span id='refres_label'></span>");
	print ui_table_end();
	print ui_submit('Create');
	print ui_form_end();
	print &ui_tabs_end_tab("mode", "zvol");

	#end tabs
	print &ui_tabs_end(1);
	$in{'zfs'} = $in{'parent'};
	
} elsif ($in{'import'}) {
	require_acl_permission('upool_properties', 'Permission denied');
	ui_print_header(undef, $text{import_pool}, "", 'intro', 1, 0);
	print ui_form_start("create.cgi", "get");
	print ui_hidden('import', '1');
	print ui_hidden('xnavigation', '1');
	print ui_hidden('do_search', '1');
	print ui_table_start("Import Zpool", 'width=100%');
	print ui_table_row(undef, "Import search directory (blank for default):".ui_filebox('dir', $in{'dir'}, 25, undef, undef, undef, 1));
	print ui_table_row(undef, ui_checkbox('destroyed', 1, 'Search for destroyed pools', $in{'destroyed'}));
	print ui_table_row(undef, ui_submit('Search', 'search'));
	print ui_table_end();
	print ui_form_end();
	if ($in{'do_search'} || $in{'search'}) {
		%imports = zpool_imports($in{'dir'}, $in{'destroyed'});
		if ($zpool_imports_error) {
			print result_box('danger',$zpool_imports_error);
		} elsif (!%imports) {
			if ($in{'destroyed'}) {
				print result_box('info','No destroyed pools found.');
			} else {
				print result_box('info','No exported pools found.');
			}
		} else {
			print ui_columns_start([ "Pool", "ID", "State" ]);
			foreach $key (sort(keys %imports))
			{
				my $pool = $imports{$key}{pool};
				my $id = $imports{$key}{'id'};
				my $state = $imports{$key}{'state'};
				my $pool_link = ui_post_action_link($pool, 'cmd.cgi',
					{ 'cmd' => 'import', 'import' => $id, 'dir' => $in{'dir'}, 'destroyed' => $in{'destroyed'}, 'xnavigation' => 1 });
				my $id_link = ui_post_action_link($id, 'cmd.cgi',
					{ 'cmd' => 'import', 'import' => $id, 'dir' => $in{'dir'}, 'destroyed' => $in{'destroyed'}, 'xnavigation' => 1 });
				print ui_columns_row([$pool_link, $id_link, status_badge($state)]);
			}
			print ui_columns_end();
		}
	}
	@footer = ('index.cgi?xnavigation=1', $text{'index_return'});
} elsif ($in{'clone'}) {
	require_acl_permission('uzfs_properties', 'Permission denied');
	ui_print_header(undef, "Clone Snapshot", "", undef, 1, 0);
	my %parent = find_parent($in{'clone'});
	print ui_form_start("cmd.cgi", "post", undef, "onsubmit='return validateClone(this)'");
	print ui_csrf_hidden();
	print ui_table_start('Clone Snapshot', 'width=100%', '6');
	print ui_table_row(undef, '<b>Snapshot:</b> '.h($in{'clone'}));
	print ui_table_row(undef, "<b>Name: </b>".$parent{'pool'}."/".ui_textbox('zfs'));
	print ui_table_row(undef, '<b>Mount point</b> (blank for default)'.ui_filebox('mountpoint', '', 25, undef, undef, 1));
	print ui_hidden('cmd', 'clone');
	print ui_hidden('clone', $in{'clone'});
	print ui_hidden('parent', $parent{'pool'});
	print ui_table_row(undef, "<br />");
	print ui_table_row(undef, '<b>File system options:</b> ');
	foreach $key (@fs_order)
	{
		my @options;
		push(@options, ['default', 'default']);
		my @raw_opts = ($proplist{$key} eq 'boolean') ? ('on', 'off') : split(", ", $proplist{$key});
		foreach my $opt (@raw_opts) {
			my $label = $fs_descriptions{$key}{$opt} || $opt;
			push(@options, [$opt, $label]);
		}
		my $default_val = $createopts{$key} || 'default';
		my %opt_seen = map { $_->[0] => 1 } @options;
		if ($default_val ne 'default' && !$opt_seen{$default_val}) {
			my $label = $fs_descriptions{$key}{$default_val} || $default_val;
			push(@options, [$default_val, $label]);
		}
		my $help = $acl_tooltips{$key} ? "<br><small><i>$acl_tooltips{$key}</i></small>" : "";
		my $selected = defined($in{$key}) ? $in{$key} : $default_val;
		print ui_table_row($key.': ', ui_select($key, $selected, \@options, 1, 0, 1).$help);
	}
	my $add_inherit_default = defined($in{'add_inherit'}) ? $in{'add_inherit'} : 1;
	print ui_table_row('ACL inherit flags:', ui_checkbox('add_inherit', 1, 'Add :fd to base NFSv4 ACL entries', $add_inherit_default));
	print ui_table_end();
	print ui_submit('Create');
	print ui_form_end();
	print validation_script();
	print <<EOF;
<script type="text/javascript">
function validateClone(form) {
	var name = form.zfs.value;
	var nameRegex = /^[a-zA-Z0-9_\\-.:]+\$/;
	if (!name || !nameRegex.test(name)) {
		zfsFormError(form, "Invalid Name. Please use alphanumeric characters, -, _, ., or :");
		return false;
	}
	return true;
}
</script>
EOF
	$in{'snap'} = $in{'clone'};
} elsif ($in{'destroy_zfs'} || $in{'destroy_pool'}) {
	my $pool = $in{'destroy_pool'} ? 1 : 0;
	my $target = $pool ? $in{'destroy_pool'} : $in{'destroy_zfs'};
	require_acl_permission($pool ? 'upool_destroy' : 'uzfs_destroy', 'Permission denied');
	ui_print_header(undef, $pool ? "Destroy Pool" : "Destroy Dataset", "", undef, 1, 0);
	print ui_form_start("cmd.cgi", "post"), ui_csrf_hidden();
	print ui_hidden('cmd', $pool ? 'pooldestroy' : 'zfsdestroy');
	print ui_hidden($pool ? 'pool' : 'zfs', $target);
	print "<h3>".h($target)."</h3>";
	if ($pool) {
		print ui_checkbox("force", "-f", "Force unmount active datasets.")."<br />";
	} else {
		if ($config{'snap_destroy'} eq '1' && has_acl_permission('usnap_destroy')) {
			print ui_checkbox("force", "-r", "Include child datasets and snapshots.")."<br />";
		}
		if ($^O eq 'freebsd') {
			print ui_checkbox("force_unmount", "-f", "Force unmount even if busy.")."<br />";
		}
	}
	print ui_submit('Preview deletion'), ui_form_end();
	@footer = ('status.cgi?'.($pool ? 'pool' : 'zfs').'='.u($target).'&xnavigation=1', h($target));
} elsif ($in{'rename'}) {
	require_acl_permission('uzfs_properties', 'Permission denied');
	ui_print_header(undef, "Rename", "", undef, 1, 0);
    print ui_form_start("cmd.cgi", "post", undef, "onsubmit='return validateRename(this)'");
	print ui_csrf_hidden();
	%parent = find_parent($in{'rename'});
	if (index($in{'rename'}, '@') != -1) {
		#is snapshot
		print ui_hidden('confirm', 'yes');
		$parent = $parent{'filesystem'};
		print ui_table_start('Rename snapshot', 'width=100%', '6');
       	print ui_table_row(undef, '<b>Snapshot:</b> '.h($in{'rename'}));
      	print ui_table_row(undef, "<b>New Name: </b>".$parent."@".ui_textbox('name', $parent{'snapshot'}, 35));
		print ui_table_row(undef, ui_checkbox("recurse", "-r ", "Recursively rename the snapshots of all descendent datasets."));
		@footer = ("status.cgi?snap=".u($in{'rename'})."&xnavigation=1", h($in{'rename'}));
	} elsif (index($in{'rename'}, '/') != -1) {
        #is filesystem
		$parent = $parent{'filesystem'};
		my $name = $in{'rename'};
		$name =~ s!.*/!!;
		ui_zfs_list("-r ".$in{'rename'});
		print ui_table_start('Rename filesystem', 'width=100%', '6');
                print ui_table_row(undef, '<b>Filesystem:</b> '.h($in{'rename'}));
                print ui_table_row(undef, "<b>New Name: </b>".h($parent)."/".ui_textbox('name', $name, 35));
		print ui_table_row(undef, ui_checkbox("prnt", "-p ", "Create all the nonexistent parent datasets."));
	}
	print ui_table_row(undef, ui_checkbox("force", "-f ", "Force unmount any filesystems that need to be unmounted in the process.", 1));
        print ui_hidden('cmd', 'rename');
        print ui_hidden('zfs', $in{'rename'});
	print ui_hidden('parent', $parent);
        print ui_table_row(undef, "<br />");
        print ui_table_end();
        print ui_submit('Rename');
        print ui_form_end();
	print validation_script();
	print <<EOF;
<script type="text/javascript">
function validateRename(form) {
	var name = form.name.value;
	var isSnapshot = form.zfs.value.indexOf('@') !== -1;
	var nameRegex = isSnapshot ? /^[a-zA-Z0-9_\\-.:]+\$/ : /^[a-zA-Z0-9_\\-./:]+\$/;
	if (!name || !nameRegex.test(name) || (!isSnapshot && (/^\\//.test(name) || /\\/\$/.test(name) || /\\/\\//.test(name) || /@/.test(name)))) {
		zfsFormError(form, isSnapshot
			? "Invalid Name. Please use alphanumeric characters, -, _, ., or :"
			: "Invalid Name. Please use alphanumeric characters, /, -, _, ., or :");
		return false;
	}
	return true;
}
</script>
EOF
	$in{'zfs'} = $in{'rename'};
} elsif (($in{create} // '') eq 'snapshot') {
    zfs_error('Permission denied') unless can_create_snapshot();
    require './overview.pl';
    my $name = $in{zfs} // '';
    my $pool = $in{pool};
    # A legacy dataset bookmark already identifies its pool.
    ($pool) = split m{/},$name,2 if !defined $pool && length $name;
    zfs_error($text{snap_invalid}) if defined $pool && $pool !~ /\A[A-Za-z][A-Za-z0-9._-]*\z/;
    zfs_error($text{snap_invalid}) if length $name && !snapshot_source_valid($name,$pool);
    my $title = length($name) ? $text{snapshot_create} : defined($pool) ? $text{snapshot_new} : $text{tab_snap};
    ui_print_header(undef,$title,"",'intro',1,0);
    if (!defined $pool) {
        overview_styles();
        print '<p>',h($text{snap_choose_pool}),'</p>';
        snapshot_overview(1);
        @footer = ('index.cgi?mode=snapshot&xnavigation=1',$text{snapshot_return});
    } elsif (!length $name) {
        overview_styles();
        print '<h3>',h($pool),'</h3>';
        snapshot_dataset_picker($pool);
        @footer = ('index.cgi?mode=snapshot&pool='.u($pool).'&xnavigation=1',h($pool),
                   'index.cgi?mode=snapshot&xnavigation=1',$text{all_snap_pools});
    } else {
        my %target = list_zfs($name,'type,used,avail,refer,mountpoint');
        zfs_error($text{snap_invalid}) unless exists $target{$name} &&
            ($target{$name}{type} // '') =~ /\A(?:filesystem|volume)\z/;
        ui_zfs_list(undef,undef,undef,\%target,'type,used,avail,refer,mountpoint');
        print ui_create_snapshot($name);
        print '<h4>',h($text{tab_snap}),'</h4>';
        my $scope = "-d1 $name";
        my $props = 'used,refer,creation';
        my %snaps = list_snapshots($scope,$props);
        if (%snaps) { ui_list_snapshots($scope,0,$props,\%snaps) }
        else { print result_box('info',$text{empty_snaps}) }
        @footer = ('create.cgi?create=snapshot&pool='.u($pool).'&xnavigation=1',$text{snapshot_new},
                   'index.cgi?mode=snapshot&pool='.u($pool).'&xnavigation=1',h($pool));
    }
}

if (@footer) { ui_print_footer(@footer); 
} elsif ($in{'zfs'} && !@footer) {
		print "<br />";
		ui_print_footer("status.cgi?zfs=".u($in{'zfs'})."&xnavigation=1", h($in{'zfs'}));
} elsif ($in{'pool'} && !@footer) {
		print "<br />";
		ui_print_footer("status.cgi?pool=".u($in{'pool'})."&xnavigation=1", h($in{'pool'}));
} elsif ($in{'snap'} && !@footer) {
		print "<br />";
		ui_print_footer("status.cgi?snap=".u($in{'snap'})."&xnavigation=1", h($in{'snap'}));
}
