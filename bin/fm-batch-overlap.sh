#!/usr/bin/env bash
# fm-batch-overlap.sh - batch-overlap review before dispatch: is this code ship covered by a Fable 5.2 verdict on the
# overlap between the home's next queued items, and did every ship since the rule start get one?
#
# Usage:
#   fm-batch-overlap.sh check <task-id> [--kind <kind>] [--mode <mode>]
#   fm-batch-overlap.sh audit
#   fm-batch-overlap.sh --help
#
# Why: Lee, main chat, 2026-12-14T17:22:37Z (main corr d272ed498d5352b2): "From now on, look forward at the next 10 items
# in your queue. Have a Fable 5.2 advisor determine if the overlap between items in code/tests means we should work on
# multiple items as one." A promise nothing enforces is how a fix gets announced and never turned on, so bin/fm-spawn.sh runs
# `check` before a fresh code ship starts. This is the Navigator's home-local check (data/tools/pc-batch-overlap-check.sh and
# its hourly audit) lifted into shared tooling for every home.
#
# check: prints one line and exits 0 or 1.
#   "not applicable: ..."  exit 0  not a ship, or a ship in mode local-only (no PR, so no code to share between branches)
#   "covered: ..."         exit 0  the task's brief (<data>/<task>/brief.md) has a line "Batch-overlap: <reason>" (a combined
#                                  group from a named verdict, or a stated exemption such as a hotfix), or a verdict file
#                                  <data>/batch-overlap-*/verdict.json modified within the last 24 hours lists the task
#                                  A brief line from a finished incarnation does not count: with no task record and a
#                                  <data>/<task>/launch-brief.md at least as new as brief.md, the brief was already launched
#                                  (a backlog row that reuses a finished task id still holds the old brief; sdlc-review-1231b).
#   "refused: ..."         exit 1  neither
#   --kind and --mode default to the task record's kind= and mode= (<state>/<task>.meta); fm-spawn passes them, because the
#   record does not exist before the launch. With neither a flag nor a record the task is refused.
#
# Verdict file, written by the reviewer scout (below), one per review under <data>/batch-overlap-<tag>/verdict.json:
#   {"reviewed_at": "<UTC ISO-8601>", "model": "claude-fable-5-2",
#    "items": [{"task": "<task id>", "group": "<group name, or solo>", "reason": "<one line>"}]}
# with one entry per reviewed task: tasks sharing a group name ship as one branch and one PR (each item a revertable range),
# tasks marked solo or in different groups stay apart.
#
# A verdict counts only when its "model" is "claude-fable-5-2"; a verdict from any other model covers nothing.
#
# Reviewer scout: the review is a Fable 5.2 scout each home dispatches (main's redirect, corr 60f464b388a3a368, replaced a
# built-in model call), so no code here runs the review or writes verdict.json; this header only documents the brief shape.
# Main or the home's firstmate dispatches one read-only scout on claude-fable-5-2 at high effort (the captain-shared Fable rule)
# with a brief that carries:
#   - the captain's words above and the standing rule: merge items when they edit the same files or shared test scaffolding
#     at the same time, because per-PR CI runs serially and per-branch token cost multiplies;
#   - the next 10 dispatchable queued items in dispatch order (task id, linked item, one line), read with
#     bin/fm-tasks-axi.sh show <id> --full; held and blocked items are not dispatchable;
#   - for each item the files and test scaffolding it would touch (a pushed WIP branch's `git diff --stat`, otherwise the item's
#     scope plus `git grep` on the base branch for the strings, baselines, seed files and helpers involved), shared hot files
#     named explicitly, and any collision with open PRs or parked branches;
#   - the deliverable: a report and the verdict file above with exactly those task ids, naming groups that would be too large
#     for one PR and the order inside each group; no edits, commits, pushes, PRs or tracker writes.
# The Navigator's own brief is the worked example: /home/lee/fm-homes/navigator/data/batch-overlap-1214/brief.md.
#
# Override: FM_BATCH_OVERLAP_OVERRIDE=<reason> in fm-spawn's environment launches a refused ship anyway (a captain-ordered
# urgent start) and, once the launch succeeds, appends "<UTC ISO-8601> <task> <reason>" to <data>/batch-overlap-overrides.log.
#
# audit: for every task record (<state>/*.meta) that is a ship (not local-only) first dispatched at or after the rule start
# (1797268957, the rule's 17:22:37Z; FM_BATCH_OVERLAP_SINCE overrides), the ship is covered by a brief line, any verdict
# file that lists it (whatever its age: the verdict may be older than 24 hours by now), or a line of the override log.
# Runs at most once an hour (<data>/batch-overlap-audit/last); each run appends "<epoch>\tships_since_rule=<n>\tuncovered=<ids
# or none>" to <data>/batch-overlap-audit/samples.tsv, overwrites <data>/batch-overlap-audit/latest.tsv with the same line, and
# prints one "check: batch-overlap-audit: ..." line (the wake format of a state/*.check.sh source) naming the uncovered tasks
# it has not announced before (<data>/batch-overlap-audit/announced). The first-dispatch time is the epoch in proc_family=
# (fm-spawn keeps the first incarnation's marker through every relaunch), else in spawn_gen= (rewritten on each relaunch), so a
# ship first spawned before the rule and relaunched after it stays out of scope, as it does for the spawn check.
#
# Wiring outside this repository (this change edits no home's state and not main's register):
#   1. Each home installs the hourly audit: write <home>/state/batch-overlap-audit.check.sh that runs
#      `bin/fm-batch-overlap.sh audit`, then run `bin/fm-check-register.sh batch-overlap-audit`.
#   2. Main sets the batch-overlap-review row's verify to the audit output with bin/fm-commitment.sh, using this spec (red when
#      the newest sample lists an uncovered ship or no sample is under 2 hours old):
#        log:<home>/data/batch-overlap-audit/latest.tsv;regex=uncovered=none;max-age=2h
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
export FM_BATCH_OVERLAP_STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}" FM_BATCH_OVERLAP_DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"

