#!/usr/bin/env bash
# Behavior tests for bin/fm-parent-route-inbox-check.sh (FLEET-250): the lock
# holder of a secondmate home hears about unread parent-route inbox messages
# whatever pane the parent's endpoint record names, and an endpoint record that
# is not the lock holder is reported. Fixtures only: a fake home, real processes
# standing in for the lock holder and for a pane's shell, and a herdr stub
# in place of a live Herdr.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

command -v perl >/dev/null 2>&1 || { echo "skip: perl not found"; exit 0; }

TMP_ROOT=$(fm_test_tmproot fm-parent-route-inbox-check)
CHECK="$ROOT/bin/fm-parent-route-inbox-check.sh"
HOLDER_PID=
OTHER_PID=

cleanup_procs() {
  local p
  for p in $HOLDER_PID $OTHER_PID; do kill "$p" 2>/dev/null || true; done
}
trap cleanup_procs EXIT

# A seeded secondmate home <root>/home (id gil) whose state/.lock is held by a
# live process that reads as a harness (a sleep named claude) and a second
# process that stands for another pane's shell.
make_home() {  # <name> -> prints home
  local home="$TMP_ROOT/$1"
  mkdir -p "$home/state/parent-route/gil.inbox" "$home/config"
  printf 'gil\n' > "$home/.fm-secondmate-home"
  printf '%s' "$home"
}

start_procs() {
  (exec -a claude sleep 120) &
  HOLDER_PID=$!
  sleep 120 &
  OTHER_PID=$!
}

hold_lock() {  # <home>
  printf '%s\n' "$HOLDER_PID" > "$1/state/.lock"
}

age_file() {  # <path> <seconds old>
  perl -e '$t = time - $ARGV[0]; utime $t, $t, $ARGV[1]' "$2" "$1"
}

add_msg() {  # <home> <name> <seconds old>
  printf 'steer\n' > "$1/state/parent-route/gil.inbox/$2.msg"
  age_file "$1/state/parent-route/gil.inbox/$2.msg" "$3"
}

record_meta() {  # <home> <proc_root> <window>
  fm_write_meta "$1/state/parent-route/gil.meta" \
    "window=$3" "endpoint_task_id=gil" "kind=secondmate" "harness=claude" "proc_root=$2"
}

sweep() {  # <home>
  FM_HOME="$1" FM_STATE_OVERRIDE="$1/state" "$CHECK" sweep 2>"$1/sweep.err"
}

test_old_unread_message_wakes_whatever_pane_the_record_names() {
  local home out
  home=$(make_home unread)
  start_procs
  hold_lock "$home"
  # The record names a pane the holder is not in: the unread wake must not depend on it.
  record_meta "$home" "$OTHER_PID" fm-remote:wHJ:p2
  add_msg "$home" 1 7200
  out=$(sweep "$home") || fail "unread: sweep failed: $(cat "$home/sweep.err")"
  assert_contains "$out" "parent-route inbox gil: 1 unread message(s), oldest 7" "unread: the wake names the inbox, the count and the age"
  assert_contains "$out" "fm-task-inbox.sh take $home/state/parent-route/gil.inbox" "unread: the wake names the command that reads the inbox"
  cleanup_procs
  pass "an old unread message wakes the lock holder whatever pane the record names"
}

test_fresh_handled_and_non_secondmate_homes_stay_silent() {
  local home out
  home=$(make_home quiet)
  add_msg "$home" 1 10
  mkdir -p "$home/state/parent-route/gil.inbox/handled"
  printf 'done\n' > "$home/state/parent-route/gil.inbox/handled/2.msg"
  age_file "$home/state/parent-route/gil.inbox/handled/2.msg" 7200
  out=$(sweep "$home") || fail "quiet: sweep failed"
  [ -z "$out" ] || fail "quiet: a fresh or handled message woke the home: $out"
  add_msg "$home" 3 7200
  rm -f "$home/.fm-secondmate-home"
  out=$(sweep "$home") || fail "quiet: sweep failed in a primary home"
  [ -z "$out" ] || fail "quiet: a home that is not a secondmate home was checked: $out"
  pass "fresh messages, handled records and non-secondmate homes stay silent"
}

