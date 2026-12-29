# Changelog

Every release of the Smarter Daikin One Thermostat driver for Control4
(`daikin_local.c4z`), newest first, with what changed since the release
before it, written for the people who install and use it. A version X.Y is
the GitHub release tagged `vX.Y` and has its own name, which every build of
it keeps; the release notes say what the name means. A version can be
published as several builds: the build number is the commit count of the
released commit and the Driver Version that Composer shows for the device,
and a newer build of a version replaces the files of its release. Unreleased
collects what the next release changes. Prereleases for testers
(X.Y-beta.N), development builds and builds installed only for tests are not
listed; what a prerelease brought is in the release that follows it. There
is no release yet.

## Unreleased

### Added

- **Local control of a Daikin One thermostat.** Temperature, heat and cool targets, mode, fan and humidity in the Control4 app, over Daikin's Local API on your own network, with no cloud account in the path (#40, #70, #75, #92).
- **A three-hour fan run.** Clean 3 Hours in the fan menu runs the fan for three hours to filter the air, then puts back the fan setting from before. It is not Daikin's One Clean, which the Local API does not offer: the fan runs at the thermostat's own speed (#142).
- **Finding and following the thermostat.** The driver finds Daikin One thermostats on the network, you pick one, and it follows that thermostat when its address changes. An address can also be typed (#8, #67).
- **Room averaging.** Pick ecobee room sensors by room and name, and the driver holds their average between your targets by shifting the setpoints it sends the thermostat, up to 3.6 °F either way. The thermostat's own reading can count too, and occupied rooms can count more. When no sensor has a recent reading, the shift is removed and the thermostat runs on its own reading (#96, #100, #101).
- **Room averaging follows the rooms within minutes.** The shift is worked out from a 5-minute average of the room sensors and changes at most once every 3 minutes, in place of 15 and 10 minutes. The Smoothing Window and Offset Write Interval properties can still be changed (#136).
- **Presets, schedule and hold.** Control4's own presets and schedule run the thermostat. An action creates Home, Away and Sleep to start with. A change by hand, in the app or at the wall, holds until the next scheduled preset, or until you end it if you choose Permanent. Editing the preset in use applies it at once (#88, #90, #110).
- **Rooms per preset.** Each preset can give every room sensor, and the thermostat, a weight from 0 to 10, so that for example only the bedrooms count for Sleep (#98).
- **Extras in the app.** Each room's reading and the average, the offset in use with the setpoints the thermostat itself shows, and a choice of °F or °C for the app alone (#108, #114, #116).
- **A short Composer page.** The settings a dealer decides, and one Status line that says what the house is running on or what needs attention. The tuning settings are behind Advanced Settings (#100).
- **Programming.** Commands to leave a room out of the average or count it again, picked by its sensor's name, to switch the averaging on or off, and to end a change made by hand; 17 events; variables for the average, the offset and the thermostat's own reading (#58, #118).
- **A room's thermostat.** The device can be connected to the rooms it serves (Temperature and Temperature Control) (#112).

### Fixed

- Found Thermostats stayed empty for good when the driver's first try to listen on the network failed, as on the first install of beta 1. The driver now notices and tries again, every 30 seconds until it finds a thermostat (#127).
- Extras in the app could keep old values, such as the thermostat's setpoints after a change, until the app was closed and opened again. The driver sent each change once; it now repeats the current values with every reading of the thermostat, about every 30 seconds, so an app that missed one catches up (#135).
- After the thermostat had been off, the driver went on with the shift from before it was turned off, and heat could start late. It now follows the room readings while off, so the first setpoint is right. A setpoint held below your target also returns to it in one step instead of several, and Offset Step Up is gone from the Advanced Settings: the driver no longer slows down to avoid backup heat (#151).
- A temperature chosen at the thermostat while it was off, or while turning it on there, could end up a few degrees off in the app: choosing 69 °F could set the target to 72 °F. The number chosen is now the target (#152).

### Known limits

- Tested on one house: a Daikin One Touch (firmware 4.1.6) on a Daikin Fit heat pump, one ecobee room sensor, Control4 OS 3.4.3 and Composer Pro 3.4.2. Averaging over several rooms, the modes Cool, Off and Emergency heat, and a change made at the wall while rooms are averaged have had little or no testing on a real system (#40).
- The thermostat's own schedule has to be switched off at the thermostat, and stay off. The Local API cannot switch it off or show whether it is on (#2).
- Room sensors other than ecobee's have to be set up by hand under Advanced Settings (#61).
- Humidity is shown but cannot be set (#80).
