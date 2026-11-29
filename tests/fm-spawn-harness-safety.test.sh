#!/usr/bin/env bash
# fm-spawn refuses a ship task on a harness with no wired safety hooks (fleet rules
# section 9) before leasing a worktree, while a scout and a hooked harness are not
# refused by that rule. bin/fm-harness-safety-lib.sh owns the table; a home states its
# own answers in config/harness-safety-hooks. This suite unsets the permissive test table
# that tests/lib.sh installs, so the production table is what runs.
set -u
# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"
unset FM_HARNESS_SAFETY_TABLE
TMP_ROOT=$(fm_test_tmproot fm-spawn-harness-safety)
home="$TMP_ROOT/home"
fakebin=$(fm_test_make_spawn_fakebin "$TMP_ROOT/fake" pi)
fm_test_spawn_home "$home" claude
fm_git_init_commit "$TMP_ROOT"
real="$home/projects/real"
wt="$TMP_ROOT/wt"
fm_git_worktree "$real" "$wt" harness-safety-test
MSG='has no wired safety hooks'

# spawn <id> <harness> [extra fm-spawn args]: output in $TMP_ROOT/<id>.out, exit code in $rc.
spawn() {
  local id=$1 harness=$2
  shift 2
  fm_test_spawn_brief "$home" "$id"
  rc=0
  (cd "$home" && fm_test_run_spawn "$home" "$wt" "$fakebin" "$id" "$real" --harness "$harness" "$@") > "$TMP_ROOT/$id.out" || rc=$?
}

for harness in pi pi-signed omp kimi opencode; do
  spawn "ship-$harness" "$harness" --mode no-mistakes --yolo off
  [ "$rc" -ne 0 ] || fail "$harness ship spawn succeeded: $(cat "$TMP_ROOT/ship-$harness.out")"
  assert_grep "$MSG" "$TMP_ROOT/ship-$harness.out" "$harness ship: expected the safety-hook refusal"
  assert_grep 'claude, codex, or agy' "$TMP_ROOT/ship-$harness.out" "$harness ship: the refusal must offer a hooked harness"
  [ ! -e "$home/state/ship-$harness.meta" ] || fail "$harness ship: meta was written"
done
pass 'a ship task on a hookless or unrecorded harness is refused, naming a hooked harness'

spawn scout-pi pi --scout
! grep -q "$MSG" "$TMP_ROOT/scout-pi.out" || fail "a scout on pi hit the ship-only refusal: $(cat "$TMP_ROOT/scout-pi.out")"
pass 'a scout on a hookless harness is not refused by the safety-hook rule'

spawn ship-claude claude --mode no-mistakes --yolo off
[ "$rc" -eq 0 ] || fail "a claude ship spawn was refused: $(cat "$TMP_ROOT/ship-claude.out")"
pass 'a ship task on a hooked harness still spawns'

printf '%s\n' '# pi hooks wired on this machine' 'pi yes' > "$home/config/harness-safety-hooks"
spawn ship-pi-yes pi --mode no-mistakes --yolo off
! grep -q "$MSG" "$TMP_ROOT/ship-pi-yes.out" || fail "config/harness-safety-hooks did not lift the refusal: $(cat "$TMP_ROOT/ship-pi-yes.out")"
printf '%s\n' 'claude no' > "$home/config/harness-safety-hooks"
spawn ship-claude-no claude --mode no-mistakes --yolo off
[ "$rc" -ne 0 ] || fail 'config/harness-safety-hooks could not mark claude as hookless'
assert_grep "$MSG" "$TMP_ROOT/ship-claude-no.out" 'claude no: expected the refusal'
rm -f "$home/config/harness-safety-hooks"
pass "a home's config/harness-safety-hooks overrides the built-in table"

