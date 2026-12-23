-- The driver's entry points (docs/design.md section 6; issue #58), on the fake Director with a FAKE core that
-- records every call: the real core (dk/app.lua) is joined later.
package.path = "src/daikin_local/?.lua;tests/helpers/?.lua;" .. package.path

local fake = require("fake_c4")
local surface = require("dk.surface")

local DRIVER = "daikin_local"

-- A fake core: app.new(env) keeps the env; every method call is recorded as { name, args... }.
local function fake_core()
	local core = { calls = {} }
	core.module = {
		new = function(env)
			core.env = env
			return setmetatable({}, { __index = function(_, name)
				return function(_, ...)
					core.calls[#core.calls + 1] = { name, ... }
				end
			end })
		end,
	}
	function core.named(name)
		local out = {}
		for _, c in ipairs(core.calls) do
			if c[1] == name then out[#out + 1] = { unpack(c, 2) } end
		end
		return out
	end
	return core
end

describe("driver", function()
	local real_print, core

	local function load(kind, opts)
		opts = opts or {}
		package.loaded["common.build_kind"] = nil
		package.preload["common.build_kind"] = kind and function() return kind end or nil
		package.preload["common.devloop"] = function() return { start = function() end, stop = function() end } end
		core = fake_core()
		-- no_core: the module is absent (a require that raises), whatever src/ holds.
		package.preload["dk.app"] = opts.no_core and function() error("module 'dk.app' not found") end
			or function() return core.module end
		local env, c4 = fake.load_driver(DRIVER, opts.properties)
		c4.GetDriverConfigInfo = function() return "12" end
		return env, c4
	end

	local function start(kind, opts)
		local env, c4 = load(kind, opts)
		fake.as(env, env.OnDriverInit, "DIT_ADDING")
		fake.as(env, env.OnDriverLateInit, "DIT_ADDING")
		return env, c4
	end

	-- Captures what the driver prints (its log lines) while fn runs.
	local function printed(fn)
		local lines = {}
		_G.print = function(...) lines[#lines + 1] = table.concat({ ... }, " ") end
		local ok, err = pcall(fn)
		_G.print = function() end
		assert(ok, err)
		return lines
	end

	before_each(function()
		real_print = print
		_G.print = function() end
	end)

	after_each(function()
		_G.print = real_print
		package.preload["common.build_kind"] = nil
		package.preload["common.devloop"] = nil
		package.preload["dk.app"] = nil
		package.loaded["common.build_kind"] = nil
		package.loaded["common.devloop"] = nil
		package.loaded["dk.app"] = nil
	end)

	describe("load and start", function()
		it("shows the build number as Driver Version in a release build", function()
			local env = start("release")
			assert.equal("12", env.Properties["Driver Version"])
		end)

		it("locks the Lua command window in a release build and leaves it alone in a dev build", function()
			local _, c4 = start("release")
			assert.same({ { false } }, c4.calls_to("AllowExecute"))
			local _, c4b = start("dev")
			assert.same({}, c4b.calls_to("AllowExecute"))
		end)

		it("creates every variable in OnDriverInit with the manifest's fixed ids (K48)", function()
			local _, c4 = start("release")
			for _, v in ipairs(surface.VARIABLES) do
				assert.equal(v.id, c4.variables[v.name].id, v.name)
				assert.equal(v.type, c4.variables[v.name].type)
			end
			assert.equal(#surface.VARIABLES, #c4.calls_to("AddVariable"))
		end)

		it("starts again after an update or a restart, when every variable exists already", function()
			for _, dit in ipairs({ "DIT_UPDATING", "DIT_STARTUP" }) do
				local env, c4 = load("release")
				local id = 1001
				for _, v in ipairs(surface.VARIABLES) do -- what Director kept: AddVariable answers false for each
					c4.variables[v.name] = { id = id, value = v.value, type = v.type }
					id = id + 1
				end
				fake.as(env, env.OnDriverInit, dit)
				fake.as(env, env.OnDriverLateInit, dit)
				assert.equal("running", env.Properties[surface.DRIVER_STATUS], dit)
				assert.equal(1, #core.named("start"), dit)
				assert.equal(#surface.VARIABLES, #c4.calls_to("AddVariable"), dit)
				fake.as(env, env.OnDriverDestroyed, "DIT_UPDATING")
			end
		end)

		it("logs a raise in late init and shows it in Driver Status (finding 7)", function()
			local env, c4 = load("dev")
			c4.GetDriverConfigInfo = function() return nil end
			fake.as(env, env.OnDriverInit, "DIT_ADDING")
			fake.as(env, env.OnDriverLateInit, "DIT_ADDING")
			assert.equal(1, #core.named("start"))
			assert.equal("running", env.Properties[surface.DRIVER_STATUS]) -- a nil version no longer raises
			local real = c4.UpdateProperty
			local status = {}
			c4.UpdateProperty = function(self, name, value)
				if name == "Driver Version" then error("Driver Version refused") end
				status[name] = value
			end
			local lines = printed(function() fake.as(env, env.OnDriverLateInit, "DIT_ADDING") end)
			assert.truthy(table.concat(lines, "\n"):find("late init failed", 1, true))
			assert.truthy((status[surface.DRIVER_STATUS] or ""):find("late init failed", 1, true))
			c4.UpdateProperty = real
		end)

		it("switches common.log's debug level with Debug Mode (finding 3)", function()
			local common_log = require("common.log")
			local env = start("release")
			assert.is_false(common_log.enabled("debug"))
			env.Properties["Debug Mode"] = "On"
			fake.as(env, env.OnPropertyChanged, "Debug Mode")
			assert.is_true(common_log.enabled("debug"))
			env.Properties["Debug Mode"] = "Off"
			fake.as(env, env.OnPropertyChanged, "Debug Mode")
			assert.is_false(common_log.enabled("debug"))
		end)

		it("logs a proxy command it does not handle once per name, at info, with Debug Mode off", function()
			local env = start("release")
			local lines = printed(function()
				for _ = 1, 3 do fake.as(env, env.ReceivedFromProxy, 5001, "SET_BUTTONS_LOCK", { LOCK = "True" }) end
			end)
			local hits = 0
			for _, l in ipairs(lines) do
				if l:find("SET_BUTTONS_LOCK", 1, true) and l:find("info", 1, true) then hits = hits + 1 end
			end
			assert.equal(1, hits)
		end)

		it("loads without its core, says so in Driver Status and still answers the proxy", function()
			local env, c4 = start("release", { no_core = true })
			assert.truthy(env.Properties[surface.DRIVER_STATUS]:find("core module missing", 1, true))
			assert.truthy(#c4.proxy_messages(surface.PROXY_BINDING) > 0)
			fake.as(env, env.ReceivedFromProxy, 5001, "SET_SETPOINT_HEAT", { FAHRENHEIT = "70" })
			fake.as(env, env.ExecuteCommand, "Poll Now", {})
			fake.as(env, env.OnDriverDestroyed, "DIT_UPDATING")
		end)

		it("hands the core every property before start, the mirror included, then starts it", function()
			local env = start("release", { properties = { ["Heat Target"] = "68 °F", ["Slot 2 Weight"] = "3" } })
			local names, start_at = {}, nil
			for i, c in ipairs(core.calls) do
				if c[1] == "property_changed" and not start_at then names[c[2]] = c[3] end
				if c[1] == "start" then start_at = i end
			end
			assert.truthy(start_at)
			assert.equal("68 °F", names["Heat Target"])
			assert.equal("3", names["Slot 2 Weight"])
			assert.equal("Off", names["Debug Mode"])
			assert.equal("running", env.Properties[surface.DRIVER_STATUS])
		end)

		it("gives the core the whole env of the interface", function()
			start("release")
			local env = core.env
			for _, name in ipairs({ "now", "wall", "after", "persist_get", "persist_set", "set_property", "set_variable",
				"fire_event", "log", "json_decode", "siblings", "new_transport", "found_list", "ask_sensor" }) do
				assert.equal("function", type(env[name]), name)
			end
			assert.equal("function", type(env.transport.request))
			assert.equal("function", type(env.new_transport().request))
			assert.equal("function", type(env.mdns.open))
			for _, name in ipairs({ "temperature", "setpoints", "mode", "modes", "state", "fan", "humidity", "online",
				"limits", "delta", "units", "message" }) do
				assert.equal("function", type(env.ui[name]), name)
			end
		end)

		it("sends the capabilities first and CONNECTION false at late init (K9, K10)", function()
			local _, c4 = start("release")
			local msgs = c4.proxy_messages(surface.PROXY_BINDING)
			assert.equal("DYNAMIC_CAPABILITIES_CHANGED", msgs[1][1])
			assert.equal("NOTIFY", msgs[1][3])
			assert.same({ "CONNECTION", { CONNECTED = "false" }, "NOTIFY" }, msgs[#msgs])
		end)
	end)

	describe("the env adapters", function()
		it("keeps time, timers, persistence, properties, variables, events and JSON", function()
			local env, c4 = start("release")
			local e = core.env
			c4.now_ms = 125000
			assert.equal(125, fake.as(env, e.now))
			local fired = false
			local t = fake.as(env, e.after, 2, function() fired = true end)
			assert.equal("function", type(t.Cancel))
			fake.as(env, c4.advance, 2000)
			assert.is_true(fired)
			fake.as(env, e.persist_set, "engine", { a = 1 })
			assert.same({ a = 1 }, fake.as(env, e.persist_get, "engine"))
			fake.as(env, e.set_property, "Status", "polling")
			assert.equal("polling", env.Properties.Status)
			fake.as(env, e.set_variable, "MANUAL_OVERRIDE", true)
			assert.equal("1", c4.variables.MANUAL_OVERRIDE.value)
			fake.as(env, e.set_variable, "AVERAGE_TEMPERATURE", 21.5)
			assert.equal("21.5", c4.variables.AVERAGE_TEMPERATURE.value)
			fake.as(env, e.fire_event, "Thermostat Online")
			assert.same({ "Thermostat Online" }, c4.events_fired)
			assert.same({ x = 1 }, fake.as(env, e.json_decode, '{"x":1}'))
		end)

		it("lists the found thermostats, a comma in a row made harmless", function()
			local env, c4 = start("release")
			fake.as(env, core.env.found_list, { "Thermostat A, ONETOUCH 10.0.2.180 53:D1", "Thermostat B" })
			local args = c4.calls_to("UpdatePropertyList")[1]
			assert.equal("Found Thermostats", args[1])
			assert.equal("Thermostat A\226\128\154 ONETOUCH 10.0.2.180 53:D1,Thermostat B", args[2])
		end)

		it("finds a sibling instance holding the same MAC (DF7)", function()
			local env, c4 = start("release")
			fake.project.devices[9052] = { name = "Thermostat B", room_id = 7, c4i = c4.driver_file,
				variables = { [surface.PINNED_MAC_ID] = "00005E0053D1" } }
			fake.project.devices[9053] = { name = "Thermostat C", room_id = 7, c4i = c4.driver_file,
				variables = { [surface.PINNED_MAC_ID] = "00005E0053D2" } }
			assert.same({ "Thermostat B" }, fake.as(env, core.env.siblings, "00:00:5E:00:53:D1"))
		end)
	end)

	describe("routes", function()
		it("turns proxy commands into the core's calls", function()
			local env = start("release")
			fake.as(env, env.ReceivedFromProxy, 5001, "SET_SETPOINT_COOL", { FAHRENHEIT = "78", CELSIUS = "25.5" })
			fake.as(env, env.ReceivedFromProxy, 5001, "SET_MODE_FAN", { MODE = "On" })
			assert.same({ { nil, 2560 } }, core.named("user_target"))
			assert.same({ { 1 } }, core.named("set_fan"))
		end)

		it("routes the core's ui to the proxy as notifications", function()
			local env, c4 = start("release")
			fake.as(env, core.env.ui.online, true)
			local msgs = c4.proxy_messages(5001)
			assert.same({ "CONNECTION", { CONNECTED = "true" }, "NOTIFY" }, msgs[#msgs])
		end)

		it("passes commands and actions to the core by name", function()
			local env = start("release")
			fake.as(env, env.ExecuteCommand, "Clear Slot", { Slot = "3" })
			fake.as(env, env.ExecuteCommand, "LUA_ACTION", { ACTION = "Take Over" })
			assert.same({ { "Clear Slot", { Slot = "3" } }, { "Take Over", {} } }, core.named("command"))
		end)

		it("asks the core for one write of the targets when the device is deleted, then stops it (E12)", function()
			local env = start("release")
			fake.as(env, env.OnDriverRemovedFromProject)
			fake.as(env, env.OnDriverDestroyed, "DIT_LOADED")
			assert.same({}, core.named("command"))
			assert.equal(1, #core.named("remove"))
			assert.equal(1, #core.named("stop"))
		end)

		it("hands mDNS datagrams on the search binding to the core", function()
			local env = start("release")
			fake.network_receive(env, surface.MDNS_BINDING, 5353, "bytes", "10.0.2.180")
			fake.network_receive(env, 6002, 5353, "other", "10.0.2.180")
			assert.same({ { "bytes" } }, core.named("mdns_datagram"))
		end)

		it("tells the core what Director says of the search binding, and of no other (#127)", function()
			local env = start("release")
			fake.as(env, env.OnConnectionStatusChanged, surface.MDNS_BINDING, 5353, "OFFLINE")
			fake.as(env, env.OnConnectionStatusChanged, 6002, 5353, "ONLINE")
			assert.same({ { "OFFLINE" } }, core.named("mdns_status"))
		end)

		it("forwards property changes to the core", function()
			local env = start("release")
			env.Properties["Offset Clamp (cC)"] = "150"
			fake.as(env, env.OnPropertyChanged, "Offset Clamp (cC)")
			local last = core.named("property_changed")
			assert.same({ "Offset Clamp (cC)", "150" }, last[#last])
		end)
	end)

	describe("sensor slots (K38, K47, SG14)", function()
		it("reads a bound slot: Celsius by name, else Fahrenheit; last known not counted; unavailable at once", function()
			local env = start("release")
			fake.as(env, env.ReceivedFromProxy, 103, "VALUE_INITIALIZE", { STATUS = "last_known", FAHRENHEIT = "70" })
			fake.as(env, env.ReceivedFromProxy, 103, "VALUE_CHANGED", { CELSIUS = "21.5", FAHRENHEIT = "70.7" })
			fake.as(env, env.ReceivedFromProxy, 104, "VALUE_INITIALIZE", { STATUS = "active", FAHRENHEIT = "68" })
			fake.as(env, env.ReceivedFromProxy, 103, "VALUE_UNAVAILABLE", { STATUS = "offline" })
			assert.same({ { 3, 21.5, "C" }, { 4, 68, "F" } }, core.named("sensor_report"))
			assert.same({ { 3, "unavailable" } }, core.named("sensor_unavailable"))
		end)

		it("asks once for the value when a binding is made and empties the slot when it is broken", function()
			local env, c4 = start("release")
			fake.as(env, env.OnBindingChanged, 105, "TEMPERATURE_VALUE", true, 9060, 1)
			assert.same({ { "GET_SENSOR_VALUE", {}, "COMMAND" } }, c4.proxy_messages(105))
			fake.as(env, core.env.ask_sensor, 5)
			assert.equal(2, #c4.proxy_messages(105))
			fake.as(env, env.OnBindingChanged, 105, "TEMPERATURE_VALUE", false, 9060, 1)
			assert.same({ { 5, "unbound" } }, core.named("sensor_unavailable"))
		end)

		it("refuses its own proxy as a source (K31, SG12)", function()
			local env, c4 = start("release")
			local proxy_id = next(c4:GetBoundConsumerDevices(c4.device_id, 5001))
			fake.as(env, env.OnBindingChanged, 101, "TEMPERATURE_VALUE", true, proxy_id, 1)
			assert.same({}, c4.proxy_messages(101))
			assert.same({ { 1, "own device" } }, core.named("sensor_unavailable"))
		end)

		it("watches a slot's variable by its properties, in the stated scale, with occupancy", function()
			local env, c4 = start("release")
			fake.project.devices[9061] = { name = "Sensor B", room_id = 7, c4i = "sensor.c4i",
				variables = { [1001] = "712", [1002] = "1" } }
			for _, kv in ipairs({ { "Scale", "Fahrenheit x10" }, { "Occupancy Variable", "1002" }, { "Variable", "1001" },
				{ "Device", "9061" } }) do
				env.Properties["Slot 2 " .. kv[1]] = kv[2]
				fake.as(env, env.OnPropertyChanged, "Slot 2 " .. kv[1])
			end
			assert.same({ { 2, 712, "F10" } }, core.named("sensor_report"))
			assert.same({ { 2, true } }, core.named("sensor_occupancy"))
			fake.as(env, env.OnWatchedVariableChanged, 9061, 1001, "unknown")
			assert.same({ 2, "unknown", "F10" }, core.named("sensor_report")[2])
			-- The core's ask reads the variable again, and answers after the ask returns.
			fake.project.devices[9061].variables[1001] = "715"
			fake.as(env, core.env.ask_sensor, 2)
			assert.equal(2, #core.named("sensor_report"))
			fake.as(env, c4.advance, 20)
			-- A re-read reaches the core marked as one (the reserved fourth argument), the same value too: the
			-- variable still answers (#101).
			assert.same({ 2, 715, "F10", { last_known = true } }, core.named("sensor_report")[3])
			fake.as(env, core.env.ask_sensor, 2)
			fake.as(env, c4.advance, 20)
			assert.same({ 2, 715, "F10", { last_known = true } }, core.named("sensor_report")[4])
		end)

		it("fills the slots from Room Sensors, keeps each sensor's slot, and hides what a release need not show (D35)", function()
			local env, c4 = start("release")
			for id, t in pairs({ [9071] = "70", [9072] = "66", [9073] = "71" }) do
				fake.project.devices[id] = { name = "Room " .. id, room_id = 7, c4i = "control4_thermostat_ecobee_sensor.c4z",
					variables = { [1001] = t, [1002] = "0" }, variable_names = { [1001] = "TEMPERATURE", [1002] = "OCCUPANCY" } }
			end
			assert.equal(1, c4.property_attribs["Offset Clamp (cC)"])
			assert.equal(1, c4.property_attribs["Room Sensor 1"])
			assert.equal(0, c4.property_attribs["Room Sensors"])
			-- The picker gives each sensor's proxy; its binding 5001 leads to the sensor driver (#100).
			fake.project.devices[9081] = { name = "Room 9071", room_id = 7, c4i = "uibutton.c4i", variables = {} }
			c4.GetBoundProviderDevice = function(_, dev, binding)
				if dev == 9081 and binding == 5001 then return 9071 end
				return 0
			end
			env.Properties["Room Sensors"] = "9081,9072"
			fake.as(env, env.OnPropertyChanged, "Room Sensors")
			assert.equal("9071", env.Properties["Slot 1 Device"])
			assert.equal("1001", env.Properties["Slot 1 Variable"])
			assert.equal("Fahrenheit", env.Properties["Slot 1 Scale"])
			assert.equal("1002", env.Properties["Slot 1 Occupancy Variable"])
			assert.equal("1", env.Properties["Slot 1 Weight"])
			assert.equal("9072", env.Properties["Slot 2 Device"])
			assert.same({ 1, 70, "F" }, core.named("sensor_report")[1])
			assert.equal(0, c4.property_attribs["Room Sensor 1"]) -- the line of a sensor in use shows
			assert.equal(1, c4.property_attribs["Room Sensor 3"])
			-- The first unticked, a third ticked: the second keeps slot 2, the third takes slot 1.
			env.Properties["Room Sensors"] = "9072,9073"
			fake.as(env, env.OnPropertyChanged, "Room Sensors")
			assert.equal("9073", env.Properties["Slot 1 Device"])
			assert.equal("9072", env.Properties["Slot 2 Device"])
			assert.equal("9072,9073", c4:PersistGetValue("room_sensors"))
			-- A sensor not found (its driver not up yet): nothing changes, nothing is persisted.
			env.Properties["Room Sensors"] = "9072,9099"
			fake.as(env, env.OnPropertyChanged, "Room Sensors")
			assert.equal("9073", env.Properties["Slot 1 Device"])
			assert.equal("9072,9073", c4:PersistGetValue("room_sensors"))
			-- Advanced Settings Shown shows the tuning.
			env.Properties["Advanced Settings"] = "Shown"
			fake.as(env, env.OnPropertyChanged, "Advanced Settings")
			assert.equal(0, c4.property_attribs["Offset Clamp (cC)"])
		end)

		it("leaves a room out and counts it again by its sensor, not a slot number (D35, #118)", function()
			local env, c4 = start("release")
			for id in pairs({ [9071] = 1, [9072] = 1 }) do
				fake.project.devices[id] = { name = "Room " .. id, room_id = 7, c4i = "control4_thermostat_ecobee_sensor.c4z",
					variables = { [1001] = "70", [1002] = "0" }, variable_names = { [1001] = "TEMPERATURE", [1002] = "OCCUPANCY" } }
			end
			fake.project.devices[9082] = { name = "Room 9072", room_id = 7, c4i = "uibutton.c4i", variables = {} }
			c4.GetBoundProviderDevice = function(_, dev, binding)
				if dev == 9082 and binding == 5001 then return 9072 end
				return 0
			end
			env.Properties["Room Sensors"] = "9071,9082"
			fake.as(env, env.OnPropertyChanged, "Room Sensors")
			fake.as(env, env.ExecuteCommand, "Leave Out Room", { Room = "9082" }) -- the picker's proxy id
			fake.as(env, env.ExecuteCommand, "Count Room", { Room = "9071" })
			fake.as(env, env.ExecuteCommand, "Leave Out Room", { Room = "9099" }) -- not one of the Room Sensors
			fake.as(env, env.ExecuteCommand, "Count Room", {}) -- none picked
			fake.as(env, env.ExecuteCommand, "Use Thermostat Reading", {})
			assert.same({ { "Exclude Sensor", { Slot = "2" } }, { "Include Sensor", { Slot = "1" } },
				{ "Averaging Off", {} } }, core.named("command"))
		end)

		it("keeps Count the Thermostat and Thermostat Weight in step (D35)", function()
			local env = start("release")
			env.Properties["Count the Thermostat"] = "Yes"
			fake.as(env, env.OnPropertyChanged, "Count the Thermostat")
			assert.equal("1", env.Properties["Thermostat Weight"])
			env.Properties["Thermostat Weight"] = "0"
			fake.as(env, env.OnPropertyChanged, "Thermostat Weight")
			assert.equal("No", env.Properties["Count the Thermostat"])
		end)

		it("does not count a repeat from the hourly re-check as a fresh report (finding 6, SG14), but an ask's (#101)", function()
			local env, c4 = start("release")
			fake.project.devices[9062] = { name = "Sensor C", room_id = 7, c4i = "sensor.c4i",
				variables = { [1001] = "21.5" } }
			for _, kv in ipairs({ { "Variable", "1001" }, { "Device", "9062" } }) do
				env.Properties["Slot 3 " .. kv[1]] = kv[2]
				fake.as(env, env.OnPropertyChanged, "Slot 3 " .. kv[1])
			end
			assert.same({ { 3, 21.5, "C" } }, core.named("sensor_report"))
			-- The hourly re-register answers at once with the same value; nothing reaches the core.
			fake.as(env, c4.advance, 3600000)
			assert.equal(1, #core.named("sensor_report"))
			-- The core's ask reads the same value: the variable still answers, a fresh report (#101).
			fake.as(env, core.env.ask_sensor, 3)
			fake.as(env, c4.advance, 20)
			assert.same({ 3, 21.5, "C", { last_known = true } }, core.named("sensor_report")[2])
			-- A real change is a fresh report, without the info argument.
			fake.as(env, fake.set_variable, 9062, 1001, "21.7")
			assert.same({ 3, 21.7, "C" }, core.named("sensor_report")[3])
			-- A moved value found by the hourly re-check goes on, marked last_known.
			fake.project.devices[9062].variables[1001] = "21.9"
			fake.as(env, c4.advance, 3600000)
			assert.same({ 3, 21.9, "C", { last_known = true } }, core.named("sensor_report")[4])
		end)

		it("reads the source again when the weight or scale is set after the source (#96)", function()
			local env, c4 = start("release")
			fake.project.devices[9065] = { name = "Sensor F", room_id = 7, c4i = "sensor.c4i",
				variables = { [1001] = "69" } }
			for _, kv in ipairs({ { "Device", "9065" }, { "Variable", "1001" } }) do
				env.Properties["Slot 5 " .. kv[1]] = kv[2]
				fake.as(env, env.OnPropertyChanged, "Slot 5 " .. kv[1])
			end
			-- Director's answer to the new watch came while the slot was not used yet (the core drops it).
			assert.same({ { 5, 69, "C" } }, core.named("sensor_report"))
			for _, kv in ipairs({ { "Scale", "Fahrenheit" }, { "Weight", "1" } }) do
				env.Properties["Slot 5 " .. kv[1]] = kv[2]
				fake.as(env, env.OnPropertyChanged, "Slot 5 " .. kv[1])
				fake.as(env, c4.advance, 20)
			end
			-- The same value reaches the core again, read in the new scale.
			assert.same({ 5, 69, "F", { last_known = true } }, core.named("sensor_report")[2])
			assert.same({ 5, 69, "F", { last_known = true } }, core.named("sensor_report")[3])
		end)

		it("reads VALUE with SCALE from a provider, and logs a value message with no known key once (finding 5)", function()
			local env = start("release")
			local lines = printed(function()
				fake.as(env, env.ReceivedFromProxy, 106, "VALUE_CHANGED", { VALUE = "21.5", SCALE = "C" })
				fake.as(env, env.ReceivedFromProxy, 106, "VALUE_CHANGED", { VALUE = "71", SCALE = "FAHRENHEIT" })
				fake.as(env, env.ReceivedFromProxy, 107, "VALUE_CHANGED", { VALUE = "70", SCALE = "f" })
				fake.as(env, env.ReceivedFromProxy, 107, "VALUE_CHANGED", { VALUE = "21", SCALE = "Celsius" })
				fake.as(env, env.ReceivedFromProxy, 108, "VALUE_CHANGED", { VALUE = "21" })
				fake.as(env, env.ReceivedFromProxy, 108, "VALUE_CHANGED", { TEMP = "21" })
			end)
			assert.same({ { 6, 21.5, "C" }, { 6, 71, "F" }, { 7, 70, "F" }, { 7, 21, "C" } }, core.named("sensor_report"))
			local hits = 0
			for _, l in ipairs(lines) do if l:find("slot 8", 1, true) then hits = hits + 1 end end
			assert.equal(1, hits)
		end)

		it("calls a missing watched source unavailable (SG15) and refuses its own device", function()
			local env, c4 = start("release")
			env.Properties["Slot 6 Variable"] = "1001"
			fake.as(env, env.OnPropertyChanged, "Slot 6 Variable")
			env.Properties["Slot 6 Device"] = "9067"
			fake.as(env, env.OnPropertyChanged, "Slot 6 Device")
			env.Properties["Slot 7 Variable"] = "1001"
			env.Properties["Slot 7 Device"] = tostring(c4.device_id)
			fake.as(env, env.OnPropertyChanged, "Slot 7 Device")
			assert.same({ { 6, "source missing" }, { 7, "own device" } }, core.named("sensor_unavailable"))
		end)

		it("calls a variable the device lacks a missing source, before and at each re-check (SG15, finding 1)", function()
			local env, c4 = start("release")
			fake.project.devices[9064] = { name = "Sensor E", room_id = 7, c4i = "sensor.c4i",
				variables = { [1002] = "1" } }
			for _, kv in ipairs({ { "Variable", "1001" }, { "Device", "9064" } }) do
				env.Properties["Slot 4 " .. kv[1]] = kv[2]
				fake.as(env, env.OnPropertyChanged, "Slot 4 " .. kv[1])
			end
			assert.same({ { 4, "source missing" } }, core.named("sensor_unavailable"))
			assert.same({}, core.named("sensor_report"))
			fake.as(env, c4.advance, 3600000)
			assert.same({ { 4, "source missing" }, { 4, "source missing" } }, core.named("sensor_unavailable"))
			-- The variable appears: the next re-check watches it.
			fake.project.devices[9064].variables[1001] = "22"
			fake.as(env, c4.advance, 3600000)
			assert.equal(2, #core.named("sensor_unavailable"))
			assert.same({ { 4, 22, "C" } }, core.named("sensor_report"))
		end)
	end)
end)
