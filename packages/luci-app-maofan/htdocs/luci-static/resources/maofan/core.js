'use strict';
'require baseclass';

function public4(ip) {
	if (typeof ip !== 'string' || !/^\d+\.\d+\.\d+\.\d+$/.test(ip))
		return false;
	var a = ip.split('.').map(Number);
	if (a.some(function(n) { return n > 255; }))
		return false;
	var n = ((a[0] * 16777216) + (a[1] * 65536) + (a[2] * 256) + a[3]) >>> 0;
	var reserved = [
		[0, 8],
		[0x0a000000, 8],
		[0x64400000, 10],
		[0x7f000000, 8],
		[0xa9fe0000, 16],
		[0xac100000, 12],
		[0xc0000000, 24],
		[0xc0000200, 24],
		[0xc0586300, 24],
		[0xc0a80000, 16],
		[0xc6120000, 15],
		[0xc6336400, 24],
		[0xcb007100, 24],
		[0xe0000000, 3]
	];
	return !reserved.some(function(r) {
		return (n >>> (32 - r[1])) === (r[0] >>> (32 - r[1]));
	});
}

function ipStatus(wan, nat, now) {
	var name = wan && wan.role === 'lan' ? 'LAN' : 'WAN';
	if (!wan || !wan.up || !wan.ip)
		return { kind: 'muted', text: _('%s IPv4 not connected').format(name) };
	if (!nat || !nat.public_ip)
		return { kind: 'muted', text: _('Public IPv4 not yet detected') };
	if (nat.wan_ip !== wan.ip || nat.device !== wan.device || now - nat.time > 86400)
		return { kind: 'muted', text: _('The test result has expired; test again') };
	if (wan.ip === nat.public_ip && public4(wan.ip))
		return { kind: 'ok', text: _('Public IPv4 available') };
	if (wan.ip !== nat.public_ip && public4(nat.public_ip))
		return { kind: 'warn', text: _('There may be another layer of NAT upstream') };
	return { kind: 'muted', text: _('Public IPv4 result cannot be confirmed') };
}

// A bypass router (bypass router) has no WAN link; the LAN interface carries the
// uplink instead. Keep every WAN-labelled string in one place so the
// dashboard can follow the effective uplink role.
function uplink(wan) {
	var w = wan || {};
	var role = w.role === 'lan' ? 'lan' : 'wan';
	var bypass = role === 'lan' && !!w.bypass;
	var name = role === 'lan' ? 'LAN' : 'WAN';
	var up = !!w.up;
	return {
		role: role,
		bypass: bypass,
		up: up,
		name: name,
		status: up
			? (bypass ? _('Bypass router · online') : (role === 'lan' ? _('LAN connected') : _('Network normal')))
			: (role === 'lan' ? _('LAN not connected') : _('WAN not connected')),
		rxNote: _('%s actual receive rate').format(name),
		txNote: _('%s actual transmit rate').format(name),
		ipLabel: name + ' IPv4',
		proto: bypass ? _('Bypass router') : (role === 'lan' ? _('LAN access') : null),
		natTitle: bypass ? _('Upstream NAT') : _('NAT type'),
		natNote: bypass ? _('Upstream') : _('WAN port')
	};
}

function delta(now, before, seconds, maxWindow) {
	var limit = maxWindow == null ? 35 : maxWindow;
	if (!Number.isFinite(now) || !Number.isFinite(before) || seconds <= 0 || seconds > limit || now < before)
		return null;
	return (now - before) / seconds;
}

function cpu(now, before) {
	if (!now || !before || now.length !== before.length)
		return null;
	var d = now.map(function(v, i) { return v - before[i]; });
	if (d.some(function(v) { return v < 0; }))
		return null;
	var total = d.slice(0, 8).reduce(function(a, b) { return a + b; }, 0);
	return total > 0 ? 100 * (1 - (d[3] + (d[4] || 0)) / total) : null;
}

function normalizeSample(pt) {
	if (Array.isArray(pt) && pt.length >= 3) {
		var t = Number(pt[0]);
		var rx = pt[1] == null ? null : Number(pt[1]);
		var tx = pt[2] == null ? null : Number(pt[2]);
		if (!Number.isFinite(t))
			return null;
		return {
			time: t,
			rx: Number.isFinite(rx) ? rx : null,
			tx: Number.isFinite(tx) ? tx : null
		};
	}
	if (pt && typeof pt === 'object' && Number.isFinite(Number(pt.time))) {
		return {
			time: Number(pt.time),
			rx: pt.rx == null || !Number.isFinite(Number(pt.rx)) ? null : Number(pt.rx),
			tx: pt.tx == null || !Number.isFinite(Number(pt.tx)) ? null : Number(pt.tx)
		};
	}
	return null;
}

