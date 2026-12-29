#!/usr/bin/env bash
# fm-gate-grant.sh - a scoped, recorded grant of the project gate-edit
# permission (ALLOW_GATE_EDIT for named protected files) to one task's worker.
#
# A worker cannot set the permission itself: the guard refuses the edit, the
# worker's .claude/settings.local.json is gate-protected, a relaunch rewrites
# that file, and a pane environment does not survive a relaunch. The grant lives
# in firstmate's own task state instead, and the launch path (bin/fm-spawn.sh,
# which bin/fm-control.sh relaunch also runs) carries it into the worker's
# environment, so a human never types the variable into the worker's pane.
#
# Usage:
#   fm-gate-grant.sh grant <task> --files <f1,f2,...> --pr <url|none> \
#       --kind tighten|speed|signoff --decision-file <path|-> [--head <sha>]
#       (--head is required with a URL --pr)
#   fm-gate-grant.sh revoke <task> [--pr <url> | --registered <url>] [--reason <why>]
#   fm-gate-grant.sh show <task>
#   fm-gate-grant.sh env <task>      (the launch path's one call; see below)
#
# `grant` records the grant for a ship or scout task that has a task record. The
# files are comma-separated repo-relative paths, the exact form the project
# hook's ALLOW_GATE_EDIT_FILES reads; each must be a plain relative path with no
# `..`, glob, space, quote or other shell syntax. --pr names the pull request
# the edit belongs to, or `none` before one exists. --kind says who decided:
# `tighten` is firstmate's own grant for an edit that only adds or tightens a
# check, and its decision file is firstmate's statement naming the files and the
# PR; `speed` is firstmate's own grant for an SDLC speed fix to CI or gate
# tooling that keeps every check's coverage, and its decision file names the
# files, the PR and the coverage-kept basis; `signoff` is the captain's sign-off for an edit that loosens, skips or
# deletes a check, and its decision file is his quoted words with where and when
# (the fleet rules, sections 3 and 9, own who may grant; this script enforces
# only that a decision was recorded). An empty or missing decision refuses the
# grant. --head records the PR's head commit as a full 40-digit lowercase hex
# SHA; it is required when --pr is a URL and optional with `--pr none`.
#
# A task may hold several grants at once, one per PR, so one landing task can
# carry the gate-file PRs of a whole pile. Each grant has its own record, files,
# PR, head, kind and decision text. The rules that keep them apart: a second
# grant for a PR that already has one refuses (revoke it first, so a grant is
# never widened silently); a `--pr none` grant is the single-grant form, so it
# refuses when the task holds any grant and any later grant refuses while it is
# held; and a new grant whose files overlap any live grant's files refuses,
# naming the overlapping files and the other PR. Overlapping gate-file PRs
# therefore go in separate piles, so a conflict resolution in a shared gate file
# cannot pass under the wrong sign-off. The fresh-reviewer `pc-gate-signoff`
# marker is checked by the project's hook per PR and per head, which is why each
# grant names both; this script does not read it.
#
# `grant` also refuses, and logs the refusal, when its caller is a task worker:
# FM_TASK_INBOX names an inbox in this home's state (every launch exports it;
# a secondmate home's own firstmate holds its parent's inbox and may grant), or
# the working directory is
# inside a task worktree that a state/*.meta record names. This stops an
# accidental or casual self-grant; a full-access worker that forges local
# records stays outside this safeguard, as elsewhere in firstmate.
#
# The first grant is the record state/<task>.gate-grant (key=value lines) beside
# state/<task>.gate-grant.decision (the decision text); further grants are the
# same pair in state/<task>.gate-grant.d/<key>.rec and <key>.decision. Every grant, carry,
# refused carry and revoke is appended to data/<task>/gate-grant.log, which
# keeps the decision text and outlives the task record.
#
# `env` prints the shell prefix the launch command starts with: for live grants
# `export ALLOW_GATE_EDIT=1; export ALLOW_GATE_EDIT_FILES='<files>'; ` with the
# union of every live grant's files, one carry line per grant (logged as
# a carry, and its file list, with the worktree's merge base with the task's
# base branch, appended to state/<task>.gate-grant.carried). For a task that never
# held a grant it prints nothing, so its launch is unchanged. For a task whose
# grant was carried and has since been revoked it prints `unset ALLOW_GATE_EDIT
# ALLOW_GATE_EDIT_FILES; `, so a pane shell that kept the earlier export cannot
# hand it to a launch that no longer holds the grant. A record that cannot be
# validated, any one of several, prints the unset prefix, logs the refusal and
# exits 1: the variable is never set from a record that is not whole.
#
# Every edit under the grant is logged: revoke lists the commits that touched
# the granted files since the merge base the first carry recorded (else the
# task's base branch or the default branch), so the list survives the work
# landing on that branch; committed edits only, and best effort when the task's
# worktree is already gone, as `edits` lines.
#
# `revoke <task> --pr <url>` removes that PR's grant only; `revoke <task>` removes
# every grant. `revoke <task> --registered <url>` is the PR-registration form: it
# removes the grant that names <url> and any `--pr none` grant (made before a PR
# existed), and leaves grants that name other PRs, so registering a landing
# task's own PR cannot strip a grant for another PR in its pile.
#
# The grants end in two places. bin/fm-pr-check.sh revokes with --registered when
# the task's PR is registered, and bin/fm-teardown.sh revokes all at cleanup,
# before the task's branch and worktree are retired; `revoke` is idempotent and
# logs only when it removes something. `--cleanup` (the teardown path) also lists the edits from
# the carried marker when no record is left, and keeps the marker, which
# teardown removes only once nothing can refuse, so a refused teardown's retry
# lists them again. A grant's record is removed when its PR is registered, and
# every later launch, a relaunch included, no longer carries that grant's files
# (grants for other PRs stay). A revoke cannot reach into
# an agent that is already running: it keeps the environment it was launched
# with (the same PR, the same named files) until its next relaunch or its
# cleanup, and revoke says so on stderr, except at cleanup. So the cleanup
# revoke lists the edits again from the carried marker's file list when no
# record is left, which covers edits made after the PR registered.
#
# Delivery to a running worker is a relaunch: grant, then
# `bin/fm-control.sh <task> relaunch`, which rebuilds the launch through
# bin/fm-spawn.sh and so picks the grant up.
set -eu

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"
# shellcheck source=bin/fm-pr-lib.sh
. "$SCRIPT_DIR/fm-pr-lib.sh"
# shellcheck source=bin/fm-gate-files-lib.sh
. "$SCRIPT_DIR/fm-gate-files-lib.sh"

