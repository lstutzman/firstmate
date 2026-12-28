#!/usr/bin/env bash
# Behavior tests for bin/fm-officer-linear.py, the library every officer files through, driven by a fixture
# officer ("fixture") against a fake linear-axi that keeps a small issue store and logs every call, and a fake local-jev.
#
# Covers: open and closed fingerprint matches, related findings that raise priority, new-item estimates and
# locations, dry-run and verify, create and call budgets, reserved classes, and team routing for singles and bundles.
set -u
# shellcheck source=tests/officer-helpers.sh
. "$(dirname "${BASH_SOURCE[0]}")/officer-helpers.sh"

TMP_ROOT=$(fm_test_tmproot fm-officer-linear)
LIB="$ROOT/bin/fm-officer-linear.py"
DATE=2026-11-05
NOW=1793871000
export TZ=UTC

# fake_linear <fakebin> <dir>: linear-axi over <dir>/issues.json, logging each call's arguments to <dir>/calls.
fake_linear() {
  cat > "$1/linear-axi" <<'PY'
#!/usr/bin/env python3
import json, os, sys
d = os.environ["LDIR"]
args = sys.argv[1:-2]  # the trailing --output json
with open(os.path.join(d, "calls"), "a") as fh:
    fh.write(" ".join(args) + "\n")
with open(os.path.join(d, "jobs"), "a") as fh:
    fh.write(os.environ.get("LINEAR_JOB", "") + "\n")
path = os.path.join(d, "issues.json")
issues = json.load(open(path))
def out(data): print(json.dumps({"ok": True, "data": data})); sys.exit(0)
def state_type(state):  # as Linear reports it: a duplicate has its own stateType
    return {"Done": "completed", "Released": "completed", "Canceled": "canceled", "Duplicate": "duplicate", "In Progress": "started"}.get(state, "unstarted")
def flag(name):
    return args[args.index(name) + 1] if name in args else None
def save(): json.dump(issues, open(path, "w"))
mode = os.environ.get("FAKE_VERIFY", "")
def written(n):
    # What --verify prints after the write, per FAKE_VERIFY: "textappend" is the JSON error with plain text lines after it
    # (linear-verify today), "contract" the shared ok:false document naming the item, "nocontract" the same without the item,
    # "rate" a rate limit with no write, "nowrite" a failure with no write, "nojson" no output at all.
    msg = "Write verification did not match intended state"
    if "--verify" not in args or not mode: out({"issue": {"identifier": n}})
    if mode == "nojson": sys.exit(1)
    if mode == "textappend":
        print(json.dumps({"ok": False, "error": {"code": "VERIFY_MISMATCH", "message": msg}}))
        print("linear-verify: description differs (auto-linked lint.sh)"); sys.exit(1)
    if mode == "contract":
        print(json.dumps({"schemaVersion": 1, "ok": False, "command": "issue create", "error": {"code": "VERIFY_MISMATCH", "message": msg},
                          "data": {"issue": {"identifier": n, "url": "u"}, "verification": {"matched": False}}})); sys.exit(1)
    print(json.dumps({"ok": False, "error": {"code": "VERIFY_MISMATCH", "message": msg}})); sys.exit(1)
def failing():
    if "--verify" in args and mode == "rate":
        print(json.dumps({"ok": False, "error": {"code": "RATE_LIMITED", "message": "slow down"}})); sys.exit(1)
    if "--verify" in args and mode == "nowrite":
        print(json.dumps({"ok": False, "error": {"code": "UNKNOWN", "message": "boom"}})); sys.exit(1)
def team_of(v): return v.get("team", "PC")
def team_issues(): return {i: v for i, v in issues.items() if team_of(v) == (flag("--team") or "PC")}
if args[:2] == ["label", "list"]:
    # team FLEET reads its own file (Type labels only, as the real team has), every other team the shared one
    labels_file = os.path.join(d, "labels-" + flag("--team")) if flag("--team") and os.path.exists(os.path.join(d, "labels-" + flag("--team"))) else os.path.join(d, "labels")
    out({"labels": [{"name": n} for n in open(labels_file).read().split()]})
if args[:2] == ["issue", "list"]:
    # Linear data, newest first, titles and stateType as the real list prints them (no title filter exists).
    out({"issues": [{"identifier": i, "title": v["title"], "state": v["state"], "team": team_of(v), "project": v.get("project"),
                     "stateType": state_type(v["state"]),
                     **({"description": v["description"][:200] + ("\n... (truncated, %d chars total - use --full to see complete body)" % len(v["description"])
                                                                  if len(v["description"]) > 200 else "")} if "description" in (flag("--fields") or "") else {})}
                    for i, v in sorted(team_issues().items(), key=lambda kv: -int(kv[0].split("-")[1]))][:int(flag("--max-items") or 30)]})
if args[:2] == ["issue", "search"]:
    if os.environ.get("FAKE_SEARCH_MISS"): out({"issues": []})  # full-text search that never returns these titles
    q = args[2].lower()
    words = {w for w in q.replace("-", " ").split() if len(w) > 3}
    hits = [i for i, v in team_issues().items()
            if (q in v["description"].lower() if "-fp:" in q else words & set(v["title"].lower().split()))]
    out({"issues": [{"identifier": i} for i in hits[:int(flag("--limit") or 20)]]})
if args[:2] == ["issue", "view"]:
    if args[2] not in issues:
        print(json.dumps({"ok": False, "error": {"code": "NOT_FOUND", "message": "no issue " + args[2]}})); sys.exit(1)
    v = issues[args[2]]
    out({"issue": {"identifier": args[2], "title": v["title"], "description": v["description"],
                   "state": v["state"], "project": v.get("project"), "stateType": state_type(v["state"]), "priority": v.get("priority"),
                   "assignee": v.get("assignee")}})
dry = "--dry-run" in args
if args[:2] == ["issue", "create"]:
    if dry: out({"dryRun": True})
    failing()
    n = "%s-%d" % (flag("--team") or "PC", 101 + len(issues))
    issues[n] = {"title": flag("--title"), "description": open(flag("--body-file")).read(), "state": "Todo", "team": flag("--team"),
                 "labels": [args[k + 1] for k, a in enumerate(args) if a == "--label"], "project": flag("--project"),
                 "priority": flag("--priority"), "estimate": flag("--estimate")}
    if "--verify" in args and os.environ.get("FAKE_DOUBLE"):  # linear-axi re-ran the create: two items, one title
        issues["%s-%d" % (flag("--team") or "PC", 102 + len(issues) - 1)] = dict(issues[n])
    save(); written(n)
if args[:2] == ["issue", "update"]:
    if dry: out({"dryRun": True})
    failing()
    if flag("--state"): issues[args[2]]["state"] = flag("--state")
    if flag("--priority"): issues[args[2]]["priority"] = flag("--priority")
    if flag("--body-file"): issues[args[2]]["description"] = open(flag("--body-file")).read()
    save(); written(args[2])
if args[:2] == ["issue", "comment"]:
    if not dry: open(os.path.join(d, "comments"), "a").write(args[2] + "\n")
    out({"dryRun": True})
if args[:3] == ["issue", "relation", "list"]:
    # as linear-sdk-axi prints it: the related item as "<identifier> <title>", an outgoing duplicate as duplicate-of
    v = issues[args[3]]
    out({"relations": [{"id": "rel-" + args[3], "relation": "duplicate-of", "issue": "%s %s" % (v["duplicate_of"], issues.get(v["duplicate_of"], {}).get("title", "")),
                        "state": issues.get(v["duplicate_of"], {}).get("state")}] if v.get("duplicate_of") else []})
if args[:2] == ["issue", "relation"]:
    if not dry: open(os.path.join(d, "relations"), "a").write(" ".join(args[3:]) + "\n")
    out({"dryRun": True})
print(json.dumps({"ok": False, "error": {"code": "UNKNOWN", "message": "unexpected call " + " ".join(args)}}))
sys.exit(1)
PY
  chmod +x "$1/linear-axi"
}

# A local-jev stand-in: 0.91 for the "duplicate-me" finding against the "Older save crash" item, 0.85 for
# "edge-me" (exactly the threshold, which is not above it), 0.6 for "near-me", else 0.1.
fake_jev() {
  cat > "$1" <<'PY'
import json, os, sys
open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "jev-env"), "a").write(os.environ.get("LOCAL_JEV_RECEIPTS", "unset") + "\n")
state = json.loads(sys.argv[sys.argv.index("--state") + 1])
a, b = state["report_a"], state["report_b"]
score = 0.91 if "duplicate-me" in a and "Older save crash" in b else 0.85 if "edge-me" in a else 0.6 if "near-me" in a else 0.1
print(json.dumps({"type": "noul", "noul": score}))
PY
}

# world <name> <issues.json body>: sets W (the dir), FAKEBIN and LDIR with a fresh issue store.
world() {
  W="$TMP_ROOT/$1"
  mkdir -p "$W/linear"
  LDIR="$W/linear"
  FAKEBIN=$(fm_fakebin "$W")
  printf '%s\n' "$2" > "$LDIR/issues.json"
  printf 'Bug\nChore\nscan\narea:fleet\ntriage\n' > "$LDIR/labels"
  printf 'Bug\nFeature\nImprovement\nChore\nIdea\nStanding\n' > "$LDIR/labels-FLEET"  # team FLEET: workspace labels only
  : > "$LDIR/calls"
  fake_linear "$FAKEBIN"
  fake_officer_graphql "$FAKEBIN"
  fake_jev "$W/jev.py"
}

