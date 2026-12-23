[Devices](../../README.md) › Internals › Releasing

# Releasing

The steps for a release are in [AGENTS.md](../../AGENTS.md), *Releasing*.
This page holds the checks every release passes and their templates.
Releasing a version to Omarchy is always the owner's call.

| Check | When |
|---|---|
| Review with a security check | every pull request |
| Regression on the emulator, cold install and upgrade | before every release |
| Security review of the release | every release, patch included |
| The owner's go | before anything touches `main` or the marketplace |

## The release checklist

Every release runs the same steps, in order. `X.Y.Z` is the version.

| Kind | When | Branch | Pull request into |
|---|---|---|---|
| **minor** | a new feature on `develop` | `release-X.Y.Z` from `develop` | `develop`; then the candidate branch `candidate-X.Y.Z` into `main` |
| **patch** | fixes only on `develop` | the same as minor | the same as minor |
| **urgent** | a fix users need now, or a maintainer's finding on the marketplace issue; only after the owner's go for it | `fix-X.Y.Z` from `main` | `main`, then `main` into `develop` |

1. **Prepare:** `dev/release-prepare X.Y.Z` (version, CHANGELOG section,
   branch); an urgent fix carries the fix itself on this pull request. CI is
   green, `release` check included, on the first push.
2. **Review with a security check** (*Every pull request*), then merge into
   `develop` and cut `candidate-X.Y.Z` at the merge commit. That commit is the
   candidate.
3. **Regression, cold install and upgrade** from the live tag, on the
   candidate SHA (*Regression on the emulator*), with the *needs a real
   device* list.
4. **Security review of the release:** the whole plugin, plus
   `last-tag..candidate`. A FAIL rejects the candidate.
5. **The owner's machine on the candidate** (*The owner's request*).
6. **The owner's go** on the status page, for that SHA.
7. **Merge `candidate-X.Y.Z` into `main`, tag, publish, back to `develop`**
   (*Releasing* steps 2 and 3): tag `vX.Y.Z` on a merge commit, never a squash;
   `develop` carries `main`; the candidate branch deleted.
8. **The owner's machine back on `develop`** (*The owner's request*).

Then the marketplace issue is filed or edited, the `marketplace-review`
tracking issue opened (*Releasing* step 4) and the freeze check run.

- **A new commit on the candidate voids steps 2 to 6:** each runs again on the
  new head. A commit on `develop` changes nothing for the candidate.
- **A candidate fix** is a pull request into `candidate-X.Y.Z`, reviewed as
  every pull request is and squash-merged. `develop` gets it from the
  release's back-merge (`dev/develop-sync`, *Releasing* step 3); a fix
  `develop` needs sooner is a pull request into `develop` too. A change to the
  rig, the sandbox or the regression is not a candidate fix: `dev/regression`
  runs `develop`'s `dev/` on the candidate (`--harness develop`, the default).
- **While a candidate is open, an urgent fix that lands on `main`** also goes
  into `candidate-X.Y.Z` as a merge commit from
  `merge-main-X.Y.Z-into-candidate`, or the release pull request conflicts.
- **The security review is always the full review.** Its kind is never
  decided per release.
- **The go is asked only when the status page reads PASS for steps 2 to 5,
  all on one SHA.**
- **A maintainer's finding** starts an urgent release for the next Z, and its
  fix covers the class (*Every pull request: review with a security check*),
  not only the case.

## The release status page

One page holds the state of a release: the owner reads it, and the go request
is this page and a link to it. It changes when a check's verdict or the
candidate changes, never because time passed. It holds nothing private.

```markdown
# Devices X.Y.Z: <minor | patch | urgent>

**Candidate:** `<full SHA>` (head of <pull request link>)  ·  **Freeze:** none | marketplace #<n> open
**Why this release:** <one line; for urgent, the finding, linked>

## Pre-go checks (all PASS on the candidate SHA before the go request)

| Check | Verdict | On SHA |
|---|---|---|
| CI (test, release) | green / red | `<sha>` |
| Review with security check | PASS / FAIL / not yet | `<sha>` |
| Regression on the emulator | PASS / FAIL / not yet (*not yet* rows named, none on a changed feature) | `<sha>` |
| Cold install, upgrade from vLAST | PASS / FAIL / not yet | `<sha>` |
| Release security review | PASS / FAIL / not yet | `<sha>` |
| Owner's machine on the candidate, until `<back date>` | done / not yet | `<sha>` |

## Needs a real device (for the owner)
- <item>, or *none*

## Outside findings this release answers
- <finding, link>, then <fix pull request>, then <its class test or lint>

## Next
- **<step>**
```

A row on another SHA than the candidate counts as not done. Nothing in the
table is removed or shortened for any kind.

## Preparing the branch: `dev/release-prepare`

A pull request into `main` runs the `release` check from its first push: the
version in `manifest.json` has a `## X.Y.Z — YYYY-MM-DD` section in
`CHANGELOG.md` with entries and no tag yet. The script makes a branch that
passes it before anything is pushed.

