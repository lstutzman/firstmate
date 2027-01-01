#!/usr/bin/env python3
"""fm-officer-engineer.py - the Chief Engineer's daily read of the fleet app's Engine room data.

Run only through `bin/fm-officer.sh run <id>`, which owns the officer contract;
docs/configuration/officers.md "Engineer officer" owns the registry fields and
docs/officers/engineer-rubric.md owns what counts as work and every threshold below.

Usage:
  fm-officer-engineer.py run --app <https-url> --date <YYYY-MM-DD> --out <lane-dir> [--now <epoch>]
                             [--writes none|linear] [--team PC] [--max-creates <n>]
                             [--max-linear-calls <n>] [--bundle-cap <n>] [--rubric <file>] [--jev <jev.py>]
                             [--fm-home <dir>] [--start-home <home>=<projects>[=<role>[=<mandate>]]]...

It reads only `GET <app>/api/engine-room/*` (curl, never a write): summary, runs, one run's steps, tests and coverage
(fleet-app's collector and API, FLEET-1054). It calls no model: every finding is a rule over those figures, so the
"ways to improve" model step stays a fleet-app job. Eight finding classes, each a `source` the rubric names:

  stage-regression  a stage's last-7-day median is at least stage-regression-pct and stage-regression-s above the prior
                    28 days (the API's own week_over_week, which already needs 10 passing runs on each side);
  step-regression   a gate step that sits on the critical path of at least half its sampled recent runs and whose median
                    grew by step-regression-pct and step-regression-s; the critical path of one run is the chain of
                    leaf steps that ends last and walks back through the latest step that finished before the next began;
  step-failure      a gate step that failed in a larger share of all gate runs this week than in the prior 28 days (the
                    gate's run counts come from the same windowed run listings, the failing steps from a bounded sample);
  failure-rise      a stage's failure share this week against the prior 28 days;
  slow-test         a test in the last 7 days' slowest list whose median grew against the 35-day figure, or that is a new
                    entrant (every slow sighting of it is inside the 7 days);
  brittle-test      a test the API reports failing and passing on the same tree, or passing only on a retry;
  wait-growth       a stage's median queue or slot wait (each run's wait_s) against the prior 28 days;
  coverage-drop     a project's line or branch coverage from one source fell between its two latest points.

A finding's project decides where it files: gate-host, boat, pile and any queue wait are tooling (project Fleet, team
FLEET); gate, deploy, nightly, tests and coverage are PropertyCompass2 SDLC (team PC, Source agent, area ci-cd). A
release or rollback finding names the production deploy path, so the contract's production-actions class holds it for
Lee. A stale collector (gate or nightly-e2e with no run for stale-hours) and every source the API says does not exist yet
are coverage gaps: they are in the digest and never filed.

Each run listing is asked per window (the last 7 days, and the 28 before them), because one 35-day listing is cut at the
API's row cap; a gate run listing that still reaches the cap leaves step-failure unjudged. A source the API cannot answer (unreachable, 404, unreadable, an empty summary, or a gate run detail with no
steps) is a coverage gap, never "no findings": the classes that source feeds are not judged, and reported.json keeps those classes' earlier entries, so the next good read
does not report them again as new. Re-running a date on unchanged inputs writes identical bytes.

Linear (--writes linear, with max-creates, max-linear-calls, jev) follows docs/officers/contract.md through
bin/fm-officer-linear.py: one bundle per area, `engineer-fp:<sha256>` markers, start requests to the --start-home office.
With the default --writes none nothing is filed, started or held for Lee and no ledger is kept: the digest-only mode, which
the rubric requires until its thresholds have been checked against about two weeks of collected data. A release or rollback
finding has its own bundle area, so the production-actions hold on it cannot stop a gate-timing bundle from starting.

Outputs <date>.json and <date>.md in --out, prints one `Coverage gap:` line per gap and
`DIGEST <date> <n-new> <date>.md` last.
"""

import argparse
import datetime
import hashlib
import importlib.util
import json
import os
import re
import subprocess
import sys
import time

RUBRIC_FILE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "docs", "officers", "engineer-rubric.md")
CLASSES = ("stage-regression", "step-regression", "step-failure", "failure-rise", "slow-test", "brittle-test", "wait-growth", "coverage-drop")
TYPE_LABEL = "Improvement"
SOURCE_LABEL = "agent"
AREA_LABEL = "ci-cd"
FAMILY = "engine room"
PRODUCTION_AREA = "production deploy"  # its own bundle: a production-actions hold on one line holds the whole bundle
AREA = {"stage-regression": "pipeline timing", "step-regression": "pipeline timing", "wait-growth": "queue wait",
        "step-failure": "pipeline reliability", "failure-rise": "pipeline reliability", "slow-test": "test health",
        "brittle-test": "test health", "coverage-drop": "coverage"}
