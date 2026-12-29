-- dk.app: the driver core (docs/design.md sections 4.3, 4.4 start, 4.7 E6 E7 E9 E12 E15 E16, 5.2, 6, 7; #51).
-- Copyright 2026 Cory Fair. Licensed under the Apache License, Version 2.0.
--
-- Every env function is a fake: a virtual clock and scheduler, a wall clock, a store, a thermostat behind a fake
-- transport that answers GET /, GET /query/info and POST /control, and recorders for the UI, properties, variables
-- and events. Placeholders only: the thermostat is 10.0.2.180 / 00:00:5E:00:53:D1, named "Room A".

local json = require("dkjson")
local app = require("dk.app")

local A_IP, A12 = "10.0.2.180", "00005e0053d1"
local E = app.NAMES.events

local function decode(text)
	local value, _, err = json.decode(text)
	if err then
		error(err)
	end
	return value
end

-- The world ---------------------------------------------------------------------------------------------------------

local function world(opts)
	opts = opts or {}
	local w = {
		now = opts.now or 1000, wall = opts.wall or 1.8e9, timers = {}, store = opts.store or {},
		ui = {}, ui_calls = {}, reqs = {}, post_at = {}, props = {}, vars = {}, events = {}, logs = {}, posts = {}, asks = {},
		-- the thermostat, in the API's own floats (68 °F heat, 76 °F cool, heat mode)
		th = {
			name = "Room A", mode = 1, availableModes = { 0, 1, 2, 3, 4 }, state = 5, fan = 0, fanState = 0,
			tempUnits = 0, spaceTemp = 20.0, heatSetpoint = 20.0, coolSetpoint = 24.4, heatSetpointMin = 10,
			heatSetpointMax = 30.2, coolSetpointMin = 12, coolSetpointMax = 32.2, setpointDelta = 2, spaceHum = 45,
		},
		down = false, refuse = nil, fail_writes = false, delay = 0.05,
	}

	local function after(s, fn)
		local t = { at = w.now + s, fn = fn }
		t.Cancel = function(self) self.cancelled = true end
		w.timers[#w.timers + 1] = t
		return t
	end
	w.after = after

	-- Runs the timers due within `dt` seconds, in order.
	function w.advance(dt)
		local target = w.now + dt
		while true do
			local best, bi
			for i, t in ipairs(w.timers) do
				if not t.cancelled and t.at <= target and (best == nil or t.at < best.at) then
					best, bi = t, i
				end
			end
			if not best then
				break
			end
			table.remove(w.timers, bi)
			w.now = math.max(w.now, best.at)
			best.fn()
		end
		w.now = target
	end

	local function answer(method, path, body)
		local th = w.th
		if w.down or (w.info_down and path == "/query/info") then
			return nil, nil, "timeout", "timeout"
		end
		if method == "GET" and path == "/" then
			return 200, json.encode({ model = "ONETOUCH", api_ver = 1, firmware = "4.1.6", brand = "DK" })
		elseif method == "GET" and path == "/query/info" then
			return 200, json.encode(th)
		elseif method == "POST" and path == "/control" then
			w.posts[#w.posts + 1] = body
			w.post_at[#w.post_at + 1] = w.transport.address
			if w.ignore_writes then
				return 200, "" -- accepted and never applied: a lost write
			end
			if w.fail_writes then
				return 500, ""
			end
			if w.refuse then
				return 200, json.encode({ error = true, reason = w.refuse })
			end
			for k, v in body:gmatch("([%w]+)=([%-%d%.]+)") do
				th[k] = tonumber(v)
			end
			return 200, ""
		end
		return 404, ""
	end

	w.transport = {
		request = function(method, path, body, done)
			w.reqs[#w.reqs + 1] = { method = method, path = path, address = w.transport.address, down = w.down }
			after(w.delay, function()
				done(answer(method, path, body))
			end)
		end,
		set_target = function(self, address, port)
			self.address, self.port = address, port
		end,
	}

	w.env = {
		now = function() return w.now end,
		wall = function() return w.wall + w.now end,
		after = after,
		persist_get = function(key) return w.store[key] end,
		persist_set = function(key, t)
			if w.store_fails then
				error("flash full")
			end
			w.store[key] = json.decode(json.encode(t)) -- a copy, as PersistData keeps it
		end,
		set_property = function(name, text) w.props[name] = text end,
		set_variable = function(name, value) w.vars[name] = value end,
		fire_event = function(name) w.events[#w.events + 1] = name end,
		log = function(level, text) w.logs[#w.logs + 1] = level .. " " .. text end,
		json_decode = decode,
		transport = w.transport,
		mdns = { open = function() return true end, send = function() return true end, close = function() end },
		siblings = function() return {} end,
		ask_sensor = function(slot) w.asks[#w.asks + 1] = slot end,
		new_transport = function() -- GET / at another address: answers for any unit
			return {
				set_target = function(self, address, port) self.address, self.port = address, port end,
				request = function(_, _, _, done)
					after(w.delay, function()
						done(200, json.encode({ model = "ONETOUCH", api_ver = 1, firmware = "4.1.6" }))
					end)
				end,
			}
		end,
		ui = setmetatable({}, {
			__index = function(_, name)
				return function(...)
					w.ui_calls[name] = (w.ui_calls[name] or 0) + 1
					w.ui[name] = { ... }
				end
			end,
		}),
	}
	if opts.pin ~= false and w.store.pin == nil then
		w.store.pin = { mac = A12, address = A_IP, port = 80, model = "ONETOUCH", api_ver = 1, firmware = "4.1.6" }
	end

	function w.core_new(props)
		local core = app.new(w.env)
		for name, value in pairs(props or {}) do
			core:property_changed(name, value)
		end
		w.core = core
		return core
	end

	function w.count(name)
		local n = 0
		for _, e in ipairs(w.events) do
			n = n + (e == name and 1 or 0)
		end
		return n
	end

	function w.logged(pattern)
		for _, l in ipairs(w.logs) do
			if l:find(pattern) then
				return true
			end
		end
		return false
	end

	return w
end

local ONE_SLOT = { ["Slot 1 Weight"] = "1" }
local TWO_SLOTS = { ["Slot 1 Weight"] = "1", ["Slot 2 Weight"] = "1" }

-- A started core after its first poll.
local function running(opts, props)
	local w = world(opts)
	local core = w.core_new(props)
	core:start()
	w.advance(5)
	return w, core
end

-- Specs -------------------------------------------------------------------------------------------------------------

describe("dk.app", function()
	it("starts, confirms the pinned thermostat and shows the first poll", function()
		local w, core = running()
		assert.are.equal(A_IP, w.transport.address)
		assert.are.same({ true }, w.ui.online)
		assert.are.same({ 2000, 2440 }, w.ui.setpoints)
		assert.are.same({ 1 }, w.ui.mode)
		assert.are.same({ 2000 }, w.ui.temperature)
		assert.are.same({ 45 }, w.ui.humidity)
		assert.are.same({ 1000, 3020, 1200, 3220 }, w.ui.limits)
		assert.is_true(core.disc:writes_allowed())
		assert.are.equal("Yes", w.props.Online)
	end)

	it("runs a normal hour: one offset write from the average, confirmed, targets unchanged", function()
		local w, core = running(nil, ONE_SLOT)
		for _ = 1, 6 do -- a room at 70 °F, reported every 10 minutes
			core:sensor_report(1, 70, "F")
			w.advance(600)
		end
		assert.are.equal(1, #w.posts)
		assert.are.equal("heatSetpoint=19.0&coolSetpoint=23.4", w.posts[1])
		assert.are.equal(19.0, w.th.heatSetpoint) -- landed
		assert.are.same({ 2000, 2440 }, w.ui.setpoints) -- the person's targets, never the shifted ones (I9)
		assert.are.same({ 2111 }, w.ui.temperature) -- the average while a sensor is fresh
		assert.are.equal(0, #core.engine.chain) -- confirmed by a poll
		assert.are.equal(-1.8, w.vars.CURRENT_OFFSET)
		assert.are.equal(0, w.count(E.override_on))
		assert.matches("^heatSetpoint", w.posts[1])
		assert.matches("accepted", w.props["Last Write"])
	end)

	it("weighs the thermostat by its property and a preset's weights over the Composer ones (D33, #98)", function()
		local w, core = running(nil, { ["Slot 1 Weight"] = "1", ["Thermostat Weight"] = "1" })
		core:sensor_report(1, 70, "F") -- 2111 cC, the thermostat reads 2000
		w.advance(31)
		assert.are.equal(2056, core.tavg)
		core:preset_weights({ t = 0 }) -- the room alone
		w.advance(31)
		assert.are.equal(2111, core.tavg)
		core:preset_weights({ [1] = 0, t = 3 }) -- the thermostat alone: the plain thermostat
		w.advance(31)
		assert.are.equal(2000, core.tavg)
		core:preset_weights(nil) -- back to the Composer weights
		w.advance(31)
		assert.are.equal(2056, core.tavg)
		core:command("Exclude Sensor", { Slot = "1" }) -- the dealer's exclusion wins over any preset
		core:preset_weights({ [1] = 5 })
		w.advance(31)
		assert.are.equal(2000, core.tavg)
	end)

	it("names each Room Sensor line after its source (D35, #100 review)", function()
		local w, core = running(nil, { ["Slot 1 Weight"] = "1" })
		core:source_names({ [1] = "Bedroom" })
		core:sensor_report(1, 70, "F")
		w.advance(31)
		assert.matches("^Bedroom: 70.0 °F", w.props["Room Sensor 1"])
		assert.equal("not used", w.props["Room Sensor 2"])
	end)

	it("sends the Rooms rows: the average, each slot with why it is out, the thermostat (D34, #108)", function()
		local w, core = running(nil, { ["Slot 1 Weight"] = "1", ["Slot 2 Weight"] = "1", ["Thermostat Weight"] = "1" })
		core:sensor_report(1, 70, "F")
		core:sensor_report(2, 66, "F")
		w.advance(31)
		assert.are.same({ "avg=68.0 °F", "1=70.0 °F", "2=66.0 °F", "t=68.0 °F", "off=none", "heat=68.0 °F",
			"cool=75.9 °F" }, w.ui.rooms[1])
		core:preset_weights({ [2] = 0, t = 0 }, "Sleep")
		w.advance(31)
		assert.are.same({ "avg=70.0 °F", "1=70.0 °F", "2=66.0 °F, not in Sleep", "t=68.0 °F, not in the average" },
			{ unpack(w.ui.rooms[1], 1, 4) })
		core:command("Exclude Sensor", { Slot = "1" })
		core:preset_weights(nil)
		w.advance(31)
		assert.are.same({ "avg=67.0 °F", "1=70.0 °F, excluded", "2=66.0 °F", "t=68.0 °F" },
			{ unpack(w.ui.rooms[1], 1, 4) })
	end)

	it("shows the Extras rows in Navigator's own scale, Composer's in the thermostat's (D36, #116)", function()
		local w, core = running(nil, ONE_SLOT)
		core:sensor_report(1, 70, "F")
		w.advance(31)
		core:show_units(1)
		assert.equal("avg=21.1 °C", w.ui.rooms[#w.ui.rooms][1])
		assert.matches("°F$", w.props["Average"])
		core:show_units(nil) -- back to the thermostat's
		assert.equal("avg=70.0 °F", w.ui.rooms[#w.ui.rooms][1])
	end)

	it("sends the Setpoints rows: the offset applied and what the thermostat itself shows (#114)", function()
		local w, core = running(nil, ONE_SLOT)
		local function row(key)
			for _, item in ipairs(w.ui.rooms[1]) do
				local k, text = item:match("^([^=]+)=(.*)$")
				if k == key then return text end
			end
		end
		assert.equal("none", row("off"))
		core:sensor_report(1, 66, "F") -- the room 2 °F under the wall's reading: the offset goes up
		w.advance(600)
		w.advance(31) -- the poll after the write shows the thermostat's new setpoints
		assert.matches("^%+%d%.%d °F$", row("off"))
		assert.is_true(core.engine:persisted().applied > 0)
		local function f(c) return string.format("%.1f °F", math.floor((c * 9 / 5 + 32) * 10 + 0.5) / 10) end
		assert.equal(f(w.th.heatSetpoint), row("heat")) -- the wall's own values, not the targets
		assert.equal(f(w.th.coolSetpoint), row("cool"))
		assert.are_not.equal("68.0 °F", row("heat"))
	end)

	it("logs at debug level what a poll showed, on change only, each sensor report, and why a write went (#63)", function()
		local w, core = running(nil, ONE_SLOT)
		local function lines(pattern)
			local n, last = 0, nil
			for _, l in ipairs(w.logs) do
				if l:find(pattern) then
					n, last = n + 1, l
				end
			end
			return n, last
		end
		local POLL = "^debug dk%.app: poll: "
		-- The first poll, every field, read only until the identity is confirmed; then the one thing that changed.
		assert.are.equal(1, (lines(POLL .. "reads 68%.0 °F, heat 68%.0 °F, cool 75%.9 °F, mode 1, .*read only$")))
		local first, line = lines(POLL)
		assert.are.equal(2, first)
		assert.are.equal("debug dk.app: poll: used by the engine", line)
		w.advance(600) -- twenty polls, nothing changed: no line
		assert.are.equal(2, (lines(POLL)))
		w.th.heatSetpoint = 20.6 -- the wall moves one field
		w.advance(31)
		local n
		n, line = lines(POLL)
		assert.are.equal(3, n)
		assert.are.equal("debug dk.app: poll: heat 69.1 °F", line)
		core:sensor_report(1, 66, "F")
		assert.are.equal(1, (lines("^debug dk%.app: slot 1 reports 66%.0 °F$")))
		core:sensor_report(1, "n/a", "F")
		assert.are.equal(1, (lines("^debug dk%.app: slot 1: a report that is no number %(n/a%)")))
		w.advance(600) -- the room at 66 °F against 68 °F at the wall: the offset write, with what it was decided on
		assert.are.equal(1, (lines("^info dk%.app: write .* %(average 66%.0 °F, thermostat reads 68%.0 °F%)$")))
		assert.are.equal(1, (lines(POLL .. "average 66%.0 °F$")))
	end)

	-- On port 5353 any host's datagrams arrive, dozens a second (#67): one that is no thermostat's answer costs the
	-- core nothing, no render and no save; a thermostat's answer is taken and settles.
	it("does no work in the core for mDNS datagrams that are not a thermostat's answer", function()
		local packets = require("helpers.mdns_packets")
		local w, core = running()
		local settled, real = 0, core.settle
		core.settle = function(...)
			settled = settled + 1
			return real(...)
		end
		local question = packets.packet({}, {}, { flags = 0, questions = 1,
			question_bytes = packets.name("_airplay", "_tcp", "local") .. packets.u16(12) .. packets.u16(1) })
		local elsewhere = packets.packet({ packets.rr(packets.name("_airplay", "_tcp", "local"), 12, 4500,
			packets.name("Speaker", "_airplay", "_tcp", "local")) })
		for _ = 1, 500 do
			core:mdns_datagram(question)
			core:mdns_datagram(elsewhere)
			core:mdns_datagram("junk")
		end
		assert.are.equal(0, settled)
		core:mdns_datagram(packets.thermostat({ instance = "Thermostat B", address = { 10, 0, 2, 181 },
			txt = { "model=ONETOUCH", "brand=DK", "api_ver=1", "mac=00:00:5e:00:53:d2" } }))
		assert.is_true(settled >= 1)
		local seen = false
		for _, row in pairs(core.disc.found) do
			seen = seen or row.address == "10.0.2.181"
		end
		assert.is_true(seen)
		assert.are.equal(0, #w.posts)
	end)

	it("reads a wall press as a manual change and shows it", function()
		local w, core = running()
		w.th.heatSetpoint = 20.6 -- 69 °F at the wall
		w.advance(31)
		assert.are.same({ 2060, 2440 }, w.ui.setpoints)
		assert.are.equal(1, w.count(E.override_on))
		assert.is_true(w.vars.MANUAL_OVERRIDE)
		assert.matches("^2060 ", w.props["Heat Target"])
		assert.are.equal(0, #w.posts)
		core:command("Clear Manual Override")
		w.advance(10)
		assert.are.equal(1, w.count(E.override_off))
	end)

	it("says in the log when a setpoint was chosen while the mode was off (#152)", function()
		local w = running()
		w.th.mode = 0
		w.advance(31)
		w.th.heatSetpoint = 20.6
		w.advance(31)
		assert.is_true(w.logged("changed outside Control4 while the mode was off: targets take the thermostat's numbers"))
		assert.are.equal(1, w.count(E.override_on))
	end)

	it("clears the override for the schedule even when its targets are in place (#90)", function()
		local w, core = running()
		w.th.heatSetpoint = 20.6 -- 69 °F at the wall
		w.advance(31)
		assert.is_true(w.vars.MANUAL_OVERRIDE)
		core:user_target(2060, 2440) -- a Navigator change to the same targets: the override stays
		w.advance(1)
		assert.is_true(w.vars.MANUAL_OVERRIDE)
		core:user_target(2060, 2440, true)
		w.advance(1)
		assert.is_false(w.vars.MANUAL_OVERRIDE)
		assert.are.equal(1, w.count(E.override_off))
	end)

	it("says the equipment is waiting in states 6 and 7, never a fault (T33, #92)", function()
		local w, core = running()
		core:user_target(2110, nil) -- a target set: the first start's note is gone
		w.th.state = 6
		w.advance(31)
		assert.matches("^waiting", w.ui.message[1])
		w.th.state = 5
		w.advance(31)
		assert.is_nil(w.ui.message[1])
	end)

	it("sends a Navigator change and keeps a nil setpoint", function()
		local w, core = running()
		core:user_target(2110, nil)
		w.advance(10)
		assert.are.equal("heatSetpoint=21.1&coolSetpoint=24.4", w.posts[1])
		assert.are.same({ 2110, 2440 }, w.ui.setpoints)
		core:user_target(2600, nil) -- heat above cool (#51): the cool target gives way
		w.advance(10)
		assert.are.same({ 2600, 2600 }, w.ui.setpoints)
	end)

	it("refuses locally a mode the thermostat does not list", function()
		local w, core = running()
		w.th.availableModes = { 0, 1 }
		w.advance(31)
		core:set_mode(2)
		w.advance(10)
		assert.are.equal(0, #w.posts)
		core:set_mode("off")
		w.advance(10)
		assert.are.equal("mode=0", w.posts[1])
	end)

	-- A mode pick is shown at once (#75): the mode the engine asked for stands in for the polled one.
	it("shows a mode pick at once, ahead of the write", function()
		local w, core = running()
		core:set_mode(3)
		assert.are.equal(0, #w.posts)
		assert.are.same({ 3 }, w.ui.mode)
		assert.are.equal(1, w.th.mode)
		w.advance(10)
		assert.is_truthy(w.posts[1]:find("mode=3", 1, true))
		assert.are.equal(3, w.th.mode)
		assert.are.same({ 3 }, w.ui.mode)
		assert.is_nil(core.engine:requested_mode()) -- the poll showed it
	end)

	it("puts the thermostat's mode back when it refuses a mode change", function()
		local w, core = running()
		w.refuse = "no"
		core:set_mode(3)
		assert.are.same({ 3 }, w.ui.mode)
		w.advance(10)
		assert.are.equal(1, w.th.mode)
		assert.are.same({ 1 }, w.ui.mode)
	end)

	it("puts the thermostat's mode back when a mode change is lost three times", function()
		local w, core = running()
		w.ignore_writes = true
		core:set_mode(3)
		assert.are.same({ 3 }, w.ui.mode)
		w.advance(400)
		assert.is_true(#w.posts >= 3)
		assert.are.equal(1, w.th.mode)
		assert.are.same({ 1 }, w.ui.mode)
	end)

	describe("start (section 4.4, E6, E15)", function()
		local function restart(w, after_s, props)
			w.core:stop()
			w.wall = w.wall + after_s
			local w2 = world({ store = w.store, now = w.now + 5, wall = w.wall })
			w2.th = w.th
			local core = w2.core_new(props)
			core:start()
			w2.advance(5)
			return w2, core
		end

		it("with fresh state keeps the targets and sends nothing the thermostat holds", function()
			local w, core = running()
			core:user_target(2110, nil)
			w.advance(40)
			assert.are.equal(1, #w.posts)
			assert.are.equal(1, w.store.engine.schema)
			assert.is_number(w.store.engine.saved_at)
			local w2 = restart(w, 60)
			assert.are.same({ 2110, 2440 }, w2.ui.setpoints)
			assert.are.equal(0, w2.count(E.old_state))
			assert.are.equal(0, #w2.posts)
		end)

		it("with old state reports it, offers the take, and rebuilds at the first poll", function()
			local w, core = running()
			core:user_target(2110, nil)
			w.advance(40)
			w.th.heatSetpoint = 21.6 -- moved while the driver was down, within the clamp
			w.th.coolSetpoint = 24.9
			local w2, core2 = restart(w, 7 * 3600)
			assert.are.equal(1, w2.count(E.old_state))
			assert.are.same({ 2110, 2440 }, w2.ui.setpoints) -- kept: a common shift within the clamp
			assert.are.equal(50, core2.engine:persisted().applied)
			assert.are.equal(0, w2.count(E.override_on)) -- a doubtful start never reports a manual change
		end)

		it("with only the mirror takes it as the targets", function()
			local w = world({ store = {} })
			w.store.pin = { mac = A12, address = A_IP, port = 80, model = "ONETOUCH", api_ver = 1 }
			local core = w.core_new({ ["Heat Target"] = "1890 (66.0 °F)", ["Cool Target"] = "2330 (74.0 °F)",
				["Override Held"] = "No" })
			core:start()
			w.advance(5)
			assert.are.same({ 1890, 2330 }, w.ui.setpoints) -- a common shift within the clamp: kept
			assert.are.equal(110, core.engine:persisted().applied)
		end)

		it("with nothing takes the thermostat's setpoints and says so", function()
			local w = running()
			assert.are.same({ 2000, 2440 }, w.ui.setpoints)
			assert.matches("targets taken from the thermostat", w.ui.message[1])
		end)

		it("round-trips the sensors' state (SG13): the average is there at the first poll", function()
			local w, core = running(nil, ONE_SLOT)
			core:sensor_report(1, 21.5, "C")
			w.advance(31)
			assert.are.equal(2150, w.store.sensors.slots[1].value)
			local w2 = restart(w, 60, ONE_SLOT)
			assert.are.same({ 2150 }, w2.ui.temperature)
		end)

		it("logs a failed save and goes on", function()
			local w, core = running()
			w.store_fails = true
			core:user_target(2110, nil)
			w.advance(40)
			assert.is_true(w.logged("saving engine failed"))
			assert.are.equal(1, #w.posts)
		end)
	end)

	it("reads sensors in °F and in tenths of °F (SG3)", function()
		local w, core = running(nil, TWO_SLOTS)
		core:sensor_report(1, 70, "F")
		core:sensor_report(2, 700, "F10")
		w.advance(31)
		assert.are.equal(2111, core.sensors.value[1])
		assert.are.equal(2111, core.sensors.value[2])
		assert.are.same({ 2111 }, w.ui.temperature)
		assert.are.equal(2, tonumber(w.props["Fresh Sensors"]))
	end)

	it("goes offline after three failed polls and comes back", function()
		local w, core = running()
		w.down = true
		w.advance(200)
		assert.are.same({ false }, w.ui.online)
		assert.are.same({}, w.ui.temperature) -- a dash
		assert.are.equal(1, w.count(E.offline))
		core:user_target(2110, nil) -- while offline: kept for the reconnect (E16)
		w.th.heatSetpoint = 20.6 -- and a press at the wall meanwhile: Control4 wins
		w.down = false
		w.advance(200)
		assert.are.same({ true }, w.ui.online)
		assert.are.equal(1, w.count(E.online))
		assert.are.equal(1, w.count(E.changed_offline))
		assert.are.equal("heatSetpoint=21.1&coolSetpoint=24.4", w.posts[#w.posts])
	end)

	it("stops on a refused write and backs off", function()
		local w, core = running()
		w.refuse = "setpoint out of range"
		core:user_target(2110, nil)
		w.advance(60)
		assert.are.equal(1, #w.posts)
		assert.are.equal(1, w.count(E.not_accepting))
		assert.matches("refused a write: setpoint out of range", w.ui.message[1])
		w.advance(240) -- inside the back-off of 300 s: nothing more
		assert.are.equal(1, #w.posts)
	end)

	it("passes a write answer to the engine only when it is the latest (#51)", function()
		local w, core = running()
		local failed = 0
		local real = core.engine.write_failed
		core.engine.write_failed = function(...)
			failed = failed + 1
			return real(...)
		end
		w.delay = 1
		w.fail_writes = true
		core:user_target(2110, nil)
		w.advance(2.5) -- the first write is in flight
		core:user_target(2160, nil)
		w.advance(0.6) -- its answer arrives after a newer write was asked for
		assert.are.equal(1, #w.posts)
		assert.are.equal(0, failed)
		w.advance(10) -- the newer one goes out and fails: that one counts
		assert.are.equal(2, #w.posts)
		assert.are.equal(1, failed)
	end)

	it("stops writes while identity is in doubt (DF9)", function()
		local w, core = running()
		w.th.name = "Room B" -- the name changed between polls
		w.advance(31)
		assert.is_false((core.disc:writes_allowed()))
		assert.are.equal(1, w.count(E.doubt))
		core:user_target(2110, nil)
		w.advance(120)
		assert.are.equal(0, #w.posts)
		assert.matches("identity in doubt", w.ui.message[1])
		assert.are.same({ 2110, 2440 }, w.ui.setpoints)
	end)

	it("counts a clock gap as offline and moves the sensors' ages (E9)", function()
		local w, core = running(nil, ONE_SLOT)
		core:sensor_report(1, 70, "F")
		w.advance(31)
		w.now = w.now + 3600 -- the driver stalled for an hour
		w.advance(31)
		assert.is_true(w.logged("a gap of"))
		assert.is_true(core.sensors.stale[1])
		assert.is_true(core.t < 1000)
	end)

	it("logs an error raised inside a callback and keeps the loop going", function()
		local w, core = running()
		local boom = true
		w.env.ui = setmetatable({ setpoints = function() if boom then error("proxy fault") end end },
			{ __index = function() return function() end end })
		core:refresh_ui()
		core:sensor_report(99, 70, "F") -- no such slot: the sensor manager raises
		w.env.fire_event = function() error("event fault") end
		w.th.heatSetpoint = 20.6
		w.advance(31)
		assert.is_true(w.logged("proxy fault"))
		assert.is_true(w.logged("slot must be 1 to 8"))
		assert.is_true(w.logged("event fault"))
		boom = false
		core:user_target(2110, nil)
		w.advance(40)
		assert.are.equal("heatSetpoint=21.1&coolSetpoint=24.4", w.posts[#w.posts])
	end)

	it("follows the Address property (DF6) and keeps a found pin found at a start", function()
		local w, core = running(nil, { Address = A_IP, Port = "80" })
		assert.is_nil(core.disc.pin.typed) -- the kept values did not turn the pin into a typed address
		core:property_changed("Address", "10.0.2.181")
		w.advance(5)
		assert.are.equal("10.0.2.181", w.transport.address)
		assert.is_true(core.disc.pin.typed)
	end)

	it("returns the thermostat to the targets on the command (E12)", function()
		local w, core = running(nil, ONE_SLOT)
		for _ = 1, 2 do
			core:sensor_report(1, 70, "F")
			w.advance(600)
		end
		assert.are.equal(19.0, w.th.heatSetpoint)
		core:command("Return To My Targets")
		w.advance(10)
		assert.are.equal(20.0, w.th.heatSetpoint)
	end)

	describe("the review of 89c0952", function()
		local function polls_at(w, address, from)
			local n = 0
			for i = from or 1, #w.reqs do
				local r = w.reqs[i]
				if r.path == "/query/info" and r.address == address and not r.down then
					n = n + 1
				end
			end
			return n
		end

		it("drops a queued write when identity falls in doubt before it leaves (P1, DF9)", function()
			local w, core = running()
			w.th.name = "Room B" -- the next poll puts identity in doubt
			core:command("Poll Now")
			core:user_target(2110, nil) -- still allowed: queued, waits 2 s
			w.advance(0.1)
			assert.is_false((core.disc:writes_allowed()))
			w.advance(10)
			assert.are.equal(0, #w.posts)
		end)

		it("sends nothing queued for the old unit to a newly picked one (E7)", function()
			local w, core = running()
			core.disc:heard({ { instance = "Room B", key = "room b", address = "10.0.2.181", port = 80, ttl = 120,
				txt = { model = "ONETOUCH", brand = "DK", type = "residential", mac = "00:00:5E:00:53:D2",
					api_ver = "1", firmware = "4.1.6" } } })
			core:user_target(2110, nil) -- queued for the old unit
			w.info_down = true -- from now polls fail (the new unit's first one too); a POST would still land
			core:property_changed("Found Thermostats", "00:00:5E:00:53:D2")
			w.advance(0.2) -- the pick is confirmed: the pin moves
			assert.are.equal("10.0.2.181", w.transport.address)
			w.advance(5)
			assert.are.equal(0, #w.posts)
			w.info_down = false
			w.advance(60)
			assert.is_true(polls_at(w, "10.0.2.181") > 0)
			assert.are.equal("10.0.2.181", w.post_at[1]) -- the targets, sent after the new unit was read
			assert.are.same({ 2110, 2440 }, w.ui.setpoints)
		end)

		it("reads the identity again when GET / failed at start (DF2)", function()
			local w = world()
			w.down = true
			local core = w.core_new()
			core:start()
			w.advance(5)
			w.down = false
			w.advance(120)
			assert.is_true((core.disc:writes_allowed()))
			assert.are.same({ 2000, 2440 }, w.ui.setpoints)
			core:user_target(2110, nil)
			w.advance(10)
			assert.are.equal("heatSetpoint=21.1&coolSetpoint=24.4", w.posts[1])
		end)

		it("sends the return write on removal, then stops (E12)", function()
			local w, core = running(nil, ONE_SLOT)
			for _ = 1, 2 do
				core:sensor_report(1, 70, "F")
				w.advance(600)
			end
			assert.are.equal(19.0, w.th.heatSetpoint)
			core:remove()
			w.advance(30)
			assert.are.equal(20.0, w.th.heatSetpoint)
			assert.is_false(core.started)
			local n = #w.reqs
			w.advance(120)
			assert.are.equal(n, #w.reqs) -- stopped: nothing more
		end)

		it("polls again after stop() then start()", function()
			local w, core = running()
			core:stop()
			local n = #w.reqs
			core:start()
			w.advance(100)
			assert.is_true(polls_at(w, A_IP, n + 1) > 0)
			assert.are.same({ true }, w.ui.online)
		end)

		it("keeps the tick going after an error inside it", function()
			local w, core = running()
			local calls, real = 0, core.sensors.rejoin_asks
			core.sensors.rejoin_asks = function(...)
				calls = calls + 1
				if calls == 1 then
					error("tick fault")
				end
				return real(...)
			end
			w.advance(95)
			assert.is_true(w.logged("tick fault"))
			assert.is_true(calls >= 3)
		end)

		it("shows no targets and takes no change before the first processed poll", function()
			local w = world({ store = {} })
			w.store.pin = { mac = A12, address = A_IP, port = 80, model = "ONETOUCH", api_ver = 1 }
			w.down = true
			local core = w.core_new()
			core:start()
			w.advance(5)
			assert.is_nil(w.ui.setpoints)
			assert.is_nil(w.props["Heat Target"])
			assert.are.same({ true }, w.ui.averaging)
			core:user_target(2110, nil)
			assert.is_true(w.logged("user_target 2110 / nil refused"))
			w.down = false
			w.advance(120)
			assert.are.same({ 2000, 2440 }, w.ui.setpoints)
			assert.are.equal(0, #w.posts)
		end)

		it("feeds the sensors no reading from a poll the engine did not process (§5.2)", function()
			local w, core = running(nil, ONE_SLOT)
			core:sensor_report(1, 70, "F")
			w.advance(31)
			assert.are.equal(2000, core.sensors.hi[1])
			w.th.name = "Room B" -- doubt: polls are not processed
			w.th.spaceTemp = 25.0
			w.advance(95)
			assert.are.equal(2000, core.sensors.hi[1])
		end)

		it("forgets an old refusal once a write is accepted", function()
			local w, core = running()
			w.refuse = "setpoint out of range"
			core:user_target(2110, nil)
			w.advance(10)
			w.refuse = nil
			w.advance(400) -- the retry after the back-off is accepted
			assert.is_nil(core.refusal)
			w.ignore_writes = true -- now writes are lost, three in a row
			core:user_target(2160, nil)
			w.advance(600)
			assert.matches("not accepting writes", w.ui.message[1])
		end)

		it("keeps the back-off of a refusal across Averaging Off (E4)", function()
			local w, core = running()
			w.refuse = "no"
			core:user_target(2110, nil)
			w.advance(10)
			assert.are.equal(1, #w.posts)
			core:command("Averaging Off")
			w.advance(200)
			assert.are.equal(1, #w.posts)
			assert.are.same({ false }, w.ui.averaging)
		end)
	end)

	describe("what the Control4 side asked for", function()
		it("fires Sensor Source Missing at most once per slot per hour", function()
			local w, core = running(nil, ONE_SLOT)
			core:sensor_unavailable(1, "source missing")
			core:sensor_unavailable(1, "source missing")
			assert.are.equal(1, w.count(E.missing))
			core:sensor_unavailable(1, "unbound")
			w.advance(3601)
			core:sensor_unavailable(1, "source missing")
			assert.are.equal(2, w.count(E.missing))
		end)

		-- A fan change from Control4 (section 6.1): the fan key alone, no setpoint and no mode with it.
		it("writes a fan change as the fan key alone and shows the pick at once", function()
			local w, core = running()
			core:set_fan(1)
			assert.are.equal(0, #w.posts) -- it waits as a write does
			assert.are.same({ 1 }, w.ui.fan) -- Navigator has the pick before the write (#73)
			assert.are.equal(0, w.th.fan)
			w.advance(10)
			assert.are.same({ "fan=1" }, w.posts)
			assert.are.same({ 1 }, w.ui.fan)
			assert.are.equal(1, w.th.fan)
		end)

		it("sends one fan write for several quick changes, the last one", function()
			local w, core = running()
			core:set_fan(1)
			core:set_fan(2)
			core:set_fan(0)
			core:set_fan(2)
			assert.are.same({ 2 }, w.ui.fan) -- the last pick is the one shown
			w.advance(10)
			assert.are.same({ "fan=2" }, w.posts)
			assert.are.same({ 2 }, w.ui.fan)
			assert.is_nil(core.fan_pick) -- the poll after the write ended the pick
		end)

		it("keeps the pick shown through polls until the thermostat has answered the write", function()
			local w, core = running()
			core:set_fan(2)
			core:on_poll(core.poll) -- a poll that still carries the old fan, ahead of the write
			core:tick()
			assert.are.same({ 2 }, w.ui.fan)
			assert.is_truthy(core.fan_pick)
		end)

		it("shows a pick still on its way when a later change is refused", function()
			local w, core = running()
			core:set_fan(2)
			core:set_fan(7) -- no such fan: refused, the pick on its way stays
			assert.are.same({ 2 }, w.ui.fan)
			w.advance(10)
			assert.are.same({ "fan=2" }, w.posts)
			assert.are.same({ 2 }, w.ui.fan)
		end)

		it("forgets a pick at stop", function()
			local w, core = running()
			core:set_fan(2)
			core:stop()
			assert.is_nil(core.fan_pick)
			assert.are.equal(0, #w.posts)
		end)

		it("sends the fan again when a fan change cannot be written, so Navigator snaps back", function()
			local w, core = running()
			local before = w.ui_calls.fan
			core:set_fan(7) -- no such fan
			assert.are.equal(before + 1, w.ui_calls.fan)
			assert.are.same({ 0 }, w.ui.fan)
			w.refuse = "busy"
			core:set_fan(1)
			assert.are.same({ 1 }, w.ui.fan) -- shown at once
			w.advance(10)
			assert.are.same({ "fan=1" }, w.posts)
			assert.are.same({ 0 }, w.ui.fan) -- refused by the thermostat: back to what it holds
			assert.is_nil(core.fan_pick)
			assert.is_true(w.ui_calls.fan >= before + 3)
		end)

		it("tells Navigator the thermostat's fan after a write it accepted and did not apply", function()
			local w, core = running()
			w.ignore_writes = true
			local before = w.ui_calls.fan
			core:set_fan(1)
			assert.are.same({ 1 }, w.ui.fan)
			w.advance(10)
			assert.are.same({ "fan=1" }, w.posts)
			assert.are.equal(before + 2, w.ui_calls.fan) -- the pick, then the fan of the poll after the write
			assert.are.same({ 0 }, w.ui.fan)
			assert.is_nil(core.fan_pick)
		end)

		it("writes no fan change before a poll is processed", function()
			local w, core = running()
			core.processed = false
			local before = w.ui_calls.fan
			core:set_fan(1)
			w.advance(1)
			assert.are.equal(0, #w.posts)
			assert.are.equal(before + 1, w.ui_calls.fan)
		end)

		it("writes no fan change while writes are stopped", function()
			local w, core = running()
			core.hold_writes = true
			local before = w.ui_calls.fan
			core:set_fan(1)
			w.advance(10)
			assert.are.equal(0, #w.posts)
			assert.are.equal(before + 1, w.ui_calls.fan)
		end)

		describe("the three-hour fan run (#142)", function()
			local H3 = 3 * 3600

			it("runs the fan On for three hours and writes back the fan from before", function()
				local w, core = running()
				w.th.fan = 2
				w.advance(31)
				core:set_fan(3)
				assert.are.same({ 3 }, w.ui.fan) -- shown at once
				w.advance(60)
				assert.are.same({ "fan=1" }, w.posts)
				assert.are.same({ 3 }, w.ui.fan) -- the thermostat says On; Navigator keeps the run
				w.advance(H3 - 120)
				assert.are.same({ "fan=1" }, w.posts)
				w.advance(120)
				assert.are.same({ "fan=1", "fan=2" }, w.posts)
				assert.are.same({ 2 }, w.ui.fan)
				assert.is_nil(core.fan_run)
				w.advance(H3)
				assert.are.equal(2, #w.posts)
			end)

			it("ends with another choice, and writes nothing later", function()
				for f = 0, 2 do
					local w, core = running()
					core:set_fan(3)
					w.advance(600)
					core:set_fan(f)
					w.advance(H3 + 600)
					assert.are.same({ "fan=1", "fan=" .. f }, w.posts)
					assert.are.same({ f }, w.ui.fan)
				end
			end)

			it("ends when the fan is changed at the wall, and leaves that fan", function()
				local w, core = running()
				core:set_fan(3)
				w.advance(600)
				w.th.fan = 2
				w.advance(31)
				assert.are.same({ 2 }, w.ui.fan)
				w.advance(H3)
				assert.are.same({ "fan=1" }, w.posts)
				assert.are.equal(2, w.th.fan)
			end)

			it("starts its three hours again when picked again, and keeps the first fan to go back to", function()
				local w, core = running()
				core:set_fan(3)
				w.advance(H3 - 600)
				core:set_fan(3)
				w.advance(1200)
				assert.are.same({ "fan=1", "fan=1" }, w.posts)
				w.advance(H3)
				assert.are.same({ "fan=1", "fan=1", "fan=0" }, w.posts)
			end)

			it("goes back to a pick that was still on its way", function()
				local w, core = running()
				core:set_fan(2)
				core:set_fan(3)
				w.advance(H3 + 60)
				assert.are.same({ "fan=1", "fan=2" }, w.posts)
			end)

			it("writes nothing at the end when the fan was On before", function()
				local w, core = running()
				w.th.fan = 1
				w.advance(31)
				core:set_fan(3)
				w.advance(H3 + 60)
				assert.are.same({ "fan=1" }, w.posts)
				assert.are.same({ 1 }, w.ui.fan)
			end)

			it("goes on after a restart, for what is left of it", function()
				local w, core = running()
				core:set_fan(3)
				w.advance(3600)
				core:stop()
				w.advance(1800) -- half an hour without the driver counts
				local again = w.core_new()
				again:start()
				w.advance(60)
				assert.are.same({ 3 }, w.ui.fan)
				w.advance(H3 - 3600 - 1800 - 180)
				assert.are.same({ "fan=1" }, w.posts)
				w.advance(180)
				assert.are.same({ "fan=1", "fan=0" }, w.posts)
				assert.is_nil(w.store.fan_run.back)
			end)

			it("puts the fan back at the first poll after a restart past its end", function()
				local w, core = running()
				core:set_fan(3)
				w.advance(600)
				core:stop()
				w.advance(H3)
				w.core_new():start()
				w.advance(60)
				assert.are.same({ "fan=1", "fan=0" }, w.posts)
				assert.are.same({ 0 }, w.ui.fan)
			end)

			it("never runs longer than what was left when the clock went back", function()
				local w, core = running()
				core:set_fan(3)
				w.advance(H3 - 600)
				core:stop()
				w.wall = w.wall - 86400
				w.core_new():start()
				w.advance(660)
				assert.are.same({ "fan=1", "fan=0" }, w.posts)
			end)

			it("repeats the write back until a poll shows it", function()
				local w, core = running()
				core:set_fan(3)
				w.advance(H3 - 60)
				w.ignore_writes = true
				w.advance(300)
				assert.is_true(#w.posts >= 3)
				w.ignore_writes = false
				w.advance(120)
				assert.are.equal(0, w.th.fan)
				assert.is_nil(core.fan_run)
				local n = #w.posts
				w.advance(600)
				assert.are.equal(n, #w.posts)
			end)

			it("puts the fan back once the thermostat answers again", function()
				local w, core = running()
				core:set_fan(3)
				w.advance(600)
				w.down = true
				w.advance(H3)
				assert.are.equal(1, #w.posts)
				w.down = false
				w.advance(300)
				assert.are.equal(0, w.th.fan)
			end)

			it("is no run when the thermostat refuses it, and goes on when the change that ends it is refused", function()
				local w, core = running()
				w.refuse = "busy"
				core:set_fan(3)
				w.advance(10)
				assert.is_nil(core.fan_run)
				assert.are.same({ 0 }, w.ui.fan)
				w.refuse = nil
				core:set_fan(3)
				w.advance(60)
				w.refuse = "busy"
				core:set_fan(2)
				w.advance(10)
				assert.are.same({ 3 }, w.ui.fan)
				w.refuse = nil
				w.advance(H3)
				assert.are.equal(0, w.th.fan)
			end)

			it("ends with the thermostat it was started on", function()
				local w, core = running()
				core:set_fan(3)
				w.advance(60)
				core:on_reset("test")
				assert.is_nil(core.fan_run)
			end)
		end)

		it("accepts a reserved fourth argument to sensor_report", function()
			local _, core = running(nil, ONE_SLOT)
			core:sensor_report(1, 70, "F", { last_known = true, timestamp = 12 })
			assert.are.equal(2111, core.sensors.value[1])
		end)
	end)
end)