UNSET_PREFIX='unset ALLOW_GATE_EDIT ALLOW_GATE_EDIT_FILES; '
MAX_DECISION_BYTES=8192

die() { echo "fm-gate-grant: $*" >&2; exit 1; }
usage() {
  echo "usage: fm-gate-grant.sh grant <task> --files <f1,f2,...> --pr <url|none> --kind tighten|speed|signoff --decision-file <path|-> [--head <sha>]" >&2
  echo "       fm-gate-grant.sh revoke <task> [--pr <url> | --registered <url>] [--reason <why>] | show <task> | env <task>" >&2
  exit 2
}

paths_for() { # <task>: set PRIMARY, PRIMARY_DEC, GRANTS_DIR, CARRIED and LOG
  PRIMARY="$STATE/$1.gate-grant"
  PRIMARY_DEC="$STATE/$1.gate-grant.decision"
  GRANTS_DIR="$STATE/$1.gate-grant.d"
  CARRIED="$STATE/$1.gate-grant.carried"
  LOG="$DATA/$1/gate-grant.log"
  RECORD=$PRIMARY
  DECISION=$PRIMARY_DEC
}

use_record() { # <record path>: make it the current record (RECORD and DECISION)
  RECORD=$1
  if [ "$1" = "$PRIMARY" ]; then DECISION=$PRIMARY_DEC; else DECISION="${1%.rec}.decision"; fi
}

