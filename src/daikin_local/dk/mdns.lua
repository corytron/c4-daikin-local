-- Daikin One Local Thermostat (community): the multicast DNS side of finding thermostats (docs/design.md section 3.1,
-- DF1, DF4, DF5).
-- Copyright 2026 Cory Fair. Licensed under the Apache License, Version 2.0.
--
-- Ported from corytron/c4-modernforms-driver@8291e80 src/modernforms_fan/fan/discovery.lua (the question, the
-- bounded reader, the address rules and the window's budgets) and that driver's driver.lua (the binding: one dynamic
-- network connection to 224.0.0.251:5353; its type is not the fan driver's, see the binding below). What changed:
-- the service is `_http._tcp.local`; the TXT keys
-- kept are the thermostat's six (design section 2.1); any SRV port is taken (T6: 80 or 8081); record lifetimes and
-- goodbyes (TTL 0) are read (T9); and the binding stays open between questions, because DF9 checks every
-- announcement heard, not only the answers to the driver's own question. The budgets are spent per slice of time
-- (SLICE_MS) instead of per question window.
--
-- Three parts:
--
--   * mdns.query() and mdns.parse(datagram): the one question and the reader of answers. Pure, over byte strings.
--     parse reads datagrams anyone on the LAN may send, so every read is bounds checked and nothing in it raises.
--   * mdns.mac12, mdns.octets, mdns.private, mdns.same_subnet: the spellings and address rules the follow uses.
--   * mdns.socket(binding, c4) and mdns.listener(opts): the binding (the only Director calls in this file:
--     C4:CreateNetworkConnection, C4:NetConnect, C4:SendToNetwork, C4:NetDisconnect, as the fan driver makes them)
--     and the listener that owns it: asks the question (twice, REPEAT_MS apart), parses what arrives within the
--     slice's budgets and hands the thermostats heard to on_heard. Answers of the pinned MAC keep places of their own
--     in every slice (MAX_PINNED), so other answers, forged or not, never crowd it out (DF5).

local mdns = {}

local SERVICE = { "_http", "_tcp", "local" } -- what the thermostat announces (design section 2.1)
-- The TXT keys kept, the thermostat's six (section 2.1); every other key is dropped while reading.
local TXT_KEYS = { model = true, brand = true, type = true, mac = true, api_ver = true, firmware = true }

local TYPE_A, TYPE_PTR, TYPE_TXT, TYPE_SRV = 1, 12, 16, 33
local CLASS_IN = 1

local GROUP, PORT = "224.0.0.251", 5353 -- where mDNS questions go and answers come from (RFC 6762)

local MAX_HOPS = 16         -- compression pointers followed in one name
local MAX_NAME = 255        -- octets of a name on the wire (RFC 1035 section 2.3.4)
local MAX_DATAGRAM = 9000   -- the largest multicast DNS message (RFC 6762 section 17)
local MAX_RECORDS = 64      -- resource records read from one datagram, its sections together
local MAX_NAME_OCTETS = 2048 -- octets of names read from one datagram, a pointer hop counting 2
local MAX_VALUE = 64        -- octets kept of one TXT value; a MAC is 17, a firmware 5 to 10 (section 2.1)
local MAX_INSTANCE = 63     -- octets kept of an instance label (its wire limit, RFC 1035)
local MAX_GONE = 16         -- goodbyes read from one datagram
local MIN_TTL, MAX_TTL = 1, 4500 -- a record lifetime is held to this (RFC 6762 section 10 suggests 120 and 4500), so
                                 -- a forged lifetime cannot keep a row for days (DF5)

-- The listener's budgets (DF5), spent per slice of SLICE_MS and renewed at the next slice.
local SLICE_MS = 10000
local SLICE_DATAGRAMS = 128 -- datagrams parsed in one slice
local SLICE_BYTES = 131072  -- bytes parsed in one slice
local SLICE_PARSE_MS = 250  -- now() spent parsing in one slice
local MAX_FOUND = 32        -- thermostat answers of other MACs handed on in one slice
local MAX_PINNED = 4        -- answers of the pinned MAC handed on in one slice, beside those
-- Past the slice's budgets, a datagram whose bytes hold the pinned MAC (in one of mac12's spellings, any case) is
-- still parsed, up to PINNED_DATAGRAMS a slice, so a flood cannot hide the pinned thermostat (DF5, review M2). The
-- search for the MAC is bounded too: SCAN_BYTES a slice, past which the flood is dropped unread.
local PINNED_DATAGRAMS = 8
local SCAN_BYTES = 2097152
local REPEAT_MS = 1000      -- the question goes out a second time this long after the first
local ASK_FLOOR_MS = 5000   -- no question sooner than this after the last one

mdns.GROUP, mdns.PORT, mdns.SERVICE = GROUP, PORT, "_http._tcp.local"
mdns.MAX_HOPS, mdns.MAX_DATAGRAM, mdns.MAX_RECORDS, mdns.MAX_NAME_OCTETS = MAX_HOPS, MAX_DATAGRAM, MAX_RECORDS,
	MAX_NAME_OCTETS
mdns.MAX_VALUE, mdns.MAX_GONE, mdns.MIN_TTL, mdns.MAX_TTL = MAX_VALUE, MAX_GONE, MIN_TTL, MAX_TTL
mdns.SLICE_MS, mdns.SLICE_DATAGRAMS, mdns.SLICE_BYTES, mdns.SLICE_PARSE_MS = SLICE_MS, SLICE_DATAGRAMS, SLICE_BYTES,
	SLICE_PARSE_MS
mdns.MAX_FOUND, mdns.MAX_PINNED, mdns.REPEAT_MS, mdns.ASK_FLOOR_MS = MAX_FOUND, MAX_PINNED, REPEAT_MS, ASK_FLOOR_MS
mdns.PINNED_DATAGRAMS, mdns.SCAN_BYTES = PINNED_DATAGRAMS, SCAN_BYTES

-- The question ---------------------------------------------------------------------------------------------------

local function u16_bytes(n)
	return string.char(math.floor(n / 256) % 256, n % 256)
end

-- Id 0 and no flags (RFC 6762 section 18.1), one question: PTR of the service, class IN, multicast answers ("QM").
local function build_query()
	local parts = { u16_bytes(0), u16_bytes(0), u16_bytes(1), u16_bytes(0), u16_bytes(0), u16_bytes(0) }
	for _, label in ipairs(SERVICE) do
		parts[#parts + 1] = string.char(#label) .. label
	end
	parts[#parts + 1] = "\0"
	parts[#parts + 1] = u16_bytes(TYPE_PTR)
	parts[#parts + 1] = u16_bytes(CLASS_IN)
	return table.concat(parts)
end

local QUERY = build_query()

-- The service's first label as it stands on the wire, in lower case: what every answer about it contains. Only
-- the first: the labels after it may be a pointer to an earlier spelling of `_tcp.local` in the same datagram.
local SERVICE_BYTES = string.char(#SERVICE[1]) .. SERVICE[1]

function mdns.query()
	return QUERY
end

-- Reading a datagram ---------------------------------------------------------------------------------------------
-- Positions are 1-based string positions (a wire offset plus one). Past the end, reads give nil; none raises.

local function u16(s, i)
	local a, b = s:byte(i, i + 1)
	if not b then
		return nil
	end
	return a * 256 + b
end

-- Where the name at pos ends in the record stream; pointers are not followed (RFC 1035 4.1.4).
local function skip_name(s, pos)
	while true do
		local b = s:byte(pos)
		if not b then
			return nil
		elseif b == 0 then
			return pos + 1
		elseif b >= 192 then
			return s:byte(pos + 1) and pos + 2 or nil
		elseif b >= 64 then
			return nil -- 01 and 10 are reserved label types
		end
		pos = pos + 1 + b
	end
end

-- The name at pos as its labels, and where the stream goes on; nil and a reason for anything that is not a name
-- (short, long, a reserved label, a pointer into the header or past the end, more than MAX_HOPS pointers). Every
-- label takes its octets from budget.octets and every hop 2; with none left the reading of the datagram stops.
local function read_name(s, pos, budget)
	local labels, count, total = {}, 0, 1
	local resume, hops = nil, 0
	local size = #s
	while true do
		if budget.octets <= 0 then
			budget.left = 0
			return nil, "budget"
		end
		local b = s:byte(pos)
		if not b then
			return nil, "short"
		elseif b == 0 then
			budget.octets = budget.octets - 1
			return labels, resume or (pos + 1)
		elseif b < 64 then
			if pos + b > size then
				return nil, "short"
			end
			total = total + b + 1
			if total > MAX_NAME then
				return nil, "long"
			end
			budget.octets = budget.octets - (b + 1)
			count = count + 1
			labels[count] = s:sub(pos + 1, pos + b)
			pos = pos + b + 1
		elseif b >= 192 then
			local low = s:byte(pos + 1)
			if not low then
				return nil, "short"
			end
			budget.octets = budget.octets - 2
			hops = hops + 1
			if hops > MAX_HOPS then
				return nil, "loop"
			end
			resume = resume or (pos + 2)
			local target = (b - 192) * 256 + low
			if target < 12 or target >= size then
				return nil, "pointer"
			end
			pos = target + 1
		else
			return nil, "label"
		end
	end
end

-- A name compares without regard to case and by its labels: each label is length-prefixed in the key.
local function key_of(labels)
	local parts = {}
	for i, label in ipairs(labels) do
		parts[i] = string.char(#label) .. label:lower()
	end
	return table.concat(parts)
end

-- "<instance>._http._tcp.local": one instance label, then the service (RFC 6763 section 4.1).
local function is_instance(labels)
	if #labels ~= #SERVICE + 1 then
		return false
	end
	for i, part in ipairs(SERVICE) do
		if labels[i + 1]:lower() ~= part then
			return false
		end
	end
	return true
end

-- The service's own name (the owner of its PTR records).
local function is_service(labels)
	if #labels ~= #SERVICE then
		return false
	end
	for i, part in ipairs(SERVICE) do
		if labels[i]:lower() ~= part then
			return false
		end
	end
	return true
end

-- A TXT record's strings as attributes (RFC 6763 section 6), only the keys of TXT_KEYS, the first of a key wins,
-- each value cut to MAX_VALUE octets. nil when a string runs past the record's data (first..last inclusive).
local function read_txt(s, first, last)
	local attrs = {}
	local pos = first
	while pos <= last do
		local length = s:byte(pos)
		if pos + length > last then
			return nil
		end
		local text = s:sub(pos + 1, pos + length)
		pos = pos + 1 + length
		local eq = text:find("=", 1, true)
		local key = (eq and text:sub(1, eq - 1) or text):lower()
		if TXT_KEYS[key] and attrs[key] == nil then
			attrs[key] = eq and text:sub(eq + 1, eq + MAX_VALUE) or true
		end
	end
	return attrs
end

-- Walks `count` records from pos and hands each to visit(type, class, ttl, name_at, first, last). The cache-flush
-- bit of the class is cut off. Each record takes one of budget.left. Returns the position after them, or nil and why.
local function walk(s, pos, count, visit, budget)
	for _ = 1, count do
		if budget.left <= 0 then
			return nil, "records"
		end
		budget.left = budget.left - 1
		local after = skip_name(s, pos)
		if not after then
			return nil, "name"
		end
		local t1, t2, c1, c2, l1, l2, l3, l4, d1, d2 = s:byte(after, after + 9)
		if not d2 then
			return nil, "short"
		end
		local first = after + 10
		local last = first + d1 * 256 + d2 - 1
		if last > #s then
			return nil, "short"
		end
		if visit then
			local ttl = ((l1 * 256 + l2) * 256 + l3) * 256 + l4
			visit(t1 * 256 + t2, (c1 * 256 + c2) % 32768, ttl, pos, first, last)
		end
		pos = last + 1
	end
	return pos
end

-- Linear: "^%s*(.-)%s*$" rescans a long run of inner blanks at every step.
local function trim(text)
	local first = text:find("%S")
	if not first then
		return ""
	end
	local last = #text
	while last > first and text:find("^%s", last) do
		last = last - 1
	end
	return text:sub(first, last)
end

-- mdns.mac12(text) -> 12 lower-case hex digits, or nil: six hex bytes in any case, as 12 digits or six pairs joined
-- by one and the same ":" or "-" (T4). Anything longer than 64 characters is refused before the trim.
local function mac12(text)
	if type(text) ~= "string" or #text > 64 then
		return nil
	end
	local mac = trim(text)
	if mac:find("^%x%x%x%x%x%x%x%x%x%x%x%x$") then
		return mac:lower()
	end
	local a, _, b, c, d, e, f = mac:match("^(%x%x)([:%-])(%x%x)%2(%x%x)%2(%x%x)%2(%x%x)%2(%x%x)$")
	if not a then
		return nil
	end
	return (a .. b .. c .. d .. e .. f):lower()
end

mdns.mac12 = mac12

-- Printable ASCII without the comma, cut to `limit` (a DYNAMIC_LIST item holds no comma): DF5.
local function clean(text, limit)
	text = tostring(text):sub(1, limit)
	text = text:gsub("[^\32-\43\45-\126]", "?")
	return text
end

mdns.clean = clean

-- Unspecified, loopback, multicast and reserved addresses are no thermostat's.
local function ipv4(a, b, c, d)
	if a == 0 or a == 127 or a >= 224 then
		return nil
	end
	return string.format("%d.%d.%d.%d", a, b, c, d)
end

local function ttl_of(ttl)
	if ttl < MIN_TTL then
		return MIN_TTL
	elseif ttl > MAX_TTL then
		return MAX_TTL
	end
	return ttl
end

-- One thermostat is a TXT record, the SRV record of the same instance and the A record of the SRV's target, all in
-- one datagram (the fan driver's measured layout; P13 says whether this thermostat's answers keep it). A record with
-- TTL 0 is a goodbye (RFC 6762 section 10.1): a PTR of the service names the instance withdrawn, as does the owner of
-- a TXT or SRV record.
local function parse_datagram(datagram)
	local found, gone = {}, {}
	if type(datagram) ~= "string" then
		return found, "type", gone
	end
	local size = #datagram
	if size < 12 then
		return found, "short", gone
	elseif size > MAX_DATAGRAM then
		return found, "large", gone
	end
	local flags = u16(datagram, 3)
	if flags < 32768 then
		return found, "query", gone
	elseif math.floor(flags / 2048) % 16 ~= 0 then
		return found, "opcode", gone
	elseif flags % 16 ~= 0 then
		return found, "rcode", gone
	end

	local budget = { left = MAX_RECORDS, octets = MAX_NAME_OCTETS }
	local txts, srvs, addrs, gone_seen = {}, {}, {}, {}
	local function goodbye(labels)
		local key = labels[1]:lower()
		if #gone < MAX_GONE and not gone_seen[key] then
			gone_seen[key] = true
			gone[#gone + 1] = key
		end
	end
	local function visit(rtype, class, ttl, name_at, first, last)
		if class ~= CLASS_IN or (rtype ~= TYPE_TXT and rtype ~= TYPE_SRV and rtype ~= TYPE_A and rtype ~= TYPE_PTR) then
			return
		end
		if rtype == TYPE_PTR and ttl ~= 0 then
			return -- a PTR adds nothing the SRV and TXT records do not say, unless it withdraws them
		end
		local labels = read_name(datagram, name_at, budget)
		if not labels then
			return
		end
		local key = key_of(labels)
		if rtype == TYPE_PTR then
			local target = is_service(labels) and read_name(datagram, first, budget)
			if target and is_instance(target) then
				goodbye(target)
			end
		elseif rtype == TYPE_A then
			if ttl ~= 0 and last - first == 3 and not addrs[key] then
				addrs[key] = ipv4(datagram:byte(first, last))
			end
		elseif not is_instance(labels) then
			return
		elseif ttl == 0 then
			goodbye(labels)
		elseif rtype == TYPE_SRV then
			local target, after = nil, nil
			if last - first >= 6 then
				target, after = read_name(datagram, first + 6, budget)
			end
			if target and after <= last + 1 and not srvs[key] then
				srvs[key] = { port = u16(datagram, first + 4), host = key_of(target), ttl = ttl_of(ttl) }
			end
		else
			local attrs = read_txt(datagram, first, last)
			if attrs then
				txts[#txts + 1] = { key = key, instance = labels[1], attrs = attrs, ttl = ttl_of(ttl) }
			end
		end
	end

	local pos, why = 13, nil
	for _ = 1, u16(datagram, 5) do
		local after = skip_name(datagram, pos)
		if not after or after + 3 > size then
			pos, why = nil, "malformed"
			break
		end
		pos = after + 4
	end
	if pos then
		pos, why = walk(datagram, pos, u16(datagram, 7), visit, budget)
	end
	if pos then
		pos, why = walk(datagram, pos, u16(datagram, 9), nil, budget)
	end
	if pos then
		local _
		_, why = walk(datagram, pos, u16(datagram, 11), visit, budget)
	end

	local seen = {}
	for _, txt in ipairs(txts) do
		local srv = srvs[txt.key]
		local address = srv and addrs[srv.host]
		if address and srv.port > 0 and not seen[txt.key] then
			seen[txt.key] = true
			found[#found + 1] = {
				instance = clean(txt.instance, MAX_INSTANCE),
				key = txt.instance:lower(), -- as a goodbye names it
				address = address,
				port = srv.port,
				ttl = math.min(srv.ttl, txt.ttl),
				txt = txt.attrs,
			}
		end
	end
	return found, why, gone
end

-- mdns.parse(datagram) -> list, why, gone. list: every `_http._tcp` instance the datagram describes completely, in
-- the order of their TXT records: { instance (cleaned, at most 63), key (the label in lower case, not cleaned: what a
-- goodbye names), address, port, ttl (seconds, MIN_TTL..MAX_TTL),
-- txt = { model, brand, type, mac, api_ver, firmware: raw strings of at most MAX_VALUE octets, or true for a key
-- without "=" } }. Which of them are thermostats is the caller's rule (DF1). why: nil for a well-formed response, or
-- "type", "short", "large", "query", "opcode", "rcode", "name", "malformed", "records", "error". gone: the instance
-- keys (the instance label in lower case, not cleaned) a goodbye withdrew, at most MAX_GONE. Never raises.
function mdns.parse(datagram)
	local ok, found, why, gone = pcall(parse_datagram, datagram)
	if not ok then
		return {}, "error", {}
	end
	return found, why, gone
end

-- Addresses --------------------------------------------------------------------------------------------------------

-- The four numbers of a dotted quad, decimal 0 to 255 without a leading zero; nil for anything else.
local function octets(text)
	if type(text) ~= "string" then
		return nil
	end
	local parts = { text:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$") }
	if #parts ~= 4 then
		return nil
	end
	for i, part in ipairs(parts) do
		if #part > 3 or (#part > 1 and part:sub(1, 1) == "0") or tonumber(part) > 255 then
			return nil
		end
		parts[i] = tonumber(part)
	end
	return parts
end

mdns.octets = octets

-- RFC 1918's private blocks and the link-local block: the only addresses a follow reads (DF5; the fan driver's F4).
function mdns.private(address)
	local o = octets(address)
	if not o then
		return false
	end
	local a, b = o[1], o[2]
	return a == 10 or (a == 172 and b >= 16 and b <= 31) or (a == 192 and b == 168) or (a == 169 and b == 254)
end

-- The same /24, or both link-local (DF5; no documented API gives a driver the LAN's netmask).
function mdns.same_subnet(a, b)
	local x, y = octets(a), octets(b)
	if not x or not y then
		return false
	end
	if x[1] == 169 and x[2] == 254 then
		return y[1] == 169 and y[2] == 254
	end
	return x[1] == y[1] and x[2] == y[2] and x[3] == y[3]
end

-- The binding ------------------------------------------------------------------------------------------------------

-- mdns.socket(binding, c4) -> { open, send, close } for mdns.listener: a dynamic network connection to the mDNS
-- group, created at every open (a create over a binding kept from the last run or the last open is allowed: Director
-- answers it with a binding removed and the connection ONLINE), connected UDP on 5353 with MIRROR_UDP_PORT, so the
-- socket's own port is 5353 too (API 32_serial_network_device/_25-NetPortOptions.md, _23-NetConnect.md). c4 defaults
-- to the global C4. Each function answers true or false, never raises.
--
-- Why this type [verified: hardware, OS 3.4.2, the probe of dk/devcmds.lua, 2026-12-20, #67]. The thermostat
-- answers every question by multicast to 224.0.0.251:5353 and never to the asking port, whether the question comes
-- from 5353 or from another port. On the controller:
--   MULTICAST, and UDP without the option: a socket on a port of its own. It hears the devices that answer a
--     question directly (four on that network) and never the thermostat. MULTICAST with the option is the same.
--   UDP with MIRROR_UDP_PORT: hears the group's traffic on 5353, the thermostat's answer 30 to 60 ms after the
--     question. Director holds 5353 too (C4:PortInUse says so) and shares it.
--   A UDP server on 5353 (C4:CreateServer) hears the same and names the sender; not used, one socket is enough.
-- The price: every mDNS datagram on the network reaches ReceivedFromNetwork, ten to sixty a second on that network.
-- A datagram that is no answer about the service costs a length check, one byte and one search (Listener:received),
-- and nothing in the core (dk/app_start.lua, mdns_datagram); the budgets per slice bound the rest.
function mdns.socket(binding, c4)
	local function director()
		return c4 or C4
	end
	return {
		open = function()
			local ok = pcall(function()
				local d = director()
				pcall(d.CreateNetworkConnection, d, binding, GROUP)
				d:NetPortOptions(binding, PORT, "UDP", { MIRROR_UDP_PORT = true })
				d:NetConnect(binding, PORT, "UDP")
			end)
			return ok
		end,
		send = function(bytes)
			local d = director()
			return (pcall(d.SendToNetwork, d, binding, PORT, bytes))
		end,
		close = function()
			local d = director()
			return (pcall(d.NetDisconnect, d, binding, PORT))
		end,
	}
end

-- The listener -----------------------------------------------------------------------------------------------------

local Listener = {}
Listener.__index = Listener

-- mdns.listener(opts): open(), send(bytes), close() (mdns.socket), timer(ms, fn) -> object with :Cancel()
-- (C4:SetTimer), now() -> ms, pin() -> the pinned MAC in any spelling or nil, accept(entry) -> bool (DF1's rule;
-- only accepted entries take places and reach on_heard), on_heard(entries, gone) and log (common.log). Every option
-- is called through pcall; a missing one lands on a refusal. Nothing raises from here.
function mdns.listener(opts)
	opts = opts or {}
	return setmetatable({
		opts = opts,
		is_open = false,
		state = nil,     -- what Director last said of the connection: "ONLINE", "OFFLINE" or nothing yet
		heard = 0,       -- datagrams of others since the last question
		asked_at = nil,
		again = nil,
		slice = nil,
		tally = { answer = 0, other = 0, query = 0, unparsed = 0, dropped = 0 },
	}, Listener)
end

function Listener:say(level, fmt, ...)
	local log = self.opts.log
	local write = log and log[level]
	if type(write) == "function" then
		pcall(write, fmt, ...)
	end
end

function Listener:call(name, ...)
	local fn = self.opts[name]
	if type(fn) ~= "function" then
		return false, nil
	end
	local ok, result = pcall(fn, ...)
	return ok, result
end

function Listener:clock()
	local ok, ms = self:call("now")
	if ok and type(ms) == "number" then
		return ms
	end
	return nil
end

-- status(state): OnConnectionStatusChanged for the discovery binding. Kept only: the next question acts on it.
function Listener:status(state)
	self.state = tostring(state)
end

-- Why the open binding is not to be trusted, or nil (#127). An open that Director could not make raises nothing and
-- used to be believed for the life of the driver: a new device whose first open failed (another socket held port
-- 5353) never heard a thermostat again. So the binding is deaf when Director says it is not online, or when not one
-- datagram of anybody came since the last question: on 5353 the thermostat's own answer is among them.
function Listener:deaf()
	if not self.is_open or self.asked_at == nil then
		return nil
	elseif self.state ~= nil and self.state ~= "ONLINE" then
		return "it is " .. self.state
	elseif self.heard == 0 then
		return "nothing heard since the last question"
	end
	return nil
end

-- open() -> bool: connects the binding unless it is open already. It stays open until stop(), or until ask() finds
-- it deaf.
function Listener:open()
	if self.is_open then
		return true
	end
	local ok, result = self:call("open")
	self.is_open = ok and result ~= false
	if not self.is_open then
		self:say("debug", "mDNS: the binding did not open")
	end
	return self.is_open
end

function Listener:send_query()
	local ok, result = self:call("send", QUERY)
	if not (ok and result ~= false) then
		self:say("debug", "mDNS: the question was not sent")
		return false
	end
	return true
end

-- ask() -> bool, why: the question now and again REPEAT_MS later (a controller may drop the first while the binding
-- comes up). Refused ("floor") sooner than ASK_FLOOR_MS after the last ask, "open" when the binding will not open,
-- "send" when the first send failed.
function Listener:ask()
	if self.stopped then
		return false, "stopped"
	end
	local now = self:clock()
	if now and self.asked_at and now >= self.asked_at and now - self.asked_at < ASK_FLOOR_MS then
		return false, "floor"
	end
	local why = self:deaf()
	if why then
		self:say("debug", "mDNS: opening the connection again: %s", why)
		self:call("close")
		self.is_open, self.state = false, nil
	end
	if not self:open() then
		return false, "open"
	end
	self.asked_at, self.heard = now, 0
	local sent = self:send_query()
	if self.again == nil then
		local ok, timer = self:call("timer", REPEAT_MS, function()
			self.again = nil
			if self.is_open then
				self:send_query()
			end
		end)
		if ok then
			self.again = timer
		end
	end
	if not sent then
		return false, "send"
	end
	return true
end

-- The slice of now, renewed once SLICE_MS have passed (or the clock went back, or there is none).
function Listener:current_slice()
	local now = self:clock()
	local s = self.slice
	if s == nil or now == nil or s.start == nil or now < s.start or now - s.start >= SLICE_MS then
		s = { start = now, parsed = 0, bytes = 0, spent = 0, own = 0, other = 0, exhausted = nil, pinned = 0, scanned = 0 }
		self.slice = s
	end
	return s
end

local function spent(s, size)
	if s.exhausted then
		return s.exhausted
	elseif s.parsed >= SLICE_DATAGRAMS then
		return "datagrams"
	elseif s.bytes + size > SLICE_BYTES then
		return "bytes"
	elseif s.spent >= SLICE_PARSE_MS then
		return "time"
	end
	return nil
end

-- received(binding, port, data, from): ReceivedFromNetwork for the discovery binding. Our own question echoed back,
-- what is not DNS and, unread, every datagram after the slice's budget ran out are dropped. Returns what it made of
-- the datagram: "closed", "query", "dropped", "answer", "other" or "unparsed". The slice's budgets are spent only
-- on answers that name the service.
function Listener:received(_binding, _port, data, _from)
	if not self.is_open then
		return "closed"
	end
	local tally = self.tally
	if data == QUERY then
		tally.query = tally.query + 1
		return "query"
	end
	self.heard, self.state = self.heard + 1, "ONLINE" -- somebody else's datagram: the binding works (#127)
	local size = type(data) == "string" and #data or 0
	if size < 12 or size > MAX_DATAGRAM then
		tally.unparsed = tally.unparsed + 1 -- no DNS header, or larger than an mDNS message: unread, no budget
		return "unparsed"
	end
	-- Before any budget (#67): on port 5353 every mDNS datagram of the network arrives, in bursts of dozens a
	-- second, and nearly all of it is other devices' questions and answers about other services. A question (the
	-- response bit clear) and an answer that never spells the service's first label are told apart without parsing
	-- and cost no budget; a name is compressed only against an earlier spelling in the same datagram, so an answer
	-- about the service spells that label at least once.
	if data:byte(3) < 128 then
		tally.query = tally.query + 1
		return "query"
	end
	if not data:lower():find(SERVICE_BYTES, 1, true) then
		tally.other = tally.other + 1
		return "other"
	end
	local s = self:current_slice()
	local over = spent(s, size)
	if over then
		if not s.exhausted then
			s.exhausted = over
			self:say("debug", "mDNS: this slice's %s budget is spent; the rest of its datagrams are dropped", over)
		end
		if self:carries_pin(s, data, size) then
			s.pinned = s.pinned + 1
			return self:take(s, data)
		end
		tally.dropped = tally.dropped + 1
		return "dropped"
	end
	s.parsed = s.parsed + 1
	s.bytes = s.bytes + size
	local started = self:clock()
	local made = self:take(s, data)
	local ended = started and self:clock()
	if ended and ended >= started and ended - started <= SLICE_MS then
		s.spent = s.spent + (ended - started)
	end
	return made
end

-- Does a datagram past the slice's budgets hold the pinned MAC (M2)? Within PINNED_DATAGRAMS and SCAN_BYTES only.
function Listener:carries_pin(s, data, size)
	if size == 0 or s.pinned >= PINNED_DATAGRAMS or s.scanned + size > SCAN_BYTES then
		return false
	end
	local ok, pin = self:call("pin")
	pin = ok and mac12(pin) or nil
	if not pin then
		return false
	end
	s.scanned = s.scanned + size
	local text = data:lower()
	local pairs6 = { pin:match("^(..)(..)(..)(..)(..)(..)$") }
	return text:find(pin, 1, true) ~= nil or text:find(table.concat(pairs6, ":"), 1, true) ~= nil
		or text:find(table.concat(pairs6, "-"), 1, true) ~= nil
end

-- One datagram within the budget: the accepted entries that find a place, and the goodbyes, to on_heard.
function Listener:take(s, data)
	local tally = self.tally
	local list, why, gone = mdns.parse(data)
	local ok_pin, pin = self:call("pin")
	pin = ok_pin and mac12(pin) or nil
	local heard = {}
	for _, entry in ipairs(list) do
		local ok, accepted = self:call("accept", entry)
		if ok and accepted then
			local own = pin ~= nil and mac12(entry.txt.mac) == pin
			local side, cap = "other", MAX_FOUND
			if own then
				side, cap = "own", MAX_PINNED
			end
			if s[side] < cap then
				s[side] = s[side] + 1
				heard[#heard + 1] = entry
			end
		end
	end
	if #heard > 0 or #gone > 0 then
		local ok, problem = pcall(self.opts.on_heard or function() end, heard, gone)
		if not ok then
			self:say("error", "mDNS: the listener failed: %s", tostring(problem))
		end
	end
	if #list > 0 then
		tally.answer = tally.answer + 1
		return "answer"
	elseif why == "query" then
		tally.query = tally.query + 1
		return "query"
	elseif why then
		tally.unparsed = tally.unparsed + 1
		return "unparsed"
	end
	tally.other = tally.other + 1
	return "other"
end

-- stop(): OnDriverDestroyed. Cancels the repeat and closes the binding; a later ask() is refused (m6).
function Listener:stop()
	self.stopped = true
	if self.again ~= nil then
		local timer = self.again
		pcall(function() timer:Cancel() end)
		self.again = nil
	end
	if self.is_open then
		self:call("close")
		self.is_open = false
	end
end

return mdns
