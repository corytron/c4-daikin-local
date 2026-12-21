-- Daikin One Local Thermostat (community): the sensor manager (docs/design.md section 5.2).
-- Copyright 2026 Cory Fair. Licensed under the Apache License, Version 2.0.
--
-- Eight room-sensor slots turned into one average for the comfort engine, with the
-- safeguards of design section 5.1 that section 5.2 makes exact. Pure Lua 5.1: no
-- Control4 call, no global, no I/O, no clock. Every event takes `now`, the engine's
-- clock in whole seconds (design section 4.1); temperatures are whole hundredths of
-- a degree Celsius. tests/fixtures/sensor_traces.jsonl, written from the simulation's
-- GPU model of section 5.2, is replayed through it event for event; what section 5.2
-- states and that model leaves out (non-finite values, preset sensor sets, the flag
-- events and their limits) is built from the text and covered by hand-written specs.
--
--   local sensors = require("dk.sensors")
--   local m = sensors.new(cfg, function(slot) return value_or_nil end)
--   m:report(now, slot, x)          a value from a binding, a variable watch or a late answer
--   m:occupancy(now, slot, occupied)
--   m:unavailable(now, slot)        a binding's "unavailable" (SG14): stale at once
--   m:rejoin_asks(now)              asks the sources whose rejoin time has come (rule 4)
--   m:next_rejoin()                 the earliest of those times, for the caller's timer, or nil
--   m:tick(now, tstat)              every poll, before average; tstat nil when there is none
--   m:average(now, preset, tstat)   -> tavg or nil, the slots used, the slots counted as occupied, whether the
--                                   thermostat was used. preset: { rule, set, weights = { t = w, [slot] = w } };
--                                   a weight there replaces the configured one (D33, #98)
--   m:gap(now, lost)                design E9
--   m:persisted(now)                -> eight tables (SG13), times as ages at the save
--   m:start(now, persisted, age)    after a load; persisted and age may be nil
--   m:drain()                       -> the events since the last drain
--
-- cfg (defaults are section 5.2's starting values): S 1800, lo 500, hi 4500, Dg 1000,
-- Do 400, xo false (leave outliers out), Ts 21600, Ds 100, xs false (leave stuck slots
-- out), rejoin 180, hold 600, nmin (nil: 2 with three or more slots configured, else 1),
-- tweight 0 (the thermostat's weight, D33), slots[1..8] = nil (no source) or { weight = 0..10, excluded = bool
-- (SG17: out whatever a preset says), sets = nil or { set1 = true, ... } }, sensor sets the driver does not offer
-- (D33 replaced them with weights per preset).
--
-- preset (design section 6.2) is nil or { set = "all" or "set1".."set4", rule = "none",
-- "triple" or "only" }: a slot counts when the set is missing, unknown or "all", or the
-- slot is in it; a missing or unknown rule is "none".
--
-- ask(slot) asks a slot's source for its value. A value it returns counts at once as
-- an answer; nil means no answer now (a later one comes in through report).
--
-- Events are tables { kind = ..., now = ... }. The slot kinds carry `slot` and are
-- limited to one per kind per slot per hour (SG8): "stale" (with `why`, "age" or
-- "unavailable"), "recovered", "implausible" (with `value`), "stuck" and "outlier".
-- "too_few" (SG10) carries `count`, `nmin` and `since`: it fires when the average falls
-- below the least number and again every day while it lasts (SG8).
--
-- The instance's state is plain fields, read-only to callers, each an array over the
-- slots: value, t_report, t_change, occ, t_occ, occ_since, occ_eff, lo, hi (persisted)
-- and stale, rejoin_at, rj_ask, asked, implausible, stuck, outlier (rebuilt after a
-- start). A time never set is sensors.NEG.

local sensors = {}

local N = 8
local NEG = -(2 ^ 40)
local HOUR, DAY = 3600, 86400
local TIMES = { "t_report", "t_change", "t_occ", "occ_since" }
local RULES = { none = true, triple = true, only = true }
local SETS = { all = true, set1 = true, set2 = true, set3 = true, set4 = true }
local DEFAULTS = {
	S = 1800, lo = 500, hi = 4500, Dg = 1000, Do = 400, xo = false, Ts = 21600, Ds = 100, xs = false,
	rejoin = 180, hold = 600, tweight = 0,
}

sensors.N, sensors.NEG = N, NEG

-- Python's a // b for whole numbers and b > 0, exact while the operands stay below 2^53.
local function idiv(a, b)
	local q = math.floor(a / b)
	local r = a - q * b
	if r < 0 then
		q = q - 1
	elseif r >= b then
		q = q + 1
	end
	return q
end

-- The rounded mean of section 4.1: (2 * total + n) // (2 * n).
local function rmean(total, n)
	return idiv(2 * total + n, 2 * n)
end

sensors.idiv, sensors.rmean = idiv, rmean

local function finite(x)
	return type(x) == "number" and x == x and x ~= math.huge and x ~= -math.huge
end

local function whole(x)
	return finite(x) and x == math.floor(x)
end

local function check_slot(slot)
	if not whole(slot) or slot < 1 or slot > N then
		error("dk.sensors: slot must be 1 to " .. N .. ", got " .. tostring(slot), 3)
	end
end

local function config_slot(j, s)
	if not whole(s.weight) or s.weight < 0 or s.weight > 10 then
		error("dk.sensors: slot " .. j .. " weight must be a whole number 0 to 10", 4)
	end
	local sets
	if s.sets ~= nil then
		sets = {}
		for name, on in pairs(s.sets) do
			if not SETS[name] or name == "all" then
				error("dk.sensors: slot " .. j .. " names an unknown sensor set " .. tostring(name), 4)
			end
			sets[name] = on == true
		end
	end
	return { weight = s.weight, sets = sets, excluded = s.excluded == true }
end

local function config(cfg)
	cfg = cfg or {}
	local c = {}
	for k, v in pairs(DEFAULTS) do
		if cfg[k] == nil then
			c[k] = v
		else
			c[k] = cfg[k]
		end
	end
	for _, k in ipairs({ "S", "lo", "hi", "Dg", "Do", "Ts", "Ds", "rejoin", "hold" }) do
		if not whole(c[k]) then
			error("dk.sensors: " .. k .. " must be a whole number", 3)
		end
	end
	c.xo, c.xs = c.xo == true, c.xs == true
	if not whole(c.tweight) or c.tweight < 0 or c.tweight > 10 then
		error("dk.sensors: tweight must be a whole number 0 to 10", 3)
	end
	c.slots, c.configured = {}, 0
	for j = 1, N do
		local s = cfg.slots and cfg.slots[j]
		if s ~= nil then
			c.slots[j] = config_slot(j, s)
			c.configured = c.configured + 1
		end
	end
	c.nmin_auto = cfg.nmin == nil
	if cfg.nmin == nil then
		c.nmin = c.configured >= 3 and 2 or 1 -- SG10; average judges it again per preset (D33)
	elseif whole(cfg.nmin) and cfg.nmin >= 0 then
		c.nmin = cfg.nmin
	else
		error("dk.sensors: nmin must be a whole number", 3)
	end
	return c
end

local Sensors = {}
Sensors.__index = Sensors

local function fill(v)
	local t = {}
	for j = 1, N do
		t[j] = v
	end
	return t
end

-- The state of a new run: nothing known, nothing persisted.
function Sensors:_reset()
	self.value, self.lo, self.hi = {}, {}, {}
	self.t_report, self.t_change, self.t_occ, self.occ_since = fill(NEG), fill(NEG), fill(NEG), fill(NEG)
	self.occ, self.occ_eff = fill(false), fill(false)
	self.stale, self.rejoin_at, self.rj_ask, self.asked = fill(false), {}, fill(false), fill(false)
	self.implausible, self.stuck, self.outlier = fill(false), fill(false), fill(false)
	self.gap_ask, self.glost = false, 0
	self.events, self.few_since, self.ev_few = {}, nil, NEG
	self.ev_slot = {
		stale = fill(NEG), recovered = fill(NEG), implausible = fill(NEG), stuck = fill(NEG), outlier = fill(NEG),
	}
end

function sensors.new(cfg, ask)
	if type(ask) ~= "function" then
		error("dk.sensors: new(cfg, ask) needs an ask function", 2)
	end
	local self = setmetatable({ cfg = config(cfg), source = ask }, Sensors)
	self:_reset()
	return self
end

-- A slot event, one per kind per slot per hour (SG8).
function Sensors:_slot_event(kind, now, j, ev)
	local last = self.ev_slot[kind]
	if now - last[j] >= HOUR then
		last[j] = now
		ev = ev or {}
		ev.kind, ev.now, ev.slot = kind, now, j
		self.events[#self.events + 1] = ev
	end
end

function Sensors:drain()
	local events = self.events
	self.events = {}
	return events
end

function Sensors:_ask(now, j)
	local ok, x = pcall(self.source, j)
	if ok and x ~= nil then
		self:_report(now, j, x, true) -- an answer counts as it comes, on the clock of the ask
	end
end

function Sensors:_report(now, j, x, answer)
	if not finite(x) then -- 1 (SG1)
		return
	end
	local c = self.cfg
	if not answer then
		now = now - self.glost -- after a gap or a start, it may have waited (E9, E15)
	end
	if x < c.lo or x > c.hi then -- 2 (SG2)
		self.implausible[j] = true
		self:_slot_event("implausible", now, j, { value = x })
		return
	end
	if x ~= self.value[j] then -- 3
		self.t_change[j] = now
		self.lo[j], self.hi[j] = nil, nil
	end
	self.value[j], self.t_report[j], self.asked[j] = x, now, false
	if self.stale[j] then -- 4 (SG8)
		if self.rejoin_at[j] == nil then
			self.rejoin_at[j], self.rj_ask[j] = now + c.rejoin, true
		elseif now >= self.rejoin_at[j] then
			self.stale[j], self.rejoin_at[j], self.rj_ask[j] = false, nil, false
			self:_slot_event("recovered", now, j)
		end
	end
end

function Sensors:report(now, slot, x)
	check_slot(slot)
	if self.cfg.slots[slot] == nil then -- a slot without configuration holds no state
		return
	end
	self:_report(now, slot, x, false)
end

function Sensors:occupancy(now, slot, o)
	check_slot(slot)
	if self.cfg.slots[slot] == nil then
		return
	end
	o = o and true or false
	now = now - self.glost
	self.t_occ[slot] = now
	if o ~= self.occ[slot] then
		self.occ[slot], self.occ_since[slot] = o, now
	end
end

function Sensors:unavailable(now, slot)
	check_slot(slot)
	if self.cfg.slots[slot] == nil then
		return
	end
	if not self.stale[slot] and self.value[slot] ~= nil then
		self:_slot_event("stale", now, slot, { why = "unavailable" })
	end
	self.stale[slot], self.rejoin_at[slot], self.rj_ask[slot] = true, nil, false
end

function Sensors:gap(_, lost)
	if not finite(lost) or lost < 0 then
		lost = 0
	end
	for _, k in ipairs(TIMES) do
		local t = self[k]
		for j = 1, N do
			if t[j] > NEG then
				t[j] = t[j] - lost
			end
		end
	end
	self.glost, self.gap_ask = lost, true
end

function Sensors:rejoin_asks(now)
	for j = 1, N do
		if self.rj_ask[j] and now >= self.rejoin_at[j] then
			self.rj_ask[j] = false
			self:_ask(now, j)
		end
	end
end

function Sensors:next_rejoin()
	local at
	for j = 1, N do
		if self.rj_ask[j] and (at == nil or self.rejoin_at[j] < at) then
			at = self.rejoin_at[j]
		end
	end
	return at
end

-- One slot's part of tick, after the asks of a gap or a start.
function Sensors:_tick_slot(now, j, tstat)
	local c = self.cfg
	if now - self.t_report[j] > c.S then
		if not self.stale[j] then
			self:_slot_event("stale", now, j, { why = "age" })
		end
		self.stale[j], self.rejoin_at[j], self.rj_ask[j] = true, nil, false
	elseif now - self.t_report[j] >= idiv(c.S, 2) and not self.asked[j] then -- SG6
		self.asked[j] = true
		self:_ask(now, j)
	end
	if now - self.occ_since[j] >= c.hold then -- SG16
		self.occ_eff[j] = self.occ[j]
	end
	if tstat ~= nil then
		self.lo[j] = self.lo[j] == nil and tstat or math.min(self.lo[j], tstat)
		self.hi[j] = self.hi[j] == nil and tstat or math.max(self.hi[j], tstat)
	end
	local was = self.stuck[j]
	self.stuck[j] = now - self.t_change[j] >= c.Ts and self.lo[j] ~= nil and self.hi[j] - self.lo[j] >= c.Ds
	if self.stuck[j] and not was then -- SG7
		self:_slot_event("stuck", now, j)
	end
end

function Sensors:tick(now, tstat)
	if not finite(tstat) then
		tstat = nil
	end
	if self.gap_ask then -- the sources are asked at the first tick after a gap or a start
		self.glost, self.gap_ask = 0, false
		for j = 1, N do
			if self.cfg.slots[j] then
				self:_ask(now, j)
			end
		end
	end
	for j = 1, N do
		if self.cfg.slots[j] and self.value[j] ~= nil then
			self:_tick_slot(now, j, tstat)
		end
	end
end

local function in_set(s, set)
	if set == nil or not SETS[set] or set == "all" then
		return true
	end
	return s.sets ~= nil and s.sets[set] == true
end

-- SG5: each slot against the median of the others still counted, all against the same set.
function Sensors:_outliers(now, cnt)
	local c, v = self.cfg, self.value
	local keep, was = {}, {}
	for j = 1, N do
		was[j], self.outlier[j] = self.outlier[j], false
	end
	for _, j in ipairs(cnt) do
		local a = {}
		for _, k in ipairs(cnt) do
			if k ~= j then
				a[#a + 1] = v[k]
			end
		end
		table.sort(a)
		local n = #a
		local out = n >= 2 and math.abs(v[j] - rmean(a[idiv(n - 1, 2) + 1] + a[idiv(n, 2) + 1], 2)) > c.Do
		if out then
			self.outlier[j] = true
			if not was[j] then
				self:_slot_event("outlier", now, j)
			end
		end
		if not (out and c.xo) then
			keep[#keep + 1] = j
		end
	end
	return keep
end

-- A preset's weight for a source (D33): a whole number 0 to 10, else nil (the configured weight counts).
local function preset_weight(weights, key)
	local w = type(weights) == "table" and weights[key] or nil
	if whole(w) and w >= 0 and w <= 10 then return w end
	return nil
end

-- The weight slot j counts with: 0 when excluded (SG17), else the preset's, else its own.
function Sensors:_weight(j, weights)
	local s = self.cfg.slots[j]
	if not s or s.excluded then return 0 end
	return preset_weight(weights, j) or s.weight
end

-- Steps 1 to 3 of average: the slots counted, in slot order.
function Sensors:_counted(now, set, tstat, weights)
	local c, v = self.cfg, self.value
	local cnt = {}
	for j = 1, N do -- 1, and SG4 when the thermostat's reading is present
		local s = c.slots[j]
		if s and self:_weight(j, weights) > 0 and v[j] ~= nil and not self.stale[j] and in_set(s, set)
			and (tstat == nil or math.abs(v[j] - tstat) <= c.Dg) and not (c.xs and self.stuck[j]) then
			cnt[#cnt + 1] = j
		end
	end
	return self:_outliers(now, cnt) -- 3 (SG5), against the slots left after SG4 and SG7
end

-- 4 (SG10): below the least number, an event on entry (one an hour at most) and every day
-- while it lasts (SG8). Call average once per poll.
function Sensors:_too_few(now, count, nmin, in_use)
	if in_use == 0 then
		return
	end
	if self.few_since == nil then
		self.few_since = now
		if now - self.ev_few < HOUR then
			return
		end
	elseif now - self.ev_few < DAY then
		return
	end
	self.ev_few = now
	self.events[#self.events + 1] = { kind = "too_few", now = now, count = count, nmin = nmin, since = self.few_since }
end

function Sensors:average(now, preset, tstat)
	local c, v = self.cfg, self.value
	if not finite(tstat) then
		tstat = nil
	end
	preset = type(preset) == "table" and preset or {}
	local rule = RULES[preset.rule] and preset.rule or "none"
	local cnt = self:_counted(now, preset.set, tstat, preset.weights)
	-- D33: the thermostat is one more source when its weight is above 0 and its reading is present.
	local tw_set = preset_weight(preset.weights, "t") or c.tweight
	local tw = tstat ~= nil and tw_set or 0
	local count = #cnt + (tw > 0 and 1 or 0)
	self.fresh = count
	-- SG10 on Auto, per preset (D33): the slots configured, less those the preset sets to 0, and the thermostat
	-- when weighed; so a preset of one room or of the thermostat alone is not "too few". With no preset weights and
	-- the thermostat out this is section 5.2's count, the one the GPU model replays.
	local in_use = tw_set > 0 and 1 or 0
	for j = 1, N do
		if c.slots[j] and preset_weight(preset.weights, j) ~= 0 then in_use = in_use + 1 end
	end
	local nmin = c.nmin
	if c.nmin_auto then nmin = in_use >= 3 and 2 or 1 end
	if count < nmin then
		self:_too_few(now, count, nmin, in_use)
		return nil, {}, {}, false
	end
	self.few_since = nil
	local occd = {}
	for _, j in ipairs(cnt) do -- 5 (SG16)
		if self.occ_eff[j] and now - self.t_occ[j] <= c.S then
			occd[#occd + 1] = j
		end
	end
	local use, w = cnt, {}
	for _, j in ipairs(cnt) do
		w[j] = self:_weight(j, preset.weights)
	end
	if rule == "triple" then
		for _, j in ipairs(occd) do
			w[j] = 3 * w[j]
		end
	elseif rule == "only" and #occd > 0 then
		use, tw = occd, 0 -- the thermostat is never occupied
	end
	local sw, sv = tw, tw * (tstat or 0)
	for _, j in ipairs(use) do
		sw, sv = sw + w[j], sv + w[j] * v[j]
	end
	if sw == 0 then -- 6 (SG11)
		return nil, {}, {}, false
	end
	return rmean(sv, sw), use, rule ~= "none" and occd or {}, tw > 0
end

-- Forgets one slot: its source changed, or it is being checked again (SG15).
function Sensors:clear(slot)
	check_slot(slot)
	self.value[slot], self.lo[slot], self.hi[slot], self.rejoin_at[slot] = nil, nil, nil, nil
	for _, k in ipairs(TIMES) do
		self[k][slot] = NEG
	end
	for _, k in ipairs({ "occ", "occ_eff", "stale", "rj_ask", "asked", "implausible", "stuck", "outlier" }) do
		self[k][slot] = false
	end
end

-- New configuration for a running manager: the slots it no longer has are forgotten.
function Sensors:set_config(cfg)
	self.cfg = config(cfg)
	for j = 1, N do
		if self.cfg.slots[j] == nil then
			self:clear(j)
		end
	end
end

local PERSIST = { "value", "t_report", "t_change", "occ", "t_occ", "occ_since", "occ_eff", "lo", "hi" }
local IS_TIME = { t_report = true, t_change = true, t_occ = true, occ_since = true }

-- SG13: one table per slot, the times kept as their ages at the save (nil: never).
function Sensors:persisted(now)
	local out = {}
	for j = 1, N do
		local p = {}
		for _, k in ipairs(PERSIST) do
			local x = self[k][j]
			if IS_TIME[k] then
				p[k] = x > NEG and now - x or nil
			else
				p[k] = x
			end
		end
		out[j] = p
	end
	return out
end

-- SG13, E15: per is persisted() as it was saved, or nil (a new install); age is the wall
-- clock's time since the save, nil or negative when unknown.
function Sensors:start(now, per, age)
	if not finite(age) or age < 0 then
		age = nil
	end
	self:_reset()
	local c = self.cfg
	if type(per) == "table" then
		for j = 1, N do
			local p = c.slots[j] ~= nil and type(per[j]) == "table" and per[j] or {}
			-- a value is kept only when a report could have set it (SG2); the range only as a pair
			self.value[j] = whole(p.value) and p.value >= c.lo and p.value <= c.hi and p.value or nil
			if finite(p.lo) and finite(p.hi) then
				self.lo[j], self.hi[j] = p.lo, p.hi
			end
			self.occ[j], self.occ_eff[j] = p.occ == true, p.occ_eff == true
			for _, k in ipairs(TIMES) do
				local a = p[k]
				if not finite(a) or a < 0 then -- never, or a damaged age: as old as can be
					self[k][j] = NEG
				elseif age == nil then
					self[k][j] = now
				else
					self[k][j] = now - age - a
				end
			end
			if age == nil then
				self.stale[j] = self.value[j] ~= nil
			end
		end
		self.glost = age == nil and c.S + 1 or age -- queued while down, as of now - age
	end
	self.gap_ask = true -- every source is asked once at the first tick
end

return sensors