list_records() { # every record path of the task, the first-grant slot first
  local r
  if [ -e "$PRIMARY" ] || [ -L "$PRIMARY" ]; then printf '%s\n' "$PRIMARY"; fi
  for r in "$GRANTS_DIR"/*.rec; do
    if [ -e "$r" ] || [ -L "$r" ]; then printf '%s\n' "$r"; fi
  done
}

pr_key() { # <pr url>: a short file-name-safe key
  printf '%s' "$1" | { sha256sum 2>/dev/null || shasum -a 256; } | cut -c1-16
}

overlap_of() { # <comma list> <comma list>: the paths in both, as one comma list
  comm -12 <(printf '%s\n' "$1" | tr ',' '\n' | sort -u) <(printf '%s\n' "$2" | tr ',' '\n' | sort -u) | paste -sd, - || true
}

log_line() { # <event> <detail...>: one timestamped line in the task's log
  local event=$1
  shift
  mkdir -p "$(dirname "$LOG")" || return 1
  printf '%s %s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$event" "$*" >> "$LOG"
}

union_files() { # <comma list>...: one comma list of every distinct path
  printf '%s\n' "$@" | tr ',' '\n' | grep -v '^$' | sort -u | paste -sd, - || true
}

carried_get() { # <key>: every value the carried marker recorded, oldest first
  [ -f "$CARRIED" ] && [ ! -L "$CARRIED" ] || return 0
  grep "^$1=" "$CARRIED" 2>/dev/null | cut -d= -f2- || true
}

task_worktree() { # <task>
  grep '^worktree=' "$STATE/$1.meta" 2>/dev/null | tail -1 | cut -d= -f2- || true
}

base_ref() { # <task> <worktree>: the task's base branch, else the default branch
  local b bb
  bb=$(grep '^base_branch=' "$STATE/$1.meta" 2>/dev/null | tail -1 | cut -d= -f2- || true)
  for b in ${bb:+refs/remotes/origin/$bb refs/heads/$bb} refs/remotes/origin/HEAD refs/remotes/origin/main \
      refs/remotes/origin/master refs/heads/main refs/heads/master; do
    if git -C "$2" rev-parse --verify -q "$b" >/dev/null 2>&1; then printf '%s\n' "$b"; return 0; fi
  done
}

record_get() { # <key>
  grep "^$1=" "$RECORD" 2>/dev/null | tail -1 | cut -d= -f2- || true
}

# Whole means: regular files that are not links, every field well formed, a
# non-empty decision, and a file list that is still a list of plain paths.
record_valid() { # sets G_KIND G_FILES G_PR G_HEAD on success
  [ -f "$RECORD" ] && [ ! -L "$RECORD" ] && [ -f "$DECISION" ] && [ ! -L "$DECISION" ] || return 1
  [ "$(record_get version)" = 1 ] || return 1
  G_KIND=$(record_get kind)
  G_FILES=$(record_get files)
  G_PR=$(record_get pr)
  G_HEAD=$(record_get head)
  case "$G_HEAD" in *[!0-9a-f]*) return 1 ;; esac
  [ -z "$G_HEAD" ] || [ "${#G_HEAD}" -eq 40 ] || return 1
  case "$G_KIND" in tighten | speed | signoff) ;; *) return 1 ;; esac
  fm_gate_files_valid "$G_FILES" || return 1
  case "$G_PR" in none | https://*[!\ ]*) ;; *) return 1 ;; esac
  [ "$G_PR" = none ] || [ -n "$G_HEAD" ] || return 1
  [ -n "$(tr -d '[:space:]' < "$DECISION")" ] || return 1
  [ "$(record_get decision_sha256)" = "$(sha256_of "$DECISION")" ] || return 1
}

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1
  else shasum -a 256 "$1" | cut -d' ' -f1; fi
}

# A task worker never grants: FM_TASK_INBOX marks every launched worker, and a
# working directory inside a recorded task worktree marks one that dropped it.
refuse_worker_caller() { # <task>
  local why='' here m wt
  local inbox_dir state_dir
  state_dir=$(cd "$STATE" 2>/dev/null && pwd -P) || state_dir=$STATE
  inbox_dir=
  [ -z "${FM_TASK_INBOX:-}" ] || inbox_dir=$(cd "$(dirname "$FM_TASK_INBOX")" 2>/dev/null && pwd -P) || inbox_dir=$(dirname "$FM_TASK_INBOX")
  if [ -n "$inbox_dir" ] && [ "$inbox_dir" = "$state_dir" ]; then
    why="the caller is a task worker of this home (FM_TASK_INBOX is set)"
  else
    here=$(pwd -P 2>/dev/null) || here=$PWD
    for m in "$STATE"/*.meta; do
      [ -f "$m" ] || continue
      wt=$(grep '^worktree=' "$m" 2>/dev/null | tail -1 | cut -d= -f2- || true)
      [ -n "$wt" ] && [ -d "$wt" ] || continue
      wt=$(cd "$wt" 2>/dev/null && pwd -P) || continue
      case "$here/" in "$wt"/*) why="the caller runs inside task worktree $wt"; break ;; esac
    done
  fi
  [ -n "$why" ] || return 0
  log_line grant-refused "$why; a worker cannot grant itself the gate edit" 2>/dev/null || true
  die "refusing the grant for $1: $why; firstmate grants from its own home"
}

cmd_grant() {
  local id=$1 files='' pr='' kind='' dfile='' head='' tmp_dec tmp_rec meta task_kind rec dec r ov n=0
  shift
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --files) [ "$#" -ge 2 ] || usage; files=$2; shift 2 ;;
      --pr) [ "$#" -ge 2 ] || usage; pr=$2; shift 2 ;;
      --kind) [ "$#" -ge 2 ] || usage; kind=$2; shift 2 ;;
      --decision-file) [ "$#" -ge 2 ] || usage; dfile=$2; shift 2 ;;
      --head) [ "$#" -ge 2 ] || usage; head=$2; shift 2 ;;
      *) usage ;;
    esac
  done
  paths_for "$id"
  meta="$STATE/$id.meta"
  [ -f "$meta" ] && [ ! -L "$meta" ] || die "task $id has no task record; a grant needs a live task"
  refuse_worker_caller "$id"
  task_kind=$(grep '^kind=' "$meta" | tail -1 | cut -d= -f2- || true)
  case "${task_kind:-ship}" in ship | scout) ;; *) die "task $id is a ${task_kind}, not a ship or scout worker" ;; esac
  # Codex runs commands with shell_environment_policy inherit=core, so the grant's variables never reach them.
  if [ "$(grep '^harness=' "$meta" | tail -1 | cut -d= -f2- || true)" = codex ]; then
    log_line grant-refused "the task's harness is codex" 2>/dev/null || true
    echo "gate grants do not reach Codex commands (inherit=core); relaunch this task on claude" >&2
    exit 1
  fi
  case "$kind" in tighten | speed | signoff) ;; *) die "--kind must be tighten, speed or signoff" ;; esac
  fm_gate_files_valid "$files" || die "--files must be comma-separated plain repo-relative paths (letters, digits and ._/@+- only; no .., glob or space)"
  case "$pr" in none | https://*[!\ ]*) ;; *) die "--pr must be a full https:// pull request URL, or none" ;; esac
  [ -n "$dfile" ] || die "--decision-file is required: the grant records the decision it rests on"
  case "$head" in *[!0-9a-f]*) die "--head must be a full 40-digit lowercase hex commit SHA" ;; esac
  [ -z "$head" ] || [ "${#head}" -eq 40 ] || die "--head must be a full 40-digit lowercase hex commit SHA"
  [ "$pr" = none ] || [ -n "$head" ] || die "--head is required with a pull request URL: each grant names its PR's head commit"
  while IFS= read -r r; do
    [ -n "$r" ] || continue
    n=$((n + 1))
    use_record "$r"
    record_valid || die "task $id holds a gate grant that is not whole; revoke it first"
    [ "$pr" != none ] || die "task $id already holds a gate grant; --pr none is the single-grant form, so revoke first"
    [ "$G_PR" != none ] || die "task $id holds a --pr none gate grant; revoke it first"
    [ "$G_PR" != "$pr" ] || die "task $id already holds a gate grant for $pr; revoke it first"
    ov=$(overlap_of "$files" "$G_FILES")
    [ -z "$ov" ] || die "refusing the grant for $pr: its files overlap the grant for $G_PR on $ov; put overlapping gate-file PRs in separate piles"
  done < <(list_records)
  if [ ! -e "$PRIMARY_DEC" ] && [ ! -L "$PRIMARY_DEC" ] && [ ! -e "$PRIMARY" ] && [ ! -L "$PRIMARY" ]; then
    rec=$PRIMARY
    dec=$PRIMARY_DEC
  else
    [ "$pr" != none ] || die "task $id already holds a gate grant; --pr none is the single-grant form, so revoke first"
    mkdir -p "$GRANTS_DIR" || die "cannot create $GRANTS_DIR"
    rec="$GRANTS_DIR/$(pr_key "$pr").rec"
    dec="${rec%.rec}.decision"
  fi
  mkdir -p "$STATE" || die "cannot create $STATE"
  tmp_dec=$(mktemp "$STATE/.gate-grant-decision.XXXXXX") || die "cannot create a temporary file in $STATE"
  tmp_rec=$(mktemp "$STATE/.gate-grant.XXXXXX") || { rm -f -- "$tmp_dec"; die "cannot create a temporary file in $STATE"; }
  # A failure below must leave neither half of a grant behind.
  trap 'rm -f -- "$tmp_dec" "$tmp_rec"' EXIT
  if [ "$dfile" = - ]; then
    head -c $((MAX_DECISION_BYTES + 1)) > "$tmp_dec" || die "cannot read the decision from stdin"
  else
    [ -f "$dfile" ] || die "decision file $dfile does not exist"
    head -c $((MAX_DECISION_BYTES + 1)) "$dfile" > "$tmp_dec" || die "cannot read decision file $dfile"
  fi
  [ "$(wc -c < "$tmp_dec" | tr -d ' ')" -le "$MAX_DECISION_BYTES" ] || die "the decision is longer than $MAX_DECISION_BYTES bytes; record the words that matter"
  [ -n "$(tr -d '[:space:]' < "$tmp_dec")" ] || die "the decision is empty; a grant records who decided and why"
  chmod 0600 "$tmp_dec" "$tmp_rec"
  {
    echo "version=1"
    echo "kind=$kind"
    echo "files=$files"
    echo "pr=$pr"
    [ -z "$head" ] || echo "head=$head"
    echo "granted_at=$(date +%s)"
    echo "decision_sha256=$(sha256_of "$tmp_dec")"
  } > "$tmp_rec"
  mv -f -- "$tmp_dec" "$dec"
  mv -f -- "$tmp_rec" "$rec"
  trap - EXIT
  mkdir -p "$(dirname "$LOG")" || die "grant recorded but the log directory for $id could not be created"
  {
    printf '%s grant kind=%s files=%s pr=%s%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$kind" "$files" "$pr" "${head:+ head=$head}"
    sed 's/^/    decision| /' "$dec"
  } >> "$LOG" || die "grant recorded but its log $LOG could not be written"
  echo "gate grant recorded for $id: $kind, files $files, pr $pr${head:+, head $head}; it reaches the worker on its next launch (fm-control.sh $id relaunch)"
}

# Commits on the task's branch that touched the granted files: the edits made
# under the grant, as far as git can tell. Best effort; never fails a revoke.
log_edits() { # <task> <comma list>
  local id=$1 files=$2 wt base out
  local -a paths
  wt=$(task_worktree "$id")
  if [ -z "$wt" ] || ! git -C "$wt" rev-parse --git-dir >/dev/null 2>&1; then
    log_line edits "worktree unavailable; edits under the grant are not listed" || true
    return 0
  fi
  base=$(carried_get base | head -1)
  case "$base" in *[!0-9a-f]* | '') base= ;; esac
  [ -z "$base" ] || git -C "$wt" rev-parse --verify -q "$base^{commit}" >/dev/null 2>&1 || base=
  [ -n "$base" ] || base=$(base_ref "$id" "$wt")
  [ -n "$base" ] || { log_line edits "no default branch found; edits under the grant are not listed" || true; return 0; }
  IFS=, read -r -a paths <<< "$files"
  out=$(git -C "$wt" log --format='commit %h %s' --name-only "$base..HEAD" -- "${paths[@]}" 2>/dev/null) || out=
  if [ -z "$out" ]; then
    log_line edits "no commit touched the granted files" || true
  else
    log_line edits "commits that touched the granted files:" || true
    printf '%s\n' "$out" | sed 's/^/    edit| /' >> "$LOG" || true
  fi
}

cmd_revoke() {
  local id=$1 reason=revoked cleanup=0 only_pr='' registered='' r
  shift
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --reason) [ "$#" -ge 2 ] || usage; reason=$2; shift 2 ;;
      --cleanup) cleanup=1; shift ;;
      --pr) [ "$#" -ge 2 ] || usage; only_pr=$2; shift 2 ;;
      --registered) [ "$#" -ge 2 ] || usage; registered=$2; shift 2 ;;
      *) usage ;;
    esac
  done
  [ -z "$only_pr" ] || [ -z "$registered" ] || usage
  paths_for "$id"
  local detail carried removed=0 left=0 files_all=''
  local -a targets=()
  carried=$(union_files "$(carried_get files)")
  fm_gate_files_valid "$carried" || carried=
  reason=$(printf '%s' "$reason" | tr '\n' ' ')
  while IFS= read -r r; do
    [ -n "$r" ] || continue
    use_record "$r"
    if [ -n "$only_pr" ] || [ -n "$registered" ]; then
      # A record that cannot be read matches no PR; only revoke-all removes it.
      if [ -f "$r" ] && [ ! -L "$r" ]; then
        G_PR=$(record_get pr)
        if [ -n "$only_pr" ]; then
          [ "$G_PR" = "$only_pr" ] || { left=$((left + 1)); continue; }
        else
          [ "$G_PR" = "$registered" ] || [ "$G_PR" = none ] || { left=$((left + 1)); continue; }
        fi
      else
        left=$((left + 1))
        continue
      fi
    fi
    targets+=("$r")
  done < <(list_records)
  # A first-grant slot holding only a decision file is an orphan; revoke-all clears it.
  if [ -z "$only_pr" ] && [ -z "$registered" ] && { [ -e "$PRIMARY_DEC" ] || [ -L "$PRIMARY_DEC" ]; } \
    && [ ! -e "$PRIMARY" ] && [ ! -L "$PRIMARY" ]; then
    rm -f -- "$PRIMARY_DEC" || die "cannot remove the gate grant for $id"
    removed=1
  fi
  if [ "${#targets[@]}" -eq 0 ] && [ "$removed" = 0 ]; then
    if [ "$cleanup" = 1 ] && [ -n "$carried" ]; then
      log_edits "$id" "$carried"
      log_line carry-ended "files=$carried reason=$reason" \
        || echo "fm-gate-grant: could not append the end of the carry to $LOG" >&2
    fi
    if [ -n "$only_pr" ] && [ "$left" -gt 0 ]; then echo "no gate grant for $id names $only_pr"
    else echo "no gate grant for $id"; fi
    return 0
  fi
  for r in "${targets[@]}"; do
    use_record "$r"
    if [ -f "$r" ] && record_valid; then files_all=$(union_files "$files_all" "$G_FILES"); fi
  done
  if [ -n "$files_all" ]; then
    if [ "$cleanup" = 1 ]; then log_edits "$id" "$(union_files "$files_all" "$carried")"
    else log_edits "$id" "$files_all"; fi
  fi
  if [ "$cleanup" = 0 ] && [ -e "$CARRIED" ]; then
    echo "actionable: the worker of $id was launched with the gate-edit grant and keeps it until it is relaunched or cleaned up" >&2
  fi
  for r in "${targets[@]}"; do
    use_record "$r"
    detail="kind=$(record_get kind) files=$(record_get files) pr=$(record_get pr) reason=$reason"
    rm -f -- "$RECORD" "$DECISION" || die "cannot remove the gate grant for $id"
    log_line revoke "$detail" || echo "fm-gate-grant: the grant for $id is removed but its log $LOG could not be written" >&2
  done
  rmdir "$GRANTS_DIR" 2>/dev/null || true
  echo "gate grant revoked for $id"
}

cmd_show() {
  local id=$1 r bad=0 any=0
  paths_for "$id"
  while IFS= read -r r; do
    [ -n "$r" ] || continue
    any=1
    use_record "$r"
    if ! record_valid; then
      echo "gate grant for $id is present but not whole (it will not be carried)"
      bad=1
      continue
    fi
    echo "gate grant for $id: kind=$G_KIND files=$G_FILES pr=$G_PR${G_HEAD:+ head=$G_HEAD} granted_at=$(record_get granted_at)"
    sed 's/^/  decision| /' "$DECISION"
  done < <(list_records)
  [ "$any" = 1 ] || echo "no gate grant for $id"
  return "$bad"
}

cmd_env() {
  local id=$1 r any=0 all_files='' lines=''
  paths_for "$id"
  while IFS= read -r r; do
    [ -n "$r" ] || continue
    any=1
    use_record "$r"
    if ! record_valid; then
      printf '%s' "$UNSET_PREFIX"
      log_line carry-refused "the grant record is not whole; no gate-edit variable was set" 2>/dev/null || true
      echo "fm-gate-grant: the gate grant for $id is not whole; the launch carries no gate-edit variable" >&2
      return 1
    fi
    all_files=$(union_files "$all_files" "$G_FILES")
    lines="$lines$(printf 'kind=%s files=%s pr=%s%s' "$G_KIND" "$G_FILES" "$G_PR" "${G_HEAD:+ head=$G_HEAD}")"$'\n'
  done < <(list_records)
  if [ "$any" = 0 ]; then
    # Only a task that carried a grant has anything to drop from its pane shell.
    [ ! -e "$CARRIED" ] || printf '%s' "$UNSET_PREFIX"
    return 0
  fi
  # Quoting: the validated file lists hold only characters safe inside quotes.
  local wt ref base=
  wt=$(task_worktree "$id")
  if [ -n "$wt" ] && git -C "$wt" rev-parse --git-dir >/dev/null 2>&1; then
    ref=$(base_ref "$id" "$wt")
    [ -z "$ref" ] || base=$(git -C "$wt" merge-base HEAD "$ref" 2>/dev/null) || base=
  fi
  { printf 'files=%s\n' "$all_files"; [ -z "$base" ] || printf 'base=%s\n' "$base"; } >> "$CARRIED" || { echo "fm-gate-grant: cannot mark the carry for $id; the launch carries no gate-edit variable" >&2; return 1; }
  printf "export ALLOW_GATE_EDIT=1; export ALLOW_GATE_EDIT_FILES='%s'; " "$all_files"
  while IFS= read -r r; do
    [ -n "$r" ] || continue
    log_line carry "$r" 2>/dev/null || echo "fm-gate-grant: could not append the carry to $LOG" >&2
  done <<< "${lines%$'\n'}"
}

[ "$#" -ge 2 ] || usage
CMD=$1
TASK=$2
shift 2
fm_task_id_path_safe "$TASK" || die "invalid task id"
case "$CMD" in
  grant) cmd_grant "$TASK" "$@" ;;
  revoke) cmd_revoke "$TASK" "$@" ;;
  show) [ "$#" -eq 0 ] || usage; cmd_show "$TASK" ;;
  env) [ "$#" -eq 0 ] || usage; cmd_env "$TASK" ;;
  *) usage ;;
esac
