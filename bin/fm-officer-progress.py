#!/usr/bin/env python3
"""Deterministic progress officer. Run through fm-officer.sh.

Usage: fm-officer-progress.py run --date YYYY-MM-DD --out <lane>
         --home <dir|host:/dir> [--home ...] [--team PC[,FLEET]]
         [--repos owner/repo,...] [--requested PC-1,...] [--now <epoch>]
         [--writes none|linear] [--max-linear-calls <n>] [--rubric <file>]
       fm-officer-progress.py scan --home <dir>
       fm-officer-progress.py declines --home <dir> [--now <epoch>]

The `declines` action prints {item key: [[digest, date], ...]}: every unexpired decline of an item, not only the
latest.

Reads Top of Mind once per run with a five-second HTTPS timeout, from the
configured captains-log origin's /api/top-of-mind endpoint, or the fleet endpoint
https://slartibartfast.tail299042.ts.net:8743/api/top-of-mind when no origin is
configured.
A failed fetch or malformed payload reports coverage-incomplete and contributes
no candidates; backlog and Linear discovery still proceed without cached asks.
Reads backlog rows and task status without changing them. Only this officer's
lane receives dated JSON, Markdown, the latest progress-state.json, and linear-cursor.json (see Cursor below).
The registry and state schema are documented in docs/configuration.md.
--team takes one Linear team key or a comma-separated list (PC,FLEET): every listing,
label read and Linear id match covers each team, and the first team is the one whose
ids place a project-less row in PropertyCompass2. A FLEET id places it with the office
whose role is quartermaster, after the linked-repository, project-name and first-team rungs.
Cursor. A run reads only what Linear changed since the last good run (linear-cursor.json in the lane): one GraphQL
query for every issue updated since the saved cursor, org-wide and including archived ones, merged into the saved
open items, and one identifiers-only query per team and state for the unblocked set, which is read afresh every run.
An item that closed, was archived or trashed, or moved to another team (its previous identifier is dropped) leaves
the saved set. The cursor is the newest updatedAt seen, minus CURSOR_OVERLAP (300) seconds, and never moves back.
A full sweep with linear-axi, as described below, runs when there is no usable cursor, the team list changed,
every FULL_SWEEP_RUNS (7) successful runs, or after FULL_SWEEP_SECONDS (7 days), and it is also the fallback when
the change read fails; linear-axi returns no updatedAt, so a sweep sets the cursor to the sweep's start minus the
overlap. Both paths give each issue the same fields (axi_entry) and one order (team, state, identifier), so a
digest equals a full scan's for the same data. The cursor is written last, only when every listing read in full, so
a failed run re-reads from the old cursor. Delete linear-cursor.json to force a sweep.
Linear reads use 100-item cursor pages, at most 100 pages per listing. The team
listing reads only open state types (triage, backlog, unstarted, started); the
unblocked listing reads only backlog and unstarted, where dependencies matter.
The 300-request budget bounds linear-axi invocations (including retries of each
rate-limited request), not Linear API calls: linear-axi hydrates each listed
issue's state, team, assignee, and project with separate API requests, so one
100-item page costs about 300-400 API requests.
Requests start at least 0.25 seconds apart. Rate limits back off 30, 60, then
120 seconds; after a limit, requests retain a minimum interval of one tenth the
backoff. linear-axi reports every limit as RATE_LIMITED with no reset time, so a
fourth consecutive limit is taken as the hourly quota exhausted: discovery stops
at once, records a resume time one hour later in the lane's
linear-resume-after.json, and later runs skip Linear discovery until then.
Linear and GitHub reads and waits respect FM_OFFICER_RUN_TIMEOUT (default 3600), reserving 30
seconds for publication; exhaustion is a named coverage gap.
Hierarchy reads visit only requested roots (configured, linked from Lee-requested
backlog rows, or named in a Top of Mind ask) and their descendants.
A 50-child response is incomplete because linear-axi exposes no child cursor.
Only start candidates are read in full, with their parent chains, in rank order
before they start; a candidate whose read fails or exceeds the request budget is
not started and is named as a coverage gap, while checked candidates still
start. Listed descriptions are
cut at 200 characters; descriptions_truncated counts listed issues so cut and
left unread.
Coverage counters include both team and unblocked listings, counting each
returned entry; team_items and unblocked_items separate those passes.
Linear labels come from one filtered GraphQL query (linear-axi cannot read them) sent with the credential from
`linear-token header --print-to-pipe`; an item carrying a start-class label gets that class and a failed read is a named gap.
Open PRs are listed once per repo per run; a blank answer is no open PRs, a limited one backs off 2, 8 and 30 seconds, and a repo that
still fails holds only its own starts. A requested root that cannot be read skips only its own subtree.
Triage. A start candidate that another officer filed (its description carries a `<officer>-fp:<sha256>` marker, the
shared officer contract's, docs/officers/contract.md) is triaged before its start request is written, under
docs/officers/progress-rubric.md: bin/fm-officer-linear.py's triage_issue raises its Linear priority from its score (severity
weight x log2(1 + the Found line's count)), `--dry-run` then `--verify`, only with --writes linear, and never on an item that
is assigned or whose priority a person changed since this lane last left it (triage-state.json). The request names the owning
office (quartermaster for a team FLEET item or the Fleet project, otherwise navigator) and goes to it, and the ranked list re-sorts on the
new priority. An officer-filed item that asks for a reserved class is held for Lee as one keyed needs-decision
(`progress-holds-<date>`) and is not started. Nothing else about which items start changes. The officer files no Linear
items of its own: it finds no work, it only starts the work other officers and Lee filed.
Linear writes are the triage priority update above only; there are no other Linear writes, and no cloud model calls,
dispatch, steering, or GitHub writes.
Only a start request that its source and evidence do not place is labelled by local-jev, the local classifier.
Declines. A home declines a start request by answering its note with `fm-inbox.sh reply <id> 'declined: <why>'`, or by
recording a `declined` outcome (Outcomes, below). The newest of the reply and the request's last outcome decides: a reply whose
body starts with `declined:` or a `declined` outcome is a decline, and any other reply or outcome is not. A declined request is not
re-sent to that home while its evidence is unchanged: it is listed under excluded with the decline, and the md digest counts
it. As a deliberate safeguard so a decline is never permanent, a decline lapses DECLINE_DAYS (14) days after that
newest record and the request is sent again.
Outcomes. An office records what it did with a delivered start request with `fm-office.sh outcome <request_id> started <task>
| deferred <why> | declined <why>`, which appends to state/inbox/.outcomes/<request_id> in its home. A request addressed to a
start-home office, delivered more than UNANSWERED_SECS (6 hours, past the slowest office tick) ago, with no outcome (and no
declined: reply, which is an outcome too) is unanswered: it stays a ranked start request, its row carries `unanswered`, the
JSON counts it in `unanswered` and the md digest names it, so the next reader re-raises it. A request addressed to this home,
one the start-home never received, and a start-home that cannot be read (a remote one is read over ssh with this program's
`outcomes` action) are never reported unanswered: missing data is not an answer either way.
"""

import argparse
import calendar
import collections
import copy
import datetime
import hashlib
import http.client
import importlib.util
import json
import os
import re
import shlex
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

RUBRIC_FILE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "docs", "officers", "progress-rubric.md")
OWNER_OFFICES = {True: "quartermaster", False: "navigator"}  # keyed by whether the item is Fleet work
LINEAR_ID = re.compile(r"\b[A-Z][A-Z0-9]*-\d+\b")
# Source marks: a Captain's Log "Start fix:" tap is a velocity or friction finding, work of the quartermaster role.
SOURCE_ROLES = ((re.compile(r"start fix:", re.I), "quartermaster"),)
GITHUB_REPO = re.compile(r"https?://(?:www\.)?github\.com/([\w.-]+)/([\w.-]+)", re.I)
ROW = re.compile(r"^- \[([ xX])\] ([\w.-]+)\s*(?: - |: )(.+)$")
TAG = re.compile(r"\(([^():]+):\s*([^()]*)\)")
CLASS_ORDER = {"security": 0, "cve": 0, "code-review": 1, "bug": 1,
               "requested-feature": 2, "requested-fleet": 2}
KNOWN_NAMES = re.compile(r"\bbusiness[- ]health\b", re.I)
MERGE_NOTE = re.compile(r"\b(?:needs? Lee['’]s merge word|merge[- ]word (?:needed|required))\b[^;()]*", re.I)
CHOICES = re.compile(r"\b(business|product|wording|legal|payments?|billing|pricing)\b", re.I)
RESTRICTED = re.compile(r"\b(merg(?:e|ing)|production|credentials?|rotat(?:e|ing|ion)|data[- ]rewrit\w*"
                        r"|destructive|delet(?:e|ing|ion)|drop(?:ping)?|re-?scrub\w*|force[- ]push|spend(?:ing)?|purchas\w*)\b", re.I)
# A backlog row id ending "-call" is a call only Lee can make (firstmate's backlog convention, "Captain call: ..."), never a start.
CALL_ROW = re.compile(r"-call$")
# Linear labels that place an item in a start class, strongest first. linear-axi cannot read labels, so the
# officer asks Linear's GraphQL API with the fleet credential. A reserved label (payments, legal) never authorises a start.
LABEL_CLASSES = (("security", "security"), ("security-scan", "security"), ("scheduled-review", "code-review"),
                 ("bug", "bug"), ("bug-sweep", "bug"))
RESERVED_LABELS = {"billing", "compliance"}
LABEL_API = "https://api.linear.app/graphql"
LABEL_QUERY = ("query($team:String!,$after:String,$names:[String!]){issues(first:100,after:$after,filter:{"
               "team:{key:{eq:$team}},state:{type:{in:[\"triage\",\"backlog\",\"unstarted\",\"started\"]}},"
               "labels:{some:{name:{in:$names}}}}){nodes{identifier labels(first:50){nodes{name}}}"
               "pageInfo{hasNextPage endCursor}}}")
UNSTARTED = {"backlog", "todo", "to do", "queued", "unstarted"}
FINISHED = {"done", "released", "completed", "canceled", "cancelled", "duplicate"}
OPEN_STATES = ("triage", "backlog", "unstarted", "started")
BLOCKABLE_STATES = ("backlog", "unstarted")
TRUNCATED = "\n... (truncated, "
EVENT = re.compile(r"^([a-z-]+)\b([^:]*):\s*(.*)$")
KEY = re.compile(r"\bkey=([^\]\s]+)")
# Non-work candidate shapes seen in real Top of Mind captures. A command needs shell structure after a
# lowercase command word, as pasted, so a title that only starts with one ("curl timeouts") survives.
SHELL = re.compile(r"^\$\s|^(?:sudo\s+)?(?:sudo|cp|mv|sed|awk|grep|chmod|chown|mkdir|scp|rsync|curl|wget|lvextend"
                   r"|systemctl|apt(?:-get)?|export|cd|cat|echo|source|kill|make|touch|ls|rm|ln|git|gh|ssh|npm|npx"
                   r"|dotnet|az|brew|pip3?|python3?|bash|node|op)\s+"
                   r"(?:[-~/]|\.{1,2}/|\.[a-z]|[A-Za-z_]\w*=|.*\s(?:&&\s|\|\s*[a-z]|>>?\s*(?:[~/]|\.{1,2}/)))")
RELEASE_NOTE = re.compile(r"^(?:\w+\s*:\s*)?same release as (?:pr\s*)?#?(?:\d+|n)[.!]*$", re.I)
MONTH = r"(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\.?"
DATE = r"(?:\d{4}-\d{2}-\d{2}|(?:\d{1,2}\s+)?%s(?:\s+\d{1,2})?,?\s+\d{4}|%s\s+\d{1,2})" % (MONTH, MONTH)
STAMP = re.compile(r"^(?:last\s+)?(?:updated|modified|revised|reviewed|edited|as of|dated?|status)"
                   r"(?:\s*:\s*(?:on\s+)?(?:%s|[\w-]+)|\s+(?:on\s+)?%s)\.?$" % (DATE, DATE), re.I)


def non_work(text, free_text=False):
    """Why a candidate's text is not a work item, or None; only free text can be a pasted command."""
    text = " ".join(text.split())
    if free_text and SHELL.match(text):
        return "Not a work item: a shell command"
    if RELEASE_NOTE.match(text):
        return "Not a work item: a release note"
    if STAMP.match(text):
        return "Not a work item: a date or status stamp"
    return None


FRICTION_ASK = re.compile(r"^start fix\s*:\s*(?:a (?:tool|cli|command)\b[^:]*\bmissing\b|(?:missing|no) (?:tool|cli|command)\b)", re.I)
ANSWER_ASK = re.compile(r"^(?:(?:yes|no|yep|nope|ok|okay|sure|thanks|thank you|fine|agreed|noted|ack|lgtm|done)[\s.!,]*$"
                        r"|(?:never ?mind|(?:ignore|disregard|skip|drop)\s+(?:this|that|it|these|those))\s*(?:[.!,;:]|$))", re.I)
QUESTION_ASK = re.compile(r"^(?:(?:why|what|how|when|where|who)\s+(?:is|are|was|were|do|does|did|can|could|should|would|will)"
                          r"|(?:is|are|should)\s+(?:we|you|i|they|it|this|that|there))\b", re.I)
APPROVAL_ASK = re.compile(r"^(?:(?:approved?|merged?)\s+(?:the\s+)?(?:pr\b|#\d|[0-9a-f]{7,40}\b|(?-i:[A-Z][A-Z0-9]*-\d+)\b)|lgtm\b|ship it\b"
                          r"|(?:approved?|merged?)(?:\s+(?:it|this|that))?[\s.!,]*(?:(?:thanks|thank you|ok|okay)[\s.!]*)?$)", re.I)


OPTION_MARKER = re.compile(r"^\((?:[A-Za-z]|\d{1,2})\)\s+")


def ask_skip(text):
    """Why a Top of Mind ask is not startable work: (reason, kind) or (None, None); approvals may still join work."""
    text = " ".join(text.split())
    if FRICTION_ASK.match(text):
        return "Routed to the friction lane: a tool or CLI gap finding is not a requested feature", "friction"
    if ANSWER_ASK.match(text):
        return "Not a work item: an answer or dismissal, not an ask", "answer"
    if text.endswith("?") or QUESTION_ASK.match(text):
        return "Not a work item: a question", "question"
    if APPROVAL_ASK.match(OPTION_MARKER.sub("", text)):
        return "Not a new start: an approval or merge word for existing work", "approval"
    return None, None


# A card button's option text ("(A) Yes, turn it on", "(2) Move prod deploys") or the all-recommendations tap.
BUTTON_LABEL = re.compile(r"^(?:\((?:[A-Za-z]|\d{1,2})\)\s+\S|accept all recommendations$)", re.I)


