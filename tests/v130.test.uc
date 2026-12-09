'use strict';
import { canon_ip, format_display_ip } from '../packages/maofan-data/root/usr/share/maofan/iputil.uc';
import { resolve_wans } from '../packages/maofan-data/root/usr/share/maofan/wan.uc';

let passed = 0, failed = 0;
function eq(name, actual, expected) {
	if (actual === expected) {
		passed++;
	} else {
		failed++;
		warn(sprintf('FAIL [%s]: expected=%J actual=%J\n', name, expected, actual));
	}
}

// 1. #39 iputil fast-path tests
eq('ipv4 fast pass', canon_ip('192.168.1.10'), '192.168.1.10');
eq('ipv6 39-char fast pass', canon_ip('2001:0db8:0000:0000:0000:0000:0000:0001'), '2001:0db8:0000:0000:0000:0000:0000:0001');
eq('ipv6 uppercase 39-char normalizes lowercase', canon_ip('2001:0DB8:0000:0000:0000:0000:0000:0001'), '2001:0db8:0000:0000:0000:0000:0000:0001');
eq('ipv6 compressed expands cleanly', canon_ip('2001:db8::1'), '2001:0db8:0000:0000:0000:0000:0000:0001');
eq('ipv6 display compresses', format_display_ip('2001:0db8:0000:0000:0000:0000:0000:0001'), '2001:db8::1');

// 2. #37 USB tethering WAN auto-discovery when wired wan is DOWN
let dump_usb = [
	{ interface: 'loopback', up: true, device: 'lo', l3_device: 'lo', proto: 'static' },
	{
		interface: 'lan', up: true, device: 'br-lan', l3_device: 'br-lan', proto: 'static',
		'ipv4-address': [{ address: '192.168.1.1', mask: 24 }]
	},
	{
		interface: 'wan', up: false, device: 'eth1', l3_device: 'eth1', proto: 'dhcp', metric: 0
	},
	{
		interface: 'tethering', up: true, device: 'usb0', l3_device: 'usb0', proto: 'dhcp', metric: 20,
		'ipv4-address': [{ address: '172.20.10.2', mask: 28 }],
		route: [{ target: '0.0.0.0', mask: 0, nexthop: '172.20.10.1' }]
	}
];
let fw_zones = [
	{ name: 'lan', network: ['lan'] },
	{ name: 'wan', network: ['wan', 'wan6'] }
];

let res_auto = resolve_wans('auto', dump_usb, fw_zones);
eq('usb auto primary is tethering', res_auto.primary?.name, 'tethering');
eq('usb auto primary is up', res_auto.primary?.up, true);
eq('usb auto any_up true', res_auto.any_up, true);
eq('usb auto role wan', res_auto.role, 'wan');

// Legacy default option wan 'wan' should also seamlessly fall back when wan is down and tethering is up
let res_legacy = resolve_wans('wan', dump_usb, fw_zones);
eq('usb legacy primary is tethering', res_legacy.primary?.name, 'tethering');
eq('usb legacy any_up true', res_legacy.any_up, true);

// When wired wan comes back UP with lower metric, wan becomes primary again
let dump_both_up = [
	dump_usb[0],
	dump_usb[1],
	{
		interface: 'wan', up: true, device: 'eth1', l3_device: 'eth1', proto: 'dhcp', metric: 10,
		'ipv4-address': [{ address: '198.51.100.2', mask: 24 }],
		route: [{ target: '0.0.0.0', mask: 0, nexthop: '198.51.100.1' }]
	},
	dump_usb[3]
];
let res_both = resolve_wans('auto', dump_both_up, fw_zones);
eq('both up prefers lower metric wan', res_both.primary?.name, 'wan');
eq('both up reports 2 wans', length(res_both.wans), 2);

print(sprintf('v130.test.uc: %d passed, %d failed\n', passed, failed));
exit(failed ? 1 : 0);
