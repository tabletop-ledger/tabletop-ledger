# PR tests and application coverage

### GitHub Actions lanes

- **Same-repository pull requests:** NoMac runs fast Python and host Swift
  checks plus an unsigned Simulator build of the exact PR head. The workflow
  uploads a ZIP and links it on the PR. It does not boot Simulator or run
  XCTest. Claude reviews the actual PR rather than the synthetic merge group.
  Fork PRs are not sent to the paid runner; a maintainer must use a reviewed
  in-repository branch to run these required checks.
- **Merge queue:** NoMac tests the exact `merge_group.head_sha` (latest main
  plus queued changes). One NoMac job runs Python and Foundation regressions,
  evaluates the impact map, and by default executes the complete enabled
  XCTest scheme on one disposable iPhone simulator (shadow mode). The unchanged
  coverage gate combines native Foundation and iOS physical source-line
  coverage to require **70% of all application sources**, including when
  explicitly enabling selected testing. A missing, failed, or canceled
  required run cannot satisfy the required checks. The queue does not rebuild a
  separate downloadable preview. Keep **Require merge queue** active on the
  default branch.
- **Manual Simulator download:** Actions → PR tests → Run workflow on
  `main` also accepts a same-repository PR number and full head SHA. The
  download appears in run artifacts. Signed iPhone preview is unchanged.
- **Static analysis:** SwiftLint and Semgrep CE run on GitHub-hosted Ubuntu.
  CodeQL continues to scan Actions there, without a Swift extraction build.
  See [static analysis](../docs/static-analysis.md).

NoMac must be connected to the organization repository and have credit.
NoMac uses a fresh runner and the full suite enables stock Simulator services.
The workflows use read-only checkout permissions and don't use signing secrets
for Simulator work.

Maintainers retiring the previous local runner can use the
[one-time handoff checklist](../docs/automation-handoff.md).

## Run the same checks locally

Use a Mac with Xcode 26 or newer selected and an installed iOS Simulator
runtime. The complete iOS run requires a disposable macOS host or account with
a fresh default CoreSimulator device set, as provided by a GitHub-hosted runner.
Run from the repository root:

```sh
python3 -B -m unittest discover -s Tests -p 'test_*.py' -v
bash scripts/ci/foundation-tests.sh --coverage
bash scripts/ci/ios-tests.sh --disposable-host
python3 scripts/ci/coverage_gate.py build/ci/coverage.json \
  --native-lcov build/ci/foundation/model-tests.lcov \
  --native-lcov build/ci/foundation/store-tests.lcov \
  --xcresult build/ci/TestResults.xcresult --summary build/ci/coverage.md
```

