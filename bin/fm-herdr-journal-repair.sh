#!/usr/bin/env bash
# Repair Herdr presentation journals that name a workspace the task no longer
# lives in (FLEET-531). A relaunch before the fix put the worker in a new
# workspace under a new token and left state/<id>.herdr-presentation naming the
# old one, so bin/fm-herdr-session-cleanup.sh matched no journal for the
# finished task and its workspace stayed open.
#
# Usage: fm-herdr-journal-repair.sh [--dry-run | --apply]
#
# Dry run is the default: it prints each journal it would rewrite and changes
# nothing. --apply rewrites those journals. It acts on this home's own
# state/*.herdr-presentation files only (FM_HOME, FM_STATE_OVERRIDE).
#
# A journal is a candidate when it is a version 2 binding whose workspace, tab or
# pane differs from the herdr_* fields of the task's own record. It is rewritten
# from that record only when everything is read live and agrees: the record's
# window= names the recorded session and pane; the named session lists exactly
# one workspace with the recorded id, whose label is this task's own
# "└ <concise-task> · p:<token>" and whose token no other workspace carries; the
# recorded tab sits in it under this task's tab label; the recorded pane sits in
# that tab; no workspace still carries the journal's old token (the journal is the
# only name restored-projection cleanup has for such a workspace); and the
# journal's parent workspace is still listed under its label.
# Anything unreadable or inconsistent skips that task with the reason; nothing is
# guessed. The rewrite is the existing atomic writer
# (fm_backend_herdr_projection_journal_write_v2) under the shared presentation
# lock, taken try-only, and keeps the journal's home, session and parent.
#
# The script only reads Herdr (workspace, tab and pane list). It never closes,
# kills or deletes a workspace, a pane or any file; the one write is the journal's
# own atomic replacement under --apply.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"

# shellcheck source=bin/fm-wake-lib.sh
. "$SCRIPT_DIR/fm-wake-lib.sh"
# shellcheck source=bin/fm-backend.sh
. "$SCRIPT_DIR/fm-backend.sh"
fm_backend_source herdr
# shellcheck source=bin/fm-pr-lib.sh
. "$SCRIPT_DIR/fm-pr-lib.sh"

APPLY=0
FM_HERDR_REPAIR_SKIPPED=0
FM_HERDR_REPAIR_CHANGED=0

fm_herdr_repair_skip() { # <task-id> <reason>
  printf 'skip %s: %s\n' "$1" "$2"
  FM_HERDR_REPAIR_SKIPPED=$((FM_HERDR_REPAIR_SKIPPED + 1))
}

