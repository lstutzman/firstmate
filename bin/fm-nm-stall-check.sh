#!/usr/bin/env bash
# fm-nm-stall-check.sh - raise one wake when a no-mistakes run of a task in this
# home looks stalled or died with its daemon. It never cancels or answers a run.
# The one run it restarts is a failed run whose run error is exactly
# `daemon shutting down` (see "daemon" below); every other failure is left alone.
#
# Usage:
#   fm-nm-stall-check.sh sweep
#   fm-nm-stall-check.sh --help
#
# bin/fm-watch.sh runs `sweep` on every check sweep and turns its one output
# line into a `check: nm-stall:` wake. Three conditions are watched, for each local
# no-mistakes ship in state/*.meta (kind=ship, mode=no-mistakes, no remote_host,
# a branch and a worktree), read from `no-mistakes axi status` in the task's copy
# through bin/fm-nm-run-lib.sh, the same reader fm-crew-state.sh uses:
#   pending  the run is pending and no step has started, for 5 minutes or more
#            (FM_NM_STALL_PENDING_SECS), while a run slot is free. A slot counts as
#            free unless the running runs, counted machine-wide, reach
#            max_concurrent_runs. Both are read once per sweep from the no-mistakes
#            home (NM_HOME, default ~/.no-mistakes): the runs with status running
#            across every repo from its state.sqlite, opened read-only, and the cap
#            from its config.yaml. A run queued behind full slots stays silent and
#            its clock does not start. When the count or the cap cannot be read the
#            wake still goes out and says the run slot state is unknown; it never
#            claims a slot is free.
#   gate     the run is parked at a gate for 30 minutes or more
#            (FM_NM_STALL_GATE_SECS) with no answer. The wake names the gate and
#            routes it: a finding whose action column is ask-user is owed by the
#            captain through firstmate (the same rule as fm-crew-state.sh); any
#            other gate is the task's own worker's to answer.
#   daemon   the run ended `failed` and its run error (the `error:` line of
#            `axi status`) is exactly `daemon shutting down`, which no-mistakes
#            v1.106.1 writes when the daemon is stopped mid-run (the step error
#            reads `agent fix: daemon shutting down`). The daemon is normally back
#            within seconds, so the check reruns the run once with
#            `no-mistakes rerun` from the task's copy, waiting at most
#            FM_NM_STALL_READ_SECS (and never past the sweep budget) for the
#            command to return; exit 0 or a timeout counts as started. The wake
#            says the run was rerun (task id, old run id), or that the rerun
#            command failed; a failed rerun is never retried inside the sweep.
#            Each failed run id is attempted at most once, recorded in
#            state/.nm-stall-rerun before the command starts, and a task gets at
#            most FM_NM_STALL_RERUN_CAP (default 3) automatic reruns per spawn
#            (the meta's spawn_gen); past the cap the wake only reports.
# Age (pending and gate) is the later of the time this check first saw the state and, for a gate, the
# `awaiting_agent: parked <duration>` the run reports itself. The pending age has
# no run-side timestamp, so it counts from first sight and a check that started
# after the run began undercounts it.
#
# Each (task, run id, state) wakes once. A gate in a new step or a new run is a new
# state. The record state/.nm-stall-check keeps one row per observed state and drops
# the row as soon as a read shows the run moved on (a step started, the gate was
# answered, the run ended), so a later stall wakes again. A read that fails or times
# out leaves the task's rows untouched: no wake, no reset. The sweep stops reading
# after FM_NM_STALL_BUDGET_SECS (default 20, under the watcher's 30 second check
# bound); tasks not reached keep their rows. The line is printed before the record
# is published, so a failed publish can repeat a wake but never swallow one.
set -u
export LC_ALL=C

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
RECORD="$STATE/.nm-stall-check"

# shellcheck source=bin/fm-backend.sh
. "$SCRIPT_DIR/fm-backend.sh"
# shellcheck source=bin/fm-pr-lib.sh
. "$SCRIPT_DIR/fm-pr-lib.sh"
# shellcheck source=bin/fm-nm-run-lib.sh
. "$SCRIPT_DIR/fm-nm-run-lib.sh"

usage() {
  sed -n '2,60{s/^# \{0,1\}//;p;}' "$0"
}

num_or() {  # <value> <default>
  case "$1" in ''|*[!0-9]*) printf '%s' "$2" ;; *) printf '%s' "$1" ;; esac
}

