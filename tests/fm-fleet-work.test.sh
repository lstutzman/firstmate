#!/usr/bin/env bash
# Behavior tests for bin/fm-fleet-work.sh export: the per-home live-work feed
# state/fleet-work.json (schema fleet-work.v1), over fixture homes with a working
# task, a stalled task, a parked branch and an empty home, plus the atomic write
# and the keep-the-previous-file failure path.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

EXPORT="$ROOT/bin/fm-fleet-work.sh"
TMP_ROOT=$(fm_test_tmproot fm-fleet-work)
NOW=1796700000
export FM_FLEET_WORK_HOST=testhost FM_FLEET_WORK_NOW=$NOW

# A stand-in for bin/fm-crew-state.sh: the state line each fixture task reads as.
FAKE_CREW="$TMP_ROOT/fake-crew-state.sh"
cat > "$FAKE_CREW" <<'SH'
#!/usr/bin/env bash
case "$1" in
  work-a) echo "state: working · source: run-step · validating (running) · run: 01ABC" ;;
  stale-b) echo "state: working · source: pane · busy at /home/other/secret/dir with $FAKE_TOKEN and $HOME_FOR_TEST/data/x.md" ;;
  gone-c) echo "state: unknown · source: none · backend target gone: herdr:w1:p2" ;;
  done-d) echo "state: done · source: status-log · finished" ;;
  long-e) printf 'state: working · source: pane · %0400d\n' 0 ;;
  *) echo "garbage" ;;
esac
SH
chmod +x "$FAKE_CREW"
# Built at run time so the file holds no token-shaped literal.
FAKE_TOKEN="gh""p_$(printf 'x%.0s' $(seq 1 36))"
export FAKE_TOKEN FM_FLEET_WORK_CREW_STATE="$FAKE_CREW"

# make_home <name> [secondmate-id]: an empty home with state/ and data/.
make_home() {
  local h="$TMP_ROOT/$1"
  mkdir -p "$h/state" "$h/data"
  [ -z "${2:-}" ] || printf '%s\n' "$2" > "$h/.fm-secondmate-home"
  printf '%s\n' "$h"
}

run_export() { FM_HOME="$1" HOME_FOR_TEST="$1" bash "$EXPORT" export; }

# jq_get <home> <jq-filter>
jq_get() { jq -r "$2" "$1/state/fleet-work.json"; }

# add_task <home> <id> <meta lines...>
add_task() {
  local h=$1 id=$2
  shift 2
  printf '%s\n' "$@" > "$h/state/$id.meta"
}

test_empty_home_writes_valid_empty_feed() {
  local h out
  h=$(make_home empty)
  out=$(run_export "$h" 2>&1) || fail "export must succeed in an empty home: $out"
  [ -z "$out" ] || fail "export prints nothing on success, got: $out"
  [ "$(jq_get "$h" '.schema')" = fleet-work.v1 ] || fail "schema"
  [ "$(jq_get "$h" '.home')" = main ] || fail "a home with no secondmate marker is main"
  [ "$(jq_get "$h" '.host')" = testhost ] || fail "host"
  [ "$(jq_get "$h" '.written_at')" = "$(date -u -d "@$NOW" +%Y-%m-%dT%H:%M:%SZ)" ] || fail "written_at is the pinned clock"
  [ "$(jq_get "$h" '(.workers | length) + (.parked_branches | length)')" = 0 ] || fail "no workers or parked branches"
  pass "an empty home writes a valid empty feed"
}

test_secondmate_home_names_its_id() {
  local h
  h=$(make_home mate quartermaster)
  run_export "$h" || fail "export in a secondmate home"
  [ "$(jq_get "$h" '.home')" = quartermaster ] || fail "home id comes from .fm-secondmate-home"
  pass "a secondmate home reports its own id"
}

