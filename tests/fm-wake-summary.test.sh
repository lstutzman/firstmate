#!/usr/bin/env bash
# tests/fm-wake-summary.test.sh - behavior tests for bin/fm-wake-summary.sh (the
# per-wake verdict classifier) and for bin/fm-wake-drain.sh --summary with its
# opt-in auto-acknowledge (config/wake-auto-ack). The real scripts run over crafted
# queue rows and status logs; bin/fm-crew-state.sh and bin/fm-office.sh are replaced
# through the classifier's two documented seams so the cases stay hermetic.
set -u

# shellcheck source=tests/wake-helpers.sh
. "$(dirname "${BASH_SOURCE[0]}")/wake-helpers.sh"

DRAIN="$ROOT/bin/fm-wake-drain.sh"
SUMMARY="$ROOT/bin/fm-wake-summary.sh"

TMP_ROOT=$(fm_test_tmproot fm-wake-summary-tests)

# The drain's BRANCH OUTCOMES section stays out of these homes (same posture as the
# other drain presentation suites).
mkdir -p "$TMP_ROOT/config"
: > "$TMP_ROOT/config/supervision-host-off"
export FM_CONFIG_OVERRIDE="$TMP_ROOT/config"

# A crew-state stub: prints the line named by <state>/.fake-crew-state.<task>, or
# "state: unknown" when none.
STUB_DIR="$TMP_ROOT/stubs"
mkdir -p "$STUB_DIR"
cat > "$STUB_DIR/crew-state" <<'SH'
#!/usr/bin/env bash
f="${FM_STATE_OVERRIDE:?}/.fake-crew-state.$1"
if [ -f "$f" ]; then cat "$f"; else echo "state: unknown · source: none · no metadata for $1"; fi
SH
cat > "$STUB_DIR/office" <<'SH'
#!/usr/bin/env bash
# office stub: `starts-handled <officer>` succeeds when <state>/.fake-starts-handled.<officer> exists.
[ "${1:-}" = starts-handled ] && [ -f "${FM_STATE_OVERRIDE:?}/.fake-starts-handled.${2:-}" ]
SH
chmod +x "$STUB_DIR/crew-state" "$STUB_DIR/office"
export FM_WAKE_SUMMARY_CREW_STATE="$STUB_DIR/crew-state"
export FM_WAKE_SUMMARY_OFFICE="$STUB_DIR/office"

crew_state() { # <state> <task> <line>
  printf '%s\n' "$3" > "$1/.fake-crew-state.$2"
}

# row <seq> <kind> <key> <payload>: one queue row as the drain hands it to the classifier.
row() { printf '1794000000\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4"; }

# classify <state> <rows> [<annotations>]: the classifier's output and exit status.
classify() {
  local state=$1 rows=$2 ann=${3:-}
  if [ -n "$ann" ]; then
    printf '%s\n' "$rows" | FM_STATE_OVERRIDE="$state" "$SUMMARY" --annotations <(printf '%s\n' "$ann")
  else
    printf '%s\n' "$rows" | FM_STATE_OVERRIDE="$state" "$SUMMARY"
  fi
}

annotation() { # <status-key> <line>
  printf 'wake annotation: latest wake-EVENT observed at drain, not current state: %s: %s' "$1" "$2"
}

# --- signal ---------------------------------------------------------------

test_signal_on_a_presented_declared_pause_is_no_action() {
  local d state out rc=0
  d=$(make_case sig-paused); state="$d/state"
  printf 'paused [cause=external]: waiting on CI\n' > "$state/w1.status"
  crew_state "$state" w1 'state: paused · source: status-log · waiting on CI'
  out=$(classify "$state" "$(row 7 signal w1.status 'signal: w1.status')" "$(annotation other.status 'note: x')") || rc=$?
  assert_equals 0 "$rc" "all rows no-action exits 0"
  assert_contains "$out" "#7 signal w1.status: no-action" "verdict line"
  assert_contains "$out" "state: paused" "the crew state that decides it is on the line"
  printf 'paused: waiting on a release; until 2099-01-01T00:00Z\n' > "$state/w1.status"
  rc=0; out=$(classify "$state" "$(row 7 signal w1.status 's')") || rc=$?
  assert_equals 0 "$rc" "a presented pause whose clearing time is still ahead is no-action"
  pass "a signal whose status file has no unread line and ends in a declared pause on a paused crew is no-action"
}

# FLEET-432: a drain's wall time was the sum of one crew-state read per paused row (each costs
# herdr pane reads), so the classifier runs rows concurrently. The stub below is a barrier: it
# answers only once three calls are live at the same time, and leaves a marker when it gave up
# waiting. A one-row-at-a-time classifier never reaches the barrier, so this fails by marker
# rather than by a timing guess.
test_rows_are_classified_concurrently_and_printed_in_queue_order() {
  local d state out rc=0 i rows='' gate stub
  d=$(make_case sig-concurrent); state="$d/state"
  gate="$d/gate"; mkdir -p "$gate"
  stub="$d/barrier-crew-state"
  cat > "$stub" <<'SH'
#!/usr/bin/env bash
gate=${FM_TEST_GATE:?}
: > "$gate/started.$$"
tries=0
until [ "$(find "$gate" -name 'started.*' | wc -l)" -ge 3 ]; do
  tries=$((tries + 1))
  if [ "$tries" -gt 400 ]; then : > "$gate/gave-up.$$"; break; fi
  sleep 0.05
done
echo "state: paused · source: status-log · waiting on CI for $1"
SH
  chmod +x "$stub"
  for i in 1 2 3 4 5 6 7 8; do
    printf 'paused [cause=external]: waiting on CI\n' > "$state/w$i.status"
    rows="$rows$(row "$i" signal "w$i.status" "signal: w$i.status")"$'\n'
  done
  out=$(printf '%s' "$rows" | FM_TEST_GATE="$gate" FM_WAKE_SUMMARY_CREW_STATE="$stub" FM_STATE_OVERRIDE="$state" "$SUMMARY") || rc=$?
  assert_equals 0 "$rc" "all eight rows are no-action, so the classifier exits 0"
  [ -z "$(find "$gate" -name 'gave-up.*')" ] || fail "no three crew-state calls were ever live together: rows ran one at a time"
  assert_equals 8 "$(printf '%s\n' "$out" | grep -c ': no-action - ')" "eight no-action lines"
  for i in 1 2 3 4 5 6 7 8; do
    assert_equals "#$i signal w$i.status: no-action - declared pause already presented; state: paused · source: status-log · waiting on CI for w$i" \
      "$(printf '%s\n' "$out" | sed -n "${i}p")" "line $i is line $i of the queue, whichever call finished first"
  done
  pass "rows are classified concurrently and printed in queue order"
}

test_a_job_count_of_one_gives_the_same_lines() {
  local d state out rc=0 i rows=''
  d=$(make_case sig-one-job); state="$d/state"
  for i in 1 2 3; do
    printf 'paused [cause=external]: waiting on CI\n' > "$state/w$i.status"
    crew_state "$state" "w$i" "state: paused · source: status-log · waiting on CI for w$i"
    rows="$rows$(row "$i" signal "w$i.status" "signal: w$i.status")"$'\n'
  done
  printf 'needs-decision [key=k]: pick one\n' > "$state/w4.status"
  rows="$rows$(row 4 signal w4.status 'signal: w4.status')"$'\n'
  out=$(printf '%s' "$rows" | FM_WAKE_SUMMARY_JOBS=1 FM_STATE_OVERRIDE="$state" "$SUMMARY") || rc=$?
  assert_equals 1 "$rc" "one ACTION row makes the batch exit 1"
  assert_equals "$out" "$(printf '%s' "$rows" | FM_WAKE_SUMMARY_JOBS=0 FM_STATE_OVERRIDE="$state" "$SUMMARY")" "an invalid job count falls back to the default and prints the same lines"
  assert_contains "$out" "#4 signal w4.status: ACTION" "the action row keeps its place"
  pass "a job count of one, and an invalid one, print the same lines"
}

# A classifier job that dies before writing its verdict must still leave one ACTION line in its
# queue place: the drain counts lines against rows (fm-wake-drain.sh summary_tail) and only a
# full count of no-action lines may auto-acknowledge. The stub SIGKILLs the job that called it
# for w2: of the ancestors running the classifier (identical args), the one just below the top.
test_a_job_that_dies_without_a_verdict_still_counts_as_action() {
  local d state out rc=0 i rows='' stub
  d=$(make_case sig-job-dies); state="$d/state"
  stub="$d/killer-crew-state"
  cat > "$stub" <<'SH'
#!/usr/bin/env bash
if [ "$1" = w2 ]; then
  chain=() pid=$PPID ref=''
  while [ -n "$pid" ] && [ "$pid" -gt 1 ]; do
    args=$(ps -o args= -p "$pid")
    if [ -z "$ref" ]; then
      case "$args" in *bin/fm-wake-summary.sh) ref=$args ;; esac
    fi
    if [ -n "$ref" ]; then
      [ "$args" = "$ref" ] || break
      chain+=("$pid")
    fi
    pid=$(ps -o ppid= -p "$pid" | tr -d ' ')
  done
  [ "${#chain[@]}" -ge 2 ] && kill -9 "${chain[${#chain[@]}-2]}"
  exit 1
fi
echo "state: paused · source: status-log · waiting on CI for $1"
SH
  chmod +x "$stub"
  for i in 1 2 3; do
    printf 'paused [cause=external]: waiting on CI\n' > "$state/w$i.status"
    rows="$rows$(row "$i" signal "w$i.status" "signal: w$i.status")"$'\n'
  done
  out=$(printf '%s' "$rows" | FM_WAKE_SUMMARY_CREW_STATE="$stub" FM_STATE_OVERRIDE="$state" "$SUMMARY" 2>/dev/null) || rc=$?
  assert_equals 1 "$rc" "a row with no verdict makes the batch exit 1"
  assert_equals 3 "$(printf '%s\n' "$out" | grep -c .)" "one line per row, the dead job's row included"
  assert_equals "#1 signal w1.status: no-action - declared pause already presented; state: paused · source: status-log · waiting on CI for w1" \
    "$(printf '%s\n' "$out" | sed -n 1p)" "row 1 keeps its verdict"
  assert_equals "#? row 2: ACTION - classifier job ended without a verdict" \
    "$(printf '%s\n' "$out" | sed -n 2p)" "the dead job's row is ACTION in its queue place"
  assert_contains "$(printf '%s\n' "$out" | sed -n 3p)" "#3 signal w3.status: no-action" "row 3 keeps its place"
  pass "a classifier job that dies without a verdict still counts as one ACTION line"
}

