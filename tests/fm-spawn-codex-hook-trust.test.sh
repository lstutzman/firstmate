#!/usr/bin/env bash
# A codex ship or scout spawn asks Codex for its hook inventory before anything
# is created (bin/fm-codex-hook-inventory.sh owns the exchange and verdict;
# bin/fm-spawn.sh's launch template owns why). Every enabled hook trusted: the
# worker launches with its hooks on. A ship refuses on an untrusted or modified
# hook, or on an unreadable inventory, and leaves no record or launch behind; a
# scout falls back to the hook-disabled launch. The codex on PATH is the
# hooks/list stub tests/fixtures.sh installs, so no installed Codex is reached.
set -u
# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"
# Drive the real hook-inventory helper against the fixture codex stub.
unset FM_CODEX_HOOK_INVENTORY

TMP_ROOT=$(fm_test_tmproot fm-spawn-codex-hook-trust)
home="$TMP_ROOT/home"
fakebin=$(fm_test_make_spawn_fakebin "$TMP_ROOT/fake")
fm_test_spawn_home "$home" codex
proj="$TMP_ROOT/project"
wt="$TMP_ROOT/wt"
fm_git_worktree "$proj" "$wt" codex-hook-trust
codexlog="$TMP_ROOT/codex.log"

# hooks_file <name> <json-array>: writes one stub inventory; echoes its path.
hooks_file() {
  printf '%s\n' "$2" > "$TMP_ROOT/$1.json"
  printf '%s\n' "$TMP_ROOT/$1.json"
}

# spawn <id> <inventory: '' | silent | file> [extra fm-spawn args]
# Output in $TMP_ROOT/<id>.out, launch in $TMP_ROOT/<id>.launch, exit code in $rc.
spawn() {
  local id=$1 inventory=$2
  shift 2
  fm_test_spawn_brief "$home" "$id"
  : > "$TMP_ROOT/$id.launch"
  : > "$codexlog"
  rc=0
  FM_FAKE_LAUNCH_LOG="$TMP_ROOT/$id.launch" FM_FAKE_CODEX_HOOKS="$inventory" FM_FAKE_CODEX_LOG="$codexlog" \
    fm_test_run_spawn "$home" "$wt" "$fakebin" "$id" "$proj" --harness codex "$@" > "$TMP_ROOT/$id.out" || rc=$?
}

trusted=$(hooks_file trusted '[
 {"key":"/u/.codex/hooks.json:post_tool_use:3:0","enabled":true,"trustStatus":"trusted"},
 {"key":"/u/.codex/hooks.json:pre_tool_use:1:0","enabled":true,"trustStatus":"trusted"},
 {"key":"managed:pre_tool_use:0:0","enabled":true,"trustStatus":"managed"},
 {"key":"plugin@x:hooks/hooks.json:stop:0:0","enabled":false,"trustStatus":"modified"}]')
untrusted=$(hooks_file untrusted '[
 {"key":"/u/.codex/hooks.json:post_tool_use:3:0","enabled":true,"trustStatus":"trusted"},
 {"key":"plugin@x:hooks/hooks.json:post_tool_use:2:0","enabled":true,"trustStatus":"modified"},
 {"key":"/p/.codex/hooks.json:stop:0:0","enabled":true,"trustStatus":"untrusted"}]')

spawn ship-trusted "$trusted" --mode no-mistakes --yolo off
[ "$rc" -eq 0 ] || fail "a codex ship with every enabled hook trusted was refused: $(cat "$TMP_ROOT/ship-trusted.out")"
launch=$(fm_test_launch_unframe "$(cat "$TMP_ROOT/ship-trusted.launch")")
assert_contains "$launch" 'codex ' 'the trusted ship sent no codex launch'
assert_not_contains "$launch" '--disable hooks' 'a fully trusted codex ship must launch with its hooks on'
assert_not_contains "$launch" '--dangerously-bypass-hook-trust' 'a codex ship must never run untrusted hooks'
assert_contains "$launch" 'notify=' 'the codex ship lost its turn-end notify program'
proj_real=$(cd "$proj" && pwd)
assert_grep "cwd=$proj_real " "$codexlog" 'the inventory must be read in the project the worker launches from'
assert_grep "\"cwds\": [\"$proj_real\"]" "$codexlog" "the hooks/list request must name the project directory: $(cat "$codexlog")"
pass 'a codex ship whose enabled hooks are all trusted or managed launches with hooks on, ignoring a disabled modified hook'

