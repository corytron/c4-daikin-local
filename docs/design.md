# v1 contract

Status: **draft contract**, 2026-12-18, issue #1. It restates the owner's handoff of 2026-12-18 as numbered decisions and adds the exact comfort-engine semantics the simulation and the Lua are built against. Nothing has been measured on the real thermostat yet: every line marked **probe** is a hypothesis until step 0 (§2) answers it, and the design review (gate G1) fixes those lines before any driver code.

One Control4 driver for the Daikin One Touch thermostat over Daikin's Local API. It adds three things the thermostat cannot do itself: averaging of several room temperature sensors, occupancy weighting, and Home / Away / Sleep periods run from Control4. The Local API reports the thermostat's temperature but cannot accept one, so the driver steers by shifting the setpoint it sends.

## Placeholders (the only addresses and ids allowed in tracked files)

| Real thing | Placeholder |
|---|---|
| Thermostat | `10.0.2.180`, MAC `00:00:5E:00:53:D1` |
| A second thermostat or a moved address, in tests | `10.0.2.181`, MAC `00:00:5E:00:53:D2` |
| Controller, VM, Windows VM | `10.0.2.10`, `192.0.2.7`, `192.0.2.8` |
| Control4 ids | this driver 9050, its proxy 9051, sensors 9060 to 9067, room 9100 |
| Rooms | "Room A" to "Room H" |

Real values, the handoff and raw probe captures live in `local/` (gitignored). A probe summary is tracked only after its addresses and names are replaced.

## Decision index

