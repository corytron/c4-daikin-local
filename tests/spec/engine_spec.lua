-- Copyright 2026 Cory Fair. Licensed under the Apache License, Version 2.0.
-- dk.engine: the comfort engine (docs/design.md §4.1 to §4.4) against traces recorded by the
-- simulation's GPU model (tools/engine_traces.py writes tests/fixtures/engine_traces.jsonl), and
-- hand-written cases for start and for persisted() round-tripping through start.
--
-- ENGINE_TRACES=<file> replays another trace file instead of the fixture (a larger recorded set,
-- written under build/).

local json = require("dkjson")
local engine = require("dk.engine")

local unpack = unpack or table.unpack -- luacheck: ignore 143
local FIXTURE = os.getenv("ENGINE_TRACES") or "tests/fixtures/engine_traces.jsonl"

-- The highest argument index of each event in a trace line (after name and now); nulls are holes.
local LAST = { poll = 10, start = 5, user_target = 7, mode_changed = 3 }

local function show(v)
	return json.encode(v)
end

local function same_list(a, b, n)
	for i = 1, n do
		if a[i] ~= b[i] then
			return false
		end
	end
	return true
end

-- Replays one trace; returns the number of events, and nil or a description of the first difference.
local function replay(trace)
	trace.cfg.steps = "whole" -- the GPU model has whole °F and Celsius grids; the fine grid (D30) has its own cases below
	trace.cfg.recover = "paced" -- nor has it the free way back up to the targets (D38), tested below
	local e = engine.new(trace.cfg)
	for j, ev in ipairs(trace.events) do
		local name, now = ev[1], ev[2]
		local fn = e[name]
		assert(fn, "unknown event " .. tostring(name))
		local send, reports = fn(e, now, unpack(ev, 3, LAST[name] or 2))
		local want = trace.out[j]
		local got = send and { send.heat, send.cool, send.mode } or nil
		local ws = want.send
		local ok_send = (ws == nil and got == nil) or (ws ~= nil and got ~= nil and same_list(ws, got, 3))
		local st = e:state()
		if not ok_send or #reports ~= #want.reports or not same_list(reports, want.reports, #reports)
			or not same_list(st, want.state, 12) then
			return j, string.format("trial %s event %d %s\n  want send %s reports %s state %s\n  got  send %s "
				.. "reports %s state %s", tostring(trace.trial), j, show(ev), show(ws), show(want.reports),
				show(want.state), show(got), show(reports), show(st))
		end
	end
	return #trace.events, nil
end

