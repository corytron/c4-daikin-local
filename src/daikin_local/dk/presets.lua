-- Smarter Daikin One Thermostat: presets, the pure part (docs/design.md 6.1 "Sent at run time", 6.2; K10, K17,
-- K22; D32). Copyright 2026 Cory Fair. Licensed under the Apache License, Version 2.0.
--
-- No C4 call and no state: dk/proxy.lua holds the list and the active preset and does the sending. Names from
-- Snap One's thermostat proxy guide ("TS", as in dk/proxy.lua): the field template TS 120/_260
-- (PRESET_FIELDS_CHANGED), the list TS 130/_187 (SET_PRESETS), an add TS 130/_80 (PRESET_ADD).
--
--   presets.parse(xml)                 -> { { name, id, previous, fields = { [field id] = value text } }, ... }
--   presets.template(scale, hmin, hmax, cmin, cmax)   -> the <preset_fields> XML for the proxy's scale
--   presets.add_params(starter)        -> PRESET_ADD's parameters for one of presets.STARTERS
--
-- Measured on OS 3.4.2 (#83): SET_PRESETS carries no preset_id (names only); a PRESET_ADD with only the _f fields
-- comes back with the _c twins filled in by the proxy; a name already there is ignored.

local presets = {}

-- D32: the one-time action's presets, in °F (heat / cool). Setbacks stay small so the heat pump recovers without
-- its backup heat; the owner edits them afterwards in the Control4 app.
presets.STARTERS = {
	{ name = "Home", heat_f = 69, cool_f = 77 },
	{ name = "Away", heat_f = 64, cool_f = 80 },
	{ name = "Sleep", heat_f = 66, cool_f = 76 },
}

presets.MAX = 50        -- presets read from one list; the rest are ignored (a guard, not a Control4 limit)
presets.NAME_MAX = 64   -- characters of a name kept

local function unescape(s)
	return (s:gsub("&lt;", "<"):gsub("&gt;", ">"):gsub("&quot;", '"'):gsub("&apos;", "'"):gsub("&#39;", "'")
		:gsub("&amp;", "&"))
end

-- One attribute of an element's attribute text, double or single quoted; nil when absent.
local function attr(attrs, name)
	local s = " " .. attrs
	return s:match("%s" .. name .. '%s*=%s*"([^"]*)"') or s:match("%s" .. name .. "%s*=%s*'([^']*)'")
end
presets.attr = attr

local function fields_of(text)
	local out = {}
	text = unescape(text or "")
	for attrs in text:gmatch("<field%s([^>]*)>") do
		local id, value = attr(attrs, "id"), attr(attrs, "value")
		if id and value then out[id] = unescape(value) end
	end
	return out
end

-- The proxy's list (TS 130/_187): each <preset> element's name, preset_id (absent on 3.4.2), previous_name (once,
-- after a rename) and its escaped preset_fields. Elements without a name are skipped. Never raises.
function presets.parse(xml)
	local list = {}
	if type(xml) ~= "string" then return list end
	for attrs in xml:gmatch("<preset%s([^>]*)>") do
		local name = attr(attrs, "name")
		if name then
			name = unescape(name):sub(1, presets.NAME_MAX)
			local previous = attr(attrs, "previous_name")
			list[#list + 1] = {
				name = name,
				id = attr(attrs, "preset_id"),
				previous = previous and unescape(previous):sub(1, presets.NAME_MAX) or nil,
				fields = fields_of(attr(attrs, "preset_fields")),
			}
			if #list >= presets.MAX then break end
		end
	end
	return list
end

local function num(x)
	if x == math.floor(x) then return string.format("%d", x) end
	return (string.format("%.2f", x):gsub("0+$", ""):gsub("%.$", ""))
end

-- The template Navigator fills in when a person makes or edits a preset (TS 120/_260): heat and cool in the
-- proxy's scale only, between the thermostat's limits on that scale, at the setpoint resolution. The ids are the
-- guide's own, so the app shows them as its heat and cool targets (seen on the test device, #83).
function presets.template(scale, hmin, hmax, cmin, cmax)
	local sfx, res = "f", "1"
	if scale == "C" then sfx, res = "c", "0.5" end
	local function field(side, label, lo, hi)
		return string.format('<field id="%s_setpoint_%s" type="number" label="%s" min="%s" max="%s" res="%s"/>',
			side, sfx, label, num(lo), num(hi), res)
	end
	return "<preset_fields>" .. field("heat", "Heat", hmin, hmax) .. field("cool", "Cool", cmin, cmax)
		.. "</preset_fields>"
end

-- PRESET_ADD for one starter: the °F fields only; the proxy fills the °C twins (TS 130/_80: "only a driver OR UI
-- should specify the _f or _c"; measured, #83).
function presets.add_params(s)
	return {
		NAME = s.name,
		PRESET_FIELDS = string.format('<preset_fields><field id="heat_setpoint_f" value="%d"/>'
			.. '<field id="cool_setpoint_f" value="%d"/></preset_fields>', s.heat_f, s.cool_f),
	}
end

return presets
