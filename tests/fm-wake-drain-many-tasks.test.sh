#!/usr/bin/env bash
# tests/fm-wake-drain-many-tasks.test.sh - the drain must stay fast on a home
# with many live tasks and long status logs (FLEET-235: a 98-task home spent
# about two minutes in one --summary drain, so session start hit its limit).
# Two behaviors are pinned through the real drain: the printed sections for a
# mixed fixture are exactly the recorded text (the output the slow per-line
# implementation printed for the same input), and a 100-task home drains
# within a generous CPU bound (about 2.5 times the measured cost; the per-line implementation took about 58s), so a return to per-line forks fails here.
set -u

# shellcheck source=tests/wake-helpers.sh
. "$(dirname "${BASH_SOURCE[0]}")/wake-helpers.sh"

DRAIN="$ROOT/bin/fm-wake-drain.sh"

TMP_ROOT=$(fm_test_tmproot fm-wake-drain-many-tasks-tests)

# A home that does not run the supervision host, as the sibling drain suites do.
mkdir -p "$TMP_ROOT/config"
: > "$TMP_ROOT/config/supervision-host-off"
export FM_CONFIG_OVERRIDE="$TMP_ROOT/config"

test_mixed_fixture_output_is_unchanged() {
  local dir state out i f
  dir=$(make_case equivalence)
  state="$dir/state"
  out="$dir/drain.out"
  for i in 1 2 3 4 5 6; do
    f="$state/t$i.status"
    {
      printf 'working: routine line 1\nworking: routine line 2\n\n   \n'
      printf 'note: heads up from t%s\n' "$i"
      printf 'needs-decision [key=k%s]: choose A or B for t%s\n' "$i" "$i"
      case "$i" in
        2) printf 'resolved [key=k2]: picked A\n' ;;
        3) printf 'blocked [key=b3]: waiting on tool\n' ;;
        4) printf 'notebook working: not a note\n' ;;
        5) printf 'working: tail with no newline' ;;
      esac
    } > "$f"
  done

  FM_STATE_OVERRIDE="$state" "$DRAIN" --summary > "$out" 2>/dev/null \
    || fail "drain failed on the mixed fixture"

  cat > "$dir/expected" <<'EXP'
UNREAD STATUS (new since last drain, not re-printed after this presentation):
t1 note: heads up from t1
t2 note: heads up from t2
t3 note: heads up from t3
t4 note: heads up from t4
t5 note: heads up from t5
t6 note: heads up from t6
OPEN DECISIONS (still open, folded from the durable status logs - not just the latest line):
t1 [key=k1] needs-decision: choose A or B for t1
t3 [key=k3] needs-decision: choose A or B for t3
t3 [key=b3] blocked: waiting on tool
t4 [key=k4] needs-decision: choose A or B for t4
t5 [key=k5] needs-decision: choose A or B for t5
t6 [key=k6] needs-decision: choose A or B for t6
OPEN DECISIONS: close one by answering it: bin/fm-send.sh <task> --resolve-key <key> '<answer>'
OPEN DECISIONS: <key> is the [key=...] printed before the verb; a token inside a note is prose, not a key.
EXP
  diff "$dir/expected" "$out" >/dev/null \
    || fail "drain output changed for the mixed fixture: $(diff "$dir/expected" "$out")"

  # A second drain over one new note shows only that note, and the open
  # decisions stay listed (the cursor advanced exactly through the first drain).
  printf 'note: later\n' >> "$state/t1.status"
  FM_STATE_OVERRIDE="$state" "$DRAIN" --summary > "$out" 2>/dev/null \
    || fail "second drain failed on the mixed fixture"
  if ! { [ "$(grep -c '^t[0-9]* note:' "$out")" = 1 ] && grep -qxF 't1 note: later' "$out"; }; then
    fail "second drain did not show exactly the one new note: $(cat "$out")"
  fi
  grep -qxF 't3 [key=b3] blocked: waiting on tool' "$out" \
    || fail "second drain dropped an open decision: $(cat "$out")"
  pass "a mixed fixture drains to the recorded sections, then shows only the new note"
}

