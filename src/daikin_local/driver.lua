-- Smarter Daikin One Thermostat: the driver's entry points (docs/design.md section 6; issue #58).
-- Copyright 2026 Cory Fair. Licensed under the Apache License, Version 2.0.
--
-- Thin on purpose (tools/lua_limits.py; K47): the thermostat proxy's translation is dk/proxy.lua, the sensor slots'
-- Control4 side dk/slots.lua, the core's `env` dk/c4env.lua, the frozen surface dk/surface.lua. The comfort engine,
-- the sensors, the client and discovery are joined behind dk/app.lua (the core). When that module is absent the
-- driver still loads, declares its proxy, answers the proxy and says so in Driver Status: it then sends nothing to
-- any thermostat.

local dispatch = require("common.dispatch")
local common_log = require("common.log")
local surface = require("dk.surface")
local proxy_mod = require("dk.proxy")
local presets_mod = require("dk.presets")
local setup = require("dk.setup")
local slots_mod = require("dk.slots")
local c4env = require("dk.c4env")

local debug_on = false

local function log(level, fmt, ...)
	if level == "debug" and not debug_on then return end
	local ok, text = pcall(string.format, fmt, ...)
	print(string.format("[daikin %s] %s", level, ok and text or fmt))
end

local function say(level, text)
	log(level, "%s", tostring(text))
end

-- Dev loop (docs/dev-loop.md), dev builds only. tools/build.sh writes common/build_kind.lua
-- ("dev" or "release") into every package and ships common/devloop.lua in --dev builds alone;
-- a release build never even looks for the module. Read afresh from the package: an answer
-- cached in package.loaded could be an earlier install's. The specs have no build_kind (nil),
-- and then the module is looked for like in a dev build. Hook ported from
-- corytron/c4-xbox-driver@d9dbb44 src/xbox_series_x/driver.lua.
local build_kind = (function()
	package.loaded["common.build_kind"] = nil
	local ok, kind = pcall(require, "common.build_kind")
	return ok and (kind == "dev" or kind == "release") and kind or nil
end)()
local devloop = nil
if build_kind ~= "release" then
	local ok, module = pcall(require, "common.devloop")
	if ok then
		devloop = module
	else
		-- Absent is expected (a build without the loop); anything else is a real error. A missing
		-- module reads "not found" under busted and "An unknown error occurred" on the controller.
		local reason = tostring(module):lower()
		if not (reason:find("not found", 1, true) or reason:find("unknown error", 1, true)) then
			print("[daikin error] common.devloop failed to load: " .. tostring(module))
		end
	end
end
-- Development commands (dk/devcmds.lua, in dev builds only): handed to the loop at every load, a reload's included
-- (docs/dev-loop.md); only a signed command reaches them.
local devcmds = nil
if devloop then
	local ok, module = pcall(require, "dk.devcmds")
	if ok and type(module) == "table" then
		devcmds = module
		pcall(devloop.set_signed_commands, module.commands)
	end
