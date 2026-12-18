<!-- Keep it short. The checklist is the one in CONTRIBUTING.md.
     Ported from corytron/c4-xbox-driver@d9dbb44 .github/PULL_REQUEST_TEMPLATE.md. -->

## What

<!-- The change in a sentence or two. -->

Closes #<!-- the issue this pull request fixes; open one first for anything bigger than a typo -->

## Why

<!-- The problem it solves or the behaviour it changes, and the section or decision of
     docs/design.md it implements or changes (a departure updates the contract in this
     pull request). If the driver would act on its own over the life of the system
     (changing a setpoint, a mode or a period, writing a key to the thermostat), name
     the contract section that decided it. -->

## How it was tested

- [ ] `tools/check.sh` passes: every check CI runs (lint, specs, Lua limits, shell,
      Python, XML, PowerShell, workflows, secrets, the house's desired state, the
      changelog, the links and the Documentation tab; CI runs the same script with
      `--strict`)
- [ ] A change of behaviour comes with a spec
- [ ] **Simulation.** A change to the comfort engine changes its model in the same pull
      request, the replayed fixture is written again (`tools/comfortsim.sh
      --write-fixture`), and the reference and the GPU port agree
      (`tools/comfortsim.sh --ref-parity N`; `docs/comfortsim-model.md`)
- [ ] `tools/build.sh` builds every `.c4z` package (one per `src/*/driver.xml`; today
      `daikin_local.c4z`)
- [ ] On hardware: <!-- Control4 OS version, Composer Pro version, thermostat model and
      firmware, the equipment it runs, what you changed and what you saw at the
      thermostat and in Composer; or "not run on a controller", which is fine if said -->

## Checklist

- [ ] **Capabilities.** This PR does not change a `driver.xml` `<capabilities>` block.
      If it does, say so prominently above: installing it makes Composer ask "Restart
      Director?" and every user must reboot their controller from System Manager before
      the new build loads.
- [ ] **Writes to the thermostat.** Nothing but the keys the contract documents is
      written to the thermostat (`docs/design.md`, D21); a new key has the owner's
      approval in its issue.
- [ ] **No private data.** No real LAN address, MAC address, mDNS name, serial number,
      Daikin account, room, sensor or Composer project name, key or screenshot of a real
      project; the placeholders of `docs/scaffold-design.md`, section 3.
- [ ] **No third-party text.** Nothing from Snap One's SDK repositories or
      documentation, nothing of Daikin's documentation beyond interface facts, and no
      other driver's code; a fact about the Local API names its source (the published
      reference, an open-source project, or a capture from a thermostat, reduced to
      placeholders).
- [ ] **Manual.** `docs/driver-manual.md` (the source of the Documentation tab) is
      updated if behaviour, a property text, an action, a binding, a status line or a
      setting the driver needs on the thermostat changed.
- [ ] **Changelog.** A change to what the driver does or what its documentation says
      has a line under `## Unreleased` in `CHANGELOG.md`, written for the people who
      install and use the driver, with the issue number (`docs/changelog-design.md`).
- [ ] **Status.** `docs/status.md` is updated if what runs or what is open changed.
- [ ] **Documents.** For a new document: decided whether visitors of the project page
      would find it useful, and if so the README links it (a design note goes in
      `docs/README.md`).
