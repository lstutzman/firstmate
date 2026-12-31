#!/usr/bin/env bash
# Behavior tests for bin/fm-batch-overlap.sh (check and audit) and the batch-overlap check bin/fm-spawn.sh runs
# before a fresh ship. Ported from the Navigator's pc-batch-overlap-check.test.sh; no test calls a model.
set -u

# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"
# tests/lib.sh switches the spawn check off for every other suite; this one drives the real refusal.
unset FM_TEST_BATCH_OVERLAP

BO="$ROOT/bin/fm-batch-overlap.sh"
TMP_ROOT=$(fm_test_tmproot fm-batch-overlap)
FAKE=$(fm_test_make_spawn_fakebin "$TMP_ROOT/fake")
NOW=$(date +%s)

has() {  # <pattern> <text> <message>
  grep -q -- "$1" <<<"$2" || fail "$3: $2"
}

# new_home <name>: a home with ship tasks a and b (direct-PR), local-only ship lo, scout s; each has a task record and a brief.
new_home() {
  local home="$TMP_ROOT/$1" t
  fm_test_spawn_home "$home" claude
  for t in a b; do printf 'kind=ship\nmode=direct-PR\nproject=/x/projects/anything\nspawn_gen=s%s.1.2\n' "$NOW" > "$home/state/$t.meta"; done
  printf 'kind=ship\nmode=local-only\nspawn_gen=s%s.1.2\n' "$NOW" > "$home/state/lo.meta"
  printf 'kind=scout\nspawn_gen=s%s.1.2\n' "$NOW" > "$home/state/s.meta"
  for t in a b lo s; do mkdir -p "$home/data/$t"; echo '# brief' > "$home/data/$t/brief.md"; done
  printf '%s\n' "$home"
}

check() {  # <home> <args...>
  local home=$1
  shift
  FM_HOME="$home" bash "$BO" check "$@"
}

write_verdict() {  # <home> <tag> <task...>: a Fable 5.2 verdict file listing the tasks (VERDICT_MODEL overrides the model)
  local home=$1 tag=$2
  shift 2
  mkdir -p "$home/data/batch-overlap-$tag"
  jq -n --arg model "${VERDICT_MODEL:-claude-fable-5-2}" --args '{reviewed_at: "2026-12-14T17:31:22Z", model: $model, items: [$ARGS.positional[] | {task: ., group: "solo", reason: "x"}]}' "$@" > "$home/data/batch-overlap-$tag/verdict.json"
}

# The Navigator's six cases (pc-batch-overlap-check.test.sh), one function each; local-only is the shared version's own case.
test_a_ship_with_no_verdict_is_refused() {
  local home out
  home=$(new_home refuse)
  out=$(check "$home" a) && fail "a ship with no verdict was not refused"
  has 'refused: a has no batch-overlap verdict' "$out" "the refusal says why"
  pass "a ship with no verdict is refused"
}

test_a_scout_and_a_local_only_ship_are_not_applicable() {
  local home
  home=$(new_home na)
  has 'not applicable' "$(check "$home" s)" "a scout prints not applicable"
  has 'not applicable' "$(check "$home" lo)" "a local-only ship (no code) prints not applicable"
  pass "a scout and a local-only ship are not applicable"
}

test_a_ship_in_a_fresh_verdict_passes() {
  local home
  home=$(new_home fresh)
  write_verdict "$home" x a
  check "$home" a >/dev/null || fail "a ship listed in a fresh verdict was refused"
  pass "a ship listed in a fresh verdict passes"
}

test_a_ship_the_verdict_does_not_list_is_still_refused() {
  local home
  home=$(new_home unlisted)
  write_verdict "$home" x a
  ! check "$home" b >/dev/null || fail "a ship the verdict does not list was covered"
  pass "a ship not listed is still refused"
}

