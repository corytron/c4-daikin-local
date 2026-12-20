-- Ported from corytron/c4-xbox-driver@d9dbb44 tests/spec/driver_devloop_spec.lua.
-- driver.lua's dev-loop hook: a release build never loads common.devloop, a dev build (or a
-- spec, which has no build kind) starts it last in late init when Dev Server is set, and the
-- Dev Server property starts and stops it afterwards.
package.path = "src/daikin_local/?.lua;" .. package.path

describe("driver dev-loop hook", function()
	local calls, updated, real_print

	local function load_driver(kind, dev_server)
		calls, updated = {}, {}
		package.loaded["common.build_kind"] = nil
		package.preload["common.build_kind"] = kind and function() return kind end or nil
		package.loaded["common.devloop"] = nil
		package.preload["common.devloop"] = function()
			return {
				start = function(host) calls[#calls + 1] = "start " .. host end,
				stop = function() calls[#calls + 1] = "stop" end,
			}
		end
		_G.Properties = { ["Debug Mode"] = "Off", ["Dev Server"] = dev_server }
		_G.C4 = {
			UpdateProperty = function(_, k, v) updated[k] = v; Properties[k] = v end,
			GetDriverConfigInfo = function() return "9" end,
		}
		dofile("src/daikin_local/driver.lua")
	end

	before_each(function()
		real_print = print
		_G.print = function() end
	end)

	after_each(function()
		_G.print = real_print
		package.preload["common.build_kind"] = nil
		package.preload["common.devloop"] = nil
		package.loaded["common.build_kind"] = nil
		package.loaded["common.devloop"] = nil
	end)

	it("never loads the loop in a release build", function()
		load_driver("release", "vm:8088")
		OnDriverLateInit()
		OnPropertyChanged("Dev Server")
		assert.same({}, calls)
		assert.equal("9", updated["Driver Version"])
	end)

	it("starts the loop last in late init of a dev build and shows <build>-dev", function()
		load_driver("dev", " vm:8088 ")
		OnDriverLateInit()
		assert.same("start vm:8088", calls[1])
		assert.equal("9-dev", updated["Driver Version"])
	end)

	it("starts and stops the loop from the Dev Server property once late init is done", function()
		load_driver("dev", "")
		OnPropertyChanged("Dev Server")
		OnDriverLateInit()
		calls = {}
		Properties["Dev Server"] = "vm:8088"
		OnPropertyChanged("Dev Server")
		Properties["Dev Server"] = ""
		OnPropertyChanged("Dev Server")
		assert.same({ "start vm:8088", "stop" }, calls)
	end)

	-- A reload calls OnDriverDestroyed before it loads the new code: a loop stopped there stays stopped when that
	-- code does not load, and the device is lost to the server (seen on a controller, #67).
	it("leaves the loop running when the driver is torn down", function()
		load_driver("dev", "vm:8088")
		OnDriverLateInit()
		calls = {}
		_G.OnDriverDestroyed("DIT_UPDATING")
		assert.same({}, calls)
	end)
end)
