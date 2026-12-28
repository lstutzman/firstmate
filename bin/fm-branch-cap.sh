#!/usr/bin/env bash
# fm-branch-cap.sh - a project's working-branch count against its cap, on demand.
#
# Usage: fm-branch-cap.sh [--rows] [--marks] <project-dir>
#
# Prints one line and exits 0 (bin/fm-fleet-alarm.py reads the same line on its schedule):
#   branches <owner/repo> <total>/<cap> open=<n|unread> parked=<n> in_flight=<n>[ unread: <sources>]
#   unknown <project> <why>                    the cap cannot be derived
#   not-applicable <project> (not in config/pr-drain-projects)
# <total> is the sum of the parts that were read, so it is a lower bound whenever sources are
# named after `unread:`; a remote home with no current summary warns on stderr by name.
# bin/fm-project-capacity-lib.sh (fm_project_branches) owns the count, the three parts and what
# an unreadable source means; bin/fm-pr-drain.py branch-cap owns the cap (2 x the PR cap).
# Only a project the PR drain lists (config/pr-drain-projects) has a branch cap. Read-only.
# A project with a reservation in config/branch-stream-reserve (places kept for stream work within the cap) adds
# ` stream=<n> nonstream=<n> reserve=<n>` after in_flight (`stream=<n>+` when a brief could not be read or a remote ship's brief is out of reach, so the count
# is a lower bound): a counted branch is stream work only when its task's brief carries `Stream: <name>` other than
# none (bin/fm-project-capacity-lib.sh fm_project_branch_streams owns the rule). No reservation, no such words.
# --rows follows the `branches` line with one `row <parked|inflight> <branch> <label>` line for each counted
# branch that has a name (a branch whose PR is open is no row) and ends with `rows-end`, so a reader tells a cut-short
# answer from a complete one. bin/fm-fleet-alarm.py's stuck-branch alarm reads who owns which branch from them.
# --marks (read with --rows by bin/fm-parent-branch-rows.sh) follows with one `mark <branch> <1|0|?>` line per counted branch
# and per open PR head, then `marks-end`: stream work (1), non-stream (0) or a brief that could not be read (?). It reads the
# stream marks whether or not the project has a reservation.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"

ROWS=
MARKS=
while :; do
  case "${1:-}" in
    --rows) ROWS=1; shift ;;
    --marks) MARKS=1; shift ;;
    *) break ;;
  esac
done
PROJECT=${1:?usage: fm-branch-cap.sh [--rows] [--marks] <project-dir>}

# shellcheck source=bin/fm-secondmate-registry-lib.sh
. "$SCRIPT_DIR/fm-secondmate-registry-lib.sh"
# shellcheck source=bin/fm-wake-lib.sh
. "$SCRIPT_DIR/fm-wake-lib.sh"
# shellcheck source=bin/fm-backend.sh
. "$SCRIPT_DIR/fm-backend.sh"
# shellcheck source=bin/fm-project-capacity-lib.sh
. "$SCRIPT_DIR/fm-project-capacity-lib.sh"

PROJECT_ABS=$(cd "$PROJECT" 2>/dev/null && pwd -P) || {
  echo "error: project directory $PROJECT cannot be read" >&2
  exit 1
}
NAME=$(basename "$PROJECT_ABS")
LISTED=$(FM_HOME=$FM_HOME FM_CONFIG_OVERRIDE=$CONFIG "$SCRIPT_DIR/fm-project-mode.sh" --pr-drain-projects "$NAME" 2>/dev/null) || {
  echo "unknown $NAME $CONFIG/pr-drain-projects is unreadable"
  exit 0
}
if [ "$LISTED" != listed ]; then
  echo "not-applicable $NAME (not in config/pr-drain-projects)"
  exit 0
fi
LOCK=$(fm_treehouse_project_lock_path "$PROJECT_ABS" 2>/dev/null) || {
  echo "unknown $NAME its project identity cannot be resolved"
  exit 0
}
fm_project_branches "$LOCK" "$PROJECT_ABS" "$STATE" "" || {
  echo "unknown $NAME $FM_BRANCH_UNREAD"
  exit 0
}
SPLIT=
STREAMED=
if fm_branch_reserve_lookup "$CONFIG" "$NAME"; then
  if [ -n "$FM_BRANCH_RESERVE" ]; then
    fm_project_branch_streams "$STATE" "$DATA"
    STREAMED=1
    SPLIT=" stream=$FM_BRANCH_STREAM$([ "$FM_BRANCH_STREAM_UNKNOWN" -eq 0 ] || echo +) nonstream=$FM_BRANCH_NONSTREAM reserve=$FM_BRANCH_RESERVE"
  fi
else
  echo "warning: branch-stream reserve for project $NAME is unknown: $FM_BRANCH_RESERVE_ERROR" >&2
fi
printf 'branches %s %s/%s open=%s parked=%s in_flight=%s%s%s\n' "${FM_BRANCH_REPO:-$NAME}" "$FM_BRANCH_TOTAL" "$FM_BRANCH_CAP" \
  "${FM_BRANCH_OPEN:-unread}" "$FM_BRANCH_PARKED" "$FM_BRANCH_INFLIGHT" "$SPLIT" "${FM_BRANCH_UNREAD:+ unread: $FM_BRANCH_UNREAD}"
if [ -n "$ROWS" ]; then
  printf '%s' "$FM_BRANCH_ROWS" | while IFS=' ' read -r part branch label; do
    [ -z "$branch" ] || printf 'row %s %s %s\n' "$part" "$branch" "$label"
  done
  echo rows-end
fi
if [ -n "$MARKS" ]; then
  [ -n "$STREAMED" ] || fm_project_branch_streams "$STATE" "$DATA"
  printf '%s' "$FM_BRANCH_MARKS" | while IFS=' ' read -r branch mark; do
    [ -z "$branch" ] || printf 'mark %s %s\n' "$branch" "$mark"
  done
  echo marks-end
fi
