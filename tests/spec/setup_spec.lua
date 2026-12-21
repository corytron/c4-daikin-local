-- dk/setup.lua: what the Composer Properties page shows (design D35, #100).
package.path = "src/daikin_local/?.lua;" .. package.path
local setup = require("dk.setup")

local function xml_properties()
	local f = assert(io.open("src/daikin_local/driver.xml"))
	local xml = f:read("*a")
	f:close()
	local names, order = {}, {}
	local body = xml:match("<properties>(.-)</properties>")
	for prop in body:gmatch("<property>(.-)</property>") do
		local name = prop:match("<name>(.-)</name>")
		names[name] = prop
		order[#order + 1] = name
	end
	return names, order
end

local function hidden_map(rows)
	local m = {}
	for _, r in ipairs(rows) do m[r[1]] = r[2] end
	return m
end

describe("dk.setup", function()
	it("covers every property of driver.xml once, Dev Server aside", function()
		local names = xml_properties()
		local rows = hidden_map(setup.visibility("release", "Hidden", function() return false end))
		local seen = 0
		for _ in pairs(rows) do seen = seen + 1 end
		for name in pairs(names) do
			if name ~= "Dev Server" then assert.is_not_nil(rows[name], name .. " is not on the page plan") end
		end
		for name in pairs(rows) do assert.is_not_nil(names[name], name .. " is not in driver.xml") end
		assert.equal(seen, #setup.visibility("release", "Hidden", nil))
	end)

	it("shows a release only what a dealer decides, and a line per room sensor in use", function()
		local m = hidden_map(setup.visibility("release", "Hidden", function(n) return n == 2 end))
		local shown = {}
		for name, hidden in pairs(m) do if not hidden then shown[#shown + 1] = name end end
		table.sort(shown)
		assert.same({ "Address", "Advanced", "Advanced Settings", "Comfort", "Count the Thermostat", "Debug Mode",
			"Default Hold", "Driver Version", "Found Thermostats", "Occupied Rooms", "Room Sensor 2", "Room Sensors",
			"Rooms", "Status", "Thermostat" }, shown)
	end)

	it("shows everything with Advanced Settings Shown but the lines of unused slots; a dev build shows all", function()
		local m = hidden_map(setup.visibility("release", "Shown", function() return false end))
		assert.is_false(m["Offset Clamp (cC)"])
		assert.is_false(m["Slot 3 Device"])
		assert.is_true(m["Room Sensor 3"])
		for name, hidden in pairs(hidden_map(setup.visibility("dev", "Hidden", nil))) do
			assert.is_false(hidden, name)
		end
	end)

	it("keeps Count the Thermostat and Thermostat Weight in step", function()
		assert.equal("1", setup.weight_for_count("Yes", "0"))
		assert.is_nil(setup.weight_for_count("Yes", "4")) -- a finer weight set under Advanced stays
		assert.equal("0", setup.weight_for_count("No", "4"))
		assert.is_nil(setup.weight_for_count("No", "0"))
		assert.equal("Yes", setup.count_for_weight("3", "No"))
		assert.equal("No", setup.count_for_weight("0", "Yes"))
		assert.is_nil(setup.count_for_weight("0", "No"))
	end)

	it("maps the picked sensors to slots, leaving hand-set and bound slots alone", function()
		assert.same({ 12, 7 }, setup.parse_ids(" 12, 7,12,x,0,-3"))
		local function vars(id) if id == 99 then return nil end return 1001, 1002 end
		-- Slot 1 set by hand (not from the picker), slot 2 bound: the sensor takes slot 3.
		local slots = { { device = 50, used = true }, { bound = true } }
		local w, full, missing = setup.assign({ 7, 99 }, {}, slots, vars)
		assert.same({ { "Slot 3 Scale", "Fahrenheit" }, { "Slot 3 Occupancy Variable", "1002" },
			{ "Slot 3 Variable", "1001" }, { "Slot 3 Device", "7" }, { "Slot 3 Weight", "1" } }, w)
		assert.same({}, full)
		assert.same({ 99 }, missing)
		-- Unticked: only a slot the picker filled is cleared.
		w = setup.assign({}, { 7, 50 }, { { device = 50, used = true }, nil, { device = 7, used = true } }, vars)
		assert.equal("Slot 1 Weight", w[1][1])
		assert.equal("Slot 3 Weight", w[5][1])
		assert.equal(8, #w) -- Weight, Device, Variable, Occupancy Variable of each
		-- Held with Weight Not Used (left out under Advanced): kept as it is.
		assert.same({}, (setup.assign({ 7 }, { 7 }, { { device = 7, used = false } }, vars)))
		-- Nine picked: the ninth has no slot.
		local ids = {}
		for i = 1, 9 do ids[i] = 100 + i end
		local _, f = setup.assign(ids, {}, {}, vars)
		assert.same({ 109 }, f)
	end)

	it("offers Occupied Rooms in the words the core takes", function()
		local names = xml_properties()
		for item in names["Occupied Rooms"]:gmatch("<item>(.-)</item>") do
			assert.is_not_nil(setup.OCCUPIED[item], item)
		end
	end)
end)
