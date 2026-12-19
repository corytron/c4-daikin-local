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

	it("has traces to replay", function()
		assert.is_true(#traces > 0)
	end)

	for _, trace in ipairs(traces) do
		local fams = table.concat(trace.families or {}, ",")
		it(string.format("replays trial %s (%d events; %s)", tostring(trace.trial), #trace.events, fams), function()
			local _, diff = replay(trace)
			assert.is_nil(diff, diff)
		end)
	end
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
