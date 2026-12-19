#!/usr/bin/env bash
# Behavior tests for the home-declared spawn gate: bin/fm-spawn.sh runs an executable config/spawn-gate before a
# fresh ship or scout creates anything, and refuses on exit 1 (FLEET-888).
set -u
# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"

TMP_ROOT=$(fm_test_tmproot fm-spawn-spawn-gate)
sp=$TMP_ROOT/home
fm_test_spawn_home "$sp" claude
fakebin=$(fm_test_make_spawn_fakebin "$TMP_ROOT/fake")
real="$sp/projects/real"
wt="$TMP_ROOT/wt"
fm_git_worktree "$real" "$wt" gate-wt
GATE=$sp/config/spawn-gate
GATE_LOG=$TMP_ROOT/gate.log

# install_gate <exit-code>: an executable gate that logs its arguments, prints one line and exits with the code.
install_gate() {
  : > "$GATE_LOG"
  cat > "$GATE" <<SH
#!/usr/bin/env bash
printf '%s\n' "\$*" >> '$GATE_LOG'
echo 'pick-order: refused, older item pending'
exit $1
SH
  chmod +x "$GATE"
}
# spawn <id> [fm-spawn args...]: stdout and stderr in $TMP_ROOT/<id>.out; the return code is fm-spawn's.
spawn() {
  local id=$1
  shift
  fm_test_spawn_brief "$sp" "$id"
  (cd "$sp" && fm_test_run_spawn "$sp" "$wt" "$fakebin" "$id" "$real" "$@") > "$TMP_ROOT/$id.out"
}
SHIP=(--mode no-mistakes --yolo off)

# Named so a reader can find the refusal case: the gate output reaches the operator and nothing is created.
test_gate_exit_1_refuses_ship_and_scout() {
  local rc
  install_gate 1
  rc=0
  spawn gate-ship "${SHIP[@]}" || rc=$?
  [ "$rc" -ne 0 ] || fail "a ship must be refused on gate exit 1: $(cat "$TMP_ROOT/gate-ship.out")"
  assert_grep 'pick-order: refused, older item pending' "$TMP_ROOT/gate-ship.out" 'the refusal prints the gate output'
  assert_grep 'spawn-gate' "$TMP_ROOT/gate-ship.out" 'the refusal names the gate and its override flag'
  [ ! -e "$sp/state/gate-ship.meta" ] || fail 'a refused ship must create nothing'
  grep -qx "gate-ship $real ship" "$GATE_LOG" || fail "the gate gets <task-id> <project-dir> <kind>: $(cat "$GATE_LOG")"
  rc=0
  spawn gate-scout --scout || rc=$?
  [ "$rc" -ne 0 ] || fail "a scout must be refused on gate exit 1: $(cat "$TMP_ROOT/gate-scout.out")"
  assert_grep 'pick-order: refused, older item pending' "$TMP_ROOT/gate-scout.out" 'the scout refusal prints the gate output'
  [ ! -e "$sp/state/gate-scout.meta" ] || fail 'a refused scout must create nothing'
  grep -qx "gate-scout $real scout" "$GATE_LOG" || fail "the gate gets kind scout for a scout: $(cat "$GATE_LOG")"
  pass 'a gate exiting 1 refuses a fresh ship and a fresh scout, prints its output and creates nothing'
}
test_gate_exit_1_refuses_ship_and_scout

test_gate_exit_0_launches() {
  install_gate 0
  spawn gate-ok "${SHIP[@]}" || fail "gate exit 0 must launch: $(cat "$TMP_ROOT/gate-ok.out")"
  assert_grep 'spawned gate-ok' "$TMP_ROOT/gate-ok.out" 'the ship launched'
  [ -s "$GATE_LOG" ] || fail 'the gate must have run'
  pass 'a gate exiting 0 launches'
}
test_gate_exit_0_launches

test_gate_other_exit_warns_and_launches() {
  install_gate 7
  spawn gate-odd "${SHIP[@]}" || fail "any other gate exit must launch: $(cat "$TMP_ROOT/gate-odd.out")"
  assert_grep 'warning: spawn gate' "$TMP_ROOT/gate-odd.out" 'a warning names the gate'
  assert_grep 'spawned gate-odd' "$TMP_ROOT/gate-odd.out" 'the ship launched'
  pass 'a gate exiting with any other code warns and launches'
}
test_gate_other_exit_warns_and_launches

