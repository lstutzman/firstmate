#!/usr/bin/env bash
# tests/fm-spawn-rex-lifecycle.test.sh - fm-spawn on the Rex backend against the
# stateful fake rex CLI (tests/rex-fake-fixture.sh): the new tab's shell must be
# reading input before the worktree command is typed, and a spawn that ends
# before its launch is delivered must close the tab it opened.
set -u

# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"
# shellcheck source=tests/rex-fake-fixture.sh
. "$(dirname "${BASH_SOURCE[0]}")/rex-fake-fixture.sh"

command -v jq >/dev/null 2>&1 || { echo "skip: jq not found (required by the rex adapter)"; exit 0; }

TMP_ROOT=$(fm_test_tmproot fm-spawn-rex-lifecycle)

# make_case <name> <id> -> sets CASE_DIR, HOME_DIR, PROJECT_DIR, FAKEBIN_DIR
make_case() {
  local name=$1 id=$2
  CASE_DIR="$TMP_ROOT/$name"
  HOME_DIR="$CASE_DIR/home"
  PROJECT_DIR="$CASE_DIR/project"
  mkdir -p "$HOME_DIR/data/$id" "$HOME_DIR/projects" "$HOME_DIR/state" "$HOME_DIR/config"
  printf 'codex\n' >"$HOME_DIR/config/crew-harness"
  fm_test_spawn_brief "$HOME_DIR" "$id"
  touch "$HOME_DIR/state/.last-watcher-beat"
  fm_git_init_commit "$PROJECT_DIR"
  FAKEBIN_DIR=$(make_spawn_fakebin "$CASE_DIR/fake")
  mkdir -p "$CASE_DIR/rex/fake/process" "$CASE_DIR/rex/fake/status" "$CASE_DIR/rex/fake/capture" "$CASE_DIR/rex/fake/cursor"
  # shellcheck disable=SC2016 # Expanded by the generated fake at runtime.
  write_rex_fake_cli "$CASE_DIR/rex/bin/rex" 'D="${FM_REX_FAKE_DIR:?}"'
}