# Stages whose fix is fleet tooling (gate-host-steer, the pc-ci host, boat, the merger); every other stage is PropertyCompass2 SDLC.
FLEET_STAGES = ("gate-host", "boat-precheck", "boat-admission", "pile")
PRODUCTION_STAGES = ("release", "rollback")
STEP_STAGE = "gate"
# The stages whose runs report test results, so a partial prior window on either leaves the 35-day test listing partial too.
TEST_STAGES = ("gate", "nightly-e2e")
SUMMARY_DAYS = 35
WINDOW_DAYS = 7
BASELINE_DAYS = 28
RUN_LIST_MAX = 500
STALE_STAGES = ("gate", "nightly-e2e")
# A stage the app reports no week_over_week for (so no prior28_partial either) is still too young to hold a baseline when its first run
# comes more than this many days after the prior window starts (live 2026-12-31: the app called a first run 1.2 days in full, 3.3 days partial).
PARTIAL_GRACE_DAYS = 2
# Stages whose error runs can be launcher refusals: the run never started its lanes, so it says nothing about the code under test.
REFUSAL_STAGES = ("boat-full",)
# Starting values (docs/officers/engineer-rubric.md "Settings the code reads" owns and overrides them).
DEFAULTS = {
    "stage-regression-pct": 15.0, "stage-regression-s": 60.0, "stage-regression-high-pct": 30.0, "stage-regression-high-s": 300.0,
    "step-regression-pct": 15.0, "step-regression-s": 30.0, "step-min-runs": 5.0, "step-sample": 30.0,
    "failure-rise-points": 10.0, "failure-rise-high-points": 20.0, "failure-min-runs": 10.0, "failure-min-failed": 3.0,
    "step-failure-points": 5.0, "step-failure-min-runs": 3.0,
    "slow-test-pct": 25.0, "slow-test-ms": 500.0, "slow-test-min-runs": 3.0, "slow-test-new-ms": 2000.0, "slow-test-list": 20.0,
    "wait-pct": 25.0, "wait-s": 60.0, "wait-min-runs": 10.0,
    "coverage-drop-points": 1.0, "coverage-drop-high-points": 5.0, "coverage-stale-days": 3.0, "stale-hours": 36.0,
}


def _lib():
    mod = sys.modules.get("fm_officer_linear")
    if mod is None:
        path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "fm-officer-linear.py")
        spec = importlib.util.spec_from_file_location("fm_officer_linear", path)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        sys.modules["fm_officer_linear"] = mod
    return mod


def _corpus():
    mod = sys.modules.get("fm_officer_corpus")
    if mod is None:
        path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "fm-officer-corpus.py")
        spec = importlib.util.spec_from_file_location("fm_officer_corpus", path)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        sys.modules["fm_officer_corpus"] = mod
    return mod


corpus = _corpus()


# ---- reading the app ------------------------------------------------------------------------

class Reader:
    """GET-only reads of /api/engine-room/*; remembers which paths could not be read and why."""

    def __init__(self, app):
        self.app = app.rstrip("/")
        self.failed = {}

    def get(self, path):
        """The JSON object at the path, or None (recorded in `failed`): a missing source is never an empty one."""
        proc = subprocess.run(["curl", "-sS", "--max-time", "30", "-w", "\n%{http_code}", self.app + "/api/engine-room/" + path],
                              capture_output=True, check=False)
        if proc.returncode != 0:
            self.failed[path] = "unreachable"
            return None
        body, _, code = proc.stdout.decode("utf-8", "replace").rpartition("\n")
        try:
            doc = json.loads(body) if code == "200" else None
        except ValueError:
            doc = None
        if not isinstance(doc, dict):
            self.failed[path] = "never published" if code == "404" else "unreadable (HTTP %s)" % code
            return None
        return doc


def rows(doc, key):
    value = doc.get(key) if isinstance(doc, dict) else None
    return [v for v in value if isinstance(v, dict)] if isinstance(value, list) else []


def num(value):
    return float(value) if isinstance(value, (int, float)) and not isinstance(value, bool) else None


def epoch(iso):
    try:
        return datetime.datetime.fromisoformat(str(iso).replace("Z", "+00:00")).timestamp()
    except ValueError:
        return None


def median(values):
    values = sorted(values)
    if not values:
        return None
    mid = len(values) // 2
    return float(values[mid]) if len(values) % 2 else (values[mid - 1] + values[mid]) / 2.0


