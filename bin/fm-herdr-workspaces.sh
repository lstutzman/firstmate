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
#    "children":[{home,task,token,record,landed,paused}...]}
# children is this machine's child-workspace ownership (FLEET-531): one row per
# state/<task>.herdr-presentation journal of this home and of every home under
# $HOME/fm-homes, with its projection_id as token, whether state/<task>.meta still
# exists (record) and whether the home's state/home-summary.json lists the task
# under landed (landed). For a task with a record, paused means the shared
# status classifier finds an open paused wait in its status log.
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
children=$(
  for home in "$FM_HOME" "$HOME"/fm-homes/*; do
    [ -d "$home/state" ] && [ ! -L "$home/state" ] || continue
    landed=
    [ ! -f "$home/state/home-summary.json" ] \
      || landed=$(jq -r '[.landed[]?.id] | join(" ")' "$home/state/home-summary.json" 2>/dev/null) || landed=
    grep -H -s -m1 '^projection_id=' -- "$home"/state/*.herdr-presentation | while IFS= read -r line; do
      file=${line%%:projection_id=*}
      token=${line#*:projection_id=}
      task=$(basename "$file" .herdr-presentation)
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
      printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$home" "$task" "$token" "$record" "$is_landed" "$paused"
    done
  done | sort -u | jq -R -s -c '[split("\n")[] | select(length > 0) | split("\t") | select(length == 6)
    | {home: .[0], task: .[1], token: .[2], record: (.[3] == "true"), landed: (.[4] == "true"), paused: (.[5] == "true")}]' 2>/dev/null
) || children=
[ -n "$children" ] || children='[]'
jq -cn --argjson ws "$workspaces" --argjson ag "$agents" --argjson ch "$children" '
  {workspaces: [$ws.result.workspaces[] | {workspace_id, label, tab_count, pane_count, agent_status}],
   agents: [$ag.result.agents[] | {agent, workspace_id, pane_id, cwd, foreground_cwd}],
   children: $ch}
' 2>/dev/null || exit 5
