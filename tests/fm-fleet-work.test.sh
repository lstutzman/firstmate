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
  links-*) echo "state: working · source: pane · Review $PR_FOR_TEST and $FAKE_GENERIC_TOKEN" ;;
  url-*) echo "state: working · source: pane · see $URL_FOR_TEST now" ;;
  superseded-l) echo "state: working · source: run-step · fixing (running) · status-log superseded by active run" ;;
  failed-m) echo "state: failed · source: run-step · review failed" ;;
  gone-c) echo "state: unknown · source: none · backend target gone: herdr:w1:p2" ;;
  done-d) echo "state: done · source: status-log · finished" ;;
  long-e) printf 'state: working · source: pane · %0400d\n' 0 ;;
  paused-g) echo "state: paused · source: status-log · waiting on the pipeline run" ;;
  blocked-h) echo "state: blocked · source: status-log · waiting on Lee" ;;
  hex-k) echo "state: working · source: pane · key 3f2a9c1e7b4d5a6f8e0c1b2a3d4e5f60 used" ;;
  idle-i) echo "state: working · source: pane · idle prompt" ;;
  longhome-j) echo "state: working · source: pane · editing $HOME_FOR_TEST/data/backlog.md on fm/prog-pc-6124-very-long-branch-name-here" ;;
  hang-*)
    printf 'start %s\n' "$1" >> "${FAKE_CREW_LOG:-/dev/null}"
    sleep "${FAKE_CREW_SLEEP:-10}"
    printf 'end %s\n' "$1" >> "${FAKE_CREW_LOG:-/dev/null}"
    echo "state: working · source: pane · slow" ;;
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
  add_task "$h" hex-k kind=ship spawn_gen=s1796699900.1.1
  run_export "$h" || fail "export"
  [ "$(jq_get "$h" '.workers[] | select(.task == "hex-k") | .state_note')" = "key <redacted> used" ] \
    || fail "a 32-character hex key is redacted: $(jq_get "$h" '.workers[] | select(.task == "hex-k") | .state_note')"
  [ "$(jq_get "$h" '.workers[] | select(.task == "long-e") | .state_note | length')" -le 200 ] || fail "state_note over 200 characters"
  pass "state_note drops tokens and outside paths and stops at 200 characters"
}

test_declared_waits_are_never_stalled() {
  local h
  h=$(make_home waits)
  add_task "$h" paused-g kind=ship spawn_gen=s1796680000.1.1
  printf 'paused [wait=job] [at=1796689200]: pipeline run\n' > "$h/state/paused-g.status"
  add_task "$h" blocked-h kind=ship spawn_gen=s1796680000.1.1
  printf 'blocked [cause=lee] [at=1796689200]: waiting on Lee\n' > "$h/state/blocked-h.status"
  add_task "$h" idle-i kind=ship spawn_gen=s1796689200.1.1
  run_export "$h" || fail "export"
  [ "$(jq_get "$h" '.workers[] | select(.task == "paused-g") | .stalled')" = false ] || fail "a 3-hour paused [wait=job] task is not stalled"
  [ "$(jq_get "$h" '.workers[] | select(.task == "blocked-h") | .stalled')" = false ] || fail "a 3-hour blocked task is not stalled"
  [ "$(jq_get "$h" '.workers[] | select(.task == "idle-i") | .stalled')" = true ] || fail "a 3-hour working task with no progress is stalled"
  pass "a declared wait is never stalled; a silent working task is"
}

test_long_home_path_is_made_relative_and_branch_kept() {
  local h note
  h="$TMP_ROOT/Documents/GitHub/firstmate-navigator-with-a-long-home-name"
  mkdir -p "$h/state" "$h/data"
  add_task "$h" longhome-j kind=ship spawn_gen=s1796699900.1.1
  run_export "$h" || fail "export"
  note=$(jq_get "$h" '.workers[0].state_note')
  [ "$note" = "editing data/backlog.md on fm/prog-pc-6124-very-long-branch-name-here" ] \
    || fail "a long home path reads relative and a long branch name is kept: $note"
  pass "a path inside a long home reads relative and a long branch name survives the scrub"
}

