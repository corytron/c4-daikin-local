-- Daikin One Local Thermostat (community): the driver core's start, persistence and inputs (docs/design.md sections
-- 4.3, 4.4 start, 4.7 E6 E7 E12 E15 E16, 5.2 start, 6.3).
-- Copyright 2026 Cory Fair. Licensed under the Apache License, Version 2.0.
--
-- The second half of dk.app (its header is the interface): start and stop, the saves of section 4.3, the
-- properties and commands of section 6.3 and the person's inputs. app_start.methods(App, guarded) returns the
-- methods dk.app adds to its class; each public one is wrapped by `guarded` (logged, never raised).

local engine = require("dk.engine")
local sensors = require("dk.sensors")
local client = require("dk.client")
local discovery = require("dk.discovery")
local mdns = require("dk.mdns")
local status = require("dk.app_status")

local M = {}

local floor = math.floor
local NAMES = status.NAMES
local HOUR = 3600       -- section 4.3: saved when a field changes and at least hourly
local SAVE_RETRY = 60   -- a failed save is tried again at most this often
local MIN_INTERVAL = 5  -- the poll interval property's floor (section 9: 30 s is the cadence)
local REMOVE_WAIT = 5   -- removal: the most it waits for the return write's answer (settle 2 s and a request)

local function finite(x)
	return type(x) == "number" and x == x and x ~= math.huge and x ~= -math.huge
end

local function whole(x)
	return finite(x) and x == floor(x)
end

