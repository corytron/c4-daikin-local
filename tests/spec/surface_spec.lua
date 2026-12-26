-- The frozen surface (docs/design.md 6.1, 6.3; K47, K48): driver.xml against dk/surface.lua and dk/proxy.lua, so a
-- renumbered connection, event, command or variable fails here before it reaches a project.
package.path = "src/daikin_local/?.lua;tests/helpers/?.lua;" .. package.path

local surface = require("dk.surface")
local proxy = require("dk.proxy")

local function read_xml()
	local f = assert(io.open("src/daikin_local/driver.xml", "r"))
	local text = f:read("*a")
	f:close()
	return text
end

local xml = read_xml()

local function block(tag)
	return assert(xml:match("<" .. tag .. ">(.-)</" .. tag .. ">"), "driver.xml has no <" .. tag .. ">")
end

describe("driver.xml against the surface manifest (K48)", function()
	-- Composer refuses a second property of one name ("An item with the same key has already been added", seen on
	-- a controller with a label and a status row both named Status) and the device's page may not build.
	it("names no property, action, command or event twice", function()
		for _, kind in ipairs({ "property", "action", "command", "event" }) do
			local parent = kind == "property" and "properties" or kind .. "s"
			local seen, twice, count = {}, {}, 0
			for body in block(parent):gmatch("<" .. kind .. ">(.-)</" .. kind .. ">") do
				local name = assert(body:match("<name>(.-)</name>"), "a " .. kind .. " without a name")
				count = count + 1
				if seen[name] then twice[#twice + 1] = name end
				seen[name] = true
			end
			assert.is_true(count > 0, "no " .. kind .. " found")
			assert.same({}, twice, kind .. " names declared twice")
		end
	end)

	it("declares thermostatV2 on 5001 and the eight temperature inputs 101 to 108, nothing else", function()
		assert.truthy(xml:find('<proxy proxybindingid="5001"[^>]*>thermostatV2</proxy>'))
		local ids, classes, consumers = {}, {}, {}
		for body in block("connections"):gmatch("<connection>(.-)</connection>") do
			local id = tonumber(body:match("<id>(%d+)</id>"))
			ids[#ids + 1] = id
			classes[id] = body:match("<classname>(.-)</classname>")
			consumers[id] = body:match("<consumer>(.-)</consumer>")
		end
		local want = { surface.PROXY_BINDING }
		for n = 1, surface.SLOT_COUNT do want[#want + 1] = surface.FIRST_SLOT_BINDING + n - 1 end
		assert.same(want, ids)
		assert.equal("THERMOSTAT", classes[5001])
		for n = 101, 108 do
			assert.equal("TEMPERATURE_VALUE", classes[n])
			assert.equal("True", consumers[n])
		end
	end)

	it("declares the events with the manifest's fixed ids and names", function()
		local got = {}
		for body in block("events"):gmatch("<event>(.-)</event>") do
			got[#got + 1] = { id = tonumber(body:match("<id>(%d+)</id>")), name = body:match("<name>(.-)</name>") }
		end
		assert.same(surface.EVENTS, got)
	end)

	it("declares every command and action the manifest names, in its order", function()
		local commands, actions = {}, {}
		for body in block("commands"):gmatch("<command>(.-)</command>") do
			commands[#commands + 1] = body:match("<name>(.-)</name>")
		end
		for body in block("actions"):gmatch("<action>(.-)</action>") do
			actions[#actions + 1] = body:match("<name>(.-)</name>")
			assert.equal(body:match("<name>(.-)</name>"), body:match("<command>(.-)</command>"))
		end
		assert.same(surface.PROGRAMMING, commands)
		assert.same(surface.ACTIONS, actions)
	end)

	-- D35, #118: what a release strips is exactly DEV_ONLY; every name offered leads to a command the core has.
	it("keeps the development commands between DEV-ONLY markers and maps every name to a core command", function()
		local release = xml:gsub("<!%-%- DEV%-ONLY BEGIN.-<!%-%- DEV%-ONLY END %-%->", "")
		for _, kind in ipairs({ { "commands", surface.PROGRAMMING }, { "actions", surface.ACTIONS } }) do
			local body = release:match("<" .. kind[1] .. ">(.-)</" .. kind[1] .. ">")
			for _, name in ipairs(kind[2]) do
				local there = body:find("<name>" .. name .. "</name>", 1, true) ~= nil
				assert.equal(not surface.DEV_ONLY[name], there, kind[1] .. ": " .. name)
			end
		end
		local core = {}
		for _, name in ipairs(surface.COMMANDS) do core[name] = true end
		for _, name in ipairs(surface.PROXY_ACTIONS) do core[name] = true end
		for _, name in ipairs(surface.PROGRAMMING) do
			assert.is_true(core[surface.PROGRAM_NAMES[name] or surface.ROOM_COMMANDS[name] or name], name)
		end
		for name in pairs(surface.ROOM_COMMANDS) do -- the same device picker as Room Sensors
			local body = block("commands"):match("<name>" .. name .. "</name>(.-)</command>")
			assert.truthy(body:find("<type>DEVICE_SELECTOR</type>", 1, true))
			assert.truthy(body:find("<item>control4_thermostat_ecobee_sensor.c4z</item>", 1, true))
		end
	end)

	it("lists the variables in the same order with the same ids and types", function()
		local line = assert(xml:match("VARIABLES: ([^\n]+\n[^\n]+\n[^\n]+)"), "driver.xml lists no VARIABLES")
		local got = {}
		for id, name, kind in line:gmatch("(%d+) ([A-Z_]+) ([A-Z]+)") do
			got[#got + 1] = { id = tonumber(id), name = name, type = kind }
		end
		local want = {}
		for _, v in ipairs(surface.VARIABLES) do want[#want + 1] = { id = v.id, name = v.name, type = v.type } end
		assert.same(want, got)
	end)

	it("declares every slot property the pattern reads (K47) and the driver's status", function()
		local names = {}
		for body in block("properties"):gmatch("<property>(.-)</property>") do
			names[body:match("<name>(.-)</name>")] = true
		end
		for n = 1, surface.SLOT_COUNT do
			for _, field in ipairs(surface.SLOT_FIELDS) do
				assert.is_true(names[string.format("Slot %d %s", n, field)] or false, string.format("Slot %d %s", n, field))
			end
		end
		assert.is_true(names[surface.DRIVER_STATUS])
	end)

	it("declares the room connection on the proxy binding (#112)", function()
		local found
		for c in block("connections"):gmatch("<connection[^>]*>.-</connection>") do
			if c:match("<id>(%d+)</id>") == tostring(surface.ROOM_BINDING) then found = c end
		end
		assert.is_not_nil(found)
		assert.matches('proxybindingid="5001"', found)
		assert.equal("7", found:match("<type>(.-)</type>"))
		assert.equal("False", found:match("<consumer>(.-)</consumer>"))
		assert.matches("<classname>TEMPERATURE</classname>", found)
		assert.matches("<classname>TEMPERATURE_CONTROL</classname>", found)
	end)

	it("declares the static lists the translation sends from", function()
		local caps = block("capabilities")
		assert.equal(proxy.HVAC_STATES, caps:match("<hvac_states>(.-)</hvac_states>"))
		-- Frozen since the first install (K8: a capability change needs a controller reboot); the driver's own fourth
		-- choice reaches the proxy at run time, through ALLOWED_FAN_MODES_CHANGED (#142).
		assert.equal("Auto,On,Circulate", caps:match("<fan_modes>(.-)</fan_modes>"))
		assert.equal("Auto,On,Circulate,Clean 3 Hours", proxy.FAN_MODES)
		local modes = {}
		for m = 0, 4 do modes[#modes + 1] = proxy.MODE_NAMES[m] end
		assert.equal(table.concat(modes, ","), caps:match("<hvac_modes>(.-)</hvac_modes>"))
		assert.equal("False", caps:match("<can_change_scale>(.-)</can_change_scale>"))
		assert.equal("False", caps:match("<scheduling>(.-)</scheduling>"))
		assert.equal("False", caps:match("<has_single_setpoint>(.-)</has_single_setpoint>"))
		assert.equal("True", caps:match("<has_connection_status>(.-)</has_connection_status>"))
	end)
end)
