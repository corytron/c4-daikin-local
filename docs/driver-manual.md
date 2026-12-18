# Daikin One Local Thermostat (community)

A Control4 driver, in design, for Daikin One thermostats over Daikin's Local API on the home network. This build is a skeleton: it loads, shows its version and this page, and does nothing else. It does not talk to any thermostat. This is an independent, community-written driver: it is not made, endorsed or sponsored by Daikin, Snap One or Control4.

> **Before you start.** This build is for development and review only: it cannot control a thermostat, so do not remove or replace the driver that controls your thermostat today. Keep a Composer backup before you install or update. Update the driver in place (Driver > Add or Update Driver or Agent); never delete the device and add it again, because that loses its settings and every connection and programming line that names it. The driver needs Control4 OS 3.3.0 or later.

[TOC]

## What it does

Nothing yet. The project is at its design stage: the design is being reviewed, and no thermostat code has been written. A device of this build reads its own version, writes one line to its Lua tab when it loads, and sends nothing on the network.

## What it is designed to do

The plans below are the design, not features of this build; they may change at the design review, and the [design contract](https://github.com/corytron/c4-daikin-local/blob/main/docs/design.md) is where they are kept.

- To Control4, one ordinary thermostat, controlled over Daikin's Local API on the home network, with no cloud in the control path.
- Averaging of several room temperature sensors, with occupancy weighting, and Home, Away and Sleep periods run from Control4.
- Control4 runs the periods, so the thermostat's own schedule must be switched off at the thermostat (Settings > schedule). It has to be off and stay off: this will be a requirement of the driver, not an option. The thermostat's local interface cannot switch the schedule, so the driver cannot do it for you; it will report when the schedule seems to be on.
- Finding thermostats on the network by mDNS, letting the dealer pick one, and following it when its address changes.

The control logic is developed against a simulation before it is written for the controller. The [project status](https://github.com/corytron/c4-daikin-local/blob/main/docs/status.md) says how far the work has come.

## What you need

- A Control4 controller on OS 3.3.0 or later, and Composer Pro.
- For this build, nothing else: it does not use a thermostat.

## Setup

1. Add the driver to a room (Items > Search: Daikin One Local Thermostat). It has no connections to make.
2. Read **Driver Version** on its Properties page. There is nothing else to set.

## Properties

| Property | What it is |
|---|---|
| Driver Version | Read-only. The build number of the installed driver. A development build shows the number followed by `-dev`. |
| Debug Mode | Off (default) or On. On writes the driver's steps to the Lua tab; turn it off again afterwards. |

A development build also shows **Dev Server**, which the project's developers use to load new code during a test; leave it empty. A release build does not have it.

## Actions

None.

## Events for programming

None.

## Troubleshooting

| What you see | What to do |
|---|---|
| Driver Version is empty | The driver did not finish loading: set Debug Mode to On, update the driver in place, and read the Lua tab. |
| A Driver Version ending in `-dev` | A development build is installed. It is meant for a test only; ask whoever installed it. |
| Something else | Set Debug Mode to On, repeat the problem, read the Lua tab, then set it back to Off. Remove addresses, MAC addresses, device names and room names before posting a log anywhere. |

## Limits

- This build does not control, read or find a thermostat.
- No property, action or event beyond those listed above exists yet.

## License and project

The source, the design and the issue tracker are on [GitHub](https://github.com/corytron/c4-daikin-local). Report a problem through its issues; for a security problem use its private vulnerability reporting.

Not affiliated with, endorsed by or sponsored by Daikin, Snap One or Control4. Daikin and Daikin One are trademarks of Daikin Industries, Ltd. Control4 is a trademark of Snap One, LLC. Licensed under the Apache License 2.0.

<!-- CHANGELOG -->
