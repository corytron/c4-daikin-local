-- dk.transport: plain HTTP to the thermostat over the fake C4:url (docs/design.md sections 3 and 7).
-- Copyright 2026 Cory Fair. Licensed under the Apache License, Version 2.0.
--
-- The thermostat's address is the placeholder of docs/design.md ("Placeholders").

local fake = require("helpers.fake_c4")
local transport = require("dk.transport")

local ADDRESS = "10.0.2.180"

describe("dk.transport", function()
	local c4, t, got

	local function done(...)
		got = { n = select("#", ...), ... }
	end

	before_each(function()
		c4 = fake.install_c4({})
		got = nil
		t = transport.new({ url = function() return C4:url() end })
		assert.is_true(t:set_target(ADDRESS, 80))
	end)

	it("reads /query/info with a GET, the timeouts set and errors not raised by curl", function()
		t.request("GET", "/query/info", nil, done)
		local tr = c4.last_transfer()
		assert.equal("GET", tr.method)
		assert.equal("http://10.0.2.180:80/query/info", tr.url)
		assert.same({ timeout = 5, connect_timeout = 3, fail_on_error = false }, tr.options)
		assert.is_nil(got)
		tr:respond(200, '{"mode":3}', { ["Content-Length"] = "10" })
		assert.same({ 200, '{"mode":3}' }, { got[1], got[2] })
	end)

	it("writes /control with a form-encoded POST and hands back the empty answer", function()
		t.request("POST", "/control", "heatSetpoint=20.0&coolSetpoint=22.2", done)
		local tr = c4.last_transfer()
		assert.equal("POST", tr.method)
		assert.equal("http://10.0.2.180:80/control", tr.url)
		assert.equal("heatSetpoint=20.0&coolSetpoint=22.2", tr.data)
		assert.equal("application/x-www-form-urlencoded", tr.headers["Content-Type"])
		tr:respond(200, "", { ["content-type"] = "", ["content-length"] = "0" })
		assert.same({ 200, "" }, { got[1], got[2] })
	end)

	it("hands back any HTTP status with its body; judging it is the client's", function()
		t.request("GET", "/", nil, done)
		c4.last_transfer():respond(503, "busy")
		assert.same({ 503, "busy" }, { got[1], got[2] })
	end)

	it("gathers a body sent in chunks", function()
		t.request("GET", "/query/info", nil, done)
		local tr = c4.last_transfer()
		tr:respond_headers(200, {})
		tr:chunk('{"mode":')
		tr:chunk("3}")
		tr:done(0)
		assert.same({ 200, '{"mode":3}' }, { got[1], got[2] })
	end)

	it("sends nothing but GET /, GET /query/info and POST /control (section 7, D21)", function()
		for _, req in ipairs({
			{ "POST", "/settings" }, { "GET", "/settings" }, { "POST", "/query/info" }, { "GET", "/control" },
			{ "GET", "/query/info?x=1" }, { "DELETE", "/" }, { "GET", "//evil" },
		}) do
			got = nil
			t.request(req[1], req[2], "tempUnits=1", done)
			assert.same({ nil, nil, "refused" }, { got[1], got[2], got[3] })
		end
		assert.equal(0, #c4.transfers)
	end)

	it("fails a request with no address set", function()
		t:set_target(nil)
		t.request("GET", "/query/info", nil, done)
		assert.equal("no_target", got[3])
		assert.equal(0, #c4.transfers)
	end)

	it("takes only an IPv4 address and a port", function()
		for _, bad in ipairs({
			{ "thermostat.local", 80 }, { "10.0.2.256", 80 }, { "10.0.2", 80 }, { "10.0.2.180/24", 80 },
			{ "0010.0.2.180", 80 }, { ADDRESS, 0 }, { ADDRESS, 65536 }, { ADDRESS, 80.5 }, { ADDRESS, "x" },
			{ 7, 80 },
		}) do
			local ok, why = t:set_target(bad[1], bad[2])
			assert.is_nil(ok)
			assert.is_string(why)
		end
		assert.equal(ADDRESS, t.address) -- unchanged
		assert.is_true(t:set_target(ADDRESS, "8081"))
		t.request("GET", "/", nil, done)
		assert.equal("http://10.0.2.180:8081/", c4.last_transfer().url)
	end)

	it("tells a timeout from a refused connection", function()
		t.request("GET", "/query/info", nil, done)
		c4.last_transfer():fail(28, "Operation timed out after 5000 milliseconds")
		assert.same({ nil, nil, "timeout" }, { got[1], got[2], got[3] })
		assert.truthy(got[4]:find("transfer error 28", 1, true))
		t.request("GET", "/query/info", nil, done)
		c4.last_transfer():fail(7, "Couldn't connect to server")
		assert.equal("connect", got[3])
		t.request("GET", "/query/info", nil, done)
		c4.last_transfer():fail(6, "connection timeout")
		assert.equal("timeout", got[3])
	end)

	it("refuses a redirect, an answer over the cap and a compressed one, unread", function()
		t.request("GET", "/query/info", nil, done)
		local tr = c4.last_transfer()
		tr:redirect(302, "http://192.0.2.7/")
		assert.is_true(tr.aborted)
		assert.same({ nil, nil, "refused" }, { got[1], got[2], got[3] })
		assert.truthy(got[4]:find("redirect", 1, true))

		t.request("GET", "/query/info", nil, done)
		tr = c4.last_transfer()
		tr:respond(200, "{}", { ["Content-Length"] = tostring(transport.MAX_BODY_BYTES + 1) })
		assert.is_true(tr.aborted)
		assert.equal("refused", got[3])

		t.request("GET", "/query/info", nil, done)
		tr = c4.last_transfer()
		tr:respond_headers(200, {})
		tr:chunk(string.rep("x", transport.MAX_BODY_BYTES))
		tr:chunk("y")
		assert.is_true(tr.aborted)
		tr:done(-1)
		assert.equal("refused", got[3])

		t.request("GET", "/query/info", nil, done)
		tr = c4.last_transfer()
		tr:respond(200, "{}", { ["Content-Encoding"] = "gzip" })
		assert.equal("refused", got[3])
		assert.truthy(got[4]:find("compressed", 1, true))
	end)

	it("answers once, and keeps a raising callback away from Director", function()
		local logged = {}
		t = transport.new({ url = function() return C4:url() end, log = function(_, text) logged[#logged + 1] = text end })
		t:set_target(ADDRESS, 80)
		local calls = 0
		t.request("GET", "/query/info", nil, function()
			calls = calls + 1
			error("handler bug")
		end)
		local tr = c4.last_transfer()
		assert.has_no.errors(function() tr:respond(200, "{}") end)
		tr:done(0)
		assert.equal(1, calls)
		assert.truthy(logged[1]:find("handler raised", 1, true))
	end)

	it("answers a transfer that could not start as a failed connection", function()
		t = transport.new({ url = function() error("no transfers left") end })
		t:set_target(ADDRESS, 80)
		t.request("GET", "/query/info", nil, done)
		assert.same({ nil, nil, "connect" }, { got[1], got[2], got[3] })
	end)

	it("takes its own timeout and needs a url factory", function()
		t = transport.new({ url = function() return C4:url() end, timeout = 2 })
		t:set_target(ADDRESS, 80)
		t.request("GET", "/", nil, done)
		assert.equal(2, c4.last_transfer().options.timeout)
		assert.has_error(function() transport.new({}) end)
	end)

	it("takes no address an HTTP library could read another way", function()
		for _, address in ipairs({ "010.0.2.180", "10.00.2.180", "0.0.0.0", "0.0.2.180", "10.0.2.0180" }) do
			assert.is_nil(transport.ipv4(address))
		end
		assert.equal("10.0.2.180", transport.ipv4("10.0.2.180"))
		assert.equal("10.0.2.10", transport.ipv4("10.0.2.10"))
	end)
end)