# reaped_after <ok|error|TERM|INT>: run the classifier over six paused rows whose crew-state
# stub records its pid, end it that way, and require that it exits with that way's status,
# that its stdout and stderr reach end of file at once (no child keeps them open for a caller's
# command substitution or CI step to wait on), and that no stub it started is still alive.
reaped_after() {
  local mode=$1 d state stub i rs sp rc=0 want tries p alive
  d=$(make_case "reap-$mode"); state="$d/state"
  stub="$d/recording-crew-state"
  cat > "$stub" <<'SH'
#!/usr/bin/env bash
echo "$$" >> "${FM_TEST_PIDS:?}"
case "${FM_TEST_MODE:?}" in
  ok) echo "state: paused · source: status-log · waiting on CI for $1" ;;
  error) exit 1 ;;
  *) exec sleep 15 ;;
esac
SH
  chmod +x "$stub"
  : > "$d/pids"
  for i in 1 2 3 4 5 6; do
    printf 'paused [cause=external]: waiting on CI\n' > "$state/w$i.status"
    row "$i" signal "w$i.status" "signal: w$i.status" >> "$d/rows"
  done
  mkfifo "$d/out"
  ( cat "$d/out" > "$d/out.txt"; : > "$d/eof" ) &
  rs=$!
  # A job started with & in a script inherits SIGINT ignored; perl restores it so INT can land.
  FM_TEST_PIDS="$d/pids" FM_TEST_MODE="$mode" FM_WAKE_SUMMARY_CREW_STATE="$stub" FM_STATE_OVERRIDE="$state" \
    perl -e '$SIG{INT} = "DEFAULT"; exec @ARGV' "$SUMMARY" < "$d/rows" > "$d/out" 2>&1 &
  sp=$!
  case "$mode" in
    TERM|INT)
      tries=0
      until [ "$(grep -c . "$d/pids")" -ge 4 ]; do
        tries=$((tries + 1)); [ "$tries" -le 200 ] || fail "$mode: four classifier jobs never started"
        sleep 0.05
      done
      kill -"$mode" "$sp" ;;
  esac
  wait_for_exit "$sp" 200 || rc=$?
  case "$mode" in ok) want=0 ;; error) want=1 ;; TERM) want=143 ;; INT) want=130 ;; esac
  assert_equals "$want" "$rc" "$mode: the classifier's exit status"
  tries=0
  until [ -e "$d/eof" ]; do
    tries=$((tries + 1))
    if [ "$tries" -gt 60 ]; then
      kill -TERM "$rs" 2>/dev/null
      fail "$mode: a child of the classifier still held its stdout or stderr open after it exited"
    fi
    sleep 0.05
  done
  wait "$rs"
  tries=0
  while :; do
    alive=
    while read -r p; do is_live_non_zombie "$p" && alive="$alive $p"; done < "$d/pids"
    [ -n "$alive" ] || break
    tries=$((tries + 1)); [ "$tries" -le 40 ] || fail "$mode: crew-state children outlived the classifier:$alive"
    sleep 0.05
  done
  [ "$mode" != ok ] || assert_equals 6 "$(grep -c ': no-action - ' "$d/out.txt")" "ok: six no-action lines"
}

test_no_classifier_child_outlives_the_classifier() {
  local mode
  for mode in ok error TERM INT; do reaped_after "$mode"; done
  pass "no classifier child outlives the classifier on success, error, TERM or INT"
}

test_signal_on_an_unread_pause_needs_action() {
  local d state out rc=0
  d=$(make_case sig-unread-pause); state="$d/state"
  printf 'paused [cause=external]: waiting on CI\n' > "$state/w1.status"
  crew_state "$state" w1 'state: paused · source: status-log · waiting on CI'
  out=$(classify "$state" "$(row 7 signal w1.status 'signal: w1.status')" "$(annotation w1.status 'paused [cause=external]: waiting on CI')") || rc=$?
  assert_equals 1 "$rc" "an unread pause is not no-action"
  assert_contains "$out" "#7 signal w1.status: ACTION - unread paused line: paused [cause=external]: waiting on CI" "the unread pause is named"
  pass "a pause still in the drain's unread annotations needs the supervisor to read it"
}

test_signal_without_annotation_reads_the_newest_status_line() {
  local d state out rc=0
  d=$(make_case sig-noann); state="$d/state"
  printf 'paused: waiting on a release\n' > "$state/w2.status"
  crew_state "$state" w2 'state: paused · source: status-log · waiting on a release'
  out=$(classify "$state" "$(row 3 signal w2.status 'signal: w2.status')") || rc=$?
  assert_equals 0 "$rc" "exit"
  assert_contains "$out" "no-action" "verdict"
  pass "with no annotation the newest status line is judged"
}

# FLEET-851: a turn that ends inside a declared job wait the watcher owns needs no supervisor
# (the watcher steers the worker at the marker; the stale path surfaces once --until passes).
# Without a matching state/<id>.job-wait record the wait is the PC-5950 failure, and the
# turn-ended row is how the supervisor sees it, so it stays ACTION.
test_turn_ended_inside_a_watched_job_wait_folds_and_every_other_case_wakes() {
  local d state out rc wait='paused [wait=job] [at=1794000000]: run on Deep Thought; until 2099-01-01T00:00Z'
  d=$(make_case turnend-jobwait); state="$d/state"
  printf '%s\n' "$wait" > "$state/w4.status"
  printf 'at=1794000000\nlog=/x/proof.log\nmarker=DONE\nhost=deepthought\n' > "$state/w4.job-wait"
  rc=0; out=$(classify "$state" "$(row 1 signal w4.turn-ended 'signal: w4.turn-ended')") || rc=$?
  assert_equals 0 "$rc" "a turn end inside a watched, unexpired job wait is no-action"
  assert_contains "$out" "no-action - turn ended inside a watched job wait" "the fold names its reason"

  # (a2) the watcher already steered this declaration: the job wait is over, so a turn end on the same line wakes
  printf '1793999999\n' > "$state/.job-wait-steered-w4"
  rc=0; out=$(classify "$state" "$(row 1 signal w4.turn-ended 'signal: w4.turn-ended')") || rc=$?
  assert_equals 0 "$rc" "a steer marker for an earlier declaration keeps the fold"
  assert_contains "$out" "no-action - turn ended inside a watched job wait" "an earlier steer marker does not wake"
  printf '1794000000\n' > "$state/.job-wait-steered-w4"
  rc=0; out=$(classify "$state" "$(row 1 signal w4.turn-ended 'signal: w4.turn-ended')") || rc=$?
  assert_equals 1 "$rc" "a turn end after the watcher steered the same declaration needs action"
  assert_contains "$out" "ACTION - job wait already over" "the verdict says the job wait is already over"
  # (a3) the turn ended before the steer was sent: the steer wakes that turn, so it folds
  touch -d '2020-01-01' "$state/w4.turn-ended"
  rc=0; out=$(classify "$state" "$(row 1 signal w4.turn-ended 'signal: w4.turn-ended')") || rc=$?
  assert_equals 0 "$rc" "a turn end older than the steer is no-action"
  assert_contains "$out" "no-action - turn ended before the watcher's job-wait steer" "the fold names its reason"
  # (a4) a turn end after the steer still wakes
  touch -d '2020-01-01' "$state/.job-wait-steered-w4"; touch "$state/w4.turn-ended"
  rc=0; out=$(classify "$state" "$(row 1 signal w4.turn-ended 'signal: w4.turn-ended')") || rc=$?
  assert_equals 1 "$rc" "a turn end newer than the steer needs action"
  assert_contains "$out" "ACTION - job wait already over" "a later turn end on the same line wakes"
  rm -f "$state/.job-wait-steered-w4" "$state/w4.turn-ended"

  # (b) no record: the watcher owns nothing (PC-5950)
  rm -f "$state/w4.job-wait"
  rc=0; out=$(classify "$state" "$(row 1 signal w4.turn-ended 'signal: w4.turn-ended')") || rc=$?
  assert_contains "$out" "ACTION - turn-ended row" "a job wait with no .job-wait record still wakes"

  # (c) a record for an earlier declaration
  printf 'at=1793999999\nlog=/x/proof.log\nmarker=DONE\n' > "$state/w4.job-wait"
  rc=0; out=$(classify "$state" "$(row 1 signal w4.turn-ended 'signal: w4.turn-ended')") || rc=$?
  assert_contains "$out" "ACTION - turn-ended row" "a .job-wait whose at= differs from the newest wait line still wakes"

  # (d) the clearing time has passed
  printf 'at=1794000000\nlog=/x/proof.log\nmarker=DONE\n' > "$state/w4.job-wait"
  printf 'paused [wait=job] [at=1794000000]: run on Deep Thought; until 2020-01-01T00:00Z\n' > "$state/w4.status"
  rc=0; out=$(classify "$state" "$(row 1 signal w4.turn-ended 'signal: w4.turn-ended')") || rc=$?
  assert_contains "$out" "ACTION - turn-ended row" "an expired --until still wakes"

  # (e) the newest line is not a job wait
  local line
  for line in 'done: PR https://github.com/o/r/pull/12 checks green' \
    'needs-decision [key=k]: pick one' \
    'blocked [cause=tool]: stuck' \
    'paused [cause=external]: waiting on CI'; do
    printf '%s\n%s\n' "$wait" "$line" > "$state/w4.status"
    rc=0; out=$(classify "$state" "$(row 1 signal w4.turn-ended 'signal: w4.turn-ended')") || rc=$?
    assert_contains "$out" "ACTION - turn-ended row" "a newest line that is not a job wait still wakes: $line"
  done
  pass "a turn end folds only inside an unexpired job wait whose .job-wait at= matches the newest wait line"
}