def reply_skip(ask):
    """Why a Top of Mind ask is Lee's reply to a Captain's Log card, not an open ask, or None.

    Structured signal: every place the row was said is the Captain's Log, and nothing links or works it.
    A "Start fix:" tap is the one Captain's Log ask that starts work.
    """
    places = [s.get("place") for s in ask.get("said") or () if isinstance(s, dict)]
    if (places and all(p == "Captain's Log" for p in places) and not ask["work"] and not ask.get("links")
            and not ask["words"].lstrip().casefold().startswith("start fix")):
        return "Not a work item: a reply to a Captain's Log card, not an open ask"
    return None


def title_key(title):
    return re.sub(r"[^0-9a-z]+", " ", TAG.sub("", title).casefold()).strip()


def read(path):
    try:
        with open(path, encoding="utf-8") as fh:
            return fh.read()
    except FileNotFoundError:
        return ""


def item(identifier, title, home, text, tags=None):
    tags = tags or {}
    ids = sorted(set(LINEAR_ID.findall(text)))
    return {"id": identifier, "title": title, "owner_home": home,
            "linear_id": ids[0] if len(ids) == 1 else None,
            "linear_ids": ids, "authorising_class": None, "tag_source": None, "reason": "",
            "evidence": [], "priority": 0, "rank": None, "execute": None, "tags": tags}


def scan_home(home):
    rows = []
    section = ""
    for line in read(os.path.join(home, "data", "backlog.md")).splitlines():
        if line.startswith("## "):
            section = line[3:].strip().lower()
        match = ROW.match(line)
        if not match or section not in ("queued", "in flight", "done"):
            continue
        tags = {m[1].strip(): m[2].strip() for m in TAG.finditer(match[3])}
        row = item(match[2], TAG.sub("", match[3]).strip(), home, match[3], tags)
        row["section"] = "done" if match[1].lower() == "x" else section
        row["evidence"] = [home + "/data/backlog.md: " + row["id"]]
        row["project"] = tags.get("repo", "")
        row["link"] = tags.get("pr", "")
        if tags.get("hold-kind") == "captain" and re.fullmatch(r"[a-z0-9][a-z0-9-]{0,63}", row["id"]):
            row["captains_log_key"] = row["id"]
        severity = tags.get("severity", tags.get("priority", "")).lower()
        row["priority"] = {"critical": 1, "urgent": 1, "high": 2, "medium": 3, "low": 4,
                           "1": 1, "2": 2, "3": 3, "4": 4}.get(severity, 0)
        rows.append(row)
    by_id = {r["id"]: r for r in rows}
    state = os.path.join(home, "state")
    names = sorted(os.listdir(state))
    for name in names:
        if not name.endswith((".meta", ".status")) or name.startswith("."):
            continue
        identifier = name.rsplit(".", 1)[0]
        row = by_id.get(identifier)
        meta_path = os.path.join(state, identifier + ".meta")
        meta = {}
        for line in read(meta_path).splitlines():
            key, sep, value = line.partition("=")
            if sep:
                meta[key] = value
        if row is None and meta and meta.get("kind") not in ("secondmate", "officer"):
            row = item(identifier, meta.get("title") or identifier, home,
                       " ".join(meta.values()))
            row["section"] = "in flight"
            row["origin"] = "task-meta"
            row["evidence"] = [meta_path]
            rows.append(row)
            by_id[identifier] = row
        if row is None:
            continue
        row["has_meta"] = bool(meta)
        row["project"] = meta.get("repo") or row.get("project", "")
        row["link"] = meta.get("pr") or row.get("link", "")
        status = read(os.path.join(state, identifier + ".status"))
        opened = {}
        latest = None
        for line in status.splitlines():
            match = EVENT.match(line)
            if not match:
                continue
            verb = match[1]
            key = KEY.search(match[2]) or re.match(r"\[key=([^\]\s]+)\]", match[3])
            key = key[1] if key else "unkeyed"
            if verb in ("needs-decision", "blocked"):
                opened[key] = verb
            elif verb == "resolved":
                opened.pop(key, None)
            if verb in ("working", "paused", "done", "failed", "blocked", "needs-decision"):
                latest = verb
        row["open_calls"] = sorted(opened.values())
        row["latest"] = latest
        row["linear_ids"] = sorted(set(row["linear_ids"] + LINEAR_ID.findall(status)
                                        + LINEAR_ID.findall(" ".join(meta.values()))))
        row["linear_id"] = row["linear_ids"][0] if len(row["linear_ids"]) == 1 else None
    problems = []
    if not os.path.isfile(os.path.join(home, "data", "backlog.md")):
        problems.append("no markdown backlog at " + home)
    config = read(os.path.join(home, ".tasks.toml"))
    if re.search(r'^backend\s*=\s*"(?!markdown")[^"]+"', config, re.M):
        problems.append("non-markdown backlog is not supported at " + home)
    return {"home": home, "rows": rows, "problems": problems}


def command(args, input_bytes=None, timeout=120):
    proc = subprocess.run(args, input=input_bytes, capture_output=True, timeout=timeout, check=False)
    if proc.returncode:
        # External stderr may contain credentials; keep the failure structural.
        raise RuntimeError("%s read failed (exit %d)%s" % (args[0], proc.returncode, failure_hint(proc.stderr)))
    return proc.stdout.decode("utf-8")


def redact(line, limit):
    """One output line with token-like strings removed and bounded, so a log can quote it."""
    line = re.sub(r"(?i)(authorization|token|bearer|password|secret|key)\S*[:= ]+\S+", r"\1 [redacted]", line.strip())
    line = re.sub(r"\b[A-Za-z0-9_\-]{32,}\b|\b(?:gh[pousr]_|github_pat_)\w+", "[redacted]", line)
    return line[:limit]


def failure_hint(stderr):
    """First stderr line, redacted, so a log can name the cause."""
    text = (stderr or b"").decode("utf-8", "replace").strip().splitlines()
    return ": " + redact(text[0], 200) if text else ""


def parse_response(raw):
    """The JSON object in a CLI answer, or None; tolerates notice lines before or after the object."""
    text = raw.decode("utf-8", "replace") if isinstance(raw, bytes) else raw
    try:
        return json.loads(text)
    except ValueError:
        pass
    # linear-axi can print an update notice or warning on stdout beside the object.
    decoder = json.JSONDecoder()
    for match in re.finditer(r"^\s*\{", text, re.M):
        try:
            doc, _ = decoder.raw_decode(text, match.end() - 1)
        except ValueError:
            continue
        if isinstance(doc, dict) and "ok" in doc:
            return doc
    return None


class LinearDiscovery:
    """Bound every CLI request, including retries and requested-root reads."""

    def __init__(self, started, now):
        self.stats = {"pages_fetched": 0, "items_seen": 0, "requests": 0,
                      "roots_visited": 0, "hierarchy_items": 0, "rate_limit_retries": 0,
                      "team_items": 0, "unblocked_items": 0, "descriptions_truncated": 0,
                      "unverified_starts": 0}
        # How the listing was read; the run log prints it, the dated JSON does not carry it.
        self.scan_info = {"scan": "full", "graphql_requests": 0, "delta_items": 0}
        self.viewed = set()
        self.last_request = 0
        self.stopped_reason = None
        self.interval = 0.25
        self.backoff = 30
        self.limit_streak = 0
        self.started, self.now = started, now
        self.resume_after = None
        try:
            duration = max(1, int(os.environ.get("FM_OFFICER_RUN_TIMEOUT", "3600")))
        except ValueError:
            duration = 3600
        self.deadline = started + max(0, duration - 30)

    def read(self, args):
        bad_body = 0
        while True:
            if self.stopped_reason:
                raise RuntimeError(self.stopped_reason)
            if self.stats["requests"] >= 300:
                raise RuntimeError("request budget reached (300 requests)")
            wait = max(0, self.last_request + self.interval - time.monotonic())
            if time.monotonic() + wait >= self.deadline:
                self.stopped_reason = "run deadline reached before Linear request"
                raise RuntimeError(self.stopped_reason)
            time.sleep(wait)
            self.stats["requests"] += 1
            self.last_request = time.monotonic()
            timeout = min(120, self.deadline - time.monotonic())
            try:
                proc = subprocess.run(["linear-axi", "issue"] + args + ["--output", "json"],
                                      capture_output=True, timeout=timeout, check=False,
                                      env=dict(os.environ, LINEAR_JOB=os.environ.get("LINEAR_JOB") or "officer:progress"))
            except subprocess.TimeoutExpired:
                raise RuntimeError("timeout after %.0f seconds" % timeout) from None
            except OSError:
                raise RuntimeError("linear-axi could not be executed") from None
            doc = parse_response(proc.stdout)
            if doc is None:
                # An empty or cut-off body is usually transient: read once more before naming a gap.
                bad_body += 1
                if bad_body < 2:
                    continue
                first = (proc.stdout or b"").decode("utf-8", "replace").strip().splitlines()[:1]
                raise RuntimeError("invalid JSON response (exit %d; %d bytes%s)" % (
                    proc.returncode, len(proc.stdout or b""), "; first line: " + redact(first[0], 80) if first else ""))
            if not isinstance(doc, dict):
                raise RuntimeError("response is not an object")
            if proc.returncode or not doc.get("ok"):
                error = doc.get("error") or {}
                if not isinstance(error, dict):
                    raise RuntimeError("malformed error object")
                code = str(error.get("code", "UNKNOWN_ERROR"))
                # Never echo external messages or stderr: they may contain credentials.
                if not re.fullmatch(r"[A-Z_]{1,64}", code):
                    code = "UNKNOWN_ERROR"
                # Some CLI versions wrap SDK rate-limit errors as UNKNOWN.
                if code == "UNKNOWN" and re.search(r"rate[ _-]*limit|too many requests",
                                                    str(error.get("message", "")), re.I):
                    code = "RATE_LIMITED"
                reason = "%s (exit %d)" % (code, proc.returncode)
                if code == "RATE_LIMITED":
                    if self.limit_streak >= 3:
                        self.resume_after = int(self.now + time.monotonic() - self.started) + 3600
                        self.stopped_reason = reason + "; Linear quota exhausted, discovery resumes after " + iso(
                            self.resume_after)
                    elif time.monotonic() + self.backoff >= self.deadline:
                        self.stopped_reason = reason + "; run deadline reached before rate-limit retry"
                    else:
                        self.stats["rate_limit_retries"] += 1
                        self.limit_streak += 1
                        time.sleep(self.backoff)
                        self.interval = self.backoff / 10
                        self.backoff = min(120, self.backoff * 2)
                        continue
                    reason = self.stopped_reason
                raise RuntimeError(reason)
            self.limit_streak = 0
            if not isinstance(doc.get("data"), dict):
                raise RuntimeError("response has no data object")
            return doc["data"]

    def listing(self, team, state, rows, unblocked=False):
        cursors, cursor = set(), None
        label = "%s listing (%s)" % ("unblocked" if unblocked else "team", state)
        for _ in range(100):
            args = ["list", "--team", team, "--state", state, "--limit", "100", "--all", "--max-items", "100",
                    "--fields", "stateType,priority,url,project,description,assignee"]
            if unblocked:
                args.append("--unblocked")
            if cursor:
                args += ["--after", cursor]
            try:
                page = self.read(args)
                entries = page["issues"]
                if not isinstance(entries, list):
                    raise RuntimeError("issues is not a list")
                self.stats["pages_fetched"] += 1
                self.stats["items_seen"] += len(entries)
                rows.extend(entries)
                self.stats["unblocked_items" if unblocked else "team_items"] += len(entries)
                pagination = page.get("pagination")
                if not isinstance(pagination, dict) or type(pagination.get("hasNextPage")) is not bool:
                    raise RuntimeError("missing pagination metadata")
                if not pagination.get("hasNextPage"):
                    return rows
                cursor = pagination.get("endCursor")
                if not isinstance(cursor, str) or not cursor or cursor in cursors:
                    raise RuntimeError("missing or repeated pagination cursor")
                cursors.add(cursor)
            except (RuntimeError, KeyError, TypeError) as exc:
                raise RuntimeError(label + ": " + (str(exc) if isinstance(exc, RuntimeError)
                                                   else "malformed page data")) from None
        raise RuntimeError(label + ": page cap reached (100 pages)")


def usage_record(status, headers, job="officer:progress", operation="OfficerLabels"):
    """Best-effort Linear usage line for one direct call (bin/fm-linear-usage.py); never raises."""
    try:
        path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "fm-linear-usage.py")
        spec = importlib.util.spec_from_file_location("fm_linear_usage", path)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        mod.record(job, "firstmate/bin/fm-officer-progress.py", operation, status, headers, "linear-token")
    except Exception:  # noqa: BLE001
        pass


def read_labels(team, deadline):
    """{identifier: [label names]} for open team issues carrying a start-class label; raises RuntimeError when unreadable."""
    names = sorted({"Bug"} | {n for n, _ in LABEL_CLASSES})
    header = linear_header()
    labels, cursor, seen = {}, None, set()
    for _ in range(20):
        data = graphql(header, LABEL_QUERY, {"team": team, "after": cursor, "names": names}, deadline)
        try:
            page = data["issues"]
            for node in page["nodes"]:
                labels[node["identifier"]] = [l["name"] for l in node["labels"]["nodes"]]
            if not page["pageInfo"]["hasNextPage"]:
                return labels
            cursor = page["pageInfo"]["endCursor"]
        except (KeyError, TypeError, AttributeError):
            raise RuntimeError("Linear GraphQL answered malformed label data") from None
        if not isinstance(cursor, str) or not cursor or cursor in seen:
            raise RuntimeError("Linear GraphQL gave a missing or repeated label cursor")
        seen.add(cursor)
    raise RuntimeError("label page cap reached (20 pages)")


def linear_row(entry, home, clear, parent=None):
    description = entry.get("description") or ""
    text = entry["title"] + "\n" + description
    row = item(entry["identifier"], entry["title"], home, text,
               {m[1].strip(): m[2].strip() for m in TAG.finditer(text)})
    row.update({"linear_id": entry["identifier"], "linear_ids": [entry["identifier"]],
                "priority": entry.get("priority") or 0, "project": entry.get("project") or "",
                "assignee": entry.get("assignee"), "link": entry.get("url") or "", "parent": parent, "linear_only": True,
                "description_truncated": TRUNCATED in description, "description": description,
                "state": str(entry.get("stateType") or entry["state"]).lower(),
                "evidence": ["Linear " + entry["identifier"]]})
    row["linear_blocked"] = row["id"] not in clear and row["state"] in UNSTARTED
    return row


def view_parent(entry):
    parent = LINEAR_ID.match(entry.get("parent") or "")
    return parent[0] if parent else None


