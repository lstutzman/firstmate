#!/usr/bin/env python3
"""fm-officer-landing.py - the landing (records) officer's daily pass.

Run only through `bin/fm-officer.sh run <id>`, which owns the officer
contract; docs/configuration/officers.md "Officers" owns the registry schema.

Usage:
  fm-officer-landing.py run --facts <path|host:path|https-url> --date <YYYY-MM-DD>
                            --out <lane-dir> [--team PC] [--done-window 100]
                            [--writes corrections|none] [--max-corrections 10]
                            [--reopen-state Backlog] [--max-facts-age 36]
                            [--now <epoch>]

Landing facts come from the fleet-app landing-truth job and are never
re-collected here. Schema 2 has exactly the top-level keys schema_version,
generated_at, staging_sha, production_sha, records, and items: `records`
holds one record per PR keyed "<repo>#<pr>" (repo, pr, head_sha, merged_sha,
merged_at, on_staging, staging_deployed, on_main, main_promoted_at,
in_production, production_release, linear_ids, landed_via, and linear_state,
an object keyed by Linear id), and `items` maps each Linear id to its record
keys. Any other schema version or layout fails the run. This pass adds the officer's judgements from
those facts plus Linear:

  A1 false done      the item is Done, but a PR linked to it is merged and not
                     in production, no linked PR is merged, or no landing fact
                     names the item at all;
  B1 false not-done  every PR linked to the item is merged and in production,
                     the item has no open sub-issue (a sub-issue not Done,
                     Released, Canceled or Duplicate), no open PR names it, and
                     a linked PR closes it, but the item is not Done or Released (reported as a
                     release-path miss, never written). An item with an open
                     sub-issue, or with an open PR on GitHub whose title or
                     body names it (gh pr list --state open --search, in the
                     repositories of its linked PRs), is held, not raised: a
                     PR that reached production is one slice of it. An item
                     whose sub-issues or open PRs cannot be read is named as
                     unchecked (low), never raised as a miss. A linked PR
                     closes the item only when its title or body (gh pr view)
                     has a GitHub closing keyword (close, closes, closed, fix,
                     fixes, fixed, resolve, resolves, resolved; any case,
                     optional colon) then the item id; a title group such as
                     "(PC-1)" or a "Linear: PC-1" line only mentions it. An
                     item no linked PR closes is held, not raised: its PRs
                     are slices. The other B1: a
                     linked PR is on staging
                     while the item is still before In Staging (proposed state
                     In Staging, never written here, unchanged).

Linear's request budget is shared by the whole fleet, so Done items are read
as one paged list of at most --done-window items, and the only per-item calls
are one Linear read of each release-path-miss candidate (its sub-issues,
which the report write reuses as its re-check), one GitHub read of its open
PRs (only when it has no open sub-issue and its state has not moved), one GitHub read per linked PR for its closing keyword (only when nothing is open), and the
re-check of an item just before reopening it. All of these share one budget of five reads per allowed
correction; a miss already reported gets only its closing-keyword reads, and nothing is vetted from
stale facts.

Only production-code landing is decidable from the facts; the other kinds of
work in the audit's definition need a probe or Lee's recorded word, so an A1
with no facts is raised for a person, never acted on.

PropertyCompass2's release path (Slarti, PC-4688) writes Released; this
officer never writes Done or Released. With
--writes corrections (the default) it makes two writes:

  report  an item not Done or Released whose every linked PR is merged and in
          production, and that has no open sub-issue and no open PR naming it,
          is a miss by the release path (see B1 above; a linked PR closes it): this officer
          no longer writes Done for it. It comments once on the release-path issue
          (--release-issue, PC-4688 by default) naming the item, its PR URLs and
          the production version seen, and lists the miss in its digest. The
          same miss (item and PRs) is not commented again on a later run
          (reported-misses.json in --out);
  (Released, Linear's "Live in Production" status, is written only by the
  release path; this officer never writes or reverses it.)
  reopen  a Done item that a landing fact names, with a linked PR merged that
          never reached main (on_main false) or any release, moves to
          --reopen-state (Backlog by default, since the officer sees no live worker; In Progress is opt-in for a live one; In Staging, Done and Released
          are refused). A Done item whose PR is on main but not yet in production
          is release lag: it is reported, never written.

No Linear write is made when the facts name no production_sha or their
generated_at is missing or older than --max-facts-age hours; a stale-facts
finding is raised instead. A null or absent fact is unknown, never false.

Each correction re-checks that Linear still shows the state the facts
recorded, writes an evidence comment quoting the landing-truth record it
used, then changes the state, each through linear-axi --dry-run and then
--verify. At most --max-corrections items per run are written; a skipped
item does not count, and a run makes at most five vetting and re-check reads
per allowed correction. Every correction and skip
is also logged with that record in the findings file. It never writes In
Staging, never files an item, and leaves a Done item no fact names to a
person. --writes none writes nothing to Linear.

Outputs <date>.json and <date>.md in --out and prints
`DIGEST <date> <n-actionable> <date>.md` as its last stdout line.
"""

