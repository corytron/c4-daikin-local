# Status

2026-12-23. **The driver works on one house, as a development build; the first release is being prepared (#120).**

## What runs on the house

A development build of this driver, under a test file name (design D26), controls the thermostat. The previous Daikin driver was removed on 2026-12-21, which ended the plan to keep it until cut-over (D20). The first release replaces the test device: it is a new device under the release's file name, so its rooms, sensors, presets and schedule are set up again once.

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
| G5 Cut-over | with the first release |

## Open

- #120 The first release's text; then 1.0's codename and the release itself.
- #40 The driver-first plan: what is left of it.
- #16, #59, #61, #69, #72: points left after the builds of each part. None blocks a release.
- #3 and #15 The simulation study and its traces, parked by the owner on 2026-12-19 (D28).
- #63 Debug Mode stays On at the house until 2027-01-18.
