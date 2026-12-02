#!/usr/bin/env bash
# Behavior tests for idle worker compaction (bin/fm-idle-worker-compact.sh and
# the "Idle worker compaction" part of bin/fm-warm-compact-lib.sh). Every case
# runs the real tick entry against a throwaway home: real busy records, status
# files, steering inboxes and Claude-shaped transcripts. Only the control plane
# is a stub (FM_IDLE_COMPACT_CONTROL), recording each `compact` it is asked to
# deliver, so a guard is proven by the absence of that call.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

command -v jq >/dev/null 2>&1 || { printf 'skip: jq absent\n'; exit 0; }

TMP_ROOT=$(fm_test_tmproot fm-idle-compact)
HOME_DIR="$TMP_ROOT/home"
STATE="$HOME_DIR/state"
CONFIG="$HOME_DIR/config"
PROJECTS="$TMP_ROOT/projects"
CALLS="$TMP_ROOT/calls"
CONTROL="$TMP_ROOT/control.sh"

cat > "$CONTROL" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FM_TEST_CALLS"
[ ! -s "$FM_TEST_CONTROL_ERR" ] || cat "$FM_TEST_CONTROL_ERR" >&2
exit "$(cat "$FM_TEST_CONTROL_RC")"
SH
chmod +x "$CONTROL"

iso() {  # <epoch> -> 2026-12-02T03:04:05.000Z
  date -u -r "$1" +%Y-%m-%dT%H:%M:%S.000Z 2>/dev/null || date -u -d "@$1" +%Y-%m-%dT%H:%M:%S.000Z
}

slug_of() { printf '%s' "$1" | LC_ALL=C tr -c 'A-Za-z0-9' '-'; }

reset() {
  rm -rf "$HOME_DIR" "$PROJECTS"
  mkdir -p "$STATE" "$CONFIG" "$PROJECTS"
  : > "$CALLS"
  : > "$TMP_ROOT/control.err"
  printf '0' > "$TMP_ROOT/control.rc"
  printf 'enabled=1\n' > "$CONFIG/idle-worker-compact"
}

# worker <id> <idle-seconds> <context-tokens> [harness] [kind]
# A task whose turn ended <idle-seconds> ago and whose last request was made
# then too, holding <context-tokens>.
worker() {
  local id=$1 idle=$2 tokens=$3 harness=${4:-claude} kind=${5:-ship} now wt dir
  now=$(date +%s)
  wt="$TMP_ROOT/wt-$id"
  {
    echo "window=default:w1:p1"
    echo "endpoint_task_id=$id"
    echo "worktree=$wt"
    echo "harness=$harness"
    echo "kind=$kind"
    echo "backend=herdr"
    echo "branch=fm/$id"
  } > "$STATE/$id.meta"
  printf 'g1\n' > "$STATE/$id.busy-gen"
  printf 'v1 gen=g1 seq=1 state=idle source=claude-hook event=stop ts=%s\n' $((now - idle)) > "$STATE/$id.busy-state"
  dir="$PROJECTS/$(slug_of "$wt")"
  mkdir -p "$dir"
  {
    printf '{"type":"user","timestamp":"%s","message":{"content":"hi"}}\n' "$(iso $((now - idle - 30)))"
    printf '{"type":"assistant","timestamp":"%s","message":{"usage":{"input_tokens":10,"cache_read_input_tokens":%s,"cache_creation_input_tokens":0}}}\n' \
      "$(iso $((now - idle)))" $((tokens - 10))
  } > "$dir/session.jsonl"
}

transcript_of() { printf '%s/%s/session.jsonl' "$PROJECTS" "$(slug_of "$TMP_ROOT/wt-$1")"; }

tick() {
  env FM_HOME="$HOME_DIR" FM_IDLE_COMPACT_CONTROL="$CONTROL" FM_IDLE_COMPACT_PROJECTS_ROOT="$PROJECTS" \
    FM_TEST_CALLS="$CALLS" FM_TEST_CONTROL_ERR="$TMP_ROOT/control.err" FM_TEST_CONTROL_RC="$TMP_ROOT/control.rc" \
    bash "$ROOT/bin/fm-idle-worker-compact.sh" tick
}

calls() { wc -l < "$CALLS" | tr -d ' '; }

