-- dk/proxy.lua: the thermostat proxy's commands in, the core's ui out (docs/design.md 6, 6.1, 6.3; K9, K26 to K36).
package.path = "src/daikin_local/?.lua;" .. package.path

local proxy = require("dk.proxy")

-- A proxy object with a recorder for what it sends and a fake core recording what it is told.
local function harness()
	local sent, calls, logs = {}, {}, {}
	local p = proxy.new({
		send = function(command, params, allow_empty) sent[#sent + 1] = { command, params, allow_empty } end,
		log = function(level, text) logs[#logs + 1] = { level, text } end,
	})
	local app = setmetatable({}, { __index = function(_, name)
		return function(_, ...) calls[#calls + 1] = { name, ... } end
	end })
	p:attach(app)
	local h = { p = p, sent = sent, calls = calls, logs = logs }
	function h.clear()
		for k in pairs(sent) do sent[k] = nil end
		for k in pairs(calls) do calls[k] = nil end
	end
	function h.named(command)
		local out = {}
		for _, s in ipairs(sent) do if s[1] == command then out[#out + 1] = s[2] end end
		return out
	end
	return h
end

describe("conversions (design 4.1)", function()
	it("puts a whole °F on the tenths of a degree C the thermostat holds", function()
		assert.equal(2560, proxy.c_of_f(78))
		assert.equal(2000, proxy.c_of_f(68))
		assert.equal(3220, proxy.c_of_f(90))
		assert.equal(2220, proxy.c_of_f(72))
		assert.equal(2220, proxy.c_of_f("72.000000" + 0))
	end)

	it("reads a whole °F back from any cC (F(v))", function()
		for f = 40, 95 do assert.equal(f, proxy.f_of_c(proxy.c_of_f(f))) end
		assert.equal(67, proxy.f_of_c(1970))
	end)

	it("takes a °F that is not whole to the nearest whole °F first, half up, then c(F) (D30)", function()
		assert.equal(proxy.c_of_f(73), proxy.c_of_f(72.5))
		assert.equal(proxy.c_of_f(72), proxy.c_of_f(72.49))
	end)

	it("puts a cC on the 0.5 °C grid, half up", function()
		assert.equal(2200, proxy.snap_c(2224))
		assert.equal(2250, proxy.snap_c(2225))
		assert.equal(-50, proxy.snap_c(-26))
		assert.equal(0, proxy.snap_c(-25))
	end)

	it("rounds Celsius to cC half up", function()
		assert.equal(2150, proxy.cc_of_c(21.5))
		assert.equal(2222, proxy.cc_of_c(22.2222))
	end)

	it("moves limits inward on both scales (K27)", function()
		assert.equal(50, proxy.f_inward(1000, false))
		assert.equal(86, proxy.f_inward(3020, true))
		assert.equal(54, proxy.f_inward(1200, false))
		assert.equal(90, proxy.f_inward(3220, true))
		assert.equal(10, proxy.c_inward(1000, false))
		assert.equal(30, proxy.c_inward(3020, true))
		assert.equal(13, proxy.c_inward(1210, false))
	end)

	it("rounds deadbands up (K28)", function()
		assert.equal(2, proxy.deadband_c(200))
		assert.equal(4, proxy.deadband_f(200))
		assert.equal(3, proxy.deadband_c(201))
		assert.equal(2, proxy.deadband_f(111))
	end)
end)

describe("commands from Navigator and programming", function()
	it("turns heat and cool setpoints in °F into user_target in cC", function()
		local h = harness()
		h.p.ui.units(0)
		h.p:received("SET_SETPOINT_HEAT", { FAHRENHEIT = "68.000000", CELSIUS = "20.000000", SETPOINT = "68" })
		h.p:received("SET_SETPOINT_COOL", { FAHRENHEIT = "78", CELSIUS = "25.555556" })
		assert.same({ { "user_target", 2000, nil }, { "user_target", nil, 2560 } }, h.calls)
	end)

	it("reads the Celsius value when the proxy's scale is Celsius", function()
		local h = harness()
		h.p.ui.units(1)
		h.p:received("SET_SETPOINT_HEAT", { FAHRENHEIT = "70.7", CELSIUS = "21.5" })
		assert.same({ { "user_target", 2150, nil } }, h.calls)
	end)

	it("falls back to SETPOINT and KELVIN when the scale's key is missing", function()
		local h = harness()
		h.p.ui.units(0)
		h.p:received("SET_SETPOINT_HEAT", { SETPOINT = "70" })
		h.p:received("SET_SETPOINT_COOL", { KELVIN = "2981" })
		assert.same({ "user_target", 2110, nil }, h.calls[1])
		assert.same({ "user_target", nil, proxy.c_of_f(77) }, h.calls[2]) -- 298.1 K is 76.91 °F
	end)

	-- Finding 2 (review of 0e9d755): the proxy derives FAHRENHEIT and CELSIUS from tenths of a kelvin (TS 130/_200).
	it("puts every °F setpoint, any decimal string, on c(F) of the nearest whole °F (D30)", function()
		local h = harness()
		h.p.ui.units(0)
		local cases = { { "71.99", 72 }, { "72.04", 72 }, { "70.5", 71 } }
		for f = 60, 90 do
			local k10 = math.floor(((f - 32) * 5 / 9 + 273.15) * 10 + 0.5) -- the proxy's own unit
			local from_k = (k10 / 10 - 273.15) * 9 / 5 + 32
			cases[#cases + 1] = { string.format("%.6f", from_k), f }
			cases[#cases + 1] = { string.format("%.2f", f + 0.09), f }
			cases[#cases + 1] = { string.format("%.2f", f - 0.09), f }
		end
		for _, c in ipairs(cases) do
			h.clear()
			h.p:received("SET_SETPOINT_HEAT", { FAHRENHEIT = c[1], CELSIUS = "0", SETPOINT = c[1] })
			h.p:received("SET_SETPOINT_COOL", { SETPOINT = c[1] })
			assert.same({ { "user_target", proxy.c_of_f(c[2]), nil }, { "user_target", nil, proxy.c_of_f(c[2]) } },
				h.calls, c[1])
		end
		h.clear()
		h.p:received("SET_SETPOINT_HEAT", { CELSIUS = "21.94" }) -- only the other scale's key: 71.49 °F
		assert.same({ { "user_target", proxy.c_of_f(71), nil } }, h.calls)
	end)

	it("puts every °C setpoint on the 0.5 °C grid", function()
		local h = harness()
		h.p.ui.units(1)
		local cases = { { "21.49", 2150 }, { "21.26", 2150 }, { "21.24", 2100 }, { "21.75", 2200 } }
		for _, c in ipairs(cases) do
			h.clear()
			h.p:received("SET_SETPOINT_HEAT", { FAHRENHEIT = "0", CELSIUS = c[1] })
			assert.same({ { "user_target", c[2], nil } }, h.calls, c[1])
		end
		h.clear()
		h.p:received("SET_SETPOINT_COOL", { KELVIN = "2948" }) -- 21.65 °C
		assert.same({ { "user_target", nil, 2150 } }, h.calls)
	end)

	it("keeps INC and DEC on the 0.5 °C grid from a target off it (finding 9)", function()
		local h = harness()
		h.p.ui.units(1)
		h.p.ui.setpoints(2205, 2255)
		h.p:received("INC_SETPOINT_HEAT")
		h.p:received("DEC_SETPOINT_HEAT")
		h.p:received("INC_SETPOINT_COOL")
		h.p:received("DEC_SETPOINT_COOL")
		assert.same({ { "user_target", 2250, nil }, { "user_target", 2200, nil }, { "user_target", nil, 2300 },
			{ "user_target", nil, 2250 } }, h.calls)
	end)

	it("logs a proxy command it does not handle once per name, at info (finding 3)", function()
		local h = harness()
		assert.is_false(h.p:received("SET_CALIBRATION", {}))
		h.p:received("SET_CALIBRATION", {})
		h.p:received("SET_BUTTONS_LOCK", {})
		local infos = {}
		for _, l in ipairs(h.logs) do if l[1] == "info" then infos[#infos + 1] = l[2] end end
		assert.equal(2, #infos)
		assert.truthy(infos[1]:find("SET_CALIBRATION", 1, true))
		assert.truthy(infos[2]:find("SET_BUTTONS_LOCK", 1, true))
	end)

	it("ignores a setpoint command without a value", function()
		local h = harness()
		h.p:received("SET_SETPOINT_HEAT", {})
		assert.same({}, h.calls)
	end)

	it("takes a single setpoint as the setpoint of the mode in force, and none in auto", function()
		local h = harness()
		h.p.ui.units(0)
		h.p.ui.mode(1)
		h.p:received("SET_SETPOINT_SINGLE", { FAHRENHEIT = "70" })
		h.p.ui.mode(2)
		h.p:received("SET_SETPOINT_SINGLE", { FAHRENHEIT = "75" })
		h.p.ui.mode(3)
		h.p:received("SET_SETPOINT_SINGLE", { FAHRENHEIT = "72" })
		assert.same({ { "user_target", 2110, nil }, { "user_target", nil, 2390 } }, h.calls)
	end)

	it("steps a target by one degree for INC and DEC (whole °F, 0.5 °C)", function()
		local h = harness()
		h.p.ui.units(0)
		h.p.ui.setpoints(2000, 2560)
		h.p:received("INC_SETPOINT_HEAT")
		h.p:received("DEC_SETPOINT_COOL")
		h.p.ui.units(1)
		h.p:received("DEC_SETPOINT_HEAT")
		h.p:received("INC_SETPOINT_COOL")
		assert.same({ { "user_target", 2060, nil }, { "user_target", nil, 2500 }, { "user_target", 1950, nil },
			{ "user_target", nil, 2600 } }, h.calls)
		h.clear()
		h.p.ui.mode(2)
		h.p:received("INC_SETPOINT_SINGLE")
		assert.same({ { "user_target", nil, 2600 } }, h.calls)
	end)

	it("passes modes the thermostat lists, by the proxy's names and the legacy command", function()
		local h = harness()
		h.p.ui.modes({ 0, 1, 2, 3, 4 })
		h.p:received("SET_MODE_HVAC", { MODE = "Heat" })
		h.p:received("SET_MODE_HVAC", { MODE = "Emergency" })
		h.p:received("SET_HVAC_MODE", { MODE = "Auto" })
		h.p:received("SET_MODE_HVAC", { MODE = "off" })
		assert.same({ { "set_mode", 1 }, { "set_mode", 4 }, { "set_mode", 3 }, { "set_mode", 0 } }, h.calls)
	end)

	it("refuses locally a mode the thermostat does not list, and shows the mode in force again", function()
		local h = harness()
		h.p.ui.modes({ 0, 1, 2 })
		h.p.ui.mode(1)
		h.clear()
		h.p:received("SET_MODE_HVAC", { MODE = "Auto" })
		h.p:received("SET_MODE_HVAC", { MODE = "Dry" })
		assert.same({}, h.calls)
		assert.same({ { MODE = "Heat" }, { MODE = "Heat" } }, h.named("HVAC_MODE_CHANGED"))
	end)

	it("passes the fan modes, new and legacy, and refuses an unknown one", function()
		local h = harness()
		h.p:received("SET_MODE_FAN", { MODE = "Circulate" })
		h.p:received("SET_FAN_MODE", { MODE = "On" })
		h.p:received("SET_MODE_FAN", { MODE = "Auto" })
		h.p:received("SET_MODE_FAN", { MODE = "High" })
		-- The core writes them to the thermostat (design 6.1, #70); a name that is no fan mode stops here.
		assert.same({ { "set_fan", 2 }, { "set_fan", 1 }, { "set_fan", 0 } }, h.calls)
	end)

	it("takes no hold, no preset and no scale change in this build", function()
		local h = harness()
		h.p.ui.units(0)
		h.clear()
		for _, c in ipairs({ "SET_MODE_HOLD", "SET_HOLD_MODE", "SET_PRESET", "SET_EVENT", "SET_EVENTS", "SET_PRESETS" }) do
			assert.is_true(h.p:received(c, { MODE = "Permanent", PRESET = "Away" }))
		end
		h.p:received("SET_SCALE", { SCALE = "CELSIUS" })
		assert.same({}, h.calls)
		assert.same({ { SCALE = "FAHRENHEIT" } }, h.named("SCALE_CHANGED"))
	end)

	it("names the presets SET_PRESETS carries, and applies none (#83)", function()
		local h = harness()
		h.clear()
		local xml = '<presets><preset preset_id="1" name="Home" preset_fields="&lt;preset_fields/&gt;"/>'
			.. '<preset preset_id="2" previous_name="Out" name="Away" preset_fields="&lt;preset_fields/&gt;"/></presets>'
		assert.is_true(h.p:received("SET_PRESETS", { XML = xml }))
		assert.is_true(h.p:received("SET_PRESETS", {}))
		-- As OS 3.4.2 sends it (measured, #83): no preset_id.
		assert.is_true(h.p:received("SET_PRESETS", { XML = '<presets><preset name="Test" preset_fields="&lt;'
			.. 'preset_fields&gt;&lt;field id=&quot;heat_setpoint_f&quot; value=&quot;68&quot;/&gt;'
			.. '&lt;/preset_fields&gt;"/></presets>' }))
		assert.same({}, h.calls)
		local infos = {}
		for _, l in ipairs(h.logs) do if l[1] == "info" then infos[#infos + 1] = l[2] end end
		assert.matches("2 preset%(s%) %[Home, Away%]", infos[1])
		assert.matches("0 preset%(s%) %[%]", infos[2])
		assert.matches("1 preset%(s%) %[Test%]", infos[3])
	end)

	it("maps the remote sensor switch to averaging (K34)", function()
		local h = harness()
		h.p:received("SET_REMOTE_SENSOR", { IN_USE = "False" })
		assert.same({ { "command", "Averaging Off", {} } }, h.calls)
	end)

	it("answers QUERY_SETTINGS with everything again and asks the core for its ui", function()
		local h = harness()
		h.p.ui.units(0)
		h.p.ui.mode(1)
		h.clear()
		h.p:received("QUERY_SETTINGS")
		assert.same({ { "refresh_ui" } }, h.calls)
		assert.equal(1, #h.named("HVAC_MODE_CHANGED"))
		assert.equal(1, #h.named("SCALE_CHANGED"))
		assert.equal(1, #h.named("CONNECTION"))
	end)

	it("says a command it does not know is not its own", function()
		local h = harness()
		assert.is_false(h.p:received("SET_SETPOINT_HUMIDIFY", {}))
	end)

	it("drops commands, with a line in the log, while no core is attached", function()
		local h = harness()
		h.p:attach(nil)
		h.p:received("SET_MODE_FAN", { MODE = "On" })
		assert.same({}, h.calls)
		assert.equal("warn", h.logs[#h.logs][1])
	end)
end)

describe("notifications from the core's ui", function()
	it("sends the temperature in the proxy's scale, only when the shown value changes (K30)", function()
		local h = harness()
		h.p.ui.units(0)
		h.clear()
		h.p.ui.temperature(2150) -- 70.7 °F shows 71
		h.p.ui.temperature(2160) -- 70.9 °F still 71
		h.p.ui:temperature(2200) -- 71.6 °F shows 72 (called with a colon)
		h.p.ui.temperature(nil)  -- no reading: the last value stays
		assert.same({ { TEMPERATURE = "71", SCALE = "FAHRENHEIT" }, { TEMPERATURE = "72", SCALE = "FAHRENHEIT" } },
			h.named("TEMPERATURE_CHANGED"))
		h.p.ui.units(1)
		assert.same({ TEMPERATURE = "22", SCALE = "CELSIUS" }, h.named("TEMPERATURE_CHANGED")[3])
		h.p.ui.temperature(2224)
		assert.same({ TEMPERATURE = "22", SCALE = "CELSIUS" }, h.named("TEMPERATURE_CHANGED")[3])
		assert.equal(3, #h.named("TEMPERATURE_CHANGED"))
		h.p.ui.temperature(2226)
		assert.same({ TEMPERATURE = "22.5", SCALE = "CELSIUS" }, h.named("TEMPERATURE_CHANGED")[4])
	end)

	it("sends the person's targets, each only when it changed, and again after a scale change", function()
		local h = harness()
		h.p.ui.units(0)
		h.clear()
		h.p.ui.setpoints(2000, 2560)
		h.p.ui.setpoints(2000, 2610)
		assert.same({ { SETPOINT = "68", SCALE = "FAHRENHEIT" } }, h.named("HEAT_SETPOINT_CHANGED"))
		assert.same({ { SETPOINT = "78", SCALE = "FAHRENHEIT" }, { SETPOINT = "79", SCALE = "FAHRENHEIT" } },
			h.named("COOL_SETPOINT_CHANGED"))
		h.p.ui.units(1)
		assert.same({ SETPOINT = "20", SCALE = "CELSIUS" }, h.named("HEAT_SETPOINT_CHANGED")[2])
		-- Finding 9: shown on the 0.5 °C grid, the setpoint resolution (2610 cC is 26.1 °C).
		assert.same({ SETPOINT = "26", SCALE = "CELSIUS" }, h.named("COOL_SETPOINT_CHANGED")[3])
		h.p.ui.setpoints(2226, 2610)
		assert.same({ SETPOINT = "22.5", SCALE = "CELSIUS" }, h.named("HEAT_SETPOINT_CHANGED")[3])
	end)

	it("sends the fan mode again when the core repeats it after a refused change (app_start set_fan)", function()
		local h = harness()
		h.p.ui.fan(0)
		h.p.ui.fan(0)
		assert.same({ { MODE = "Auto" }, { MODE = "Auto" } }, h.named("FAN_MODE_CHANGED"))
	end)

	it("sends REMOTE_SENSOR_CHANGED IN_USE true or false, never nil (finding 4)", function()
		local h = harness()
		h.p.ui.averaging(true)
		h.p.ui.averaging(nil)
		assert.same({ { IN_USE = "true" }, { IN_USE = "false" } }, h.named("REMOTE_SENSOR_CHANGED"))
	end)

	it("sends the mode, the allowed modes with CAN_HEAT, CAN_COOL and CAN_AUTO, and the fan", function()
		local h = harness()
		h.p.ui.modes({ 0, 1, 2, 3, 4 })
		h.p.ui.modes({ 0, 1, 2, 3, 4 })
		h.p.ui.mode(3)
		h.p.ui.fan(2)
		assert.same({ { MODES = "Off,Heat,Cool,Auto,Emergency", CAN_HEAT = "true", CAN_COOL = "true", CAN_AUTO = "true" } },
			h.named("ALLOWED_HVAC_MODES_CHANGED"))
		h.p.ui.modes({ 0, 2 })
		assert.same({ MODES = "Off,Cool", CAN_HEAT = "false", CAN_COOL = "true", CAN_AUTO = "false" },
			h.named("ALLOWED_HVAC_MODES_CHANGED")[2])
		assert.same({ { MODE = "Auto" } }, h.named("HVAC_MODE_CHANGED"))
		assert.same({ { MODE = "Circulate" } }, h.named("FAN_MODE_CHANGED"))
		assert.same({ { MODES = "Auto,On,Circulate" } }, h.named("ALLOWED_FAN_MODES_CHANGED"))
	end)

	it("maps Daikin's states once; outside 1 to 8 is Unknown, logged once (T32, T33, T35)", function()
		local h = harness()
		local shown = {}
		for _, s in ipairs({ 1, 2, 3, 4, 5, 6, 7, 8, 0, 9, 0 }) do
			h.p.ui.state(s)
			local list = h.named("HVAC_STATE_CHANGED")
			shown[#shown + 1] = list[#list].STATE
		end
		assert.same({ "Cool", "Cool", "Heat", "Fan", "Idle", "Idle", "Idle", "Aux Heat", "Unknown", "Unknown", "Unknown" },
			shown)
		local warned = 0
		for _, l in ipairs(h.logs) do if l[1] == "warn" then warned = warned + 1 end end
		assert.equal(2, warned)
		-- Every name shown is one the static capability lists.
		for name in pairs({ Cool = 1, Heat = 1, Fan = 1, Idle = 1, ["Aux Heat"] = 1, Unknown = 1 }) do
			assert.truthy(("," .. proxy.HVAC_STATES .. ","):find("," .. name .. ",", 1, true))
		end
	end)

	it("turns humidity on with the first value and never off (K32)", function()
		local h = harness()
		h.p.ui.humidity(nil)
		assert.same({}, h.named("DYNAMIC_CAPABILITIES_CHANGED"))
		h.p.ui.humidity(41.6)
		h.p.ui.humidity(42)
		h.p.ui.humidity(nil)
		assert.same({ { HAS_HUMIDITY = "true" } }, h.named("DYNAMIC_CAPABILITIES_CHANGED"))
		assert.same({ { HUMIDITY = "42" } }, h.named("HUMIDITY_CHANGED"))
	end)

	it("reports the connection only when it changes (K33)", function()
		local h = harness()
		h.p.ui.online(false)
		h.p.ui.online(true)
		h.p.ui.online(true)
		h.p.ui.online(false)
		assert.same({ { CONNECTED = "false" }, { CONNECTED = "true" }, { CONNECTED = "false" } }, h.named("CONNECTION"))
	end)

	it("sends limits as whole numbers inward and deadbands rounded up (K27, K28)", function()
		local h = harness()
		h.p.ui.limits(1000, 3020, 1200, 3220)
		h.p.ui.limits(1000, 3020, 1200, 3220)
		h.p.ui.delta(200)
		local caps = h.named("DYNAMIC_CAPABILITIES_CHANGED")
		assert.equal(2, #caps)
		assert.same({ HEAT_SETPOINT_MIN_F = "50", HEAT_SETPOINT_MAX_F = "86", COOL_SETPOINT_MIN_F = "54",
			COOL_SETPOINT_MAX_F = "90", HEAT_SETPOINT_MIN_C = "10", HEAT_SETPOINT_MAX_C = "30", COOL_SETPOINT_MIN_C = "12",
			COOL_SETPOINT_MAX_C = "32", CAN_CHANGE_SCALE = "false", HEAT_SETPOINT_RESOLUTION_F = "1",
			HEAT_SETPOINT_RESOLUTION_C = "0.5", COOL_SETPOINT_RESOLUTION_F = "1", COOL_SETPOINT_RESOLUTION_C = "0.5",
			TEMPERATURE_RESOLUTION_F = "1", TEMPERATURE_RESOLUTION_C = "0.5" }, caps[1])
		assert.same({ HEATCOOL_SETPOINTS_DEADBAND_C = "2", HEATCOOL_SETPOINTS_DEADBAND_F = "4" }, caps[2])
		h.p.ui.limits(1000, 3020, 1210, 3220)
		assert.same({ COOL_SETPOINT_MIN_C = "13" }, h.named("DYNAMIC_CAPABILITIES_CHANGED")[3])
	end)

	it("sends the scale only when it changes", function()
		local h = harness()
		h.p.ui.units(0)
		h.p.ui.units(0)
		h.p.ui.units(1)
		h.p.ui.units(7)
		assert.same({ { SCALE = "FAHRENHEIT" }, { SCALE = "CELSIUS" } }, h.named("SCALE_CHANGED"))
	end)

	it("sends a message, and an empty one to clear it", function()
		local h = harness()
		h.p.ui.message("another writer is changing the setpoints")
		h.p.ui.message("another writer is changing the setpoints")
		h.p.ui.message(nil)
		local list = {}
		for _, s in ipairs(h.sent) do if s[1] == "MESSAGE_CHANGED" then list[#list + 1] = s end end
		assert.equal(2, #list)
		assert.same({ MESSAGE = "" }, list[2][2])
		assert.is_true(list[2][3])
	end)

	it("sends nothing for presets or preset scheduling (K19)", function()
		local h = harness()
		h.p:refresh()
		for _, caps in ipairs(h.named("DYNAMIC_CAPABILITIES_CHANGED")) do
			assert.is_nil(caps.CAN_PRESET)
			assert.is_nil(caps.CAN_PRESET_SCHEDULE)
		end
	end)

	it("re-sends everything it holds on refresh, capabilities first, and nothing new without it (K9, K13)", function()
		local h = harness()
		h.p.ui.units(0)
		h.p.ui.limits(1000, 3020, 1200, 3220)
		h.p.ui.delta(200)
		h.p.ui.modes({ 0, 1, 2, 3, 4 })
		h.p.ui.mode(1)
		h.p.ui.fan(0)
		h.p.ui.setpoints(2000, 2560)
		h.p.ui.temperature(2150)
		h.p.ui.state(5)
		h.p.ui.humidity(40)
		h.p.ui.online(true)
		h.clear()
		h.p:refresh()
		local order = {}
		for _, s in ipairs(h.sent) do order[#order + 1] = s[1] end
		assert.equal("DYNAMIC_CAPABILITIES_CHANGED", order[1])
		for _, c in ipairs({ "SCALE_CHANGED", "ALLOWED_HVAC_MODES_CHANGED", "ALLOWED_FAN_MODES_CHANGED",
			"FAN_MODE_CHANGED", "HVAC_MODE_CHANGED", "HEAT_SETPOINT_CHANGED", "COOL_SETPOINT_CHANGED",
			"TEMPERATURE_CHANGED", "HVAC_STATE_CHANGED", "HUMIDITY_CHANGED", "MESSAGE_CHANGED", "CONNECTION" }) do
			assert.equal(1, #h.named(c), c)
		end
		assert.same({ CONNECTED = "true" }, h.named("CONNECTION")[1])
		h.clear()
		h.p.ui.setpoints(2000, 2560)
		h.p.ui.temperature(2150)
		assert.same({}, h.sent)
	end)

	it("reports the connection false at the first refresh, before any poll (K10)", function()
		local h = harness()
		h.p:refresh()
		assert.same({ { CONNECTED = "false" } }, h.named("CONNECTION"))
	end)
end)
