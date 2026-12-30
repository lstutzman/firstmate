#!/usr/bin/env bash
# Behavior tests for the read-only fleet snapshot and its human renderer.
set -u

# shellcheck source=tests/lib.sh
# shellcheck disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SNAPSHOT="$ROOT/bin/fm-fleet-snapshot.sh"
VIEW="$ROOT/bin/fm-fleet-view.sh"
TMP_ROOT=$(fm_test_tmproot fm-fleet-snapshot)

command -v jq >/dev/null 2>&1 || { echo "skip: jq not found"; exit 0; }

make_fakebin() {  # <dir>
  local fb
  fb=$(fm_fakebin "$1")
  cat > "$fb/no-mistakes" <<'SH'
#!/usr/bin/env bash
exit 0
SH
  cat > "$fb/tmux" <<'SH'
#!/usr/bin/env bash
set -u
target=""
prev=""
for arg in "$@"; do
  if [ "$prev" = "-t" ]; then target=$arg; fi
  prev=$arg
done
case "${1:-}" in
  list-windows)
    sed -n 's/^window=[^:]*://p' "${FM_HOME:?}"/state/*.meta
    ;;
  display-message)
    case "$*" in
      *pane_current_command*)
        case "$target" in
          *dead-secondmate*) printf 'zsh\n' ;;
          *) printf 'codex\n' ;;
        esac
        ;;
      *) printf '%%1\n' ;;
    esac
    ;;
  capture-pane)
    case "$target" in
      *ship-task*|*active-secondmate*) printf 'work in progress\nesc to interrupt\n' ;;
      *) printf 'all quiet\n> \n' ;;
    esac
    ;;
esac
exit 0
SH
  chmod +x "$fb/no-mistakes" "$fb/tmux"
  printf '%s\n' "$fb"
}

make_home() {  # <name>
  local home=$TMP_ROOT/$1
  mkdir -p "$home/state" "$home/data" "$home/projects" "$home/config"
  printf '%s\n' "$home"
}

record_claude_idle() {  # <state-dir> <id>
  local state=$1 id=$2 gen
  gen=$("$ROOT/bin/fm-busy-event.sh" arm "$state" "$id")
  "$ROOT/bin/fm-busy-event.sh" apply "$state" "$id" idle --gen "$gen" \
    --source claude-hook --event stop
}

write_fixture() {  # <home>
  local home=$1 fixture_gen
  mkdir -p "$home/projects/alpha-worktree" "$home/projects/scout-worktree" "$home/secondmate-home"
  cat > "$home/data/backlog.md" <<EOF
## In flight
- [ ] scout-task - Scout Task data/scout-task/report.md (repo: alpha) (kind: scout) (since 2026-07-07)
- [ ] ship-task - Ship Task https://github.com/kunchenguid/firstmate/pull/9 (repo: alpha) (kind: ship) (priority: 2) (since 2026-07-07)
  Preserve this detail for bearings.

## Queued
- [ ] queued-task - Queued Task blocked-by: ship-task (repo: alpha) (kind: ship) (since 2026-07-08)
handoff note without canonical syntax

## Done
- [x] done-task - Done Task https://github.com/kunchenguid/firstmate/pull/7 (repo: alpha) (kind: ship) (merged 2026-07-06)
EOF
  mkdir -p "$home/data/scout-task"
  printf '# Scout\n' > "$home/data/scout-task/report.md"
  fm_write_meta "$home/state/ship-task.meta" \
    "window=firstmate:fm-ship-task" \
    "worktree=$home/projects/alpha-worktree" \
    "project=alpha" \
    "harness=claude" \
    "kind=ship" \
    "mode=ship" \
    "yolo=off" \
    "pr=https://github.com/kunchenguid/firstmate/pull/9"
  printf 'needs-decision: choose an API shape\n' > "$home/state/ship-task.status"
  # A working ship task proves it through its own semantic busy-state record
  # (bin/fm-busy-lib.sh), which is what the snapshot's current-state read
  # consults; rendered pane text is no longer a state source.
  fixture_gen=$("$ROOT/bin/fm-busy-event.sh" arm "$home/state" ship-task)
  "$ROOT/bin/fm-busy-event.sh" apply "$home/state" ship-task busy --gen "$fixture_gen" \
    --source claude-hook --event user-prompt-submit
  fm_write_meta "$home/state/scout-task.meta" \
    "window=firstmate:fm-scout-task" \
    "worktree=$home/projects/scout-worktree" \
    "project=alpha" \
    "harness=codex" \
    "kind=scout" \
    "mode=scout" \
    "yolo=off"
  printf 'done: report ready\n' > "$home/state/scout-task.status"
  fm_write_meta "$home/state/secondmate-task.meta" \
    "window=firstmate:fm-secondmate-task" \
    "worktree=$home/secondmate-home" \
    "project=$home/secondmate-home" \
    "harness=codex" \
    "kind=secondmate" \
    "mode=secondmate" \
    "home=$home/secondmate-home" \
    "projects=alpha, beta, gamma, "
  printf 'working: watching delegated scope\n' > "$home/state/secondmate-task.status"
  fm_write_meta "$home/state/cmux-task.meta" \
    "backend=cmux" \
    "window=workspace:surface" \
    "worktree=$home/projects/missing-cmux" \
    "project=alpha" \
    "harness=codex" \
    "kind=ship" \
    "mode=ship"
}

test_empty_fleet_json() {
  local home out view
  home=$(make_home empty)
  out=$(FM_HOME="$home" "$SNAPSHOT" --json)
  printf '%s' "$out" | jq -e '
    .schema == "fm-fleet-snapshot.v1"
      and .backlog.present == false
      and (.tasks|length == 0)
      and .main_inventory.valid == true
      and .main_inventory.reason == null
      and (.main_inventory.orphan_in_flight | length) == 0
      and .main_inventory.unstructured_current_count == 0
  ' >/dev/null \
    || fail "empty snapshot schema or absence markers wrong: $out"
  view=$(FM_HOME="$home" "$VIEW")
  assert_contains "$view" "No live task metadata found." "empty fleet view should say no live metadata"
  pass "empty fleet snapshot and view use explicit absence markers"
}

test_fixture_snapshot_json() {
  local home fakebin out ids
  home=$(make_home fixture)
  write_fixture "$home"
  fakebin=$(make_fakebin "$home")
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --json)
  printf '%s' "$out" | jq -e . >/dev/null || fail "snapshot must be valid JSON"
  ids=$(printf '%s' "$out" | jq -r '.tasks | map(.id) | join(",")')
  [ "$ids" = "cmux-task,scout-task,secondmate-task,ship-task" ] \
    || fail "task ordering must be stable by id, got $ids"
  printf '%s' "$out" | jq -e '
    .tasks[] | select(.id == "ship-task")
    | .current_state.state == "working"
      and .current_state.source == "pane"
      and .pr.url == "https://github.com/kunchenguid/firstmate/pull/9"
      and .backlog.body_excerpt == "Preserve this detail for bearings."
      and .hints.pending_decision == false
      and .paths.status_log.kind == "event_history"
  ' >/dev/null || fail "ship task state, PR, body, and stale event hints wrong"
  printf '%s' "$out" | jq -e '
    .tasks[] | select(.id == "scout-task")
    | .paths.report.present == true
      and .hints.scout_report_present == true
  ' >/dev/null || fail "scout report pointer missing"
  printf '%s' "$out" | jq -e '
    .tasks[] | select(.id == "secondmate-task")
    | .secondmate_projects == ["alpha","beta","gamma"]
      and .endpoint.agent_alive == "alive"
      and (.actions.watch | contains("do not routinely fm-peek"))
  ' >/dev/null || fail "secondmate return-channel guidance missing"
  printf '%s' "$out" | jq -e '
    .tasks[] | select(.id == "secondmate-task")
    | .paths.status_log.last_event
    | has("age_seconds") and .age_seconds == null
  ' >/dev/null || fail "legacy event must have an explicit unknown age"
  printf '%s' "$out" | jq -e '
    .tasks[] | select(.id == "cmux-task")
    | .backend == "cmux"
      and .paths.worktree.present == false
      and .current_state.state == "unknown"
  ' >/dev/null || fail "cmux missing-file row missing"
  printf '%s' "$out" | jq -e '
    [.backlog.records[] | select(.state == "queued")] | length == 2
  ' >/dev/null || fail "queued canonical and unstructured backlog records missing"
  printf '%s' "$out" | jq -e '
    .backlog.records[] | select(.id == "done-task")
    | .state == "done" and .pr_url == "https://github.com/kunchenguid/firstmate/pull/7"
  ' >/dev/null || fail "done backlog PR row missing"

  local line expected_age before after emitted epoch observed
  printf 'secondmate-task\n' > "$home/secondmate-home/.fm-secondmate-home"
  printf 'schema=fm-secondmate-parent.v1\nroute=local\nparent_home=%s\n' "$home" \
    > "$home/secondmate-home/.fm-secondmate-parent"
  before=$(date +%s)
  FM_HOME="$home/secondmate-home" "$ROOT/bin/fm-secondmate-report.sh" \
    'done' 0123456789abcdef 'audit complete' || fail "parent report failed"
  after=$(date +%s)
  emitted=$(tail -1 "$home/state/secondmate-task.status")
  # shellcheck source=bin/fm-classify-lib.sh
  . "$ROOT/bin/fm-classify-lib.sh"
  epoch=$(status_line_at_epoch "$emitted") || fail "new parent report has unknown time"
  [ "$epoch" -ge "$before" ] && [ "$epoch" -le "$after" ] \
    || fail "parent report did not record emission time"
  for line in "$emitted" 'working: legacy' 'working [at=1700000000]: timed' \
    'working [at=1700000200]: future' 'working [at=oops]: malformed'; do
    printf '%s\n\n' "$line" > "$home/state/secondmate-task.status"
    # Deliberately unrelated file age must never substitute for event age.
    touch -t 202001010000 "$home/state/secondmate-task.status"
    expected_age=null; observed=1700000100
    case "$line" in
      "$emitted") expected_age=100; observed=$((epoch + 100)) ;;
      *1700000000*) expected_age=100 ;;
    esac
    out=$(PATH="$fakebin:$PATH" FM_HOME="$home" FM_SNAPSHOT_NOW_EPOCH=$observed "$SNAPSHOT" --json)
    printf '%s' "$out" | jq -e --argjson age "$expected_age" '
      .tasks[] | select(.id == "secondmate-task")
      | .paths.status_log.last_event
      | has("age_seconds") and .age_seconds == $age
        and (has("emitted_at_epoch") | not)
    ' >/dev/null || fail "event age came from something other than the record: $line"
    # parent_event age is the emission age; freshness is how old this snapshot's
    # own observation of the file is, so the 2020 mtime must show up there and
    # only there.
    printf '%s' "$out" | jq -e --argjson age "$expected_age" '
      .secondmate_current.records[] | select(.id == "secondmate-task")
      | .current.state == "unknown"
        and .parent_event.age_seconds == $age
        and (.parent_event | has("emitted_at_epoch") | not)
        and (.freshness.age_seconds | type) == "number"
        and .freshness.age_seconds > 100000000
    ' >/dev/null || fail "fallback confused event age, observation freshness, and current state: $line"
    if [ "${FM_TEST_EVIDENCE:-0}" = 1 ]; then
      printf '$ touch -t 202001010000 %s\n' "$home/state/secondmate-task.status"
      printf '$ FM_HOME=%s FM_SNAPSHOT_NOW_EPOCH=%s bin/fm-fleet-snapshot.sh --json\n' "$home" "$observed"
      printf '%s' "$out" | jq '{
        last_event: (.tasks[] | select(.id == "secondmate-task") | .paths.status_log.last_event),
        secondmate: (.secondmate_current.records[] | select(.id == "secondmate-task")
          | {current, parent_event, freshness})
      }'
    fi
  done
  pass "fixture snapshot covers task rows, backlog rows, pointers, stable ordering, and emission-time event age"
}

# R1 owner contract: main_inventory discloses orphan in-flight and unstructured
# current rows without inventing task rows.
test_hold_buckets_are_total_and_text_blind() {
  local home fakebin out
  home=$(make_home hold-buckets)
  mkdir -p "$home/data"
  cat > "$home/data/backlog.md" <<'EOF'
## In flight
- [ ] working-held - Held while working (repo: sample) (kind: captain) (hold: choose a route) (hold-kind: captain)
  Captain hold set: 2026-07-20T00:00:00Z

## Queued
- [ ] blocked-hold - Blocked call blocked-by: upstream-work (repo: sample) (kind: captain) (hold: choose a route) (hold-kind: captain)
  Captain hold set: 2026-07-20T00:00:00Z
- [ ] dated-hold - Dated call (repo: sample) (kind: captain) (hold: revisit later) (hold-kind: captain) (hold-until: 2026-12-01)
  Captain hold set: 2026-07-20T00:00:00Z
- [ ] aged-hold - Aged call (repo: sample) (kind: captain) (hold: choose a route) (hold-kind: captain)
  Captain hold set: 2026-06-01T00:00:00Z
- [ ] live-hold - Live call (repo: sample) (kind: captain) (hold: choose a route) (hold-kind: captain)
  Captain hold set: 2026-07-20T00:00:00Z
- [ ] opposite-word - Opposite wording (repo: sample) (kind: captain) (hold: non-deferred release choice) (hold-kind: captain)
  Captain hold set: 2026-07-20T00:00:00Z
- [ ] marker-prose - Marker prose (repo: sample) (kind: captain) (hold: choose a route) (hold-kind: captain)
  Captain hold set: 2026-07-20T00:00:00Z
  SUPERSEDED - kept only to prove prose never classifies.
- [ ] upstream-work - Land the upstream change (repo: sample) (kind: ship)

## Done
EOF
  fakebin=$(make_fakebin "$home")
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" FM_DATA_OVERRIDE="$home/data"     FM_SNAPSHOT_NOW=2026-07-25T00:00:00Z "$SNAPSHOT" --json)
  printf '%s' "$out" | jq -e '
    [.backlog.records[] | select(.structured and .hold_kind == "captain")]
    | length == 7
      and all(.hold_bucket as $bucket
              | ["live", "blocked", "dated", "aged"] | index($bucket) != null)
  ' >/dev/null || fail "every captain hold must land in exactly one structured bucket: $out"
  printf '%s' "$out" | jq -e '
    ([.backlog.records[] | select(.id == "blocked-hold")][0].hold_bucket == "blocked")
      and ([.backlog.records[] | select(.id == "dated-hold")][0].hold_bucket == "dated")
      and ([.backlog.records[] | select(.id == "aged-hold")][0].hold_bucket == "aged")
      and ([.backlog.records[] | select(.id == "live-hold")][0].hold_bucket == "live")
  ' >/dev/null || fail "structured fields did not drive the bucket assignment: $out"
  printf '%s' "$out" | jq -e '
    ([.backlog.records[] | select(.id == "opposite-word")][0]) as $opposite
    | ([.backlog.records[] | select(.id == "marker-prose")][0]) as $prose
    | $opposite.hold_bucket == "live" and $opposite.captain_actionable == true
      and $prose.hold_bucket == "live" and $prose.captain_actionable == true
  ' >/dev/null || fail "hold reason or body prose must never reclassify a live decision: $out"
  printf '%s' "$out" | jq -e '
    ([.backlog.records[] | select(.id == "working-held")][0])
    | .hold_bucket == "live" and .captain_actionable == true
  ' >/dev/null || fail "a captain hold on a working task must still be bucketed: $out"
  printf '%s' "$out" | jq -e '
    ([.backlog.records[] | select(.id == "upstream-work")][0].hold_bucket) == null
  ' >/dev/null || fail "a row that is not a captain hold must carry no bucket: $out"
  pass "captain-hold buckets are total, mutually exclusive, and never decided by prose"
}

test_main_inventory_orphan_and_unstructured_disclosure() {
  local home fakebin out
  home=$(make_home main-inventory)
  mkdir -p "$home/projects/visible"
  cat > "$home/data/backlog.md" <<'EOF'
## In flight
free-form current note
- [ ] orphan-ship - Structured without meta (repo: alpha) (kind: ship) (since 2026-07-11)
- [ ] visible-ship - Structured with meta (repo: alpha) (kind: ship) (since 2026-07-11)

## Queued
another free-form queued note
- [ ] queued-ship - Structured queued (repo: alpha) (kind: ship)

## Done
EOF
  fm_write_meta "$home/state/visible-ship.meta" \
    "window=firstmate:fm-visible-ship" \
    "worktree=$home/projects/visible" \
    "project=alpha" \
    "harness=codex" \
    "kind=ship" \
    "mode=ship"
  printf 'working: visible\n' > "$home/state/visible-ship.status"
  fakebin=$(make_fakebin "$home")
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --json)
  printf '%s' "$out" | jq -e '
    .main_inventory.valid == false
      and .main_inventory.reason == "unstructured current backlog row"
      and .main_inventory.unstructured_current_count == 2
      and (.main_inventory.orphan_in_flight == ["orphan-ship"])
      and ([.tasks[].id] == ["visible-ship"])
  ' >/dev/null || fail "main_inventory did not disclose orphan/unstructured: $out"
  # Counterfactual: add meta for the orphan and strip free-form current lines.
  cat > "$home/data/backlog.md" <<'EOF'
## In flight
- [ ] orphan-ship - Structured without meta (repo: alpha) (kind: ship) (since 2026-07-11)
- [ ] visible-ship - Structured with meta (repo: alpha) (kind: ship) (since 2026-07-11)

## Queued
- [ ] queued-ship - Structured queued (repo: alpha) (kind: ship)

## Done
EOF
  fm_write_meta "$home/state/orphan-ship.meta" \
    "window=firstmate:fm-orphan-ship" \
    "worktree=$home/projects/visible" \
    "project=alpha" \
    "harness=codex" \
    "kind=ship" \
    "mode=ship"
  printf 'working: orphan now live\n' > "$home/state/orphan-ship.status"
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --json)
  printf '%s' "$out" | jq -e '
    .main_inventory.valid == true
      and .main_inventory.reason == null
      and .main_inventory.unstructured_current_count == 0
      and (.main_inventory.orphan_in_flight | length) == 0
      and (([.tasks[].id] | sort) == ["orphan-ship", "visible-ship"])
  ' >/dev/null || fail "main_inventory stayed invalid after meta + structured cleanup: $out"
  pass "main_inventory discloses orphan/unstructured and clears when inventory is consistent"
}

test_normalized_roles_and_plural_blocker_readiness() {
  local home fakebin out
  home=$(make_home normalized-records)
  mkdir -p "$home/projects/worker"
  cat > "$home/data/backlog.md" <<'EOF'
## In flight
- [ ] program - Aggregate program (repo: alpha) (kind: program)
- [ ] observation - Held observation (repo: alpha) (kind: scout) (hold: watch production) (hold-kind: external)
- [ ] worker - Real worker (repo: alpha) (kind: ship)
- [ ] orphan - Ordinary missing worker (repo: alpha) (kind: ship)

## Queued
- [ ] review - Security review (repo: alpha) (kind: ship)
- [ ] captain-run - Run canary blocked-by: worker blocked-by: review (repo: alpha) (kind: captain) (hold: captain runs canary) (hold-kind: captain)

## Done
EOF
  fm_write_meta "$home/state/worker.meta" \
    "window=firstmate:fm-worker" "worktree=$home/projects/worker" "project=alpha" \
    "harness=codex" "kind=ship" "mode=ship"
  printf 'working: preparing canary\n' > "$home/state/worker.status"
  fakebin=$(make_fakebin "$home")
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --json)
  printf '%s' "$out" | jq -e '
    .main_inventory.orphan_in_flight == ["orphan"]
      and (.backlog.records[] | select(.id == "program")
        | .current_role == "program" and .requires_child_metadata == false)
      and (.backlog.records[] | select(.id == "observation")
        | .current_role == "held" and .requires_child_metadata == false)
      and (.backlog.records[] | select(.id == "orphan")
        | .current_role == "worker" and .requires_child_metadata == true)
      and (.backlog.records[] | select(.id == "captain-run")
        | .blocked_by == "review"
          and .blocked_by_ids == ["worker", "review"]
          and .unresolved_blocker_ids == ["worker", "review"]
          and .captain_actionable == false)
  ' >/dev/null || fail "normalized role or plural blocker fields were wrong: $out"

  cat > "$home/data/backlog.md" <<'EOF'
## In flight
- [ ] program - Aggregate program (repo: alpha) (kind: program)
- [ ] observation - Held observation (repo: alpha) (kind: scout) (hold: watch production) (hold-kind: external)

## Queued
- [ ] review - Security review (repo: alpha) (kind: ship)
- [ ] captain-run - Run canary blocked-by: worker blocked-by: review (repo: alpha) (kind: captain) (hold: captain runs canary) (hold-kind: captain)

## Done
- [x] worker - Real worker (repo: alpha) (kind: ship) (done 2026-07-22)
EOF
  rm "$home/state/worker.meta" "$home/state/worker.status"
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --json)
  printf '%s' "$out" | jq -e '
    .backlog.records[] | select(.id == "captain-run")
    | .blocked_by == "review"
      and .blocked_by_ids == ["worker", "review"]
      and .unresolved_blocker_ids == ["review"]
      and .captain_actionable == false
  ' >/dev/null || fail "one completed blocker did not leave exactly one unresolved id: $out"

  cat > "$home/data/backlog.md" <<'EOF'
## In flight
- [ ] program - Aggregate program (repo: alpha) (kind: program)
- [ ] observation - Held observation (repo: alpha) (kind: scout) (hold: watch production) (hold-kind: external)

## Queued
- [ ] captain-run - Run canary blocked-by: worker blocked-by: review (repo: alpha) (kind: captain) (hold: captain runs canary) (hold-kind: captain)

## Done
- [x] worker - Real worker (repo: alpha) (kind: ship) (done 2026-07-22)
- [x] review - Security review (repo: alpha) (kind: ship) (done 2026-07-22)
EOF
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --json)
  printf '%s' "$out" | jq -e '
    .backlog.records[] | select(.id == "captain-run")
    | .blocked_by == "review"
      and .blocked_by_ids == ["worker", "review"]
      and .unresolved_blocker_ids == []
      and .captain_actionable == true
  ' >/dev/null || fail "completed blockers did not make the captain hold actionable: $out"

  sed 's/blocked-by: review/blocked-by: missing/' "$home/data/backlog.md" > "$home/data/backlog.next"
  mv "$home/data/backlog.next" "$home/data/backlog.md"
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --json)
  printf '%s' "$out" | jq -e '
    .backlog.records[] | select(.id == "captain-run")
    | .blocked_by_ids == ["worker", "missing"]
      and .unresolved_blocker_ids == ["missing"]
      and .captain_actionable == false
  ' >/dev/null || fail "a missing blocker was incorrectly treated as resolved: $out"
  pass "backlog normalization preserves strict roles and resolves every blocker compatibly"
}

test_event_hints_follow_reconciled_current_state() {
  local home fakebin out hint_gen
  home=$(make_home event-hints)
  mkdir -p \
    "$home/projects/active-decision" \
    "$home/projects/active-blocked" \
    "$home/projects/stale-decision" \
    "$home/projects/stale-blocked"
  fm_write_meta "$home/state/active-decision.meta" \
    "window=firstmate:fm-active-decision" \
    "worktree=$home/projects/active-decision" \
    "project=alpha" \
    "harness=claude" \
    "kind=ship" \
    "mode=ship"
  record_claude_idle "$home/state" active-decision
  printf 'needs-decision: choose an API shape\n' > "$home/state/active-decision.status"
  fm_write_meta "$home/state/active-blocked.meta" \
    "window=firstmate:fm-active-blocked" \
    "worktree=$home/projects/active-blocked" \
    "project=alpha" \
    "harness=claude" \
    "kind=ship" \
    "mode=ship"
  record_claude_idle "$home/state" active-blocked
  printf 'blocked: waiting on access\n' > "$home/state/active-blocked.status"
  fm_write_meta "$home/state/stale-decision.meta" \
    "window=firstmate:fm-stale-decision-ship-task" \
    "worktree=$home/projects/stale-decision" \
    "project=alpha" \
    "harness=claude" \
    "kind=ship" \
    "mode=ship"
  hint_gen=$("$ROOT/bin/fm-busy-event.sh" arm "$home/state" stale-decision)
  "$ROOT/bin/fm-busy-event.sh" apply "$home/state" stale-decision busy --gen "$hint_gen" \
    --source claude-hook --event user-prompt-submit
  printf 'needs-decision: already answered\n' > "$home/state/stale-decision.status"
  fm_write_meta "$home/state/stale-blocked.meta" \
    "window=firstmate:fm-stale-blocked-ship-task" \
    "worktree=$home/projects/stale-blocked" \
    "project=alpha" \
    "harness=claude" \
    "kind=ship" \
    "mode=ship"
  hint_gen=$("$ROOT/bin/fm-busy-event.sh" arm "$home/state" stale-blocked)
  "$ROOT/bin/fm-busy-event.sh" apply "$home/state" stale-blocked busy --gen "$hint_gen" \
    --source claude-hook --event user-prompt-submit
  printf 'blocked: old failure\n' > "$home/state/stale-blocked.status"
  fakebin=$(make_fakebin "$home")
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --json)
  printf '%s' "$out" | jq -e '
    def task($id): (.tasks[] | select(.id == $id));
    task("active-decision").current_state.state == "parked"
      and task("active-decision").hints.pending_decision == true
      and task("active-blocked").current_state.state == "blocked"
      and task("active-blocked").hints.blocked_event == true
      and task("stale-decision").current_state.state == "working"
      and task("stale-decision").hints.pending_decision == false
      and task("stale-blocked").current_state.state == "working"
      and task("stale-blocked").hints.blocked_event == false
  ' >/dev/null || fail "event hints must follow reconciled current state"
  pass "snapshot event hints follow reconciled current state"
}

test_scout_reports_include_teardown_reports() {
  local home out
  home=$(make_home teardown-reports)
  mkdir -p "$home/data/reported-scout" "$home/data/untracked-scout"
  cat > "$home/data/backlog.md" <<EOF
## Done
- [x] reported-scout - Reported Scout data/reported-scout/report.md (repo: alpha, reported 2026-07-07) (kind: scout)
EOF
  printf '# Reported Scout\n' > "$home/data/reported-scout/report.md"
  printf '# Untracked Scout\n' > "$home/data/untracked-scout/report.md"
  out=$(FM_HOME="$home" "$SNAPSHOT" --json)
  printf '%s' "$out" | jq -e --arg home "$home" '
    (.tasks | length) == 0
      and .scout_reports == [
        {id:"reported-scout",path:($home + "/data/reported-scout/report.md"),kind:"scout"},
        {id:"untracked-scout",path:($home + "/data/untracked-scout/report.md"),kind:"scout"}
      ]
  ' >/dev/null || fail "durable scout reports should remain visible after meta teardown"
  pass "snapshot includes durable scout reports after teardown"
}

test_backlog_tasks_axi_forms_and_overrides() {
  local home data projects fakebin out view
  home=$(make_home overrides)
  data=$TMP_ROOT/override-data
  projects=$TMP_ROOT/override-projects
  mkdir -p "$data/bold-task" "$projects/bold-worktree"
  cat > "$data/backlog.md" <<EOF
## In flight
- **bold-task** - Bold Task data/bold-task/report.md (repo: alpha, since 2026-07-07) (kind: scout)
  Bold body survives.

## Queued
- [ ] queued-comma - Queued Comma Task (repo: beta, since 2026-07-08) (kind: ship)
- [ ] parenthetical-title - Refresh sidebar (mobile) (repo: beta) (kind: ship)
- [ ] blocked-reason - Blocked Reason (repo: beta) (kind: ship) blocked-by: queued-comma - waits on queued-comma
- [ ] sample-decision-route - Choose sample route (repo: sample) (kind: captain) (since 2026-07-14) (hold: captain route choice pending) (hold-kind: captain)
- [ ] dated-route - Deferred sample route (repo: sample) (kind: ship) (hold: captain sent this to later) (hold-kind: captain) (hold-until: 2026-09-01)
- [ ] captain-gated-work - Captain-gated ship work (repo: sample) (kind: ship) (hold: captain go pending) (hold-kind: captain)
- [ ] parked-prose - Parked captain call (repo: sample) (kind: ship) (hold: DEFERRED by captain) (hold-kind: captain)

## Done
- [x] done-comma - Done Comma Task https://github.com/kunchenguid/firstmate/pull/42 (repo: gamma, merged 2026-07-09) (kind: ship)
- [x] done-bracket-pr - Done Bracket PR - <https://github.com/kunchenguid/firstmate/pull/43> (repo: gamma, merged 2026-07-12) (kind: ship)
- [x] reported-comma - Reported Scout data/reported-comma/report.md (repo: gamma, reported 2026-07-10) (kind: scout)
- [x] done-note - Done Note local main (repo: delta, done 2026-07-11) (kind: ship)
EOF
  printf '# Bold Scout\n' > "$data/bold-task/report.md"
  fm_write_meta "$home/state/bold-task.meta" \
    "window=firstmate:fm-bold-task" \
    "worktree=$projects/bold-worktree" \
    "project=alpha" \
    "harness=claude" \
    "kind=scout" \
    "mode=scout"
  record_claude_idle "$home/state" bold-task
  printf 'done: report ready\n' > "$home/state/bold-task.status"
  fakebin=$(make_fakebin "$home")
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" FM_DATA_OVERRIDE="$data" FM_PROJECTS_OVERRIDE="$projects" \
    FM_SNAPSHOT_NOW=2026-07-14T00:00:00Z "$SNAPSHOT" --json)
  printf '%s' "$out" | jq -e --arg data "$data" --arg projects "$projects" '
    .roots.data == $data
      and .roots.projects == $projects
      and .backlog.path == ($data + "/backlog.md")
  ' >/dev/null || fail "snapshot did not respect data/projects overrides"
  printf '%s' "$out" | jq -e --arg data "$data" '
    .backlog.records[] | select(.id == "bold-task")
    | .structured == true
      and .state == "in_flight"
      and .checked == false
      and .repo == "alpha"
      and .since == "2026-07-07"
      and .kind == "scout"
      and .title == "Bold Task"
      and .body_excerpt == "Bold body survives."
      and .report_path == "data/bold-task/report.md"
  ' >/dev/null || fail "bold in-flight backlog row did not parse"
  printf '%s' "$out" | jq -e '
    .backlog.records[] | select(.id == "queued-comma")
    | .repo == "beta" and .since == "2026-07-08"
  ' >/dev/null || fail "queued comma metadata did not split"
  printf '%s' "$out" | jq -e '
    .backlog.records[] | select(.id == "parenthetical-title")
    | .title == "Refresh sidebar (mobile)" and .repo == "beta"
  ' >/dev/null || fail "title parenthetical was stripped with metadata"
  printf '%s' "$out" | jq -e '
    .backlog.records[] | select(.id == "blocked-reason")
    | .title == "Blocked Reason"
      and .repo == "beta"
      and .blocked_by == "queued-comma"
      and .blocked_reason == "waits on queued-comma"
  ' >/dev/null || fail "blocked suffix did not parse into title and reason"
  printf '%s' "$out" | jq -e '
    .backlog.records[] | select(.id == "sample-decision-route")
    | .title == "Choose sample route"
      and .repo == "sample"
      and .kind == "captain"
      and .hold_reason == "captain route choice pending"
      and .hold_kind == "captain"
      and .captain_actionable == true
  ' >/dev/null || fail "tasks-axi captain-hold metadata did not parse"
  printf '%s' "$out" | jq -e '
    .backlog.records[] | select(.id == "dated-route")
    | .title == "Deferred sample route"
      and .hold_until == "2026-09-01"
      and .captain_actionable == false
      and .hold_bucket == "dated"
  ' >/dev/null || fail "a dated captain hold did not defer or strip its hold-until from the title"
  printf '%s' "$out" | jq -e '
    .backlog.records[] | select(.id == "captain-gated-work")
    | .kind == "ship" and .captain_actionable == true and .hold_bucket == "live"
  ' >/dev/null || fail "captain actionability must not depend on the row kind"
  printf '%s' "$out" | jq -e '
    .backlog.records[] | select(.id == "parked-prose")
    | .captain_actionable == true and .hold_bucket == "live"
  ' >/dev/null || fail "hold prose must never classify a captain hold"
  printf '%s' "$out" | jq -e '
    .backlog.records[] | select(.id == "done-comma")
    | .repo == "gamma"
      and .merged == "2026-07-09"
      and .completion == {verb:"merged",date:"2026-07-09"}
  ' >/dev/null || fail "done comma metadata did not split"
  printf '%s' "$out" | jq -e '
    .backlog.records[] | select(.id == "done-bracket-pr")
    | .repo == "gamma"
      and .title == "Done Bracket PR"
      and .pr_url == "https://github.com/kunchenguid/firstmate/pull/43"
      and .links == ["https://github.com/kunchenguid/firstmate/pull/43"]
      and .completion == {verb:"merged",date:"2026-07-12"}
  ' >/dev/null || fail "bracketed PR artifact did not parse"
  printf '%s' "$out" | jq -e '
    .backlog.records[] | select(.id == "reported-comma")
    | .repo == "gamma"
      and .title == "Reported Scout"
      and .reported == "2026-07-10"
      and .completion == {verb:"reported",date:"2026-07-10"}
  ' >/dev/null || fail "reported closure metadata did not parse"
  printf '%s' "$out" | jq -e '
    .backlog.records[] | select(.id == "done-note")
    | .repo == "delta"
      and .title == "Done Note"
      and .local_note == "local main"
      and .done == "2026-07-11"
      and .completion == {verb:"done",date:"2026-07-11"}
  ' >/dev/null || fail "done closure metadata did not parse"
  printf '%s' "$out" | jq -e --arg data "$data" '
    .tasks[] | select(.id == "bold-task")
    | .backlog.id == "bold-task"
      and .paths.report.path == ($data + "/bold-task/report.md")
      and .paths.report.present == true
  ' >/dev/null || fail "bold task did not join to override-backed backlog and report"
  view=$(PATH="$fakebin:$PATH" FM_HOME="$home" FM_DATA_OVERRIDE="$data" FM_PROJECTS_OVERRIDE="$projects" "$VIEW")
  assert_contains "$view" "| bold-task | done / status-log | scout | alpha | tmux | present | $data/bold-task/report.md" \
    "view should render bold in-flight row from snapshot"
  assert_contains "$view" "| blocked-reason | Blocked Reason | beta | ship | queued-comma - waits on queued-comma | - |" \
    "view should render blocked reason without title metadata"
  assert_contains "$view" "| done-bracket-pr | Done Bracket PR | gamma | ship | - | https://github.com/kunchenguid/firstmate/pull/43 |" \
    "view should render bracketed PR artifact outside the title"
  assert_contains "$view" "| done-note | Done Note | delta | ship | - | local main |" \
    "view should render local-only done artifact outside the title"
  pass "snapshot parses tasks-axi rows and respects operational overrides"
}

test_undated_captain_hold_phrasing_and_aging() {
  local home fakebin out
  home=$(make_home undated-aging)
  mkdir -p "$home/data"
  cat > "$home/data/backlog.md" <<'EOF'
## In flight

## Queued
- [ ] parked-hold - Parked style call (repo: sample) (kind: ship) (hold: parked) (hold-kind: captain)
- [ ] awaiting-go - Awaiting go call (repo: sample) (kind: ship) (hold: awaiting captain go) (hold-kind: captain)
- [ ] no-dispatch - No dispatch call (repo: sample) (kind: ship) (hold: do not dispatch) (hold-kind: captain)
- [ ] no-auto - No auto-dispatch call (repo: sample) (kind: ship) (hold: do not auto-dispatch) (hold-kind: captain)
- [ ] not-urgent - Not urgent call (repo: sample) (kind: ship) (hold: not urgent) (hold-kind: captain)
- [ ] deprior - Deprioritized call (repo: sample) (kind: ship) (hold: de-prioritized) (hold-kind: captain)
- [ ] queued-opp - Queued opportunity call (repo: sample) (kind: ship) (hold: queued opportunity) (hold-kind: captain)
- [ ] gated-hold - Captain-gated phrasing (repo: sample) (kind: ship) (hold: captain-gated) (hold-kind: captain)
- [ ] aged-call - Aged genuine call (repo: sample) (kind: captain) (since 2026-07-01) (hold: choose a sample route) (hold-kind: captain)
  Captain hold set: 2026-07-01T00:00:00Z
- [ ] recent-call - Recent genuine call (repo: sample) (kind: captain) (since 2026-06-01) (hold: choose a sample route) (hold-kind: captain)
  Captain hold set: 2026-07-20T00:00:00Z
- [ ] legacy-old-hold - Legacy unstamped hold (repo: sample) (kind: ship) (since 2026-06-01) (hold: choose a sample route) (hold-kind: captain)
  Historical notes remain ordinary task content.
  Captain hold set: 2026-07-24T00:00:00Z
- [ ] boundary-call - Almost aged genuine call (repo: sample) (kind: captain) (since 2026-06-01) (hold: choose a sample route) (hold-kind: captain)
  Captain hold set: 2026-07-11T00:01:00Z
- [ ] live-gated - Live captain-gated work (repo: sample) (kind: ship) (hold: captain go pending) (hold-kind: captain)
- [ ] unparked-call - Newly unparked decision (repo: sample) (kind: captain) (hold: unparked; choose a sample route) (hold-kind: captain)
- [ ] contextual-call - Context is not a deferral (repo: sample) (kind: captain) (hold: choose whether to pursue this queued opportunity) (hold-kind: captain)
  This is not urgent context, but the captain decision is current.
- [ ] contextual-not-urgent - Leading context is not a deferral (repo: sample) (kind: captain) (hold: not urgent but choose the route now) (hold-kind: captain)
- [ ] contextual-comma - Comma context is not a deferral (repo: sample) (kind: captain) (hold: not urgent, choose the launch route now) (hold-kind: captain)
- [ ] metadata-context - Metadata-like context is not a deferral (repo: sample) (kind: captain) (hold: not urgent, priority: decide P1 or P2) (hold-kind: captain)
- [ ] contextual-opportunity - Leading opportunity is not a deferral (repo: sample) (kind: captain) (hold: queued opportunity: choose whether to proceed) (hold-kind: captain)
- [ ] contextual-gated - Leading gate is not a deferral (repo: sample) (kind: captain) (hold: captain-gated decision needs current approval) (hold-kind: captain)

## Done
EOF
  fakebin=$(make_fakebin "$home")
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" FM_DATA_OVERRIDE="$home/data" \
    FM_SNAPSHOT_NOW=2026-07-25T00:00:00Z "$SNAPSHOT" --json)
  printf '%s' "$out" | jq -e '
    ([.backlog.records[] | select(.id == "parked-hold" or .id == "awaiting-go" or .id == "no-dispatch"
        or .id == "no-auto" or .id == "not-urgent" or .id == "deprior" or .id == "queued-opp"
        or .id == "gated-hold")]
     | all(.captain_actionable == true and .hold_bucket == "live"))
  ' >/dev/null || fail "parked-style wording must never classify a fresh undated hold: $out"
  printf '%s' "$out" | jq -e '
    .backlog.records[] | select(.id == "aged-call")
    | .captain_actionable == false
      and .hold_bucket == "aged"
      and .hold_age_days == 24
  ' >/dev/null || fail "an undated captain hold older than the default 14-day threshold must age: $out"
  printf '%s' "$out" | jq -e '
    ([.backlog.records[] | select(.id == "recent-call")][0]) as $recent
    | ([.backlog.records[] | select(.id == "legacy-old-hold")][0]) as $legacy
    | $recent.captain_actionable == true
      and $recent.hold_bucket == "live"
      and $recent.hold_age_days == 5
      and $legacy.captain_actionable == false
      and $legacy.hold_set == null
      and $legacy.hold_bucket == "aged"
      and $legacy.hold_age_days == 54
  ' >/dev/null || fail "recent stamped and legacy unstamped hold ages are wrong: $out"
  printf '%s' "$out" | jq -e '
    .backlog.records[] | select(.id == "boundary-call")
    | .hold_set == "2026-07-11T00:01:00Z"
      and .hold_age_days == 13 and .hold_bucket == "live"
  ' >/dev/null || fail "a hold one minute short of 14 days must not age early: $out"
  printf '%s' "$out" | jq -e '
    [.backlog.records[] | select(.id == "live-gated" or .id == "unparked-call" or .id == "contextual-call"
        or .id == "contextual-not-urgent" or .id == "contextual-comma" or .id == "metadata-context"
        or .id == "contextual-opportunity" or .id == "contextual-gated")]
    | length == 8
      and all(.captain_actionable == true and .hold_bucket == "live")
      and (map(select(.id == "contextual-comma" and .hold_reason == "not urgent, choose the launch route now")) | length == 1)
      and (map(select(.id == "metadata-context" and .hold_reason == "not urgent, priority: decide P1 or P2")) | length == 1)
  ' >/dev/null || fail "contextual parked-style wording must not hide current decisions: $out"
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" FM_DATA_OVERRIDE="$home/data" \
    FM_SNAPSHOT_NOW=2026-07-25T00:00:00Z FM_SNAPSHOT_UNDATED_HOLD_AGE_DAYS=30 "$SNAPSHOT" --json)
  printf '%s' "$out" | jq -e '
    .backlog.records[] | select(.id == "aged-call")
    | .hold_bucket == "live" and .hold_age_days == 24
  ' >/dev/null || fail "raising the age threshold must leave a 24-day hold unaged: $out"
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" FM_DATA_OVERRIDE="$home/data" \
    FM_SNAPSHOT_NOW=2026-07-25T00:00:00Z FM_SNAPSHOT_UNDATED_HOLD_AGE_DAYS=5 "$SNAPSHOT" --json)
  printf '%s' "$out" | jq -e '
    .backlog.records[] | select(.id == "recent-call")
    | .hold_bucket == "aged" and .hold_age_days == 5
  ' >/dev/null || fail "lowering the age threshold to 5 must age a 5-day hold: $out"
  pass "undated captain holds age after a configurable threshold, decided only from structured fields"
}

test_view_renders_snapshot() {
  local home fakebin view
  home=$(make_home view)
  write_fixture "$home"
  fakebin=$(make_fakebin "$home")
  view=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$VIEW")
  assert_contains "$view" "| ship-task | working / pane | ship | alpha | tmux | present | https://github.com/kunchenguid/firstmate/pull/9" \
    "view should render ship row from snapshot"
  assert_contains "$view" "| queued-task | Queued Task | alpha | ship | ship-task | -" \
    "view should render queued backlog row"
  assert_contains "$view" "| done-task | Done Task | alpha | ship | - | https://github.com/kunchenguid/firstmate/pull/7 |" \
    "view should render done backlog row"
  assert_contains "$view" "bin/fm-send.sh fm-secondmate-task" \
    "view should show secondmate send guidance"
  assert_contains "$view" "| secondmate-task | working / status-log | secondmate | $home/secondmate-home | tmux | present / alive |" \
    "view should show secondmate endpoint agent liveness"
  assert_not_contains "$view" "fm-peek.sh fm-secondmate-task" \
    "view must not tell firstmate to routinely peek secondmates"
  pass "fleet view renders the snapshot without secondmate peek guidance"
}

test_view_renders_dead_secondmate_agent_status() {
  local home fakebin view
  home=$(make_home dead-secondmate)
  fm_write_meta "$home/state/dead-secondmate.meta" \
    "window=firstmate:fm-dead-secondmate" \
    "project=$home/secondmate-home" \
    "harness=codex" \
    "kind=secondmate" \
    "mode=secondmate" \
    "home=$home/secondmate-home" \
    "projects=alpha, beta"
  printf 'working: watching delegated scope\n' > "$home/state/dead-secondmate.status"
  fakebin=$(make_fakebin "$home")
  view=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$VIEW")
  assert_contains "$view" "| dead-secondmate | unknown / none | secondmate | $home/secondmate-home | tmux | present / dead |" \
    "view should distinguish a present secondmate endpoint from a dead agent"
  assert_contains "$view" "| dead-secondmate | unknown / none | secondmate | $home/secondmate-home | tmux | present / dead | - | $home/secondmate-home (absent) |" \
    "view should show a recorded missing secondmate home path"
  pass "fleet view renders secondmate agent liveness"
}

# A still-open decision must survive a LATER, UNRELATED terminal event on the same
# append-only stream. This is the fmdev masking bug: last-event-wins read the trailing
# `done` and reported pending_decision=false while a needs-decision was still open. The
# durable keyed fold (fm-classify-lib.sh) keeps it open until an explicit resolution.
test_open_decision_survives_later_unrelated_event() {
  local home fakebin out
  home=$(make_home masking)
  mkdir -p "$home/secondmate-home"
  fm_write_meta "$home/state/masked-decision.meta" \
    "window=firstmate:fm-masked-decision" \
    "worktree=$home/secondmate-home" \
    "project=$home/secondmate-home" \
    "harness=codex" \
    "kind=secondmate" \
    "mode=secondmate" \
    "home=$home/secondmate-home" \
    "projects=alpha"
  # needs-decision opened, then two LATER unrelated events (no resolution).
  printf 'needs-decision [key=race]: fix the reconcile-before-subscribe race\n' > "$home/state/masked-decision.status"
  printf 'working: implementing an unrelated subsystem\n' >> "$home/state/masked-decision.status"
  printf 'done: an unrelated subtask finished\n' >> "$home/state/masked-decision.status"
  fakebin=$(make_fakebin "$home")
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --json)
  printf '%s' "$out" | jq -e '
    .tasks[] | select(.id == "masked-decision")
    | .hints.pending_decision == true
      and (.hints.open_decisions | length) == 1
      and .hints.open_decisions[0].key == "race"
      and .hints.open_decisions[0].verb == "needs-decision"
  ' >/dev/null || fail "later unrelated done must not mask an open needs-decision: $out"
  pass "durable fold keeps an open decision past a later unrelated event"
}

test_secondmate_open_decision_survives_live_endpoint() {
  local home fakebin out
  home=$(make_home active-secondmate)
  mkdir -p "$home/secondmate-home"
  fm_write_meta "$home/state/active-secondmate.meta" \
    "window=firstmate:fm-active-secondmate" \
    "worktree=$home/secondmate-home" \
    "project=$home/secondmate-home" \
    "harness=codex" \
    "kind=secondmate" \
    "mode=secondmate" \
    "home=$home/secondmate-home" \
    "projects=alpha"
  printf 'needs-decision [key=race]: choose ordering\n' > "$home/state/active-secondmate.status"
  fakebin=$(make_fakebin "$home")
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --json)
  printf '%s' "$out" | jq -e '
    .tasks[] | select(.id == "active-secondmate")
    | .endpoint.agent_alive == "alive"
      and .hints.pending_decision == true
      and (.hints.open_decisions | length) == 1
  ' >/dev/null || fail "a live secondmate endpoint must not clear an unrelated keyed decision: $out"
  pass "a live secondmate endpoint preserves unrelated open decisions"
}

# An open decision clears ONLY on an explicit resolution referencing its key, never
# on an unrelated terminal line.
test_open_decision_transfers_to_captain_hold() {
  local home fakebin out
  home=$(make_home captain-held-transfer)
  mkdir -p "$home/secondmate-home"
  fm_write_meta "$home/state/transferred-decision.meta" \
    "window=firstmate:fm-transferred-decision" \
    "worktree=$home/secondmate-home" \
    "project=$home/secondmate-home" \
    "harness=codex" \
    "kind=secondmate" \
    "mode=secondmate" \
    "home=$home/secondmate-home" \
    "projects=sample"
  printf 'needs-decision [key=route]: choose a sample route\n' > "$home/state/transferred-decision.status"
  printf 'captain-held [key=route]: tracked by transferred-decision-route\n' >> "$home/state/transferred-decision.status"
  fakebin=$(make_fakebin "$home")
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --json)
  printf '%s' "$out" | jq -e '
    .tasks[] | select(.id == "transferred-decision")
    | .hints.pending_decision == false
      and (.hints.open_decisions | length) == 0
  ' >/dev/null || fail "captain-held transfer must close only the duplicate status copy: $out"
  pass "durable captain-held transfer closes the duplicate live status decision"
}

test_open_decision_clears_on_keyed_resolution() {
  local home fakebin out
  home=$(make_home resolution)
  mkdir -p "$home/secondmate-home"
  fm_write_meta "$home/state/resolved-decision.meta" \
    "window=firstmate:fm-resolved-decision" \
    "worktree=$home/secondmate-home" \
    "project=$home/secondmate-home" \
    "harness=codex" \
    "kind=secondmate" \
    "mode=secondmate" \
    "home=$home/secondmate-home" \
    "projects=alpha"
  printf 'needs-decision [key=race]: fix the reconcile-before-subscribe race\n' > "$home/state/resolved-decision.status"
  printf 'done: an unrelated subtask finished\n' >> "$home/state/resolved-decision.status"
  printf 'resolved [key=race]: captain chose subscribe-then-reconcile\n' >> "$home/state/resolved-decision.status"
  fakebin=$(make_fakebin "$home")
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --json)
  printf '%s' "$out" | jq -e '
    .tasks[] | select(.id == "resolved-decision")
    | .hints.pending_decision == false
      and (.hints.open_decisions | length) == 0
  ' >/dev/null || fail "keyed resolution must clear the open decision: $out"
  pass "durable fold clears a decision only on a keyed resolution"
}

# main's own keyed answer and its no-reply escalations are not the second
# mate's communication.
# shellcheck disable=SC2031 # The subshells source libraries whose functions assign their own now/home; this test's locals are never reassigned.
make_agent_age_home() {  # <name> <now-epoch>
  local home now=$2
  home=$(make_home "$1")
  mkdir -p "$home/secondmate-home"
  fm_write_meta "$home/state/quiet-mate.meta" \
    "window=firstmate:fm-quiet-mate" \
    "worktree=$home/secondmate-home" \
    "project=$home/secondmate-home" \
    "harness=codex" \
    "kind=secondmate" \
    "mode=secondmate" \
    "home=$home/secondmate-home" \
    "projects=alpha"
  printf 'needs-decision [key=race] [at=%s]: pick an order\n' "$((now - 4000))" > "$home/state/quiet-mate.status"
  (
    # shellcheck source=bin/fm-wake-lib.sh
    . "$ROOT/bin/fm-wake-lib.sh"
    fm_wake_status_append_self_announced "$home/state" "$home/state/quiet-mate.status" \
      'resolved [key=race]: captain chose subscribe-then-reconcile'
  ) || [ "$?" = 1 ] || fail "parent close append failed"
  # The no-reply escalation main writes when the mate stops answering
  # (bin/fm-pending-reply-lib.sh), keyed by that library's own key function.
  (
    # shellcheck source=bin/fm-pending-reply-lib.sh
    . "$ROOT/bin/fm-pending-reply-lib.sh"
    printf 'blocked [key=%s] [at=%s]: no reply to corr-1\n' \
      "$(fm_pending_reply_escalation_key corr-1)" "$((now - 10))" >> "$home/state/quiet-mate.status"
  ) || fail "escalation fixture failed"
  printf 'blocked [key=remote-reply-continuity-quiet-mate] [at=%s]: remote reply continuity broke\n' \
    "$((now - 5))" >> "$home/state/quiet-mate.status"
  printf '%s\n' "$home"
}

test_parent_answer_does_not_reset_agent_event_age() {
  local home fakebin out now
  now=$(date +%s)
  home=$(make_agent_age_home agent-age "$now")
  fakebin=$(make_fakebin "$home")
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" FM_SNAPSHOT_NOW_EPOCH="$now" "$SNAPSHOT" --json)
  printf '%s' "$out" | jq -e '
    .secondmate_current.records[] | select(.id == "quiet-mate")
    | .parent_event.age_seconds < 100 and .parent_event.agent_age_seconds == 4000
  ' >/dev/null || fail "parent answer and escalations must not count as the mate's event: $out"
  pass "agent event age skips this home's own answers and no-reply escalations"
}

# A long suffix of unstamped echoes and main-written escalations must still
# resolve to the mate's old stamped event, without one process per line.
test_agent_event_age_reads_long_suffix_in_one_pass() {
  local home fakebin out now i real tool
  now=$(date +%s)
  home=$(make_agent_age_home agent-age-suffix "$now")
  fakebin=$(make_fakebin "$home")
  for i in $(seq 1 3000); do
    printf 'working: unstamped echo %s\n' "$i"
    printf 'blocked [key=pending-reply-c%s] [at=%s]: no reply\n' "$i" "$((now - 1))"
  done >> "$home/state/quiet-mate.status"
  for tool in tail head; do
    real=$(command -v "$tool")
    printf '#!/usr/bin/env bash\nprintf x >> %q\nexec %q "$@"\n' "$home/tool-calls" "$real" > "$fakebin/$tool"
    chmod +x "$fakebin/$tool"
  done
  : > "$home/tool-calls"
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" FM_SNAPSHOT_NOW_EPOCH="$now" "$SNAPSHOT" --json)
  printf '%s' "$out" | jq -e '
    .secondmate_current.records[] | select(.id == "quiet-mate")
    | .parent_event.agent_age_seconds == 4000
  ' >/dev/null || fail "long nonqualifying suffix hid the mate's event: $out"
  [ "$(wc -c < "$home/tool-calls")" -lt 500 ] \
    || fail "agent event age scanned per line: $(wc -c < "$home/tool-calls") tail/head calls for 6000 lines"
  pass "agent event age reads a long nonqualifying suffix in one pass"
}

# A COMPLETED scout report must never be read as a pending decision. A scout that
# raised a needs-decision and then finished (done) - its report delivered, its
# decision either answered or captured in the report for the captain - must surface
# only as a report POINTER, not a reopened pending decision, even when the report
# body and the stale status line contain decision-like prose. This is the Lavish-103
# defect: a terminal single-owner task's stale, never-keyed-resolved needs-decision
# must not linger as pending. Decisions come purely from the keyed fold reconciled
# against the crew lifecycle; report prose never opens or reopens a decision.
test_completed_scout_report_is_pointer_not_pending() {
  local home fakebin out kind terminal id phase single mate single_state mate_state
  home=$(make_home completed-scout)
  mkdir -p "$home/projects/scout-wt" "$home/data/lavish-103"
  fm_write_meta "$home/state/lavish-103.meta" \
    "window=firstmate:fm-lavish-103" \
    "worktree=$home/projects/scout-wt" \
    "project=firstmate" \
    "harness=claude" \
    "kind=scout" \
    "mode=scout"
  record_claude_idle "$home/state" lavish-103
  # Stale needs-decision, then the scout finished (done). No keyed resolution.
  printf 'needs-decision: adopt approach A or B for Lavish issue 103\n' > "$home/state/lavish-103.status"
  printf 'done: report ready at data/lavish-103/report.md\n' >> "$home/state/lavish-103.status"
  # Completed report whose PROSE reads like the decision.
  printf '# Lavish 103\nThe open question is whether to adopt approach A or B.\nThis needs a captain decision. Recommendation: A.\n' > "$home/data/lavish-103/report.md"
  fakebin=$(make_fakebin "$home")
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --json)
  printf '%s' "$out" | jq -e '
    .tasks[] | select(.id == "lavish-103")
    | .current_state.state == "done"
      and .hints.pending_decision == false
      and (.hints.open_decisions | length) == 0
      and .hints.scout_report_present == true
  ' >/dev/null || fail "a completed scout report must be a pointer, not a pending decision: $out"

  # Same terminal-supersession contract across ship/scout/secondmate, both snapshot
  # modes, and reopen/resolve after cleanup.
  home=$(make_home terminal-cleanup)
  mkdir -p "$home/projects/task"
  fakebin=$(make_fakebin "$home")
  for kind in ship scout secondmate; do
    for terminal in 'done' failed; do
      id="$kind-$terminal"
      fm_write_meta "$home/state/$id.meta" \
        "window=firstmate:fm-$id" "worktree=$home/projects/task" \
        "kind=$kind" "harness=claude"
      record_claude_idle "$home/state" "$id"
      printf 'blocked [key=access]: waiting\nneeds-decision [key=choice]: choose a route\n%s: final outcome\nnote: cleanup complete\n' \
        "$terminal" > "$home/state/$id.status"
    done
  done
  for phase in terminal reopened resolved; do
    case "$phase" in
      terminal) single='[]'; mate='["access","choice"]'; single_state=unknown; mate_state=parked ;;
      reopened) single='["access","new-choice"]'; mate='["access","choice","new-choice"]'; single_state=parked; mate_state=parked ;;
      resolved) single='[]'; mate='["choice"]'; single_state=unknown; mate_state=parked ;;
    esac
    for kind in ship scout secondmate; do
      for terminal in 'done' failed; do
        id="$kind-$terminal"
        case "$phase" in
          reopened) printf 'blocked [key=access]: reopened access\nneeds-decision [key=new-choice]: a new choice\nnote: more cleanup\n' >> "$home/state/$id.status" ;;
          resolved) printf 'resolved [key=access]: access granted\nresolved [key=new-choice]: answered\nnote: final cleanup\n' >> "$home/state/$id.status" ;;
        esac
      done
    done
    out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --json)
    printf '%s' "$out" | jq -e --argjson single "$single" --argjson mate "$mate" \
      --arg single_state "$single_state" --arg mate_state "$mate_state" '
      .tasks | length == 6 and all(.[];
        (.kind == "secondmate") as $persistent
        | (.hints.open_decisions | map(.key) | sort) == (if $persistent then $mate else $single end)
          and .current_state.state == (if $persistent then $mate_state else $single_state end)
          and .hints.blocked_event == (if $persistent then $mate else $single end | index("access") != null)
          and .hints.pending_decision == (if $persistent then $mate else $single end | any(. != "access")))
    ' >/dev/null || fail "$phase snapshot revived a completed decision or lost a current one: $out"
    out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --secondmate-home-summary)
    printf '%s' "$out" | jq -e --argjson single "$single" --argjson mate "$mate" '
      (.decisions_open | map({id,key}) | sort_by(.id,.key)) ==
        (([ ("ship-done","ship-failed","scout-done","scout-failed") as $id | $single[] | {id:$id,key:.} ]
          + [ ("secondmate-done","secondmate-failed") as $id | $mate[] | {id:$id,key:.} ]) | sort_by(.id,.key))
    ' >/dev/null || fail "$phase home summary revived a completed decision or lost a current one: $out"
  done
  pass "a completed scout's stale decision surfaces as a report pointer, not pending"
}

# The complementary safety property: a scout still PARKED at a decision (its last
# event is the needs-decision, it has not finished) DOES stay pending. The terminal
# clear must not over-fire on a live, undecided scout.
test_parked_scout_decision_stays_pending() {
  local home fakebin out
  home=$(make_home parked-scout)
  mkdir -p "$home/projects/scout-wt2"
  fm_write_meta "$home/state/parked-scout.meta" \
    "window=firstmate:fm-parked-scout" \
    "worktree=$home/projects/scout-wt2" \
    "project=firstmate" \
    "harness=claude" \
    "kind=scout" \
    "mode=scout"
  record_claude_idle "$home/state" parked-scout
  printf 'needs-decision [key=q1]: adopt approach A or B\n' > "$home/state/parked-scout.status"
  fakebin=$(make_fakebin "$home")
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --json)
  printf '%s' "$out" | jq -e '
    .tasks[] | select(.id == "parked-scout")
    | .hints.pending_decision == true
      and (.hints.open_decisions | length) == 1
      and .hints.open_decisions[0].key == "q1"
  ' >/dev/null || fail "a scout still parked at a decision must stay pending: $out"
  pass "a scout still parked at a decision stays pending (terminal clear does not over-fire)"
}

# The home summary carries one row per ship or scout so a parent on another host
# can count this home's ships against a project's CI slots and landing lag
# (bin/fm-project-capacity-lib.sh reads them from its summary cache).
test_home_summary_lists_ships_for_cross_host_capacity() {
  local home fakebin out
  home=$(make_home summary-ships)
  mkdir -p "$home/projects/alpha" "$home/projects/beta"
  cat > "$home/data/backlog.md" <<'EOF'
## In flight
- [ ] plain - Ship with no PR yet (repo: alpha) (kind: ship) (since 2026-07-11)
- [ ] ready - Ship with a ready PR (repo: alpha) (kind: ship) (since 2026-07-11)
- [ ] held - Ship waiting on the captain (repo: alpha) (kind: ship) (since 2026-07-11)
- [ ] scouting - A scout (repo: beta) (kind: scout) (since 2026-07-11)
- [ ] waiting - Ship blocked-by: upstream-fix (repo: alpha) (kind: ship) (since 2026-07-11)

## Queued

## Done
EOF
  fm_write_meta "$home/state/plain.meta" "window=firstmate:fm-plain" "worktree=$home/projects/alpha" \
    "project=$home/projects/alpha" "harness=claude" "kind=ship" "mode=no-mistakes" "yolo=off" "branch=fm/plain"
  fm_write_meta "$home/state/ready.meta" "window=firstmate:fm-ready" "worktree=$home/projects/alpha" \
    "project=$home/projects/alpha" "harness=claude" "kind=ship" "mode=no-mistakes" "yolo=on" \
    "pr=https://github.com/o/r/pull/7" "pr_at=1790000000"
  fm_write_meta "$home/state/held.meta" "window=firstmate:fm-held" "worktree=$home/projects/alpha" \
    "project=$home/projects/alpha" "harness=claude" "kind=ship" "mode=no-mistakes" "yolo=on" \
    "pr=https://github.com/o/r/pull/8" "pr_at=1790000100"
  fm_write_meta "$home/state/scouting.meta" "window=firstmate:fm-scouting" "worktree=$home/projects/beta" \
    "project=$home/projects/beta" "harness=claude" "kind=scout" "mode=scout"
  fm_write_meta "$home/state/waiting.meta" "window=firstmate:fm-waiting" "worktree=$home/projects/alpha" \
    "project=$home/projects/alpha" "harness=claude" "kind=ship" "mode=no-mistakes" "yolo=on" \
    "pr=https://github.com/o/r/pull/9" "pr_at=1790000200"
  FM_HOME="$home" bash "$ROOT/bin/fm-captain-hold.sh" hold held --reason "merge word" >/dev/null 2>&1 || true
  fakebin=$(make_fakebin "$home")
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --secondmate-home-summary)
  printf '%s' "$out" | jq -e '
    (.ships | length) == 5
    and ([.ships[] | select(.id == "plain")][0] | .project == "alpha" and .kind == "ship" and .pr == null and .yolo == "off" and .branch == "fm/plain")
    and ([.ships[] | select(.id == "ready")][0] | .branch == "")
    and ([.ships[] | select(.id == "ready")][0] | .pr == "https://github.com/o/r/pull/7" and .pr_at == 1790000000 and .yolo == "on"
      and .captain_held == false and .blocked == false)
    and ([.ships[] | select(.id == "held")][0] | .captain_held == true and .blocked == false)
    and ([.ships[] | select(.id == "waiting")][0] | .captain_held == false and .blocked == true)
    and ([.ships[] | select(.id == "scouting")][0] | .kind == "scout" and .project == "beta")
  ' >/dev/null || fail "the home summary must list each ship with its project, PR, ready time, yolo, captain hold and blocker: $out"
  pass "the home summary lists each ship so another host can count it toward CI slots and landing lag"
}

# Home-summary validity treats persistent secondmates as registered homes, not
# in-flight children. They have no backlog rows, so they must not produce
# unowned_current or terminal_in_flight. Ordinary crew/ship metas still do.
test_home_summary_excludes_secondmate_from_child_inventory() {
  local home fakebin out
  home=$(make_home summary-secondmate-only)
  mkdir -p "$home/secondmate-home" "$home/projects/unowned" "$home/projects/terminal"
  cat > "$home/data/backlog.md" <<'EOF'
## In flight

## Queued

## Done
EOF
  fm_write_meta "$home/state/mate.meta" \
    "window=firstmate:fm-mate" \
    "worktree=$home/secondmate-home" \
    "project=$home/secondmate-home" \
    "harness=codex" \
    "kind=secondmate" \
    "mode=secondmate" \
    "home=$home/secondmate-home" \
    "projects=alpha"
  printf 'working: watching delegated scope\n' > "$home/state/mate.status"
  fakebin=$(make_fakebin "$home")
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --secondmate-home-summary)
  printf '%s' "$out" | jq -e '
    .schema == "fm-secondmate-home-summary.v1"
      and .valid == true
      and .reason == null
      and .invalidity == {kind:null,ids:[]}
      and (.invalidity.kind != "unowned_current")
      and (.invalidity.kind != "terminal_in_flight")
  ' >/dev/null || fail "secondmate-only home with a clean backlog must be VALID: $out"

  cat > "$home/data/backlog.md" <<'EOF'
## In flight
- [ ] mate - Registered secondmate home (repo: alpha) (kind: secondmate) (since 2026-07-11)

## Queued

## Done
EOF
  printf 'done: delegated scope complete\n' > "$home/state/mate.status"
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --secondmate-home-summary)
  printf '%s' "$out" | jq -e '
    .valid == true
      and .reason == null
      and .invalidity == {kind:null,ids:[]}
      and (.invalidity.kind != "terminal_in_flight")
  ' >/dev/null || fail "terminal secondmate with a matching in-flight row must not produce terminal_in_flight: $out"

  fm_write_meta "$home/state/unowned-ship.meta" \
    "window=firstmate:fm-unowned-ship" \
    "worktree=$home/projects/unowned" \
    "project=alpha" \
    "harness=claude" \
    "kind=ship" \
    "mode=no-mistakes"
  record_claude_idle "$home/state" unowned-ship
  printf 'needs-decision [key=unowned-ship]: choose a route\n' > "$home/state/unowned-ship.status"
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --secondmate-home-summary)
  printf '%s' "$out" | jq -e '
    .valid == false
      and .invalidity == {kind:"unowned_current",ids:["unowned-ship"]}
      and (.reason | contains("unowned-ship=parked"))
      and (.reason | contains("mate=") | not)
  ' >/dev/null || fail "ordinary unowned ship must still produce unowned_current without listing the secondmate: $out"

  rm -f "$home/state/unowned-ship.meta" "$home/state/unowned-ship.status"
  cat > "$home/data/backlog.md" <<'EOF'
## In flight
- [ ] terminal-ship - Done child still in flight (repo: alpha) (kind: ship) (since 2026-07-11)

## Queued

## Done
EOF
  fm_write_meta "$home/state/terminal-ship.meta" \
    "window=firstmate:fm-terminal-ship" \
    "worktree=$home/projects/terminal" \
    "project=alpha" \
    "harness=claude" \
    "kind=ship" \
    "mode=no-mistakes"
  record_claude_idle "$home/state" terminal-ship
  printf 'failed: stopped\n' > "$home/state/terminal-ship.status"
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --secondmate-home-summary)
  printf '%s' "$out" | jq -e '
    .valid == false
      and .invalidity == {kind:"terminal_in_flight",ids:["terminal-ship"]}
      and (.reason | contains("terminal-ship=failed"))
      and (.reason | contains("mate=") | not)
  ' >/dev/null || fail "ordinary terminal in-flight ship must still produce terminal_in_flight without listing the secondmate: $out"
  # The alarm's grace period for a done child counts from the done line, so the endpoint row carries its age.
  printf 'done [at=%s]: ready\n' "$(( $(date +%s) - 5000 ))" > "$home/state/terminal-ship.status"
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --secondmate-home-summary)
  printf '%s' "$out" | jq -e '
    .invalidity == {kind:"terminal_in_flight",ids:["terminal-ship"]}
      and any(.endpoints[]; .id == "terminal-ship" and .state == "done"
                and (.age_seconds | type) == "number" and .age_seconds >= 5000 and .age_seconds < 5600)
  ' >/dev/null || fail "a done endpoint must carry the age of its done line: $out"
  # The alarm counts a child's recent status write as the mate's activity, so each row carries the write time.
  printf '%s' "$out" | jq -e --argjson now "$(date +%s)" '
    any(.endpoints[]; .id == "terminal-ship" and (.status_write_epoch | type) == "number"
          and .status_write_epoch >= $now - 60 and .status_write_epoch <= $now + 5)
  ' >/dev/null || fail "an endpoint row must carry its status file's write time: $out"
  TZ=UTC touch -t "$(date -u -r "$(( $(date +%s) - 10800 ))" +%Y%m%d%H%M.%S 2>/dev/null || date -u -d "@$(( $(date +%s) - 10800 ))" +%Y%m%d%H%M.%S)" "$home/state/terminal-ship.status"
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --secondmate-home-summary)
  printf '%s' "$out" | jq -e --argjson now "$(date +%s)" '
    any(.endpoints[]; .id == "terminal-ship" and .status_write_epoch < $now - 10000 and .status_write_epoch > $now - 11000)
  ' >/dev/null || fail "an endpoint row must follow the status file's write time, not the snapshot time: $out"
  pass "home-summary excludes kind=secondmate from unowned_current and terminal_in_flight"
}

# A done child is waiting on merge only with a meta PR and the merge poll
# fm-pr-check.sh arms for it; every weaker case still flags terminal_in_flight.
test_home_summary_done_child_with_pr_is_waiting_on_merge() {
  local home fakebin out
  local pr_url=https://github.com/example/alpha/pull/4619
  local pr_head=0123456789abcdef0123456789abcdef01234567
  home=$(make_home summary-waiting-on-merge)
  mkdir -p "$home/projects/waiting"
  fakebin=$(make_fakebin "$home")
  cat > "$home/data/backlog.md" <<'EOF'
## In flight
- [ ] pr-ship - Done child awaiting merge (repo: alpha) (kind: ship) (since 2026-07-11)

## Queued

## Done
EOF
  write_pr_ship_meta() {
    fm_write_meta "$home/state/pr-ship.meta" \
      "window=firstmate:fm-pr-ship" \
      "worktree=$home/projects/waiting" \
      "project=alpha" \
      "harness=claude" \
      "kind=ship" \
      "mode=no-mistakes" \
      "$@"
  }
  assert_terminal() {
    out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --secondmate-home-summary)
    printf '%s' "$out" | jq -e '
      .valid == false
        and .invalidity == {kind:"terminal_in_flight",ids:["pr-ship"]}
        and .counts.waiting_on_merge == 0
    ' >/dev/null || fail "$1: $out"
  }
  record_claude_idle "$home/state" pr-ship

  # Meta PR without an armed merge poll still flags.
  write_pr_ship_meta "pr=$pr_url" "pr_head=$pr_head"
  printf 'done: PR %s checks green\n' "$pr_url" > "$home/state/pr-ship.status"
  assert_terminal "done child with a meta PR but no armed merge poll must still produce terminal_in_flight"

  # Arm the merge poll through the product path that records a ready PR.
  cat > "$fakebin/gh" <<SH
#!/usr/bin/env bash
case "\$*" in
  *headRefOid*) printf '%s\\n' "$pr_head" ;;
  *isDraft*) printf '{"isDraft":false}\\n' ;;
  *) exit 1 ;;
esac
SH
  chmod +x "$fakebin/gh"
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$ROOT/bin/fm-pr-check.sh" pr-ship "$pr_url" 2>&1) \
    || fail "fixture PR registration failed: $out"
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --secondmate-home-summary)
  printf '%s' "$out" | jq -e --arg pr "$pr_url" '
    .valid == true
      and .invalidity.kind == null
      and .counts.waiting_on_merge == 1
      and .waiting_on_merge == [{id:"pr-ship",pr:$pr}]
  ' >/dev/null || fail "done child with a meta PR and an armed merge poll must be valid and waiting on merge: $out"

  # A poll check the watcher would refuse is not an armed poll.
  cp "$home/state/pr-ship.check.sh" "$TMP_ROOT/pr-ship.check.sh.armed"
  printf '\n' >> "$home/state/pr-ship.check.sh"
  assert_terminal "done child whose merge poll check was altered must still produce terminal_in_flight"
  cat "$TMP_ROOT/pr-ship.check.sh.armed" > "$home/state/pr-ship.check.sh"

  # A PR URL only in the status log does not qualify, even with an armed poll.
  write_pr_ship_meta
  printf 'working: opened PR %s\ndone: complete\n' "$pr_url" > "$home/state/pr-ship.status"
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --json)
  printf '%s' "$out" | jq -e --arg pr "$pr_url" '
    .tasks[] | select(.id == "pr-ship") | .pr.url == $pr and .pr.source == "status_event"
  ' >/dev/null || fail "fixture must record the PR from the status log only: $out"
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --secondmate-home-summary)
  printf '%s' "$out" | jq -e '.counts.waiting_on_merge == 0' >/dev/null \
    || fail "a status-line PR only must not count as waiting on merge: $out"

  # A pre-validation done with no run ever started still flags.
  printf 'done: complete\n' > "$home/state/pr-ship.status"
  assert_terminal "pre-validation done child with no run must still produce terminal_in_flight"

  # CI-ready done with no PR armed poll and a stale meta PR still flags (finished, never closed).
  write_pr_ship_meta "pr=$pr_url" "pr_head=$pr_head"
  printf 'done: PR %s checks green\n' "$pr_url" > "$home/state/pr-ship.status"
  rm -f "$home/state/pr-ship.check.sh"
  assert_terminal "finished done child without an armed merge poll must still produce terminal_in_flight"

  # A failed child flags even with a meta PR and an armed poll.
  write_pr_ship_meta "pr=$pr_url" "pr_head=$pr_head"
  printf 'failed: stopped\n' > "$home/state/pr-ship.status"
  assert_terminal "failed child with a PR must still produce terminal_in_flight"
  unset -f write_pr_ship_meta assert_terminal
  pass "home-summary treats a done child as waiting on merge only with a meta PR and an armed merge poll"
}

# A done ship parked on another home's merger (PR 146) is consistent with its
# in-flight item; a done child with no PR, or a PR handed to no one, still flags.
test_home_summary_parked_handoff_is_consistent() {
  local home fakebin out other
  local pr_url=https://github.com/example/alpha/pull/4620
  home=$(make_home summary-parked-handoff)
  mkdir -p "$home/projects/parked"
  fakebin=$(make_fakebin "$home")
  cat > "$home/data/backlog.md" <<'EOF'
## In flight
- [ ] parked-ship - Parked on a handoff (repo: alpha) (kind: ship) (since 2026-07-11)

## Queued

## Done
EOF
  write_parked_meta() {
    fm_write_meta "$home/state/parked-ship.meta" \
      "window=firstmate:fm-parked-ship" "worktree=$home/projects/parked" \
      "project=alpha" "harness=claude" "kind=ship" "mode=no-mistakes" "$@"
  }
  assert_parked() {
    out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --secondmate-home-summary)
    printf '%s' "$out" | jq -e "$1" >/dev/null || fail "$2: $out"
  }
  record_claude_idle "$home/state" parked-ship
  printf 'done [at=1000]: PR %s checks green\n' "$pr_url" > "$home/state/parked-ship.status"
  write_parked_meta "pr=$pr_url" "pr_head=0123456789abcdef0123456789abcdef01234567"

  other='.valid == false and .invalidity == {kind:"terminal_in_flight",ids:["parked-ship"]}'
  assert_parked "$other" "a PR handed to no one must still flag"

  printf '%s\n' "$pr_url" > "$home/state/parked-ship.merge-handoff"
  assert_parked '.valid == true and .invalidity.kind == null' "a handed-off, parked item must be consistent"
  assert_parked ".counts.waiting_on_merge == 1 and .waiting_on_merge == [{id:\"parked-ship\",pr:\"$pr_url\"}]" \
    "a parked item must be listed as waiting on merge"

  write_parked_meta
  printf 'done [at=1000]: complete\n' > "$home/state/parked-ship.status"
  assert_parked "$other" "a done child with no PR must still flag"
  unset -f write_parked_meta assert_parked
  pass "home-summary treats a parked handed-off item as consistent"
}

# FLEET-153: a done ship parked as a ready branch (ready_branch= and no pr=) is not terminal_in_flight
# and counts as waiting; a done child with a PR or neither still flags.
test_home_summary_ready_branch_waiting_is_declared_wait() {
  local home fakebin out
  home=$(make_home summary-ready-branch)
  mkdir -p "$home/projects/ready"
  fakebin=$(make_fakebin "$home")
  cat > "$home/data/backlog.md" <<'EOF'
## In flight
- [ ] ready-ship - Parked ready branch (repo: alpha) (kind: ship) (since 2026-07-11)

## Queued

## Done
EOF
  write_ready_meta() {
    fm_write_meta "$home/state/ready-ship.meta" \
      "window=firstmate:fm-ready-ship" "worktree=$home/projects/ready" \
      "project=alpha" "harness=claude" "kind=ship" "mode=no-mistakes" "$@"
  }
  assert_ready() {
    out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --secondmate-home-summary)
    printf '%s' "$out" | jq -e "$1" >/dev/null || fail "$2: $out"
  }
  record_claude_idle "$home/state" ready-ship
  printf 'done [at=1000]: branch fm/ready-ship pushed, no PR\n' > "$home/state/ready-ship.status"
  write_ready_meta "ready_branch=fm/ready-ship"
  assert_ready '.valid == true and .invalidity.kind == null
    and .waiting_on_merge == [{id:"ready-ship",pr:null,ready_branch:true}]' \
    "a ready branch with no PR must be waiting, not terminal_in_flight"
  write_ready_meta "ready_branch=fm/ready-ship" "pr=https://github.com/example/alpha/pull/4621"
  assert_ready '.invalidity.kind == "terminal_in_flight"' \
    "a ready branch with a PR must still flag"
  write_ready_meta
  assert_ready '.invalidity.kind == "terminal_in_flight"' \
    "a done child with neither must still flag"
  unset -f write_ready_meta assert_ready
  pass "home-summary marks a parked ready branch as waiting"
}

# A done lane whose own backlog row carries a current external dispatch hold is a
# declared wait (listed in waiting_on_merge), not terminal_in_flight.
test_home_summary_external_hold_done_is_declared_wait() {
  local home fakebin out
  home=$(make_home summary-external-hold)
  mkdir -p "$home/projects/held"
  fakebin=$(make_fakebin "$home")
  write_held_backlog() {
    cat > "$home/data/backlog.md" <<EOF
## In flight
- [ ] held-ship - Held ship (repo: alpha) (kind: ship) (since 2026-07-11)$1

## Queued

## Done
EOF
  }
  assert_held() {
    out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --secondmate-home-summary)
    printf '%s' "$out" | jq -e "$1" >/dev/null || fail "$2: $out"
  }
  fm_write_meta "$home/state/held-ship.meta" \
    "window=firstmate:fm-held-ship" "worktree=$home/projects/held" \
    "project=alpha" "harness=claude" "kind=ship" "mode=no-mistakes"
  record_claude_idle "$home/state" held-ship
  printf 'done [at=1000]: complete\n' > "$home/state/held-ship.status"
  local flagged='.valid == false and .invalidity == {kind:"terminal_in_flight",ids:["held-ship"]}'

  write_held_backlog ""
  assert_held "$flagged" "done with no hold must still flag"

  write_held_backlog " (hold: waits on PC-1 landing) (hold-kind: external)"
  assert_held '.valid == true and .invalidity.kind == null and .counts.waiting_on_merge == 1
    and .waiting_on_merge == [{id:"held-ship",pr:null,hold_kind:"external"}]' \
    "done with an external hold must be a declared wait"

  write_held_backlog " (hold: waits on PC-1 landing) (hold-kind: external) (hold-until: 2999-01-01)"
  assert_held '.valid == true and .counts.waiting_on_merge == 1' "a future hold-until must still exempt"

  write_held_backlog " (hold: waits on PC-1 landing) (hold-kind: external) (hold-until: 2020-01-01)"
  assert_held "$flagged"' and .counts.waiting_on_merge == 0' "an expired hold-until must still flag"

  write_held_backlog " (hold: choose a route) (hold-kind: captain)"
  assert_held "$flagged" "a captain hold must not exempt"

  write_held_backlog " (hold: waits on PC-1 landing) (hold-kind: external)"
  printf 'failed [at=1000]: stopped\n' > "$home/state/held-ship.status"
  assert_held "$flagged" "a failed lane with an external hold must still flag"
  unset -f write_held_backlog assert_held
  pass "home-summary exempts a done lane with a current external hold as a declared wait"
}

# A held in-flight item with no child that declares an external wait is counted in
# counts.external_wait_in_flight so the silent-mate alarm does not treat it as silent work.
test_home_summary_external_wait_in_flight_is_counted() {
  local home fakebin out
  home=$(make_home summary-external-wait)
  fakebin=$(make_fakebin "$home")
  write_wait_backlog() {
    cat > "$home/data/backlog.md" <<EOF
## In flight
- [ ] wait-item - Wait item (repo: alpha) (kind: ship) (since 2026-07-11)$1

## Queued

## Done
EOF
  }
  assert_wait() {
    out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --secondmate-home-summary)
    printf '%s' "$out" | jq -e "$1" >/dev/null || fail "$2: $out"
  }
  write_wait_backlog " (hold: open part 1 when a place frees) (hold-kind: external)"
  assert_wait '.counts.in_flight == 1 and .counts.external_wait_in_flight == 1' "an undated external hold is a declared wait"
  write_wait_backlog " (hold: open part 1) (hold-kind: external) (hold-until: 2999-01-01)"
  assert_wait '.counts.external_wait_in_flight == 1' "a future hold-until is a declared wait"
  write_wait_backlog " (hold: open part 1) (hold-kind: external) (hold-until: 2020-01-01)"
  assert_wait '.counts.external_wait_in_flight == 0' "an expired hold-until is not a wait"
  write_wait_backlog " (hold: choose a route) (hold-kind: captain)"
  assert_wait '.counts.external_wait_in_flight == 0' "a captain hold is not an external wait"
  write_wait_backlog ""
  assert_wait '.counts.external_wait_in_flight == 0' "an unheld item is not a wait"
  mkdir -p "$home/projects/wait"
  fm_write_meta "$home/state/wait-item.meta" \
    "window=firstmate:fm-wait-item" "worktree=$home/projects/wait" \
    "project=alpha" "harness=claude" "kind=ship" "mode=no-mistakes"
  printf 'working [at=1000]: building\n' > "$home/state/wait-item.status"
  write_wait_backlog " (hold: open part 1 when a place frees) (hold-kind: external)"
  assert_wait '.counts.in_flight == 1 and .counts.external_wait_in_flight == 0
    and any(.endpoints[]; .id == "wait-item")' "an external hold with a child is live work, not a wait"
  unset -f write_wait_backlog assert_wait
  pass "home-summary counts held in-flight external waits"
}

# FLEET: an in-flight item that waits until a future time (a held backlog item with hold-until
# ahead, or a child whose own latest line is paused with an until time ahead) is counted in
# counts.dated_wait_in_flight, and a paused child also in counts.dated_wait_child_holds, so the
# silent-mate alarm does not read the wait as silent work. A past or absent time is not a wait.
test_home_summary_dated_wait_in_flight_is_counted() {
  local home fakebin out
  home=$(make_home summary-dated-wait)
  fakebin=$(make_fakebin "$home")
  write_dated_backlog() {
    cat > "$home/data/backlog.md" <<EOF
## In flight
- [ ] dated-item - Dated item (repo: alpha) (kind: ship) (since 2026-07-11)$1

## Queued

## Done
EOF
  }
  assert_dated() {
    out=$(PATH="$fakebin:$PATH" FM_HOME="$home" FM_SNAPSHOT_NOW=2026-12-11T14:00:00Z "$SNAPSHOT" --secondmate-home-summary)
    printf '%s' "$out" | jq -e "$1" >/dev/null || fail "$2: $out"
  }
  write_dated_backlog " (hold: audit waits for the copy) (hold-kind: time) (hold-until: 2026-12-18)"
  assert_dated '.counts.in_flight == 1 and .counts.dated_wait_in_flight == 1 and .counts.dated_wait_child_holds == 0' \
    "a held item with hold-until ahead is a dated wait"
  write_dated_backlog " (hold: audit waits for the copy) (hold-kind: time) (hold-until: 2026-12-10)"
  assert_dated '.counts.in_flight == 1 and .counts.dated_wait_in_flight == 0' "a past hold-until is not a wait"
  write_dated_backlog " (hold: audit waits for the copy) (hold-kind: time)"
  assert_dated '.counts.dated_wait_in_flight == 0' "a held item with no hold-until is not a dated wait"
  write_dated_backlog " (hold: choose a route) (hold-kind: captain) (hold-until: 2026-12-18)"
  assert_dated '.counts.dated_wait_in_flight == 0' "a captain hold is not a dated wait"
  write_dated_backlog " (hold: waits on the vendor) (hold-kind: external) (hold-until: 2026-12-18)"
  assert_dated '.counts.in_flight == 1 and .counts.external_wait_in_flight == 1 and .counts.dated_wait_in_flight == 0' \
    "an external hold with hold-until ahead is counted once, as an external wait"
  write_dated_backlog ""
  mkdir -p "$home/projects/dated"
  fm_write_meta "$home/state/dated-item.meta" \
    "window=firstmate:fm-dated-item" "worktree=$home/projects/dated" \
    "project=alpha" "harness=claude" "kind=ship" "mode=no-mistakes"
  record_claude_idle "$home/state" dated-item
  printf 'paused [at=1000]: waiting on the copy; until 2026-12-18T00:00Z\n' > "$home/state/dated-item.status"
  assert_dated '.counts.in_flight == 1 and .counts.child_holds == 1 and .counts.dated_wait_in_flight == 1
    and .counts.dated_wait_child_holds == 1' "a child paused with an until time ahead is a dated wait"
  printf 'paused [at=1000]: waiting on the copy; until 2026-12-10T00:00Z\n' > "$home/state/dated-item.status"
  assert_dated '.counts.child_holds == 1 and .counts.dated_wait_in_flight == 0 and .counts.dated_wait_child_holds == 0' \
    "a child paused with a past until time is not a wait"
  printf 'paused [until=2026-12-18T00:00Z] [at=1000]: waiting on the copy\n' > "$home/state/dated-item.status"
  assert_dated '.counts.dated_wait_in_flight == 1 and .counts.dated_wait_child_holds == 1' \
    "a child paused with an until tag ahead is a dated wait"
  printf 'paused [until=2026-12-10T00:00Z] [at=1000]: waiting on the copy\n' > "$home/state/dated-item.status"
  assert_dated '.counts.dated_wait_in_flight == 0' "a child paused with a past until tag is not a wait"
  printf 'paused [at=1000]: waiting on the copy; see [until=2026-12-18T00:00Z]\n' > "$home/state/dated-item.status"
  assert_dated '.counts.dated_wait_in_flight == 0' "an until tag after the first colon is not a dated wait"
  printf 'paused [at=1000]: waiting on the copy\n' > "$home/state/dated-item.status"
  assert_dated '.counts.dated_wait_in_flight == 0' "a child paused with no until time is not a dated wait"
  printf 'working [at=1000]: building; until 2026-12-18T00:00Z\n' > "$home/state/dated-item.status"
  assert_dated '.counts.dated_wait_in_flight == 0' "a working child is not a dated wait"
  write_dated_backlog " (hold: audit waits for the copy) (hold-kind: time) (hold-until: 2026-12-18)"
  fm_write_meta "$home/state/dated-item.meta" \
    "window=firstmate:fm-dated-item" "worktree=$home/projects/dated" \
    "project=alpha" "harness=claude" "kind=ship" "mode=no-mistakes" "ready_branch=fm/dated-item"
  printf 'done [at=1000]: branch fm/dated-item pushed, no PR\n' > "$home/state/dated-item.status"
  assert_dated '.valid == true and .counts.in_flight == 1 and .counts.waiting_on_merge == 1
    and .counts.dated_wait_in_flight == 0' \
    "a held item with hold-until ahead whose child waits on merge is counted once, as waiting on merge"
  unset -f write_dated_backlog assert_dated
  pass "home-summary counts dated in-flight waits"
}

# The holds array is capped (FM_SNAPSHOT_SECONDMATE_QUEUED) while counts.holds is not, so
# counts.child_holds carries the untruncated child-state hold count the alarm reads.
test_home_summary_child_holds_count_survives_truncation() {
  local home fakebin out n
  home=$(make_home summary-child-holds)
  fakebin=$(make_fakebin "$home")
  write_child_holds_backlog() {
    {
      printf '## In flight\n%s\n## Queued\n' "$1"
      for n in 1 2 3; do
        printf -- '- [ ] held-%s - Held %s (repo: alpha) (kind: ship) (hold: waits on PC-1) (hold-kind: external)\n' "$n" "$n"
      done
      printf '\n## Done\n'
    } > "$home/data/backlog.md"
  }
  write_child_holds_backlog ""
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" FM_SNAPSHOT_SECONDMATE_QUEUED=2 "$SNAPSHOT" --secondmate-home-summary)
  printf '%s' "$out" | jq -e '.counts.holds == 3 and (.holds | length) == 2
    and all(.holds[]; .source == "backlog") and .counts.child_holds == 0' >/dev/null \
    || fail "truncated backlog-only holds must report child_holds 0: $out"

  mkdir -p "$home/projects/parked"
  write_child_holds_backlog '- [ ] parked-ship - Parked child (repo: alpha) (kind: ship) (since 2026-07-11)
'
  fm_write_meta "$home/state/parked-ship.meta" \
    "window=firstmate:fm-parked-ship" "worktree=$home/projects/parked" \
    "project=alpha" "harness=claude" "kind=ship" "mode=no-mistakes"
  record_claude_idle "$home/state" parked-ship
  printf 'needs-decision [key=route]: choose a route\n' > "$home/state/parked-ship.status"
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" FM_SNAPSHOT_SECONDMATE_QUEUED=2 "$SNAPSHOT" --secondmate-home-summary)
  printf '%s' "$out" | jq -e '.counts.holds == 4 and (.holds | length) == 2
    and all(.holds[]; .source == "backlog") and .counts.child_holds == 1' >/dev/null \
    || fail "a child-state hold truncated out of the holds array must still count in child_holds: $out"
  unset -f write_child_holds_backlog
  pass "home-summary counts child-state holds separately from truncated backlog holds"
}

# Queue depth and age are untruncated counts: the queued array is capped and newest-first, so the
# alarm cannot read the oldest row from it. A held row is waiting, not stale, and counts only in queued.
test_home_summary_queue_counts_survive_truncation() {
  local home fakebin out n
  home=$(make_home summary-queue-counts)
  fakebin=$(make_fakebin "$home")
  {
    printf '## In flight\n\n## Queued\n'
    for n in 1 2 3; do
      printf -- '- [ ] new-%s - New %s (repo: alpha) (kind: ship) (since 2026-11-1%s)\n' "$n" "$n" "$n"
    done
    printf -- '- [ ] old-1 - Old (repo: alpha) (kind: ship) (since 2026-10-02)\n'
    printf -- '- [ ] held-old - Held old (repo: alpha) (kind: ship) (since 2026-09-01) (hold: waits on PC-1) (hold-kind: external)\n'
    printf -- '- [ ] reason-only - Reason only (repo: alpha) (kind: ship) (since 2026-08-01) (hold: waits on vendor)\n'
    printf -- '- [ ] undated - Undated (repo: alpha) (kind: ship)\n'
    printf '\n## Done\n'
  } > "$home/data/backlog.md"
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" FM_SNAPSHOT_SECONDMATE_QUEUED=2 "$SNAPSHOT" --secondmate-home-summary)
  printf '%s' "$out" | jq -e '.counts.queued == 7 and (.queued | length) == 2
    and .counts.queued_unheld == 5 and .counts.queued_oldest_since == "2026-10-02"' >/dev/null \
    || fail "queued_unheld and queued_oldest_since must cover every unheld row, not the capped array: $out"
  printf '## In flight\n\n## Queued\n- [ ] undated - Undated (repo: alpha) (kind: ship)\n\n## Done\n' > "$home/data/backlog.md"
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --secondmate-home-summary)
  printf '%s' "$out" | jq -e '.counts.queued_unheld == 1 and .counts.queued_oldest_since == null' >/dev/null \
    || fail "an undated queue has no oldest date: $out"
  pass "home-summary counts unheld queued rows and their oldest filing date past the cap"
}

# The stream surface lists every in-flight and queued row (not the capped queued array) with its `band:` line, and
# marks which queued rows could start now: no hold, no unresolved blocker, no hold-until after today.
test_home_summary_stream_rows() {
  local home fakebin out
  home=$(make_home summary-stream-rows)
  fakebin=$(make_fakebin "$home")
  {
    printf '## In flight\n'
    printf -- '- [ ] top-live - Top live (repo: alpha) (kind: ship) (since 2026-12-01)\n  band: 0: Wolverine, number one\n'
    printf -- '- [ ] top-finished - Top finished (repo: alpha) (kind: ship) (since 2026-12-01)\n  band: 0: Wolverine\n'
    printf -- '- [ ] top-gone - Top gone (repo: alpha) (kind: ship) (since 2026-12-01)\n  band: 0: Wolverine\n'
    printf -- '- [ ] top-remote - Top remote (repo: alpha) (kind: ship) (since 2026-12-01)\n  band: 0: Wolverine\n'
    printf -- '- [ ] top-orphan - Top orphan (repo: alpha) (kind: ship) (since 2026-12-01)\n  band: 0: Wolverine\n'
    printf -- '- [ ] other-scout - Other scout (repo: alpha) (kind: scout) (since 2026-12-01)\n'
    printf -- '- [ ] other-sec - Other security (repo: alpha) (kind: ship) (since 2026-12-01)\n'
    printf '\n## Queued\n'
    printf -- '- [ ] top-ready - Top ready (repo: alpha) (kind: ship) (since 2026-12-02)\n  source: lee\n  band: 0: Wolverine, number one\n'
    printf -- '- [ ] top-held - Top held (repo: alpha) (kind: ship) (since 2026-12-02) (hold: waits on PC-1) (hold-kind: external)\n  band: 0: Wolverine\n'
    printf -- '- [ ] top-dated - Top dated (repo: alpha) (kind: ship) (since 2026-12-02) (hold-until: 2999-01-01)\n  band: 0: Wolverine\n'
    printf -- '- [ ] top-blocked - Top blocked (repo: alpha) (kind: ship) (since 2026-12-02) blocked-by: top-live - waits\n  band: 0: Wolverine\n'
    printf -- '- [ ] other-1 - Other (repo: alpha) (kind: ship) (since 2026-12-03)\n'
    printf '\n## Done\n'
  } > "$home/data/backlog.md"
  fm_write_meta "$home/state/top-live.meta" "window=firstmate:fm-top-live" "project=alpha" "harness=claude" "kind=ship"
  record_claude_idle "$home/state" top-live
  mkdir -p "$home/projects/top-finished"
  fm_write_meta "$home/state/top-finished.meta" "window=firstmate:fm-top-finished" "worktree=$home/projects/top-finished" \
    "project=alpha" "harness=claude" "kind=ship"
  record_claude_idle "$home/state" top-finished
  printf 'done [at=%s]: finished\n' "$(( $(date +%s) - 5000 ))" > "$home/state/top-finished.status"
  fm_write_meta "$home/state/top-gone.meta" "window=firstmate:fm-top-gone" "project=alpha" "harness=claude" "kind=ship"
  fm_write_meta "$home/state/other-scout.meta" "window=firstmate:fm-other-scout" "project=alpha" "harness=claude" "kind=scout"
  fm_write_meta "$home/state/other-sec.meta" "window=firstmate:fm-other-sec" "project=alpha" "harness=claude" "kind=ship"
  mkdir -p "$home/data/other-sec"
  printf '# Setup\nPR drain: security\n' > "$home/data/other-sec/brief.md"
  fm_write_meta "$home/state/top-remote.meta" "remote_host=fixture.invalid" "remote_backend=tmux" "project=alpha" "harness=claude" "kind=ship"
  cat > "$fakebin/tmux-real" < "$fakebin/tmux"
  # shellcheck disable=SC2016 # The wrapper's own arguments expand when it runs.
  printf '#!/usr/bin/env bash\n[ "${1:-}" = list-windows ] && { "%s/tmux-real" "$@" | grep -v fm-top-gone; exit 0; }\nexec "%s/tmux-real" "$@"\n' \
    "$fakebin" "$fakebin" > "$fakebin/tmux"
  chmod +x "$fakebin/tmux-real"
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" FM_SNAPSHOT_SECONDMATE_QUEUED=1 "$SNAPSHOT" --secondmate-home-summary)
  printf '%s' "$out" | jq -e '(.stream.rows | map({(.id): .}) | add) as $r
    | .stream.total == 12 and .stream.truncated == false and (.queued | length) == 1
    and $r["other-scout"].kind == "scout" and $r["other-scout"].drain_class == null
    and $r["other-sec"].kind == "ship" and $r["other-sec"].drain_class == "security" and $r["top-live"].drain_class == null
    and $r["top-live"].state == "in_flight" and $r["top-live"].band == "0: Wolverine, number one" and $r["top-live"].live == true
    and $r["top-finished"].live == false and $r["top-gone"].live == false and $r["top-orphan"].live == false
    and $r["top-remote"].live == true
    and $r["top-ready"].startable == true and $r["top-ready"].band == "0: Wolverine, number one"
    and $r["top-held"].startable == false and $r["top-dated"].startable == false and $r["top-blocked"].startable == false
    and $r["other-1"].startable == true and $r["other-1"].band == null' >/dev/null \
    || fail "stream rows must list every row with band and startable, past the queued cap: $out"
  pass "home-summary stream rows carry band, startable and live for every in-flight or queued row"
}

# A row checked off in place under Queued or In flight is finished, as tasks-axi reads it, so the stream never offers it
# as startable to the top-stream guard; an open top row beside it stays startable, so the guard still refuses on it.
test_home_summary_stream_rows_skip_checked() {
  local home fakebin out
  home=$(make_home summary-stream-checked)
  fakebin=$(make_fakebin "$home")
  # A missing backlog is unknown, never an authoritative empty stream.
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --secondmate-home-summary)
  printf '%s' "$out" | jq -e '.valid == false and .invalidity.kind == "missing_backlog" and .state == "unknown"' >/dev/null \
    || fail "a missing backlog must make the summary invalid, not an empty stream: $out"
  {
    printf '## In flight\n'
    printf -- '- [x] top-flight-done - Top finished in place (repo: alpha) (kind: ship) (merged 2026-12-16)\n  band: 0\n'
    printf '\n## Queued\n'
    printf -- '- [x] top-merged - Top merged (repo: alpha) (kind: ship) (priority: 0) (merged 2026-12-16)\n  band: 0\n'
    printf -- '- [x] scout-reported - Scout reported data/scout-reported/report.md (repo: alpha) (kind: scout) (reported 2026-12-16)\n'
    printf -- '- [ ] after-merged - Waits on the merged row (repo: alpha) (kind: ship) blocked-by: top-merged - stacks on it\n'
    printf -- '- [ ] top-open - Top open (repo: alpha) (kind: ship) (since 2026-12-02)\n  band: 0\n'
    printf '\n## Done\n'
  } > "$home/data/backlog.md"
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --secondmate-home-summary)
  printf '%s' "$out" | jq -e '(.stream.rows | map({(.id): .}) | add) as $r
    | .stream.total == 2 and ($r | has("top-merged") | not) and ($r | has("scout-reported") | not)
    and ($r | has("top-flight-done") | not)
    and $r["top-open"].startable == true and $r["after-merged"].startable == true
    and ([.queued[].id] | index("top-merged") == null and index("scout-reported") == null)' >/dev/null \
    || fail "checked rows must leave the stream and the queue, and an open top row must stay startable: $out"
  pass "home-summary stream rows skip rows checked off in place and keep an open top row startable"
}

# Backlog of N queued rows with long ids and a band line each, built in one awk pass.
write_stream_backlog() {  # <home> <rows> <id-pad> <band-pad>
  awk -v n="$2" -v idpad="$3" -v bandpad="$4" 'BEGIN {
    pad_id = sprintf("%" idpad "s", ""); gsub(/ /, "x", pad_id)
    pad_band = sprintf("%" bandpad "s", ""); gsub(/ /, "y", pad_band)
    print "## In flight\n\n## Queued"
    for (i = 1; i <= n; i++) printf "- [ ] row-%d-%s - Row (repo: alpha) (kind: ship) (since 2026-12-02)\n  band: %s %d\n", i, pad_id, pad_band, i
    print "\n## Done"
  }' > "$1/data/backlog.md"
}

# Up to 1000 stream rows fit whole; past that the surface keeps the first 1000 and says it is truncated,
# so the alarm never reads a cut list as whole. A backlog of 401 rows (the Navigator, FLEET-974) is whole.
test_home_summary_stream_rows_truncate() {
  local home fakebin out
  home=$(make_home summary-stream-truncate)
  fakebin=$(make_fakebin "$home")
  write_stream_backlog "$home" 401 4 4
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --secondmate-home-summary)
  printf '%s' "$out" | jq -e '.stream.total == 401 and .stream.truncated == false and (.stream.rows | length) == 401' >/dev/null \
    || fail "a stream of 401 rows must be whole: $(printf '%s' "$out" | jq -c '[.stream.total,.stream.truncated]')"
  write_stream_backlog "$home" 1001 4 4
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --secondmate-home-summary)
  printf '%s' "$out" | jq -e '.stream.total == 1001 and .stream.truncated == true and (.stream.rows | length) == 1000' >/dev/null \
    || fail "a stream past 1000 rows must be cut at 1000 and marked truncated: $(printf '%s' "$out" | jq -c '[.stream.total,.stream.truncated]')"
  pass "home-summary stream rows hold 401 whole and truncate past 1000 saying so"
}

# A full stream of rows with long ids and band lines must leave the whole summary well under the 262144-byte cap
# every reader enforces (an oversized summary makes the whole home unreadable), at the 1000-row limit.
test_home_summary_full_stream_fits_size_cap() {
  local home fakebin bytes
  home=$(make_home summary-stream-size)
  fakebin=$(make_fakebin "$home")
  write_stream_backlog "$home" 1000 28 60
  bytes=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --secondmate-home-summary | wc -c)
  [ "$bytes" -le 235929 ] || fail "1000 long stream rows must leave a 10% margin under 262144 bytes: $bytes"
  pass "home-summary with a full 1000-row stream stays under the size cap with margin ($bytes bytes)"
}

# A no-mistakes done: written while the daemon still reports the branch's run
# unfinished is a pipeline handoff, not finished work; without that live run,
# or with only a worker note that mentions a handoff, it still flags.
test_home_summary_pipeline_handoff_done_is_live_work() {
  local home fakebin wt run_head out
  home=$(make_home summary-pipeline-handoff)
  fakebin=$(make_fakebin "$home")
  wt=$home/projects/handoff
  mkdir -p "$wt"
  git -C "$wt" init -q
  git -C "$wt" commit -q --allow-empty -m init
  git -C "$wt" checkout -q -b fm/handoff
  git -C "$wt" update-ref refs/remotes/origin/main "$(git -C "$wt" rev-parse HEAD)"
  run_head=$(git -C "$wt" rev-parse HEAD)
  git -C "$wt" commit -q --allow-empty -m 'worker commit after the run head'
  cat > "$home/data/backlog.md" <<'EOF'
## In flight
- [ ] handoff-ship - Handed off to validation (repo: alpha) (kind: ship) (since 2026-07-11)

## Queued

## Done
EOF
  fm_write_meta "$home/state/handoff-ship.meta" \
    "window=firstmate:fm-handoff-ship" \
    "worktree=$wt" \
    "project=$wt" \
    "harness=claude" \
    "kind=ship" \
    "mode=no-mistakes"
  record_claude_idle "$home/state" handoff-ship
  printf 'done: implementation complete\n' > "$home/state/handoff-ship.status"
  cat > "$fakebin/no-mistakes" <<SH
#!/usr/bin/env bash
[ "\${1:-}" = axi ] || exit 0
cat <<'TOON'
run:
  id: "01RUN"
  branch: fm/handoff
  status: awaiting_approval
  awaiting_agent: parked 2m10s
  head: "$run_head"
  pr: ""
  findings: none
gate: review
TOON
SH
  chmod +x "$fakebin/no-mistakes"
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --secondmate-home-summary)
  printf '%s' "$out" | jq -e '.valid == true and .invalidity.kind == null' >/dev/null \
    || fail "a done while the branch's run is unfinished must not produce terminal_in_flight: $out"

  printf '#!/usr/bin/env bash\nexit 0\n' > "$fakebin/no-mistakes"
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --secondmate-home-summary)
  printf '%s' "$out" | jq -e '.invalidity == {kind:"terminal_in_flight",ids:["handoff-ship"]}' >/dev/null \
    || fail "a done with no live run must produce terminal_in_flight: $out"

  printf 'done: pipeline handoff complete\n' > "$home/state/handoff-ship.status"
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --secondmate-home-summary)
  printf '%s' "$out" | jq -e '.invalidity == {kind:"terminal_in_flight",ids:["handoff-ship"]}' >/dev/null \
    || fail "a worker note naming a handoff is not the handoff marker: $out"

  printf 'done [at=%s]: ready for /no-mistakes\n' "$(( $(date +%s) - 7800 ))" > "$home/state/handoff-ship.status"
  fm_git_identity
  git -C "$wt" commit -q --allow-empty -m 'validated head'
  run_head=$(git -C "$wt" rev-parse HEAD)
  cat > "$fakebin/no-mistakes" <<SH
#!/usr/bin/env bash
[ "\${1:-}" = axi ] || exit 0
cat <<'TOON'
run:
  id: "01RUN"
  branch: fm/handoff
  status: completed
  head: "$run_head"
  pr: "https://github.com/o/r/pull/1"
  findings: none
outcome: checks-passed
TOON
SH
  chmod +x "$fakebin/no-mistakes"
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --secondmate-home-summary)
  printf '%s' "$out" | jq -e '
    any(.endpoints[]; .id == "handoff-ship" and .state == "done" and .source == "run-step" and .age_seconds == null)
  ' >/dev/null || fail "a run-step done carries no done-line age: $out"
  pass "home-summary reads a no-mistakes done as live work only while the branch's run is unfinished"
}

# A done or failed no-mistakes ship is mid-validation, not terminal, while the runs
# ledger's newest row for its branch is live: a handoff done line followed by an
# active run, or a failed run a newer run supersedes. A done line with no run, and a
# failed run that is still the newest, stay terminal.
test_home_summary_active_run_makes_done_or_failed_not_terminal() {
  local home fakebin wt out sha
  home=$(make_home summary-active-run)
  fakebin=$(make_fakebin "$home")
  wt=$home/projects/activerun
  mkdir -p "$wt"
  git -C "$wt" init -q
  fm_git_identity
  git -C "$wt" commit -q --allow-empty -m init
  git -C "$wt" checkout -q -b fm/activerun
  git -C "$wt" update-ref refs/remotes/origin/main "$(git -C "$wt" rev-parse HEAD)"
  sha=$(git -C "$wt" rev-parse --short=12 HEAD)
  cat > "$home/data/backlog.md" <<'EOF'
## In flight
- [ ] activerun-ship - Mid validation (repo: alpha) (kind: ship) (since 2026-07-11)

## Queued

## Done
EOF
  fm_write_meta "$home/state/activerun-ship.meta" \
    "window=firstmate:fm-activerun-ship" \
    "worktree=$wt" \
    "project=$wt" \
    "harness=claude" \
    "kind=ship" \
    "branch=fm/activerun" \
    "mode=no-mistakes"
  record_claude_idle "$home/state" activerun-ship
  write_runs_ledger() {  # <newest-status> [<older-status>]
    cat > "$fakebin/no-mistakes" <<SH
#!/usr/bin/env bash
[ "\${1:-}" = runs ] || exit 0
printf '%s fm/activerun %s 2026-11-22 10:05\n' '$1' '$sha'
[ -z '${2:-}' ] || printf '%s fm/activerun %s 2026-11-22 09:00\n' '${2:-}' '$sha'
SH
    chmod +x "$fakebin/no-mistakes"
  }

  printf 'done [at=%s]: committed on fm/activerun, ready for /no-mistakes\n' "$(( $(date +%s) - 7800 ))" > "$home/state/activerun-ship.status"
  write_runs_ledger running
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --secondmate-home-summary)
  printf '%s' "$out" | jq -e '.valid == true and .invalidity.kind == null' >/dev/null \
    || fail "a handoff done line with a live newest run must not be terminal_in_flight: $out"

  write_runs_ledger failed
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --secondmate-home-summary)
  printf '%s' "$out" | jq -e '.invalidity == {kind:"terminal_in_flight",ids:["activerun-ship"]}' >/dev/null \
    || fail "a done line whose newest run is not live must stay terminal_in_flight: $out"

  printf 'failed [at=%s]: review fix round hit its budget\n' "$(date +%s)" > "$home/state/activerun-ship.status"
  write_runs_ledger running failed
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --secondmate-home-summary)
  printf '%s' "$out" | jq -e '.valid == true and .invalidity.kind == null' >/dev/null \
    || fail "a failed run superseded by a live run must not be terminal_in_flight: $out"

  write_runs_ledger failed
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --secondmate-home-summary)
  printf '%s' "$out" | jq -e '.invalidity == {kind:"terminal_in_flight",ids:["activerun-ship"]}' >/dev/null \
    || fail "a failed run with no newer run must stay terminal_in_flight: $out"

  printf '#!/usr/bin/env bash\nexit 0\n' > "$fakebin/no-mistakes"
  printf 'done [at=%s]: ready for /no-mistakes\n' "$(( $(date +%s) - 7800 ))" > "$home/state/activerun-ship.status"
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --secondmate-home-summary)
  printf '%s' "$out" | jq -e '.invalidity == {kind:"terminal_in_flight",ids:["activerun-ship"]}' >/dev/null \
    || fail "a done line with no run must stay terminal_in_flight: $out"
  unset -f write_runs_ledger
  pass "home-summary treats a live newest run as mid-validation for done and failed ships"
}

# The exact worker line from the 2026-11-07 false alarms: the pre-validation done
# names the pipeline it waits for, so it is a handoff even before any run exists.
test_home_summary_ready_for_no_mistakes_done_is_not_terminal() {
  local home fakebin wt out
  home=$(make_home summary-ready-for-nm)
  fakebin=$(make_fakebin "$home")
  wt=$home/projects/readynm
  mkdir -p "$wt"
  git -C "$wt" init -q
  git -C "$wt" commit -q --allow-empty -m init
  git -C "$wt" checkout -q -b fm/readynm
  git -C "$wt" update-ref refs/remotes/origin/main "$(git -C "$wt" rev-parse HEAD)"
  cat > "$home/data/backlog.md" <<'EOF'
## In flight
- [ ] readynm-ship - Waiting for validation (repo: alpha) (kind: ship) (since 2026-07-11)

## Queued

## Done
EOF
  fm_write_meta "$home/state/readynm-ship.meta" \
    "window=firstmate:fm-readynm-ship" "worktree=$wt" "project=$wt" \
    "harness=claude" "kind=ship" "mode=no-mistakes"
  record_claude_idle "$home/state" readynm-ship
  cat > "$fakebin/no-mistakes" <<'SH'
#!/usr/bin/env bash
if [ "$*" = "axi status" ]; then
  printf 'current_branch: fm/readynm\nruns_on_current_branch: 0\n'
fi
exit 0
SH
  chmod +x "$fakebin/no-mistakes"
  printf 'done [at=1000]: implementation complete, ready for /no-mistakes\n' > "$home/state/readynm-ship.status"
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --secondmate-home-summary)
  printf '%s' "$out" | jq -e '.valid == true and .invalidity.kind == null' >/dev/null \
    || fail "a ready-for-/no-mistakes done must not produce terminal_in_flight: $out"
  pass "home-summary reads a ready-for-/no-mistakes done as live work with no run yet"
}

test_snapshot_handles_large_status_fields() {
  local home mate fakebin out
  home=$(make_home large-status)
  mate=$(make_home large-status-mate)
  mkdir -p "$mate/bin"
  printf '# Test secondmate\n' > "$mate/AGENTS.md"
  printf 'large\n' > "$mate/.fm-secondmate-home"
  printf '## In flight\n\n## Queued\n\n## Done\n' > "$mate/data/backlog.md"
  fm_write_meta "$home/state/large.meta" \
    "remote_host=fixture.invalid" "remote_backend=tmux" \
    "kind=secondmate" "home=$mate" "harness=codex"
  python3 - "$home/state/large.status" <<'PY_STATUS'
import sys
with open(sys.argv[1], 'w') as file:
    for i in range(90):
        file.write(f'needs-decision [key=choice-{i}]: ' + 'x' * (200000 if i == 0 else 3000) + '\n')
    file.write('working [at=100]: ' + 'z' * 200000 + '\n')
PY_STATUS
  fakebin=$(make_fakebin "$home")
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --json) || fail 'snapshot must serialize oversized status fields'
  printf '%s' "$out" | jq -e '
    (.tasks[] | select(.id == "large")) as $t
    | ($t.hints.open_decisions | length) == 90
      and ($t.hints.open_decisions | all(.[]; (.summary | length) <= 4096))
      and $t.hints.open_decisions[89].key == "choice-89"
      and ($t.paths.status_log.last_event.raw | startswith("working [at=100]: "))
      and ($t.paths.status_log.last_event.raw | length) <= 4096
      and ($t.paths.status_log.last_event.note | length) <= 4096
      and $t.hints.pending_decision == true
      and (.secondmate_current.records[] | select(.id == "large")
        | (.parent_event.open_decisions | length) == 90)
  ' >/dev/null || fail 'bounded status text must preserve every open decision in task and mate views'
  mkdir -p "$mate/state" "$mate/data" "$mate/config"
  PATH="$fakebin:$PATH" FM_HOME="$mate" "$SNAPSHOT" --secondmate-home-summary > "$mate/state/home-summary.json" || fail 'make structured summary'
  printf -- '- large - test domain (home: %s; scope: test; projects: alpha; added 2026-07-11)\n' "$mate" > "$home/data/secondmates.md"
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --json) || fail 'snapshot must reconcile large parent evidence'
  printf '%s' "$out" | jq -e '
    .secondmate_current.records[] | select(.id == "large")
    | .provenance.summary_source == "local-ledger"
      and (.parent_event.open_decisions | length) == 90
      and (.parent_event.reconciliation.decisions | length) == 90
  ' >/dev/null || fail "registered mate decision reconciliation: $(printf '%s' "$out" | jq -c '.secondmate_current.records[] | {id,provenance,current,decisions:(.parent_event.open_decisions | length),reconciled:(.parent_event.reconciliation.decisions | length)}')"
  pass 'large status text and aggregated decisions serialize without argument limits'
}

test_home_summary_pending_landing() {
  local home fakebin repo head revised id out
  home=$(make_home pending-landing)
  fakebin=$(make_fakebin "$home")
  repo=$home/projects/alpha
  fm_git_init_commit "$repo"
  git -C "$repo" checkout -qb topic
  git -C "$repo" -c user.name=Tests -c user.email=tests@example.invalid commit -qm topic --allow-empty
  head=$(git -C "$repo" rev-parse HEAD)
  printf '## In flight\n' > "$home/data/backlog.md"
  for id in review local-ship; do
    printf -- '- [ ] %s - Awaiting merge (repo: alpha) (kind: ship) (since 2026-07-11)\n' "$id" >> "$home/data/backlog.md"
    fm_write_meta "$home/state/$id.meta" "window=firstmate:fm-$id" "worktree=$repo" \
      "project=$repo" "harness=claude" "kind=ship"
    record_claude_idle "$home/state" "$id"
    printf 'done: complete\n' > "$home/state/$id.status"
  done
  # Legacy records: no spawn_gen, so only the pinned private copy keeps the
  # first pinning observation on the same task generation.
  printf 'mode=no-mistakes\npr=https://github.com/example/alpha/pull/42\n' >> "$home/state/review.meta"
  printf 'done: ready in branch topic\n' > "$home/state/local-ship.status"
  printf 'mode=local-only\nbranch=topic\n' >> "$home/state/local-ship.meta"
  PATH="$fakebin:$PATH" FM_HOME="$home" "$ROOT/bin/fm-home-summary-refresh.sh" \
    || fail "first home summary publication failed"
  out=$(<"$home/state/home-summary.json")
  [ "$(sed -n 's/^local_done_head=//p' "$home/state/local-ship.meta")" = "$head" ] \
    || fail "first publication should record the topic commit"
  # The fork keeps its own exemptions: a meta PR without an armed merge poll and
  # an unlanded local-only branch both still flag terminal_in_flight.
  printf '%s' "$out" | jq -e '
    .valid == false and .invalidity == {kind:"terminal_in_flight",ids:["review","local-ship"]}
      and any(.endpoints[]; .id == "local-ship" and .state == "done")
  ' >/dev/null || fail "the pinning observation lost the task generation or a fork exemption changed: $out"

  git -C "$repo" -c user.name=Tests -c user.email=tests@example.invalid commit -qm revision --allow-empty
  revised=$(git -C "$repo" rev-parse HEAD)
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$ROOT/bin/fm-crew-state.sh" local-ship)
  assert_contains "$out" 'state: blocked' 'the old done report did not withhold readiness at the revised head'
  printf 'Approved %s\n' "$revised" > "$home/data/approval"
  PATH="$fakebin:$PATH" FM_HOME="$home" "$ROOT/bin/fm-merge-local.sh" \
    --approve-revision local-ship "$revised" "$home/data/approval" \
    || fail 'could not record an explicit revision approval'
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$ROOT/bin/fm-crew-state.sh" local-ship)
  assert_contains "$out" 'state: done' 'the same done report did not read ready after approval'
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --secondmate-home-summary)
  # The fork's inventory verdict is unchanged by the approval: the unlanded
  # local-only branch still flags terminal_in_flight, now at the approved head.
  printf '%s' "$out" | jq -e '
    .valid == false and .invalidity == {kind:"terminal_in_flight",ids:["review","local-ship"]}
      and any(.endpoints[]; .id == "local-ship" and .state == "done")
  ' >/dev/null || fail "the approved revision did not read done or a fork exemption changed: $out"

  printf 'failed: stopped\n' > "$home/state/review.status"
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$SNAPSHOT" --secondmate-home-summary)
  printf '%s' "$out" | jq -e '
    .invalidity.kind == "terminal_in_flight" and (.reason | contains("review=failed"))
  ' >/dev/null || fail "a recorded PR must not suppress a failure: $out"
  pass "a summary that pins a local done head keeps the task generation and the fork's inventory verdict"
}

fm_test_run \
  test_snapshot_handles_large_status_fields \
  test_home_summary_pending_landing \
  test_empty_fleet_json \
  test_fixture_snapshot_json \
  test_home_summary_lists_ships_for_cross_host_capacity \
  test_home_summary_excludes_secondmate_from_child_inventory \
  test_home_summary_done_child_with_pr_is_waiting_on_merge \
  test_home_summary_parked_handoff_is_consistent \
  test_home_summary_ready_branch_waiting_is_declared_wait \
  test_home_summary_external_hold_done_is_declared_wait \
  test_home_summary_external_wait_in_flight_is_counted \
  test_home_summary_dated_wait_in_flight_is_counted \
  test_home_summary_child_holds_count_survives_truncation \
  test_home_summary_queue_counts_survive_truncation \
  test_home_summary_stream_rows \
  test_home_summary_stream_rows_skip_checked \
  test_home_summary_stream_rows_truncate \
  test_home_summary_full_stream_fits_size_cap \
  test_home_summary_pipeline_handoff_done_is_live_work \
  test_home_summary_active_run_makes_done_or_failed_not_terminal \
  test_home_summary_ready_for_no_mistakes_done_is_not_terminal \
  test_undated_captain_hold_phrasing_and_aging \
  test_hold_buckets_are_total_and_text_blind \
  test_main_inventory_orphan_and_unstructured_disclosure \
  test_normalized_roles_and_plural_blocker_readiness \
  test_event_hints_follow_reconciled_current_state \
  test_open_decision_survives_later_unrelated_event \
  test_secondmate_open_decision_survives_live_endpoint \
  test_open_decision_transfers_to_captain_hold \
  test_open_decision_clears_on_keyed_resolution \
  test_parent_answer_does_not_reset_agent_event_age \
  test_agent_event_age_reads_long_suffix_in_one_pass \
  test_completed_scout_report_is_pointer_not_pending \
  test_parked_scout_decision_stays_pending \
  test_scout_reports_include_teardown_reports \
  test_backlog_tasks_axi_forms_and_overrides \
  test_view_renders_snapshot \
  test_view_renders_dead_secondmate_agent_status