```bash
dev/release-prepare 0.10.0                                         # release-0.10.0 from origin/develop
dev/release-prepare 0.9.1 --from main --note "What the fix does"   # fix-0.9.1 from origin/main
```

- From `develop`, `## Unreleased` becomes the version's section (it must have
  entries). When `develop`'s manifest already names the version, untagged, with
  its own section, that section takes the Unreleased entries instead (each group
  they share gets them at its end; a new group goes before Issues, Pull requests
  without an issue and Upgrading) and is dated today. From `main` there is no
  Unreleased section: the section is added above the newest version with each
  `--note` under *Fixes* (at least one).
- It sets `"version"`, commits both files (`--no-commit` leaves them staged, uncommitted)
  and prints the next step. Write the section's remaining groups after it.
- It runs the freeze check first (`--check-freeze` prints it alone and exits 1
  while `main` is frozen, for the daily check): a release from `develop` is
  refused while an open `marketplace-review` issue points to an open
  marketplace issue, naming both, and also when GitHub cannot be read. A fix
  from `main` is not refused by it and prints the freeze, or that GitHub could
  not be read, as a note. `--check-freeze` starts from the repository's top.
- It refuses a version already tagged (here or on origin), one not above the
  base's version, one the base's CHANGELOG already has (both except the re-cut
  above), an empty Unreleased section, an existing branch and a tree with
  tracked changes.
- Tested in `tests/test_release_prepare.py` (`gh` replaced by a file-backed
  fake, a frozen and a clear repository), which runs `dev/release-notes`, the
  `release` workflow's own extraction, on what the script wrote.

The release pull request into `main` is merged with a merge commit. GitHub has
no per-pull-request check of the merge method, so the pull request's `release`
check prints a reminder and the `release` run on `main` fails, after tagging
and publishing, when the tagged commit has one parent. When a release was
squash-merged anyway, merge `main` into `develop` with a merge commit so
`develop` carries the release's commit, and merge the next release with a merge
commit.

The back-merge is a pull request from `merge-main-X.Y.Z-into-develop`, merged with
a merge commit. GitHub's merge subject names the head branch, and `develop`'s
public-text check reads it, so the branch name carries no task id.

## Every pull request into `main`: the marketplace's checks

The `marketplace-check` job runs the marketplace's own validation and
security baseline (the two steps of its *Validate plugin update* workflow,
taken from `omacom/omarchy-plugin-marketplace` `main`, not copied) on the
pull request's head commit, so their answer reaches us before the bots'.
`dev/marketplace-check.mjs` only gives those scripts that commit. The job
summary holds the bots' two reports, word for word. The job fails when the
validation fails, the baseline says it needs fixes, or the check cannot
complete (a change in the marketplace's scripts shows up here first). A
baseline that needs a maintainer's review passes, with a warning naming any
capability new since the listed snapshot.

Run it on any commit (the listed one, a candidate) with *Run workflow*, or
by hand:

```bash
git clone --depth 1 https://github.com/omacom/omarchy-plugin-marketplace /tmp/mp
(cd /tmp/mp && npm ci)
GITHUB_TOKEN=$(gh auth token) MARKETPLACE_DIR=/tmp/mp node dev/marketplace-check.mjs <full-sha> /tmp/reports
```

## Every pull request: review with a security check

This list is the record of faults already met: each
class the release security review finds is added here, with a test that fails the
build where one can; a finding from outside the team (the marketplace's
maintainer, a security report) is fixed as its class, with that test. The class
is named by its mechanism before the fix: the fix starts with the platform call
that does the harm and the test that bans that call, checked against the source
of the Qt and Quickshell versions Omarchy ships now. A class drawn from the last
finding's words catches only that case; one drawn at the call catches the next
variant. Besides
the change itself, the reviewer answers each line below from the diff. A
finding blocks the pull request.

- No value a person, a device or the API wrote is on the argv of any process
  the plugin starts, whichever process or helper starts it. A bridge verb reads
  such text from stdin. `tests/test_argv.py` finds every place QML starts a
  process and fails on any argument that is not a literal or on its reviewed
  allowlist (`ARGV_ALLOWED`, with the reason each is not private text); an
  allowed bare name (`id`) also has every value it is given in its file read
  (`ASSIGNED_ALLOWED`), so a local variable of the same name cannot carry text;
  a function whose parameter is such a name has every call read the same way.
  `tests/test_shell_argv.py` fails on `shell=True`, `os.system`, `bash -c` and
  `sh -c` in `bin/`, `lib/`, `dev/` and `tools/` unless the line is on its
  allowlist with a reason. The reviewer reads every new line of any list from
  the diff.
  Tests: `tests/test_argv.py` (`PrivateTextOnArgv`), `tests/test_shell_argv.py` (`NoShellInScripts`).
- The shell is never a party to a Wayland data transfer, and nothing reaches
  the clipboard's contents without the user's own paste (Ctrl+V): no
  `TextInput`, `TextField` or `TextArea`, no Omarchy type built on one
  (`NumberField`, `MultiSelect`, `SearchableDropdown`, `TextField` from
  `qs.Ui`, and any other its folder holds), no `Quickshell.clipboardText`
  read anywhere (it reads the whole clipboard in the shell, unbounded,
  waiting for the program that offers it), no `TextEdit` but `PanelField`'s
  and no Omarchy type with one inside (read-only text is a `Text`),
  `selectByMouse: false` written on it (the default is true; Qt would own
  the primary selection), no `selectByKeyboard: true`, no text item's own
  `copy()`, `cut()` or `paste()`, no `DropArea`, no system drag (`Drag.Automatic`), `wl-copy` and `wl-paste` only in
  `Clipboard.qml`, the copy's text on stdin, the read with a byte limit and
  a deadline, no `cliphist`. `tests/test_argv.py` (`ClipboardOnlyOnPaste`)
  and `tests/test_panelfield.py` (`ShippedQml`, naming file:line) fail on
  each; `dev/sandbox dev exec -- dev/clip-check --rig ID` shows it in a session's rig (every
  selection gesture, a reader that never reads, an owner that never
  writes).
  Tests: `tests/test_argv.py` (`ClipboardOnlyOnPaste`),
  `tests/test_panelfield.py` (`ShippedQml`, `PanelFieldClipboard`).