test_due_idle_worker_is_compacted_once_and_confirmed() {
  reset
  worker w1 3400 200000
  tick
  assert_equals 'w1 compact' "$(cat "$CALLS")" 'an idle worker over the floor inside the window gets one compact'
  tick
  tick
  assert_equals 1 "$(calls)" 'later passes never compact the same idle stretch again'
  assert_equals pending "$(sed -n 's/^result=//p' "$STATE/w1.idle-compact")" 'the attempt waits for its confirmation'
  printf '{"type":"system","subtype":"compact_boundary","timestamp":"%s"}\n' "$(iso "$(date +%s)")" >> "$(transcript_of w1)"
  tick
  assert_equals 1 "$(calls)" 'confirming adds no second compact'
  assert_contains "$(cat "$STATE/idle-worker-compact.log")" 'task=w1 tokens=200000 result=compacted' 'a marker newer than the compact is logged as compacted'
  pass 'a due worker is compacted once per idle stretch and confirmed from the transcript'
}

test_under_the_floor_is_not_compacted() {
  reset
  worker w1 3400 149999
  tick
  assert_equals 0 "$(calls)" 'a worker under 150000 tokens is left alone'
  worker w1 3400 150000
  tick
  assert_equals 1 "$(calls)" 'a worker at exactly the floor is due'
  pass 'the token floor holds a small worker back'
}

test_outside_the_window_is_not_compacted() {
  reset
  worker young 3290 200000
  worker late 3490 200000
  tick
  assert_equals 0 "$(calls)" 'before 55 minutes and from 58 minutes nothing is compacted'
  reset
  worker edge 3300 200000
  tick
  assert_equals 'edge compact' "$(cat "$CALLS")" 'a worker at the start of the window is compacted'
  pass 'the 55 to 58 minute window holds'
}

test_a_cold_conversation_is_not_compacted() {
  reset
  worker w1 3400 200000
  now=$(date +%s)
  printf '{"type":"assistant","timestamp":"%s","message":{"usage":{"input_tokens":1,"cache_read_input_tokens":200000,"cache_creation_input_tokens":0}}}\n' \
    "$(iso $((now - 3600)))" > "$(transcript_of w1)"
  tick
  assert_equals 0 "$(calls)" 'a last request older than the window means the cache is already cold'
  pass 'a cold conversation is not compacted'
}

test_busy_worker_is_not_compacted() {
  reset
  worker w1 3400 200000
  printf 'v1 gen=g1 seq=2 state=busy source=claude-hook event=prompt ts=%s\n' "$(date +%s)" > "$STATE/w1.busy-state"
  tick
  assert_equals 0 "$(calls)" 'a worker mid-turn, such as in a long foreground call, is left alone'
  worker w2 3400 200000
  rm -f "$STATE/w2.busy-state"
  tick
  assert_equals 0 "$(calls)" 'a worker with no busy record is left alone'
  pass 'a busy worker is not compacted'
}