import argparse
import datetime
import json
import os
import re
import subprocess
import sys
import time

FACT_FIELDS = ("repo", "pr", "merged_sha", "merged_at", "on_staging", "staging_deployed",
               "on_main", "main_promoted_at", "in_production", "production_release", "landed_via")
NOT_STARTED = {"Triage", "Backlog", "Todo", "In Progress"}
CLOSED = {"Done", "Released", "Canceled", "Cancelled", "Duplicate"}
VIEWS_PER_CORRECTION = 5
TOP_KEYS = {"schema_version", "generated_at", "staging_sha", "production_sha", "records", "items"}


def load_facts(source):
    remote = re.match(r"^([A-Za-z0-9][A-Za-z0-9._@-]*):(/.*)$", source)
    if source.startswith("https://"):
        proc = subprocess.run(["curl", "-fsS", "--max-time", "30", source],
                              capture_output=True, check=False)
        if proc.returncode != 0:
            raise RuntimeError("landing facts endpoint unreachable (curl exit %d)" % proc.returncode)
        raw = proc.stdout
    elif remote:
        proc = subprocess.run(["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=15",
                               remote.group(1), "cat " + shell_quote(remote.group(2))],
                              capture_output=True, check=False)
        if proc.returncode != 0:
            raise RuntimeError("landing facts host %s unreachable (ssh exit %d)"
                               % (remote.group(1), proc.returncode))
        raw = proc.stdout
    else:
        try:
            with open(source, "rb") as fh:
                raw = fh.read()
        except OSError as exc:
            raise RuntimeError("landing facts unreadable: %s" % exc.strerror)
    try:
        doc = json.loads(raw.decode("utf-8"))
    except ValueError:
        raise RuntimeError("landing facts are not JSON")
    if not isinstance(doc, dict) or doc.get("schema_version") != 2:
        raise RuntimeError("landing facts schema_version is not 2")
    if set(doc) != TOP_KEYS:
        raise RuntimeError("landing facts top-level keys are not exactly %s" % ", ".join(sorted(TOP_KEYS)))
    records = doc["records"]
    if not isinstance(records, dict):
        raise RuntimeError("landing facts records is not an object keyed <repo>#<pr>")
    for key, rec in records.items():
        if not isinstance(rec, dict) or key != "%s#%s" % (rec.get("repo"), rec.get("pr")):
            raise RuntimeError("landing facts record %s is not keyed by its <repo>#<pr>" % key)
        if not isinstance(rec.get("linear_state"), dict):
            raise RuntimeError("landing facts record %s linear_state is not an object keyed by Linear id" % key)
    items = doc["items"]
    if not isinstance(items, dict):
        raise RuntimeError("landing facts items is not an object keyed by Linear id")
    for item, keys in items.items():
        if not isinstance(keys, list) or any(k not in records for k in keys):
            raise RuntimeError("landing facts item %s does not list record keys present in records" % item)
    return doc


def shell_quote(text):
    return "'" + text.replace("'", "'\\''") + "'"


