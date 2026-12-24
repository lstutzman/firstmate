#!/usr/bin/env bash
# Retire Herdr presentation children this home created once nothing runs in them:
# restored-shell husks at locked session start, and finished tasks and restored
# husks of torn-down tasks on every watcher check pass.
#
# Usage: fm-herdr-session-cleanup.sh [--finished-only]
#
# The caller must already own this Firstmate home's session lock: session start
# runs both passes, and the watcher that session armed runs --finished-only on
# each check pass (bin/fm-watch.sh). This script is home-local and considers only
# ordinary state/*.herdr-presentation journals in the effective FM_HOME. Each
# candidate is additionally serialized by the existing state/.spawn-<task>.lock
# and the shared named-session Herdr presentation lock, in that order.
#
# Restored-shell pass (session start only): it reads the current named Herdr
# session. A visible title is discovery only. Cleanup requires the exact current
# "└ <concise-task> · p:<22-char-token>" grammar, one token occurrence across
# the named-session snapshot, exactly one matching home-local journal, one tab,
# one pane, absent task metadata, no registered agent, and a process proof that
# the pane contains only one idle recognized shell with no child process. A
# version 2 journal must also bind the exact workspace, tab, and pane.
#
# Finished-task pass: it starts from this home's own task records, not from a
# workspace list, and reads the Herdr session each record names. A record is a
# candidate only when it is a non-secondmate herdr task with no relaunch in
# progress (no state/<id>.control-relaunch journal, or one whose phase is
# complete, or failed:<phase> with rollback=prior-record-kept or
# prior-record-kept-agent-dead; any other rollback, or an unreadable or unknown
# phase, counts as in progress), its latest status event (ignoring merge-handoff lines) is a stamped
# done line, its only open decision is at most its own merge-handoff wait, and
# its steering inbox holds no unhandled message and no handled steer after that
# done line (fm_office_steer_after in bin/fm-office-authority-lib.sh). A parked task (bin/fm-tree-park.sh) meets this too. Its
# recorded workspace must then pass every restored-shell ownership and topology
# check above except absent metadata: its title must match exactly one journal
# in this home and that journal must be the task's own, a version 2 binding must
# equal the recorded workspace and pane, and the recorded pane must be the
# workspace's only pane. A task with no presentation journal (a relaunched or
# journal-less worker) is proven another way: the record's exact herdr_session,
# herdr_workspace_id and herdr_pane_id binding, a title exactly equal to the
# label the spawner derives from this task id and the title's own token, no
# journal in this state directory (any home) carrying that token, and no other
# record naming the workspace; the title alone never proves ownership. A journal path that
# exists but is not a regular journal still preserves the workspace. The pane's agent must already be gone (no-agent, or a
# stale registration over a shell) and the idle-shell proof must hold. The task's
# control and record locks join the spawn and presentation locks, all try-only,
# so a relaunch, unpark, park, or teardown under way is never raced.
# The task record, its local copy, and its presentation journal stay as they
# are. A later relaunch or unpark proves the endpoint gone and uses the journal
# to bind the replacement workspace
# (docs/agent-control.md "Reclaiming a task whose endpoint is gone").
#
# In both passes topology is first checked from one API snapshot (locked in the
# restored-shell pass; the finished pass reads the agent state, the idle-shell
# proof, and the snapshot before taking any lock, so a task whose agent is still
# live never touches its locks), then every mutation prerequisite is rechecked
# under the locks immediately before the existing
# exact-pane focus-preserving close helper is called; closing the only pane is
# what lets Herdr remove the emptied workspace.
# Restored-husk pass (every run, after the finished-task pass): the Herdr app
# keeps a list of closed workspaces and can reopen them as empty bare-shell
# workspaces long after their task was torn down (FLEET-654). Such a husk has no
# task record, so the passes above never see it. It is closed only when its
# label, with an optional "[<n>] " position prefix, is the exact
# "└ <concise-task> · p:<22-char-token>" grammar (so the Terminal workspace and
# every home workspace never qualify); this home's fleet ledger
# (state/fleet-ledger.jsonl) names that task and its last lifecycle record is
# task.cleaned_up; no task record in any local home carries that label or the
# workspace id, and no presentation journal in any local home carries the token;
# and the named session's snapshot shows one tab, one pane, a non-focused tab,
# no registered agent, and a provably idle childless shell. An absent or
# unreadable ledger proves nothing and preserves the workspace. The same checks
# are repeated under this home's state/.spawn-<task>.lock of every ledger task
# and every existing spawn lock with that label (a busy one means a spawn is building that workspace) and the
# shared presentation lock, and the close is the exact-pane
# focus-preserving helper below.
# The script never calls workspace close. Only the restored-shell pass removes
# a journal, after the exact pane is confirmed gone and the task record is still
# absent. Every error warns on stderr and returns
# success, and a successful close prints nothing, so neither session startup nor
# the watcher's check pass is interrupted or woken by it.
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
# shellcheck source=bin/fm-classify-lib.sh
. "$SCRIPT_DIR/fm-classify-lib.sh"
# shellcheck source=bin/fm-office-authority-lib.sh
. "$SCRIPT_DIR/fm-office-authority-lib.sh"
# shellcheck source=bin/fm-secondmate-registry-lib.sh
. "$SCRIPT_DIR/fm-secondmate-registry-lib.sh"

# restored (absent task metadata) or finished (a stopped finished task), and the
# agent state the locked revalidation must read again; set by each pass.
FM_HERDR_CLEANUP_MODE=restored
FM_HERDR_CLEANUP_AGENT_STATE=no-agent

fm_herdr_cleanup_warn() {
  printf 'warning: herdr session-start projection cleanup: %s\n' "$*" >&2
}

fm_herdr_cleanup_title_token() { # <workspace-title>
  local title=$1 prefix token rest
  case "$title" in
    '└ '*' · p:'*) ;;
    *) return 1 ;;
  esac
  token=${title##*' · p:'}
  prefix=${title%" · p:$token"}
  [ "$prefix" != "$title" ] && [ -n "${prefix#'└ '}" ] || return 1
  [ "${#token}" -eq 22 ] || return 1
  case "$token" in *[!A-Za-z0-9_-]*) return 1 ;; esac
  rest=${title#*p:}
  [ "$rest" != "$title" ] || return 1
  case "$rest" in *p:*) return 1 ;; esac
  printf '%s' "$token"
}

