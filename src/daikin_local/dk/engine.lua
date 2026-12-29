-- Copyright 2026 Cory Fair. Licensed under the Apache License, Version 2.0.
-- dk.engine: the comfort engine of docs/design.md §4.1 to §4.4 (revision 2), pure Lua 5.1.
--
-- No Control4 calls, no globals, no I/O and no clock: every event takes `now`, the engine's own count of
-- seconds [E9]. Temperatures, offsets and gaps are integers in hundredths of a degree Celsius (cC), times
-- integer seconds; modes are the API's (0 off, 1 heat, 2 cool, 3 auto, 4 emergency heat).
--
--   local engine = require("dk.engine")
--   local e = engine.new(config)                      -- §4.2; missing keys take the starting values
--   local send, reports = e:poll(now, mode, heat, cool, tstat, limits, delta, units, tavg)
--   e:set_config(config)                              -- §4.2 values for a running engine; its state is kept
--
-- Every event returns `send` (nil, or {heat = cC, cool = cC, mode = m or nil}: one /control write; with
-- mode 0 the client sends the mode alone, §4.4 send step 6) and `reports`, a list of report names in the
-- order of engine.REPORTS, each at most once. After an event, e:shown() is what Control4 shows (the
-- targets, which send step 2 may have pushed apart), e:persisted() the table of §4.3 to save when it
-- changed, and e:state() a twelve-field summary for the replay of the simulation's traces.
--
-- Where §4.4 leaves a detail open, the engine does what the simulation's GPU model does
-- (gpu-toolkit comfortsim.py, class Engine); each such point is marked "model:".

local engine = {}

local OFF, HEAT, COOL, AUTO, EMHEAT = 0, 1, 2, 3, 4
local NEG = -1099511627776 -- "never": -(2^40), as the model
local OLD_AGE = 21600 -- state is old after 6 h [E6]; a suspension ends after 6 h without a manual change [E8]
local CHAIN_MAX = 4 -- [E14]
local WRITES_KEPT = 4 -- the driver's last four writes, for the undo count [E8]
local floor, abs, max, min = math.floor, math.abs, math.max, math.min

engine.MODES = { off = OFF, heat = HEAT, cool = COOL, auto = AUTO, emergency_heat = EMHEAT }

engine.REPORTS = {
	"manual_change", "write_lost", "offset_at_clamp", "no_fresh_sensors", "targets_taken", "changed_offline",
	"origin_unknown", "for_auto", "while_off", "not_accepting", "mode_change_failed", "write_refused",
	"targets_do_not_fit", "old_state", "another_writer", "state_rebuilt",
}

engine.DEFAULTS = {
	C = 200, W = 300, B = 30, P = 180, L = 100, U = 55, G = 60, tol = 5, Fn = 4, R = 50,
	averaging = true, eheat_offset = true, grid = "follow", origin = "both", steps = "fine", recover = "free",
}

local ORIGINS = { off = 0, step = 1, both = 2 }
local MOVED = { heat = true, cool = true, both = true }

-- §4.1 numbers ------------------------------------------------------------------------------------------

local function fdiv(a, b)
	return floor(a / b)
end

local function rmean(sum, n)
	return fdiv(2 * sum + n, 2 * n)
end

local function clamp(x, lo, hi)
	return min(max(x, lo), hi)
end

-- A whole °F in the tenths of a degree C the thermostat holds (78 °F is 2560), and its inverse.
local function cf(F)
	return fdiv((F - 32) * 100 + 9, 18) * 10
end

local function fof(x)
	return fdiv(x * 9 + 16250, 500)
end

engine.cf, engine.fof, engine.rmean = cf, fof, rmean

local function backoff(fails)
	if fails == 3 then
		return 300
	elseif fails == 4 then
		return 900
	end
	return 3600
end

-- Engine ------------------------------------------------------------------------------------------------

local Engine = {}
Engine.__index = Engine

local function copy_entry(e)
	return { heat = e.heat, cool = e.cool, mode = e.mode, ["until"] = e["until"], lost = e.lost }
end

