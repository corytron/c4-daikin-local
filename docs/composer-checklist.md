# Composer checklist

What only Composer, a Navigator or the thermostat itself can show, as steps
for the owner and the Windows session
([`composer-remote.md`](composer-remote.md)); each step is also a brief for
that session. A **Done** line under a step says when it was checked on the
house and what it showed, in the words of that day; **Open** means it has
not been checked yet. Step numbers never change once written, because
issues and Discussions cite them. What runs on the house and what is open
overall is [`status.md`](status.md); the design each step checks is
[`design.md`](design.md).

Ported 2026-12-18 with the scaffold (#10) from the Xbox driver's checklist
(corytron/c4-xbox-driver@d9dbb44 `docs/composer-checklist.md`). **Not yet
exercised here.** The driver is a skeleton at the design stage: it loads,
shows its version and its Documentation tab, and does nothing else
([`scaffold-design.md`](scaffold-design.md), section 5). The numbered steps
below are the ones that apply to the skeleton now. The thermostat's steps
come **from gate G2** ([`design.md`](design.md) section 1) and are listed
at the end as what they will cover, unnumbered until they are written.

## Before you start

- **Release builds.** A release reaches the house from GitHub
  ([`release-checklist.md`](release-checklist.md#deploy-to-the-house)):
  `tools/deploy.py start` writes the brief, and the Windows session
  downloads the package of the release from its GitHub URL (checksum
  checked) and installs it (step 1). A development build goes on the house
  only when the developer asks for a test (its `Driver Version` ends in
  `-dev`), and a release or the device's removal ends it. No release exists
  yet.
- **Capability changes need a reboot.** If an install makes Composer ask
  "Restart Director?", answer Yes, but it does not restart Director: the
  device keeps its old capabilities until you reboot the controller from
  System Manager (Tools > System Manager; it runs elevated, so only you can
  operate it). Then choose File > Refresh Navigators. Builds that change
  only Lua or connections take effect at once. Composer has no "Restart
  Director" command of its own. The skeleton declares no proxy and no
  capabilities; the build that adds the thermostat proxy (G2) is the first
  that needs the reboot.
- **Logs.** A device's Lua output is in its **Lua** tab in Composer. When a
  step asks for it, set that device's `Debug Mode` to On first and back to
  Off afterwards. A release build ships nothing to the VM; a development
  build ships its log to the dev server ([`dev-loop.md`](dev-loop.md)).
- **The thermostat is the house's.** The stock cloud thermostat driver
  controls it and stays installed until cut-over ([`design.md`](design.md),
  D20 and gate G5): no step removes, rebinds or reprograms it. A step that
  changes a setpoint, a mode or a hold runs only when you have said so, one
  step at a time, about a minute at most, and ends with the thermostat as
  it was found. The skeleton never talks to the thermostat.
- A quoted property or result text is the exact text to expect; `<...>`
  stands for a value that varies. Where a step does not quote, paste what
  you see.

The house on 2026-12-18 ([`status.md`](status.md)): no device of this
driver. When one is added, the placeholders are device id 9050 (and, from
G2, its proxy 9051) in "Room A".

## A. Install and update

1. Driver > "Add or Update Driver or Agent...", select `daikin_local.c4z`,
   Open. Expect "Update Succeeded: Drivers or agents were successfully
   updated: daikin_local.c4z" (the text Composer Pro 3.4.2 shows for the
   owner's other drivers), and within a minute every device of this driver
   showing the new `Driver Version`. A right-click "Update Driver" is only
   for reloading the same version ("Versions are equal. Do you want to
   overwrite...?").
   - **Open.**
2. Once a device exists, every update is **in place**. Never delete and
   re-add the device: a re-added device has a new device id, an empty
   store, and its connections and every programming line that names it are
   gone. Expect the device's properties to read as before the update
   (`Debug Mode` unchanged) and the update to change nothing at the
   thermostat.
   - **If Composer asked "Restart Director?"**: reboot the controller as
     described under "Before you start", wait until Composer has Director
     again, choose File > Refresh Navigators, then check this step again.
   - **Open** (repeated at each update).

## B. Adding the driver

3. Add the driver (Items search: "Daikin One Local Thermostat (community)",
   manufacturer "Daikin") to a scratch room, unless the brief names another
   room. Expect one device with no proxy and no connections, and no dialog.
   - **Open.**
4. The Properties page shows **Driver Version** (read-only) with the build
   number, `<N>`, or `<N>-dev` for a development build, and **Debug Mode**
   (Off by default). A development build also shows **Dev Server**, empty
   until the dev loop is used ([`dev-loop.md`](dev-loop.md)); a release
   build does not.
   - **Open.**
5. The Actions tab lists no action, and the Connections view lists none for
   the device.
   - **Open.**
6. The Documentation tab opens and shows the manual: what the driver is
   for, that this build does nothing yet, its properties, and the changelog
   at the bottom.
   - **Open.**
7. The Lua tab, with `Debug Mode` On, then a driver update or a Director
   restart: one line saying the build loaded and does nothing yet, and no
   `[ERROR]` line. Set `Debug Mode` back to Off.
   - **Open.**
8. Removing the test device (before the first release, at the end of the
   session that added it): Composer's delete of that device alone; the
   stock cloud driver and its device untouched.
   - **Open.**

## C. The thermostat (from gate G2)

Not written yet, and not numbered until it is. When G2 opens, its issue's
acceptance criteria become numbered steps here, and each later gate adds
its own. What they will cover, from [`design.md`](design.md):

- Finding and choosing the thermostat: the Found Thermostats list, the
  pick, the follow when its address changes, a typed address
  ([`design.md`](design.md) section 3.1, DF1 to DF8).
- What a Navigator shows and does for the thermostat: current temperature,
  setpoints, mode, state, humidity, preset and hold
  ([`design.md`](design.md) section 6). The thermostat proxy's facts there
  (its name, capabilities, presets, limits) are **unverified** until K1 to
  K4 are settled; no step is written from them before that.
- The driver's properties, variables, events and commands
  ([`design.md`](design.md) section 6).
- Sensor slots and what another driver's sensor exposes to this one
  (K5, gate G3).
- Failure handling: the thermostat offline and back, a driver restart, a
  change made at the wall ([`design.md`](design.md) section 7, D10).
- Periods and occupancy (gate G4), and the cut-over that removes the stock
  driver (gate G5).

## What to paste back

For each step: the property texts as shown, what the Navigator and the
thermostat did, the times where asked, and the Lua output of the device a
step names (its Lua tab in Composer). When something differs from the
expectation, the exact wording matters: it tells us which code path ran.
Replace addresses, MAC addresses, the thermostat's host name and name,
Control4 device ids and room names with the placeholders of
[`scaffold-design.md`](scaffold-design.md), section 3.
