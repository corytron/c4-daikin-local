-- Daikin One Local Thermostat (community): the driver core (docs/design.md sections 3, 4.3, 4.4, 4.7, 5.2, 6, 7).
-- Copyright 2026 Cory Fair. Licensed under the Apache License, Version 2.0.
--
-- Ties the four finished modules together: dk.engine (the comfort engine), dk.sensors (the sensor manager),
-- dk.client (the Local API client and its queue) and dk.discovery with dk.mdns (find, pin and follow the
-- thermostat). It owns the engine's clock (E9), persistence (section 4.3, SG13), the start rules (section 4.4
-- start, E6, E15) and what Control4 shows (section 6, through dk.app_status). Pure Lua 5.1: no `C4:` call;
-- everything outside comes in through `env`, so it runs under plain lua5.1 with fakes. Nothing here writes to the
-- thermostat except the engine's sends, and none goes out while discovery:writes_allowed() is false (DF9, DF7).
-- Every entry point and every callback from outside is wrapped: an error is logged and the loop goes on.
--
--   local app = require("dk.app")
--   local core = app.new(env)
--
-- env (every function is called through pcall):
--   env.now()                      seconds, monotonic (fractions allowed)
--   env.wall()                     wall-clock seconds (saved_at, the age of a save)
--   env.after(seconds, fn)         -> handle with :Cancel()
--   env.persist_get(key)           -> table or nil;  env.persist_set(key, table)
--                                  keys used: "engine", "sensors", "pin", "fan_run"
--   env.set_property(name, text), env.set_variable(name, value), env.fire_event(name), env.log(level, text)
--                                  level: "error", "warn", "info", "debug"
--   env.json_decode(text)          may raise or answer nil
--   env.transport                  a dk.transport-like object: .request(method, path, body, done) (a plain
--                                  function field, as dk.transport has it) and :set_target(address, port)
--   env.mdns                       { open = fn() -> bool, send = fn(bytes) -> bool, close = fn() }: the multicast
--                                  binding as dk.mdns.listener takes it (mdns.socket(binding) gives exactly this)
--   env.siblings(mac12)            -> { name, ... }: other instances that publish this MAC (DF7)
--   env.ui                         what the proxy shows, one method each, all idempotent; temperatures in cC:
--                                  temperature(cC or nil), setpoints(heat_cC, cool_cC), mode(m), modes(list),
--                                  state(s), fan(f), humidity(h or nil), online(bool),
--                                  limits(hmin, hmax, cmin, cmax), delta(cC), units(0 or 1), message(text or nil),
--                                  averaging(bool) (optional: called at start and whenever averaging changes),
--                                  override(bool) (optional: the manual override, for hold; #90).
--                                  No setpoints are sent before the engine has targets (a new install's first poll)
--   Optional additions (local/app-interface-changes.md):
--   env.new_transport()            -> another dk.transport-like object, for discovery's GET / at an address that
--                                  is not the polled one (a pick, a follow); without it such a read fails
--   env.ask_sensor(slot)           asks a slot's source for its value (SG6, SG14); the answer comes back later
--                                  through core:sensor_report
--   env.ui.rooms(list)             the Rooms rows of the Extras, "key=text": avg, a slot number, t (D34); called
--                                  at every poll and on a change, and sent each time (#135)
--   env.found_list(rows)           Found Thermostats' rows, a list of texts (a list property: C4:UpdatePropertyList)
--
-- Methods the Control4 side calls:
--   core:start()                   late init: restore, start discovery and the client. Call property_changed for
--                                  every property first, the read-only mirror ones included (Heat Target, Cool
--                                  Target, Override Held): they are the mirror of section 4.4 start
--   core:stop()                    driver destroyed or updated: save, stop timers; immediate. start() may follow
--   core:remove()                  removal from the project (E12): one write back to the person's targets, then
--                                  stop when it is answered or after 5 s, whichever is first (best effort)
--   core:user_target(heat_cC or nil, cool_cC or nil, clears)   a change from Navigator, programming, a preset or
--                                  the schedule; nil keeps it. clears true (the schedule, hold off) also clears the
--                                  manual override (#90).
--                                  Refused (logged) until the engine has processed a poll: no targets yet
--   core:set_mode(m)               m: the API's mode, 0 off, 1 heat, 2 cool, 3 auto, 4 emergency heat
--   core:set_fan(f)                0 auto, 1 on, 2 circulate: written as the fan key alone (section 6.1). ui.fan(f)
--                                  is sent at once; a change that fails sends the thermostat's fan again.
--                                  3 is the three-hour run (dk.fan, #142): On, then the fan from before
--   core:sensor_report(slot, value, scale, info)   scale "C", "F" or "F10" (tenths of °F); converted to cC (SG3).
--                                  info is reserved, optional and ignored: { last_known = bool, timestamp = seconds }
--   core:sensor_occupancy(slot, bool)
--   core:preset_weights(table or nil, name)   the sensor weights of the preset last applied, { t = w, [slot] = w },
--                                  and its name (D33, D34)
--   core:sensor_unavailable(slot, why)   why optional: "source missing", "own device", "unbound", "unavailable";
--                                  "source missing" fires "Sensor Source Missing", at most once per slot per hour
--   core:property_changed(name, value)       every input property of section 6.3 (names: app.NAMES)
--   core:command(name, params)     the commands of section 6.3 (app.NAMES.commands); params.Slot for a slot
--   core:mdns_datagram(data)       bytes heard on the multicast binding
--   core:mdns_status(state)        what Director says of that binding: "ONLINE" or "OFFLINE"
--   core:refresh_ui()              the proxy asked for everything again
--
-- Writes: the client asks again, as each write leaves its queue, whether writes are allowed (dk.client may_write),
-- so a write waiting when identity falls in doubt or another thermostat is picked never goes out (DF9, E7).
-- Presets, the schedule and hold are dk/proxy.lua's and dk/schedule.lua's: a preset's targets reach the core through
-- user_target (#88, #90), its sensor weights through preset_weights (#98).

local sensors = require("dk.sensors")
local client = require("dk.client")
local discovery = require("dk.discovery")
local status = require("dk.app_status")
local app_start = require("dk.app_start")
local fan = require("dk.fan")

local app = {}
app.NAMES = status.NAMES

local floor = math.floor
local N = sensors.N
local EV = status.NAMES.events

local App = {}
App.__index = App

local function finite(x)
	return type(x) == "number" and x == x and x ~= math.huge and x ~= -math.huge
end

function App:log(level, fmt, ...)
	local ok, text = pcall(string.format, fmt, ...)
	pcall(self.env.log, level, "dk.app: " .. (ok and text or tostring(fmt)))
end

-- An env function through pcall: ok and its result.
function App:call(name, ...)
	local fn = self.env[name]
	if type(fn) ~= "function" then
		return false, nil
	end
	local ok, result = pcall(fn, ...)
	if not ok then
		self:log("error", "env.%s failed: %s", name, tostring(result))
	end
	return ok, result
end

-- Every entry point: the work, then what is shown and saved, each under pcall (section 7: the loop goes on).
local function guarded(name, fn)
	return function(self, ...)
		local ok, err = pcall(fn, self, ...)
		if not ok then
			self:log("error", "%s: %s", name, tostring(err))
		end
		if self.engine then
			local ok2, err2 = pcall(self.settle, self)
			if not ok2 then
				self:log("error", "%s, after: %s", name, tostring(err2))
			end
		end
	end
end

-- A callback handed to a module or a timer, wrapped the same way.
function App:cb(name, fn)
	local g = guarded(name, fn)
	return function(...)
		return g(self, ...)
	end
end

-- The clock (E9) -------------------------------------------------------------------------------------------------

-- The engine's now: real time since the last look, clamped to between 0 and three poll intervals. A larger gap is
-- `offline` to the engine and `gap` to the sensors, whose ages take the part the clock did not count.
function App:clock()
	local ok, real = pcall(self.env.now)
	if not ok or not finite(real) then
		return self.t
	end
	local d = real - (self.real or real)
	self.real = real
	if d < 0 then
		d = 0
	end
	local limit = 3 * self.interval
	local lost = 0
	if d > limit then
		lost, d = d - limit, limit
	end
	self.tf = self.tf + d
	self.t = floor(self.tf)
	if lost > 0 and self.engine then
		self:log("warn", "a gap of %d s in the clock: offline, then read first (E9)", floor(lost + limit))
		self:out(self.engine:offline(self.t))
		self.sensors:gap(self.t, floor(lost + 0.5))
		self.tstat = nil
	end
	return self.t
end

-- Engine results -------------------------------------------------------------------------------------------------

local NOTE_ORDER = { "old_state", "targets_taken", "targets_do_not_fit", "mode_change_failed", "too_few" }

function App:note(key, text)
	for _, n in ipairs(self.notes) do
		if n.key == key then
			n.text = text
			return
		end
	end
end

-- The engine's reports (engine.REPORTS) become events, notes and log lines (section 6.3).
function App:reports(list)
	local seen = {}
	for _, r in ipairs(list or {}) do
		seen[r] = true
	end
	local F = function(ev)
		self.status:event(ev)
	end
	if seen.manual_change then
		self:log("info", "setpoints changed outside Control4%s%s", seen.for_auto and " (for auto)" or "",
			seen.while_off and " while the mode was off: targets take the thermostat's numbers" or ": targets follow")
	end
	if seen.write_lost then
		self:log("warn", "a write was not seen to land")
	end
	if seen.offset_at_clamp then
		F(EV.clamp)
	end
	if seen.no_fresh_sensors then
		F(EV.no_fresh)
	end
	if seen.changed_offline then
		F(EV.changed_offline)
	end
	if seen.not_accepting or seen.write_refused then
		F(EV.not_accepting)
	end
	if seen.another_writer then
		F(EV.writer)
	end
	if seen.old_state then
		F(EV.old_state)
		self:note("old_state", "started from old state: Take Targets From Thermostat is offered")
	end
	if seen.state_rebuilt or seen.targets_taken then
		self:note("old_state", nil)
		self:log("info", seen.state_rebuilt and "state rebuilt from the thermostat" or "targets taken from the thermostat")
	end
	if seen.targets_taken then
		self:note("targets_taken", "targets taken from the thermostat: check them")
	end
	if seen.targets_do_not_fit then
		self:note("targets_do_not_fit", "targets do not fit the limits")
	end
	if seen.mode_change_failed then
		self:note("mode_change_failed", "mode change failed")
	end
	if seen.origin_unknown then
		self:log("info", "origin unknown at the first poll after a start: offset re-read (E6)")
	end
end

-- One engine event's (send, reports).
function App:out(send, reps)
	self:reports(reps)
	if send then
		self:dispatch(send)
	end
end

-- A send to the client: only while discovery allows writes (DF9, DF7, DF11).
function App:dispatch(send)
	local t = self.t
	local allowed, why = self:may_write()
	if not allowed then
		self:log("error", "a send while writes are stopped (%s): not sent", tostring(why))
		self.engine:write_failed(t)
		self.engine:offline(t)
		return
	end
	self:note("targets_do_not_fit", nil)
	local answer, seq = self.client:write(send)
	local units = self.poll and self.poll.units
	local text = send.mode == 0 and "mode off" or string.format("%s / %s%s", status.deg(send.heat, units),
		status.deg(send.cool, units), send.mode and (", mode " .. send.mode) or "")
	if not answer then
		self:log("warn", "write not queued: %s", tostring(seq))
		self.last_write = text .. ": not sent (" .. tostring(seq) .. ")"
		self.engine:write_failed(t) -- the newest send: the next poll decides
		return
	end
	self.last_write = text .. ": sent"
	self.last_seq = seq
	self:log("info", "write %s (average %s, thermostat reads %s)", text, status.deg(self.tavg, units),
		status.deg(self.tstat, units))
end

-- Whether a write may go out now: discovery allows it (DF9, DF7, DF11) and, after a different pick, the engine
-- has read the new unit (E7). The client asks this again as each write leaves its queue.
function App:may_write()
	if self.hold_writes then
		return false, "a new thermostat: waiting for its first poll"
	end
	return self.disc:writes_allowed()
end

-- The client ------------------------------------------------------------------------------------------------------

-- Settings changed at the thermostat (section 7, T23, T26): logged and an event; the grid follows in the engine.
function App:settings_seen(poll)
	local last = self.poll
	if last and (last.units ~= poll.units or last.delta ~= poll.delta) then
		self:log("info", "settings changed at the thermostat: tempUnits %s -> %s, setpointDelta %s -> %s",
			tostring(last.units), tostring(poll.units), tostring(last.delta), tostring(poll.delta))
		self.status:event(EV.settings)
	end
end

-- Debug Mode (#63): what a poll showed, as one line with the fields that differ from the last such line; nothing
-- when nothing changed, so a quiet house logs nothing per poll.
local SEEN = {
	{ "tstat", "reads", true }, { "heat", "heat", true }, { "cool", "cool", true }, { "mode", "mode" },
	{ "state", "state" }, { "fan", "fan" }, { "humidity", "humidity" }, { "average", "average", true },
}

function App:poll_seen(poll, tavg, used)
	local last, now, parts = self.seen or {}, {}, {}
	for _, f in ipairs(SEEN) do
		local key, v = f[1], poll[f[1]]
		if key == "average" then
			v = tavg
		end
		now[key] = v
		if v ~= last[key] then
			parts[#parts + 1] = f[2] .. " " .. (f[3] and status.deg(v, poll.units) or tostring(v))
		end
	end
	now.used = used
	if used ~= last.used then
		parts[#parts + 1] = used and "used by the engine" or "read only"
	end
	self.seen = now
	if #parts > 0 then
		self:log("debug", "poll: %s", table.concat(parts, ", "))
	end
end

function App:on_poll(poll)
	local t = self:clock()
	self.disc:poll_result(true, poll)
	self:settings_seen(poll)
	self.poll = poll
	self.status:forget_one("ui.rooms") -- the Extras rows go out at every poll, changed or not (#135)
	if self.fan_pick and self.fan_pick.answered then -- the poll after a fan write: the thermostat's fan is shown
		self.fan_pick = nil
		self.status:forget_one("ui.fan")
	end
	local allowed, why = self.disc:writes_allowed()
	-- §5.2 tick: the reading of a poll the engine processes, none from one it does not.
	local tstat = allowed and poll.tstat or nil
	self.sensors:tick(t, tstat)
	local tavg, use, _, used_t = self.sensors:average(t, self.preset, tstat)
	self.tavg = tavg
	self.avg_use, self.avg_t = {}, used_t == true -- what the last average counted, for the Rooms rows (D34)
	for _, j in ipairs(use or {}) do self.avg_use[j] = true end
	self:drain()
	self:poll_seen(poll, tavg, allowed and true or false)
	if not allowed then
		-- Read only: the unit answering may not be ours, so its setpoints are not the engine's (DF9).
		self:log("debug", "poll not used by the engine: %s", tostring(why))
		self.engine:bad_poll()
		self.tstat = nil
		self:reconfirm(t, why)
		return
	end
	self.tstat = poll.tstat
	self.processed, self.hold_writes = true, false
	if (self.engine.fails or 0) == 0 then
		self.refusal = nil
	end
	self:fan_poll(t, poll.fan)
	self:out(self.engine:poll(t, poll.mode, poll.heat, poll.cool, poll.tstat, poll.limits, poll.delta, poll.units,
		tavg))
end

function App:on_bad_poll(reason, kind)
	local t = self:clock()
	if kind == "api" then
		self.disc:poll_result(false, "api_changed") -- DF11: "API changed" is handled as offline
	elseif kind == "failed" or kind == "unreadable" then
		self.disc:poll_result(false, reason) -- nothing, or not the thermostat's JSON, answered (DF4, T14)
	end
	self:out(self.engine:bad_poll(t))
	self.tstat = nil
end

-- DF2, DF9: a GET / that failed (the thermostat was down at load) is asked again on a good poll, at most once per
-- poll interval, so writes do not stay off for good.
function App:reconfirm(t, why)
	if type(why) ~= "string" or not why:find("^not confirmed") then
		return
	end
	local r = self.disc.reading -- read-only: a GET / in flight (discovery gives it up after READ_MS)
	local ok, now = pcall(self.env.now)
	if r and not (ok and finite(now) and now * 1000 - r.at >= discovery.READ_MS) then
		return
	end
	if self.reconfirm_at and t - self.reconfirm_at < self.interval then
		return
	end
	self.reconfirm_at = t
	self:log("info", "the thermostat answers polls: its identity is read again")
	self.disc:confirm_pinned("poll")
end

function App:on_online(online)
	local t = self:clock()
	local was = self.online
	self.online = online
	if not online then
		self:out(self.engine:offline(t))
		self.tstat = nil
		self.status:event(EV.offline)
	elseif was == false then
		self.status:event(EV.online)
	end
end

-- Answers to writes go to the engine only when `latest` (#51; section 4.4 "The client").
function App:on_write(result, reason, seq, latest)
	local t = self:clock()
	if self.remove_seq ~= nil and seq == self.remove_seq then
		self.remove_seq = nil
		self:timer(0, function() self:_stop() end, "remove") -- E12: answered; stop outside the client's callback
	end
	if result == "ok" then
		self.last_write = (self.last_write or ""):gsub(": .*$", "") .. ": accepted"
	else
		self.last_write = (self.last_write or ""):gsub(": .*$", "") .. ": " .. tostring(result) .. " ("
			.. tostring(reason) .. ")"
	end
	if not latest then
		self:log("debug", "answer to an older write (%s): the next poll judges it", tostring(result))
		return
	end
	if result == "ok" then
		self.refusal = nil
		self:out(self.engine.write_ok())
	elseif result == "refused" then
		self.refusal = reason
		self:out(self.engine:write_refused(t, reason))
	else
		self:out(self.engine:write_failed(t))
	end
end

-- Discovery -------------------------------------------------------------------------------------------------------

-- The transport follows discovery's target; the client runs while there is one (DF6).
function App:sync_target()
	local address, port = self.disc:target()
	if address ~= self.ta or port ~= self.tp then
		self.ta, self.tp = address, port
		local tr = self.env.transport
		local ok, err = pcall(tr.set_target, tr, address, port)
		if not ok then
			self:log("error", "set_target failed: %s", tostring(err))
		end
		if address and not self.running then
			self.running = true
			self.client:start()
		elseif address then
			-- A new address: what is in flight or waiting was for the old one. stop() drops a late answer (a poll of
			-- the old unit must not pass for the new one's first, E7, DF4) and the waiting write; start() reads first.
			self.client:stop()
			self.client:start()
		elseif self.running then
			self.running = false
			self.client:stop()
		end
	end
end

-- GET / for discovery (DF2, DF4, DF9): through the client at the polled address, else on a transport of its own.
function App:identity(address, port, cb)
	local want_a, want_p = self.disc:target()
	if address == want_a and port == want_p then
		self:sync_target()
		self.client:identity(function(info, why)
			cb(info, why)
		end)
		return
	end
	local ok, tr = self:call("new_transport")
	if not ok or type(tr) ~= "table" then
		cb(nil, "no transport for another address")
		return
	end
	tr:set_target(address, port)
	tr.request("GET", "/", nil, function(code, body, err, detail)
		if type(code) == "number" and code >= 200 and code <= 299 then
			local info, why = client.parse_identity(body, self.env.json_decode)
			cb(info, why)
		else
			cb(nil, tostring(detail or err or ("HTTP " .. tostring(code))))
		end
	end)
end

local DISC_EVENTS = {
	identity_in_doubt = EV.doubt, same_thermostat = EV.same, firmware_changed = EV.version,
	api_version_changed = EV.version,
}

function App:on_disc_event(name, args)
	local t = self:clock()
	if DISC_EVENTS[name] then
		self.status:event(DISC_EVENTS[name])
	end
	if name == "identity_in_doubt" or name == "same_thermostat" then
		self:out(self.engine:offline(t)) -- nothing is sent until a poll is processed while writes are allowed
	elseif name == "picked" or name == "address_changed" then
		self:log("info", "%s: %s", name, tostring(args and (args.to or args.address)))
		local address = self.disc:target()
		self.status:prop(status.NAMES.other.address, address or "")
		self.address = address
	end
end

function App:on_disc_change()
	self:sync_target()
	local allowed = self.disc:writes_allowed()
	if self.allowed and not allowed then
		self:out(self.engine:offline(self.t)) -- read first once writes are allowed again
	elseif allowed and not self.allowed and self.running then
		self.client:poll_now() -- confirmed: the engine reads now, not an interval later
	end
	self.allowed = allowed
end

-- Sensors (section 5.2) ---------------------------------------------------------------------------------------------

function App:sensor_config()
	local cfg = {}
	for k, v in pairs(self.scfg) do
		cfg[k] = v
	end
	cfg.slots = {}
	for j = 1, N do
		local w = self.weights[j]
		if w ~= nil then
			cfg.slots[j] = { weight = w, excluded = self.excluded[j] == true } -- out whatever a preset says (D33)
		end
	end
	return cfg
end

function App:drain()
	for _, ev in ipairs(self.sensors:drain()) do
		if ev.kind == "stale" then
			self.status:event(EV.stale)
		elseif ev.kind == "recovered" then
			self.status:event(EV.recovered)
		elseif ev.kind == "too_few" then
			self:log("warn", "too few sensors: %d of %d", ev.count or 0, ev.nmin or 0)
		end
		if ev.slot then
			self:log("info", "slot %d: %s", ev.slot, ev.kind)
		end
	end
	local any = next(self.weights) ~= nil -- with no slot in use, there is nothing to be too few of
	self:note("too_few", any and self.sensors.few_since and "too few sensors" or nil)
end

-- SG3: the scale is stated, never guessed.
local SCALES = {
	C = function(v) return v * 100 end,
	F = function(v) return (v - 32) * 500 / 9 end,
	F10 = function(v) return (v / 10 - 32) * 500 / 9 end,
}

-- `_info` is reserved ({ last_known = bool, timestamp = seconds }) and not used yet.
function App:_sensor_report(slot, value, scale, _info)
	local t = self:clock()
	local conv = SCALES[scale]
	local x = tonumber(value)
	if not conv then
		self:log("warn", "slot %s: scale %s is not C, F or F10: not used", tostring(slot), tostring(scale))
		return
	end
	if finite(x) then
		x = floor(conv(x) + 0.5)
		self:log("debug", "slot %s reports %s", tostring(slot), status.deg(x, self.poll and self.poll.units))
	else
		x = value -- not a number: the manager keeps the slot as it was (SG1)
		self:log("debug", "slot %s: a report that is no number (%s): the slot stays as it was", tostring(slot),
			tostring(value))
	end
	self.sensors:report(t, slot, x)
	self:drain()
end

function App:_sensor_occupancy(slot, occupied)
	self.sensors:occupancy(self:clock(), slot, occupied and true or false)
end

-- why: nil, "source missing", "own device", "unbound" or "unavailable". "source missing" also fires the event of
-- section 6.3, at most once per slot per hour.
function App:_sensor_unavailable(slot, why)
	local t = self:clock()
	self.sensors:unavailable(t, slot)
	self:drain()
	if why == "source missing" then
		local last = self.missing_at[slot]
		if last == nil or t - last >= 3600 then
			self.missing_at[slot] = t
			self.status:event(EV.missing)
		end
		self:log("warn", "slot %s: the sensor's source is missing", tostring(slot))
	elseif why ~= nil then
		self:log("info", "slot %s unavailable: %s", tostring(slot), tostring(why))
	end
end

-- The tick: every poll interval, whether or not the thermostat answers (section 5.2 tick, E9).
function App:tick()
	self:arm_tick() -- first: an error below must not stop the tick
	local t = self:clock()
	self.sensors:tick(t, self.tstat)
	self.sensors:rejoin_asks(t)
	self:drain()
end

function App:arm_tick()
	if self.stopped then
		return
	end
	local ok, h = self:call("after", self.interval, self:cb("tick", App.tick))
	self.tick_timer = ok and h or nil
end

for _, part in ipairs({ app_start, fan }) do
	for k, v in pairs(part.methods(App, guarded)) do
		App[k] = v
	end
end

function app.new(env)
	assert(type(env) == "table", "dk.app.new needs its env")
	local self = setmetatable({
		env = env, t = 0, tf = 0, real = nil, interval = client.DEFAULTS.interval,
		ecfg = {}, scfg = {}, weights = {}, excluded = {}, preset = { set = "all", rule = "none" },
		props = {}, notes = {}, missing_at = {}, src_names = {}, averaging = true, force_tstat = false,
	}, App)
	for i, key in ipairs(NOTE_ORDER) do
		self.notes[i] = { key = key }
	end
	self.status = status.new(env)
	return self
end

app.SCALES = SCALES -- SG3, for the specs

return app
