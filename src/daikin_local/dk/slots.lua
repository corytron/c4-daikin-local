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
	local self = setmetatable({ opts = opts, cfg = {}, bindings = {}, last_known = {} }, S)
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

-- Set the slot's watch afresh; an "unavailable" table when it cannot be (a missing device or variable, or one of
-- this driver's own devices: SG12, K31), else nil.
function S:watch(n)
	self:unwatch(n)
	local dev, var, occ = self:watch_of(n)
	if not dev then return nil end
	local own = self:call("own") or {}
	if own[dev] then
		self:say("warn", "slot %d: device %d is this thermostat; refused (a loop)", n, dev)
		return { slot = n, kind = "unavailable", why = "own device" }
	end
	-- Kept before registering: Director answers a new listener at once (API 36_variable/_10).
	local w = { dev = dev, vars = { var, occ } }
	self.cfg[n].watching = w
	local missing = false
	for _, v in ipairs({ var, occ }) do
		if v then
			if not self:call("register", dev, v) and v == var then
				missing = true
			end
		end
	end
	if missing then
		self:say("warn", "slot %d: device %d variable %d cannot be watched (source missing)", n, dev, var)
		return { slot = n, kind = "unavailable", why = "source missing" }
	end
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

function S:watched(dev, var, text)
	dev, var = tonumber(dev), tonumber(var)
	for n = 1, slots.COUNT do
		local w = self.cfg[n].watching
		if w and w.dev == dev then
			local c = self.cfg[n]
			if var == positive_int(c.variable) then
				return { slot = n, kind = "value", value = reading(text), scale = self:scale(n) }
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
-- VALUE_UNAVAILABLE; K38). The Celsius key is read by name, else the Fahrenheit key (SG3).
function S:message(n, command, params)
	params = type(params) == "table" and params or {}
	local function value()
		if params.CELSIUS ~= nil then return { slot = n, kind = "value", value = reading(params.CELSIUS), scale = "C" } end
		if params.FAHRENHEIT ~= nil then
			return { slot = n, kind = "value", value = reading(params.FAHRENHEIT), scale = "F" }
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
		self:unwatch(n)
		return nil, true
	end
	self.bindings[n] = nil
	self.last_known[n] = nil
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