- Private text (messages, contact names, numbers, clipboard) stays out of
  logs: no `logging`, `print` to stderr, bridge `say` or QML `console.*` /
  `print` has an argument that names a private field (only a length may be
  written). `tests/test_lints.py` reads the bridge's syntax tree and every
  QML file, and fails naming file:line; a name found not private goes in
  `LOG_ALLOWED` with the reason. Two more checks hold what a name list
  misses: a QML `console.*` argument is a length, a literal or a caught
  error, never a bare value; and the bridge runs its verbs and `sms` commands
  with a marker in every text field, and the marker never reaches stderr.
  Tests: `tests/test_lints.py` (`LogsCarryNoPrivateText`),
  `tests/test_logs.py` (`QmlLogsHoldNoPrivateText`, `NoPrivateTextOnStderr`).
- The on-screen display's line (`omarchy-osd`, read by any local user) names
  nothing a device sent: a toast with a value passes its own display line
  (`report`'s third argument, the bridge's `say(..., osd=...)`).
  `tests/test_argv.py` (`OsdLines`) fails on a toast that does not.
  Tests: `tests/test_argv.py` (`OsdLines`).
- Nothing from a device is decoded outside the sandbox. A QML `Image` never
  points at a file the device sent: each `source` is on a reviewed list of
  handles the bridge wrote after a sandboxed decode (`IMAGE_SOURCES`, with
  where each reads from), and each bridge function that writes one still
  calls its decoder (`IMAGE_DECODERS`). A new `source` fails the build naming
  file:line until a reviewer has read what feeds it.
  Tests: `tests/test_lints.py` (`ImagesOnlyFromSafePaths`),
  `tests/test_device_limits.py` (`ArtOnlyFromTheArtCache`).
- A path or address that identifies the device is taken from a source the
  device cannot write. Over Wi-Fi or a mesh, `adb connect` and a match go only
  to a host in KDE Connect's TLS-verified addresses or the mesh address the
  plugin recorded as given by one of them (`how`: `address` or `picked`); a
  serial in an mDNS name, in `getprop ro.serialno` or in a name on the mesh
  identifies nothing, and USB alone is matched by serial. A hostile mDNS
  service with the right name on a foreign host gets no `adb connect`, and a
  connected foreign host answering the right serial is not the device.
  Tests: `tests/test_bridge.py` (`Screen`), `tests/test_network.py`
  (`AdbPaths`, `Reach`).
- A cache path a QML `Image` reads is a regular file the bridge wrote, never
  a name the device chose: typed links to an opened attachment live in their
  own folder (`links/`), their extension comes from the fixed type table
  (`ATTACHMENT_EXT`), `named()` removes only links it made, and every
  function that hands the shell an image path checks `os.lstat` through
  `own_file` (`safe/`, gallery thumbnails, `apps-<device>/`, contact photos,
  notification icons, picture previews).
  Tests: `tests/test_bridge.py` (`ImageCachesAreOwnFiles`, `AttachmentNames`).
- No decompressor or reader is bounded by a size the input claims. A zip entry
  is inflated through `zip.open()` in chunks that stop at the caller's limit,
  all of one app's reads draw on one byte budget (`ByteBudget`), a line read
  from the device has a length cap (`APP_LINE_MAX`), and an app whose package
  fails to read in any way gets its "none" mark, so it is not read again at
  every view.
  Tests: `tests/test_app_icons.py` (`Bombs`).
