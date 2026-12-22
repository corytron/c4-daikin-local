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

- A driver skeleton, **Smarter Daikin One Thermostat**: it loads in Composer and shows its version and its Documentation tab, and does nothing else yet. The repository is run as the author's other Control4 drivers are: CI, the Release workflow, signed packages and issue forms (#10).
- A first working build, run on one controller as a test device against one real thermostat (finding it, reading it, and a target, the fan and the mode changed in the Control4 app, both ways, are checked; room sensors are not): the driver finds Daikin One Touch thermostats on the network or takes a typed address, shows the temperature, mode, state, humidity and your heat and cool targets in Navigator, sends a target changed in Control4 to the thermostat, follows a change made at the wall, and with room sensors bound shifts the thermostat's setpoints so the average of the rooms reaches your target. Presets, the schedule and hold come next (#40, #57, #58, #65).
- With Debug Mode On the log says what the driver saw: each poll that changed something (the changed values only), each room sensor report, and with every write the average and the thermostat's reading it was decided on. A quiet house still logs nothing per poll (#63).
- Found Thermostats now fills by itself on a controller. The thermostat answers the search only as a broadcast to the mDNS port, which the first build's network connection could not hear; the driver now listens on that port and ignores the other devices' traffic there. Connection Status says how many thermostats were found, and Debug Mode and the status rows are at the top of the Properties page (#67).
- The fan can be set from Control4 (Auto, On, Circulate). The change is written to the thermostat by itself, without touching the setpoints or the mode. The Control4 app shows the choice at once; if the change cannot be written or the thermostat does not take it, the app goes back to the thermostat's fan (#70, #73).
- A mode picked in the Control4 app shows at once, as a fan choice does; if the thermostat does not take it, the app goes back to the thermostat's mode (#75).
- The log names the presets Control4 holds for the thermostat each time it sends them (#83).
- Presets: the Control4 app shows a Presets list for the thermostat. Picking a preset sets its heat and cool targets, and the app names the preset while the targets are its own; a target changed at the wall or in the app clears the name. Editing the active preset applies its new targets; renaming or deleting it is followed. The Composer action **Create Home, Away and Sleep Presets** adds Home 69 / 77 °F, Away 64 / 80 °F and Sleep 66 / 76 °F, leaving a preset of the same name alone. The app's Schedule tab is on (#88).
- Hold and the schedule: events made on the app's Schedule tab now apply their preset. Changing a target by hand (in the app, by programming, at the wall) or picking a preset sets a hold, **Until Next** by default (the new **Default Hold** property can make it Permanent): the next scheduled event ends Until Next and applies, a Permanent hold keeps your targets until you set the hold to Off, and Off goes back to the event in force. An event Control4 sends again after a reconnect or a restart is recognised and changes nothing, so it never undoes your change (#90).
- The Control4 app shows the thermostat Off while its mode is off, Dehumidify while it cools to dry the air, whether the fan is running, and "waiting" while the equipment waits out its start delay. The thermostat is flagged as a heat pump when it offers emergency heat, so programming can use it (#92).
- Room sensors set up by Device and Variable now work: after every restart the driver took all eight sensor inputs as bound, because Control4 answers 0 for an input with nothing bound, so it ignored the Device and Variable and every slot showed "no reading". A slot also reads its sensor as soon as its weight or scale is set (#96).
- Sensor weights per preset: each preset in the Control4 app's preset editor has a weight, 0 to 10, for the thermostat and for each room sensor in use; a weight left unticked keeps the Composer weight. After the upgrade the preset already shown as active counts (#105). The preset last applied decides which sensors count and how much; 0 leaves one out. A new Thermostat Weight property puts the thermostat's own reading in the average like a room sensor; it starts at 0, out, as before (#98).
- A room sensor in a steady room no longer drops out of the average after 30 minutes: the driver reads the sensor again every 15 minutes, and a sensor that still answers counts as fresh even when its temperature has not changed (#101).
- The thermostat's Extras page in the Control4 app shows a read-only Rooms list: the average first, then each room sensor and the thermostat's own reading, with a short reason beside any that the average leaves out (#108).
- A much shorter Composer page: pick the ecobee room sensors by room and name (Room Sensors), say whether the thermostat's own reading counts (Count the Thermostat), how occupied rooms count, and the default hold. Each room sensor in use gets a read-only line with its reading. The tuning settings keep working behind Advanced Settings, and Status says in one line what the house is running on (#100).
- The thermostat can now be a room's thermostat in Composer (a room's Temperature and Temperature Control connections; #112).
- Editing the preset that is selected applies its new heat and cool targets at once, also while a hold is on; before, a hold (which picking a preset in the app always sets) kept the old targets (#110).
- The thermostat's Extras page in the app has a Setpoints section under Rooms: the offset the driver is applying, and the heat and cool setpoints the thermostat itself shows. With room sensors on, those are higher or lower than the targets on the main screen (#114).
- The Extras page has a Units choice, Fahrenheit or Celsius, for what the app shows. The thermostat keeps its own units, and Composer's properties stay in them. Until you pick one, the app follows the thermostat (#116).
- Programming picks a room by its sensor's name instead of a slot number: Leave Out Room and Count Room (before: Exclude Sensor and Include Sensor). Averaging On and Off are now Use Room Average and Use Thermostat Reading. The Actions tab holds only what Status may ask for, and the starter presets (#118).

### Known limits

- Not in use anywhere yet: the first build runs on one controller as a test device beside the thermostat's existing driver. Room sensors, the modes Cool, Off and Emergency, a change at the wall and anything over hours are not checked on a real system (#40).
- Design: 127 edge cases over the life of the thermostat, the Control4 project and the sensors are researched, and a decision is proposed for each: what the driver does by itself, what it offers, and what it never does without a click (#11).
- Design: the thermostat's own schedule switched off is a requirement of the driver; Control4 runs the periods (#2).
- Design: first write tests on a real One Touch (firmware 4.1.6): how it accepts and refuses writes, its setpoint steps and its minimum heat/cool gap are measured and in the contract (#2).
- Design: the comfort engine's exact rules are revision 2: the rules the edge-case research, the first simulation runs and the measurements on a real thermostat called for are written in, and the simulation is rebuilt on them before the design review (#15).
- Design: the driver will find thermostats by mDNS, let the dealer pick one, and follow it when its address changes (#8).
