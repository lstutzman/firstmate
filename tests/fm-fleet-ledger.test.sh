#!/usr/bin/env bash
# tests/fm-fleet-ledger.test.sh - the opt-in fleet activity ledger, driven
# through the real producers: bin/fm-spawn.sh (fake tmux, real git worktree),
# the real watcher through bin/fm-watch-checkpoint.sh, bin/fm-pr-check.sh,
# bin/fm-merge-local.sh, the shared PR merge outcome in bin/fm-merge-outcome-lib.sh, and
# bin/fm-teardown.sh. docs/fleet-ledger.md owns the record contract.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-fleet-ledger)

make_fakebin() {  # <dir>
  local fakebin
  fakebin=$(fm_fakebin "$1")
  cat > "$fakebin/tmux" <<'SH'
#!/usr/bin/env bash
window_file="$(dirname "$0")/.spawn-window"
case "$*" in
  *"#{pane_current_path}"*) printf '%s\n' "${FM_FAKE_PANE_PATH:-}"; exit 0 ;;
esac
case "${1:-}" in
  display-message) printf 'firstmate\n' ;;
  list-windows) [ ! -s "$window_file" ] || cat "$window_file" ;;
  new-window)
    name=
    previous=
    for arg in "$@"; do
      [ "$previous" = -n ] && name=$arg
      previous=$arg
    done
    printf '%s\n' "$name" > "$window_file"
    ;;
  kill-window) : > "$window_file" ;;
esac
exit 0
SH
  chmod +x "$fakebin/tmux"
  fm_fake_exit0 "$fakebin" treehouse no-mistakes
  printf '%s\n' "$fakebin"
}

# Sets HOME_DIR PROJ_DIR WT_DIR FAKEBIN TASK for one isolated case.
make_case() {  # <name> <on|off>
  local dir="$TMP_ROOT/$1"
  HOME_DIR="$dir/home"
  PROJ_DIR="$dir/sample"
  TASK="$1-t1"
  WT_DIR="$dir/wt"
  mkdir -p "$HOME_DIR/data/$TASK" "$HOME_DIR/projects" "$HOME_DIR/state" "$HOME_DIR/config" "$HOME_DIR/user-home"
  printf 'claude\n' > "$HOME_DIR/config/crew-harness"
  printf '%s\n' "$$" > "$HOME_DIR/state/.lock"
  touch "$HOME_DIR/state/.last-watcher-beat"
  [ "$2" = off ] || : > "$HOME_DIR/config/fleet-ledger"
  fm_git_worktree "$PROJ_DIR" "$WT_DIR" "fm/$TASK"
  cat > "$HOME_DIR/data/$TASK/brief.md" <<EOF
# Task
## Captain's intent
Exercise the fleet ledger for $TASK.

## Firstmate spec
Nothing to build.
EOF
  FAKEBIN=$(make_fakebin "$dir")
}

in_home() {  # <command...>: run one real script against the case home
  env -u FM_TRACE_CONTEXT FM_ROOT_OVERRIDE='' FM_HOME="$HOME_DIR" \
    HOME="$HOME_DIR/user-home" CLAUDE_CONFIG_DIR='' \
    FM_STATE_OVERRIDE="$HOME_DIR/state" FM_DATA_OVERRIDE="$HOME_DIR/data" \
    FM_PROJECTS_OVERRIDE="$HOME_DIR/projects" FM_CONFIG_OVERRIDE="$HOME_DIR/config" \
    FM_SPAWN_NO_GUARD=1 FM_FAKE_PANE_PATH="$WT_DIR" TMUX="fake,1,0" \
    PATH="$FAKEBIN:$PATH" "$@"
}

