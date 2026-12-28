#!/usr/bin/env bash
# fm-parent-branch-rows.sh - the parent fleet's counted branch rows, written for a remote home to read.
#
# Usage: fm-parent-branch-rows.sh <out-file> [now-epoch] [for-home-id]
#        fm-parent-branch-rows.sh --push
#
# A home whose parent is on another machine cannot read the parent's tree, so it cannot count the parent's parked and
# in-flight branches or their stream marks (bin/fm-project-capacity-lib.sh, fm_branch_remote_parent_root). The parent
# builds this copy and bin/fm-remote-inherit-push.sh sends it to each remote home as the inherited item
# config/parent-branch-rows; no route back to the parent is given to the remote host. bin/fm-project-capacity-lib.sh
# (fm_parent_branch_rows_read) owns the grammar and what a stale or missing copy means.
#
# One block per project in <home>/projects that config/pr-drain-projects lists, from bin/fm-branch-cap.sh --rows --marks
# run in this home, so the rows are exactly what this home counts. A project whose count could not be made is a block
# with only `unread=` lines, never an empty one. With no listed project nothing is written and <out-file> is left
# absent. Always exits 0 unless <out-file> cannot be written.
#
# With <for-home-id>, the copy is for that remote home: rows this home counted from that home's own cached summary
# (label `<id> on <for-home-id>`) are left out, because the remote home counts its own ships from its own records and a
# cached row of a ship that has since landed there would count again.
#
# --push sends only this item to every remote second mate in data/secondmates.md, each under its route's transaction
# lock with the next generation, as bin/fm-office.sh sends an office's feed. The rows alone owe no reread, because
# bin/fm-branch-cap.sh reads the copy on every count; when the push also changed another item (the shared captain file
# rides along with every remote inherit push), the nudge is sent as bin/fm-config-push.sh does: the reread is recorded
# as owed before the push (bin/fm-secondmate-nudge-lib.sh), so a kill or a nudge that cannot be sent leaves it owed for
# the next convergence. bin/fm-watch.sh (remote_summary_tick) runs it after each
# remote-summary refresh, every FM_REMOTE_SUMMARY_INTERVAL_SECS (default 1800), well inside the reader's
# FM_PARENT_ROWS_MAX_AGE (default 7200). A home whose push fails gets one `warning: config/parent-branch-rows: not
# pushed to <id>: <why>` line on stderr and the others are still sent; the exit is 1 when any failed.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"
PROJECTS="${FM_PROJECTS_OVERRIDE:-$FM_HOME/projects}"
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"

if [ "${1:-}" = --push ]; then
  # shellcheck source=bin/fm-secondmate-registry-lib.sh
  . "$SCRIPT_DIR/fm-secondmate-registry-lib.sh"
  # shellcheck source=bin/fm-wake-lib.sh
  . "$SCRIPT_DIR/fm-wake-lib.sh"
  # shellcheck source=bin/fm-secondmate-nudge-lib.sh
  . "$SCRIPT_DIR/fm-secondmate-nudge-lib.sh"
  [ -f "$DATA/secondmates.md" ] && [ ! -L "$DATA/secondmates.md" ] || exit 0
  status=0
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in "- "*) ;; *) continue ;; esac
    secondmate_registry_parse_line "$line" || continue
    [ "$SECONDMATE_REGISTRY_REMOTE" -eq 1 ] || continue
    id=$SECONDMATE_REGISTRY_ID
    why=
    lock=$(fm_remote_inherit_transaction_lock_path "$STATE" "$id") || lock=
    if [ -z "$lock" ] || ! fm_lock_acquire_wait "$lock"; then
      why="cannot lock its remote inheritance"
    else
      gen=$(fm_remote_inherit_generation_next "$STATE" "$id" 2>/dev/null) || gen=
      pending=0
      if fm_secondmate_remote_nudge_owed "$STATE" "$id"; then pending=1; fi
      if [ -z "$gen" ]; then
        why="cannot publish the next inheritance generation"
      elif ! fm_secondmate_nudge_write "$STATE" "$id" "$SECONDMATE_REGISTRY_HOME" "" remote "$FM_REMOTE_SECOND_MATE_NUDGE_MESSAGE" 1 1; then
        why="cannot record the owed reread"
      else
        rc=0
        out=$(FM_INHERITABLE_CONFIG=parent-branch-rows "$SCRIPT_DIR/fm-remote-inherit-push.sh" "$id" "$gen" 2>&1) || rc=$?
        [ -z "$out" ] || printf '%s\n' "$out"
        nudge=$pending
        if [ "$rc" -eq 255 ] || fm_remote_inherit_changed "$out"; then nudge=1; fi
        if [ "$rc" -ne 0 ]; then
          why=$(printf '%s\n' "$out" | sed -n 's/^error: //p' | head -n 1)
          [ -n "$why" ] || why="the remote push exited $rc"
          [ "$nudge" -eq 1 ] || fm_secondmate_nudge_write "$STATE" "$id" "$SECONDMATE_REGISTRY_HOME" "" remote \
            "$FM_REMOTE_SECOND_MATE_NUDGE_MESSAGE" 1 0 || true
        elif [ "$nudge" -eq 0 ]; then
          rm -f -- "$(fm_secondmate_nudge_marker_path "$STATE" "$id")"
        elif FM_HOME="$FM_HOME" FM_ROOT_OVERRIDE="$FM_ROOT" FM_STATE_OVERRIDE="$STATE" \
          "$SCRIPT_DIR/fm-send.sh" "fm-$id" "$FM_REMOTE_SECOND_MATE_NUDGE_MESSAGE" >/dev/null 2>&1; then
          rm -f -- "$(fm_secondmate_nudge_marker_path "$STATE" "$id")"
        else
          printf 'warning: config/parent-branch-rows: %s: reread nudge not sent; retry retained\n' "$id" >&2
        fi
      fi
      fm_lock_release "$lock" || true
    fi
    if [ -n "$why" ]; then
      printf 'warning: config/parent-branch-rows: not pushed to %s: %s\n' "$id" "$why" >&2
      status=1
    fi
  done < "$DATA/secondmates.md"
  exit "$status"
