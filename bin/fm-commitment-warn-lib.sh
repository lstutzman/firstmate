#!/usr/bin/env bash
# fm-commitment-warn-lib.sh - tell a status writer, when the line is written, that it makes an unrecorded commitment.
#
# fm_commitment_warn <text> prints one warning line on stderr when the text makes a commitment by the page check's own
# detector (commitment_phrase in bin/fm-commitment.py) and carries no [commitment=<id>] mark. It never changes stdout or
# the caller's exit code, and says nothing when the detector cannot run (FM_COMMITMENT_PY names another detector, for a
# test). Python starts only when a cheap shell test finds a trigger word, because the status writers run very often.

fm_commitment_warn() {
  local text=$1 py hit phrase restore
  restore=$(shopt -p nocasematch) || true
  shopt -s nocasematch
  case "$text" in
    *"from now on"* | *"every time"* | *standing*) hit=1 ;;
    *) hit=0 ;;
  esac
  eval "$restore"
  [ "$hit" = 1 ] || return 0
  py=${FM_COMMITMENT_PY:-${BASH_SOURCE[0]%/*}/fm-commitment.py}
  [ -r "$py" ] || return 0
  phrase=$(python3 "$py" unmarked "$text" 2>/dev/null) || return 0
  [ -n "$phrase" ] || return 0
  printf 'warning: this line says "%s" about your own behaviour with no [commitment=<id>] mark; the page check will report it. Record it with bin/fm-commitment.sh add and put the mark on the line, or reword the line if it promises nothing.\n' "$phrase" >&2
  return 0
}
