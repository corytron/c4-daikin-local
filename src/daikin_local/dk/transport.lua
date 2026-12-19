-- Daikin One Local Thermostat (community): plain HTTP to the thermostat over C4:url (docs/design.md
-- sections 3 and 7). Copyright 2026 Cory Fair. Licensed under the Apache License, Version 2.0.
--
-- The thin DriverWorks side of dk.client. Its request pattern is ported from the owner's Modern
-- Forms fan driver (corytron/c4-modernforms-driver@811bd93 src/modernforms_fan/fan/transport.lua):
-- a C4:url transfer with SetOptions timeout, connect_timeout and fail_on_error false; OnHeaders
-- refusing a redirect (C4:url would follow it by itself), a Content-Length over the cap and a
-- compressed body; OnBodyChunk gathering the body under the cap; OnDone classifying the result
-- under pcall. Returning true from OnHeaders or OnBodyChunk aborts the transfer [verified there:
-- API 35_url/_9-OnHeaders, 35_url/_7-OnBodyChunk; hardware OS 3.4.2]. Cancel() is never relied on
-- (it does not end an active transfer on OS 3.4.2, the Hue project's measurement). Pacing, the
-- one-in-flight rule and the guard timeout are dk.client's; this module only carries one request.
--
--   local transport = require("dk.transport")
--   local t = transport.new({ url = function() return C4:url() end, log = fn(level, text) })
--   t:set_target(address, port)       -- an IPv4 address and a port (DF2: the record's or a typed one)
--   t.request(method, path, body, done)  -- the function dk.client takes as its `transport`
--
-- done(status, body) for an HTTP answer (any status; the body as text, "" when there is none), or
-- done(nil, nil, err, detail) with err "timeout", "connect", "refused" (redirect, too big,
-- compressed, a path or method not allowed) or "no_target". Only `GET /`, `GET /query/info` and
-- `POST /control` (a form-encoded body: the thermostat reads no JSON body, section 2.1) are sent.

local transport = {}

transport.TIMEOUT_S = 5          -- the whole transfer; answers took 12 to 157 ms (section 2.1)
transport.CONNECT_TIMEOUT_S = 3
transport.MAX_BODY_BYTES = 16384 -- a /query/info answer is well under 1 KiB
transport.ALLOWED = { ["GET /"] = true, ["GET /query/info"] = true, ["POST /control"] = true }

local FORM = { ["Content-Type"] = "application/x-www-form-urlencoded" }

local function text_of(value)
	local s = tostring(value or ""):gsub("[%c]", " ")
	return #s > 200 and (s:sub(1, 200) .. "...") or s
end

local function say(self, level, fmt, ...)
	if self._log then
		pcall(self._log, level, string.format(fmt, ...))
	end
end

-- An IPv4 address in dotted quads, each 0 to 255, or nil.
local function ipv4(address)
	if type(address) ~= "string" then
		return nil
	end
	local a, b, c, d = address:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
	if not a then
		return nil
	end
	for _, part in ipairs({ a, b, c, d }) do
		-- no leading zero: the HTTP library would read 010 as octal
		if #part > 3 or tonumber(part) > 255 or (#part > 1 and part:sub(1, 1) == "0") then
			return nil
		end
	end
	if tonumber(a) == 0 then
		return nil
	end
	return address
end
transport.ipv4 = ipv4

-- A header's value by its name in any case, or nil (a list is read as its first).
local function header_of(headers, wanted)
	if type(headers) ~= "table" then
		return nil
	end
	for name, value in pairs(headers) do
		if type(name) == "string" and name:lower() == wanted then
			if type(value) == "table" then
				value = value[1]
			end
			return type(value) == "string" and value or nil
		end
	end
	return nil
end

local function timed_out(err_code, err_msg)
	if err_code == 28 then -- curl's "operation timed out"
		return true
	end
	local text = type(err_msg) == "string" and err_msg:lower() or ""
	return text:find("timed out", 1, true) ~= nil or text:find("timeout", 1, true) ~= nil
end

-- OnHeaders, once per response: true aborts the transfer.
local function check_headers(entry, response)
	if entry.refused then
		return true
	end
	local code = type(response) == "table" and tonumber(response.code) or nil
	if code and code >= 300 and code <= 399 then
		entry.refused = string.format("a redirect (HTTP %d); not followed", code)
		return true
	end
	local headers = type(response) == "table" and response.headers or nil
	local length = header_of(headers, "content-length")
	length = length and length:gsub("%s", "")
	if length and length:find("^%d+$") and tonumber(length) > transport.MAX_BODY_BYTES then
		entry.refused = string.format("the answer is over %d bytes", transport.MAX_BODY_BYTES)
		return true
	end
	local encoding = header_of(headers, "content-encoding")
	encoding = encoding and encoding:gsub("%s", ""):lower()
	if encoding and encoding ~= "" and encoding ~= "identity" then
		entry.refused = "the answer is compressed"
		return true
	end
	entry.parts, entry.bytes, entry.chunked = {}, 0, false
	return false
end

-- OnBodyChunk: the body is gathered here, under the cap; true aborts the transfer.
local function take_chunk(entry, chunk)
	if entry.refused then
		return true
	end
	if type(chunk) ~= "string" then
		return false
	end
	entry.bytes = (entry.bytes or 0) + #chunk
	if entry.bytes > transport.MAX_BODY_BYTES then
		entry.refused = string.format("the answer is over %d bytes", transport.MAX_BODY_BYTES)
		entry.parts = nil
		return true
	end
	entry.parts = entry.parts or {}
	entry.parts[#entry.parts + 1] = chunk
	entry.chunked = true
	return false
end

-- The result of a finished transfer: status, body or nil, nil, err, detail.
local function classify(entry, responses, err_code, err_msg)
	if entry.refused then
		return nil, nil, "refused", entry.refused
	end
	if type(responses) == "table" then -- a redirect among the responses, in case the abort was not honoured
		for _, response in ipairs(responses) do
			local code = type(response) == "table" and tonumber(response.code)
			if code and code >= 300 and code <= 399 then
				return nil, nil, "refused", string.format("a redirect (HTTP %d); not followed", code)
			end
		end
	end
	err_code = tonumber(err_code) or 0
	if err_code ~= 0 then
		local kind = timed_out(err_code, err_msg) and "timeout" or "connect"
		return nil, nil, kind, string.format("transfer error %d: %s", err_code, text_of(err_msg))
	end
	local response = type(responses) == "table" and responses[#responses] or nil
	if type(response) ~= "table" or type(response.code) ~= "number" then
		return nil, nil, "connect", "no response"
	end
	local body = entry.chunked and table.concat(entry.parts) or response.body
	if type(body) ~= "string" then
		body = ""
	end
	if #body > transport.MAX_BODY_BYTES then
		return nil, nil, "refused", string.format("the answer is over %d bytes", transport.MAX_BODY_BYTES)
	end
	return response.code, body
end

local function deliver(self, done, ...)
	local ok, err = pcall(done, ...)
	if not ok then
		say(self, "error", "dk.transport: the answer handler raised: %s", text_of(err))
	end
end

local function guarded(self, entry, fn, ...)
	local ok, abort = pcall(fn, entry, ...)
	if ok then
		return abort == true
	end
	say(self, "error", "dk.transport: the answer guard raised: %s", text_of(abort))
	entry.refused = entry.refused or "the answer could not be checked"
	return true
end

local function on_done(self, entry, done, responses, err_code, err_msg)
	if entry.finished then
		return
	end
	entry.finished = true
	local ok, status, body, err, detail = pcall(classify, entry, responses, err_code, err_msg)
	entry.parts = nil
	if not ok then
		status, body, err, detail = nil, nil, "connect", "unreadable transfer result: " .. text_of(status)
	end
	deliver(self, done, status, body, err, detail)
end

local function send(self, method, path, body, done)
	if not transport.ALLOWED[tostring(method) .. " " .. tostring(path)] then
		return deliver(self, done, nil, nil, "refused", "not an allowed request: " .. text_of(method) .. " "
			.. text_of(path))
	end
	if not self.address then
		return deliver(self, done, nil, nil, "no_target", "no thermostat address")
	end
	local entry = {}
	local transfer = self._url()
	transfer:SetOptions({
		timeout = self.timeout,
		connect_timeout = transport.CONNECT_TIMEOUT_S,
		fail_on_error = false,
	})
	transfer:OnHeaders(function(_, response)
		return guarded(self, entry, check_headers, response)
	end)
	transfer:OnBodyChunk(function(_, _, chunk)
		return guarded(self, entry, take_chunk, chunk)
	end)
	transfer:OnDone(function(_, responses, err_code, err_msg)
		on_done(self, entry, done, responses, err_code, err_msg)
	end)
	local url = "http://" .. self.address .. ":" .. self.port .. path
	if method == "POST" then
		transfer:Post(url, body or "", FORM)
	else
		transfer:Get(url, {})
	end
end

local Transport = {}
Transport.__index = Transport

function transport.new(opts)
	opts = opts or {}
	assert(type(opts.url) == "function", "dk.transport.new needs url, a factory of C4:url() transfers")
	local self = setmetatable({ _url = opts.url, _log = opts.log, timeout = opts.timeout or transport.TIMEOUT_S },
		Transport)
	self.request = function(method, path, body, done)
		assert(type(done) == "function", "dk.transport request needs a callback")
		local ok, err = pcall(send, self, method, path, body, done)
		if not ok then
			say(self, "error", "dk.transport: could not start the request: %s", text_of(err))
			deliver(self, done, nil, nil, "connect", "could not start the request")
		end
	end
	return self
end

-- The thermostat's address and port; nil clears it (every request then fails as "no_target").
-- Answers true, or nil and why for an address that is not IPv4 or a port outside 1 to 65535.
function Transport:set_target(address, port)
	if address == nil then
		self.address, self.port = nil, nil
		return true
	end
	port = tonumber(port)
	if not ipv4(address) then
		return nil, "not an IPv4 address"
	end
	if not port or port ~= math.floor(port) or port < 1 or port > 65535 then
		return nil, "not a port"
	end
	self.address, self.port = address, port
	return true
end

return transport
