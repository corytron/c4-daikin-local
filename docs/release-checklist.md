# Release checklist: what a build must pass before it is called good

Ported 2026-12-18 with the scaffold (#10) from the Xbox driver's release
checklist (corytron/c4-xbox-driver@d9dbb44 `docs/release-checklist.md`,
itself the Hue project's,
[corytron/c4-hue-driver](https://github.com/corytron/c4-hue-driver),
`docs/release-checklist.md`), adapted to this driver. **Not yet exercised
here**: the driver is a skeleton at the design stage that loads and does
nothing, no release exists, and nothing of this project runs on the house
([`status.md`](status.md)). Sections 0 and 2 apply to the skeleton now; the
thermostat checks of sections 1, 3 and 4 apply **from gate G2** (v0.1,
[`design.md`](design.md) section 1), and each gate adds its acceptance
criteria to them when its issue opens.

The owner's rule: after any code change that is more than a text, test for
functional regressions on the dev loop **and** on the real system before the
code is called good. Three passes, in this order (then section 4 once after
each thermostat firmware update that changes anything the driver relies on,
and section 5 once after each controller OS upgrade); every line is a check
with its expected result. Results go into the build's issue (hardware
findings as comments), and [`status.md`](status.md) sums them up.

Three rules hold for every pass on the house (`CLAUDE.md`, comfort safety): nothing that
needs more than about a minute of waiting blocks a build (questions only
time answers are left to the real driver's log); nothing holds the
thermostat away from its normal state overnight for a test; and anything
that changes what the thermostat or the heating and cooling does (a
setpoint, a mode, a hold) runs only after the owner has said so, one step at
a time, about a minute at most, and puts the thermostat back as it found it.
Before gate G1 nothing is written to the thermostat at all, and only the
keys [`design.md`](design.md) D21 allows are ever written.

## 0. On this VM

- `tools/check.sh --strict --only lua-lint lua-test lua-limits shell
  python-lint python-test xml workflows secrets house changelog links
  doc-tabs` passes (every check but `powershell`, which needs `pwsh`; CI
  runs that one): `luacheck src tests tools` clean, `busted tests` green, no
  Lua function over 180 locals or 50 upvalues, the shell and Python tooling
  clean (`tools/comfortsim.sh` included), every `driver.xml` well-formed,
  the workflows clean under actionlint and zizmor, gitleaks clean over the
  tree and the history of every local ref (branches, tags, stashes,
  remote-tracking refs: on the VM the check reads `git log --all`, so a
  stale ref holding old history fails it until it is removed) and nothing
  tracked under `local/`, `deploy/house.yaml` valid, `CHANGELOG.md` and the
  codename files valid, every link in the Markdown files and the
  Documentation tab working, and nothing in the Documentation tab that runs
  or fetches from outside the package. `tools/setup-checks.sh` first if a
  tool is missing.
- `tools/build.sh` (release) and `tools/build.sh --dev`: no release package
  holds `common/devloop.lua` or `common/devkey.lua` or a development-only
  module, and no release `driver.xml` a `DEV-ONLY` block (`tools/build.sh`
  refuses to package a release stage that still has one). Each dev package
  has the dev loop, carries the dev key as `common/devkey.lua` and is
  written 0600. The number of actions each build shows is
  `unzip -p build/daikin_local.c4z driver.xml | grep -c '<action>'`, the
  same as in `src/daikin_local/driver.xml` (0 for the skeleton).
  `build/manifest.json` names the build, the commit, `"dev": false` or
  `true`, and each package's checksum and size. Afterwards run
  `tools/build.sh` once more, so that no dev package stays in `build/`.
- `unzip -l build/daikin_local.c4z` lists `LICENSE` and `NOTICE`
  (Apache 2.0), and `unzip -p build/daikin_local.c4z
  www/documentation.html | grep -c '<!-- CHANGELOG -->'` is 0: the
  Documentation tab ends with the changelog rendered in place of its marker
  line.
- No LAN address, MAC address, thermostat mDNS host name or name, Control4
  device id, room or project name in `src/`, `docs/`, `tools/`, `tests/`:
  the `secrets` check (gitleaks with `.gitleaks.toml`, its
  `daikin-mdns-host` rule among them) covers the tree and the history; the
  placeholders of [`scaffold-design.md`](scaffold-design.md), section 3
  (thermostats 10.0.2.180 and 10.0.2.181, MAC `00:00:5E:00:53:D1`, host
  `daikinone-thermostat-0053d1.local`, name "Thermostat A", controller
  10.0.2.10, VM 192.0.2.7, Windows VM 192.0.2.8, Control4 device ids 9050,
  9051, 9060 to 9067 and 9100, rooms "Room A" to "Room H"), RFC 7042's
  documentation range of MACs, and e-mail addresses at the documentation
  domains are the only ones allowed (`.gitleaks.toml` names every exception
  and why). Probe captures, logs and the handoff stay in `local/`.
- **The simulation.** A build that changes the comfort engine or
  [`design.md`](design.md) section 4 changes the model, the GPU port and the
  trace fixture in the same pull request, and `tools/comfortsim.sh` runs
  clean on it: no invariant broken, every mutation caught
  ([`comfortsim-model.md`](comfortsim-model.md)). After gate G1 the Lua
  engine replays the fixture in `busted tests` and must match it event for
  event.
- **The frame.** What the first device on a controller froze can never be
  changed afterwards: the proxy and its binding, the connections, the
  capabilities, event ids and names, the order of the variables,
  conditional and command names. The skeleton has none of them; the frame
  is set by the first build that adds the thermostat proxy (gate G2), from
  the proxy facts [`design.md`](design.md) section 6 lists as unverified
  (K1 to K4) and settles before then. From that build on, a spec compares
  the frame with `driver.xml`, failing on a change or a removal. A build
  that changes `<capabilities>` is deployed with `tools/deploy.py start
  --note` naming the reboot, and the changelog says so for dealers.

## 1. Dev loop on the house (a dev build)

Build the `--dev` package with `tools/build.sh --dev` from the commit under
test and install it through the Windows session
([`composer-remote.md`](composer-remote.md)): served by `python3 -I
tools/serve_install.py build/daikin_local.c4z` (only that file, under a
random path, on port 8104 until it was downloaded; never `http.server` over
`build/` or `build/release/`), briefed with the URL and sha256 it prints,
recorded afterwards with `python3 tools/deploy.py record ... --no-manifest`
(or `--build <N>-dev`) as a development build ("Deploy to the house"
below). The device's `Driver Version` reads `<N>-dev`. `tools/devserver.py`
running (port 8088), the device's `Dev Server` set to the `host:port` it
prints, and `tools/devctl.py status` showing the driver polling
([`dev-loop.md`](dev-loop.md)). Then, through `tools/devctl.py run`, with
the shipped log as the evidence (`Debug Mode` On, back to Off after):

1. **Startup** (applies to the skeleton). The driver loads, `Driver
   Version` reads `<N>-dev`, the dev loop fetches its bundle and the shipped
   log shows the load; the skeleton opens no connection and sends nothing
   on the network but its dev-loop requests.
2. **The thermostat** (from gate G2). The acceptance criteria of G2 and of
   every later gate, as their issues list them ([`design.md`](design.md)
   section 1): finding and pinning the thermostat (section 3.1), reading its
   state, the writes that gate allows, the fail-safe and offline handling
   (section 7). Every write runs under the rules at the top of this page.
3. **The comfort engine** (from gate G3). The same behaviour the simulation
   judged, on the real house: the log's decisions agree with what the trace
   format records ([`comfortsim-model.md`](comfortsim-model.md), section 4).
4. **No error line** in the log through the whole session, and no address,
   MAC or host name in any shipped line other than the placeholders (the dev
   loop's redactor, [`dev-loop.md`](dev-loop.md#development-commands)).
5. **Ending.** The session ends the same day with no dev build steering the
   thermostat (a release install, the build of the last verified commit, or
   the device removed, as the brief says), the thermostat's setpoints and
   mode as they were found, and `deploy.py record` says what was installed.

## 2. Release build on the house (Windows session, Composer)

Install the release files from the GitHub release through `tools/deploy.py
start` and the brief it writes ("Deploy to the house" below); no "Restart
Director?" unless a capability changed (then the owner reboots the
controller from System Manager). After the first install, every install is
an update **in place** of the device already on the house (never delete and
re-add: a re-added device has a new id and loses its connections and its
pinned thermostat). Read:

1. `Driver Version` on every device of this driver = the build (a value
   ending in `-dev` is a development build, not the release); `Debug Mode`
   reads Off (a dev-loop session often leaves it On, and Director keeps the
   value through the release install).
2. The Properties page: no development-only rows (those between the
   `DEV-ONLY` markers of `driver.xml`, `Dev Server` among them); every other
   property as before the update.
3. The Actions tab: the release's actions only, as many as section 0
   counts.
4. The Documentation tab opens, shows the manual and ends with the
   changelog.
5. The Lua tab of the device during the install: no `[ERROR]` line.
6. Connections and programming: every binding and every programming line
   that names the device are still there after the update in place; after
   any change Navigator shows, File > Refresh Navigators.
7. The update itself changed nothing at the thermostat: no setpoint, mode or
   hold written by the start (from G2: a start reads first and acts only on
   what the design's start rules allow, [`design.md`](design.md) section
   4.4).
8. The stock cloud thermostat driver is still installed until cut-over
   ([`design.md`](design.md), D20 and gate G5).

## 3. The owner, at the thermostat and on a Navigator (from gate G2)

With the owner's say for each step, one at a time, each about a minute at
most and put back afterwards: the acceptance criteria of the gate the build
closes, as its issue lists them. Nothing here is written before G2: the
Navigator view and its behaviour are the thermostat proxy's
([`design.md`](design.md) section 6, unverified until K1 to K4 are
settled), and the manual describes them once they exist.

## 4. After a thermostat firmware update (from gate G2)

The thermostat can update its firmware, and an update can change what the
driver relies on: the Local API's fields, its mDNS announcement (the TXT
record the driver identifies the thermostat by), its answers to a write.
That any of them changes is assumed until seen; the lifecycle cases go into
`docs/edge-cases-daikin.md` before G2 ([`design.md`](design.md) section
3.1). Once per new firmware version, before a build is called good on it:

1. Before anyone touches the thermostat, the device's status: still found,
   still pinned to the same MAC, online, the firmware shown.
2. The read-only probe of [`design.md`](design.md) section 2 on the new
   firmware, its summary compared with the last one.
3. Sections 1 and 3 on the new firmware.
4. The firmware version and the result go into the build's issue and
   [`status.md`](status.md).

## 5. After a controller OS upgrade

Once per new controller OS version, before a build is called good on it:

1. `Driver Version` shows the build, not a "needs controller OS" text.
2. Sections 1 to 3 on the new OS (from G2, in particular that the mDNS
   binding still hears the thermostat's announcements).
3. The OS version and the result go into the build's issue and
   [`status.md`](status.md).

A build passes when every line reads as expected; anything else becomes an
issue naming the build number ([`status.md`](status.md) "Open" points at
it), and the release waits.

## Naming

- **Versions and tags.** A release is a version `X.Y`, tagged `vX.Y`,
  published as a GitHub release titled `X.Y "<codename>"` with the Release
  workflow's assets: every package of the manifest (today
  `daikin_local.c4z`), `SHA256SUMS.txt`, `manifest.json` and the provenance
  in two forms ("How a release is cut" below). A later build of the same
  version is cut by running the workflow with that version again: it moves
  the tag and replaces the attached files. When a new version number starts
  is the owner's decision. A prerelease is `X.Y-beta.N`, whose tag never
  moves ("Prerelease" below). The design's v0.1 to v0.3 are gates, not
  release versions.
- **Codenames.** Each X.Y has a codename, kept by every build and beta of
  that X.Y, in [`.github/codenames.json`](../.github/codenames.json), and a
  public blurb, one line that opens the notes of every build of the X.Y and
  says what the name means, in
  [`.github/codename-notes.json`](../.github/codename-notes.json). Both are
  added in one pull request before the first build of the X.Y, its first
  prerelease included. Both files start as `{}`: the Release workflow
  refuses every version whose X.Y they do not name, so nothing is released
  before 1.0 has its name and blurb. How a name is chosen is the owner's
  rule and never written in the repository.
- **Build numbers.** The driver file carries the build number, the commit
  count, as `Driver Version` (Control4 needs an integer there; a dev build
  shows `<N>-dev`); it is named in the release's `manifest.json`, in the
  release notes (step 4 below) and in `deploy/house.yaml` (`build:`). The
  README names no build and links to the Releases and Environments pages,
  and [`status.md`](status.md) names the build it describes.

**How a release is cut** (`.github/workflows/release.yml`; contract
[`cicd-gitops-design.md`](cicd-gitops-design.md), section 5):

1. Merge the code into `main`. Nothing is edited for the release itself.
2. Start the Release workflow: on the repository's Actions page, **Release ▸
   Run workflow**, enter the version (`1.0`, `1.1`, ...). The workflow
   builds `main`'s head and, once the packages are built and attested, tags
   it `v<version>` itself, force-moving an existing tag, in the same run (a
   run that fails earlier leaves the tag where it was). Pushing the tag by
   hand (`git tag -f -a vX.Y -m "X.Y" <commit on main>`, `git push --force
   origin vX.Y`) starts the same build; a tag that is not on `main` is
   refused.
3. The workflow's tag job checks the tag; its test job lints and tests with
   the pinned luarocks tools; its build job, on a fresh runner where no rock
   was installed, builds with read-only access and the pinned packager; its
   publish job, which runs no third-party code, checks what the build job
   handed over, compares every packaged file with the commit, signs the
   provenance and attaches to the release of the tag, creating it when
   missing, with the title and notes written from `CHANGELOG.md` (step 4):
   every package of `manifest.json`, `SHA256SUMS.txt`, `manifest.json` (tag,
   version, build, commit, build time, each package's sha256 and size),
   `attestations.sigstore.json`, the signed build provenance, and
   `daikin-drivers.intoto.jsonl`, the same provenance as in-toto JSON
   lines. A run for a moved tag replaces every file.
4. The release's title and notes come from [`CHANGELOG.md`](../CHANGELOG.md)
   on every run ([`changelog-design.md`](changelog-design.md)): before
   dispatching, make sure its `## Unreleased` entry lists what this build
   changes (a run with an empty entry fails in the build job, before
   anything is published), and for the first build of a new X.Y that its
   codename and blurb are in the two codename files (the workflow's first
   job refuses a run without them, before anything is built). Before the
   first release, read the "What you get" and "Requirements" of
   [`.github/release-notes.md`](../.github/release-notes.md) against the
   driver and its manual (the thermostat models and firmware the driver
   supports, Daikin's Local API switched on, the thermostat and the
   controller on one network, the minimum OS) and add the OS and Composer
   versions section 2 passed on. Check the release page: five assets with
   one package, the title `<version> "<codename>"`, the notes' first heading
   with this build and the blurb as their first paragraph. After the
   release, the desired-state pull request also runs `python3
   tools/changelog.py stamp --version X.Y --build N --date YYYY-MM-DD`, so
   `CHANGELOG.md` names the build that was published, and the Documentation
   tab ends with the same list.
5. Nothing is built on the VM for an install: the house gets these same
   files, downloaded from the release by `tools/deploy.py start` (next
   section).

## Deploy to the house

The house installation is run from the repository (contract
[`cicd-gitops-design.md`](cicd-gitops-design.md), sections 6 and 7):
[`deploy/house.yaml`](../deploy/house.yaml) is the desired state, a GitHub
Deployment on the environment `house` is the observed state, and the
Composer click stays with the Windows session and is never automatic, since
the controller has no install API. Until the first release the file says
`release: none` and `build: none` (nothing of this project is installed),
and with no Deployment recorded that is no drift: the drift workflow opens
no issue. After a release exists:

1. **Say what the house should run.** A pull request edits
   `deploy/house.yaml`: `release:` to the tag, `build:` to the release's
   build number (from its `manifest.json`), `drivers:` to exactly the
   packages of that manifest, `debug_mode: Off`. CI's `house` check
   validates the file offline (`python3 tools/deploy.py validate`;
   `validate --online` also compares `build:` and `drivers:` with the
   release's `manifest.json`); merge the pull request.
2. **The drift issue.** On the merge, the drift workflow
   (`.github/workflows/drift.yml`) opens one issue labelled `deploy`,
   `Deploy vX.Y (build N) to the house`; add it to the board (`gh project
   item-add 10 --owner corytron --url <issue>`).
3. **Prepare and record the intent.** On the VM, `python3 tools/deploy.py
   start`, with `--note "changes <capabilities>: the owner reboots the
   controller from System Manager after the install"` when the build changes
   a `driver.xml` `<capabilities>` block, and `--supersede` when an earlier
   deployment is still in progress. It downloads `manifest.json`,
   `SHA256SUMS.txt` and every package the manifest names from the release
   into `build/release/<tag>/`, verifies every sha256 against both files;
   that the manifest names this tag, says `dev: false`, and carries the
   file's build and the tag's commit; that the tag's commit is on `main`
   (GitHub's compare of the commit with `main`); and that each package's
   provenance attestation verifies with `gh attestation verify <file>
   --repo corytron/c4-daikin-local --signer-workflow
   corytron/c4-daikin-local/.github/workflows/release.yml
   --source-digest <commit> --deny-self-hosted-runners --format json`, its
   certificate naming `refs/heads/main` or `refs/tags/<tag>` and the tag's
   commit, so the Release workflow and nothing else signed it, from that
   commit and nothing older. It then creates the Deployment with status
   `in_progress` and writes `build/release/<tag>/BRIEF.md` (which names the
   signer and the gh that checked it) and `deployment.json`. A build the
   release does not carry, a manifest whose `tag` is not this tag or whose
   `dev` is not `false`, a commit off `main`, a package without an
   attestation or whose attestation fails, and a deployment of `house`
   still in progress (without `--supersede`) are refused. The check needs
   gh 2.102.0 or newer (2.51.0 to 2.101.0 match only the start of the
   workflow path, GHSA-wjmr-j3rp-mh2g; Ubuntu's own gh has no `gh
   attestation`), and `start` refuses an older one. `--tag` names another
   release than `deploy/house.yaml`'s.
4. **Send the brief.** `BRIEF.md` goes to the Windows Composer session as it
   is ([`composer-remote.md`](composer-remote.md)): the GitHub download URL
   and sha256 of every file, the PowerShell that fetches them into
   `C:\c4-daikin\drivers\<tag>\` and checks them with `Get-FileHash`, the
   Composer steps (Driver ▸ "Add or Update Driver or Agent…", every package
   at once, in place, never delete and re-add a device; "Overwrite Driver or
   Agent?" with "Current version is newer", once per package, answered Yes
   when the house runs a newer dev or feature-branch build), what to read
   back, the note, and the standing-approval sentence. It carries no LAN
   address, MAC address or thermostat identity.
5. **What the Windows session reads back.** Every device's `Driver Version`
   equals the build (a value ending in `-dev` is a development build, not
   the release), and no `Dev Server` row; `Debug Mode` and the other
   properties `deploy/house.yaml` names match it; no `[ERROR]` line in a
   device's Lua tab during the install; and whether Composer asked "Restart
   Director?". If it did, the build changed capabilities: answering Yes
   loads nothing, the owner **reboots the controller from System Manager**
   (it runs elevated; the Windows session cannot operate it), and the
   session reads `Driver Version` again afterwards.
6. **Record the result.** `python3 tools/deploy.py done --devices <count>`
   (with `--note` for anything worth keeping) re-reads the release's
   manifest, refuses when its assets changed since `start`, sets the
   deployment to `success` and closes the deploy issue with a comment
   naming the deployment; `python3 tools/deploy.py failed --note "<what the
   session saw; which build the house still runs>"` sets it to `failure`
   and adds the note to the deploy issue, which stays open. Both read
   `build/release/<tag>/deployment.json`; `--deployment ID` names the
   deployment instead.
7. **Check.** `python3 tools/deploy.py status` exits 0 when desired and
   observed agree (3 on drift, 1 on an error), and the `house` environment
   on the
   [Environments page](https://github.com/corytron/c4-daikin-local/deployments/house)
   lists every install, newest first. [`status.md`](status.md) and the
   README point there rather than naming the build.

An install made any other way is recorded after the fact with `python3
tools/deploy.py record --tag vX.Y --build N --at <ISO 8601 time with
offset, such as 2027-01-20T21:04:00-05:00> --note "..."`, so that the
observed state stays true. Without `--no-manifest` that is the release's
own packages installed by hand: its manifest must carry build N. A build
the release does not carry (a `--dev` build for the dev loop, a
feature-branch build for a hardware test; served by
`tools/serve_install.py`) takes `--no-manifest`, or `--build N-dev` as its
device shows it, and `--commit <sha>` names its commit (before the first
release, `--commit` without `--tag`): it is recorded as a development build
with no package hash, whatever its build number, and `status` and the drift
run show the house off its desired state until a release is installed
again.

## Prerelease

A prerelease puts a build in a tester's hands, or on the house, before the
release that carries it (contract [`prerelease-design.md`](prerelease-design.md)).
It is built, checked, attested and published as a release is ("How a
release is cut" above), from `main` only. What differs:

1. **Version and tag.** `X.Y-beta.N`: `X.Y` is the version still to come,
   later than every version in `CHANGELOG.md`, and `N` counts from 1, a new
   number for every build a tester gets. Start the Release workflow with
   that version (Release ▸ Run workflow ▸ `1.0-beta.1`): it tags `main`'s
   head `v1.0-beta.1`. The tag never moves, so a version whose tag exists
   fails before anything is built; take the next `N`. A prerelease carries
   its X.Y's codename and blurb; a new X.Y needs both in the codename files
   first, or the workflow refuses it. A prerelease may come before the first
   release, as `1.0-beta.N`: its notes then follow no release, and they
   give the way back of
   [`prerelease-design.md`](prerelease-design.md#7-a-prerelease-before-the-first-release)
   rather than release files.
2. **Changelog.** Nothing changes in `CHANGELOG.md`: the notes come from the
   same `## Unreleased` entry, which holds everything since the last
   release, and a prerelease is never stamped (`changelog.py stamp` refuses
   one); the release lists it all later. An empty `Unreleased` fails the
   run, as for a release.
3. **What GitHub shows.** The release is marked Pre-release and never
   Latest, so `releases/latest` and the README's download links keep serving
   the release (before 1.0 they have none to serve). Check the title,
   `1.0 beta 1 "<codename>" (build N)`, the Pre-release mark, and the
   assets: every package, `SHA256SUMS.txt`, `manifest.json` and the two
   provenance files. The notes come from
   [`.github/prerelease-notes.md`](../.github/prerelease-notes.md): the
   blurb of its X.Y, what it is, the release it follows (or that there is
   none yet), the changes, how to install, how to go back, where to report,
   how to verify, the license.
4. **Feedback.** The tester gets the release page's link. Reports come
   through the "Beta feedback" issue form
   ([`.github/ISSUE_TEMPLATE/beta-feedback.yml`](../.github/ISSUE_TEMPLATE/beta-feedback.yml),
   label `beta-feedback`);
   feedback that arrives another way is filed with the same form, with
   "Reported another way" filled in. A fix is an ordinary pull request, then
   the next beta number.
5. **The house**, when it runs the prerelease too: a desired-state pull
   request sets `deploy/house.yaml` to it (`release: v1.0-beta.1`, its
   build, and `drivers:` exactly the packages of its `manifest.json`), then
   "Deploy to the house" above runs as for a release: the drift issue reads
   `Deploy v1.0-beta.1 (build N) to the house`, and the brief says it is a
   prerelease. Going back to the release is another desired-state pull
   request; before 1.0 the way back is
   [`prerelease-design.md`](prerelease-design.md#7-a-prerelease-before-the-first-release)'s,
   which the Windows session does.
6. **The release.** When testing is done, cut `X.Y` itself ("How a release
   is cut"): its notes carry the same `Unreleased` entry, and its
   desired-state pull request stamps `CHANGELOG.md`.
