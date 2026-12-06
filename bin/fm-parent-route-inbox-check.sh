#!/usr/bin/env bash
# fm-parent-route-inbox-check.sh - tell the session that holds a secondmate
# home's lock about unread steering-inbox messages from its parent, whatever
# pane the parent's endpoint record names.
#
# Usage:
#   fm-parent-route-inbox-check.sh sweep
#   fm-parent-route-inbox-check.sh --help
#
# A remote secondmate's parent steers it by writing a message file into
# state/parent-route/<id>.inbox and ringing a doorbell in the pane recorded in
# state/parent-route/<id>.meta. When that pane is not the session that holds the
# home's lock, the doorbell rings an idle or refused agent and the lock holder
# never learns the message exists (FLEET-250). bin/fm-watch.sh runs `sweep` on
# every check sweep, in the lock holder's own watcher, and turns each output line
# into a `check: parent-route-inbox:` wake. Only a seeded secondmate home
# (.fm-secondmate-home) is checked; any other home prints nothing.
#   unread     an inbox holds *.msg files older than FM_PARENT_ROUTE_UNREAD_SECS
#              (default 300). The line names the count, the oldest age, and the
#              `fm-task-inbox.sh take` command that reads and acknowledges them.
#              The same set of unread files wakes again after
#              FM_PARENT_ROUTE_REPEAT_SECS (default 1800); a new or changed set
#              wakes at once.
#   diverged   the endpoint record's recorded process root (proc_root, the pane
#              shell bin/fm-spawn.sh captured) is not an ancestor of the process
#              that holds state/.lock, so the parent's doorbell goes to a pane
#              the lock holder is not in. A record with no proc_root (after an
#              adopt, or from before it was recorded) uses the recorded Herdr
#              pane's shell pid, read live with `herdr pane process-info`.
#              Wakes once per (recorded endpoint, lock holder). A record whose
#              pane shell cannot be found either way, or a home whose lock is
#              not held by a live harness, is unknown and never reported.
# Read-only on the inbox and the endpoint record; its only write is the dedupe
# record state/.parent-route-inbox-check, published after the lines are printed
# so a failed publish can repeat a wake but never swallow one.
set -u
export LC_ALL=C

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
RECORD="$STATE/.parent-route-inbox-check"

# shellcheck source=bin/fm-backend.sh
. "$SCRIPT_DIR/fm-backend.sh"
# shellcheck source=bin/fm-wake-lib.sh
. "$SCRIPT_DIR/fm-wake-lib.sh"
# shellcheck source=bin/fm-session-lock-lib.sh
. "$SCRIPT_DIR/fm-session-lock-lib.sh"

usage() {
  sed -n '2,35{s/^# \{0,1\}//;p;}' "$0"
}

num_or() {  # <value> <default>
  case "$1" in ''|*[!0-9]*) printf '%s' "$2" ;; *) printf '%s' "$1" ;; esac
}

UNREAD_SECS=$(num_or "${FM_PARENT_ROUTE_UNREAD_SECS:-}" 300)
REPEAT_SECS=$(num_or "${FM_PARENT_ROUTE_REPEAT_SECS:-}" 1800)

NOW=$(date +%s)
NEW_RECORD=
OLD_RECORD=
[ ! -f "$RECORD" ] || OLD_RECORD=$(cat "$RECORD" 2>/dev/null || true)

# The epoch this (kind, id, signature) last woke, or empty.
last_wake() {  # <kind> <id> <signature>
  printf '%s\n' "$OLD_RECORD" | awk -F'\t' -v k="$1" -v i="$2" -v s="$3" \
    '$1 == k && $2 == i && $3 == s { print $4; exit }'
}

# Carry a row into the next record and say whether it is due to wake now.
due() {  # <kind> <id> <signature> <repeat-secs|0 for once>
  local last
  last=$(last_wake "$1" "$2" "$3")
  if [ -n "$last" ] && { [ "$4" -eq 0 ] || [ $((NOW - last)) -lt "$4" ]; }; then
    NEW_RECORD="$NEW_RECORD$1	$2	$3	$last
"
    return 1
  fi
  NEW_RECORD="$NEW_RECORD$1	$2	$3	$NOW
"
  return 0
}