function mergeHistory(existing, incoming, now, maxAge) {
	var age = maxAge == null ? 900 : maxAge;
	var cutoff = now - age;
	var byTime = Object.create(null);

	(existing || []).forEach(function(item) {
		var s = normalizeSample(item);
		if (s && s.time >= cutoff && s.time <= now + 10)
			byTime[s.time] = s;
	});

	(incoming || []).forEach(function(item) {
		var s = normalizeSample(item);
		if (s && s.time >= cutoff && s.time <= now + 10)
			byTime[s.time] = s;
	});

	return Object.keys(byTime)
		.map(Number)
		.sort(function(a, b) { return a - b; })
		.map(function(k) { return byTime[k]; });
}

function rateParts(v) {
	if (v == null || !Number.isFinite(v))
		return { num: '—', unit: '' };
	var n = v * 8;
	if (n >= 1e9)
		return { num: (n / 1e9).toFixed(2), unit: 'Gbps' };
	if (n >= 1e6)
		return { num: (n / 1e6).toFixed(1), unit: 'Mbps' };
	if (n >= 1e3)
		return { num: (n / 1e3).toFixed(0), unit: 'Kbps' };
	return { num: n.toFixed(0), unit: 'bps' };
}

function rate(v) {
	var p = rateParts(v);
	return p.unit ? (p.num + ' ' + p.unit) : p.num;
}

function bytes(v) {
	if (v == null || !Number.isFinite(v))
		return '—';
	if (v >= 1073741824)
		return (v / 1073741824).toFixed(1) + ' GB';
	if (v >= 1048576)
		return (v / 1048576).toFixed(1) + ' MB';
	return (v / 1024).toFixed(0) + ' KB';
}

function parseVersion(v) {
	if (typeof v !== 'string')
		return null;
	var m = v.trim().match(/^v?(\d+)(?:\.(\d+))?(?:\.(\d+))?(?:-r?(\d+))?/i);
	if (!m)
		return null;
	return [
		Number(m[1] || 0),
		Number(m[2] || 0),
		Number(m[3] || 0),
		Number(m[4] || 0)
	];
}

function compareVersion(a, b) {
	var pa = parseVersion(a);
	var pb = parseVersion(b);
	if (!pa || !pb)
		return 0;
	for (var i = 0; i < 4; i++) {
		if (pa[i] !== pb[i])
			return pa[i] > pb[i] ? 1 : -1;
	}
	return 0;
}

function summarizeWans(wans, fallbackWan) {
	var list = Array.isArray(wans) && wans.length
		? wans
		: (fallbackWan ? [fallbackWan] : []);
	var online = 0;
	var offlineNames = [];
	var primary = null;
	list.forEach(function(w) {
		if (!w)
			return;
		if (w.up) {
			online++;
			if (!primary)
				primary = w;
		} else {
			offlineNames.push(w.label || w.name || 'WAN');
		}
	});
	if (!primary && list.length)
		primary = list[0];
	var total = list.length;
	var state = 'down';
	if (online > 0)
		state = (total > 1 && online < total) ? 'partial' : 'ok';
	return {
		list: list,
		total: total,
		online: online,
		offlineNames: offlineNames,
		state: state,
		primary: primary
	};
}

function pickActiveWan(wans, selectedName, fallbackWan) {
	var list = Array.isArray(wans) && wans.length
		? wans
		: (fallbackWan ? [fallbackWan] : []);
	if (!list.length)
		return fallbackWan || null;
	if (selectedName) {
		for (var i = 0; i < list.length; i++) {
			if (list[i] && list[i].name === selectedName)
				return list[i];
		}
	}
	for (var j = 0; j < list.length; j++) {
		if (list[j] && list[j].up)
			return list[j];
	}
	return list[0];
}