# Spawn, write status lines, poll once, land locally, clean up.
run_lifecycle() {
  local out
  out=$(in_home "$ROOT/bin/fm-spawn.sh" "$TASK" "$PROJ_DIR" --mode local-only --yolo off 2>&1) \
    || fail "spawn failed: $out"
  {
    printf 'working [at=1790000000]: setup done\n'
    printf 'needs-decision [key=pick-one]: choose "a"\\b or c\n'
    printf 'resolved: [key=pick-one]  chose a\n'
    printf 'blocked [at=1790000001] [cause=sudo] [key=need-root]: needs root\n'
    printf 'partial line without its newline'
  } >> "$HOME_DIR/state/$TASK.status"
  # The watcher ends the checkpoint itself: it polls the status file, lingers
  # FM_SIGNAL_GRACE, and prints "signal:" on exit 0. Success never depends on a
  # clock, so a slow runner only makes the wait longer. The 600 s bound is the
  # last-resort hang detector: the checkpoint interrupts a watcher that never
  # wakes, prints "checkpoint:", and the case fails on that line.
  out=$(in_home env FM_POLL=1 FM_SIGNAL_GRACE=1 FM_CHECK_INTERVAL=999999 \
    "$ROOT/bin/fm-watch-checkpoint.sh" --seconds 600 2>&1)
  case "$out" in *"signal:"*) ;; *) fail "watcher did not wake on the status lines: $out" ;; esac
  LEDGER_AFTER_POLL=$(cat "$HOME_DIR/state/fleet-ledger.jsonl" 2>/dev/null || true)
  printf ' finished\ndone: ready in branch\n' >> "$HOME_DIR/state/$TASK.status"
  printf 'landed\n' > "$WT_DIR/landed.txt"
  git -C "$WT_DIR" add landed.txt
  git -C "$WT_DIR" -c user.name='Firstmate Tests' -c user.email='tests@example.invalid' \
    commit -qm 'landed'
  printf 'local_done_head=%s\n' "$(git -C "$WT_DIR" rev-parse HEAD)" >> "$HOME_DIR/state/$TASK.meta"
  out=$(in_home "$ROOT/bin/fm-merge-local.sh" "$TASK" 2>&1) || fail "local merge failed: $out"
  out=$(in_home "$ROOT/bin/fm-teardown.sh" "$TASK" 2>&1) || fail "teardown failed: $out"
}

ledger_rows() {  # <jq filter>: print one compact row per ledger record
  jq -c "$1" "$HOME_DIR/state/fleet-ledger.jsonl"
}

test_flag_on_records_the_task_lifecycle() {
  local rows
  make_case on-lifecycle on
  run_lifecycle

  jq -e -s 'all(.[]; .v == 1 and (.ts | type) == "number" and (.task | type) == "string")' \
    "$HOME_DIR/state/fleet-ledger.jsonl" >/dev/null \
    || fail "every record must carry v, ts, event, and task: $(cat "$HOME_DIR/state/fleet-ledger.jsonl")"
  rows=$(ledger_rows '[.event, .task] + (del(.v, .ts, .event, .task) | to_entries | map(.value))')
  assert_equals "$(cat <<EOF
["task.dispatched","$TASK","ship","sample","claude",null,"default","unknown","unset"]
["task.status","$TASK","working",null," setup done"]
["task.status","$TASK","needs-decision","pick-one"," choose \"a\"\\\\b or c"]
["task.status","$TASK","resolved","pick-one"," [key=pick-one]  chose a"]
["task.status","$TASK","blocked","need-root"," needs root","sudo"]
["task.status","$TASK",null,null,"partial line without its newline finished"]
["task.status","$TASK","done",null," ready in branch"]
["task.merged","$TASK","local"]
["task.cleaned_up","$TASK"]
EOF
)" "$rows" "ledger rows"
  assert_not_contains "$LEDGER_AFTER_POLL" "partial line" "the poll recorded a line before its newline arrived"
  assert_contains "$LEDGER_AFTER_POLL" '"state":"needs-decision"' "the watcher poll did not record the status lines"
  assert_absent "$HOME_DIR/state/.$TASK.fleet-ledger-offset" "cleanup left the task's ledger offset behind"
  pass "flag on: dispatch, polled status lines, the local merge after its task's pending lines, and cleanup are recorded in order"
}

test_flag_on_records_a_pr_merge_once() {
  local pr_url=https://github.com/acme/sample/pull/7 rows
  make_case on-pr on
  mkdir -p "$HOME_DIR/state"
  printf 'done: PR %s checks green\n' "$pr_url" > "$HOME_DIR/state/$TASK.status"
  (
    # shellcheck source=bin/fm-merge-outcome-lib.sh
    . "$ROOT/bin/fm-merge-outcome-lib.sh"
    FM_CONFIG_OVERRIDE="$HOME_DIR/config" fm_merge_outcome_report "$HOME_DIR" "$HOME_DIR/state" "$TASK" "$pr_url" self \
      || fail "the merge outcome was not recorded"
    FM_CONFIG_OVERRIDE="$HOME_DIR/config" fm_merge_outcome_report "$HOME_DIR" "$HOME_DIR/state" "$TASK" "$pr_url" poll \
      || fail "the repeated merge outcome failed"
  ) || exit 1
  rows=$(ledger_rows '[.event, .state, .via, .pr]')
  assert_equals "$(cat <<EOF
["task.status","done",null,null]
["task.merged",null,"pr","$pr_url"]
EOF
)" "$rows" "PR merge rows"
  pass "flag on: a PR merge is recorded once, after the task's pending status lines"
}

