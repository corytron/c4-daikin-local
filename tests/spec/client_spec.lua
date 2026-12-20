-- dk.client: the Daikin Local API client of docs/design.md sections 3, 4.4 ("The client", E3, E4) and 7.
-- Copyright 2026 Cory Fair. Licensed under the Apache License, Version 2.0.
--
-- The bodies are built from the key list of /query/info (section 3, and the probe's key list in
-- section 2.1) with placeholder values only. The queue runs on a virtual clock and a fake
-- transport: no real waiting.

local json = require("dkjson")
local client = require("dk.client")

local function decode(text)
	local value, _, err = json.decode(text)
	if err then
		error(err)
	end
	return value
end

local NIL = {}

-- A /query/info answer: the documented keys with placeholder values (68 °F heat, 72 °F cool in auto,
-- the limits and delta of section 2.1), changed by `over` (NIL removes a key).
local function info_table(over)
	local t = {
		name = "Room A", mode = 3, availableModes = { 0, 1, 2, 3, 4 }, state = 5, fan = 0, fanState = 0,
		tempUnits = 0, spaceTemp = 21.1, heatSetpoint = 20, coolSetpoint = 22.2, coolSetpointMax = 32.2,
		coolSetpointMin = 12, heatSetpointMax = 30.2, heatSetpointMin = 10, setpointDelta = 2, spaceHum = 45,
	}
	for k, v in pairs(over or {}) do
		if v == NIL then
			t[k] = nil
		else
			t[k] = v
		end
	end
	return t
end

local function info(over)
	return json.encode(info_table(over))
end

local REFUSAL_GAP = '{"error":true,"reason":"In Auto mode, coolSetpoint must be at least setpointDelta degrees '
	.. 'higher than heatSetpoint"}'
local TOO_MANY = '{"error":true,"reason":"Too many requests"}'