test_working_task_has_every_schema_field() {
  local h w
  h=$(make_home working)
  printf -- '- [ ] work-a - FLEET-537: build the feed (repo: firstmate) (kind: ship) (since 2026-12-08)\n' > "$h/data/backlog.md"
  add_task "$h" work-a kind=ship branch=fm/work-a pr=https://github.com/o/r/pull/9 project=/x/projects/firstmate \
    "worktree=$h/missing" spawn_gen=s1796690000.123.456
  printf 'working [at=1796699000]: first\nresolved [at=1796699900]: x\n' > "$h/state/work-a.status"
  run_export "$h" || fail "export"
  w=$(jq -c '.workers[0]' "$h/state/fleet-work.json")
  [ "$(jq -r 'keys | join(",")' <<<"$w")" = "branch,head,kind,last_progress_at,linear,pr,project,stalled,started_at,state,state_note,task,title" ] \
    || fail "worker keys differ from the contract: $w"
  [ "$(jq -r .task <<<"$w")" = work-a ] || fail "task"
  [ "$(jq -r .kind <<<"$w")" = ship ] || fail "kind"
  [ "$(jq -r .project <<<"$w")" = firstmate ] || fail "project from the backlog repo"
  [ "$(jq -r .title <<<"$w")" = "FLEET-537: build the feed" ] || fail "title is the plain backlog line: $(jq -r .title <<<"$w")"
  [ "$(jq -r .linear <<<"$w")" = FLEET-537 ] || fail "linear"
  [ "$(jq -r .branch <<<"$w")" = fm/work-a ] || fail "branch"
  [ "$(jq -r .head <<<"$w")" = null ] || fail "head is null when the worktree is gone"
  [ "$(jq -r .pr <<<"$w")" = https://github.com/o/r/pull/9 ] || fail "pr"
  [ "$(jq -r .started_at <<<"$w")" = "$(date -u -d @1796690000 +%Y-%m-%dT%H:%M:%SZ)" ] || fail "started_at from spawn_gen: $(jq -r .started_at <<<"$w")"
  [ "$(jq -r .last_progress_at <<<"$w")" = "$(date -u -d @1796699000 +%Y-%m-%dT%H:%M:%SZ)" ] \
    || fail "last_progress_at skips the resolved line"
  [ "$(jq -r .state <<<"$w")" = working ] || fail "state"
  [ "$(jq -r .state_note <<<"$w")" = "validating (running) · run: 01ABC" ] || fail "state_note: $(jq -r .state_note <<<"$w")"
  [ "$(jq -r .stalled <<<"$w")" = false ] || fail "recent progress is not stalled"
  pass "a working task carries every contract field"
}

test_stalled_by_silence_and_by_gone_endpoint() {
  local h
  h=$(make_home stalled)
  add_task "$h" stale-b kind=ship branch=fm/stale-b spawn_gen=s1796600000.1.1
  printf 'working [at=1796690000]: old\n' > "$h/state/stale-b.status"
  add_task "$h" gone-c kind=scout spawn_gen=s1796699500.1.1
  run_export "$h" || fail "export"
  [ "$(jq_get "$h" '.workers[] | select(.task == "stale-b") | .stalled')" = true ] || fail "no progress for over 2 hours is stalled"
  [ "$(jq_get "$h" '.workers[] | select(.task == "gone-c") | .stalled')" = true ] || fail "a gone endpoint is stalled"
  [ "$(jq_get "$h" '.workers[] | select(.task == "gone-c") | .kind')" = scout ] || fail "scout kind kept"
  [ "$(jq_get "$h" '.workers[] | select(.task == "gone-c") | .last_progress_at')" = null ] || fail "no status line leaves last_progress_at null"
  pass "silence over two hours and a gone endpoint both mark a task stalled"
}

test_state_note_is_scrubbed_and_capped() {
  local h note
  h=$(make_home scrub)
  add_task "$h" stale-b kind=ship spawn_gen=s1796699900.1.1
  add_task "$h" long-e kind=ship spawn_gen=s1796699900.1.1
  run_export "$h" || fail "export"
  note=$(jq_get "$h" '.workers[] | select(.task == "stale-b") | .state_note')
  case "$note" in *ghp_*) fail "a token reached state_note: $note" ;; esac
  case "$note" in */home/other*) fail "a path outside the home reached state_note: $note" ;; esac
  case "$note" in *"data/x.md"*) ;; *) fail "a path inside the home is kept relative: $note" ;; esac
  [ "$(jq_get "$h" '.workers[] | select(.task == "long-e") | .state_note | length')" -le 200 ] || fail "state_note over 200 characters"
  pass "state_note drops tokens and outside paths and stops at 200 characters"
}

test_finished_tasks_are_not_listed_as_working() {
  local h
  h=$(make_home finished)
  add_task "$h" done-d kind=ship
  run_export "$h" || fail "export"
  [ "$(jq_get "$h" '.workers | length')" = 0 ] || fail "a done task is not being worked on"
  pass "a done task is left out of workers"
}

