#!/usr/bin/env bash
# fm-wake-summary.sh - one line per drained wake row, with the current state that decides it and
# a deterministic verdict: `no-action` or `ACTION`.
#
# Usage: fm-wake-summary.sh [--annotations <file>] < <deduped wake rows>
#
# stdin is the drain's deduplicated queue rows (epoch, sequence, kind, key and payload, tab
# separated). --annotations names the drain's own `wake annotation:` lines for the same
# presentation, so a signal row is judged on the exact unread status lines the drain showed,
# never on a later read. Prints, for each row:
#   #<seq> <kind> <subject>: <verdict> - <deciding state>
# and exits 0 when every row is `no-action` (and there was at least one), 1 otherwise.
# It is read-only: it never writes state, acknowledges a row or runs a gate.
#
# `no-action` is claimed for exactly these cases, each decided from a read that needs no
# judgement; every other row, and any case where a read fails, is `ACTION`:
#   - signal: the drain's annotations carry no unread line for the status file, the newest status
#     line is a `paused:` line that is not a captain hold, not a keyed decision, carries no cause
#     other than external, names no clearing time that has passed, and bin/fm-crew-state.sh
#     reports the task's state as paused.
#   - signal with unread lines: every unread line the drain annotated for the status file folds
#     (one line that does not fold makes the row ACTION, and the folded lines still print in the
#     drain's annotations). A line folds when it is:
#       - a `paused:` line as above that also carries `[wait=job]`, or cause=external together
#         with a `[dep=...]` tag or an `until` time, since the watcher's job, dependency and
#         clearing-time rechecks wake the home when the wait clears; when the newest unread line
#         is such a pause, bin/fm-crew-state.sh must also report the task as paused;
#       - a `working:` line whose note names no pull request URL, no question (`?`) and no failure
#         word (fail, error, crash, broke, exception, traceback);
#       - a `resolved` line;
#       - a keyed `needs-decision` line whose key is still open as a needs-decision in the log
#         before it, opened by a line with the same note: a repeat of an ask already presented.
#         A changed note, a new key, or a key reopened after it was resolved does not fold;
#       - in a secondmate's status file (its task record reads `kind=secondmate`), a relay of an
#         event the secondmate already handled: bin/fm-pr-check.sh's `working: merge handoff
#         delivered to home <home> inbox: <url>`.
#     A line carrying a `[handoff=<home>]` tag folds only as a repeat ask, and a merger's paused
#     PR return (`[key=pr-return-<n>]`) never folds: the parent must relay it. A decision-owned payload (`needs-decision:`) with no unread line stays ACTION.
#   - signal `<task>.turn-ended`: the newest status line is a `[wait=job]` pause as above whose
#     state/<task>.job-wait record has an at= equal to the line's, so the watcher owns the wake
#     (FLEET-851). Without that record the turn end is ACTION (a bare job wait idled 97 minutes).
#     It is ACTION too once state/.job-wait-steered-<task> holds that same at=: the watcher already
#     told the worker the job wait is over, so a turn that ends on the same line leaves nothing else to wake it.
#   - stale: bin/fm-crew-state.sh reports the task paused, the worker's own newest status line
#     (last_crew_unheld_status_line, past any captain-held annotation and the questions it took
#     over) is such a pause, and the wake text is none of the watcher's "declared clearing time has
#     passed" recheck, its "job wait over, steer failed" report, or its long-cadence "awaiting the
#     captain - verified hold transfer" recheck. Signal rows still treat a captain-held newest line
#     as not a pause.
#   - check `merge landed: <task> <pr-url>`: the task is already torn down (its record is gone;
#     teardown removes it together with the backlog move). A task with a live record, merged or
#     not, always wakes: that wake is what triggers cleanup and re-evaluating queued work.
#   - check `<state>/office-lane-<lane>.check.sh: office <id>: <officer> digest <key>; <n> start
#     request(s) delivered to this office's inbox` (a custom check's payload is its script path
#     and its output) with no findings clause, since an office must read findings that were not
#     delivered as start requests: bin/fm-office.sh starts-handled <officer> says every start
#     request in the lane digest is already acknowledged.
# FM_WAKE_SUMMARY_CREW_STATE and FM_WAKE_SUMMARY_OFFICE override the two helper scripts (a test
# seam). Rows are classified up to
# FM_WAKE_SUMMARY_JOBS (default 4) at a time and printed in queue order, because each paused row
# costs a crew-state read of herdr panes. The verdict is the whole handling of a `no-action` row: the drain's --summary mode may
# acknowledge a batch of only those rows when the home opts in (docs/configuration/supervision.md "Wake
# auto-acknowledge").
set -u

