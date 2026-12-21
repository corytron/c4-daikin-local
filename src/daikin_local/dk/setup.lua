-- Smarter Daikin One Thermostat: what the Composer Properties page shows (docs/design.md D35, #100).
-- Copyright 2026 Cory Fair. Licensed under the Apache License, Version 2.0.
--
-- A release build shows only what a dealer has to decide: Status, Driver Version, the thermostat, the room sensors,
-- whether the thermostat counts, how occupied rooms count, the default hold, Advanced Settings and Debug Mode, plus
-- one read-only line per room sensor in use. Every other property keeps working with its value and shows when
-- Advanced Settings is Shown. A development build shows everything, always. Pure data and pure functions: the
-- driver applies the answer with C4:SetPropertyAttribs (API 24_properties/_4; 0 shows, 1 hides; never in
-- OnDriverInit).

local setup = {}

setup.ADVANCED_PROPERTY = "Advanced Settings"
setup.COUNT_PROPERTY = "Count the Thermostat"
setup.WEIGHT_PROPERTY = "Thermostat Weight"
setup.ROOMS_PROPERTY = "Room Sensors"
setup.SLOT_COUNT = 8

-- Shown in a release whatever Advanced Settings says (the room lines aside, below).
setup.SHOWN = {
	"Driver Version", "Debug Mode", "Status", "Thermostat", "Found Thermostats", "Address", "Rooms",
	"Room Sensors", "Count the Thermostat", "Occupied Rooms", "Comfort", "Default Hold", "Advanced",
	"Advanced Settings",
}

-- Shown in a release only with Advanced Settings Shown: the tuning (design 4.2, 5.1), the diagnostics, and the
-- read-only targets mirror. Every property of driver.xml is in SHOWN, ADVANCED or a slot's own (tests/spec checks).
setup.ADVANCED = {
	"Status And Readings", "Driver Status", "Model", "Firmware", "API Version", "MAC", "Online", "Thermostat Reading",
	"Average", "Offset", "Device Setpoints", "Last Write", "Fresh Sensors", "Connection", "Port",
	"Poll Interval (s)", "Connection Status", "Control", "Averaging", "Show Thermostat Reading", "Setpoint Steps",
	"Grid", "Celsius Step (cC)", "Offset Clamp (cC)", "Smoothing Window (s)", "Deadband (cC)",
	"Offset Write Interval (s)", "Offset Step (cC)", "Offset Step Up (cC)", "Write Grace (s)",
	"Setpoint Tolerance (cC)", "Manual Changes Per Hour", "Offset In Emergency Heat", "Sensor Stale Timeout (s)",
	"Sensor Range Low (cC)", "Sensor Range High (cC)", "Sensor Deviation Limit (cC)", "Outlier Limit (cC)",
	"Exclude Outliers", "Stuck Time (s)", "Stuck Movement (cC)", "Exclude Stuck Sensors", "Minimum Fresh Sensors",
	"Thermostat Weight", "Targets", "Heat Target", "Cool Target", "Override Held",
}

-- A slot's own properties: set through Room Sensors in a release, so shown only with Advanced Settings Shown.
setup.SLOT_FIELDS = { "Weight", "Device", "Variable", "Scale", "Occupancy Variable" }

function setup.slot_names(n)
	local list = { "Sensor Slot " .. n }
	for _, f in ipairs(setup.SLOT_FIELDS) do list[#list + 1] = string.format("Slot %d %s", n, f) end
	return list
end

-- The read-only line of the room sensor in slot n (design D35): shown while the slot is in use.
function setup.room_line(n)
	return "Room Sensor " .. n
end

-- The whole page: a list of { name, hidden } in a stable order. kind is "dev" or "release" (nil in the specs counts
-- as release); advanced is the Advanced Settings value; used(n) says whether slot n has a source.
function setup.visibility(kind, advanced, used)
	local dev = kind == "dev"
	local show_more = dev or advanced == "Shown"
	local out = {}
	local function put(name, shown) out[#out + 1] = { name, not shown } end
	for _, name in ipairs(setup.SHOWN) do put(name, true) end
	for _, name in ipairs(setup.ADVANCED) do put(name, show_more) end
	for n = 1, setup.SLOT_COUNT do
		local in_use = type(used) == "function" and used(n) == true
		put(setup.room_line(n), dev or in_use)
		for _, name in ipairs(setup.slot_names(n)) do put(name, show_more) end
	end
	return out
end

-- Count the Thermostat and Thermostat Weight are one setting seen two ways: No is weight 0; Yes is the weight when
-- it is above 0, else 1. Each answers the value the other property should now read, or nil when it reads it already.
function setup.weight_for_count(count, weight)
	local w = tonumber(weight) or 0
	if count == "Yes" then
		if w > 0 then return nil end
		return "1"
	end
	if w == 0 then return nil end
	return "0"
end

function setup.count_for_weight(weight, count)
	local want = (tonumber(weight) or 0) > 0 and "Yes" or "No"
	if want == count then return nil end
	return want
end

-- Occupied Rooms, in a dealer's words, to the rule the core takes (design 5, "Occupancy").
setup.OCCUPIED = {
	["Count the same"] = "None", ["Count more"] = "Triple", ["Only occupied rooms"] = "Only",
}

-- Room Sensors (D35): Control4's device picker, the ecobee remote sensor driver only. Its value is the ids of the
-- devices ticked, comma separated (FUND 15_composerpro_interface_into_the_sdk/_3.1-DEVICESELECTOR.md).
setup.SENSOR_DRIVER = "control4_thermostat_ecobee_sensor.c4z"
setup.TEMPERATURE_VARIABLE = "TEMPERATURE" -- whole degrees F on the sensor measured (#100)
setup.OCCUPANCY_VARIABLE = "OCCUPANCY"

function setup.parse_ids(text)
	local ids, seen = {}, {}
	for part in tostring(text or ""):gmatch("[^,%s]+") do
		local id = tonumber(part)
		if id and id > 0 and id == math.floor(id) and not seen[id] then
			seen[id] = true
			ids[#ids + 1] = id
		end
	end
	return ids
end

-- The slot writes that make the slots follow Room Sensors: a list of { property, value }, in order. ids is the
-- picker's list, prev the list applied last time (only those slots are ever cleared: a slot set by hand under
-- Advanced stays), slots[n] = { device = id or nil, used = Weight is a number, bound = a temperature input is bound },
-- vars(id) answers the temperature and occupancy variable ids of a device (nil when it has no temperature). A sensor
-- keeps its slot while it stays ticked, so a preset's weight for it stays with it (D33). Also answers the ids left
-- without a slot (all eight in use) and those without a temperature variable.
function setup.assign(ids, prev, slots, vars)
	local want, was = {}, {}
	for _, id in ipairs(ids) do want[id] = true end
	for _, id in ipairs(prev or {}) do was[id] = true end
	local out, held, free = {}, {}, {}
	local function put(n, field, value) out[#out + 1] = { string.format("Slot %d %s", n, field), value } end
	for n = 1, setup.SLOT_COUNT do
		local s = slots[n] or {}
		if s.device and want[s.device] and not held[s.device] then
			held[s.device] = n -- its Weight stays as it is: Not Used set under Advanced is kept (#100 review)
		elseif s.device and was[s.device] and not want[s.device] then
			put(n, "Weight", "Not Used")
			put(n, "Device", "")
			put(n, "Variable", "")
			put(n, "Occupancy Variable", "")
			free[#free + 1] = n
		elseif not s.device and not s.used and not s.bound then
			free[#free + 1] = n
		end
	end
	table.sort(free)
	local full, missing = {}, {}
	for _, id in ipairs(ids) do
		if not held[id] then
			local tv, ov = vars(id)
			if not tv then
				missing[#missing + 1] = id
			elseif not free[1] then
				full[#full + 1] = id
			else
				local n = table.remove(free, 1)
				-- The scale and variables before the device, so the watch set by the device reads it right at once.
				put(n, "Scale", "Fahrenheit")
				put(n, "Occupancy Variable", ov and tostring(ov) or "")
				put(n, "Variable", tostring(tv))
				put(n, "Device", tostring(id))
				put(n, "Weight", "1")
			end
		end
	end
	return out, full, missing
end

return setup
