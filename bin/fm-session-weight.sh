#!/usr/bin/env bash
# fm-session-weight.sh - list long-lived or retired-model claude/codex sessions, without a model turn.
#
# Usage: fm-session-weight.sh [--ps FILE] [--proc-root DIR] [--db PATH] [--now EPOCH]
#                             [--min-age-hours N] [--retired REGEX] [--window-hours N]
#                             [--note-dir DIR] [--summary] [--homes-root DIR]
#
# Reads the process table (`ps -eo pid=,etimes=,args=`, or FILE in the same format) and keeps each
# process whose command is `claude` or `codex`, except the long-running `codex app-server` daemons
# (app-server as codex's first non-option argument), which are not agent sessions. A session is flagged when it is older than
# --min-age-hours (default 24) or its --model flag matches --retired (default
# $FM_SESSION_WEIGHT_RETIRED, else config/session-weight-retired in the home, else claude-opus-4).
# Some sessions are meant to run for days, so they are skipped for age alone and still flagged when
# their model matches --retired: a home's own supervising session (the pid holding that home's session
# lock, bin/fm-lock.sh, read through fm_session_lock_inspect), a recorded task's agent (the pane named by
# a backend=herdr session:workspace:pane window= in state/<id>.meta, resolved with Herdr's `pane
# process-info`), and any pane in a Herdr workspace labelled "Lee steps" or "Terminal". A pane covers its
# shell, its foreground processes and every descendant of its shell (read from --proc-root).
# Homes are every one under --homes-root (default $HOME/fm-homes), $FM_HOME when set, and each such
# home's local parent home (the main home, from .fm-secondmate-parent).
# One line per flagged session names process id, home (an fm-homes path in its --add-dir or working
# directory, else the last two directory components), age and model flag, then the account-level
# context of recent requests for that model.
#
# LIMIT, stated in every line: the usage database (CPA_USAGE_DB, default
# ~/.local/share/cpa-usage/usage.db, opened read-only; cpa-usage-axi has no per-request command, so
# its database is read directly) holds account logins and models but no session key. A session's
# context is therefore inferred from the model's recent request sizes (input + cache read + cache
# write over the last --window-hours, default 6), never measured per session. No per-session source
# other than a transcript exists, and transcripts are never read.
#
# Only the pid, age, --model value and home path are printed; the rest of a command line and the
# process environment are never read or printed. It never kills, signals or restarts anything.
#
# --note-dir DIR writes DIR/<UTC day>.txt once per day when something is flagged. With --summary the
# output is then one wake line (key session-weight-<day>) printed only on the run that wrote the note.
# --proc-root DIR replaces /proc for the working-directory and parent-process lookups (tests).
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

PS_FILE="${FM_SESSION_WEIGHT_PS:-}" PROC_ROOT=/proc DB="${CPA_USAGE_DB:-$HOME/.local/share/cpa-usage/usage.db}" NOW=""
MIN_AGE=24 WINDOW=6 NOTE_DIR="" SUMMARY=0 RETIRED="" HOMES_ROOT="$HOME/fm-homes"
while [ $# -gt 0 ]; do
  case "$1" in
    --ps) PS_FILE=${2:-}; shift 2 ;;
    --proc-root) PROC_ROOT=${2:-}; shift 2 ;;
    --db) DB=${2:-}; shift 2 ;;
    --now) NOW=${2:-}; shift 2 ;;
    --min-age-hours) MIN_AGE=${2:-}; shift 2 ;;
    --window-hours) WINDOW=${2:-}; shift 2 ;;
    --retired) RETIRED=${2:-}; shift 2 ;;
    --note-dir) NOTE_DIR=${2:-}; shift 2 ;;
    --summary) SUMMARY=1; shift ;;
    --homes-root) HOMES_ROOT=${2:-}; shift 2 ;;
    -h|--help) sed -n '2,/^set -u/p' "$0" | sed '$d'; exit 0 ;;
    *) printf 'fm-session-weight: unknown argument %s\n' "$1" >&2; exit 2 ;;
  esac