- A read of device bytes, raw or inflated, draws on a hard cap, not on a size
  the device claims: every page `RemoteFile` reads draws on the app's raw
  budget (`APP_RAW_MAX`), and a package claimed above `APP_PACKAGE_MAX` is
  refused before any read.
  Tests: `tests/test_app_icons.py` (`Bombs`).
- Text a device sent is shown as text, never as markup: every `Text` and
  `Label` in the shipped QML writes `textFormat: Text.PlainText` itself, glyph
  items included, since Qt's default (`AutoText`) renders a string that looks
  like HTML as rich text. A new one without the line fails the build naming
  file:line.
  Tests: `tests/test_qml.py` (`QmlTextIsPlain`).
- Nothing scripted focuses a text field, by any route: not only the IPC
  target's functions but the state handlers they change (`onXChanged`
  reaches a focus only through the `typeHere` gate) and the keys `pressKey`
  turns into a focus (it refuses each of them).
  Tests: `tests/test_panel_rules.py`
  (`NothingScriptedFocusesAFieldThroughAHandlerOrAKey`).
- A file read from the device's storage is opened through one door
  (`open_in_storage`: never through a link, a regular file, only inside the
  root it is given, which every caller must give: the selected device's
  active mount, `device_storage_root`, never found from the path; no mount,
  or `/`, is refused), by the saving of a copy as by the opening of one.
  What it reads reaches this computer's disk only through one writer
  (`copy_bounded`: a byte limit checked while reading, `SAVE_MAX` for Save,
  `OPEN_CACHE_MAX` for the cache; a temporary file in the destination folder,
  removed on any failure; the final name only once complete). A function
  that opens the storage and writes, or hands the open file anywhere but the
  writer, fails the build naming file:line.
  Tests: `tests/test_bridge.py` (`SaveFileStaysOnTheMount`, `OpenFromDevice`,
  `BoundedCopy`, `StorageRoot`, `StorageWritesGoThroughTheWriter`).
- A file from the device reaches `open-file` / `gio open` only through one
  gate (`open_file`, `--from-device` or `--local`): what the file holds
  decides whether it is a picture (then only the sandbox's copy opens, and
  with no sandbox nothing opens), never its name or a type the device
  claims. A fetched attachment is opened only when this plugin asked for
  that id: the bridge sends no event for another, and the panel matches the
  exact id. `tests/test_bridge.py` (`FetchedAttachments`,
  `OpenPicturesSafely`) fails for an unrequested name and for a picture with
  no recorded type; `tests/test_qml.py` (`DeviceFilesGoThroughTheGate`)
  fails on a QML start of `open-file` without the flag, and on each caller
  of `openPath` that leaves its `fromDevice` argument out.
  Tests: `tests/test_bridge.py` (`FetchedAttachments`, `OpenPicturesSafely`),
  `tests/test_qml.py` (`DeviceFilesGoThroughTheGate`).
- Root goes only through `pkexec`, described first (`--describe`) and run
  only as confirmed (`--confirm <hash>`): `pkexec` is in one bridge function
  (`as_root`), only `root_plan` builds a command with it, and `run_root`
  returns before it starts a process unless the hash equals the plan's own.
  A wrong or missing hash starts nothing.
  Tests: `tests/test_lints.py` (`RootOnlyAsConfirmed`),
  `tests/test_features.py` (`RootPlans`).
- The firewall opens only the private ranges and a mesh's interface: its
  rule sources are a subset of `PRIVATE_LANS`, whatever network this
  computer is on. A test feeds a public network, a `/1` and a `/0`.
  Tests: `tests/test_network.py` (`Firewall`).
- No command line is handed to a script that evaluates it
  (`omarchy-launch-or-focus`, `omarchy-launch-or-focus-webapp`). A window is
  found by its exact title and focused by address, else the command runs as an
  argv list. A test fails if the bridge calls those scripts.
  Tests: `tests/test_bridge.py` (`Screen`).
- Every `adb` and `scrcpy` the bridge starts runs against the plugin's own
  adb server, a socket in `$XDG_RUNTIME_DIR/sceny.devices/` (0700), through
  `ADB_SERVER_SOCKET` in its environment (and on the `uwsm-app` line, whose
  daemon hands on none); `start-server` always carries `-L`; with no runtime
  folder nothing starts. A test fails, naming file:line, on any other place
  that runs either.
  Tests: `tests/test_adb_socket.py` (`ShippedCode`).
- No new network listener, and no shell on a script built from anything but
  literals: the bridge imports no server, calls no `bind`, `listen` or
  `serve_forever`, uses `socket` only in a reviewed client, and starts
  `sh -c` / `shell=True` on a built script only in the functions
  `SHELL_ALLOWED` names (each shows its script, or is bound by the
  `--confirm` hash). QML starts none.
  Tests: `tests/test_lints.py` (`ListenersAndShells`).
- No command, path or argument built from device data without a fixed verb
  and a checked value.
  manual: whether a value is checked at its verb is a judgement on the
  diff; the argv and shell lints above fix only where text may go.