test_worker_with_an_unread_steer_is_not_compacted() {
  reset
  worker w1 3400 200000
  (
    # shellcheck source=bin/fm-task-inbox-lib.sh
    . "$ROOT/bin/fm-task-inbox-lib.sh"
    fm_task_inbox_write "$STATE" w1 'please rebase onto main' >/dev/null
  ) || fail 'could not write a steer'
  tick
  assert_equals 0 "$(calls)" 'an untaken steer keeps the worker uncompacted'
  mkdir -p "$STATE/w1.inbox/handled"
  mv "$STATE"/w1.inbox/*.msg "$STATE/w1.inbox/handled/"
  tick
  assert_equals 1 "$(calls)" 'a steer the worker already took no longer holds it back'
  pass 'an unread steer holds the compaction back'
}

test_non_claude_and_non_worker_tasks_are_not_compacted() {
  reset
  worker codex1 3400 200000 codex
  worker mate1 3400 200000 claude secondmate
  worker scout1 3400 200000 claude scout
  printf 'remote_host=somewhere\n' >> "$STATE/scout1.meta"
  worker ship1 3400 200000 claude ship
  tick
  assert_equals 'ship1 compact' "$(cat "$CALLS")" 'only the local Claude ship is compacted: not codex, not a secondmate, not a remote task'
  worker scout2 3400 200000 claude scout
  tick
  assert_contains "$(cat "$CALLS")" 'scout2 compact' 'a local Claude scout is compacted too'
  pass 'only local Claude ship and scout workers are compacted'
}

test_parked_worker_is_not_compacted() {
  reset
  worker w1 3400 200000
  printf 'needs-decision [at=1] [cause=decision] [key=pick]: which option\n' > "$STATE/w1.status"
  worker w2 3400 200000
  printf 'blocked [at=1] [cause=tool]: no daemon\n' > "$STATE/w2.status"
  worker w3 3400 200000
  printf 'needs-decision [at=1] [cause=decision] [key=pick]: which option\nresolved [at=2] [key=pick]: go with the first\n' > "$STATE/w3.status"
  tick
  assert_equals 'w3 compact' "$(cat "$CALLS")" 'a worker parked at a decision or a block is left alone; one whose decision was answered is not parked'
  pass 'a parked worker is not compacted'
}

test_pause_that_ends_before_the_cache_lapses_is_not_compacted() {
  reset
  worker soon 3400 200000
  printf 'paused [at=1]: waiting on CI until %s\n' "$(iso $(($(date +%s) + 120)) | cut -c1-16)Z" > "$STATE/soon.status"
  worker later 3400 200000
  printf 'paused [at=1]: waiting on review until %s\n' "$(iso $(($(date +%s) + 7200)) | cut -c1-16)Z" > "$STATE/later.status"
  tick
  assert_equals 'later compact' "$(cat "$CALLS")" 'a worker due to wake before the hour is left warm; one asleep past it is compacted'
  pass 'a pause that ends before the cache lapses holds the compaction back'
}

test_an_existing_compaction_is_never_doubled() {
  reset
  worker w1 3400 200000
  printf '{"type":"system","subtype":"compact_boundary","timestamp":"%s"}\n' "$(iso "$(date +%s)")" >> "$(transcript_of w1)"
  tick
  assert_equals 0 "$(calls)" 'a marker after the last request means the context is already compacted'
  pass 'an already compacted conversation is left alone'
}

test_settings_are_overridable() {
  reset
  worker w1 3400 100000
  printf 'enabled=1\nmin-context-tokens=50000\n' > "$CONFIG/idle-worker-compact"
  tick
  assert_equals 1 "$(calls)" 'a lower floor makes the smaller worker due'
  reset
  worker w2 1000 200000
  printf 'enabled=1\nwindow-start-seconds=900\nwindow-end-seconds=1200\n' > "$CONFIG/idle-worker-compact"
  tick
  assert_equals 'w2 compact' "$(cat "$CALLS")" 'a moved window makes a worker idle 1000 seconds due'
  reset
  worker w3 3400 200000
  reset
  worker w4 3400 200000
  printf 'enabled=1\nwindow-start-seconds=4000\nwindow-end-seconds=3000\nmin-context-tokens=abc\n' > "$CONFIG/idle-worker-compact"
  tick
  assert_equals 1 "$(calls)" 'an inverted window and an unusable value fall back to the defaults'
  pass 'the window, the floor and the switch are settings'
}

test_the_feature_is_off_unless_enabled() {
  reset
  worker w1 3400 200000
  rm -f "$CONFIG/idle-worker-compact"
  tick
  assert_equals 0 "$(calls)" 'an absent config file leaves the feature off'
  printf 'min-context-tokens=50000\n' > "$CONFIG/idle-worker-compact"
  tick
  assert_equals 0 "$(calls)" 'a config file with no enabled line leaves the feature off'
  printf 'enabled=0\n' > "$CONFIG/idle-worker-compact"
  tick
  assert_equals 0 "$(calls)" 'enabled=0 leaves the feature off'
  [ ! -e "$STATE/w1.idle-compact" ] || fail 'an off feature must leave no record'
  printf 'enabled=1\n' > "$CONFIG/idle-worker-compact"
  tick
  assert_equals 'w1 compact' "$(cat "$CALLS")" 'enabled=1 turns the feature on'
  pass 'the feature is off unless the home sets enabled=1'
}

test_a_refusal_is_retried_and_a_failed_attempt_is_not() {
  reset
  worker w1 3400 200000
  printf 'error: task w1 reads busy, not idle; refusing to type /compact into a running turn\n' > "$TMP_ROOT/control.err"
  printf '1' > "$TMP_ROOT/control.rc"
  tick
  tick
  assert_equals 2 "$(calls)" 'a refusal before anything was typed is retried while the window lasts'
  [ ! -e "$STATE/w1.idle-compact" ] || fail 'a refusal must leave no record'
  printf 'error: compact-delivered w1 submit=unconfirmed; the composer read pending\n' > "$TMP_ROOT/control.err"
  tick
  tick
  assert_equals 3 "$(calls)" 'an attempt the verb could not confirm is not retried in its spell'
  assert_contains "$(cat "$STATE/idle-worker-compact.log")" 'task=w1 tokens=200000 result=failed reason=submit-unconfirmed' 'the failure is logged'
  pass 'a refusal is retried and a failed attempt is not'
}

test_a_compact_with_no_marker_is_logged_as_failed() {
  reset
  worker w1 3400 200000
  tick
  assert_equals pending "$(sed -n 's/^result=//p' "$STATE/w1.idle-compact")" 'the attempt is pending'
  printf 'spell=g1:1\nsent=%s\ntokens=200000\nresult=pending\n' $(($(date +%s) - 400)) > "$STATE/w1.idle-compact"
  tick
  assert_contains "$(cat "$STATE/idle-worker-compact.log")" 'result=failed reason=no-marker' 'five minutes without a marker is a failure'
  tick
  assert_equals 1 "$(calls)" 'a failure is never retried'
  pass 'a compact that never shows a marker is logged as failed once'
}

test_a_new_turn_starts_a_new_spell() {
  reset
  worker w1 3400 200000
  tick
  printf '{"type":"system","subtype":"compact_boundary","timestamp":"%s"}\n' "$(iso "$(date +%s)")" >> "$(transcript_of w1)"
  tick
  worker w1 3400 200000
  printf 'v1 gen=g1 seq=3 state=idle source=claude-hook event=stop ts=%s\n' $(($(date +%s) - 3400)) > "$STATE/w1.busy-state"
  tick
  assert_equals 2 "$(calls)" 'the next idle stretch can be compacted again'
  pass 'each idle stretch is compacted at most once'
}

test_entry_script_usage_and_unreadable_home() {
  reset
  env FM_HOME="$HOME_DIR" bash "$ROOT/bin/fm-idle-worker-compact.sh" >/dev/null 2>&1
  assert_equals 2 "$?" 'no argument is a usage error'
  env FM_HOME="$TMP_ROOT/nowhere" bash "$ROOT/bin/fm-idle-worker-compact.sh" tick
  assert_equals 0 "$?" 'a home with no state exits quietly'
  pass 'the entry script refuses a bad call and tolerates a missing home'
}

test_the_watcher_starts_the_pass_on_its_cadence() {
  local fakebin watch_pid i=0 waited
  reset
  fakebin=$(fm_fakebin "$TMP_ROOT")
  for tool in tmux herdr; do
    printf '#!/usr/bin/env bash\nexit 1\n' > "$fakebin/$tool"
    chmod +x "$fakebin/$tool"
  done
  mkdir -p "$HOME_DIR/data"
  worker w1 3400 200000
  fm_test_track_watcher_state "$STATE"
  PATH="$fakebin:$PATH" FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$HOME_DIR" \
    FM_IDLE_COMPACT_CONTROL="$CONTROL" FM_IDLE_COMPACT_PROJECTS_ROOT="$PROJECTS" \
    FM_TEST_CALLS="$CALLS" FM_TEST_CONTROL_ERR="$TMP_ROOT/control.err" FM_TEST_CONTROL_RC="$TMP_ROOT/control.rc" \
    FM_IDLE_COMPACT_TICK_SECS=1 FM_POLL=1 FM_SIGNAL_GRACE=0 \
    FM_CHECK_INTERVAL=9999999 FM_HEARTBEAT=9999999 \
    bash "$ROOT/bin/fm-watch.sh" > "$TMP_ROOT/watch.out" 2> "$TMP_ROOT/watch.err" &
  # shellcheck disable=SC2031 # $! is this function's own background watcher; lib.sh's subshell jobs are unrelated.
  watch_pid=$!
  while [ "$(calls)" -lt 1 ] && [ "$i" -lt 150 ]; do
    kill -0 "$watch_pid" 2>/dev/null || break
    sleep 0.1
    i=$((i + 1))
  done
  waited=$i
  kill "$watch_pid" >/dev/null 2>&1 || true
  wait "$watch_pid" >/dev/null 2>&1 || true
  assert_equals 'w1 compact' "$(head -n 1 "$CALLS")" "the watcher's own pass compacted the due worker (waited ${waited} ticks of 0.1s)"
  pass 'the watcher starts the pass on its cadence'
}

fm_test_run \
  test_due_idle_worker_is_compacted_once_and_confirmed \
  test_under_the_floor_is_not_compacted \
  test_outside_the_window_is_not_compacted \
  test_a_cold_conversation_is_not_compacted \
  test_busy_worker_is_not_compacted \
  test_worker_with_an_unread_steer_is_not_compacted \
  test_non_claude_and_non_worker_tasks_are_not_compacted \
  test_parked_worker_is_not_compacted \
  test_pause_that_ends_before_the_cache_lapses_is_not_compacted \
  test_an_existing_compaction_is_never_doubled \
  test_settings_are_overridable \
  test_the_feature_is_off_unless_enabled \
  test_a_refusal_is_retried_and_a_failed_attempt_is_not \
  test_a_compact_with_no_marker_is_logged_as_failed \
  test_a_new_turn_starts_a_new_spell \
  test_entry_script_usage_and_unreadable_home \
  test_the_watcher_starts_the_pass_on_its_cadence
