# Daikin One local thermostat driver for Control4

[![CI](https://github.com/corytron/c4-daikin-local/actions/workflows/ci.yml/badge.svg)](https://github.com/corytron/c4-daikin-local/actions/workflows/ci.yml)
[![OpenSSF Scorecard](https://api.scorecard.dev/projects/github.com/corytron/c4-daikin-local/badge)](https://scorecard.dev/viewer/?uri=github.com/corytron/c4-daikin-local)
[![Latest release](https://img.shields.io/github/v/release/corytron/c4-daikin-local)](https://github.com/corytron/c4-daikin-local/releases/latest)
[![Changelog](https://img.shields.io/badge/changelog-CHANGELOG.md-blue)](CHANGELOG.md)
[![License](https://img.shields.io/github/license/corytron/c4-daikin-local)](LICENSE)

**Documents:** [Current state](docs/status.md) · [Design contract](docs/design.md) ·
[Simulation model](docs/comfortsim-model.md) · [Owner's manual](docs/driver-manual.md)
(the driver's Documentation tab, a stub until there is a driver) ·
[Changelog](CHANGELOG.md) · [Design notes](docs/README.md) ·
[Contributing](CONTRIBUTING.md) · [Security policy](SECURITY.md) ·
[Code of conduct](CODE_OF_CONDUCT.md) · [License](LICENSE) and [notice](NOTICE)

> **Nothing to install yet.** The project is at its design stage: the
> contract is written, the real thermostat has been read but not yet
> written to, and the driver in this repository is a skeleton that loads in
> Composer, shows its version and its Documentation tab, and does nothing
> else. There is no release. [`docs/status.md`](docs/status.md) says where
> the work stands.

**Daikin One Local Thermostat (community)** (a working name) will be a
Control4 DriverWorks driver for the **Daikin One Touch** thermostat, and
the other Daikin One thermostats, over Daikin's Local API: plain HTTP on the
local network, no cloud account in the control path. An independent
personal project for one home, offered as is under the Apache License 2.0.
Not affiliated with, endorsed by or supported by Daikin, ecobee or Snap One
(Control4); see [License, trademarks and provenance](#license-trademarks-and-provenance).

## What it will do

To Control4 it will be one ordinary thermostat. Behind that it adds three
things the thermostat cannot do by itself:

- **Averaging** of several room temperature sensors (any Control4
  temperature source), so the house is held to the rooms people are in, not
  to the hallway the thermostat hangs in.
- **Occupancy weighting** of those sensors.
- **Home / Away / Sleep periods** run from Control4's presets and schedule.

The Local API reports the thermostat's temperature but cannot accept one,
so the driver will steer by shifting the setpoint it sends, inside a clamp,
and fall back to the thermostat's own reading when its sensors go quiet. It
will find thermostats on the network by mDNS, let the dealer pick one, and
follow it when its address changes. Every one of these is a decision of the
design contract, [`docs/design.md`](docs/design.md), which holds the
details; none of it is built yet.

The control logic is developed against a Monte Carlo simulation of the
thermostat, the house, the sensors and the people in it, run on a GPU,
before any of it runs on a real system
([`docs/comfortsim-model.md`](docs/comfortsim-model.md)).

## Status

[`docs/status.md`](docs/status.md) is the one-page current state: what the
house runs, what was measured on the thermostat, and what is open. The work
goes through gates ([`docs/design.md`](docs/design.md), section 1): the
probe of the real thermostat (G0), a design review (G1), then three
versions, each adding one layer, and the cut-over, after which the stock
cloud driver is removed. No thermostat code is written before G1. Every open
item is an [issue](https://github.com/corytron/c4-daikin-local/issues),
tracked on the project board "Daikin driver"; what each release changes
will be in the [changelog](CHANGELOG.md).

What the first release is planned to need, from the contract (not yet
verified): a Control4 controller on OS 3.3.0 or newer managed with Composer
Pro, and a Daikin One thermostat on the controller's network with its Local
API turned on.

## Download

There is nothing to download yet. When there is, releases and prereleases
will be on the
[Releases page](https://github.com/corytron/c4-daikin-local/releases),
built and attached by the repository's Release workflow
([`release.yml`](.github/workflows/release.yml)) from `main`, never by hand.
Each will carry the driver (`daikin_local.c4z`), `SHA256SUMS.txt`,
`manifest.json` (the build, the commit and each package's sha256), and a
Sigstore build-provenance attestation (`attestations.sigstore.json` and
`daikin-drivers.intoto.jsonl`), which you will be able to check with
`gh attestation verify` as each release's notes show. Releases are numbered
`X.Y` and named; prereleases for testers are `X.Y-beta.N`
([`docs/prerelease-design.md`](docs/prerelease-design.md)).

## Privacy

What the driver is designed to send ([`docs/design.md`](docs/design.md),
sections 3 and 9): plain HTTP to the thermostat on your local network, and
mDNS questions on the local network to find it. Nothing to Daikin's cloud,
to the author, to GitHub or anywhere else, and no update check. Daikin's
Local API has no authentication: anything on the same network can control
the thermostat, with or without this driver ([SECURITY.md](SECURITY.md)).

## Documentation

- **[`docs/status.md`](docs/status.md)**: what runs and what is open.
- **[`docs/design.md`](docs/design.md)**: the contract: the decisions, the
  probe of the thermostat, the comfort engine's exact semantics, and the
  open questions.
- **[`docs/comfortsim-model.md`](docs/comfortsim-model.md)**: the
  simulation the comfort engine is built against.
- **[`docs/driver-manual.md`](docs/driver-manual.md)**: the owner's manual,
  rendered by the build into the driver's Documentation tab with the
  changelog at its end.
- **[`docs/`](docs/README.md)**: every design note, and how the project is
  run: CI, releases and the house
  ([`docs/cicd-gitops-design.md`](docs/cicd-gitops-design.md)), the
  changelog ([`docs/changelog-design.md`](docs/changelog-design.md)), the
  release checklist ([`docs/release-checklist.md`](docs/release-checklist.md)),
  the development loop on a controller ([`docs/dev-loop.md`](docs/dev-loop.md)),
  and the Composer session that installs and tests builds
  ([`docs/composer-remote.md`](docs/composer-remote.md),
  [`docs/composer-checklist.md`](docs/composer-checklist.md)).

## Security

Report anything security-sensitive privately, never in a public issue:
[`SECURITY.md`](SECURITY.md) says how, what counts and what is checked
automatically.

## Contributing

Bug reports, questions and pull requests are welcome;
[CONTRIBUTING.md](CONTRIBUTING.md) says what a contribution has to respect,
lists the checks, and has the pull request checklist. Everyone taking part
follows the [code of conduct](CODE_OF_CONDUCT.md). Questions go to the
repository's Discussions.

### Build from source

[`tools/build.sh`](tools/build.sh) packages the driver with Snap One's
public driver packager, which you clone yourself (nothing of Snap One's is
vendored here). Today it builds the skeleton: a driver that loads and does
nothing, useful only to work on the project.

```sh
git clone https://github.com/snap-one/drivers-driverpackager ~/c4-tools/drivers-driverpackager
tools/build.sh          # -> build/daikin_local.c4z and build/manifest.json
tools/build.sh --dev    # development build: dev loop, Lua command window, the dev key; never install or share it as production
```

It needs bash, a full clone of this repository (the build number is the
commit count, so a shallow clone stamps the wrong one), Python 3 and `lxml`,
which the packager imports (`python3-lxml` on Debian and Ubuntu); set
`DP3=/path/to/dp3/driverpackager.py` if the packager lives elsewhere. CI and
the Release workflow fetch the packager at commit
`16eef8beb70303606f066524cda516b2aa7ce38d`. The package carries the
`LICENSE` and `NOTICE` files. A release build leaves out the development
modules and the `DEV-ONLY` parts of `driver.xml`, and `tools/build.sh`
refuses to package one that still has them.

Lint and tests run on Lua 5.1 with `luacheck`, `busted` and `dkjson` from
luarocks (the versions CI pins are in
[`.github/workflows/ci.yml`](.github/workflows/ci.yml)); the specs run the
driver against a fake DriverWorks runtime.
[`tools/check.sh`](tools/check.sh) runs every check CI runs, on every core;
[CONTRIBUTING.md](CONTRIBUTING.md) lists them and how to install their
tools. The simulation runs on the development machine's GPU through
[`tools/comfortsim.sh`](tools/comfortsim.sh); it is a development tool,
never part of the driver.

### Repository layout

```
src/daikin_local/   the driver: driver.lua, driver.xml, common/ (the author's shared Lua
                    modules; devloop for development builds only), www/ (the Documentation
                    tab); dk/, this driver's own modules, comes after the design review
tests/              busted specs and the fake DriverWorks runtime; later the simulation's
                    traces, replayed through the driver's Lua
tools/              build.sh; check.sh (every check, as CI runs it) and setup-checks.sh (its
                    tools, the Python ones hash-pinned in requirements-checks.txt); parallel.py;
                    lua_limits.py; deploy.py (the house: release download and verification, the
                    deployment record, the brief) and serve_install.py; changelog.py and
                    manual.py; check_links.py and check_doc_tabs.py; the dev loop
                    (devserver.py, devctl.py); the GitHub tooling (labels_sync.py,
                    code_scanning_issue.py, gh-discussion.py); the Windows session's Composer
                    automation (composer/, collect.py); comfortsim.sh (the simulation); the
                    unit tests of the Python tools in tests/
deploy/             house.yaml: the desired state of the author's house
docs/               status, the contract, the simulation model, the manual's source, process
                    notes (see docs/README.md)
.github/            the workflows (CI, Release, Drift, labels, Scorecard, code scanning triage,
                    Dependabot auto-merge), the labels, the release-note templates, the release
                    names and their meanings, Dependabot's settings, the issue and pull request
                    templates, CODEOWNERS
```

At the top level: [`LICENSE`](LICENSE) and [`NOTICE`](NOTICE),
[`CHANGELOG.md`](CHANGELOG.md), [`CONTRIBUTING.md`](CONTRIBUTING.md),
[`SECURITY.md`](SECURITY.md), [`CODE_OF_CONDUCT.md`](CODE_OF_CONDUCT.md),
[`CLAUDE.md`](CLAUDE.md) (the working rules of the AI sessions that build
and test the driver) and the settings of luacheck (`.luacheckrc`), busted
(`.busted`), ruff (`ruff.toml`) and gitleaks (`.gitleaks.toml`).

### How a change reaches the house

The author's house will be the one installation, run from the repository
([`docs/cicd-gitops-design.md`](docs/cicd-gitops-design.md)):

1. A change is a pull request that closes an issue. Four checks must pass
   before it can merge: *Lint and test (Lua 5.1)*, *Build the .c4z
   packages*, *Tooling checks (shell, Python, XML, workflows)* and *Secrets
   and private data*; the branch must be up to date with `main`. `main`
   takes nothing else, and the rule binds the maintainer too.
2. A release or prerelease is cut from `main` by the Release workflow: it
   lints, tests, builds, writes the notes from `CHANGELOG.md`, and attaches
   the package, the checksum, the manifest and the attestations.
3. [`deploy/house.yaml`](deploy/house.yaml) says which release and build the
   house should run (`release: none` until the first release is installed).
   Changing it is a pull request of its own.
4. The `house` environment of the repository records what was actually
   installed; `tools/deploy.py` and the Drift workflow compare the two and
   keep one issue labelled `deploy` open while they differ.
5. `python3 tools/deploy.py start` downloads the release, verifies it,
   records the deployment and writes a brief; the author's Windows Composer
   session installs the package through *Add or Update Driver or Agent...*
   (the controller has no install API, so this click is never automatic);
   `python3 tools/deploy.py done` records the result, which closes the
   issue.

The thermostat's stock cloud driver stays installed as the fallback until
the cut-over ([`docs/design.md`](docs/design.md), D20).

## License, trademarks and provenance

Licensed under the **Apache License, Version 2.0**; see [`LICENSE`](LICENSE)
and [`NOTICE`](NOTICE). The software is provided "AS IS", without warranties
or conditions of any kind. Once it exists, it will change the setpoints and
the mode of a heating and cooling system on its own: try it on a test system
first, keep a Composer backup, and understand that your dealer may not
support third-party drivers.

Daikin, Daikin One and Daikin Fit are trademarks of Daikin Industries, Ltd.
ecobee is a trademark of ecobee Inc. Control4, Composer and DriverWorks are
trademarks of Snap One, LLC. The names are used only to say which equipment
the driver works with. This project is not affiliated with, endorsed by or
supported by Daikin, ecobee or Snap One, and uses no logo of theirs.

How the thermostat is controlled comes from Daikin's publicly published
Local API reference, open-source projects and measurements of the author's
own thermostat, each cited in [`docs/design.md`](docs/design.md). No code or
text of Daikin's, Snap One's or another project is copied here. Composer
Pro and DriverWorks are licensed by Snap One to dealers; nothing of Snap
One's SDK is included, and the packager is fetched at build time.
