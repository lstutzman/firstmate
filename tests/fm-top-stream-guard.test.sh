#!/usr/bin/env bash
# Behavior tests for the top-stream start guard (bin/fm-top-stream-guard.py) and its fm-spawn.sh wiring.
set -u
# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"
command -v jq >/dev/null 2>&1 || { echo "skip: jq not found"; exit 0; }

GUARD="$ROOT/bin/fm-top-stream-guard.py"
TMP_ROOT=$(fm_test_tmproot fm-top-stream-guard)

DEFAULT_CONFIG='{"top_stream":{"name":"Wolverine","home":"wolverine","id_prefixes":["wv-"],"band_pattern":"Wolverine"}}'
# make_home <name> <backlog-rows> [config-json]: a secondmate home named `wolverine` (the stream's owner).
make_home() {
  local home=$TMP_ROOT/$1
  mkdir -p "$home/state" "$home/data" "$home/projects" "$home/config"
  printf 'wolverine\n' > "$home/.fm-secondmate-home"
  printf '## In flight\n\n## Queued\n%b\n## Done\n' "$2" > "$home/data/backlog.md"
  printf '%s\n' "${3-$DEFAULT_CONFIG}" > "$home/config/fleet-alarm.json"
  printf '%s\n' "$home"
}
READY='- [ ] wv-ready - Top ready (repo: alpha) (kind: ship) (since 2026-12-02)\n'
BAND='- [ ] band-ready - Banded (repo: alpha) (kind: ship) (since 2026-12-02)\n  band: 0: Wolverine\n'
# run <home> <task> [guard args...]: prints the exit status; stdout is in $TMP_ROOT/stdout, stderr in $TMP_ROOT/out.
run() {
  local home=$1 task=$2 rc=0
  shift 2
  FM_HOME="$home" python3 "$GUARD" check "$task" "$home/config" "$@" > "$TMP_ROOT/stdout" 2> "$TMP_ROOT/out" || rc=$?
  printf '%s' "$rc"
}

# Named so the rule 1 row of docs/officers/lee-rules.json can cite it as its refusal_test.
test_refuses_non_top_work_while_a_top_row_waits() {
  local home
  home=$(make_home waiting "$READY")
  [ "$(run "$home" other-task)" = 3 ] || fail "a startable top row must refuse non-top work: $(cat "$TMP_ROOT/out")"
  assert_grep 'wv-ready' "$TMP_ROOT/out" 'the refusal names the waiting row'
  assert_grep 'top-stream-override' "$TMP_ROOT/out" 'the refusal names the override flag'
  [ ! -s "$TMP_ROOT/stdout" ] || fail "a refusal must print no override line: $(cat "$TMP_ROOT/stdout")"
  pass 'refused when a startable top row waits'
}
test_refuses_non_top_work_while_a_top_row_waits
home=$(make_home waiting "$READY")

[ "$(run "$home" wv-next)" = 0 ] || fail "a task in the stream by id must launch: $(cat "$TMP_ROOT/out")"
home_band=$(make_home banded "$READY$BAND")
[ "$(run "$home_band" band-ready)" = 0 ] || fail "a task in the stream by band must launch: $(cat "$TMP_ROOT/out")"
pass 'allowed when the task is in the stream (id prefix or band)'

home_held=$(make_home held '- [ ] wv-held - Held (repo: alpha) (kind: ship) (since 2026-12-02) (hold: waits) (hold-kind: external)\n- [ ] wv-dated - Dated (repo: alpha) (kind: ship) (since 2026-12-02) (hold-until: 2999-01-01)\n- [ ] wv-blocked - Blocked (repo: alpha) (kind: ship) (since 2026-12-02) blocked-by: wv-held - waits\n')
[ "$(run "$home_held" other-task)" = 0 ] || fail "held, date-gated and blocked top rows must not refuse: $(cat "$TMP_ROOT/out")"
pass 'allowed when the top rows are held, date-gated or blocked'

for class in security cve restack red-gate-fix returned-pr-fix review lee-explicit production-outage; do
  [ "$(run "$home" other-task --drain-class "$class")" = 0 ] || fail "drain class $class must be exempt: $(cat "$TMP_ROOT/out")"
done
[ "$(run "$home" other-task --drain-class not-a-class)" = 3 ] || fail 'an unknown drain class must not exempt'
for class in sdlc-fix brittle-test gate-speed; do
  [ "$(run "$home" other-task --drain-class "$class")" = 3 ] || fail "drain class $class must not skip the guard: $(cat "$TMP_ROOT/out")"