test_pr_urls_survive_scrubbing() {
  local h pr note
  h=$(make_home links)
  pr=https://github.com/lstutzman/PropertyCompass2/pull/8123
  add_task "$h" links-1 kind=ship "pr=$pr"
  printf -- '- [ ] links-1 - Review %s for release\n' "$pr" > "$h/data/backlog.md"
  PR_FOR_TEST="$pr" FAKE_GENERIC_TOKEN="aB1$(printf 'm%.0s' {1..15})/$(printf 'n%.0s' {1..16})=" \
    run_export "$h" || fail "export"
  note=$(jq_get "$h" '.workers[0].state_note')
  [ "$note" = "Review $pr and <redacted>" ] || fail "scrubbing changed the PR URL or exposed the generic token"
  [ "$(jq_get "$h" '.workers[0].title')" = "Review $pr for release" ] || fail "scrubbing changed the title's PR URL"
  [ "$(jq_get "$h" '.workers[0].pr')" = "$pr" ] || fail "PR field changed"
  pass "GitHub PR URLs survive export and slash-bearing tokens are redacted"
}

test_known_links_survive_and_other_urls_stay_redacted() {
  local h url n=0 tok slack hex
  hex=$(printf '9f%.0s' {1..20})
  tok="Zq9$(printf 'k%.0s' {1..20})$(printf '7%.0s' {1..12})"
  slack="https://hooks.slack.com/services/T0$(printf 'A%.0s' {1..8})/B0$(printf 'B%.0s' {1..8})/x$(printf 'c%.0s' {1..22})"
  for url in https://linear.app/property-compass-uk/issue/FLEET-567 \
    https://linear.app/property-compass-uk/issue/FLEET-567/fix-exporter \
    https://github.com/lstutzman/PropertyCompass2/issues/8123 \
    https://github.com/lstutzman/PropertyCompass2/actions/runs/12345 \
    https://github.com/lstutzman/PropertyCompass2/pull/8123/files \
    https://github.com/lstutzman/PropertyCompass2/commit/6af8580995379c5980514870e0cc23adc51212a5; do
    n=$((n + 1)); h=$(make_home "url-keep-$n")
    add_task "$h" "url-$n" kind=ship
    URL_FOR_TEST="$url" run_export "$h" || fail "export"
    [ "$(jq_get "$h" '.workers[0].state_note')" = "see $url now" ] || fail "scrubbing changed $url"
  done
  for url in "$slack" "https://example.com/download?token=$tok" "https://example.com/files/$tok" \
    "https://linear.app/property-compass-uk/issue/FLEET-567/$tok/x" \
    "https://github.com/lstutzman/PropertyCompass2/pull/8123/$tok" \
    "https://github.com/lstutzman/PropertyCompass2/pull/8123/$hex" \
    "https://example.com/commit/$hex" "https://example.com/x?sha=$hex"; do
    n=$((n + 1)); h=$(make_home "url-redact-$n")
    add_task "$h" "url-$n" kind=ship
    URL_FOR_TEST="$url" run_export "$h" || fail "export"
    case "$(jq_get "$h" '.workers[0].state_note')" in
      *"<redacted>"*) ;;
      *) fail "a secret-bearing URL was not redacted: $url" ;;
    esac
    case "$(jq_get "$h" '.workers[0].state_note')" in
      *"$tok"*|*"$hex"*|*"$(printf 'c%.0s' {1..22})"*) fail "a URL secret leaked: $url" ;;
    esac
  done
  pass "GitHub and Linear work links survive while other URLs keep token redaction"
}

