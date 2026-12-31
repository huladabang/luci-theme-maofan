'use strict';
'require view';
'require rpc';
'require ui';
'require maofan.dashboard as dashboard';

var snapshot = rpc.declare({
	object: 'maofan',
	method: 'snapshot',
	params: ['history'],
	expect: {}
});

var connections = rpc.declare({
	object: 'maofan',
	method: 'connections',
	params: ['ip', 'proto', 'state', 'q', 'limit', 'group_by', 'scope', 'weight', 'view'],
	expect: {}
});

var deviceSave = rpc.declare({
	object: 'maofan',
	method: 'device_save',
	params: ['mac', 'name', 'icon', 'access'],
	expect: {}
});

var staticIpGet = rpc.declare({
	object: 'maofan',
	method: 'static_ip_get',
	params: ['mac'],
	expect: {}
});

var staticIpSave = rpc.declare({
	object: 'maofan',
	method: 'static_ip_save',
	params: ['mac', 'action', 'ip', 'name', 'gateway_mode', 'dns_mode', 'dns'],
	expect: {}
});

var settingsSave = rpc.declare({
	object: 'maofan',
	method: 'settings_save',
	params: ['wan', 'nav_layout', 'temp_layout', 'brand_title', 'wallpaper_mode', 'update_check',
		'screen_enabled', 'screen_brightness', 'screen_sleep_sec', 'screen_default_page', 'screen_wifi_qr'],
	expect: {}
});

var configExport = rpc.declare({
	object: 'maofan',
	method: 'config_export',
	expect: {}
});

var configImport = rpc.declare({
	object: 'maofan',
	method: 'config_import',
	params: ['payload'],
	expect: {}
});

var upgradeStart = rpc.declare({
	object: 'maofan',
	method: 'upgrade_start',
	params: ['use_mirror', 'target', 'screen_only'],
	expect: {}
});

var upgradeStatus = rpc.declare({
	object: 'maofan',
	method: 'upgrade_status',
	expect: {}
});

var nat = rpc.declare({
	object: 'maofan',
	method: 'nat_start',
	reject: true,
	expect: {}
});

var canCall = rpc.declare({
	object: 'session',
	method: 'access',
	params: ['scope', 'object', 'function'],
	expect: { access: false }
});

var pendingChanges = rpc.declare({
	object: 'uci',
	method: 'changes',
	reject: true,
	expect: { changes: {} }
});

var reboot = rpc.declare({
	object: 'system',
	method: 'reboot',
	reject: true
});

function menuNode(tree, path) {
	var parts = path.split('/');
	var node = tree;
	for (var i = 0; i < parts.length; i++) {
		node = node && node.children && node.children[parts[i]];
		if (!node || !node.satisfied)
			return null;
	}
	return node;
}

function resolveMenuUrl(tree, candidates) {
	var path = candidates.find(function(p) { return menuNode(tree, p); });
	return path ? L.url(path) : null;
}

async function confirmReboot() {
	var changes = await pendingChanges();
	var confirmed = await new Promise(function(resolve) {
		function answer(ok) {
			ui.hideModal();
			resolve(ok);
		}
		ui.showModal('重启路由器', [
			Object.keys(changes).length
				? E('p', { 'class': 'alert-message warning' }, _('Warning: There are unsaved changes that will get lost on reboot!'))
				: '',
			E('p', {}, '重启期间网络会暂时断开，确定继续吗？'),
			E('div', { 'class': 'right' }, [
				E('button', { 'class': 'btn', 'click': function() { answer(false); } }, '取消'),
				E('button', { 'class': 'btn cbi-button-negative', 'click': function() { answer(true); } }, '确定重启')
			])
		]);
	});
	if (!confirmed)
		return false;

	var res = await reboot();
	var code = typeof res === 'number' ? res : res && res.result;
	if (code !== 0)
		throw Error(_('The reboot command failed with code %d').format(code));
	ui.awaitReconnect();
	return true;
}