local function load_traces(path)
	local fh = assert(io.open(path, "r"), "no trace file " .. path)
	local traces = {}
	for line in fh:lines() do
		if line ~= "" then
			traces[#traces + 1] = assert(json.decode(line, 1, nil))
		end
	end
	fh:close()
	return traces
end

describe("dk.engine against the GPU model's traces", function()
	local traces = load_traces(FIXTURE)

	it("has traces to replay, each with an output for every event", function()
		local events = 0
		for _, trace in ipairs(traces) do
			assert.is_true(#trace.events > 0)
			assert.are.equal(#trace.events, #trace.out)
			events = events + #trace.events
		end
		assert.is_true(#traces >= 20 and events >= 1000)
	end)

	for _, trace in ipairs(traces) do
		local fams = table.concat(trace.families or {}, ",")
		it(string.format("replays trial %s (%d events; %s)", tostring(trace.trial), #trace.events, fams), function()
			local _, diff = replay(trace)
			assert.is_nil(diff, diff)
		end)
	end
end)

describe("dk.engine DEFAULTS against driver.xml (design D39)", function()
	local function xml_default(name)
		local f = assert(io.open("src/daikin_local/driver.xml"))
		local xml = f:read("*a")
		f:close()
		for prop in xml:match("<properties>(.-)</properties>"):gmatch("<property>(.-)</property>") do
			if prop:match("<name>(.-)</name>") == name then return tonumber(prop:match("<default>(.-)</default>")) end
		end
		error("driver.xml has no property " .. name)
	end

	it("starts the smoothing window and the write interval at the values the Properties page shows", function()
		assert.are.equal(engine.DEFAULTS.W, xml_default("Smoothing Window (s)"))
		assert.are.equal(engine.DEFAULTS.P, xml_default("Offset Write Interval (s)"))
	end)
end)

describe("dk.engine set_config", function()
	it("takes new values and keeps the state, the back-off of E4 included", function()
		local LIM = { 1000, 3200, 1200, 3700 }
		local e = engine.new({ R = 50 })
		e:start(0, nil, nil, nil)
		e:poll(0, 1, 2000, 2500, 2000, LIM, 200, 1, nil) -- targets taken
		assert.is_table((e:user_target(10, 2100, 2500, "heat", false, nil)))
		e:write_refused(11, "no")
		local before = e:persisted()
		e:set_config({ R = 50, averaging = false })
		assert.is_false(e.avg)
		assert.are.equal(3, e.fails)
		assert.are.same(before, e:persisted())
		assert.is_nil((e:poll(40, 1, 2000, 2500, 2000, LIM, 200, 1, nil))) -- still in back-off: nothing sent
		assert.has_error(function() e:set_config({ steps = "half" }) end)
		assert.is_false(e.avg) -- a refused configuration changes nothing
	end)
end)

describe("dk.engine start", function()
	local LIM, DELTA = { 1000, 3200, 1200, 3700 }, 200
	local cfg = { R = 50, C = 200, G = 60, P = 600 }

	local function has(reports, name)
		for _, r in ipairs(reports) do
			if r == name then
				return true
			end
		end
		return false
	end

	-- An engine that took 2000/2500 at its first poll and holds an applied offset of 100.
	local function warmed()
		local e = engine.new(cfg)
		e:start(0, nil, nil, nil)
		local _, rep = e:poll(10, 1, 2000, 2500, 2100, LIM, DELTA, 1, nil)
		assert.is_true(has(rep, "targets_taken"))
		e.ap = 100
		return e
	end

	it("with nothing persisted and no mirror takes the first poll's setpoints as the targets", function()
		local e = engine.new(cfg)
		local send, rep = e:start(0, nil, nil, nil)
		assert.is_nil(send)
		assert.are.same({}, rep)
		send, rep = e:poll(10, 1, 2150, 2600, 2200, LIM, DELTA, 1, nil)
		assert.is_nil(send)
		assert.is_true(has(rep, "targets_taken"))
		assert.are.same({ heat = 2150, cool = 2600 }, e:shown())
		assert.is_false(e:state()[3])
	end)

	it("on fresh state keeps the targets and sends nothing when the thermostat holds what it wants", function()
		local a = warmed()
		local p = a:persisted()
		p.held_heat, p.held_cool = 2100, 2600 -- what the thermostat holds with the offset
		local e = engine.new(cfg)
		local _, rep = e:start(1000, p, 120, nil)
		assert.are.same({}, rep)
		local send
		send, rep = e:poll(1010, 1, 2100, 2600, 2200, LIM, DELTA, 1, nil)
		assert.is_nil(send)
		assert.is_false(has(rep, "manual_change"))
		assert.is_false(has(rep, "targets_taken"))
		assert.are.same({ heat = 2000, cool = 2500 }, e:shown())
		assert.are.equal(100, e:state()[4])
	end)

	it("on fresh state reads a shift of both setpoints as the offset (origin unknown), not a manual change",
		function()
			local a = warmed()
			local p = a:persisted()
			p.held_heat, p.held_cool = 2100, 2600
			local e = engine.new(cfg)
			e:start(1000, p, 120, nil)
			local _, rep = e:poll(1010, 1, 2050, 2550, 2200, LIM, DELTA, 1, nil)
			assert.is_true(has(rep, "origin_unknown"))
			assert.is_false(has(rep, "manual_change"))
			assert.are.same({ heat = 2000, cool = 2500 }, e:shown())
			assert.are.equal(50, e:state()[4])
		end)

	it("on old state reports it, keeps the targets within the clamp and rebuilds the offset", function()
		local p = warmed():persisted()
		local e = engine.new(cfg)
		local _, rep = e:start(1000, p, 30000, nil)
		assert.are.same({ "old_state" }, rep)
		_, rep = e:poll(1010, 1, 2150, 2650, 2200, LIM, DELTA, 1, nil)
		assert.are.same({ "no_fresh_sensors", "state_rebuilt" }, rep)
		assert.are.same({ heat = 2000, cool = 2500 }, e:shown())
		assert.are.equal(150, e:state()[4])
	end)

	it("on state of unknown age does as on old state, and takes setpoints beyond the clamp as targets",
		function()
			local p = warmed():persisted()
			local e = engine.new(cfg)
			local _, rep = e:start(1000, p, nil, nil)
			assert.are.same({ "old_state" }, rep)
			_, rep = e:poll(1010, 1, 2400, 2900, 2200, LIM, DELTA, 1, nil)
			assert.is_true(has(rep, "targets_taken"))
			assert.is_false(has(rep, "manual_change"))
			assert.are.same({ heat = 2400, cool = 2900 }, e:shown())
		end)

	it("with the mirror alone keeps the mirror's targets, override and occurrence", function()
		local e = engine.new(cfg)
		local _, rep = e:start(0, nil, nil, { user_heat = 2000, user_cool = 2500, override = true,
			last_occurrence = 7 })
		assert.are.same({}, rep)
		_, rep = e:poll(10, 1, 2000, 2500, 2200, LIM, DELTA, 1, nil)
		assert.is_true(has(rep, "state_rebuilt"))
		assert.are.same({ heat = 2000, cool = 2500 }, e:shown())
		assert.is_true(e:state()[3])
		-- the occurrence it recorded is a replay [E11]
		local send
		send, rep = e:user_target(20, 1800, 2400, "both", true, 7)
		assert.is_nil(send)
		assert.are.same({}, rep)
		assert.are.same({ heat = 2000, cool = 2500 }, e:shown())
	end)
end)

describe("dk.engine send", function()
	it("in auto reports targets that do not fit the limits with the gap, and sends nothing", function()
		-- Unreachable in the simulation's limits (heat minimum plus the gap is always under the cool maximum).
		local e = engine.new({ R = 50 })
		e:start(0, nil, nil, nil)
		local send, rep = e:poll(10, 3, 2000, 2100, 2200, { 2000, 3000, 1500, 2100 }, 300, 1, nil)
		assert.is_nil(send)
		assert.are.same({ "no_fresh_sensors", "targets_taken", "targets_do_not_fit" }, rep)
		-- send step 2 moved the heat target down for the gap; Control4 is shown both
		assert.are.same({ heat = 1800, cool = 2100 }, e:shown())
		-- dirty is cleared: the next poll sends nothing and reports nothing
		send, rep = e:poll(40, 3, 2000, 2100, 2200, { 2000, 3000, 1500, 2100 }, 300, 1, nil)
		assert.is_nil(send)
		assert.are.same({}, rep)
	end)
end)

describe("dk.engine persisted()", function()
	local LIM, DELTA = { 1000, 3200, 1200, 3700 }, 200

	it("round-trips through start: the same table back, with the chain's times restarted", function()
		local a = engine.new({ R = 50, G = 60 })
		a:start(0, nil, nil, nil)
		a:poll(10, 2, 2000, 2500, 2200, LIM, DELTA, 1, nil)
		local send = a:user_target(20, 2050, 2450, "cool", false, 3)
		assert.are.same({ heat = 2050, cool = 2450 }, { heat = send.heat, cool = send.cool })
		a:user_target(30, 2100, 2400, "both", false, nil)
		local p = a:persisted()
		assert.are.equal(2, #p.chain)
		assert.are.equal(3, p.last_occurrence)
		assert.are.equal(1, p.grid)

		local b = engine.new({ R = 50, G = 60 })
		b:start(500, p, 60, nil)
		local q = b:persisted()
		for _, entry in ipairs(q.chain) do
			assert.are.equal(560, entry["until"])
		end
		for j, entry in ipairs(p.chain) do
			entry["until"] = q.chain[j]["until"]
		end
		assert.are.same(p, q)
		local sa, sb = a:state(), b:state()
		for i = 1, 10 do
			assert.are.equal(sa[i], sb[i])
		end
		-- a table that went through JSON (null-free) restores the same way
		local c = engine.new({ R = 50, G = 60 })
		c:start(500, json.decode(json.encode(p)), 60, nil)
		assert.are.same(q, c:persisted())
	end)

	it("persists nothing that a start does not restore", function()
		local e = engine.new()
		e:start(0, nil, nil, nil)
		local p = e:persisted()
		local keys = {}
		for k in pairs(p) do
			keys[#keys + 1] = k
		end
		table.sort(keys)
		assert.are.same({ "applied", "c4_unsynced", "chain", "have_held", "have_state", "held_cool", "held_heat",
			"last_moved", "override", "schema", "suspended", "user_cool", "user_heat" }, keys)
	end)
end)

-- The fine grid (design §4.1, D30): on a Fahrenheit display what is sent lies on the thermostat's tenths of a
-- degree C, while the person's targets, the wall and Control4 count whole °F. The GPU model has no such grid,
-- so these cases are written by hand from §4.1.
describe("dk.engine on the fine grid", function()
	local LIM = { 1000, 3020, 1200, 3220 }

	-- Polls every 30 s from t0 to t1 in heat mode, the thermostat holding what was last sent; the first write.
	local function run(e, t0, t1, heat, cool, tstat, tavg)
		local first
		for t = t0, t1, 30 do
			local send = e:poll(t, 1, heat, cool, tstat, LIM, 200, 0, tavg)
			if send then
				first = first or { t = t, heat = send.heat, cool = send.cool }
				heat, cool = send.heat, send.cool
			end
		end
		return first, heat, cool
	end

	it("sends an offset under one °F as tenths, where whole steps send nothing", function()
		local e = engine.new({ steps = "fine" })
		e:start(0, nil, nil, nil)
		-- 68 °F and 78 °F; the rooms average 0.9 °F under the thermostat's own reading
		local first = run(e, 0, 1800, 2000, 2560, 2000, 1950)
		assert.are.same({ t = 180, heat = 2050, cool = 2610 }, first)
		assert.are.same({ heat = 2000, cool = 2560 }, e:shown()) -- the person's targets stay whole °F

		local w = engine.new({ steps = "whole" })
		w:start(0, nil, nil, nil)
		assert.is_nil((run(w, 0, 1800, 2000, 2560, 2000, 1950)))
	end)

	it("counts a press at the wall in the whole degrees its display moved", function()
		local e = engine.new({ steps = "fine" })
		e:start(0, nil, nil, nil)
		local _, heat, cool = run(e, 0, 900, 2000, 2560, 2000, 1950)
		assert.are.equal(2050, heat) -- 68.9 °F, which the wall shows as 69
		-- one press up at the wall: 69 to 70 °F, which the thermostat holds as 21.1
		local send, rep = e:poll(930, 1, 2110, cool, 2000, LIM, 200, 0, 1950)
		local manual = false
		for _, r in ipairs(rep) do
			manual = manual or r == "manual_change"
		end
		assert.is_true(manual)
		assert.are.equal(2060, e:shown().heat) -- the target went from 68 to 69 °F, one degree as pressed
		assert.is_nil(send) -- 69 °F and the offset of 0.9 °F is the 21.1 the wall already holds
	end)

	it("meets a limit in tenths exactly", function()
		local e = engine.new({ steps = "fine" })
		e:start(0, nil, nil, nil)
		-- 86 °F against a heat maximum of 30.2 (86.4 °F), and 90 °F at the cool maximum of 32.2
		local first = run(e, 0, 1800, 3000, 3220, 3000, 2950)
		assert.are.same({ t = 180, heat = 3020, cool = 3220 }, first)
	end)

	it("keeps the gap between the targets in whole °F", function()
		local e = engine.new({ steps = "fine" })
		e:start(0, nil, nil, nil)
		e:poll(0, 3, 2000, 2560, 2200, LIM, 200, 0, nil) -- auto, 68 and 78 °F
		e:user_target(30, 2110, 2220, "heat", false, nil) -- 70 and 72 °F: inside the gap of 2.0
		assert.are.same({ heat = 2110, cool = 2330 }, e:shown()) -- cool gives way to 74 °F, not to 23.1
	end)

	it("does not take a change inside one shown degree for a press", function()
		local e = engine.new({ steps = "fine" })
		e:start(0, nil, nil, nil)
		local _, heat, cool = run(e, 0, 900, 2000, 2560, 2000, 1950)
		assert.are.equal(2050, heat)
		-- the thermostat shows 20.6 where 20.5 was sent: 69 °F on the wall both times
		for t = 930, 2400, 30 do
			local send, rep = e:poll(t, 1, 2060, cool, 2000, LIM, 200, 0, 1950)
			assert.is_nil(send) -- and it is not written again and again
			assert.are.same({}, rep)
		end
		assert.is_false(e:state()[3]) -- no override
		assert.are.same({ heat = 2000, cool = 2560 }, e:shown())
	end)

	it("takes the targets in whole °F from a thermostat that holds tenths", function()
		local e = engine.new({ steps = "fine" })
		e:start(0, nil, nil, nil)
		e:poll(0, 1, 2050, 2610, 2000, LIM, 200, 0, nil) -- 68.9 and 79 °F
		assert.are.same({ heat = 2060, cool = 2610 }, e:shown())
	end)

	it("starts on fine steps from a state saved with whole steps without reading a press into it", function()
		local w = engine.new({ steps = "whole" })
		w:start(0, nil, nil, nil)
		w:poll(0, 1, 2000, 2560, 2000, LIM, 200, 0, nil)
		local e = engine.new({ steps = "fine" })
		e:start(100, w:persisted(), 60, nil)
		local _, rep = e:poll(130, 1, 2000, 2560, 2000, LIM, 200, 0, nil)
		assert.are.same({ "no_fresh_sensors" }, rep) -- no manual change, no targets taken
		assert.are.same({ heat = 2000, cool = 2560 }, e:shown())
	end)

	it("refuses a steps value it does not know", function()
		assert.has_error(function()
			engine.new({ steps = "tenths" })
		end)
	end)
end)

-- A saved state is used only when it is sound: the engine writes setpoints to real equipment from it.
describe("dk.engine start from a damaged save", function()
	local LIM = { 1000, 3200, 1200, 3700 }

	local function good()
		local e = engine.new({})
		e:start(0, nil, nil, nil)
		e:poll(0, 1, 2000, 2500, 2000, LIM, 200, 1, nil)
		return e:persisted()
	end

	local function taken(per)
		local e = engine.new({})
		e:start(100, per, 60, nil)
		local send, rep = e:poll(130, 1, 2100, 2600, 2100, LIM, 200, 1, nil)
		for _, r in ipairs(rep) do
			if r == "targets_taken" then
				return true, send
			end
		end
		return false, send
	end

	it("uses a sound save", function()
		assert.is_false((taken(good())))
	end)

	it("treats a save that is not sound as none: the first poll's setpoints become the targets", function()
		local bad = { 5, "x", {}, { schema = 2 } }
		for _, change in ipairs({
			{ "schema", 2 }, { "applied", 5000 }, { "applied", 0.5 }, { "user_cool", nil }, { "held_heat", "x" },
			{ "chain", 7 },
		}) do
			local per = good()
			per[change[1]] = change[2]
			bad[#bad + 1] = per
		end
		for _, per in ipairs(bad) do
			local was, send = taken(per)
			assert.is_true(was)
			assert.is_nil(send)
		end
	end)

	it("drops chain entries that are not writes and keeps the last four", function()
		local per = good()
		per.chain = { 7, "x", { heat = "a", cool = 1 } }
		for j = 1, 50 do
			per.chain[#per.chain + 1] = { heat = 2000 + j * 10, cool = 2500 + j * 10, lost = false }
		end
		local e = engine.new({})
		e:start(100, per, 60, nil)
		assert.are.equal(4, e:state()[10])
		assert.are.equal(2500, e:persisted().chain[4].heat)
	end)

	it("ignores a mirror without numbers", function()
		local e = engine.new({})
		e:start(100, nil, nil, { user_heat = "x" })
		local _, rep = e:poll(130, 1, 2100, 2600, 2100, LIM, 200, 1, nil)
		assert.are.same({ "no_fresh_sensors", "targets_taken" }, rep)
	end)
end)

describe("dk.engine on the way back up to the targets (D38)", function()
	local LIM, DELTA = { 1000, 3200, 1200, 3700 }, 200
	local HEAT, OFF = 1, 0

	-- An engine at targets 2000/2500 with the offset `ap` on the thermostat, in Celsius steps of 0.1.
	local function at(ap, mode, more)
		local cfg = { R = 10, C = 400, W = 300, P = 180, U = 20, L = 100, B = 30 }
		for k, v in pairs(more or {}) do cfg[k] = v end
		local e = engine.new(cfg)
		e:start(0, nil, nil, nil)
		e:poll(0, mode, 2000, 2500, 2000, LIM, DELTA, 1, 2000)
		e.ap, e.hh, e.hc, e.lw, e.gaps, e.dirty = ap, 2000 + ap, 2500 + ap, -1000, {}, false
		return e
	end
	-- One poll that shows what the engine last sent, unless told otherwise.
	local function poll(e, t, mode, tstat, tavg, heat, cool)
		return e:poll(t, mode, heat or e.hh, cool or e.hc, tstat, LIM, DELTA, 1, tavg)
	end

	it("returns to the targets in one write, however far below them it was", function()
		local e = at(-300, HEAT)
		local send = poll(e, 1000, HEAT, 2000, 2000)
		assert.are.equal(2000, send.heat)
		assert.are.equal(2500, send.cool)
		assert.are.equal(0, e.ap)
	end)

	it("still stops on the way when the readings ask for a smaller offset, not none", function()
		local e = at(-300, HEAT)
		assert.are.equal(1880, poll(e, 1000, HEAT, 1880, 2000).heat)
	end)

	it("goes above the targets by L at a time, backup heat or not", function()
		local e = at(-300, HEAT)
		assert.are.equal(2000, poll(e, 1000, HEAT, 2200, 2000).heat)
		local send = poll(e, 1200, HEAT, 2200, 2000, 2000, 2500)
		assert.are.equal(2100, send.heat)
		assert.is_nil((poll(e, 1230, HEAT, 2200, 2000, 2100, 2600))) -- and not before P
		assert.are.equal(2200, poll(e, 1410, HEAT, 2200, 2000, 2100, 2600).heat)
	end)

	it("keeps the step L downward", function()
		local e = at(0, HEAT)
		assert.are.equal(1900, poll(e, 1000, HEAT, 1700, 2000).heat)
	end)

	it("with no fresh sensor goes back to the targets at once", function()
		local e = at(-300, HEAT)
		assert.are.equal(2000, poll(e, 1000, HEAT, 1700, nil).heat)
	end)

	it("follows the readings while off, writing nothing, and starts right after off", function()
		local e = at(-280, OFF)
		for t = 1000, 1600, 30 do
			assert.is_nil((poll(e, t, OFF, 2010, 2000, 1720, 2220)))
		end
		assert.are.equal(10, e.ap)
		-- Turned on at the thermostat: the next poll writes the targets with the present offset.
		assert.are.equal(2010, poll(e, 1630, HEAT, 2010, 2000, 1720, 2220).heat)
	end)

	it("starts right when Control4 asks for the mode, and keeps that offset until the poll shows it", function()
		local e = at(-280, OFF)
		poll(e, 1000, OFF, 2000, 2000, 1720, 2220)
		assert.are.equal(0, e.ap)
		local send = e:mode_changed(1010, HEAT)
		assert.are.equal(HEAT, send.mode)
		assert.are.equal(2000, send.heat)
		poll(e, 1030, OFF, 2200, 2000, 1720, 2220) -- a poll from before the write landed
		assert.are.equal(0, e.ap)
	end)

	it("while off drops the offset without a fresh sensor, and holds it under the deadband or while suspended",
		function()
			local e = at(-280, OFF)
			poll(e, 1000, OFF, 2000, nil, 1720, 2220)
			assert.are.equal(0, e.ap)
			e = at(-20, OFF)
			poll(e, 1000, OFF, 2000, 2000, 1980, 2480)
			assert.are.equal(-20, e.ap)
			e = at(-280, OFF)
			e.susp, e.lman = true, 900
			poll(e, 1000, OFF, 2000, 2000, 1720, 2220)
			assert.are.equal(-280, e.ap)
		end)

	it("reads the long step as the offset when a restart hides who wrote it (E6)", function()
		local e = at(-300, HEAT)
		local p = e:persisted()
		local n = engine.new({ R = 10, C = 400, W = 300, P = 180, U = 20 })
		n:start(2000, p, 10, nil)
		local _, rep = n:poll(2000, HEAT, 2000, 2500, 2000, LIM, DELTA, 1, 2000)
		assert.are.same({ "origin_unknown" }, rep)
		assert.are.same({ heat = 2000, cool = 2500 }, n:shown())
	end)

	it("keeps the old pacing when told to, and refuses a value it does not know", function()
		assert.are.equal(1720, poll(at(-300, HEAT, { recover = "paced" }), 1000, HEAT, 2000, 2000).heat)
		assert.has_error(function() engine.new({ recover = "fast" }) end)
	end)
end)

describe("dk.engine on a setpoint chosen while the mode is off (D40)", function()
	local HEAT, OFF, AUTO, EMHEAT = 1, 0, 3, 4
	local LIM, DELTA = { 1000, 3200, 1200, 3700 }, 200
	local cf = engine.cf

	-- An engine whose last poll showed `mode`: targets 69 and 77 °F, and 3 °F less on the thermostat (66 and 74).
	local function at(mode, steps)
		local e = engine.new({ steps = steps, C = 200 })
		e:start(0, nil, nil, nil)
		e:poll(0, mode, cf(69), cf(77), 2000, LIM, DELTA, 0, 2000)
		e.ap, e.hh, e.hc, e.lw, e.gaps, e.dirty = -170, cf(66), cf(74), -1000, {}, false
		return e
	end
	-- One poll in °F whose readings ask for the offset the engine has.
	local function poll(e, t, mode, heat, cool)
		return e:poll(t, mode, cf(heat), cf(cool), 2000, LIM, DELTA, 0, 2170)
	end
	local function targets(e)
		local s = e:shown()
		return { engine.fof(s.heat), engine.fof(s.cool) }
	end
	local function has(rep, name)
		for _, r in ipairs(rep) do
			if r == name then return true end
		end
		return false
	end

	it("takes the number when the poll shows heat switched on with it, and sends it with the offset", function()
		for _, steps in ipairs({ "fine", "whole" }) do
			for _, mode in ipairs({ HEAT, EMHEAT }) do
				local e = at(OFF, steps)
				local send, rep = poll(e, 1000, mode, 69, 74)
				assert.are.same({ "manual_change", "while_off" }, rep)
				assert.are.same({ 69, 77 }, targets(e)) -- not 72, and the cool target stays
				assert.are.equal(cf(69), e:shown().heat)
				assert.is_true(e:state()[3]) -- override
				assert.are.equal(-170, e.ap)
				assert.are.equal(e:rgrid(cf(69) - 170), send.heat)
				assert.are.equal(e:rgrid(cf(77) - 170), send.cool)
			end
		end
	end)

	it("takes the number while still off, writes nothing, and sends it once switched on", function()
		local e = at(OFF)
		assert.is_nil((poll(e, 1000, OFF, 70, 74)))
		assert.are.same({ 70, 77 }, targets(e))
		poll(e, 1030, OFF, 71, 74)
		assert.are.same({ 71, 77 }, targets(e))
		local send, rep = poll(e, 1060, HEAT, 71, 74)
		assert.are.same({}, rep) -- switched on, nothing changed
		assert.are.same({ 71, 77 }, targets(e))
		assert.are.equal(e:rgrid(cf(71) - 170), send.heat)
	end)

	it("takes both numbers when both setpoints changed", function()
		local e = at(OFF)
		poll(e, 1000, HEAT, 68, 78)
		assert.are.same({ 68, 78 }, targets(e))
	end)

	it("leaves a target alone when its setpoint stays inside one shown degree", function()
		local e = at(OFF)
		-- cool goes from 23.1 to 23.3, more than `tol`, and the wall shows 74 °F both times
		e.hc = 2310
		e:poll(1000, HEAT, cf(69), 2330, 2000, LIM, DELTA, 0, 2170)
		assert.are.same({ 69, 77 }, targets(e))
	end)

	it("moves the target by the difference when the thermostat was already on, or is being switched off", function()
		for _, mode in ipairs({ HEAT, OFF }) do
			local e = at(HEAT)
			local _, rep = poll(e, 1000, mode, 67, 74)
			assert.are.same({ "manual_change" }, rep)
			assert.are.same({ 70, 77 }, targets(e))
		end
	end)

	it("does not take the driver's own write for a choice when Control4 asks for the mode", function()
		local e = at(OFF)
		e:user_target(990, cf(70), cf(77), "heat", false, nil)
		local send = e:mode_changed(1000, HEAT)
		local _, rep = e:poll(1003, HEAT, send.heat, send.cool, 2000, LIM, DELTA, 0, 2170)
		assert.are.same({}, rep)
		assert.are.same({ 70, 77 }, targets(e))
	end)

	it("counts a press from the driver's write once Control4 asked for the mode, also after a poll still off", function()
		for _, late in ipairs({ false, true }) do
			local e = at(OFF)
			local send = e:mode_changed(1000, HEAT)
			if late then
				poll(e, 1003, OFF, 66, 74)
			end
			local up = cf(engine.fof(send.heat) + 1)
			local _, rep = e:poll(1030, HEAT, up, send.cool, 2000, LIM, DELTA, 0, 2170)
			assert.are.same({ "manual_change" }, rep)
			assert.are.same({ 70, 77 }, targets(e))
		end
	end)

	it("counts a press as a difference while off is asked for and the thermostat still runs", function()
		local e = at(HEAT)
		assert.are.equal(OFF, e:mode_changed(1000, OFF).mode)
		poll(e, 1003, HEAT, 67, 74)
		assert.are.same({ 70, 77 }, targets(e))
	end)

	it("keeps the gap of auto between the targets, and labels the change for auto too", function()
		local e = at(OFF)
		local _, rep = poll(e, 1000, AUTO, 76, 80)
		assert.are.same({ "manual_change", "for_auto", "while_off" }, rep)
		assert.are.same({ 76, 80 }, targets(e))
		e = at(OFF)
		poll(e, 1000, AUTO, 75, 74) -- 75 °F against the cool target of 77: closer than 2.0 °C
		assert.are.same({ 75, 79 }, targets(e))
	end)

	it("lets a target Control4 set while offline win (E16)", function()
		local e = at(OFF)
		e:offline(900)
		e:user_target(950, cf(70), cf(77), "heat", false, nil)
		local _, rep = poll(e, 1000, HEAT, 68, 74)
		assert.is_true(has(rep, "changed_offline"))
		assert.is_false(has(rep, "while_off"))
		assert.are.same({ 70, 77 }, targets(e))
	end)

	it("takes the number on the Celsius grid of a Celsius display", function()
		local e = engine.new({ R = 50 })
		e:start(0, nil, nil, nil)
		e:poll(0, OFF, 2050, 2500, 2000, LIM, DELTA, 1, 2000)
		e.ap, e.hh, e.hc, e.lw, e.gaps = -150, 1900, 2350, -1000, {}
		local _, rep = e:poll(1000, HEAT, 2060, 2350, 2000, LIM, DELTA, 1, 2150)
		assert.is_true(has(rep, "while_off"))
		assert.are.same({ heat = 2050, cool = 2500 }, e:shown())
	end)
end)
