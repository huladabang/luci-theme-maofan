'use strict';

// Lean LuCI has no modern view/rpc/baseclass loader. This bridge supplies only
// the APIs used by the shared dashboard and forwards RPC through LuCI auth.
(function() {
	var mount = document.getElementById('maofan-view');
	if (!mount)
		return;

	var rpcUrl = mount.getAttribute('data-rpc-url') || '/cgi-bin/luci/admin/maofan/rpc';
	var baseUrl = (mount.getAttribute('data-base-url') || '/cgi-bin/luci').replace(/\/+$/, '');
	var resourceUrl = (mount.getAttribute('data-resource-url') || '/luci-static/resources').replace(/\/+$/, '');
	var modal = null;

	// Shared modules pass strings, arrays and DOM nodes in arbitrary order.
	function append(parent, value) {
		if (value == null || value === false)
			return;
		if (Array.isArray(value)) {
			value.forEach(function(item) { append(parent, item); });
		} else if (value.nodeType) {
			parent.appendChild(value);
		} else {
			parent.appendChild(document.createTextNode(String(value)));
		}
	}

	// LuCI's E() helper is used by the shared dashboard module.
	function E(tag, attrs, children) {
		var node = document.createElement(tag);
		Object.keys(attrs || {}).forEach(function(name) {
			var value = attrs[name];
			if (value == null || value === false)
				return;
			if (typeof value === 'function') {
				// LuCI's E() accepts both "click" and legacy "onclick" property names.
				node.addEventListener(name.indexOf('on') === 0 ? name.slice(2) : name, value);
			} else if (name === 'class') {
				node.className = value;
			} else if (name === 'for') {
				node.htmlFor = value;
			} else if (name === 'text') {
				node.textContent = value;
			} else if (value === true) {
				node.setAttribute(name, '');
			} else {
				node.setAttribute(name, String(value));
			}
		});
		append(node, children);
		return node;
	}

	var baseclass = {
		extend: function(proto) {
			return proto || {};
		}
	};

	function request(spec, args) {
		// rpc.declare() metadata becomes a positional function in the bundle.
		var params = {};
		(spec.params || []).forEach(function(name, index) {
			if (index < args.length)
				params[name] = args[index];
		});

		return fetch(rpcUrl, {
			method: 'POST',
			credentials: 'same-origin',
			headers: {
				'Content-Type': 'application/json',
				'X-Requested-With': 'XMLHttpRequest'
			},
			body: JSON.stringify({
				object: spec.object,
				method: spec.method,
				params: params
			})
		}).then(function(response) {
			var contentType = (response.headers.get('content-type') || '').toLowerCase();
			return response.text().then(function(body) {
				var data;
				try {
					data = JSON.parse(body || '{}');
				} catch (e) {
					// LuCI returns its login or error page as HTML when sessions fail.
					if (contentType.indexOf('text/html') !== -1 || /^\s*<!doctype html|<html[\s>]/i.test(body)) {
						if (body.indexOf('luci_username') !== -1 || body.indexOf('mf-login-form') !== -1)
							throw new Error('登录状态已失效，请刷新页面重新登录');
						throw new Error('仪表盘接口返回了 HTML 错误页（HTTP ' + response.status + '）');
					}
					throw new Error('仪表盘接口返回了非 JSON 响应（HTTP ' + response.status + '）');
				}
				if (!response.ok || data.error || !data.ok)
					throw new Error(data.error || ('请求失败（HTTP ' + response.status + '）'));
				return data.result;
			});
		});
	}

	var rpc = {
		declare: function(spec) {
			return function() {
				return request(spec, arguments);
			};
		}
	};

	var view = {
		extend: function(proto) {
			return proto || {};
		}
	};

	var L = {
		env: {
			requestpath: window.location.pathname.split('/').filter(Boolean),
			dispatchpath: window.location.pathname.split('/').filter(Boolean)
		},
		url: function() {
			var parts = [];
			for (var i = 0; i < arguments.length; i++) {
				var part = String(arguments[i] == null ? '' : arguments[i]).replace(/^\/+|\/+$/g, '');
				if (part)
					parts.push(part);
			}
			return baseUrl + (parts.length ? '/' + parts.join('/') : '');
		},
		resource: function() {
			return resourceUrl;
		},
		bind: function(fn, self) {
			return fn.bind(self);
		}
	};

	function menuTreeFromDom() {
		// The server-rendered menu is the source of truth for firmware route names.
		var tree = { children: {} };
		document.querySelectorAll('#topmenu a[href]').forEach(function(link) {
			var url = new URL(link.getAttribute('href'), window.location.href);
			var path = url.pathname;
			var prefix = baseUrl + '/';
			var offset = path.indexOf(prefix);
			if (offset < 0)
				return;

			var node = tree;
			path.slice(offset + prefix.length).split('/').forEach(function(name) {
				if (!name)
					return;
				node.children[name] = node.children[name] || { children: {} };
				node = node.children[name];
			});
		});
		return tree;
	}

	function injectModalStyle() {
		if (document.getElementById('maofan-lean-modal-style'))
			return;
		var style = E('style', { id: 'maofan-lean-modal-style' });
		style.textContent =
			'.mf-compat-modal{position:fixed;inset:0;z-index:10000;display:flex;align-items:center;justify-content:center;' +
			'padding:24px;background:rgba(15,23,42,.46);backdrop-filter:blur(4px)}' +
			'.mf-compat-modal-card{width:min(460px,100%);padding:24px;border-radius:18px;background:var(--mf-card,#fff);' +
			'color:var(--mf-ink,#1f2328);box-shadow:0 24px 64px rgba(15,23,42,.24)}' +
			'.mf-compat-modal-card h3{margin:0 0 12px}.mf-compat-modal-card .right{display:flex;justify-content:flex-end;gap:8px;margin-top:18px}';
		document.head.appendChild(style);
	}

	function showModal(title, children) {
		// Confirmations only need one modal; destructive actions stay opt-in.
		injectModalStyle();
		if (modal)
			modal.remove();
		modal = E('div', { 'class': 'mf-compat-modal', role: 'dialog', 'aria-modal': 'true' }, [
			E('div', { 'class': 'mf-compat-modal-card' }, [
				E('h3', {}, title),
				children
			])
		]);
		document.body.appendChild(modal);
		var focusable = modal.querySelector('button, input, select, textarea');
		if (focusable)
			focusable.focus();
	}

	function hideModal() {
		if (!modal)
			return;
		modal.remove();
		modal = null;
	}

	function awaitReconnect() {
		// Reboot uses a delayed probe to avoid reloading while uhttpd is still down.
		return new Promise(function(resolve) {
			var overlay = E('div', { 'class': 'mf-compat-modal' }, [
				E('div', { 'class': 'mf-compat-modal-card', role: 'status' },
					E('h3', {}, '路由器正在重启，连接恢复后将自动返回仪表盘。'))
			]);
			document.body.appendChild(overlay);

			setTimeout(function check() {
				fetch(window.location.href, { cache: 'no-store', credentials: 'same-origin' })
					.then(function(response) {
						if (!response.ok)
							throw new Error('Router is still starting');
						window.location.reload();
						resolve();
					})
					.catch(function() {
						setTimeout(check, 2500);
					});
			}, 6000);
		});
	}

	var ui = {
		menu: {
			load: function() {
				return Promise.resolve(menuTreeFromDom());
			}
		},
		showModal: showModal,
		hideModal: hideModal,
		awaitReconnect: awaitReconnect
	};

	function loadModule(path, dependencies, values) {
		// Static same-origin modules still contain LuCI's loader prologue. Fetching
		// them as functions keeps the upstream bundle untouched on ucode builds.
		return fetch(resourceUrl + path, { credentials: 'same-origin' })
			.then(function(response) {
				if (!response.ok)
					throw new Error('无法加载仪表盘模块：' + path);
				return response.text();
			})
			.then(function(source) {
				var factory = Function.apply(null, dependencies.concat(source));
				return factory.apply(null, values);
			});
	}

	function showError(error) {
		mount.replaceChildren(E('div', {
			'class': 'alert-message warning',
			role: 'alert'
		}, [
			E('h4', {}, 'MaoFan 仪表盘加载失败'),
			E('p', {}, error && error.message ? error.message : '请刷新页面重试。'),
			E('button', {
				'type': 'button',
				'class': 'btn cbi-button-apply',
				'click': function() { window.location.reload(); }
			}, '重新加载')
		]));
	}

	// Dependencies follow the explicit order of the upstream require statements.
	var corePromise = loadModule('/maofan/core.js', ['baseclass'], [baseclass]);
	var overlaysPromise = corePromise.then(function(core) {
		return loadModule('/maofan/overlays.js', ['baseclass', 'core'], [baseclass, core]);
	});
	var dashboardPromise = Promise.all([corePromise, overlaysPromise]).then(function(modules) {
		return loadModule('/maofan/dashboard.js',
			['baseclass', 'core', 'overlays', 'L'],
			[baseclass, modules[0], modules[1], L]);
	});
	var overviewPromise = dashboardPromise.then(function(dashboard) {
		return loadModule('/view/maofan/overview.js',
			['view', 'rpc', 'ui', 'dashboard', 'E', 'L'],
			[view, rpc, ui, dashboard, E, L]);
	});

	overviewPromise
		.then(function(overview) {
			return Promise.resolve(overview.load ? overview.load() : null)
				.then(function(menuTree) {
					mount.replaceChildren(overview.render(menuTree));
				});
		})
		.catch(showError);
})();
