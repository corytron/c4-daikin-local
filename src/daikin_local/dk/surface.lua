-- Smarter Daikin One Thermostat: the frozen Control4 surface (docs/design.md sections 6.1 and 6.3; K47, K48).
-- Copyright 2026 Cory Fair. Licensed under the Apache License, Version 2.0.
--
-- What is fixed at the first house install and can never be removed or renumbered by an update: the proxy binding,
-- the eight temperature inputs, the variables (created in OnDriverInit in this order, so their ids are fixed), the
-- events (fixed ids) and the commands programming refers to. tests/spec/surface_spec.lua checks driver.xml against
-- these tables (K48). Pure data: nothing here touches Director.
--
-- Variable ids: C4:AddVariable by name hands out 1001, 1002, ... in the order of the calls (API
-- 36_variable/_1-AddVariable.md), so the order of VARIABLES is the id. Append only.

local surface = {}

surface.PROXY_BINDING = 5001        -- thermostatV2, class THERMOSTAT (design 6.1, K1)
surface.ROOM_BINDING = 7000         -- Room Selection on the proxy: rooms pick this thermostat (#112)
surface.MDNS_BINDING = 6001         -- the dynamic network binding to the mDNS group (dk/mdns.lua; not in driver.xml)
surface.SLOT_COUNT = 8
surface.FIRST_SLOT_BINDING = 101    -- Slot N Temperature is 100 + N (K38; control bindings are 1 to 999, XML
                                    -- 50_connections_xml/_15-id.md)

-- name, AddVariable type, id, initial value
surface.VARIABLES = {
	{ name = "AVERAGE_TEMPERATURE", type = "FLOAT", id = 1001, value = "0" },
	{ name = "THERMOSTAT_TEMPERATURE", type = "FLOAT", id = 1002, value = "0" },
	{ name = "CURRENT_OFFSET", type = "FLOAT", id = 1003, value = "0" },
	{ name = "DEVICE_HEAT_SETPOINT", type = "FLOAT", id = 1004, value = "0" },
	{ name = "DEVICE_COOL_SETPOINT", type = "FLOAT", id = 1005, value = "0" },
	{ name = "FRESH_SENSOR_COUNT", type = "INT", id = 1006, value = "0" },
	{ name = "MANUAL_OVERRIDE", type = "BOOL", id = 1007, value = "0" },
	{ name = "PINNED_MAC", type = "STRING", id = 1008, value = "" },   -- DF7: siblings read it
}
surface.PINNED_MAC_ID = 1008

-- id, name (design 6.3 "Events"). Ids are fixed forever; append only.
surface.EVENTS = {
	{ id = 1, name = "Manual Override Started" },           -- "changed outside Control4" (T18)
	{ id = 2, name = "Manual Override Cleared" },
	{ id = 3, name = "Sensor Stale" },
	{ id = 4, name = "Sensor Recovered" },
	{ id = 5, name = "No Fresh Sensors" },
	{ id = 6, name = "Offset At Clamp" },
	{ id = 7, name = "Thermostat Offline" },
	{ id = 8, name = "Thermostat Online" },
	{ id = 9, name = "Changed While Offline" },
	{ id = 10, name = "Identity In Doubt" },
	{ id = 11, name = "Another Writer" },
	{ id = 12, name = "Not Accepting Writes" },
	{ id = 13, name = "Started From Old State" },
	{ id = 14, name = "Same Thermostat As Another Device" },
	{ id = 15, name = "Sensor Source Missing" },
	{ id = 16, name = "Firmware Or API Version Changed" },
	{ id = 17, name = "Settings Changed At Thermostat" },
}

-- The core's commands (dk.app NAMES.commands): every one reaches it as app:command(name, params); a slot command
-- carries params.Slot (1 to 8). What Composer offers of them is PROGRAMMING and ACTIONS below (design 6.3).
surface.COMMANDS = {
	"Averaging On",
	"Averaging Off",
	"Clear Manual Override",
	"Include Sensor",                   -- Slot
	"Exclude Sensor",                   -- Slot
	"Clear Slot",                       -- Slot
	"Poll Now",
	"Return To My Targets",             -- E12
	"Take Targets From Thermostat",     -- E6
	"Take Over",                        -- DF7, K16
	"Resume Offset Writes",             -- E8, E4
	"Accept API Version",               -- DF11
}
-- Composer actions only (no programming refers to them): the proxy side's (dk/proxy.lua).
surface.PROXY_ACTIONS = {
	"Create Home, Away and Sleep Presets", -- design 6.2, K10, D32
}

-- The names programming has for core commands, in a dealer's words (D35, #118). A room command carries Room, the
-- device picker's value, and reaches the core with the Slot that sensor has.
surface.PROGRAM_NAMES = {
	["Use Room Average"] = "Averaging On", ["Use Thermostat Reading"] = "Averaging Off",
}
surface.ROOM_COMMANDS = { ["Leave Out Room"] = "Exclude Sensor", ["Count Room"] = "Include Sensor" }

-- driver.xml's Device Specific Commands (XML 35_commands_xml/) and Composer actions (XML 30_actions/), in order;
-- the DEV_ONLY ones stand between DEV-ONLY markers, which a release build strips.
surface.PROGRAMMING = {
	"Use Room Average", "Use Thermostat Reading", "Leave Out Room", "Count Room", "Clear Manual Override",
	"Return To My Targets", "Take Targets From Thermostat", "Take Over", "Resume Offset Writes",
	"Accept API Version", "Poll Now", "Clear Slot",
}
surface.ACTIONS = {
	"Create Home, Away and Sleep Presets", "Return To My Targets", "Take Targets From Thermostat", "Take Over",
	"Resume Offset Writes", "Accept API Version", "Poll Now", "Clear Slot",
}
surface.DEV_ONLY = { ["Poll Now"] = true, ["Clear Slot"] = true }
-- Composer deleting the device (OnDriverRemovedFromProject; E12, K12) calls the core's remove(): one best-effort
-- write of the targets, then its own stop.

-- The fields of one sensor slot: "Slot N <field>" (K47). Device, Variable, Scale and Occupancy Variable are this
-- side's (the source); Weight ("Not Used" or 0 to 10) is the core's. The slot's read-only line is "Room Sensor N"
-- (D35, #100), shown in a release while the slot is in use (dk/setup.lua).
surface.SLOT_FIELDS = { "Device", "Variable", "Scale", "Occupancy Variable", "Weight" }

-- The status property the driver itself writes (the core writes "Status" and every other read-only one).
surface.DRIVER_STATUS = "Driver Status"
surface.FOUND_PROPERTY = "Found Thermostats" -- DF1, a DYNAMIC_LIST

return surface
