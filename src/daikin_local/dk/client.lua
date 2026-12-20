-- Daikin One Local Thermostat (community): the Daikin Local API client (docs/design.md sections 3, 4.4, 7).
-- Copyright 2026 Cory Fair. Licensed under the Apache License, Version 2.0.
--
-- Pure Lua 5.1: no Control4 call, no global. The HTTP transport, the clock, the timer and the
-- JSON decoder are handed in, so the specs run it on a virtual clock. It knows three paths only:
-- `GET /` (identity, section 3.1 DF2 and DF11), `GET /query/info` (the poll) and `POST /control`
-- (the engine's sends). It never writes `/settings` (section 7, D21).
--
-- The parts any caller can use alone:
--   client.parse_info(body, decode, tol)  -> poll | nil, reason, kind      (section 4.4 "The client", E3)
--   client.format_control(send)           -> form body | nil, reason        (section 4.4 send step 6, 4.1)
--   client.classify_write(status, body, decode) -> "ok" | "refused", reason | "failed", reason   (E4)
--   client.parse_identity(body, decode)   -> { model, api_ver, firmware, brand, type } | nil, reason
--   client.cc(x)                          -> hundredths of a degree C, floor(x * 100 + 0.5) (4.1)
--
-- A poll is { mode, heat, cool, tstat, limits = { heat_min, heat_max, cool_min, cool_max }, delta,
-- units } in the engine's terms (cC integers; tstat nil when absent), which is engine:poll's argument
-- list, plus what the proxy shows: name, humidity, state, fan, fan_state, available_modes (each nil
-- when the thermostat leaves it out or sends something else), and tstat_raw (the reading in cC when
-- it was out of range and handed on as absent). The engine is handed complete polls only (#51).
--
-- Bad-poll kinds: "unreadable" (not a JSON object), "refused" (error: true, the reason kept),
-- "api" (a required key missing or not a number: "API changed", DF11), "implausible" (E3), and
-- "failed" (no answer, a timeout, an HTTP status other than 2xx; from the queue only).
--
-- The queue (section 7 "Pacing"):
--   local c = client.new({
--       transport = function(method, path, body, done) ... end,  -- done(status, body) or
--                                                                 -- done(nil, nil, err, detail)
--       now = function() return seconds end,                     -- any monotonic count of seconds
--       after = function(seconds, fn) return handle end,         -- handle: a function or :Cancel()
--       decode = function(text) return value end,                -- may raise or answer nil
--       on_poll = fn(poll), on_bad_poll = fn(reason, kind), on_write = fn(result, reason, seq, latest),
--       on_online = fn(online), log = fn(level, text),           -- each optional
--       may_write = fn() -> bool,                                -- optional: asked as a write leaves the queue
--   })
--   c:start()            polls now, then every `interval` s after the last poll ended
--   c:poll_now()         folds into a poll already waiting; one in flight gets one more after it
--   c:set_fan(fan)       -> "queued" | "replaced" | nil, reason; a person's fan change (0 auto, 1 on,
--                        2 circulate), sent as the fan key alone and answered through
--                        on_fan(result, reason, fan). It waits and is spaced as a write is, never goes
--                        ahead of a write that waits, and the engine's on_write hears nothing of it
--   c:write(send)        -> "queued" | "replaced" | nil, reason; a write that has not gone out is
--                        replaced whole by the newer one, and only the write that goes out answers
--   c:identity(fn)       fn(info) or fn(nil, reason); asks made together share one `GET /`
--   c:stop()             forgets everything waiting; a late answer is dropped unread
--   c:online()           true, false, or nil before the first verdict
--
-- c:write(send) returns "queued" or "replaced" and the write's number; on_write gets that number and
-- whether it is still the newest write asked for. When `may_write` answers false (or raises) as a write
-- leaves the queue, no request is made: the write is dropped and answered "failed", "not allowed" (writes
-- stop at once when identity is in doubt, DF9, or another thermostat is picked, E7). The engine's
-- write_failed and write_refused act on its newest send, so the driver passes them on only when `latest`
-- is true; the fate of an older write is judged by the next poll.
--
-- Pacing: one request in flight; `gap` s (1) from the end of one request to the start of the next,
-- `write_gap` s (3) from the end of one write to the start of the next; a write waits `settle` s (2)
-- from when it was first queued, so target changes within that time become one write; a poll
-- `poll_after_write` s (3) after every write (D11); `timeout` s (10) for an answer that never comes.
-- A failed or "Too many requests" answer doubles a back-off added to the gap, up to `max_backoff` s
-- (30); the first good answer clears it. Nothing is retried: a failed write is reported and the
-- engine decides (section 4.4 write_failed). Three polls in a row that nothing, or not the
-- thermostat's JSON, answered report offline, and a write still queued then is dropped as failed;
-- any answer from the thermostat, usable or not, reports online again (section 7, DF4).

local client = {}

local floor, max, min = math.floor, math.max, math.min
local EPS = 1e-6 -- a timer that fires a hair early is not early

client.PATHS = { identity = "/", info = "/query/info", control = "/control" }
client.DEFAULTS = {
	gap = 1, write_gap = 3, settle = 2, poll_after_write = 3, interval = 30, timeout = 10,
	max_backoff = 30, fail_limit = 3, tol = 5,
}

-- Parsing (section 4.4 "The client", E3; 4.1 Numbers) -----------------------------------------

local function finite(x)
	return type(x) == "number" and x == x and x ~= math.huge and x ~= -math.huge
end

local function whole(x)
	return finite(x) and x == floor(x)
end

-- Hundredths of a degree C for an API float (section 4.1).
function client.cc(x)
	return floor(x * 100 + 0.5)
end
local cc = client.cc

-- The JSON object a body holds, or nil and why. The decoder may raise or answer nil (C4:JsonDecode
-- does either, by the SDK's two texts).
local function object_of(body, decode)
	if type(body) ~= "string" or body:find("^%s*$") then
		return nil, "empty answer"
	end
	local ok, value = pcall(decode, body)
	if not ok or type(value) ~= "table" then
		return nil, "not a JSON object"
	end
	return value
end

local REQUIRED = {
	"mode", "heatSetpoint", "coolSetpoint", "spaceTemp", "heatSetpointMin", "heatSetpointMax",
	"coolSetpointMin", "coolSetpointMax", "setpointDelta", "tempUnits",
}
local LIMIT_KEYS = { "heatSetpointMin", "heatSetpointMax", "coolSetpointMin", "coolSetpointMax" }
local PLACEHOLDER = 255 -- spaceTemp after a restart, as an open-source integration sees it (E3)
local TOP = 5000        -- 50 °C: the plausible range of a reading, a limit and the delta (E3)

-- The reason a thermostat's error answer carries, printable and short.
local function reason_of(obj)
	local r = obj.reason
	if type(r) ~= "string" or r == "" then
		return "no reason given"
	end
	r = r:gsub("[%c]", " ")
	if #r > 200 then
		r = r:sub(1, 200) .. "..."
	end
	return r
end
client.reason_of = reason_of

local function small_int(x, lo, hi)
	if whole(x) and x >= lo and x <= hi then
		return x
	end
	return nil
end

-- The display extras: each one nil unless the thermostat sent it in the documented shape.
local function extras(obj, poll)
	if type(obj.name) == "string" then
		poll.name = obj.name
	end
	poll.humidity = small_int(obj.spaceHum, 0, 100)
	poll.state = small_int(obj.state, 0, 99)
	poll.fan = small_int(obj.fan, 0, 99)
	poll.fan_state = small_int(obj.fanState, 0, 99)
	if type(obj.availableModes) == "table" then
		local list = {}
		for _, m in ipairs(obj.availableModes) do
			if whole(m) then
				list[#list + 1] = m
			end
		end
		poll.available_modes = list
	end
end

-- What makes a complete poll implausible (section 4.4 "The client", E3), or nil.
local function implausible(mode, units, raw_space, limits, heat, cool, delta, tol)
	if mode ~= floor(mode) or mode < 0 or mode > 4 then
		return string.format("mode %s is not 0 to 4", tostring(mode))
	end
	if units ~= 0 and units ~= 1 then
		return string.format("tempUnits %s is neither 0 nor 1", tostring(units))
	end
	if raw_space == PLACEHOLDER then
		return "spaceTemp is 255, the placeholder of a restart"
	end
	for i = 1, 4 do
		if limits[i] < 0 or limits[i] > TOP then
			return string.format("%s %d cC is outside 0 to %d", LIMIT_KEYS[i], limits[i], TOP)
		end
	end
	if limits[1] > limits[2] or limits[3] > limits[4] then
		return "the setpoint limits are out of order"
	end
	if heat < limits[1] - tol or heat > limits[2] + tol then
		return string.format("heatSetpoint %d cC is outside its limits %d to %d", heat, limits[1], limits[2])
	end
	if cool < limits[3] - tol or cool > limits[4] + tol then
		return string.format("coolSetpoint %d cC is outside its limits %d to %d", cool, limits[3], limits[4])
	end
	if delta < 0 or delta > TOP then
		return string.format("setpointDelta %d cC is outside 0 to %d", delta, TOP)
	end
	return nil
end

-- The text of a /query/info answer into a complete poll, or nil, the reason and its kind.
function client.parse_info(body, decode, tol)
	tol = tol or client.DEFAULTS.tol
	local obj, why = object_of(body, decode)
	if not obj then
		return nil, why, "unreadable"
	end
	if obj.error == true then
		return nil, reason_of(obj), "refused"
	end
	for _, key in ipairs(REQUIRED) do
		local v = obj[key]
		if v == nil then
			return nil, "missing key " .. key, "api"
		end
		if not finite(v) then
			return nil, "key " .. key .. " is not a number", "api"
		end
	end
	local limits = {}
	for i, key in ipairs(LIMIT_KEYS) do
		limits[i] = cc(obj[key])
	end
	local heat, cool, delta = cc(obj.heatSetpoint), cc(obj.coolSetpoint), cc(obj.setpointDelta)
	local bad = implausible(obj.mode, obj.tempUnits, obj.spaceTemp, limits, heat, cool, delta, tol)
	if bad then
		return nil, bad, "implausible"
	end
	local poll = {
		mode = obj.mode, heat = heat, cool = cool, limits = limits, delta = delta, units = obj.tempUnits,
	}
	local tstat = cc(obj.spaceTemp)
	if tstat >= 0 and tstat <= TOP then
		poll.tstat = tstat
	else
		poll.tstat_raw = tstat -- handed on as absent: Control4 keeps the last value (E3)
	end
	extras(obj, poll)
	return poll
end

-- The answer of GET / (identity; section 3.1 DF2, DF11): the documented keys that are strings or
-- numbers, or nil and why. Judging them is the discovery module's.
function client.parse_identity(body, decode)
	local obj, why = object_of(body, decode)
	if not obj then
		return nil, why
	end
	if obj.error == true then
		return nil, reason_of(obj)
	end
	local info = {}
	for _, key in ipairs({ "model", "api_ver", "firmware", "brand", "type" }) do
		local v = obj[key]
		if type(v) == "string" or finite(v) then
			info[key] = v
		end
	end
	return info
end

-- Writing (section 4.4 send step 6, 4.1 "On the wire") -----------------------------------------

-- A cC value on the wire: tenths of a degree C with exactly one decimal (2220 is "22.2", 2000 is
-- "20.0"). The engine sends grid points, which are whole tenths; anything finer rounds half up.
local function wire(c)
	local t = floor((c + 5) / 10)
	local sign = t < 0 and "-" or ""
	t = t < 0 and -t or t
	return string.format("%s%d.%d", sign, floor(t / 10), t % 10)
end
client.wire = wire

-- The form body of POST /control for an engine send { heat, cool, mode }: mode left out when nil,
-- the mode alone for a switch to off.
function client.format_control(send)
	if type(send) ~= "table" then
		return nil, "no send"
	end
	local mode = send.mode
	if mode ~= nil and not small_int(mode, 0, 4) then
		return nil, "mode " .. tostring(mode) .. " is not 0 to 4"
	end
	if mode == 0 then
		return "mode=0"
	end
	if not whole(send.heat) or not whole(send.cool) then
		return nil, "a setpoint is not a whole number of cC"
	end
	if send.heat < 0 or send.heat > 5000 or send.cool < 0 or send.cool > 5000 then
		return nil, "a setpoint is outside 0 to 50 °C"
	end
	local body = "heatSetpoint=" .. wire(send.heat) .. "&coolSetpoint=" .. wire(send.cool)
	if mode ~= nil then
		body = "mode=" .. mode .. "&" .. body
	end
	return body
end

-- The form body of POST /control for a fan change alone (section 6.1): the keys left out keep their values
-- (section 2.1), so no setpoint and no mode travels with it. Daikin's fan values: 0 auto, 1 on, 2 circulate.
function client.format_fan(fan)
	if not small_int(fan, 0, 2) then
		return nil, "fan " .. tostring(fan) .. " is not 0 to 2"
	end
	return "fan=" .. fan
end

-- The answer of POST /control (section 2.1, E4): "ok" for an empty 2xx or error: false,
-- "refused" with the reason for error: true, "failed" with why for anything else, "Too many requests" included.
local function too_many(reason)
	return type(reason) == "string" and reason:lower():find("too many requests", 1, true) ~= nil
end

function client.classify_write(status, body, decode)
	if type(status) ~= "number" then
		return "failed", "no answer"
	end
	if status < 200 or status > 299 then
		return "failed", "HTTP " .. status
	end
	if body == nil or (type(body) == "string" and body:find("^%s*$")) then
		return "ok"
	end
	local obj, why = object_of(body, decode)
	if not obj then
		return "failed", "the answer is " .. why
	end
	if obj.error == true then
		local reason = reason_of(obj)
		if too_many(reason) then -- a pacing collision, not a refusal of the values: the next poll decides
			return "failed", reason
		end
		return "refused", reason
	end
	if obj.error == false then
		return "ok"
	end
	return "failed", "the answer carries no error flag"
end

-- The queue (section 7 "Pacing", "Thermostat unreachable") -------------------------------------

local Client = {}
Client.__index = Client

function client.new(opts)
	assert(type(opts) == "table", "dk.client.new needs its options")
	for _, name in ipairs({ "transport", "now", "after", "decode" }) do
		assert(type(opts[name]) == "function", "dk.client.new needs " .. name)
	end
	local self = setmetatable({
		_transport = opts.transport, _now = opts.now, _after = opts.after, _decode = opts.decode,
		_on = {
			poll = opts.on_poll, bad_poll = opts.on_bad_poll, write = opts.on_write, online = opts.on_online,
			fan = opts.on_fan,
		},
		_log = opts.log, _may_write = opts.may_write,
		_stopped = true, _seq = 0, _wseq = 0, _ident = {}, _req_fails = 0, _backoff = 0, _poll_fails = 0,
	}, Client)
	for key, value in pairs(client.DEFAULTS) do
		local v = opts[key]
		if v == nil then
			v = value
		end
		assert(finite(v) and v >= 0, "dk.client option " .. key .. " must be a number >= 0")
		self[key] = v
	end
	return self
end

local function say(self, level, fmt, ...)
	if self._log then
		local text = select("#", ...) > 0 and string.format(fmt, ...) or fmt
		pcall(self._log, level, text)
	end
end

-- A caller's callback must not leave the queue half-way: it runs last and under pcall.
local function emit(self, name, ...)
	local fn = self._on[name]
	if fn then
		local ok, err = pcall(fn, ...)
		if not ok then
			say(self, "error", "dk.client: on_%s raised: %s", name, tostring(err))
		end
	end
end

local function cancel(handle)
	if type(handle) == "function" then
		pcall(handle)
	elseif type(handle) == "table" and type(handle.Cancel) == "function" then
		pcall(handle.Cancel, handle)
	end
end

local pump

local function arm(self, delay)
	cancel(self._timer)
	self._seq = self._seq + 1
	local seq = self._seq
	self._timer_seq = seq
	self._timer = self._after(max(delay, 0), function()
		if self._timer_seq == seq then
			self._timer, self._timer_seq = nil, nil
			pump(self)
		end
	end)
end

local function set_online(self, online)
	if self._online ~= online then
		self._online = online
		say(self, "info", "dk.client: thermostat %s", online and "online" or "offline")
		emit(self, "online", online)
		if not online and self._write then -- section 7: unreachable stops writing; the queued write is not sent
			local seq = self._write.seq
			self._write = nil
			emit(self, "write", "failed", "the thermostat is offline", seq, seq == self._wseq)
		end
		if not online and self._fan then
			local fan = self._fan.fan
			self._fan = nil
			emit(self, "fan", "failed", "the thermostat is offline", fan)
		end
	end
end

-- The back-off of a slow thermostat (section 7): failures double it, a good answer clears it.
local function judge_pace(self, slow)
	if slow then
		self._req_fails = self._req_fails + 1
		self._backoff = min(self.gap * 2 ^ self._req_fails, self.max_backoff)
	else
		self._req_fails, self._backoff = 0, 0
	end
end

local function poll_done(self, now, status, body, err, detail)
	self._due_poll = min(self._due_poll or math.huge, now + self.interval)
	local poll, reason, kind
	if err then
		reason, kind = detail or err, "failed"
	elseif type(status) ~= "number" or status < 200 or status > 299 then
		reason, kind = "HTTP " .. tostring(status), "failed"
	else
		poll, reason, kind = client.parse_info(body, self._decode, self.tol)
	end
	judge_pace(self, kind == "failed" or (kind == "refused" and too_many(reason)))
	if poll then
		self._poll_fails = 0
		set_online(self, true)
		emit(self, "poll", poll)
		return
	end
	say(self, "warn", "dk.client: bad poll (%s): %s", kind, reason)
	if kind == "failed" or kind == "unreadable" then
		self._poll_fails = self._poll_fails + 1 -- nothing, or not the thermostat's JSON, answered
	else
		self._poll_fails = 0 -- the thermostat answered: it is reachable, though this poll is not used
		set_online(self, true)
	end
	emit(self, "bad_poll", reason, kind)
	if self._poll_fails >= self.fail_limit then
		set_online(self, false)
	end
end

local function write_done(self, now, status, body, err, detail, seq)
	self._last_write_end = now
	self._due_poll = min(self._due_poll or math.huge, now + self.poll_after_write)
	local result, reason
	if err then
		result, reason = "failed", detail or err
	else
		result, reason = client.classify_write(status, body, self._decode)
	end
	judge_pace(self, result == "failed" or too_many(reason))
	if result ~= "ok" then
		say(self, "warn", "dk.client: write %s: %s", result, reason)
	end
	emit(self, "write", result, reason, seq, seq == self._wseq)
end

-- A fan change's answer: paced and followed by a poll as a write is; the engine hears nothing of it.
local function fan_done(self, now, status, body, err, detail, fan)
	self._last_write_end = now
	self._due_poll = min(self._due_poll or math.huge, now + self.poll_after_write)
	local result, reason
	if err then
		result, reason = "failed", detail or err
	else
		result, reason = client.classify_write(status, body, self._decode)
	end
	judge_pace(self, result == "failed" or too_many(reason))
	if result ~= "ok" then
		say(self, "warn", "dk.client: fan write %s: %s", result, reason)
	end
	emit(self, "fan", result, reason, fan)
end

local function identity_done(self, waiting, status, body, err, detail)
	local info, reason, slow
	if err then
		reason, slow = detail or err, true
	elseif type(status) ~= "number" or status < 200 or status > 299 then
		reason, slow = "HTTP " .. tostring(status), true
	else
		info, reason = client.parse_identity(body, self._decode)
		slow = info == nil and too_many(reason)
	end
	judge_pace(self, slow)
	for _, fn in ipairs(waiting) do
		local ok, e = pcall(fn, info, reason)
		if not ok then
			say(self, "error", "dk.client: an identity callback raised: %s", tostring(e))
		end
	end
end

-- The answer of the request in flight; a late one, or one after stop(), is dropped unread.
local function finish(self, entry, status, body, err, detail)
	if self._inflight ~= entry then
		return
	end
	self._inflight = nil
	cancel(entry.guard)
	local now = self._now()
	self._last_end = now
	if entry.kind == "poll" then
		poll_done(self, now, status, body, err, detail)
	elseif entry.kind == "write" then
		write_done(self, now, status, body, err, detail, entry.seq)
	elseif entry.kind == "fan" then
		fan_done(self, now, status, body, err, detail, entry.fan)
	else
		identity_done(self, entry.waiting, status, body, err, detail)
	end
	if not self._stopped then
		pump(self)
	end
end

local function start_request(self, entry, method, path, body)
	self._inflight = entry
	local armed, guard = pcall(self._after, self.timeout, function()
		finish(self, entry, nil, nil, "timeout", string.format("no answer in %g s", self.timeout))
	end)
	if not armed then
		return finish(self, entry, nil, nil, "transport", "the timer raised: " .. tostring(guard))
	end
	entry.guard = guard
	local ok, err = pcall(self._transport, method, path, body, function(status, rbody, e, detail)
		finish(self, entry, status, rbody, e, detail)
	end)
	if not ok then
		finish(self, entry, nil, nil, "transport", "the transport raised: " .. tostring(err))
	end
end

-- Starts what is due, else arms the timer for the earliest time something will be.
pump = function(self)
	if self._stopped or self._inflight then
		return
	end
	local now = self._now()
	local free = self._last_end and (self._last_end + self.gap + self._backoff) or now
	local w_at, f_at, i_at, p_at
	if self._fan then -- a fan change waits and is spaced as a write is; the engine's write goes first
		f_at = max(free, self._fan.queued_at + self.settle)
		if self._last_write_end then
			f_at = max(f_at, self._last_write_end + self.write_gap)
		end
	end
	if self._write then
		w_at = max(free, self._write.queued_at + self.settle)
		if self._last_write_end then
			w_at = max(w_at, self._last_write_end + self.write_gap)
		end
	end
	if #self._ident > 0 then
		i_at = free
	end
	if self._due_poll then
		p_at = max(free, self._due_poll)
	end
	if w_at and f_at then
		f_at = max(f_at, w_at + EPS) -- never ahead of an engine write that waits: E12's return write has 5 s
	end
	if w_at and w_at <= now + EPS then
		local w = self._write
		self._write = nil
		if self._may_write then
			local ok, allowed = pcall(self._may_write)
			if not (ok and allowed) then -- DF9, E7: writes stopped while this one waited
				say(self, "warn", "dk.client: write dropped: not allowed")
				emit(self, "write", "failed", "not allowed", w.seq, w.seq == self._wseq)
				return pump(self)
			end
		end
		return start_request(self, { kind = "write", seq = w.seq }, "POST", client.PATHS.control, w.body)
	end
	if f_at and f_at <= now + EPS then
		local f = self._fan
		self._fan = nil
		if self._may_write then
			local ok, allowed = pcall(self._may_write)
			if not (ok and allowed) then -- DF9: the same gate as a write
				say(self, "warn", "dk.client: fan write dropped: not allowed")
				emit(self, "fan", "failed", "not allowed", f.fan)
				return pump(self)
			end
		end
		return start_request(self, { kind = "fan", fan = f.fan }, "POST", client.PATHS.control, f.body)
	end
	if i_at and i_at <= now + EPS then
		local waiting = self._ident
		self._ident = {}
		return start_request(self, { kind = "identity", waiting = waiting }, "GET", client.PATHS.identity, nil)
	end
	if p_at and p_at <= now + EPS then
		self._due_poll = nil
		return start_request(self, { kind = "poll" }, "GET", client.PATHS.info, nil)
	end
	local soonest = min(w_at or math.huge, f_at or math.huge, i_at or math.huge, p_at or math.huge)
	if soonest < math.huge then
		arm(self, soonest - now)
	end
end

function Client:start()
	if not self._stopped then
		return
	end
	self._stopped = false
	self._poll_fails, self._req_fails, self._backoff, self._online = 0, 0, 0, nil
	self._last_end, self._last_write_end = nil, nil
	self._due_poll = self._now()
	pump(self)
end

function Client:stop()
	self._stopped = true
	cancel(self._timer)
	self._timer, self._timer_seq = nil, nil
	local flying = self._inflight
	if flying then
		cancel(flying.guard)
		self._inflight = nil
	end
	local write, waiting, fan = self._write, self._ident, self._fan
	self._write, self._due_poll, self._ident, self._fan = nil, nil, {}, nil
	if write then
		emit(self, "write", "failed", "the client is stopped", write.seq, write.seq == self._wseq)
	end
	if flying and flying.kind == "fan" then -- its answer will be dropped unread: whoever asked is told
		emit(self, "fan", "failed", "the client is stopped", flying.fan)
	end
	if fan then
		emit(self, "fan", "failed", "the client is stopped", fan.fan)
	end
	for _, fn in ipairs(waiting) do
		pcall(fn, nil, "the client is stopped")
	end
end

function Client:poll_now()
	if self._stopped then
		return
	end
	local now = self._now()
	self._due_poll = min(self._due_poll or now, now)
	pump(self)
end

function Client:write(send)
	if self._stopped then
		return nil, "the client is stopped"
	end
	local body, why = client.format_control(send)
	if not body then
		return nil, why
	end
	if self._online == false then -- section 7: no writes while unreachable; on reconnect a read comes first
		return nil, "the thermostat is offline"
	end
	self._wseq = self._wseq + 1
	local answer = "queued"
	if self._write then
		self._write.body, self._write.seq = body, self._wseq
		answer = "replaced"
	else
		self._write = { body = body, queued_at = self._now(), seq = self._wseq }
	end
	pump(self)
	return answer, self._wseq
end

-- A fan change asked by a person (section 6.1): "queued" or "replaced", else nil and why. One waits at a time,
-- the newest; on_fan(result, reason, fan) answers the one that went out or was dropped.
function Client:set_fan(fan)
	if self._stopped then
		return nil, "the client is stopped"
	end
	local body, why = client.format_fan(fan)
	if not body then
		return nil, why
	end
	if self._online ~= true then -- section 7: nothing is sent to a thermostat that has not answered
		return nil, "the thermostat is offline"
	end
	local answer = "queued"
	if self._fan then
		self._fan.body, self._fan.fan = body, fan
		answer = "replaced"
	else
		self._fan = { body = body, fan = fan, queued_at = self._now() }
	end
	pump(self)
	return answer
end

function Client:identity(fn)
	assert(type(fn) == "function", "dk.client identity needs a callback")
	if self._stopped then
		pcall(fn, nil, "the client is stopped")
		return
	end
	self._ident[#self._ident + 1] = fn
	pump(self)
end

function Client:online()
	return self._online
end

-- Whether a request is in flight, and the back-off now added to the gap (for the specs and a status row).
function Client:busy()
	return self._inflight ~= nil
end

function Client:backoff()
	return self._backoff
end

return client