test_hundred_task_home_drains_within_the_bound() {
  local dir state out i j f shown omitted bound=${FM_DRAIN_MANY_TASKS_CPU_BOUND:-35} cpu
  dir=$(make_case hundred-tasks)
  state="$dir/state"
  out="$dir/drain.out"
  for i in $(seq 1 100); do
    f="$state/task$i.status"
    {
      printf 'needs-decision [key=k%s]: pick option %s\n' "$i" "$i"
      for j in $(seq 1 300); do printf 'working: routine filler line %s of task %s\n' "$j" "$i"; done
    } > "$f"
  done

  local TIMEFORMAT='%U %S'
  cpu=$( { time FM_STATE_OVERRIDE="$state" "$DRAIN" --summary > "$out" 2>/dev/null; } 2>&1 ) \
    || fail "drain failed on the 100-task home"
  cpu=$(printf '%s\n' "$cpu" | awk '{ printf "%d", $1 + $2 }')
  # The section is byte-capped: listed entries plus the omitted count cover all 100.
  shown=$(grep -c '\] needs-decision: pick option' "$out")
  omitted=$(sed -n 's/^OPEN DECISIONS: \([0-9]*\) more omitted.*/\1/p' "$out")
  [ "$((shown + ${omitted:-0}))" = 100 ] \
    || fail "the drain accounted for $shown shown + ${omitted:-0} omitted of 100 open decisions"
  [ "$cpu" -le "$bound" ] \
    || fail "drain of 100 tasks took ${cpu}s CPU, over the ${bound}s bound (per-line forks are back)"
  pass "a 100-task home drains in ${cpu}s CPU, within the ${bound}s bound"
}

# The repeat drain every later session start runs reads the presentation
# manifest the first drain wrote. Rereading that manifest once per task made
# the repeat drain quadratic in the task count: with 150 short logs it cost
# about three times the first drain. Without the rereads both drains read the
# same files, so the repeat may cost at most twice the first plus 2s.
test_repeat_drain_costs_about_the_first() {
  local dir state out i j f cold warm
  dir=$(make_case repeat-drain)
  state="$dir/state"
  out="$dir/drain.out"
  for i in $(seq 1 150); do
    f="$state/task$i.status"
    {
      printf 'needs-decision [key=k%s]: pick option %s\n' "$i" "$i"
      for j in $(seq 1 10); do printf 'working: routine filler line %s of task %s\n' "$j" "$i"; done
    } > "$f"
  done

  local TIMEFORMAT='%U %S'
  cold=$( { time FM_STATE_OVERRIDE="$state" "$DRAIN" --summary > "$out" 2>/dev/null; } 2>&1 ) \
    || fail "first drain failed on the 150-task home"
  cold=$(printf '%s\n' "$cold" | awk '{ printf "%d", $1 + $2 }')
  [ -f "$state/.status-presentation-cursor" ] \
    || fail "the first drain wrote no presentation manifest"

  for i in $(seq 1 150); do printf 'note: second pass %s\n' "$i" >> "$state/task$i.status"; done
  warm=$( { time FM_STATE_OVERRIDE="$state" "$DRAIN" --summary > "$out" 2>/dev/null; } 2>&1 ) \
    || fail "repeat drain failed on the 150-task home"
  warm=$(printf '%s\n' "$warm" | awk '{ printf "%d", $1 + $2 }')
  [ "$(grep -c '^task[0-9]* note: second pass' "$out")" = 150 ] \
    || fail "repeat drain did not show the 150 new notes: $(head -5 "$out")"
  [ "$warm" -le "$((cold * 2 + 2))" ] \
    || fail "repeat drain of 150 tasks took ${warm}s CPU after a ${cold}s first drain, over twice plus 2s (per-task manifest rereads are back)"
  pass "a 150-task home redrains in ${warm}s CPU after a ${cold}s first drain"
}

