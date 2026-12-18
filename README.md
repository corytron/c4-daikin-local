# Daikin One local thermostat driver for Control4

**Documents:** [Current state](docs/status.md) · [Design contract](docs/design.md) ·
[Design notes](docs/README.md) · [Changelog](CHANGELOG.md) ·
[Contributing](CONTRIBUTING.md) · [Security policy](SECURITY.md) ·
[Code of conduct](CODE_OF_CONDUCT.md) · [License](LICENSE) and [notice](NOTICE)

> **Nothing to install yet.** The project is at its design stage: the
> contract is written, the real thermostat has not been measured, and no
> driver code exists. [`docs/status.md`](docs/status.md) says where it stands.

A Control4 DriverWorks driver, in the making, for the **Daikin One Touch**
thermostat over Daikin's Local API: plain HTTP on the local network, no cloud
account in the control path. To Control4 it will be one ordinary thermostat.
Behind that it adds three things the thermostat cannot do by itself:

- **Averaging** of several room temperature sensors (any Control4 temperature
  source), so the house is held to the rooms people are in, not to the hallway
  the thermostat hangs in.
- **Occupancy weighting** of those sensors.
- **Home / Away / Sleep periods** run from Control4's presets and schedule.

The Local API reports the thermostat's temperature but cannot accept one, so
the driver steers by shifting the setpoint it sends, inside a clamp, and
falls back to the thermostat's own reading when its sensors go quiet.

The control logic is developed against a Monte Carlo simulation of the
thermostat, the house, the sensors and the people in it before it runs on a
real system ([`docs/comfortsim-model.md`](docs/comfortsim-model.md)).

An independent personal project for one home, offered as is under the Apache
License 2.0. Not affiliated with, endorsed by or supported by Daikin, ecobee
or Snap One (Control4); see [NOTICE](NOTICE).