def linear(args):
    proc = subprocess.run(["linear-axi"] + args + ["--output", "json"], env=dict(os.environ, LINEAR_JOB=os.environ.get("LINEAR_JOB") or "officer:landing"),
                          capture_output=True, check=False)
    try:
        doc = json.loads(proc.stdout.decode("utf-8"))
    except ValueError:
        raise RuntimeError("linear-axi %s returned no JSON (exit %d)" % (args[0:2], proc.returncode))
    if not doc.get("ok"):
        error = doc.get("error") or {}
        raise RuntimeError("linear-axi %s failed: %s: %s" % (
            " ".join(args[0:2]), error.get("code", "unknown"),
            str(error.get("message", ""))[:120]))
    return doc.get("data") or {}


def open_prs(repo, item):
    try:
        proc = subprocess.run(["gh", "pr", "list", "-R", repo, "--state", "open", "--search",
                               "%s in:title,body" % item, "--json", "number,url"],
                              capture_output=True, check=False, timeout=20)
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise RuntimeError("gh pr list %s failed: %s" % (repo, type(exc).__name__))
    try:
        prs = json.loads(proc.stdout.decode("utf-8")) if proc.returncode == 0 else None
    except ValueError:
        prs = None
    if not isinstance(prs, list):
        raise RuntimeError("gh pr list %s failed (exit %d)" % (repo, proc.returncode))
    return [p.get("url") or "%s#%s" % (repo, p.get("number")) for p in prs]


CLOSING = r"(?<![\w-])(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?):?[ \t]+%s(?![\w-])"


def closes_item(repo, pr, item):
    """True when the PR's title or body names the item after a GitHub closing keyword."""
    try:
        proc = subprocess.run(["gh", "pr", "view", str(pr), "-R", repo, "--json", "title,body"],
                              capture_output=True, check=False, timeout=20)
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise RuntimeError("gh pr view %s#%s failed: %s" % (repo, pr, type(exc).__name__))
    try:
        doc = json.loads(proc.stdout.decode("utf-8")) if proc.returncode == 0 else None
    except ValueError:
        doc = None
    if not isinstance(doc, dict):
        raise RuntimeError("gh pr view %s#%s failed (exit %d)" % (repo, pr, proc.returncode))
    text = "%s\n%s" % (doc.get("title") or "", doc.get("body") or "")
    return re.search(CLOSING % re.escape(item), text, re.IGNORECASE) is not None


def done_items(team, window):
    data = linear(["issue", "list", "--team", team, "--state", "Done", "--all",
                   "--max-items", str(window)])
    return sorted(i["identifier"] for i in data.get("issues") or [] if i.get("identifier"))


def open_children(current):
    """Sub-issues in a Linear view that are not closed (state unknown counts as open)."""
    return sorted(c.get("identifier") or "?" for c in (current or {}).get("subIssues") or []
                  if c.get("state") not in CLOSED)


