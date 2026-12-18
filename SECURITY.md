# Security policy

<!-- Ported from corytron/c4-xbox-driver@d9dbb44 SECURITY.md. -->

This is a personal project for one Control4 home, offered as is under the
Apache License 2.0. Security reports are welcome all the same and are
handled in good faith, on a best-effort basis.

## Supported versions

**None yet: there is no release, and the driver is at its design stage**
(2026-12-18; [`docs/status.md`](docs/status.md)). Once there is a release,
only the **latest release** on the
[Releases page](https://github.com/corytron/c4-daikin-local/releases) will
be supported: the `daikin_local.c4z` attached to it, identified by the build
number it shows as **Driver Version** in Composer. Older builds get no
fixes; update in place through Composer's *Add or Update Driver or
Agent...*. Prereleases for testers (`X.Y-beta.N`) are not supported
versions: what you find in one goes to its Beta feedback form, or, when it
is security-sensitive, privately as below. Development builds
(`tools/build.sh --dev`) are for the developer's own test system, carry the
developer's dev-loop key, and are never supported as a production driver;
their Driver Version reads the build number followed by `-dev`, so one can
be told from the release of the same number.

Until there is a release, reports about the repository itself (the
workflows, the tooling, the build, a leak of private data) are in scope as
below.

## Reporting a vulnerability

Please do not open a public issue for anything security-sensitive. Use
GitHub's private vulnerability reporting on this repository (**Security >
Report a vulnerability**, or
<https://github.com/corytron/c4-daikin-local/security/advisories/new>). If
that is not available to you, contact the author privately through his
GitHub profile, [@corytron](https://github.com/corytron), instead of posting
details anywhere public.

Include the build number (Driver Version), the Control4 OS version, the
thermostat's model and firmware, what you found and how to reproduce it.
Replace your LAN addresses, the thermostat's MAC address and its mDNS name
with the placeholders ([CONTRIBUTING.md](CONTRIBUTING.md) lists them).
Never send your Daikin account's password.

## The threat model

The driver is designed to talk to one thing, the thermostat, on the local
network: plain HTTP to its Local API, and mDNS questions to find it and
follow its address ([`docs/design.md`](docs/design.md), sections 3 and
3.1). It holds no key, token or password of the thermostat's, because the
Local API has none. This section says what that design means for security;
it will be held to the driver as the driver is built.

### What the thermostat offers on the local network

Daikin's Local API has **no authentication**. Anything that can reach the
thermostat's address can read its state and change its mode and setpoints,
with or without this driver. That is the thermostat's design, not a
vulnerability of this driver; keeping the thermostat on a trusted network
(or its own VLAN) is the home network's job. The API is plain HTTP, so
anything on the path can also read or change what the driver sends and
receives.

mDNS is unauthenticated too: anything on the network can answer for a
thermostat. The driver picks a thermostat by the dealer's choice, pins it by
its MAC address, and confirms an address it learns from mDNS with the
thermostat itself before it moves to it (`docs/design.md`, section 3.1).

### What counts

- **What the driver writes to the thermostat.** Only the keys the contract
  documents, within the limits the thermostat reports and the clamp the
  driver's settings set (`docs/design.md`, D21 and section 4). A way to make
  a release build write another key, a setpoint outside the clamp, or
  write in a loop, counts.
- **What the driver talks to.** A release build talks to the thermostat it
  was given and to the mDNS multicast group, nothing else. A way to make it
  talk to another host (by a forged mDNS answer that it follows without
  confirmation, for example), open a port on the controller beyond what
  mDNS needs, or reach the internet, counts.
- **What the driver accepts from the network.** Anything at the
  thermostat's address, or on the path to it, can answer the driver, and
  anything on the network can answer mDNS. What the driver takes in is
  meant to be bounded before it is used (lengths, numbers; JSON decoded
  under `pcall`) and cleaned before it reaches a Composer row or the log. A
  crafted answer that crashes or hangs the driver, forges a log line, makes
  it drive the heating or cooling outside its clamp, or makes it adopt a
  thermostat other than the pinned one, counts.
- **What reaches the driver from inside Control4.** Control4 does not tell
  a driver which driver sent it a command, so any driver in the same
  project, or programming, can send the device commands and sensor values,
  and the driver cannot authenticate them. The controller, and whoever can
  change its project in Composer, are inside the trust boundary. A sensor
  value is still bounded before it reaches the comfort engine; a value that
  makes the engine leave its clamp or stop falling back to the thermostat's
  own reading counts.
- **The development loop.** Development builds (`--dev`) fetch driver code
  from a developer's machine (`tools/devserver.py`, port 8088, plain HTTP on
  the LAN) and run actions queued with `tools/devctl.py`. The controller
  acts only on bundles and command lists signed with HMAC-SHA256 under the
  developer's dev key, which never crosses the wire, and the server's admin
  token is new at every start; but each development package carries the
  key, so a development package is never handed to anyone and never
  installed as the production driver. A development or test package is
  served to the controller only for the one download of its install, from a
  temporary folder under a random path (`tools/serve_install.py`, port
  8104). A release build carries none of it: not the dev-loop module, the
  key, the development commands or the development-only parts of
  `driver.xml`, and `tools/build.sh` refuses to package a release build that
  still has one. A released package that carries any of it, or a way to
  make a release build fetch or run code from the network, is a
  vulnerability.
- **Private data leaving the house.** The thermostat's address, MAC
  address, mDNS name and serial number, and the house's room names, are the
  owner's. The project's own tooling refuses LAN addresses, MAC addresses,
  thermostat mDNS names, e-mail addresses and passwords written beside
  their name in what it posts to GitHub (`tools/gh-discussion.py`,
  `tools/deploy.py`), the screenshot tooling in what it lets out of the
  Windows machine (`tools/composer/Shots.ps1`), and the `secrets` check in
  the repository. A way past any of them counts.
- **The release packages.** A package attached to a release that was not
  built and attested by the Release workflow from `main`, or a way to make
  that workflow build from anything else, counts.

Not covered here: Control4 OS, Composer Pro and Director belong to Snap
One; the thermostat, its firmware and its Local API to Daikin; the drivers
that feed room sensors to this one to their authors. Report problems in
them there.

## What is checked automatically

Set up with the repository's kit on 2026-12-18;
[`docs/status.md`](docs/status.md) says which of it is switched on today.

- **Secrets and private data.** Every pull request and every push to `main`
  runs `gitleaks` with the repository's rules (`.gitleaks.toml`) over the
  working tree and the git history of the commit under test; locally,
  `tools/check.sh` runs the same rules over the tree and the history of
  every local branch and tag, refuses an address of the house's ranges, and
  fails if git tracks anything under `local/`, where the author keeps his
  private notes, the handoff and the raw probe captures. A real key, token,
  private key, LAN address, MAC address or thermostat mDNS name that is not
  a placeholder, e-mail address, or password or serial number written
  beside its name fails it. GitHub's secret scanning and push protection
  are on as well.
- **The Documentation tab.** Composer shows the driver's Documentation tab
  in a web view, so the `doc-tabs` check (in `tools/check.sh` and CI's
  tooling job) refuses a script, a frame, an embedded object, an `on…=`
  attribute, or a source or stylesheet that is not a relative path in it.
- **Code scanning.** GitHub's CodeQL default setup scans the Python tooling
  and the workflows on every pull request, every push to `main` and weekly,
  and OpenSSF Scorecard's findings land beside them on the Security tab.
  After each push to `main` the code scanning triage workflow waits for the
  scans of that commit and keeps one issue labelled `security`, *Code
  scanning: N open alert(s) on main*: opened when alerts appear, updated
  when the set changes, closed when none remain. It never dismisses an
  alert: the maintainer fixes each through a pull request or dismisses it
  with its reason, and checks secret scanning alerts separately, since the
  workflow's token cannot read them. CodeQL has no Lua support: the driver
  is covered by luacheck and the busted specs.
- **Pinned dependencies.** Every GitHub Action in the workflows is pinned to
  a full commit SHA. Dependabot proposes updates once a week, grouped, no
  sooner than 7 days after an upstream release (its cooldown; security
  updates are not delayed), and Dependabot security updates are on. Action
  updates merge on their own once the four required checks pass; updates of
  the Python check tools, pinned with the sha256 of every file in
  `tools/requirements-checks.txt`, are reviewed by hand. Snap One's packager
  and the luarocks tools are pinned in the workflows (a commit, exact
  versions) and moved by hand after reading their changes.
- **OpenSSF Scorecard** rates the repository's practices (pinned actions,
  branch protection, token permissions, signed releases) on every push to
  `main`, when branch protection changes, and weekly:
  <https://scorecard.dev/viewer/?uri=github.com/corytron/c4-daikin-local>.
