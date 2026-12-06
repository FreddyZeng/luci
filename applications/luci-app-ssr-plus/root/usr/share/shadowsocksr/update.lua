#!/usr/bin/lua

------------------------------------------------
-- This file is part of the luci-app-ssr-plus update.lua
-- By Mattraks
------------------------------------------------
require "luci.sys"
require "luci.model.uci"
require "luci.util"
local nixio = require "nixio"
require "nixio.fs"

local args = arg[1]
local uci = luci.model.uci.cursor()
local TMP_DNSMASQ_PATH = "/tmp/dnsmasq.d/dnsmasq-ssrplus.d"
local DNS_INCLUDE = "/tmp/dnsmasq.d/dnsmasq-ssrplus.conf"
local TMP_PATH = "/var/etc/ssrplus"
local LOCK_FILE = "/var/lock/ssr-update.lock"

local function shellquote(val)
	if luci and luci.util and luci.util.shellquote then
		return luci.util.shellquote(tostring(val or ""))
	end
	return "'" .. tostring(val or ""):gsub("'", "'\\''") .. "'"
end

local function emit_result(ret, retcount)
	if retcount ~= nil then
		print(string.format("{ret=%d,retcount=%d}", ret, retcount))
	else
		print(string.format("{ret=%d}", ret))
	end
end

local function log(...)
	if not args then
		print(os.date("%Y-%m-%d %H:%M:%S ") .. table.concat({...}, " "))
	end
end

local function diag_log(...)
	local msg = os.date("%Y-%m-%d %H:%M:%S ") .. table.concat({...}, " ")
	if args then
		io.stderr:write(msg .. "\n")
	else
		print(msg)
	end
end

-- Acquire an exclusive flock across concurrent update runs
if os.getenv("SSR_UPDATE_LOCKED") ~= "1" then
	luci.sys.call("mkdir -p /var/lock >/dev/null 2>&1")
	if luci.sys.call("command -v flock >/dev/null 2>&1") == 0 then
		local script = arg[0] or "/usr/share/shadowsocksr/update.lua"
		local inner = "SSR_UPDATE_LOCKED=1 /usr/bin/lua " .. shellquote(script)
		if args then
			inner = inner .. " " .. shellquote(args)
		end
		local lock_sh = string.format(
			"exec 9>%s || exit 2; i=0; while ! flock -xn 9 2>/dev/null; do i=$((i+1)); [ \"$i\" -ge 60 ] && exit 2; sleep 1; done; %s",
			shellquote(LOCK_FILE),
			inner
		)
		local rc = luci.sys.call(lock_sh)
		if rc ~= 0 and args then
			-- Only emit fallback error if lock wait timed out (rc == 2 or 512)
			if rc == 2 or rc == 512 then
				diag_log("ERROR: timed out waiting for update lock " .. LOCK_FILE)
				emit_result(-1)
			end
		end
		os.exit(rc == 0 and 0 or 1)
	end
end

local pid = tostring((nixio and nixio.getpid and nixio.getpid()) or os.time())

-- match comments/title/whitelist/ip address/excluded_domain
local comment_pattern = "^[!\\[@]+"
local ip_pattern = "^%d+%.%d+%.%d+%.%d+"
local domain_pattern = "([%w%-%_]+%.[%w%.%-%_]+)[%/%*]*"
local excluded_domain = {"apple.com", "sina.cn", "sina.com.cn", "baidu.com", "byr.cn", "jlike.com", "weibo.com", "zhongsou.com", "youdao.com", "sogou.com", "so.com", "soso.com", "aliyun.com", "taobao.com", "jd.com", "qq.com"}
-- gfwlist parameter
local mydnsip = '127.0.0.1'
local mydnsport = '5335'
local ipsetname = 'gfwlist'
local bc = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'