def judge(doc, done_listed, reopen_state="Backlog", b1_checks=None):
    """Per-item landing view and findings; a pure function of its inputs.

    b1_checks maps a release-path-miss candidate to {"current": <Linear view>,
    "open_prs": [<url>], "closing": <a linked PR closes the item>} or {"error": <why it could not be read>}. None means "not vetted yet" and
    raises every candidate, which is how the candidates are found.
    """
    items = {}
    for item, keys in doc["items"].items():
        entry = items.setdefault(item, {"item": item, "states": set(), "prs": []})
        for key in keys:
            rec = doc["records"][key]
            if rec["linear_state"].get(item):
                entry["states"].add(rec["linear_state"][item])
            entry["prs"].append({k: rec.get(k) for k in FACT_FIELDS})
    findings = []
    view = []
    for item in sorted(items):
        entry = items[item]
        prs = sorted(entry["prs"], key=lambda p: (str(p.get("repo")), str(p.get("pr"))))
        states = sorted(entry["states"])
        state = states[0] if len(states) == 1 else None
        merged = [p for p in prs if p.get("merged_sha")]
        in_prod = [p for p in merged if p.get("in_production") is True]
        record = {"item": item, "linear_state": state, "linear_states_seen": states,
                  "prs": prs, "class": None, "proposed_state": None, "correction": None}
        if state is None and len(states) > 1:
            findings.append({"class": "conflict", "item": item, "severity": "medium",
                             "summary": "landing facts disagree on its Linear state: %s" % ", ".join(states)})
        elif state == "Released":
            pass  # live in production, written only by the release path: never reopened, closed or re-stated
        elif state == "Done":
            never = [p for p in merged if p.get("on_main") is False and p.get("production_release") is None]
            lag = [p for p in merged if p not in never and p.get("in_production") is False]
            unknown = [p for p in merged if p not in never and not isinstance(p.get("in_production"), bool)]
            if never:
                record["class"] = "A1"
                record["proposed_state"] = reopen_state
                record["correction"] = "reopen"
                findings.append({"class": "A1", "item": item, "severity": "high",
                                 "summary": "Done, but %s merged and never reached main or any release"
                                 % pr_list(never)})
            elif not merged:
                record["class"] = "A1"
                findings.append({"class": "A1", "item": item, "severity": "low",
                                 "summary": "Done, but no linked PR (%s) is merged; needs a probe or Lee's recorded word"
                                 % (pr_list(prs) or "none")})
            elif lag or unknown:
                record["class"] = "A1"
                parts = (["%s not yet in production (release lag)" % pr_list(lag)] if lag else []) + \
                        (["%s production status unknown" % pr_list(unknown)] if unknown else [])
                findings.append({"class": "A1", "item": item, "severity": "low",
                                 "summary": "Done, but %s; reported only" % "; ".join(parts)})
        elif state is not None and state not in CLOSED and merged:
            if len(in_prod) == len(merged) == len(prs):
                record["class"] = "B1"
                check = None if b1_checks is None else b1_checks.get(item, {"error": "not read"})
                kids = (open_children(check["current"]) + check.get("open_prs", [])) if check and "current" in check else []
                if check and "error" in check:
                    record["b1_unchecked"] = check["error"]
                    findings.append({"class": "B1", "item": item, "severity": "low",
                                     "summary": "%s, every linked PR (%s) in production, but its sub-issues and open PRs were not checked (%s); not raised as a release-path miss" % (
                                         state, pr_list(in_prod), check["error"])})
                elif kids:
                    record["b1_held"] = kids
                    record["class"] = None
                elif check and check.get("closing") is False:
                    record["b1_held"] = ["no linked PR closes it"]
                    record["class"] = None
                else:
                    record["correction"] = "report"
                    findings.append({"class": "B1", "item": item, "severity": "medium",
                                     "summary": "%s, but %s in production (%s); the release path missed it" % (
                                         state, pr_list(in_prod), releases(in_prod))})
            elif state in NOT_STARTED and any(p.get("on_staging") for p in merged):
                record["class"] = "B1"
                record["proposed_state"] = "In Staging"
                findings.append({"class": "B1", "item": item, "severity": "low",
                                 "summary": "%s, but %s merged to staging" % (
                                     state, pr_list([p for p in merged if p.get("on_staging")]))})
        view.append(record)
    for item in done_listed:
        if item not in items:
            findings.append({"class": "A1", "item": item, "severity": "low",
                             "summary": "Done with no landing fact naming it; needs a probe or Lee's recorded word"})
    rank = {"high": 0, "medium": 1, "low": 2}
    findings.sort(key=lambda f: (rank[f["severity"]], f["class"], f["item"]))
    return view, findings


def pr_list(prs):
    return ", ".join("%s#%s" % (str(p.get("repo")).split("/")[-1], p.get("pr")) for p in prs)


def releases(prs):
    found = sorted({str(p.get("production_release")) for p in prs if p.get("production_release")})
    return "release " + ", ".join(found) if found else "production release not named"


