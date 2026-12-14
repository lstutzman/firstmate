#!/usr/bin/env bash
# Contract tests for bin/fm-ci-hang-watch.sh and the progress journal that
# bin/fm-test-run.sh writes for it (FLEET-474, FLEET-436).
#
# A CI job cancelled at its time limit leaves no verdict. These tests pin the two
# records a later always() step reads: the script the runner was running, and
# the process tree a detached watcher last sampled.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

WATCH="$ROOT/bin/fm-ci-hang-watch.sh"
RUNNER="$ROOT/bin/fm-test-run.sh"
assert_present "$WATCH" "bin/fm-ci-hang-watch.sh is missing"
[ -x "$WATCH" ] || fail "bin/fm-ci-hang-watch.sh must be executable"

TMP_ROOT=$(fm_test_tmproot fm-ci-hang-watch)

# A fixture repo that holds a copy of the runner and two tiny scripts, so the
# runner can be killed mid-script without touching the real suite.
make_fixture() {  # <repo>
  local repo=$1
  mkdir -p "$repo/bin" "$repo/tests"
  cp "$RUNNER" "$repo/bin/fm-test-run.sh"
  cp "$ROOT/tests/git-config-helpers.sh" "$repo/tests/git-config-helpers.sh"
  printf '#!/usr/bin/env bash\necho ok\n' >"$repo/tests/fine.test.sh"
  printf '#!/usr/bin/env bash\necho started\nexec sleep 4\n' >"$repo/tests/stuck.test.sh"
  git -C "$repo" init -q . || fail "could not initialise the fixture repo"
}

test_journal_pairs_a_finished_script() {
  local repo="$TMP_ROOT/clean" journal="$TMP_ROOT/clean.tsv" out
  make_fixture "$repo"
  out=$(FM_TEST_PROGRESS_FILE="$journal" bash "$repo/bin/fm-test-run.sh" tests/fine.test.sh 2>&1) \
    || fail "fixture run failed: $out"
  [ "$(cut -f1,3 "$journal" | tr '\t' ' ')" = "$(printf 'begin tests/fine.test.sh\nend tests/fine.test.sh')" ] \
    || fail "journal must hold one begin and one end line for the script: $(cat "$journal")"
  pass "the runner journals a finished script as a begin and an end line"
}

test_journal_unset_writes_nothing() {
  local repo="$TMP_ROOT/unset" out
  make_fixture "$repo"
  out=$(env -u FM_TEST_PROGRESS_FILE bash "$repo/bin/fm-test-run.sh" tests/fine.test.sh 2>&1) \
    || fail "fixture run failed: $out"
  [ -z "$(find "$repo" -name '*.tsv' -print)" ] || fail "an unset journal path must write no file"
  pass "the runner writes no journal unless FM_TEST_PROGRESS_FILE is set"
}

test_killed_runner_names_the_script() {
  local repo="$TMP_ROOT/killed" dir="$TMP_ROOT/killed-hw" line out
  make_fixture "$repo"
  line=$("$WATCH" start "$dir" 1) || fail "start failed"
  [ "$line" = "FM_TEST_PROGRESS_FILE=$dir/progress.tsv" ] || fail "start printed an unexpected line: $line"
  # Kill the runner the way a cancelled job does: no trap gets to run.
  (
    export FM_TEST_PROGRESS_FILE="$dir/progress.tsv"
    timeout -s KILL 2 bash "$repo/bin/fm-test-run.sh" tests/fine.test.sh tests/stuck.test.sh
  ) >"$TMP_ROOT/killed.out" 2>&1
  out=$("$WATCH" report "$dir") || fail "report must exit 0"
  case "$out" in
    *"FM_CI_RUNNING script=tests/stuck.test.sh elapsed_s="*) ;;
    *) fail "report must name the script that was running: $out" ;;
  esac
  case "$out" in
    *"FM_CI_RUNNING script=tests/fine.test.sh"*) fail "a finished script must not be reported as running: $out" ;;
  esac
  case "$out" in
    *"Last process tree sample:"*"sampled_at="*) ;;
    *) fail "report must carry the last process tree sample: $out" ;;
  esac
  pass "a killed runner leaves the running script and a process tree in the report"
}

# The report also lands in <dir>/report.txt, so an artifact upload keeps what a
# cancelled job's log may never store (FLEET-594).
test_report_is_saved_for_an_artifact() {
  local repo="$TMP_ROOT/saved" dir="$TMP_ROOT/saved-hw" out
  make_fixture "$repo"
  "$WATCH" start "$dir" 1 >/dev/null || fail "start failed"
  FM_TEST_PROGRESS_FILE="$dir/progress.tsv" \
    timeout -s KILL 2 bash "$repo/bin/fm-test-run.sh" tests/stuck.test.sh \
    >"$TMP_ROOT/saved.out" 2>&1
  out=$("$WATCH" report "$dir") || fail "report must exit 0"
  [ -s "$dir/report.txt" ] || fail "report must save report.txt in the directory"
  [ "$(cat "$dir/report.txt")" = "$out" ] || fail "report.txt must hold exactly what report printed"
  case "$(cat "$dir/report.txt")" in
    *"FM_CI_RUNNING script=tests/stuck.test.sh elapsed_s="*) ;;
    *) fail "report.txt must name the running script: $(cat "$dir/report.txt")" ;;
  esac
  pass "report saves what it printed to report.txt"
}

test_report_stops_the_watcher() {
  local dir="$TMP_ROOT/stop-hw" pid i
  "$WATCH" start "$dir" 1 >/dev/null || fail "start failed"
  for i in 1 2 3 4 5; do
    [ -s "$dir/watch.pid" ] && break
    sleep 1
  done
  pid=$(cat "$dir/watch.pid")
  kill -0 "$pid" 2>/dev/null || fail "the watcher must be running after start (pid $pid)"
  "$WATCH" report "$dir" >/dev/null || fail "report must exit 0"
  for i in 1 2 3 4 5; do
    kill -0 "$pid" 2>/dev/null || break
    sleep 1
  done
  ! kill -0 "$pid" 2>/dev/null || fail "report must stop the watcher (pid $pid still runs)"
  pass "report stops the detached watcher"
}

test_report_without_a_journal() {
  local dir="$TMP_ROOT/none-hw" out
  mkdir -p "$dir"
  out=$("$WATCH" report "$dir") || fail "report must exit 0 with no records"
  case "$out" in
    *"FM_CI_RUNNING unknown"*"No process tree sample was recorded."*) ;;
    *) fail "report must say that nothing was recorded: $out" ;;
  esac
  pass "report with no records says so instead of failing"
}

test_rejects_bad_usage() {
  local rc
  "$WATCH" bogus >/dev/null 2>&1 && rc=0 || rc=$?
  [ "$rc" -eq 2 ] || fail "an unknown subcommand must exit 2, got $rc"
  "$WATCH" start "$TMP_ROOT/bad-hw" 0 >/dev/null 2>&1 && rc=0 || rc=$?
  [ "$rc" -eq 2 ] || fail "a zero interval must exit 2, got $rc"
  pass "bad usage exits 2"
}

test_journal_pairs_a_finished_script
test_journal_unset_writes_nothing
test_killed_runner_names_the_script
test_report_is_saved_for_an_artifact
test_report_stops_the_watcher
test_report_without_a_journal
test_rejects_bad_usage
