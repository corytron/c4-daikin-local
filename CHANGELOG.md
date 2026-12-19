# Changelog

Every release of the Daikin One Local Thermostat driver for Control4
(`daikin_local.c4z`), newest first, with what changed since the release
before it, written for the people who install and use it. A version X.Y is
the GitHub release tagged `vX.Y` and has its own name, which every build of
it keeps; the release notes say what the name means. A version can be
published as several builds: the build number is the commit count of the
released commit and the Driver Version that Composer shows for the device,
and a newer build of a version replaces the files of its release. Unreleased
collects what the next release changes. Prereleases for testers
(X.Y-beta.N), development builds and builds installed only for tests are not
listed; what a prerelease brought is in the release that follows it. There
is no release yet.

## Unreleased

### Added

- A driver skeleton, **Daikin One Local Thermostat (community)**: it loads in Composer and shows its version and its Documentation tab, and does nothing else yet. The repository is run as the author's other Control4 drivers are: CI, the Release workflow, signed packages and issue forms (#10).

### Known limits

- Nothing a controller can run yet: the repository holds the design contract and the simulation contract (#1).
- Design: 127 edge cases over the life of the thermostat, the Control4 project and the sensors are researched, and a decision is proposed for each: what the driver does by itself, what it offers, and what it never does without a click (#11).
- Design: the thermostat's own schedule switched off is a requirement of the driver; Control4 runs the periods (#2).
- Design: first write tests on a real One Touch (firmware 4.1.6): how it accepts and refuses writes, its setpoint steps and its minimum heat/cool gap are measured and in the contract (#2).
- Design: the comfort engine's exact rules are revision 2: the rules the edge-case research, the first simulation runs and the measurements on a real thermostat called for are written in, and the simulation is rebuilt on them before the design review (#15).
- Design: the driver will find thermostats by mDNS, let the dealer pick one, and follow it when its address changes (#8).
