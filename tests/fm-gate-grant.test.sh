#!/usr/bin/env bash
# tests/fm-gate-grant.test.sh - bin/fm-gate-grant.sh: a recorded, scoped grant
# of the project's gate-edit permission reaches a worker through the launch
# path, survives a relaunch, and is never set for a task without one.
#
# Like tests/fm-spawn-compact-adviser-disable.test.sh, the assertions drive the
# real spawn and the real fm-control relaunch against a fake pane, then EXECUTE
# the launch command the pane received with the harness replaced by a probe that
# prints the environment it started with. The cleanup and PR-registration
# revokes are covered in tests/fm-teardown.test.sh and
# tests/fm-pr-check-security.test.sh.
set -u

# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"

GRANT="$ROOT/bin/fm-gate-grant.sh"
CONTROL="$ROOT/bin/fm-control.sh"
TMP_ROOT=$(fm_test_tmproot fm-gate-grant)

# make_home <name> <id>: a home with one ship task record. Echoes the home dir.
make_home() {
  local name=$1 id=$2 home="$TMP_ROOT/$1/home"
  fm_test_spawn_home "$home" codex
  fm_test_spawn_brief "$home" "$id"
  {
    echo "kind=ship"
    echo "mode=no-mistakes"
  } > "$home/state/$id.meta"
  printf '%s\n' "$home"
}

grant_cmd() { # <home> <args...>
  local home=$1
  shift
  env -u FM_TASK_INBOX FM_HOME="$home" FM_ROOT_OVERRIDE='' FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" "$GRANT" "$@"
}

write_decision() { printf '%s\n' "$2" > "$1/decision"; }

# The probe prints both variables as the launched agent saw them.
install_probe() { # <fakebin> <harness>
  cat > "$1/$2" <<'SH'
#!/bin/sh
printf '%s|%s\n' "${ALLOW_GATE_EDIT-unset}" "${ALLOW_GATE_EDIT_FILES-unset}"
SH
  chmod +x "$1/$2"
}

# Run a launch command in a synthetic pane. With "stale" the pane shell still
# holds an earlier launch's grant: a launch that no longer holds the grant must
# drop it, not inherit it.
run_launch() { # <fakebin> <launch-text> [stale]
  if [ "${3:-}" = stale ]; then
    env -i HOME="$TMP_ROOT/pane-home" PATH="$1:$PATH" TERM=xterm TMUX=synthetic-pane \
      ALLOW_GATE_EDIT=1 ALLOW_GATE_EDIT_FILES=stale.sh /bin/sh -c "$2"
  else
    env -i HOME="$TMP_ROOT/pane-home" PATH="$1:$PATH" TERM=xterm TMUX=synthetic-pane /bin/sh -c "$2"
  fi
}

spawn_case() { # <name> <id>: spawn the task, leaving the launch text in $dir/launch.log
  local name=$1 id=$2 home dir fakebin wt proj out status
  dir="$TMP_ROOT/$name"
  home="$dir/home"
  proj="$dir/project"
  wt="$dir/wt"
  fakebin=$(fm_test_make_spawn_fakebin "$dir/fake")
  fm_git_worktree "$proj" "$wt" "wt-$name"
  : > "$dir/launch.log"
  : > "$dir/pane.log"
  out=$(FM_FAKE_LAUNCH_LOG="$dir/launch.log" FM_FAKE_PANE_LOG="$dir/pane.log" \
    fm_test_run_spawn "$home" "$wt" "$fakebin" "$id" "$proj" --mode no-mistakes --yolo off 2>&1)
  status=$?
  expect_code 0 "$status" "spawn of $id should succeed: $out"
  install_probe "$fakebin" codex
  printf '%s\n' "$fakebin" > "$dir/fakebin.path"
}

