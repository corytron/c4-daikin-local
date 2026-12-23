-- dk.discovery: finding and following the thermostat (design section 3.1, DF1 to DF11), judged on the lifecycle
-- cases T1 to T14 of docs/edge-cases-daikin.md as far as this module decides them.
-- Copyright 2026 Cory Fair. Licensed under the Apache License, Version 2.0.
--
-- A fake clock and scheduler (tests/helpers/mdns_packets.lua), a fake GET / (a table of address:port -> object), a
-- fake store. Placeholders only: thermostat A 10.0.2.180 / 00:00:5E:00:53:D1, thermostat B 10.0.2.181 /
-- 00:00:5E:00:53:D2; 169.254.10.20 stands for an address in another subnet, 203.0.113.5 for a public one.

local discovery = require("dk.discovery")
local mdns = require("dk.mdns")
local P = require("helpers.mdns_packets")

local A_IP, B_IP, FAR_IP, PUBLIC_IP = "10.0.2.180", "10.0.2.181", "169.254.10.20", "203.0.113.5"
local A_MAC, B_MAC = "00:00:5E:00:53:D1", "00:00:5E:00:53:D2"
local A12, B12 = "00005e0053d1", "00005e0053d2"
local GOOD = { model = "ONETOUCH", api_ver = 1 }

-- An entry as mdns.parse gives it.
local function entry(o)
	o = o or {}
	local txt = { model = o.model or "ONETOUCH", brand = o.brand or "DK", type = "residential", mac = o.mac or A_MAC,
		api_ver = o.api_ver or "1", firmware = o.firmware or "4.1.6" }
	if o.drop then
		txt[o.drop] = nil
	end
	local name = o.name or "Thermostat A"
	return { instance = name, key = name:lower(), address = o.address or A_IP, port = o.port or 80,
		ttl = o.ttl or 120, txt = txt }
end