test_authoritative_crew_state_beats_stale_wait() {
  local h
  h=$(make_home superseded)
  add_task "$h" superseded-l kind=ship
  add_task "$h" failed-m kind=ship
  printf 'needs-decision [at=1796689500]: approve gate\n' > "$h/state/superseded-l.status"
  printf 'blocked [at=1796689500]: waiting on gate\n' > "$h/state/failed-m.status"
  run_export "$h" || fail "export"
  [ "$(jq_get "$h" '.workers[] | select(.task == "superseded-l") | .state')" = working ] \
    || fail "a stale needs-decision line replaced a working crew-state reading"
  [ "$(jq_get "$h" '.workers[] | select(.task == "failed-m") | [.state, .state_note] | join("|")')" = 'failed|review failed' ] \
    || fail "a stale blocked line replaced a failed crew-state reading"
  pass "a known crew-state reading wins over a stale declared wait"
}

test_crew_state_reads_are_bounded() {
  local h started took
  h=$(make_home hang)
  add_task "$h" hang-1 kind=ship spawn_gen=s1796699900.1.1
  add_task "$h" hang-2 kind=ship spawn_gen=s1796699900.1.1
  add_task "$h" hang-3 kind=ship spawn_gen=s1796699900.1.1
  add_task "$h" hang-4 kind=ship spawn_gen=s1796699900.1.1
  started=$(date +%s)
  python3 -I "$ROOT/bin/fm-fleet-work.py" --home main --host testhost --home-dir "$h" --state "$h/state" \
    --data "$h/data" --bin "$ROOT/bin" --now "$NOW" --crew-secs 1.5 --total-secs 2 || fail "bounded export"
  took=$(( $(date +%s) - started ))
  [ "$took" -lt 6 ] || fail "a hanging crew-state held the export for ${took}s"
  [ "$(jq_get "$h" '[.workers[] | select(.state_note == "crew-state read timed out")] | length')" = 3 ] \
    || fail "each read past the per-task bound is unknown: $(jq -c '.workers' "$h/state/fleet-work.json")"
  [ "$(jq_get "$h" '[.workers[] | select(.state_note == "not read in time")] | length')" = 1 ] \
    || fail "a task not reached before the total deadline is unknown"
  [ "$(jq_get "$h" '[.workers[].state] | unique | join(",")')" = unknown ] || fail "unread tasks read unknown"
  pass "per-task and total deadlines bound a hanging crew-state"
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
  add_task "$h" park-5 kind=ship ready_branch=fm/park-5 project=/x/skills
  printf 'done [at=1796689000]: branch fm/park-5 pushed, no PR (branch cap reached)\n' > "$h/state/park-5.status"
  add_task "$h" park-4 kind=ship ready_branch=fm/park-4 pr=https://github.com/o/r/pull/1 spawn_gen=s1796699900.1.1
  run_export "$h" || fail "export"
  [ "$(jq_get "$h" '.parked_branches | length')" = 4 ] || fail "four parked branches (a branch with a PR is not parked)"
  [ "$(jq_get "$h" '.parked_branches[] | select(.task == "park-1") | .reason')" = drain ] || fail "drain reason"
  [ "$(jq_get "$h" '.parked_branches[] | select(.task == "park-2") | .reason')" = ci-slots ] || fail "ci-slots reason"
  [ "$(jq_get "$h" '.parked_branches[] | select(.task == "park-5") | .reason')" = branch-cap ] || fail "branch-cap reason"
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
  # An unreadable state directory fails and keeps the previous file.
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

test_declared_wait_survives_gone_endpoint_until_resolved() {
  local h state
  h=$(make_home gone-wait)
  for state in paused blocked needs-decision; do
    add_task "$h" "$state" kind=ship branch="fm/$state" "worktree=$h/nowhere" spawn_gen=s1796680000.1.1
  done
  FM_FLEET_WORK_CREW_STATE='' run_export "$h" || fail "export with no status files"
  [ "$(jq_get "$h" '[.workers[] | select(.state == "unknown" and .stalled)] | length')" = 3 ] \
    || fail "without status files, all three gone workers must remain visible and stalled"
  for state in paused blocked needs-decision; do
    printf '%s [at=1796689500] [until=2026-12-09T23:15Z]: waiting on gate\n' "$state" > "$h/state/$state.status"
  done
  FM_FLEET_WORK_CREW_STATE='' run_export "$h" || fail "export after status files arrive"
  for state in paused blocked needs-decision; do
    [ "$(jq_get "$h" ".workers[] | select(.task == \"$state\") | [.state, .stalled, .state_note] | join(\"|\")")" \
      = "$state|false|waiting on gate" ] || fail "a gone endpoint with an open $state must report the declared wait"
  done
  printf 'resolved: wait cleared\n' >> "$h/state/paused.status"
  FM_FLEET_WORK_CREW_STATE='' run_export "$h" || fail "export after resolution"
  [ "$(jq_get "$h" '.workers[] | select(.task == "paused") | [.state, .stalled] | join("|")')" = 'unknown|true' ] \
    || fail "an older wait cannot mask a gone endpoint after resolution"
  pass "gone workers keep their declared state and note until resolution"
}

# The live watcher runs the export on its own cadence (fleet_work_tick): a
# non-numeric interval falls back to the default and still exports, 0 turns it
# off, and a slow export is never overlapped by the next tick.
start_watcher() {  # <home> [env-assignment...]
  mkdir -p "$1/config"
  fm_test_track_watcher_state "$1/state"
  env FM_HOME="$1" FM_STATE_OVERRIDE="$1/state" FM_CONFIG_OVERRIDE="$1/config" FM_POLL=1 FM_SIGNAL_GRACE=1 \
    FM_CHECK_INTERVAL=999999 FM_HEARTBEAT=999999 FM_DECISION_SWEEP_INTERVAL_SECS=0 "${@:2}" \
    "$ROOT/bin/fm-watch.sh" >/dev/null 2>&1 &
  printf '%s\n' "$!" > "$1/watch.pid"
}

rearm_watcher() {  # <home> [env-assignment...]
  ! kill -0 "$(cat "$1/watch.pid")" 2>/dev/null || return 0
  start_watcher "$@"
}

stop_watcher() {  # <home>
  FM_HOME="$1" FM_STATE_OVERRIDE="$1/state" "$ROOT/bin/fm-watch-arm.sh" --stop >/dev/null 2>&1 || true
}

test_watcher_exports_on_its_cadence_without_overlap() {
  local slow off bad i unrelated
  slow=$(make_home tick-slow)
  off=$(make_home tick-off)
  bad=$(make_home tick-bad)
  add_task "$slow" hang-w kind=ship spawn_gen=s1796699900.1.1
  : > "$slow/crew.log"
  sleep 30 &
  unrelated=$!
  printf '%s\n' "$unrelated" > "$bad/state/.fleet-work.pid"
  start_watcher "$slow" FM_FLEET_WORK_INTERVAL_SECS=1 FAKE_CREW_SLEEP=3 FAKE_CREW_LOG="$slow/crew.log"
  start_watcher "$off" FM_FLEET_WORK_INTERVAL_SECS=0
  start_watcher "$bad" FM_FLEET_WORK_INTERVAL_SECS=abc
  i=0
  while [ "$i" -lt 90 ] && [ "$(grep -c '^end ' "$slow/crew.log")" -lt 2 ]; do
    rearm_watcher "$slow" FM_FLEET_WORK_INTERVAL_SECS=1 FAKE_CREW_SLEEP=3 FAKE_CREW_LOG="$slow/crew.log"
    rearm_watcher "$off" FM_FLEET_WORK_INTERVAL_SECS=0
    rearm_watcher "$bad" FM_FLEET_WORK_INTERVAL_SECS=abc
    sleep 0.2
    i=$((i + 1))
  done
  stop_watcher "$slow"
  stop_watcher "$off"
  stop_watcher "$bad"
  [ "$(grep -c '^end ' "$slow/crew.log")" -ge 2 ] || fail "the watcher ran the export again after the first finished: $(cat "$slow/crew.log")"
  awk '/^start/ { if (open) bad = 1; open = 1 } /^end/ { open = 0 } END { exit bad }' "$slow/crew.log" \
    || fail "two exports overlapped: $(cat "$slow/crew.log")"
  [ -s "$slow/state/fleet-work.json" ] || fail "the watcher wrote the feed"
  kill "$unrelated" 2>/dev/null || true
  [ -s "$bad/state/fleet-work.json" ] \
    || fail "a non-numeric interval falls back to the default and exports despite a live unrelated PID left from an old run"
  assert_present "$off/state/.last-watcher-beat" "the watcher with the export off has polled"
  [ ! -e "$off/state/fleet-work.json" ] || fail "a zero interval turns the export off"
  pass "the watcher exports on its cadence, never overlaps, and 0 turns it off"
}

test_wait_line_without_colon_keeps_whole_note_and_progress() {
  local h w fb
  h=$(make_home nocolon)
  # A live tmux pane %5 and a secondmate kind let the real crew-state read the status log.
  fb="$h/fakebin"
  mkdir -p "$fb" "$h/wt"
  # shellcheck disable=SC2016 # literal $1 for the fake tmux script
  printf '#!/usr/bin/env bash\n[ "$1" = list-panes ] && echo %%5\nexit 0\n' > "$fb/tmux"
  chmod +x "$fb/tmux"
  add_task "$h" wait-z kind=secondmate backend=tmux window=%5 "worktree=$h/wt" spawn_gen=s1796600000.1.1
  # No ': ' after the tag block, and a colon later in the text (FLEET-1030).
  printf 'paused [at=1796699000] [wait=job] Full E2E on the served tip (started 14:33:13Z, head 4cd01d7880)\n' > "$h/state/wait-z.status"
  PATH="$fb:$PATH" FM_HOME="$h" FM_FLEET_WORK_CREW_STATE='' bash "$EXPORT" export || fail "export with the real crew-state"
  w=$(jq -c '.workers[] | select(.task == "wait-z")' "$h/state/fleet-work.json")
  [ "$(jq -r .state <<<"$w")" = paused ] || fail "the real crew-state reads the wait line as paused: $(jq -r .state <<<"$w")"
  [ "$(jq -r .state_note <<<"$w")" = "Full E2E on the served tip (started 14:33:13Z, head 4cd01d7880)" ] \
    || fail "note must be the whole text after the tags: $(jq -r .state_note <<<"$w")"
  [ "$(jq -r .last_progress_at <<<"$w")" = "$(date -u -d @1796699000 +%Y-%m-%dT%H:%M:%SZ)" ] \
    || fail "a lone paused wait line is the newest progress: $(jq -r .last_progress_at <<<"$w")"
  printf 'paused [at=1796699100] [wait=job]: kept: whole\n' > "$h/state/wait-z.status"
  PATH="$fb:$PATH" FM_HOME="$h" FM_FLEET_WORK_CREW_STATE='' bash "$EXPORT" export || fail "export with the real crew-state"
  [ "$(jq_get "$h" '.workers[] | select(.task == "wait-z") | .state_note')" = "kept: whole" ] || fail "colon form keeps text after later colons"
  pass "a wait line with no colon after its tags keeps its whole note and counts as progress"
}

fm_test_run \
  test_empty_home_writes_valid_empty_feed \
  test_secondmate_home_names_its_id \
  test_working_task_has_every_schema_field \
  test_stalled_by_silence_and_by_gone_endpoint \
  test_state_note_is_scrubbed_and_capped \
  test_declared_waits_are_never_stalled \
  test_long_home_path_is_made_relative_and_branch_kept \
  test_pr_urls_survive_scrubbing \
  test_known_links_survive_and_other_urls_stay_redacted \
  test_authoritative_crew_state_beats_stale_wait \
  test_crew_state_reads_are_bounded \
  test_finished_tasks_are_not_listed_as_working \
  test_parked_branch_maps_its_reason \
  test_write_is_atomic_and_failure_keeps_the_previous_file \
  test_error_marker_follows_failure_and_clears_on_success \
  test_real_crew_state_reads_a_task_whose_worktree_is_gone \
  test_declared_wait_survives_gone_endpoint_until_resolved \
  test_watcher_exports_on_its_cadence_without_overlap \
  test_wait_line_without_colon_keeps_whole_note_and_progress