# FLEET-432: a slow plain drain must be attributable to a step from a record
# alone. With FM_WAKE_DRAIN_TIMING_LOG set, the drain writes fm-timing-lib.sh v1
# records: one per phase and one per queued wake's annotation. The oracle is the
# fixture (three queued signal wakes, one per status file), and the drain's own
# output must be the same as an untimed drain of an identical home.
test_timing_log_names_each_queued_wake_and_phase() {
  local dir out i name wakes
  dir=$(make_case timing-log)
  for i in 1 2 3; do
    printf 'note: progress from t%s\n' "$i" > "$dir/state/t$i.status"
    append_wake "$dir/state" signal "t$i.status" "signal: t$i.status" \
      || fail "queueing the signal wake for t$i failed"
  done
  cp -a "$dir/state" "$dir/untimed"

  FM_WAKE_DRAIN_TIMING_LOG="$dir/timing.log" FM_STATE_OVERRIDE="$dir/state" "$DRAIN" \
    > "$dir/timed.out" 2>/dev/null || fail "timed plain drain failed"
  FM_STATE_OVERRIDE="$dir/untimed" "$DRAIN" > "$dir/untimed.out" 2>/dev/null \
    || fail "untimed plain drain failed"

  diff "$dir/untimed.out" "$dir/timed.out" >/dev/null \
    || fail "timing changed the drain output: $(diff "$dir/untimed.out" "$dir/timed.out")"
  wakes=$(awk -F '\t' '$1 == "v1" && $2 == "drain" && $3 == "wake-annotation" { print $6 }' "$dir/timing.log" | sort | tr '\n' ' ')
  [ "$wakes" = "t1.status t2.status t3.status " ] \
    || fail "expected one wake-annotation record per queued wake, got '$wakes': $(cat "$dir/timing.log")"
  for name in queue-lock prepare dedupe status-snapshot annotations status-sections defaults-due branch-outcomes watcher-liveness total; do
    awk -F '\t' -v n="$name" '$1 == "v1" && $2 == "drain" && $3 == n && $5 ~ /^[0-9]+$/ { found = 1 } END { exit !found }' "$dir/timing.log" \
      || fail "timing log has no '$name' phase record: $(cat "$dir/timing.log")"
  done
  [ ! -e "$dir/untimed/timing.log" ] || fail "an untimed drain wrote a timing log"
  pass "a timed plain drain records every phase and one line per queued wake, with unchanged output"
}

# FLEET-432: the timing log showed each queued wake's annotation costing about
# 19s when its status log held 10,000 unread lines, because every unread line
# forked a printf|tr pipeline. Three queued wakes over 4,000 unread lines each
# took about 23s that way; without per-line forks they take well under a second,
# so a generous 8s CPU bound rejects the per-line forks. Annotation text must keep
# its contract: a tab or CR inside a status line is shown as a space. The
# replay cap is raised above these 4,001-line logs so every line is still
# annotated and the per-line cost stays measured.
test_long_unread_status_logs_annotate_within_the_bound() {
  local dir state out i j cpu bound=${FM_DRAIN_ANNOTATION_CPU_BOUND:-8}
  dir=$(make_case long-unread)
  state="$dir/state"
  out="$dir/drain.out"
  for i in 1 2 3; do
    {
      for j in $(seq 1 4000); do printf 'working: routine filler line %s of task %s\n' "$j" "$i"; done
      printf 'note: tab\there and cr\r there from t%s\n' "$i"
    } > "$state/t$i.status"
    append_wake "$state" signal "t$i.status" "signal: t$i.status" \
      || fail "queueing the signal wake for t$i failed"
  done

  local TIMEFORMAT='%U %S'
  cpu=$( { time FM_STATUS_REPLAY_MAX_LINES=5000 FM_STATE_OVERRIDE="$state" "$DRAIN" > "$out" 2>/dev/null; } 2>&1 ) \
    || fail "plain drain failed on long unread status logs"
  cpu=$(printf '%s\n' "$cpu" | awk '{ printf "%d", $1 + $2 }')
  [ "$(grep -c '^wake annotation: .*: t[123]\.status: working: routine filler line' "$out")" = 12000 ] \
    || fail "expected 12000 annotated filler lines, got $(grep -c '^wake annotation: .*working: routine filler' "$out")"
  grep -qxF 'wake annotation: latest wake-EVENT observed at drain, not current state: t2.status: note: tab here and cr  there from t2' "$out" \
    || fail "the newest line lost its tab/CR-to-space contract: $(grep 't2.status: note' "$out")"
  [ "$cpu" -le "$bound" ] \
    || fail "annotating 3 wakes over 12000 unread lines took ${cpu}s CPU, over the ${bound}s bound (per-line forks are back)"
  pass "3 queued wakes over 12000 unread status lines annotate in ${cpu}s CPU, within the ${bound}s bound"
}

fm_test_run test_mixed_fixture_output_is_unchanged test_hundred_task_home_drains_within_the_bound test_repeat_drain_costs_about_the_first test_timing_log_names_each_queued_wake_and_phase test_long_unread_status_logs_annotate_within_the_bound
