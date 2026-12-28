#!/usr/bin/env python3
"""fm-commitment.py - the standing-commitments register: its format, spec grammar, recorder and evaluator.

Run through bin/fm-commitment.sh (the contract's owner). The page-check officer imports this file
(bin/fm-officer-page-check.py) to evaluate every row, so the recorder and the officer share one grammar.
"""

import argparse
import datetime
import fcntl
import glob
import json
import os
import re
import subprocess
import sys
import tempfile
import urllib.parse
import urllib.request

REGISTER = os.path.join("data", "standing-commitments.json")
REPO_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
RULES_SEED = os.path.join("docs", "officers", "lee-rules.json")
RULE_KIND = "lee-rule"
ID_RE = re.compile(r"[a-z0-9][a-z0-9-]{0,63}")
HOME_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,63}")
MARK_RE = re.compile(r"\[commitment=([A-Za-z0-9][A-Za-z0-9-]*)\]")
MAX_TEXT = 1000
MAX_READ = 8 * 1024 * 1024
MAX_LINE = 4000
AT_RE = re.compile(r"\[at=(\d{9,11})\]")
ISO_RE = re.compile(r"^(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)(?:\.\d+)?(Z|[+-]\d\d:\d\d)?")
MAX_AGE_RE = re.compile(r"max-age=(\d+)h")
# regex=<re>[;max-count=<N>][;max-age=<N>h]: the regex is everything before the trailing options, so it may hold a `;`.
REGEX_OPTS_RE = re.compile(r"\Aregex=(?P<re>.+?)(?:;max-count=(?P<count>\d+))?(?:;max-age=(?P<age>\d+)h)?\Z", re.S)


def now_iso():
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def default_owner():
    home = os.environ.get("FM_HOME") or os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
    return os.path.basename(os.path.realpath(home))


# ---- specs -------------------------------------------------------------------------------------------------------

def parse_enforcement(spec):
    """(parsed, None) or (None, why). memory and none parse, and are always red when evaluated."""
    if spec in ("memory", "none"):
        return {"kind": spec}, None
    if spec.startswith("repo:"):
        path, sep, literal = spec[5:].partition("#contains=")
        if not path or os.path.isabs(path) or "\0" in path or ".." in path.split("/"):
            return None, "enforcement repo path must be relative to the firstmate checkout, with no .. part"
        if sep and not literal:
            return None, "enforcement #contains= needs a literal"
        return {"kind": "file", "path": os.path.join(REPO_ROOT, path), "contains": literal if sep else None}, None
    if not spec.startswith("file:"):
        return None, "enforcement must be file:<absolute path>[#contains=<literal>], repo:<relative path>[#contains=<literal>], memory or none"
    path, sep, literal = spec[5:].partition("#contains=")
    if path.startswith("~/"):
        path = os.path.join(os.path.expanduser("~"), path[2:])
    if not os.path.isabs(path) or "\0" in path:
        return None, "enforcement file path must be absolute"
    if sep and not literal:
        return None, "enforcement #contains= needs a literal"
    return {"kind": "file", "path": path, "contains": literal if sep else None}, None


def _opt_age(text):
    m = MAX_AGE_RE.fullmatch(text)
    return int(m.group(1)) if m and int(m.group(1)) > 0 else None


def parse_verify(spec):
    """(parsed, None) or (None, why)."""
    if spec == "none":
        return {"kind": "none"}, None
    kind, _, rest = spec.partition(":")
    if kind == "file":
        path, _, opts = rest.partition(";")
        age = None
        if opts:
            age = _opt_age(opts)
            if age is None:
                return None, "verify file option must be max-age=<N>h with N of at least 1"
        if not os.path.isabs(path) or "\0" in path:
            return None, "verify file path must be absolute"
        return {"kind": "file", "path": path, "age": age}, None
    if kind in ("log", "status"):
        target, _, opts = rest.partition(";")
        m = REGEX_OPTS_RE.match(opts)
        if not m:
            return None, "verify %s needs ;regex=<re> then optional ;max-count=<N> and ;max-age=<N>h" % kind
        if m.group("age") is not None and int(m.group("age")) < 1:
            return None, "verify max-age must be at least 1 hour"
        if kind == "status" and m.group("count") is not None:
            return None, "verify status has no max-count"
        if re.search(r";max-(?:count|age)=", m.group("re")):
            return None, "verify %s has a malformed or misplaced option (use ;max-count=<N> then ;max-age=<N>h after the regex)" % kind
        try:
            pattern = re.compile(m.group("re"))
        except re.error as exc:
            return None, "verify regex does not compile: %s" % exc
        parsed = {"kind": kind, "regex": pattern, "count": None if m.group("count") is None else int(m.group("count")),
                  "age": None if m.group("age") is None else int(m.group("age"))}
        if kind == "log":
            if not os.path.isabs(target) or "\0" in target:
                return None, "verify log path must be absolute"
            parsed["path"] = target
        else:
            if not HOME_RE.fullmatch(target):
                return None, "verify status needs a home id"
            parsed["home"] = target
        return parsed, None
    return None, "verify must be file:..., log:..., status:... or none"


# ---- evaluation (read-only) --------------------------------------------------------------------------------------

def check_enforcement(parsed):
    """(ok, reason)."""
    kind = parsed["kind"]
    if kind == "memory":
        return False, "enforcement is a memory note only, which is not enforcement"
    if kind == "none":
        return False, "no enforcement point is named"
    path = parsed["path"]
    if not os.path.isfile(path):
        return False, "enforcement file %s does not exist" % path
    if parsed["contains"] is not None:
        try:
            with open(path, encoding="utf-8", errors="replace") as fh:
                body = fh.read(MAX_READ)
        except OSError as exc:
            return False, "enforcement file %s is unreadable: %s" % (path, exc.strerror)
        if parsed["contains"] not in body:
            return False, "enforcement file %s lacks the required text, so the check is not wired in" % path
    return True, "enforcement point present"


def line_epoch(line):
    m = AT_RE.search(line)
    if m:
        return int(m.group(1))
    m = ISO_RE.match(line)
    if not m:
        return None
    try:
        dt = datetime.datetime.fromisoformat(m.group(1) + ("+00:00" if m.group(2) in (None, "Z") else m.group(2)))
    except ValueError:
        return None
    return int(dt.timestamp())


def read_lines(path):
    """Lines of the last MAX_READ bytes of a file, each cut to MAX_LINE; None when unreadable."""
    try:
        with open(path, "rb") as fh:
            fh.seek(0, os.SEEK_END)
            size = fh.tell()
            fh.seek(max(0, size - MAX_READ))
            data = fh.read()
    except OSError:
        return None
    return [l[:MAX_LINE] for l in data.decode("utf-8", "replace").splitlines()]


def _hours(seconds):
    return "%.1f" % (seconds / 3600.0)


def _matches(parsed, lines):
    return [l for l in lines if parsed["regex"].search(l)]


def _fresh_match(parsed, path, lines, now):
    """(ok, reason) for a regex needing one recent matching line. A match with a stamp is judged by its newest stamp;
    with no stamped match, the file's own age stands in."""
    hits = _matches(parsed, lines)
    if not hits:
        return False, "no line in %s matches /%s/" % (path, parsed["regex"].pattern)
    if parsed["age"] is None:
        return True, "%d matching line(s) in %s" % (len(hits), path)
    stamps = [t for t in (line_epoch(l) for l in hits) if t is not None]
    if stamps:
        age = now - max(stamps)
        what = "newest match"
    else:
        try:
            age = now - os.stat(path).st_mtime
        except OSError:
            return False, "%s vanished" % path
        what = "file (matches carry no stamp)"
    if age > parsed["age"] * 3600:
        return False, "%s in %s is %sh old; the limit is %dh" % (what, path, _hours(age), parsed["age"])
    return True, "%s in %s is %sh old" % (what, path, _hours(age))