fm_herdr_cleanup_home_identity() {
  [ -d "$FM_HOME" ] && [ ! -L "$FM_HOME" ] || return 1
  (cd "$FM_HOME" 2>/dev/null && pwd -P)
}

fm_herdr_cleanup_journal_matches() { # <title> <session> <home-real>
  local title=$1 session=$2 home_real=$3 journal id expected journal_home token candidates
  [ -d "$STATE" ] && [ ! -L "$STATE" ] || return 1
  # A journal can only match when its own projection_id line is this title's
  # token (the expected label ends in p:<token>), so one grep leaves just those
  # to the full per-journal validation instead of validating every journal for
  # every candidate workspace.
  token=$(fm_herdr_cleanup_title_token "$title") || return 1
  candidates=$(grep -l -x -F -s -e "projection_id=$token" -- \
    "$STATE"/*"$FM_BACKEND_HERDR_PRESENTATION_JOURNAL_SUFFIX") || candidates=
  while IFS= read -r journal; do
    [ -n "$journal" ] || continue
    [ -f "$journal" ] && [ ! -L "$journal" ] || continue
    id=${journal##*/}
    id=${id%"$FM_BACKEND_HERDR_PRESENTATION_JOURNAL_SUFFIX"}
    fm_task_id_creation_valid "$id" || continue
    # The title's token must equal the journal token for the full label to
    # match. Reject impossible filenames before reading the journal; keep
    # checking every plausible alias (e.g. task and fm-task) on every scan.
    expected=$(fm_backend_herdr_projection_workspace_label "$id" "$token")
    [ "$expected" = "$title" ] || continue
    fm_backend_herdr_projection_journal_snapshot "$journal" "$id" || continue
    if [ "$FM_BACKEND_HERDR_JOURNAL_VERSION" = 2 ]; then
      journal_home=$(fm_backend_herdr_projection_home_identity \
        "$FM_BACKEND_HERDR_JOURNAL_HOME" 2>/dev/null) || continue
      [ "$journal_home" = "$home_real" ] \
        && [ "$FM_BACKEND_HERDR_JOURNAL_SESSION" = "$session" ] || continue
    fi
    expected=$(fm_backend_herdr_projection_workspace_label \
      "$id" "$FM_BACKEND_HERDR_JOURNAL_PROJECTION_ID")
    [ "$expected" = "$title" ] || continue
    printf '%s\t%s\t%s\n' "$journal" "$id" "$FM_BACKEND_HERDR_JOURNAL_PROJECTION_ID"
  done <<< "$candidates"
}