test_signal_refusals() {
  local d state out rc
  d=$(make_case sig-refuse); state="$d/state"
  crew_state "$state" w3 'state: paused · source: status-log · x'

  printf 'needs-decision [key=k]: pick one\n' > "$state/w3.status"
  rc=0; out=$(classify "$state" "$(row 1 signal w3.status 's')" "$(annotation w3.status 'needs-decision [key=k]: pick one')") || rc=$?
  assert_equals 1 "$rc" "an unread needs-decision needs action"
  assert_contains "$out" "ACTION - unread needs-decision" "needs-decision verdict"

  rc=0; out=$(classify "$state" "$(row 1 signal w3.status 's')" "$(annotation w3.status 'blocked [cause=tool]: stuck')") || rc=$?
  assert_contains "$out" "ACTION - unread blocked" "blocked verdict"

  rc=0; out=$(classify "$state" "$(row 1 signal w3.status 's')" "$(annotation w3.status 'done: finished')") || rc=$?
  assert_contains "$out" "ACTION - unread done" "done verdict"

  rc=0; out=$(classify "$state" "$(row 1 signal w3.status 's')" "$(annotation w3.status 'paused: waiting')
$(annotation w3.status 'done: finished')") || rc=$?
  assert_contains "$out" "ACTION - unread done" "a done line behind a pause still needs action"

  printf 'paused [cause=policy]: needs approval\n' > "$state/w3.status"
  rc=0; out=$(classify "$state" "$(row 1 signal w3.status 's')") || rc=$?
  assert_contains "$out" "ACTION - the pause names cause=policy" "a non-external cause needs action"

  rc=0; out=$(classify "$state" "$(row 1 signal w3.status 'needs-decision:w3.status')" "") || rc=$?
  assert_contains "$out" "ACTION - decision-owned signal" "a decision-owned payload needs action"

  rc=0; out=$(classify "$state" "$(row 1 signal w3.turn-ended 'signal: w3.turn-ended')") || rc=$?
  assert_contains "$out" "ACTION - turn-ended row" "a turn-end row needs action"

  printf 'paused: waiting\n' > "$state/w3.status"
  crew_state "$state" w3 'state: working · source: pane · busy'
  rc=0; out=$(classify "$state" "$(row 1 signal w3.status 's')") || rc=$?
  assert_contains "$out" "ACTION - state: working" "a pause on a crew that is not paused needs action"

  rm -f "$state/.fake-crew-state.w3"
  rc=0; out=$(classify "$state" "$(row 1 signal w3.status 's')") || rc=$?
  assert_contains "$out" "ACTION - state: unknown" "an unreadable crew state needs action"

  printf 'paused: waiting; until 2020-01-01T00:00Z\n' > "$state/w3.status"
  crew_state "$state" w3 'state: paused · source: status-log · x'
  rc=0; out=$(classify "$state" "$(row 1 signal w3.status 's')") || rc=$?
  assert_contains "$out" "ACTION - the pause names a clearing time that has passed" "a passed clearing time needs action"
  pass "an unread decision, blocker or done line, a non-external cause, a passed clearing time and a non-paused crew all need action"
}

# --- stale ----------------------------------------------------------------

test_stale_on_a_declared_pause() {
  local d state out rc=0
  d=$(make_case stale); state="$d/state"
  printf 'window=fm:fm-st1\n' > "$state/st1.meta"
  printf 'paused [cause=external]: waiting on upstream\n' > "$state/st1.status"
  crew_state "$state" st1 'state: paused · source: status-log · waiting on upstream'
  out=$(classify "$state" "$(row 4 stale fm:fm-st1 'stale: fm:fm-st1 (paused 3600s, awaiting external - declared pause, rechecked on a long cadence not a wedge; confirm the wait still holds)')") || rc=$?
  assert_equals 0 "$rc" "exit"
  assert_contains "$out" "#4 stale fm:fm-st1: no-action" "verdict"

  rc=0; out=$(classify "$state" "$(row 4 stale fm:fm-st1 'stale: fm:fm-st1 (paused 9000s, awaiting external - the declared clearing time has passed, rechecked on a long cadence not a wedge; confirm the wait cleared)')") || rc=$?
  assert_equals 1 "$rc" "exit"
  assert_contains "$out" "ACTION - the declared pause time has passed" "a due recheck needs action"

  crew_state "$state" st1 'state: working · source: pane · busy'
  rc=0; out=$(classify "$state" "$(row 4 stale fm:fm-st1 'stale: fm:fm-st1 (job wait over, steer failed 3 times: error: pane is gone; /x/run.log has ended, send the worker on by hand)')") || rc=$?
  assert_contains "$out" "ACTION - the job ended" "a steer the watcher cannot deliver needs action"
  rc=0; out=$(classify "$state" "$(row 4 stale fm:fm-st1 'stale: fm:fm-st1 (idle)')") || rc=$?
  assert_contains "$out" "ACTION - state: working" "a stale window on a crew that is not paused needs action"

  rc=0; out=$(classify "$state" "$(row 4 stale fm:fm-nobody 'stale: fm:fm-nobody (idle)')") || rc=$?
  assert_contains "$out" "ACTION - no task record" "a stale window with no task record needs action"
  pass "a stale on a declared pause is no-action; a due recheck, a working crew and an unknown window are not"
}

# A task held for the captain: the held line is the supervisor's annotation, so the stale
# rule judges the worker's own latest line. A paused worker's stale wake is no-action, a done
# lane stays ACTION (it needs cleanup), and the long-cadence recheck stays ACTION.
test_stale_on_a_captain_held_task() {
  local d state out rc=0 held
  held='stale: fm:fm-ch1 (paused 3600s, awaiting external - declared pause, rechecked on a long cadence not a wedge; confirm the wait still holds)'
  d=$(make_case stale-held); state="$d/state"
  printf 'window=fm:fm-ch1\n' > "$state/ch1.meta"
  printf 'paused [cause=external]: waiting on upstream\ncaptain-held [key=k1]: tracked by captain-task\n' > "$state/ch1.status"
  crew_state "$state" ch1 'state: paused · source: status-log · waiting on upstream · held k1'
  out=$(classify "$state" "$(row 4 stale fm:fm-ch1 "$held")") || rc=$?
  assert_equals 0 "$rc" "a paused worker under a hold: exit"
  assert_contains "$out" "#4 stale fm:fm-ch1: no-action" "a paused worker under a hold is no-action"

  # The commonest transfer: the hold took over the worker's open question, so the worker's
  # earlier pause is its own line.
  printf 'paused [cause=external]: waiting on upstream\nneeds-decision [key=k1]: which upstream?\ncaptain-held [key=k1]: tracked by captain-task\n' > "$state/ch1.status"
  rc=0; out=$(classify "$state" "$(row 4 stale fm:fm-ch1 "$held")") || rc=$?
  assert_equals 0 "$rc" "a paused worker whose question the hold took over: exit"
  assert_contains "$out" "#4 stale fm:fm-ch1: no-action" "a question the hold took over is not the worker's newest line"
  printf 'needs-decision [key=k1]: which upstream?\ncaptain-held [key=k1]: tracked by captain-task\n' > "$state/ch1.status"
  rc=0; out=$(classify "$state" "$(row 4 stale fm:fm-ch1 "$held")") || rc=$?
  assert_equals 1 "$rc" "a hold with no earlier worker line: exit"
  assert_contains "$out" "ACTION" "with no worker line left the captain-held line is judged and stays ACTION"

  rc=0; out=$(classify "$state" "$(row 4 stale fm:fm-ch1 'stale: fm:fm-ch1 (captain-held 90000s, awaiting the captain - verified hold transfer, rechecked on a long cadence not a wedge; answer the held decision or release the hold)')") || rc=$?
  assert_equals 1 "$rc" "the long-cadence recheck: exit"
  assert_contains "$out" "ACTION" "the long-cadence captain-held recheck stays ACTION"

  printf 'done: finished\ncaptain-held [key=k1]: tracked by captain-task\n' > "$state/ch1.status"
  crew_state "$state" ch1 'state: done · source: status-log · finished · held k1'
  rc=0; out=$(classify "$state" "$(row 4 stale fm:fm-ch1 "$held")") || rc=$?
  assert_equals 1 "$rc" "a done lane under a hold: exit"
  assert_contains "$out" "ACTION - state: done" "a done lane under a hold stays ACTION"
  # Signal rows are unchanged: a newest captain-held line is still not a pause.
  printf 'paused [cause=external]: waiting on upstream\ncaptain-held [key=k1]: tracked by captain-task\n' > "$state/ch1.status"
  crew_state "$state" ch1 'state: paused · source: status-log · waiting on upstream · held k1'
  rc=0; out=$(classify "$state" "$(row 5 signal ch1.status 'status: ch1')") || rc=$?
  assert_equals 1 "$rc" "a signal row on a captain-held newest line: exit"
  assert_contains "$out" "ACTION - newest status line is not a pause" "a signal row on a captain-held line stays ACTION"
  pass "a stale on a captain-held task judges the worker's own line; the long recheck and a done lane stay ACTION"
}

# --- check: merge landed --------------------------------------------------

test_merge_landed() {
  local d state out rc=0
  d=$(make_case merge); state="$d/state"
  out=$(classify "$state" "$(row 9 check merged-gone-x 'check: merge landed: gone https://github.com/o/r/pull/5')") || rc=$?
  assert_equals 0 "$rc" "exit"
  assert_contains "$out" "no-action - task gone is already torn down" "a torn-down task is no-action"

  printf 'window=fm:fm-live\n' > "$state/live.meta"
  crew_state "$state" live 'state: done · source: status-log · shipped'
  rc=0; out=$(classify "$state" "$(row 9 check merged-live-x 'check: merge landed: live https://github.com/o/r/pull/6 away')") || rc=$?
  assert_equals 1 "$rc" "exit"
  assert_contains "$out" "ACTION - task live is still recorded" "a recorded task needs its teardown"
  assert_contains "$out" "state: done" "the crew state is on the line"


  crew_state "$state" live 'state: done · source: run-step · PR merged · pr=https://github.com/o/r/pull/6'
  rc=0; out=$(classify "$state" "$(row 9 check merged-live-x 'check: merge landed: live https://github.com/o/r/pull/6')") || rc=$?
  assert_equals 1 "$rc" "exit"
  assert_contains "$out" "ACTION - task live is still recorded" "a merged task that is not yet torn down still wakes the model"
  pass "a merge landed for a torn-down task is no-action; any task still recorded, merged or not, wakes the model"
}

# --- check: office lane delivery ------------------------------------------

test_office_lane_delivery() {
  local d state out rc=0 line plain findings
  d=$(make_case lane); state="$d/state"
  plain="check: /h/state/office-lane-friction.check.sh: office quartermaster: friction digest 2026-11-08T21; 2 start request(s) delivered to this office's inbox"
  findings="check: /h/state/office-lane-friction.check.sh: office quartermaster: friction digest 2026-11-08T21: 5 finding(s) in /h/data/officers/friction/x.md; 2 start request(s) delivered to this office's inbox"
  : > "$state/.fake-starts-handled.friction"
  rc=0; out=$(classify "$state" "$(row 11 check office-lane-friction "$plain")") || rc=$?
  assert_equals 0 "$rc" "exit"
  assert_contains "$out" "no-action - every friction start request" "all handled is no-action"
  for line in "$findings" "${findings/5 finding/2 high-severity finding}"; do
    rc=0; out=$(classify "$state" "$(row 11 check office-lane-friction "$line")") || rc=$?
    assert_equals 1 "$rc" "a findings clause needs action"
    assert_contains "$out" "check office-lane-friction: ACTION" "the office must read new findings"
  done
  rm -f "$state/.fake-starts-handled.friction"
  rc=0; out=$(classify "$state" "$(row 11 check office-lane-friction "$plain")") || rc=$?
  assert_equals 1 "$rc" "exit"
  assert_contains "$out" "ACTION - the friction start request(s) are not all acknowledged" "unhandled requests need action"

  : > "$state/.fake-starts-handled.friction"
  rc=0; out=$(classify "$state" "$(row 11 check office-lane-friction "check: /h/state/office-lane-friction.check.sh: office quartermaster: friction digest 2026-11-08T21: 5 finding(s) in /h/x.md")") || rc=$?
  assert_contains "$out" "ACTION" "a digest line with no delivery clause is not classified"
  pass "an office lane delivery is no-action only without a findings clause and when every request is already acknowledged"
}

test_other_rows_need_action() {
  local d state out rc=0
  d=$(make_case other); state="$d/state"
  out=$(classify "$state" "$(row 1 heartbeat heartbeat heartbeat)") || rc=$?
  assert_equals 1 "$rc" "exit"
  assert_contains "$out" "heartbeat fleet: ACTION" "a heartbeat needs a fleet review"
  rc=0; out=$(classify "$state" "$(row 2 check pr-register 'check: pr-register: t #1 draft')") || rc=$?
  assert_contains "$out" "ACTION - check: pr-register" "an unclassified check needs action"
  pass "a heartbeat and any unclassified check need action"
}

test_mixed_batch_exits_nonzero() {
  local d state out rc=0
  d=$(make_case mixed); state="$d/state"
  out=$(classify "$state" "$(row 1 check merged-gone-x 'check: merge landed: gone https://github.com/o/r/pull/5')
$(row 2 check pr-register 'check: pr-register: t #1 draft')") || rc=$?
  assert_equals 1 "$rc" "exit"
  assert_contains "$out" "#1 check merged-gone-x: no-action" "the quiet row is still labelled"
  assert_contains "$out" "#2 check pr-register: ACTION" "the other row needs action"
  pass "a mixed batch reports each verdict and exits non-zero"
}

# --- drain --summary and auto-ack ------------------------------------------

# drain_summary <state>: run the drain in summary mode, stdout and stderr merged.
drain_summary() { FM_STATE_OVERRIDE="$1" "$DRAIN" --summary 2>&1; }

queue_rows() { grep -c . "$1/.wake-queue" 2>/dev/null || true; }

opt_in() { : > "$TMP_ROOT/config/wake-auto-ack"; }
opt_out() { rm -f "$TMP_ROOT/config/wake-auto-ack"; }

test_summary_prints_one_line_per_wake_and_the_ack_command() {
  local d state out
  d=$(make_case drain-summary); state="$d/state"
  opt_out
  append_wake "$state" check merged-gone-x 'check: merge landed: gone https://github.com/o/r/pull/5'
  out=$(drain_summary "$state")
  assert_contains "$out" "WAKE SUMMARY (1 wake(s), 0 need action):" "header"
  assert_contains "$out" "check merged-gone-x: no-action" "the verdict line"
  assert_contains "$out" "WAKE_ACK_REQUIRED: after handling completes run bin/fm-wake-drain.sh --ack-through 1 --recovery-generation" "the exact ack command is printed"
  assert_not_contains "$out" "AUTO-ACKED" "no opt-in, no auto-ack"
  [ "$(queue_rows "$state")" = 1 ] || fail "the row must stay queued without the opt-in"
  pass "--summary prints one verdict line per wake and the exact ack command, acknowledging nothing without the opt-in"
}

test_all_no_action_batch_is_auto_acked() {
  local d state out
  d=$(make_case drain-auto); state="$d/state"
  opt_in
  append_wake "$state" check merged-gone-x 'check: merge landed: gone https://github.com/o/r/pull/5'
  append_wake "$state" check office-lane-friction "check: /h/state/office-lane-friction.check.sh: office quartermaster: friction digest 2026-11-08T21; 1 start request(s) delivered to this office's inbox"
  : > "$state/.fake-starts-handled.friction"
  out=$(drain_summary "$state")
  assert_contains "$out" "WAKE AUTO-ACKED: 2 wake(s) classified no-action and acknowledged through 2" "auto-ack line"
  assert_not_contains "$out" "WAKE_ACK_REQUIRED" "no ack command is left to run"
  [ "$(queue_rows "$state")" = 0 ] || fail "the batch must be acknowledged: $(cat "$state/.wake-queue")"
  opt_out
  pass "an all no-action batch is acknowledged by the drain when the home opts in"
}

test_mixed_batch_acknowledges_nothing() {
  local d state out
  d=$(make_case drain-mixed); state="$d/state"
  opt_in
  append_wake "$state" check merged-gone-x 'check: merge landed: gone https://github.com/o/r/pull/5'
  append_wake "$state" check pr-register 'check: pr-register: t #1 draft'
  out=$(drain_summary "$state")
  assert_contains "$out" "WAKE SUMMARY (2 wake(s), 1 need action):" "header counts the action wake"
  assert_contains "$out" "WAKE_ACK_REQUIRED: after handling completes run bin/fm-wake-drain.sh --ack-through 2" "the ack command is printed"
  assert_not_contains "$out" "AUTO-ACKED" "mixed batch is not auto-acked"
  [ "$(queue_rows "$state")" = 2 ] || fail "nothing may be acknowledged in a mixed batch"
  opt_out
  pass "one action wake in a batch means nothing is auto-acknowledged"
}

test_sections_block_the_auto_ack() {
  local d state out
  opt_in
  # OPEN DECISIONS from an unrelated task.
  d=$(make_case drain-open); state="$d/state"
  printf 'needs-decision [key=api]: pick REST or RPC\n' > "$state/other.status"
  append_wake "$state" check merged-gone-x 'check: merge landed: gone https://github.com/o/r/pull/5'
  out=$(drain_summary "$state")
  assert_contains "$out" "OPEN DECISIONS" "open decisions are still printed"
  assert_not_contains "$out" "AUTO-ACKED" "OPEN DECISIONS block the auto-ack"
  [ "$(queue_rows "$state")" = 1 ] || fail "an open decision must keep the batch queued"

  # UNREAD STATUS: a note line nobody has read.
  d=$(make_case drain-unread); state="$d/state"
  printf 'note: bootstrap\n' > "$state/n1.status"
  FM_STATE_OVERRIDE="$state" "$DRAIN" >/dev/null 2>&1
  printf 'note: the captain said use REST\n' >> "$state/n1.status"
  append_wake "$state" check merged-gone-x 'check: merge landed: gone https://github.com/o/r/pull/5'
  out=$(drain_summary "$state")
  assert_contains "$out" "UNREAD STATUS" "unread status is still printed"
  assert_contains "$out" "the captain said use REST" "the unread line is shown"
  assert_not_contains "$out" "AUTO-ACKED" "UNREAD STATUS blocks the auto-ack"
  [ "$(queue_rows "$state")" = 1 ] || fail "unread status must keep the batch queued"

  # RECORD DIVERGENCE: a fake captain-hold reporting one diverged call.
  d=$(make_case drain-diverge); state="$d/state"
  mkdir -p "$d/bin"
  cp -R "$ROOT/bin/." "$d/bin/"
  cat > "$d/bin/fm-captain-hold.sh" <<'SH'
#!/usr/bin/env bash
[ "${1:-}" = diverged ] && printf 'tk\torigin\tkey-1\tthe title\n'
exit 0
SH
  chmod +x "$d/bin/fm-captain-hold.sh"
  printf 'working: x\n' > "$state/tk.status"
  append_wake "$state" check merged-gone-x 'check: merge landed: gone https://github.com/o/r/pull/5'
  out=$(FM_STATE_OVERRIDE="$state" "$d/bin/fm-wake-drain.sh" --summary 2>&1)
  assert_contains "$out" "RECORD DIVERGENCE" "record divergence is still printed"
  assert_not_contains "$out" "AUTO-ACKED" "RECORD DIVERGENCE blocks the auto-ack"
  [ "$(queue_rows "$state")" = 1 ] || fail "a record divergence must keep the batch queued"
  opt_out
  pass "OPEN DECISIONS, UNREAD STATUS and RECORD DIVERGENCE each block the auto-ack and still print"
}

test_signal_pause_batch_is_auto_acked_and_a_new_decision_is_not() {
  local d state out
  d=$(make_case drain-signal); state="$d/state"
  opt_in
  printf 'note: bootstrap\n' > "$state/s1.status"
  FM_STATE_OVERRIDE="$state" "$DRAIN" >/dev/null 2>&1
  printf 'paused [cause=external]: waiting on CI\n' >> "$state/s1.status"
  crew_state "$state" s1 'state: paused · source: status-log · waiting on CI'
  append_wake "$state" signal s1.status 'signal: s1.status'
  out=$(drain_summary "$state")
  assert_contains "$out" "signal s1.status: ACTION - unread paused line" "a fresh pause is an action wake"
  assert_contains "$out" "wake annotation:" "the annotation it was judged on is printed"
  assert_contains "$out" "waiting on CI" "so the supervisor reads the pause text"
  assert_not_contains "$out" "AUTO-ACKED" "an unread pause is never auto-acked"
  [ "$(queue_rows "$state")" = 1 ] || fail "the fresh pause wake must stay queued"
  out=$(drain_summary "$state")
  assert_contains "$out" "signal s1.status: no-action - declared pause already presented" "once presented, the pause is no-action"
  assert_contains "$out" "AUTO-ACKED" "and acknowledged"

  printf 'needs-decision [key=pick]: which one\n' >> "$state/s1.status"
  append_wake "$state" signal s1.status 'needs-decision:s1.status'
  out=$(drain_summary "$state")
  assert_contains "$out" "ACTION" "a new needs-decision is an action wake"
  assert_not_contains "$out" "AUTO-ACKED" "never auto-acked"
  [ "$(queue_rows "$state")" = 1 ] || fail "the decision wake must stay queued"
  opt_out
  pass "a fresh pause wakes the supervisor, a presented one is auto-acked, and a following needs-decision wake is not"
}

# fresh_status_line <state> <task> <line> [<payload>]: a status file whose earlier lines were
# already presented, then one new line and its signal wake, as the watcher queues it.
fresh_status_line() {
  local state=$1 task=$2 line=$3 payload=${4:-signal: $2.status}
  [ -e "$state/$task.status" ] || printf 'note: bootstrap\n' > "$state/$task.status"
  FM_STATE_OVERRIDE="$state" "$DRAIN" >/dev/null 2>&1
  printf '%s\n' "$line" >> "$state/$task.status"
  crew_state "$state" "$task" 'state: paused · source: status-log · x'
  append_wake "$state" signal "$task.status" "$payload"
}

# FLEET-615 / FLEET-616: a first-sight declared wait, a routine working line and a resolved line
# fold into the Stop hook's acknowledgement, and the next real drain still shows each line.
test_first_sight_routine_lines_fold_and_still_print() {
  local d state rc line n=0 out
  opt_in
  for line in \
    'paused [wait=job] [at=1794000000]: no-mistakes run; until 2099-01-01T00:00Z' \
    'paused [cause=external] [dep=pr/o/r/9]: waiting on the parent PR' \
    'paused [cause=external]: waiting on the vendor; until 2099-01-01T00:00Z' \
    'working: tests written, implementing the fix' \
    'resolved [key=k1]: cleared on its own'; do
    n=$((n + 1))
    d=$(make_case "fold-$n"); state="$d/state"
    fresh_status_line "$state" f1 "$line"
    rc=0; quiet_ack "$state" || rc=$?
    assert_equals 0 "$rc" "the Stop hook acknowledges a batch whose only unread line is: $line"
    [ "$(queue_rows "$state")" = 0 ] || fail "the folded wake must be acknowledged: $line"
    out=$(drain_summary "$state")
    assert_contains "$out" "WAKE AUTO-ACKED WHILE NO MODEL WAS WOKEN: 1 wake(s)" "the next real drain reports the fold"
    assert_contains "$out" "FOLDED STATUS LINES:" "with the folded lines"
    assert_contains "$out" "f1.status: $line" "the folded line itself is shown: $line"
    out=$(drain_summary "$state")
    assert_not_contains "$out" "FOLDED STATUS LINES" "and only once"
  done
  # The supervisor's own --summary drain folds the same batch in its turn.
  d=$(make_case fold-summary); state="$d/state"
  fresh_status_line "$state" f1 'working: rebasing onto main'
  out=$(drain_summary "$state")
  assert_contains "$out" "signal f1.status: no-action - folded 1 routine line(s)" "the verdict names the fold"
  assert_contains "$out" "working: rebasing onto main" "the folded line prints in the same drain"
  assert_contains "$out" "WAKE AUTO-ACKED: 1 wake(s)" "and the batch is acknowledged"
  # The folded worker then goes quiet: the watcher's stale-pane wake for it still needs action
  # (tests/fm-watch-triage-pause.test.sh proves the watcher queues it for a working: line).
  printf 'window=fm:fm-f1\nkind=ship\n' > "$state/f1.meta"
  crew_state "$state" f1 'state: unknown · source: none · no current-state source available'
  append_wake "$state" stale fm:fm-f1 'stale: fm:fm-f1'
  rc=0; quiet_ack "$state" || rc=$?
  assert_equals 10 "$rc" "a stale pane behind a folded working line wakes the model"
  opt_out
  pass "a first-sight declared wait, a routine working line and a resolved line fold, the next real drain shows them, and a later stale pane still wakes"
}

# Every captain-relevant line still wakes: nothing is acknowledged and nothing consumed.
test_captain_relevant_lines_still_wake() {
  local d state rc line n=0 out
  opt_in
  for line in \
    'needs-decision [key=pick]: REST or RPC' \
    'blocked [cause=tool]: the linter crashes' \
    'done: PR https://github.com/o/r/pull/12 checks green' \
    'done: finished, no PR' \
    'failed: the gate failed twice' \
    'working: opened https://github.com/o/r/pull/13' \
    'working: is the base branch staging?' \
    'working: the build failed, retrying' \
    'paused [cause=external]: waiting on the vendor' \
    'paused [cause=decision] [dep=pr/o/r/9]: waiting on the captain' \
    'paused [wait=job]: CI; until 2020-01-01T00:00Z' \
    'note: the captain said use REST'; do
    n=$((n + 1))
    d=$(make_case "wake-$n"); state="$d/state"
    case "$line" in
      needs-decision*) fresh_status_line "$state" f1 "$line" 'needs-decision:f1.status' ;;
      *) fresh_status_line "$state" f1 "$line" ;;
    esac
    rc=0; quiet_ack "$state" || rc=$?
    assert_equals 10 "$rc" "a model is needed for: $line"
    [ "$(queue_rows "$state")" = 1 ] || fail "nothing may be acknowledged for: $line"
    out=$(drain_summary "$state")
    assert_contains "$out" "signal f1.status: ACTION" "the supervisor's drain calls it ACTION: $line"
    assert_contains "$out" "$line" "and still shows the unread line: $line"
    assert_not_contains "$out" "AUTO-ACKED" "never auto-acked: $line"
  done
  # A folded line next to a captain-relevant one wakes as today.
  d=$(make_case wake-mixed); state="$d/state"
  printf 'note: bootstrap\n' > "$state/f1.status"
  FM_STATE_OVERRIDE="$state" "$DRAIN" >/dev/null 2>&1
  printf 'working: almost there\ndone: PR https://github.com/o/r/pull/14 checks green\n' >> "$state/f1.status"
  append_wake "$state" signal f1.status 'signal: f1.status'
  rc=0; quiet_ack "$state" || rc=$?
  assert_equals 10 "$rc" "a batch with one waking line wakes"
  # A merge on a live task and a captain inbox note still wake.
  d=$(make_case wake-merge); state="$d/state"
  printf 'window=fm:fm-live\n' > "$state/live.meta"
  merge_row "$state" live
  rc=0; quiet_ack "$state" || rc=$?
  assert_equals 10 "$rc" "a merge on a live task wakes"
  d=$(make_case wake-inbox); state="$d/state"
  append_wake "$state" check inbox:n1 'check: captain inbox note n1'
  rc=0; quiet_ack "$state" || rc=$?
  assert_equals 10 "$rc" "a captain inbox note wakes"
  opt_out
  pass "needs-decision, blocked, done with or without a PR, failed, a working line with a PR, question or failure, an undeclared pause, a merge and an inbox note all still wake"
}