var BACKEND_TEXT = {
	'Wired': _('Wired'),
	'Wi-Fi': _('Wi-Fi'),
	'Wired / unidentified': _('Wired / unidentified'),
	'History': _('History'),
	'No encryption': _('No encryption'),
	'Encrypted': _('Encrypted'),
	'Hardware acceleration': _('Hardware acceleration'),
	'NSS hardware acceleration': _('NSS hardware acceleration'),
	'Acceleration disabled': _('Acceleration disabled'),
	'ECM acceleration': _('ECM acceleration'),
	'SFE acceleration': _('SFE acceleration'),
	'Software flow offloading': _('Software flow offloading'),
	'LAN network': _('LAN network'),
	'Fake-IP network': _('Fake-IP network'),
	'External network': _('External network'),
	'LAN host': _('LAN host'),
	'Router itself': _('Router itself'),
	'Invalid import request': _('Invalid import request'),
	'Invalid backup JSON; missing the devices or settings field': _('Invalid backup JSON; missing the devices or settings field'),
	'Failed to write configuration': _('Failed to write configuration'),
	'Unknown action': _('Unknown action'),
	'Missing a valid MAC address': _('Missing a valid MAC address'),
	'Invalid MAC address format': _('Invalid MAC address format'),
	'Failed to save configuration': _('Failed to save configuration'),
	'Invalid request format': _('Invalid request format'),
	'Invalid request parameters': _('Invalid request parameters'),
	'At most 8 interfaces can be monitored': _('At most 8 interfaces can be monitored'),
	'Failed to save configuration; check for a read-only filesystem or permission problem': _('Failed to save configuration; check for a read-only filesystem or permission problem'),
	'Unable to start the system command': _('Unable to start the system command'),
	'Failed to write Device Gateway configuration': _('Failed to write Device Gateway configuration'),
	'Failed to write DHCP configuration': _('Failed to write DHCP configuration'),
	'Failed to synchronize Device Gateway rules; the original configuration was restored': _('Failed to synchronize Device Gateway rules; the original configuration was restored'),
	'Static IP binding removed; the device will use dynamic assignment again': _('Static IP binding removed; the device will use dynamic assignment again'),
	'Enter a valid IPv4 address (for example 192.168.1.100)': _('Enter a valid IPv4 address (for example 192.168.1.100)'),
	'The Device Gateway plugin is currently disabled. Enable it on the Device Gateway page before saving.': _('The Device Gateway plugin is currently disabled. Enable it on the Device Gateway page before saving.'),
	'The selected gateway preset does not exist; refresh and try again': _('The selected gateway preset does not exist; refresh and try again'),
	'Invalid DNS mode': _('Invalid DNS mode'),
	'Custom DNS cannot be empty; enter at least one IPv4 address': _('Custom DNS cannot be empty; enter at least one IPv4 address'),
	'This MAC belongs to a multi-MAC static lease; adjust it separately on the DHCP/DNS page': _('This MAC belongs to a multi-MAC static lease; adjust it separately on the DHCP/DNS page'),
	'No optical signal': _('No optical signal'),
	'Registered': _('Registered'),
	'Registering': _('Registering'),
	'Hostname must be a string': _('Hostname must be a string'),
	'Hostnames may only contain letters, digits and hyphens; Chinese characters, spaces and special characters are not allowed (may be left empty)': _('Hostnames may only contain letters, digits and hyphens; Chinese characters, spaces and special characters are not allowed (may be left empty)'),
	'Failed to reload dnsmasq; the original configuration has been restored': _('Failed to reload dnsmasq; the original configuration has been restored'),
	'Failed to update the existing system static lease': _('Failed to update the existing system static lease'),
	'Unable to create the Device Gateway rule': _('Unable to create the Device Gateway rule'),
	'Failed to save Device Gateway configuration': _('Failed to save Device Gateway configuration'),
	'Failed to synchronize rules; the original configuration was preserved': _('Failed to synchronize rules; the original configuration was preserved'),
	'Static IP configuration applied; it will take effect after the device reconnects or renews its lease': _('Static IP configuration applied; it will take effect after the device reconnects or renews its lease'),
	'This MAC belongs to a multi-MAC static lease; edit it on the DHCP/DNS page': _('This MAC belongs to a multi-MAC static lease; edit it on the DHCP/DNS page'),
	'Unable to create the DHCP static lease': _('Unable to create the DHCP static lease'),
	'Failed to reload dnsmasq; the original configuration was restored': _('Failed to reload dnsmasq; the original configuration was restored'),
	'Static IP saved and applied; it will take effect after the device reconnects or renews its lease': _('Static IP saved and applied; it will take effect after the device reconnects or renews its lease'),
	'The upgrade process stopped unexpectedly; check the log or upgrade using the SSH command instead': _('The upgrade process stopped unexpectedly; check the log or upgrade using the SSH command instead'),
	'Upgrade script /usr/libexec/maofan-upgrade.sh was not found': _('Upgrade script /usr/libexec/maofan-upgrade.sh was not found'),
	'An upgrade task is already running': _('An upgrade task is already running'),
	'Invalid target version format': _('Invalid target version format'),
	'Failed to start the background upgrade process': _('Failed to start the background upgrade process'),
	'Checking runtime environment and disk space…': _('Checking runtime environment and disk space…'),
	'Checking the official latest version…': _('Checking the official latest version…'),
	'Downloading the SHA256SUMS.txt checksum manifest…': _('Downloading the SHA256SUMS.txt checksum manifest…'),
	'Downloading the core data component (1/4)…': _('Downloading the core data component (1/4)…'),
	'Downloading the dashboard interface (2/4)…': _('Downloading the dashboard interface (2/4)…'),
	'Downloading the theme shell (3/4)…': _('Downloading the theme shell (3/4)…'),
	'Downloading the STUN probe tool (4/4)…': _('Downloading the STUN probe tool (4/4)…'),
	'Verifying package SHA-256 integrity…': _('Verifying package SHA-256 integrity…'),
	'Installing the package set in compatibility unpack mode': _('Installing the package set in compatibility unpack mode'),
	'Installing update packages with opkg…': _('Installing update packages with opkg…'),
	'curl, uclient-fetch, and wget are unavailable; cannot download the update packages': _('curl, uclient-fetch, and wget are unavailable; cannot download the update packages'),
	'Unable to obtain the official latest version; check the router Internet connection': _('Unable to obtain the official latest version; check the router Internet connection'),
	'The SHA256 checksum manifest is incomplete': _('The SHA256 checksum manifest is incomplete'),
	'Package SHA-256 verification failed; system files will not be overwritten': _('Package SHA-256 verification failed; system files will not be overwritten'),
	'No address or port translation was observed in this UDP probe': _('No address or port translation was observed in this UDP probe'),
	'Public IPv4 obtained; the server alternate address did not respond, so the NAT subtype cannot be determined': _('Public IPv4 obtained; the server alternate address did not respond, so the NAT subtype cannot be determined'),
	'NAT4 (symmetric): UDP public mappings differ for different destinations': _('NAT4 (symmetric): UDP public mappings differ for different destinations'),
	'NAT1 (full cone): mappings are consistent and any external host can initiate a return connection': _('NAT1 (full cone): mappings are consistent and any external host can initiate a return connection'),
	'NAT2 (restricted cone): mappings are consistent; the same IP can return traffic from another port': _('NAT2 (restricted cone): mappings are consistent; the same IP can return traffic from another port'),
	'NAT3 (port-restricted cone): mappings are consistent; only the original IP and port can return traffic': _('NAT3 (port-restricted cone): mappings are consistent; only the original IP and port can return traffic'),
	'Public IPv4 obtained; the server did not return the alternate address required for a complete probe': _('Public IPv4 obtained; the server did not return the alternate address required for a complete probe'),
	'Unable to fully determine the NAT type': _('Unable to fully determine the NAT type'),
	'Public IPv4 obtained, but the NAT subtype could not be determined': _('Public IPv4 obtained, but the NAT subtype could not be determined'),
	'STUN server has no usable IPv4 resolution': _('STUN server has no usable IPv4 resolution'),
	'Unable to bind the WAN egress UDP socket': _('Unable to bind the WAN egress UDP socket'),
	'The STUN server did not respond or returned an incompatible response': _('The STUN server did not respond or returned an incompatible response'),
	'The server did not return OTHER-ADDRESS/CHANGED-ADDRESS': _('The server did not return OTHER-ADDRESS/CHANGED-ADDRESS'),
	'The STUN alternate address did not respond': _('The STUN alternate address did not respond'),
	'Unable to create the filtering behavior probe socket': _('Unable to create the filtering behavior probe socket'),
	'Filtering probe handshake failed': _('Filtering probe handshake failed'),
	'Unable to create a UDP socket': _('Unable to create a UDP socket'),
	'Unable to bind the outbound IPv4 address': _('Unable to bind the outbound IPv4 address'),
	'Unable to bind the outbound network interface': _('Unable to bind the outbound network interface'),
	'The uplink interface has no usable IPv4 address': _('The uplink interface has no usable IPv4 address'),
	'The maofan-stun tool or ucode-mod-socket is missing; run the one-click installer to upgrade or click "Test NAT ↗"': _('The maofan-stun tool or ucode-mod-socket is missing; run the one-click installer to upgrade or click "Test NAT ↗"'),
	'The STUN probe process produced no output': _('The STUN probe process produced no output'),
	'Current period': _('Current period'),
	'This month': _('This month'),
	'Today': _('Today'),
	'Last 7 days': _('Last 7 days')
};