test_task_without_a_grant_gets_no_variable() {
  local home dir seen
  home=$(make_home nogrant gg-none)
  dir="$TMP_ROOT/nogrant"
  spawn_case nogrant gg-none
  seen=$(run_launch "$(cat "$dir/fakebin.path")" "$(cat "$dir/launch.log")") || fail "launch failed to run"
  assert_equals 'unset|unset' "$seen" "a task with no grant must start with neither variable"
  assert_not_contains "$(cat "$dir/launch.log")" ALLOW_GATE_EDIT "a task that never held a grant must launch exactly as before"
  [ ! -e "$home/data/gg-none/gate-grant.log" ] || fail "a launch with no grant wrote a grant log"
  pass "a task without a grant starts with no gate-edit variable"
}

test_spawn_carries_a_live_grant() {
  local home dir seen
  home=$(make_home carry gg-carry)
  dir="$TMP_ROOT/carry"
  write_decision "$dir" "firstmate grants gate.sh and hooks/pre-commit.sh for the PR; the edit only adds a check"
  grant_cmd "$home" grant gg-carry --files gate.sh,hooks/pre-commit.sh --pr none --kind tighten \
    --decision-file "$dir/decision" >/dev/null || fail "grant refused"
  spawn_case carry gg-carry
  seen=$(run_launch "$(cat "$dir/fakebin.path")" "$(cat "$dir/launch.log")") || fail "launch failed to run"
  assert_equals '1|gate.sh,hooks/pre-commit.sh' "$seen" "the worker must start with the grant scoped to the named files"
  grep -q ' carry kind=tighten files=gate.sh,hooks/pre-commit.sh' "$home/data/gg-carry/gate-grant.log" \
    || fail "the carry was not logged"
  # Nothing is written into the worker's gate-protected settings files.
  if [ -e "$dir/wt/.claude/settings.local.json" ]; then
    grep -q 'ALLOW_GATE_EDIT' "$dir/wt/.claude/settings.local.json" \
      && fail "the grant was written into the worker's settings.local.json"
  fi
  pass "spawn carries a live grant into the worker's environment, scoped to the named files"
}

# The strictest launch-env-allowlist posture clears the agent's environment to
# Firstmate's own floor; the grant must still arrive, and a task with no grant
# must still start with neither variable.
test_grant_survives_the_launch_env_allowlist() {
  local home dir seen
  home=$(make_home allow gg-allow)
  dir="$TMP_ROOT/allow"
  : > "$home/config/launch-env-allowlist"
  write_decision "$dir" 'firstmate grants gate.sh for the PR; the edit only tightens a check'
  grant_cmd "$home" grant gg-allow --files gate.sh --pr none --kind tighten --decision-file "$dir/decision" >/dev/null \
    || fail "grant refused"
  spawn_case allow gg-allow
  assert_contains "$(cat "$dir/launch.log")" '/usr/bin/env -i' "the allowlist should launch under a cleared environment"
  seen=$(run_launch "$(cat "$dir/fakebin.path")" "$(cat "$dir/launch.log")") || fail "launch failed to run"
  assert_equals '1|gate.sh' "$seen" "the grant must survive the cleared allowlisted environment"
  home=$(make_home allow-none gg-allow-none)
  dir="$TMP_ROOT/allow-none"
  : > "$home/config/launch-env-allowlist"
  spawn_case allow-none gg-allow-none
  seen=$(run_launch "$(cat "$dir/fakebin.path")" "$(cat "$dir/launch.log")") || fail "launch failed to run"
  assert_equals 'unset|unset' "$seen" "a task with no grant must start with neither variable under the allowlist either"
  pass "the grant survives the launch-env allowlist, and a task without one still gets neither variable there"
}