def check_verify(parsed, now, homes):
    """(ok, reason). homes maps a home id to the directory holding its state/*.status logs."""
    kind = parsed["kind"]
    if kind == "none":
        return False, "no verification is named"
    if kind == "file":
        found = [p for p in glob.glob(parsed["path"]) if os.path.isfile(p)]
        if not found:
            return False, "no file matches %s" % parsed["path"]
        if parsed["age"] is None:
            return True, "%d file(s) match %s" % (len(found), parsed["path"])
        newest = max(os.stat(p).st_mtime for p in found)
        if now - newest > parsed["age"] * 3600:
            return False, "newest file matching %s is %sh old; the limit is %dh" % (parsed["path"], _hours(now - newest), parsed["age"])
        return True, "newest file matching %s is %sh old" % (parsed["path"], _hours(now - newest))
    if kind == "status":
        root = homes.get(parsed["home"])
        if root is None:
            return False, "home %s is not read by this officer" % parsed["home"]
        state = os.path.join(root, "state")
        try:
            names = sorted(n for n in os.listdir(state) if n.endswith(".status") and not n.startswith("."))
        except OSError:
            return False, "home %s has no readable state directory" % parsed["home"]
        lines = []
        for name in names:
            lines += read_lines(os.path.join(state, name)) or []
        return _fresh_match(parsed, "home %s status logs" % parsed["home"], lines, now)
    paths = sorted(p for p in glob.glob(parsed["path"]) if os.path.isfile(p))
    if parsed["count"] is not None:
        if parsed["age"] is not None:
            paths = [p for p in paths if now - os.stat(p).st_mtime <= parsed["age"] * 3600]
        if not paths:
            return False, "no log matches %s%s" % (parsed["path"], " within %dh" % parsed["age"] if parsed["age"] else "")
        for p in paths:
            lines = read_lines(p)
            if lines is None:
                return False, "log %s is unreadable" % p
            n = len(_matches(parsed, lines))
            if n > parsed["count"]:
                return False, "%s has %d line(s) matching /%s/; the limit is %d" % (p, n, parsed["regex"].pattern, parsed["count"])
        return True, "%d log(s) matching %s, none over %d matching line(s)" % (len(paths), parsed["path"], parsed["count"])
    if not paths:
        return False, "no log matches %s" % parsed["path"]
    reasons = []
    for p in paths:
        lines = read_lines(p)
        if lines is None:
            reasons.append("log %s is unreadable" % p)
            continue
        ok, why = _fresh_match(parsed, p, lines, now)
        if ok:
            return True, why
        reasons.append(why)
    return False, reasons[0] if len(reasons) == 1 else "%d logs match %s and none proves it (%s)" % (len(reasons), parsed["path"], reasons[0])


def evaluate(row, now, homes):
    """(green, reasons): reasons names each failed part, enforcement first, or the passing proof when green."""
    enforcement, why = parse_enforcement(str(row.get("enforcement")))
    verify, vwhy = parse_verify(str(row.get("verify")))
    bad = []
    e_ok, e_why = (False, "enforcement spec is malformed: %s" % why) if enforcement is None else check_enforcement(enforcement)
    v_ok, v_why = (False, "verify spec is malformed: %s" % vwhy) if verify is None else check_verify(verify, now, homes)
    if not e_ok:
        bad.append("enforcement: " + e_why)
    if not v_ok:
        bad.append("verification: " + v_why)
    return (not bad), bad or ["enforcement: %s; verification: %s" % (e_why, v_why)]


# ---- Lee rules: typed outcome checks, tested refusals and the rating ---------------------------------------------

TEST_REF_RE = re.compile(r"(tests/[A-Za-z0-9_./-]+\.test\.(?:sh|py))::([A-Za-z_][A-Za-z0-9_]*)\Z")
REPO_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*/[A-Za-z0-9._-]+\Z")
TEAM_RE = re.compile(r"[A-Z][A-Z0-9]{1,9}\Z")
DATE_TOKEN_RE = re.compile(r"\{-(\d{1,3})d\}")
GIT_READS = ("rev-list", "log", "ls-files", "for-each-ref")
CHECK_KEYS = {"gh": {"repo", "q"}, "linear": {"team", "filter"}, "git": {"args"}, "backlog": {"home", "regex"},
              "stack": {"repo", "team", "window_hours", "line_merged_files"}, "file": {"path", "regex", "max_age"}}
FILE_CHECK_READ = 1024 * 1024
LINEAR_URL = "https://api.linear.app/graphql"
LINEAR_QUERY = ("query($filter: IssueFilter){ organization { urlKey } "
                "issues(filter: $filter, first: 250){ nodes { identifier } pageInfo { hasNextPage } } }")
COLOURS = ("green", "amber", "red")


def check_timeout():
    try:
        return max(1.0, float(os.environ.get("FM_COMMITMENT_TIMEOUT", 20)))
    except ValueError:
        return 20.0


def parse_check(spec):
    """(parsed, None) or (None, why): one outcome check, a typed read-only read of GitHub, Linear, git, a home's backlog or an
    absolute-path file (kind file: path, regex, max_age seconds) with a bound on the count it returns."""
    if not isinstance(spec, dict):
        return None, "a check must be an object"
    cid, kind = spec.get("id"), spec.get("kind")
    if not isinstance(cid, str) or not ID_RE.fullmatch(cid):
        return None, "a check needs an id slug"
    if kind not in CHECK_KEYS:
        return None, "check %s: kind must be gh, linear, git, backlog, stack or file" % cid
    extra = set(spec) - CHECK_KEYS[kind] - {"id", "kind", "max", "min", "label"}
    if extra:
        return None, "check %s: unknown field(s) %s" % (cid, ", ".join(sorted(extra)))
    bounds = {}
    for name in ("max", "min"):
        if name in spec:
            if isinstance(spec[name], bool) or not isinstance(spec[name], int) or spec[name] < 0:
                return None, "check %s: %s must be a whole number of at least 0" % (cid, name)
            bounds[name] = spec[name]
    if not bounds:
        return None, "check %s needs a max or a min bound, so a count has a verdict" % cid
    if "max" in bounds and "min" in bounds and bounds["min"] > bounds["max"]:
        return None, "check %s: min is above max" % cid
    label = spec.get("label")
    if label is not None and (not isinstance(label, str) or not label.strip() or "\n" in label or len(label) > MAX_TEXT):
        return None, "check %s: label must be one line" % cid
    parsed = {"id": cid, "kind": kind, "label": label, **bounds}
    if kind == "gh":
        q = spec.get("q")
        if not isinstance(spec.get("repo"), str) or not REPO_RE.fullmatch(spec["repo"]):
            return None, "check %s: repo must be owner/name" % cid
        if not isinstance(q, str) or not q.strip() or "\n" in q or len(q) > 500:
            return None, "check %s: q must be one search query of at most 500 characters" % cid
        parsed.update(repo=spec["repo"], q=q)
    elif kind == "linear":
        flt = spec.get("filter", {})
        if not isinstance(spec.get("team"), str) or not TEAM_RE.fullmatch(spec["team"]):
            return None, "check %s: team must be a Linear team key such as FLEET" % cid
        if not isinstance(flt, dict) or "team" in flt:
            return None, "check %s: filter must be an object without a team (the team field names it)" % cid
        parsed.update(team=spec["team"], filter=flt)
    elif kind == "stack":
        window = spec.get("window_hours", 48)
        if not isinstance(spec.get("repo"), str) or not REPO_RE.fullmatch(spec["repo"]):
            return None, "check %s: repo must be owner/name" % cid
        if not isinstance(spec.get("team"), str) or not TEAM_RE.fullmatch(spec["team"]):
            return None, "check %s: team must be the Linear team key the repository's PRs cite, such as PC" % cid
        if isinstance(window, bool) or not isinstance(window, int) or not 1 <= window <= 720:
            return None, "check %s: window_hours must be a whole number from 1 to 720" % cid
        merged = spec.get("line_merged_files", [])
        if (not isinstance(merged, list) or ("line_merged_files" in spec and not merged) or len(set(map(str, merged))) != len(merged)
                or not all(isinstance(f, str) and f and not f.startswith("/") and not f.endswith("/") and "\0" not in f for f in merged)):
            return None, "check %s: line_merged_files must be a non-empty list of distinct file names or repository paths" % cid
        parsed.update(repo=spec["repo"], team=spec["team"], window=window, line_merged_files=merged)
    elif kind == "git":
        args = spec.get("args")
        if not isinstance(args, list) or not args or not all(isinstance(a, str) and a and "\0" not in a for a in args):
            return None, "check %s: args must be a list of git arguments" % cid
        if args[0] not in GIT_READS or any(a.startswith("--output") for a in args):
            return None, "check %s: git args must start with one of %s and write nothing" % (cid, ", ".join(GIT_READS))
        parsed["args"] = args
    elif kind == "file":
        path, age = spec.get("path"), spec.get("max_age")
        if (not isinstance(path, str) or not path.startswith("/") or "\n" in path or "\r" in path or "\0" in path
                or len(path) > MAX_TEXT):
            return None, "check %s: path must be one absolute file path" % cid
        if not isinstance(spec.get("regex"), str) or not spec["regex"]:
            return None, "check %s: regex must be a non-empty pattern" % cid
        try:
            pattern = re.compile(spec["regex"])
        except re.error:
            return None, "check %s: regex does not compile" % cid
        if isinstance(age, bool) or not isinstance(age, int) or not 60 <= age <= 2592000:
            return None, "check %s: max_age must be a whole number of seconds from 60 to 2592000" % cid
        parsed.update(path=path, regex=pattern, regex_text=spec["regex"], max_age=age)
    else:
        if not isinstance(spec.get("home"), str) or not HOME_RE.fullmatch(spec["home"]):
            return None, "check %s: home must be a home id" % cid
        if not isinstance(spec.get("regex"), str) or not spec["regex"]:
            return None, "check %s: regex must be a non-empty pattern" % cid
        try:
            pattern = re.compile(spec["regex"])
        except re.error:
            return None, "check %s: regex does not compile" % cid
        parsed.update(home=spec["home"], regex=pattern, regex_text=spec["regex"])
    return parsed, None


