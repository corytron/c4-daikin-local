-- Daikin One Local Thermostat (community): fan changes and the three-hour run (docs/design.md section 6.1, D37).
-- Copyright 2026 Cory Fair. Licensed under the Apache License, Version 2.0.
--
-- Part of dk.app (its header is the interface). A fan change from Control4 is a person's act, sent as it is, the fan
-- key alone. The engine neither sends nor reads the fan; what stops a write stops this too (may_write, DF9, section
-- 7). fan.methods(App, guarded) returns the methods dk.app adds to its class.
--
-- self.fan_pick (#73) is what Navigator is told in place of the polled fan, from the change until the first poll
-- after the thermostat's answer, or a failure:
--   { fan = f, shown = what Navigator is told, answered = true once the thermostat said ok, before = the run it
--     replaced, taken up again if the change fails }
-- self.fan_run is the three-hour run (#142), or nil:
--   { back = the fan to write back, ends = its end on the core's clock, seen = a poll has shown the fan On,
--     from = when it was written or restored, tried = the last write back }
-- The run lives until a poll shows another fan than On: the write back is repeated until then, so a lost write
-- cannot leave the fan running.

local M = {}

local floor = math.floor
local ON = 1
M.CLEAN = 3              -- the core's and the proxy's number for the run; never sent to the thermostat
M.RUN = 3 * 3600         -- s
M.GRACE = 120            -- s a run not seen yet waits for a poll with the fan On (a write whose answer was lost)
M.RETRY = 60             -- s between two writes back

local function finite(x)
	return type(x) == "number" and x == x and x ~= math.huge and x ~= -math.huge
end

local function fan_value(x)
	return finite(x) and x == floor(x) and x >= 0 and x <= 2
end

function M.methods(_, guarded)
	local A = {}

	-- The fan Navigator is told: a pick on its way (#73), the run while the thermostat's fan is On, else its fan.
	function A:shown_fan()
		if self.fan_pick then
			return self.fan_pick.shown
		end
		local fan = self.poll and self.poll.fan
		return self.fan_run and fan == ON and M.CLEAN or fan
	end

	-- Navigator is told the fan again, even though unchanged: it snaps back.
	function A:_fan_back()
		local fan = self:shown_fan()
		if fan ~= nil then
			self.status:forget_one("ui.fan")
			self.status:ui("fan", fan)
		end
	end

	-- One fan write; `run` is the run that holds from here on, nil for none.
	function A:_send_fan(f, shown, run)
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
			self:log("warn", "set_fan(%s) refused: %s", tostring(shown), tostring(why))
			self:_fan_back()
			return false
		end
		local before = self.fan_run or (self.fan_pick and self.fan_pick.before) or nil
		self.fan_pick = { fan = f, shown = shown, before = before }
		self.fan_run = run
		self:log("info", "fan write %s", tostring(f))
		return true
	end

	function A:_set_fan(f)
		local t = self:clock()
		f = tonumber(f)
		if f ~= M.CLEAN then
			local was = self.fan_run
			if self:_send_fan(f, f, nil) and was then
				self:log("info", "the 3-hour fan run ends: another fan choice")
			end
			return
		end
		-- The fan to go back to: the run's own when one is on, else a pick on its way, else the thermostat's.
		local back = self.fan_run and self.fan_run.back or self.fan_pick and self.fan_pick.fan
			or self.poll and self.poll.fan
		if not fan_value(back) then
			back = 0
		end
		if self:_send_fan(ON, M.CLEAN, { back = back, ends = t + M.RUN, from = t }) then
			self:log("info", "a 3-hour fan run starts; fan %d after it", back)
		end
	end
	A.set_fan = guarded("set_fan", A._set_fan)

	function A:_on_fan(result, reason, f)
		if self.stopped then
			return -- the client drops what waits; the run was saved and goes on at the next start
		end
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
			-- A refused start is no run. A start that failed any other way may have landed: the polls tell.
			if self.fan_run == nil or result == "refused" then
				self.fan_run = pick.before
			end
		end
		self:_fan_back()
	end

	-- A processed poll: ends the run when the fan was changed elsewhere, and writes the fan back at its end.
	function A:fan_poll(t, fan)
		local run = self.fan_run
		if not run or self.fan_pick or fan == nil then
			return
		end
		if fan ~= ON then
			if run.seen or t - run.from >= M.GRACE then
				self.fan_run = nil
				self:log("info", "the 3-hour fan run is over: the thermostat's fan is %s", tostring(fan))
			end
			return
		end
		run.seen = true
		if t < run.ends then
			return
		end
		if run.back == ON then
			self.fan_run = nil
			self:log("info", "the 3-hour fan run is over: the fan was On before it and stays On")
		elseif not run.tried or t - run.tried >= M.RETRY then
			run.tried = t
			self:log("info", "the 3 hours are over: fan back to %d", run.back)
			self:_send_fan(run.back, run.back, run)
		end
	end

	-- Persistence (D14): the end in wall-clock time, and what was left at the save, which bounds it when the clock
	-- moved.
	function A:save_fan_run(force)
		local run = self.fan_run
		if not run and self.saves.fan_run.sig == "none" then
			return
		end
		self:store("fan_run", run and run.back .. " " .. run.ends or "none", function()
			if not run then
				return {}
			end
			local left, wall = math.max(run.ends - self.t, 0), self:wall()
			return { back = run.back, left = left, ends_at = wall and wall + left or nil }
		end, force)
	end

	function A:load_fan_run()
		self.fan_run = nil
		self.saves.fan_run = { at = 0, sig = "none" }
		local p = self:get("fan_run")
		if not p or not fan_value(p.back) or not finite(p.left) then
			return
		end
		local wall = self:wall()
		local left = math.max(math.min(p.left, M.RUN), 0)
		if wall and finite(p.ends_at) then
			left = math.max(math.min(p.ends_at - wall, left), 0)
		end
		self.fan_run = { back = p.back, ends = self.t + left, from = self.t }
		self.saves.fan_run.sig = nil
		self:log("info", "a 3-hour fan run goes on: %d min left", floor(left / 60 + 0.5))
	end

	return A
end

return M
