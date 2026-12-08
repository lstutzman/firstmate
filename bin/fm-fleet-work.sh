#!/usr/bin/env bash
# fm-fleet-work.sh - write this home's live-work feed, state/fleet-work.json.
#
# Usage: FM_HOME=<home> fm-fleet-work.sh export
#
# export projects the home's recorded tasks (state/*.meta, their status logs,
# bin/fm-crew-state.sh and data/backlog.md) and its parked ready branches onto
# state/fleet-work.json, the file the fleet app's Fleet work page pulls. It runs
# in every home, main, office or secondmate. docs/configuration/secondmates-and-offices.md
# "Fleet work feed (state/fleet-work.json)" owns the schema and rules, and
# bin/fm-fleet-work.py owns the mechanics. The watcher runs it at most once a
# minute (bin/fm-watch.sh fleet_work_tick), detached and bounded.
#
# It prints nothing on success. On failure it keeps the previous file, replaces
# state/.fleet-work.error with one line naming the cause and exits 1; a later
# success removes that line.
#
# Environment: FM_HOME, FM_STATE_OVERRIDE, FM_DATA_OVERRIDE as the other bin/
# scripts do. FM_FLEET_WORK_HOST names this host for tests (default hostname -s).
# FM_FLEET_WORK_NOW (epoch seconds) pins the clock for tests.
# FM_FLEET_WORK_SECS (default 100) bounds the whole export.
# FM_FLEET_WORK_CREW_STATE names a replacement for bin/fm-crew-state.sh (tests).
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"

# shellcheck source=bin/fm-parent-channel-lib.sh
. "$SCRIPT_DIR/fm-parent-channel-lib.sh"
# shellcheck source=bin/fm-timeout-lib.sh
. "$SCRIPT_DIR/fm-timeout-lib.sh"

fail() {
  printf 'fleet-work: %s\n' "$1" >&2
  printf '%s\n' "$1" >"$STATE/.fleet-work.error" 2>/dev/null || true
  exit 1
}

case "${1:-}" in
  export) ;;
  *) echo "usage: fm-fleet-work.sh export" >&2; exit 2 ;;
esac

[ -d "$STATE" ] || fail "no state directory at $STATE"
HOME_ID=$(fm_parent_channel_home_id "$FM_HOME") && rc=0 || rc=$?
case "$rc" in
  0) ;;
  1) HOME_ID=main ;;
  *) fail "unusable .fm-secondmate-home marker in $FM_HOME" ;;
esac
HOST=${FM_FLEET_WORK_HOST:-$(hostname -s 2>/dev/null || hostname 2>/dev/null || echo unknown)}

ARGS=(--home "$HOME_ID" --host "$HOST" --home-dir "$FM_HOME" --state "$STATE" --data "$DATA" --bin "$SCRIPT_DIR")
[ -z "${FM_FLEET_WORK_NOW:-}" ] || ARGS+=(--now "$FM_FLEET_WORK_NOW")

ERR=$(fm_run_timed "${FM_FLEET_WORK_SECS:-100}" python3 -I "$SCRIPT_DIR/fm-fleet-work.py" "${ARGS[@]}" 2>&1 </dev/null >/dev/null) && rc=0 || rc=$?
if [ "$rc" -ne 0 ]; then
  [ "$rc" -ne 124 ] || ERR="export timed out after ${FM_FLEET_WORK_SECS:-100}s"
  fail "$(printf '%s' "${ERR:-export failed}" | head -n 1 | cut -c1-300)"
fi
rm -f "$STATE/.fleet-work.error"
