'use strict';
import * as fs from 'fs';
import { cursor } from 'uci';

const ALLOWED_ICONS = {
	phone: true,
	laptop: true,
	desktop: true,
	tablet: true,
	tv: true,
	nas: true,
	speaker: true,
	game: true,
	camera: true,
	printer: true,
	ac: true,
	docker: true,
	iot: true,
	router: true,
	devices: true
};

const ALLOWED_ACCESS = {
	wired: true,
	wifi: true,
	'2.4g': true,
	'5g': true
};

const SCHEMA = 'maofan-backup-v1';
const MAX_REQUEST = 262144;

function reject(message) {
	print({ ok: false, error: message }, '\n');
	exit(0);
}

let action = ARGV[0] ?? 'export';
let cfg = cursor();

function utf8_truncate(s, max_chars) {
	if (type(s) != 'string' || !length(s))
		return '';
	let len = length(s);
	let i = 0, chars = 0;
	while (i < len && chars < max_chars) {
		let b = ord(s, i);
		let step = (b & 0x80) == 0 ? 1 : ((b & 0xE0) == 0xC0 ? 2 : ((b & 0xF0) == 0xE0 ? 3 : ((b & 0xF8) == 0xF0 ? 4 : 1)));
		if (i + step > len)
			break;
		i += step;
		chars++;
	}
	return substr(s, 0, i);
}

function read_stdin_all(max_bytes) {
	if (!fs.stdin || fs.stdin.isatty())
		return '';
	let out = '';
	while (length(out) < max_bytes) {
		let chunk = fs.stdin.read(min(16384, max_bytes - length(out)));
		if (chunk == null) {
			if (fs.error() == 'Interrupted system call')
				continue;
			break;
		}
		if (!length(chunk))
			break;
		out += chunk;
	}
	return out;
}

// Validate the whole list before updating UCI. Invalid entries must not disappear
// behind a successful restore count, including on export from a hand-edited file.
function validate_devices(devices) {
	let seen = {};
	for (let i = 0; i < length(devices); i++) {
		let item = devices[i];
		let prefix = '第 ' + (i + 1) + ' 条设备记录';
		if (type(item) != 'object' || type(item.mac) != 'string')
			reject(prefix + '缺少 MAC 地址');
		let mac = lc(trim(item.mac));
		if (!match(mac, /^([0-9a-f]{2}:){5}[0-9a-f]{2}$/) || seen[mac])
			reject(prefix + '的 MAC 地址无效或重复');
		seen[mac] = true;
		item.mac = mac;
		for (let field in ['name', 'icon', 'access']) {
			if (item[field] != null && type(item[field]) != 'string')
				reject(prefix + '字段格式错误');
		}
		let name = trim(item.name ?? '');
		let icon = lc(trim(item.icon ?? ''));
		let access = lc(trim(item.access ?? ''));
		if (match(name, /[[:cntrl:]]/) || name != utf8_truncate(name, 48) ||
		    (length(icon) && !ALLOWED_ICONS[icon]) ||
		    (length(access) && !ALLOWED_ACCESS[access]) ||
		    (!length(name) && !length(icon) && !length(access)))
			reject(prefix + '的名称、图标或接入方式无效');
		if (length(name)) item.name = name; else delete item.name;
		if (length(icon)) item.icon = icon; else delete item.icon;
		if (length(access)) item.access = access; else delete item.access;
	}
}

function validate_settings(st) {
	if (('nav_layout' in st && !(st.nav_layout in ['top', 'side'])) ||
	    ('temp_layout' in st && !(st.temp_layout in ['stack', 'grid'])) ||
	    ('wallpaper_mode' in st && !(st.wallpaper_mode in ['bing', 'local', 'gradient', 'custom'])) ||
	    ('update_check' in st && type(st.update_check) != 'bool'))
		reject('备份中的主题设置无效');
	if ('brand_title' in st && (type(st.brand_title) != 'string' ||
	    match(st.brand_title, /[[:cntrl:]<>]/) || st.brand_title != utf8_truncate(st.brand_title, 48)))
		reject('备份中的品牌标题无效或超过 48 个字符');
	if ('rate_device' in st && (type(st.rate_device) != 'string' ||
	    !match(st.rate_device, /^[A-Za-z0-9_.:-]{0,32}$/) || st.rate_device in ['.', '..']))
		reject('备份中的共享速率接口无效');
	if ('wan' in st) {
		if (type(st.wan) != 'string')
			reject('备份中的监控接口无效');
		let names = [];
		for (let p in split(st.wan, /[ \t\r\n,]+/)) {
			if (!length(p) || p in names)
				continue;
			if (!match(p, /^[A-Za-z0-9_-]{1,32}$/))
				reject('备份中的监控接口无效');
			push(names, p);
		}
		if (length(names) > 8)
			reject('备份中的监控接口超过 8 个');
		st.wan = length(names) ? join(',', names) : 'auto';
	}
}

