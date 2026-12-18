# Contributing

<!-- Ported from corytron/c4-xbox-driver@d9dbb44 CONTRIBUTING.md. -->

This is a personal project for one Control4 home, offered as is: there is no
roadmap and no support obligation. Bug reports, questions and pull requests
are welcome all the same. This page says what a contribution has to respect
and how it reaches `main`; the [README](README.md) says what the driver is
meant to do and how it is built, and [`docs/status.md`](docs/status.md)
where the work stands (today: the design stage, with a driver skeleton and
no thermostat code).

## License of contributions

Contributions are accepted under the Apache License 2.0 (License §5, inbound
= outbound): by submitting a pull request you agree that your contribution is
licensed under the same terms as the project, without any additional terms or
conditions. No contributor agreement is needed. Signing off your commits
(`git commit -s`, the Developer Certificate of Origin) is welcome but
optional.

## What never goes into the repository

- **Code or text from Snap One.** Nothing from `drivers-common-public`,
  `drivers-template-code-public`, `drivers-driverpackager` or the DriverWorks
  documentation (API, Fundamentals, proxy references): their license keeps them
  confidential and assigns derivative works to Snap One. Cite a documentation
  file by name when you rely on it; do not quote it, and re-implement rather
  than vendor. The packager is cloned separately by whoever builds.
- **Daikin's material.** No text, pictures or software of Daikin's, and
  nothing extracted from the thermostat's firmware or from a Daikin app.
  Facts about the Local API (an endpoint, a field, a value, a timing) are
  fine in your own words, with the source they come from: Daikin's
  published Local API reference, an open-source integration's code (file and
  function), or a capture of your own thermostat reduced to placeholders.
- **Another driver's code.** Not the stock Daikin driver's, not an ecobee
  driver's, not any other vendor's. What another driver exposes in Composer
  (a property, a variable, a binding) may be described, with how it was
  observed.
- **Private data.** Never a real LAN address (nor the house's public
  address), MAC address (with or without separators), mDNS host name of a
  thermostat (it carries the end of its MAC address), serial number, Daikin
  account or e-mail address, Wi-Fi name or password, room, sensor or project
  name, key or certificate, and no screenshot of a real project. Captures
  and logs of a thermostat count too: its mDNS record carries its name, MAC
  address and firmware, and `GET /query/info` its name, so reduce them to
  placeholders before they go anywhere. Use only these placeholders, in
  code, tests and documents, the manual and the README included
  ([`docs/scaffold-design.md`](docs/scaffold-design.md), section 3, and the
  top of [`docs/design.md`](docs/design.md)):

  | What | Placeholder |
  | --- | --- |
  | Thermostat IP address | `10.0.2.180` (a second thermostat `10.0.2.181`) |
  | Thermostat MAC address | `00:00:5E:00:53:D1` |
  | Thermostat mDNS host | `daikinone-thermostat-0053d1.local` |
  | Thermostat name | "Thermostat A" |
  | Controller IP address | `10.0.2.10` |
  | Development machine (the VM) | `192.0.2.7` |
  | Windows machine (Composer) | `192.0.2.8` |
  | Keys and passwords | `TEST-KEY-NOT-REAL`, `TEST-PASSWORD-NOT-REAL` |
  | Control4 device ids | this driver 9050, its proxy 9051, sensors 9060 to 9067, a room 9100 |
  | Room names | "Room A" to "Room H" |

  Any other example address comes from the RFC 5737 ranges (`192.0.2.0/24`,
  `198.51.100.0/24`, `203.0.113.0/24`), any example e-mail address from the
  documentation domains (`example.com`, `example.net`, `example.org`).
  Screenshots show no house: invented names, or the house's own texts
  painted over (`tools/composer/Shots.ps1`). The owner's own notes, the
  handoff, the raw probe captures and the ops log live in `local/`, which
  git ignores; nothing there is ever committed. These rules are enforced:
  the `secrets` check runs `gitleaks` with the repository's rules
  (`.gitleaks.toml`) over the working tree and the git history (in CI, the
  history of the commit under test, on every pull request and push to
  `main`; locally in `tools/check.sh`, the history of every branch and tag
  you have), refuses an address of the house's ranges in any file git
  tracks or would track, and fails if git tracks anything under `local/`.
  The rules let the placeholders and a few textbook examples through
  (`.gitleaks.toml` lists them); other addresses, a MAC address outside the
  documentation range, a thermostat's mDNS host name that is not the
  placeholder, a password or serial number written beside the word that
  names it, a real e-mail address and anything that looks like a key, a
  token or a private key fail the check. A test that must show what a
  refused value looks like builds it when it runs, so no such value is a
  literal in the source. The tools that post to GitHub
  (`tools/gh-discussion.py`, `tools/deploy.py`) refuse the same kinds of
  data, and GitHub's secret scanning with push protection is on as well.
