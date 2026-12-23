-- Daikin One Local Thermostat (community): finding and following the thermostat (docs/design.md section 3.1,
-- DF1 to DF11; docs/edge-cases-daikin.md T1 to T14).
-- Copyright 2026 Cory Fair. Licensed under the Apache License, Version 2.0.
--
-- The mechanism and its hardening are the Modern Forms fan driver's (corytron/c4-modernforms-driver@8291e80:
-- fan/found.lua for the list and its ageing, fan/follow.lua for the follow ladder and the pcall-wrapped options,
-- fan/discovery.lua's candidates for the /24 and private-address rule); the decisions are this contract's. The
-- wire is dk/mdns.lua. This module only listens, asks on mDNS and reads `GET /` through the injected identity
-- function: it never writes to the thermostat.
--
-- Pure: nothing here touches Director. Everything arrives as an option, every option is called through pcall, and
-- nothing raises from here:
--
--   local d = discovery.new({
--       ask = fn() -> bool,                         -- the listener's ask(): the question for _http._tcp.local
--       identity = fn(address, port, cb(obj, err)), -- GET / at address:port; obj is the decoded JSON object or nil
--       now = fn() -> ms,                           -- the clock
--       timer = fn(ms, cb) -> object with :Cancel(),-- C4:SetTimer
--       load = fn() -> table or nil, save = fn(t),  -- where the pin is kept (PersistData)
--       siblings = fn(mac12) -> { name, ... },      -- other instances that publish this MAC (DF7; C12)
--       on_event = fn(name, args),                  -- DF8, DF11: see EVENTS
--       on_reset = fn(why),                         -- DF10: a different pick; the driver resets the engine (E7)
--       on_moved = fn(address, port, was),          -- DF4: the pin moved; the driver writes Address, polls (I4)
--       on_change = fn(),                           -- the rows, the status or the info changed
--       stamp = fn(ms) -> text,                     -- a clock time for "not announced since" (default: an age)
--       log = common.log,
--   })
--   d:start()                       at load: the pin from load(), the question, the slow schedule, DF7, GET /
--   d:heard(entries, gone)          the listener's on_heard: every answer and announcement (DF1, DF4, DF9, DF11)
--   d:pick(choice, done)            a row of Found Thermostats (its text) or a MAC; done(ok, why) (DF2, DF10, DF7)
--   d:poll_result(ok, info)         every poll: ok with { name = ... }, or false with a reason; "api_changed" for a
--                                   /query/info without a required key (DF4, DF9, DF11, T14)
--   d:typed(address, port)          the Address and Port properties as typed (DF6)
--   d:accept_api(version)           the "accept an API version" command (DF11)
--   d:take_over()                   the "take over" command (DF7, K16)
--   d:target() -> address, port     where to poll; nil when there is nothing to poll (DF6)
--   d:writes_allowed() -> ok, why   DF9, DF7, DF11; why is a status text
--   d:status() -> text              the status property (DF8)
--   d:rows() -> { text, ... }       Found Thermostats (DF1)
--   d:info() -> { mac, model, firmware, api_ver, name }   read-only properties (DF11), cleaned (DF5)
--   d:pin_mac() -> mac12 or nil     for the variable DF7 publishes
--   d:stop()                        OnDriverDestroyed

local mdns = require("dk.mdns")

local discovery = {}