-- Every field, persisted and not, at its value before any start (§4.3); `now` for the clocks that a start
-- sets (model: Engine.reset).
local function reset(s, now)
	-- persisted
	s.uh, s.uc, s.ov, s.lm, s.ap = 0, 0, false, "both", 0
	s.hh, s.hc, s.hs, s.hd = 0, 0, false, false
	s.c4u, s.locc, s.susp, s.un = false, nil, false, nil
	s.chain = {}
	-- not persisted
	s.sy, s.fs, s.db, s.mode, s.rq = false, false, false, nil, nil
	s.off = false -- the last poll showed off; `mode` also takes a mode Control4 asked for (D40)
	s.limset, s.lim, s.dl = false, { 0, 0, 0, 0 }, 0
	s.tg, s.lw, s.dirty = 0, NEG, false
	s.fails, s.retry, s.undos, s.lu = 0, 0, 0, NEG
	s.atc, s.fresh = false, true
	s.gaps = {} -- samples {t, v} inside W, oldest first
	s.mt = {} -- times of the last manual changes
	s.wr = {} -- the driver's last writes {t, held heat, held cool}
	s.lman = now
end

-- The configuration of §4.2 into the engine's fields; nothing of its state is touched.
local function configure(s, config)
	local cfg = {}
	for k, v in pairs(engine.DEFAULTS) do
		cfg[k] = v
	end
	for k, v in pairs(config or {}) do
		cfg[k] = v
	end
	local origin = type(cfg.origin) == "number" and cfg.origin or ORIGINS[cfg.origin]
	assert(origin, "origin is off, step or both")
	assert(cfg.steps == "fine" or cfg.steps == "whole", "steps is fine or whole")
	s.C, s.W, s.B, s.P, s.L, s.U = cfg.C, cfg.W, cfg.B, cfg.P, cfg.L, cfg.U
	s.G, s.tol, s.Fn, s.R = cfg.G, cfg.tol, cfg.Fn, cfg.R
	s.avg, s.eheat = cfg.averaging and true or false, cfg.eheat_offset and true or false
	s.origin = origin
	s.fixed_grid = cfg.grid ~= "follow" and cfg.grid or nil
	assert(cfg.recover == "free" or cfg.recover == "paced", "recover is free or paced")
	s.free = cfg.recover == "free" -- D38: up to the targets at once, and off follows the readings
	s.fine = cfg.steps == "fine" -- on a Fahrenheit display what is sent lies on the tenths of a degree C (D30)
	-- model: the six-entry ring of the manual changes holds Fn + 1 times, enough to see "more than Fn"
	s.mt_keep = max(5, cfg.Fn + 1)
end

function engine.new(config)
	local s = setmetatable({}, Engine)
	configure(s, config)
	reset(s, 0)
	return s
end

-- A new configuration (§4.2) for a running engine: its state, the back-off of E4 included, is kept; the new values
-- apply from the next event. A bad configuration raises before anything changes.
function Engine:set_config(config)
	configure(setmetatable({}, Engine), config) -- checked first
	configure(self, config)
end

-- The grids (§4.1), on the engine's current units; no units yet is the Celsius grid (model: un = -1).
-- Two of them: the person's grid, on which the targets, the wall and Control4 count (whole °F, or the Celsius
-- step R), and the grid of what is sent, which on the fine grid (D30) is the thermostat's tenths of a degree C.
local function wfloor(x)
	local F = fof(x) + 1
	for _ = 1, 3 do
		if cf(F) > x then
			F = F - 1
		end
	end
	return cf(F)
end

local function wceil(x)
	local F = fof(x) - 1
	for _ = 1, 3 do
		if cf(F) < x then
			F = F + 1
		end
	end
	return cf(F)
end

-- The person's grid.
function Engine:tstep()
	return self.un == 0 and 60 or self.R
end

function Engine:tfloor(x)
	if self.un == 0 then
		return wfloor(x)
	end
	return fdiv(x, self.R) * self.R
end

function Engine:tceil(x)
	if self.un == 0 then
		return wceil(x)
	end
	return -fdiv(-x, self.R) * self.R
