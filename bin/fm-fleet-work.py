#!/usr/bin/env python3
"""fm-fleet-work.py - project one firstmate home's live work onto state/fleet-work.json.

Called by `fm-fleet-work.sh export`; docs/configuration/secondmates-and-offices.md
"Fleet work feed" owns the schema (fleet-work.v1) and the rules. This file owns the mechanics.

Reads <state>/*.meta, <state>/<task>.status, <data>/backlog.md and, per
recorded task, bin/fm-crew-state.sh; writes only <state>/fleet-work.json,
atomically (temp file in the same directory, then rename). It prints nothing and
exits 0 on success; a failure prints one line to stderr and exits 1 without
touching the previous file.

Usage:
  fm-fleet-work.py --home <id> --host <name> --home-dir <dir> --state <dir>
                   --data <dir> --bin <dir> [--now <epoch>]
                   [--crew-secs <n>] [--total-secs <n>]
"""
import argparse
import json
import os
import re
import subprocess
import sys
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone

SCHEMA = "fleet-work.v1"
NOTE_LIMIT = 200
TITLE_LIMIT = 200
STALL_SECS = 2 * 3600
KINDS = ("ship", "scout", "secondmate")
REASONS = ("ci-slots", "drain", "branch-cap", "parked-review")
TASK_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*$")

ROW_RE = re.compile(r"^- \[( |x)\] ([A-Za-z0-9._-]+) - (.*)$")
TAIL_RE = re.compile(
    r"\s*\((?:repo|kind|priority|hold|hold-kind|since|merged|done|blocked-by|blocked)\b[^()]*\)\s*$"
)
URL_TAIL_RE = re.compile(r"\s*https://\S+\s*$")
REPO_RE = re.compile(r"\(repo: ([^)]*)\)")
LINEAR_RE = re.compile(r"\b([A-Z][A-Z0-9]*-\d+)\b")
# State, then tags, then the note after ": ". A line whose tags are followed by
# plain text with no ": " (FLEET-1030) takes the text after the last tag as its note.
STATUS_TAG = r"(?:\[[^\]]*\]|corr=[0-9a-fA-F]{16})"
STATUS_RE = re.compile(
    r"^([a-z][a-z-]*)((?:\s*" + STATUS_TAG + r")*)\s*:\s*(.*)$"
    r"|^([a-z][a-z-]*)((?:\s*" + STATUS_TAG + r")+)\s+(\S.*)$"
)
STATUS_STAMP_RE = re.compile(r"\[(?:at=(\d{9,11})|[^\]]*)\]")
WAIT_STATES = ("paused", "blocked", "needs-decision")
CREW_RE = re.compile(r"^state: (\S+) · source: (\S+)(?: · (.*))?$")
GONE_RE = re.compile(r"\b(gone|dead|not responding|unresponsive|unreachable)\b", re.I)

SECRET_RES = [
    re.compile(r"\b(?:gh[pousr]_|github_pat_|sk-|xox[abprs]-|AKIA|AIza|op://)[A-Za-z0-9_./-]{6,}"),
    re.compile(r"(?i)\b(?:bearer|basic)\s+[A-Za-z0-9._~+/=-]{8,}"),
    re.compile(r"(?i)\b(token|secret|password|passwd|api[_-]?key|credential)s?\b\s*[=:]\s*\S+"),
]
HEX_RE = re.compile(r"\b[A-Fa-f0-9]{32,}\b")
COMMIT_PREFIX_RE = re.compile(r"\bhttps://github\.com/[\w-]+/[\w.-]+/commit/\Z")
LONG_TOKEN_RE = re.compile(
    r"\b(?=[A-Za-z0-9+/_-]*[A-Z])(?=[A-Za-z0-9+/_-]*[a-z])(?=[A-Za-z0-9+/_-]*[0-9])"
    r"[A-Za-z0-9+/_-]{32,}={0,2}(?![A-Za-z0-9+/_-])"
)
LINK_RE = re.compile(
    r"(\bhttps://(?:github\.com/[\w-]+/[\w.-]+/(?:(?:pull|issues|actions/runs)/[0-9]+|commit/[0-9A-Fa-f]{7,40})"
    r"(?:/[\w.-]+)*|linear\.app/[\w-]+/issue/[A-Z][A-Z0-9]*-[0-9]+(?:/[\w-]+)?)(?![\w/]))"
)
# An absolute path not part of a URL: starts at a boundary, not after a word,
# colon, slash or dot, so https://host/a/b is left alone.
PATH_RE = re.compile(r"(?<![\w:/.~-])(/[\w.@+%=,-]+(?:/[\w.@+%=,-]+)*)")