return view.extend({
	load: function() {
		// NAT and reboot have separate ACLs. The RPC transport supplies the
		// current session, so neither decision depends on the dashboard write bit.
		return Promise.all([
			L.resolveDefault(ui.menu.load(), null),
			L.resolveDefault(canCall('ubus', 'maofan', 'nat_start'), false),
			L.resolveDefault(canCall('ubus', 'system', 'reboot'), false)
		]);
	},
	render: function(data) {
		var menuTree = data[0];
		var rebootNode = menuNode(menuTree, 'admin/system/reboot');
		var root = E('div', { 'id': 'maofan-root' });
		dashboard.mount(root, {
			writable: !!L.hasViewPermission(),
			snapshot: function(includeHistory) {
				return snapshot(!!includeHistory);
			},
			connections: function(opts) {
				opts = opts || {};
				return connections(
					opts.ip || '',
					opts.proto || '',
					opts.state || '',
					opts.q || '',
					opts.limit || 200,
					opts.group_by || 'ip',
					opts.scope || 'external',
					opts.weight || 'rate',
					opts.view || ''
				);
			},
			deviceSave: function(mac, name, icon, access) {
				return deviceSave(mac || '', name || '', icon || 'auto', access || 'auto');
			},
			staticIpGet: function(mac) {
				return staticIpGet(mac || '');
			},
			staticIpSave: function(opts) {
				opts = opts || {};
				return staticIpSave(
					opts.mac || '',
					opts.action || 'save',
					opts.ip || '',
					opts.name || '',
					opts.gateway_mode || 'inherit',
					opts.dns_mode || 'inherit',
					opts.dns || ''
				);
			},
			settingsSave: function(opts) {
				opts = opts || {};
				var args = [
					opts.wan != null ? String(opts.wan) : 'auto',
					opts.nav_layout === 'top' ? 'top' : 'side',
					opts.temp_layout === 'stack' ? 'stack' : 'grid',
					opts.brand_title != null ? String(opts.brand_title) : '',
					opts.wallpaper_mode != null ? String(opts.wallpaper_mode) : 'bing',
					opts.update_check !== false
				];
				if (opts.screen_enabled !== undefined) {
					args.push(!!opts.screen_enabled);
					args.push(opts.screen_brightness != null ? Number(opts.screen_brightness) : 120);
					args.push(opts.screen_sleep_sec != null ? Number(opts.screen_sleep_sec) : 0);
					args.push(opts.screen_default_page != null ? Number(opts.screen_default_page) : 0);
					args.push(opts.screen_wifi_qr !== false);
				}
				return settingsSave.apply(null, args);
			},
			configExport: function() {
				return configExport();
			},
			configImport: function(payload) {
				return configImport(typeof payload === 'string' ? payload : JSON.stringify(payload || {}));
			},
			dhcpUrl: resolveMenuUrl(menuTree, ['admin/network/dhcp']),
			deviceGatewayUrl: resolveMenuUrl(menuTree, ['admin/network/device-gateway']),
			urls: {
				wireless: resolveMenuUrl(menuTree, ['admin/network/wireless']),
				network: resolveMenuUrl(menuTree, ['admin/network/network']),
				firewall: resolveMenuUrl(menuTree, ['admin/network/firewall']),
				syslog: resolveMenuUrl(menuTree, ['admin/status/logs/syslog', 'admin/status/logs', 'admin/status/syslog']),
				software: resolveMenuUrl(menuTree, ['admin/system/package-manager', 'admin/system/opkg'])
			},
			upgradeStart: function(opts) {
				opts = opts || {};
				return upgradeStart(
					opts.use_mirror !== false,
					opts.target ? String(opts.target) : '',
					!!opts.screen_only
				);
			},
			upgradeStatus: function() {
				return upgradeStatus();
			},
			nat: data[1] ? nat : null,
			reboot: data[2] && rebootNode && !rebootNode.readonly ? confirmReboot : null
		});
		return root;
	},
	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
