-- Ported from corytron/c4-xbox-driver@d9dbb44 .luacheckrc, with this project's
-- driver file and module paths.
--
-- Controller drivers run Lua 5.1 semantics (LuaJIT holds drivers to the Lua 5.1
-- language standard [verified: Fundamentals 7_driverworks_and_luajit/_1-OS3LUAJIT.md]).
-- tools/check.sh lints src, tests and tools with this file; tools has no section
-- of its own, so any Lua there gets the defaults below.
std = "lua51"
max_line_length = 120

-- Globals the DriverWorks runtime provides to every driver.
read_globals = {
	"C4",
	"Properties",
	"Variables",
	"C4SystemEvents",
}

-- Entry points keep DriverWorks' documented signatures (nPort, tParams), used or not.
files["src/daikin_local/driver.lua"] = {
	ignore = { "212" },
	-- DriverWorks entry points are globals the controller calls by name; the
	-- driver defines the ones it needs.
	globals = {
		"OnDriverInit", "OnDriverLateInit", "OnDriverDestroyed", "OnDriverRemovedFromProject",
		"ExecuteCommand", "OnPropertyChanged", "ReceivedFromProxy", "OnBindingChanged", "OnBindingValidate",
		"OnSystemEvent", "TestCondition", "ReceivedFromNetwork", "OnNetworkBindingChanged", "OnWatchedVariableChanged",
		"OnConnectionStatusChanged", "OnServerDataIn", "OnServerStatusChanged",
	},
}

-- The specs dofile() driver.lua, which defines the DriverWorks entry points as globals.
files["tests/spec/driver_spec.lua"] = {
	globals = { "OnDriverInit", "OnDriverLateInit", "OnDriverDestroyed", "OnPropertyChanged" },
}
files["tests/spec/driver_devloop_spec.lua"] = {
	globals = { "OnDriverLateInit", "OnPropertyChanged" },
}

files["tests"] = {
	-- Spec stubs mirror real signatures and scenario tables, with unused arguments and long literals.
	ignore = { "212", "631" },
	std = "+busted",
	globals = { "C4", "Properties" },
	-- The fake C4 methods mirror the real colon-call signatures.
	self = false,
}
