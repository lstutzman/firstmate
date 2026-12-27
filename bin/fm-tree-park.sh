#!/usr/bin/env bash
# fm-tree-park.sh - give a finished ship's pool slot back while its PR waits on
# another home's merger, and take a fresh one when it needs code again; stop a
# worker's agent, keeping its copy, while it only waits.
#
# Usage: fm-tree-park.sh sweep
#        fm-tree-park.sh park <task-id>
#        fm-tree-park.sh stop <task-id>
#        fm-tree-park.sh unpark <task-id>
#
# A ship's Treehouse slot otherwise stays leased from its ready PR until that PR
# merges. When another home merges the project's PRs (merger= in
# data/projects.md) and its landing queue is long, finished ships hold most of
# the pool and new work cannot start. A finished copy whose branch is pushed and
# equals its PR head is preserved on the remote, so this script returns it to
# the pool and keeps the task record; the work is never discarded.
#
# sweep runs on every watcher check sweep (bin/fm-watch.sh) and makes only local
# reads. A task is a park candidate when all of these hold:
#   - kind=ship, not already parked, on a herdr or rex backend: only those can
#     prove the stopped endpoint gone and relaunch a fresh one
#     (docs/agent-control.md), which unpark needs;
#   - its recorded worktree= is a Treehouse pool slot this task still claims;
#   - state/<id>.merge-handoff names its recorded pr= (bin/fm-pr-check.sh wrote
#     it when it handed the PR to its merger home);
#   - fm_office_task_landing holds: the latest event is the worker's done line,
#     the PR was handed off, and no steer arrived since that line; or, for a lane
#     steered since (a read steer, none waiting), its merge poll is armed for the
#     PR (fm_office_task_merge_watched, "handed" mode);
#   - a no-mistakes task's run was released for that same handoff
#     (state/<id>.nm-released equals the handoff record); an unreleased run is
#     waited for, never parked under.
# A task with no merge-handoff record is also a candidate when it is held for
# the captain: bin/fm-pr-check.sh hands nothing to the merger while the task has
# an open captain hold, so the lane would keep its slot until the captain
# answers. It qualifies when the hold is open on the task id, pr= and
# ready_evidence=pass for that PR and the copy's head are recorded, the
# project's merger is another home, the latest status event is the worker's
# done line (no decision or blocker open), and no steer arrived since. The
# slot goes back and nothing else changes: no handoff is written or sent, the
# hold stays, and a steer through bin/fm-send.sh unparks the lane as for any
# parked task. The attempt key is "held <url> <head> <done-at>". Nothing
# releases a held lane's no-mistakes run, so a live run keeps that attempt spent
# until the lane is steered and finishes again.
# Each handoff record (PR URL and head) is attempted once: the sweep writes it to
# state/<id>.park-attempt and starts `park` in its own session, so the watcher's
# check bound cannot cut it off half way. Its log is state/<id>.park-log. A
# park that refused because the copy is not safe to release stays silent, since
# that task keeps today's behaviour; a park that failed after it changed
# something writes state/<id>.park-report, which the next sweep prints once
# (the watcher wakes on it as `check: tree-park:`).
#
# park re-proves everything under the task's locks before it changes anything:
#   - the candidate rules above;
#   - the copy is clean (`git status --porcelain --untracked-files=all`, apart
#     from the harness wiring bin/fm-teardown.sh also exempts), on a branch,
#     with no commit missing from origin/<branch> after a fetch, and its HEAD
#     equals both origin/<branch> and the PR head the forge reports now;
#   - a no-mistakes task has no live run for the copy (`no-mistakes axi status`);
#   - the agent's busy verdict is idle.
# A refusal that can clear by itself (a busy agent, an unreadable fetch, forge
# head, or run, a live run, a stop the control plane could not prove) removes
# state/<id>.park-attempt so a later sweep tries again; one that names unsafe
# work in the copy keeps the attempt spent. The sweep also waits while the
# agent reads busy rather than starting a park that would refuse.
# It then takes the task's lifecycle lock (the control lock bin/fm-control.sh
# uses) and keeps it until the park ends: a busy lock leaves the agent running
# and frees the attempt for a later sweep. Under it, park stops the agent with
# `bin/fm-control.sh <id> exit --stop-background`, the control plane's verified
# stop for a finished agent, naming itself in FM_CONTROL_LOCK_HELD_BY so the
# control plane runs under park's lock; it refuses if the stop is not proven.
# Holding the project Treehouse lock and its record lock as well
# (bin/fm-teardown.sh's order; the project lock wait is FM_PARK_PROJECT_LOCK_WAIT,
# 60 s), it re-checks the copy, removes the harness wiring teardown removes,
# returns the slot with `treehouse return --force`, drops the slot claim, and
# rewrites the record:
# worktree= is removed (every slot-ownership scan reads that field, so a parked
# record must stop naming the slot) and parked=1, parked_branch=,
# parked_head=, parked_worktree=, and parked_at= are added. The task record,
# its backlog item, its merge poll, and its status are left as they were.
# A step that refuses after the stop (a busy project or record lock, a copy that
# changed while the agent exited, a return that failed with the copy intact)
# relaunches the agent in its own copy under the lifecycle lock with a note, so
# the task is back where it was, and writes state/<id>.park-report with the
# reason; a reason that can clear by itself frees the attempt. A relaunch that
# fails is reported with the command that finishes it.
#
# A ready branch parks the same way. A ship whose worker finished as a pushed
# branch with no PR (the CI slots gate held its opening; bin/fm-ready-branch.sh
# records ready_branch=, and runs park right after) is a candidate when it has
# ready_branch= and no pr=, and fm_office_task_ready_branch_waiting holds: the
# latest event is a stamped done line, no decision is open, and no steer arrived
# since. There is no merge handoff, released run or forge head to check. park
# then proves the copy clean, on the recorded ready branch, and equal to
# origin/<branch> after a fetch, so the pushed branch is the proof; the rest of
# park is unchanged. The sweep's one attempt is keyed on the branch and the done
# line's stamp, so a branch released and finished again is parked again.
# unpark follows origin/<branch> for it (no PR to ask) and its relaunch note
# says the branch waited for a CI slot.
#
# unpark runs from bin/fm-send.sh before a steer to a parked task is recorded.
# Under the project lock it first leases in place every slot this home's
# records still name (fm_treehouse_lease_recorded_slots, as bin/fm-spawn.sh
# does before its own get), then leases a fresh slot (`treehouse get --lease`) and
# claims it, fetches the PR branch, and checks out the PR's current head there:
# the forge's PR head, or origin/<branch> when the forge cannot be read. That
# head may have moved since the park (a restack by the merger home, an update
# from the forge); the parked copy held nothing unpushed, so no work is lost. It
# refuses when the forge reports the PR closed or merged or the branch is gone.
# It then restores worktree= and drops the parked fields, and relaunches the
# worker through `bin/fm-control.sh <id> relaunch --note-file`, whose note tells
# the replacement that its copy is fresh, names a moved head, and says its steer
# is in its inbox. Any failure returns the fresh slot and restores the parked
# record, so a refused unpark leaves the task parked and exits nonzero; when the
# rollback itself cannot finish, the error names the copy still leased.
#
# bin/fm-teardown.sh treats a parked record as one with no copy to return, for a
# parked ready branch too; it never deletes the pushed branch.
#
# Idle stop (FLEET-401): a waiting worker's agent holds memory for nothing. When
# a task is no park candidate, the sweep stops its agent and keeps its copy when
# all of these hold:
#   - kind=ship or scout, not parked, not already stopped, on a herdr or rex
#     backend, with its recorded copy present;
#   - its latest status event (merge-handoff-* lines read past) is either a
#     paused line whose tags declare an external wait - [cause=external],
#     [dep=...], or [wait=<kind>] other than [wait=job] - or, for a ship, a done
#     line whose PR this home merges itself: pr= recorded, no merge handoff,
#     and the project's merger (bin/fm-project-mode.sh --merger) unset or this
#     home;
#   - no decision is open apart from merge-handoff-* keys;
#   - no steer reached its inbox since that line (fm_office_inbox_quiet_since);
#   - that line and the last turn end are both FM_IDLE_STOP_SECS (default 900)
#     seconds old, the agent reads idle, and a no-mistakes ship has no live run.
# Each declaring line is attempted once (state/<id>.idle-stop-attempt); a
# refusal that can clear frees it. stop re-checks under the task's control lock
# and the inbox-delivery lock fm-send writes under, writes state/<id>.idle-stop
# (the declaring line) before it stops the agent with `bin/fm-control.sh <id>
# exit`, and removes it if the stop is not proven. An agent with background work
# still running opens Claude's exit picker instead; the stop sends Escape to
# cancel it, never stops that work, and refuses. Nothing is written to the
# status log, so the worker's own declared wait stands.
# A text steer brings it back: bin/fm-send.sh runs unpark, which relaunches the
# agent in its own copy under the control lock with a note and removes the
# record; so does any bin/fm-control.sh relaunch. A steer that raced the stop is
# caught by the next sweep, which runs unpark once per newest unread inbox
# message (state/<id>.idle-stop-steer) and reports a failed relaunch. A later park of a
# stopped task accepts its `unknown missing` busy verdict, keeps the agent
# stopped if the park fails, and drops the record once parked.
# Exit codes: 0 done (or nothing to do), 1 refused or failed, 2 usage.
set -eu

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"

