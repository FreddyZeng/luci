require "luci.ip"
require "nixio.fs"
local m, s, o

m = Map("shadowsocksr")

s = m:section(TypedSection, "access_control")
s.anonymous = true

-- Interface control
s:tab("Interface", translate("Interface control"))
o = s:taboption("Interface", DynamicList, "Interface", translate("Interface"))
o.template = "cbi/network_netlist"
o.widget = "checkbox"
o.nocreate = true
o.unspecified = true
o.description = translate("Listen only on the given interface or, if unspecified, on all")

-- Part of WAN
s:tab("wan_ac", translate("WAN IP AC"))

o = s:taboption("wan_ac", DynamicList, "wan_bp_ips", translate("WAN White List IP"))
o.datatype = "ip4addr"

o = s:taboption("wan_ac", DynamicList, "wan_fw_ips", translate("WAN Force Proxy IP"))
o.datatype = "ip4addr"

-- Part of LAN
s:tab("lan_ac", translate("LAN IP AC"))

o = s:taboption("lan_ac", ListValue, "lan_ac_mode", translate("LAN Access Control"))
o:value("0", translate("Disable"))
o:value("w", translate("Allow listed only"))
o:value("b", translate("Allow all except listed"))
o.rmempty = false

local function parse_ipv4(addr)
	if type(addr) ~= "string" then
		return nil
	end
	local a, b, c, d = addr:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
	if not a then
		return nil
	end
	local octs = { a, b, c, d }
	local nums = {}
	for i = 1, 4 do
		local s = octs[i]
		if #s > 1 and s:sub(1, 1) == "0" then
			return nil
		end
		local n = tonumber(s)
		if not n or n < 0 or n > 255 then
			return nil
		end
		nums[i] = n
	end
	return ((nums[1] * 256 + nums[2]) * 256 + nums[3]) * 256 + nums[4], nums[1], nums[2], nums[3], nums[4]
end