def sample(items, n):
    """At most n items spread evenly over the list, the same ones on every run of the same input."""
    if len(items) <= n:
        return list(items)
    return [items[i * len(items) // n] for i in range(n)]


def iso_from(now, days):
    return datetime.datetime.fromtimestamp(now - days * 86400, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


class Limits:
    def __init__(self, rubric):
        self.values = dict(DEFAULTS)
        self.gaps = []
        for key in DEFAULTS:
            raw = rubric.settings.get(key)
            if raw is None:
                continue
            try:
                value = float(raw[0])
            except (IndexError, ValueError):
                value = -1.0
            if value <= 0:
                self.gaps.append("rubric %s is not a positive number; the starting value %g stands" % (key, DEFAULTS[key]))
            else:
                self.values[key] = value

    def __getitem__(self, key):
        return self.values[key]


# ---- the finding classes --------------------------------------------------------------------

def finding(klass, scope, key, title, summary, severity, location, project, evidence, line="", fix=""):
    return {"class": klass, "source": klass, "scope": scope, "key": key, "title": title, "summary": summary, "severity": severity,
            "location": location, "project": project, "evidence": evidence, "line": line, "fix": fix}


def project_of(stage):
    return "Fleet" if stage in FLEET_STAGES else ""


def partial_stages(summary):
    """{stage: prior28_first_at} for each stage whose prior-28-day window the app says is still being filled (FLEET-1056).
    A missing prior28_partial (an older app) is not partial."""
    out = {}
    for s in rows(summary, "stages"):
        wow = s.get("week_over_week")
        if isinstance(s.get("stage"), str) and isinstance(wow, dict) and wow.get("prior28_partial") is True:
            out[s["stage"]] = str(wow.get("prior28_first_at") or "an unknown time")
    return out


def young_stages(summary, now, partial=()):
    """{stage: first run} for each stage with a by_day history whose first run came after the prior window's start plus the grace, and that
    partial_stages does not already name: the app gives a stage with no week_over_week no prior28_partial, yet its prior window is partial
    all the same. A stage missing from `collected` (no first run known) is not young."""
    out = {}
    cut = now - SUMMARY_DAYS * 86400 + PARTIAL_GRACE_DAYS * 86400
    for c in rows(summary, "collected"):
        first, stage = epoch(c.get("first")), c.get("stage")
        if isinstance(stage, str) and stage not in partial and first is not None and first > cut and any(
                s.get("stage") == stage and rows(s, "by_day") for s in rows(summary, "stages")):
            out[stage] = str(c["first"])
    return out


def stage_findings(summary, limits, partial=()):
    out = []
    for s in rows(summary, "stages"):
        stage = s.get("stage")
        if not isinstance(stage, str) or stage in partial:
            continue
        wow = s.get("week_over_week") if isinstance(s.get("week_over_week"), dict) else None
        change_s, pct = (num(wow.get("change_s")), num(wow.get("change_pct"))) if wow else (None, None)
        if change_s is not None and pct is not None and pct >= limits["stage-regression-pct"] and change_s >= limits["stage-regression-s"]:
            high = pct >= limits["stage-regression-high-pct"] and change_s >= limits["stage-regression-high-s"]
            prod = stage in PRODUCTION_STAGES
            out.append(finding(
                "stage-regression", stage, stage, "Stage %s: the last 7 days are slower than the prior 28" % stage,
                "A fix would change the production deploy path." if prod else "Find the change that made the %s stage slower, and fix or revert it." % stage,
                "high" if high else "medium", "pipeline stage %s" % stage, project_of(stage),
                {"last7_p50_s": wow["last7_p50_s"], "prior28_p50_s": wow["prior28_p50_s"], "change_s": change_s, "change_pct": pct,
                 "runs_last7": wow.get("runs_last7"), "runs_prior28": wow.get("runs_prior28")},
                "median %.0f s against %.0f s (+%.1f%%)" % (wow["last7_p50_s"], wow["prior28_p50_s"], pct)))
    return out


def launcher_refusal(run):
    """True for an error run whose lanes never ran (the runs listing's shape, read 2026-12-31): a failing_step that says so, or the pilot's
    "did not finish (boat rc=1|2)" with no lanes_peak_mib (a lane that ran leaves its peak memory)."""
    detail = run.get("detail") if isinstance(run.get("detail"), dict) else {}
    step = str(detail.get("failing_step") or "")
    if run.get("result") != "error":
        return False
    return "lanes did not run" in step or bool(re.search(r"did not finish \(boat rc=[12]\)", step) and not detail.get("lanes_peak_mib"))


def launcher_refusals(reader, summary, now):
    """({stage: {day: refusals}}, stages that could not be judged, notes): one read of each refusal stage's error runs over the summary's 35
    days. A listing that cannot be read, or that reaches the row cap, leaves the stage unjudged, never judged as if it had no refusals."""
    found, blind, notes = {}, set(), []
    for stage in REFUSAL_STAGES:
        if not any(s.get("stage") == stage and rows(s, "by_day") for s in rows(summary, "stages")):
            continue
        doc = reader.get("runs?stage=%s&result=error&from=%s&limit=%d" % (stage, iso_from(now, SUMMARY_DAYS), RUN_LIST_MAX))
        listed = rows(doc, "runs") if doc is not None else None
        if listed is None or len(listed) >= RUN_LIST_MAX:
            blind.add(stage)
            if listed is not None:
                notes.append("The %s error-run listing reached the %d-row cap, so its failure rise was not judged." % (stage, RUN_LIST_MAX))
            continue
        days = {}
        for r in listed:
            if launcher_refusal(r):
                day = str(r.get("started_at") or "")[:10]
                days[day] = days.get(day, 0) + 1
        found[stage] = days
    return found, blind, notes


def failure_findings(summary, limits, now, skip=(), refusals=None):
    """failure-rise findings; a stage in `skip` (its prior window is partial) is not judged. `refusals` is {stage: {day: launcher refusals}}:
    those runs are left out of that stage's run and failure counts and reported on their own in the finding's evidence."""
    out = []
    refusals = refusals or {}
    cut = time.strftime("%Y-%m-%d", time.gmtime(now - WINDOW_DAYS * 86400))
    start = time.strftime("%Y-%m-%d", time.gmtime(now - SUMMARY_DAYS * 86400))
    for s in rows(summary, "stages"):
        stage = s.get("stage")
        days = rows(s, "by_day")
        if not isinstance(stage, str) or not days or stage in skip:
            continue
        recent = [d for d in days if str(d.get("day")) > cut]
        prior = [d for d in days if start < str(d.get("day")) <= cut]
        r_runs, r_failed = sum(num(d.get("runs")) or 0 for d in recent), sum(num(d.get("failed")) or 0 for d in recent)
        p_runs, p_failed = sum(num(d.get("runs")) or 0 for d in prior), sum(num(d.get("failed")) or 0 for d in prior)
        refused = refusals.get(stage)
        r_ref = sum(n for day, n in (refused or {}).items() if day > cut)
        p_ref = sum(n for day, n in (refused or {}).items() if start < day <= cut)
        r_runs, r_failed, p_runs, p_failed = r_runs - r_ref, r_failed - r_ref, p_runs - p_ref, p_failed - p_ref
        if r_runs <= 0 or p_runs <= 0:
            continue
        if r_runs < limits["failure-min-runs"] or p_runs < limits["failure-min-runs"] or r_failed < limits["failure-min-failed"]:
            continue
        rise = 100.0 * (r_failed / r_runs - p_failed / p_runs)
        if rise >= limits["failure-rise-points"]:
            prod = stage in PRODUCTION_STAGES
            out.append(finding(
                "failure-rise", stage, stage, "Stage %s: failures rose against the prior 28 days" % stage,
                "A fix would change the production deploy path." if prod else "Find why more %s runs fail than before, and fix the cause." % stage,
                "high" if rise >= limits["failure-rise-high-points"] else "medium", "pipeline stage %s" % stage, project_of(stage),
                {"failure_share_last7": round(r_failed / r_runs, 3), "failure_share_prior": round(p_failed / p_runs, 3), "points": round(rise, 1),
                 "runs_last7": r_runs, "runs_prior": p_runs, **({"launcher_refusals_last7": r_ref, "launcher_refusals_prior": p_ref} if refused is not None else {})},
                "%.1f%% of %d runs failed, against %.1f%% of %d%s" % (100.0 * r_failed / r_runs, r_runs, 100.0 * p_failed / p_runs, p_runs,
                                                                     "; %d launcher refusals left out" % (r_ref + p_ref) if r_ref + p_ref else "")))
    return out


def critical_path(steps):
    """Names of the leaf steps on one run's critical path: the step that ends last, then the latest one finished before it began."""
    parents = {s.get("parent") for s in steps}
    leaves = [s for s in steps if s.get("name") not in parents and num(s.get("start_s")) is not None and num(s.get("end_s")) is not None]
    if not leaves:
        return set()
    cur = max(leaves, key=lambda s: (s["end_s"], s.get("duration_s") or 0, s["name"]))
    path = {cur["name"]}
    while True:
        before = [s for s in leaves if s["name"] not in path and s["end_s"] <= cur["start_s"] + 1]
        if not before:
            return path
        cur = max(before, key=lambda s: (s["end_s"], s.get("duration_s") or 0, s["name"]))
        path.add(cur["name"])


def window_runs(reader, query, now):
    """{"recent": rows, "prior": rows} for one run listing, each window asked of the API on its own (a single 35-day listing
    is cut at the API's row cap and would leave the prior window short); None when either read fails."""
    got = {}
    for tag, span in (("recent", "from=%s" % iso_from(now, WINDOW_DAYS)),
                      ("prior", "from=%s&to=%s" % (iso_from(now, SUMMARY_DAYS), iso_from(now, WINDOW_DAYS)))):
        doc = reader.get("runs?%s&%s&limit=%d" % (query, span, RUN_LIST_MAX))
        if doc is None:
            return None
        got[tag] = rows(doc, "runs")
    return got


def step_findings(reader, limits, now, unread, partial=()):
    """(step-regression findings, step-failure findings, notes): reads the gate's passing and failing runs' steps, a bounded sample each.
    The step-regression class is skipped while the gate stage's prior window is partial (FLEET-1056).
    A run detail that cannot be read, or has no steps, leaves both classes unjudged (unread), never judged on what is left."""
    classes = {"step-regression", "step-failure"}
    if STEP_STAGE in partial:
        unread.add("step-regression")
    passing = window_runs(reader, "stage=%s&result=pass" % STEP_STAGE, now)
    failing = window_runs(reader, "stage=%s&result=fail" % STEP_STAGE, now)
    if passing is None or failing is None:
        unread.update(classes)
        return [], [], []
    cap = int(limits["step-sample"])
    unreadable = [0]

    def details(runs):
        got = []
        for r in sample([r for r in runs if isinstance(r.get("run_key"), str)], cap):
            doc = reader.get("runs/" + r["run_key"].replace("/", "%2F"))
            steps = rows(doc, "steps") if doc is not None else []
            if steps:
                got.append((r, steps))
            else:
                unreadable[0] += 1
        return got

    out_reg, out_fail = [], []
    recent, prior = details(passing["recent"]), details(passing["prior"])
    times = {}
    for tag, group in (("recent", recent), ("prior", prior)):
        for _, steps in group:
            path = critical_path(steps) if tag == "recent" else set()
            for s in steps:
                if num(s.get("duration_s")) is None or not isinstance(s.get("name"), str):
                    continue
                t = times.setdefault(s["name"], {"recent": [], "prior": [], "critical": 0})
                t[tag].append(float(s["duration_s"]))
                t["critical"] += int(tag == "recent" and s["name"] in path)
    for name in sorted(times):
        t = times[name]
        if len(t["recent"]) < limits["step-min-runs"] or len(t["prior"]) < limits["step-min-runs"]:
            continue
        a, b = median(t["recent"]), median(t["prior"])
        if STEP_STAGE not in partial and b > 0 and a - b >= limits["step-regression-s"] and 100.0 * (a - b) / b >= limits["step-regression-pct"] and t["critical"] * 2 >= len(t["recent"]):
            out_reg.append(finding(
                "step-regression", STEP_STAGE + "/" + name, STEP_STAGE + "|" + name, "Gate step %s: slower on the critical path" % name,
                "Find the change that made the %s gate step slower, and fix or revert it." % name,
                "medium", "gate step %s" % name, "",
                {"recent_p50_s": round(a, 1), "prior_p50_s": round(b, 1), "change_pct": round(100.0 * (a - b) / b, 1), "recent_runs": len(t["recent"]),
                 "prior_runs": len(t["prior"]), "critical_in_recent": t["critical"]},
                "median %.0f s against %.0f s on the critical path in %d of %d sampled runs" % (a, b, t["critical"], len(t["recent"]))))
    total = {tag: len(passing[tag]) + len(failing[tag]) for tag in ("recent", "prior")}
    capped = any(len(w[tag]) >= RUN_LIST_MAX for w in (passing, failing) for tag in w)
    if capped:
        unread.add("step-failure")
    else:
        share = {}
        for tag in ("recent", "prior"):
            got = details(failing[tag])
            scale = len(failing[tag]) / len(got) if got else 0.0
            counts = {}
            for _, steps in got:
                parents = {s.get("parent") for s in steps}
                for name in {s["name"] for s in steps if isinstance(s.get("name"), str) and s["name"] not in parents and num(s.get("exit")) not in (None, 0.0)}:
                    counts[name] = counts.get(name, 0) + 1
            share[tag] = {n: (c, c * scale / total[tag] if total[tag] else 0.0) for n, c in counts.items()}
        for name in sorted(share["recent"]):
            count, now_share = share["recent"][name]
            before = share["prior"].get(name, (0, 0.0))[1]
            if count >= limits["step-failure-min-runs"] and total["recent"] >= limits["failure-min-runs"] and 100.0 * (now_share - before) >= limits["step-failure-points"]:
                out_fail.append(finding(
                    "step-failure", STEP_STAGE + "/" + name, STEP_STAGE + "|" + name, "Gate step %s: fails in more gate runs than before" % name,
                    "Find why the %s gate step fails more often than before, and fix the cause." % name,
                    "medium", "gate step %s" % name, "",
                    {"failing_runs_last7": count, "share_last7": round(now_share, 3), "share_prior": round(before, 3), "runs_last7": total["recent"]},
                    "%.1f%% of gate runs failed there, against %.1f%%" % (100.0 * now_share, 100.0 * before)))
    notes = ["Gate steps read from %d recent and %d prior passing runs (at most %d each)." % (len(recent), len(prior), cap)]
    if capped:
        notes.append("A gate run listing reached the %d-row cap, so step failures were not judged." % RUN_LIST_MAX)
    if unreadable[0]:
        unread.update(classes)
        notes.append("%d run detail(s) could not be read, so gate steps were not judged." % unreadable[0])
        return [], [], notes
    return out_reg, out_fail, notes


def wait_findings(reader, summary, limits, now, unread):
    out = []
    for s in rows(summary, "stages"):
        stage = s.get("stage")
        if not isinstance(stage, str) or num(s.get("wait_p50_s")) is None:
            continue
        got = window_runs(reader, "stage=%s" % stage, now)
        if got is None:
            unread.add("wait-growth")
            continue
        recent, prior = ([w for w in (num(r.get("wait_s")) for r in got[tag]) if w is not None] for tag in ("recent", "prior"))
        recent, prior = list(recent), list(prior)
        if len(recent) < limits["wait-min-runs"] or len(prior) < limits["wait-min-runs"]:
            continue
        a, b = median(recent), median(prior)
        if a - b >= limits["wait-s"] and (b <= 0 or 100.0 * (a - b) / b >= limits["wait-pct"]):
            out.append(finding(
                "wait-growth", stage, stage, "Stage %s: runs wait longer before they start" % stage,
                "Find why runs of the %s stage wait longer for a slot, and fix the queue." % stage,
                "medium", "queue before stage %s" % stage, "Fleet",
                {"recent_wait_p50_s": round(a, 1), "prior_wait_p50_s": round(b, 1), "runs_last7": len(recent), "runs_prior": len(prior)},
                "median wait %.0f s against %.0f s" % (a, b)))
    return out


def test_findings(reader, limits, unread, partial=()):
    """(findings, coverage gaps). The slow-test judgement needs a prior window: the 35-day listing counts every run, so a test
    with more runs there than in the last 7 days proves history before them. When no listed test shows any, the stored test
    history does not reach back before the last 7 days, and nothing can be a new entrant or have grown. When the app says a
    stage that reports tests has a partial prior window, the test history before the last 7 days is partial too, and a test
    missing from it is not a new entrant."""
    out, gaps = [], []
    n = int(limits["slow-test-list"])
    recent = reader.get("tests?slowest=%d&days=%d" % (n, WINDOW_DAYS))
    base = reader.get("tests?slowest=%d&days=%d" % (RUN_LIST_MAX, SUMMARY_DAYS))
    if recent is None or base is None:
        unread.add("slow-test")
    else:
        baseline = {(t.get("framework"), t.get("test_id")): t for t in rows(base, "slowest")}
        capped = len(baseline) >= RUN_LIST_MAX
        listed = [t for t in rows(recent, "slowest")[:n] if isinstance(t.get("test_id"), str) and isinstance(t.get("framework"), str)]
        has_prior = any((num(baseline[k].get("runs")) or 0) > (num(t.get("runs")) or 0)
                        for t in listed for k in [(t.get("framework"), t.get("test_id"))] if k in baseline)
        partial_tests = sorted(st for st in TEST_STAGES if st in partial)
        if listed and not has_prior:
            unread.add("slow-test")
            gaps.append("slow tests: no test history before the last 7 days, so new entrants were not judged")
            listed = []
        elif listed and partial_tests:
            unread.add("slow-test")
            gaps.append("slow tests: prior window partial (%s), so new entrants were not judged"
                        % ", ".join("stage %s since %s" % (st, partial[st]) for st in partial_tests))
            listed = []
        for t in listed:
            test_id, framework = t.get("test_id"), t.get("framework")
            now_ms, runs = num(t.get("median_ms")), num(t.get("runs")) or 0
            if not isinstance(test_id, str) or not isinstance(framework, str) or now_ms is None or runs < limits["slow-test-min-runs"]:
                continue
            old = baseline.get((framework, test_id))
            old_ms, old_runs = (num(old.get("median_ms")), num(old.get("runs")) or 0) if old else (None, 0)
            if old is None and capped:
                continue  # the 35-day list is full, so absence from it proves nothing
            new_entrant = old is None or old_runs <= runs
            grew = old_ms is not None and now_ms - old_ms >= limits["slow-test-ms"] and old_ms > 0 and 100.0 * (now_ms - old_ms) / old_ms >= limits["slow-test-pct"]
            if (new_entrant and now_ms >= limits["slow-test-new-ms"]) or (not new_entrant and grew):
                out.append(finding(
                    "slow-test", framework, "%s|%s" % (framework, test_id), "Slow test: %s" % test_id,
                    "Make this %s test faster, or find why it got slower." % framework, "medium", "%s test %s" % (framework, test_id), "",
                    {"median_ms_last7": now_ms, "median_ms_35d": old_ms, "runs_last7": runs, "runs_35d": old_runs, "reason": "new entrant" if new_entrant else "grew"},
                    "median %.0f ms in the last 7 days (%s)" % (now_ms, "new entrant in the slowest %d" % n if new_entrant else "35-day median %.0f ms" % old_ms)))
    brittle = reader.get("tests?brittle=1&days=%d" % WINDOW_DAYS)
    if brittle is None:
        unread.add("brittle-test")
    else:
        seen = {}
        for t in rows(brittle, "brittle"):
            if isinstance(t.get("test_id"), str) and isinstance(t.get("framework"), str):
                seen.setdefault((t["framework"], t["test_id"]), []).append(t)
        for (framework, test_id), hits in sorted(seen.items()):
            kinds = sorted({str(h.get("kind")) for h in hits})
            out.append(finding(
                "brittle-test", framework, "%s|%s" % (framework, test_id), "Brittle test: %s" % test_id,
                "Find the leaked state, ordering or load timing that makes this test fail and pass on one tree; never rerun until green.",
                "medium", "%s test %s" % (framework, test_id), "",
                {"kinds": kinds, "trees": sorted({str(h.get("tree")) for h in hits})[:5], "failed_in": sorted({r for h in hits for r in h.get("failed_in", [])})[:5]},
                "%s on %d tree(s) in the last 7 days" % (" and ".join(kinds), len({h.get("tree") for h in hits}))))
    return out, gaps


def coverage_findings(reader, limits, now, unread):
    """(findings, coverage gaps): the two latest points of each project and source."""
    doc = reader.get("coverage")
    if doc is None:
        unread.add("coverage-drop")
        return [], []
    points = rows(doc, "points")
    if not points:
        return [], []
    series = {}
    for p in points:
        if isinstance(p.get("project"), str) and isinstance(p.get("day"), str):
            series.setdefault((p["project"], p.get("source")), []).append(p)
    out, gaps = [], []
    today = time.strftime("%Y-%m-%d", time.gmtime(now - limits["coverage-stale-days"] * 86400))
    for (project, source), pts in sorted(series.items(), key=lambda kv: (kv[0][0], str(kv[0][1]))):
        name = "%s/%s" % (project, source) if isinstance(source, str) and source else project
        pts.sort(key=lambda p: p["day"])
        if pts[-1]["day"] < today:
            gaps.append("coverage for %s has not been collected since %s" % (name, pts[-1]["day"]))
        if len(pts) < 2:
            continue
        worst = None
        for kind, c, t in (("lines", "lines_covered", "lines_total"), ("branches", "branches_covered", "branches_total")):
            ratio = [100.0 * p[c] / p[t] if num(p.get(c)) is not None and num(p.get(t)) else None for p in pts[-2:]]
            if None not in ratio and ratio[0] - ratio[1] >= limits["coverage-drop-points"] and (worst is None or ratio[0] - ratio[1] > worst[1]):
                worst = (kind, ratio[0] - ratio[1], ratio)
        if worst:
            kind, drop, ratio = worst
            out.append(finding(
                "coverage-drop", name, name, "Coverage of %s fell" % name,
                "Find the change that cut %s coverage, and add the tests it removed or skipped." % project,
                "high" if drop >= limits["coverage-drop-high-points"] else "medium", "%s coverage" % name, "",
                {"kind": kind, "from_day": pts[-2]["day"], "to_day": pts[-1]["day"], "from_pct": round(ratio[0], 2), "to_pct": round(ratio[1], 2)},
                "%s coverage %.2f%% on %s, from %.2f%% on %s" % (kind, ratio[1], pts[-1]["day"], ratio[0], pts[-2]["day"])))
    return out, gaps


def judge(reader, limits, now):
    """(findings, coverage gaps, notes, unread classes) from one read of the Engine room API."""
    findings, gaps, notes, unread = [], [], [], set()
    partial = {}
    summary = reader.get("summary?days=%d" % SUMMARY_DAYS)
    if summary is None:
        unread.update({"stage-regression", "failure-rise", "wait-growth"})
        gaps.append("the summary is %s, so stage timings, failure shares and waits were not judged" % reader.failed["summary?days=%d" % SUMMARY_DAYS])
        summary = {}
    else:
        partial = partial_stages(summary)
        young = young_stages(summary, now, partial)
        if partial:
            unread.update({"stage-regression", "failure-rise"})
        if young:
            unread.add("failure-rise")
        gaps += ["stage %s: prior window partial since %s, so its stage regression and failure rise were not judged" % (n, partial[n]) for n in sorted(partial)]
        gaps += ["stage %s: prior window partial since %s (its first run), so its failure rise was not judged" % (n, young[n]) for n in sorted(young)]
        refusals, blind, refusal_notes = launcher_refusals(reader, summary, now)
        if blind:
            unread.add("failure-rise")
        notes += refusal_notes
        for stage, days in sorted(refusals.items()):
            if days:
                last7 = sum(n for d, n in days.items() if d > time.strftime("%Y-%m-%d", time.gmtime(now - WINDOW_DAYS * 86400)))
                notes.append("%s: %d launcher refusals (lanes never ran) are not counted as failures: %d in the last 7 days, %d before." % (stage, sum(days.values()), last7, sum(days.values()) - last7))
        findings += stage_findings(summary, limits, partial) + failure_findings(summary, limits, now, set(partial) | set(young) | blind, refusals)
        findings += wait_findings(reader, summary, limits, now, unread)
        for c in rows(summary, "collected"):
            last = epoch(c.get("last"))
            if c.get("stage") in STALE_STAGES and last is not None and now - last > limits["stale-hours"] * 3600:
                gaps.append("the %s stage has no run since %s, so its collector looks stale" % (c["stage"], c["last"]))
        gaps += [str(n) for n in (summary.get("no_source") if isinstance(summary.get("no_source"), list) else []) if isinstance(n, str)]
        if not rows(summary, "stages"):
            # A summary with no stage at all is a collector that has not filled (or lost) its store, not a pipeline with no runs.
            unread.update({"stage-regression", "failure-rise", "wait-growth"})
            gaps.append("the summary lists no stage with a run, so nothing was judged")
    reg, fail, step_notes = step_findings(reader, limits, now, unread, partial)
    findings += reg + fail
    notes += step_notes
    test_found, test_gaps = test_findings(reader, limits, unread, partial)
    findings += test_found
    gaps += test_gaps
    cov, cov_gaps = coverage_findings(reader, limits, now, unread)
    findings += cov
    gaps += cov_gaps
    for path, why in sorted(reader.failed.items()):
        if path.startswith("runs/"):
            continue
        if not path.startswith("summary"):
            gaps.append("/api/engine-room/%s is %s, so what it feeds was not judged" % (path.split("&")[0], why))
    return findings, gaps, notes, unread


# ---- the shared officer contract ------------------------------------------------------------

def officer(lib):
    return lib.Officer("engineer", "Chief Engineer", "Chief Engineer", RUBRIC_FILE, CLASSES)


def lib_findings(lib, items):
    out = []
    for i in items:
        lf = lib.make_finding(i["class"], i["scope"], i["key"], i["title"], i["summary"], "real", i["severity"], False, i["evidence"],
                              location=i["location"], project=i["project"], fix=i["fix"])
        lf["item"] = i
        lf["bundle"] = {"family": FAMILY, "area": PRODUCTION_AREA if i["scope"] in PRODUCTION_STAGES else AREA[i["class"]], **({"line": i["line"]} if i["line"] else {})}
        out.append(lf)
    return out


def description(lf, date, off, near=None, recurrence=None):
    i = lf["item"]
    lines = ["Filed by the Chief Engineer from the fleet app's Engine room data (%s)." % date,
             "What it is for: make the pipeline faster and more reliable, with evidence from its own timings.", "Epic: not assigned; whoever triages this picks one.", "",
             "Severity: %s. Class: %s. Evidence: %s." % (lf["severity"], i["class"], i["line"]), off.found_line(1, date, date), "Location: %s" % i["location"]]
    if recurrence:
        lines.append(recurrence)
    if near:
        lines.append("Near match (not treated as the same issue): %s, local-jev %.2f." % near)
    lines += ["Proposed: %s" % i["fix"]]
    return "\n".join(lines) + "\n%s:%s" % (off.marker, lf["fingerprint"])


def file_findings(lib, off, todo, args, out, ledger, found, jev, lin, allowed):
    filer = lib.Filer(off, lin, args.team, args.date, out, ledger, found, jev, allowed)
    bundles = lib.Bundles(filer, args.bundle_cap)

    def labels_for(names):
        def label_set(f):
            wanted = [TYPE_LABEL, SOURCE_LABEL, AREA_LABEL]
            return wanted, [w for w in wanted if w.lower() not in names]
        return label_set

    rows_, reason = lib.file_in_bundles(filer, bundles, todo, args, labels_for, lambda f, near=None, recurrence=None: description(f, args.date, off, near, recurrence))
    return rows_, reason, filer.creates


def linear_pass(args, items, unread_all, offices):
    lib = _lib()
    off = officer(lib)
    out = args.out
    linear = args.writes == "linear"
    lin = lib.Linear(args.max_linear_calls)
    state, found, ledger = (lib.read_json(os.path.join(out, n), {}) for n in (lib.STATE_FILE, lib.FOUND_FILE, lib.LEDGER_FILE))
    findings = lib_findings(lib, items)
    rubric = lib.load_rubric(args.rubric, off)
    jev = lib.Jev(args.jev)
    lib.apply_found(findings, found, ledger)
    created = state.setdefault("created", {})
    writes, blocked = [], None
    if linear:
        writes, blocked, n = file_findings(lib, off, findings, args, out, ledger, found, jev, lin, max(0, args.max_creates - created.get(args.date, 0)))
        created[args.date] = created.get(args.date, 0) + n
        lib.apply_found(findings, found, ledger)
    handled = state.setdefault("handled", {})
    # With writes: none nothing is filed, so nothing starts and nothing is held: a hold asked every day for a finding no item tracks would
    # put a new captain call on the Captain's Log each morning while the thresholds are still being checked.
    starts, held, asks = lib.plan_starts(off, findings, rubric, args.date, args.writes, args.fm_home, offices, handled) if linear else ([], [], [])
    for rank, row in enumerate(starts, 1):
        row["rank"] = rank
    gaps = rubric.gaps + ([jev.gap] if jev.gap and linear else [])
    if linear:
        for name, doc in ((lib.LEDGER_FILE, ledger), (lib.STATE_FILE, state), (lib.FOUND_FILE, found)):
            lib.write_json(os.path.join(out, name), doc)
    for f in findings:
        f["item"]["linear"] = {"severity": f["severity"], "found": f["found"], "score": f["score"],
                               **{k: v for k, v in (f["filing"] or {}).items() if k in ("action", "issue", "reason", "found", "recurrence_of")}}
    return {"writes": args.writes, "writes_done": writes, "writes_blocked": blocked, "linear_calls": lin.n, "linear_call_budget": lin.budget,
            "linear_gaps": gaps, "not_filed": lib.not_filed_lines(findings) if linear else [], "start_requests": starts, "held": held, "asks_for_lee": asks}


def render_md(doc):
    lines = ["# Chief Engineer digest for %s" % doc["date"], "", "%d new finding(s) to act on, %d in all." % (doc["actionable"], len(doc["findings"])), ""]
    lines += ["- " + n for n in doc["notes"]]
    for klass in CLASSES:
        found = [i for i in doc["findings"] if i["class"] == klass]
        if not found:
            continue
        lines += ["", "## %s (%d)" % (klass, len(found)), ""]
        for i in found:
            lines.append("- %s[%s] %s: %s. %s" % ("NEW " if i["new"] else "", i["severity"], i["location"], i["title"], i["line"]))
    if not doc["findings"]:
        lines += ["", "No finding crossed a threshold."]
    if doc["coverage"]:
        lines += ["", "## Coverage gaps", ""] + ["- " + c for c in doc["coverage"]]
    lines += ["", "## Linear", "", "Writes: %s; %d linear-axi call(s) of %d%s." % (
        doc["writes"], doc["linear_calls"], doc["linear_call_budget"], "; stopped: " + doc["writes_blocked"] if doc["writes_blocked"] else "")]
    lines += ["- " + n for n in doc["not_filed"] + doc["linear_gaps"]]
    lines += ["- Start request: %s (%s, score %.1f)." % (r["title"], r["issue"], r["score"]) for r in doc["start_requests"]]
    lines += ["- " + a["line"] for a in doc["asks_for_lee"]]
    return "\n".join(lines) + "\n"


def run(args):
    lib = _lib()
    now = args.now if args.now is not None else int(time.time())
    args.now = now
    lib.check_common_args(argparse.ArgumentParser(prog="fm-officer-engineer.py"), args)
    os.makedirs(args.out, exist_ok=True)
    rubric = lib.load_rubric(args.rubric, officer(lib))
    limits = Limits(rubric)
    items, gaps, notes, unread = judge(Reader(args.app), limits, now)
    items.sort(key=lambda i: (CLASSES.index(i["class"]), i["scope"], i["key"]))
    for i in items:
        i["fingerprint"] = lib.fingerprint(i["class"], i["scope"], i["key"])
    new = corpus.mark_new(args.out, args.date, items, unread)
    linear = linear_pass(args, items, unread, lib.parse_start_homes(args.start_home))
    doc = {"officer_role": "engineer", "source": "engineer-officer", "generated_at": lib.iso(now), "date": args.date, "actionable": new,
           "counts": {c: sum(1 for i in items if i["class"] == c) for c in CLASSES}, "findings": items, "unread": sorted(unread),
           "coverage": gaps + linear["linear_gaps"] + limits.gaps, "notes": notes, **linear}
    if args.fm_home:
        lib.progress.write_handoff(os.path.join(args.out, args.date + ".start-requests.sh"),
                                   [r["execute"] for r in linear["start_requests"] if r["execute"]["env"]["FM_HOME"] == args.fm_home])
    corpus.write_if_changed(os.path.join(args.out, args.date + ".json"), json.dumps(doc, sort_keys=True, indent=1, ensure_ascii=False) + "\n")
    corpus.write_if_changed(os.path.join(args.out, args.date + ".md"), render_md(doc))
    for c in doc["coverage"]:
        print("Coverage gap: engineer: %s" % c)
    print("DIGEST %s %d %s.md" % (args.date, new, args.date))
    return 0


def main(argv):
    parser = argparse.ArgumentParser(prog="fm-officer-engineer.py")
    parser.add_argument("action", choices=["run"])
    parser.add_argument("--app", required=True)
    parser.add_argument("--date", required=True)
    parser.add_argument("--out", required=True)
    _lib().add_common_args(parser, RUBRIC_FILE)
    args = parser.parse_args(argv)
    if not re.fullmatch(r"\d{4}-\d{2}-\d{2}(T\d{2})?", args.date):
        parser.error("--date must be YYYY-MM-DD or YYYY-MM-DDTHH")
    if not args.app.startswith("https://"):
        parser.error("--app must be an https URL")
    return run(args)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
