-- Smarter Daikin One Thermostat: the core's `env`, made of Director calls (the interface of issue #58).
-- Copyright 2026 Cory Fair. Licensed under the Apache License, Version 2.0.
--
-- Every call into Director is wrapped so a failure is logged and never raised into the core. The Director APIs
-- used, each from Snap One's API reference (~/c4-tools/reference/docs-driverworks-api/source/includes/):
-- C4:GetTime and C4:SetTimer (timers), C4:PersistGetValue and C4:PersistSetValue (26.5_persistence),
-- C4:UpdateProperty, C4:SetVariable (36_variable/_7), C4:FireEvent (7_event/_3), C4:JsonDecode,
-- C4:GetDevicesByC4iName (25_proxy/_4), C4:GetDeviceVariable (36_variable/_5), C4:GetDeviceDisplayName
-- (32_serial_network_device/_6), C4:GetDriverFileName (22_miscellaneous/_13.5), C4:url (through dk/transport.lua).
--
--   local env = c4env.new({ c4 = C4, properties = function() return Properties end, log = fn(level, text),
--                           ui = proxy_object.ui })

local surface = require("dk.surface")
local transport_mod = require("dk.transport")
local mdns = require("dk.mdns")

local c4env = {}

local function director(opts)
	return opts.c4 or C4
end

function c4env.new(opts)
	opts = opts or {}
	local log = opts.log or function() end
	local function try(what, fn, ...)
		local ok, result = pcall(fn, ...)
		if not ok then
			pcall(log, "error", string.format("%s failed: %s", what, tostring(result)))
			return nil
		end
		return result
	end

	local env = { ui = opts.ui }

	-- Seconds on Director's clock (monotonic within a run) and the wall clock.
	function env.now()
		local ms = try("C4:GetTime", function() return director(opts):GetTime() end)
		return ms and math.floor(ms / 1000) or os.time()
	end
	function env.wall()
		return os.time()
	end

	-- fn runs once after `seconds`; the handle has :Cancel(). A failure inside fn is logged.
	function env.after(seconds, fn)
		local ms = math.max(1, math.floor((tonumber(seconds) or 0) * 1000 + 0.5))
		local timer = try("C4:SetTimer", function()
			return director(opts):SetTimer(ms, function() try("timer", fn) end, false)
		end)
		return timer or { Cancel = function() end }
	end

	function env.persist_get(key)
		return try("C4:PersistGetValue", function() return director(opts):PersistGetValue(key) end)
	end
	function env.persist_set(key, value)
		try("C4:PersistSetValue", function() director(opts):PersistSetValue(key, value) end)
	end

	function env.set_property(name, text)
		try("C4:UpdateProperty", function() director(opts):UpdateProperty(name, tostring(text == nil and "" or text)) end)
	end
	-- Not in the brief's interface: the read-only mirror of the targets is kept with the project (design 4.7 E6),
	-- so the core may need to read it back (local/proxy-interface-needs.md).
	function env.get_property(name)
		local props = opts.properties and opts.properties() or Properties
		return props and props[name]
	end

	function env.set_variable(name, value)
		local text
		if type(value) == "boolean" then text = value and "1" or "0" else text = tostring(value == nil and "" or value) end
		try("C4:SetVariable", function() director(opts):SetVariable(name, text) end)
	end

	function env.fire_event(name)
		try("C4:FireEvent", function() director(opts):FireEvent(name) end)
	end

	function env.log(level, text)
		pcall(log, level, tostring(text))
	end

	function env.json_decode(text)
		local ok, value = pcall(function() return director(opts):JsonDecode(text) end)
		if ok then return value end
		return nil
	end

	env.transport = transport_mod.new({
		url = function() return director(opts):url() end,
		log = log,
	})
	-- A fresh transport for discovery's GET / at an address that is not the polled one (a pick, a follow: DF2, DF4).
	function env.new_transport()
		return transport_mod.new({ url = function() return director(opts):url() end, log = log })
	end
	env.mdns = mdns.socket(surface.MDNS_BINDING, opts.c4)

	-- Found Thermostats' rows (DF1) as a dynamic list (API C4:UpdatePropertyList: a comma-delimited list). A comma
	-- inside a row becomes U+201A, as the Modern Forms fan driver writes it. The selection stays when it is listed.
	function env.found_list(rows)
		local items, listed = {}, {}
		for _, row in ipairs(type(rows) == "table" and rows or {}) do
			local text = tostring(row):gsub("%c", " "):gsub(",", "\226\128\154")
			items[#items + 1] = text
			listed[text] = true
		end
		local props = opts.properties and opts.properties() or Properties
		local current = props and props[surface.FOUND_PROPERTY] or ""
		try("C4:UpdatePropertyList", function()
			director(opts):UpdatePropertyList(surface.FOUND_PROPERTY, table.concat(items, ","),
				listed[current] and current or "")
		end)
	end

	-- Ask a slot's source for its value (SG6, SG14); the answer comes back later through the core's sensor_report.
	if opts.ask_sensor then
		function env.ask_sensor(slot)
			try("ask_sensor", opts.ask_sensor, slot)
		end
	end

	-- DF7: the other devices of this driver whose PINNED_MAC is `mac` (any spelling), by display name.
	function env.siblings(mac)
		local want = mdns.mac12(mac)
		local out = {}
		if not want then return out end
		local d = director(opts)
		local me = try("C4:GetDeviceID", function() return d:GetDeviceID() end)
		local file = try("C4:GetDriverFileName", function() return d:GetDriverFileName() end)
		local ids = file and try("C4:GetDevicesByC4iName", function() return d:GetDevicesByC4iName(file) end) or {}
		for id in pairs(ids or {}) do
			if tonumber(id) ~= tonumber(me) then
				local v = try("C4:GetDeviceVariable", function() return d:GetDeviceVariable(id, surface.PINNED_MAC_ID) end)
				if v and mdns.mac12(v) == want then
					out[#out + 1] = try("C4:GetDeviceDisplayName", function() return d:GetDeviceDisplayName(id) end)
						or tostring(id)
				end
			end
		end
		table.sort(out)
		return out
	end

	return env
end

return c4env
