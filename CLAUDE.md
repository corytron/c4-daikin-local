# Control4 ⇄ Daikin One local thermostat driver
@~/projects/.c4-shared/CLAUDE.md

Control4 DriverWorks driver for the **Daikin One Touch** thermostat over Daikin's Local API (plain HTTP on the LAN, poll only). It adds what the thermostat cannot do: averaging of several room temperature sensors, occupancy weighting, and Home / Away / Sleep periods run from Control4. The API cannot accept a temperature, so the driver steers by shifting the setpoint it sends. It replaces the stock cloud driver, which stays installed as the fallback until cut-over. Repository `corytron/c4-daikin-local` (private until Cory says otherwise). Process from the Hue project (`~/projects/c4-hue-driver`, the reference for what this file leaves open) by way of the Denon port's minimal start.

## Rules specific to this repo
- **Spec first.** `docs/design.md` is the contract (decision index first). Every change cites its section or decision; a departure updates the contract in the same PR. The starting brief is `local/handoff-2026-12-18.pdf` (private; the contract restates it).
- **Gates are Cory's** (design D3, §1): G0 probe and go/no-go, G1 design review, then v0.1, v0.2, v0.3, cut-over. Each gate ends with his review. **No `src/` before G1.** Standing approval covers everything inside a gate.
- **Simulation is GPU-first and comes before the Lua** (Cory, 2026-12-18): `comfortsim` in `~/projects/gpu-toolkit` (`docs/comfortsim-model.md`), only through `gpu_toolkit.gpu.acquire()`. Design §4 is the one text the reference model, the GPU port and the Lua engine are written from. After G1 the Lua replays the trace fixture in CI. **The simulation follows the driver**: a PR that changes §4 or the engine changes the model, the port and the fixture with it. A counterexample the rules reproduce is a contract bug: issue, fix §4, keep the trace.
- **Probe rules** (design §2, D21): enumeration is GET-only, never a path that reads like an action. Writes only of documented keys; `--write-tests` only with Cory at the thermostat, system idle, restoring what it found; `--try-control <key>` only with his go-ahead for that key. Raw output goes to `local/probe/`; the tracked summary is `docs/probe-results.md` with placeholders.
- **No Daikin fields invented**: a field or behaviour is verified by Daikin's Local API page, an open-source integration's source (cited), or the probe, and the docs say which.
- **Discovery** (design §3.1): mDNS only, a pick in Composer, follow by MAC inside the /24; the mechanism and hardening are the Modern Forms fan driver's (`~/projects/c4-modernforms-driver/docs/auto-discovery-design.md`, `address-follow-design.md`, `src/modernforms_fan/fan/discovery.lua`; read-only reference).
- **Local control**: no cloud in the control path. The stock cloud driver is not removed before G5.
- **Comfort safety**: this driver moves a house's heating and cooling on its own. Offset authority is clamped, sensors fail safe to the thermostat's own reading, a wall change is never overwritten silently. Tests on the real system change setpoints only with Cory's say, one ask at a time, about a minute at most, and restore what they found.
- Private data: no LAN addresses, MACs, C4 device ids, room or project names, thermostat name in any tracked file, issue, PR or commit. Placeholders at the top of `docs/design.md`. `local/` is gitignored and the check fails if it is tracked.
- Targets: Control4 OS 3.x and 4.x, Lua 5.1, documented APIs only. The thermostat proxy protocol is `~/c4-tools/reference/docs-driverworks-proxyprotocol-tstat` (design K1 to K4): read it before writing `driver.xml`; never write proxy calls from memory.

## Commands
- `tools/check.sh` before every commit (CI's one job: luacheck, busted, ruff, Python tests, private data, build; the Lua parts start with the first driver source).
- `tools/comfortsim.sh` runs the GPU Monte Carlo (`--trials N`, `--bugs`, `--study [NAME]`, `--ref-parity N`, `--trace T`, `--write-fixture`).
- `tools/build.sh` → `build/<driver>.c4z` once `src/` exists (`<version>` = git commit count).
- Board: 10 "Daikin driver" (`gh project item-add 10 --owner corytron --url <issue>`).
- State: `docs/status.md`. Index: `docs/README.md`.

Layout (as it lands): `src/daikin_local/` (`dk/` modules: `engine`, `sensors`, `client`, `proxy`; `www/`), `tests/` (`spec/`, `helpers/fake_c4.lua`, `fixtures/`), `tools/`, `docs/`, `local/`.