- No third-party verbose log that records input or the clipboard. A log of
  another program's output keeps only the lines the plugin reads
  (`SCREEN_LOG_LINES`), in `$XDG_RUNTIME_DIR`, mode 0600.
  Tests: `tests/test_device_limits.py` (`ScreenLog`).
- Device strings are capped at the bridge (`cap_text`, one limit per kind of
  text), before they reach the shell: contact fields, call names and numbers,
  Bluetooth names included, and a total budget per read. A test sends
  oversized input.
  Tests: `tests/test_device_limits.py` (`DeviceTextCaps`).
- No work per foreign event at rest without a rate limit and a check of what
  the event names (a player's art URL, a file the device sent).
  manual: which events a device can repeat is not a list a script can hold;
  the reviewer reads each new handler in the diff.
- Events at rest are coalesced: `watch` writes the shell one snapshot after
  a burst of signals (notifications, a player, a received file), never one
  per signal, and a received picture's preview is made once per snapshot. A
  burst of 500 signals, a millisecond apart, goes through the real `watch`
  on a replaced bus.
  Tests: `tests/test_watch_burst.py` (`WatchBurst`, `Unbounded`).
- No personal data in code, comments, docs, tests, screenshots or commit
  messages. The repository's secret scanning and push protection are on (with
  Dependabot security updates): GitHub refuses a push that holds a token
  before it is public. A refused push is fixed by removing the token from the
  commit, never by bypassing the protection.
  Tests: `tests/test_personal_data.py` (`NoPersonalDataInTheTree`): a number
  outside the 555 exchange, an email outside the example domains, a random
  device id or Bluetooth address, an adb serial that is not a fixture's;
  `tests/test_device_addresses.py` (`NoRealDeviceAddress`): an address with
  a port (an adb endpoint) that is not a documentation address or in its
  reviewed list, each entry with why it is not real.
  manual: a script cannot tell a real name from a made-up one; the reviewer
  reads the diff and the screenshots for names and message text.
- No workflow runs with the base repository's token on text from elsewhere,
  and none grants more than it must: no `pull_request_target` or
  `workflow_run` trigger; a top-level `permissions` that is read-only; a job's
  write permission only on the reviewed list (`release`'s `publish` job, with
  its reason); no `${{ }}` in a `run:` line or a `script:` input except the
  values GitHub makes (event text goes through `env:`); every action pinned by
  a full commit id. The reviewer reads a new action or permission from the diff.
  Tests: `tests/test_workflows.py` (`ShippedWorkflows`, `Planted`),
  `tests/test_public_text.py` (`Workflow`).
- Nothing a device sent reaches the Fix with AI prompt except quoted, capped
  and labelled as data (`Model.aiPrompt`; a device is named by its kind). A
  test feeds a device named with an instruction.
  Tests: `tests/model.test.js`.
- The panel's rules a script can read: nothing the IPC target reaches focuses
  a text field, no `Keys.onEscapePressed` outside `PanelField.qml`, every
  animation `duration:` reads `Model.MOTION`, and nothing beside a section
  title is taller than `FoldToggle.headerHeight`. Each fails naming file:line.
  Tests: `tests/test_panel_rules.py` (`NothingScriptedFocusesAField`,
  `ShippedQml`, `PlantedCases`).
- An owner-requested change to what the panel or the bar shows carries, on
  its review task, the demo screenshot of the head under review and one line
  on how to reach it in the panel (the key or the click); a change that
  depends on the theme (transparency, a theme colour, a theme surface) also
  carries the shot through a see-through theme (`dev/rig theme
  see-through`) or a `Not verified:` line saying why not
  (`.claude/skills/develop-panel/`, *Look at it*). A missing picture or line
  fails the review. The picture and the line stay on the task, never on
  GitHub.
  manual: whether a change is owner-requested and changes what is shown is
  read from the task, which a script on the diff cannot see.
- When a PR changes `.github/workflows/`, read whether it weakens a check it
  runs: the check's steps, its trigger, or its token's permissions.
  manual: whether an edited workflow weakens the gate it runs is a judgement on
  the diff; a script cannot tell a harmless edit from a weakened one.

Each line ends with the tests that fail the build for it (`Tests:` and the
files, with the classes in brackets), or with `manual:` and one line on why a
script cannot check it. `tests/test_review_list.py` fails the build on a line
with neither, and on a test file or class that does not exist. The reviewer
reads the `manual:` lines from the diff; the others have already run.

The review comment names each line it checked, including the ones that do not
apply.

**Every finding has an owner before the review is done.** A finding that does
not block the pull request becomes a GitHub issue here (`bug`, or
`enhancement`), with its owner and its priority, before the review is done. The review
comment links it. A finding written only in a comment has no owner and is
lost once the pull request merges.

