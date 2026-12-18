# Prereleases for testers

Status: contract, 2026-12-18, ported with the scaffold (#10) from the Xbox
driver's prerelease contract (corytron/c4-xbox-driver@d9dbb44
`docs/prerelease-design.md`), which carries the Hue, Modern Forms and AWOL
projector projects' ([`scaffold-design.md`](scaffold-design.md)). The Release
workflow, [`tools/changelog.py`](../tools/changelog.py) and
[`tools/deploy.py`](../tools/deploy.py) implement it from the first commit.
**Not yet exercised here**: no prerelease has been cut, and the driver is a
skeleton at the design stage ([`status.md`](status.md)). A prerelease may
come before the first release, as `1.0-beta.N` (section 7). What a
prerelease is for in this project (a thermostat model or firmware the house
does not have, other heating and cooling equipment, a network the house does
not have, a dealer's sensor set-up) is decided per feature; the mechanics
below do not depend on it.

## 1. Versions and tags

| Kind | Version | Tag | Tag moves? | On GitHub |
| --- | --- | --- | --- | --- |
| Stable | `X.Y` | `vX.Y` | yes, every build of X.Y moves it | a release, "Latest" |
| Prerelease | `X.Y-beta.N`, N = 1, 2, ... | `vX.Y-beta.N` | **never**: each beta gets a new tag | a prerelease, never "Latest" |

- One pattern everywhere: `^[0-9]+\.[0-9]+(-beta\.[1-9][0-9]*)?$` for
  versions, and the same with a leading `v` for tags. This covers the
  workflow, `tools/deploy.py`, `tools/changelog.py`, `deploy/house.yaml`
  and the drift issue's title.
- A prerelease takes the codename of its X.Y from
  [`.github/codenames.json`](../.github/codenames.json) and the blurb of its
  X.Y from [`.github/codename-notes.json`](../.github/codename-notes.json)
  (one of each per X.Y). Both files start as `{}`: the Release workflow's
  first job refuses a release or prerelease whose X.Y they do not name,
  before anything is built.
- Prereleases are built from `main`, by the same Release workflow
  (`.github/workflows/release.yml`), with the same checks, attestations and
  assets as a stable release. `main` is the only source.
- GitHub's `releases/latest` and the README's download links skip
  prereleases, so they keep serving the stable release (before 1.0 they have
  none to serve).
- A dispatch whose prerelease tag already exists fails before building
  anything.
- `X.Y` is the version still to come: later than every version in
  [`CHANGELOG.md`](../CHANGELOG.md). It may be the first version:
  `1.0-beta.N` comes before any release, and its notes then name no stable
  release (section 7).

## 2. The packages: one list

The packages are named in one place: the directories `src/<name>/` that
hold a `driver.xml`, sorted by name. Today there is one, `daikin_local`; a
second driver would be a second such directory, and nothing below would
change.

- `tools/build.sh` builds exactly those.
- `build/manifest.json` lists them.
- The Release workflow's checks (the file listing, `SHA256SUMS.txt`, the
  provenance subjects, the comparison with the commit, the upload) take the
  list from the manifest, never a literal list. The manifest is itself
  checked against the `src/*/driver.xml` directories of the commit.
- CI's build job does the same.
- `deploy/house.yaml`'s `drivers:` must equal the release manifest's
  packages; `tools/deploy.py start` refuses otherwise.

## 3. Notes

- **Stable releases:** notes come from `## Unreleased`
  ([`changelog-design.md`](changelog-design.md)), and the desired-state pull
  request stamps the entry afterwards.
- **Prereleases:**
  - `tools/changelog.py notes --version X.Y-beta.N ...` fills a separate
    template, [`.github/prerelease-notes.md`](../.github/prerelease-notes.md), from the same `## Unreleased`
    entry. That entry is everything since the last stable release (before
    1.0, everything so far), which is what a tester should read.
  - The template says, in this order:
    - what the codename of its X.Y means (the blurb, its first paragraph);
    - that this is a prerelease for testing;
    - which stable release it follows, or, before the first release, that
      there is none;
    - how to install it: every package at once through Driver ▸ "Add or
      Update Driver or Agent…", updating in place, never deleting and
      re-adding the driver's device; before the first release, how the
      first install is made (section 7);
    - how to go back: install the latest stable release's files the same
      way, or, before the first release, the way back of section 7;
    - how to report: the "Beta feedback" issue form, or the person who sent
      the link;
    - the verify-a-download block;
    - the license lines.
  - There is no `{history}` (betas are not in `CHANGELOG.md`).
  - The alternatives are whole-line blocks
    ([`changelog-design.md`](changelog-design.md), section 4): `<!-- if
    stable -->` … `<!-- end if -->` is kept while `CHANGELOG.md` lists a
    release, `<!-- if no stable -->` … `<!-- end if -->` only while it
    lists none, and the marker lines never reach the notes. `{stable}` and
    `{stable_version}` have a value only while a release is listed, so they
    stand only inside `if stable` blocks: `tools/changelog.py notes`
    refuses them anywhere else for a prerelease before the first release.
  - An empty `## Unreleased` fails the run, as for a stable release.
