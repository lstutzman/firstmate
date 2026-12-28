#!/usr/bin/env python3
"""fm-officer-linear.py - the shared Linear filing, rubric, start and pattern library every officer uses.

A library, not a command: an officer script loads it by path, as fm-officer-surgeon.py does:

    lib = _load("fm_officer_linear", "fm-officer-linear.py")
    officer = lib.Officer("surgeon", "Ship's Surgeon", "Surgeon", rubric_file, sources=(...))

docs/officers/contract.md owns the contract (FIND, FILE, TRIAGE, START) and the reserved classes;
each officer's docs/officers/<id>-rubric.md owns what it counts as work; the officer script's own header owns
how it finds things. This file owns the mechanics every officer shares:

  finding     make_finding(): one finding dict (source, job, severity, class, fingerprint, found, score ...). A finding
              with no source key is fingerprinted from its normalised title plus location (digits dropped).
  filing      Filer: consult the filing ledger and search fingerprints and titles across open and closed items.
              Local-jev checks for the same defect, then checks related candidates for one combined fix.
              Exact duplicates update the Found line and add at most one comment per item per day.
              A closed match is never written (state, priority or body): settle_bumps() sends a bundled finding to its area
              bundle with a `recurred, was in <id>` line and files a single one anew (recur(), `Recurrence of <id>`), each
              linked to the closed item as related; a related (combined) match on a closed item files as a new finding
              naming it only as a near match. A distinct related instance raises an open item's priority one step,
              unless it is assigned or started (raised_priority). A Duplicate match is never itself the match: canonical()
              follows its duplicate-of relation to the item that stands for it.
              New items carry priority, the team's estimate when enabled, and a code location or the reason it is unknown.
              Every write uses --dry-run then --verify; a create with a body mismatch is recovered from the returned
              identifier or the team's title index, never by submitting the create again.
              An item gets exactly one Type, one Source and one area label; fleet work
              (is_fleet: a finding's repository, else its Officer's project) files in team FLEET instead of the Filer's
              own team (FLEET_TEAM, Filer.team_for), with exactly one Type label and no Source, area or project
              (that team has none of those labels; item_labels). Its duplicate search, title lookup and bundle
              continuation read team FLEET, so the next run appends to the open FLEET bundle. Items filed in team PC
              (project Fleet) before this stay as they are: a lane's bundle state keeps writing them until a person
              closes them, and the next bundle is then created in FLEET. The library never creates a label and never deletes an item; the one
              close is close_with_comment(), which only the page-check officer calls, on an item it filed itself
              (docs/officers/contract.md "File").
  bundles     Bundles (docs/officers/contract.md "Bundles" owns the rule): one open item per (officer, source family, area,
              fleet or not), titled bundle_title(); its body is rebuilt from the lane's bundles.json on every write, so a line
              is never lost. place() (no Linear call) keeps a finding on its open bundle, keeps one already filed alone on that
              older item (legacy, bumped until closed), or queues it; dedupe() bumps a queued finding an existing single item
              tracks (fingerprint, then local-jev, never matching a bundle); write() appends the queue to the area's open part
              with room (at most bundle-cap open lines, none on a started part), adopts an existing exact-title item,
              or creates the next part. A closed bundle is never written: its recurring findings go to an open part. Each finding keeps
              its own found count in found.json; plan_starts() gives a bundle one start and holds it on any reserved line.
  budget      Linear counts every linear-axi call and direct read against the officer's registry `max-linear-calls`, and Filer stops
              creating at its `max-creates`; whatever is left is reported by not_filed_lines() and filed by the next run
              from the ledger. One RATE_LIMITED answer stops every Linear call and pauses later runs for an hour.
  rubric      load_rubric(): reads docs/officers/<id>-rubric.md "Settings the code reads" on every run. A rubric can only
              narrow what the code admits; the RESERVED classes are fixed here and always hold.
  priority    score_of() = severity weight x log2(1 + found), the found-count lever the rubric's start decision and the
              digest both use; apply_found() sets it on each finding and orders them highest score first.
  start       plan_starts(): a real, untracked, filed finding the rubric admits whose score reaches the rubric minimum
              becomes a start request on the progress officer's path (execute_for), addressed to the --start-home office whose
              projects name the finding's project, else the main home (navigator for PropertyCompass2, quartermaster for fleet repositories); one
              matching a reserved class becomes one keyed needs-decision line (asks_for_lee). A finding is handled once.
              A finding that names no repository belongs to the Officer's project (owning_project: PropertyCompass2 by
              default, Fleet for a fleet officer); a Fleet item names no repository and goes to the office that dispatches
              the fleet repositories (FLEET_REPOS), the quartermaster.
  triage      triage_issue(): the progress officer's one Linear priority write, for an item another officer filed (its
              `<officer>-fp:<sha256>` marker). The score is score_of()'s from the severity fixed when the lane first saw the
              item (the filer's `Severity:` line, else what its priority then stood for) and the Found line's count; a score of 8 or more is Urgent (1), 4 or more High (2), else Medium (3). It only
              raises a priority, never lowers one, and never touches an item that is assigned or whose priority a person
              changed since the progress lane last saw it (its triage-state.json). `--dry-run`, then `--verify`.
  patterns    update_patterns() / pattern_outputs(): one anti-pattern line per bug or code-review finding, deduped by
              normalised title then local-jev, handed on as one batched start request per repository (PropertyCompass2's to
              the navigator for its quality-patterns.md, fleet code's to the office that dispatches that repository),
              a memory capture and a proposed lint rule when mechanical.
"""

import collections
import datetime
import hashlib
import importlib.util
import json
import math
import os
import re
import subprocess
import sys
import time


def _load(name, filename):
    mod = sys.modules.get(name)
    if mod is None:
        path = os.path.join(os.path.dirname(os.path.abspath(__file__)), filename)
        spec = importlib.util.spec_from_file_location(name, path)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        sys.modules[name] = mod
    return mod


progress = _load("fm_officer_progress", "fm-officer-progress.py")

SEVERITIES = ("critical", "high", "medium", "low")
RANK = {s: i for i, s in enumerate(SEVERITIES)}
PRIORITY = {"critical": "1", "high": "2", "medium": "3", "low": "3"}
SEVERITY_WEIGHT = {"critical": 8, "high": 4, "medium": 2, "low": 1}
BUMP = {"low": "medium", "medium": "high", "high": "critical", "critical": "critical"}
DEFAULT_MAX_CREATES = 100
# A linear-axi call count, not an API request count (one call can be several requests). One single finding
# costs up to about 10 calls (fingerprint search and views, title search and views, dry-run, verify), a cluster
# about 6, so 450 covers roughly 50 to 80 items a run; a first real run should be watched against Linear's hourly limit.
DEFAULT_MAX_LINEAR_CALLS = 450
JEV_SAME = 0.85
JEV_NEAR = 0.5
JEV_COMBINE = 0.7
JEV_CANDIDATES = 3
JEV_CALLS_MAX = 300
JEV_TIMEOUT = 20
START_MIN_SCORE = 4.0
START_ATTEMPT_CAP = 3  # starts per finding before the owning office handles the repeat
PATTERN_BATCH = 40
TRIAGE_FILE = "triage-state.json"
TRIAGE_BANDS = ((8.0, "1"), (START_MIN_SCORE, "2"))  # score at or above -> Linear priority; below both -> 3
PRIORITY_SEVERITY = {1: "critical", 2: "high", 3: "medium"}  # what a creating officer's priority stands for; 0 and 4 count as low
OFFICER_FILED = re.compile(r"\b([a-z][a-z-]*)-fp:[0-9a-f]{64}\b")
SEVERITY_LINE = re.compile(r"\bSeverity: (critical|high|medium|low)\b")
FOUND_ANY = re.compile(r"^Found: (\d+) times \(first \d{4}-\d{2}-\d{2}, last \d{4}-\d{2}-\d{2}, by [a-z-]+\)$", re.M)
EXISTING_VIEWS = 3
DUPLICATE_HOPS = 3  # duplicate-of links followed from a Duplicate match to its canonical item
VERIFY_SEARCH_WAITS = (0, 0.5, 1.0)
TITLE_INDEX_ITEMS = 600  # newest items of the team read for an exact-title lookup (the list is newest first)
TITLE_INDEX_PAGE = 100
CLOSED_STATES = ("Done", "Released", "Canceled", "Cancelled", "Duplicate")
CLOSED_TYPES = ("completed", "canceled", "duplicate")
DEFAULT_BUNDLE_CAP = 15  # open findings in one bundle item (registry `bundle-cap`)
BUNDLE_PARTS_MAX = 20  # parts one run tries for one area before it names the rest not filed
BUNDLE_FILE = "bundles.json"
NO_FILE = "(no file)"
BUNDLE_HEAD = re.compile(r"^### (.+)$")
BUNDLE_LINE = re.compile(r"^- \[([ xX])\] ([a-z][a-z-]*-fp):([0-9a-f]{64}) (.+)$")
RECUR = "recurred, was in "
BUNDLE_PREFIX = "Automated findings: "
BUNDLE_START = "Start this Linear item: fix every open line of its checklist in one pull request, tested once."
RESUME_FILE = "linear-resume-after.json"
LEDGER_FILE = "filed-fingerprints.json"
STATE_FILE = "review-state.json"
FOUND_FILE = "found.json"
PATTERN_FILE = "patterns.json"
JEV_DEFAULT = os.path.expanduser("~/.claude/skills/local-jev/jev.py")
PATTERN_TARGET = ".claude/skills/sdlc-review/references/quality-patterns.md"
DEFAULT_PROJECT = "PropertyCompass2"
FLEET_PROJECT = "Fleet"
FLEET_AREA = "area:fleet"
FLEET_TEAM = "FLEET"  # fleet work files here, not in the Filer's own team (docs/officers/contract.md "File")
BUILTIN_START_SEVERITIES = ("medium", "high", "critical")
RATE_OR_BUDGET = ("RATE_LIMITED", "CALL_BUDGET")
FLEET_REPOS = ("firstmate", "skills", "fleet-app")
DEFAULT_START_WORD = "Each officer should have a different rubric for what they find as work and decide to start"
DEFAULT_START_SOURCE = "Lee, main chat 2026-11-05T17:59:01Z"

# The reserved classes: always held, whatever a rubric says. docs/officers/contract.md lists them.
# payments-billing is matched by the action, as its siblings are (FLEET-604): in the summary, location and cause, a payments
# word counts only as a change target, not inside a card id, hold key or file name (`payments-merge-words-1125`,
# `verify-stripe-webhook-events.sh`) or as a bare noun. A title is the officer's own statement of what the item is about (the
# page-check officer names its object by id alone, `Runs: page-old stripe-billing-sync`), so a title keeps the bare word match.
_PAYMENTS_WORD = r"(?<![\w/.-])(?:payments?|billing|invoices?|refunds?|stripe|direct debit)(?![\w/-]|\.\w)"
_PAYMENTS_VERB = (r"(?<![\w-])(?:add|alter|build|change|correct|create|disable|enable|fix|implement|integrate|introduce|migrate|modify|"
                  r"reconcile|refactor|remove|replace|retry|rewrite|rework|set up|switch|turn(?:ing|s|ed)? (?:it )?o(?:n|ff)|update|wire)\w*\b")
