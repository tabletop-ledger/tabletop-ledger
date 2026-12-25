# Single-Mac UI test workers

With impact selection in shadow mode, the merge queue runs every enabled
XCTest and the combined 70% application coverage gate in one NoMac job.
The default is one worker. The parallel-worker experiment does not change
selection policy, add cross-machine sharding, or reduce the coverage gate.

`IOS_TEST_WORKERS=2 bash scripts/ci/ios-tests.sh --disposable-host`
opts into a maximum of two native XCTest workers on that same Mac. The
`GameJournal-CIParallel` scheme enables parallel execution only for the UI
target; the app-hosted target stays serial. The original `GameJournal` scheme
is unaffected. Xcode distributes test classes across Simulator clones.
Do not add global `-parallel-testing-enabled YES`, which overrides individual
targets' scheme settings. The [Xcode 10 release notes](https://developer.apple.com/documentation/xcode-release-notes/xcode-10-release-notes/)
describe this override and worker-count flags. A regression test checks that
the dedicated scheme differs only in the UI target's parallelizable setting.

## Opt-in merge-queue pilot

In repository Settings → Secrets and variables → Actions → Variables,
set `IOS_TEST_WORKERS` to `2` to opt the full merge-queue job into the
parallel-capable scheme. An unset or empty variable defaults to `1`; set
it to `1` or remove it to roll back. Other values fail validation before
creating a Simulator. The fast PR checks and unsigned Simulator build are
unchanged. Keep `LEDGER_TEST_SELECTION_MODE` unset (shadow) during this
pilot so the complete XCTest inventory and 70% combined coverage gate run.

Inspect the actual test count, outcomes, coverage, worker and scheme files,
XCTest clone logs, and test phase/job timing. A failing parallel run must
block the merge queue; it is not a basis for claiming cost savings. If the
pilot fails, restore `1` before retrying serially. The opt-in does not change
the serial default or replace the controlled benchmark below.

## Paired measurement

Only run this experiment on a disposable Mac with stock Simulator services and
a fresh checkout of the intended candidate. It runs the **complete** suite
once with a single worker, and only if headroom is confirmed repeats it once
with two workers, on that same Mac. It uses the same prebuilt products, source
commit, Xcode, native architecture, iPhone 16 Pro runtime and enumerated enabled
test inventory, fresh device(s) and distinct result bundles. No test retries.
The existing coverage gate runs for each arm against the same Foundation LCOVs.

```sh
set -euo pipefail
work="$(mktemp -d)"
python3 -B -m unittest discover -s Tests -p 'test_*.py' -v
bash scripts/ci/foundation-tests.sh --coverage
IOS_TEST_REPORT_DIR="$work/build" bash scripts/ci/ios-tests.sh --benchmark-build
run_arm() {
  python3 -B scripts/ci/ios_worker_benchmark.py run "$work/$1" --workers "$2"
  python3 -B scripts/ci/coverage_gate.py "$work/$1/coverage.json" \
    --native-lcov build/ci/foundation/model-tests.lcov \
    --native-lcov build/ci/foundation/store-tests.lcov \
    --xcresult "$work/$1/TestResults.xcresult" --summary "$work/$1/coverage.md"
}
run_arm serial 1
status=0
python3 -B scripts/ci/ios_worker_benchmark.py compare \
  --inventory "$work/build/test-inventory.json" --serial "$work/serial" \
  --output "$work/comparison.json" || status=$?
if [[ "$status" == 0 ]]; then
  run_arm parallel 2
  python3 -B scripts/ci/ios_worker_benchmark.py compare \
    --inventory "$work/build/test-inventory.json" --serial "$work/serial" \
    --parallel "$work/parallel" --output "$work/comparison.json"
elif [[ "$status" != 3 ]]; then
  exit "$status"
fi
```

An exit 3 from the first comparison means the second arm is intentionally not
started. Failed tests, missing test inventory, other errors, or a failed
coverage gate are not grounds for a second run.

## Interpretation

The memory sample includes physical capacity and logical CPU count, an idle
baseline after the build, `memory_pressure -Q`, `vm_stat` wired/compressor,
swap counters and approximate RSS of Simulator, app, UI runner and XCTest
process categories every ten seconds. Memory-pressure free percentage isn't
an exact byte estimate; nonfree/non-speculative pages include cache, and
summed process RSS double-counts shared pages. Report these separately rather
than calling either exact per-worker RAM. Booted clone counts and simultaneous
UI runner counts verify actual overlap, not merely the CLI flag.

The trial requires valid baseline and final samples, at least 95% sampling success,
no gap exceeding 30 seconds, at least 25% minimum
memory-pressure free signal and headroom for another worker, one observed UI
runner, one booted device, and no new swapouts or material growth in swap.
These are conservative experiment thresholds, not Apple requirements or
universal capacity limits. For two workers, no new swapouts or material swap
increase, minimum 15% free signal, repeated case/outcome agreement, a passing
coverage gate with no material coverage drop, two simultaneously observed UI
runners and at least 15% reduction in the measured test phase are required
before recommending this candidate for the merge queue. One paired experiment
is evidence for the candidate, not proof of universal speedup or reliability.

The comparison measures `test-without-building` time, not CI queue delay or
full billed job duration; shared compilation, checkout, Foundation tests and
artifact overhead are separately measured. Compare per-test timings and full
job elapsed in subsequent successful merge-queue checks, and revert to one
worker if genuine regressions emerge.

## Fail runaway cases rather than waiting for a whole job