# drive <scenario>: runs the python driver below against the world; prints the result json.
drive() {
  FM_OFFICER_GRAPHQL_STDIN_FIXTURE=1 PATH="$FAKEBIN:$PATH" LDIR="$LDIR" W="$W" LIB="$LIB" DATE="$DATE" NOW="$NOW" python3 -I - "$1" <<'PY'
import importlib.util, json, os, sys
spec = importlib.util.spec_from_file_location("lib", os.environ["LIB"])
lib = importlib.util.module_from_spec(spec)
sys.modules["lib"] = lib
spec.loader.exec_module(lib)
scenario, W, date, now = sys.argv[1], os.environ["W"], os.environ["DATE"], int(os.environ["NOW"])
rubric_file = os.path.join(W, "fixture-rubric.md")
officer = lib.Officer("fixture", "Fixture Officer", "Fixture", rubric_file, sources=("scan",), pattern_sources=("scan",))

def find(key, title, severity="medium", location="", cause="", project="", found=1, fix=""):
    f = lib.make_finding("scan", "job", key, title, title + " summary", "real", severity, None, {"cause": cause},
                         location=location, project=project, fix=fix)
    f["found"] = found
    return f

def labels(f):
    return ["Bug", "scan", "triage"], []

def describe(f, near=None, recurrence=None):
    lines = ["Filed by the Fixture Officer.", officer.found_line(1, date, date)]
    if recurrence: lines.append(recurrence)
    if near: lines.append("Near match (not treated as the same issue): %s, local-jev %.2f." % near)
    return "\n".join(lines) + "\nfixture-fp:%s" % f["fingerprint"]

def filer(max_creates=100, budget=450):
    lin = lib.Linear(budget)
    ledger, found = {}, {}
    return lib.Filer(officer, lin, "PC", date, W, ledger, found, lib.Jev(os.path.join(W, "jev.py")), max_creates), lin

def run(fl, findings):
    for f in findings:
        fl.file_single(f, labels, describe)
    fl.settle_bumps(labels, describe)

res = {}
if scenario == "dedupe":
    exact = find("a", "Exact one")
    dup = find("b", "Save crashes duplicate-me")
    edge = find("c", "Edge total edge-me")
    near = find("d", "Odd total near-me")
    other = find("e", "Something else entirely")
    fl, lin = filer()
    run(fl, [exact, dup, edge, near, other])
    res = {"filings": {f["key"]: f["filing"] for f in (exact, dup, edge, near, other)}, "calls": lin.n}
elif scenario == "rerun":
    fl, lin = filer()
    # same day, state carried over: the Found line was bumped by the first pass
    exact = find("a", "Exact one")
    fl.found = json.load(open(os.path.join(W, "found.json")))
    run(fl, [exact])
    res = {"filing": exact["filing"]}
elif scenario == "cap":
    items = [find(str(i), "Distinct problem number %s" % ["alpha", "bravo", "charlie", "delta"][i], "high" if i < 2 else "medium") for i in range(4)]
    fl, lin = filer(max_creates=2)
    run(fl, items)
    res = {"filings": [f["filing"]["action"] + ":" + f["filing"].get("reason", "") for f in items], "lines": lib.not_filed_lines(items)}
elif scenario == "budget":
    items = [find(str(i), "Another distinct problem %s" % ["alpha", "bravo", "charlie"][i]) for i in range(3)]
    fl, lin = filer(budget=5)
    try:
        run(fl, items)
        res = {"raised": None}
    except lib.LinearError as exc:
        res = {"raised": exc.code, "filings": [(f["filing"] or {}).get("action") for f in items]}
elif scenario == "fleet":
    officer = lib.Officer("fixture", "Fixture Officer", "Fixture", rubric_file, sources=("scan",), project="Fleet")
    f = find("fleet-1", "Bosun backup stale")
    fl, lin = filer()
    run(fl, [f])
    officer = lib.Officer("fixture", "Fixture Officer", "Fixture", rubric_file, sources=("scan",))
    g = find("fleet-2", "Skill manifest sync loses entries", project="skills")
    fl, lin = filer()
    run(fl, [g])
    h = find("fleet-3", "Calculator total wrong", project="PropertyCompass2")
    fl.file_single(h, lambda f: (["Bug", "scan", "area:fleet"], []), describe)
    res = {"filing": f["filing"], "repo_filing": g["filing"], "pc_filing": h["filing"]}
elif scenario == "fleet-labels":
    res = [lib.fleet_labels("scan", {"bug", "scan", "area:fleet"})[0], lib.fleet_labels("scan", {"bug", "scan", "area:fleet"})[1]]
elif scenario == "fleet-and-pc":
    # one fleet finding and one PropertyCompass2 finding, filed by one Filer with a label_set that offers Type, Source and area
    officer = lib.Officer("fixture", "Fixture Officer", "Fixture", rubric_file, sources=("scan",), project="Fleet")
    fleet_f = find("tool", "A tool agents need is missing")
    pc_f = find("pc", "Calculator total wrong", project="PropertyCompass2")
    fl, lin = filer()
    for f in (fleet_f, pc_f):
        fl.file_single(f, lambda g: (["Bug", "scan", "triage"], []) if g["project"] else (["Bug", "scan", "area:fleet"], []), describe)
    res = {"fleet": fleet_f["filing"], "pc": pc_f["filing"]}
elif scenario == "fleet-lookup":
    # lookups for fleet work read team FLEET only; PropertyCompass2 lookups read team PC only
    officer = lib.Officer("fixture", "Fixture Officer", "Fixture", rubric_file, sources=("scan",), project="Fleet")
    single = find("single", "A single fleet item")
    fl, lin = filer()
    title = "Automated findings: tooling (fixture)"
    res = {"in_fleet": fl.existing_issue(single["fingerprint"], lib.FLEET_TEAM), "in_pc": fl.existing_issue(single["fingerprint"]),
           "team_for": [fl.team_for(""), fl.team_for("skills"), fl.team_for("PropertyCompass2")],
           "fleet_title": fl.open_titles(title, True), "pc_title": fl.open_titles(title, False), "none_title": fl.open_titles(title),
           "fleet_by_title": fl.open_by_title(title, fleet=True), "pc_by_title": fl.open_by_title(title, fleet=False)}
    fl2, lin2 = filer()
    f = find("single", "A single fleet item")
    fl2.file_single(f, lambda g: (["Bug", "scan", "area:fleet"], []), describe)
    res["single_filing"] = f["filing"]
elif scenario in ("fleet-bundle", "fleet-bundle-lane"):
    # an open FLEET bundle of the title is continued, not duplicated; the Canceled PC bundle of the same title is left alone.
    # fleet-bundle-lane: the lane's saved state still names that Canceled PC bundle, and only one of its two findings is seen.
    officer = lib.Officer("fixture", "Fixture Officer", "Fixture", rubric_file, sources=("scan",), project="Fleet")
    fl, lin = filer()
    bundles = lib.Bundles(fl, 15, area=lambda f: "tooling")
    known, fresh = find("known", "Tool A missing", "low"), find("fresh", "Tool B missing", "low")
    seen = [known] if scenario == "fleet-bundle-lane" else [known, fresh]
    for f in seen:
        f["bundle"] = {"family": "fixture", "area": None}
    names = lib.label_names(lin, "PC")
    if not lib.file_bundled(fl, seen, None, None, bundles):
        lib.file_bundled(fl, seen, lambda f: lib.fleet_labels("scan", names, "Chore"), describe, bundles)
    bundles.save()
    issues = json.load(open(os.path.join(os.environ["LDIR"], "issues.json")))
    res = {"known": known["filing"], "fresh": fresh["filing"], "ids": sorted(issues), "creates": fl.creates,
           "fleet_body": issues["FLEET-73"]["description"], "pc_body": issues["PC-4753"]["description"],
           "saved": {fp: b["issue"] for fp, b in json.load(open(os.path.join(W, "bundles.json")))["member_of"].items()
                     for b in [json.load(open(os.path.join(W, "bundles.json")))["bundles"][b]]}}
elif scenario in ("closed", "released"):
    f = find("old", "Previously closed finding")
    fl, lin = filer()
    run(fl, [f])
    res = {"filing": f["filing"]}
elif scenario == "closed-bump":
    f = find("old", "Previously closed finding", severity="high")
    fl, lin = filer()
    run(fl, [f])
    f["score"] = lib.score_of(f)
    rub = lib.load_rubric(rubric_file, officer)
    reopened = dict(f, filing={k: v for k, v in f["filing"].items() if k != "closed"})
    res = {"filing": f["filing"], "starts": lib.plan_starts(officer, [f], rub, date, "linear", "/home/main", [], {})[0],
           "open_starts": lib.plan_starts(officer, [reopened], rub, date, "linear", "/home/main", [], {})[0]}
elif scenario == "score":
    fs = [find("a", "Low one"), find("b", "High one"), find("c", "Medium found three")]
    fs[0]["severity"], fs[1]["severity"], fs[2]["found"] = "low", "high", 3
    ledger = {}
    found = {"issues": {"PC-7": {"count": 3, "last": date}}}
    ledger[fs[2]["fingerprint"]] = "PC-7"
    lib.apply_found(fs, found, ledger)
    res = {"order": ["%s:%d:%.1f" % (f["key"], f["found"], f["score"]) for f in fs]}
elif scenario == "starts":
    fs = [find("a", "Rotate SendGrid API key", "high"), find("b", "Null reference when saving", "high"),
          find("c", "Update the payment refund flow", "critical"), find("d", "Reset token not invalidated", "high")]
    for f in fs:
        f["filing"] = {"action": "created", "issue": "PC-%d" % (200 + ord(f["key"]))}
        f["score"] = lib.score_of(f)
    rub = lib.load_rubric(os.path.join(W, "fixture-rubric.md"), officer)
    handled = {}
    starts, held, asks = lib.plan_starts(officer, fs, rub, date, "linear", "/home/main", [lib.progress.parse_office("/home/nav=propertycompass2")], handled)
    again = lib.plan_starts(officer, fs, rub, "2026-11-06", "linear", "/home/main", [], handled)
    res = {"starts": [s["title"] for s in starts], "homes": [s["execute"]["env"]["FM_HOME"] for s in starts],
           "held": [(h["title"], h["class"]) for h in held], "asks": asks, "gaps": rub.gaps,
           "sev": sorted(rub.start_severities), "min": str(rub.min_score),
           "next_day": [[s["title"] for s in again[0]], again[1], again[2]],
           "body": starts[0]["execute"]["argv"][-1] if starts else None}
elif scenario == "surgeon-clusters":
    import argparse, hashlib
    sspec = importlib.util.spec_from_file_location("surgeon", os.path.join(os.path.dirname(os.environ["LIB"]), "fm-officer-surgeon.py"))
    surgeon = importlib.util.module_from_spec(sspec)
    sspec.loader.exec_module(surgeon)
    def low(key, location, project=""):
        return surgeon.lib.make_finding("review", "nightly-review", key, "Review note " + key, "summary " + key, "real", "low", None, {},
                                        location=location, project=project)
    fs = [low("p%d" % i, "infra/bicep/main%d.bicep" % i) for i in range(3)]
    fs += [low("f%d" % i, "infra/bicep/main%d.bicep" % i, "lstutzman/firstmate") for i in range(3)]
    state = {}
    args = argparse.Namespace(now=now, team="PC", triage_label="triage", max_creates=100, bundle_cap=15, visual_captures="")
    surgeon.file_findings(fs, args, date, W, state, {}, surgeon.lib.Jev(os.path.join(W, "jev.py")), [])
    issues = json.load(open(os.path.join(os.environ["LDIR"], "issues.json")))
    def marker(job, key):
        return hashlib.sha256(("review\0%s\0%s" % (job, key)).encode("utf-8")).hexdigest()
    res = {"filings": {f["key"]: [f["filing"]["action"], f["filing"].get("issue"), f["filing"].get("reason")] for f in fs},
           "items": {i: {"title": v["title"], "labels": v["labels"], "project": v["project"], "team": v["team"], "tail": v["description"].rsplit("\n", 1)[-1]}
                     for i, v in issues.items()},
           "bundles": {b["issue"]: [b["area"], b["fleet"], b["part"]] for b in json.load(open(os.path.join(W, "bundles.json")))["bundles"].values()}}
elif scenario == "verify-fail":
    mode = os.environ["FAKE_VERIFY"]
    f = find("vf", "Lint script crashes on lint.sh")
    fl, lin = filer()
    err = None
    try:
        run(fl, [f])
    except lib.LinearError as exc:
        err = exc.code
    res = {"filing": f["filing"], "ledger": fl.ledger, "err": err}
elif scenario == "retry-failed":
    f = find("rf", "Retried finding")
    fl, lin = filer()
    os.environ["FAKE_VERIFY"] = "nowrite"
    run(fl, [f])
    first = dict(f["filing"])
    os.environ.pop("FAKE_VERIFY")
    g = find("rf", "Retried finding")
    fl2, _ = filer()
    run(fl2, [g])
    res = {"first": first, "second": g["filing"], "ledger": fl2.ledger}
elif scenario == "cluster-reuse":
    import argparse
    sspec = importlib.util.spec_from_file_location("surgeon", os.path.join(os.path.dirname(os.environ["LIB"]), "fm-officer-surgeon.py"))
    surgeon = importlib.util.module_from_spec(sspec)
    sspec.loader.exec_module(surgeon)
    fs = [surgeon.lib.make_finding("review", "nightly-review", "p%d" % i, "Review note p%d" % i, "summary", "real", "low", None, {},
                                   location="infra/bicep/main%d.bicep" % i) for i in range(3)]
    state = {}
    args = argparse.Namespace(now=now, team="PC", triage_label="triage", max_creates=100, bundle_cap=15, visual_captures="")
    surgeon.file_findings(fs, args, date, W, state, {}, surgeon.lib.Jev(os.path.join(W, "jev.py")), [])
    issues = json.load(open(os.path.join(os.environ["LDIR"], "issues.json")))
    res = {"filings": [[f["filing"]["action"], f["filing"].get("issue")] for f in fs], "verify": [f["filing"].get("verify") for f in fs], "ids": sorted(issues),
           "body": {i: v["description"].count("Review note") for i, v in issues.items()}}
elif scenario in ("fleet-start", "fleet-nowrite"):
    offices = [lib.progress.parse_office("/home/nav=propertycompass2=navigator"), lib.progress.parse_office("/home/qm=firstmate,skills=quartermaster")]
    officer = lib.Officer("fixture", "Fixture Officer", "Fixture", rubric_file, sources=("scan",), pattern_sources=("scan",), project="Fleet")
    fleet = find("f", "Bosun backup check crashes", "high")
    skills = find("s", "Skill sync drops manifest entries", "high", project="skills")
    pc = find("p", "Null reference when saving", "high", project="PropertyCompass2")
    fs = [fleet, skills, pc]
    if scenario == "fleet-start":
        fl, lin = filer()
        run(fl, fs)
    for f in fs:
        f["score"] = lib.score_of(f)
    rub = lib.load_rubric(rubric_file, officer)
    starts, held, asks = lib.plan_starts(officer, fs, rub, date, "linear" if scenario == "fleet-start" else "none", "/home/main", offices, {})
    store = {}
    lib.update_patterns(officer, store, fs, lib.Jev(os.path.join(W, "jev.py")), date)
    # Each pattern recurs on a second finding that states a fix, so it is handed on.
    twins = [find(f["key"] + "2", f["title"], "high", project=f["project"], fix="Add a guard.") for f in fs]
    lib.update_patterns(officer, store, twins, lib.Jev(os.path.join(W, "jev.py")), date)
    pats, captures, lint = lib.pattern_outputs(officer, store, rub, date, "/home/main", offices)
    res = {"starts": {s["title"]: [s["execute"]["env"]["FM_HOME"], s["project"], s["linear_only"]] for s in starts},
           "body": starts[0]["execute"]["argv"][-1] if starts else None,
           "patterns": [{"home": r["execute"]["env"]["FM_HOME"], "project": r["project"], "target": r["target"], "body": r["execute"]["argv"][-1],
                         "lines": [p["line"] for p in r["patterns"]]} for r in pats],
           "captures": sorted(c["tags"][1] for c in captures),
           "filed": {v["title"]: v["team"] for v in json.load(open(os.path.join(os.environ["LDIR"], "issues.json"))).values()}}
elif scenario == "pattern-rules":
    officer = lib.Officer("fixture", "Fixture Officer", "Fixture", rubric_file, sources=("scan",), pattern_sources=("scan",))
    rub = lib.load_rubric(rubric_file, officer)
    jev = lib.Jev(os.path.join(W, "jev.py"))
    long_title = "Retry button stays disabled after any \"Try again\" that does not throw an error, " + "and the page keeps showing a stale spinner " * 12
    bare_title = "alpha beta gamma delta " * 40
    store = {}
    def run(fs, d):
        lib.update_patterns(officer, store, fs, jev, d)
        pats, captures, lint = lib.pattern_outputs(officer, store, rub, d, "/home/main", [])
        return [p["line"] for r in pats for p in r["patterns"]], [c["content"] for c in captures]
    out = {}
    # day 1: a one-off with a fix, a recurring pair with no fix at all, and a long title
    out["d1"] = run([find("a1", "SQL built from user input", fix="use parameterised queries"),
                     find("b1", "Dialog loses focus on close"), find("b2", "Dialog loses focus on close"),
                     find("c1", long_title, fix="Catch the error and re-enable the button"),
                     find("e1", bare_title, fix="Name each step")], "2026-11-01")
    # day 2: the one-off recurs; the fix-less pair stays unsent; the long title recurs
    out["d2"] = run([find("a2", "SQL built from user input", fix="use parameterised queries"),
                     find("c2", long_title, fix="Catch the error and re-enable the button"),
                     find("e2", bare_title, fix="Name each step")], "2026-11-02")
    # a stored legacy line (clipped, placeholder, reported before) stays unsent until the next match rebuilds it
    pid = next(k for k, v in store["patterns"].items() if v["title"].startswith("Dialog loses"))
    store["patterns"][pid].update({"line": "Anti-pattern: Dialog loses fo. Safe form: not stated by the source; see the linked item",
                                   "reported": "2026-10-01", "captured": "2026-10-01", "count": 5})
    del store["patterns"][pid]["line_v"]
    out["legacy_unsent"] = run([], "2026-11-03")
    out["legacy_rebuilt"] = run([find("b3", "Dialog loses focus on close", fix="Restore focus to the trigger")], "2026-11-04")
    out["legacy_again"] = run([], "2026-11-05")
    out["legacy_entry"] = {k: store["patterns"][pid][k] for k in ("line", "reported", "captured")}
    res = out
elif scenario == "bundle-hold":
    # Three findings on one bundle: a high one that would start, a low one that asks to rotate a key (reserved, under the
    # start score), and one more on a second bundle. The reserved line holds its whole bundle; the other bundle starts once.
    fs = [find("a", "Null reference when saving", "high"), find("b", "Rotate SendGrid API key", "low"),
          find("c", "Crash on login", "high"), find("d", "Crash on logout", "high")]
    for f, issue in zip(fs, ("PC-301", "PC-301", "PC-302", "PC-302")):
        f["filing"] = {"action": "bundled", "issue": issue, "bundle": "Automated findings: x (code review)", "new": True}
        f["score"] = lib.score_of(f)
    rub = lib.load_rubric(os.path.join(W, "fixture-rubric.md"), officer)
    starts, held, asks = lib.plan_starts(officer, fs, rub, date, "linear", "/home/main", [], {})
    res = {"starts": [[s["issue"], s["title"]] for s in starts], "held": [[h["issue"], h["title"], h["class"]] for h in held],
           "asks": [a["key"] for a in asks], "what": starts[0]["execute"]["argv"][-1] if starts else None,
           "rid": starts[0]["execute"]["request_id"] if starts else None}
elif scenario == "bundle":
    # One officer run of the shared bundle path. FINDINGS: [[key, title, severity, location, area, single?], ...];
    # TICK: keys marked resolved; CAP: bundle-cap. The lane's ledger, found and bundle state persist in W between runs.
    rows = json.loads(os.environ["FINDINGS"])
    ledger = lib.read_json(os.path.join(W, "ledger.json"), {})
    found = lib.read_json(os.path.join(W, "found.json"), {})
    fl = lib.Filer(officer, lib.Linear(450), "PC", os.environ.get("RUN_DATE", date), W, ledger, found,
                   lib.Jev(os.path.join(W, "jev.py")), int(os.environ.get("MAX_CREATES", "100")))
    bundles = lib.Bundles(fl, int(os.environ.get("CAP", "15")))
    fs = []
    for key, title, severity, location, area, *single in rows:
        f = find(key, title, severity, location)
        if not single:
            f["bundle"] = {"family": "code review", "area": area}
        fs.append(f)
    quiet = lib.file_bundled(fl, fs, labels, None, bundles)
    for k in json.loads(os.environ.get("TICK", "[]")):
        bundles.tick(lib.fingerprint("scan", "job", k))
    if not quiet or bundles.needs_linear():
        lib.file_bundled(fl, fs, labels, describe, bundles)
    bundles.save()
    lib.write_json(os.path.join(W, "ledger.json"), ledger)
    lib.write_json(os.path.join(W, "found.json"), found)
    lib.apply_found(fs, found, ledger)
    res = {"filings": {f["key"]: f["filing"] for f in fs}, "found": {f["key"]: f["found"] for f in fs}, "calls": fl.lin.n}
print(json.dumps(res))
PY
}

calls() { cat "$LDIR/calls"; }
issue() { jq -r --arg i "$1" ".[\$i] | $2" "$LDIR/issues.json"; }

EXISTING_FP=$(printf '%s\0%s\0%s' scan job a | sha256sum | cut -d' ' -f1)

dedupe_world() {
  world "$1" "$(jq -n --arg fp "$EXISTING_FP" '{
    "PC-50": {title: "Exact one", state: "Todo", description: ("Filed earlier.\nFound: 1 times (first 2026-10-01, last 2026-10-01, by fixture)\nTail evidence kept\nfixture-fp:" + $fp)},
    "PC-51": {title: "Older save crash", state: "Todo", description: "Older report.\nFound: 1 times (first 2026-10-02, last 2026-10-02, by fixture)"},
    "PC-52": {title: "Older odd total", state: "Todo", priority: 3, description: "A different report."},
    "PC-53": {title: "Edge total report", state: "Todo", description: "Edge report."}}')"
}

test_dedupe_exact_and_near_match() {
  local out
  dedupe_world dedupe
  out=$(drive dedupe) || fail "driver must succeed"
  assert_equals "exists PC-50" "$(jq -r '.filings.a | [.action, .issue] | join(" ")' <<<"$out")" "the fingerprint finds the item whatever the title search says"
  assert_equals "duplicate PC-51 0.91" "$(jq -r '.filings.b | [.action, .issue, (.confidence | tostring)] | join(" ")' <<<"$out")" "local-jev above 0.85 is a duplicate"
  assert_equals 0 "$(sort -u "$W/jev-env")" "jev.py runs with LOCAL_JEV_RECEIPTS=0 so officer calls are not recorded twice"
  assert_equals "combined PC-52" "$(jq -r '.filings.c | [.action, .issue] | join(" ")' <<<"$out")" "a strong related finding is combined"
  assert_equals 2 "$(issue PC-52 .priority)" "the extra instance raises priority one step"
  assert_contains "$(issue PC-52 .description)" "Combined related finding" "the existing item carries the added detail"
  assert_equals "PC-52 0.6" "$(jq -r '.filings.d.near_match | [.issue, (.confidence | tostring)] | join(" ")' <<<"$out")" "a 0.6 match is recorded as near"
  assert_equals created "$(jq -r '.filings.e.action' <<<"$out")" "an unrelated finding is created"
  local unrelated
  unrelated=$(jq -r '.filings.e.issue' <<<"$out")
  assert_equals 1 "$(issue "$unrelated" .estimate)" "a new PC single has an estimate"
  assert_contains "$(issue "$unrelated" .description)" "Location" "a new single discloses the code location or why it is unknown"
  assert_contains "$(issue "$(jq -r '.filings.d.issue' <<<"$out")" .description)" "Near match (not treated as the same issue): PC-52, local-jev 0.60" "a weaker match is noted in the new item"
  assert_equals 2 "$(grep -c '^issue create .*--verify' "$LDIR/calls")" "only the two unrelated findings get items"
  assert_not_contains "$(calls)" "--project" "a PropertyCompass2 officer files into no Linear project"
  assert_equals officer:linear "$(sort -u "$LDIR/jobs")" "every linear-axi call is attributed to the Linear filer"
  : > "$LDIR/jobs"
  LINEAR_JOB=fleet:caller drive dedupe >/dev/null || fail "driver must succeed under a caller's LINEAR_JOB"
  assert_equals fleet:caller "$(sort -u "$LDIR/jobs")" "a LINEAR_JOB the caller set is kept"
  pass "fm-officer-linear: exact matches deduplicate, strongly related findings combine, and unrelated findings are filed"
}

test_combine_never_reprioritises_an_item_a_person_has_in_hand() {
  local out held
  for held in '{assignee: "Lee"}' '{state: "In Progress"}'; do
    dedupe_world "combine-held"
    jq ".\"PC-52\" += $held" "$LDIR/issues.json" > "$LDIR/i" && mv "$LDIR/i" "$LDIR/issues.json"
    out=$(drive dedupe) || fail "driver must succeed"
    assert_equals "combined PC-52" "$(jq -r '.filings.c | [.action, .issue] | join(" ")' <<<"$out")" "a strong related finding is still combined ($held)"
    assert_contains "$(issue PC-52 .description)" "Combined related finding" "with its detail ($held)"
    assert_equals 3 "$(issue PC-52 .priority)" "but the priority of an item a person has in hand is left alone ($held)"
    assert_no_regex "^issue update PC-52 .*--priority" "$LDIR/calls" "no priority write is sent ($held)"
  done
  dedupe_world "combine-released"
  jq '."PC-52".state = "Released"' "$LDIR/issues.json" > "$LDIR/i" && mv "$LDIR/i" "$LDIR/issues.json"
  out=$(drive dedupe) || fail "driver must succeed"
  assert_equals "created PC-52 0.85 " "$(jq -r '.filings.c | [.action, .near_match.issue, (.near_match.confidence | tostring), (.recurrence_of // "")] | join(" ")' <<<"$out")" "a related finding on a Released item is a new item naming it only as a near match"
  assert_contains "$(issue "$(jq -r '.filings.c.issue' <<<"$out")" .description)" "Near match (not treated as the same issue): PC-52" "its body names the Released item as a near match"
  assert_not_contains "$(issue "$(jq -r '.filings.c.issue' <<<"$out")" .description)" "Recurrence of" "and does not call it a recurrence"
  assert_equals "Released 3 A different report." "$(issue PC-52 .state) $(issue PC-52 .priority) $(issue PC-52 .description)" "the Released item is untouched"
  pass "fm-officer-linear: combining never re-prioritises an assigned or started item, and never touches a released one"
}

test_combine_treats_a_lee_assignment_from_a_linked_pr_as_unassigned() {
  local out held
  for held in 'Lee 2' 'Sam 3'; do  # assignee, expected priority: Lee's only link is the PR; someone else's assignment holds
    dedupe_world "combine-pr-link"
    jq --arg who "${held% *}" '."PC-52".assignee = $who' "$LDIR/issues.json" > "$LDIR/i" && mv "$LDIR/i" "$LDIR/issues.json"
    printf '{"PC-52": [{"sourceType": "github", "url": "https://github.com/lstutzman/PropertyCompass2/pull/9050"}]}\n' > "$FAKEBIN/linear-pr-links.json"
    out=$(drive dedupe) || fail "driver must succeed"
    assert_equals "combined PC-52" "$(jq -r '.filings.c | [.action, .issue] | join(" ")' <<<"$out")" "a strong related finding is still combined (${held% *})"
    assert_equals "${held#* }" "$(issue PC-52 .priority)" "priority after combining an item assigned to ${held% *} with a linked PR"
  done
  pass "fm-officer-linear: a Lee assignment on an item with a linked PR does not hold its priority; another person's still does"
}