# FLEET-619: an identical repeat of an ask already presented and still open folds; a changed
# text, a new key, or a key reopened after a resolve still wakes.
test_repeated_decision_folds_only_when_identical_and_open() {
  local d state rc out
  opt_in
  d=$(make_case repeat-ask); state="$d/state"
  fresh_status_line "$state" r1 'needs-decision [key=fleet-alarm] [at=1794000000]: 1) restart the gate? yes accepts' 'needs-decision:r1.status'
  rc=0; quiet_ack "$state" || rc=$?
  assert_equals 10 "$rc" "the first ask wakes"
  drain_summary "$state" > "$d/first.out"
  FM_STATE_OVERRIDE="$state" "$DRAIN" --ack-through 1 --recovery-generation "$(sed -n 's/.*--recovery-generation //p' "$d/first.out" | head -1)" >/dev/null 2>&1 \
    || fail "the first ask could not be acknowledged: $(cat "$d/first.out")"

  printf '%s\n' 'needs-decision [key=fleet-alarm] [at=1794000300]: 1) restart the gate? yes accepts' >> "$state/r1.status"
  append_wake "$state" signal r1.status 'needs-decision:r1.status'
  rc=0; quiet_ack "$state" || rc=$?
  assert_equals 0 "$rc" "an identical repeat of a presented, open ask is acknowledged without a model"
  [ "$(queue_rows "$state")" = 0 ] || fail "the repeat must be acknowledged"
  [ "$(tail -1 "$state/r1.status")" = 'needs-decision [key=fleet-alarm] [at=1794000300]: 1) restart the gate? yes accepts' ] \
    || fail "the repeat is still recorded in the status log"

  printf '%s\n' 'needs-decision [key=fleet-alarm] [at=1794000600]: 1) restart the gate now? yes accepts' >> "$state/r1.status"
  append_wake "$state" signal r1.status 'needs-decision:r1.status'
  rc=0; quiet_ack "$state" || rc=$?
  assert_equals 10 "$rc" "a changed text wakes"
  drain_summary "$state" > "$d/changed.out"
  FM_STATE_OVERRIDE="$state" "$DRAIN" --ack-through 3 --recovery-generation "$(sed -n 's/.*--recovery-generation //p' "$d/changed.out" | head -1)" >/dev/null 2>&1 || true

  printf '%s\n' 'needs-decision [key=other-ask] [at=1794000700]: 1) restart the gate now? yes accepts' >> "$state/r1.status"
  append_wake "$state" signal r1.status 'needs-decision:r1.status'
  rc=0; quiet_ack "$state" || rc=$?
  assert_equals 10 "$rc" "the same text under a new key wakes"
  drain_summary "$state" > "$d/newkey.out"
  FM_STATE_OVERRIDE="$state" "$DRAIN" --ack-through 4 --recovery-generation "$(sed -n 's/.*--recovery-generation //p' "$d/newkey.out" | head -1)" >/dev/null 2>&1 || true

  printf '%s\n' 'resolved [key=other-ask]: yes' 'needs-decision [key=other-ask] [at=1794000800]: 1) restart the gate now? yes accepts' >> "$state/r1.status"
  append_wake "$state" signal r1.status 'needs-decision:r1.status'
  rc=0; quiet_ack "$state" || rc=$?
  assert_equals 10 "$rc" "a key reopened after its resolve wakes, even with the same text"
  out=$(drain_summary "$state")
  assert_contains "$out" "ACTION - unread needs-decision line" "the reopened ask is named"
  opt_out
  pass "an identical repeat of an open ask folds; a changed text, a new key or a reopened key wakes"
}

