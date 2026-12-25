#!/usr/bin/env python3
"""fm-officer-page-check.py - the page-check officer's timed pass over the fleet app.

Run only through `bin/fm-officer.sh run <id>`, which owns the officer
contract; docs/configuration/officers.md "Page-check officer" owns the registry fields.

Usage:
  fm-officer-page-check.py run --key <YYYY-MM-DDTHH> --out <lane-dir> --app <https-url>
                               [--rules <file>] [--lee-rules <file>] [--stale-days N] [--remind-hours N]
                               [--home <dir>]... [--now <epoch>]
                               [--writes none|linear] [--team PC] [--max-creates <n>]
                               [--max-linear-calls <n>] [--rubric <file>] [--jev <jev.py>]
                               [--fm-home <dir>] [--start-home <home>=<projects>[=<role>[=<mandate>]]]...

Lee's rule is that every fleet-app page stays current without being asked.
This pass reads each page's own GET endpoint (curl, never a write) and this
home's status logs, and flags six kinds of finding, each naming the page and
the object so firstmate can route the fix (cl-keeper closes or corrects a
card, a page owner fixes a page, a commitment's owner home enforces or retires
it). It acts on nothing itself.

  standing-rule  a card or suggestion Lee is shown that a standing rule already
                 settles. Rules are lines in --rules (default this home's
                 data/captain-shared.md) of the form
                     - standing-rule <id> [repo=<name>|<name>...] /<regex>/ - <rule text>
                 whose case-insensitive regex is matched against the card's
                 words. With repo=, the rule also needs the card to name at
                 least one PR, and every PR it names (in its source, a PR URL,
                 or "<repo> PR(s) <n>" in its words, a bare PR taking the repository
                 named before it, a hyphenated repository also
                 written with a space: fleet app) to be in one of those
                 repositories; a card naming no PR or any other repository
                 does not match. Without repo=, only the regex decides. Other lines of the file are
                 ignored; a file with no rule line is a coverage note, since the check then covers nothing.
  stale-card     a shown card that is past its snooze date (a card snoozed to a
                 future date is hidden from Lee and gets no stale-card finding
                 until its snooze ends), unanswered for
                 --stale-days (a pinned card or one in the Later band, which
                 cl-keeper parks on purpose, is never aged), already answered, names a merged or closed PR
                 (read with `gh-axi api GET`, at most MAX_PR_LOOKUPS a run), or
                 whose keyed status line a later `resolved` line settled.
                 Two live-decision exceptions keep this from false-flagging:
                 * A merged PR stales a card only when the card's ask is the PR
                   itself: a merge word or ask (MERGE_RE) in its question,
                   title or id, or a question that opens with approve,
                   review or release the hold (REVIEW_RE). A card that
                   merely names a merged PR while asking for something else
                   (a Linear status, a follow-up step), or whose review or
                   hold word only describes the PR, is a live decision, and
                   so is one that asks for a production or
                   activation action without a merge word, even when worded
                   approve, review or hold: its question, title or id names
                   deploy, production or roll out (PRODUCTION_RE), its
                   question or title opens with run these, run the, install,
                   activate, enable or go live (ACTIVATION_ASK_RE), or its id
                   carries an -install, -golive, -go-live, -activate or
                   -run-these token (ACTIVATION_ID_RE).
                   A closed-unmerged PR still flags.
                 * A `resolved` line alone does not stale a card unless the
                   captain answered. Evidence is a card `answer`, or a
                   resolved line written by an answer: fm-send --resolve-key
                   ("answered: ...") or `fm-captain-hold.sh answer`
                   ("captain hold <id>: answered" or "...: released"). A
                   routing or reconcile acknowledgement (decision-sweep,
                   pending-reply, reconciled) is not evidence.
  shown-after-done  a card shown although its record is settled: the newest
                 status line over every key that maps to the card (a later
                 -2 hold reopens it) was resolved by a captain answer before
                 the card was (re)raised
                 (same evidence as stale-card; a routing resolve does not
                 count), or the app's
                 own card record for a facts source (GET
                 /api/captains-log/facts?source=bosun) is closed while the
                 page still shows it asked.
  page-old       a page whose newest publish is older than its normal cadence
                 allows (PAGES), a job on the Runs page that is failing or whose
                 latest finished run has no summary, or a page that is
                 unreachable, unreadable or never published. A page whose
                 JSON is not the expected shape is unreadable.

The pass reads current records, so --key (the scheduler's slot) only names the
run. It writes into --out: <key>.json (every open finding), <key>.md (the
digest) and state.json (when each finding was last reported). It prints
`DIGEST <key> <n> <key>.md` where n counts findings not yet reported, or
reported more than --remind-hours (default 24) ago, so an unchanged page set
does not wake firstmate every slot while a finding nobody fixed returns daily.
An unreachable app is a finding, not a failed run.

Standing commitments. Each --home keeps a register of its "from now on" promises (bin/fm-commitment.sh owns the
format, the spec grammar and the evaluation: data/standing-commitments.json). Every unretired row of every read home
is evaluated on each run, page "Standing commitments":

  commitment-unproven   high. A row rated red by fm-commitment.py rate(): an enforcement point that is missing, or is
                 `memory` or `none` with no outcome check, a verification that finds nothing, or an outcome check that fails.
                 The evidence says which part failed. A row is green only from a passing outcome check (a read-only count of
                 GitHub, Linear, git or a backlog) or a tested refusal, never because a file exists; amber (watched but
                 unproven: an unread check, or an enforcement point no test or check proves) is listed in the digest and
                 files nothing. A row of Lee's rules (kind lee-rule) lists each check's query, result and link.
  commitment-unrecorded medium. A status line from the last 48 hours in any read home whose text says "from now on",
                 "every time" or "standing" about the home's own behaviour (fm-commitment.py PHRASES: quoted spans,
                 trigger terms listed with "or", "outstanding", the Linear Standing label and a rule id do not count)
                 with no [commitment=<id>] mark naming a row in any read register. A mate's line that its parent also
                 holds in state/<mate>.status counts once, in the mate's home (commitment_findings). The finding names
                 the home, task and time, never the line's words.

Both go through the filing, digest and auto-close paths below unchanged, routed `owner home: enforce or retire the
commitment`, and never start work (neither is in START_SOURCES). The digest ends with a "Standing commitments" section
listing every row, green, amber or red, with the reason. An unreadable register is a coverage note and stops its rows' findings
from counting toward an auto-close; while any register is unread, a status line that carries a [commitment=<id>] mark is
not flagged commitment-unrecorded, because its row may be in the register that was not read.
A home's id is its folder's basename. When several --home paths share a basename (a main home and its worktree copies),
the first one passed keeps the basename, so its finding ids stay the same as copies come and go, and a
`status:<basename>` verify spec reads it. bin/fm-officer.sh passes the officer's own home first. Each later home gets the
fewest trailing path parts, joined with '-', that tell it apart; that id depends on the other homes, so a spec cannot
name a later home reliably.

Weekly report. On the first run of each ISO week (weeks begin Monday 00:00Z) the officer writes weekly-<YYYY-Www>.md into
--out: one line per rule of --lee-rules (default docs/officers/lee-rules.json) with its colour and the query, result and link
of its checks, then each read home's count of data/top-stream-overrides.log lines in the last 7 days. weekly.json is the
durable marker (the posted week, each rule's colour and the week's start requests), written last, so a restart posts nothing twice and a
run that stops early posts the week again under the same request ids and card keys. Nothing is posted, and no marker written, while
the registers were not fully read or hold none of the rules; a log that cannot be read is a coverage note and is left off the page.
A rule red now that was not red on the last posted page is work for its owner home, never a question for Lee: it becomes one start
request in the digest's `start_requests` (kind page-check-rule-red, id the rule's id), addressed to the --start-home office whose
role or home name is the rule's owner, else to --fm-home with an `unrouted` reason naming the owner (this home passes it on). Its
request id is page-check- plus 16 hex digits of a hash of the ISO week, the target home and the rule's id, so a rerun of the week,
a restart or a run that stopped before the marker makes the same id (the inbox replays it, never a second note), and the later runs of
the week send the marker's requests again, so an office that reads only the newest digest still finds them. A start needs no Linear
item and no `writes: linear`, but it needs --fm-home: without it the rule is listed as not started, a coverage note says so, and the
marker leaves it out, so the next week's page starts it. The page lists each started rule under "Work started".
Only a register row that says so is put to Lee. The row's `lee_review` field is `may-retire` or `conflicts-with-written-rule`, with
its `lee_review_note` (docs/configuration/officers.md "Page-check officer"; bin/fm-commitment.py validates it); it is never inferred
from the row's words. A red flagged rule starts nothing: all of one week's flagged newly red rules are one keyed ask in asks_for_lee,
`rule-report-<ISO week>`, with a numbered question for each (the register's note, the options and a recommendation), worded so that
yes accepts every recommendation. A home with more than OVERRIDE_LIMIT overrides in the week is one keyed ask,
`override-report-<home>-<ISO week>`, with its options and a recommendation. A green week raises neither. The digest's `weekly`
object names the page, the cards and the started rules.

Linear. With --writes linear (the registry's `writes: linear`) the officer follows the
shared officer contract (docs/officers/contract.md; bin/fm-officer-linear.py owns the
mechanics) with its rubric docs/officers/page-check-rubric.md, which owns what counts
as work, the severity of each kind and what starts. Every open finding is filed once
in team FLEET, label Bug alone (no Source, area or project there), keyed by
its id (kind, page and object), as a line on its page's bundle (docs/officers/contract.md
"Bundles"), so a finding nobody fixed raises its own found count once a day and that count
is the priority lever. A card's own words never go to Linear: the line names the card by id.
A recurring finding of a closed item never reopens it: it goes to the page's bundle naming it, under the filing contract.
A daily read-only sample reports recent FLEET and PC items missing filing fields,
within --max-linear-calls, regardless of --writes. A page-old or shown-after-done
finding whose open item exists and whose score reaches the rubric minimum gets a start
request in the digest's `start_requests` (and, for this home, a <key>.start-requests.sh
handoff), addressed to the --start-home office that dispatches the fleet repositories
(the Quartermaster), else to --fm-home; fleet-app merges stay with Slarti. A
standing-rule or stale-card finding is filed so its card is cleared and never starts a
fix. The reserved-class check judges what the started fix would change, so it reads the
finding's own kind, page, evidence and route, and the object id only when the object is
the fix target (a page or a Runs job), never a card's id or question: a finding whose
fix is in a reserved class is held as one keyed needs-decision line in `asks_for_lee`.
A page-old or shown-after-done finding is a bug in fleet code, so its bad pattern (the
kind, the page or Runs job, and the route as the safe form, with no timestamps and no
card id) is remembered once through the shared pattern memory, a repeat on another card
or day raising its count, and handed on in the digest's `patterns` and one batched
pattern-memory start request (except a failing job, route "page owner: fix the job", a stale run and not a code pattern). The officer also closes its own single items
once their finding is over (auto_close: the card settled, or the finding absent from two checks), each after one
Linear comment giving the reason (docs/officers/page-check-rubric.md "Closing its own items" owns the rules). Without writes: linear nothing is filed,
closed or started (the weekly report's rule starts above are the one exception: they need --fm-home, not Linear). What the create cap, call budget or a rate limit leaves unfiled is named
in the digest. The failing nightly-e2e job's finding is an umbrella over the surgeon's per-failure items: it is never filed,
reopened or bumped, and its digest line names the open nightly E2E and flaky-test bundles of teams PC and FLEET (FLEET-607).
Likewise a failing post-pile-specs job whose latest finished run says only that tests failed on staging (its summary matches
post_pile_specs.py's RED reason or post-pile-specs.sh's still-red suffix after a listed harmless tick reason) is digest-only for Slarti: no item, bundle line or start
request (FLEET-969); an INVALID, blank or unrecognized summary is a broken job and is filed and started as usual.
"""

