-- Hand-built multicast DNS packets for the dk.mdns and dk.discovery specs (RFC 1035 section 4, RFC 6762), and a
-- fake clock with a timer scheduler (no real waiting).
-- Copyright 2026 Cory Fair. Licensed under the Apache License, Version 2.0.
--
-- Placeholders only (docs/scaffold-design.md section 3): the thermostat is "Thermostat A" at 10.0.2.180, MAC
-- 00:00:5E:00:53:D1, host daikinone-thermostat-0053d1.local; a second one is 10.0.2.181, MAC 00:00:5E:00:53:D2.

local P = {}

function P.u16(n)
	return string.char(math.floor(n / 256) % 256, n % 256)
end

function P.u32(n)
	return P.u16(math.floor(n / 65536) % 65536) .. P.u16(n % 65536)
end

-- A name from its labels: P.name("Thermostat A", "_http", "_tcp", "local").
function P.name(...)
	local parts = {}
	for _, label in ipairs({ ... }) do
		parts[#parts + 1] = string.char(#label) .. label
	end
	return table.concat(parts) .. "\0"
end

-- A compression pointer to a wire offset.
function P.pointer(offset)
	return string.char(192 + math.floor(offset / 256), offset % 256)
end

function P.rr(owner, rtype, ttl, rdata, class)
	return owner .. P.u16(rtype) .. P.u16(class or 1) .. P.u32(ttl) .. P.u16(#rdata) .. rdata
end

function P.srv(port, target)
	return P.u16(0) .. P.u16(0) .. P.u16(port) .. target
end

function P.txt(strings)
	local parts = {}
	for _, text in ipairs(strings) do
		parts[#parts + 1] = string.char(#text) .. text
	end
	return table.concat(parts)
end

function P.a(a, b, c, d)
	return string.char(a, b, c, d)
end

-- A response: answers in the answer section, additional in the additional one.
function P.packet(answers, additional, opts)
	opts = opts or {}
	additional = additional or {}
	local header = P.u16(opts.id or 0) .. P.u16(opts.flags or 0x8400) .. P.u16(opts.questions or 0)
		.. P.u16(#answers) .. P.u16(0) .. P.u16(#additional)
	return header .. (opts.question_bytes or "") .. table.concat(answers) .. table.concat(additional)
end

P.TXT = { "model=ONETOUCH", "brand=DK", "type=residential", "mac=00:00:5E:00:53:D1", "api_ver=1", "firmware=4.1.6" }

-- What a thermostat announces (design section 2.1): PTR, SRV, TXT and A in one datagram. o: instance, host (labels),
-- address (four numbers), port, txt (strings), ttl.
function P.thermostat(o)
	o = o or {}
	local instance = P.name(o.instance or "Thermostat A", "_http", "_tcp", "local")
	local host = P.name(o.host or "daikinone-thermostat-0053d1", "local")
	local ttl = o.ttl or 120
	local addr = o.address or { 10, 0, 2, 180 }
	return P.packet({
		P.rr(P.name("_http", "_tcp", "local"), 12, 4500, instance),
		P.rr(instance, 33, ttl, P.srv(o.port or 80, host), 0x8001),
		P.rr(instance, 16, ttl, P.txt(o.txt or P.TXT), 0x8001),
	}, {
		P.rr(host, 1, ttl, P.a(addr[1], addr[2], addr[3], addr[4]), 0x8001),
	})
end

-- A fake clock in milliseconds and a scheduler: timer(ms, fn) answers an object with :Cancel(); advance(ms) moves
-- the clock and fires what falls due on the way, in order.
function P.clock(start)
	local c = { t = start or 0, due = {} }
	function c.now()
		return c.t
	end
	function c.timer(ms, fn)
		local t = { at = c.t + ms, fn = fn, dead = false }
		function t:Cancel()
			self.dead = true
		end
		c.due[#c.due + 1] = t
		return t
	end
	function c.pending()
		local n = 0
		for _, t in ipairs(c.due) do
			if not t.dead then
				n = n + 1
			end
		end
		return n
	end
	function c.advance(ms)
		local target = c.t + ms
		while true do
			local next_t = nil
			for _, t in ipairs(c.due) do
				if not t.dead and t.at <= target and (next_t == nil or t.at < next_t.at) then
					next_t = t
				end
			end
			if not next_t then
				break
			end
			next_t.dead = true
			c.t = next_t.at
			next_t.fn()
		end
		c.t = target
	end
	return c
end

return P
