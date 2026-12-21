-- Smarter Daikin One Thermostat: the eight sensor slots on the Control4 side (docs/design.md sections 5.1, 6.3;
-- K38, K40, K47; SG1, SG3, SG12, SG14, SG15).
-- Copyright 2026 Cory Fair. Licensed under the Apache License, Version 2.0.
--
-- The slot properties "Slot N <field>" are parsed by one pattern into one table (K47), never a handler each. A slot
-- reads its room either from its temperature input (binding 100 + N, class TEMPERATURE_VALUE) or from a watched
-- variable (a device id and a variable id typed in its properties); while the binding is bound the watch is not
-- used. What a message or a watched value means is turned into one small table the driver hands the core:
--
--   { slot = n, kind = "value", value = number or raw text, scale = "C" | "F" | "F10" }
--   { slot = n, kind = "occupancy", value = bool }
--   { slot = n, kind = "unavailable", why = text }
--
-- Pure: Director is reached only through the injected functions.
--
--   local s = slots.new({ register = fn(dev, var) -> ok, unregister = fn(dev, var), own = fn() -> { [id] = true },
--                         log = fn(level, text) })
--   s:property(name, value)        -> slot number when the name is a slot property, else nil
--   s:watched(dev, var, text)      -> a table above, or nil (OnWatchedVariableChanged)
--   s:message(n, command, params)  -> a table above, or nil (a TEMPERATURE_VALUE message on binding 100 + N)
--   s:bound(n, is_bound, other)    -> a table above or nil; true as second value when the source should be asked
--   s:rewatch()                    -> tables of "unavailable" for watches that could not be set (SG15)

local surface = require("dk.surface")

local slots = {}

slots.COUNT = surface.SLOT_COUNT
slots.FIRST_BINDING = surface.FIRST_SLOT_BINDING

-- The Scale property's items (SG3: the scale of a watched variable is stated, never guessed).
slots.SCALES = { ["Celsius"] = "C", ["Fahrenheit"] = "F", ["Fahrenheit x10"] = "F10" }

local RAW_LEN = 64 -- raw text handed on is cut to this (SG1: the status shows it cleaned and cut)

function slots.parse_name(name)
	local n, field = tostring(name or ""):match("^Slot (%d+) (.+)$")
	n = tonumber(n)
	if not n or n < 1 or n > slots.COUNT then return nil end
	return n, field
end

function slots.slot_of_binding(binding)
	local n = (tonumber(binding) or 0) - slots.FIRST_BINDING + 1
	if n >= 1 and n <= slots.COUNT then return n end
	return nil
end

function slots.binding_of_slot(n)
	return slots.FIRST_BINDING + n - 1
end