test_relaunch_keeps_a_live_grant_and_drops_a_revoked_one() {
  local home dir id=gg-relaunch out status seen launch err
  home=$(make_home relaunch "$id")
  dir="$TMP_ROOT/relaunch"
  mkdir -p "$dir/fake" "$dir/user-home"
  fm_test_fake_tmux_relaunch "$dir/fakebin"
  fm_git_worktree "$dir/proj" "$dir/wt" wt-relaunch
  {
    echo "window=fmses:fm-$id"
    echo "endpoint_task_id=$id"
    echo "worktree=$dir/wt"
    echo "project=$dir/proj"
    echo "kind=ship"
    echo "mode=no-mistakes"
    echo "yolo=off"
    echo "tasktmp=$dir/tasktmp"
    echo "model=default"
    echo "effort=default"
  } > "$home/state/$id.meta"
  write_decision "$dir" 'Lee, main chat, 2026-11-13: "yes, loosen gate.sh for this PR"'
  grant_cmd "$home" grant "$id" --files gate.sh --pr none --kind signoff --decision-file "$dir/decision" >/dev/null \
    || fail "grant refused"
  echo "harness=codex" >> "$home/state/$id.meta"
  install_probe "$dir/fakebin" codex
  relaunch() {
    : > "$dir/fake/literal"; : > "$dir/fake/keys"
    printf 'codex' > "$dir/fake/command"
    printf '%s\n' "fm-$id" > "$dir/fake/windows"
    printf '%s' "$dir/wt" > "$dir/fake/cwd"
    rm -f "$dir/fake/launch"
    out=$(env PATH="$dir/fakebin:$PATH" FM_HOME="$home" FM_FAKE_DIR="$dir/fake" \
      HOME="$dir/user-home" CLAUDE_CONFIG_DIR='' FM_SPAWN_NO_GUARD=1 \
      FM_CONTROL_POLL=0.01 FM_CONTROL_EXIT_WAIT=0.05 FM_CONTROL_LAUNCH_WAIT=0.05 \
      "$CONTROL" "$id" relaunch --note 'replacement continues the same task' 2>&1)
    status=$?
    expect_code 0 "$status" "relaunch should succeed: $out"
    launch=$(cat "$dir/fake/launch" 2>/dev/null)
    [ -n "$launch" ] || fail "relaunch sent no replacement launch command"
    run_launch "$dir/fakebin" "$launch" stale || fail "the replacement launch failed to run"
  }
  seen=$(relaunch)
  assert_equals '1|gate.sh' "$seen" "a relaunch must keep a live grant"
  seen=$(relaunch)
  assert_equals '1|gate.sh' "$seen" "a second relaunch must still keep it"
  [ "$(grep -c ' carry ' "$home/data/$id/gate-grant.log")" -ge 2 ] || fail "each relaunch carry must be logged"
  err=$(grant_cmd "$home" revoke "$id" --reason test 2>&1 >/dev/null) || fail "revoke failed"
  assert_contains "$err" 'actionable: the worker of gg-relaunch' "revoking a carried grant must say the running worker still holds it"
  seen=$(relaunch)
  assert_equals 'unset|unset' "$seen" "a relaunch after a revoke must carry nothing, and must drop the variable a pane shell kept"
  pass "relaunch keeps a live grant and drops a revoked one"
}

test_a_grant_without_a_decision_is_refused() {
  local home dir out status
  home=$(make_home refuse gg-refuse)
  dir="$TMP_ROOT/refuse"
  : > "$dir/empty"
  printf '  \n\t\n' > "$dir/blank"
  for f in "$dir/empty" "$dir/blank" "$dir/missing"; do
    out=$(grant_cmd "$home" grant gg-refuse --files gate.sh --pr none --kind signoff --decision-file "$f" 2>&1)
    status=$?
    [ "$status" -ne 0 ] || fail "a grant with decision file ${f##*/} was accepted: $out"
    [ ! -e "$home/state/gg-refuse.gate-grant" ] || fail "a refused grant left a record (${f##*/})"
  done
  out=$(grant_cmd "$home" grant gg-refuse --files gate.sh --pr none --kind signoff 2>&1) \
    && fail "a grant with no --decision-file was accepted: $out"
  out=$(printf '' | grant_cmd "$home" grant gg-refuse --files gate.sh --pr none --kind signoff --decision-file - 2>&1) \
    && fail "a grant with an empty stdin decision was accepted: $out"
  [ ! -e "$home/state/gg-refuse.gate-grant" ] || fail "a refused grant left a record"
  pass "a grant with an empty or missing decision is refused and leaves no record"
}