end

-- The grid of what is sent: nil on whole °F, else its step.
function Engine:sstep()
	if self.un ~= 0 then
		return self.R
	end
	return self.fine and 10 or nil
end

function Engine:gstep()
	return self:sstep() or 60
end

function Engine:rgrid(x)
	local R = self:sstep()
	if R == nil then
		return cf(fof(x))
	end
	return fdiv(2 * x + R, 2 * R) * R
end

function Engine:gfloor(x)
	local R = self:sstep()
	if R == nil then
		return wfloor(x)
	end
	return fdiv(x, R) * R
end

function Engine:gceil(x)
	local R = self:sstep()
	if R == nil then
		return wceil(x)
	end
	return -fdiv(-x, R) * R
end

-- fit [E1]: the grid point, and whether one fits.
function Engine:fit(x, lo, hi)
	local g = self:rgrid(x)
	if g > hi then
		g = self:gfloor(hi)
	end
	if g < lo then
		g = self:gceil(lo)
	end
	return g, g <= hi
end

-- gmove [E19]: x moved by as many of the person's grid steps as lie between a and b; on a Fahrenheit display
-- by the whole degrees the wall's display moved, on the fine grid too (D30).
function Engine:gmove(x, a, b)
	if self.un == 0 then
		return cf(fof(x) + fof(b) - fof(a))
	end
	return x + b - a
end

-- x on the person's grid: what a person who chose x on the wall meant (D40).
function Engine:pgrid(x)
	if self.un == 0 then
		return cf(fof(x))
	end
	return fdiv(2 * x + self.R, 2 * self.R) * self.R
end

-- The chain [E14] ---------------------------------------------------------------------------------------

function Engine:written()
	local chain = self.chain
	for j = #chain, 1, -1 do
		if not chain[j].lost then
			return chain[j].heat, chain[j].cool
		end
	end
	return self.hh, self.hc
end

function Engine:pending()
	for _, e in ipairs(self.chain) do
		if not e.lost then
			return true
		end
	end
	return false
end

local function in_backoff(s, now)
	return s.fails >= 3 and now < s.retry
end

local function add(rep, name)
	rep[name] = true
end