local function trim(text)
	return (tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function positive_int(text)
	local v = tonumber(trim(text))
	if v and v > 0 and v == math.floor(v) then return v end
	return nil
end

-- A reading as the core takes it: a number when the text is one, else the raw text cleaned and cut (SG1).
local function reading(text)
	local v = tonumber(trim(text))
	if v then return v end
	return (tostring(text or ""):gsub("%c", " "):sub(1, RAW_LEN))
end

-- An occupancy value: 1/0, true/false, occupied/unoccupied; anything else is no answer.
local OCCUPIED = { ["1"] = true, ["true"] = true, ["occupied"] = true, ["0"] = false, ["false"] = false,
	["unoccupied"] = false }

local S = {}
S.__index = S

function slots.new(opts)
	opts = opts or {}
	-- reported[n]: the value last handed to the core for slot n; keyless[n]: a value message with no known key
	-- was logged for slot n.
	local self = setmetatable({ opts = opts, cfg = {}, bindings = {}, last_known = {}, reported = {}, keyless = {} },
		S)
	for n = 1, slots.COUNT do self.cfg[n] = {} end
	return self
end

function S:say(level, fmt, ...)
	local ok, text = pcall(string.format, fmt, ...)
	if self.opts.log then pcall(self.opts.log, level, ok and text or fmt) end
end

function S:call(name, ...)
	local fn = self.opts[name]
	if type(fn) ~= "function" then return false end
	local ok, result = pcall(fn, ...)
	return ok and result
end

function S:scale(n)
	return slots.SCALES[self.cfg[n].scale or ""] or "C"
end

-- The watch of one slot: device and the variables it reads; nil when the slot has none to keep.
function S:watch_of(n)
	local c = self.cfg[n]
	local dev = positive_int(c.device)
	if not dev or self.bindings[n] then return nil end
	return dev, positive_int(c.variable), positive_int(c.occupancy)
end

function S:unwatch(n)
	local w = self.cfg[n].watching
	if not w then return end
	for _, var in pairs(w.vars) do self:call("unregister", w.dev, var) end
	self.cfg[n].watching = nil
end

-- Whether dev has variable var: opts.exists (C4:GetDeviceVariable(dev, var) ~= nil, API 36_variable/_5: nil when
-- the device or the variable is not found). Without the option every variable counts as there.
function S:exists(dev, var)
	if type(self.opts.exists) ~= "function" then return true end
	return self:call("exists", dev, var) and true or false
end

local function missing_source(self, n, dev, var)
	self:unwatch(n)
	self:say("warn", "slot %d: device %d variable %d cannot be watched (source missing)", n, dev, var)
	return { slot = n, kind = "unavailable", why = "source missing" }
end

-- Set the slot's watch afresh; an "unavailable" table when it cannot be (a missing device or variable, or one of
-- this driver's own devices: SG12, K31), else nil. A watch set again on the same source (the hourly re-check)
-- marks Director's immediate answer as a repeat (`echo`), not a fresh report (SG14).
function S:watch(n)
	local old = self.cfg[n].watching
	self:unwatch(n)
	local dev, var, occ = self:watch_of(n)
	if not dev then return nil end
	local own = self:call("own") or {}
	if own[dev] then
		self:say("warn", "slot %d: device %d is this thermostat; refused (a loop)", n, dev)
		return { slot = n, kind = "unavailable", why = "own device" }
	end
	-- SG15: the variable is looked up first; RegisterVariableListener returns nothing and is not known to raise.
	if var and not self:exists(dev, var) then return missing_source(self, n, dev, var) end
	if occ and not self:exists(dev, occ) then
		self:say("warn", "slot %d: device %d has no occupancy variable %d; occupancy not read", n, dev, occ)
		occ = nil
	end
	local same = old and old.dev == dev and old.vars[1] == var
	if not same then self.reported[n] = nil end
	-- Kept before registering: Director answers a new listener at once (API 36_variable/_10).
	local w = { dev = dev, vars = { var, occ }, echo = {} }
	if same then
		for _, v in pairs(w.vars) do w.echo[v] = true end
	end
	self.cfg[n].watching = w
	-- The pcall'd register stays a second check (a raise counts as a missing source).
	if var and not self:call("register", dev, var) then return missing_source(self, n, dev, var) end
	if occ then self:call("register", dev, occ) end
	return nil
end

local FIELDS = {
	["Device"] = "device", ["Variable"] = "variable", ["Scale"] = "scale", ["Occupancy Variable"] = "occupancy",
}

-- A slot property changed. The fields that name the source re-set the watch; the rest are the core's.
function S:property(name, value)
	local n, field = slots.parse_name(name)
	if not n then return nil end
	local key = FIELDS[field]
	if key then
		self.cfg[n][key] = trim(value)
		if key ~= "scale" then return n, self:watch(n) end
	end
	return n, nil
end

-- The source fields of every slot from the properties as they are (late init), without setting a watch yet.
function S:load(props)
	props = props or {}
	for n = 1, slots.COUNT do
		for field, key in pairs(FIELDS) do
			self.cfg[n][key] = trim(props[string.format("Slot %d %s", n, field)])
		end
	end
end

-- A watched variable's value. `reread` (the core's ask read it again) and Director's answer to a watch set again on
-- the same source are repeats: the event carries last_known = true (SG14). A re-read the ask asked for also carries
-- alive = true: the variable still reads, and that is all a watched source can show (#101: the ecobee remote sensor
-- writes its variable only on a change, and has no temperature output binding or liveness variable).
function S:watched(dev, var, text, reread)
	dev, var = tonumber(dev), tonumber(var)
	for n = 1, slots.COUNT do
		local w = self.cfg[n].watching
		if w and w.dev == dev then
			local c = self.cfg[n]
			local echo = w.echo[var]
			w.echo[var] = nil
			if var == positive_int(c.variable) then
				return { slot = n, kind = "value", value = reading(text), scale = self:scale(n),
					last_known = (reread or echo) and true or nil, alive = reread and true or nil }
			elseif var == positive_int(c.occupancy) then
				local o = OCCUPIED[trim(text):lower()]
				if o ~= nil then return { slot = n, kind = "occupancy", value = o } end
				return nil
			end
		end
	end
	return nil