test_parked_branch_maps_its_reason() {
  local h
  h=$(make_home parked)
  printf -- '- [ ] park-1 - parked one (repo: firstmate) (kind: ship)\n' > "$h/data/backlog.md"
  add_task "$h" park-1 kind=ship ready_branch=fm/park-1 parked_head=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa parked_at=1796690000 project=/x/firstmate
  printf 'done [at=1796689000]: branch fm/park-1 pushed, no PR (PR drain, 9 open)\n' > "$h/state/park-1.status"
  add_task "$h" park-2 kind=ship ready_branch=fm/park-2 project=/x/skills
  printf 'done [at=1796689000]: branch fm/park-2 pushed, no PR (CI slots)\n' > "$h/state/park-2.status"
  add_task "$h" park-3 kind=ship ready_branch=fm/park-3 project=/x/skills
  printf 'done [at=1796689000]: branch fm/park-3 pushed for Lee route call\n' > "$h/state/park-3.status"
  add_task "$h" park-4 kind=ship ready_branch=fm/park-4 pr=https://github.com/o/r/pull/1 spawn_gen=s1796699900.1.1
  run_export "$h" || fail "export"
  [ "$(jq_get "$h" '.parked_branches | length')" = 3 ] || fail "three parked branches (a branch with a PR is not parked)"
  [ "$(jq_get "$h" '.parked_branches[] | select(.task == "park-1") | .reason')" = drain ] || fail "drain reason"
  [ "$(jq_get "$h" '.parked_branches[] | select(.task == "park-2") | .reason')" = ci-slots ] || fail "ci-slots reason"
  [ "$(jq_get "$h" '.parked_branches[] | select(.task == "park-3") | .reason')" = parked-review ] || fail "other reasons are parked-review"
  [ "$(jq_get "$h" '.parked_branches[] | select(.task == "park-1") | [.project, .branch, .head, .since] | join(" ")')" \
    = "firstmate fm/park-1 aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa $(date -u -d @1796690000 +%Y-%m-%dT%H:%M:%SZ)" ] || fail "parked branch fields"
  [ "$(jq_get "$h" '[.workers[].task] | index("park-1")')" = null ] || fail "a parked branch is not also a worker"
  pass "parked branches carry the contract fields and a mapped reason"
}

test_write_is_atomic_and_failure_keeps_the_previous_file() {
  local h before
  h=$(make_home atomic)
  add_task "$h" work-a kind=ship spawn_gen=s1796699900.1.1
  run_export "$h" || fail "first export"
  before=$(cat "$h/state/fleet-work.json")
  [ -z "$(find "$h/state" -maxdepth 1 -name '.fleet-work.*' ! -name '.fleet-work.error' -print)" ] || fail "no temp file is left behind"
  # A crew-state that hangs past the per-task bound must not hang the export or
  # replace the file; an unreadable state directory fails and keeps it.
  chmod 000 "$h/state"
  FM_HOME="$h" bash "$EXPORT" export 2>/dev/null && { chmod 755 "$h/state"; fail "export over an unreadable state must fail"; }
  chmod 755 "$h/state"
  [ "$(cat "$h/state/fleet-work.json")" = "$before" ] || fail "the previous file survived the failure"
  [ -z "$(find "$h/state" -maxdepth 1 -name '.fleet-work.*' ! -name '.fleet-work.error' -print)" ] || fail "no temp file after failure"
  pass "the file is replaced atomically and a failure keeps the previous one"
}

test_error_marker_follows_failure_and_clears_on_success() {
  local h
  h=$(make_home marker)
  printf 'bad marker/with slash\n' > "$h/.fm-secondmate-home"
  FM_HOME="$h" bash "$EXPORT" export 2>/dev/null && fail "an unusable identity marker must fail"
  [ -s "$h/state/.fleet-work.error" ] || fail "failure leaves one error line"
  [ ! -e "$h/state/fleet-work.json" ] || fail "no feed is written on failure"
  printf 'quartermaster\n' > "$h/.fm-secondmate-home"
  run_export "$h" || fail "export after repair"
  [ ! -e "$h/state/.fleet-work.error" ] || fail "success clears the error line"
  pass "a failure records one error line and a later success clears it"
}

test_real_crew_state_reads_a_task_whose_worktree_is_gone() {
  local h
  h=$(make_home real)
  add_task "$h" real-1 kind=ship branch=fm/real-1 "worktree=$h/nowhere" spawn_gen=s1796699900.1.1
  FM_HOME="$h" FM_FLEET_WORK_CREW_STATE='' bash "$EXPORT" export || fail "export with the real crew-state"
  [ "$(jq_get "$h" '.workers[0].state')" = unknown ] || fail "a torn-down worktree reads unknown"
  [ "$(jq_get "$h" '.workers[0].stalled')" = true ] || fail "a torn-down worktree is stalled"
  pass "the real crew-state script feeds the export"
}

fm_test_run \
  test_empty_home_writes_valid_empty_feed \
  test_secondmate_home_names_its_id \
  test_working_task_has_every_schema_field \
  test_stalled_by_silence_and_by_gone_endpoint \
  test_state_note_is_scrubbed_and_capped \
  test_finished_tasks_are_not_listed_as_working \
  test_parked_branch_maps_its_reason \
  test_write_is_atomic_and_failure_keeps_the_previous_file \
  test_error_marker_follows_failure_and_clears_on_success \
  test_real_crew_state_reads_a_task_whose_worktree_is_gone