# shellcheck source=bin/fm-pr-lib.sh
. "$SCRIPT_DIR/fm-pr-lib.sh"
# shellcheck source=bin/fm-wake-lib.sh
. "$SCRIPT_DIR/fm-wake-lib.sh"
# shellcheck source=bin/fm-backend.sh
. "$SCRIPT_DIR/fm-backend.sh"
# shellcheck source=bin/fm-busy-lib.sh
. "$SCRIPT_DIR/fm-busy-lib.sh"
# shellcheck source=bin/fm-control-lib.sh
. "$SCRIPT_DIR/fm-control-lib.sh"
# shellcheck source=bin/fm-nm-run-lib.sh
. "$SCRIPT_DIR/fm-nm-run-lib.sh"
# shellcheck source=bin/fm-parent-channel-lib.sh
. "$SCRIPT_DIR/fm-parent-channel-lib.sh"
# shellcheck source=bin/fm-office-authority-lib.sh
. "$SCRIPT_DIR/fm-office-authority-lib.sh"
# shellcheck source=bin/fm-timeout-lib.sh
. "$SCRIPT_DIR/fm-timeout-lib.sh"
# shellcheck source=bin/fm-task-inbox-lib.sh
. "$SCRIPT_DIR/fm-task-inbox-lib.sh"

die() { printf 'error: %s\n' "$*" >&2; exit 1; }
refuse() { printf 'not parked: %s\n' "$*" >&2; exit 1; }
# A refusal that may clear by itself (a busy agent, an unreadable forge or run,
# a stop the control plane could not prove) frees the handoff's one attempt so
# the next sweep tries again; one that names unsafe work keeps it spent.
retry_later() {
  rm -f "$STATE/$ID.park-attempt"
  refuse "$* (retried on a later sweep)"
}

park_meta_value() {  # <key>
  fm_meta_get "$META" "$1"
}

park_home_id() {
  local rc=0 id
  id=$(fm_parent_channel_home_id "$FM_HOME") || rc=$?
  case "$rc" in
    0) printf '%s\n' "$id" ;;
    1) printf 'main\n' ;;
    *) return 1 ;;
  esac
}

park_record_line() {  # <file>: the one line of a single-line record, or fail
  [ -f "$1" ] && [ ! -L "$1" ] || return 1
  cat "$1" 2>/dev/null
}

# The captain-held half of park_candidate (header). Sets PARK_HANDOFF to the
# attempt key for this finished lane: the PR URL, its ready head and the done
# line's epoch, so a lane that is steered and finishes again parks again.
# Returns 1 with PARK_WHY unset for any near miss, so the caller keeps its
# "not handed" reason.
park_held_candidate() {  # <self-home-id>
  local self=$1 status="$STATE/$ID.status" last verb done_at evidence verdict rhead rurl merger rc=0
  [ -f "$status" ] && [ ! -L "$status" ] && [ -r "$status" ] || return 1
  [ -z "$(status_open_decisions "$status" ship)" ] || return 1
  last=$(_fm_status_latest_event "$status" merge-handoff-)
  status_line_verb "$last" verb
  [ "$verb" = "done" ] || return 1
  done_at=$(status_line_at_epoch "$last") || return 1
  fm_office_inbox_quiet_since "$STATE" "$ID" "$done_at" || return 1
  evidence=$(park_meta_value ready_evidence)
  read -r verdict rhead rurl _ <<EOF
$evidence
EOF
  [ "$verdict" = pass ] && [ "$rurl" = "$PARK_URL" ] \
    && [ "$rhead" = "$(git -C "$PARK_WT" rev-parse --verify --quiet HEAD 2>/dev/null)" ] || return 1
  merger=$("$SCRIPT_DIR/fm-project-mode.sh" --merger "$(basename "$PARK_PROJ")" 2>/dev/null) || return 1
  [ -n "$merger" ] && [ "$merger" != "$self" ] || return 1
  FM_STATE_OVERRIDE="$STATE" "$SCRIPT_DIR/fm-captain-hold.sh" open "$ID" --distinguish-absent >/dev/null 2>&1 || rc=$?
  [ "$rc" = 0 ] || return 1
  PARK_HANDOFF="held $PARK_URL $rhead $done_at"
}

