-- Smarter Daikin One Thermostat: the thermostat proxy translation (docs/design.md sections 6, 6.1, 6.3; K9, K13,
-- K26 to K30, K32, K33, K36).
-- Copyright 2026 Cory Fair. Licensed under the Apache License, Version 2.0.
--
-- Pure: no C4 call here. `send(command, params, allow_empty)` is C4:SendToProxy(5001, command, params, "NOTIFY")
-- in the driver and a recorder in the specs. Two directions:
--
--   * In: the proxy's commands (ReceivedFromProxy on 5001) become the core's calls, with the unit conversion at
--     this edge: Navigator and programming speak the proxy's scale, the core speaks hundredths of a degree C (cC).
--   * Out: the core's `ui` calls become proxy notifications, each sent only when what Navigator would show changed,
--     and all of them again when the proxy asks (QUERY_SETTINGS) or the driver starts (K9, K13).
--
-- Every proxy name used here is in Snap One's thermostat proxy guide (~/c4-tools/reference/
-- docs-driverworks-proxyprotocol-tstat/source/includes/, "TS" below): notifications TS 120/, dynamic capabilities
-- TS 120/_90-DYNAMIC_CAPABILITIES_CHANGED.md and TS 125/, commands TS 130/. The file is named at each use.
--
--   local p = proxy.new({ send = fn(command, params, allow_empty), log = fn(level, text),
--                         send_device = fn(command, params),  -- a command to the driver's own proxy device
--                         store = { get = fn(key), set = fn(key, text) },  -- "preset", "hold", "occurrence"
--                         time = fn() -> epoch seconds,       -- the schedule's clock (local time by os.date)
--                         default_hold = fn() -> text,        -- the Default Hold property
--                         sources = fn() -> { { key = "t" or slot, label = text }, ... },  -- weight fields (D33)
--                         weights = fn(table or nil, name) })  -- the weights of the preset last applied (D33)
--   p.ui                    the core's env.ui (each method works called with . or :)
--   p:attach(app)           the core; until then commands are logged and dropped
--   p:received(cmd, params) a command from the proxy; true when it was this module's
--   p:refresh()             send everything held again (late init, QUERY_SETTINGS)
--   p:sources_changed()     a slot's source or weight changed: the field template again (D33, #98)
--   p:create_presets()      the Composer action "Create Home, Away and Sleep Presets" (design 6.2, D32)
--
-- Presets (design 6.2, #88): Control4 holds the list; the driver keeps it as the proxy last sent it (SET_PRESETS),
-- applies one when asked (SET_PRESET) and names the active one (PRESET_CHANGED). The active preset is shown while
-- the targets Navigator shows are that preset's; a target moved elsewhere clears it. Its name is kept across a
-- reload (store key "preset"). Hold and the schedule's events are dk/schedule.lua's, mixed in here (#90).

local presets = require("dk.presets")
local schedule = require("dk.schedule")

local proxy = {}

-- Daikin modes (design 4.1) and the proxy's names for them (TS 120/_200-HVAC_MODE_CHANGED.md names "Emergency").
proxy.MODE_NAMES = { [0] = "Off", [1] = "Heat", [2] = "Cool", [3] = "Auto", [4] = "Emergency" }
local MODE_BY_NAME = { off = 0, heat = 1, cool = 2, auto = 3, emergency = 4, ["emergency heat"] = 4 }

-- Daikin fan values (T36: auto, on, circulate) and the names TS 120/_10-ALLOWED_FAN_MODES_CHANGED.md lists.
-- 3 is the core's own three-hour run (dk/fan.lua, #142); the list is free text, so its name is ours.
proxy.FAN_NAMES = { [0] = "Auto", [1] = "On", [2] = "Circulate", [3] = "Clean 3 Hours" }
local FAN_BY_NAME = { auto = 0, on = 1, circulate = 2, ["clean 3 hours"] = 3 }
proxy.FAN_MODES = "Auto,On,Circulate,Clean 3 Hours"

-- Daikin's `state` 1 to 8 mapped once (design 6.1 "States and fan"). Must match <hvac_states> in driver.xml (a static
-- capability, TS 100). 2 is overcool for dehumidification, shown as Dehumidify (T32, #92); 4 with the fan alone
-- (design 2.1); with the mode off the state is Off, whatever the thermostat reports (#92);
-- 6 and 7 are the waiting states, shown idle (T33); 8 is auxiliary heat (T31). Rows 1, 3 and 5 follow the order the
-- open-source clients cited in T33 use (1 cool, 3 heat, 5 idle) and are to be checked against Daikin's Local API page
-- (local/proxy-build-notes.md). Anything else, 0 included, is Unknown (T35).
proxy.STATE_NAMES = {
	[1] = "Cool", [2] = "Dehumidify", [3] = "Heat", [4] = "Fan", [5] = "Idle", [6] = "Idle", [7] = "Idle",
	[8] = "Aux Heat",
}
proxy.HVAC_STATES = "Off,Heat,Cool,Aux Heat,Fan,Idle,Dehumidify,Unknown"

-- Resolutions until P3 / P15 say otherwise (design 6.1 "Sent at run time").
proxy.RESOLUTION_F, proxy.RESOLUTION_C = 1, 0.5
local STEP_C = 50 -- cC of one 0.5 °C step

local floor = math.floor

-- Conversions (design 4.1) --------------------------------------------------------------------------------------

-- A °F value in the cC the core speaks: c(F) of design 4.1 for the nearest whole °F (D30). Any decimal is
-- rounded first, half up: the proxy derives its FAHRENHEIT string from tenths of a kelvin (TS 130/_200), so a
-- whole degree can arrive as "71.99" or "72.04", and programming may send "70.5".
function proxy.c_of_f(f)
	local whole = floor(f + 0.5)
	return floor(((whole - 32) * 100 + 9) / 18) * 10
end

-- The whole °F a cC value shows as: F(v) of design 4.1.
function proxy.f_of_c(cc)
	return floor((cc * 9 + 16250) / 500)
end

-- A Celsius number as given (text or number) to cC, round half up (design 4.1's edge rule).
function proxy.cc_of_c(c)
	return floor(c * 100 + 0.5)
end

-- A cC value on the 0.5 °C grid, half up (the Celsius setpoint resolution, driver.xml).
function proxy.snap_c(cc)
	return floor((cc + STEP_C / 2) / STEP_C) * STEP_C
end

-- Limits inward on each scale (K27): the whole °F whose grid point lies at or inside the limit, the whole °C
-- rounded inward.
function proxy.f_inward(cc, upper)
	local f = proxy.f_of_c(cc)
	if upper then
		while proxy.c_of_f(f) > cc do f = f - 1 end
		while proxy.c_of_f(f + 1) <= cc do f = f + 1 end
	else
		while proxy.c_of_f(f) < cc do f = f + 1 end
		while proxy.c_of_f(f - 1) >= cc do f = f - 1 end
	end
	return f
end

function proxy.c_inward(cc, upper)
	if upper then return floor(cc / 100) end
	return -floor(-cc / 100)
end

-- Deadbands rounded up (K28): integers on each scale (TS 120/_90 types them INT).
function proxy.deadband_c(cc) return floor((cc + 99) / 100) end
function proxy.deadband_f(cc) return floor((cc * 9 + 499) / 500) end

local function num_text(x)
	if x == floor(x) then return string.format("%d", x) end
	return (string.format("%.2f", x):gsub("0+$", ""):gsub("%.$", ""))
end

-- The object -----------------------------------------------------------------------------------------------------

local P = {}
P.__index = P

function proxy.new(opts)
	opts = opts or {}
	local self = setmetatable({
		_send = opts.send or function() end,
		_log = opts.log or function() end,
		_send_device = opts.send_device,
		_store = opts.store,
		_time = opts.time,
		_default_hold = opts.default_hold,
		_sources = opts.sources,
		_show_units = opts.show_units,
		pick = nil,            -- Navigator's own scale, "F" or "C", or nil: the thermostat's (D36)
		pick_loaded = false,
		_weights = opts.weights,
		weights_name = nil,    -- the preset whose sensor weights count: the one last applied (D33), or nil
		weights_loaded = false,
		weights_sent = nil,    -- the weights last handed to the core, as text
		app = nil,
		events = nil,    -- the schedule as the proxy last sent it (dk.presets.parse_events)
		hold = "Off",
		hold_loaded = false,
		last_occ = nil,  -- the occurrence applied or recorded last (dk/schedule.lua)
		owning = false,  -- true while a call to the core started here runs
		list = nil,      -- the presets as the proxy last sent them, nil until it has (dk.presets.parse, in cC)
		by_name = nil,   -- the same by lower-case name
		active = nil,    -- the active preset's name, or nil
		active_loaded = false,
		held = {},       -- what the core last told us, in its units
		sent = {},       -- what Navigator was last sent, by key, as text
		unknown_logged = {}, -- states logged once
		unknown = {},        -- proxy commands logged once
	}, P)
	self.ui = self:make_ui()
	return self
end

function P:say(level, fmt, ...)
	local ok, text = pcall(string.format, fmt, ...)
	pcall(self._log, level, ok and text or fmt)
end

function P:attach(app)
	self.app = app
	self.weights_sent = nil -- a hand-on before the core existed was lost (#98 review)
	self:push_weights()
	self:push_units()
end

-- Send `command` unless what it carries under `key` was the last thing sent under that key.
function P:notify(key, value, command, params, allow_empty)
	if self.sent[key] == value then return false end
	self.sent[key] = value
	local ok, err = pcall(self._send, command, params, allow_empty)
	if not ok then self:say("error", "SendToProxy %s failed: %s", command, tostring(err)) end
	return true
end

-- One DYNAMIC_CAPABILITIES_CHANGED with the parameters that changed (TS 120/_90).
function P:caps(params)
	local out, any = {}, false
	for name, value in pairs(params) do
		local text = type(value) == "boolean" and tostring(value) or num_text(value)
		if self.sent["cap:" .. name] ~= text then
			self.sent["cap:" .. name] = text
			out[name] = text
			any = true
		end
	end
	if any then
		local ok, err = pcall(self._send, "DYNAMIC_CAPABILITIES_CHANGED", out)
		if not ok then self:say("error", "SendToProxy DYNAMIC_CAPABILITIES_CHANGED failed: %s", tostring(err)) end
	end
end

-- Navigator's own scale (D36, #116): "F", "C", or nil to follow the thermostat's units. Kept across a reload; the
-- thermostat is never written for it.
function P:load_pick()
	if self.pick_loaded then return end
	self.pick_loaded = true
	local store = self._store
	if not store or type(store.get) ~= "function" then return end
	local ok, v = pcall(store.get, "scale")
	if ok and (v == "F" or v == "C") then self.pick = v end
end

-- The proxy's scale: "F" or "C": the pick in the Extras, else the thermostat's units (nil before the first poll:
-- Fahrenheit is assumed for reading commands).
function P:scale()
	self:load_pick()
	if self.pick then return self.pick end
	return self.held.units == 1 and "C" or "F"
end

-- The core's Extras rows follow Navigator's scale (D36): 0, 1, or nil for the thermostat's.
function P:push_units()
	self:load_pick()
	if type(self._show_units) ~= "function" then return end
	local u = self.pick == "C" and 1 or self.pick == "F" and 0 or nil
	local ok, err = pcall(self._show_units, u)
	if not ok then self:say("error", "handing on Navigator's scale failed: %s", tostring(err)) end
end

-- Everything Navigator shows in a scale, sent again in the one it has now.
function P:rescale()
	self:send_scale()
	self:send_setpoints()
	self:send_temperature()
	self:send_template()
	self:send_extras()
end

local function scale_word(s) return s == "C" and "CELSIUS" or "FAHRENHEIT" end

-- A cC value as the proxy's scale shows it: whole °F, or the 0.5 °C grid (both resolutions, driver.xml).
function P:shown(cc)
	if self:scale() == "F" then return num_text(proxy.f_of_c(cc)) end
	return num_text(proxy.snap_c(cc) / 100)
end

-- Out: the core's ui -------------------------------------------------------------------------------------------

function P:send_scale()
	self:notify("scale", self:scale(), "SCALE_CHANGED", { SCALE = scale_word(self:scale()) }) -- TS 120/_270
end

function P:send_temperature()
	local cc = self.held.temperature
	if cc == nil then return end
	local text = self:shown(cc)
	self:notify("temperature", self:scale() .. text, "TEMPERATURE_CHANGED", -- TS 120/_340
		{ TEMPERATURE = text, SCALE = scale_word(self:scale()) })
end

function P:send_setpoints()
	local h, c = self.held.heat, self.held.cool
	if h ~= nil then
		local text = self:shown(h)
		self:notify("heat", self:scale() .. text, "HEAT_SETPOINT_CHANGED", -- TS 120/_140
			{ SETPOINT = text, SCALE = scale_word(self:scale()) })
	end
	if c ~= nil then
		local text = self:shown(c)
		self:notify("cool", self:scale() .. text, "COOL_SETPOINT_CHANGED", -- TS 120/_70
			{ SETPOINT = text, SCALE = scale_word(self:scale()) })
	end
end

function P:send_mode()
	local name = proxy.MODE_NAMES[self.held.mode]
	if name then self:notify("mode", name, "HVAC_MODE_CHANGED", { MODE = name }) end -- TS 120/_200
end

function P:send_modes()
	local list = self.held.modes
	if type(list) ~= "table" then return end
	local names, has = {}, {}
	for _, m in ipairs(list) do
		local name = proxy.MODE_NAMES[tonumber(m)]
		if name and not has[tonumber(m)] then
			has[tonumber(m)] = true
			names[#names + 1] = name
		end
	end
	local text = table.concat(names, ",")
	self:notify("modes", text, "ALLOWED_HVAC_MODES_CHANGED", { -- TS 120/_40
		MODES = text,
		CAN_HEAT = tostring(has[1] or has[4] or false),
		CAN_COOL = tostring(has[2] or false),
		CAN_AUTO = tostring(has[3] or false),
	})
	-- A heat pump: only a heat pump with backup heat offers emergency heat (#92; TS 120/_137, the HEATPUMP variable).
	local pump = has[4] and true or false
	self:notify("heat_pump", pump, "HEAT_PUMP_MODE", { HAS_HEAT_PUMP = tostring(pump) })
end

-- The thermostat calls for heat, cool, aux heat or the fan alone: the blower runs (#92).
local CALLS = { [1] = true, [2] = true, [3] = true, [4] = true, [8] = true }

function P:send_state()
	local s = self.held.state
	if s == nil then return end
	self:send_fan_state()
	if self.held.mode == 0 then
		self:notify("state", "Off", "HVAC_STATE_CHANGED", { STATE = "Off" }) -- TS 120/_210
		return
	end
	local name = proxy.STATE_NAMES[s]
	if not name then
		name = "Unknown"
		if not self.unknown_logged[tostring(s)] then
			self.unknown_logged[tostring(s)] = true
			self:say("warn", "thermostat state %s is not in the list 1 to 8: shown as Unknown (T35)", tostring(s))
		end
	end
	self:notify("state", name, "HVAC_STATE_CHANGED", { STATE = name }) -- TS 120/_210
end

-- Fan running (TS 120/_130): On when the thermostat says its fan runs (`fanState` 1) or it calls for heat, cool, aux
-- heat or the fan (`state` 1 to 4, 8). On the owner's Fit `fanState` read 0 while it called for heat, so `fanState`
-- alone would show the blower off while it ran (T36 revisited, #92). Must match <fan_states> in driver.xml.
function P:send_fan_state()
	local fs, s = self.held.fan_state, self.held.state
	if fs == nil and s == nil then return end
	local on = (tonumber(fs) or 0) >= 1 or CALLS[tonumber(s)] == true
	if self.held.mode == 0 and (tonumber(fs) or 0) < 1 then on = false end
	local name = on and "On" or "Off"
	self:notify("fan_state", name, "FAN_STATE_CHANGED", { STATE = name })
end

function P:send_fan()
	self:notify("fan_modes", proxy.FAN_MODES, "ALLOWED_FAN_MODES_CHANGED", { MODES = proxy.FAN_MODES }) -- TS 120/_10
	local name = proxy.FAN_NAMES[self.held.fan]
	if name then self:notify("fan", name, "FAN_MODE_CHANGED", { MODE = name }) end -- TS 120/_120
end

function P:send_humidity()
	local h = self.held.humidity
	if h == nil then return end
	-- On with the first value, never off again (K32): HAS_HUMIDITY adds the proxy's binding 3 (TS 110/_1).
	self:caps({ HAS_HUMIDITY = true })
	local v = floor(h + 0.5)
	if v < 0 then v = 0 elseif v > 100 then v = 100 end
	self:notify("humidity", v, "HUMIDITY_CHANGED", { HUMIDITY = tostring(v) }) -- TS 120/_170
end

function P:send_online()
	local on = self.held.online and true or false -- false from load until the core says otherwise (K10, K33)
	self:notify("online", on, "CONNECTION", { CONNECTED = tostring(on) }) -- TS 120/_60
end

function P:send_message()
	local text = self.held.message or ""
	self:notify("message", text, "MESSAGE_CHANGED", { MESSAGE = text }, true) -- TS 120/_230
end

-- The run-time capabilities (design 6.1 "Sent at run time"; TS 120/_90 and TS 125/).
function P:send_caps()
	local caps = {
		CAN_CHANGE_SCALE = false, -- K26, TS 125/_15
		HEAT_SETPOINT_RESOLUTION_F = proxy.RESOLUTION_F, HEAT_SETPOINT_RESOLUTION_C = proxy.RESOLUTION_C,
		COOL_SETPOINT_RESOLUTION_F = proxy.RESOLUTION_F, COOL_SETPOINT_RESOLUTION_C = proxy.RESOLUTION_C,
		TEMPERATURE_RESOLUTION_F = proxy.RESOLUTION_F, TEMPERATURE_RESOLUTION_C = proxy.RESOLUTION_C,
	}
	local l = self.held.limits
	if l then
		caps.HEAT_SETPOINT_MIN_F, caps.HEAT_SETPOINT_MAX_F = proxy.f_inward(l[1], false), proxy.f_inward(l[2], true)
		caps.COOL_SETPOINT_MIN_F, caps.COOL_SETPOINT_MAX_F = proxy.f_inward(l[3], false), proxy.f_inward(l[4], true)
		caps.HEAT_SETPOINT_MIN_C, caps.HEAT_SETPOINT_MAX_C = proxy.c_inward(l[1], false), proxy.c_inward(l[2], true)
		caps.COOL_SETPOINT_MIN_C, caps.COOL_SETPOINT_MAX_C = proxy.c_inward(l[3], false), proxy.c_inward(l[4], true)
	end
	local d = self.held.delta
	if d then
		caps.HEATCOOL_SETPOINTS_DEADBAND_C = proxy.deadband_c(d)
		caps.HEATCOOL_SETPOINTS_DEADBAND_F = proxy.deadband_f(d)
	end
	-- Presets and preset scheduling on at run time, no reboot (design 6.1, K19; C2 settled on OS 3.4.2, #83).
	caps.CAN_PRESET, caps.CAN_PRESET_SCHEDULE = true, true
	self:caps(caps)
	self:send_template() -- after the capabilities, the order measured on OS 3.4.2 (#83)
end

-- The preset field template in the proxy's scale, once the limits are known (TS 120/_260; dk.presets.template).
-- The sources in use, as opts.sources gives them (D33); an empty list without it or when it raises.
function P:source_list()
	if type(self._sources) ~= "function" then return {} end
	local ok, list = pcall(self._sources)
	if ok and type(list) == "table" then return list end
	return {}
end

function P:send_template()
	local l = self.held.limits
	if not l then return end
	local sources = self:source_list()
	local xml
	if self:scale() == "F" then
		xml = presets.template("F", proxy.f_inward(l[1], false), proxy.f_inward(l[2], true),
			proxy.f_inward(l[3], false), proxy.f_inward(l[4], true), sources)
	else
		xml = presets.template("C", proxy.c_inward(l[1], false), proxy.c_inward(l[2], true),
			proxy.c_inward(l[3], false), proxy.c_inward(l[4], true), sources)
	end
	if self:notify("preset_fields", xml, "PRESET_FIELDS_CHANGED", { XML = xml }) then
		self:say("debug", "preset field template: %s", xml)
	end
end

-- Presets: the active one ----------------------------------------------------------------------------------------

function P:load_active()
	if self.active_loaded then return end
	self.active_loaded = true
	local store = self._store
	if not store or type(store.get) ~= "function" then return end
	local ok, name = pcall(store.get, "preset")
	if ok and type(name) == "string" and name ~= "" then self.active = name end
end

function P:set_active(name)
	self.active_loaded = true
	self.active = name
	local store = self._store
	if store and type(store.set) == "function" then
		local ok, err = pcall(store.set, "preset", name or "")
		if not ok then self:say("error", "saving the active preset failed: %s", tostring(err)) end
	end
end

-- Presets: whose sensor weights count (D33, #98) ------------------------------------------------------------------

function P:sources_changed()
	self:send_template()
	self:send_extras()
end

-- Extras: the read-only Rooms section (design 6.1 "Rooms, in Extras", D34, #108) ------------------------------------

local function xml_attr(text)
	return (tostring(text):gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"):gsub('"', "&quot;"))
end

-- Navigator's units choice (D36, #116): the command the app sends back, and the list's words by scale.
proxy.UNITS_COMMAND = "DK_SET_UNITS"
local UNITS_WORD = { F = "Fahrenheit", C = "Celsius" }

-- The Setpoints section (#114): key from the core, object id, label.
local SETPOINT_ROWS = {
	{ "off", "sp_offset", "Offset" },
	{ "heat", "sp_heat", "Thermostat heat" },
	{ "cool", "sp_cool", "Thermostat cool" },
}

-- The rows the core sent (ui.rooms), in order: the average, each source in use, the thermostat; then the Setpoints
-- section (#114). The setup (ids and labels, with the values of the moment) goes again only when the rows' sources
-- change: a new setup redraws the page under a person's finger. The state follows every setup: the proxy keeps the
-- last of each for an app that starts later, and an older state would lay old values over the new setup (#135).
function P:send_extras()
	local rows = self.held.rooms
	if not rows then return end
	local names = { avg = "Average" }
	for _, src in ipairs(self:source_list()) do names[tostring(src.key)] = src.name or src.label end
	local sections = { { label = "Rooms" }, { label = "Setpoints" }, { label = "Display" } }
	local function add(sec, id, label, text)
		if text ~= nil and label then
			sec[#sec + 1] = { id = id, label = label, value = text }
		end
	end
	add(sections[1], "room_avg", names.avg, rows.avg)
	for j = 1, 8 do add(sections[1], "room_" .. j, names[tostring(j)], rows[tostring(j)]) end
	add(sections[1], "room_t", names.t, rows.t)
	for _, r in ipairs(SETPOINT_ROWS) do add(sections[2], r[2], r[3], rows[r[1]]) end
	add(sections[3], "units", "Units", UNITS_WORD[self:scale()])
	sections[3][1].list = true
	local shape, setup, state = {}, {}, {}
	for _, sec in ipairs(sections) do
		if #sec > 0 then
			shape[#shape + 1] = "[" .. sec.label .. "]"
			setup[#setup + 1] = string.format('<section label="%s">', xml_attr(sec.label))
			for _, o in ipairs(sec) do
				shape[#shape + 1] = o.id .. "=" .. o.label
				if o.list then
					setup[#setup + 1] = string.format('<object type="list" id="%s" label="%s" command="%s" value="%s">'
						.. '<list maxselections="1" minselections="1"><item text="%s" value="%s"/>'
						.. '<item text="%s" value="%s"/></list></object>', o.id, xml_attr(o.label), proxy.UNITS_COMMAND,
						xml_attr(o.value), UNITS_WORD.F, UNITS_WORD.F, UNITS_WORD.C, UNITS_WORD.C)
				else
					setup[#setup + 1] = string.format('<object type="text" id="%s" label="%s" value="%s"/>', o.id,
						xml_attr(o.label), xml_attr(o.value))
				end
				state[#state + 1] = string.format('<object id="%s" value="%s"/>', o.id, xml_attr(o.value))
			end
			setup[#setup + 1] = "</section>"
		end
	end
	local shape_text = table.concat(shape, "|")
	local state_xml = "<extras_state><extra>" .. table.concat(state) .. "</extra></extras_state>"
	if self.sent.extras_shape ~= shape_text then
		self.sent.extras_shape = shape_text
		self:caps({ HAS_EXTRAS = true })
		local setup_xml = "<extras_setup><extra>" .. table.concat(setup) .. "</extra></extras_setup>"
		self.sent.extras_setup = nil
		self:notify("extras_setup", setup_xml, "EXTRAS_SETUP_CHANGED", { XML = setup_xml })
		self:say("debug", "extras setup: %s", setup_xml)
		self.sent.extras_state = nil
	end
	self:notify("extras_state", state_xml, "EXTRAS_STATE_CHANGED", { XML = state_xml })
end

function P:load_weights()
	if self.weights_loaded then return end
	self.weights_loaded = true
	-- Nothing saved yet (a preset applied before this build, or never): the preset shown as active stands for the
	-- one applied last, as it was (#103).
	self.weights_name = self:stored("weights")
	if self.weights_name == nil then
		self:load_active()
		self.weights_name = self.active
	end
end

-- The preset last applied: its weights count from now on.
function P:set_weights_preset(name)
	self:load_weights()
	if self.weights_name ~= name then
		self.weights_name = name
		self:keep("weights", name)
	end
	self:push_weights()
end

-- The weights of that preset as the list holds it now, to the core; only a change is handed on. Nothing before the
-- list is in (after a reload the saved name waits for it); a preset no longer there gives the Composer weights.
function P:push_weights()
	self:load_weights()
	if not self.by_name or type(self._weights) ~= "function" then return end
	local p = self.weights_name and self.by_name[self.weights_name:lower()]
	local w = p and presets.weights(p.fields) or nil
	local parts = {}
	if w then
		for _, k in ipairs({ "t", 1, 2, 3, 4, 5, 6, 7, 8 }) do
			if w[k] ~= nil then parts[#parts + 1] = tostring(k) .. "=" .. tostring(w[k]) end
		end
	end
	local text = (p and p.name or "-") .. " " .. table.concat(parts, ",")
	if text == self.weights_sent then return end
	self.weights_sent = text
	if p then
		self:say("info", "sensor weights of preset %s: %s", p.name, #parts > 0 and table.concat(parts, ", ")
			or "none set, the Composer weights")
	else
		self:say("info", "sensor weights: the Composer weights (no preset applied)")
	end
	local ok, err = pcall(self._weights, w, p and p.name or nil)
	if not ok then self:say("error", "handing on the sensor weights failed: %s", tostring(err)) end
end

-- A preset's targets in cC, read in the proxy's scale as it is now: kept as fields, never converted ahead, because
-- the list can arrive before the first poll gives the scale (#88 review).
function P:targets(p)
	return self:field_cc(p.fields, "heat"), self:field_cc(p.fields, "cool")
end

-- True when what Navigator shows is the preset's targets (a side the preset leaves out always matches).
function P:at_preset(p)
	local ph, pc = self:targets(p)
	return (ph == nil or self:shown(ph) == self:shown(self.held.heat))
		and (pc == nil or self:shown(pc) == self:shown(self.held.cool))
end

local FIELD_IDS = { "heat_setpoint_f", "heat_setpoint_c", "cool_setpoint_f", "cool_setpoint_c" }
local function same_targets(a, b)
	for _, id in ipairs(FIELD_IDS) do
		if tonumber(a.fields[id]) ~= tonumber(b.fields[id]) then return false end
	end
	return true
end

-- PRESET_CHANGED (TS 120/_250): the active preset's name while the targets are its own, else empty. Nothing is
-- judged before the scale, both targets and the list are known: after a reload the saved name stays until they are.
function P:send_preset()
	self:load_active()
	local name = self.active
	if name and self.held.units ~= nil and self.held.heat and self.held.cool and self.by_name then
		local p = self.by_name[name:lower()]
		if p and not self:at_preset(p) then
			self:say("info", "the targets moved off preset %s; no preset is shown", name)
			self:set_active(nil)
			name = nil
		end
	end
	name = name or ""
	self:notify("preset", name, "PRESET_CHANGED", { NAME = name }, true)
end

-- A preset's target on one side in cC, read in the proxy's scale first (as a setpoint command, design 6.2
-- "Scales"); nil when the preset has neither field.
function P:field_cc(fields, side)
	local f, c = tonumber(fields[side .. "_setpoint_f"]), tonumber(fields[side .. "_setpoint_c"])
	if f == nil and c == nil then return nil end
	return self:value_cc({ FAHRENHEIT = f, CELSIUS = c })
end

function P:find(params)
	if not self.by_name then return nil end
	local name = params.NAME or params.PRESET or params.name
	if name ~= nil then return self.by_name[tostring(name):lower()] end
	local id = params.PRESET_ID
	if id == nil then return nil end
	for _, p in ipairs(self.list) do
		if p.id ~= nil and tostring(p.id) == tostring(id) then return p end
	end
	return nil
end

function P:deg(cc)
	return cc and (self:shown(cc) .. self:scale()) or "-"
end
local function deg(self, cc) return self:deg(cc) end

-- SET_PRESET (TS 130/_186): a person or programming runs a preset now. Its targets go to the core as a change
-- from Control4 (the core refuses them before its first poll; the preset is then not shown).
function P:run_preset(params)
	local p = self:find(params)
	if not p then
		self:say("warn", "preset %s is not in the list Control4 sent; nothing applied",
			tostring(params.NAME or params.PRESET_ID))
		self.sent.preset = nil
		self:send_preset()
		return
	end
	local heat, cool = self:targets(p)
	if heat == nil and cool == nil then
		self:say("warn", "preset %s has no heat or cool target; nothing applied", p.name)
		self.sent.preset = nil
		self:send_preset()
		return
	end
	self:say("info", "preset %s: heat %s, cool %s", p.name, deg(self, heat), deg(self, cool))
	self:set_active(p.name)
	self.sent.preset = nil -- answered every time (TS 130/_186): by the core's new targets, or here
	self:own("user_target", heat, cool)
	if self.held.heat == nil or self.held.cool == nil then
		self:say("warn", "preset %s not applied: no targets yet (before the first poll)", p.name)
		self:set_active(nil)
	else
		self:manual("preset " .. p.name .. " run by hand") -- design 6.2 Hold (K21)
		self:set_weights_preset(p.name)
	end
	if self.sent.preset == nil then self:send_preset() end
end

-- SET_PRESETS (TS 130/_187): the whole list, after every change in Control4 and when the driver connects. The
-- active preset edited applies its new targets under any hold (shown, its targets are its own: #110), renamed keeps
-- its place under the new name, deleted is no longer shown and the targets stay (K22).
function P:take_presets(params)
	local xml = tostring(params.XML or "")
	local old = self.by_name
	local list, by, names = {}, {}, {}
	for _, e in ipairs(presets.parse(xml)) do
		local key = e.name:lower()
		if by[key] == nil then
			local p = { name = e.name, id = e.id, previous = e.previous, fields = e.fields }
			list[#list + 1] = p
			by[key] = p
			local h, c = self:targets(p)
			local w, ws = presets.weights(p.fields), {}
			for _, k in ipairs({ "t", 1, 2, 3, 4, 5, 6, 7, 8 }) do
				if w[k] ~= nil then ws[#ws + 1] = string.format(" w%s=%d", tostring(k), w[k]) end
			end
			names[#names + 1] = string.format("%s %s/%s%s", p.name:sub(1, 40), deg(self, h), deg(self, c),
				table.concat(ws))
		end
	end
	self.list, self.by_name = list, by
	self:say("info", "presets from Control4: %d [%s]", #list, table.concat(names, ", "))
	self:say("debug", "SET_PRESETS XML (%d bytes): %s", #xml, xml:sub(1, 600))
	self:load_active()
	local name = self.active
	if name then
		local key = name:lower()
		local now = by[key]
		if not now then
			for _, p in ipairs(list) do
				if p.previous and p.previous:lower() == key then now = p end
			end
			if now then
				self:say("info", "preset %s is now named %s", name, now.name)
				self:set_active(now.name)
			else
				self:say("info", "preset %s was deleted; no preset is shown and the targets stay", name)
				self:set_active(nil)
			end
		else
			if now.name ~= name then self:set_active(now.name) end -- renamed by case only
			local h, c = self:targets(now)
			if old and old[key] and not same_targets(old[key], now) and (h ~= nil or c ~= nil) then
				self:say("info", "preset %s was edited: heat %s, cool %s applied", now.name, deg(self, h), deg(self, c))
				self:own("user_target", h, c)
			end
		end
	end
	self:follow_weights(by)
	self:send_preset()
	self:run_waiting()
end

-- The preset whose weights count, through a new list: a rename is followed; a deletion leaves the Composer weights
-- (push_weights finds no preset); an edit of its fields counts at once, under a hold too (D33).
function P:follow_weights(by)
	self:load_weights()
	local name = self.weights_name
	if name and not by[name:lower()] then
		local renamed
		for _, p in ipairs(self.list) do
			if p.previous and p.previous:lower() == name:lower() then renamed = p.name end
		end
		if renamed then
			self:say("info", "the sensor weights follow preset %s, now named %s", name, renamed)
		end
		-- Deleted: forgotten, so a new preset of that name later does not take its place (#98 review).
		self.weights_name = renamed
		self:keep("weights", renamed)
	elseif name and by[name:lower()].name ~= name then
		self.weights_name = by[name:lower()].name
		self:keep("weights", self.weights_name)
	end
	self:push_weights()
end

-- The Composer action (design 6.2 "Offered once", K10, D32): Home, Away and Sleep added to the driver's own proxy,
-- each only when no preset of that name is there. The proxy answers each add with SET_PRESETS.
function P:create_presets()
	if not self.by_name then
		self:say("warn", "Create presets: Control4 has not sent its preset list yet (it does once the thermostat "
			.. "is connected); nothing added")
		return
	end
	if type(self._send_device) ~= "function" then
		self:say("error", "Create presets: no way to reach the proxy device; nothing added")
		return
	end
	local l = self.held.limits
	for _, s in ipairs(presets.STARTERS) do
		local h, c = proxy.c_of_f(s.heat_f), proxy.c_of_f(s.cool_f)
		if self.by_name[s.name:lower()] then
			self:say("info", "Create presets: %s is there already; left as it is", s.name)
		elseif l and (h < l[1] or h > l[2] or c < l[3] or c > l[4]) then
			self:say("warn", "Create presets: %s %d/%dF is outside the thermostat's limits; not added", s.name,
				s.heat_f, s.cool_f)
		else
			local ok, err = pcall(self._send_device, "PRESET_ADD", presets.add_params(s))
			if ok then
				self:say("info", "Create presets: %s %d/%dF added", s.name, s.heat_f, s.cool_f)
			else
				self:say("error", "Create presets: adding %s failed: %s", s.name, tostring(err))
			end
		end
	end
end

-- Everything again, in the order K9 asks: capabilities first, then state. Idempotent.
function P:refresh()
	self.sent = {}
	self:send_caps()
	self:send_scale()
	self:send_modes()
	self:send_fan()
	self:send_mode()
	self:send_setpoints()
	self:send_preset()
	self:send_hold()
	self:send_temperature()
	self:send_state()
	self:send_humidity()
	self:send_message()
	self:send_extras()
	self:send_online()
end

-- The ui table the core calls. Each method accepts being called as ui.m(x) or ui:m(x).
function P:make_ui()
	local me = self
	local ui = {}
	local function method(fn)
		return function(first, ...)
			if first == ui then return fn(...) end
			return fn(first, ...)
		end
	end
	ui.temperature = method(function(cc)
		if cc == nil then return end -- the last value stays shown (design 4.7 E3); offline is CONNECTION's
		me.held.temperature = tonumber(cc)
		me:send_temperature()
	end)
	ui.setpoints = method(function(h, c)
		me.held.heat, me.held.cool = tonumber(h) or me.held.heat, tonumber(c) or me.held.cool
		me:send_setpoints()
		me:send_preset()
	end)
	ui.mode = method(function(m)
		me.held.mode = tonumber(m)
		if proxy.MODE_NAMES[me.held.mode] == nil then
			me:say("warn", "mode %s has no Control4 name; not shown", tostring(m))
		end
		me:send_mode()
		me:send_state() -- Off follows the mode (#92)
	end)
	ui.modes = method(function(list)
		if type(list) ~= "table" then return end
		me.held.modes = list
		me:send_modes()
	end)
	ui.state = method(function(s)
		me.held.state = tonumber(s) or s
		me:send_state()
	end)
	-- The Rooms rows (D34): a list of "key=text", key avg, a slot number or t. Always sent: the core calls again at
	-- each poll, because an app reads the Extras only when it starts and a missed state is not asked for (#135).
	ui.rooms = method(function(list)
		if type(list) ~= "table" then return end
		local rows = {}
		for _, item in ipairs(list) do
			local k, text = tostring(item):match("^([^=]+)=(.*)$")
			if k then rows[k] = text end
		end
		me.held.rooms = rows
		me.sent.extras_state = nil
		me:send_extras()
	end)
	-- Always sent: the core calls fan again after a refused change so Navigator snaps back (app_start set_fan).
	-- Not in the brief's interface: the thermostat's `fanState` (#92).
	ui.fan_state = method(function(fs)
		me.held.fan_state = tonumber(fs)
		me:send_fan_state()
	end)
	ui.fan = method(function(f)
		me.held.fan = tonumber(f)
		me.sent.fan = nil
		me:send_fan()
	end)
	ui.humidity = method(function(h)
		if tonumber(h) == nil then return end
		me.held.humidity = tonumber(h)
		me:send_humidity()
	end)
	ui.online = method(function(on)
		me.held.online = on and true or false
		me:send_online()
	end)
	ui.limits = method(function(hmin, hmax, cmin, cmax)
		hmin, hmax, cmin, cmax = tonumber(hmin), tonumber(hmax), tonumber(cmin), tonumber(cmax)
		if not (hmin and hmax and cmin and cmax) then return end
		me.held.limits = { hmin, hmax, cmin, cmax }
		me:send_caps()
	end)
	ui.delta = method(function(cc)
		if tonumber(cc) == nil then return end
		me.held.delta = tonumber(cc)
		me:send_caps()
	end)
	ui.units = method(function(u)
		u = tonumber(u)
		if u ~= 0 and u ~= 1 then return end
		me.held.units = u
		-- What Navigator shows changes with the scale: the shown values are keyed by scale, so these resend (each
		-- sends nothing when Navigator's own pick keeps the scale as it was).
		me:rescale()
	end)
	ui.message = method(function(text)
		me.held.message = text and tostring(text) or nil
		me:send_message()
	end)
	-- Not in the brief's interface (local/proxy-interface-needs.md): the averaging switch shown as the proxy's
	-- remote sensor in use (K34; TS 120/_265-REMOTE_SENSOR_CHANGED.md).
	-- Not in the brief's interface: the core's manual override, for hold (dk/schedule.lua override_seen; #90).
	ui.override = method(function(on)
		me:override_seen(on and true or false)
	end)
	ui.averaging = method(function(on)
		me:notify("remote_sensor", on and true or false, "REMOTE_SENSOR_CHANGED", { IN_USE = tostring(on and true or false) })
	end)
	return ui
end

-- In: the proxy's commands --------------------------------------------------------------------------------------

-- A setpoint command's value in cC (design 6.2 "Scales"; TS 130/_200 and _190: FAHRENHEIT and CELSIUS are always
-- sent as decimal strings, SETPOINT in the current scale, KELVIN in tenths). Read in the proxy's scale first, and
-- put on that scale's grid: the nearest whole °F through c(F) (D30), or the nearest 0.5 °C.
function P:value_cc(params)
	local f, c = tonumber(params.FAHRENHEIT), tonumber(params.CELSIUS)
	local s, k = tonumber(params.SETPOINT), tonumber(params.KELVIN)
	local kc = k and k / 10 - 273.15
	if self:scale() == "F" then
		f = f or s or (c and c * 9 / 5 + 32) or (kc and kc * 9 / 5 + 32)
		return f and proxy.c_of_f(f)
	end
	c = c or s or (f and (f - 32) * 5 / 9) or kc
	return c and proxy.snap_c(proxy.cc_of_c(c))
end

function P:call(name, ...)
	local app = self.app
	if not app or type(app[name]) ~= "function" then
		self:say("warn", "no core to take %s; dropped", name)
		return
	end
	local ok, err = pcall(app[name], app, ...)
	if not ok then self:say("error", "core %s failed: %s", name, tostring(err)) end
end

-- One step of the proxy's resolution from a target (INC_/DEC_SETPOINT_*, TS 130/_60, _20, _50, _10).
function P:stepped(cc, dir)
	if cc == nil then return nil end
	if self:scale() == "F" then return proxy.c_of_f(proxy.f_of_c(cc) + dir) end
	-- The next 0.5 °C grid point in the step's direction, from on or off the grid.
	if dir > 0 then return (floor(cc / STEP_C) + 1) * STEP_C end
	return (math.ceil(cc / STEP_C) - 1) * STEP_C
end

-- The setpoint a single-setpoint command means in the current mode (TS 130/_210): heat in heat and emergency heat,
-- cool in cool; nothing in auto or off.
function P:single_side()
	local m = self.held.mode
	if m == 1 or m == 4 then return "heat" end
	if m == 2 then return "cool" end
	return nil
end

function P:target(side, cc)
	if cc == nil then
		self:say("warn", "setpoint command without a value; ignored")
		return
	end
	local h, c = self.held.heat, self.held.cool
	if side == "heat" then self:own("user_target", cc, nil) else self:own("user_target", nil, cc) end
	if (self.held.heat ~= h or self.held.cool ~= c) and h ~= nil and c ~= nil then
		self:manual("a setpoint changed in Control4") -- design 6.2 Hold (K21)
	end
end

function P:set_mode(params)
	local name = tostring(params.MODE or ""):lower()
	local m = MODE_BY_NAME[name]
	local allowed = m ~= nil
	if allowed and type(self.held.modes) == "table" then
		allowed = false
		for _, x in ipairs(self.held.modes) do
			if tonumber(x) == m then allowed = true end
		end
	end
	if not allowed then
		-- Refused locally (design 6.1): Navigator is told the mode in force again.
		self:say("warn", "mode %s is not one the thermostat lists; refused", tostring(params.MODE))
		self.sent.mode = nil
		self:send_mode()
		return
	end
	self:call("set_mode", m)
end

function P:set_fan(params)
	local f = FAN_BY_NAME[tostring(params.MODE or ""):lower()]
	if f == nil then
		self:say("warn", "fan mode %s is unknown; refused", tostring(params.MODE))
		self.sent.fan = nil
		self:send_fan()
		return
	end
	self:call("set_fan", f)
end

schedule.methods(P)

local HANDLERS = {}

HANDLERS.SET_SETPOINT_HEAT = function(self, params) self:target("heat", self:value_cc(params)) end -- TS 130/_200
HANDLERS.SET_SETPOINT_COOL = function(self, params) self:target("cool", self:value_cc(params)) end -- TS 130/_190
HANDLERS.SET_SETPOINT_SINGLE = function(self, params) -- TS 130/_210
	local side = self:single_side()
	if not side then
		self:say("warn", "single setpoint in a mode with two (or none); ignored")
		return
	end
	self:target(side, self:value_cc(params))
end
HANDLERS.INC_SETPOINT_HEAT = function(self) self:target("heat", self:stepped(self.held.heat, 1)) end
HANDLERS.DEC_SETPOINT_HEAT = function(self) self:target("heat", self:stepped(self.held.heat, -1)) end
HANDLERS.INC_SETPOINT_COOL = function(self) self:target("cool", self:stepped(self.held.cool, 1)) end
HANDLERS.DEC_SETPOINT_COOL = function(self) self:target("cool", self:stepped(self.held.cool, -1)) end
local function single_step(dir)
	return function(self)
		local side = self:single_side()
		if not side then return end
		self:target(side, self:stepped(self.held[side], dir))
	end
end
HANDLERS.INC_SETPOINT_SINGLE = single_step(1)  -- TS 130/_70
HANDLERS.DEC_SETPOINT_SINGLE = single_step(-1) -- TS 130/_30
HANDLERS.SET_MODE_HVAC = P.set_mode -- TS 130/_184
HANDLERS.SET_HVAC_MODE = P.set_mode -- legacy, TS 130/_178 (K36)
HANDLERS.SET_MODE_FAN = P.set_fan   -- TS 130/_181
HANDLERS.SET_FAN_MODE = P.set_fan   -- legacy, TS 130/_178
HANDLERS.SET_MODE_HOLD = P.hold_command -- TS 130/_182 (dk/schedule.lua)
HANDLERS.SET_HOLD_MODE = P.hold_command -- legacy, TS 130/_178
-- Navigator's units choice from the Extras (D36, #116): the value comes as "value" or under the object's id.
HANDLERS[proxy.UNITS_COMMAND] = function(self, params)
	local v = params.value or params.VALUE or params.units or params.UNITS
	if v == nil then
		for _, x in pairs(params) do v = x end
	end
	v = tostring(v or ""):lower()
	local pick = (v:find("^c") or v == "1") and "C" or (v:find("^f") or v == "0") and "F" or nil
	if not pick then
		self:say("warn", "units choice %q not understood; kept %s", v, self:scale())
		self.sent.extras_state = nil
		self:send_extras()
		return
	end
	self:load_pick()
	self.pick = pick
	local store = self._store
	if store and type(store.set) == "function" then pcall(store.set, "scale", pick) end
	self:say("info", "Navigator shows %s; the thermostat keeps its own units", UNITS_WORD[pick])
	self:rescale()
	self:push_units()
end

HANDLERS.SET_SCALE = function(self) -- TS 130/_189: can_change_scale is false (K26)
	self:say("warn", "the scale follows the thermostat; SET_SCALE refused")
	self.sent.scale = nil
	self:send_scale()
end
HANDLERS.SET_REMOTE_SENSOR = function(self, params) -- TS 130/_188 (K34)
	local on = tostring(params.IN_USE or ""):lower()
	if on ~= "true" and on ~= "false" then return end
	self:call("command", on == "true" and "Averaging On" or "Averaging Off", {})
end
HANDLERS.QUERY_SETTINGS = function(self) -- TS 130/_147 (K9)
	self:refresh()
	self:call("refresh_ui")
end
HANDLERS.SET_PRESET = P.run_preset    -- TS 130/_186
HANDLERS.SET_PRESETS = P.take_presets -- TS 130/_187
HANDLERS.SET_EVENTS = P.take_events -- TS 130/_176 (dk/schedule.lua)
HANDLERS.SET_EVENT = P.run_event     -- TS 130/_173
-- Commands to the proxy, which consumes them (TS 130/_80 to _140); they reach a driver only by mistake.
for _, name in ipairs({ "PRESET_ADD", "PRESET_DELETE", "PRESET_MODIFY", "PRESET_RENAME", "PRESET_EVENT_ADD",
	"PRESET_EVENT_DELETE", "PRESET_EVENT_MODIFY" }) do
	HANDLERS[name] = function(self) self:say("debug", "%s is the proxy's to handle; ignored", name) end
end
proxy.HANDLED = HANDLERS

function P:received(command, params)
	local fn = HANDLERS[command]
	if not fn then
		-- One info line the first time each name is seen (the capabilities switch these off; programming may send
		-- one), none after: no flood.
		local name = tostring(command)
		if not self.unknown[name] then
			self.unknown[name] = true
			self:say("info", "proxy command %s is not handled; ignored", name)
		end
		return false
	end
	local ok, err = pcall(fn, self, type(params) == "table" and params or {})
	if not ok then self:say("error", "proxy command %s failed: %s", tostring(command), tostring(err)) end
	return true
end

return proxy
