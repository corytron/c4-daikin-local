# Status

2026-12-18. **Design stage: nothing runs on the house.** Board: GitHub project 10 "Daikin driver".

## What runs on the house

The stock cloud driver controls the thermostat, as before. It stays until cut-over (gate G5).

## What exists

- The v1 contract, [`design.md`](design.md), as a draft: the handoff's decisions, the probe questions P1 to P12, and the comfort engine's exact semantics (§4).
- The simulation contract, [`comfortsim-model.md`](comfortsim-model.md). The simulation itself is being built (#3).
- The repository is public and carries the Hue driver's kit (#10, [`scaffold-design.md`](scaffold-design.md)): checks, CI, release and deploy tooling, the dev loop, and a driver skeleton that loads and does nothing.

## Gates

| Gate | State |
|---|---|
| G0 Probe | **reads done** (#2): the thermostat was found by mDNS with its Local API already on, port 80, firmware 4.1.6. **Waiting for the owner** for the write tests at the thermostat |
| G1 Design review | after G0; the simulation's study (#3) is its other input |
| G2 to G5 | not started |

## Open

- #2 Probe the thermostat (G0).
- #3 Build comfortsim and run the invariants and the study.
- #4 What the ecobee Remote Sensor driver exposes in Composer (K5, Q3).
- #5 Questions for the owner (Q8 to Q10).
- #6 Settle K1 to K4 from the thermostat proxy protocol document (now in the reference tree).
- #11 Edge-case research: thermostat, Control4, sensors (design §1.1), before G1.
- #8 Find the thermostat by mDNS, select it, follow its address (design §3.1).