def facts_age_problem(doc, max_hours, now):
    """Why the facts cannot be written from, or None when they are fresh."""
    if not doc.get("production_sha"):
        return "landing facts name no production_sha, so production status is unknown"
    stamp = doc.get("generated_at")
    try:
        made = datetime.datetime.fromisoformat(str(stamp).replace("Z", "+00:00"))
        age = now - made.timestamp()
    except (TypeError, ValueError):
        return "landing facts generated_at is missing or unreadable (%s)" % json.dumps(stamp)
    if made.tzinfo is None:
        return "landing facts generated_at has no time zone (%s)" % stamp
    if age > max_hours * 3600:
        return "landing facts generated %s are older than %d hours" % (stamp, max_hours)
    return None


def evidence_comment(record, doc, action, to_state):
    why = "it is Done, but a linked PR is merged and never reached main or any release"
    lines = ["Landing officer correction: moving to %s because %s." % (to_state, why), "",
             "Landing-truth record used (schema %s, generated %s, production %s, staging %s):" % (
                 doc.get("schema_version"), doc.get("generated_at"),
                 doc.get("production_sha"), doc.get("staging_sha")), ""]
    for p in record["prs"]:
        lines.append("- " + ", ".join("%s=%s" % (k, json.dumps(p.get(k))) for k in FACT_FIELDS))
    return "\n".join(lines) + "\n"


def miss_signature(record):
    return sorted("%s#%s" % (p.get("repo"), p.get("pr")) for p in record["prs"])


def miss_comment(record):
    lines = ["Release-path miss: %s has every linked PR merged and in production, but is not Released." % record["item"],
             "Landing officer report; it changed nothing on the item. State seen: %s." % record["linear_state"], ""]
    for p in sorted(record["prs"], key=lambda q: (str(q.get("repo")), str(q.get("pr")))):
        lines.append("- https://github.com/%s/pull/%s, production release %s" % (
            p.get("repo"), p.get("pr"), p.get("production_release") or "not named"))
    return "\n".join(lines) + "\n"


def load_ledger(out):
    try:
        with open(os.path.join(out, "reported-misses.json"), encoding="utf-8") as fh:
            return json.load(fh)
    except (OSError, ValueError):
        return {}


def linked_pr_closes(record, item, reads, budget):
    """(whether a linked PR closes the item, reads made so far); reads stop at budget."""
    for p in record["prs"]:
        if reads >= budget:
            raise RuntimeError("re-check budget used")
        reads += 1
        if closes_item(str(p.get("repo")), p.get("pr"), item):
            return True, reads
    return False, reads


def vet_b1(view, out, budget, skip=None):
    """Read each release-path-miss candidate's sub-issues, then (when it has no
    open sub-issue and Linear still shows the state the facts recorded, so a
    report could follow) its open PRs.

    Returns ({item: check}, reads made). A miss already reported with the same
    PRs is not read again in Linear (it was checked when it was reported); only
    its linked PRs are read for a closing keyword. Reads stop at
    budget; a candidate left unread, skipped (skip names why), or whose read
    fails, is named unchecked.
    """
    reported = load_ledger(out)
    checks = {}
    reads = 0
    for record in view:
        if record["correction"] != "report":
            continue
        item = record["item"]
        if skip:
            checks[item] = {"error": skip}
            continue
        if reported.get(item) == miss_signature(record):
            try:
                closing, reads = linked_pr_closes(record, item, reads, budget)
                checks[item] = {"current": {}, "closing": closing}
            except RuntimeError as exc:
                checks[item] = {"error": str(exc)}
            continue
        repos = sorted({str(p.get("repo")) for p in record["prs"]})
        try:
            if reads >= budget:
                raise RuntimeError("re-check budget used")
            reads += 1
            current = linear(["issue", "view", item, "--sub-issues"])
            found = []
            moved = (current.get("issue") or {}).get("state") != record["linear_state"]
            if not moved and not open_children(current):
                for repo in repos:
                    if reads >= budget:
                        raise RuntimeError("re-check budget used")
                    reads += 1
                    found += open_prs(repo, item)
            check = {"current": current, "open_prs": found}
            if not moved and not open_children(current) and not found:
                check["closing"], reads = linked_pr_closes(record, item, reads, budget)
            checks[item] = check
        except RuntimeError as exc:
            checks[item] = {"error": str(exc)}
    return checks, reads


