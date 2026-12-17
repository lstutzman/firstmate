#!/usr/bin/env bash
# A codex ship or scout spawn asks Codex for its hook inventory before anything
# is created (bin/fm-codex-hook-inventory.sh owns the exchange and verdict;
# bin/fm-spawn.sh's launch template owns why). Every enabled hook trusted: the
# worker launches with its hooks on. A ship refuses on an untrusted or modified
# hook, a project hooks file Codex does not list, or an unreadable inventory,
# and so does a scout; a refusal leaves no record or launch behind. The codex on PATH is the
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
assert_no_grep 'trust the project folder' "$TMP_ROOT/ship-untrusted.out" 'a refusal without a project-untrusted line must keep only the /hooks remedy'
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

for inv in untrusted silent; do
  id=scout-$inv
  [ "$inv" = silent ] || inv=$untrusted
  spawn "$id" "$inv" --scout
  [ "$rc" -ne 0 ] || fail "a codex scout without a trusted inventory spawned: $(cat "$TMP_ROOT/$id.out")"
  assert_grep 'spawn refused: codex scout' "$TMP_ROOT/$id.out" "$id: expected the scout to be refused"
  [ ! -s "$TMP_ROOT/$id.launch" ] || fail "a refused codex scout ($id) still sent a launch"
  [ ! -e "$home/state/$id.meta" ] || fail "a refused codex scout ($id) wrote a task record"
done
assert_grep '/p/.codex/hooks.json:stop:0:0 untrusted' "$TMP_ROOT/scout-untrusted.out" 'the scout refusal must name the untrusted hook'
assert_grep 'inventory unreadable' "$TMP_ROOT/scout-silent.out" 'the scout refusal must give the read failure'
spawn scout-trusted "$trusted" --scout
[ "$rc" -eq 0 ] || fail "a trusted codex scout was refused: $(cat "$TMP_ROOT/scout-trusted.out")"
launch=$(fm_test_launch_unframe "$(cat "$TMP_ROOT/scout-trusted.launch")")
assert_contains "$launch" 'codex ' 'the trusted scout sent no codex launch'
assert_not_contains "$launch" '--disable hooks' 'a fully trusted codex scout must launch guarded'
pass 'a codex scout refuses like a ship without a trusted inventory, and launches with hooks on with one'

# Codex lists no project hooks for a folder its CODEX_HOME has not trusted, so
# a project .codex/hooks.json with no project-source hook in the reply refuses.
mkdir -p "$proj/.codex"
printf '%s\n' '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"true"}]}]}}' > "$proj/.codex/hooks.json"
spawn ship-project-hidden "$trusted" --mode no-mistakes --yolo off
[ "$rc" -ne 0 ] || fail "a codex ship whose project hooks Codex did not list spawned: $(cat "$TMP_ROOT/ship-project-hidden.out")"
assert_grep "$proj_real/.codex/hooks.json project-untrusted" "$TMP_ROOT/ship-project-hidden.out" 'the refusal must name the unlisted project hooks file'
assert_grep 'trust the project folder in that CODEX_HOME' "$TMP_ROOT/ship-project-hidden.out" 'a project-untrusted refusal must name trusting the project folder as the remedy'
[ ! -s "$TMP_ROOT/ship-project-hidden.launch" ] || fail 'a codex ship with unlisted project hooks still sent a launch'
[ ! -e "$home/state/ship-project-hidden.meta" ] || fail 'a codex ship with unlisted project hooks wrote a task record'
project_listed=$(hooks_file project-listed '[
 {"key":"/u/.codex/hooks.json:post_tool_use:3:0","source":"user","enabled":true,"trustStatus":"trusted"},
 {"key":"'"$proj_real"'/.codex/hooks.json:stop:0:0","source":"project","enabled":true,"trustStatus":"trusted"}]')
