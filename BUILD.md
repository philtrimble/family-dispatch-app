# Building & Running Dayview Cam

A native **Mac Catalyst** app (SwiftUI) that replaces a DAKboard browser setup with
first-party Apple frameworks: HomeKit cameras, EventKit calendars, WeatherKit, PhotoKit
slideshow, plus Home Assistant.

> **Why Catalyst?** The HomeKit framework is not available to AppKit apps — it is only
> reachable from Mac Catalyst. Building the whole app as Catalyst is what lets the camera
> tiles work natively (the same approach the CameraSpy app uses).

---

## Prerequisites

- macOS 14+ on Apple Silicon, **Xcode 15+**
- An **Apple Developer Program** membership (required for HomeKit + WeatherKit)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`

## 1. Generate the Xcode project

The repo stores a text-based `project.yml` instead of a binary `.xcodeproj`, so the project
is reproducible and reviewable in git.

```bash
cd kitchen-status-board
xcodegen generate
open DayBoard.xcodeproj
```

## 2. One-time Apple Developer setup

1. **Team ID** — set `DEVELOPMENT_TEAM` in `project.yml`, or pick your team in Xcode under
   *Signing & Capabilities* (Automatic signing is fine).
2. **App ID capabilities** — in the Apple Developer portal, enable for your bundle id
   (`com.trimble.kitchenboard` — deliberately still the pre-rename identifier; see
   *Naming* below):
   - **HomeKit**
   - **WeatherKit** — must be enabled on *both* the "Capabilities" and "App Services" tabs
3. Re-generate provisioning (Xcode does this automatically with Automatic signing).

WeatherKit is free up to 500,000 calls/month on your developer membership — far beyond
what a 30-minute refresh uses.

## 3. Build & run

Select the **My Mac (Mac Catalyst)** destination and run. On first launch the app will
request permissions; each corresponds to an entitlement + usage string already declared in
`project.yml`:

| Permission | Used by |
|---|---|
| HomeKit | camera snapshot tiles |
| Photos | slideshow |
| Calendars (full access) | Apple Calendar agenda |
| Location (when in use) | WeatherKit location |
| Outgoing network | Home Assistant, Google APIs |

### HomeKit prerequisites
- The Mac must be signed into the **same iCloud account** as your Home, with **Home** data
  enabled in iCloud settings.
- **Pair cameras on your iPhone** in Apple's Home app — Catalyst has no accessory-setup
  API, so this app only *consumes* already-paired cameras.
- Cameras default to **snapshots every 10 seconds** (matching the current CameraSpy
  behavior). This also avoids a known macOS issue where HomeKit *live* streams fail on
  Macs without a microphone.

## 4. Configure the board

Double-click anywhere on the board to open **Settings**, then set up each integration:

- **Home Assistant** — base URL (e.g. `http://homeassistant.local:8123`) and a
  *long-lived access token* (HA → Profile → Security → Long-lived access tokens). The
  token is stored in the **Keychain**, never in settings JSON.
- **Photos** — grant access, pick the album to display.
- **Apple Calendar** — grant access, choose which calendars appear.
  *Google Calendar tip:* adding your Google account in **System Settings › Internet
  Accounts** makes its calendars appear here immediately. A direct Google Calendar API
  integration (in-app sign-in) is planned for Phase 3.
- **Weather** — use current location or enter lat/lon.
- **HomeKit Cameras** — grant access, toggle which cameras appear.

## 5. Deploy to a second Mac (the kitchen mini)

**The app can only be installed on Macs you register as development devices.** That is a
hard constraint, not a shortcut being skipped: Apple does not allow the HomeKit entitlement
in Developer ID builds, and a Catalyst export fails outright with *"HomeKit capabilities are
not available for Mac Catalyst Developer ID provisioning profiles."* So there is no
notarized, copy-anywhere build available to this app — a development build onto a
registered Mac is the only route short of shipping through the App Store.

### 5.1 Register the target Mac

On the **kitchen Mac**, get its Provisioning UDID (this is *not* the serial number):

```bash
system_profiler SPHardwareDataType | awk '/Provisioning UDID/{print $NF}'
```