function read_settings() {
	let nav_layout = lc(trim('' + (cfg.get('maofan', 'main', 'nav_layout') ?? 'side')));
	let temp_layout = lc(trim('' + (cfg.get('maofan', 'main', 'temp_layout') ?? 'grid')));
	let wallpaper_mode = lc(trim('' + (cfg.get('maofan', 'main', 'wallpaper_mode') ?? 'bing')));
	let wan = trim('' + (cfg.get('maofan', 'main', 'wan') ?? 'auto'));
	let brand_title = trim('' + (cfg.get('maofan', 'main', 'brand_title') ?? ''));
	let update_check = (cfg.get('maofan', 'main', 'update_check') ?? '1') != '0';
	return {
		wan: length(wan) ? wan : 'auto',
		rate_device: cfg.get('maofan', 'main', 'rate_device') ?? '',
		nav_layout: nav_layout == 'top' ? 'top' : 'side',
		temp_layout: temp_layout == 'stack' ? 'stack' : 'grid',
		brand_title,
		wallpaper_mode: wallpaper_mode in ['local', 'gradient', 'custom'] ? wallpaper_mode : 'bing',
		update_check
	};
}

if (action == 'export') {
	let devices = [];
	cfg.foreach('maofan', 'device', (s) => {
		if (s.name || s.icon || s.access)
			push(devices, { mac: s.mac, name: s.name, icon: s.icon, access: s.access });
	});
	validate_devices(devices);
	sort(devices, (a, b) => a.mac < b.mac ? -1 : (a.mac > b.mac ? 1 : 0));

	let backup = {
		schema: SCHEMA,
		exported_at: time(),
		settings: read_settings(),
		devices
	};
	validate_settings(backup.settings);
	// The RPC sends the JSON as a string, including its escaped quotes.
	if (length(sprintf('%J', { payload: sprintf('%J', backup) })) > MAX_REQUEST)
		reject('备份数据超出导入请求上限（256 KiB），未生成备份');
	backup.ok = true;
	print(backup, '\n');
	exit(0);
}

if (action == 'import') {
	let req = null;
	try {
		let raw = read_stdin_all(MAX_REQUEST + 1);
		if (length(raw) > MAX_REQUEST)
			reject('导入请求超过 256 KiB，未写入配置');
		if (raw && length(trim(raw)))
			req = json(raw);
	} catch (e) {}

	if (type(req) != 'object') {
		print({ ok: false, error: '无效的导入请求' }, '\n');
		exit(0);
	}

	let data = null;
	if (type(req.payload) == 'string') {
		try { data = json(req.payload); } catch (e) {}
	} else if (type(req.payload) == 'object') {
		data = req.payload;
	} else if (type(req.devices) == 'array' || type(req.settings) == 'object') {
		data = req;
	}

	if (type(data) != 'object' || data.schema !== SCHEMA)
		reject('缺少备份版本或版本不受支持（需要 ' + SCHEMA + '）');
	if (('devices' in data && type(data.devices) != 'array') ||
	    ('settings' in data && type(data.settings) != 'object') ||
	    !('devices' in data || 'settings' in data))
		reject('备份 JSON 中的 devices 或 settings 格式不正确');
	validate_devices(data.devices ?? []);

	let imported_devices = 0;
	let updated_settings = false;
	let need_collector_restart = false;
	let wan_changed = false;

	if (type(data.settings) == 'object') {
		let st = data.settings;
		validate_settings(st);
		let prev = read_settings();
		wan_changed = ('wan' in st && st.wan != prev.wan);
		need_collector_restart = wan_changed ||
			('rate_device' in st && st.rate_device != prev.rate_device) ||
			('wallpaper_mode' in st && st.wallpaper_mode != prev.wallpaper_mode);
		if (!cfg.get('maofan', 'main') && !cfg.set('maofan', 'main', 'main'))
			reject('无法创建主题设置');
		for (let field in ['wan', 'rate_device', 'nav_layout', 'temp_layout', 'brand_title', 'wallpaper_mode', 'update_check']) {
			if (!(field in st))
				continue;
			let value = field == 'update_check' ? (st[field] ? '1' : '0') : st[field];
			if (field in ['brand_title', 'rate_device'] && !length(value))
				cfg.delete('maofan', 'main', field);
			else if (!cfg.set('maofan', 'main', field, value))
				reject('无法写入主题设置 ' + field);
			updated_settings = true;
		}
	}

	if (type(data.devices) == 'array') {
		for (let item in data.devices) {
			let sid = 'd_' + replace(item.mac, /:/g, '');
			if (!cfg.set('maofan', sid, 'device'))
				reject('无法创建设备记录 ' + item.mac);
			for (let field in ['mac', 'name', 'icon', 'access']) {
				if (!(field in item))
					cfg.delete('maofan', sid, field);
				else if (!cfg.set('maofan', sid, field, item[field]))
					reject('无法写入设备记录 ' + item.mac);
			}

			imported_devices++;
		}
	}

	if (!cfg.commit('maofan')) {
		print({ ok: false, error: '写入配置失败' }, '\n');
		exit(0);
	}

	if (wan_changed) {
		try { fs.unlink('/tmp/maofan-nat.json'); } catch (e) {}
	}
	if (need_collector_restart)
		system('/bin/sh -c \'(/etc/init.d/maofan-collector restart >/dev/null 2>&1) </dev/null >/dev/null 2>&1 &\'');

	print({
		ok: true,
		imported_devices,
		updated_settings,
		settings: updated_settings ? read_settings() : null
	}, '\n');
	exit(0);
}

print({ ok: false, error: '未知操作' }, '\n');