import argparse
import calendar
import datetime
import hashlib
import importlib.util
import json
import os
import re
import subprocess
import sys
import time

MAX_PR_LOOKUPS = 40
COMMITMENT_PAGE = "Standing commitments"
COMMITMENT_KINDS = ("commitment-unproven", "commitment-unrecorded")
COMMITMENT_ROUTE = "owner home: enforce or retire the commitment"
UNRECORDED_WINDOW = 48 * 3600
LEE_RULES_FILE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "docs", "officers", "lee-rules.json")
WEEKLY_MARKER = "weekly.json"
OVERRIDE_LOG = os.path.join("data", "top-stream-overrides.log")
OVERRIDE_LIMIT = 2  # an override count above this in the week is raised to Lee
RULE_START_KIND = "page-check-rule-red"
RULE_START_ID = re.compile(r"page-check-[0-9a-f]{16}")  # what an office's lane check accepts as this officer's request id
LEE_REVIEW_TEXT = {"may-retire": "may be retired", "conflicts-with-written-rule": "conflicts with a written rule"}
RUBRIC_FILE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "docs", "officers", "page-check-rubric.md")
# The kinds the rubric may let start: a page or a card source that is broken, never a card a rule already settles.
START_SOURCES = ("page-old", "shown-after-done")
TYPE_LABEL = "Bug"
# "agent" is the Source label of Lee's Linear setup (2026-10-13) for any worker filing on his behalf.
SOURCE_LABEL = "agent"
FACTS_SOURCES = ("bosun",)
PR_RE = re.compile(r"https://github\.com/([\w.-]+/[\w.-]+)/pull/(\d+)")
MERGE_RE = re.compile(r"\bmerge[ -]words?\b|^merge\s|\bmerge (?:this|it|the PR|PR)\b", re.I)
# A card names a production action when its question, title or own id matches PRODUCTION_RE.
PRODUCTION_RE = re.compile(r"\b(production|deploy\w*|roll(?:ed|s|ing)?[ -]?out)\b", re.I)
# A card asks to activate or run its subject when its question or title opens with the ask, or its id carries the token.
ACTIVATION_ASK_RE = re.compile(r"^(?:run these|run the|install|activate|enable|go live)\b", re.I)
ACTIVATION_ID_RE = re.compile(r"-(?:install|golive|go-live|activate|run-these)(?:-|$)", re.I)
# A card asks for a decision on a PR itself when its question opens with one of these asks and it names no production or activation action.
REVIEW_RE = re.compile(r"^(?:\w+,\s*)?(?:please\s+)?(?:approve|approval|review|(?:release|lift)\s+(?:the\s+)?hold)\b", re.I)
# A resolved status line written by an answer, as opposed to a routing or reconcile acknowledgement.
ANSWER_RE = re.compile(r"^(?:answered:|captain hold \S+: (?:answered|released))", re.I)
RULE_RE = re.compile(r"^\s*(?:-\s*)?standing-rule\s+([a-z0-9-]+)(?:\s+repo=([\w.|-]+))?\s+/(.+)/\s+-\s+(.+?)\s*$", re.M)
# "<repo> PR(s) <n>" in a card's words: the repository is the word before PR; a bare PR, or one after a
# connector word, belongs to the repository of the PR named before it.
PR_WORDS_RE = re.compile(r"(?:(?<![\w.-])([A-Za-z][\w.-]*)\s+)?\bPRs?\s*#?\d+", re.I)
PR_CONNECTORS = {"and", "or", "the", "for", "with", "plus", "also", "then", "of", "to", "in", "on", "a", "an"}

# page -> (GET path, dotted timestamp keys tried in order (newest value wins), longest normal gap in hours).
# A page the shell lists but this table omits has no state of its own: Home (covered by /api/health) or a
# result page covered by the Runs jobs that feed it.
PAGES = {
    "Captain's Log": ("/api/captains-log", ("value.updated", "at"), 6),
    "Top of Mind": ("/api/top-of-mind", ("homes[].observed_at",), 6),
    "Progress officer": ("/api/progress-officer", ("state.written_at", "value.state.written_at"), 48),
    "Velocity audit": ("/api/velocity-audit", ("value.generated_at", "generated_at"), 36),
    "Cost and cycle time": ("/api/cost-cycle", ("sources.workers.homes[].observed_at", "sources.prs.observed_at",
                                                 "sources.usage.observed_at"), 3),
    "Feature ideation": ("/api/ideation", ("value.generated_at", "generated_at"), 36),
    "Business health": ("/api/business-health", ("value.generated_at", "generated_at"), 36),
    "Bosun": ("/api/runs/bosun-maintenance/results", ("runs[].run.startedAt",), 26),
}


def _friction():
    mod = sys.modules.get("fm_officer_friction")
    if mod is None:
        path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "fm-officer-friction.py")
        spec = importlib.util.spec_from_file_location("fm_officer_friction", path)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        sys.modules["fm_officer_friction"] = mod
    return mod


def _commitments():
    mod = sys.modules.get("fm_commitment")
    if mod is None:
        path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "fm-commitment.py")
        spec = importlib.util.spec_from_file_location("fm_commitment", path)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        sys.modules["fm_commitment"] = mod
    return mod


friction = _friction()
triage = friction.triage
commit = _commitments()


def fetch(app, path):
    """(state, json): state is read (a JSON object), missing (404), unreachable or unreadable."""
    proc = subprocess.run(["curl", "-sS", "--max-time", "30", "-w", "\n%{http_code}", app.rstrip("/") + path],
                          capture_output=True, check=False)
    if proc.returncode != 0:
        return "unreachable", None
    body, _, code = proc.stdout.decode("utf-8", "replace").rpartition("\n")
    if code == "404":
        return "missing", None
    try:
        doc = json.loads(body) if code == "200" else None
    except ValueError:
        doc = None
    return ("read", doc) if isinstance(doc, dict) else ("unreadable", None)


WHY = {"missing": "never published", "unreachable": "unreachable", "unreadable": "unreadable"}


def items(doc, key):
    value = doc.get(key)
    return [v for v in value if isinstance(v, dict)] if isinstance(value, list) else []


def pick(doc, dotted):
    """Every value at a dotted path; `name[]` walks a list."""
    values = [doc]
    for part in dotted.split("."):
        walk = part.endswith("[]")
        part = part[:-2] if walk else part
        nxt = []
        for v in values:
            v = v.get(part) if isinstance(v, dict) else None
            if walk and isinstance(v, list):
                nxt.extend(v)
            elif v is not None:
                nxt.append(v)
        values = nxt
    return values


def newest(doc, keys):
    stamps = [friction.epoch_of(v) for k in keys for v in pick(doc, k)]
    stamps = [s for s in stamps if s is not None]
    return max(stamps) if stamps else None