# Every local-jev duplicate check is a call receipt and the filer's use of it a decision receipt
# (docs/local-jev-receipts.md), with the pick unchanged.
test_duplicate_match_resolves_to_its_canonical_item() {
  local out fp
  fp=$(printf '%s\0%s\0%s' scan job old | sha256sum | cut -d' ' -f1)
  world dup-fingerprint "$(jq -n --arg fp "$fp" '{
    "PC-60": {title: "Previously closed finding", state: "Duplicate", duplicate_of: "PC-61", description: ("Earlier evidence.\nfixture-fp:" + $fp)},
    "PC-61": {title: "Canonical report", state: "Done", priority: 3, description: "The canonical evidence."}}')"
  out=$(drive closed) || fail "driver must succeed"
  assert_equals "created PC-61" "$(jq -r '.filing | [.action, .recurrence_of] | join(" ")' <<<"$out")" "a fingerprint match on a Duplicate item is its canonical item, here closed, so a recurrence names it"
  assert_equals "Duplicate Done" "$(issue PC-60 .state) $(issue PC-61 .state)" "neither the Duplicate nor the closed canonical item is reopened"
  assert_not_contains "$(issue PC-61 .description)" "fixture-fp:$fp" "the closed canonical item is not written"
  world dup-unreadable "$(jq -n --arg fp "$fp" '{
    "PC-60": {title: "Previously closed finding", state: "Duplicate", duplicate_of: "PC-99", description: ("Earlier evidence.\nfixture-fp:" + $fp)}}')"
  out=$(drive closed) || fail "driver must succeed"
  assert_equals created "$(jq -r '.filing.action' <<<"$out")" "a Duplicate whose canonical item cannot be read is no match"
  assert_equals Duplicate "$(issue PC-60 .state)" "and it stays closed"
  dedupe_world dup-similar
  jq '."PC-51" += {state: "Duplicate", duplicate_of: "PC-54"} | . + {"PC-54": {title: "Editor crash", state: "Canceled", description: "Older save crash report."}}' \
    "$LDIR/issues.json" > "$LDIR/i" && mv "$LDIR/i" "$LDIR/issues.json"
  out=$(drive dedupe) || fail "driver must succeed"
  assert_equals "created PC-54" "$(jq -r '.filings.b | [.action, .recurrence_of] | join(" ")' <<<"$out")" "a local-jev match on a Duplicate item is judged on its canonical item"
  assert_equals "Duplicate Canceled" "$(issue PC-51 .state) $(issue PC-54 .state)" "neither is reopened"
  pass "fm-officer-linear: a Duplicate match follows its duplicate-of relation to the canonical item, and neither is reopened"
}