PENDING_SECS=$(num_or "${FM_NM_STALL_PENDING_SECS:-}" 300)
GATE_SECS=$(num_or "${FM_NM_STALL_GATE_SECS:-}" 1800)
READ_SECS=$(num_or "${FM_NM_STALL_READ_SECS:-}" 5)
BUDGET_SECS=$(num_or "${FM_NM_STALL_BUDGET_SECS:-}" 20)
RERUN_CAP=$(num_or "${FM_NM_STALL_RERUN_CAP:-}" 3)
RERUN_RECORD="$STATE/.nm-stall-rerun"

now_epoch() {
  case "${FM_NM_STALL_NOW:-}" in
    ''|*[!0-9]*) date +%s ;;
    *) printf '%s\n' "$FM_NM_STALL_NOW" ;;
  esac
}

# Seconds in a `parked 1h2m3s` style duration; 0 when it cannot be read.
parked_secs() {  # <toon-output>
  fm_nm_field "$1" awaiting_agent | awk '
    { s = $0; gsub(/"/, "", s); sub(/^parked[ \t]*/, "", s) }
    {
      total = 0
      while (match(s, /^[0-9]+[hms]/)) {
        n = substr(s, 1, RLENGTH - 1); u = substr(s, RLENGTH, 1)
        total += n * (u == "h" ? 3600 : u == "m" ? 60 : 1)
        s = substr(s, RLENGTH + 1)
      }
      print total; exit
    }
    END { if (NR == 0) print 0 }'
}

# Name of the gate a parked run waits at.
gate_name() {  # <toon-output>
  local out=$1 name steps statuses i=0 s
  name=$(fm_nm_strip_quotes "$(fm_nm_field "$out" gate)")
  if [ -z "$name" ]; then
    steps=$(fm_nm_table_column "$out" steps step)
    statuses=$(fm_nm_table_column "$out" steps status)
    while IFS= read -r s; do
      i=$((i + 1))
      case "$s" in
        awaiting_approval|fix_review) name=$(printf '%s\n' "$steps" | sed -n "${i}p"); break ;;
      esac
    done <<< "$statuses"
  fi
  printf '%s' "${name:-gate}"
}

# 0 when the machine's run slots are provably full. Sets SLOT_NOTE to the phrase
# the pending wake uses. The cap is machine-wide, so the count is too: runs with
# status running over every repo, from no-mistakes' state database (opened
# read-only) beside the config that holds the cap, read once per sweep for each
# database. A count or cap that cannot be read leaves the state unknown, never
# free.
SLOT_NOTE=
SLOT_RC=
SLOT_DB=
slots_full() {  # <worktree>
  local wt=$1 db running cap
  db=$(fm_nm_state_db "$wt")
  [ -z "$SLOT_RC" ] || [ "$db" != "$SLOT_DB" ] || return "$SLOT_RC"
  SLOT_DB=$db
  SLOT_RC=1
  SLOT_NOTE="the run slot state is unknown"
  [ "$SECONDS" -lt "$BUDGET_SECS" ] || return 1
  running=$(fm_nm_bounded "$wt" "$READ_SECS" python3 -I - "$db" "$READ_SECS" 2>/dev/null <<'PY'
import sqlite3
import sys
from contextlib import closing
from pathlib import Path

database, timeout = sys.argv[1], float(sys.argv[2])
with closing(sqlite3.connect(Path(database).as_uri() + "?mode=ro", uri=True, timeout=timeout)) as db:
    print(db.execute("SELECT COUNT(*) FROM runs WHERE status = 'running'").fetchone()[0])
PY
  ) || return 1
  case "$running" in ''|*[!0-9]*) return 1 ;; esac
  cap=$(sed -n 's/^max_concurrent_runs:[[:space:]]*\([0-9][0-9]*\).*/\1/p' "${db%/*}/config.yaml" 2>/dev/null | head -1)
  [ -n "$cap" ] || return 1
  SLOT_NOTE="a run slot is free ($running of $cap run slots in use machine-wide)"
  [ "$running" -lt "$cap" ] || SLOT_RC=0
  return "$SLOT_RC"
}