Then add it at [developer.apple.com](https://developer.apple.com/account/resources/devices/list)
→ **Devices** → **+** → platform **macOS** → paste the UDID. Registering a device consumes
one of the 100 annual macOS device slots, and slots only reset when you reset the whole list
at membership renewal.

### 5.2 Build the package

Back on the dev Mac. Automatic signing picks up the newly registered device the next time it
refreshes the profile, so this must happen *after* step 5.1:

```bash
./Tools/package-app.sh
```

That produces `build/dist/DayBoard.zip` and prints the profile's device list. **Check the
target Mac's UDID is in that list** — if it isn't, the app will fail to launch there with a
misleading error.

**A newly registered device usually will not appear on the first run.** `xcodebuild` reuses
the locally cached profile as long as it is unexpired and still matches the App ID; it has
no reason to know the portal's device list changed. `-allowProvisioningUpdates` alone is not
enough. Delete the cache and rebuild:

```bash
rm ~/Library/Developer/Xcode/UserData/Provisioning\ Profiles/*.provisionprofile
./Tools/package-app.sh
```

Xcode re-downloads a fresh profile with the new device included, and the expiry date resets
to a year out. This is safe — the profile is a downloadable artifact, not a secret, and
nothing else depends on the cached copy.

The script builds against a *generic* destination on purpose. Passing a concrete
`-destination` pins `ARCHS` to the building Mac's own architecture, which silently yields an
arm64-only binary; the generic destination gives arm64 + x86_64.

**This matters — the kitchen Mac is a 2018 Intel mini.** An arm64-only build will not run on
it at all. The x86_64 slice has been verified to launch and stay running (tested under
Rosetta with `open --arch x86_64`, which reports `Code Type: X86-64 (translated)`).

> Note: running the executable directly — `arch -x86_64 DayBoard.app/Contents/MacOS/DayBoard`
> — aborts with a TCC error claiming `NSHomeKitUsageDescription` is missing. It is not; the
> key is present in the built `Info.plist`. Direct exec bypasses LaunchServices so TCC
> cannot resolve the bundle. The arm64 slice fails identically that way. Always test with
> `open`.

### Target Mac requirements

macOS **14 or later**, which the deployment target requires. A 2018 Intel Mac mini tops out
at **macOS 15 Sequoia** — it is not supported by macOS 26 Tahoe — so Sequoia is both the
ceiling and comfortably sufficient. Check before copying anything across:

```bash
sw_vers
```

If it is on macOS 13 or earlier, upgrade it to Sequoia first; the app will not install
otherwise.

### 5.3 Install

#### Over SSH (one command)

With **Remote Login** on at the target (System Settings › General › Sharing › Remote Login,
and the account listed under *Allow access for*):

```bash
./Tools/package-app.sh --deploy kitchen@macmini.local
```

That builds, packages, copies and installs in one go. `./Tools/install-remote.sh <host>`
does the install alone against whatever is already in `build/dist/`. Either accepts the host
in `DAYBOARD_HOST` instead of as an argument. The host is deliberately *not* defaulted —
find it with `hostname` on the target, or `scutil --get LocalHostName` plus `.local`.

The kitchen mini answers to **`kitchen@macmini.localdomain`** (note `.localdomain`, not
`.local`, which does not resolve for it). A key is already installed there, so the deploy
runs with no password at all.

Both scripts hold a single multiplexed SSH connection, so an account with no key installed
asks for its password once rather than three times. `ssh-copy-id <host>` once removes even
that, which is what makes this unattended.

Two things that look like network faults and are not:

- **`Connection closed by <ip> port 22` with no password prompt** is the *Allow access for*
  list under Remote Login. sshd drops a user who is not on it before authenticating, so
  there is no prompt to fail at. The board account is not an administrator, so leaving the
  list at *Administrators* locks it out; `kitchen` has to be added explicitly.
- **A host-key prompt on first connection** is normal and happens once per machine.

The install verifies itself: it compares `CFBundleVersion` on the target against the build
number baked into the archive that was just sent, and fails loudly if they differ. That
catches a stale zip, which is the failure this whole section exists to prevent.

It installs to **`~/Applications`**, not `/Applications`, because the board account is not an
administrator — it cannot write to `/Applications` and cannot `sudo`. LaunchServices indexes
`~/Applications` identically.

Launching is the one step that can fail without the install having failed: `open` from an SSH
session only reaches the GUI session while that user is logged in at the machine. On a wall
display that is the normal state, but if nobody is logged in the script says so and exits
clean — the app is in place and starts on next login.

#### By hand (AirDrop)

Copy the zip over, then on the kitchen Mac **delete the old copy before extracting**:

```bash
pkill -x DayBoard
rm -rf ~/Applications/DayBoard.app
ditto -x -k ~/Downloads/DayBoard.zip ~/Applications
xattr -dr com.apple.quarantine ~/Applications/DayBoard.app
open ~/Applications/DayBoard.app
```

`pkill` rather than `osascript -e 'quit app "DayBoard"'`: AppleScript from an SSH session
needs an Apple Events TCC grant approved at the machine, which defeats remote deployment.
The app writes its settings only on change, so there is no in-flight state to lose.

Use `ditto`, not the Finder's Archive Utility or `unzip` — the latter can drop the extended
attributes that carry the code signature.

The `rm -rf` is not housekeeping. `ditto` extracts *into* an existing bundle rather than
replacing it, so any file the old build had and the new one does not survives — and a
stale file in `Contents/Resources` breaks the seal: `codesign --verify` then reports
"a sealed resource is missing or invalid" on a bundle that was signed correctly.

### Which build is installed?

Finder's **Date Modified** cannot answer this. `ditto` preserves the archived bundle's
timestamps, so extracting over an existing app leaves the *directory's* old date in place
even though its contents were replaced. An app showing an old date may be perfectly
up to date.

Ask the bundle instead:

```bash
/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" /Applications/DayBoard.app/Contents/Info.plist
codesign -dvv /Applications/DayBoard.app 2>&1 | grep "Signed Time"
```

The build number is a UTC timestamp (`yymmddHHMM`) taken at packaging time, which
`package-app.sh` prints alongside its decoded date, so the two can be compared directly.
It used to be the commit count; see *Why a clock and not the commit count* for why that
was wrong.

### What a remote deploy cannot verify

`./Tools/package-app.sh --deploy` confirms a great deal: the build number on the target
matches the archive, the signature is valid, both architectures are present, the process is
running, the window is 1080 x 1920, and nothing crashed. It cannot confirm the one thing a
wall display is for, which is **what is actually on the screen**.

**Screen capture over SSH is blocked by TCC**, including a plain full-screen `screencapture`:

```
screencapture: cannot write file to intended destination
```

That is a privacy protection working correctly, and it should not be worked around. A
display that is running, correctly sized and signed can still be showing six empty camera
tiles, and no remote check distinguishes that from a working board.

**So the last step of a deploy is a person looking at the board.** Worth asking for
explicitly whenever a change touches what gets drawn -- the camera grid especially, since
HomeKit cannot be exercised by the test suite at all.

`/tmp/dbmem/camcheck.swift` on the kitchen Mac measures per-cell luminance variance in the
camera band and reports numbers only, so a working grid can be distinguished from a blank
one without the contents of anyone's house leaving that machine. It needs Screen Recording
granted to the SSH session to run.

> **A probe that matches on the app's name will quietly stop matching.** `/tmp/dbmem/wins`
> searches `kCGWindowOwnerName` for `DayBoard` and has found nothing since the rename -- the
> window owner is now `Dayview Cam`. It reports "no windows matched" rather than failing,
> which reads exactly like the app not running. `pgrep -x DayBoard` still works, because
> that matches `PRODUCT_NAME`, which did not change. Match on one or the other deliberately,
> and know which one a given tool is using.

### 5.4 Carry the configuration over (optional)

Launch the app once on the kitchen Mac so its container exists, then quit it and copy the
whole support folder from the dev Mac:

```
~/Library/Containers/com.trimble.kitchenboard/Data/Library/Application Support/DayBoard/
```

Copy the **entire folder**, not just `settings.json`. Tile images (the gauge dog photos)
live in `TileImages/` alongside it and are referenced from the config by filename only, so
moving the JSON on its own arrives with the photos missing.

The **Home Assistant token does not travel** — it is in the Keychain, not in the settings
file, and the Keychain is per-Mac. Re-enter it in Settings on the kitchen Mac. (That
separation is also why `settings.json` is safe to copy around: it holds no credentials.)

**What survives the copy, and what doesn't.** The layout — tile positions, sizes, layers,
fonts, colors, gauge photos — is self-contained and carries over intact. The
`integrationPrefs` selections are stored as platform identifiers, and not all of those mean
anything on a different Mac:

| Selection | Identifier | Survives? |
|---|---|---|
| Photos album | `PHAssetCollection.localIdentifier` | **No** — explicitly device-local |
| Calendars | `EKCalendar.calendarIdentifier` | **Unlikely** — not guaranteed stable across devices |
| HomeKit cameras / accessories | `HMAccessory.uniqueIdentifier` | **No** — observed to differ per Mac, despite the home being iCloud-synced |

So expect to re-pick the album, the calendars **and the HomeKit devices** in Settings on the
kitchen Mac. Nothing is lost by trying the copy first — a selection that doesn't resolve
just shows as unset.

The HomeKit row is worth stressing because it looks like a failure rather than a stale
setting: the same home, synced through the same iCloud account, hands out different
accessory and service identifiers on a different Mac. A tile carrying saved ids therefore
resolves none of them and renders empty while the devices are sitting right there, visible
in the Configure picker under new ids.

### 5.5 First run

Permissions are per-Mac, so the kitchen Mac will prompt again for HomeKit, Photos,
Calendars and Location. For HomeKit specifically it must be signed into the **same iCloud
account** as your Home with **Home** enabled in iCloud settings — see *HomeKit
prerequisites* above.

### Expiry

Development provisioning profiles last a year. When it expires the app **stops launching**
— an unattended wall display will simply be dead one morning. Re-running
`./Tools/package-app.sh` and reinstalling issues a fresh profile. The current one expires
**27 July 2027**; `package-app.sh` prints the date on every run.

## 6. Submitting to the App Store

The kitchen deploy above and an App Store submission are **different builds**.
`package-app.sh` produces a development-signed app that launches only on Macs whose UDID is
registered in the portal; it cannot be submitted. Use:

```
./Tools/archive-app.sh
```

then **Xcode ▸ Window ▸ Organizer ▸ Archives ▸ Validate App**, and Distribute App once
validation passes. Validation is left to the Organizer deliberately — it signs
interactively with the distribution certificate, which a script cannot do without storing
credentials.

### Why the script rather than Product ▸ Archive

`CURRENT_PROJECT_VERSION` is a literal `"1"` in `project.yml`. An archive made from the
Xcode UI therefore uploads as **build 1 every time**, and App Store Connect rejects the
second upload for reusing a build number. `archive-app.sh` passes
`CURRENT_PROJECT_VERSION=$(date -u +%y%m%d%H%M)` on the command line, exactly as
`package-app.sh` does, so the build number always increases and never collides.

#### Why a clock and not the commit count

It *was* `$(git rev-list --count HEAD)`, and this file claimed that "always follows the
history and never collides". It followed the history, and then the history was rewritten
underneath it.

Squash-merging PR #1 collapsed 88 branch commits into one. `main` went from 88 commits to
6, and the next deploy installed **build 6 over build 88** on the kitchen Mac. Nothing had
been uploaded to App Store Connect yet, so no submission was lost — but had one been, the
account would have been stuck: App Store Connect rejects any upload whose build number is
not higher than the last one for that version, and there is no way to lower the ceiling.

The lesson generalises past this project: **a build number must never be derived from
anything that can be rewritten.** Commit counts, tag counts and branch depth are all
mutable; a squash, a rebase or a filter-branch moves them, usually backwards. A UTC clock
cannot be rewritten.

Format is `yymmddHHMM` — `2612211716` is 2026-12-21 17:16 UTC, and `package-app.sh` prints
the decoded date beside it. Two caveats, both deliberate:

- **Not `YYYYmmddHHMM`.** A `CFBundleVersion` component must fit in a uint32 (4294967295),
  and `202612211716` does not. The two-digit-year form stays legal until **2042**, which is
  when `42...` crosses that ceiling. Change it before then.
- **It no longer identifies a commit.** The old number answered "which commit is this?"; this
  one answers "when was this built?". For a dirty tree that is strictly more honest — the
  commit count described the last commit, not the uncommitted code actually in the build —
  but to tie a build to a revision, read the git SHA, not the build number.

### What the store requires, and where each piece lives

| Requirement | Where it is |
|---|---|
| Privacy manifest | `Sources/App/PrivacyInfo.xcprivacy` — reaches the bundle because XcodeGen treats `.xcprivacy` as a resource. `archive-app.sh` fails the build if it is missing from the archive. |
| Export compliance | `ITSAppUsesNonExemptEncryption: false` in `project.yml`, so uploads do not stop on the question. |
| Privacy policy URL | `docs/privacy.html`, served by GitHub Pages. Linked from Settings ▸ About. |
| Support URL | `docs/index.html`, same source. |
| Version | `MARKETING_VERSION` in `project.yml`. |
| Starter board | `BoardLayout.default` — must contain no tile that needs configuring. Enforced by `testDefaultLayoutNeedsNoConfigurationToRender`. |

### "DayBoard" is an active brand in this exact category

Checked against the store's search index on 2026-12-19. **The bare string "DayBoard" is not
registered as an app name.** What exists is worse for our purposes — three shipping apps
around it, two of them the same product as this one:

| Name | Developer | Released | What it is |
|---|---|---|---|
| `DayBoard TV` | Jack Richmond | 2026-06-05, updated 2026-12-16 | Apple TV / iPad always-on home dashboard |
| `DayBoard Companion` | Jack Richmond | 2026-06-05 | iPhone setup app and remote for the above |
| `Dayboard` | E-Blend GmbH (dayboard.de) | 2026-09-11 | iPhone app driving an Apple TV day board |

Richmond's product calls itself **DayBoard** throughout its own copy — "TV" and "Companion"
are platform suffixes, not the brand — and its description is this app with different
hardware: a calm always-on dashboard, a framed photo on the wall, today's and tomorrow's
calendar, reminders and local weather, readable across the room, filling the screen in
landscape **or portrait**, screen kept awake, with night dimming. E-Blend's, translated, is a
calm board for the day on the television, set up from an iPhone — with five fixed layouts or
a custom grid up to 4×4, metric tiles, and custom values via Shortcuts or a JSON endpoint,
which is where `fetch.value` and our own grid land.

So the obstacle is **not** a name-check failure. An earlier revision of this section claimed
App Store Connect matches names case-insensitively and that the name was therefore simply
unavailable; that was asserted without evidence and Apple does not document it. The real
exposure is guideline 4.1 (Copycats) and ordinary consumer confusion, which do not need a
string collision to bite — a reviewer meets three prior apps in this space before ours.

Convergent design on an obvious idea, most likely, and nothing suggests copying in either
direction. It still means the name has to go.

Note that three names are independent and only the first has to change: the **App Store
name** (30 characters, plus a separate 30-character subtitle), the **bundle identifier**
(`com.trimble.kitchenboard` — must not change; see section 1), and the **on-disk app name**.

### How to check a candidate name

There is no availability check in App Store Connect. The only check is creating the app
record, which validates the name on **Create**: Apps ▸ **+** ▸ New App ▸ select macOS ▸ Name,
Primary Language, Bundle ID, SKU ▸ Create. Three things to know before trying:

- The bundle identifier must already be registered in Certificates, Identifiers & Profiles,
  or it will not appear in the dialog.
- **Searching the App Store is not a check.** A name reserved by a record with no published
  build does not appear in search, so a clean search proves nothing. The checks above found
  *published* apps, which is why they are conclusive in the negative but would not have been
  conclusive the other way. **This is no longer hypothetical** — on 2026-12-21 App Store
  Connect rejected two names the sweep had cleared. See "The name sweep was worthless, and
  here is the proof" in section 10 before trusting any search result.
- **Do not create throwaway records to probe names.** Per Apple Support (relayed on the
  developer forums, not documented), a name is held as soon as a record exists and stays held
  while the app is in development; deleting the record does not promptly release it, with
  multiple reports of names staying locked for days or longer. Create the record for the name
  you intend to keep.

### Publishing the two web pages

The pages are **not** served from this repository. They live in a separate public repository,
[`philtrimble/family-dispatch`](https://github.com/philtrimble/family-dispatch), with Pages
serving `main` at the root. Live URLs:

- `https://philtrimble.github.io/family-dispatch/` — support
- `https://philtrimble.github.io/family-dispatch/privacy.html` — privacy policy

Both are hard-coded in `AboutSection` and asserted by
`testPrivacyPolicyLinkPointsAtThePublishedPage`, so renaming that repository breaks the test
rather than shipping a dead link.

**Why a second repository.** Pages serves to the open web, so publishing from `docs/` here
would have required making this repository public — which, as the section below explains,
can never happen. A privacy policy behind a 404 is worse than no privacy policy, and the
App Store listing needs both URLs working before review. Splitting them decouples the two
entirely.

`docs/` in this repository stays the source of truth. The pages repository holds a copy of
`index.html` and `privacy.html` at its root (plus a `README.md` and an empty `.nojekyll`).
**Editing `docs/` here does not update the live pages** — copy the two files across and
commit them there as well, or the published policy silently drifts from the one in review.

**Contact is an issue link, not an email address.** Both pages route questions to
`github.com/philtrimble/family-dispatch/issues/new` rather than a mailbox, which keeps a
personal address off a page that gets scraped. Issues must stay enabled on that repository
or the only contact route on a published privacy policy goes dead. Note the open question
this leaves: App Review sometimes wants a direct route to the developer, and an issue
tracker alone may not satisfy a reviewer. If a rejection cites it, add an address — a
forwarding or dedicated one, not a personal mailbox.

**Commit to the public repository with a noreply author.** Use
`philtrimble@users.noreply.github.com`; a real address in a public commit is permanent and
scrapeable, and rewriting history is the only way to remove it.

**The pages must not link *this* repository.** They previously linked it as "Source" and
stated the app "is open source". Both were false, and all three links 404'd, because this
repository is private and stays that way. Every claim on the privacy policy now describes
observable behaviour instead.

Since 21 December 2026 the code *is* public, at `philtrimble/family-dispatch-app`, so a
"Source" link may now be added — pointing there, never here. Doing so edits a policy that
App Review may already be reading, so bump the "Last updated" date with it and copy both
files to the pages repository, or the live page and the reviewed one drift apart.

### Why this repository stays private, and the code lives elsewhere

**This repository must not be made public.** Its history is permanently contaminated, in a
way that squash-merging did not fix. The code is published from a separate repository
instead — see below.

- **Test fixtures were real.** `Tests/CoreTests.swift` carried two private email addresses,
  family members' names, a family health detail as a calendar name, and the house
  coordinates. They are now invented stand-ins that keep the *shapes* the tests need — an
  ampersand, a curly apostrophe, a calendar whose name is an address, the same title under
  two accounts. Keep them invented; the comment on `kitchenCalendars` says which shapes are
  load-bearing.
- **Squash-merging cleaned `main`, and that was not enough.** PR #1 was squash-merged on
  20 December 2026 and the branch deleted. `main` is now two commits, `ff05a4c` is not an
  ancestor of it, and a scan of every blob reachable from `main` finds no trace of the real
  values. All of that is true and still insufficient.

#### The trap: GitHub retains pull-request head refs forever

Deleting a branch does **not** delete the commits a pull request pointed at. GitHub keeps
them under `refs/pull/<n>/head` indefinitely, and that ref is not visible in the branch list:

```
$ git ls-remote origin 'refs/pull/*'
92b7865...	refs/pull/1/head        # still there after the branch was deleted
$ git merge-base --is-ancestor ff05a4c refs/pull/1/head && echo reachable
reachable                                # ff05a4c:Tests/CoreTests.swift, real data intact
```

So the original fixtures remain fetchable from this repository by anyone who can read it.
While it is private that means only the owner. **If it were ever made public, that ref would
become readable by anyone who thought to look**, and enumerating PR refs is a known and
scripted technique. Squash-merging protects `main`; it does not protect the repository.

Only GitHub Support can purge such a ref, and they do not guarantee it. Do not rely on it.

#### What was done instead

The code is published from **`philtrimble/family-dispatch-app`**, created 21 December 2026
as a fresh public repository with a single root commit containing the clean tree. It has no
`ff05a4c`, no pull-request refs carrying it, and no shared history with this repository at
all — which is the point: there is no path by which the old blobs can reach it.

This repository remains private as the working history, and the two are **not** linked by a
remote. Publishing future work means committing it to the public repository, not opening
this one up.

**The general rule, worth remembering beyond this project:** once a secret or a piece of
personal data has been pushed to a hosted repository, rewriting history there does not
reliably remove it. Assume the hosting provider has kept a copy reachable by some ref you
are not looking at. The only dependable remedy is a new repository whose history never
contained it — plus rotating anything that was a credential.

#### Keeping the public repository in step

The split has a cost, and it is the obvious one: **nothing links the two repositories.** No
shared remote, no mirror, no automation. The private repository is where work happens; the
public one is where it is published. They were byte-identical across all 112 tracked files
when the public one was created, and the next commit here makes them diverge with no warning
anywhere.

Nothing breaks when they drift — which is exactly the problem. The public repository simply
goes on describing an older app, and its CI goes on passing against that older tree, so a
green badge is no evidence it matches what the kitchen board is running.

Publishing an update is therefore a deliberate step, not a side effect of committing:

```sh
set -e   # without this, a failed step does not stop the ones after it

# from a clean checkout of this repository, on main.
# -z/--from0 pairs the NUL-delimited list with rsync, so paths with spaces survive.
git ls-files -z | rsync -a --files-from=- --from0 ./ /path/to/family-dispatch-app/
cd /path/to/family-dispatch-app

before=$(git rev-parse HEAD)
git add -A                                    # nothing is committed without this
if git diff --cached --quiet; then
  echo "nothing staged — already in step"; exit 0
fi
git -c user.email=philtrimble@users.noreply.github.com commit -F /path/to/message
git push origin main

# Confirm it actually landed. Do not take "pushed" for an answer.
git fetch -q origin
[ "$(git rev-parse HEAD)" != "$before" ] || { echo "HEAD did not move"; exit 1; }
[ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] || { echo "push did not land"; exit 1; }
echo "published $(git rev-parse --short HEAD)"
```

Three things that must not be skipped:

- **Stage, then verify the push moved HEAD.** This was got wrong on the first real run of
  this procedure. `git add` was omitted, so `git commit` found nothing to commit; without
  `set -e` the chain continued, and `git push` then reported success while pushing nothing.
  The sync appeared to work and had not happened. A step that looks like it worked is not a
  step that worked — compare the SHA before and after, and compare it against `origin/main`.

- **Keep the noreply author.** A real address in a public commit is permanent and scrapeable.
- **Re-run the data scan before pushing**, with a control pattern that *should* match so a
  silent regex failure cannot read as a clean result. A scan that finds nothing and a scan
  that is broken look identical otherwise:

  ```sh
  grep -rl "Sam & Alex Shared" .          # control: MUST match, or the scan is broken
  grep -rlnif "$PATTERNS" .               # the real check: MUST find nothing
  ```

  `$PATTERNS` is a file of the actual removed values — the two addresses, the names, the
  health detail, the city, the county and the coordinates — one per line.

  **Keep that file outside both repositories**, for example in `~/.config/`, and never commit
  it. This was nearly got wrong the first time: an earlier draft of this very section spelled
  the patterns out inline as a worked example, which would have published the exact values
  the scrub exists to remove, in the file that documents the scrub. A scan pattern for
  personal data *is* the personal data. The control pattern is safe to inline because it
  matches an invented fixture.

Copying the whole tree rather than cherry-picking is deliberate: it makes the public
repository a function of this one's `main`, so drift can only come from forgetting to copy,
never from copying the wrong subset.

> If this ever becomes routine enough to automate, push from CI here rather than adding a
> second remote. A remote invites someone to `git push public main` and carry this
> repository's refs — including `refs/pull/1/head` — somewhere public.

#### What is deliberately left in the public tree

`kitchen@macmini.local` and `kitchen@macmini.localdomain` appear in `Tools/*.sh` and the
deploy instructions above. **Decided 21 December 2026: they stay.** They are a username and
an mDNS hostname on a home LAN, not routable from the internet and not a credential, and
genericising them would make the deploy documentation worse at the thing it exists for. This
note is here so the next pass over these files does not "helpfully" scrub them and call it a
security fix.

The private IP literals in the RTSP tests and docs (`192.168.1.50`, `192.168.1.64`) are
documentation examples on a different subnet from the real one, and also stay.

Camera credentials were never committed — the history was checked and tests use
`camera.invalid` placeholders with the real URL taken from `DAYBOARD_TEST_RTSP_URL`.

> **Resolved 21 December 2026:** both pages are live with a working contact route (an issue
> link), and the App Store Connect record exists — `Dayview Cam`, Apple ID `6850312698`. It
> took three attempts; see "The name sweep was worthless" below for why, and for what the
> first two rejections cost.

## Tiles

| Kind | What it shows |
|---|---|
| `datetime.clock` / `datetime.counter` | Time and date; a count up or down to a date |
| `applecalendar.agenda` / `.month` | Agenda list; month grid |
| `weather.current` / `.forecast` | Conditions; multi-day hi/lo |
| `weather.alerts` | Severe-weather warnings |
| `weather.sun` | Sunrise and sunset |
| `photos.slideshow` | An album from Photos |
| `homekit.cameraGrid` / `.accessories` | HomeKit camera snapshots; device status |
| `camera.stream` | A live RTSP camera |
| `homeassistant.entity` | A Home Assistant entity, over a live socket |
| `fetch.value` | A value from any HTTP/JSON endpoint |
| `notes.text` / `notes.todo` | A note with Markdown; a checklist |

## Live RTSP cameras

`camera.stream` plays an RTSP camera directly - RTSP, RTP and H.264 are implemented in
`Sources/Integrations/Camera/`, decoded by `AVSampleBufferDisplayLayer`.

**There is no third-party dependency, and that is deliberate.** VLCKit is the obvious
answer and does not have a Mac Catalyst slice: VideoLAN's tracker carries an unimplemented
request for one, and the Swift wrapper that does claim Catalyst needs macOS 15 and
libVLC 4.0, both above this app's deployment target. A binary framework nobody can verify,
inside a display that runs unattended for months, is a worse trade than a few hundred lines
of well-specified parsing.

### Adding a camera

**Settings > IP Cameras > Add Camera**. The address looks like
`rtsp://192.168.1.50:554/stream1`; most cameras print theirs under an *RTSP* or *ONVIF*
heading in their own app. Username and password go in the Mac's Keychain, not in
`settings.json` - so the settings file stays safe to copy between Macs, and the credentials
do not travel with it. Then set a tile's kind to **Camera (live)** and pick the camera in
its Configure sheet.

Prefer the camera's **sub-stream** where it offers one. A 4K main stream decodes fine but
is wasted on a tile a few hundred pixels wide, and it is the difference between a board
that idles cool and one that does not.

### What works and what does not

- **H.264 only.** H.265/HEVC streams are rejected with a message saying so. Most cameras
  can be told to serve H.264 on a sub-stream.
- **Transport is RTP interleaved over the RTSP TCP connection**, never UDP. UDP needs a port
  pair per track, is dropped by any firewall in between, and loses packets silently.
- **Basic and Digest authentication**, which is what cameras implement.
- **Reconnects by itself** with backoff, so a camera that reboots or drops off the network
  comes back without anyone touching the board.
- Two tiles on the same camera **share one connection**. Cameras commonly cap concurrent
  sessions at two or three, and a connection per tile starts failing as soon as a camera
  appears twice.

### If a camera does not appear

The tile says which stage failed rather than going black, and the wording is the diagnosis:
*rejected the username or password*, *has no video track*, *offered H.265*, *accepted the
connection but never replied*. The last one usually means the address is right but the path
is wrong - check the stream path, which varies by make.

### What is tested, and what is not

The wire formats are tested against vectors from the RFCs themselves, including RFC 2617's
worked digest example, rather than round-tripped through our own encoder - which would only
prove both halves share a misunderstanding. The end-to-end test runs the real client against
a loopback server, over H.264 that Apple's encoder produced and Apple's demuxer split, and
asserts the NAL units come back byte for byte through fragmentation and reassembly.

**Not covered:** `NWRTSPTransport` (a thin wrapper over Apple's socket API), and any real
camera's deviations from the RFCs. No physical camera has been tested against. Cameras are
notoriously loose with these protocols, so the first real one may well find something - the
tile's own message is the place to start.

## Kiosk / full-screen (24×7)

The app already:
- holds a `ProcessInfo` activity assertion (`idleDisplaySleepDisabled`) so the display
  never sleeps,
- hides the Catalyst title bar and toolbar for a chrome-free board.

- offers **Settings › Startup › "Open Dayview Cam when this Mac starts up"**, so the board
  comes back by itself after a power cut.

**That last point corrects an earlier assumption in this file.** Auto-launch was recorded as
Phase 5 work needing an AppKit glue bundle. It does not: `SMAppService` is available to Mac
Catalyst apps, needs no helper bundle and no private API, and is what the toggle uses. The
registration is keyed to the app's path and signature, which is another reason the deploy
script always installs to the same place — moving `DayBoard.app` silently unregisters it.

The first time it is switched on, macOS may hold the request for approval under
**System Settings › General › Login Items & Extensions**; the toggle says so when that
happens rather than springing back with no explanation.

**Full-screen is no longer a manual step, and native full-screen is deliberately avoided.**
An earlier version of this file said to press the green button once and let macOS restore it.
That worked, and it was the wrong thing to want: native macOS full-screen always moves the
window into a Space of its own, a *new* one on every launch, and nothing brings the display
to that Space when the app is relaunched remotely. The result was a panel showing the desktop
with the board alive and invisible behind it — twice in one afternoon of deploys.

Instead **Settings › Display › "Fill the screen"** (on by default) makes the board fill the
display on the Space that is already showing. That needs AppKit, which a Catalyst app may not
link, so it goes through `MacKioskGlue.bundle` — a macOS bundle embedded in `Contents/PlugIns`
and loaded at runtime. Nothing in it is private API. Two things there are easy to get wrong
and are commented in the source:

- The app dispatches to the bundle **by selector**, not by casting to the `KioskGlue`
  protocol. Compiled into both binaries the protocol becomes two distinct types and the cast
  silently fails, leaving the board in native full-screen with no diagnostic. `KioskGlue.swift`
  therefore lives in the bundle target only.
- The window uses `.moveToActiveSpace`, never `.canJoinAllSpaces`. The latter draws the board
  on *every* Desktop at once — unnoticeable on a single-Space panel, intolerable on a Mac
  someone works on.

If the bundle fails to load the app falls back to its previous behaviour, so a broken glue
costs the convenience and not the board.

One step is still manual:
1. **System Settings › Lock Screen** → set display sleep to *Never*, as a belt-and-braces
   measure alongside the app's own keep-awake assertion
   (**Settings › Display › "Keep this Mac awake while the board is open"**, also on by
   default).

## Layout

The board layout is a 24×24 grid described by `BoardLayout`, edited from **Settings ›
Board › Edit Layout**, and persisted as JSON. The default mirrors the existing DAKboard
arrangement (photos + clock left, calendar center, cameras right).

Each tile is on one of two layers. **Fixed** tiles are the base layer and are kept from
overlapping each other — dropping one into an occupied region displaces what was already
there. **Floating** tiles ride above the whole base layer and may overlap anything; the
Home Assistant pet-step tiles are floating, which is what puts them over the photo tile.

The app is sandboxed, so the settings file is inside the container, *not* at the
`~/Library/Application Support` path you might expect:

```
~/Library/Containers/com.trimble.kitchenboard/Data/Library/Application Support/DayBoard/settings.json
```

Quit the app before hand-editing it — the running app rewrites the whole file on save and
will overwrite your changes.

## Naming

### Three names, three reasons

The app is **Dayview Cam**. Almost nothing else is, and that is deliberate — each
identifier below stays put because moving it costs something concrete.

| What | Value | Why it does not follow the app name |
|---|---|---|
| App name | `Dayview Cam` | `CFBundleDisplayName` / `CFBundleName` in `project.yml`. The only name a user sees. |
| Bundle identifier | `com.trimble.kitchenboard` | The App ID registered in the portal with HomeKit and WeatherKit; also fixes the sandbox container path and the Keychain scope. |
| Xcode project, scheme, target, built app | `DayBoard`, `DayBoard.app` | Renaming breaks `Tools/*.sh`, the CI workflow, `@testable import DayBoard`, and the kitchen deploy, which installs over `~/Applications/DayBoard.app`. |
| Application Support folder | `DayBoard` | `AppDirectories.folderName`. Renaming orphans `settings.json` on every installed board. |
| Keychain account | former name | A lookup key, not a label. |

Changing the bundle identifier would mean re-registering the App ID (including the
WeatherKit *App Services* tab), and would orphan both the saved layout and the Home
Assistant token — a sandboxed app cannot read its own former container, so it could not
migrate them itself.

`AppDirectories` carries a one-step migration from the original `KitchenStatusBoard` folder
and moves it into place on first launch. Note that it is **one** step, not a chain: if the
folder name ever does change, that migration has to be extended rather than retargeted, or
boards upgrading from the `DayBoard` folder lose their settings.

So in this file and in the scripts, `DayBoard` appearing in a path, a scheme, a process name
or an `.app` filename is correct and must stay. Only prose about the product changed.

### Why it is not DayBoard any more

See "\"DayBoard\" is an active brand in this exact category" in section 6. Short version:
Jack Richmond ships DayBoard TV and DayBoard Companion — a wall-mounted, portrait-capable,
always-on photo/calendar/weather dashboard, which is this app on other hardware — and
E-Blend GmbH ships Dayboard.

`Dayview Cam` was **not** reached by any sweep. It was arrived at by trying names in App
Store Connect until one was accepted, which is the only check that has ever meant anything
here — see below.

### The name sweep was worthless, and here is the proof

A 54-candidate sweep of the iTunes Search API on 2026-12-19 cleared both `Family Dispatch`
and `Dispatch Board`: no exact, prefix or containing match on iOS or macOS. On 2026-12-21
**App Store Connect rejected both**, with:

> The app name you entered is already being used. If you have trademark rights to this name
> and would like it released for your use, submit a claim.

Two for two. The sweep's caveat — "conclusive only in the negative, because it finds only
*published* apps" — was stated at the time and was correct, but it was still allowed to
drive a rename across the codebase, both repositories and the live pages. A name held by an
unpublished or abandoned record is invisible to every public search, and that space is
evidently dense: plain two-word English phrases in this category should be assumed taken.

**Do not re-run that sweep and trust it.** Its clean result carries almost no information.
The only check is creating the record, and the rules around that are unchanged:

- A failed `Create` reserves nothing. Both rejections left the account empty, which was
  confirmed by reopening the dialog and seeing `com.trimble.kitchenboard` still offered in
  the Bundle ID list — a created record consumes its bundle ID and removes it from that list.
  That is the reliable way to tell a silent failure from a success.
- A *successful* `Create` holds the name immediately, so never attempt a name that is not
  wanted. There is no way to probe without committing.
- Read the dialog before navigating away. The first rejection was invisible because the page
  was reloaded first, which looked exactly like a silent failure and cost a diagnostic round.

### The App Store record

| | |
|---|---|
| Name | `Dayview Cam` |
| Apple ID | `6850312698` |
| Bundle ID | `com.trimble.kitchenboard` |
| SKU | `com.trimble.kitchenboard` |
| Created | 21 December 2026, macOS, English (U.S.), Full Access |

The store name deliberately does **not** match the repositories (`family-dispatch-app`,
`family-dispatch`) or the published page URLs, which still read `family-dispatch`. Those are
not user-visible, the privacy-policy URL only has to resolve, and renaming them would break
`testPrivacyPolicyLinkPointsAtThePublishedPage` and the live links already given to App
Review for nothing. Only the prose on those pages was updated to say `Dayview Cam`.

Also note, for whenever submission happens: the Apps page carries a standing notice that
**trader status must be provided** or apps are removed from the EU App Store, and it needs
an Admin or Account Holder. It does not block creating a record; it will block submission.

## App icon

The icon is generated rather than drawn, so it can be re-colored or re-proportioned
without a design tool. `Tools/GenerateAppIcon.swift` renders every size natively — a 32pt
icon is drawn at 32pt rather than downscaled from 1024, which keeps its edges crisp — plus
the opaque, square marketing icon the App Store requires.

```bash
swift Tools/GenerateAppIcon.swift Sources/App/Assets.xcassets/AppIcon.appiconset
```

The PNGs in the asset catalog are outputs; edit the script, not them.

## Tests

```bash
xcodebuild test -scheme DayBoard -destination 'platform=macOS,variant=Mac Catalyst'
```

## Screenshot mode

The App Store listing needs pictures of the board. The only board that existed was a real
family's -- their photographs, their calendar, their cameras, and their town implied by the
weather. Blurring that would have produced a worse picture of a worse board, so the app can
render the same layout at the same size with data that is nobody's.

```sh
# Stock imagery lives inside the app's own container (it is sandboxed; an arbitrary path
# would be refused, and bundling it would ship stock photographs to every user).
C="$HOME/Library/Containers/com.trimble.kitchenboard/Data/Library/Application Support/DayBoard"
mkdir -p "$C/DemoAssets"
cp -R photos cameras "$C/DemoAssets/"

DayBoard.app/Contents/MacOS/DayBoard -DayBoardDemo    # or DAYBOARD_DEMO=1
```

### The guarantee

It is structural, not careful. In demo mode every integration returns from `start()` before
it reaches its framework: no EventKit, no PhotoKit, no `HMHomeManager`, no Home Assistant
socket, no Keychain read. There is no code path from demo mode to a personal account, so
there is nothing to remember not to do. Settings come from `demo-settings.json`, never
`settings.json` -- the screenshots are taken on a machine where that file is a working board
too, and a demo launch must neither show it nor overwrite it.

**Weather is the deliberate exception.** It runs for real against WeatherKit, pinned to a
city centre, because WeatherKit authenticates as the *app* rather than as a person: real
weather for a public coordinate reveals nothing, and a frozen temperature in a screenshot
eventually reads as a dead board.

After a session, confirm what was not touched:

```sh
stat -f "%Sm %z" "$C/settings.json"      # must be unchanged
grep -icE "EKEvent|PHPhotoLibrary|HMHomeManager" demo-run.log   # must be 0
```

### Why the window is 1402 x 2494

Because that produces a **1080 x 1920 AppKit window**, and the wall panel is 1080 x 1920.

Mac Catalyst draws iPad-idiom interfaces at 77%, so the size handed to
`requestGeometryUpdate` is not the size AppKit uses. The factor had to be measured rather
than reasoned about: asking for 1080 x 1920 produced an 832 x 1478 window -- the right
shape at the wrong size. That distinction matters because **widget type is set in absolute
point sizes**, scaled only by `font_scale`, and does not grow with the window. A half-size
window is not this board shrunk; it is this board with every label twice as large relative
to its tiles. Only the exact size reproduces what the wall shows.

`DAYBOARD_DEMO_SIZE=WxH` overrides it, which is how the value was found.

The capture comes back at 2160 x 3840 because the display is 2x, and `screencapture`
includes the part of the window hanging off the bottom of the screen. Downscaling 2:1 gives
a true 1080 x 1920.

### The store will not take a portrait screenshot

Mac screenshots must be **1280x800, 1440x900, 2560x1600 or 2880x1800 -- all 16:10
landscape**, with no alpha channel. A 9:16 board cannot be one of those, so it is composited
onto a canvas, centred and never cropped or stretched. `Marketing/` holds both the native
1080 x 1920 images and the 2880 x 1800 store versions, single and two-up.

### Two silent failures worth knowing

Both produced a screenshot that looked finished and was wrong, which is the worst failure
mode for something meant to be published. `Tests/DemoModeTests.swift` covers both.

- **The day counter read "0 DAYS".** It parses `since` strictly as `yyyy-MM-dd` and renders
  0 for anything else -- an ISO-8601 timestamp included. No error, no log. The file's own
  comment warns about this.
- **The calendar was two-thirds empty.** Fixtures were keyed to day-of-month while the grid
  shows seven weeks spanning two months, so a screenshot taken on the 21st showed a calendar
  that looked unused. They are now anchored to today.

### The lifestyle shot

`Marketing/kitchen-scene.swift` composites a board screenshot, in a wood frame, onto the
wall of a licensed kitchen photograph.

```sh
swiftc -O Marketing/kitchen-scene.swift -o /tmp/kitchen-scene
/tmp/kitchen-scene board.png kitchen.jpg wood.jpg out.png \
    5983 1876 540 928    `# board: x y w h, measured DOWN from the top` \
    4933 1600 2400 1500  `# crop: x y w h, same convention`
```

Everything in the result is photographic. Nothing is painted to resemble something it is
not, and the board is a real screenshot rather than a drawing of one.

Two things are worth keeping in mind if the backdrop is ever changed:

- **The board is placed as a plain rectangle, because that wall is fronto-parallel.** The
  picture frame already hanging there has left and right edges of equal height, which is how
  that was established. A wall at an angle needs a real perspective transform, and inventing
  a keystone for a flat wall is a distortion, not realism.
- **`CGImage.cropping(to:)` measures from the top-left; a `CGContext` measures from the
  bottom.** Mixing them slides the crop down the wall and silently cuts the board off.

Output is 2880 x 1800 with **no alpha channel**, which the store requires; the drawing
context is explicitly opaque to guarantee it.

### Stock imagery

`Marketing/stock-image-provenance.tsv` records every image, its Pexels page and what it
shows. Keep it: it is the licensing record for pictures published on a store listing, and it
must outlive the rendered files, which are build output and gitignored.

The Pexels licence allows commercial use without attribution but grants **no rights to
identifiable people or property**. Every chosen photograph therefore avoids identifiable
faces -- silhouettes, back views, pets, empty exteriors. Replacements should hold that line.

## Memory

`Diagnostics/memory/` holds a 50-hour footprint trace of the board running unattended, the
sampler that produced it, and the analysis that reads it.

**The board drifts upward by about 0.2 MB/h — roughly 4.8 MB/day.** Shallow, not a runaway,
and harmless on a Mac that is restarted occasionally, but real: across 31h, 46h and 50h of
the same run the slope held steady while R² rose from 0.26 to 0.44, which is what a trend
does as samples accumulate and the opposite of what noise does.

Read `Diagnostics/memory/README.md` before measuring this again. It records four ways the
answer was got wrong first — trending `ps rss` instead of physical footprint, fitting two
endpoints instead of every sample, reading `vmmap`'s peak column as a trend when it is a
high-water mark, and calling a 31-hour window a plateau when hours 31-50 then climbed.

## Adding a new integration (the platform bit)

1. Create `Sources/Integrations/<Name>/<Name>Integration.swift`.
2. Conform to `Integration` (see `Sources/Integrations/DateTime/DateTimeIntegration.swift`
   as the reference): give it an `id`, `displayName`, `status`, `start()`, a `descriptors`
   array of `WidgetDescriptor`s, and a `makeSettingsView()`.
3. Register one line in `Sources/Core/AppComposition.swift`.

There are two distinct settings surfaces, and putting a value on the wrong one is the easy
mistake:

- `Integration.makeSettingsView()` — **integration-wide**: credentials, permission
  prompts, which cameras or album to use. Reached from Settings.
- `WidgetDescriptor.makeConfigView` — **per-tile**: which entity this tile shows, how
  often *this* grid refreshes. Reached from the Configure button in the layout editor, and
  optional. Leave it `nil` and the button stays disabled for that kind.

A per-tile editor takes a `Binding<WidgetConfig>` and writes through to the stored layout,
so edits persist as they are made. Read the same keys back in `makeView` via
`config.string(_:)` / `.int(_:)` / `.double(_:)`.

Two conventions worth following:

- **Include `TileAppearanceSection(config: $config)`** in the editor. Font size, typeface,
  text color, tile background, opacity and whether the tile draws its heading are shared
  vocabulary — `WidgetRegistry` injects
  a `TileAppearance` into the environment and `BoardTile` applies it, so a widget only has
  to multiply its own hard-coded point sizes by `appearance.scaled(_:)`. Kinds with nothing
  else to configure vend `AppearanceOnlyConfigView` rather than `nil`.
- **Give each default one home.** A default read by both the renderer and its editor (see
  `HAGaugeDefault`, `CameraGridDefault`, `SlideshowDefault`) must not be written as a
  literal in both — they drift the moment one is tuned, and the symptom is a slider showing
  a different value than the board renders.

Note the whole codebase builds in the **Swift 6 language mode** (`SWIFT_VERSION: "6"` in
`project.yml`), so new delegate conformances need their isolation declared up front —
`Sources/Integrations/HomeKit/HomeKitIntegration.swift` has the pattern:
`nonisolated` methods that re-enter via `MainActor.assumeIsolated`.

Nothing in `Core`, the dashboard renderer, or the layout model needs to change.