test_unread_wake_repeats_only_after_the_repeat_window_or_a_new_message() {
  local home out
  home=$(make_home repeat)
  add_msg "$home" 1 7200
  out=$(sweep "$home") || fail "repeat: first sweep failed"
  [ -n "$out" ] || fail "repeat: the first sweep did not wake"
  out=$(sweep "$home") || fail "repeat: second sweep failed"
  [ -z "$out" ] || fail "repeat: the same unread set woke twice in a row: $out"
  add_msg "$home" 2 7200
  out=$(sweep "$home") || fail "repeat: third sweep failed"
  assert_contains "$out" "2 unread message(s)" "repeat: a new unread message wakes at once"
  out=$(FM_PARENT_ROUTE_REPEAT_SECS=0 sweep "$home") || fail "repeat: fourth sweep failed"
  [ -z "$out" ] || fail "repeat: a zero repeat window means once-only, got: $out"
  # Age the recorded wake past the repeat window: the same set wakes again.
  perl -pi -e 's/\t\d+$/\t1/' "$home/state/.parent-route-inbox-check"
  out=$(sweep "$home") || fail "repeat: fifth sweep failed"
  assert_contains "$out" "2 unread message(s)" "repeat: the same set wakes again after the repeat window"
  pass "an unread set wakes once, again on change or after the repeat window"
}

test_endpoint_that_is_not_the_lock_holder_is_reported_once() {
  local home out
  home=$(make_home diverged)
  start_procs
  hold_lock "$home"
  record_meta "$home" "$OTHER_PID" fm-remote:wHJ:p2
  out=$(sweep "$home") || fail "diverged: sweep failed: $(cat "$home/sweep.err")"
  assert_contains "$out" "parent-route endpoint gil is not the lock holder" "diverged: the divergence is reported"
  assert_contains "$out" "fm-remote:wHJ:p2" "diverged: the report names the recorded endpoint"
  assert_contains "$out" "held by pid $HOLDER_PID" "diverged: the report names the lock holder"
  out=$(sweep "$home") || fail "diverged: second sweep failed"
  [ -z "$out" ] || fail "diverged: the same divergence woke twice: $out"
  # A new lock holder is a new divergence.
  (exec -a claude sleep 120) &
  kill "$HOLDER_PID" 2>/dev/null || true
  HOLDER_PID=$!
  hold_lock "$home"
  out=$(sweep "$home") || fail "diverged: third sweep failed"
  assert_contains "$out" "held by pid $HOLDER_PID" "diverged: a different lock holder is reported again"
  cleanup_procs
  pass "an endpoint that is not the lock holder is reported once per holder"
}

test_endpoint_containing_the_lock_holder_is_not_reported() {
  local home out
  home=$(make_home bound)
  start_procs
  hold_lock "$home"
  # The test shell is the holder's parent: it stands for the pane's shell.
  record_meta "$home" "$$" fm-remote:wHJ:p2
  out=$(sweep "$home") || fail "bound: sweep failed"
  [ -z "$out" ] || fail "bound: an endpoint that contains the lock holder was reported: $out"
  cleanup_procs
  pass "an endpoint that contains the lock holder is not reported"
}

test_unknown_endpoint_or_lock_is_never_reported() {
  local home out
  home=$(make_home unknown)
  start_procs
  # No lock held.
  record_meta "$home" "$OTHER_PID" fm-remote:wHJ:p2
  out=$(sweep "$home") || fail "unknown: sweep failed without a lock"
  [ -z "$out" ] || fail "unknown: a home with no lock holder was reported: $out"
  # A lock held, but a record with no process root (after an adopt).
  hold_lock "$home"
  fm_write_meta "$home/state/parent-route/gil.meta" "window=fm-remote:wHJ:p2" "kind=secondmate"
  out=$(sweep "$home") || fail "unknown: sweep failed without a proc_root"
  [ -z "$out" ] || fail "unknown: a record with no proc_root was reported: $out"
  cleanup_procs
  pass "no lock holder or no recorded process root is unknown, never diverged"
}

# A `herdr` stub on PATH that answers `pane process-info --pane <pane>` for the
# pane in FAKE_HERDR_PANE with shell pid FAKE_HERDR_SHELL_PID, and fails any
# other call or when FAKE_HERDR_SHELL_PID is unset.
make_herdr_stub() {  # -> prints the stub's bin dir
  local bin="$TMP_ROOT/herdr-bin"
  mkdir -p "$bin"
  cat > "$bin/herdr" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FAKE_HERDR_LOG"
[ -n "${FAKE_HERDR_SHELL_PID:-}" ] || exit 1
[ "$1 $2 $3 $4" = "pane process-info --pane $FAKE_HERDR_PANE" ] || exit 1
printf '{"result":{"type":"pane_process_info","process_info":{"pane_id":"%s","shell_pid":%s,"foreground_processes":[]}}}\n' \
  "$FAKE_HERDR_PANE" "$FAKE_HERDR_SHELL_PID"
SH
  chmod +x "$bin/herdr"
  printf '%s' "$bin"
}

