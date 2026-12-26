-- dk/proxy.lua: the thermostat proxy's commands in, the core's ui out (docs/design.md 6, 6.1, 6.3; K9, K26 to K36).
package.path = "src/daikin_local/?.lua;" .. package.path

local proxy = require("dk.proxy")

local DISPLAY_F = '<section label="Display"><object type="list" id="units" label="Units" command="DK_SET_UNITS"'
	.. ' value="Fahrenheit"><list maxselections="1" minselections="1"><item text="Fahrenheit" value="Fahrenheit"/>'
	.. '<item text="Celsius" value="Celsius"/></list></object></section>'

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

	it("takes no scale change (K26)", function()
		local h = harness()
		h.p.ui.units(0)
		h.clear()
		h.p:received("SET_SCALE", { SCALE = "CELSIUS" })
		assert.same({}, h.calls)
		assert.same({ { SCALE = "FAHRENHEIT" } }, h.named("SCALE_CHANGED"))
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
		assert.same({ { MODES = "Auto,On,Circulate,Clean 3 Hours" } }, h.named("ALLOWED_FAN_MODES_CHANGED"))
	end)

	it("maps Daikin's states once; outside 1 to 8 is Unknown, logged once (T32, T33, T35)", function()
		local h = harness()
		local shown = {}
		for _, s in ipairs({ 1, 2, 3, 4, 5, 6, 7, 8, 0, 9, 0 }) do
			h.p.ui.state(s)
			local list = h.named("HVAC_STATE_CHANGED")
			shown[#shown + 1] = list[#list].STATE
		end
		assert.same({ "Cool", "Dehumidify", "Heat", "Fan", "Idle", "Idle", "Idle", "Aux Heat", "Unknown", "Unknown",
			"Unknown" }, shown)
		local warned = 0
		for _, l in ipairs(h.logs) do if l[1] == "warn" then warned = warned + 1 end end
		assert.equal(2, warned)
		-- Every name shown is one the static capability lists.
		for name in pairs({ Off = 1, Cool = 1, Dehumidify = 1, Heat = 1, Fan = 1, Idle = 1, ["Aux Heat"] = 1,
			Unknown = 1 }) do
			assert.truthy(("," .. proxy.HVAC_STATES .. ","):find("," .. name .. ",", 1, true))
		end
	end)

	it("shows Off while the mode is off, and the state again when it is not (#92)", function()
		local h = harness()
		h.p.ui.mode(3)
		h.p.ui.state(5)
		h.p.ui.mode(0)
		assert.equal("Off", h.named("HVAC_STATE_CHANGED")[2].STATE)
		h.p.ui.state(3) -- whatever the thermostat says
		assert.equal(2, #h.named("HVAC_STATE_CHANGED"))
		h.p.ui.mode(1)
		assert.equal("Heat", h.named("HVAC_STATE_CHANGED")[3].STATE)
	end)

	it("shows the fan running when fanState says so or the thermostat calls (T36 revisited, #92)", function()
		local h = harness()
		h.p.ui.mode(1)
		local function fan() local l = h.named("FAN_STATE_CHANGED") return l[#l] and l[#l].STATE end
		h.p.ui.fan_state(0)
		h.p.ui.state(5)
		assert.equal("Off", fan())
		h.p.ui.state(3) -- heat called, fanState 0 (seen on the owner's Fit)
		assert.equal("On", fan())
		h.p.ui.state(6) -- waiting
		assert.equal("Off", fan())
		h.p.ui.fan_state(1) -- circulate
		assert.equal("On", fan())
		h.p.ui.fan_state(0)
		h.p.ui.state(8)
		assert.equal("On", fan())
		h.p.ui.mode(0)
		assert.equal("Off", fan())
		assert.truthy(("," .. "Off,On" .. ","):find(",On,", 1, true))
	end)

	it("flags a heat pump when emergency heat is offered (#92)", function()
		local h = harness()
		h.p.ui.modes({ 0, 1, 2, 3 })
		h.p.ui.modes({ 0, 1, 2, 3, 4 })
		assert.same({ { HAS_HEAT_PUMP = "false" }, { HAS_HEAT_PUMP = "true" } }, h.named("HEAT_PUMP_MODE"))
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
		assert.same({ CAN_PRESET = "true", CAN_PRESET_SCHEDULE = "true", HEAT_SETPOINT_MIN_F = "50",
			HEAT_SETPOINT_MAX_F = "86", COOL_SETPOINT_MIN_F = "54", COOL_SETPOINT_MAX_F = "90", HEAT_SETPOINT_MIN_C = "10", HEAT_SETPOINT_MAX_C = "30", COOL_SETPOINT_MIN_C = "12",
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

	it("switches presets on at the first refresh, the template waiting for the limits (K19, #88)", function()
		local h = harness()
		h.p:refresh()
		assert.equal("true", h.named("DYNAMIC_CAPABILITIES_CHANGED")[1].CAN_PRESET)
		assert.equal("true", h.named("DYNAMIC_CAPABILITIES_CHANGED")[1].CAN_PRESET_SCHEDULE)
		assert.same({}, h.named("PRESET_FIELDS_CHANGED"))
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
			"TEMPERATURE_CHANGED", "HVAC_STATE_CHANGED", "HUMIDITY_CHANGED", "MESSAGE_CHANGED", "CONNECTION",
			"PRESET_FIELDS_CHANGED", "PRESET_CHANGED" }) do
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

-- Presets (design 6.2, #88). A core that does what dk.app does with a target: the new targets come back as
-- ui.setpoints at once (the core settles after every entry point), unless it refuses them.
describe("presets (design 6.2, #88)", function()
	local function fixture(opts)
		opts = opts or {}
		local sent, calls, logs, device = {}, {}, {}, {}
		local store = { preset = opts.saved, hold = opts.hold, occurrence = opts.occurrence, weights = opts.weights,
			scale = opts.scale }
		local weights, told = {}, {}
		local clock = { t = opts.t or os.time({ year = 2026, month = 12, day = 21, hour = 7, min = 0, sec = 0 }) }
		local p
		p = proxy.new({
			send = function(command, params, allow_empty) sent[#sent + 1] = { command, params, allow_empty } end,
			log = function(level, text) logs[#logs + 1] = { level, text } end,
			send_device = function(command, params) device[#device + 1] = { command, params } end,
			store = { get = function(k) return store[k] end, set = function(k, v) store[k] = v end },
			time = function() return clock.t end,
			default_hold = function() return opts.default_hold end,
			sources = opts.sources,
			weights = function(w, name) weights[#weights + 1] = { w, name } end,
			show_units = function(u) told[#told + 1] = u == nil and "follow" or u end,
		})
		-- What dk.app does: the new targets come back at once, the override with them (cleared by the schedule).
		local core = { heat = 2060, cool = 2500, refuse = false, override = false }
		p:attach({
			user_target = function(_, heat, cool, clears)
				calls[#calls + 1] = { "user_target", heat, cool }
				if clears then calls[#calls].clears = true end
				if core.refuse then p.ui.setpoints(core.heat, core.cool) return end
				core.heat, core.cool = heat or core.heat, cool or core.cool
				if clears then core.override = false end
				p.ui.setpoints(core.heat, core.cool)
				p.ui.override(core.override)
			end,
			command = function(_, name)
				calls[#calls + 1] = { "command", name }
				if name == "Clear Manual Override" then core.override = false end
				p.ui.override(core.override)
			end,
		})
		p.ui.override(false)
		if not opts.no_units then p.ui.units(opts.units or 0) end
		p.ui.limits(1000, 3000, 1220, 3220) -- 50 to 86 °F, 54 to 90 °F (design 2.1)
		if not opts.no_targets then p.ui.setpoints(core.heat, core.cool) end
		local f = { p = p, sent = sent, calls = calls, logs = logs, device = device, store = store, core = core,
			clock = clock, weights = weights, told = told }
		-- A change at the wall, as the core reports it: new targets and the manual override on.
		function f.wall(heat, cool)
			core.heat, core.cool, core.override = heat, cool, true
			p.ui.setpoints(heat, cool)
			p.ui.override(true)
		end
		function f.last(command, key)
			local all = f.named(command)
			return all[#all] and all[#all][key]
		end
		function f.clear()
			for k in pairs(sent) do sent[k] = nil end
			for k in pairs(calls) do calls[k] = nil end
			for k in pairs(logs) do logs[k] = nil end
			for k in pairs(device) do device[k] = nil end
		end
		function f.named(command)
			local out = {}
			for _, x in ipairs(sent) do if x[1] == command then out[#out + 1] = x[2] end end
			return out
		end
		function f.last_preset()
			local all = f.named("PRESET_CHANGED")
			return all[#all] and all[#all].NAME
		end
		function f.logged(level, pattern)
			for _, l in ipairs(logs) do if l[1] == level and l[2]:match(pattern) then return true end end
			return false
		end
		return f
	end

	local function field(id, v) return "&lt;field id=&quot;" .. id .. "&quot; value=&quot;" .. v .. "&quot;/&gt;" end
	local function preset(name, heat, cool, extra)
		return '<preset ' .. (extra or "") .. 'name="' .. name .. '" preset_fields="&lt;preset_fields&gt;'
			.. (heat and field("heat_setpoint_f", heat) or "") .. (cool and field("cool_setpoint_f", cool) or "")
			.. '&lt;/preset_fields&gt;"/>'
	end
	local function list(...) return { XML = "<presets>" .. table.concat({ ... }) .. "</presets>" } end
	local HOME, AWAY = preset("Home", 69, 77), preset("Away", 64, 80)

	it("switches presets and their scheduling on with a template in the proxy's scale (K19, C2)", function()
		local f = fixture()
		local caps = {}
		for _, c in ipairs(f.named("DYNAMIC_CAPABILITIES_CHANGED")) do
			for k, v in pairs(c) do caps[k] = v end
		end
		assert.equal("true", caps.CAN_PRESET)
		assert.equal("true", caps.CAN_PRESET_SCHEDULE)
		local xml = f.named("PRESET_FIELDS_CHANGED")[1].XML
		assert.matches('id="heat_setpoint_f" type="number" label="Heat" min="50" max="86" res="1"', xml, 1, true)
		assert.matches('id="cool_setpoint_f" type="number" label="Cool" min="54" max="90" res="1"', xml, 1, true)
		f.clear()
		f.p.ui.units(1)
		xml = f.named("PRESET_FIELDS_CHANGED")[1].XML
		assert.matches('id="heat_setpoint_c" type="number" label="Heat" min="10" max="30" res="0.5"', xml, 1, true)
		assert.not_matches("_setpoint_f", xml)
	end)

	it("reads the list by name, as OS 3.4.2 sends it, and runs a preset (TS 130/_186, _187)", function()
		local f = fixture()
		f.p:received("SET_PRESETS", list(HOME, AWAY))
		assert.is_true(f.logged("info", "presets from Control4: 2 %[Home 69F/77F, Away 64F/80F%]"))
		f.clear()
		f.p:received("SET_PRESET", { NAME = "away" }) -- names compare without case (TS 130/_80)
		assert.same({ { "user_target", proxy.c_of_f(64), proxy.c_of_f(80) } }, f.calls)
		assert.same({ { NAME = "Away" } }, f.named("PRESET_CHANGED")) -- answered once
		assert.equal("Away", f.store.preset)
		-- Run again with nothing to change: still answered.
		f.clear()
		f.p:received("SET_PRESET", { NAME = "Away" })
		assert.same({ { NAME = "Away" } }, f.named("PRESET_CHANGED"))
	end)

	it("reads Celsius fields on a Celsius proxy, and an id when one is sent (K17)", function()
		local f = fixture({ units = 1 })
		f.p:received("SET_PRESETS", { XML = '<presets><preset preset_id="7" name="Cosy" preset_fields="&lt;'
			.. 'preset_fields&gt;' .. field("heat_setpoint_c", "21.5") .. field("cool_setpoint_c", "25")
			.. field("heat_setpoint_f", "70") .. '&lt;/preset_fields&gt;"/></presets>' })
		f.clear()
		f.p:received("SET_PRESET", { PRESET_ID = "7" })
		assert.same({ { "user_target", 2150, 2500 } }, f.calls)
		assert.equal("Cosy", f.last_preset())
	end)

	it("reads a list that came before the scale in the scale that follows (#88 review)", function()
		local f = fixture({ no_units = true, saved = "Cosy", no_targets = true })
		local fields = "&lt;preset_fields&gt;" .. field("heat_setpoint_f", "72") .. field("heat_setpoint_c", "22.5")
			.. field("cool_setpoint_f", "77") .. field("cool_setpoint_c", "25") .. "&lt;/preset_fields&gt;"
		local xml = { XML = '<presets><preset name="Cosy" preset_fields="' .. fields .. '"/></presets>' }
		f.p:received("SET_PRESETS", xml)
		f.p.ui.units(1)
		f.p.ui.setpoints(2250, 2500)
		assert.equal("Cosy", f.last_preset()) -- judged in °C: still Cosy
		f.clear()
		f.p:received("SET_PRESETS", xml) -- the same list again: no edit
		assert.same({}, f.calls)
		f.p:received("SET_PRESET", { NAME = "Cosy" })
		assert.same({ { "user_target", 2250, 2500 } }, f.calls)
	end)

	it("forgets a preset run before the first poll, and follows a rename by case", function()
		local f = fixture({ no_targets = true })
		f.core.refuse = true
		f.p.attach(f.p, { user_target = function() end }) -- the core before its first poll renders no targets
		f.p:received("SET_PRESETS", list(HOME))
		f.p:received("SET_PRESET", { NAME = "Home" })
		assert.equal("", f.last_preset())
		assert.equal("", f.store.preset)
		local g = fixture()
		g.p:received("SET_PRESETS", list(HOME))
		g.p:received("SET_PRESET", { NAME = "Home" })
		g.p:received("SET_PRESETS", list(preset("HOME", 69, 77)))
		assert.equal("HOME", g.last_preset())
	end)

	it("stops showing the preset once a target moves off it, and keeps it while it does not", function()
		local f = fixture()
		f.p:received("SET_PRESETS", list(HOME, AWAY))
		f.p:received("SET_PRESET", { NAME = "Home" })
		f.clear()
		f.p.ui.setpoints(proxy.c_of_f(69), proxy.c_of_f(77)) -- the same targets again: nothing sent
		f.p.ui.setpoints(proxy.c_of_f(69) + 10, proxy.c_of_f(77)) -- 69 °F still shown: still Home
		assert.same({}, f.named("PRESET_CHANGED"))
		f.p.ui.setpoints(proxy.c_of_f(70), proxy.c_of_f(77)) -- a change at the wall or in Navigator
		assert.same({ { NAME = "" } }, f.named("PRESET_CHANGED"))
		assert.equal("", f.store.preset)
		f.p.ui.setpoints(proxy.c_of_f(69), proxy.c_of_f(77)) -- back by hand: not Home again
		assert.equal(1, #f.named("PRESET_CHANGED"))
	end)

	it("shows no preset when the core refuses its targets", function()
		local f = fixture()
		f.p:received("SET_PRESETS", list(HOME))
		f.clear()
		f.p:received("SET_PRESETS", list(HOME, AWAY))
		f.core.refuse = true
		f.p:received("SET_PRESET", { NAME = "Away" })
		assert.equal("", f.last_preset())
	end)

	it("applies nothing for a preset it does not know, or before the list has come", function()
		local f = fixture()
		f.p:received("SET_PRESET", { NAME = "Home" })
		assert.same({}, f.calls)
		f.p:received("SET_PRESETS", list(HOME))
		f.p:received("SET_PRESET", { NAME = "Holiday" })
		f.p:received("SET_PRESETS", list(preset("Empty")))
		f.p:received("SET_PRESET", { NAME = "Empty" })
		assert.same({}, f.calls)
		assert.is_true(f.logged("warn", "Holiday is not in the list"))
		assert.is_true(f.logged("warn", "Empty has no heat or cool target"))
	end)

	it("follows the active preset edited, renamed and deleted (K22)", function()
		local f = fixture()
		f.p:received("SET_PRESETS", list(HOME, AWAY))
		f.p:received("SET_PRESET", { NAME = "Home" }) -- run by hand, it set the default hold: edits apply all the same
		f.clear()
		-- Edited: its new targets apply and it stays shown.
		f.p:received("SET_PRESETS", list(preset("Home", 70, 76), AWAY))
		assert.same({ { "user_target", proxy.c_of_f(70), proxy.c_of_f(76) } }, f.calls)
		assert.same({}, f.named("PRESET_CHANGED")) -- still Home: nothing new to say
		assert.equal("Home", f.store.preset)
		-- Another preset edited: nothing applies.
		f.clear()
		f.p:received("SET_PRESETS", list(preset("Home", 70, 76), preset("Away", 62, 82)))
		assert.same({}, f.calls)
		-- Renamed (previous_name, TS 130/_187).
		f.p:received("SET_PRESETS", list(preset("House", 70, 76, 'previous_name="Home" '), preset("Away", 62, 82)))
		assert.equal("House", f.last_preset())
		assert.equal("House", f.store.preset)
		-- Deleted: no preset shown, the targets stay.
		f.clear()
		f.p:received("SET_PRESETS", list(preset("Away", 62, 82)))
		assert.same({}, f.calls)
		assert.equal("", f.last_preset())
		assert.same({ 2110, 2440 }, { f.core.heat, f.core.cool })
	end)

	it("keeps the saved preset across a reload until the list and the targets judge it", function()
		local f = fixture({ saved = "Home", no_targets = true })
		f.p:refresh()
		assert.equal("Home", f.last_preset())
		f.p:received("SET_PRESETS", list(HOME)) -- no targets yet: not judged
		assert.equal("Home", f.last_preset())
		assert.same({}, f.calls) -- a list after a reload is no edit
		f.p.ui.setpoints(proxy.c_of_f(69), proxy.c_of_f(77))
		assert.equal("Home", f.last_preset())
		local g = fixture({ saved = "Home" })
		g.p:received("SET_PRESETS", list(HOME)) -- the targets are 2060/2500 (69/77 °F)
		assert.equal("Home", g.last_preset())
		local k = fixture({ saved = "Away" })
		k.p:received("SET_PRESETS", list(HOME, AWAY))
		assert.equal("", k.last_preset())
	end)

	it("creates Home, Away and Sleep once, leaving a preset of that name alone (K10, D32)", function()
		local f = fixture()
		f.p:create_presets()
		assert.same({}, f.device) -- no list yet
		assert.is_true(f.logged("warn", "has not sent its preset list yet"))
		f.p:received("SET_PRESETS", list(preset("home", 70, 74)))
		f.clear()
		f.p:create_presets()
		assert.equal(2, #f.device)
		assert.same({ "PRESET_ADD", { NAME = "Away", PRESET_FIELDS = '<preset_fields>'
			.. '<field id="heat_setpoint_f" value="64"/><field id="cool_setpoint_f" value="80"/></preset_fields>' } },
			f.device[1])
		assert.equal("Sleep", f.device[2][2].NAME)
		assert.matches('value="66".*value="76"', f.device[2][2].PRESET_FIELDS)
		assert.is_true(f.logged("info", "home is there already") or f.logged("info", "Home is there already"))
	end)

	it("skips a starter outside the thermostat's limits", function()
		local f = fixture()
		f.p.ui.limits(1000, 1800, 1220, 3220) -- heat up to about 64 °F only
		f.p:received("SET_PRESETS", list())
		f.p:create_presets()
		assert.equal(1, #f.device)
		assert.equal("Away", f.device[1][2].NAME)
	end)

	-- Sensor weights per preset (D33, #98).
	local function weighted(name, heat, cool, w)
		local extra = {}
		for k, v in pairs(w) do extra[#extra + 1] = field("weight_" .. k, v) end
		table.sort(extra)
		return '<preset name="' .. name .. '" preset_fields="&lt;preset_fields&gt;' .. field("heat_setpoint_f", heat)
			.. field("cool_setpoint_f", cool) .. table.concat(extra) .. '&lt;/preset_fields&gt;"/>'
	end

	it("adds a weight field per source in use to the template, labels escaped and cut (D33)", function()
		local f = fixture({ sources = function()
			return { { key = "t", label = "Thermostat weight" }, { key = 3, label = 'Den & "Office" weight' },
				{ key = 4, label = string.rep("x", 60) } }
		end })
		local xml = f.named("PRESET_FIELDS_CHANGED")[1].XML
		-- List fields: the app shows no custom number field (measured on the iOS app, OS 3.4.2, #98).
		assert.matches('<field id="weight_t" type="list" label="Thermostat weight"><list><item text="0" value="0"/>',
			xml, 1, true)
		assert.matches('<item text="10" value="10"/></list></field>', xml, 1, true)
		assert.matches('id="weight_3" type="list" label="Den &amp; &quot;Office&quot; weight"', xml, 1, true)
		assert.matches('id="weight_4" type="list" label="' .. string.rep("x", 40) .. '"', xml, 1, true)
		assert.is_true(xml:find("weight_t", 1, true) > xml:find("cool_setpoint_f", 1, true))
		-- The sources change: the template again; the same sources: nothing.
		f.clear()
		f.p:sources_changed()
		assert.same({}, f.named("PRESET_FIELDS_CHANGED"))
	end)

	it("hands on the weights of the preset run by hand, and the Composer weights before any (D33)", function()
		local f = fixture()
		f.p:received("SET_PRESETS", list(weighted("Home", 69, 77, { t = 2, [1] = 0 }), AWAY))
		assert.same({ { nil, nil } }, f.weights)
		f.p:received("SET_PRESET", { NAME = "Home" })
		assert.same({ { t = 2, [1] = 0 }, "Home" }, f.weights[2])
		assert.equal("Home", f.store.weights)
		-- A preset with no weight fields: an empty table, every source at its Composer weight.
		f.p:received("SET_PRESET", { NAME = "Away" })
		assert.same({ {}, "Away" }, f.weights[3])
	end)

	it("follows an edit, under a hold too, a rename, and a deletion of that preset (D33)", function()
		local f = fixture({ weights = "Home" })
		f.p:received("SET_PRESETS", list(weighted("Home", 69, 77, { t = 1 })))
		assert.same({ { t = 1 }, "Home" }, f.weights[1])
		f.wall(proxy.c_of_f(70), proxy.c_of_f(77)) -- a hold now
		f.p:received("SET_PRESETS", list(weighted("Home", 69, 77, { t = 1, [2] = 4 })))
		assert.same({ { t = 1, [2] = 4 }, "Home" }, f.weights[2])
		assert.same({}, (function() local c = {} for _, x in ipairs(f.calls) do
			if x[1] == "user_target" then c[#c + 1] = x end end return c end)())
		f.p:received("SET_PRESETS", list(weighted("Day", 69, 77, { t = 1, [2] = 4 }):gsub("<preset ",
			'<preset previous_name="Home" ', 1)))
		assert.equal("Day", f.store.weights)
		assert.same({ { t = 1, [2] = 4 }, "Day" }, f.weights[3])
		f.p:received("SET_PRESETS", list(weighted("Day", 69, 77, { t = 1, [2] = 4 })))
		assert.equal(3, #f.weights) -- the same weights: nothing handed on
		f.p:received("SET_PRESETS", list(AWAY))
		assert.same({ nil, nil }, f.weights[4])
		-- Deleted is forgotten: a new preset of that name later does not take its place.
		assert.equal("", f.store.weights)
		f.p:received("SET_PRESETS", list(AWAY, weighted("Day", 70, 77, { t = 9 })))
		assert.equal(4, #f.weights)
	end)

	it("takes the active preset's weights when none was saved yet (an upgrade, #103)", function()
		local f = fixture({ saved = "Home" })
		f.p:received("SET_PRESETS", list(weighted("Home", 69, 77, { t = 1 })))
		assert.same({ { t = 1 }, "Home" }, f.weights[1])
	end)

	it("hands the weights on again when the core attaches after the list (review)", function()
		local f = fixture({ weights = "Home" })
		f.p:received("SET_PRESETS", list(weighted("Home", 69, 77, { t = 1 })))
		f.p:attach({})
		assert.same({ { t = 1 }, "Home" }, f.weights[2])
	end)

	it("hands on the weights of the event hold off applies", function()
		local f = fixture()
		f.p:received("SET_PRESETS", list(weighted("Home", 69, 77, { [2] = 6 })))
		f.p:received("SET_EVENTS", { XML = '<events><event preset="Home" weekday="1" hour="6" minute="0"/></events>' })
		f.p:received("SET_EVENT", { PRESET = "Home" })
		f.wall(proxy.c_of_f(72), proxy.c_of_f(77))
		f.p:received("SET_PRESETS", list(weighted("Home", 69, 77, { [2] = 6 }), AWAY))
		f.p:received("SET_PRESET", { NAME = "Away" })
		assert.same({ {}, "Away" }, f.weights[#f.weights])
		f.p:received("SET_MODE_HOLD", { MODE = "Off" })
		assert.same({ { [2] = 6 }, "Home" }, f.weights[#f.weights])
	end)

	it("cuts a label on a character, never inside one", function()
		local presets = require("dk.presets")
		assert.equal("ab", presets.cut("ab\195\169", 3))
		assert.equal("ab\195\169", presets.cut("ab\195\169", 4))
		assert.equal("abc", presets.cut("abc", 40))
	end)

	it("hands on a scheduled preset's weights", function()
		local f = fixture()
		f.p:received("SET_PRESETS", list(weighted("Home", 69, 77, { [1] = 5 })))
		f.p:received("SET_EVENTS", { XML = '<events><event preset="Home" weekday="1" hour="7" minute="0"/></events>' })
		f.p:received("SET_EVENT", { PRESET = "Home" })
		assert.same({ { [1] = 5 }, "Home" }, f.weights[#f.weights])
	end)

	-- Rooms in Extras (design 6.1, D34, #108).
	it("shows the rooms in Extras: setup once per shape, the state after it and at every call", function()
		local srcs = { { key = "t", label = "Thermostat weight", name = "Thermostat" },
			{ key = 1, label = "Bed & Bath weight", name = "Bed & Bath" } }
		local f = fixture({ sources = function() return srcs end })
		f.clear()
		f.p.ui.rooms({ "avg=68.6 °F", "1=69.0 °F", "t=68.2 °F", "2=70.0 °F" }) -- slot 2 has no source: not shown
		local caps = f.named("DYNAMIC_CAPABILITIES_CHANGED")
		assert.equal("true", caps[#caps].HAS_EXTRAS)
		assert.equal('<extras_setup><extra><section label="Rooms">'
			.. '<object type="text" id="room_avg" label="Average" value="68.6 °F"/>'
			.. '<object type="text" id="room_1" label="Bed &amp; Bath" value="69.0 °F"/>'
			.. '<object type="text" id="room_t" label="Thermostat" value="68.2 °F"/>'
			.. "</section>" .. DISPLAY_F .. "</extra></extras_setup>", f.named("EXTRAS_SETUP_CHANGED")[1].XML)
		-- The state goes with the setup, so the proxy never keeps an older one beside it (#135).
		assert.equal(1, #f.named("EXTRAS_STATE_CHANGED"))
		assert.equal("EXTRAS_STATE_CHANGED", f.sent[#f.sent][1])
		f.clear()
		f.p.ui.rooms({ "avg=68.6 °F", "1=69.0 °F", "t=68.2 °F" }) -- the same again, for an app that missed it (#135)
		assert.equal(1, #f.named("EXTRAS_STATE_CHANGED"))
		assert.same({}, f.named("EXTRAS_SETUP_CHANGED"))
		f.clear()
		f.p.ui.rooms({ "avg=68.6 °F", "1=69.0 °F, not in Sleep", "t=68.2 °F" })
		assert.same({}, f.named("EXTRAS_SETUP_CHANGED"))
		assert.equal('<extras_state><extra><object id="room_avg" value="68.6 °F"/>'
			.. '<object id="room_1" value="69.0 °F, not in Sleep"/><object id="room_t" value="68.2 °F"/>'
			.. '<object id="units" value="Fahrenheit"/></extra></extras_state>', f.named("EXTRAS_STATE_CHANGED")[1].XML)
		-- A source gone: the setup again; a refresh sends it all again.
		srcs[2] = nil
		f.clear()
		f.p:sources_changed()
		assert.equal(1, #f.named("EXTRAS_SETUP_CHANGED"))
		assert.is_nil(f.named("EXTRAS_SETUP_CHANGED")[1].XML:find("room_1", 1, true))
		f.clear()
		f.p:refresh()
		assert.equal(1, #f.named("EXTRAS_SETUP_CHANGED"))
	end)

	it("shows the offset and the thermostat's own setpoints in a Setpoints section after Rooms (#114)", function()
		local srcs = { { key = "t", label = "Thermostat weight", name = "Thermostat" } }
		local f = fixture({ sources = function() return srcs end })
		f.clear()
		f.p.ui.rooms({ "avg=68.0 °F", "t=70.5 °F", "off=+2.5 °F", "heat=70.5 °F", "cool=78.4 °F" })
		assert.equal('<extras_setup><extra><section label="Rooms">'
			.. '<object type="text" id="room_avg" label="Average" value="68.0 °F"/>'
			.. '<object type="text" id="room_t" label="Thermostat" value="70.5 °F"/>'
			.. '</section><section label="Setpoints">'
			.. '<object type="text" id="sp_offset" label="Offset" value="+2.5 °F"/>'
			.. '<object type="text" id="sp_heat" label="Thermostat heat" value="70.5 °F"/>'
			.. '<object type="text" id="sp_cool" label="Thermostat cool" value="78.4 °F"/>'
			.. "</section>" .. DISPLAY_F .. "</extra></extras_setup>", f.named("EXTRAS_SETUP_CHANGED")[1].XML)
		f.clear()
		f.p.ui.rooms({ "avg=68.0 °F", "t=70.5 °F", "off=none", "heat=68.0 °F", "cool=75.9 °F" }) -- values only
		assert.same({}, f.named("EXTRAS_SETUP_CHANGED"))
		assert.equal('<extras_state><extra><object id="room_avg" value="68.0 °F"/><object id="room_t" value="70.5 °F"/>'
			.. '<object id="sp_offset" value="none"/><object id="sp_heat" value="68.0 °F"/>'
			.. '<object id="sp_cool" value="75.9 °F"/><object id="units" value="Fahrenheit"/></extra></extras_state>',
			f.named("EXTRAS_STATE_CHANGED")[1].XML)
	end)

	-- Navigator's own scale (D36, #116): the thermostat keeps its units; nothing is written to it.
	it("switches Navigator to Celsius from the Extras, keeps the pick, and leaves the thermostat alone", function()
		local srcs = { { key = "t", label = "Thermostat weight", name = "Thermostat" } }
		local f = fixture({ sources = function() return srcs end }) -- the thermostat in °F, targets 2060 / 2500
		f.p.ui.rooms({ "avg=68.0 °F", "t=70.5 °F" })
		assert.same({ "follow" }, f.told) -- nothing picked yet: the thermostat's units
		f.clear()
		f.p:received("DK_SET_UNITS", { value = "Celsius" })
		assert.equal("CELSIUS", f.last("SCALE_CHANGED", "SCALE"))
		assert.equal("20.5", f.last("HEAT_SETPOINT_CHANGED", "SETPOINT")) -- 2060 on the 0.5 °C grid
		assert.equal("25", f.last("COOL_SETPOINT_CHANGED", "SETPOINT"))
		assert.equal("C", f.store.scale)
		assert.same({ "follow", 1 }, f.told) -- the core's rows follow
		assert.matches('id="units" value="Celsius"', f.last("EXTRAS_STATE_CHANGED", "XML"))
		assert.same({}, f.calls) -- no write to the thermostat: nothing reaches the core's targets
		-- A setpoint from Navigator is read in Celsius now.
		f.p:received("SET_SETPOINT_HEAT", { FAHRENHEIT = "70.7", CELSIUS = "21.5" })
		assert.same({ "user_target", 2150, nil }, f.calls[1])
		-- The thermostat's units moving changes nothing Navigator shows while the pick stands.
		f.clear()
		f.p.ui.units(1)
		f.p.ui.units(0)
		assert.same({}, f.named("SCALE_CHANGED"))
		-- Back to Fahrenheit, by its word or its letter.
		f.p:received("DK_SET_UNITS", { units = "F" })
		assert.equal("FAHRENHEIT", f.last("SCALE_CHANGED", "SCALE"))
		assert.equal("F", f.store.scale)
	end)

	it("starts in the kept pick after a reload and refuses a word it does not know", function()
		local f = fixture({ scale = "C" })
		assert.same({ 1 }, f.told)
		assert.equal("CELSIUS", f.last("SCALE_CHANGED", "SCALE"))
		f.clear()
		f.p:received("DK_SET_UNITS", { value = "Kelvin" })
		assert.same({}, f.named("SCALE_CHANGED"))
		assert.equal("C", f.store.scale)
		local warned = false
		for _, l in ipairs(f.logs) do if l[1] == "warn" and l[2]:find("not understood") then warned = true end end
		assert.is_true(warned)
	end)

	-- Hold and the schedule's events (design 6.2; K20, K21, E11; D31; #90). The clock is Monday 2026-12-21 07:00.
	local function event(name, day, hour, minute)
		return string.format('<event preset_id="1" preset="%s" weekday="%d" hour="%d" minute="%d"/>', name, day, hour,
			minute)
	end
	local function events(...) return { XML = "<events>" .. table.concat({ ... }) .. "</events>" } end
	local SLEEP = preset("Sleep", 66, 76)
	local WEEKDAYS = events(event("Home", 1, 7, 0), event("Away", 1, 9, 0), event("Sleep", 0, 22, 0),
		event("Sleep", 1, 22, 0))

	local function scheduled(opts)
		local f = fixture(opts)
		f.p:received("SET_PRESETS", list(HOME, AWAY, SLEEP))
		f.p:received("SET_EVENTS", WEEKDAYS)
		f.p:refresh()
		f.clear()
		return f
	end

	it("offers Off, Until Next and Permanent, Off at first (K21)", function()
		local f = fixture()
		f.p:refresh()
		assert.same({ { MODES = "Off,Until Next,Permanent" } }, f.named("ALLOWED_HOLD_MODES_CHANGED"))
		assert.equal("Off", f.last("HOLD_MODE_CHANGED", "MODE"))
		assert.is_true(f.logged("info", "schedule from Control4") == false)
	end)

	it("applies an event due under no hold, clearing the override, and names its preset", function()
		local f = scheduled()
		f.p:received("SET_EVENT", { PRESET = "Home" })
		assert.same({ { "user_target", proxy.c_of_f(69), proxy.c_of_f(77), clears = true } }, f.calls)
		assert.equal("Home", f.last_preset())
		assert.equal("home|2026-12-21 07:00", f.store.occurrence)
	end)

	it("does nothing for the same occurrence sent again: a replay clears no hold (E11, K20)", function()
		local f = scheduled()
		f.p:received("SET_EVENT", { PRESET = "Home" })
		f.clock.t = f.clock.t + 1800
		f.wall(proxy.c_of_f(70), proxy.c_of_f(77)) -- a change at the wall: Until Next
		assert.equal("Until Next", f.p.hold)
		f.clear()
		f.p:received("SET_EVENT", { PRESET = "Home" }) -- the driver reconnected
		assert.same({}, f.calls)
		assert.equal("Until Next", f.p.hold)
		assert.equal(proxy.c_of_f(70), f.core.heat)
	end)

	it("knows a replay across a reload from the saved occurrence", function()
		local f = scheduled({ occurrence = "home|2026-12-21 07:00", hold = "Until Next" })
		f.clock.t = f.clock.t + 600
		f.p:received("SET_EVENT", { PRESET = "Home" })
		assert.same({}, f.calls)
		assert.equal("Until Next", f.p.hold)
		assert.same({}, f.named("HOLD_MODE_CHANGED"))
	end)

	it("applies an occurrence missed while Director was down (E11)", function()
		local f = scheduled({ occurrence = "sleep|2026-12-20 22:00" })
		f.clock.t = f.clock.t + 3 * 3600 -- 10:00: Away is in force since 09:00
		f.p:received("SET_EVENT", { PRESET = "Away" })
		assert.same({ { "user_target", proxy.c_of_f(64), proxy.c_of_f(80), clears = true } }, f.calls)
		assert.equal("away|2026-12-21 09:00", f.store.occurrence)
	end)

	it("takes an event sent a little before its minute as that occurrence", function()
		local f = scheduled()
		f.clock.t = f.clock.t + 2 * 3600 - 30 -- 08:59:30
		f.p:received("SET_EVENT", { PRESET = "Away" })
		assert.equal("away|2026-12-21 09:00", f.store.occurrence)
	end)

	it("sets the default hold on a change by hand, only when none is on (D31)", function()
		local f = scheduled()
		f.p:received("SET_SETPOINT_HEAT", { FAHRENHEIT = "70" })
		assert.equal("Until Next", f.last("HOLD_MODE_CHANGED", "MODE"))
		assert.equal("Until Next", f.store.hold)
		local g = scheduled({ default_hold = "Permanent" })
		g.p:received("SET_PRESET", { NAME = "Away" })
		assert.equal("Permanent", g.p.hold)
		local k = scheduled({ hold = "Permanent" })
		k.wall(proxy.c_of_f(71), proxy.c_of_f(77))
		assert.equal("Permanent", k.p.hold) -- a hold on stays as it is
		local m = scheduled()
		m.p:received("SET_SETPOINT_HEAT", { FAHRENHEIT = "69" }) -- the same target: no change, no hold
		assert.equal("Off", m.p.hold)
	end)

	it("ends Until Next at the next event and applies it", function()
		local f = scheduled()
		f.wall(proxy.c_of_f(72), proxy.c_of_f(77))
		f.clear()
		f.clock.t = f.clock.t + 2 * 3600
		f.p:received("SET_EVENT", { PRESET = "Away" })
		assert.equal("Off", f.last("HOLD_MODE_CHANGED", "MODE"))
		assert.same({ proxy.c_of_f(64), proxy.c_of_f(80), false }, { f.core.heat, f.core.cool, f.core.override })
		assert.equal("Away", f.last_preset())
	end)

	it("keeps Until Next when an edit of the schedule sends an event from before the hold (seen on 3.4.2, #90)", function()
		local f = scheduled()
		f.clock.t = f.clock.t + 1800 -- 07:30
		f.p:received("SET_SETPOINT_HEAT", { FAHRENHEIT = "70" })
		assert.equal("Until Next", f.p.hold)
		f.clear()
		f.p:received("SET_EVENTS", events(event("Home", 1, 7, 0), event("Sleep", 1, 7, 15), event("Away", 1, 9, 0)))
		f.p:received("SET_EVENT", { PRESET = "Sleep" }) -- the event in force after the edit: 07:15
		assert.same({}, f.calls)
		assert.equal("Until Next", f.p.hold)
		assert.equal("sleep|2026-12-21 07:15", f.store.occurrence)
		f.clock.t = f.clock.t + 5400 -- 09:00: the next event
		f.p:received("SET_EVENT", { PRESET = "Away" })
		assert.equal("Off", f.p.hold)
		assert.equal(proxy.c_of_f(64), f.core.heat)
	end)

	it("records and does not apply an event under Permanent", function()
		local f = scheduled({ hold = "Permanent" })
		f.clock.t = f.clock.t + 2 * 3600
		f.p:received("SET_EVENT", { PRESET = "Away" })
		assert.same({}, f.calls)
		assert.equal("Permanent", f.p.hold)
		assert.equal("away|2026-12-21 09:00", f.store.occurrence)
	end)

	it("takes a hold set in Control4; Off applies the event in force and clears the override", function()
		local f = scheduled()
		f.p:received("SET_MODE_HOLD", { MODE = "Permanent" })
		assert.equal("Permanent", f.last("HOLD_MODE_CHANGED", "MODE"))
		f.wall(proxy.c_of_f(73), proxy.c_of_f(78))
		f.clear()
		f.clock.t = f.clock.t + 3 * 3600 -- 10:00
		f.p:received("SET_MODE_HOLD", { MODE = "Off" })
		assert.same({ { "user_target", proxy.c_of_f(64), proxy.c_of_f(80), clears = true } }, f.calls)
		assert.same({ "Off", "Away", false }, { f.p.hold, f.last_preset(), f.core.override })
		f.p:received("SET_HOLD_MODE", { MODE = "Sometimes" })
		assert.equal("Off", f.last("HOLD_MODE_CHANGED", "MODE"))
		assert.is_true(f.logged("warn", "hold Sometimes is not one of"))
	end)

	it("with no schedule, hold off clears the override and keeps the targets", function()
		local f = fixture()
		f.wall(proxy.c_of_f(73), proxy.c_of_f(78))
		f.clear()
		f.p:received("SET_MODE_HOLD", { MODE = "Off" })
		assert.same({ { "command", "Clear Manual Override" } }, f.calls)
		assert.equal("Off", f.p.hold)
		assert.is_false(f.core.override)
	end)

	it("takes the override cleared by its command as hold off", function()
		local f = scheduled()
		f.wall(proxy.c_of_f(73), proxy.c_of_f(78))
		assert.equal("Until Next", f.p.hold)
		f.core.override = false
		f.p.ui.override(false) -- Clear Manual Override, from programming
		assert.equal("Off", f.p.hold)
	end)

	it("waits for the lists after a reload, so a replay before them changes nothing (review, #90)", function()
		local f = fixture({ occurrence = "home|2026-12-21 07:00", hold = "Until Next" })
		f.p:received("SET_EVENT", { PRESET = "Home" }) -- before SET_PRESETS and SET_EVENTS
		assert.same({}, f.calls)
		f.p:received("SET_PRESETS", list(HOME, AWAY, SLEEP))
		f.p:received("SET_EVENTS", WEEKDAYS)
		assert.same({}, f.calls) -- judged now: the same occurrence
		assert.equal("Until Next", f.p.hold)
		-- The saved list serves when SET_EVENTS has not come yet.
		local g = fixture({ occurrence = "home|2026-12-21 07:00", hold = "Until Next" })
		g.store.events = WEEKDAYS.XML
		g.p:received("SET_PRESETS", list(HOME, AWAY, SLEEP))
		g.p:received("SET_EVENT", { PRESET = "Home" })
		assert.same({}, g.calls)
		-- A real event before the lists is applied once they come.
		local k = fixture({ occurrence = "sleep|2026-12-20 22:00" })
		k.p:received("SET_EVENT", { PRESET = "Home" })
		k.p:received("SET_EVENTS", WEEKDAYS)
		k.p:received("SET_PRESETS", list(HOME, AWAY, SLEEP))
		assert.same({ { "user_target", proxy.c_of_f(69), proxy.c_of_f(77), clears = true } }, k.calls)
	end)

	it("answers PRESET_CHANGED under Permanent, and applies an edit of the active preset under a hold (#110)", function()
		local f = scheduled()
		f.p:received("SET_EVENT", { PRESET = "Home" })
		f.p:received("SET_MODE_HOLD", { MODE = "Permanent" })
		f.clear()
		f.clock.t = f.clock.t + 2 * 3600
		f.p:received("SET_EVENT", { PRESET = "Away" })
		assert.same({ { NAME = "Home" } }, f.named("PRESET_CHANGED"))
		f.p:received("SET_PRESETS", list(preset("Home", 70, 76), AWAY, SLEEP))
		assert.same({ { "user_target", proxy.c_of_f(70), proxy.c_of_f(76) } }, f.calls)
		assert.equal("Permanent", f.store.hold)
	end)

	it("ignores an event for a preset it does not know, but records the occurrence", function()
		local f = scheduled()
		f.p:received("SET_EVENT", { PRESET = "Holiday" })
		assert.same({}, f.calls)
		assert.equal("holiday|2026-12-21", f.store.occurrence)
	end)
end)

describe("dk.presets", function()
	local presets = require("dk.presets")

	it("parses names, ids, previous names and fields, and never raises", function()
		local got = presets.parse('<presets><preset preset_id="1" name="A &amp; B" previous_name=\'Old\' '
			.. 'preset_fields="&lt;preset_fields&gt;&lt;field id=&quot;x&quot; value=&quot;1&quot;/&gt;'
			.. '&lt;/preset_fields&gt;"/><preset preset_fields=""/></presets>')
		assert.same({ { name = "A & B", id = "1", previous = "Old", fields = { x = "1" } } }, got)
		assert.same({}, presets.parse(nil))
		assert.same({}, presets.parse("<presets><preset"))
		assert.same({}, presets.parse("<presets/>"))
	end)

	it("keeps D32's starters", function()
		assert.same({ { name = "Home", heat_f = 69, cool_f = 77 }, { name = "Away", heat_f = 64, cool_f = 80 },
			{ name = "Sleep", heat_f = 66, cool_f = 76 } }, presets.STARTERS)
	end)
end)

describe("dk.presets events (#90)", function()
	local presets = require("dk.presets")

	it("parses events and skips bad ones", function()
		local got = presets.parse_events('<events><event preset_id="3" preset="Home" weekday="1" hour="7" minute="0"/>'
			.. '<event preset="X" weekday="7" hour="1" minute="0"/><event weekday="1" hour="1" minute="0"/></events>')
		assert.same({ { preset = "Home", id = "3", weekday = 1, hour = 7, minute = 0 } }, got)
		assert.same({}, presets.parse_events(nil))
	end)

	it("finds the occurrence in force, across the week's end", function()
		local ev = { { preset = "Sleep", weekday = 6, hour = 23, minute = 0 }, { preset = "Home", weekday = 1,
			hour = 7, minute = 0 } }
		local sun = os.time({ year = 2026, month = 12, day = 20, hour = 12, min = 0, sec = 0 })
		assert.equal("sleep|2026-12-19 23:00", (presets.in_force(ev, sun)))
		local key, name, at = presets.in_force(ev, sun + 86400) -- Monday noon
		assert.same({ "home|2026-12-21 07:00", "Home" }, { key, name })
		assert.equal(os.time({ year = 2026, month = 12, day = 21, hour = 7, min = 0, sec = 0 }), at)
		assert.is_nil(presets.in_force({}, sun))
		assert.is_nil(presets.in_force(ev, sun, "Away"))
	end)

	it("dates an occurrence by calendar days, whatever the clock's zone does", function()
		local ev = { { preset = "Home", weekday = 0, hour = 0, minute = 30 } }
		local sun = os.time({ year = 2027, month = 3, day = 14, hour = 10, min = 0, sec = 0 })
		assert.equal("home|2027-03-14 00:30", (presets.in_force(ev, sun)))
		local function at(day, hour, min) return os.time({ year = 2027, month = 3, day = day, hour = hour, min = min }) end
		assert.equal("home|2027-03-14 00:30", (presets.in_force(ev, at(14, 1, 0))))
		assert.equal("home|2027-03-14 00:30", (presets.in_force(ev, at(14, 23, 0))))
		assert.equal("home|2027-03-07 00:30", (presets.in_force(ev, at(14, 0, 0))))
		assert.equal("home|2027-03-14 00:30", (presets.in_force(ev, at(15, 0, 0))))
	end)
end)
