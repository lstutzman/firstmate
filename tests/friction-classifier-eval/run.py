#!/usr/bin/env python3
"""Regression eval for the friction officer's event classifier (bin/fm-officer-friction.py).

Each case in cases.jsonl is one event's classifier input (the fields the officer sees: kind, scrubbed text, state,
stated cause, tool name) and its correct label: "<cause>/<sub>" or "noise" (the officer must not count it). The
grader is an exact class match, so the run is model-free, offline and deterministic. Cases carry only the
digest's scrubbed excerpt (tokens, URLs, emails, addresses and long hex ids redacted, at most 140 characters),
never a transcript. Labels were set by hand, blind to the classifier's output.

Provenance: a frozen sample of 123 unique events (plus 7 FLEET-771 cases; its "command not found" cases carry the session `command` and `bodies` plausible_tool reads) from the friction digests of 2026-10-23 to 2026-12-06 (status
lines and Captain's Log cards that name a cause, and every distinct "command not found" name). A line whose label
could not be read from its 140-character excerpt was left out. "noise" is an event the officer must not count: a
"command not found" name that is a shell function firstmate defines, a firstmate script name or test helper, or not a
command at all (a hex id, a field name, a number, a placeholder); and a status line the officer ignores (a paused
line that does not name Lee). The train/test split is split.py's seeded draw, stratified 50/50 by case kind, stored
in cases.jsonl; tune rules against the train split only. Cases and splits are frozen: add cases and rerun split.py,
never move a case across the split by hand. Each case is a single event with no status key, so the per-chain
relabels (a re-ask, ssh-to-self) never apply. The `fm_function` field records, for a "command not found" case, whether the officer's own
firstmate_functions() listed the name when the case was built, so the run does not depend on the checkout's contents.
Not covered: the kinds whose class does not come from the rules (complaints, wrong-directory sessions, repeat asks),
refusals read from tool output (guard, sudo, ssh), the officer's reserved-to-Lee filtering, and the session context
plausible_tool reads for a "command not found" hit (the command that ran and the session's own shell functions).

The baseline, the hillclimb rounds and their verdict on the current split are in RESULTS.md.

Usage: run.py [--split train|test|all] [--verbose] [--min-test <accuracy>]
Exit 1 when --min-test is given and the test split scores below it.
"""
import argparse
import collections
import importlib.util
import json
import math
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))


def load_officer():
    spec = importlib.util.spec_from_file_location("fm_officer_friction", os.path.join(ROOT, "bin", "fm-officer-friction.py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def load_cases():
    with open(os.path.join(HERE, "cases.jsonl"), encoding="utf-8") as fh:
        return [json.loads(line) for line in fh if line.strip()]


def decide(off, case, functions):
    """The label the officer gives one case, through its own per-event functions: hit_event and drop_test_noise for a
    "command not found" hit, status_label for a status line, card_label for a card."""
    text, kind = case["text"], case["kind"]
    if kind == "agent-hit":
        tool = case["tool"]
        line = "bash: line 1: %s: command not found" % tool
        pattern = dict(off.HIT_PATTERNS)["missing-tool"]
        m = pattern.search(line)
        if m is None or not off.plausible_tool(tool, case.get("command"), case.get("bodies", "")):
            return "noise"
        ev = off.hit_event("missing-tool", m)
        scanned = {"sessions": [{"events": [ev], "machine": None}]}
        off.drop_test_noise(scanned, functions=functions, host="eval-host")
        if not scanned["sessions"][0]["events"]:
            return "noise"
        return "%s/%s" % (ev["cause"], ev["sub"])
    if kind == "card-only":
        _, cause, sub, _ = off.card_label({"question": text})
        return "%s/%s" % (cause, sub)
    ev = {"state": case["state"], "stated": case["stated"], "text": text, "key": None, "dep": None}
    label = off.status_label(ev)
    if label is None:
        return "noise"
    _, cause, sub, _, _, _ = label
    return "%s/%s" % (cause, sub)


def wilson(k, n, z=1.96):
    if n == 0:
        return (0.0, 0.0)
    p = k / n
    d = 1 + z * z / n
    centre = (p + z * z / (2 * n)) / d
    half = z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n)) / d
    return (centre - half, centre + half)


def score(rows):
    k = sum(1 for r in rows if r["got"] == r["case"]["label"])
    return k, len(rows)


def fmt(k, n):
    lo, hi = wilson(k, n)
    return "%d/%d = %.3f (95%% CI %.3f-%.3f)" % (k, n, k / n if n else 0.0, lo, hi)


def noise_counts(rows):
    tp = sum(1 for r in rows if r["got"] == "noise" and r["case"]["label"] == "noise")
    fp = sum(1 for r in rows if r["got"] == "noise" and r["case"]["label"] != "noise")
    fn = sum(1 for r in rows if r["got"] != "noise" and r["case"]["label"] == "noise")
    return tp, fp, fn


def run(split="all"):
    off = load_officer()
    cases = load_cases()
    functions = {c["tool"] for c in cases if c.get("fm_function")}
    rows = [{"case": c, "got": decide(off, c, functions)} for c in cases]
    return rows if split == "all" else [r for r in rows if r["case"]["split"] == split]


def main(argv):
    ap = argparse.ArgumentParser()
    ap.add_argument("--split", default="all", choices=("train", "test", "all"))
    ap.add_argument("--verbose", action="store_true", help="list the misses of the train split (test misses are never listed)")
    ap.add_argument("--json", help="write every case's result to this file")
    ap.add_argument("--min-test", type=float)
    args = ap.parse_args(argv)
    rows = run("all")
    for split in ("train", "test", "all"):
        sel = rows if split == "all" else [r for r in rows if r["case"]["split"] == split]
        k, n = score(sel)
        tp, fp, fn = noise_counts(sel)
        print("%-5s accuracy %s; noise: caught %d, missed %d, wrongly dropped %d" % (split, fmt(k, n), tp, fn, fp))
    # eval health: a constant answer must score far below the officer and the labels must score 100%
    labels = collections.Counter(r["case"]["label"] for r in rows)
    null_label, null_n = labels.most_common(1)[0]
    print("null (always %r) accuracy %.3f; oracle accuracy 1.000 by construction" % (null_label, null_n / len(rows)))
    if args.json:
        with open(args.json, "w", encoding="utf-8") as fh:
            json.dump([{"id": r["case"]["id"], "split": r["case"]["split"], "want": r["case"]["label"], "got": r["got"]} for r in rows], fh)
    if args.verbose:
        for r in rows:
            if r["got"] != r["case"]["label"] and r["case"]["split"] == "train":
                c = r["case"]
                print("MISS %s [%s/%s] want %s got %s :: %s" % (c["id"], c["split"], c["kind"], c["label"], r["got"], c["text"][:90]))
    if args.min_test is not None:
        k, n = score([r for r in rows if r["case"]["split"] == "test"])
        if k / n < args.min_test:
            print("FAIL test accuracy %.3f is below the pinned floor %.3f" % (k / n, args.min_test))
            return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