done
pass 'each declared PR-drain exemption class is exempt, and sdlc-fix, brittle-test and gate-speed are not'

[ "$(run "$home" other-task --override '')" = 3 ] || fail 'an empty reason is not an override'
[ "$(run "$home" other-task --override 'Lee asked for it in chat')" = 0 ] || fail "an override with a reason must launch: $(cat "$TMP_ROOT/out")"
[ "$(wc -l < "$TMP_ROOT/stdout")" = 1 ] || fail 'one override prints one log line'
IFS=$'\t' read -r stamp task reason rows < "$TMP_ROOT/stdout"
[[ "$stamp" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$ ]] && [ "$task" = other-task ] && [ "$reason" = 'Lee asked for it in chat' ] && [ "$rows" = wv-ready ] ||
  fail "override log line must carry time, task, reason and the waiting row: $(cat "$TMP_ROOT/stdout")"
[ ! -e "$home/data/top-stream-overrides.log" ] || fail 'the guard itself must not write the override log'
pass 'an override with a reason launches and prints time, task, reason and the waiting row'

none=$(make_home noconfig "$READY" '')
rm -f "$none/config/fleet-alarm.json"
[ "$(run "$none" other-task)" = 0 ] || fail 'no top_stream config must never refuse'
off=$(make_home nostream "$READY" '{"seven_day":0.9}')
[ "$(run "$off" other-task)" = 0 ] || fail 'a config without top_stream must never refuse'
pass 'no top_stream config means no refusal'

printf 'someone-else\n' > "$home/.fm-secondmate-home"
[ "$(run "$home" other-task)" = 0 ] || fail 'a home that does not own the stream is never refused'
rm -f "$home/.fm-secondmate-home"
[ "$(run "$home" other-task)" = 0 ] || fail 'a main home with no marker is never refused'
pass 'a home that is not the owning home is never refused'

printf '{not json\n' > "$home/config/fleet-alarm.json"
printf 'wolverine\n' > "$home/.fm-secondmate-home"
[ "$(run "$home" other-task)" = 0 ] || fail 'an unreadable config launches'
assert_grep 'warning: top-stream start guard' "$TMP_ROOT/out" 'an unreadable config warns'
pass 'an unreadable config warns and launches'