done
[[ "$MIN_AGE" =~ ^[0-9]+$ && "$WINDOW" =~ ^[0-9]+$ ]] || { printf 'fm-session-weight: hours must be whole numbers\n' >&2; exit 2; }
[ -n "$NOW" ] || NOW=$(date +%s)
HERDR_TIMEOUT=${FM_SESSION_WEIGHT_HERDR_TIMEOUT:-10}
[[ "$HERDR_TIMEOUT" =~ ^[1-9][0-9]*$ ]] || { printf 'fm-session-weight: FM_SESSION_WEIGHT_HERDR_TIMEOUT must be a positive whole number\n' >&2; exit 2; }
HERDR_DEADLINE=$((SECONDS + HERDR_TIMEOUT))
if [ -z "$RETIRED" ]; then
  RETIRED=${FM_SESSION_WEIGHT_RETIRED:-}
  [ -n "$RETIRED" ] || RETIRED=$(grep -Ev '^[[:space:]]*(#|$)' "${FM_HOME:-/nonexistent}/config/session-weight-retired" 2>/dev/null | head -n 1)
  [ -n "$RETIRED" ] || RETIRED='claude-opus-4'
fi

# Pids that are expected to run for days, so they are never flagged for age alone: the sessions
# holding a firstmate home's lock, the agent in each home's recorded task window (window= in
# state/<id>.meta) and everything in a named workspace (Lee steps, Terminal). A pane's pids come from
# Herdr's own `pane process-info` through fm_backend_herdr_cli; an unreachable Herdr protects nothing.
# Every running Herdr session is scanned (herdr session list), not only those a task meta names. All Herdr calls
# together share one deadline of FM_SESSION_WEIGHT_HERDR_TIMEOUT seconds (default 10, under fm-office's 20s bound
# on the whole check); a call that would start after it is skipped, and a timeout counts as unreachable.
# shellcheck source=bin/fm-timeout-lib.sh
. "$SCRIPT_DIR/fm-timeout-lib.sh"
# shellcheck source=bin/fm-session-lock-lib.sh
. "$SCRIPT_DIR/fm-session-lock-lib.sh"
# shellcheck source=bin/fm-secondmate-parent-lib.sh
. "$SCRIPT_DIR/fm-secondmate-parent-lib.sh"
homes=() seen=" "
for home in "$HOMES_ROOT"/*/ "${FM_HOME:-}"; do
  home=${home%/}
  [ -n "$home" ] || continue
  cands=("$home")
  if fm_secondmate_parent_record_parse "$home/.fm-secondmate-parent" 2>/dev/null \
     && [ "$FM_SECONDMATE_PARENT_ROUTE" = local ] && [ -n "$FM_SECONDMATE_PARENT_HOME" ]; then
    cands+=("$FM_SECONDMATE_PARENT_HOME")
  fi
  for h in "${cands[@]}"; do
    case "$seen" in *" $h "*) continue ;; esac
    seen="$seen$h "
    homes+=("$h")
  done
done

holders=""
for h in ${homes[@]+"${homes[@]}"}; do
  fm_session_lock_inspect "$h/state" 2>/dev/null || continue
  [ "$FM_LOCK_INSPECT_STATE" = held ] && holders="$holders,$FM_LOCK_INSPECT_PID"
done

# pane_pids <session> <pane-id>: the pane's shell pid (prefixed r, a root whose every descendant is
# skipped) and its foreground group and foreground process pids.
herdr_timed() {  # <command> [args...]: run within what is left of the shared Herdr deadline
  local left=$((HERDR_DEADLINE - SECONDS))
  [ "$left" -gt 0 ] || return 124
  fm_run_timed "$left" "$@"
}
herdr_cli() {  # <session> <herdr-subcommand-and-args...>: fm_backend_herdr_cli within the shared Herdr deadline
  # shellcheck disable=SC2016 # the script text is for the child shell
  herdr_timed bash -c '. "$1/fm-backend.sh" && fm_backend_source herdr && shift && fm_backend_herdr_cli "$@"' _ "$SCRIPT_DIR" "$@"
}
pane_pids() {
  herdr_cli "$1" pane process-info --pane "$2" 2>/dev/null \
    | jq -r '.result.process_info | ((.shell_pid | select(type == "number") | "r\(.)"),
        ([.foreground_process_group_id, (.foreground_processes[]?.pid)] | .[] | select(type == "number") | tostring))' 2>/dev/null
}
roots=""
add_pane() {  # <session> <pane-id>
  local pid
  for pid in $(pane_pids "$1" "$2"); do
    case "$pid" in r*) roots="$roots,${pid#r}" ;; *) holders="$holders,$pid" ;; esac
  done
}
# shellcheck source=bin/fm-backend.sh
if command -v herdr >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 && . "$SCRIPT_DIR/fm-backend.sh" && fm_backend_source herdr; then
  sessions=" default "
  # Every running Herdr session, so a "Lee steps" or "Terminal" workspace is found even when no task meta names its session.
  for sess in $(herdr_timed herdr session list --json 2>/dev/null | jq -r '.sessions[]? | select(.running == true) | .name' 2>/dev/null); do
    case "$sessions" in *" $sess "*) ;; *) sessions="$sessions$sess " ;; esac
  done
  for h in ${homes[@]+"${homes[@]}"}; do
    for meta in "$h"/state/*.meta; do
      [ -f "$meta" ] || continue
      grep -qx 'backend=herdr' "$meta" 2>/dev/null || continue
      win=$(grep '^window=' "$meta" 2>/dev/null | tail -n 1 | cut -d= -f2-)
      case "$win" in *:*:*) ;; *) continue ;; esac
      fm_backend_herdr_parse_target "$win" || continue
      case "$sessions" in *" $FM_BACKEND_HERDR_SESSION "*) ;; *) sessions="$sessions$FM_BACKEND_HERDR_SESSION " ;; esac
      add_pane "$FM_BACKEND_HERDR_SESSION" "$FM_BACKEND_HERDR_PANE"
    done
  done
  for sess in $sessions; do
    wss=$(herdr_cli "$sess" workspace list 2>/dev/null \
      | jq -r '.result.workspaces[]? | select(.label | test("^(Lee steps|Terminal)$")) | .workspace_id' 2>/dev/null)
    [ -n "$wss" ] || continue
    panes=$(herdr_cli "$sess" pane list 2>/dev/null \
      | jq -r --arg ws "$wss" '.result.panes[]? | select(.workspace_id as $w | ($ws | split("\n") | index($w))) | .pane_id' 2>/dev/null)
    for pane in $panes; do add_pane "$sess" "$pane"; done
  done
fi

if [ -n "$PS_FILE" ]; then table=$(cat "$PS_FILE" 2>/dev/null) || exit 0
else table=$(ps -eo pid=,etimes=,args= 2>/dev/null) || exit 0; fi

printf '%s\n' "$table" | python3 -I -c '
import os, re, sqlite3, sys, datetime
proc_root, db, now, min_age, window, retired, note_dir, summary, holders, roots = sys.argv[1:11]
holders, roots = set(holders.split(",")) - {""}, set(roots.split(",")) - {""}

def ppid(pid):
    try:
        with open(os.path.join(proc_root, pid, "stat")) as f:
            return f.read().rsplit(")", 1)[1].split()[1]
    except (OSError, IndexError):
        return None

def exempt(pid):
    if pid in holders:
        return True
    seen = set()
    while pid and pid not in seen and pid not in ("0", "1"):
        if pid in roots:
            return True
        seen.add(pid)
        pid = ppid(pid)
    return False
now, min_age, window, summary = int(now), int(min_age), int(window), summary == "1"
retired_re = re.compile(retired)
rows = []
for line in sys.stdin:
    m = re.match(r"\s*(\d+)\s+(\d+)\s+(\S+)(.*)$", line.rstrip("\n"))
    if not m:
        continue
    pid, age, exe, rest = m.group(1), int(m.group(2)), m.group(3), m.group(4)
    if os.path.basename(exe) not in ("claude", "codex"):
        continue
    if os.path.basename(exe) == "codex" and re.match(r"(?:\s+(?:-c|--config)\s+\S+|\s+-\S+)*\s+app-server(?:\s|$)", rest):
        continue
    mm = re.search(r"(?:^|\s)--model(?:=|\s+)([A-Za-z0-9._:-]+)", rest)
    model = mm.group(1) if mm else "default"
    home = None
    for cand in re.findall(r"--add-dir\s+(\S+)", rest) + [None]:
        if cand is None:
            try:
                cand = os.readlink(os.path.join(proc_root, pid, "cwd"))
            except OSError:
                break
        fm = re.search(r"/fm-homes/([^/]+)", cand)
        if fm:
            home = "home=" + fm.group(1)
            break
        if home is None and cand.startswith("/") and "/state/" not in cand:
            home = "cwd=" + "/".join(cand.rstrip("/").split("/")[-2:])
    if home is None:
        home = "home=unknown"
    rows.append((pid, age, os.path.basename(exe), model, home))

ctx = {}
if os.path.exists(db):
    try:
        con = sqlite3.connect("file:%s?mode=ro" % db, uri=True, timeout=5)
        for model in {r[3] for r in rows if r[3] != "default"}:
            vals = sorted(r[0] for r in con.execute(
                "select input+cache_read+cache_write from usage where failed=0 and model like ? and ts>?",
                (model + "%", now - window * 3600)))
            if vals:
                ctx[model] = (len(vals), vals[len(vals) // 2], vals[min(len(vals) - 1, int(len(vals) * 0.9))])
    except sqlite3.Error:
        pass

def k(v):
    return "%dK" % round(v / 1000)

out = []
for pid, age, exe, model, home in rows:
    old = age > min_age * 3600 and not exempt(pid)
    ret = model != "default" and bool(retired_re.search(model))
    if not (old or ret):
        continue
    why = ",".join(w for w, f in (("age>%dh" % min_age, old), ("retired-model", ret)) if f)
    c = ctx.get(model)
    cs = ("account recent %s requests (last %dh, n=%d): median %s, p90 %s" % (model, window, c[0], k(c[1]), k(c[2]))
          if c else "account recent context: no data for model %s" % model)
    out.append("session-weight: pid=%s %s %s age=%.1fh model=%s [%s]; %s; per-session context is inferred from account-level requests, not measured"
               % (pid, exe, home, age / 3600, model, why, cs))

if not out:
    sys.exit(0)
if not note_dir:
    print("\n".join(out))
    sys.exit(0)
day = datetime.datetime.fromtimestamp(now, datetime.timezone.utc).strftime("%Y-%m-%d")
path = os.path.join(note_dir, day + ".txt")
if os.path.exists(path):
    sys.exit(0)
os.makedirs(note_dir, exist_ok=True)
with open(path, "w") as f:
    f.write("\n".join(out) + "\n")
if summary:
    pids = ",".join(l.split("pid=")[1].split()[0] for l in out)
    print("session-weight %s [key=session-weight-%s]: %d session(s) older than %dh or on a retired model (pids %s); context is inferred from account-level requests, not measured; detail in %s; this check only reports and never stops a session"
          % (day, day, len(out), min_age, pids, path))
else:
    print("\n".join(out))
' "$PROC_ROOT" "$DB" "$NOW" "$MIN_AGE" "$WINDOW" "$RETIRED" "$NOTE_DIR" "$SUMMARY" "$holders" "$roots"
