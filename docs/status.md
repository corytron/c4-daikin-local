# Status

2026-12-19. **Driver build started (design D28): nothing runs on the house yet.** The owner put the driver first: the full driver is being built on the rules as proposed (#40), and the simulation study and the open edge-case investigations wait until it runs. The first build is thermostat control, sensor averaging and occupancy weighting, with setpoints moved in steps of about 0.2 °F (D30); presets, schedule and hold follow in the next one. Board: GitHub project 10 "Daikin driver".

## What runs on the house

The stock cloud driver controls the thermostat, as before. It stays until cut-over (gate G5).

## What exists

- The v1 contract, [`design.md`](design.md), as a draft: the handoff's decisions, the probe questions P1 to P20, the comfort engine's exact semantics (§4), and a proposed decision for each of the 127 researched edge cases (§11).
- The simulation contract, [`comfortsim-model.md`](comfortsim-model.md). The simulation's core is built and found seven flaws in the engine's first rules (its §8.1); it now also models the thermostat as measured on 2026-12-18, where three of those flaws disappear and two new ones show (§8.2); the study and the Lua fixture are still to come (#3), on the corrected rules (#15).
- The edge-case research (#11): three documents, rows T, K and S, with sources. The decisions are proposals until the design review.
- The repository is public and carries the Hue driver's kit (#10, [`scaffold-design.md`](scaffold-design.md)): checks, CI, release and deploy tooling, the dev loop, and a driver skeleton that loads and does nothing.

## Gates

| Gate | State |
|---|---|
| G0 Probe | **reads done** (#2): the thermostat was found by mDNS with its Local API already on, port 80, firmware 4.1.6. **Waiting for the owner** for the write tests at the thermostat |
| G1 Design review | after G0. Edge-case decisions are proposed (design §11). Still to come: the controller checks (#16), the engine's revision 2, now exact text in design §4, built into the simulation (#15), the study (#3) |
| G2 to G5 | not started |

## Open

- #2 Probe the thermostat (G0).
- #3 Build comfortsim and run the invariants and the study.
- #4 What the ecobee Remote Sensor driver exposes in Composer (K5, Q3).
- #5 Questions for the owner (Q8 to Q10).
- #5 also: Q12 (the proposed edge-case decisions). Q11 is answered: the default hold is Until Next (D31).
- #15 Engine revision 2: written into design §4 (2026-12-18); the simulation is being rebuilt on it, the engine first, then the sensors. Five runs of the engine are in ([`comfortsim-model.md`](comfortsim-model.md) §8.3 to §8.7), with every planned world; 60,000 simulated days take about five minutes. A quiet house is clean. The fresh-start rule was measured three ways, and the narrow form (both setpoints moved together) is the proposal for the design review. The sensor manager is in the simulation too (§8.8): its first two runs found that sensor ages must follow real time across a stall, that a stuck sensor came back after a restart, and that a press in auto could leave the targets too close; all are fixed in design §4.4 and §5.2 (§8.9 to §8.11). The remaining sensor troubles (open window, closed room, pets and the rest) are simulated, and the first comfort number is in §8.11. Their sizes now follow the edge-case catalogue, and the fifth sensor run found one more engine rule: a write the driver judged lost and sent again can land twice, and the second landing must not undo a person's change (§8.12). That rule is built and measured (§8.13): on the measured thermostat without lagging state, 60,000 simulated days leave breaks in under 0.2% of trials on any one invariant, and dead-sensor breaks in 3.
- #16 Controller checks C1 to C13 before the driver XML.
- #8 Find the thermostat by mDNS, select it, follow its address (design §3.1).
