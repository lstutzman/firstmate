#!/usr/bin/env bash
# Contract tests for bin/fm-progress-lib.sh and the gate tools that use it
# (bin/fm-lint.sh, bin/fm-test-run.sh): one start line naming the expected
# runtime, then a progress line at the FM_PROGRESS_SECS interval, until the
# tool stops it. FLEET-583.
# shellcheck disable=SC2016,SC2094 # Inner shells expand their own variables; the tests deliberately wait on the log the child writes.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-progress)

# Every wait below is on a condition under a bounded timeout, never a fixed
# sleep, so a loaded host slows the test without failing it.
test_library_prints_start_line_then_progress_lines() {
  local err="$TMP_ROOT/lib.err" final="$TMP_ROOT/lib.final"
  FM_PROGRESS_SECS=1 bash -c '
    . "$1/bin/fm-progress-lib.sh"
    fm_progress_detail() { printf "2 of 5 done"; }
    fm_progress_start demo-tool "about 9s"
    n=0
    until [ "$(grep -c "^demo-tool: still running, " "$2")" -ge 2 ]; do
      n=$((n + 1)); [ "$n" -le 600 ] || exit 3
      sleep 0.1
    done
    heartbeat=$FM_PROGRESS_PID
    fm_progress_stop
    wait "$heartbeat" 2>/dev/null
    kill -0 "$heartbeat" 2>/dev/null && exit 4
    grep -c "^demo-tool: still running, " "$2" >"$3"
  ' _ "$ROOT" "$err" "$final" 2>"$err" || fail "progress library run failed: $(cat "$err")"
  grep -Eq "^demo-tool: started 20[0-9-]+T[0-9:]+Z UTC, expected runtime about 9s, progress line every 1s\$" "$err" || fail "no start line with the expected runtime"
  [ "$(cat "$final")" -ge 2 ] || fail "fewer than two progress lines before fm_progress_stop: $(cat "$err")"
  grep -Eq "still running, [0-9]+s elapsed, expected about 9s; 2 of 5 done" "$err" || fail "progress line lost elapsed time, expected runtime or detail"
  # The heartbeat had exited when the count was taken, so any line after it is a line after stop.
  [ "$(grep -c '^demo-tool: still running, ' "$err")" = "$(cat "$final")" ] || fail "progress lines continued after fm_progress_stop: $(cat "$err")"
  pass "fm-progress-lib.sh: one start line, a progress line per interval, none after stop"
}

test_library_heartbeat_exits_with_its_caller() {
  local err="$TMP_ROOT/orphan.err" pidfile="$TMP_ROOT/orphan.pid" pid i
  { FM_PROGRESS_SECS=1 bash -c '
    . "$1/bin/fm-progress-lib.sh"
    fm_progress_start orphan-tool "about 1s"
    printf "%s\n" "$FM_PROGRESS_PID" >"$2"
    kill -KILL $$
  ' _ "$ROOT" "$pidfile" 2>"$err"; } 2>/dev/null
  pid=$(cat "$pidfile")
  i=0
  while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 300 ]; do
    i=$((i + 1))
    sleep 0.2
  done
  ! kill -0 "$pid" 2>/dev/null || { kill "$pid" 2>/dev/null; fail "heartbeat outlived its killed caller"; }
  pass "fm-progress-lib.sh: the heartbeat exits when its caller is killed"
}

test_library_stop_releases_captured_output() {
  local out
  # With a 120 s interval, a heartbeat that held the pipe would make this
  # capture wait 120 s; the bounded wait fails the test long before that.
  out=$(FM_PROGRESS_SECS=120 timeout 60 bash -c '
    . "$1/bin/fm-progress-lib.sh"
    fm_progress_start capture-tool "about 1s"
    fm_progress_stop
    echo finished
  ' _ "$ROOT" 2>&1) || fail "captured run did not finish in 60s: $out"
  case "$out" in *finished*) ;; *) fail "captured run lost its output: $out" ;; esac
  pass "fm-progress-lib.sh: fm_progress_stop releases a captured caller's output at once"
}