local function harness(extra)
	local h = { clock = P.clock(0), web = {}, events = {}, resets = {}, moved = {}, asks = 0, saved = nil,
		siblings = {}, deferred = nil }
	h.web[A_IP .. ":80"] = GOOD
	local opts = {
		ask = function() h.asks = h.asks + 1 return true end,
		identity = function(address, port, cb)
			local answer = h.web[address .. ":" .. port]
			if h.defer then
				h.deferred = function() cb(answer, answer and nil or "timeout") end
			else
				cb(answer, answer and nil or "timeout")
			end
		end,
		now = h.clock.now,
		timer = h.clock.timer,
		load = function() return h.kept end,
		save = function(t) h.saved = t end,
		siblings = function(mac) return h.siblings[mac] or {} end,
		on_event = function(name, args) h.events[#h.events + 1] = { name = name, args = args } end,
		on_reset = function(why) h.resets[#h.resets + 1] = why end,
		on_moved = function(address, port, was) h.moved[#h.moved + 1] = { address, port, was } end,
	}
	for k, v in pairs(extra or {}) do
		opts[k] = v
	end
	h.d = discovery.new(opts)
	function h.names()
		local out = {}
		for _, e in ipairs(h.events) do
			out[#out + 1] = e.name
		end
		return out
	end
	function h.has(name)
		for _, e in ipairs(h.events) do
			if e.name == name then
				return e.args
			end
		end
		return nil
	end
	return h
end

-- A harness with thermostat A heard and picked.
local function picked(extra)
	local h = harness(extra)
	h.d:start()
	h.clock.advance(discovery.START_MS) -- the question at load is behind; the next is SLOW_MS away
	h.d:heard({ entry() }, {})
	local ok
	h.d:pick(A_MAC, function(r) ok = r end)
	assert.is_true(ok)
	h.events = {}
	return h
end

local function fail_polls(d, n, why)
	for _ = 1, n do
		d:poll_result(false, why or "timeout")
	end
end

describe("dk.discovery", function()
	describe("DF1 Found Thermostats", function()
		it("DF1: keeps only records with brand, model, api_ver and a MAC that parses", function()
			assert.is_table(discovery.thermostat(entry()))
			for _, key in ipairs({ "brand", "model", "api_ver", "mac" }) do
				assert.is_nil(discovery.thermostat(entry({ drop = key })), key)
			end
			assert.is_nil(discovery.thermostat(entry({ mac = "00:00:5E:00:53" })))
			assert.is_nil(discovery.thermostat(entry({ api_ver = "1.0" })))
			assert.is_nil(discovery.thermostat(entry({ api_ver = "one" })))
			assert.is_nil(discovery.thermostat(entry({ address = "tstat.local" })))
		end)

		it("DF1, T4: brand and model in any spelling are shown, never filtered; the MAC in any case", function()
			local h = harness()
			h.d:start()
			-- Through the wire, both casings (T4's fixture).
			local upper = mdns.parse(P.thermostat())
			local lower = mdns.parse(P.thermostat({ instance = "Thermostat B", address = { 10, 0, 2, 181 },
				txt = { "model=onetouch", "brand=daikin", "mac=00-00-5e-00-53-d2", "api_ver=1" } }))
			h.d:heard({ upper[1], lower[1] }, {})
			assert.are.same({ "Thermostat A (ONETOUCH) 10.0.2.180 00:53:D1",
				"Thermostat B (onetouch) 10.0.2.181 00:53:D2" }, h.d:rows())
		end)

		it("DF1: asks at load and on the slow schedule", function()
			local h = harness()
			h.d:start()
			assert.are.equal(0, h.asks)
			h.clock.advance(discovery.START_MS)
			assert.are.equal(1, h.asks)
			h.d:heard({ entry() }, {})
			h.clock.advance(discovery.SEARCH_MS)
			assert.are.equal(2, h.asks)
			h.clock.advance(discovery.SLOW_MS - 1)
			assert.are.equal(2, h.asks)
			h.clock.advance(1)
			assert.are.equal(3, h.asks)
		end)

		it("#127: asks every 30 s while no thermostat is picked and none is found", function()
			local h = harness()
			h.d:start()
			h.clock.advance(discovery.START_MS + 3 * discovery.SEARCH_MS)
			assert.are.equal(4, h.asks)
		end)

		it("DF1, T3: a row follows a rename", function()
			local h = harness()
			h.d:start()
			h.d:heard({ entry() }, {})
			h.d:heard({ entry({ name = "Room B" }) }, {})
			assert.are.same({ "Room B (ONETOUCH) 10.0.2.180 00:53:D1" }, h.d:rows())
		end)

		it("DF1, T9: an unpinned row leaves after three lifetimes unseen", function()
			local h = harness()
			h.d:start()
			h.d:heard({ entry({ mac = B_MAC, address = B_IP, name = "B" }) }, {})
			h.clock.advance(3 * 120 * 1000)
			assert.are.equal(1, #h.d:rows())
			h.clock.advance(1000)
			assert.are.same({}, h.d:rows())
		end)

		it("DF1, T9: the pinned row never leaves by ageing or a goodbye, and shows since when", function()
			local h = picked()
			h.clock.advance(3 * 120 * 1000 + 60000)
			h.d:heard({}, { "thermostat a" })
			local rows = h.d:rows()
			assert.are.equal(1, #rows)
			assert.truthy(rows[1]:find("picked; not announced since 7 min ago", 1, true))
			assert.are.equal("online", h.d:status()) -- a goodbye does not make it offline (T9)
		end)

		it("T9: a goodbye removes an unpinned row", function()
			local h = harness()
			h.d:start()
			h.d:heard({ entry({ mac = B_MAC, address = B_IP, name = "Room B" }) }, {})
			h.d:heard({}, { "room b" })
			assert.are.same({}, h.d:rows())
		end)

		it("DF1: the injected stamp tells since when", function()
			local h = picked({ stamp = function() return "10:42" end })
			h.clock.advance(400000)
			assert.truthy(h.d:rows()[1]:find("not announced since 10:42", 1, true))
		end)
	end)

	describe("DF2 a pick", function()
		it("DF2: confirms GET / at the record's address and port, then pins MAC, address and port", function()
			local h = harness()
			h.d:start()
			h.d:heard({ entry({ port = 8081 }) }, {})
			h.web[A_IP .. ":8081"] = { model = "onetouch", api_ver = "1" }
			local ok
			h.d:pick(h.d:rows()[1], function(r) ok = r end)
			assert.is_true(ok)
			assert.are.same({ A_IP, 8081 }, { h.d:target() })
			assert.are.equal(A12, h.saved.mac)
			assert.are.equal(A12, h.d:pin_mac())
			assert.are.same({ name = "picked", args = { mac = A12, address = A_IP, port = 8081 } }, h.events[1])
			assert.is_true((h.d:writes_allowed()))
		end)

		it("DF2: refuses when GET / says another model, another api_ver, or nothing", function()
			for _, answer in ipairs({ { model = "OTHER", api_ver = 1 }, { model = "ONETOUCH", api_ver = 2 }, false }) do
				local h = harness()
				h.d:start()
				h.d:heard({ entry() }, {})
				h.web[A_IP .. ":80"] = answer or nil
				local ok, why
				h.d:pick(A_MAC, function(r, w) ok, why = r, w end)
				assert.is_false(ok)
				assert.is_string(why)
				assert.is_nil(h.d:pin_mac())
			end
		end)

		it("DF2, T6: a typed port wins over the record's", function()
			local h = harness()
			h.d:start()
			h.d:heard({ entry() }, {})
			h.d:typed("", 8081) -- no pin yet: nothing to stop
			h.d:pick(A_MAC)
			h.d:typed(A_IP, 8081)
			h.web[A_IP .. ":8081"] = GOOD
			h.d:typed(A_IP, "8081")
			assert.are.same({ A_IP, 8081 }, { h.d:target() })
		end)

		it("refuses a choice that is not in the list", function()
			local h = harness()
			h.d:start()
			local ok, why
			h.d:pick("Nothing (X) 10.0.2.181 00:53:D2", function(r, w) ok, why = r, w end)
			assert.is_false(ok)
			assert.are.equal("not in Found Thermostats", why)
		end)
	end)

	describe("DF3 identity is the MAC", function()
		it("DF3, T3: two rows with one name stay two; the row's MAC is what is picked, even after a rename", function()
			local h = harness()
			h.d:start()
			h.web[B_IP .. ":80"] = GOOD
			h.d:heard({ entry(), entry({ mac = B_MAC, address = B_IP }) }, {})
			local rows = h.d:rows()
			assert.are.equal(2, #rows)
			local shown = rows[2]
			h.d:heard({ entry({ mac = B_MAC, address = B_IP, name = "Room B" }) }, {})
			h.d:pick(shown)
			assert.are.equal(B12, h.d:pin_mac())
			h.d:heard({ entry({ mac = B_MAC, address = B_IP, name = "Room C" }) }, {})
			assert.are.equal(B12, h.d:pin_mac())
			assert.is_true((h.d:writes_allowed()))
		end)
	end)

	describe("DF4 follow", function()
		it("DF4: offline after three failed polls, then asks on a ladder", function()
			local h = picked()
			local before = h.asks
			h.d:heard({ entry() }, {}) -- heard before it went offline: not the T7 case
			fail_polls(h.d, 2)
			assert.are.equal("online", h.d:status())
			fail_polls(h.d, 1)
			assert.are.equal("offline: looking for it on the network", h.d:status())
			assert.are.equal(before + 1, h.asks)
			h.clock.advance(discovery.FOLLOW_MS[1])
			assert.are.equal(before + 2, h.asks)
			assert.are.same({ false, "offline" }, { h.d:writes_allowed() })
		end)

		it("DF4, DF8, T14: the pinned MAC at another address of the /24, confirmed, moves the pin", function()
			local h = picked()
			fail_polls(h.d, 3, "parse") -- something else at the old address: unparseable counts (T14)
			h.web[B_IP .. ":80"] = GOOD
			h.d:heard({ entry({ address = B_IP }) }, {})
			assert.are.same({ B_IP, 80 }, { h.d:target() })
			assert.are.same({ { B_IP, 80, A_IP } }, h.moved)
			assert.are.same({ from = A_IP, to = B_IP, port = 80 }, h.has("address_changed"))
			assert.are.equal("address changed from 10.0.2.180 to 10.0.2.181", h.d:status())
			assert.are.equal(B_IP, h.saved.address)
			assert.are.equal(0, h.clock.pending() - 1) -- only the slow schedule is left
			-- m1: the next poll is a read (I4); no write before it answered at the new address.
			assert.are.same({ false, "waiting for a poll at 10.0.2.181" }, { h.d:writes_allowed() })
			h.d:poll_result(true, {})
			assert.is_true((h.d:writes_allowed()))
		end)

		it("DF4: an answer GET / does not confirm moves nothing", function()
			local h = picked()
			fail_polls(h.d, 3)
			h.web[B_IP .. ":80"] = { model = "SOMETHING", api_ver = 1 }
			h.d:heard({ entry({ address = B_IP }) }, {})
			assert.are.same({ A_IP, 80 }, { h.d:target() })
			assert.are.same({}, h.moved)
		end)

		it("DF4, T6: a new port for the pinned MAC is followed", function()
			local h = picked()
			fail_polls(h.d, 3)
			h.web[A_IP .. ":8081"] = GOOD
			h.d:heard({ entry({ port = 8081 }) }, {})
			assert.are.same({ A_IP, 8081 }, { h.d:target() })
		end)

		it("DF4: a good poll ends offline and the ladder", function()
			local h = picked()
			fail_polls(h.d, 3)
			h.d:poll_result(true, { name = "Thermostat A" })
			assert.are.equal("online", h.d:status())
			local asks = h.asks
			h.clock.advance(discovery.FOLLOW_MS[1])
			assert.are.equal(asks, h.asks)
		end)
	end)

	describe("DF5 bounds", function()
		it("DF5, T14: a thermostat in another subnet is not followed (a new pick)", function()
			local h = picked()
			fail_polls(h.d, 3)
			h.web[FAR_IP .. ":80"] = GOOD
			h.d:heard({ entry({ address = FAR_IP }) }, {})
			assert.are.same({ A_IP, 80 }, { h.d:target() })
			-- It is listed apart, so it can be picked again (T14).
			local row
			for _, text in ipairs(h.d:rows()) do
				if text:find(FAR_IP, 1, true) then
					row = text
				end
			end
			assert.truthy(row:find("not followed", 1, true))
			h.d:pick(row)
			assert.are.same({ FAR_IP, 80 }, { h.d:target() })
		end)

		it("DF5: a public address is never followed", function()
			local h = picked()
			h.d.pin.anchor = PUBLIC_IP
			fail_polls(h.d, 3)
			h.web[PUBLIC_IP .. ":80"] = GOOD
			h.d:heard({ entry({ address = PUBLIC_IP }) }, {})
			assert.are.same({}, h.moved)
		end)

		it("DF5: device text is cleaned and cut before it reaches a property", function()
			local h = harness()
			h.d:start()
			h.d:heard({ entry({ name = "A,b\1" .. string.rep("n", 100), model = "M,\127" .. string.rep("m", 50),
				firmware = "4.1.6\0,x" }) }, {})
			local row = h.d:rows()[1]
			assert.is_nil(row:find(",", 1, true))
			assert.is_nil(row:find("[%c\127]"))
			local rec = h.d.found[A12]
			assert.are.equal("4.1.6??x", rec.firmware)
			assert.are.equal(32, #rec.model)
			assert.are.equal(63, #rec.name)
		end)

		it("DF5: the list holds MAX_ROWS rows and the pinned row keeps its place", function()
			local h = harness()
			h.d:start()
			for i = 1, discovery.MAX_ROWS do
				h.d:heard({ entry({ mac = string.format("00:00:5E:00:53:%02X", i), address = B_IP, name = "F" .. i }) },
					{})
			end
			h.d:heard({ entry() }, {})
			assert.are.equal(discovery.MAX_ROWS, #h.d:rows())
			assert.is_nil(h.d.found[A12])
			h.d.pin = { mac = A12, address = A_IP, port = 80, anchor = A_IP }
			h.d:heard({ entry() }, {})
			assert.is_table(h.d.found[A12])
		end)
	end)

	describe("DF6 a typed address", function()
		it("DF6: wins and is never restricted, another subnet included", function()
			local h = picked()
			h.web[FAR_IP .. ":80"] = GOOD
			h.d:typed(FAR_IP, "")
			assert.are.same({ FAR_IP, 80 }, { h.d:target() })
			assert.is_true((h.d:writes_allowed()))
		end)

		it("DF6: polls a typed address with no pin, without mDNS at all", function()
			local h = harness()
			h.d:start()
			h.d:typed(A_IP, nil)
			assert.are.same({ A_IP, 80 }, { h.d:target() })
			assert.is_true((h.d:writes_allowed()))
			assert.are.equal("ONETOUCH", h.d:info().model)
		end)

		it("DF6: an empty address on a pinned device stops polling and following", function()
			local h = picked()
			h.d:typed("  ", nil)
			assert.is_nil(h.d:target())
			assert.are.equal("no address: polling and following stopped", h.d:status())
			fail_polls(h.d, 3)
			local asks = h.asks
			h.web[B_IP .. ":80"] = GOOD
			h.d:heard({ entry({ address = B_IP }) }, {})
			h.clock.advance(discovery.FOLLOW_MS[1])
			assert.are.equal(asks, h.asks)
			assert.are.same({}, h.moved)
		end)
	end)

	describe("DF7 several thermostats (T10)", function()
		it("DF7, T10: a sibling with the same MAC at a pick stops writes, names it, Take Over resumes", function()
			local h = harness()
			h.siblings[A12] = { "Thermostat, B" }
			h.d:start()
			h.d:heard({ entry() }, {})
			h.d:pick(A_MAC)
			assert.are.same({ name = "Thermostat? B" }, h.has("same_thermostat"))
			local ok, why = h.d:writes_allowed()
			assert.is_false(ok)
			assert.are.equal("same thermostat as Thermostat? B: Take Over to write", why)
			assert.are.equal(why, h.d:status())
			h.d:take_over()
			assert.is_true((h.d:writes_allowed()))
		end)

		it("DF7: the check runs at load too", function()
			local h = harness()
			h.kept = { mac = A12, address = A_IP, port = 80, model = "ONETOUCH", api_ver = 1 }
			h.siblings[A12] = { "Other" }
			h.d:start()
			assert.is_table(h.has("same_thermostat"))
			assert.is_false((h.d:writes_allowed()))
		end)
	end)

	describe("DF9 identity in doubt", function()
		it("DF9, T2: another MAC announced at the polled address stops writes until the pinned MAC is heard there",
			function()
				local h = picked()
				h.d:heard({ entry({ mac = B_MAC, name = "Thermostat B" }) }, {})
				assert.truthy(h.has("identity_in_doubt"))
				assert.are.same({ false, "identity in doubt: 00:53:D2 announced at 10.0.2.180" },
					{ h.d:writes_allowed() })
				assert.are.equal(A12, h.d:pin_mac()) -- the unit at the old address is never adopted
				h.d:heard({ entry() }, {})
				assert.truthy(h.has("identity_confirmed"))
				assert.is_true((h.d:writes_allowed()))
			end)

		it("DF9, T2: a name that changed between polls stops writes until an mDNS answer confirms", function()
			local h = picked()
			h.d:poll_result(true, { name = "Thermostat A" })
			h.d:poll_result(true, { name = "Room B" })
			assert.are.same({ false, "identity in doubt: the name changed from \"Thermostat A\" to \"Room B\"" },
				{ h.d:writes_allowed() })
			h.d:heard({ entry({ name = "Room B" }) }, {})
			assert.is_true((h.d:writes_allowed()))
		end)

		it("B1, DF4, DF9: the pinned MAC at another address while polls answer: doubt, writes stop, nothing moves",
			function()
				local h = picked()
				h.web[B_IP .. ":80"] = GOOD
				h.d:heard({ entry({ address = B_IP }) }, {})
				assert.truthy(h.has("identity_in_doubt"))
				local why = "identity in doubt: the picked thermostat announced at 10.0.2.181 port 80"
				assert.are.same({ false, why }, { h.d:writes_allowed() })
				assert.are.equal(why, h.d:status())
				assert.are.same({ A_IP, 80 }, { h.d:target() })
				assert.are.same({}, h.moved)
				assert.is_nil(h.has("address_changed"))
			end)

		it("B1, DF6: a typed address is never overridden by an announcement, online or offline", function()
			local h = picked()
			h.web[B_IP .. ":80"] = GOOD
			h.d:typed(B_IP, nil)
			h.d:heard({ entry() }, {})
			assert.are.same({ B_IP, 80 }, { h.d:target() })
			fail_polls(h.d, 3)
			h.d:heard({ entry() }, {})
			assert.are.same({ B_IP, 80 }, { h.d:target() })
			assert.are.same({}, h.moved)
		end)

		it("M1, DF9: a full list does not switch off the check for another MAC at the polled address", function()
			local h = picked()
			for i = 1, discovery.MAX_ROWS do
				h.d:heard({ entry({ mac = string.format("00:00:5E:00:53:%02X", i), address = B_IP, name = "F" .. i,
					ttl = 4500 }) }, {})
			end
			h.d:heard({ entry({ mac = B_MAC, name = "Thermostat B" }) }, {})
			assert.are.same({ false, "identity in doubt: 00:53:D2 announced at 10.0.2.180" }, { h.d:writes_allowed() })
		end)

		it("M3, DF6, DF9: a typed host name on a pinned device does not leave it read-only", function()
			local h = picked()
			h.web["tstat.local:80"] = GOOD
			h.d:typed("tstat.local", nil)
			assert.is_true((h.d:writes_allowed()))
			for _ = 1, 20 do
				h.d:heard({ entry() }, {})
				h.clock.advance(180000)
			end
			assert.is_true((h.d:writes_allowed()))
			h.d:poll_result(true, { name = "Thermostat A" })
			h.d:poll_result(true, { name = "Room B" }) -- the name check still runs
			assert.is_false((h.d:writes_allowed()))
		end)

		it("DF9, T14: nothing is written to an address whose last GET / did not match", function()
			local h = picked()
			h.web[B_IP .. ":80"] = { model = "PRINTER" }
			h.d:typed(B_IP, nil)
			assert.are.same({ B_IP, 80 }, { h.d:target() }) -- polled: a typed address wins (DF6)
			assert.are.same({ false, "not confirmed at 10.0.2.181" }, { h.d:writes_allowed() })
		end)

		it("T2: the swap trace: two thermostats trade addresses", function()
			local h = picked()
			h.web[B_IP .. ":80"] = GOOD
			-- Before: A at .180 (picked), B at .181. The leases swap; B announces first.
			h.d:heard({ entry({ mac = B_MAC, address = B_IP, name = "Thermostat B" }) }, {})
			assert.is_true((h.d:writes_allowed()))
			h.d:heard({ entry({ mac = B_MAC, address = A_IP, name = "Thermostat B" }) }, {})
			assert.is_false((h.d:writes_allowed()))
			h.d:poll_result(true, { name = "Thermostat B" }) -- polls at .180 now reach B
			h.d:heard({ entry({ address = B_IP }) }, {})
			assert.are.equal(A12, h.d:pin_mac())
			assert.are.same({ A_IP, 80 }, { h.d:target() }) -- nothing moves while polls answer (B1)
			assert.is_false((h.d:writes_allowed()))
			-- The dealer picks A where it is announced now; the same MAC, so no reset.
			local row
			for _, text in ipairs(h.d:rows()) do
				if text:find(B_IP, 1, true) and text:find("00:53:D1", 1, true) then
					row = text
				end
			end
			local ok
			h.d:pick(row, function(r) ok = r end)
			assert.is_true(ok)
			assert.are.same({ B_IP, 80 }, { h.d:target() })
			assert.is_true((h.d:writes_allowed()))
			assert.are.same({}, h.resets)
		end)
	end)

	describe("DF10 a different pick starts clean (T1)", function()
		it("DF10, T1: a replaced thermostat is never followed; picking it resets the engine", function()
			local h = picked()
			fail_polls(h.d, 3)
			h.web[A_IP .. ":80"] = GOOD
			h.d:heard({ entry({ mac = B_MAC, name = "New unit" }) }, {}) -- the new unit at the old address
			assert.are.equal(A12, h.d:pin_mac())
			assert.are.same({}, h.moved)
			h.d:pick(B_MAC)
			assert.are.equal(B12, h.d:pin_mac())
			assert.are.same({ "new thermostat" }, h.resets)
		end)

		it("DF10: picking the same MAC again does not reset", function()
			local h = picked()
			h.d:pick(A_MAC)
			assert.are.same({}, h.resets)
		end)
	end)

	describe("DF11 firmware and API version", function()
		it("DF11, T5: a firmware change is logged and fires an event", function()
			local h = picked()
			h.d:heard({ entry({ firmware = "4.2.0" }) }, {})
			assert.are.same({ from = "4.1.6", to = "4.2.0" }, h.has("firmware_changed"))
			assert.are.equal("4.2.0", h.d:info().firmware)
			assert.is_true((h.d:writes_allowed()))
		end)

		it("DF11, T5: another api_ver stops writes until it is accepted; reads go on", function()
			local h = picked()
			h.d:heard({ entry({ api_ver = "2" }) }, {})
			assert.are.same({ from = 1, to = 2 }, h.has("api_version_changed"))
			assert.are.same({ false, "API version 2: writes stop until it is accepted" }, { h.d:writes_allowed() })
			assert.are.same({ A_IP, 80 }, { h.d:target() })
			assert.is_false(h.d:accept_api(3))
			assert.is_true(h.d:accept_api("2"))
			assert.is_true((h.d:writes_allowed()))
			assert.are.equal(2, h.saved.accepted_api)
		end)

		it("DF11: a missing required key is \"API changed\", handled as offline", function()
			local h = picked()
			h.d:poll_result(false, "api_changed")
			assert.are.same({ false, "API changed" }, { h.d:writes_allowed() })
			assert.are.equal("API changed", h.d:status())
			assert.are.equal(1, h.clock.pending() - 1) -- the follow ladder is armed
		end)

		it("DF11, T7: still announced at its address while HTTP is refused: the Local API toggle", function()
			local h = picked()
			fail_polls(h.d, 3, "refused")
			h.d:heard({ entry() }, {})
			assert.are.equal("on the network, Local API not answering: Settings > Wi-Fi > Local API", h.d:status())
		end)
	end)

	describe("lifecycle", function()
		it("T8: a factory reset is offline then back, with no reset of the engine by discovery", function()
			local h = picked()
			fail_polls(h.d, 5)
			h.clock.advance(20 * 60000)
			h.d:poll_result(true, { name = "Thermostat A" })
			assert.are.equal("online", h.d:status())
			assert.are.same({}, h.resets)
		end)

		it("T11: a restart's goodbye and new announcement keep the pin, online", function()
			local h = picked()
			h.d:heard({}, { "thermostat a" })
			h.d:heard({ entry() }, {})
			assert.are.equal(A12, h.d:pin_mac())
			assert.is_true((h.d:writes_allowed()))
		end)

		it("T12: Wi-Fi loss: offline, then a good poll is online again at the same address", function()
			local h = picked()
			fail_polls(h.d, 4)
			h.d:poll_result(true, {})
			assert.are.same({ A_IP, 80 }, { h.d:target() })
			assert.is_true((h.d:writes_allowed()))
		end)

		it("T13: after a restart of the driver the kept pin is read with GET / before any write", function()
			local h = harness()
			h.kept = { mac = A12, address = A_IP, port = 80, model = "ONETOUCH", api_ver = 1, firmware = "4.1.6" }
			h.defer = true
			h.d:start()
			assert.are.same({ A_IP, 80 }, { h.d:target() })
			assert.are.same({ false, "not confirmed at 10.0.2.180" }, { h.d:writes_allowed() })
			h.deferred()
			assert.is_true((h.d:writes_allowed()))
		end)

		it("a kept pin that is not one is dropped", function()
			local h = harness()
			h.kept = { mac = 7, address = { "x" } }
			h.d:start()
			assert.is_nil(h.d:target())
			assert.are.equal("no thermostat picked: none found on the network yet", h.d:status())
		end)

		it("m2: a GET / that never calls back does not block later follows", function()
			local h = picked()
			fail_polls(h.d, 3)
			h.web[B_IP .. ":80"] = GOOD
			h.defer = true
			h.d:heard({ entry({ address = B_IP }) }, {}) -- its callback is lost
			h.defer = false
			h.clock.advance(31000)
			h.d:heard({ entry({ address = B_IP }) }, {})
			assert.are.same({ B_IP, 80 }, { h.d:target() })
		end)

		it("m3: ports up to 65535 are taken, from the record and typed", function()
			assert.are.equal(10080, discovery.thermostat(entry({ port = 10080 })).port)
			assert.is_nil(discovery.thermostat(entry({ port = 65536 })))
			local h = picked()
			h.web[A_IP .. ":65535"] = GOOD
			h.d:typed(A_IP, "65535")
			assert.are.same({ A_IP, 65535 }, { h.d:target() })
		end)

		it("m4, T9: a goodbye removes only the row of that record", function()
			local h = harness()
			h.d:start()
			h.d:heard({ entry({ mac = B_MAC, address = B_IP, name = "a,b" }),
				entry({ mac = "00:00:5E:00:53:D3", address = B_IP, name = "a?b" }) }, {})
			h.d:heard({}, { "a,b" })
			local rows = h.d:rows()
			assert.are.equal(1, #rows)
			assert.truthy(rows[1]:find("00:53:D3", 1, true))
		end)

		it("m5: a pinned-MAC record that was not followed leaves the pinned row as it was", function()
			local h = picked()
			h.clock.advance(400000)
			h.d:heard({ entry({ address = FAR_IP, name = "Forged" }) }, {})
			local rows = h.d:rows()
			assert.are.equal("Thermostat A (ONETOUCH) 10.0.2.180 00:53:D1 picked; not announced since 6 min ago", rows[1])
			assert.are.equal("Thermostat A", h.d:info().name)
		end)

		it("m6: after stop() nothing re-arms a timer or asks", function()
			local h = picked()
			h.d:stop()
			local asks = h.asks
			fail_polls(h.d, 3)
			h.d:heard({ entry({ mac = B_MAC }) }, {})
			assert.are.equal(0, h.clock.pending())
			assert.are.equal(asks, h.asks)
		end)

		it("a clock that goes back does not keep a row for ever", function()
			local h = harness()
			h.d:start()
			h.clock.t = 10000000
			h.d:heard({ entry({ mac = B_MAC, address = B_IP, name = "B" }) }, {})
			h.clock.t = 0
			h.d:rows()
			h.clock.advance(3 * 120 * 1000 + 1000)
			assert.are.same({}, h.d:rows())
		end)

		it("stop() voids a GET / in flight and cancels the timers", function()
			local h = harness()
			h.d:start()
			h.d:heard({ entry() }, {})
			h.defer = true
			local called = false
			h.d:pick(A_MAC, function() called = true end)
			h.d:stop()
			h.deferred()
			assert.is_false(called)
			assert.are.equal(0, h.clock.pending())
		end)

		it("never raises when every option is missing", function()
			local d = discovery.new()
			d:start()
			d:heard({ entry() }, { "thermostat a" })
			d:pick(A_MAC)
			d:poll_result(false, "timeout")
			d:typed(A_IP, 80)
			assert.are.equal("not confirmed at 10.0.2.180", d:status())
			d:stop()
		end)
	end)
end)
