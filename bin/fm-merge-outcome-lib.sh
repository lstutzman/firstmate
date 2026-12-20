#!/usr/bin/env bash
# Shared durable, supervisor-facing outcome publication for a confirmed merge.
#
# Both a merge performed by this home and a merge detected by its existing poll
# use this operation, so neither outcome depends on an agent remembering it.
# This operation publishes the poll's local actionable row; the watcher
# immediately delivers that row as observation handling, not a second outcome
# path.
#
# The destination is the home's role, never the caller's choice:
#   - a secondmate home reports upward on its parent channel, resolved and
#     appended through bin/fm-parent-channel-lib.sh under its channel contract;
#   - a main home reports to the captain through the durable wake queue.
# A poll observed in a secondmate home also receives a local durable wake after
# the upward write, so the mate can handle its own poll observation.
# No new state file and no new transport are involved.
#
# Normal operation deduplicates the task's latest canonical PR identity through
# the merge-notification marker owned by bin/fm-pr-lib.sh. Main-home wake keys
# also include that PR identity so distinct PRs for a reused task remain
# distinct in queue presentation. The outcome is published before the marker
# is committed, so a failed commit stays eligible for at-least-once retry and
# may rarely duplicate rather than leave a merge silent.
#
# A recorded merge also closes every open decision in this home whose note
# names that exact PR URL - a "waiting for your word" ask the merge itself
# answered - with a self-announced `resolved [key=<key>]: merged <url> at
# <head>` line (fm_merge_outcome_close_asks). A captain hold already moved to
# its captain-held task is no longer an open status decision, so the hold stays
# governed by its own lifecycle.
#
# Every record, first-time or already-recorded, also calls
# bin/fm-post-merge-update.sh launch, which fast-forwards every home when the
# merge was firstmate's own and this is the primary home (its per-PR marker
# makes the repeat a no-op, and the repeat covers a crash between the marker
# commit and the first launch); a secondmate or office home's merge reaches the primary through
# the parent-channel line above, which the primary's watcher scans.
#
# Sourced by bin/fm-pr-merge.sh, bin/fm-watch.sh, and tests. No side effects on
# source beyond its sourced libraries.

_FM_MERGE_OUTCOME_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=bin/fm-pr-lib.sh
. "$_FM_MERGE_OUTCOME_LIB_DIR/fm-pr-lib.sh"
# shellcheck source=bin/fm-parent-channel-lib.sh
. "$_FM_MERGE_OUTCOME_LIB_DIR/fm-parent-channel-lib.sh"

# shellcheck disable=SC2034 # Public result consumed by sourcing callers.
FM_MERGE_OUTCOME_ALREADY_RECORDED=false

# Best effort: close each open decision in <state> whose note names <url> with
# no further digit after it, recording the task's merged head as evidence.
fm_merge_outcome_close_asks() {  # <state> <task-id> <url>
  local state=$1 id=$2 url=$3 open task key verb note head evidence rc=0
  open=$(scan_open_decisions "$state") || return 1
  head=$(sed -n 's/^pr_head=//p' "$state/$id.meta" 2>/dev/null | tail -1)
  evidence="merged $url${head:+ at $head}"
  while IFS=$'\t' read -r task key verb note; do
    [ -n "$task" ] || continue
    case "$note" in *"$url" | *"$url"[!0-9]*) ;; *) continue ;; esac
    _fm_decision_key_transition_allowed "$key" "$evidence" || continue
    fm_wake_status_append_self_announced "$state" "$state/$task.status" \
      "resolved [key=$key]: $evidence" || [ "$?" -eq 1 ] || rc=1
  done <<EOF
$open
EOF
  return "$rc"
}