test_a_brief_batch_overlap_line_passes() {
  local home
  home=$(new_home briefline)
  echo 'Batch-overlap: group g1 from data/batch-overlap-x/verdict.json' >> "$home/data/b/brief.md"
  has 'covered: Batch-overlap: group g1' "$(check "$home" b)" "a brief line covers the ship and is quoted"
  pass "a brief Batch-overlap line passes"
}

test_a_finished_tasks_old_brief_does_not_cover_a_reused_id() {
  local home out
  home=$(new_home reused)
  # A finished incarnation: no task record, brief.md already launched (no newer than launch-brief.md).
  rm -f "$home/state/a.meta"
  echo 'Batch-overlap: old-group (data/batch-overlap-old/verdict.json)' >> "$home/data/a/brief.md"
  : > "$home/data/a/launch-brief.md"
  touch -d '2026-12-29 10:00' "$home/data/a/brief.md"
  touch -d '2026-12-29 10:01' "$home/data/a/launch-brief.md"
  out=$(check "$home" a --kind ship --mode direct-PR) && fail "a finished task's old brief line covered a reused id: $out"
  has 'refused:.*finished incarnation' "$out" "the refusal names the finished incarnation"
  # firstmate rewrites brief.md for the new row: it is newer than launch-brief.md, so its line counts.
  echo 'Batch-overlap: new-group (data/batch-overlap-new/verdict.json)' > "$home/data/a/brief.md"
  touch -d '2026-12-30 10:00' "$home/data/a/brief.md"
  has 'covered: Batch-overlap: new-group' "$(check "$home" a --kind ship --mode direct-PR)" "a rewritten brief covers the reused id"
  # A live task (record present) keeps its older brief line, as before.
  echo 'Batch-overlap: live-group' >> "$home/data/b/brief.md"
  : > "$home/data/b/launch-brief.md"
  touch -d '2026-12-29 10:00' "$home/data/b/brief.md"
  touch -d '2026-12-29 10:01' "$home/data/b/launch-brief.md"
  has 'covered: Batch-overlap: live-group' "$(check "$home" b)" "a live task's older brief still covers it"
  pass "a finished task's old brief does not cover a reused id"
}

test_a_verdict_from_another_model_covers_nothing() {
  local home d
  home=$(new_home othermodel)
  VERDICT_MODEL=claude-opus-5-5 write_verdict "$home" x a
  ! check "$home" a >/dev/null || fail "a verdict from a model other than Fable 5.2 covered the ship at spawn"
  VERDICT_MODEL='' write_verdict "$home" y a
  jq 'del(.model)' "$home/data/batch-overlap-y/verdict.json" > "$home/data/batch-overlap-y/v" && mv "$home/data/batch-overlap-y/v" "$home/data/batch-overlap-y/verdict.json"
  ! check "$home" a >/dev/null || fail "a verdict naming no model covered the ship at spawn"
  d="$home/data/batch-overlap-audit"
  FM_HOME="$home" bash "$BO" audit >/dev/null
  assert_equals "uncovered=a b" "$(cut -f3 "$d/latest.tsv")" "the audit does not count a verdict from another model"
  pass "a verdict from another model, or naming none, covers nothing at spawn or in the audit"
}

test_a_stale_verdict_no_longer_covers() {
  local home
  home=$(new_home stale)
  write_verdict "$home" x a
  touch -d '2 days ago' "$home/data/batch-overlap-x/verdict.json"
  ! check "$home" a >/dev/null || fail "a verdict older than 24 hours still covered the ship"
  pass "a stale verdict no longer covers"
}