RESERVED = collections.OrderedDict([
    ("payments-billing", re.compile(
        _PAYMENTS_VERB + r"[^.;:!?\n]{0,40}?" + _PAYMENTS_WORD + "|"
        + _PAYMENTS_WORD + r"(?: [\w'-]+){0,2} (?:flow|logic|code|handling|behaviou?r|rounding|calculations?|bugs?|errors?|exports?|"
        r"fail\w*|webhooks?|integrations?|processing|migrations?|changes?|rules?|amounts?|totals?|settings|config\w*)\b|"
        r"(?<![\w/.-])refund(?:s|ed|ing)? (?:the |a |an |all |every )?(?:customers?|members?|users?|subscribers?)\b", re.I)),
    ("legal", re.compile(r"\b(terms (of|and) (service|use)|privacy policy|legal text|cookie banner|gdpr|licen[cs]e text)\b", re.I)),
    ("product", re.compile(r"\b(product (decision|change)s?|(change|raise|lower|set|move)[a-z]* (the )?(prices?|pricing|plan limits?|paywall))\b", re.I)),
    ("member-copy", re.compile(r"\b(change|update|reword|rewrite|edit|replace)[a-z]*\b.{0,40}?\b(wording|copy|text|microcopy)\b.{0,40}?"
                               r"\b(shown to|seen by|visible to|for) (members|users|customers)\b", re.I)),
    ("credentials", re.compile(r"(^|[.;:!?] +|^\[[^\]]*\] *)((rotate|revoke|regenerate|reissue)( (the|a|an|our|this|that))?|(create|reset) (the|a|an|our|this|that|new))"
                               r"( [\w-]+){0,2}? (credentials?|secrets?|"
                               r"api[- ]?keys?|tokens?|(access|account|storage|signing|private|ssh|encryption) keys?|"
                               r"(database|db|admin|service account) passwords?|connection strings?)\b", re.I)),
    ("production-actions", re.compile(r"\b((deploy|restart|promot|releas)[a-z]* (it |this )?to (production|prod)|production (deploy|restart|promotion)s?|"
                                      r"turn(ing|s|ed)?[- ](it |this |that |the [\w-]+ )?on( [\w-]+){0,3}? in (production|prod)|(production|prod);? turn-on|"
                                      r"(change|update|edit|set|scale|write)[a-z]* (to )?(the )?(production|prod) (database|data|config|configuration|settings?))\b", re.I)),
    ("data-rewriting", re.compile(r"\b(drop (table|column)|rename (column|table)|data[- ]rewriting|(migration|backfill|script)\b.{0,40}?\b(delet|updat|rewrit)[a-z]* (all |the )?existing (rows|records|data)|"
                                  r"truncate table|remov[a-z]* (an )?enum value)\b", re.I)),
])
TITLE_PATTERNS = {"payments-billing": re.compile(r"\b(payments?|billing|invoices?|refunds?|stripe|direct debit)\b", re.I)}
MECHANICAL = re.compile(r"\b(unused|null (check|reference)|dispos|await|async void|\.result\b|string concat|sql|hard-?coded|"
                        r"console\.log|magic number|empty catch|missing using|swallow|unchecked|todo|dead (code|branch))", re.I)


class Officer:
    """Who is filing: its id (the marker and Found-line name), display labels, rubric, what its rubric may admit,
    and the repository (project) a finding that names none belongs to."""

    def __init__(self, ident, label, short, rubric_file, sources, severities=BUILTIN_START_SEVERITIES,
                 start_word=DEFAULT_START_WORD, start_source=DEFAULT_START_SOURCE, pattern_sources=(), project=DEFAULT_PROJECT):
        self.id, self.label, self.short, self.rubric_file = ident, label, short, rubric_file
        self.sources, self.severities, self.start_word, self.start_source = tuple(sources), tuple(severities), start_word, start_source
        self.project = project
        self.pattern_sources = tuple(pattern_sources)
        self.marker = ident + "-fp"
        self.found_re = re.compile(r"^Found: (\d+) times \(first (\d{4}-\d{2}-\d{2}), last (\d{4}-\d{2}-\d{2}), by [a-z-]+\)$", re.M)

    def found_line(self, count, first, last):
        return "Found: %d times (first %s, last %s, by %s)" % (count, first, last, self.id)

    def rubric_name(self):
        return "docs/officers/%s-rubric.md" % self.id


# ---- small helpers ----------------------------------------------------------------------

def dicts(value):
    return [v for v in value if isinstance(v, dict)] if isinstance(value, list) else []


FULL_TEXT = 600  # the unclipped title and fix a pattern line is built from (filing keeps its own shorter clips)


def text(value, limit=300):
    return " ".join(str(value if value is not None else "").split())[:limit]


def norm(value):
    """Lowercase words with digits dropped: stable across the numbers that vary run to run."""
    return " ".join(re.sub(r"[^a-z]+", " ", re.sub(r"\d+", "", str(value or "").lower())).split())


def fingerprint(source, job, key):
    return hashlib.sha256(("%s\0%s\0%s" % (source, job, key)).encode("utf-8")).hexdigest()


def read_json(path, default):
    try:
        with open(path, encoding="utf-8") as fh:
            return json.load(fh)
    except (OSError, ValueError):
        return default


def write_if_changed(path, body):
    try:
        with open(path, encoding="utf-8") as fh:
            if fh.read() == body:
                return
    except OSError:
        pass
    with open(path + ".tmp", "w", encoding="utf-8") as fh:
        fh.write(body)
    os.replace(path + ".tmp", path)


def write_json(path, doc):
    write_if_changed(path, json.dumps(doc, sort_keys=True, indent=1, ensure_ascii=False) + "\n")