# fm_merge_outcome_report <home> <state> <task-id> <pr-url> <origin> [authority]
#
# <origin> says who observed the merge, because that decides whether the
# existing poll path also needs a local wake:
#   self - this home performed the merge.
#   poll - this home's merge poll detected the merge, so the canonical outcome
#          also wakes this home after any upward hop needed by a secondmate.
# Optional <authority> is away, attended, or external (the retired yolo and
# away-grant values are still accepted for a persisted authority written before
# the words model landed). Away, external, and the retired tags are appended to
# the ledger line; attended remains untagged. The merge entrypoint supplies its
# authority after forge acceptance, while the poll supplies the persisted
# identity-bound value or external when no matching record proves that this
# home authorized the merge.
#
# Returns 0 when the outcome is recorded (or already was), 2 on an invalid
# request, 3 when this home's own role or parent binding cannot be read well
# enough to say where the outcome belongs, and 1 on any other failure to
# record. A caller that has already merged must report a non-zero return rather
# than treat it as success: the merge landed and the record did not.
fm_merge_outcome_report() {  # <home> <state> <task-id> <pr-url> <origin> [authority]
  local home=$1 state=$2 id=$3 url=$4 origin=$5
  local authority=${6-} suffix=
  local self_rc=0 destination='' line lock status=0
  local provider host path number
  # shellcheck disable=SC2034 # Sourced wake helpers consume these scoped globals.
  local STATE FM_WAKE_QUEUE FM_WAKE_QUEUE_LOCK
  FM_MERGE_OUTCOME_ALREADY_RECORDED=false
  case "$origin" in self|poll) ;; *) return 2 ;; esac
  case "$authority" in
    away|external|yolo|away-grant) suffix=" $authority" ;;
    attended|'') ;;
    *) return 2 ;;
  esac
  fm_pr_task_id_valid "$id" || return 2
  fm_pr_url_parse "$url" || return 2
  provider=$FM_PR_PROVIDER
  host=$FM_PR_HOST
  path=$FM_PR_PATH
  number=$FM_PR_NUMBER
  [ -d "$state" ] && [ ! -L "$state" ] || return 1

  if destination=$(fm_parent_channel_destination "$home" "$state"); then
    line="done [key=merged-$id]: merged $id $FM_PR_URL$suffix"
  else
    self_rc=$?
    [ "$self_rc" -eq 1 ] || return 3
    destination=''
  fi

  STATE=$state
  # shellcheck source=bin/fm-wake-lib.sh
  . "$_FM_MERGE_OUTCOME_LIB_DIR/fm-wake-lib.sh"
  lock="$state/$id.pr-poll-merge-notified.lock"
  fm_lock_acquire_wait "$lock" || return 1
  if fm_pr_poll_merge_already_notified "$state" "$id" \
    "$provider" "$host" "$path" "$number"; then
    # shellcheck disable=SC2034 # Public result consumed by sourcing callers.
    FM_MERGE_OUTCOME_ALREADY_RECORDED=true
    fm_lock_release "$lock"
    fm_merge_outcome_close_asks "$state" "$id" "$FM_PR_URL" || true
    # A crash between the marker and the launch below leaves no other path to the update; launch is idempotent per PR.
    "$_FM_MERGE_OUTCOME_LIB_DIR/fm-post-merge-update.sh" launch "$home" "$state" "$id" "$FM_PR_URL" >/dev/null 2>&1 || true
    return 0
  fi

  if [ -n "$destination" ]; then
    fm_parent_channel_append_once "$destination" "$(status_stamp_line "$line")" || status=1
  fi
  if [ "$status" -eq 0 ] && { [ "$origin" = poll ] || [ -z "$destination" ]; }; then
    fm_wake_append check "merged-$id-$FM_PR_URL" \
      "check: merge landed: $id $FM_PR_URL$suffix" || status=1
  fi
  if [ "$status" -eq 0 ]; then
    fm_pr_poll_merge_mark_notified "$state" "$id" \
      "$provider" "$host" "$path" "$number" || status=1
  fi
  fm_lock_release "$lock"
  [ "$status" -ne 0 ] || fm_merge_outcome_close_asks "$state" "$id" "$FM_PR_URL" || true
  # A newly recorded merge may be a firstmate merge: start the detached
  # fast-forward of every home (bin/fm-post-merge-update.sh owns the home,
  # project and per-PR gates and the failure report). Never slows or fails the merge.
  [ "$status" -ne 0 ] || "$_FM_MERGE_OUTCOME_LIB_DIR/fm-post-merge-update.sh" launch "$home" "$state" "$id" "$FM_PR_URL" >/dev/null 2>&1 || true
  # Opt-in fleet activity ledger (docs/fleet-ledger.md); off costs one file test.
  [ ! -e "${FM_CONFIG_OVERRIDE:-$home/config}/fleet-ledger" ] || [ "$status" -ne 0 ] || FM_HOME=$home FM_STATE_OVERRIDE=$state "$_FM_MERGE_OUTCOME_LIB_DIR/fm-fleet-ledger.sh" merged "$id" pr "$FM_PR_URL" || true
  return "$status"
}
