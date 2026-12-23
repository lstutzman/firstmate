#!/usr/bin/env bash
# fm-commitment-refuse-lib.sh - refuse a status line that makes an unrecorded commitment, before it is written.
#
# fm_commitment_refuse <text> returns 1 and prints one line on stderr when the text makes a commitment by the page check's
# own detector (commitment_phrase in bin/fm-commitment.py) and carries no [commitment=<id>] mark; the caller then writes
# nothing and exits 2. It returns 0 and says nothing for any other text, and when the detector cannot run. Python starts
# only when a cheap shell test finds a trigger word, because the status writers run very often.

fm_commitment_refuse() {
  local text=$1 hit phrase restore
  restore=$(shopt -p nocasematch) || true
  shopt -s nocasematch
  case "$text" in
    *"from now on"* | *"every time"* | *standing*) hit=1 ;;
    *) hit=0 ;;
  esac
  eval "$restore"
  [ "$hit" = 1 ] || return 0
  phrase=$(python3 "${BASH_SOURCE[0]%/*}/fm-commitment.py" unmarked -- "$text" 2>/dev/null) || return 0
  [ -n "$phrase" ] || return 0
  printf 'refused, nothing written: this line says "%s" about your own behaviour with no [commitment=<id>] mark. Record it with bin/fm-commitment.sh add and put the mark on the line, or reword the line if it promises nothing.\n' "$phrase" >&2
  return 1
}