test_flag_on_records_a_pr_registration() {
  local pr_url=https://github.com/acme/sample/pull/9 rows out
  make_case on-pr-ready on
  # An unreadable forge answer: no draft refusal and no recorded head.
  printf '#!/usr/bin/env bash\nexit 1\n' > "$FAKEBIN/gh"
  chmod +x "$FAKEBIN/gh"
  out=$(in_home "$ROOT/bin/fm-spawn.sh" "$TASK" "$PROJ_DIR" --mode direct-PR --yolo off 2>&1) \
    || fail "spawn failed: $out"
  printf 'done: PR %s\n' "$pr_url" >> "$HOME_DIR/state/$TASK.status"
  out=$(in_home "$ROOT/bin/fm-pr-check.sh" "$TASK" "$pr_url" 2>&1) || fail "PR registration failed: $out"
  out=$(in_home env FM_PR_CHECK_MERGE=1 "$ROOT/bin/fm-pr-check.sh" "$TASK" "$pr_url" 2>&1) \
    || fail "merge-time PR re-record failed: $out"
  rows=$(ledger_rows '[.event, .state, .pr]')
  assert_equals "$(cat <<EOF
["task.dispatched",null,null]
["task.status","done",null]
["task.pr_ready",null,"$pr_url"]
EOF
)" "$rows" "PR registration rows"
  pass "flag on: registering a PR records task.pr_ready with its full URL after the task's pending status lines, and the merge-time re-record adds nothing"
}

# Scaffold a real brief for TASK and print its status command, filled the way a
# worker fills it.
# Optional arguments are the scaffold's state and config overrides; the
# scaffold runs from the home, so a relative config override names its config/.
worker_status_command() {  # <state> <note> [<state-dir> [<config-dir>]]
  local cmd
  rm -rf "${HOME_DIR:?}/data/$TASK"
  (cd "$HOME_DIR" && in_home env FM_STATE_OVERRIDE="${3:-$HOME_DIR/state}" \
    FM_CONFIG_OVERRIDE="${4:-$HOME_DIR/config}" \
    "$ROOT/bin/fm-brief.sh" "$TASK" sample --mode no-mistakes >/dev/null) \
    || fail "brief scaffold failed"
  # shellcheck disable=SC2016 # Match literal backticks in the generated brief.
  cmd=$(sed -n 's/^4\. Report status with `\(.*\) <state> \[options\].*$/\1/p' "$HOME_DIR/data/$TASK/brief.md" | head -1)
  [ -n "$cmd" ] || fail "the brief carries no status command"
  printf '%s %s %s\n' "$cmd" "$1" "'$2'"
}

# A status file's text with the helper's clock stamp pinned, so a log compares by value.
status_log() {  # <status-file>
  sed 's/\[at=[0-9]*\]/[at=1790000000]/' "$1"
}

# Run a filled status command as a worker would: a plain shell with no
# firstmate environment.
run_worker_command() {  # <command>
  env -i PATH="$PATH" HOME="$HOME_DIR/user-home" bash -c "$1"
}

test_capture_records_a_named_dependency() {
  local out
  make_case on-dep on
  {
    printf 'needs-decision [key=wait-pr] [cause=external] [dep=pr/o/r/9] [at=1790000000]: waits on the merge\n'
    printf 'blocked [key=bad-dep] [dep=nokind] [at=1790000001]: malformed dependency\n'
    printf 'working [at=1790000002]: no dependency\n'
  } > "$HOME_DIR/state/$TASK.status"
  out=$(in_home "$ROOT/bin/fm-fleet-ledger.sh" capture 2>&1) || fail "capture failed: $out"
  assert_equals "$(cat <<'EOF2'
["wait-pr","external","pr/o/r/9"]
["bad-dep",null,null]
[null,null,null]
EOF2
)" "$(ledger_rows '[.key, .cause, .dep]')" "ledger dependency members"
  assert_equals '[true,false,false]' \
    "$(jq -cs 'map(has("dep"))' "$HOME_DIR/state/fleet-ledger.jsonl")" \
    "dep is present only when the line names a well-formed dependency"
  pass "flag on: a status line's named dependency is recorded, and lines without one carry no dep"
}