# shellcheck source=bin/fm-harness-safety-lib.sh
. "$ROOT/bin/fm-harness-safety-lib.sh"
[ "$(fm_harness_safety_hooks agy)" = yes ] || fail 'agy must be hooked'
[ "$(fm_harness_safety_hooks no-such-harness)" = no ] || fail 'an unknown harness must default to no'
printf '%s\n' 'pi yes' 'kimi yes' 'kimi no' '* yes' 'bogus maybe' > "$TMP_ROOT/table"
[ "$(fm_harness_safety_hooks kimi "$TMP_ROOT")" = no ] || fail 'a table in a config dir is read only as harness-safety-hooks'
mkdir -p "$TMP_ROOT/cfg"
cp "$TMP_ROOT/table" "$TMP_ROOT/cfg/harness-safety-hooks"
[ "$(fm_harness_safety_hooks pi "$TMP_ROOT/cfg")" = yes ] || fail 'an exact line must apply'
[ "$(fm_harness_safety_hooks omp "$TMP_ROOT/cfg")" = no ] || fail 'a * line must not switch other harnesses on'
[ "$(fm_harness_safety_hooks kimi "$TMP_ROOT/cfg")" = no ] || fail 'the last matching line must win'
pass 'the table defaults unknown harnesses to no and honors only exact names and last-line-wins'

# A raw launch command is not a verified adapter: a spoofed basename must not count as hooked.
fm_test_spawn_brief "$home" ship-raw
rc=0
(cd "$home" && fm_test_run_spawn "$home" "$wt" "$fakebin" ship-raw "$real" --harness '/tmp/x/claude --yes' --mode no-mistakes --yolo off) > "$TMP_ROOT/ship-raw.out" || rc=$?
[ "$rc" -ne 0 ] || fail "a raw launch spoofing claude spawned a ship: $(cat "$TMP_ROOT/ship-raw.out")"
assert_grep "$MSG" "$TMP_ROOT/ship-raw.out" 'raw launch: expected the safety-hook refusal'
[ "$(fm_harness_safety_hooks claude '' raw)" = no ] || fail 'a raw launch must not take the built-in yes'
pass 'a raw launch command counts as unhooked for a ship task'

# A secondmate is a persistent worker that may merge, so the same refusal covers it. A relaunch
# takes the same check (kind comes from the record); the relaunch cases are at the end of this file.
sm_home="$TMP_ROOT/sm-home"
mkdir -p "$sm_home/bin" "$sm_home/data" "$sm_home/state" "$sm_home/config" "$sm_home/projects"
: > "$sm_home/AGENTS.md"
printf '%s\n' sm > "$sm_home/.fm-secondmate-home"
printf '# Charter\n\nSecondmate charter for sm.\n' > "$sm_home/data/charter.md"
printf 'projects/\nstate/\ndata/\nconfig/\n.no-mistakes/\n' > "$sm_home/.gitignore"
git -C "$sm_home" init -q -b main

# sm_spawn <id> <harness>: a --secondmate spawn; output in $TMP_ROOT/<id>.out, exit code in $rc.
sm_spawn() {
  rc=0
  (cd "$home" && fm_test_run_spawn "$home" "$sm_home" "$fakebin" "$1" "$sm_home" --harness "$2" --secondmate) > "$TMP_ROOT/$1.out" || rc=$?
}

for harness in pi pi-signed omp; do
  sm_spawn "sm-$harness" "$harness"
  [ "$rc" -ne 0 ] || fail "$harness secondmate spawn succeeded: $(cat "$TMP_ROOT/sm-$harness.out")"
  assert_grep "$MSG" "$TMP_ROOT/sm-$harness.out" "$harness secondmate: expected the safety-hook refusal"
  assert_grep 'secondmate on a hooked harness' "$TMP_ROOT/sm-$harness.out" "$harness secondmate: the refusal must offer a hooked harness"
  [ ! -e "$home/state/sm-$harness.meta" ] || fail "$harness secondmate: meta was written"
done
pass 'a secondmate on a hookless harness is refused, naming a hooked harness'

sm_spawn sm-claude claude
! grep -q "$MSG" "$TMP_ROOT/sm-claude.out" || fail "a claude secondmate hit the safety-hook refusal: $(cat "$TMP_ROOT/sm-claude.out")"
pass 'a secondmate on a hooked harness is not refused by the safety-hook rule'

# A secondmate relaunch takes the same refusal: kind and harness come from the task's record.
# Driven through the real spawn against the relaunch tmux fake; a refusal leaves the fake pane
# with no launch command and the task record byte-identical.
RL_ID=sm-relaunch