test_check_reads_flags_and_records_and_fails_closed() {
  local home
  home=$(new_home flags)
  ! check "$home" never-recorded >/dev/null || fail "a task with no record and no --kind was not refused"
  ! check "$home" never-recorded --kind ship --mode direct-PR >/dev/null || fail "--kind ship without a verdict was not refused"
  check "$home" never-recorded --kind ship --mode local-only >/dev/null || fail "--mode local-only was not applicable"
  mkdir -p "$home/data/batch-overlap-bad"
  echo '{not json' > "$home/data/batch-overlap-bad/verdict.json"
  ! check "$home" a >/dev/null || fail "an unreadable verdict file covered a ship"
  write_verdict "$home" good never-recorded
  check "$home" never-recorded --kind ship >/dev/null || fail "a task with flags only was not covered by a verdict naming it"
  ! FM_DATA_OVERRIDE="$TMP_ROOT/no-such-data" check "$home" a >/dev/null || fail "an absent data directory read as covered"
  pass "check takes kind and mode from flags or the task record, ignores an unreadable verdict, and an absent record or data directory is never covered"
}

audit() {  # <home>
  FM_HOME="$1" bash "$BO" audit
}

test_audit_flags_each_uncovered_ship_once_and_logs_every_run() {
  local home out d
  home=$(new_home audit)
  d="$home/data/batch-overlap-audit"
  printf 'kind=ship\nmode=direct-PR\nspawn_gen=s%s.1.2\n' "$((1797268957 - 100))" > "$home/state/old.meta"
  printf 'kind=ship\nmode=direct-PR\nspawn_gen=s%s.1.2\n' "$NOW" > "$home/state/ov.meta"
  printf 'kind=ship\nmode=direct-PR\nproc_family=rel.s%s.1.2\nspawn_gen=s%s.3.4\n' "$((1797268957 - 100))" "$NOW" > "$home/state/rel.meta"
  echo "2026-12-14T18:00:00Z ov Lee ordered it urgent" > "$home/data/batch-overlap-overrides.log"
  echo 'Batch-overlap: hotfix' >> "$home/data/b/brief.md"
  out=$(audit "$home")
  has 'check: batch-overlap-audit: .*: a ' "$out" "the wake line names the uncovered ship a"
  ! grep -qE ' (b|lo|s|old|rel|ov)( |$)' <<<"${out#*: ships dispatched with no batch-overlap verdict:}" || fail "a covered, local-only, scout, pre-rule or overridden task was flagged: $out"
  assert_grep 'ships_since_rule=3	uncovered=a' "$d/samples.tsv" "the sample counts a, b and ov as ships since the rule and lists a as uncovered"
  assert_equals "1" "$(wc -l < "$d/samples.tsv" | tr -d ' ')" "one sample"
  assert_equals "$(cat "$d/samples.tsv")" "$(cat "$d/latest.tsv")" "latest.tsv holds the newest sample"
  [ -z "$(audit "$home")" ] || fail "a second run inside the hour woke again"
  assert_equals "1" "$(wc -l < "$d/samples.tsv" | tr -d ' ')" "a second run inside the hour adds no sample"
  echo 0 > "$d/last"
  [ -z "$(audit "$home")" ] || fail "an already announced ship woke again"
  assert_equals "2" "$(wc -l < "$d/samples.tsv" | tr -d ' ')" "an hourly run logs a sample"
  assert_equals "uncovered=a" "$(cut -f3 "$d/latest.tsv")" "a ship stays in the sample until it is covered"
  write_verdict "$home" late a
  echo 0 > "$d/last"
  audit "$home" >/dev/null
  assert_equals "uncovered=none" "$(cut -f3 "$d/latest.tsv")" "a verdict listing the ship, whatever its age, clears it"
  touch -d '3 days ago' "$home/data/batch-overlap-late/verdict.json"
  echo 0 > "$d/last"
  audit "$home" >/dev/null
  assert_equals "uncovered=none" "$(cut -f3 "$d/latest.tsv")" "a verdict older than 24 hours still counts for the audit"
  pass "audit wakes once per uncovered ship, skips covered, local-only, scout, pre-rule (relaunched since included) and overridden tasks, runs hourly and logs every run"
}

# spawn <home> <id> [extra fm-spawn args]: output in $TMP_ROOT/<id>.out, exit code in $rc.
spawn() {
  local home=$1 id=$2
  shift 2
  fm_test_spawn_brief "$home" "$id"
  rc=0
  (cd "$home" && fm_test_run_spawn "$home" "$TMP_ROOT/wt" "$FAKE" "$id" "$real" "$@") > "$TMP_ROOT/$id.out" 2>&1 || rc=$?
}