run_spawn() {  # <id> [extra env VAR=value...] [-- <pane> <spawn args...>]
  local id=$1
  shift
  (
    unset TERM_PROGRAM REX_SESSION REX_BLOCK REX_SERVER
    export FM_REX_FAKE_DIR="$CASE_DIR/rex/fake" REX_BIN_DIR="$CASE_DIR/rex/bin" \
      FM_BACKEND_REX_BUNDLE_BIN="$CASE_DIR/no-bundle/rex" TMUX=
    while [ $# -gt 0 ] && [ "$1" != -- ]; do
      export "${1?}"
      shift
    done
    if [ $# -gt 0 ]; then
      shift
      cd "$HOME_DIR" && fm_test_run_spawn "$HOME_DIR" "$1" "$FAKEBIN_DIR" "$id" "${@:2}"
    else
      fm_test_run_spawn "$HOME_DIR" "$PROJECT_DIR" "$FAKEBIN_DIR" "$id" "$PROJECT_DIR" --backend rex --scout
    fi
  )
}

rex_state() {  # <jq-filter>
  jq -r "$1" "$CASE_DIR/rex/fake/state.json"
}

# The worktree command is typed only once the shell reads input: with a shell
# that answers echo=true for the first reads, the first `send` follows the last
# of those reads in the call log, and nothing was typed before it.
test_worktree_command_waits_for_the_shell() {
  local id=spawn-rex-ready-a1 out status log first_send last_read
  make_case ready "$id"
  printf '4' >"$CASE_DIR/rex/fake/shell-ready-after"
  : >"$CASE_DIR/rex/fake/send-fail"
  out=$(run_spawn "$id")
  status=$?
  [ "$status" -ne 0 ] || fail "setup: the failing send must end the spawn"$'\n'"$out"
  log="$CASE_DIR/rex/fake/log"
  first_send=$(grep -n '^rex.* send -s' "$log" | head -1 | cut -d: -f1)
  last_read=$(grep -n 'block call -s .* input_mode' "$log" | tail -1 | cut -d: -f1)
  [ -n "$first_send" ] || fail "the spawn never typed the worktree command"$'\n'"$out"
  assert_equals 5 "$(grep -c 'block call -s .* input_mode' "$log")" "the spawn must read input_mode until echo goes off"
  [ "$last_read" -lt "$first_send" ] || fail "the worktree command was typed (log line $first_send) before the shell was reading input (last read at line $last_read)"
  pass "fm-spawn rex: the worktree command is typed after the new tab's shell reads input"
}

# A shell that never reads input is refused before anything is typed, and the
# tab the spawn opened is closed again with its per-home session.
test_unready_shell_refuses_and_closes_the_tab() {
  local id=spawn-rex-stuck-a2 out status
  make_case stuck "$id"
  printf '1000000' >"$CASE_DIR/rex/fake/shell-ready-after"
  out=$(run_spawn "$id" FM_BACKEND_REX_SHELL_READY_SECS=1)
  status=$?
  [ "$status" -ne 0 ] || fail "a shell that never reads input must fail the spawn"$'\n'"$out"
  assert_contains "$out" "did not start reading input within 1s" "the refusal must name the cause"
  [ ! -s "$CASE_DIR/rex/fake/sent" ] || fail "nothing may be typed into a shell that is not reading input"
  assert_equals 0 "$(rex_state '[.sessions[].windows[]] | length')" "the aborted spawn must close its tab"
  [ ! -e "$HOME_DIR/state/$id.meta" ] || fail "an aborted spawn must leave no task record"
  pass "fm-spawn rex: an unready shell fails the spawn before typing and its tab is closed"
}

# Any end before the launch is delivered closes the tab, so a retry does not
# meet a bare shell holding the task's label.
test_aborted_spawn_closes_its_tab() {
  local id=spawn-rex-abort-a3 out status
  make_case abort "$id"
  : >"$CASE_DIR/rex/fake/send-fail"
  out=$(run_spawn "$id")
  status=$?
  [ "$status" -ne 0 ] || fail "setup: the failing send must end the spawn"$'\n'"$out"
  assert_equals 0 "$(rex_state '[.sessions[].windows[]] | length')" "the aborted spawn must close the tab it opened"$'\n'"$out"
  assert_grep 'block close' "$CASE_DIR/rex/fake/log" "the tab must be closed through the block"
  [ ! -e "$HOME_DIR/state/$id.meta" ] || fail "an aborted spawn must leave no task record"
  out=$(run_spawn "$id")
  assert_not_contains "$out" "already exists" "a retry must not meet the first spawn's tab"
  pass "fm-spawn rex: a spawn that ends before its launch closes the tab it opened"
}

# The block's pty child leads the block's session: spawn records it with its
# start identity as the worker's process-family root, which is the boundary
# teardown stops. A child that does not lead a session records nothing.
test_spawn_records_the_blocks_process_root() {
  local id=spawn-rex-root-a4 out status leader identity pool
  make_case root "$id"
  pool="$CASE_DIR/pool"
  git -C "$PROJECT_DIR" worktree add --quiet --detach "$pool" HEAD
  setsid sleep 312 >/dev/null 2>&1 &
  leader=$!
  disown
  printf '{"child":{"pid":%s,"name":"login"},"foreground":{"pid":%s,"name":"zsh","cwd":"%s"},"ancestors":[],"last_exit":null}\n' \
    "$leader" "$leader" "$pool" >"$CASE_DIR/rex/fake/process-default.json"
  out=$(run_spawn "$id")
  status=$?
  identity=$(python3 -I "$ROOT/bin/fm-proc-family.py" capture "$leader") || fail "setup: the leader has no session identity"
  [ -f "$HOME_DIR/state/$id.meta" ] || fail "setup: the spawn left no record (exit $status)"$'\n'"$out"
  assert_grep "proc_root=$leader" "$HOME_DIR/state/$id.meta" "spawn did not record the Rex block's session-leading child"
  assert_grep "proc_root_id=$identity" "$HOME_DIR/state/$id.meta" "spawn did not record the child's start identity"
  kill "$leader" 2>/dev/null || true

  id=spawn-rex-root-a5
  make_case root-none "$id"
  pool="$CASE_DIR/pool"
  git -C "$PROJECT_DIR" worktree add --quiet --detach "$pool" HEAD
  printf '{"child":{"pid":1},"foreground":{"pid":2,"name":"zsh","cwd":"%s"},"ancestors":[],"last_exit":null}\n' \
    "$pool" >"$CASE_DIR/rex/fake/process-default.json"
  out=$(run_spawn "$id")
  [ -f "$HOME_DIR/state/$id.meta" ] || fail "setup: the spawn left no record"$'\n'"$out"
  assert_no_grep 'proc_root' "$HOME_DIR/state/$id.meta" "a child that leads no session must leave no process-family record"
  pass "fm-spawn rex: the block's session-leading child is recorded as the process-family root, and nothing otherwise"
}

# A --secondmate spawn opens its tab in the OTHER home's own Rex session, so
# the abort close must act as that home: the tab closes and the emptied
# per-home session it created is retired with it.
test_aborted_secondmate_spawn_retires_the_other_homes_session() {
  local id=spawn-rex-sm-abort-a6 out status sm
  make_case sm-abort "$id"
  sm="$CASE_DIR/sm-home"
  mkdir -p "$sm/bin" "$sm/data" "$sm/state" "$sm/config" "$sm/projects"
  : >"$sm/AGENTS.md"
  printf '%s\n' "$id" >"$sm/.fm-secondmate-home"
  printf '# Charter\n\nSecondmate charter for sm.\n' >"$sm/data/charter.md"
  printf 'projects/\nstate/\ndata/\nconfig/\n.no-mistakes/\n' >"$sm/.gitignore"
  git -C "$sm" init -q -b main
  : >"$CASE_DIR/rex/fake/send-fail"
  out=$(run_spawn "$id" -- "$sm" "$sm" --backend rex --harness claude --secondmate)
  status=$?
  [ "$status" -ne 0 ] || fail "setup: the failing send must end the secondmate spawn"$'\n'"$out"
  assert_grep 'block close' "$CASE_DIR/rex/fake/log" "setup: the secondmate spawn must have opened and closed a tab"$'\n'"$out"
  assert_equals 0 "$(rex_state '[.sessions[].windows[]] | length')" "the aborted secondmate spawn must close its tab"$'\n'"$out"
  assert_equals 0 "$(rex_state '.sessions | length')" "the aborted secondmate spawn must retire the other home's emptied session"$'\n'"$out"
  [ ! -e "$HOME_DIR/state/$id.meta" ] || fail "an aborted spawn must leave no task record"
  pass "fm-spawn rex: an aborted secondmate spawn closes its tab and retires the other home's session"
}

test_worktree_command_waits_for_the_shell
test_unready_shell_refuses_and_closes_the_tab
test_aborted_spawn_closes_its_tab
test_spawn_records_the_blocks_process_root
test_aborted_secondmate_spawn_retires_the_other_homes_session
