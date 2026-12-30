import assert from 'node:assert/strict';
import fs from 'node:fs';
import test from 'node:test';

const source = fs.readFileSync(new URL('../packages/luci-app-maofan/htdocs/luci-static/resources/view/maofan/overview.js', import.meta.url), 'utf8');
const acl = JSON.parse(fs.readFileSync(new URL('../packages/luci-app-maofan/root/usr/share/rpcd/acl.d/luci-app-maofan.json', import.meta.url), 'utf8'));
const view = new Function('view', 'rpc', 'ui', 'dashboard', 'L', 'E', '_', source);
const E = (tag, attrs, children) => ({ tag, attrs, children });
const admin = children => ({ children: { admin: { satisfied: true, children } } });
const rebootMenu = admin({ system: { satisfied: true, children: { reboot: { satisfied: true } } } });

async function mount({ tree = rebootMenu, canWrite = true, nat = true, reboot = true, changes = {}, result = 0, confirm = true } = {}) {
	const state = { calls: 0, reconnects: 0 };
	const rpc = { declare: spec => async (...args) => {
		switch (spec.method) {
		case 'access':
			assert.deepEqual(spec.params, ['scope', 'object', 'function']);
			assert.equal(args[0], 'ubus');
			if (args[1] === 'system' && args[2] === 'reboot') return reboot;
			if (args[1] === 'maofan' && args[2] === 'nat_start') return nat;
			throw Error('Unexpected access check');
		case 'changes':
			assert.equal(spec.reject, true);
			if (changes instanceof Error) throw changes;
			return changes;
		case 'reboot':
			assert.equal(spec.reject, true);
			state.calls++;
			if (result instanceof Error) throw result;
			return result;
		}
		throw Error('Unexpected RPC: ' + spec.method);
	} };
	const ui = {
		menu: { load: async () => tree },
		showModal(title, rows) {
			state.warning = rows.some(row => row?.attrs?.class?.includes('warning'));
			rows.at(-1).children[confirm ? 1 : 0].attrs.click();
		},
		hideModal() {},
		awaitReconnect() { state.reconnects++; }
	};
	const L = { hasViewPermission: () => canWrite, resolveDefault: (p, fallback) => p.catch(() => fallback), url: path => '/' + path };
	const page = view({ extend: x => x }, rpc, ui, { mount(root, api) { state.api = api; } }, L, E, s => ({ format: n => s.replace('%d', n) }));
	page.render(await page.load());
	return state;
}

test('honor the menu, view, NAT and reboot permissions independently', async () => {
	assert.deepEqual(acl['luci-app-maofan'].read.ubus.session, ['access']);
	const anonymous = await mount({ tree: null, canWrite: null, nat: false, reboot: false });
	assert.equal(anonymous.api.writable, false);
	assert.equal(anonymous.api.nat, null);
	assert.equal(anonymous.api.reboot, null);
	const independent = await mount({ canWrite: false, nat: true, reboot: false });
	assert.equal(independent.api.writable, false);
	assert.equal(typeof independent.api.nat, 'function');
	assert.equal(independent.api.reboot, null);
	const rebootOnly = await mount({ canWrite: false, nat: false, reboot: true });
	assert.equal(rebootOnly.api.nat, null);
	assert.equal(typeof rebootOnly.api.reboot, 'function');
	const readonlyMenu = admin({ system: { satisfied: true, children: { reboot: { satisfied: true, readonly: true } } } });
	assert.equal((await mount({ tree: readonlyMenu })).api.reboot, null);
	const tree = admin({
		status: { satisfied: true, children: { syslog: { satisfied: true } } },
		network: { satisfied: false, children: { dhcp: { satisfied: true } } }
	});
	const { api } = await mount({ tree, canWrite: false, nat: false });
	assert.equal(api.writable, false);
	assert.equal(api.nat, null);
	assert.equal(api.reboot, null);
	assert.equal(api.dhcpUrl, null);
	assert.equal(api.urls.syslog, '/admin/status/syslog');
	assert.equal(api.urls.software, null);
	assert.equal((await mount({ reboot: false })).api.reboot, null);
	assert.equal((await mount({ tree: null })).api.urls.network, null);
});

test('check pending changes before reboot and reconnect only on success', async () => {
	const cancelled = await mount({ changes: { network: [['set']] }, confirm: false });
	assert.equal(await cancelled.api.reboot(), false);
	assert.equal(cancelled.warning, true);
	assert.equal(cancelled.calls, 0);
	for (const result of [0, { result: 0 }]) {
		const ok = await mount({ result });
		assert.equal(await ok.api.reboot(), true);
		assert.equal(ok.warning, false);
		assert.equal(ok.reconnects, 1);
	}
	for (const result of [6, { result: 1 }, new Error('denied')]) {
		const failed = await mount({ result });
		await assert.rejects(failed.api.reboot(), /code [16]|denied/);
		assert.equal(failed.reconnects, 0);
	}
	const unavailable = await mount({ changes: new Error('uci unavailable') });
	await assert.rejects(unavailable.api.reboot(), /uci unavailable/);
	assert.equal(unavailable.calls, 0);
});
