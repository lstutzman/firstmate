#!/usr/bin/env bash
# Behavior tests for bin/fm-status.sh: the lines it writes read back through bin/fm-classify-lib.sh the
# way hand-written ones do, and a malformed state or tag is refused before anything is written.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

STATUS="$ROOT/bin/fm-status.sh"
TMP_ROOT=$(fm_test_tmproot fm-status)
HOME_DIR="$TMP_ROOT/home"
FILE="$HOME_DIR/state/t1.status"
mkdir -p "$HOME_DIR/state" "$HOME_DIR/config"

run_status() {  # args...
  FM_HOME="$HOME_DIR" bash "$STATUS" t1 "$@"
}

# Run one classifier reader over the last line the helper wrote.
read_back() {  # <function> [<args>...]
  local fn=$1
  shift
  bash -c '. "$1"; shift; fn=$1; shift; "$fn" "$(tail -n 1 "$FILE")" "$@"' _ \
    "$ROOT/bin/fm-classify-lib.sh" "$fn" "$@"
}
export FILE

test_a_wait_reads_back_like_a_hand_written_line() {
  local hand now
  rm -f "$FILE"
  now=$(date +%s)
  run_status paused --key wait-pr --cause external --dep pr/o/r/9 --until 2099-12-10T10:00Z "waits on the merge" \
    || fail "a well-formed wait was refused"
  [ "$(wc -l < "$FILE" | tr -d ' ')" = 1 ] || fail "expected exactly one appended line"
  hand="paused [key=wait-pr] [cause=external] [dep=pr/o/r/9] [at=$now]: waits on the merge; until 2099-12-10T10:00Z"
  for fn in status_line_verb status_line_cause status_line_dep status_line_note status_paused_until; do
    assert_equals "$(bash -c '. "$1"; "$2" "$3"' _ "$ROOT/bin/fm-classify-lib.sh" "$fn" "$hand")" \
      "$(read_back "$fn")" "$fn differs between the helper's line and the hand-written one"
  done
  assert_equals wait-pr "$(read_back _fm_decision_key)" "the key"
  bash -c '. "$1"; status_is_paused "$(tail -n 1 "$2")"' _ "$ROOT/bin/fm-classify-lib.sh" "$FILE" \
    || fail "the helper's wait is not read as paused"
  pass "a wait written by the helper reads back through the classifier like a hand-written one"
}

test_the_stamp_is_the_clock_s_epoch() {
  local before after epoch
  rm -f "$FILE"
  before=$(date +%s)
  run_status working "setup done" || fail "working was refused"
  after=$(date +%s)
  epoch=$(read_back status_line_at_epoch)
  [ "$epoch" -ge "$before" ] && [ "$epoch" -le "$after" ] || fail "stamp $epoch is outside $before..$after"
  assert_equals "working" "$(read_back status_line_verb)" "verb"
  pass "the helper stamps the current epoch, which the classifier reads"
}

test_job_wait_corr_and_blocked_lines() {
  rm -f "$FILE"
  run_status paused --wait-job --wait-log /x/job.log --wait-marker DONE "tests running" || fail "a job wait was refused"
  bash -c '. "$1"; status_is_job_wait "$(tail -n 1 "$2")"' _ "$ROOT/bin/fm-classify-lib.sh" "$FILE" \
    || fail "--wait-job did not read back as a job wait"
  run_status blocked --cause sudo --corr 0123456789abcdef "needs root" || fail "blocked with a corr token was refused"
  assert_equals blocked "$(read_back status_line_verb)" "verb with a corr token"
  assert_equals sudo "$(read_back status_line_cause)" "cause"
  run_status needs-decision --cause decision --key nm-r1-ask "pick one" || fail "needs-decision was refused"
  assert_equals nm-r1-ask "$(read_back _fm_decision_key)" "decision key"
  run_status resolved --key nm-r1-ask "answered" || fail "resolved was refused"
  assert_equals resolved "$(read_back status_line_verb)" "resolved verb"
  run_status note "pipeline changes: none" || fail "note was refused"
  assert_equals note "$(read_back status_line_verb)" "note verb"
  pass "job waits, corr tokens, keyed decisions, resolutions and notes read back"
}