# The local candidate rules from the header. Sets PARK_WT, PARK_PROJ, PARK_URL,
# PARK_HANDOFF, PARK_MODE, PARK_BACKEND; returns 1 with PARK_WHY set otherwise.
park_candidate() {
  local kind self
  PARK_WHY=
  [ -f "$META" ] && [ ! -L "$META" ] || { PARK_WHY="no task record"; return 1; }
  kind=$(park_meta_value kind)
  [ "${kind:-ship}" = ship ] || { PARK_WHY="not a ship"; return 1; }
  [ "$(park_meta_value parked)" != 1 ] || { PARK_WHY="already parked"; return 1; }
  PARK_BACKEND=$(fm_backend_of_meta "$META")
  case "$PARK_BACKEND" in
    herdr|rex) ;;
    *) PARK_WHY="backend $PARK_BACKEND cannot relaunch a worker whose endpoint is gone"; return 1 ;;
  esac
  PARK_WT=$(park_meta_value worktree)
  PARK_PROJ=$(park_meta_value project)
  [ -n "$PARK_WT" ] && [ -d "$PARK_WT" ] || { PARK_WHY="no recorded copy"; return 1; }
  fm_treehouse_pool_slot "$PARK_PROJ" "$PARK_WT" || { PARK_WHY="copy is not a Treehouse pool slot"; return 1; }
  fm_treehouse_slot_owner_state "$PARK_WT" "$ID"
  case "$FM_TREEHOUSE_SLOT_OWNER" in
    mine|absent) ;;
    *) PARK_WHY="pool slot claim is $FM_TREEHOUSE_SLOT_OWNER"; return 1 ;;
  esac
  PARK_URL=$(park_meta_value pr)
  PARK_READY=$(park_meta_value ready_branch)
  PARK_MODE=$(park_meta_value mode)
  [ -n "$PARK_MODE" ] || PARK_MODE=no-mistakes
  if [ -z "$PARK_URL" ]; then
    # A pushed ready branch with no PR (bin/fm-ready-branch.sh): it waits for a
    # CI slot, not for a merger, and no pipeline run was ever started for it.
    [ -n "$PARK_READY" ] || { PARK_WHY="no recorded PR or ready branch"; return 1; }
    fm_office_task_ready_branch_waiting "$STATE" "$ID" || { PARK_WHY="task is not waiting, finished and unsteered, for a CI slot"; return 1; }
    PARK_HANDOFF="ready-branch $PARK_READY $FM_OFFICE_READY_DONE_AT"
    return 0
  fi
  self=$(park_home_id) || { PARK_WHY="this home's identity marker is unusable"; return 1; }
  if ! PARK_HANDOFF=$(park_record_line "$STATE/$ID.merge-handoff"); then
    # No handoff record: bin/fm-pr-check.sh hands nothing over while the task has
    # an open captain hold, so a finished, held lane is accepted on its own proof.
    park_held_candidate "$self" || { PARK_WHY=${PARK_WHY:-"PR not handed to another home's merger"}; return 1; }
    return 0
  fi
  [ "${PARK_HANDOFF%% *}" = "$PARK_URL" ] || { PARK_WHY="handoff record names another PR"; return 1; }
  fm_office_task_landing "$STATE" "$ID" "$self" || fm_office_task_merge_watched "$STATE" "$ID" handed \
    || { PARK_WHY="task is not waiting on its merger"; return 1; }
  if [ "$PARK_MODE" = no-mistakes ]; then
    [ "$(park_record_line "$STATE/$ID.nm-released" || true)" = "$PARK_HANDOFF" ] \
      || { PARK_WHY="its no-mistakes run has not been released for this handoff"; return 1; }
  fi
}

# Tracked changes and untracked paths, apart from the harness wiring
# bin/fm-teardown.sh's ship safety check also exempts.
park_copy_dirt() {  # <worktree>
  local raw
  raw=$(git -C "$1" status --porcelain --untracked-files=all 2>/dev/null) || { printf 'unreadable\n'; return 0; }
  printf '%s\n' "$raw" | grep -vE '^\?\? (\.claude/|\.fm-(grok|kimi)-turnend$)' | grep -v '^$' || true
}

# The copy is clean, on a branch, and its HEAD equals origin/<branch> after a
# fetch and, for a PR, the forge's PR head; for a ready branch the copy's branch
# is the recorded one instead. Sets PARK_BRANCH and PARK_HEAD.
park_copy_preserved() {
  local dirt remote
  PARK_TRANSIENT=0
  dirt=$(park_copy_dirt "$PARK_WT")
  [ -z "$dirt" ] || { PARK_WHY="copy has uncommitted changes"; return 1; }
  PARK_BRANCH=$(git -C "$PARK_WT" symbolic-ref --quiet --short HEAD 2>/dev/null) || { PARK_WHY="copy is not on a branch"; return 1; }
  PARK_HEAD=$(git -C "$PARK_WT" rev-parse HEAD 2>/dev/null) || { PARK_WHY="copy head cannot be read"; return 1; }
  fm_run_timed 60 git -C "$PARK_WT" fetch --quiet origin "+refs/heads/$PARK_BRANCH:refs/remotes/origin/$PARK_BRANCH" >/dev/null 2>&1 \
    || { PARK_WHY="origin/$PARK_BRANCH cannot be fetched"; PARK_TRANSIENT=1; return 1; }
  remote=$(git -C "$PARK_WT" rev-parse --verify --quiet "refs/remotes/origin/$PARK_BRANCH^{commit}" 2>/dev/null) \
    || { PARK_WHY="origin/$PARK_BRANCH does not exist"; return 1; }
  [ -z "$(git -C "$PARK_WT" rev-list "$remote..HEAD" 2>/dev/null)" ] || { PARK_WHY="copy has commits not on origin/$PARK_BRANCH"; return 1; }
  [ "$remote" = "$PARK_HEAD" ] || { PARK_WHY="copy head $PARK_HEAD is not origin/$PARK_BRANCH $remote"; return 1; }
  # A ready branch has no PR for the forge to name; the pushed branch is the whole proof.
  if [ -z "$PARK_URL" ]; then
    [ "$PARK_BRANCH" = "$PARK_READY" ] || { PARK_WHY="copy is on $PARK_BRANCH, not the recorded ready branch $PARK_READY"; return 1; }
    return 0
  fi
  park_forge_pr "$PARK_WT" || { PARK_WHY="the forge's PR head cannot be read"; PARK_TRANSIENT=1; return 1; }
  [ "$FORGE_HEAD" = "$PARK_HEAD" ] || { PARK_WHY="copy head $PARK_HEAD is not the PR head $FORGE_HEAD"; return 1; }
}