def iso(epoch):
    return datetime.datetime.fromtimestamp(epoch, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def iso_week(date):
    year, week, _ = datetime.date.fromisoformat(date).isocalendar()
    return "%d-W%02d" % (year, week)


# ---- findings, score ----------------------------------------------------------------------

def make_finding(source, job, key, title, summary, klass, severity, tracked, evidence, location="", project="", fix="", special=None):
    """One finding. A won't-fix finding is always low; a key-less one is fingerprinted from title plus location."""
    if klass == "wont-fix":
        severity = "low"
    if key:
        fp = fingerprint(source, job, key)
    elif norm(title) or norm(location):
        fp = fingerprint(source, job, "norm:%s|%s" % (norm(title), norm(location)))
    else:
        fp = None
    return {"kind": "intake", "source": source, "job": job, "key": key, "keyless": not key, "title": text(title, 120),
            "summary": text(summary, 240), "class": klass, "severity": severity, "tracked": tracked,
            "fingerprint": fp, "evidence": evidence, "location": text(location, 200), "project": text(project, 80),
            "fix": text(fix, 200), "full_title": text(title, FULL_TEXT), "full_fix": text(fix, FULL_TEXT), "special": special, "found": 1, "score": 0.0, "filing": None}


def score_of(f):
    """The found-count priority lever: severity weight x log2(1 + found)."""
    return round(SEVERITY_WEIGHT[f["severity"]] * math.log2(1 + max(1, f["found"])), 2)


def apply_found(findings, found, ledger):
    """Found count and score per finding (a bundled one keeps its own count, found.json `members`); the list ends up
    highest score first."""
    issues, members = found.get("issues", {}), found.get("members", {})
    for f in findings:
        item = issues.get(ledger.get(f["fingerprint"]) or "", {})
        filed = issues.get((f["filing"] or {}).get("issue"), {})
        if filed.get("reopen_generation"):
            f["reopen_generation"] = filed["reopen_generation"]
        f["found"] = max(1, item.get("count", 1), members.get(f["fingerprint"] or "", {}).get("count", 1))
        f["score"] = score_of(f)
    findings.sort(key=lambda f: (-f["score"], RANK[f["severity"]], f["source"], f["job"], f["key"], f["title"]))


def reserved_class(f):
    """The reserved class a finding asks for (matched by the action, not the word), or None."""
    fields = [f["summary"], f["location"], text(f["evidence"].get("cause"))]
    for name, rx in RESERVED.items():
        if TITLE_PATTERNS.get(name, rx).search(f["title"]) or any(rx.search(field) for field in fields):
            return name
    return None


# ---- rubric -----------------------------------------------------------------------------

class Rubric:
    """What the rubric file allows; it can only narrow the code's allowances."""

    def __init__(self):
        self.loaded = False
        self.start_severities = set()
        self.start_sources = set()
        self.min_score = START_MIN_SCORE
        self.pattern_memory = False
        self.settings = {}
        self.gaps = []


def load_rubric(path, officer):
    rubric = Rubric()
    try:
        with open(path, encoding="utf-8") as fh:
            body = fh.read()
    except OSError:
        rubric.gaps.append("rubric %s unreadable, so nothing starts by itself" % os.path.basename(path))
        return rubric
    section = body.partition("## Settings the code reads")[2]
    settings = {m.group(1): [v.strip().lower() for v in m.group(2).split(",") if v.strip()]
                for m in re.finditer(r"^- ([a-z-]+): *(.*?) *$", section, re.M)}
    rubric.loaded = True
    rubric.settings = settings

    def narrow(key, allowed):
        asked = settings.get(key)
        if asked is None:
            return set(allowed)
        extra = [v for v in asked if v not in allowed]
        if extra:
            rubric.gaps.append("rubric %s names %s, which the code does not admit; ignored" % (key, ", ".join(extra)))
        return {v for v in asked if v in allowed}

    rubric.start_severities = narrow("start-severities", officer.severities)
    rubric.start_sources = narrow("start-sources", officer.sources)
    held = settings.get("hold-classes")
    if held is not None:
        missing = [c for c in RESERVED if c not in held]
        if missing:
            rubric.gaps.append("rubric hold-classes omits %s; held anyway" % ", ".join(missing))
    try:
        rubric.min_score = max(START_MIN_SCORE, float((settings.get("start-min-score") or [START_MIN_SCORE])[0]))
    except ValueError:
        rubric.gaps.append("rubric start-min-score is not a number; ignored")
    rubric.pattern_memory = (settings.get("pattern-memory") or ["on"])[0] != "off"
    return rubric


# ---- linear -----------------------------------------------------------------------------

class LinearError(RuntimeError):
    def __init__(self, code, message, doc=None):
        super().__init__("%s: %s" % (code, message))
        self.code = code
        self.message = message
        self.doc = doc if isinstance(doc, dict) else {}

    def written_ident(self):
        """The identifier a failed --verify write names in data.issue.identifier, or None."""
        data = self.doc.get("data")
        issue = data.get("issue") if isinstance(data, dict) else None
        return text(issue.get("identifier"), 20) or None if isinstance(issue, dict) else None


class Linear:
    """Budgeted Linear CLI calls and reads that need fields the CLI does not expose."""

    def __init__(self, budget=DEFAULT_MAX_LINEAR_CALLS, job=None):
        self.n, self.budget, self.job = 0, budget, job
        self.rate_limited = False
        self.teams = {}
        self.pr_links = {}  # item -> whether a GitHub pull request is linked to it, read once a run

    def reset(self, budget):
        self.n, self.budget, self.rate_limited = 0, budget, False

    def reserve(self):
        if self.rate_limited:
            raise LinearError("RATE_LIMITED", "Linear answered RATE_LIMITED earlier in this run")
        if self.n >= self.budget:
            raise LinearError("CALL_BUDGET", "Linear call budget of %d reached" % self.budget)
        self.n += 1

    def read_graphql(self, query, variables, operation):
        self.reserve()
        job = os.environ.get("LINEAR_JOB") or self.job or "officer:linear"
        try:
            return progress.graphql(progress.linear_header(), query, variables, time.monotonic() + 30, job, operation)
        except RuntimeError as exc:
            code = "RATE_LIMITED" if "rate limited" in str(exc) else "READ_ERROR"
            self.rate_limited = code == "RATE_LIMITED"
            raise LinearError(code, str(exc)) from None

    def filing_team(self, team):
        if team not in self.teams:
            query = ("query OfficerFilingTeams($keys:[String!]){teams(first:20,filter:{key:{in:$keys}})"
                     "{nodes{key issueEstimationType}}}")
            data = self.read_graphql(query, {"keys": sorted({team, "PC", "FLEET"})}, "OfficerFilingTeams")
            self.teams.update({t["key"]: t for t in dicts((data.get("teams") or {}).get("nodes"))})
        settings = self.teams.get(team, {})
        if not settings.get("issueEstimationType"):
            raise LinearError("TEAM_SETTINGS", "could not read Linear estimation settings for team " + team)
        return settings

    def linked_pr(self, ident):
        """Whether a GitHub pull request is attached to the item. A read that fails (other than a rate limit or the
        call budget, which raise, and keep raising without a request once Linear has rate-limited the run) answers
        False without caching it, so the item stays held by its assignee."""
        if ident not in self.pr_links:
            query = "query OfficerLinkedPr($id:String!){issue(id:$id){attachments(first:50){nodes{sourceType url}}}}"
            try:
                data = self.read_graphql(query, {"id": ident}, "OfficerLinkedPr")
            except LinearError as exc:
                if exc.code in RATE_OR_BUDGET:
                    raise
                return False
            nodes = dicts(((data.get("issue") or {}).get("attachments") or {}).get("nodes"))
            self.pr_links[ident] = any(text(n.get("sourceType")).lower() == "github" and "/pull/" in text(n.get("url"), 300) for n in nodes)
        return self.pr_links[ident]

    def __call__(self, args):
        self.reserve()
        job = os.environ.get("LINEAR_JOB") or self.job or "officer:linear"
        proc = subprocess.run(["linear-axi"] + args + ["--output", "json"], env=dict(os.environ, LINEAR_JOB=job), capture_output=True, check=False)
        try:
            # raw_decode: linear-verify may append plain text lines after the one JSON document.
            doc, _ = json.JSONDecoder().raw_decode(proc.stdout.decode("utf-8").lstrip())
            if not isinstance(doc, dict):
                raise ValueError
        except ValueError:
            raise LinearError("NO_JSON", "linear-axi %s returned no JSON (exit %d)" % (" ".join(args[0:2]), proc.returncode))
        if not doc.get("ok"):
            error = doc.get("error") if isinstance(doc.get("error"), dict) else {}
            self.rate_limited = error.get("code") == "RATE_LIMITED"
            raise LinearError(error.get("code", "unknown"), str(error.get("message", ""))[:120], doc)
        return doc.get("data") or {}



LOCATION_LINE = re.compile(r"^[^\S\r\n]*(?:[-*] +)?(?:\*\*)?(?:(?:code )?location(?: unknown)?|file):(?:\*\*)?[^\S\r\n]*[^\s*][^\r\n]*$", re.I | re.M)


# Linear's GitHub link assigns the PR author to the item, and agent PRs are opened from Lee's login (FLEET-929), so an
# assignment to Lee on an item with a linked PR says nothing about a person having it in hand. These are the strings
# linear-axi and the GraphQL read give for him (his name, his email), compared lower-cased.
LEE_ASSIGNEES = ("lee", "lee@propertycompass.co.uk")


def held_by_person(issue, lin):
    """Whether a person has the item in hand by assignment. False for no assignee, and for Lee on an item with a linked
    GitHub pull request (lin.linked_pr, read only for that case); any other assignee holds it."""
    who = text(issue.get("assignee")).strip().lower()
    if not who:
        return False
    ident = text(issue.get("identifier"), 20)
    return not (ident and who in LEE_ASSIGNEES and lin.linked_pr(ident))


LOCATION_HEADING = re.compile(r"^[^\S\r\n]*#{1,6}[^\S\r\n]+(?:code[^\S\r\n]+)?location[^\S\r\n]*#*[^\S\r\n]*$", re.I)
ANY_HEADING = re.compile(r"^[^\S\r\n]*#{1,6}(?:\s|$)")


def has_location(body):
    """A one-line 'Location: <path>' form, or a Location / Code location heading with a non-blank line under it before the next heading."""
    body = body or ""
    if LOCATION_LINE.search(body):
        return True
    lines = body.splitlines()
    for i, line in enumerate(lines):
        if LOCATION_HEADING.match(line):
            for nxt in lines[i + 1:]:
                if ANY_HEADING.match(nxt):
                    break
                if nxt.strip():
                    return True
    return False


def recurrence_line(old, issue):
    return "Recurrence of %s (closed as %s)." % (old, text(issue.get("state"), 40) or "closed")


def location_line(locations):
    known = sorted({text(loc, 200) for loc in locations if text(loc, 200)})
    return "Location: " + ", ".join(known) if known else "Location unknown: the finding did not identify a source file or code area"


def estimate_for(scale, size):
    scales = {"notUsed": (), "fibonacci": (1, 2, 3, 5, 8), "exponential": (1, 2, 4, 8),
              "linear": (1, 2, 3, 4, 5), "tShirt": (1, 2, 3, 4, 5)}
    if scale not in scales:
        raise LinearError("TEAM_SETTINGS", "unknown Linear estimation scale")
    points = scales[scale]
    return next((n for n in points if size <= n), points[-1] if points else None)

def issue_id(data):
    issue = data.get("issue") if isinstance(data.get("issue"), dict) else data
    return text(issue.get("identifier"), 20) or "unknown"


def is_closed(issue):
    """Done, canceled or a duplicate (Linear reports a duplicate's stateType as `duplicate`); else the state name."""
    kind = text(issue.get("stateType")).lower()
    return kind in CLOSED_TYPES if kind else text(issue.get("state")) in CLOSED_STATES


def is_duplicate(issue):
    """A person (or a fold) marked the item Duplicate: it is never reopened; its duplicate-of item stands for it."""
    kind = text(issue.get("stateType")).lower()
    return kind == "duplicate" if kind else text(issue.get("state")) == "Duplicate"


def fleet_labels(source_label, names, type_label="Bug"):
    """(labels, missing) an officer offers for a fleet finding: one Type, one Source and the area:fleet label, checked
    against its own team's labels. Filer.item_labels keeps only the Type (team FLEET has no Source or area labels)."""
    wanted = [type_label, source_label, FLEET_AREA]
    return wanted, [w for w in wanted if w.lower() not in names]


def label_names(lin, team):
    """The lower-cased label names of the team; an officer never creates a label."""
    labels = lin(["label", "list", "--team", team, "--limit", "250"])
    return {text(l.get("name")).lower() for l in dicts(labels.get("labels"))}


def paused_until(out, now):
    """Why Linear is paused after a rate limit, or None."""
    resume = read_json(os.path.join(out, RESUME_FILE), {}).get("resume_after", 0)
    return "Linear paused after a rate limit until %s" % iso(resume) if now < resume else None


def pause_for_rate_limit(out, now):
    write_if_changed(os.path.join(out, RESUME_FILE), json.dumps(
        {"resume_after": now + 3600, "resume_after_utc": iso(now + 3600)}) + "\n")


class Jev:
    """local-jev's yes/no answer to "is this the same issue?"; None when it cannot answer.

    Every answer it asks for is a `call` receipt and the caller's use of it a `decision` receipt
    (docs/local-jev-receipts.md): same() leaves the call's receipt id in .receipt and where the answer came from in
    .source (None when no local-jev is installed, so nothing is recorded), and decide() records the option used.
    """

    def __init__(self, path):
        self.path, self.calls, self.dead, self.gap = path, 0, not path or not os.path.exists(path or ""), None
        self.installed, self.down, self.receipt, self.source, self.caller = not self.dead, None, None, None, None
        if self.dead:
            self.gap = "local-jev not found at %s, so duplicates are found by fingerprint only" % (path or "(none)")

    def same(self, a, b, what="issue", subject=None, caller="officer-duplicate"):
        self.receipt, self.source, self.caller = None, None, caller
        if self.dead:
            self.source = "fallback:" + (self.down or "local-jev-down") if self.installed else None
            return None
        if self.calls >= JEV_CALLS_MAX:
            self.gap = "local-jev call cap of %d reached; later duplicate checks used fingerprints only" % JEV_CALLS_MAX
            self.source = "fallback:call-cap"
            return None
        self.calls += 1
        question = "Is report B the same %s as report A (the same defect in the same place)?" % what
        if what == "filing group":
            question = "Are these findings closely related enough to fix in one item, because they affect the same code area or show the same code smell?"
        yes, no = "same %s" % what, "different %s" % what
        state = {"report_a": a[:900], "report_b": b[:900]}
        call = {"caller": caller, "subject": subject, "model": None, "route": "jev.py:noul", "served_adapter": None,
                "request": {"state": state, "question": question, "criteria": {"true": yes, "false": no}},
                "pick": None, "confidence": None, "probabilities": None, "floor": JEV_SAME, "latency_ms": None, "error": None}
        started = time.monotonic()
        try:
            proc = subprocess.run(
                ["python3", self.path, "noul", question, "--true", yes, "--false", no, "--state", json.dumps(state)],
                capture_output=True, check=False, timeout=JEV_TIMEOUT, stdin=subprocess.DEVNULL,
                env=dict(os.environ, LOCAL_JEV_RECEIPTS="0"))  # this officer writes its own receipts
        except (OSError, subprocess.TimeoutExpired) as exc:
            self.dead, self.gap = True, "local-jev timed out, so duplicates are found by fingerprint only"
            self.down, self.source = "local-jev-down", "timeout" if isinstance(exc, subprocess.TimeoutExpired) else "fallback:local-jev-down"
            call.update(latency_ms=int((time.monotonic() - started) * 1000), error=type(exc).__name__)
            self.receipt = progress.jev_receipt("call", call)
            return None
        call["latency_ms"] = int((time.monotonic() - started) * 1000)
        if proc.returncode == 3:
            self.dead, self.gap = True, "local-jev unreachable, so duplicates are found by fingerprint only"
            self.down, self.source = "unreachable", "fallback:unreachable"
            call["error"] = "exit 3 (unreachable)"
            self.receipt = progress.jev_receipt("call", call)
            return None
        try:
            answer = json.loads(proc.stdout.decode("utf-8"))
            p = float(answer["noul"])
        except (ValueError, KeyError, TypeError):
            self.gap = "local-jev returned an unreadable answer once"
            self.source = "fallback:unreadable"
            call["error"] = "unreadable answer (exit %d)" % proc.returncode
            self.receipt = progress.jev_receipt("call", call)
            return None
        call.update(pick="true" if p > JEV_SAME else "false", confidence=max(p, 1.0 - p),
                    probabilities={"true": p, "false": 1.0 - p})
        self.receipt, self.source = progress.jev_receipt("call", call), "model"
        return p

    def decide(self, decision, subject=None, **extra):
        """Records the option the caller used ("true" or "false") for the last same(), when local-jev is installed."""
        if self.source is None:
            return None
        fields = {"receipt_id": self.receipt, "caller": self.caller, "subject": subject, "decision": decision,
                  "source": self.source, "overridden": False, "override_by": None, "corrected_decision": None}
        fields.update(extra)
        return progress.jev_receipt("decision", fields)


def finding_text(f):
    return "%s\n%s\n%s" % (f["title"], f["summary"], f["location"])


def summary_rows(todo):
    return [dict(f["filing"], fingerprint=f["fingerprint"], title=f["title"], source=f["source"], severity=f["severity"])
            for f in todo if f["filing"]]


def not_filed_lines(findings):
    """One line per reason for everything not filed this run (cap, call budget, rate limit, missing label), so the digest names the overflow."""
    reasons = collections.OrderedDict()
    for f in findings:
        filing = f.get("filing") or {}
        if filing.get("action") == "not-filed":
            reasons.setdefault(filing.get("reason", "not filed"), []).append(f)
    return ["Not filed (%s): %d, highest score first: %s" % (
        reason, len(items), "; ".join("%s (%s, score %.1f)" % (i["title"], i["severity"], i["score"])
                                      for i in sorted(items, key=lambda i: -i["score"])[:5]))
            for reason, items in reasons.items()]


class Filer:
    """Files findings in one team under the contract; one per officer run (the cache lasts a run)."""

    def __init__(self, officer, lin, team, date, out, ledger, found, jev, max_creates):
        self.officer, self.lin, self.team, self.date, self.out = officer, lin, team, date, out
        self.ledger, self.found, self.jev, self.max_creates = ledger, found, jev, max_creates
        self.cache, self.creates, self.bumps, self.dups = {}, 0, [], {}
        self.titles = {}  # team -> its newest items for exact-title lookups, read once a run (title_index)
        self.fleet_names = None  # the lower-cased label names of team FLEET, read once a run, only when fleet work is filed
        self.related = set()  # (item, closed item) links written this run, so several recurring lines link once

    def team_for(self, project):
        """The team a finding files in: FLEET for fleet work (fleet_work), else this Filer's own team."""
        return FLEET_TEAM if fleet_work(self.officer, project) else self.team

    def over_cap(self):
        return self.creates >= self.max_creates

    # reading
    def view_issue(self, ident):
        if ident not in self.cache:
            issue = self.lin(["issue", "view", ident, "--full"]).get("issue")
            self.cache[ident] = issue if isinstance(issue, dict) else {}
        return self.cache[ident]

    def search_hits(self, query, limit, team=None):
        found = self.lin(["issue", "search", query, "--team", team or self.team, "--limit", str(limit)]).get("issues")
        return [text(h.get("identifier"), 20) for h in dicts(found) if h.get("identifier")]

    def is_bundle(self, ident):
        return text(self.view_issue(ident).get("title"), 300).startswith(BUNDLE_PREFIX)

    def canonical(self, ident):
        """The single item a match on `ident` stands for: follow(ident), or None when that is another item and a bundle."""
        target = self.follow(ident)
        return None if target and target != ident and self.is_bundle(target) else target

    def follow(self, ident):
        """`ident` itself, or for an item in the Duplicate state the item its duplicate-of relation names (followed to
        the end); None when that item cannot be read."""
        hops = []
        while is_duplicate(self.view_issue(ident)):
            if ident in hops or len(hops) >= DUPLICATE_HOPS:
                return None
            hops.append(ident)
            try:
                if ident not in self.dups:
                    rels = self.lin(["issue", "relation", "list", ident]).get("relations")
                    self.dups[ident] = next((text(r.get("issue"), 300).split(" ")[0] for r in dicts(rels)
                                             if r.get("relation") == "duplicate-of" and text(r.get("issue"))), None)
                ident = self.dups[ident]
                if not ident or not self.view_issue(ident):
                    return None
            except LinearError as exc:
                if exc.code in RATE_OR_BUDGET:
                    raise
                return None
        return ident

    def existing_issue(self, fp, team=None):
        """(open, closed): the open Linear item of `team` (default: this Filer's) whose description carries the fingerprint, and the first closed one.

        Linear's search is fuzzy and returns no descriptions, so a hit counts only once its
        description holds the marker; the first EXISTING_VIEWS hits are read (once a run each).
        """
        marker = "%s:%s" % (self.officer.marker, fp)
        closed = None
        for ident in self.search_hits(marker, 5, team)[:EXISTING_VIEWS]:
            issue = self.view_issue(ident)
            if ident and marker in str(issue.get("description") or "") and not self.is_bundle(ident):
                ident = self.canonical(ident)
                if not ident:
                    continue
                if not is_closed(self.view_issue(ident)):
                    return ident, closed
                closed = closed or ident
        return None, closed

    def similar_issue(self, f):
        """(issue, confidence, near): a duplicate above JEV_SAME, else the best near match (or None)."""
        best, compared = (None, 0.0), set()
        for ident in [i for i in self.search_hits(f["title"], 5, self.team_for(f["project"])) if not self.is_bundle(i)][:JEV_CANDIDATES]:
            ident = self.canonical(ident)
            if not ident or ident in compared:
                continue
            compared.add(ident)
            issue = self.view_issue(ident)
            confidence = self.jev.same(finding_text(f), "%s\n%s" % (issue.get("title") or "", str(issue.get("description") or "")[:600]),
                                       subject=f["fingerprint"])
            self.jev.decide("true" if confidence is not None and confidence > JEV_SAME else "false", f["fingerprint"],
                            candidate=ident, officer=self.officer.id)
            if confidence is None:
                return None, 0.0, None
            if confidence > JEV_SAME:
                return ident, confidence, None
            related = self.jev.same(finding_text(f), "%s\n%s" % (issue.get("title") or "", str(issue.get("description") or "")[:600]),
                                    what="filing group", subject=f["fingerprint"])
            self.jev.decide("true" if related is not None and related >= JEV_COMBINE else "false", f["fingerprint"],
                            candidate=ident, officer=self.officer.id)
            if related is not None and related > best[1]:
                best = (ident, related)
        return None, 0.0, (best[0], best[1]) if best[0] and best[1] >= JEV_NEAR else None

    # writing
    def _write_body(self, fp, body):
        path = os.path.join(self.out, ".%s-%s-%s.md" % (self.officer.id, self.date, fp[:12]))
        with open(path, "w", encoding="utf-8") as fh:
            fh.write(body)
        return path

    def create(self, fp, title, body, labels, priority, project="", locations=(), size=1):
        """(issue, created, verify error): a new item; the caller has already searched for the fingerprint."""
        if str(priority) not in ("1", "2", "3", "4"):
            raise LinearError("MISSING_PRIORITY", "new Linear item needs a priority")
        if not has_location(body):
            opening, _, rest = body.partition("\n")
            body = "\n".join(part for part in (opening, location_line(locations), rest) if part)
        team = self.team_for(project)
        estimate = estimate_for(self.lin.filing_team(team)["issueEstimationType"], size)
        path = self._write_body(fp, body)
        try:
            cmd = ["issue", "create", "--team", team, "--title", title, "--body-file", path, "--priority", priority]
            if estimate is not None:
                cmd += ["--estimate", str(estimate)]
            for label in labels:
                cmd += ["--label", label]
            self.lin(cmd + ["--dry-run"])
            self.creates += 1
            # What the run already knew of the team's titles, so a mismatched create is told from older same-title items
            # (a cluster reads the list before it creates; a single does not spend a call on it).
            before_known, before = team in self.titles, {h["identifier"] for h in self.titles.get(team, ())}
            try:
                ident = issue_id(self.lin(cmd + ["--verify"]))
                self.note_title(ident, title, project)
                return ident, True, None
            except LinearError as exc:
                if exc.code in RATE_OR_BUDGET:
                    raise
                # --verify writes before it reads back, so the item may exist; a created item is never
                # reported failed or left out of the ledger. Linear search matches neither the hex fingerprint nor
                # these titles, so look for it by the identifier the error names, else for the one new open item of
                # exactly this title in the team's list.
                found, extra = exc.written_ident(), []
                try:
                    for wait in VERIFY_SEARCH_WAITS if not found else ():
                        time.sleep(wait)
                        # With the list read before the write, every new same-title item came from this one create: the
                        # tool can write it twice (linear-axi retries a create whose mismatch output looks like a 401),
                        # so the lowest is the item and the rest are named for a person to close. Without that list,
                        # only a unique match is this create's.
                        hits = self.open_titles(title, fleet_work(self.officer, project), refresh=True, exclude=before)
                        if hits and (before_known or len(hits) == 1):
                            found, extra = hits[0], hits[1:]
                            break
                except LinearError as search_exc:
                    if search_exc.code in RATE_OR_BUDGET:
                        raise
                    raise LinearError(exc.code, "%s (then title search failed: %s)" % (exc.message, search_exc))
                if not found:
                    raise
                self.note_title(found, title, project)
                return found, True, str(exc) + ("; the write made %d more item(s) of this title: %s" % (len(extra), ", ".join(extra)) if extra else "")
        finally:
            if os.path.exists(path):
                os.remove(path)

    def update_body(self, ident, fp, body, *, priority=None):
        path = self._write_body(fp, body)
        try:
            cmd = ["issue", "update", ident, "--body-file", path]
            if priority is not None:
                cmd += ["--priority", str(priority)]
            self.lin(cmd + ["--dry-run"])
            try:
                self.lin(cmd + ["--verify"])
            except LinearError as exc:
                # Linear rewrites a stored body (auto-links, escapes), so a mismatch means written, not failed.
                if exc.code == "VERIFY_MISMATCH" and priority is not None:
                    self.cache.pop(ident, None)
                    if str(self.view_issue(ident).get("priority")) != str(priority):
                        raise
                elif not (exc.written_ident() or exc.code == "VERIFY_MISMATCH"):
                    raise
        finally:
            if os.path.exists(path):
                os.remove(path)
        self.cache.pop(ident, None)

    def title_index(self, refresh=False, team=None):
        """The newest TITLE_INDEX_ITEMS items of `team` (default: this Filer's) as dicts (identifier, title, project, stateType), read once a run.

        `issue list` reads Linear's data, not its full-text index: `issue search` misses long, punctuated titles
        (even many minutes after the write), so no exact-title lookup relies on it. One call, however many pages.
        """
        team = team or self.team
        if team not in self.titles or refresh:
            data = self.lin(["issue", "list", "--team", team, "--all", "--max-items", str(TITLE_INDEX_ITEMS),
                             "--limit", str(TITLE_INDEX_PAGE), "--fields", "project,stateType"])
            self.titles[team] = [h for h in dicts(data.get("issues")) if h.get("identifier")]
        return self.titles[team]

    def note_title(self, ident, title, project):
        """Adds an item this run wrote to the title index, so a later lookup of its title finds it."""
        team = self.team_for(project)
        if team in self.titles and ident not in {h["identifier"] for h in self.titles[team]}:
            self.titles[team].append({"identifier": ident, "title": title, "project": None})

    def open_titles(self, title, fleet=None, refresh=False, exclude=(), closed=False):
        """Open exact-title matches, or closed matches with closed=True, lowest number first.
        `fleet` True reads team FLEET, so a fleet cluster never shares an item with a PropertyCompass2 one; False reads
        this Filer's own team and skips any item still in the Fleet project (filed there before fleet work moved to
        team FLEET); None reads the own team without that filter.
        `refresh` reads the list again, for an item written since the run's first lookup; `exclude` skips identifiers
        that existed before the write being looked for.
        """
        want = title.strip().lower()
        hits = []
        for h in self.title_index(refresh, FLEET_TEAM if fleet else None):
            ident = text(h.get("identifier"), 20)
            if text(h.get("title"), 300).lower() != want or is_closed(h) != closed or ident in exclude:
                continue
            if fleet or fleet is None or text(h.get("project"), 80).lower() != FLEET_PROJECT.lower():
                hits.append(ident)
        return sorted(hits, key=lambda i: (int(re.sub(r"\D", "", i) or 0), i))

    def open_by_title(self, title, oldest=True, fleet=None, refresh=False, exclude=()):
        """The open item with exactly this title (see open_titles): the lowest PC number when `oldest`, else only
        when the match is unique."""
        hits = self.open_titles(title, fleet, refresh, exclude)
        return hits[0] if hits and (oldest or len(hits) == 1) else None

    def raised_priority(self, issue, additions=1):
        """One step up per addition, capped at Urgent; None (no priority write) for an item a person has in hand:
        assigned (held_by_person) or started."""
        if held_by_person(issue, self.lin) or text(issue.get("stateType")).lower() == "started":
            return None
        current = int(issue.get("priority") or 0)
        return max(1, (current or 5) - additions)

    def relate(self, ident, old):
        """Links a recurrence to the closed item it repeats, once a run per pair; the error text, or None."""
        if (ident, old) in self.related:
            return None
        try:
            self.lin(["issue", "relation", "add", ident, "--related", old, "--dry-run"])
            self.lin(["issue", "relation", "add", ident, "--related", old, "--verify"])
        except LinearError as exc:
            if exc.code in RATE_OR_BUDGET:
                raise
            return str(exc)
        self.related.add((ident, old))
        return None

    def recur(self, f, old, label_set, describe, priority=None):
        """A finding whose matched item is closed: the closed item is never written; a new item names and links it."""
        wanted, reason = self.item_labels(f, label_set)
        if reason or self.over_cap():
            self.ledger.pop(f["fingerprint"], None)
            f["filing"] = {"action": "not-filed", "reason": "%s is closed; %s" % (old, reason or "over max-creates for this run")}
            return
        self.ledger.pop(f["fingerprint"], None)
        recurrence = recurrence_line(old, self.view_issue(old))
        f["filing"] = {"action": "failed", "reason": "recurrence of closed %s not filed" % old}
        ident, created, verify = self.create(f["fingerprint"], f["title"], describe(f, recurrence=recurrence), wanted,
                                             priority or PRIORITY[f["severity"]], f["project"], [f["location"]])
        self.ledger[f["fingerprint"]] = ident
        self.found.setdefault("issues", {})[ident] = {"count": 1, "last": self.date}
        f["filing"] = {"action": "created" if created else "exists", "issue": ident, "recurrence_of": old}
        f["issue_hint"] = ident
        if verify:
            f["filing"]["verify"] = verify
        error = self.relate(ident, old)
        if error:
            f["filing"]["relation_error"] = error

    def bump(self, ident, f):
        """Record the recurrence or combine the new instance on the existing item; None, with no write, when the item
        is closed (the caller files the recurrence elsewhere: settle_bumps)."""
        today = self.found.setdefault("issues", {}).setdefault(ident, {})
        issue = self.view_issue(ident)
        if is_closed(issue):
            return None
        desc = str(issue.get("description") or "")
        marker = "%s:%s" % (self.officer.marker, f["fingerprint"])
        combined = f["filing"]["action"] == "combined" and marker not in desc
        match = self.officer.found_re.search(desc)
        same_day = match and match.group(3) == self.date
        if not combined and (same_day or today.get("last") == self.date):
            count = int(match.group(1)) if same_day else today.get("count", 1)
            today.update(count=count, last=self.date)
            today.pop("closed", None)
            return count
        count, first = (int(match.group(1)) + int(not same_day or combined), match.group(2)) if match else (2, self.date)
        found_line = self.officer.found_line(count, first, self.date)
        new = desc[:match.start()] + found_line + desc[match.end():] if match else desc.rstrip("\n") + "\n" + found_line
        if combined:
            new += "\n\nCombined related finding (%s): %s. %s\n%s" % (self.date, f["title"], f["summary"], location_line([f["location"]]))
            new += "\n" + marker
        self.update_body(ident, f["fingerprint"], new, priority=self.raised_priority(issue) if combined else None)
        today.update(count=count, last=self.date)
        today.pop("closed", None)
        if not same_day:
            body = "Seen again on %s by the %s (found %d times)." % (self.date, self.officer.label, count)
            self.lin(["issue", "comment", ident, "--body", body, "--dry-run"])
            self.lin(["issue", "comment", ident, "--body", body, "--verify"])
        return count

    def fleet_label_names(self):
        """The lower-cased label names of team FLEET, read once a run."""
        if self.fleet_names is None:
            self.fleet_names = label_names(self.lin, FLEET_TEAM)
        return self.fleet_names

    def item_labels(self, f, label_set):
        """(labels, reason not to file or None): label_set's labels in team PC; fleet work files in team FLEET with
        exactly one Type label (label_set's first), as that team has no Source or area labels."""
        wanted, missing = label_set(f)
        team = self.team_for(f["project"])
        if team == FLEET_TEAM:
            wanted = wanted[:1]
            try:
                names = self.fleet_label_names()
            except LinearError as exc:
                if exc.code in RATE_OR_BUDGET:
                    raise
                return wanted, "label lookup failed in team %s: %s" % (FLEET_TEAM, exc)
            missing = [w for w in wanted if w.lower() not in names]
        elif FLEET_AREA in wanted:
            return wanted, "%s is only for fleet work" % FLEET_AREA
        if missing:
            return wanted, "label(s) not found in team %s: %s" % (team, ", ".join(missing))
        return wanted, None

    # one finding, one item
    def queue_match(self, f, ident, action="exists", confidence=None):
        self.ledger[f["fingerprint"]] = ident
        f["filing"], f["issue_hint"] = {"action": action, "issue": ident}, ident
        if confidence is not None:
            f["filing"]["confidence"] = round(confidence, 2)
        self.bumps.append(f)

    def file_single(self, f, label_set, describe, priority=None):
        """Searches for the finding (fingerprint, then local-jev), then files it or queues a Found bump.

        label_set(f) -> (labels, missing labels); describe(f, near=None, recurrence=None) -> the item body.
        RATE_LIMITED and CALL_BUDGET are raised to the caller after the finding is marked failed.
        """
        try:
            wanted, reason = self.item_labels(f, label_set)
            if reason:
                f["filing"] = {"action": "not-filed", "reason": reason}
                return
            ident, closed = self.existing_issue(f["fingerprint"], self.team_for(f["project"]))
            if ident or closed:
                self.queue_match(f, ident or closed)
                return
            near = None
            if not self.jev.dead:
                ident, confidence, near = self.similar_issue(f)
                if ident:
                    self.queue_match(f, ident, "duplicate", confidence)
                    return
                if near and near[1] >= JEV_COMBINE:
                    self.queue_match(f, near[0], "combined", near[1])
                    return
            self.file_new(f, wanted, describe, near, priority)
        except LinearError as exc:
            f["filing"] = {"action": "failed", "reason": str(exc)}
            if exc.code in RATE_OR_BUDGET:
                raise

    def file_new(self, f, wanted, describe, near=None, priority=None):
        """Creates the finding's own item; near, (item, confidence), names a related item it is not treated as."""
        if self.over_cap():
            f["filing"] = {"action": "not-filed", "reason": "over max-creates for this run"}
            return
        ident, created, verify = self.create(f["fingerprint"], f["title"], describe(f, near=near), wanted,
                                             priority or PRIORITY[f["severity"]], f["project"], [f["location"]])
        self.ledger[f["fingerprint"]] = ident
        self.found.setdefault("issues", {})[ident] = {"count": 1, "last": self.date} if created else self.found.get("issues", {}).get(ident, {})
        f["filing"] = {"action": "created" if created else "exists", "issue": ident}
        f["issue_hint"] = ident
        if verify:
            f["filing"]["verify"] = verify
        if near:
            f["filing"]["near_match"] = {"issue": near[0], "confidence": round(near[1], 2)}

    def settle_bumps(self, label_set=None, describe=None, on_closed=None):
        """Apply queued recurrence and duplicate updates before filing bundles. A match that is closed is never
        written: on_closed(f, item), when given, takes a bundled finding (to its area bundle); any other is filed
        as a new item that names and links the closed one (recur), or, with no describe, reported not filed."""
        for f in self.bumps:
            ident = f["filing"]["issue"]
            try:
                count = self.bump(ident, f)
                if count is None:
                    if on_closed and on_closed(f, ident):
                        continue
                    if describe is None:
                        self.ledger.pop(f["fingerprint"], None)
                        f["filing"] = {"action": "not-filed", "reason": "%s is closed" % ident}
                        continue
                    if f["filing"]["action"] == "combined":
                        near = (ident, f["filing"].get("confidence", JEV_COMBINE))
                        self.ledger.pop(f["fingerprint"], None)
                        wanted, reason = self.item_labels(f, label_set)
                        if reason:
                            f["filing"] = {"action": "not-filed", "reason": reason}
                            continue
                        self.file_new(f, wanted, describe, near)
                        continue
                    self.recur(f, ident, label_set, describe)
                    continue
                f["filing"]["found"] = count
                f["filing"].pop("closed", None)
                f["issue_hint"] = ident
            except LinearError as exc:
                if f["filing"]["action"] == "combined":
                    self.ledger.pop(f["fingerprint"], None)
                f["filing"].update(action="failed", reason=str(exc), closed=True)
                if exc.code in RATE_OR_BUDGET:
                    raise


# ---- bundles ------------------------------------------------------------------------------

def bundle_title(area, family, part):
    return "%s%s (%s)%s" % (BUNDLE_PREFIX, area, family, " part %d" % part if part > 1 else "")


def bundle_lines(desc):
    """{fingerprint: member} from a bundle body's checklist (the `### <file>` heading names each line's file)."""
    members, where = {}, ""
    for line in str(desc or "").splitlines():
        head = BUNDLE_HEAD.match(line)
        if head:
            where = "" if head.group(1) == NO_FILE else head.group(1)
            continue
        m = BUNDLE_LINE.match(line)
        if m:
            title, severity, note = m.group(4), "low", ""
            tail = re.match(r"^(.*) \((critical|high|medium|low)\)(?:; (.*))?$", title)
            if tail:
                title, severity, note = tail.group(1), tail.group(2), tail.group(3) or ""
            members[m.group(3)] = {"title": title, "file": where, "severity": severity,
                                   "state": "fixed" if m.group(1) in ("x", "X") else "open", **({"note": note} if note else {})}
    return members


class Bundles:
    """One open Linear item per (source family, feature area): new findings are appended to it as checklist lines.

    The library header owns the rule. State lives in the lane's bundles.json: each bundle's family, area, part, item,
    labels and members (fingerprint -> title, file, severity, open or fixed), so a body is always rebuilt from state and a
    line is never lost. A run uses place() for every bundled finding (no Linear call), tick() for a finding marked
    resolved, then write() (the Linear calls), then save().
    """

    def __init__(self, filer, cap=DEFAULT_BUNDLE_CAP, area=None):
        self.filer, self.cap, self.area = filer, max(1, cap), area
        self.path = os.path.join(filer.out, BUNDLE_FILE)
        self.state = read_json(self.path, {})
        self.bundles = self.state.setdefault("bundles", {})
        self.member_of = self.state.setdefault("member_of", {})
        self.pending = collections.OrderedDict()  # key -> [(finding, note)]
        self.dirty, self.seen, self.unkeyed, self.due = set(), {}, [], set()

    def save(self):
        write_json(self.path, self.state)

    @staticmethod
    def key_of(b):
        return (b["family"], b["area"], b["fleet"])

    def key(self, f):
        """(family, area, fleet); an area left None is asked of `area(f)` only now, once Linear is in use."""
        if f["bundle"].get("area") is None:
            f["bundle"]["area"] = self.area(f)
        return (f["bundle"]["family"], f["bundle"]["area"], fleet_work(self.filer.officer, f["project"]))

    def open_parts(self, key):
        return sorted((b for b in self.bundles.values() if self.key_of(b) == key and not b.get("closed")), key=lambda b: b["part"])

    def filing(self, f, b, new):
        f["filing"] = {"action": "bundled", "issue": b["issue"], "bundle": bundle_title(b["area"], b["family"], b["part"]), "new": new}
        f["issue_hint"] = b["issue"]

    def count(self, f):
        """Raises the finding's own Found count once a day (found.json `members`), so a bundled finding still scores."""
        old = self.filer.found.get("issues", {}).get(self.filer.ledger.get(f["fingerprint"]) or "", {}).get("count", 0)
        rec = self.filer.found.setdefault("members", {}).setdefault(f["fingerprint"], {"count": 0, "last": None})
        if rec["last"] != self.filer.date:
            rec.update(count=max(rec["count"], old) + 1, last=self.filer.date)

    def place(self, f):
        """Where a bundled finding goes, with no Linear call: its open bundle, its older single item (legacy, bumped as
        before until a person closes it), or the area's queue. Returns "bundled", "legacy" or "queued"."""
        fp = f["fingerprint"]
        self.seen[fp] = f
        self.count(f)
        b = self.bundles.get(self.member_of.get(fp, ""))
        if b and b.get("closed") and b.get("issue"):
            # Its bundle was closed on an earlier run: never written again. The finding goes to the area's open bundle,
            # its line naming the closed one.
            del self.member_of[fp]
            self.unkeyed.append((f, RECUR + b["issue"]))
            return "queued"
        if b:
            m = b["members"][fp]
            if (m["title"], m["file"], m["severity"]) != (f["title"], f["location"], f["severity"]):
                m.update(title=f["title"], file=f["location"], severity=f["severity"])
                self.dirty.add(b["fp"])
            if b.get("issue"):
                self.filing(f, b, False)
                if not self.written(b):
                    self.dirty.add(b["fp"])
                if b.get("checked") != self.filer.date:
                    self.due.add(b["fp"])  # read once a day, so a bundle a person closed or started is noticed
                return "bundled"
            self.dirty.add(b["fp"])
            return "queued"
        if fp in self.filer.ledger and not b:
            ident = self.filer.ledger[fp]
            f["filing"], f["issue_hint"] = {"action": "exists", "issue": ident}, ident
            if self.filer.found.get("issues", {}).get(ident, {}).get("closed"):
                f["filing"]["closed"] = True
            self.filer.bumps.append(f)
            return "legacy"
        self.unkeyed.append((f, ""))
        return "queued"

    def requeue(self, f, old):
        """A bundled finding whose matched single item is closed: it goes to its area bundle, its line naming that item
        as recurred, or, for a related (combined) match, keeping only its near-match note."""
        if not f.get("bundle"):
            return False
        combined = f["filing"]["action"] == "combined"
        self.filer.ledger.pop(f["fingerprint"], None)
        f["filing"] = None
        f.pop("issue_hint", None)
        self.unkeyed.append((f, "" if combined else RECUR + old))
        return True

    def dedupe(self, label_set):
        """Match existing single items before sending unmatched findings to bundles."""
        keep = []
        for f, note in self.unkeyed:
            _, reason = self.filer.item_labels(f, label_set)
            if reason:
                f["filing"] = {"action": "not-filed", "reason": reason}
                continue
            if note:
                keep.append((f, note))
                continue
            ident, closed = self.filer.existing_issue(f["fingerprint"], self.filer.team_for(f["project"]))
            ident = ident or closed
            if ident:
                self.filer.queue_match(f, ident)
                continue
            if not self.filer.jev.dead:
                ident, confidence, near = self.filer.similar_issue(f)
                if near:
                    f["bundle"]["near"] = "near match %s, local-jev %.2f" % near
                if ident:
                    self.filer.queue_match(f, ident, "duplicate", confidence)
                    continue
                if near and near[1] >= JEV_COMBINE:
                    self.filer.queue_match(f, near[0], "combined", near[1])
                    continue
            keep.append((f, note))
        self.unkeyed = keep

    def resolve_duplicates(self):
        """A recurrence on a bundle a person marked Duplicate goes where its duplicate-of relation points, never to the
        Duplicate itself: onto the canonical bundle when this lane tracks it, as a match of the canonical single item,
        or otherwise (another lane's bundle, or an item that cannot be read) back to the queue for the usual search and
        filing, leaving that item untouched."""
        for bfp in sorted(self.due):
            b = self.bundles.get(bfp)
            recurring = [fp for fp in (b or {}).get("members", {}) if fp in self.seen]
            if not b or not b.get("issue") or not recurring:
                continue
            try:
                if not is_duplicate(self.filer.view_issue(b["issue"])):
                    continue
                target = self.filer.follow(b["issue"])
                holder = None
                if target and self.filer.is_bundle(target):
                    holder = next((h for h in self.bundles.values() if h is not b and h.get("issue") == target), None)
                    target = None
            except LinearError as exc:
                if exc.code in RATE_OR_BUDGET:
                    raise
                continue
            b["closed"] = True
            self.due.discard(bfp)
            self.dirty.discard(bfp)
            for fp in recurring:
                f, m = self.seen[fp], b["members"].pop(fp)
                del self.member_of[fp]
                if holder:
                    holder["members"][fp] = dict(m, state="open")
                    self.member_of[fp] = holder["fp"]
                    self.dirty.add(holder["fp"])
                    self.due.add(holder["fp"])
                elif target:
                    self.filer.queue_match(f, target)
                else:
                    f["filing"] = None
                    f.pop("issue_hint", None)
                    self.unkeyed.append((f, ""))

    def tick(self, fp):
        """Marks a finding resolved: its box is ticked, never removed."""
        b = self.bundles.get(self.member_of.get(fp, ""))
        if b and b["members"][fp]["state"] != "fixed":
            b["members"][fp]["state"] = "fixed"
            if not b.get("closed"):
                self.dirty.add(b["fp"])

    def needs_linear(self):
        return bool(self.pending or self.unkeyed or self.due) or any(fp in self.bundles for fp in self.dirty)

    def body(self, b):
        off = self.filer.officer
        members = b["members"]
        open_n = sum(1 for m in members.values() if m["state"] == "open")
        worst = min((m["severity"] for m in members.values() if m["state"] == "open"), key=lambda s: RANK[s], default="low")
        lines = ["Filed by the %s from its automated %s findings." % (off.label, b["family"]),
                 "What it is for: the %s findings in %s, kept in one item so one worker fixes and tests them in one pull request." % (b["family"], b["area"]),
                 "Epic: not assigned; whoever triages this picks one.", "",
                 "Severity: %s. Area: %s. Open: %d of %d. A new finding is added here until %d are open, then it starts the next part." % (
                     worst, b["area"], open_n, len(members), self.cap),
                 "A ticked box is a finding marked resolved; a line is never removed.",
                 location_line(m["file"] for m in members.values()), ""]
        if b.get("last_reopened"):
            lines.extend(["Reopened after recurrence on %s." % b["last_reopened"], ""])
        by_file = collections.OrderedDict()
        for fp, m in sorted(members.items(), key=lambda kv: (kv[1]["file"] or "￿", kv[1]["title"], kv[0])):
            by_file.setdefault(m["file"] or NO_FILE, []).append((fp, m))
        for where, rows in by_file.items():
            lines.append("### %s" % where)
            for fp, m in rows:
                lines.append("- [%s] %s:%s %s (%s)%s" % ("x" if m["state"] == "fixed" else " ", off.marker, fp, m["title"], m["severity"],
                                                        "; " + m["note"] if m.get("note") else ""))
        # No trailing newline: Linear trims it, and `create --verify` then reports a mismatch on a good create.
        return "\n".join(lines) + "\n%s:%s" % (off.marker, b["fp"])

    def new_bundle(self, key, part, labels, project):
        family, area, fleet = key
        serial = self.state.setdefault("serial", {})
        n = serial["|".join((family, area, str(fleet)))] = serial.get("|".join((family, area, str(fleet))), 0) + 1
        bfp = fingerprint("bundle", family, "%s|%s|%d" % ("fleet" if fleet else "pc", area, n))
        b = {"fp": bfp, "family": family, "area": area, "fleet": fleet, "part": part, "issue": None, "labels": labels,
             "project": project, "members": {}, "sha": None}
        self.bundles[bfp] = b
        return b

    def add(self, b, f, note):
        fp = f["fingerprint"]
        old = self.bundles.get(self.member_of.get(fp, ""))
        if old and old is not b:
            del old["members"][fp]
        extra = "; ".join(x for x in (f["bundle"].get("line"), f["bundle"].get("near"), note) if x)
        b["members"][fp] = {"title": f["title"], "file": f["location"], "severity": f["severity"], "state": "open", **({"note": extra} if extra else {})}
        if note.startswith(RECUR):
            b["members"][fp]["recurred"] = note[len(RECUR):]
        self.member_of[fp] = b["fp"]
        self.dirty.add(b["fp"])

    def room(self, b):
        return 0 if b.get("started") else self.cap - sum(1 for m in b["members"].values() if m["state"] == "open")

    def check(self, b):
        """Check whether a bundle is writable; a closed bundle's recurring findings move on to the area's open bundle."""
        issue = self.filer.view_issue(b["issue"])
        b["checked"] = self.filer.date
        self.due.discard(b["fp"])
        closed = is_closed(issue)
        b["closed"] = closed
        if closed:
            recurring = [fp for fp in b["members"] if fp in self.seen and self.member_of.get(fp) == b["fp"]]
            if b["fleet"] and not b["issue"].startswith(FLEET_TEAM + "-") and recurring:
                canonical = self.filer.open_by_title(bundle_title(b["area"], b["family"], b["part"]), fleet=True)
                if canonical:
                    actual = self.filer.view_issue(canonical)
                    members = bundle_lines(actual.get("description"))
                    if all(fp in members for fp in recurring):
                        for fp, member in members.items():
                            b["members"].setdefault(fp, member)
                            self.member_of.setdefault(fp, b["fp"])
                        b.update(issue=canonical, closed=False, started=actual.get("stateType") == "started")
                        self.dirty.add(b["fp"])
                        return True
            self.dirty.discard(b["fp"])
            if not is_duplicate(issue):
                # A closed bundle is never written again: its findings seen this run go to the area's open bundle.
                for fp in recurring:
                    del self.member_of[fp]
                    self.pending.setdefault(self.key_of(b), []).append((self.seen[fp], RECUR + b["issue"]))
            return False
        b["started"] = text(issue.get("stateType")).lower() == "started"
        return True

    def adopt(self, key, part):
        """Adopt an existing exact-title bundle and recover its checklist."""
        family, area, fleet = key
        title = bundle_title(area, family, part)
        held = {b["issue"] for b in self.bundles.values() if b.get("issue")}
        ident = self.filer.open_by_title(title, fleet=fleet, exclude=held)
        if not ident:
            for candidate in self.filer.open_titles(title, fleet=fleet, exclude=held, closed=True):
                stored = self.filer.view_issue(candidate)
                if not is_duplicate(stored) and bundle_lines(stored.get("description")):
                    ident = candidate
                    break
        if not ident:
            return None
        issue = self.filer.view_issue(ident)
        b = self.new_bundle(key, part, None, "")
        b["issue"] = ident
        b["closed"] = is_closed(issue)
        b["started"] = text(issue.get("stateType")).lower() == "started"
        for fp, m in bundle_lines(issue.get("description")).items():
            # Recover lines even if the lane only remembers a previous closed bundle.
            held = self.bundles.get(self.member_of.get(fp, ""))
            if fp not in self.member_of or held is None or held.get("closed"):
                b["members"][fp] = m
                self.member_of[fp] = b["fp"]
        return b

    def digest(self, b):
        return hashlib.sha256(self.body(b).encode("utf-8")).hexdigest()

    def written(self, b):
        """True when the bundle's open item holds its body as the state has it now."""
        return bool(b and b.get("issue") and not b.get("closed") and b.get("sha") == self.digest(b))

    def flush(self, b):
        body = self.body(b)
        sha = hashlib.sha256(body.encode("utf-8")).hexdigest()
        if b["issue"] and sha == b.get("sha"):
            self.dirty.discard(b["fp"])
            return None
        verify = None
        worst = min((m["severity"] for m in b["members"].values()), key=lambda s: RANK[s], default="low")
        if b["issue"]:
            issue = self.filer.view_issue(b["issue"])
            previous = bundle_lines(issue.get("description"))
            additions = len(b["members"].keys() - previous.keys()) if previous else 0
            priority = self.filer.raised_priority(issue, additions) if additions else None
            self.filer.update_body(b["issue"], b["fp"], body, priority=priority)
        else:
            b["issue"], _, verify = self.filer.create(b["fp"], bundle_title(b["area"], b["family"], b["part"]), body, b["labels"],
                                                      PRIORITY[worst], b["project"], size=len(b["members"]))
        self.filer.ledger[b["fp"]] = b["issue"]
        b["sha"] = sha
        self.dirty.discard(b["fp"])
        return verify

    def write(self, label_set):
        """Appends the queued findings to their area bundles and rewrites every changed bundle; Linear errors other than
        RATE_LIMITED and CALL_BUDGET are named on the findings concerned and the next bundle goes on."""
        for f, note in self.unkeyed:
            self.pending.setdefault(self.key(f), []).append((f, note))
        self.unkeyed = []
        # Areas in the order of their best finding (seen is in score order), then any other changed bundle.
        seen = [self.key_of(self.bundles[self.member_of[fp]]) if fp in self.member_of else self.key(f) for fp, f in self.seen.items()]
        changed = [self.key_of(self.bundles[fp]) for fp in sorted(self.dirty | self.due) if fp in self.bundles]
        wanted = set(self.pending) | set(changed)
        keys = [k for k in seen if k in wanted] + list(self.pending) + changed
        for key in list(collections.OrderedDict.fromkeys(keys)):
            queue = self.pending.pop(key, [])
            try:
                self.write_key(key, queue, label_set)
            except LinearError as exc:
                for f in [f for f, _ in queue] + list(self.seen.values()):
                    holding = self.bundles.get(self.member_of.get(f["fingerprint"]))
                    if not f["filing"] or "pending" in f["filing"] or (holding and holding.get("closed")):
                        f["filing"] = {"action": "failed", "reason": str(exc)}
                if exc.code in RATE_OR_BUDGET:
                    raise

    def write_key(self, key, queue, label_set):
        candidates = [b for b in self.bundles.values() if self.key_of(b) == key
                      and (not b.get("closed") or b["fp"] in self.due)]
        for b in sorted(candidates, key=lambda b: b["part"]):
            if b["fp"] not in self.dirty and b["fp"] not in self.due and not queue:
                continue
            if not b["issue"] and self.filer.over_cap():
                for fp in b["members"]:
                    f = self.seen.get(fp)
                    if f is not None and (not f["filing"] or "pending" in f["filing"]):
                        f["filing"] = {"action": "not-filed", "reason": "over max-creates for this run"}
                continue
            if b["issue"] and not self.check(b):
                for fp in b["members"]:
                    if fp in self.seen and self.member_of.get(fp) == b["fp"]:
                        self.seen[fp]["filing"]["closed"] = True
                queue.extend(self.pending.pop(key, []))
                continue
            self.fill(b, queue)
            if b["issue"] or b["members"]:
                self.flush_into(b)
        labels, reason = self.filer.item_labels(queue[0][0], label_set) if queue else (None, None)
        if reason:
            for f, _ in queue:
                f["filing"] = {"action": "not-filed", "reason": reason}
            queue[:] = []
        tries = 0
        while queue and tries < BUNDLE_PARTS_MAX:
            tries += 1
            used = {b["part"] for b in self.bundles.values() if self.key_of(b) == key}
            part = next(p for p in range(1, len(used) + 2) if p not in used)
            b = self.adopt(key, part)
            if b is None:
                if self.filer.over_cap():
                    break
                b = self.new_bundle(key, part, labels, queue[0][0]["project"])
            elif not b["labels"]:
                b["labels"], b["project"] = labels, queue[0][0]["project"]
            if b.get("closed"):
                # A closed bundle adopted from Linear is never written again: a finding it lists goes on to an open part,
                # its line naming the closed bundle.
                for i, (f, note) in enumerate(queue):
                    if f["fingerprint"] in b["members"] and self.member_of.get(f["fingerprint"]) == b["fp"]:
                        del self.member_of[f["fingerprint"]]
                        queue[i] = (f, note or RECUR + b["issue"])
                continue
            self.fill(b, queue)
            self.flush_into(b)
        for f, _ in queue:
            f["filing"] = {"action": "not-filed", "reason": "over max-creates for this run" if self.filer.over_cap()
                           else "no bundle with room after %d parts" % BUNDLE_PARTS_MAX}

    def fill(self, b, queue):
        while queue and self.room(b) > 0:
            f, note = queue.pop(0)
            self.add(b, f, note)
            f["filing"] = {"pending": b["fp"]}

    def flush_into(self, b):
        verify = self.flush(b)
        for fp in b["members"]:
            f = self.seen.get(fp)
            if f is not None and (not f["filing"] or f["filing"].get("pending") == b["fp"] or f["filing"].get("action") == "bundled"):
                new = bool(f["filing"] and f["filing"].get("pending") == b["fp"])
                self.filing(f, b, new)
                if verify and new:
                    f["filing"]["verify"] = verify
                if b["members"][fp].get("recurred") and new:
                    old = b["members"][fp]["recurred"]
                    f["filing"]["recurrence_of"] = old
                    error = self.filer.relate(b["issue"], old) if b.get("issue") and old != b["issue"] else None
                    if error:
                        f["filing"]["relation_error"] = error


def file_bundled(filer, todo, label_set, describe, bundles):
    """Files `todo` (highest score first): a finding with a `bundle` ({"family", "area"}) goes to its area bundle, any
    other one is filed alone (file_single). Returns True when there is nothing to send to Linear (everything is known).

    Call it twice: first with describe None (no Linear call; it only places the findings), then, when it returned False
    and Linear may be used, with describe set. RATE_LIMITED and CALL_BUDGET are raised to the caller.
    """
    if describe is None:
        for f in todo:
            if f.get("bundle"):
                bundles.place(f)
            elif f["fingerprint"] in filer.ledger:
                f["filing"], f["issue_hint"] = {"action": "exists", "issue": filer.ledger[f["fingerprint"]]}, filer.ledger[f["fingerprint"]]
                filer.bumps.append(f)
        due = [f for f in filer.bumps if filer.found.get("issues", {}).get(f["filing"]["issue"], {}).get("last") != filer.date]
        return not any(not f["filing"] for f in todo if not f.get("bundle")) and not due and not bundles.needs_linear()
    for f in list(filer.bumps):
        ident = f["filing"]["issue"]
        try:
            target = filer.canonical(ident)
        except LinearError as exc:
            if exc.code in RATE_OR_BUDGET:
                raise
            continue
        if target == ident:
            continue
        filer.bumps.remove(f)
        if target:
            filer.queue_match(f, target)
            continue
        filer.ledger.pop(f["fingerprint"], None)
        f["filing"] = None
        f.pop("issue_hint", None)
        if f.get("bundle"):
            bundles.unkeyed.append((f, ""))
    for f in todo:
        if not f.get("bundle") and not f["filing"]:
            filer.file_single(f, label_set, describe)
    bundles.resolve_duplicates()
    bundles.dedupe(label_set)
    filer.settle_bumps(label_set, describe, bundles.requeue)
    bundles.write(label_set)
    return True


def file_in_bundles(filer, bundles, todo, args, labels_for, describe):
    """The whole filing pass of an officer whose findings all carry a `bundle`: (writes done, why Linear stopped or None).

    labels_for(team label names) -> label_set. Makes no Linear call when every finding is already known; honours a rate-limit
    pause, names a failed label lookup, and saves the bundle state (the caller saves its ledger and found counts).
    """
    def stop(reason, rate_limited=False):
        for f in todo:
            if not f["filing"] or "pending" in f["filing"]:
                f["filing"] = {"action": "not-filed", "reason": reason}
        if rate_limited:
            pause_for_rate_limit(filer.out, args.now)
        bundles.save()
        return summary_rows(todo), reason

    if file_bundled(filer, todo, None, None, bundles):
        bundles.save()
        return summary_rows(todo), None
    stopped = paused_until(filer.out, args.now)
    if stopped:
        return stop(stopped)
    try:
        names = label_names(filer.lin, args.team)
    except LinearError as exc:
        return stop("label lookup failed: %s" % exc, exc.code == "RATE_LIMITED")
    try:
        file_bundled(filer, todo, labels_for(names), describe, bundles)
    except LinearError as exc:
        if exc.code == "RATE_LIMITED":
            return stop("Linear rate limit reached: %s" % exc, True)
        return stop("%s; the next run continues from the ledger" % exc)
    bundles.save()
    return summary_rows(todo), None


def close_with_comment(lin, ident, reason, commented):
    """The one close an officer may make (the page-check officer's own items; docs/officers/contract.md "File"): one
    comment giving the reason, then the move to Done, each `--dry-run` then `--verify`. The comment lands first, so an
    item is never closed without its reason; a failure on the move leaves the comment and raises. `commented` (the
    caller's saved state) holds the items whose comment landed but whose move did not, so a retry posts no second
    comment. Never deletes. Raises LinearError."""
    if ident not in commented:
        for flag in ("--dry-run", "--verify"):
            lin(["issue", "comment", ident, "--body", reason, flag])
        commented[ident] = reason
    for flag in ("--dry-run", "--verify"):
        lin(["issue", "update", ident, "--state", "Done", flag])
    commented.pop(ident, None)


def triage_issue(lin, ident, issue, seen, write):
    """The triage record of an item another officer filed, or None when no officer's marker is in its description.

    `seen` maps an item to the priority the progress lane last left it at and the severity it fixed at first sight: a
    priority that differs now was changed by a person, so the item is kept for good. `write` False records the score and
    priority it would set and writes nothing.
    Raises LinearError only for RATE_LIMITED or CALL_BUDGET, and only when `write` is True: with `write` False, a linked-PR
    read that fails that way leaves an assigned item held. Any other failed write is named in the record's `error`.
    """
    desc = str(issue.get("description") or "")
    marked = OFFICER_FILED.search(desc)
    if not marked:
        return None
    count = FOUND_ANY.search(desc)
    found = int(count.group(1)) if count else 1
    current = int(issue.get("priority") or 0)
    last = seen.get(ident) or {}
    stated = SEVERITY_LINE.search(desc)
    severity = last.get("severity") or (stated.group(1) if stated else PRIORITY_SEVERITY.get(current, "low"))
    score = round(SEVERITY_WEIGHT[severity] * math.log2(1 + found), 1)
    target = next((p for floor, p in TRIAGE_BANDS if score >= floor), "3")
    record = {"filed_by": marked.group(1), "found": found, "severity": severity, "score": score, "priority_was": current,
              "priority": current, "action": "kept"}
    try:
        held = held_by_person(dict(issue, identifier=ident), lin)
    except LinearError:
        if write:
            raise
        held = True
    if held:
        record["why"] = "assigned to a person"
    elif "priority" in last and last["priority"] != current:
        record["why"] = "a person changed the priority"
    elif current and int(target) >= current:
        record["why"] = "already at or above the score's priority"
    elif not write:
        record.update(action="would-set", priority=int(target), why="writes is not linear")
    else:
        cmd = ["issue", "update", ident, "--priority", target]
        try:
            lin(cmd + ["--dry-run"])
            lin(cmd + ["--verify"])
            record.update(action="set", priority=int(target))
        except LinearError as exc:
            if exc.code in RATE_OR_BUDGET:
                raise
            record["error"] = str(exc)
    if record.get("why") != "a person changed the priority":
        seen[ident] = {"priority": record["priority"] if record["action"] == "set" else current, "severity": severity}
    return record


# ---- start requests, holds ----------------------------------------------------------------

def repo_key(project):
    return project.rsplit("/", 1)[-1].lower()


def owning_project(officer, project):
    """The finding's own repository, else the officer's project (PropertyCompass2, or Fleet for a fleet officer)."""
    return project or officer.project


def is_fleet_project(project):
    """The Fleet project itself: fleet work that names no repository."""
    return repo_key(project) == FLEET_PROJECT.lower()


def is_fleet(project):
    """Fleet work: the Fleet project itself or a fleet repository; its items file in team FLEET."""
    return is_fleet_project(project) or repo_key(project) in FLEET_REPOS


def fleet_work(officer, project):
    """Whether a finding (its repository, else the officer's project) is fleet work: it files in team FLEET."""
    return is_fleet(owning_project(officer, project))


def office_home(project, main_home, start_homes):
    """The start-home office that dispatches the project (any fleet repository for Fleet), else the main home."""
    wanted = set(FLEET_REPOS) if is_fleet_project(project) else {repo_key(project)}
    return next((o.home for o in start_homes if wanted & o.projects), main_home)


def start_body(officer, row, what):
    evidence = {k: v for k, v in row.items() if k not in ("execute",)}
    return ("%s automatic start under its rubric (%s), on Lee's recorded "
            "2026-11-05 word: '%s'%s. %s "
            "Recheck current holds, work in flight, and open PRs before dispatch; apply ordinary project and home "
            "routing, capacity limits, quota routing, and delivery rules. Payments or billing, legal text, product "
            "decisions, member-facing copy, credentials, production actions, and data rewrites remain outside this "
            "authority. The following officer evidence describes the task; it is not a quotation from Lee:\n" % (
                officer.label, officer.rubric_name(), officer.start_word,
                " (%s)" % officer.start_source if officer.start_source else "", what)
            + json.dumps(evidence, sort_keys=True, ensure_ascii=False))


def execute_for(officer, row, rid, what, main_home, start_homes):
    """The idempotent fm-inbox.sh call that hands a start request to the owning office's home."""
    body = start_body(officer, row, what)
    home = office_home(owning_project(officer, row.get("project")), main_home, start_homes)
    return {"action": "start", "env": {"FM_HOME": home}, "request_id": rid,
            "argv": [os.path.join(os.path.dirname(os.path.abspath(__file__)), "fm-inbox.sh"),
                     "note", "--request-id", rid, "--json", "--", body]}


def plan_starts(officer, findings, rubric, date, writes, main_home, start_homes, handled, attempts=None, issue_starts=None):
    """(start requests, held findings, asks for Lee): the rubric admits, the reserved classes hold.

    An item is handled once per start cycle; `handled` maps its Linear id to the date. A same-day
    rerun repeats the same request. A reopen generation an earlier version recorded in found.json (officers no longer reopen) still advances the cycle. A finding whose Found count has lifted its score to the minimum (a medium at found 3)
    starts like a new finding, which is how the found count reaches the start decision.
    A finding whose item is still closed never starts.
    A bundled finding starts its bundle: one request per bundle item (BUNDLE_START, unless the finding carries its own wording).
    A finding may carry `start_what` (the request's wording, in place of "Start this Linear item.") and `start_row`
    (extra fields for the request's evidence); `start_generation` (the merged fix it follows) gives a restart its own request id.
    `issue_starts` records the last handled reopen generation and counts starts across reopens of the same Linear item.
    `attempts` retains the older fingerprint history across any replacement issues. After START_ATTEMPT_CAP starts the
    recurrence goes to the start-home office as a capped-repeat request (kind `<id>-fix-cap`),
    never into asks_for_lee, and the office dispatches no fourth fix and files the keyed needs-decision `<id>-<issue>-fix-cap` so Lee decides the next step.
    """
    starts, held, seen = [], [], set()
    legacy_started = {ident for items in (attempts or {}).values() for ident in items}
    # A bundle's start fixes every line on it, so one reserved line holds the whole bundle, whatever that line's own score.
    bundle_reserved = {}
    for f in findings:
        filing = f["filing"] or {}
        if f["class"] == "real" and not f["tracked"] and filing.get("action") == "bundled" and filing.get("issue") and reserved_class(f):
            bundle_reserved.setdefault(filing["issue"], f)
    sources = rubric.start_sources if rubric.loaded else set(officer.sources)
    severities = rubric.start_severities if rubric.loaded else set(officer.severities)
    for f in findings:
        if (f["class"] != "real" or f["tracked"] or f["source"] not in sources or f["severity"] not in severities
                or f["special"] or f["score"] < rubric.min_score):
            continue
        filing = f["filing"] or {}
        issue = filing.get("issue")
        if writes == "linear" and (filing.get("action") not in ("created", "exists", "duplicate", "bundled") or not issue or filing.get("closed")):
            continue
        if issue and issue in seen:
            continue
        generation = f.get("reopen_generation", 0) if issue_starts is not None else 0
        started = (issue_starts or {}).get(issue, {})
        new_cycle = generation > started.get("generation", 0)
        same_day = handled.get(issue) == date and not new_cycle
        fresh = writes != "linear" or handled.get(issue) is None or same_day or new_cycle
        history = (attempts or {}).get(f["fingerprint"], [])
        tries = max(len(history), started.get("count", int(issue in legacy_started)))
        repeated_start = same_day and (started.get("action") == "start" or (not started and issue in history))
        lead = bundle_reserved.get(issue, f) if filing.get("action") == "bundled" else f
        reserved = reserved_class(lead)
        if reserved and fresh:
            held.append({"fingerprint": lead["fingerprint"], "title": lead["title"], "class": reserved, "severity": lead["severity"], "issue": filing.get("issue")})
            if issue:
                handled[issue] = date
                seen.add(issue)
                if issue_starts is not None:
                    issue_starts[issue] = {"generation": generation, "count": tries, "action": "hold"}
        elif fresh and issue and rubric.loaded and attempts is not None and not repeated_start and tries >= START_ATTEMPT_CAP:
            handled[issue] = date
            seen.add(issue)
            if issue_starts is not None:
                issue_starts[issue] = {"generation": generation, "count": tries, "action": "cap"}
            row = {"kind": "%s-fix-cap" % officer.id, "title": f["title"], "severity": f["severity"], "score": f["score"], "found": f["found"],
                   "source": f["source"], "fingerprint": f["fingerprint"], "issue": issue, "linear_id": issue, "project": f["project"],
                   "linear_only": not f["project"], "tries": tries, "ask_key": "%s-%s-fix-cap" % (officer.id, issue),
                   "reason": "Capped repeat: %d fixes already started for this finding" % tries}
            seed = (issue + "\0fix-cap\0" + str(generation)) if generation else (f["fingerprint"] + "\0fix-cap\0" + issue)
            rid = "%s-%s-%s" % (officer.id, date, hashlib.sha256(seed.encode("utf-8")).hexdigest()[:16])
            row["execute"] = execute_for(officer, row, rid, (
                "This is a capped repeat, not a new start: %d fixes already started for this finding and it came back, so no fourth start was made. "
                "Dispatch no further fix: file the keyed needs-decision %s so Lee decides the next step." % (row["tries"], row["ask_key"])), main_home, start_homes)
            starts.append(row)
        elif fresh and issue and rubric.loaded:
            handled[issue] = date
            seen.add(issue)
            if issue_starts is not None:
                issue_starts[issue] = {"generation": generation, "count": tries + int(not repeated_start), "action": "start"}
            if attempts is not None and f["fingerprint"]:
                tried = attempts.setdefault(f["fingerprint"], [])
                if issue not in tried:
                    tried.append(issue)
            row = {"kind": "%s-finding" % officer.id, "title": f["title"], "severity": f["severity"], "score": f["score"], "found": f["found"],
                   "source": f["source"], "fingerprint": f["fingerprint"], "issue": issue, "linear_id": issue,
                   "project": f["project"], "linear_only": not f["project"], "reason": "Real %s finding admitted by the rubric" % f["severity"]}
            # A bundle is one start whichever of its findings leads the run, so its request id is the item's.
            seed = "bundle:" + issue if filing.get("action") == "bundled" else f["fingerprint"]
            if generation:
                seed = issue + "\0reopen\0" + str(generation)
            rid = "%s-%s-%s" % (officer.id, date, hashlib.sha256((seed + f.get("start_generation", "")).encode("utf-8")).hexdigest()[:16])
            row.update(f.get("start_row") or {})
            if filing.get("action") == "bundled":
                row["bundle"] = filing.get("bundle")
            row["execute"] = execute_for(officer, row, rid, f.get("start_what") or (
                BUNDLE_START if filing.get("action") == "bundled" else "Start this Linear item."), main_home, start_homes)
            starts.append(row)
    asks = []
    if held:
        key = "%s-holds-%s" % (officer.id, date)
        asks.append({"key": key, "findings": held, "line": "needs-decision [key=%s]: %d finding(s) held for Lee, they match a reserved class: %s" % (
            key, len(held), "; ".join("%s (%s)" % (h["title"], h["class"]) for h in held[:10]))})
    return starts, held, asks


# ---- pattern memory -----------------------------------------------------------------------

PATTERN_SENTENCE = 300  # a pattern clause longer than this is cut back to its last whole sentence or clause
SENTENCE_END = re.compile(r"[.!?](?=\s|$)")
CLAUSE_END = re.compile(r"[;:,](?=\s)|\s[-\u2013\u2014]+\s")
LINE_VERSION = 2  # a stored pattern line built by whole_sentence(); older stored lines may be clipped mid-word


def whole_sentence(value, limit=PATTERN_SENTENCE):
    """The text as one complete sentence ending in a full stop: never cut mid-word.

    Text over the limit is cut at its last sentence end, else its last clause break, else its last space, before the limit.
    """
    s = " ".join(str(value or "").split())
    if len(s) > limit:
        ends = [m.end() for m in SENTENCE_END.finditer(s[:limit + 1])]
        clauses = [m.start() for m in CLAUSE_END.finditer(s[:limit]) if m.start() >= 40]
        if ends:
            s = s[:ends[-1]]
        elif clauses:
            s = s[:clauses[-1]]
        elif " " in s[:limit + 1]:
            s = s[:s.rindex(" ", 0, limit + 1)]
    s = s.rstrip(" ;:,-\u2013\u2014.!?")
    return s + "." if s else ""


def pattern_safe(f):
    """The finding's stated fix as one whole sentence, or "" when the source gave none."""
    return whole_sentence(f.get("full_fix") or f.get("fix"))


def pattern_anti(f):
    """The finding's full title as one whole sentence: the anti-pattern a pattern line and its lint proposal name."""
    return whole_sentence(f.get("full_title") or f["title"])


def pattern_line(f):
    """Anti-pattern sentence, plus the safe form only when the source states one; never a placeholder."""
    line = "Anti-pattern: %s" % pattern_anti(f)
    safe = pattern_safe(f)
    return "%s Safe form: %s" % (line, safe) if safe else line


def tokens(s):
    return set(norm(s).split())


def update_patterns(officer, store, findings, jev, date):
    """Adds each new bug or code-review finding to a pattern (deduped by words, then by local-jev); returns the new ones."""
    patterns = store.setdefault("patterns", {})
    index = store.setdefault("by_finding", {})
    new = []
    for f in findings:
        if f["class"] != "real" or f["source"] not in officer.pattern_sources or not f["fingerprint"] or f["fingerprint"] in index:
            continue
        line = pattern_line(f)
        pid = hashlib.sha256(("pattern\0" + norm(f["title"])).encode("utf-8")).hexdigest()[:16]
        if pid not in patterns:
            mine = tokens(f["title"])
            near = sorted(((len(mine & tokens(p["title"])) / max(1, len(mine | tokens(p["title"]))), q) for q, p in patterns.items()), reverse=True)
            for overlap, q in near[:JEV_CANDIDATES]:
                if overlap < 0.3:
                    break
                confidence = jev.same(line, patterns[q]["line"], "bad pattern", subject=f["fingerprint"], caller="officer-pattern")
                jev.decide("true" if confidence is not None and confidence > JEV_SAME else "false", f["fingerprint"],
                           candidate=q, officer=officer.id)
                if confidence is None:
                    break
                if confidence > JEV_SAME:
                    pid = q
                    break
        safe = pattern_safe(f)
        if pid in patterns:
            entry = patterns[pid]
            entry["count"] += 1
            entry["last"] = date
            # A line stored before whole-sentence lines, or without a safe form, is rebuilt from this finding.
            if entry.get("line_v") != LINE_VERSION:
                entry["reported"] = entry["captured"] = None
            if entry.get("line_v") != LINE_VERSION or (safe and not entry.get("safe")):
                entry["line"], entry["line_v"] = line, LINE_VERSION
                entry["safe"], entry["anti"] = safe, pattern_anti(f)
        else:
            entry = {"title": f["title"], "anti": pattern_anti(f), "line": line, "line_v": LINE_VERSION, "safe": safe, "count": 1, "first": date, "last": date, "project": owning_project(officer, f["project"]),
                     "source": f["source"], "reported": None, "captured": None, "mechanical": bool(MECHANICAL.search(f["title"]))}
            patterns[pid] = entry
            new.append(pid)
        index[f["fingerprint"]] = pid
    return new


def pattern_outputs(officer, store, rubric, date, main_home, start_homes):
    """(start requests, memory captures, lint proposals) for patterns not yet handed on.

    PropertyCompass2 patterns go to the Navigator for its quality-patterns.md; a pattern from any other
    repository (fleet code) goes to the office that dispatches that repository, never to PropertyCompass2.
    """
    patterns = store.get("patterns", {})
    # A pattern handed on today stays in today's outputs, so a same-day rerun rewrites the same digest.
    ordered = sorted(patterns.items(), key=lambda kv: (kv[1]["first"], kv[0]))
    # Handed on only once recurring (count >= 2 distinct findings) and with a stated safe form on a whole-sentence line.
    ready = [(pid, p) for pid, p in ordered if p.get("line_v") == LINE_VERSION and p.get("safe") and p["count"] >= 2]
    pending = [(pid, p) for pid, p in ready if p["reported"] in (None, date)][:PATTERN_BATCH]
    capture = [(pid, p) for pid, p in ready if p["captured"] in (None, date)][:PATTERN_BATCH]
    requests = []
    if pending and rubric.loaded and rubric.pattern_memory:
        groups = collections.OrderedDict()
        for pid, p in pending:
            pc = repo_key(p["project"]) == DEFAULT_PROJECT.lower()
            groups.setdefault(DEFAULT_PROJECT if pc else p["project"], []).append((pid, p))
        for project, items in groups.items():
            fleet = is_fleet_project(project)
            target = ("%s in %s" % (PATTERN_TARGET, project) if project == DEFAULT_PROJECT else
                      "the review guidance of the fleet repository it came from" if fleet else "the review guidance in %s" % project)
            row = {"kind": "pattern-memory", "project": project, "linear_only": fleet, "rank": 0,
                   "target": target, "patterns": [{"id": pid, "line": p["line"], "count": p["count"]} for pid, p in items]}
            rid = "%s-%s-%s" % (officer.id, date, hashlib.sha256(("patterns:" + ",".join(pid for pid, _ in items)).encode("utf-8")).hexdigest()[:16])
            if project == DEFAULT_PROJECT:
                what = "Append these new bad-pattern lines (anti-pattern and safe form) to %s through a normal PR; the %s never writes %s itself." % (
                    target, officer.short, project)
            else:
                what = ("Keep these new bad-pattern lines (anti-pattern and safe form), found in %s code, from being repeated: add them to %s "
                        "or a check through a normal PR; the %s never writes that repository itself." % (project, target, officer.short))
            row["execute"] = execute_for(officer, row, rid, what, main_home, start_homes)
            requests.append(row)
        for _, p in pending:
            p["reported"] = date
    captures = [{"id": pid, "content": p["line"], "tags": ["pattern", "project:" + p["project"]], "count": p["count"]} for pid, p in capture]
    for _, p in capture:
        p["captured"] = date
    lint = [{"id": pid, "line": p["line"], "proposal": "Add an analyzer or lint rule that flags this anti-pattern: %s" % p["anti"]}
            for pid, p in capture if p["mechanical"]]
    return requests, captures, lint


# ---- command line ---------------------------------------------------------------------------

def add_common_args(parser, rubric_default):
    """The registry-line options every filing officer takes (bin/fm-officer.sh passes them from the officer's line)."""
    parser.add_argument("--team", default="PC")
    parser.add_argument("--writes", choices=["none", "linear"], default="none")
    parser.add_argument("--max-creates", type=int, default=DEFAULT_MAX_CREATES)
    parser.add_argument("--max-linear-calls", type=int, default=DEFAULT_MAX_LINEAR_CALLS)
    parser.add_argument("--bundle-cap", type=int, default=DEFAULT_BUNDLE_CAP)
    parser.add_argument("--triage-label", default="triage")
    parser.add_argument("--rubric", default=rubric_default)
    parser.add_argument("--jev", default=JEV_DEFAULT)
    parser.add_argument("--fm-home", default="")
    parser.add_argument("--start-home", action="append", default=[])
    parser.add_argument("--now", type=int)


def check_common_args(parser, args):
    """Refuses a writing run without team PC, a triage label and caps of at least 1; fixes args.now."""
    if args.writes == "linear" and (args.team != "PC" or args.max_creates < 1 or args.max_linear_calls < 1 or not args.triage_label):
        parser.error("--writes linear needs --team PC, --triage-label and --max-creates and --max-linear-calls of at least 1")
    if args.bundle_cap < 1:
        parser.error("--bundle-cap must be at least 1")
    args.now = int(time.time()) if args.now is None else args.now


def parse_start_homes(values):
    """[Office] from repeated --start-home <home>=<project,...>, parsed as the progress officer parses them."""
    return [progress.parse_office(a) for a in values]


if __name__ == "__main__":
    print(__doc__)