test_override_launches_and_logs_after_success() {
  local rc
  install_gate 1
  printf 'real 2\n' > "$sp/config/project-capacity"
  rc=0
  spawn gate-over "${SHIP[@]}" --spawn-gate-override 'Lee direct ask' || rc=$?
  [ "$rc" = 75 ] && [ ! -e "$sp/state/gate-over.meta" ] || fail "a ship over project capacity must be deferred: $(cat "$TMP_ROOT/gate-over.out")"
  [ ! -e "$sp/data/spawn-gate-overrides.log" ] || fail 'a deferred override spawn must log nothing'
  rm -f "$sp/config/project-capacity"
  spawn gate-over "${SHIP[@]}" --spawn-gate-override 'Lee direct ask' || fail "an override must launch: $(cat "$TMP_ROOT/gate-over.out")"
  [ "$(grep -c . "$sp/data/spawn-gate-overrides.log")" = 1 ] || fail 'the launched override must be logged once'
  grep -q 'gate-over.*Lee direct ask' "$sp/data/spawn-gate-overrides.log" ||
    fail "the log carries the task and reason: $(cat "$sp/data/spawn-gate-overrides.log")"
  pass '--spawn-gate-override launches and logs its reason once, only after a successful launch'
}
test_override_launches_and_logs_after_success

test_relaunch_and_secondmate_never_run_the_gate() {
  local rl out rc smh
  install_gate 1
  rl="$TMP_ROOT/relaunch"
  mkdir -p "$rl/fake"
  fm_test_fake_tmux_relaunch "$rl/fakebin"
  printf 'zsh' > "$rl/fake/command"
  sed -n 's/^window=.*:\(.*\)$/\1/p' "$sp/state/gate-over.meta" > "$rl/fake/windows"
  sed -n 's/^worktree=//p' "$sp/state/gate-over.meta" | tr -d '\n' > "$rl/fake/cwd"
  : > "$rl/fake/literal"
  : > "$rl/fake/keys"
  rc=0
  out=$(cd "$sp" && FM_ROOT_OVERRIDE='' FM_HOME="$sp" HOME="$sp/user-home" CLAUDE_CONFIG_DIR='' \
    FM_STATE_OVERRIDE='' FM_DATA_OVERRIDE='' FM_PROJECTS_OVERRIDE='' FM_CONFIG_OVERRIDE='' \
    FM_SPAWN_NO_GUARD=1 TMUX="fake,1,0" FM_BACKEND=tmux FM_FAKE_DIR="$rl/fake" \
    PATH="$rl/fakebin:$fakebin:$PATH" "$ROOT/bin/fm-spawn.sh" gate-over --relaunch 2>&1) || rc=$?
  [ "$rc" = 0 ] || fail "a relaunch must not be refused by the gate: $out"
  [ ! -s "$GATE_LOG" ] || fail "a relaunch must not run the gate: $(cat "$GATE_LOG")"
  : > "$GATE_LOG"
  smh="$TMP_ROOT/sm-home"
  mkdir -p "$smh/bin" "$smh/data" "$smh/state" "$smh/config" "$smh/projects"
  : > "$smh/AGENTS.md"
  printf 'gate-sm\n' > "$smh/.fm-secondmate-home"
  printf '# Charter\n\nSecondmate charter.\n' > "$smh/data/charter.md"
  git -C "$smh" init -q -b main
  rc=0
  out=$(cd "$sp" && fm_test_run_spawn "$sp" "$smh" "$fakebin" gate-sm "$smh" --secondmate claude) || rc=$?
  case "$out" in *'pick-order: refused'*) fail "a secondmate spawn must not be refused by the gate: $out" ;; esac
  [ ! -s "$GATE_LOG" ] || fail "a secondmate spawn must not run the gate: $(cat "$GATE_LOG")"
  assert_grep 'spawned gate-sm' <(printf '%s\n' "$out") "the secondmate spawn must reach launch (exit $rc)"
  pass 'a relaunch and a --secondmate spawn never run the gate'
}
test_relaunch_and_secondmate_never_run_the_gate

test_no_gate_file_means_no_change() {
  rm -f "$GATE"
  : > "$GATE_LOG"
  spawn gate-none "${SHIP[@]}" || fail "no gate file must launch: $(cat "$TMP_ROOT/gate-none.out")"
  spawn gate-none-scout --scout || fail "no gate file must launch a scout: $(cat "$TMP_ROOT/gate-none-scout.out")"
  case "$(cat "$TMP_ROOT/gate-none.out" "$TMP_ROOT/gate-none-scout.out")" in *'spawn gate'*) fail 'no gate file must print no gate text' ;; esac
  printf '#!/usr/bin/env bash\nexit 1\n' > "$GATE"
  chmod -x "$GATE"
  spawn gate-noexec --scout || fail "a non-executable gate file must be ignored: $(cat "$TMP_ROOT/gate-noexec.out")"
  pass 'no config/spawn-gate (or a non-executable one) means no change'
}
test_no_gate_file_means_no_change