expect_refused() {  # <label> args...
  local label=$1 out rc=0
  shift
  rm -f "$FILE"
  out=$(run_status "$@" 2>&1) || rc=$?
  [ "$rc" -eq 2 ] || fail "$label: expected exit 2, got $rc ($out)"
  [ ! -s "$FILE" ] || fail "$label: a refused line was still written"
}

test_wait_job_names_its_log_in_a_record_tied_to_the_line() {
  local rec at
  rm -f "$FILE" "$HOME_DIR/state/t1.job-wait"
  # shellcheck disable=SC2088 # a literal ~ is what a worker passes; the watcher expands it
  run_status paused --wait-job --wait-log '~/fm-scratch/x/run4.log' --wait-marker '== done' --wait-host deepthought "remote run" \
    || fail "a job wait naming its log was refused"
  rec="$HOME_DIR/state/t1.job-wait"
  at=$(tail -n 1 "$FILE" | sed -n 's/.*\[at=\([0-9]*\)\].*/\1/p')
  assert_equals "$at" "$(sed -n 's/^at=//p' "$rec")" "record at= matches the status line"
  # shellcheck disable=SC2088
  assert_equals '~/fm-scratch/x/run4.log' "$(sed -n 's/^log=//p' "$rec")" "record log"
  assert_equals '== done' "$(sed -n 's/^marker=//p' "$rec")" "record marker"
  assert_equals deepthought "$(sed -n 's/^host=//p' "$rec")" "record host"
  expect_refused "wait tag typed into the text" paused "[wait=job] [at=1]: tests"
  expect_refused "stamp typed into the text" paused "  [at=1]: tests"
  expect_refused "bare wait-job" paused --wait-job "tests running"
  expect_refused "bare wait-job with a deadline" paused --wait-job --until 2099-01-01T00:00Z "tests running"
  expect_refused "bare wait-job with only a host" paused --wait-job --wait-host deepthought "tests running"
  expect_refused "wait-log off wait-job" paused --wait-log /x --wait-marker m "why"
  expect_refused "wait-log without marker" paused --wait-job --wait-log /x "why"
  expect_refused "wait-marker without log" paused --wait-job --wait-marker m "why"
  expect_refused "multi-line marker" paused --wait-job --wait-log /x --wait-marker $'a\nb' "why"
  expect_refused "marker that names success" paused --wait-job --wait-log /x --wait-marker 'NET-RC=0' "why"
  expect_refused "marker that names a zero exit" paused --wait-job --wait-log /x --wait-marker 'exit: 0' "why"
  run_status paused --wait-job --wait-log /x --wait-marker 'RUN10' "why" || fail "a marker that only ends in the digit 0 was refused"
  run_status paused --wait-job --wait-log /x --wait-marker 'HEAVY-DONE' "why" || fail "a marker with no result was refused"
  expect_refused "log with shell characters" paused --wait-job --wait-log '/x;id' --wait-marker m "why"
  expect_refused "bad host" paused --wait-job --wait-log /x --wait-marker m --wait-host '-oProxyCommand=x' "why"
  rm -f "$FILE" "$HOME_DIR/state/t1.job-wait"
  out=$(run_status paused --wait-job "tests running" 2>&1) || true
  case "$out" in *"run_in_background"*"Monitor"*"--wait-log"*"--wait-marker"*) ;; *) fail "the bare wait-job refusal does not name the tracked-task route: $out" ;; esac
  case "$out" in *'&'*) ;; *) fail "the bare wait-job refusal does not say a shell & job wakes nothing: $out" ;; esac
  [ ! -e "$HOME_DIR/state/t1.job-wait" ] || fail "a refused bare wait-job left a job-wait record"
  pass "--wait-log, --wait-marker and --wait-host write a record tied to the status line; malformed ones are refused"
}