SCRIPT_DIR="$(d=${BASH_SOURCE[0]%/*}; [ "$d" != "${BASH_SOURCE[0]}" ] || d=.; cd "${d:-/}" && pwd)"
# shellcheck source=bin/fm-wake-lib.sh
. "$SCRIPT_DIR/fm-wake-lib.sh"
# shellcheck source=bin/fm-classify-lib.sh
. "$SCRIPT_DIR/fm-classify-lib.sh"
# shellcheck source=bin/fm-timeout-lib.sh
. "$SCRIPT_DIR/fm-timeout-lib.sh"

ANNOTATIONS=
case "${1:-}" in
  '') ;;
  --annotations)
    ANNOTATIONS=${2:-}
    [ -n "$ANNOTATIONS" ] && [ "$#" -eq 2 ] || { echo "usage: fm-wake-summary.sh [--annotations <file>] < rows" >&2; exit 2; }
    ;;
  *) echo "usage: fm-wake-summary.sh [--annotations <file>] < rows" >&2; exit 2 ;;
esac

CREW_STATE=${FM_WAKE_SUMMARY_CREW_STATE:-$SCRIPT_DIR/fm-crew-state.sh}
OFFICE=${FM_WAKE_SUMMARY_OFFICE:-$SCRIPT_DIR/fm-office.sh}
NOW=$(date +%s)

VERDICT=
DETAIL=

verdict() { VERDICT=$1; DETAIL=$2; }

short() { # <text> [<max>]: single-line text cut at <max> characters
  local t=${1//$'\t'/ } max=${2:-100}
  t=${t//$'\n'/ }
  if [ "${#t}" -gt "$max" ]; then t="${t:0:max}..."; fi
  printf '%s' "$t"
}

# crew_state_line <task>: the first line of bin/fm-crew-state.sh, or empty on failure.
crew_state_line() {
  local out
  out=$(fm_run_timed 25 "$CREW_STATE" "$1" 2>/dev/null) || return 1
  printf '%s' "${out%%$'\n'*}"
}

crew_state_word() { # <crew-state-line> -> state word
  local rest=${1#state: }
  printf '%s' "${rest%% *}"
}

# pause_line_ok <status-line>: 0 when the line is a declared pause that still needs nothing from
# the supervisor (see the header); otherwise prints why not and returns 1.
pause_line_ok() {
  local line=$1 cause until
  if ! status_is_paused "$line"; then
    printf 'newest status line is not a pause: %s' "$(short "$line" 80)"; return 1
  fi
  if status_is_keyed_decision "$line"; then printf 'the pause line carries a decision key'; return 1; fi
  cause=$(status_line_cause "$line")
  case "$cause" in
    external|unstated) ;;
    *) printf 'the pause names cause=%s, which a supervisor must answer' "$cause"; return 1 ;;
  esac
  if until=$(status_paused_until "$line") && [ -n "$until" ] && [ "$until" -le "$NOW" ]; then
    printf 'the pause names a clearing time that has passed'; return 1
  fi
  return 0
}

# annotation_lines <status-key>: the drain's unread status lines for the file, oldest first.
annotation_lines() {
  [ -n "$ANNOTATIONS" ] && [ -r "$ANNOTATIONS" ] || return 0
  awk -v want=": $1: " '
    index($0, "wake annotation:") == 1 {
      i = index($0, want)
      if (i > 0) print substr($0, i + length(want))
    }
  ' "$ANNOTATIONS"
}

# working_line_folds <status-line>: 0 when a `working:` note names no pull request URL, question
# or failure word, so it is routine progress.
working_line_folds() {
  local note
  status_line_note "$1" note
  case "$note" in *\?*) return 1 ;; esac
  printf '%s' "$note" | grep -Eiq 'https?://[^[:space:]]+/(pull|merge_requests)/[0-9]+|fail|error|crash|broke|exception|traceback' && return 1
  return 0
}

