-- dk.mdns: the question, the bounded reader, the address rules, the binding and the listener (design section 3.1,
-- DF1, DF5).
-- Copyright 2026 Cory Fair. Licensed under the Apache License, Version 2.0.
--
-- Packets are built by hand (tests/helpers/mdns_packets.lua): what the thermostat announces (section 2.1), then
-- truncated, oversized and hostile ones. Cases ported from corytron/c4-modernforms-driver@8291e80
-- tests/spec/discovery_spec.lua where they carry over (pointer loops, budgets, the echo of our own question).

local mdns = require("dk.mdns")
local P = require("helpers.mdns_packets")
local fake = require("helpers.fake_c4")

describe("dk.mdns", function()
	describe("the question", function()
		it("asks PTR _http._tcp.local, class IN, id 0, no flags", function()
			local q = mdns.query()
			assert.are.equal(P.u16(0) .. P.u16(0) .. P.u16(1) .. P.u16(0) .. P.u16(0) .. P.u16(0)
				.. P.name("_http", "_tcp", "local") .. P.u16(12) .. P.u16(1), q)
			local list, why = mdns.parse(q)
			assert.are.same({}, list)
			assert.are.equal("query", why)
		end)
	end)

	describe("parse", function()
		it("reads the thermostat's announcement (section 2.1)", function()
			local list, why, gone = mdns.parse(P.thermostat())
			assert.is_nil(why)
			assert.are.same({}, gone)
			assert.are.equal(1, #list)
			local e = list[1]
			assert.are.equal("Thermostat A", e.instance)
			assert.are.equal("thermostat a", e.key)
			assert.are.equal("10.0.2.180", e.address)
			assert.are.equal(80, e.port)
			assert.are.equal(120, e.ttl)
			assert.are.same({ model = "ONETOUCH", brand = "DK", type = "residential", mac = "00:00:5E:00:53:D1",
				api_ver = "1", firmware = "4.1.6" }, e.txt)
		end)

		it("takes the record's port, 8081 too (T6)", function()
			local list = mdns.parse(P.thermostat({ port = 8081 }))
			assert.are.equal(8081, list[1].port)
		end)

		it("reads TXT keys whatever their case and keeps only the six (T4)", function()
			local list = mdns.parse(P.thermostat({ txt = { "MODEL=onetouch", "Brand=daikin", "MAC=00005e0053d1",
				"API_VER=1", "secret=x", "firmware" } }))
			local txt = list[1].txt
			assert.are.equal("onetouch", txt.model)
			assert.are.equal("daikin", txt.brand)
			assert.are.equal("00005e0053d1", txt.mac)
			assert.are.equal(true, txt.firmware)
			assert.is_nil(txt.secret)
		end)

		it("keeps the first of a repeated key and cuts a value to MAX_VALUE (DF5)", function()
			local list = mdns.parse(P.thermostat({ txt = { "model=A", "model=B", "brand=" .. string.rep("x", 200) } }))
			assert.are.equal("A", list[1].txt.model)
			assert.are.equal(mdns.MAX_VALUE, #list[1].txt.brand)
		end)

		it("cleans the instance label: no comma, no control byte (DF5)", function()
			local list = mdns.parse(P.thermostat({ instance = "Hall,\1\127x" }))
			assert.are.equal("Hall???x", list[1].instance)
			assert.are.equal("hall,\1\127x", list[1].key) -- the record's own key, for its goodbye (m4)
		end)

		it("follows compression pointers to the SRV target and the A record", function()
			-- Header 12 octets; the PTR owner "_http._tcp.local" starts at offset 12.
			local service = P.name("_http", "_tcp", "local")
			local instance = string.char(12) .. "Thermostat A" .. P.pointer(12)
			local host = string.char(5) .. "tstat" .. P.pointer(12 + 6 + 5) -- "local" inside the service name
			local ptr = P.rr(service, 12, 4500, instance)
			local inst_at = 12 + #service + 10
			local srv = P.rr(P.pointer(inst_at), 33, 120, P.srv(80, host))
			local host_at = 12 + #ptr + 2 + 10 + 6
			local txt = P.rr(P.pointer(inst_at), 16, 120, P.txt(P.TXT))
			local a = P.rr(P.pointer(host_at), 1, 120, P.a(10, 0, 2, 180))
			local list, why = mdns.parse(P.packet({ ptr, srv, txt, a }))
			assert.is_nil(why)
			assert.are.equal(1, #list)
			assert.are.equal("10.0.2.180", list[1].address)
		end)

		it("needs SRV, TXT and A in one datagram", function()
			local instance = P.name("Thermostat A", "_http", "_tcp", "local")
			local list = mdns.parse(P.packet({ P.rr(instance, 16, 120, P.txt(P.TXT)) }))
			assert.are.same({}, list)
		end)

		it("ignores other services and other classes", function()
			local instance = P.name("Printer", "_ipp", "_tcp", "local")
			local host = P.name("printer", "local")
			local list, why = mdns.parse(P.packet({ P.rr(instance, 33, 120, P.srv(631, host)),
				P.rr(instance, 16, 120, P.txt(P.TXT)), P.rr(host, 1, 120, P.a(10, 0, 2, 181)) }))
			assert.are.same({}, list)
			assert.is_nil(why)
			local chaos = P.packet({ P.rr(P.name("Thermostat A", "_http", "_tcp", "local"), 16, 120, P.txt(P.TXT), 3) })
			assert.are.same({}, (mdns.parse(chaos)))
		end)

		it("refuses addresses no thermostat has: 0, loopback, multicast", function()
			for _, addr in ipairs({ { 0, 0, 0, 0 }, { 127, 0, 0, 1 }, { 224, 0, 0, 251 }, { 255, 255, 255, 255 } }) do
				assert.are.same({}, (mdns.parse(P.thermostat({ address = addr }))))
			end
		end)

		it("holds a record lifetime to MIN_TTL..MAX_TTL (DF5)", function()
			assert.are.equal(mdns.MAX_TTL, mdns.parse(P.thermostat({ ttl = 4294967295 }))[1].ttl)
		end)

		it("reads a goodbye: TTL 0 on the PTR, or on SRV and TXT (T9)", function()
			local instance = P.name("Thermostat A", "_http", "_tcp", "local")
			local list, why, gone = mdns.parse(P.packet({ P.rr(P.name("_http", "_tcp", "local"), 12, 0, instance) }))
			assert.are.same({}, list)
			assert.is_nil(why)
			assert.are.same({ "thermostat a" }, gone)
			local _
			list, _, gone = mdns.parse(P.thermostat({ ttl = 0 }))
			assert.are.same({}, list)
			assert.are.same({ "thermostat a" }, gone)
		end)

		it("refuses what is not a plain response", function()
			local good = P.thermostat()
			assert.are.equal("short", select(2, mdns.parse("\0\0\132")))
			assert.are.equal("type", select(2, mdns.parse(nil)))
			assert.are.equal("large", select(2, mdns.parse(good .. string.rep("\0", mdns.MAX_DATAGRAM))))
			assert.are.equal("query", select(2, mdns.parse(good:sub(1, 2) .. P.u16(0) .. good:sub(5))))
			assert.are.equal("opcode", select(2, mdns.parse(good:sub(1, 2) .. P.u16(0x8800) .. good:sub(5))))
			assert.are.equal("rcode", select(2, mdns.parse(good:sub(1, 2) .. P.u16(0x8403) .. good:sub(5))))
		end)

		it("never raises on any truncation of a good packet, and keeps what was complete", function()
			local good = P.thermostat()
			for n = 0, #good do
				local ok, list = pcall(mdns.parse, good:sub(1, n))
				assert.is_true(ok)
				assert.is_true(#list <= 1)
			end
		end)

		-- The thermostat's full layout with the A record's owner made by make_owner(a_at, host_at): the wire offsets
		-- of that owner and of the SRV target. A good pointer there gives the thermostat, so an empty list below is
		-- the bad pointer's doing (m7).
		local function with_a_owner(make_owner)
			local service = P.name("_http", "_tcp", "local")
			local instance = P.name("Thermostat A", "_http", "_tcp", "local")
			local host = P.name("tstat", "local")
			local answers = { P.rr(service, 12, 4500, instance), P.rr(instance, 33, 120, P.srv(80, host)),
				P.rr(instance, 16, 120, P.txt(P.TXT)) }
			local a_at = 12 + #table.concat(answers)
			local host_at = 12 + #answers[1] + #instance + 10 + 6
			return P.packet(answers, { P.rr(make_owner(a_at, host_at), 1, 120, P.a(10, 0, 2, 180)) })
		end

		it("m7: refuses a pointer loop, a pointer into the header and one past the end, where a good one reads", function()
			local good = mdns.parse(with_a_owner(function(_, host_at) return P.pointer(host_at) end))
			assert.are.equal(1, #good)
			local bad = {
				function(a_at) return P.pointer(a_at) end,                          -- itself
				function(a_at) return string.char(1) .. "x" .. P.pointer(a_at) end, -- a label, then back to itself
				function() return P.pointer(2) end,                                 -- into the header
				function() return P.pointer(4000) end,                              -- past the end
			}
			for i, make in ipairs(bad) do
				local ok, list = pcall(mdns.parse, with_a_owner(make))
				assert.is_true(ok, i)
				assert.are.same({}, list, i)
			end
		end)

		it("stops at MAX_RECORDS records (DF5)", function()
			local filler = {}
			for i = 1, mdns.MAX_RECORDS + 10 do
				filler[i] = P.rr(P.name("x" .. i, "local"), 1, 120, P.a(10, 0, 2, 181))
			end
			local list, why = mdns.parse(P.packet(filler))
			assert.are.same({}, list)
			assert.are.equal("records", why)
		end)

		it("stops when the names of one datagram pass MAX_NAME_OCTETS (DF5)", function()
			local long = string.rep("n", 60)
			local recs = {}
			for i = 1, 40 do
				recs[i] = P.rr(P.name(long, long, long, "x" .. i), 1, 120, P.a(10, 0, 2, 181))
			end
			local _, why = mdns.parse(P.packet(recs))
			assert.are.equal("records", why)
		end)

		it("never raises on random bytes or random damage to a good packet", function()
			local seed = 12345
			local function rand(n)
				seed = (seed * 16807) % 2147483647
				return seed % n
			end
			local good = P.thermostat()
			for _ = 1, 400 do
				local bytes = {}
				for i = 1, rand(300) do
					bytes[i] = string.char(rand(256))
				end
				assert.is_true((pcall(mdns.parse, table.concat(bytes))))
				local at = rand(#good) + 1
				local damaged = good:sub(1, at - 1) .. string.char(rand(256)) .. good:sub(at + 1)
				assert.is_true((pcall(mdns.parse, damaged)))
			end
		end)
	end)

	describe("spellings and addresses", function()
		it("mac12 reads any case and one separator (T4)", function()
			assert.are.equal("00005e0053d1", mdns.mac12("00:00:5E:00:53:D1"))
			assert.are.equal("00005e0053d1", mdns.mac12(" 00-00-5e-00-53-d1 "))
			assert.are.equal("00005e0053d1", mdns.mac12("00005E0053D1"))
			assert.is_nil(mdns.mac12("00:00-5E:00:53:D1"))
			assert.is_nil(mdns.mac12("00:00:5E:00:53"))
			assert.is_nil(mdns.mac12(string.rep(" ", 70) .. "00005E0053D1"))
			assert.is_nil(mdns.mac12(true))
		end)

		it("octets refuses leading zeros and out-of-range numbers", function()
			assert.are.same({ 10, 0, 2, 180 }, mdns.octets("10.0.2.180"))
			assert.is_nil(mdns.octets("10.0.2.0180"))
			assert.is_nil(mdns.octets("10.0.2.256"))
			assert.is_nil(mdns.octets("tstat.local"))
		end)

		it("private and same_subnet: RFC 1918, link-local, the /24 (DF5)", function()
			assert.is_true(mdns.private("10.0.2.180"))
			assert.is_true(mdns.private("169.254.10.20"))
			assert.is_false(mdns.private("203.0.113.5"))
			assert.is_true(mdns.same_subnet("10.0.2.180", "10.0.2.181"))
			assert.is_false(mdns.same_subnet("10.0.2.180", "169.254.10.20"))
			assert.is_true(mdns.same_subnet("169.254.1.2", "169.254.10.20"))
		end)
	end)

	describe("the binding", function()
		-- The thermostat answers only by multicast to 5353, which a socket on its own port never hears (#67).
		it("creates the connection at every open and connects UDP on 5353 with the socket's own port mirrored", function()
			local c4 = fake.install_c4({})
			local s = mdns.socket(6100, c4)
			assert.is_true(s.open())
			assert.is_true(s.open())
			assert.is_true(s.send(mdns.query()))
			assert.is_true(s.close())
			assert.are.same({ { 6100, "224.0.0.251" }, { 6100, "224.0.0.251" } }, c4.calls_to("CreateNetworkConnection"))
			local connects = c4.calls_to("NetConnect")
			assert.are.equal(2, #connects)
			assert.are.same({ 6100, 5353, "UDP" }, { connects[1][1], connects[1][2], connects[1][3] })
			local options = c4.calls_to("NetPortOptions")
			assert.are.equal(2, #options) -- before each connect
			assert.are.same({ 6100, 5353, "UDP", { MIRROR_UDP_PORT = true } }, options[1])
			assert.are.same({ { 6100, 5353, mdns.query() } }, c4.calls_to("SendToNetwork"))
			assert.are.same({ { 6100, 5353 } }, c4.calls_to("NetDisconnect"))
		end)

		it("answers false and does not raise when Director raises", function()
			local broken = setmetatable({}, { __index = function() return function() error("no") end end })
			local s = mdns.socket(6100, broken)
			assert.is_false(s.open())
			assert.is_false(s.send("x"))
			assert.is_false(s.close())
		end)
	end)

	describe("the listener", function()
		local clock, sent, heard, opened, closed, pin

		local function listener(extra)
			clock, sent, heard, opened, closed, pin = P.clock(1000), {}, {}, 0, 0, nil
			local opts = {
				open = function() opened = opened + 1 return true end,
				send = function(bytes) sent[#sent + 1] = bytes return true end,
				close = function() closed = closed + 1 end,
				timer = clock.timer,
				now = clock.now,
				pin = function() return pin end,
				accept = function(e) return type(e.txt.mac) == "string" end,
				on_heard = function(list, gone) heard[#heard + 1] = { list = list, gone = gone } end,
			}
			for k, v in pairs(extra or {}) do
				opts[k] = v
			end
			return mdns.listener(opts)
		end

		it("asks twice, REPEAT_MS apart, and not again before ASK_FLOOR_MS", function()
			local l = listener()
			assert.is_true(l:ask())
			assert.are.equal(1, #sent)
			clock.advance(mdns.REPEAT_MS)
			assert.are.equal(2, #sent)
			assert.are.same({ false, "floor" }, { l:ask() })
			l:received(6100, 5353, P.thermostat())
			clock.advance(mdns.ASK_FLOOR_MS)
			assert.is_true(l:ask())
			assert.are.equal(1, opened)
		end)

		-- The first install of 1.0 beta 1: the first open failed without raising, and the driver stayed deaf (#127).
		it("#127: opens the binding again when nothing was heard since the last question, its own echo aside", function()
			local l = listener()
			l:ask()
			l:received(6100, 5353, mdns.query())
			clock.advance(mdns.ASK_FLOOR_MS)
			assert.is_true(l:ask())
			assert.are.same({ 2, 1 }, { opened, closed })
			l:received(6100, 5353, P.thermostat())
			assert.are.equal(1, #heard) -- the new connection is read
			clock.advance(mdns.ASK_FLOOR_MS)
			l:ask()
			assert.are.same({ 2, 1 }, { opened, closed })
		end)

		it("#127: opens the binding again when Director says it is offline, and not while it works", function()
			local l = listener()
			l:ask()
			l:status("ONLINE")
			l:received(6100, 5353, P.thermostat())
			l:status("OFFLINE")
			clock.advance(mdns.ASK_FLOOR_MS)
			l:ask()
			assert.are.same({ 2, 1 }, { opened, closed })
			l:status("OFFLINE") -- the old connection's goodbye, late
			l:status("ONLINE")
			l:received(6100, 5353, P.thermostat())
			clock.advance(mdns.ASK_FLOOR_MS)
			l:ask()
			assert.are.same({ 2, 1 }, { opened, closed })
		end)

		it("reports a binding that will not open", function()
			local l = listener({ open = function() return false end })
			assert.are.same({ false, "open" }, { l:ask() })
			assert.are.equal("closed", l:received(6100, 5353, P.thermostat()))
		end)

		-- A device that announces the service and is no thermostat: read, and spends the slice's budget (#67).
		local FILL = P.thermostat({ instance = "Printer", host = "printer", txt = { "path=/" } })

		-- On port 5353 the whole network's mDNS arrives: questions and answers about other services are told apart
		-- unread and never use up what the thermostat's answer needs (seen on a controller, #67).
		it("spends no budget on questions and on answers about other services", function()
			local l = listener()
			l:ask()
			local question = P.packet({}, {}, { flags = 0, questions = 1,
				question_bytes = P.name("_airplay", "_tcp", "local") .. P.u16(12) .. P.u16(1) })
			local elsewhere = P.packet({ P.rr(P.name("_airplay", "_tcp", "local"), 12, 4500,
				P.name("Speaker", "_airplay", "_tcp", "local")) })
			for _ = 1, 3 * mdns.SLICE_DATAGRAMS do
				assert.are.equal("query", l:received(6100, 5353, question))
				assert.are.equal("other", l:received(6100, 5353, elsewhere))
			end
			assert.are.equal("answer", l:received(6100, 5353, P.thermostat()))
			assert.are.equal(1, #heard)
			-- The service spelled in capitals is still read.
			assert.are.equal("answer", l:received(6100, 5353, (P.thermostat():gsub("_http", "_HTTP"))))
		end)

		it("reads an answer whose service name ends in a pointer to an earlier _tcp.local", function()
			local l = listener()
			l:ask()
			local svc = "\5_http" .. P.pointer(17) -- 12 header octets, then \4_ipp: _tcp.local starts at 17
			local instance = "\12Thermostat A" .. svc
			local host = P.name("daikinone-thermostat-0053d1", "local")
			local packet = P.packet({
				P.rr(P.name("_ipp", "_tcp", "local"), 12, 4500, P.name("Printer", "_ipp", "_tcp", "local")),
				P.rr(svc, 12, 4500, instance),
				P.rr(instance, 33, 120, P.srv(80, host), 0x8001),
				P.rr(instance, 16, 120, P.txt(P.TXT), 0x8001),
			}, { P.rr(host, 1, 120, P.a(10, 0, 2, 180), 0x8001) })
			assert.are.equal("answer", l:received(6100, 5353, packet))
			assert.are.equal("Thermostat A", heard[1].list[1].instance)
		end)

		it("spends no budget on what is too short or too large to be an mDNS message", function()
			local l = listener()
			l:ask()
			for _ = 1, 2 * mdns.SLICE_DATAGRAMS do
				assert.are.equal("unparsed", l:received(6100, 5353, "\0\0\132\0"))
				assert.are.equal("unparsed", l:received(6100, 5353, FILL .. string.rep("\0", mdns.MAX_DATAGRAM)))
			end
			assert.are.equal("answer", l:received(6100, 5353, P.thermostat()))
		end)

		it("hands accepted thermostats and goodbyes to on_heard; drops our own question", function()
			local l = listener()
			l:ask()
			assert.are.equal("query", l:received(6100, 5353, mdns.query()))
			assert.are.equal("answer", l:received(6100, 5353, P.thermostat()))
			assert.are.equal(1, #heard)
			assert.are.equal("Thermostat A", heard[1].list[1].instance)
			assert.are.equal("other", l:received(6100, 5353, P.packet({})))
			assert.are.equal("unparsed", l:received(6100, 5353, "\0\0\132\0\0\0\0\1\0\0\0\0\5_http\4_tcp"))
		end)

		it("drops datagrams past the slice's budget, and reads again in the next slice (DF5)", function()
			local l = listener()
			l:ask()
			local made
			for _ = 1, mdns.SLICE_DATAGRAMS do
				made = l:received(6100, 5353, FILL)
			end
			assert.are.equal("answer", made) -- read, and no thermostat
			assert.are.equal("dropped", l:received(6100, 5353, P.thermostat()))
			clock.advance(mdns.SLICE_MS)
			assert.are.equal("answer", l:received(6100, 5353, P.thermostat()))
		end)

		it("spends a byte budget per slice (DF5)", function()
			local l = listener()
			l:ask()
			local big = FILL .. string.rep("\0", 8000)
			local dropped = 0
			for _ = 1, 20 do
				if l:received(6100, 5353, big) == "dropped" then
					dropped = dropped + 1
				end
			end
			assert.is_true(dropped >= 20 - math.floor(mdns.SLICE_BYTES / #big))
		end)

		it("keeps places for the pinned MAC that other answers cannot take (DF5)", function()
			local l = listener()
			l:ask()
			pin = "00:00:5E:00:53:D1"
			for i = 1, mdns.MAX_FOUND + 8 do
				local txt = { "model=X", "brand=Y", "api_ver=1", string.format("mac=00:00:5E:00:53:%02X", i % 256) }
				l:received(6100, 5353, P.thermostat({ instance = "Forged " .. i, txt = txt }))
			end
			local others = 0
			for _, h in ipairs(heard) do
				others = others + #h.list
			end
			assert.are.equal(mdns.MAX_FOUND, others)
			heard = {}
			l:received(6100, 5353, P.thermostat())
			assert.are.equal(1, #heard)
			assert.are.equal("00:00:5E:00:53:D1", heard[1].list[1].txt.mac)
		end)

		it("M2: a datagram flood does not hide the pinned thermostat, slice after slice", function()
			local l = listener()
			l:ask()
			pin = "00:00:5E:00:53:D1"
			local got = 0
			for _ = 1, 30 do
				for _ = 1, mdns.SLICE_DATAGRAMS + 50 do
					l:received(6100, 5353, FILL)
				end
				heard = {}
				l:received(6100, 5353, P.thermostat())
				got = got + #heard
				clock.advance(mdns.SLICE_MS)
			end
			assert.are.equal(30, got)
		end)

		it("M2: a byte flood does not hide it either, and other thermostats stay dropped", function()
			local l = listener()
			l:ask()
			pin = "00005e0053d1"
			local big = FILL .. string.rep("\0", 8700)
			for _ = 1, 20 do
				l:received(6100, 5353, big)
			end
			local other = P.thermostat({ instance = "Thermostat B", address = { 10, 0, 2, 181 },
				txt = { "model=ONETOUCH", "brand=DK", "api_ver=1", "mac=00:00:5e:00:53:d2" } })
			assert.are.equal("dropped", l:received(6100, 5353, other))
			assert.are.equal("answer", l:received(6100, 5353, P.thermostat({ txt = { "model=ONETOUCH", "brand=DK",
				"api_ver=1", "mac=00-00-5e-00-53-D1" } })))
		end)

		it("M2: datagrams of the pinned MAC have a budget of their own past the slice's", function()
			local l = listener()
			l:ask()
			pin = "00:00:5E:00:53:D1"
			for _ = 1, mdns.SLICE_DATAGRAMS do
				l:received(6100, 5353, FILL)
			end
			for _ = 1, mdns.PINNED_DATAGRAMS do
				assert.are.equal("answer", l:received(6100, 5353, P.thermostat()))
			end
			assert.are.equal("dropped", l:received(6100, 5353, P.thermostat()))
		end)

		it("m6: ask() after stop() does not reopen the binding", function()
			local l = listener()
			l:ask()
			l:stop()
			clock.advance(mdns.ASK_FLOOR_MS)
			assert.are.same({ false, "stopped" }, { l:ask() })
			assert.are.equal(1, opened)
		end)

		it("stop() cancels the repeat and closes the binding", function()
			local l = listener()
			l:ask()
			l:stop()
			clock.advance(mdns.REPEAT_MS)
			assert.are.equal(1, #sent)
			assert.are.equal(1, closed)
			assert.are.equal("closed", l:received(6100, 5353, P.thermostat()))
		end)
	end)
end)