case "${1:-}" in
  check | audit) ;;
  -h | --help) sed -n '2,/^set -u$/p' "$0" | sed '$d;s/^# \{0,1\}//'; exit 0 ;;
  *) echo "usage: fm-batch-overlap.sh check <task-id> [--kind <kind>] [--mode <mode>] | audit" >&2; exit 2 ;;
esac

exec python3 -I - "$@" <<'PY'
import glob, json, os, re, sys, time

STATE = os.environ["FM_BATCH_OVERLAP_STATE"]
DATA = os.environ["FM_BATCH_OVERLAP_DATA"]
WINDOW_S = 24 * 3600
MODEL = "claude-fable-5-2"
BRIEF_LINE = re.compile(r"^Batch-overlap: +[^ ]", re.M)


def meta(task):
    out = {}
    try:
        for line in open(os.path.join(STATE, task + ".meta")):
            k, _, v = line.rstrip("\n").partition("=")
            out.setdefault(k, v)
    except OSError:
        pass
    return out


def launched_brief_is_stale(task):
    """True when the task has no live record and its brief.md is no newer than launch-brief.md: a finished incarnation."""
    if os.path.exists(os.path.join(STATE, task + ".meta")):
        return False
    try:
        return os.path.getmtime(os.path.join(DATA, task, "brief.md")) <= os.path.getmtime(os.path.join(DATA, task, "launch-brief.md"))
    except OSError:
        return False


def full_brief_line(task):
    try:
        for line in open(os.path.join(DATA, task, "brief.md")):
            if BRIEF_LINE.match(line):
                return line.rstrip("\n")
    except OSError:
        pass
    return None


def verdict_files(max_age=None):
    now = time.time()
    for v in sorted(glob.glob(os.path.join(DATA, "batch-overlap-*", "verdict.json"))):
        try:
            if max_age is None or now - os.path.getmtime(v) < max_age:
                yield v
        except OSError:
            continue


def listed_in(verdict, task):
    try:
        v = json.load(open(verdict))
        return v.get("model") == MODEL and any(i.get("task") == task for i in v.get("items", []))
    except (OSError, ValueError, AttributeError):
        return False