The complete iOS runner enables XCTest test timeouts with a default and
maximum execution allowance of **180 seconds per test**. XCTest marks a
runaway case as failed, collects a diagnostic (such as a spindump), and tries
to continue the suite; it is not an expected skip, retry, or coverage
exception. The original full-job timeout and 70% application gate are
unchanged. Apple's [execution time allowance](https://developer.apple.com/documentation/xctest/xctestcase/executiontimeallowance)
and [Xcode timeout flags](https://developer.apple.com/documentation/xcode-release-notes/xcode-11_4-release-notes)
describe this behavior. Nine preserved historical reports had a longest
normal case of about 66 seconds. CI exports the configured allowance with
worker count and scheme; an actual timeout must still fail the run.

One serial benchmark (run 51624300198) passed every included test (197 passed,
3 expected iPad skips) and 78.8206% application coverage. Xcode 27.2 flat
enumeration nevertheless included a class-only record for the deliberately
test-free superclass `GameJournalUITests/RecapUITestCase`. The verifier now
allows only that exact known container, and still requires every one of
the 200 method identifiers to match the executed cases, rejects conflicting
helper descendants, unknown class-only entries, duplicates after canonical
normalization, unexpected skips and inconsistent counts.

That run contained a 1340.475-second outlier in
`SessionEditorUITests.testEmptyExpansionsAndManualTitle`: 22 consecutive
XCTest app-animation-completion notification warnings, each costing about
60 seconds, during the Expansion name field, typing and subsequent
interaction sequence. All other cases completed. Previous historical
samples of this same case were about 25–29 seconds, and the previous
candidate sample was about 21 seconds. The direct evidence is a repeated
XCTest synchronization timeout, not proof of a SwiftUI application hang or
of the optimized polling policy causing it. `ExpansionPicker` combines a
count-dependent sheet detent, `@FocusState` and interactive keyboard dismissal;
the test opens an empty catalog expansion sheet, adds a manual name, edits
the game title and opens the sheet again. The first stall followed tapping
the name field, before Add changed the list size. Investigate keyboard
focus and presentation transitions with the diagnostic trace before making
a targeted fix. Preserve the real keyboard, Add/Done, reset-on-title-change
and saved-detail checks; do not globally disable XCTest idling or remove
assertions. The timeout policy guards against the cost of a recurrence
without claiming to solve its root cause.

## One-off two-worker arm on a new host

If an operator has authorized a separate two-worker-only experiment after an
existing serial report, the new host must meet a conservative floor of
10 GiB physical memory, six logical CPUs, at least 60% idle memory-pressure
free signal, no material existing swap, and no pre-existing booted iOS
simulator. Record a preflight before build and immediately before the
worker run:

```sh
python3 -B scripts/ci/ios_worker_benchmark.py preflight-two-workers --output "$work/preflight.json"
```

After the same full suite and 70% coverage enforcement, use
`verify-arm` with the parallel report and its own enumerated inventory:

```sh
python3 -B scripts/ci/ios_worker_benchmark.py verify-arm \
  --inventory "$work/build/test-inventory.json" --report "$work/parallel" \
  --workers 2 --output "$work/verification.json"
```

This requires actual worker overlap and passing memory/coverage indicators;
it deliberately does not make a paired speedup recommendation. A previous
serial result on a different VM, revision, timeout policy or with a runaway
case is contextual evidence, not a controlled same-machine pair. Keep the
default serial until the measured evidence and maintainer review justify a
change. No automatic retries.


## Dec 24 parallel trial and follow-up

Run 51636482428 on a separate 12 GiB, 8-CPU host exercised the complete
200-method inventory: 195 passed, three expected iPad skips and two failures,
both in `RecapShareNameUITests` on Clone 1. Two concurrent UI runners
were observed in 103 samples; both simulator clone IDs appeared in the
XCTest logs. Minimum pressure-free signal was 51%, no new swapouts or
material swap growth, peak nonfree increase 4.159 GiB (including caches),
compressor increase 2.123 GiB. The booted-clone sampler reported zero,
so the sampled count is not reliable on this host. The test phase took
1,465 seconds, prebuild 178 seconds. The coverage gate correctly was
not reached. Different hardware and a failed run prevent a demonstrated
speedup, and the prior serial run included a 22-minute outlier.

Both failed methods passed all nine historical reports and the one-worker
candidate. `testFirstImageShareUsesNewProfileNameBeforeRendering` failed
after the existing 12-second condition wait; it is unchanged pending
reproduction. `testShareSheetCancellationKeepsPhotoSelectionAndSavedJournal`
failed when the image accessibility node was absent after the switch
changed state. The parallel branch now waits for one image query matching
both the identifier and the complete expected photo-on label, for at most
8 seconds. This supports the asynchronous render/AX transition without
masking a genuinely missing preview. It is not yet proven to resolve the
failure under parallel load. Both failed elements depend on `preview.output`;
inspect whether the rendered image is temporarily absent, the sheet is
missing, or its explicit “Preview unavailable” fallback is visible. A
missing render is a test failure, not an accessibility delay to ignore.

Before changing the default, repeat the two named methods on a disposable
two-worker host with the other suites concurrently active (a single
RecapShareNameUITests class cannot itself prove worker overlap), preserve
the native share sheet/name and journal assertions, and inspect xcresult
activities and attachments for any recurrence. Then run the full suite
with exact inventory/coverage and resource verification. No automatic
benchmark or retry is configured.

The serial optimization PR keeps the original class IDs and contains the
waiting, lower-layer and timeout work. This stacked PR changes class IDs,
historical weights and the parallel runner. If selective testing PR #285
merges first, reconcile its test map and runner integration: remap each
recap method to its new class, retain the full fallback on inventory drift,
and verify the exact allowlist against Xcode enumeration before enabling
selected tests. Do not bypass the 70% coverage gate or actual worker proof.
