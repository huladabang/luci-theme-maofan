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

let action = ARGV[0] ?? 'export';
let cfg = cursor();

if (action == 'export') {
	let nav_layout = lc(trim('' + (cfg.get('maofan', 'main', 'nav_layout') ?? 'side')));
	let temp_layout = lc(trim('' + (cfg.get('maofan', 'main', 'temp_layout') ?? 'grid')));
	let wallpaper_mode = lc(trim('' + (cfg.get('maofan', 'main', 'wallpaper_mode') ?? 'bing')));
	let wan = trim('' + (cfg.get('maofan', 'main', 'wan') ?? 'auto'));
	let brand_title = trim('' + (cfg.get('maofan', 'main', 'brand_title') ?? ''));
	let update_check = (cfg.get('maofan', 'main', 'update_check') ?? '1') != '0';

	let devices = [];
	cfg.foreach('maofan', 'device', (s) => {
		if (type(s.mac) != 'string')
			return;
		let mac = lc(trim(s.mac));
		if (!match(mac, /^([0-9a-f]{2}:){5}[0-9a-f]{2}$/))
			return;
		let item = { mac };
		if (type(s.name) == 'string' && length(trim(s.name)))
			item.name = trim(s.name);
		if (type(s.icon) == 'string' && ALLOWED_ICONS[lc(trim(s.icon))])
			item.icon = lc(trim(s.icon));
		if (type(s.access) == 'string' && ALLOWED_ACCESS[lc(trim(s.access))])
			item.access = lc(trim(s.access));
		if (item.name || item.icon || item.access)
			push(devices, item);
	});
	sort(devices, (a, b) => a.mac < b.mac ? -1 : (a.mac > b.mac ? 1 : 0));

	print({
		ok: true,
		schema: 'maofan-backup-v1',
		exported_at: time(),
		settings: {
			wan: length(wan) ? wan : 'auto',
			nav_layout: nav_layout == 'top' ? 'top' : 'side',
			temp_layout: temp_layout == 'stack' ? 'stack' : 'grid',
			brand_title,
			wallpaper_mode: (wallpaper_mode == 'local' || wallpaper_mode == 'gradient') ? wallpaper_mode : 'bing',
			update_check
		},
		devices
	}, '\n');
	exit(0);
}

if (action == 'import') {
	let req = null;
	try {
		if (fs.stdin && !fs.stdin.isatty()) {
			let raw = fs.stdin.read(65536);
			if (raw && length(trim(raw)))
				req = json(raw);
		}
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

	if (type(data) != 'object' || (type(data.devices) != 'array' && type(data.settings) != 'object')) {
		print({ ok: false, error: '备份 JSON 格式不正确，缺少 devices 或 settings 字段' }, '\n');
		exit(0);
	}

	let imported_devices = 0;
	let updated_settings = false;
	let need_collector_restart = false;

	if (type(data.settings) == 'object') {
		let st = data.settings;
		let prev_wan = trim('' + (cfg.get('maofan', 'main', 'wan') ?? 'auto'));
		let prev_wp = lc(trim('' + (cfg.get('maofan', 'main', 'wallpaper_mode') ?? 'bing')));

		if (type(st.wan) == 'string') {
			let w = trim(replace(st.wan, /[[:cntrl:]]/g, ''));
			if (!length(w)) w = 'auto';
			if (w == 'auto' || match(w, /^[A-Za-z0-9_.-]+(,[A-Za-z0-9_.-]+)*$/)) {
				cfg.set('maofan', 'main', 'wan', w);
				if (w != prev_wan) need_collector_restart = true;
				updated_settings = true;
			}
		}
		if (st.nav_layout == 'top' || st.nav_layout == 'side') {
			cfg.set('maofan', 'main', 'nav_layout', st.nav_layout);
			updated_settings = true;
		}
		if (st.temp_layout == 'stack' || st.temp_layout == 'grid') {
			cfg.set('maofan', 'main', 'temp_layout', st.temp_layout);
			updated_settings = true;
		}
		if (type(st.brand_title) == 'string') {
			let bt = trim(replace(st.brand_title, /[[:cntrl:]]/g, ''));
			if (length(bt) > 32) bt = substr(bt, 0, 32);
			if (length(bt)) cfg.set('maofan', 'main', 'brand_title', bt);
			else cfg.delete('maofan', 'main', 'brand_title');
			updated_settings = true;
		}
		if (st.wallpaper_mode == 'bing' || st.wallpaper_mode == 'local' || st.wallpaper_mode == 'gradient') {
			cfg.set('maofan', 'main', 'wallpaper_mode', st.wallpaper_mode);
			if (st.wallpaper_mode != prev_wp) need_collector_restart = true;
			updated_settings = true;
		}
		if (type(st.update_check) == 'bool') {
			cfg.set('maofan', 'main', 'update_check', st.update_check ? '1' : '0');
			updated_settings = true;
		}
	}

	if (type(data.devices) == 'array') {
		let count = 0;
		for (let item in data.devices) {
			if (count >= 256)
				break;
			if (type(item) != 'object' || type(item.mac) != 'string')
				continue;
			let mac = lc(trim(item.mac));
			if (!match(mac, /^([0-9a-f]{2}:){5}[0-9a-f]{2}$/))
				continue;
			let name = type(item.name) == 'string' ? trim(replace(item.name, /[[:cntrl:]]/g, '')) : '';
			if (length(name) > 48)
				name = substr(name, 0, 48);
			let icon = type(item.icon) == 'string' ? lc(trim(item.icon)) : '';
			if (!ALLOWED_ICONS[icon])
				icon = '';
			let access = type(item.access) == 'string' ? lc(trim(item.access)) : '';
			if (!ALLOWED_ACCESS[access])
				access = '';
			if (!length(name) && !length(icon) && !length(access))
				continue;

			let sid = 'd_' + replace(mac, /:/g, '');
			cfg.set('maofan', sid, 'device');
			cfg.set('maofan', sid, 'mac', mac);
			if (length(name)) cfg.set('maofan', sid, 'name', name);
			else cfg.delete('maofan', sid, 'name');
			if (length(icon)) cfg.set('maofan', sid, 'icon', icon);
			else cfg.delete('maofan', sid, 'icon');
			if (length(access)) cfg.set('maofan', sid, 'access', access);
			else cfg.delete('maofan', sid, 'access');

			imported_devices++;
			count++;
		}
	}

	if (!cfg.commit('maofan')) {
		print({ ok: false, error: '写入配置失败' }, '\n');
		exit(0);
	}

	if (need_collector_restart)
		system('/etc/init.d/maofan-collector restart >/dev/null 2>&1 &');

	print({
		ok: true,
		imported_devices,
		updated_settings
	}, '\n');
	exit(0);
}

print({ ok: false, error: '未知操作' }, '\n');