end

-- A TEMPERATURE_VALUE message from the provider bound to slot n (TS 110/_2: VALUE_INITIALIZE, VALUE_CHANGED,
-- VALUE_UNAVAILABLE; K38). The Celsius key is read by name, else the Fahrenheit key (SG3), else VALUE with SCALE
-- (C, F, CELSIUS or FAHRENHEIT), the form Snap One's Temperature Display reads (owner's research,
-- c4-hue-driver docs/motion-control4-research.md section 3.1). A value message with none is logged once per slot.
local VALUE_SCALES = { C = "C", CELSIUS = "C", F = "F", FAHRENHEIT = "F" }

function S:message(n, command, params)
	params = type(params) == "table" and params or {}
	local function value()
		if params.CELSIUS ~= nil then return { slot = n, kind = "value", value = reading(params.CELSIUS), scale = "C" } end
		if params.FAHRENHEIT ~= nil then
			return { slot = n, kind = "value", value = reading(params.FAHRENHEIT), scale = "F" }
		end
		local scale = VALUE_SCALES[trim(params.SCALE):upper()]
		if params.VALUE ~= nil and scale then
			return { slot = n, kind = "value", value = reading(params.VALUE), scale = scale }
		end
		if not self.keyless[n] then
			self.keyless[n] = true
			self:say("warn", "slot %d: %s carries no CELSIUS, FAHRENHEIT or VALUE with SCALE; ignored", n, command)
		end
		return nil
	end
	if command == "VALUE_UNAVAILABLE" then
		return { slot = n, kind = "unavailable", why = "unavailable" } -- stale at once (SG14)
	elseif command == "VALUE_CHANGED" then
		self.last_known[n] = nil
		return value()
	elseif command == "VALUE_INITIALIZE" then
		local status = trim(params.STATUS):lower()
		if status == "active" then
			self.last_known[n] = nil
			return value()
		end
		-- A last-known or never-set value is not counted (SG14); it is kept for the status only.
		self.last_known[n] = value()
		return nil
	end
	return nil
end

-- The slot's binding was made or broken. Made: the watch stops, and the source is asked once (SG14). Broken: the
-- slot is unavailable (SG15 "an unbind empties the slot") and a configured watch takes over again.
function S:bound(n, is_bound, other, own)
	if is_bound then
		if own and own[tonumber(other)] then
			self:say("warn", "slot %d: bound to this thermostat's own proxy; not used (K31)", n)
			self.bindings[n] = "own"
			self:unwatch(n)
			return { slot = n, kind = "unavailable", why = "own device" }, false
		end
		self.bindings[n] = true
		self.reported[n] = nil
		self:unwatch(n)
		return nil, true
	end
	self.bindings[n] = nil
	self.last_known[n] = nil
	self.reported[n] = nil
	local missing = self:watch(n)
	return missing or { slot = n, kind = "unavailable", why = "unbound" }, false
end

-- The device and temperature variable a watched slot reads, or nil (for an ask: SG6).
function S:source(n)
	local w = self.cfg[n] and self.cfg[n].watching
	local var = self.cfg[n] and positive_int(self.cfg[n].variable)
	if w and var then return w.dev, var end
	return nil
end

function S:is_bound(n)
	return self.bindings[n] == true
end

-- A value event as it should reach the core, or nil. A repeat (last_known) whose value is the one last reported
-- for the slot is dropped, except the ask's re-read (alive): a watched variable that still answers is fresh, and a
-- source frozen behind it is SG7's to find (#101). The hourly re-watch's answer stays dropped (SG14).
function S:gate(e)
	if not e or e.kind ~= "value" then return e end
	if e.last_known and not e.alive and self.reported[e.slot] == e.value then return nil end
	self.reported[e.slot] = e.value
	return e
end

-- Forgets the value last reported for slot n, so the next read of its source reaches the core even when it is the
-- same (#96: a value that arrived while the slot was not used was dropped by the core but kept here).
function S:forget(n)
	self.reported[n] = nil
end

-- Every watch set again (late init, hourly: SG15, K13).
function S:rewatch()
	local out = {}
	for n = 1, slots.COUNT do
		local r = self:watch(n)
		if r then out[#out + 1] = r end
	end
	return out
end

return slots
