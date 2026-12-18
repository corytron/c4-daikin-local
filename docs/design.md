# v1 contract

Status: **draft contract**, 2026-12-18, issue #1. It restates the owner's handoff of 2026-12-18 as numbered decisions and adds the exact comfort-engine semantics the simulation and the Lua are built against. Nothing has been measured on the real thermostat yet: every line marked **probe** is a hypothesis until step 0 (§2) answers it, and the design review (gate G1) fixes those lines before any driver code.

One Control4 driver for the Daikin One Touch thermostat over Daikin's Local API. It adds three things the thermostat cannot do itself: averaging of several room temperature sensors, occupancy weighting, and Home / Away / Sleep periods run from Control4. The Local API reports the thermostat's temperature but cannot accept one, so the driver steers by shifting the setpoint it sends.

## Placeholders (the only addresses and ids allowed in tracked files)

| Real thing | Placeholder |
|---|---|
| Thermostat | `10.0.2.180`, MAC `00:00:5E:00:53:D1` |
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
| D4 | Control4 presets and schedule own Home / Away / Sleep; the Daikin schedule stays off | decided (owner) |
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
| D20 | The stock cloud driver stays installed as the fallback until cut-over | decided (owner) |
| D21 | Nothing but the documented keys is written to the thermostat without the owner approving that key | decided (owner) |
| D22 | Driver name and brand | open: Q10 |
| D23 | The driver finds thermostats by mDNS, the dealer picks one, and the driver follows it by MAC when its address changes | decided (owner, 2026-12-18) |
| D24 | Edge cases before code: the lifecycle research of §1.1 is written, and each case decided, before the code it bears on | decided (owner, 2026-12-18) |

## 1. Gates (D3)

| Gate | Ends with | State |
|---|---|---|
| G0 Probe | every question of §2 answered in `docs/probe-results.md`; one ecobee sensor added in Composer and what it exposes recorded; go or no-go agreed | reads done (§2.1); the write tests need the owner at the thermostat |
| G1 Design review | this contract with no **probe** lines left; the edge-case documents of §1.1 written and their decisions in this contract; owner approves | not started |
| G2 v0.1 | parity with the stock cloud driver over the Local API, no averaging | |
| G3 v0.2 | averaging and offset | |
| G4 v0.3 | periods and occupancy | |
| G5 Cut-over | the stock driver removed | |

What runs before G1: the repository and its kit, this contract, and the simulation of §8. The simulation needs no thermostat, and its study is input to the design review. Before G1 `src/` holds only the skeleton of [`scaffold-design.md`](scaffold-design.md) §5: a driver that loads and does nothing. No engine, sensor, client or proxy code before G1.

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
| P5 | What does a successful write answer (JSON `error: false`, or an empty 200)? How does it answer an unknown key? | client, D21 |
| P6 | Undocumented fields or endpoints for schedule, away, outdoor readings, sensors? | scope |
| P7 | Step size and update cadence of `spaceTemp` | §4 smoothing |
| P8 | Latency, and the poll rate the thermostat tolerates | D11 |
| P9 | How quickly does a wall change appear, and how long after a write does a poll still return the old value? | §4 `G` |
| P10 | Do local writes show in the Daikin app and the stock driver, and the reverse? | coexistence, Q9 |
| P11 | What does `state` 0 mean? Does anything answer on UDP 10444? | state map |
| P12 | Does moving one setpoint move the other (the thermostat keeping `setpointDelta`), in auto and outside it? | §4 detection |
| P13 | Does the thermostat answer a direct mDNS question, and how often does it announce unasked? What does the TXT record show after a rename or with the Local API switched off? | §3.1 DF1, DF4 |

### 2.1 Measured so far (2026-12-18, reads only, firmware 4.1.6; #2)

- The Local API was already on. The thermostat announces `<name>._http._tcp.local` on mDNS: host `daikinone-thermostat-<last three MAC bytes>.local`, **port 80**, TXT `model=ONETOUCH`, `brand=DK`, `type=residential`, `mac=<MAC>`, `api_ver=1`, `firmware=4.1.6`. (P1: port 80. Q1: yes.)
- The MAC's vendor prefix is the Wi-Fi module maker's, not Daikin's: a scan by vendor prefix does not find it.
- `GET /` and `GET /query/info` answer JSON in 15 to 90 ms. `/query/info` carries exactly the documented keys. `GET /` has no MAC and no name; `/query/info` has the name and no MAC.
- With `tempUnits` 0 (Fahrenheit display) every value is Celsius (P2, for reads). Setpoints read as whole °F reported in tenths of a degree C (72 °F reads 22.2, 68 °F reads 20): the grid is probably whole °F, and `tol` must cover the rounding to 0.1 °C (P3, read side; the write side is untested).
- `availableModes` is 0 to 4; `setpointDelta` reads 2.

