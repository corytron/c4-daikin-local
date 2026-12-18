## {version} "{codename}" (build {build})

{codename_note}

Released {date}.

Install every `.c4z` file of the release through Driver ▸ "Add or Update Driver or Agent…" in Composer Pro, updating every Daikin One Local Thermostat device in place; never delete and re-add one (that loses the thermostat it follows, its sensor slots, its settings and every binding and programming line that names it). Then run File ▸ Refresh Navigators, so that touch screens and the Control4 app pick up the thermostat's controls. When the changes below say the driver's capabilities changed, reboot the controller from System Manager afterwards: on OS 3.x, Composer's "Restart Director?" does not load them.

### New in build {build}

{this_build}

### What you get

- **Daikin One Local Thermostat (community)** driver: a Daikin One thermostat as an ordinary Control4 thermostat, controlled over Daikin's Local API on the local network, with no cloud account in the control path. It holds the house to the average of the room sensors you give it, weighted by occupancy, runs Home / Away / Sleep periods from Control4, and falls back to the thermostat's own reading when its sensors go quiet. What it does in detail, its properties, its actions and what it needs set on the thermostat are in the owner's manual on its Documentation tab.

The driver's Documentation tab ends with the full list of releases.

### Requirements

- A Control4 controller on OS 3.3.0 or newer, managed with Composer Pro. The changes above name the OS, Composer and thermostat firmware versions each build was tested on.
- A Daikin One thermostat on the controller's network with its Local API turned on (found by mDNS and followed when its address changes; no fixed address needed). The Documentation tab says how to turn the Local API on.

### Verify a download

```sh
sha256sum -c SHA256SUMS.txt
for f in *.c4z; do gh attestation verify "$f" --repo corytron/c4-daikin-local --signer-workflow corytron/c4-daikin-local/.github/workflows/release.yml; done
```

`gh` 2.102.0 or newer, in the folder that holds every file of the release. `manifest.json` names the build, the commit and each package's sha256.

### Earlier builds of {version}

{history}

Every release so far: [CHANGELOG.md](https://github.com/corytron/c4-daikin-local/blob/main/CHANGELOG.md).

### License

Apache License 2.0 (LICENSE and NOTICE travel inside each `.c4z`). Daikin, Daikin One and Daikin Fit are trademarks of Daikin Industries, Ltd.; ecobee is a trademark of ecobee Inc.; Control4, Composer and DriverWorks are trademarks of Snap One, LLC. This project is not affiliated with, endorsed by or supported by Daikin, ecobee or Snap One.
