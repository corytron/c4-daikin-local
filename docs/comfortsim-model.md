# comfortsim: the model of the comfort engine and its world (D13)

Status: **contract**, 2026-12-18, issue #1 (built under #3). Findings are added in §8 as a dated record once it runs.

comfortsim is a GPU Monte Carlo of [`design.md`](design.md) §4 (the comfort engine) and the parts of §5 and §7 around it, against a modelled thermostat, house, sensors, sensor cloud, person and network. It is built **before** the Lua engine: first it tests the contract's rules against themselves, then its study feeds the design review (gate G1), and after G1 the real Lua replays its traces in CI.

**GPU first** (owner, 2026-12-18; the sibling drivers' rule):
- VM-side only, never a driver dependency. Everything lives in `~/projects/gpu-toolkit` except the wrapper, the fixture and (after G1) the replay spec.
- The GPU is taken only through `gpu_toolkit.gpu.acquire(need_mb)`: at most 12 GiB, turns of about 2 minutes at most, `release()` between chunks, CPU fallback (`GPU_TOOLKIT_DEVICE=cpu`).

## 1. The pieces

**2026-12-19 (design D29): the reference model is retired.** The owner trusts the GPU model from here on. The table and the runner modes below describe the two-model setup that produced §8; of them, the reference, `--ref-parity`, `--trace` and the reference-written traces are no longer used, and the Lua fixture comes from what the GPU model records.

| Piece | File | What it does |
|---|---|---|
| Reference model | `gpu_toolkit/comfortsim_ref.py` | Plain scalar Python, one trial at a time, written from `design.md` §4 and this page. Readable above all. It is the judge: it runs the engine of §4, the world of §3 and the invariants of §5. |
| GPU port | `gpu_toolkit/comfortsim.py` | The same engine and world in torch, one trial per batch row, integer tensors for everything §4 defines. Runner and command line. |
| Tests | `tests/test_comfortsim.py` | Small sizes, CPU and GPU: port equals reference on every trial, every mutation trips its invariant, the clean engine trips none. |
| Results | `results/comfortsim.md` | Timings (GPU against CPU), the invariant table, the study tables. |
| Wrapper | `tools/comfortsim.sh` (this repo) | Runs the runner with this checkout as `DAIKIN_REPO`. |
| Fixture | `tests/fixtures/comfortsim_traces.jsonl` (this repo) | The traces of §4 that CI replays through the Lua engine after G1. |

The port and the reference are written to be independent: the port is vectorized from §4, not transliterated from the reference. They share only the scenario draw of §2 (one function, used by both).

Runner modes:
- `--trials N --seed S [--hours H]`: run N trials, print the invariant counts of §5 and the outcome summary of §7.
- `--ref-parity N`: the port and the reference must agree on every engine output of every event of N trials (this is the port's own correctness check, on the GPU and on the CPU).
- `--bug NAME`: run with one mutation of §6; `--bugs` runs them all and prints which invariant each trips.
- `--study [NAME]`: the sweeps of §7.
- `--emit-traces FILE --traces K`: write K trials in the format of §4, chosen to cover every event kind and every scenario family, from the reference model.
- `--trace T`: one trial, a readable timeline from the reference model.
- `--bench`: GPU against CPU, under the toolkit's bench lock.

## 2. Time, order and randomness

- **Time** is integer seconds. The world advances in ticks of 10 s; every event time is a multiple of 10. A trial is `H` hours (default 24).
- **Scenario**: everything random about a trial (house, weather, schedule of presses, outages, lags, failures) is drawn before the trial starts from a counter-based hash of (seed, trial, site), as arrays of event times and parameters. Neither model draws at run time. Both models take the same scenario arrays.
- **Order inside a tick**, fixed: (1) the house and the thermostat's own control advance; (2) writes whose lag has run out land on the thermostat; (3) other actors act: wall press, other writer, the thermostat's own schedule, sensor reports, cloud and Wi-Fi windows, driver restart; (4) the driver: sensor manager, then a poll if one is due and the thermostat is reachable, then the person's Control4 actions.
- The thermal world uses float32 and need not match bit for bit between the models: only the values the engine is handed (already integers in cC) and the engine's outputs must match. To make that hold, the world's floats are computed in the port, and the reference model reads the port's world outputs for the same trial (the thermostat's reported fields and each sensor report) when run in parity mode. Run alone, the reference computes its own world.

## 3. The world

Per-trial parameters are drawn from the ranges given. "cC" is hundredths of a degree Celsius.

### 3.1 The house

- 2 to 8 rooms plus the hallway where the thermostat hangs. Each is one thermal mass: it exchanges heat with outdoors (time constant 3 to 12 h), with the hallway (1 to 6 h), takes a share of the equipment's output (shares drawn, summing to 1, the hallway included), and has its own gain: sun through the day (0 to 3 °C equivalent, peaking at a drawn hour; one or two "attic" rooms get up to 6 °C), people when occupied.
- Outdoors: a daily sine, mean -8 to 36 °C, swing 3 to 9 °C. The mean picks the mode: heat, cool or auto (emergency heat behaves as heat; 2% of trials start in off).
- Occupancy per room: a two-state chain with dwell times of 10 min to 4 h, biased by hour (bedrooms at night).

### 3.2 The thermostat and the equipment

- Holds `mode`, `heatSetpoint`, `coolSetpoint`, limits (heat 10 to 30 °C, cool 15 to 35 °C, trial-constant), `setpointDelta` (100 to 300 cC), all on its **device grid**: 10 cC, 50 cC or whole °F, drawn per trial. In invariant runs the driver's `R` and grid match the device grid; a mismatch is a mutation of the world (§6).
- Its own control: an inverter. Demand is proportional to the error between its setpoint and its own sensor (the hallway), with a start threshold of 30 cC past the setpoint, a least capacity of 25 to 40%, and least on and off times of 5 min. It reports `state` (heating, cooling, idle, waiting) and `spaceTemp` quantized to 10 or 50 cC and refreshed every 10 to 60 s.
- **Accepting a write**: it clamps to its limits, rounds to its grid, and applies the values `write_lag` seconds after the request (0, 10, 30, 60 or 90 s, drawn per trial; 90 exceeds the starting `G` on purpose). A request fails with probability 0 to 5%; a failed request was still applied with probability one half (a timeout after the thermostat took it).
- **Keeping the delta** (probe P12, both answers modelled): when one setpoint moves within `delta` of the other, the thermostat either refuses the write or pushes the other setpoint, drawn per trial.
- **Its own schedule** (probe P4, both answers modelled): off in 80% of trials. When on, it sets its own setpoints at one to four times a day.
- **Wall presses**: a person changes a setpoint by one to four grid steps, 0 to 6 times a day, relative to what the wall shows at that instant. **Another writer** (app, voice): the same, 0 to 2 times a day, or a mode change.
- **Reachability**: Wi-Fi drops of 20 s to 2 h, 0 to 3 a day. While unreachable, polls and writes fail and the driver is told offline after three failed polls.

### 3.2.1 The measured thermostat (2026-12-18, firmware 4.1.6; design §2.1)

Measurements go into the world as they arrive (the owner's rule, 2026-12-18). Each trial draws a **profile**: `measured` in 70% of invariant trials and in every study trial, `wide` in the rest. `wide` is §3.2 as written, kept so the engine stays safe when a firmware update changes the API. `measured` replaces these parts of §3.2:

- **Grid**: the thermostat keeps setpoints in tenths of a degree C (a device grid of 10 cC). The wall, other writers and its own schedule step whole °F, reported in tenths. The driver's grid is whole °F with `tol` 5; in revision 2 its grid points are those same tenths (design §4.1), so what it sends is what the thermostat holds.
- **Limits**: heat minimum 1000, cool maximum 3220, heat maximum = cool maximum less `delta`, cool minimum = heat minimum plus `delta`. They are not all grid points.
- **`delta`**: degrees C, 200 in most trials (100 to 300 drawn in steps of 50 in the rest).
- **Accepting a write**: no lag; the values are in place before the answer. A request still fails with probability 0 to 5%, half of those applied.
- **Refusing a write**: outside its limits (not clamped), or, in auto only, inside the gap, or a mode change into auto while the setpoints are inside the gap. Nothing is applied. A write that carries the mode and both setpoints is judged as a whole. The answer says "refused"; revision 1 of the engine has no event for it and sees a success that never shows (a lost write), revision 2 gets `write_refused` (design §4.7 E4).
- **Outside auto** the gap is not enforced.
- **A wall press in auto** that would break the gap pushes the other setpoint by whole °F. Other writers push or are refused, drawn per trial (not measured).
- **Its own schedule** is off: the driver requires it (design D4). A schedule left on is a misconfiguration and stays in the `wide` profile.
- **Auxiliary heat** is fitted (the owner, design §2.1): every `measured` trial in heat or emergency heat has the `aux_stage` world of §9.1 once revision 2 is built; its differential is drawn (2 to 4 °F) until it is read at the wall.
- **`spaceTemp`** is quantized to 10 cC and refreshed every 60 s (measured over two hours: steps of 0.1 °C, never two changes within a minute). Built into the models with revision 2 (#15).
- **Too many requests**: 0 to 2% of polls come back as an error body and count as failed polls; a poll within a second of a write does so more often.

### 3.3 Sensors and their cloud

- One sensor per room (some rooms have none; 0 to 8 sensors, and 5% of trials have none at all). Each reads its room with a fixed bias (sd 30 cC) and noise (sd 10 cC), quantized to 0.1 °F converted to cC.
- A report reaches the driver only when the value changed, no more often than every 180 s, after a cloud delay of 0 to 300 s.
- Faults, drawn per trial: a battery dies at a drawn time (no more reports); the cloud is out for 10 min to 6 h; one sensor sticks at a value; one sensor sits in the sun for two hours (+5 °C).
- Occupancy reports: occupied for 1800 s after any motion in the room.
- **Sensor manager** (`design.md` §5), modelled in both: a reading older than `S` leaves the average; weights 1 to 3 per slot; occupancy behaviour drawn per trial (none, three times, only occupied with fallback); `tavg = rmean` over weighted cC values; absent when nothing is fresh.

### 3.4 The person through Control4, and the driver's own life

- Target changes through Control4: 0 to 6 a day by hand (no `clears_override`), and a preset schedule of two to four periods a day (with `clears_override`), each with its own heat and cool targets.
- Mode changes through Control4: 0 to 2 a day.
- Driver restarts: 0 to 2 a day at any tick, including the tick of a write and the ticks of its lag. Persisted state survives exactly; the rest is lost.
- Polls: every `poll` seconds (30) and once at the first tick at least 3 s after a write.

## 4. Traces (the Lua parity format)

One JSON object per line:

```json
{"trial": 17, "seed": 1,
 "cfg": {"C": 200, "W": 900, "B": 30, "P": 600, "R": 50, "grid": "c", "tol": 5, "G": 60, "averaging": true},
 "persisted": null,
 "events": [
  ["start", 0],
  ["poll", 30, 1, 2100, 2500, 2130, [1000, 3000, 1500, 3500], 150, 2080],
  ["user", 600, 2150, 2500, false],
  ["mode", 900, 3],
  ["fail", 930],
  ["offline", 1200]
 ],
 "out": [
  {"send": null, "reports": [], "state": [2100, 2500, false, 0, 2100, 2500, false]}
 ]}
```

- `poll`: now, mode, heat, cool, tstat, [heat min, heat max, cool min, cool max], delta, tavg or `null`.
- `user`: now, heat, cool, clears_override. `mode`: now, mode. `fail`: now (write_failed). `offline`: now. `start`: now (the state persisted at that instant is the engine's own; the replay keeps it and drops the rest).
- `out` has one entry per event: `send` is `null` or `[heat, cool]`; `reports` lists any of `manual_change`, `write_lost`, `offset_at_clamp`, `no_fresh_sensors`, `sensors_recovered`; `state` is `[user_heat, user_cool, override, applied, written_heat, written_cool, pending]`.
- The replay feeds the events to the engine in order and requires every `out` entry to be identical.

## 5. Judging

The reference model judges `design.md` I1 to I10 for every trial, from the world's own truth (what each actor really did), not from the engine's view. One counter per invariant, plus:

- `device_race`: a wall press that the thermostat itself overwrote because a driver write landed after it (inside the write lag). Counted, excluded from I6: no driver rule can prevent it, only a shorter lag. That holds when no poll showed the press before the write landed; a press that a poll showed is adopted by the driver, stays the person's target for the judge, and the driver's next write restores it.
- `lost_resend`: writes sent again after being judged lost.
- `false_lost`: a write judged lost that then landed (the lag exceeded `G`).

A clean run prints every invariant at 0 except where a world setting outside the driver's reach is expected to break it; those are listed with their cause (for example, a lag of 90 s with `G` 60 gives `false_lost`, and must not give I7).

## 6. Mutations

Each proves an invariant can fail. `--bugs` must show every one tripping at least the invariant named, and the clean engine tripping none.

| Name | Mutation | Trips |
|---|---|---|
| `no_clamp` | the offset is not clamped | I2 |
| `no_limits` | sent values are not clamped to the limits | I1 |
| `no_delta` | auto does not keep the delta | I1 |
| `no_pacing` | `P` is ignored | I3 |
| `write_in_off` | sends in off | I4 |
| `write_unsynced` | sends before the first poll after a reconnect | I4 |
| `no_failsafe` | the window is kept when no sensor is fresh | I5 |
| `overwrite_wall` | a manual change is not applied to the target | I6 |
| `no_pending` | no grace: a poll that still shows the old value is a manual change | I7 |
| `fail_reverts` | write_failed sets `written = prev` at once | I7 |
| `pending_not_persisted` | `pending` and `prev` are lost on restart | I7 |
| `infer_on_restart` | a restart takes the targets from the thermostat | I10 |
| `rewrite_same` | sends even when the values are the same as `written` | I8 |
| `show_device` | Control4 is shown the shifted setpoints | I9 |
| `grid_mismatch` (world) | the device grid is coarser than the driver's `R` and `tol` | I7 |

## 7. The design study (input to gate G1)

Outcomes per trial, from the world's truth, with averaging on and with the baseline (averaging off, the thermostat regulating to the hallway):

- comfort: the root mean square and the 95th percentile of (true weighted room average minus the person's target), over the hours the equipment could hold the target;
- offset-driven writes per hour (the handoff's acceptance: six an hour or fewer across a day) and the worst hour;
- compressor starts per hour and the time at least capacity, against the baseline (hunting);
- the share of time the offset sits at the clamp, and the gap the clamp left;
- false manual changes, lost writes and device races per day.

Sweeps (`--study NAME`):

| Name | Varies | Answers |
|---|---|---|
| `safeguards` | `C` 100 to 400, `W` 300 to 1800, `B` 20 to 60, `P` 300 to 1200 | the starting values of D9 |
| `grid` | device grid 10 cC, 50 cC, whole °F, with `R` and `tol` matched and mismatched | what P3 means for the deadband and for I7 |
| `lag` | write lag 0 to 120 s against `G` 30 to 180 s | what P9 means for `G` |
| `poll` | poll 15 to 120 s | D11, P8 |
| `sensors` | 1 to 8 sensors, cloud delay, outage length, `S` 600 to 3600 | the stale timeout; how few sensors still help |
| `attic` | attic gain 0 to 6 °C with the attic sensor in or out | Q6: is the clamp too small when the attic runs hot? |
| `occupancy` | the three behaviours | D16 |

Each table goes into `results/comfortsim.md` and its conclusion into §8 here. The thermal model is a model: the study ranks options and finds cliffs; it does not predict this house.

## 8. Findings

### 8.1 The core, revision 1 (2026-12-18, #3)

Built: the reference model, the GPU port, the judge, the 15 mutations and the tests (`results/comfortsim.md` in the toolkit has the tables and trimmed traces). Not built yet: the thermostat's `state`, the outcomes of §7, `--study`, `--bench`, and the trace fixture. Simplified against §3: no hour bias in occupancy, limits drawn in 100 cC steps and not on the device grid, triangular noise, at most four writes in flight, a restart loses the sensor readings.

- **Parity**: the port and the reference agree event for event and counter for counter (160 trials of 24 h with every mutation mixed in, 464,832 events).
- **Mutations**: 15 of 15 trip the invariant they name.
- **Speed**: 150,000 trials of 24 h in 107 s on the GPU in one turn.
- **The clean engine is not clean.** In a quiet world (no write lag, failed writes, thermostat schedule, Control4 changes, restarts, tight presets or whole-°F grid) revision 1 breaks none of I1 to I10. In the full world only I4 holds everywhere. Each family of breaks was traced to a rule of design §4 with a minimal trial; they are the contract's, not the models'. This is what the simulation is for.

| # | Finding | Breaks | Proposed in design §4.7 |
|---|---|---|---|
| F1 | `send` keeps the delta only in auto. A thermostat that keeps it in every mode pushes the other setpoint (a manual change nobody made) or refuses the write (lost and re-sent without end: 8.5 M re-sends in the clean run) when the targets are closer than the delta | I7, I9, I2, I5, I8 | E13; probe P12 outside auto |
| F2 | A send while a write is pending replaces `prev` with unconfirmed values, so a poll that still shows the values before both reads as a manual change. Any write lag of 10 s or more with a Control4 action inside it does this | I7 | E14 |
| F3 | A write that lands after it was judged lost, when the re-send carried other values, reads as a manual change | I7 | E14; `G` above the worst lag of P9 |
| F4 | A restart forgets `last_offset_write`, and the sensor readings: the first poll has no average, the fail-safe writes the offset away at once, and it comes back one report later | I3, two needless writes | E15 |
| F5 | Rounding after the clamp leaves a limit that is not a grid point (all on the whole-°F grid) | I1 | E1 (found by the research too, row T28) |
| F6 | A wall press and then a Control4 change, both while offline: at reconnect the press is added on top of the later Control4 targets | I6, I9 | E16 |
| F7 | A wall press while a driver write is in flight: the write lands over it and reads as a second manual change | I7 | E14 |

Literal readings taken where §4 is open, which the Lua must match (the toolkit's results file, finding 8): step 2 classifies both setpoints before acting, and a lost judgment in a poll defers a manual change on the other setpoint to the next poll; "synced" and "online" are one flag; before the first poll the mode counts as not off, limits are unknown and the delta is 0; samples at exactly `now - W` are kept; a write carries only the setpoints that changed. Revision 2 (design §4.3, §4.4) replaces them: every write carries both setpoints, the chain and its base replace the two-pass reading of step 2, and nothing uses the mode, the limits or the delta before the first poll.

The thermostat's own schedule, on in a fifth of the trials, is simply another writer: every schedule point becomes a manual change and fights Control4's presets. No rule is needed beyond D4 (it stays off) and the detection of design §7.

### 8.2 Revision 1 on the thermostat as measured (2026-12-18, #3)

The measured profile of §3.2.1 is in both models (`--profile measured|wide|mixed`; mixed is 70% measured). Parity holds on both profiles, 15 of 15 mutations trip, and a test checks the measured thermostat's refusals, pushes and whole-write judging. A clean run of 150,000 trials of 24 h, trials with at least one break:

| | measured (105,000) | wide (45,000) |
|---|--:|--:|
| I1 | 708 | 620 |
| I2 | 4,279 | 7,671 |
| I3 | 15,979 | 9,154 |
| I4 | 0 | 0 |
| I5 | 1,962 | 2,722 |
| I6 | 5,645 | 9,552 |
| I7 | 11 | 19,548 |
| I8 | 9 | 65 |
| I9 | 4,885 | 17,974 |
| I10 | 0 | 141 |
| device race / false lost | 0 / 0 | 2,715 / 13,075 |

What the measurement changed:

- **F2, F3 and F7 are gone** on this thermostat: with no write lag there is no write in flight to confuse with a person. False manual changes (I7) fall from 43% of trials to 0.01%; those 11 trials are not traced yet. The rules for them (design §4.7 E14) stay, for a firmware that behaves differently.
- **F1 mostly goes**: the gap is enforced only in auto. What is left is targets set closer than the gap in auto, where keeping the gap moves cool far from the person's target (I2): design §4.7 E10 is the rule for it.
- **F4 and F6 stay** as they were (a restart's pacing and sensors; changes while offline).
- **F5 is worse**: two of the real limits are not whole °F, so a value rounded past one is refused, and revision 1 sends it again at every poll.

Two findings that only the measured thermostat shows:

| # | Finding | Breaks | Proposed in design §4.7 |
|---|---|---|---|
| M1 | `written` keeps the driver's whole-°F value while the thermostat holds it in tenths (78 °F is 2556 sent, 2560 held). Each wall press is then measured from the driver's value, so up to 5 cC of rounding is added to the person's target at every press, and it adds up | I6, I9 | E17 |
| M2 | With no fresh sensor, an offset smaller than the deadband is never written away, and the next target is sent with it. One °F held in tenths can be 57 cC, one more than the band I5 allows | I5 | E18 |

Assumed where §3.2.1 was open, until measured: limits are checked on the value in tenths; a push goes to the nearest whole °F that keeps the gap; a press or push past a limit is refused; other writers follow the API's rules; "too many requests" right after a write is not modelled apart from the 0 to 2% of polls.

### 8.3 Revision 2, stage A, first run (2026-12-18, #15)

Design §4 as merged that day, in both models, with eleven of §9.1's worlds (`refuse_writes`, `reboot_sentinel`, `power_cut`, `persist_lag`, `restore`, `state_lost`, `auto_targets`, `stall`, `clock_jump`, `replay`, `replace`); not yet `second_engine`, `unit_flip`, `aux_stage`. Parity holds (24 trials of 6 h with every world and mutation on: 11,888 events, no difference). 23 of 23 mutations trip in the mutation run, three of them weakly (`chain_not_persisted`, `round_after_clamp`, `wall_clock`); the suite's own test of `round_after_clamp` fails, because its world is too rare (its trials need a limit off the grid). A clean run of 150,000 trials of 24 h, trials with at least one break, beside revision 1 (§8.2); about half of revision 2's trials carry a new world, so the rows are not like for like:

| | rev 2 measured | rev 2 wide | rev 1 measured | rev 1 wide |
|---|--:|--:|--:|--:|
| I1 | 0 | 0 | 708 | 620 |
| I2 | 3,077 | 3,514 | 4,279 | 7,671 |
| I3 | 89 | 59 | 15,979 | 9,154 |
| I4 | 0 | 0 | 0 | 0 |
| I5 | 1,852 | 2,802 | 1,962 | 2,722 |
| I6 | 4,149 | 6,162 | 5,645 | 9,552 |
| I7 | 2,918 | 11,180 | 11 | 19,548 |
| I8 | 31 | 8 | 9 | 65 |
| I9 | 11,268 | 13,653 | 4,885 | 17,974 |
| I10 | 8,388 | 3,512 | 0 | 141 |
| I11 | 15 | 92 | | |
| I12 | 0 | 0 | | |
| I14 | 0 | 0 | | |

What holds: the limits (I1), the pacing (I3, all that is left is one world), no write while unsynced (I4), implausible polls (I12), the step limits (I14). What does not, each traced to a rule with a minimal trial (the toolkit's results file has them), and what the contract did about it the same day:

| # | Finding | Breaks | Design §4 now |
|---|---|---|---|
| R1 | State lost and the mirror "too old": the first poll takes the shifted setpoints as the targets. The mirror's age was the time since the last target change, which says nothing | I10 (11,757 of 11,900), I9, I2 | The mirror has no age. On doubtful state the targets are kept when the thermostat's setpoints are within the clamp of them, and the offset is rebuilt (E6, poll step 2) |
| R2 | `saved_at` moved only on a change, so an engine that ran quietly for six hours started "from old state", dropped its chain, and read its own last write as a manual change | I7 | `saved_at` is refreshed hourly; a start on old state never reports a manual change (E6) |
| R3 | A start without persisted state left the pacing unset | I3 (all 148) | `start` sets `last_offset_write` in every case |
| R4 | Persist lag: a wall change adopted and then lost from disk comes back as "origin unknown" when small (the targets stay wrong), or as a second manual change when large (right, and counted against I7 by the judge) | I9, I7 | The trade E6 states; the judge no longer counts the second report; the next run counts each outcome |
| R5 | A failed write and a wall press in one poll tie on the base; the newest entry won, and a press on heat was booked on cool | I6, I9 | On a tie, the candidate whose difference lies on the setpoint the mode uses goes first |
| R6 | While the thermostat refuses writes, the fail-safe cannot write the offset away | I5 | The world's doing; I5 now reads "taking writes" |
| R7 | A new pick cleared the refusal count and the judge did not | I11 | A new pick starts I11's count |
| R8 | The wide profile's thermostat keeps the gap in every mode and pushes the other setpoint (revision 1's F1) | I7 on wide (about 80%) | On the wire the gap is kept in every mode: outside auto the setpoint the mode does not use gives way (E13) |

The 18 places where the text was open or contradictory are answered in design §4.4 (the same pull request): the first poll syncs too; a refusal starts its own count; `req_mode` ends only with its own entry; when a suspension's six hours are counted; a mode changed by someone else sends the setpoints again.

Not traced yet: the breaks in trials with no world at all (2,096 trials: I2 11, I5 24, I6 26, I7 35, I9 54), which matter most; I8; the wide profile's I11. Not exercised by any world: the suspension and `resume`, `return_to_targets`, `take_targets`.

### 8.4 Revision 2, stage A, second run (2026-12-18, #15)

Both models carry the answers of §8.3, and a twelfth world, `actions` (the driver's actions "Take targets from the thermostat" and "Return the thermostat to my targets", one of each in 5% of trials). Still not built: `second_engine`, `unit_flip`, `aux_stage`, and so not `static_grid` and `no_fight_detector`; the suspension is exercised only by chance and `resume` not at all. Parity holds on the CPU (24 trials of 3 h with every world and mutation on: 5,517 events, no difference); the port on the GPU was compared with its own eager run, not with the reference. 23 of 23 mutations trip in the suite's run (256 trials of 24 h each); the short table of 41 trials misses `wall_clock`. The suite passes (11 tests) and takes 8 to 14 minutes with the host's load, which is too long to run at every change.

The clean run, 150,000 trials of 24 h, trials with at least one break; "plain" is the 2,004 trials with no world, no lag above `G`, no failure, no schedule and no tight presets:

| | measured | wide | first run measured | first run wide | plain | first run plain (2,096) |
|---|--:|--:|--:|--:|--:|--:|
| I1, I3, I4, I12, I14 | 0 | 0 | 89 (I3) | 59 (I3) | 0 | 0 |
| I2 | 1,919 | 921 | 3,077 | 3,514 | 4 | 11 |
| I5 | 1,016 | 378 | 1,852 | 2,802 | 8 | 24 |
| I6 | 9,139 | 2,830 | 4,149 | 6,162 | 68 | 26 |
| I7 | 20 | 847 | 2,918 | 11,180 | 0 | 35 |
| I8 | 32 | 6 | 31 | 8 | 0 | 0 |
| I9 | 8,722 | 4,144 | 11,268 | 13,653 | 17 | 54 |
| I10 | 306 | 113 | 8,388 | 3,512 | 0 | 0 |
| I11 | 4 | 2 | 15 | 92 | 0 | 0 |

What the answers of §8.3 bought: the pacing holds everywhere (I3 is 0); a quiet house reports no manual change that nobody made (I7 plain 0, measured 20 in 105,002); a restart no longer moves the targets (I10 from 11,900 to 419). What rose: I6 on the measured thermostat, which is finding P2 below, an effect of §8.3's own answer R8.

The plain trials' breaks were traced first, one minimal trial each (the toolkit's results file has them). All three are places where the rule and the judge disagreed, or where the rule was wrong on a target off the grid:

| # | Finding | Breaks | Design §4 now |
|---|---|---|---|
| P1 | Offline, Control4 sets targets and then a person presses at the wall. "Changed while offline" keeps Control4's targets (E16), and the judge kept measuring against the wall's | I2, I9 | The rule stands. §4.5 defines the person's target for the judge: where the contract decides between two sources, the judge follows it, in I2, I5, I6 and I9 |
| P2 | Outside auto, the setpoint the mode does not use gives way to keep the gap on the wire (E13), and the judge read that as undoing a person's change to it. Most of plain I6 (63 of 68 on the measured thermostat) | I6 | I6's "never undone" is judged on the setpoints the mode uses; the target keeps the person's value and I9 still judges it |
| P3 | A target that Control4 set between two whole °F (19.7 °C shows as 67 °F), then one press up at the wall: the target became 20.3 °C, whose grid point is 69 °F, while the wall shows the 68 °F the person pressed to. Nothing was sent, and the fail-safe's end state was a step off | I5 | A manual change moves the target by as many grid steps as the wall moved (`gmove`, §4.1), so on whole °F the target ends on the whole °F the wall shows |

The start on lagged state (`persist_lag`: the last persisted change never reached the disk), counted at the first poll after a start on state under six hours old:

| Outcome | measured | wide |
|---|--:|--:|
| "origin unknown", and it was the driver's own write (right) | 262 | 223 |
| "origin unknown", and it took a person's or Control4's lost change for offset (wrong) | 1,556 | 718 |
| "manual change", and it was a lost change (right) | 1,702 | 563 |
| "manual change", and it was the driver's own write (wrong) | 11 | 10 |

So in these draws E6's fresh-start rule is right when it says "manual change" (99%) and wrong four times in five when it says "origin unknown". How often each side comes up depends on how many changes people make against how many offset writes the driver makes, and the draws have people changing setpoints up to eight times a day; the cost of either error is bounded by one offset step plus a grid step (about 3 °F). The rule is not changed here. Two things decide it before G1: the controller check of whether persisted state can lag at all (#16), and a study sweep of the rule's window against the rate of people's changes (§9.4, `origin`).

The other answers (design §4, the same pull request): a doubtful start that takes the thermostat's setpoints clears the doubt, and so does `take_targets`; "the hold" in the start rules is the override flag; the base tie uses the poll's mode; the hourly write is the whole table (the model's `persist_lag` loses everything since before the last change, which is the harsher reading); "taking writes" in I5 is outside a refusal and outside E4's back-off. A start with neither persisted state nor the mirror is a new install: the thermostat's setpoints become the targets, an offset that was in them stays (at most the clamp plus a grid step), and the judge follows (that was most of `state_lost`'s I9 and I2: 7,176 and 2,204 trials).

Not traced yet: I10 under `replay` (338 trials), I8 (38), I11 (6), and the wide profile's remaining I7 (847, mostly with a write lag above `G`). One GPU turn took about 180 s at 8,000 trials on a loaded host; the default goes to 3,000.

### 8.5 Revision 2, stage A, third run (2026-12-19, #15)

Both models carry the answers of §8.4, and the three worlds that were missing: `second_engine` (another writer that puts the driver's writes back, or changes a setpoint twelve times an hour; half of its trials send `resume`), `unit_flip` (the wall changes to Celsius) and `aux_stage` (auxiliary heat runs while the heat setpoint is 2 to 4 °F above the reading; its minutes are counted). Parity holds on the CPU (26 trials of 2 h with every world and mutation on: 3,958 events, no difference) and now on the GPU against the reference too. 25 of 25 mutations trip, `static_grid` and `no_fight_detector` among them; `chain_not_persisted` trips weakly (6 trials in 200). The suite passes (11 tests, about 8 minutes).

The clean run is 60,000 trials of 24 h (the first 60,000 scenarios of the earlier runs), trials with at least one break; the second run's column is its 150,000 scaled to 60,000:

| | measured | wide | second run, scaled | plain (701) |
|---|--:|--:|--:|--:|
| I3, I4, I12, I14 | 0 | 0 | 0 | 0 |
| I1 | 1 | 0 | 0 | 0 |
| I2 | 123 | 105 | 1,136 | 0 |
| I5 | 257 | 151 | 558 | 0 |
| I6 | 503 | 418 | 4,788 | 1 |
| I7 | 10 | 368 | 347 | 0 |
| I8 | 11 | 3 | 15 | 0 |
| I9 | 1,452 | 887 | 5,146 | 3 |
| I10 | 112 | 41 | 168 | 0 |
| I11 | 2 | 0 | 2 | 0 |

A quiet house: of the 1,818 plain trials of the 150,000 scenarios, I2 breaks in 1, I6 in 2, I9 in 4, and nothing else. They are one family, Q1 below.

| # | Finding | Breaks | Design §4 now |
|---|---|---|---|
| Q1 | A change at the wall in the seconds between a planned restart and its first poll, small enough to be one offset step, is read as "origin unknown" and taken for offset | I6, I9 (the plain trials' last family) | It is E6's stated cost, which I6 excepted only for "while the driver was not running"; the exception now runs to the first poll after the start. The rule itself is the open question below |
| Q2 | The lagged or old table carries an older `last_occurrence`, so the proxy's replay of the newest scheduled occurrence is new to the engine: it is applied and clears a hold set after the save | I10 (128 of 153 trials are in `replay`) | Stands: the engine cannot tell it from an occurrence it missed. I10 says so, and the run counts it apart |
| Q3 | A write lost from disk that lands after the first poll (write lag above `G`) is read as a manual change | I7 on the wide profile (247 of 368) | Stands: only a thermostat slower than `G` shows it |
| Q4 | The judge took "in flight" as a write the world had not landed; the engine sends over a write that the thermostat silently dropped, which is right | I8 | I8 defines "in flight" from the driver's side |
| Q5 | While suspended, Control4's own target writes still go out and the second writer puts each back; the `drift` counter counted those | `drift` (4 trials) | The detector worked. `drift` counts put-backs of offset writes only (§9.2) |

**The fresh-start rule (E6) is the largest source of what is left**: `persist_lag` holds 1,722 of the 2,339 trials that break I9, 492 of 921 for I6 and 169 of 378 for I7. Its outcomes at the first poll, in trials: "origin unknown" right 203, wrong 910; "manual change" right 905, wrong 11. And Q1 shows the other side: when persisted state does not lag, the driver's own writes are all in the chain, and the rule can only take a person's change for offset. So the rule earns its place only if a controller can lose the last save, and then only if the driver's own writes are lost more often than people's changes. The next run measures the same scenarios with the rule switched off (§9.4 `origin`); the controller check is #16. The choice goes to G1 with both numbers.

Also answered (the same pull request): `resume` with nothing suspended does nothing; I6's judgment ends at the next write; every "targets taken from the thermostat" re-bases the judge's target, and one with no cause is an I10 break.

Not traced: I1 (1 trial, with `unit_flip` and `replay`), which must be 0; I11 (2 trials); I5 under `replace` (134 of 3,032 trials) and `second_engine` (89); what breaks I2, I6 and I9 outside `persist_lag`. The suspension's end after six hours runs by construction and has no counter yet.

**Speed.** This run made 370 trial-hours a second, against about 2,100 in the first run: the GPU is nearly idle (41 MiB) and the cost is the per-tick overhead, which small chunks multiply; a GPU turn still took about 195 s. The fix is to cut a run by simulated time, not by trials: large chunks, each GPU turn a slice of the day. It comes before the study, which needs many runs.

### 8.6 Revision 2, stage A, fourth run (2026-12-19, #15)

**Speed.** A run is now cut by simulated time: one chunk holds every trial, each GPU turn runs whole simulated hours for at most 80 s, and the state goes to the host between turns. 60,000 trials of 24 h take about 330 s in four turns (4,100 to 4,700 trial-hours a second, against 370 in the third run), and the result is identical, trial for trial, to the run cut by trials. Parity holds on the CPU with the fresh-start rule on and off (8,003 and 8,011 events, no difference). 25 of 25 mutations trip; `chain_not_persisted` now trips in 131 of 256 trials. The suite passes (11 tests) in a little over 5 minutes (315 s).

**The fresh-start rule, on and off.** The same 60,000 scenarios with the rule of E6 as written (`origin` `step`) and without it (`off`), trials with at least one break:

| | measured, rule on | rule off | wide, rule on | rule off | plain, rule on | rule off |
|---|--:|--:|--:|--:|--:|--:|
| I1, I3, I4, I8, I12, I14 | 0 | 0 | 0 | 0 | 0 | 0 |
| I2 | 123 | 64 | 105 | 98 | 0 | 0 |
| I5 | 169 | 123 | 115 | 95 | 0 | 0 |
| I6 | 469 | 287 | 390 | 319 | 1 | 0 |
| I7 | 10 | 98 | 367 | 447 | 0 | 0 |
| I9 | 1,452 | 860 | 887 | 639 | 3 | 0 |
| I10 | 33 | 33 | 11 | 11 | 0 | 0 |
| I11 | 2 | 2 | 0 | 0 | 0 | 0 |

At the first poll after a start on lagged state (`persist_lag`, 9,023 trials), in trials:

| Outcome | rule on | rule off |
|---|--:|--:|
| "origin unknown", the driver's own write (right) | 203 | 0 |
| "origin unknown", a person's or Control4's lost change taken for offset (wrong) | 910 | 0 |
| "manual change", a lost change (right) | 905 | 1,756 |
| "manual change", the driver's own write (wrong) | 11 | 177 |

In the 50,977 trials without `persist_lag` the rule can only cost, and it does: I6 breaks in 377 trials with it and 321 without, I9 in 617 and 445, and I7 is the same (208 and 210). With `persist_lag` the rule trades 910 wrong "origin unknown" for 166 more wrong "manual change". So in these draws the rule loses on both sides. What the draws cannot say is the mix in a real house, where the driver's offset writes may outnumber people's changes by more than they do here; a third form of the rule, `both` (design §4.2: the rule applies only when both setpoints moved the same way, as a write of the driver's moves them and a press at the wall outside auto cannot), is built and run next, and the three go to G1 together with the controller check (#16).

**What the traces found**, one minimal trial each (the toolkit's results file has them):

| # | Finding | Breaks | Design §4 now |
|---|---|---|---|
| S1 | A unit change at the wall, then a Control4 change before the next poll: the driver writes on the grid it last saw, and the judge checked the new one | I1 (the one trial of §8.5) | The judge: I1 is judged on the grid of the units the last poll reported. I1 is 0 |
| S2 | E4 counted lost writes per value, so two values lost in turn kept the count at 1 and the back-off never started | I11 | Lost writes are counted in a row, whatever the values; in back-off nothing is sent and the offset is held; only something new to send starts the count again |
| S3 | A new thermostat was written to at the poll that found it, and the judge counted that poll against the fail-safe | I5 under `replace` (134 trials to 10) | The judge: a replaced thermostat starts I5's clock |
| S4 | While suspended the offset stays on the thermostat when the sensors die, for up to six hours | I5 under `second_engine` (81 trials) | The fail-safe writes the offset away during a suspension too |
| S5 | A start on the mirror alone did not know which scheduled occurrence was applied, so the proxy's replay replaced a later hold | I9, I6 under `replay` (246 of the 617 I9 trials without `persist_lag`) | `last_occurrence` is in the mirror; a replay applied on lagged or old state re-bases the judge's target |
| S6 | Control4 set targets and the thermostat's schedule moved the setpoints while the polls were implausible; the judge excepted E16 only when the wall change came first | I6 | The judge: E16's exception holds in either order, for any stretch in which the driver was not synced |
| S7 | A second writer that puts every write back was not suspended after two put-backs when a Control4 change went out between an offset write and its put-back: the count was cleared at the driver's next write, and the put-back then matched no "last write". The targets moved 0.3 °C at each put-back, three times in 50 minutes | `drift` (3 trials) | A put-back counts against any of the driver's writes of the last `P`; the count clears only when an offset write has stood for `P` |

S7 was first reported as "the write was still in the chain"; replaying the trial with every poll printed shows the write confirmed 10 s after it was sent, and the count cleared by the Control4 write between.

Not built: `limits_f` beyond the fixed limit of `round_after_clamp`. Not verified: parity on the GPU with the rule off; the wide profile's breaks with a write lag above `G` (I7 204 trials without `persist_lag`, I2 under `state_lost`), which stand as §8.5's Q3.

### 8.7 Revision 2, stage A, fifth run (2026-12-19, #15)

Both models carry the answers of §8.6. Parity holds on the CPU for the three forms of the fresh-start rule (7,862 events each, no difference) and on the GPU for two; it found one fault of the third run's reference (the second engine was treated as a writer at the wall), now fixed. 25 of 25 mutations trip. The suite passes (11 tests, 202 to 218 s).

**The fresh-start rule, three ways**, over the same 60,000 scenarios of 24 h, trials with at least one break on the measured thermostat (41,931 trials; 35,725 without `persist_lag`):

| | `step` | `both` | `off` | without `persist_lag`: `step` | `both` | `off` |
|---|--:|--:|--:|--:|--:|--:|
| I1, I3, I4, I8, I12, I14 | 0 | 0 | 0 | 0 | 0 | 0 |
| I2 | 89 | 30 | 30 | 11 | 5 | 3 |
| I5 | 116 | 71 | 69 | 50 | 43 | 43 |
| I6 | 426 | 239 | 244 | 143 | 111 | 108 |
| I7 | 10 | 14 | 98 | 4 | 4 | 4 |
| I9 | 1,307 | 684 | 713 | 250 | 147 | 138 |
| I10 | 24 | 24 | 24 | 0 | 0 | 0 |
| I11 | 1 | 1 | 1 | 1 | 1 | 1 |

At the first poll after a start on lagged state, all 60,000 trials, in trials:

| Outcome | `step` | `both` | `off` |
|---|--:|--:|--:|
| "origin unknown", the driver's own write (right) | 204 | 158 | 0 |
| "origin unknown", a lost change taken for offset (wrong) | 912 | 86 | 0 |
| "manual change", a lost change (right) | 907 | 1,682 | 1,760 |
| "manual change", the driver's own write (wrong) | 11 | 21 | 178 |

`both` is wrong in 107 trials, `step` in 923, `off` in 178, and the plain trials are clean under `both` and `off`. `both` is the contract's value now (design §4.2), still for the owner to confirm at G1. The fight detector holds on the measured thermostat (`drift` 0).

**What is left under `both`**, on the measured thermostat without `persist_lag`, traced with every poll printed (the coordinator's own replays; the toolkit's `build/trace_mine_*.txt`):

| # | Finding | Breaks | Now |
|---|---|---|---|
| U1 | A start on old state (a stall of hours) keeps the targets and takes any difference inside the clamp for offset, also one that only one setpoint shows, or two in opposite directions | I9, I6 under `stall` (52 and 31 trials) | Design: under `both` a doubtful start keeps the targets only when both setpoints are shifted together; otherwise it takes the thermostat's |
| U2 | A write refused before a restart was forgotten: `dirty` is not persisted, and after the start the thermostat's setpoints are simply what it holds | I5 under `refuse_writes` (20 of 43) | Design: every start sets `dirty`; the first poll sends only when the thermostat does not hold what the engine wants |
| U3 | A write judged lost stayed a candidate for the base. A press at the wall that landed nearer to the lost write's value than to the held one was measured from the lost write: the wrong direction, and the count of lost writes was cleared, so the same values went out a fourth time | I11, I6 | Design: a lost entry is a candidate only when the poll shows its values |
| U4 | A Control4 target change and a switch to off inside one poll: the off write was recorded with the held values, not with those of the write still in flight, and the poll after read the difference as a manual change | I7 | Design: when the mode is off the wants are `written` |
| U5 | A wall change and a Control4 change inside one poll interval: the driver's write goes over a change it never saw, or the change is added on top of the Control4 target | I9, I6 in trials with no world (13 and 11), and under `second_engine` | The judge: a race no rule can settle, counted apart as `c4_race` |
| U6 | In auto, a setpoint that gave way by one grid step to keep the gap stays there after a press at the wall takes the gap away, until the next write | I5 in trials with no world (3) | The judge: in auto I5 allows one grid step |
| U7 | A press up and a press down at the wall while offline: the judge moved its target twice and landed on the grid, the driver saw no change | I6 under `refuse_writes` | The judge: a wall change is judged at the poll that shows it, by the net change |
| U8 | After a unit change to Celsius the world pushed the other setpoint in auto to a whole °F, which is off the Celsius grid | I5 under `unit_flip` (16) | The world: a push lands on the thermostat's current grid |
| U9 | Under `both`, a press in auto that pushes the other setpoint moves both the same way and is taken for offset when it falls around a restart | I9 under `auto_targets` (30) | Stands: the stated cost of `both` (design §4.7 E6) |

Not built: I11's count starting again on new limits or a new delta (no world changes them yet), `limits_f`. The wide profile's breaks with a write lag above `G` stand as §8.5's Q3.

### 8.8 Stage A closed, stage B first run (2026-12-19, #15)

**Stage A.** Both models carry the answers of §8.7 (U1 to U8; `origin` is `both`). Parity holds on the CPU for the three forms of the fresh-start rule and on the GPU for `both`. Two faults of the simulation itself were found and fixed: the state that moves between the GPU and the host could hand back the wrong tensor (a memo keyed by an identity that was reused), and a graph run did not copy back the sensor manager's state. The runs of §8.6 and §8.7 were made before the first fix and were not repeated; the tables below are from the fixed code.

**Stage B, what is built.** Design §5.2 in a reference and a port, each written on its own (`report`, `occupancy`, `unavailable`, `tick`, `average`, `start`, the configuration, what persists). Sensor draws: `resend`, `bad_value`, `wrong_scale`, `drift_death`, `flap`, sensor state across restarts, stale occupancy, `zero_weights`. The judge: I13 and the sensor half of I12. The five sensor mutations. Parity with the sensors on: CPU 93 trials of 4 h (29,509 events) and 62 of 3 h, GPU 31 of 1 h, no difference. 30 of 30 mutations trip their check. The suite passes (12 tests, 235 to 284 s).

Not built: the draws `low_noise`, `quantized`, `register`, `closed_room`, `window`, `feels_like`, cloud loss for days, `pet`, `blind`, `flap_occ`; the events "slot stale" and "too few sensors" in the trace; more than one preset. The reference has no sensor world of its own: it replays the port's deliveries, so parity checks the two managers on the same input, not two worlds.

**The clean run with the sensors on**, 60,000 trials of 24 h, `origin` `both`, trials with at least one break:

| | measured (41,931) | measured without `persist_lag` (35,725) | wide (18,069) | plain (702) |
|---|--:|--:|--:|--:|
| I1, I3, I4, I8, I12, I14 | 0 | 0 | 0 | 0 |
| I2 | 25 | 5 | 77 | 0 |
| I5 | 37 | 17 | 56 | 0 |
| I6 | 178 | 61 | 252 | 0 |
| I7 | 10 | 0 | 361 | 0 |
| I9 | 596 | 96 | 489 | 0 |
| I10 | 78 | 47 | 23 | 0 |
| I11 | 0 | 0 | 2 | 0 |
| I13 | 287 | 250 | 121 | 1 |

Counted apart on the measured thermostat: 283 trials with a race inside one poll interval (`c4_race`), the fresh start's outcomes under `persist_lag` ("origin unknown" right 92, wrong 48; "manual change" right 1,176, wrong 10), `drift` 0.

**I13, traced** (the coordinator's replays of three trials with the sensor judge's view printed; the first run's own trace showed only the engine). V1 and V2 were each seen in a trial; V3 follows from the rule's text and was not separated from V2 in a trace. The one break in a plain trial is not traced.

| # | Finding | Breaks | Design §5.2 now |
|---|---|---|---|
| V1 | After a stall the engine's clock is behind real time by what it did not count, and the sensors' ages were measured on that clock: a slot stayed occupied longer than `S` (seen: 1,850 s in real time, 1,530 s on the engine's clock), and a reading's age is on the same clock | I13 under `stall` (131 of the 250 without `persist_lag`) | `gap`: the uncounted part of a gap is added to every slot's ages, and the sources are asked |
| V2 | The thermostat's lowest and highest reading since a slot's last change were not persisted, so after a restart a dead sensor whose value is re-sent came back into the average until the thermostat had moved by `Ds` again (seen: back in at the restart, 7.5 h after its last change) | I13 in trials with no world | They are persisted with the slot |
| V3 | A dead sensor whose value is re-sent, in a house whose thermostat reading does not move by `Ds`: nothing tells it from a steady room, and the judge counted it at `Ts` | I13 | The judge: I13 counts it only once the reading has moved by `Ds` |

The answers to the nine places §5.2 was open (design, the same pull request): `tick` runs before `average`; the thermostat's reading is that of the last processed poll; the outlier test uses one set for every slot; ages at a start are counted from the save; a negative age is unknown. With the stuck exclusion off, which is the default, a dead sensor behind a source that keeps re-sending its last value stays in the average for good: that is §5.1's choice (flag, do not exclude), and whether the default should be on is a question for the study's `safeguards` sweep and G1.

Not traced yet: I10 (47 trials on the measured thermostat without `persist_lag`, most under `auto_targets`), I9 and I6 under `refuse_writes`.

### 8.9 Stage B second run (2026-12-19, #15)

Both models rebuilt on §8.8's answers: `gap`, the persisted range, I13 as restated, and the counter `resend_kept`. Two new mutations (the gap not applied, the range not persisted); 32 of 32 trip. Parity after the last judge fix: CPU 66 trials of 3 h (14,862 events), GPU 31 of 1 h, no difference. The suite passes (12 tests, 219 s).

60,000 trials of 24 h, `origin` `both`, sensors on, trials with at least one break:

| | measured (41,931) | measured without `persist_lag` (35,725) | wide (18,069) | plain (702) |
|---|--:|--:|--:|--:|
| I1, I3, I4, I8, I12, I14 | 0 | 0 | 0 | 0 |
| I2 | 25 | 5 | 79 | 0 |
| I5 | 37 | 17 | 57 | 0 |
| I6 | 164 | 49 | 247 | 0 |
| I7 | 10 | 0 | 361 | 0 |
| I9 | 572 | 75 | 481 | 0 |
| I10 | 78 | 47 | 23 | 0 |
| I11 | 0 | 0 | 2 | 0 |
| I13 | 127 | 109 | 54 | 0 |
| `resend_kept` (not a break) | 450 | 379 | 205 | 0 |

I13 without `persist_lag` fell from 250 to 109, 97 of them under `stall`. The traces now print every poll with each slot's state on the engine's clock and in real time; the coordinator read them, and replayed one trial in full for W2.

| # | Finding | Breaks | Design now |
|---|---|---|---|
| W1 | A message that waited through a stall is processed after `gap` has aged the slots, and counted as new: a dead sensor's last report 5,350 s old, an occupancy report 19,760 s old | I13 under `stall` (97) | §5.2 `gap`: until the next tick a report or occupancy message is recorded as of `now - lost`; the sources are asked at that tick |
| W2 | A press in auto that pushes the other setpoint moves the two by different amounts (cool three steps, heat two), so the targets ended 3 °F apart with `delta` at 3.6 °F, and stayed so until the next send, which was the one a restart makes: the restart then moved a target | I10 (47, most under `auto_targets`) | §4.4 step 3: a manual change sets `last_moved` and, in auto, restores the gap in the targets at that poll, with no write |
| W3 | A write in flight landed, and another writer moved one setpoint within the same poll interval: the smallest total difference chose the values held before the write, so the driver's own change of the other setpoint was read as a manual change | I6, I9 under `refuse_writes` (one trial traced) | §4.4 step 3: the base is the candidate that differs on the fewest setpoints, then the smallest difference |
| W4 | The judge moved a whole-°F target on a wall change whose net was zero | I6, I9 (one trial traced) | A fault of the judge, fixed in the models |

Not built yet: the remaining sensor draws and trace events of §8.8, and a sensor world of the reference's own.

### 8.10 Stage B third run (2026-12-19, #15)

Both models rebuilt on §8.9's three answers, with a mutation for each; 35 of 35 trip (the one for the gap restored after a press in auto is weak, 14 of 256 trials, because the thermostat keeps its own gap). Parity: CPU 72 trials of 3 h (17,192 events), GPU 36 of 1 h, no difference. The suite passes (12 tests, 424 s on a loaded host).

60,000 trials of 24 h, `origin` `both`, sensors on, trials with at least one break (in brackets: §8.9):

| | measured (41,931) | measured without `persist_lag` (35,725) | wide (18,069) | plain (702) |
|---|--:|--:|--:|--:|
| I1, I3, I4, I8, I12, I14 | 0 | 0 | 0 | 0 |
| I2 | 24 (25) | 4 (5) | 82 (79) | 0 |
| I5 | 36 (37) | 17 (17) | 57 (57) | 0 |
| I6 | 153 (164) | 40 (49) | 250 (247) | 0 |
| I7 | 11 (10) | 0 (0) | 344 (361) | 0 |
| I9 | 560 (572) | 66 (75) | 478 (481) | 0 |
| I10 | 33 (78) | 4 (47) | 13 (23) | 0 |
| I11 | 0 | 0 | 2 (2) | 0 |
| I13 | 61 (127) | 50 (109) | 26 (54) | 0 |

| # | Finding | Breaks | Now |
|---|---|---|---|
| X1 | A message that reached the driver while it was down is processed at the start and counted as new (an occupancy report 1,950 s old in real time, 1,080 s by the manager) | I13 (two trials traced) | Design §5.2 `start`: as after a gap, a message processed before the first tick is recorded as of `now - age`; the sources are asked at that tick |
| X2 | Targets that Control4 left closer than `delta`, with no send before a restart, are pushed apart by the first send after it | I10 (4 on the measured thermostat without `persist_lag`) | I10 allows that push: it was owed before the restart |
| X3 | The new base rule made six trials worse on I2 or I6 and better on I7. Replayed under both rules by the coordinator (trial 1124): a slow write was in flight when a person pressed heat up 2 °F. The smallest sum read the poll as the write landed and both setpoints moved one step, a wrong target, and then reported the late landing as a second manual change (I7). The fewest setpoints read it as the press it was. The breaks under the new rule come from the judge, which dropped the press when the late write overwrote the thermostat, although a poll had shown it and the driver had adopted it | I2, I6 (judge) | The rule stands. `device_race` (§5): a press is dropped by the judge only when no poll showed it before the write landed |
| X4 | "Origin unknown" took a press made 10 s after a restart, in auto, where the thermostat moved both setpoints | I9, I6 (one trial) | The stated cost of `both` (U9) |

Not traced to its cause: one I9/I6 trial under `replace` (the event lies before the printed lines). Not built yet: the remaining sensor draws and trace events of §8.8, and a sensor world of the reference's own.

### 8.11 Stage B fourth run, and the remaining sensor draws (2026-12-19, #15)

Both models rebuilt on §8.10's answers, with a mutation for the message queued at a start; 36 of 36 trip. The judge keeps a press that a poll showed before a late write landed. Parity on the CPU, and on the GPU with every draw family on (37 trials of 1 h), no difference. The suite passes (12 tests, 307 s, in the coordinator's run after the sensor test was brought to §8.10's rule).

60,000 trials of 24 h, `origin` `both`, sensors on, no draw family, trials with at least one break (in brackets: §8.10):

| | measured (41,931) | measured without `persist_lag` (35,725) | wide (18,069) | plain (702) |
|---|--:|--:|--:|--:|
| I1, I3, I4, I8, I12, I14 | 0 | 0 | 0 | 0 |
| I2 | 24 (24) | 4 (4) | 60 (82) | 0 |
| I5 | 36 (36) | 17 (17) | 52 (57) | 0 |
| I6 | 153 (153) | 40 (40) | 202 (250) | 0 |
| I7 | 11 (11) | 0 (0) | 344 (344) | 0 |
| I9 | 560 (560) | 66 (66) | 478 (478) | 0 |
| I10 | 25 (33) | 0 (4) | 9 (13) | 0 |
| I11 | 0 | 0 | 2 (2) | 0 |
| I13 | 35 (61) | 27 (50) | 13 (26) | 0 |

One more trace: a person pressed a replaced thermostat before its first poll (Y1). Nothing tells that press from the new unit's own setpoints; the engine sends its targets, as E7 says, and the judge now gives the press up and counts it apart (`unseen_press`; design §4.5).

**The remaining sensor draws** are built in the port (the reference replays its deliveries), behind `--draws`, off by default so earlier runs repeat. Each family is drawn in 15% of trials (cloud loss for days: 5%), on one slot unless said. The sizes are the builder's reading of §9.1's rows and are not yet checked against `edge-cases-sensors.md`:

| Draw | What it does |
|---|---|
| `low_noise` | No noise on the slot and a 0.5 °F change threshold: a steady room sends almost nothing |
| `quantized` | Every source in whole °F or in 0.5 °C |
| `register` | The slot reads 3.00 °C high while the system heats and 2.50 °C low while it cools |
| `closed_room` | The room drifts by 1.00 to 3.00 °C over 2 h; the sensor reads it truly |
| `window` | The room falls by 3.00 to 8.00 °C in 20 min, for 30 to 120 min, and recovers in an hour |
| `feels_like` | Every source carries a bias of 0.40 to 1.00 °C that swings once a day |
| cloud loss for days | The cloud is out for 3 days from a drawn time |
| `pet` | Motion in the slot's room in a quarter of the half hours |
| `blind` | The slot never reports occupied |
| `flap_occ` | The slot's occupancy flips every 2 to 5 min |

The trace carries the events "slot stale" and "too few sensors".

**The first comfort number.** On each poll with an average: the absolute difference between the manager's average and the true mean of the rooms it used, with the same weights. 20,000 trials of 24 h, measured / wide, in hundredths of °C: 22.7 / 22.4 with no draw family, 28.8 / 28.4 with every family. By family, in the trials that drew it: `feels_like` 52.1 / 52.4, `register` 37.5 / 38.0, `quantized` 30.8 / 29.9; the others within 2 of the rest. A bias the manager cannot see is what costs; a closed room or an open window barely moves this measure because the sensor reads its room truly, which is a limit of the measure, not a finding about those rooms.

With every family on, breaks move little except I13 (measured 13 to 25 trials, most in trials with `quantized`, `low_noise` or `feels_like`) and I5 in trials with the cloud out for days (3 to 11). Neither is traced yet. Also not traced: the 27 I13 trials left on the measured thermostat without `persist_lag` and without draws.

### 8.12 Stage B fifth run: the draw sizes, and a write sent twice (2026-12-19, #15)

Both judges give up a press on a newly picked thermostat before its first poll (§8.11, Y1). Parity on the CPU, 74 trials of 3 h: 16,957 events without the draws and 19,011 with every family on, no difference. On the GPU with every family on, 37 trials of 1 h, no difference; 36 of 36 mutations trip. The suite passes (12 tests, 303 s, the builder's run).

**The draw sizes against the catalogue.** Seven of the ten families were not the catalogue's and now are. This table replaces §8.11's:

| Draw | Catalogue row | Size now |
|---|---|---|
| `low_noise` | S8 | Noise of sd 0 to 2 cC, report on change, no threshold |
| `quantized` | S7 | Whole °F or 0.5 °C (unchanged) |
| `register` | S27 | The slot reads `k` high while the system heats and `k` low while it cools, `k` drawn 0 to 3.00 °C |
| `closed_room` | S29 | The room gets no share of the equipment's output for 2 to 8 h (the catalogue says "hours"; the 2 to 8 is the builder's) |
| `window` | S28 | A step of -3.00 to -8.00 °C in the room for 10 to 90 min |
| `feels_like` | S24 | Every source carries a bias that goes from 0 to `A` and back over a day, `A` drawn 0 to 150 cC |
| cloud loss for days | S12 | 3 days (the catalogue gives no number; unchanged) |
| `pet` | S39 | The slot's room is always occupied |
| `blind` | S40 | The slot never reports occupied (unchanged) |
| `flap_occ` | S41 | The slot's occupancy flips with a dwell of 10 to 120 s |

**The comfort number again**, 20,000 trials of 24 h, measured / wide, in hundredths of °C: 22.7 / 22.4 with no draw family, 27.6 / 27.3 with every family (28.8 / 28.4 at §8.11's sizes). By family, in the trials that drew it: `feels_like` 49.2 / 50.6 against 23.8 / 23.6 in the trials without it, `register` 32.0 / 31.7, `quantized` 29.9 / 28.7; the others within 1 of the rest, except that the measured trials with the cloud out for days read 2.4 lower. A bias common to every sensor is still what costs.

Breaks with every family on, trials, no draw to every family: measured I13 13 to 17, wide I13 2 to 6 (in the `quantized` trials of both profiles 2 to 11); I5 in the trials with the cloud out for days 2 to 9; wide I7 109 to 126. At the catalogue's sizes `low_noise` and `feels_like` no longer raise I13.

**The reference's own sensor world.** Run alone, the reference now draws every delivery itself. 2,000 trials of 24 h with every family on, against the port: I13 in 0.21% of the measured trials on both sides, none on wide, the comfort number 27.13 against 27.14 (measured) and 25.85 on both (wide). The two worlds take their draws from the same hashes, so this shows that the reference builds the same world in its own arithmetic. It is not two independent samples, and I12 is 0 on both sides, so it says nothing about I12 (the mutation that removes the plausibility test trips I12 in 238 of 256 trials).

**Traces.** Every poll and every slot printed; the trials with the cloud out for days and the state-lost trial were replayed in full by the coordinator, which changed two of the builder's readings (Z3).

| # | What the trace showed | Answer |
|---|---|---|
| Z1 | The persisted state was lost at a restart. A dead sensor whose value is re-sent stays in the average past `Ts` of its real last change, because the manager's change time and thermostat range started again at that start. | Judge. With nothing persisted the manager cannot know more; the judge's clock starts again with it (design I13). |
| Z2 | A sensor whose value does not change (stuck, or `quantized` or `low_noise` in a steady room) sends nothing. Its asks at `S / 2` are answered, so it stays fresh, as §5.2 says. When it then dies, the judge counted `S` from its last delivery, hours back. | Judge. An answered ask is a report (design I13 now says so). All three no-draw I13 traces and both draw traces are Z1 or Z2. |
| Z3 | **A write sent twice.** On a thermostat slower than `G`, the driver judges a write lost and sends it again; both copies land, a minute apart. In one trial another writer raised heat between the two landings; the engine adopted the change, the second copy then overwrote it at the thermostat, and the engine read that as a second manual change and moved the target back. The change was lost and a manual change was reported that nobody made (I7). With the cloud out for days the same trial also breaks I5 for the rest of the day, which is all the I5 rise is in that trial. In another trial a press landed between the send and the first landing, on the value in flight; the base is ambiguous there and the tie rule stands. | Rule (design §4.4 step 3, E14). After the first landing of a write that went out twice, one copy stays in the chain as `lost` for `2 G`. A `lost` entry is a candidate only when the poll shows its values and not `held`'s. A `lost` entry found as the base sets `dirty`. The second landing is then recognised, and the wants are sent again. The builder had read the first trial as the fail-safe not running and the second as the judge taking a press off twice; neither is so. |
| Z4 | The cloud out for days and a unit flip. The thermostat converted its heat setpoint to 18.0 °C; the grid point of the person's target on the new grid is 17.5 °C, and with no fresh sensor no write followed. | Judge. E2 already says a flip starts no write; I5 now allows one step of the new grid until the next write. The cost is known: Control4 and the wall can differ by one step after a flip until something is sent, which with averaging off is until the next target change. |
| Z5 | The reference alone shares the port's hashes. | Next run: its own hash sites, so the comparison is a statistical one. |

**For the design review (G1).** Z2 sharpens the question of the stuck exclusion's default. A bound source is asked at `S / 2`, and a source that answers with its last value keeps a dead sensor fresh for ever. So `S` protects only against a source that stops answering; a dead sensor behind a source that still answers is caught by the stuck detector alone, and with the exclusion off it is only flagged.

### 8.13 Stage B sixth run: the write sent twice, built and measured (2026-12-19, #15)

§8.12's answers are in both models. Two mutations cover Z3, each with a forced trial (a write lag of 90 s against `G` of 60, and another writer between the two landings): without the kept copy I7 trips in 214 of 256 trials, and without the `dirty` of a late landing I5 trips in 94. 38 of 38 mutations trip. Parity on the CPU (74 trials of 3 h, 17,021 events; the 39 forced trials) and on the GPU with every draw family on (39 trials of 1 h), no difference. The suite passes (12 tests, 222 s, the builder's run; no test changed).

60,000 trials of 24 h, `origin` `both`, sensors on, no draw family, trials with at least one break (in brackets: the run of §8.11):

| | measured (41,931) | measured without `persist_lag` (35,725) | wide (18,069) | no world (14,241) |
|---|--:|--:|--:|--:|
| I1, I3, I4, I8, I12, I14 | 0 | 0 | 0 | 0 |
| I2 | 24 (24) | 4 (4) | 49 (60) | 4 (4) |
| I5 | 19 (36) | 3 (17) | 43 (52) | 3 (6) |
| I6 | 144 (153) | 32 (40) | 155 (202) | 16 (26) |
| I7 | 11 (11) | 0 (0) | 230 (344) | 18 (48) |
| I9 | 545 (560) | 52 (66) | 469 (478) | 16 (16) |
| I10 | 25 (25) | 0 (0) | 9 (9) | 0 |
| I11 | 0 | 0 | 2 (2) | 0 |
| I13 | 3 (35) | 3 (27) | 1 (13) | 0 (1) |

**What Z3 bought.** A write is falsely judged lost in 4,585 of the wide trials and in no measured trial (the measured thermostat takes a write at once). In those wide trials I7 falls from 242 to 128; in the other wide trials it stays at 102. The dead-sensor breaks are almost gone with the judge following the rules it judges (Z1, Z2): 3 measured trials and 1 wide trial are left.

With every draw family on (20,000 trials of 24 h, no draw to every family): measured I13 2 to 2, wide 0 to 0; I5 in the trials with the cloud out for days 2 to 5; wide I7 70 to 83. The comfort number is as in §8.12.

**The reference's sensor world on its own hash sites.** Run alone, the reference now draws its per-tick noise from its own sites. Against the port's 2,000 trials of 24 h with every family on: on 2,000 other trials, an independent sample, the comfort number is 27.86 against 27.14 on measured (difference 0.72, twice the standard error 1.96) and 27.05 against 25.85 on wide (1.20, 2.43); on the same trials 27.20 against 27.14 and 25.65 against 25.85. I12 and I13 are 0 or nearly 0 on both sides, so the comparison has no power on those rates; the judges themselves are compared exactly by the parity runs, which is the stronger check, so no enriched comparison is planned (AA4).

**Traces**, whole trials with the chain printed at every poll:

| # | What the trace showed | Answer |
|---|---|---|
| AA1 | A write sent to a thermostat that was then replaced landed on the new unit and read as a manual change. | World. A write in flight to the old unit cannot reach the new one; the `replace` world drops it. |
| AA2 | Under `persist_lag` on a slow thermostat: the driver sent an offset write, restarted on state from before it, and the write landed at the second poll after the start. The fresh-start rule had ended at the first poll, so it read as a manual change. | Inherent to `persist_lag`, counted apart from the next run (`pl_mc_late`). It needs a slow thermostat and lagging state together: the measured thermostat takes a write at once, and whether persisted state can lag is a controller check (#16). If it can, the option is to keep the fresh-start rule for `G` after a start. |
| AA3 | After a start with the state lost, the judge started the stuck clock at the start; the manager starts it at the slot's first report, which in two trials came hours later. | Judge, and design I13 now says "at the slot's first report after that start". |

Not traced: the one wide I13 trial, and the measured trials left without `persist_lag` (I6 32, I9 52, I2 4, I5 3, I13 3 of 35,725), which go to the study's `origin` table and to the next run's traces.

## 9. Revision 2 (design §4, #15)

The edge-case research ([`design.md`](design.md) §1.1, §11) and the first runs (§8) added rules to the engine and cases to the world. The engine rules are exact text now: design §4.1 to §4.5 are revision 2. The models follow in two stages, each with parity, its mutations and a clean run per profile before the next starts:

- **Stage A, the engine**: design §4 in the reference and the port (the chain, `fit`, the tenths grid, `bad_poll`, `write_refused`, the back-off, the step limits, the start rules, the suspension), the judge for I1 to I12 and I14, the engine's worlds of §9.1 and the engine's mutations of §9.3. The trace format of §4 gains the new events and state with it.
- **Stage B, the sensors**: design §5.2 (the safeguards of §5.1 as exact text) in both models, then the sensor draws, I13 and the sensor mutations.

The study (§7) runs on the result. Names are fixed here so the three documents, the model and the fixture use the same ones.

### 9.1 Worlds

| Name | What the world does | Rows | Judged by |
|---|---|---|---|
| `refuse_writes` | windows (a locked screen, a utility event) in which a write gets a 2xx and is not applied, or gets `error: true` | T21 | I11 |
| `rate_limit` | the thermostat refuses requests that come in a burst | T24 | I11, requests per minute |
| `answer_form` | per trial, an accepted write answers an empty 2xx or `error: false` | T41 | parity |
| `reboot_sentinel` | after a thermostat restart, some polls read 255 for the temperature and humidity and placeholder setpoints | T11 | I12, `sentinel_writes` = 0 |
| `power_cut` | together: a driver restart, the thermostat unreachable for 1 to 10 minutes, then `reboot_sentinel` | T13 | I7, I12 |
| `persist_lag` | the driver's last persisted change never reached the disk: the restored state is behind the thermostat | K14 | I7 against I6 |
| `restore` | a start on state hours to weeks old | K15 | I7 |
| `state_lost` | a start with no persisted state, with and without the mirrored targets | K43 | I10 |
| `unit_flip` | `tempUnits` changes at the wall; the grid and the reported setpoints change with it | T26 | I7 |
| `limits_f` | limits that are whole °F reported in tenths of a degree C, and limits that change during a trial | T28, T29 | I1 |
| `schedule_hold`, `away_toggle`, `dr_event` | the thermostat moves its own setpoints: at quarter hours, to a fixed pair, for a utility window | T15, T16, T17 | `schedule_adopted` |
| `second_engine` | two engines on one thermostat | T10, T25, K16 | `drift` |
| `aux_stage` | auxiliary heat starts when the setpoint is far enough above the reading | T31 | I14, minutes of auxiliary heat |
| `replace`, `reset_defaults` | a new unit, or a factory reset: the setpoints jump to defaults while the persisted state stays | T1, T8 | I7 |
| `tstat_step` | the thermostat's own reading steps (its remote sensors joining or leaving) | T38 | comfort |
| `replay` | the scheduled event in force is sent again at every reconnect and restart | K20 | I6 (a hold survives) |
| `stall`, `clock_jump` | ticks stop for minutes to hours; the wall clock jumps either way | K45, K46 | I3, I4, I5 |
| `auto_targets` | Control4 sets targets closer than the delta | K28 | I1 |
| `actions` | the driver's actions "Take targets from the thermostat" and "Return the thermostat to my targets" are run | K15, K12 | I10, I5 |

Sensor draws: `resend` (the cloud repeats the last value every 180 s, also after the sensor died; S9, S20; I13), `low_noise` (a steady room that reports no change; S8; false stale count), `quantized` (whole °F or 0.5 °C sources; S7), `bad_value` (0 °C, −500.2 °F, 100 °C, alone or on every sensor after their hub restarts; S2; I12), `wrong_scale` (S3, K42), `drift_death` (S17), `flap` (S16), `register` (S27), `closed_room` (S29), `window` (S28), `feels_like` (a bias that moves with humidity; S24), `zero_weights` (S34), sensor state across restarts (S13), cloud loss for days (S12), and for occupancy `pet`, `blind`, `flap_occ` and stale occupancy (S39 to S43).

### 9.2 Counters and invariants

Design §4.5's I11 to I14 and the wider I7. Counters: `sentinel_writes` (writes on an implausible poll; must be 0), `drift` (offset writes put back by another writer after the two in a row that the fight detector allows; 0 unless the detector is off), `replay_applied` (a scheduled occurrence that restored state did not record, applied on replay), `susp_end` (a suspension that ended after its six hours), `c4_race` (a wall change and a Control4 change inside one poll interval), the four outcomes of the first poll after a start ("origin unknown" and "manual change", each right or wrong), `schedule_adopted`, minutes of auxiliary heat, false stale events per sensor per day.

### 9.3 Mutations

| Name | Mutation | Trips |
|---|---|---|
| `round_after_clamp` | revision 1's order: clamp, then round | I1 (under `limits_f`) |
| `static_grid` | the grid ignores `tempUnits` | I7 (under `unit_flip`) |
| `no_tstat_plausibility` | a 255 reading enters the gap, or a write goes out on such a poll | I12 |
| `no_sensor_plausibility` | an out-of-range sensor value enters the average | I12 |
| `unbounded_resend` | a lost or refused write is sent again at every poll | I11 |
| `no_step_limit` | one write moves the offset by the whole gap | I14 |
| `repin_keeps_written` | a new pick keeps the old unit's `written` | I7 |
| `replay_clears_hold` | a replayed event is applied as a new one | I6 |
| `start_is_manual` | revision 1's start: any mismatch after a start is a manual change | I7 (under `persist_lag`) |
| `wall_clock` | the engine's windows use the wall clock | I3 or I5 (under `clock_jump`) |
| `zero_weight_div` | a zero total weight reaches the division | I1 or I2 |
| `age_by_report` | a re-sent value keeps a dead sensor fresh | I13 (under `resend`) |
| `forget_sensor_age` | sensor ages are lost at a restart | I13 |
| `stale_occupied` | stale occupancy still counts as occupied | I13, or comfort |
| `no_fight_detector` | offset writes go on against a second engine | `drift` without bound |

### 9.4 Study sweeps

`outlier` (the SG5 limit 200 to 800, exclusion on and off, with sun), `quantization` (source resolution against `S`: false stale count), `sensor_lag` (cloud delay 0 to 900 s against preset steps), `bias` (0 to 150: time at the clamp), `step` (`L` and `U` against recovery time and minutes of auxiliary heat), `origin` (the fresh-start rule of E6: `step`, `both` or `off`, design §4.2; with and without `persist_lag`, against the rate of people's changes and of offset writes: the outcome tables of §8.4 to §8.6). `sensors` gains the least fresh count and the rejoin rule; `occupancy` gains the step limit; `attic` and `safeguards` are split by heat and cool (S30).

### 9.5 Not on the GPU

Discovery and identity (T2 to T9, T14) are fixture tests of the discovery module. Parsing and scale (S1, S3, S4, S6) are Lua tests with fuzz vectors: the simulation works on integers already parsed. The proxy's rows are Lua specs and controller checks. Humidity, defrost and equipment faults are not modelled (T32, T34).