# Who owes the gate's answer.
gate_owner() {  # <toon-output> <task>
  local ids actions i=0 a hit=''
  ids=$(fm_nm_table_column "$1" findings id)
  actions=$(fm_nm_table_column "$1" findings action)
  while IFS= read -r a; do
    i=$((i + 1))
    [ "$a" = ask-user ] || continue
    hit="${hit:+$hit,}$(printf '%s\n' "$ids" | sed -n "${i}p")"
  done <<< "$actions"
  if [ -n "$hit" ]; then
    printf 'owed by the captain through firstmate (ask-user findings %s)' "$hit"
  else
    printf "owed by the task's own worker (%s)" "$2"
  fi
}

# Replace <file> with <content> atomically; 1 when it could not be written.
publish_record() {  # <file> <content>
  local tmp
  tmp=$(umask 077; mktemp "$1.XXXXXX" 2>/dev/null) || return 1
  if printf '%s' "$2" > "$tmp" && mv -f -- "$tmp" "$1"; then return 0; fi
  rm -f -- "$tmp"
  return 1
}

# Handle a run that failed with its daemon: print the wake line (or nothing).
# The record row (task, spawn_gen, run id, kind) is published before the rerun
# starts, so a repeat sweep never reruns the same run id. Kinds: rerun (counts
# toward the cap), capped. A record that cannot be published means no rerun.
rerun_after_daemon_stop() {  # <task> <worktree> <run_id> <spawn_gen>
  local id=$1 wt=$2 run_id=$3 gen=$4 n rc budget_left rerun_rows
  rerun_rows=$(cat "$RERUN_RECORD" 2>/dev/null || true)
  # Another spawn of this task, or a task that is gone, no longer counts.
  rerun_rows=$(printf '%s\n' "$rerun_rows" | awk -F '\t' -v id="$id" -v gen="$gen" -v st="$STATE" '
    NF >= 4 && !($1 == id && $2 != gen) && (system("[ -f \"" st "/" $1 ".meta\" ]") == 0)')
  if printf '%s\n' "$rerun_rows" | awk -F '\t' -v id="$id" -v gen="$gen" -v r="$run_id" \
    '$1 == id && $2 == gen && $3 == r { f = 1 } END { exit !f }'; then
    return 0
  fi
  n=$(printf '%s\n' "$rerun_rows" | awk -F '\t' -v id="$id" -v gen="$gen" '$1 == id && $2 == gen && $4 == "rerun" { c++ } END { print c + 0 }')
  if [ "$n" -ge "$RERUN_CAP" ]; then
    rerun_rows="${rerun_rows:+$rerun_rows
}$id	$gen	$run_id	capped"
    publish_record "$RERUN_RECORD" "$rerun_rows"$'\n' || return 0
    printf '%s run %s failed with the daemon shutting down; %s automatic reruns already used this spawn, rerun it by hand\n' "$id" "$run_id" "$n"
    return 0
  fi
  budget_left=$((BUDGET_SECS - SECONDS))
  [ "$budget_left" -gt 0 ] || return 0
  [ "$budget_left" -le "$READ_SECS" ] || budget_left=$READ_SECS
  rerun_rows="${rerun_rows:+$rerun_rows
}$id	$gen	$run_id	rerun"
  publish_record "$RERUN_RECORD" "$rerun_rows"$'\n' || return 0
  fm_nm_run_bounded "$wt" "$budget_left" rerun >/dev/null 2>&1
  rc=$?
  if [ "$rc" = 0 ] || [ "$rc" = 124 ]; then
    printf '%s run %s failed with the daemon shutting down; reran it (rerun %s of %s this spawn)\n' "$id" "$run_id" "$((n + 1))" "$RERUN_CAP"
  else
    printf '%s run %s failed with the daemon shutting down; the rerun command failed (exit %s) and was not retried\n' "$id" "$run_id" "$rc"
  fi
}

mins() { printf '%s' $(( ($1 + 59) / 60 )); }

