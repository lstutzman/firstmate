#!/usr/bin/env bash
# Claude ship/scout context overlay, consumed by fm-spawn's inline --settings.
# Usage (source): fm_claude_worker_context <kind> <worktree> <code-root> <project-root>
# Prints a JSON object; supervisors (secondmates) receive {}. Ship and scout
# workers in any repo get an 8000-character skill-listing budget through the
# documented SLASH_COMMAND_TOOL_CHAR_BUDGET environment knob: skill names and
# explicit invocation stay available, and Claude drops less-used descriptions
# first. No global/user settings or instruction files are changed.
# Only when the task's project is this Firstmate repository (fm_role_self_repo
# in bin/fm-role-lib.sh owns that lineage test; rc 1 and rc 2, unknown, both
# leave project instructions on) are the root CLAUDE.md/AGENTS.md excluded, so
# the worker does not load the supervisor contract it does not follow.
# claudeMdExcludes arrays merge with other settings layers. Both lexical and
# physical absolute paths are included. A root containing glob metacharacters
# or quotes skips exclusions with a warning (skill budget still applies):
# Claude may not exclude such paths reliably. Never widen one into a pattern.
# The launch brief remains the worker contract. Other adapters are unchanged.
# Adapted from yelenplays/firstmate PR 142.

# shellcheck source=bin/fm-role-lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/fm-role-lib.sh"

fm_claude_worker_context() {
  local kind=$1 wt=$2 code=$3 project=$4 rc=0 roots wt_real code_real project_real path
  case "$kind" in
    ship | scout) ;;
    *) printf '{}\n'; return 0 ;;
  esac
  roots='[]'
  fm_role_self_repo "$project" "$code" || rc=$?
  if [ "$rc" = 0 ]; then
    wt_real=$(cd "$wt" && pwd -P) || return 1
    code_real=$(cd "$code" && pwd -P) || return 1
    project_real=$(cd "$project" && pwd -P) || return 1
    # Claude may retain the launch spelling (for example macOS /var versus
    # /private/var), while an import can reach the physical spelling.
    roots=$(jq -nc --arg wt "$wt" --arg code "$code" --arg project "$project" \
      --arg wt_real "$wt_real" --arg code_real "$code_real" --arg project_real "$project_real" \
      '[$wt, $code, $project, $wt_real, $code_real, $project_real] | unique') || return 1
    for path in "$wt" "$code" "$project" "$wt_real" "$code_real" "$project_real"; do
      case "$path" in
        *'*'* | *'?'* | *'['* | *']'* | *'{'* | *'}'* | *'('* | *')'* | *'!'* | *'+'* | *'@'* | *"\\"* | *"'"* | *'"'*)
          echo "warning: Claude worker supervisor exclusions skipped: an instruction root contains glob metacharacters or quotes; keeping project instructions loaded" >&2
          roots='[]'
          break
          ;;
      esac
    done
  fi
  jq -nc --argjson roots "$roots" '
    {env: {SLASH_COMMAND_TOOL_CHAR_BUDGET: "8000"}} +
    (if ($roots | length) == 0 then {} else
      {claudeMdExcludes: [$roots[] | . + "/CLAUDE.md", . + "/AGENTS.md"]}
    end)'
}
