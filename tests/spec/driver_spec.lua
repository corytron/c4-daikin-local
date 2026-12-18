-- The skeleton driver (docs/scaffold-design.md section 5): it loads, shows its version,
-- follows Debug Mode and talks to no network.
package.path = "src/daikin_local/?.lua;" .. package.path

describe("driver skeleton", function()
	local updated, printed, real_print, allow

	local function load_driver(kind)
		updated, printed, allow = {}, {}, {}
		package.loaded["common.build_kind"] = nil
		package.preload["common.build_kind"] = kind and function() return kind end or nil
		package.loaded["common.devloop"] = nil
		package.preload["common.devloop"] = function() return { start = function() end, stop = function() end } end
		_G.Properties = { ["Debug Mode"] = "Off", ["Dev Server"] = "" }
		-- Only what the skeleton may call: anything else (a network call, a proxy call) is an error.
		_G.C4 = setmetatable({
			UpdateProperty = function(_, k, v) updated[k] = v; Properties[k] = v end,
			GetDriverConfigInfo = function() return "12" end,
			AllowExecute = function(_, on) allow[#allow + 1] = on end,
		}, { __index = function(_, k) error("the skeleton called C4:" .. tostring(k), 2) end })
		dofile("src/daikin_local/driver.lua")
	end

	before_each(function()
		real_print = print
		_G.print = function(line) printed[#printed + 1] = line end
	end)

	after_each(function()
		_G.print = real_print
		package.preload["common.build_kind"] = nil
		package.preload["common.devloop"] = nil
		package.loaded["common.build_kind"] = nil
		package.loaded["common.devloop"] = nil
	end)

	it("shows the build number as Driver Version in a release build", function()
		load_driver("release")
		OnDriverInit()
		OnDriverLateInit()
		assert.equal("12", updated["Driver Version"])
	end)

	it("locks the Lua command window in a release build and leaves it alone in a dev build", function()
		load_driver("release")
		OnDriverInit()
		assert.same({ false }, allow)
		load_driver("dev")
		OnDriverInit()
		assert.same({}, allow)
	end)

	it("says in the log that this build does nothing yet", function()
		load_driver("release")
		OnDriverInit()
		OnDriverLateInit()
		assert.equal("[daikin info] build 12 loaded; this build does nothing yet (design stage)", printed[1])
	end)

	it("calls nothing but the version and property APIs through a whole life", function()
		load_driver("release")
		OnDriverInit()
		OnDriverLateInit()
		Properties["Debug Mode"] = "On"
		OnPropertyChanged("Debug Mode")
		OnDriverDestroyed("OSR_DESTROYED")
		assert.equal("[daikin info] driver stopping (OSR_DESTROYED)", printed[#printed])
	end)
end)
