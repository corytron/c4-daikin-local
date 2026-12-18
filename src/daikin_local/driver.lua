-- Daikin One Local Thermostat (community): the driver's entry points.
-- Copyright 2026 Cory Fair. Licensed under the Apache License, Version 2.0.
--
-- A skeleton (docs/scaffold-design.md section 5): it loads, shows its version and
-- carries the dev-loop hook. It sends nothing to any thermostat. The comfort engine,
-- the sensor manager, the Daikin client and the thermostat proxy (docs/design.md
-- section 3) arrive after the design review, gate G1.

local debug_on = false

local function log(level, fmt, ...)
	if level == "debug" and not debug_on then return end
	local ok, text = pcall(string.format, fmt, ...)
	print(string.format("[daikin %s] %s", level, ok and text or fmt))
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
local late_init_done = false
local function dev_server()
	return ((Properties["Dev Server"] or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

function OnDriverInit()
	debug_on = Properties["Debug Mode"] == "On"
	-- A release build locks the Lua command window (as the Hue and Apple TV drivers do; AllowExecute:
	-- API 22_miscellaneous/_2-AllowExecute.md, callable in OnDriverInit). A dev build keeps the
	-- window: tools/build.sh --dev appends the call that opens it.
	if build_kind == "release" and type(C4.AllowExecute) == "function" then
		local ok, err = pcall(C4.AllowExecute, C4, false)
		if not ok then log("warn", "C4:AllowExecute(false) failed: %s", tostring(err)) end
	end
end

function OnDriverLateInit()
	local version = C4:GetDriverConfigInfo("version")
	C4:UpdateProperty("Driver Version", build_kind == "dev" and (version .. "-dev") or version)
	log("info", "build %s loaded; this build does nothing yet (design stage)", tostring(version))
	late_init_done = true
	-- The dev loop starts last: everything above must work without it.
	if devloop and dev_server() ~= "" then devloop.start(dev_server()) end
end

function OnDriverDestroyed(strDIT)
	log("info", "driver stopping (%s)", tostring(strDIT or "removed"))
	if devloop then pcall(devloop.stop) end
end

function OnPropertyChanged(name)
	if name == "Debug Mode" then debug_on = Properties[name] == "On" end
	-- Dev Server: host:port of tools/devserver.py; empty stops the loop. A value set before late init
	-- waits for it (the loop starts last there).
	if name == "Dev Server" and devloop then
		if dev_server() == "" then devloop.stop() elseif late_init_done then devloop.start(dev_server()) end
	end
end