-- base64decoding
local function base64_dec(data)
	data = string.gsub(data, '[^' .. bc .. '=]', '')
	return (data:gsub('.', function(x)
		if (x == '=') then
			return ''
		end
		local r, f = '', (bc:find(x) - 1)
		for i = 6, 1, -1 do
			r = r .. (f % 2 ^ i - f % 2 ^ (i - 1) > 0 and '1' or '0')
		end
		return r
	end):gsub('%d%d%d?%d?%d?%d?%d?%d?', function(x)
		if (#x ~= 8) then
			return ''
		end
		local c = 0
		for i = 1, 8 do
			c = c + (x:sub(i, i) == '1' and 2 ^ (8 - i) or 0)
		end
		return string.char(c)
	end))
end

-- check excluded domain
local function check_excluded_domain(value)
	for _, v in ipairs(excluded_domain) do
		if value:find(v, 1, true) then
			return true
		end
	end
	return false
end

-- gfwlist转码至dnsmasq格式
local function generate_gfwlist(tmp_raw, tmp_out)
	local domains = {}
	local out = io.open(tmp_out, "w")
	if not out then
		os.remove(tmp_raw)
		return false
	end
	for line in io.lines(tmp_raw) do
		if not (string.find(line, comment_pattern) or string.find(line, ip_pattern) or check_excluded_domain(line)) then
			local start, _, match = string.find(line, domain_pattern)
			if start and match then
				domains[match] = true
			end
		end
	end
	for k in pairs(domains) do
		out:write(string.format("server=/%s/%s#%s\n", k, mydnsip, mydnsport))
		out:write(string.format("ipset=/%s/%s\n", k, ipsetname))
	end
	out:close()
	os.remove(tmp_raw)
	return true
end

-- adblock转码至dnsmasq格式
local function generate_adblock(tmp_raw, tmp_out)
	local domains = {}
	local out = io.open(tmp_out, "w")
	if not out then
		os.remove(tmp_raw)
		return false
	end
	for line in io.lines(tmp_raw) do
		if not string.find(line, comment_pattern) then
			local start, _, match = string.find(line, domain_pattern)
			if start and match then
				domains[match] = true
			end
		end
	end
	for k in pairs(domains) do
		out:write(string.format("address=/%s/\n", k))
	end
	out:close()
	os.remove(tmp_raw)
	return true
end

local function is_ipv4(addr)
	if type(addr) ~= "string" then
		return false
	end
	local a, b, c, d = addr:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
	if not a then
		return false
	end
	a, b, c, d = tonumber(a), tonumber(b), tonumber(c), tonumber(d)
	return a <= 255 and b <= 255 and c <= 255 and d <= 255
end

local function resolve_domain_ipv4(domain)
	local awk_cmd = string.format(
		"nslookup %s 119.29.29.29 2>/dev/null | awk -v dns='119.29.29.29' '/Address/ {for(i=1; i<=NF; i++) {if ($i ~ /^[0-9]+\\.[0-9]+\\.[0-9]+\\.[0-9]+$/ && $i != dns && $i != \"127.0.0.1\" && $i != \"0.0.0.0\") {ip=$i}}} END {print ip}'",
		shellquote(domain)
	)
	local handle = io.popen(awk_cmd)
	if not handle then
		return nil
	end
	local ip = handle:read("*a") or ""
	handle:close()
	ip = ip:gsub("%s+", "")
	if is_ipv4(ip) then
		return ip
	end
	return nil
end

local function get_curl_command(url, output_path)
	if type(url) ~= "string" or not url:match("^https?://") or url:match("[%c%s]") then
		diag_log("ERROR: invalid update URL")
		return nil
	end

	local scheme, authority = url:match("^(https?)://([^/%?#]+)")
	if not authority or authority == "" then
		diag_log("ERROR: missing hostname in update URL")
		return nil
	end

	local host, port = authority:match("^([%w%.%-]+):(%d+)$")
	if host then
		local pnum = tonumber(port)
		if not pnum or pnum < 1 or pnum > 65535 then
			diag_log("ERROR: invalid port in update URL")
			return nil
		end
	else
		host = authority
		port = (scheme == "https") and "443" or "80"
	end

	if not host:match("^[%w%.%-]+$") or host:match("^%-") or host:match("%-$") then
		diag_log("ERROR: invalid hostname in update URL")
		return nil
	end

	local resolve_args = {}
	local function add_resolve(d, p, addr)
		resolve_args[#resolve_args + 1] = "--resolve " .. shellquote(d .. ":" .. p .. ":" .. addr)
	end

	if not is_ipv4(host) then
		local ip = resolve_domain_ipv4(host)
		if not ip then
			diag_log("ERROR: DNS lookup failed for " .. host)
			return nil
		end
		add_resolve(host, port, ip)
		if port ~= "443" then
			add_resolve(host, "443", ip)
		end
		if port ~= "80" then
			add_resolve(host, "80", ip)
		end

		-- [B-003-Fix] Resolve GitHub redirect domains when available
		if host == "github.com" or host == "raw.githubusercontent.com" then
			local extra_domains = {"release-assets.githubusercontent.com", "objects.githubusercontent.com"}
			for _, ed in ipairs(extra_domains) do
				local e_ip = resolve_domain_ipv4(ed)
				if e_ip then
					add_resolve(ed, "443", e_ip)
					add_resolve(ed, "80", e_ip)
				end
			end
		end
	end

	local resolve_str = table.concat(resolve_args, " ")
	if resolve_str ~= "" then
		resolve_str = resolve_str .. " "
	end

	return string.format(
		"curl %s--connect-timeout 5 -m 120 --ipv4 -fSLo %s %s >/dev/null 2>&1",
		resolve_str,
		shellquote(output_path),
		shellquote(url)
	)
end

local function ssr_is_active()
	return nixio.fs.access(DNS_INCLUDE) or nixio.fs.access(TMP_PATH .. "/tcp.applied")
end

local function file_md5(path)
	local out = luci.sys.exec(string.format(
		"[ -f %s ] && md5sum %s | awk '{print $1}' | tr -d '\\n'",
		shellquote(path),
		shellquote(path)
	))
	return (out or ""):gsub("%s+", "")
end

local function atomic_copy(src, dst)
	local dst_tmp = dst .. ".tmp." .. pid
	local cmd = string.format(
		"cp -f %s %s && mv -f %s %s",
		shellquote(src),
		shellquote(dst_tmp),
		shellquote(dst_tmp),
		shellquote(dst)
	)
	local rc = luci.sys.call(cmd .. " >/dev/null 2>&1")
	if rc ~= 0 then
		os.remove(dst_tmp)
		return false
	end
	return true
end

local function update(url, file, dtype, file2)
	local Num = 1
	local tmp_file = "/tmp/ssr-update." .. dtype .. "." .. pid
	local tmp_raw = tmp_file .. ".tmp"
	local refresh_cmd = get_curl_command(url, tmp_file)
	if not refresh_cmd then
		if args then
			emit_result(-1)
		else
			log("更新失败！")
		end
		return
	end

	local sret = luci.sys.call(refresh_cmd)
	if sret == 0 then
		if dtype == "gfw_data" then
			local gfwlist = io.open(tmp_file, "r")
			if not gfwlist then
				os.remove(tmp_file)
				if args then emit_result(-1) else log("更新失败！") end
				return
			end
			local decode = gfwlist:read("*a") or ""
			gfwlist:close()
			if not decode:find("google", 1, true) then
				decode = base64_dec(decode)
			end
			local raw_fd = io.open(tmp_raw, "w")
			if not raw_fd then
				os.remove(tmp_file)
				if args then emit_result(-1) else log("更新失败！") end
				return
			end
			raw_fd:write(decode)
			raw_fd:close()
			if not generate_gfwlist(tmp_raw, tmp_file) then
				os.remove(tmp_file)
				if args then emit_result(-1) else log("更新失败！") end
				return
			end
			Num = 2
		elseif dtype == "ad_data" then
			local adblock = io.open(tmp_file, "r")
			if not adblock then
				os.remove(tmp_file)
				if args then emit_result(-1) else log("更新失败！") end
				return
			end
			local decode = adblock:read("*a") or ""
			adblock:close()
			if not decode:find("address=", 1, true) then
				local raw_fd = io.open(tmp_raw, "w")
				if not raw_fd then
					os.remove(tmp_file)
					if args then emit_result(-1) else log("更新失败！") end
					return
				end
				raw_fd:write(decode)
				raw_fd:close()
				if not generate_adblock(tmp_raw, tmp_file) then
					os.remove(tmp_file)
					if args then emit_result(-1) else log("更新失败！") end
					return
				end
			end
		end

		local new_md5 = file_md5(tmp_file)
		local old_md5 = file_md5(file)
		if new_md5 ~= "" and new_md5 == old_md5 then
			if args then
				emit_result(1)
			else
				log("你已经是最新数据，无需更新！")
			end
		else
			local icount_str = luci.sys.exec(string.format("wc -l < %s 2>/dev/null", shellquote(tmp_file)))
			local icount = tonumber((icount_str or ""):match("%d+")) or 0
			if icount < 10 then
				diag_log("诊断日志 [UPDATE-B167-①] 检查数据完备性: 行数异常 icount=" .. tostring(icount))
				if args then
					emit_result(-1)
				else
					log("更新失败！下载的数据不完整或为空，禁止覆盖旧数据！")
				end
			else
				diag_log("诊断日志 [UPDATE-B167-②] 检查数据完备性: 行数正常 icount=" .. tostring(icount))
				if not atomic_copy(tmp_file, file) then
					if args then emit_result(-1) else log("更新失败！") end
					os.remove(tmp_file)
					os.remove(tmp_raw)
					return
				end
				if file2 then
					luci.sys.call("mkdir -p " .. shellquote(TMP_PATH) .. " >/dev/null 2>&1")
					atomic_copy(tmp_file, file2)
				end
				if dtype == "gfw_data" or dtype == "ad_data" then
					if ssr_is_active() then
						if luci.sys.call("/usr/share/shadowsocksr/gfw2ipset.sh >/dev/null 2>&1 9>&-") == 0 then
							if luci.sys.call("dnsmasq --test -C /dev/null --conf-dir=" .. shellquote(TMP_DNSMASQ_PATH .. ",*.conf") .. " >/dev/null 2>&1") == 0 then
								luci.sys.call("/etc/init.d/dnsmasq restart >/dev/null 2>&1 9>&-")
							else
								diag_log("ERROR: dnsmasq --test failed after updating " .. dtype)
							end
						else
							diag_log("ERROR: gfw2ipset.sh failed after updating " .. dtype)
						end
					end
				elseif dtype == "ip_data" then
					luci.sys.call("/usr/share/shadowsocksr/chinaipset.sh " .. shellquote(TMP_PATH .. "/china_ssr.txt") .. " >/dev/null 2>&1 9>&-")
				end
				local total = math.floor(icount / Num)
				if args then
					emit_result(0, total)
				else
					log("更新成功！ 新的总纪录数：" .. tostring(total))
				end
			end
		end
	else
		if args then
			emit_result(-1)
		else
			log("更新失败！")
		end
	end
	os.remove(tmp_file)
	os.remove(tmp_raw)
end

if args then
	if args == "gfw_data" then
		update(uci:get_first("shadowsocksr", "global", "gfwlist_url"), "/etc/ssrplus/gfw_list.conf", args)
		os.exit(0)
	elseif args == "ip_data" then
		update(uci:get_first("shadowsocksr", "global", "chnroute_url"), "/etc/ssrplus/china_ssr.txt", args, TMP_PATH .. "/china_ssr.txt")
		os.exit(0)
	elseif args == "ad_data" then
		update(uci:get_first("shadowsocksr", "global", "adblock_url"), "/etc/ssrplus/ad.conf", args)
		os.exit(0)
	elseif args == "nfip_data" then
		update(uci:get_first("shadowsocksr", "global", "nfip_url"), "/etc/ssrplus/netflixip.list", args)
		os.exit(0)
	else
		diag_log("ERROR: unsupported update target: " .. tostring(args))
		emit_result(-1)
		os.exit(1)
	end
else
	log("正在更新【GFW列表】数据库")
	update(uci:get_first("shadowsocksr", "global", "gfwlist_url"), "/etc/ssrplus/gfw_list.conf", "gfw_data")
	log("正在更新【国内IP段】数据库")
	update(uci:get_first("shadowsocksr", "global", "chnroute_url"), "/etc/ssrplus/china_ssr.txt", "ip_data", TMP_PATH .. "/china_ssr.txt")
	if uci:get_first("shadowsocksr", "global", "adblock", "0") == "1" then
		log("正在更新【广告屏蔽】数据库")
		update(uci:get_first("shadowsocksr", "global", "adblock_url"), "/etc/ssrplus/ad.conf", "ad_data")
	end
	-- log("正在更新【Netflix IP段】数据库")
	-- update(uci:get_first("shadowsocksr", "global", "nfip_url"), "/etc/ssrplus/netflixip.list", "nfip_data")
end
