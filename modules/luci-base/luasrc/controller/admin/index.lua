-- Copyright 2008 Steven Barth <steven@midlink.org>
-- Licensed to the public under the Apache License 2.0.

module("luci.controller.admin.index", package.seeall)

function action_logout()
	local dsp = require "luci.dispatcher"
	local utl = require "luci.util"
	local sid = dsp.context.authsession

	if sid then
		utl.ubus("session", "destroy", { ubus_rpc_session = sid })

		luci.http.header("Set-Cookie", "sysauth=%s; expires=%s; path=%s" %{
			'', 'Thu, 01 Jan 1970 01:00:00 GMT', dsp.build_url()
		})
	end

	luci.http.redirect(dsp.build_url())
end

local function normalize_lang(lang)
	if type(lang) ~= "string" or #lang == 0 then
		return nil, nil
	end

	local code, subcode = lang:match("^([A-Za-z][A-Za-z])[%-_]([A-Za-z][A-Za-z])$")
	if code and subcode then
		local parent = code:lower()
		return parent .. "-" .. subcode:lower(), parent
	end

	subcode = lang:match("^([A-Za-z][A-Za-z])$")
	if subcode then
		return subcode:lower(), nil
	end

	return nil, nil
end

local function compute_lmo_etag(fs, dir, lang)
	if type(dir) ~= "string" or #dir == 0 or type(lang) ~= "string" or #lang == 0 then
		return nil
	end

	local iter = fs.dir(dir)
	if not iter then
		return nil
	end

	local suffix = "." .. lang .. ".lmo"
	local suffix_len = #suffix
	local files = {}

	for fname in iter do
		if type(fname) == "string" and #fname > suffix_len and fname:sub(-suffix_len) == suffix then
			files[#files + 1] = fname
		end
	end

	if #files == 0 then
		return nil
	end

	table.sort(files)

	local base_dir = dir:gsub("/+$", "")
	if #base_dir == 0 then
		base_dir = "/"
	end

	local count = 0
	local total_size = 0
	local h1 = 5381
	local h2 = 18652613
	local i, j

	for i = 1, #files do
		local fname = files[i]
		local s = fs.stat(base_dir .. "/" .. fname)
		if s and (not s.type or s.type == "reg") then
			local size = math.floor(tonumber(s.size) or 0)
			local mtime = math.floor(tonumber(s.mtime) or 0)
			local ino = math.floor(tonumber(s.ino) or 0)

			count = count + 1
			total_size = total_size + size

			local rec = fname .. "\0" ..
				string.format("%.0f", size) .. "\0" ..
				string.format("%.0f", mtime) .. "\0" ..
				string.format("%.0f", ino) .. "\n"

			for j = 1, #rec do
				local b = rec:byte(j)
				h1 = (h1 * 131 + b) % 2147483647
				h2 = (h2 * 65599 + b) % 2147483629
			end
		end
	end

	if count == 0 then
		return nil
	end

	return string.format('"%x-%x-%x-%x"', count, total_size, h1, h2)
end

local function if_none_match_hit(header_val, etag)
	if type(header_val) ~= "string" or #header_val == 0 or type(etag) ~= "string" or #etag == 0 then
		return false
	end

	local trimmed = header_val:match("^%s*(.-)%s*$")
	if trimmed == "*" then
		return true
	end

	local token
	for token in header_val:gmatch("[^,]+") do
		token = token:match("^%s*(.-)%s*$")
		if token:sub(1, 2) == "W/" then
			token = token:sub(3)
		end
		if token == etag then
			return true
		end
	end

	return false
end

function action_translations(lang)
	local i18n = require "luci.i18n"
	local http = require "luci.http"
	local fs = require "nixio".fs

	local etag
	local etag_lang
	local req_lang, parent_lang = normalize_lang(lang)

	if req_lang then
		etag = compute_lmo_etag(fs, i18n.i18ndir, req_lang)
		if etag then
			etag_lang = req_lang
		elseif parent_lang then
			etag = compute_lmo_etag(fs, i18n.i18ndir, parent_lang)
			if etag then
				etag_lang = parent_lang
			end
		end
	end

	if etag and if_none_match_hit(http.getenv("HTTP_IF_NONE_MATCH"), etag) then
		http.header("Cache-Control", "no-cache")
		http.header("ETag", etag)
		http.status(304, "Not Modified")
		http.write("")
		return
	end

	http.header("Cache-Control", "no-cache")

	if lang and #lang > 0 then
		local active_lang = i18n.setlanguage(lang)
		if active_lang then
			if active_lang ~= etag_lang then
				etag = compute_lmo_etag(fs, i18n.i18ndir, active_lang)
			end
			if etag then
				http.header("ETag", etag)
			end
		end
	end

	http.prepare_content("application/javascript; charset=utf-8")
	http.write("window.TR=")
	http.write_json(i18n.dump())
end

local function ubus_reply(id, data, code, errmsg)
	local reply = { jsonrpc = "2.0", id = id }
	if errmsg then
		reply.error = {
			code = code,
			message = errmsg
		}
	elseif type(code) == "table" then
		reply.result = code
	else
		reply.result = { code, data }
	end

	return reply
end

local ubus_types = {
	nil,
	"array",
	"object",
	"string",
	nil, -- INT64
	"number",
	nil, -- INT16,
	"boolean",
	"double"
}

local function ubus_access(sid, obj, fun)
	local res, code = luci.util.ubus("session", "access", {
		ubus_rpc_session = sid,
		scope            = "ubus",
		object           = obj,
		["function"]     = fun
	})

	return (type(res) == "table" and res.access == true)
end

local function ubus_request(req)
	if type(req) ~= "table" or type(req.method) ~= "string" or req.jsonrpc ~= "2.0" or req.id == nil then
		return ubus_reply(nil, nil, -32600, "Invalid request")

	elseif req.method == "call" then
		if type(req.params) ~= "table" or #req.params < 3 then
			return ubus_reply(nil, nil, -32600, "Invalid parameters")
		end

		local sid, obj, fun, arg =
			req.params[1], req.params[2], req.params[3], req.params[4] or {}
		if type(arg) ~= "table" or arg.ubus_rpc_session ~= nil then
			return ubus_reply(req.id, nil, -32602, "Invalid parameters")
		end

		if sid == "00000000000000000000000000000000" and luci.dispatcher.context.authsession then
			sid = luci.dispatcher.context.authsession
		end

		if not ubus_access(sid, obj, fun) then
			return ubus_reply(req.id, nil, -32002, "Access denied")
		end

		arg.ubus_rpc_session = sid

		local res, code = luci.util.ubus(obj, fun, arg)
		return ubus_reply(req.id, res, code or 0)

	elseif req.method == "list" then
		if req.params == nil or (type(req.params) == "table" and #req.params == 0) then
			local objs = luci.util.ubus()
			return ubus_reply(req.id, nil, objs)

		elseif type(req.params) == "table" then
			local n, rv = nil, {}
			for n = 1, #req.params do
				if type(req.params[n]) ~= "string" then
					return ubus_reply(req.id, nil, -32602, "Invalid parameters")
				end

				local sig = luci.util.ubus(req.params[n])
				if sig and type(sig) == "table" then
					rv[req.params[n]] = {}

					local m, p
					for m, p in pairs(sig) do
						if type(p) == "table" then
							rv[req.params[n]][m] = {}

							local pn, pt
							for pn, pt in pairs(p) do
								rv[req.params[n]][m][pn] = ubus_types[pt] or "unknown"
							end
						end
					end
				end
			end
			return ubus_reply(req.id, nil, rv)

		else
			return ubus_reply(req.id, nil, -32602, "Invalid parameters")
		end
	end

	return ubus_reply(req.id, nil, -32601, "Method not found")
end

function action_ubus()
	local parser = require "luci.jsonc".new()

	luci.http.context.request:setfilehandler(function(_, s)
		if not s then
			return nil
		end

		local ok, err = parser:parse(s)
		return (not err or nil)
	end)

	luci.http.context.request:content()

	local json = parser:get()
	if json == nil or type(json) ~= "table" then
		luci.http.prepare_content("application/json")
		luci.http.write_json(ubus_reply(nil, nil, -32700, "Parse error"))
		return
	end

	local response
	if #json == 0 then
		response = ubus_request(json)
	else
		response = {}

		local _, request
		for _, request in ipairs(json) do
			response[_] = ubus_request(request)
		end
	end

	luci.http.prepare_content("application/json")
	luci.http.write_json(response)
end

function action_menu()
	local dsp = require "luci.dispatcher"
	local utl = require "luci.util"
	local http = require "luci.http"

	local acls = utl.ubus("session", "access", { ubus_rpc_session = http.getcookie("sysauth") })
	local menu = dsp.menu_json(acls or {}) or {}

	http.prepare_content("application/json")
	http.write_json(menu)
end