fm_herdr_cleanup_unique_match() { # <title> <session> <home-real>
  local title=$1 session=$2 home_real=$3 matches count record
  FM_HERDR_CLEANUP_JOURNAL=
  FM_HERDR_CLEANUP_ID=
  FM_HERDR_CLEANUP_TOKEN=
  FM_HERDR_CLEANUP_VERSION=
  FM_HERDR_CLEANUP_BOUND_WORKSPACE=
  FM_HERDR_CLEANUP_BOUND_TAB=
  FM_HERDR_CLEANUP_BOUND_PANE=
  matches=$(fm_herdr_cleanup_journal_matches "$title" "$session" "$home_real") || return 1
  count=$(printf '%s\n' "$matches" | awk 'NF { n++ } END { print n+0 }')
  [ "$count" -eq 1 ] || return 1
  record=$(printf '%s\n' "$matches" | awk 'NF { print; exit }')
  FM_HERDR_CLEANUP_JOURNAL=${record%%$'\t'*}
  record=${record#*$'\t'}
  FM_HERDR_CLEANUP_ID=${record%%$'\t'*}
  FM_HERDR_CLEANUP_TOKEN=${record#*$'\t'}
  [ -n "$FM_HERDR_CLEANUP_JOURNAL" ] \
    && [ -n "$FM_HERDR_CLEANUP_ID" ] \
    && [ -n "$FM_HERDR_CLEANUP_TOKEN" ] || return 1
  fm_backend_herdr_projection_journal_snapshot \
    "$FM_HERDR_CLEANUP_JOURNAL" "$FM_HERDR_CLEANUP_ID" || return 1
  [ "$FM_BACKEND_HERDR_JOURNAL_PROJECTION_ID" = "$FM_HERDR_CLEANUP_TOKEN" ] || return 1
  FM_HERDR_CLEANUP_VERSION=$FM_BACKEND_HERDR_JOURNAL_VERSION
  if [ "$FM_HERDR_CLEANUP_VERSION" = 2 ]; then
    FM_HERDR_CLEANUP_BOUND_WORKSPACE=$FM_BACKEND_HERDR_JOURNAL_WORKSPACE_ID
    FM_HERDR_CLEANUP_BOUND_TAB=$FM_BACKEND_HERDR_JOURNAL_TAB_ID
    FM_HERDR_CLEANUP_BOUND_PANE=$FM_BACKEND_HERDR_JOURNAL_PANE_ID
  fi
}

fm_herdr_cleanup_snapshot_candidate() { # <snapshot> <workspace> <title> <token> <bound-workspace> <bound-tab> <bound-pane>
  local snapshot=$1 workspace=$2 title=$3 token=$4
  local bound_workspace=$5 bound_tab=$6 bound_pane=$7 record
  FM_HERDR_CLEANUP_TAB=
  FM_HERDR_CLEANUP_PANE=
  record=$(printf '%s' "$snapshot" | jq -er \
    --arg workspace "$workspace" --arg title "$title" --arg token "$token" \
    --arg bound_workspace "$bound_workspace" --arg bound_tab "$bound_tab" \
    --arg bound_pane "$bound_pane" '
    .result.snapshot as $s
    | [$s.workspaces[]? | select(.workspace_id == $workspace)] as $workspaces
    | [$s.tabs[]? | select(.workspace_id == $workspace)] as $tabs
    | [$s.panes[]? | select(.workspace_id == $workspace)] as $panes
    | ([ $s.workspaces[]?.label? // "" |
         ((split("p:" + $token) | length) - 1) ] | add // 0) as $token_count
    | select($workspaces | length == 1)
    | select($workspaces[0].label == $title)
    | select($workspaces[0].tab_count == 1 and $workspaces[0].pane_count == 1)
    | select($tabs | length == 1)
    | select($panes | length == 1)
    | select($panes[0].tab_id == $tabs[0].tab_id)
    | select($bound_workspace == "" or $workspace == $bound_workspace)
    | select($bound_tab == "" or $tabs[0].tab_id == $bound_tab)
    | select($bound_pane == "" or $panes[0].pane_id == $bound_pane)
    | select($token_count == 1)
    | select(($s.focused_workspace_id | type) == "string")
    | select(($s.focused_tab_id | type) == "string")
    | select(($s.focused_pane_id | type) == "string")
    | select($s.focused_tab_id != $tabs[0].tab_id)
    | [$tabs[0].tab_id, $panes[0].pane_id] | @tsv
  ' 2>/dev/null) || return 1
  [ -n "$record" ] && [ "${record#*$'\t'}" != "$record" ] || return 1
  FM_HERDR_CLEANUP_TAB=${record%%$'\t'*}
  FM_HERDR_CLEANUP_PANE=${record#*$'\t'}
  [ -n "$FM_HERDR_CLEANUP_TAB" ] && [ -n "$FM_HERDR_CLEANUP_PANE" ]
}

fm_herdr_cleanup_revalidate() { # <session> <workspace> <tab> <pane> <title> <token> <home-real> <journal> <task-id> <version> <bound-workspace> <bound-tab> <bound-pane>
  local session=$1 workspace=$2 tab=$3 pane=$4 title=$5 token=$6 home_real=$7
  local journal=$8 id=$9 version=${10} bound_workspace=${11} bound_tab=${12} bound_pane=${13}
  local workspaces workspace_info tabs panes focus
  if [ "$FM_HERDR_CLEANUP_MODE" = finished ]; then
    fm_herdr_cleanup_task_still_bound "$id" "$session" "$workspace" "$pane" || return 1
  else
    [ ! -e "$STATE/$id.meta" ] && [ ! -L "$STATE/$id.meta" ] || return 1
  fi
  if [ -n "$journal" ]; then
    fm_herdr_cleanup_unique_match "$title" "$session" "$home_real" || return 1
    [ "$FM_HERDR_CLEANUP_JOURNAL" = "$journal" ] \
      && [ "$FM_HERDR_CLEANUP_ID" = "$id" ] \
      && [ "$FM_HERDR_CLEANUP_TOKEN" = "$token" ] \
      && [ "$FM_HERDR_CLEANUP_VERSION" = "$version" ] \
      && [ "$FM_HERDR_CLEANUP_BOUND_WORKSPACE" = "$bound_workspace" ] \
      && [ "$FM_HERDR_CLEANUP_BOUND_TAB" = "$bound_tab" ] \
      && [ "$FM_HERDR_CLEANUP_BOUND_PANE" = "$bound_pane" ] || return 1
  else
    fm_herdr_cleanup_journalless_ok "$id" "$title" "$token" "$workspace" || return 1
  fi

  workspaces=$(fm_backend_herdr_cli "$session" workspace list 2>/dev/null) || return 1
  printf '%s' "$workspaces" | jq -e --arg workspace "$workspace" --arg title "$title" --arg token "$token" '
    ([.result.workspaces[]? | select(.workspace_id == $workspace and .label == $title)] | length) == 1
    and ([.result.workspaces[]?.label? // "" |
          ((split("p:" + $token) | length) - 1)] | add // 0) == 1
  ' >/dev/null 2>&1 || return 1
  workspace_info=$(fm_backend_herdr_cli "$session" workspace get "$workspace" 2>/dev/null) || return 1
  printf '%s' "$workspace_info" | jq -e --arg workspace "$workspace" --arg title "$title" '
    .result.workspace.workspace_id == $workspace
    and .result.workspace.label == $title
    and .result.workspace.tab_count == 1
    and .result.workspace.pane_count == 1
  ' >/dev/null 2>&1 || return 1
  tabs=$(fm_backend_herdr_cli "$session" tab list --workspace "$workspace" 2>/dev/null) || return 1
  printf '%s' "$tabs" | jq -e --arg workspace "$workspace" --arg tab "$tab" '
    (.result.tabs | type) == "array"
    and (.result.tabs | length) == 1
    and .result.tabs[0].workspace_id == $workspace
    and .result.tabs[0].tab_id == $tab
  ' >/dev/null 2>&1 || return 1
  panes=$(fm_backend_herdr_cli "$session" pane list --workspace "$workspace" 2>/dev/null) || return 1
  printf '%s' "$panes" | jq -e --arg workspace "$workspace" --arg tab "$tab" --arg pane "$pane" '
    (.result.panes | type) == "array"
    and (.result.panes | length) == 1
    and .result.panes[0].workspace_id == $workspace
    and .result.panes[0].tab_id == $tab
    and .result.panes[0].pane_id == $pane
  ' >/dev/null 2>&1 || return 1
  [ "$(fm_backend_herdr_pane_agent_state "$session" "$pane")" = "$FM_HERDR_CLEANUP_AGENT_STATE" ] || return 1
  fm_backend_herdr_pane_idle_shell_pid "$session" "$pane" >/dev/null || return 1
  focus=$(fm_backend_herdr_projection_focus_snapshot "$session") || return 1
  [ "${focus#*$'\t'}" != "$tab" ]
}

fm_herdr_cleanup_one() { # <session> <workspace> <title> <home-real>
  local session=$1 workspace=$2 title=$3 home_real=$4 token journal id task_lock
  local version bound_workspace bound_tab bound_pane presentation_lock snapshot
  local tab pane state close_status=0
  token=$(fm_herdr_cleanup_title_token "$title") || return 0
  if ! fm_herdr_cleanup_unique_match "$title" "$session" "$home_real"; then
    return 0
  fi
  journal=$FM_HERDR_CLEANUP_JOURNAL
  id=$FM_HERDR_CLEANUP_ID
  version=$FM_HERDR_CLEANUP_VERSION
  bound_workspace=$FM_HERDR_CLEANUP_BOUND_WORKSPACE
  bound_tab=$FM_HERDR_CLEANUP_BOUND_TAB
  bound_pane=$FM_HERDR_CLEANUP_BOUND_PANE
  [ "$FM_HERDR_CLEANUP_TOKEN" = "$token" ] || return 0
  task_lock="$STATE/.spawn-$id.lock"
  if ! fm_lock_try_acquire "$task_lock"; then
    fm_herdr_cleanup_warn "$id skipped because its task lock is busy"
    return 0
  fi
  presentation_lock=$(fm_backend_herdr_presentation_session_lock_path "$session" 2>/dev/null) || {
    fm_lock_release "$task_lock" || true
    fm_herdr_cleanup_warn "$id skipped because the shared presentation lock is unavailable"
    return 0
  }
  if ! fm_lock_try_acquire "$presentation_lock"; then
    fm_lock_release "$task_lock" || true
    fm_herdr_cleanup_warn "$id skipped because the shared presentation lock is busy"
    return 0
  fi

  if [ -e "$STATE/$id.meta" ] || [ -L "$STATE/$id.meta" ]; then
    fm_lock_release "$presentation_lock" || true
    fm_lock_release "$task_lock" || true
    return 0
  fi
  snapshot=$(fm_backend_herdr_cli "$session" api snapshot 2>/dev/null) || snapshot=
  if [ -z "$snapshot" ] \
    || ! fm_herdr_cleanup_snapshot_candidate \
      "$snapshot" "$workspace" "$title" "$token" \
      "$bound_workspace" "$bound_tab" "$bound_pane"; then
    fm_herdr_cleanup_warn "$id preserved because its locked candidate snapshot was ambiguous"
    fm_lock_release "$presentation_lock" || true
    fm_lock_release "$task_lock" || true
    return 0
  fi
  tab=$FM_HERDR_CLEANUP_TAB
  pane=$FM_HERDR_CLEANUP_PANE
  if [ "$(fm_backend_herdr_pane_agent_state "$session" "$pane")" != no-agent ] \
    || ! fm_backend_herdr_pane_idle_shell_pid "$session" "$pane" >/dev/null; then
    fm_herdr_cleanup_warn "$id preserved because its pane is not a provably idle childless shell"
    fm_lock_release "$presentation_lock" || true
    fm_lock_release "$task_lock" || true
    return 0
  fi
  if ! fm_herdr_cleanup_revalidate \
    "$session" "$workspace" "$tab" "$pane" "$title" "$token" "$home_real" \
    "$journal" "$id" "$version" "$bound_workspace" "$bound_tab" "$bound_pane"; then
    fm_herdr_cleanup_warn "$id preserved because immediate revalidation changed or was unreadable"
    fm_lock_release "$presentation_lock" || true
    fm_lock_release "$task_lock" || true
    return 0
  fi

  # This unconditional retirement is the authorized containment documented
  # with the presentation floor ownership in bin/backends/herdr.sh.
  fm_backend_herdr_projection_close_pane_focus_preserving \
    "$session" "$pane" no-agent || close_status=$?
  state=$(fm_backend_herdr_pane_agent_state "$session" "$pane")
  if [ "$state" = dead ]; then
    if [ -f "$journal" ] && [ ! -L "$journal" ] \
      && fm_herdr_cleanup_unique_match "$title" "$session" "$home_real" \
      && [ "$FM_HERDR_CLEANUP_JOURNAL" = "$journal" ] \
      && [ "$FM_HERDR_CLEANUP_ID" = "$id" ] \
      && [ "$FM_HERDR_CLEANUP_VERSION" = "$version" ] \
      && [ "$FM_HERDR_CLEANUP_BOUND_WORKSPACE" = "$bound_workspace" ] \
      && [ "$FM_HERDR_CLEANUP_BOUND_TAB" = "$bound_tab" ] \
      && [ "$FM_HERDR_CLEANUP_BOUND_PANE" = "$bound_pane" ] \
      && [ ! -e "$STATE/$id.meta" ] && [ ! -L "$STATE/$id.meta" ]; then
      rm -f -- "$journal" || fm_herdr_cleanup_warn "$id pane closed but its journal could not be retired"
    else
      fm_herdr_cleanup_warn "$id pane closed but its journal changed and was preserved"
    fi
  elif [ "$close_status" -ne 0 ]; then
    fm_herdr_cleanup_warn "$id preserved because exact focus-safe pane closure was refused or unconfirmed"
  else
    fm_herdr_cleanup_warn "$id preserved because exact pane closure could not be confirmed"
  fi
  fm_lock_release "$presentation_lock" || true
  fm_lock_release "$task_lock" || true
  return 0
}

# The single value of <key>= in <meta>, failing when it is absent, empty, or
# repeated.
fm_herdr_cleanup_meta_one() { # <meta> <key>
  local values
  values=$(sed -n "s/^$2=//p" "$1" 2>/dev/null) || return 1
  [ -n "$values" ] && [ "${values#*$'\n'}" = "$values" ] || return 1
  printf '%s' "$values"
}

# True when no relaunch is in progress for <task-id>: no journal, or a journal
# whose phase is complete, or failed:<phase> whose rollback is prior-record-kept
# or prior-record-kept-agent-dead (bin/fm-control.sh: the prior record was kept
# and no unproven old agent survived). Any other rollback, or an unreadable or
# unknown phase, counts as in progress.
fm_herdr_cleanup_relaunch_settled() { # <task-id>
  local journal="$STATE/$1.control-relaunch" phase rollback
  [ -e "$journal" ] || [ -L "$journal" ] || return 0
  [ -f "$journal" ] && [ ! -L "$journal" ] && [ -r "$journal" ] || return 1
  phase=$(fm_herdr_cleanup_meta_one "$journal" phase) || return 1
  case "$phase" in
    complete) return 0 ;;
    failed:*)
      rollback=$(fm_herdr_cleanup_meta_one "$journal" rollback) || return 1
      case "$rollback" in
        prior-record-kept|prior-record-kept-agent-dead) return 0 ;;
        *) return 1 ;;
      esac ;;
    *) return 1 ;;
  esac
}

# Journal-less ownership proof beyond the task record's binding: this task has
# no presentation journal, the title is exactly the label the spawner derives
# from this task id and the title's own token, no journal in this state
# directory carries that token, and no other record names the workspace.
fm_herdr_cleanup_journalless_ok() { # <task-id> <title> <token> <workspace>
  local id=$1 title=$2 token=$3 workspace=$4 meta n=0
  [ ! -e "$STATE/$id$FM_BACKEND_HERDR_PRESENTATION_JOURNAL_SUFFIX" ] \
    && [ ! -L "$STATE/$id$FM_BACKEND_HERDR_PRESENTATION_JOURNAL_SUFFIX" ] || return 1
  [ -n "$token" ] \
    && [ "$(fm_backend_herdr_projection_workspace_label "$id" "$token")" = "$title" ] || return 1
  grep -q -x -F -s -e "projection_id=$token" -- \
    "$STATE"/*"$FM_BACKEND_HERDR_PRESENTATION_JOURNAL_SUFFIX" && return 1
  for meta in "$STATE"/*.meta; do
    [ -f "$meta" ] || continue
    [ "$(fm_herdr_cleanup_meta_one "$meta" herdr_workspace_id 2>/dev/null)" = "$workspace" ] \
      && n=$((n + 1))
  done
  [ "$n" -eq 1 ]
}

# The finished-task predicate from the header, from local records only.
fm_herdr_cleanup_task_finished() { # <task-id>
  local id=$1 meta="$STATE/$1.meta" status="$STATE/$1.status" kind url open key _verb _note last verb done_at msg
  [ -f "$meta" ] && [ ! -L "$meta" ] || return 1
  [ "$(fm_backend_of_meta "$meta")" = herdr ] || return 1
  kind=$(fm_office_meta_value "$meta" kind)
  kind=${kind:-ship}
  [ "$kind" != secondmate ] || return 1
  fm_herdr_cleanup_relaunch_settled "$id" || return 1
  [ -f "$status" ] && [ ! -L "$status" ] && [ -r "$status" ] || return 1
  url=$(fm_office_meta_value "$meta" pr)
  open=$(status_open_decisions "$status" "$kind") || return 1
  while IFS=$'\t' read -r key _verb _note; do
    [ -n "$key" ] || continue
    [ -n "$url" ] && [ "$key" = "merge-handoff-${url##*/}" ] || return 1
  done <<EOF
$open
EOF
  last=$(_fm_status_latest_event "$status" merge-handoff-)
  status_line_verb "$last" verb
  [ "$verb" = "done" ] || return 1
  done_at=$(status_line_at_epoch "$last") || return 1
  for msg in "$STATE/$id.inbox"/*.msg; do
    [ ! -e "$msg" ] && [ ! -L "$msg" ] || return 1
  done
  for msg in "$STATE/$id.inbox/handled"/*.msg; do
    [ -e "$msg" ] || [ -L "$msg" ] || continue
    ! fm_office_steer_after "$msg" "$done_at" || return 1
  done
}

# Sets FM_HERDR_CLEANUP_TASK_SESSION, _WORKSPACE, and _PANE from the task
# record's exact Herdr endpoint fields, which must agree with its window= target.
fm_herdr_cleanup_task_binding() { # <task-id>
  local meta="$STATE/$1.meta"
  FM_HERDR_CLEANUP_TASK_SESSION=$(fm_herdr_cleanup_meta_one "$meta" herdr_session) || return 1
  FM_HERDR_CLEANUP_TASK_WORKSPACE=$(fm_herdr_cleanup_meta_one "$meta" herdr_workspace_id) || return 1
  FM_HERDR_CLEANUP_TASK_PANE=$(fm_herdr_cleanup_meta_one "$meta" herdr_pane_id) || return 1
  case "$FM_HERDR_CLEANUP_TASK_PANE" in
    "$FM_HERDR_CLEANUP_TASK_WORKSPACE":*) ;;
    *) return 1 ;;
  esac
  [ "$(fm_backend_target_of_meta "$meta")" = "$FM_HERDR_CLEANUP_TASK_SESSION:$FM_HERDR_CLEANUP_TASK_PANE" ]
}

# The locked recheck: the task is still finished and still names this endpoint.
fm_herdr_cleanup_task_still_bound() { # <task-id> <session> <workspace> <pane>
  fm_herdr_cleanup_task_finished "$1" \
    && fm_herdr_cleanup_task_binding "$1" \
    && [ "$FM_HERDR_CLEANUP_TASK_SESSION" = "$2" ] \
    && [ "$FM_HERDR_CLEANUP_TASK_WORKSPACE" = "$3" ] \
    && [ "$FM_HERDR_CLEANUP_TASK_PANE" = "$4" ]
}

FM_HERDR_CLEANUP_LIST_SESSION=
FM_HERDR_CLEANUP_LIST=
FM_HERDR_CLEANUP_HELD=()
fm_herdr_cleanup_release_all() {
  local i
  for ((i = ${#FM_HERDR_CLEANUP_HELD[@]} - 1; i >= 0; i--)); do
    fm_lock_release "${FM_HERDR_CLEANUP_HELD[$i]}" || true
  done
  FM_HERDR_CLEANUP_HELD=()
}

fm_herdr_cleanup_take() { # <lock-path>
  [ -n "$1" ] && fm_lock_try_acquire "$1" || return 1
  FM_HERDR_CLEANUP_HELD+=("$1")
}

fm_herdr_cleanup_finished_one() { # <task-id> <home-real>
  local id=$1 home_real=$2 session workspace pane list title token journal version
  local bound_workspace bound_tab bound_pane meta_lock presentation_lock snapshot tab
  local state close_status=0
  fm_herdr_cleanup_task_finished "$id" || return 0
  fm_herdr_cleanup_task_binding "$id" || return 0
  session=$FM_HERDR_CLEANUP_TASK_SESSION
  workspace=$FM_HERDR_CLEANUP_TASK_WORKSPACE
  pane=$FM_HERDR_CLEANUP_TASK_PANE
  # A stopped server or a workspace already gone leaves nothing to close; a read
  # against a stopped session never starts it.
  # One list read per session per pass finds each candidate; every mutation
  # prerequisite is still re-read under the locks.
  if [ "$FM_HERDR_CLEANUP_LIST_SESSION" != "$session" ]; then
    FM_HERDR_CLEANUP_LIST=$(fm_backend_herdr_cli "$session" workspace list 2>/dev/null) || return 0
    FM_HERDR_CLEANUP_LIST_SESSION=$session
  fi
  list=$FM_HERDR_CLEANUP_LIST
  title=$(printf '%s' "$list" | jq -er --arg workspace "$workspace" '
    [.result.workspaces[]? | select(.workspace_id == $workspace)]
    | select(length == 1) | .[0].label
    | select(type == "string" and length > 0)
  ' 2>/dev/null) || return 0
  token=$(fm_herdr_cleanup_title_token "$title") || return 0
  journal='' version='' bound_workspace='' bound_tab='' bound_pane=''
  if [ -e "$STATE/$id$FM_BACKEND_HERDR_PRESENTATION_JOURNAL_SUFFIX" ] \
    || [ -L "$STATE/$id$FM_BACKEND_HERDR_PRESENTATION_JOURNAL_SUFFIX" ]; then
    fm_herdr_cleanup_unique_match "$title" "$session" "$home_real" || return 0
    [ "$FM_HERDR_CLEANUP_ID" = "$id" ] && [ "$FM_HERDR_CLEANUP_TOKEN" = "$token" ] || return 0
    journal=$FM_HERDR_CLEANUP_JOURNAL
    version=$FM_HERDR_CLEANUP_VERSION
    bound_workspace=$FM_HERDR_CLEANUP_BOUND_WORKSPACE
    bound_tab=$FM_HERDR_CLEANUP_BOUND_TAB
    bound_pane=$FM_HERDR_CLEANUP_BOUND_PANE
    if [ "$version" = 2 ]; then
      [ "$bound_workspace" = "$workspace" ] && [ "$bound_pane" = "$pane" ] || return 0
    fi
  else
    # No presentation journal: the task record's exact binding and this task's
    # own exact title are the ownership proof.
    fm_herdr_cleanup_journalless_ok "$id" "$title" "$token" "$workspace" || return 0
  fi

  state=$(fm_backend_herdr_pane_agent_state "$session" "$pane")
  case "$state" in
    no-agent|stale-agent) ;;
    *) return 0 ;;
  esac
  if ! fm_backend_herdr_pane_idle_shell_pid "$session" "$pane" >/dev/null; then
    fm_herdr_cleanup_warn "$id preserved because its pane is not a provably idle childless shell"
    return 0
  fi
  snapshot=$(fm_backend_herdr_cli "$session" api snapshot 2>/dev/null) || snapshot=
  if [ -z "$snapshot" ] \
    || ! fm_herdr_cleanup_snapshot_candidate \
      "$snapshot" "$workspace" "$title" "$token" \
      "$bound_workspace" "$bound_tab" "$bound_pane" \
    || [ "$FM_HERDR_CLEANUP_PANE" != "$pane" ]; then
    fm_herdr_cleanup_warn "$id preserved because its candidate snapshot was ambiguous"
    return 0
  fi
  tab=$FM_HERDR_CLEANUP_TAB
  FM_HERDR_CLEANUP_HELD=()
  meta_lock=$(fm_meta_lock_path "$STATE/$id.meta" 2>/dev/null) || meta_lock=
  presentation_lock=$(fm_backend_herdr_presentation_session_lock_path "$session" 2>/dev/null) || presentation_lock=
  if ! fm_herdr_cleanup_take "$STATE/.spawn-$id.lock" \
    || ! fm_herdr_cleanup_take "$STATE/.control-$id.lock" \
    || ! fm_herdr_cleanup_take "$meta_lock" \
    || ! fm_herdr_cleanup_take "$presentation_lock"; then
    fm_herdr_cleanup_release_all
    fm_herdr_cleanup_warn "$id skipped because a task or presentation lock is busy or unavailable"
    return 0
  fi
  FM_HERDR_CLEANUP_AGENT_STATE=$state
  if ! fm_herdr_cleanup_revalidate \
    "$session" "$workspace" "$tab" "$pane" "$title" "$token" "$home_real" \
    "$journal" "$id" "$version" "$bound_workspace" "$bound_tab" "$bound_pane"; then
    fm_herdr_cleanup_warn "$id preserved because immediate revalidation changed or was unreadable"
    fm_herdr_cleanup_release_all
    return 0
  fi

  fm_backend_herdr_projection_close_pane_focus_preserving \
    "$session" "$pane" "$state" || close_status=$?
  if [ "$(fm_backend_herdr_pane_agent_state "$session" "$pane")" != dead ]; then
    if [ "$close_status" -ne 0 ]; then
      fm_herdr_cleanup_warn "$id preserved because exact focus-safe pane closure was refused or unconfirmed"
    else
      fm_herdr_cleanup_warn "$id preserved because exact pane closure could not be confirmed"
    fi
  fi
  fm_herdr_cleanup_release_all
  return 0
}

# The finished-task pass from the header: this home's own records, each read
# against the Herdr session it names.
fm_herdr_finished_cleanup() {
  local home_real meta id
  FM_HERDR_CLEANUP_MODE=finished
  FM_HERDR_CLEANUP_LIST_SESSION=
  [ -d "$STATE" ] && [ ! -L "$STATE" ] || return 0
  command -v herdr >/dev/null 2>&1 \
    && command -v jq >/dev/null 2>&1 || return 0
  home_real=$(fm_herdr_cleanup_home_identity) || {
    fm_herdr_cleanup_warn 'home identity is unreadable; preserving every finished task'
    return 0
  }
  for meta in "$STATE"/*.meta; do
    [ -f "$meta" ] && [ ! -L "$meta" ] || continue
    id=$(basename "$meta" .meta)
    fm_task_id_creation_valid "$id" || continue
    fm_herdr_cleanup_finished_one "$id" "$home_real"
  done
  return 0
}

# The restored-husk pass from the header.
# "[<n>] └ <concise> · p:<token>" or "└ <concise> · p:<token>": prints the
# unprefixed title, which fm_herdr_cleanup_title_token then validates.
fm_herdr_cleanup_husk_title() { # <workspace-label>
  local label=$1
  if [[ $label =~ ^\[[0-9]+\]\ (.+)$ ]]; then
    printf '%s' "${BASH_REMATCH[1]}"
  else
    printf '%s' "$label"
  fi
}

FM_HERDR_HUSK_LEDGER_LOADED=0
FM_HERDR_HUSK_LEDGER_LAST=
# Loads each ledger task's last lifecycle event once per pass as "<task>\t<event>"
# lines. Fails when the ledger is absent, unsafe, or unreadable.
fm_herdr_cleanup_husk_ledger_load() {
  local ledger="$STATE/fleet-ledger.jsonl" events
  [ "$FM_HERDR_HUSK_LEDGER_LOADED" = 1 ] && return 0
  [ -f "$ledger" ] && [ ! -L "$ledger" ] && [ -r "$ledger" ] || return 1
  events=$(jq -rR '
    fromjson? | select(type == "object")
    | select(.event == "task.dispatched" or .event == "task.relaunched" or .event == "task.cleaned_up")
    | select((.task | type) == "string")
    | [.task, .event] | @tsv
  ' "$ledger" 2>/dev/null) || return 1
  FM_HERDR_HUSK_LEDGER_LAST=$(printf '%s\n' "$events" | awk -F'\t' 'NF == 2 { last[$1] = $2 } END { for (t in last) print t "\t" last[t] }')
  FM_HERDR_HUSK_LEDGER_LOADED=1
}

# True when this home's ledger names at least one task with this concise label
# and every such task's last lifecycle record is task.cleaned_up. Leaves those
# tasks in FM_HERDR_HUSK_TASKS.
FM_HERDR_HUSK_TASKS=()
fm_herdr_cleanup_husk_torn_down() { # <concise-label>
  local concise=$1 task last
  FM_HERDR_HUSK_TASKS=()
  fm_herdr_cleanup_husk_ledger_load || return 1
  while IFS=$'\t' read -r task last; do
    [ -n "$task" ] || continue
    fm_task_id_creation_valid "$task" || continue
    [ "$(fm_backend_herdr_projection_concise_task_label "$task")" = "$concise" ] || continue
    [ "$last" = task.cleaned_up ] || return 1
    FM_HERDR_HUSK_TASKS+=("$task")
  done <<< "$FM_HERDR_HUSK_LEDGER_LAST"
  [ "${#FM_HERDR_HUSK_TASKS[@]}" -gt 0 ]
}

FM_HERDR_HUSK_LIVE=
# Indexes, once per read, every local home's live ownership claims as lines:
# "L:<concise-label>" per task record, "W:<workspace-id>" per record's Herdr
# workspace, and "T:<token>" per presentation journal. A home that cannot be
# enumerated fails the build, so it proves nothing.
fm_herdr_cleanup_husk_index_build() {
  local dir meta id
  FM_HERDR_HUSK_LIVE=
  fm_local_firstmate_state_dirs "$STATE" || return 1
  for dir in "${FM_LOCAL_FIRSTMATE_STATES[@]}"; do
    [ -d "$dir" ] || continue
    for meta in "$dir"/*.meta; do
      [ -e "$meta" ] || [ -L "$meta" ] || continue
      id=${meta##*/}
      id=${id%.meta}
      FM_HERDR_HUSK_LIVE+="L:$(fm_backend_herdr_projection_concise_task_label "$id")"$'\n'
    done
    FM_HERDR_HUSK_LIVE+=$(grep -h -s -e '^herdr_workspace_id=' -- "$dir"/*.meta | sed 's/^herdr_workspace_id=/W:/')$'\n'
    FM_HERDR_HUSK_LIVE+=$(grep -h -s -e '^projection_id=' -- \
      "$dir"/*"$FM_BACKEND_HERDR_PRESENTATION_JOURNAL_SUFFIX" | sed 's/^projection_id=/T:/')$'\n'
  done
}

# True when the current index holds no claim on this label, workspace id, or token.
fm_herdr_cleanup_husk_unowned() { # <concise-label> <token> <workspace>
  case $'\n'"$FM_HERDR_HUSK_LIVE" in
    *$'\n'"L:$1"$'\n'* | *$'\n'"T:$2"$'\n'* | *$'\n'"W:$3"$'\n'*) return 1 ;;
  esac
}

fm_herdr_cleanup_husk_one() { # <session> <workspace> <label>
  local session=$1 workspace=$2 label=$3 title token concise presentation_lock
  local snapshot current pane task lock
  title=$(fm_herdr_cleanup_husk_title "$label")
  token=$(fm_herdr_cleanup_title_token "$title") || return 0
  concise=${title#'└ '}
  concise=${concise%" · p:$token"}
  # The pass-start index rejects every live task before the ledger is read.
  fm_herdr_cleanup_husk_unowned "$concise" "$token" "$workspace" || return 0
  fm_herdr_cleanup_husk_torn_down "$concise" || return 0
  presentation_lock=$(fm_backend_herdr_presentation_session_lock_path "$session" 2>/dev/null) || {
    fm_herdr_cleanup_warn "restored husk $concise skipped because the shared presentation lock is unavailable"
    return 0
  }
  # A spawn of any task with this label holds its spawn lock from before its
  # workspace exists until its record and ledger entry are written; a new id
  # is not in the ledger yet, so every existing spawn lock is checked too.
  for lock in "$STATE"/.spawn-*.lock; do
    [ -e "$lock" ] || [ -L "$lock" ] || continue
    task=${lock##*/.spawn-}
    task=${task%.lock}
    [ "$(fm_backend_herdr_projection_concise_task_label "$task")" = "$concise" ] || continue
    case " ${FM_HERDR_HUSK_TASKS[*]} " in
      *" $task "*) ;;
      *) FM_HERDR_HUSK_TASKS+=("$task") ;;
    esac
  done
  FM_HERDR_CLEANUP_HELD=()
  for task in "${FM_HERDR_HUSK_TASKS[@]}"; do
    if ! fm_herdr_cleanup_take "$STATE/.spawn-$task.lock"; then
      fm_herdr_cleanup_release_all
      fm_herdr_cleanup_warn "restored husk $concise preserved because a spawn lock for $task is busy"
      return 0
    fi
  done
  if ! fm_herdr_cleanup_take "$presentation_lock"; then
    fm_herdr_cleanup_release_all
    fm_herdr_cleanup_warn "restored husk $concise skipped because the shared presentation lock is busy"
    return 0
  fi
  # Under the locks: read the workspace's current label (an earlier close can
  # renumber its "[<n>] " prefix), re-index every home, and read the snapshot.
  snapshot=$(fm_backend_herdr_cli "$session" api snapshot 2>/dev/null) || snapshot=
  current=$(printf '%s' "$snapshot" | jq -er --arg workspace "$workspace" '
    [.result.snapshot.workspaces[]? | select(.workspace_id == $workspace)]
    | select(length == 1) | .[0].label | select(type == "string")
  ' 2>/dev/null) || current=
  title=$(fm_herdr_cleanup_husk_title "$current")
  if [ -z "$current" ] \
    || [ "$(fm_herdr_cleanup_title_token "$title" 2>/dev/null)" != "$token" ] \
    || [ "${title#"└ "}" != "$concise · p:$token" ] \
    || ! fm_herdr_cleanup_husk_index_build \
    || ! fm_herdr_cleanup_husk_unowned "$concise" "$token" "$workspace" \
    || ! fm_herdr_cleanup_snapshot_candidate "$snapshot" "$workspace" "$current" "$token" '' '' ''; then
    fm_herdr_cleanup_warn "restored husk $concise preserved because its locked candidate snapshot was ambiguous"
    fm_herdr_cleanup_release_all
    return 0
  fi
  pane=$FM_HERDR_CLEANUP_PANE
  if [ "$(fm_backend_herdr_pane_agent_state "$session" "$pane")" != no-agent ] \
    || ! fm_backend_herdr_pane_idle_shell_pid "$session" "$pane" >/dev/null; then
    fm_herdr_cleanup_warn "restored husk $concise preserved because its pane is not a provably idle childless shell"
    fm_herdr_cleanup_release_all
    return 0
  fi
  fm_backend_herdr_projection_close_pane_focus_preserving \
    "$session" "$pane" no-agent || true
  if [ "$(fm_backend_herdr_pane_agent_state "$session" "$pane")" != dead ]; then
    fm_herdr_cleanup_warn "restored husk $concise preserved because exact pane closure could not be confirmed"
  fi
  fm_herdr_cleanup_release_all
  return 0
}