# fresh_task_lines <state> <task> <kind> <line>...: a status file of the given task kind whose
# earlier lines were already presented, then the new lines and one signal wake for them.
fresh_task_lines() {
  local state=$1 task=$2 kind=$3
  shift 3
  printf 'kind=%s\n' "$kind" > "$state/$task.meta"
  printf 'note: bootstrap\n' > "$state/$task.status"
  FM_STATE_OVERRIDE="$state" "$DRAIN" >/dev/null 2>&1
  printf '%s\n' "$@" >> "$state/$task.status"
  crew_state "$state" "$task" 'state: working · source: status-log · x'
  append_wake "$state" signal "$task.status" "signal: $task.status"
}

# FLEET-618: a secondmate's relay of an event it already handled folds in the parent home; the
# next real drain still shows each line.
test_secondmate_relay_lines_fold_and_still_print() {
  local d state rc out
  local delivered='working [at=1794000000]: merge handoff delivered to home slarti inbox: https://github.com/o/r/pull/21'
  opt_in
  d=$(make_case mate-fold); state="$d/state"
  fresh_task_lines "$state" nav secondmate "$delivered"
  rc=0; quiet_ack "$state" || rc=$?
  assert_equals 0 "$rc" "the Stop hook acknowledges a secondmate's merge handoff delivery without a model"
  [ "$(queue_rows "$state")" = 0 ] || fail "the folded delivery wake must be acknowledged"
  out=$(drain_summary "$state")
  assert_contains "$out" "FOLDED STATUS LINES:" "the next real drain shows the folded line"
  assert_contains "$out" "nav.status: $delivered" "the folded line is shown: $delivered"
  # The supervisor's own --summary drain names the fold (its auto-ack also needs a live
  # watcher, which a home with a task record asserts and this fixture does not run).
  d=$(make_case mate-fold-summary); state="$d/state"
  fresh_task_lines "$state" nav secondmate "$delivered"
  out=$(drain_summary "$state")
  assert_contains "$out" "signal nav.status: no-action - folded 1 routine line(s)" "the verdict names the fold"
  # The same line from a crewmate still wakes: the fold is for a secondmate's relays only.
  d=$(make_case ship-wake); state="$d/state"
  fresh_task_lines "$state" w1 ship "$delivered"
  rc=0; quiet_ack "$state" || rc=$?
  assert_equals 10 "$rc" "a crewmate's merge handoff delivery still wakes"
  opt_out
  pass "a secondmate's merge handoff delivery folds; the next drain shows it; a crewmate's does not fold"
}