test_capture_records_audience_and_handoff_tags() {
  local out
  make_case on-tags on
  {
    printf 'needs-decision [key=a-main] [audience=main] [at=1790000000]: main settles this\n'
    printf 'blocked [key=merge-handoff-9] [at=1790000001]: [handoff=slarti] https://example.test/pull/9 is ready to merge\n'
    printf 'needs-decision [key=both] [audience=main] [handoff=slarti] [at=1790000002]: both tags in the head\n'
    printf 'needs-decision [key=bad] [audience=bad value] [handoff=] [at=1790000003]: malformed tags\n'
    printf 'working [at=1790000004]: no tags\n'
  } > "$HOME_DIR/state/$TASK.status"
  out=$(in_home "$ROOT/bin/fm-fleet-ledger.sh" capture 2>&1) || fail "capture failed: $out"
  assert_equals "$(cat <<'EOF2'
["main",null]
[null,"slarti"]
["main","slarti"]
[null,null]
[null,null]
EOF2
)" "$(ledger_rows '[.audience, .handoff]')" "ledger audience and handoff members"
  assert_equals '[true,false,true,false,false]' \
    "$(jq -cs 'map(has("audience"))' "$HOME_DIR/state/fleet-ledger.jsonl")" \
    "audience is present only when the line names a well-formed one"
  pass "flag on: a status line's audience and handoff tags are recorded, and lines without them carry neither"
}

test_worker_status_line_is_recorded_when_written() {
  local out
  make_case on-immediate on
  mkdir -p "$HOME_DIR/data"
  out=$(run_worker_command "$(worker_status_command needs-decision 'pick a lamp colour')" 2>&1) \
    || fail "the worker status command failed: $out"
  assert_equals "needs-decision [at=1790000000]: pick a lamp colour" \
    "$(status_log "$HOME_DIR/state/$TASK.status")" "status log"
  assert_equals '["task.status","needs-decision"," pick a lamp colour"]' \
    "$(ledger_rows '[.event, .state, .text]')" "ledger rows right after the append"
  out=$(in_home "$ROOT/bin/fm-fleet-ledger.sh" capture 2>&1) || fail "backstop capture failed: $out"
  assert_equals 1 "$(wc -l < "$HOME_DIR/state/fleet-ledger.jsonl" | tr -d ' ')" \
    "ledger records after the backstop capture"
  pass "flag on: a worker's status command records its line at once, and the watcher backstop does not record it again"
}

test_worker_status_line_is_recorded_under_a_state_override() {
  local out state_dir
  make_case on-state-override on
  state_dir="$TMP_ROOT/on-state-override/elsewhere/state"
  mkdir -p "$HOME_DIR/data" "$state_dir"
  out=$(run_worker_command "$(worker_status_command blocked 'need a token' "$state_dir")" 2>&1) \
    || fail "the worker status command failed: $out"
  assert_equals "blocked [at=1790000000]: need a token" "$(status_log "$state_dir/$TASK.status")" "status log"
  assert_equals '["task.status","blocked"]' \
    "$(jq -c '[.event, .state]' "$state_dir/fleet-ledger.jsonl" 2>/dev/null)" \
    "ledger rows right after the append"
  pass "flag on, state override outside the home: the worker's status command records its line at once"
}

test_worker_status_line_is_recorded_under_a_relative_config_override() {
  local out
  make_case on-relative-config on
  mkdir -p "$HOME_DIR/data"
  out=$(cd "$PROJ_DIR" && run_worker_command \
    "$(worker_status_command needs-decision 'which lamp' "$HOME_DIR/state" config)" 2>&1) \
    || fail "the worker status command failed: $out"
  assert_equals '["task.status","needs-decision"]' "$(ledger_rows '[.event, .state]')" \
    "ledger rows right after the append"
  pass "flag on, relative config override: a worker running elsewhere still records its line at once"
}