test_dedupe_writes_receipts() {
  local out r
  dedupe_world dedupe-receipts
  out=$(FM_JEV_RECEIPTS_DIR="$W/receipts" drive dedupe) || fail "driver must succeed"
  assert_equals "duplicate PC-51 0.91" "$(jq -r '.filings.b | [.action, .issue, (.confidence | tostring)] | join(" ")' <<<"$out")" "receipts change no pick"
  r=$(cat "$W/receipts"/*.jsonl)
  assert_equals 'true 0.91 0.85 jev.py:noul same issue true true' \
    "$(jq -r 'select(.kind == "call" and (.request.state.report_b | startswith("Older save crash")) and (.request.state.report_a | contains("duplicate-me")))
      | [.pick, .probabilities.true, .floor, .route, .request.criteria.true, (.input_hash | test("^[0-9a-f]{64}$")),
         (.caller == "officer-duplicate")] | map(tostring) | join(" ")' <<<"$r")" \
    "the duplicate's call receipt records the request as sent, the pick at the floor, and the probability"
  assert_equals 'false' "$(jq -r 'select(.kind == "call" and (.request.state.report_a | contains("edge-me"))) | .pick' <<<"$r" | sort -u)" \
    "exactly the floor is not above it, so the pick is false"
  assert_equals 'true model false null PC-51 fixture' \
    "$(jq -r --arg id "$(jq -r 'select(.kind == "call" and (.request.state.report_b | startswith("Older save crash")) and (.request.state.report_a | contains("duplicate-me"))) | .receipt_id' <<<"$r")" \
      'select(.kind == "decision" and .receipt_id == $id) | [.decision, .source, .overridden, .corrected_decision, .candidate, .officer] | map(tostring) | join(" ")' <<<"$r")" \
    "the filer's decision receipt names the option it used and the candidate item"
  assert_equals "$(jq -c 'select(.kind == "call") | .receipt_id' <<<"$r" | sort)" "$(jq -c 'select(.kind == "decision") | .receipt_id' <<<"$r" | sort)" \
    "every call receipt has exactly one decision receipt"
  pass "fm-officer-linear: every local-jev duplicate check writes a call receipt and a decision receipt, and the picks are unchanged"
}

# jev_case <scenario> <fake jev.py body or ""> [<python setup>]: asks Jev.same twice for one scenario, recording each
# decision as the filer would, and leaves the receipts in $W/receipts-<scenario>.
jev_case() {
  local body=$2
  [ -z "$body" ] || printf '%s\n' "$body" > "$W/jev-$1.py"
  FM_JEV_RECEIPTS_DIR="$W/receipts-$1" LIB="$LIB" JEV="$W/jev-$1.py" SETUP="${3:-}" python3 -I - <<'PY' || fail "jev case $1 failed"
import importlib.util, os, sys
spec = importlib.util.spec_from_file_location("lib", os.environ["LIB"])
lib = importlib.util.module_from_spec(spec)
sys.modules["lib"] = lib
spec.loader.exec_module(lib)
exec(os.environ["SETUP"])
jev = lib.Jev(os.environ["JEV"])
for n in (1, 2):
    p = jev.same("report a duplicate-me", "report b Older save crash", subject="fp-%d" % n)
    jev.decide("true" if p is not None and p > lib.JEV_SAME else "false", "fp-%d" % n, candidate="PC-51", officer="fixture")
PY
}
jev_receipts() {  # <scenario>: one line per receipt, in order
  cat "$W/receipts-$1"/*.jsonl 2>/dev/null | jq -r 'if .kind == "call" then "call \(.subject) \(.error) \(.pick)"
    else "decision \(.subject) \(.decision) \(.source) \(.overridden)" end'
}

# has_location accepts a "Location" or "Code location" Markdown heading of any level with content under it, besides the
# one-line forms; a heading with nothing under it before the next heading or the end still fails.
test_has_location_accepts_a_location_heading_with_content() {
  local out
  out=$(LIB="$LIB" python3 -I - <<'PY2'
import importlib.util, os, sys
spec = importlib.util.spec_from_file_location("lib", os.environ["LIB"])
lib = importlib.util.module_from_spec(spec)
sys.modules["lib"] = lib
spec.loader.exec_module(lib)
cases = [
    ("heading and path", "## Location\nbin/fm-officer-linear.py\n", True),
    ("code location, blank line, backticked paragraph", "Intro\n\n## Code location\n\n`bin/a.py` and `bin/b.py` hold it.\n\n## Other\nx", True),
    ("level 1 and 4, mixed case", "# LOCATION\nbin/a.py\n", True),
    ("level 4", "#### code Location\nbin/a.py", True),
    ("one-line form", "Location: bin/a.py", True),
    ("bulleted one-line form", "- **Code location:** bin/a.py", True),
    ("heading at end of text", "text\n## Location\n", False),
    ("heading then blanks to end", "## Location\n\n\n", False),
    ("heading into next heading", "## Location\n\n## Notes\nsome text", False),
    ("other heading", "## Notes\nbin/a.py", False),
    ("empty body", "", False),
]
bad = [n for n, body, want in cases if lib.has_location(body) is not want]
print("bad: " + ", ".join(bad) if bad else "ok")
PY2
)
  assert_equals "ok" "$out" "has_location heading cases"
}

# A duplicate check local-jev could not answer is recorded as a fallback or a timeout, never as a model answer
# (docs/local-jev-receipts.md), and a missing local-jev records nothing.
test_dedupe_fallbacks_write_their_source() {
  world jev-fallbacks '{}'
  jev_case unreachable 'import sys; sys.exit(3)'
  assert_equals $'call fp-1 exit 3 (unreachable) null\ndecision fp-1 false fallback:unreachable false\ndecision fp-2 false fallback:unreachable false' \
    "$(jev_receipts unreachable)" "an unreachable local-jev is one call with its error, then fingerprint-only fallbacks"
  jev_case timeout 'import time; time.sleep(5)' 'lib.JEV_TIMEOUT = 0.3'
  assert_equals $'call fp-1 TimeoutExpired null\ndecision fp-1 false timeout false\ndecision fp-2 false fallback:local-jev-down false' \
    "$(jev_receipts timeout)" "a timed-out call is a timeout, and the checks after it are local-jev-down fallbacks"
  jev_case unreadable 'print("not json")'
  assert_equals $'call fp-1 unreadable answer (exit 0) null\ndecision fp-1 false fallback:unreadable false\ncall fp-2 unreadable answer (exit 0) null\ndecision fp-2 false fallback:unreadable false' \
    "$(jev_receipts unreadable)" "an unreadable answer is a fallback each time it happens"
  jev_case cap 'import json; print(json.dumps({"type": "noul", "noul": 0.91}))' 'lib.JEV_CALLS_MAX = 1'
  assert_equals $'call fp-1 null true\ndecision fp-1 true model false\ndecision fp-2 false fallback:call-cap false' \
    "$(jev_receipts cap)" "past the call cap a check is a call-cap fallback with no call"
  jev_case missing ''
  assert_absent "$W/receipts-missing" "a missing local-jev asks nothing and records nothing"
  pass "fm-officer-linear: unreachable, timed-out, unreadable and capped duplicate checks record their fallback source, never model"
}

# A pattern merge asked of local-jev is an officer-pattern call with its decision (docs/local-jev-receipts.md).
test_pattern_merge_writes_receipts() {
  local r
  world pattern-receipts '{}'
  printf '%s\n' 'import json; print(json.dumps({"type": "noul", "noul": 0.91}))' > "$W/jev.py"
  FM_JEV_RECEIPTS_DIR="$W/receipts" LIB="$LIB" WORLD="$W" DATE="$DATE" python3 -I - <<'PY' || fail "pattern driver failed"
import importlib.util, json, os, sys
spec = importlib.util.spec_from_file_location("lib", os.environ["LIB"])
lib = importlib.util.module_from_spec(spec)
sys.modules["lib"] = lib
spec.loader.exec_module(lib)
W = os.environ["WORLD"]
officer = lib.Officer("fixture", "Fixture Officer", "Fixture", os.path.join(W, "fixture-rubric.md"), sources=("scan",), pattern_sources=("scan",))
fs = [lib.make_finding("scan", "job", k, t, t + " summary", "real", "medium", None, {}) for k, t in
      (("a", "Null reference when saving the deal"), ("b", "Null reference when saving the report"))]
store = {}
new = lib.update_patterns(officer, store, fs, lib.Jev(os.path.join(W, "jev.py")), os.environ["DATE"])
print(json.dumps({"new": new, "fps": [f["fingerprint"] for f in fs]}), file=open(os.path.join(W, "patterns.json"), "w"))
PY
  r=$(cat "$W/receipts"/*.jsonl)
  assert_equals 1 "$(jq -r '.new | length' "$W/patterns.json")" "a 0.91 local-jev match merges the second finding into the first pattern"
  assert_equals "call officer-pattern $(jq -r '.fps[1]' "$W/patterns.json") true jev.py:noul" \
    "$(jq -r 'select(.kind == "call") | "\(.kind) \(.caller) \(.subject) \(.pick) \(.route)"' <<<"$r")" \
    "the pattern check is one officer-pattern call about the new finding"
  assert_equals "true model false $(jq -r '.new[0]' "$W/patterns.json")" \
    "$(jq -r --arg id "$(jq -r 'select(.kind == "call") | .receipt_id' <<<"$r")" 'select(.kind == "decision" and .receipt_id == $id) | "\(.decision) \(.source) \(.overridden) \(.candidate)"' <<<"$r")" \
    "its decision names the pattern it merged into"
  pass "fm-officer-linear: a local-jev pattern merge writes an officer-pattern call and its decision"
}

test_found_count_is_raised_in_place_once_a_day() {
  local out
  dedupe_world found
  drive dedupe >/dev/null || fail "driver must succeed"
  assert_contains "$(issue PC-50 .description)" "Found: 2 times (first 2026-10-01, last $DATE, by fixture)" "the Found line is raised in place, first date kept"
  assert_contains "$(issue PC-50 .description)" "Tail evidence kept" "the rest of the description survives the edit"
  assert_equals 1 "$(grep -c '^Found: ' <<<"$(issue PC-50 .description)")" "there is still one Found line"
  assert_contains "$(issue PC-51 .description)" "Found: 2 times (first 2026-10-02, last $DATE, by fixture)" "a local-jev duplicate is raised too"
  assert_equals 3 "$(wc -l < "$LDIR/comments" | tr -d ' ')" "one comment per updated item"
  assert_contains "$(calls)" "issue update PC-50 --body-file" "the edit goes through issue update"
  # A second pass on the same day, with the first pass's found.json carried over, adds nothing.
  jq -n --arg d "$DATE" '{issues: {"PC-50": {count: 2, last: $d}, "PC-51": {count: 2, last: $d}}}' > "$W/found.json"
  : > "$LDIR/calls"
  out=$(drive rerun) || fail "rerun must succeed"
  assert_equals 0 "$(grep -c '^issue update\|^issue comment\|^issue create' "$LDIR/calls")" "the same day never edits or comments twice"
  assert_equals 3 "$(wc -l < "$LDIR/comments" | tr -d ' ')" "the same day adds no more comments"
  assert_equals 2 "$(jq -r '.filing.found' <<<"$out")" "the count reported is the one already raised"
  pass "fm-officer-linear: a duplicate raises the one Found line in place and comments once a day"
}

test_score_is_the_found_count_lever() {
  local out
  world score '{}'
  out=$(drive score) || fail "driver must succeed"
  assert_equals "b:1:4.0 c:3:4.0 a:1:1.0" "$(jq -r '.order | join(" ")' <<<"$out")" "weight x log2(1 + found): high 4 x 1 = 4, medium 2 x log2(4) = 4, low 1; ties by severity, highest first"
  pass "fm-officer-linear: severity weight x log2(1 + found) orders findings"
}

test_cap_overflow_is_listed_and_budget_stops_the_run() {
  local out
  world cap '{}'
  out=$(drive cap) || fail "driver must succeed"
  assert_equals "created: created: not-filed:over max-creates for this run not-filed:over max-creates for this run" "$(jq -r '.filings | join(" ")' <<<"$out")" "creates stop at the cap and the rest say why"
  assert_contains "$(jq -r '.lines[0]' <<<"$out")" "Not filed (over max-creates for this run): 2, highest score first: Distinct problem number charlie" "the digest line names the overflow"
  assert_equals 2 "$(grep -c '^issue create .*--verify' "$LDIR/calls")" "only two items were created"
  world budget '{}'
  out=$(drive budget) || fail "driver must succeed"
  assert_equals CALL_BUDGET "$(jq -r '.raised' <<<"$out")" "the call budget is raised to the caller"
  assert_equals "created failed null" "$(jq -r '.filings | map(tostring) | join(" ")' <<<"$out")" "the finding it stopped on is marked failed, not dropped"
  assert_equals 4 "$(wc -l < "$LDIR/calls" | tr -d ' ')" "four CLI calls leave one read for the team settings"
  assert_equals 1 "$(wc -l < "$FAKEBIN/linear-reads" | tr -d ' ')" "the settings read counts toward the same budget"
  pass "fm-officer-linear: the create cap and the call budget leave a named overflow"
}

test_reserved_class_becomes_one_keyed_needs_decision() {
  local out
  world reserved '{}'
  cat > "$W/fixture-rubric.md" <<'EOF'
# Fixture rubric

## Settings the code reads

- start-severities: medium, high, critical, urgent
- start-min-score: 1
- hold-classes: legal
EOF
  out=$(drive starts) || fail "driver must succeed"
  assert_equals '["Null reference when saving","Reset token not invalidated"]' "$(jq -c '.starts' <<<"$out")" "a code fix starts, whatever the title words"
  assert_equals '[["Rotate SendGrid API key","credentials"],["Update the payment refund flow","payments-billing"]]' "$(jq -c '.held' <<<"$out")" "reserved classes hold even when the rubric lists only legal"
  assert_equals 1 "$(jq '.asks | length' <<<"$out")" "one needs-decision for the run"
  assert_contains "$(jq -r '.asks[0].line' <<<"$out")" "needs-decision [key=fixture-holds-$DATE]: 2 finding(s) held for Lee" "keyed by officer and date"
  assert_contains "$(jq -r '.gaps | join("|")' <<<"$out")" "hold-classes omits payments-billing" "the omission is named and ignored"
  assert_contains "$(jq -r '.gaps | join("|")' <<<"$out")" "start-severities names urgent, which the code does not admit" "a rubric cannot widen what starts"
  assert_equals 4.0 "$(jq -r '.min' <<<"$out")" "a rubric cannot lower the start minimum"
  assert_equals '[[],[],[]]' "$(jq -c '.next_day' <<<"$out")" "an item started or held is not asked for again the next day"
  assert_contains "$(jq -r '.body' <<<"$out")" "Fixture Officer automatic start under its rubric (docs/officers/fixture-rubric.md)" "the start request names the officer and its rubric"
  assert_equals '["/home/nav","/home/nav"]' "$(jq -c '.homes' <<<"$out")" "a finding naming no repository is the officer's default project, PropertyCompass2, and goes to the Navigator"
  pass "fm-officer-linear: a reserved class is one keyed needs-decision and never starts; a rubric only narrows"
}

# The payments-billing class is matched by the action it asks for, not by a word (FLEET-604). The fixtures quote the text that
# made the 2026-12-09 digest hold FLEET-225, PC-5604 and PC-5378 as payments-billing, plus real payments and billing asks.
test_payments_billing_is_matched_by_the_action_not_the_word() {
  local out k
  out=$(LIB="$LIB" python3 -I - <<'DRIVER'
import importlib.util, json, os, sys
spec = importlib.util.spec_from_file_location("lib", os.environ["LIB"])
lib = importlib.util.module_from_spec(spec)
sys.modules["lib"] = lib
spec.loader.exec_module(lib)

def klass(title, summary=""):
    return lib.reserved_class({"title": title, "summary": summary, "location": "", "evidence": {}})

cases = {
    # the three held items: the exact text that matched, inside the rest of each description
    "FLEET-225": klass("Captain's Log re-asks a settled card when a related hold is re-filed under a new -2 key",
        "the holds captain-hold-pc-2567-money-gaps-followup-2 and captain-hold-refund-sweep-guard-2 each re-asked the settled card "
        "payments-merge-words-1125.\n\nFix: a settled card stays settled when a related hold is re-filed under a new key, with a test."),
    "PC-5604": klass("Automated findings: infrastructure (code review) part 4",
        "### infra/modules/alerts.bicep\n\n- [ ] surgeon-fp:77fea The description at line 56 says `dependencyAlertsEnabled` declares "
        "'the Stripe and Auth0 dependency failure-rate alerts' (low)\n\n### scripts/ops/verify-stripe-webhook-events.sh\n\n- [ ] surgeon-fp:2a69 "
        "Line 68 checks `enabled_events` for exact names with `index($event_type)`, so an endpoint subscribed to the wildcard `*` (low)"),
    "PC-5378": klass("manual-onboarding: screen built, OFF in production; turn-on needs Lee's word",
        "Production OFF, staging ON. Nothing is left to build to \"surface\" it; the open step is turning it on in production, which needs "
        "Lee's word (fleet rules §4a), after a flag-on end-to-end run on staging. It takes payments through Stripe, so the turn-on is a payments call."),
    # real payments and billing asks still hold
    "update-refund-flow": klass("Update the payment refund flow"),
    "fix-billing": klass("Fix billing rounding"),
    "change-payments": klass("Change payments behavior"),
    "add-direct-debit": klass("Add a direct debit option to checkout"),
    "invoice-code": klass("Rework invoice generation"),
    "stripe-webhook": klass("Stripe webhook handling drops events"),
    "billing-bug": klass("Billing bug: members are charged twice"),
    "refund-member": klass("Refund the member for the failed renewal"),
    "in-summary": klass("Bug: checkout fails", "Finding: the code needs to update the Stripe subscription before the invoice is sent."),
    # a title names the item's subject, so an identifier in it still counts (the page-check officer titles by object id alone)
    "title-id": klass("Runs: page-old stripe-billing-sync", "officer bosun: health failing. Route: page owner: fix the job."),
}
print(json.dumps(cases, sort_keys=True))
DRIVER
) || fail "classifier driver must succeed"
  assert_equals "null" "$(jq -c '."FLEET-225"' <<<"$out")" "a card id and a hold key that contain payments or refund are not a payments ask"
  assert_equals "null" "$(jq -c '."PC-5604"' <<<"$out")" "a Stripe mention in a comment-accuracy finding and a file name are not a payments ask"
  assert_equals '"production-actions"' "$(jq -c '."PC-5378"' <<<"$out")" "a production flag turn-on is a production change, not payments"
  for k in update-refund-flow fix-billing change-payments add-direct-debit invoice-code stripe-webhook billing-bug refund-member in-summary title-id; do
    assert_equals '"payments-billing"' "$(jq -c --arg k "$k" '.[$k]' <<<"$out")" "a real payments or billing ask still holds: $k"
  done
  pass "fm-officer-linear: payments-billing is matched by the action it asks for, not by a payments word in an identifier or prose"
}

test_fleet_findings_file_in_team_fleet_with_one_type_label() {
  local out
  world fleet '{}'
  out=$(drive fleet) || fail "driver must succeed"
  assert_equals created "$(jq -r '.filing.action' <<<"$out")" "the fleet finding is filed"
  assert_equals FLEET-101 "$(jq -r '.filing.issue' <<<"$out")" "a Fleet officer's finding is created in team FLEET"
  assert_equals '["Bug"]' "$(issue FLEET-101 '.labels' | jq -c .)" "with one Type label and no Source or area label"
  assert_equals null "$(issue FLEET-101 .project)" "and no Linear project"
  assert_equals FLEET-102 "$(jq -r '.repo_filing.issue' <<<"$out")" "a PropertyCompass2 officer's finding naming a fleet repository is created in team FLEET too"
  assert_equals '["Bug"]' "$(issue "$(jq -r '.repo_filing.issue' <<<"$out")" '.labels' | jq -c .)" "with its one Type label"
  assert_equals null "$(issue "$(jq -r '.repo_filing.issue' <<<"$out")" .project)" "and no Linear project"
  assert_equals "not-filed area:fleet is only for fleet work" "$(jq -r '.pc_filing | [.action, .reason] | join(" ")' <<<"$out")" "a PropertyCompass2 finding labelled area:fleet is not filed"
  assert_equals '[["Bug","scan","area:fleet"],[]]' "$(drive fleet-labels | jq -c .)" "fleet_labels still names one Type, one Source and area:fleet, and any missing label"
  assert_equals 3 "$(issue FLEET-101 .priority)" "medium is Linear priority 3"
  assert_equals null "$(issue FLEET-101 .estimate)" "estimates stay unset while the FLEET scale is disabled"
  assert_contains "$(issue FLEET-101 .description)" "Location unknown: " "a finding without a source explains the gap"
  assert_contains "$(grep '^issue create' "$LDIR/calls" | sed -n 1p)" "--dry-run" "the dry run comes first"
  assert_contains "$(grep '^issue create' "$LDIR/calls" | sed -n 2p)" "--verify" "then the verify"
  assert_equals 0 "$(grep -c -- '--project' "$LDIR/calls")" "no call names a Linear project"
  assert_equals 2 "$(grep -c '^label list --team FLEET' "$LDIR/calls")" "team FLEET's labels are read once per Filer (two Filers filed fleet work here), not once per finding"
  pass "fm-officer-linear: a fleet finding is filed in team FLEET with one Type label, dry-run then verify"
}

test_a_missing_fleet_type_label_is_not_filed() {
  local out
  world fleet-notype '{}'
  printf 'Feature\nIdea\n' > "$LDIR/labels-FLEET"
  out=$(drive fleet-and-pc) || fail "driver must succeed"
  assert_equals "not-filed label(s) not found in team FLEET: Bug" "$(jq -r '.fleet | [.action, .reason] | join(" ")' <<<"$out")" "a Type label team FLEET lacks is named and the finding is not filed"
  assert_equals 0 "$(grep -c '^issue create --team FLEET' "$LDIR/calls")" "nothing is created in team FLEET"
  pass "fm-officer-linear: a fleet finding whose Type label team FLEET lacks is reported, not filed"
}

test_a_propertycompass2_finding_is_unchanged() {
  local out pc
  world fleet-and-pc '{}'
  out=$(drive fleet-and-pc) || fail "driver must succeed"
  pc=$(jq -r '.pc.issue' <<<"$out")
  assert_equals "created PC-102" "$(jq -r '.pc | [.action, .issue] | join(" ")' <<<"$out")" "a PropertyCompass2 finding is created in team PC"
  assert_equals PC "$(issue "$pc" .team)" "in team PC"
  assert_equals '["Bug","scan","triage"]' "$(issue "$pc" '.labels' | jq -c .)" "with the labels its label_set gave"
  assert_equals null "$(issue "$pc" .project)" "and no Linear project"
  assert_equals FLEET-101 "$(jq -r '.fleet.issue' <<<"$out")" "while the fleet finding of the same run is created in team FLEET"
  assert_equals 2 "$(grep -c '^issue search .* --team PC' "$LDIR/calls")" "the PropertyCompass2 finding's fingerprint and title searches read team PC"
  assert_equals 2 "$(grep -c '^issue search .* --team FLEET' "$LDIR/calls")" "the fleet finding's fingerprint and title searches read team FLEET"
  pass "fm-officer-linear: a PropertyCompass2 finding is filed in team PC as before"
}

test_fleet_lookups_read_team_fleet() {
  local out fp
  fp=$(printf '%s\0%s\0%s' scan job single | sha256sum | cut -d' ' -f1)
  world fleet-lookup "$(jq -n --arg fp "$fp" '{
    "FLEET-73": {team: "FLEET", title: "Automated findings: tooling (fixture)", state: "Triage", description: "Bundle body"},
    "FLEET-80": {team: "FLEET", title: "A single fleet item", state: "Todo", description: ("Filed by hand.\nfixture-fp:" + $fp)},
    "PC-4753": {team: "PC", title: "Automated findings: tooling (fixture)", state: "Canceled", project: "Fleet", description: "Refiled"},
    "PC-4800": {team: "PC", title: "Automated findings: tooling (fixture)", state: "Todo", description: "A PropertyCompass2 item"},
    "PC-4801": {team: "PC", title: "Automated findings: tooling (fixture)", state: "Todo", project: "Fleet", description: "Filed before fleet work moved"}
  }')"
  out=$(drive fleet-lookup) || fail "driver must succeed"
  assert_equals '["FLEET-80",null]' "$(jq -c '.in_fleet' <<<"$out")" "a fingerprint kept in team FLEET is found there"
  assert_equals '[null,null]' "$(jq -c '.in_pc' <<<"$out")" "and not in team PC"
  assert_equals '["FLEET","FLEET","PC"]' "$(jq -c '.team_for' <<<"$out")" "team_for sends Fleet and fleet-repository work to FLEET and the rest to the Filer's team"
  assert_equals '["FLEET-73"]' "$(jq -c '.fleet_title' <<<"$out")" "an exact-title lookup for fleet work lists the open FLEET item only"
  assert_equals '["PC-4800"]' "$(jq -c '.pc_title' <<<"$out")" "one for PropertyCompass2 work lists the open team PC item that is not in the Fleet project, never the Canceled one"
  assert_equals '["PC-4800","PC-4801"]' "$(jq -c '.none_title' <<<"$out")" "with no side named it lists team PC as it did"
  assert_equals "FLEET-73 PC-4800" "$(jq -r '"\(.fleet_by_title) \(.pc_by_title)"' <<<"$out")" "open_by_title follows the same sides"
  assert_equals "exists FLEET-80" "$(jq -r '.single_filing | "\(.action) \(.issue)"' <<<"$out")" "a fleet finding whose fingerprint is in FLEET-80 is that item, not a new one"
  assert_equals 0 "$(grep -c '^issue create' "$LDIR/calls")" "and nothing is created"
  pass "fm-officer-linear: fleet duplicate, title and bundle lookups read team FLEET"
}

test_the_first_run_after_the_move_keeps_every_line_of_the_fleet_bundle() {
  local out known other
  known=$(printf '%s\0%s\0%s' scan job known | sha256sum | cut -d' ' -f1)
  other=$(printf '%s\0%s\0%s' scan job other | sha256sum | cut -d' ' -f1)
  world fleet-bundle-lane "$(jq -n --arg a "$known" --arg b "$other" '{
    "FLEET-73": {team: "FLEET", title: "Automated findings: tooling (fixture)", state: "Triage",
                 description: ("Filed by the Fixture Officer.\n\n### (no file)\n\n- [ ] fixture-fp:" + $a + " Tool A missing (low)\n- [ ] fixture-fp:" + $b + " Tool B missing (low)\nfixture-fp:0000")},
    "PC-4753": {team: "PC", title: "Automated findings: tooling (fixture)", state: "Canceled", project: "Fleet", description: "Refiled to FLEET-73"}
  }')"
  # the lane's own state, as the friction lane holds it today: one bundle on the Canceled PC item, two findings on it
  jq -n --arg a "$known" --arg b "$other" '{"bundles": {"b1": {"fp": "b1", "family": "fixture", "area": "tooling", "fleet": true, "part": 1,
      "issue": "PC-4753", "labels": ["Bug", "scan", "area:fleet"], "project": "Fleet", "sha": "old", "checked": "2026-11-01",
      "members": {($a): {"title": "Tool A missing", "file": "", "severity": "low", "state": "open"},
                  ($b): {"title": "Tool B missing", "file": "", "severity": "low", "state": "open"}}}},
    "member_of": {($a): "b1", ($b): "b1"}}' > "$W/bundles.json"
  out=$(drive fleet-bundle-lane) || fail "driver must succeed"
  assert_equals 0 "$(jq '.creates' <<<"$out")" "no item is created"
  assert_equals "bundled FLEET-73" "$(jq -r '.known | "\(.action) \(.issue)"' <<<"$out")" "the finding seen tonight moves to FLEET-73"
  assert_equals 1 "$(jq -r '.fleet_body' <<<"$out" | grep -c "fixture-fp:$other")" "the line of a finding not seen tonight is still on FLEET-73"
  assert_equals 1 "$(jq -r '.fleet_body' <<<"$out" | grep -c "fixture-fp:$known")" "and the one seen tonight is there once"
  assert_not_contains "$(jq -r '.fleet_body' <<<"$out" | grep "fixture-fp:$other")" "recurred" "the unseen finding's line carries no recurrence note"
  assert_equals Canceled "$(issue PC-4753 .state)" "the former PC item stays closed when the canonical FLEET issue already tracks the recurrence"
  assert_equals "FLEET-73 FLEET-73" "$(jq -r --arg a "$known" --arg b "$other" '"\(.saved[$a]) \(.saved[$b])"' <<<"$out")" "the lane's state now names FLEET-73 for both findings"
  pass "fm-officer-linear: the first run after the move keeps every line of the FLEET bundle"
}

test_a_fleet_bundle_continues_the_open_fleet_item() {
  local out known
  known=$(printf '%s\0%s\0%s' scan job known | sha256sum | cut -d' ' -f1)
  world fleet-bundle "$(jq -n --arg fp "$known" '{
    "FLEET-73": {team: "FLEET", title: "Automated findings: tooling (fixture)", state: "Triage",
                 description: ("Filed by the Fixture Officer.\n\n### (no file)\n\n- [ ] fixture-fp:" + $fp + " Tool A missing (low)\nfixture-fp:0000")},
    "PC-4753": {team: "PC", title: "Automated findings: tooling (fixture)", state: "Canceled", project: "Fleet", description: "Refiled to FLEET-73"}
  }')"
  out=$(drive fleet-bundle) || fail "driver must succeed"
  assert_equals "bundled FLEET-73" "$(jq -r '.known | "\(.action) \(.issue)"' <<<"$out")" "a finding already on FLEET-73 stays on it"
  assert_equals "bundled FLEET-73" "$(jq -r '.fresh | "\(.action) \(.issue)"' <<<"$out")" "a new finding is appended to FLEET-73"
  assert_equals 1 "$(jq -r '.fleet_body' <<<"$out" | grep -c "fixture-fp:$known")" "the finding already on FLEET-73 is one line there, not two"
  assert_equals 0 "$(jq '.creates' <<<"$out")" "no item is created"
  assert_equals '["FLEET-73","PC-4753"]' "$(jq -c '.ids' <<<"$out")" "and none exists besides the two seeded"
  assert_contains "$(jq -r '.fleet_body' <<<"$out")" "Tool B missing" "FLEET-73 now lists the new finding"
  assert_contains "$(jq -r '.fleet_body' <<<"$out")" "Tool A missing" "and keeps the old one"
  assert_equals "Refiled to FLEET-73" "$(jq -r '.pc_body' <<<"$out")" "the Canceled PC item is not touched"
  assert_equals 0 "$(grep -c '^issue \(create\|update\|comment\) PC-' "$LDIR/calls")" "no write reaches team PC"
  assert_equals 0 "$(grep -c -- '--team PC' <(grep -v '^label list' "$LDIR/calls"))" "and the item search and list read team FLEET only"
  pass "fm-officer-linear: a fleet bundle continues the open FLEET item of its title"
}

fleet_rubric() {
  cat > "$W/fixture-rubric.md" <<'EOF'
# Fixture rubric

## Settings the code reads

- start-severities: high, critical
EOF
}

test_fleet_finding_starts_and_patterns_go_to_the_quartermaster() {
  local out
  world fleet-start '{}'
  fleet_rubric
  out=$(drive fleet-start) || fail "driver must succeed"
  assert_equals '["/home/qm","",true]' "$(jq -c '.starts["Bosun backup check crashes"]' <<<"$out")" "a Fleet item naming no repository keeps no repository, is Linear-only, and starts with the Quartermaster"
  assert_equals '["/home/qm","skills",false]' "$(jq -c '.starts["Skill sync drops manifest entries"]' <<<"$out")" "a finding naming a fleet repository keeps it and starts with the Quartermaster"
  assert_equals '["/home/nav","PropertyCompass2",false]' "$(jq -c '.starts["Null reference when saving"]' <<<"$out")" "a PropertyCompass2 finding still goes to the Navigator"
  assert_equals '{"Bosun backup check crashes":"FLEET","Skill sync drops manifest entries":"FLEET","Null reference when saving":"PC"}' "$(jq -c '.filed' <<<"$out")" "fleet work is filed in team FLEET; a PropertyCompass2 finding under a Fleet officer is filed in team PC"
  assert_contains "$(jq -r '.body' <<<"$out")" "word: 'Each officer should have a different rubric for what they find as work and decide to start' (Lee, main chat 2026-11-05T17:59:01Z)." "only Lee's words are inside the quotation marks"
  assert_equals '[["/home/qm","Fleet"],["/home/nav","PropertyCompass2"],["/home/qm","skills"]]' "$(jq -c '.patterns | sort_by(.project) | map([.home, .project])' <<<"$out")" "fleet patterns go to the Quartermaster, a PropertyCompass2 one to the Navigator"
  assert_equals "Anti-pattern: Bosun backup check crashes. Safe form: Add a guard." "$(jq -r '.patterns[] | select(.project == "Fleet") | .lines | join("|")' <<<"$out")" "the Fleet request carries only the Fleet pattern"
  assert_not_contains "$(jq -r '.patterns | map(select(.project != "PropertyCompass2") | .target + .body) | join(" ")' <<<"$out")" "quality-patterns.md" "a fleet pattern never goes to PropertyCompass2's quality-patterns.md"
  assert_not_contains "$(jq -r '.patterns[] | select(.project == "Fleet") | .body' <<<"$out")" "firstmate" "no repository is invented for a Fleet item"
  assert_contains "$(jq -r '.patterns[] | select(.project == "PropertyCompass2") | .target' <<<"$out")" ".claude/skills/sdlc-review/references/quality-patterns.md in PropertyCompass2" "a PropertyCompass2 pattern still targets quality-patterns.md"
  assert_equals '["project:Fleet","project:PropertyCompass2","project:skills"]' "$(jq -c '.captures' <<<"$out")" "each pattern goes to the memory tier tagged with its own project"
  pass "fm-officer-linear: Fleet and fleet-repository findings and their patterns go to the Quartermaster; PropertyCompass2 work keeps the Navigator"
}

test_pattern_lines_are_whole_recurring_and_have_a_safe_form() {
  local out
  world pattern-rules '{}'
  fleet_rubric
  out=$(drive pattern-rules) || fail "driver must succeed"
  assert_equals '[]' "$(jq -c '.d1[0]' <<<"$out")" "a first sighting (count 1) with a safe form is kept but not handed on"
  assert_equals '[]' "$(jq -c '.d1[1]' <<<"$out")" "nor is it captured"
  assert_equals '["Anti-pattern: SQL built from user input. Safe form: use parameterised queries."]' "$(jq -c '[.d2[0][] | select(startswith("Anti-pattern: SQL"))]' <<<"$out")" "a pattern is handed on the run it first recurs"
  assert_equals 'false' "$(jq '[.d2[0][], .d2[1][]] | any(contains("not stated by the source"))' <<<"$out")" "no handed-on line carries the placeholder"
  assert_equals 'false' "$(jq '[.d2[0][] | select(startswith("Anti-pattern: Dialog"))] | length > 0' <<<"$out")" "a recurring pattern with no stated fix is not handed on"
  assert_equals 'true' "$(jq '[.d2[0][], .d2[1][]] | all(test("[.]$"))' <<<"$out")" "every handed-on line ends on a full stop"
  assert_equals 'true' "$(jq '.d2[0] | map(select(startswith("Anti-pattern: Retry button"))) | length == 1 and (.[0] | test("Safe form: Catch the error and re-enable the button[.]$")) and (.[0] | test("[.] Safe form"))' <<<"$out")" "a long title is cut at a sentence or clause boundary, never mid-word"
  assert_equals '[]' "$(jq -c '.legacy_unsent[0]' <<<"$out")" "a stored clipped placeholder line is not re-sent"
  assert_equals 'true' "$(jq '.d2[0] | map(select(startswith("Anti-pattern: alpha"))) | length == 1 and (.[0] | ltrimstr("Anti-pattern: ") | split(". Safe form:")[0] | (length <= 300) and (split(" ") | all(IN("alpha","beta","gamma","delta"))))' <<<"$out")" "a long title with no sentence or clause boundary is cut at a space, never mid-word"
  local rebuilt='Anti-pattern: Dialog loses focus on close. Safe form: Restore focus to the trigger.'
  assert_equals "[\"$rebuilt\"]" "$(jq -c '.legacy_rebuilt[0]' <<<"$out")" "a rebuilt legacy line is handed on once"
  assert_equals "[\"$rebuilt\"]" "$(jq -c '.legacy_rebuilt[1]' <<<"$out")" "and captured once"
  assert_equals '[[],[]]' "$(jq -c '.legacy_again' <<<"$out")" "and not again on the next run"
  assert_equals "[\"$rebuilt\",\"2026-11-04\",\"2026-11-04\"]" "$(jq -c '[.legacy_entry.line, .legacy_entry.reported, .legacy_entry.captured]' <<<"$out")" "the legacy line is rebuilt from the next matching finding"
  pass "fm-officer-linear: pattern lines are whole sentences with a safe form, handed on only once recurring"
}

test_fleet_patterns_route_without_linear_writes() {
  local out
  world fleet-nowrite '{}'
  fleet_rubric
  out=$(drive fleet-nowrite) || fail "driver must succeed"
  assert_equals 0 "$(wc -l < "$LDIR/calls" | tr -d ' ')" "no Linear call is made"
  assert_equals '[["/home/qm","Fleet"],["/home/nav","PropertyCompass2"],["/home/qm","skills"]]' "$(jq -c '.patterns | sort_by(.project) | map([.home, .project])' <<<"$out")" "without filing, a fleet pattern still goes to the Quartermaster"
  assert_not_contains "$(jq -r '.patterns | map(select(.project != "PropertyCompass2") | .target + .body) | join(" ")' <<<"$out")" "quality-patterns.md" "and never to PropertyCompass2's quality-patterns.md"
  pass "fm-officer-linear: with --writes none a fleet officer's patterns still go to the Quartermaster"
}

test_surgeon_bundles_split_fleet_from_propertycompass2() {
  local out pc fleet
  world surgeon-clusters '{}'
  printf 'scheduled-review\ninfrastructure\n' >> "$LDIR/labels"
  out=$(drive surgeon-clusters) || fail "driver must succeed"
  pc=$(jq -r '.filings.p0[1]' <<<"$out"); fleet=$(jq -r '.filings.f0[1]' <<<"$out")
  assert_equals "bundled bundled bundled" "$(jq -r '[.filings.p0, .filings.p1, .filings.p2] | map(.[0]) | join(" ")' <<<"$out")" "PropertyCompass2 review findings are bundled"
  assert_equals 1 "$(jq -r --arg i "$pc" '[.filings | to_entries[] | select(.value[1] == $i)] | length / 3' <<<"$out")" "all three PropertyCompass2 findings share one item"
  assert_equals "bundled bundled bundled" "$(jq -r '[.filings.f0, .filings.f1, .filings.f2] | map(.[0]) | join(" ")' <<<"$out")" "fleet-repository findings are bundled too, not filed singly"
  assert_not_contains "$pc" "$fleet" "a fleet finding in the same area never joins the PropertyCompass2 bundle"
  assert_equals 2 "$(jq '.items | length' <<<"$out")" "two bundle items, one per side"
  assert_equals '{"title":"Automated findings: infrastructure (code review)","labels":["Bug","scheduled-review","infrastructure"],"project":null}' \
    "$(jq -c --arg i "$pc" '.items[$i] | {title, labels, project}' <<<"$out")" "the PropertyCompass2 bundle is titled by its feature area, with that area label and no Linear project"
  assert_equals '["infrastructure",false,1]' "$(jq -c --arg i "$pc" '.bundles[$i]' <<<"$out")" "its saved state names the area, side and part"
  assert_equals '{"labels":["Bug"],"project":null,"team":"FLEET"}' \
    "$(jq -c --arg i "$fleet" '.items[$i] | {labels, project, team}' <<<"$out")" "the fleet bundle is in team FLEET with its one Type label and no project"
  assert_not_contains "$(jq -r --arg i "$pc" '.items[$i].tail' <<<"$out")" "$(jq -r --arg i "$fleet" '.items[$i].tail' <<<"$out" | cut -d: -f2)" "with its own fingerprint"
  pass "fm-officer-linear: the Surgeon bundles fleet findings apart, in team FLEET with one Type label"
}

test_estimation_setting_is_read_from_the_team() {
  local out
  world fleet-estimates '{}'
  printf '%s\n' '[{"key":"FLEET","issueEstimationType":"linear"}]' > "$FAKEBIN/linear-teams.json"
  out=$(drive fleet) || fail "driver must succeed"
  assert_equals 1 "$(issue FLEET-101 .estimate)" "the FLEET item gets an estimate when the team enables them"
  world team-settings-missing '{}'
  printf '%s\n' '[]' > "$FAKEBIN/linear-teams.json"
  out=$(drive fleet) || fail "driver must succeed"
  assert_equals 0 "$(grep -c '^issue create' "$LDIR/calls")" "no issue is filed without the team's estimate setting"
  assert_contains "$out" "could not read Linear estimation settings for team FLEET" "the run names the missing configuration"
  pass "fm-officer-linear: estimates follow the team's live setting and an unread setting is reported"
}

test_closed_item_files_a_linked_recurrence() {
  local out state before
  for state in Done Released Canceled; do
    world "closed-$state" "$(jq -n --arg fp "$(printf '%s\0%s\0%s' scan job old | sha256sum | cut -d' ' -f1)" --arg state "$state" \
      '{"PC-60": {title: "Previously closed finding", state: $state, priority: 0, assignee: "Lee", description: ("Earlier evidence.\nfixture-fp:" + $fp)}}')"
    before=$(issue PC-60 .description)
    out=$(drive closed) || fail "driver must succeed"
    assert_equals "created PC-102 PC-60" "$(jq -r '.filing | [.action, .issue, .recurrence_of] | join(" ")' <<<"$out")" "a recurrence of the $state item is a new item naming it"
    assert_equals "$state 0" "$(issue PC-60 .state) $(issue PC-60 .priority)" "the $state item keeps its state and priority"
    assert_equals "$before" "$(issue PC-60 .description)" "and its body"
    assert_no_regex "^issue update PC-60 " "$LDIR/calls" "the $state item is never written"
    assert_contains "$(issue PC-102 .description)" "Recurrence of PC-60 (closed as $state)." "the new item names the closed one"
    assert_equals "PC-102 --related PC-60 --verify" "$(cat "$LDIR/relations")" "and is linked to it"
    out=$(drive closed) || fail "driver must succeed"
    assert_equals "exists PC-102" "$(jq -r '.filing | [.action, .issue] | join(" ")' <<<"$out")" "a repeat sighting finds the open recurrence item"
    assert_equals 1 "$(grep -c '^issue create .*--verify' "$LDIR/calls")" "and files no second one"
    assert_equals "$state 0" "$(issue PC-60 .state) $(issue PC-60 .priority)" "the $state item is still untouched"
  done
  pass "fm-officer-linear: a completed, released or canceled match is never reopened; one linked recurrence item is filed"
}

test_failed_verify_is_taken_as_written() {
  local mode out
  for mode in textappend contract; do
    world "verify-$mode" '{}'
    out=$(FAKE_VERIFY=$mode drive verify-fail) || fail "driver must succeed"
    assert_equals "created PC-101" "$(jq -r '.filing | [.action, .issue] | join(" ")' <<<"$out")" "$mode: a mismatching --verify write is recorded as created"
    assert_equals "PC-101" "$(jq -r '.ledger | to_entries[0].value' <<<"$out")" "$mode: and ledgered"
    assert_equals 1 "$(grep -c '^issue create.*--verify' "$LDIR/calls")" "$mode: and never retried"
  done
  assert_equals 0 "$(sed -n '/^issue create.*--verify/,$p' "$LDIR/calls" | grep -c -- '-fp:')" "after the mismatch the title, not the fingerprint, is what is searched after the mismatch"
  assert_contains "$(grep '^issue search' "$LDIR/calls" | tail -1)" "Lint script crashes on lint.sh" "textappend: the exact-title search ran"
  world verify-nocontract '{}'
  out=$(FAKE_VERIFY=nocontract drive verify-fail) || fail "driver must succeed"
  assert_equals "created PC-101" "$(jq -r '.filing | [.action, .issue] | join(" ")' <<<"$out")" "ok:false without an identifier: the single exact-title hit is used"
  pass "fm-officer-linear: a failed --verify write is found again by data.issue.identifier or exact title, never recorded failed"
}

test_mismatched_create_is_adopted_when_title_search_misses() {
  local out mode
  for mode in nocontract textappend; do
    world "adopt-$mode" '{}'
    out=$(FAKE_VERIFY=$mode FAKE_SEARCH_MISS=1 drive verify-fail) || fail "driver must succeed"
    assert_equals "created PC-101" "$(jq -r '.filing | [.action, .issue] | join(" ")' <<<"$out")" "$mode: full-text search misses the title, the item is still adopted and not recorded failed"
    assert_equals "PC-101" "$(jq -r '.ledger | to_entries[0].value' <<<"$out")" "$mode: and ledgered with its identifier"
    assert_equals 1 "$(grep -c '^issue create.*--verify' "$LDIR/calls")" "$mode: created once"
    assert_equals 0 "$(sed -n '/^issue create.*--verify/,$p' "$LDIR/calls" | grep -c '^issue search')" "$mode: no title lookup goes through issue search"
  done
  world adopt-cluster '{}'
  printf 'scheduled-review\ninfrastructure\n' >> "$LDIR/labels"
  out=$(FAKE_VERIFY=nocontract FAKE_SEARCH_MISS=1 drive cluster-reuse) || fail "driver must succeed"
  assert_equals "bundled:PC-101 bundled:PC-101 bundled:PC-101" "$(jq -r '.filings | map(.[0] + ":" + .[1]) | join(" ")' <<<"$out")" "a mismatched bundle create is adopted"
  out=$(FAKE_SEARCH_MISS=1 drive cluster-reuse) || fail "driver must succeed"
  assert_equals "bundled:PC-101 bundled:PC-101 bundled:PC-101" "$(jq -r '.filings | map(.[0] + ":" + .[1]) | join(" ")' <<<"$out")" "the next run (ledger lost) updates that item"
  assert_equals '["PC-101"]' "$(jq -c '.ids' <<<"$out")" "and creates nothing new"
  assert_equals 1 "$(grep -c '^issue create.*--verify' "$LDIR/calls")" "so only the first run ever created"
  pass "fm-officer-linear: a create that mismatches and whose title full-text search misses is adopted, then updated, never recreated"
}

test_a_create_the_tool_wrote_twice_is_adopted_once() {
  local out
  world double '{}'
  printf 'scheduled-review\ninfrastructure\n' >> "$LDIR/labels"
  out=$(FAKE_VERIFY=nocontract FAKE_SEARCH_MISS=1 FAKE_DOUBLE=1 drive cluster-reuse) || fail "driver must succeed"
  assert_equals "bundled:PC-101 bundled:PC-101 bundled:PC-101" "$(jq -r '.filings | map(.[0] + ":" + .[1]) | join(" ")' <<<"$out")" "two same-title items from one create: the lowest is adopted, nothing is failed"
  assert_equals 1 "$(grep -c '^issue create.*--verify' "$LDIR/calls")" "and the officer sent one create"
  assert_equals 3 "$(jq '[.verify[] | select(test("1 more item\\(s\\) of this title: PC-102$"))] | length' <<<"$out")" "and every finding's filing names the extra item for a person to close"
  pass "fm-officer-linear: a create the tool wrote twice is adopted once and not recorded failed"
}

test_mismatched_creates_count_against_the_cap() {
  local out
  world cap-mismatch '{}'
  out=$(FAKE_VERIFY=nocontract FAKE_SEARCH_MISS=1 drive cap) || fail "driver must succeed"
  assert_equals "created: created: not-filed:over max-creates for this run not-filed:over max-creates for this run" "$(jq -r '.filings | join(" ")' <<<"$out")" "mismatched creates are created and count, the rest say why"
  assert_equals 2 "$(grep -c '^issue create .*--verify' "$LDIR/calls")" "so max-creates still bounds them"
  pass "fm-officer-linear: mismatched creates count against max-creates"
}

test_failed_write_is_failed_and_retried_next_run() {
  local out
  world retry '{}'
  out=$(drive retry-failed) || fail "driver must succeed"
  assert_equals "failed" "$(jq -r '.first.action' <<<"$out")" "a write that did not happen is recorded failed"
  assert_equals "created" "$(jq -r '.second.action' <<<"$out")" "and is filed on the next run, not skipped"
  assert_equals 1 "$(jq '.ledger | length' <<<"$out")" "after which it is ledgered"
  world rate '{}'
  out=$(FAKE_VERIFY=rate drive verify-fail) || fail "driver must succeed"
  assert_equals "RATE_LIMITED" "$(jq -r '.err' <<<"$out")" "a rate limit still stops the run"
  assert_equals 0 "$(sed -n '/^issue create.*--verify/,$p' "$LDIR/calls" | grep -c '^issue search')" "without any search for the item"
  assert_equals "failed" "$(jq -r '.filing.action' <<<"$out")" "and the finding is failed"
  pass "fm-officer-linear: a failed write is retried next run; the rate-limit path is unchanged"
}

test_cluster_reuses_the_oldest_open_item_of_its_title() {
  local out t='Automated findings: infrastructure (code review)'
  world cluster-reuse "$(jq -n --arg t "$t" '{"PC-70": {title: $t, state: "Todo", description: "x"}, "PC-50": {title: $t, state: "Todo", description: "x"},
    "PC-40": {title: $t, state: "Done", description: "x"}}')"
  printf 'scheduled-review\ninfrastructure\n' >> "$LDIR/labels"
  out=$(drive cluster-reuse) || fail "driver must succeed"
  assert_equals "bundled:PC-50 bundled:PC-50 bundled:PC-50" "$(jq -r '.filings | map(.[0] + ":" + .[1]) | join(" ")' <<<"$out")" "the oldest open item is reused"
  assert_equals '["PC-40","PC-50","PC-70"]' "$(jq -c '.ids' <<<"$out")" "no new bundle item is created"
  assert_equals 3 "$(jq -r '.body["PC-50"]' <<<"$out")" "the reused item carries the bundle's findings"
  assert_equals 0 "$(jq -r '.body["PC-70"] + .body["PC-40"]' <<<"$out")" "the other open item and the closed one are untouched"
  pass "fm-officer-linear: a cluster reuses the oldest open item of exactly its title"
}

test_cluster_update_mismatch_is_written_and_no_json_is_failed() {
  local out t='Automated findings: infrastructure (code review)'
  world cluster-update-mismatch "$(jq -n --arg t "$t" '{"PC-50": {title: $t, state: "Todo", description: "x"}}')"
  printf 'scheduled-review\ninfrastructure\n' >> "$LDIR/labels"
  out=$(FAKE_VERIFY=textappend drive cluster-reuse) || fail "driver must succeed"
  assert_equals "bundled:PC-50 bundled:PC-50 bundled:PC-50" "$(jq -r '.filings | map(.[0] + ":" + .[1]) | join(" ")' <<<"$out")" "a mismatching update --verify is recorded bundled"
  assert_equals 3 "$(jq -r '.body["PC-50"]' <<<"$out")" "with the bundle body written"
  assert_equals 1 "$(grep -c '^issue update PC-50.*--verify' "$LDIR/calls")" "and never retried"
  world cluster-update-nojson "$(jq -n --arg t "$t" '{"PC-50": {title: $t, state: "Todo", description: "x"}}')"
  printf 'scheduled-review\ninfrastructure\n' >> "$LDIR/labels"
  out=$(FAKE_VERIFY=nojson drive cluster-reuse) || fail "driver must succeed"
  assert_equals "failed failed failed" "$(jq -r '.filings | map(.[0]) | join(" ")' <<<"$out")" "an update that printed no JSON is failed, not taken as written"
  pass "fm-officer-linear: a mismatching bundle update counts as written; one with no JSON is failed"
}

test_cluster_never_reuses_a_same_title_item_of_the_other_project() {
  local out t='Automated findings: infrastructure (code review)'
  world cluster-cross-project "$(jq -n --arg t "$t" '{"PC-50": {title: $t, state: "Todo", project: "Fleet", description: "x"}}')"
  printf 'scheduled-review\ninfrastructure\n' >> "$LDIR/labels"
  out=$(FAKE_VERIFY=nocontract drive cluster-reuse) || fail "driver must succeed"
  assert_equals "bundled:PC-102 bundled:PC-102 bundled:PC-102" "$(jq -r '.filings | map(.[0] + ":" + .[1]) | join(" ")' <<<"$out")" "a PC bundle creates its own item, even when the create mismatches"
  assert_equals 3 "$(jq -r '.body["PC-102"]' <<<"$out")" "which carries the bundle's findings"
  assert_equals 0 "$(jq -r '.body["PC-50"]' <<<"$out")" "and the same-title Fleet item is untouched"
  assert_equals 0 "$(grep -c '^issue update PC-50' "$LDIR/calls")" "with no update sent to it"
  pass "fm-officer-linear: a PropertyCompass2 bundle never reuses a same-title Fleet item"
}

test_no_call_closes_or_deletes() {
  local all
  dedupe_world audit
  drive dedupe >/dev/null || fail "driver must succeed"
  all=$(calls)
  assert_not_contains "$all" "issue close" "nothing is closed"
  assert_not_contains "$all" "delete" "nothing is deleted"
  assert_equals 0 "$(grep '^issue update' "$LDIR/calls" | grep -c -- '--state\|label')" "an open bundle update leaves state and labels intact"
  pass "fm-officer-linear: only search, view, create, update (the Found line), comment and relation are ever called"
}

fold_world() {  # the open items an earlier Surgeon filed one by one, a component cluster, and items it must leave alone
  sfp() { printf 'review\0nightly-review\0%s' "$1" | sha256sum | cut -d' ' -f1; }
  world "${1:-fold}" "$(jq -n --arg a "$(sfp a)" --arg b "$(sfp b)" --arg c "$(sfp c)" --arg d "$(sfp d)" --arg e "$(sfp e)" --arg f "$(sfp f)" --arg g "$(sfp g)" --arg h "$(sfp h)" '
    def surgeon($src; $sev; $loc; $fp): "Filed by the Ship'"'"'s Surgeon from the 2026-11-01 \($src) results.\nWhat it is for: a finding no Linear item tracked yet, so it is not lost.\nEpic: not assigned; whoever triages this picks one.\n\nSeverity: \($sev). Source job: job.\nFound: 1 times (first 2026-11-01, last 2026-11-01, by surgeon)\nLocation: \($loc)\nsurgeon-fp:\($fp)";
    {"PC-1": {title: "Null check missing", state: "Todo", project: null, description: surgeon("nightly code review"; "medium"; "src/api/controllers/Foo.cs"; $a)},
     "PC-2": {title: "stamp duty total wrong", state: "Todo", project: null, description: surgeon("nightly E2E"; "high"; "tests/e2e/calculators/stamp.spec.ts"; $b)},
     "PC-3": {title: "Code review findings: infra bicep (infra/bicep)", state: "Todo", project: null,
              description: ("Filed by the Ship'"'"'s Surgeon from the nightly code review results.\nWhat it is for: the lower-severity code-review findings.\n\n- [ ] surgeon-fp:\($c) unpinned one (infra/bicep/a.bicep)\n- [x] surgeon-fp:\($d) fixed one (infra/bicep/b.bicep)\n- [ ] surgeon-fp:\($e) unpinned two (infra/bicep/c.bicep)\nsurgeon-fp:\($h)")},
     "PC-4": {title: "Nightly E2E run invalid: promotion blocked", state: "Todo", project: null,
              description: ("Filed by the Ship'"'"'s Surgeon from the 2026-11-01 nightly E2E results.\n\nSeverity: critical. Source job: nightly-e2e.\nPromotion-blocking: yes. No nightly E2E result can be read until this run is valid again.\nsurgeon-fp:\($f)")},
     "PC-5": {title: "Closed one", state: "Done", project: null, description: surgeon("nightly code review"; "medium"; "src/api/X.cs"; $g)},
     "PC-6": {title: "Duplicate one", state: "Duplicate", project: null, description: surgeon("nightly code review"; "medium"; "src/api/Y.cs"; $g)},
     "PC-7": {title: "Friction: waits on Lee", state: "Todo", project: "Fleet", description: "Filed by the friction officer from the 2026-11-01 friction events.\nfriction-fp:\($g)"},
     "PC-8": {title: "Members cannot log in", state: "Todo", project: null, description: "Reported by a member through support."},
     "PC-10": {title: "Nightly E2E: smoke.spec.ts › home page loads", state: "Todo", project: null, description: "The full E2E run found this test failing."},
     "PC-9": {title: "Unused variable", state: "Todo", project: null, description: surgeon("nightly code review"; "low"; "src/api/controllers/Bar.cs"; $g)}}')"
  printf 'scheduled-review\nbug-sweep\napi\ncalculators\ninfrastructure\ntesting\nImprovement\nagent\ndeveloper-tools\nflaky\n' >> "$LDIR/labels"
}

test_fold_dry_run_plans_area_bundles_and_writes_nothing() {
  local out
  fold_world
  out=$(PATH="$FAKEBIN:$PATH" LDIR="$LDIR" python3 -I "$ROOT/bin/fm-officer-surgeon.py" fold --out "$W" --now "$NOW") || fail "fold dry run must succeed: $out"
  assert_contains "$out" "Fold plan (dry run, nothing written): 4 open item(s) the Surgeon made fold into 3 area bundle(s); 5 finding(s), cap 15 a bundle." "the plan counts the items, bundles and findings"
  assert_contains "$out" "- Automated findings: api (code review): 2 finding(s) from 2 item(s) (PC-1, PC-9); 1 new bundle(s)" "single code review items fold into their area bundle"
  assert_contains "$out" "- Automated findings: infrastructure (code review): 2 finding(s) from 1 item(s) (PC-3); 1 new bundle(s)" "a component cluster's open lines fold too, its ticked line left out"
  assert_contains "$out" "- Automated findings: calculators (nightly E2E): 1 finding(s) from 1 item(s) (PC-2); 1 new bundle(s)" "a nightly E2E item folds by the feature in its spec path"
  assert_contains "$out" "- kept: PC-4 (promotion-blocking, kept single)" "an invalid nightly E2E run stays single"
  assert_contains "$out" "- Automated findings: other (friction) [Fleet]: 1 finding(s) from 1 item(s) (PC-7); 1 new bundle(s)" "the friction officer's item folds into its category bundle"
  assert_contains "$out" "- kept: PC-10 (a night roll-up or run notice, not one test; kept single)" "a fleet-app nightly item that is not one test stays single"
  assert_not_contains "$out" "PC-5" "a closed item is never folded"
  assert_not_contains "$out" "PC-6" "nor a Duplicate one"
  assert_not_contains "$out" "PC-8" "nor an item a person filed"
  assert_equals "" "$(grep -v '^label list\|^issue list\|^issue view' "$LDIR/calls")" "a dry run only reads"
  assert_equals 7 "$(grep -c '^issue view' "$LDIR/calls")" "and reads in full only the open items the automated sources filed"
  [ ! -e "$W/bundles.json" ] || fail "a dry run writes no bundle state"
  pass "fm-officer-surgeon fold: a dry run lists each area bundle's findings and items, keeps the promotion blocker single and writes nothing"
}

fold_apply() {  # [fold args...]: fold --apply in the current world; prints its output.
  PATH="$FAKEBIN:$PATH" LDIR="$LDIR" python3 -I "$ROOT/bin/fm-officer-surgeon.py" fold --out "$W" --friction-out "$W/friction" --page-check-out "$W/page-check" --now "$NOW" --apply "$@"
}

test_fold_apply_marks_each_item_a_duplicate_of_its_bundle() {
  local out api
  fold_world
  out=$(fold_apply) || fail "fold --apply must succeed: $out"
  api=$(jq -r 'to_entries[] | select(.value.title == "Automated findings: api (code review)") | .key' "$LDIR/issues.json")
  [ -n "$api" ] || fail "the api bundle is created"
  assert_equals "Duplicate Duplicate Duplicate Duplicate" "$(jq -r '[."PC-1", ."PC-9", ."PC-2", ."PC-3"] | map(.state) | join(" ")' "$LDIR/issues.json")" \
    "every folded item is marked Duplicate"
  assert_contains "$(cat "$LDIR/relations")" "PC-1 --duplicate-of $api --verify" "and related as a duplicate of its area bundle"
  assert_contains "$out" "- folded: PC-9 is a duplicate of $api" "the run names each fold"
  assert_equals "Todo Duplicate Todo" "$(jq -r '[."PC-4", ."PC-7", ."PC-10"] | map(.state) | join(" ")' "$LDIR/issues.json")" \
    "the promotion blocker and the roll-up stay open; the friction item folds"
  assert_equals 6 "$(jq -r '.[] | select(.title | startswith("Automated findings")) | .description' "$LDIR/issues.json" | grep -c '^- \[ \]')" \
    "every open line of the folded items is on a bundle"
  assert_not_contains "$(calls)" "delete" "nothing is deleted"
  pass "fm-officer-surgeon fold --apply: each original is related as a duplicate of its area bundle and marked Duplicate"
}

test_fold_apply_keeps_an_item_whose_findings_are_not_all_written() {
  local out
  cfp() { printf 'review\0nightly-review\0%s' "$1" | sha256sum | cut -d' ' -f1; }
  world fold-partial "$(jq -n --arg a "$(cfp a)" --arg b "$(cfp b)" '
    {"PC-1": {title: "Code review findings: mixed (src)", state: "Todo", project: null,
              description: ("Filed by the Ship'"'"'s Surgeon from the nightly code review results.\nWhat it is for: the lower-severity code-review findings.\n\n- [ ] surgeon-fp:\($a) api one (src/api/controllers/Foo.cs)\n- [ ] surgeon-fp:\($b) infra one (infra/bicep/a.bicep)")}}')"
  printf 'scheduled-review\nbug-sweep\napi\ninfrastructure\n' >> "$LDIR/labels"
  out=$(fold_apply --max-creates 1) && fail "a partial fold must exit non-zero: $out"
  assert_equals 1 "$(jq -r '[.[] | select(.title | startswith("Automated findings"))] | length' "$LDIR/issues.json")" "only one bundle fits the create cap"
  assert_contains "$out" "- not folded: PC-1 (not every finding of it is on a written bundle)" "an item with a line on no written bundle is not folded"
  assert_equals "Todo" "$(issue PC-1 .state)" "and stays open, so its unwritten line is not lost"
  [ ! -e "$LDIR/relations" ] || fail "no duplicate relation is written for it"
  pass "fm-officer-surgeon fold --apply: an item is folded only when every one of its findings is on a written bundle"
}

test_a_folded_finding_keeps_raising_its_found_count() {
  local out a
  world bundle-folded '{"PC-50": {"title": "Alpha", "description": "x", "state": "Duplicate", "labels": [], "project": null}}'
  bundle '[["a","Alpha","low","api/a.cs","api"]]' >/dev/null || fail "first run must succeed"
  a=$(printf 'scan\0job\0a' | sha256sum | cut -d' ' -f1)
  jq --arg a "$a" '.[$a] = "PC-50"' "$W/ledger.json" > "$W/l" && mv "$W/l" "$W/ledger.json"
  jq '.issues["PC-50"] = {count: 5, last: "2026-11-01"}' "$W/found.json" > "$W/f" && mv "$W/f" "$W/found.json"
  out=$(bundle '[["a","Alpha","low","api/a.cs","api"]]' RUN_DATE=2026-11-06) || fail "second run must succeed"
  assert_equals 6 "$(jq -r .found.a <<<"$out")" "a finding folded from an item found 5 times is found 6 times on its next day"
  out=$(bundle '[["a","Alpha","low","api/a.cs","api"]]' RUN_DATE=2026-11-07) || fail "third run must succeed"
  assert_equals 7 "$(jq -r .found.a <<<"$out")" "and keeps rising on the bundle"
  pass "fm-officer-linear: a finding folded off its old item keeps that item's found count and keeps raising it"
}

test_a_failed_bundle_update_is_retried_the_same_day() {
  local out
  world bundle-retry '{}'
  bundle '[["a","Alpha","low","api/a.cs","api"]]' >/dev/null || fail "first run must succeed"
  out=$(bundle '[["a","Alpha","low","api/a.cs","api"],["b","Beta","low","api/b.cs","api"]]' RUN_DATE=2026-11-06 FAKE_VERIFY=nowrite) || fail "second run must succeed"
  assert_equals failed "$(jq -r .filings.b.action <<<"$out")" "the failed update is named on the finding"
  assert_not_contains "$(body_of PC-101)" "Beta" "and the line is not on Linear yet"
  out=$(bundle '[["a","Alpha","low","api/a.cs","api"],["b","Beta","low","api/b.cs","api"]]' RUN_DATE=2026-11-06) || fail "rerun must succeed"
  assert_contains "$(body_of PC-101)" "Beta (low)" "a rerun the same day writes the line it reports as bundled"
  assert_equals "bundled PC-101" "$(jq -r '.filings.b | [.action, .issue] | join(" ")' <<<"$out")" "on the same bundle"
  pass "fm-officer-linear: a bundle whose update failed is rewritten by a rerun the same day"
}

bundle() {  # <findings json> [env...]: one bundle run in the current world; prints the result json.
  env FINDINGS="$1" "${@:2}" bash -c "$(declare -f drive); $(declare -p FAKEBIN LDIR W LIB DATE NOW); drive bundle"
}

body_of() { jq -r --arg i "$1" '.[$i].description' "$LDIR/issues.json"; }

test_a_bundle_starts_once_and_a_reserved_line_holds_it() {
  local out
  world bundle-hold '{}'
  printf '## Settings the code reads\n- start-severities: high, critical\n' > "$W/fixture-rubric.md"
  out=$(drive bundle-hold) || fail "driver must succeed"
  assert_equals '[["PC-302","Crash on login"]]' "$(jq -c .starts <<<"$out")" "a bundle starts once, however many of its findings qualify"
  assert_contains "$(jq -r .what <<<"$out")" "fix every open line of its checklist in one pull request" "and asks for the whole checklist in one pull request"
  assert_equals '[["PC-301","Rotate SendGrid API key","credentials"]]' "$(jq -c .held <<<"$out")" \
    "one reserved line holds its whole bundle, though that line is under the start score"
  assert_equals '["fixture-holds-2026-11-05"]' "$(jq -c .asks <<<"$out")" "as one keyed needs-decision"
  pass "fm-officer-linear: a bundle starts once, and a reserved line on it holds the whole bundle for Lee"
}

test_bundle_appends_to_the_open_bundle_and_starts_part_2_at_the_cap() {
  local out
  world bundle-cap '{}'
  out=$(bundle '[["a","Null check missing","medium","api/b.cs","api"],["b","Unused variable","low","api/a.cs","api"],["c","Dead branch","low","api/a.cs","api"]]' CAP=4) \
    || fail "bundle run must succeed"
  assert_equals "bundled PC-101 bundled PC-101 bundled PC-101" "$(jq -r '[.filings.a, .filings.b, .filings.c] | map(.action + " " + .issue) | join(" ")' <<<"$out")" \
    "three findings of one area go to one item"
  assert_equals "Automated findings: api (code review)" "$(issue PC-101 .title)" "the item is titled by area and source family"
  assert_equals "Bug scan triage" "$(issue PC-101 '.labels | join(" ")')" "with one Type, one Source and one area label"
  out=$(bundle '[["a","Null check missing","medium","api/b.cs","api"],["b","Unused variable","low","api/a.cs","api"],["c","Dead branch","low","api/a.cs","api"],["d","Magic number","low","api/c.cs","api"],["e","Long method","low","api/c.cs","api"]]' CAP=4 RUN_DATE=2026-11-06) \
    || fail "second bundle run must succeed"
  assert_equals "PC-101 PC-102" "$(jq -r '[.filings.d.issue, .filings.e.issue] | join(" ")' <<<"$out")" "a new finding is appended to the open bundle, and at the cap the next one opens part 2"
  assert_equals "true true false" "$(jq -r '[.filings.d.new, .filings.e.new, .filings.a.new] | map(tostring) | join(" ")' <<<"$out")" "only the appended findings are new"
  assert_equals "Automated findings: api (code review) part 2" "$(issue PC-102 .title)" "the second part names itself"
  assert_equals 2 "$(grep -c '^issue create .*--verify' "$LDIR/calls")" "two items in all, not one per finding"
  assert_contains "$(body_of PC-101)" "Open: 4 of 4" "the first part holds the cap"
  assert_equals "2 2 1" "$(jq -r '[.found.a, .found.b, .found.d] | map(tostring) | join(" ")' <<<"$out")" "each bundled finding keeps its own found count"
  out=$(bundle '[["a","Null check missing","medium","api/b.cs","api"]]' CAP=4 RUN_DATE=2026-11-07 TICK='["b"]') || fail "tick run must succeed"
  assert_contains "$(body_of PC-101)" "- [x] fixture-fp:$(printf 'scan\0job\0b' | sha256sum | cut -d' ' -f1) Unused variable (low)" "a resolved finding is ticked, not removed"
  assert_contains "$(body_of PC-101)" "Open: 3 of 4" "and frees a place"
  pass "fm-officer-linear: a new finding is appended to its area's open bundle, the cap opens part 2, and a resolved one is ticked"
}

test_bundle_groups_by_area_then_by_file() {
  local out b
  world bundle-order '{}'
  out=$(bundle '[["z","Zeta","low","ui/z.tsx","ui-ux"],["m","Mu","medium","api/m.cs","api"],["a","Alpha","low","ui/a.tsx","ui-ux"],["n","No file","low","","ui-ux"],["k","Kappa","low","api/b.cs","api"]]') \
    || fail "bundle run must succeed"
  assert_equals 2 "$(jq 'keys | length' "$LDIR/issues.json")" "one item per area"
  b=$(jq -r 'to_entries[] | select(.value.title | test("ui-ux")) | .value.description' "$LDIR/issues.json")
  assert_equals "### ui/a.tsx|### ui/z.tsx|### (no file)" "$(grep '^### ' <<<"$b" | paste -sd'|')" "within an area the lines are grouped by file, sorted, the no-file group last"
  assert_contains "$b" "Severity: low. Area: ui-ux." "the severity line names the worst open finding"
  assert_contains "$(jq -r 'to_entries[] | select(.value.title | test("api")) | .value.description' "$LDIR/issues.json")" "Severity: medium. Area: api." "per bundle"
  pass "fm-officer-linear: findings are grouped by feature area first, then by file within the area"
}

test_bundle_keeps_single_items_single() {
  local out
  world bundle-single '{}'
  out=$(bundle '[["s","Run invalid: promotion blocked","critical","e2e","testing",1],["a","Alpha","low","api/a.cs","api"]]') || fail "bundle run must succeed"
  assert_equals "created bundled" "$(jq -r '[.filings.s.action, .filings.a.action] | join(" ")' <<<"$out")" "a single finding gets its own item, a bundled one goes to the area bundle"
  assert_equals "Run invalid: promotion blocked" "$(issue "$(jq -r .filings.s.issue <<<"$out")" .title)" "titled by the finding itself"
  pass "fm-officer-linear: a finding the officer keeps single is filed alone, never bundled"
}

test_closed_bundle_is_never_reopened_and_started_parts_stay_separate() {
  local out
  world bundle-closed '{}'
  bundle '[["a","Alpha","low","api/a.cs","api"],["d","Delta","low","api/d.cs","api"]]' >/dev/null || fail "first run must succeed"
  jq '."PC-101".state = "Done"' "$LDIR/issues.json" > "$LDIR/i" && mv "$LDIR/i" "$LDIR/issues.json"
  out=$(bundle '[["a","Alpha","low","api/a.cs","api"],["d","Delta","low","api/d.cs","api"],["b","Beta","low","api/b.cs","api"]]' RUN_DATE=2026-11-06) || fail "second run must succeed"
  assert_equals "PC-102 PC-102 PC-101" "$(jq -r '[.filings.a.issue, .filings.b.issue, .filings.a.recurrence_of] | join(" ")' <<<"$out")" "the recurring and the new finding go to the next part, the recurrence naming the closed bundle"
  assert_equals "Done 3" "$(issue PC-101 .state) $(issue PC-101 .priority)" "the closed bundle keeps its state and priority"
  assert_no_regex "^issue update PC-101 " "$LDIR/calls" "the closed bundle is never written"
  assert_contains "$(body_of PC-102)" "$(line_of a) Alpha (low); recurred, was in PC-101" "the recurring line names the closed bundle"
  assert_equals "PC-102 PC-101" "$(jq -r '[.filings.d.issue, .filings.d.recurrence_of] | join(" ")' <<<"$out")" "a second recurring line of the closed bundle goes there too"
  assert_equals "PC-102 --related PC-101 --verify" "$(cat "$LDIR/relations")" "and the next part is linked to the closed bundle once"
  assert_contains "$(body_of PC-102)" "Location: api/a.cs, api/b.cs, api/d.cs" "the next part includes every code location"
  jq '."PC-102".state = "In Progress"' "$LDIR/issues.json" > "$LDIR/i" && mv "$LDIR/i" "$LDIR/issues.json"
  out=$(bundle '[["a","Alpha","low","api/a.cs","api"],["d","Delta","low","api/d.cs","api"],["b","Beta","low","api/b.cs","api"],["c","Gamma","low","api/c.cs","api"]]' RUN_DATE=2026-11-07) || fail "third run must succeed"
  assert_equals "PC-102 PC-103" "$(jq -r '[.filings.a.issue, .filings.c.issue] | join(" ")' <<<"$out")" "a repeat sighting stays on its open part, and a started part takes no new line"
  assert_equals "Automated findings: api (code review) part 3" "$(issue PC-103 .title)" "the next part keeps the existing bundle rules"
  pass "fm-officer-linear: a recurrence never reopens a closed bundle; it goes to the next part, and a started part takes no new line"
}

line_of() { printf 'fixture-fp:%s' "$(printf 'scan\0job\0%s' "$1" | sha256sum | cut -d' ' -f1)"; }

test_recurrence_leaves_a_closed_bundle_and_its_ticks_untouched() {
  local out before
  world bundle-reopen-ticks '{}'
  bundle '[["a","Alpha","low","api/a.cs","api"],["b","Beta","low","api/b.cs","api"],["c","Gamma","low","api/c.cs","api"],["d","Delta","low","api/d.cs","api"]]' >/dev/null \
    || fail "first run must succeed"
  jq '."PC-101".state = "Done"' "$LDIR/issues.json" > "$LDIR/i" && mv "$LDIR/i" "$LDIR/issues.json"
  bundle '[]' RUN_DATE=2026-11-06 TICK='["b"]' >/dev/null || fail "the run that notices the close must succeed"
  assert_equals Done "$(issue PC-101 .state)" "a resolved line alone does not reopen the closed bundle"
  bundle '[]' RUN_DATE=2026-11-07 TICK='["a"]' >/dev/null || fail "the tick run on the closed bundle must succeed"
  jq --arg c "$(line_of c)" '."PC-101".description |= gsub("- \\[ \\] " + $c; "- [x] " + $c)' "$LDIR/issues.json" > "$LDIR/i" && mv "$LDIR/i" "$LDIR/issues.json"
  before=$(body_of PC-101)
  : > "$LDIR/calls"
  out=$(bundle '[["b","Beta","low","api/b.cs","api"]]' RUN_DATE=2026-11-08) || fail "the recurrence run must succeed"
  assert_equals "Done|$before" "$(issue PC-101 .state)|$(body_of PC-101)" "the recurrence leaves the closed bundle's state and body as they were"
  assert_no_regex "^issue update PC-101 " "$LDIR/calls" "the closed bundle is never written"
  assert_equals "PC-102 PC-101" "$(jq -r '.filings.b | [.issue, .recurrence_of] | join(" ")' <<<"$out")" "the recurring finding goes to the next part, naming the closed bundle"
  assert_contains "$(body_of PC-102)" "- [ ] $(line_of b) Beta (low); recurred, was in PC-101" "as an open line"
  pass "fm-officer-linear: a recurrence leaves a closed bundle, ticks and all, untouched and opens its line on the next part"
}

test_recurrence_on_a_duplicate_bundle_goes_to_its_canonical_item() {
  local out
  world bundle-dup-single '{"PC-200": {"title": "Alpha canonical", "description": "Earlier evidence.", "state": "Done", "labels": [], "project": null}}'
  bundle '[["a","Alpha","low","api/a.cs","api"],["b","Beta","low","api/b.cs","api"]]' >/dev/null || fail "first run must succeed"
  jq '."PC-102" += {state: "Duplicate", duplicate_of: "PC-200"}' "$LDIR/issues.json" > "$LDIR/i" && mv "$LDIR/i" "$LDIR/issues.json"
  out=$(bundle '[["a","Alpha","low","api/a.cs","api"]]' RUN_DATE=2026-11-06) || fail "the recurrence run must succeed"
  assert_equals "bundled PC-200" "$(jq -r '.filings.a | [.action, .recurrence_of] | join(" ")' <<<"$out")" "a recurrence on a Duplicate bundle is a match of its canonical single item, here closed, so it goes to the next part naming it"
  assert_equals "Duplicate Done" "$(issue PC-102 .state) $(issue PC-200 .state)" "neither the Duplicate bundle nor the closed canonical item is reopened"
  world bundle-dup-bundle '{}'
  bundle '[["a","Alpha","low","api/a.cs","api"],["z","Zeta","low","ui/z.tsx","ui"]]' >/dev/null || fail "first run must succeed"
  jq '."PC-101" += {state: "Duplicate", duplicate_of: "PC-102"} | ."PC-102".state = "Done"' "$LDIR/issues.json" > "$LDIR/i" && mv "$LDIR/i" "$LDIR/issues.json"
  out=$(bundle '[["a","Alpha","low","api/a.cs","api"]]' RUN_DATE=2026-11-06) || fail "the recurrence run must succeed"
  assert_equals "bundled PC-103 PC-102" "$(jq -r '.filings.a | [.action, .issue, .recurrence_of] | join(" ")' <<<"$out")" "a recurrence on a Duplicate bundle follows its closed canonical bundle to that bundle's next part"
  assert_equals "Duplicate Done" "$(issue PC-101 .state) $(issue PC-102 .state)" "neither the Duplicate nor the closed canonical bundle is reopened"
  assert_equals "Automated findings: ui (code review) part 2" "$(issue PC-103 .title)" "the next part is the canonical bundle's"
  assert_contains "$(body_of PC-103)" "- [ ] $(line_of a) Alpha (low); recurred, was in PC-102" "and lists the recurring finding naming the closed bundle"
  assert_not_contains "$(body_of PC-102)" "$(line_of a)" "the closed canonical bundle is not written"
  local foreign
  foreign=$(printf 'Filed by the Other Officer.\n### api/x.cs\n- [ ] other-fp:%s Foreign line (low)\nother-fp:%s' "$(printf 'x%.0s' {1..64} | sha256sum | cut -d' ' -f1)" "$(printf 'y' | sha256sum | cut -d' ' -f1)")
  world bundle-dup-foreign "$(jq -n --arg d "$foreign" '{"PC-200": {title: "Automated findings: api (other review)", description: $d, state: "Done", priority: 4, labels: [], project: null}}')"
  bundle '[["a","Alpha","low","api/a.cs","api"]]' >/dev/null || fail "first run must succeed"
  jq '."PC-102" += {state: "Duplicate", duplicate_of: "PC-200"}' "$LDIR/issues.json" > "$LDIR/i" && mv "$LDIR/i" "$LDIR/issues.json"
  out=$(bundle '[["a","Alpha","low","api/a.cs","api"]]' RUN_DATE=2026-11-06) || fail "the recurrence run must succeed"
  assert_equals "bundled PC-103" "$(jq -r '.filings.a | [.action, .issue] | join(" ")' <<<"$out")" "a canonical bundle this lane does not track is no home: the recurrence is filed as usual"
  assert_equals "Duplicate|Automated findings: api (code review) part 2" "$(issue PC-102 .state)|$(issue PC-103 .title)" "in the next part, never in the Duplicate"
  assert_equals "$foreign|Done|4" "$(issue PC-200 .description)|$(issue PC-200 .state)|$(issue PC-200 .priority)" "the other lane's bundle keeps its body, markers, state and priority"
  world bundle-dup-lost '{}'
  bundle '[["a","Alpha","low","api/a.cs","api"]]' >/dev/null || fail "first run must succeed"
  jq '."PC-101" += {state: "Duplicate", duplicate_of: "PC-999"}' "$LDIR/issues.json" > "$LDIR/i" && mv "$LDIR/i" "$LDIR/issues.json"
  out=$(bundle '[["a","Alpha","low","api/a.cs","api"]]' RUN_DATE=2026-11-06) || fail "the recurrence run must succeed"
  assert_equals "bundled PC-102" "$(jq -r '.filings.a | [.action, .issue] | join(" ")' <<<"$out")" "with no readable canonical item the recurrence is filed as usual"
  assert_equals "Duplicate|Automated findings: api (code review) part 2" "$(issue PC-101 .state)|$(issue PC-102 .title)" "in the next part, never in the Duplicate"
  pass "fm-officer-linear: a recurrence on a Duplicate bundle reaches its canonical item and reopens neither"
}

test_lost_state_never_reopens_a_closed_bundle() {
  local out
  world bundle-lost-closed '{}'
  bundle '[["a","Alpha","low","api/a.cs","api"]]' >/dev/null || fail "first run must succeed"
  jq '."PC-101".state = "Canceled"' "$LDIR/issues.json" > "$LDIR/i" && mv "$LDIR/i" "$LDIR/issues.json"
  rm -f "$W/bundles.json" "$W/ledger.json"
  out=$(bundle '[["c","Gamma","low","api/c.cs","api"]]' RUN_DATE=2026-11-06) || fail "the new-finding run must succeed"
  assert_equals "PC-102" "$(jq -r .filings.c.issue <<<"$out")" "a new finding never reopens a closed bundle"
  assert_equals "Canceled|Automated findings: api (code review) part 2" "$(issue PC-101 .state)|$(issue PC-102 .title)" "it opens the next part and the closed one stays closed"
  rm -f "$W/bundles.json" "$W/ledger.json"
  out=$(bundle '[["a","Alpha","low","api/a.cs","api"],["e","Epsilon","low","api/e.cs","api"]]' RUN_DATE=2026-11-07) || fail "the recurrence run must succeed"
  assert_equals "PC-102 PC-101 PC-102" "$(jq -r '[.filings.a.issue, .filings.a.recurrence_of, .filings.e.issue] | join(" ")' <<<"$out")" "the finding the closed bundle lists goes to the open part, naming it"
  assert_equals Canceled "$(issue PC-101 .state)" "and the closed bundle stays closed"
  assert_not_contains "$(body_of PC-101)" "Epsilon" "and unwritten"
  pass "fm-officer-linear: with lost lane state, a closed bundle is never reopened, even by a finding it already lists"
}

test_bundle_lost_state_adopts_the_open_item_by_title() {
  local out
  world bundle-lost '{}'
  bundle '[["a","Alpha","low","api/a.cs","api"],["b","Beta","low","api/b.cs","api"]]' >/dev/null || fail "first run must succeed"
  rm -f "$W/bundles.json" "$W/ledger.json"
  out=$(bundle '[["c","Gamma","low","api/c.cs","api"]]' RUN_DATE=2026-11-06) || fail "second run must succeed"
  assert_equals "PC-101" "$(jq -r .filings.c.issue <<<"$out")" "the lane found its open bundle again by exact title"
  assert_equals 1 "$(grep -c '^issue create .*--verify' "$LDIR/calls")" "and created nothing new"
  assert_equals 3 "$(body_of PC-101 | grep -c '^- \[ \]')" "and kept the lines it no longer had in state"
  pass "fm-officer-linear: a lane that lost its bundle state adopts the open item by exact title and keeps its lines"
}

test_a_line_ticked_in_linear_reads_as_resolved_in_either_case() {
  local out fa fb fc
  world bundle-tick-case '{}'
  bundle '[["a","Alpha","low","api/a.cs","api"],["b","Beta","low","api/b.cs","api"],["c","Gamma","low","api/c.cs","api"]]' >/dev/null || fail "first run must succeed"
  fa=$(line_of a); fb=$(line_of b); fc=$(line_of c)
  # Linear stores a box a person ticks as [X]; a box the officer ticked stays [x]; an open one stays [ ].
  jq --arg a "$fa" --arg b "$fb" '."PC-101".description |= (gsub("- \\[ \\] " + $a; "- [X] " + $a) | gsub("- \\[ \\] " + $b; "- [x] " + $b))' "$LDIR/issues.json" > "$LDIR/i" && mv "$LDIR/i" "$LDIR/issues.json"
  rm -f "$W/bundles.json" "$W/ledger.json"
  out=$(bundle '[["d","Delta","low","api/d.cs","api"]]' RUN_DATE=2026-11-06) || fail "the run that reads the hand-ticked bundle must succeed: $out"
  assert_contains "$(body_of PC-101)" "- [x] $fa " "a line ticked as [X] is kept and read as resolved, written back in lowercase"
  assert_contains "$(body_of PC-101)" "- [x] $fb " "a line ticked as [x] is still resolved"
  assert_contains "$(body_of PC-101)" "- [ ] $fc " "an unticked line stays open"
  assert_equals 0 "$(body_of PC-101 | grep -c '\[X\]')" "no capital [X] is written back"
  pass "fm-officer-linear: a line ticked in Linear reads as resolved whether it is stored as [x] or [X]"
}

test_duplicate_items_are_closed() {
  local out fp
  fp=$(printf 'scan\0job\0a' | sha256sum | cut -d' ' -f1)
  world bundle-legacy '{"PC-5": {"title": "Alpha canonical", "description": "Earlier evidence.", "state": "Done", "labels": [], "project": null},
    "PC-7": {"title": "Alpha", "description": "x", "state": "Duplicate", "duplicate_of": "PC-5", "labels": [], "project": null}}'
  printf '{"%s": "PC-7"}\n' "$fp" > "$W/ledger.json"
  out=$(bundle '[["a","Alpha","low","api/a.cs","api"]]') || fail "bundle run must succeed"
  assert_equals "bundled PC-103 PC-5" "$(jq -r '.filings.a | [.action, .issue, .recurrence_of] | join(" ")' <<<"$out")" "a ledgered Duplicate item resolves to its canonical item, here closed, so the finding goes to its bundle naming it"
  assert_equals "Duplicate Done" "$(issue PC-7 .state) $(issue PC-5 .state)" "the Duplicate and the closed canonical item both stay closed"
  assert_equals "Earlier evidence." "$(issue PC-5 .description)" "and the canonical item is not written"
  assert_equals null "$(jq -r --arg fp "$fp" '.[$fp]' "$W/ledger.json")" "the ledger no longer names a closed item"
  world bundle-legacy-lost '{"PC-7": {"title": "Alpha", "description": "x", "state": "Duplicate", "duplicate_of": "PC-99", "labels": [], "project": null}}'
  printf '{"%s": "PC-7"}\n' "$fp" > "$W/ledger.json"
  out=$(bundle '[["a","Alpha","low","api/a.cs","api"]]') || fail "bundle run must succeed"
  assert_equals "bundled PC-102" "$(jq -r '.filings.a | [.action, .issue] | join(" ")' <<<"$out")" "an unreadable canonical item is no match, so the search goes on to the bundle"
  assert_equals Duplicate "$(issue PC-7 .state)" "and the Duplicate item stays closed"
  world bundle-dedupe-dup "$(jq -n --arg fp "$fp" '{"PC-5": {title: "Alpha canonical", description: "Earlier evidence.", state: "Canceled", labels: [], project: null},
    "PC-7": {title: "Alpha", description: ("x\nfixture-fp:" + $fp), state: "Duplicate", duplicate_of: "PC-5", labels: [], project: null}}')"
  out=$(bundle '[["a","Alpha","low","api/a.cs","api"]]') || fail "bundle run must succeed"
  assert_equals "bundled PC-5" "$(jq -r '.filings.a | [.action, .recurrence_of] | join(" ")' <<<"$out")" "a fingerprint match on a Duplicate item resolves to its canonical item"
  assert_equals "Duplicate Canceled" "$(issue PC-7 .state) $(issue PC-5 .state)" "neither is reopened"
  world dup-title '{"PC-7": {"title": "Automated findings: api (code review)", "description": "x", "state": "Duplicate", "labels": [], "project": null}}'
  out=$(bundle '[["a","Alpha","low","api/a.cs","api"]]') || fail "bundle run must succeed"
  assert_equals "PC-102" "$(jq -r .filings.a.issue <<<"$out")" "an exact-title lookup never adopts a Duplicate item"
  pass "fm-officer-linear: a Duplicate item is closed for every lookup and ledger check"
}

# ---- fold: friction, page check and fleet-app families ----

fold_more_world() {  # open friction, page-check and fleet-app items, a rolled-up night, a started test and one Lee holds
  local ffp pfp
  ffp=$(printf 'f%.0s' {1..64}); pfp=$(printf 'e%.0s' {1..64})
  world fold-more "$(jq -n --arg ffp "$ffp" --arg pfp "$pfp" '
    def e2e($id; $fp; $cls; $when): "The full E2E run found this test failing on \($when).\n\nTest: \($id)\nFingerprint: \($fp)\nProjects: chromium\nFirst error line: Error: expect(locator).toBeVisible() failed\nClassification: \($cls). Fails alone.\nRerun alone: failed (6.3 s)\nRelease-blocking: yes\nStaging: 5243caee54ca (image tree 746cb9a6), run on \($when)\nResult file: /r/\($when).md\n\nEpic: none.\nNightly E2E \($when) \\[\($fp)\\]: first failure.\nfingerprint: \($fp)";
    {"PC-20": {title: "A tool agents need is missing: tick", state: "Todo", project: "Fleet",
               description: ("Filed by the friction officer from the 2026-11-08 friction events.\nSeverity: low (friction severity 2, confidence 3). Root cause: missing-tool / tool, tick.\nfriction-fp:" + $ffp)},
     "PC-21": {title: "Runs: page-old boat-warm", state: "Todo", project: "Fleet",
               description: ("Filed by the page-check officer from the 2026-11-09T12 page check.\nSeverity: medium. Kind: page-old. Page: Runs. Object: boat-warm.\npage-check-fp:" + $pfp)},
     "PC-22": {title: "Dependency a major version behind: jsdom 30.1.3 to 31.0.0", state: "Triage", project: null,
               description: "The nightly dependency scan found that npm package **jsdom** is a major version behind: 30.1.3 in use, 31.0.0 is the newest release.\n\n* Versions in use: 30.1.3\n* Newest release: 31.0.0\n* Projects: src/Web/client\n* Dependencies page: [https://fleet.example:8743/dependencies#findings](<https://fleet.example:8743/dependencies#findings>)\n\nFingerprint: major:npm:jsdom\n\nFix state: unfixed\n\nRevision: 62b87b4977"},
     "PC-23": {title: "Dependency a major version behind: CsvHelper 33.1.0 to 34.0.0", state: "Triage", project: null,
               description: "The nightly dependency scan found that NuGet package **CsvHelper** is a major version behind: 33.1.0 in use, 34.0.0 is the newest release.\n\n* Versions in use: 33.1.0\n* Newest release: 34.0.0\n* Projects: not known\n\nFingerprint: major:nuget:CsvHelper\n\nFix state: awaiting-release\n\nRevision: 1"},
     "PC-24": {title: "Nightly E2E: calculator-stamp.spec.ts › Stamp duty › total", state: "Todo", project: null,
               description: e2e("calculator-stamp.spec.ts › Stamp duty › total"; "e2e-aaaaaaaaaaaa"; "test-defect"; "2026-11-09")},
     "PC-25": {title: "Nightly E2E: project-management.spec.ts › Projects › gantt", state: "Todo", project: null,
               description: e2e("project-management.spec.ts › Projects › gantt"; "e2e-bbbbbbbbbbbb"; "product-defect"; "2026-11-09")},
     "PC-26": {title: "Nightly E2E flaky: calculator-stamp.spec.ts › Stamp duty › band", state: "Todo", project: null,
               description: (e2e("calculator-stamp.spec.ts › Stamp duty › band"; "e2e-cccccccccccc"; "flake-under-load"; "2026-11-09") + "\nFlaky: yes (passed alone).")},
     "PC-27": {title: "Nightly E2E: 2026-11-07 mass failure (14 tests)", state: "Todo", project: null, description: "14 tests failed in the nightly run on 2026-11-07."},
     "PC-28": {title: "Nightly E2E: calculator-stamp.spec.ts › Stamp duty › Lee works on this", state: "In Progress", project: null,
               description: e2e("calculator-stamp.spec.ts › Stamp duty › Lee works on this"; "e2e-dddddddddddd"; "test-defect"; "2026-11-09")}}')"
  printf 'Improvement\nagent\nscheduled-review\ndeveloper-tools\ntesting\ncalculators\nflaky\nscheduled-review\n' >> "$LDIR/labels"
}

fold_more() {  # [fold args...]: fold in the current world with the three lane directories.
  PATH="$FAKEBIN:$PATH" LDIR="$LDIR" python3 -I "$ROOT/bin/fm-officer-surgeon.py" fold --out "$W" --friction-out "$W/friction" --page-check-out "$W/page-check" --now "$NOW" "$@"
}

# fleet_app_parse <body-file>: a Python port of fleet-app's parseBundle (bundle.ts) and nightly_linear.py parse_bundle; prints
# part, marker and one `file|fingerprint|done` row per checklist line, after checking the head ends before the first heading.
fleet_app_parse() {
  python3 -I - "$1" <<'PY'
import re, sys
desc = open(sys.argv[1]).read()
line_re, head_re = re.compile(r"^- \[( |x)\] (\S+) — (.*)$"), re.compile(r"^### (.*)$")
rows = desc.split("\n")
is_list = [bool(head_re.match(r.strip()) or line_re.match(r.strip())) for r in rows]
first = is_list.index(True)
part = re.search(r"^Part: (\d+)$", desc, re.M)
marker = [r for r in rows[:first] if r.startswith("Bundle: ")]
print("part=%s marker=%s" % (part.group(1) if part else "-", marker[0] if marker else "-"))
file = ""
for row in rows[first:]:
    h, m = head_re.match(row.strip()), line_re.match(row.strip())
    if h: file = h.group(1)
    elif m: print("%s|%s|%s" % (file, m.group(2), "done" if m.group(1) == "x" else "open"))
PY
}

test_fold_dry_run_plans_friction_page_check_and_fleet_app_bundles() {
  local out
  fold_more_world
  out=$(fold_more) || fail "fold dry run must succeed: $out"
  assert_contains "$out" "- Automated findings: tooling (friction) [Fleet]: 1 finding(s) from 1 item(s) (PC-20); 1 new bundle(s)" "a friction item folds into its category bundle"
  assert_contains "$out" "- Automated findings: Runs (page check) [Fleet]: 1 finding(s) from 1 item(s) (PC-21); 1 new bundle(s)" "a page-check item folds into its page bundle"
  assert_contains "$out" "- Automated findings: developer-tools (dependency majors): 1 finding(s) from 1 item(s) (PC-22); 1 new bundle(s)" "an unfixed dependency item folds into the dependency bundle"
  assert_contains "$out" "- Automated findings: testing (nightly E2E): 1 finding(s) from 1 item(s) (PC-25); 1 new bundle(s)" "a test whose spec names no feature goes to testing"
  assert_contains "$out" "- Automated findings: calculators (nightly E2E): 1 finding(s) from 1 item(s) (PC-24); 1 new bundle(s)" "a calculator spec goes to calculators"
  assert_contains "$out" "- Automated findings: calculators (flaky tests): 1 finding(s) from 1 item(s) (PC-26); 1 new bundle(s)" "a flaky test goes to the flaky family"
  assert_contains "$out" "- kept: PC-23 (fix state awaiting-release, kept single)" "a dependency fixed on staging stays single"
  assert_contains "$out" "- kept: PC-27 (a night roll-up or run notice, not one test; kept single)" "a night roll-up stays single"
  assert_contains "$out" "- kept: PC-28 (started, kept single)" "an item someone started stays single"
  assert_equals "" "$(grep -v '^label list\|^issue list\|^issue view' "$LDIR/calls")" "a dry run only reads"
  [ ! -e "$W/bundles.json" ] && [ ! -e "$W/friction/bundles.json" ] || fail "a dry run writes no bundle state"
  pass "fm-officer-surgeon fold: a dry run plans friction, page-check and fleet-app bundles and keeps the roll-up, started and fixed ones single"
}

test_fold_apply_writes_fleet_app_bundles_in_fleet_apps_own_format() {
  local out dep e2e body
  fold_more_world
  out=$(fold_more --apply) || fail "fold --apply must succeed: $out"
  dep=$(jq -r 'to_entries[] | select(.value.title == "Automated findings: developer-tools (dependency majors)") | .key' "$LDIR/issues.json")
  e2e=$(jq -r 'to_entries[] | select(.value.title == "Automated findings: calculators (nightly E2E)") | .key' "$LDIR/issues.json")
  [ -n "$dep" ] && [ -n "$e2e" ] || fail "the dependency and calculators bundles are created"
  jq -r --arg i "$dep" '.[$i].description' "$LDIR/issues.json" > "$W/dep.md"
  jq -r --arg i "$e2e" '.[$i].description' "$LDIR/issues.json" > "$W/e2e.md"
  body=$(fleet_app_parse "$W/dep.md")
  assert_contains "$body" "part=1 marker=Bundle: dependency-major/developer-tools" "the dependency bundle carries fleet-app's marker and part"
  assert_contains "$body" "src/Web/client|major:npm:jsdom|open" "its line sits under the project, keyed by the fingerprint fleet-app computes"
  assert_contains "$(cat "$W/dep.md")" "- [ ] major:npm:jsdom — jsdom 30.1.3 to 31.0.0 (npm)" "and reads as fleet-app's lineText writes it"
  assert_contains "$(cat "$W/dep.md")" "Dependencies page: https://fleet.example:8743/dependencies#major" "with the app address from the original"
  body=$(fleet_app_parse "$W/e2e.md")
  assert_contains "$body" "part=1 marker=Bundle: nightly-e2e/calculators/nightly-E2E" "the nightly bundle carries its marker"
  assert_contains "$body" "calculator-stamp.spec.ts|e2e-aaaaaaaaaaaa|open" "under its spec file, keyed by the e2e fingerprint"
  assert_contains "$(cat "$W/e2e.md")" "- [ ] e2e-aaaaaaaaaaaa — Stamp duty › total — test-defect: Error: expect(locator).toBeVisible() failed (first seen 2026-11-09, staging 5243caee54ca; result /r/2026-11-09.md)" "and reads as line_text writes it"
  assert_contains "$(jq -r '.[] | select(.title == "Automated findings: calculators (flaky tests)") | .description' "$LDIR/issues.json")" "Bundle: nightly-e2e/calculators/flaky-tests" "a flaky test's bundle has the flaky marker"
  assert_equals "Duplicate Duplicate Duplicate Duplicate Duplicate" "$(jq -r '[."PC-20", ."PC-21", ."PC-22", ."PC-24", ."PC-25"] | map(.state) | join(" ")' "$LDIR/issues.json")" "the folded originals are Duplicate"
  assert_equals "Triage Triage In" "$(jq -r '[."PC-23".state, ."PC-27".state, (."PC-28".state | split(" ")[0])] | join(" ")' "$LDIR/issues.json" | sed 's/Todo/Triage/g')" "the kept ones are untouched"
  assert_contains "$(cat "$LDIR/relations")" "PC-22 --duplicate-of $dep --verify" "and related to their bundle"
  assert_not_contains "$(calls)" "delete" "nothing is deleted"
  assert_equals "friction" "$(jq -r '.bundles | to_entries[0].value.family' "$W/friction/bundles.json")" "friction's bundle state is in the friction lane"
  pass "fm-officer-surgeon fold --apply: fleet-app items fold into bundles fleet-app's own parser reads, keyed by their own fingerprints"
}

test_fold_appends_to_an_existing_fleet_app_bundle_and_is_idempotent() {
  local out n
  fold_more_world
  jq '. + {"PC-30": {title: "Automated findings: calculators (nightly E2E)", state: "Todo", project: null, labels: [],
        description: "Failing and flaky tests in calculators.\n\nBundle: nightly-e2e/calculators/nightly-E2E\nPart: 1\n\n### other.spec.ts\n- [ ] e2e-111111111111 — a test (first seen 2026-11-01)\n\nPer the release runbook: keep."}}' "$LDIR/issues.json" > "$W/i" && mv "$W/i" "$LDIR/issues.json"
  out=$(fold_more --apply) || fail "fold --apply must succeed: $out"
  assert_contains "$out" "- Automated findings: calculators (nightly E2E): 1 finding(s) from 1 item(s) (PC-24); 0 new bundle(s) and appends to PC-30" "the open bundle is appended to"
  assert_equals 1 "$(jq -r '[.[] | select(.title == "Automated findings: calculators (nightly E2E)")] | length' "$LDIR/issues.json")" "no second bundle is opened"
  jq -r '."PC-30".description' "$LDIR/issues.json" > "$W/b.md"
  assert_contains "$(fleet_app_parse "$W/b.md")" "other.spec.ts|e2e-111111111111|open" "its earlier line is kept"
  assert_contains "$(fleet_app_parse "$W/b.md")" "calculator-stamp.spec.ts|e2e-aaaaaaaaaaaa|open" "and the folded test is added"
  assert_contains "$(cat "$W/b.md")" "Per the release runbook: keep." "its tail is kept as it was"
  n=$(jq 'length' "$LDIR/issues.json")
  out=$(fold_more --apply) || fail "a re-run must succeed: $out"
  assert_equals "$n" "$(jq 'length' "$LDIR/issues.json")" "a re-run creates nothing"
  pass "fm-officer-surgeon fold --apply: an open fleet-app bundle is appended to, never duplicated, and a re-run is a no-op"
}

test_fold_never_reopens_a_closed_fleet_app_bundle() {
  local out before
  fold_more_world
  jq '. + {"PC-30": {title: "Automated findings: calculators (nightly E2E)", state: "Canceled", priority: 3,
        description: "Failing tests in calculators.\n\nBundle: nightly-e2e/calculators/nightly-E2E\nPart: 1\n\n### other.spec.ts\n- [ ] e2e-111111111111 — older test"}}' \
    "$LDIR/issues.json" > "$W/i" && mv "$W/i" "$LDIR/issues.json"
  out=$(fold_more --apply) || fail "fold --apply must succeed: $out"
  assert_equals Canceled "$(issue PC-30 .state)" "a new finding never reopens a closed fleet-app bundle"
  assert_equals 1 "$(jq '[.[] | select(.title == "Automated findings: calculators (nightly E2E) part 2")] | length' "$LDIR/issues.json")" "it opens the next part"
  assert_not_contains "$(issue PC-30 .description)" "e2e-aaaaaaaaaaaa" "and the closed bundle is unchanged"
  fold_more_world
  jq '. + {"PC-30": {title: "Automated findings: calculators (nightly E2E)", state: "Done", priority: 3,
        description: "Failing tests in calculators.\n\nBundle: nightly-e2e/calculators/nightly-E2E\nPart: 1\n\n### calculator-stamp.spec.ts\n- [ ] e2e-aaaaaaaaaaaa — earlier failure\n\n### other.spec.ts\n- [x] e2e-111111111111 — older test"}}' \
    "$LDIR/issues.json" > "$W/i" && mv "$W/i" "$LDIR/issues.json"
  before=$(issue PC-30 .description)
  out=$(fold_more --apply) || fail "fold --apply must succeed: $out"
  assert_equals "Done 3" "$(issue PC-30 .state) $(issue PC-30 .priority)" "a recurring test leaves the closed bundle's state and priority alone"
  assert_equals "$before" "$(issue PC-30 .description)" "and its body"
  assert_no_regex "^issue update PC-30 " "$LDIR/calls" "the closed bundle is never written"
  jq -r '[.[] | select(.title == "Automated findings: calculators (nightly E2E) part 2")][0].description' "$LDIR/issues.json" > "$W/b.md"
  assert_contains "$(fleet_app_parse "$W/b.md")" "calculator-stamp.spec.ts|e2e-aaaaaaaaaaaa|open" "the recurring test goes on the open next part"
  pass "fm-officer-surgeon fold: a recurring test never reopens a closed fleet-app bundle; it goes on an open part"
}

test_fold_apply_without_a_lane_directory_folds_nothing_for_that_officer() {
  local out
  fold_more_world
  out=$(PATH="$FAKEBIN:$PATH" LDIR="$LDIR" python3 -I "$ROOT/bin/fm-officer-surgeon.py" fold --out "$W" --now "$NOW" --apply) && fail "a missing lane directory must exit non-zero"
  assert_contains "$out" "not folded: 1 open item(s) the friction officer made (pass --friction-out" "friction is named, not folded"
  assert_equals "Todo" "$(issue PC-20 .state)" "its item stays open"
  pass "fm-officer-surgeon fold --apply: friction and page-check items fold only with their lane directory"
}

test_fold_apply_without_a_lane_directory_passes_when_that_officer_has_no_items() {
  local out
  dup_fp_world fold-no-lane
  out=$(PATH="$FAKEBIN:$PATH" LDIR="$LDIR" python3 -I "$ROOT/bin/fm-officer-surgeon.py" fold --out "$W" --now "$NOW" --apply) || fail "no friction or page-check items, so a missing lane directory must not fail: $out"
  assert_not_contains "$out" "not folded" "nothing is reported unfolded"
  assert_equals "Duplicate Duplicate Duplicate" "$(jq -r '[."PC-1", ."PC-2", ."PC-3"] | map(.state) | join(" ")' "$LDIR/issues.json")" "the Surgeon's items still fold"
  pass "fm-officer-surgeon fold --apply: a lane with no open items needs no lane directory"
}

dup_fp_world() {  # two open Surgeon items that carry the same finding, plus a cluster line of it
  local a b
  a=$(printf 'review\0nightly-review\0%s' dup | sha256sum | cut -d' ' -f1)
  b=$(printf 'review\0nightly-review\0%s' solo | sha256sum | cut -d' ' -f1)
  world "$1" "$(jq -n --arg a "$a" --arg b "$b" '
    def surgeon($sev; $loc; $fp): "Filed by the Ship'"'"'s Surgeon from the 2026-11-01 nightly code review results.\nSeverity: \($sev). Source job: job.\nLocation: \($loc)\nsurgeon-fp:\($fp)";
    {"PC-1": {title: "Dup one", state: "Todo", project: null, description: surgeon("low"; "src/api/controllers/A.cs"; $a)},
     "PC-2": {title: "Dup one again", state: "Todo", project: null, description: surgeon("low"; "src/api/controllers/A.cs"; $a)},
     "PC-3": {title: "Solo", state: "Todo", project: null, description: surgeon("low"; "src/api/controllers/B.cs"; $b)}}')"
  printf 'scheduled-review\nbug-sweep\napi\n' >> "$LDIR/labels"
}

test_fold_queues_a_fingerprint_once_and_marks_every_item_that_carried_it() {
  local out
  dup_fp_world fold-dup
  out=$(fold_apply --bundle-cap 1) || fail "fold --apply must succeed: $out"
  assert_contains "$out" "2 finding(s)" "a finding in two items is counted once"
  assert_equals 2 "$(jq -r '.[] | select(.title | startswith("Automated findings")) | .description' "$LDIR/issues.json" | grep -c '^- \[ \]')" "and listed once across the bundles"
  assert_equals "Duplicate Duplicate Duplicate" "$(jq -r '[."PC-1", ."PC-2", ."PC-3"] | map(.state) | join(" ")' "$LDIR/issues.json")" "every item that carried it is folded"
  assert_equals "" "$(jq -r '.[] | select(.title | startswith("Automated findings")) | .description' "$LDIR/issues.json" | grep '^- \[ \]' | sort | uniq -d)" "no fingerprint is on two bundles"
  pass "fm-officer-surgeon fold --apply: a fingerprint two items carry is queued once, and both items point at its one line"
}

test_fold_rerun_rewrites_a_bundle_whose_body_differs_from_state() {
  local out api n
  dup_fp_world fold-heal
  out=$(fold_apply) || fail "first fold must succeed: $out"
  api=$(jq -r 'to_entries[] | select(.value.title == "Automated findings: api (code review)") | .key' "$LDIR/issues.json")
  # A half-written earlier run: the bundle's Linear body was changed behind the lane's back, and two items were never folded.
  jq --arg i "$api" '.[$i].description = "stale body" | ."PC-1".state = "Todo" | ."PC-2".state = "Todo"' "$LDIR/issues.json" > "$W/i" && mv "$W/i" "$LDIR/issues.json"
  jq '.folded = {} | .bundles |= map_values(.sha = "written-before-a-member-moved")' "$W/bundles.json" > "$W/b" && mv "$W/b" "$W/bundles.json"  # state moved on after the write
  n=$(jq 'length' "$LDIR/issues.json")
  out=$(fold_apply) || fail "the re-run must succeed: $out"
  assert_contains "$(jq -r --arg i "$api" '.[$i].description' "$LDIR/issues.json")" "surgeon-fp:" "the bundle is rewritten from state"
  assert_equals "$n" "$(jq 'length' "$LDIR/issues.json")" "no new bundle is created"
  assert_equals "Duplicate Duplicate" "$(jq -r '[."PC-1", ."PC-2"] | map(.state) | join(" ")' "$LDIR/issues.json")" "and the items are folded"
  pass "fm-officer-surgeon fold --apply: a re-run rewrites a bundle whose body differs from its state, then folds its items"
}

test_fold_counts_an_item_linear_already_shows_as_duplicate() {
  local out
  fold_world fold-verify
  out=$(FAKE_VERIFY=textappend fold_apply) || fail "a failed verify on a Duplicate item must not fail the fold: $out"
  assert_contains "$out" "- folded: PC-1 is a duplicate of" "an item whose state update verify failed but shows Duplicate is folded"
  assert_not_contains "$out" "not folded: PC-1" "and not reported as left"
  assert_contains "$(cat "$W/bundles.json")" '"PC-1"' "and recorded in folded"
  pass "fm-officer-surgeon fold --apply: an item Linear shows as Duplicate counts as folded despite a verify mismatch"
}

test_fold_dry_run_plans_area_bundles_and_writes_nothing
test_fold_apply_marks_each_item_a_duplicate_of_its_bundle
test_fold_apply_keeps_an_item_whose_findings_are_not_all_written
test_fold_dry_run_plans_friction_page_check_and_fleet_app_bundles
test_fold_apply_writes_fleet_app_bundles_in_fleet_apps_own_format
test_fold_appends_to_an_existing_fleet_app_bundle_and_is_idempotent
test_fold_never_reopens_a_closed_fleet_app_bundle
test_fold_apply_without_a_lane_directory_folds_nothing_for_that_officer
test_fold_apply_without_a_lane_directory_passes_when_that_officer_has_no_items
test_fold_queues_a_fingerprint_once_and_marks_every_item_that_carried_it
test_fold_rerun_rewrites_a_bundle_whose_body_differs_from_state
test_fold_counts_an_item_linear_already_shows_as_duplicate
test_a_folded_finding_keeps_raising_its_found_count
test_a_failed_bundle_update_is_retried_the_same_day
test_a_bundle_starts_once_and_a_reserved_line_holds_it
test_bundle_appends_to_the_open_bundle_and_starts_part_2_at_the_cap
test_bundle_groups_by_area_then_by_file
test_bundle_keeps_single_items_single
test_closed_bundle_is_never_reopened_and_started_parts_stay_separate
test_bundle_lost_state_adopts_the_open_item_by_title
test_a_line_ticked_in_linear_reads_as_resolved_in_either_case
test_duplicate_items_are_closed
test_recurrence_leaves_a_closed_bundle_and_its_ticks_untouched
test_lost_state_never_reopens_a_closed_bundle
test_recurrence_on_a_duplicate_bundle_goes_to_its_canonical_item
test_dedupe_exact_and_near_match
test_combine_never_reprioritises_an_item_a_person_has_in_hand
test_combine_treats_a_lee_assignment_from_a_linked_pr_as_unassigned
test_dedupe_writes_receipts
test_dedupe_fallbacks_write_their_source
test_pattern_merge_writes_receipts
test_found_count_is_raised_in_place_once_a_day
test_score_is_the_found_count_lever
test_cap_overflow_is_listed_and_budget_stops_the_run
test_reserved_class_becomes_one_keyed_needs_decision
test_payments_billing_is_matched_by_the_action_not_the_word
test_fleet_findings_file_in_team_fleet_with_one_type_label
test_a_missing_fleet_type_label_is_not_filed
test_a_propertycompass2_finding_is_unchanged
test_fleet_lookups_read_team_fleet
test_a_fleet_bundle_continues_the_open_fleet_item
test_the_first_run_after_the_move_keeps_every_line_of_the_fleet_bundle
test_fleet_finding_starts_and_patterns_go_to_the_quartermaster
test_fleet_patterns_route_without_linear_writes
test_pattern_lines_are_whole_recurring_and_have_a_safe_form
test_surgeon_bundles_split_fleet_from_propertycompass2
test_estimation_setting_is_read_from_the_team
test_closed_item_files_a_linked_recurrence
test_duplicate_match_resolves_to_its_canonical_item
test_failed_verify_is_taken_as_written
test_mismatched_create_is_adopted_when_title_search_misses
test_a_create_the_tool_wrote_twice_is_adopted_once
test_mismatched_creates_count_against_the_cap
test_failed_write_is_failed_and_retried_next_run
test_cluster_reuses_the_oldest_open_item_of_its_title
test_cluster_update_mismatch_is_written_and_no_json_is_failed
test_cluster_never_reuses_a_same_title_item_of_the_other_project
test_has_location_accepts_a_location_heading_with_content
test_no_call_closes_or_deletes
