# Scaffold contract (#10)

Status: contract, 2026-12-18, issue #10, branch `feature/10-hue-kit`. The one text every agent of this port builds against.

The repository `corytron/c4-daikin-local` went public on 2026-12-18 with a minimal start (#1: one CI job, short community files). The owner then asked (2026-12-18) for **everything the way the Hue driver does it**. This port replaces the minimal start with the full kit.

**Source and referee.** The newest full port of the Hue kit is the Xbox driver's repository (`~/projects/c4-xbox-driver`, read at commit `d9dbb44`), itself ported from the Apple TV companion. **The Xbox checkout is the source of this port; the Hue checkout (`~/projects/c4-hue-driver`, `main`, read at `1b5b4de`) decides any question of quality or completeness the source leaves open**, and supplies what the source lacks (the drift workflow). Below, "XB" and "Hue" mean those checkouts at those commits. Read both read-only; never edit them.

**Adapt, never copy blindly.** Every Xbox-, SmartGlass-, Apple- or Hue-specific name, feature, number, port, history line and placeholder goes. Every rule, check and safeguard stays unless this contract says otherwise. Xbox-specific pieces are **not** ported: `tools/fake_xbox/`, the CI job `fake` and its requirements files, `tools/sg_*`, `signin.py`, `command.py`, `discover.py`, `probe.py`, `wake*`, `watch_signals.py`, `controller_probe_sg.lua`, `make_icons.py` (icons come later), `src/xbox_series_x/xbox/`, `common/num.lua` unless something ported needs it, the SmartGlass and Xbox Live documents. Each ported file's header comment or docstring names its upstream (`Ported from corytron/c4-xbox-driver@d9dbb44 <path>`) wherever the format allows comments.

**This is a skeleton port.** No driver exists, and the design contract forbids thermostat logic before its gate G1 ([`design.md`](design.md) §1). The port adds a driver that loads, shows its version and Documentation tab, carries the dev-loop hook in `--dev` builds, and does nothing else: no network traffic, no proxy, no thermostat code.

## 1. The driver, in short (what the documents may say)

One Control4 driver, in design, for Daikin One thermostats (the One Touch first) over Daikin's Local API: plain HTTP on the LAN, no cloud in the control path. To Control4 it will be one ordinary thermostat that adds averaging of several room temperature sensors, occupancy weighting, and Home / Away / Sleep periods run from Control4. It steers by shifting the setpoint it sends, inside a clamp, and falls back to the thermostat's own reading when its sensors go quiet. It will find thermostats by mDNS, let the dealer pick one, and follow its address. **Today nothing of that is built**: the documents say "design stage", point at `docs/status.md`, and never describe a planned behaviour as existing. The facts are in `design.md`; do not restate its details elsewhere, link to it.

The control logic is developed against a Monte Carlo simulation (`docs/comfortsim-model.md`); public text may say so and link that page.

## 2. Names and numbers

| What | Value |
|---|---|
| Repository | `corytron/c4-daikin-local`, public; project board **10** "Daikin driver" |
| Local checkout | `~/projects/c4-daikin-local` |
| Driver directory, package | `src/daikin_local/` → `build/daikin_local.c4z` |
| Driver name in Composer | "Daikin One Local Thermostat (community)" (working name; design Q10) |
| Manufacturer, creator | "Daikin", "corytron (community)" |
| Lua module prefixes | `common.` (shared, the owner's own code) and `dk.` (this driver, `src/daikin_local/dk/`, empty until G1) |
| Minimum OS | 3.3.0, as the sibling drivers (design D18) |
| Dev key | `~/.config/c4-daikin-local/devkey`; environment override `C4_DAIKIN_DEVKEY_FILE`; HMAC domain `c4-daikin-devloop/1` |
| Dev server (`tools/devserver.py`) | port **8088** |
| Install server (`tools/serve_install.py`) | port **8104** |
| Screenshot receiver (`tools/collect.py`) | port **8105** |
| Windows-session folder | `C:\c4-daikin\` (`drivers\<tag>\`, `shots\`) |
| CI artifact | `daikin-drivers-build-<run>` |
| Labels | XB's set, with `xbox-api` replaced by `daikin-api` ("Daikin's Local API: endpoints, fields, firmware behaviour") and two more kept from #1: `simulation`, `probe` (texts in the current `.github/labels.json`) |
| Codenames | `.github/codenames.json` and `.github/codename-notes.json` stay `{}`; the coordinator fills them before 1.0 |
| Deploy desired state | `deploy/house.yaml` with `release: none` |
| GitHub environment | `house` |

Ports in use by sibling projects, never to be reused: 8080 to 8087, 8090, 8092 to 8099, 8101 to 8103.

## 3. Placeholders and private data (the repository is public)

| Real thing | Placeholder |
|---|---|
| Thermostat address | `10.0.2.180` (a second thermostat `10.0.2.181`) |
| Thermostat MAC, mDNS host | `00:00:5E:00:53:D1`, `daikinone-thermostat-0053d1.local` |
| Thermostat name | "Thermostat A" |
| Controller, VM, Windows VM | `10.0.2.10`, `192.0.2.7`, `192.0.2.8` |
| Control4 device ids | this driver 9050, its proxy 9051, sensors 9060 to 9067, room 9100 |
| Room names | "Room A" to "Room H" |

XB's private-data rules in `.gitleaks.toml`, `deploy.py` and `gh-discussion.py` are kept, with these placeholders in their allowlists and the Xbox-only rules (`xbox-live-id`, `xbox-token`) removed. Add one rule, `daikin-mdns-host`: a `daikinone-thermostat-<six hex>` host name that is not the placeholder. `local/` stays gitignored, and the `secrets` check fails if git tracks anything there. The `secrets` check's LAN-address rule must reject the private ranges the minimal `tools/check.sh` of #1 rejected (the two larger RFC 1918 blocks, and the house's own /24 inside the third) while allowing the placeholders.

## 4. Checks and CI

`tools/check.sh [--strict] [--only <name>...]` runs XB's checks in XB's order, without `fake`: `lua-lint lua-test lua-limits shell python-lint python-test xml powershell workflows secrets house changelog links doc-tabs`. CI keeps XB's three required job names exactly ("Lint and test (Lua 5.1)", "Build the .c4z packages", "Tooling checks (shell, Python, XML, workflows)") plus whatever fourth required check Hue's `ci.yml` has that XB's lacks; if Hue's four are the same three plus an aggregate, port the aggregate. No lua-openssl install (this driver needs none). Workflows: `ci.yml`, `release.yml`, `labels.yml`, `code-scanning-triage.yml`, `dependabot-auto-merge.yml`, `scorecard.yml` from XB, and `drift.yml` from Hue (adapted to the deploy tool as ported). Every action stays pinned by commit as upstream pins it.

`tools/comfortsim.sh` (the simulation wrapper, the coordinator's) stays as it is and must pass the `shell` check.

## 5. The driver skeleton

`src/daikin_local/driver.xml`: name, manufacturer, creator and minimum OS of §2; no proxy, no connections, no `<capabilities>` beyond what a proxy-less driver needs; properties `Driver Version` (read-only) and `Debug Mode` as XB has them, plus the dev-only `Dev Server` block that `tools/build.sh` strips from release builds; the Documentation tab (`www/documentation.html`, generated by `tools/build.sh` from `docs/driver-manual.md` the way XB does it, with the changelog at its bottom). `driver.lua`: `common.log`, `common.dispatch`, the dev-loop hook (`common.devloop`, only in `--dev` builds), the version property, and nothing else. Version is the commit count; `--dev` builds show `<build>-dev`. Specs cover what exists (load, version, properties, dev-loop gate).

**The skeleton never goes into the house project** (design D26, §6.1; Control4 row K7). A device added without its proxy cannot gain one by an update, so a skeleton installed under the release file name would have to be deleted and re-added at G2. It is loaded only under a throwaway file name, on a test project or for a check, and `deploy/house.yaml` names no release until G2.

## 6. Ownership (one writer per file)

| Agent | Owns |
|---|---|
| A, repo and GitHub | `LICENSE`, `NOTICE`, `README.md`, `CHANGELOG.md`, `CONTRIBUTING.md`, `SECURITY.md`, `CODE_OF_CONDUCT.md`, `ruff.toml`, `.gitleaks.toml`, `.gitleaksignore`, `.gitignore`, `deploy/house.yaml`, everything under `.github/` |
| B, tooling | everything under `tools/` and `tools/tests/` **except** `tools/comfortsim.sh` (read-only to B) |
| C, driver and Lua (the coordinator, inline) | `.busted`, `.luacheckrc`, `src/`, `tests/` |
| D, documents | under `docs/`: the process documents ported from XB (`cicd-gitops-design.md`, `changelog-design.md`, `prerelease-design.md`, `release-checklist.md`, `dev-loop.md`, `composer-remote.md`, `composer-checklist.md`), the manual's source `docs/driver-manual.md`, and `docs/README.md` |
| Coordinator | `CLAUDE.md`, `docs/design.md`, `docs/comfortsim-model.md`, `docs/status.md`, this contract, integration, commits, GitHub settings |

No agent runs `git` or `gh`. Others are editing the rest of the checkout at the same time: a check that fails because of a file you do not own is reported in the hand-back, not fixed. Where your files must agree with another owner's (a tool's flags in a document, a workflow calling a tool), follow XB's interface exactly, so both sides land on the same thing.

## 7. Done

`tools/setup-checks.sh` (once), then `tools/check.sh --strict` passes, `tools/build.sh` and `tools/build.sh --dev` each produce `build/daikin_local.c4z`, every spec and tool test passes, and `python3 tools/check_links.py --unlinked` lists nothing a visitor needs. Then the coordinator commits, opens the PR, turns on branch protection with the required checks, auto-merge, Discussions, CodeQL default setup, private vulnerability reporting and the Scorecard workflow, syncs the labels, and sets the repository topics.