# fm-spawn wiring: refused with nothing created; scouts and the override launch.
sp=$(make_home spawn "$READY- [ ] guard-scout - Scout (repo: real) (kind: scout) (since 2026-12-02)\n- [ ] guard-override - Override (repo: real) (kind: ship) (since 2026-12-02)\n- [ ] guard-refused - Refused (repo: real) (kind: ship) (since 2026-12-02)\n- [ ] guard-restack - Restack (repo: real) (kind: ship) (since 2026-12-02)\n- [ ] guard-unproven - Unproven (repo: real) (kind: ship) (since 2026-12-02)\n- [ ] guard-sdlc - Sdlc (repo: real) (kind: ship) (since 2026-12-02)\n")
fakebin=$(fm_test_make_spawn_fakebin "$TMP_ROOT/fake")
fm_test_spawn_home "$sp" claude
fm_git_init_commit "$TMP_ROOT/spawn-repo"
real="$sp/projects/real"
wt="$TMP_ROOT/wt"
fm_git_worktree "$real" "$wt" top-guard
# spawn <id> [brief-line] [fm-spawn args...]: an empty brief line adds nothing to the brief.
spawn() {
  local id=$1 line=$2
  shift 2
  fm_test_spawn_brief "$sp" "$id"
  [ -z "$line" ] || printf '%s\n' "$line" >> "$sp/data/$id/brief.md"
  (cd "$sp" && fm_test_run_spawn "$sp" "$wt" "$fakebin" "$id" "$real" "$@") > "$TMP_ROOT/$id.out"
}
rc=0
spawn guard-refused '' --mode no-mistakes --yolo off || rc=$?
[ "$rc" -ne 0 ] || fail "spawn must be refused: $(cat "$TMP_ROOT/guard-refused.out")"
assert_grep 'top stream Wolverine' "$TMP_ROOT/guard-refused.out" 'spawn refusal text'
[ ! -e "$sp/state/guard-refused.meta" ] || fail 'a refused spawn must create nothing'
pass 'fm-spawn refuses a non-top ship with nothing created'
rc=0
spawn guard-sdlc 'PR drain: sdlc-fix' --mode no-mistakes --yolo off || rc=$?
[ "$rc" -ne 0 ] && [ ! -e "$sp/state/guard-sdlc.meta" ] || fail "an sdlc-fix ship must be refused: $(cat "$TMP_ROOT/guard-sdlc.out")"
rc=0
spawn guard-unproven 'PR drain: security' --mode no-mistakes --yolo off || rc=$?
[ "$rc" -ne 0 ] && [ ! -e "$sp/state/guard-unproven.meta" ] || fail "a security ship with no qualifying Linear item must be refused: $(cat "$TMP_ROOT/guard-unproven.out")"
assert_grep 'top stream Wolverine' "$TMP_ROOT/guard-unproven.out" 'unproven security refusal text'
pass 'fm-spawn refuses an sdlc-fix ship and a security ship with no qualifying item'
spawn guard-restack 'PR drain: restack' --mode no-mistakes --yolo off || fail "a declared landing class must launch: $(cat "$TMP_ROOT/guard-restack.out")"
assert_grep 'spawned guard-restack' "$TMP_ROOT/guard-restack.out" 'restack ship launched'
pass 'fm-spawn passes a declared landing class to the guard, which launches it'
spawn guard-scout '' --scout || fail "a scout must not be refused: $(cat "$TMP_ROOT/guard-scout.out")"
pass 'fm-spawn never refuses a scout'
printf 'real 2\n' > "$sp/config/project-capacity"
rc=0
spawn guard-override '' --mode no-mistakes --yolo off --top-stream-override 'Lee direct ask' || rc=$?
[ "$rc" = 75 ] && [ ! -e "$sp/state/guard-override.meta" ] || fail "a ship over project capacity must be deferred: $(cat "$TMP_ROOT/guard-override.out")"
assert_grep 'deferred: project real admits 2' "$TMP_ROOT/guard-override.out" 'capacity deferral text'
[ ! -e "$sp/data/top-stream-overrides.log" ] || fail "a deferred override spawn must log nothing: $(cat "$sp/data/top-stream-overrides.log")"
rm -f "$sp/config/project-capacity"
pass 'fm-spawn logs no override for a spawn deferred after the guard'
spawn guard-override '' --mode no-mistakes --yolo off --top-stream-override 'Lee direct ask' ||
  fail "an override must launch: $(cat "$TMP_ROOT/guard-override.out")"
[ "$(grep -c . "$sp/data/top-stream-overrides.log")" = 1 ] || fail 'the launched override must be logged once'
grep -q "guard-override.*Lee direct ask.*wv-ready" "$sp/data/top-stream-overrides.log" ||
  fail "the launched override must be logged: $(cat "$sp/data/top-stream-overrides.log")"
pass 'fm-spawn launches with --top-stream-override and logs it once'

rl="$TMP_ROOT/relaunch"
mkdir -p "$rl/fake"
fm_test_fake_tmux_relaunch "$rl/fakebin"
printf 'zsh' > "$rl/fake/command"
sed -n 's/^window=.*:\(.*\)$/\1/p' "$sp/state/guard-override.meta" > "$rl/fake/windows"
sed -n 's/^worktree=//p' "$sp/state/guard-override.meta" | tr -d '\n' > "$rl/fake/cwd"
: > "$rl/fake/literal"
: > "$rl/fake/keys"
rc=0
out=$(cd "$sp" && FM_ROOT_OVERRIDE='' FM_HOME="$sp" HOME="$sp/user-home" CLAUDE_CONFIG_DIR='' \
  FM_STATE_OVERRIDE='' FM_DATA_OVERRIDE='' FM_PROJECTS_OVERRIDE='' FM_CONFIG_OVERRIDE='' \
  FM_SPAWN_NO_GUARD=1 TMUX="fake,1,0" FM_BACKEND=tmux FM_FAKE_DIR="$rl/fake" \
  PATH="$rl/fakebin:$fakebin:$PATH" "$ROOT/bin/fm-spawn.sh" guard-override --relaunch 2>&1) || rc=$?
[ "$rc" = 0 ] || fail "a relaunch must not be refused while a top row waits: $out"
case "$out" in *'spawned guard-override'*) : ;; *) fail "the relaunch did not launch: $out" ;; esac
[ "$(grep -c . "$sp/data/top-stream-overrides.log")" = 1 ] || fail 'a relaunch must not log another override'
pass 'fm-spawn never refuses a relaunch'