test_worker_status_command_fails_when_the_append_fails() {
  local out rc=0
  make_case on-append-fails on
  mkdir -p "$HOME_DIR/data" "$HOME_DIR/state/$TASK.status"
  out=$(run_worker_command "$(worker_status_command failed 'tests broke')" 2>&1) || rc=$?
  [ "$rc" -ne 0 ] || fail "the worker status command succeeded although its append failed: $out"
  [ ! -e "$HOME_DIR/state/fleet-ledger.jsonl" ] || fail "a failed append still wrote a ledger record"
  pass "append failing: the worker's status command exits nonzero and records nothing"
}

test_worker_status_line_lands_when_the_ledger_fails() {
  local out
  make_case on-failing on
  mkdir -p "$HOME_DIR/data" "$HOME_DIR/state/fleet-ledger.jsonl"
  out=$(run_worker_command "$(worker_status_command failed 'tests broke')" 2>&1) \
    || fail "a ledger failure changed the worker status command's result: $out"
  assert_equals "" "$out" "worker status command output"
  assert_equals "failed [at=1790000000]: tests broke" \
    "$(status_log "$HOME_DIR/state/$TASK.status")" "status log"
  rmdir "$HOME_DIR/state/fleet-ledger.jsonl"
  out=$(in_home "$ROOT/bin/fm-fleet-ledger.sh" capture 2>&1) || fail "backstop capture failed: $out"
  assert_equals '["task.status","failed"]' "$(ledger_rows '[.event, .state]')" \
    "ledger rows after the backstop capture"
  pass "ledger failing: the worker's status line still lands exactly, quietly, and the backstop records it later"
}

test_worker_status_line_with_the_flag_absent() {
  local out leftovers
  make_case off-immediate off
  mkdir -p "$HOME_DIR/data"
  out=$(run_worker_command "$(worker_status_command 'done' 'ready')" 2>&1) \
    || fail "the worker status command failed: $out"
  assert_equals "" "$out" "worker status command output"
  assert_equals "done [at=1790000000]: ready" "$(status_log "$HOME_DIR/state/$TASK.status")" "status log"
  leftovers=$(cd "$HOME_DIR/state" && find . -name '*fleet-ledger*')
  assert_equals "" "$leftovers" "ledger files with the flag absent"
  pass "flag off: the worker's status command is a plain append and leaves no ledger file, offset, or lock"
}

test_flag_off_writes_nothing() {
  local leftovers
  make_case off-lifecycle off
  run_lifecycle
  leftovers=$(cd "$HOME_DIR/state" && find . -name '*fleet-ledger*')
  assert_equals "" "$leftovers" "ledger files with the flag absent"
  pass "flag off: the whole lifecycle leaves no ledger file, offset, or lock"
}

# Direct dispatched record under a chosen skills directory; prints effort and skills_commit.
dispatched_fields() {  # <skills-dir|-> <effort|-> [<ledger-dir-name>]
  local args=(dispatched t1 ship sample claude "")
  make_case "disp-$3" on
  [ "$2" = - ] || args+=("$2")
  in_home env FM_SKILLS_DIR="$1" "$ROOT/bin/fm-fleet-ledger.sh" "${args[@]}" || fail "dispatched record failed"
  ledger_rows '[.effort, .skills_commit]'
}