- **Logos, badges or trade dress** of Daikin, ecobee or Snap One, and any
  wording that suggests affiliation, certification or endorsement. "For
  Daikin One thermostats" and "over Daikin's Local API" describe
  compatibility and are the phrasings to use.

## Conventions

- **Spec first.** [`docs/design.md`](docs/design.md) is the contract. A
  change cites its section or decision, and a departure updates the
  contract in the same pull request. No thermostat code (engine, sensors,
  client, proxy) is written before the design review, gate G1 (section 1).
- **Lua 5.1.** The controller runs the driver under LuaJIT with Lua 5.1
  semantics: no 5.2+ features, no C modules, and no `require` of anything
  that is neither packaged in the driver nor part of the controller's
  documented Lua environment. Only documented DriverWorks APIs; when a
  call's behaviour is uncertain, say in the PR what you verified on a
  controller and what you assumed, naming the documentation file.
- **The thermostat's interface.** Only endpoints, fields and values with a
  source: Daikin's Local API reference, an open-source integration's code,
  or a probe of a thermostat (date, model, firmware), recorded in
  `docs/design.md` (section 2) and marked verified, documented or assumed.
  Never invent a field. Nothing but the keys the contract documents is ever
  written to the thermostat, and a new key needs the owner's approval in
  its issue (`docs/design.md`, D21).
- **The simulation comes first.** The comfort engine is developed against
  the Monte Carlo simulation of
  [`docs/comfortsim-model.md`](docs/comfortsim-model.md), run on the
  development machine's GPU (`tools/comfortsim.sh`). A change to the
  engine changes the simulation's model in the same pull request, the
  traces CI replays through the Lua are written again
  (`tools/comfortsim.sh --write-fixture`), and the invariants of
  `docs/design.md` (section 4.5) hold. The simulation is a development
  tool, never a dependency of the driver.
