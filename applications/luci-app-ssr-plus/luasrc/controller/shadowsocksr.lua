-- Copyright (C) 2017 yushi studio <ywb94@qq.com>
-- Licensed to the public under the GNU General Public License v3.
module("luci.controller.shadowsocksr", package.seeall)

require "luci.util"
require "luci.xml"

local VALID_CHECK_HOSTS = {
	google = "www.google.com",
	baidu = "www.baidu.com",
}

local VALID_REFRESH_SETS = {
	gfw_data = true,
	ip_data = true,
	ad_data = true,
	nfip_data = true,
}

local function is_valid_ipv6(addr)
	if type(addr) ~= "string" then
		return false
	end
	local bare = addr:match("^%[(.+)%]$") or addr
	if #bare < 2 or #bare > 45 then
		return false
	end
	if not bare:match(":.*:") or bare:find(":::", 1, true) then
		return false
	end
	return bare:match("^[0-9a-fA-F:%.]+$") ~= nil
end

local function is_valid_host(host)
	if type(host) ~= "string" or #host == 0 or #host > 253 then
		return false
	end
	if is_valid_ipv6(host) then
		return true
	end
	if host:match("^%-") or host:match("%-$") or host:match("%.%.") then
		return false
	end
	return host:match("^[0-9a-zA-Z%-_%.]+$") ~= nil
end

local function is_valid_port(port)
	if type(port) ~= "string" and type(port) ~= "number" then
		return false
	end
	local s = tostring(port)
	if not s:match("^%d+$") then
		return false
	end
	local n = tonumber(s)
	return n ~= nil and n >= 1 and n <= 65535
end

local function is_valid_wspath(path)
	if path == nil or path == "" then
		return true
	end
	if type(path) ~= "string" or #path > 256 then
		return false
	end
	if not path:match("^/") then
		return false
	end
	if path:match("[%c%s\"'`\\$;&|<>]") then
		return false
	end
	return path:match("^[%w%-%._~/%%?=&:@+!,*]+$") ~= nil
end

function index()
	if not nixio.fs.access("/etc/config/shadowsocksr") then
		return
	end
	local page
	page = entry({"admin", "services", "shadowsocksr"}, alias("admin", "services", "shadowsocksr", "client"), _("ShadowSocksR Plus+"), 10)
	page.dependent = true
	page.acl_depends = { "luci-app-ssr-plus" }
	entry({"admin", "services", "shadowsocksr", "client"}, cbi("shadowsocksr/client"), _("SSR Client"), 10).leaf = true
	entry({"admin", "services", "shadowsocksr", "servers"}, arcombine(cbi("shadowsocksr/servers", {autoapply = true}), cbi("shadowsocksr/client-config")), _("Servers Nodes"), 20).leaf = true
	entry({"admin", "services", "shadowsocksr", "control"}, cbi("shadowsocksr/control"), _("Access Control"), 30).leaf = true
	entry({"admin", "services", "shadowsocksr", "advanced"}, cbi("shadowsocksr/advanced"), _("Advanced Settings"), 50).leaf = true
	entry({"admin", "services", "shadowsocksr", "server"}, arcombine(cbi("shadowsocksr/server"), cbi("shadowsocksr/server-config")), _("SSR Server"), 60).leaf = true
	entry({"admin", "services", "shadowsocksr", "status"}, form("shadowsocksr/status"), _("Status"), 70).leaf = true
	entry({"admin", "services", "shadowsocksr", "check"}, call("check_status"))
	entry({"admin", "services", "shadowsocksr", "refresh"}, call("refresh_data"))
	entry({"admin", "services", "shadowsocksr", "subscribe"}, call("subscribe"))
	entry({"admin", "services", "shadowsocksr", "checkport"}, call("check_port"))
	entry({"admin", "services", "shadowsocksr", "log"}, form("shadowsocksr/log"), _("Log"), 80).leaf = true
	entry({"admin", "services", "shadowsocksr", "run"}, call("act_status"))
	entry({"admin", "services", "shadowsocksr", "ping"}, call("act_ping"))
	entry({"admin", "services", "shadowsocksr", "reset"}, call("act_reset"))
	entry({"admin", "services", "shadowsocksr", "restart"}, call("act_restart"))
	entry({"admin", "services", "shadowsocksr", "delete"}, call("act_delete"))
end

function subscribe()
	luci.sys.call("/usr/bin/lua /usr/share/shadowsocksr/subscribe.lua >>/var/log/ssrplus.log")
	luci.http.prepare_content("application/json")
	luci.http.write_json({ret = 1})
end

function act_status()
	local e = {}
	e.running = luci.sys.call("busybox ps -w | grep ssr-retcp | grep -v grep >/dev/null") == 0
	luci.http.prepare_content("application/json")
	luci.http.write_json(e)
end