spawn ship-project-listed "$project_listed" --mode no-mistakes --yolo off
[ "$rc" -eq 0 ] || fail "a codex ship whose trusted project hooks Codex listed was refused: $(cat "$TMP_ROOT/ship-project-listed.out")"
launch=$(fm_test_launch_unframe "$(cat "$TMP_ROOT/ship-project-listed.launch")")
assert_not_contains "$launch" '--disable hooks' 'a codex ship with listed, trusted project hooks must launch with hooks on'
printf '%s\n' '{"hooks":{}}' > "$proj/.codex/hooks.json"
spawn ship-project-empty "$trusted" --mode no-mistakes --yolo off
[ "$rc" -eq 0 ] || fail "a codex ship whose project hooks file declares no hooks was refused: $(cat "$TMP_ROOT/ship-project-empty.out")"
launch=$(fm_test_launch_unframe "$(cat "$TMP_ROOT/ship-project-empty.launch")")
assert_not_contains "$launch" '--disable hooks' 'a codex ship with an empty project hooks file must launch with hooks on'
trash_dir="$TMP_ROOT/removed-project-hooks"
mkdir -p "$trash_dir"
mv "$proj/.codex" "$trash_dir/"
pass 'a project hooks file Codex does not list refuses a codex ship; listed and trusted, or declaring no hooks, it launches with hooks on'

# A recorded codex ship whose agent exited, relaunched against an untrusted
# inventory, is refused with its pane unlaunched and its task record
# byte-identical. The relaunch tmux fake models the agent-free pane.
rl="$TMP_ROOT/relaunch"
rl_id=ship-relaunch
mkdir -p "$rl/fake" "$rl/user-home"
fm_test_spawn_home "$rl/home" codex
fm_test_fake_tmux_relaunch "$rl/fakebin"
fm_fake_exit0 "$rl/fakebin" treehouse
fm_test_fake_codex_hook_inventory "$rl/fakebin"
fm_test_spawn_brief "$rl/home" "$rl_id"
: > "$rl/fake/literal"
: > "$rl/fake/keys"
printf 'zsh' > "$rl/fake/command"
printf '%s\n' "fm-$rl_id" > "$rl/fake/windows"
printf '%s' "$wt" > "$rl/fake/cwd"
{
  echo "window=fmses:fm-$rl_id"
  echo "endpoint_task_id=$rl_id"
  echo "worktree=$wt"
  echo "project=$proj_real"
  echo "harness=codex"
  echo "kind=ship"
  echo "mode=no-mistakes"
  echo "yolo=off"
  echo "model=default"
  echo "effort=default"
} > "$rl/home/state/$rl_id.meta"
cp "$rl/home/state/$rl_id.meta" "$rl/meta.before"
rc=0
env PATH="$rl/fakebin:$PATH" FM_HOME="$rl/home" FM_FAKE_DIR="$rl/fake" \
  HOME="$rl/user-home" CLAUDE_CONFIG_DIR='' FM_SPAWN_NO_GUARD=1 TMUX=fake,1,0 \
  FM_ROOT_OVERRIDE='' FM_STATE_OVERRIDE="$rl/home/state" FM_DATA_OVERRIDE="$rl/home/data" \
  FM_PROJECTS_OVERRIDE="$rl/home/projects" FM_CONFIG_OVERRIDE="$rl/home/config" \
  FM_FAKE_CODEX_HOOKS="$untrusted" \
  "$ROOT/bin/fm-spawn.sh" "$rl_id" --relaunch > "$rl/out" 2>&1 || rc=$?
[ "$rc" -ne 0 ] || fail "a codex ship relaunch with an untrusted hook went ahead: $(cat "$rl/out")"
assert_grep 'spawn refused: codex ship' "$rl/out" "the relaunch must reach the hook-trust refusal: $(cat "$rl/out")"
assert_grep 'was not relaunched and its task record is unchanged' "$rl/out" 'the relaunch refusal must say the record is unchanged'
assert_no_grep 'stays queued' "$rl/out" 'a relaunch refusal must not claim a queued backlog item'
[ ! -s "$rl/fake/literal" ] || fail 'a refused codex relaunch still sent a launch to the pane'
cmp -s "$rl/meta.before" "$rl/home/state/$rl_id.meta" || fail 'a refused codex relaunch changed the task record'
pass 'a codex ship relaunch with an untrusted hook is refused with its task record unchanged'

# tests/fm-worker-account.test.sh proves the inventory is read under a declared
# Codex account's own CODEX_HOME.
