module("luci.controller.maofan", package.seeall)

local http = require "luci.http"
local util = require "luci.util"
local dispatcher = require "luci.dispatcher"

local jsonc_ok, jsonc = pcall(require, "luci.jsonc")
if not jsonc_ok then
	local json_ok, legacy_json = pcall(require, "luci.json")
	jsonc = json_ok and legacy_json or nil
end

-- Mirror only the RPC methods used by the shared ucode-era dashboard bundle.
local methods = {
	maofan = {
		snapshot = true,
		connections = true,
		device_save = true,
		static_ip_get = true,
		static_ip_save = true,
		settings_save = true,
		config_export = true,
		config_import = true,
		upgrade_start = true,
		upgrade_status = true,
		nat_start = true
	},
	system = {
		reboot = true
	}
}

function index()
	-- Use a namespaced route so forks with their own dashboard remain untouched.
	local overview = entry({"admin", "maofan", "overview"}, template("maofan/lean"), _("MaoFan"), 1)
	overview.leaf = true
	overview.acl_depends = { "luci-app-maofan" }

	-- Legacy Lua LuCI rejects child routes without a registered parent node.
	local parent = entry({"admin", "maofan"}, alias("admin", "maofan", "overview"), nil, 99)
	parent.acl_depends = { "luci-app-maofan" }

	local rpc = entry({"admin", "maofan", "rpc"}, call("rpc"), nil, 99)
	rpc.leaf = true
	rpc.acl_depends = { "luci-app-maofan" }
end

local function getenv(...)
	for index = 1, select("#", ...) do
		local name = select(index, ...)
		local value = http.getenv(name)
		if value and value ~= "" then
			return value
		end
	end
end

local function parse_json(body)
	if jsonc and type(jsonc.parse) == "function" then
		return jsonc.parse(body)
	end
	if jsonc and type(jsonc.decode) == "function" then
		return jsonc.decode(body)
	end
end

local function write_json(payload)
	if type(http.write_json) == "function" then
		return http.write_json(payload)
	end

	-- Older Lean snapshots may not expose luci.http.write_json().
	if util.serialize_json then
		http.write(util.serialize_json(payload))
	else
		http.write("{}")
	end
end

local function deny(status, message)
	http.status(status, message)
	http.header("Cache-Control", "no-store")
	http.prepare_content("application/json")
	return write_json({ error = message })
end

function rpc()
	-- The dashboard exposes router-wide actions and therefore stays root-only.
	if (dispatcher.context or {}).authuser ~= "root" then
		return deny(403, "Root access required")
	end

	local request_method = getenv("REQUEST_METHOD") or "GET"
	local content_type = string.lower(getenv("CONTENT_TYPE", "HTTP_CONTENT_TYPE") or "")

	-- A JSON content type forces a CORS preflight for cross-site requests.
	if request_method ~= "POST" then
		return deny(405, "POST required")
	end
	if not content_type:find("application/json", 1, true) then
		return deny(415, "JSON content type required")
	end

	local request = parse_json(http.content() or "")
	if type(request) ~= "table" or type(request.object) ~= "string"
		or type(request.method) ~= "string" then
		return deny(400, "Invalid request")
	end

	local allowed = methods[request.object]
	if not allowed or not allowed[request.method] then
		return deny(403, "RPC method denied")
	end

	local params = request.params
	if params == nil then
		params = {}
	elseif type(params) ~= "table" then
		return deny(400, "Invalid parameters")
	end

	-- Reuse the already authenticated LuCI process instead of adding a second
	-- token protocol; the whitelist above bounds what this bridge can invoke.
	local called, result, err = pcall(util.ubus, request.object, request.method, params)
	if not called or result == nil then
		return deny(502, tostring(err or "RPC call failed"))
	end

	http.status(200, "OK")
	http.header("Cache-Control", "no-store")
	http.prepare_content("application/json")
	return write_json({ ok = true, result = result })
end