test_grant_validation() {
  local home dir bad
  home=$(make_home valid gg-valid)
  dir="$TMP_ROOT/valid"
  write_decision "$dir" 'firstmate grants gate.sh'
  for bad in '' '/etc/passwd' '../gate.sh' 'a/../b.sh' 'a b.sh' 'a;b.sh' "a'b.sh" '*.sh' 'a,,b.sh' 'a.sh,' './a.sh' 'a//b.sh'; do
    grant_cmd "$home" grant gg-valid --files "$bad" --pr none --kind tighten --decision-file "$dir/decision" >/dev/null 2>&1 \
      && fail "the file list '$bad' was accepted"
  done
  grant_cmd "$home" grant gg-valid --files gate.sh --pr 12 --kind tighten --decision-file "$dir/decision" >/dev/null 2>&1 \
    && fail "a bare PR number was accepted"
  grant_cmd "$home" grant gg-valid --files gate.sh --pr none --kind loosen --decision-file "$dir/decision" >/dev/null 2>&1 \
    && fail "an unknown kind was accepted"
  grant_cmd "$home" grant gg-nosuch --files gate.sh --pr none --kind tighten --decision-file "$dir/decision" >/dev/null 2>&1 \
    && fail "a grant for a task with no record was accepted"
  grant_cmd "$home" grant gg-valid --files gate.sh --pr https://github.com/o/r/pull/9 --kind tighten \
    --decision-file "$dir/decision" >/dev/null 2>&1 && fail "a URL grant with no --head was accepted"
  [ ! -e "$home/state/gg-valid.gate-grant" ] && [ ! -e "$home/state/gg-valid.gate-grant.d" ] \
    || fail "a refused headless grant left a record"
  for bad in abc1234 0123456789abcdef0123456789abcdef012345670 0123456789ABCDEF0123456789abcdef01234567 0123456789abcdefg123456789abcdef01234567; do
    grant_cmd "$home" grant gg-valid --files gate.sh --pr https://github.com/o/r/pull/9 --kind tighten \
      --decision-file "$dir/decision" --head "$bad" >/dev/null 2>&1 && fail "the head '$bad' was accepted"
  done
  [ ! -e "$home/state/gg-valid.gate-grant" ] && [ ! -e "$home/state/gg-valid.gate-grant.d" ] \
    || fail "a refused bad-head grant left a record"
  grant_cmd "$home" grant gg-valid --files gate.sh --pr https://github.com/o/r/pull/9 --kind tighten \
    --decision-file "$dir/decision" --head 0123456789abcdef0123456789abcdef01234567 >/dev/null || fail "a valid grant was refused"
  grant_cmd "$home" grant gg-valid --files other.sh --pr none --kind tighten --decision-file "$dir/decision" >/dev/null 2>&1 \
    && fail "a second grant silently replaced the first"
  grant_cmd "$home" show gg-valid | grep -q 'files=gate.sh pr=https://github.com/o/r/pull/9' || fail "show did not report the grant"
  grant_cmd "$home" revoke gg-valid >/dev/null || fail "revoke failed"
  grant_cmd "$home" revoke gg-valid | grep -q 'no gate grant' || fail "a second revoke was not an idempotent no-op"
  pass "grant validates files, PR, kind and task, refuses a second grant, and revoke is idempotent"
}

test_a_damaged_record_carries_nothing() {
  local home dir out status
  home=$(make_home damaged gg-damaged)
  dir="$TMP_ROOT/damaged"
  write_decision "$dir" 'firstmate grants gate.sh'
  grant_cmd "$home" grant gg-damaged --files gate.sh --pr none --kind tighten --decision-file "$dir/decision" >/dev/null \
    || fail "grant refused"
  printf 'rewritten after the grant\n' > "$home/state/gg-damaged.gate-grant.decision"
  out=$(grant_cmd "$home" env gg-damaged 2>/dev/null)
  status=$?
  [ "$status" -ne 0 ] || fail "a record whose decision changed was carried"
  case "$out" in *'export ALLOW_GATE_EDIT=1'*) fail "a damaged record set the variable: $out" ;; esac
  grep -q ' carry-refused ' "$home/data/gg-damaged/gate-grant.log" || fail "the refused carry was not logged"
  pass "a record that is not whole is never carried"
}

