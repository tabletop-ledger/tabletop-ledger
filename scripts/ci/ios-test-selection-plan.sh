# Called only by ios-tests.sh for the exact merge queue commit. The default
# action is always unfiltered "test"; only a validated inventory can add flags.
prepare_test_selection() {
  local selector="scripts/ci/ios_test_selector.py" decision
  local -a plan_args runs
  plan_args=(--base "${IOS_TEST_BASE_SHA:-}" --head "${IOS_TEST_HEAD_SHA:-}"
    --mode "${IOS_TEST_SELECTION_MODE:-shadow}" --output "$report_dir/selection.json"
    --selectors "$report_dir/selected-tests.txt")
  if ! decision=$(python3 -B "$selector" plan "${plan_args[@]}"); then
    record_selection_fallback "Impact planning command failed; run full suite"
    return 0
  fi
  if ! validate_selection_plan_mode "$decision" || [[ "$decision" == selected ]]; then
    record_selection_fallback "Malformed initial plan; run full suite"
    return 0
  fi
  [[ "$decision" == candidate ]] || return 0

  # Compile once and enumerate the enabled Xcode scheme. Use the same scheme
  # and same derived data for test-without-building to retain coverage metadata.
  xcodebuild "${build_args[@]}" -derivedDataPath build/ci/DerivedData build-for-testing
  test_action=test-without-building
  runs=(build/ci/DerivedData/Build/Products/*.xctestrun)
  # Enumeration must describe the one original destination; do not enable
  # simulator clones for metadata discovery even if future CI uses workers.
  if [[ ${#runs[@]} -ne 1 || ! -f "${runs[0]}" ]] || ! xcodebuild -xctestrun "${runs[0]}" \
    -destination "platform=iOS Simulator,id=$device" -parallel-testing-enabled NO \
    -enumerate-tests -test-enumeration-style flat -test-enumeration-format json \
    -test-enumeration-output-path "$report_dir/test-inventory.json" test-without-building; then
    echo "Inventory unavailable; run full suite." >&2
    # An absent/invalid inventory makes the Python plan record why it fell back.
    rm -f "$report_dir/test-inventory.json"
  fi
  if ! decision=$(python3 -B "$selector" plan "${plan_args[@]}" --inventory "$report_dir/test-inventory.json"); then
    record_selection_fallback "Inventory planning command failed; run full suite"
    return 0
  fi
  if ! validate_selection_plan_mode "$decision" || [[ "$decision" == candidate ]]; then
    record_selection_fallback "Malformed final plan; run full suite"
    return 0
  fi
  if [[ "$decision" == selected ]]; then
    # Defense in depth: never execute flags if the plan/flag file is stale,
    # corrupt, or disagrees with the selector's reported mode.
    if ! python3 -B - "$report_dir/selection.json" "$report_dir/selected-tests.txt" <<'PY_PLAN'
import json, pathlib, re, sys
plan = json.loads(pathlib.Path(sys.argv[1]).read_text())
flags = pathlib.Path(sys.argv[2]).read_text().splitlines()
if (plan["execution"] != "selected" or plan["selected"] != flags or not flags
    or len(set(flags)) != len(flags)
    or not all(re.fullmatch(r"GameJournal(?:UI)?Tests/\w+/test\w+", flag) for flag in flags)):
    raise SystemExit("Invalid plan or flag file")
PY_PLAN
    then
      record_selection_fallback "Malformed or inconsistent selected plan; run full suite"
      return 0
    fi
    while IFS= read -r identifier; do
      [[ -n "$identifier" ]] || return 1
      selection_flags+=("-only-testing:$identifier")
    done < "$report_dir/selected-tests.txt"
    [[ ${#selection_flags[@]} -gt 0 ]] || return 1
  fi
}

record_selection_fallback() {
  # Use a tiny independent writer even if the selector module failed to load.
  echo "$1" >&2
  python3 -B - "$report_dir/selection.json" "$1" "${IOS_TEST_BASE_SHA:-}" "${IOS_TEST_HEAD_SHA:-}" "${IOS_TEST_SELECTION_MODE:-}" <<'PY_PLAN'
import json, pathlib, sys
path, reason, base, head, mode = sys.argv[1:]
pathlib.Path(path).write_text(json.dumps({"schema_version":1, "execution":"full", "reason":reason,
    "base_sha":base, "head_sha":head, "requested_mode":mode, "selected":[], "omitted":[], "changes":[], "groups":[]})+"\n")
PY_PLAN
  : > "$report_dir/selected-tests.txt"
}

validate_selection_plan_mode() {
  python3 -B - "$report_dir/selection.json" "$1" <<'PY_PLAN'
import json, pathlib, sys
plan = json.loads(pathlib.Path(sys.argv[1]).read_text())
if (sys.argv[2] not in {"candidate", "full", "selected"}
    or plan["execution"] != sys.argv[2] or not isinstance(plan["reason"], str)
    or not isinstance(plan["selected"], list) or not isinstance(plan["omitted"], list)):
    raise SystemExit("Malformed mode or plan")
PY_PLAN
}