var BACKEND_PATTERNS = [
	{ re: /^Invalid interface name: (.+)$/, fmt: _('Invalid interface name: %s') },
	{ re: /^Invalid custom DNS address: (.+)$/, fmt: _('Invalid custom DNS address: %s') },
	{ re: /^IP (\S+) is already used by static lease "([^"]+)"$/, fmt: _('IP %s is already used by static lease "%s"') },
	{ re: /^IP (\S+) is already used by Device Gateway rule "([^"]+)"$/, fmt: _('IP %s is already used by Device Gateway rule "%s"') },
	{ re: /^STUN server (\S+) has no usable IPv4 resolution$/, fmt: _('STUN server %s has no usable IPv4 resolution') },
	{ re: /^Insufficient free router flash space \((\d+) KB available; at least 400 KB required\)$/, fmt: _('Insufficient free router flash space (%d KB available; at least 400 KB required)') },
	{ re: /^Insufficient temporary space in \/tmp \((\d+) KB available; at least 1024 KB required\)$/, fmt: _('Insufficient temporary space in /tmp (%d KB available; at least 1024 KB required)') },
	{ re: /^Failed to download SHA256SUMS\.txt \(release assets for (\S+) may still be building\)$/, fmt: _('Failed to download SHA256SUMS.txt (release assets for %s may still be building)') },
	{ re: /^Failed to download (\S+); toggle mirror acceleration or check the network and try again$/, fmt: _('Failed to download %s; toggle mirror acceleration or check the network and try again') },
	{ re: /^SHA256SUMS\.txt does not contain a checksum entry for (\S+); installation aborted$/, fmt: _('SHA256SUMS.txt does not contain a checksum entry for %s; installation aborted') },
	{ re: /^(\S+) archive verification failed$/, fmt: _('%s archive verification failed') },
	{ re: /^Failed to unpack (\S+)$/, fmt: _('Failed to unpack %s') },
	{ re: /^(\S+) is missing data\.tar\.gz$/, fmt: _('%s is missing data.tar.gz') },
	{ re: /^Failed to extract (\S+)$/, fmt: _('Failed to extract %s') },
	{ re: /^Successfully upgraded to (\S+); the page will refresh automatically$/, fmt: _('Successfully upgraded to %s; the page will refresh automatically') },
	{ re: /^Installing the (\S+) package set and refreshing caches…$/, fmt: _('Installing the %s package set and refreshing caches…') },
	{ re: /^Wi-Fi · (.+)$/, fmt: _('Wi-Fi · %s') },
	{ re: /^USB device (\S+)$/, fmt: _('USB device %s') }
];


function backendText(s) {
	if (typeof s !== 'string')
		return s;
	if (BACKEND_TEXT[s])
		return BACKEND_TEXT[s];
	for (var i = 0; i < BACKEND_PATTERNS.length; i++) {
		var m = s.match(BACKEND_PATTERNS[i].re);
		if (m)
			return BACKEND_PATTERNS[i].fmt.format.apply(BACKEND_PATTERNS[i].fmt, m.slice(1));
	}
	return s;
}

return baseclass.extend({
	public4: public4,
	ipStatus: ipStatus,
	uplink: uplink,
	delta: delta,
	cpu: cpu,
	mergeHistory: mergeHistory,
	rateParts: rateParts,
	rate: rate,
	bytes: bytes,
	compareVersion: compareVersion,
	summarizeWans: summarizeWans,
	pickActiveWan: pickActiveWan,
	backendText: backendText
});