park_forge_pr() {  # <dir>: sets FORGE_STATE and FORGE_HEAD from the forge
  local out
  FORGE_STATE=''
  FORGE_HEAD=''
  fm_pr_url_parse "$PARK_URL" && [ "$FM_PR_PROVIDER" = github ] || return 1
  out=$(cd "$1" && fm_run_timed 30 gh pr view "$PARK_URL" --json state,headRefOid -q '.state + " " + .headRefOid' 2>/dev/null) || return 1
  FORGE_STATE=${out%% *}
  FORGE_HEAD=${out#* }
  [ -n "$FORGE_STATE" ] && fm_pr_head_valid "$FORGE_HEAD" || return 1
}

park_agent_idle() {
  local verdict
  verdict=$(fm_busy_classify_meta "$META" "$ID" "$STATE")
  case "$verdict" in
    idle*|dead*) ;;
    # The stop this script recorded is the control plane's proof the agent is gone.
    "unknown missing") [ -f "$STATE/$ID.idle-stop" ] || { PARK_WHY="its agent reads '$verdict', not idle"; return 1; } ;;
    *) PARK_WHY="its agent reads '$verdict', not idle"; return 1 ;;
  esac
}

park_no_live_run() {
  local out
  PARK_TRANSIENT=0
  [ "$PARK_MODE" = no-mistakes ] || return 0
  out=$(cd "$PARK_WT" && fm_run_timed 30 no-mistakes axi status 2>/dev/null) || { PARK_WHY="its no-mistakes run cannot be read"; PARK_TRANSIENT=1; return 1; }
  if [ "$(fm_nm_strip_quotes "$(fm_nm_field "$out" current_branch)")" = "$PARK_BRANCH" ] \
    && [ "$(fm_nm_strip_quotes "$(fm_nm_field "$out" runs_on_current_branch)")" = 0 ]; then
    return 0
  fi
  ! fm_nm_run_is_active "$out" || { PARK_WHY="its no-mistakes run is still active"; return 1; }
}

# 0 when a paused line's tags, before its note, declare a wait on something
# outside the worker: [cause=external], [dep=...], or [wait=<kind>] other than
# [wait=job]. A plain paused line may hide the worker's own running job.
idle_stop_external_wait() {  # <status-line>
  local tags="${1%%]: *}]"
  ! status_is_job_wait "$1" || return 1
  case "$1" in *']: '*) ;; *) return 1 ;; esac
  case "$tags" in *'[cause=external]'*|*'[dep='*|*'[wait='*) return 0 ;; esac
  return 1
}

# The idle-stop candidate rules from the header. Sets IDLE_LINE (the declaring
# status line) and PARK_WT, PARK_BRANCH and PARK_MODE for park_no_live_run;
# returns 1 with PARK_WHY set otherwise.
idle_stop_candidate() {
  local kind status verb at since turn self merger
  PARK_WHY=
  [ -f "$META" ] && [ ! -L "$META" ] || { PARK_WHY="no task record"; return 1; }
  kind=$(park_meta_value kind)
  case "${kind:-ship}" in ship|scout) ;; *) PARK_WHY="not a ship or scout"; return 1 ;; esac
  [ "$(park_meta_value parked)" != 1 ] || { PARK_WHY="already parked"; return 1; }
  [ ! -e "$STATE/$ID.idle-stop" ] || { PARK_WHY="already stopped"; return 1; }
  case "$(fm_backend_of_meta "$META")" in
    herdr|rex) ;;
    *) PARK_WHY="its backend cannot relaunch a stopped worker"; return 1 ;;
  esac
  PARK_WT=$(park_meta_value worktree)
  [ -n "$PARK_WT" ] && [ -d "$PARK_WT" ] || { PARK_WHY="no recorded copy"; return 1; }
  status=$STATE/$ID.status
  [ -f "$status" ] && [ ! -L "$status" ] || { PARK_WHY="no status log"; return 1; }
  IDLE_LINE=$(_fm_status_latest_event "$status" merge-handoff-)
  status_line_verb "$IDLE_LINE" verb
  case "$verb" in
    paused) idle_stop_external_wait "$IDLE_LINE" || { PARK_WHY="its latest line declares no external wait"; return 1; } ;;
    done)
      # A done ship whose ready PR this home merges itself: no handoff parks it.
      [ "${kind:-ship}" = ship ] && [ -n "$(park_meta_value pr)" ] || { PARK_WHY="done with no PR"; return 1; }
      [ ! -e "$STATE/$ID.merge-handoff" ] || { PARK_WHY="its PR was handed to another home's merger"; return 1; }
      self=$(park_home_id) || { PARK_WHY="this home's identity marker is unusable"; return 1; }
      merger=$("$SCRIPT_DIR/fm-project-mode.sh" --merger "$(basename "$(park_meta_value project)")" 2>/dev/null) \
        || { PARK_WHY="its project's merger cannot be read"; return 1; }
      [ -z "$merger" ] || [ "$merger" = "$self" ] || { PARK_WHY="another home merges its PR"; return 1; }
      ;;
    *) PARK_WHY="its latest line is not a paused or done line"; return 1 ;;
  esac
  ! status_open_decisions "$status" ship | grep -qv '^merge-handoff-' || { PARK_WHY="a decision is open"; return 1; }
  at=$(status_line_at_epoch "$IDLE_LINE") || { PARK_WHY="its latest line has no time"; return 1; }
  fm_office_inbox_quiet_since "$STATE" "$ID" "$at" || { PARK_WHY="a steer reached it since its latest line"; return 1; }
  since=$at
  turn=$(fm_office_file_mtime "$STATE/$ID.turn-ended" 2>/dev/null) || turn=
  case "$turn" in ''|*[!0-9]*) ;; *) [ "$turn" -le "$since" ] || since=$turn ;; esac
  [ $(( $(date +%s) - since )) -ge "${FM_IDLE_STOP_SECS:-900}" ] || { PARK_WHY="quiet for less than ${FM_IDLE_STOP_SECS:-900} s"; return 1; }
  PARK_MODE=$(park_meta_value mode)
  [ -n "$PARK_MODE" ] || PARK_MODE=no-mistakes
  [ "${kind:-ship}" = ship ] || PARK_MODE=none
  PARK_BRANCH=$(git -C "$PARK_WT" symbolic-ref --quiet --short HEAD 2>/dev/null) || PARK_BRANCH=
}

