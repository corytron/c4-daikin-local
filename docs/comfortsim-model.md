# comfortsim: the model of the comfort engine and its world (D13)

Status: **contract**, 2026-12-18, issue #1 (built under #3). Findings are added in §8 as a dated record once it runs.

comfortsim is a GPU Monte Carlo of [`design.md`](design.md) §4 (the comfort engine) and the parts of §5 and §7 around it, against a modelled thermostat, house, sensors, sensor cloud, person and network. It is built **before** the Lua engine: first it tests the contract's rules against themselves, then its study feeds the design review (gate G1), and after G1 the real Lua replays its traces in CI.

**GPU first** (owner, 2026-12-18; the sibling drivers' rule):
- VM-side only, never a driver dependency. Everything lives in `~/projects/gpu-toolkit` except the wrapper, the fixture and (after G1) the replay spec.
- The GPU is taken only through `gpu_toolkit.gpu.acquire(need_mb)`: at most 12 GiB, turns of about 2 minutes at most, `release()` between chunks, CPU fallback (`GPU_TOOLKIT_DEVICE=cpu`).

## 1. The pieces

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

- `device_race`: a wall press that the thermostat itself overwrote because a driver write landed after it (inside the write lag). Counted, excluded from I6: no driver rule can prevent it, only a shorter lag.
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

None yet.
