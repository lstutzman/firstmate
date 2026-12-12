#!/usr/bin/env bash
# fm-watch-thresholds-lib.sh - single owner of the watcher's idle thresholds.
#
# Sourced by bin/fm-watch.sh, bin/fm-watch-backstop.sh, bin/fm-supervise-daemon.sh
# and bin/fm-brief.sh, so the numbers a worker's brief states are the numbers the
# watcher acts on and cannot drift from them.
#   fm_stale_escalate_secs   idle seconds before a provably-working stale pane
#                            escalates as a possible wedge
#                            (FM_STALE_ESCALATE_SECS, default 240)
#   fm_backstop_stale_secs   watcher beacon age the out-of-session backstop treats
#                            as supervision down
#                            (FM_WATCH_BACKSTOP_STALE_SECS, default 900; zero or
#                            a non-number falls back to the default)

FM_STALE_ESCALATE_SECS_DEFAULT=240
FM_BACKSTOP_STALE_SECS_DEFAULT=900

fm_stale_escalate_secs() {
  printf '%s\n' "${FM_STALE_ESCALATE_SECS:-$FM_STALE_ESCALATE_SECS_DEFAULT}"
}

fm_backstop_stale_secs() {
  local v=${FM_WATCH_BACKSTOP_STALE_SECS:-$FM_BACKSTOP_STALE_SECS_DEFAULT}
  case "$v" in ''|*[!0-9]*|0) v=$FM_BACKSTOP_STALE_SECS_DEFAULT ;; esac
  printf '%s\n' "$v"
}
