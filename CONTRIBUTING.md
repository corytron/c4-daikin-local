# Contributing

A personal project: a Control4 DriverWorks driver for Daikin One thermostats
over Daikin's Local API, built for one home. Issues and pull requests are
welcome; there is no roadmap. Please read the [code of conduct](CODE_OF_CONDUCT.md).
A security problem is not an issue: see [SECURITY.md](SECURITY.md).

Not affiliated with, endorsed by or supported by Daikin, ecobee or Snap One.

## Rules

- **Spec first.** [`docs/design.md`](docs/design.md) is the contract. A change
  cites its section, and a departure updates the contract in the same pull
  request.
- **Nothing copied** from Snap One's SDK code or documentation, from Daikin's
  documentation beyond interface facts, or from another vendor's driver. Say
  in the pull request where each fact about the thermostat came from.
- **No private data.** Never a real LAN address, MAC, room, project or device
  name, or a screenshot of a real project. The placeholders are at the top of
  `docs/design.md`.
- **The simulation follows the driver.** A change to the comfort engine
  changes its model and the replayed fixture in the same pull request
  ([`docs/comfortsim-model.md`](docs/comfortsim-model.md)).

## Flow

1. Issue first. 2. Branch from `main` with the issue number in the name.
3. Pull request with `Closes #N`; never push to `main`. 4. A change to what
the driver does or what its documentation says adds a line under
`## Unreleased` in `CHANGELOG.md`, with the issue number.

`tools/check.sh` runs every check CI runs; run it before every commit.