## 3. Shape (D1, D5, D15)

One package, one driver instance per thermostat, the Control4 thermostat proxy (exact proxy name and capabilities: K1 below).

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

The owner's rule (2026-12-18): the driver finds the thermostats on the network by mDNS, the dealer selects one, and an address change never needs a manual step. The Modern Forms fan driver already does this for its fans on the same controller (its `auto-discovery-design.md` AD1 to AD10 and `address-follow-design.md` F1 to F9, hardened by its security review); this driver takes those decisions and that mechanism (a multicast network binding to 224.0.0.251:5353, measured there) with the differences below. No subnet scan, no vendor-prefix scan, no internet.

| # | Decision |
|---|---|
| DF1 | **Found Thermostats** is a list property the driver keeps current by itself: an mDNS question for `_http._tcp.local` at load and on a slow schedule, keeping only answers whose TXT has `brand`, `model`, `api_ver` and `mac` in Daikin's form. A row shows the name, model and address. |
| DF2 | **A pick pins that thermostat** by the MAC in its TXT record. Before pinning, the driver reads `GET /` at the answer's address and port and requires the same `model` and `api_ver` as the TXT. The pin stores MAC, address and port. |
| DF3 | **Identity is the MAC.** The name is shown and never used as identity (the owner can rename a thermostat). The API itself offers no MAC, so the TXT record is the only source; DF5 bounds what a forged record can do. |
| DF4 | **Follow**: after three failed polls the thermostat is reported offline (§7) and the driver listens and asks on mDNS for the pinned MAC. An answer with that MAC at another address, confirmed by `GET /` as in DF2, moves the address; the next poll is a read (I4). The thermostat announces at start and every 2 to 3 minutes by Daikin's page, so a move is followed within minutes without a scan. |
| DF5 | **Bounds** (the fan driver's hardening): a followed address stays inside the /24 of the address where the pinned thermostat last answered; per-window budgets on datagrams, records and bytes; device-supplied text is cleaned and cut before it reaches a property; the pinned MAC cannot be crowded out of a window. A thermostat that moves to another subnet is not followed. |
| DF6 | **A typed address always wins** and is never restricted: the Address property stays, for networks where multicast does not reach the controller. An empty address on a pinned device stops both polling and following. |
| DF7 | **Several thermostats**: one driver instance each. Every instance lists all it hears; two instances pinned to the same thermostat are not detected (it would need an undocumented read of a sibling's property) and the manual says so. |
| DF8 | Events and status: "address changed" is logged and shown in a status property; no Composer step is needed. |

Its lifecycle cases (thermostat replaced, renamed, factory reset, Local API switched off, two thermostats swapping addresses, a firmware update changing the TXT record) are rows of `docs/edge-cases-daikin.md` (§1.1), decided before the discovery module is written. Whether the thermostat answers a direct mDNS question or only announces is a probe item (P13).

## 4. Comfort engine: exact semantics (D2, D6, D9, D10, D14)

This section is the text the simulation's reference model, its GPU port and the Lua module are each written from. All three must agree on every trial (§8).

### 4.1 Numbers

- Temperatures are integers in hundredths of a degree Celsius ("cC"): 21.5 °C is 2150. Offsets and gaps too. Time is integer seconds.
- The client converts at the edge: `cC = floor(x * 100 + 0.5)` for an API float `x`. Fahrenheit exists only at the Control4 edge.
- `rmean(sum, n) = floor((2 * sum + n) / (2 * n))` (round half up, exact for negative sums with floor division).
- `rgrid(x)` rounds `x` to the thermostat's setpoint grid (P3). For a Celsius grid of step `R`: `floor((2 * x + R) / (2 * R)) * R`. For a whole-Fahrenheit grid: `F = floor((x * 9 + 16000 + 250) / 500)` (the nearest whole °F), then back `floor(((F - 32) * 1000 + 9) / 18)`.
- Two setpoint values are **the same** when they differ by at most `tol`.

### 4.2 Configuration (Composer properties; starting values are proposals)

| Name | Start | Meaning |
|---|---|---|
| `C` | 200 | offset clamp, ± |
| `W` | 900 s | smoothing window of the gap |
| `B` | 30 | deadband; the effective deadband is `max(B, R)` |
| `P` | 600 s | least time between two offset-driven writes |
| `R` | 50 (P3) | setpoint grid step |
| `tol` | 5 (P3) | tolerance of "the same" |
| `G` | 60 s (P9) | how long after a write a poll may still show the old value |
| `averaging` | on | off pins the offset target to 0 |

The sensor manager owns the stale timeout `S` (1800 s) and hands the engine `tavg` or nothing.

### 4.3 State

Persisted (D14): `user_heat`, `user_cool` (the person's targets), `override` (a manual change is held), `applied` (the offset now in the thermostat's setpoints), `written_heat`, `written_cool` (what the driver last sent or adopted), `pending` (the last write is not yet confirmed) with `prev_heat`, `prev_cool` (the values before it), `have_state`.

Not persisted: `synced` (false from start or reconnect until one poll is processed), `pending_until` (the end of the pending write's grace), `mode`, `limits`, `delta` (from the last poll), `gaps` (the samples inside `W`), `last_offset_write`, `dirty` (a write was lost or withheld; send again at the next poll).

### 4.4 Events

**poll(now, mode, heat, cool, tstat, limits, delta, tavg)**: one successful `/query/info`. `tavg` is absent when no sensor is fresh.

1. *First state.* If `have_state` is false: `user_heat = heat`, `user_cool = cool`, `written_* = heat, cool`, `applied = 0`, `have_state = true`. (First install: the thermostat's setpoints are taken as the person's targets.)
2. *Manual change*, for each of the two setpoints `dev` against its `written`:
   - the same: confirmed; when both are confirmed, `pending = false`;
   - else, `pending` and `dev` is the same as its `prev`: while `now < pending_until`, wait; after it the write was lost: `written = prev` for both setpoints, `pending = false`, `dirty = true`; report "write lost", never a manual change;
   - else a person or another writer changed it: `d = dev - written`; `user += d`; `written = dev`; `override = true`; report "manual change". `applied` is unchanged, so the new target carries the current offset and nothing is written back.
   This runs in every mode, off included, and on the first poll after a start or reconnect (against the persisted `written`). Then `synced = true`.
3. *Gap.* Drop samples older than `now - W`. If `averaging` and `tavg` is present: add the sample `tstat - tavg`; `target = clamp(rmean(sum, n), -C, C)`. Otherwise empty the window and `target = 0` (fail-safe: the thermostat runs on its own reading). Report "offset at clamp" on the edge into the clamp and "no fresh sensors" on the edge into absence.
4. *Offset write.* If `mode` is not off, `pending` is false, `abs(target - applied) >= max(B, R)` and `now - last_offset_write >= P`: `applied = target`, `last_offset_write = now`, **send**.
5. Otherwise, if `dirty`, `mode` is not off and `pending` is false: **send**.

**user_target(now, heat, cool, clears_override)**: the person, a preset or the schedule set targets through Control4. `user_* = value`; `override = false` when a preset or the schedule did it; then **send** at once if synced, online and not off (not subject to `P`), else `dirty = true`.

**mode_changed(now, mode)**: the proxy glue writes `mode` to `/control`; the engine takes the new mode and, when it is not off and the engine is synced, **sends** with it, so the thermostat never runs a stale shifted setpoint.

**send**: for heat and cool, `want = rgrid(clamp(user + applied, min, max))` with that setpoint's limits. In auto, if `want_cool - want_heat < delta`: raise `want_cool` to the grid point at or above `want_heat + delta` when it fits under the maximum, else lower `want_heat` likewise. If both wants are the same as `written`: nothing is sent and `dirty = false`. Otherwise one `/control` write carries the changed setpoints; `prev = written`; `written = want`; `pending = true`; `pending_until = now + G`; `dirty = false`; the client polls again 3 s later.

**write_failed(now)**: the request failed or timed out, and the thermostat may or may not have taken it. `pending_until = now`: the next poll decides (the new values confirm it, the old ones mean it was lost and it is sent again). Nothing is assumed.

**offline(now)**: `synced = false`; nothing is sent until a poll has been processed (read first, then resume).

**start(now, persisted)**: restores the persisted state as it is; a restored pending write gets `pending_until = now + G`. The targets and the override flag are never inferred from the thermostat's setpoints (step 1 runs only when nothing was ever persisted).

### 4.5 Invariants the simulation judges

| # | Invariant |
|---|---|
| I1 | Every setpoint sent is inside the limits reported by the last poll and on the grid; in auto, cool minus heat is at least `delta`. |
| I2 | Every setpoint sent is within `C + R` of the person's target for it (limits aside). |
| I3 | Offset-driven writes are at least `P` apart. |
| I4 | Nothing is sent in off, while offline, or between a start or reconnect and the first processed poll. |
| I5 | After `W + P` seconds with no fresh sensor (thermostat reachable, not off, no person's change), the thermostat's setpoints are the grid points of the person's targets, or within `max(B, R)` of them. |
| I6 | A person's change at the wall of `d` moves the person's target by `d` (within `tol`) and is never undone by a later write: after it, the next sent value is within `C + R` of the new target, not the old one. |
| I7 | The driver never reports a manual change that no person or other writer made: not from its own write, its rounding, a slow write, a failed write, a restart or a reconnect. |
| I8 | No write carries values that are the same as the last confirmed ones. |
| I9 | The values shown to Control4 are the person's targets, never the shifted setpoints. |
| I10 | A restart at any instant leaves the targets, the override flag and the applied offset as they were persisted. |

I6 and I7 pull against each other under slow writes and coarse grids; finding the `G`, `tol` and write-confirmation rules where both hold is the simulation's first job.

### 4.6 Known side effect (owner told, handoff)

The wall display shows the shifted setpoint and the thermostat's own reading, so it disagrees with Control4 by the offset.

## 5. Sensor manager (D7, D16, D17)

- At least eight slots. Per slot: a temperature source, a weight, an optional occupancy source, and the presets it takes part in. Last value and age are visible in Composer for every slot.
- Two input routes, chosen per slot: a **binding** (an input connection that consumes a temperature source; `TEMPERATURE_VALUE` is the class the thermostat proxy uses, K2) or a **variable watch** (a property names a device and one of its variables).
- A reading older than `S` leaves the average. With no fresh reading the engine gets no `tavg`, the offset goes to zero, and an event fires.
- Occupancy (D16), chosen per preset: occupied sensors weigh three times as much, or only occupied sensors count, falling back to all when none is occupied. ecobee reports "occupied" for 30 minutes after motion: fine as a weight, too coarse as a trigger.
- The average is `rmean` over weighted cC values, so it is an integer too.
- The driver never depends on ecobee: the first sensors are spare SmartSensors read through Control4's ecobee Remote Sensor driver, whose data comes through ecobee's cloud no faster than every 3 minutes. That chain is why `S` and the fail-safe exist. The control path to the thermostat stays local.

## 6. Control4 surface (D8)

From the handoff. The proxy facts are the handoff's reading of the DriverWorks thermostat proxy guide and are **unverified here** until `edge-cases-control4.md` (§1.1) settles K1 to K4 from the proxy protocol document, which is now in the local reference tree (`~/c4-tools/reference/docs-driverworks-proxyprotocol-tstat`).

| Navigator item | Source |
|---|---|
| Current temperature | the average while a sensor is fresh, else the thermostat's reading; a property can force the thermostat's reading |
| Heat and cool setpoints | the person's targets, never the shifted setpoints (I9) |
| HVAC mode, state, humidity | `mode`, `state` mapped, `spaceHum` |
| Preset and hold | the active preset; a manual override shows as a hold |

- Properties: connection (Found Thermostats, address, port, poll interval; §3.1), sensor slots, control (§4.2 plus stale timeout and occupancy behaviour), read-only status (model, firmware, online, thermostat reading, average, offset, device setpoints, last write, fresh sensor count, each slot's value and age), debug.
- Variables: `AVERAGE_TEMPERATURE`, `THERMOSTAT_TEMPERATURE`, `CURRENT_OFFSET`, `DEVICE_HEAT_SETPOINT`, `DEVICE_COOL_SETPOINT`, `FRESH_SENSOR_COUNT`, `MANUAL_OVERRIDE`.
- Events: manual override started and cleared; sensor went stale and recovered; no fresh sensors; offset reached its clamp; thermostat offline and online.
- Commands: averaging on or off; clear the manual override; include or exclude a sensor; poll now.
- Modes: off (the driver writes nothing), heat, cool, auto and emergency heat pass through; fan and dry do not exist on this equipment and are offered only if `availableModes` lists them.

To verify before the driver XML (K-items):

| # | Check |
|---|---|
| K1 | Confirm the proxy name and each capability below against the thermostat proxy protocol document. |
| K2 | `can_preset`, `preset_fields`, `can_preset_schedule`, `SET_EVENTS`; can a preset field carry a sensor selection? |
| K3 | Does the Director or the driver execute scheduled preset events? (needed before G4) |
| K4 | `has_connection_status`, `has_humidity`, `setpoint_*` limits and resolution with `DYNAMIC_CAPABILITIES_CHANGED`, `ALLOWED_HVAC_MODES_CHANGED`, `has_extras`, `has_remote_sensor` |
| K5 | What Control4's ecobee Remote Sensor driver exposes to another driver: Connections and Programming variables of one sensor in Composer (Q3). If neither route works, stop and bring the owner the alternatives. |
| K6 | Siri through Home Connect and Homebridge reads the temperature and sets the target (after G2). |

## 7. Failure handling

- Thermostat unreachable: report offline to Control4 and stop writing. On reconnect, read first and then resume (§4.4 offline, I4).
- Driver restart: restore from persisted state (§4.4 start, I10).
- A write that fails: reverted and retried at the next poll (§4.4 write_failed).
- Another writer (the Daikin app, its away and geofencing, a voice assistant, the stock driver): indistinguishable from the wall, so it is a manual change (D10). What stays enabled is the owner's call (Q9).

## 8. Simulation (D13)

`comfortsim`, in `~/projects/gpu-toolkit`, is specified in [`comfortsim-model.md`](comfortsim-model.md). It is built before the Lua and has two jobs:

1. **Invariants.** Millions of timelines of §4 against a modelled thermostat, house, sensors, cloud, person and network; I1 to I10 judged against an independent reference model; mutations prove each invariant can fail. When the Lua engine exists (after G1), the same traces are replayed through it in CI and must match event for event.
2. **Design study.** How clamp, window, deadband, pacing, grid and poll interval trade comfort against writes and compressor starts on an inverter system, across the range of answers the probe may give. Its tables go to the design review. The thermal model is a model: its numbers rank options, they do not predict the house.

Rule from the sibling drivers: the simulation follows the driver. A pull request that changes §4 or the engine changes the model, the port and the fixture with it.

## 9. Shared rules, as they apply here

- **Polling** (minimize polling, state each cadence's reason): the API documents no push, so state is polled. 30 s is the cadence of the open-source integration that runs on this pairing; the extra poll after a write confirms it. P8 may slow it.
- **No internet reliance**: discovery is mDNS on the LAN (§3.1) and control is local HTTP. Sensor readings may arrive through a vendor cloud by way of another driver; the fail-safe covers its loss. No cloud fallback for control is built unless the no-go of §1 is reached and the owner chooses it.
- **Control4 is the source of truth** for periods (D4). The Local API exposes no schedule, so the Daikin schedule is turned off by the owner at the thermostat, and P4 decides how the driver notices it coming back.
- **No one-off tooling in the driver**: house facts come from the probe and VM tools.
- **Security**: the API has no authentication; anything on the thermostat's network can control it. The VLAN is the owner's call; the driver parses every answer defensively.

## 10. Open questions for the owner

| # | Question | Needed before |
|---|---|---|
| Q3 | What does the ecobee Remote Sensor driver expose (K5)? | G1 |
| Q4 | Do the sensors reach the downstairs ecobee from the upstairs rooms? | G3 |
| Q5 | Does motion upstairs disturb the downstairs ecobee's Smart Home/Away? | G3 |
| Q6 | Does offset control behave on the inverter system (hunting; a clamp too small when the attic runs hot)? | G4; the study of §8 gives a first answer, the v0.2 logs the real one |
| Q7 | Can a preset carry a sensor set (K2, K3)? | G4 |
| Q8 | Composer and OS targets (assumed: those of the Hue driver) | G1 |
| Q9 | What else may write to the thermostat (Daikin app, away, geofencing, voice, the stock driver)? | G3 |
| Q10 | The driver's name in Composer, and whether it gets a brand of its own | G2 |

(Q1 of the handoff is answered in §2.1: the Local API is on. Q2 is the probe, §2.)

Backlog, not scheduled: outdoor temperature and humidity from another source; Aqara and other sensor sources; an extras page in Navigator. A dedicated attic mini-split is under consideration, so sensor participation must stay easy to change.