fi

OUT=${1:?usage: fm-parent-branch-rows.sh <out-file> [now-epoch] [for-home-id]}
NOW=${2:-$(date +%s)}
case "$NOW" in '' | *[!0-9]*) echo "error: now-epoch must be seconds" >&2; exit 2 ;; esac
FOR=${3:-}
case "$FOR" in *[!A-Za-z0-9._-]*) echo "error: for-home-id is not a second mate id" >&2; exit 2 ;; esac

TMP=$(mktemp -d "${TMPDIR:-/tmp}/fm-parent-branch-rows.XXXXXX") || { echo "error: cannot create a staging directory" >&2; exit 1; }
trap 'rm -rf -- "$TMP"' EXIT

: > "$TMP/body"
blocks=0
for dir in "$PROJECTS"/*/; do
  [ -d "$dir" ] || continue
  dir=${dir%/}
  name=$(basename "$dir")
  case "$name" in '' | .* | *[!A-Za-z0-9._-]*) continue ;; esac
  listed=$(FM_HOME=$FM_HOME FM_CONFIG_OVERRIDE=$CONFIG "$SCRIPT_DIR/fm-project-mode.sh" --pr-drain-projects "$name" 2>/dev/null) || listed=
  [ "$listed" = listed ] || continue
  blocks=$((blocks + 1))
  printf 'project=%s\n' "$name" >> "$TMP/body"
  FM_HOME=$FM_HOME FM_CONFIG_OVERRIDE=$CONFIG "$SCRIPT_DIR/fm-branch-cap.sh" --rows --marks "$dir" > "$TMP/cap" 2>/dev/null || : > "$TMP/cap"
  head=$(sed -n 1p "$TMP/cap")
  case "$head" in
    "branches "*) ;;
    "unknown "*)
      printf 'unread=%s\n' "$(printf '%s' "${head#unknown "$name" }" | tr -d '[:cntrl:]')" >> "$TMP/body"
      continue
      ;;
    *)
      printf 'unread=%s\n' "its branch count gave no answer" >> "$TMP/body"
      continue
      ;;
  esac
  # A cut-short answer is not a count: both ends must have printed.
  if ! grep -qx rows-end "$TMP/cap" || ! grep -qx marks-end "$TMP/cap"; then
    printf 'unread=%s\n' "its branch count was cut short" >> "$TMP/body"
    continue
  fi
  # The cap line's own named gaps (`unread: a; b`), and the open PR count when GitHub was unreadable.
  case "$head" in
    *" unread: "*)
      unread=${head#* unread: }
      printf 'unread=%s\n' "$(printf '%s' "$unread" | tr -d '[:cntrl:]')" >> "$TMP/body"
      ;;
  esac
  parked=${head#* parked=}
  parked=${parked%% *}
  inflight=${head#* in_flight=}
  inflight=${inflight%% *}
  named=0
  grep '^mark ' "$TMP/cap" > "$TMP/marks" || true
  while IFS=' ' read -r word part branch label; do
    [ "$word" = row ] || continue
    id=${label%% *}
    case "$branch" in '' | *[!A-Za-z0-9._/@+-]*) continue ;; esac
    case "$id" in '' | *[!A-Za-z0-9._-]*) continue ;; esac
    if [ -n "$FOR" ] && [ "$label" = "$id on $FOR" ]; then
      named=$((named + 1))
      printf '%s\n' "$branch" >> "$TMP/rowbranches"
      continue
    fi
    mark=$(awk -v b="$branch" '$1 == "mark" && $2 == b { print $3; exit }' "$TMP/marks")
    case "$mark" in 1 | 0) ;; *) mark='?' ;; esac
    printf 'row %s %s %s %s\n' "$part" "$branch" "$mark" "$id" >> "$TMP/body"
    named=$((named + 1))
    printf '%s\n' "$branch" >> "$TMP/rowbranches"
  done < "$TMP/cap"
  while IFS=' ' read -r word branch mark; do
    [ "$word" = mark ] || continue
    case "$branch" in '' | *[!A-Za-z0-9._/@+-]*) continue ;; esac
    case "$mark" in 1 | 0) ;; *) mark='?' ;; esac
    ! grep -Fxq -- "$branch" "$TMP/rowbranches" 2>/dev/null || continue
    printf 'head %s %s\n' "$branch" "$mark" >> "$TMP/body"
  done < "$TMP/cap"
  : > "$TMP/rowbranches"
  case "$parked$inflight" in
    '' | *[!0-9]*) ;;
    *)
      [ "$((parked + inflight))" -le "$named" ] || printf 'unnamed %s\n' "$((parked + inflight - named))" >> "$TMP/body"
      ;;
  esac
done

if [ "$blocks" -eq 0 ]; then
  rm -f -- "$OUT"
  exit 0
fi
{
  printf 'fm-parent-branch-rows-v1\n'
  printf 'generated=%s\n' "$NOW"
  cat "$TMP/body"
} > "$TMP/out" || exit 1
mv -f -- "$TMP/out" "$OUT" || { echo "error: cannot write $OUT" >&2; exit 1; }