test_test_runner_prints_start_and_progress_lines() {
  local tree="$TMP_ROOT/runner" err="$TMP_ROOT/runner.err" rc
  mkdir -p "$tree/bin" "$tree/tests"
  cp "$ROOT/bin/fm-test-run.sh" "$ROOT/bin/fm-progress-lib.sh" "$ROOT/bin/fm-timeout-lib.sh" "$tree/bin/"
  cp "$ROOT"/tests/git-config-helpers.sh "$tree/tests/"
  # The fixture runs until the runner's own stderr shows a progress line.
  printf '#!/usr/bin/env bash\nn=0\nuntil grep -q "still running" "$FM_PROGRESS_FIXTURE_ERR"; do\n  n=$((n + 1)); [ "$n" -le 600 ] || exit 3\n  sleep 0.1\ndone\necho "ok - slow fixture"\n' >"$tree/tests/slow.test.sh"
  chmod +x "$tree/tests/slow.test.sh"
  # Fixture timing hints: one hinted script (7000 ms), so the start line must say
  # about 7s and 0 without a hint.
  printf 'path\tduration_ms\ntests/slow.test.sh\t7000\n' >"$tree/tests/fm-test-ci-timings.tsv"
  (cd "$tree" && FM_PROGRESS_FIXTURE_ERR="$err" FM_PROGRESS_SECS=1 bin/fm-test-run.sh tests/slow.test.sh) >"$TMP_ROOT/runner.out" 2>"$err"
  rc=$?
  expect_code 0 "$rc" "runner fixture run failed: $(cat "$err")"
  grep -Eq "^fm-test-run.sh: started .* expected runtime about 7s of recorded CI time for 1 scripts \(serial total, 1 job\(s\), 0 without a hint\)" "$err" || fail "runner printed no start line with an expected runtime"
  grep -Eq "^fm-test-run.sh: still running, [0-9]+s elapsed, .*; 0 of 1 scripts finished" "$err" || fail "runner printed no progress line"
  pass "fm-test-run.sh: start line with the expected runtime, progress lines while a script runs"
}

test_lint_prints_start_and_progress_lines() {
  local tree="$TMP_ROOT/lint" err="$TMP_ROOT/lint.err" real rc
  real=$(command -v shellcheck) || { pass "fm-lint.sh progress: skipped, ShellCheck not on PATH"; return 0; }
  mkdir -p "$tree/bin" "$tree/shim"
  cp "$ROOT/bin/fm-lint.sh" "$ROOT/bin/fm-progress-lib.sh" "$tree/bin/"
  cp "$ROOT/bin/fm-timeout-lib.sh" "$tree/bin/" 2>/dev/null || true
  printf '#!/usr/bin/env bash\necho ok\n' >"$tree/tests-target.sh"
  # A ShellCheck shim that holds the one root open until lint's stderr shows a
  # progress line, then runs the real ShellCheck.
  printf '#!/usr/bin/env bash\nif [ "${1:-}" != --version ]; then\n  n=0\n  until grep -q "still running" "$FM_PROGRESS_FIXTURE_ERR"; do\n    n=$((n + 1)); [ "$n" -le 600 ] || exit 3\n    sleep 0.1\n  done\nfi\nexec "%s" "$@"\n' "$real" >"$tree/shim/shellcheck"
  chmod +x "$tree/shim/shellcheck"
  (cd "$tree" && env -u FM_LINT_CACHE_DIR PATH="$tree/shim:$PATH" FM_PROGRESS_FIXTURE_ERR="$err" FM_PROGRESS_SECS=1 FM_LINT_ROOT_CGROUP_MIB=off bin/fm-lint.sh tests-target.sh) >"$TMP_ROOT/lint.out" 2>"$err"
  rc=$?
  case "$rc" in
    0|1) ;;
    *) fail "lint fixture run exited $rc: $(cat "$err")" ;;
  esac
  grep -Eq "^fm-lint.sh: started .* expected runtime up to [0-9]+ minutes for the full set on [0-9]+ workers \(this run: 1 roots\)" "$err" || fail "lint printed no start line with an expected runtime"
  grep -Eq "^fm-lint.sh: still running, [0-9]+s elapsed, .*; 0 of 1 roots finished\$" "$err" || fail "lint printed no progress line with its roots count: $(cat "$err")"
  pass "fm-lint.sh: start line with the expected runtime, progress lines while a root runs"
}

test_library_prints_start_line_then_progress_lines
test_library_heartbeat_exits_with_its_caller
test_library_stop_releases_captured_output
test_test_runner_prints_start_and_progress_lines
test_lint_prints_start_and_progress_lines