def _hint(raw):
    """The first stderr line, token-like strings removed, so a result can say why a read failed without a credential."""
    line = ((raw or b"").decode("utf-8", "replace").strip().splitlines() or [""])[0]
    line = re.sub(r"(?i)(authorization|token|bearer|password|secret|key)\S*[:= ]+\S+", r"\1 [redacted]", line)
    return re.sub(r"\b[A-Za-z0-9_\-]{32,}\b|\b(?:gh[pousr]_|github_pat_)\w+", "[redacted]", line)[:120]


def _expand_dates(text, now):
    return DATE_TOKEN_RE.sub(lambda m: time_ymd(now - int(m.group(1)) * 86400), text)


def time_ymd(epoch):
    return datetime.datetime.fromtimestamp(epoch, datetime.timezone.utc).strftime("%Y-%m-%d")


def query_link(parsed, now):
    """(query, link) a gh or stack check reads, built from its declared fields alone; None for the other kinds."""
    if parsed["kind"] == "gh":
        q = _expand_dates(parsed["q"], now)
        side = "pulls" if "is:pr" in "repo:%s %s" % (parsed["repo"], q) else "issues"
        return ("gh-axi api GET /search/issues?q=repo:%s %s" % (parsed["repo"], q),
                "https://github.com/%s/%s?q=%s" % (parsed["repo"], side, urllib.parse.quote(q, safe="")))
    if parsed["kind"] == "stack":
        return (("gh-axi api GET /repos/%s/pulls?state=open (--paginate) and ?state=closed (updated inside the window), then Linear "
                 "parent and blocks relations of the %s items they cite%s" % (parsed["repo"], parsed["team"],
                     "; for a group sharing a parent, the comments of its open PRs (independence notes)" + (
                     "; for a group, the changed files of its open PRs (line-merged files)" if parsed.get("line_merged_files") else ""))),
                "https://github.com/%s/pulls?q=%s" % (parsed["repo"], urllib.parse.quote("is:pr is:open", safe="")))
    return None


def _read_gh(parsed, now):
    """(count, query, link); raises ReadFailed."""
    full = "repo:%s %s" % (parsed["repo"], _expand_dates(parsed["q"], now))
    path = "/search/issues?q=%s&per_page=1" % urllib.parse.quote(full, safe="")
    query, link = query_link(parsed, now)
    try:
        proc = subprocess.run(["gh-axi", "api", "GET", path, "--jq", ".total_count"], stdin=subprocess.DEVNULL,
                              capture_output=True, timeout=check_timeout(), check=False)
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise ReadFailed("gh-axi could not be run (%s)" % type(exc).__name__, query, link) from None
    out = proc.stdout.decode("utf-8", "replace").strip()
    if proc.returncode or not re.fullmatch(r"\d+", out):
        raise ReadFailed("GitHub read failed (exit %d)%s" % (proc.returncode, ": " + _hint(proc.stderr) if proc.stderr.strip() else
                                                           ": unexpected output" if not proc.returncode else ""), query, link)
    return int(out), query, link


