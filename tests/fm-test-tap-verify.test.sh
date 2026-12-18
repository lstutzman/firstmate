#!/usr/bin/env bash
# Behavior tests for bin/fm-test-tap-verify.sh: a TAP-planned suite that
# finishes cleanly passes; an early exit 0, a not-ok line, a nonzero status,
# or an ok-count that disagrees with the plan must fail. This is the
# completeness check that replaced hard-coded ok-counts in the stock macOS
# Bash CI job.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

VERIFY="$ROOT/bin/fm-test-tap-verify.sh"
TMP_ROOT=$(fm_test_tmproot fm-test-tap-verify)
assert_present "$VERIFY" "bin/fm-test-tap-verify.sh is missing"

write_suite() {  # <path> <body>
  printf '%s\n' '#!/usr/bin/env bash' 'set -u' "$2" > "$1"
}

run_verify() {  # <suite> -> prints merged output; returns helper status
  "$BASH" "$VERIFY" "$1" 2>&1
}

test_correct_suite_passes() {
  local suite out rc=0
  suite="$TMP_ROOT/ok.sh"
  write_suite "$suite" '
printf "1..1\n"
printf "ok - good\n"
printf "FM_TEST_COMPLETE\n"
'
  out=$(run_verify "$suite") || rc=$?
  [ "$rc" -eq 0 ] || fail "a complete matching suite must pass, got exit $rc: $out"
  assert_contains "$out" "ok - good" "the helper hid the suite's ok line"
  assert_contains "$out" "1 planned, 1 ok, complete, exit 0" \
    "the helper did not confirm a matching plan"
  assert_not_contains "$out" "::error::" \
    "a passing suite must not print ::error::: $out"
  pass "a complete matching suite passes"
}

test_early_exit_zero_fails() {
  local suite out rc=0
  suite="$TMP_ROOT/early.sh"
  write_suite "$suite" '
printf "1..3\n"
printf "ok - one\n"
printf "ok - two\n"
exit 0
'
  out=$(run_verify "$suite") || rc=$?
  [ "$rc" -ne 0 ] || fail "an early exit 0 must fail the helper: $out"
  assert_contains "$out" "without a single FM_TEST_COMPLETE" \
    "an early exit 0 must name the missing completion marker: $out"
  pass "an early exit 0 fails even when some ok lines printed"
}

test_not_ok_fails_even_with_exit_zero() {
  local suite out rc=0
  suite="$TMP_ROOT/not-ok.sh"
  write_suite "$suite" '
printf "1..1\n"
printf "not ok - boom\n"
printf "ok - misleading\n"
printf "FM_TEST_COMPLETE\n"
exit 0
'
  out=$(run_verify "$suite") || rc=$?
  [ "$rc" -ne 0 ] || fail "a not-ok line with exit 0 must fail: $out"
  assert_contains "$out" "not-ok" "a not-ok line must be named: $out"
  pass "a not-ok line fails even when the suite exits 0"
}

test_nonzero_exit_fails() {
  local suite out rc=0
  suite="$TMP_ROOT/nonzero.sh"
  write_suite "$suite" '
printf "1..1\n"
printf "ok - good\n"
printf "FM_TEST_COMPLETE\n"
exit 7
'
  out=$(run_verify "$suite") || rc=$?
  [ "$rc" -ne 0 ] || fail "a nonzero suite status must fail the helper: $out"
  assert_contains "$out" "exited 7" "a nonzero status must be reported: $out"
  pass "a nonzero process status fails even with a matching TAP plan"
}

test_ok_count_mismatch_fails() {
  local suite out rc=0
  suite="$TMP_ROOT/mismatch.sh"
  write_suite "$suite" '
printf "1..2\n"
printf "ok - only-one\n"
printf "FM_TEST_COMPLETE\n"
'
  out=$(run_verify "$suite") || rc=$?
  [ "$rc" -ne 0 ] || fail "planned 2 / ok 1 must fail: $out"
  assert_contains "$out" "planned 2 ok lines, got 1" \
    "an ok-count mismatch must be reported: $out"
  pass "planned count must equal the number of ok lines"
}