# fm_herdr_repair_live_read <id> <session> <workspace> <tab> <pane>: set the
# FM_HERDR_REPAIR_LIVE_* fields from a live read, or print the skip and fail.
fm_herdr_repair_live_read() {
  local id=$1 session=$2 workspace=$3 tab=$4 pane=$5 list tabs panes label token tab_label
  FM_HERDR_REPAIR_LIVE_LABEL=
  FM_HERDR_REPAIR_LIVE_TOKEN=
  FM_HERDR_REPAIR_LIVE_TAB_LABEL=
  if ! list=$(fm_backend_herdr_cli "$session" workspace list 2>/dev/null) \
    || ! printf '%s' "$list" | jq -e '(.result.workspaces | type) == "array"' >/dev/null 2>&1; then
    fm_herdr_repair_skip "$id" "session '$session' workspace list is unreadable"
    return 1
  fi
  label=$(printf '%s' "$list" | jq -er --arg ws "$workspace" '
    [.result.workspaces[] | select(.workspace_id == $ws)]
    | select(length == 1) | .[0].label | select(type == "string" and length > 0)
  ' 2>/dev/null) || {
    fm_herdr_repair_skip "$id" "recorded workspace $workspace is not exactly one live workspace"
    return 1
  }
  token=${label##*' · p:'}
  [ "$token" != "$label" ] && [ "${#token}" -eq 22 ] \
    && [ "$label" = "$(fm_backend_herdr_projection_workspace_label "$id" "$token")" ] || {
    fm_herdr_repair_skip "$id" "live workspace $workspace label is not this task's presentation label"
    return 1
  }
  [ "$(printf '%s' "$list" | jq -r --arg suffix " · p:$token" \
    '[.result.workspaces[] | select((.label | type) == "string" and (.label | endswith($suffix)))] | length' 2>/dev/null)" = 1 ] || {
    fm_herdr_repair_skip "$id" "token $token is not carried by exactly one workspace"
    return 1
  }
  tabs=$(fm_backend_herdr_cli "$session" tab list --workspace "$workspace" 2>/dev/null) || tabs=
  tab_label=$(printf '%s' "$tabs" | jq -er --arg tab "$tab" --arg id "$id" \
    --arg own "$(fm_backend_herdr_task_label "$id")" '
    [.result.tabs[]? | select(.tab_id == $tab)]
    | select(length == 1) | .[0].label
    | select(. == ("fm-" + $id) or . == $own)
  ' 2>/dev/null) || {
    fm_herdr_repair_skip "$id" "recorded tab $tab is not live in $workspace under this task's tab label"
    return 1
  }
  panes=$(fm_backend_herdr_cli "$session" pane list --workspace "$workspace" 2>/dev/null) || panes=
  printf '%s' "$panes" | jq -e --arg pane "$pane" --arg tab "$tab" \
    '[.result.panes[]? | select(.pane_id == $pane and .tab_id == $tab)] | length == 1' >/dev/null 2>&1 || {
    fm_herdr_repair_skip "$id" "recorded pane $pane is not live in tab $tab"
    return 1
  }
  FM_HERDR_REPAIR_LIVE_LABEL=$label
  FM_HERDR_REPAIR_LIVE_TOKEN=$token
  FM_HERDR_REPAIR_LIVE_TAB_LABEL=$tab_label
  FM_HERDR_REPAIR_LIVE_LIST=$list
}

fm_herdr_repair_one() { # <journal> <id> <home-real>
  local journal=$1 id=$2 home_real=$3 meta session workspace tab pane window lock journal_home
  local old_ws old_tab old_pane old_token parent_ws parent_label
  meta="$STATE/$id.meta"
  [ -f "$meta" ] && [ ! -L "$meta" ] || { fm_herdr_repair_skip "$id" "no task record"; return 0; }
  [ "$(fm_backend_herdr_record_value "$meta" backend)" = herdr ] || return 0
  if ! session=$(fm_backend_herdr_record_value "$meta" herdr_session) \
    || ! workspace=$(fm_backend_herdr_record_value "$meta" herdr_workspace_id) \
    || ! tab=$(fm_backend_herdr_record_value "$meta" herdr_tab_id) \
    || ! pane=$(fm_backend_herdr_record_value "$meta" herdr_pane_id) \
    || ! window=$(fm_backend_herdr_record_value "$meta" window); then
    fm_herdr_repair_skip "$id" "task record has a missing or ambiguous herdr endpoint"
    return 0
  fi
  [ "$window" = "$session:$pane" ] || {
    fm_herdr_repair_skip "$id" "record window= '$window' disagrees with its herdr session and pane"
    return 0
  }
  fm_backend_herdr_projection_journal_snapshot "$journal" "$id" || {
    fm_herdr_repair_skip "$id" "journal is malformed"
    return 0
  }
  [ "$FM_BACKEND_HERDR_JOURNAL_VERSION" = 2 ] || return 0
  old_ws=$FM_BACKEND_HERDR_JOURNAL_WORKSPACE_ID
  old_tab=$FM_BACKEND_HERDR_JOURNAL_TAB_ID
  old_pane=$FM_BACKEND_HERDR_JOURNAL_PANE_ID
  old_token=$FM_BACKEND_HERDR_JOURNAL_PROJECTION_ID
  parent_ws=$FM_BACKEND_HERDR_JOURNAL_PARENT_WORKSPACE_ID
  parent_label=$FM_BACKEND_HERDR_JOURNAL_PARENT_LABEL
  [ "$old_ws" != "$workspace" ] || [ "$old_tab" != "$tab" ] || [ "$old_pane" != "$pane" ] || return 0
  [ "$FM_BACKEND_HERDR_JOURNAL_SESSION" = "$session" ] || {
    fm_herdr_repair_skip "$id" "journal session '$FM_BACKEND_HERDR_JOURNAL_SESSION' is not the record's '$session'"
    return 0
  }
  journal_home=$(fm_backend_herdr_projection_home_identity "$FM_BACKEND_HERDR_JOURNAL_HOME" 2>/dev/null) \
    && [ "$journal_home" = "$home_real" ] || {
    fm_herdr_repair_skip "$id" "journal names another home"
    return 0
  }
  fm_herdr_repair_live_read "$id" "$session" "$workspace" "$tab" "$pane" || return 0
  fm_backend_herdr_projection_token_workspace_gone "$session" "$journal" "$id" || {
    fm_herdr_repair_skip "$id" "a workspace carrying the journal's old token $old_token is still listed or unreadable"
    return 0
  }
  printf '%s' "$FM_HERDR_REPAIR_LIVE_LIST" | jq -e --arg ws "$parent_ws" --arg label "$parent_label" \
    '[.result.workspaces[] | select(.workspace_id == $ws and .label == $label)] | length == 1' >/dev/null 2>&1 || {
    fm_herdr_repair_skip "$id" "journal parent workspace $parent_ws '$parent_label' is not listed"
    return 0
  }
  if [ "$APPLY" -ne 1 ]; then
    printf 'would rewrite %s: workspace_id %s -> %s, tab_id %s -> %s, pane_id %s -> %s, projection_id %s -> %s\n' \
      "$id" "$old_ws" "$workspace" "$old_tab" "$tab" "$old_pane" "$pane" "$old_token" "$FM_HERDR_REPAIR_LIVE_TOKEN"
    FM_HERDR_REPAIR_CHANGED=$((FM_HERDR_REPAIR_CHANGED + 1))
    return 0
  fi
  lock=$(fm_backend_herdr_presentation_session_lock_path "$session" 2>/dev/null) || lock=
  if [ -z "$lock" ] || ! fm_lock_try_acquire "$lock"; then
    fm_herdr_repair_skip "$id" "the presentation lock is unavailable or busy"
    return 0
  fi
  # Re-read under the lock: only the journal this pass inspected is replaced.
  if fm_backend_herdr_projection_journal_snapshot "$journal" "$id" \
    && [ "$FM_BACKEND_HERDR_JOURNAL_WORKSPACE_ID" = "$old_ws" ] \
    && [ "$FM_BACKEND_HERDR_JOURNAL_PROJECTION_ID" = "$old_token" ] \
    && fm_backend_herdr_projection_journal_write_v2 \
      "$journal" "$id" "$FM_HERDR_REPAIR_LIVE_TOKEN" "$FM_BACKEND_HERDR_JOURNAL_HOME" "$session" \
      "$workspace" "$tab" "$pane" "$parent_ws" "$parent_label" \
      "$FM_HERDR_REPAIR_LIVE_LABEL" "$FM_HERDR_REPAIR_LIVE_TAB_LABEL"; then
    printf 'rewrote %s: workspace_id %s -> %s, tab_id %s -> %s, pane_id %s -> %s, projection_id %s -> %s\n' \
      "$id" "$old_ws" "$workspace" "$old_tab" "$tab" "$old_pane" "$pane" "$old_token" "$FM_HERDR_REPAIR_LIVE_TOKEN"
    FM_HERDR_REPAIR_CHANGED=$((FM_HERDR_REPAIR_CHANGED + 1))
  else
    fm_herdr_repair_skip "$id" "journal changed or could not be rewritten under the lock"
  fi
  fm_lock_release "$lock" || true
}

fm_herdr_repair_main() {
  local journal id home_real
  case "${1:-}" in
    ''|--dry-run) APPLY=0 ;;
    --apply) APPLY=1 ;;
    *) echo "usage: fm-herdr-journal-repair.sh [--dry-run | --apply]" >&2; return 2 ;;
  esac
  if ! command -v herdr >/dev/null 2>&1 || ! command -v jq >/dev/null 2>&1; then
    echo "error: herdr and jq are required to read the live workspaces" >&2
    return 1
  fi
  [ -d "$STATE" ] && [ ! -L "$STATE" ] || { echo "error: no state directory at $STATE" >&2; return 1; }
  home_real=$(cd "$FM_HOME" 2>/dev/null && pwd -P) || { echo "error: home $FM_HOME is unreadable" >&2; return 1; }
  for journal in "$STATE"/*"$FM_BACKEND_HERDR_PRESENTATION_JOURNAL_SUFFIX"; do
    [ -f "$journal" ] && [ ! -L "$journal" ] || continue
    id=$(basename "$journal" "$FM_BACKEND_HERDR_PRESENTATION_JOURNAL_SUFFIX")
    fm_task_id_creation_valid "$id" || continue
    fm_herdr_repair_one "$journal" "$id" "$home_real"
  done
  printf '%s: %d to rewrite or rewritten, %d skipped\n' \
    "$([ "$APPLY" -eq 1 ] && echo apply || echo dry-run)" "$FM_HERDR_REPAIR_CHANGED" "$FM_HERDR_REPAIR_SKIPPED"
}

if [ "${FM_HERDR_JOURNAL_REPAIR_SOURCE_ONLY:-0}" != 1 ]; then
  fm_herdr_repair_main "$@"
  exit $?
fi