fm_herdr_husk_cleanup() {
  local session list candidates workspace label
  FM_HERDR_HUSK_LEDGER_LOADED=0
  [ -d "$STATE" ] && [ ! -L "$STATE" ] || return 0
  [ -f "$STATE/fleet-ledger.jsonl" ] && [ ! -L "$STATE/fleet-ledger.jsonl" ] || return 0
  command -v herdr >/dev/null 2>&1 \
    && command -v jq >/dev/null 2>&1 || return 0
  session=$(fm_backend_herdr_session)
  list=$(fm_backend_herdr_cli "$session" workspace list 2>/dev/null) || return 0
  candidates=$(printf '%s' "$list" | jq -er '
    .result.workspaces
    | select(type == "array")
    | .[]
    | select((.workspace_id | type) == "string" and (.workspace_id | length) > 0)
    | select((.label | type) == "string" and (.label | length) > 0)
    | select(.tab_count == 1 and .pane_count == 1)
    | [.workspace_id, .label] | @tsv
  ' 2>/dev/null) || return 0
  [ -n "$candidates" ] || return 0
  fm_herdr_cleanup_husk_index_build || return 0
  while IFS=$'\t' read -r workspace label; do
    [ -n "$workspace" ] && [ -n "$label" ] || continue
    fm_herdr_cleanup_husk_one "$session" "$workspace" "$label"
  done <<< "$candidates"
  return 0
}

fm_herdr_session_cleanup() {
  local session home_real list candidates workspace title journal found=0
  FM_HERDR_CLEANUP_MODE=restored
  FM_HERDR_CLEANUP_AGENT_STATE=no-agent
  [ -d "$STATE" ] && [ ! -L "$STATE" ] || return 0
  for journal in "$STATE"/*"$FM_BACKEND_HERDR_PRESENTATION_JOURNAL_SUFFIX"; do
    if [ -f "$journal" ] && [ ! -L "$journal" ]; then
      found=1
      break
    fi
  done
  [ "$found" -eq 1 ] || return 0
  command -v herdr >/dev/null 2>&1 \
    && command -v jq >/dev/null 2>&1 || return 0
  home_real=$(fm_herdr_cleanup_home_identity) || {
    fm_herdr_cleanup_warn 'home identity is unreadable; preserving every candidate'
    return 0
  }
  session=$(fm_backend_herdr_session)
  list=$(fm_backend_herdr_cli "$session" workspace list 2>/dev/null) || {
    fm_herdr_cleanup_warn "session '$session' workspace discovery failed; preserving every candidate"
    return 0
  }
  candidates=$(printf '%s' "$list" | jq -er '
    .result.workspaces
    | select(type == "array")
    | .[]
    | select((.workspace_id | type) == "string" and (.workspace_id | length) > 0)
    | select((.label | type) == "string" and (.label | length) > 0)
    | [.workspace_id, .label] | @tsv
  ' 2>/dev/null) || {
    fm_herdr_cleanup_warn "session '$session' workspace discovery was unreadable; preserving every candidate"
    return 0
  }
  while IFS=$'\t' read -r workspace title; do
    [ -n "$workspace" ] && [ -n "$title" ] || continue
    fm_herdr_cleanup_one "$session" "$workspace" "$title" "$home_real"
  done <<< "$candidates"
  return 0
}

fm_herdr_cleanup_main() { # [--finished-only]
  case "${1:-}" in
    '') fm_herdr_session_cleanup ;;
    --finished-only) ;;
    *) echo "usage: fm-herdr-session-cleanup.sh [--finished-only]" >&2; return 2 ;;
  esac
  fm_herdr_finished_cleanup
  fm_herdr_husk_cleanup
}

if [ "${FM_HERDR_SESSION_CLEANUP_SOURCE_ONLY:-0}" != 1 ]; then
  fm_herdr_cleanup_main "$@"
  exit $?
fi