# repeat_decision_folds <status-file> <unread-lines> <index>: 0 when unread line <index> (1-based)
# is a keyed needs-decision whose key is still open as a needs-decision in the log before it,
# opened by a line with the same note. The unread block is located as the last run of log lines
# equal to the annotated lines; when it cannot be found the line does not fold.
repeat_decision_folds() {
  local f=$1 lines=$2 index=$3 line key note start hist kind open opening='' candidate ckey cverb cnote
  line=$(printf '%s\n' "$lines" | sed -n "${index}p")
  status_is_keyed_decision "$line" || return 1
  key=$(_fm_decision_key "$line" "") || return 1
  status_line_note "$line" note
  [ -f "$f" ] && [ -r "$f" ] && [ ! -L "$f" ] || return 1
  start=$(printf '%s\n' "$lines" | awk -v want="$(printf '%s\n' "$lines" | awk 'END { print NR }')" '
    NR == FNR { u[NR] = $0; next }
    { gsub(/[\t\r]/, " "); f[FNR] = $0; n = FNR }
    END {
      for (i = n - want + 1; i >= 1; i--) {
        ok = 1
        for (k = 1; k <= want; k++) if (f[i + k - 1] != u[k]) { ok = 0; break }
        if (ok) { print i; exit }
      }
      print 0
    }' - "$f") || return 1
  case "$start" in ''|0|*[!0-9]*) return 1 ;; esac
  hist=$(mktemp "$WORK/hist.XXXXXX") || return 1
  head -n "$((start + index - 2))" "$f" > "$hist" 2>/dev/null || { rm -f "$hist"; return 1; }
  kind=$(_fm_status_kind "$f" "")
  open=$(status_open_decisions "$hist" "$kind")
  while IFS= read -r candidate || [ -n "$candidate" ]; do
    status_line_verb "$candidate" cverb
    [ "$cverb" = needs-decision ] || continue
    ckey=$(_fm_decision_key "$candidate" "") || continue
    [ "$ckey" = "$key" ] && opening=$candidate
  done < <(grep -F "key=$key]" "$hist" 2>/dev/null || true)
  rm -f "$hist"
  printf '%s\n' "$open" | awk -F '\t' -v k="$key" '$1 == k && $2 == "needs-decision" { found = 1 } END { exit !found }' || return 1
  [ -n "$opening" ] || return 1
  status_line_note "$opening" cnote
  [ "$cnote" = "$note" ]
}

# The secondmate relay line bin/fm-pr-check.sh publishes, stamped as status_stamp_line stamps it.
MATE_DELIVERED_RE='^working( \[at=[^]]*\])?: merge handoff delivered to home [A-Za-z0-9._-]+ inbox: (https?://[^[:space:]]+)$'

# unread_lines_fold <status-file> <unread-lines>: 0 when every unread line folds (see the
# header), printing a short account; otherwise prints the newest line that does not fold and
# why, and returns 1.
unread_lines_fold() {
  local f=$1 lines=$2 line i=0 folded=0 why miss='' mate=false
  [ "$(_fm_status_kind "$f" "")" = secondmate ] && mate=true
  while IFS= read -r line || [ -n "$line" ]; do
    i=$((i + 1))
    [ -n "$line" ] || continue
    if why=$(unread_line_folds "$f" "$lines" "$i" "$line" "$mate"); then folded=$((folded + 1)); else miss=$why; fi
  done <<EOF
$lines
EOF
  if [ -n "$miss" ]; then printf '%s' "$miss"; return 1; fi
  printf '%s routine line(s)' "$folded"
}