- **Build provenance.** The Release workflow checks the tag, lints and tests
  in one job, and builds the package from a clean checkout in another,
  which installs none of the lint and test tools; all of them have
  read-only access. A last job, which runs no third-party code, compares
  every packaged file with the commit it was built from, then signs one
  build-provenance attestation for the package; the bundle is also attached
  to the release as `attestations.sigstore.json`, and its in-toto envelope
  as `daikin-drivers.intoto.jsonl`. Once there is a release, verify a
  download with

  ```sh
  gh attestation verify daikin_local.c4z --repo corytron/c4-daikin-local \
    --signer-workflow corytron/c4-daikin-local/.github/workflows/release.yml \
    --source-digest <commit> --signer-digest <commit> --deny-self-hosted-runners
  ```

  where `<commit>` is the `commit` from the release's `manifest.json`, and
  check the checksum against `SHA256SUMS.txt`. The two digests tie the
  package to the commit it was built from and to that commit's own Release
  workflow. Use GitHub CLI 2.102.0 or newer: `--signer-workflow` is what
  makes the Release workflow the only accepted signer, and older versions
  either lack it or match only the start of the workflow's path
  (GHSA-wjmr-j3rp-mh2g). `tools/deploy.py start` runs the same check before
  an install on the author's house, checks that the tag's commit is on
  `main`, and refuses a package that fails any of it. A package that fails
  either check was not built by this repository's Release workflow: do not
  install it, and report it.

## What to expect

A personal project: no service level, no bounty. The author reads reports
as soon as he can, confirms receipt, and fixes a confirmed problem in a new
build on the Releases page, with a release note saying what changed. You are
credited there if you want to be. Please allow a reasonable time before
publishing details.
