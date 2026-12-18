# Status

2026-12-18. **Design stage: nothing runs on the house.** Board: GitHub project 10 "Daikin driver".

## What runs on the house

The stock cloud driver controls the thermostat, as before. It stays until cut-over (gate G5).

## What exists

- The v1 contract, [`design.md`](design.md), as a draft: the handoff's decisions, the probe questions P1 to P12, and the comfort engine's exact semantics (§4).
- The simulation contract, [`comfortsim-model.md`](comfortsim-model.md). The simulation itself is being built (#3).
- The repository scaffold: one CI job, the checks, the build script.

## Gates

| Gate | State |
|---|---|
| G0 Probe | **waiting for the owner** (#2): firmware update, Local API switched on at the thermostat, a DHCP reservation, and the probe script file |
| G1 Design review | after G0; the simulation's study (#3) is its other input |
| G2 to G5 | not started |

## Open

- #2 Probe the thermostat (G0).
- #3 Build comfortsim and run the invariants and the study.
- #4 What the ecobee Remote Sensor driver exposes in Composer (K5, Q3).
- #5 Questions for the owner (Q8 to Q10).
- #6 Fetch the thermostat proxy protocol document and settle K1 to K4.