end
local late_init_done = false
local function dev_server()
	return ((Properties["Dev Server"] or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

-- The core (dk/app.lua): absent until the two halves are joined, and then the driver says so.
local app_mod = nil
do
	local ok, module = pcall(require, "dk.app")
	if ok and type(module) == "table" and type(module.new) == "function" then
		app_mod = module
	else
		log("warn", "core module dk.app not loaded: %s", tostring(module):sub(1, 120))
	end
end
local app = nil
local recheck = nil -- the hourly re-check of the watched sources (SG15)

local function status(text)
	pcall(C4.UpdateProperty, C4, surface.DRIVER_STATUS, text)
end

local function to_app(name, ...)
	if not app or type(app[name]) ~= "function" then return end
	local ok, err = pcall(app[name], app, ...)
	if not ok then log("error", "core %s failed: %s", name, tostring(err)) end
end

-- The proxy (binding 5001): notifications go out as NOTIFY (API 25_proxy/_6-SendToProxy.md). The fifth argument
-- is given only as `true`: Director refuses a call whose fifth argument is there and no boolean, nil included
-- ("5th parameter must be a boolean value", seen on a controller at the first load).
local weight_sources -- set below, once the slots exist (D33, #98)
local apply_room_sensors -- set below: Room Sensors to the slots (D35)
local proxy = proxy_mod.new({
	send = function(command, params, allow_empty)
		if allow_empty then
			C4:SendToProxy(surface.PROXY_BINDING, command, params, "NOTIFY", true)
		else
			C4:SendToProxy(surface.PROXY_BINDING, command, params, "NOTIFY")
		end
	end,
	log = say,
	-- Commands the proxy itself takes (PRESET_ADD) go to the driver's own proxy device (API 25_proxy/_2
	-- GetProxyDevicesById, 32_serial_network_device/_19 SendToDevice; measured on OS 3.4.2, #83).
	send_device = function(command, params)
		local id = tonumber((C4:GetProxyDevicesById(C4:GetDeviceID())))
		if not id then error("no proxy device") end
		C4:SendToDevice(id, command, params)
	end,
	-- The active preset's name across a reload (API 26.5_persistence).
	store = {
		get = function(key) return C4:PersistGetValue("proxy." .. key) end,
		set = function(key, value) C4:PersistSetValue("proxy." .. key, value) end,
	},
	-- The schedule's clock: the controller's local time (dk/schedule.lua; design 6.2 "Replay").
	time = os.time,
	default_hold = function() return Properties["Default Hold"] end,
	sources = function() return weight_sources() end,
	weights = function(weights, name) to_app("preset_weights", weights, name) end,
	show_units = function(u) to_app("show_units", u) end, -- Navigator's own scale for the Extras rows (D36)
})

-- This driver's own devices, never a sensor source (SG12, K31): the protocol device and its proxy.
local function own_devices()
	local own = {}
	local ok, me = pcall(C4.GetDeviceID, C4)
	if ok and me then
		own[tonumber(me)] = true
		local found, devs = pcall(C4.GetBoundConsumerDevices, C4, me, surface.PROXY_BINDING)
		if found and type(devs) == "table" then
			for id in pairs(devs) do own[tonumber(id)] = true end
		end
	end
	return own
end

local slots = slots_mod.new({
	-- SG15: the variable is looked up first (API 36_variable/_5: nil when the device or variable is not found);
	-- the register's pcall stays a second check.
	exists = function(dev, var)
		local ok, value = pcall(C4.GetDeviceVariable, C4, dev, var)
		return ok and value ~= nil
	end,
	register = function(dev, var) return (pcall(C4.RegisterVariableListener, C4, dev, var)) end,
	unregister = function(dev, var) pcall(C4.UnregisterVariableListener, C4, dev, var) end,
	own = own_devices,
	log = say,
})

-- A repeat of a watched value (the hourly re-check, an ask's re-read) goes to the core only when the value moved,
-- and then with the reserved info { last_known = true } (SG14; app.lua header).
local function slot_event(e)
	if not e then return end
	if e.kind == "value" then
		e = slots:gate(e)
		if not e then return end
		to_app("sensor_report", e.slot, e.value, e.scale, e.last_known and { last_known = true } or nil)
	elseif e.kind == "occupancy" then
		to_app("sensor_occupancy", e.slot, e.value)
	elseif e.kind == "unavailable" then
		to_app("sensor_unavailable", e.slot, e.why) -- the core fires "Sensor Source Missing" (SG15)
	end
end

local function slot_events(list)
	for _, e in ipairs(list or {}) do slot_event(e) end
end

-- One ask for the value of the provider bound to slot n (SG14; GET_SENSOR_VALUE, TS 110/_2).
local function ask_slot(n)
	pcall(C4.SendToProxy, C4, slots_mod.binding_of_slot(n), "GET_SENSOR_VALUE", {}, "COMMAND")
end

-- The core's ask (env.ask_sensor; SG6, SG14): the bound provider is asked; a watched variable is read again, its
-- answer handed back from a timer, so it reaches the core after the ask returns.
local function ask_sensor(n)
	n = tonumber(n)
	if not n or n < 1 or n > slots_mod.COUNT then return end
	if slots:is_bound(n) then return ask_slot(n) end
	local dev, var = slots:source(n)
	log("debug", "slot %d asked: watching device %s variable %s", n, tostring(dev), tostring(var))
	if not dev then return end
	pcall(C4.SetTimer, C4, 10, function()
		local ok, value = pcall(C4.GetDeviceVariable, C4, dev, var)
			if ok and value ~= nil then slot_event(slots:watched(dev, var, value, true)) end
	end)
end

-- The Properties page (D35, #100; dk/setup.lua): a release shows what a dealer decides, the rest with Advanced
-- Settings Shown; a dev build shows all. SetPropertyAttribs is never called in OnDriverInit (API 24/_4).
local used_slots = {}
local page_kind = build_kind -- which page shows; Dev Page (dk/devcmds.lua) can show a release's in a dev build
local function apply_visibility()
	if not late_init_done then return end
	for _, row in ipairs(setup.visibility(page_kind, Properties[setup.ADVANCED_PROPERTY],
		function(n) return used_slots[n] == true end)) do
		pcall(C4.SetPropertyAttribs, C4, row[1], row[2] and 1 or 0)
	end
end

-- The sources changed: the preset fields and the Extras follow (D33, D34), the core learns their names and the
-- page shows a line for each room sensor in use (D35).
local function sources_changed()
	proxy:sources_changed()
	local names, used = {}, {}
	for _, src in ipairs(weight_sources()) do
		if type(src.key) == "number" then
			names[src.key] = src.name
			used[src.key] = true
		end
	end
	to_app("source_names", names)
	local moved = false
	for n = 1, slots_mod.COUNT do
		if (used_slots[n] == true) ~= (used[n] == true) then moved = true end
	end
	used_slots = used
	if moved then apply_visibility() end
end

local function slot_bound(n, bound, other)
	local e, ask = slots:bound(n, bound, other, own_devices())
	slot_event(e)
	if ask then ask_slot(n) end
	sources_changed()
end

-- The device slot n reads: the one bound to its input, else its Slot N Device; nil when it has none.
local function slot_device(n)
	if not slots:is_bound(n) then return tonumber((slots:source(n))) end
	local me = select(2, pcall(C4.GetDeviceID, C4))
	local ok, provider = pcall(C4.GetBoundProviderDevice, C4, me, slots_mod.binding_of_slot(n))
	if ok and type(provider) == "table" then provider = next(provider) end
	return ok and tonumber(provider) or nil
end

-- The sources a preset weighs (D33, #98): the thermostat, always, and each slot with a source and a Weight other
-- than Not Used, labelled with its source's device name (API 32_serial_network_device/_6), else "Slot N".
weight_sources = function()
	local list = { { key = "t", label = "Thermostat weight", name = "Thermostat" } }
	for n = 1, slots_mod.COUNT do
		local w = Properties[string.format("Slot %d Weight", n)]
		local dev = slot_device(n)
		if tonumber(w) and dev and dev > 0 then
			local ok, name = pcall(C4.GetDeviceDisplayName, C4, dev)
			name = ok and type(name) == "string" and name ~= "" and name or string.format("Slot %d", n)
			list[#list + 1] = { key = n, label = presets_mod.cut(name, 33) .. " weight", name = presets_mod.cut(name, 40) }
		end
	end
	return list
end

-- Routes ---------------------------------------------------------------------------------------------------------

local proxy_routes = dispatch.binding(surface.PROXY_BINDING)
for command in pairs(proxy_mod.HANDLED) do
	proxy_routes[command] = function(_, params) proxy:received(command, params) end
end
-- Any other command on the proxy's binding: one info line per name (dk/proxy.lua), not dispatch's debug line.
setmetatable(proxy_routes, { __index = function(_, command)
	return function(_, params) proxy:received(command, params) end
end })
for n = 1, slots_mod.COUNT do
	local handlers = dispatch.binding(slots_mod.binding_of_slot(n))
	for _, command in ipairs({ "VALUE_INITIALIZE", "VALUE_CHANGED", "VALUE_UNAVAILABLE" }) do
		handlers[command] = function(_, params) slot_event(slots:message(n, command, params)) end
	end
end
for _, name in ipairs(surface.COMMANDS) do
	local fn = function(params) to_app("command", name, params) end
	local key = (name:gsub("%s+", "_"))
	dispatch.commands[key] = fn
	dispatch.actions[key] = fn
end
for _, name in ipairs(surface.PROXY_ACTIONS) do
	local key = (name:gsub("%s+", "_"))
	dispatch.actions[key] = function() proxy:create_presets() end
	dispatch.commands[key] = dispatch.actions[key] -- as the commands above; the dev loop runs actions this way
end
for alias, name in pairs(surface.PROGRAM_NAMES) do
	dispatch.commands[(alias:gsub("%s+", "_"))] = function() to_app("command", name, {}) end
end
local function set_debug(value)
	debug_on = value == "On"
	common_log.set_debug(debug_on) -- common.dispatch's lines too
end
dispatch.properties["Debug_Mode"] = set_debug
-- Dev Server: host:port of tools/devserver.py; empty stops the loop. A value set before late init
-- waits for it (the loop starts last there).
dispatch.properties["Dev_Server"] = function()
	if not devloop then return end
	if dev_server() == "" then devloop.stop() elseif late_init_done then devloop.start(dev_server()) end
end

-- Entry points -------------------------------------------------------------------------------------------------

function OnDriverInit()
	set_debug(Properties["Debug Mode"])
	-- A release build locks the Lua command window (as the Hue and Apple TV drivers do; AllowExecute:
	-- API 22_miscellaneous/_2-AllowExecute.md, callable in OnDriverInit). A dev build keeps the
	-- window: tools/build.sh --dev appends the call that opens it.
	if build_kind == "release" and type(C4.AllowExecute) == "function" then
		local ok, err = pcall(C4.AllowExecute, C4, false)
		if not ok then log("warn", "C4:AllowExecute(false) failed: %s", tostring(err)) end
	end
	-- Variables in OnDriverInit, always in the same order, so their ids never move (K48; API
	-- 36_variable/_1-AddVariable.md). After an update they exist already and AddVariable answers false.
	for _, v in ipairs(surface.VARIABLES) do
		local ok, added, id = pcall(C4.AddVariable, C4, v.name, v.value, v.type, true, false)
		if ok and added and tonumber(id) ~= v.id then
			log("error", "variable %s has id %s, not %d (K48)", v.name, tostring(id), v.id)
		end
	end
end

local function late_init()
	local version = C4:GetDriverConfigInfo("version")
	C4:UpdateProperty("Driver Version", build_kind == "dev" and (tostring(version) .. "-dev") or version)
	-- Capabilities, then state, CONNECTION false until the core reports a good poll (K9, K10, K13).
	proxy:refresh()
	if app_mod then
		local env = c4env.new({ log = say, ui = proxy.ui, ask_sensor = ask_sensor,
			properties = function() return Properties end })
		local ok, a = pcall(app_mod.new, env)
		if ok and type(a) == "table" then
			app = a
			proxy:attach(a)
			-- Every property first, the read-only mirror included, then the start (the core reads the configuration
			-- and the mirror of the targets from these calls: design 4.4 start, 4.7 E6).
			for name, value in pairs(Properties) do to_app("property_changed", name, value) end
			to_app("start")
			status("running")
		else
			status("core failed to start: " .. tostring(a):sub(1, 60))
			log("error", "core failed to start: %s", tostring(a))
		end
	else
		status("core module missing: the Control4 side only; nothing is sent to a thermostat")
	end
	log("info", "build %s loaded%s", tostring(version), app and "" or " without its core")
	-- The sources after the start: each bound provider asked once, the watches set again (K13, SG14, SG15).
	slots:load(Properties)
	local me = select(2, pcall(C4.GetDeviceID, C4))
	for n = 1, slots_mod.COUNT do
		local ok, provider = pcall(C4.GetBoundProviderDevice, C4, me, slots_mod.binding_of_slot(n))
		if ok and type(provider) == "table" then provider = next(provider) end
		-- An input with nothing bound answers 0 on OS 3.4.2, nil by the API page (#96): neither is a provider.
		provider = ok and tonumber(provider) or 0
		if provider > 0 then slot_bound(n, true, provider) end
	end
	slot_events(slots:rewatch())
	late_init_done = true
	local okr, err = pcall(apply_room_sensors) -- a change made while the driver was not running (D35)
	if not okr then log("error", "room sensors: %s", tostring(err)) end
	apply_visibility()
	local count = setup.count_for_weight(Properties[setup.WEIGHT_PROPERTY], Properties[setup.COUNT_PROPERTY])
	if count then pcall(C4.UpdateProperty, C4, setup.COUNT_PROPERTY, count) end -- the weight is the truth (D35)
	sources_changed() -- the weight fields, now the slots' sources are known (D33)
	local ok, timer = pcall(C4.SetTimer, C4, 3600000, function()
		slot_events(slots:rewatch())
		pcall(apply_room_sensors) -- a sensor not found at start (#100 review)
		sources_changed() -- a source found again or lost: the weight fields follow (#98 review)
	end, true)
	recheck = ok and timer or nil
	-- The dev loop starts last: everything above must work without it.
	if devloop and dev_server() ~= "" then devloop.start(dev_server()) end
end

-- Guarded like the other entry points: a raise is logged and shown in Driver Status.
function OnDriverLateInit()
	local ok, err = pcall(late_init)
	if not ok then
		log("error", "late init failed: %s", tostring(err))
		status("late init failed: " .. tostring(err):sub(1, 80))
	end
end

function OnDriverDestroyed(strDIT)
	log("info", "driver stopping (%s)", tostring(strDIT or "removed"))
	to_app("stop")
	if recheck then pcall(recheck.Cancel, recheck) end
	-- The dev loop is not stopped here: a reload calls this before it loads the new code, and a loop stopped here
	-- stays stopped when that code fails to load (seen on a controller, #67; docs/dev-loop.md).
end

-- Deleted from the project (K12, design 4.7 E12): the core's remove() sends one best-effort write of the targets
-- and stops by itself (API 22_miscellaneous/_26, _24); OnDriverDestroyed still calls stop().
function OnDriverRemovedFromProject()
	to_app("remove")
end

-- "Slot N ..." properties are parsed by one pattern (K47); the rest go through dispatch; all reach the core.
local function property_changed(name, value)
	local n, missing = slots:property(name, value)
	if n then
		slot_event(missing)
	else
		dispatch.property_changed(name, value)
	end
	to_app("property_changed", name, value)
	-- #96: a slot that starts being used, or reads its source in another scale, asks its source once (SG14).
	local _, field = slots_mod.parse_name(name)
	if n and (field == "Weight" or field == "Scale") then
		slots:forget(n)
		ask_sensor(n)
	end
	if n and (field == "Weight" or field == "Device" or field == "Variable") then sources_changed() end
	-- D35: Count the Thermostat and Thermostat Weight are one setting seen two ways; Advanced Settings shows the rest.
	if name == setup.COUNT_PROPERTY then
		local w = setup.weight_for_count(value, Properties[setup.WEIGHT_PROPERTY])
		if w then
			pcall(C4.UpdateProperty, C4, setup.WEIGHT_PROPERTY, w)
			to_app("property_changed", setup.WEIGHT_PROPERTY, w)
		end
	elseif name == setup.WEIGHT_PROPERTY then
		local c = setup.count_for_weight(value, Properties[setup.COUNT_PROPERTY])
		if c then pcall(C4.UpdateProperty, C4, setup.COUNT_PROPERTY, c) end
	elseif name == setup.ADVANCED_PROPERTY then
		apply_visibility()
	elseif name == setup.ROOMS_PROPERTY and late_init_done then
		apply_room_sensors()
	end
end

function OnPropertyChanged(name)
	property_changed(name, Properties[name])
end

-- A device's temperature and occupancy variable ids, by name (API 36_variable, C4:GetDeviceVariables).
local function sensor_vars(id)
	local ok, vars = pcall(C4.GetDeviceVariables, C4, id)
	if not ok or type(vars) ~= "table" then return nil end
	local tv, ov
	for vid, v in pairs(vars) do
		local vname = type(v) == "table" and v.name
		if vname == setup.TEMPERATURE_VARIABLE then tv = tonumber(vid) end
		if vname == setup.OCCUPANCY_VARIABLE then ov = tonumber(vid) end
	end
	return tv, ov
end

-- The picker gives the sensor's proxy (uibutton.c4i), not the driver that holds TEMPERATURE: the proxy's binding
-- 5001 leads to it (GetBoundProviderDevice(proxy, 5001), measured on OS 3.4.2, #100). An id that holds the
-- variable itself is kept as it is.
local function sensor_device(id)
	if sensor_vars(id) then return id end
	local ok, provider = pcall(C4.GetBoundProviderDevice, C4, id, 5001)
	if ok and type(provider) == "table" then provider = next(provider) end
	provider = ok and tonumber(provider) or 0
	if provider > 0 and sensor_vars(provider) then return provider end
	return id
end

-- Room Sensors (D35, #100): the sensors ticked take a slot each and keep it; one unticked gives its slot back. The
-- slot properties are written as a dealer would (UpdateProperty, then the same path as OnPropertyChanged).
apply_room_sensors = function()
	local ids = {}
	for _, picked in ipairs(setup.parse_ids(Properties[setup.ROOMS_PROPERTY])) do
		local id = sensor_device(picked)
		-- Not found yet (a restart, before the sensor's driver is up): nothing changes now, so no sensor loses its
		-- slot; the hourly re-check tries again (#100 review).
		if not sensor_vars(id) then
			log("warn", "room sensor %d not found yet; the slots stay as they are", picked)
			return
		end
		ids[#ids + 1] = id
	end
	local okp, saved = pcall(C4.PersistGetValue, C4, "room_sensors")
	local prev = setup.parse_ids(okp and saved or "")
	local now = {}
	for n = 1, slots_mod.COUNT do
		now[n] = { device = tonumber(Properties[string.format("Slot %d Device", n)]),
			used = tonumber(Properties[string.format("Slot %d Weight", n)]) ~= nil, bound = slots:is_bound(n) }
		if now[n].device and now[n].device <= 0 then now[n].device = nil end
	end
	local writes, full = setup.assign(ids, prev, now, sensor_vars)
	for _, w in ipairs(writes) do
		pcall(C4.UpdateProperty, C4, w[1], w[2])
		property_changed(w[1], w[2])
	end
	for _, id in ipairs(full) do log("warn", "room sensor %d has no free slot: eight are in use", id) end
	pcall(C4.PersistSetValue, C4, "room_sensors", table.concat(ids, ","))
	if #writes > 0 then log("info", "room sensors: %d picked, %d slot setting(s) written", #ids, #writes) end
end

-- Leave Out Room and Count Room (D35, #118): the picked sensor's slot, then the core's own slot command. The picker
-- gives a device id as Room Sensors does (sensor_device).
for alias, name in pairs(surface.ROOM_COMMANDS) do
	dispatch.commands[(alias:gsub("%s+", "_"))] = function(params)
		params = type(params) == "table" and params or {}
		local picked = setup.parse_ids(params.Room or params.ROOM or params.room)[1]
		local id = picked and sensor_device(picked)
		for n = 1, slots_mod.COUNT do
			local dev = id and slot_device(n)
			if dev and (dev == id or dev == picked) then
				log("info", "%s: room sensor %d", alias, n)
				to_app("command", name, { Slot = tostring(n) })
				return
			end
		end
		log("warn", "%s: %s is not one of the Room Sensors; nothing changed", alias,
			picked and ("device " .. picked) or "no sensor picked, so it")
	end
end

-- Dev Page (dk/devcmds.lua, dev builds): the release's Properties page until the next reload, to look at it.
if devcmds then
	devcmds.set_page = function(kind)
		page_kind = kind
		apply_visibility()
	end
end

function ExecuteCommand(command, params)
	return dispatch.execute_command(command, params)
end

function ReceivedFromProxy(binding, command, params)
	return dispatch.received_from_proxy(binding, command, params)
end

function OnBindingChanged(binding, _, bound, other_id)
	local n = slots_mod.slot_of_binding(binding)
	if n then slot_bound(n, bound, other_id) end
end

function OnWatchedVariableChanged(device, variable, value)
	log("debug", "watched variable %s of device %s = %s", tostring(variable), tostring(device), tostring(value))
	slot_event(slots:watched(device, variable, value))
end

function ReceivedFromNetwork(binding, port, data, from)
	if tonumber(binding) == surface.MDNS_BINDING then
		to_app("mdns_datagram", data)
	elseif devcmds then
		pcall(devcmds.received, binding, port, data, from)
	end
end

-- The mDNS binding's status, at debug level: what Director did with the connection (API 32/_27; #67). The core
-- opens it again when it is not online (#127).
function OnConnectionStatusChanged(binding, port, state)
	if devcmds and select(2, pcall(devcmds.status_changed, binding, port, state)) == true then return end
	log("debug", "network binding %s port %s: %s", tostring(binding), tostring(port), tostring(state))
	if tonumber(binding) == surface.MDNS_BINDING then to_app("mdns_status", state) end
end

-- Development builds only (dk/devcmds.lua, #67): a UDP server's callbacks (API 33_server_sockets/_2, _5).
if devcmds then
	function OnServerStatusChanged(port, state, identifier)
		pcall(devcmds.server_status, port, state, identifier)
	end

	function OnServerDataIn(handle, data, address, port)
		pcall(devcmds.server_data, handle, data, address, port)
	end
end