| # | Decision | Status |
|---|---|---|
| D1 | One driver on the Local API; no proxy stacked on another driver | decided (owner) |
| D2 | Setpoint-offset control | decided (owner) |
| D3 | Probe, then design review, then code (gates G0 to G5) | decided (owner) |
| D4 | Control4 presets and schedule own Home / Away / Sleep. The thermostat's own schedule switched off is a **requirement** for using the driver, stated in the manual's setup; D27 says what the driver does about it | decided (owner; the requirement 2026-12-18) |
| D5 | Four parts; the comfort engine is pure Lua with no Control4 calls | decided (owner) |
| D6 | Celsius inside, as integers in hundredths of a degree | proposed |
| D7 | A sensor is any Control4 temperature source; ecobee SmartSensors are only the first | decided (owner) |
| D8 | To Control4 the driver is one ordinary thermostat that shows the average and the person's targets | decided (owner) |
| D9 | Safeguards: clamp, smoothing, deadband, write pacing, stale sensors, fail-safe | decided (owner); values proposed, set by the study (§8) and the probe |
| D10 | A change at the wall is a person's change: applied to the target, held, never overwritten silently | decided (owner) |
| D11 | Polling: 30 s, once more 3 s after a write | proposed; probe P8 |
| D12 | Default port, units, setpoint resolution, write confirmation | port 80 and Celsius measured (§2.1); the rest open: probe P3 to P5 |
| D13 | Simulation is GPU-first and comes before the Lua | decided (owner, 2026-12-18) |
| D14 | Persisted state, and what a restart does | proposed |
| D15 | The Daikin client is swappable | decided (owner) |
| D16 | Occupancy: a weight, never a trigger; two behaviours chosen per preset | decided (owner) |
| D17 | Sensor input: binding and variable watch, chosen per slot | decided (owner); open: Q3 |
| D18 | Minimum OS and Composer targets: as the Hue driver (OS 3.x and 4.x) | assumed (owner to confirm, Q8) |
| D19 | Repository `c4-daikin-local`, public, run the way the Hue driver's is ([`scaffold-design.md`](scaffold-design.md)) | decided (owner, 2026-12-18) |
| D20 | The stock cloud driver stays installed as the fallback until cut-over | decided (owner); ended early by the owner on 2026-12-21: the old driver was removed while a development build ran |
| D21 | Nothing but the documented keys is written to the thermostat without the owner approving that key | decided (owner) |
| D22 | The driver is named **Smarter Daikin One Thermostat** in Composer; the manufacturer stays Daikin, the model "Daikin One (Local API)", the file `daikin_local.c4z` (#47) | decided (owner, 2026-12-19) |
| D23 | The driver finds thermostats by mDNS, the dealer picks one, and the driver follows it by MAC when its address changes | decided (owner, 2026-12-18) |
| D24 | Edge cases before code: the lifecycle research of §1.1 is written, and each case decided, before the code it bears on | decided (owner, 2026-12-18) |
| D25 | The edge-case rows are decided as §11 lists them (automatic, offered, or forbidden without a click), each written into the section it bears on; the engine rules among them are revision 2 (§4.7) | proposed (research of 2026-12-18); the owner approves at G1 |
| D27 | **The thermostat's schedule has to be, and stay, switched off; the driver cannot do it and only watches for it.** The Local API refuses the cloud API's `scheduleEnabled` key (§2.1), so switching it off is a setup step in the manual, and the driver detects a schedule that seems to be on and reports it (§7) | decided (owner, 2026-12-18, after the key was measured as refused) |
| D26 | The first install in the house project declares the final proxy, static capabilities and sensor bindings (§6.1). The skeleton and every check build keep out of the house project under the release file name | in force now (K7: a device added without its proxy can never gain one); the owner confirms at G1 |
| D28 | **Driver first.** The full driver is built now on the rules as this contract proposes them (D25), in the order of #40. Further simulation runs, the design study (§8, #3), the traces still open in #15 and the probe items the driver does not need wait until a working driver runs in the house beside the stock driver (D20). The sensors are ecobee sensors added in Composer through the ecobee driver; the sensor manager's starting values are tuned for how those report once #4 has measured it. The gates keep their content; G1's review happens on the running driver | decided (owner, 2026-12-19) |
| D29 | **The simulation is the GPU model alone.** The scalar reference model that the GPU model was checked against, event for event, through eleven runs (comfortsim-model §8) is retired: no more parity runs, and the Lua engine and sensor manager are checked against traces the GPU model records. The readable per-trial timeline came from the reference and goes with it. The ecobee sensors are not in the house project yet; the owner adds them before the test phase, and the sensor code is built without waiting for #4 | decided (owner, 2026-12-19) |
| D30 | **Finer steps.** On a Fahrenheit display the driver moves the thermostat's setpoints in the tenths of a degree C the thermostat holds (about 0.2 °F), not only in whole °F: the `fine` grid of §4.1, the start value of the `steps` property (§4.2; `whole` keeps the whole-°F grid). The wall and Control4 still show and count whole degrees, so a setpoint the driver moved can sit between two of them and the wall shows it rounded (P21). The GPU model has no such grid yet: the engine's fine grid is built from §4.1 with hand-written specs, and the model gains it when simulation work resumes (D28) (#45) | decided (owner, 2026-12-19) |
| D31 | **Default hold: Until Next.** A change at the wall, a Navigator setpoint or a preset run by hand holds until the next scheduled event, which then applies; the hold property can still be set to Permanent or Off (§6.2, K21; Q11) (#85) | decided (owner, 2026-12-20) |
| D32 | **Starting preset targets.** The one-time action creates Home 69 / 77 °F, Away 64 / 80 °F and Sleep 66 / 76 °F (heat / cool). They are only a start: their small setbacks were chosen to avoid backup heat, which is no longer a reason (D38). The owner edits them afterwards in the Control4 app (§6.2, K10) (#80) | decided (owner, 2026-12-20) |
| D33 | **Sensor weights per preset; the thermostat a weighted source.** Each preset carries a weight 0 to 10 for each source in use, the thermostat's own reading included, as list fields in the Control4 app's preset editor; a missing field, or no preset applied, means the Composer weights. Replaces the sensor sets of §6.2 (§5, §6.2) (#98) | decided (owner, 2026-12-21) |
| D34 | **Room readings in Navigator.** The thermostat's own page in Navigator gets a read-only Rooms section in its Extras: the average first, then each room sensor in use, then the thermostat's own reading; a source not counted says why in a word. The main screen keeps one number, the average. No controls there: weights live in the presets (§6.1) (#108). Under it, a read-only Setpoints section: the offset the driver applies ("none" at zero) and the heat and cool setpoints the thermostat itself shows, so the difference from the main screen's targets is explained (owner, 2026-12-21; #114) | decided (owner, 2026-12-21) |
| D35 | **The simplest setup (plan A of #100).** Release builds show eight settings: Status, Driver Version, Thermostat (found, or an address), Room Sensors (Control4's device picker, ecobee sensors only, by room and name), Count the Thermostat (No by default), Occupied Rooms, Default Hold, Advanced Settings (Hidden by default) and Debug Mode, plus one read-only line per room sensor. Every sensor ticked counts the same; finer weights live in each preset in the app (D33). The tuning settings and diagnostics keep working behind Advanced Settings; dev builds show all. Status is one plain line that names the action to press when one is needed. Programming picks a room by name, not a slot number (#100) | decided (owner, 2026-12-21) |
| D36 | **Navigator's own °F/°C.** The Extras carry a Units choice (Fahrenheit, Celsius) that sets the scale Navigator shows: the main screen, setpoint steps, presets and the Extras rows. The thermostat keeps its own units and is never written for it; Composer's properties stay in the thermostat's units. Until a choice is made Navigator follows the thermostat; the choice survives a reload. A setpoint still lands on the thermostat's grid, so with Navigator in °C and the thermostat in °F, 21.0 °C is written as 70 °F (21.1 °C) and shown as 21.0 °C (#116) | decided (owner, 2026-12-21) |
| D37 | **A three-hour fan run.** The fan menu has a fourth choice, Clean 3 Hours: the driver sets the fan On and after three hours writes back the fan from before (§6.1). It stands in for the thermostat's One Clean, which the Local API does not offer, and does not carry that name: the API can neither read nor set the fan's speed (#142) | decided (owner, 2026-12-26) |
| D38 | **Backup heat is no reason to hold the setpoint back.** The owner accepts backup heat whenever the thermostat wants it. So the slower upward step (`U`) is gone; an offset below zero returns to the person's targets in one write; above the targets the general step `L` applies, against a bad sensor reading; and while the mode is off the offset follows the readings unwritten, so the first write after off is right (§4.4 step 6, E5) (#151, #136) | decided (owner, 2026-12-28) |
| D39 | **The offset follows the rooms at the sensors' own pace.** The starting values are `W` 300 s and `P` 180 s, in place of 900 and 600: ecobee readings arrive at best every 3 minutes. On the house they brought more small reversals of the offset and no short heating runs, no refused write and no error (#136). The clamp `C` still starts at 200 | decided (owner, 2026-12-29) |
| D40 | **A setpoint chosen while the thermostat is off is the target itself.** With the mode off the number on the wall is an old one, so a person who sets 69 °F there means 69. A setpoint changed outside Control4 while the mode is off, or in the poll that shows it switched on, becomes the target; a change made while the thermostat runs still moves the target by the difference (§4.4 step 3.3, E19) (#152) | decided (owner, 2026-12-29) |

## 1. Gates (D3)

| Gate | Ends with | State |
|---|---|---|
| G0 Probe | every question of §2 (P1 to P20) answered in `docs/probe-results.md`; one ecobee sensor added in Composer and what it exposes recorded; go or no-go agreed | reads done (§2.1); the write tests and P14 to P20 need the owner at the thermostat |
| G1 Design review | this contract with no **probe** lines left; the edge-case documents of §1.1 written and their decisions in this contract; owner approves | the documents are written and their decisions proposed (§11, D25); open: the probe, the controller checks (#16), revision 2 in the simulation (#15), the study |
| G2 v0.1 | parity with the stock cloud driver over the Local API, no averaging | |
| G3 v0.2 | averaging and offset | |
| G4 v0.3 | periods and occupancy | |
| G5 Cut-over | the stock driver removed | |

What runs before G1: the repository and its kit, this contract, and the simulation of §8. The simulation needs no thermostat, and its study is input to the design review. Before G1 `src/` holds only the skeleton of [`scaffold-design.md`](scaffold-design.md) §5: a driver that loads and does nothing. No engine, sensor, client or proxy code before G1: that held until 2026-12-19, when the owner put the driver first (D28). The code now follows this contract as proposed, module by module (#40), and the review of G1 is made on the running driver.

**No-go** (handoff): if the One Touch does not serve `/query/info` or does not accept setpoint writes reliably, stop and bring the owner two fallbacks: a proxy on the stock driver, or Daikin's cloud API. D15 keeps the engine usable on either.

### 1.1 Edge cases before code (D24)

This driver acts on its own for the life of the system: it moves setpoints, follows an address, changes periods. The owner's rule from the Hue driver applies: before designing anything that acts by itself, enumerate the lifecycle corner cases on every side and decide each one, and write the findings into `docs/` before any code. Automation that makes a later manual fix harder is wrong.

Three read-only research documents, one pass each, every claim citing its source (Daikin's Local API page, an open-source integration's code, the DriverWorks reference tree by file, a probe result, or "assumed" in so many words):

| Document | Rows | Covers |
|---|---|---|
| `edge-cases-daikin.md` | T1… | The thermostat and its equipment over their life: replaced, renamed, factory reset, firmware update (the API or the mDNS record changing), Local API switched off, Wi-Fi loss, reboot, power cut, address change, two thermostats swapping addresses. Its own behaviours: schedule and hold coming back, away and geofencing, the app and voice assistants as other writers, display units changed at the wall, `setpointDelta` or the limits changed, setpoints at a limit, emergency heat, auxiliary heat, dehumidification overcool, waiting states, defrost, an equipment fault, a locked screen, daylight-saving and clock changes. Coexistence with the stock cloud driver until cut-over. |
| `edge-cases-control4.md` | K1… (continuing §6's K-items) | The driver's life in a project: added, updated in place, removed, a `<capabilities>` change, Director restart, controller reboot, power cut, project restored from a backup, a second instance, OS 3.x against 4.x. The proxy: presets created, renamed and deleted, schedule events and who runs them, hold, a scale change in Navigator, extras, Siri through the bridges. Persisted state lost or stale. Bindings and watched variables whose device is deleted, replaced or renamed. Timers across a long stall. |
| `edge-cases-sensors.md` | S1… | The sensor sources over their life: a sensor's battery dying, a sensor moved to another room or removed, its vendor cloud out or slow, a reading in the wrong scale, an implausible or stuck reading, direct sun, a duplicate source in two slots, occupancy that never clears or never sets, every sensor gone, a room leaving the zone (the attic), a sensor source driver updated or replaced. |

For every row the document says what happens today (nothing is built: what the contract implies), and proposes one of **automatic**, **offered** (a property, an action or an event the dealer acts on) or **forbidden without a click**. The default is to offer, not to act. The coordinator then:

- writes each decision into this contract (the section it bears on cites the row);
- gives every feature contract an "Edge cases" section naming its rows;
- turns each row that involves timing or a race into a scenario family or a mutation of the simulation ([`comfortsim-model.md`](comfortsim-model.md) §3, §6), or says in the row why it cannot be simulated.

When: the three documents before G1, as inputs to the design review beside the probe results and the study. Discovery's rows (§3.1) before the discovery module at G2. A new feature after that starts with its rows.

State (2026-12-18): the three documents are written, 41, 42 and 44 rows (#11). §11 is the register: every row, what it was decided as, and the section that carries it. The decisions are proposals until the owner approves them at G1 (D25); the research's values are starting values for the study. What the research could not verify is listed at the end of each document and became probe items (§2), controller checks (#16) or sensor checks (#4).

The acceptance criteria of G2 to G5 are the handoff's ("Milestones and acceptance criteria"); they become issue checklists when each gate opens.

## 2. Step 0: the probe

`tools/daikin_probe.py` (v1.1, the owner's file, Python standard library only; not in the repository yet) is tested against a mock only. Before it runs: thermostat firmware updated, Settings > Wi-Fi > Local API turned on at the thermostat, a DHCP reservation.

Rules (D21): enumeration is GET-only; never request a path that reads like an action (reboot, reset, update). `--write-tests` runs only while the system is idle, moves a setpoint only in the direction that cannot start the equipment, restores it, and runs with the owner standing at the thermostat. `--try-control <key>` runs only with the owner's go-ahead for that key.

| # | Question | Decides |
|---|---|---|
| P1 | Which port serves the API (8081 in Daikin's discovery examples, 80 in a field report)? | D12 default port |
| P2 | Are values Celsius whatever `tempUnits` says? | D6 |
| P3 | What setpoint resolution survives a write and a read-back (0.1 °C, 0.5 °C, whole °F)? | §4 `R` and `tol` |
| P4 | What happens to the Daikin schedule or hold when a setpoint is written locally? Does the thermostat later move the setpoint by itself? | D4, D10 |
| P5 | What does a successful write answer (JSON `error: false`, or an empty 200)? How does it answer an unknown key, a value outside the limits or the delta, and a value exactly at a limit? | client, D21, §4.7 E1 and E4 |
| P6 | Undocumented fields or endpoints for schedule, away, outdoor readings, sensors? | scope |
| P7 | Step size and update cadence of `spaceTemp` | §4 smoothing |
| P8 | Latency, and the poll rate the thermostat tolerates; what it answers when overloaded | D11, §7 pacing |
| P9 | How quickly does a wall change appear, and how long after a write does a poll still return the old value? | §4 `G` |
| P10 | Do local writes show in the Daikin app and the stock driver, and the reverse? | coexistence, Q9 |
| P11 | What does `state` 0 mean? Does anything answer on UDP 10444? | state map |
| P12 | Does moving one setpoint move the other (the thermostat keeping `setpointDelta`), in auto and outside it? **Measured** (§2.1): the API refuses, the wall pushes, and only in auto | §4 detection |
| P13 | Answered in part (#67): it answers a direct question within 0.3 s, by multicast to port 5353 only, with PTR, SRV, TXT and A in one datagram and a record lifetime of 120 s. Still open: how often it announces unasked, and a goodbye. What does the TXT record show after a rename or with the Local API switched off? | §3.1 DF1, DF4, DF9 |
| P14 | With the deadband set to 3 °F at the wall, then 4 °F: what does `setpointDelta` read? (its unit; T27) | §4.4 delta |
| P15 | With the display in Celsius: which grid survives a write and a read-back, and what happens to the setpoints on the switch each way? (T26) | §4.7 E2 |
| P16 | After a restart from the menu, and after the next firmware update: is the Local API still on, on the same port, with the same TXT keys? (T5, T6) | §3.1 DF11 |
| P17 | During a restart from the menu, reading `/query/info` every 2 s for 3 minutes: which placeholder values appear, and do the setpoints and the mode survive? (T11) | §4.7 E3 |
| P18 | With the schedule off and Away set at the wall: what does `/query/info` show, and does a local setpoint write end Away? (T16) | §7 |
| P19 | An inventory read at the wall, no writes: demand response enrolled or not, Daikin remote sensors, the auxiliary heat source and its differential, a lock PIN (T17, T31, T38) | §7, §4.7 E5 |
| P20 | With the screen locked: does `/control` apply, and what does it answer? (T21) | §4.7 E4 |
| P21 | With a setpoint written between two whole °F (20.3 °C is 68.5 °F): what does the wall show, and where does one press up land? | §4.1 fine grid, D30 |
| P22 | Can the Local API switch the thermostat's schedule off? **Measured: not by name** (§2.1). Whether an ordinary setpoint write switches a running schedule off, as a cloud write does, was left untested by the owner's decision: the schedule is documented as a requirement instead (D27) | D27 |

P14 to P20 came from the edge-case research; P21 from D30; P22 from D27. In each, the wall steps (deadband, units, restart, Away, lock) are the owner's hands; the probe only reads, except the documented setpoint writes of P15, P18, P20 and P21.

### 2.1 Measured so far (2026-12-18, reads only, firmware 4.1.6; #2)

- The Local API was already on. The thermostat announces `<name>._http._tcp.local` on mDNS: host `daikinone-thermostat-<last three MAC bytes>.local`, **port 80**, TXT `model=ONETOUCH`, `brand=DK`, `type=residential`, `mac=<MAC>`, `api_ver=1`, `firmware=4.1.6`. (P1: port 80. Q1: yes.)
- The MAC's vendor prefix is the Wi-Fi module maker's, not Daikin's: a scan by vendor prefix does not find it.
- `GET /` and `GET /query/info` answer JSON in 15 to 90 ms. `/query/info` carries exactly the documented keys. `GET /` carries `api_ver` (a number), `type`, `model`, `brand` and `firmware`, and has no MAC and no name; `/query/info` has the name and no MAC.
- With `tempUnits` 0 (Fahrenheit display) every value is Celsius (P2, for reads). Setpoints read as whole °F reported in tenths of a degree C (72 °F reads 22.2, 68 °F reads 20): the grid is probably whole °F, and `tol` must cover the rounding to 0.1 °C (P3, read side; the write side is untested).
- `availableModes` is 0 to 4; `setpointDelta` reads 2.

Write tests the same day, with the owner in the room (documented keys only; the system idle; every setpoint moved away from starting the equipment and restored):

- **An accepted write answers HTTP 200 with an empty body**, and a read 0.1 s later already shows the new values: no write lag was seen (P5, P9).
- **A refusal is also HTTP 200**, with a JSON body `error: true` and a `reason`, and nothing is applied. Seen: a setpoint inside the gap in auto ("In Auto mode, coolSetpoint must be at least setpointDelta degrees higher than heatSetpoint"), a setpoint outside its limit ("heatSetpoint out of range"; it is not clamped), and a mode change into auto while the setpoints are inside the gap. A setpoint exactly at its limit is accepted (P5, P12).
- **The gap is enforced only in auto.** In heat or cool mode a write that puts the setpoints inside the gap is accepted. One write that carries `mode` and both setpoints is judged as a whole: it enters auto where the mode alone is refused (P12, T37).
- **A press at the wall behaves differently from the API**: one press up on heat in auto, from 68 °F against cool at 72 °F, moved heat to 69 °F and pushed cool to 73 °F. The wall keeps the gap by pushing the other setpoint; the API refuses (P12).
- **Setpoints are kept in tenths of a degree C.** A write of 19.7 reads back 19.7, while the wall shows whole °F (67). A wall press steps one whole °F, which reads as tenths (20.6, 22.8). So a whole °F is held as tenths, and `tol` 5 covers the rounding, which is at most 4 (P3). The thermostat holds the values between two whole °F too, which the `fine` grid uses (D30).
- **`setpointDelta` is in degrees C** (P14, by two inferences, not yet by changing it at the wall): the wall kept 4 °F (2.2 °C) where 3 °F (1.7 °C) would break a gap of 2, and the limits differ by exactly 2.0: heat maximum 30.2 is cool maximum 32.2 less the delta, cool minimum 12 is heat minimum 10 plus the delta. Those two derived limits are not whole °F, so a limit is not always a grid point (§4.7 E1).
- **"Too many requests" is real**: a read sent 20 ms after a write got HTTP 200 with `error: true` and that reason in place of the data. A 200 is not a good answer until its body is checked (P8, T24).

- The thermostat's own schedule is off on this unit (read at the wall by the owner), which is the state the driver requires (D4); so P4 has no hold or schedule to disturb here.
- Reads every 2 s for 10 minutes, with the writes above among them: 300 reads, none refused (P8, in part).

- **An unknown key is refused**: `scheduleEnabled=true`, sent with the owner's go-ahead to `/control` and to `/settings`, got HTTP 200 with `error: true` and "Invalid request parameters", and nothing changed. A JSON body is not read at all ("Request body cannot be empty"): only form-encoded bodies are (P5, P22).
- **Inventory (P19), from the owner**: the system has auxiliary (backup) heat, which matches `availableModes` listing emergency heat. The owner accepts that it runs (D38). Its differential is not read yet.
- **`state` 4 with `fanState` 1 is the fan running alone.** With `fan` 2 (circulate) it ran at the top of two hours in a row for about 8 minutes, with the mode and the setpoints unchanged. It is not a call for heat or cool and not a fault (T36).
- **`fan` is the thermostat's circulate air setting** (owner, 2026-12-20): with `fan` 2 Daikin's phone app shows circulate air "on a schedule" (the hourly run above), `fan` 0 and 1 are taken to be its "off" and "always on", by elimination and not seen there. The three are named Auto, On and Circulate in Control4 (§6.1). One clean, a three-hour fan run, is a separate setting and is not in the Local API. Daikin's training material says it runs at high speed; Daikin's app says medium on the owner's system (owner, 2026-12-26).
- **The installer settings** (for the rest of P19: the auxiliary heat differential, lockouts) are behind "dealer edit", which shows its own code behind the information icon and then opens the installer set-up menu, not a settings list (Daikin's One Touch training module). It is left by "complete set-up". The owner went in and out once; every value the API reports was the same afterwards. Read only in there, and say so before asking.
- **A two-hour read-only watch at 30 s** (240 reads): every one answered, in 12 to 157 ms (median 30, 95th percentile 98). `spaceTemp` moves in steps of 0.1 °C only, and two changes were never closer than 60 s (median 120 s), so the reading is in tenths and refreshed about once a minute. The 30 s poll of D11 is tolerated (P7, P8).

Still open from the write tests: P10 (the Daikin app and the stock driver after a local write), and the latency of a wall change (P9; it showed within one 2 s read).

## 3. Shape (D1, D5, D15)

One package, one driver instance per thermostat, the Control4 thermostat proxy (`thermostatV2` on binding 5001; §6.1).

| Part | Responsibility |
|---|---|
| Thermostat proxy glue | The Control4 thermostat interface. Holds the person's targets, the presets and the schedule. Reports the average, mode, state and humidity to Navigator. |
| Sensor manager | Owns the sensor slots. Takes readings by binding or by variable watch, tracks their age, applies weights and occupancy, produces the average. |
| Comfort engine | Pure logic (§4). Takes the targets, the average, the thermostat's reading and setpoints, mode, limits and the time. Returns what to write, and detects manual changes. |
| Daikin client | HTTP to the Local API. Polls `/query/info`, writes `/control`, tracks online state. Small and defensive: the API is v1.0 and a firmware update may change it. |

The engine and the sensor manager take the clock and their inputs as arguments, so both run unchanged under `lua5.1` on the VM.

### Local API as documented (Daikin's reference page, read 2026-12-18; unverified on hardware)

Plain HTTP, no authentication, mDNS `_http._tcp.local.` with TXT keys `model`, `brand`, `type`, `mac`, `api_ver`, `firmware`; off by default; One+, One Touch and Amana thermostats. `GET /` identity; `GET /query/info` status and settings; `POST /control` form-encoded `mode`, `fan`, `heatSetpoint`, `coolSetpoint` (keys left out keep their values); `POST /settings` `tempUnits`, `setpointDelta`. Fields of `/query/info`: `name`, `mode` (0 off, 1 heat, 2 cool, 3 auto, 4 emergency heat; 5 fan and 6 dry only on VRV and split equipment), `availableModes`, `state` (1 cool, 2 overcool for dehumidification, 3 heat, 4 fan, 5 idle, 6 waiting to cool, 7 waiting to heat, 8 aux), `fan`, `fanState`, `tempUnits`, `spaceTemp`, `heatSetpoint`, `coolSetpoint`, the four setpoint limits, `setpointDelta`, `spaceHum`. In auto, `coolSetpoint` must be at least `setpointDelta` above `heatSetpoint`. No push is documented: poll only. Not exposed: schedule, away, hold, outdoor readings, individual remote sensors.

### 3.1 Finding and following the thermostat (D23)

The owner's rule (2026-12-18): the driver finds the thermostats on the network by mDNS, the dealer selects one, and an address change never needs a manual step. The Modern Forms fan driver already does this for its fans on the same controller (its `auto-discovery-design.md` AD1 to AD10 and `address-follow-design.md` F1 to F9, hardened by its security review); this driver takes those decisions and that mechanism (a network binding to 224.0.0.251:5353, measured there) with the differences below. One difference was measured on a controller (#67): this thermostat answers every question by multicast to port 5353 and never to the asking port, so the driver's socket takes 5353 as its own port (a UDP connection with `MIRROR_UDP_PORT`); a `MULTICAST` connection, the fan driver's, sits on a port of its own and hears only devices that answer directly. Every mDNS datagram on the network then reaches the driver, dozens a second in bursts: questions, and answers that never name `_http._tcp`, are discarded unread and cost none of the reader's budgets. No subnet scan, no vendor-prefix scan, no internet.

| # | Decision |
|---|---|
| DF1 | **Found Thermostats** is a list property the driver keeps current by itself: an mDNS question for `_http._tcp.local` at load and every 10 minutes (every 30 seconds while no thermostat is picked and none is found, #127), keeping only answers whose TXT has the four keys `brand`, `model`, `api_ver` and `mac`. `mac` must parse as six hex bytes in any case and with any separator; `api_ver` must be an integer; `brand` and `model` are shown and never filtered on (measured: `DK` and `ONETOUCH`, not the spellings a reader might expect; T4). A row shows the name, the model, the address and the last three MAC bytes, and follows a rename (T3). An unpinned row leaves after three record lifetimes unseen; the pinned row never leaves by ageing or a goodbye, and shows since when it was last announced (T9). The search connection is opened again before a question when Director reports it offline, or when nobody's datagram was heard since the last question (#127): an open that fails raises nothing. |
| DF2 | **A pick pins that thermostat** by the MAC in its TXT record. Before pinning, the driver reads `GET /` at the answer's address and port and requires the same `model` and `api_ver` as the TXT. The pin stores MAC, address and port; the port is the record's, and a typed port wins (T6). |
| DF3 | **Identity is the MAC.** The name is shown and never used as identity (the owner can rename a thermostat). The API itself offers no MAC, so the TXT record is the only source; DF5 bounds what a forged record can do. |
| DF4 | **Follow**: after three failed polls the thermostat is reported offline (§7) and the driver listens and asks on mDNS for the pinned MAC. An answer with that MAC at another address or port, confirmed by `GET /` as in DF2, moves the pin; the next poll is a read (I4). A poll that does not parse counts as a failed poll (T14). The thermostat announces at start and every 2 to 3 minutes by Daikin's page, so a move is followed within minutes without a scan. The pin moves only while the thermostat is offline, never while the pinned address answers and never when the address was typed (DF6); after a move nothing is written until a poll at the new address has succeeded. A `GET /` that never answers is given up after a timeout, so it cannot block later follows. |
| DF5 | **Bounds** (the fan driver's hardening): a followed address stays inside the /24 of the address where the pinned thermostat last answered; per-window budgets on datagrams, records and bytes; device-supplied text is cleaned and cut before it reaches a property; the pinned MAC cannot be crowded out of a window by other records, and past the budgets datagrams that carry the pinned MAC are still parsed under a small budget of their own (a flood beyond that budget's scan limit still hides it for the rest of that window). A thermostat that moves to another subnet is not followed. |
| DF6 | **A typed address always wins** and is never restricted: the Address property stays, for networks where multicast does not reach the controller. An empty address on a pinned device stops both polling and following. No announcement overrides a typed address. With a typed host name there is no address to compare, so the address checks of DF9 do not run; its name check does. |
| DF7 | **Several thermostats**: one driver instance each. Every instance lists all it hears. Each publishes its pinned MAC in a variable; at a pick and at load it looks for a sibling instance with the same MAC, and on a match stops writing, names the other device and offers "Take over" (K16; whether an instance can list its siblings is controller check C12). The fight detector (§4.7 E8) is the backstop when that check fails (T10). |
| DF8 | Events and status: "address changed" is logged and shown in a status property; no Composer step is needed. |
| DF9 | **Identity in doubt stops writes** (T2, T14). A swapped lease or a replacement unit at the pinned address answers every poll, so DF4 never starts; two units can carry the same name, and the API offers no MAC. So every announcement heard and every answer to the driver's own question is checked: the pinned MAC at another address, the polled address under another MAC, or a `name` that changed between polls makes the driver read-only at once, with the status "identity in doubt", until an mDNS answer confirms the pinned MAC at the polled address, DF4 moves the pin (which needs the pinned address to stop answering), or the dealer picks again. The pinned MAC heard at another address is listed as a row of its own, "announced here, not followed", which can be picked. Whether a swap should heal by itself is open (#55). The identity checks run before the list's size limit, so a full list does not switch them off. Nothing is written to an address whose last `GET /` did not match, and the unit found at the old address is never adopted. When that read got no answer at a start (the thermostat came up after the controller), it is repeated on a good poll, at most once per poll interval, and writes begin when it matches. |
| DF10 | **A different pick starts clean** (T1): §4.7 E7. A replaced thermostat is a new pick; the driver never moves the pin to another MAC by itself. |
| DF11 | **Firmware and API version** (T5, T7): `firmware` and `api_ver` are shown, and a change is logged and fires an event. With an `api_ver` other than 1, reads go on while `/query/info` still has every required key, and writes stop until a click accepts that version. A missing required key is "API changed" and is handled as offline. The pinned MAC still announced while HTTP is refused reads "on the network, Local API not answering", with the wall setting to check. |

Its lifecycle cases are rows T1 to T14 of [`edge-cases-daikin.md`](edge-cases-daikin.md), decided in the table above (§11). They are judged by the discovery module's fixture tests (a swap trace, a rename, a changed record), not by comfortsim: identity lies outside the engine. The thermostat answers a direct mDNS question within a third of a second (P13, #67), so DF9 is quick. The Connection Status property shows the search and the pin: none found yet, how many were found, or the pin's state (DF8).

## 4. Comfort engine: exact semantics (D2, D6, D9, D10, D14)

This section is the text the simulation's reference model, its GPU port and the Lua module are each written from. All three must agree on every trial (§8).

§4.1 to §4.5 are **revision 2**: revision 1 with the rules of §4.7 written in (#15). A step that carries a rule names it in brackets. Revision 2 is proposed (D25): the owner approves it at G1, and the study of §8 may move its starting values first. Revision 1, which the first comfortsim core was built from (#3), is this section as of commit `b63a425`.

### 4.1 Numbers

- Temperatures are integers in hundredths of a degree Celsius ("cC"): 21.5 °C is 2150. Offsets and gaps too. Time is integer seconds.
- The client converts at the edge: `cC = floor(x * 100 + 0.5)` for an API float `x`. Fahrenheit exists only at the Control4 edge and in the grid.
- `rmean(sum, n) = floor((2 * sum + n) / (2 * n))` (round half up, exact for negative sums with floor division).
- **The grid** [E2, E19] follows `tempUnits` of the last poll: 0 (Fahrenheit display) is the fine grid when `steps` is `fine` and whole °F when it is `whole` (§4.2, D30); 1 is Celsius with step `R` (50 until P15 measures it). A property can fix it.
  - Whole °F: the grid points are `c(F) = floor(((F - 32) * 100 + 9) / 18) * 10`, a whole °F in the tenths of a degree C the thermostat holds (78 °F is 2560, 68 °F is 2000). Neighbours are 50 or 60 apart. `rgrid(x) = c(floor((x * 9 + 16250) / 500))`.
  - Celsius: the grid points are the multiples of `R`. `rgrid(x) = floor((2 * x + R) / (2 * R)) * R`.
  - Fine (D30): what is sent lies on the tenths of a degree C the thermostat holds, while people, Control4 and the wall count in whole °F. `rgrid`, `gfloor`, `gceil` and `gstep` are those of the Celsius grid with `R` = 10. `gmove` is the whole-°F one: a person's change moves a target by the whole degrees the wall's display moved, and the wall is taken to show `F(v)`, the nearest whole °F (seen once: 19.7 shows 67, which rounding down explains as well; P21). A change that leaves the shown degree where it was is no person's change: no target moves, the override is not set, nothing is reported or counted, and nothing is written for it (so a thermostat that rounded what it was sent would not be written in a loop). Targets taken from the thermostat (the first poll of a new install, `take_targets`) and targets kept through a flip to Fahrenheit are rounded to the whole °F the wall shows. The person's targets stay whole °F; the offset alone puts a setpoint between two. So two grids are at work: what bears on the targets counts in whole °F (`gmove`, the gap between the targets in send step 2 and poll step 3.3, the step a unit flip may move a setpoint, `last_moved`), and what bears on what is sent uses the tenths (`rgrid`, `fit`, the gap between the sent setpoints, `band`, and the allowances `C + gstep` and `L + gstep` of the start rules).
  - `gfloor(x)` and `gceil(x)` are the nearest grid point at or below `x`, and at or above it. `gstep` is the largest distance between neighbours: 60 on whole °F, `R` on Celsius, 10 on the fine grid.
  - `gmove(x, a, b)` is `x` moved by as many grid steps as lie between `a` and `b` [E19]. Whole °F: `c(F(x) + F(b) - F(a))` with `F(v) = floor((v * 9 + 16250) / 500)`, which is a grid point. Celsius: `x + b - a`.
  - On the wire a setpoint is its cC value divided by 100, which has one decimal on both grids: what is sent is what the thermostat will hold.
- `fit(x, lo, hi)` [E1]: `g = rgrid(x)`; if `g > hi` then `g = gfloor(hi)`; if `g < lo` then `g = gceil(lo)`; if `g > hi` now, no grid point fits.
- Two setpoint values are **the same** when they differ by at most `tol`. A difference of at most `tol` counts as 0.
- **The clock** [E9]. `now` is the engine's own count of seconds: each tick adds the real time since the tick before, clamped to between 0 and three poll intervals. A real gap above three poll intervals also raises `offline`. The wall clock is used only for `saved_at` and the schedule.
- Modes are the API's: 0 off, 1 heat, 2 cool, 3 auto, 4 emergency heat.

### 4.2 Configuration (Composer properties; starting values are proposals)

| Name | Start | Meaning |
|---|---|---|
| `C` | 200 | offset clamp, ± |
| `W` | 300 s | smoothing window of the gap (D39) |
| `B` | 30 | deadband; the effective deadband is `band = max(B, gstep)` |
| `P` | 180 s | least time between two offset-driven writes (D39) |
| `L` | 100 | most that one offset write moves the offset [E5] |
| `recover` | free | `free`: the rule of D38. `paced`: the rule before it, with `U` = 55 as the most one offset write moves the offset upward in a mode that can heat; kept for the traces of the simulation's model, not a property |
| `G` | 60 s (P9) | how long after a write a poll may still show the old value |
| `tol` | 5 | tolerance of "the same" |
| `Fn` | 4 | manual changes in an hour above which offset writes are suspended [E8] |
| `averaging` | on | off pins the offset target to 0 |
| `eheat_offset` | on | off pins the offset target to 0 in emergency heat [E5] |
| `steps` | fine | on a Fahrenheit display: `fine` sends tenths of a degree C, `whole` sends whole °F only (D30) |
| grid | follow | follow `tempUnits`, or fixed |

Fixed: the retry back-off 300 s, 900 s, then 3600 s [E4]; state is old after 21600 s [E6]; a suspension ends after 21600 s without a manual change [E8]; the chain holds four entries [E14].

Under study, not a property: **`origin`**, how far the fresh-start rule of E6 goes (poll step 3.3). `step` is the rule as first written. `both` also asks that both setpoints moved, in the same direction: a write of the driver's carries both, and a press at the wall outside auto moves one; it asks the same of a doubtful start (step 2). `off` drops the fresh-start rule: every difference at the first poll after a start is a manual change. `both` is the value until G1: over the same scenarios it was wrong least often ([`comfortsim-model.md`](comfortsim-model.md) §8.7).

The sensor manager owns the stale timeout `S` (1800 s) and hands the engine `tavg` or nothing.

A value changed while the driver runs takes effect at the next event and resets nothing: the targets, the offset, the pending write and a refusal's back-off stay as they are.

### 4.3 State

Persisted (D14) as one table with a schema number and `saved_at`, written whole when one of its fields changes and at least every 3600 s while the engine runs, so that at a start `saved_at` tells how long the driver was not running, to within an hour [E6]:

- `user_heat`, `user_cool`: the person's targets. `override`: a manual change is held. `last_moved`: which target the person set last (heat, cool or both).
- `applied`: the offset the driver intends in the thermostat's setpoints.
- `held_heat`, `held_cool`: what the thermostat was last seen to hold [E17]. `have_state`, `have_held`.
- `chain` [E14]: the writes sent and not yet seen, oldest first. Each entry is `(heat, cool, mode or none, until, lost)`. **`written`** is the newest entry that is not `lost`, or `held` when there is none. **`pending`** is true while an entry is not `lost`.
- `c4_unsynced`: Control4 set targets while the engine was not synced [E16]. `last_occurrence`: the last scheduled occurrence applied [E11]. `suspended` [E8]. The grid.

Not persisted: `synced` (false from a start, an `offline` or a `bad_poll` until one poll is processed; "online" is the same flag), `fresh_start`, `doubt`, `mode`, `off_seen` (the last poll showed off; `mode` also takes a mode Control4 asked for) [D40], `req_mode` (a mode Control4 asked for and no poll has shown), `limits`, `delta`, `gaps` (the samples inside `W`), `target`, `last_offset_write`, `dirty` (send again at the next poll), `fails`, `retry_at` [E4], the times of the manual changes of the last hour, `undos`, the time of the last undo, and the times of the driver's last four writes, each with the values held before it [E8].

### 4.4 Events

**The client** turns each answer of `/query/info` into `poll` or `bad_poll` [E3]. The poll is implausible, and becomes `bad_poll`, when `spaceTemp` is exactly 255, the mode is not 0 to 4, a limit is outside 0 to 5000 or the limits are out of order, or a setpoint is more than `tol` outside its own limits. A `spaceTemp` outside 0 to 5000 otherwise is handed on as absent, and Control4 keeps the last value. Each answer of `/control` becomes `write_ok` (an empty 2xx, or `error: false`), `write_refused` (`error: true`) or `write_failed` (anything else, and `error: true` with the reason "Too many requests": a collision of two requests, not a refusal of the values) [E4]. `write_failed` and `write_refused` act on the engine's newest send, so the answer to a write is passed on only while that write is still the newest one asked for; the fate of an older one is the next poll's to judge. A write is checked once more as it leaves the queue: one still waiting when writes stop (DF9, E7) is dropped unsent and counts as a lost write. When the address polled changes, the client starts over, so no answer from the old address passes for the new unit's first poll. No setpoint outside 0 to 50 °C goes on the wire.

**poll(now, mode, heat, cool, tstat, limits, delta, units, tavg)**. `tstat` and `tavg` can be absent.

1. *Grid* [E2]. If `units` is not the engine's grid, the grid changes now and this poll is a **flip**. A suspension that has lasted 21600 s without a manual change ends here [E8].
2. *First state.* The first of these that applies; each skips step 3.
   - `have_state` is false: `user = heat, cool`; `held = heat, cool`; `applied = 0`; `override = false`; the chain is emptied; `have_state = have_held = true`; `doubt = false`; report "targets taken from the thermostat".
   - `doubt` [E6]: with `o = its polled value - its target` for each setpoint, if both `abs(o) <= C + gstep` and, when `origin` is `both`, the two are a common shift, as an offset is (both 0, or both not 0 with the same sign and `abs(o_heat - o_cool) <= gstep`): the targets and the override are kept, `applied = clamp(rmean(o_heat + o_cool, 2), -C, C)`, `held = heat, cool`, `have_held = true`, report "state rebuilt". Otherwise the case above runs, as if `have_state` were false. `doubt = false`.
   - `have_held` is false [E7]: `held = heat, cool`; the chain is emptied; `have_held = true`; `dirty = true`.
3. *What the thermostat holds* [E14, E17]. The candidates are `held` and every chain entry; an entry that carries a mode is a candidate only when the poll shows that mode, and an entry that is `lost` only when the poll shows its values (both the same) and not `held`'s (while the thermostat shows what it held, nothing has landed): a lost write can be recognised landing late, but a change is never measured from it. For each candidate `dh = heat - its heat` and `dc = cool - its cool`. The **base** is the candidate that differs from the poll on the fewest setpoints (a difference within `tol` is none) and, among those, the one with the smallest `abs(dh) + abs(dc)`: a person or another writer usually moves one setpoint, so a write in flight that landed and then had one setpoint moved is told from a change of both made to the values held before it. On a tie, a candidate whose difference lies only on the setpoint the poll's mode uses goes first (heat in heat and emergency heat, cool in cool: that is the one a person at the wall can press); then the newest (`held` is the oldest).
   1. If the base is a chain entry, that write and every earlier one have landed: they leave the chain, `fails = 0`, and `req_mode` is done when it is the mode the entry carried. Entries newer than the base are judged at a later poll. *A write that went out twice* [E14]: when an entry that leaves here ahead of the base is `lost` and carries the base's values and mode (the write was judged lost and sent again, and one landing is now seen), one copy stays in the chain, `lost`, with `until = now + 2 * G`: the other copy can still land, and a person may press before it does. When the base is itself a `lost` entry, `dirty = true`: a late landing may have put old values over newer ones, and the next send writes the wants when the thermostat does not hold them.
   2. `held = heat, cool`: the polled values, not the sent ones.
   3. If `dh` or `dc` is not 0 (a difference within `tol` is 0 and is never added to a target), the first of these that applies:
      - the poll is a flip and both are at most `gstep`: nothing more [E2];
      - `c4_unsynced`: report "changed while offline"; `dirty = true`; the targets are not moved [E16];
      - `fresh_start`, `origin` is not `off`, for each setpoint `o = its polled value - its target`: the polled value is a grid point, `abs(o) <= C + gstep` and `abs(o - applied) <= L + gstep`, and, when `origin` is `both`, `dh` and `dc` are both not 0 and have the same sign: `applied = clamp(rmean(o_heat + o_cool, 2), -C, C)`; report "origin unknown"; the targets and the override are kept [E6];
      - otherwise a person or another writer changed it: a target whose difference is not 0 moves by as many grid steps as the thermostat's setpoint did, `user_heat = gmove(user_heat, heat - dh, heat)` and likewise cool, and `override = true` (on whole °F the target is then a whole °F, as the wall's is; adding `dh` to a target between two grid points could land a step away from what the person pressed). *Off* (D40): when `off_seen`, and at the start of this step `req_mode` was not set or was off, a target whose setpoint moved by at least one of the person's grid steps becomes the polled value on that grid instead (the whole °F the wall shows, or the nearest Celsius step), and the other target stays. Report "manual change" (with "for auto" when the poll shows a switch into auto that the driver did not ask for [E10], and "while off" when the off rule applied); `last_moved` is the setpoint that moved by more grid steps (both when they moved alike); in auto, if the targets are now closer than `delta`, the rule of **send** step 2 is applied to them here and Control4 is told both, with nothing written for it (a press in auto that pushes the other setpoint moves the two by different amounts, and the targets would otherwise sit too close until the next send, a restart included, moved one of them [E10]); if the chain is not empty, `dirty = true`, so a write still in flight cannot undo the change; then the bookkeeping of E8 below. `applied` is unchanged, so the new target carries the current offset.
   4. If the base is `held`: every entry not `lost` with `now >= until` is judged lost: `lost = true`, `until = now + G`, `dirty = true`, report "write lost", and count it (below). An entry already `lost` with `now >= until` leaves the chain. A lost write is never a manual change, and one that lands late is still found in the chain.
   This runs in every mode, off included.
4. *Synced.* On every poll, after step 2 or 3: if the engine has a `mode`, and the poll's mode is neither it nor `req_mode`, someone else changed the mode: `dirty = true`, so the setpoints are sent again for the new mode [E10]. Then `mode`, `limits` and `delta` are the poll's, and `off_seen` is whether that mode is off; a change of the limits or the delta sets `fails = 0`. `c4_unsynced = false`, `fresh_start = false`, `synced = true`.
5. *Gap.* Drop samples older than `now - W` (a sample at exactly `now - W` stays). The target is **pinned** when `averaging` is off, `tavg` is absent, or the mode is emergency heat with `eheat_offset` off: the window is emptied and `target = 0` (fail-safe: the thermostat runs on its own reading). Otherwise, when `tstat` is present, add the sample `tstat - tavg`; `target = clamp(rmean(sum, n), -C, C)`, or 0 with no sample in the window. Report "offset at clamp" on the edge into the clamp and "no fresh sensors" on the edge into absence.
6. *Offset write* [E5, E18]. If the mode is not off, `pending` is false, the engine is not in back-off [E4], `now - last_offset_write >= P`, and either `suspended` is false and `abs(target - applied) >= band`, or the target is pinned and `applied` is not 0 (the fail-safe runs during a suspension too): `s = clamp(target - applied, -L, L)`; when `applied` is below 0 and the target above it, `s = max(s, min(target - applied, -applied))`, so the way back up to the person's targets takes one write (D38); `applied += s`; `last_offset_write = now`; **send**. *With the mode off* (D38), `pending` false and no other mode asked for, `applied = target` with no write, under the same deadband, suspension and pinned conditions; `P` and the back-off do not apply.
7. *Send again.* Otherwise, if `dirty`, `pending` is false, and the mode is not off or `req_mode` is set: **send**.

*Counting a lost write* [E4]: `fails += 1`, whatever its values: the count is of lost writes in a row, and only a confirmed write (step 3.1) or something new to send (new targets or a new mode from Control4, new limits, a new delta, a new pick, a click) starts it again. Counting per value let two values that were lost in turn keep the count at 1. Below 3, `retry_at = now`. From 3 on, `retry_at = now + 300`, then 900, then 3600 for every later one; the status reads "the thermostat is not accepting writes"; `req_mode`, when it is the mode the entry carried, is dropped with the report "mode change failed". The engine is **in back-off** while `fails >= 3` and `now < retry_at`: nothing is sent, and the offset is not moved.

*The bookkeeping of a manual change* [E8]: its time joins the list of the last 3600 s; more than `Fn` in the list sets `suspended`. *An undo*: if the chain is empty and the poll shows the values the thermostat held before one of the driver's writes of the last `P` seconds (any write; the last four are kept), `undos += 1`; at two, `suspended` is set. *An offset write stands* when `P` has passed since it with no undo: at every poll, if `now - last_offset_write >= P` and no undo was counted since `last_offset_write`, `undos = 0`. (Clearing the count at the driver's next write, as first written, let a Control4 change sent between an offset write and its put-back hide a fight.) While suspended the offset follows no sensor: it is held, and only the fail-safe writes it away (step 6); targets are still sent; the status reads "another writer is changing the setpoints". `resume`, or 21600 s without a manual change (counted from the start after a restart), ends it: `suspended = false`, the list and `undos` are cleared, `last_offset_write = now`.

**send(now)**. `m` is `req_mode` when set, else `mode`.

1. If `m` is off and `req_mode` is not set: nothing is sent and `dirty` stays. Done.
2. *The targets keep the gap* [E10]. If `m` is auto and `user_cool - user_heat < delta`: when `last_moved` is cool, `user_heat = gfloor(user_cool - delta)`; otherwise `user_cool = gceil(user_heat + delta)`, and if that is above the cool maximum, `user_heat = gfloor(user_cool - delta)` with the cool target left alone. Control4 is told both.
3. `want = fit(user + applied, min, max)` for heat and for cool with its own limits [E1]; when `m` is off the wants are `written` (the switch carries the mode alone, so the thermostat keeps what the newest write in flight sets). In auto, if `want_cool - want_heat < delta`: `want_cool = gceil(want_heat + delta)` when that is at or under the cool maximum, else `want_heat = gfloor(want_cool - delta)` when that is at or above the heat minimum. If no grid point fits a limit, or neither adjustment fits: nothing is sent, `dirty = false`, report "targets do not fit the limits". Outside auto the setpoint the mode does not use gives way [E13]: in heat and emergency heat, if `want_cool - want_heat < delta` and `gceil(want_heat + delta)` is at or under the cool maximum, `want_cool` is that; in cool, likewise `want_heat = gfloor(want_cool - delta)` when that is at or above the heat minimum; when it does not fit, the wants go as they are. The targets are never cut.
4. If both wants are the same as `written` and `req_mode` is not set: nothing is sent, `dirty = false`.
5. If the engine is in back-off: nothing is sent and `dirty` stays [E4].
6. One `/control` write carries both setpoints, and `mode` when `req_mode` is set [E13]; a switch to off carries the mode alone. The entry `(want_heat, want_cool, req_mode or none, now + G, not lost)` joins the chain; a fifth entry pushes the oldest out. `dirty = false`. The client polls again 3 s later.

**write_ok(now)**: nothing; the poll confirms.

**write_failed(now)**: the request failed or timed out, and the thermostat may or may not have taken it. The newest entry's `until = now`: the next poll decides. Nothing is assumed.

**write_refused(now, reason)** [E4]: the thermostat applied nothing (measured, §2.1). The newest entry leaves the chain. `fails = max(fails + 1, 3)`; `retry_at` follows the back-off; `dirty = true`; the status reads "the thermostat refused a write" with the reason; `req_mode`, when it is the mode the entry carried, is dropped with "mode change failed".

**user_target(now, heat, cool, moved, clears_override, occurrence)**: the person, a preset or the schedule set targets through Control4. A scheduled occurrence equal to `last_occurrence` is a replay and is ignored [E11]; otherwise it becomes `last_occurrence`. `user = heat, cool`; `last_moved = moved`; `override = false` when a preset or the schedule did it; `fails = 0`. If synced and `m` (as in **send**) is not off, **send** at once (not subject to `P`). Otherwise `dirty = true`, and `c4_unsynced = true` when not synced.

**mode_changed(now, mode)**: Control4 asked for a mode. `req_mode = mode`; the engine's `mode` is the new one; `fails = 0`. If synced, **send**: one write carries the mode and both setpoints, with the gap kept when the mode is auto, so the thermostat never refuses the switch and never runs a stale shifted setpoint [E13]. Else `dirty = true`.

**offline(now)** and **bad_poll(now)**: `synced = false`; nothing is sent until a poll has been processed (read first, then resume) [E3].

**start(now, persisted, age, mirror)** [E6, E15]. `age` is the wall clock's time since `saved_at`, or unknown. The mirror is the two targets, the override and `last_occurrence` in read-only properties, which are saved with the project. In every case `last_offset_write = now` and `dirty = true`: the first poll sends when the thermostat does not hold what the engine wants (a write refused or lost before the stop is not forgotten), and sends nothing when it does.

- Persisted state no older than 21600 s: it is restored as it is; every chain entry gets `until = now + G`; `fresh_start = true`.
- Persisted state that is older, or of unknown age: restored, the chain is emptied, `have_held = false`, `doubt = true`; the report is "started from old state" with the age and the offer "Take targets from the thermostat".
- No persisted state, and a mirror: `user`, `override` and `last_occurrence` are the mirror's (so a replayed occurrence is still known, E11), `applied = 0`, `have_state = true`, `have_held = false`, `doubt = true`.
- A persisted table is used only when it is sound: schema 1, whole numbers for the targets, the held setpoints and the offset, and the offset within `C`. One that is not counts as no state, so the mirror or the first poll decides. Chain entries that are not writes are dropped and the last four are kept.
- Neither: `have_state = false`. This is a new install: the first poll takes the thermostat's setpoints as the targets. When the state and the project's properties were both lost while an offset was applied, the offset stays in those targets (at most `C + gstep`); nothing is left to tell it from them.

On doubtful state the first poll keeps the targets when the thermostat's setpoints are within the clamp of them, and takes the thermostat's setpoints otherwise (step 2); it never reports a manual change. The targets and the override are never inferred from the thermostat's setpoints in any other case.

**repinned(now)** [E7]: a different thermostat was picked. The chain is emptied; `have_held = false`; `doubt = false`; `applied = 0`; `fails = 0`; `synced = false`. The targets and the override are kept; the first poll's setpoints become `held` without a manual change, then the targets are sent.

**return_to_targets(now)** [E12]: the action "Return the thermostat to my targets", and the driver's removal from the project. If synced and not off: `applied = 0`, `last_offset_write = now`, `fails = 0`, **send**.

**take_targets(now)**: the offer of E6. `have_state = false` and `doubt = false`: the next poll runs step 2.

**resume(now)**: ends a suspension (above). When nothing is suspended it does nothing.

### 4.5 Invariants the simulation judges

| # | Invariant |
|---|---|
| I1 | Every setpoint sent is inside the limits and on the grid of the units that the last poll reported; in auto, cool minus heat is at least `delta`. |
| I2 | Every setpoint sent that the mode uses (heat in heat and emergency heat, cool in cool, both in auto) is within `C + gstep` of the person's target for it (the limits and the auto gap aside; the person's target as defined under the table). |
| I3 | Offset-driven writes are at least `P` apart, across a restart too. |
| I4 | No setpoint is sent in off, while offline, or between a start, a reconnect or an implausible poll and the next processed poll. |
| I5 | With no fresh sensor (thermostat reachable and taking writes, which is not while it refuses them and not while the engine waits in E4's back-off; not off; no person's change), the setpoints the mode uses are the grid points of the person's targets (in auto each within one grid step: a setpoint that gave way for the gap stays until the next write; after a unit flip each within one step of the new grid until the next write: the thermostat converts its own setpoints and the flip starts no write, E2) after `W + n * P` seconds, where `n` is `ceil(C / L)` in cool and `ceil(C / U)` in the modes that can heat. |
| I6 | A person's change at the wall moves the person's target by as many grid steps (`gmove`: by `d` within `tol` on a Celsius grid, to the matching whole °F on whole °F and on the fine grid), or to the number on the wall when the off rule of poll step 3.3 applies (D40), and is never undone by a later write: after it, the next sent value of a setpoint the mode uses is within `C + gstep` of the new target, not the old one. The next write ends the judgment: when its mode no longer uses the changed setpoint, that setpoint may give way on the wire (E13) while its target keeps the person's value, which I9 judges. Excepted: a wall change made while the driver was not synced (offline, or reading implausible polls) and Control4 set targets in the same stretch, in either order (E16), and a change of at most `L + gstep` made between the driver's last poll before a stop and the first poll after its start (E6). |
| I7 | The driver never reports a manual change that no person or other writer made: not from its own write, its rounding, a slow write, a failed write, a refused write, a restart, a reconnect, a unit flip, a new pick, a replayed event or a start on doubtful state. (A change a person did make, whose record was lost before a restart and which is reported again after it, is not a break.) |
| I8 | No write carries the values the thermostat was last seen to hold, unless a write with other values is in flight or it carries a mode. In flight: sent by the driver, not shown by a poll since, and not yet judged lost (`G` after it, at the next poll), whether or not the thermostat took it. |
| I9 | The values shown to Control4 are the person's targets (as defined under the table), never the shifted setpoints. |
| I10 | A restart at any instant leaves the targets, the override flag and the applied offset as they were persisted. The first poll after it changes them only by a manual change, by "origin unknown", which moves the offset alone, or by the gap rule of **send** step 2 when the restored targets are closer than `delta` because Control4 left them so and no send had run (the push was owed before the restart; targets that a manual change left too close are restored at that poll, §4.4 step 3, and are not excused here). On doubtful state (old, or the mirror alone) the targets and the override are kept when the thermostat's setpoints are within `C + gstep` of them, and the offset is rebuilt. A scheduled occurrence that the restored state does not record is applied when the proxy sends it again (E11): on lagged or old state that can replace targets and clear a hold set after the save, and it is counted apart, not as a break. "Targets taken from the thermostat" with no start, no doubt and no `take_targets` before it is a break. |
| I11 | Sends of the same values and mode with no confirmation between them are bounded: at most three less than 300 s apart; after the third, and after every refusal, the next waits at least 300 s, then 900 s, then 3600 s. (A restart, a new pick, new targets or a new mode from Control4, new limits or a new delta starts the count again.) |
| I12 | No implausible thermostat reading enters the gap, and nothing is sent between an implausible poll and the next plausible one. No sensor reading outside §5.1's range or beyond its gross-deviation limit enters `tavg`. |
| I13 | A sensor that stopped measuring leaves the average within `S` of its last report in real time, a stall included, where an answered ask is a report (§5.2 `tick`); or, when its last value keeps being re-sent and the stuck exclusion is on, within `Ts` of its last change once the thermostat's reading has moved by `Ds` since then (a restart between does not let it back in, unless the persisted state was lost with it: the change time and the thermostat's range then start again at the slot's first report after that start, as on a new install). No slot counts as occupied more than `S` after its last occupancy report. The judge allows one poll interval on each, and four after a gap (the three the clock counted and one). With the stuck exclusion off, a dead sensor whose value is re-sent stays in the average: counted apart, not a break. |
| I14 | One offset write moves `applied` by at most `L`, except upward from below 0, where it may go as far as 0 (D38). With the mode off `applied` moves without a write. |

**The person's target, for the judge**, is what the person's last action set: a Control4 change, or a wall change adopted as poll step 3.3 says. Where the contract decides between two sources, the judge follows the contract from that poll on, in I2, I5, I6 and I9: "changed while offline" (E16: Control4's targets stand, and the wall change made during the same outage is given up); a start on restored state (`restore`); and every poll that reports "targets taken from the thermostat" (`take_targets`, a doubtful start whose polled setpoints lie beyond `C + gstep`, a start with neither persisted state nor a mirror); and a scheduled occurrence applied on replay (I10). The errors of the fresh-start rule (E6) are not re-based: I9 counts a person's change taken for offset, with or without lag, so the rule's cost shows, and the run counts each outcome apart. A wall change is judged at the poll that shows it, by the net change since the poll before. A wall change and a Control4 change of targets or mode inside one poll interval are a race: the driver cannot know their order, a wall change that no poll showed before the driver's write is overwritten, and the judge counts it apart (`c4_race`) and follows the engine's targets from there. A press on a newly picked thermostat before its first poll is given up the same way (E7: that poll's setpoints become `held` with no manual change, and nothing tells a press from the unit's own setpoints); it is counted apart (`unseen_press`).

I6 and I7 pull against each other under slow writes, coarse grids and restarts; the chain (E14) and the start rule (E6) are where revision 2 draws the line, and the `persist_lag` and `restore` worlds measure both errors.

### 4.6 Known side effect (owner told, handoff)

The wall display shows the shifted setpoint and the thermostat's own reading, so it disagrees with Control4 by the offset. A person who sets an absolute value at the wall sets it against that shifted display (T19): the status line reads "wall shows X (offset Y)", the `DEVICE_*_SETPOINT` variables carry the wall's values, and the manual explains it.

### 4.7 Revision 2: the rules and where they come from (D25; proposed)

This table is the index of what revision 2 added and why: each rule names its rows, and §4.1 to §4.5 carry it as exact steps, which win where the two differ. Values are starting values for the study. The rules are what the owner is asked to approve at G1. The "Rows" column names edge-case rows (§11) or findings of the simulation (F1 to F7, M1 and M2, R1 to R8, P1 to P3: [`comfortsim-model.md`](comfortsim-model.md) §8).

| # | Rule | Rows |
|---|---|---|
| E1 | **Limits: round, then move inward.** `want = rgrid(user + applied)`; a `want` beyond a limit becomes the grid point at or inside that limit (`fit`, §4.1). Revision 1 rounds after the clamp, which on a whole-°F grid lands outside a limit the thermostat reports in tenths of a degree C. In auto, when neither delta adjustment fits inside the limits, nothing is sent and "targets do not fit the limits" is reported. The targets themselves are never cut: a limit that later widens lets them through. | T28, T29, K27 |
| E2 | **The grid follows the thermostat.** Each poll's `tempUnits` picks the grid: 0 is whole °F, 1 is a Celsius step (0.5 °C until P15 measures it), each with its own `tol`; the `R` property becomes an override. At the poll that shows a flip, a setpoint within one step of the new grid of its `written` is taken into `written` without a manual change, and the flip itself starts no write. | T26, T23, K26 |
| E3 | **Implausible polls.** A `spaceTemp` outside 0 to 50 °C is absent: it adds no gap sample, and Control4 keeps the last value. Exactly 255 (the placeholder an open-source integration sees after a restart) makes the whole poll a `bad_poll`: the rest of it may be placeholders too. A poll whose setpoints lie outside its own limits, or whose limits are out of order or outside 0 to 50 °C, is not used for step 2 and nothing is sent on it: the engine stays unsynced. | T11, T13 |
| E4 | **Refused and lost writes are bounded.** An empty 2xx or `error: false` is accepted (the poll still confirms). `error: true` is a refusal, not a failure: the thermostat applied nothing, the reason is shown, and sending waits for the back-off ("Too many requests" apart, which is a lost write: the request collided with another). Anything else is `write_failed`. After three lost writes in a row, or one refusal, sending stops whatever the values, the offset is held, the status says so, and one retry follows after 5 minutes, 15 minutes, then every hour (a lock or a utility event that ends is picked up without a click). New targets, a new mode, new limits or a new delta start afresh. | T21, T41 |
| E5 | **Step limits.** One offset write moves `applied` toward `target` by at most `L` (start 100), so the first sample after an outage, a preset's new sensor set or a person walking between rooms cannot step the setpoint by the whole clamp. From below 0 the offset returns to 0 in one write: that only restores what the person asked for. Backup heat is no reason to pace a move (D38). With no fresh sensor the way back to 0 follows the same rules. A property can switch the offset off in emergency heat. | S15, S38, S42, T30, T31 |
| E6 | **A start with doubt.** The state is one table with a schema number and `saved_at`, written when a persisted field changes and hourly, so its age is the time the driver was not running. *Fresh state* (under 6 hours): at the first poll, a setpoint that differs from what was held is "origin unknown", not a manual change, when it is a grid point within the clamp of its target and within one offset step of the persisted offset (or on the way from it up to 0, D38), and both setpoints moved the same way (a write of the driver's moves both; a press at the wall outside auto moves one): the offset is re-read from it, the targets and the override are kept. Anything else is a manual change. The cost: in auto with the targets at the least gap, a press at the wall pushes the other setpoint too, and such a change of up to about 3 °F made around a restart can be read as offset; the `persist_lag` world measures both errors. *Doubtful state* (older, or lost with only the mirror of the targets left, which is saved with the project): the targets are kept when the thermostat's setpoints are within the clamp of them and shifted together, and the offset is rebuilt from the difference; otherwise the thermostat's setpoints become the targets and the status reads "targets taken from the thermostat: check them". A doubtful start never reports a manual change, and offers "Take targets from the thermostat". | K14, K15, K43, K44 |
| E7 | **A new pick starts clean.** Pinning a different MAC resets `written`, `prev`, `pending`, `applied` and `dirty`, keeps the targets and the override, takes the first poll's setpoints as `written` without a manual change, then sends the targets. | T1 |
| E8 | **A fight stops offset writes.** More than four manual changes in an hour, or two driver writes in a row put back within `P` to the values held before them, suspend offset writes: the offset is held (only the fail-safe, with no fresh sensor, still writes it away), and the status reads "another writer is changing the setpoints". A put-back counts against any of the driver's writes of the last `P`, and the count clears only when an offset write has stood for `P`. Changes are still adopted (D10). A click resumes, and so do six hours without a manual change. (One write put back is a person at the wall, not a fight.) | T25, T10, K16 |
| E9 | **The engine's clock is its own.** `now` advances by each tick's real gap, clamped to between 0 and three poll intervals, so a clock set forward or back moves no window. A gap over three intervals is `offline(now)`, then read first. Wall time is used only for `saved_at` and the schedule. The sensors' ages are the one exception: the part of a gap that the clock did not count is added to them (§5.2 `gap`). | K45, K46 |
| E10 | **The targets keep the delta.** In auto the glue keeps `user_cool - user_heat >= delta` on the grid by pushing the other target, and tells Control4 both. A change in the poll that shows a switch into auto, equal to the thermostat's own delta push, is adopted and labelled "moved by the thermostat for auto". | K28, T37 |
| E11 | **A replayed event is not a target.** A scheduled event that the proxy sends again on connect (§6.2) reaches `user_target` only when that occurrence was not applied before; a replay never clears a hold. As built (#90), the occurrence and the last event list are in the driver's persisted data, not the mirror (§6.2 "Replay"); an event that arrives before the preset and event lists waits for them. | K20, K21 |
| E12 | **Removal and return.** When the driver is removed from the project while online and not off, it sends one write of the targets' grid points (`applied = 0`), best effort (controller check C4): the driver waits for that write's answer, at most about 5 seconds, before it stops. The same write is an action, "Return the thermostat to my targets", for cut-over, a factory reset and a controller being retired. | K12, T8 |
| E13 | **Into auto, the mode and the setpoints travel in one write** (simulation finding F1, then measured, §2.1). The thermostat enforces the gap only in auto, refuses a setpoint or a mode change that would break it, and applies nothing. So a change of mode into auto is one write that carries `mode` and both setpoints with the gap kept (E10), never the mode alone, and outside auto the targets may sit closer than the gap. On the wire the gap is kept in every mode all the same: outside auto the setpoint the mode does not use gives way, which costs nothing and leaves a firmware that enforces the gap everywhere nothing to push or refuse. A mode changed by someone else sends the setpoints again for the new mode. A wall press in auto can move both setpoints at once: both differences are the person's change. | F1 |
| E14 | **Values in flight are the driver's own** (F2, F3, F7). While a write is pending, `prev` stays the last confirmed values, and every value sent and not yet confirmed is kept in a short chain. A poll that shows a chain value, or `prev`, is never a manual change; a chain entry leaves when it is confirmed or when a later one is. A write judged lost stays in the chain for one more `G`, where it can be recognised landing late; a change is never measured from it. A write that went out twice (judged lost, sent again) keeps one copy in the chain after its first landing is seen, so the second landing is not taken for a manual change that undoes a person's press, and a late landing sends the wants again (simulation finding Z3, comfortsim-model §8.12). | F2, F3, F7 |
| E15 | **A restart keeps its pacing and its sensors** (F4). `start` sets `last_offset_write = now`. Sensor readings persist with their ages (§5.1 SG13), so the first poll after a restart has an average when the readings are still fresh, and the fail-safe does not write the offset away and back. | F4 |
| E16 | **Control4 wins over a difference found at reconnect** (F6). When `user_target` ran while the engine was not synced, the first poll after it takes the device's setpoints as `written` without adding the difference to the targets, reports "changed while offline", and sends the Control4 targets. The order of a wall press and a Control4 change made while offline cannot be known from a poll; the Control4 change is the one that names absolute targets. | F6 |
| E17 | **`written` is what the thermostat holds** (simulation finding M1). When a poll confirms a write, `written` takes the polled value, in the thermostat's tenths, not the value the driver sent. A later change at the wall is then measured from what the wall showed, and the driver's own rounding never reaches the person's target. | M1 |
| E18 | **The fail-safe writes the offset away whatever its size** (M2). With no fresh sensor, an `applied` other than 0 is written toward 0 at each allowed write (E5 paces it), even when it is under the deadband. The deadband for a whole-°F grid held in tenths is 60, one °F plus the rounding, not 56. | M2 |
| E19 | **What is sent is what the thermostat holds.** The whole-°F grid points are the tenths of a degree C the thermostat stores (78 °F is 2560, not 2556), and every write carries both setpoints, so the device always shows one whole pair the driver knows. A limit in tenths is then met exactly: 90 °F is 3220, the measured cool maximum. A change at the wall moves the target by whole grid steps, so a target that Control4 set between two grid points ends on the whole °F the person pressed to. A change made while the mode is off, or as someone else switches it on, sets the target to the number on the wall instead (D40): that number is an old one, not the running setpoint a person steps from. When Control4 has asked for a mode, the change is a difference again, because the driver's write puts the shifted setpoint on the wall. | M1, T28, F2, P3 |

E13 to E16 come from the simulation core's first clean run ([`comfortsim-model.md`](comfortsim-model.md) §8.1): revision 1 holds in a quiet world and breaks I7, I3 and I6 under write lag, restarts and tight targets. E17 and E18 come from the run on the thermostat as measured (§8.2 there), where the write-lag flaws disappear and E1, E15 and E16 matter most.

## 5. Sensor manager (D7, D16, D17)

- At least eight slots. Per slot: a temperature source, a weight, an optional occupancy source, and a weight in each preset (D33). Last value and age are visible in Composer for every slot.
- Two input routes, chosen per slot: a **binding** (an input connection that consumes a temperature source; `TEMPERATURE_VALUE` is the class the thermostat proxy uses, K2) or a **variable watch** (a property names a device and one of its variables).
- A reading older than `S` leaves the average. With no fresh reading the engine gets no `tavg`, the offset goes to zero, and an event fires (S44).
- Occupancy (D16), chosen per preset: occupied sensors weigh three times as much, or only occupied sensors count, falling back to all when none is occupied. ecobee reports "occupied" for 30 minutes after motion: fine as a weight, too coarse as a trigger.
- **The thermostat as a source** (D33, #98): a Thermostat Weight property, 0 to 10, start 0. Above 0 the thermostat's reading (the last processed poll) joins the average like a fresh slot, with that weight. It is the reference of SG4, SG5 and SG7, so they never drop it; it is never occupied, so the rule "only" leaves it out while some room is occupied. With every room sensor at 0 and the thermostat above 0 the average is the thermostat's reading and the offset is 0: the plain thermostat.
- **Weights per preset** (D33, #98): the weights that count are those of the preset last applied (§6.2), field by field; a field the preset does not have, or no preset applied, means the Composer weight. A slot excluded by the dealer's command (SG17) stays out whatever the preset says. All weights 0 is no fresh sensor. SG10's least number on Auto counts the slots configured less those the preset sets to 0, and the thermostat when weighed, so a preset of one room or of the thermostat alone is not "too few"; Fresh Sensors is the number of sources the last average counted.
- The average is `rmean` over weighted cC values, so it is an integer too. Weights are whole numbers 0 to 10; 0 leaves the slot out; a total fresh weight of 0 is "no fresh sensor", so the division by a zero total is never reached (S34).
- The driver never depends on ecobee: the first sensors are spare SmartSensors read through Control4's ecobee Remote Sensor driver, whose data comes through ecobee's cloud no faster than every 3 minutes. That chain is why `S` and the fail-safe exist. The control path to the thermostat stays local.

### 5.1 Safeguards from the sensor research (D25; proposed)

Starting values, for the study to move. "Offered" means a status, an event or a property: the driver reports and the dealer acts. Nothing here re-points a slot, picks a replacement source or drops a room by itself (S6, S21, S22, S29, S37: forbidden without a click).

| # | Safeguard | Kind | Rows | Start |
|---|---|---|---|---|
| SG1 | Only a finite number is a reading. Anything else (text, empty, "unknown", missing) keeps the slot's previous value and age; the status shows the raw text, cleaned and cut. | automatic | S1, S18 | |
| SG2 | A plausibility range on the converted value; outside it the reading is no reading and the slot shows "implausible" (placeholders such as 0 °C, −500.2 °F and 100 °C leak out of ecobee chains). | automatic | S2, S3, S18, K42 | 5.00 to 45.00 °C, a property |
| SG3 | The scale is stated, never guessed: a binding reads the Celsius key by name, else converts the Fahrenheit key; a variable watch has a per-slot scale (°C, °F, tenths of °F). A slot implausible in its scale and plausible in the other shows "wrong scale?". The status shows the watched variable's name beside its value. | automatic; the scale is offered | S3, S4, S6, K40 | per slot |
| SG4 | A reading far from the thermostat's own last reading is left out while it lasts (not judged while the thermostat is offline). | automatic | S4, S5 | 1000 |
| SG5 | A reading far from the median of the other fresh slots is flagged "outlier" (direct sun). Leaving it out is a property, off. | offered | S5, S26 | 400 |
| SG6 | Two ages per slot: since the last report and since the last change. Freshness uses the source's own liveness where it has one and the report age; a room that is simply steady is not stale. At age `S/2` a bound source is asked for its value once; an answer refreshes the age. A watched variable is read again then, and a value read, the same one included, refreshes it too: the ecobee remote sensor writes its variable only on a change and has no temperature output binding and no liveness variable (measured, #101), so a steady room would otherwise go stale; a source frozen behind its variable is SG7's to find. | automatic | S8, S9, S20, S23, K39 | `S` 1800 s |
| SG7 | A stuck detector: no change for a long time while the thermostat or another fresh sensor moved. The slot shows "stuck?" and an event fires. Leaving it out is a property, off, until the first real data. | offered | S9, S10, S17 | 6 h, 100 |
| SG8 | A stale slot rejoins after two reports some time apart; slot events are limited to one of each kind per slot per hour; "no fresh sensors" repeats daily while it lasts, with since when. | automatic | S12, S16, S18, S25 | 2 reports, 180 s |
| SG9 | The step limit of §4.7 E5. | automatic | S15, S38, S42 | 100 |
| SG10 | A least number of fresh sensors; below it the target is 0 and an event fires, so one remaining sensor does not steer alone. | offered | S35 | 2 with three or more slots configured, else 1 |
| SG11 | Whole-number weights, 0 leaves the slot out, a zero total is no fresh sensor; a non-finite value never reaches the engine. | automatic | S34 | 0 to 10 |
| SG12 | Source identity: this driver's own device is refused as a source (a loop); the same source in a second slot shows "duplicate of slot N" and is ignored; a source that is another thermostat's proxy gets a warning. | automatic; the warning is offered | S33, S36, K31 | |
| SG13 | Sensor state persists (value, report time, change time). After a restart a value equal to the persisted one keeps its ages; a different one is fresh now. | automatic | S13, K13, K40 | |
| SG14 | Binding messages: "unavailable" is stale at once; a last-known value is shown and not counted until it changes; ages come from the driver's clock, and a negative age is unknown. One ask for the value after a binding is made; silence is not an error. | automatic | S14, S23, K38 | |
| SG15 | Sources are re-checked at load and hourly and re-registered; a missing device or variable is "source missing", stale at once, with an event; an unbind empties the slot; "Clear slot" is an action. | automatic; never a replacement | S6, S21, S22, K41 | 1 h |
| SG16 | Occupancy: a change counts after it has held; occupancy older than `S` is unoccupied; "only occupied" means occupied among fresh slots, falling back to all fresh slots; flags for "occupied continuously" and "never occupied", and a per-slot "ignore occupancy". | automatic; the flags are offered | S39 to S43 | 600 s, 24 h, 7 d |
| SG17 | The offset at the clamp for a long time names the slot that contributes most (a room the equipment cannot reach, a biased sensor). Leaving that slot out is the dealer's click. | offered | S29, S26, S31 | 2 h |
| SG18 | Per-slot calibration set by a person after a side-by-side test, and the share of the last 7 days spent at the clamp in the status. | offered | S31, S24 | 0, ±300 |
| SG19 | Slot diagnostics, reported and never acted on: the report interval tripling (a dying battery), a lasting level shift against the median (a moved sensor), 24 hours stale ("check the source"), changes that follow the equipment's state (a sensor by a register). | offered | S17, S19, S20, S21, S27 | 200 for a day |

Left to the study before any rule: slow cloud readings beside a fresh thermostat reading (S11, sweep `sensor_lag`) and a clamp per direction or per mode (S30). Left to the setup guide: on the downstairs ecobee, humidity adjustment off and the spare sensors out of every comfort setting, once the Composer check shows what that does to their reports (S24); a room that gains its own equipment is excluded by the dealer (S37). The thermostat's own reading being the unrepresentative one is the case the driver exists for (S32). Nothing is done for an open window or an exterior wall (S28) or for a coarse source (S7) beyond the rules above.

### 5.2 Exact semantics (D25; proposed)

What the simulation and the Lua share, in the units and on the clock of §4.1. The other safeguards of §5.1 (scale, identity, binding messages, the hourly re-check, the diagnostics) are Lua tests: the simulation works on values already parsed.

**Configuration** (starting values): `S` 1800 s; the range 500 to 4500 (SG2); `Dg` 1000 (SG4); `Do` 400 with its exclusion off (SG5); the stuck time `Ts` 21600 s and movement `Ds` 100 with its exclusion off (SG7); rejoin after two reports 180 s apart (SG8); `Nmin` 2 when three or more slots are configured, else 1 (SG10); the occupancy hold 600 s (SG16). Per slot: a weight 0 to 10; the thermostat's weight 0 to 10; per preset, a weight per source (D33). The occupancy rule, one of none, triple, only.

**Slot state**, persisted (SG13): `value`, `t_report` (the last accepted report), `t_change` (the last report that changed the value), `occ` with `t_occ` (its last report) and `occ_since` (since when it has its value), `occ_eff` (the occupancy that counts), and the lowest and highest thermostat reading since `t_change` (without them a restart would let a stuck sensor back into the average until the thermostat had moved again). Not persisted: `stale`, `rejoin_at`, `asked` and the flags, which the first `tick` sets again.

**report(now, slot, x)**: a value from a binding, a variable watch, or the answer to an ask.

1. `x` is not a finite number: nothing changes (SG1).
2. `x` is outside the range: nothing changes; the slot is flagged "implausible" (SG2).
3. Otherwise: if `x` is not `value`, then `t_change = now` and the thermostat's lowest and highest start again. `value = x`; `t_report = now`; `asked = false`.
4. If the slot is `stale` (SG8): with no `rejoin_at`, `rejoin_at = now + 180` and the source is asked again then; at or after `rejoin_at`, `stale = false` and `rejoin_at` is cleared.

**occupancy(now, slot, o)**: `t_occ = now`; if `o` is not `occ`: `occ = o`, `occ_since = now`.

**unavailable(now, slot)** (SG14): `stale = true` at once; `rejoin_at` is cleared; event "slot stale" when the slot was not stale already.

**tick(now)**, every poll interval, before `average`, per slot with a `value`:

- `now - t_report > S`: `stale = true`, `rejoin_at` cleared, event "slot stale" when the slot was not stale already.
- Otherwise, when `now - t_report >= S / 2` and not `asked`: the source is asked for its value once, `asked = true` (SG6). An answer is a report: a steady room stays fresh, and so does a dead sensor behind a source that still answers with its last value, which is what SG7 is for.
- `occ_eff` becomes `occ` once `now - occ_since >= 600`: a change either way counts after it has held (SG16).
- The thermostat's lowest and highest take in its reading when one is present: the reading of the last processed poll, and none from a start, an `offline` or a `bad_poll` until a poll is processed. The slot is flagged "stuck?" when `now - t_change >= Ts` and highest less lowest is at least `Ds` (SG7).

**average(now, preset, tstat)** gives `tavg` or nothing, before every poll of §4.4:

1. *Counted*: slots with a weight above 0 (the preset's weight for the slot when it has one, else the slot's; 0 when excluded), a `value`, and not `stale`. The thermostat counts as one more source when its weight (the preset's, else the property) is above 0 and `tstat` is present; steps 2 and 3 never drop it, and in step 5 it is never occupied (D33).
2. *Gross deviation* (SG4): when `tstat` is present, a slot with `abs(value - tstat) > Dg` leaves.
3. *Exclusions that are switched on*: a slot flagged "stuck?" leaves (SG7). A slot with `abs(value - med) > Do` leaves, where `med` is the median of the other slots still counted, `rmean(a[(n - 1) // 2] + a[n // 2], 2)` over their sorted values, and at least two others are counted (SG5). Every slot is tested against the same set, the slots left after step 2 and the stuck exclusion; the outliers then leave together. With the exclusion off the flag is "outlier" and nothing leaves.
4. *Least number* (SG10): fewer than `Nmin` slots left: nothing, and the event "too few sensors".
5. *Occupancy* (SG16): a slot is **occupied** when `occ_eff` is true and `now - t_occ <= S`. Rule "triple": an occupied slot's weight counts three times. Rule "only": the occupied slots alone, or all that are left when none is occupied.
6. `tavg = rmean(sum of weight * value, sum of weights)`. A total weight of 0 is nothing (SG11).

**Events.** The manager hands the driver a list: per slot "slot stale" (by age or by `unavailable`), "slot recovered" (rule 4 of a report ends `stale`), and "implausible", "stuck?" and "outlier" when the flag rises, each limited to one of its kind per slot per hour (SG8); and "too few sensors" (step 4 of `average`) when it begins, at most once an hour, and once a day while it lasts, with the count and since when. A slot without configuration holds no state: its messages are dropped, and a saved state gives it nothing back. Control4's "no fresh sensors" event follows the engine's report of that name (§4.4); "too few sensors" is the reason the status shows.

**gap(now, lost)** [E9]: a tick came after a real gap above three poll intervals, of which the engine's clock counted three; `lost` is the rest. Every slot's `t_report`, `t_change`, `t_occ` and `occ_since` move back by `lost`. A report or an occupancy message processed from then until the next tick is recorded as of `now - lost`: it may have waited through the gap, and nothing in it says when it was sent. At that next tick every source is asked once, and the answers count as they come. The engine's own windows do not move with a gap; a sensor's age must, or a reading hours old after a stall would count as fresh. A clock set forward looks the same to this rule and costs little: the slots go stale and the answers bring them back.

**start(now, persisted, age)** (SG13, E15): the slots are restored; the state is saved with the engine's clock, and each of `t_report`, `t_change`, `t_occ` and `occ_since` becomes `now - age - (how old it was at the save)`, where `age` is the wall clock's time the state is old. An unknown or negative `age` makes every slot `stale`. As after a gap, a report or an occupancy message processed from the start until the first tick may have waited while the driver was down: it is recorded as of `now - age`, and with an unknown `age` as older than `S` (with nothing persisted, a new install, as of `now`). Every source is asked once at that first tick; an answer equal to the persisted value keeps `t_change`, by rule 3.

## 6. Control4 surface (D8)

The proxy facts are read from Snap One's thermostat proxy guide in the local reference tree ([`edge-cases-control4.md`](edge-cases-control4.md), "K1 to K4 settled"). What the guide does not say outright carries the controller check that settles it (C1 to C13, #16). The guide is newer than the owner's OS; C7 checks that it holds there.

| Navigator item | Source |
|---|---|
| Current temperature | the average while a sensor is fresh, else the thermostat's reading; a property can force the thermostat's reading. Sent only when the shown value changes (K30) |
| Heat and cool setpoints | the person's targets, never the shifted setpoints (I9); "limited to X" when a limit cuts what is sent (T29). Before the engine has targets (a new install before its first poll) none is shown and a change is refused |
| HVAC mode, state, humidity | `mode`, `state` mapped, `spaceHum` |
| Preset and hold | the active preset; a manual override shows as a hold (§6.2) |
| Offline | a dash for the temperature and no controls, after three failed polls (K33) |

### 6.1 The first house install (D26)

- **Proxy**: `thermostatV2` on binding 5001, class `THERMOSTAT` (K1). The room connection 7000 "Room Selection" (type 7, provider, on the proxy binding, classes TEMPERATURE and TEMPERATURE_CONTROL) lets a room pick it as its thermostat; the proxy does not add it by itself (seen on the test device, #112). The guide never writes the proxy's name; it rests on two indirect sources, so C1 confirms it.
- **A device added without its proxy can never gain one** by an update: the fix is delete and re-add, which loses its programming (K7). So the skeleton and every check build use a throwaway file name and never enter the house project under the release file name, and `deploy/house.yaml` names no release until G2.
- **Fixed at the first install** (a change needs a controller reboot; K8): connection status; the remote-sensor capability (K34: mapped to averaging on or off only if C8 shows a usable toggle); the lists of states and fan states; no legacy schedule; no scale change from Control4's own control (K26: the proxy's `CAN_CHANGE_SCALE` stays false; Navigator's scale is the Extras' choice, D36); two setpoints, not one (K29); the first limits and resolutions; eight temperature input bindings (proposed ids 101 to 108; K38); every variable, with a fixed id, created in `OnDriverInit` and checked against a manifest in CI (K48). The `jit` attribute is never changed after 1.0 (K11).
- **States and fan**: Daikin's eight states are mapped once. Overcool for dehumidification shows as Dehumidify, which the proxy declares (T32, #92); with the mode off the state is Off (#92); the waiting states show idle, never a fault, with "waiting" as the message when nothing more pressing is shown (T33, #92); a `state` outside 1 to 8, 0 included, is "unknown", logged once, and never mapped to idle or off (T35, P11). Fan auto, on and circulate map to 0, 1 and 2 and are sent only when Control4 asks; a fourth choice is the driver's own three-hour run (D37, below). The fan running (`FAN_STATE_CHANGED`) is On when `fanState` is 1 or `state` calls for heat, cool, aux heat or the fan (1 to 4, 8), and Off with the mode off unless `fanState` says it runs: on the owner's Fit `fanState` read 0 while it called for heat, so it cannot stand alone (T36 revisited, #92). The heat pump flag (`HEAT_PUMP_MODE`) is on when the mode list offers emergency heat, which only a heat pump with backup heat does (#92).
- **Sent at run time**, at late init and whenever the proxy asks, every send idempotent (K9, K13): presets and preset scheduling (switched on at G4 without a reboot; K19, C2), the preset field template, humidity (on when the first poll carries `spaceHum`, never off again; K32), the limits (run-time limits are whole numbers: whole °F, Celsius rounded inward; K27), the resolutions (1 °F and 0.5 °C until P3), the deadbands rounded up from `setpointDelta` (K28), the mode list from `availableModes` (K29, T29). A mode Control4 asks for that the thermostat does not list is refused locally. Extras are not declared in v1 and can be added later without a reboot (K35).
- **One code path for OS 3.x and 4.x**: presets by name, an id used only when present, no capability newer than the minimum OS (K17). OS 3.4.2 sends `SET_PRESETS` with no `preset_id` at all, only names and fields (measured, #83).
- **As declared (#58)**, each until its controller check says otherwise: the remote-sensor capability is on (C8 decides whether Navigator's toggle is usable; the cost of a wrong guess is a toggle that does nothing, where leaving it off could not be undone); the states are Off, Heat, Cool, Aux Heat, Fan, Idle, Dehumidify and Unknown, all of them sent (#92); emergency heat is the mode "Emergency", the guide's name (C10); the first limits are the measured ones of §2.1, heat 50 to 86 °F and cool 54 to 90 °F; Control4 does not step the setpoints itself. The variables are created in the order of §6.3 and take the ids 1001 to 1008 from that order, which is the only thing that fixes them: the list is appended to, never reordered. Events keep their ids the same way. Two things only a controller shows: what creating a variable answers at a restart or an update, and how a watch on a variable that does not exist fails (#16).
- **Rooms, in Extras** (D34, #108): `HAS_EXTRAS` true, then one `EXTRAS_SETUP_CHANGED` with a section "Rooms" of `text` objects (ids `room_avg`, `room_1` to `room_8`, `room_t`; labels "Average", the source's device name, "Thermostat"), sent again only when the sources change (a new setup redraws the page while a person uses it), and `EXTRAS_STATE_CHANGED` with their values after every setup, when one changes, and at every poll even when none did (#135): Control4's guide has an app ask for the Extras only when it starts and then listen, so an app that missed a state, in the background or on a dropped connection, would show old values until the next change or a restart of the app. The XML is the layout open-source drivers use (`<extras_setup><extra><section label><object type id label value/></section></extra></extras_setup>`, `<extras_state><extra><object id value/></extra></extras_state>`); the guide names it without defining it. Seen in the iOS app on the test device (OS 3.4.2): the Extras page shows the Rooms section with its lines (#108). A value is the reading in tenths in the proxy's scale, then the reason when the source is not in the last average: "excluded", "not in <preset>" (the preset weighs it 0), "weight 0", "no recent reading", "stuck?", "outlier", "implausible", "far from the thermostat", "not occupied" (rule Only), or for the thermostat "not in the average"; the average with none is "none: the thermostat runs on its own reading". A second section, "Setpoints" (#114), follows once a poll is in: `sp_offset` "Offset" (the applied offset as a signed difference in the proxy's scale, "none" at zero), `sp_heat` "Thermostat heat" and `sp_cool` "Thermostat cool" (the setpoints the last poll read from the thermostat, the targets plus the offset). A third section, "Display" (D36, #116), holds one `list` object, `units` "Units", with the items Fahrenheit and Celsius, `minselections` and `maxselections` 1, and `command="DK_SET_UNITS"`: the app sends that command with the chosen item (as `value`, or under the id), the layout open-source drivers use. The sections go in one `<extra>`; the setup goes again when any section's rows change.

### 6.2 Presets, schedule and hold (G4)

- **Who runs the schedule** (K3): Director's preset scheduler decides when; the driver receives the event, applies that preset's targets and confirms it. The driver stores nothing per preset: targets, sensor set and occupancy behaviour live in the preset's own fields (K22, K24).
- **Replay** (K20, §4.7 E11): the proxy sends the event in force again every time the driver reports itself connected, and at Director start. Applied blindly, that erases a held wall change after any reconnect. So the driver persists the last occurrence it applied (preset, the event's day and time, the date) and keeps the last event list: the same occurrence is confirmed without touching a target; a new one, one missed while Director was down included, is applied. C5 checks the replay on the owner's OS. As built (#90): `SET_EVENT` names only the preset, so the occurrence is the latest event of that preset in the `SET_EVENTS` list at or before the controller's local time (an event sent up to two minutes early counts as its own minute), written `<preset>|YYYY-MM-DD HH:MM`; with no such event, the day stands for it. It is saved with the driver's own persisted data (not the read-only mirror), applied or recorded, and so is the last event list; an event that arrives before the preset list or the event list waits for both. The date comes from calendar days, so a DST change does not move it.
- **Connected** is reported only on a real change: false from load until the first good poll (K10), false after three failed polls, true after one good poll (K33).
- **Hold** (K21): Off, Until Next, Permanent. A wall change, a Navigator setpoint or a preset run by hand sets the default hold, a property that starts at Until Next (D31). The next scheduled event ends Until Next and is applied; under Permanent it is recorded and not applied. Hold off clears the override and applies the event in force. As built (#90): the default hold is set only when no hold is on; a change outside Control4 is the core's manual override turning on; the override cleared by its command (programming) turns the hold off without applying an event; a scheduled event, and hold off, apply the preset's targets with the override cleared; hold off with no event in force clears the override and keeps the targets. The hold is saved across a reload, with the moment it was set: only an occurrence at or after that moment ends Until Next, so the event Director sends when the schedule is edited does not. Measured on OS 3.4.2 (#90): Director sends `SET_EVENT` on the minute when the event in force changes, and at once after an edit that changes which event is in force (an edit that does not sends `SET_EVENTS` alone); with a single weekly event it never sends one at the event's time, since the event in force does not change.
- **A preset's sensor weights** (D33, #98; replaces the sensor sets of K23): one list field per source in use, items 0 to 10 (the Control4 app shows a driver's own list field with a tick box and shows no custom number field: measured on the iOS app, OS 3.4.2, #98; C6 settled), with a tick box; left unticked, the preset has no such field: `weight_t` for the thermostat, always, and `weight_1` to `weight_8` for each slot with a source and a Weight other than Not Used. The ids are fixed for good; the label is the source's device name, else "Slot N", with " weight", and "Thermostat weight". The weights that count are those of the preset last applied (run by hand, by the schedule, or by hold off), kept across a reload (with none saved yet, the preset shown as active stands for it), read from its fields as they are now: an edit counts at once, under a hold too (weights move no target), a rename is followed, and a deletion leaves the Composer weights. A field the preset does not have means that source's Composer weight. D16's occupancy behaviour stays the Occupancy Rule property for now.
- **Presets edited** (K22): the active preset edited applies its new targets at once, under any hold, and the hold stays as it is: while it is shown its targets are its own, since a change by hand would have cleared it (owner, 2026-12-21, #110; before, nothing applied under a hold, and a preset picked in the app always sets one); renamed, the new name is shown; deleted, no preset is shown and the targets stay.
- **The active preset** (#88): shown while the targets Navigator shows are that preset's. A target moved at the wall, in Navigator or by programming clears it, and coming back to the same numbers by hand does not bring it back. A preset the core refuses (no poll yet) is not shown. The name is kept across a reload and judged again once the list and the targets are in. Until hold is built, a preset run by hand sets no hold.
- **The field template** (#88, #98): heat and cool, then the weight fields above, with heat and cool in the proxy's scale only, between the thermostat's limits on that scale, at the setpoint resolution, with the guide's field ids, so Navigator shows them as its targets. It is sent after the capabilities, and again when the scale, the limits or the sources in use change.
- **Scales** (K24, K25, K26, D36): the proxy's scale is the Extras' Units choice when one is made (kept as `proxy.scale`, F or C), else the polled `tempUnits`; values are read in the proxy's scale and converted to cC (whole °F there and back is exact); the integer setpoint notification is never used, because it loses half degrees.
- **Offered once, never at every start**: the Composer action "Create Home, Away and Sleep Presets" (K10, #88), with the starting targets of D32: Home 69 / 77 °F, Away 64 / 80 °F, Sleep 66 / 76 °F (heat / cool). A preset already there by that name is left as it is. A driver may add presets to its own proxy: on OS 3.4.2 `PRESET_ADD` with `NAME` and `PRESET_FIELDS`, sent by `C4:SendToDevice` to the driver's own proxy device, adds the preset, answers with `SET_PRESETS` at once, fills in the Celsius fields itself, ignores a name already there, and keeps the preset across a driver reload; `PRESET_DELETE` removes it (measured, #83).

### 6.3 Properties, variables, events, commands

- Properties: connection (Found Thermostats, address, port, poll interval; §3.1), sensor slots ("Slot N …", parsed by pattern into one table, no handler per property; K47), control (§4.2, §4.7, §5.1), Default Hold (Until Next or Permanent; §6.2, D31), the targets mirrored read-only (§4.7 E6), read-only status (model, firmware, API version, online, thermostat reading, average, offset, device setpoints as "wall shows X (offset Y)", last write, fresh sensor count, each slot's value, ages and flags), debug.
- Variables: `AVERAGE_TEMPERATURE`, `THERMOSTAT_TEMPERATURE`, `CURRENT_OFFSET`, `DEVICE_HEAT_SETPOINT`, `DEVICE_COOL_SETPOINT`, `FRESH_SENSOR_COUNT`, `MANUAL_OVERRIDE`, and the pinned MAC (DF7). Temperatures and the offset are numbers in the thermostat's display scale (°F in a Fahrenheit house), one decimal; the count is a whole number, the override a boolean, the MAC twelve hex digits. Programming compares these numbers, so the units stay as first shipped (#59).
- Events: manual override started and cleared ("changed outside Control4", not "at the wall"; T18); sensor went stale and recovered; no fresh sensors; offset reached its clamp; thermostat offline and online; changed while offline; identity in doubt; another writer; not accepting writes; started from old state; same thermostat as another device; sensor source missing; firmware or API version changed; settings changed at the thermostat.
- Commands (D35, #118; `dk/surface.lua` PROGRAMMING and ACTIONS). Programming: Use Room Average, Use Thermostat Reading, Leave Out Room and Count Room (each with Room, a `DEVICE_SELECTOR` of the ecobee sensor driver; the driver finds the slot that sensor has, and a sensor that is not one of the Room Sensors changes nothing), Clear Manual Override, Return To My Targets, Take Targets From Thermostat, Take Over, Resume Offset Writes, Accept API Version. Composer actions: Create Home, Away and Sleep Presets, and those that Status may ask for: Return To My Targets, Take Targets From Thermostat, Take Over, Resume Offset Writes, Accept API Version. Poll Now and Clear Slot (by slot number) are in development builds only. The core keeps its own names (Averaging On and Off, Exclude and Include Sensor with Slot).
- Names: the names of the properties, variables, events and commands are one table, `NAMES` in `dk/app_status.lua`, which `driver.xml` matches. Control values are typed in hundredths of °C and in seconds for now; whether Composer should take °F is for the design review.
- Fan (#70): a fan change made in Control4 is a person's act and is written as it is, the `fan` key alone (§2.1: the keys left out keep their values), with no setpoint and no mode beside it. It waits and is spaced as every write is (the settle time, the gap between writes, a poll after it), goes after an engine write that is due at the same time, and several quick changes become one write, the last. What stops a write stops it too (§7, DF9): the thermostat offline, its identity in doubt, a new thermostat before its first poll. The engine neither sends nor reads the fan, and a fan change is no manual change of the targets. Navigator is told the picked fan as soon as the change is accepted for writing, ahead of the write (#73, the owner's decision 2026-12-20: a pick must not look ignored for the 5 s the write and its poll take). The pick stays shown until the first poll after the thermostat's answer, and that poll's fan is then shown, changed or not, so a thermostat that answered and kept its fan puts Navigator back. A change that cannot be written, or that the thermostat refuses, is logged and Navigator is told the thermostat's fan again at once.
- **The three-hour fan run** (D37, #142; `dk/fan.lua`): the choice Clean 3 Hours writes `fan` 1 and remembers the fan to go back to: the thermostat's at that moment, or a pick still on its way. While it runs and the polls show `fan` 1, Navigator is told Clean 3 Hours. After 10800 s the remembered fan is written, again every 60 s until a poll shows a fan other than 1; when it was 1 already, nothing is written. Another fan choice ends the run, and so does a poll with another fan (a change at the wall), after which nothing is written; On chosen at the wall during a run looks the same as the run and cannot be told apart. Picked again, it starts its three hours again and keeps the first fan to go back to. A start the thermostat refuses is no run; one that fails in any other way may have landed, so it counts as a run when a poll shows `fan` 1 within 120 s. The run is persisted, its end in wall-clock time, and goes on after a restart for what is left, never longer than was left at the last save; time without the driver counts, and a run past its end is ended at the first poll. A different thermostat drops it. Removing the driver during a run leaves the fan On. The choice is added to the fan list at run time (`ALLOWED_FAN_MODES_CHANGED`); the list in `driver.xml` keeps the three Daikin has, so an update needs no controller reboot (K8).
- Modes: off (the driver writes nothing), heat, cool, auto and emergency heat pass through; fan and dry do not exist on this equipment and are offered only if `availableModes` lists them. Navigator is told a picked mode at once (#75, the owner's fan decision of #73 applied to the mode): while the engine holds a requested mode that no poll has shown (§4.3 `req_mode`), that mode is shown in place of the polled one, and a change that fails (`mode_change_failed`: refused, or lost three times) puts Navigator back on the thermostat's mode. The variables and the properties keep the polled mode. Every Control4 path to a target, legacy commands included, goes through `user_target` (K36). A target that arrives on the Fahrenheit scale is rounded to the nearest whole degree first, whatever decimals Control4 sends (D30: the person's targets are whole °F); on the Celsius scale it is put on the 0.5 °C grid.
- The log (#63): errors, warnings and the rare events (a write, a change followed from the wall, online and offline, discovery) are printed whatever Debug Mode says. Debug Mode On adds what the driver saw: one line for a poll with the fields that changed since the last such line (none for a poll that changed nothing), one line per sensor report, and the commands and property changes that arrive. Every write line carries the average and the thermostat's reading it was decided on. No line is printed per poll in a house where nothing changes.
- Sensor slots: a slot's source is the temperature input bound to it, or a variable of another device typed as that device's id and the variable's id ("Slot N Device", "Slot N Variable"); a device selector waits for what the ecobee driver exposes (K5, #4).
- **The Properties page (D35, #100; `dk/setup.lua`).** Release builds show Status, Driver Version, Thermostat (Found Thermostats, Address), Rooms (Room Sensors, Count the Thermostat, Occupied Rooms, and a read-only "Room Sensor N" line per sensor in use: its name, reading and age), Comfort (Default Hold) and Advanced (Advanced Settings, Debug Mode). Every other property keeps its value and shows with Advanced Settings Shown (`C4:SetPropertyAttribs`, after late init; it hides headings too, C14). Dev builds show everything; there `Dev Page` shows the release's page until the next reload (#118). **Room Sensors** is a `DEVICE_SELECTOR` (multiselect) of `control4_thermostat_ecobee_sensor.c4z`. It hands Lua each sensor's proxy, and the driver steps to the sensor driver through the proxy's binding 5001 (C14). Each sensor ticked takes a free slot and keeps it while ticked, so a preset's weight for it stays with it (D33). Only slots the picker filled are cleared when unticked; a slot set by hand or bound stays. The driver writes Scale Fahrenheit (whole °F on the sensor measured), Occupancy Variable, Variable (TEMPERATURE and OCCUPANCY by name), Device, then Weight 1. **Count the Thermostat** No/Yes and Thermostat Weight are one setting: No is 0; Yes keeps a weight above 0, else 1. **Occupied Rooms** "Count the same", "Count more" or "Only occupied rooms" are the rules None, Triple and Only (§5). **Status** when all is well: "Running on the average of N readings: T", or "Running on the thermostat's own reading: T".

Still to verify:

| # | Check |
|---|---|
| K1 to K4 | Answered from the guide (above). Left for the controller: C1 (the proxy name), C2, C5, C6, C7. |
| K5 | What Control4's ecobee Remote Sensor driver exposes to another driver: Connections and Programming variables of one sensor in Composer (Q3, #4, C9). No public documentation was found. If neither route works, stop and bring the owner the alternatives. |
| K6 | Siri through Home Connect and Homebridge reads the temperature and sets the target (after G2; C13). Neither guide mentions the bridges, and how a bridge maps auto's two setpoints to one target is unknown (K37). |

## 7. Failure handling

- **Thermostat unreachable** (T12, K33): report offline to Control4 and stop writing. On reconnect, read first and then resume (§4.4 offline, I4). Offline is three polls in a row that nothing answered, or that something other than the thermostat's JSON answered. An answer the driver cannot use (an error, a missing key, an implausible poll) is a `bad_poll` from a thermostat that is reachable. A write still waiting when the thermostat goes offline is dropped and counts as failed.
- **Driver restart** (K13): restore from persisted state (§4.4 start, I10; §4.7 E6 for state that may be behind the thermostat or weeks old). An update in place judges a write in flight by the next poll (K11).
- **Thermostat restart, house power cut** (T11, T13): placeholder readings are not readings (§4.7 E3).
- **A write that fails, is refused or is lost**: nothing is assumed; the next poll decides (§4.4 write_failed). Re-sends are bounded and a refusal is not repeated (§4.7 E4).
- **Pacing** (T24): one request in flight; at least 1 s between requests and 3 s between writes; "poll now" folds into the next slot; target changes within 2 s become one write; a slow thermostat gets back-off, not retries.
- **Another writer** (T18, T22; the Daikin app, a voice assistant, the stock driver, another local client): indistinguishable from the wall, so it is a manual change (D10), reported as "changed outside Control4". What stays enabled is the owner's call (Q9).
- **The thermostat's own features** (T15, T16, T17, T38): detected and reported, never fought. A change of both setpoints at once, not following a driver write and near a quarter hour, is tagged "looks like the thermostat's schedule"; twice at the same time of day raises "the thermostat's schedule seems on". A jump of both setpoints to a pair seen before is tagged "thermostat Away?". The change is still adopted. The schedule off is a requirement (D4), and the manual's setup says so. The driver cannot switch it off (D27): it tags and reports, and the event tells the dealer where the setting is. The manual also says to turn Away and geofencing off at the thermostat and to use Control4's sensors in place of Daikin's remote sensors; demand response is the owner's choice. P19 records what is fitted, and a step of more than 1 °C in `spaceTemp` between polls is logged.
- **A writer that fights** (T25, T10): §4.7 E8.
- **Factory reset, or any change while offline** (T8): a change seen at the first poll after more than 10 minutes offline is reported "changed while offline". Restoring is one click ("Return the thermostat to my targets"), never automatic (D10).
- **Settings changed at the thermostat** (T23, T26, T27): a change of `tempUnits` or `setpointDelta` is logged as its own event; the grid follows (§4.7 E2); the driver never writes `/settings` (D21).
- **Driver removed** (K12): §4.7 E12.
- **The stock cloud driver until cut-over** (T20, K18): a cut-over checklist at G5: its programming and scheduled presets moved off it, no schedule command used on it, a distinct name (Q10). Nothing automatic.
- **Not handled**: defrost, equipment faults and lockouts (T34) and the thermostat's own clock (T39). The manual points to the wall and the app.

## 8. Simulation (D13)

`comfortsim`, in `~/projects/gpu-toolkit`, is specified in [`comfortsim-model.md`](comfortsim-model.md). It is built before the Lua and has two jobs:

1. **Invariants.** Millions of timelines of §4 against a modelled thermostat, house, sensors, cloud, person and network; I1 to I14 judged against an independent reference model; mutations prove each invariant can fail. When the Lua engine exists (after G1), the same traces are replayed through it in CI and must match event for event.
2. **Design study.** How clamp, window, deadband, pacing, grid and poll interval trade comfort against writes and compressor starts on an inverter system, across the range of answers the probe may give. Its tables go to the design review. The thermal model is a model: its numbers rank options, they do not predict the house.

The edge-case rows that involve timing or a race are worlds, counters and mutations of the model ([`comfortsim-model.md`](comfortsim-model.md) §9, #15); §11 says for each row whether it is simulated, tested another way, or cannot be.

Rule from the sibling drivers: the simulation follows the driver. A pull request that changes §4 or the engine changes the model, the port and the fixture with it.

## 9. Shared rules, as they apply here

- **Polling** (minimize polling, state each cadence's reason): the API documents no push, so state is polled. 30 s is the cadence of the open-source integration that runs on this pairing; the extra poll after a write confirms it. P8 may slow it.
- **No internet reliance**: discovery is mDNS on the LAN (§3.1) and control is local HTTP. Sensor readings may arrive through a vendor cloud by way of another driver; the fail-safe covers its loss. No cloud fallback for control is built unless the no-go of §1 is reached and the owner chooses it.
- **Control4 is the source of truth** for periods (D4). The Local API exposes no schedule, so the thermostat's own schedule must be off: a requirement of the driver (D4), and off on the owner's unit (§2.1). §7 says how the driver notices it coming back.
- **No one-off tooling in the driver**: house facts come from the probe and VM tools.
- **Security**: the API has no authentication; anything on the thermostat's network can control it. The VLAN is the owner's call, and the manual recommends a rule that lets only the controller and the owner's tools reach the thermostat's port (T40); the driver parses every answer defensively.

## 10. Open questions for the owner

| # | Question | Needed before |
|---|---|---|
| Q3 | What does the ecobee Remote Sensor driver expose (K5)? | G1 |
| Q4 | Do the sensors reach the downstairs ecobee from the upstairs rooms? | G3 |
| Q5 | Does motion upstairs disturb the downstairs ecobee's Smart Home/Away? | G3 |
| Q6 | Does offset control behave on the inverter system (hunting; a clamp too small when the attic runs hot)? | G4; the study of §8 gives a first answer, the v0.2 logs the real one |
| Q7 | Can a preset carry a sensor set? By the guide, yes, as one of up to four named sets (§6.2); C6 checks the screens | G4 |
| Q8 | Composer and OS targets (assumed: those of the Hue driver) | G1 |
| Q9 | What else may write to the thermostat (Daikin app, its schedule, Away and geofencing, demand response, voice, the stock driver)? P19 is the inventory | G3 |
| Q10 | The driver's name in Composer: answered, D22. Whether it gets a brand of its own stays open | G2 |
| Q11 | The default hold after a change at the wall or in Navigator: answered, D31 (Until Next) | G4 |
| Q12 | The proposed decisions of §11 (D25), above all the starting values and which offered exclusions start on | G1 |

(Q1 of the handoff is answered in §2.1: the Local API is on. Q2 is the probe, §2.)

Backlog, not scheduled: outdoor temperature and humidity from another source; Aqara and other sensor sources; an extras page in Navigator. A dedicated attic mini-split is under consideration, so sensor participation must stay easy to change.

## 11. Edge-case register (D24, D25)

Every row of the three research documents, what it is decided as, and the section that carries the decision. **A** automatic, **O** offered (a property, an action, a status or an event the dealer acts on), **F** forbidden without a click. All of it is proposed until the owner approves it at G1. The row's evidence, risk and sources are in its document. Where the documents number an invariant or name a mutation differently, §4.7 and [`comfortsim-model.md`](comfortsim-model.md) §9 hold: the sensor document's I11, I12 and I13 are I12, I13 and I14 here, both documents' `no_plausibility` is split in two, and the one plausibility range for a sensor is 5 to 45 °C.

How each row is tested: the engine rows by comfortsim ([`comfortsim-model.md`](comfortsim-model.md) §9); discovery rows T1 to T9 and T14 by the discovery module's fixture tests; parsing and scale rows by Lua tests with fuzz vectors; proxy rows by Lua specs against the fake runtime and by the controller checks of #16. T32, T34 and T39 cannot be simulated.

### The thermostat ([`edge-cases-daikin.md`](edge-cases-daikin.md))

| Row | Case | Decided as | Carried by |
|---|---|---|---|
| T1 | Thermostat replaced (new unit, new MAC) | F | §3.1 DF10, §4.7 E7 |
| T2 | Another thermostat answers at the pinned address (two swapped leases, or a new unit took the old one) | A (stops writes) | §3.1 DF9 |
| T3 | Renamed at the wall or in the app | A | §3.1 DF1 |
| T4 | TXT values not in the form Daikin's page shows | A | §3.1 DF1 |
| T5 | Firmware update, applied by the thermostat itself | A report; F writes | §3.1 DF11 |
| T6 | The port changes (80 or 8081) | A | §3.1 DF2, DF4 |
| T7 | Local API switched off at the wall | A (diagnosis) | §3.1 DF11 |
| T8 | Factory reset | O | §7, §4.7 E12 |
| T9 | Record lifetime, announce interval, goodbye | A | §3.1 DF1 |
| T10 | One thermostat picked by two instances | A | §3.1 DF7, §4.7 E8 |
| T11 | Thermostat restart (menu, update, brown-out) | A | §4.7 E3 |
| T12 | Wi-Fi loss | as written | §7 |
| T13 | Power cut to the house | A | §4.7 E3, E6 |
| T14 | Address change, reused old address, subnet move | A; O for a subnet move | §3.1 DF4, DF5, DF9 |
| T15 | Schedule left on; a hold that expires | A detect; O fix | §7 |
| T16 | Away and geofencing at the thermostat | O | §7 |
| T17 | Utility demand response | O | §7 |
| T18 | The Daikin app and voice assistants | as written | §7, §6.3 |
| T19 | A person at the wall sets an absolute value against a shifted display | O | §4.6 |
| T20 | Coexistence with the stock cloud driver until cut-over | O | §7 |
| T21 | A write the thermostat does not take | A | §4.7 E4 |
| T22 | Other local clients | manual | §7 |
| T23 | Settings changed by other writers (`tempUnits`, `setpointDelta`) | A | §4.7 E2, §7 |
| T24 | Request floods and the poll rate | A | §7 |
| T25 | A writer that fights (a second engine, DR, a schedule) | A suspend; O resume | §4.7 E8 |
| T26 | Display units changed at the wall (°F and °C) | A | §4.7 E2 |
| T27 | `setpointDelta`: its unit and its changes | A | §2 P14, §7 |
| T28 | Setpoints at a limit: rounding after the clamp | A (a contract fix) | §4.7 E1 |
| T29 | Limits or available modes changed (dealer, equipment added) | A | §4.7 E1, §6.1 |
| T30 | Emergency heat (mode 4) | A; O switch | §4.7 E5 |
| T31 | Auxiliary heat (`state` 8) started by an offset step | A | §4.7 E5 |
| T32 | Dehumidification overcool (`state` 2) | A | §6.1 |
| T33 | Waiting states (6, 7) and compressor delay | A | §6.1 |
| T34 | Defrost, equipment faults, lockouts | none | §7 |
| T35 | `state` 0 and values outside the list | A | §6.1 |
| T36 | Fan modes | A | §6.1 |
| T37 | Mode changed at the wall while an offset is applied | A | §4.7 E10 |
| T38 | The thermostat's own remote sensors | O | §7 |
| T39 | The thermostat's clock, daylight saving, time zone | none | §7 |
| T40 | No authentication | O | §9 |
| T41 | Answer forms of a write | A | §4.7 E4 |

### Control4 ([`edge-cases-control4.md`](edge-cases-control4.md))

K1 to K6 are §6's own items.

| Row | Case | Decided as | Carried by |
|---|---|---|---|
| K7 | Proxy-less skeleton, proxy added later | F | §6.1, D26 |
| K8 | A `<capabilities>` change | A | §6.1 |
| K9 | What the proxy holds after a restart | A | §6.1 |
| K10 | Driver added | A; O action | §6.2 |
| K11 | Updated in place | A; F | §7, §6.1 |
| K12 | Driver removed | A best effort; O action | §4.7 E12 |
| K13 | Director restart, controller reboot | A | §6.1, §5.1 SG13 |
| K14 | Power cut, persisted values behind the thermostat | A | §4.7 E6 |
| K15 | Project restored from a backup | A; O | §4.7 E6 |
| K16 | A second instance on the same thermostat | A; O take over | §3.1 DF7, §4.7 E8 |
| K17 | OS 3.x against 4.x | A | §6.1 |
| K18 | The stock cloud driver alongside (D20) | O | §7 |
| K19 | Which schedule | A | §6.1 |
| K20 | The current event replayed on connect | A | §6.2, §4.7 E11 |
| K21 | Hold and the manual override | O (D31) | §6.2 |
| K22 | Presets edited, renamed, deleted while active | A | §6.2 |
| K23 | A sensor set in a preset | O | §6.2 |
| K24 | Preset setpoints in both scales | A | §6.2 |
| K25 | Fahrenheit outside, Celsius inside | A | §6.2 |
| K26 | A scale change | F at Control4 (Navigator's own scale from the Extras, D36; the thermostat's units never written); A from the wall | §6.1, §6.2, §4.7 E2 |
| K27 | Limits and resolution | A | §6.1, §4.7 E1 |
| K28 | Auto and the deadband | A | §4.7 E10, §6.1 |
| K29 | Modes, off, single setpoint | A | §6.1 |
| K30 | Current temperature and its storms | A | §6 |
| K31 | Feedback loop through our own proxy | A | §5.1 SG12 |
| K32 | Humidity binding | A | §6.1 |
| K33 | Offline in Navigator | A | §6.2 |
| K34 | Remote sensor as averaging on or off | O | §6.1 |
| K35 | Extras | F in v1 | §6.1 |
| K36 | Programming and legacy commands | A | §6.3 |
| K37 | Siri through Home Connect and Homebridge | unverified | §6 K6 |
| K38 | The binding route | A | §6.1, §5.1 SG14 |
| K39 | A steady room looks stale | A | §5.1 SG6 |
| K40 | The variable-watch route | A; O scale | §5.1 SG3, SG13 |
| K41 | A source deleted, replaced or renamed | A; O; F | §5.1 SG15 |
| K42 | A source in the other scale | A | §5.1 SG2 |
| K43 | Persisted state lost | A; O | §4.7 E6 |
| K44 | Persisted state from another build | A | §4.7 E6 |
| K45 | Timers across a long stall | A | §4.7 E9 |
| K46 | Clock jumps | A | §4.7 E9 |
| K47 | Eight slots of properties | A | §6.3 |
| K48 | The frozen surface | A | §6.1 |

### The sensor sources ([`edge-cases-sensors.md`](edge-cases-sensors.md))

| Row | Case | Decided as | Carried by |
|---|---|---|---|
| S1 | Text, empty, "unknown", missing | A | §5.1 SG1 |
| S2 | Sentinels: 0, −500.2, 100 °C / 212 °F | A | §5.1 SG2 |
| S3 | Wrong scale: °F taken as °C, or the reverse | A; O scale | §5.1 SG3 |
| S4 | Tenths and other factors | O; A | §5.1 SG3, SG4 |
| S5 | Absurd but in range, negative, or far from everything | A; O | §5.1 SG4, SG5 |
| S6 | The wrong variable or connection is watched | O; F | §5.1 SG3, SG15 |
| S7 | Coarse quantization of the source | none | §5.1 (closing note) |
| S8 | A value that stops changing: stale or a steady room? | A | §5.1 SG6 |
| S9 | The cloud returns the last value as if fresh | A; O | §5.1 SG6, SG7 |
| S10 | A stuck reading | O | §5.1 SG7 |
| S11 | Slow cloud: old readings beside a fresh thermostat reading | study | §5.1 (closing note) |
| S12 | Cloud out, rate-limited, or authorization lost | A; O | §5.1 SG8 |
| S13 | Driver or Director restart: a value with no age | A | §5.1 SG13 |
| S14 | Binding status, timestamps and the clock | A | §5.1 SG14 |
| S15 | Recovery after a long outage: the first sample is the whole gap | A | §4.7 E5, SG9 |
| S16 | A sensor at the edge of range flapping in and out | A | §5.1 SG8 |
| S17 | Battery slow death | O | §5.1 SG7, SG19 |
| S18 | Battery replaced, sensor calibrating | A | §5.1 SG1, SG2, SG8 |
| S19 | Sensor moved to another room | O | §5.1 SG19 |
| S20 | Removed from its ecobee | O | §5.1 SG6, SG19 |
| S21 | Re-paired or renamed | F; O | §5.1 SG15, SG19 |
| S22 | Source driver updated, replaced or deleted in Composer | A; F | §5.1 SG15 |
| S23 | The sensors' own ecobee (downstairs) offline, rebooting or without power | A | §5.1 SG6, SG14 |
| S24 | The downstairs ecobee's own settings change what the sensors report | O (setup guide) | §5.1 SG18, §5.1 (closing note) |
| S25 | Upstairs sensors out of reach of the downstairs ecobee (Q4) | O (Q4) | §5.1 SG8 |
| S26 | Direct sun on one sensor | O | §5.1 SG5, SG17 |
| S27 | A supply register, lamp or TV beside a sensor | O | §5.1 SG19 |
| S28 | Exterior wall, open window, door to outside | none | §5.1 (closing note) |
| S29 | A room the equipment cannot reach (closed damper or door) | O; F | §5.1 SG17 |
| S30 | Stratification, heating against cooling, auto | study | §5.1 (closing note) |
| S31 | A constant bias between sensor models and the thermostat | O | §5.1 SG17, SG18 |
| S32 | The thermostat's own reading is the wrong one | as written | §5 |
| S33 | The same source in two slots | A | §5.1 SG12 |
| S34 | Weights of zero, all zero, negative or fractional | A (a contract fix) | §5, SG11 |
| S35 | One sensor against eight | O | §5.1 SG10 |
| S36 | A source that is not a room: this driver, the stock Daikin driver, the ecobee's own reading | A; O | §5.1 SG12 |
| S37 | A room leaves the zone (the attic gets its own unit) | F | §5.1 (closing note) |
| S38 | Night against day use; a preset changes the sensor set | A | §4.7 E5, SG9 |
| S39 | Occupancy that never clears (pets, a fan, a stuck flag) | O | §5.1 SG16 |
| S40 | Occupancy that never sets | O | §5.1 SG16 |
| S41 | Occupancy that flaps | A | §5.1 SG16 |
| S42 | "Only occupied": a person walks between rooms | O | §4.7 E5, SG9 |
| S43 | Occupancy source stale, or occupied while the temperature is stale | A | §5.1 SG16 |
| S44 | Every sensor gone | as written | §5 |