# rl_case <name> <harness>: a secondmate task whose agent exited. Echoes the case dir.
rl_case() {
  local d="$TMP_ROOT/rl-$1"
  fm_test_spawn_home "$d/home" claude
  fm_test_fake_tmux_relaunch "$d/fakebin"
  fm_fake_exit0 "$d/fakebin" treehouse
  fm_test_spawn_brief "$d/home" "$RL_ID"
  mkdir -p "$d/fake" "$d/smhome/bin" "$d/smhome/data" "$d/user-home"
  : > "$d/smhome/AGENTS.md"
  printf '%s\n' "$RL_ID" > "$d/smhome/.fm-secondmate-home"
  printf '# Charter\n\nSecondmate charter for sm.\n' > "$d/smhome/data/charter.md"
  git -C "$d/smhome" init -q -b main
  : > "$d/fake/literal"
  : > "$d/fake/keys"
  printf 'zsh' > "$d/fake/command"
  printf '%s\n' "fm-$RL_ID" > "$d/fake/windows"
  printf '%s' "$d/smhome" > "$d/fake/cwd"
  {
    echo "window=fmses:fm-$RL_ID"
    echo "endpoint_task_id=$RL_ID"
    echo "worktree=$d/smhome"
    echo "project=$d/smhome"
    echo "harness=$2"
    echo "kind=secondmate"
    echo "mode=secondmate"
    echo "yolo=off"
    echo "model=default"
    echo "effort=default"
  } > "$d/home/state/$RL_ID.meta"
  printf '%s\n' "$d"
}

# rl_run <case-dir> [extra fm-spawn args]: relaunches the case's task; sets OUT and RC.
rl_run() {
  local d=$1 home=$1/home
  shift
  RC=0
  OUT=$(env PATH="$d/fakebin:$PATH" FM_HOME="$home" FM_FAKE_DIR="$d/fake" \
    HOME="$d/user-home" CLAUDE_CONFIG_DIR='' FM_SPAWN_NO_GUARD=1 TMUX=fake,1,0 \
    FM_ROOT_OVERRIDE='' FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
    FM_PROJECTS_OVERRIDE="$home/projects" FM_CONFIG_OVERRIDE="$home/config" \
    "$ROOT/bin/fm-spawn.sh" "$RL_ID" --relaunch "$@" 2>&1) || RC=$?
}

for harness in pi pi-signed omp kimi; do
  d=$(rl_case "$harness" "$harness")
  before=$(cat "$d/home/state/$RL_ID.meta")
  rl_run "$d"
  [ "$RC" -ne 0 ] || fail "$harness secondmate relaunch succeeded: $OUT"
  case $OUT in *"$MSG"*) ;; *) fail "$harness secondmate relaunch: expected the safety-hook refusal: $OUT" ;; esac
  case $OUT in *'secondmate on a hooked harness'*) ;; *) fail "$harness secondmate relaunch: the refusal must offer a hooked harness: $OUT" ;; esac
  [ ! -s "$d/fake/literal" ] || fail "$harness secondmate relaunch: the pane was sent a launch command"
  [ "$(cat "$d/home/state/$RL_ID.meta")" = "$before" ] || fail "$harness secondmate relaunch: the task record changed"
done
pass 'a secondmate relaunch onto a hookless harness is refused and leaves the pane and record untouched'

d=$(rl_case claude claude)
rl_run "$d"
case $OUT in *"$MSG"*) fail "a claude secondmate relaunch hit the safety-hook refusal: $OUT" ;; esac
[ "$RC" -eq 0 ] || fail "a claude secondmate relaunch failed: $OUT"
[ -s "$d/fake/literal" ] || fail "a claude secondmate relaunch sent no launch command to the pane"
pass 'a secondmate relaunch onto a hooked harness is not refused by the safety-hook rule'

# A harness switch on relaunch is judged by the new harness, not the recorded one.
d=$(rl_case switch claude)
rl_run "$d" --harness pi
[ "$RC" -ne 0 ] || fail "a relaunch switching a secondmate to pi succeeded: $OUT"
case $OUT in *"$MSG"*) ;; *) fail "switch to pi: expected the safety-hook refusal: $OUT" ;; esac
pass 'a secondmate relaunch switched to a hookless harness is refused'