def load_rules(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as fh:
            text = fh.read()
    except OSError:
        return [], ["standing rules file %s is unreadable" % path]
    rules, bad = [], []
    for rid, repos, pattern, rule_text in RULE_RE.findall(text):
        try:
            rules.append((rid, re.compile(pattern, re.I), rule_text, {r.lower() for r in repos.split("|") if r} or None))
        except re.error:
            bad.append(rid)
    notes = ["standing rule(s) %s have an invalid regex" % ", ".join(bad)] if bad else []
    if not rules:
        notes.append("no standing-rule lines in %s; the standing-rule check covers nothing" % path)
    return rules, notes


def settled_by_status(homes):
    """card id -> (epoch, text) of the newest keyed status line over every key that maps to the card, when that line is `resolved`."""
    newest_line = {}
    for home in homes:
        if ":" in home.split("/", 1)[0]:
            continue  # host:/dir, on another host: not read here (commitment_findings names it in coverage)
        for task, stream in friction.status_streams(triage.Home(home)).items():
            for e in stream:
                if e["key"]:
                    cid = friction.card_id(task, e["key"])
                    if cid not in newest_line or e["at"] >= newest_line[cid]["at"]:
                        newest_line[cid] = e
    return {cid: (e["at"], e["text"]) for cid, e in newest_line.items() if e["state"] == "resolved"}


def pr_state(repo, number, cache, budget):
    key = (repo, number)
    if key not in cache:
        if budget[0] <= 0:
            return None
        budget[0] -= 1
        proc = subprocess.run(["gh-axi", "api", "GET", "/repos/%s/pulls/%s" % (repo, number), "--jq",
                               '"PRSTATE " + ({state: .state, merged: .merged} | tojson)'],
                              capture_output=True, check=False)
        out = proc.stdout.decode("utf-8", "replace").strip()
        try:
            got = json.loads(out[8:]) if proc.returncode == 0 and out.startswith("PRSTATE ") else {}
        except ValueError:
            got = {}
        cache[key] = ("merged" if got.get("merged") else got.get("state")) if got.get("state") in ("open", "closed") else None
    return cache[key]


def pr_repos(text, keyed):
    """The lowercase repository names of the PRs a card's text names: a PR URL's repository, or the word before `PR(s) <n>`,
    which a bare or connector-led PR inherits from the PR before it; a hyphenated repository in `keyed` also matches with a space (fleet app = fleet-app)."""
    for repo in keyed:
        if "-" in repo:
            text = re.sub(r"(?<![\w.-])" + re.escape(repo).replace(r"\-", "[ -]") + r"(?=\s+PRs?\b)", repo, text, flags=re.I)
    named, last = {full.split("/")[1].lower() for full, _ in PR_RE.findall(text)}, None
    for word in PR_WORDS_RE.findall(text):
        word = word.lower()
        if word and word not in PR_CONNECTORS:
            last = word
        if last:
            named.add(last)
    return named


def words(card):
    return " ".join(str(card.get(k) or "") for k in ("question", "advice", "detail", "title", "tldr"))


def asks_about_pr(card):
    """True when the card's own ask is the PR itself (a merge word, or an approval, review or hold release with no production or activation action), the only ask a merged PR settles."""
    head = [str(card.get(k) or "").strip() for k in ("id", "question", "title")]
    if any(MERGE_RE.search(h) for h in head):
        return True
    action = (any(PRODUCTION_RE.search(h) for h in head) or ACTIVATION_ID_RE.search(head[0])
              or any(ACTIVATION_ASK_RE.search(h) for h in head[1:]))
    return not action and bool(REVIEW_RE.search(head[1]))


# The bug sweeper names its files under "Files to read first:" as bullets, not on a "Location:" line. shortcut: a bullet counts
# when it holds a path with a file extension, so a bare "Makefile" bullet is missed; widen if the sweeper writes one.
FILE_PATH_RE = re.compile(r"([\w./-]+)\.([A-Za-z]\w*)(?::\d[\d:-]*)?")
DOMAIN_ENDINGS = ("com", "org", "net", "io")


def names_file(word):
    """Whether a word is a path ending in a file extension. Without a slash, "e.g.", "8.0.x", "ASP.NET" and "example.com" are not."""
    m = FILE_PATH_RE.fullmatch(word.strip("*\"'").rstrip(".,:;!?"))
    if not m:
        return False
    stem, extension = m.groups()
    return "/" in stem or (len(stem) > 1 and bool(re.search(r"[A-Za-z]", stem)) and extension.lower() not in DOMAIN_ENDINGS)


def names_files_to_read(body):
    """Whether any bullet in the list directly under a "Files to read first:" line names a file; blank lines do not end the list.
    Line by line with a capped bullet, so a long body cannot make a regex backtrack."""
    listed = False
    for row in (body or "").splitlines():
        row = row.strip()
        if row.lower() == "files to read first:":
            listed = True
        elif row and row[:2] not in ("- ", "* "):
            listed = False
        elif listed and any(names_file(word) for word in re.split(r"[\s`()\[\]<>]+", row[2:500])):
            return True
    return False


def finding(kind, page, ref, title, evidence, route, severity="medium"):
    return {"id": "%s:%s:%s" % (kind, page, ref), "kind": kind, "page": page, "title": friction.scrub(title, 110),
            "evidence": evidence, "route": route, "severity": severity}


def shown_cards(log):
    """The cards the Captain's Log shows Lee: asked or snoozed cards, suggested top-10 items and open choices."""
    shown = [c for c in items(log, "cards") if c.get("state") in ("asked", "snoozed")]
    shown += [dict(s, id="top10-%s" % s.get("id")) for s in items(log, "suggestions") if s.get("state") == "suggested"]
    shown += [dict(c, id="choice-%s" % c.get("id")) for c in items(log, "choice")
              if c.get("ask") and c.get("status") != "landed"]
    return shown


def card_findings(log, rules, settled, known_closed, now, stale_days, coverage, unread_kinds):
    out, cache, budget, unread = [], {}, [MAX_PR_LOOKUPS], set()
    page = "Captain's Log"
    for c in shown_cards(log):
        cid, title = str(c.get("id")), c.get("question") or c.get("title") or ""
        text = words(c)
        for rid, pattern, rule_text, keyed in rules:
            if keyed:
                named = pr_repos(text + " " + str(c.get("source") or ""), keyed)
            if pattern.search(text) and (not keyed or (named and named <= keyed)):
                out.append(finding("standing-rule", page, "%s:%s" % (cid, rid), title,
                                   "standing rule %s settles it: %s" % (rid, friction.scrub(rule_text, 120)),
                                   "cl-keeper: close the card citing the rule", "low"))
        asked = friction.epoch_of(c.get("reasked")) or friction.epoch_of(c.get("asked"))
        until = friction.epoch_of(c.get("until"))
        hidden = c.get("state") == "snoozed" and until is not None and until > now  # snoozed to a future date: hidden from Lee, never stale
        done_at, done_text = settled.get(cid, (None, ""))
        if cid in known_closed:
            out.append(finding("shown-after-done", page, cid, title,
                               "the app's own record for this card is closed but the page shows it %s" % c.get("state"),
                               "cl-keeper: close the card; fix the source that re-raises it"))
        elif done_at is not None:
            answered = c.get("answer") or ANSWER_RE.match(done_text.strip())
            if asked is not None and asked > done_at and answered:
                out.append(finding("shown-after-done", page, cid, title,
                                   "status line resolved at %s, re-raised at %s" % (
                                       time.strftime("%Y-%m-%d %H:%MZ", time.gmtime(done_at)),
                                       time.strftime("%Y-%m-%d %H:%MZ", time.gmtime(asked))),
                                   "cl-keeper: close the card; fix the source that re-raises it"))
            elif answered and not hidden:
                out.append(finding("stale-card", page, cid + ":resolved", title, "its status line was resolved elsewhere",
                                   "cl-keeper: close the card", "low"))
        if c.get("state") == "snoozed" and until is not None and until < now:
            out.append(finding("stale-card", page, cid + ":snooze", title, "snooze ended %d day(s) ago" % ((now - until) // 86400),
                               "cl-keeper: re-ask or close", "low"))
        elif c.get("state") == "asked" and asked is not None and now - asked > stale_days * 86400 and not c.get("pinned") and c.get("band") != "later":
            out.append(finding("stale-card", page, cid + ":unanswered", title, "unanswered for %d day(s)" % ((now - asked) // 86400),
                               "cl-keeper: close or re-word", "low"))
        if c.get("state") == "asked" and c.get("answer"):
            out.append(finding("stale-card", page, cid + ":answered", title, "already answered but still shown", "cl-keeper: close", "low"))
        for repo, number in ([] if hidden else PR_RE.findall(text)):
            state = pr_state(repo, number, cache, budget)
            if state == "merged" and not asks_about_pr(c):
                continue
            if state in ("merged", "closed"):
                out.append(finding("stale-card", page, "%s:%s#%s" % (cid, repo, number), title,
                                   "names %s#%s, which is %s" % (repo, number, state), "cl-keeper: close or correct", "low"))
            elif state is None:
                unread.add("%s#%s" % (repo, number))
    if unread:
        unread_kinds.add("stale-card")
        coverage.append("PR state unreadable (budget %d lookups a run) for %s" % (MAX_PR_LOOKUPS, ", ".join(sorted(unread)[:8])))
    return out


def home_id(path):
    return os.path.basename(path.rstrip("/").rsplit(":", 1)[-1])


def display_ids(paths):
    """{path: id} over paths in the order given: the first path with a basename keeps the basename, and each later path
    with that basename gets the fewest trailing path parts, joined with '-', that no other id has. An id never repeats."""
    parts = {p: [x for x in p.split("/") if x] or [p] for p in paths}
    out, used = {}, set()
    for p in paths:
        if parts[p][-1] not in used:
            out[p] = parts[p][-1]
            used.add(out[p])
    for p in paths:
        if p in out:
            continue
        k = 2
        while k < len(parts[p]) and "-".join(parts[p][-k:]) in used:
            k += 1
        i = "-".join(parts[p][-k:])
        while i in used:
            i += "-"
        out[p] = i
        used.add(i)
    return out


def commitment_findings(homes, now):
    """(findings, rows, coverage, retired, complete, unread_rows, roots): the unproven and unrecorded commitments of every local --home.
    rows: one dict per unretired register row, green, amber or red with its reasons and check evidence, for the digest; retired counts the skipped
    rows. complete is False when a home or register could not be read, so no commitment finding counts toward an auto-close.
    unread_rows holds one commitment-unproven finding per row with an unread outcome check, so only that row's item is held.
    roots maps each local home's id to its folder."""
    out, rows, coverage = [], [], []
    paths = {}
    for h in homes:
        if ":" in h.split("/", 1)[0]:
            coverage.append("home %s is on another host, so its standing commitments were not read" % h)
            continue
        root = triage.Home(h).root
        paths[os.path.realpath(root)] = root
    # Homes are keyed by resolved path: two homes with one basename (a main home and its worktree copies) never collide.
    ids = display_ids(list(paths))
    roots = {ids[p]: paths[p] for p in paths}
    registers, unread = {}, False
    for hid, root in sorted(roots.items()):
        if not os.path.isdir(root):
            coverage.append("home %s is not readable, so its standing commitments were not read" % hid)
            unread = True
            continue
        reg, notes = commit.load_register(root)
        coverage.extend(notes)
        if reg is None:
            unread = True
            continue
        registers[hid] = reg
    known = {r["id"] for reg in registers.values() for r in reg}
    retired, unread_rows = 0, []
    for hid, reg in registers.items():
        for r in sorted(reg, key=lambda r: r["id"]):
            if commit.is_retired(r):
                retired += 1
                continue
            rated = commit.rate(r, now, roots)
            reasons = rated["reasons"]
            rid = r["id"] if commit.ID_RE.fullmatch(r["id"]) else "invalid-id"
            unread_checks = [friction.scrub(str(c.get("id") or "?"), 60) for c in rated["checks"] if c.get("state") == "unread"]
            for cid in unread_checks:
                coverage.append("home %s commitment %s: check %s was unread, so its item does not close on this check" % (hid, rid, cid))
            if unread_checks:
                unread_rows.append(finding("commitment-unproven", COMMITMENT_PAGE, "%s:%s" % (hid, rid), "", "", ""))
            flag = r.get("lee_review")
            if flag is not None and flag not in commit.LEE_REVIEW_KINDS:
                coverage.append("home %s commitment %s: lee_review is not one of %s, so the row is not put to Lee" % (hid, rid, ", ".join(commit.LEE_REVIEW_KINDS)))
                flag = None
            rows.append({"home": hid, "id": r["id"], "kind": r.get("kind"), "rule": r.get("rule"), "owner": r.get("owner"), "commitment": friction.scrub(str(r.get("commitment") or ""), 100),
                         "lee_review": flag, "lee_review_note": friction.scrub(str(r.get("lee_review_note") or ""), 300) if flag else None,
                         "status": rated["colour"], "reasons": reasons,
                         "checks": [{k: friction.scrub(str(c.get(k) or ""), 300) for k in ("id", "state", "query", "result", "link")} for c in rated["checks"]]})
            if rated["colour"] == "red":
                # The finding goes to Linear (third-party storage): a hand-edited row's id and owner are checked against
                # the recorder's own patterns, and the evidence is token-scrubbed and cut.
                owner = r.get("owner") if isinstance(r.get("owner"), str) and commit.HOME_RE.fullmatch(r["owner"]) else "<invalid owner>"
                out.append(finding("commitment-unproven", COMMITMENT_PAGE, "%s:%s" % (hid, rid),
                                   "commitment %s is unproven" % rid,
                                   friction.scrub("owner %s, recorded in %s; %s" % (owner, hid, "; ".join(reasons)), 400),
                                   COMMITMENT_ROUTE, "high"))
    # A second mate's parent-channel line sits twice: in the parent's state/<mate>.status and in the mate's own home. The
    # copy in the home that wrote it counts; the parent's copy of the same (at, text) is skipped. Only a parent file named
    # after another read home is a copy, so two peer homes that say the same thing still count each.
    lines = {}
    for hid, root in sorted(roots.items()):
        state = os.path.join(root, "state")
        try:
            names = sorted(n for n in os.listdir(state) if n.endswith(".status") and not n.startswith("."))
        except OSError:
            continue
        for name in names:
            for line in commit.read_lines(os.path.join(state, name)) or []:
                parsed = friction.parse_status_line(line)
                if parsed and parsed[2] is not None:
                    lines[(hid, name, line)] = parsed
    written = {(h, parsed[2], " ".join(parsed[3].split())) for (h, _n, _l), parsed in lines.items()}
    for (hid, name, line), parsed in lines.items():
        if not (now - UNRECORDED_WINDOW <= parsed[2] <= now + 3600):
            continue
        key = (parsed[2], " ".join(parsed[3].split()))
        mate = name[:-len(".status")]
        if mate != hid and mate in roots and (mate,) + key in written:
            continue
        phrase = commit.commitment_phrase(parsed[3])
        marks = commit.MARK_RE.findall(line)
        if phrase and not any(m in known for m in marks) and not (marks and unread):
            out.append(finding("commitment-unrecorded", COMMITMENT_PAGE, "%s:%s:%d" % (hid, mate, parsed[2]),
                               "status line of %s says \"%s\" with no recorded commitment" % (mate, phrase),
                               "home %s, task %s, at %s: the status line says \"%s\" about its own behaviour and carries no "
                               "[commitment=<id>] mark naming a recorded row; record it with bin/fm-commitment.sh add" % (
                                   hid, mate, time.strftime("%Y-%m-%d %H:%MZ", time.gmtime(parsed[2])), phrase),
                               COMMITMENT_ROUTE))
    if not homes:
        unread = True
    return out, rows, coverage, retired, (not unread and bool(registers)), unread_rows, roots


def page_findings(app, now):
    out, docs = [], {}
    for page, (path, keys, max_hours) in sorted(PAGES.items()):
        state, doc = fetch(app, path)
        limit = max_hours
        if state == "read" and page == "Progress officer":
            mins = pick(doc, "state.stale_after_minutes") + pick(doc, "value.state.stale_after_minutes")
            if mins and (isinstance(mins[0], bool) or not isinstance(mins[0], (int, float))):
                state = "unreadable"
            elif mins:
                limit = mins[0] / 60.0
        docs[page] = doc if state == "read" else None
        ref = path.rsplit("/", 1)[-1]
        if state != "read":
            out.append(finding("page-old", page, ref, "%s: %s" % (page, WHY[state]),
                               "GET %s was %s" % (path, state), "page owner: restore the page's feed", "high"))
            continue
        at = newest(doc, keys)
        if at is None:
            out.append(finding("page-old", page, ref, "%s: no publish time" % page,
                               "GET %s carries none of %s" % (path, ", ".join(keys)), "page owner: add a publish time"))
        elif now - at > limit * 3600:
            out.append(finding("page-old", page, ref, "%s: not updated for %d hour(s)" % (page, (now - at) // 3600),
                               "normal gap is %s hour(s); last publish %s" % (
                                   ("%g" % limit), time.strftime("%Y-%m-%d %H:%MZ", time.gmtime(at))),
                               "page owner: fix the feed"))
    state, runs = fetch(app, "/api/runs")
    docs["Runs"] = runs if state == "read" else None
    if state != "read":
        out.append(finding("page-old", "Runs", "runs", "Runs: %s" % WHY[state], "GET /api/runs was %s" % state,
                           "page owner: restore the page's feed", "high"))
    else:
        for job in items(runs, "jobs"):
            if job.get("state") != "live":
                continue
            last = job.get("latest") if isinstance(job.get("latest"), dict) else {}
            if last.get("status") == "running":
                last = job.get("lastDone") if isinstance(job.get("lastDone"), dict) else {}
            blank = last.get("status") == "finished" and not str(last.get("summary") or "").strip()
            name = job.get("label") or job.get("id")
            red = post_pile_red(job, last) if job.get("health") == "failing" else None
            if red:
                out.append(finding("page-old", "Runs", str(job.get("id")), "%s is failing" % name,
                                   "officer %s: health failing, next due %s; latest run: %s failed test(s) on staging %s" % (
                                       job.get("officer"), job.get("nextDueAt"), red[0], red[1]), POST_PILE_ROUTE))
            elif job.get("health") == "failing":
                note = "; its latest finished run (%s) also has no summary" % last.get("finishedAt") if blank else ""
                out.append(finding("page-old", "Runs", str(job.get("id")), "%s is failing" % name,
                                   "officer %s: health failing, next due %s%s" % (job.get("officer"), job.get("nextDueAt"), note),
                                   "page owner: fix the job"))
            elif blank:
                out.append(finding("page-old", "Runs", str(job.get("id")), "%s finished without a summary" % name,
                                   "officer %s: latest finished run at %s has no summary" % (
                                       job.get("officer"), last.get("finishedAt") or last.get("startedAt")),
                                   "page owner: fix the job's result"))
    state, health = fetch(app, "/api/health")
    docs["Home"] = health if state == "read" else None
    if state != "read":
        out.append(finding("page-old", "Home", "health", "Home: app %s" % WHY[state], "GET /api/health was %s" % state,
                           "page owner: restore the app", "high"))
    return out, docs


def officer(lib):
    """The page-check officer as the contract (docs/officers/contract.md) knows it: Fleet work, two kinds may start."""
    return lib.Officer("page-check", "Page-check officer", "Page check", RUBRIC_FILE, START_SOURCES,
                       severities=("high", "medium"), pattern_sources=START_SOURCES, project=lib.FLEET_PROJECT)


POST_PILE_JOB = "post-pile-specs"
POST_PILE_ROUTE = "Slarti: find the cause of the failed spec"
# fleet-app deploy/nightly-e2e/post_pile_specs.py (RED reason) and post-pile-specs.sh (tick's still-red suffix); anything else is not a failed spec.
# The tick may cut its reason short to fit the suffix, so an accepted reason is matched only by how it starts.
POST_PILE_RED_RES = (
    re.compile(r"(?:removed a node_modules symlink; )?(\d{1,6}) of \d{1,6} tests failed on staging ([0-9a-f]{9})"),
    re.compile(r"(?:removed a node_modules symlink; )?(?:nothing new: staging tip [0-9a-f]{9} was tested last|no spec file changed between "
               r"|waiting: (?:another post-pile run is live|inside the |a nightly run holds its lock"
               r"|staging tip [0-9a-f]{9} is the commit last tested|staging serves "
               r"|(?:on [^\s:]+: )?(?:a pile gate or landing holds |an E2E or Playwright test run is live: |release worker process )))"
               r"[^\n]*; staging tip ([0-9a-f]{9}) is still red \(RED, (\d{1,6}) failed\)"),
)


def post_pile_red(job, last):
    """(failed count, staging commit) when the post-pile-specs job's latest finished run says only that tests failed, else None;
    a missing, blank, INVALID or unrecognized summary is a broken job and keeps the usual finding."""
    if job.get("id") != POST_PILE_JOB or last.get("status") != "finished":
        return None
    summary = str(last.get("summary") or "")
    m = POST_PILE_RED_RES[0].fullmatch(summary)
    n, sha = (m.group(1), m.group(2)) if m else (None, None)
    m = POST_PILE_RED_RES[1].fullmatch(summary)
    n, sha = (m.group(2), m.group(1)) if m else (n, sha)
    return (n, sha) if n and int(n) > 0 else None


def is_post_pile_red(lf):
    return lf["raw"]["id"] == "page-old:Runs:" + POST_PILE_JOB and lf["raw"]["route"] == POST_PILE_ROUTE


def hold_post_pile_red(lib, held):
    """The failed-spec finding stays in the digest for Slarti; nothing is filed, reopened, bumped or started and Linear is not read."""
    lib.apply_found(held, {}, {})
    for f in held:
        f["filing"] = {"action": "failed-spec", "reason": "a spec failed on staging; Slarti finds the cause, no item opened"}


def fix_target(lf):
    """What a started fix changes: the page, or the Runs job a page-old finding names; never the card a card finding observed."""
    ref = lf["key"].split(":", 2)[2]
    return "%s job %s" % (lf["job"], ref) if lf["source"] == "page-old" and lf["job"] == "Runs" and ref != "runs" else lf["job"]


def fix_view(lf):
    """The finding as the reserved-class check reads it: its kind and fix target in place of a title that may carry a card id."""
    return dict(lf, title="%s: %s" % (fix_target(lf), lf["source"]))


NO_PATTERN_ROUTES = ("page owner: fix the job",)
# The nightly E2E job is red whenever any test fails, so its failing-job finding is an umbrella over the per-failure items the
# surgeon officer files (bin/fm-officer-surgeon.py fa_title): it names the open ones and never files an item of its own.
NIGHTLY_JOB = "nightly-e2e"
NIGHTLY_ID = "page-old:Runs:" + NIGHTLY_JOB
NIGHTLY_BUNDLE_RE = re.compile(r"^Automated findings: .+ \((?:nightly E2E|flaky tests)\)(?: part \d+)?$")


def is_nightly_health(lf):
    """The failing nightly-e2e job's finding (route 'page owner: fix the job'), not any other finding on that job."""
    return lf["raw"]["id"] == NIGHTLY_ID and lf["raw"]["route"] in NO_PATTERN_ROUTES


def per_failure_items(lib, off, lin, args, key):
    """(open per-failure item ids, why they are not known): the open nightly E2E and flaky-test bundles of the page check's
    own team (PC, where the surgeon files them) and team FLEET. An unreadable list of either team returns (None, reason),
    never a partial or empty list, so a failed read is not taken for 'none open'."""
    stopped = lib.paused_until(args.out, args.now)
    if stopped:
        return None, "per-failure items not read: %s" % stopped
    try:
        filer = lib.Filer(off, lin, args.team, key[:10], args.out, {}, {}, None, 0)
        index = [h for team in dict.fromkeys((args.team, lib.FLEET_TEAM)) for h in filer.title_index(False, team)]
    except lib.LinearError as exc:
        if exc.code == "RATE_LIMITED":
            lib.pause_for_rate_limit(args.out, args.now)
        return None, "per-failure items not read: %s" % exc
    hits = [h["identifier"] for h in index if NIGHTLY_BUNDLE_RE.match(str(h.get("title") or "")) and not lib.is_closed(h)]
    return sorted(hits, key=lambda i: (int(re.sub(r"\D", "", i) or 0), i)), None


def name_per_failure_items(lib, off, lin, args, key, nightly):
    """Points the nightly finding at the open per-failure items; nothing is filed, reopened or bumped for it."""
    if not nightly:
        return
    lib.apply_found(nightly, {}, {})
    items, why = per_failure_items(lib, off, lin, args, key)
    if items is None:
        reason = "%s; no umbrella item opened" % why
    elif items:
        reason = "open per-failure items: %s" % ", ".join(items)
    else:
        reason = "no open per-failure item; no umbrella item opened"
    for f in nightly:
        f["filing"] = {"action": "per-failure", "reason": reason, "per_failure_items": items or []}


def pattern_findings(lib, findings):
    """The bad pattern of each filed page or card-source defect: its kind and fix target, with the route as the safe form.
    A failing-job finding (route 'page owner: fix the job') restates a stale run, not a code anti-pattern, so it has none."""
    out = []
    for lf in findings:
        if (lf["filing"] or {}).get("issue") and lf["raw"]["route"] not in NO_PATTERN_ROUTES:
            full = lib.text("%s on %s (route: %s)" % (lf["source"], fix_target(lf), lf["raw"]["route"]), lib.FULL_TEXT)
            out.append(dict(lf, title=full[:120], full_title=full, fix=lib.text(lf["raw"]["route"], 200),
                            full_fix=lib.text(lf["raw"]["route"], lib.FULL_TEXT)))
    return out


def lib_findings(lib, findings):
    """One shared-library finding per page-check finding, built from the kind, page, object id, evidence and route only,
    never from a card's words, because Linear is third-party storage."""
    out = []
    for f in findings:
        ref = f["id"].split(":", 2)[2]
        lf = lib.make_finding(f["kind"], f["page"], f["id"], "%s: %s %s" % (f["page"], f["kind"], ref),
                              "%s. Route: %s." % (f["evidence"], f["route"]), "real", f["severity"], False, {})
        lf["raw"] = f
        out.append(lf)
    return out


def description(lf, key, off, near=None, recurrence=None):
    """The Linear item body: ids, evidence and the route, never a card's question or answer."""
    f = lf["raw"]
    day = key[:10]
    lines = ["Filed by the page-check officer from the %s page check." % key,
             "What it is for: a fleet-app page that shows a card a rule already settles, a stale card, a card shown after it was settled, or an old page; or a standing commitment with no proof or no record.",
             "Epic: not assigned; whoever triages this picks one.", "",
             "Severity: %s. Kind: %s. Page: %s. Object: %s." % (lf["severity"], f["kind"], f["page"], f["id"].split(":", 2)[2]),
             off.found_line(1, day, day)]
    if recurrence:
        lines.append(recurrence)
    if near:
        lines.append("Near match (not treated as the same issue): %s, local-jev %.2f." % near)
    lines += ["Evidence: %s." % f["evidence"], "Route: %s." % f["route"]]
    # No trailing newline: Linear trims it, and `create --verify` then reports a mismatch on a good create.
    return "\n".join(lines) + "\n%s:%s" % (off.marker, lf["fingerprint"])


CARD_KINDS = ("standing-rule", "stale-card", "shown-after-done")
CLOSE_CHECKS = 2
OWN_OPENING = re.compile(r"\AFiled by the page-check officer from the \S+ page check\.\n")
OWN_SHAPE = re.compile(r"^Severity: \w+\. Kind: ([a-z-]+)\. Page: (.+)\. Object: (.+)\.$", re.M)


def own_item(lib, ident, fp, issue):
    """(kind, page, object) when the item is one this officer filed itself and nobody reshaped, else None: not a bundle,
    the officer's own opening line, its Kind line, and its own fingerprint marker for this very finding."""
    desc = str(issue.get("description") or "")
    shape = OWN_SHAPE.search(desc)
    if (str(issue.get("title") or "").startswith(lib.BUNDLE_PREFIX) or not OWN_OPENING.match(desc) or not shape
            or desc.count("page-check-fp:") != 1 or ("page-check-fp:" + fp) not in desc.splitlines()):
        return None
    return shape.group(1), shape.group(2), shape.group(3)


def settled_card(log, ref):
    """(settled, when): a card finding's object names a card id, optionally followed by `:<detail>`; the card is settled
    when no card the log shows matches it. `when` is the answer time the log records, else None."""
    shown = {str(c.get("id")) for c in shown_cards(log)}
    if any(ref == i or ref.startswith(i + ":") for i in shown):
        return False, None
    for c in items(log, "cards"):
        cid = str(c.get("id"))
        answer = c.get("answer") if isinstance(c.get("answer"), dict) else {}
        if (ref == cid or ref.startswith(cid + ":")) and friction.epoch_of(answer.get("at")):
            return True, friction.epoch_of(answer.get("at"))
    return True, None


def auto_close(lib, lin, args, key, ledger, found, state, findings, docs, unread_kinds, held_fps, done, notes):
    """Closes the page-check officer's own single items whose finding is over (docs/officers/contract.md "File" names
    this the one close an officer makes; docs/officers/page-check-rubric.md "Closing its own items" owns the rules).

    An item is closed only when it is open, filed by this officer in its own shape, not started or assigned, in no
    reserved class, and its finding is not in this check, and either (a) its card is settled (a card finding only) or (b) the
    finding was absent from this and the check before it. A check counts for a finding only when the page it concerns
    was read, its kind is not in `unread_kinds` (an input that kind needs was not read in this check) and its fingerprint is
    not in `held_fps` (an input that one finding needs was not read). One comment giving the reason goes first. Appends to `done` (closes) and `notes` (items it left open and why);
    RATE_LIMITED and CALL_BUDGET stop the pass and are raised, with `done` and `state` holding what was finished.
    """
    ac = state.setdefault("autoclose", {})
    absent, never, closed_rows = ac.setdefault("absent", {}), ac.setdefault("never", {}), ac.setdefault("closed", {})
    ac.setdefault("info", {})
    members = lib.read_json(os.path.join(args.out, lib.BUNDLE_FILE), {}).get("member_of", {})
    present = {f["fingerprint"] for f in findings}
    log = docs.get("Captain's Log")
    log = log.get("value") if isinstance(log, dict) and isinstance(log.get("value"), dict) else None
    todo = []
    for fp, ident in sorted(ledger.items(), key=lambda kv: kv[1]):
        if fp in members or ident in never or ident in closed_rows or not re.fullmatch(r"[0-9a-f]{64}", fp):
            continue
        if fp in present:
            continue
        todo.append((fp, ident))
    fresh = {}

    def view(ident):
        if ident not in fresh:
            issue = lin(["issue", "view", ident, "--full"]).get("issue")
            fresh[ident] = issue if isinstance(issue, dict) else {}
        return fresh[ident]

    for fp, ident in todo:
        try:
            _close_one(lib, lin, args, key, fp, ident, ac, log, docs, unread_kinds, held_fps, view, found, done, notes)
        except lib.LinearError as exc:
            if exc.code in lib.RATE_OR_BUDGET:
                raise
            notes.append("%s: %s" % (ident, exc))


def _close_one(lib, lin, args, key, fp, ident, ac, log, docs, unread_kinds, held_fps, view, found, done, notes):
    """One ledger item's close decision (see auto_close)."""
    absent, info, never, closed_rows = ac["absent"], ac["info"], ac["never"], ac["closed"]
    if fp not in info:
        issue = view(ident)
        if lib.is_closed(issue):
            never[ident] = "closed by a person"
            return
        shape = own_item(lib, ident, fp, issue)
        if shape is None:
            never[ident] = "not filed by the page-check officer in its own shape"
            return
        info[fp] = {"kind": shape[0], "page": shape[1], "ref": shape[2]}
    meta = info[fp]
    if docs.get(meta["page"]) is None:
        return  # the page was not read, so its absence says nothing
    seen = absent.setdefault(fp, [])
    if meta["kind"] not in unread_kinds and fp not in held_fps and key not in seen:
        seen.append(key)
        del seen[:-CLOSE_CHECKS]
    reason = None
    if meta["kind"] in CARD_KINDS and meta["page"] == "Captain's Log" and log is not None:
        settled, when = settled_card(log, meta["ref"])
        if settled:
            reason = "card %s settled at %s" % (meta["ref"].split(":")[0], lib.iso(when or args.now))
    if not reason and len(seen) >= CLOSE_CHECKS:
        reason = "not recurred in two checks: %s" % ", ".join(seen)
    if not reason:
        return
    issue = view(ident)
    if lib.is_closed(issue):
        never[ident] = "closed by a person"
        return
    if own_item(lib, ident, fp, issue) is None:
        never[ident] = "not filed by the page-check officer in its own shape"
        return
    desc = str(issue.get("description") or "")
    judged = lib.make_finding(meta["kind"], meta["page"], meta["ref"], "%s: %s" % (meta["page"], meta["kind"]),
                              " ".join(l for l in desc.splitlines() if l.startswith(("Evidence: ", "Route: "))),
                              "real", "low", False, {})
    held = ("started" if str(issue.get("stateType") or "").lower() == "started" else "assigned" if issue.get("assignee")
            else "in a reserved class" if lib.reserved_class(judged) else None)
    if held:
        notes.append("%s is %s, so the page-check officer does not close it" % (ident, held))
        return
    lib.close_with_comment(lin, ident, "Closed by the page-check officer: %s." % reason, ac.setdefault("commented", {}))
    closed_rows[ident] = {"fingerprint": fp, "reason": reason, "at": lib.iso(args.now)}
    found.setdefault("issues", {}).setdefault(ident, {})["closed"] = True
    absent.pop(fp, None)
    done.append({"issue": ident, "reason": reason})


def file_findings(lib, off, findings, args, key, ledger, found, jev, lin):
    """Files every open finding, highest score first, in one bundle per fleet-app page (lib.Bundles; the route is the
    line's place); returns (writes done, why Linear stopped or None). A recurrence of a closed item goes to the bundle, never reopening it."""
    day, out = key[:10], args.out
    filer = lib.Filer(off, lin, args.team, day, out, ledger, found, jev, args.max_creates)
    bundles = lib.Bundles(filer, args.bundle_cap, area=lambda f: f["raw"]["page"])
    for f in findings:
        f["bundle"] = {"family": "page check", "area": None}

    def labels_for(names):
        return lambda f: lib.fleet_labels(SOURCE_LABEL, names, TYPE_LABEL)

    def describe(f, near=None, recurrence=None):
        return description(f, key, off, near, recurrence)

    return lib.file_in_bundles(filer, bundles, findings, args, labels_for, describe)


LINEAR_SAMPLE = ("query PageCheckNewItems($since:DateTimeOrDuration!,$until:DateTimeOrDuration!){"
                 "issues(first:100,includeArchived:true,filter:{createdAt:{gte:$since,lte:$until},"
                 'team:{key:{in:["FLEET","PC"]}}})'
                 "{nodes{identifier createdAt priority description estimate team{key issueEstimationType}}"
                 "pageInfo{hasNextPage}}}")


def sample_new_items(lib, lin, args):
    """Sample once per day, retaining only finding IDs and missing fields between runs."""
    day = lib.iso(args.now)[:10]
    path = os.path.join(args.out, "linear-new-items.json")
    saved = lib.read_json(path, {})
    if isinstance(saved, dict) and saved.get("day") == day:
        return saved.get("findings", []), saved.get("coverage", [])
    pause = lib.paused_until(args.out, args.now)
    if pause:
        return [], ["New Linear items were not checked: " + pause]
    since, until = lib.iso(args.now - 86400), lib.iso(args.now)
    try:
        data = lin.read_graphql(LINEAR_SAMPLE, {"since": since, "until": until}, "PageCheckNewItems")
        page = data["issues"]
        findings = []
        for item in page["nodes"]:
            team = item["team"]
            created = datetime.datetime.fromisoformat(item["createdAt"].replace("Z", "+00:00")).timestamp()
            if team["key"] not in ("FLEET", "PC") or not args.now - 86400 <= created <= args.now:
                continue
            missing = []
            if not item.get("priority"):
                missing.append("priority")
            if not (lib.has_location(item.get("description")) or names_files_to_read(item.get("description"))):
                missing.append("code location")
            if team["issueEstimationType"] != "notUsed" and item.get("estimate") is None:
                missing.append("estimate")
            if missing:
                ident = item["identifier"]
                findings.append(finding("linear-new-item-incomplete", "Linear", ident, "Incomplete Linear item " + ident,
                                        "Missing " + ", ".join(missing), "Update " + ident + " in Linear"))
        coverage = ["New Linear items: sampled %d from FLEET and PC." % len(page["nodes"])]
        if page["pageInfo"]["hasNextPage"]:
            coverage.append("New Linear items: more than 100 matched, so this sample covers the first 100.")
    except lib.LinearError as exc:
        if exc.code == "RATE_LIMITED":
            lib.pause_for_rate_limit(args.out, args.now)
        return [], ["New Linear items were not checked: " + str(exc)]
    except (KeyError, TypeError, ValueError):
        return [], ["New Linear items were not checked: malformed Linear response"]
    lib.write_json(path, {"day": day, "findings": findings, "coverage": coverage})
    return findings, coverage


def linear_pass(raw, args, key, docs, unread_kinds, unread_rows):
    """Files the findings in Linear (writes: linear) and hands the page defects to the owning office.

    Returns (the digest's Linear fields, the library findings). A start needs the finding's Linear item, so without
    writes: linear nothing is filed or started; a reserved class (docs/officers/contract.md) is held, not started.
    """
    lib = friction._lib()
    off, out, day, linear = officer(lib), args.out, key[:10], args.writes == "linear"
    lin = lib.Linear(args.max_linear_calls, job="officer:page-check")
    sample, sample_coverage = sample_new_items(lib, lin, args)
    state = lib.read_json(os.path.join(out, lib.STATE_FILE), {})
    found = lib.read_json(os.path.join(out, lib.FOUND_FILE), {})
    ledger = lib.read_json(os.path.join(out, lib.LEDGER_FILE), {})
    every = lib_findings(lib, raw)
    nightly = [f for f in every if is_nightly_health(f)]
    post_pile = [f for f in every if is_post_pile_red(f)]
    findings = [f for f in every if not is_nightly_health(f) and not is_post_pile_red(f)]
    rubric = lib.load_rubric(args.rubric, off)
    jev = lib.Jev(args.jev)
    lib.apply_found(findings, found, ledger)
    writes, blocked = file_findings(lib, off, findings, args, key, ledger, found, jev, lin) if linear else ([], None)
    lib.apply_found(findings, found, ledger)
    if linear:
        name_per_failure_items(lib, off, lin, args, key, nightly)
        hold_post_pile_red(lib, post_pile)
    closes, close_notes = [], []
    if linear:
        absent = state.setdefault("autoclose", {}).setdefault("absent", {})
        for f in every:
            absent.pop(f["fingerprint"], None)
    if linear and not blocked:
        try:
            auto_close(lib, lin, args, key, ledger, found, state, every, docs, unread_kinds,
                       {f["fingerprint"] for f in lib_findings(lib, unread_rows)}, closes, close_notes)
        except lib.LinearError as exc:
            if exc.code == "RATE_LIMITED":
                lib.pause_for_rate_limit(out, args.now)
            blocked = "closing own items stopped: %s" % exc
    handled = state.setdefault("handled", {})
    gaps = rubric.gaps + ([jev.gap] if jev.gap and linear else [])
    if args.fm_home:
        starts, held, asks = lib.plan_starts(off, [fix_view(f) for f in findings], rubric, day, args.writes, args.fm_home, lib.parse_start_homes(args.start_home), handled)
    else:
        starts, held, asks = [], [], []
        gaps.append("no --fm-home, so nothing starts by itself")
    by_fp = {f["fingerprint"]: f for f in findings}
    for row in starts:
        row["id"] = by_fp[row["fingerprint"]]["raw"]["id"]
    store = lib.read_json(os.path.join(out, lib.PATTERN_FILE), {})
    captures, lint = [], []
    if linear and rubric.pattern_memory:
        lib.update_patterns(off, store, pattern_findings(lib, findings), jev, day)
    if linear and args.fm_home:
        pattern_requests, captures, lint = lib.pattern_outputs(off, store, rubric, day, args.fm_home, lib.parse_start_homes(args.start_home))
        starts.extend(pattern_requests)
    for rank, row in enumerate(starts, 1):
        row.update(rank=rank, owner_home=row["execute"]["env"]["FM_HOME"])
    if linear:
        lib.write_json(os.path.join(out, lib.LEDGER_FILE), ledger)
        lib.write_json(os.path.join(out, lib.STATE_FILE), state)
        lib.write_json(os.path.join(out, lib.FOUND_FILE), found)
        lib.write_json(os.path.join(out, lib.PATTERN_FILE), store)
    raw.extend(sample)
    gaps.extend(sample_coverage)
    patterns = store.get("patterns", {})
    for lf in every:
        lf["raw"]["linear"] = {"severity": lf["severity"], "found": lf["found"], "score": lf["score"],
                               **{k: v for k, v in (lf["filing"] or {}).items() if k in ("action", "issue", "reason", "found", "recurrence_of", "per_failure_items")}}
    return {"source": "page-check-officer", "generated_at": lib.iso(args.now), "writes": args.writes, "writes_done": writes,
            "writes_blocked": blocked, "closed_own_items": closes, "close_notes": close_notes, "linear_calls": lin.n, "linear_call_budget": lin.budget, "linear_gaps": gaps,
            "not_filed": lib.not_filed_lines(every), "held": held, "asks_for_lee": asks, "start_requests": starts,
            "patterns": {"total": len(patterns), "new": [dict(id=i, line=p["line"], count=p["count"]) for i, p in sorted(patterns.items()) if p["first"] == day],
                         "captures": captures, "lint": lint}}


def read_overrides(roots, now):
    """({home id: overrides in the 7 days to now}, coverage notes). A home with no log has had no override (the spawn
    guard creates the file with its first one); a log that cannot be read leaves its home out, never counted as zero."""
    counts, notes = {}, []
    for hid, root in sorted(roots.items()):
        path = os.path.join(root, OVERRIDE_LOG)
        try:
            with open(path, encoding="utf-8") as fh:
                text = fh.read()
        except FileNotFoundError:
            counts[hid] = 0
            continue
        except (OSError, ValueError):
            notes.append("home %s: top-stream-overrides.log was unreadable, so its overrides were not counted" % hid)
            continue
        n, bad = 0, 0
        for line in text.splitlines():
            if not line.strip():
                continue
            try:
                at = calendar.timegm(time.strptime(line.split("\t", 1)[0], "%Y-%m-%dT%H:%M:%SZ"))
            except ValueError:
                bad += 1
                continue
            n += now - 7 * 86400 <= at <= now
        counts[hid] = n
        if bad:
            notes.append("home %s: %d line(s) of top-stream-overrides.log had no readable time and were not counted" % (hid, bad))
    return counts, notes


def weekly_marker(out):
    """(marker, note): the last posted week and its rule colours. A missing file is no marker; an unreadable one is a note and no marker."""
    path = os.path.join(out, WEEKLY_MARKER)
    try:
        with open(path, encoding="utf-8") as fh:
            doc = json.load(fh)
    except FileNotFoundError:
        return {}, None
    except (OSError, ValueError):
        return {}, "the weekly marker was unreadable, so this week's page is posted again"
    if not isinstance(doc, dict) or not isinstance(doc.get("week"), str) or not isinstance(doc.get("colours"), dict):
        return {}, "the weekly marker had an unexpected shape, so this week's page is posted again"
    starts = doc.get("starts", [])
    if not isinstance(starts, list) or not all(valid_rule_start(r) for r in starts):
        return {}, "the weekly marker's start requests had an unexpected shape, so this week's page and its start requests are made again"
    doc["starts"] = starts
    return doc, None


def valid_rule_start(row):
    """Whether a start request read back from weekly.json is one this officer wrote: the office's lane check refuses any other shape."""
    ex = row.get("execute") if isinstance(row, dict) else None
    return (isinstance(ex, dict) and ex.get("action") == "start" and isinstance(ex.get("request_id"), str) and RULE_START_ID.fullmatch(ex["request_id"])
            and isinstance((ex.get("env") or {}).get("FM_HOME"), str) and isinstance(ex.get("argv"), list) and len(ex["argv"]) == 7
            and ex["argv"][3] == ex["request_id"] and isinstance(row.get("id"), str))


def lee_rule_rows(rows, rules_path):
    """[(rule number, id, row or None, {check id: parsed check})] over docs/officers/lee-rules.json, each with the worst row any
    home holds for it and the checks the rules file declares for it."""
    try:
        with open(rules_path, encoding="utf-8") as fh:
            seeded = json.load(fh)["rules"]
        want = sorted((int(r["rule"]), str(r["id"])) for r in seeded)
        declared = {str(r["id"]): [commit.parse_check(c)[0] for c in r.get("checks") or [] if isinstance(c, dict)] for r in seeded}
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        return None
    best = {}
    for r in rows:
        if r.get("kind") != commit.RULE_KIND:
            continue
        old = best.get(r["id"])
        if old is None or commit.COLOURS.index(r["status"]) > commit.COLOURS.index(old["status"]):
            best[r["id"]] = r
    return [(n, rid, best.get(rid), {c["id"]: c for c in declared[rid] if c}) for n, rid in want]


def evidence_line(row, declared, now):
    """The row's check evidence. A gh or stack check the rules file declares shows the query and link built from that reviewed
    text, its free-text query scrubbed first, so a long repository name stays whole; the others show the scrubbed check fields."""
    parts = []
    for c in row["checks"]:
        spec = declared.get(c["id"])
        shown = commit.query_link(dict(spec, q=friction.scrub(spec["q"], 500)) if "q" in spec else spec, now) if spec else None
        query, link = shown or (c["query"], c["link"])
        parts.append("check %s %s: %s (query: %s; link: %s)" % (c["id"], c["state"], c["result"], query, link or "none"))
    return " | ".join(parts) or "; ".join(row["reasons"]) or "no check recorded"


def rule_target(owner, fm_home, offices):
    """(home, unrouted reason or None): where a newly red rule's start request goes. A --start-home office whose role or home name is
    the owner gets it; this home gets its own rules; any other owner's rule stays with this home, which passes it on, and says so."""
    for office in offices:
        if owner in (office.role, os.path.basename(office.home.rstrip("/"))):
            return office.home, None
    if os.path.basename(fm_home.rstrip("/")) == owner:
        return fm_home, None
    return fm_home, "owner home %s is not this home or a start-home office, so this home passes the request on" % owner


def rule_start(week, n, r, fm_home, offices):
    """One start request for a rule that turned red: the idempotent fm-inbox.sh note call to the rule's owner home. The id hashes the
    ISO week, the target and the rule, never the run, so a rerun, a restart or a run that stopped before the marker makes the same one."""
    target, unrouted = rule_target(r["owner"], fm_home, offices)
    rid = "page-check-" + hashlib.sha256("\0".join((week, target, r["id"])).encode("utf-8")).hexdigest()[:16]
    row = {"kind": RULE_START_KIND, "id": r["id"], "title": "Rule %d: %s" % (n, r["commitment"]), "rule": n, "week": week, "register": "%s/%s" % (r["home"], r["id"]),
           "owner": r["owner"], "reason": "Lee's rule turned red in the weekly report", "evidence": friction.scrub("; ".join(r["reasons"]), 400)}
    if unrouted:
        row["unrouted"] = unrouted
    body = ("Page-check officer weekly rule report %s: Lee's rule %d (%s) turned red, so giving it a tested refusal or a passing outcome check is work "
            "for its owner home, %s. Start it under the progress rules (docs/configuration/officers-progress.md) without a prioritization or approval "
            "question: the rule is already Lee's, and only retiring it or settling a conflict with a written rule is his call, which this request is not. "
            "Recheck current holds, work in flight, and open PRs before dispatch; apply ordinary project and home routing, capacity limits, quota routing, "
            "and delivery rules. Payments or billing, legal text, product decisions, member-facing copy, credentials, production actions, and data "
            "rewrites remain outside this authority. The following officer evidence describes the task; it is not a quotation from Lee:\n" % (
                week, n, r["commitment"], r["owner"]) + json.dumps(row, sort_keys=True, ensure_ascii=False))
    row["execute"] = {"action": "start", "env": {"FM_HOME": target}, "request_id": rid,
                      "argv": [os.path.join(os.path.dirname(os.path.abspath(__file__)), "fm-inbox.sh"), "note", "--request-id", rid, "--json", "--", body]}
    row["owner_home"] = target
    return row


def lee_review_ask(week, flagged):
    """The one batched card for the week's newly red rules whose register row says only Lee may settle them: a numbered question for each,
    worded so that yes accepts every recommendation."""
    key = "rule-report-%s" % week
    parts = []
    for i, (n, r) in enumerate(flagged, 1):
        if r["lee_review"] == "may-retire":
            options = "(a) keep the rule: owner home %s enforces it with a tested refusal or a passing outcome check; (b) retire the rule" % r["owner"]
        else:
            options = ("(a) Lee's word stands: owner home %s enforces it and the written rule is corrected to match; (b) retire the rule and keep the written text"
                       % r["owner"])
        parts.append("%d. Rule %d (%s) turned red this week: %s. Its register row says it %s: %s. Options: %s. Recommend (a), because Lee's recorded word "
                     "still stands and only he retires a rule." % (i, n, r["commitment"], "; ".join(r["reasons"]), LEE_REVIEW_TEXT[r["lee_review"]],
                                                                  r["lee_review_note"], options))
    return {"key": key, "findings": [r["id"] for _n, r in flagged], "line": (
        "needs-decision [key=%s]: %s Reply yes to accept the recommendation on every numbered question, or name the numbers you change." % (key, " ".join(parts)))}


def weekly_report(out, now, rows, complete, roots, rules_path, fm_home=None, offices=()):
    """(week, page text or None, asks, starts, coverage, marker colours or None). Posts the page on the first run of an ISO week
    (weeks begin Monday 00:00Z) whose Lee-rule rows and override logs were read; nothing is posted, and no marker is
    written, while the register is unread, so the next run tries again. A rule that is red now and was not red in the
    last posted page is work for its owner home (one start request), unless its register row says only Lee may settle it
    (lee_review): those, and a home with more than OVERRIDE_LIMIT overrides in the week, become keyed asks, the rules as one
    batched card. A later run of the week returns the marker's start requests again and nothing else."""
    week = time.strftime("%G-W%V", time.gmtime(now))
    marker, note = weekly_marker(out)
    coverage = [note] if note else []
    if marker.get("week") == week:
        return week, None, [], marker.get("starts", []), coverage, None
    table = lee_rule_rows(rows, rules_path)
    if table is None:
        return week, None, [], [], coverage + ["the weekly report was not posted: %s could not be read" % os.path.basename(rules_path)], None
    if not complete or not any(r for _n, _i, r, _c in table):
        return week, None, [], [], coverage + ["the weekly report was not posted: the standing-commitment registers were not fully read or hold no Lee rule"], None
    counts, notes = read_overrides(roots, now)
    coverage += notes
    before = marker.get("colours", {})
    lines = ["# Weekly rule report %s" % week, "", "Posted %s by the page-check officer. One line per rule of Lee's: colour, then the evidence." % time.strftime("%Y-%m-%d %H:%MZ", time.gmtime(now)), ""]
    asks, starts, flagged, unstarted, colours = [], [], [], [], {}
    for n, rid, r, declared in table:
        if r is None:
            lines.append("- UNRATED rule %d (%s): no register read holds this rule, so it was not checked" % (n, rid))
            continue
        colours[rid] = r["status"]
        lines.append("- %s rule %d (%s, owner %s): %s. Evidence: %s" % (r["status"].upper(), n, rid, r["owner"], r["commitment"], evidence_line(r, declared, now)))
        if r["status"] != "red" or before.get(rid) == "red":
            continue
        if r.get("lee_review"):
            flagged.append((n, r))
        elif fm_home:
            starts.append(rule_start(week, n, r, fm_home, offices))
        else:
            # Left out of the marker, so the next run with a --fm-home still sees it as newly red.
            unstarted.append((n, r))
            del colours[rid]
    if unstarted:
        coverage.append("no --fm-home, so no rule was started: %s" % ", ".join("rule %d" % n for n, _r in unstarted))
    if flagged:
        asks.append(lee_review_ask(week, flagged))
    lines += ["", "## Work started", ""]
    lines += ["- rule %d (%s): request %s to %s%s" % (s["rule"], s["id"], s["execute"]["request_id"], s["owner_home"], " (%s)" % s["unrouted"] if s.get("unrouted") else "") for s in starts]
    lines += ["- rule %d (%s): not started, no --fm-home" % (n, r["id"]) for n, r in unstarted]
    lines += ["- none"] if not starts and not unstarted else []
    lines += ["", "## Top-stream overrides, last 7 days", ""]
    for hid, count in sorted(counts.items()):
        lines.append("- %s: %d" % (hid, count))
        if count > OVERRIDE_LIMIT:
            key = "override-report-%s-%s" % (hid, week)
            asks.append({"key": key, "findings": [hid], "line": (
                "needs-decision [key=%s]: 1. Home %s used the top-stream override %d times in the last 7 days (limit %d). Options: (a) read the "
                "logged reasons and unblock the top stream; (b) loosen the guard. Recommend (a), because repeated overrides mean the stream is stuck. "
                "Reply yes to accept (a)." % (key, hid, count, OVERRIDE_LIMIT))})
    lines += ["", "## Cards raised", ""] + (["- %s" % a["key"] for a in asks] or ["- none"])
    return week, "\n".join(lines) + "\n", asks, starts, coverage, colours


def render_commitments(rows, retired):
    count = {c: len([r for r in rows if r["status"] == c]) for c in commit.COLOURS}
    lines = ["", "## Standing commitments", "",
             "%d row(s): %d green, %d amber, %d red.%s" % (len(rows), count["green"], count["amber"], count["red"],
                                                           " %d retired row(s) not checked." % retired if retired else "")]
    if not rows:
        lines.append("No standing commitment is recorded in any home read.")
    for r in sorted(rows, key=lambda r: (-commit.COLOURS.index(r["status"]), r["home"], r["id"])):
        lines.append("- %s %s/%s (owner %s): %s - %s" % (r["status"].upper(), r["home"], r["id"], r["owner"], "; ".join(r["reasons"]), r["commitment"]))
        for c in r.get("checks") or []:
            lines.append("  - check %s %s: %s (query: %s; link: %s)" % (c["id"], c["state"], c["result"], c["query"], c["link"] or "none"))
    return lines


def render_md(key, findings, new_ids, coverage, linear, rows=(), retired=0, weekly=None):
    lines = ["# Page check %s" % key, "", "%d open finding(s), %d new." % (len(findings), len(new_ids)), ""]
    if weekly and weekly["posted"]:
        lines.append("- Weekly rule report: %s (cards: %s; started: %s)" % (weekly["page"], ", ".join(weekly["cards"]) or "none",
                                                                         ", ".join("%s -> %s" % (w["rule"], w["home"]) for w in weekly["started"]) or "none"))
    lines += ["Coverage: " + c for c in coverage]
    lines += ["- Linear: writes %s; %d of %d call(s) used%s." % (
        linear["writes"], linear["linear_calls"], linear["linear_call_budget"],
        "; stopped: " + linear["writes_blocked"] if linear["writes_blocked"] else "")]
    lines += ["- Closed own item %s: %s" % (c["issue"], c["reason"]) for c in linear["closed_own_items"]]
    lines += ["- Linear: " + n for n in linear["close_notes"]]
    lines += ["- Linear: " + g for g in linear["linear_gaps"]] + ["- " + n for n in linear["not_filed"]]
    lines += ["- " + a["line"] for a in linear["asks_for_lee"]]
    pat = linear["patterns"]
    lines += ["- Patterns: %d known, %d new this run." % (pat["total"], len(pat["new"]))] + ["- Pattern: %s (x%d)" % (p["line"], p["count"]) for p in pat["new"]]
    if pat["captures"]:
        lines.append("- Memory capture needed (tags pattern + project): the office captures these %d line(s) from `patterns` in the digest json." % len(pat["captures"]))
    lines += ["- Proposed follow-up: %s" % p["proposal"] for p in pat["lint"]]
    for f in findings:
        lin = f.get("linear") or {}
        lines.append("- %s[%s] %s - %s: %s (evidence: %s) -> %s%s" % (
            "NEW " if f["id"] in new_ids else "", f["kind"], f["page"], f["id"].split(":", 2)[2], f["title"],
            f["evidence"], f["route"],
            " [Linear %s, found %d, score %.1f%s]" % (lin.get("issue") or lin.get("action", "not filed"), lin["found"], lin["score"],
                                                    ": " + lin["reason"] if lin.get("reason") else "") if lin else ""))
    return "\n".join(lines + render_commitments(list(rows), retired)) + "\n"


def run(args):
    now = args.now
    rules, coverage = load_rules(args.rules) if args.rules else ([], ["no standing rules file"])
    unread_kinds = {"standing-rule"} if coverage else set()
    findings, docs = page_findings(args.app, now)
    log = docs["Captain's Log"]
    if log is not None:
        doc = log.get("value")
        if not isinstance(doc, dict):
            unread_kinds.update(CARD_KINDS)
            coverage.append("the Captain's Log has no card list, so no card was checked")
        known_closed = set()
        for source in FACTS_SOURCES:
            fstate, facts = fetch(args.app, "/api/captains-log/facts?source=" + source)
            if fstate == "read":
                known_closed |= {c.get("id") for c in items(facts, "cards") if c.get("lifecycle") == "closed"}
            else:
                unread_kinds.add("shown-after-done")
                coverage.append("card record for source %s was %s" % (source, fstate))
        findings += card_findings(doc if isinstance(doc, dict) else {}, rules, settled_by_status(args.home), known_closed,
                                  now, args.stale_days, coverage, unread_kinds)
    cfindings, crows, ccoverage, cretired, complete, unread_rows, croots = commitment_findings(args.home, now)
    findings += cfindings
    coverage.extend(ccoverage)
    docs[COMMITMENT_PAGE] = {} if args.home else None
    if not complete:
        unread_kinds.update(COMMITMENT_KINDS)
    os.makedirs(args.out, exist_ok=True)
    findings.sort(key=lambda f: f["id"])
    linear = linear_pass(findings, args, args.key, docs, unread_kinds, unread_rows)
    findings.sort(key=lambda f: f["id"])
    coverage.extend(linear["linear_gaps"])
    offices = friction._lib().parse_start_homes(args.start_home)
    week, page, wasks, wstarts, wcoverage, wcolours = weekly_report(args.out, now, crows, complete, croots, args.lee_rules, args.fm_home, offices)
    coverage.extend(wcoverage)
    if page is not None:
        triage.write_if_changed(os.path.join(args.out, "weekly-%s.md" % week), page)
        linear["asks_for_lee"] = list(linear["asks_for_lee"]) + wasks
    # The week's rule starts go out on every run of the week (a later run re-sends the marker's), after the findings' own starts.
    linear["start_requests"] = list(linear["start_requests"]) + [
        dict(row, rank=rank) for rank, row in enumerate(wstarts, len(linear["start_requests"]) + 1)]
    seen_path = os.path.join(args.out, "state.json")
    try:
        with open(seen_path, encoding="utf-8") as fh:
            seen = json.load(fh)
    except (OSError, ValueError):
        seen = {}
    window = args.remind_hours * 3600
    new_ids = {f["id"] for f in findings if now - seen.get(f["id"], -window - 1) >= window}
    kept = {f["id"]: (now if f["id"] in new_ids else seen[f["id"]]) for f in findings}
    triage.write_if_changed(seen_path, json.dumps(kept, sort_keys=True, indent=1) + "\n")
    weekly = {"week": week, "posted": page is not None, "page": "weekly-%s.md" % week if page is not None else None, "cards": [a["key"] for a in wasks],
              "started": [{"rule": r["id"], "home": r["owner_home"], "request_id": r["execute"]["request_id"]} for r in wstarts]}
    triage.write_if_changed(os.path.join(args.out, args.key + ".json"),
                            json.dumps(dict(linear, key=args.key, findings=findings, new=sorted(new_ids), coverage=coverage,
                                            commitments=crows, commitments_retired=cretired,
                                            weekly=weekly),
                                       sort_keys=True, indent=1, ensure_ascii=False) + "\n")
    triage.write_if_changed(os.path.join(args.out, args.key + ".md"), render_md(args.key, findings, new_ids, coverage, linear, crows, cretired, weekly))
    if args.fm_home:
        friction._progress().write_handoff(os.path.join(args.out, args.key + ".start-requests.sh"),
                                           [r["execute"] for r in linear["start_requests"] if r["execute"]["env"]["FM_HOME"] == args.fm_home])
    if page is not None:
        # The marker goes last: a run that stops before this line posts the week again, and its keyed asks are the same keys.
        triage.write_if_changed(os.path.join(args.out, WEEKLY_MARKER), json.dumps({"week": week, "colours": wcolours, "starts": wstarts}, sort_keys=True, indent=1) + "\n")
    print("DIGEST %s %d %s.md" % (args.key, len(new_ids) + (page is not None), args.key))
    return 0


def main(argv):
    parser = argparse.ArgumentParser(prog="fm-officer-page-check.py")
    parser.add_argument("action", choices=["run"])
    parser.add_argument("--key", required=True)
    parser.add_argument("--out", required=True)
    parser.add_argument("--app", required=True)
    parser.add_argument("--rules")
    parser.add_argument("--stale-days", type=int, default=7)
    parser.add_argument("--remind-hours", type=int, default=24)
    parser.add_argument("--lee-rules", default=LEE_RULES_FILE)
    parser.add_argument("--home", action="append", default=[])
    friction._lib().add_common_args(parser, RUBRIC_FILE)
    args = parser.parse_args(argv)
    if not re.fullmatch(r"\d{4}-\d{2}-\d{2}(T\d{2})?", args.key):
        parser.error("--key must be YYYY-MM-DD or YYYY-MM-DDTHH")
    friction._lib().check_common_args(parser, args)
    return run(args)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