The iOS script requires `--disposable-host` to make this environment requirement
explicit. It creates a **new disposable iPhone 16 Pro simulator** on a compatible
available runtime, runs the shared GameJournal scheme, and deletes only that
simulator on exit. It never selects a pre-existing device. Simulator storage is managed by
CoreSimulator; compiler products, reports, and result bundles go in `build/ci/`
inside this checkout. The test launches use temporary journals with synthetic
records. If you share a personal Simulator device set, use a disposable host or
hosted CI for the full suite. You can also [compile the app and test bundles
without launching a simulator](#compilation-without-launching-a-simulator).

Each `ledger-ios-attempt-N` artifact retains available compact results,
per-case and phase timings, toolchain metadata, and coverage inputs/reports.
For failures (including coverage validation), download
`ledger-ios-attempt-N-diagnostics` and open `TestResults.xcresult` in Xcode.
To collect a full successful bundle, re-run with **Enable debug logging**.
A canceled job or failure before XCTest starts may have no result bundle.
A local repeat run still refuses to reuse
`build/ci/TestResults.xcresult`; move it aside or set `IOS_TEST_REPORT_DIR` to
a new directory and point the coverage command there.

### Conservative test impact selection (merge queue only)

`Tests/IOSTestImpactMap.json` records which enabled UI tests exercise a small
allowlist of feature-local production files. It is committed, code-reviewed,
and versioned with the tests rather than kept in an external database. We keep
all app-hosted XCTest and both Foundation regression suites on every queued
commit, plus a fixed set of critical UI smoke tests and the feature groups
affected by the actual diff.

The selector compares the event's exact `merge_group.base_sha` and
`merge_group.head_sha` (all queued changes, not just the last commit or PR).
Checkout includes history and the selector verifies ancestry and HEAD. It uses
the real enabled Xcode test inventory, resolving unique UI method names to
current target/class/method identifiers. This handles moving a method into
another XCTest class. Any added, removed, ambiguous, or renamed UI method not
reflected in the map forces the full suite. Any new/renamed/deleted source,
configuration, CI, shared model/store/startup, changed tests, unknown file,
missing history/inventory, or broken selector also forces the unfiltered
scheme. Only mapped modifications to the catalog, expansion picker, games
played or all-sessions files are initially eligible; sharing, CloudKit,
analytics and other cross-cutting behavior stays conservative.

**Rollout:** Set the repository Actions variable
`LEDGER_TEST_SELECTION_MODE` under Settings → Secrets and variables → Actions
→ Variables to:

- unset or `shadow` (default): predict affected tests but run the full scheme.
  In the compact `ledger-ios-attempt-N` artifact, inspect `selection.json`
  and `selection-observation.json`. Check that selected + omitted IDs equal all
  executed IDs and that `omitted_failures` is empty. Look at candidate case
  durations versus observed queue wall time. Ineligible commits report a
  reason rather than an invented prediction.
- `selected`: explicit opt-in after reviewing representative successful and
  failed shadow runs. Eligible commits build once, enumerate, and pass each
  selected identifier to Xcode as a separate `-only-testing:` argument. All
  requested IDs must actually execute, no unexpected failure or skip may
  pass, and the existing 70% gate must still cover the complete production
  source denominator. Xcode's selected report must contain every Swift app
  source and matching complete physical-line archive; a partial target/file
  report, missing coverage, incomplete export, or <70% invokes the complete
  suite again on the same NoMac machine with a fresh simulator. Genuine XCTest
  failures are not masked by fallback. Candidate reports are preserved
  separately; the final normal report always describes the tests actually
  used for the gate. This can be slower than one full run for candidates
  failing coverage, so track fallback frequency before enabling broadly.
- `off`: disable impact checks and always execute the full scheme.

A shadow run checks what the selector *would* have missed for that particular
observed run; a passing full suite cannot demonstrate that a skipped test would
never catch a future regression. This is deliberately not automatic per-test
coverage mapping. Measure several representative real diffs before opting in.
Run unfiltered for broad changes and periodically audit selected campaigns;
keep the full release smoke/coverage expectations unchanged.

**Maintain the map:** When a feature dependency changes, add the appropriate
UI method to the affected group(s) in the same PR as the behavior or test
change, and review all mapped source paths. If an enabled UI method is added,
renamed, or removed, update its name in the group lists. Removing a method
from `always` requires explicit review of its equivalent critical coverage.
To extend the source allowlist, trace the callers, cross-feature dependencies
and UI test flows and prove it in shadow mode first. Never map wildcard paths
or treat an unknown file as safe. You do not need to edit the mapping on every
merge; only when the covered feature dependencies or enabled UI method
inventory changes. Moving unchanged methods between classes does not require
renaming them in the map.

For a read-only local diff prediction with Xcode enumeration from the already
built scheme:

```sh
python3 -B scripts/ci/ios_test_selector.py plan \
  --base "$BASE_SHA" --head "$HEAD_SHA" --mode shadow \
  --inventory /path/to/test-inventory.json --output /tmp/selection.json
```

Without enumeration the output says `candidate` only when every changed path
is mapped; that is not yet a validated test selection. The test runner obtains
the exact inventory itself. Summed test work seconds are not equivalent to
wall time or runner charges (especially with parallel simulator workers).

### Historical merge-queue sharding (not used by CI)

`Tests/IOSUITestDurations.tsv` seeds the partition with measured XCTest case
durations, including app-hosted cases. The planner assigns the next longest
case to the lightest shard; every enabled test still runs. Unknown cases get
conservative defaults. The iPad cases still run and report their expected skip
on iPhone; their weights reflect the skip time, not their runtime on iPad.

For historical comparison, the table can be refreshed using a successful run from
the **same iPhone queue lane**, with all three compact artifacts from the same
attempt. This is an offline operation; it does not change CI requirements.

```sh
work=$(mktemp -d)
gh run download RUN_ID -p 'ledger-shard-*-attempt-1' --dir "$work"
python3 -B scripts/ci/ios_test_shards.py weights "$work" --attempt 1 > "$work/weights.tsv"
# Inspect the output and retain the run/attempt provenance when updating the checked-in table.
```

Measure queue-to-green and total runner minutes separately. Runner acquisition,
bundle transfer, Simulator startup, and coverage exports cost time outside the
XCTest case durations. For reproducible comparisons, use the same device,
Xcode/runtime, and case selection; don't treat predicted shard loads as CI
wall time.

### Adding coverage without adding another long UI journey

Keep the Simulator for behaviors that require the real UI: navigating to an
action, editing and saving, reopening storage, accessibility layout, and
presenting or dismissing a system sheet. Seed scratch data for steps that are
not under test. Exercise repeat cases such as validation, copy-on-edit state,
and persisted model invariants in Foundation or app-hosted XCTest using the
same production code. Do not replace the only UI assertion for an interaction
with a model assertion. Keep condition-based waits and their failure messages.

The recap cases are scheduled as independent XCTest classes (gallery, sharing
name, automatic sharing, connection/guest requests, invitation Inbox, group
invitation status/management, and shared participation). The shared base
`RecapUITestCase` provides fixtures/helpers only and defines no test methods.
Historical case names are retained within the new classes; the checked-in
sharding weights use the new class identifiers.

Common XCTest waits now sample the requested condition immediately, then wait
0.2 seconds and increase the interval by 1.5x (capped at two seconds) until the
original monotonic deadline. The helper never shortens a caller's deadline.
Tests requiring native predicate expectations retain their existing waits.
`ApplicationTests.testUIWaitReturnsImmediatelyAndBoundsBackoff` verifies the
policy with a simulated clock.

Mixed Inbox dismissal across service reconstruction and the repeated
decline/ask/cancel permutation are now covered by hosted
`testMixedInboxDismissalPersistsWithoutChangingRecapsOrUnreadItems` and
`testMixedInboxConnectionActionsKeepOtherItems`, using the same synthetic
mixed Inbox fixture. The UI still tests dismissal/relaunch and manual request
navigation in the smaller connection Inbox, mixed Inbox decline/ask routing,
accessibility, and independent invite and recap visibility.
The actual mixed UI dismissal action remains exercised by the standard-size
invite/recap navigation journey. The original accessibility-size navigation
checks are unchanged; repeated persistence and cancellation assertions run below the UI.

CI caps each XCTest at 180 seconds (default and maximum). XCTest reports a
timeout as a failing case with diagnostics; the full-test and 70% coverage gates
remain required. The serial test run records its timeout in
`test-timeout-seconds.txt`.

Some manual design screenshots are opt-in. Prefix your focused `xcodebuild … test`
command with `TEST_RUNNER_LEDGER_UI_EVIDENCE_SCREENSHOTS=1`, or set
`LEDGER_UI_EVIDENCE_SCREENSHOTS=1` in the UI test runner's Xcode environment.
Normal failure diagnostics and XCTest attachments for failures are unchanged.

### Queue baseline for the suite-speed pass

[Run 50196772254](https://github.com/tabletop-ledger/tabletop-ledger/actions/runs/50196772254)
accounted for 176 XCTest cases (173 passed, three expected iPad skips).
The required coverage job finished 26m 55s after the builder was queued.
The Python step took 3s and Foundation with coverage took 13s on the builder.
App-hosted XCTest cases summed to 30s across the three Macs; UI cases summed to
42m 50s of Simulator work, not wall-clock time. Session recap and editor cases
alone accounted for about 74% of those UI seconds.

| UI group | Enabled cases | Summed case time |
| --- | ---: | ---: |
| Session recap | 46 | 22m 08s |
| Session editor | 15 | 9m 27s |
| Profile and navigation | 8 | 3m 01s |
| History and Games Played | 7 | 3m 10s |
| First-save sync and sync settings | 6 | 2m 44s |
| Scoring and filters | 3 | 2m 19s |
| iPad-only on iPhone | 3 (skipped) | <1s |

Replaying the original assignment against that run's observed durations
produces a slowest shard of roughly 15m 18s. Repartitioning the same completed
cases with observed durations gives three estimated loads around 14m 29s.
That is a replay, not a measured critical-path speedup; the next comparable
queue run should confirm runner time, wall time, and line coverage.

In the former sharded lane, all shards used the same queued commit, Xcode build, Simulator runtime and
architecture. A missing shard, mismatched build, or unaccounted test fails
the gate. Rerun all jobs if the shared inputs have expired or the toolchain
changed between attempts. No signing, push, or TestFlight workflows use the
test artifact.

### iPad Simulator

The existing iPhone suite and coverage gate still run on iPhone. The iPad UI cases skip there. On a disposable Mac with the iOS 27.2 runtime, run the following from the repository root to exercise a fresh, full-screen 13-inch iPad Pro. Use another installed 13-inch model and matching runtime if needed.

```sh
(
  set -eu
  ipad=$(xcrun simctl create "Ledger iPad $(uuidgen)" \
    com.apple.CoreSimulator.SimDeviceType.iPad-Pro-13-inch-M5-12GB \
    com.apple.CoreSimulator.SimRuntime.iOS-27-2)
  trap 'xcrun simctl shutdown "$ipad" >/dev/null 2>&1 || true; xcrun simctl delete "$ipad"' EXIT
  xcodebuild -project GameJournal.xcodeproj -scheme GameJournal \
    -configuration Debug -destination "platform=iOS Simulator,id=$ipad" \
    -derivedDataPath build/ipad/DerivedData -disableAutomaticPackageResolution \
    -parallel-testing-enabled NO -enableCodeCoverage YES \
    -only-testing:GameJournalUITests/IPadSessionUITests \
    -only-testing:GameJournalUITests/RecapShareNameUITests/testShareSheetCancellationKeepsPhotoSelectionAndSavedJournal \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO test
)
```

The smoke cases select a recent session, rotate to landscape, filter All Sessions, verify the detail follows the results, and clear the filters. They also log a game with sync off, edit the winner, relaunch from disk, and open All Sessions from Me. Optional reference screenshots use temporary synthetic journals. The share case checks the native popover and verifies the journal bytes after cancellation.

For additional interactive checks, use a disposable iPad Simulator with synthetic records.

- Drag the bottom corner to narrow the window while viewing a session. Verify the same session stays open, Back reveals History, and selecting a filtered result still works. Widen the window and check that the list and detail return together.
- Resize the editor with an unsaved title. Check that the title survives and that Save remains reachable. Repeat with accessibility text sizes, including Me and the History summary.
- Import only synthetic artwork into the test Simulator with `xcrun simctl addmedia <UDID> GameJournal/Assets.xcassets/AppIcon.appiconset/AppIcon.png`. Choose it through **Choose photos**, confirm the attachment, save, and open the photo. Open **Share recap**, verify photo inclusion is off by default and cancel system sharing.
- Simulator sync tests use a synthetic transport. Follow the [two-device checklist](../docs/icloud-sync.md#two-device-checks) separately for live iCloud.

### Adding a fast Swift source

Add extra Foundation-compatible Swift files to the appropriate list in
`Tests/FoundationSources.json`. The manifest accepts only existing regular
`.swift` files under `GameJournal/` and `Tests/`. Keep each suite’s required
inputs and leave out flags, shell commands, and Simulator-only tests.

## Self-hosted iOS CI baseline (GH-93)

The **iOS CI timing** section of the Actions summary measures runner steps from
the first timing step through the start of the summary. It includes Foundation
Swift and LCOV, Simulator device creation, the Xcode build and test command,
XCTest bundle and suite durations, the five slowest timed UI cases, coverage,
and the upload window. A duration marked `(cases)` is the sum of recorded case
durations for that group. Failed jobs can retain partial timings and failed case
names. A cancellation can end the job before the summary is written.

For the baseline, an authorized maintainer can use the initial owner PR run and
re-run all jobs after each attempt finishes until there are three comparable
successes. Use the same tested SHA, self-hosted runner ID, Xcode version and build,
iOS runtime, and workflow settings for each attempt. The summary records the
tested workflow SHA, Xcode version and runtime. Record the runner ID from Actions
and the combined application line coverage from the coverage summary.

Use the completed **Tests and 70% app coverage** job record for each specific
attempt. Queue delay is job `started_at` minus job `created_at`. Full job
elapsed is job `completed_at` minus job `started_at`. The completed record also
has the upload step's start and finish timestamps. If a timestamp is absent,
record that duration as unavailable. The runner's upload window also includes
the transitions between steps.

To format job timestamps, supply the Actions job object for that job ID to the
offline timing script. For a maintainer with repository read access, the command
below retrieves the object and prints the three durations.

```sh
gh api 'repos/OWNER/REPO/actions/jobs/JOB_ID' | python3 -B scripts/ci/ios_ci_timing.py --job-json
```

Record each successful job link and attempt below, then take the middle of the
three **full job elapsed** values. Keep a separate log of failed, cancelled, and
incomparable attempts, with their links, outcomes, and any retries they prompted.

| Successful job link | Attempt | Queue delay | Full job elapsed | Swift executables | App-hosted cases | UI cases | Combined coverage |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Pending | | | | | | | |
| Pending | | | | | | | |
| Pending | | | | | | | |

**Tested SHA, runner ID, toolchain, runtime, and median** pending hosted runs.

## Paired NoMac timings (GH-159 through GH-162)

One full run of `677d768` and one of the staged batch used the same assigned
arm64 NoMac (6 CPUs), Xcode 27.2 (27B52) and iOS 27.2 (24B8117). Each used
a fresh iPhone 16 Pro Simulator and separate build, package and report
directories. Both ran the Python checks, both Swift suites with coverage,
the full serial Debug Simulator suite and the unchanged 70% combined gate.
Signing was disabled for both builds. The final run passed 81 Python tests,
both Swift suites, 24 app-hosted tests and 25 UI tests. No CI files changed.

| Measurement | Before | After |
| --- | ---: | ---: |
| `testEditingAndReopeningScoringFormats` | 125.973 s | 84.814 s |
| `testRecentTitlesAndManualEntry` | 85.988 s | 29.742 s |
| `testPlayerSearchAddsContactAndJournalPlayer` | Included above | 37.243 s |
| Title and player search combined | 85.988 s | 66.985 s |
| `testPhotoGallerySaveDiscardAndPaging` | 70.709 s | 57.101 s |
| `testClosingOrLeavingAnalyticsPromptKeepsSharingOff` | 46.351 s | 37.640 s |
| `testExpandedAnalyticsConsentFromHistoryAndSettings` | 32.318 s | 19.272 s |
| Affected XCTest cases, counted once | 361.339 s | 265.812 s |
| UI bundle elapsed | 917.101 s | 843.318 s |
| Simulator setup, build, tests and coverage export | 1,006 s | 911 s |
| Full local iOS job through coverage gate | 1,023 s | 928 s |
| Combined application line coverage | 4,426 / 4,765 (92.8856%) | 4,446 / 4,785 (92.9154%) |
| Runner wait | Unavailable | Unavailable |

The affected cases took 95.527 s less in this pair, including the split
player-search case. The full local job took 95 s less. These are individual
runs. The local job timer excludes runner allocation, checkout
and artifact upload. Both runs used the already assigned Mac, so there was
no separate queue measurement. Hosted merge-queue times require an Actions
run. The GH-93 protocol above describes how to measure those separately.

## Three-shard timings (GH-234)

The paired runs compared `a4701a1` with the working changes on that same
commit. Both used the assigned 6-CPU arm64 NoMac, Xcode 27.2 (27B52), a fresh
iPhone 16 Pro on iOS 27.2 (24B8117), unsigned Debug builds with coverage,
and the same eight cases in serial `test-without-building` runs. Each column
is a single sample. The separate hosted column is from [merge-group run
50152890207](https://github.com/tabletop-ledger/tabletop-ledger/actions/runs/50152890207)
at `a4701a1`.

| XCTest case | Hosted baseline (s) | Paired baseline (s) | Paired after (s) |
| --- | ---: | ---: | ---: |
| `testEditingAndReopeningScoringFormats` | 85.843 | 89.996 | 66.624 |
| `testNewSessionDefaultsToSingleScore` | 8.661 | 8.908 | 10.113 |
| `testCancelLeavesSyncOffAndSessionSaved` | 40.084 | 31.611 | 19.793 |
| `testConfirmEnablesSync` | 58.075 | 28.848 | 18.194 |
| `testDeclineAtLargerText` | 31.504 | 23.713 | 21.760 |
| `testSignedOutExplainsRecoveryOnSavedDetail` | 30.383 | 29.150 | 18.953 |
| `testSwipeDismissalAndRelaunchKeepFirstSave` | 37.774 | 31.880 | 23.727 |
| `testPlayerSearchAddsContactAndJournalPlayer` (unchanged) | 37.235 | 38.636 | 37.970 |

The seven affected cases took 244.106 s before and 179.163 s after.
The timing file uses the new times for those seven cases only. The existing
planner estimates 722, 722 and 721 seconds of work across the three shards.

The full validation used the same revised build for all three shards, run
serially on the assigned Mac. All 129 original test IDs matched. 126 cases
passed and the three iPad-only cases skipped on iPhone, as in the hosted
baseline. The combined gate covered 9,150 of 11,071 application lines
(82.65%, up from the reported 82.64%) across all 34 Swift files.

| Shard | Revised test cases (s) | Old report ZIP (bytes) | Compact ZIP (bytes) | Hosted baseline upload (s) |
| --- | ---: | ---: | ---: | ---: |
| 1 | 668.635 | 15,462,628 | 21,682 | 9 |
| 2 | 633.449 | 15,082,524 | 20,701 | 68 |
| 3 | 666.759 | 14,026,064 | 21,216 | 18 |

Case times sum the recorded XCTest durations. ZIP sizes compare the old and
new per-attempt file selections on the same revised results with Deflate
level 6. The separate coverage artifact is unchanged. A copy of shard 2 with
an incorrect test count failed validation. The retained result bundle still
yielded the original summary and all 40 test IDs.

The hosted baseline took 21m 41s to both required checks. The builder and
three NoMac jobs totaled 48m 45s of elapsed job time. The issue reports
a cost of $1.04. Billed minutes were unavailable. The single-Mac run
cannot measure hosted uploads, queue time or billing. Compare those on
the next successful merge group.

## First-save sync coverage (GH-234)

`FirstSaveSyncTests.testDeclineAtLargerText` logs a game in an empty journal
through the editor, saves it and declines the offer at accessibility text size.
Cancel, confirm, signed-out recovery and swipe dismissal use a Debug Simulator
fixture that calls `JournalStore.save` on a fresh scratch journal. The resulting
save goes through History's usual detail navigation, offer eligibility and
sync sheet. The swipe case removes the fixture request before relaunching
with the same journal ID. The store suite also checks offer persistence,
edits, deletion, write failure and retry.

## Scoring coverage (GH-94, GH-131, GH-134, GH-159, GH-234)

`ScoringUITests.testEditingAndReopeningScoringFormats` edits one fixed-date
session. It switches from Single score to Score breakdown, edits a subtotal,
saves once and relaunches without seeding. It checks the detail before and
after relaunch and reopens Edit to check the picker, card and raw field.

| Behavior | Verification |
| --- | --- |
| Single score default and blank fields | `ScoringUITests.testNewSessionDefaultsToSingleScore` checks the picker, blank score for Me and absence of category controls. With Contacts denied, it checks the trimmed Create label, taps it and checks the new player's removal control and blank score. |
| Blank, signed, zero, invalid and overflowing inputs | `Tests/main.swift` checks parsing and totals. `testSubtotalValidationOrder` checks which player and category block saving or switching, inactive scores, correction, clearing and removal of the last category. |
| Subtotal focus and labels | The scoring UI case enters one invalid value. The picker must refuse the switch and expand the right card. Save must reveal its field. Repairing the field clears the message and updates the spoken total. |
| Category and player controls | The UI checks the empty breakdown without disclosures, Add and Manage labels, trimmed and empty category names, both confirmation messages and Cancel, removal of the expanded card, winner controls and saved co-winners. |
| Legacy scores and repeated switches | `StoreTests.testScoringPersistence` decodes legacy JSON, saves and reopens both formats, and checks the active totals, winners and inactive text. It restores 32 and 37 after a rename, then checks 36 and 41 after removal. |
| Player removal and re-entry | The same store test checks removal by entry ID, the retained roster and other scores on disk, a fresh entry with blank scores in both formats and no win, duplicate prevention and another reload. |

### Historical scoring runs

The GH-94 reference was 3m 33s for the scoring suite and 2m 39s for the
breakdown case. The observations below predate the paired GH-159 run.

GH-131 reports a **2m 29s** case duration for PR #37. Earlier local baseline
and revised builds used Xcode 27.2 (27B52) and arm64. The dedicated and
temporary simulator launches stalled before XCTest could run the case,
so those attempts provided no paired measurement.

## Recap and session navigation (GH-95)

The GH-95 recap/navigation cases now span `SessionRecapUITests` and
`RecapShareNameUITests`. At the time of that optimization they used four seeded
journals and six app launches, including
two verification relaunches. It previously used seven journals and nine
launches.

| Previous checks | Current coverage |
| --- | --- |
| Manual entry appeared in both the log-game and Play Again tests. | `testPlayAgainAndManualSaveOpenNewDetailsAndReturnToHistory` taps through manual creation once. It checks the new detail and Back to History for both save flows, discards a replay and checks the original score, and verifies both creation sources and Play Again events on relaunch. |
| Each edit route entered the same score and checked it in the saved detail. | Recent sessions, History → All Sessions, Players history, and Me → All Sessions each use a real winner edit and check the changed result, the History tab, and Back to the History root. The score coverage for the Recent edit moved to the checks below in GH-130. |
| All recap photo states repeated the full accessibility summary. | `Tests/main.swift` checks the complete co-winner and blank-score summary with and without photo inclusion. The share UI test still checks the complete initial label, the photo label and switch as they change, and the two rendered preview states. `ApplicationTests.testRecapExportsThePreviewAsPNG` covers the actual photo rendering and export. |
| The Play Again test reopened a seeded no-photo session after analytics verification. | The Play Again flow now opens the saved replay's preview directly and checks that the photo switch is absent. |
| The share test reentered the session after verifying journal bytes. | The share test still presents and dismisses the native share sheet, checks that selection survives dismissal and resets on reopening, and checks the original detail and notes when the preview closes. It then relaunches for the same byte-for-byte journal comparison and checks that the seed row loads. |

The issue reports **4m 07s** for the reference recap suite. Use the GH-93
protocol above to measure the recap suite, UI bundle, and completed job elapsed
for the baseline and candidate, together with combined application line
coverage. A filtered local XCTest run has its own suite and command elapsed.

### Recent and All Sessions editing (GH-130)

`testEditingFromRecentAndAllSessionsReturnsToHistoryRoot` launches once with four
synthetic sessions on distinct fixed dates. It opens the newest session from
Recent and the oldest from All Sessions after checking that the oldest is absent
from Recent. Both routes open Edit, toggle a winner, tap Save, verify the correct
session detail and updated result, then tap Back once. The History tab, Log game
button, and four-session footer verify the return to the History root.

| Score assertion | Where it runs |
| --- | --- |
| Filling the blank score persists the entered value on the original session. | The existing edit check in `Tests/StoreTests.swift` now starts with a blank score, saves `81`, and reopens the synthetic journal to check the entire updated record. |
| The changed single score appears in the saved detail. | `SessionEditorUITests.testPlayerSearchAddsContactAndJournalPlayer` edits 17 to 71 and checks the result alongside the two added players' blank scores. `StoreTests.testScoringPersistence` checks 71 on reload. |

Both versions used the same four sessions, the same All Sessions edit, and
one iPhone 16 Pro Simulator running iOS 27.2 (24B8117) on an arm64 Mac with
Xcode 27.2 (27B52). For the baseline, a temporary copy restored the original
Recent score edit and its saved-detail assertion. Each run used
`test-without-building` with coverage enabled and selected only this case.

| Recent edit | XCTest case samples (s) | Median case (s) | Median filtered suite (s) |
| --- | --- | ---: | ---: |
| Enter score | 44.571, 43.073, 42.580 | 43.073 | 43.075 |
| Toggle winner | 41.789, 41.988, 41.606 | 41.789 | 41.791 |

The median case was 1.284 s shorter in this local sample. Only the merged
version ran the full suite. All 45 tests passed in 854.379 s from start to
finish in the Xcode result bundle, including 42.751 s for this case.
Combined app coverage was 92.79%. These local runs had no Actions queue time.

### Share-sheet cancellation (GH-132)

`testShareSheetCancellationKeepsPhotoSelectionAndSavedJournal` seeds a saved
session and a synthetic board photo. It opens the real recap preview, verifies
that the photo starts excluded, opts in, and presents and cancels the native
iOS share sheet. The test checks that the photo stays selected after
cancellation, resets when the preview is reopened, and that the original
session details and notes are visible after closing it. Relaunching verifies
the entire saved journal byte for byte before checking that History loads the
seeded session and the declined analytics prompt stays dismissed.

`ApplicationTests.testRecapExportsThePreviewAsPNG` compares rendered output
with and without the photo and verifies the PNG export. The cancellation test
checks the rendered preview's accessibility label in both photo states.
`ApplicationTests.testRecapShareRecordsOnlySuccessfulCompletionsWithConsent`
checks that the native activity controller's cancellation callback emits no
completion event, using an in-memory recorder.

## Play Again and manual save navigation (GH-136)

`SessionRecapUITests.testPlayAgainAndManualSaveOpenNewDetailsAndReturnToHistory`
seeds one original session and its players. It discards a replay and checks the
original score, then uses Play Again, keeps editing after Cancel, and saves a new
session. The test checks the replay detail's score display, opens its recap to
check that the photo switch is hidden, and uses Back to reach History with two
sessions. It also discards a manual draft, then opens a new draft from History,
backgrounds and resumes it, enters a distinct title, and saves. It checks the
manual detail and uses Back to reach History with three sessions. The relaunch
verifies the event order and the source of each discard and save.

| Behavior | Verification |
| --- | --- |
| Discarding edits returns to the original detail and preserves saved data. Only the new draft contributes a discard event. | `SessionEditorUITests.testPhotoGallerySaveDiscardAndPaging` discards an edit and verifies the original detail and actions. `StoreTests.testManualSessionAndDiscard` checks journal bytes, title, score and the exact event sequence with an injected recorder. |
| A replay prefills the game and roster, generates fresh identities, and resets scores, winners, rating, notes, and photo. | `Tests/main.swift` exercises the replay defaults directly. The navigation test checks the new detail's blank scores to distinguish it from the original with the same title. |
| Creating a draft leaves the original record intact, and saving a replay creates a separate durable record. | `Tests/StoreTests.swift` compares the journal bytes around a discarded replay and reopens the journal to compare the original and saved records. It also checks that manual and replay saves capture their creation sources. |

### Timing

The issue reports a 97 s case on PR #37. The local runs used
the same arm64 Mac and Xcode 27.2 (27B52), with iPhone 17 simulators on iOS 27.2
(24B8117). Each run selected only the target test and seeded the same original
session and players. The device-matched runs used the dedicated test iPhone.

| Version | Simulator | XCTest case | Filtered suite wall time | First History tap to app termination |
| --- | --- | ---: | ---: | ---: |
| Before | Temporary iPhone 17 | 179.677 s | 179.808 s | 114.81 s |
| After | Dedicated iPhone 17 | 154.720 s | 154.766 s | 109.86 s |
| Before | Dedicated iPhone 17 | 146.179 s | 146.222 s | 115.83 s |
| After | Dedicated iPhone 17 | 103.597 s | 103.605 s | 79.48 s |

Both revised runs on the dedicated iPhone spent less time between the first
History row tap and the termination before the analytics verification relaunch.
Whole-case timings include the initial launch and verification relaunch and give
mixed results for an end-to-end speedup. Full Simulator suite duration, full job
elapsed time, and queue delay are pending in GitHub Actions. An earlier baseline
attempt timed out loading Simulator accessibility before the case started.

## Player and Profile edit-return coverage (GH-135)

`testEditingFromPlayerHistoryAndProfileReturnsToHistoryRoot` uses one launch with
the shared synthetic journal fixture. The session starts with scores and no
winner. The test opens the session through the companion’s history in Players,
marks Me as winner, and saves. It opens the same session through See all sessions
on Me, clears the winner, and saves again. After each save it checks the updated
session detail on the selected History tab, then taps Back and verifies the
History root and its one-session count.

`testEditingFromRecentAndAllSessionsReturnsToHistoryRoot` uses the same winner
edit helper for both History entry points. The GH-130 section above lists the
score entry and persistence checks. `Tests/StoreTests.swift` also verifies the
updated winner on the original record after reopening the journal.

For a local comparison, pass
`-only-testing:GameJournalUITests/SessionRecapUITests/testEditingFromPlayerHistoryAndProfileReturnsToHistoryRoot`
to `xcodebuild test` on the same disposable Mac with the same Xcode build,
Simulator model, and runtime. Record the XCTest case and filtered suite
durations from each result. Use the GH-93 protocol for the full recap
suite, UI bundle, job runtime, and Actions queue delay. The local attempts
stopped during XCTest or app startup, so matched timings are pending.

## History overview navigation (GH-129)

`HistoryOverviewUITests.testOverviewAndNavigation` seeds 12 synthetic sessions
oldest first, with eight inside the 30-day window and four older. A fixed
reference date keeps the app's History window aligned with the fixture.

| Behavior | Verification |
| --- | --- |
| Overview metric values, layout, and touch targets | The same UI case checks rendered values, frames, and the noninteractive Win rate tile. |
| Games played and Played with open scoped destinations | The case taps both tiles, checks titles, counts and the older-record exclusions, opens each nested session detail, and returns to History. It also checks that the Players tab shows the older companion. |
| Recent sessions, All Sessions, and Log game | The case checks the newest three rows and their player-count labels, opens a recent detail, scrolls to the oldest record in All Sessions, and opens the editor with the current player preselected. |
| Full stats opens the all-time profile | `testFullStatsReturnsToProfileRoot` taps Full stats from History and verifies the Me tab and all-time profile after previously leaving Me in a nested destination. The overview case still checks the button's touch target. |
| Exact date cutoffs and model calculations | `Tests/main.swift` checks `HistorySummary` at the first included day, one second before it, the final included second, and the next day across daylight saving. The same fixture checks scoped game grouping, counts and win rates. The `sessionsNewestFirst` assertions cover date ordering and same-date ties. |

Both runs passed on the same Mac and dedicated iPhone 17 Simulator with
iOS 27.2 (24B8117), using Xcode 27.2 (27B52) and arm64. Both runs selected
only `GameJournalUITests/HistoryOverviewUITests/testOverviewAndNavigation`
with coverage enabled. Both fixtures had the same 12-session distribution.

| Timing | Before (`d8a4a13`) | After |
| --- | ---: | ---: |
| XCTest case | 280.104 s | 231.417 s |
| Selected XCTest suite elapsed | 280.203 s | 231.471 s |
| Local elapsed time, including build and Simulator setup | 760.86 s | 696.22 s |
| Full PR Simulator suite | Pending in Actions | Pending in Actions |
| Actions job queue | Pending in Actions | Pending in Actions |

The case time fell by 48.687 s (17.4%) in this single paired sample under
variable Mac load. From the first Full stats frame lookup to the Games played tap,
the overview assertions took 11.37 s before and 1.50 s after. The issue's
58 s self-hosted result is the historical reference. Use the GH-93 timing
report for full-suite and queue measurements.

## Recent game titles and player search (GH-133, GH-160)

`SessionEditorUITests.testRecentTitlesAndManualEntry` uses a single offline
draft. Focusing reveals recent games, including a long title that wraps to a
second row on a phone. Selecting a match fills the title and
dismisses the keyboard. Replacing it with an unmatched title hides the
suggestions. The case taps Done, saves and checks the detail and all three
History rows. Log game and Edit share the same title field. The Edit route is
also exercised by `GamesPlayedUITests.testHistoryUpdatesWhenTheLastSessionChangesTitle`.

`Tests/main.swift` checks `GameSession.recentTitles` for empty input, trimming,
mixed-case substrings, original spelling, ranking, ties, duplicates, limits and
no matches. `StoreTests.testManualSessionAndDiscard` reopens a real journal
without Contacts and checks the exact title suggestion, score, blank guest
scores, roster and three-session profile label. It compares file bytes around
both kinds of discard. Only the new draft discard and manual single-score
creation reach the injected recorder. The Play Again navigation case still
verifies actual manual discard and creation events from the app.

`SessionEditorUITests.testPlayerSearchAddsContactAndJournalPlayer` checks
Contacts and Played before labels, the disabled in-game result, keyboard
dismissal, clearing, blank fields and the saved players. Count this separate
case in the timing comparison. `ProfileUITests.testMeShowsActivityAndOpensUnfilteredSessions`
checks the rendered profile total.

### Historical GH-133 run

The unsigned repair run used an arm64 Mac, Xcode 27.2 (27B52), and a fresh
iPhone 16 Pro Simulator on iOS 27.2 (24B8117) with coverage enabled. Two
consecutive runs of only this case passed in 65.606 s and 63.990 s. The
selected suite took 129.600 s for both iterations together.

The GH-133 baseline attempts stopped at keyboard focus or app launch,
and the earlier revised attempts stalled at runner launch. Those runs
provided no matched baseline.

## Session gallery (GH-161)

`SessionEditorUITests.testPhotoGallerySaveDiscardAndPaging` opens seeded
single and empty details. It checks the single tile ID, missing strip,
one-page browser without paging buttons, absent empty gallery and Optional
editor label. It uses synthetic library and camera photos, selects the main
image from the photo menu, saves, opens the last photo and taps Previous to
page once. After relaunch, it reopens the session through All Sessions and
checks that the selection survived. Discarding a change and a removal must
restore the original detail, count, photo ID and selection. The main image’s
menu disables reselection and allows deletion, which selects the first
remaining photo.

`testGalleryPaging` in `Tests/main.swift` checks the browser's page numbers,
controls and previous/next destinations at zero, one, first, middle and last.
`StoreTests.testGalleryEdits` checks bytes on discard, attachment IDs and
order, merging a concurrent append and reopening after saving down to one
and zero photos. `SyncStorageScenarios.gallerySync` still checks offline
merge and legacy attachments. `SyncStorageScenarios.coverPhotoSync` checks
selection and fallback during sync. The app-hosted
`ApplicationTests.testSessionListsRenderCoverAfterSyncAndReopen` checks
thumbnails in History, All Sessions and player history.

## Analytics consent (GH-162, GH-173, GH-187)

`ProfileUITests.testExpandedAnalyticsConsentFromHistoryAndSettings` checks the
sheet spacing, disclosures, link, top-right skip button and touch targets. It
then grants consent, relaunches and turns sharing off and back on in Settings.
`testAnalyticsSheetResistsSwipeAndSkipKeepsSharingOff` checks that the sheet
has no grabber and stays open after a downward drag. It then skips, opens the
session editor and verifies that sharing stays off after relaunch.
`testDeclineAndPolicyLinkAtAccessibilityTextSize` checks that **Skip for now**
stays available while scrolling to the policy link and primary action at the
largest text size, then skips and checks Settings.
The display-name test also checks the policy link when analytics is unavailable.
`RecapShareNameUITests.testShareSheetCancellationKeepsPhotoSelectionAndSavedJournal`
chooses **Skip for now** and verifies dismissal after relaunch.

`StoreTests.testAnalyticsConsent` opens fresh consent stores with isolated
preference suites. It covers new, legacy, unknown, shown, declined, granted,
withdrawn and re-enabled states. A buffered test sink checks product and
diagnostic events, including suppression before consent, disposal on
withdrawal and no delivery of withdrawn events on re-enabling.

## What is measured

The shared scheme instruments the **GameJournal application target**. The iOS
XCTest suite exercises platform integration and renders the actual
SwiftUI history, player list, session details, editor, profiles, launch, and
artwork with synthetic fixtures. Image comparisons check that changing records
changes the rendered screens. Tests also cover the iCloud Sync page at the
largest Dynamic Type size, CloudKit asset encoding and storage reconciliation,
and the PNG exported from the recap preview.

The UI suites use synthetic journals in Debug simulator builds.
`GamesPlayedUITests` opens Games Played, per-title history, and session details
from Me. It edits a title, checks both empty states and the largest Dynamic Type
size, and attaches screenshots to the result bundle.
`SyncInteractionTests` opens Settings from Me and exercises iCloud Sync status
and confirmation alerts using an in-memory cloud transport. `ProfileUITests`
checks display-name editing, Back to Me, and analytics consent in Settings.
`ProfileNavigationTests` checks the
accessibility label and count on Profile’s Played with stat and taps it to open
the Players tab with either the player list or its empty state.
`SessionEditorUITests` checks title suggestions, keyboard dismissal, manual
entry, player search and the session photo gallery.
`RecapShareNameUITests` opens a saved session from History and verifies the recap
preview, native share sheet, and saved journal bytes after dismissal.

`Tests/main.swift` and `Tests/StoreTests.swift` run as separate Foundation
regression executables. They check model and persistence behavior, including
replay, recap text, profile counts, and invalid or unwritable journals.
Use `--coverage` to collect per-source-line LCOV reports via Apple’s Swift
compiler and LLVM tools. For the fast PR checks, omit the flag.
The [two-device checklist](../docs/icloud-sync.md#two-device-checks)
covers live CloudKit and provisioning verification.

`xccov view --report --json` exports the result bundle. The gate inventories
**every `GameJournal/**/*.swift` file**, including newly added files. Every one
must have a unique valid coverage entry with positive executable line counts.
An unbuilt or missing production file, empty report, malformed counts, duplicate
entry, or inconsistent fraction fails the job. The threshold applies to the
aggregate across all production Swift files.

The gate combines the Xcode archive’s physical source-line counts with both
fast Swift reports by source path and line number, from the same checkout.
A line is covered if either runtime executes it and is counted only once.
The denominator is the union of executable application lines, including
all iOS-only code. Missing or invalid required reports fail the job. `Tests/`, generated
build/toolchain sources, and third-party files outside the application source
tree do not count. There are currently no third-party application sources. Do not
move application code out of the source tree or add exclusions to meet the gate.

The gate prints per-file and aggregate **covered lines / executable lines** and
the aggregate percentage. It sums line counts, rather than averaging file
percentages. It passes exactly when `covered * 10 >= total * 7`, so even 69.999%
fails. The Markdown table appears in the Actions job summary; the JSON, Markdown, and two LCOV reports are retained for 14 days. Full
`.xcresult` is uploaded on failure or debug logging only.

To re-check an existing result bundle:

```sh
xcrun xccov view --report --json build/ci/TestResults.xcresult > build/ci/coverage.json
python3 scripts/ci/coverage_gate.py build/ci/coverage.json \
  --native-lcov build/ci/foundation/model-tests.lcov \
  --native-lcov build/ci/foundation/store-tests.lcov \
  --xcresult build/ci/TestResults.xcresult --summary build/ci/coverage.md
```

The Python gate suite invokes the real CLI with synthetic xccov reports and
asserts both exit codes: **70/100 passes**, **69999/100000 fails**, and **69/100
fails even when test/generated files have high coverage**. It also checks weighted
aggregation and missing/invalid coverage. Those fixture checks verify the gate;
they are not evidence of a passing application coverage run.

A maintainer can require **Tests and 70% app coverage** in the repository branch
protection/ruleset after the first hosted run. This ticket does not change
repository settings or grant permissions.

## Compilation without launching a simulator

```sh
xcodebuild -project GameJournal.xcodeproj -scheme GameJournal \
  -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' \
  -configuration Debug -derivedDataPath build/verification/DerivedData \
  -clonedSourcePackagesDirPath build/verification/SourcePackages \
  -disableAutomaticPackageResolution -enableCodeCoverage YES \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build-for-testing
```

This compiles the app and both test bundles. It does not execute iOS tests,
measure application coverage, or verify launch and rendering.

## Local verification (2026-12-07)

On Xcode **27.2**, the model and store Foundation suites passed, along with
seven Python gate tests and all seven native XCTest tests on a dedicated
iPhone Simulator. A repeat run passed the coverage gate with **1,280 / 1,357
executable application lines covered (94.3257%)**.

| Production Swift file | Covered | Total |
| --- | ---: | ---: |
| GameJournalApp.swift | 680 | 692 |
| LaunchExperience.swift | 185 | 186 |
| Models.swift | 28 | 28 |
| SessionEditor.swift | 216 | 278 |
| Store.swift | 37 | 38 |
| Theme.swift | 134 | 135 |

The gate covered all six production Swift files in that revision. The tests
exercised hosted SwiftUI rendering, including the editor and launch experience,
using synthetic fixtures. The run did not include manual interaction or UI
automation of taps, keyboard, camera, or Photos. Local checks also covered
shell syntax, workflow YAML syntax, triggers and permissions, shared scheme
XML, and Xcode project syntax. These measurements came from local runs only.