**Nothing merges unchecked and untracked.** An item the review did not check
(an entry point read in the diff but not driven, a path opened another way,
a rule the author says is kept by hand with no test holding it) is checked
before the merge, or it becomes a GitHub issue with its owner that the
comment links. The merge waits for one of the two. A question the author
asks in the pull request (a design doubt, an alternative) goes to whoever
decides it, and the author gets the answer on the pull request.

**What a public comment holds.** A review comment on GitHub is read by the
author and by anyone after them. It holds the verdict, what was checked,
described as the plugin's behaviour (what was done in the panel and what it
showed), and each change the author must make, with the rule it follows. It
never holds how or where we ran it: the sandbox, an image, the rig, an
emulator, a local path, a host name, test-run counts, or a failure that comes
from our own setup. Those stay in the working notes.

`dev/public-text-check` holds these rules in `dev/public-text-rules.json` and
fails the `public-text` check on a pull request whose body, comment, review or
review comment: names the setup (`public-text-environment`: the tools, paths,
test counts and tallies, task numbers, this computer as the place we ran, HTML
comments included); says something is left with no issue reference in its
bullet or paragraph (`open-item-no-owner`, a review note that does not block
included); or names another repository's issue so that GitHub does not link it
(`unlinked-reference`: no owner, or the repository apart from its `#n`). The failure names the text's
URL, the check and the rule. In CI the run log does not print the matched words,
since a log is public; `dev/public-text-check --pr N` run locally prints them. The
author or reviewer edits the text and the check runs again on the edit. Every run reads all the pull request's text
through the API, so a plain comment is read on the next push or edit, and on
the push to `develop` that merges it. An issue's text follows the same rules,
read by hand with `dev/public-text-check --issue N`. A pull
request about a tool may name it (`allowed_when_changed`); a pull request that
changes the rules may quote their words (`quoted`) in its body and commits only,
never in a review or a comment; a pattern that
catches a product word gets an exception in the rules file and a case in
`tests/test_public_text.py`. An exception by words (`unless_near`) looks at
four words either side of the match, inside its sentence; a leak that sits
within four words of an exempting word still passes, which a word list cannot
tell apart, and the review reads for it. An exception by span (`unless_span`)
blanks only the words it matches, so a marker elsewhere on the line still
fails. A stated gap is written `Not verified: <what>, <why>`, plain or behind any run
of list markers, quote marks, a checkbox or bold (the colon inside the bold
or after it); that label alone passes the
open-item rule.
The same rules check the standing texts
(`AGENTS.md`, `CLAUDE.md`, the skills, `docs/internals/`) for task numbers,
dates and the owner's words as history, and for another repository's issue
that GitHub does not link, in the unit tests.

`public-text` is a required status check on `develop`, through two gates nobody can
bypass: a repository ruleset (`develop requires public-text`, no bypass actors) and
branch protection (admins included). A pull request into `develop` merges only while
its last run passes. A direct push to `develop` is refused, so the `release` workflow posts
a `public-text` success status on the `main` commit it brings `develop` level
with (a push to `main` has no pull request text).

## Regression on the emulator