def check(task, kind, mode):
    rec = meta(task) if (kind is None or mode is None) else {}
    kind = kind if kind is not None else rec.get("kind")
    mode = mode if mode is not None else rec.get("mode")
    if kind is None:
        print(f"refused: no task record for {task} and no --kind given")
        return 1
    if kind != "ship" or mode == "local-only":
        print(f"not applicable: {task} is {kind}{' in mode ' + mode if mode else ''}")
        return 0
    line = full_brief_line(task)
    stale = bool(line) and launched_brief_is_stale(task)
    if stale:
        line = None
    if line:
        print(f"covered: {line}")
        return 0
    for v in verdict_files(WINDOW_S):
        if listed_in(v, task):
            print(f"covered: {task} is in {v}")
            return 0
    print(f"refused: {task} has no batch-overlap verdict from the last 24 h and no 'Batch-overlap:' line in its brief"
          + (" (the line there is from a finished incarnation: no task record, brief.md no newer than launch-brief.md)" if stale else ""))
    return 1


def audit():
    d = os.path.join(DATA, "batch-overlap-audit")
    os.makedirs(d, exist_ok=True)
    now = int(time.time())
    try:
        last = int(open(os.path.join(d, "last")).read().strip() or 0)
    except (OSError, ValueError):
        last = 0
    if now - last < 3600:
        return 0
    open(os.path.join(d, "last"), "w").write(f"{now}\n")
    try:
        since = int(os.environ.get("FM_BATCH_OVERLAP_SINCE", "1797268957"))
    except ValueError:
        since = 1797268957
    try:
        overridden = {l.split(" ", 2)[1] for l in open(os.path.join(DATA, "batch-overlap-overrides.log")) if l.count(" ") >= 1}
    except OSError:
        overridden = set()
    verdicts = list(verdict_files())
    try:
        announced = set(open(os.path.join(d, "announced")).read().split())
    except OSError:
        announced = set()
    n, bad, new = 0, [], []
    for m in sorted(glob.glob(os.path.join(STATE, "*.meta"))):
        task = os.path.basename(m)[:-5]
        rec = meta(task)
        gen = re.search(r"\.s(\d+)\.\d+\.\d+$", rec.get("proc_family", "")) or re.match(r"s(\d+)\.", rec.get("spawn_gen", ""))
        if not gen or int(gen.group(1)) < since or rec.get("kind") != "ship" or rec.get("mode") == "local-only":
            continue
        n += 1
        if full_brief_line(task) or task in overridden or any(listed_in(v, task) for v in verdicts):
            continue
        bad.append(task)
        if task not in announced:
            new.append(task)
    sample = f"{now}\tships_since_rule={n}\tuncovered={' '.join(bad) or 'none'}"
    with open(os.path.join(d, "samples.tsv"), "a") as f:
        f.write(sample + "\n")
    open(os.path.join(d, "latest.tsv"), "w").write(sample + "\n")
    if new:
        with open(os.path.join(d, "announced"), "a") as f:
            f.write("".join(t + "\n" for t in new))
        print("check: batch-overlap-audit: ships dispatched with no batch-overlap verdict: " + " ".join(new)
              + " (Lee 2026-12-14T17:22:37Z rule)")
    return 0


cmd, args = sys.argv[1], sys.argv[2:]
if cmd == "audit":
    sys.exit(audit())
task, kind, mode = None, None, None
while args:
    a = args.pop(0)
    if a in ("--kind", "--mode") and args:
        if a == "--kind":
            kind = args.pop(0)
        else:
            mode = args.pop(0)
    elif task is None and not a.startswith("-"):
        task = a
    else:
        print("usage: fm-batch-overlap.sh check <task-id> [--kind <kind>] [--mode <mode>]", file=sys.stderr)
        sys.exit(2)
if task is None:
    print("usage: fm-batch-overlap.sh check <task-id> [--kind <kind>] [--mode <mode>]", file=sys.stderr)
    sys.exit(2)
sys.exit(check(task, kind, mode))
PY