function act_ping()
	local e = {}
	local domain = luci.http.formvalue("domain")
	local port = luci.http.formvalue("port")
	local transport = luci.http.formvalue("transport")
	local wsPath = luci.http.formvalue("wsPath")
	local tls = luci.http.formvalue("tls")
	e.index = luci.http.formvalue("index")

	if not is_valid_host(domain) or not is_valid_port(port) then
		e.socket = false
		e.ping = ""
		luci.http.prepare_content("application/json")
		luci.http.write_json(e)
		return
	end

	local bare_domain = domain:match("^%[(.+)%]$") or domain
	local is_v6 = is_valid_ipv6(bare_domain)
	local quoted_domain = luci.util.shellquote(bare_domain)
	local quoted_port = luci.util.shellquote(tostring(port))
	local iret = (not is_v6) and luci.sys.call("ipset add ss_spec_wan_ac " .. quoted_domain .. " 2>/dev/null") or 1

	if transport == "ws" then
		wsPath = (wsPath and wsPath ~= "") and wsPath or "/"
		if not is_valid_wspath(wsPath) then
			e.socket = false
			e.ping = ""
		else
			local prefix = (tls == '1') and "https://" or "http://"
			local url_host = is_v6 and ("[" .. bare_domain .. "]") or bare_domain
			local address = prefix .. url_host .. ':' .. tostring(port) .. wsPath
			local result = luci.sys.exec(
				"curl --http1.1 -m 2 -ksN -o /dev/null -w 'time_connect=%{time_connect}\\nhttp_code=%{http_code}' " ..
				"-H 'Connection: Upgrade' -H 'Upgrade: websocket' -H 'Sec-WebSocket-Key: SGVsbG8sIHdvcmxkIQ==' " ..
				"-H 'Sec-WebSocket-Version: 13' " .. luci.util.shellquote(address)
			) or ""
			e.socket = string.match(result, "http_code=(%d+)") == "101"
			local conn_time = tonumber(string.match(result, "time_connect=(%d+%.%d+)"))
			e.ping = conn_time and math.floor(conn_time * 1000 + 0.5) or ""
		end
	else
		local socket = nixio.socket(is_v6 and "inet6" or "inet", "stream")
		if socket then
			socket:setopt("socket", "rcvtimeo", 3)
			socket:setopt("socket", "sndtimeo", 3)
			e.socket = socket:connect(bare_domain, tonumber(port))
			socket:close()
		else
			e.socket = false
		end
		e.ping = luci.sys.exec(string.format(
			"tcping -q -c 1 -i 1 -t 2 -p %s %s 2>&1 | grep -o 'time=[0-9]*' | awk -F '=' '{print $2}' | tr -d '\\n'",
			quoted_port,
			quoted_domain
		))
	end

	if iret == 0 then
		luci.sys.call("ipset del ss_spec_wan_ac " .. quoted_domain .. " 2>/dev/null")
	end
	luci.http.prepare_content("application/json")
	luci.http.write_json(e)
end

function check_status()
	local e = {}
	local set = luci.http.formvalue("set")
	local host = set and VALID_CHECK_HOSTS[set]
	if not host then
		e.ret = 1
	else
		e.ret = luci.sys.call("/usr/bin/ssr-check " .. luci.util.shellquote(host) .. " 80 3 1")
	end
	luci.http.prepare_content("application/json")
	luci.http.write_json(e)
end

function refresh_data()
	local set = luci.http.formvalue("set")
	local retstring = {ret = -1}
	if set and VALID_REFRESH_SETS[set] then
		local out = luci.sys.exec("/usr/bin/lua /usr/share/shadowsocksr/update.lua " .. luci.util.shellquote(set))
		if out and out:match("^%s*{ret=%-?%d+[,%w=]*}%s*$") then
			local fn = loadstring("return " .. out)
			if fn then
				if setfenv then
					setfenv(fn, {})
				end
				local ok, parsed = pcall(fn)
				if ok and type(parsed) == "table" then
					retstring = parsed
				end
			end
		end
	end
	luci.http.prepare_content("application/json")
	luci.http.write_json(retstring)
end

function check_port()
	local retstring = "<br /><br />"
	local uci = luci.model.uci.cursor()
	uci:foreach("shadowsocksr", "servers", function(s)
		local server_name = ""
		if s.alias then
			server_name = s.alias
		elseif s.server and s.server_port then
			server_name = "%s:%s" % {s.server, s.server_port}
		end
		local safe_name = luci.xml.pcdata(server_name)
		if not is_valid_host(s.server) or not is_valid_port(s.server_port) then
			retstring = retstring .. "<font color = 'red'>[" .. safe_name .. "] Error.</font><br />"
			return
		end
		local bare_server = s.server:match("^%[(.+)%]$") or s.server
		local is_v6 = is_valid_ipv6(bare_server)
		local quoted_server = luci.util.shellquote(bare_server)
		local iret = (not is_v6) and luci.sys.call("ipset add ss_spec_wan_ac " .. quoted_server .. " 2>/dev/null") or 1
		local socket = nixio.socket(is_v6 and "inet6" or "inet", "stream")
		local ret = false
		if socket then
			socket:setopt("socket", "rcvtimeo", 3)
			socket:setopt("socket", "sndtimeo", 3)
			ret = socket:connect(bare_server, tonumber(s.server_port))
			socket:close()
		end
		if tostring(ret) == "true" then
			retstring = retstring .. "<font color = 'green'>[" .. safe_name .. "] OK.</font><br />"
		else
			retstring = retstring .. "<font color = 'red'>[" .. safe_name .. "] Error.</font><br />"
		end
		if iret == 0 then
			luci.sys.call("ipset del ss_spec_wan_ac " .. quoted_server .. " 2>/dev/null")
		end
	end)
	luci.http.prepare_content("application/json")
	luci.http.write_json({ret = retstring})
end

function act_reset()
	luci.sys.call("/etc/init.d/shadowsocksr reset &")
	luci.http.redirect(luci.dispatcher.build_url("admin", "services", "shadowsocksr"))
end

function act_restart()
	luci.sys.call("/etc/init.d/shadowsocksr restart &")
	luci.http.redirect(luci.dispatcher.build_url("admin", "services", "shadowsocksr"))
end

function act_delete()
	luci.sys.call("/etc/init.d/shadowsocksr restart &")
	luci.http.redirect(luci.dispatcher.build_url("admin", "services", "shadowsocksr", "servers"))
end
