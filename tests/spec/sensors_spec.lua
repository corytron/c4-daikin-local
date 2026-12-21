-- dk.sensors: the sensor manager of docs/design.md section 5.2.
-- Copyright 2026 Cory Fair. Licensed under the Apache License, Version 2.0.
--
-- First the trace fixture (tests/fixtures/sensor_traces.jsonl, written by
-- tools/sensor_traces.py from the simulation's GPU model of section 5.2) is replayed
-- event by event: every ask, the whole state after every event, every average and every
-- persisted state must be identical. SENSOR_TRACES names another trace file (a larger
-- generated set). Then hand-written cases for what the model leaves out and the module
-- builds from section 5.2: non-finite values, sensor sets, the default least number,
-- the events and their limits, a negative start age, a late answer, the checks.

local json = require("dkjson")
local sensors = require("dk.sensors")

-- The model's state per slot, in its order (gpu_toolkit/comfortsim_straces.py FIELDS).
local FIELDS = { "value", "t_report", "t_change", "occ", "t_occ", "occ_since", "occ_eff", "lo", "hi", "stale",
	"rejoin_at", "rj_ask", "asked", "implausible", "stuck" }
local NF = #FIELDS
local IS_TIME = { t_report = true, t_change = true, t_occ = true, occ_since = true, rejoin_at = true }
local IS_BOOL = { occ = true, occ_eff = true, stale = true, rj_ask = true, asked = true, implausible = true, stuck = true }
local PERSIST = { "value", "t_report", "t_change", "occ", "t_occ", "occ_since", "occ_eff", "lo", "hi" }
local BAD = { nan = 0 / 0, inf = math.huge, ["-inf"] = -math.huge }

local function show(x)
	return x == nil and "null" or (type(x) == "table" and json.encode(x) or tostring(x))
end

-- The module's state as the model's: nil for a time never set or a value not there.
local function field(m, name, j)
	local x = m[name][j]
	if IS_TIME[name] and x ~= nil and x <= sensors.NEG then
		return nil
	end
	return x
end

local function same_list(a, b)
	a, b = a or {}, b or {}
	if #a ~= #b then
		return false
	end
	for i = 1, #a do
		if a[i] ~= b[i] then
			return false
		end
	end
	return true
end

local function config(c)
	local slots = {}
	for j = 1, sensors.N do
		if c.w[j] ~= nil then
			slots[j] = { weight = c.w[j], sets = { set1 = true } } -- the model has no sets: every slot in set1
		end
	end
	return { S = c.S, hold = c.hold, Ts = c.Ts, Ds = c.Ds, Dg = c.Dg, Do = c.Do, xo = c.xo, xs = c.xs, lo = c.lo,
		hi = c.hi, nmin = c.nmin, slots = slots }
end

local function check_step(m, rec, exp, asks, where, out, w)
	local want_asks = {}
	for _, j in ipairs(rec.k or {}) do
		if w[j] ~= nil then -- the model also asks a slot without configuration that holds a value
			want_asks[#want_asks + 1] = j
		end
	end
	if not same_list(asks, want_asks) then
		return where .. "asks " .. show(asks) .. ", the model " .. show(want_asks)
	end
	for _, d in ipairs(rec.d or {}) do
		exp[d[1] + 1] = d[2] == nil and json.null or d[2]
	end
	for j = 1, sensors.N do
		-- the model keeps state for a slot without configuration; the module drops its messages
		for f, name in ipairs(w[j] ~= nil and FIELDS or {}) do
			local want = exp[(j - 1) * NF + f]
			want = want ~= json.null and want or nil
			if IS_BOOL[name] and want == nil then
				want = false
			end
			local got = field(m, name, j)
			if got ~= want then
				return where .. name .. "[" .. j .. "] " .. show(got) .. ", the model " .. show(want)
			end
		end
	end
	if out then
		if out[1] ~= rec.v or not same_list(out[2], rec.u) or not same_list(out[3], rec.o) then
			return where .. "average " .. show({ out[1] or "nil", out[2], out[3] }) .. ", the model "
				.. show({ rec.v or "nil", rec.u, rec.o })
		end
	end
	return nil
end

local function check_persisted(per, rec, where, w)
	for j = 1, sensors.N do
		for f, name in ipairs(w[j] ~= nil and PERSIST or {}) do
			local want = rec.per[j][f]
			if IS_BOOL[name] and want == nil then
				want = false
			end
			if per[j][name] ~= want then
				return where .. "persisted " .. name .. "[" .. j .. "] " .. show(per[j][name]) .. ", the model "
					.. show(want)
			end
		end
	end
	return nil
end

-- Replays one sequence; returns nil, or where it first differs from the model.
local function replay(line)
	local asks, ans, saved = {}, nil, nil
	local m = sensors.new(config(line.cfg), function(slot)
		asks[#asks + 1] = slot
		return ans and ans[slot]
	end)
	local exp = {}
	for i, step in ipairs(line.steps) do
		local e, now, out = step.e, step.e[1], nil
		local kind = e[2]
		asks, ans = {}, nil
		if kind == "r" then
			local x = e[4]
			m:report(now, e[3], BAD[x] or x)
		elseif kind == "o" then
			m:occupancy(now, e[3], e[4])
		elseif kind == "u" then
			m:unavailable(now, e[3])
		elseif kind == "j" then
			ans = e[3]
			m:rejoin_asks(now)
		elseif kind == "t" then
			ans = e[4]
			m:tick(now, e[3])
		elseif kind == "a" then
			out = { m:average(now, { rule = e[4], set = e[5] }, e[3]) }
		elseif kind == "g" then
			m:gap(now, e[3])
		elseif kind == "s" then
			m:start(now, e[4] and saved or nil, e[3])
		end
		local where = "sequence " .. line.seq .. " step " .. i .. " " .. json.encode(e) .. ": "
		if kind == "p" then
			local per = m:persisted(now)
			local err = check_persisted(per, step, where, line.cfg.w)
			if err then
				return err
			end
			saved = json.decode(json.encode(per))
		end
		local err = check_step(m, step, exp, asks, where, out, line.cfg.w)
		if err then
			return err
		end
		m:drain()
	end
	return nil
end

describe("dk.sensors against the GPU model's traces", function()
	local path = os.getenv("SENSOR_TRACES") or "tests/fixtures/sensor_traces.jsonl"
	local fh = assert(io.open(path, "r"))
	local seqs, events = 0, 0
	for text in fh:lines() do
		local line = json.decode(text)
		seqs, events = seqs + 1, events + #line.steps
		it("replays sequence " .. line.seq .. " (" .. #line.steps .. " events)", function()
			local err = replay(line)
			assert(err == nil, err)
		end)
	end
	fh:close()
	it("read " .. seqs .. " sequences, " .. events .. " events", function()
		assert.is_true(seqs >= 50 and events >= 5000)
	end)
end)

describe("dk.sensors", function()
	local answers, asks
	local function make(cfg)
		answers, asks = {}, {}
		return sensors.new(cfg, function(slot)
			asks[#asks + 1] = slot
			return answers[slot]
		end)
	end
	local function three()
		return { slots = { { weight = 1 }, { weight = 1 }, { weight = 1 } } }
	end
	local function kinds(events)
		local out = {}
		for i, ev in ipairs(events) do
			out[i] = ev.kind .. (ev.slot and (" " .. ev.slot) or "")
		end
		return out
	end

	it("matches Python's floor division and rounded mean, negatives included", function()
		assert.are.equal(-4, sensors.idiv(-7, 2))
		assert.are.equal(3, sensors.idiv(7, 2))
		assert.are.equal(-3, sensors.idiv(-6, 2))
		assert.are.equal(2, sensors.rmean(3, 2)) -- 1.5 rounds up
		assert.are.equal(-1, sensors.rmean(-3, 2)) -- -1.5 rounds up too: (2 * -3 + 2) // 4
		assert.are.equal(2134, sensors.rmean(2133 + 2134, 2))
	end)

	it("ignores a report that is not a finite number, and flags nothing (SG1)", function()
		local m = make(three())
		m:report(100, 1, 2100)
		for _, x in ipairs({ 0 / 0, math.huge, -math.huge, "21.5", "unknown", "", true }) do
			m:report(200, 1, x)
		end
		m:report(200, 1, nil)
		assert.are.equal(2100, m.value[1])
		assert.are.equal(100, m.t_report[1])
		assert.is_false(m.implausible[1])
		assert.are.same({}, m:drain())
	end)

	it("never lets a non-finite answer or thermostat reading in", function()
		local m = make({ slots = { { weight = 1 } } })
		m:report(0, 1, 2100)
		answers[1] = 0 / 0
		m:tick(900, 0 / 0) -- age S/2: asked, and the answer is no answer
		assert.are.same({ 1 }, asks)
		assert.are.equal(0, m.t_report[1])
		assert.is_nil(m.lo[1])
		assert.are.equal(2100, (m:average(900, nil, 0 / 0))) -- no thermostat reading: SG4 does not judge
	end)

	it("flags an implausible report with an event, one per slot per hour (SG2, SG8)", function()
		local m = make(three())
		m:report(0, 2, 0)
		m:report(10, 2, 10000)
		m:report(3600, 2, -50020)
		local events = m:drain()
		assert.are.same({ "implausible 2", "implausible 2" }, kinds(events))
		assert.are.same({ 0, -50020 }, { events[1].value, events[2].value })
		assert.is_true(m.implausible[2])
		assert.is_nil(m.value[2])
	end)

	it("fires a stale event once per slot per hour, by age or by unavailable, and recovered on rejoin", function()
		local m = make({ S = 600, slots = { { weight = 1 }, { weight = 1 } } })
		m:report(0, 1, 2100)
		m:report(0, 2, 2100)
		m:unavailable(5, 2)
		m:tick(601, nil)
		local events = m:drain()
		assert.are.same({ "stale 2", "stale 1" }, kinds(events))
		assert.are.same({ "unavailable", "age" }, { events[1].why, events[2].why })
		m:report(700, 1, 2100)
		m:report(880, 1, 2100) -- two reports 180 s apart: back (SG8)
		assert.is_false(m.stale[1])
		assert.are.same({ "recovered 1" }, kinds(m:drain()))
		m:tick(1481, nil) -- stale again within the hour: no second event
		assert.is_true(m.stale[1])
		assert.are.same({}, m:drain())
		m:report(3700, 1, 2100)
		m:report(3880, 1, 2100)
		m:tick(4481, nil)
		assert.are.same({ "stale 1" }, kinds(m:drain())) -- recovered within the hour of the last
	end)

	it("fires a stuck event when the flag rises (SG7)", function()
		local m = make({ Ts = 600, slots = { { weight = 1 } } })
		m:report(0, 1, 2100)
		answers[1] = 2100
		m:tick(30, 2000)
		m:tick(600, 2100)
		assert.is_true(m.stuck[1])
		assert.are.same({ "stuck 1" }, kinds(m:drain()))
		m:tick(630, 2100)
		assert.are.same({}, m:drain())
	end)

	it("flags an outlier with the exclusion off and keeps it in the average (SG5)", function()
		local m = make(three())
		m:report(0, 1, 2000)
		m:report(0, 2, 2020)
		m:report(0, 3, 2600)
		local tavg, use = m:average(0, nil, nil)
		assert.are.equal(sensors.rmean(6620, 3), tavg)
		assert.are.same({ 1, 2, 3 }, use)
		assert.is_true(m.outlier[3])
		assert.is_false(m.outlier[1])
		assert.are.same({ "outlier 3" }, kinds(m:drain()))
		m:average(10, nil, nil)
		assert.are.same({}, m:drain()) -- still an outlier: no new event
	end)

	it("leaves an outlier out with the exclusion on", function()
		local m = make({ xo = true, slots = { { weight = 1 }, { weight = 1 }, { weight = 1 } } })
		m:report(0, 1, 2000)
		m:report(0, 2, 2020)
		m:report(0, 3, 2600)
		local tavg, use = m:average(0, nil, nil)
		assert.are.equal(2010, tavg)
		assert.are.same({ 1, 2 }, use)
	end)

	it("counts only the slots of the preset's sensor set, with the preset's occupancy rule (6.2)", function()
		local m = make({
			nmin = 1,
			slots = { { weight = 1, sets = { set1 = true } }, { weight = 1, sets = { set2 = true, set1 = false } },
				{ weight = 1 } },
		})
		m:report(0, 1, 2000)
		m:report(0, 2, 2100)
		m:report(0, 3, 2200)
		m:occupancy(0, 2, true)
		m:tick(600, nil)
		local tavg, use, occd = m:average(600, { set = "set1", rule = "only" }, nil)
		assert.are.same({ 2000, { 1 }, {} }, { tavg, use, occd })
		tavg, use, occd = m:average(600, { set = "set2", rule = "only" }, nil)
		assert.are.same({ 2100, { 2 }, { 2 } }, { tavg, use, occd })
		tavg, use, occd = m:average(600, { set = "set3", rule = "triple" }, nil)
		assert.are.same({ nil, {}, {} }, { tavg, use, occd }) -- no slot is in set3
		for _, p in ipairs({ { set = "all" }, { set = "bogus", rule = "bogus" }, {} }) do
			tavg, use, occd = m:average(600, p, nil)
			assert.are.same({ 2100, { 1, 2, 3 }, {} }, { tavg, use, occd })
		end
		tavg, use, occd = m:average(600, nil, nil)
		assert.are.same({ 2100, { 1, 2, 3 }, {} }, { tavg, use, occd })
		tavg, use, occd = m:average(600, { rule = "triple" }, nil)
		assert.are.same({ sensors.rmean(2000 + 3 * 2100 + 2200, 5), { 1, 2, 3 }, { 2 } }, { tavg, use, occd })
	end)

	it("takes Nmin 2 with three or more slots configured, else 1 (SG10)", function()
		assert.are.equal(2, make(three()).cfg.nmin)
		assert.are.equal(1, make({ slots = { { weight = 1 }, nil, { weight = 0 } } }).cfg.nmin)
		assert.are.equal(0, make({ nmin = 0, slots = { { weight = 1 } } }).cfg.nmin)
	end)

	it("fires too_few on entry and every day while it lasts, with since when (SG10, SG8)", function()
		local m = make(three())
		m:report(0, 1, 2100)
		assert.is_nil((m:average(0, nil, nil)))
		assert.are.same({ { kind = "too_few", now = 0, count = 1, nmin = 2, since = 0 } }, m:drain())
		m:average(3600, nil, nil)
		assert.are.same({}, m:drain())
		m:average(86400, nil, nil)
		assert.are.same({ { kind = "too_few", now = 86400, count = 1, nmin = 2, since = 0 } }, m:drain())
		m:report(86400, 2, 2100)
		m:report(86400, 1, 2100)
		assert.are.equal(2100, (m:average(86410, nil, nil)))
		m:unavailable(86420, 2)
		m:drain()
		m:average(86430, nil, nil)
		assert.are.same({}, m:drain()) -- a new spell within the hour of the last event: no flood
		m:report(86440, 2, 2100)
		m:report(86440 + 180, 2, 2100)
		assert.are.equal(2100, (m:average(86440 + 180, nil, nil)))
		m:unavailable(90100, 2)
		m:drain()
		m:average(90100, nil, nil)
		assert.are.same({ { kind = "too_few", now = 90100, count = 1, nmin = 2, since = 90100 } }, m:drain())
		local none = make({})
		none:average(0, nil, nil)
		assert.are.same({}, none:drain()) -- no slot configured: averaging is not in use
	end)

	it("starts from a damaged save without raising or keeping what a report could not have set", function()
		local m = make(three())
		for _, per in ipairs({ 5, "x", { 7 }, { { value = "x" } }, { { value = 0, t_report = 0 } } }) do
			m:start(1000, per, 0)
			m:tick(1030, nil)
			assert.is_nil((m:average(1030, nil, nil)))
			assert.is_nil(m.value[1])
		end
		m:start(1000, { { value = 2100, t_report = 10, t_change = 10, lo = 2000 } }, 0) -- a range of one end
		m:tick(1030, nil)
		assert.is_nil(m.lo[1])
		m:start(1000, { { value = 2100, t_report = -50, t_change = -50 } }, 0) -- an age from the future
		m:tick(1030, nil)
		assert.is_true(m.stale[1])
		m:start(1000, { nil, nil, nil, { value = 2100, t_report = 0 } }, 0) -- a slot the configuration no longer has
		assert.is_nil(m.value[4])
	end)

	it("holds nothing for a slot without configuration, and forgets on clear and set_config (SG15)", function()
		local m = make({ slots = { { weight = 1 } } })
		m:report(0, 2, 2100)
		m:occupancy(0, 2, true)
		m:unavailable(0, 2)
		assert.is_nil(m.value[2])
		assert.are.same({}, m:drain())
		m:report(0, 1, 2100)
		m:clear(1)
		assert.is_nil(m.value[1])
		assert.is_nil((m:average(0, nil, nil)))
		m:report(10, 1, 2200)
		m:set_config({ slots = { nil, { weight = 1 } } })
		assert.is_nil(m.value[1])
		m:report(20, 2, 2300)
		assert.are.equal(2300, (m:average(20, nil, nil)))
	end)

	it("survives a gap without a number and a source that raises", function()
		local m = sensors.new({ slots = { { weight = 1 } } }, function()
			error("the source is gone")
		end)
		m:report(0, 1, 2100)
		m:gap(100, nil)
		m:gap(100, -5)
		m:tick(130, nil)
		assert.are.equal(2100, (m:average(130, nil, nil)))
	end)

	it("treats a negative start age as unknown: every slot with a value stale", function()
		local m = make(three())
		m:report(0, 1, 2100)
		local per = m:persisted(100)
		m:start(50, per, -5)
		assert.is_true(m.stale[1])
		assert.is_false(m.stale[2])
		assert.are.equal(50, m.t_report[1])
		assert.are.equal(m.cfg.S + 1, m.glost)
	end)

	it("takes a late answer through report, and tells the caller when a rejoin ask is due", function()
		local m = make(three())
		m:report(0, 1, 2100)
		m:unavailable(10, 1)
		assert.is_nil(m:next_rejoin())
		m:report(20, 1, 2100)
		assert.are.equal(200, m:next_rejoin())
		m:rejoin_asks(199)
		assert.are.same({}, asks)
		m:rejoin_asks(200) -- no answer now
		assert.are.same({ 1 }, asks)
		assert.is_true(m.stale[1])
		m:report(230, 1, 2100) -- the answer, later
		assert.is_false(m.stale[1])
		assert.is_nil(m:next_rejoin())
	end)

	it("persists one table per slot, ages as of the save, booleans always present", function()
		local m = make(three())
		m:report(100, 1, 2100)
		m:occupancy(150, 1, true)
		local per = m:persisted(400)
		assert.are.equal(8, #per)
		assert.are.same({ value = 2100, t_report = 300, t_change = 300, occ = true, t_occ = 250, occ_since = 250,
			occ_eff = false }, per[1])
		assert.are.same({ occ = false, occ_eff = false }, per[2])
		local again = make(three())
		again:start(1000, json.decode(json.encode(per)), 60)
		assert.are.equal(1000 - 60 - 300, again.t_report[1])
		assert.are.equal(2100, again.value[1])
	end)

	it("refuses a bad configuration and a bad slot number", function()
		assert.has_error(function() sensors.new({}, nil) end)
		assert.has_error(function() make({ slots = { { weight = 11 } } }) end)
		assert.has_error(function() make({ slots = { { weight = 1.5 } } }) end)
		assert.has_error(function() make({ slots = { { weight = 1, sets = { set5 = true } } } }) end)
		assert.has_error(function() make({ slots = { { weight = 1, sets = { all = true } } } }) end)
		assert.has_error(function() make({ S = "1800" }) end)
		assert.has_error(function() make({ nmin = -1 }) end)
		local m = make(three())
		assert.has_error(function() m:report(0, 9, 2100) end)
		assert.has_error(function() m:occupancy(0, 0, true) end)
	end)
	describe("weights per preset and the thermostat as a source (D33, #98)", function()
		it("takes a preset's weight over the slot's, and the slot's when the preset has none", function()
			local m = make({ slots = { { weight = 1 }, { weight = 1 } } })
			m:report(10, 1, 2000)
			m:report(10, 2, 2300)
			assert.equal(2150, (m:average(20, {}, nil)))
			assert.equal(2225, (m:average(20, { weights = { [2] = 3 } }, nil)))
			assert.equal(2000, (m:average(20, { weights = { [2] = 0 } }, nil)))
			-- A slot at 0 in Composer counts when the preset gives it a weight.
			m:set_config({ slots = { { weight = 1 }, { weight = 0 } } })
			assert.equal(2000, (m:average(20, {}, nil)))
			assert.equal(2150, (m:average(20, { weights = { [2] = 1 } }, nil)))
			-- A weight that is not a whole number 0 to 10 is no weight: the slot's counts.
			assert.equal(2000, (m:average(20, { weights = { [2] = 11, [1] = "x" } }, nil)))
		end)

		it("keeps an excluded slot out whatever the preset says (SG17)", function()
			local m = make({ slots = { { weight = 1 }, { weight = 1, excluded = true } } })
			m:report(10, 1, 2000)
			m:report(10, 2, 2300)
			assert.equal(2000, (m:average(20, { weights = { [2] = 5 } }, nil)))
		end)

		it("averages the thermostat with its weight, never dropping it as a far reading", function()
			local m = make({ tweight = 1, slots = { { weight = 1 } } })
			m:report(10, 1, 2000)
			local tavg, use, _, used_t = m:average(20, {}, 2200)
			assert.same({ 2100, { 1 }, true }, { tavg, use, used_t })
			assert.equal(2133, (m:average(20, { weights = { t = 2 } }, 2200)))
			assert.equal(2000, (m:average(20, { weights = { t = 0 } }, 2200)))
			-- No reading from the thermostat: the rooms alone.
			assert.equal(2000, (m:average(20, {}, nil)))
			-- Only the thermostat: its own reading, the plain thermostat.
			assert.equal(2200, (m:average(20, { weights = { [1] = 0 } }, 2200)))
		end)

		it("counts the thermostat toward the least number; the rule only leaves it out while a room is occupied", function()
			local m = make({ tweight = 1, nmin = 2, slots = { { weight = 1 } } })
			assert.is_nil((m:average(20, {}, 2200)))
			m:report(10, 1, 2000)
			assert.equal(2100, (m:average(20, {}, 2200)))
			m:occupancy(10, 1, true)
			m:tick(700, 2200) -- the occupancy hold (SG16) is over
			local tavg, _, _, used_t = m:average(700, { rule = "only" }, 2200)
			assert.same({ 2000, false }, { tavg, used_t })
		end)

		it("judges Auto's least number by the preset: one room, or the thermostat alone, is enough (review)", function()
			local m = make({ tweight = 0, slots = { { weight = 1 }, { weight = 1 }, { weight = 1 } } })
			m:report(10, 1, 2000)
			assert.is_nil((m:average(20, {}, 2200))) -- three configured, one fresh: too few
			assert.equal(2000, (m:average(20, { weights = { [2] = 0, [3] = 0 } }, 2200)))
			assert.equal(2200, (m:average(20, { weights = { [1] = 0, [2] = 0, [3] = 0, t = 1 } }, 2200)))
			assert.equal(1, m.fresh)
		end)

		it("refuses a thermostat weight outside 0 to 10", function()
			assert.has_error(function() make({ tweight = 11 }) end)
			assert.has_error(function() make({ tweight = 1.5 }) end)
		end)
	end)
end)