local FAILS_OFFLINE = 3   -- failed polls before offline and the follow (DF4)
local AGE_TTLS = 3        -- an unpinned row leaves after this many record lifetimes unseen (DF1, T9)
local MAX_ROWS = 16       -- rows of Found Thermostats; the pinned row always has its place (DF5)
local NAME_LEN, TEXT_LEN = 63, 32 -- device text cut to these before a property (DF5)
local START_MS = 3000     -- the question at load
local SLOW_MS = 600000    -- then every 10 minutes (DF1)
local SEARCH_MS = 30000   -- or this often while no thermostat is picked and none is found: a dealer is waiting (#127)
local FOLLOW_MS = { 10000, 30000, 60000, 120000, 300000 } -- the questions while offline, the last repeating (DF4)
local HTTP_PORT = 80      -- a port when neither the record nor the owner gave one (section 2.1)
local SUPPORTED_API = 1   -- writes stop for another api_ver until it is accepted (DF11)
local READ_MS = 30000     -- a GET / that has not called back by then no longer blocks a follow (review m2)

discovery.FAILS_OFFLINE, discovery.AGE_TTLS, discovery.MAX_ROWS = FAILS_OFFLINE, AGE_TTLS, MAX_ROWS
discovery.SEARCH_MS = SEARCH_MS
discovery.START_MS, discovery.SLOW_MS, discovery.FOLLOW_MS, discovery.READ_MS = START_MS, SLOW_MS, FOLLOW_MS, READ_MS

-- The events (DF8, DF11, design section 6.3), as on_event's first argument.
discovery.EVENTS = {
	"address_changed",      -- { from, to, port }
	"identity_in_doubt",    -- { reason }
	"identity_confirmed",   -- { address }
	"same_thermostat",      -- { name }: another instance holds this MAC (DF7)
	"firmware_changed",     -- { from, to }
	"api_version_changed",  -- { from, to }
	"picked",               -- { mac, address, port }
}

local clean = mdns.clean

-- Cut first, so a long run of blanks costs nothing much.
local function trim(text)
	if type(text) ~= "string" then
		return nil
	end
	return (text:sub(1, 512):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function integer(value)
	local text = type(value) == "number" and tostring(value) or trim(value)
	if type(text) ~= "string" or #text > 5 or not text:find("^%d+$") then
		return nil
	end
	return tonumber(text)
end

local function port_of(value)
	local n = integer(value)
	if n and n >= 1 and n <= 65535 then
		return n
	end
	return nil
end

-- "00:53:D1": the last three bytes of a MAC, as the wall shows it (T3).
local function tail(mac)
	if type(mac) ~= "string" or #mac ~= 12 then
		return "??:??:??"
	end
	local up = mac:upper()
	return up:sub(7, 8) .. ":" .. up:sub(9, 10) .. ":" .. up:sub(11, 12)
end

discovery.tail = tail

-- discovery.thermostat(entry) -> record or nil: DF1's rule over one mdns.parse entry. The TXT must have brand,
-- model, api_ver and mac; mac must parse as six hex bytes (any case, any one separator); api_ver must be an integer;
-- brand and model are shown and never filtered on (T4). Every text is cleaned and cut (DF5).
function discovery.thermostat(entry)
	if type(entry) ~= "table" or type(entry.txt) ~= "table" then
		return nil
	end
	local txt = entry.txt
	if type(txt.brand) ~= "string" or type(txt.model) ~= "string" then
		return nil
	end
	local mac, api = mdns.mac12(txt.mac), integer(txt.api_ver)
	local port = port_of(entry.port)
	if not mac or not api or not port or not mdns.octets(entry.address) then
		return nil
	end
	return {
		mac = mac,
		name = clean(entry.instance or "", NAME_LEN),
		key = type(entry.key) == "string" and entry.key or tostring(entry.instance or ""):lower(), -- for goodbyes
		model = clean(txt.model, TEXT_LEN),
		brand = clean(txt.brand, TEXT_LEN),
		kind = type(txt.type) == "string" and clean(txt.type, TEXT_LEN) or nil,
		api_ver = api,
		firmware = type(txt.firmware) == "string" and clean(txt.firmware, TEXT_LEN) or nil,
		address = entry.address,
		port = port,
		ttl = tonumber(entry.ttl) or 120,
	}
end

-- Does GET /'s object say the same model (case aside) and api_ver as the record (DF2)? The keys `model` and
-- `api_ver` in GET / are assumed from DF2's wording (build notes, open point O1).
function discovery.matches(obj, model, api_ver)
	if type(obj) ~= "table" or type(model) ~= "string" then
		return false
	end
	local got = trim(type(obj.model) == "string" and obj.model or nil)
	return got ~= nil and got:lower() == trim(model):lower() and integer(obj.api_ver) == api_ver
end

local D = {}
D.__index = D

function discovery.new(opts)
	return setmetatable({
		o = opts or {},
		found = {},          -- mac12 -> record and seen_at (ms), goodbye_at
		pin = nil,           -- { mac, address, port, typed_port, anchor, model, api_ver, firmware, accepted_api }
		confirmed = nil,     -- the address whose last GET / matched (DF9)
		doubt = nil,         -- why identity is in doubt (DF9), or nil
		fails = 0,
		offline = false,
		api_changed = false,
		sibling = nil,       -- the other instance's name (DF7)
		poll_name = nil,     -- the name of the last good poll (DF9)
		note = nil,          -- the last address change, for the status (DF8)
		home_offline = false, -- the pinned MAC was announced at its address since the polls went offline (T7)
		reading = nil,       -- the GET / in flight: { token }
		token = 0,
		timers = {},
		follow_step = 0,
		elsewhere = nil,     -- the pinned MAC last announced away from the pin and not followed (m5, T14)
		need_poll = false,   -- after a move, no write before a good poll at the new address (m1)
		stopped = false,     -- after stop(), nothing is scheduled or asked (m6)
	}, D)
end

-- Options -----------------------------------------------------------------------------------------------------------

function D:call(name, ...)
	local fn = self.o[name]
	if type(fn) ~= "function" then
		return false, nil
	end
	local ok, result = pcall(fn, ...)
	if not ok then
		self:say("error", "Discovery: %s failed: %s", name, tostring(result))
	end
	return ok, result
end

function D:say(level, fmt, ...)
	local log = self.o.log
	local write = log and log[level]
	if type(write) == "function" then
		pcall(write, fmt, ...)
	end
end

function D:now()
	local fn = self.o.now
	local ok, ms = pcall(fn)
	if ok and type(ms) == "number" then
		return ms
	end
	return 0
end

function D:event(name, args)
	self:say("info", "Discovery: event %s", name)
	self:call("on_event", name, args or {})
end

function D:changed()
	self:call("on_change")
end

function D:schedule(slot, ms, fn)
	self:cancel(slot)
	if self.stopped then
		return
	end
	local ok, timer = self:call("timer", ms, function()
		self.timers[slot] = nil
		fn()
	end)
	if ok then
		self.timers[slot] = timer
	end
end

function D:cancel(slot)
	local timer = self.timers[slot]
	if timer ~= nil then
		pcall(function() timer:Cancel() end)
		self.timers[slot] = nil
	end
end

function D:ask(why)
	if self.stopped then
		return
	end
	local ok, sent = self:call("ask")
	self:say("debug", "Discovery: question (%s)%s", why, (ok and sent ~= false) and "" or " not sent")
end

-- The pin -----------------------------------------------------------------------------------------------------------

function D:save()
	local p = self.pin
	local copy = nil
	if p then
		copy = { mac = p.mac, address = p.address, port = p.port, typed_port = p.typed_port, anchor = p.anchor,
			model = p.model, api_ver = p.api_ver, firmware = p.firmware, accepted_api = p.accepted_api, typed = p.typed }
	end
	self:call("save", copy)
end

-- A kept pin, checked as if it came off the network (the store is the driver's, but cheap to check).
local function restore(t)
	if type(t) ~= "table" then
		return nil
	end
	local address = trim(t.address)
	if address == nil or #address > 253 then
		return nil
	end
	return {
		mac = mdns.mac12(t.mac),
		address = address,
		port = port_of(t.port) or HTTP_PORT,
		typed_port = port_of(t.typed_port),
		anchor = mdns.octets(t.anchor) and t.anchor or address,
		model = type(t.model) == "string" and clean(t.model, TEXT_LEN) or nil,
		api_ver = integer(t.api_ver),
		firmware = type(t.firmware) == "string" and clean(t.firmware, TEXT_LEN) or nil,
		accepted_api = integer(t.accepted_api),
		typed = t.typed == true or nil,
	}
end

function D:port()
	local p = self.pin
	return p and (p.typed_port or p.port) or nil
end

function D:target()
	local p = self.pin
	if not p or p.address == "" then
		return nil
	end
	return p.address, self:port()
end

function D:pin_mac()
	return self.pin and self.pin.mac or nil
end

-- Reads GET / at address:port and calls done(true) when it says model and api_ver, else done(false, why). One read
-- at a time; a newer one (or stop) makes the older one's answer void.
function D:confirm(address, port, model, api_ver, done)
	self.token = self.token + 1
	local token = self.token
	self.reading = { token = token, address = address, at = self:now() }
	local ok = self:call("identity", address, port, function(obj, err)
		if self.token ~= token then
			return
		end
		self.reading = nil
		if model == nil then -- a typed address without a pin: any GET / that names a model and api_ver
			local m = type(obj) == "table" and type(obj.model) == "string" and integer(obj.api_ver)
			done(m and true or false, m and nil or tostring(err or "no identity"), obj)
		elseif discovery.matches(obj, model, api_ver) then
			done(true, nil, obj)
		else
			done(false, obj and "a different model or API version" or tostring(err or "no answer"), obj)
		end
	end)
	if not ok then
		self.reading = nil
		done(false, "no identity read")
	end
end

-- Start -------------------------------------------------------------------------------------------------------------

function D:start()
	local _, kept = self:call("load")
	self.pin = restore(kept)
	self:schedule("slow", START_MS, function() self:slow() end)
	local p = self.pin
	if p then
		self:say("info", "Discovery: pinned %s at %s", tail(p.mac), p.address ~= "" and p.address or "(no address)")
		self:check_siblings()
		self:confirm_pinned("load")
	end
	self:changed()
end

function D:slow()
	self:ask("schedule")
	self:expire()
	self:changed()
	local waiting = not self.pin and self:count() == 0
	self:schedule("slow", waiting and SEARCH_MS or SLOW_MS, function() self:slow() end)
end

-- GET / at the pinned address, so that nothing is written before it matched (DF9).
function D:confirm_pinned(why)
	local p = self.pin
	if not p or p.address == "" then
		return
	end
	local address, port = p.address, self:port()
	self:confirm(address, port, p.model, p.api_ver, function(ok, reason, obj)
		if self.pin ~= p or p.address ~= address then
			return
		end
		if ok then
			self.confirmed = address
			if p.model == nil and type(obj) == "table" then
				p.model, p.api_ver = clean(obj.model, TEXT_LEN), integer(obj.api_ver)
				self:save()
			end
		else
			self.confirmed = nil
			self:say("warn", "Discovery: GET / at %s did not match (%s, %s): no writes there", address, why, reason)
		end
		self:changed()
	end)
end

-- DF7 ---------------------------------------------------------------------------------------------------------------

function D:check_siblings()
	local p = self.pin
	self.sibling = nil
	if not p or not p.mac then
		return
	end
	local ok, names = self:call("siblings", p.mac)
	if ok and type(names) == "table" and names[1] ~= nil then
		self.sibling = clean(names[1], NAME_LEN)
		self:say("warn", "Discovery: %s is also picked by %s: writes stop until Take Over", tail(p.mac), self.sibling)
		self:event("same_thermostat", { name = self.sibling })
	end
end

function D:take_over()
	if self.sibling then
		self:say("info", "Discovery: taken over from %s", self.sibling)
		self.sibling = nil
		self:changed()
	end
end

-- The list (DF1, T3, T9) --------------------------------------------------------------------------------------------

function D:expire()
	local now = self:now()
	local pinned = self:pin_mac()
	local e = self.elsewhere
	if e and (e.mac ~= pinned or now - math.min(e.seen_at, now) > AGE_TTLS * e.ttl * 1000) then
		self.elsewhere = nil
	end
	for mac, row in pairs(self.found) do
		if row.seen_at > now then
			row.seen_at = now -- the clock went back: age from now
		end
		if mac ~= pinned and now - row.seen_at > AGE_TTLS * row.ttl * 1000 then
			self.found[mac] = nil
			self:say("debug", "Discovery: %s aged out", tail(mac))
		end
	end
end

function D:count()
	local n = 0
	for _ in pairs(self.found) do
		n = n + 1
	end
	return n
end

function D:remember(rec)
	local row = self.found[rec.mac]
	if not row and rec.mac ~= self:pin_mac() and self:count() >= MAX_ROWS then
		self:expire()
		if self:count() >= MAX_ROWS then
			return nil -- full: the pinned row keeps its place (DF5)
		end
	end
	if row and row.name ~= rec.name then
		self:say("info", "Discovery: %s renamed \"%s\" to \"%s\"", tail(rec.mac), row.name, rec.name)
	end
	if not row then -- once per row: what the search found (#67)
		self:say("info", "Discovery: found %s \"%s\" (%s) at %s", tail(rec.mac), tostring(rec.name), tostring(rec.model),
			tostring(rec.address))
	end
	rec.seen_at, rec.goodbye_at = self:now(), nil
	self.found[rec.mac] = rec
	return rec
end

-- A goodbye names an instance, not a MAC: it removes the one unpinned row of that instance; when several rows carry
-- the same instance, none goes (they age out). The pinned row only notes it (T9).
function D:goodbye(key)
	local pinned = self:pin_mac()
	local match, count = nil, 0
	for mac, row in pairs(self.found) do
		if row.key == key then
			if mac == pinned then
				row.goodbye_at = self:now()
				self:say("info", "Discovery: the pinned thermostat %s said goodbye", tail(mac)) -- not offline (T9)
			else
				match, count = mac, count + 1
			end
		end
	end
	if count == 1 then
		self.found[match] = nil
	end
	if self.elsewhere and self.elsewhere.key == key then
		self.elsewhere = nil
	end
end

local function age_text(ms)
	local minutes = math.floor(ms / 60000)
	return minutes < 1 and "under a minute ago" or (minutes .. " min ago")
end

function D:row_text(row, apart)
	local text = string.format("%s (%s) %s %s", row.name ~= "" and row.name or "?", row.model, row.address, tail(row.mac))
	if apart then
		text = text .. " announced here, not followed"
	elseif row.mac == self:pin_mac() then
		local idle = self:now() - row.seen_at
		if row.goodbye_at or idle > AGE_TTLS * row.ttl * 1000 then
			local ok, at = self:call("stamp", row.seen_at)
			local when = (ok and type(at) == "string") and clean(at, TEXT_LEN) or age_text(idle)
			text = text .. " picked; not announced since " .. when
		else
			text = text .. " picked"
		end
	end
	return text
end

function D:rows()
	self:expire()
	local pinned = self:pin_mac()
	local list = {}
	for _, row in pairs(self.found) do
		list[#list + 1] = row
	end
	table.sort(list, function(a, b)
		if (a.mac == pinned) ~= (b.mac == pinned) then
			return a.mac == pinned
		end
		if a.name ~= b.name then
			return a.name < b.name
		end
		return a.mac < b.mac
	end)
	local texts = {}
	for i, row in ipairs(list) do
		texts[i] = self:row_text(row)
	end
	if self.elsewhere then
		texts[#texts + 1] = self:row_text(self.elsewhere, true)
	end
	return texts
end

-- Hearing (DF4, DF9, DF11) ------------------------------------------------------------------------------------------

function D:set_doubt(reason)
	if self.doubt == nil then
		self.doubt = reason
		self:say("warn", "Discovery: identity in doubt: %s; writes stop", reason)
		self:event("identity_in_doubt", { reason = reason })
		self:ask("doubt")
	end
end

function D:clear_doubt(address)
	if self.doubt ~= nil then
		self:say("info", "Discovery: identity confirmed at %s", address)
		self.doubt = nil
		self:event("identity_confirmed", { address = address })
	end
end

function D:heard(entries, gone)
	for _, entry in ipairs(type(entries) == "table" and entries or {}) do
		local rec = discovery.thermostat(entry)
		if rec then
			self:hear(rec)
		end
	end
	for _, key in ipairs(type(gone) == "table" and gone or {}) do
		if type(key) == "string" then
			self:goodbye(key)
		end
	end
	self:expire()
	self:changed()
end

-- The identity checks come before the list, so a full list cannot skip them (review M1).
function D:hear(rec)
	local p = self.pin
	if not p or p.address == "" or not p.mac then
		self:remember(rec) -- nothing pinned, polling stopped (DF6), or a typed address with no MAC to check
		return
	end
	-- A typed host name cannot be compared with an announced address: the DF9 address checks are skipped (M3);
	-- GET / at it and the name check still guard writes.
	local by_ip = mdns.octets(p.address) ~= nil
	if rec.mac ~= p.mac then
		if by_ip and rec.address == p.address then
			self:set_doubt(string.format("%s announced at %s", tail(rec.mac), rec.address)) -- T2
		end
		self:remember(rec)
		return
	end
	if not by_ip or (rec.address == p.address and (p.typed_port or rec.port == p.port)) then
		self:remember(rec)
		self:versions(rec)
		self.home_offline = self.offline
		if self.doubt and self.confirmed == p.address then
			self:clear_doubt(p.address)
		end
		return
	end
	-- Away from the pin: the pinned row stays as it was (m5); the sighting is listed apart for a new pick (T14).
	rec.seen_at = self:now()
	self.elsewhere = rec
	if not self.offline then
		-- Polls answer: identity in doubt, nothing moves (DF9; DF4 follows only offline, review B1).
		self:set_doubt(string.format("the picked thermostat announced at %s port %d", rec.address, rec.port))
	elseif p.typed then
		self:say("info", "Discovery: %s announced at %s; the typed address stays (DF6)", tail(p.mac), rec.address)
	else
		self:follow(rec)
	end
end

function D:versions(rec)
	local p = self.pin
	if rec.firmware and p.firmware ~= rec.firmware then
		if p.firmware then
			self:say("info", "Discovery: firmware %s -> %s", p.firmware, rec.firmware)
			self:event("firmware_changed", { from = p.firmware, to = rec.firmware })
		end
		p.firmware = rec.firmware
		self:save()
	end
	if p.api_ver ~= rec.api_ver then
		if p.api_ver then
			self:say("warn", "Discovery: API version %d -> %d", p.api_ver, rec.api_ver)
			self:event("api_version_changed", { from = p.api_ver, to = rec.api_ver })
		end
		p.api_ver = rec.api_ver
		self:save()
	end
end

-- DF4, DF5, T6, T14: the pinned MAC at another address or port. Followed inside the /24 of the address where it last
-- answered, to a private or link-local address, once GET / there says the record's model and api_ver.
function D:follow(rec)
	local p = self.pin
	if not mdns.private(rec.address) or not mdns.same_subnet(p.anchor, rec.address) then
		self:say("warn", "Discovery: %s announced at %s, outside %s's subnet: not followed (a new pick)",
			tail(p.mac), rec.address, p.anchor)
		return
	end
	local r, now = self.reading, self:now()
	if r and now >= r.at and now - r.at < READ_MS then
		return -- one read at a time; the next announcement or question tries again
	end
	local port = p.typed_port or rec.port
	self:confirm(rec.address, port, rec.model, rec.api_ver, function(ok, reason)
		if self.pin ~= p then
			return
		end
		if not ok then
			self:say("warn", "Discovery: GET / at %s did not confirm (%s): not followed", rec.address, reason)
			return
		end
		local was = p.address
		p.address, p.port, p.anchor = rec.address, rec.port, rec.address
		self.confirmed, self.fails, self.offline, self.api_changed = rec.address, 0, false, false
		self.doubt, self.need_poll, self.elsewhere = nil, true, nil
		self:remember(rec)
		self:versions(rec)
		self.note = string.format("address changed from %s to %s", was, rec.address)
		self:cancel("follow")
		self:say("info", "Discovery: %s", self.note)
		self:save()
		self:event("address_changed", { from = was, to = rec.address, port = port })
		self:call("on_moved", rec.address, port, was)
		self:changed()
	end)
end

-- Polls (DF4, DF9, DF11, T14) ---------------------------------------------------------------------------------------

function D:poll_result(ok, info)
	if ok then
		local name = type(info) == "table" and type(info.name) == "string" and clean(info.name, NAME_LEN) or nil
		if self.offline then
			self:say("info", "Discovery: the thermostat answers again")
		end
		self.fails, self.offline, self.api_changed = 0, false, false
		self:cancel("follow")
		if name and self.poll_name and name ~= self.poll_name then
			self:set_doubt(string.format("the name changed from \"%s\" to \"%s\"", self.poll_name, name))
		end
		self.poll_name = name or self.poll_name
		self.need_poll = false
	else
		self.fails = self.fails + 1
		if info == "api_changed" then
			self.api_changed = true
			self.fails = math.max(self.fails, FAILS_OFFLINE) -- handled as offline (DF11)
		end
		if self.fails >= FAILS_OFFLINE and not self.offline then
			self.offline, self.home_offline = true, false
			self:say("warn", "Discovery: offline after %d failed polls; looking for it on the network", self.fails)
			self.follow_step = 0
			self:follow_tick()
		end
	end
	self:changed()
end

function D:follow_tick()
	if not self.offline or not self:target() then
		return
	end
	self:ask("follow")
	self.follow_step = math.min(self.follow_step + 1, #FOLLOW_MS)
	self:schedule("follow", FOLLOW_MS[self.follow_step], function() self:follow_tick() end)
end

-- A pick (DF2, DF7, DF10) -------------------------------------------------------------------------------------------

function D:find_row(choice)
	local mac = mdns.mac12(choice)
	if mac then
		return self.found[mac]
	end
	if type(choice) ~= "string" then
		return nil
	end
	if self.elsewhere and self:row_text(self.elsewhere, true) == choice then
		return self.elsewhere -- the pinned MAC where it is announced now (T14)
	end
	-- The row as shown; else, when it was renamed since, the one row with that MAC tail (T3).
	local by_tail, count = nil, 0
	for _, row in pairs(self.found) do
		if self:row_text(row) == choice then
			return row
		end
		if choice:find(" " .. tail(row.mac), 1, true) then
			by_tail, count = row, count + 1
		end
	end
	return count == 1 and by_tail or nil
end

function D:pick(choice, done)
	done = type(done) == "function" and done or function() end
	local row = self:find_row(choice)
	if not row then
		return done(false, "not in Found Thermostats")
	end
	local old = self.pin
	local port = (old and old.typed_port) or row.port
	self:confirm(row.address, port, row.model, row.api_ver, function(ok, reason)
		if not ok then
			self:say("warn", "Discovery: the pick of %s at %s did not confirm: %s", tail(row.mac), row.address, reason)
			return done(false, reason)
		end
		local same = old ~= nil and old.mac == row.mac
		if old and not same then
			self:say("info", "Discovery: a different thermostat picked: the engine starts clean (DF10)")
			self:call("on_reset", "new thermostat")
		end
		self.pin = {
			mac = row.mac, address = row.address, port = row.port, typed_port = old and old.typed_port,
			anchor = row.address, model = row.model, api_ver = row.api_ver, firmware = row.firmware,
			accepted_api = same and old.accepted_api or nil,
		}
		self.confirmed, self.doubt, self.fails, self.offline, self.api_changed = row.address, nil, 0, false, false
		self.poll_name, self.note, self.need_poll, self.elsewhere = nil, nil, false, nil
		self.found[row.mac] = row
		self:cancel("follow")
		self:save()
		self:check_siblings()
		self:say("info", "Discovery: picked %s at %s port %d", tail(row.mac), row.address, port)
		self:event("picked", { mac = row.mac, address = row.address, port = port })
		self:changed()
		done(true)
	end)
end

-- Typed (DF6) -------------------------------------------------------------------------------------------------------

function D:typed(address, port)
	address = trim(type(address) == "string" and address or "") or ""
	local p = self.pin
	local typed_port = port_of(port)
	if address == "" then
		if p then
			p.address, p.typed_port = "", typed_port
			self.confirmed, self.doubt = nil, nil
			self:cancel("follow")
			self:say("info", "Discovery: no address: polling and following stopped")
			self:save()
			self:changed()
		end
		return
	end
	if #address > 253 or address:find("[%s,]") then
		self:say("warn", "Discovery: \"%s\" is not an address", clean(address, NAME_LEN))
		return
	end
	if p and p.address == address and p.typed_port == typed_port then
		return
	end
	if not p then
		p = { port = HTTP_PORT }
		self.pin = p
	end
	p.address, p.typed_port, p.anchor, p.typed = address, typed_port, address, true
	self.need_poll = false
	self.confirmed, self.doubt, self.fails, self.offline, self.poll_name = nil, nil, 0, false, nil
	self:cancel("follow")
	self:say("info", "Discovery: address typed: %s", address)
	self:save()
	self:confirm_pinned("typed")
	self:changed()
end

-- DF11 --------------------------------------------------------------------------------------------------------------

function D:accept_api(version)
	local p = self.pin
	local v = integer(version)
	if p and v and v == p.api_ver then
		p.accepted_api = v
		self:say("info", "Discovery: API version %d accepted", v)
		self:save()
		self:changed()
		return true
	end
	return false
end

-- What it says ------------------------------------------------------------------------------------------------------

function D:writes_allowed()
	local p = self.pin
	if not p or p.address == "" then
		return false, "no thermostat"
	elseif self.sibling then
		return false, "same thermostat as " .. self.sibling .. ": Take Over to write"
	elseif self.doubt then
		return false, "identity in doubt: " .. self.doubt
	elseif self.api_changed then
		return false, "API changed"
	elseif self.offline then
		return false, "offline"
	elseif self.confirmed ~= p.address then
		return false, "not confirmed at " .. p.address
	elseif self.need_poll then
		return false, "waiting for a poll at " .. p.address
	elseif p.api_ver and p.api_ver ~= SUPPORTED_API and p.accepted_api ~= p.api_ver then
		return false, string.format("API version %d: writes stop until it is accepted", p.api_ver)
	end
	return true, nil
end

function D:status()
	local p = self.pin
	if not p then
		local n = self:count()
		if n == 0 then
			return "no thermostat picked: none found on the network yet"
		end
		return string.format("no thermostat picked: %d found, choose one in Found Thermostats", n)
	elseif p.address == "" then
		return "no address: polling and following stopped"
	end
	if self.offline and not self.api_changed then
		-- T7: announced at its address since the polls went offline.
		if self.home_offline then
			return "on the network, Local API not answering: Settings > Wi-Fi > Local API"
		end
		return "offline: looking for it on the network"
	end
	local ok, why = self:writes_allowed()
	if not ok and not (self.need_poll and why == "waiting for a poll at " .. p.address and self.note) then
		return why
	end
	return self.note or "online" -- DF8: an address change shows until something more pressing
end

function D:info()
	local p = self.pin or {}
	local row = p.mac and self.found[p.mac]
	return {
		mac = p.mac,
		model = p.model,
		firmware = p.firmware,
		api_ver = p.api_ver,
		name = row and row.name or self.poll_name,
	}
end

function D:stop()
	self.stopped = true
	self.token = self.token + 1
	self.reading = nil
	for slot in pairs(self.timers) do
		self:cancel(slot)
	end
end

return discovery
