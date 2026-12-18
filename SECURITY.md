# Security policy

A Control4 DriverWorks driver for Daikin One thermostats, kept by one person
for one home. Not affiliated with Daikin or Snap One.

## Reporting a vulnerability

Please do not open a public issue for anything security-sensitive. Use
GitHub's private vulnerability reporting on this repository (**Security >
Report a vulnerability**), or contact the author privately through his GitHub
profile, [@corytron](https://github.com/corytron). Replace your LAN addresses
with the placeholders `docs/design.md` lists.

## Scope

In scope: the driver's code and packages, how it parses what the thermostat
and its sensor sources send, and the build and repository.

Out of scope: the thermostat's firmware, and the fact that Daikin's Local API
has no authentication. Anything on the same network can control the
thermostat; keeping it on a trusted network is the home network's job.

A reply within about a week. Volunteer project: no bounty, no deadline.
