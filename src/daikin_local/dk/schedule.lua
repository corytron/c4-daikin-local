-- Smarter Daikin One Thermostat: hold and the schedule's events, the proxy side (docs/design.md 6.2 "Who runs the
-- schedule", "Replay", "Hold"; K3, K20, K21; 4.7 E11; D31; #90).
-- Copyright 2026 Cory Fair. Licensed under the Apache License, Version 2.0.
--
-- Methods mixed into dk/proxy.lua's object (schedule.methods(P)), as dk/app_start.lua's are into the core. No C4
-- call: the clock comes in as opts.time (epoch seconds, local time read with os.date), the default hold as
-- opts.default_hold (the property's text), persistence through the proxy's store (keys "hold", "hold_since",
-- "occurrence",
-- "events": the last SET_EVENTS XML, so a replay that comes before the list after a reload is still known).
-- Names from Snap One's thermostat proxy guide ("TS", as in dk/proxy.lua): ALLOWED_HOLD_MODES_CHANGED TS 120/_20,
-- HOLD_MODE_CHANGED TS 120/_150, SET_MODE_HOLD TS 130/_182, SET_EVENTS TS 130/_176, SET_EVENT TS 130/_173.
--
-- Director runs the schedule and sends SET_EVENT {PRESET} when an event comes due and again whenever the driver
-- reports itself connected (the replay). The driver works out the occurrence the event stands for (the preset and
-- the date and time of its event, from the list SET_EVENTS gave) and applies a new one per the hold: Off applies it,
-- Until Next ends and applies it, Permanent records it and applies nothing. Only an occurrence at or after the moment
-- the hold was set ends Until Next: Director also sends the event in force at once when the schedule is edited (seen
-- on OS 3.4.2, #90), and an edit is not the next event; an older occurrence is recorded and the hold stays. The
-- occurrence applied or recorded last is saved: the same one sent again touches no target and clears no hold (E11).
--
-- A hold is set, to the default hold (D31: Until Next) and only when none is on, by a setpoint changed in Control4,
-- a preset run by hand, or a change outside Control4 (the core's manual override turning on). A person sets it in
-- Navigator; Off clears the override and applies the event in force.

local presets = require("dk.presets")

local schedule = {}

schedule.MODES = "Off,Until Next,Permanent"
local BY_NAME = {
	off = "Off", ["until next"] = "Until Next", permanent = "Permanent",
	-- The guide's other example names (TS 120/_20), taken in case programming sends them.
	["remove hold"] = "Off", ["next period"] = "Until Next", permanently = "Permanent",
}
schedule.DEFAULT = "Until Next" -- D31

function schedule.mode_of(text)
	return BY_NAME[tostring(text or ""):lower()]
end

function schedule.methods(P)
	function P:stored(key)
		local store = self._store
		if not store or type(store.get) ~= "function" then return nil end
		local ok, v = pcall(store.get, key)
		if ok and type(v) == "string" and v ~= "" then return v end
		return nil
	end

	function P:keep(key, value)
		local store = self._store
		if not store or type(store.set) ~= "function" then return end
		local ok, err = pcall(store.set, key, value or "")
		if not ok then self:say("error", "saving %s failed: %s", key, tostring(err)) end
	end

	function P:load_hold()
		if self.hold_loaded then return end
		self.hold_loaded = true
		self.hold = schedule.mode_of(self:stored("hold")) or "Off"
		self.last_occ = self:stored("occurrence")
		self.hold_since = tonumber(self:stored("hold_since") or "")
		local xml = self:stored("events")
		if self.events == nil and xml then self.events = presets.parse_events(xml) end
	end

	function P:now()
		local ok, t = pcall(self._time or os.time)
		return ok and tonumber(t) or os.time()
	end

	function P:send_hold()
		self:load_hold()
		self:notify("hold_modes", schedule.MODES, "ALLOWED_HOLD_MODES_CHANGED", { MODES = schedule.MODES })
		self:notify("hold", self.hold, "HOLD_MODE_CHANGED", { MODE = self.hold })
	end

	function P:set_hold(mode, why)
		self:load_hold()
		if self.hold ~= mode then self:say("info", "hold %s: %s", mode, why) end
		if mode ~= "Off" and self.hold == "Off" then
			self.hold_since = self:now()
			self:keep("hold_since", tostring(self.hold_since))
		end
		self.hold = mode
		self:keep("hold", mode)
		self:send_hold()
	end

	function P:default_hold()
		local text
		if type(self._default_hold) == "function" then
			local ok, v = pcall(self._default_hold)
			if ok then text = v end
		end
		local mode = schedule.mode_of(text)
		if mode == nil or mode == "Off" then return schedule.DEFAULT end
		return mode
	end

	-- A change by hand: the default hold, when no hold is on.
	function P:manual(why)
		self:load_hold()
		if self.hold == "Off" then self:set_hold(self:default_hold(), why) end
	end

	-- The core's work started here: its renders (the override, the targets) are this side's own doing.
	function P:own(name, ...)
		local was = self.owning
		self.owning = true
		self:call(name, ...)
		self.owning = was
	end

	-- The core's manual override, each render (dk/app_status.lua navigator): an edge not caused here is a change
	-- outside Control4 (on) or the override cleared by its command (off).
	function P:override_seen(on)
		local was = self.held.override
		self.held.override = on
		if self.owning or was == nil or was == on then return end
		if on then
			self:manual("a change outside Control4")
		else
			self:load_hold()
			if self.hold ~= "Off" then self:set_hold("Off", "the manual override was cleared") end
		end
	end

	function P:take_events(params)
		self:load_hold()
		local xml = tostring(params.XML or "")
		self.events = presets.parse_events(xml)
		self:keep("events", xml)
		local parts = {}
		for i, e in ipairs(self.events) do
			if i > 20 then break end
			parts[#parts + 1] = string.format("%s %s %02d:%02d", e.preset:sub(1, 40), presets.DAYS[e.weekday + 1],
				e.hour, e.minute)
		end
		self:say("info", "schedule from Control4: %d event(s) [%s]; local time %s", #self.events,
			table.concat(parts, ", "), os.date("%a %H:%M", self:now()))
		self:say("debug", "SET_EVENTS XML (%d bytes): %s", #xml, xml:sub(1, 600))
		self:run_waiting()
	end

	-- An event that came before the preset list or the event list waits for both (reviewed, #90): judged without
	-- them, a replay would look new and be applied, or a real event would be used up unapplied.
	function P:run_waiting()
		local name = self.waiting_event
		if name and self.by_name and self.events then
			self.waiting_event = nil
			self:run_event({ PRESET = name })
		end
	end

	-- A preset's targets as the schedule sets them: the override cleared, the preset named.
	function P:apply_scheduled(p, why)
		local heat, cool = self:targets(p)
		if heat == nil and cool == nil then
			self:say("warn", "preset %s has no heat or cool target; nothing applied", p.name)
			return
		end
		self:say("info", "%s: preset %s, heat %s, cool %s", why, p.name, self:deg(heat), self:deg(cool))
		self:set_active(p.name)
		self.sent.preset = nil
		self:own("user_target", heat, cool, true)
		if self.held.heat == nil or self.held.cool == nil then
			self:say("warn", "preset %s not applied: no targets yet (before the first poll)", p.name)
			self:set_active(nil)
		else
			self:set_weights_preset(p.name) -- D33
		end
		if self.sent.preset == nil then self:send_preset() end
	end

	-- SET_EVENT (TS 130/_173).
	function P:run_event(params)
		self:load_hold()
		local name = tostring(params.PRESET or params.NAME or "")
		if not (self.by_name and self.events) then
			self:say("info", "event %s waits for Control4's preset and event lists", name)
			self.waiting_event = name
			return
		end
		local occ, _, at = presets.in_force(self.events, self:now(), name)
		if occ == nil then -- no list or no event of that preset: the day stands for the occurrence
			occ = string.format("%s|%s", name:lower(), os.date("%Y-%m-%d", self:now()))
		end
		if occ == self.last_occ then
			self:say("info", "event %s sent again (%s): nothing applied", name, occ)
			self.sent.preset = nil
			self:send_preset()
			return
		end
		self.last_occ = occ
		self:keep("occurrence", occ)
		local p = self:find({ NAME = name })
		if not p then
			self:say("warn", "event for preset %s, which is not in the list Control4 sent; nothing applied", name)
			self.sent.preset = nil
			self:send_preset()
			return
		end
		if self.hold == "Permanent" then
			self:say("info", "event %s (%s) recorded; not applied under a permanent hold", p.name, occ)
			self.sent.preset = nil
			self:send_preset()
			return
		end
		if self.hold == "Until Next" and at and self.hold_since and at < self.hold_since then
			self:say("info", "event %s (%s) began before the hold was set; recorded, the hold stays", p.name, occ)
			self.sent.preset = nil
			self:send_preset()
			return
		end
		if self.hold == "Until Next" then self:set_hold("Off", "the next event ends Until Next") end
		self:apply_scheduled(p, "scheduled event " .. occ)
	end

	-- SET_MODE_HOLD (TS 130/_182) and the legacy SET_HOLD_MODE.
	function P:hold_command(params)
		self:load_hold()
		local mode = schedule.mode_of(params.MODE)
		if not mode then
			self:say("warn", "hold %s is not one of %s; refused", tostring(params.MODE), schedule.MODES)
			self.sent.hold = nil
			self:send_hold()
			return
		end
		self.sent.hold = nil -- answered every time
		if mode ~= "Off" then
			self:set_hold(mode, "set in Control4")
			return
		end
		self:set_hold("Off", "set in Control4")
		local occ, name = presets.in_force(self.events, self:now(), nil)
		local p = name and self:find({ NAME = name })
		if p then
			self.last_occ = occ
			self:keep("occurrence", occ)
			self:apply_scheduled(p, "hold off, the event in force")
		else
			self:say("info", "hold off: no event in force; the targets stay")
			self:own("command", "Clear Manual Override", {})
		end
	end
end

return schedule