- **Style.** Tabs for indentation, lines of at most 120 characters,
  `luacheck src tests tools` clean (the rules are in `.luacheckrc`,
  including the list of DriverWorks entry points the driver defines). The
  Lua modules are `common.` (the author's shared code) and `dk.` (this
  driver's, under `src/daikin_local/dk/`).
- **Tests.** `busted` specs in `tests/spec/*_spec.lua`, in the style of the
  existing ones, run the driver against the fake DriverWorks runtime in
  `tests/helpers/` (add a method there when the driver starts using a new
  documented API, mirroring the real colon-call signature), with every
  identifier a placeholder. Every change of behaviour comes with a spec;
  `busted tests` stays green.
- **One build for every package.** `tools/build.sh` builds one package per
  `src/*/driver.xml` (one today, `daikin_local.c4z`), with the shared
  modules under `src/daikin_local/common/` (release builds without the
  development modules), and stamps every package with the same build number
  (the commit count).
- **A package's identity and frame never change.** Once any device of a
  package exists, its file name, its proxy and its connections, events,
  commands, variables and LIST items stay as they are (additions only). A
  change of proxy needs a new package with its own file name and `<name>`,
  and a device moves to it by a written cutover, never by an update. Never
  declare `<replaces>`.
- **Texts users read.** Property texts and status lines are part of the
  contract: the manual (`docs/driver-manual.md`, which `tools/build.sh`
  turns into the driver's Documentation tab) quotes them. A change to one
  changes the manual too, and `docs/status.md` records what now runs.
- **Automation needs a contract first.** Anything that acts on its own over
  the life of the system (moving a setpoint, changing a mode or a period,
  following an address, writing to the thermostat) starts with the
  lifecycle corner cases on every side, written up under `docs/` with a
  decision per case (`docs/design.md`, section 1.1): automatic, offered, or
  forbidden without a click. Automation that makes a later manual fix
  harder is wrong.
- **Control4 is the source of truth.** Periods and automations live in
  Control4 (`docs/design.md`, section 9); the thermostat's own schedule is
  turned off.
- **Local network only, little polling.** Discovery is mDNS on the local
  network and control is plain HTTP to the thermostat: no cloud endpoint,
  update check or internet lookup, not even as a fallback. The Local API
  pushes nothing, so state is polled at the cadence `docs/design.md`
  (section 9) sets and says why.
- **Tooling.** Python under `tools/` is 3.12 or newer, standard library
  only, `ruff` clean under `ruff.toml` (`ruff check tools` and `ruff format
  --check tools`), with `unittest` tests under `tools/tests/`. A new tool is
  written to use every core from the start, with the same verdict and
  output as a serial run (`JOBS`, under [Checks](#checks)). Shell scripts
  are bash with `set -euo pipefail` and `shellcheck -S style` clean. The
  Windows session's PowerShell under `tools/composer/` passes
  PSScriptAnalyzer at severity Error and stays ASCII only (Windows
  PowerShell 5.1 reads a file without a byte order mark as ANSI). Workflows
  pass `actionlint` and `zizmor`: every action pinned to a full commit SHA
  with the version in a trailing comment, every job with `timeout-minutes`
  and the least `permissions:` it needs.
- **Commits.** Small, working steps with clear messages; one branch and one
  pull request per feature, linked to its issue (`Closes #N` in the pull
  request; the checklist below says when an issue comes first).

## Checks

One script runs every check, the same way on your machine and in CI:

```sh
tools/setup-checks.sh   # once: ruff, zizmor, shellcheck, actionlint and gitleaks into ~/.local/bin, without sudo
tools/check.sh          # before a pull request
```

`tools/setup-checks.sh` needs `python3 -m pip` and `curl`, installs
shellcheck only when none is on `PATH`, and downloads actionlint and
gitleaks for Linux x86_64 only. The other tools come from elsewhere:
`luacheck`, `busted` and `dkjson` from luarocks for Lua 5.1 (the versions CI
pins are in `.github/workflows/ci.yml`), and `pwsh` with PSScriptAnalyzer
for the `powershell` check.

| Check | What it runs | What it covers |
| --- | --- | --- |
| `lua-lint` | `luacheck src tests tools` (through `tools/parallel.py luacheck`) | the driver and the specs |
| `lua-test` | `busted tests` (through `tools/parallel.py busted`) | the specs, against the fake DriverWorks runtime |
| `lua-limits` | `python3 tools/lua_limits.py` (with `luac5.1`) | no function under `src/` above 180 locals or 50 upvalues, well inside Lua 5.1's limits |
| `shell` | `shellcheck -S style tools/*.sh` | the shell scripts, `tools/comfortsim.sh` included |
| `python-lint` | `ruff check tools`, `ruff format --check tools` | the Python tooling |
| `python-test` | `python3 -B -m unittest discover -s tools/tests` (through `tools/parallel.py unittest`) | the tooling's unit tests |
| `xml` | an `xml.etree` parse | every `src/*/driver.xml` is well-formed |
| `powershell` | `Invoke-ScriptAnalyzer -Path tools/composer -Recurse -Severity Error` in `pwsh` | `tools/composer/`; skipped without `pwsh` |
| `workflows` | `actionlint`, `zizmor --min-severity medium .github/workflows` | `.github/workflows/` |
| `secrets` | `gitleaks dir`, `gitleaks git` with `.gitleaks.toml`, a search for the house's address ranges, and a look at what git tracks under `local/` | the working tree, then the history: of every local branch and tag on your machine, of the commit under test in CI; fails if git tracks anything under `local/` |
| `house` | `python3 tools/deploy.py validate` | `deploy/house.yaml`, the house's desired state |
| `changelog` | `python3 tools/changelog.py check` | `CHANGELOG.md`'s format, and a name and its meaning for every version (`.github/codenames.json`, `.github/codename-notes.json`) |
| `links` | `python3 tools/check_links.py` | every link in every Markdown file and in the Documentation tab resolves |
| `doc-tabs` | `python3 tools/check_doc_tabs.py` | nothing in the Documentation tab runs or fetches anything from outside the package |

The checks run at the same time and report in the order of the table;
`tools/parallel.py` runs luacheck, busted and the Python tests as one
process per file (luacheck in shards of files) on every core and prints what
a serial run prints. `JOBS=N` caps how many processes run at once (default:
the number of cores); `JOBS=1` runs everything one at a time.
`tools/check.sh --only <name>...` runs a selection, `--help` lists the
names. A check whose tool is not installed is reported as `skip` and does
not fail the run; CI runs the same script with `--strict`, where a skip is a
failure, in four jobs whose names are the required checks on `main`: *Lint
and test (Lua 5.1)* (`lua-lint`, `lua-test`, `lua-limits`), *Build the .c4z
packages* (beside the Lua job: `tools/build.sh`, then a check that every
package carries `LICENSE` and `NOTICE` and that `build/manifest.json`
describes them), *Tooling checks (shell, Python, XML, workflows)* (`shell`,
`python-lint`, `python-test`, `xml`, `powershell`, `workflows`, `house`,
`changelog`, `links`, `doc-tabs`) and *Secrets and private data*
(`secrets`). The project has no end-to-end harness yet, so there is no
`e2e` check. Without `pwsh`, run `--strict` with `--only` and every other
name. The tool versions are pinned with their sha256: actionlint and
gitleaks in `tools/setup-checks.sh`, which verifies what it downloads, and
ruff, zizmor and shellcheck-py in `tools/requirements-checks.txt`, which pip
enforces (`--require-hashes`). The simulation (`tools/comfortsim.sh`) needs
the development machine's GPU and is not a check; its traces are, once
the Lua engine exists.

## Pull request checklist

- For anything bigger than a typo, an issue comes first; the pull request
  says `Closes #N`.
- `tools/check.sh` passes (CI runs the same checks with `--strict`) and
  `tools/build.sh` builds `daikin_local.c4z`.
- A change to the comfort engine changes the simulation's model and its
  traces in the same pull request.
- The manual (`docs/driver-manual.md`) and `docs/status.md` are updated if
  behaviour, a text or a property changed.
- A change to what the driver does, or to what its documentation says, adds
  a line under `## Unreleased` in `CHANGELOG.md`, written for owners and
  dealers, with the issue number
  ([`docs/changelog-design.md`](docs/changelog-design.md)); the Release
  workflow writes the release notes from it.
- A new document: if visitors of the project page would find it useful, the
  README links it; a design note, contract or research note goes in
  [`docs/README.md`](docs/README.md).
- A change to the `driver.xml` `<capabilities>` block is called out in the
  PR description: installing it makes Composer ask "Restart Director?", and
  users must reboot their controller from System Manager before it loads.
- No private data: the `secrets` check runs gitleaks, but grep for your own
  addresses, your thermostat's MAC address and mDNS name, room names and
  accounts before pushing all the same; the rules are above.
- Say whether you ran it on a controller, and with which Control4 OS and
  which thermostat model and firmware; an untested change is fine if it
  says so.

## Labels and merging

Issues and pull requests carry the labels in `.github/labels.json`, which a
workflow keeps in sync (it creates and updates labels and never deletes
one): among them `daikin-api` for Daikin's Local API (endpoints, fields,
firmware behaviour), `simulation` for the comfort-engine simulation,
`probe` for a measurement of the real thermostat or of another driver in
Composer, `composer` for what Composer and Director do, `hardware` for what
needs the thermostat, the controller or a person in the house to close,
`research` for read-only research that ends in a note under `docs/`, and
`question` for a decision the maintainer has to make. The issue forms set
`bug`, `enhancement` or `beta-feedback`; the maintainer adds the rest.
Three labels belong to automation: `deploy` marks the one issue that the
Drift workflow (`tools/deploy.py drift --issue`) keeps open while
`deploy/house.yaml` and the recorded deployment differ, `security` also
marks the one code scanning issue the triage workflow keeps
([SECURITY.md](SECURITY.md)), and `dependencies` marks Dependabot's pull
requests. Labels sort issues and pull requests only: the release notes are
written from `CHANGELOG.md`.

A pull request is merged by the maintainer once the four checks are green,
the branch is up to date with `main`, every review conversation is resolved
and the review is done; branch protection holds the maintainer to the same
rules. The one exception is Dependabot's weekly update of the pinned
actions, proposed no sooner than seven days after an upstream release
(security updates come at once), which merges on its own when the checks
pass. Its weekly update of the Python check tools in
`tools/requirements-checks.txt` is reviewed like any other pull request, and
nothing else is auto-merged.

## Reporting a problem

Open a GitHub issue with the bug report form, or the Beta feedback form for
a prerelease; each asks for what is needed (Driver Version, Control4 OS
version, the thermostat's model and firmware, how it is set up, the property
texts, the Lua output), with your addresses, MAC address and mDNS name
replaced by the placeholders above and no account or password. Questions go
to [Discussions](https://github.com/corytron/c4-daikin-local/discussions).
For something security-sensitive, use GitHub's private vulnerability
reporting on this repository ([SECURITY.md](SECURITY.md)) instead of opening
a public issue. Everyone taking part follows the
[code of conduct](CODE_OF_CONDUCT.md).