record_adopted_meta() {  # <home> - an adopted record: Herdr ids, no proc_root
  fm_write_meta "$1/state/parent-route/gil.meta" \
    "window=fm-remote:wHJ:p2" "endpoint_task_id=gil" "kind=secondmate" "harness=claude" \
    "herdr_session=fm-remote" "herdr_workspace_id=wHJ" "herdr_tab_id=wHJ:t1" "herdr_pane_id=wHJ:p2"
}

test_adopted_record_is_checked_through_the_live_herdr_pane() {
  local home out bin
  command -v jq >/dev/null 2>&1 || { pass "skip: jq not found"; return 0; }
  home=$(make_home adopted)
  bin=$(make_herdr_stub)
  start_procs
  hold_lock "$home"
  record_adopted_meta "$home"
  export FAKE_HERDR_LOG="$home/herdr.log" FAKE_HERDR_PANE=wHJ:p2
  # The live pane's shell is another process: the record is not the lock holder.
  out=$(FAKE_HERDR_SHELL_PID=$OTHER_PID PATH="$bin:$PATH" sweep "$home") \
    || fail "adopted: sweep failed: $(cat "$home/sweep.err")"
  assert_contains "$out" "parent-route endpoint gil is not the lock holder" "adopted: the divergence is reported from the live pane"
  assert_contains "$out" "pane shell pid $OTHER_PID" "adopted: the report names the live pane's shell"
  assert_contains "$out" "stop the recorded endpoint" "adopted: the report says the live spare must be stopped before adopt"
  assert_contains "$(cat "$home/herdr.log")" "pane process-info --pane wHJ:p2 --session fm-remote" "adopted: the lookup asked the recorded session for the recorded pane"
  # The live pane's shell is the holder's parent: the record is the lock holder.
  rm -f "$home/state/.parent-route-inbox-check"
  out=$(FAKE_HERDR_SHELL_PID=$$ PATH="$bin:$PATH" sweep "$home") || fail "adopted: bound sweep failed"
  [ -z "$out" ] || fail "adopted: a live pane that contains the lock holder was reported: $out"
  # The lookup fails: unknown, never reported.
  out=$(FAKE_HERDR_SHELL_PID='' PATH="$bin:$PATH" sweep "$home") || fail "adopted: failed-lookup sweep failed"
  [ -z "$out" ] || fail "adopted: a failed pane lookup was reported: $out"
  cleanup_procs
  pass "a record with no proc_root is checked through the live Herdr pane's shell"
}

test_watcher_sweep_turns_the_line_into_one_wake() {
  local home out
  home=$(make_home watch)
  start_procs
  hold_lock "$home"
  record_meta "$home" "$OTHER_PID" fm-remote:wHJ:p2
  add_msg "$home" 1 7200
  out=$(FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" FM_CONFIG_OVERRIDE="$home/config" \
    FM_CHECK_INTERVAL=0 FM_POLL=0.02 FM_HEARTBEAT=999999 FM_SIGNAL_GRACE=0 \
    perl -e 'alarm shift; exec @ARGV' 60 "$ROOT/bin/fm-watch.sh" 2>"$home/watch.err") \
    || fail "watch: the watcher failed: $(cat "$home/watch.err")"
  assert_contains "$out" "check: parent-route-inbox: " "watch: the sweep raised the check wake"
  assert_contains "$out" "parent-route inbox gil: 1 unread message(s)" "watch: the wake carries the unread line"
  assert_contains "$out" "parent-route endpoint gil is not the lock holder" "watch: the wake carries the divergence line"
  [ "$(grep -c 'check: parent-route-inbox: ' "$home/state/.wake-queue" 2>/dev/null)" = 1 ] \
    || fail "watch: the wake was not queued exactly once: $(cat "$home/state/.wake-queue" 2>/dev/null)"
  cleanup_procs
  pass "the watcher's check sweep turns the lines into one queued wake"
}

fm_test_run \
  test_old_unread_message_wakes_whatever_pane_the_record_names \
  test_fresh_handled_and_non_secondmate_homes_stay_silent \
  test_unread_wake_repeats_only_after_the_repeat_window_or_a_new_message \
  test_endpoint_that_is_not_the_lock_holder_is_reported_once \
  test_endpoint_containing_the_lock_holder_is_not_reported \
  test_unknown_endpoint_or_lock_is_never_reported \
  test_adopted_record_is_checked_through_the_live_herdr_pane \
  test_watcher_sweep_turns_the_line_into_one_wake