# unread_line_folds <status-file> <unread-lines> <index> <line> <mate>: 0 when the line folds;
# otherwise prints why not and returns 1. <mate> is true for a secondmate's status file.
unread_line_folds() {
  local f=$1 lines=$2 i=$3 line=$4 mate=$5 verb why cause
  status_line_verb "$line" verb
  case "$verb:$line" in
    needs-decision:*) ;;
    *'[handoff='*|"${FM_CLASSIFY_PAUSED_VERB:-$FM_CLASSIFY_PAUSED_VERB_DEFAULT}"':'*'[key=pr-return-'*)
      printf 'unread line to relay: %s' "$(short "$line" 90)"; return 1 ;;
  esac
  case "$verb" in
    "${FM_CLASSIFY_PAUSED_VERB:-$FM_CLASSIFY_PAUSED_VERB_DEFAULT}")
      if ! why=$(pause_line_ok "$line"); then printf 'unread paused line: %s (%s)' "$(short "$line" 70)" "$why"; return 1; fi
      cause=$(status_line_cause "$line")
      if ! status_is_job_wait "$line" \
        && ! { [ "$cause" = external ] && { status_line_dep "$line" >/dev/null || status_paused_until "$line" >/dev/null; }; }; then
        printf 'unread paused line: %s (names no job wait, dependency or clearing time)' "$(short "$line" 70)"; return 1
      fi
      ;;
    working)
      working_line_folds "$line" || { [ "$mate" = true ] && [[ "$line" =~ $MATE_DELIVERED_RE ]]; } \
        || { printf 'unread working line: %s' "$(short "$line" 90)"; return 1; }
      ;;
    "${FM_CLASSIFY_RESOLVE_VERB:-$FM_CLASSIFY_RESOLVE_VERB_DEFAULT}") ;;
    needs-decision)
      repeat_decision_folds "$f" "$lines" "$i" || { printf 'unread needs-decision line: %s' "$(short "$line" 90)"; return 1; }
      ;;
    *) printf 'unread %s line: %s' "$verb" "$(short "$line" 90)"; return 1 ;;
  esac
}

classify_signal() { # <key> <payload>
  local key=$1 payload=$2 id line lines newest word why at decision=false
  case "$payload" in needs-decision:*) decision=true ;; esac
  if ! fm_wake_status_key_map "$key"; then verdict ACTION "not a status file signal"; return; fi
  id=${FM_WAKE_STATUS_KEY%.status}
  if [ "$FM_WAKE_STATUS_HISTORICAL" = true ]; then
    # A turn end inside an unexpired job wait whose log the watcher reads needs no supervisor: the
    # watcher steers the worker at the marker (bin/fm-watch.sh job_wait_steer_if_done, the same at=
    # match) and the stale path surfaces once --until passes. A wait with no such record still
    # surfaces, the PC-5950 failure (FLEET-851). Once the watcher has steered this same declaration
    # (state/.job-wait-steered-<task> holds its at=) the job wait is over and the worker has ended its
    # turn on the same line, so the turn end wakes the supervisor.
    newest=$(last_status_line "$STATE/$FM_WAKE_STATUS_KEY")
    if [ -n "$newest" ] && status_is_job_wait "$newest" && pause_line_ok "$newest" >/dev/null \
      && at=$(status_line_at_epoch "$newest") && [ "$(sed -n 's/^at=//p' "$STATE/$id.job-wait" 2>/dev/null | tail -n 1)" = "$at" ]; then
      if [ "$(cat "$STATE/.job-wait-steered-$id" 2>/dev/null || true)" = "$at" ]; then
        # A turn that ended before the steer was sent is the turn the steer itself wakes; only a
        # turn end after the steer means the worker moved on without a new line.
        if [ -e "$STATE/$id.turn-ended" ] && ! [ "$STATE/$id.turn-ended" -nt "$STATE/.job-wait-steered-$id" ]; then
          verdict no-action "turn ended before the watcher's job-wait steer; $(short "$newest" 80)"; return
        fi
        verdict ACTION "job wait already over, the watcher steered the worker and its turn ended on the same line; $(short "$newest" 80)"; return
      fi
      verdict no-action "turn ended inside a watched job wait; $(short "$newest" 80)"; return
    fi
    verdict ACTION "turn-ended row, read the task's status"; return
  fi
  lines=$(annotation_lines "$FM_WAKE_STATUS_KEY")
  if [ "$decision" = true ] && [ -z "$lines" ]; then verdict ACTION "decision-owned signal"; return; fi
  if [ -n "$lines" ]; then
    if ! why=$(unread_lines_fold "$STATE/$FM_WAKE_STATUS_KEY" "$lines"); then verdict ACTION "$why"; return; fi
    newest=${lines##*$'\n'}
    if status_is_paused "$newest"; then
      if ! line=$(crew_state_line "$id") || [ -z "$line" ]; then verdict ACTION "crew state unreadable"; return; fi
      word=$(crew_state_word "$line")
      if [ "$word" != paused ]; then verdict ACTION "$line"; return; fi
    fi
    verdict no-action "folded $why; newest: $(short "$newest" 80)"; return
  fi
  newest=$(last_status_line "$STATE/$FM_WAKE_STATUS_KEY")
  if [ -z "$newest" ]; then verdict ACTION "no status line to judge"; return; fi
  if why=$(pause_line_ok "$newest"); then :; else verdict ACTION "$why"; return; fi
  if ! line=$(crew_state_line "$id") || [ -z "$line" ]; then
    verdict ACTION "crew state unreadable"; return
  fi
  word=$(crew_state_word "$line")
  if [ "$word" != paused ]; then verdict ACTION "$line"; return; fi
  verdict no-action "declared pause already presented; $line"
}