check_unread() {  # <id> <inbox-dir>
  local id=$1 dir=$2 f age oldest=0 count=0 sig=
  for f in "$dir"/*.msg; do
    [ -e "$f" ] || continue
    age=$(fm_path_age "$f")
    [ "$age" -ge "$UNREAD_SECS" ] || continue
    count=$((count + 1))
    [ "$age" -le "$oldest" ] || oldest=$age
    sig="$sig${f##*/},"
  done
  [ "$count" -gt 0 ] || return 0
  due unread "$id" "$sig" "$REPEAT_SECS" || return 0
  printf 'parent-route inbox %s: %d unread message(s), oldest %ds old; read and acknowledge them with %s/bin/fm-task-inbox.sh take %s\n' \
    "$id" "$count" "$oldest" "$FM_ROOT" "$dir"
}

# The shell pid of the recorded Herdr pane, read live from Herdr (the same
# pane process-info fields the adopt command reads), or nothing.
herdr_pane_shell_pid() {  # <meta-file>
  local session pane info
  session=$(fm_meta_get "$1" herdr_session)
  pane=$(fm_meta_get "$1" herdr_pane_id)
  [ -n "$session" ] && [ -n "$pane" ] || return 1
  command -v jq >/dev/null 2>&1 || return 1
  fm_backend_source herdr >/dev/null 2>&1 || return 1
  info=$(fm_backend_herdr_cli "$session" pane process-info --pane "$pane" 2>/dev/null) || return 1
  printf '%s' "$info" | jq -er --arg pane "$pane" '
    select(.result.type == "pane_process_info" and .result.process_info.pane_id == $pane)
    | .result.process_info.shell_pid | select(type == "number" and . > 1) | floor' 2>/dev/null
}

check_divergence() {  # <id> <meta-file>
  local id=$1 meta=$2 root target pid sig
  [ -f "$meta" ] && [ ! -L "$meta" ] || return 0
  root=$(fm_meta_get "$meta" proc_root)
  case "$root" in ''|*[!0-9]*) root=$(herdr_pane_shell_pid "$meta") || return 0 ;; esac
  case "$root" in ''|*[!0-9]*) return 0 ;; esac
  fm_session_lock_inspect "$STATE"
  [ "$FM_LOCK_INSPECT_STATE" = held ] || return 0
  pid=$FM_LOCK_INSPECT_PID
  case "$pid" in ''|*[!0-9]*) return 0 ;; esac
  # The lock holder is in the recorded pane when the pane's shell is the holder
  # itself or one of its ancestors.
  ! fm_pid_descends_from "$pid" "$root" || return 0
  target=$(fm_meta_get "$meta" window)
  sig="${target:-unknown}|$root|$pid"
  due diverged "$id" "$sig" 0 || return 0
  printf 'parent-route endpoint %s is not the lock holder: the record names %s (pane shell pid %s) but state/.lock is held by pid %s outside it, so the parent'"'"'s doorbell rings a pane that is not running this supervision; tell the parent to stop the recorded endpoint (adopt refuses while it is alive) and then rebind the route to the lock holder'"'"'s pane (fm-remote-secondmate-control.sh adopt)\n' \
    "$id" "${target:-an unrecorded endpoint}" "$root" "$pid"
}

sweep() {
  local d id rc=0
  [ -f "$FM_HOME/.fm-secondmate-home" ] && [ ! -L "$FM_HOME/.fm-secondmate-home" ] || return 0
  for d in "$STATE"/parent-route/*.inbox; do
    [ -d "$d" ] || continue
    id=${d##*/}
    id=${id%.inbox}
    check_unread "$id" "$d"
    check_divergence "$id" "$STATE/parent-route/$id.meta"
  done
  # Publish the dedupe rows; an unchanged record is left alone.
  if [ "${NEW_RECORD%$'\n'}" != "$OLD_RECORD" ]; then
    if [ -n "$NEW_RECORD" ]; then
      if ! { printf '%s' "$NEW_RECORD" > "$RECORD.tmp.$$" && mv -f -- "$RECORD.tmp.$$" "$RECORD"; }; then
        rm -f -- "$RECORD.tmp.$$"
        rc=1
      fi
    else
      rm -f -- "$RECORD"
    fi
  fi
  return "$rc"
}

case "${1:-}" in
  sweep) sweep ;;
  --help|-h) usage ;;
  *) usage >&2; exit 2 ;;
esac