test_dispatched_records_effort_and_skills_commit() {
  local sk="$TMP_ROOT/skills" sha rows
  mkdir -p "$sk/alpha" "$sk/beta" "$TMP_ROOT/empty"
  printf 'one\n' > "$sk/alpha/SKILL.md"
  printf 'two\n' > "$sk/beta/SKILL.md"

  rows=$(dispatched_fields "$sk" high hash)
  case "$rows" in '["high","hash:'[0-9a-f]*'"]') ;; *) fail "expected an installed-content hash, got $rows" ;; esac
  assert_equals "$rows" "$(dispatched_fields "$sk" high hash2)" "the content hash is stable"
  mkdir -p "$TMP_ROOT/elsewhere/deeper"
  cp -R "$sk" "$TMP_ROOT/elsewhere/deeper/skills"
  assert_equals "$rows" "$(dispatched_fields "$TMP_ROOT/elsewhere/deeper/skills" high moved)" "the same skills under another parent hash the same"
  printf 'changed\n' > "$TMP_ROOT/elsewhere/deeper/skills/beta/SKILL.md"
  [ "$rows" != "$(dispatched_fields "$TMP_ROOT/elsewhere/deeper/skills" high edited)" ] || fail "an edited SKILL.md must change the hash"
  mv "$TMP_ROOT/elsewhere/deeper/skills/beta" "$TMP_ROOT/elsewhere/deeper/skills/gamma"
  printf 'two\n' > "$TMP_ROOT/elsewhere/deeper/skills/gamma/SKILL.md"
  [ "$rows" != "$(dispatched_fields "$TMP_ROOT/elsewhere/deeper/skills" high renamed)" ] || fail "a renamed skill must change the hash"

  printf '%s\n' 0123456789abcdef0123456789abcdef01234567 > "$sk/.skills-commit"
  assert_equals '["xhigh","commit:0123456789abcdef0123456789abcdef01234567"]' "$(dispatched_fields "$sk" xhigh marker)" "marker commit"

  rm -f "$sk/.skills-commit"
  git -C "$sk" init -q
  git -C "$sk" add -A
  git -C "$sk" -c user.name=t -c user.email=t@example.invalid commit -qm s
  sha=$(git -C "$sk" rev-parse HEAD)
  assert_equals "[\"default\",\"commit:$sha\"]" "$(dispatched_fields "$sk" - git)" "git checkout commit and default effort"
  pass "dispatched records effort and the skills commit from a marker, a git checkout, or the installed content hash"
}

test_dispatched_records_unknown_skills_when_unreadable() {
  assert_equals '["low","unknown"]' "$(dispatched_fields "$TMP_ROOT/missing" low missing)" "missing skills dir"
  assert_equals '["low","unknown"]' "$(dispatched_fields "$TMP_ROOT/empty" low emptydir)" "skills dir without SKILL.md"
  assert_equals '["low","unknown"]' "$(dispatched_fields "" low unset)" "an empty FM_SKILLS_DIR means not readable on this host"
  pass "dispatched records skills_commit unknown, and still succeeds, when the skills cannot be read"
}

test_relaunched_records_the_launch_without_a_dispatch() {
  make_case relaunched on
  printf '7\n' > "$HOME_DIR/state/.t1.fleet-ledger-offset"
  in_home env FM_SKILLS_DIR="" "$ROOT/bin/fm-fleet-ledger.sh" dispatched t1 ship sample claude "" high || fail "dispatched record failed"
  printf '7\n' > "$HOME_DIR/state/.t1.fleet-ledger-offset"
  in_home env FM_SKILLS_DIR="" "$ROOT/bin/fm-fleet-ledger.sh" relaunched t1 ship sample codex gpt-5 xhigh || fail "relaunched record failed"
  in_home env FM_SKILLS_DIR="" "$ROOT/bin/fm-fleet-ledger.sh" relaunched t1 ship sample codex "" || fail "relaunched record without effort failed"
  assert_equals "$(cat <<'EOF2'
["task.dispatched","claude",null,"high"]
["task.relaunched","codex","gpt-5","xhigh"]
["task.relaunched","codex",null,"default"]
EOF2
)" "$(ledger_rows '[.event, .harness, .model, .effort]')" "a relaunch records its own harness, model and effort and leaves dispatched alone"
  [ -s "$HOME_DIR/state/.t1.fleet-ledger-offset" ] || fail "a relaunch must keep the status offset"
  if in_home "$ROOT/bin/fm-fleet-ledger.sh" relaunched t1 ship sample 2>/dev/null; then fail "relaunched must refuse missing arguments"; fi
  pass "relaunched records harness, model and effort, keeps the status offset, and leaves dispatch counts alone"
}