def merged_labels(teams, deadline):
    """read_labels over each team, one dict; a team that cannot be read raises, so the gap is named for the run."""
    labels = {}
    for team in teams:
        labels.update(read_labels(team, deadline))
    return labels


def linear_header():
    """The fleet credential's Authorization header, from linear-token; raises RuntimeError, never prints it."""
    try:
        auth = subprocess.run(["linear-token", "header", "--print-to-pipe"], capture_output=True, timeout=30, check=False)
    except (OSError, subprocess.TimeoutExpired):
        raise RuntimeError("linear-token could not be executed") from None
    header = auth.stdout.decode("utf-8", "replace").strip()
    if auth.returncode or not header:
        if b"RATE_LIMITED" in auth.stderr:
            raise RuntimeError("Linear credential is rate limited")
        raise RuntimeError("linear-token gave no credential (exit %d)" % auth.returncode)
    return header


def graphql(header, query, variables, deadline, job="officer:progress", operation="OfficerLabels"):
    """One Linear GraphQL answer's data object; raises RuntimeError naming the cause, never the credential."""
    body = json.dumps({"query": query, "variables": variables}).encode()
    request = urllib.request.Request(LABEL_API, data=body, method="POST",
                                     headers={"Authorization": header, "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(request, timeout=remaining(deadline)) as response:
            usage_record(getattr(response, "status", None), getattr(response, "headers", None), job, operation)
            doc = json.load(response)
    except urllib.error.HTTPError as exc:
        usage_record(exc.code, getattr(exc, "headers", None), job, operation)
        raise RuntimeError("Linear GraphQL answered HTTP %d%s" % (exc.code, " (rate limited)" if exc.code == 429 else "")) from None
    except (OSError, ValueError, http.client.HTTPException):
        raise RuntimeError("Linear GraphQL read failed") from None
    if not isinstance(doc, dict) or doc.get("errors") or not isinstance(doc.get("data"), dict):
        text = json.dumps(doc.get("errors")) if isinstance(doc, dict) else ""
        raise RuntimeError("Linear GraphQL error" + (" (rate limited)" if re.search(r"ratelimit|rate limit", text, re.I) else ""))
    return doc["data"]


def axi_truncate(body, limit=200):
    """linear-axi's listing cut: JavaScript slices UTF-16 units, so a cut can split a surrogate pair."""
    units = body.encode("utf-16-le", "surrogatepass")
    if len(units) // 2 <= limit:
        return body
    return (units[:limit * 2].decode("utf-16-le", "surrogatepass")
            + "\n... (truncated, %d chars total - use --full to see complete body)" % (len(units) // 2))


def axi_entry(node):
    """A GraphQL issue node as the entry `linear-axi issue list --fields stateType,priority,url,project,description,assignee`
    gives, so an incremental row is the row a full listing would have produced."""
    state, team = node.get("state") or {}, node.get("team") or {}
    person = node.get("assignee") or {}
    description = node.get("description")
    priority = node.get("priority")
    return {"identifier": str(node["identifier"]), "title": str(node.get("title") or ""),
            "state": str(state.get("name") or "unknown"), "team": str(team.get("key") or "unknown"),
            "stateType": str(state.get("type") or "unknown"),
            "priority": int(priority) if isinstance(priority, (int, float)) else None,
            "url": node.get("url") if isinstance(node.get("url"), str) else "",
            "project": (node.get("project") or {}).get("name") or None,
            "description": axi_truncate(description if isinstance(description, str) else ""),
            "assignee": person.get("name") or person.get("displayName") or person.get("email") or None}


def entry_order(teams):
    """Sort key giving the listing one order, whichever way it was read: team, then open state, then identifier."""
    def key(entry):
        kind = str(entry.get("stateType") or entry.get("state") or "").lower()
        return (teams.index(entry.get("team")) if entry.get("team") in teams else len(teams),
                OPEN_STATES.index(kind) if kind in OPEN_STATES else len(OPEN_STATES), entry["identifier"])
    return key


# The cursor lets a run read only what changed since the last good one (docs/configuration/officers-progress.md).
CURSOR_FILE = "linear-cursor.json"
CURSOR_VERSION = 1
CURSOR_OVERLAP = 300          # seconds a cursor stays behind the newest update it saw
FULL_SWEEP_RUNS = 7           # every Nth successful run lists the whole team with linear-axi, the backstop
FULL_SWEEP_SECONDS = 7 * 86400
DELTA_QUERY = ("query($since:DateTimeOrDuration!,$after:String){issues(first:100,after:$after,includeArchived:true,"
               "filter:{updatedAt:{gte:$since}}){nodes{identifier title description priority url updatedAt archivedAt "
               "trashed previousIdentifiers state{name type} team{key} project{name} "
               "assignee{name displayName email}}pageInfo{hasNextPage endCursor}}}")
CLEAR_QUERY = ("query($team:String!,$state:String!,$after:String){issues(first:250,after:$after,filter:{"
               "team:{key:{eq:$team}},state:{type:{eq:$state}},hasBlockedByRelations:{eq:false}}){nodes{identifier}"
               "pageInfo{hasNextPage endCursor}}}")


def load_cursor(path, teams, now):
    """The saved cursor when it is usable for an incremental run now, else None (the run then sweeps in full)."""
    try:
        doc = json.loads(read(path))
        entries, cursor = doc["entries"], doc["cursor"]
        usable = (doc["version"] == CURSOR_VERSION and doc["teams"] == teams and isinstance(entries, dict)
                  and isinstance(cursor, str) and all(isinstance(e, dict) and e.get("identifier") == k
                                                      for k, e in entries.items())
                  and 0 <= doc["runs_since_full"] < FULL_SWEEP_RUNS - 1
                  and 0 <= now - doc["last_full"] < FULL_SWEEP_SECONDS)
        datetime.datetime.strptime(cursor, "%Y-%m-%dT%H:%M:%S.%fZ")
    except (KeyError, TypeError, ValueError):
        return None
    return doc if usable else None


def delta_listing(teams, saved, discovery):
    """(entries, clear, cursor): the saved entries brought up to date from Linear's changes since the saved cursor.

    A node that left the open states, was archived or trashed, or moved to another team drops out; a team move
    also drops the issue's old identifier. `clear` is read afresh, as identifiers only, every run.
    Raises RuntimeError on any failed read, so the caller sweeps in full.
    """
    header, entries = linear_header(), dict(saved["entries"])
    newest, after, seen = None, None, set()
    for _ in range(100):
        data = graphql(header, DELTA_QUERY, {"since": saved["cursor"], "after": after}, discovery.deadline)
        try:
            page = data["issues"]
            for node in page["nodes"]:
                for old in node.get("previousIdentifiers") or ():
                    entries.pop(old, None)
                updated = node["updatedAt"]
                newest = updated if newest is None or updated > newest else newest
                entry = axi_entry(node)
                if (node.get("archivedAt") or node.get("trashed") or entry["team"] not in teams
                        or entry["stateType"] not in OPEN_STATES):
                    entries.pop(entry["identifier"], None)
                else:
                    entries[entry["identifier"]] = entry
            discovery.scan_info["graphql_requests"] += 1
            discovery.scan_info["delta_items"] += len(page["nodes"])
            if not page["pageInfo"]["hasNextPage"]:
                break
            after = page["pageInfo"]["endCursor"]
        except (KeyError, TypeError, AttributeError, ValueError):
            raise RuntimeError("Linear GraphQL answered malformed change data") from None
        if not isinstance(after, str) or not after or after in seen:
            raise RuntimeError("Linear GraphQL gave a missing or repeated change cursor")
        seen.add(after)
    else:
        raise RuntimeError("change page cap reached (100 pages)")
    clear = set()
    for team in teams:
        for state in BLOCKABLE_STATES:
            after, seen = None, set()
            for _ in range(100):
                data = graphql(header, CLEAR_QUERY, {"team": team, "state": state, "after": after}, discovery.deadline)
                discovery.scan_info["graphql_requests"] += 1
                try:
                    page = data["issues"]
                    clear.update(str(n["identifier"]) for n in page["nodes"])
                    if not page["pageInfo"]["hasNextPage"]:
                        break
                    after = page["pageInfo"]["endCursor"]
                except (KeyError, TypeError):
                    raise RuntimeError("Linear GraphQL answered malformed unblocked data") from None
                if not isinstance(after, str) or not after or after in seen:
                    raise RuntimeError("Linear GraphQL gave a missing or repeated unblocked cursor")
                seen.add(after)
            else:
                raise RuntimeError("unblocked page cap reached (100 pages)")
    cursor = saved["cursor"]
    if newest:
        stamp = datetime.datetime.strptime(newest, "%Y-%m-%dT%H:%M:%S.%fZ") - datetime.timedelta(seconds=CURSOR_OVERLAP)
        cursor = max(cursor, stamp.strftime("%Y-%m-%dT%H:%M:%S.%f")[:-3] + "Z")
    return [e for e in entries.values()], clear, cursor


def save_cursor(path, teams, scan, now):
    """Record the entries a clean run read; the caller writes it only after the whole run succeeded."""
    saved = scan["saved"]
    full = scan["mode"] == "full"
    write(path, {"version": CURSOR_VERSION, "teams": teams, "cursor": scan["cursor"],
                 "last_full": now if full else saved["last_full"],
                 "runs_since_full": 0 if full else saved["runs_since_full"] + 1,
                 "entries": {e["identifier"]: e for e in scan["entries"]}})


def linear_rows(teams, home, requested, discovery, problems, saved=None, scan=None):
    """Team rows and the unblocked set. With a usable `saved` cursor only the changes are read (delta_listing);
    otherwise, or when that read fails, every open team issue is listed with linear-axi, the full sweep.
    `scan` receives how the listing was read and, when it was complete, what to save as the next cursor."""
    scan = {} if scan is None else scan
    listed, clear, team_complete, complete = None, None, True, True
    scan["mode"] = "full"
    if saved:
        try:
            listed, clear, cursor = delta_listing(teams, saved, discovery)
            scan.update(mode="incremental", cursor=cursor, saved=saved)
        except (RuntimeError, KeyError, TypeError, ValueError) as exc:
            print("Linear delta read failed, so the run swept in full: %s" % exc, file=sys.stderr)
            listed = None
    if listed is None:
        listed, unblocked = [], []
        sweep_started = discovery.now
        for entries, is_unblocked, states in ((listed, False, OPEN_STATES), (unblocked, True, BLOCKABLE_STATES)):
            for team in teams:
                for state in states:
                    try:
                        discovery.listing(team, state, entries, unblocked=is_unblocked)
                    except RuntimeError as exc:
                        problems.append("Linear discovery: " + str(exc))
                        team_complete = team_complete and is_unblocked
                        complete = False
        clear = {r["identifier"] for r in unblocked}
        stamp = datetime.datetime.fromtimestamp(sweep_started - CURSOR_OVERLAP, datetime.timezone.utc)
        scan.update(cursor=stamp.strftime("%Y-%m-%dT%H:%M:%S.000Z"), saved={"last_full": 0, "runs_since_full": 0})
    listed = sorted(listed, key=entry_order(teams))
    discovery.scan_info["scan"] = scan["mode"]
    discovery.stats["team_items"] = len(listed)
    discovery.stats["unblocked_items"] = len(clear)
    rows = {entry["identifier"]: linear_row(entry, home, clear) for entry in listed}
    scan["entries"], scan["complete"] = listed, complete and not discovery.stopped_reason
    pending = sorted(requested) if team_complete else []
    for position, identifier in enumerate(pending):
        if identifier in discovery.viewed:
            continue
        try:
            detail = discovery.read(["view", identifier, "--full", "--sub-issues"])
            entry = detail["issue"]
            children = detail["subIssues"]
            if not isinstance(children, list):
                raise RuntimeError("subIssues is not a list")
            # linear-axi fetches at most 50 children and exposes no continuation.
            if len(children) >= 50 or (detail.get("pagination") or {}).get("hasNextPage"):
                raise RuntimeError("sub-issues page cap reached (no supported cursor)")
            rows[identifier] = linear_row(entry, home, clear, view_parent(entry))
            discovery.viewed.add(identifier)
            discovery.stats["roots_visited"] += int(identifier in requested)
            discovery.stats["hierarchy_items"] += 1
            pending.extend(child["identifier"] for child in children)
        except (RuntimeError, KeyError, TypeError) as exc:
            kind = "requested tree" if identifier in requested else "requested-tree descendant"
            reason = str(exc) if isinstance(exc, RuntimeError) else "malformed hierarchy data"
            if not (discovery.stopped_reason or "request budget reached" in reason):
                # One unreadable root or node skips only its own subtree; the rest of the queue still reads.
                problems.append("Linear discovery: %s %s: %s; its descendants were not read" % (kind, identifier, reason))
                continue
            unread = set(pending[position + 1:]) - discovery.viewed - {identifier}
            skipped = sorted(unread & set(requested))
            problems.append("Linear discovery: %s %s: %s; %d queued hierarchy reads skipped%s" %
                            (kind, identifier, reason, len(unread),
                             "; requested roots not read: " + ", ".join(skipped) if skipped else ""))
            break
    return rows, clear


def verify_start(identifier, rows, clear, home, discovery):
    """Read a start candidate's full description and parent chain; return the failure, if any."""
    seen = set()
    while identifier and identifier not in seen:
        seen.add(identifier)
        if identifier not in discovery.viewed:
            try:
                entry = discovery.read(["view", identifier, "--full"])["issue"]
                labels = (rows.get(identifier) or {}).get("labels")
                rows[identifier] = linear_row(entry, home, clear, view_parent(entry))
                if labels:
                    rows[identifier]["labels"] = labels
            except (RuntimeError, KeyError, TypeError) as exc:
                return str(exc) if isinstance(exc, RuntimeError) else "malformed issue data"
            discovery.viewed.add(identifier)
        identifier = rows[identifier]["parent"]
    return None


REMOTE_HOME = re.compile(r"([A-Za-z0-9][A-Za-z0-9._@-]*):(/.+)")


def run_remote(source, action, *args):
    """This program's `action` run on a host:/path home over ssh, with the program itself on stdin."""
    remote = REMOTE_HOME.fullmatch(source)
    with open(os.path.abspath(__file__), "rb") as fh:
        program = fh.read()
    return command(["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=15", remote[1],
                    ("python3 -I - %s --home %s %s" % (action, shlex.quote(remote[2]), " ".join(shlex.quote(a) for a in args))).strip()], program)


def load_home(source):
    remote = REMOTE_HOME.fullmatch(source)
    if not remote:
        return scan_home(source)
    doc = json.loads(run_remote(source, "scan"))
    doc["home"] = source
    for row in doc["rows"]:
        row["owner_home"] = source
    return doc


def iso(epoch):
    return datetime.datetime.fromtimestamp(epoch, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def remaining(deadline):
    left = min(120, deadline - time.monotonic())
    if left <= 0:
        raise RuntimeError("run deadline reached")
    return left


class TransientGitHub(RuntimeError):
    """A rate-limited GitHub answer, which a short wait may fix."""


RATE_LIMITED = re.compile(r"rate[ _-]*limit|too many requests|abuse detection|secondary limit|retry[ -]after|\b(?:403|429)\b", re.I)


def list_open_prs(repo, deadline):
    try:
        raw = command(["gh-axi", "api", "GET", "/repos/" + repo + "/pulls?state=open&per_page=100",
                       "--paginate", "--full", "--jq", '.[] | "PRJSON " + tojson'], timeout=remaining(deadline))
    except RuntimeError as exc:
        if RATE_LIMITED.search(str(exc)):
            raise TransientGitHub(str(exc)) from None
        raise
    prs = []
    for line in raw.splitlines():
        if not line.strip():
            continue
        if not line.startswith("PRJSON "):
            if RATE_LIMITED.search(line):
                raise TransientGitHub("rate limited: " + redact(line, 120))
            raise RuntimeError("unexpected GitHub output: " + redact(line, 120))
        prs.append(json.loads(line[7:]))
    return prs


def open_prs(repos, deadline, cache=None):
    """({open PRs}, {repo: reason}): each repo is listed at most once per run.

    A blank answer is a repo with no open PRs. A rate-limited answer is retried with backoff (2, 8, then 30 seconds); any other failure is retried once.
    A repo that still fails is named in the gaps and never aborts the other repos.
    """
    cache = {} if cache is None else cache
    prs, gaps = [], {}
    for repo in repos:
        if not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", repo):
            raise RuntimeError("repos must contain comma-separated owner/repo names")
        if repo in cache:
            prs.extend(cache[repo])
            continue
        waits, attempt = [2], 0
        while True:
            attempt += 1
            try:
                cache[repo] = list_open_prs(repo, deadline)
                prs.extend(cache[repo])
                break
            except (OSError, ValueError, RuntimeError, subprocess.TimeoutExpired) as exc:
                reason = ("timeout after %.0f seconds" % exc.timeout if isinstance(exc, subprocess.TimeoutExpired)
                          else str(exc) or type(exc).__name__)
                print("open PR listing failed for %s (attempt %d): %s" % (repo, attempt, reason), file=sys.stderr)
                if isinstance(exc, TransientGitHub):
                    waits = [2, 8, 30]
                if attempt > len(waits) or str(exc) == "run deadline reached":
                    gaps[repo] = reason
                    break
                time.sleep(min(waits[attempt - 1], max(0, deadline - time.monotonic())))
    return prs, gaps


def row_repo(row, repos, team):
    """The repo in `repos` that a start row belongs to, or None when nothing ties it to one.

    A row's own project decides; a row without one is placed by the office routing rungs (scope_route), with each
    repo standing in for an office, so team Linear items go to the PropertyCompass2 repo. A Fleet project or
    `area:fleet` Linear item lives in a fleet repo its title rarely names, so it is claimed by none.
    """
    if row.get("linear_only") and ((row.get("project") or "").strip().lower() == "fleet"
                                   or "area:fleet" in {name.lower() for name in row.get("labels") or ()}):
        return None
    wanted = {r.lower(): r for r in repos}
    project = "" if row.get("linear_only") else (row.get("project") or "").strip().lower()
    if project in wanted:
        return wanted[project]
    base = project.rsplit("/", 1)[-1]
    for lowered, repo in wanted.items():
        if base and lowered.rsplit("/", 1)[-1] == base:
            return repo
    return scope_route(row, [Office(r, {r.rsplit("/", 1)[-1].lower()}, "", "") for r in repos], team)[0]


def reconcile_merge_asks(rows, problems, deadline, linear):
    """Mark merge asks whose PRs all merged, or any closed unmerged; local rows read linked Linear text."""
    cache = {}
    for row in rows:
        description = row.get("description", "") + "".join(
            "\n" + linear[i].get("description", "") for i in row["linear_ids"] if i in linear and linear[i] is not row)
        hold = row["tags"].get("hold", "")
        kind = next(filter(None, [classify(row)[0]] + [classify(linear[i])[0] for i in row["linear_ids"]
                                                        if i in linear and linear[i] is not row]), None)
        title = "" if kind in ("code-review", "bug") else row["title"]
        request = lee_request_text(dict(row, description=description)) + "\n" + hold + "\n" + title
        merge_ask = re.search(r"\bmerg(?:e|ing)(?:[- ]word)?\b", request, re.I)
        urls = set(re.findall(r"https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/pull/[0-9]+\b",
                              "\n".join((row["title"], description, hold, row.get("link", ""))))) if merge_ask else set()
        states = []
        for url in sorted(urls):
            if url not in cache:
                path = urllib.parse.urlsplit(url).path.split("/")
                endpoint = "/repos/%s/%s/pulls/%s" % (path[1], path[2], path[4])
                try:
                    raw = command(["gh-axi", "api", "GET", endpoint, "--jq",
                                   '"PRSTATE " + ({state: .state, merged: .merged} | tojson)'], timeout=remaining(deadline))
                    if not raw.startswith("PRSTATE "):
                        raise ValueError("unexpected PR state format")
                    state = json.loads(raw[8:])
                    if state.get("state") not in ("open", "closed") or type(state.get("merged")) is not bool:
                        raise ValueError("invalid PR state")
                    cache[url] = "merged" if state["merged"] else state["state"]
                except (OSError, ValueError, AttributeError, RuntimeError, subprocess.TimeoutExpired) as exc:
                    cache[url] = None
                    problems.append("GitHub merge-ask PR state unavailable: " + url
                                    + (" (%s)" % exc if str(exc) == "run deadline reached" else ""))
            states.append(cache[url])
        row["finished_merge_ask"] = bool(states) and all(s == "merged" for s in states)
        row["closed_unmerged_pr"] = "closed" in states
        row["pending_merge_pr"] = bool(states) and not row["finished_merge_ask"]


def classify(row):
    """Return (class, tag_source); Linear sources name the free text that authorised it."""
    linear_only = row.get("linear_only")
    local = row.get("origin", "backlog")
    kind = row["tags"].get("kind", "").lower()
    text = row["title"].lower()
    if kind in ("security", "cve", "code-review", "bug"):
        return kind, "linear-free-text:kind" if linear_only else local
    for name, label, pattern in (("cve", "CVE", r".*\bcve-\d{4}-\d+\b"), ("security", "Security", r"security\b"),
                                 ("code-review", "scheduled-review", r"\[scheduled-review\]"),
                                 ("code-review", "Code review", r"code[- ]review (?:finding|fix)\b"),
                                 ("bug", "Bug", r"bug(?: report)?\b")):
        if re.match(pattern, text):
            return name, "linear-title-prefix:" + label if linear_only else local
    labels = {name.lower() for name in row.get("labels") or ()}
    if labels and not labels & RESERVED_LABELS:
        for label, name in LABEL_CLASSES:
            if label in labels:
                return name, "linear-label:" + label
    if kind in ("feature", "fleet") and row["tags"].get("requested-by", "").lower() == "lee":
        return "requested-" + kind, (local if local == "top-of-mind" else
                                     "linear-free-text:requested-by" if linear_only else local)
    return None, None


def lee_request_text(row):
    """Select requested decisions/actions, never incidental finding vocabulary."""
    title = re.sub(r"^(?:bug(?: report)?|security)\s*:\s*", "", row["title"], flags=re.I)
    explicit = re.compile(r"^\s*(?:[-*]\s*)?(?:ask(?: for)? Lee|decision for Lee|Lee ask|needs? Lee)(?:\s*:\s*|\s+-\s+|\s+to\s+)(.+)", re.I)
    imperative = re.compile(r"^Lee,?\s+(?:to|must|should)\s+(.+)", re.I)
    asks = []
    for line in (title + "\n" + row.get("description", "")).splitlines():
        line = line.lstrip("# ").replace("**", "")
        match = explicit.match(line) or imperative.match(line)
        if match:
            asks.append(match[1])
    # Unclassified titles need an actual request; review and bug titles describe findings.
    kind = row.get("authorising_class") or classify(row)[0]
    if kind and kind not in ("code-review", "bug"):
        subject = MERGE_NOTE.sub("", title)
        choice_title = KNOWN_NAMES.sub("", re.sub(r"(?<!\w)/[^\s;,)]+", "", subject))
        if CHOICES.search(choice_title):
            asks.append(choice_title)
        elif RESTRICTED.search(subject):
            asks.append(subject)
    return "\n".join(asks)


def lee_ask(row):
    if CALL_ROW.search(row["id"]):
        return "Lee's call: " + row["title"]
    text = lee_request_text(row)
    choice = CHOICES.search(KNOWN_NAMES.sub("", text))
    restricted = RESTRICTED.search(text)
    if choice:
        return "Lee decides the " + choice[1].lower() + " choice"
    if restricted:
        return "Outside automatic-start authority: " + restricted[1].lower()
    if text:
        return "Explicit decision or action requested from Lee"
    return None


def read_top_of_mind(url):
    """Read one fresh payload; reject the whole source if any candidate is malformed."""
    if not https_url(url):
        raise ValueError("Top of Mind requires HTTPS")
    with urllib.request.urlopen(url, timeout=5) as response:
        payload = json.load(response)
    if not isinstance(payload, dict) or not isinstance(payload.get("rows"), list):
        raise ValueError("invalid Top of Mind rows")
    rows = payload["rows"]
    for row in rows:
        if (not isinstance(row, dict) or not isinstance(row.get("id"), str) or not row["id"]
                or not isinstance(row.get("words"), str) or not row["words"]
                or row.get("status") not in ("not-started", "under-way", "waiting", "done")
                or not isinstance(row.get("work"), list)
                or row.get("kind", "ask") not in ("ask", "statement")):
            raise ValueError("invalid Top of Mind row")
        for work in row["work"]:
            if not isinstance(work, dict) or not isinstance(work.get("home"), str):
                raise ValueError("invalid Top of Mind work")
        for entry in [row] + row["work"]:
            if type(entry.get("priority", 0)) is not int or entry.get("priority", 0) not in range(5):
                raise ValueError("invalid Top of Mind priority")
            links = entry.get("links", [])
            if not isinstance(links, list) or any(not isinstance(link, dict)
                                                or not isinstance(link.get("url"), str) for link in links):
                raise ValueError("invalid Top of Mind links")
    return [r for r in rows if r["status"] != "done"]


def top_of_mind_items(asks, rows, issues, prs, homes):
    """Attach asks to existing work before classification, never enqueue a second copy."""
    scanned = {"main": homes[0], "skipper": homes[0]}
    for path in reversed(homes):
        scanned.update({path: path, os.path.basename(path.split(":", 1)[-1].rstrip("/")): path})
    extra = []
    for ask in asks:
        work = ask["work"]
        owners = sorted({w["home"] for w in work if w.get("status") != "done"})
        others = [owner for owner in owners if owner not in scanned]
        links = [link["url"] for entry in [ask] + work for link in entry.get("links", [])]
        text = "\n".join([ask["words"]] + [str(w.get("title", "")) for w in work] + links)
        identifiers = set(LINEAR_ID.findall(text))
        titles = {title_key(title) for title in [ask["words"]] + [str(w.get("title", "")) for w in work]} - {""}
        found = [r for r in rows + issues + extra if r["id"] == ask["id"]
                 or identifiers.intersection(r["linear_ids"])
                 or title_key(r["title"]) in titles
                 or (r.get("link") and r["link"] in links)
                 or any(url.endswith("/captains-log#" + r["id"]) for url in links)]
        # Judge merges a Linear issue into the home records that link it.
        matches = []
        for match in found:
            local = [r for r in rows if r is match or (match.get("linear_only") and match["linear_id"] in r["linear_ids"])]
            matches += [r for r in local or [match] if not any(r is m for m in matches)]
        owned = any(any(r is m for m in rows) for r in matches)
        if not matches:
            if ask.get("kind") == "statement":
                continue  # a statement is evidence only; it never becomes new work
            if ask_skip(ask["words"])[1] == "approval":
                ask["unjoined"] = True  # an approval joins existing work or is listed, never started
                continue
            owner = scanned.get(owners[0], homes[0]) if owners and not others else homes[0]
            row = item(ask["id"], ask["words"], owner, text)
            row.update(section="queued", origin="top-of-mind")
            if work and all(w.get("status") == "done" for w in work):
                row["top_reason"] = "Done/unknown: linked work is recorded done"
            row["priority"] = ask.get("priority", 0) or next(
                (w["priority"] for w in work if w.get("priority")), 0)
            row["link"] = next(iter(links), "")
            extra.append(row)
            matches = [row]
        for row in matches:
            row["evidence"].append("Top of Mind: " + ask["id"] + " - " + ask["words"])
            if links:
                row["links"] = sorted(set(row.get("links", [])) | set(links))
            if (ask.get("kind") != "statement" and ask_skip(ask["words"])[1] != "approval"
                    and not classify(row)[0]):
                row["origin"] = "top-of-mind"
                row["tags"] = dict(row["tags"], kind="feature", **{"requested-by": "Lee"})
            matching_prs = [pr for pr in prs if pr.get("html_url") in links
                            or set(LINEAR_ID.findall((pr.get("title") or "") + "\n" + (pr.get("body") or "")))
                            .intersection(row["linear_ids"])
                            or (pr.get("head") or {}).get("ref", "").endswith("/" + row["id"])]
            if matching_prs:
                row["top_reason"] = "Already in flight: " + (matching_prs[0].get("html_url")
                                                            or matching_prs[0].get("title") or row["id"])
            elif others and not owned:
                row["top_reason"] = "Owned by another home: " + ", ".join(others)
            elif ask["status"] == "waiting":
                row["top_reason"] = "waiting (Top of Mind status)"
            elif ask["status"] == "under-way" and not work:  # with recorded work it is a stalled ask: it may restart
                row["top_reason"] = "Already under way (Top of Mind status); it records no work to restart"
            elif any("/captains-log#" in url for url in links) and row.get("section") != "done":
                row["top_reason"] = "Waiting on Lee: linked Captain's Log card"
    return extra


def judge(snapshots, issues, requested, prs, problems, team, unchecked, blockers, top_of_mind=(), repo_gaps=None, repos=(), teams=()):
    doc = {"schema_version": 1, "source": "progress-officer", "doing": [], "done": [],
           "start_requests": [], "asks_for_lee": [], "excluded": [], "log_replies": [], "unclassified": 0,
           "log_replies_dropped": 0, "filler": None, "coverage": problems}
    team_id = re.compile(r"\b(?:%s)-\d+\b" % "|".join(map(re.escape, teams or (team,))))
    rows = [row for snapshot in snapshots for row in snapshot["rows"]]
    homes = [snapshot["home"] for snapshot in snapshots] or ["unknown"]
    asks = []
    seen_titles = set()

    def exclude(ask, reason):
        row = item(ask["id"], ask["words"], homes[0], "")
        row.update(reason=reason, tag_source=None, evidence=["Top of Mind: " + ask["id"] + " - " + ask["words"]])
        doc["excluded"].append(row)

    for ask in top_of_mind:
        if (ask.get("kind") != "statement" and reply_skip(ask) and BUTTON_LABEL.match(" ".join(ask["words"].split()))
                and ask_skip(ask["words"])[1] != "approval"):
            # A card button's label is not an ask: it is in no digest section and only in the dropped count.
            # One worded as an approval ("(A) Merge PR #12") still joins its work as evidence.
            doc["log_replies_dropped"] += 1
            continue
        reason = non_work(ask["words"], free_text=True)
        kind = None
        if not reason and ask.get("kind") != "statement":
            reason, kind = ask_skip(ask["words"])
            if not reason and (reason := reply_skip(ask)):
                kind = "answer"
                doc["log_replies"].append({"id": ask["id"], "words": ask["words"]})
        if kind == "approval":
            reason = None
        if not reason:
            key = title_key(ask["words"])
            if kind != "approval" and ask.get("kind") != "statement" and key:
                if key in seen_titles:
                    exclude(ask, "Duplicate of another Top of Mind ask in this run")
                    continue
                seen_titles.add(key)
            asks.append(ask)
            continue
        # Dropped before matching, so non-work never joins, reclassifies, or starts other work.
        exclude(ask, reason)
    rows += top_of_mind_items(asks, rows, issues, prs, homes)
    for ask in asks:
        if ask.get("unjoined"):
            exclude(ask, ask_skip(ask["words"])[0] + "; it matches no recorded work")
    category = {}
    linked = {}
    for row in rows:
        row["linear_ids"] = [i for i in row["linear_ids"] if team_id.fullmatch(i)]
        row["linear_id"] = row["linear_ids"][0] if len(row["linear_ids"]) == 1 else None
        for identifier in row["linear_ids"]:
            linked.setdefault(identifier, []).append(row)
            if row["tags"].get("requested-by", "").lower() == "lee":
                requested.add(identifier)
    by_linear = {r["linear_id"]: r for r in issues}
    for row in issues:
        copies = linked.get(row["linear_id"], [])
        if copies:
            # Local task records determine home and status; Linear supplies class,
            # parentage, and severity. Multiple homes are reconciled below.
            for copy in copies:
                copy.update({k: v for k, v in row.items() if k in ("state", "parent", "priority", "linear_blocked")})
                copy["evidence"] += row["evidence"]
                copy["link"] = copy.get("link") or row["link"]
                copy["linear_class"] = classify(row)
                copy["description"] = row.get("description", "")
            by_linear[row["linear_id"]] = copies[0]
        elif row["state"] not in FINISHED or any(e.startswith("Top of Mind: ") for e in row["evidence"]):
            rows.append(row)
    pr_ids = set()
    pr_branches = set()
    for pr in prs:
        pr_ids.update(team_id.findall((pr.get("title") or "") + "\n" + (pr.get("body") or "")))
        if (pr.get("head") or {}).get("ref"):
            pr_branches.add(pr["head"]["ref"])
    # Evaluate ancestors iteratively: completed parents still carry the original
    # request; a held parent stops inheritance.
    def ancestry(row):
        chain, seen = [], set()
        while row and row["id"] not in seen:
            chain.append(row)
            seen.add(row["id"])
            row = by_linear.get(row.get("parent"))
        return chain

    for row in rows:
        if row.get("finished_merge_ask"):
            if any(e.startswith("Top of Mind: ") for e in row["evidence"]):
                row["reason"] = "Done/unknown: linked merge request is completed"
                doc["excluded"].append(row)
            continue
        chain = ancestry(row)
        authorised, source = classify(row)
        if not authorised:
            authorised, source = row.get("linear_class") or (None, None)
        root = next((r for r in chain if r.get("linear_id") in requested), None)
        if root and not authorised:
            authorised, source = "requested-feature", "requested-root:" + root["linear_id"]
            row["evidence"].append("Lee-requested root " + root["linear_id"])
            row["owner_home"] = root["owner_home"]
        row["authorising_class"] = authorised
        row["tag_source"] = source
        ask = lee_ask(row)
        held = any(any(k in r["tags"] for k in ("hold", "hold-kind", "blocked-by", "blocked", "deps"))
                   or r.get("open_calls") or r.get("linear_blocked") for r in chain)
        copies = [copy for ident in row["linear_ids"] for copy in linked.get(ident, [])]
        other_busy = any(r is not row and (r["section"] in ("in flight", "done") or r.get("has_meta")
                         or r.get("open_calls") or any(k in r["tags"] for k in ("hold", "hold-kind", "blocked-by")))
                         for r in copies)
        state = row.get("state", "")
        finished = row.get("section") == "done" or state in FINISHED or row.get("latest") in ("done", "failed")
        moving = (row.get("section") == "in flight" or row.get("has_meta") or state == "started"
                  or row.get("latest") in ("working", "paused"))
        if row.get("top_reason"):
            row["reason"] = row["top_reason"]
            doc["excluded"].append(row)
        elif not authorised and not row.get("captains_log_key") and (not ask or finished or moving):
            doc["unclassified"] += not finished
        elif held:
            row["reason"] = "Already held, blocked, or carded; firstmate must reconcile it"
            if any(r["tags"].get("hold-kind") == "captain" or r.get("open_calls") for r in chain):
                category[id(row)] = "Waiting on Lee"
            doc["excluded"].append(row)
        elif moving:
            row["reason"] = "Already in flight"
            category[id(row)] = "Already in flight"
            doc["doing"].append(row)
        elif row.get("section") == "done" or state in FINISHED:
            row["reason"] = "Recorded completed or canceled"
            row["outcome"] = "skipped" if state in ("canceled", "cancelled", "duplicate") else "ok"
            doc["done"].append(row)
        elif (other_busy or (row.get("pending_merge_pr") and not ask) or pr_ids.intersection(row["linear_ids"])
              or any(branch == row["id"] or branch.endswith("/" + row["id"]) for branch in pr_branches)):
            row["reason"] = "Already held, blocked, carded, in flight, or covered by an open PR"
            doc["excluded"].append(row)
        elif row.get("latest") in ("done", "failed"):
            row["reason"] = "Recorded worker outcome; firstmate owns landing or retry"
            row["outcome"] = "failed" if row["latest"] == "failed" else "ok"
            doc["done"].append(row)
        elif ask:
            row["reason"] = ask
            category[id(row)] = "Waiting on Lee"
            doc["asks_for_lee"].append(row)
        elif state and state not in UNSTARTED:
            row["reason"] = "Linear state is not unstarted: " + state
            doc["excluded"].append(row)
        elif row["linear_ids"] and not any(i in by_linear for i in row["linear_ids"]):
            row["reason"] = "Linked Linear item was not found; firstmate must reconcile it"
            doc["excluded"].append(row)
        elif any(i in unchecked for i in row["linear_ids"]):
            row["reason"] = "Start check incomplete; firstmate must reconcile it"
            doc["excluded"].append(row)
        else:
            row["reason"] = "Unstarted work authorised by " + row["authorising_class"]
            doc["start_requests"].append(row)
        if row.get("closed_unmerged_pr") and any(doc[k] and doc[k][-1] is row for k in ("asks_for_lee", "excluded")):
            row["reason"] = "PR closed unmerged: check whether still needed"
            category.pop(id(row), None)
    asking = {id(r) for r in doc["asks_for_lee"]}
    starts, doc["start_requests"] = doc["start_requests"], []
    for row in starts:
        ancestor = next((r for r in ancestry(row)[1:] if id(r) in asking), None)
        if ancestor:
            row["reason"] = "Held until Lee answers the ancestor's ask: " + ancestor["id"]
            category[id(row)] = "Waiting on Lee"
            doc["excluded"].append(row)
        else:
            doc["start_requests"].append(row)
    doc["start_requests"].sort(key=lambda r: (CLASS_ORDER[r["authorising_class"]],
                                             r["priority"] or 5, r["id"], r["owner_home"]))
    pr_titles = {title_key(pr.get("title") or ""): pr.get("html_url") or "an open PR" for pr in prs}
    pr_titles.pop("", None)
    seen = {}
    unique = []
    for row in doc["start_requests"]:
        key = row["linear_id"] or (row["owner_home"], row["id"])
        title = title_key(row["title"])
        from_ask = any(e.startswith("Top of Mind: ") for e in row["evidence"][:1])
        reason = non_work(row["title"]) or (
            "Duplicate of start request " + seen[key] if key in seen else
            "Duplicate of open-PR work: " + pr_titles[title] if from_ask and title in pr_titles else None)
        if reason:
            row["reason"] = reason
            doc["excluded"].append(row)
            continue
        seen[key] = row["id"]
        unique.append(row)
    doc["start_requests"] = unique
    repo_gaps = repo_gaps or {}
    if repo_gaps and not blockers:
        # A repo whose open-PR list is missing holds its own starts, and work no repo claims could be any repo's.
        kept, unclaimed = [], []
        missing = ", ".join(sorted(repo_gaps))
        for row in doc["start_requests"]:
            repo = row_repo(row, repos, team)
            if repo in repo_gaps:
                row["reason"] = "Start deferred because the duplicate-start check is unavailable for " + repo
                doc["excluded"].append(row)
            elif repo is None:
                row["reason"] = "Start deferred because no repository claims it and the duplicate-start check is unavailable for " + missing
                doc["excluded"].append(row)
                unclaimed.append(row["id"])
            else:
                kept.append(row)
        doc["start_requests"] = kept
        problems = problems + ["Starts held for %s: duplicate-start check unavailable: open PR discovery unavailable or incomplete (%s: %s)%s"
                               % (repo, repo, reason, "; unclaimed starts held too: " + ", ".join(unclaimed) if unclaimed else "")
                               for repo, reason in sorted(repo_gaps.items())]
    if blockers:
        for row in doc["start_requests"]:
            row["reason"] = "Start deferred because the duplicate-start check is unavailable"
            doc["excluded"].append(row)
        doc["start_requests"] = []
        problems = problems + ["Starts held: duplicate-start check unavailable: " + "; ".join(blockers)]
    doc["coverage"] = problems + ["Linear discovery: start check %s: %s" % gap for gap in sorted(unchecked.items())]
    for rank, row in enumerate(doc["start_requests"], 1):
        row["rank"] = rank
    doc["top_of_mind"] = []
    for key in ("start_requests", "doing", "done", "asks_for_lee", "excluded"):
        for row in doc[key]:
            label = category.get(id(row))
            reason = row["reason"] if not label else label + ": " + row["id"] + (
                "" if row["reason"] == label else "; " + row["reason"])
            doc["top_of_mind"] += [e.removeprefix("Top of Mind: ") + ": " + reason
                                   for e in row["evidence"] if e.startswith("Top of Mind: ")]
    for key in ("doing", "done", "start_requests", "asks_for_lee", "excluded"):
        for row in doc[key]:
            for private in list(row):
                if private not in ("id", "title", "owner_home", "linear_id", "linear_ids",
                                   "authorising_class", "tag_source", "reason", "evidence", "priority", "rank", "execute"):
                    if private not in ("link", "links", "project", "linear_only", "outcome", "captains_log_key"):
                        row.pop(private, None)
    return doc


def filler_for(doc, date):
    if doc["coverage"] or doc["start_requests"] or doc["doing"]:
        return None
    choices = ("bug sweep", "code review", "librarian pass", "ideation pass")
    return {"kind": choices[datetime.date.fromisoformat(date).toordinal() % len(choices)],
            "reason": "No authorised unstarted work or authorised work in flight; rotate daily discovery passes",
            "tag_source": "standing-authority:filler", "requires_firstmate": True}


def alnum(name):
    return re.sub(r"[^0-9a-z]", "", name.casefold())


Office = collections.namedtuple("Office", "home projects role mandate")


def parse_office(arg):
    """<home>=<projects>[=<role>[=<mandate>]] from fm-officer.sh's --start-home; projects are comma-separated."""
    home, projects, role, mandate = (arg.split("=", 3) + ["", "", ""])[:4]
    return Office(home, {p.lower() for p in projects.split(",") if p}, role, mandate)


def ask_text(row):
    """The row's title plus the words of the Top of Mind asks joined to it, without their record ids."""
    words = [re.sub(r"^[\w.-]+ - ", "", e.removeprefix("Top of Mind: ")) for e in row["evidence"]
             if e.startswith("Top of Mind: ")]
    return "\n".join(dict.fromkeys([row["title"]] + words))


def scope_route(row, offices, team, jev=None):
    """The office home a project-less row's own evidence names, else the reason it is unrouted.

    Rungs are tried in order and the first that names any office decides: the repository of a linked GitHub URL,
    a project name in the ask's words, a Linear id in the run's team (PropertyCompass2), then the ask's source
    (a Captain's Log "Start fix:" tap goes to the office with the quartermaster role).
    A rung that names two offices is ambiguous, never a guess. An ask a rung places still passes local-jev's hold
    checks (a "Start fix:" tap skips the not-a-start one). When none names an office, local-jev labels the ask.
    """
    text = ask_text(row)
    words = re.findall(r"[0-9a-z]+", text.casefold())
    named = set(words) | {a + b for a, b in zip(words, words[1:])}
    repos = {alnum(m[1].removesuffix(".git")) for m in GITHUB_REPO.findall(" ".join([row.get("link", ""), *row.get("links", []), text]))}
    linear = {"propertycompass2"} if any(i.partition("-")[0] == team for i in row["linear_ids"]) else set()
    fleet = any(i.partition("-")[0] == "FLEET" for i in row["linear_ids"])
    title = row["title"].lstrip()
    rungs = (("a linked repository", lambda o: {n for n in map(alnum, o.projects) if n in repos}),
             ("a project name in the text", lambda o: {n for n in map(alnum, o.projects)
                                                       if n in named or n.rstrip("0123456789") in named}),
             ("a Linear id in team " + team, lambda o: {n for n in map(alnum, o.projects) if n in linear}),
             ("a Linear id in team FLEET", lambda o: {o.role} if fleet and o.role == "quartermaster" else set()),
             ("its source", lambda o: {role for mark, role in SOURCE_ROLES if o.role == role and mark.match(title)}))
    for label, match in rungs:
        hits = {o.home: found for o in offices if (found := match(o))}
        if len(hits) == 1:
            why = jev and jev.hold(text, title.casefold().startswith("start fix:"), subject=row_key(row))
            return (None, why) if why else (next(iter(hits)), None)
        if hits:
            return None, "ambiguous: %s names %d offices (%s)" % (
                label, len(hits), ", ".join(sorted(n for names in hits.values() for n in names)))
    if jev:
        return jev.place(text, subject=row_key(row))
    return None, "no linked repository, project name, team Linear id or source matches an office"


# What each office role works on, in words local-jev can tell apart; a role not listed falls back to its registry mandate.
ROLE_SCOPES = {
    "navigator": "Work on the PropertyCompass2 app: its features, pages, calculators, data, database, queries, schema, "
                 "listings, photos, members, or research to improve it.",
    "quartermaster": "Work on the agent fleet itself: agents, second mates, officers, firstmate, skills, the fleet app, "
                     "its run pages, machines, session logs, or process improvement.",
}
# The local-jev questions and bars. The wordings and bars were tuned on the saved 2026-11-05 live digests with no
# held-out set (data/progress-topofmind-to-offices/measurement.md); re-measure before changing any of them.
# `noul`: is the ask about either office's work at all; below the bar it fits no office.
SCOPE_QUESTION = ("Does this concern the PropertyCompass2 app or the agent fleet, rather than something unrelated to both?",)
SCOPE_MINIMUM = 0.2
# `noul`: is the ask not a start at all (a constraint, an answer, an approval, a decision); at the bar it stays with Lee.
NOT_A_START = ("Which is this?",
               "A constraint ('not ready yet'), an answer or permission given to agents, an approval, a decision, "
               "or information; nothing new is asked of an agent",
               "A request for an agent to investigate, build, fix, check or change something")
NOT_A_START_MINIMUM = 0.85
# `noul`: is the ask a pricing, legal, payments or spending change; at the bar it stays with Lee.
MONEY_LEGAL_QUESTION = ("Is this a change to pricing, legal text, payments or spending?",)
MONEY_LEGAL_MINIMUM = 0.85
# `choice`: the pick between the offices' roles must reach this bar.
OFFICE_MINIMUM = 0.7


def jev_receipt(kind, fields):
    """Appends one local-jev receipt through bin/fm-jev-receipts.py (docs/local-jev-receipts.md owns the schema) and
    returns its receipt id; a writer that cannot load or write prints one stderr warning and returns None."""
    try:
        path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "fm-jev-receipts.py")
        mod = sys.modules.get("fm_jev_receipts")
        if mod is None:
            spec = importlib.util.spec_from_file_location("fm_jev_receipts", path)
            mod = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(mod)
            sys.modules["fm_jev_receipts"] = mod
        return mod.append(kind, fields)
    except Exception as exc:  # a receipt must never break its caller
        sys.stderr.write("local-jev receipt: not written (%s: %s)\n" % (type(exc).__name__, exc))
        return None


def row_key(row):
    return row.get("linear_id") or row.get("id") or row.get("kind")


class LocalJev:
    """Places an ask with an office through the local-jev skill's jev.py, or leaves it with main.

    place() runs four checks, in order, each stopping the ask with main and a reason when it fails: a `choice` over
    the registered offices' roles (no main option) must reach OFFICE_MINIMUM; a `noul` SCOPE_QUESTION check asks
    whether the ask is about the app or the fleet at all and below SCOPE_MINIMUM it fits no office; then hold()'s two.
    hold() also runs on every ask scope_route's evidence or source places: a `noul` NOT_A_START check holds a
    constraint, answer, approval or decision for Lee at NOT_A_START_MINIMUM (skipped for a "Start fix:" tap, which
    is the captain's own start), and a `noul` MONEY_LEGAL_QUESTION check holds a pricing, legal, payments or
    spending change for Lee at MONEY_LEGAL_MINIMUM.
    Only the ask's words are sent. Any failure, including a timeout or an unreadable answer, is remembered so the
    rest of the run stays with `home`.
    Every ask is a `call` receipt and what the officer did with it a `decision` receipt (docs/local-jev-receipts.md).
    """
    QUESTION = "Which office should start this work?"

    def __init__(self, offices, script=None):
        self.script = script or os.environ.get("FM_LOCAL_JEV") or os.path.expanduser("~/.claude/skills/local-jev/jev.py")
        self.offices = {o.role: o for o in offices if o.role}
        if any(not o.role for o in offices):
            self.unplaceable = "an office has no role"
        elif len(self.offices) != len(offices):
            self.unplaceable = "two offices share a role"
        else:
            self.unplaceable = None
        self.down = None
        self.last = (None, None)

    def options(self):
        return {role: "%s Projects: %s." % (ROLE_SCOPES.get(role, o.mandate), ", ".join(sorted(o.projects)))
                for role, o in self.offices.items()}

    def ask(self, text, *args):
        run = subprocess.run([sys.executable, "-I", self.script, *args, "--state-file", "-"],
                             input=text, capture_output=True, text=True, timeout=20, check=False,
                             env=dict(os.environ, LOCAL_JEV_RECEIPTS="0"))  # this officer writes its own receipts
        if run.returncode:
            raise RuntimeError("exit %d" % run.returncode)
        return json.loads(run.stdout)

    def call(self, caller, subject, text, kind, question, criteria, floor, args):
        """(answer, receipt id): one ask, its call receipt written whether it answers or raises."""
        record = {"caller": caller, "subject": subject, "model": None, "route": "jev.py:" + kind, "served_adapter": None,
                  "request": {"state": text, "question": question, "criteria": criteria}, "pick": None,
                  "confidence": None, "probabilities": None, "floor": floor, "latency_ms": None, "error": None}
        started = time.monotonic()
        try:
            answer = self.ask(text, kind, question, *args)
            if kind == "noul":
                p = float(answer["noul"])
                record.update(pick="true" if p >= floor else "false", confidence=max(p, 1.0 - p),
                              probabilities={"true": p, "false": 1.0 - p})
            else:
                label, confidence = answer["choice"], float(answer["confidence"])
                record.update(pick=label if confidence >= floor else "abstain", confidence=confidence,
                              probabilities=answer.get("probabilities"))
        except Exception as exc:
            record.update(latency_ms=int((time.monotonic() - started) * 1000), error=type(exc).__name__ + (": " + str(exc) if str(exc) else ""))
            self.last = (jev_receipt("call", record), "timeout" if isinstance(exc, subprocess.TimeoutExpired) else "fallback:main")
            raise
        record["latency_ms"] = int((time.monotonic() - started) * 1000)
        return answer, jev_receipt("call", record)

    def decide(self, receipt, caller, subject, decision, source):
        return jev_receipt("decision", {"receipt_id": receipt, "caller": caller, "subject": subject, "decision": decision,
                                        "source": source, "overridden": False, "override_by": None, "corrected_decision": None})

    def noul(self, text, question, *criteria, floor=0.5, subject=None, caller="progress-hold"):
        args = [a for flag, value in zip(("--true", "--false"), criteria) for a in (flag, value)]
        named = {"true": criteria[0] if criteria else None, "false": criteria[1] if len(criteria) > 1 else None}
        try:
            answer, receipt = self.call(caller, subject, text, "noul", question, named, floor, args)
        except Exception:
            self.decide(self.last[0], caller, subject, None, self.last[1])
            raise
        p = float(answer["noul"])
        self.decide(receipt, caller, subject, "true" if p >= floor else "false", "model")
        return p

    def failed(self, exc):
        self.down = type(exc).__name__ + (": " + str(exc) if str(exc) else "")
        return "local-jev unavailable: " + self.down

    def hold(self, text, start_fix=False, subject=None):
        """The reason to keep a placed ask with Lee, else None; a check that cannot run keeps it too."""
        if self.down:
            return "local-jev unavailable: " + self.down
        try:
            not_a_start = 0.0 if start_fix else self.noul(text, *NOT_A_START, floor=NOT_A_START_MINIMUM, subject=subject)
            money_legal = self.noul(text, *MONEY_LEGAL_QUESTION, floor=MONEY_LEGAL_MINIMUM, subject=subject)
        except (OSError, RuntimeError, ValueError, KeyError, TypeError, subprocess.TimeoutExpired) as exc:
            return self.failed(exc)
        if not_a_start >= NOT_A_START_MINIMUM:
            return "local-jev says it is a constraint, answer or decision for Lee, not a request for work (%.2f)" % not_a_start
        if money_legal >= MONEY_LEGAL_MINIMUM:
            return "local-jev says it changes pricing, legal text, payments or spending, which Lee decides (%.2f)" % money_legal
        return None

    def place(self, text, subject=None):
        if self.down or self.unplaceable:
            return None, "local-jev unavailable: " + (self.down or self.unplaceable)
        receipt = None

        def decide(decision, source):
            self.decide(receipt, "progress-place", subject, decision, source)
        try:
            options = self.options()
            try:
                answer, receipt = self.call("progress-place", subject, text, "choice", self.QUESTION, options, OFFICE_MINIMUM,
                                            [a for k, v in options.items() for a in ("-o", k + "=" + v)])
            except Exception:
                receipt = self.last[0]
                decide(None, self.last[1])
                raise
            label, confidence = answer["choice"], float(answer["confidence"])
            if label not in options:
                decide(None, "fallback:main")
                raise ValueError("unknown label")
            if confidence < OFFICE_MINIMUM:
                decide(None, "abstain")
                return None, "local-jev unsure: %s at %.2f, below %.1f" % (label, confidence, OFFICE_MINIMUM)
            try:
                in_scope = self.noul(text, *SCOPE_QUESTION, floor=SCOPE_MINIMUM, subject=subject, caller="progress-scope")
            except Exception:
                decide(None, "fallback:main")
                raise
            if in_scope < SCOPE_MINIMUM:
                decide(None, "rule")
                return None, "local-jev says it fits no office scope (%.2f, below %.1f); %s was %.2f" % (
                    in_scope, SCOPE_MINIMUM, label, confidence)
        except (OSError, RuntimeError, ValueError, KeyError, TypeError, subprocess.TimeoutExpired) as exc:
            return None, self.failed(exc)
        why = self.hold(text, subject=subject)
        decide(label if not why else None, "model" if not why else "fallback:main" if self.down else "rule")
        if why:
            return None, "%s; %s was %.2f" % (why, label, confidence)
        return self.offices[label].home, None


def start_home_for(row, home, offices, team="PC", jev=None):
    """(home, unrouted reason) for a start request: the office whose dispatch list holds the row's project.

    A Linear-only row's project is a Linear project, not a repository, so it counts as no project. A row with no
    project is placed by scope_route, whose team Linear id rung sends team work to PropertyCompass2. One that fits no single office stays with `home` and is
    reported as unrouted, but only when offices are configured to route to at all.
    A named project that no office dispatches stays with `home`, as it always has.
    """
    owner = next((o.home for o in offices if o.role and o.role == row.get("owner_office")), None)
    if owner:
        return owner, None
    project = "" if row.get("linear_only") else (row.get("project") or "").rsplit("/", 1)[-1].lower()
    if project:
        return next((o.home for o in offices if project in o.projects), home), None
    if row.get("requires_firstmate") or not offices:
        return home, None
    office_home, why = scope_route(row, offices, team, jev)
    return office_home or home, why


DECLINE_DAYS = 14
EVIDENCE_MARK = "not a quotation from Lee:\n"


def item_digest(row):
    """(item key, evidence digest) of a start request or of the evidence JSON a delivered note carries."""
    key = row.get("linear_id") or row.get("id") or row.get("kind")
    evidence = json.dumps([row.get("evidence"), sorted(row.get("linear_ids") or []), row.get("link") or ""],
                          sort_keys=True, ensure_ascii=False)
    return key, hashlib.sha256(evidence.encode("utf-8")).hexdigest()


def declined_items(home, now):
    """{item key: [(evidence digest, decline date), ...]} of notes this home declined less than DECLINE_DAYS ago.

    Every unexpired decline of an item counts: other officers also decline notes for the same item, with evidence of
    another shape, and a later note must not hide an earlier one.

    The newest of a note's `fm-inbox.sh reply` and its request's last `fm-office.sh outcome` decides: a reply whose body
    starts with `declined:` or a `declined` outcome is a decline, any other is not, and the days run from that record.
    A remote start-home (host:/path) is read over ssh with this program's `declines` action, as load_home reads
    its backlog; an unreadable one reports no declines, so its requests are still sent.
    """
    if REMOTE_HOME.fullmatch(home):
        try:
            return json.loads(run_remote(home, "declines", "--now", str(now)))
        except (RuntimeError, ValueError, OSError, subprocess.SubprocessError):
            return {}
    return scan_declines(home, now)


def epoch(text):
    try:
        return calendar.timegm(time.strptime(text, "%Y-%m-%dT%H:%M:%SZ"))
    except (TypeError, ValueError):
        return None


def scan_declines(home, now):
    """Notes whose newest record, the reply or the last outcome of its request, is a decline; see declined_items."""
    inbox = os.path.join(home, "state", "inbox")
    handled = os.path.join(inbox, "handled")
    requests = os.path.join(inbox, ".requests")
    request_of = {}
    for rid in sorted(os.listdir(requests)) if os.path.isdir(requests) else []:
        note = request_note(inbox, rid)
        if note:
            request_of.setdefault(note, rid)
    declined = {}
    for name in sorted(os.listdir(handled)) if os.path.isdir(handled) else []:
        if not name.endswith(".note"):
            continue
        try:
            row = json.loads(read(os.path.join(handled, name)).split(EVIDENCE_MARK, 1)[1])
        except (OSError, IndexError, ValueError):
            continue
        if not isinstance(row, dict):
            continue
        verdict = None  # (epoch, is a decline, date) of the newest record
        try:
            head, text = read(os.path.join(inbox, ".replies", name[:-5])).split("\n--\n", 1)
            at = re.search(r"^at=(\S+)$", head, re.M).group(1)
            verdict = (calendar.timegm(time.strptime(at, "%Y-%m-%dT%H:%M:%SZ")), text.lstrip().startswith("declined:"), at[:10])
        except (OSError, AttributeError, IndexError, ValueError):
            pass
        rid = request_of.get(name[:-5])
        at, outcome = latest_outcome(inbox, rid) if rid else ("", "")
        recorded = epoch(at)
        if recorded is not None and outcome.split(" ", 1)[0] in ("started", "deferred", "declined") \
                and (verdict is None or recorded >= verdict[0]):
            verdict = (recorded, outcome.startswith("declined "), at[:10])
        if verdict and verdict[1] and now - verdict[0] < DECLINE_DAYS * 86400:
            key, digest = item_digest(row)
            declined.setdefault(key, []).append((digest, verdict[2]))
    return declined


UNANSWERED_SECS = 6 * 3600
OUTCOME_ID = re.compile(r"[A-Za-z0-9._:-]{1,128}")
NOTE_ID = re.compile(r"[A-Za-z0-9._-]{1,128}")


def request_note(inbox, rid):
    """The note id fm-inbox.sh delivered request rid as, or "" when rid or its record is not valid."""
    if not OUTCOME_ID.fullmatch(rid) or rid.startswith("."):
        return ""
    note = read(os.path.join(inbox, ".requests", rid)).split("\n")[0].strip()
    return note if NOTE_ID.fullmatch(note) and ".." not in note else ""


def latest_outcome(inbox, rid):
    """(time text or "", outcome) of the last line of state/inbox/.outcomes/<rid> as fm-office.sh outcome writes it, else ("", "")."""
    try:
        lines = [l for l in read(os.path.join(inbox, ".outcomes", rid)).splitlines() if l.strip()]
    except (OSError, ValueError):
        return "", ""
    if not lines:
        return "", ""
    at = re.match(r"at=(\S+) ", lines[-1].strip())
    return (at.group(1) if at else ""), re.sub(r"^at=\S+ ", "", lines[-1].strip())


def scan_outcomes(home, rids):
    """{request id: {"delivered": epoch of its note, "outcome": latest outcome, "" when none}} for the requests this home was delivered.

    The outcome is the last line of state/inbox/.outcomes/<request id> without its time (fm-office.sh outcome writes it), else
    "declined <why>" from a `declined:` reply to the note. A request this home has no note for is left out.
    """
    inbox = os.path.join(home, "state", "inbox")
    found = {}
    for rid in rids:
        note = request_note(inbox, rid)
        if not note:
            continue
        text = read(os.path.join(inbox, note + ".note")) or read(os.path.join(inbox, "handled", note + ".note"))
        at = re.search(r"^at=(\S+)$", text, re.M)
        try:
            delivered = calendar.timegm(time.strptime(at.group(1), "%Y-%m-%dT%H:%M:%SZ"))
        except (AttributeError, ValueError):
            continue
        outcome = latest_outcome(inbox, rid)[1]
        if not outcome:
            reply = read(os.path.join(inbox, ".replies", note)).split("\n--\n", 1)[-1].strip()
            if reply.startswith("declined:"):
                outcome = "declined " + reply[len("declined:"):].strip()
        found[rid] = {"delivered": delivered, "outcome": outcome}
    return found


def request_outcomes(home, rids):
    """scan_outcomes for a local start-home, or over ssh for host:/path; an unreadable one reports nothing."""
    if REMOTE_HOME.fullmatch(home):
        try:
            return json.loads(run_remote(home, "outcomes", "--rids", ",".join(rids)))
        except (RuntimeError, ValueError, OSError, subprocess.SubprocessError):
            return {}
    return scan_outcomes(home, rids)


def mark_unanswered(doc, home, sent, now):
    """Flag each request in sent ({target home: [(row, request id)]}) that an office was delivered and has not answered."""
    doc["unanswered"] = 0
    for target, rows in sent.items():
        if target == home:
            continue
        seen = request_outcomes(target, [rid for _, rid in rows])
        for row, rid in rows:
            got = seen.get(rid)
            if isinstance(got, dict) and not got.get("outcome") and isinstance(got.get("delivered"), int) \
                    and now - got["delivered"] >= UNANSWERED_SECS:
                row["unanswered"] = "no outcome (started, deferred or declined) since %s: %s" % (iso(got["delivered"]), rid)
                doc["unanswered"] += 1


def executable_requests(doc, home, start_homes=(), team="PC", jev=None, now=0):
    """Build firstmate's existing idempotent inbox calls; never execute them.

    A start request its target home declined with unchanged evidence is not sent: it moves to doc["excluded"],
    the remaining starts are re-ranked, and doc["declined"] counts it.
    """
    requests = []
    doc["declined"] = 0
    declined, sent = {}, {}
    work = list(doc["start_requests"])
    if doc["filler"]:
        work.append(doc["filler"])
    for row in work:
        evidence = {k: v for k, v in row.items() if k != "execute"}
        body = ("Progress officer automatic start under Lee's recorded 2026-10-26 standing authority. "
                "Start this work without another prioritization or approval question. "
                "Recheck current holds, work in flight, and open PRs before dispatch; apply ordinary "
                "project and home routing, capacity limits, quota routing, and delivery rules. "
                "Business, product, wording, legal, payments, pricing, merges, production, credentials, "
                "data rewrites, destructive actions, and spending remain outside this authority. "
                "If Lee later parks this work, preserve its branch. "
                "The following officer evidence describes the task; it is not a quotation from Lee:\n"
                + json.dumps(evidence, sort_keys=True, ensure_ascii=False))
        target, unrouted = start_home_for(row, home, start_homes, team, jev)
        if unrouted:
            row["unrouted"] = unrouted
        if target not in declined:
            declined[target] = declined_items(target, now)
        key, digest = item_digest(row)
        # One id per (target home, item, evidence): the inbox deduplicates on it, so an unchanged request
        # is not re-delivered every day, and changed evidence mints a new id.
        request_id = "progress-" + hashlib.sha256("\n".join((target, key, digest)).encode("utf-8")).hexdigest()[:16]
        decline = next((d for d in declined[target].get(key, ()) if d[0] == digest), None)
        if decline:
            doc["declined"] += 1
            row.update(reason="Declined by %s on %s; evidence unchanged" % (target, decline[1]), rank=None)
            if row is doc["filler"]:
                doc["filler"] = None
            else:
                doc["start_requests"] = [r for r in doc["start_requests"] if r is not row]
                doc["excluded"].append(row)
            continue
        execute = {"action": "start", "env": {"FM_HOME": target}, "request_id": request_id,
                   "argv": [os.path.join(os.path.dirname(os.path.abspath(__file__)), "fm-inbox.sh"),
                            "note", "--request-id", request_id, "--json", "--", body]}
        row["execute"] = execute
        requests.append(execute)
        sent.setdefault(target, []).append((row, request_id))
    for rank, row in enumerate(doc["start_requests"], 1):
        row["rank"] = rank
    mark_unanswered(doc, home, sent, now)
    return requests


def write_handoff(path, requests):
    lines = ["#!/usr/bin/env bash", "# Firstmate executes this handoff; the officer only writes it.",
             "# It holds this home's requests; each start-home office's lane check delivers its own from the JSON.",
             "set -euo pipefail"]
    for request in requests:
        lines.append("FM_HOME=" + shlex.quote(request["env"]["FM_HOME"]) + " "
                     + " ".join(shlex.quote(arg) for arg in request["argv"]))
    with open(path + ".tmp", "w", encoding="utf-8") as fh:
        fh.write("\n".join(lines) + "\n")
    os.replace(path + ".tmp", path)


def plain(value, limit):
    return " ".join(str(value).split())[:limit]


def https_url(value):
    if not isinstance(value, str) or len(value) > 300 or any(c.isspace() for c in value):
        return None
    parsed = urllib.parse.urlsplit(value)
    return value if parsed.scheme == "https" and parsed.hostname and not parsed.username else None


def observed_time(value, fallback):
    try:
        if not isinstance(value, str) or not value.endswith("Z"):
            return fallback
        datetime.datetime.fromisoformat(value.replace("Z", "+00:00"))
        return value
    except ValueError:
        return fallback


def stable_key(row):
    value = row.get("linear_id") or row.get("id") or row.get("kind", "discovery")
    # Preserve normal task and Linear ids; qualify colliding home-local ids.
    return plain(value, 60) or "discovery"


def page_id(row):
    """Issue key plus a hash of the work item's own identity, so it never depends on siblings or mutable fields."""
    own = "\0".join(str(row.get(f, "")) for f in ("owner_home", "id"))
    return stable_key(row)[:46] + "-" + hashlib.sha256(own.encode()).hexdigest()[:12]


def page_state(doc, officer, previous, repos, log_url, reported):
    """Fleet-app v1 projection; detailed execution stays in <date>.json.

    reported holds the done page ids of the previous dated run, or None on a first run;
    outcomes already reported there and no longer on the page are not re-added."""
    now = doc["generated_at"]
    default_link = "https://github.com/" + repos.split(",")[0].strip()
    previous = previous if isinstance(previous, dict) and previous.get("officer") == officer else {}
    old_doing = {r["id"]: r for r in previous.get("doing", []) or [] if isinstance(r, dict) and isinstance(r.get("id"), str)}
    old_done = {r["id"]: r for r in previous.get("done", []) or [] if isinstance(r, dict) and isinstance(r.get("id"), str)}
    old_asking = {r["key"]: r for r in previous.get("asking", []) or [] if isinstance(r, dict) and isinstance(r.get("key"), str)}
    page = {"schema_version": 1, "officer": officer, "written_at": now,
            "stale_after_minutes": 2880, "doing": [], "done": [], "asking": []}
    used = {"doing": set(), "done": set(), "asking": set()}
    sources = {"security": "cve", "cve": "cve", "code-review": "review", "bug": "bug",
               "requested-feature": "feature", "requested-fleet": "fleet", "filler": "filler"}

    def prior(old, key, row):
        """The previous entry under this id, or under an id written before page_id existed."""
        legacy = stable_key(row)
        for k in (key, legacy, legacy + "-" + hashlib.sha256(row.get("owner_home", "").encode()).hexdigest()[:12]):
            if k in old:
                return old[k]
        return None

    def unique(group, row):
        base = key = page_id(row)
        n = 1
        while key in used[group]:
            n += 1
            key = "%s-%d" % (base, n)
        used[group].add(key)
        return key

    def instruction(row, question):
        key = unique("asking", row)
        return {"key": key, "kind": "instruction", "question": plain(question, 300),
                "waiting_on": "firstmate", "link": https_url(row.get("link")) or default_link,
                "asked_at": observed_time((prior(old_asking, key, row) or {}).get("asked_at"), now)}

    for row in doc["doing"][:30]:
        key = unique("doing", row)
        entry = {"id": key, "description": plain("Watching work: " + row["title"], 200),
                 "started_at": observed_time((prior(old_doing, key, row) or {}).get("started_at"), now)}
        if sources.get(row["authorising_class"]):
            entry["source"] = sources[row["authorising_class"]]
        link = https_url(row.get("link"))
        if link:
            entry["link"] = link
        elif row.get("project"):
            entry["project"] = plain(row["project"], 60)
        page["doing"].append(entry)
    for row in doc["done"]:
        key = unique("done", row)
        old = prior(old_done, key, row)
        if reported is not None and page_id(row) in reported and old is None:
            continue
        entry = {"id": key, "description": plain("Recorded work outcome: " + row["title"], 200),
                 "at": observed_time((old or {}).get("at"), now), "outcome": row.get("outcome", "ok"),
                 "detail": plain(row["reason"], 300)}
        if sources.get(row["authorising_class"]):
            entry["source"] = sources[row["authorising_class"]]
        if https_url(row.get("link")):
            entry["link"] = row["link"]
        page["done"].append(entry)
    page["done"].sort(key=lambda r: (r["at"], r["id"]), reverse=True)
    page["done"] = page["done"][:50]
    for row in doc["start_requests"]:
        page["asking"].append(instruction(row, "Start authorised work: " + row["title"]))
    if doc["filler"]:
        page["asking"].append(instruction(doc["filler"], "Start an extra " + doc["filler"]["kind"]))
    for row in doc["asks_for_lee"]:
        page["asking"].append(instruction(row, "Needs a Captain's Log card: " + row["title"] + "; " + row["reason"]))
    log_base = https_url(log_url)
    if log_base:
        log_base = log_base.removesuffix("/api/captains-log").rstrip("/") + "/captains-log"
        for row in doc["excluded"]:
            key = row.get("captains_log_key")
            if key and key not in used["asking"]:
                used["asking"].add(key)
                page["asking"].append({"key": key, "kind": "captains_log", "link": log_base + "#" + key})
    for n, problem in enumerate(doc["coverage"]):
        page["asking"].append(instruction({"id": "coverage-" + str(n)}, "Restore discovery coverage: " + problem))
    total_asks = len(page["asking"])
    page["asking"] = page["asking"][:30]
    page["summary"] = plain("Watching %d work items; %d outcomes recorded; %d requests waiting on firstmate or Lee; "
                            "%d items outside the start classes; %d coverage gaps. "
                            "Showing up to 30 current items, 50 outcomes, and 30 requests."
                            % (len(doc["doing"]), len(doc["done"]), total_asks, doc["unclassified"],
                               len(doc["coverage"])), 300)
    return page


def _lib():
    mod = sys.modules.get("fm_officer_linear")
    if mod is None:
        path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "fm-officer-linear.py")
        spec = importlib.util.spec_from_file_location("fm_officer_linear", path)
        mod = importlib.util.module_from_spec(spec)
        sys.modules["fm_officer_linear"] = mod
        spec.loader.exec_module(mod)
    return mod


def triage_pass(doc, facts, args):
    """Triages the officer-filed start candidates in place; returns the coverage gaps it names.

    Each gets its priority raised from its score (writes: linear), the owning office named, and the ranked list re-sorted.
    One that asks for a reserved class moves to asks_for_lee under the keyed needs-decision progress-holds-<date>.
    """
    lib = _lib()
    off = lib.Officer("progress", "Progress officer", "Progress officer", RUBRIC_FILE, ())
    rubric = lib.load_rubric(args.rubric, off)
    if not rubric.loaded:
        gaps = ["rubric %s unreadable, so no triage priority is written" % os.path.basename(args.rubric)]
    else:
        gaps = list(rubric.gaps)
    write = args.writes == "linear" and rubric.loaded and rubric.settings.get("triage", ["on"])[0] != "off"
    if args.writes == "linear" and rubric.loaded and not write:
        gaps.append("triage writes are off: the rubric turns triage off")
    path = os.path.join(args.out, lib.TRIAGE_FILE)
    try:
        seen = json.loads(read(path) or "{}")
    except ValueError:
        seen = {}
    lin = lib.Linear(args.max_linear_calls)
    paused = lib.paused_until(args.out, args.now)
    lin.rate_limited = bool(paused)
    if paused and write:
        write = False
        gaps.append(paused + ", so no triage priority was written")
    key = "progress-holds-" + args.date
    held = []
    for row in list(doc["start_requests"]):
        issue = facts.get(row["linear_id"] or "")
        if not issue:
            continue
        if not issue["full"]:
            gaps.append("%s not triaged: its description was not read in full" % row["linear_id"])
            reserved = lib.reserved_class({"title": row["title"], "summary": issue.get("description") or "", "location": "", "evidence": {}})
            if reserved:
                row.update(reason="Item not read in full asks for %s, a reserved class: held for Lee" % reserved, ask_key=key)
                held.append(row)
            continue
        try:
            record = lib.triage_issue(lin, row["linear_id"], issue, seen, write)
        except lib.LinearError as exc:
            write = False
            gaps.append("triage stopped at %s: %s" % (row["linear_id"], exc))
            if exc.code == "RATE_LIMITED":
                lib.pause_for_rate_limit(args.out, args.now)
            record = lib.triage_issue(lin, row["linear_id"], issue, seen, False)
        if not record:
            continue
        if record.get("error"):
            gaps.append("triage priority for %s not written: %s" % (row["linear_id"], record["error"]))
        fleet = row["linear_id"].startswith(lib.FLEET_TEAM + "-") or lib.is_fleet(row.get("project") or issue.get("project") or "")
        row.update(triage=record, owner_office=OWNER_OFFICES[fleet], priority=record["priority"])
        reserved = lib.reserved_class({"title": row["title"], "summary": issue.get("description") or "", "location": "", "evidence": {}})
        if reserved:
            row.update(reason="Officer-filed item asks for %s, a reserved class: held for Lee" % reserved, ask_key=key)
            held.append(row)
    if held:
        ids = {id(r) for r in held}
        doc["start_requests"] = [r for r in doc["start_requests"] if id(r) not in ids]
        doc["asks_for_lee"] += held
        for r in held:
            r["rank"] = None
    doc["start_requests"].sort(key=lambda r: (CLASS_ORDER[r["authorising_class"]], r["priority"] or 5, r["id"], r["owner_home"]))
    for rank, row in enumerate(doc["start_requests"], 1):
        row["rank"] = rank
    if write or seen:
        lib.write_json(path, seen)
    return gaps


def render_md(doc):
    lines = ["# Progress officer digest for " + doc["date"], "", "## Top of Mind", ""]
    lines += ["- " + line for line in doc["top_of_mind"]]
    if lines[-1] == "":
        lines.append("- None; see Coverage for any source failure.")
    lines.append("")
    for key, title in (("start_requests", "Ranked start requests"), ("doing", "Doing"),
                       ("done", "Done"), ("asks_for_lee", "Ask Lee"), ("excluded", "Excluded")):
        lines.extend(["## " + title, ""])
        for row in doc[key]:
            lines.append("- %s%s - %s (Linear: %s; home: %s; class: %s; source: %s): %s" % (
                str(row["rank"]) + ". " if row["rank"] is not None else "", row["id"], row["title"],
                row["linear_id"] or "none", row["owner_home"],
                row["authorising_class"] or "unclassified", row["tag_source"] or "none", row["reason"])
                + ("; unrouted, stays with this home: " + row["unrouted"] if row.get("unrouted") else "")
                + ("; triage: filed by %(filed_by)s, severity %(severity)s, found %(found)d, score %(score).1f, priority %(priority_was)d -> %(priority)d (%(action)s)" % row["triage"]
                   if row.get("triage") else "") + ("; owner office: " + row["owner_office"] if row.get("owner_office") else "")
                + ("; unanswered: " + row["unanswered"] if row.get("unanswered") else ""))
        if not doc[key]:
            lines.append("- None.")
        lines.append("")
    if doc["log_replies"]:
        lines.extend(["## Captain's Log replies, not started automatically: judge each", ""]
                     + ["- %(id)s: %(words)s" % r for r in doc["log_replies"]] + [""])
    if doc["filler"]:
        lines.extend(["## Filler proposal", "", "- " + doc["filler"]["kind"] + " (source: " + doc["filler"]["tag_source"] + "): "
                      + doc["filler"]["reason"], ""])
    held = [r for r in doc["asks_for_lee"] if r.get("ask_key")]
    if held:
        lines.extend(["## Needs decision", "", "- needs-decision [key=%s]: %d item(s) held for Lee, they match a reserved class: %s" % (
            held[0]["ask_key"], len(held), "; ".join("%s (%s)" % (r["id"], r["title"]) for r in held[:10])), ""])
    lines.extend(["## Unclassified", "", "- %d open items have no recorded start class and are not listed."
                  % doc["unclassified"], "", "## Declined", "", "- %d declined requests not re-sent" % doc["declined"], ""])
    lines.extend(["## Unanswered", "", "- %d start request(s) delivered with no outcome after %d hours; they stay ranked above, re-raise each"
                  % (doc.get("unanswered", 0), UNANSWERED_SECS // 3600), ""])
    lines.extend(["## Coverage", ""] + ["- " + p for p in doc["coverage"]])
    stats = doc["linear_coverage"]
    lines.append("- Linear: %(pages_fetched)d pages, %(items_seen)d items seen, %(requests)d requests, "
                 "%(team_items)d team items, %(unblocked_items)d unblocked items, "
                 "%(roots_visited)d requested roots visited, %(hierarchy_items)d hierarchy items, "
                 "%(rate_limit_retries)d rate-limit retries, "
                 "%(descriptions_truncated)d listed descriptions truncated, "
                 "%(unverified_starts)d start candidates unverified." % stats)
    if doc["log_replies_dropped"]:
        lines.append("- Captain's Log card replies dropped: %d" % doc["log_replies_dropped"])
    if not doc["coverage"]:
        lines.append("- All configured sources read.")
    return "\n".join(lines) + "\n"


def write(path, value):
    text = json.dumps(value, sort_keys=True, indent=2, ensure_ascii=False) + "\n"
    if read(path) == text:
        return
    with open(path + ".tmp", "w", encoding="utf-8") as fh:
        fh.write(text)
    os.replace(path + ".tmp", path)


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["run", "scan", "declines", "outcomes"])
    parser.add_argument("--home", action="append", default=[])
    parser.add_argument("--start-home", action="append", default=[], help="<home>=<project,project>[=<role>[=<mandate>]]: start requests for those projects, a role's source, or what local-jev labels for that office go to that office home")
    parser.add_argument("--out")
    parser.add_argument("--date")
    parser.add_argument("--team", default="PC", help="one Linear team key, or a comma-separated list such as PC,FLEET")
    parser.add_argument("--repos", default="")
    parser.add_argument("--requested", default="")
    parser.add_argument("--officer", default="progress")
    parser.add_argument("--captains-log", default="")
    parser.add_argument("--now", type=int, default=None)
    parser.add_argument("--rids", default="")
    parser.add_argument("--writes", choices=["none", "linear"], default="none")
    parser.add_argument("--max-linear-calls", type=int, default=450)
    parser.add_argument("--rubric", default=RUBRIC_FILE)
    args = parser.parse_args(argv)
    teams = list(dict.fromkeys(t.strip() for t in args.team.split(",") if t.strip()))
    if not teams or not all(re.fullmatch(r"[A-Z][A-Z0-9]*", t) for t in teams):
        parser.error("--team takes Linear team keys such as PC or PC,FLEET")
    args.team = teams[0]
    team_ids = re.compile(r"(?:%s)-\d+" % "|".join(map(re.escape, teams)))
    if args.action == "scan":
        print(json.dumps(scan_home(args.home[0]), sort_keys=True))
        return 0
    if args.action == "declines":
        print(json.dumps(scan_declines(args.home[0], args.now if args.now is not None else int(time.time())), sort_keys=True))
        return 0
    if args.action == "outcomes":
        print(json.dumps(scan_outcomes(args.home[0], [r for r in args.rids.split(",") if r]), sort_keys=True))
        return 0
    if not args.home or not args.out or not args.date:
        parser.error("run requires --home, --out, and --date")
    datetime.date.fromisoformat(args.date)
    started = time.monotonic()
    snapshots, prs, problems, blockers = [], [], [], []
    for home in args.home:
        try:
            snapshot = load_home(home)
            snapshots.append(snapshot)
            blockers.extend(snapshot["problems"])
        except (OSError, ValueError, RuntimeError, subprocess.TimeoutExpired):
            blockers.append("home records unavailable: " + home)
    top_url = (args.captains_log.removesuffix("/api/captains-log") + "/api/top-of-mind"
                                   if args.captains_log else "https://slartibartfast.tail299042.ts.net:8743/api/top-of-mind")
    top_of_mind = []
    try:
        top_of_mind = read_top_of_mind(top_url)
    except (OSError, ValueError, TypeError, http.client.HTTPException):
        problems.append("Top of Mind coverage-incomplete: fresh HTTPS fetch or payload validation failed")
    requested = set(filter(None, args.requested.split(",")))
    requested.update(i for ask in top_of_mind if ask.get("kind") != "statement" and not non_work(ask["words"], free_text=True)
                     and not ask_skip(ask["words"])[0]
                     for i in LINEAR_ID.findall(json.dumps(ask))
                     if team_ids.fullmatch(i))
    for snapshot in snapshots:
        for row in snapshot["rows"]:
            if row["tags"].get("requested-by", "").lower() == "lee":
                requested.update(i for i in row["linear_ids"]
                                 if team_ids.fullmatch(i))
    now = args.now if args.now is not None else int(time.time())
    discovery = LinearDiscovery(started, now)
    resume_path = os.path.join(args.out, "linear-resume-after.json")
    try:
        resume_after = int(json.loads(read(resume_path) or "{}").get("resume_after", 0))
    except (ValueError, TypeError, AttributeError):
        resume_after = 0
    if now < resume_after:
        discovery.stopped_reason = "Linear quota exhausted earlier; discovery skipped until " + iso(resume_after)
    rows, clear, scan = {}, set(), {}
    cursor_path = os.path.join(args.out, CURSOR_FILE)
    saved = None if discovery.stopped_reason else load_cursor(cursor_path, teams, now)
    try:
        rows, clear = linear_rows(teams, args.home[0], requested, discovery, problems, saved, scan)
    except (KeyError, TypeError, ValueError):
        problems.append("Linear discovery: malformed issue data")
    except RuntimeError as exc:
        problems.append("Linear discovery: " + str(exc))
    repo_gaps = {}
    repos = [r.strip() for r in args.repos.split(",") if r.strip()]
    try:
        prs, repo_gaps = open_prs(repos, discovery.deadline, {})
    except RuntimeError as exc:
        blockers.append("open PR discovery unavailable or incomplete (%s)" % (str(exc) or type(exc).__name__))
    if repo_gaps and len(repo_gaps) == len(repos):
        # No repo answered: there is no PR evidence at all, so every start waits.
        blockers.append("open PR discovery unavailable or incomplete (%s)" %
                        "; ".join("%s: %s" % gap for gap in sorted(repo_gaps.items())))
        repo_gaps = {}
    if rows and not discovery.stopped_reason:
        try:
            for identifier, names in merged_labels(teams, discovery.deadline).items():
                if identifier in rows:
                    rows[identifier]["labels"] = names
        except (RuntimeError, subprocess.TimeoutExpired) as exc:
            problems.append("Linear labels unavailable: " + (str(exc) or type(exc).__name__))
    elif rows:
        problems.append("Linear labels unavailable: " + discovery.stopped_reason)
    configured = set(filter(None, args.requested.split(",")))
    checked, unchecked = set(), {}
    while not blockers:
        trial = judge(copy.deepcopy(snapshots), copy.deepcopy(list(rows.values())), set(configured),
                      prs, [], args.team, unchecked, [], top_of_mind, repo_gaps, repos, teams)
        candidates = [i for row in trial["start_requests"] for i in row["linear_ids"] if i not in checked]
        if not candidates:
            break
        for identifier in candidates:
            if identifier not in checked:
                checked.add(identifier)
                failure = verify_start(identifier, rows, clear, args.home[0], discovery)
                if failure:
                    unchecked[identifier] = failure
    if discovery.resume_after:
        write(resume_path, {"resume_after": discovery.resume_after, "resume_after_utc": iso(discovery.resume_after)})
    discovery.stats["descriptions_truncated"] = sum(r["description_truncated"] for r in rows.values())
    discovery.stats["unverified_starts"] = len(unchecked)
    reconcile_merge_asks([r for snapshot in snapshots for r in snapshot["rows"]] + list(rows.values()),
                         problems, discovery.deadline, rows)
    # judge() strips the fields a digest does not carry from the rows it returns, which are these same dicts.
    facts = {i: dict({k: r.get(k) for k in ("description", "assignee", "priority", "project")},
                     full=i in discovery.viewed and not r["description_truncated"]) for i, r in rows.items()}
    doc = judge(snapshots, list(rows.values()), configured, prs, problems, args.team, unchecked, blockers, top_of_mind, repo_gaps, repos, teams)
    doc["linear_coverage"] = discovery.stats
    doc["date"] = args.date
    doc["generated_at"] = iso(now)
    args.now = now
    doc["coverage"] += triage_pass(doc, facts, args)
    doc["filler"] = filler_for(doc, args.date)
    start_homes = [parse_office(a) for a in args.start_home]
    requests = executable_requests(doc, args.home[0], start_homes, args.team, LocalJev(start_homes) if start_homes else None, now)
    write_handoff(os.path.join(args.out, args.date + ".start-requests.sh"),
                  [r for r in requests if r["env"]["FM_HOME"] == args.home[0]])
    reported = None
    runs = sorted(n for n in os.listdir(args.out) if re.fullmatch(r"\d{4}-\d{2}-\d{2}\.json", n))
    if runs:
        try:
            reported = {page_id(r) for r in json.loads(read(os.path.join(args.out, runs[-1])))["done"]}
        except (ValueError, KeyError, TypeError, AttributeError):
            reported = None
    write(os.path.join(args.out, args.date + ".json"), doc)
    page_path = os.path.join(args.out, "progress-state.json")
    try:
        previous = json.loads(read(page_path))
    except ValueError:
        previous = {}
    write(page_path, page_state(doc, args.officer, previous, args.repos, args.captains_log, reported))
    with open(os.path.join(args.out, args.date + ".md"), "w", encoding="utf-8") as fh:
        fh.write(render_md(doc))
    if scan.get("complete"):
        # Last, so a run that fails anywhere above leaves the cursor where the last good run put it.
        save_cursor(cursor_path, teams, scan, now)
    print("Linear coverage: scan %(scan)s, %(delta_items)d changed items, %(graphql_requests)d GraphQL requests." % discovery.scan_info)
    print("Linear coverage: %(pages_fetched)d pages, %(items_seen)d items seen, %(requests)d requests, "
          "%(team_items)d team items, %(unblocked_items)d unblocked items, "
          "%(roots_visited)d requested roots visited, %(hierarchy_items)d hierarchy items, "
          "%(rate_limit_retries)d rate-limit retries, "
          "%(descriptions_truncated)d listed descriptions truncated, "
          "%(unverified_starts)d start candidates unverified." % discovery.stats)
    for problem in doc["coverage"]:
        print("Coverage gap: " + problem)
    print("DIGEST %s %d %s.md" % (
        args.date, len(doc["start_requests"]) + len(doc["asks_for_lee"]) + len(doc["coverage"])
        + int(doc["filler"] is not None), args.date))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