classify_stale() { # <key> <payload>
  local key=$1 payload=$2 task line word newest why
  task=$(window_to_task "$key" "$STATE")
  if [ -z "$task" ] || [ ! -e "$STATE/$task.meta" ]; then verdict ACTION "no task record for $key"; return; fi
  case "$payload" in
    *"declared clearing time has passed"*) verdict ACTION "the declared pause time has passed, confirm the wait cleared"; return ;;
    *"job wait over, steer failed"*) verdict ACTION "the job ended and the watcher cannot reach the worker, steer it by hand"; return ;;
    *"awaiting the captain - verified hold transfer"*) verdict ACTION "the long-cadence recheck of a captain hold, answer the held decision or release the hold"; return ;;
  esac
  if ! line=$(crew_state_line "$task") || [ -z "$line" ]; then verdict ACTION "crew state unreadable"; return; fi
  word=$(crew_state_word "$line")
  if [ "$word" != paused ]; then verdict ACTION "$line"; return; fi
  # The worker's own line: a captain-held line is the supervisor's annotation over it.
  newest=$(last_crew_unheld_status_line "$STATE/$task.status")
  [ -n "$newest" ] || newest=$(last_status_line "$STATE/$task.status")
  if why=$(pause_line_ok "$newest"); then :; else verdict ACTION "$why"; return; fi
  verdict no-action "declared pause, recheck cadence only; $line"
}

