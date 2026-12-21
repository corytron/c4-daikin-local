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
			name = unescape(name) -- kept whole: SET_PRESET and PRESET_CHANGED use it as Control4 has it
			local previous = attr(attrs, "previous_name")
			list[#list + 1] = {
				name = name,
				id = attr(attrs, "preset_id"),
				previous = previous and unescape(previous) or nil,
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
-- `sources` (D33, #98): the weight fields after them, a list of { key = "t" or a slot number, label = text }. They are
-- list fields, 0 to 10: the Control4 app (iOS, OS 3.4.2) shows a driver's own list field with a tick box, and shows
-- no number field other than the guide's own ids (measured, #98). Left unticked, the preset has no such field.
local function escape(text)
	return (tostring(text):gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"):gsub('"', "&quot;"))
end

presets.LABEL_LEN = 40

-- At most n bytes of a UTF-8 text, never cut inside a character.
function presets.cut(text, n)
	text = tostring(text or "")
	if #text <= n then return text end
	local i = n + 1
	while i > 1 and text:byte(i) and text:byte(i) >= 0x80 and text:byte(i) < 0xC0 do i = i - 1 end
	return text:sub(1, i - 1)
end

function presets.template(scale, hmin, hmax, cmin, cmax, sources)
	local sfx, res = "f", "1"
	if scale == "C" then sfx, res = "c", "0.5" end
	local function field(side, label, lo, hi)
		return string.format('<field id="%s_setpoint_%s" type="number" label="%s" min="%s" max="%s" res="%s"/>',
			side, sfx, label, num(lo), num(hi), res)
	end
	local out = { "<preset_fields>", field("heat", "Heat", hmin, hmax), field("cool", "Cool", cmin, cmax) }
	for _, src in ipairs(sources or {}) do
		local label = presets.cut((tostring(src.label or ""):gsub("%c", " ")), presets.LABEL_LEN)
		local items = {}
		for w = 0, 10 do items[#items + 1] = string.format('<item text="%d" value="%d"/>', w, w) end
		out[#out + 1] = string.format('<field id="weight_%s" type="list" label="%s"><list>%s</list></field>',
			tostring(src.key), escape(label), table.concat(items))
	end
	out[#out + 1] = "</preset_fields>"
	return table.concat(out)
end

-- A preset's sensor weights (D33, #98): { t = w, [slot] = w } from its weight fields, whole numbers 0 to 10 only;
-- a field missing or out of range is left out (the Composer weight counts).
function presets.weights(fields)
	local out = {}
	if type(fields) ~= "table" then return out end
	local function take(key, id)
		local w = tonumber(fields[id])
		if w and w >= 0 and w <= 10 and w == math.floor(w) then out[key] = w end
	end
	take("t", "weight_t")
	for j = 1, 8 do take(j, "weight_" .. j) end
	return out
end

-- The schedule's events (TS 130/_176): <events><event preset_id preset weekday hour minute/>...</events>, weekday 0
-- to 6 from Sunday. An event with a missing or out-of-range value is skipped. Never raises.
presets.DAYS = { "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" }

function presets.parse_events(xml)
	local list = {}
	if type(xml) ~= "string" then return list end
	for attrs in xml:gmatch("<event%s([^>]*)>") do
		local name = attr(attrs, "preset") or attr(attrs, "preset_name") or attr(attrs, "name")
		local d, h, m = tonumber(attr(attrs, "weekday")), tonumber(attr(attrs, "hour")), tonumber(attr(attrs, "minute"))
		if name and d and h and m and d >= 0 and d <= 6 and h >= 0 and h <= 23 and m >= 0 and m <= 59 then
			list[#list + 1] = { preset = unescape(name), id = attr(attrs, "preset_id"), weekday = math.floor(d),
				hour = math.floor(h), minute = math.floor(m) }
			if #list >= 200 then break end
		end
	end
	return list
end

presets.LEAD = 120 -- seconds: an event sent a little before its minute (clocks apart) is still that occurrence

-- The occurrence in force at epoch time t (local time, os.date): the latest event at or before it, of `preset` when
-- given, else of any preset. Returns its key, "<preset in lower case>|YYYY-MM-DD HH:MM", the preset's name and the
-- occurrence's epoch time, or nil when no event qualifies (design 6.2 "Replay", E11).
function presets.in_force(events, t, preset)
	if type(events) ~= "table" or t == nil then return nil end
	local at = t + presets.LEAD
	local now = os.date("*t", at)
	local now_min = (now.wday - 1) * 1440 + now.hour * 60 + now.min
	local want = preset and tostring(preset):lower()
	local best, back
	for _, e in ipairs(events) do
		if want == nil or e.preset:lower() == want then
			local b = (now_min - (e.weekday * 1440 + e.hour * 60 + e.minute)) % 10080
			if back == nil or b < back then best, back = e, b end
		end
	end
	if not best then return nil end
	-- The event's date from calendar fields, not from minutes back: a day across a DST change has 23 or 25 hours.
	local days = (now.wday - 1 - best.weekday) % 7
	if days == 0 and back >= 1440 then days = 7 end
	local day = os.date("*t", os.time({ year = now.year, month = now.month, day = now.day - days, hour = 12 }))
	return string.format("%s|%04d-%02d-%02d %02d:%02d", best.preset:lower(), day.year, day.month, day.day, best.hour,
		best.minute), best.preset,
		os.time({ year = day.year, month = day.month, day = day.day, hour = best.hour, min = best.minute, sec = 0 })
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