test_fm_test_run_declares_plan_from_names() {
  local suite out rc=0
  suite="$TMP_ROOT/lib-run.sh"
  cat > "$suite" <<EOF
#!/usr/bin/env bash
set -u
# shellcheck disable=SC1091
. "$ROOT/tests/lib.sh"
test_alpha() { pass "alpha"; }
test_beta() { pass "beta"; }
fm_test_run test_alpha test_beta
EOF
  out=$(run_verify "$suite") || rc=$?
  [ "$rc" -eq 0 ] || fail "fm_test_run suite must pass the helper, got exit $rc: $out"
  assert_contains "$out" "1..2" "fm_test_run must print a plan derived from its names"
  assert_contains "$out" "ok - alpha" "fm_test_run lost the first test"
  assert_contains "$out" "ok - beta" "fm_test_run lost the second test"
  assert_contains "$out" "FM_TEST_COMPLETE" "fm_test_run must print the completion marker"
  assert_contains "$out" "2 planned, 2 ok, complete, exit 0" \
    "the helper must accept an fm_test_run plan"
  pass "fm_test_run derives N from the registered names"
}

test_fm_test_run_early_function_exit_fails() {
  local suite out rc=0
  suite="$TMP_ROOT/lib-early.sh"
  cat > "$suite" <<EOF
#!/usr/bin/env bash
set -u
# shellcheck disable=SC1091
. "$ROOT/tests/lib.sh"
test_alpha() { pass "alpha"; exit 0; }
test_beta() { pass "beta"; }
fm_test_run test_alpha test_beta
EOF
  out=$(run_verify "$suite") || rc=$?
  [ "$rc" -ne 0 ] || fail "a test function that exits 0 early must fail completeness: $out"
  assert_contains "$out" "without a single FM_TEST_COMPLETE" \
    "early function exit must name the missing completion marker: $out"
  pass "a test function that exits 0 before later tests fail completeness"
}

test_fm_test_run_calls_the_after_case_hook_after_every_case() {
  local suite out rc=0
  suite="$TMP_ROOT/lib-after.sh"
  cat > "$suite" <<EOF
#!/usr/bin/env bash
set -u
# shellcheck disable=SC1091
. "$ROOT/tests/lib.sh"
test_alpha() { pass "alpha"; }
test_beta() { pass "beta"; }
fm_test_after_case() { printf 'after\n'; }
fm_test_run test_alpha test_beta
EOF
  out=$(bash "$suite" 2>&1) || rc=$?
  [ "$rc" -eq 0 ] || fail "a suite with an after-case hook must pass, got exit $rc: $out"
  [ "$out" = $'1..2\nok - alpha\nafter\nok - beta\nafter\nFM_TEST_COMPLETE' ] \
    || fail "fm_test_run must call fm_test_after_case once after every case, last included: $out"

  suite="$TMP_ROOT/lib-after-fail.sh"
  cat > "$suite" <<EOF
#!/usr/bin/env bash
set -u
# shellcheck disable=SC1091
. "$ROOT/tests/lib.sh"
test_alpha() { pass "alpha"; }
test_beta() { pass "beta"; }
fm_test_after_case() { fail "teardown: alpha left a process running"; }
fm_test_run test_alpha test_beta
EOF
  rc=0
  out=$(run_verify "$suite") || rc=$?
  [ "$rc" -ne 0 ] || fail "an after-case hook that fails must fail the suite: $out"
  assert_contains "$out" "not ok - teardown: alpha left a process running" \
    "the failing hook's reason must reach the output: $out"
  assert_not_contains "$out" "ok - beta" "a failing after-case hook must stop the run before the next case: $out"
  pass "fm_test_run calls fm_test_after_case after every case, and its failure fails the suite"
}

test_fm_test_run_concurrent_runs_cases_together_and_replays_in_plan_order() {
  local suite out rc=0
  suite="$TMP_ROOT/lib-concurrent.sh"
  # Each case waits for the other's marker, so the suite can only pass when two
  # cases run at the same moment; the bound only ends a serial run's wait.
  cat > "$suite" <<EOF
#!/usr/bin/env bash
set -u
# shellcheck disable=SC1091
. "$ROOT/tests/lib.sh"
meet() {  # <mine> <theirs>
  local i=0
  : > "$TMP_ROOT/meet-\$1"
  while [ ! -e "$TMP_ROOT/meet-\$2" ]; do
    i=\$((i + 1))
    [ "\$i" -lt 100 ] || fail "\$1 never saw \$2 running"
    sleep 0.1
  done
}
test_alpha() { meet alpha beta; pass "alpha"; }
test_beta() { meet beta alpha; pass "beta"; }
test_gamma() { pass "gamma"; }
fm_test_run_concurrent 2 test_alpha test_beta test_gamma
EOF
  rm -f "$TMP_ROOT"/meet-alpha "$TMP_ROOT"/meet-beta
  out=$(run_verify "$suite") || rc=$?
  [ "$rc" -eq 0 ] || fail "two cases that wait for each other must pass when run concurrently, got exit $rc: $out"
  assert_contains "$out" "3 planned, 3 ok, complete, exit 0" "the concurrent suite did not keep its plan and marker: $out"
  [ "$(printf '%s\n' "$out" | grep -n '^ok - ' | cut -d: -f2- | tr '\n' ' ')" = "ok - alpha ok - beta ok - gamma " ] \
    || fail "concurrent cases must replay their ok lines in plan order: $out"
  pass "fm_test_run_concurrent runs cases at the same time and replays them in plan order"
}