local function is_valid_lan_ac_entry(entry)
	if type(entry) ~= "string" or #entry == 0 or not entry:match("^[0-9%.%-%/!]+$") then
		return false
	end
	local is_excl = false
	if entry:sub(1, 1) == "!" then
		is_excl = true
		entry = entry:sub(2)
		if #entry == 0 or entry:find("!", 1, true) then
			return false
		end
	elseif entry:find("!", 1, true) then
		return false
	end

	if entry:find("/", 1, true) then
		if entry:find("-", 1, true) then
			return false
		end
		local ip_part, mask_part = entry:match("^([^/]+)/([^/]+)$")
		if not ip_part or not mask_part or not mask_part:match("^%d+$") then
			return false
		end
		if #mask_part > 1 and mask_part:sub(1, 1) == "0" then
			return false
		end
		local mask = tonumber(mask_part)
		return parse_ipv4(ip_part) ~= nil and mask ~= nil and mask >= 1 and mask <= 32
	end

	if entry:find("-", 1, true) then
		local left, right = entry:match("^([^-]+)-([^-]+)$")
		if not left or not right then
			return false
		end
		local s_int, a, b, c = parse_ipv4(left)
		if not s_int then
			return false
		end
		local e_int = parse_ipv4(right)
		if not e_int then
			if not right:match("^%d+$") or (#right > 1 and right:sub(1, 1) == "0") then
				return false
			end
			local last_oct = tonumber(right)
			if not last_oct or last_oct < 0 or last_oct > 255 then
				return false
			end
			e_int = ((a * 256 + b) * 256 + c) * 256 + last_oct
		end
		if s_int > e_int then
			return false
		end
		if not is_excl and (e_int - s_int) > 4096 then
			return false
		end
		return true
	end

	return parse_ipv4(entry) ~= nil
end

o = s:taboption("lan_ac", DynamicList, "lan_ac_ips", translate("LAN Host List"))
o.description = translate("Supports IPv4 address (192.168.111.10), CIDR (192.168.111.0/24), IPv4 range (192.168.111.40-192.168.111.254 or 192.168.111.40-254), and !IP exclusion (!192.168.111.113).")
o.validate = function(self, value, section)
	local err = translate("Invalid entry: expected IPv4, CIDR, IPv4 range (max 4096 hosts), or !exclusion.")
	if value == nil then
		return nil
	end
	if type(value) == "table" then
		local changed = false
		local cleaned = {}
		for i, v in ipairs(value) do
			if type(v) ~= "string" then
				return nil, err
			end
			local trimmed = v:match("^%s*(.-)%s*$")
			if #trimmed > 0 then
				if not is_valid_lan_ac_entry(trimmed) then
					return nil, err
				end
				if trimmed ~= v then
					changed = true
				end
				cleaned[#cleaned + 1] = trimmed
			else
				changed = true
			end
		end
		return changed and cleaned or value
	elseif type(value) == "string" then
		local trimmed = value:match("^%s*(.-)%s*$")
		if #trimmed == 0 then
			return trimmed
		end
		if not is_valid_lan_ac_entry(trimmed) then
			return nil, err
		end
		return trimmed
	end
	return nil, err
end
luci.ip.neighbors({family = 4}, function(entry)
	if entry.reachable then
		o:value(entry.dest:string())
	end
end)
o:depends("lan_ac_mode", "w")
o:depends("lan_ac_mode", "b")

o = s:taboption("lan_ac", DynamicList, "lan_bp_ips", translate("LAN Bypassed Host List"))
o.datatype = "ipaddr"
luci.ip.neighbors({family = 4}, function(entry)
	if entry.reachable then
		o:value(entry.dest:string())
	end
end)

o = s:taboption("lan_ac", DynamicList, "lan_fp_ips", translate("LAN Force Proxy Host List"))
o.datatype = "ipaddr"
luci.ip.neighbors({family = 4}, function(entry)
	if entry.reachable then
		o:value(entry.dest:string())
	end
end)

o = s:taboption("lan_ac", DynamicList, "lan_gm_ips", translate("Game Mode Host List"))
o.datatype = "ipaddr"
luci.ip.neighbors({family = 4}, function(entry)
	if entry.reachable then
		o:value(entry.dest:string())
	end
end)

-- Part of Self
-- s:tab("self_ac", translate("Router Self AC"))
-- o = s:taboption("self_ac",ListValue, "router_proxy", translate("Router Self Proxy"))
-- o:value("1", translatef("Normal Proxy"))
-- o:value("0", translatef("Bypassed Proxy"))
-- o:value("2", translatef("Forwarded Proxy"))
-- o.rmempty = false

s:tab("esc", translate("Bypass Domain List"))
local escconf = "/etc/ssrplus/white.list"
o = s:taboption("esc", TextValue, "escconf")
o.rows = 13
o.wrap = "off"
o.rmempty = true
o.cfgvalue = function(self, section)
	return nixio.fs.readfile(escconf) or ""
end
o.write = function(self, section, value)
	nixio.fs.writefile(escconf, value:gsub("\r\n", "\n"))
end
o.remove = function(self, section, value)
	nixio.fs.writefile(escconf, "")
end

s:tab("block", translate("Black Domain List"))
local blockconf = "/etc/ssrplus/black.list"
o = s:taboption("block", TextValue, "blockconf")
o.rows = 13
o.wrap = "off"
o.rmempty = true
o.cfgvalue = function(self, section)
	return nixio.fs.readfile(blockconf) or " "
end
o.write = function(self, section, value)
	nixio.fs.writefile(blockconf, value:gsub("\r\n", "\n"))
end
o.remove = function(self, section, value)
	nixio.fs.writefile(blockconf, "")
end

s:tab("denydomain", translate("Deny Domain List"))
local denydomainconf = "/etc/ssrplus/deny.list"
o = s:taboption("denydomain", TextValue, "denydomainconf")
o.rows = 13
o.wrap = "off"
o.rmempty = true
o.cfgvalue = function(self, section)
	return nixio.fs.readfile(denydomainconf) or " "
end
o.write = function(self, section, value)
	nixio.fs.writefile(denydomainconf, value:gsub("\r\n", "\n"))
end
o.remove = function(self, section, value)
	nixio.fs.writefile(denydomainconf, "")
end

s:tab("netflix", translate("Netflix Domain List"))
local netflixconf = "/etc/ssrplus/netflix.list"
o = s:taboption("netflix", TextValue, "netflixconf")
o.rows = 13
o.wrap = "off"
o.rmempty = true
o.cfgvalue = function(self, section)
	return nixio.fs.readfile(netflixconf) or " "
end
o.write = function(self, section, value)
	nixio.fs.writefile(netflixconf, value:gsub("\r\n", "\n"))
end
o.remove = function(self, section, value)
	nixio.fs.writefile(netflixconf, "")
end

return m
