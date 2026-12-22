-- Development only (docs/dev-loop.md): a release package leaves out every file named devcmds*. The commands here
-- are reached by a signed `execute` command alone (tools/devctl.py run), never through the dispatch table.
--
-- Dev Probe Mdns (#67): which socket on a controller hears the thermostat's mDNS answer. The thermostat answers
-- every question by multicast to 224.0.0.251:5353 and never to the asking port (measured, #67), so the probe opens
-- one socket per variant, asks, and counts what arrives for ten seconds. Calls used, all from the API reference:
--   C4:CreateNetworkConnection (32_serial_network_device/_1), C4:NetPortOptions (_25, MIRROR_UDP_PORT),
--   C4:NetConnect (_23), C4:SendToNetwork (_20), C4:NetDisconnect (_24), OnConnectionStatusChanged (_27),
--   ReceivedFromNetwork (_15), C4:CreateServer / C4:DestroyServer / OnServerStatusChanged / OnServerDataIn
--   (33_server_sockets/_2, _3, _5), C4:PortInUse (9_helper/_13.5), C4:SetTimer, C4:GetTime (34_timer).
--
--   tools/devctl.py run "Dev Probe Mdns" VARIANT=multicast   (or udp, mirror, mirror_multicast, server)
--   optional: BINDING=6011 (default: a fresh id per run of the Lua, 6011 up), SECONDS=10
local mdns = require("dk.mdns")

local M = {}

local VARIANTS = {
	multicast = { kind = "MULTICAST" },                       -- what dk/mdns.lua does today
	udp = { kind = "UDP" },                                   -- the sibling Hue driver's working search
	mirror = { kind = "UDP", mirror = true },                 -- source port 5353
	mirror_multicast = { kind = "MULTICAST", mirror = true },
	server = { kind = "UDP", server = true },                 -- a UDP server on 5353 listens, a UDP binding asks
}

local runs = {}      -- binding -> run
local server = nil   -- the run whose server listens on 5353
local next_binding = 6011

local function say(fmt, ...)
	local ok, text = pcall(string.format, fmt, ...)
	print("[daikin info] probe: " .. (ok and text or tostring(fmt)))
end

local function call(what, fn)
	local ok, a, b = pcall(fn)
	if ok then
		say("%s -> %s%s", what, tostring(a), b ~= nil and (", " .. tostring(b)) or "")
	else
		say("%s RAISED: %s", what, tostring(a))
	end
	return ok, a, b
end

-- What one datagram is, without its MAC or its name.
local function describe(data)
	local ok, entries, why = pcall(mdns.parse, data)
	if not ok or type(entries) ~= "table" then
		return string.format("%d bytes, not read (%s)", #tostring(data), tostring(ok and why or entries)), false
	end
	local models = {}
	local ours = false
	for _, e in ipairs(entries) do
		local model = type(e.txt) == "table" and e.txt.model or nil
		models[#models + 1] = tostring(model or "?") .. "@" .. tostring(e.address)
		if model == "ONETOUCH" then ours = true end
	end
	return string.format("%d bytes, %d entries [%s]%s", #data, #entries, table.concat(models, " "),
		#entries == 0 and (" why=" .. tostring(why)) or ""), ours
end

local function heard(run, via, data, from)
	run.n = run.n + 1
	local text, ours = describe(data)
	if ours then run.ours = run.ours + 1 end
	if run.n <= 12 or ours then
		say("%s heard #%d via %s at +%d ms from %s: %s%s", run.name, run.n, via, C4:GetTime() - run.t0, tostring(from),
			text, ours and "  <== THE THERMOSTAT" or "")
	end
end

local function finish(run)
	say("%s done: %d datagrams, %d from a ONETOUCH, statuses [%s]", run.name, run.n, run.ours,
		table.concat(run.statuses, " "))
	call(run.name .. " NetDisconnect", function() return C4:NetDisconnect(run.binding, mdns.PORT) end)
	if run.server then
		call(run.name .. " DestroyServer", function() return C4:DestroyServer(mdns.PORT) end)
		server = nil
	end
	run.done = true
end

function M.probe(params)
	params = type(params) == "table" and params or {}
	local name = tostring(params.VARIANT or "multicast")
	local v = VARIANTS[name]
	if not v then error("VARIANT is multicast, udp, mirror, mirror_multicast or server, not " .. name) end
	local binding = tonumber(params.BINDING) or next_binding
	next_binding = math.max(next_binding, binding) + 1
	local seconds = math.min(tonumber(params.SECONDS) or 10, 120)
	local run = { name = name, binding = binding, n = 0, ours = 0, statuses = {}, t0 = C4:GetTime(), server = v.server }
	runs[binding] = run
	say("%s starts on binding %d (%s%s) for %d s", name, binding, v.kind, v.mirror and ", MIRROR_UDP_PORT" or "", seconds)
	call("PortInUse(5353)", function() return C4:PortInUse(mdns.PORT) end)
	if v.server then
		server = run
		call("CreateServer(5353, '', true, 'probe')", function() return C4:CreateServer(mdns.PORT, "", true, "probe") end)
	end
	call("CreateNetworkConnection", function() return C4:CreateNetworkConnection(binding, mdns.GROUP) end)
	if v.mirror then
		call("NetPortOptions MIRROR_UDP_PORT", function()
			return C4:NetPortOptions(binding, mdns.PORT, v.kind, { MIRROR_UDP_PORT = true })
		end)
	end
	call("NetConnect", function() return C4:NetConnect(binding, mdns.PORT, v.kind) end)
	for _, ms in ipairs({ 1500, 2500 }) do
		C4:SetTimer(ms, function()
			if run.done then return end
			call(string.format("%s question at +%d ms", name, C4:GetTime() - run.t0), function()
				return C4:SendToNetwork(binding, mdns.PORT, mdns.query())
			end)
		end, false)
	end
	C4:SetTimer(seconds * 1000, function() finish(run) end, false)
end

-- From driver.lua's entry points. Each answers true when the event was the probe's.
function M.status_changed(binding, port, status)
	local run = runs[tonumber(binding)]
	if not run then return false end
	run.statuses[#run.statuses + 1] = string.format("%s@+%d", tostring(status), C4:GetTime() - run.t0)
	say("%s OnConnectionStatusChanged(%s, %s, %s)", run.name, tostring(binding), tostring(port), tostring(status))
	return true
end

function M.received(binding, _, data, from)
	local run = runs[tonumber(binding)]
	if not run then return false end
	if not run.done then heard(run, "binding", data, from) end
	return true
end

function M.server_status(port, status, identifier)
	say("OnServerStatusChanged(%s, %s, %s)", tostring(port), tostring(status), tostring(identifier))
end

function M.server_data(_, data, address, port)
	if server and not server.done then heard(server, "server", data, tostring(address) .. ":" .. tostring(port)) end
end

-- Dev Presets (#83, stage 1 of #80): what a driver can do with presets on OS 3.4.2. Calls used:
--   C4:SendToProxy (API 25_proxy; "NOTIFY" as in TS 125/_70-CAN_PRESET), C4:GetDeviceID (22_miscellaneous),
--   C4:GetProxyDevicesById (25_proxy/_2), C4:SendToDevice (32_serial_network_device/_19, the path a public
--   driver uses for PRESET_EVENT_ADD), PRESET_ADD and PRESET_DELETE (TS 130/_80, _90), PRESET_FIELDS_CHANGED
--   (TS 120/_260). What comes back is SET_PRESETS, logged by dk/proxy.lua.
--
--   tools/devctl.py run "Dev Presets" ON=true          (or ON=false)
--   tools/devctl.py run "Dev Preset Add" NAME=Test HEAT=68 COOL=78 VIA=device   (or VIA=proxy)
--   tools/devctl.py run "Dev Preset Delete" NAME=Test VIA=device
local PROXY_BINDING = 5001

local FIELDS = '<preset_fields>'
	.. '<field id="heat_setpoint_f" type="number" label="Heat" min="50" max="86" res="1"/>'
	.. '<field id="cool_setpoint_f" type="number" label="Cool" min="54" max="90" res="1"/>'
	.. '</preset_fields>'

local function proxy_ids()
	local ok, a, b, c = pcall(C4.GetProxyDevicesById, C4, C4:GetDeviceID())
	say("GetProxyDevicesById -> %s, %s, %s, %s", tostring(ok), tostring(a), tostring(b), tostring(c))
	return ok and tonumber(a) or nil
end

local function to_proxy(command, params, via)
	if via == "proxy" then
		return call("SendToProxy " .. command, function()
			return C4:SendToProxy(PROXY_BINDING, command, params, "COMMAND")
		end)
	end
	local id = proxy_ids()
	if not id then
		say("%s not sent: no proxy device id", command)
		return false
	end
	return call("SendToDevice " .. id .. " " .. command, function() return C4:SendToDevice(id, command, params) end)
end

function M.presets(params)
	local on = tostring(params and params.ON or "true") == "true"
	local flag = on and "True" or "False"
	call("DYNAMIC_CAPABILITIES_CHANGED CAN_PRESET=" .. flag, function()
		return C4:SendToProxy(PROXY_BINDING, "DYNAMIC_CAPABILITIES_CHANGED",
			{ CAN_PRESET = flag, CAN_PRESET_SCHEDULE = flag }, "NOTIFY")
	end)
	if on then
		call("PRESET_FIELDS_CHANGED", function()
			return C4:SendToProxy(PROXY_BINDING, "PRESET_FIELDS_CHANGED", { XML = FIELDS }, "NOTIFY")
		end)
	end
end

local function whole(v, default)
	v = tonumber(v)
	return v and math.floor(v + 0.5) or default
end

function M.preset_add(params)
	params = params or {}
	local name = tostring(params.NAME or "Test")
	local fields = string.format('<preset_fields><field id="heat_setpoint_f" value="%d"/>'
		.. '<field id="cool_setpoint_f" value="%d"/></preset_fields>', whole(params.HEAT, 68), whole(params.COOL, 78))
	to_proxy("PRESET_ADD", { NAME = name, PRESET_FIELDS = fields }, params.VIA)
end

function M.preset_delete(params)
	params = params or {}
	to_proxy("PRESET_DELETE", { NAME = tostring(params.NAME or "Test") }, params.VIA)
end

-- Dev Find Driver: devices whose driver file name contains DRIVER (reads only).
function M.find_driver(params)
	local want = tostring(params and params.DRIVER or ""):lower()
	local ok, devices = pcall(C4.GetDevices, C4, {})
	if not ok or type(devices) ~= "table" then say("GetDevices failed: %s", tostring(devices)) return end
	for id, info in pairs(devices) do
		local file = type(info) == "table" and tostring(info.driverFileName or "") or ""
		if file:lower():find(want, 1, true) then
			say("driver match: device %s \"%s\" driver %s room \"%s\"", tostring(id), tostring(info.deviceName), file,
				tostring(info.roomName))
		end
	end
end

-- Dev Find Device (#94): a device's id and its variables, for setting up a sensor slot by variable watch (design 5,
-- SG3, SG15). Reads only. Calls: C4:GetDevices (API 22_miscellaneous/_9), C4:GetDeviceVariables (_12).
--   tools/devctl.py run "Dev Find Device" NAME="part of the device's name"
function M.find_device(params)
	local want = tostring(params and params.NAME or ""):lower()
	if want == "" then
		say("Dev Find Device: give NAME")
		return
	end
	local ok, devices = pcall(C4.GetDevices, C4, {})
	if not ok or type(devices) ~= "table" then
		say("GetDevices failed: %s", tostring(devices))
		return
	end
	local found = 0
	for id, info in pairs(devices) do
		local name = type(info) == "table" and tostring(info.deviceName or "") or ""
		if name:lower():find(want, 1, true) then
			found = found + 1
			say("device %s \"%s\" driver %s room \"%s\"", tostring(id), name, tostring(info.driverFileName),
				tostring(info.roomName))
			local okv, vars = pcall(C4.GetDeviceVariables, C4, tonumber(id))
			if okv and type(vars) == "table" then
				for vid, v in pairs(vars) do
					if type(v) == "table" then
						say("  variable %s %s = %s", tostring(vid), tostring(v.name), tostring(v.value))
					else
						say("  variable %s = %s", tostring(vid), tostring(v))
					end
				end
			else
				say("  GetDeviceVariables failed: %s", tostring(vars))
			end
			if found >= 10 then break end
		end
	end
	say("Dev Find Device %q: %d device(s)", want, found)
end

-- Dev Property Attribs (#100): hide (HIDE=1) or show (HIDE=0) a property in Composer, and print a property's value.
-- Calls: C4:SetPropertyAttribs (API 24_properties/_4), never in OnDriverInit.
function M.property_attribs(params)
	params = params or {}
	local name = tostring(params.NAME or "")
	if params.HIDE ~= nil then
		local ok, err = pcall(C4.SetPropertyAttribs, C4, name, tonumber(params.HIDE) or 0)
		say("SetPropertyAttribs(%q, %s): %s", name, tostring(params.HIDE), ok and "ok" or tostring(err))
	end
	say("property %q = %q", name, tostring(Properties and Properties[name]))
end

-- Dev Proxy Map (#100): how a proxy device id leads to its protocol device. Reads only.
--   tools/devctl.py run "Dev Proxy Map" ID=<proxy id>
function M.proxy_map(params)
	local id = tonumber(params and params.ID)
	if not id then say("Dev Proxy Map: give ID") return end
	local function show(what, fn)
		local ok, r = pcall(fn)
		if type(r) == "table" then
			local parts = {}
			for k, v in pairs(r) do parts[#parts + 1] = tostring(k) .. "=" .. tostring(v) end
			r = "{" .. table.concat(parts, ",") .. "}"
		end
		say("%s -> %s %s", what, ok and "ok" or "raised", tostring(r))
	end
	for _, b in ipairs({ 5001, 1 }) do
		show("GetBoundProviderDevice(" .. id .. "," .. b .. ")", function() return C4:GetBoundProviderDevice(id, b) end)
		show("GetBoundConsumerDevices(" .. id .. "," .. b .. ")", function() return C4:GetBoundConsumerDevices(id, b) end)
		show("GetBoundConsumerDevices(" .. (id - 1) .. "," .. b .. ")",
			function() return C4:GetBoundConsumerDevices(id - 1, b) end)
	end
	local ok, devices = pcall(C4.GetDevices, C4, {})
	if ok and type(devices) == "table" then
		for _, d in ipairs({ id, id - 1 }) do
			local info = devices[d] or devices[tostring(d)]
			if type(info) == "table" then
				local parts = {}
				for k, v in pairs(info) do parts[#parts + 1] = tostring(k) .. "=" .. tostring(v) end
				table.sort(parts)
				say("GetDevices[%d]: %s", d, table.concat(parts, " "))
			end
		end
	end
	show("GetProxyDevicesById(" .. (id - 1) .. ")", function() return C4:GetProxyDevicesById(id - 1) end)
end

-- Dev Page (#118): show the Properties page as a release does, or the development one again; a reload restores it.
--   tools/devctl.py run "Dev Page" KIND=release   (or dev)
function M.page(params)
	local kind = tostring(params and params.KIND or "")
	if (kind ~= "release" and kind ~= "dev") or type(M.set_page) ~= "function" then
		say("Dev Page: give KIND=release or KIND=dev")
		return
	end
	M.set_page(kind)
	pcall(C4.SetPropertyAttribs, C4, "Dev Server", kind == "release" and 1 or 0) -- a release has no such row
	say("the Properties page is the %s one", kind)
end

M.commands = {
	Dev_Page = M.page,
	Dev_Probe_Mdns = M.probe,
	Dev_Presets = M.presets,
	Dev_Preset_Add = M.preset_add,
	Dev_Preset_Delete = M.preset_delete,
	Dev_Find_Device = M.find_device,
	Dev_Find_Driver = M.find_driver,
	Dev_Property_Attribs = M.property_attribs,
	Dev_Proxy_Map = M.proxy_map,
}

return M