test_malformed_input_is_refused_before_anything_is_written() {
  local rc
  expect_refused "unknown state" parked "why"
  expect_refused "bad cause" blocked --cause nope "why"
  expect_refused "cause on working" working --cause tool "why"
  expect_refused "bad dep, no kind" blocked --dep nokind "why"
  expect_refused "bad dep, charset" blocked --dep 'pr/o r/1' "why"
  expect_refused "dep on done" 'done' --dep pr/o/r/1 "why"
  expect_refused "bad key" needs-decision --key 'bad key' "why"
  expect_refused "short corr" blocked --corr abc "why"
  expect_refused "wait-job off pause" blocked --wait-job "why"
  expect_refused "bad until" paused --until tomorrow "why"
  expect_refused "impossible until" paused --until 2026-13-45T99:99Z "why"
  expect_refused "empty text" 'done' "   "
  expect_refused "multi-line text" 'done' $'one\ntwo'
  expect_refused "words before --" working a b -- c
  expect_refused "unknown option" 'done' --bogus "why"
  expect_refused "missing text" 'done'
  rc=0
  FM_HOME="$HOME_DIR" bash "$STATUS" '../x' 'done' "why" >/dev/null 2>&1 || rc=$?
  [ "$rc" -eq 2 ] || fail "a path-like task id was not refused (exit $rc)"
  [ ! -e "$HOME_DIR/x.status" ] || fail "a path-like task id wrote outside the state directory"
  pass "bad states, tags, times and texts are refused with exit 2 and nothing written"
}

test_an_until_that_is_not_in_the_future_is_refused() {
  local past now_min next_min rec out rc
  rec="$HOME_DIR/state/t1.job-wait"
  past=$(date -u -d '5 minutes ago' +%Y-%m-%dT%H:%MZ)
  now_min=$(date -u +%Y-%m-%dT%H:%MZ)
  next_min=$(date -u -d '2 minutes' +%Y-%m-%dT%H:%MZ)
  printf 'working: before\n' > "$FILE"
  printf 'at=1\nlog=/old\nmarker=OLD\nhost=\n' > "$rec"
  for t in "$past" "$now_min"; do
    for st in paused blocked needs-decision; do
      rc=0
      out=$(run_status "$st" --cause tool --until "$t" "why" 2>&1) || rc=$?
      [ "$rc" -eq 2 ] || fail "$st --until $t: expected exit 2, got $rc ($out)"
    done
    rc=0
    out=$(run_status paused --wait-job --wait-log /x --wait-marker M --until "$t" "why" 2>&1) || rc=$?
    [ "$rc" -eq 2 ] || fail "paused --wait-job --until $t: expected exit 2, got $rc ($out)"
    case "$out" in *"$t"*"now "[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]Z*) ;; *) fail "the refusal does not name $t and the current UTC time: $out" ;; esac
  done
  assert_equals 'working: before' "$(cat "$FILE")" "a refused past until changed the status file"
  assert_equals 'at=1 log=/old marker=OLD host=' "$(tr '\n' ' ' < "$rec" | sed 's/ $//')" "a refused past until changed the job-wait record"
  run_status paused --wait-job --wait-log /x --wait-marker M --until "$next_min" "why" || fail "a future minute was refused"
  run_status paused --cause external --dep pr/o/r/9 --until 2099-01-01T00:00Z "why" || fail "a far-future minute was refused"
  rm -f "$FILE" "$rec"
  pass "--until at or before the current minute is refused with exit 2 and nothing written; a later minute is accepted"
}

test_unquoted_words_join_into_one_note() {
  rm -f "$FILE"
  run_status working two words here || fail "an unquoted multi-word note was refused"
  assert_equals "two words here" "$(read_back status_line_note)" "joined note"
  rm -f "$FILE"
  run_status blocked --cause tool two words --key k1 || fail "options after the text were refused"
  assert_equals "two words" "$(read_back status_line_note)" "note before trailing options"
  assert_equals "k1" "$(read_back _fm_decision_key)" "key after the text"
  rm -f "$FILE"
  run_status working -- 'one -dash arg' || fail "the -- form was refused"
  assert_equals "one -dash arg" "$(read_back status_line_note)" "-- form"
  rm -f "$FILE"
  expect_refused "-- with several words" working -- two words
  expect_refused "option-looking word after the text" working two --bogus words
  pass "unquoted words join with single spaces; -- keeps one argument; an unknown option after the text is refused"
}

test_a_custom_pause_verb_is_the_pause_state() {
  rm -f "$FILE"
  FM_CLASSIFY_PAUSED_VERB=awaiting FM_HOME="$HOME_DIR" bash "$STATUS" t1 awaiting --wait-job --wait-log /x/job.log --wait-marker DONE "job" \
    || fail "the configured pause verb was refused"
  FM_CLASSIFY_PAUSED_VERB=awaiting FM_HOME="$HOME_DIR" bash "$STATUS" t1 paused "job" >/dev/null 2>&1 \
    && fail "the default pause verb was accepted under an override"
  pass "the configured pause verb replaces paused"
}