cmd_sweep() {
  local now meta id wt branch out run_id cond key first seen notified age
  local new_record="" lines="" keep="" parked_age have_started s prev
  [ -d "$STATE" ] && [ ! -L "$STATE" ] || return 0
  command -v no-mistakes >/dev/null 2>&1 || return 0
  now=$(now_epoch)
  prev=$(cat "$RECORD" 2>/dev/null || true)

  for meta in "$STATE"/*.meta; do
    [ -f "$meta" ] || continue
    id=$(basename "$meta" .meta)
    fm_pr_task_id_valid "$id" || continue
    [ "$(fm_meta_get "$meta" kind)" = ship ] || continue
    [ "$(fm_meta_get "$meta" mode)" = no-mistakes ] || continue
    [ -z "$(fm_meta_get "$meta" remote_host)" ] || continue
    branch=$(fm_meta_get "$meta" branch)
    wt=$(fm_meta_get "$meta" worktree)
    [ -n "$branch" ] && [ -d "$wt" ] || continue
    # Out of read budget: leave this task's rows as they were.
    if [ "$SECONDS" -ge "$BUDGET_SECS" ]; then
      keep="$keep $id "
      continue
    fi
    out=$(fm_nm_run "$wt" "$READ_SECS" axi status)
    run_id=$(fm_nm_strip_quotes "$(fm_nm_field "$out" id)")
    if [ -z "$out" ] || [ -z "$run_id" ] \
      || [ "$(fm_nm_strip_quotes "$(fm_nm_field "$out" branch)")" != "$branch" ]; then
      # Unreadable, or not this branch's run: keep what we knew, say nothing.
      keep="$keep $id "
      continue
    fi
    if [ "$(fm_nm_strip_quotes "$(fm_nm_field "$out" status)")" = failed ] \
      && [ "$(fm_nm_strip_quotes "$(fm_nm_field "$out" error)")" = "daemon shutting down" ]; then
      s=$(rerun_after_daemon_stop "$id" "$wt" "$run_id" "$(fm_meta_get "$meta" spawn_gen)")
      [ -z "$s" ] || lines="${lines:+$lines; }$s"
      continue
    fi
    cond=
    if fm_nm_run_is_active "$out"; then
      if fm_nm_run_is_parked "$out"; then
        cond="gate:$(gate_name "$out")"
      elif [ "$(fm_nm_strip_quotes "$(fm_nm_field "$out" status)")" = pending ]; then
        have_started=0
        while IFS= read -r s; do
          case "$s" in ''|pending) ;; *) have_started=1 ;; esac
        done < <(fm_nm_table_column "$out" steps status)
        if [ "$have_started" = 0 ]; then
          if slots_full "$wt"; then cond=; else cond=pending; fi
        fi
      fi
    fi
    [ -n "$cond" ] || continue
    key="$id	$run_id	$cond"
    seen=$(printf '%s\n' "$prev" | awk -F '\t' -v k="$key" '($1 "\t" $2 "\t" $3) == k { print $4 "\t" $5; exit }')
    if [ -n "$seen" ]; then first=${seen%%$'\t'*}; notified=${seen#*$'\t'}; else first=$now; notified=0; fi
    age=$((now - first))
    case "$cond" in
      gate:*)
        parked_age=$(parked_secs "$out")
        [ "$parked_age" -le "$age" ] || age=$parked_age
        if [ "$notified" = 0 ] && [ "$age" -ge "$GATE_SECS" ]; then
          lines="${lines:+$lines; }$id run $run_id parked at ${cond#gate:} for $(mins "$age")m with no answer, $(gate_owner "$out" "$id")"
          notified=1
        fi ;;
      pending)
        if [ "$notified" = 0 ] && [ "$age" -ge "$PENDING_SECS" ]; then
          lines="${lines:+$lines; }$id run $run_id pending with no step started for $(mins "$age")m while $SLOT_NOTE; inspect it, nothing was cancelled or restarted"
          notified=1
        fi ;;
    esac
    new_record="${new_record}${key}	${first}	${notified}"$'\n'
  done

  # Rows of tasks this sweep could not read stay as they were; any other row
  # belongs to a run that moved on or a task that is gone.
  while IFS=$'\t' read -r id run_id cond first notified; do
    [ -n "$id" ] || continue
    case "$keep" in *" $id "*) ;; *) continue ;; esac
    new_record="${new_record}${id}	${run_id}	${cond}	${first}	${notified}"$'\n'
  done <<< "$prev"

  [ -z "$lines" ] || printf '%s\n' "$lines"
  if [ "${new_record%$'\n'}" != "$prev" ]; then
    local tmp
    tmp=$(umask 077; mktemp "$STATE/.nm-stall-check.XXXXXX" 2>/dev/null) || return 0
    if printf '%s' "$new_record" > "$tmp" && mv -f -- "$tmp" "$RECORD"; then :; else rm -f -- "$tmp"; fi
  fi
  return 0
}

case "${1:-}" in
  sweep) [ "$#" -eq 1 ] || { usage >&2; exit 2; }; cmd_sweep ;;
  -h|--help|help) usage ;;
  *) usage >&2; exit 2 ;;
esac
