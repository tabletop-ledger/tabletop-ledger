#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
# xcodebuild discovers devices in the default CoreSimulator set. Both CI
# modes create a fresh simulator and never boot, erase, or reuse existing ones.
if [[ $# -lt 1 ]]; then
  echo 'Usage: ios-tests.sh {--disposable-host|--self-hosted-ci|--build-bundle DIR|--shard-bundle DIR NUMBER|--benchmark-build|--benchmark-run}' >&2
  exit 2
fi
case "$1" in
  --disposable-host|--benchmark-build|--benchmark-run) [[ $# -eq 1 ]] || exit 2 ;;
  --build-bundle) [[ $# -eq 2 ]] || exit 2 ;;
  --shard-bundle)
    [[ $# -eq 3 && "$3" =~ ^[1-3]$ ]] || exit 2
    ;;
  --self-hosted-ci)
    [[ $# -eq 1 ]] || exit 2
    if [[ ${GITHUB_ACTIONS:-} != true || ${RUNNER_ENVIRONMENT:-} != self-hosted ]]; then
      echo 'The self-hosted mode is for a GitHub Actions runner only.' >&2
      exit 2
    fi
    ;;
  *)
    echo 'Usage: ios-tests.sh {--disposable-host|--self-hosted-ci|--build-bundle DIR|--shard-bundle DIR NUMBER|--benchmark-build|--benchmark-run}' >&2
    exit 2
    ;;
esac
# Keep the existing serial default until an observed same-host benchmark
# justifies two workers. Other historical modes must remain serial.
workers="${IOS_TEST_WORKERS:-1}"
scheme=GameJournal
case "$workers" in
  1) parallel_args=(-parallel-testing-enabled NO) ;;
  2)
    [[ "$1" == --disposable-host || "$1" == --benchmark-run ]] || {
      echo 'Two workers require a disposable Simulator host.' >&2
      exit 2
    }
    # Do not globally override parallelization: the dedicated scheme
    # enables only UI test targets. App-hosted tests remain serial.
    scheme=GameJournal-CIParallel
    parallel_args=(-parallel-testing-worker-count 2)
    ;;
  *) echo 'IOS_TEST_WORKERS must be 1 or 2.' >&2; exit 2 ;;
esac
if [[ "$1" == --benchmark-build || "$1" == --benchmark-run ]]; then
  scheme=GameJournal-CIParallel
fi
if [[ "$1" == --benchmark-build ]]; then
  # Build with the parallel-capable scheme's metadata; no tests execute here.
  parallel_args=(-parallel-testing-worker-count 2)
fi
if [[ "$1" == --benchmark-build && -e build/ci/DerivedData ]]; then
  echo 'Benchmark build requires fresh DerivedData; use a clean disposable checkout.' >&2
  exit 2
fi
report_dir="${IOS_TEST_REPORT_DIR:-build/ci}"
mkdir -p "$report_dir"
# CI supplies a new directory per attempt. Keep the guard for manual runs.
if [[ -e "$report_dir/TestResults.xcresult" ]]; then
  printf 'Remove or move %s/TestResults.xcresult before starting a new run.\n' "$report_dir" >&2
  exit 1
fi
rm -f "$report_dir/coverage.json" "$report_dir/coverage.md"
printf '%s\n' "$workers" > "$report_dir/test-workers.txt"
printf '%s\n' "$scheme" > "$report_dir/test-scheme.txt"
# XCTest marks a runaway case as failed, captures diagnostics and continues
# where possible. Keep the existing CI failure/coverage gate intact.
test_timeout_seconds=180
printf '%s\n' "$test_timeout_seconds" > "$report_dir/test-timeout-seconds.txt"
timeout_args=(-test-timeouts-enabled YES
  -default-test-execution-time-allowance "$test_timeout_seconds"
  -maximum-test-execution-time-allowance "$test_timeout_seconds")
timings="$report_dir/ios-timings.tsv"
: > "$timings" || true
phase=simulator-setup
phase_started=$SECONDS
record_phase() {
  printf '%s\t%s\t%s\n' "$phase" "$((SECONDS - phase_started))" "$1" >> "$timings" || true
}
next_phase() {
  record_phase 0
  phase=$1
  phase_started=$SECONDS
}
# Inspect runtime metadata only; never select, erase, or boot an existing device.
device=''
device_name=''
cleanup() {
  local status=$?
  record_phase "$status"
  if [[ -n "$device" ]]; then
    if [[ "$workers" == 2 ]]; then
      # Xcode normally releases its own clones. If a failed parallel run
      # leaves any behind, only clean clones with this run's UUID in the name.
      local clones clone
      clones=$(xcrun simctl list devices --json | python3 -c '
import json, re, sys
name = sys.argv[1]
for devices in json.load(sys.stdin).get("devices", {}).values():
    for device in devices:
        if re.fullmatch(r"Clone [0-9]+ of " + re.escape(name), device["name"]):
            print(device["udid"])
' "$device_name") || clones=''
      while IFS= read -r clone; do
        [[ -n "$clone" && "$clone" != "$device" ]] || continue
        xcrun simctl shutdown "$clone" >/dev/null 2>&1 || true
        xcrun simctl delete "$clone" || { if (( status == 0 )); then status=1; fi; }
      done <<< "$clones"
    fi
    xcrun simctl shutdown "$device" >/dev/null 2>&1 || true
    xcrun simctl delete "$device" || { if (( status == 0 )); then status=1; fi; }
  fi
  exit "$status"
}
trap cleanup EXIT
xcrun simctl list runtimes --json > "$report_dir/runtimes.json"
runtime=$(python3 - "$report_dir/runtimes.json" <<'PY'
import json
import sys
with open(sys.argv[1]) as file:
    runtimes = [r for r in json.load(file)['runtimes']
                if r.get('isAvailable')
                and r['identifier'].startswith('com.apple.CoreSimulator.SimRuntime.iOS-')
                and ('supportedDeviceTypes' not in r or any(
                    device['identifier'] == 'com.apple.CoreSimulator.SimDeviceType.iPhone-16-Pro'
                    for device in r['supportedDeviceTypes']))]
if not runtimes:
    raise SystemExit('No available iPhone 16 Pro runtime; install one outside this check.')
print(max(runtimes, key=lambda r: tuple(map(int, r['version'].split('.'))))['identifier'])
PY
)
printf '%s\n' "$runtime" > "$report_dir/runtime.txt" || true
# XCTest runs on the runner's native architecture. Keep the
# app and Swift packages on the same slice; the separate preview build is universal.
simulator_arch=$(uname -m)
case "$simulator_arch" in
  arm64|x86_64) ;;
  *) printf 'Unsupported Simulator host architecture: %s\n' "$simulator_arch" >&2; exit 2 ;;
esac
device_name="Ledger CI $(uuidgen)"
device=$(xcrun simctl create "$device_name" com.apple.CoreSimulator.SimDeviceType.iPhone-16-Pro "$runtime")
next_phase xcodebuild
build_args=(
  -project GameJournal.xcodeproj -scheme "$scheme"
  -configuration Debug -destination "platform=iOS Simulator,id=$device"
  -clonedSourcePackagesDirPath build/ci/SourcePackages
  -disableAutomaticPackageResolution "${parallel_args[@]}"
  -enableCodeCoverage YES "${timeout_args[@]}"
  ARCHS="$simulator_arch" ONLY_ACTIVE_ARCH=YES
  CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=-
)
test_args=(
  -destination "platform=iOS Simulator,id=$device" -parallel-testing-enabled NO
)
test_status=0
case "$1" in
  --benchmark-build)
    xcodebuild "${build_args[@]}" -derivedDataPath build/ci/DerivedData build-for-testing
    runs=(build/ci/DerivedData/Build/Products/*.xctestrun)
    [[ ${#runs[@]} -eq 1 && -f "${runs[0]}" ]]
    xcodebuild -xctestrun "${runs[0]}" "${test_args[@]}" \
      -enumerate-tests -test-enumeration-style flat -test-enumeration-format json \
      -test-enumeration-output-path "$report_dir/test-inventory.json" test-without-building
    benchmark_metadata=build/ci/DerivedData/ledger-benchmark-meta.txt
    { git rev-parse HEAD; xcodebuild -version; printf '%s\n' "$runtime" "$simulator_arch"; } > "$benchmark_metadata"
    exit 0
    ;;
  --benchmark-run)
    # Use the single prebuilt candidate and original scheme's coverage
    # metadata in both arms, with fresh device and result bundle each time.
    benchmark_metadata=build/ci/DerivedData/ledger-benchmark-meta.txt
    [[ -f "$benchmark_metadata" ]] || { echo 'Run --benchmark-build first.' >&2; exit 2; }
    { git rev-parse HEAD; xcodebuild -version; printf '%s\n' "$runtime" "$simulator_arch"; } > "$report_dir/benchmark-meta.txt"
    cmp "$benchmark_metadata" "$report_dir/benchmark-meta.txt"
    xcodebuild "${build_args[@]}" -derivedDataPath build/ci/DerivedData \
      -resultBundlePath "$report_dir/TestResults.xcresult" test-without-building || test_status=$?
    ;;
  --build-bundle)
    mkdir -p "$2"
    xcodebuild "${build_args[@]}" -derivedDataPath build/ci/DerivedData build-for-testing
    mv build/ci/DerivedData/Build/Products "$2/Products"
    runs=("$2"/Products/*.xctestrun)
    [[ ${#runs[@]} -eq 1 && -f "${runs[0]}" ]]
    xcodebuild -xctestrun "${runs[0]}" "${test_args[@]}" \
      -enumerate-tests -test-enumeration-style flat -test-enumeration-format json \
      -test-enumeration-output-path "$report_dir/test-inventory.json" test-without-building
    python3 -B scripts/ci/ios_test_shards.py plan "$report_dir/test-inventory.json" "$2"
    xcodebuild -version > "$2/xcode-version.txt"
    cp "$report_dir/runtime.txt" "$2/"
    printf '%s\n' "$simulator_arch" > "$2/architecture.txt"
    git rev-parse HEAD > "$2/commit.txt"
    pwd -P > "$2/source-root.txt"
    exit 0
    ;;
  --shard-bundle)
    xcodebuild -version > "$report_dir/xcode-version.txt"
    cmp "$2/xcode-version.txt" "$report_dir/xcode-version.txt"
    cmp "$2/runtime.txt" "$report_dir/runtime.txt"
    [[ $(cat "$2/architecture.txt") == "$simulator_arch" ]]
    [[ $(cat "$2/commit.txt") == "$(git rev-parse HEAD)" ]]
    # Running a relocated .xctestrun directly loses the scheme's coverage
    # metadata. Run the same scheme against the transplanted build products
    # so Xcode can generate the original coverage report without compiling.
    mkdir -p "$2/DerivedData/Build"
    [[ ! -e "$2/DerivedData/Build/Products" ]]
    mv "$2/Products" "$2/DerivedData/Build/Products"
    selectors=()
    while IFS= read -r identifier; do
      [[ -n "$identifier" ]] || exit 1
      selectors+=("-only-testing:$identifier")
    done < "$2/shard-$3.txt"
    [[ ${#selectors[@]} -gt 0 ]]
    xcodebuild "${build_args[@]}" -derivedDataPath "$2/DerivedData" "${selectors[@]}" \
      -resultBundlePath "$report_dir/TestResults.xcresult" test-without-building || test_status=$?
    ;;
  *)
    test_action=test
    selection_flags=()
    if [[ "$1" == --disposable-host && ${IOS_TEST_SELECTION_MODE:-off} != off ]]; then
      source scripts/ci/ios-test-selection-plan.sh
      prepare_test_selection
    fi
    # The conditional expansion also works with Bash 3.2 + set -u and an empty array.
    xcodebuild "${build_args[@]}" -derivedDataPath build/ci/DerivedData \
      ${selection_flags[@]+"${selection_flags[@]}"} \
      -resultBundlePath "$report_dir/TestResults.xcresult" "$test_action" || test_status=$?
    if [[ ${IOS_TEST_SELECTION_MODE:-off} != off ]]; then
      printf '%s\n' "$test_status" > "$report_dir/xcodebuild-status.txt"
    fi
    ;;
esac
# A failed test can still have useful results and coverage. Attempt each
# export independently, but never validate a failed or incomplete shard.
result="$report_dir/TestResults.xcresult"
if (( test_status == 0 )); then
  next_phase coverage-export
elif [[ ! -d "$result" ]]; then
  exit "$test_status"
fi
export_status=0
if [[ -d "$result" ]]; then
  xcrun xcresulttool get test-results summary --path "$result" > "$report_dir/summary.json" || export_status=$?
  xcrun xcresulttool get test-results tests --path "$result" > "$report_dir/executed-tests.json" || export_status=$?
fi
xcrun xccov view --report --json "$result" > "$report_dir/coverage.json" || export_status=$?
if (( test_status != 0 )); then exit "$test_status"; fi
if (( export_status != 0 )); then exit "$export_status"; fi
if [[ "$1" == --shard-bundle ]]; then
  python3 -B scripts/ci/ios_test_shards.py export "$2" "$3" "$report_dir"
fi