The whole plugin runs in the sandbox, on the candidate: the head of
`candidate-X.Y.Z` (an urgent fix's: of `fix-X.Y.Z`), by its full SHA:

```bash
dev/regression <sha>
```

The command is shared by the Omarchy plugins. `--repo OWNER/NAME` names another
plugin (`sceny/omarchy-paperclipai`), and its `dev/regression.json` at that
commit sets its checks script, its sandbox steps, whether the marketplace check
runs and the rows only its owner can judge. With `"upgrade_from": "live-tag"`
the run also carries the commit of the plugin's latest release (`dev/sandbox run
--base`, a second read-only archive the script finds in `$SANDBOX_BASE`), so the
script installs that release and upgrades it to the candidate; the record names
the commit, and an *Upgrade base* row fails a run that did not have it.
`--base SHA` names another commit.

For this plugin, with `--harness develop` (the default), the command reads
`dev/regression.json` and `dev/regression.sh` from its own checkout
(`develop`'s), as the sandbox runs `develop`'s `dev/`: a candidate cut before
a check was added is judged by it, and an urgent fix's candidate (the head of
`fix-X.Y.Z`, based on `main`, with no `dev/`) runs at all. The record's
*Configuration* line names that commit; the candidate's SHA stays the one under
test. Another plugin's candidate is read with its own `dev/regression.json`;
one without `dev/`, or this plugin's with no `dev/` under `--harness pr`, stops
with an error. A row of `develop`'s script that checks code the candidate does
not have is *not yet*, with the reason in the record, never left out.

`develop`'s `dev/` comes with its own tests: the sandbox's image carries the
files `dev/sandbox.d/harness-tests` lists, from the commit its `dev/` came
from, and the `unit-bridge` step runs those in place of the candidate's
copies, which test the `dev/` the candidate was cut with.

It runs `dev/sandbox run` with the configured steps (here the tests, `dev/rig ci`
and `dev/regression.sh`), and writes `regression-record.md` from what they
measured. Each row is a measured pass or fail; a row nothing measured is *not
yet*, never a pass. Exit 0 is PASS, 1 is FAIL (a failed row or no evidence), 2
is NOT PASS (no failure, but rows not yet checked).

The regression passes with *not yet* rows when each one names its row and the reason it was
not checked, and none covers a feature the candidate changed against the live
tag. A feature the candidate changed is one whose code differs between the live
tag and the candidate: added, changed or removed. A *not yet* row on such a
feature blocks it until it is checked. The record's exit status stays 2 for these
rows; the status page reads the regression as PASS.

Every record has a *Planted failure* row: the command reads its own fixture of
known-bad rows (`dev/fixtures/regression/planted-features.tsv`) and each must be
reported as fail. A harness that lets one of them pass fails the record.

The record sets the run's Quickshell and Qt (`pacman -Q` in the rig) beside the
versions Omarchy ships now (`pacman -Sp` on the host, whose repositories are
Omarchy's), in its *Versions* table; a difference fails the *Versions as
Omarchy ships them* row, since the run then says nothing of what users run.
Open issues labelled `needs-owner-setup` fill the *needs a real device* list.

The script runs with a rig up and writes its evidence (screenshots, recordings,
logs) under `$SANDBOX_OUT`, which the run brings out as data. While writing or
debugging the script, a `dev/sandbox dev` session on a checkout of that SHA does
the same interactively; the record is the `run`.
Every feature gets one pass or fail against its rule in AGENTS.md, not only
what changed.

Calls and texts go only as far as the *Never* rules allow: the D-Bus argument
types (`tests/test_calls.py`) and demo mode (`demoCall`, `pressCall`). The
panel is looked at, not only measured (`slowMotion 10` for a transition).

The clipboard is a row of its own: `dev/clip-check --rig ID` passes in the sandbox on the
candidate, and the row records Omarchy's Qt beside it (`pacman -Q qt6-base
qt6-declarative`). When that Qt meets a trigger in
`docs/architecture/001` (section 5.1), the regression's author files the
retirement it names as its own issue for Panel Engineer.

The record is a document on the release task:

| Feature | Rule (AGENTS.md) | How checked | Pass/fail | Evidence |
|---|---|---|---|---|
| Media: seek | Nothing blinks on a seek | `dev/sandbox dev rig phone` pause/play within 100 ms, three screenshots | pass | `seek-1.png`..`seek-3.png` |

- *Rule* names the rule by its bold title.
- *How checked* is a command or IPC call someone else can repeat.
- *Evidence* is a screenshot, a log line or a test name, from the sandbox's rig or
  demo mode only.
- A fail is a GitHub issue. A fault in the plugin is fixed on
  `candidate-X.Y.Z` (*The release checklist*) and the row is checked again on the
  new head; a fault in the rig or the regression is fixed on `develop` and the
  row is run again on the same candidate. A release does not go with a fail.
- An earlier regression's pass carries forward for unchanged code only when the
  trees are byte-identical (`git rev-parse <sha>^{tree}`) and the scripted suite
  passed on the candidate; otherwise that row is run again.

### Needs a real device

What the emulator cannot judge goes in a separate list on the same document,
not in the record as a pass: Bluetooth audio, a real call, a carrier's
messages, a vendor's battery settings, a phone's permission screens.

| What | Why the emulator cannot | What the owner does | Result |
|---|---|---|---|

The list goes to the owner as one request (*The owner's request*) that
says exactly what to do and why. An item stays open until the owner has done
it or waived it, and the go waits for it.

## Cold install and upgrade

Both start from the tag that is live now (`git tag`, the latest `vX.Y.Z` on
`main`). Both run in the sandbox: the
cold install in `dev/sandbox run` on the candidate's SHA (`--steps script`), the
upgrade in the same run: `dev/regression.json` names `"upgrade_from":
"live-tag"`, so `dev/regression.sh` finds the live tag in `$SANDBOX_BASE`,
folds a section, moves the installed plugin to the live tag as an update does
(`dev/rig upgrade --tree`, which keeps its `shell.json` entry) and upgrades it
to the candidate (`dev/rig upgrade`). A live tag that does not load on the
rig's shell still upgrades, from the setting made before it. To debug it by hand, a `dev/sandbox dev` session holds the
live tag beside the candidate's tree (`dev sync --tree DIR --as live`,
`docs/internals/development.md`).

**Cold install.** A sandbox rig with none of the plugin's dependencies: the first-run
card, `fix ready` with one password, pairing, then each feature switch in
turn. Every step finishes by itself or stops at the user's one step, and no
package is asked for twice. `dev/rig cold begin` in the script makes the cold computer
(`docs/internals/development.md`); each step is a row with its evidence, and
what the sandbox's rig cannot prove goes on the *needs a real device* list.

**Upgrade.** Install the live tag with a `shell.json` entry for one device
and another for two devices with profiles, then move to the candidate. Old
settings read back unchanged, nothing is written until the user changes
something, IPC answers after the restart and `dev/loaded-code` finds the
running code matching the candidate's files, and a firewall rule comes only
from a click.

Both results go into the regression record as rows.

## Security review of the release

Every release, patch included, gets a pass over the whole plugin against its
threat model, with `git diff <last-tag>..<candidate>` on top. It opens
with the regression, when the release branch is prepared, and the verdict is
given on the candidate once the regression has passed. The review goes beyond
the per-pull-request list, which is assumed already run: it looks for faults
nobody has met yet. It traces untrusted input through the whole code path,
unchanged code included.

The attackers:

- Another local user or process: `/proc`, file modes in the cache and runtime
  directory, ports on `127.0.0.1`, the session D-Bus, logs.
- A hostile paired device: everything it sends is attacker input (rich text,
  paths, URLs, the *Fix with AI* prompt).
- The local network and mesh: discovery, pairing, the firewall as written.
- The `pkexec` boundary: what root runs, and whether a user process can change
  it.
- Supply chain and CI: packages, workflows, what the marketplace bots report.
- Data on disk and in logs: verbose tool logs, caches, temporary files.
- Input with no size or time limit: a cap before the shell, a bound on
  processes and decodes.
- Work at rest: the panel closed, hidden or folded.
- D-Bus and MPRIS names any local process can take.

The review also lists the capabilities the marketplace bot will report, for the
maintainer's review.

- A finding is reproduced where possible.
- Every finding gets a search for the same class across the plugin, and its
  class is named by the platform call that does the harm (*Every pull request*),
  not by the finding's words.
- An earlier verdict carries forward for unchanged code only when the trees are
  byte-identical (`git rev-parse <sha>^{tree}` of the reviewed commit and of the
  candidate give the same hash) and the scripted suite passed on the candidate.
  Otherwise that code is read again.
- An unfixed vulnerability stays off public GitHub (issues, commits, pull
  request text) until its fix is released.

The verdict is a document beside the status page: pass, or findings with file
and line. Findings are fixed on `candidate-X.Y.Z` (*The release checklist*); a fix
changes the candidate, so the changed head is regressed again where the fix
reaches.

A FAIL from the security review rejects the candidate. It is fixed and re-reviewed on the new head, or the release does not happen. Nobody downgrades or waives it; only the owner can.

When anyone outside finds a security issue in a released version, the next
release's security review writes down why the review missed it and what class
is added to the threat model and to the per-pull-request list above.

## The owner's request

The owner is asked for the real-device checks and the go once per release,
and only when nothing Claude can check is left open. This is the standing
rule for every release closing, not for one version.

- **One exact SHA.** Every check of the release (the pull-request
  reviews, the full regression, the cold install, the upgrade, the security
  review) has passed on the same candidate SHA. The request names that SHA.
- **A new commit voids.** A commit on the candidate voids every check and any
  open request. The checks run again on the new head before anyone asks.
- **The owner's machine runs the SHA.** Before the request, its plugin folder
  is at the SHA, the shell is restarted and `dev/loaded-code` exits 0. The
  request names the SHA and these results. Claude does this, never a
  command the owner pastes and runs. This is the release pin, the one exception
  to *Workflow* in `AGENTS.md`: the folder is `~/.config/omarchy/plugins/sceny.devices`,
  detached at the SHA; the shell restarts with `omarchy-restart-shell` only while
  the session is unlocked; nothing else on the owner's machine is touched.
- **A back date.** The folder stays on the candidate only while the request
  is open, and never past the back date the request names: 3 days after the
  request unless the status page sets another. The request says the folder
  is pinned to the SHA and until when. While it is pinned, `follow-develop`
  skips it and the owner sees none of `develop`'s changes.
- **Back to `develop`** (checklist step 8) on the first of: the go, a no, the back date,
  or the owner asking for `develop`'s changes. It is done the same
  way, with the same release pin: folder (back on `develop`), restart,
  `dev/loaded-code`. Back on `develop` before the
  go, the request is void and a new one waits for the folder on the
  candidate again.
- **Once, with every item.** The request holds the regression record, the
  security verdict and the whole *needs a real device* list. The owner
  installs and runs nothing; they only use the phone and answer.

## The owner's go

The owner answers go or not for this release on that request.

- Until the go, nothing is merged into `main`, tagged or released, and
  nothing is filed on or edited in the Omarchy marketplace.
- A go covers one release. The next release asks again.
- An urgent fix for users is a release: it asks for its own go, with a
  shorter record that names what the fix touches.

Then *Releasing* steps 2 to 6 run as written.

## Questions from outside

The maintainer's comments on a marketplace issue, replies on an open upstream
report, and new issues and pull requests on the plugin repository are
answered or routed the day they arrive, from a daily check over all three.
An answer that needs the owner goes to the owner once, with a
recommendation. A finding from a maintainer is a fix in the plugin
before it is a reply.
