# Status

2026-12-23. **The driver runs one house, as a released beta.**

## What runs on the house

The release that [`deploy/house.yaml`](../deploy/house.yaml) names; the [house environment](https://github.com/corytron/c4-daikin-local/deployments/house) lists every install. 1.0 beta 1 replaced the test device on 2026-12-23 as a new device under the release's file name (design D26). The previous Daikin driver was removed on 2026-12-21 (D20).

## Checked on the real system

A Daikin One Touch (firmware 4.1.6) on a Daikin Fit heat pump, Control4 OS 3.4.3, Composer Pro 3.4.2.

| What | Result |
|---|---|
| Finding the thermostat, following it, coming back after a Wi-Fi restart | works; on 2026-12-23 it reconnected by itself in about two minutes and changed nothing at the thermostat |
| Targets, mode and fan from the app | work, shown at once |
| One ecobee room sensor, averaged overnight | held the room at 68 to 69 °F with one dip to 67 °F; the shift stayed below its limit |
| Presets, weights per preset, editing the preset in use | work |
| Hold, and the schedule | the app's schedule reaches the driver and applies its presets; whole days on a schedule are still to come |
| Extras (Rooms, Setpoints, Units) | work |
| Composer: the short Properties page, the actions, the room picker | as designed (#118) |

## Not checked yet

- Found Thermostats on a newly added device, after the fix of #127.
- The Extras rows always following a change in the app, after the fix of #135.
- Clean 3 Hours in the fan menu, and the speed the fan runs at with it (#142).
- Averaging over more than one room sensor, and occupied rooms counting more.
- The modes Cool, Off and Emergency heat for longer than a moment.
- A change made at the wall while rooms are averaged.
- A programmed line with Leave Out Room or Count Room, run by Composer's own programming.

## Gates

| Gate | State |
|---|---|
| G0 Probe | done as far as the driver needs (#2, design §2.1); the rest is parked |
| G1 Design review | made on the running driver (D28), feature by feature, instead of before the code |
| G2 to G4 | built: local control, averaging, presets and schedule |
| G5 Cut-over | done with 1.0 beta 1, 2026-12-23 |

## Open

- 1.0 itself, once what is not checked yet above has been.
- #40 The driver-first plan: what is left of it.
- #16, #59, #61, #69, #72: points left after the builds of each part. None blocks a release.
- #3 and #15 The simulation study and its traces, parked by the owner on 2026-12-19 (D28).
- #63 Debug Mode stays On at the house until 2027-01-18.