test_relaunched_records_its_reason() {
  local dispatched_before
  make_case relaunch-reason on
  in_home env -u FM_RELAUNCH_REASON FM_SKILLS_DIR="" "$ROOT/bin/fm-fleet-ledger.sh" dispatched t1 ship sample claude "" high || fail "dispatched record failed"
  dispatched_before=$(ledger_rows 'select(.event == "task.dispatched") | del(.ts)')
  in_home env FM_RELAUNCH_REASON=idle-stop FM_SKILLS_DIR="" "$ROOT/bin/fm-fleet-ledger.sh" dispatched t2 ship sample claude "" high || fail "dispatched record with a reason set failed"
  assert_equals "$dispatched_before" "$(ledger_rows 'select(.event == "task.dispatched" and .task == "t1") | del(.ts)')" "the first dispatched record is unchanged"
  assert_equals 'false' "$(ledger_rows 'select(.event == "task.dispatched" and .task == "t2") | has("text")')" "dispatched ignores FM_RELAUNCH_REASON"
  # Unset (missing data) first, then a valid reason: the unset case must say
  # "other", never an empty or absent text that reads as no relaunch cause.
  in_home env -u FM_RELAUNCH_REASON FM_SKILLS_DIR="" "$ROOT/bin/fm-fleet-ledger.sh" relaunched t1 ship sample codex gpt-5 || fail "relaunched without a reason failed"
  in_home env FM_RELAUNCH_REASON=idle-stop FM_SKILLS_DIR="" "$ROOT/bin/fm-fleet-ledger.sh" relaunched t1 ship sample codex gpt-5 || fail "relaunched with a reason failed"
  in_home env FM_RELAUNCH_REASON="" FM_SKILLS_DIR="" "$ROOT/bin/fm-fleet-ledger.sh" relaunched t1 ship sample codex gpt-5 || fail "relaunched with an empty reason failed"
  in_home env FM_RELAUNCH_REASON='crash; rm -rf' FM_SKILLS_DIR="" "$ROOT/bin/fm-fleet-ledger.sh" relaunched t1 ship sample codex gpt-5 || fail "relaunched with a malformed reason must still record"
  in_home env FM_RELAUNCH_REASON=Quota FM_SKILLS_DIR="" "$ROOT/bin/fm-fleet-ledger.sh" relaunched t1 ship sample codex gpt-5 || fail "relaunched with an uppercase reason must still record"
  in_home env FM_RELAUNCH_REASON=abcdefghijabcdefghijabcdefghijabc FM_SKILLS_DIR="" "$ROOT/bin/fm-fleet-ledger.sh" relaunched t1 ship sample codex gpt-5 || fail "relaunched with an overlong reason must still record"
  assert_equals "$(printf '%s\n' '"other"' '"idle-stop"' '"other"' '"other"' '"other"' '"other"')" \
    "$(ledger_rows 'select(.event == "task.relaunched") | .text')" "each relaunch records its reason, or other"
  pass "relaunched records FM_RELAUNCH_REASON in text, other when unset or malformed, and dispatched is unchanged"
}

test_spawn_records_the_requested_effort() {
  local out
  make_case spawn-effort on
  out=$(in_home "$ROOT/bin/fm-spawn.sh" "$TASK" "$PROJ_DIR" --mode local-only --yolo off --effort high 2>&1) \
    || fail "spawn failed: $out"
  assert_equals '["task.dispatched","high"]' "$(ledger_rows 'select(.event == "task.dispatched") | [.event, .effort]')" "spawn --effort high"
  pass "fm-spawn --effort high records effort high in task.dispatched"
}

# The start trigger (--trigger, --request) lands in the task record and the
# dispatched row; an omitted flag still spawns and records trigger=unset.
test_spawn_records_the_start_trigger() {
  local out meta
  make_case trigger-set on
  meta="$HOME_DIR/state/$TASK.meta"
  out=$(in_home "$ROOT/bin/fm-spawn.sh" "$TASK" "$PROJ_DIR" --mode local-only --yolo off --trigger officer --request req-42 2>&1) \
    || fail "spawn with --trigger failed: $out"
  grep -qx 'trigger=officer' "$meta" || fail "the task record lacks trigger=officer: $(cat "$meta")"
  grep -qx 'request=req-42' "$meta" || fail "the task record lacks request=req-42: $(cat "$meta")"
  assert_equals '["task.dispatched","officer","req-42"]' \
    "$(ledger_rows 'select(.event == "task.dispatched") | [.event, .trigger, .request]')" "dispatched row with a trigger"

  make_case trigger-unset on
  meta="$HOME_DIR/state/$TASK.meta"
  out=$(in_home "$ROOT/bin/fm-spawn.sh" "$TASK" "$PROJ_DIR" --mode local-only --yolo off 2>&1) \
    || fail "spawn without --trigger must still succeed: $out"
  grep -qx 'trigger=unset' "$meta" || fail "an omitted --trigger must record trigger=unset: $(cat "$meta")"
  ! grep -q '^request=' "$meta" || fail "no --request must write no request= line"
  assert_equals '["task.dispatched","unset",false]' \
    "$(ledger_rows 'select(.event == "task.dispatched") | [.event, .trigger, has("request")]')" "dispatched row without a trigger"

  make_case trigger-off off
  meta="$HOME_DIR/state/$TASK.meta"
  out=$(in_home "$ROOT/bin/fm-spawn.sh" "$TASK" "$PROJ_DIR" --mode local-only --yolo off --trigger duty 2>&1) \
    || fail "spawn with the ledger off failed: $out"
  grep -qx 'trigger=duty' "$meta" || fail "the task record must carry the trigger with the ledger off"
  pass "fm-spawn --trigger/--request write trigger= and request= to the task record and the dispatched row; no flag records trigger=unset"
}