- `tools/changelog.py stamp` refuses a prerelease version: `CHANGELOG.md`
  lists stable releases only, and the stable X.Y entry later carries
  everything.
- The release title is `X.Y beta N "Codename" (build B)`.
- `gh release create --prerelease --latest=false` (a release that exists is
  edited with `--prerelease`).

## 4. The house

- `deploy/house.yaml` may name a prerelease tag. `tools/deploy.py` accepts
  it (validate, start, done, record, status).
- The drift issue's title becomes `Deploy vX.Y-beta.N (build B) to the
  house`. The title matcher accepts both forms and nothing else.
- The brief says "prerelease" and lists every package of the manifest.
- Going back to stable is an ordinary desired-state pull request. Before
  the first release the way back is section 7's.
- Before the first release the desired state is `release: none` (no release
  of this project is installed); that is neither a release nor a
  prerelease, and with no Deployment it is no drift.

## 5. Feedback

- The issue form
  [`.github/ISSUE_TEMPLATE/beta-feedback.yml`](../.github/ISSUE_TEMPLATE/beta-feedback.yml),
  "Beta feedback". It asks for:
  - the prerelease version and the device's `Driver Version`;
  - the Control4 OS and Composer Pro versions, and any other driver for the
    same thermostat (the stock cloud driver, for one);
  - the thermostat's model and firmware, and the equipment it runs;
  - how the room temperature sensors are set up, in the words of
    Composer's connections;
  - what was done (at the thermostat, a Navigator, programming) and what
    the thermostat and the driver did, with the driver's status texts;
  - the relevant Lua output, with addresses, MAC addresses, Control4 device
    ids and room names replaced by placeholders.
- No form asks for an address, a MAC or a host name: the versions and
  models are enough, and the form's first lines name the placeholders
  ([`scaffold-design.md`](scaffold-design.md), section 3).
- A label `beta-feedback` in [`.github/labels.json`](../.github/labels.json).
- The owner may also paste feedback that came by other channels ("Reported
  another way").

What the driver's status texts are is decided at the design review
([`design.md`](design.md), section 6); the form names them once they exist.

## 6. Where it lives

| Part | Files |
| --- | --- |
| Versions, tags, the build, the checks, the publication | `.github/workflows/release.yml` (every job), `tools/build.sh` |
| The package list | `src/*/driver.xml`, `build/manifest.json`; checked in `.github/workflows/ci.yml` (build job) and `.github/workflows/release.yml` |
| Notes and title | `tools/changelog.py notes`, `.github/prerelease-notes.md`, `.github/release-notes.md`, `.github/codenames.json`, `.github/codename-notes.json` |
| The house | `deploy/house.yaml`, `tools/deploy.py` |
| Feedback | `.github/ISSUE_TEMPLATE/beta-feedback.yml`, `.github/labels.json` |
| The first install and going back | section 7 and [`design.md`](design.md) (D20, gates G2 and G5) |
| The steps for the coordinator | [`release-checklist.md`](release-checklist.md#prerelease) |

## 7. A prerelease before the first release

Carried over from the sibling projects: allowed. A `1.0-beta.N` can put the
driver on the house, or in a tester's hands with a thermostat, a firmware
or a network the house does not have, before 1.0 exists. What differs from
a later prerelease:

- **Codename:** the 1.0 name and its blurb must be in
  `.github/codenames.json` and `.github/codename-notes.json` first; the
  Release workflow refuses a 1.0 beta otherwise, as any version whose X.Y
  the files do not name.
- **Notes:** there is no stable release, so `{stable}` and
  `{stable_version}` have no value and the template's `if no stable` blocks
  take over (section 3): the notes say that the prerelease comes before the
  first release and that the project has no stable release yet, list the
  whole `Unreleased` entry (everything so far) under "What to try", and
  give the way back below.
- **Install:** if no build of this driver is on the house yet, the first
  prerelease is a new device, added next to the stock cloud thermostat
  driver, which stays installed as the fallback until cut-over
  ([`design.md`](design.md), D20 and gate G5). If a build made from the
  repository is already there (a dev-loop or hardware-test build), the
  prerelease updates that device in place, never delete and re-add (a
  re-added device has a new id and loses its bindings and its pinned
  thermostat). How a thermostat is chosen for the device is the design's
  ([`design.md`](design.md), section 3.1) and the manual's once it exists.
  Capability changes need a controller reboot
  ([`composer-checklist.md`](composer-checklist.md)).
- **Going back:** the build of the last verified commit installed over the
  device in place, or the device deleted, with its connections and
  programming, so that the stock cloud driver alone controls the thermostat
  again. Whatever the driver last wrote to the thermostat stays there until
  someone changes it: going back includes checking the setpoints and mode
  at the thermostat.
- **Changelog:** the rules do not change. A prerelease is never stamped,
  the 1.0 entry carries everything when 1.0 is released, and until then the
  Documentation tab shows the `Unreleased` entry as `1.0 beta 1 "<codename>"
  (prerelease), build N (date)`.
