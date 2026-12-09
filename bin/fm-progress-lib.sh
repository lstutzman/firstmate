#!/usr/bin/env bash
# fm-progress-lib.sh - one start line and a steady progress line for long gate tools.
#
# A worker's foreground wait is capped at 590 s and the watcher flags a silent
# pane, so a gate tool that can run longer prints, on stderr:
#   one start line: tool, UTC start time, expected runtime, heartbeat interval
#   one progress line every FM_PROGRESS_SECS (default 60): elapsed time, plus the
#   text of fm_progress_detail when the caller defines that function
# FM_PROGRESS_SECS=off prints nothing, for tests that compare a tool's output.
# Usage: fm_progress_start <tool> <expected-runtime-text>, then fm_progress_stop
# from the caller's cleanup. The heartbeat exits on its own if the caller dies.

FM_PROGRESS_PID=

fm_progress_interval() {
  local v=${FM_PROGRESS_SECS:-60}
  case "$v" in ''|*[!0-9]*|0) v=60 ;; esac
  printf '%s\n' "$v"
}

fm_progress_start() {  # <tool> <expected-runtime-text>
  local tool=$1 expected=$2 interval parent start
  [ "${FM_PROGRESS_SECS:-}" != off ] || return 0
  interval=$(fm_progress_interval)
  parent=$$
  start=$(date +%s)
  printf '%s: started %s UTC, expected runtime %s, progress line every %ss\n' \
    "$tool" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$expected" "$interval" >&2
  (
    while sleep "$interval" </dev/null >/dev/null 2>&1; do
      kill -0 "$parent" 2>/dev/null || exit 0
      detail=
      if declare -F fm_progress_detail >/dev/null 2>&1; then
        detail=$(fm_progress_detail 2>/dev/null || true)
      fi
      printf '%s: still running, %ss elapsed, expected %s%s\n' \
        "$tool" "$(( $(date +%s) - start ))" "$expected" "${detail:+; $detail}" >&2
    done
  ) </dev/null >/dev/null &
  FM_PROGRESS_PID=$!
}

fm_progress_stop() {
  [ -z "$FM_PROGRESS_PID" ] || kill "$FM_PROGRESS_PID" 2>/dev/null || true
  FM_PROGRESS_PID=
}