test_spawn_refuses_a_ship_no_verdict_covers_and_names_the_fix() {
  local home
  home=$(new_home spawn)
  rm -f "$home"/state/*.meta
  fm_git_init_commit "$TMP_ROOT"
  real="$home/projects/real"
  fm_git_worktree "$real" "$TMP_ROOT/wt" batch-overlap-test
  spawn "$home" q1 --mode no-mistakes --yolo off
  [ "$rc" -ne 0 ] || fail "a ship with no covering verdict spawned: $(cat "$TMP_ROOT/q1.out")"
  assert_grep "Fable 5.2 batch-overlap review" "$TMP_ROOT/q1.out" "the refusal names the review"
  assert_grep "'Batch-overlap: <reason>' line" "$TMP_ROOT/q1.out" "the refusal names the brief line"
  [ ! -e "$home/state/q1.meta" ] || fail "the refused spawn still wrote its task meta"

  spawn "$home" q2 --mode local-only --yolo off
  [ "$rc" -eq 0 ] || fail "a local-only task was held for a review: $(cat "$TMP_ROOT/q2.out")"
  spawn "$home" q3 --scout
  [ "$rc" -eq 0 ] || fail "a scout was held for a review: $(cat "$TMP_ROOT/q3.out")"

  write_verdict "$home" now q4
  spawn "$home" q4 --mode no-mistakes --yolo off
  [ "$rc" -eq 0 ] || fail "a covered ship was refused: $(cat "$TMP_ROOT/q4.out")"

  fm_test_spawn_brief "$home" q7
  echo 'Delivery contract: mode=local-only' >> "$home/data/q7/brief.md"
  rc=0
  (cd "$home" && fm_test_run_spawn "$home" "$TMP_ROOT/wt" "$FAKE" q7 "$real" --mode no-mistakes --yolo off) > "$TMP_ROOT/q7.out" 2>&1 || rc=$?
  ! grep -q "Fable 5.2 batch-overlap review" "$TMP_ROOT/q7.out" || fail "a ship whose Delivery contract is local-only was held for a review under --mode no-mistakes: $(cat "$TMP_ROOT/q7.out")"
  assert_grep "delivery mismatch for q7" "$TMP_ROOT/q7.out" "the later delivery-mismatch check, not the batch-overlap check, stops q7"
  fm_test_spawn_brief "$home" q8
  echo 'Delivery contract: mode=no-mistakes' >> "$home/data/q8/brief.md"
  rc=0
  (cd "$home" && fm_test_run_spawn "$home" "$TMP_ROOT/wt" "$FAKE" q8 "$real" --mode local-only --yolo off) > "$TMP_ROOT/q8.out" 2>&1 || rc=$?
  [ "$rc" -ne 0 ] || fail "a ship whose Delivery contract opens a PR launched with no verdict under --mode local-only: $(cat "$TMP_ROOT/q8.out")"
  assert_grep "Fable 5.2 batch-overlap review" "$TMP_ROOT/q8.out" "the contract-mode refusal is the batch-overlap refusal"

  fm_test_spawn_brief "$home" q5
  echo 'Batch-overlap: hotfix, no queued item shares its files' >> "$home/data/q5/brief.md"
  rc=0
  (cd "$home" && fm_test_run_spawn "$home" "$TMP_ROOT/wt" "$FAKE" q5 "$real" --mode no-mistakes --yolo off) > "$TMP_ROOT/q5.out" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || fail "a ship whose brief carries a Batch-overlap line was refused: $(cat "$TMP_ROOT/q5.out")"

  fm_test_spawn_brief "$home" q6
  rc=0
  (cd "$home" && FM_BATCH_OVERLAP_OVERRIDE='Lee ordered it urgent' fm_test_run_spawn "$home" "$TMP_ROOT/wt" "$FAKE" q6 "$real" --mode no-mistakes --yolo off) > "$TMP_ROOT/q6.out" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || fail "the override did not launch q6: $(cat "$TMP_ROOT/q6.out")"
  assert_grep 'q6 Lee ordered it urgent' "$home/data/batch-overlap-overrides.log" "the override and its reason are logged once the launch succeeds"
  [ "$(wc -l < "$home/data/batch-overlap-overrides.log" | tr -d ' ')" = 1 ] || fail "a launch that needed no override was logged as one"
  pass "spawn refuses a ship no verdict or brief line covers, naming the fix; a covered ship, a scout and a local-only task launch; the brief's Delivery contract mode decides over --mode; the override launches and logs"
}

# FLEET-1109: a fresh spawn that aborts after it rendered launch-brief.md and before it published its task record
# must not leave that file behind, or the retry (same, untouched brief.md) reads as a finished incarnation.
test_a_retry_after_an_aborted_fresh_spawn_is_not_refused() {
  local home real
  home=$(new_home aborted)
  rm -f "$home"/state/*.meta
  fm_git_init_commit "$TMP_ROOT"
  real="$home/projects/real"
  fm_git_worktree "$real" "$TMP_ROOT/wt-abort" batch-overlap-abort
  fm_test_spawn_brief "$home" ab1
  printf '%s\n' 'Delivery contract: mode=no-mistakes' 'Batch-overlap: nothing queued shares its files' >> "$home/data/ab1/brief.md"
  touch -d '2026-12-29 10:00' "$home/data/ab1/brief.md"
  rc=0
  (cd "$home" && fm_test_run_spawn "$home" "$TMP_ROOT/wt-abort" "$FAKE" ab1 "$real" --mode local-only --yolo off) > "$TMP_ROOT/ab1.out" 2>&1 || rc=$?
  [ "$rc" -ne 0 ] || fail "the first attempt did not abort: $(cat "$TMP_ROOT/ab1.out")"
  assert_grep "delivery mismatch for ab1" "$TMP_ROOT/ab1.out" "the first attempt aborts after launch-brief.md is rendered"
  [ ! -e "$home/state/ab1.meta" ] || fail "the aborted spawn published its task record"
  [ ! -e "$home/data/ab1/launch-brief.md" ] || fail "the aborted fresh spawn left its rendered launch-brief.md behind"
  rc=0
  (cd "$home" && fm_test_run_spawn "$home" "$TMP_ROOT/wt-abort" "$FAKE" ab1 "$real" --mode no-mistakes --yolo off) > "$TMP_ROOT/ab1-retry.out" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || fail "the retry of an aborted spawn was refused: $(cat "$TMP_ROOT/ab1-retry.out")"
  [ -e "$home/state/ab1.meta" ] || fail "the retry wrote no task record"
  pass "a retry after an aborted fresh spawn is not refused as a finished incarnation"
}

# An aborted fresh spawn on a reused id never removes the launch-brief.md a finished incarnation left: the old brief line
# still covers nothing.
test_an_aborted_spawn_keeps_a_finished_incarnations_launch_brief() {
  local home real
  home=$(new_home abortreused)
  rm -f "$home"/state/*.meta
  [ -d "$TMP_ROOT/.git" ] || fm_git_init_commit "$TMP_ROOT"
  real="$home/projects/real"
  fm_git_worktree "$real" "$TMP_ROOT/wt-abort-reused" batch-overlap-abort-reused
  fm_test_spawn_brief "$home" fin1
  printf '%s\n' 'Delivery contract: mode=no-mistakes' 'Batch-overlap: old-group (data/batch-overlap-old/verdict.json)' >> "$home/data/fin1/brief.md"
  : > "$home/data/fin1/launch-brief.md"
  touch -d '2026-12-29 10:00' "$home/data/fin1/brief.md"
  touch -d '2026-12-29 10:01' "$home/data/fin1/launch-brief.md"
  rc=0
  (cd "$home" && FM_BATCH_OVERLAP_OVERRIDE="aborted reuse" fm_test_run_spawn "$home" "$TMP_ROOT/wt-abort-reused" "$FAKE" fin1 "$real" --mode local-only --yolo off) > "$TMP_ROOT/fin1.out" 2>&1 || rc=$?
  [ "$rc" -ne 0 ] || fail "the reused-id attempt did not abort: $(cat "$TMP_ROOT/fin1.out")"
  assert_grep "delivery mismatch for fin1" "$TMP_ROOT/fin1.out" "the reused-id attempt aborts after launch-brief.md is rendered"
  [ ! -e "$home/state/fin1.meta" ] || fail "the aborted spawn published its task record"
  [ -e "$home/data/fin1/launch-brief.md" ] || fail "the aborted spawn removed the finished incarnation's launch-brief.md"
  rc=0
  (cd "$home" && fm_test_run_spawn "$home" "$TMP_ROOT/wt-abort-reused" "$FAKE" fin1 "$real" --mode no-mistakes --yolo off) > "$TMP_ROOT/fin1-retry.out" 2>&1 || rc=$?
  [ "$rc" -ne 0 ] || fail "the finished incarnation's old brief line covered the reused id after an aborted spawn"
  assert_grep "finished incarnation" "$TMP_ROOT/fin1-retry.out" "the refusal names the finished incarnation"
  [ ! -e "$home/state/fin1.meta" ] || fail "the refused spawn wrote a task record"
  pass "an aborted spawn keeps a finished incarnation's launch-brief.md, so its old brief line still covers nothing"
}

# A reused id whose brief.md was rewritten after the finished incarnation: an aborted spawn puts the old
# launch-brief.md back as it was, so the retry with the same rewritten brief.md is not refused.
test_a_retry_of_a_reused_id_after_an_aborted_spawn_is_not_refused() {
  local home real
  home=$(new_home abortrewritten)
  rm -f "$home"/state/*.meta
  [ -d "$TMP_ROOT/.git" ] || fm_git_init_commit "$TMP_ROOT"
  real="$home/projects/real"
  fm_git_worktree "$real" "$TMP_ROOT/wt-abort-rewritten" batch-overlap-abort-rewritten
  fm_test_spawn_brief "$home" rw1
  printf '%s\n' 'Delivery contract: mode=no-mistakes' 'Batch-overlap: new-group (data/batch-overlap-new/verdict.json)' >> "$home/data/rw1/brief.md"
  echo 'finished incarnation launch contract' > "$home/data/rw1/launch-brief.md"
  touch -d '2026-12-29 10:00' "$home/data/rw1/launch-brief.md"
  touch -d '2026-12-30 10:00' "$home/data/rw1/brief.md"
  rc=0
  (cd "$home" && fm_test_run_spawn "$home" "$TMP_ROOT/wt-abort-rewritten" "$FAKE" rw1 "$real" --mode local-only --yolo off) > "$TMP_ROOT/rw1.out" 2>&1 || rc=$?
  [ "$rc" -ne 0 ] || fail "the reused-id attempt did not abort: $(cat "$TMP_ROOT/rw1.out")"
  assert_grep "delivery mismatch for rw1" "$TMP_ROOT/rw1.out" "the reused-id attempt aborts after launch-brief.md is rendered"
  [ ! -e "$home/state/rw1.meta" ] || fail "the aborted spawn published its task record"
  assert_grep "finished incarnation launch contract" "$home/data/rw1/launch-brief.md" "the aborted spawn puts the finished incarnation's launch-brief.md back"
  [ "$home/data/rw1/brief.md" -nt "$home/data/rw1/launch-brief.md" ] || fail "the restored launch-brief.md is newer than the rewritten brief.md"
  [ -z "$(find "$home/data/rw1" -name '.launch-brief.md.*')" ] || fail "the aborted spawn left a saved or temporary launch brief behind"
  rc=0
  (cd "$home" && fm_test_run_spawn "$home" "$TMP_ROOT/wt-abort-rewritten" "$FAKE" rw1 "$real" --mode no-mistakes --yolo off) > "$TMP_ROOT/rw1-retry.out" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || fail "the retry of a reused id after an aborted spawn was refused: $(cat "$TMP_ROOT/rw1-retry.out")"
  [ -e "$home/state/rw1.meta" ] || fail "the retry wrote no task record"
  [ -z "$(find "$home/data/rw1" -name '.launch-brief.md.*')" ] || fail "the launched spawn left a saved launch brief behind"
  pass "a retry of a reused id with a rewritten brief after an aborted spawn is not refused"
}

# A relaunch through bin/fm-control.sh (the operator verb) of a ship no verdict covers: the relaunch is never checked.
# The relaunch stub and record follow tests/fm-spawn-compact-adviser-disable.test.sh.
test_a_relaunch_is_never_checked() {
  local dir="$TMP_ROOT/relaunch" id=rl1 home proj wt out
  home="$dir/home" proj="$dir/proj" wt="$dir/wt"
  mkdir -p "$home/state" "$home/data" "$home/config" "$home/projects" "$dir/fake" "$dir/user-home"
  touch "$home/state/.last-watcher-beat"
  fm_test_fake_tmux_relaunch "$dir/fakebin"
  fm_git_worktree "$proj" "$wt" wt-batch-overlap-relaunch
  fm_test_spawn_brief "$home" "$id"
  : > "$dir/fake/literal"
  : > "$dir/fake/keys"
  printf 'codex' > "$dir/fake/command"
  printf '%s\n' "fm-$id" > "$dir/fake/windows"
  printf '%s' "$wt" > "$dir/fake/cwd"
  printf '%s\n' "window=fmses:fm-$id" "endpoint_task_id=$id" "worktree=$wt" "project=$proj" harness=codex kind=ship \
    mode=no-mistakes yolo=off "tasktmp=$dir/tasktmp" model=default effort=default > "$home/state/$id.meta"
  FM_HOME="$home" bash "$BO" check "$id" >/dev/null && fail "the relaunch fixture is covered, so it proves nothing"
  out=$(env PATH="$dir/fakebin:$PATH" FM_HOME="$home" FM_FAKE_DIR="$dir/fake" \
    HOME="$dir/user-home" CLAUDE_CONFIG_DIR='' FM_SPAWN_NO_GUARD=1 \
    FM_CONTROL_POLL=0.01 FM_CONTROL_EXIT_WAIT=0.05 FM_CONTROL_LAUNCH_WAIT=0.05 \
    "$ROOT/bin/fm-control.sh" "$id" relaunch --note 'replacement continues the same task' 2>&1) \
    || fail "a relaunch of a ship no verdict covers was refused: $out"
  pass "a relaunch of a ship no verdict covers is never checked"
}

fm_test_run test_a_ship_with_no_verdict_is_refused test_a_scout_and_a_local_only_ship_are_not_applicable \
  test_a_ship_in_a_fresh_verdict_passes test_a_ship_the_verdict_does_not_list_is_still_refused test_a_brief_batch_overlap_line_passes \
  test_a_finished_tasks_old_brief_does_not_cover_a_reused_id \
  test_a_verdict_from_another_model_covers_nothing test_a_stale_verdict_no_longer_covers test_check_reads_flags_and_records_and_fails_closed \
  test_audit_flags_each_uncovered_ship_once_and_logs_every_run test_a_relaunch_is_never_checked test_spawn_refuses_a_ship_no_verdict_covers_and_names_the_fix \
  test_a_retry_after_an_aborted_fresh_spawn_is_not_refused test_an_aborted_spawn_keeps_a_finished_incarnations_launch_brief \
  test_a_retry_of_a_reused_id_after_an_aborted_spawn_is_not_refused
