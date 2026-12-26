-- The whole driver on the fake Director: driver.lua, the Control4 side and the real core (dk/app.lua) against a
-- fake thermostat that answers the Local API over C4:url (docs/design.md sections 3, 4.4, 6; issues #57, #58).
package.path = "src/daikin_local/?.lua;tests/helpers/?.lua;tests/?.lua;" .. package.path

local fake = require("fake_c4")
local json = require("dkjson")

local ADDRESS = "10.0.2.180"
local PROXY = 5001

describe("the joined driver", function()
	local real_print, th, posts, gets

	-- The thermostat in the API's own floats: 68 °F heat, 76 °F cool, heat mode, idle.
	local function thermostat()
		th = {
			name = "Room A", mode = 1, availableModes = { 0, 1, 2, 3, 4 }, state = 5, fan = 0, fanState = 0,
			tempUnits = 0, spaceTemp = 20.0, heatSetpoint = 20.0, coolSetpoint = 24.4, heatSetpointMin = 10,
			heatSetpointMax = 30.2, coolSetpointMin = 12, coolSetpointMax = 32.2, setpointDelta = 2, spaceHum = 45,
		}
		posts, gets = {}, 0
	end

	local function serve(c4)
		for _, t in ipairs(c4.open_transfers()) do
			local path = t.url:match("^http://[^/]+(/.*)$")
			if t.method == "GET" and path == "/" then
				gets = gets + 1
				t:respond(200, json.encode({ model = "ONETOUCH", api_ver = 1, firmware = "4.1.6", brand = "DK" }), {})
			elseif t.method == "GET" and path == "/query/info" then
				gets = gets + 1
				t:respond(200, json.encode(th), {})
			elseif t.method == "POST" and path == "/control" then
				posts[#posts + 1] = t.data
				for k, v in tostring(t.data):gmatch("([%w]+)=([%-%d%.]+)") do
					th[k] = tonumber(v)
				end
				t:respond(200, "", {})
			else
				t:respond(404, "", {})
			end
		end
	end

	local function run(c4, seconds)
		for _ = 1, seconds * 2 do
			c4.advance(500)
			serve(c4)
		end
	end

	-- A start of the driver: `properties` as Composer holds them, `persist` what Director kept (nil: nothing).
	local function boot(properties, persist)
		for name in pairs(package.loaded) do
			if name:match("^dk%.") then package.loaded[name] = nil end
		end
		local env, c4 = fake.load_driver("daikin_local", properties or {})
		c4.GetDriverConfigInfo = function() return "12" end
		for k, v in pairs(persist or {}) do
			c4.persist[k] = v
		end
		fake.as(env, env.OnDriverInit, "DIT_ADDING")
		fake.as(env, env.OnDriverLateInit, "DIT_ADDING")
		return env, c4
	end

	local function type_address(env, c4)
		env.Properties["Address"] = ADDRESS
		fake.as(env, env.OnPropertyChanged, "Address")
		run(c4, 300)
	end

	local function copy(t)
		local out = {}
		for k, v in pairs(t) do out[k] = v end
		return out
	end

	-- The last value the proxy was told for one notification's parameter, or nil.
	local function told(c4, command, param)
		local value
		for _, m in ipairs(c4.proxy_messages(PROXY)) do
			if m[1] == command and type(m[2]) == "table" and m[2][param] ~= nil then
				value = tostring(m[2][param])
			end
		end
		return value
	end

	before_each(function()
		real_print = print
		_G.print = function() end
		package.preload["common.build_kind"] = function() return "release" end
		package.preload["common.devloop"] = function() return { start = function() end, stop = function() end } end
		thermostat()
	end)

	after_each(function()
		_G.print = real_print
		package.preload["common.build_kind"] = nil
		package.preload["common.devloop"] = nil
		for name in pairs(package.loaded) do
			if name:match("^dk%.") or name == "common.build_kind" or name == "common.devloop" then
				package.loaded[name] = nil
			end
		end
	end)

	it("asks nothing and writes nothing before a thermostat is chosen, and shows no targets", function()
		local _, c4 = boot()
		run(c4, 120)
		assert.equal(0, gets)
		assert.equal(0, #posts)
		assert.equal("false", told(c4, "CONNECTION", "CONNECTED"))
		assert.is_nil(told(c4, "HEAT_SETPOINT_CHANGED", "SETPOINT"))
		assert.is_nil(told(c4, "COOL_SETPOINT_CHANGED", "SETPOINT"))
	end)

	-- What a controller showed (#67): the thermostat answers only by multicast to port 5353, so the search's socket
	-- has that port as its own, and the answer among other devices' chatter fills Found Thermostats.
	it("searches from port 5353 and lists the thermostat that answers, without asking it anything", function()
		local packets = require("helpers.mdns_packets")
		local env, c4 = boot()
		run(c4, 5)
		assert.same({ 6001, 5353, "UDP", { MIRROR_UDP_PORT = true } }, c4.calls_to("NetPortOptions")[1])
		assert.same({ 6001, 5353, "UDP" }, { unpack(c4.calls_to("NetConnect")[1], 1, 3) })
		assert.truthy(env.Properties["Connection Status"]:find("none found", 1, true))
		for _ = 1, 400 do -- other devices' questions, more than a slice's budget
			fake.as(env, env.ReceivedFromNetwork, 6001, 5353, packets.packet({}, {}, { flags = 0, questions = 1,
				question_bytes = packets.name("_airplay", "_tcp", "local") .. packets.u16(12) .. packets.u16(1) }))
		end
		fake.as(env, env.ReceivedFromNetwork, 6001, 5353, packets.thermostat())
		run(c4, 2)
		local lists = c4.calls_to("UpdatePropertyList")
		assert.equal("Found Thermostats", lists[#lists][1])
		assert.truthy(tostring(lists[#lists][2]):find("Thermostat A", 1, true))
		assert.truthy(env.Properties["Connection Status"]:find("1 found", 1, true))
		assert.equal(0, gets)
		assert.equal(0, #posts)
	end)

	it("comes online at a typed address, takes the thermostat's targets and writes nothing", function()
		local env, c4 = boot()
		type_address(env, c4)
		assert.equal("true", told(c4, "CONNECTION", "CONNECTED"))
		assert.equal("68", told(c4, "TEMPERATURE_CHANGED", "TEMPERATURE"))
		assert.equal("68", told(c4, "HEAT_SETPOINT_CHANGED", "SETPOINT"))
		assert.equal("76", told(c4, "COOL_SETPOINT_CHANGED", "SETPOINT"))
		assert.equal("Heat", told(c4, "HVAC_MODE_CHANGED", "MODE"))
		assert.equal("45", told(c4, "HUMIDITY_CHANGED", "HUMIDITY"))
		assert.truthy(env.Properties["Heat Target"]:find("^2000 "))
		assert.equal(0, #posts)
	end)

	it("sends a Navigator change to the thermostat once and shows it", function()
		local env, c4 = boot()
		type_address(env, c4)
		fake.as(env, env.ReceivedFromProxy, PROXY, "SET_SETPOINT_HEAT", { FAHRENHEIT = "70", CELSIUS = "21" })
		run(c4, 120)
		assert.same({ "heatSetpoint=21.1&coolSetpoint=24.4" }, posts)
		assert.equal("70", told(c4, "HEAT_SETPOINT_CHANGED", "SETPOINT"))
		run(c4, 1800)
		assert.equal(1, #posts) -- nothing more with no sensors: the offset stays at zero
	end)

	-- An app reads the Extras in full only when it starts; one that missed a state would show old values until the
	-- next change (#135).
	it("repeats the Extras values at every poll, and the layout only when it changes", function()
		local env, c4 = boot()
		type_address(env, c4)
		run(c4, 60)
		local function count(name)
			local n, last = 0, nil
			for _, m in ipairs(c4.proxy_messages(PROXY)) do
				if m[1] == name then n, last = n + 1, m[2].XML end
			end
			return n, last
		end
		local setups, states = count("EXTRAS_SETUP_CHANGED"), count("EXTRAS_STATE_CHANGED")
		run(c4, 300) -- nothing changes: ten polls
		assert.equal(setups, (count("EXTRAS_SETUP_CHANGED")))
		local n, last = count("EXTRAS_STATE_CHANGED")
		assert.truthy(n - states >= 9 and n - states <= 11, "states in 300 s: " .. (n - states))
		assert.matches('id="sp_heat" value="68.0 °F"', last)
		fake.as(env, env.ReceivedFromProxy, PROXY, "SET_SETPOINT_HEAT", { FAHRENHEIT = "70", CELSIUS = "21" })
		run(c4, 8)
		assert.matches('id="sp_heat" value="70.0 °F"', select(2, count("EXTRAS_STATE_CHANGED")))
	end)

	it("follows a press at the wall and does not write it back", function()
		local env, c4 = boot()
		type_address(env, c4)
		th.heatSetpoint = 21.7 -- 71 °F at the wall
		run(c4, 120)
		assert.equal("71", told(c4, "HEAT_SETPOINT_CHANGED", "SETPOINT"))
		assert.truthy(env.Properties["Heat Target"]:find("^2170 "))
		assert.equal(0, #posts)
	end)

	it("restarts on its saved state, and on the mirror alone, without a write", function()
		local env, c4 = boot()
		type_address(env, c4)
		local properties, kept = copy(env.Properties), copy(c4.persist)

		local env2, c42 = boot(properties, kept) -- an update in place: Director kept the saved state
		run(c42, 1800)
		assert.equal("true", told(c42, "CONNECTION", "CONNECTED"))
		assert.truthy(env2.Properties["Heat Target"]:find("^2000 "))
		assert.equal(0, #posts)

		local env3, c43 = boot(properties) -- the saved state lost: the properties alone
		run(c43, 1800)
		assert.equal(ADDRESS, env3.Properties["Address"])
		assert.equal("68", told(c43, "HEAT_SETPOINT_CHANGED", "SETPOINT"))
		assert.equal(0, #posts)
	end)

	it("shifts the thermostat towards a colder room sensor and keeps showing the person's target", function()
		local env, c4 = boot()
		type_address(env, c4)
		fake.as(env, env.OnBindingChanged, 101, "TEMPERATURE_VALUE", true, 9060, 1)
		env.Properties["Slot 1 Weight"] = "1" -- a slot counts once the dealer gives it a weight
		fake.as(env, env.OnPropertyChanged, "Slot 1 Weight")
		for _ = 1, 12 do -- an hour of a room at 66 °F while the thermostat reads 68 °F
			fake.as(env, env.ReceivedFromProxy, 101, "VALUE_CHANGED", { CELSIUS = "18.9", FAHRENHEIT = "66" })
			run(c4, 300)
		end
		assert.equal("66", told(c4, "TEMPERATURE_CHANGED", "TEMPERATURE")) -- Navigator shows the rooms
		assert.equal("68", told(c4, "HEAT_SETPOINT_CHANGED", "SETPOINT")) -- and the target, not the shifted setpoint
		assert.truthy(env.Properties["Heat Target"]:find("^2000 "))
		assert.truthy(#posts >= 1)
		assert.truthy(th.heatSetpoint > 20.0) -- the wall was moved up
		assert.truthy(th.heatSetpoint <= 22.0) -- and never past the clamp of 3.6 °F
		-- both setpoints carry the same shift (design section 4.4); the cool target shown stays 76 °F
		assert.truthy(math.abs((th.coolSetpoint - 24.4) - (th.heatSetpoint - 20.0)) < 0.051)
		assert.equal("76", told(c4, "COOL_SETPOINT_CHANGED", "SETPOINT"))
	end)

	it("never writes a target of zero after an install that sat without a thermostat", function()
		local env, c4 = boot()
		run(c4, 120)
		local properties, kept = copy(env.Properties), copy(c4.persist)
		local env2, c42 = boot(properties, kept)
		type_address(env2, c42)
		run(c42, 1800)
		assert.equal(0, #posts)
		assert.equal(20.0, th.heatSetpoint)
		assert.equal(24.4, th.coolSetpoint)
		assert.truthy(env2.Properties["Heat Target"]:find("^2000 "))
	end)
end)