describe("dk.client.parse_info", function()
	local function bad(over_or_body, want_kind, want_reason)
		local body = type(over_or_body) == "string" and over_or_body or info(over_or_body)
		local poll, reason, kind = client.parse_info(body, decode)
		assert.is_nil(poll)
		assert.equal(want_kind, kind)
		if want_reason then
			assert.truthy(reason:find(want_reason, 1, true), reason)
		end
		return reason
	end

	it("turns a complete answer into a poll in cC, with the display extras", function()
		local poll = assert(client.parse_info(info(), decode))
		assert.same({
			mode = 3, heat = 2000, cool = 2220, tstat = 2110, limits = { 1000, 3020, 1200, 3220 }, delta = 200,
			units = 0, name = "Room A", humidity = 45, state = 5, fan = 0, fan_state = 0,
			available_modes = { 0, 1, 2, 3, 4 },
		}, poll)
	end)

	it("converts at the edge with floor(x * 100 + 0.5): 72 °F reads 22.2 and is 2220, a limit of 30.2 is 3020",
		function()
			local poll = assert(client.parse_info(info({ coolSetpoint = 22.2, heatSetpointMax = 30.2 }), decode))
			assert.equal(2220, poll.cool)
			assert.equal(3020, poll.limits[2])
			assert.equal(2220, client.cc(22.2))
			assert.equal(-40, client.cc(-0.4))
			-- every tenth the thermostat holds, from the text it sends, is an exact multiple of 10
			for tenths = 0, 500 do
				local text = string.format("%d.%d", math.floor(tenths / 10), tenths % 10)
				assert.equal(tenths * 10, client.cc(decode(text)), text)
			end
		end)

	it("reads Celsius units and every mode 0 to 4", function()
		for mode = 0, 4 do
			local poll = assert(client.parse_info(info({ mode = mode, tempUnits = 1 }), decode))
			assert.equal(mode, poll.mode)
			assert.equal(1, poll.units)
		end
	end)

	it("is a bad poll when the answer is not a JSON object", function()
		bad("", "unreadable", "empty")
		bad("   ", "unreadable", "empty")
		bad("<html>busy</html>", "unreadable", "not a JSON object")
		bad('"text"', "unreadable", "not a JSON object")
		bad("42", "unreadable", "not a JSON object")
		local poll, _, kind = client.parse_info(nil, decode)
		assert.is_nil(poll)
		assert.equal("unreadable", kind)
		-- a decoder that answers nil (C4:JsonDecode's other documented behaviour) is the same
		poll, _, kind = client.parse_info("{", function() return nil, "bad" end)
		assert.is_nil(poll)
		assert.equal("unreadable", kind)
	end)

	it("is a bad poll that keeps the thermostat's reason when it answers error: true", function()
		assert.equal("Too many requests", bad(TOO_MANY, "refused"))
		assert.equal("no reason given", bad('{"error":true}', "refused"))
		assert.equal("a b", bad('{"error":true,"reason":"a\\nb"}', "refused"))
	end)

	it("reads an answer that says error: false like any other", function()
		local poll = assert(client.parse_info(info({ error = false }), decode))
		assert.equal(2000, poll.heat)
	end)

	it("is an API change (DF11) when a required key is missing or not a number", function()
		for _, key in ipairs({ "mode", "heatSetpoint", "coolSetpoint", "spaceTemp", "heatSetpointMin",
			"heatSetpointMax", "coolSetpointMin", "coolSetpointMax", "setpointDelta", "tempUnits" }) do
			bad({ [key] = NIL }, "api", "missing key " .. key)
			bad({ [key] = "20" }, "api", key .. " is not a number")
			bad({ [key] = true }, "api", key .. " is not a number")
		end
		bad("[1, 2]", "api", "missing key mode")
	end)

	it("is implausible with a mode outside 0 to 4 (E3)", function()
		bad({ mode = 5 }, "implausible", "mode 5")
		bad({ mode = 6 }, "implausible", "mode 6")
		bad({ mode = -1 }, "implausible", "mode -1")
		bad({ mode = 1.5 }, "implausible", "mode 1.5")
	end)

	it("is implausible with units neither 0 nor 1", function()
		bad({ tempUnits = 2 }, "implausible", "tempUnits 2")
		bad({ tempUnits = 0.5 }, "implausible", "tempUnits 0.5")
	end)

	it("is implausible with spaceTemp exactly 255, the placeholder of a restart (section 4.4)", function()
		bad({ spaceTemp = 255 }, "implausible", "spaceTemp is 255")
	end)

	it("hands any other spaceTemp outside 0 to 50 °C on as absent (E3)", function()
		for _, x in ipairs({ 50.1, -0.1, 254.9, 255.1, 1000 }) do
			local poll = assert(client.parse_info(info({ spaceTemp = x }), decode))
			assert.is_nil(poll.tstat)
			assert.equal(client.cc(x), poll.tstat_raw)
		end
		assert.equal(0, assert(client.parse_info(info({ spaceTemp = 0 }), decode)).tstat)
		assert.equal(5000, assert(client.parse_info(info({ spaceTemp = 50 }), decode)).tstat)
	end)

	it("is implausible with a limit outside 0 to 50 °C", function()
		bad({ heatSetpointMin = -0.1 }, "implausible", "heatSetpointMin -10 cC")
		bad({ coolSetpointMax = 50.1, coolSetpoint = 22.2 }, "implausible", "coolSetpointMax 5010 cC")
		bad({ heatSetpointMax = 255 }, "implausible", "heatSetpointMax")
		bad({ coolSetpointMin = 60 }, "implausible", "coolSetpointMin")
		assert.truthy(client.parse_info(info({ coolSetpointMax = 50 }), decode))
		assert.truthy(client.parse_info(info({ heatSetpointMin = 0 }), decode))
	end)

	it("is implausible with limits out of order", function()
		bad({ heatSetpointMin = 30.3 }, "implausible", "out of order")
		bad({ coolSetpointMin = 32.3 }, "implausible", "out of order")
		-- equal limits are in order
		assert.truthy(client.parse_info(info({ heatSetpointMin = 20, heatSetpointMax = 20 }), decode))
	end)

	it("is implausible with a setpoint more than tol outside its own limits", function()
		bad({ heatSetpoint = 9.9 }, "implausible", "heatSetpoint 990 cC is outside")
		bad({ heatSetpoint = 30.3 }, "implausible", "heatSetpoint 3030 cC")
		bad({ coolSetpoint = 11.9 }, "implausible", "coolSetpoint 1190 cC")
		bad({ coolSetpoint = 32.3 }, "implausible", "coolSetpoint 3230 cC")
		-- at the limit, and within tol (5) of it, is a poll
		for _, x in ipairs({ 10, 9.95, 30.2, 30.25 }) do
			assert.truthy(client.parse_info(info({ heatSetpoint = x }), decode), tostring(x))
		end
		-- tol is the caller's (section 4.2)
		assert.is_nil(client.parse_info(info({ heatSetpoint = 9.95 }), decode, 0))
		assert.truthy(client.parse_info(info({ heatSetpoint = 9.9 }), decode, 10))
	end)

	it("is implausible with a setpointDelta outside 0 to 50 °C", function()
		bad({ setpointDelta = -1 }, "implausible", "setpointDelta")
		bad({ setpointDelta = 51 }, "implausible", "setpointDelta")
	end)

	it("leaves out a display extra the thermostat does not send in the documented shape", function()
		local poll = assert(client.parse_info(info({
			name = 7, spaceHum = 101, state = "idle", fan = 1.5, fanState = NIL, availableModes = "all",
		}), decode))
		assert.is_nil(poll.name)
		assert.is_nil(poll.humidity)
		assert.is_nil(poll.state)
		assert.is_nil(poll.fan)
		assert.is_nil(poll.fan_state)
		assert.is_nil(poll.available_modes)
		assert.equal(2220, poll.cool)
		poll = assert(client.parse_info(info({ availableModes = { 0, 1, "x", 3.5, 4 } }), decode))
		assert.same({ 0, 1, 4 }, poll.available_modes)
	end)
end)

describe("dk.client.format_control", function()
	it("sends both setpoints with exactly one decimal, the mode left out when nil", function()
		assert.equal("heatSetpoint=20.0&coolSetpoint=22.2", client.format_control({ heat = 2000, cool = 2220 }))
		assert.equal("heatSetpoint=19.7&coolSetpoint=30.2", client.format_control({ heat = 1970, cool = 3020 }))
		assert.equal("heatSetpoint=0.0&coolSetpoint=50.0", client.format_control({ heat = 0, cool = 5000 }))
	end)

	it("puts the mode first when the send carries one", function()
		assert.equal("mode=3&heatSetpoint=20.0&coolSetpoint=22.2",
			client.format_control({ heat = 2000, cool = 2220, mode = 3 }))
		assert.equal("mode=4&heatSetpoint=20.0&coolSetpoint=22.2",
			client.format_control({ heat = 2000, cool = 2220, mode = 4 }))
	end)

	it("sends the mode alone for a switch to off (section 4.4 send step 6)", function()
		assert.equal("mode=0", client.format_control({ heat = 2000, cool = 2220, mode = 0 }))
		assert.equal("mode=0", client.format_control({ mode = 0 }))
	end)

	it("rounds a value finer than a tenth half up, still to one decimal", function()
		assert.equal("heatSetpoint=22.3&coolSetpoint=22.2", client.format_control({ heat = 2225, cool = 2224 }))
		assert.equal("-0.5", client.wire(-50))
	end)

	it("refuses a send it cannot write", function()
		for _, send in ipairs({
			{ heat = 2000, cool = 2220, mode = 5 }, { heat = 2000, cool = 2220, mode = 1.5 },
			{ heat = 2000 }, { cool = 2220 }, { heat = "20", cool = 2220 }, { heat = 2000.5, cool = 2220 },
			{ heat = 0 / 0, cool = 2220 }, { heat = math.huge, cool = 2220 },
		}) do
			local body, why = client.format_control(send)
			assert.is_nil(body)
			assert.is_string(why)
		end
		assert.is_nil(client.format_control(nil))
	end)
end)

describe("dk.client.classify_write", function()
	it("is ok for an empty 2xx, or error: false", function()
		assert.equal("ok", client.classify_write(200, "", decode))
		assert.equal("ok", client.classify_write(200, nil, decode))
		assert.equal("ok", client.classify_write(204, "  \r\n", decode))
		assert.equal("ok", client.classify_write(200, '{"error":false}', decode))
	end)

	it("is refused with the reason for error: true (section 2.1)", function()
		local result, reason = client.classify_write(200, '{"error":true,"reason":"heatSetpoint out of range"}', decode)
		assert.equal("refused", result)
		assert.equal("heatSetpoint out of range", reason)
		result, reason = client.classify_write(200, REFUSAL_GAP, decode)
		assert.equal("refused", result)
		assert.truthy(reason:find("In Auto mode", 1, true))
	end)

	it("takes too many requests for a failed write, not a refusal of the values (E4)", function()
		assert.same({ "failed", "Too many requests" }, { client.classify_write(200, TOO_MANY, decode) })
	end)

	it("is failed for anything else", function()
		assert.same({ "failed", "no answer" }, { client.classify_write(nil, nil, decode) })
		assert.same({ "failed", "HTTP 500" }, { client.classify_write(500, "", decode) })
		assert.same({ "failed", "HTTP 301" }, { client.classify_write(301, "", decode) })
		assert.equal("failed", client.classify_write(200, "OK", decode))
		assert.equal("failed", client.classify_write(200, '{"result":1}', decode))
		assert.equal("failed", client.classify_write(200, '{"error":"yes"}', decode))
	end)
end)

describe("dk.client.parse_identity", function()
	it("keeps the documented keys of GET /", function()
		local body = '{"api_ver":1,"type":"residential","model":"ONETOUCH","brand":"DK","firmware":"0.0.0","x":{}}'
		assert.same({ api_ver = 1, type = "residential", model = "ONETOUCH", brand = "DK", firmware = "0.0.0" },
			client.parse_identity(body, decode))
		assert.same({}, client.parse_identity('{"model":{}}', decode))
	end)

	it("answers nil and why for an answer that is not one", function()
		local info_, why = client.parse_identity("nope", decode)
		assert.is_nil(info_)
		assert.equal("not a JSON object", why)
		assert.same({ nil, "Too many requests" }, { client.parse_identity(TOO_MANY, decode) })
	end)
end)

-- The queue ------------------------------------------------------------------------------------

-- A virtual clock with a timer list: advance(dt) fires what falls due on the way, in order.
local function new_clock()
	local c = { t = 0, timers = {} }
	function c.now() return c.t end
	function c.after(seconds, fn)
		local timer = { at = c.t + seconds, fn = fn }
		c.timers[#c.timers + 1] = timer
		return { Cancel = function() timer.dead = true end }
	end
	function c.advance(dt)
		local target = c.t + dt
		while true do
			local next_timer
			for _, timer in ipairs(c.timers) do
				if not timer.dead and timer.at <= target + 1e-9 and (not next_timer or timer.at < next_timer.at) then
					next_timer = timer
				end
			end
			if not next_timer then
				break
			end
			next_timer.dead = true
			c.t = math.max(c.t, next_timer.at)
			next_timer.fn()
		end
		c.t = target
	end
	function c.live()
		local n = 0
		for _, timer in ipairs(c.timers) do
			if not timer.dead then n = n + 1 end
		end
		return n
	end
	return c
end

local ALLOWED = { ["GET /"] = true, ["GET /query/info"] = true, ["POST /control"] = true }

local function harness(opts)
	local h = { clock = new_clock(), reqs = {}, polls = {}, bad = {}, writes = {}, wseq = {}, online = {}, logs = {} }
	local o = {
		transport = function(method, path, body, done)
			assert.truthy(ALLOWED[method .. " " .. path], method .. " " .. path)
			h.reqs[#h.reqs + 1] = { method = method, path = path, body = body, done = done, at = h.clock.t }
		end,
		now = h.clock.now, after = h.clock.after, decode = decode,
		on_poll = function(poll) h.polls[#h.polls + 1] = poll end,
		on_bad_poll = function(reason, kind) h.bad[#h.bad + 1] = { reason = reason, kind = kind } end,
		on_write = function(result, reason, seq, latest)
			h.writes[#h.writes + 1] = { result = result, reason = reason }
			h.wseq[#h.wseq + 1] = { seq = seq, latest = latest }
		end,
		on_online = function(online) h.online[#h.online + 1] = online end,
		log = function(level, text) h.logs[#h.logs + 1] = level .. " " .. text end,
	}
	for k, v in pairs(opts or {}) do
		o[k] = v
	end
	h.c = client.new(o)
	function h.last() return h.reqs[#h.reqs] end
	-- Answers the newest request after `ms` of virtual time.
	function h.answer(status, body, ms)
		h.clock.advance((ms or 50) / 1000)
		h.last().done(status, body)
	end
	function h.good(ms) h.answer(200, info(), ms) end
	function h.times()
		local out = {}
		for i, r in ipairs(h.reqs) do out[i] = r.at end
		return out
	end
	return h
end

local function near(want, got)
	assert.truthy(math.abs(want - got) < 1e-6, string.format("want %s, got %s", tostring(want), tostring(got)))
end

describe("dk.client queue", function()
	it("polls at start, reports online at the first good poll, then polls every interval after the last ended",
		function()
			local h = harness()
			h.c:start()
			assert.equal(1, #h.reqs)
			assert.same({ "GET", "/query/info" }, { h.last().method, h.last().path })
			h.good(50)
			assert.equal(1, #h.polls)
			assert.same({ true }, h.online)
			assert.is_true(h.c:online())
			h.clock.advance(29.9)
			assert.equal(1, #h.reqs)
			h.clock.advance(0.2)
			assert.equal(2, #h.reqs)
			near(30.05, h.last().at)
			h.good()
			assert.same({ true }, h.online) -- reported on change only
		end)

	it("starts once; stop forgets a request in flight and drops its late answer", function()
		local h = harness()
		h.c:start()
		h.c:start()
		assert.equal(1, #h.reqs)
		h.c:stop()
		h.good()
		assert.equal(0, #h.polls)
		h.clock.advance(100)
		assert.equal(1, #h.reqs)
		assert.equal(0, h.clock.live())
		assert.same({ nil, "the client is stopped" }, { h.c:write({ heat = 2000, cool = 2220 }) })
		local got
		h.c:identity(function(i, why) got = { i, why } end)
		assert.same({ nil, "the client is stopped" }, got)
		h.c:poll_now()
		assert.equal(1, #h.reqs)
	end)

	it("keeps one request in flight; a poll asked for meanwhile goes 1 s after the answer", function()
		local h = harness()
		h.c:start()
		h.c:poll_now()
		h.c:poll_now()
		assert.equal(1, #h.reqs)
		h.good(200)
		assert.equal(1, #h.reqs)
		h.clock.advance(0.99)
		assert.equal(1, #h.reqs)
		h.clock.advance(0.02)
		assert.equal(2, #h.reqs)
		near(1.2, h.last().at)
		h.good()
		-- the asked-for poll took the slot; the next is an interval after it ended
		h.clock.advance(29.9)
		assert.equal(2, #h.reqs)
		h.clock.advance(0.2)
		assert.equal(3, #h.reqs)
	end)

	it("folds a poll asked for while one is waiting into it", function()
		local h = harness()
		h.c:start()
		h.good(50)
		h.clock.advance(5)
		h.c:poll_now() -- the gap has passed: it goes at once
		assert.equal(2, #h.reqs)
		h.good(50)
		h.c:poll_now()
		h.c:poll_now()
		h.clock.advance(0.5)
		h.c:poll_now()
		assert.equal(2, #h.reqs)
		h.clock.advance(0.6)
		assert.equal(3, #h.reqs)
		near(5.1 + 1, h.last().at)
		h.good()
		h.clock.advance(5)
		assert.equal(3, #h.reqs)
	end)

	it("holds a write for the settle time, and a newer write within it replaces the queued one", function()
		local h = harness()
		h.c:start()
		h.good(50)
		h.clock.advance(10)
		assert.equal("queued", h.c:write({ heat = 2000, cool = 2220 }))
		h.clock.advance(1)
		assert.equal("replaced", h.c:write({ heat = 2050, cool = 2280, mode = 3 }))
		assert.equal(1, #h.reqs)
		h.clock.advance(0.99)
		assert.equal(1, #h.reqs)
		h.clock.advance(0.02)
		assert.equal(2, #h.reqs)
		near(12.05, h.last().at) -- 2 s from when the first was queued, not from the replacement
		assert.same({ "POST", "/control", "mode=3&heatSetpoint=20.5&coolSetpoint=22.8" },
			{ h.last().method, h.last().path, h.last().body })
		h.answer(200, "")
		assert.same({ { result = "ok" } }, h.writes) -- one answer: the replaced write has none
	end)

	it("drops a waiting write, unsent, when may_write says no as it leaves the queue (DF9, E7)", function()
		local allowed = true
		local h = harness({ may_write = function() return allowed end })
		h.c:start()
		h.good(50)
		h.clock.advance(10)
		h.c:write({ heat = 2000, cool = 2220 })
		allowed = false -- writes stop inside the settle time
		h.clock.advance(3)
		assert.equal(1, #h.reqs) -- only the poll: no POST
		assert.same({ { result = "failed", reason = "not allowed" } }, h.writes)
		assert.same({ { seq = 1, latest = true } }, h.wseq)
		allowed = true
		h.c:write({ heat = 2050, cool = 2220 })
		h.clock.advance(3)
		assert.equal("POST", h.last().method)
		h.answer(200, "")
		h.c:write({ heat = 2100, cool = 2220 })
		h.c._may_write = function() error("boom") end -- a raising answer counts as no
		h.clock.advance(5)
		local posts = 0
		for _, r in ipairs(h.reqs) do
			posts = posts + (r.method == "POST" and 1 or 0)
		end
		assert.equal(1, posts)
		assert.same({ result = "failed", reason = "not allowed" }, h.writes[#h.writes])
	end)

	it("polls once more 3 s after a write (D11)", function()
		local h = harness({ settle = 0 })
		h.c:start()
		h.good(50)
		h.clock.advance(10)
		h.c:write({ heat = 2000, cool = 2220 })
		assert.equal(2, #h.reqs)
		h.answer(200, "", 100)
		local ended = h.clock.t
		h.clock.advance(2.9)
		assert.equal(2, #h.reqs)
		h.clock.advance(0.2)
		assert.equal(3, #h.reqs)
		assert.equal("/query/info", h.last().path)
		near(ended + 3, h.last().at)
	end)

	it("leaves at least 3 s from the end of one write to the start of the next", function()
		local h = harness()
		h.c:start()
		h.good(50)
		h.clock.advance(10)
		h.c:write({ heat = 2000, cool = 2220 })
		h.clock.advance(2)
		assert.equal("/control", h.last().path)
		h.answer(200, "", 100) -- ends at 12.15
		h.c:write({ heat = 2050, cool = 2220 }) -- settles until 14.15, the write gap holds it to 15.15
		h.clock.advance(1.99)
		h.clock.advance(1)
		assert.equal(2, #h.reqs)
		h.clock.advance(0.02)
		assert.equal(3, #h.reqs)
		near(15.15, h.last().at)
		assert.equal("/control", h.last().path)
		h.answer(200, "", 100)
		-- then the poll of D11, 3 s after that write ended
		h.clock.advance(3)
		assert.equal("/query/info", h.last().path)
	end)

	it("lets a poll use the slot while a write waits out its gap", function()
		local h = harness({ settle = 0 })
		h.c:start()
		h.good(50)
		h.clock.advance(10)
		h.c:write({ heat = 2000, cool = 2220 })
		h.answer(200, "", 50) -- ends at 10.1
		h.c:poll_now() -- at 11.1, after the request gap
		h.c:write({ heat = 2050, cool = 2220 }) -- at 13.1, after the write gap
		h.clock.advance(1)
		assert.equal("/query/info", h.last().path)
		h.good(50)
		h.clock.advance(2)
		assert.equal("/control", h.last().path)
		near(13.1, h.last().at)
	end)

	it("reports every write outcome and never retries one", function()
		local h = harness({ settle = 0 })
		h.c:start()
		h.good(50)
		local function write_and_answer(status, body)
			h.clock.advance(10)
			h.c:write({ heat = 2000, cool = 2220 })
			assert.equal("/control", h.last().path)
			h.answer(status, body)
			h.clock.advance(3.5) -- the poll after the write
			assert.equal("/query/info", h.last().path)
			h.good()
		end
		write_and_answer(200, "")
		write_and_answer(200, '{"error":false}')
		write_and_answer(200, '{"error":true,"reason":"heatSetpoint out of range"}')
		write_and_answer(500, "")
		write_and_answer(200, "garbage")
		assert.same({
			{ result = "ok" }, { result = "ok" }, { result = "refused", reason = "heatSetpoint out of range" },
			{ result = "failed", reason = "HTTP 500" }, { result = "failed", reason = "the answer is not a JSON object" },
		}, h.writes)
		local writes = 0
		for _, r in ipairs(h.reqs) do
			if r.path == "/control" then writes = writes + 1 end
		end
		assert.equal(5, writes)
	end)

	it("reports a write that never answers as failed, and drops its late answer", function()
		local h = harness({ settle = 0 })
		h.c:start()
		h.good(50)
		h.clock.advance(10)
		h.c:write({ heat = 2000, cool = 2220 })
		local stuck = h.last()
		h.clock.advance(9.9)
		assert.same({}, h.writes)
		h.clock.advance(0.2)
		assert.same({ { result = "failed", reason = "no answer in 10 s" } }, h.writes)
		stuck.done(200, "")
		assert.equal(1, #h.writes)
	end)

	it("refuses a send it cannot write and queues nothing", function()
		local h = harness()
		h.c:start()
		h.good()
		local answer, why = h.c:write({ heat = 2000, cool = 2220, mode = 9 })
		assert.is_nil(answer)
		assert.truthy(why:find("mode 9", 1, true))
		h.clock.advance(10)
		assert.equal(1, #h.reqs)
	end)

	it("reports offline after three failed polls in a row, and online again at the first good one", function()
		local h = harness()
		h.c:start()
		h.good()
		h.clock.advance(30.1)
		h.answer(nil, nil) -- a transport that gave no status
		assert.same({ { reason = "HTTP nil", kind = "failed" } }, h.bad)
		h.clock.advance(40)
		h.last().done(nil, nil, "connect", "transfer error 7: refused")
		assert.same({ true }, h.online)
		h.clock.advance(40)
		h.answer(503, "")
		assert.same({ true, false }, h.online)
		assert.is_false(h.c:online())
		assert.same({ "failed", "failed", "failed" }, { h.bad[1].kind, h.bad[2].kind, h.bad[3].kind })
		h.clock.advance(60)
		h.last().done(nil, nil, "timeout", "transfer error 28: timed out")
		assert.same({ true, false }, h.online) -- once
		h.clock.advance(60)
		h.good()
		assert.same({ true, false, true }, h.online)
		assert.equal(2, #h.polls)
	end)

	it("counts toward offline only a poll that nothing, or not the thermostat, answered (DF4, DF11, E3)", function()
		local h = harness()
		h.c:start()
		h.clock.advance(10.01) -- the first never answers
		assert.same({ reason = "no answer in 10 s", kind = "failed" }, h.bad[1])
		h.clock.advance(31)
		h.answer(200, "not json")
		h.clock.advance(31)
		assert.same({}, h.online)
		h.answer(200, info({ spaceTemp = 255 }))
		assert.same({ true }, h.online) -- the thermostat answered: reachable, though the poll is not used
		assert.same({ "failed", "unreadable", "implausible" }, { h.bad[1].kind, h.bad[2].kind, h.bad[3].kind })
		h.clock.advance(31)
		h.answer(200, info({ setpointDelta = NIL }))
		assert.same({ reason = "missing key setpointDelta", kind = "api" }, h.bad[4])
		assert.same({ true }, h.online)
		assert.equal(0, #h.polls) -- the engine only ever sees complete polls
		for _ = 1, 3 do
			h.clock.advance(31)
			h.answer(200, "not json")
		end
		assert.same({ true, false }, h.online) -- three in a row
	end)

	it("drops the queued write when the thermostat goes offline (section 7)", function()
		local h = harness({ settle = 600 })
		h.c:start()
		h.good()
		h.c:write({ heat = 2000, cool = 2220 }) -- held by the settle time
		for _ = 1, 3 do
			h.clock.advance(31) -- a poll goes out
			h.clock.advance(10.01) -- and never answers
		end
		assert.same({ true, false }, h.online)
		assert.same({ result = "failed", reason = "the thermostat is offline" }, h.writes[1])
	end)

	it("backs off a slow or busy thermostat, and a good answer clears the back-off", function()
		local h = harness()
		h.c:start()
		h.answer(200, TOO_MANY, 50)
		assert.same({ reason = "Too many requests", kind = "refused" }, h.bad[1])
		assert.equal(2, h.c:backoff())
		h.c:poll_now()
		h.clock.advance(2.9)
		assert.equal(1, #h.reqs)
		h.clock.advance(0.2)
		assert.equal(2, #h.reqs) -- 1 s gap + 2 s back-off
		near(3.05, h.last().at)
		h.answer(nil, nil, nil)
		h.last().done(nil, nil, "timeout", "x")
		assert.equal(4, h.c:backoff())
		h.c:poll_now()
		h.clock.advance(4.9)
		assert.equal(2, #h.reqs)
		h.clock.advance(0.2)
		assert.equal(3, #h.reqs)
		for _ = 1, 6 do
			h.last().done(nil, nil, "timeout", "x")
			h.c:poll_now()
			h.clock.advance(31)
		end
		assert.equal(30, h.c:backoff()) -- capped
		h.good()
		assert.equal(0, h.c:backoff())
		-- a bad poll that is not about pace does not back off
		h.c:poll_now()
		h.clock.advance(1.1)
		h.answer(200, info({ mode = 7 }))
		assert.equal(0, h.c:backoff())
	end)

	it("backs off after a write refused as too many requests, or one that failed", function()
		local h = harness({ settle = 0 })
		h.c:start()
		h.good()
		h.clock.advance(10)
		h.c:write({ heat = 2000, cool = 2220 })
		h.answer(200, TOO_MANY)
		assert.same({ result = "failed", reason = "Too many requests" }, h.writes[1])
		assert.equal(2, h.c:backoff())
		h.clock.advance(3.5)
		h.good()
		h.clock.advance(10)
		h.c:write({ heat = 2000, cool = 2220 })
		h.answer(200, '{"error":true,"reason":"heatSetpoint out of range"}')
		assert.equal(0, h.c:backoff()) -- a refusal on the values is not about pace
	end)

	it("shares one GET / among the identity asks made together", function()
		local h = harness()
		h.c:start()
		local got = {}
		h.c:identity(function(i, why) got[#got + 1] = { i, why } end)
		h.c:identity(function(i, why) got[#got + 1] = { i, why } end)
		h.good(50)
		h.clock.advance(1)
		assert.same({ "GET", "/" }, { h.last().method, h.last().path })
		h.answer(200, '{"api_ver":1,"model":"ONETOUCH","brand":"DK","type":"residential","firmware":"0.0.0"}')
		assert.equal(2, #got)
		assert.equal("ONETOUCH", got[1][1].model)
		assert.equal(1, got[2][1].api_ver)
		h.c:identity(function(i, why) got[#got + 1] = { i, why } end)
		h.clock.advance(1.1)
		h.answer(404, "")
		assert.same({ nil, "HTTP 404" }, got[3])
		assert.equal(2, h.c:backoff())
	end)

	it("survives a callback that raises, a transport that raises and one that answers at once", function()
		local h = harness({ on_poll = function() error("engine raised") end })
		h.c:start()
		h.good()
		assert.truthy(h.logs[#h.logs]:find("on_poll raised", 1, true))
		h.clock.advance(30.1)
		assert.equal(2, #h.reqs) -- the queue went on

		local calls = 0
		local bad = {}
		local c = client.new({
			transport = function() calls = calls + 1 error("no network") end,
			now = h.clock.now, after = h.clock.after, decode = decode,
			on_bad_poll = function(reason, kind) bad[#bad + 1] = { reason, kind } end,
		})
		c:start()
		assert.equal(1, calls)
		assert.equal("failed", bad[1][2])
		assert.truthy(bad[1][1]:find("the transport raised", 1, true))

		local sync_polls = 0
		local c2 = client.new({
			transport = function(_, _, _, done) done(200, info()) end,
			now = h.clock.now, after = h.clock.after, decode = decode,
			on_poll = function() sync_polls = sync_polls + 1 end,
		})
		c2:start()
		assert.equal(1, sync_polls)
		h.clock.advance(30.1)
		assert.equal(2, sync_polls)
	end)

	it("asks for its options and checks them", function()
		assert.has_error(function() client.new({}) end)
		assert.has_error(function()
			client.new({ transport = print, now = os.time, after = print, decode = decode, gap = -1 })
		end)
		assert.has_error(function()
			client.new({ transport = print, now = os.time, after = print, decode = decode, timeout = "5" })
		end)
	end)

	it("takes a timer handle that is a cancel function", function()
		local clock = new_clock()
		local function after(seconds, fn)
			local handle = clock.after(seconds, fn)
			return function() handle.Cancel() end
		end
		local reqs = {}
		local c = client.new({
			transport = function(_, path, _, done) reqs[#reqs + 1] = { path = path, done = done } end,
			now = clock.now, after = after, decode = decode,
		})
		c:start()
		reqs[1].done(200, info())
		c:stop()
		assert.equal(0, clock.live())
	end)
end)

describe("dk.client fan", function()
	local function fan_harness(opts)
		local fans = {}
		local o = { on_fan = function(result, reason, fan) fans[#fans + 1] = { result, reason, fan } end }
		for k, v in pairs(opts or {}) do o[k] = v end
		local h = harness(o)
		h.fans = fans
		h.c:start()
		h.good()
		return h
	end

	it("formats the fan key alone and refuses what is no fan value", function()
		assert.equal("fan=0", client.format_fan(0))
		assert.equal("fan=2", client.format_fan(2))
		for _, bad in ipairs({ 3, -1, 1.5, "1", false }) do
			assert.is_nil((client.format_fan(bad)))
		end
		assert.is_nil((client.format_fan(nil)))
	end)

	it("sends a fan change after the settle time, alone, and polls after it", function()
		local h = fan_harness()
		assert.equal("queued", h.c:set_fan(1))
		assert.equal(1, #h.reqs)
		h.clock.advance(2.1)
		assert.same({ "POST", "/control", "fan=1" }, { h.last().method, h.last().path, h.last().body })
		h.answer(200, "")
		assert.same({ { "ok", nil, 1 } }, h.fans)
		assert.equal(0, #h.writes) -- the engine's writes hear nothing of it
		h.clock.advance(3.1)
		assert.same({ "GET", "/query/info" }, { h.last().method, h.last().path })
	end)

	it("keeps only the newest fan change that has not gone out", function()
		local h = fan_harness()
		assert.equal("queued", h.c:set_fan(1))
		assert.equal("replaced", h.c:set_fan(2))
		h.clock.advance(2.1)
		assert.equal("fan=2", h.last().body)
		h.answer(200, "")
		assert.same({ { "ok", nil, 2 } }, h.fans)
		h.clock.advance(60)
		local posts = 0
		for _, r in ipairs(h.reqs) do
			posts = posts + (r.method == "POST" and 1 or 0)
		end
		assert.equal(1, posts)
	end)

	it("sends the engine's write first and spaces the fan change after it", function()
		local h = fan_harness()
		h.c:set_fan(1)
		h.c:write({ heat = 2000, cool = 2220 })
		h.clock.advance(2.1)
		assert.equal("heatSetpoint=20.0&coolSetpoint=22.2", h.last().body)
		local first = h.last().at
		h.answer(200, "")
		h.clock.advance(3.1)
		assert.equal("fan=1", h.last().body)
		assert.truthy(h.last().at >= first + 3)
		h.answer(200, "")
		assert.same({ { result = "ok" } }, h.writes)
		assert.same({ { "ok", nil, 1 } }, h.fans)
	end)

	it("reports a refused and a failed fan change", function()
		local h = fan_harness()
		h.c:set_fan(1)
		h.clock.advance(2.1)
		h.answer(200, '{"error":true,"reason":"busy"}')
		assert.same({ { "refused", "busy", 1 } }, h.fans)
		h.clock.advance(10)
		h.good()
		h.c:set_fan(2)
		h.clock.advance(5)
		assert.equal("fan=2", h.last().body)
		h.answer(500, "")
		assert.equal("failed", h.fans[2][1])
	end)

	it("sends no fan change when writes are not allowed, before the first poll, offline or stopped", function()
		local allowed = false
		local h = fan_harness({ may_write = function() return allowed end })
		h.c:set_fan(1)
		h.clock.advance(5)
		assert.same({ { "failed", "not allowed", 1 } }, h.fans)
		for _, r in ipairs(h.reqs) do
			assert.equal("GET", r.method)
		end
		local fresh = harness()
		fresh.c:start()
		assert.same({ nil, "the thermostat is offline" }, { fresh.c:set_fan(1) })
		h.c:stop()
		assert.same({ nil, "the client is stopped" }, { h.c:set_fan(1) })
	end)

	-- E12: the return write at removal has 5 s; a fan change picked just before must not take its turn.
	it("never sends a waiting fan change ahead of a waiting engine write", function()
		local h = fan_harness()
		h.c:set_fan(1)
		h.clock.advance(0.5)
		h.c:write({ heat = 2000, cool = 2220 })
		h.clock.advance(1.6) -- the fan's own settle time is over, the write's is not
		assert.equal("GET", h.last().method)
		h.clock.advance(0.5)
		assert.equal("heatSetpoint=20.0&coolSetpoint=22.2", h.last().body)
		h.answer(200, "")
		h.clock.advance(3.1)
		assert.equal("fan=1", h.last().body)
	end)

	it("spaces an engine write after a fan change as after a write", function()
		local h = fan_harness()
		h.c:set_fan(1)
		h.clock.advance(2.1)
		assert.equal("fan=1", h.last().body)
		h.answer(200, "")
		local ended = h.clock.t
		h.c:write({ heat = 2000, cool = 2220 })
		local sent = #h.reqs
		h.clock.advance(2.5) -- settled, but inside the gap between writes
		assert.equal(sent, #h.reqs)
		h.clock.advance(1)
		assert.equal("heatSetpoint=20.0&coolSetpoint=22.2", h.last().body)
		assert.truthy(h.last().at >= ended + 3)
	end)

	it("drops a waiting fan change when the thermostat goes offline, and answers one in flight at a stop", function()
		local h = fan_harness({ fail_limit = 1 })
		h.c:set_fan(1)
		local sent = #h.reqs
		h.c:poll_now()
		h.clock.advance(1.1) -- the gap after the last request
		assert.equal(sent + 1, #h.reqs)
		h.last().done(nil, nil, "timeout", "timeout") -- the poll fails: offline
		assert.same({ { "failed", "the thermostat is offline", 1 } }, h.fans)
		h.clock.advance(60)
		for _, r in ipairs(h.reqs) do
			assert.equal("GET", r.method)
		end
		local g = fan_harness()
		g.c:set_fan(2)
		g.clock.advance(2.1)
		assert.equal("fan=2", g.last().body)
		g.c:stop()
		assert.same({ { "failed", "the client is stopped", 2 } }, g.fans)
		g.c:start()
		g.good()
		g.clock.advance(60)
		local posts = 0
		for _, r in ipairs(g.reqs) do
			posts = posts + (r.method == "POST" and 1 or 0)
		end
		assert.equal(1, posts) -- nothing stale is sent after a restart
	end)

	it("drops a waiting fan change when the client stops", function()
		local h = fan_harness()
		h.c:set_fan(1)
		h.c:stop()
		assert.same({ { "failed", "the client is stopped", 1 } }, h.fans)
		h.clock.advance(60)
		assert.equal(1, #h.reqs)
	end)
end)

describe("dk.client after review", function()
	it("names the write each answer belongs to, and whether a newer one has been asked since", function()
		local h = harness({ settle = 0 })
		h.c:start()
		h.good()
		h.clock.advance(10)
		local _, a = h.c:write({ heat = 2000, cool = 2220 })
		local first = h.last()
		assert.equal("POST", first.method)
		local _, b = h.c:write({ heat = 2050, cool = 2270 }) -- queued behind the one in flight
		assert.equal(a + 1, b)
		h.clock.advance(0.05)
		first.done(200, '{"error":true,"reason":"heatSetpoint out of range"}')
		assert.same({ result = "refused", reason = "heatSetpoint out of range" }, h.writes[1])
		assert.same({ seq = a, latest = false }, h.wseq[1]) -- not the engine's newest send: it must not drop that one
		h.clock.advance(3.1)
		assert.equal("heatSetpoint=20.5&coolSetpoint=22.7", h.last().body)
		h.answer(200, "")
		assert.same({ seq = b, latest = true }, h.wseq[2])
	end)

	it("puts no setpoint outside 0 to 50 °C on the wire", function()
		for _, send in ipairs({
			{ heat = 1e30, cool = 2220 }, { heat = 99999, cool = 2220 }, { heat = -15, cool = 2220 },
			{ heat = 2000, cool = 5010 },
		}) do
			local body, why = client.format_control(send)
			assert.is_nil(body)
			assert.equal("a setpoint is outside 0 to 50 °C", why)
		end
		assert.equal("heatSetpoint=0.0&coolSetpoint=50.0", client.format_control({ heat = 0, cool = 5000 }))
	end)

	it("starts clean after a stop: three unanswered polls before offline again", function()
		local h = harness()
		h.c:start()
		for _ = 1, 3 do
			h.clock.advance(10.01)
			h.clock.advance(31)
		end
		assert.same({ false }, h.online)
		h.c:stop()
		h.c:start()
		assert.is_nil(h.c:online())
		h.clock.advance(10.01) -- one unanswered poll after the restart
		assert.same({ false }, h.online) -- no second verdict yet
		assert.is_nil(h.c:online())
	end)

	it("answers what was waiting when it stops", function()
		local h = harness({ settle = 600 })
		h.c:start()
		h.good()
		h.c:write({ heat = 2000, cool = 2220 })
		h.c:poll_now()
		local told
		h.c:identity(function(answer, why) told = { answer, why } end)
		h.c:stop()
		assert.same({ result = "failed", reason = "the client is stopped" }, h.writes[1])
		assert.same({ nil, "the client is stopped" }, told)
	end)

	it("takes no write while the thermostat is offline: a read comes first (section 7)", function()
		local h = harness({ settle = 0 })
		h.c:start()
		for _ = 1, 3 do
			h.clock.advance(10.01)
			h.clock.advance(31)
		end
		assert.same({ false }, h.online)
		local n = #h.reqs
		assert.same({ nil, "the thermostat is offline" }, { h.c:write({ heat = 2000, cool = 2220 }) })
		h.clock.advance(5)
		for i = n + 1, #h.reqs do
			assert.equal("GET", h.reqs[i].method)
		end
	end)

	it("frees the slot when the scheduler raises", function()
		local h = harness()
		local after, raise = h.clock.after, false
		h.c = client.new({
			transport = function(method, path, body, done)
				h.reqs[#h.reqs + 1] = { method = method, path = path, body = body, done = done }
			end,
			now = h.clock.now, decode = decode,
			after = function(delay, fn)
				if raise and delay == 10 then
					error("no timers left")
				end
				return after(delay, fn)
			end,
			on_bad_poll = function(reason, kind) h.bad[#h.bad + 1] = { reason = reason, kind = kind } end,
		})
		raise = true
		h.c:start()
		assert.is_false(h.c:busy())
		assert.equal("failed", h.bad[1].kind)
	end)
end)