test_the_fleet_ledger_hears_the_append_only_when_enabled() {
  rm -f "$FILE" "$HOME_DIR/state/fleet-ledger.jsonl"
  run_status working "no ledger" || fail "append failed"
  [ ! -e "$HOME_DIR/state/fleet-ledger.jsonl" ] || fail "the ledger recorded a line with its flag absent"
  : > "$HOME_DIR/config/fleet-ledger"
  run_status working "with ledger" || fail "append failed with the ledger on"
  [ -s "$HOME_DIR/state/fleet-ledger.jsonl" ] || fail "the ledger did not record the append"
  rm -f "$HOME_DIR/config/fleet-ledger"
  pass "the fleet ledger is told of the append only when its flag exists"
}

test_an_unmarked_commitment_is_refused() {
  local err rc line phrase before stub="$TMP_ROOT/failing-python"
  rm -f "$FILE"
  while IFS='|' read -r phrase line; do
    rc=0
    err=$(run_status working -- "$line" 2>&1) || rc=$?
    expect_code 2 "$rc" "an unmarked commitment: $line"
    case "$err" in
      *"\"$phrase\""*'fm-commitment.sh add'*reword*) ;;
      *) fail "the refusal must name \"$phrase\" and both ways out, got: $err" ;;
    esac
    [ ! -e "$FILE" ] || fail "a refused line was written: $line"
  done <<'EOF'
from now on|from now on I run the gate first
from now on|- from now on I run the gate first
every time|Every time I push I run the gate
standing|this is my standing rule
EOF
  run_status paused --wait-job --wait-log /tmp/job.log --wait-marker DONE "the build" || fail "the wait was refused"
  before=$(cat "$HOME_DIR/state/t1.job-wait")
  rc=0
  run_status paused "from now on I wait for the build" 2>/dev/null || rc=$?
  expect_code 2 "$rc" "an unmarked commitment on a pause"
  assert_equals "$before" "$(cat "$HOME_DIR/state/t1.job-wait")" "a refused pause leaves the job-wait record alone"
  for line in "from now on I run the gate first [commitment=gate-first]" 'the page said "from now on" once' "tests pass, nothing else to say"; do
    err=$(run_status working "$line" 2>&1) || fail "line refused: $line"
    assert_equals "" "$err" "nothing is printed for: $line"
    assert_equals "$line" "$(read_back status_line_note)" "the written line"
  done
  mkdir -p "$stub"
  printf '#!/bin/sh\nexit 1\n' >"$stub/python3"
  chmod +x "$stub/python3"
  err=$(PATH="$stub:$PATH" run_status working "from now on I run the gate first" 2>&1) \
    || fail "a detector that cannot run must not refuse the line"
  assert_equals "" "$err" "a detector that cannot run says nothing"
  assert_equals "from now on I run the gate first" "$(read_back status_line_note)" "the line written without the detector"
  pass "an unmarked commitment is refused and not written; marked, quoted, ordinary and detector-less lines are written quietly"
}

test_a_failed_append_exits_nonzero() {
  local rc=0
  rm -rf "$FILE"
  mkdir -p "$FILE"
  run_status working "x" >/dev/null 2>&1 || rc=$?
  [ "$rc" -ne 0 ] || fail "the helper succeeded although the append failed"
  rmdir "$FILE"
  pass "a failing append exits nonzero"
}

test_a_wait_reads_back_like_a_hand_written_line
test_the_stamp_is_the_clock_s_epoch
test_job_wait_corr_and_blocked_lines
test_malformed_input_is_refused_before_anything_is_written
test_wait_job_names_its_log_in_a_record_tied_to_the_line
test_an_until_that_is_not_in_the_future_is_refused
test_unquoted_words_join_into_one_note
test_a_custom_pause_verb_is_the_pause_state
test_the_fleet_ledger_hears_the_append_only_when_enabled
test_an_unmarked_commitment_is_refused
test_a_failed_append_exits_nonzero
echo "all fm-status tests passed"
