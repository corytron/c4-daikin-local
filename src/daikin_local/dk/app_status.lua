-- Daikin One Local Thermostat (community): what the driver core shows (docs/design.md section 6, 6.3, 7).
-- Copyright 2026 Cory Fair. Licensed under the Apache License, Version 2.0.
--
-- The half of dk.app that turns the core's state into what Control4 shows: Navigator (env.ui), the read-only
-- properties, the variables and the mirror of the targets (section 4.7 E6). Every value is sent only when it
-- changed (K30), and every env call is made through pcall, so a fault on the Control4 side never stops the loop.
-- The names of section 6.3 live here (status.NAMES), for driver.xml and the proxy code.
--
--   local status = require("dk.app_status")
--   local s = status.new(env)
--   s:render(app)        after every event: computes and sends what changed
--   s:forget()           the proxy asked for everything again: the next render sends it all
--   s:event(name)        fires a Control4 event (a name of status.NAMES.events)
--   status.deg(cC, units), status.parse_cc(text), status.mirror_text(cC, units)

local status = {}

local floor = math.floor

-- Names (design section 6.3). Inputs are the properties dk.app reads; the rest it writes. -------------------------

status.NAMES = {
	-- Inputs, besides the slots ("Slot N Weight", N = 1 to 8).
	engine = { -- section 4.2, in the contract's units: hundredths of a degree C and seconds
		["Offset Clamp (cC)"] = "C", ["Smoothing Window (s)"] = "W", ["Deadband (cC)"] = "B",
		["Offset Write Interval (s)"] = "P", ["Offset Step (cC)"] = "L", ["Offset Step Up (cC)"] = "U",
		["Write Grace (s)"] = "G", ["Setpoint Tolerance (cC)"] = "tol", ["Manual Changes Per Hour"] = "Fn",
		["Celsius Step (cC)"] = "R",
	},
	engine_choice = { -- section 4.2 and 4.7 E5: the value lists
		["Averaging"] = { "averaging", { On = true, Off = false } },
		["Offset In Emergency Heat"] = { "eheat_offset", { On = true, Off = false } },
		["Setpoint Steps"] = { "steps", { Fine = "fine", Whole = "whole" } },
		["Grid"] = { "grid", { Follow = "follow", Fahrenheit = 0, Celsius = 1 } }, -- #51: never a string to the engine
	},
	sensors = { -- section 5.1 and 5.2
		["Sensor Stale Timeout (s)"] = "S", ["Sensor Range Low (cC)"] = "lo", ["Sensor Range High (cC)"] = "hi",
		["Sensor Deviation Limit (cC)"] = "Dg", ["Outlier Limit (cC)"] = "Do", ["Stuck Time (s)"] = "Ts",
		["Stuck Movement (cC)"] = "Ds", ["Thermostat Weight"] = "tweight", -- D33
	},
	sensors_choice = {
		["Exclude Outliers"] = { "xo", { Yes = true, No = false } },
		["Exclude Stuck Sensors"] = { "xs", { Yes = true, No = false } },
	},
	other = {
		found = "Found Thermostats", address = "Address", port = "Port", interval = "Poll Interval (s)",
		nmin = "Minimum Fresh Sensors", -- "Auto" or a whole number
		occupancy = "Occupied Rooms",   -- Count the same, Count more, Only occupied rooms (D35; one rule for all presets)
		force = "Show Thermostat Reading", -- Yes: Navigator shows the thermostat's reading, not the average
	},
	-- The targets mirrored read-only (section 4.7 E6): read back at start, written by the core.
	mirror = { heat = "Heat Target", cool = "Cool Target", override = "Override Held" },
	-- Read-only status (section 6.3), besides "Slot N Status".
	status = {
		status = "Status", model = "Model", firmware = "Firmware", api = "API Version", mac = "MAC",
		online = "Online", tstat = "Thermostat Reading", average = "Average", offset = "Offset",
		device = "Device Setpoints", last_write = "Last Write", fresh = "Fresh Sensors",
		connection = "Connection Status",
	},
	variables = {
		average = "AVERAGE_TEMPERATURE", tstat = "THERMOSTAT_TEMPERATURE", offset = "CURRENT_OFFSET",
		heat = "DEVICE_HEAT_SETPOINT", cool = "DEVICE_COOL_SETPOINT", fresh = "FRESH_SENSOR_COUNT",
		override = "MANUAL_OVERRIDE", mac = "PINNED_MAC",
	},
	events = {
		override_on = "Manual Override Started", override_off = "Manual Override Cleared",
		stale = "Sensor Stale", recovered = "Sensor Recovered", no_fresh = "No Fresh Sensors",
		clamp = "Offset At Clamp", offline = "Thermostat Offline", online = "Thermostat Online",
		changed_offline = "Changed While Offline", doubt = "Identity In Doubt", writer = "Another Writer",
		not_accepting = "Not Accepting Writes", old_state = "Started From Old State",
		same = "Same Thermostat As Another Device", missing = "Sensor Source Missing",
		version = "Firmware Or API Version Changed", settings = "Settings Changed At Thermostat",
	},
	commands = {
		averaging_on = "Averaging On", averaging_off = "Averaging Off", clear_override = "Clear Manual Override",
		include = "Include Sensor", exclude = "Exclude Sensor", clear_slot = "Clear Slot", poll = "Poll Now",
		return_targets = "Return To My Targets", take_targets = "Take Targets From Thermostat",
		take_over = "Take Over", resume = "Resume Offset Writes", accept_api = "Accept API Version",
	},
}