# Rewrite the record without the keys <drop-regex> matches, adding <line>s.
# New lines go before the first pr_at= or pr= line, because the PR identity
# parse (fm_pr_metadata_identity_parse) refuses unknown fields after pr=.
park_rewrite_meta() {  # <drop-regex> <line>...
  local drop=$1 tmp line placed=0
  shift
  tmp=$(mktemp "$STATE/.fm-tree-park-meta.XXXXXX") || return 1
  cp -p "$META" "$tmp" 2>/dev/null || { rm -f "$tmp"; return 1; }
  {
    while IFS= read -r line || [ -n "$line" ]; do
      if printf '%s\n' "$line" | grep -qE "^($drop)="; then continue; fi
      case "$line" in
        pr_at=*|pr=*)
          if [ "$placed" = 0 ]; then
            [ "$#" -eq 0 ] || printf '%s\n' "$@"
            placed=1
          fi
          ;;
      esac
      printf '%s\n' "$line"
    done < "$META"
    [ "$placed" = 1 ] || [ "$#" -eq 0 ] || printf '%s\n' "$@"
  } > "$tmp" || { rm -f "$tmp"; return 1; }
  mv -f -- "$tmp" "$META" || { rm -f "$tmp"; return 1; }
}

LOCKS_HELD=()
park_lock() {  # <path> try|wait
  if [ "$2" = try ]; then
    fm_lock_try_acquire "$1" || return 1
  else
    fm_lock_acquire_wait "$1" || return 1
  fi
  LOCKS_HELD+=("$1")
}
park_unlock_all() {
  local i
  for ((i=${#LOCKS_HELD[@]} - 1; i >= 0; i--)); do
    fm_lock_release "${LOCKS_HELD[$i]}" || true
  done
  LOCKS_HELD=()
}
trap park_unlock_all EXIT

# The control lock is already held (cmd_park takes it before the stop); this
# adds the project Treehouse lock and the record lock, in teardown's order.
park_take_locks() {
  local project_lock
  project_lock=$(fm_treehouse_project_lock_path "$PARK_PROJ") || { PARK_WHY="the project Treehouse lock cannot be resolved"; return 1; }
  fm_lock_acquire_wait_max "$project_lock" "${FM_PARK_PROJECT_LOCK_WAIT:-60}" || { PARK_WHY="another slot allocation or return holds the project lock"; PARK_TRANSIENT=1; return 1; }
  LOCKS_HELD+=("$project_lock")
  park_lock "$(fm_meta_lock_path "$META")" wait || { PARK_WHY="the task record cannot be locked"; PARK_TRANSIENT=1; return 1; }
}

# Release every lock above the control lock (LOCKS_HELD[0]): the control plane's
# relaunch takes the record lock itself.
park_release_above_control() {
  local i
  for ((i=${#LOCKS_HELD[@]} - 1; i >= 1; i--)); do
    fm_lock_release "${LOCKS_HELD[$i]}" || true
  done
  LOCKS_HELD=("${LOCKS_HELD[0]}")
}

park_report() {  # <text>: an actionable failure for the next sweep to print once
  printf '%s\n' "$*" >> "$STATE/$ID.park-report" 2>/dev/null || true
  printf 'error: %s\n' "$*" >&2
}

# The agent was stopped for a park that cannot finish. Under the control lock
# still held, relaunch it in its own copy so the task is back where it was, and
# report why for the next sweep. <retry> is 1 for a reason that can clear by
# itself, which frees the handoff's park attempt. When the relaunch fails, say
# so with the command that finishes it.
park_restore_agent() {  # <why> <retry>
  local why=$1 retry=$2 note out
  park_release_above_control
  [ "$retry" != 1 ] || rm -f "$STATE/$ID.park-attempt"
  # An agent the idle stop had already stopped stays stopped; a steer relaunches it.
  if [ "$PARK_WAS_STOPPED" = 1 ]; then
    park_report "$ID was not parked: $why; its agent stays stopped (state/$ID.idle-stop)"
    exit 1
  fi
  note=$(mktemp "${TMPDIR:-/tmp}/fm-tree-park-note.XXXXXX") \
    || { park_report "$ID's agent was stopped to park its copy, but $why, and it could not be relaunched (no note file); relaunch it with bin/fm-control.sh $ID relaunch --note <text>"; exit 1; }
  printf '%s\n' \
    "You were stopped so your copy could be returned to the pool, but that did not finish: $why." \
    "Nothing in your copy changed, and your branch stays pushed; your earlier conversation is gone." \
    "Read your steering inbox now. If it holds nothing new, your last done line stands: stop." > "$note"
  if out=$(FM_CONTROL_LOCK_HELD_BY="$PARK_SELF_PID" "$SCRIPT_DIR/fm-control.sh" "$ID" relaunch --note-file "$note" --reason park-restore 2>&1); then
    rm -f "$note"
    park_report "$ID was not parked: $why; its agent was relaunched in its copy"
  else
    rm -f "$note"
    park_report "$ID's agent was stopped to park its copy, but $why, and it could not be relaunched ($(printf '%s' "$out" | tr '\n' ' ' | cut -c1-200)); relaunch it with bin/fm-control.sh $ID relaunch --note <text>"
  fi
  exit 1
}

park_remove_wiring() {  # <worktree>
  local path harness
  harness=$(park_meta_value harness)
  rm -f "$1/.claude/settings.local.json" "$1/.opencode/plugins/fm-turn-end.js" \
    "$1/.opencode/plugins/fm-busy-state.js" "$1/.fm-grok-turnend" "$1/.fm-kimi-turnend"
  while IFS= read -r path; do
    case "$path" in "$1"/*) ;; *) continue ;; esac
    git -C "$1" ls-files --error-unmatch -- "$path" >/dev/null 2>&1 && continue
    rm -f "$path"
  done <<EOF
$(fm_control_harness_wiring_paths "$harness" "$1" "$STATE" "$ID" 2>/dev/null || true)
EOF
}

PARK_WAS_STOPPED=0
cmd_park() {
  local out parked_at
  park_candidate || refuse "$ID: $PARK_WHY"
  [ ! -f "$STATE/$ID.idle-stop" ] || PARK_WAS_STOPPED=1
  park_agent_idle || retry_later "$ID: $PARK_WHY"
  if ! park_copy_preserved; then
    [ "$PARK_TRANSIENT" = 1 ] && retry_later "$ID: $PARK_WHY"
    refuse "$ID: $PARK_WHY"
  fi
  if ! park_no_live_run; then
    case "$PARK_HANDOFF" in held\ *) [ "$PARK_TRANSIENT" = 1 ] || refuse "$ID: $PARK_WHY" ;; esac
    retry_later "$ID: $PARK_WHY"
  fi
  # The task's lifecycle lock comes before the stop and is held until the park
  # ends, so no other action can start between the stop and the return (the
  # control plane runs its stop and any relaunch under it, FM_CONTROL_LOCK_HELD_BY).
  # A busy lock leaves the agent running and the park for a later sweep.
  fm_current_pid PARK_SELF_PID || die "cannot read this process's pid"
  park_lock "$STATE/.control-$ID.lock" try || retry_later "$ID: another lifecycle action is running for the task, so its agent was left running"
  out=$(FM_CONTROL_LOCK_HELD_BY="$PARK_SELF_PID" "$SCRIPT_DIR/fm-control.sh" "$ID" exit --stop-background 2>&1) \
    || retry_later "$ID: the control plane could not prove its agent stopped: $(printf '%s' "$out" | tr '\n' ' ' | cut -c1-200)"
  # From here the agent is stopped: any refusal relaunches it (park_restore_agent).
  PARK_TRANSIENT=0
  park_take_locks || park_restore_agent "$PARK_WHY" "$PARK_TRANSIENT"
  # Everything is re-read under the locks: a steer, a commit made while the
  # agent exited, or a new head all keep today's behaviour.
  if ! park_candidate || ! park_copy_preserved; then
    park_restore_agent "the copy can no longer be released ($PARK_WHY)" "${PARK_TRANSIENT:-0}"
  fi
  park_remove_wiring "$PARK_WT"
  if ! out=$( (cd "$PARK_PROJ" && fm_run_timed 120 treehouse return --force "$PARK_WT") 2>&1 ); then
    out="treehouse return failed for $PARK_WT, so the slot is still its: $(printf '%s' "$out" | tr '\n' ' ' | cut -c1-200)"
    # A copy the failed return left intact takes its agent back; one it did not
    # is reported as it was, for a person to look at.
    if park_candidate && park_copy_preserved; then
      park_restore_agent "$out" 0
    fi
    park_report "$ID's agent was stopped to park its copy, but $out"
    exit 1
  fi
  fm_treehouse_slot_owner_release "$PARK_WT" "$ID"
  parked_at=$(date +%s)
  if ! park_rewrite_meta 'worktree|parked|parked_branch|parked_head|parked_worktree|parked_at' \
      parked=1 "parked_branch=$PARK_BRANCH" "parked_head=$PARK_HEAD" "parked_worktree=$PARK_WT" "parked_at=$parked_at"; then
    park_report "$ID's copy $PARK_WT was returned to the pool, but its record could not be rewritten and still names that slot; in $META by hand remove worktree= and add, before pr_at= (or pr= when there is none), parked=1, parked_branch=$PARK_BRANCH, parked_head=$PARK_HEAD, parked_worktree=$PARK_WT and parked_at=$parked_at"
    exit 1
  fi
  git -C "$PARK_PROJ" branch -D "$PARK_BRANCH" >/dev/null 2>&1 || true
  printf '%s\n' "$PARK_HANDOFF" > "$STATE/$ID.park-attempt" || true
  # The parked record now owns the stopped agent, and unpark brings it back.
  rm -f "$STATE/$ID.idle-stop" "$STATE/$ID.idle-stop-attempt" "$STATE/$ID.idle-stop-steer"
  if [ -n "$PARK_URL" ]; then
    printf 'parked: %s returned its copy %s; its PR %s waits on its merger at %s\n' "$ID" "$PARK_WT" "$PARK_URL" "$PARK_HEAD"
  else
    printf 'parked: %s returned its copy %s; its branch %s waits for a CI slot at %s\n' "$ID" "$PARK_WT" "$PARK_BRANCH" "$PARK_HEAD"
  fi
}

# Stop a waiting worker's agent and keep its copy (the idle stop in the header).
idle_stop_refuse() {  # <retry> <why>
  [ "$1" != 1 ] || rm -f "$STATE/$ID.idle-stop-attempt"
  printf 'not stopped: %s: %s\n' "$ID" "$2" >&2
  exit 1
}

cmd_stop() {
  local out inbox_lock rc=0
  idle_stop_candidate || idle_stop_refuse 0 "$PARK_WHY"
  park_agent_idle || idle_stop_refuse 1 "$PARK_WHY"
  park_no_live_run || idle_stop_refuse 1 "$PARK_WHY"
  fm_current_pid PARK_SELF_PID || die "cannot read this process's pid"
  park_lock "$STATE/.control-$ID.lock" try || idle_stop_refuse 1 "another lifecycle action is running for the task"
  # fm-send writes under this lock, so no steer lands between the re-check and the stop.
  inbox_lock=$(fm_task_inbox_delivery_lock_path "$STATE" "$ID")
  fm_task_inbox_lock_acquire "$inbox_lock" || idle_stop_refuse 1 "its inbox delivery lock is busy"
  LOCKS_HELD+=("$inbox_lock")
  idle_stop_candidate || idle_stop_refuse 0 "$PARK_WHY"
  park_agent_idle || idle_stop_refuse 1 "$PARK_WHY"
  # Written before the stop, so a steer that races it still relaunches the worker.
  printf '%s\n' "$IDLE_LINE" > "$STATE/$ID.idle-stop" || idle_stop_refuse 1 "its stop record could not be written"
  out=$(FM_CONTROL_LOCK_HELD_BY="$PARK_SELF_PID" "$SCRIPT_DIR/fm-control.sh" "$ID" exit 2>&1) || rc=$?
  if [ "$rc" != 0 ]; then
    rm -f "$STATE/$ID.idle-stop"
    if [ "$rc" = 3 ]; then
      # Its background work keeps running: cancel the exit, never stop that work.
      "$SCRIPT_DIR/fm-send.sh" "$ID" --key Escape >/dev/null 2>&1 \
        || park_report "$ID's agent shows Claude's background-task exit picker after an idle stop was backed out, and Escape could not be sent; press Escape in its pane"
      idle_stop_refuse 0 "its agent still runs background work"
    fi
    idle_stop_refuse 0 "the control plane could not prove its agent stopped: $(printf '%s' "$out" | tr '\n' ' ' | cut -c1-200)"
  fi
  printf 'stopped: %s waits idle (%s); a steer relaunches it in its copy %s\n' "$ID" "$IDLE_LINE" "$PARK_WT"
}

UNPARK_WT=
# Return the fresh slot and drop its claim. A slot treehouse would not take back
# stays leased and keeps its claim, so nothing else is handed it, and this fails.
unpark_rollback() {
  [ -n "$UNPARK_WT" ] || return 0
  if ! ( cd "$PARK_PROJ" && fm_run_timed 120 treehouse return --force "$UNPARK_WT" ) >/dev/null 2>&1; then
    printf 'warning: could not return the fresh copy %s for %s, so it stays leased and claimed for it; run treehouse return --force %s from %s, then remove %s\n' \
      "$UNPARK_WT" "$ID" "$UNPARK_WT" "$PARK_PROJ" "${UNPARK_WT%/*}/.fm-slot-owner" >&2
    return 1
  fi
  fm_treehouse_slot_owner_release "$UNPARK_WT" "$ID"
  UNPARK_WT=
}

unpark_refuse() {  # <reason>: the record is still parked; return the fresh slot
  unpark_rollback || true
  die "$*"
}

cmd_unpark() {
  local head old branch remote rc note out project_lock moved=
  [ -f "$META" ] && [ ! -L "$META" ] || die "$ID has no task record"
  if [ "$(park_meta_value parked)" != 1 ] && [ -f "$STATE/$ID.idle-stop" ]; then
    unpark_idle_stop
    return 0
  fi
  [ "$(park_meta_value parked)" = 1 ] || { printf 'unparked: %s is not parked\n' "$ID"; return 0; }
  PARK_PROJ=$(park_meta_value project)
  PARK_URL=$(park_meta_value pr)
  branch=$(park_meta_value parked_branch)
  old=$(park_meta_value parked_head)
  if [ -z "$PARK_PROJ" ] || [ ! -d "$PARK_PROJ" ] || [ -z "$branch" ] || ! fm_pr_head_valid "$old"; then
    die "$ID's parked record is incomplete (project, parked_branch, parked_head)"
  fi
  project_lock=$(fm_treehouse_project_lock_path "$PARK_PROJ") || die "the project Treehouse lock for $PARK_PROJ cannot be resolved"
  fm_lock_acquire_wait_max "$project_lock" 60 || die "another slot allocation or return holds the project lock for $PARK_PROJ"
  LOCKS_HELD+=("$project_lock")
  park_lock "$(fm_meta_lock_path "$META")" wait || die "$ID's record cannot be locked"
  [ "$(park_meta_value parked)" = 1 ] || { park_unlock_all; printf 'unparked: %s is not parked\n' "$ID"; return 0; }
  # As bin/fm-spawn.sh does before its own get: lease every slot this home's
  # records still name and claim, so get cannot hand out and reset one of them.
  fm_treehouse_lease_recorded_slots "$PARK_PROJ" "$STATE"/*.meta \
    || die "could not lease the pool slots this home's task records still name ($FM_TREEHOUSE_SLOT_LEASE_ERROR); $ID stays parked"
  UNPARK_ROOT=$(fm_treehouse_spawn_root "$FM_HOME") || die "could not resolve which Treehouse pool this home's clone of $PARK_PROJ uses"
  UNPARK_WT=$(cd "$PARK_PROJ" && treehouse ${UNPARK_ROOT:+--root "$UNPARK_ROOT"} get --lease --lease-holder "$ID" 2>/dev/null) && [ -n "$UNPARK_WT" ] \
    || { UNPARK_WT=; die "treehouse get --lease could not lease a fresh copy for $ID from $PARK_PROJ"; }
  fm_treehouse_pool_slot "$PARK_PROJ" "$UNPARK_WT" || unpark_refuse "the leased copy for $ID is not a pool slot of $PARK_PROJ"
  fm_treehouse_slot_owner_claim "$UNPARK_WT" "$ID" "$FM_HOME" || unpark_refuse "could not claim the fresh copy for $ID"
  rc=0
  fm_run_timed 60 git -C "$UNPARK_WT" ls-remote --exit-code --heads origin "refs/heads/$branch" >/dev/null 2>&1 || rc=$?
  [ "$rc" != 2 ] || unpark_refuse "$ID's PR branch $branch is gone from origin"
  [ "$rc" = 0 ] || unpark_refuse "origin/$branch cannot be read for $ID"
  if ! fm_run_timed 60 git -C "$UNPARK_WT" fetch --quiet origin "+refs/heads/$branch:refs/remotes/origin/$branch" >/dev/null 2>&1 \
      || ! remote=$(git -C "$UNPARK_WT" rev-parse --verify --quiet "refs/remotes/origin/$branch^{commit}"); then
    unpark_refuse "origin/$branch cannot be fetched for $ID"
  fi
  head=$remote
  # A ready branch has no PR: origin's branch is the head to follow.
  if [ -n "$PARK_URL" ] && park_forge_pr "$UNPARK_WT"; then
    [ "$FORGE_STATE" = OPEN ] || unpark_refuse "$ID's PR $PARK_URL is $(printf '%s' "$FORGE_STATE" | tr '[:upper:]' '[:lower:]'), so it has nothing left to steer"
    head=$FORGE_HEAD
    git -C "$UNPARK_WT" cat-file -e "$head^{commit}" 2>/dev/null \
      || fm_run_timed 60 git -C "$UNPARK_WT" fetch --quiet origin "$head" >/dev/null 2>&1 \
      || unpark_refuse "the forge's PR head $head for $ID cannot be fetched"
  fi
  [ "$head" = "$old" ] || moved=1
  if ! git -C "$UNPARK_WT" checkout --quiet -B "$branch" "$head" 2>/dev/null \
      || ! git -C "$UNPARK_WT" branch --quiet --set-upstream-to="origin/$branch" "$branch" 2>/dev/null \
      || [ "$(git -C "$UNPARK_WT" rev-parse HEAD)" != "$head" ]; then
    unpark_refuse "could not check out $branch at $head in the fresh copy for $ID"
  fi
  park_rewrite_meta 'worktree|parked|parked_branch|parked_head|parked_worktree|parked_at' "worktree=$UNPARK_WT" \
    || unpark_refuse "could not record the fresh copy in $ID's record"
  park_unlock_all
  note=$(mktemp "${TMPDIR:-/tmp}/fm-tree-park-note.XXXXXX") || unpark_relaunch_failed "$branch" "$head" "the relaunch note could not be written"
  {
    if [ -n "$PARK_URL" ]; then
      printf '%s\n' "Your previous copy was returned to the pool while your PR $PARK_URL waited for its merger."
      [ -z "$moved" ] || printf '%s\n' "The PR head moved from $old to $head while your copy was parked: re-read the branch before you change anything."
      printf '%s\n' "This is a fresh copy of branch $branch at $head, the PR head now; your earlier conversation is gone."
    else
      printf '%s\n' "Your previous copy was returned to the pool while your branch $branch, pushed with no PR, waited for a CI slot."
      [ -z "$moved" ] || printf '%s\n' "The branch moved from $old to $head while your copy was parked: re-read it before you change anything."
      printf '%s\n' "This is a fresh copy of branch $branch at $head, the pushed head now; your earlier conversation is gone." \
        "Run your PR drain check before you open a PR; if it holds, report a new done line for the pushed branch and stop."
    fi
    printf '%s\n' \
      "Do not create the branch again: it is checked out. Read your steering inbox now for the instruction that brought you back."
  } > "$note"
  if ! out=$("$SCRIPT_DIR/fm-control.sh" "$ID" relaunch --note-file "$note" --reason unpark 2>&1); then
    rm -f "$note"
    unpark_relaunch_failed "$branch" "$head" "$(printf '%s' "$out" | tr '\n' ' ' | cut -c1-300)"
  fi
  rm -f "$note"
  printf 'unparked: %s relaunched in %s at %s%s\n' "$ID" "$UNPARK_WT" "$head" "${moved:+ (the PR head moved from $old)}"
}

# An idle-stopped worker kept its copy: relaunch it there, under the control lock
# the stop held, and drop the record. A failed relaunch keeps the record.
unpark_idle_stop() {
  local note out
  fm_current_pid PARK_SELF_PID || die "cannot read this process's pid"
  park_lock "$STATE/.control-$ID.lock" wait || die "$ID's control lock cannot be taken"
  [ -f "$STATE/$ID.idle-stop" ] || { printf 'unparked: %s is not stopped\n' "$ID"; return 0; }
  note=$(mktemp "${TMPDIR:-/tmp}/fm-tree-park-note.XXXXXX") || die "the relaunch note for $ID could not be written"
  printf '%s\n' \
    "You were stopped while you waited idle ($(cat "$STATE/$ID.idle-stop")); your copy and branch are as you left them, but your earlier conversation is gone." \
    "Read your steering inbox now for the instruction that brought you back." > "$note"
  if ! out=$(FM_CONTROL_LOCK_HELD_BY="$PARK_SELF_PID" "$SCRIPT_DIR/fm-control.sh" "$ID" relaunch --note-file "$note" --reason idle-stop 2>&1); then
    rm -f "$note"
    out="$ID's stopped worker could not be relaunched ($(printf '%s' "$out" | tr '\n' ' ' | cut -c1-300)); it stays stopped"
    [ "${FM_TREE_PARK_REPORT:-}" != 1 ] || park_report "$out; a steer waits unread in its inbox, relaunch it with bin/fm-control.sh $ID relaunch --note <text>"
    die "$out"
  fi
  rm -f "$note" "$STATE/$ID.idle-stop" "$STATE/$ID.idle-stop-steer"
  printf 'unparked: %s relaunched in its copy %s\n' "$ID" "$(park_meta_value worktree)"
}

# A relaunch that failed leaves no agent in the fresh copy, so the record goes
# back to parked and the copy back to the pool; a step that cannot finish is
# named, with the copy the record or the pool still holds.
unpark_relaunch_failed() {  # <branch> <head> <why>
  local project_lock lead="$ID was given the fresh copy $UNPARK_WT but its worker could not be relaunched ($3)"
  if ! project_lock=$(fm_treehouse_project_lock_path "$PARK_PROJ") || ! fm_lock_acquire_wait_max "$project_lock" 60; then
    die "$lead, and it could not be parked again because the project Treehouse lock was not free; its record still names $UNPARK_WT with no worker: relaunch it with bin/fm-control.sh $ID relaunch --note <text>"
  fi
  LOCKS_HELD+=("$project_lock")
  if ! park_lock "$(fm_meta_lock_path "$META")" wait \
      || ! park_rewrite_meta 'worktree|parked|parked_branch|parked_head|parked_worktree|parked_at' \
        parked=1 "parked_branch=$1" "parked_head=$2" "parked_worktree=$UNPARK_WT" "parked_at=$(date +%s)"; then
    die "$lead, and its record could not be rewritten to parked, so it still names $UNPARK_WT with no worker: relaunch it with bin/fm-control.sh $ID relaunch --note <text>"
  fi
  unpark_rollback || die "$lead; it was parked again, but the fresh copy $UNPARK_WT could not be returned to the pool"
  die "$lead, so it was parked again"
}

# One idle-stop attempt per declaring line; a refusal that can clear frees it.
idle_stop_sweep() {
  idle_stop_candidate || return 0
  park_agent_idle || return 0
  [ "$(park_record_line "$STATE/$ID.idle-stop-attempt" || true)" != "$IDLE_LINE" ] || return 0
  printf '%s\n' "$IDLE_LINE" > "$STATE/$ID.idle-stop-attempt" || return 0
  fm_detach_session "$STATE/$ID.park-log" "$SCRIPT_DIR/fm-tree-park.sh" stop "$ID" || \
    printf '%s could not start stopping its idle worker\n' "$ID"
}

cmd_sweep() {
  local meta report handoff steer
  for meta in "$STATE"/*.meta; do
    [ -f "$meta" ] && [ ! -L "$meta" ] || continue
    ID=${meta##*/}
    ID=${ID%.meta}
    fm_pr_task_id_valid "$ID" || continue
    META=$meta
    report="$STATE/$ID.park-report"
    if [ -f "$report" ] && [ ! -L "$report" ]; then
      cat "$report" 2>/dev/null || true
      rm -f "$report"
    fi
    # A steer that raced the idle stop sits unread by a stopped agent.
    # Each newest unread message is attempted once; a failure is reported.
    if [ -f "$STATE/$ID.idle-stop" ]; then
      steer=$(find "$STATE/$ID.inbox" -maxdepth 1 -name '*.msg' 2>/dev/null | sort | tail -n 1)
      if [ -n "$steer" ]; then
        [ "$(park_record_line "$STATE/$ID.idle-stop-steer" || true)" != "${steer##*/}" ] || continue
        printf '%s\n' "${steer##*/}" > "$STATE/$ID.idle-stop-steer" || continue
        fm_detach_session "$STATE/$ID.park-log" env FM_TREE_PARK_REPORT=1 "$SCRIPT_DIR/fm-tree-park.sh" unpark "$ID" || \
          printf '%s could not start relaunching its stopped worker for a waiting steer\n' "$ID"
        continue
      fi
    fi
    if ! park_candidate; then
      idle_stop_sweep
      continue
    fi
    park_agent_idle || continue
    handoff=$PARK_HANDOFF
    [ "$(park_record_line "$STATE/$ID.park-attempt" || true)" != "$handoff" ] || continue
    printf '%s\n' "$handoff" > "$STATE/$ID.park-attempt" || continue
    fm_detach_session "$STATE/$ID.park-log" "$SCRIPT_DIR/fm-tree-park.sh" park "$ID" || \
      printf '%s could not start parking its copy\n' "$ID"
  done
}

[ "$#" -ge 1 ] || { echo "usage: fm-tree-park.sh sweep | park <task-id> | stop <task-id> | unpark <task-id>" >&2; exit 2; }
VERB=$1
shift
case "$VERB" in
  sweep)
    [ "$#" -eq 0 ] || { echo "usage: fm-tree-park.sh sweep" >&2; exit 2; }
    cmd_sweep
    ;;
  park|stop|unpark)
    [ "$#" -eq 1 ] || { echo "usage: fm-tree-park.sh $VERB <task-id>" >&2; exit 2; }
    ID=$1
    fm_pr_task_id_valid "$ID" || { echo "error: invalid task id" >&2; exit 2; }
    META="$STATE/$ID.meta"
    "cmd_$VERB"
    ;;
  *) echo "usage: fm-tree-park.sh sweep | park <task-id> | stop <task-id> | unpark <task-id>" >&2; exit 2 ;;
esac