def correct_items(view, doc, out, date, max_corrections, reopen_state, release_issue="PC-4688", b1_checks=None, reads_left=None):
    """Apply the officer's write and report; returns one result per item tried.

    report: an item not Done or Released whose every linked PR is merged and in
            production (the release path missed it): one comment on
            release_issue, never repeated for the same item and PRs, no state
            change;
    reopen: a Done item a landing fact names with a linked PR merged that never
            reached main or any release; it moves to reopen_state, never In
            Staging.
    """
    results = []
    attempts = 0
    ledger = os.path.join(out, "reported-misses.json")
    reported = load_ledger(out)
    pending = [r for r in view if r["correction"]
               and not (r["correction"] == "report" and reported.get(r["item"]) == miss_signature(r))]
    if reads_left is None:
        reads_left = max_corrections * VIEWS_PER_CORRECTION
    for record in pending:
        if attempts >= max_corrections:
            break
        item = record["item"]
        action = record["correction"]
        to_state = None if action == "report" else reopen_state
        used = {"facts_generated_at": doc.get("generated_at"),
                "production_sha": doc.get("production_sha"), "prs": record["prs"]}
        try:
            current = ((b1_checks or {}).get(item) or {}).get("current") if action == "report" else None
            if not current:
                if reads_left <= 0:
                    results.append({"item": item, "action": "skipped", "to": to_state, "record": used,
                                    "reason": "re-check budget used"})
                    continue
                reads_left -= 1
                current = linear(["issue", "view", item, "--sub-issues"])
            state = (current.get("issue") or {}).get("state")
            if state != record["linear_state"]:
                results.append({"item": item, "action": "skipped", "to": to_state, "record": used,
                                "reason": "Linear now says %s" % state})
                continue
            if action == "report" and open_children(current):
                results.append({"item": item, "action": "skipped", "to": to_state, "record": used,
                                "reason": "item has open sub-issues"})
                continue
            if action == "report":
                attempts += 1
                body = os.path.join(out, ".miss-%s-%s.md" % (date, item))
                with open(body, "w", encoding="utf-8") as fh:
                    fh.write(miss_comment(record))
                try:
                    linear(["issue", "comment", release_issue, "--body-file", body, "--dry-run"])
                    linear(["issue", "comment", release_issue, "--body-file", body, "--verify"])
                finally:
                    os.remove(body)
                reported[item] = miss_signature(record)
                write_if_changed(ledger, json.dumps(reported, sort_keys=True, indent=1) + "\n")
                results.append({"item": item, "action": "reported", "to": release_issue, "record": used,
                                "reason": "release-path miss"})
                continue
            attempts += 1
            body = os.path.join(out, ".evidence-%s-%s.md" % (date, item))
            with open(body, "w", encoding="utf-8") as fh:
                fh.write(evidence_comment(record, doc, action, to_state))
            try:
                linear(["issue", "comment", item, "--body-file", body, "--dry-run"])
                linear(["issue", "comment", item, "--body-file", body, "--verify"])
            finally:
                os.remove(body)
            linear(["issue", "update", item, "--state", to_state, "--dry-run"])
            linear(["issue", "update", item, "--state", to_state, "--verify"])
            results.append({"item": item, "action": "reopened",
                            "to": to_state, "record": used, "reason": "landing-truth record"})
        except RuntimeError as exc:
            results.append({"item": item, "action": "failed", "to": to_state, "record": used,
                            "reason": str(exc)})
    return results