# FLEET-618: every secondmate line that asks the parent for something, reports a merge, a failure
# or a decision, or must be relayed still wakes.
test_secondmate_captain_relevant_lines_still_wake() {
  local d state rc n=0 out line
  local ready='done [key=child-pr-c1] [at=1794000000]: child c1 PR ready: https://github.com/o/r/pull/22 mode=direct-PR yolo=on'
  opt_in
  for line in \
    'done [key=merged-c1] [at=1794000000]: merged c1 https://github.com/o/r/pull/22 external' \
    "$ready" \
    'working [key=linux-run-pc1] [handoff=deepthought] [at=1794000000]: admission please for PR https://github.com/o/r/pull/23 at head abc' \
    'working [key=pc1-admit] [handoff=navigator] [at=1794000000]: PR 23 admission started on boat' \
    'resolved [key=linux-run-pc1] [handoff=deepthought] [at=1794000000]: withdraw the admission ask' \
    'paused [wait=job] [handoff=navigator] [at=1794000000]: admission run; until 2099-01-01T00:00Z' \
    'working [handoff=slarti] [at=1794000000]: merge handoff delivered to home slarti inbox: https://github.com/o/r/pull/21' \
    'working [corr=0123456789abcdef] [at=1794000000]: merge handoff delivered to home slarti inbox: https://github.com/o/r/pull/21' \
    'done [corr=0123456789abcdef] [at=1794000000]: freed 52G on the gate host' \
    'note [at=1794000000]: heads-up, the retrain timer fires at 18:00Z' \
    'needs-decision [key=pick] [at=1794000000]: REST or RPC' \
    'needs-decision [key=captain-hold-x-1] [cause=policy] [at=1794000000]: captain hold x: approve the plan?' \
    'blocked [key=merge-handoff-25] [cause=external] [dep=pr/o/r/25] [at=1794000000]: [handoff=slarti] https://github.com/o/r/pull/25 is ready to merge' \
    'failed [at=1794000000]: the gate failed twice' \
    'done [at=1794000000]: PR https://github.com/o/r/pull/26 checks green'; do
    n=$((n + 1))
    d=$(make_case "mate-wake-$n"); state="$d/state"
    fresh_task_lines "$state" nav secondmate "$line"
    rc=0; quiet_ack "$state" || rc=$?
    assert_equals 10 "$rc" "a model is needed for the secondmate line: $line"
    [ "$(queue_rows "$state")" = 1 ] || fail "nothing may be acknowledged for: $line"
    out=$(drain_summary "$state")
    assert_contains "$out" "signal nav.status: ACTION" "the supervisor's drain calls it ACTION: $line"
  done
  # A ready line still wakes, whether its batch also delivers that PR's handoff, another PR's
  # handoff, or the same PR's handoff before it.
  d=$(make_case mate-wake-pair); state="$d/state"
  fresh_task_lines "$state" nav secondmate "$ready" \
    'working [at=1794000005]: merge handoff delivered to home slarti inbox: https://github.com/o/r/pull/22'
  rc=0; quiet_ack "$state" || rc=$?
  assert_equals 10 "$rc" "a ready line followed by its own PR's handoff wakes"
  [ "$(queue_rows "$state")" = 1 ] || fail "nothing may be acknowledged for a ready line and its handoff"
  out=$(drain_summary "$state")
  assert_contains "$out" "signal nav.status: ACTION" "the supervisor's drain calls a ready line and its handoff ACTION"
  d=$(make_case mate-wake-other-url); state="$d/state"
  fresh_task_lines "$state" nav secondmate "$ready" \
    'working [at=1794000005]: merge handoff delivered to home slarti inbox: https://github.com/o/r/pull/99'
  rc=0; quiet_ack "$state" || rc=$?
  assert_equals 10 "$rc" "a ready line next to another PR's handoff wakes"
  d=$(make_case mate-wake-order); state="$d/state"
  fresh_task_lines "$state" nav secondmate \
    'working [at=1794000000]: merge handoff delivered to home slarti inbox: https://github.com/o/r/pull/22' "$ready"
  rc=0; quiet_ack "$state" || rc=$?
  assert_equals 10 "$rc" "a ready line after the handoff line wakes"
  opt_out
  pass "a secondmate's merge record, PR ready (with or without its handoff), handoff-tagged, correlated, note, decision, hold, blocked, failed and done-with-PR lines all still wake"
}

# A merger home's PR return (bin/fm-secondmate-report.sh --pr-return) is a paused wait on the
# owner home, not a captain ask, yet main must relay it, so it wakes even while the merger reads
# paused: with the owner named, with the owner unconfirmed, and with no owner identified at all.
# The plain external pause beside them is the control that shows a paused merger does fold.
test_secondmate_pr_return_lines_wake() {
  local d state rc n=0 out line
  local url=https://github.com/o/r/pull/42
  opt_in
  for line in \
    "paused [key=pr-return-42] [cause=external] [dep=pr/o/r/42] [at=1794000000]: [handoff=ios] $url returned: landing checks failed" \
    "paused [key=pr-return-42] [cause=external] [dep=pr/o/r/42] [at=1794000000]: [handoff=ios] $url returned: landing checks failed (parent relay required because delivery to owner home ios was unconfirmed)" \
    "paused [key=pr-return-42] [cause=external] [dep=pr/o/r/42] [at=1794000000]: $url returned: landing checks failed (parent relay required because the handoff did not identify an owner home)"; do
    n=$((n + 1))
    d=$(make_case "mate-return-$n"); state="$d/state"
    fresh_task_lines "$state" slarti secondmate "$line"
    crew_state "$state" slarti 'state: paused · source: status-log · x'
    rc=0; quiet_ack "$state" || rc=$?
    assert_equals 10 "$rc" "a model is needed to relay the PR return: $line"
    [ "$(queue_rows "$state")" = 1 ] || fail "nothing may be acknowledged for: $line"
    out=$(drain_summary "$state")
    assert_contains "$out" "signal slarti.status: ACTION" "the supervisor's drain calls the PR return ACTION: $line"
  done
  d=$(make_case mate-return-control); state="$d/state"
  fresh_task_lines "$state" slarti secondmate \
    'paused [cause=external] [dep=pr/o/r/43] [at=1794000000]: waiting on the other owner merge'
  crew_state "$state" slarti 'state: paused · source: status-log · x'
  rc=0; quiet_ack "$state" || rc=$?
  assert_equals 0 "$rc" "a plain external pause on a paused merger folds, so the cases above are not vacuous"
  opt_out
  pass "a secondmate's paused PR return wakes main in all three forms while an ordinary external pause folds"
}

# Durable-state recovery: a status file whose task record is missing or unreadable is not a
# secondmate's, so its relay lines wake; once the record names a secondmate the same line folds.
test_secondmate_fold_needs_a_readable_task_record() {
  local d state out rc=0 ann
  local delivered='working [at=1794000000]: merge handoff delivered to home slarti inbox: https://github.com/o/r/pull/21'
  d=$(make_case mate-record); state="$d/state"
  printf '%s\n' "$delivered" > "$state/m1.status"
  ann=$(annotation m1.status "$delivered")
  out=$(classify "$state" "$(row 1 signal m1.status 'signal: m1.status')" "$ann") || rc=$?
  assert_equals 1 "$rc" "no task record is not a secondmate"
  assert_contains "$out" "ACTION - unread working line" "the relay wakes"
  mkdir "$state/m1.meta"
  rc=0; out=$(classify "$state" "$(row 1 signal m1.status 'signal: m1.status')" "$ann") || rc=$?
  assert_equals 1 "$rc" "an unreadable task record is not a secondmate"
  rmdir "$state/m1.meta"
  printf 'kind=secondmate\n' > "$state/m1.meta"
  rc=0; out=$(classify "$state" "$(row 1 signal m1.status 'signal: m1.status')" "$ann") || rc=$?
  assert_equals 0 "$rc" "with the record readable the relay folds"
  assert_contains "$out" "no-action - folded 1 routine line(s)" "and the verdict names the fold"
  pass "a relay line wakes while its task record is missing or unreadable, and folds once the record names a secondmate"
}