def iso(epoch):
    return datetime.fromtimestamp(int(epoch), tz=timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def meta_get(path, key):
    try:
        with open(path, encoding="utf-8", errors="replace") as fh:
            for line in fh:
                if line.startswith(key + "="):
                    return line[len(key) + 1:].rstrip("\n")
    except OSError:
        pass
    return ""


def scrub(text, home_dir):
    """Reduce paths (inside the home to relative, others to <path>), then redact secrets."""
    text = " ".join(str(text).split())
    home = home_dir.rstrip("/")

    def path(match):
        found = match.group(1)
        if home and (found == home or found.startswith(home + "/")):
            return found[len(home):].lstrip("/") or "."
        return "<path>"

    text = PATH_RE.sub(path, text)
    for rx in SECRET_RES:
        text = rx.sub("<redacted>", text)
    text = HEX_RE.sub(lambda m: m.group(0) if len(m.group(0)) == 40 and COMMIT_PREFIX_RE.search(
        m.string, 0, m.start()) else "<redacted>", text)
    # Separators in known link paths are structural. Keep scanning each segment
    # and retain slash-bearing token detection everywhere else.
    parts = LINK_RE.split(text)
    parts[1::2] = ["/".join(LONG_TOKEN_RE.sub("<redacted>", segment) for segment in url.split("/"))
                   for url in parts[1::2]]
    parts[::2] = [LONG_TOKEN_RE.sub("<redacted>", part) for part in parts[::2]]
    return "".join(parts)


def cut(text, limit):
    return text if len(text) <= limit else text[: limit - 1].rstrip() + "…"


def parse_backlog(path):
    rows = {}
    try:
        with open(path, encoding="utf-8", errors="replace") as fh:
            for line in fh:
                m = ROW_RE.match(line.rstrip("\n"))
                if m and m.group(2) not in rows:
                    rows[m.group(2)] = m.group(3)
    except OSError:
        pass
    return rows


def plain_title(body):
    text = body
    while True:
        stripped = TAIL_RE.sub("", text)
        stripped = URL_TAIL_RE.sub("", stripped)
        if stripped == text:
            break
        text = stripped
    return text.strip()


def status_events(path):
    """[(state, epoch or None, note, colonless)] for status lines, in file order."""
    events = []
    try:
        with open(path, encoding="utf-8", errors="replace") as fh:
            for line in fh:
                m = STATUS_RE.match(line.rstrip("\n"))
                if m:
                    colonless = not m.group(1)
                    state, tags, note = m.groups()[3:] if colonless else m.groups()[:3]
                    stamp = next((value for value in STATUS_STAMP_RE.findall(tags) if value), None)
                    events.append((state, int(stamp) if stamp else None, note, colonless))
    except OSError:
        pass
    return events


def git_head(worktree, timeout):
    if not worktree or not os.path.isdir(worktree):
        return None
    try:
        out = subprocess.run(
            ["git", "-C", worktree, "rev-parse", "HEAD"],
            capture_output=True, text=True, timeout=timeout, stdin=subprocess.DEVNULL,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    sha = out.stdout.strip()
    return sha if out.returncode == 0 and re.fullmatch(r"[0-9a-f]{40,64}", sha) else None


def crew_state(args, task, secs):
    env = dict(os.environ, FM_HOME=args.home_dir, FM_CREW_STATE_NO_FORGE="1")
    env["FM_STATE_OVERRIDE"] = args.state
    try:
        out = subprocess.run(
            ["bash", os.environ.get("FM_FLEET_WORK_CREW_STATE")
             or os.path.join(args.bin, "fm-crew-state.sh"), task],
            capture_output=True, text=True, timeout=secs, env=env, stdin=subprocess.DEVNULL,
        )
    except subprocess.TimeoutExpired:
        return "unknown", "none", "crew-state read timed out"
    except (OSError, subprocess.SubprocessError):
        return "unknown", "none", "crew-state unavailable"
    for line in out.stdout.splitlines():
        m = CREW_RE.match(line.strip())
        if m:
            return m.group(1), m.group(2), (m.group(3) or "")
    return "unknown", "none", "crew-state gave no reading"


def started_epoch(meta_path):
    m = re.match(r"s(\d{9,11})\.", meta_get(meta_path, "spawn_gen"))
    if m:
        return int(m.group(1))
    try:
        return int(os.stat(meta_path).st_mtime)
    except OSError:
        return None


def parked_reason(events):
    """Map the newest done line of a parked task to the contract's enum."""
    done = [e for e in events if e[0] == "done" and e[1] is not None]
    text = done[-1][2].lower() if done else ""
    if re.search(r"drain", text):
        return "drain"
    if re.search(r"ci[ -]?slots?", text):
        return "ci-slots"
    if re.search(r"branch[ -]cap|branches? (?:at|over) cap|cap reached", text):
        return "branch-cap"
    return "parked-review"


def build(args):
    now = args.now
    deadline = time.monotonic() + args.total_secs
    backlog = parse_backlog(os.path.join(args.data, "backlog.md"))
    metas = []
    try:
        names = sorted(os.listdir(args.state))
    except OSError as err:
        raise SystemExit("fleet-work: cannot read state: %s" % err.strerror)
    for name in names:
        if not name.endswith(".meta"):
            continue
        task = name[: -len(".meta")]
        path = os.path.join(args.state, name)
        if TASK_ID_RE.match(task) and os.path.isfile(path) and not os.path.islink(path):
            metas.append((task, path))

    parked, live = [], []
    for task, path in metas:
        if meta_get(path, "ready_branch") and not meta_get(path, "pr"):
            parked.append((task, path))
        else:
            live.append((task, path))

    def read_state(item):
        left = deadline - time.monotonic()
        if left <= 1:
            return "unknown", "none", "not read in time"
        return crew_state(args, item[0], min(args.crew_secs, left))

    with ThreadPoolExecutor(max_workers=3) as pool:
        readings = list(pool.map(read_state, live))

    workers = []
    for (task, path), (state, source, note) in zip(live, readings):
        # A finished or parked-for-review task is not being worked on now.
        if state in ("done", "parked"):
            continue
        events = status_events(os.path.join(args.state, task + ".status"))
        latest = next((e for e in reversed(events) if e[0] != "wake"), None)
        if state == "unknown" and latest and latest[0] in WAIT_STATES:
            state, _, note, _ = latest
        elif source == "status-log" and latest and latest[3] and latest[0] == state:
            note = latest[2]
        progress = [e for e in events if e[1] is not None and e[0] not in ("resolved", "wake")]
        last = progress[-1][1] if progress else None
        started = started_epoch(path)
        row = backlog.get(task, "")
        kind = meta_get(path, "kind")
        branch = meta_get(path, "branch") or None
        worktree = meta_get(path, "worktree")
        repo = REPO_RE.search(row)
        project = (repo.group(1).strip() if repo else "") or os.path.basename(
            meta_get(path, "project").rstrip("/")) or None
        title = plain_title(row) if row else task
        linear = LINEAR_RE.search(title)
        reference = last if last is not None else started
        stalled = bool(
            (state == "unknown" and GONE_RE.search(note))
            or (state == "working" and reference is not None
                and now - reference > STALL_SECS)
        )
        workers.append({
            "task": task,
            "kind": kind if kind in KINDS else "office-task",
            "project": project,
            "title": cut(scrub(title, args.home_dir), TITLE_LIMIT),
            "linear": linear.group(1) if linear else None,
            "branch": branch,
            "head": git_head(worktree, 5) if branch else None,
            "pr": meta_get(path, "pr") or None,
            "started_at": iso(started) if started else None,
            "last_progress_at": iso(last) if last else None,
            "state": state,
            "state_note": cut(scrub(note, args.home_dir), NOTE_LIMIT),
            "stalled": stalled,
        })

    branches = []
    for task, path in parked:
        events = status_events(os.path.join(args.state, task + ".status"))
        done = [e for e in events if e[0] == "done" and e[1] is not None]
        since = meta_get(path, "parked_at")
        since = int(since) if since.isdigit() else (done[-1][1] if done else started_epoch(path))
        repo = REPO_RE.search(backlog.get(task, ""))
        head = meta_get(path, "parked_head") or git_head(meta_get(path, "worktree"), 5)
        reason = parked_reason(events)
        branches.append({
            "task": task,
            "project": (repo.group(1).strip() if repo else "") or os.path.basename(
                meta_get(path, "project").rstrip("/")) or None,
            "branch": meta_get(path, "ready_branch"),
            "head": head or None,
            "reason": reason if reason in REASONS else "parked-review",
            "since": iso(since) if since else None,
        })

    return {
        "schema": SCHEMA,
        "home": args.home,
        "host": args.host,
        "written_at": iso(now),
        "workers": workers,
        "parked_branches": branches,
    }


def write_atomic(dest, doc):
    data = json.dumps(doc, indent=2, ensure_ascii=False) + "\n"
    json.loads(data)
    fd, tmp = tempfile.mkstemp(prefix=".fleet-work.", dir=os.path.dirname(dest))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(data)
            fh.flush()
            os.fsync(fh.fileno())
        os.chmod(tmp, 0o644)
        os.replace(tmp, dest)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--home", required=True)
    ap.add_argument("--host", required=True)
    ap.add_argument("--home-dir", required=True)
    ap.add_argument("--state", required=True)
    ap.add_argument("--data", required=True)
    ap.add_argument("--bin", required=True)
    ap.add_argument("--now", type=int, default=None)
    ap.add_argument("--crew-secs", type=float, default=25)
    ap.add_argument("--total-secs", type=float, default=80)
    args = ap.parse_args()
    if args.now is None:
        args.now = int(time.time())
    try:
        doc = build(args)
        write_atomic(os.path.join(args.state, "fleet-work.json"), doc)
    except SystemExit:
        raise
    except Exception as err:  # keep the previous file, say why in one line
        sys.stderr.write("fleet-work: %s: %s\n" % (type(err).__name__, err))
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