test_env_prefix_follows_the_grant_lifecycle() {
  local home dir
  home=$(make_home prefix gg-prefix)
  dir="$TMP_ROOT/prefix"
  write_decision "$dir" 'firstmate grants gate.sh'
  [ -z "$(grant_cmd "$home" env gg-prefix)" ] || fail "a task that never held a grant got a prefix"
  grant_cmd "$home" grant gg-prefix --files gate.sh --pr none --kind tighten --decision-file "$dir/decision" >/dev/null \
    || fail "grant refused"
  assert_contains "$(grant_cmd "$home" env gg-prefix)" "export ALLOW_GATE_EDIT_FILES='gate.sh'" "a live grant must be exported"
  grant_cmd "$home" revoke gg-prefix >/dev/null || fail "revoke failed"
  assert_equals 'unset ALLOW_GATE_EDIT ALLOW_GATE_EDIT_FILES; ' "$(grant_cmd "$home" env gg-prefix)" \
    "a carried then revoked grant must drop the variable a pane shell kept"
  grant_cmd "$home" grant gg-prefix --files gate.sh --pr none --kind tighten --decision-file "$dir/decision" >/dev/null \
    || fail "second grant refused"
  [ -z "$(grant_cmd "$home" revoke gg-prefix --reason 'task cleanup' --cleanup 2>&1 >/dev/null)" ] \
    || fail "a cleanup revoke must not warn about the worker it is retiring"
  assert_equals 'unset ALLOW_GATE_EDIT ALLOW_GATE_EDIT_FILES; ' "$(grant_cmd "$home" env gg-prefix)" \
    "a cleanup revoke must still drop the variable from a launch before teardown finishes"
  pass "the launch prefix follows the grant: nothing, export, unset, and unset after a cleanup revoke"
}