# Durable-state recovery: a status log the classifier cannot read, or whose unread block it cannot
# find, never folds a repeat ask; once the log is readable the same repeat folds.
test_repeat_ask_with_unreadable_history_wakes_then_recovers() {
  local d state out rc=0 ann
  d=$(make_case repeat-unreadable); state="$d/state"
  crew_state "$state" u1 'state: paused · source: status-log · x'
  ann=$(annotation u1.status 'needs-decision [key=k] [at=200]: pick A or B')
  # No status log at all: the history is missing, not empty.
  out=$(classify "$state" "$(row 1 signal u1.status 'needs-decision:u1.status')" "$ann") || rc=$?
  assert_equals 1 "$rc" "a missing log is not an empty history"
  assert_contains "$out" "ACTION - unread needs-decision line" "the ask wakes"
  # A log that does not hold the annotated block (rotated or rewritten since the drain read it).
  printf 'needs-decision [key=k] [at=100]: pick A or B\n' > "$state/u1.status"
  rc=0; out=$(classify "$state" "$(row 1 signal u1.status 'needs-decision:u1.status')" "$ann") || rc=$?
  assert_equals 1 "$rc" "an unread block not found in the log wakes"
  # Valid input: the same repeat folds.
  printf 'needs-decision [key=k] [at=200]: pick A or B\n' >> "$state/u1.status"
  rc=0; out=$(classify "$state" "$(row 1 signal u1.status 'needs-decision:u1.status')" "$ann") || rc=$?
  assert_equals 0 "$rc" "with the log readable the repeat folds"
  pass "a repeat ask whose history is missing or does not match wakes, and folds once the log is readable"
}

test_recovery_only_drain_is_auto_acked() {
  local d state out
  d=$(make_case drain-recovery); state="$d/state"
  # A recovery episode with an empty queue: the rearm-resurface shape, where the
  # watcher restarted and published a downtime marker but queued no row.
  opt_out
  FM_STATE_OVERRIDE="$state" bash -c '. "$1"; fm_recovery_marker_publish "$STATE/.watcher-down" downtime' _ "$ROOT/bin/fm-wake-lib.sh" \
    || fail "could not publish the downtime marker"
  opt_in
  out=$(drain_summary "$state")
  assert_contains "$out" "WAKE SUMMARY (recovery only, no queued wake rows)" "a summary is printed on the empty-queue path"
  assert_contains "$out" "WAKE AUTO-ACKED: 0 wake(s) classified no-action and acknowledged through 0" "the episode is retired"
  out=$(drain_summary "$state")
  assert_not_contains "$out" "WAKE_ACK_REQUIRED" "the recovery episode no longer asks for an acknowledgement"
  opt_out
  pass "a recovery episode with no queued rows is retired by the auto-ack when the home opts in"
}

# Pins existing behavior, not a FLEET-617 fix: with config/wake-auto-ack, the Stop hook
# already retires a recovery episode with no queued rows without a model. FLEET-617 has no
# code change; a non-successor recovery with queued rows holds only unacknowledged rows,
# which must be re-presented, and homes without the opt-in or a non-Claude primary still
# wake the model on every rearm-resurface.
test_quiet_ack_retires_an_empty_recovery_episode() {
  local d state rc=0 token out
  d=$(make_case quiet-recovery); state="$d/state"
  opt_out
  FM_STATE_OVERRIDE="$state" bash -c '. "$1"; fm_recovery_marker_publish "$STATE/.watcher-down" downtime' _ "$ROOT/bin/fm-wake-lib.sh" \
    || fail "could not publish the downtime marker"
  rc=0; quiet_ack "$state" || rc=$?
  assert_equals 11 "$rc" "without the opt-in the empty episode is left for a model"
  opt_in
  rc=0; quiet_ack "$state" || rc=$?
  assert_equals 0 "$rc" "with the opt-in an empty recovery episode needs no model"
  token=$(FM_STATE_OVERRIDE="$state" bash -c '. "$1"; fm_recovery_marker_snapshot "$STATE/.watcher-down"; printf "%s" "$FM_RECOVERY_MARKER_TOKEN"' _ "$ROOT/bin/fm-wake-lib.sh")
  case "$token" in acked:*) ;; *) fail "the episode must be acknowledged, got: $token" ;; esac
  out=$(drain_summary "$state")
  assert_not_contains "$out" "WAKE_ACK_REQUIRED" "nothing is left to acknowledge"
  assert_contains "$out" "WAKE AUTO-ACKED WHILE NO MODEL WAS WOKEN: 1 wake(s)" "the next real drain reports the retired episode"
  assert_contains "$out" "recovery=1" "as a recovery"
  opt_out
  pass "--quiet-ack retires an empty recovery episode without a model when the home opts in"
}

test_a_broken_classifier_shows_the_raw_rows_and_acknowledges_nothing() {
  local d state out
  d=$(make_case drain-broken); state="$d/state"
  opt_in
  mkdir -p "$d/bin"
  cp -R "$ROOT/bin/." "$d/bin/"
  chmod -x "$d/bin/fm-wake-summary.sh"
  append_wake "$state" check merged-gone-x 'check: merge landed: gone https://github.com/o/r/pull/5'
  out=$(FM_STATE_OVERRIDE="$state" "$d/bin/fm-wake-drain.sh" --summary 2>&1)
  assert_contains "$out" "WAKE SUMMARY UNAVAILABLE (classified 0 of 1 wake rows)" "the failure is stated"
  assert_contains "$out" "check: merge landed: gone" "the raw row is shown, never hidden"
  assert_contains "$out" "WAKE_ACK_REQUIRED" "the ack command is printed"
  assert_not_contains "$out" "AUTO-ACKED" "nothing is auto-acknowledged"
  [ "$(queue_rows "$state")" = 1 ] || fail "the row must stay queued"
  opt_out
  pass "a classifier that cannot run shows the raw wake rows and acknowledges nothing"
}

# --- --quiet-ack (the Stop hook's no-wake path) ----------------------------

quiet_ack() { # <state>: exit status of the quiet drain, its output in $QUIET_OUT
  local rc=0
  QUIET_OUT=$(FM_STATE_OVERRIDE="$1" "$DRAIN" --quiet-ack 2>&1) || rc=$?
  return "$rc"
}

merge_row() { append_wake "$1" check "merged-$2-x" "check: merge landed: $2 https://github.com/o/r/pull/5"; }

test_quiet_ack_without_the_flag_does_nothing() {
  local d state rc=0
  d=$(make_case quiet-off); state="$d/state"
  opt_out
  merge_row "$state" gone
  quiet_ack "$state" || rc=$?
  assert_equals 11 "$rc" "the mode does not apply without the opt-in"
  assert_equals "" "$QUIET_OUT" "and prints nothing"
  [ "$(queue_rows "$state")" = 1 ] || fail "the row must stay queued"
  pass "--quiet-ack without config/wake-auto-ack exits 11 and touches nothing"
}

test_quiet_ack_acknowledges_a_quiet_batch_and_leaves_one_record() {
  local d state rc=0 out
  d=$(make_case quiet-on); state="$d/state"
  opt_in
  merge_row "$state" gone
  merge_row "$state" gone2
  quiet_ack "$state" || rc=$?
  assert_equals 0 "$rc" "a quiet batch is acknowledged"
  assert_equals "" "$QUIET_OUT" "silently"
  [ "$(queue_rows "$state")" = 0 ] || fail "the batch must be acknowledged: $(cat "$state/.wake-queue")"
  [ "$(wc -l < "$state/.wake-auto-acked" | tr -d ' ')" = 1 ] || fail "one record line expected"
  out=$(drain_summary "$state")
  assert_contains "$out" "WAKE AUTO-ACKED WHILE NO MODEL WAS WOKEN: 2 wake(s) in 1 batch(es)" "the next drain reports it"
  assert_contains "$out" "check=2" "with the kinds"
  out=$(drain_summary "$state")
  assert_not_contains "$out" "WHILE NO MODEL WAS WOKEN" "and only once"
  opt_out
  pass "--quiet-ack acknowledges a quiet batch silently and the next --summary drain reports it once"
}

test_quiet_ack_mixed_batch_wakes_and_consumes_nothing() {
  local d state rc=0 out
  d=$(make_case quiet-mixed); state="$d/state"
  opt_in
  printf 'note: bootstrap\n' > "$state/n1.status"
  FM_STATE_OVERRIDE="$state" "$DRAIN" >/dev/null 2>&1
  printf 'note: the captain said use REST\n' >> "$state/n1.status"
  merge_row "$state" gone
  append_wake "$state" check pr-register 'check: pr-register: t #1 draft'
  quiet_ack "$state" || rc=$?
  assert_equals 10 "$rc" "one action wake means a model is needed"
  [ "$(queue_rows "$state")" = 2 ] || fail "nothing may be acknowledged"
  out=$(drain_summary "$state")
  assert_contains "$out" "the captain said use REST" "the unread status was not consumed by the quiet pass"
  assert_contains "$out" "WAKE SUMMARY (2 wake(s), 1 need action)" "and the supervisor's own drain shows both rows"
  opt_out
  pass "a mixed batch (and an unread note) leaves everything for the supervisor's own drain"
}

test_quiet_ack_fresh_pause_wakes_and_consumes_nothing() {
  local d state rc=0 out
  d=$(make_case quiet-pause); state="$d/state"
  opt_in
  printf 'note: bootstrap\n' > "$state/p1.status"
  FM_STATE_OVERRIDE="$state" "$DRAIN" >/dev/null 2>&1
  printf 'paused [cause=external]: waiting on the vendor\n' >> "$state/p1.status"
  crew_state "$state" p1 'state: paused · source: status-log · waiting on the vendor'
  append_wake "$state" signal p1.status 'signal: p1.status'
  quiet_ack "$state" || rc=$?
  assert_equals 10 "$rc" "an unread pause needs a model"
  [ "$(queue_rows "$state")" = 1 ] || fail "nothing may be acknowledged"
  out=$(drain_summary "$state")
  assert_contains "$out" "wake annotation:" "the supervisor's drain still has the unread annotation"
  assert_contains "$out" "waiting on the vendor" "with the pause text, not consumed by the quiet pass"
  opt_out
  pass "--quiet-ack exits 10 on a fresh pause and leaves its status line unread"
}

test_quiet_ack_lock_timeout_does_not_report_success() {
  local d state rc=0 holder i
  d=$(make_case quiet-lock); state="$d/state"
  opt_in
  merge_row "$state" gone
  FM_STATE_OVERRIDE="$state" bash -c '
    . "$1"
    fm_lock_acquire_wait "$2"
    printf "ready\n" > "$3"
    exec sleep 30
  ' _ "$ROOT/bin/fm-wake-lib.sh" "$state/.wake-queue.lock" "$d/queue.ready" &
  holder=$!
  i=0
  while [ "$i" -lt 100 ] && [ ! -s "$d/queue.ready" ]; do sleep 0.05; i=$((i + 1)); done
  [ -s "$d/queue.ready" ] || { kill "$holder" 2>/dev/null || true; fail "queue holder never acquired its lock"; }
  QUIET_OUT=$(FM_STATE_OVERRIDE="$state" FM_STATUS_PRESENTATION_LOCK_TIMEOUT=1 "$DRAIN" --quiet-ack 2>&1) || rc=$?
  kill "$holder" 2>/dev/null || true
  wait "$holder" 2>/dev/null || true
  assert_equals 10 "$rc" "a quiet drain that could not take the queue lock acknowledged nothing"
  [ "$(queue_rows "$state")" = 1 ] || fail "the row must stay queued"
  [ ! -e "$state/.wake-auto-acked" ] || fail "no auto-ack record may be left"
  opt_out
  pass "--quiet-ack exits 10, not 0, when the queue lock stays held past the presentation timeout"
}

