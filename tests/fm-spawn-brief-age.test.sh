#!/usr/bin/env bash
# A fresh ship spawn refuses a brief whose `Dispatched:` stamp is older than 30 minutes (FLEET-793):
# bin/fm-brief.sh refuses an existing brief, so a brief this old was written for an earlier dispatch.
# --reuse-brief skips only that check; --relaunch never runs it.
set -eu
# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"
# The shared seam switches the check off for suites with hand-written briefs; this suite drives it.
unset FM_TEST_BRIEF_AGE
TMP_ROOT=$(fm_test_tmproot fm-spawn-brief-age)
home="$TMP_ROOT/home"
proj="$TMP_ROOT/project"
wt="$TMP_ROOT/wt"
fakebin=$(fm_test_make_spawn_fakebin "$TMP_ROOT/fake")
fm_test_spawn_home "$home" claude
fm_git_worktree "$proj" "$wt" age-test

# stamp_at <seconds-from-now>: a UTC ISO stamp, GNU or BSD date.
stamp_at() {
  local epoch=$(($(date +%s) + $1))
  date -u -d "@$epoch" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -r "$epoch" +%Y-%m-%dT%H:%M:%SZ
}

# write_brief <id> [<stamp>]: a filled brief; no stamp argument writes no Dispatched line.
write_brief() {
  fm_test_spawn_brief "$home" "$1"
  [ -z "${2-}" ] || printf '\n# Setup\nDispatched: %s\n' "$2" >> "$home/data/$1/brief.md"
}

spawn() {  # <id> [extra args]; prints output, returns the spawn status
  local id=$1
  shift
  fm_test_run_spawn "$home" "$wt" "$fakebin" "$id" "$proj" --mode no-mistakes --yolo off "$@"
}

expect_stale() {  # <label> <id> <minutes> [extra args]
  local label=$1 id=$2 minutes=$3 out status=0
  shift 3
  cp "$home/data/$id/brief.md" "$TMP_ROOT/$id.before"
  out=$(spawn "$id" "$@") || status=$?
  [ "$status" -ne 0 ] || fail "$label: a stale brief spawned"
  assert_contains "$out" "brief for $id was written $minutes minutes ago; scaffold a new task id, or pass --reuse-brief for a deliberate respawn" "$label: wrong refusal"
  # Would fail if a stale (or missing) stamp were read as fresh: the spawn would have written its record.
  assert_absent "$home/state/$id.meta" "$label: the refused spawn wrote task metadata"
  cmp -s "$TMP_ROOT/$id.before" "$home/data/$id/brief.md" || fail "$label: the refused spawn changed the brief"
}

write_brief age-fresh "$(stamp_at 0)"
spawn age-fresh >/dev/null || fail "a fresh brief did not spawn"
[ -e "$home/state/age-fresh.meta" ] || fail "the fresh spawn wrote no task record"
pass "a fresh brief spawns"

write_brief age-29 "$(stamp_at -1740)"
spawn age-29 >/dev/null || fail "a 29-minute brief did not spawn"
pass "a 29-minute-old brief spawns"

write_brief age-future "$(stamp_at 3600)"
spawn age-future >/dev/null || fail "a future-stamped brief did not spawn"
pass "a future stamp counts as fresh"

write_brief age-31 "$(stamp_at -1860)"
expect_stale "31-minute brief" age-31 31
pass "a 31-minute-old brief is refused with the scaffold-or-reuse message"

spawn age-31 --reuse-brief >/dev/null || fail "--reuse-brief did not spawn the stale brief"
[ -e "$home/state/age-31.meta" ] || fail "--reuse-brief wrote no task record"
pass "--reuse-brief spawns the stale brief"

write_brief age-none
cp "$home/data/age-none/brief.md" "$TMP_ROOT/age-none.before"
status=0
out=$(spawn age-none) || status=$?
[ "$status" -ne 0 ] || fail "a brief with no stamp spawned"
assert_contains "$out" "no parseable 'Dispatched:" "missing-stamp refusal not named"
assert_absent "$home/state/age-none.meta" "the unstamped refusal wrote task metadata"
cmp -s "$TMP_ROOT/age-none.before" "$home/data/age-none/brief.md" || fail "the unstamped refusal changed the brief"
spawn age-none --reuse-brief >/dev/null || fail "--reuse-brief did not spawn the unstamped brief"
pass "a brief with no parseable stamp is refused, and --reuse-brief spawns it"

# A relaunch re-renders its own stored brief on purpose: the stamp is never read. The task record below is what
# bin/fm-spawn.sh --relaunch reuses; the replacement may fail later on the fake pane, so the stamp refusals are
# asserted absent, and the fixture is checked to have got past the relaunch's own argument checks.
write_brief age-relaunch "$(stamp_at -7200)"
rl="$TMP_ROOT/relaunch"
mkdir -p "$rl/fake" "$rl/user-home"
fm_test_fake_tmux_relaunch "$rl/fakebin"
: > "$rl/fake/literal"
: > "$rl/fake/keys"
printf 'bash' > "$rl/fake/command"
printf '%s\n' "fm-age-relaunch" > "$rl/fake/windows"
printf '%s' "$wt" > "$rl/fake/cwd"
cat > "$home/state/age-relaunch.meta" <<META
window=fmses:fm-age-relaunch
endpoint_task_id=age-relaunch
worktree=$wt
project=$proj
harness=claude
kind=ship
mode=no-mistakes
yolo=off
tasktmp=$rl/tasktmp
model=default
effort=default
META
status=0
out=$(env PATH="$rl/fakebin:$PATH" FM_HOME="$home" FM_FAKE_DIR="$rl/fake" HOME="$rl/user-home" CLAUDE_CONFIG_DIR='' \
  FM_SPAWN_NO_GUARD=1 "$ROOT/bin/fm-spawn.sh" age-relaunch --relaunch 2>&1) || status=$?
# The relaunch must have reached the launch (the fake pane records it), so brief validation ran and passed.
[ -s "$rl/fake/launch" ] || fail "the relaunch fixture never reached the launch: $out"
assert_not_contains "$out" "minutes ago; scaffold a new task id" "a relaunch read the brief stamp"
assert_not_contains "$out" "no parseable 'Dispatched:" "a relaunch read the brief stamp"
pass "a relaunch of an old brief still launches"

# A batch re-execs each id=repo pair; --reuse-brief must ride along or the batch refuses what the flag allows.
write_brief age-batch "$(stamp_at -7200)"
out=$(fm_test_run_spawn "$home" "$wt" "$fakebin" age-batch="$proj" --mode no-mistakes --yolo off) || true
assert_contains "$out" "brief for age-batch was written 120 minutes ago" "a batch pair skipped the age check"
out=$(fm_test_run_spawn "$home" "$wt" "$fakebin" age-batch="$proj" --mode no-mistakes --yolo off --reuse-brief) || true
assert_not_contains "$out" "was written" "a batch did not pass --reuse-brief to its pair"
[ -e "$home/state/age-batch.meta" ] || fail "the batch pair with --reuse-brief wrote no task record: $out"
pass "a batch passes --reuse-brief to every pair"
