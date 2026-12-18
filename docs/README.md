# The docs folder

What each file here is for, and whether it describes the project as it is
now or is a dated record. Every Markdown file of this folder is listed once.

One rule runs through all of them: [`status.md`](status.md) is the single
page of the present. Every other note keeps its history as written, with
dated "Superseded" or "Current" lines where behaviour changed later. Where a
note and `status.md` disagree about the present, `status.md` and the code
win.

The project is at its **design stage**: the driver is a skeleton that loads
and does nothing, and nothing of it runs on the house. The design contract
is [`design.md`](design.md); the control logic is developed against a GPU
Monte Carlo simulation, specified in
[`comfortsim-model.md`](comfortsim-model.md), before any of it is written
in Lua.

The dealer's manual is [`driver-manual.md`](driver-manual.md);
`tools/build.sh` renders it into the driver's Documentation tab in
Composer. What each release changed is in
[`CHANGELOG.md`](../CHANGELOG.md); the working rules of the AI sessions that
build the driver are in [`CLAUDE.md`](../CLAUDE.md).

Labels used below: **current** = kept true for the driver and the tools as
they are; **contract** = the specification a piece was built against, with
dated notes where it changed later; **record** = a dated note that stays as
written.

The process documents (runbooks and process contracts below) are those of
the author's Hue driver
([corytron/c4-hue-driver](https://github.com/corytron/c4-hue-driver)),
ported through his Xbox driver
([corytron/c4-xbox-driver](https://github.com/corytron/c4-xbox-driver)) by
the scaffold (#10). They describe a process that has not yet been exercised
here: no release has been cut and nothing has been installed.

## Start here

- [`status.md`](status.md) (current): what runs on the house, what exists,
  the state of each gate, what is open.
- [`design.md`](design.md) (contract): the v1 contract: the decision index,
  the gates G0 to G5, the probe questions, finding and following the
  thermostat, the comfort engine's exact semantics, the sensor manager, the
  Control4 surface, failure handling, the simulation, the open questions.
  Read by the section.
- [`driver-manual.md`](driver-manual.md) (current): the dealer and owner
  manual, the source of the Documentation tab. Today it describes the
  skeleton: what the driver is for, that the build does nothing yet, its
  properties.

## Contracts

- [`comfortsim-model.md`](comfortsim-model.md) (contract): the simulation
  contract: its pieces, the modelled world, the trace format the Lua
  replays, the invariants, the mutations, the design study for the review.
- Edge-case research (2026-12-18, #11): what can go wrong over the life of
  the system, row by row, each with its sources and a proposal. The
  decisions are in [`design.md`](design.md) section 11.
  [`edge-cases-daikin.md`](edge-cases-daikin.md) covers the thermostat and
  its equipment (rows T),
  [`edge-cases-control4.md`](edge-cases-control4.md) the driver's life in a
  Control4 project and the thermostat proxy (rows K), and
  [`edge-cases-sensors.md`](edge-cases-sensors.md) the temperature and
  occupancy sources (rows S).
- [`scaffold-design.md`](scaffold-design.md) (contract): the port of the
  Hue process kit through the Xbox driver (#10): names, numbers,
  placeholders, checks, the driver skeleton, ownership.

## Runbooks

How the work is done; each is kept in step with the tools. Ported with the
scaffold (#10) from the Xbox driver.

- [`release-checklist.md`](release-checklist.md) (current): what a build
  must pass on the development machine, the dev loop, Composer and with the
  owner at the thermostat (the thermostat passes from gate G2); the frame
  the first device freezes; how a release is named, cut and brought to the
  house; prereleases.
- [`composer-checklist.md`](composer-checklist.md) (current): the steps only
  Composer, a Navigator or the thermostat can show, each with its result;
  today the skeleton's, with the thermostat's to come from gate G2.
- [`composer-remote.md`](composer-remote.md) (current): how the Windows
  Claude Code session drives Composer Pro: the rules learned, the helper
  module, the workflow.
- [`dev-loop.md`](dev-loop.md) (current): the development loop: a `--dev`
  build fetches its Lua from `tools/devserver.py` (port 8088), reloads
  itself and ships its log back; dev packages reach the Windows session
  through `tools/serve_install.py` (port 8104); every bundle signed with the
  dev key.

## Process contracts

- [`cicd-gitops-design.md`](cicd-gitops-design.md) (contract): CI, the
  Release workflow, provenance, `deploy/house.yaml`, the house's desired
  against observed state, the drift workflow, the repository's settings.
- [`changelog-design.md`](changelog-design.md) (contract): the one
  `CHANGELOG.md`, its checks, the release notes and the Documentation tab's
  changelog.
- [`prerelease-design.md`](prerelease-design.md) (contract): prereleases
  for testers: versions, tags, notes, feedback, a prerelease before 1.0.

## To come

`probe-results.md` (the probe's tracked summary, gate G0).