spawn ship-untrusted "$untrusted" --mode no-mistakes --yolo off
[ "$rc" -ne 0 ] || fail "a codex ship with an untrusted hook spawned: $(cat "$TMP_ROOT/ship-untrusted.out")"
assert_grep 'spawn refused' "$TMP_ROOT/ship-untrusted.out" 'untrusted: expected a refusal'
assert_grep 'plugin@x:hooks/hooks.json:post_tool_use:2:0 modified' "$TMP_ROOT/ship-untrusted.out" 'the refusal must name the modified hook'
assert_grep '/p/.codex/hooks.json:stop:0:0 untrusted' "$TMP_ROOT/ship-untrusted.out" 'the refusal must name the untrusted hook'
assert_grep 'stays queued' "$TMP_ROOT/ship-untrusted.out" 'the refusal must say the item stays queued'
[ ! -s "$TMP_ROOT/ship-untrusted.launch" ] || fail 'a refused codex ship still sent a launch'
[ ! -e "$home/state/ship-untrusted.meta" ] || fail 'a refused codex ship wrote a task record'
pass 'a codex ship with an untrusted or modified enabled hook is refused by name with nothing launched or recorded'

spawn ship-unreadable silent --mode no-mistakes --yolo off
[ "$rc" -ne 0 ] || fail "a codex ship with an unreadable inventory spawned: $(cat "$TMP_ROOT/ship-unreadable.out")"
assert_grep 'inventory unreadable' "$TMP_ROOT/ship-unreadable.out" 'unreadable: the refusal must give the read failure'
[ ! -s "$TMP_ROOT/ship-unreadable.launch" ] || fail 'a codex ship with an unreadable inventory still sent a launch'
[ ! -e "$home/state/ship-unreadable.meta" ] || fail 'a codex ship with an unreadable inventory wrote a task record'
# Recovery: the same task, dispatched again once the inventory reads trusted,
# launches normally; the refusal left nothing behind that blocks it.
spawn ship-unreadable "$trusted" --mode no-mistakes --yolo off
[ "$rc" -eq 0 ] || fail "the refused task did not launch once its inventory read trusted: $(cat "$TMP_ROOT/ship-unreadable.out")"
[ -e "$home/state/ship-unreadable.meta" ] || fail 'the recovered codex ship wrote no task record'
pass 'an unreadable inventory refuses a codex ship, and the same task launches once the inventory reads trusted'

spawn scout-untrusted "$untrusted" --scout
[ "$rc" -eq 0 ] || fail "a codex scout with an untrusted hook was refused: $(cat "$TMP_ROOT/scout-untrusted.out")"
launch=$(fm_test_launch_unframe "$(cat "$TMP_ROOT/scout-untrusted.launch")")
assert_contains "$launch" '--disable hooks' 'an untrusted-inventory codex scout must fall back to the hook-disabled launch'
assert_grep 'launches with hooks disabled' "$TMP_ROOT/scout-untrusted.out" 'the scout fallback must be reported'
spawn scout-unreadable silent --scout
[ "$rc" -eq 0 ] || fail "a codex scout with an unreadable inventory was refused: $(cat "$TMP_ROOT/scout-unreadable.out")"
launch=$(fm_test_launch_unframe "$(cat "$TMP_ROOT/scout-unreadable.launch")")
assert_contains "$launch" '--disable hooks' 'an unreadable-inventory codex scout must fall back to the hook-disabled launch'
spawn scout-trusted "$trusted" --scout
[ "$rc" -eq 0 ] || fail "a trusted codex scout was refused: $(cat "$TMP_ROOT/scout-trusted.out")"
launch=$(fm_test_launch_unframe "$(cat "$TMP_ROOT/scout-trusted.launch")")
assert_not_contains "$launch" '--disable hooks' 'a fully trusted codex scout must launch guarded'
pass 'a codex scout still launches: hook-disabled without a trusted inventory, guarded with one'

# tests/fm-worker-account.test.sh proves the inventory is read under a declared
# Codex account's own CODEX_HOME.