-- Text and numbers ------------------------------------------------------------------------------------------------

-- A temperature for a person: whole tenths in the thermostat's display scale (0 Fahrenheit, 1 Celsius).
local function tenths(cC, units)
	if units == 1 then
		return floor(cC / 10 + 0.5) / 10
	end
	return floor((cC * 9 / 50 + 320) + 0.5) / 10
end

function status.deg(cC, units)
	if type(cC) ~= "number" then
		return "-"
	end
	return string.format("%.1f %s", tenths(cC, units), units == 1 and "°C" or "°F")
end

-- A difference (an offset) in the display scale.
local function ddeg(cC, units)
	local v = units == 1 and cC / 100 or cC * 9 / 500
	return string.format("%+.1f %s", floor(v * 10 + 0.5) / 10, units == 1 and "°C" or "°F")
end
status.ddeg = ddeg

-- "2000 (68.0 °F)": exact for the restore, readable in Composer.
function status.mirror_text(cC, units)
	return string.format("%d (%s)", cC, status.deg(cC, units))
end

-- The leading whole number of a mirror property, or nil.
function status.parse_cc(text)
	if type(text) == "number" then
		return text == floor(text) and text or nil
	end
	local n = type(text) == "string" and text:match("^%s*(-?%d+)")
	return n and tonumber(n) or nil
end

local function age_text(s)
	if s < 120 then
		return string.format("%d s ago", s)
	elseif s < 7200 then
		return string.format("%d min ago", floor(s / 60))
	end
	return string.format("%d h ago", floor(s / 3600))
end

-- The shown object ------------------------------------------------------------------------------------------------

local Status = {}
Status.__index = Status

function status.new(env)
	return setmetatable({ env = env, cache = {} }, Status)
end

function Status:forget()
	self.cache = {}
end

-- One value is sent again at the next render (a request the core refused: Navigator shows what holds).
function Status:forget_one(slot)
	self.cache[slot] = nil
end

local function key_of(...)
	local n = select("#", ...)
	local parts = {}
	for i = 1, n do
		local v = select(i, ...)
		if type(v) == "table" then
			local inner = {}
			for j, x in ipairs(v) do
				inner[j] = tostring(x)
			end
			parts[i] = "{" .. table.concat(inner, ",") .. "}"
		else
			parts[i] = type(v) .. ":" .. tostring(v)
		end
	end
	return table.concat(parts, "|")