classify_check() { # <key> <payload>
  local key=$1 payload=$2 id url officer line
  if [[ "$payload" =~ ^check:\ merge\ landed:\ ([A-Za-z0-9._-]+)\ (https?://[^[:space:]]+) ]]; then
    id=${BASH_REMATCH[1]}; url=${BASH_REMATCH[2]}
    if [ -e "$STATE/$id.meta" ]; then
      line=$(crew_state_line "$id") || line="crew state unreadable"
      verdict ACTION "task $id is still recorded, so this wake triggers its teardown, backlog move and re-evaluation; $line"
    else
      verdict no-action "task $id is already torn down (no task record); $url"
    fi
    return
  fi
  if [[ "$payload" =~ ^check:\ [^[:space:]]*/office-lane-([a-z0-9-]+)\.check\.sh:\ office\ [a-z0-9-]+:\ ([a-z0-9-]+)\ digest\ [0-9T-]{10,13}\;\ [0-9]+\ start\ request\(s\)\ delivered\ to\ this\ office\'s\ inbox$ ]]; then
    officer=${BASH_REMATCH[2]}
    if fm_run_timed 20 "$OFFICE" starts-handled "$officer" >/dev/null 2>&1; then
      verdict no-action "every $officer start request in the digest is already acknowledged"
    else
      verdict ACTION "the $officer start request(s) are not all acknowledged yet"
    fi
    return
  fi
  verdict ACTION "$(short "$payload" 100)"
}

# classify_row <seq> <kind> <key> <payload> <out-prefix>: classify one row and write its verdict
# word to <out-prefix>.verdict and its summary line to <out-prefix>.line. A row's verdict reads
# only that row's own status log and one crew-state call (each paused row costs herdr pane
# reads, about a second under load), so the rows are independent and run concurrently.
classify_row() {
  local seq=$1 kind=$2 key=$3 payload=$4 out=$5 subject
  case "$kind" in
    signal) classify_signal "$key" "$payload"; subject=$key ;;
    stale) classify_stale "$key" "$payload"; subject=$key ;;
    check) classify_check "$key" "$payload"; subject=$key ;;
    heartbeat) verdict ACTION "fleet review"; subject=fleet ;;
    *) verdict ACTION "unrecognised row kind"; subject=$key ;;
  esac
  printf '%s\n' "$VERDICT" > "$out.verdict"
  printf '#%s %s %s: %s - %s\n' "$seq" "$kind" "$subject" "$VERDICT" "$(short "$DETAIL" 160)" > "$out.line"
}

# FM_WAKE_SUMMARY_JOBS bounds how many rows are classified at once (default 4; an unset,
# non-numeric or zero value means 4). The lines print in queue order whatever the job count.
JOBS=${FM_WAKE_SUMMARY_JOBS:-4}
case "$JOBS" in ''|*[!0-9]*|0) JOBS=4 ;; esac

WORK=$(mktemp -d "${TMPDIR:-/tmp}/fm-wake-summary.XXXXXX") || exit 2

# On every exit, stop each classifier job still running (an interrupt leaves them) with its
# whole process tree, then reap it: a bounded crew-state read runs in timeout's own process
# group, so killing the job alone would leave it, and a leftover child holding this script's
# stdout or stderr keeps a caller's command substitution (or a CI step) waiting. One ps
# snapshot, parents before children; TERM, because background jobs here ignore INT.
stop_jobs() {
  local roots
  roots=$(jobs -p)
  if [ -n "$roots" ]; then
    # shellcheck disable=SC2046  # one pid per word
    kill -TERM $(ps -A -o pid= -o ppid= | awk -v roots="$roots" '
      BEGIN { n = split(roots, r, /[[:space:]]+/); for (i = 1; i <= n; i++) if (r[i] != "") root[r[i]] = 1 }
      { kids[$2] = kids[$2] " " $1; live[$1] = 1 }
      END {
        for (p in root) if (p in live) q[++t] = p
        for (h = 1; h <= t; h++) { print q[h]; m = split(kids[q[h]], k, " "); for (j = 1; j <= m; j++) q[++t] = k[j] }
      }') 2>/dev/null
    wait
  fi
  rm -rf -- "$WORK"
}
trap stop_jobs EXIT

# Background jobs get /dev/null for stdin, so none can consume the rows still queued here.
n=0
running=0
while IFS=$'\t' read -r _epoch seq kind key payload; do
  [ -n "$seq" ] || continue
  n=$((n + 1))
  classify_row "$seq" "$kind" "$key" "$payload" "$WORK/$n" &
  running=$((running + 1))
  if [ "$running" -ge "$JOBS" ]; then wait; running=0; fi
done
wait

total=0
actions=0
i=1
while [ "$i" -le "$n" ]; do
  # A job that died before writing its line leaves no file: report it, never skip the row.
  if [ -f "$WORK/$i.line" ]; then
    cat "$WORK/$i.line"
    [ "$(cat "$WORK/$i.verdict" 2>/dev/null)" = no-action ] || actions=$((actions + 1))
  else
    printf '#? row %s: ACTION - classifier job ended without a verdict\n' "$i"
    actions=$((actions + 1))
  fi
  total=$((total + 1))
  i=$((i + 1))
done
[ "$total" -gt 0 ] && [ "$actions" -eq 0 ]
