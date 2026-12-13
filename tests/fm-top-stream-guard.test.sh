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
# run <home> <task> [guard args...]: prints the exit status; the guard's output is in $TMP_ROOT/out.
run() {
  local home=$1 task=$2 rc=0
  shift 2
  FM_HOME="$home" FM_DATA_OVERRIDE="$home/data" python3 "$GUARD" check "$task" "$home/config" "$@" > "$TMP_ROOT/out" 2>&1 || rc=$?
  printf '%s' "$rc"
}

home=$(make_home waiting "$READY")
[ "$(run "$home" other-task)" = 3 ] || fail "a startable top row must refuse non-top work: $(cat "$TMP_ROOT/out")"
assert_grep 'wv-ready' "$TMP_ROOT/out" 'the refusal names the waiting row'
assert_grep 'top-stream-override' "$TMP_ROOT/out" 'the refusal names the override flag'
[ ! -e "$home/data/top-stream-overrides.log" ] || fail 'a refusal must not write the override log'
pass 'refused when a startable top row waits'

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
pass 'each declared PR-drain exemption class is exempt'

[ "$(run "$home" other-task --override '')" = 3 ] || fail 'an empty reason is not an override'
[ "$(run "$home" other-task --override 'Lee asked for it in chat')" = 0 ] || fail "an override with a reason must launch: $(cat "$TMP_ROOT/out")"
[ "$(wc -l < "$home/data/top-stream-overrides.log")" = 1 ] || fail 'one override writes one log line'
IFS=$'\t' read -r stamp task reason rows < "$home/data/top-stream-overrides.log"
[[ "$stamp" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$ ]] && [ "$task" = other-task ] && [ "$reason" = 'Lee asked for it in chat' ] && [ "$rows" = wv-ready ] ||
  fail "override log line must carry time, task, reason and the waiting row: $(cat "$home/data/top-stream-overrides.log")"
pass 'an override with a reason launches and logs time, task, reason and the waiting row'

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
sp=$(make_home spawn "$READY- [ ] guard-scout - Scout (repo: real) (kind: scout) (since 2026-12-02)\n- [ ] guard-override - Override (repo: real) (kind: ship) (since 2026-12-02)\n- [ ] guard-refused - Refused (repo: real) (kind: ship) (since 2026-12-02)\n")
fakebin=$(fm_test_make_spawn_fakebin "$TMP_ROOT/fake")
fm_test_spawn_home "$sp" claude
fm_git_init_commit "$TMP_ROOT/spawn-repo"
real="$sp/projects/real"
wt="$TMP_ROOT/wt"
fm_git_worktree "$real" "$wt" top-guard
spawn() {
  local id=$1
  shift
  fm_test_spawn_brief "$sp" "$id"
  (cd "$sp" && fm_test_run_spawn "$sp" "$wt" "$fakebin" "$id" "$real" "$@") > "$TMP_ROOT/$id.out"
}
rc=0
spawn guard-refused --mode no-mistakes --yolo off || rc=$?
[ "$rc" -ne 0 ] || fail "spawn must be refused: $(cat "$TMP_ROOT/guard-refused.out")"
assert_grep 'top stream Wolverine' "$TMP_ROOT/guard-refused.out" 'spawn refusal text'
[ ! -e "$sp/state/guard-refused.meta" ] || fail 'a refused spawn must create nothing'
pass 'fm-spawn refuses a non-top ship with nothing created'
spawn guard-scout --scout || fail "a scout must not be refused: $(cat "$TMP_ROOT/guard-scout.out")"
pass 'fm-spawn never refuses a scout'
spawn guard-override --mode no-mistakes --yolo off --top-stream-override 'Lee direct ask' ||
  fail "an override must launch: $(cat "$TMP_ROOT/guard-override.out")"
grep -q "guard-override.*Lee direct ask.*wv-ready" "$sp/data/top-stream-overrides.log" || fail 'the spawn override must be logged'
pass 'fm-spawn launches with --top-stream-override and logs it'