def render_md(doc):
    lines = ["# Landing officer digest for %s" % doc["date"], ""]
    lines.append("%d actionable finding(s); Linear writes: %s%s." % (
        doc["actionable"], doc["writes"],
        " (none made: %s)" % doc["writes_blocked"] if doc["writes_blocked"] else ""))
    lines.append("Facts generated %s; production %s; staging %s." % (
        doc["facts"]["generated_at"], doc["facts"]["production_sha"], doc["facts"]["staging_sha"]))
    lines += ["", "## Counts", ""]
    for k, n in doc["counts"].items():
        lines.append("- %s: %d" % (k, n))
    if doc["writes_done"]:
        lines += ["", "## Linear writes", ""]
        for w in doc["writes_done"]:
            lines.append("- %s: %s -> %s (%s; facts generated %s)" % (
                w["item"], w["action"], w["to"], w["reason"], w["record"]["facts_generated_at"]))
    lines += ["", "## Findings", ""]
    for f in doc["findings"]:
        lines.append("- [%s] %s %s: %s" % (f["severity"], f["class"], f["item"], f["summary"]))
    if not doc["findings"]:
        lines.append("- None.")
    return "\n".join(lines) + "\n"


def write_if_changed(path, text):
    try:
        with open(path, encoding="utf-8") as fh:
            if fh.read() == text:
                return
    except OSError:
        pass
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as fh:
        fh.write(text)
    os.replace(tmp, path)


def main(argv):
    parser = argparse.ArgumentParser(prog="fm-officer-landing.py")
    parser.add_argument("action", choices=["run"])
    parser.add_argument("--facts", required=True)
    parser.add_argument("--date", required=True)
    parser.add_argument("--out", required=True)
    parser.add_argument("--team", default="PC")
    parser.add_argument("--done-window", type=int, default=100)
    parser.add_argument("--writes", choices=["none", "corrections"], default="corrections")
    parser.add_argument("--max-corrections", type=int, default=10)
    parser.add_argument("--reopen-state", default="Backlog")
    parser.add_argument("--release-issue", default="PC-4688")
    parser.add_argument("--max-facts-age", type=int, default=36)
    parser.add_argument("--now", type=int)
    args = parser.parse_args(argv)
    if args.reopen_state in ("In Staging", "Done", "Released"):
        parser.error("--reopen-state may not be In Staging, Done or Released")
    try:
        facts = load_facts(args.facts)
        done_listed = done_items(args.team, args.done_window) if args.done_window > 0 else []
        view, findings = judge(facts, done_listed, args.reopen_state)
        stale = facts_age_problem(facts, args.max_facts_age,
                                  time.time() if args.now is None else args.now)
        budget = args.max_corrections * VIEWS_PER_CORRECTION
        b1_checks, reads = vet_b1(view, args.out, budget, "facts stale" if stale else None)
        if b1_checks:
            view, findings = judge(facts, done_listed, args.reopen_state, b1_checks)
        if stale:
            findings.insert(0, {"class": "stale-facts", "item": "-", "severity": "high",
                                "summary": stale + "; no Linear write made"})
        writes = correct_items(view, facts, args.out, args.date, args.max_corrections,
                               args.reopen_state, args.release_issue, b1_checks,
                               budget - reads) if args.writes == "corrections" and not stale else []
    except RuntimeError as exc:
        print("fm-officer-landing: %s" % exc, file=sys.stderr)
        return 1
    counts = {}
    for f in findings:
        counts[f["class"]] = counts.get(f["class"], 0) + 1
    doc = {
        "officer_role": "landing",
        "date": args.date,
        "writes": args.writes,
        "facts": {k: facts.get(k) for k in ("schema_version", "generated_at", "staging_sha", "production_sha")},
        "counts": dict(sorted(counts.items())),
        "findings": findings,
        "actionable": sum(1 for f in findings if f["severity"] in ("high", "medium")),
        "items": view,
        "writes_done": writes,
        "writes_blocked": stale if args.writes == "corrections" else None,
    }
    write_if_changed(os.path.join(args.out, args.date + ".json"),
                     json.dumps(doc, sort_keys=True, indent=1, ensure_ascii=False) + "\n")
    write_if_changed(os.path.join(args.out, args.date + ".md"), render_md(doc))
    print("DIGEST %s %d %s.md" % (args.date, doc["actionable"], args.date))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
