#!/bin/bash
# Single NoMac job. Preserve the existing gate; an inadequate selected result
# can only trigger a complete, fresh run, never satisfy merge on its own.
set -euo pipefail
cd "$(dirname "$0")/../.."
report_dir="${IOS_TEST_REPORT_DIR:?Set a fresh IOS_TEST_REPORT_DIR}"
mode="${IOS_TEST_SELECTION_MODE:-shadow}"
case "$mode" in
  off|shadow|selected) ;;
  *) echo "Unrecognized selection mode; running full suite"; mode=shadow ;;
esac
export IOS_TEST_SELECTION_MODE="$mode"
status=0
bash scripts/ci/ios-tests.sh --disposable-host || status=$?

plan="$report_dir/selection.json"
selector=scripts/ci/ios_test_selector.py
if [[ ! -f "$plan" ]]; then
  # Only explicit off mode can finish without a plan. Never let a successful
  # Xcode invocation stand in for a missing active-selection decision.
  if [[ "$mode" != off && "$status" == 0 ]]; then
    echo "Missing active selection plan; cannot establish test scope." >&2
    exit 1
  fi
  exit "$status"
fi
execution=$(python3 -B -c 'import json,sys; print(json.load(open(sys.argv[1]))["execution"])' "$plan")
observe() {
  if ! python3 -B "$selector" observe "$report_dir" "$plan" "$report_dir/selection-observation.json" --final "$1"; then
    # Observability failures must not invalidate an otherwise complete,
    # unfiltered run. Record the absence rather than inventing test counts.
    python3 -B - "$report_dir/selection-observation.json" "$1" <<'PY_OBSERVE'
import json, pathlib, sys
pathlib.Path(sys.argv[1]).write_text(json.dumps({"execution":sys.argv[2], "observation_error":"Selector observation unavailable"})+"\n")
PY_OBSERVE
  fi
  if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
    printf '\n### Test impact selection: %s\n\n```json\n' "$1" >> "$GITHUB_STEP_SUMMARY"
    cat "$report_dir/selection-observation.json" >> "$GITHUB_STEP_SUMMARY"
    printf '```\n' >> "$GITHUB_STEP_SUMMARY"
  fi
}
if [[ "$execution" != selected ]]; then
  observe full
  exit "$status"
fi
# Do not mask XCTest errors with a passing rerun. A successful XCTest command
# followed by incomplete export or insufficient full-application coverage is
# the only circumstance where a selected attempt may fall back.
if [[ ! -f "$report_dir/xcodebuild-status.txt" || $(cat "$report_dir/xcodebuild-status.txt") != 0 ]]; then
  observe selected
  (( status != 0 )) || status=1
  exit "$status"
fi
verify_status=0
python3 -B "$selector" verify "$report_dir" "$plan" || verify_status=$?
if (( verify_status == 3 )); then
  observe selected
  exit 1
fi
# coverage_gate.py requires *every* production Swift source in the report AND
# archive, using physical executable lines of the same compiled application,
# then unions the unchanged native Foundation coverage. It returns nonzero
# for missing/invalid coverage as well as a measured result below 70%.
if (( status == 0 && verify_status == 0 )) && python3 -B scripts/ci/coverage_gate.py "$report_dir/coverage.json" \
    --native-lcov "$report_dir/model-tests.lcov" --native-lcov "$report_dir/store-tests.lcov" \
    --xcresult "$report_dir/TestResults.xcresult" --summary "$report_dir/selected-coverage.md"; then
  observe selected
  exit 0
fi

echo "Selected result incomplete or below full-application coverage requirement; rerunning unfiltered scheme."
observe selected
mkdir "$report_dir/selected-candidate"
# Move only results from the selected attempt. Keep Foundation coverage,
# primary toolchain metadata and the original selection plan for the final run.
for name in TestResults.xcresult summary.json executed-tests.json coverage.json coverage.md \
  ios-timings.tsv runtime.txt runtimes.json xcodebuild-status.txt selected-coverage.md selection-observation.json; do
  if [[ -e "$report_dir/$name" ]]; then
    mv "$report_dir/$name" "$report_dir/selected-candidate/"
  fi
done
status=0
IOS_TEST_SELECTION_MODE=off bash scripts/ci/ios-tests.sh --disposable-host || status=$?
observe full-fallback
exit "$status"