# A worker cannot grant itself the gate edit: a launched worker carries
# FM_TASK_INBOX, and one that dropped it still runs inside its task worktree.
test_a_worker_cannot_grant_itself() {
  local home dir out
  home=$(make_home selfgrant gg-self)
  dir="$TMP_ROOT/selfgrant"
  mkdir -p "$dir/wt/sub"
  echo "worktree=$dir/wt" >> "$home/state/gg-self.meta"
  write_decision "$dir" 'firstmate grants gate.sh'
  out=$(FM_TASK_INBOX="$home/state/gg-self.inbox" FM_HOME="$home" FM_ROOT_OVERRIDE='' FM_STATE_OVERRIDE="$home/state" \
    FM_DATA_OVERRIDE="$home/data" "$GRANT" grant gg-self --files gate.sh --pr none --kind tighten \
    --decision-file "$dir/decision" 2>&1) && fail "a caller with FM_TASK_INBOX set was granted: $out"
  assert_contains "$out" 'FM_TASK_INBOX' "the refusal must name why"
  [ ! -e "$home/state/gg-self.gate-grant" ] || fail "a refused self-grant left a record"
  out=$(cd "$dir/wt/sub" && grant_cmd "$home" grant gg-self --files gate.sh --pr none --kind tighten \
    --decision-file "$dir/decision" 2>&1) && fail "a caller inside a task worktree was granted: $out"
  [ ! -e "$home/state/gg-self.gate-grant" ] || fail "a grant from inside a task worktree left a record"
  [ "$(grep -c ' grant-refused ' "$home/data/gg-self/gate-grant.log")" = 2 ] || fail "each refused self-grant must be logged"
  out=$(FM_TASK_INBOX="$TMP_ROOT/selfgrant/parent-home/state/mate.inbox" FM_HOME="$home" FM_ROOT_OVERRIDE='' \
    FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" "$GRANT" grant gg-self --files gate.sh --pr none \
    --kind tighten --decision-file "$dir/decision" 2>&1) \
    || fail "a secondmate home's firstmate, holding its parent's inbox, was refused: $out"
  grant_cmd "$home" revoke gg-self >/dev/null || fail "revoke failed"
  (cd "$home" && grant_cmd "$home" grant gg-self --files gate.sh --pr none --kind tighten \
    --decision-file "$dir/decision" >/dev/null) || fail "a grant from firstmate's home was refused"
  pass "a task worker cannot grant itself the gate edit, each refusal is logged, and a secondmate home's firstmate can grant"
}

# One task may hold a grant per PR: the launch carries the union, an overlap
# refuses, a per-PR revoke leaves the others, and `--pr none` stays single.
test_several_grants_for_one_task() {
  local home dir out p1=https://github.com/o/r/pull/1 p2=https://github.com/o/r/pull/2 p3=https://github.com/o/r/pull/3
  home=$(make_home multi gg-multi)
  dir="$TMP_ROOT/multi"
  write_decision "$dir" 'firstmate grants the edits'
  grant_cmd "$home" grant gg-multi --files a.sh,b.sh --pr "$p1" --kind tighten --decision-file "$dir/decision" --head 0123456789abcdef0123456789abcdef01234567 >/dev/null \
    || fail "the first grant was refused"
  grant_cmd "$home" grant gg-multi --files c.sh --pr "$p2" --kind signoff --decision-file "$dir/decision" --head 0123456789abcdef0123456789abcdef01234567 >/dev/null \
    || fail "a second non-overlapping grant was refused"
  out=$(grant_cmd "$home" env gg-multi) || fail "env failed with two grants"
  assert_contains "$out" "export ALLOW_GATE_EDIT_FILES='a.sh,b.sh,c.sh'" "the carry must be the union of both grants"
  out=$(grant_cmd "$home" grant gg-multi --files b.sh,d.sh --pr "$p3" --kind tighten --decision-file "$dir/decision" --head 0123456789abcdef0123456789abcdef01234567 2>&1) \
    && fail "an overlapping grant was accepted"
  assert_contains "$out" 'b.sh' "the refusal must name the overlapping file"
  assert_contains "$out" "$p1" "the refusal must name the other PR"
  out=$(grant_cmd "$home" grant gg-multi --files e.sh --pr "$p2" --kind tighten --decision-file "$dir/decision" --head 0123456789abcdef0123456789abcdef01234567 2>&1) \
    && fail "a second grant for the same PR was accepted"
  out=$(grant_cmd "$home" grant gg-multi --files e.sh --pr none --kind tighten --decision-file "$dir/decision" 2>&1) \
    && fail "a --pr none grant was accepted beside others"
  out=$(grant_cmd "$home" show gg-multi)
  assert_contains "$out" "pr=$p1 head=0123456789abcdef0123456789abcdef01234567" "show must list the first grant with its head"
  assert_contains "$out" "pr=$p2" "show must list the second grant"
  grep -c ' carry kind=' "$home/data/gg-multi/gate-grant.log" | grep -qx 2 || fail "each grant's carry must be logged"
  grant_cmd "$home" revoke gg-multi --pr "$p1" >/dev/null || fail "per-PR revoke failed"
  assert_contains "$(grant_cmd "$home" env gg-multi)" "export ALLOW_GATE_EDIT_FILES='c.sh'" "a per-PR revoke must leave the other grant"
  assert_contains "$(grant_cmd "$home" revoke gg-multi --pr "$p1")" 'no gate grant' "revoking a PR twice must be a no-op"
  grant_cmd "$home" grant gg-multi --files a.sh --pr "$p3" --kind tighten --decision-file "$dir/decision" --head 0123456789abcdef0123456789abcdef01234567 >/dev/null \
    || fail "a grant on the freed files was refused"
  grant_cmd "$home" revoke gg-multi >/dev/null || fail "revoke all failed"
  [ ! -e "$home/state/gg-multi.gate-grant.d" ] && [ ! -e "$home/state/gg-multi.gate-grant" ] || fail "revoke all left records"
  grep -c ' revoke ' "$home/data/gg-multi/gate-grant.log" | grep -qx 3 || fail "every revoke must be logged"
  pass "several grants: union carried, overlap and repeat refused, per-PR revoke, revoke all"
}

test_pr_none_grant_refuses_a_second_and_registration_form() {
  local home dir p1=https://github.com/o/r/pull/1 p2=https://github.com/o/r/pull/2 p9=https://github.com/o/r/pull/9
  home=$(make_home none gg-none)
  dir="$TMP_ROOT/none"
  write_decision "$dir" 'firstmate grants the edits'
  grant_cmd "$home" grant gg-none --files a.sh --pr none --kind tighten --decision-file "$dir/decision" >/dev/null || fail "grant refused"
  grant_cmd "$home" grant gg-none --files b.sh --pr "$p1" --kind tighten --decision-file "$dir/decision" --head 0123456789abcdef0123456789abcdef01234567 >/dev/null 2>&1 \
    && fail "a grant was accepted beside a --pr none grant"
  grant_cmd "$home" revoke gg-none --registered "$p9" >/dev/null || fail "registration revoke failed"
  assert_equals '' "$(grant_cmd "$home" show gg-none | grep -c '^gate grant for' | grep -vx 0)" "registration must remove the --pr none grant"
  grant_cmd "$home" grant gg-none --files a.sh --pr "$p1" --kind tighten --decision-file "$dir/decision" --head 0123456789abcdef0123456789abcdef01234567 >/dev/null || fail "grant refused"
  grant_cmd "$home" grant gg-none --files b.sh --pr "$p2" --kind tighten --decision-file "$dir/decision" --head 0123456789abcdef0123456789abcdef01234567 >/dev/null || fail "grant refused"
  grant_cmd "$home" revoke gg-none --registered "$p9" >/dev/null || fail "registration revoke failed"
  assert_contains "$(grant_cmd "$home" env gg-none)" "ALLOW_GATE_EDIT_FILES='a.sh,b.sh'" "registering another PR must keep both grants"
  grant_cmd "$home" revoke gg-none --registered "$p2" >/dev/null || fail "registration revoke failed"
  assert_contains "$(grant_cmd "$home" env gg-none)" "ALLOW_GATE_EDIT_FILES='a.sh'" "registering a PR must remove only its grant"
  pass "--pr none stays single-grant, and the registration revoke removes only its own PR's grant"
}

test_a_damaged_second_record_carries_nothing() {
  local home dir out status
  home=$(make_home damaged2 gg-damaged2)
  dir="$TMP_ROOT/damaged2"
  write_decision "$dir" 'firstmate grants the edits'
  grant_cmd "$home" grant gg-damaged2 --files a.sh --pr https://github.com/o/r/pull/1 --kind tighten --decision-file "$dir/decision" --head 0123456789abcdef0123456789abcdef01234567 >/dev/null || fail "grant refused"
  grant_cmd "$home" grant gg-damaged2 --files b.sh --pr https://github.com/o/r/pull/2 --kind tighten --decision-file "$dir/decision" --head 0123456789abcdef0123456789abcdef01234567 >/dev/null || fail "grant refused"
  printf 'rewritten\n' > "$(ls "$home"/state/gg-damaged2.gate-grant.d/*.decision)"
  out=$(grant_cmd "$home" env gg-damaged2 2>/dev/null)
  status=$?
  [ "$status" -ne 0 ] || fail "a damaged second record was carried"
  assert_equals 'unset ALLOW_GATE_EDIT ALLOW_GATE_EDIT_FILES; ' "$out" "a damaged record must give the unset prefix only"
  pass "one damaged record among several gives the unset prefix and exit 1"
}

test_a_codex_task_is_refused_and_a_claude_task_is_granted() {
  local home dir out status line
  home=$(make_home harnessrefuse gg-harness)
  dir="$TMP_ROOT/harnessrefuse"
  write_decision "$dir" 'firstmate grants the edits'
  echo "harness=codex" >> "$home/state/gg-harness.meta"
  out=$(grant_cmd "$home" grant gg-harness --files a.sh --pr none --kind tighten --decision-file "$dir/decision" 2>&1)
  status=$?
  [ "$status" -ne 0 ] || fail "a grant for a codex task was recorded"
  line='gate grants do not reach Codex commands (inherit=core); relaunch this task on claude'
  assert_equals "$line" "$out" "the refusal must be exactly one named line"
  [ ! -e "$home/state/gg-harness.gate-grant" ] || fail "a refused codex grant left a record"
  [ ! -e "$home/state/gg-harness.gate-grant.decision" ] || fail "a refused codex grant left a decision"
  out=$(grant_cmd "$home" show gg-harness 2>&1)
  assert_equals 'no gate grant for gg-harness' "$out" "nothing may be recorded for a codex task"
  home=$(make_home harnessclaude gg-claude)
  dir="$TMP_ROOT/harnessclaude"
  write_decision "$dir" 'firstmate grants the edits'
  echo "harness=claude" >> "$home/state/gg-claude.meta"
  grant_cmd "$home" grant gg-claude --files a.sh --pr none --kind tighten --decision-file "$dir/decision" >/dev/null 2>&1 \
    || fail "a claude task's grant was refused"
  [ -f "$home/state/gg-claude.gate-grant" ] || fail "a claude task's grant was not recorded"
  pass "a codex task's grant is refused with one named line and records nothing; a claude task still gets its grant"
}

test_speed_kind_is_a_firstmate_grant() {
  local home dir out
  home=$(make_home speed gg-speed)
  dir="$TMP_ROOT/speed"
  write_decision "$dir" 'firstmate grants gate.sh for the PR; speed fix, coverage kept: the nightly run still covers the rest'
  grant_cmd "$home" grant gg-speed --files gate.sh --pr https://github.com/o/r/pull/9 --kind speed \
    --decision-file "$dir/decision" --head 0123456789abcdef0123456789abcdef01234567 >/dev/null \
    || fail "a speed grant with a decision was refused"
  out=$(grant_cmd "$home" show gg-speed)
  assert_contains "$out" 'kind=speed files=gate.sh' "show must report the speed kind"
  assert_contains "$out" 'coverage kept' "show must print the recorded decision"
  assert_contains "$(grant_cmd "$home" env gg-speed)" "ALLOW_GATE_EDIT_FILES='gate.sh'" "a speed grant must carry into the launch"
  grep -q ' grant kind=speed files=gate.sh' "$home/data/gg-speed/gate-grant.log" || fail "the speed grant was not logged with its kind"
  grant_cmd "$home" grant gg-speed --files other.sh --pr https://github.com/o/r/pull/10 --kind speedy \
    --decision-file "$dir/decision" --head 0123456789abcdef0123456789abcdef01234567 >/dev/null 2>&1 \
    && fail "an unknown kind was accepted next to speed"
  : > "$dir/empty"
  grant_cmd "$home" grant gg-speed --files other.sh --pr https://github.com/o/r/pull/10 --kind speed \
    --decision-file "$dir/empty" --head 0123456789abcdef0123456789abcdef01234567 >/dev/null 2>&1 \
    && fail "a speed grant with an empty decision was accepted"
  pass "speed is accepted and recorded with its kind; an unknown kind and an empty speed decision still refuse"
}

test_task_without_a_grant_gets_no_variable
test_a_codex_task_is_refused_and_a_claude_task_is_granted
test_a_worker_cannot_grant_itself
test_env_prefix_follows_the_grant_lifecycle
test_spawn_carries_a_live_grant
test_grant_survives_the_launch_env_allowlist
test_relaunch_keeps_a_live_grant_and_drops_a_revoked_one
test_a_grant_without_a_decision_is_refused
test_grant_validation
test_a_damaged_record_carries_nothing
test_several_grants_for_one_task
test_pr_none_grant_refuses_a_second_and_registration_form
test_a_damaged_second_record_carries_nothing
test_speed_kind_is_a_firstmate_grant
