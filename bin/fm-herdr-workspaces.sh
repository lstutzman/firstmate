#!/usr/bin/env bash
# Print this machine's Herdr workspaces and agents as one JSON object, read-only.
#
# Usage: fm-herdr-workspaces.sh
#
# bin/fm-fleet-alarm.py runs this locally, and on every other fleet machine
# through `bin/fm-on.sh <mate-id> fm-herdr-workspaces.sh`, to check that the
# machine's mate has a visible workspace of its own, whatever backend this home
# resolves to. Output, one line:
#   {"workspaces":[{workspace_id,label,tab_count,pane_count,agent_status}...],
#    "agents":[{agent,workspace_id,pane_id,cwd,foreground_cwd}...],
#    "children":[{home,task,token,record,landed,paused,workspace_id?,label_task?,label_wait?}...]}
# Child ownership comes from this home's state and every home under $HOME/fm-homes.
# A journal row carries the projection_id from state/<task>.herdr-presentation.
# A task record whose window names a listed workspace in this session emits a row
# with workspace_id and the expected label_task, with an empty token.
# Each row says whether state/<task>.meta exists (record) and whether the home's
# summary lists the task as landed. For a recorded task, paused comes from the
# shared status classifier.
# A child-labelled workspace that no journal row and no window match owns, whose label's
# task equals exactly one task record on this host, gets a suppression-only row: label_wait
# is true only when that task's declared wait is paused, and home, record and token stay
# empty or false because a label is never ownership authority. No match or several: no row.
# The ownership and wait are read with the lists, so no second ssh is needed.
# Exit codes: 0 printed; 4 herdr or jq is missing; 5 Herdr answered something
# unreadable or not at all.
# It works on one session, never creates, closes, moves or renames anything, and
# never starts a Herdr server. In a remote secondmate home (.fm-secondmate-parent
# route=remote) the mates run in the session bin/fm-remote-herdr-identity-lib.sh
# resolves for this code root (fm-remote, a root-derived name, or the account's
# selected session), so that is the one read; a stopped one still exits 5. Every
# other home reads the session fm_backend_herdr_session names.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"

# shellcheck source=bin/fm-backend.sh
. "$SCRIPT_DIR/fm-backend.sh"
fm_backend_source herdr
# shellcheck source=bin/fm-secondmate-parent-lib.sh
. "$SCRIPT_DIR/fm-secondmate-parent-lib.sh"
# shellcheck source=bin/fm-remote-herdr-identity-lib.sh
. "$SCRIPT_DIR/fm-remote-herdr-identity-lib.sh"
# shellcheck source=bin/fm-classify-lib.sh
. "$SCRIPT_DIR/fm-classify-lib.sh"

command -v herdr >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 || exit 4
if fm_secondmate_parent_record_parse "$FM_HOME/.fm-secondmate-parent" 2>/dev/null \
  && [ "$FM_SECONDMATE_PARENT_ROUTE" = remote ]; then
  fm_remote_herdr_identity "$FM_ROOT" || exit 5
  session=$FM_REMOTE_HERDR_SESSION
else
  session=$(fm_backend_herdr_session)
