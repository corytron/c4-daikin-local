## {release} beta {beta} "{codename}" (build {build})

{codename_note}

**A prerelease for testing**, not a release: version {version}, built {date}, with what is coming in {release}, published so that it can be tried before it is released.
<!-- if stable -->
GitHub marks it Pre-release and never Latest, so the project's download links keep serving the stable release.
<!-- end if -->
<!-- if no stable -->
GitHub marks it Pre-release and never Latest; the project has no stable release yet.
<!-- end if -->

<!-- if stable -->
It follows the stable release [{stable}](https://github.com/corytron/c4-daikin-local/releases/tag/v{stable_version}). The changes below are everything since then: they are what to try.
<!-- end if -->
<!-- if no stable -->
It comes before the first release of this project: there is no stable release to compare it with ("Going back" below). The list below is everything the driver does so far: it is what to try.
<!-- end if -->

<!-- if stable -->
### Changes since {stable_version}
<!-- end if -->
<!-- if no stable -->
### What to try
<!-- end if -->

{this_build}

### Install

Install every `.c4z` file of the prerelease through Driver ▸ "Add or Update Driver or Agent…" in Composer Pro, updating every Smarter Daikin One Thermostat device in place; never delete and re-add one (that loses the thermostat it follows, its sensor slots, its settings and every binding and programming line that names it). Then run File ▸ Refresh Navigators. When the changes above say the driver's capabilities changed, reboot the controller from System Manager afterwards: on OS 3.x, Composer's "Restart Director?" does not load them.
<!-- if no stable -->
The first time there is no device to update yet: add a Smarter Daikin One Thermostat device in the thermostat's room, pick the thermostat from those it found on the network, and give it its room sensors. The driver's Documentation tab says how, and how to turn the thermostat's Local API on. Keep the thermostat's stock Control4 driver installed until you are happy with this one.
<!-- end if -->

### Going back

<!-- if stable -->
Install every `.c4z` file of the [latest stable release](https://github.com/corytron/c4-daikin-local/releases/latest) the same way: through "Add or Update Driver or Agent…", in place, never deleting a Smarter Daikin One Thermostat device, then File ▸ Refresh Navigators. Going back to an older build has not been tested yet, so afterwards read the device's properties and check the setpoints, the mode and the current period at the thermostat itself rather than assume. Programming lines that use a command, an event, a variable or a condition that only this prerelease has point at nothing after going back: disable or delete them first.
<!-- end if -->
<!-- if no stable -->
There is no stable release to go back to yet. Install the build you ran before the same way, in place, or delete the Smarter Daikin One Thermostat device and let the thermostat's stock driver take over again. Afterwards check the setpoints and the mode at the thermostat itself: what this driver last sent stays there until something changes it.
<!-- end if -->

### Feedback

Report what you tried and what you saw with the [Beta feedback form](https://github.com/corytron/c4-daikin-local/issues/new?template=beta-feedback.yml), or tell the person who sent you this link. Replace LAN addresses, the thermostat's MAC address and its mDNS name with placeholders, and never paste your Daikin account or the thermostat's serial number. Report a security problem privately, as the [security policy](https://github.com/corytron/c4-daikin-local/security/policy) says, never in an issue.

### Verify a download

```sh
sha256sum -c SHA256SUMS.txt
for f in *.c4z; do gh attestation verify "$f" --repo corytron/c4-daikin-local --signer-workflow corytron/c4-daikin-local/.github/workflows/release.yml; done
```

`gh` 2.102.0 or newer, in the folder that holds every file of the prerelease. `manifest.json` names the build, the commit and each package's sha256.

### License

Apache License 2.0 (LICENSE and NOTICE travel inside each `.c4z`). Daikin, Daikin One and Daikin Fit are trademarks of Daikin Industries, Ltd.; ecobee is a trademark of ecobee Inc.; Control4, Composer and DriverWorks are trademarks of Snap One, LLC. This project is not affiliated with, endorsed by or supported by Daikin, ecobee or Snap One.