test_spawn_refuses_a_bad_trigger() {
  local out class meta
  make_case trigger-bad on
  meta="$HOME_DIR/state/$TASK.meta"
  for class in Tick nonsense ''; do
    if out=$(in_home "$ROOT/bin/fm-spawn.sh" "$TASK" "$PROJ_DIR" --mode local-only --yolo off --trigger "$class" 2>&1); then
      fail "--trigger '$class' must be refused: $out"
    fi
  done
  assert_contains "$out" "--trigger" "the refusal names the flag"
  if out=$(in_home "$ROOT/bin/fm-spawn.sh" "$TASK" "$PROJ_DIR" --mode local-only --yolo off --trigger routed --request 'a b;c' 2>&1); then
    fail "a --request with unsafe characters must be refused: $out"
  fi
  assert_absent "$meta" "a refused spawn must write no task record"
  for class in tick officer routed captain duty failure other; do
    make_case "trigger-$class" on
    in_home "$ROOT/bin/fm-spawn.sh" "$TASK" "$PROJ_DIR" --mode local-only --yolo off --trigger "$class" >/dev/null 2>&1 \
      || fail "class $class must be accepted"
    grep -qx "trigger=$class" "$HOME_DIR/state/$TASK.meta" || fail "class $class not recorded"
  done
  pass "fm-spawn refuses an unknown trigger class or an unsafe request id and accepts all seven classes"
}

test_dispatched_records_trigger_and_request_members() {
  make_case ledger-trigger on
  in_home env FM_SKILLS_DIR="" "$ROOT/bin/fm-fleet-ledger.sh" dispatched t1 ship sample claude "" high routed corr-1 || fail "dispatched with trigger failed"
  in_home env FM_SKILLS_DIR="" "$ROOT/bin/fm-fleet-ledger.sh" dispatched t2 ship sample claude "" high || fail "dispatched without trigger failed"
  in_home env FM_SKILLS_DIR="" "$ROOT/bin/fm-fleet-ledger.sh" dispatched t3 ship sample claude "" high tick || fail "dispatched with trigger only failed"
  assert_equals "$(cat <<'EOF'
["t1","routed","corr-1"]
["t2","unset",null]
["t3","tick",null]
EOF
)" "$(ledger_rows '[.task, .trigger, .request]')" "dispatched trigger and request members"
  if in_home "$ROOT/bin/fm-fleet-ledger.sh" relaunched t1 ship sample claude "" high routed 2>/dev/null; then fail "relaunched must not take a trigger"; fi
  pass "task.dispatched records trigger (unset by default) and request when given; relaunched takes neither"
}

test_flag_on_records_the_task_lifecycle
test_spawn_records_the_requested_effort
test_spawn_records_the_start_trigger
test_spawn_refuses_a_bad_trigger
test_dispatched_records_trigger_and_request_members
test_relaunched_records_the_launch_without_a_dispatch
test_relaunched_records_its_reason
test_dispatched_records_effort_and_skills_commit
test_dispatched_records_unknown_skills_when_unreadable
test_flag_on_records_a_pr_merge_once
test_flag_on_records_a_pr_registration
test_capture_records_a_named_dependency
test_capture_records_audience_and_handoff_tags
test_worker_status_line_is_recorded_when_written
test_worker_status_line_is_recorded_under_a_state_override
test_worker_status_line_is_recorded_under_a_relative_config_override
test_worker_status_command_fails_when_the_append_fails
test_worker_status_line_lands_when_the_ledger_fails
test_worker_status_line_with_the_flag_absent
test_flag_off_writes_nothing