end

-- One call to the Control4 side, only when its value changed, never raising.
function Status:send(slot, fn, ...)
	local k = key_of(...)
	if self.cache[slot] == k then
		return
	end
	if type(fn) ~= "function" then
		return
	end
	local ok, err = pcall(fn, ...)
	if ok then
		self.cache[slot] = k
	else
		pcall(self.env.log, "error", "dk.app: " .. slot .. " failed: " .. tostring(err))
	end
end

function Status:ui(name, ...)
	local ui = self.env.ui or {}
	self:send("ui." .. name, ui[name], ...)
end

function Status:prop(name, text)
	self:send("p." .. name, self.env.set_property, name, text)
end

function Status:var(name, value)
	self:send("v." .. name, self.env.set_variable, name, value)
end

function Status:event(name)
	local ok, err = pcall(self.env.fire_event, name)
	if not ok then
		pcall(self.env.log, "error", "dk.app: event " .. tostring(name) .. " failed: " .. tostring(err))
	end
end

-- What is shown (section 6's table) --------------------------------------------------------------------------------

local HEATS = { [1] = true, [3] = true, [4] = true }
local COOLS = { [2] = true, [3] = true }

-- "limited to X" when a limit cuts what is sent (T29): the target plus the offset beyond the poll's limits.
local function limited(p, poll)
	local lim, units, out = poll.limits, poll.units, {}
	local wh, wc = p.user_heat + p.applied, p.user_cool + p.applied
	if HEATS[poll.mode] then
		if wh > lim[2] then
			out[#out + 1] = "heat limited to " .. status.deg(lim[2], units)
		elseif wh < lim[1] then
			out[#out + 1] = "heat limited to " .. status.deg(lim[1], units)
		end
	end
	if COOLS[poll.mode] then
		if wc > lim[4] then
			out[#out + 1] = "cool limited to " .. status.deg(lim[4], units)
		elseif wc < lim[3] then
			out[#out + 1] = "cool limited to " .. status.deg(lim[3], units)
		end
	end
	return out[1] and table.concat(out, ", ") or nil
end

-- The one line Navigator and the Status property show: the most pressing first.
local function message(app, p, poll)
	local allowed, why = app.disc:writes_allowed()
	if app.online == false then
		return "offline: " .. app.disc:status()
	end
	if not allowed then
		return why
	end
	local e = app.engine
	-- The engine's count of lost writes in a row (section 4.4): read-only here; the engine offers no accessor.
	if (e.fails or 0) >= 3 then
		if app.refusal then
			return "the thermostat refused a write: " .. app.refusal
		end
		return "the thermostat is not accepting writes"
	end
	if p.suspended then
		return "another writer is changing the setpoints: Resume Offset Writes to write again"
	end
	for _, note in ipairs(app.notes) do
		if note.text then
			return note.text
		end
	end
	local lim = poll and limited(p, poll)
	if lim then
		return lim
	end
	if poll and (poll.state == 6 or poll.state == 7) then -- T33: never a fault
		return "waiting: the equipment starts when its delay is over"
	end
	return nil
end

local function navigator(self, app, p, poll)
	local units = poll and poll.units
	if app.online == false then
		self:ui("online", false)
		self:ui("temperature", nil) -- a dash (K33)
	else
		if app.online then
			self:ui("online", true)
		end
		local shown = (app.averaging and not app.force_tstat and app.tavg) or (poll and poll.tstat)
		if shown then
			self:ui("temperature", shown)
		end
	end
	self:ui("averaging", app.averaging and true or false) -- optional on the Control4 side
	if p.have_state then -- no targets before the first poll of a new install
		local t = app.engine:shown()
		self:ui("setpoints", t.heat, t.cool) -- the person's targets, never the shifted setpoints (I9)
	end
	self:ui("override", p.override and true or false) -- optional on the Control4 side: hold (#90)
	if poll then
		self:ui("units", units)
		local mode = app.engine:requested_mode() -- a pick on its way is shown ahead of the poll (#75)
		if mode == nil then
			mode = poll.mode
		end
		self:ui("mode", mode)
		if poll.available_modes then
			self:ui("modes", poll.available_modes)
		end
		if poll.fan_state then
			self:ui("fan_state", poll.fan_state) -- before the state, which sends the fan running with it (#92)
		end
		if poll.state then
			self:ui("state", poll.state)
		end
		local fan = app.fan_pick and app.fan_pick.fan -- a pick on its way is shown ahead of the poll (#73)
		if fan == nil then
			fan = poll.fan
		end
		if fan then
			self:ui("fan", fan)
		end
		if poll.humidity then -- on with the first poll that carries it, never off again (K32)
			self:ui("humidity", poll.humidity)
		end
		self:ui("limits", poll.limits[1], poll.limits[2], poll.limits[3], poll.limits[4])
		self:ui("delta", poll.delta)
	end
	self:ui("message", message(app, p, poll))
end

local function variables(self, app, p, poll, fresh)
	local V, units = status.NAMES.variables, poll and poll.units or 0
	local function temp(cC)
		return type(cC) == "number" and tenths(cC, units) or ""
	end
	self:var(V.average, temp(app.tavg))
	self:var(V.tstat, temp(poll and poll.tstat))
	self:var(V.offset, units == 1 and p.applied / 100 or floor(p.applied * 9 / 50 + 0.5) / 10)
	self:var(V.heat, temp(poll and poll.heat))
	self:var(V.cool, temp(poll and poll.cool))
	self:var(V.fresh, fresh)
	self:var(V.override, p.override and true or false)
	self:var(V.mac, app.disc:pin_mac() or "")
end

local function slot_text(app, j, units)
	local s, now = app.sensors, app.t
	if app.weights[j] == nil then
		return "not used"
	end
	local flags = {}
	if app.excluded[j] then
		flags[#flags + 1] = "excluded"
	end
	for _, f in ipairs({ "stale", "implausible", "stuck", "outlier" }) do
		if s[f][j] then
			flags[#flags + 1] = f == "stuck" and "stuck?" or f
		end
	end
	local v = s.value[j]
	local head = v and status.deg(v, units) or "no reading"
	if v and s.t_report[j] > -1e12 then
		head = head .. ", " .. age_text(math.max(0, now - s.t_report[j]))
	end
	if flags[1] then
		head = head .. " (" .. table.concat(flags, ", ") .. ")"
	end
	return head
end

-- Status when all is well (D35): what the house is run to, in one line.
local function running_text(app, poll, fresh, units)
	if app.online ~= true or not poll then return nil end
	if app.averaging and not app.force_tstat and app.tavg then
		return string.format("Running on the average of %d reading%s: %s", fresh, fresh == 1 and "" or "s",
			status.deg(app.tavg, units))
	end
	return "Running on the thermostat's own reading: " .. status.deg(poll.tstat, units)
end

local function properties(self, app, p, poll, fresh)
	local S, units = status.NAMES.status, poll and poll.units or 0
	local info = app.disc:info()
	self:prop(S.status, message(app, p, poll) or running_text(app, poll, fresh, units) or app.disc:status())
	self:prop(S.connection, app.disc:status()) -- the search and the pin, whatever Status has to say (DF8)
	self:prop(S.model, info.model or "")
	self:prop(S.firmware, info.firmware or "")
	self:prop(S.api, info.api_ver and tostring(info.api_ver) or "")
	self:prop(S.mac, info.mac or "")
	self:prop(S.online, app.online == true and "Yes" or "No")
	self:prop(S.tstat, poll and status.deg(poll.tstat, units) or "-")
	self:prop(S.average, status.deg(app.tavg, units))
	self:prop(S.offset, ddeg(p.applied, units))
	if poll then
		self:prop(S.device, string.format("wall shows %s / %s (offset %s)", status.deg(poll.heat, units),
			status.deg(poll.cool, units), ddeg(p.applied, units)))
	end
	self:prop(S.last_write, app.last_write or "none")
	self:prop(S.fresh, tostring(fresh))
	for j = 1, 8 do
		local name = app.src_names and app.src_names[j]
		local text = slot_text(app, j, units)
		if name and app.weights[j] ~= nil then text = name .. ": " .. text end
		self:prop("Room Sensor " .. j, text) -- D35: the read-only line of the room sensor in slot j
	end
	if not p.have_state then
		return -- the mirror is left as it is until there are targets
	end
	local M = status.NAMES.mirror
	self:prop(M.heat, status.mirror_text(p.user_heat, units))
	self:prop(M.cool, status.mirror_text(p.user_cool, units))
	self:prop(M.override, p.override and "Yes" or "No")
end

-- The sources the last average counted (section 6.3 "fresh sensor count"): the preset's weights, the thermostat
-- and every exclusion included (D33).
local function fresh_count(app)
	return app.sensors.fresh or 0
end

-- Why slot j is not in the last average, in a word or two (design 6.1 "Rooms, in Extras", D34); nil when it is.
local function left_out(app, j, tstat)
	local s, c, pr = app.sensors, app.sensors.cfg, app.preset or {}
	if app.avg_use and app.avg_use[j] then return nil end
	if app.excluded[j] then return "excluded" end
	local pw = type(pr.weights) == "table" and pr.weights[j] or nil
	if pw == 0 then return "not in " .. tostring(pr.name or "this preset") end
	if s:_weight(j, pr.weights) == 0 then return "weight 0" end
	if s.implausible[j] then return "implausible" end
	if s.value[j] == nil or s.stale[j] then return "no recent reading" end
	if c.xs and s.stuck[j] then return "stuck?" end
	if c.xo and s.outlier[j] then return "outlier" end
	if tstat and math.abs(s.value[j] - tstat) > c.Dg then return "far from the thermostat" end
	if pr.rule == "only" and app.tavg then return "not occupied" end
	return "too few sensors"
end

-- The Rooms rows for the Extras (D34): "key=text", the average first, each slot in use, then the thermostat; then
-- the Setpoints rows (#114): the offset applied ("none" at 0) and the setpoints the thermostat itself shows.
local function rooms(app, p, poll)
	local units, tstat = app.nav_units or (poll and poll.units) or 0, poll and poll.tstat -- Navigator's scale (D36)
	local out = { "avg=" .. (app.tavg and status.deg(app.tavg, units) or "none: the thermostat runs on its own reading") }
	for j = 1, 8 do
		if app.weights[j] ~= nil then
			local v = app.sensors.value[j]
			local why = left_out(app, j, tstat)
			local text = v and status.deg(v, units) or ""
			if why then text = text ~= "" and (text .. ", " .. why) or why end
			out[#out + 1] = j .. "=" .. text
		end
	end
	if tstat then
		out[#out + 1] = "t=" .. status.deg(tstat, units) .. (app.avg_t and "" or ", not in the average")
	end
	if poll then
		local applied = p and p.applied or 0
		out[#out + 1] = "off=" .. (applied == 0 and "none" or ddeg(applied, units))
		out[#out + 1] = "heat=" .. status.deg(poll.heat, units)
		out[#out + 1] = "cool=" .. status.deg(poll.cool, units)
	end
	return out
end

function Status:render(app)
	if not app.engine then
		return
	end
	local p, poll = app.engine:persisted(), app.poll
	local fresh = fresh_count(app)
	navigator(self, app, p, poll)
	self:ui("rooms", rooms(app, p, poll))
	variables(self, app, p, poll, fresh)
	properties(self, app, p, poll, fresh)
	local rows = app.disc:rows()
	self:send("found", self.env.found_list, rows)
	-- Override edges become the events of section 6.3 (T18: "changed outside Control4").
	if self.override ~= nil and self.override ~= p.override then
		self:event(p.override and status.NAMES.events.override_on or status.NAMES.events.override_off)
	end
	self.override = p.override
end

return status