-- A deterministic text of a value, to tell whether a save would change anything.
local function ser(v)
	if type(v) ~= "table" then
		return type(v) .. ":" .. tostring(v)
	end
	local keys = {}
	for k in pairs(v) do
		keys[#keys + 1] = k
	end
	table.sort(keys, function(a, b)
		return tostring(a) < tostring(b)
	end)
	local parts = {}
	for i, k in ipairs(keys) do
		parts[i] = tostring(k) .. "=" .. ser(v[k])
	end
	return "{" .. table.concat(parts, ",") .. "}"
end
M.ser = ser

function M.methods(App, guarded)
	local A = {}

	-- Timers and logs handed to the modules ------------------------------------------------------------------------

	function A:timer(seconds, fn, name)
		local ok, h = self:call("after", seconds, function()
			local ok2, err = pcall(fn)
			if not ok2 then
				self:log("error", "%s: %s", name, tostring(err))
			end
			if self.engine and not self.stopped then
				pcall(self.settle, self)
			end
		end)
		return ok and h or nil
	end

	function A:logtab()
		local t = {}
		for _, level in ipairs({ "error", "warn", "info", "debug" }) do
			t[level] = function(fmt, ...)
				self:log(level, fmt, ...)
			end
		end
		return t
	end

	function A:wall()
		local ok, w = pcall(self.env.wall)
		return ok and finite(w) and w or nil
	end

	-- Persistence (section 4.3, SG13) ------------------------------------------------------------------------------

	function A:get(key)
		local ok, v = self:call("persist_get", key)
		return ok and type(v) == "table" and v or nil
	end

	-- One store: written when its signature changed or an hour has passed; a failure is logged, never raised.
	function A:store(key, sig, build, force)
		local s = self.saves[key]
		local t = self.t
		if not force and sig == s.sig and t - s.at < HOUR then
			return
		end
		if not force and s.fail and t - s.fail < SAVE_RETRY then
			return
		end
		local ok, err = pcall(self.env.persist_set, key, build())
		if ok then
			s.sig, s.at, s.fail = sig, t, nil
		else
			s.fail = t
			self:log("error", "saving %s failed: %s", key, tostring(err))
		end
	end

	function A:save(force)
		local ep = self.engine:persisted()
		self:store("engine", ser(ep), function()
			ep.saved_at = self:wall()
			return ep
		end, force)
		local s = self.sensors
		local sig = ser({ s.value, s.occ, s.occ_eff, self.excluded })
		self:store("sensors", sig, function()
			local ex = {}
			for j in pairs(self.excluded) do
				ex[#ex + 1] = j
			end
			return { saved_at = self:wall(), slots = s:persisted(self.t), excluded = ex }
		end, force)
	end

	-- After every entry point: what is shown, then what is saved.
	function A:settle()
		if not self.started then
			return
		end
		self.status:render(self)
		self:save(false)
	end

	-- Start (section 4.4 start, E6, E15; section 5.2 start) ----------------------------------------------------------

	local function age_of(p, wall)
		if type(p) == "table" and finite(p.saved_at) and wall then
			return wall - p.saved_at
		end
		return nil
	end

	-- The mirror of the targets from the read-only properties (E6); heat above cool is refused at the edge (#51).
	function A:mirror()
		local M_ = NAMES.mirror
		local h, c = status.parse_cc(self.props[M_.heat]), status.parse_cc(self.props[M_.cool])
		if not h or not c or h > c then
			return nil
		end
		return { user_heat = h, user_cool = c, override = self.props[M_.override] == "Yes" }
	end

	function A:new_engine()
		local cfg = {}
		for k, v in pairs(self.ecfg) do
			cfg[k] = v
		end
		return engine.new(cfg)
	end

	function A:make_client()
		local env = self.env
		return client.new({
			transport = function(method, path, body, done)
				return env.transport.request(method, path, body, done)
			end,
			now = function()
				return env.now()
			end,
			after = function(s, fn)
				return self:timer(s, fn, "client timer")
			end,
			decode = function(text)
				return env.json_decode(text)
			end,
			on_poll = self:cb("poll", App.on_poll),
			on_bad_poll = self:cb("bad poll", App.on_bad_poll),
			on_write = self:cb("write answer", App.on_write),
			on_fan = self:cb("fan answer", function(app, ...) return app:_on_fan(...) end),
			on_online = self:cb("online", App.on_online),
			log = function(level, text)
				self:log(level, "%s", text)
			end,
			interval = self.interval,
			may_write = function()
				return (self:may_write()) -- asked again as the write leaves the queue (DF9, E7)
			end,
		})
	end

	function A:make_discovery()
		local env = self.env
		local log = self:logtab()
		local function ms()
			return env.now() * 1000
		end
		local function timer(n, fn)
			return self:timer(n / 1000, fn, "discovery timer")
		end
		self.listener = mdns.listener({
			open = function() return env.mdns.open() end,
			send = function(bytes) return env.mdns.send(bytes) end,
			close = function() return env.mdns.close() end,
			timer = timer, now = ms, log = log,
			pin = function() return self.disc:pin_mac() end,
			accept = function(e) return discovery.thermostat(e) ~= nil end,
			on_heard = function(entries, gone)
				self:clock() -- the core's time, for what a sighting may start
				self.disc:heard(entries, gone)
			end,
		})
		return discovery.new({
			ask = function() return self.listener:ask() end,
			identity = function(address, port, cb)
				self:identity(address, port, self:cb("identity answer", function(_, obj, err)
					cb(obj, err)
				end))
			end,
			now = ms, timer = timer, log = log,
			load = function() return self:get("pin") end,
			save = function(t)
				local ok, err = pcall(env.persist_set, "pin", t or {})
				if not ok then
					self:log("error", "saving the pin failed: %s", tostring(err))
				end
			end,
			siblings = function(mac) return env.siblings(mac) end,
			on_event = self:cb("discovery event", App.on_disc_event),
			on_reset = self:cb("new pick", App.on_reset),
			on_moved = self:cb("moved", App.on_moved),
			on_change = self:cb("discovery change", App.on_disc_change),
		})
	end

	function A:_start()
		if self.started then
			return
		end
		local env = self.env
		local ok, real = pcall(env.now)
		self.real = ok and finite(real) and real or nil
		self.stopped = false
		self.saves = { engine = { at = 0 }, sensors = { at = 0 } }
		self.engine = self:new_engine()
		self.sensors = sensors.new(self:sensor_config(), function(slot)
			self:call("ask_sensor", slot)
			return nil -- the answer comes back through sensor_report
		end)
		local wall = self:wall()
		local pe, ps = self:get("engine"), self:get("sensors")
		if pe and whole(pe.user_heat) and whole(pe.user_cool) and pe.user_heat > pe.user_cool then
			self:log("warn", "the saved targets have heat above cool: not used (#51)")
			pe = nil
		end
		local t = self.t
		self:out(self.engine:start(t, pe, age_of(pe, wall), self:mirror()))
		if ps and type(ps.excluded) == "table" then
			for _, j in ipairs(ps.excluded) do
				if whole(j) and self.weights[j] ~= nil then
					self.excluded[j] = true
				end
			end
			self.sensors:set_config(self:sensor_config())
		end
		self.sensors:start(t, ps and ps.slots, age_of(ps, wall))
		self.client = self:make_client()
		self.disc = self:make_discovery()
		self.allowed, self.processed, self.hold_writes = false, false, false
		self.fan_pick = nil
		self.started = true
		self:arm_tick() -- first: an error below must not leave the core without its tick
		self.status:ui("online", false) -- not connected until the first good poll (K10)
		self.disc:start()
		self:apply_address(true)
		self:sync_target()
	end
	A.start = guarded("start", A._start)

	function A:_stop()
		if not self.started or self.stopped then
			return
		end
		self.stopped = true
		self:save(true)
		if self.tick_timer then
			pcall(self.tick_timer.Cancel, self.tick_timer)
			self.tick_timer = nil
		end
		if self.remove_timer then
			pcall(self.remove_timer.Cancel, self.remove_timer)
			self.remove_timer = nil
		end
		self.remove_seq = nil
		self.client:stop()
		self.disc:stop()
		self.listener:stop()
		self.fan_pick = nil
		self.started = false
		self.running, self.ta, self.tp, self.online, self.allowed = false, nil, nil, nil, false
	end
	A.stop = guarded("stop", A._stop)

	-- Removal from the project (E12, K12): one write back to the person's targets (applied = 0), then stop, when that
	-- write is answered or after REMOVE_WAIT s, whichever comes first. Best effort (controller check C4).
	function A:_remove()
		if not self.started or self.stopped then
			return
		end
		local t = self:clock()
		self.last_seq = nil
		self:out(self.engine:return_to_targets(t))
		if self.last_seq == nil then
			self:log("info", "removal: nothing to return (offline, off or not synced): stopping")
			return self:_stop()
		end
		self.remove_seq = self.last_seq
		self.remove_timer = self:timer(REMOVE_WAIT, function()
			self.remove_timer = nil
			self:log("warn", "removal: the return write was not answered in %d s: stopping", REMOVE_WAIT)
			self:_stop()
		end, "remove")
	end
	A.remove = guarded("remove", A._remove)

	-- The Address and Port properties (DF6): a typed address wins; the pin's address is mirrored into Address. At a
	-- start only an address other than the pin's is applied, so a kept Port value does not turn a found thermostat
	-- into a typed one (which would stop the follow of DF4).
	function A:apply_address(at_start)
		local pa = self.disc:target()
		local a = self.address
		local pin = self.disc.pin -- read-only: discovery offers no accessor for the typed port
		local typed_port = pin and pin.typed_port
		if at_start then
			if (a == nil or a == "") and pa then
				self.status:prop(NAMES.other.address, pa)
				self.address = pa
			elseif a ~= nil and a ~= "" and a ~= pa then
				self.disc:typed(a, self.port)
			end
			return
		end
		if a == nil or (a == pa and self.port == typed_port) then
			return
		end
		self.disc:typed(a, self.port)
	end

	function A:on_reset(why)
		self:log("info", "a different thermostat: the engine starts clean (%s, E7)", tostring(why))
		self:out(self.engine:repinned(self:clock()))
		self.tstat = nil
		self.hold_writes = true -- nothing queued for the old unit reaches the new one before it is read (E7)
	end

	function A:on_moved(address, port, was)
		self:log("info", "the thermostat moved from %s to %s port %s (DF4)", tostring(was), tostring(address),
			tostring(port))
		self.status:prop(NAMES.other.address, address)
		self.address = address
		self:sync_target()
		self.client:poll_now() -- read first (I4)
	end

	-- The person's inputs ---------------------------------------------------------------------------------------------

	local function cc_of(x)
		x = tonumber(x)
		if not finite(x) then
			return nil
		end
		return floor(x + 0.5)
	end

	function A:_user_target(heat, cool, clears)
		local t = self:clock()
		if not self.processed then
			self:log("warn", "user_target %s / %s refused: no poll processed yet, no targets to change",
				tostring(heat), tostring(cool))
			self.status:forget_one("ui.setpoints")
			return
		end
		local now = self.engine:shown()
		local h, c = cc_of(heat), cc_of(cool)
		if (heat ~= nil and not h) or (cool ~= nil and not c) then
			self:log("warn", "user_target: %s / %s is not a temperature", tostring(heat), tostring(cool))
			return
		end
		h, c = h or now.heat, c or now.cool
		local dh, dc = h ~= now.heat, c ~= now.cool
		if not dh and not dc then
			if clears == true then -- the schedule's targets, already in place: the override still clears (#90)
				self:out(self.engine:user_target(t, h, c, "both", true, nil))
			end
			return
		end
		local moved = (dh and dc) and "both" or (dh and "heat" or "cool")
		if h > c then -- #51: never heat above cool; the setpoint the person did not move gives way
			if moved == "heat" then
				c = h
			elseif moved == "cool" then
				h = c
			else
				self:log("warn", "user_target: heat %d above cool %d refused", h, c)
				self.status:forget_one("ui.setpoints")
				return
			end
		end
		self:note("targets_taken", nil)
		self:out(self.engine:user_target(t, h, c, moved, clears == true, nil))
	end
	A.user_target = guarded("user_target", A._user_target)

	local MODE_NAMES = engine.MODES

	function A:_set_mode(m)
		local t = self:clock()
		m = MODE_NAMES[m] or tonumber(m)
		if not whole(m) or m < 0 or m > 4 then
			self:log("warn", "set_mode: %s is not a mode", tostring(m))
			return
		end
		local list = self.poll and self.poll.available_modes
		if list then
			local listed = false
			for _, x in ipairs(list) do
				listed = listed or x == m
			end
			if not listed then -- section 6.1: a mode the thermostat does not list is refused locally
				self:log("warn", "set_mode: the thermostat does not list mode %d", m)
				self.status:forget_one("ui.mode")
				return
			end
		end
		self:note("mode_change_failed", nil)
		self:out(self.engine:mode_changed(t, m))
	end
	A.set_mode = guarded("set_mode", A._set_mode)

	-- Navigator is told the fan again, even though unchanged: it snaps back. That is a pick still on its way
	-- (self.fan_pick, below) or else the thermostat's fan.
	function A:_fan_back()
		local fan = self.fan_pick and self.fan_pick.fan
		if fan == nil then
			fan = self.poll and self.poll.fan
		end
		if fan ~= nil then
			self.status:forget_one("ui.fan")
			self.status:ui("fan", fan)
		end
	end

	-- A fan change from Control4 (section 6.1): a person's act, sent as it is, the fan key alone. The engine
	-- neither sends nor reads the fan; what stops a write stops this too (may_write, DF9, section 7).
	-- The pick is shown at once (#73): self.fan_pick = { fan = f, answered = true once the thermostat said ok }
	-- is what Navigator is told in place of the polled fan, until the first poll after the answer (on_poll) or a
	-- failure, which puts the thermostat's fan back.
	function A:_set_fan(f)
		self:clock()
		f = tonumber(f)
		local answer, why
		if not self.client or not self.running then
			why = "the driver is not running"
		elseif not self.processed then
			why = "no poll of the thermostat is processed yet" -- as a target change is refused
		else
			local ok, reason = self:may_write()
			if ok then
				answer, why = self.client:set_fan(f)
			else
				why = reason or "writes are not allowed now"
			end
		end
		if not answer then
			self:log("warn", "set_fan(%s) refused: %s", tostring(f), tostring(why))
			return self:_fan_back()
		end
		self.fan_pick = { fan = f }
		self:log("info", "fan write %s", tostring(f))
	end

	function A:_on_fan(result, reason, f)
		local pick = self.fan_pick
		local mine = pick ~= nil and pick.fan == f -- else a newer pick waits, with an answer of its own
		if result == "ok" then
			-- The poll that follows the write carries the fan: on_poll drops the pick and sends that fan to
			-- Navigator changed or not, so a thermostat that answered ok and kept its fan does not leave
			-- Navigator on the pick.
			if mine then
				pick.answered = true
			else
				self.status:forget_one("ui.fan")
			end
			return
		end
		self:log("warn", "fan write %s %s (%s)", tostring(f), tostring(result), tostring(reason))
		if mine then
			self.fan_pick = nil
		end
		self:_fan_back()
	end
	A.set_fan = guarded("set_fan", A._set_fan)

	A.sensor_report = guarded("sensor_report", App._sensor_report)
	A.sensor_occupancy = guarded("sensor_occupancy", App._sensor_occupancy)
	A.sensor_unavailable = guarded("sensor_unavailable", App._sensor_unavailable)

	-- The sensor weights of the preset last applied (D33, #98): { t = w, [slot] = w }, or nil for the Composer
	-- weights. They count from the next average.
	A.preset_weights = guarded("preset_weights", function(self, weights, name)
		self.preset.weights = type(weights) == "table" and weights or nil
		self.preset.name = type(name) == "string" and name or nil
	end)

	-- The device names of the slots' sources, { [slot] = name }, for the Room Sensor lines (D35, #100).
	A.source_names = guarded("source_names", function(self, names)
		self.src_names = type(names) == "table" and names or {} -- not source_names: that is this method
	end)

	-- Navigator's own scale (0 °F, 1 °C, nil: the thermostat's), for the Extras rows (D36, #116). Composer's
	-- properties and the thermostat keep the thermostat's units.
	A.show_units = guarded("show_units", function(self, u)
		u = tonumber(u)
		self.nav_units = (u == 0 or u == 1) and u or nil
	end)

	-- Every mDNS datagram of the network lands here, from any host, dozens a second (#67): nothing is done for it
	-- beyond the listener's own bounded work. No clock, no render, no save: an accepted thermostat reaches the
	-- core through on_heard and the discovery's guarded callbacks, which settle.
	function A:mdns_datagram(data)
		local l = self.listener
		if not l then
			return
		end
		local ok, err = pcall(l.received, l, nil, nil, data, nil)
		if not ok then
			self:log("error", "mdns_datagram: %s", tostring(err))
		end
	end

	-- What Director says of the discovery binding (OnConnectionStatusChanged, #127).
	function A:mdns_status(state)
		if self.listener then
			pcall(self.listener.status, self.listener, state)
		end
	end

	function A:_refresh_ui()
		self.status:forget()
	end
	A.refresh_ui = guarded("refresh_ui", A._refresh_ui)

	-- Properties (section 6.3) ----------------------------------------------------------------------------------------

	-- A new engine configuration: checked by building an engine, then handed to the running engine, which keeps its
	-- state (the back-off of E4 included).
	function A:engine_set(key, value)
		local old = self.ecfg[key]
		self.ecfg[key] = value
		local ok, e = pcall(self.new_engine, self)
		if not ok then
			self.ecfg[key] = old
			self:log("warn", "engine setting %s = %s refused: %s", key, tostring(value), tostring(e))
			return
		end
		if key == "averaging" then
			self.averaging = value
		end
		if self.started then
			self.engine:set_config(self.ecfg)
		end
	end

	function A:sensors_set(key, value)
		local old = self.scfg[key]
		self.scfg[key] = value
		local ok, err = pcall(sensors.new, self:sensor_config(), function() end)
		if not ok then
			self.scfg[key] = old
			self:log("warn", "sensor setting %s = %s refused: %s", key, tostring(value), tostring(err))
			return
		end
		if self.started then
			self.sensors:set_config(self:sensor_config())
		end
	end

	function A:slot_weight(j, value)
		local w = tonumber(value)
		local old = self.weights[j]
		self.weights[j] = (whole(w) and w >= 0 and w <= 10) and w or nil
		if self.weights[j] == nil then
			self.excluded[j] = nil
		end
		local ok, err = pcall(sensors.new, self:sensor_config(), function() end)
		if not ok then
			self.weights[j] = old
			self:log("warn", "slot %d weight %s refused: %s", j, tostring(value), tostring(err))
		elseif self.started then
			self.sensors:set_config(self:sensor_config())
		end
	end

	-- Occupied Rooms (D35) in a dealer's words; the older Occupancy Rule values are still taken.
	local RULES = { None = "none", Triple = "triple", Only = "only",
		["Count the same"] = "none", ["Count more"] = "triple", ["Only occupied rooms"] = "only" }

	function A:_property_changed(name, value)
		local O = NAMES.other
		self.props[name] = value
		local key = NAMES.engine[name]
		if key then
			local v = tonumber(value)
			if whole(v) and v >= 0 then
				self:engine_set(key, v)
			else
				self:log("warn", "%s: %s is not a whole number", name, tostring(value))
			end
			return
		end
		local choice = NAMES.engine_choice[name] or NAMES.sensors_choice[name]
		if choice then
			local v = choice[2][value]
			if v == nil then
				self:log("warn", "%s: %s is not one of its values", name, tostring(value))
			elseif NAMES.engine_choice[name] then
				self:engine_set(choice[1], v)
			else
				self:sensors_set(choice[1], v)
			end
			return
		end
		key = NAMES.sensors[name]
		if key then
			local v = tonumber(value)
			if whole(v) then
				self:sensors_set(key, v)
			end
			return
		end
		local slot = type(name) == "string" and tonumber(name:match("^Slot (%d+) Weight$") or "")
		if slot and slot >= 1 and slot <= sensors.N then
			self:slot_weight(slot, value)
		elseif name == O.nmin then
			self:sensors_set("nmin", whole(tonumber(value)) and tonumber(value) or nil)
		elseif name == O.occupancy then
			self.preset.rule = RULES[value] or "none"
		elseif name == O.force then
			self.force_tstat = value == "Yes"
		elseif name == O.interval then
			local v = tonumber(value)
			if whole(v) and v >= MIN_INTERVAL then
				self.interval = v
				if self.client then
					self.client.interval = v -- the client reads it at each poll
				end
			end
		elseif name == O.address or name == O.port then
			if name == O.address then
				self.address = type(value) == "string" and value or ""
			else
				self.port = tonumber(value)
			end
			if self.started then
				self:apply_address(false)
			end
		elseif name == O.found then
			if self.started and type(value) == "string" and value ~= "" then
				self.disc:pick(value, self:cb("pick", function(_, ok, why)
					self:log(ok and "info" or "warn", "pick %s%s", ok and "done" or "refused: ", ok and "" or tostring(why))
				end))
			end
		end
	end
	A.property_changed = guarded("property_changed", A._property_changed)

	-- Commands (section 6.3) ------------------------------------------------------------------------------------------

	local function slot_of(params)
		local j = type(params) == "table" and tonumber(params.Slot or params.SLOT or params.slot)
		return whole(j) and j >= 1 and j <= sensors.N and j or nil
	end

	function A:_command(name, params)
		local C = NAMES.commands
		local t = self:clock()
		local e = self.engine
		if name == C.averaging_on or name == C.averaging_off then
			local on = name == C.averaging_on
			self.status:prop("Averaging", on and "On" or "Off")
			self:engine_set("averaging", on)
		elseif name == C.clear_override then
			local s = e:shown()
			self:out(e:user_target(t, s.heat, s.cool, "both", true, nil))
		elseif name == C.include or name == C.exclude or name == C.clear_slot then
			local j = slot_of(params)
			if not j then
				self:log("warn", "%s needs a slot 1 to %d", name, sensors.N)
			elseif name == C.clear_slot then
				self.sensors:clear(j)
			else
				self.excluded[j] = (name == C.exclude and self.weights[j] ~= nil) or nil
				self.sensors:set_config(self:sensor_config())
			end
		elseif name == C.poll then
			if self.running then
				self.client:poll_now()
			end
		elseif name == C.return_targets then
			self:out(e:return_to_targets(t))
		elseif name == C.take_targets then
			self:out(e:take_targets(t))
			self:note("old_state", nil)
			if self.running then
				self.client:poll_now()
			end
		elseif name == C.take_over then
			self.disc:take_over()
		elseif name == C.resume then
			self:out(e:resume(t))
		elseif name == C.accept_api then
			local v = type(params) == "table" and (params.Version or params.VERSION) or self.disc:info().api_ver
			if not self.disc:accept_api(v) then
				self:log("warn", "API version %s not accepted: it is not the pinned thermostat's", tostring(v))
			end
		else
			self:log("warn", "unknown command %s", tostring(name))
		end
	end
	A.command = guarded("command", A._command)

	return A
end

return M