fi
workspaces=$(fm_backend_herdr_cli "$session" workspace list 2>/dev/null) || exit 5
agents=$(fm_backend_herdr_cli "$session" agent list 2>/dev/null) || exit 5
workspace_ids=$(jq -er '.result.workspaces | map(.workspace_id) | join(" ")' <<< "$workspaces" 2>/dev/null) || exit 5
children=$(
  for home in "$FM_HOME" "$HOME"/fm-homes/*; do
    [ -d "$home/state" ] && [ ! -L "$home/state" ] || continue
    landed=
    [ ! -f "$home/state/home-summary.json" ] \
      || landed=$(jq -r '[.landed[]?.id] | join(" ")' "$home/state/home-summary.json" 2>/dev/null) || landed=
    {
      grep -H -s -m1 '^projection_id=' -- "$home"/state/*.herdr-presentation
      grep -H -s -m1 '^window=' -- "$home"/state/*.meta
    } | while IFS= read -r line; do
      workspace='' label_task='' token=''
      case "$line" in
        (*.meta:window=*)
          file=${line%%:window=*}
          [ -f "$file" ] && [ ! -L "$file" ] || continue
          window=${line#*:window=}
          case "$window" in ("$session":?*:p?*) ;; (*) continue ;; esac
          pane=${window#*:}
          workspace=${pane%%:*}
          case " $workspace_ids " in (*" $workspace "*) ;; (*) continue ;; esac
          task=${file##*/}
          task=${task%.meta}
          label_task=$(fm_backend_herdr_projection_concise_task_label "$task")
          ;;
        (*)
          file=${line%%:projection_id=*}
          token=${line#*:projection_id=}
          task=${file##*/}
          task=${task%.herdr-presentation}
          ;;
      esac
      record=false
      paused=false
      if [ -f "$home/state/$task.meta" ]; then
        record=true
        if status_is_paused "$(status_declared_wait_line "$home/state/$task.status")"; then
          paused=true
        fi
      fi
      is_landed=false
      case " $landed " in (*" $task "*) is_landed=true ;; esac
      printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$home" "$task" "$token" "$record" "$is_landed" "$paused" "$workspace" "$label_task"
    done
  done | sort -u | jq -R -s -c '[split("\n")[] | select(length > 0) | split("\t") | select(length == 8)
    | {home: .[0], task: .[1], token: .[2], record: (.[3] == "true"), landed: (.[4] == "true"), paused: (.[5] == "true")}
      + (if .[6] != "" then {workspace_id: .[6], label_task: .[7]} else {} end)]' 2>/dev/null
) || children=
[ -n "$children" ] || children='[]'
# One line per task record on this host: its concise label and whether its declared wait is paused.
metas=$(
  for home in "$FM_HOME" "$HOME"/fm-homes/*; do
    [ -d "$home/state" ] && [ ! -L "$home/state" ] || continue
    for file in "$home"/state/*.meta; do
      [ -f "$file" ] && [ ! -L "$file" ] || continue
      task=${file##*/}
      task=${task%.meta}
      paused=false
      if status_is_paused "$(status_declared_wait_line "$home/state/$task.status")"; then
        paused=true
      fi
      printf '%s\t%s\t%s\n' "$home" "$(fm_backend_herdr_projection_concise_task_label "$task")" "$paused"
    done
  done | sort -u | jq -R -s -c '[split("\n")[] | select(length > 0) | split("\t") | select(length == 3)
    | {home: .[0], label_task: .[1], paused: (.[2] == "true")}]' 2>/dev/null
) || metas=
[ -n "$metas" ] || metas='[]'
jq -cn --argjson ws "$workspaces" --argjson ag "$agents" --argjson ch "$children" --argjson metas "$metas" '
  {workspaces: [$ws.result.workspaces[] | {workspace_id, label, tab_count, pane_count, agent_status}],
   agents: [$ag.result.agents[] | {agent, workspace_id, pane_id, cwd, foreground_cwd}],
   children: ($ch + [
     $ws.result.workspaces[]
     | . as $w
     | (.label // "" | capture("^└ (?<task>.+) · p:(?<token>[A-Za-z0-9_-]{22})$")? // empty) as $l
     | select(any($ch[]; .token == $l.token or .workspace_id == $w.workspace_id
         or (.record and .workspace_id != null and .label_task == $l.task)) | not)
     | ([$metas[] | select(.label_task == $l.task)]) as $m
     | select(($m | length) == 1 and $m[0].paused)
     | {home: "", task: "", token: "", record: false, landed: false, paused: false,
        workspace_id: $w.workspace_id, label_task: $l.task, label_wait: true}
   ])}
' 2>/dev/null || exit 5