local function listed(rep)
	local out = {}
	for _, name in ipairs(engine.REPORTS) do
		if rep[name] then
			out[#out + 1] = name
		end
	end
	return out
end

local function push(list, item, keep)
	list[#list + 1] = item
	if #list > keep then
		table.remove(list, 1)
	end
end

-- [E8] a suspension ends: by resume, or 21600 s without a manual change.
function Engine:end_suspension(now)
	self.susp = false
	self.mt = {}
	self.undos = 0
	self.lw = now
end

-- Counting a lost write [E4].
function Engine:count_lost(now, mode, rep)
	self.fails = self.fails + 1
	if self.fails < 3 then
		self.retry = now
		return
	end
	self.retry = now + backoff(self.fails)
	add(rep, "not_accepting")
	if mode ~= nil and self.rq == mode then
		self.rq = nil
		add(rep, "mode_change_failed")
	end
end

-- The bookkeeping of a manual change [E8].
function Engine:bookkeeping(now, heat, cool, rep)
	push(self.mt, now, self.mt_keep)
	self.lman = now
	local cnt = 0
	for _, t in ipairs(self.mt) do
		if now - t < 3600 then
			cnt = cnt + 1
		end
	end
	local sus = cnt > self.Fn
	local tol, hit = self.tol, false
	for _, w in ipairs(self.wr) do
		if now - w[1] <= self.P and abs(heat - w[2]) <= tol and abs(cool - w[3]) <= tol then
			hit = true
		end
	end
	if #self.chain == 0 and hit then
		self.undos = self.undos + 1
		self.lu = now
		sus = sus or self.undos >= 2
	end
	if sus and not self.susp then
		add(rep, "another_writer")
	end
	self.susp = self.susp or sus
end

-- send(now) of §4.4. Returns the write, or nil.
function Engine:send(now, rep)
	local mm = self.rq
	if mm == nil then
		mm = self.mode
	end
	-- 1
	if mm == nil or (mm == OFF and self.rq == nil) then
		return nil
	end
	local hmin, hmax, cmin, cmax = self.lim[1], self.lim[2], self.lim[3], self.lim[4]
	local dl = self.dl
	-- 2 [E10]
	if mm == AUTO and self.uc - self.uh < dl then
		if self.lm == "cool" then
			self.uh = self:tfloor(self.uc - dl)
		else
			local nc = self:tceil(self.uh + dl)
			if nc > cmax then
				self.uh = self:tfloor(self.uc - dl)
			else
				self.uc = nc
			end
		end
	end
	-- 3 [E1, E13]
	local wh, okh = self:fit(self.uh + self.ap, hmin, hmax)
	local wc, okc = self:fit(self.uc + self.ap, cmin, cmax)
	local gapc = mm == AUTO and wc - wh < dl
	local c2 = self:gceil(wh + dl)
	local h2 = self:gfloor(wc - dl)
	local fitc, fith = c2 <= cmax, h2 >= hmin
	if gapc and fitc then
		wc = c2
	elseif gapc and fith then
		wh = h2
	end
	local short = wc - wh < dl
	if (mm == HEAT or mm == EMHEAT) and short and fitc then
		wc = c2
	elseif mm == COOL and short and fith then
		wh = h2
	end
	local off = mm == OFF
	if off then
		wh, wc = self:written()
	elseif not (okh and okc and not (gapc and not fitc and not fith)) then
		self.dirty = false
		add(rep, "targets_do_not_fit")
		return nil
	end
	-- 4
	local rh, rc = self:written()
	if abs(wh - rh) <= self.tol and abs(wc - rc) <= self.tol and self.rq == nil then
		self.dirty = false
		return nil
	end
	-- 5 [E4]
	if in_backoff(self, now) then
		return nil
	end
	-- 6
	push(self.chain, { heat = wh, cool = wc, mode = self.rq, ["until"] = now + self.G, lost = false }, CHAIN_MAX)
	self.dirty = false
	push(self.wr, { now, self.hh, self.hc }, WRITES_KEPT)
	return { heat = wh, cool = wc, mode = self.rq }
end

-- poll step 3: what the thermostat holds [E14, E17].
function Engine:step3(now, mode, heat, cool, flip, rep, lim, delta)
	local tol, chain = self.tol, self.chain
	local off = self.off and (self.rq == nil or self.rq == OFF) -- before 3.1 ends the request (D40)
	local sameheld = abs(heat - self.hh) <= tol and abs(cool - self.hc) <= tol
	local hm, cm = mode == HEAT or mode == EMHEAT, mode == COOL
	-- The base: fewest setpoints differing, then the smallest sum, then the mode's own setpoint, then the
	-- newest (model: one key per candidate, held is index 0 and the oldest).
	local best, bkey = 0, nil
	for k = 0, #chain do
		local ch, cc, ok = self.hh, self.hc, true
		if k > 0 then
			local e = chain[k]
			ch, cc = e.heat, e.cool
			ok = (e.mode == nil or e.mode == mode) and
				(not e.lost or (abs(heat - ch) <= tol and abs(cool - cc) <= tol and not sameheld))
		end
		if ok then
			local ah, ac = abs(heat - ch), abs(cool - cc)
			local nd = (ah > tol and 1 or 0) + (ac > tol and 1 or 0)
			local pref = (hm and ac <= tol and ah > tol) or (cm and ah <= tol and ac > tol)
			local key = nd * 17592186044416 + (ah + ac) * 16 + (pref and 0 or 8) - k
			if bkey == nil or key < bkey then
				best, bkey = k, key
			end
		end
	end
	local bh, bc = self.hh, self.hc
	if best > 0 then
		-- 3.1: the base and every earlier write have landed
		local base = chain[best]
		bh, bc = base.heat, base.cool
		local em = base.mode
		local twice = false
		for j = 1, best - 1 do
			local e = chain[j]
			if e.lost and e.heat == bh and e.cool == bc and e.mode == em then
				twice = true
			end
		end
		local rest = {}
		if twice then -- a write that went out twice: one copy stays, lost, for 2 G (Z3)
			rest[1] = { heat = bh, cool = bc, mode = em, ["until"] = now + 2 * self.G, lost = true }
		end
		for j = best + 1, #chain do
			rest[#rest + 1] = chain[j]
		end
		self.chain = rest
		if base.lost then
			self.dirty = true
		end
		self.fails = 0
		if em ~= nil and self.rq == em then
			self.rq = nil
		end
	end
	local dh, dc = heat - bh, cool - bc
	-- 3.2 [E17]
	self.hh, self.hc = heat, cool
	-- 3.3
	if abs(dh) > tol or abs(dc) > tol then
		self:changed(now, mode, heat, cool, dh, dc, flip, rep, lim, delta, off)
	end
	-- 3.4: nothing landed
	if best == 0 then
		local keep = {}
		for _, e in ipairs(self.chain) do
			local due = now >= e["until"]
			if due and not e.lost then
				e.lost, e["until"] = true, now + self.G
				self.dirty = true
				add(rep, "write_lost")
				self:count_lost(now, e.mode, rep)
				keep[#keep + 1] = e
			elseif not due then
				keep[#keep + 1] = e
			end
		end
		self.chain = keep
	end
end

-- poll step 3.3: a setpoint differs from the base. off: it was changed while the mode was off, or as it was
-- switched on by someone else.
function Engine:changed(now, mode, heat, cool, dh, dc, flip, rep, lim, delta, off)
	local tol, gs, ts, C = self.tol, self:gstep(), self:tstep(), self.C
	local mh, mc = abs(dh) > tol, abs(dc) > tol
	if flip and abs(dh) <= ts and abs(dc) <= ts then
		return -- [E2]
	end
	if self.c4u then -- [E16]
		add(rep, "changed_offline")
		self.dirty = true
		return
	end
	if self.fs and self.origin ~= 0 and (self.origin ~= 2 or dh * dc > 0) then -- [E6]
		local ok = true
		for _, p in ipairs({ { heat, self.uh }, { cool, self.uc } }) do
			local o = p[1] - p[2]
			local top = self.ap + self.L
			if self.free then
				top = max(top, 0) -- the one step that may be longer than L (D38)
			end
			ok = ok and self:rgrid(p[1]) == p[1] and abs(o) <= C + gs and o >= self.ap - self.L - gs and o <= top + gs
		end
		if ok then
			self.ap = clamp(rmean((heat - self.uh) + (cool - self.uc), 2), -C, C)
			add(rep, "origin_unknown")
			return
		end
	end
	-- a person or another writer
	local sh, sc
	if self.un == 0 then
		sh = mh and abs(fof(heat) - fof(heat - dh)) or 0
		sc = mc and abs(fof(cool) - fof(cool - dc)) or 0
		if self.fine and sh == 0 and sc == 0 then
			-- the wall shows the degrees it showed: no press, no target moves, nothing to undo (D30). Held
			-- follows the poll and nothing is marked to write, so a thermostat that rounds is not written
			-- in a loop.
			return
		end
	else
		local half = fdiv(ts, 2)
		sh = mh and fdiv(abs(dh) + half, ts) or 0
		sc = mc and fdiv(abs(dc) + half, ts) or 0
	end
	if off then -- the number on the wall is what the person meant, not a step from an old one (D40)
		self.uh = sh > 0 and self:pgrid(heat) or self.uh
		self.uc = sc > 0 and self:pgrid(cool) or self.uc
	else
		self.uh = mh and self:gmove(self.uh, heat - dh, heat) or self.uh
		self.uc = mc and self:gmove(self.uc, cool - dc, cool) or self.uc
	end
	self.lm = sh > sc and "heat" or (sc > sh and "cool" or "both")
	if mode == AUTO and self.uc - self.uh < delta then -- the rule of send step 2, on the poll's delta [E10]
		local nc = self:tceil(self.uh + delta)
		if self.lm == "cool" or nc > lim[4] then
			self.uh = self:tfloor(self.uc - delta)
		else
			self.uc = nc
		end
	end
	self.ov = true
	add(rep, "manual_change")
	if mode == AUTO and self.mode ~= AUTO and self.rq ~= AUTO then
		add(rep, "for_auto")
	end
	if off then
		add(rep, "while_off")
	end
	if #self.chain > 0 then
		self.dirty = true
	end
	self:bookkeeping(now, heat, cool, rep)
end

-- Events (§4.4) -----------------------------------------------------------------------------------------

function Engine:poll(now, mode, heat, cool, tstat, limits, delta, units, tavg)
	local rep = {}
	local C = self.C
	-- 1. grid [E2, E8]
	if self.fixed_grid ~= nil then
		units = self.fixed_grid
	end
	local flip = units ~= self.un
	self.un = units
	if flip and units == 0 and self.fine and self.hs then -- targets kept from a Celsius grid or an old save
		self.uh, self.uc = cf(fof(self.uh)), cf(fof(self.uc))
	end
	if self.susp and now - self.lman >= OLD_AGE then
		self:end_suspension(now)
	end
	-- 2. first state
	local hs, dbt = self.hs, self.hs and self.db
	local gs = self:gstep()
	local oh, oc = heat - self.uh, cool - self.uc
	local reb = false
	if dbt then
		local common = (oh == 0 and oc == 0) or (oh * oc > 0 and abs(oh - oc) <= gs)
		reb = abs(oh) <= C + gs and abs(oc) <= C + gs and (self.origin ~= 2 or common)
		self.db = false
	end
	if reb then
		self.ap = clamp(rmean(oh + oc, 2), -C, C)
		self.hh, self.hc, self.hd = heat, cool, true
		add(rep, "state_rebuilt")
	elseif not hs or dbt then
		self.uh, self.uc, self.hh, self.hc = heat, cool, heat, cool
		self.ap, self.ov, self.chain = 0, false, {}
		self.hs, self.hd, self.db = true, true, false
		if self.un == 0 and self.fine then -- the person's targets are whole °F (D30)
			self.uh, self.uc = cf(fof(heat)), cf(fof(cool))
		end
		add(rep, "targets_taken")
	elseif not self.hd then -- [E7]
		self.hh, self.hc, self.chain = heat, cool, {}
		self.hd, self.dirty = true, true
	else
		self:step3(now, mode, heat, cool, flip, rep, limits, delta)
	end
	-- 4. synced
	if self.mode ~= nil and mode ~= self.mode and mode ~= self.rq then
		self.dirty = true -- [E10]
	end
	local lim = self.lim
	if not self.limset or delta ~= self.dl or limits[1] ~= lim[1] or limits[2] ~= lim[2] or limits[3] ~= lim[3]
		or limits[4] ~= lim[4] then
		self.fails = 0 -- model: the first poll after a start counts as new limits
	end
	if now - self.lw >= self.P and self.lu <= self.lw then
		self.undos = 0 -- an offset write stands [E8]
	end
	self.c4u, self.fs, self.sy = false, false, true
	self.mode, self.dl, self.limset = mode, delta, true
	self.off = mode == OFF
	self.lim = { limits[1], limits[2], limits[3], limits[4] }
	-- 5. gap
	local pinned = not self.avg or tavg == nil or (mode == EMHEAT and not self.eheat)
	local gaps = {}
	if not pinned then
		for _, g in ipairs(self.gaps) do
			if g[1] >= now - self.W then
				gaps[#gaps + 1] = g
			end
		end
		if tstat ~= nil then
			local last = gaps[#gaps]
			if last and fdiv(last[1], 10) == fdiv(now, 10) then
				gaps[#gaps] = nil -- model: one sample per 10 s, the newer replaces the older
			end
			gaps[#gaps + 1] = { now, tstat - tavg }
		end
	end
	self.gaps = gaps
	local n, sum = #gaps, 0
	for _, g in ipairs(gaps) do
		sum = sum + g[2]
	end
	local r = n > 0 and rmean(sum, n) or 0
	self.tg = (not pinned and n > 0) and clamp(r, -C, C) or 0
	local at = not pinned and n > 0 and (r >= C or r <= -C)
	if at and not self.atc then
		add(rep, "offset_at_clamp")
	end
	self.atc = at
	if tavg == nil and self.fresh then
		add(rep, "no_fresh_sensors")
	end
	self.fresh = tavg ~= nil
	-- 6. offset write [E5, E18]
	local band = max(self.B, self:gstep())
	local on, pend = mode ~= OFF, self:pending()
	local d = self.tg - self.ap
	local ow = on and not pend and not in_backoff(self, now) and now - self.lw >= self.P and
		((not self.susp and abs(d) >= band) or (pinned and self.ap ~= 0))
	if ow then
		local st = clamp(d, -self.L, self.L)
		if self.free then
			st = max(st, min(d, -self.ap)) -- below the person's targets nothing paces the way back up to them (D38)
		elseif mode == HEAT or mode == EMHEAT or mode == AUTO then
			st = min(st, self.U)
		end
		self.ap = self.ap + st
		self.lw = now
		return self:send(now, rep), listed(rep)
	end
	-- With the mode off nothing is written, and `applied` follows the readings, so the first write after off is
	-- right at once (D38). A write under way or a mode asked for keeps the offset it was sent with.
	if self.free and not on and not pend and (self.rq == nil or self.rq == OFF)
		and (pinned or (not self.susp and n > 0 and abs(d) >= band)) then
		self.ap = self.tg
	end
	-- 7. send again
	if self.dirty and not pend and (on or self.rq ~= nil) then
		return self:send(now, rep), listed(rep)
	end
	return nil, listed(rep)
end

function Engine:bad_poll()
	self.sy = false
	return nil, {}
end

function Engine:offline()
	self.sy = false
	return nil, {}
end

function Engine.write_ok()
	return nil, {} -- the poll confirms
end

function Engine:write_failed(now)
	local e = self.chain[#self.chain]
	if e then
		e["until"] = now
	end
	return nil, {}
end

-- `reason` is the thermostat's text, for the status line; the engine does not keep it.
function Engine:write_refused(now, _reason)
	local rep = {}
	local e = table.remove(self.chain)
	if e then
		self.fails = max(self.fails + 1, 3)
		self.retry = now + backoff(self.fails)
		self.dirty = true
		add(rep, "write_refused")
		if e.mode ~= nil and self.rq == e.mode then
			self.rq = nil
			add(rep, "mode_change_failed")
		end
	end
	return nil, listed(rep)
end

-- moved: "heat", "cool" or "both". occurrence: a scheduled occurrence's id, or nil [E11].
function Engine:user_target(now, heat, cool, moved, clears_override, occurrence)
	assert(MOVED[moved], "moved is heat, cool or both")
	if occurrence ~= nil and occurrence == self.locc then
		return nil, {}
	end
	if occurrence ~= nil then
		self.locc = occurrence
	end
	self.uh, self.uc, self.lm = heat, cool, moved
	if clears_override then
		self.ov = false
	end
	self.fails = 0
	local mm = self.rq
	if mm == nil then
		mm = self.mode
	end
	if self.sy and mm ~= OFF then
		local rep = {}
		return self:send(now, rep), listed(rep)
	end
	self.dirty = true
	if not self.sy then
		self.c4u = true
	end
	return nil, {}
end

function Engine:mode_changed(now, mode)
	self.rq, self.mode, self.fails = mode, mode, 0
	if self.sy then
		local rep = {}
		return self:send(now, rep), listed(rep)
	end
	self.dirty = true
	return nil, {}
end

function Engine:repinned()
	self.chain, self.hd, self.db = {}, false, false
	self.ap, self.fails, self.sy = 0, 0, false
	return nil, {}
end

function Engine:return_to_targets(now)
	if self.sy and self.mode ~= OFF then
		self.ap, self.lw, self.fails = 0, now, 0
		local rep = {}
		return self:send(now, rep), listed(rep)
	end
	return nil, {}
end

function Engine:take_targets()
	self.hs, self.db = false, false
	return nil, {}
end

function Engine:resume(now)
	if self.susp then
		self:end_suspension(now)
	end
	return nil, {}
end

local function whole(x)
	return type(x) == "number" and x == x and x == floor(x) and abs(x) < 1e9
end

-- A persisted table is used only when it is sound: a damaged or foreign one counts as none, so the mirror or
-- the first poll decides, and never a number a write could not have left.
local function sound(p, C)
	if type(p) ~= "table" or p.schema ~= 1 then
		return false
	end
	for _, k in ipairs({ "user_heat", "user_cool", "held_heat", "held_cool", "applied" }) do
		if not whole(p[k]) then
			return false
		end
	end
	return abs(p.applied) <= C and (p.chain == nil or type(p.chain) == "table")
end

-- start(now, persisted, age, mirror) [E6, E15]. persisted: the table persisted() returned, or nil. age:
-- seconds since its saved_at by the wall clock, or nil when unknown. mirror: {user_heat, user_cool,
-- override, last_occurrence} from the read-only properties, or nil.
function Engine:start(now, persisted, age, mirror)
	local rep = {}
	reset(self, now)
	self.lw, self.dirty = now, true
	local p = sound(persisted, self.C) and persisted or nil
	if type(mirror) ~= "table" or not whole(mirror.user_heat) or not whole(mirror.user_cool) then
		mirror = nil
	end
	if p then
		self.uh, self.uc, self.ov, self.ap = p.user_heat, p.user_cool, p.override == true, p.applied
		self.lm = MOVED[p.last_moved] and p.last_moved or "both"
		self.hh, self.hc, self.hs, self.hd = p.held_heat, p.held_cool, p.have_state == true, p.have_held == true
		self.c4u, self.locc, self.susp = p.c4_unsynced == true, p.last_occurrence, p.suspended == true
		self.un = (p.grid == 0 or p.grid == 1) and p.grid or nil
		self.chain = {}
		for _, e in ipairs(p.chain or {}) do
			if type(e) == "table" and whole(e.heat) and whole(e.cool) and (e.mode == nil or whole(e.mode)) then
				local c = copy_entry(e)
				c["until"], c.lost = now + self.G, e.lost == true
				push(self.chain, c, CHAIN_MAX)
			end
		end
		if age ~= nil and age <= OLD_AGE then
			self.fs = true
		else -- model: an age below 0 (the wall clock set back) is fresh
			self.chain, self.hd, self.db = {}, false, true
			add(rep, "old_state")
		end
	elseif mirror then
		self.uh, self.uc, self.ap = mirror.user_heat, mirror.user_cool, 0
		self.ov, self.locc = mirror.override and true or false, mirror.last_occurrence
		self.hs, self.hd, self.db = true, false, true
	end
	return nil, listed(rep)
end

-- The persisted table of §4.3 (schema 1). The caller adds saved_at when it writes it.
function Engine:persisted()
	local chain = {}
	for j, e in ipairs(self.chain) do
		chain[j] = copy_entry(e)
	end
	return {
		schema = 1,
		user_heat = self.uh, user_cool = self.uc, override = self.ov, last_moved = self.lm,
		applied = self.ap, held_heat = self.hh, held_cool = self.hc,
		have_state = self.hs, have_held = self.hd, chain = chain,
		c4_unsynced = self.c4u, last_occurrence = self.locc, suspended = self.susp, grid = self.un,
	}
end

-- The mode Control4 asked for and no poll has shown yet (req_mode), or nil. Read only: Navigator is shown it in
-- place of the polled mode, so a pick shows at once and goes back when the change fails (section 6.1).
function Engine:requested_mode()
	return self.rq
end

-- The targets Control4 is shown [I9].
function Engine:shown()
	return { heat = self.uh, cool = self.uc }
end

-- Twelve fields, as the simulation records them: targets, override, applied, held, written, pending,
-- chain length, suspended, synced.
function Engine:state()
	local wh, wc = self:written()
	return {
		self.uh, self.uc, self.ov, self.ap, self.hh, self.hc, wh, wc, self:pending(), #self.chain,
		self.susp, self.sy,
	}
end

return engine