test_quiet_ack_error_exit_after_handling_restores_downtime() {
  local d c state rc=0 token
  d=$(make_case quiet-error); state="$d/state"
  c=$(make_case quiet-error-control)
  opt_in
  merge_row "$state" gone
  merge_row "$c/state" gone
  mkdir -p "$d/bin"
  cp -R "$ROOT/bin/." "$d/bin/"
  QUIET_OUT=$(FM_STATE_OVERRIDE="$c/state" "$d/bin/fm-wake-drain.sh" --quiet-ack 2>&1) || rc=$?
  case "$rc" in 0|10) ;; *) fail "the copied drain must reach classification without the injection (rc $rc): $QUIET_OUT" ;; esac
  printf '\nfm_wake_print_deduped() { return 1; }\n' >> "$d/bin/fm-wake-lib.sh"
  rc=0
  QUIET_OUT=$(FM_STATE_OVERRIDE="$state" "$d/bin/fm-wake-drain.sh" --quiet-ack 2>&1) || rc=$?
  [ "$rc" -ne 0 ] || fail "a quiet drain that failed after beginning handling must not report success"
  [ "$rc" -ne 10 ] || fail "the injected failure must take an error exit, not the classified one: $QUIET_OUT"
  assert_not_contains "$QUIET_OUT" "wake drain:" "no earlier drain error preceded the injected dedupe failure"
  [ "$(queue_rows "$state")" = 1 ] || fail "the row must stay queued"
  token=$(FM_STATE_OVERRIDE="$state" bash -c '. "$1"; fm_recovery_marker_snapshot "$STATE/.watcher-down"; printf "%s" "$FM_RECOVERY_MARKER_TOKEN"' _ "$ROOT/bin/fm-wake-lib.sh")
  case "$token" in
    pending:downtime:*|announced:downtime:*) ;;
    *) fail "the recovery marker must be back in downtime so the Stop hook can rewake, got: $token" ;;
  esac
  opt_out
  pass "--quiet-ack that fails after beginning handling exits non-zero and leaves the recovery marker in downtime"
}

test_open_decisions_unchanged_since_last_presented() {
  local d state rc=0 out
  d=$(make_case quiet-od); state="$d/state"
  opt_in
  printf 'needs-decision [key=k1]: pick one\nneeds-decision [key=k2]: pick two\n' > "$state/other.status"
  merge_row "$state" gone
  # Nothing presented yet: the section is new to the model, so a model is needed.
  quiet_ack "$state" || rc=$?
  assert_equals 10 "$rc" "an OPEN DECISIONS section no model has seen wakes"
  out=$(drain_summary "$state")
  assert_contains "$out" "OPEN DECISIONS" "the real wake prints it"
  assert_not_contains "$out" "AUTO-ACKED" "and does not auto-ack a new section"
  # Identical set: quiet.
  rc=0; quiet_ack "$state" || rc=$?
  assert_equals 0 "$rc" "a byte-identical set is quiet"
  [ "$(queue_rows "$state")" = 0 ] || fail "the batch must be acknowledged"
  # The unchanged section still prints on the next real wake.
  merge_row "$state" gone2
  append_wake "$state" check pr-register 'check: pr-register: t #1 draft'
  out=$(drain_summary "$state")
  assert_contains "$out" "[key=k1] needs-decision: pick one" "the unchanged section still prints"
  FM_STATE_OVERRIDE="$state" "$DRAIN" --ack-through 2 --recovery-generation "$(sed -n 's/.*--recovery-generation //p' <<<"$out" | head -1)" >/dev/null 2>&1 || true
  : > "$state/.wake-queue"
  # One changed line wakes.
  merge_row "$state" gone3
  printf 'needs-decision [key=k1]: pick one, reworded\n' >> "$state/other.status"
  rc=0; quiet_ack "$state" || rc=$?
  assert_equals 10 "$rc" "a changed decision line wakes the model"
  drain_summary "$state" >/dev/null
  : > "$state/.wake-queue"
  # A new key wakes.
  merge_row "$state" gone4
  printf 'needs-decision [key=k3]: a third\n' >> "$state/other.status"
  rc=0; quiet_ack "$state" || rc=$?
  assert_equals 10 "$rc" "a new decision key wakes the model"
  drain_summary "$state" >/dev/null
  : > "$state/.wake-queue"
  # A removed key wakes.
  merge_row "$state" gone5
  printf 'resolved [key=k3]: done\n' >> "$state/other.status"
  rc=0; quiet_ack "$state" || rc=$?
  assert_equals 10 "$rc" "a removed decision key wakes the model"
  opt_out
  pass "an OPEN DECISIONS section byte-identical to the last presented one is quiet; a new, changed or removed decision wakes the model"
}

test_open_decisions_unchanged_does_not_hide_unread_status() {
  local d state rc=0
  d=$(make_case quiet-od-unread); state="$d/state"
  opt_in
  printf 'needs-decision [key=k1]: pick one\n' > "$state/other.status"
  printf 'note: bootstrap\n' > "$state/n1.status"
  FM_STATE_OVERRIDE="$state" "$DRAIN" >/dev/null 2>&1
  merge_row "$state" gone
  drain_summary "$state" >/dev/null
  printf 'note: new information\n' >> "$state/n1.status"
  quiet_ack "$state" || rc=$?
  assert_equals 10 "$rc" "UNREAD STATUS wakes even with an unchanged OPEN DECISIONS section"
  opt_out
  pass "an unread status line wakes the model even when OPEN DECISIONS is unchanged"
}

test_every_classified_wake_is_counted_once() {
  local d state out
  d=$(make_case counters); state="$d/state"
  opt_in
  merge_row "$state" gone
  append_wake "$state" check pr-register 'check: pr-register: t #1 draft'
  drain_summary "$state" >/dev/null
  drain_summary "$state" >/dev/null
  out=$(cat "$state/.wake-classified.jsonl")
  [ "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" = 2 ] || fail "each wake is counted once, not per drain: $out"
  assert_contains "$out" '"kind":"check","verdict":"no-action","auto_acked":false' "the quiet wake, not acknowledged because its batch was mixed"
  assert_contains "$out" '"verdict":"action","auto_acked":false' "the action wake"
  : > "$state/.wake-queue"; rm -f "$state/.wake-classified.jsonl"
  merge_row "$state" gone9
  quiet_ack "$state" || fail "the quiet batch must be acknowledged"
  assert_contains "$(cat "$state/.wake-classified.jsonl")" '"verdict":"no-action","auto_acked":true' "an acknowledged wake is marked auto_acked"
  opt_out
  pass "state/.wake-classified.jsonl records ts, kind, verdict and auto_acked once per wake"
}

test_non_summary_drain_is_unchanged() {
  local d state out
  d=$(make_case drain-plain); state="$d/state"
  opt_in
  append_wake "$state" check merged-gone-x 'check: merge landed: gone https://github.com/o/r/pull/5'
  out=$(FM_STATE_OVERRIDE="$state" "$DRAIN" 2>&1)
  assert_contains "$out" "check: merge landed: gone" "the raw row is printed"
  assert_contains "$out" "WAKE_ACK_REQUIRED" "the ack command is printed"
  assert_not_contains "$out" "AUTO-ACKED" "the plain drain never auto-acks"
  [ "$(queue_rows "$state")" = 1 ] || fail "the plain drain must not acknowledge"
  opt_out
  pass "without --summary the drain output and behavior are unchanged even with the opt-in"
}

test_summary_flag_is_exclusive() {
  local d state rc=0
  d=$(make_case drain-usage); state="$d/state"
  FM_STATE_OVERRIDE="$state" "$DRAIN" --summary --ack-through 1 --recovery-generation x >/dev/null 2>&1 || rc=$?
  assert_equals 2 "$rc" "--summary with an acknowledgement is a usage error"
  pass "--summary cannot be combined with --ack-through"
}

test_quiet_ack_without_the_flag_does_nothing
test_quiet_ack_acknowledges_a_quiet_batch_and_leaves_one_record
test_quiet_ack_mixed_batch_wakes_and_consumes_nothing
test_quiet_ack_fresh_pause_wakes_and_consumes_nothing
test_quiet_ack_lock_timeout_does_not_report_success
test_quiet_ack_error_exit_after_handling_restores_downtime
test_open_decisions_unchanged_since_last_presented
test_open_decisions_unchanged_does_not_hide_unread_status
test_every_classified_wake_is_counted_once
test_signal_pause_batch_is_auto_acked_and_a_new_decision_is_not
test_signal_without_annotation_reads_the_newest_status_line
test_signal_on_a_presented_declared_pause_is_no_action
test_rows_are_classified_concurrently_and_printed_in_queue_order
test_a_job_count_of_one_gives_the_same_lines
test_a_job_that_dies_without_a_verdict_still_counts_as_action
test_no_classifier_child_outlives_the_classifier
test_signal_on_an_unread_pause_needs_action
test_turn_ended_inside_a_watched_job_wait_folds_and_every_other_case_wakes
test_signal_refusals
test_stale_on_a_declared_pause
test_stale_on_a_captain_held_task
test_merge_landed
test_office_lane_delivery
test_other_rows_need_action
test_mixed_batch_exits_nonzero
test_summary_prints_one_line_per_wake_and_the_ack_command
test_all_no_action_batch_is_auto_acked
test_mixed_batch_acknowledges_nothing
test_sections_block_the_auto_ack
test_recovery_only_drain_is_auto_acked
test_first_sight_routine_lines_fold_and_still_print
test_captain_relevant_lines_still_wake
test_repeated_decision_folds_only_when_identical_and_open
test_repeat_ask_with_unreadable_history_wakes_then_recovers
test_secondmate_relay_lines_fold_and_still_print
test_secondmate_captain_relevant_lines_still_wake
test_secondmate_pr_return_lines_wake
test_secondmate_fold_needs_a_readable_task_record
test_quiet_ack_retires_an_empty_recovery_episode
test_a_broken_classifier_shows_the_raw_rows_and_acknowledges_nothing
test_non_summary_drain_is_unchanged
test_summary_flag_is_exclusive