def _linear_post(gql, variables, query, link):
    """The decoded GraphQL answer; raises ReadFailed. The credential comes from linear-token and is never printed."""
    timeout = check_timeout()
    try:
        token = subprocess.run(["linear-token", "header", "--print-to-pipe"], stdin=subprocess.DEVNULL, capture_output=True,
                               timeout=timeout, check=False)
    except (OSError, subprocess.TimeoutExpired):
        raise ReadFailed("linear-token could not be run", query, link) from None
    header = token.stdout.decode("utf-8", "replace").strip()
    if token.returncode or not header:
        raise ReadFailed("linear-token gave no credential (exit %d)" % token.returncode, query, link)
    url = os.environ.get("FM_COMMITMENT_LINEAR_URL") if os.environ.get("FM_TEST_SEAM") == "1" else None
    request = urllib.request.Request(url or LINEAR_URL, data=json.dumps({"query": gql, "variables": variables}).encode(),
                                     headers={"Authorization": header, "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            return json.load(response)
    except Exception:  # never echo the exception: a header error can quote the Authorization value
        raise ReadFailed("Linear GraphQL read failed", query, link) from None


def _read_linear(parsed, now):
    """(count, query, link, more); raises ReadFailed."""
    flt = dict(parsed["filter"], team={"key": {"eq": parsed["team"]}})
    query = "Linear issues(filter=%s, first=250)" % json.dumps(flt, sort_keys=True)
    link = "https://linear.app/team/%s/all" % parsed["team"]
    doc = _linear_post(LINEAR_QUERY, {"filter": flt}, query, link)
    data = doc.get("data") if isinstance(doc, dict) else None
    issues = data.get("issues") if isinstance(data, dict) else None
    if (isinstance(doc, dict) and doc.get("errors")) or not isinstance(issues, dict) or not isinstance(issues.get("nodes"), list):
        raise ReadFailed("Linear GraphQL answered an error or an unexpected shape", query, link)
    key = ((data.get("organization") or {}).get("urlKey"))
    if isinstance(key, str) and re.fullmatch(r"[A-Za-z0-9._-]+", key):
        link = "https://linear.app/%s/team/%s/all" % (key, parsed["team"])
    return len(issues["nodes"]), query, link, bool((issues.get("pageInfo") or {}).get("hasNextPage"))


STACK_PAGES = 5
STACK_CHUNK = 20
STACK_ISSUE_FIELDS = ("identifier parent { identifier } relations { nodes { type relatedIssue { identifier } } } "
                      "inverseRelations { nodes { type issue { identifier } } }")


def _stack_issue_ids(pr, team):
    """The Linear identifiers a PR cites: its title, else its branch, else the first one in its body."""
    pattern = re.compile(r"\b%s-\d+\b" % re.escape(team), re.I)
    for text in (pr.get("t"), pr.get("h")):
        found = sorted({m.upper() for m in pattern.findall(text or "")})
        if found:
            return found
    m = pattern.search(pr.get("body") or "")
    return [m.group(0).upper()] if m else []


STACK_PR_JQ = ('.[] | {n: .number, h: .head.ref, b: .base.ref, t: .title, u: .updated_at, c: .closed_at, '
               's: .head.sha, body: ((.body // "")[0:300]), '
               'notes: [(.body // "") | split("\\n")[] | select(startswith("pc-independence-note:"))]} | tojson')


FILES_JQ = '.[] | [.filename, (.previous_filename // empty)] | tojson'

COMMENT_NOTE_JQ = '.[] | (.body // "") | split("\\n")[] | select(startswith("pc-independence-note:")) | tojson'


def _read_pr_lines(args, timeout, query, link, jq=STACK_PR_JQ):
    """The lines one gh-axi read prints; raises ReadFailed."""
    try:
        proc = subprocess.run(["gh-axi", "api", "GET"] + args + ["--full", "--jq", jq],
                              stdin=subprocess.DEVNULL, capture_output=True, timeout=timeout, check=False)
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise ReadFailed("gh-axi could not be run (%s)" % type(exc).__name__, query, link) from None
    if proc.returncode:
        raise ReadFailed("GitHub read failed (exit %d)%s" % (proc.returncode, ": " + _hint(proc.stderr) if proc.stderr.strip() else ""), query, link)
    prs = []
    for line in proc.stdout.decode("utf-8", "replace").split("\n"):
        if not line.strip():
            continue
        if jq is FILES_JQ:
            try:
                names = json.loads(line)
            except ValueError:
                names = None
            if not isinstance(names, list) or not names or not all(isinstance(n, str) for n in names):
                raise ReadFailed("GitHub answered a file line this check cannot read", query, link)
            prs.append(names)
            continue
        if jq is COMMENT_NOTE_JQ:
            try:
                text = json.loads(line)
            except ValueError:
                raise ReadFailed("GitHub answered a comment line this check cannot read", query, link) from None
            prs.append(text if isinstance(text, str) else "")
            continue
        try:
            pr = json.loads(line, strict=False)
            updated = datetime.datetime.fromisoformat(pr["u"].replace("Z", "+00:00")).timestamp()
            closed = datetime.datetime.fromisoformat(pr["c"].replace("Z", "+00:00")).timestamp() if pr.get("c") is not None else None
            ok = isinstance(pr["n"], int) and isinstance(pr["h"], str) and isinstance(pr["b"], str)
        except (ValueError, KeyError, TypeError, AttributeError):
            ok = False
        if not ok:
            raise ReadFailed("GitHub answered a pull request line this check cannot read", query, link)
        pr["updated"], pr["closed"] = updated, closed
        prs.append(pr)
    return prs


def _read_stack_prs(parsed, now, query, link):
    """The open PRs and the PRs closed or merged inside the window, each marked open or not; raises ReadFailed."""
    prs = [dict(pr, open=True) for pr in _read_pr_lines(["/repos/%s/pulls?state=open&per_page=100" % parsed["repo"], "--paginate"],
                                                        check_timeout() * STACK_PAGES, query, link)]
    cutoff = now - parsed["window"] * 3600
    for page in range(1, STACK_PAGES + 1):
        lines = _read_pr_lines(["/repos/%s/pulls?state=closed&sort=updated&direction=desc&per_page=100&page=%d" % (parsed["repo"], page)],
                               check_timeout(), query, link)
        prs.extend(dict(pr, open=False) for pr in lines if pr["closed"] is not None and pr["closed"] >= cutoff)
        if len(lines) < 100 or any(pr["updated"] < cutoff for pr in lines):
            return prs
    raise ReadFailed("more than %d pull requests closed inside the window" % (STACK_PAGES * 100), query, link)


def _read_stack_relations(ids, team, query, link):
    """{identifier: {"parent": id or None, "blocks": set of ids it blocks}} for the cited issues; raises ReadFailed.
    An identifier Linear does not know is simply absent from the answer, so a PR that cites a mistyped item is unrelated."""
    relations, numbers = {}, sorted({int(i.rsplit("-", 1)[1]) for i in ids})
    gql = ("query($filter: IssueFilter, $first: Int){ issues(filter: $filter, first: $first){ nodes { %s } } }" % STACK_ISSUE_FIELDS)
    for start in range(0, len(numbers), STACK_CHUNK):
        chunk = numbers[start:start + STACK_CHUNK]
        doc = _linear_post(gql, {"filter": {"team": {"key": {"eq": team}}, "number": {"in": chunk}}, "first": len(chunk)}, query, link)
        data = doc.get("data") if isinstance(doc, dict) else None
        nodes = ((data or {}).get("issues") or {}).get("nodes") if isinstance(data, dict) else None
        if (isinstance(doc, dict) and doc.get("errors")) or not isinstance(nodes, list):
            raise ReadFailed("Linear GraphQL answered an error or an unexpected shape", query, link)
        for node in nodes:
            ident = node.get("identifier") if isinstance(node, dict) else None
            if not isinstance(ident, str):
                continue
            ident = ident.upper()
            entry = relations.setdefault(ident, {"parent": None, "blocks": set()})
            parent = node.get("parent")
            if isinstance(parent, dict) and isinstance(parent.get("identifier"), str):
                entry["parent"] = parent["identifier"].upper()
            for rel in ((node.get("relations") or {}).get("nodes") or []):
                other = (rel.get("relatedIssue") or {}).get("identifier") if isinstance(rel, dict) else None
                if isinstance(other, str) and rel.get("type") == "blocks":
                    entry["blocks"].add(other.upper())
            for rel in ((node.get("inverseRelations") or {}).get("nodes") or []):
                other = (rel.get("issue") or {}).get("identifier") if isinstance(rel, dict) else None
                if isinstance(other, str) and rel.get("type") == "blocks":
                    relations.setdefault(other.upper(), {"parent": None, "blocks": set()})["blocks"].add(ident)
    return relations


def _stack_groups(prs, cited, relations):
    """Groups (lists of PRs, two or more) that share a Linear parent or where one PR's issue blocks another's."""
    group = list(range(len(prs)))

    def find(i):
        while group[i] != i:
            group[i] = group[group[i]]
            i = group[i]
        return i

    for i, a in enumerate(prs):
        for j in range(i + 1, len(prs)):
            related = False
            for x in cited[a["n"]]:
                for y in cited[prs[j]["n"]]:
                    if x == y:
                        continue
                    rx, ry = relations.get(x), relations.get(y)
                    parent_x, parent_y = (rx or {}).get("parent"), (ry or {}).get("parent")
                    if parent_x and parent_x == parent_y:
                        related = True
                    if y in (rx or {}).get("blocks", ()) or x in (ry or {}).get("blocks", ()):
                        related = True
            if related:
                group[find(i)] = find(j)
    members = {}
    for i, pr in enumerate(prs):
        members.setdefault(find(i), []).append(pr)
    return [m for m in members.values() if len(m) > 1]


NOTE_RE = re.compile(r"\s*pc-independence-note:\s+other=(\d+)\s+head=([0-9a-f]{7,40})\s+other-head=([0-9a-f]{7,40})"
                     r"\s+merge-tree=(clean|conflict)\s*\Z", re.I)


def _note_verdict(pr, other, texts):
    """"clean", "conflict" or None: what the notes `pr` carries say about merging with `other`, counting only a note whose two
    SHAs are prefixes of both PRs' current heads. A conflict at the current heads beats any clean note."""
    seen = set()
    for text in texts:
        m = NOTE_RE.match(text)
        if m and int(m.group(1)) == other["n"] and (pr.get("s") or "").startswith(m.group(2).lower()) \
                and (other.get("s") or "").startswith(m.group(3).lower()):
            seen.add(m.group(4).lower())
    return "conflict" if "conflict" in seen else "clean" if "clean" in seen else None


PR_FILES_LIMIT = 3000  # GitHub lists at most this many files of a PR; a full list may be cut short, so it is unread


def _pr_files(parsed, pr, query, link):
    """The set of paths a PR changes (a rename counts both names); raises ReadFailed when the list may be cut short."""
    entries = _read_pr_lines(["/repos/%s/pulls/%d/files?per_page=100" % (parsed["repo"], pr["n"]), "--paginate"],
                             check_timeout() * STACK_PAGES, query, link, FILES_JQ)
    if len(entries) >= PR_FILES_LIMIT:
        raise ReadFailed("pull request %d lists %d files, the most GitHub returns" % (pr["n"], PR_FILES_LIMIT), query, link)
    return {name for names in entries for name in names}


def _line_merged(path, entries):
    """True when path is on the line-merged list: an entry with a slash is a whole repository path, any other entry a base name."""
    return any(path == e if "/" in e else path.rsplit("/", 1)[-1] == e for e in entries)


def _independent_group(parsed, group, cited, relations, query, link):
    """True when every pair of this unstacked group's open PRs has no blocks link and is independent: either the files both PRs
    change are all line-merged files (at least one, none other), or the pair cites children of one Linear parent (any parent) and both PRs carry a clean
    independence note naming the other at both current heads. Files and comments are read only here, and only when the check lists
    line_merged_files or a pair needs notes, so a group outside both costs no extra read."""
    merged = parsed.get("line_merged_files") or []
    pairs = [(a, b) for i, a in enumerate(group) for b in group[i + 1:]]
    if any(y in relations.get(x, {}).get("blocks", ()) or x in relations.get(y, {}).get("blocks", ())
           for a, b in pairs for x in cited[a["n"]] for y in cited[b["n"]]):
        return False
    files, noted = {}, []
    for a, b in pairs:
        if merged:
            for pr in (a, b):
                if pr["n"] not in files:
                    files[pr["n"]] = _pr_files(parsed, pr, query, link)
            shared = files[a["n"]] & files[b["n"]]
            if shared and all(_line_merged(f, merged) for f in shared):
                continue
        if not any(x != y and relations.get(x, {}).get("parent")
                   and relations.get(x, {}).get("parent") == relations.get(y, {}).get("parent")
                   for x in cited[a["n"]] for y in cited[b["n"]]):
            return False
        noted.append((a, b))
    texts = {}
    for pr in {p["n"]: p for pair in noted for p in pair}.values():
        comments = _read_pr_lines(["/repos/%s/issues/%d/comments?per_page=100" % (parsed["repo"], pr["n"]), "--paginate"],
                                  check_timeout() * STACK_PAGES, query, link, COMMENT_NOTE_JQ)
        texts[pr["n"]] = list(pr.get("notes") or []) + comments
    return all(_note_verdict(a, b, texts[a["n"]]) == "clean" and _note_verdict(b, a, texts[b["n"]]) == "clean" for a, b in noted)


def _read_stack(parsed, now):
    """(count, query, link, detail); raises ReadFailed. The count is the related groups holding two or more open PRs with no
    stacked pair: no PR, open or closed inside the window, based on another group member's head branch, less the groups
    _independent_group exempts. A staging-to-main promotion PR is never stacked, so it is left out; so is a landing pile PR (head landing/...), which carries
    its members."""
    query, link = query_link(parsed, now)
    prs = [p for p in _read_stack_prs(parsed, now, query, link) if not (p["b"] == "main" and p["h"] == "staging") and not p["h"].startswith("landing/")]
    cited = {pr["n"]: _stack_issue_ids(pr, parsed["team"]) for pr in prs}
    ids = {i for found in cited.values() for i in found}
    relations = _read_stack_relations(ids, parsed["team"], query, link) if sum(p["open"] for p in prs) > 1 and ids else {}
    unstacked = []
    for members in _stack_groups([p for p in prs if cited[p["n"]]], cited, relations):
        heads = {p["h"] for p in members}
        if sum(p["open"] for p in members) > 1 and not any(p["b"] in heads for p in members):
            opened = [p for p in members if p["open"]]
            if not _independent_group(parsed, opened, cited, relations, query, link):
                unstacked.append(opened)
    detail = "; ".join("%s unstacked" % ", ".join("%s#%d" % (parsed["repo"], p["n"]) for p in sorted(g, key=lambda p: p["n"]))
                       for g in unstacked[:3])
    return len(unstacked), query, link, detail


def _read_git(parsed):
    query = "git -C <firstmate checkout> %s" % " ".join(parsed["args"])
    try:
        proc = subprocess.run(["git", "-C", REPO_ROOT] + parsed["args"], stdin=subprocess.DEVNULL, capture_output=True,
                              timeout=check_timeout(), check=False)
        sha = subprocess.run(["git", "-C", REPO_ROOT, "rev-parse", "--short", "HEAD"], stdin=subprocess.DEVNULL,
                             capture_output=True, timeout=check_timeout(), check=False).stdout.decode().strip()
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise ReadFailed("git could not be run (%s)" % type(exc).__name__, query, "") from None
    link = "git:%s" % sha if sha else ""
    out = proc.stdout.decode("utf-8", "replace").strip()
    if proc.returncode:
        raise ReadFailed("git read failed (exit %d): %s" % (proc.returncode, _hint(proc.stderr)), query, link)
    if "--count" in parsed["args"]:
        if not re.fullmatch(r"\d+", out):
            raise ReadFailed("git --count printed no number", query, link)
        return int(out), query, link
    return len([l for l in out.splitlines() if l.strip()]), query, link


def _read_backlog(parsed, homes):
    root = homes.get(parsed["home"])
    query = "lines of home %s data/backlog.md matching /%s/" % (parsed["home"], parsed["regex_text"])
    if root is None:
        raise ReadFailed("home %s is not read by this run" % parsed["home"], query, "")
    path = os.path.join(root, "data", "backlog.md")
    lines = read_lines(path)
    if lines is None:
        raise ReadFailed("backlog %s is unreadable" % path, query, "file:" + path)
    return len([l for l in lines if parsed["regex"].search(l)]), query, "file:" + path


def _read_file(parsed, now):
    """Count the lines of the last FILE_CHECK_READ bytes of one file that match the regex. A file that is missing, unreadable or
    older than max_age (by mtime) is unread, never a count of 0. Read-only: no write, no URL, no command."""
    path = parsed["path"]
    query = "lines of %s (last %d bytes, modified within %ds) matching /%s/" % (path, FILE_CHECK_READ, parsed["max_age"], parsed["regex_text"])
    link = "file:" + path
    try:
        with open(path, "rb") as fh:
            mtime = os.fstat(fh.fileno()).st_mtime
            size = fh.seek(0, os.SEEK_END)
            fh.seek(max(0, size - FILE_CHECK_READ))
            data = fh.read(FILE_CHECK_READ)
    except OSError:
        raise ReadFailed("file %s is missing or unreadable" % path, query, link) from None
    age = int(now - mtime)
    if age > parsed["max_age"]:
        raise ReadFailed("file %s is %ds old, over the %ds limit" % (path, age, parsed["max_age"]), query, link)
    lines = data.decode("utf-8", "replace").splitlines()
    return len([l for l in lines if parsed["regex"].search(l[:MAX_LINE])]), query, link


class ReadFailed(Exception):
    """A check's read failed: the check is unread, which is never a pass and never a fail."""

    def __init__(self, why, query, link):
        super().__init__(why)
        self.why, self.query, self.link = why, query, link


def run_check(parsed, now, homes):
    """The result of one outcome check: {id, kind, label, state pass|fail|unread, query, result, link}. A failed read is
    unread and never a count of 0."""
    result = {"id": parsed["id"], "kind": parsed["kind"], "label": parsed.get("label"), "state": "unread", "query": "", "result": "", "link": ""}
    more, detail = False, ""
    try:
        if parsed["kind"] == "gh":
            count, result["query"], result["link"] = _read_gh(parsed, now)
        elif parsed["kind"] == "linear":
            count, result["query"], result["link"], more = _read_linear(parsed, now)
        elif parsed["kind"] == "stack":
            count, result["query"], result["link"], detail = _read_stack(parsed, now)
        elif parsed["kind"] == "git":
            count, result["query"], result["link"] = _read_git(parsed)
        elif parsed["kind"] == "file":
            count, result["query"], result["link"] = _read_file(parsed, now)
        else:
            count, result["query"], result["link"] = _read_backlog(parsed, homes)
    except ReadFailed as exc:
        result.update(query=exc.query, link=exc.link, result="unread: " + exc.why)
        return result
    limit = " and ".join("%s %d" % (n, parsed[n]) for n in ("min", "max") if n in parsed)
    if more:
        # The page is full and more lie behind it, so the true count is above what was read: it fails a max the page already
        # reaches, passes a bare min it already meets, and is otherwise unknown.
        result["result"] = "more than %d (limit %s)" % (count, limit)
        if "max" in parsed and count >= parsed["max"]:
            result["state"] = "fail"
        elif "max" not in parsed and count + 1 >= parsed["min"]:
            result["state"] = "pass"
        else:
            result["result"] = "unread: more than %d matches, so the count is not known (limit %s)" % (count, limit)
        return result
    ok = ("min" not in parsed or count >= parsed["min"]) and ("max" not in parsed or count <= parsed["max"])
    result["state"] = "pass" if ok else "fail"
    result["result"] = "%d (limit %s)%s" % (count, limit, ": " + detail if detail else "")
    return result


def parse_test_ref(text):
    m = TEST_REF_RE.fullmatch(text or "")
    return ((m.group(1), m.group(2)), None) if m and ".." not in text else (None, "refusal_test must be tests/<file>.test.sh::<test function> (or .py)")


def check_refusal_test(text):
    """(ok, why): the named test file exists in this checkout and defines the named function."""
    ref, why = parse_test_ref(text)
    if ref is None:
        return False, why
    path = os.path.join(REPO_ROOT, ref[0])
    try:
        with open(path, encoding="utf-8", errors="replace") as fh:
            body = fh.read(MAX_READ)
    except OSError:
        return False, "refusal test file %s does not exist" % ref[0]
    pattern = r"^\s*def %s\(" if ref[0].endswith(".py") else r"^\s*(?:function\s+)?%s\s*\(\)"
    if not re.search(pattern % re.escape(ref[1]), body, re.M):
        return False, "refusal test %s is not defined in %s" % (ref[1], ref[0])
    return True, "refusal test %s::%s exists" % ref


def rate(row, now, homes):
    """The colour of one register row and the evidence behind it: {colour, reasons, checks}.
    Green only from a passing outcome check or a tested refusal, never because a file exists. Amber: watched but unproven
    (an unread check, an enforcement point with no proof). Red: unwatched, a failing check, or a lost enforcement point.
    A legacy commitment row (verify reads agents' own logs) is red when its parts fail and at most amber otherwise,
    unless it names a tested refusal."""
    rule = row.get("kind") == RULE_KIND
    reasons, results = [], []
    enforcement, why = parse_enforcement(str(row.get("enforcement")))
    if enforcement is None:
        e_ok, e_why = False, "enforcement spec is malformed: %s" % why
    else:
        e_ok, e_why = check_enforcement(enforcement)
    declared = enforcement is not None and enforcement["kind"] == "file"
    refusal = row.get("refusal_test")
    tested = False
    if refusal:
        t_ok, t_why = check_refusal_test(str(refusal))
        tested = t_ok and e_ok and declared
        if not t_ok:
            reasons.append("refusal test: " + t_why)
        elif not tested:
            reasons.append("refusal test %s names no live enforcement point" % refusal)
    red = []
    if (declared or not rule) and not e_ok:
        red.append("enforcement: " + e_why)
    if not rule:
        verify, vwhy = parse_verify(str(row.get("verify")))
        v_ok, v_why = (False, "verify spec is malformed: %s" % vwhy) if verify is None else check_verify(verify, now, homes)
        if not v_ok:
            red.append("verification: " + v_why)
    checks = []
    for spec in row.get("checks") or []:
        parsed, cwhy = parse_check(spec)
        results.append(run_check(parsed, now, homes) if parsed else
                       {"id": str(spec.get("id")) if isinstance(spec, dict) else "?", "kind": "?", "label": None, "state": "unread",
                        "query": "", "result": "unread: malformed check: %s" % cwhy, "link": ""})
        checks.append(parsed)
    failed = [r for r in results if r["state"] == "fail"]
    unread = [r for r in results if r["state"] == "unread"]
    reasons += ["check %s failing: %s" % (r["id"], r["result"]) for r in failed] + \
               ["check %s unread: %s" % (r["id"], r["result"]) for r in unread]
    if failed or red:
        return {"colour": "red", "reasons": red + reasons, "checks": results}
    passing = bool(results) and not unread
    if not declared and not results:
        reasons.append("unwatched: no enforcement point and no outcome check" if rule else "enforcement: " + e_why)
        return {"colour": "red", "reasons": reasons, "checks": results}
    if unread:
        return {"colour": "amber", "reasons": reasons, "checks": results}
    if tested and not passing and row.get("scope_gap"):
        return {"colour": "amber", "reasons": ["the tested refusal does not cover the whole rule: " + str(row["scope_gap"])] + reasons, "checks": results}
    if passing or tested:
        return {"colour": "green", "reasons": ["outcome check passing" if passing else "refusal test %s exists and the enforcement point is present" % refusal] + reasons, "checks": results}
    reasons.append("enforcement point present but no refusal test and no outcome check proves it")
    return {"colour": "amber", "reasons": reasons, "checks": results}


# ---- unrecorded commitments --------------------------------------------------------------------------------------

# Single quotes only count at a word edge, so an apostrophe (I'll, home's) never opens a span.
QUOTED_RE = re.compile(r'"[^"]*"|`[^`]*`|\u201c[^\u201d]*\u201d|(?<!\w)\'[^\']*\'(?!\w)|(?<!\w)\u2018[^\u2019]*\u2019(?!\w)')
# A list of trigger terms joined by "or" ("from now on, every time or standing") names them; it promises nothing.
_TERM = r"(?:from now on|every time|standing)"
LISTED_RE = re.compile(r"\b%s(?:\s*,\s*%s)*\s*,?\s+or\s+%s\b" % (_TERM, _TERM, _TERM), re.I)
# The shell pre-filter in bin/fm-commitment-refuse-lib.sh must cover every phrase here, or the status writers let its lines through.
PHRASES = (
    ("from now on", re.compile(r"\bfrom now on\b", re.I)),
    # A clause that opens with it, or a first-person promise before it; "fails every time" describes a result.
    ("every time", re.compile(r"(?:(?:\A|[.;:!?,]\s+|\b(?:and|so|then)\s+)every time\b)|"
                              r"(?:\b(?:I'll|we'll|I will|we will|I shall|we shall|I must|we must|I now|we now)\b[^.;]{0,50}\bevery time\b)", re.I)),
    # A new commitment named as one; "outstanding", the Linear Standing label and a rule id such as standing-rule do not match.
    ("standing", re.compile(r"\b(?:new|my|our|a|this|as)\s+standing\s+(?:rule|order|commitment|practice|policy|instruction|check)\b", re.I)),
)


def commitment_phrase(text):
    """The commitment phrase a status text makes about its own behaviour, or None. Quoted spans are other people's words, and trigger terms listed with "or" are only named."""
    plain = LISTED_RE.sub(" ", QUOTED_RE.sub(" ", text or ""))
    for name, pattern in PHRASES:
        if pattern.search(plain):
            return name
    return None


# ---- register ----------------------------------------------------------------------------------------------------

def register_path(root):
    return os.path.join(root, REGISTER)


def load_register(root, refresh=True):
    """(rows, notes): a missing register is an empty one; an unreadable one is (None, [why]).
    With refresh, the Lee-rule rows that exist are brought in line with the tracked rules file of this checkout (FM_LEE_RULES_FILE
    names another one, for a test), in memory only: a merge that edits the file counts without a hand-run `seed`, which stays the only
    writer. A missing, unreadable or malformed rules file leaves the rows as recorded and adds a note."""
    path = register_path(root)
    try:
        with open(path, encoding="utf-8") as fh:
            doc = json.load(fh)
    except FileNotFoundError:
        return [], []
    except (OSError, ValueError) as exc:
        return None, ["register %s is unreadable: %s" % (path, exc)]
    rows = doc.get("rows") if isinstance(doc, dict) else None
    if not isinstance(rows, list):
        return None, ["register %s has no rows list" % path]
    good = [r for r in rows if isinstance(r, dict) and isinstance(r.get("id"), str)]
    notes = ["register %s has %d malformed row(s), skipped" % (path, len(rows) - len(good))] if len(good) != len(rows) else []
    if refresh:
        rules_path = os.environ.get("FM_LEE_RULES_FILE") or os.path.join(REPO_ROOT, RULES_SEED)
        rules, why = read_rules(rules_path)
        if rules is None:
            notes.append("%s; Lee-rule rows are judged as recorded in the register" % why)
        else:
            apply_rules(good, rules, add=False)
    return good, notes


def is_retired(row):
    return bool(row.get("retired"))


def _mutate(root, change):
    path = register_path(root)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(os.path.join(os.path.dirname(path), ".standing-commitments.lock"), "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        rows, notes = load_register(root, refresh=False)
        if rows is None:
            raise Unreadable(notes[0])
        change(rows)
        fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), prefix=".standing-commitments.")
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as fh:
                json.dump({"version": 1, "rows": rows}, fh, indent=1, sort_keys=True, ensure_ascii=False)
                fh.write("\n")
            os.replace(tmp, path)
        except BaseException:
            try:
                os.unlink(tmp)
            except OSError:
                pass
            raise


class Refused(Exception):
    """A refusal the caller can fix: exit 2."""


class Unreadable(Exception):
    """The register cannot be read: exit 1."""


def refuse(message):
    sys.stderr.write("fm-commitment.sh: %s\n" % message)
    return 2


def text_arg(name, value):
    value = (value or "").strip()
    if not value or "\n" in value or "\r" in value:
        return None, "%s must be one non-empty line" % name
    if len(value) > MAX_TEXT:
        return None, "%s is %d characters; the limit is %d" % (name, len(value), MAX_TEXT)
    return value, None


def cmd_add(args, root):
    if not ID_RE.fullmatch(args.id or ""):
        return refuse("--id must be a slug of lowercase letters, digits and dashes (at most 64)")
    fields = {}
    for name, value in (("--commitment", args.commitment), ("--lee-words", args.lee_words)):
        fields[name], why = text_arg(name, value)
        if why:
            return refuse(why)
    owner = args.owner or default_owner()
    if not HOME_RE.fullmatch(owner):
        return refuse("--owner must be a home id")
    enforcement, why = parse_enforcement(args.enforcement or "")
    if enforcement is None:
        return refuse(why)
    if enforcement["kind"] == "file":
        ok, why = check_enforcement(enforcement)
        if not ok:
            return refuse(why + "; name an enforcement point that exists, or use none")
    verify, why = parse_verify(args.verify or "")
    if verify is None:
        return refuse(why)
    row = {"id": args.id, "commitment": fields["--commitment"], "lee_words": fields["--lee-words"], "owner": owner,
           "enforcement": args.enforcement, "verify": args.verify, "recorded_at": now_iso(), "retired": None}
    if args.refusal_test:
        ref, why = parse_test_ref(args.refusal_test)
        if ref is None:
            return refuse(why)
        if enforcement["kind"] != "file":
            return refuse("--refusal-test needs a file or repo enforcement point")
        row["refusal_test"] = args.refusal_test

    def change(rows):
        if any(r.get("id") == args.id for r in rows):
            raise Refused("a row with id %s exists already (rows are never deleted; retire it and record a new id)" % args.id)
        rows.append(row)

    _mutate(root, change)
    print("recorded %s (owner %s)" % (args.id, owner))
    return 0


def cmd_retire(args, root):
    reason, why = text_arg("--reason", args.reason)
    if why:
        return refuse(why)

    def change(rows):
        for r in rows:
            if r.get("id") == args.id:
                if is_retired(r):
                    raise Refused("%s is retired already" % args.id)
                r["retired"] = {"at": now_iso(), "reason": reason}
                return
        raise Refused("no row with id %s" % args.id)

    _mutate(root, change)
    print("retired %s" % args.id)
    return 0


def cmd_list(args, root):
    rows, notes = load_register(root)
    if rows is None:
        raise Unreadable(notes[0])
    shown = [r for r in rows if args.all or not is_retired(r)]
    if args.json:
        print(json.dumps(shown, indent=1, sort_keys=True, ensure_ascii=False))
        return 0
    for r in shown:
        print("%s\t%s\t%s\tenforcement=%s\tverify=%s\t%s" % (
            r["id"], r.get("owner", "?"), "retired" if is_retired(r) else "active", r.get("enforcement"), r.get("verify"),
            r.get("commitment", "")))
    return 0


# ---- Lee rules: the seed file and the check command ---------------------------------------------------------------

SEED_FIELDS = ("rule", "commitment", "lee_words", "source", "owner", "owner_note", "enforcement", "refusal", "refusal_test",
               "checks", "correction", "scope_gap", "lee_review", "lee_review_note")
# The register's own statement that only Lee may settle a red rule (the weekly report asks him for these and starts the rest).
LEE_REVIEW_KINDS = ("may-retire", "conflicts-with-written-rule")


def rule_row(item):
    """(fields, None) or (None, why): one entry of the rules seed file, validated like an add."""
    if not isinstance(item, dict):
        return None, "a rule must be an object"
    rid = item.get("id")
    if not isinstance(rid, str) or not ID_RE.fullmatch(rid):
        return None, "a rule needs an id slug"
    fail = lambda why: (None, "rule %s: %s" % (rid, why))  # noqa: E731
    extra = set(item) - set(SEED_FIELDS) - {"id"}
    if extra:
        return fail("unknown field(s) %s" % ", ".join(sorted(extra)))
    if isinstance(item.get("rule"), bool) or not isinstance(item.get("rule"), int) or not 1 <= item["rule"] <= 99:
        return fail("rule must be a number from 1 to 99")
    fields = {"id": rid, "kind": RULE_KIND, "rule": item["rule"]}
    for name in ("commitment", "lee_words", "source", "refusal"):
        fields[name], why = text_arg(name, item.get(name))
        if why:
            return fail(why)
    for name in ("owner_note", "correction", "scope_gap"):
        if item.get(name) is not None:
            fields[name], why = text_arg(name, item[name])
            if why:
                return fail(why)
    if item.get("lee_review") is not None or item.get("lee_review_note") is not None:
        if item.get("lee_review") not in LEE_REVIEW_KINDS:
            return fail("lee_review must be one of %s" % ", ".join(LEE_REVIEW_KINDS))
        fields["lee_review"] = item["lee_review"]
        fields["lee_review_note"], why = text_arg("lee_review_note", item.get("lee_review_note"))
        if why:
            return fail("a lee_review needs a lee_review_note naming the retirement or the written rule: " + why)
    if not isinstance(item.get("owner"), str) or not HOME_RE.fullmatch(item["owner"]):
        return fail("owner must be a home id")
    fields["owner"] = item["owner"]
    spec = item.get("enforcement")
    if not isinstance(spec, str) or parse_enforcement(spec)[0] is None:
        return fail("enforcement must be repo:<relative path>#contains=<literal>, file:<absolute path>, memory or none")
    fields["enforcement"] = spec
    if item.get("refusal_test") is not None:
        if not isinstance(item["refusal_test"], str) or parse_test_ref(item["refusal_test"])[0] is None:
            return fail("refusal_test must be tests/<file>.test.sh::<test function>")
        if spec in ("none", "memory"):
            return fail("a refusal_test needs an enforcement point")
        fields["refusal_test"] = item["refusal_test"]
    checks, seen = item.get("checks") or [], set()
    if not isinstance(checks, list):
        return fail("checks must be a list")
    for spec in checks:
        parsed, why = parse_check(spec)
        if parsed is None:
            return fail(why)
        if parsed["id"] in seen:
            return fail("check id %s is used twice" % parsed["id"])
        seen.add(parsed["id"])
    fields["checks"] = checks
    fields["verify"] = "none"
    return fields, None


def read_rules(path):
    """(rules, None) or (None, why): the validated rule rows of a seed file, rule numbers and ids unique."""
    try:
        with open(path, encoding="utf-8") as fh:
            doc = json.load(fh)
    except (OSError, ValueError) as exc:
        return None, "rules file %s is unreadable: %s" % (path, exc)
    items = doc.get("rules") if isinstance(doc, dict) else None
    if not isinstance(items, list) or not items:
        return None, "rules file %s has no rules list" % path
    rules, ids, numbers = [], set(), set()
    for item in items:
        fields, why = rule_row(item)
        if fields is None:
            return None, why
        if fields["id"] in ids or fields["rule"] in numbers:
            return None, "rule %s: id or rule number %d is used twice" % (fields["id"], fields["rule"])
        ids.add(fields["id"])
        numbers.add(fields["rule"])
        rules.append(fields)
    return rules, None


def apply_rules(rows, rules, add=True):
    """Bring the Lee-rule rows of `rows` in line with the validated seed rules, in place; returns the notes. Never deletes or
    retires a row; a changed rule updates its row and appends {at, changed} to its history. With add False a rule that has no row is
    left out, and a retired or non-rule row is skipped instead of refused, which is how a reader refreshes a register it must not extend."""
    notes = []
    by_id = {r.get("id"): r for r in rows}
    for fields in rules:
        row = by_id.get(fields["id"])
        if row is None:
            if add:
                rows.append(dict(fields, recorded_at=now_iso(), retired=None))
                notes.append("added %s" % fields["id"])
            continue
        if not add and (row.get("kind") != RULE_KIND or is_retired(row)):
            continue
        if row.get("kind") != RULE_KIND:
            raise Refused("%s exists as a commitment row, not a Lee rule; give the rule another id" % fields["id"])
        if is_retired(row):
            raise Refused("%s is retired; its id stays taken, so give the rule another id" % fields["id"])
        changed = sorted(k for k in set(fields) | set(SEED_FIELDS) if k != "id" and row.get(k) != fields.get(k))
        if changed:
            row.update({k: fields[k] for k in changed if k in fields})
            for k in changed:
                if k not in fields:
                    row.pop(k, None)
            row.setdefault("history", []).append({"at": now_iso(), "changed": changed})
            notes.append("updated %s (%s)" % (fields["id"], ", ".join(changed)))
        else:
            notes.append("unchanged %s" % fields["id"])
    return notes


def cmd_seed(args, root):
    path = args.file or os.path.join(REPO_ROOT, RULES_SEED)
    rules, why = read_rules(path)
    if rules is None:
        return refuse(why)
    notes = []
    _mutate(root, lambda rows: notes.extend(apply_rules(rows, rules)))
    print("\n".join(notes))
    return 0


def _homes(root):
    return {os.path.basename(os.path.realpath(root)): root}


def cmd_check(args, root):
    rows, notes = load_register(root)
    if rows is None:
        raise Unreadable(notes[0])
    now = int(datetime.datetime.now(datetime.timezone.utc).timestamp())
    homes = _homes(root)
    shown = []
    for r in rows:
        if is_retired(r) or (args.id and r["id"] != args.id):
            continue
        shown.append(dict(id=r["id"], rule=r.get("rule"), owner=r.get("owner"), commitment=r.get("commitment"), **rate(r, now, homes)))
    if args.id and not shown:
        return refuse("no active row with id %s" % args.id)
    shown.sort(key=lambda r: (COLOURS.index(r["colour"]) * -1, r["rule"] or 999, r["id"]))
    if args.json:
        print(json.dumps(shown, indent=1, sort_keys=True, ensure_ascii=False))
        return 0
    for r in shown:
        print("%s\t%s\t%s\t%s" % (r["colour"].upper(), r["id"], r["owner"], "; ".join(r["reasons"])))
        for c in r["checks"]:
            print("  check %s\t%s\tquery=%s\tresult=%s\tlink=%s" % (c["id"], c["state"], c["query"], c["result"], c["link"]))
    return 0


def main(argv):
    parser = argparse.ArgumentParser(prog="fm-commitment.sh")
    sub = parser.add_subparsers(dest="action", required=True)
    add = sub.add_parser("add")
    for flag in ("--id", "--commitment", "--lee-words", "--owner", "--enforcement", "--verify", "--refusal-test"):
        add.add_argument(flag)
    retire = sub.add_parser("retire")
    retire.add_argument("--id", required=True)
    retire.add_argument("--reason", required=True)
    lst = sub.add_parser("list")
    lst.add_argument("--all", action="store_true")
    lst.add_argument("--json", action="store_true")
    seed = sub.add_parser("seed")
    seed.add_argument("--file")
    unm = sub.add_parser("unmarked")
    unm.add_argument("text")
    chk = sub.add_parser("check")
    chk.add_argument("--id")
    chk.add_argument("--json", action="store_true")
    args = parser.parse_args(argv)
    if args.action == "unmarked":
        # The status writers' refusal (bin/fm-commitment-refuse-lib.sh): the phrase when the text commits with no mark, else nothing.
        phrase = commitment_phrase(args.text)
        if phrase and not MARK_RE.search(args.text):
            print(phrase)
        return 0
    if args.action == "add":
        missing = [f for f in ("id", "commitment", "lee_words", "enforcement", "verify") if getattr(args, f) is None]
        if missing:
            return refuse("add needs " + ", ".join("--" + m.replace("_", "-") for m in missing))
    root = os.environ.get("FM_HOME") or os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
    try:
        return {"add": cmd_add, "retire": cmd_retire, "list": cmd_list, "seed": cmd_seed, "check": cmd_check}[args.action](args, os.path.abspath(root))
    except Refused as exc:
        return refuse(str(exc))
    except Unreadable as exc:
        sys.stderr.write("fm-commitment.sh: %s\n" % exc)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