test_fm_test_run_concurrent_failed_case_fails_the_suite() {
  local suite out rc=0
  suite="$TMP_ROOT/lib-concurrent-fail.sh"
  cat > "$suite" <<EOF
#!/usr/bin/env bash
set -u
# shellcheck disable=SC1091
. "$ROOT/tests/lib.sh"
test_alpha() { pass "alpha"; }
test_beta() { fail "beta broke"; }
test_gamma() { sleep 0.3; pass "gamma"; }
fm_test_run_concurrent 3 test_alpha test_beta test_gamma
EOF
  out=$(run_verify "$suite") || rc=$?
  [ "$rc" -ne 0 ] || fail "a concurrent suite with a failing case must fail: $out"
  assert_contains "$out" "not ok - beta broke" "the failing case's reason must reach the output: $out"
  assert_contains "$out" "ok - alpha" "a case before the failure keeps its ok line: $out"
  assert_not_contains "$out" "ok - gamma" "the suite must stop at the first failed case: $out"
  pass "fm_test_run_concurrent fails the suite at the first failed case in plan order"
}

test_fm_test_run_concurrent_never_runs_more_than_three_cases() {
  local suite out rc=0 seen
  suite="$TMP_ROOT/lib-concurrent-cap.sh"
  seen="$TMP_ROOT/cap-seen"
  rm -rf "$seen"; mkdir -p "$seen"
  # Each case registers itself, counts the cases registered at that moment and
  # records the highest count; the first three hold the slots long enough for a
  # fourth to start if the request for 8 were honoured.
  cat > "$suite" <<EOF
#!/usr/bin/env bash
set -u
# shellcheck disable=SC1091
. "$ROOT/tests/lib.sh"
slot() {  # <n>
  local n=\$1 live
  : > "$seen/live-\$n"
  live=\$(find "$seen" -name 'live-*' | wc -l | tr -d '[:space:]')
  printf '%s\n' "\$live" >> "$seen/counts"
  sleep 0.5
  rm -f "$seen/live-\$n"
  pass "slot \$n"
}
test_one() { slot 1; }
test_two() { slot 2; }
test_three() { slot 3; }
test_four() { slot 4; }
test_five() { slot 5; }
fm_test_run_concurrent 8 test_one test_two test_three test_four test_five
EOF
  out=$(run_verify "$suite") || rc=$?
  [ "$rc" -eq 0 ] || fail "a capped concurrent suite must pass, got exit $rc: $out"
  [ "$(sort -n "$seen/counts" | tail -1)" = 3 ] \
    || fail "a request for 8 jobs must run exactly 3 cases at once, counts: $(tr '\n' ' ' < "$seen/counts")"
  pass "fm_test_run_concurrent runs at most three cases at once, whatever is requested"
}

test_failure_prints_error_annotation() {
  local suite out rc=0
  suite="$TMP_ROOT/gha.sh"
  write_suite "$suite" 'exit 0'
  # Capture the helper's stdout and stderr so a passing self-test does not
  # leak ::error:: into the CI log.
  out=$(run_verify "$suite") || rc=$?
  [ "$rc" -ne 0 ] || fail "a suite with no plan must fail: $out"
  assert_contains "$out" "::error::" "a completeness failure must emit an error annotation: $out"
  pass "a completeness failure prints an error annotation"
}

test_correct_suite_passes
test_early_exit_zero_fails
test_not_ok_fails_even_with_exit_zero
test_nonzero_exit_fails
test_ok_count_mismatch_fails
test_fm_test_run_declares_plan_from_names
test_fm_test_run_early_function_exit_fails
test_fm_test_run_calls_the_after_case_hook_after_every_case
test_failure_prints_error_annotation
test_fm_test_run_concurrent_runs_cases_together_and_replays_in_plan_order
test_fm_test_run_concurrent_failed_case_fails_the_suite
test_fm_test_run_concurrent_never_runs_more_than_three_cases
