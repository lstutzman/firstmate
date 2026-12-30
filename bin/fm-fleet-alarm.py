#!/usr/bin/env python3
"""Quota and secondmate alarm; no endpoint control or second fleet watcher.

Usage: fm-fleet-alarm.py check | timer | arm | timer-files <linux|darwin> <dir>
FM_HOME selects the primary home. config/fleet-alarm.json accepts seven_day
(default .9, carrying-account threshold used only when the proxy's own thresholds cannot be
read), pool_remaining (.1, mean remaining
weekly capacity across non-stale Claude readings), silent_minutes
(60), stale_minutes (120), persist_polls (2), budget_seconds (24), carrying_reset_hours (6),
carrying_pool_floor (.4), working_ceiling_multiple (6), external_wait_ceiling_hours (24),
queue_depth (30), queue_age_days (14), done_grace_hours (2), exited_minutes (30), stuck_parked_minutes (30),
stuck_released_hours (3), and stuck_orphan_hours (24), plus the objects top_stream (below) and
queue_depth_homes (a home name to its own queue_depth limit; a home not named keeps queue_depth).
cpa-usage-host selects local
or SSH quota reads, as in dispatch resolution. A missing host uses local CLI.
Each Claude account's carrying threshold comes from the proxy config's routing.quota-threshold
(default 100) and routing.quota-thresholds (per lower-cased account email), percent values read on
the same host as the quota reads from ~/.config/cli-proxy-api/config.yaml (~ is that host's
home). Only those routing keys are extracted, on the host, and
nothing else of that secret-bearing file is returned, logged or stored. Unreadable or invalid, the
seven_day setting is the fallback and the alarm text says so.
Both readers share FM_CHECK_TIMEOUT (default 30); budget must leave 5 seconds.
Secondmate inventory reads published home summaries (bounded remote reads fall
back to the parent cache); the remote reads run concurrently, each capped at REMOTE_READ_SECONDS or half
the budget left, so the serial cost of one fm-on staging per home (about 3 seconds each) cannot spend the
budget the later readers need (FLEET-292); no full fleet snapshot runs here. A remote summary older than
stale_minutes whose counts show no work in flight, no active child and no held child (open decisions, which
count captain holds, wait on the captain and are not work, FLEET-331) belongs to an idle home that runs no watcher cycle, so the alarm
asks that home to republish its own summary, detached (fm-home-summary-refresh.sh --detach; a home on this
machine runs it in place with FM_HOME set), and keeps the old summary for this poll, also when the live read timed
out and the stale parent cache stood in for it, but not when the home was unreachable (exit 255); the refresh
calls share REFRESH_BUDGET_SECONDS, each capped at REFRESH_SECONDS, so they cannot starve later readers; persist_polls lets the next poll read the fresh one
before the finding alarms. A stale summary from a home doing work is never refreshed here. Unreachable homes
without usable cached inventory are recorded quietly as not_collected.
Partial child observations retain independently complete in-flight counts;
other incomplete inventories alert with their reason, but only after the same
inventory finding appears in persist_polls consecutive polls of a channel, so
an item missing on one poll and back on the next raises nothing.
Recent malformed lines in the parent channel count as activity for the silence
check; a line without its own time counts from the poll that first saw it. So does the last write to a held
child's task status file (child_status_ages). An uninterrupted run of malformed lines raises one finding naming its
first line's time when known, and a well-formed line ends the run.
The timer's needs-decision line carries a [cause=...] tag (bin/fm-classify-lib.sh
status_line_cause owns the vocabulary): decision for quota pressure, tool for an
unreadable reader or inventory. A silent secondmate is external: a paused wait line
naming the secondmate and an `until` recheck time stale_minutes ahead, not a question.
A wait still silent at its recheck time is re-emitted once, on the next timer poll, as
needs-decision [cause=external] naming the secondmate, how long it has been down and
the recovery it was expected by, even when its home is unreadable by then; it
resolves when the condition clears.
A secondmate whose own latest line is `working`, or `paused` with no `until` time, younger than
working_ceiling_multiple (6) times silent_minutes, or `paused` with an `until` time less than
silent_minutes past, while it holds work (in flight, an active child or a parked child; a queued backlog item that is merely held is not work), has asked main
nothing open (a `needs-decision [key=merge-handoff-<n>]` whose text starts `[handoff=<home>]`, or a `blocked` one whose text starts `[handoff=<home>] <url> is ready to merge`, is not a question to main), and has no status-source ask (one on a task it also holds as a captain-hold row,
or, under a `paused` line whose `until` time is not more than silent_minutes past, one from a child whose
endpoint state is parked, does not count) and a complete decision list, is working a long task and
is not silent either. A `paused [cause=external]` line with no `until` time is a declared wait
that counts instead while younger than external_wait_ceiling_hours (24), then alarms again; only an
`until <YYYY-MM-DDTHH:MMZ>` token, or a `[until=<YYYY-MM-DDTHH:MMZ>]` tag before the first colon, is read as its `until` time, never a date-only phrase.
A secondmate waiting on an open captain decision is healthy waiting and is never silent: no
open decision row has source status unless the mate also holds that task id as a captain-hold row
(no child is asking it anything), its
decision list is complete and holds at least one captain-hold row, and its summary is valid or its
only invalidity is kind child_current_unavailable. Its in-flight count need not be covered by held
or parked work then, and a live worker beside the hold does not change that. Any status-source ask
on a task with no captain-hold row of the same id, a truncated decision list, any other
invalidity kind, or in-flight work with no open captain decision still alarms. A child ask on a
task the mate holds for the captain is suppressed for as long as that hold is open, including a
later, unrelated ask from the same child.
A blocked line never exempts, except an open merge handoff (`blocked [key=merge-handoff-<n>]` whose text starts `[handoff=<home>] <url> is ready to merge`), a latest `blocked [cause=external] [dep=pr/<owner>/<repo>/<n>]` line that is the only open decision, with no child asking, while that PR is open (read once per PR per poll through `gh pr view`, 5 s; merged, closed or unreadable keeps the check), and except that a mate's own paused line carrying the same key covers the open blocked decisions under that key (a [handoff= ask or a different key still counts), and only while the pause's until time holds.
A secondmate whose own latest line is a needs-decision with no resolved line for its key is parked
on an answer and is never silent, whatever the key names, unless a child is asking it something.
A secondmate whose every in-flight item (not waiting on merge) is a non-secondmate child
endpoint named by the key of the mate's own open needs-decision (the item id, or
captain-hold-<id>-<n>) is waiting on the captain too. A blocked line never exempts, and a
truncated endpoint list or one uncovered in-flight item keeps the silence check live.
A stale account whose newest two reads in the collector's `quota` table were HTTP 401 or 403 raises
relogin:<account> instead of stale:<account>, worded "sign-in token rejected: <account> needs a re-login (a
Lee step)", cause credential; it keeps the same key until a read succeeds, and an unreadable status table
keeps an existing relogin: call rather than downgrading it. Missing reads keep stale:.
The Claude quota context line shows the proxy's view: the accounts serving now (successful Claude
traffic in the last 15 minutes, from `cpa-usage-axi models --hours 0.25`), pooled 7d headroom across
non-stale accounts, and accounts at or above their own proxy threshold labelled rotated out. A
carrying account (successful traffic in the last 60 minutes) at or above its own threshold raises a
quota decision only when no non-stale account below its own threshold is serving, and only after
the finding persists for persist_polls polls (traffic failed to move); once the proxy has rotated,
nothing needs the captain. The line is appended only to
cards whose alarms include a quota alarm (quota:, stale:, relogin:, pool, ignored:, quota-read); on other
alarms it is left off.
A carrying-account finding alarms once. While its weekly reset is within carrying_reset_hours
and mean remaining weekly capacity across non-stale readings stays above carrying_pool_floor,
later polls neither repeat it nor list it on other alarms. It re-alerts when either condition
stops holding, and the pool-near-empty alarm is unaffected.
Registry and summary inputs are bounded at 64/256 KiB.
Queue alarms: a secondmate summary whose counts.queued_unheld exceeds its home's limit (queue_depth_homes
entry, else queue_depth) raises
queue-depth:<mate>, and whose counts.queued_oldest_since is more than queue_age_days old raises
queue-age:<mate>, each named after the home and pointing at bin/fm-backlog-reconcile.py. Held queued
rows are not counted, a summary without those counts raises nothing, and a home with nothing but a
queue is still checked (the check runs before the idle-home exit).
A queue finding is a report for its home, never a question for the captain: it is not part of the
alarm set. The timer writes one `working [key=queue-depth-<mate>]` (or queue-age) line and sends the
same text to that home through fm-send.sh, again only when its band is higher (each 10 unheld items,
each 7 days of oldest age). An improved finding sends nothing, and a cleared one writes one resolved line.
Parent-channel age uses the shared classifier, excluding parent appends.
One alert per condition/reset window, rearmed on clear. check and timer share a
locked record, but independent delivery receipts, so a check cannot consume the
timer's Captain's Log notification. timer requires config/fleet-ledger enabled.
arm registers the private check shim. timer-files only writes scheduler files;
it never loads or starts a scheduler. See docs/configuration.md for installation.
Orphaned build and test processes: each poll also scans this host's own process table, read-only,
and never stops anything. A process counts when it is a dotnet build or test process (dotnet running
MSBuild or VBCSCompiler, MSBuild, VBCSCompiler, testhost), node running vitest, jest or playwright,
or a browser started by Playwright (its ms-playwright cache or playwright_*dev_profile directory),
its parent is PID 1 or its session leader is gone, and it is older than orphan_proc_hours (3). A
change in that count is announced once per channel: check prints one line, timer appends a
`working [key=orphan-procs-<host>]` line with the count, resident memory and oldest age, and a
`resolved` line with the same key once the count is back to zero. An unreadable process table
keeps the previous state. FM_ORPHAN_PS replaces the ps command (tests).
PR drain: each poll also reads the drain state of every clone under the home's projects/
(bin/fm-pr-drain.py owns the state, inside the same reader budget) and announces only a change
from what that channel last announced, so repeated polls in one state stay quiet and an unknown
read keeps the previous state. The state is already hysteretic (on at the start point, off only at
the lift point), so a notice marks a real switch; the notice wording reads both points from
bin/fm-pr-drain.py thresholds. Each clone gets an equal share of the budget left, and a clone whose
read failed or found GitHub unreadable is named at the end of the timer's RUN-RESULT summary. check prints one line per change, which reaches main as its check
wake; timer appends a `working [key=pr-drain-<owner>-<repo>]` line on drain-on and a `resolved`
line with the same key on drain-off to state/fleet-alarm.status, each asking main to relay the
change to every home as a notice with no corr and no reply expected (FLEET-662; the line carries the relay text, with the live
count and bounds, so a home with no parked ship work for that repository posts nothing). The drain-off line names the count
that released the latch, from bin/fm-pr-drain.py crossing (the read that flipped the drain record records its own count and
time; FLEET-789), apart from the count now, because a poll can see the count back above the lift point after a release
between polls; with no such record, or one older than the alarm's first on read of that drain, it names the lift point and says
the release count was not recorded.
/tmp file quota (FLEET-662): when config/tmp-quota-limit holds the machine's per-user /tmp file limit (one positive integer;
no file, no check), each poll reads `df --output=iused /tmp` (the inode count, one statfs, never a walk of /tmp; GNU df rejects
`-i` together with `--output`, and a host whose df fails keeps the previous state) and announces only a change: one line when the count reaches 60% of the limit and one
when it falls back below, so a machine at the limit is reported once per episode. check prints the line, timer appends a
`working [key=tmp-quota-<host>]` line and a `resolved` line with the same key. Each machine runs its own alarm with its own
limit file. FM_TMP_DF replaces the df command (tests).
Herdr mate workspaces (FLEET-325): each poll checks that every fleet machine has a visible Herdr workspace running its
mate, in one tab: the firstmate instance on this machine, and on every other host in data/secondmates.md a
secondmate that is not an office (data/offices.md); one such mate per host is enough. Machines and homes come from the registry,
none is listed here. The mate's workspace is the one holding an agent whose working directory is the mate's home, whatever the
workspace label. bin/fm-herdr-workspaces.sh reads the lists, locally and, with one fm-on ssh per host in parallel with the other
readers, on each remote, whatever backend the home resolves to. A machine where no expected mate has a one-tab workspace raises
herdr-mate:<host>; a host that does not answer (exit 255) raises herdr-mate-unreachable:<host> (cause external), and one without
Herdr, or that answers unreadably, raises herdr-mate-unread:<host>. They persist for persist_polls polls like inventory findings.
Nothing is created or closed.
Finished child workspaces (FLEET-531, standing guard for "close terminal sessions that are finished"): the same read also returns each
machine's child-workspace ownership (bin/fm-herdr-workspaces.sh), so no second ssh runs. A child workspace is one labelled
"└ <task> · p:<22-char token>". The journal token identifies the owner. With no matching journal, a task record can identify the owner
by the workspace ID and task label in the current session. A child is reported once per change (key stray:<host>:<token>) when its
agent has exited (workspace agent_status unknown, or no agent in the workspace, which covers a bare shell) for more than
exited_minutes (30, config/fleet-alarm.json) counted from the first
poll that saw it exited (Herdr lists no exit time; the clock is kept in the alarm's own state, a poll that sees an agent alive clears
it, and a host not read, or whose reader returns no children list yet, keeps it and is not judged), or when its task has no meta left in the owning home (torn down) or the home's summary lists it as
landed, seen on persist_polls consecutive polls. An owning task's open paused wait suppresses the report while the exit clock
continues to run. agent_status done is a finished turn of a live agent and is never exited. An exited child with no matching journal
or task record is reported as an unowned leftover, unless its label's task names exactly one task record on that host whose
declared wait is paused (label_wait, FLEET-577): that suppresses the report only and never makes the label an owner. The check prints the line (main's wake) and the timer appends
`working [key=stray-<host>-<token>]` (resolved when it clears) and
sends the same text to the owning home through fm-send.sh fm-<registry id, an office included> (the queue-report path; the home is matched to data/secondmates.md
by its path), best-effort. Nothing is closed or changed; bin/fm-herdr-session-cleanup.sh stays the closer.
CI slots: a clone whose project declares S in config/ci-slots (bin/fm-project-mode.sh --ci-slots; bin/fm-project-capacity-lib.sh
owns the file) has its open PR count P read with `bin/fm-pr-drain.py open` and announced the same way, a change only: the timer
appends `working [key=ci-slots-over-<owner>-<repo>]` when P > S and a `resolved` line with that key when P <= S again, each
naming P and S; check prints one line per change. A clone with no S, or whose slots or count cannot be read, is skipped quietly.
Branch cap: a clone the PR drain lists (config/pr-drain-projects) has its working branches (open PRs, parked no-PR branches and
ships in flight, across every home; bin/fm-branch-cap.sh and bin/fm-project-capacity-lib.sh own the count) compared with twice the
PR cap (bin/fm-pr-drain.py branch-cap), announced the same way, a change only: the timer appends `working [key=branch-cap-<owner>-<repo>]`
when the count reaches the cap and a `resolved` line with that key when it is under it again, each naming the count, its three parts
and the cap; check prints one line per change. A count with an unread source below the cap keeps the previous state.
A project with a reservation (config/branch-stream-reserve) also shows the split bin/fm-branch-cap.sh reports, `<s> stream, <ns> non-stream`
(`<s>+` when a brief could not be read), after the count in the run result and after the three parts in each announcement; the
announcement rules above are unchanged.
Stuck branches (FLEET-547; Lee, main chat, 2026-12-08T09:32Z: "We shouldn't have any branches with code that just sit there forever
and never make it into staging."): the alarm lives here because this timer already reads the drain count and the branch-cap rows, so
no second watcher runs. For a clone the PR drain lists, bin/fm-branch-cap.sh --rows names each parked or in-flight branch and the
home task that holds it, bin/fm-pr-drain.py branches-ahead lists the remote branches ahead of staging with no open PR (landing/
vehicles, staging and the default branch left out), and the eligible count comes from the same drain read. Three conditions:
(a) a repository has a free PR place unused for more than stuck_parked_minutes (30). Free places are the opener's ceiling
(the drain threshold, half the branch cap, minus 1) minus the eligible PR count and minus the inflight rows, never below 0, and none while the drain is on (it lifts only at its lift point). Each place starts aging when a complete poll first sees it free. A Navigator
release between complete polls can account for a newly observed place. A place a release used is free again from the time of
a later returned or expired record for that branch. It is retired once a branches-ahead read newer than the release no longer
lists the branch and no home holds it, unless that read shows no open PR for the branch and the release is its latest record and
younger than stuck_released_hours (a released branch still running pre-PR checks is unpushed, so it keeps its place until its PR
opens or the release ends); a place the count still shows free then starts a new clock. Overdue places count only up
to the parked branches that could still be released (not scratch, not excluded, latest action not released), and each place
ages from the later of its own start and the first complete poll that saw such a branch since none could be released. The
repository finding clears when no place is overdue.
(b) a branch ahead of staging with no open PR has a latest Navigator action of released older than stuck_released_hours (3).
(c) a branch ahead of staging has no owning home and no open PR for more than stuck_orphan_hours (24), measured from the first
complete poll that saw it in that state. Screenshot and scratch branches and tasks in the Navigator's exclude.tsv raise no branch finding,
and a branch whose latest Navigator action is skipped (triaged and kept) raises no orphan finding.
The home registered as navigator in data/secondmates.md supplies data/parked-release/releases.tsv (override FM_PARKED_RELEASE_RECORD).
Its fields are epoch, UTC time, task, branch, action (released, returned, opened, expired, or skipped), and detail.
The sibling exclude.tsv has task and reason. The sibling stacks.tsv has task, branch and parent: a stack child whose parent branch is
owned or is the head of an open PR counts as owned (down a chain, in any row order), so it raises no orphan finding;
it routes like its parent, or to the Navigator when the parent is only an open PR head. Absent or unreadable files supply no records.
Failed or cut-short branch inventory reads freeze the findings and clocks for that repository. Reader failures raise the existing
stuck-read:<owner/repo> tool finding after persist_polls polls. Partial ownership reads are named in the timer's RUN-RESULT summary.
The branches-ahead reader runs last, reuses its answer for ten minutes, and trusts it for up to three hours if a refresh fails.
The timer appends one keyed working line when a finding opens and one resolved line when it clears. It sends newly opened findings
through fm-send.sh to each owning home, or to the Navigator for free places and orphans. The status line records each finding,
including branches held by the home running the timer. The first timer poll also resolves any open legacy stuck-parked keys.
Check prints new findings. This alarm opens no PRs.
Top stream (FLEET-697; Lee, main chat, 2026-12-13 about 16:00Z: "the whole idea behind everything we've been doing is to try to
make sure we have a functional priority system, and it seems that the fleet has been ignoring those efforts."): config/fleet-alarm.json
may carry one object, top_stream, naming Lee's number-one stream: name (text in the findings), home (its owning home's id in
data/secondmates.md) and the matcher, id_prefixes (list; a row whose id starts with one belongs) and/or band_pattern (a Python regex
searched in the row's `band:` body line); at least one matcher is required, unknown keys or a bad regex raise the config alarm.
Absent, the check is off. It reads the home's summary `stream` rows (bin/fm-fleet-snapshot.sh owns them: every in-flight or queued
row with its band, startable and live flags), inside the same summary read, so no second watcher runs. Two findings reach main as
decisions, persist_polls polls each like inventory findings:
top-stream-empty:<home> - no stream row is live (in flight with a not-done child whose endpoint exists or could not be read) and no stream row is queued
(a held queued row still counts as queued); top-stream-jumped:<home> - a row outside the stream moved to in flight since the
previous poll of this channel while a startable stream row (queued, no hold, no unresolved blocker, no hold-until after today)
was queued in both polls; a row that is a scout or a secondmate, or declares a PR-drain class the start guard exempts
(TOP_STREAM_EXEMPT_CLASSES, shared with bin/fm-top-stream-guard.py), never counts as a jump. The first poll has no baseline and raises no jump; the jump stays open while that row is in flight and a
startable stream row waits, then resolves. A free-text `gate:` line is not a hold. A summary without stream rows (older producer),
with truncated or malformed rows, or a home missing from the registry raises top-stream-read:<home> (tool) and keeps any open
top-stream finding rather than resolving it.
Every timer poll also puts each clone's count in the RUN-RESULT summary (`; branch cap <owner/repo> <n>/<cap> (open=.. parked=.. in_flight=..)`, `+` after n when a source was unread), so the cap is visible below it too.
"""
import calendar
import csv
from concurrent.futures import ThreadPoolExecutor
import hashlib
from datetime import datetime, timedelta, timezone
from decimal import Decimal
import fcntl
import io
import json
import math
import os
from pathlib import Path
import plistlib
import re
import stat
import shlex
import subprocess
import sys
import tempfile
import time

BIN = Path(__file__).resolve().parent
sys.path.insert(0, str(BIN))
from fm_build_procs import is_build_or_test  # noqa: E402
HOME = Path(os.environ.get('FM_HOME', BIN.parent)).resolve()
STATE = Path(os.environ.get('FM_STATE_OVERRIDE', HOME / 'state'))
CONFIG = Path(os.environ.get('FM_CONFIG_OVERRIDE', HOME / 'config'))
ID = 'fleet-alarm'
# First matching prefix of a current alarm names the cause on the timer's needs-decision line.
CAUSES = (('quota:', 'decision'), ('pool', 'decision'), ('relogin:', 'credential'), ('silent:', 'external'), ('stale:', 'tool'),
          ('quota-read', 'tool'), ('mate-read', 'tool'), ('stuck-read', 'tool'), ('herdr-mate-unreachable', 'external'), ('config', 'tool'),
          ('top-stream-read', 'tool'), ('top-stream-', 'decision'))


# A queue finding is worse when its band is higher: each 10 unheld items, or each 7 days of oldest age.
QUEUE_DEPTH_BAND, QUEUE_AGE_BAND = 10, 7


def cause_of(alarms):
    return next((cause for prefix, cause in CAUSES if any(key.startswith(prefix) for key in alarms)), 'tool')


def is_inventory(key):
    # quota: carrying findings persist too, so the moment an account crosses its threshold
    # (before the proxy has moved traffic) raises nothing.
    return key == 'mate-read' or key.startswith(('mate-read:', 'quota:', 'herdr-mate', 'stuck-read:', 'top-stream-'))
# The branches-ahead list is re-read after this many seconds and trusted for this many when a refresh fails (see collect).
STUCK_AHEAD_REFRESH, STUCK_AHEAD_MAX_AGE = 600, 3 * 3600
SERVING_MINUTES = 15
QUOTA_PREFIX = 'Claude quota context (not an alarm; proxy view): '
SERVING_HOURS = str(SERVING_MINUTES / 60)
RETIRED_MINUTES = 7 * 24 * 60


# FLEET-292: one fm-on call costs about 3 s (remote job staging), so remote reads run in parallel under a
# fixed cap, and the idle-home refresh calls draw on one small shared allowance. A refresh cap of 3 s would
# kill a 3 s call before its detached job starts, so each refresh gets 5 s and the allowance covers two.
REMOTE_READ_SECONDS, REFRESH_SECONDS, REFRESH_BUDGET_SECONDS = 8, 5, 10


class ReaderUnavailable(ValueError):
    def __init__(self, returncode):
        super().__init__('reader unavailable or timed out')
        self.returncode = returncode


def run(argv, seconds):
    # Reuse the repository's process-tree timeout implementation on all platforms.
    result = subprocess.run(
        ['bash', '-c', '. "$1/fm-timeout-lib.sh"; shift; fm_run_timed "$@"',
         'fleet-alarm', str(BIN), str(seconds), *map(str, argv)],
        stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
        text=True, check=False)
    if result.returncode:
        raise ReaderUnavailable(result.returncode)
    return result.stdout


PROXY_CONFIG = '~/.config/cli-proxy-api/config.yaml'
# FLEET-345: runs on the cpa-usage host. Prints "<account> <status,status>" per Claude account: the HTTP status
# of its newest REJECT_READS quota reads, newest first, from the collector's own table. Never prints credentials.
REJECT_READS = 2
STATUS_READER = r"""
import os, sqlite3, sys
db = sqlite3.connect('file:' + os.path.expanduser('~/.local/share/cpa-usage/usage.db') + '?mode=ro', uri=True)
for (account,) in db.execute("SELECT DISTINCT account FROM quota WHERE provider = 'claude'").fetchall():
    rows = db.execute('SELECT status FROM quota WHERE account = ? ORDER BY ts DESC LIMIT ?',
                      (account, int(sys.argv[1]))).fetchall()
    print(account, ','.join(str(status) for (status,) in rows))
"""


def rejected_accounts(read, cpa, held):
    # Accounts whose newest REJECT_READS reads were all 401 or 403: the proxy's sign-in token is rejected.
    # An unreadable or missing database proves nothing new: accounts in held (already called for a re-login)
    # keep that call, and every other account keeps its "stale" wording.
    cmd = ['python3', '-I', '-c', STATUS_READER, str(REJECT_READS)]
    if cpa[0] == 'ssh':
        cmd = [*cpa[:-1], *(shlex.quote(a) for a in cmd)]
    try:
        text = read(cmd, 8)
    except (ValueError, OSError):
        return set(held)
    names = set()
    for line in text.splitlines():
        account, _, statuses = line.rpartition(' ')
        if account and statuses and all(status in ('401', '403') for status in statuses.split(',')):
            names.add(account)
    return names
# Runs on the proxy host. Prints only the routing threshold numbers, never any other config text.
PROXY_READER = r"""
import json, math, os, re, sys
def clean(text):
    return re.sub(r'\s+#.*$', '', text).strip().strip('"\'').strip()
rows = open(os.path.expanduser(sys.argv[1])).read().splitlines()
out = {'default': None, 'accounts': {}}
found = False
block = child = sub = acct = None
for row in rows:
    text = row.strip()
    if not text or text.startswith('#'):
        continue
    indent = len(row) - len(row.lstrip(' '))
    if indent == 0:
        block = 'routing' if clean(text) == 'routing:' else None
        found = found or block is not None
        child = sub = acct = None
        continue
    if block is None:
        continue
    key, _, value = text.partition(':')
    key, value = clean(key), clean(value)
    if child is None:
        child = indent
    if indent <= child:
        sub = acct = None
        if key == 'quota-thresholds':
            if value:
                sys.exit(5)
            sub = key
        elif key == 'quota-threshold' and value:
            out['default'] = float(value)
    elif sub:
        acct = indent if acct is None else acct
        if indent != acct or not value:
            sys.exit(5)
        out['accounts'][key.lower()] = float(value)
if not found:
    sys.exit(3)
for v in [out['default'], *out['accounts'].values()]:
    if v is not None and not (math.isfinite(v) and 0 < v <= 100):
        sys.exit(4)
print(json.dumps(out))
"""


def proxy_thresholds(text):
    data = json.loads(text)
    default = 100.0 if data['default'] is None else float(data['default'])
    accounts = {str(name).lower(): float(pct) / 100 for name, pct in data['accounts'].items()}
    return default / 100, accounts


TOP_STREAM_KEYS = {'name', 'home', 'id_prefixes', 'band_pattern'}
# The one list of what the top stream never holds back (FLEET-706): bin/fm-top-stream-guard.py refuses a fresh ship outside
# the stream unless it declares one of these PR-drain classes, and the top-stream-jumped finding below ignores a started row
# that is a scout or a secondmate (the guard never runs for those kinds) or declares one of them.
TOP_STREAM_EXEMPT_CLASSES = ('security', 'cve', 'restack', 'red-gate-fix', 'returned-pr-fix', 'review', 'lee-explicit',
                             'production-outage')
TOP_STREAM_EXEMPT_KINDS = ('scout', 'secondmate')


def top_stream_exempt(kind, drain_class):
    return kind in TOP_STREAM_EXEMPT_KINDS or drain_class in TOP_STREAM_EXEMPT_CLASSES


def top_stream_config(supplied):
    # None (absent) switches the top-stream alarm off. Otherwise name, home and at least one matcher are required.
    if supplied is None:
        return None
    if not isinstance(supplied, dict) or set(supplied) - TOP_STREAM_KEYS:
        raise ValueError('invalid top_stream configuration')
    name, home = supplied.get('name'), supplied.get('home')
    prefixes = supplied.get('id_prefixes', [])
    pattern = supplied.get('band_pattern')
    if (not isinstance(name, str) or not 0 < len(name) <= 60 or not isinstance(home, str)
            or not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9._-]*', home)
            or not isinstance(prefixes, list) or len(prefixes) > 20
            or any(not isinstance(p, str) or not 0 < len(p) <= 80 for p in prefixes)
            or (pattern is not None and (not isinstance(pattern, str) or not 0 < len(pattern) <= 200))
            or not (prefixes or pattern)):
        raise ValueError('invalid top_stream configuration')
    try:
        compiled = re.compile(pattern) if pattern else None
    except re.error as error:
        raise ValueError(f'invalid top_stream band_pattern: {error}') from error
    return {'name': name, 'home': home, 'id_prefixes': tuple(prefixes), 'band': compiled}


def top_stream_rows(summary):
    # The home summary's `stream` surface (bin/fm-fleet-snapshot.sh): every in-flight or queued row, or an error when
    # the producer predates it or cut it short, so a missing surface is never read as an empty stream.
    stream = summary.get('stream')
    if not isinstance(stream, dict) or not isinstance(stream.get('rows'), list) or type(stream.get('truncated')) is not bool:
        raise ValueError('home summary has no stream rows (its producer predates the top-stream alarm)')
    if stream['truncated']:
        raise ValueError('home summary stream rows are truncated')
    rows = stream['rows']
    for row in rows:
        if (not isinstance(row, dict) or not isinstance(row.get('id'), str) or row.get('state') not in ('in_flight', 'queued')
                or any(type(row.get(k)) is not bool for k in ('startable', 'live'))
                or not (row.get('band') is None or isinstance(row['band'], str))
                or any(not (row.get(k) is None or isinstance(row[k], str)) for k in ('kind', 'drain_class'))):
            raise ValueError('home summary stream rows are malformed')
    return rows


def top_stream_findings(name, summary, top, seen, now):
    # Two findings for the configured top stream in its owning home, from the summary's stream rows:
    # top-stream-empty (no live worker and no queued row) and top-stream-jumped (a row outside the stream moved to in
    # flight while a startable top row stayed queued). `seen` is this channel's memory for the home: the previous poll's
    # in-flight ids and startable top ids, and the jumps still open. The first poll has no baseline and raises no jump.
    findings = {}
    rows = top_stream_rows(summary)

    def in_stream(row):
        return (row['id'].startswith(top['id_prefixes'])
                or (top['band'] is not None and top['band'].search(row.get('band') or '') is not None))
    mine = [row for row in rows if in_stream(row)]
    if not any(row['live'] for row in mine) and not any(row['state'] == 'queued' for row in mine):
        findings['top-stream-empty:' + name] = (
            f"Top stream {top['name']} has no live worker and no queued row in {name} "
            f"({sum(row['state'] == 'in_flight' for row in mine)} in-flight rows without a live worker): "
            'the number-one stream is idle; queue its next rows or start one')
    # A scout, a secondmate or a row declaring an exempt PR-drain class is not a queue jump (top_stream_exempt); its id
    # still joins `inflight` below, so a later poll that finds it gone and back counts only a row that is not exempt.
    others_in = {row['id'] for row in rows if row['state'] == 'in_flight' and not in_stream(row)
                 and not top_stream_exempt(row.get('kind'), row.get('drain_class'))}
    waiting_now = {row['id'] for row in mine if row['startable']}
    previous = seen.get(name)
    jumped = {}
    if isinstance(previous, dict):
        jumped = {k: v for k, v in previous.get('jumped', {}).items() if k in others_in}
        if set(previous.get('top_queued', [])) & waiting_now:
            for row_id in sorted(others_in - set(previous.get('inflight', []))):
                jumped.setdefault(row_id, now)
    if not waiting_now:
        jumped = {}
    seen[name] = {'inflight': sorted(row['id'] for row in rows if row['state'] == 'in_flight'),
                  'top_queued': sorted(waiting_now), 'jumped': jumped}
    if jumped:
        started = ', '.join(sorted(jumped)[:5]) + (f' and {len(jumped) - 5} more' if len(jumped) > 5 else '')
        waiting = ', '.join(sorted(waiting_now)[:5]) + (f' and {len(waiting_now) - 5} more' if len(waiting_now) > 5 else '')
        findings['top-stream-jumped:' + name] = (
            f"Queue jumped in {name}: {started} started while top stream {top['name']} row(s) {waiting} "
            'wait queued and startable')
    return findings


def queue_depth_homes_config(supplied):
    # None (absent) means no per-home limits. Otherwise each key is a home name and each value a positive finite number.
    if supplied is None:
        return {}
    if (not isinstance(supplied, dict)
            or any(not isinstance(home, str) or not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9._-]*', home)
                   or type(limit) not in (int, float) or not math.isfinite(limit) or limit <= 0
                   for home, limit in supplied.items())):
        raise ValueError('invalid queue_depth_homes configuration')
    return dict(supplied)


def settings():
    values = dict(seven_day=.9, pool_remaining=.1, silent_minutes=60,
                  stale_minutes=120, persist_polls=2, budget_seconds=24,
                  carrying_reset_hours=6, carrying_pool_floor=.4,
                  working_ceiling_multiple=6, external_wait_ceiling_hours=24,
                  orphan_proc_hours=3, queue_depth=30, queue_age_days=14,
                  done_grace_hours=2, exited_minutes=30, stuck_parked_minutes=30,
                  stuck_released_hours=3, stuck_orphan_hours=24)
    path = CONFIG / 'fleet-alarm.json'
    top = None
    depth_homes = {}
    if path.exists():
        supplied = json.loads(path.read_text())
        if not isinstance(supplied, dict) or set(supplied) - set(values) - {'top_stream', 'queue_depth_homes'}:
            raise ValueError('unknown fleet-alarm configuration')
        top = top_stream_config(supplied.pop('top_stream', None))
        depth_homes = queue_depth_homes_config(supplied.pop('queue_depth_homes', None))
        values.update(supplied)
    for key, value in values.items():
        if type(value) not in (int, float) or not math.isfinite(value) or value <= 0:
            raise ValueError('invalid fleet-alarm configuration')
        if key in ('seven_day', 'pool_remaining', 'carrying_pool_floor') and value > 1:
            raise ValueError('quota thresholds must be fractions')
    tmp_quota_limit()
    values['top_stream'] = top
    values['queue_depth_homes'] = depth_homes
    if values['budget_seconds'] > float(os.environ.get('FM_CHECK_TIMEOUT', 30)) - 5:
        raise ValueError('budget_seconds must fit inside FM_CHECK_TIMEOUT minus 5')
    return values


def table(text, name):
    lines = text.splitlines()
    header = next((line for line in lines if line.startswith(name + '[')), None)
    if header is None:
        raise ValueError('no ' + name + ' header in quota reading')
    fields = header.split('{', 1)[1].split('}', 1)[0].split(',')
    return list(csv.DictReader(io.StringIO('\n'.join(
        line.strip() for line in lines[lines.index(header) + 1:]
        if line.startswith('  '))), fieldnames=fields))


def accounts(text):
    rows = table(text, 'accounts')
    claude = [row for row in rows if row.get('provider') == 'claude']
    if not claude:
        raise ValueError('no Claude quota readings')
    for row in claude:
        for field in ('used_7d', 'age_min'):
            if row[field] == '':
                row[field] = None
                continue
            row[field] = float(row[field])
            value = row[field]
            if not math.isfinite(value) or value < 0 or (field == 'used_7d' and value > 1):
                raise ValueError('invalid quota reading')
    return claude


def read_json(path, limit=262144):
    if path.is_symlink() or not path.is_file():
        raise ValueError('inventory is not a regular file')
    with path.open() as file:
        content = file.read(limit + 1)
    if len(content.encode()) > limit:
        raise ValueError('inventory exceeds byte limit')
    return json.loads(content)


def child_asking(summary, counts, parked_pause=False):
    # A child asking its second mate (a status-source row), or a decision list too short to tell.
    # A status-source ask on a task the mate also holds as a captain-hold row is the mate waiting
    # on the captain, so it is not the child asking the mate; row ids decide, never hold reasons.
    decisions = summary.get('decisions_open', [])
    if not isinstance(decisions, list) or counts['decisions_open'] > len(decisions):
        return True
    rows = [row for row in decisions if isinstance(row, dict)]
    held = {row.get('id') for row in rows if row.get('verb') == 'captain-hold'}
    if parked_pause:
        # The mate's own deciding line is a declared pause with its until time still ahead: a child the
        # summary's endpoints list as parked is waiting, so its status asks are not the child asking the
        # mate. A row whose endpoint is missing or in any other state still counts.
        endpoints = summary.get('endpoints', [])
        if isinstance(endpoints, list):
            held |= {row.get('id') for row in endpoints if isinstance(row, dict) and row.get('state') == 'parked'}
    return any(row.get('source') == 'status' and row.get('id') not in held for row in rows)


def waiting_on_captain(summary, counts):
    # No child is asking the mate anything and the complete decision list shows a filed captain
    # decision, so the mate has nothing to say until Lee answers. A live worker beside the hold
    # (usually working on or paused behind it) does not change that.
    invalidity = summary.get('invalidity')
    partial = isinstance(invalidity, dict) and invalidity.get('kind') == 'child_current_unavailable'
    if not (summary['valid'] or partial) or child_asking(summary, counts):
        return False
    return any(isinstance(row, dict) and row.get('verb') == 'captain-hold' for row in summary.get('decisions_open', []))


def waiting_on_open_ask(summary, counts, asks):
    # Every in-flight item the mate holds is waiting on Lee: the mate's own unanswered needs-decision
    # names it by key (the item id, or captain-hold-<id>-<n>). Items are the summary's non-secondmate
    # child endpoints, so a truncated endpoint list never exempts, and one uncovered in-flight item
    # keeps the silence check live. No child may be asking the mate.
    invalidity = summary.get('invalidity')
    partial = isinstance(invalidity, dict) and invalidity.get('kind') == 'child_current_unavailable'
    if not (summary['valid'] or partial) or child_asking(summary, counts):
        return False
    endpoints = summary.get('endpoints')
    if not isinstance(endpoints, list) or type(counts.get('endpoints')) is not int or counts['endpoints'] > len(endpoints):
        return False
    named = set(asks) | {match[1] for key in asks if (match := re.fullmatch(r'captain-hold-(.+)-[0-9]+', key))}
    merging = {row.get('id') for row in summary.get('waiting_on_merge', []) if isinstance(row, dict)}
    items = {row.get('id') for row in endpoints
             if isinstance(row, dict) and row.get('kind') and row.get('kind') != 'secondmate'}
    asked = (items & named) - merging
    return len(asked) >= (counts.get('in_flight', 0) - counts.get('waiting_on_merge', 0)
                          - counts.get('external_wait_in_flight', 0))


def held_terminal_complete(summary, counts):
    # An in-flight item whose child is done is complete when the mate holds that same task as a
    # captain-hold row: it is waiting on the captain's call, not a contradiction in the inventory.
    # Every id in the invalidity must be a done child with a captain-hold row, the decision list
    # must be complete, and endpoints (the structured child state) decide done; prose never does.
    invalidity = summary.get('invalidity')
    if not isinstance(invalidity, dict) or invalidity.get('kind') != 'terminal_in_flight':
        return False
    ids, decisions, endpoints = invalidity.get('ids'), summary.get('decisions_open'), summary.get('endpoints')
    if not (isinstance(ids, list) and ids and isinstance(decisions, list) and isinstance(endpoints, list)):
        return False
    if counts['decisions_open'] > len(decisions):
        return False
    held = {row.get('id') for row in decisions if isinstance(row, dict) and row.get('verb') == 'captain-hold'}
    done = {row.get('id') for row in endpoints if isinstance(row, dict) and row.get('state') == 'done'}
    return all(item in held and item in done for item in ids)


def done_in_grace(summary, counts, cfg):
    # FLEET-171: a done child reports before its merge and clean-up, so an in-flight item whose child
    # is done is normal work, not an inventory fault. Returns None when the invalidity is anything else,
    # else the (id, age seconds) pairs past done_grace_hours; the endpoint's age_seconds counts from its
    # done line to generated_epoch, and a done child with no known done time is inside the grace period.
    invalidity = summary.get('invalidity')
    if not isinstance(invalidity, dict) or invalidity.get('kind') != 'terminal_in_flight':
        return None
    ids, endpoints = invalidity.get('ids'), summary.get('endpoints')
    if not (isinstance(ids, list) and ids and isinstance(endpoints, list)) or counts['endpoints'] > len(endpoints):
        return None
    ages = {row.get('id'): row.get('age_seconds') for row in endpoints
            if isinstance(row, dict) and row.get('state') == 'done'}
    if not all(item in ages and (ages[item] is None or (type(ages[item]) in (int, float)
                                                        and math.isfinite(ages[item]) and ages[item] >= 0))
               for item in ids):
        return None
    since = max(0, time.time() - summary['generated_epoch'])
    return [(item, ages[item] + since) for item in ids
            if ages[item] is not None and ages[item] + since >= cfg['done_grace_hours'] * 3600]


def summary_stale(summary, cfg):
    # True when the summary carries no usable generated_epoch or it is older than stale_minutes.
    generated = summary.get('generated_epoch') if isinstance(summary, dict) else None
    return (type(generated) not in (int, float) or not math.isfinite(generated)
            or generated < 0 or max(0, time.time() - generated) >= cfg['stale_minutes'] * 60)


def dep_pr_open(dep, read, cache):
    # True only when gh reads the PR <owner>/<repo>/<number> as OPEN; any failure reads as not open.
    # One read per PR per poll: the cache holds the verdict, failures included.
    if dep not in cache:
        owner, repo, number = dep.split('/')
        try:
            state = read(['gh', 'pr', 'view', number, '--repo', f'{owner}/{repo}', '--json', 'state',
                          '--jq', '.state'], 1, 5).strip()
        except (ValueError, OSError):
            state = ''
        cache[dep] = state == 'OPEN'
    return cache[dep]


def work_counts(summary, counts):
    # [in flight not waiting, active children, open decisions, held work] from the summary's counts.
    if not isinstance(counts, dict):
        raise ValueError('invalid work counts')
    work = [counts.get('in_flight', 0), counts['active_children'], counts['decisions_open'], counts['holds']]
    if any(type(n) is not int or n < 0 for n in work):
        raise ValueError('invalid work counts')
    work[3] = held_work(summary, counts)
    # A done child with a recorded PR is waiting on merge, not silent work.
    waiting = counts.get('waiting_on_merge', 0)
    if type(waiting) is not int or waiting < 0:
        raise ValueError('invalid work counts')
    # A held in-flight item with no child that declares an external wait (not past its
    # hold-until) is waiting, not silent work.
    external = counts.get('external_wait_in_flight', 0)
    if type(external) is not int or external < 0:
        raise ValueError('invalid work counts')
    # An in-flight item in a declared wait whose until time is still ahead is waiting too; the
    # snapshot counts only waits not yet due and each in-flight item in at most one wait count, so the
    # waits together never exceed the in-flight items.
    dated, dated_child = dated_waits(counts)
    if waiting + external + dated > work[0] or dated_child > dated:
        raise ValueError('invalid work counts')
    work[0] = max(0, work[0] - waiting - external - dated)
    return work


def dated_waits(counts):
    # [in-flight items in a dated wait, the paused-child subset] from the summary's counts; an
    # older summary without the fields has none.
    dated = [counts.get('dated_wait_in_flight', 0), counts.get('dated_wait_child_holds', 0)]
    if any(type(n) is not int or n < 0 for n in dated):
        raise ValueError('invalid work counts')
    return dated


def idle_summary(summary):
    # No work in flight, no active child and no held child; unreadable counts are never idle. Open
    # decisions, which count captain holds, wait on the captain, they are not work, and a home that only
    # waits runs no watcher cycle to republish its summary (FLEET-331).
    try:
        work = work_counts(summary, summary['counts'])
        return not work[0] and not work[1] and not work[3]
    except (ValueError, KeyError, TypeError):
        return False


def held_work(summary, counts):
    # Held work is a parked, paused or blocked child (a child-state hold row). A queued backlog item
    # that is merely held (time, load, external, parked) is nothing under way, and an in-flight item is
    # already counted by in_flight. The summary's untruncated counts.child_holds is the held work, so a
    # holds array capped below counts.holds cannot hide a child hold or turn backlog rows into one.
    # An older summary without it falls back: rows the summary truncated cannot be classified, so they count.
    child = counts.get('child_holds')
    if type(child) is int and 0 <= child <= counts['holds']:
        return max(0, child - dated_waits(counts)[1])
    rows = summary.get('holds', [])
    if not isinstance(rows, list):
        return counts['holds']
    backlog = sum(1 for row in rows if isinstance(row, dict) and row.get('source') == 'backlog')
    return max(0, counts['holds'] - backlog)


LIVE_ROWS = ('holds', 'queued', 'endpoints', 'active_children', 'waiting_on_merge')


def held_asks_only(summary, asks, open_count):
    # True when every open decision in the mate's status log is its own needs-decision for a captain hold
    # (captain-hold-<id>-<n>) whose id the summary still holds as a queued or held backlog row, lists as landed,
    # or no longer lists in any live row (holds, queued, endpoints, active_children, waiting_on_merge): a hold
    # released and closed with no resolved line stays open in the log (FLEET-659). The live rows are capped, so
    # absence proves the item settled only when every live list is as long as its untruncated counts value; a
    # missing or non-integer count, or a shorter list, proves nothing. The capped landed list is extra evidence only.
    counts = summary.get('counts') or {}
    lists = {key: summary.get(key, []) for key in LIVE_ROWS}
    complete = all(isinstance(rows, list) and type(counts.get(key)) is int and len(rows) == counts[key]
                   for key, rows in lists.items())
    live = {row.get('id') for rows in lists.values() if isinstance(rows, list) for row in rows if isinstance(row, dict)}
    held = {row.get('id') for key in ('holds', 'queued', 'landed') for row in (summary.get(key) or []) if isinstance(row, dict)}
    ids = [match[1] for key in asks if (match := re.fullmatch(r'captain-hold-(.+)-[0-9]+', key))]
    return (bool(asks) and len(ids) == len(asks) == open_count
            and all(i in held or (complete and i not in live) for i in ids))


def working_on_task(summary, counts, open_decisions, last_verb, paused_until, age, cfg, cause, plain_asks, covered_blocked='0'):
    # The mate's own latest line says it is working, or paused for work it still holds, and
    # nobody is waiting on it: a long task that reports sparingly, not a mate gone quiet. A
    # declared pause is quiet again once its clearing time is more than the silence window
    # past; an undated external wait once it is older than external_wait_ceiling_hours; any
    # other line once it is older than working_ceiling_multiple silence windows. A pause may sit
    # behind the mate's own plain needs-decision asks and behind blocked lines sharing its own key;
    # any other blocked line or a [handoff= ask still counts (an open merge handoff never reaches this count).
    waiting = int(open_decisions) - ((int(plain_asks) + int(covered_blocked)) if last_verb == 'paused' else 0)
    window = cfg['silent_minutes'] * 60
    pause_ahead = last_verb == 'paused' and bool(paused_until) and time.time() <= int(paused_until) + window
    if last_verb not in ('working', 'paused') or waiting != 0 or child_asking(summary, counts, pause_ahead):
        return False
    if not (counts.get('in_flight', 0) or counts['active_children'] or held_work(summary, counts)):
        return False
    if paused_until:
        return time.time() <= int(paused_until) + window
    ceiling = cfg['working_ceiling_multiple'] * window
    if last_verb == 'paused' and cause == 'external':
        ceiling = cfg['external_wait_ceiling_hours'] * 3600
    return age != 'null' and float(age) < ceiling


def queue_findings(name, counts, cfg):
    # Each value is (band, text): a report is worse only when its band is higher (see queue_reports).
    # Queue depth and age come from the summary's untruncated counts, never its bounded queued rows, and
    # count only unheld rows (a held row is waiting on something, not stale). An older producer that
    # sends neither field raises nothing; a malformed value is ignored rather than failing the poll.
    findings = {}
    unheld = counts.get('queued_unheld')
    limit = cfg['queue_depth_homes'].get(name, cfg['queue_depth'])
    if type(unheld) is int and unheld > limit:
        findings['queue-depth:' + name] = (unheld // QUEUE_DEPTH_BAND, f"Queue depth {unheld} unheld queued items in {name} "
                                           f"(limit {limit:g}); run bin/fm-backlog-reconcile.py there")
    oldest = counts.get('queued_oldest_since')
    if isinstance(oldest, str):
        try:
            days = (datetime.now().astimezone().date() - datetime.fromisoformat(oldest[:10]).date()).days
        except ValueError:
            return findings
        if days > cfg['queue_age_days']:
            findings['queue-age:' + name] = (days // QUEUE_AGE_BAND, f"Oldest unheld queued item {days} days old in {name} "
                                             f"(limit {cfg['queue_age_days']:g} days); run bin/fm-backlog-reconcile.py there")
    return findings


def child_status_ages(summary, home, host):
    # Seconds since each held child's task status file was last written: a child that posted lately shows
    # the mate is working through its children. A home on this machine is read directly (state/<child>.status
    # in the mate's home); a remote home's summary carries each endpoint row's status_write_epoch. A missing,
    # unsafe or unreadable file, or a summary without the field, adds nothing, so unreadable data never reads
    # as activity.
    ages = []
    if host:
        rows = summary.get('endpoints', [])
        for row in rows[:64] if isinstance(rows, list) else []:
            epoch = row.get('status_write_epoch') if isinstance(row, dict) else None
            if type(epoch) is int and epoch > 0:
                ages.append(time.time() - epoch)
        return ages
    ids = []
    for key in ('active_children', 'ships', 'endpoints'):
        rows = summary.get(key, [])
        if isinstance(rows, list):
            ids += [row['id'] for row in rows[:64] if isinstance(row, dict) and isinstance(row.get('id'), str)]
    for child in dict.fromkeys(ids):
        if not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9._-]*', child):
            continue
        try:
            info = (Path(home) / 'state' / (child + '.status')).lstat()
        except OSError:
            continue
        if stat.S_ISREG(info.st_mode):
            ages.append(time.time() - info.st_mtime)
    return ages


def mate_findings(read, cfg, not_collected, malformed_seen, top_seen=None):
    findings = {}
    first_seen = {}
    top = cfg.get('top_stream')
    top_seen = {} if top_seen is None else top_seen
    for stale in [home for home in top_seen if not top or home != top['home']]:
        del top_seen[stale]
    registry = Path(os.environ.get('FM_DATA_OVERRIDE', HOME / 'data')) / 'secondmates.md'
    if not registry.exists():
        if top:
            findings['top-stream-read:' + top['home']] = (
                f"Top stream {top['name']} cannot be checked: no secondmate registry lists its home {top['home']}")
        return findings
    if registry.is_symlink() or not registry.is_file() or registry.stat().st_size > 65536:
        raise ValueError('unsafe or oversized secondmate registry')
    # The shared parser owns the registry grammar and recognizes status verbs.
    now = int(time.time())
    roster = read(['bash', '-c', r'''
. "$1/fm-secondmate-registry-lib.sh"
. "$1/fm-classify-lib.sh"
has_state() {
  local status_verb
  case "$1" in *:*) ;; *) return 1 ;; esac
  status_line_verb "$1" status_verb
  case "$status_verb" in ack|reply) return 0 ;; esac
  _fm_status_verb_recognized "$status_verb"
}

malformed_epoch() {
  local stamp prefix
  if _fm_status_at_epoch "$1" stamp; then
    printf '%s' "$stamp"
  else
    prefix=${1#"${1%%[![:space:]]*}"}
    prefix=${prefix%%[[:space:]]*}
    fm_utc_iso_to_epoch "${prefix%:}" || true
  fi
}

window=$(mktemp) || exit 1
norm=$(mktemp) || exit 1
authored=$(mktemp) || exit 1
trap 'rm -f "$window" "$norm" "$authored"' EXIT
while IFS= read -r line || [ -n "$line" ]; do
  case "$line" in
    "- "*)
      secondmate_registry_parse_line "$line" || exit 1
      id=$SECONDMATE_REGISTRY_ID
      # A [until=<YYYY-MM-DDTHH:MMZ>] tag carries colons that would end a line's tag head early and hide its
      # [at=] stamp. Read this mate's lines from a same-length copy with those colons written as dots; only
      # this check does, so every other stamp reader keeps the shared grammar.
      : > "$norm"
      if [ -f "$3/$id.status" ] && [ ! -L "$3/$id.status" ]; then
        LC_ALL=C sed -e 's/\[until=\([0-9]\{4\}-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]\):\([0-9][0-9]\):\([0-9][0-9]\)Z\]/[until=\1.\2.\3Z]/g' \
          -e 's/\[until=\([0-9]\{4\}-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]\):\([0-9][0-9]\)Z\]/[until=\1.\2Z]/g' \
          "$3/$id.status" > "$norm" || exit 1
      fi
      age=$(status_agent_event_age "$norm" "$3/$id.status" "$4") || exit 1
      : > "$window"
      if [ -f "$3/$id.status" ] && [ ! -L "$3/$id.status" ]; then
        size=$(LC_ALL=C wc -c < "$3/$id.status") || exit 1
        LC_ALL=C tail -c 65536 "$norm" | LC_ALL=C awk -v cut=$((size > 65536)) 'NR > cut' \
          | LC_ALL=C tail -n 200 > "$window" || exit 1
      fi
      line=$(status_agent_event_line "$norm" "$3/$id.status" "$4") || exit 1
      bad_start= bad_at= bad_activity= bad_ref=
      # Lines this home appended itself neither start nor end a malformed run.
      status_agent_authored_lines "$norm" "$3/$id.status" > "$authored" || exit 1
      last_nonblank=$(LC_ALL=C tail -n 1 "$authored") || exit 1
      last_no=${last_nonblank%%$'\t'*}
      last_nonblank=${last_nonblank#*$'\t'}
      if [ -n "$last_nonblank" ] && ! has_state "$last_nonblank"; then
        # Unlike the decision fold, a malformed run can begin before the bounded tail.
        while IFS= read -r entry; do
          lineno=${entry%%$'\t'*}
          entry=${entry#*$'\t'}
          if has_state "$entry"; then
            bad_start=
          elif [ -z "$bad_start" ]; then
            bad_start=$lineno
            first_bad=$entry
          fi
        done < "$authored"
        bad_at=$(malformed_epoch "$first_bad")
        bad_activity=$(malformed_epoch "$last_nonblank")
        # A line without an emission time is named by position and content; the alarm dates it when first seen.
        [ -n "$bad_activity" ] || bad_ref=$last_no:$(printf '%s' "$last_nonblank" | LC_ALL=C cksum | cut -d ' ' -f 1) || exit 1
      fi
      verb=$(status_line_verb "$line")
      state_age=$age
      # A plain informational done line does not end a declared pause: the most recent earlier
      # working, paused, blocked or needs-decision line decides, and only a paused one stands in.
      if [ "$verb" = done ]; then
        held=
        while IFS= read -r prior; do
          pverb=$(status_line_verb "$prior")
          case "$pverb" in working|paused|blocked|needs-decision) held=$prior ;; esac
        done < "$window"
        if [ -n "$held" ] && [ "$(status_line_verb "$held")" = paused ] && _fm_status_at_epoch "$held" held_at; then
          line=$held
          verb=paused
          state_age=$(( $4 - held_at )); [ "$state_age" -ge 0 ] || state_age=0
        fi
      fi
      raw_verb=$verb
      case "$verb" in working|paused) ;; *) verb=other ;; esac
      until=$(status_paused_until "$line" || true)
      # A paused line may also declare its recheck as a [until=<YYYY-MM-DDTHH:MMZ>] tag (dots in $line, see above).
      if [ -z "$until" ] && status_is_paused "$line"; then
        tag=$(printf '%s' "$line" | sed -n 's/^[^[:space:]:]*\(\([[:space:]]*\[[^]]*\]\)*\).*/\1/p' \
          | sed -n 's/.*\[until=\([0-9T.-]*Z\)\].*/\1/p' | head -1 | tr . :)
        [ -z "$tag" ] || until=$(fm_utc_iso_to_epoch "$tag" || true)
      fi
      cause=$(status_line_cause "$line")
      folded=$(status_open_decisions "$window" secondmate)
      # An external merge handoff ([handoff=<home>]) waits on another home, not on the captain or the mate going quiet, so it is not an unanswered decision here.
      open=$(printf '%s\n' "$folded" | status_drop_external_merge_handoffs | LC_ALL=C awk -F '\t' '$2 == "needs-decision" || $2 == "blocked"' | LC_ALL=C wc -l | tr -d ' ')
      asks=$(printf '%s\n' "$folded" | LC_ALL=C awk -F '\t' '$2 == "needs-decision" { printf "%s%s", sep, $1; sep = " " }')
      plain=$(printf '%s\n' "$folded" | LC_ALL=C awk -F '\t' '$2 == "needs-decision" && $3 !~ /^\[handoff=/' | LC_ALL=C wc -l | tr -d ' ')
      # The mate's own latest line is a needs-decision whose key is still open: it is parked on an answer.
      latest_ask=0
      if [ "$raw_verb" = needs-decision ] && key=$(_fm_decision_key "$line" "") && [ -n "$key" ] \
        && printf '%s\n' "$folded" | LC_ALL=C awk -F '\t' -v k="$key" '$1 == k && $2 == "needs-decision" { f = 1 } END { exit !f }'; then
        latest_ask=1
      fi
      # A dated paused line with a key covers the open blocked decisions under that same key: a later pause does not resolve them in the fold.
      covered=0
      if [ "$verb" = paused ] && [ -n "$until" ] && key=$(_fm_decision_key "$line" "") && [ -n "$key" ]; then
        covered=$(printf '%s\n' "$folded" | LC_ALL=C awk -F '\t' -v k="$key" '$1 == k && $2 == "blocked" && $3 !~ /^\[handoff=/' | LC_ALL=C wc -l | tr -d ' ')
      fi
      # A latest blocked [cause=external] line tagged [dep=pr/<owner>/<repo>/<n>] declares a wait on that PR.
      dep_pr=
      if [ "$raw_verb" = blocked ] && [ "$cause" = external ] && dep=$(status_line_dep "$line") && status_dep_pr_url "$dep" >/dev/null; then
        dep_pr=${dep#pr/}
      fi
      printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$id" "$SECONDMATE_REGISTRY_HOST" "$SECONDMATE_REGISTRY_HOME" "$age" "$open" "$verb" "$until" "$asks" "$cause" "$state_age" "$latest_ask" "$plain" "$covered" "$bad_start" "$bad_at" "$bad_activity" "$bad_ref" "$dep_pr"
      ;;
  esac
done < "$2"
''', 'fleet-alarm', BIN, registry, STATE, str(now)])
    seen = set()
    routes = list(csv.reader(io.StringIO(roster), delimiter='\t'))
    # The remote reads are independent, so they run together: serial, each spends a fm-on staging of
    # about 3 s and the later readers get nothing (FLEET-292). A failed read is kept for the loop below.
    remote_names = list(dict.fromkeys(row[0] for row in routes[:40] if row[1]
                                      and re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9._-]*', row[0])))

    def fetch(name):
        try:
            return read([BIN / 'fm-on.sh', name, 'fm-remote-file.sh', 'get', 'state/home-summary.json', '262144'],
                        2, REMOTE_READ_SECONDS)
        except ValueError as error:
            return error
    with ThreadPoolExecutor(max_workers=max(1, min(len(remote_names), 8))) as pool:
        prefetched = dict(zip(remote_names, pool.map(fetch, remote_names)))
    refresh_left = [REFRESH_BUDGET_SECONDS]
    dep_pr_state = {}

    def refresh_idle_home(argv):
        seconds = min(REFRESH_SECONDS, refresh_left[0])
        if seconds < 1:
            return
        started = time.monotonic()
        try:
            read(argv, 1, seconds)
        except ValueError:
            pass
        refresh_left[0] -= time.monotonic() - started
    for index, row in enumerate(routes):
        (name, host, home, age, open_decisions, last_verb, paused_until, asks, cause,
         state_age, latest_ask, plain_asks, covered_blocked, bad_start, bad_at, bad_activity, bad_ref, dep_pr) = row
        if not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9._-]*', name) or name in seen or not Path(home).is_absolute():
            raise ValueError('invalid or duplicate secondmate route')
        seen.add(name)
        if len(seen) > 40:
            raise ValueError('secondmate inventory incomplete: too many records')
        if bad_ref:
            prior = malformed_seen.get(name)
            first_seen[name] = prior if isinstance(prior, list) and prior[:1] == [bad_ref] else [bad_ref, now]
            bad_activity = str(first_seen[name][1])
        if bad_start:
            when = (datetime.fromtimestamp(int(bad_at), timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')
                    if bad_at and int(bad_at) <= now else 'unknown time')
            findings[f'malformed-status:{name}:{bad_start}'] = (
                f'Malformed status line in {name}: {name} at {when} (does not start with a state word)')
        if host:
            digest = hashlib.sha256(f'{name}\n{host}\n{home}\n'.encode()).hexdigest()
            cache = Path(os.environ.get('FM_SNAPSHOT_CACHE_DIR', STATE / 'secondmate-summary-cache'))
            path = cache / (digest + '.json')
        else:
            path = Path(home) / 'state/home-summary.json'
        remote_unavailable = False
        try:
            if host:
                unreachable = False
                try:
                    fetched = prefetched[name]
                    if isinstance(fetched, Exception):
                        raise fetched
                    summary = json.loads(fetched)
                except ReaderUnavailable as error:
                    remote_unavailable = error.returncode in (124, 137, 255)
                    if not remote_unavailable:
                        raise ValueError(f'remote summary reader failed with exit {error.returncode}') from error
                    unreachable = error.returncode == 255
                    summary = read_json(path)
                # FLEET-288: an idle home runs no watcher cycle, so nothing republishes its summary.
                # FLEET-292: the stale parent cache that stands in for a failed live read asks too.
                # The detached refresh returns at once; the next poll reads what it publishes.
                if not unreachable and summary_stale(summary, cfg) and idle_summary(summary):
                    refresh_idle_home([BIN / 'fm-on.sh', name, 'fm-home-summary-refresh.sh', '--detach'])
            else:
                summary = read_json(path)
                # FLEET-331: a home on this machine is never reached through fm-on, so it republishes in place.
                if summary_stale(summary, cfg) and idle_summary(summary):
                    refresh_idle_home(['env', f'FM_HOME={home}', BIN / 'fm-home-summary-refresh.sh', '--detach'])
            if (summary['schema'] != 'fm-secondmate-home-summary.v1'
                    or summary['hold_classifier_schema'] != 'fm-captain-hold-buckets.v1'
                    or summary['home'] != home or type(summary['valid']) is not bool):
                raise ValueError('invalid cached home summary')
            if summary_stale(summary, cfg):
                raise ValueError('cached home summary is stale or invalid')
            counts = summary['counts']
            work = work_counts(summary, counts)
            if not summary['valid'] and held_terminal_complete(summary, counts):
                summary = {**summary, 'valid': True, 'invalidity': None}
            overdue = None if summary['valid'] else done_in_grace(summary, counts, cfg)
            if overdue is not None:
                summary = {**summary, 'valid': True, 'invalidity': None}
                if overdue:
                    findings['done-uncleaned:' + name] = 'Done task not merged and cleaned up: ' + name + ': ' + ', '.join(
                        f'{item} done {int(age) // 3600}h{int(age) % 3600 // 60}m ago' for item, age in overdue)
            invalidity = summary.get('invalidity')
            partial_counts = (isinstance(invalidity, dict)
                              and invalidity.get('kind') == 'child_current_unavailable'
                              and 'in_flight' in counts)
            if not summary['valid'] and not partial_counts:
                reason = summary.get('reason')
                if not isinstance(reason, str) or not reason.strip():
                    reason = 'no completeness reason supplied'
                raise ValueError('home inventory incomplete: ' + reason[:500])
            # The fallback is usable; later local metadata errors must still alert.
            remote_unavailable = False
            findings.update(queue_findings(name, counts, cfg))
            if top and name == top['home']:
                try:
                    findings.update(top_stream_findings(name, summary, top, top_seen, now))
                except ValueError as error:
                    findings['top-stream-read:' + name] = f"Top stream {top['name']} cannot be checked in {name}: {error}"
            # A blocked line covered by the mate's own dated pause is not an open decision while that
            # pause holds (same window as working_on_task), so a mate with no work can still skip.
            pause_holds = (last_verb == 'paused' and bool(paused_until)
                           and time.time() <= int(paused_until) + cfg['silent_minutes'] * 60)
            effective_open = int(open_decisions) - (int(covered_blocked) if pause_holds else 0)
            if not any(work) and effective_open == 0:
                continue
            # No work in flight, no active, parked or paused child, and the summary counts no open decision: the
            # mate holds only queued backlog items. A needs-decision its status log still folds as open is then
            # the captain hold the mate re-held or settled (captain-hold-<id>-<n>, id still held, landed or in no
            # live row of the summary; see held_asks_only), not work that went quiet. Any other open line, or a
            # child asking the mate, still counts.
            if (not any(work) and counts.get('decisions_open') == 0 and not child_asking(summary, counts)
                    and held_asks_only(summary, asks.split(), effective_open)):
                continue
            if waiting_on_captain(summary, counts):
                continue
            if asks and work[0] and waiting_on_open_ask(summary, counts, asks.split()):
                continue
            # The mate's own latest line is an open needs-decision: it is parked on an answer, so its
            # silence is expected whatever the key names. A child asking the mate still counts. A
            # pause is covered by working_on_task below, even behind the mate's own plain asks, and
            # falls back to the ordinary check once past its until.
            if latest_ask == '1' and not child_asking(summary, counts):
                continue
            if working_on_task(summary, counts, open_decisions, last_verb, paused_until, state_age, cfg, cause, plain_asks, covered_blocked):
                continue
            # A blocked [cause=external] line waiting on an open PR is a declared wait, not silence, when it
            # is the mate's only open decision and no child is asking it. A PR that is merged, closed or
            # unreadable leaves the ordinary check in force.
            if (dep_pr and open_decisions == '1' and not child_asking(summary, counts)
                    and dep_pr_open(dep_pr, read, dep_pr_state)):
                continue
            ages = [] if age == 'null' else [float(age)]
            if bad_activity:
                ages.append(now - int(bad_activity))
            meta = STATE / (name + '.meta')
            if meta.exists():
                if meta.stat().st_size > 65536 or meta.is_symlink():
                    raise ValueError('unsafe or oversized task metadata')
                spawn = ''
                for line in meta.read_text().splitlines():
                    if line.startswith('spawn_gen='):
                        spawn = line.split('=', 1)[1]
                match = re.match(r'^s([0-9]+)(?:\.|$)', spawn)
                if match:
                    ages.append(time.time() - int(match[1]))
            ages += child_status_ages(summary, home, host)
            ages = [a for a in ages if math.isfinite(a) and a >= 0]
            if not ages or min(ages) > cfg['silent_minutes'] * 60:
                findings['silent:' + name] = f"Secondmate holding work silent over {cfg['silent_minutes']:g} minutes: {name}"
        except (ValueError, KeyError, TypeError, OSError) as error:
            if remote_unavailable:
                not_collected[name] = f'remote summary not collected: {error}'
            else:
                findings['mate-read:' + name] = f'Secondmate work inventory unavailable: {name}: {error}'
    malformed_seen.clear()
    malformed_seen.update(first_seen)
    if top and top['home'] not in seen:
        findings['top-stream-read:' + top['home']] = (
            f"Top stream {top['name']} cannot be checked: no secondmate registry lists its home {top['home']}")
    return findings


def etime_seconds(text):
    days, _, clock = text.rpartition('-')
    parts = [int(part) for part in clock.split(':')]
    while len(parts) < 3:
        parts.insert(0, 0)
    return int(days or 0) * 86400 + parts[0] * 3600 + parts[1] * 60 + parts[2]


def host_uptime():
    """Seconds since boot, or None when this host cannot say (FM_ORPHAN_UPTIME replaces it in tests)."""
    override = os.environ.get('FM_ORPHAN_UPTIME')
    if override is not None:
        try:
            return float(override)
        except ValueError:
            return None
    try:
        return float(Path('/proc/uptime').read_text().split()[0])
    except (OSError, ValueError, IndexError):
        pass
    try:
        out = subprocess.run(['sysctl', '-n', 'kern.boottime'], capture_output=True, text=True, check=False).stdout
        match = re.search(r'sec\s*=\s*([0-9]+)', out)
        return time.time() - int(match[1]) if match else None
    except OSError:
        return None


def orphan_scan(hours):
    """(count, rss_kib, oldest_seconds) of orphaned build or test processes; None when unreadable.

    A row older than the host has been up (plus slack) has an unreadable start time, which ps shows
    as an etime near 441 million days; it is skipped rather than counted as ancient."""
    for fields in ('pid=,ppid=,sid=,etime=,rss=,args=', 'pid=,ppid=,etime=,rss=,args='):
        result = subprocess.run([os.environ.get('FM_ORPHAN_PS', 'ps'), '-A', '-ww', '-o', fields],
                                capture_output=True, text=True, check=False)
        if result.returncode == 0:
            break
    else:
        return None
    has_sid = fields.startswith('pid=,ppid=,sid=')
    rows = []
    skip = 3 if has_sid else 2
    uptime = host_uptime()
    bound = None if uptime is None else uptime + 300
    for line in result.stdout.splitlines():
        parts = line.split(None, skip + 2)
        try:
            pid, ppid = int(parts[0]), int(parts[1])
            sid = int(parts[2]) if has_sid else None
            age, rss = etime_seconds(parts[skip]), int(parts[skip + 1])
            args = parts[skip + 2] if len(parts) > skip + 2 else ''
        except (ValueError, IndexError):
            continue
        if bound is not None and age > bound:
            continue
        rows.append((pid, ppid, sid, age, rss, args))
    alive = {row[0] for row in rows}
    found = [row for row in rows
             if row[3] >= hours * 3600 and is_build_or_test(row[5])
             and (row[1] == 1 or (row[2] is not None and row[2] > 1 and row[2] not in alive))]
    return len(found), sum(row[4] for row in found), max((row[3] for row in found), default=0)


def tmp_files_used():
    """Entries in use on /tmp (inodes, from one statfs); None when df cannot say."""
    try:
        result = subprocess.run([os.environ.get('FM_TMP_DF', 'df'), '--output=iused', '/tmp'],
                                capture_output=True, text=True, check=False, timeout=5)
    except (OSError, subprocess.SubprocessError):
        return None
    rows = result.stdout.split()
    if result.returncode != 0 or len(rows) != 2 or rows[0].lower() != 'iused' or not rows[1].isdigit():
        return None
    return int(rows[1])


def tmp_quota_limit():
    """The per-user /tmp file limit from config/tmp-quota-limit, or None when this machine has no such file."""
    path = CONFIG / 'tmp-quota-limit'
    if not path.exists():
        return None
    text = path.read_text().strip()
    if not text.isdigit() or int(text) <= 0:
        raise ValueError('invalid tmp-quota-limit configuration')
    return int(text)


def duration(seconds):
    days, rest = divmod(int(seconds), 86400)
    hours, rest = divmod(rest, 3600)
    return f'{days}d {hours}h' if days else f'{hours}h {rest // 60}m'


def orphan_change(announced, scan, hours, host):
    """(key, opens, text) when the orphan count differs from the last announced one, else None."""
    count, rss_kib, oldest = scan
    if count == announced:
        return None
    key = 'orphan-procs-' + (re.sub(r'[^a-z0-9]+', '-', host.lower()).strip('-') or 'host')
    if not count:
        return key, False, f'Orphaned build or test processes on {host} cleared'
    return key, True, (
        f'Orphaned build or test processes on {host}: {count} older than {hours:g}h '
        f'(parent is init or its session is gone), {rss_kib / 1048576:.1f} GiB resident, '
        f'oldest {duration(oldest)}; read-only, nothing was stopped')


def herdr_mates(read):
    # (id, host, home, office) of every registered secondmate, from the shared registry grammar; office is True
    # for an id listed in data/offices.md. An office is not its machine's mate, but it owns child workspaces.
    data = Path(os.environ.get('FM_DATA_OVERRIDE', HOME / 'data'))
    registry = data / 'secondmates.md'
    if not registry.exists():
        return []
    if registry.is_symlink() or not registry.is_file() or registry.stat().st_size > 65536:
        raise ValueError('unsafe or oversized secondmate registry')
    text = read(['bash', '-c', r'''
. "$1/fm-secondmate-registry-lib.sh"
offices=
[ ! -f "$3" ] || offices=$(sed -n 's/^- \([A-Za-z0-9._-]*\) - .*/\1/p' "$3")
while IFS= read -r line || [ -n "$line" ]; do
  case "$line" in
    "- "*)
      secondmate_registry_parse_line "$line" || continue
      office=0
      ! printf '%s\n' "$offices" | grep -qxF -- "$SECONDMATE_REGISTRY_ID" || office=1
      printf '%s\t%s\t%s\t%s\n' "$SECONDMATE_REGISTRY_ID" "$SECONDMATE_REGISTRY_HOST" "$SECONDMATE_REGISTRY_HOME" "$office"
      ;;
  esac
done < "$2"
''', 'fleet-alarm', BIN, registry, data / 'offices.md'])
    return [(*row[:3], row[3] == '1') for row in csv.reader(io.StringIO(text), delimiter='\t') if len(row) == 4
            and re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9._-]*', row[0])]


def herdr_probe(read, argv):
    # (exit code or None, parsed JSON or None): the code says why a probe produced no data.
    try:
        text = read(argv, 2, REMOTE_READ_SECONDS)
    except ReaderUnavailable as error:
        return error.returncode, None
    except ValueError:
        return -1, None
    try:
        data = json.loads(text)
    except ValueError:
        return -2, None
    if isinstance(data, dict) and isinstance(data.get('workspaces'), list) and isinstance(data.get('agents'), list):
        return None, data
    return -2, None


def herdr_start(read):
    # Starts one bounded probe of Herdr per machine, together with the other readers: the local
    # firstmate instance, and one remote secondmate per host, reached by the one ssh fm-on makes.
    here = os.uname().nodename.split('.')[0]
    plan = [(here, 'the firstmate instance', str(HOME), True, [BIN / 'fm-herdr-workspaces.sh'])]
    error = None
    owners = {}
    try:
        hosts = {}
        for name, host, home, office in herdr_mates(read):
            owners[(host or here, home.rstrip('/'))] = name
            if host and host != here and not office:
                hosts.setdefault(host, []).append((name, home))
        for host, mates in hosts.items():
            plan.append((host, mates, None, False, [BIN / 'fm-on.sh', mates[0][0], 'fm-herdr-workspaces.sh']))
    except (ValueError, OSError) as failure:
        error = f'{type(failure).__name__}: {failure}'
    pool = ThreadPoolExecutor(max_workers=max(1, min(len(plan), 8)))
    futures = [(item, pool.submit(herdr_probe, read, item[4])) for item in plan]
    return futures, error, pool, owners


def herdr_findings(started):
    # Every fleet machine needs a visible Herdr workspace running its mate (the firstmate instance here,
    # a secondmate elsewhere), in one tab; on a host with several secondmates one of them is enough. The
    # mate is the workspace holding an agent whose working directory is the mate's home. A machine that is
    # unreachable, has no Herdr, or answers unreadably is a finding of its own, never silence.
    futures, error, pool, _ = started
    findings = {}
    if error:
        findings['herdr-mate-unread:registry'] = f'Secondmate registry unreadable, so remote Herdr mate workspaces were not checked: {error}'
    for (where, who, home, local, _), future in futures:
        code, data = future.result()
        mates = [(f'the 2ndmate {name}', mate_home) for name, mate_home in who] if not local else [(who, home)]
        expected = ' or '.join(label for label, _ in mates)
        if data is None:
            if code == 255:
                findings[f'herdr-mate-unreachable:{where}'] = (
                    f'Cannot reach {where} over ssh, so its Herdr mate workspace ({expected}) was not checked')
            elif code == 4:
                findings[f'herdr-mate-unread:{where}'] = (
                    f'Herdr is not installed on {where} (herdr or jq missing), so no visible workspace runs {expected}')
            else:
                why = f'exit {code}' if code and code > 0 else 'unreadable output' if code == -2 else 'no time left'
                findings[f'herdr-mate-unread:{where}'] = f'Herdr workspaces on {where} could not be read to check {expected} ({why})'
            continue

        def at(path):
            path = str(path or '').rstrip('/')
            return str(Path(path).resolve()) if local and path else path
        found = []
        for label, mate_home in mates:
            wanted = mate_home.rstrip('/')
            held = {agent.get('workspace_id') for agent in data['agents']
                    if wanted in (at(agent.get('cwd')), at(agent.get('foreground_cwd')))}
            found += [(label, ws) for ws in data['workspaces'] if ws.get('workspace_id') in held]
        # Main's relay (corr 9851308852070880, 2026-11-30T14:30:41Z): "Also add a fleet check that alarms when a machine
        # has no visible mate (or firstmate on Slarti) workspace, or a mate workspace with more than one tab."
        if any(ws.get('tab_count') == 1 and isinstance(ws.get('tab_count'), int) for _, ws in found):
            continue
        if not found:
            homes = ', '.join(mate_home for _, mate_home in mates)
            findings[f'herdr-mate:{where}'] = f'No visible Herdr workspace runs {expected} on {where} (no agent in {homes})'
            continue
        label, ws = found[0]
        tabs = ws.get('tab_count')
        # The label is remote text: keep it to plain characters so it cannot add lines or markup to a status line.
        name = re.sub(r'[^A-Za-z0-9 ._:\[\]-]', '?', str(ws.get('label') or ws.get('workspace_id')))[:80]
        count = tabs if isinstance(tabs, int) else 'an unreadable number of'
        findings[f'herdr-mate:{where}'] = (
            f"Herdr workspace {name} for {label} on {where} has {count} tabs; it should have exactly one")
    pool.shutdown(wait=True)
    return findings


CHILD_LABEL = re.compile(r'└ (.+) · p:([A-Za-z0-9_-]{22})')


def herdr_strays(started):
    # FLEET-531: every child worker workspace ("└ <task> · p:<token>") on every machine read this poll, with who owns it
    # (the home with a matching journal or task record) and what is known about it. Returns (rows, hosts read
    # this poll); a row is {key, host, task, owner, target, exited, paused, reason}, where reason is 'torn-down' (no task
    # record left in the owning home), 'landed' (the home's summary lists the task as landed) or None. Nothing is closed.
    futures, _, _, owners = started
    rows, read_hosts = [], set()
    for (where, _, _, _, _), future in futures:
        code, data = future.result()
        if data is None or not isinstance(data.get('children'), list):
            # An unreadable host, or a host whose installed reader predates ownership (no children key) until its
            # checkout updates: owners are unknown there, so nothing on it is judged, never guessed unowned.
            continue
        read_hosts.add(where)
        children = [c for c in data['children'] if isinstance(c, dict)]
        live = {agent.get('workspace_id') for agent in data['agents']}
        for ws in data['workspaces']:
            match = CHILD_LABEL.fullmatch(str(ws.get('label') or ''))
            if not match:
                continue
            task, token = match.groups()
            workspace = ws.get('workspace_id')
            owned = [c for c in children if c.get('token') == token]
            if not owned and workspace:
                owned = [c for c in children if c.get('workspace_id') == workspace
                         and c.get('label_task') == task and c.get('record') is True]
            child = owned[0] if len(owned) == 1 else {}
            # Suppression only (FLEET-577): a label that names exactly one paused task record, with no journal or window
            # match, is a declared wait, not a finished stray. It gives no owner and no cleanup target.
            label_wait = not child and workspace and any(
                c.get('label_wait') is True and c.get('workspace_id') == workspace and c.get('label_task') == task
                for c in children)
            home = str(child.get('home') or '')
            row = {'key': f'stray:{where}:{token}', 'host': where, 'task': re.sub(r'[^A-Za-z0-9._-]', '?', task)[:60],
                   'owner': Path(home).name if home else None, 'reason': None,
                   'target': owners.get((where, home.rstrip('/'))) if home else None,
                   'paused': child.get('paused') is True or bool(label_wait),
                   'exited': ws.get('agent_status') == 'unknown' or workspace not in live}
            if child:
                if not child.get('record'):
                    row['reason'] = 'torn-down'
                elif child.get('landed'):
                    row['reason'] = 'landed'
            rows.append(row)
    return rows, read_hosts


def stray_findings(rows, read_hosts, first, seen, now, cfg):
    # Applies the exit clock (Herdr's list carries no exit time, so the first poll that sees a workspace exited starts it,
    # and a poll that sees it alive clears it) and returns {key: (why, text, target)}. `first` is updated in place; a
    # workspace on a host that was not read keeps its clock. A torn-down or landed workspace must persist for persist_polls
    # polls of this channel (`seen`, updated in place) before it is reported, so a task mid-spawn raises nothing.
    keys = {row['key'] for row in rows}
    for key in [k for k in first if k.split(':')[1] in read_hosts and k not in keys]:
        del first[key]
    found = {}
    for row in rows:
        key = row['key']
        if row['exited']:
            first.setdefault(key, now)
        else:
            first.pop(key, None)
        if row['paused']:
            seen.pop(key, None)
            continue
        why = row['reason']
        exited_for = now - first[key] if key in first else 0
        if not why and exited_for >= cfg['exited_minutes'] * 60:
            why = 'exited' if row['owner'] else 'unowned'
        seen[key] = seen.get(key, 0) + 1 if why in ('torn-down', 'landed') else 0
        if why in ('torn-down', 'landed') and seen[key] < cfg['persist_polls']:
            continue
        if not why:
            continue
        owner = f"owned by {row['owner']}" if row['owner'] else 'with no matching journal or task record (unowned leftover)'
        reason = {'torn-down': 'its task record is gone from its home (torn down)',
                  'landed': 'its task landed',
                  'exited': f"its agent has exited for {int(exited_for // 60)} minutes",
                  'unowned': f"its agent has exited for {int(exited_for // 60)} minutes"}[why]
        found[key] = (why, f"Finished Herdr workspace still open on {row['host']}: task {row['task']}, {owner}; {reason}; "
                           "its owning home should close it (bin/fm-herdr-session-cleanup.sh --finished-only)", row['target'])
    for key in [k for k in seen if k.split(':')[1] in read_hosts and k not in keys]:
        del seen[key]
    return found


# Screenshot and scratch branches are not code: a branch named like one never fires a branch-specific condition (FLEET-547;
# the same list as the Fleet work page, FLEET-549). This is the one list; prefixes match the start of the name, suffixes the end.
NON_CODE_PREFIXES = ('pr-assets/', 'shots/', 'screenshots/', 'pr-screenshots/', 'scratch/', 'tmp/', 'throwaway/', 'trial/',
                     'evidence/', 'ablation/', 'fm-scratch/')
NON_CODE_SUFFIXES = ('-screenshots', '-shots')


def non_code(branch):
    return branch.startswith(NON_CODE_PREFIXES) or branch.endswith(NON_CODE_SUFFIXES)


def navigator_records(home_ids):
    path = os.environ.get('FM_PARKED_RELEASE_RECORD')
    if not path:
        home = next((home for home, name in home_ids.items() if name == 'navigator'), None)
        if home is None:
            return [], set(), []
        path = Path(home) / 'data' / 'parked-release' / 'releases.tsv'
    path = Path(path)
    entries, excluded, stacks = [], set(), []
    try:
        if path.is_file() and not path.is_symlink():
            with path.open('rb') as handle:
                if handle.seek(max(0, path.stat().st_size - 262144)):
                    handle.readline()
                lines = handle.read().decode('utf-8', 'replace').splitlines()
            for line in lines:
                fields = line.split('\t')
                if len(fields) < 5 or not re.fullmatch(r'[0-9]{1,12}', fields[0]):
                    continue
                at, _, task, branch, action, *details = fields
                if task and branch and action in ('released', 'returned', 'opened', 'expired', 'skipped'):
                    entries.append((int(at), task, branch, action, details[0] if details else ''))
    except OSError:
        pass
    try:
        exclude = path.with_name('exclude.tsv')
        if exclude.is_file() and not exclude.is_symlink():
            excluded = {line.split('\t', 1)[0] for line in exclude.read_text().splitlines()}
    except (OSError, UnicodeError):
        pass
    try:
        stack_file = path.with_name('stacks.tsv')
        if stack_file.is_file() and not stack_file.is_symlink():
            for line in stack_file.read_text().splitlines():
                fields = line.split('\t')
                if len(fields) >= 3 and all(fields[:3]):
                    stacks.append(tuple(fields[:3]))
    except (OSError, UnicodeError):
        stacks = []
    return entries, excluded, stacks


def releases_by_repo(entries, observations, default_repo):
    # Journal rows have no repository column. Attribute a branch seen in only one
    # inventory there, and use the Navigator's PropertyCompass2 repository for vanished branches.
    inventories = {repo: set(obs['ahead'] or ()) | {branch for _, branch, _ in obs['rows'] or ()}
                   for repo, obs in observations.items()}
    grouped = {}
    for entry in entries:
        matches = [repo for repo, branches in inventories.items() if entry[2] in branches]
        repo = matches[0] if len(matches) == 1 else default_repo
        if repo is not None:
            grouped.setdefault(repo, []).append(entry)
    return grouped


def unused_places(state, free, entries, now, latest, gone):
    """Match each release to the oldest unused place that was free when it happened."""
    places = state.setdefault('free_places', [])
    observed = int(now)
    previous_poll = state.get('place_poll', observed)
    for place in places:
        if place[1]:
            at, _, branch = place[1]
            last = latest.get(branch)
            if last and last[0] > at and last[2] in ('released', 'returned', 'expired'):
                place[:] = [last[0], None]
    # A place whose branch left the no-PR inventory is retired. When PRs fill places between polls,
    # retire released places first, then the oldest unused ones.
    places[:] = [place for place in places if not (place[1] and gone(place[1][0], place[1][2]))]
    if len(places) > free:
        places[:] = sorted(places, key=lambda place: (not place[1], place[0]))[len(places) - free:]
    existing = len(places)
    places.extend([[observed, None] for _ in range(free - existing)])
    cursor_at, cursor_ids = state.get('release_cursor', [0, []])
    processed = {tuple(identity) for identity in cursor_ids}
    releases = sorted({(at, task, branch) for at, task, branch, action, _ in entries
                       if cursor_at <= at <= now and action == 'released'})
    for at, task, branch in releases:
        if at != cursor_at:
            cursor_at, processed = at, set()
        identity = (task, branch)
        if identity in processed:
            continue
        processed.add(identity)
        for index, place in enumerate(places):
            # A journal entry can confirm a new place before the alarm's next count read.
            available_since = place[0] if index < existing else previous_poll
            if available_since <= at and not place[1]:
                place[1] = [at, task, branch]
                break
    state['release_cursor'] = [cursor_at, sorted(processed)]
    state['place_poll'] = observed
    return [since for since, used in places if not used]


def retired_parked_keys(path):
    open_keys = set()
    try:
        with path.open() as status:
            for line in status:
                match = re.match(r'^(working|resolved) \[at=\d+\] \[key=(stuck-parked-[a-z0-9-]+)\]:', line)
                if match:
                    verb, key = match.groups()
                    if verb == 'working':
                        open_keys.add(key)
                    else:
                        open_keys.discard(key)
    except FileNotFoundError:
        pass
    return sorted(open_keys)


# The Navigator's opener (pc-parked-release.py OPEN_CEILING = LIMIT - 1) stops non-exempt opens one below the drain threshold,
# so no place is free at threshold - 1 eligible PRs. Kept here as a copy; do not import the Navigator's private tooling.
OPEN_CEILING_BELOW_DRAIN = 1


def release_text(repo, count, bounds, now, on_since=None):
    """`released at <n> eligible open PRs (<time>); now <count>` from the drain's crossing record (FLEET-789), or, when no
    off crossing is recorded, it cannot be read, or it is older than on_since (the alarm's first on read of this drain), the
    lift point and `count not recorded`; never a count it did not read."""
    try:
        words = run(['python3', BIN / 'fm-pr-drain.py', 'crossing', repo], 5).split()
    except (ValueError, OSError, subprocess.SubprocessError):
        words = []
    if len(words) == 5 and words[:3] == ['crossing', repo, 'off'] and words[3].isdigit():
        try:
            at = time.strptime(words[4], '%Y-%m-%dT%H:%M:%SZ')
        except ValueError:
            at = None
        if at and (on_since is None or calendar.timegm(at) >= on_since):
            day = '' if time.strftime('%Y-%m-%d', at) == time.strftime('%Y-%m-%d', time.gmtime(now)) else time.strftime('%Y-%m-%d ', at)
            return f'released at {words[3]} eligible open PRs ({day}{time.strftime("%H:%MZ", at)}); now {count}'
    lift = f'{bounds[1]} or fewer eligible open PRs' if bounds else 'the lift point'
    return f'released at {lift} (count not recorded); now {count}'


def stuck_update(state, obs, now, cfg, entries, excluded, home_ids, stacks=()):
    """Advance branch findings from a complete poll and return (key, opens, text, target) changes."""
    repo, threshold, count, rows, partial, ahead = (obs[k] for k in ('repo', 'threshold', 'count', 'rows', 'partial', 'ahead'))
    if count is None or rows is None or partial or ahead is None:
        return []

    latest = {branch: (at, task, action, detail) for at, task, branch, action, detail in entries if at <= now}
    owned = {branch: label for _, branch, label in rows}
    # A stack child (stacks.tsv: task, branch, parent) waiting on a parent that is owned or an open PR head is owned too.
    # It routes like its parent; a child of an open PR head alone has no owning home. Repeat until no child joins.
    heads = obs.get('heads') or ()
    grown = True
    while grown:
        grown = False
        for task, branch, parent in stacks:
            if branch in owned or (parent not in owned and parent not in heads):
                continue
            label = owned.get(parent, '')
            owned[branch] = f"{task} {label.partition(' ')[2]}".rstrip() if label else ''
            grown = True

    def kept(branch):
        return (not non_code(branch) and owned.get(branch, '').split(' ', 1)[0] not in excluded
                and (branch not in latest or latest[branch][1] not in excluded))

    candidates = {branch: n for branch, n in ahead.items() if kept(branch)}
    releasable = sum(1 for part, branch, _ in rows
                     if part == 'parked' and kept(branch) and latest.get(branch, (0, '', ''))[2] != 'released')
    changes, fired = [], state.setdefault('fired', {})
    state.pop('below_since', None)
    for key in [key for key in fired if key.startswith('stuck-parked:')]:
        del fired[key]
    # While the drain is on (it lifts only at its lift point) no PR place is free, whatever the count.
    inflight = sum(1 for part, _, _ in rows if part == 'inflight')
    waits = unused_places(state, 0 if obs.get('drain') == 'on' else max(0, threshold - OPEN_CEILING_BELOW_DRAIN - count - inflight),
                          entries, now, latest,
                          lambda at, branch: (branch not in ahead and branch not in owned and obs['ahead_at'] > at
                                              and (branch in heads or latest.get(branch, (0, '', ''))[2] != 'released'
                                                   or now - at > cfg['stuck_released_hours'] * 3600)))
    if releasable:
        state.setdefault('releasable_since', now)
    else:
        state.pop('releasable_since', None)
    usable = [max(since, state.get('releasable_since', now)) for since in waits]
    overdue = sorted(since for since in usable if now - since > cfg['stuck_parked_minutes'] * 60)[:releasable]
    key = f'stuck-free-place:{repo}'
    if overdue and key not in fired:
        fired[key] = now
        text = (f"Unused PR places: {repo} has {len(overdue)} overdue, oldest free for {duration(now - min(overdue))} "
                f"(over {cfg['stuck_parked_minutes']:g} minutes), with {count} eligible PRs against a threshold of {threshold}")
        changes.append((key, True, text, 'navigator'))
    elif not overdue and fired.pop(key, None) is not None:
        changes.append((key, False, f'Unused PR places cleared: {repo} has no overdue places', None))

    def clear(kind, branch):
        key = f'stuck-{kind}:{repo}:{branch}'
        if fired.pop(key, None) is not None:
            changes.append((key, False, f'Stuck branch cleared: {repo} {branch} ({kind})', None))

    released = {branch: latest[branch][0] for branch in candidates if branch in latest and latest[branch][2] == 'released'}
    prefix = f'stuck-released:{repo}:'
    for branch in [key[len(prefix):] for key in fired if key.startswith(prefix)]:
        if released.get(branch) != fired[prefix + branch]:
            clear('released', branch)
    for branch, at in sorted(released.items()):
        key = prefix + branch
        if key in fired or now - at <= cfg['stuck_released_hours'] * 3600:
            continue
        label = owned.get(branch, '')
        task, _, where = label.partition(' ')
        if where.startswith('on '):
            owner = target = where[3:]
        elif where.startswith('in '):
            home = where[3:]
            target = home_ids.get(home.rstrip('/'))
            owner = target or home
        elif task:
            owner, target = 'this home', None
        else:
            owner, target = 'no owning home', 'navigator'
        fired[key] = at
        text = (f"Stuck released branch: {repo} {branch} ({task or latest[branch][1]}, {owner}) has had no PR "
                f"for {duration(now - at)} since release (over {cfg['stuck_released_hours']:g} hours)")
        changes.append((key, True, text, target))

    # A branch whose latest Navigator action is skipped was triaged and kept: handled, not an orphan.
    orphans = {branch: n for branch, n in candidates.items()
               if branch not in owned and (branch not in latest or latest[branch][2] != 'skipped')}
    orphan_first = state.setdefault('orphan_first', {})
    for branch in orphans:
        orphan_first.setdefault(branch, now)
    for branch in [b for b in orphan_first if b not in orphans]:
        del orphan_first[branch]
        clear('orphan', branch)
    for branch, n in sorted(orphans.items()):
        key = f'stuck-orphan:{repo}:{branch}'
        if key not in fired and now - orphan_first[branch] > cfg['stuck_orphan_hours'] * 3600:
            fired[key] = now
            note = '; no Navigator record'
            if branch in latest:
                at, _, action, detail = latest[branch]
                note = f"; Navigator record: {action} {duration(now - at)} ago" + (f" ({detail})" if detail else '')
            text = (f"Stuck orphan branch: {repo} {branch} has {n} commits ahead of staging, no owning home and no PR "
                    f"for {duration(now - orphan_first[branch])} (over {cfg['stuck_orphan_hours']:g} hours){note}")
            changes.append((key, True, text, 'navigator'))
    return changes


def collect(cfg, relogin=frozenset(), ahead_cache=None, malformed_seen=None, top_seen=None):
    findings = {}
    not_collected = {}
    eased = set()
    quota_info = ''
    deadline = time.monotonic() + cfg['budget_seconds']

    def read(argv, share=1, cap=None):
        remaining = deadline - time.monotonic()
        if remaining < 1:
            raise ValueError('reader budget exhausted')
        return run(argv, max(1, int(min(remaining / share, cap or remaining))))

    host = read(['bash', '-c', '. "$1/fm-env-lib.sh"; fm_config_line "$2" cpa-usage-host',
                 'fleet-alarm', BIN, CONFIG]).rstrip('\n') or 'local'
    if host == 'local' or host == os.uname().nodename.split('.')[0]:
        cpa = ['cpa-usage-axi']
    elif host and all(c.isalnum() or c in '.@_-' for c in host) and not host.startswith('-'):
        cpa = ['ssh', '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=3', '--', host,
               'cpa-usage-axi']
    else:
        raise ValueError('invalid cpa-usage-host')
    herdr = herdr_start(read)
    proxy_cmd = ['python3', '-I', '-c', PROXY_READER, PROXY_CONFIG]
    if cpa[0] == 'ssh':
        proxy_cmd = [*cpa[:-1], *(shlex.quote(a) for a in proxy_cmd)]
    try:
        rows = accounts(read([*cpa, 'accounts'], 4))

        def served(hours, share):
            names = set()
            for row in table(read([*cpa, 'models', '--hours', hours, '--limit', '1000'], share), 'models'):
                requests, failed = int(row['requests']), int(row['failed'])
                if not 0 <= failed <= requests:
                    raise ValueError('invalid traffic counts')
                if row['model'].startswith('claude-') and requests > failed:
                    names.add(row['account'])
            return names

        try:
            proxy = proxy_thresholds(read(proxy_cmd, 8))
        except (ValueError, KeyError, TypeError, AttributeError, OSError):
            proxy = None

        def threshold(name):
            return proxy[1].get(name.lower(), proxy[0]) if proxy else cfg['seven_day']

        def past(row):
            # The proxy moves traffic once an account reaches its threshold; the fallback keeps seven_day's strict test.
            return row['used_7d'] >= threshold(row['account']) if proxy else row['used_7d'] > threshold(row['account'])

        source = ('proxy config' if proxy else
                  f"seven_day fallback {cfg['seven_day']:.0%}: proxy config unreadable")
        carrying = served('1', 3)
        serving = served(SERVING_HOURS, 2)
        live = [row for row in rows if row['used_7d'] is not None and row['age_min'] is not None
                and row['age_min'] < cfg['stale_minutes']]
        live_pool = [row['used_7d'] for row in live]
        pooled = (f"{sum(1 - Decimal(str(used)) for used in live_pool) / len(live_pool):.0%} mean 7d headroom "
                  f"across {len(live_pool)} non-stale accounts") if live_pool else 'no non-stale readings'
        rotated = sorted(f"{row['account']} 7d {row['used_7d']:.0%}" + (f" (threshold {threshold(row['account']):.0%})" if proxy else '')
                         for row in live if past(row))
        # The proxy has rotated when a non-stale account below its own threshold is serving current traffic.
        rotated_away = any(row['account'] in serving and not past(row) for row in live)
        live_used = {row['account']: row['used_7d'] for row in live}
        servers = ', '.join(f"{name} 7d {live_used[name]:.0%}" if name in live_used else f'{name} reading stale/unknown'
                            for name in sorted(serving)) or f'none (no successful Claude traffic in last {SERVING_MINUTES} minutes)'
        quota_info = (f'{QUOTA_PREFIX}Serving Claude accounts '
                      f'(successful traffic in last {SERVING_MINUTES} minutes): {servers}; pooled: {pooled}; '
                      + (f"rotated out (at or above own proxy threshold): {', '.join(rotated) if rotated else 'none'}" if proxy else
                         f"rotated out (over {cfg['seven_day']:.0%} 7d): {', '.join(rotated) if rotated else 'none'}; "
                         f"threshold source: {source}"))
        pool, ignored, carrying_keys = [], 0, {}
        rejected = None
        for row in rows:
            name = row['account']
            if row['age_min'] is None or row['used_7d'] is None:
                findings['stale:' + name] = f'Claude quota reading unknown: {name}'
                continue
            if row['age_min'] >= RETIRED_MINUTES:
                ignored += 1
                continue
            if row['age_min'] >= cfg['stale_minutes']:
                if rejected is None:
                    rejected = rejected_accounts(read, cpa, relogin)
                if name in rejected:
                    findings['relogin:' + name] = f'sign-in token rejected: {name} needs a re-login (a Lee step)'
                else:
                    findings['stale:' + name] = f'Claude quota reading stale: {name}'
            else:
                pool.append(row['used_7d'])
            if name in carrying and past(row) and not rotated_away:
                reset = row['reset_7d']
                # cpa-usage-axi's reset time drifts a minute between reads; key on the nearest hour.
                try:
                    rounded = datetime.fromisoformat(reset.replace('Z', '+00:00')) + timedelta(minutes=30)
                    reset = rounded.replace(minute=0, second=0, microsecond=0).isoformat()
                except ValueError:
                    pass
                key = 'quota:' + name + ':' + reset
                findings[key] = f"Carrying Claude account {name} 7d {row['used_7d']:.0%} (resets {row['reset_7d']}; threshold {threshold(name):.0%} from {source})"
                carrying_keys[key] = row['reset_7d']
        # A carrying account about to reset while the pool has ample headroom is not worth repeating.
        if pool and carrying_keys:
            remaining = sum(1 - Decimal(str(used)) for used in pool) / len(pool)
            if remaining > Decimal(str(cfg['carrying_pool_floor'])):
                for key, reset in carrying_keys.items():
                    try:
                        due = datetime.fromisoformat(reset.replace('Z', '+00:00')).timestamp() - time.time()
                    except ValueError:
                        continue
                    if 0 <= due <= cfg['carrying_reset_hours'] * 3600:
                        eased.add(key)
        if ignored:
            findings[f'ignored:{ignored}'] = f'{ignored} ignored stale Claude accounts (no reading for 7 days)'
        # Compare decimal quota fractions so exactly 10% remaining is not below 10%.
        if pool and sum(1 - Decimal(str(used)) for used in pool) / len(pool) < Decimal(str(cfg['pool_remaining'])):
            findings['pool'] = 'Claude pool near empty'
    except (ValueError, KeyError, OSError) as error:
        findings['quota-read'] = f'Claude quota unavailable; reading may be stale: {type(error).__name__}: {error}'
    try:
        findings.update(mate_findings(read, cfg, not_collected, {} if malformed_seen is None else malformed_seen, top_seen))
    except (ValueError, KeyError, TypeError, OSError) as error:
        findings['mate-read'] = f'Secondmate work inventory unavailable: {type(error).__name__}: {error}'
    findings.update(herdr_findings(herdr))
    strays = herdr_strays(herdr)
    # bin/fm-office.sh records a remote office feed it could not build as state/office-feed.<id>.error.
    for record in sorted(STATE.glob('office-feed.*.error')):
        office = record.name[len('office-feed.'):-len('.error')]
        try:
            why = record.read_text().strip()[:300]
        except OSError:
            continue
        findings['office-feed:' + office] = f'Office feed not built for {office}: {why}'
    drain, unread, listed = {}, [], {}
    projects = HOME / 'projects'
    clones = sorted(projects.iterdir()) if projects.is_dir() else []
    for left, project in zip(range(len(clones), 0, -1), clones):
        try:
            verdict = read(['python3', BIN / 'fm-pr-drain.py', 'state', project], left).strip().split(maxsplit=2)
        except ValueError:
            unread.append(project.name)
            continue
        if len(verdict) == 3 and verdict[0] in ('on', 'off'):
            count, _, why = verdict[2].partition(' ')
            drain[verdict[1]] = (verdict[0], count, why)
            if 'not in config/pr-drain-projects' not in why:
                listed[project] = verdict[1]
        elif verdict[:1] not in (['none'], ['unknown']) or verdict[-1].startswith('GitHub unreadable'):
            unread.append(project.name)
    # CI slots: a clone with a declared S (bin/fm-project-mode.sh --ci-slots) is compared with its
    # open PR count; a clone with no S, or whose slots or count cannot be read, is skipped quietly.
    slots = {}
    for left, project in zip(range(len(clones), 0, -1), clones):
        try:
            declared = read([BIN / 'fm-project-mode.sh', '--ci-slots', project.name], left).strip()
            counted = read(['python3', BIN / 'fm-pr-drain.py', 'open', project], left).strip().split(maxsplit=2) if declared else []
        except ValueError:
            continue
        if declared.isdigit() and len(counted) == 3 and counted[0] == 'open' and counted[2].isdigit():
            slots[counted[1]] = (int(counted[2]), int(declared))
    # Branch cap and stuck branches share the remaining reader budget across drain-listed clones only.
    branches, stuck, stuck_unread = {}, {}, []
    for left, (project, repo) in zip(range(len(listed), 0, -1), listed.items()):
        if not (BIN / 'fm-branch-cap.sh').is_file():
            break
        try:
            lines = read([BIN / 'fm-branch-cap.sh', '--rows', project], left).strip().splitlines()
        except ValueError as error:
            findings['stuck-read:' + repo] = (f'Stuck-branch reader failed for {repo}: '
                                              f'fm-branch-cap.sh --rows gave no answer ({error})')
            continue
        words = lines[0].split() if lines else []
        if words[:1] == ['unknown']:
            findings['stuck-read:' + repo] = f"Stuck-branch reader failed for {repo}: fm-branch-cap.sh --rows: {' '.join(words)}"
            continue
        if len(words) >= 6 and words[0] == 'branches' and re.fullmatch(r'\d+/\d+', words[2]):
            total, cap = (int(part) for part in words[2].split('/'))
            # A reserved project's line adds `stream=<n>[+] nonstream=<n> reserve=<n>` after in_flight (bin/fm-branch-cap.sh).
            split = {key: value for key, value in (word.split('=', 1) for word in words[6:] if re.fullmatch(r'(stream|nonstream|reserve)=\d+\+?', word))}
            branches[words[1]] = (total, cap, ' '.join(words[3:6]), 'unread:' in words,
                                  f"{split['stream']} stream, {split['nonstream']} non-stream"
                                  if 'stream' in split and 'nonstream' in split else '')
            # Stuck branches: the rows say who holds each branch; a cut-short answer (no rows-end, open PRs unread) is unread.
            rows = None
            if lines[-1:] == ['rows-end'] and 'open=unread' not in words:
                parsed = [re.fullmatch(r'row (parked|inflight) (\S+) (.+)', row) for row in lines[1:-1] if row]
                if all(parsed):
                    rows = [row.groups() for row in parsed]
            count = drain.get(words[1], (None, None))[1]
            stuck[words[1]] = {'repo': words[1], 'threshold': cap // 2, 'rows': rows, 'ahead': None, 'partial': 'unread:' in words,
                               'drain': drain.get(words[1], (None,))[0],
                               'count': int(count) if count and count.isdigit() else None, 'project': project}
            if rows is None:
                findings['stuck-read:' + words[1]] = (f'Stuck-branch reader failed for {words[1]}: no complete answer from '
                                                      'fm-branch-cap.sh --rows (open PRs unread or the rows were cut short)')
            elif stuck[words[1]]['partial'] and words[1] not in stuck_unread:
                stuck_unread.append(words[1])
    # The branches-ahead read is the slowest (GitHub compares every branch with staging, about 8 seconds for PropertyCompass2), so it
    # runs last, with all the budget left, and its answer is kept in the alarm's own state: a list younger than STUCK_AHEAD_REFRESH
    # is reused, and a failed refresh falls back to the last answer for up to STUCK_AHEAD_MAX_AGE before it counts as unread.
    ahead_cache = {} if ahead_cache is None else ahead_cache
    for repo, obs in stuck.items():
        if obs['rows'] is None:
            continue
        cached = ahead_cache.get(repo)
        if not (cached and 0 <= time.time() - cached['at'] < STUCK_AHEAD_REFRESH):
            try:
                out = read(['python3', BIN / 'fm-pr-drain.py', 'branches-ahead', obs['project']], 1).strip().splitlines()
                if out and out[0].split()[:2] == ['ahead', repo]:
                    # `branch <name> <n>` lines come first, then `open <name>` lines (heads of open PRs, never ahead branches).
                    rows = [row.split() for row in out[1:]]
                    ahead = {row[1]: int(row[2]) for row in rows if len(row) == 3 and row[0] == 'branch' and int(row[2]) > 0}
                    heads = {row[1] for row in rows if len(row) == 2 and row[0] == 'open'}
                    if len(ahead) == len(out) - 1 - len(heads) and out[0].split()[2] == str(len(ahead)):
                        cached = ahead_cache[repo] = {'at': time.time(), 'ahead': ahead, 'heads': sorted(heads)}
            except (ValueError, IndexError):
                pass
        if cached and 0 <= time.time() - cached['at'] < STUCK_AHEAD_MAX_AGE:
            obs['ahead'], obs['ahead_at'] = cached['ahead'], cached['at']
            obs['heads'] = set(cached.get('heads', ()))
        else:
            ahead_cache.pop(repo, None)
            findings['stuck-read:' + repo] = (f'Stuck-branch reader failed for {repo}: bin/fm-pr-drain.py branches-ahead gave no '
                                              f'answer for {duration(STUCK_AHEAD_MAX_AGE)}')
    _, _, _, owners = herdr
    home_ids = {home: name for (_, home), name in owners.items()}
    listed_repos = set(listed.values())
    default_release_repo = (next(iter(listed_repos)) if len(listed_repos) == 1 else
                            next((repo for repo in sorted(listed_repos) if repo.rsplit('/', 1)[-1] == 'PropertyCompass2'), None))
    return (findings, quota_info, not_collected, eased, (drain, unread, slots, branches, stuck, stuck_unread, home_ids, default_release_repo),
            orphan_scan(cfg['orphan_proc_hours']), strays)


def queue_reports(queue, reported, unread):
    # One report per new queue finding or new peak band; an improved one keeps its peak until it clears,
    # and a cleared one resolves its key unless its home could not be read this poll. Updates `reported`
    # and returns (key, opens, text, home) changes.
    changes = []
    for key, (band, text) in sorted(queue.items()):
        last = reported.get(key)
        worse = last is None or band > last
        reported[key] = band if worse else last
        if worse:
            changes.append((key, True, text, key.split(':', 1)[1]))
    for key in [k for k in reported if k not in queue and k.split(':', 1)[1] not in unread]:
        del reported[key]
        changes.append((key, False, f'Queue finding cleared: {key.replace(":", " in ")}', None))
    return changes


def check(channel):
    STATE.mkdir(parents=True, exist_ok=True)
    with (STATE / '.fleet-alarm.lock').open('a') as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            if channel == 'timer':
                print('RUN-RESULT ' + json.dumps({'summary': 'skipped: another fleet-alarm run holds the lock',
                                                  'counts': {'alerts': 0}, 'outcome': 'skipped'}))
            return
        record = STATE / '.fleet-alarm.json'
        stored = json.loads(record.read_text()) if record.exists() else {}
        malformed_seen = dict(stored.get('malformed_seen', {}))
        top_seen = dict(stored.get('top_seen', {}).get(channel, {}))
        old = stored.get('conditions', {})
        timer_open = stored.get('timer_open', False)
        try:
            cfg = settings()
            ahead_cache = dict(stored.get('stuck_ahead', {}))
            raw, quota_info, not_collected, eased, (drain, drain_unread, slots, branches, stuck, stuck_unread, home_ids, default_release_repo), orphans, strays = collect(cfg, {key[8:] for key in old if key.startswith('relogin:')}, ahead_cache, malformed_seen, top_seen)
        except (ValueError, OSError) as error:
            drain, drain_unread, slots, branches, stuck, stuck_unread, home_ids, default_release_repo, orphans, strays = {}, [], {}, {}, {}, [], {}, None, None, ([], None)
            ahead_cache = dict(stored.get('stuck_ahead', {}))
            cfg = {'persist_polls': 1}
            raw = {'config': f'Fleet alarm configuration invalid: {error}'}
            quota_info = ''
            not_collected = {}
            eased = set()
        # Queue findings are reports for the owning home, never a question: they leave the alarm set.
        queue = {key: raw.pop(key) for key in [k for k in raw if k.startswith('queue-')]}
        # An inventory finding must persist across consecutive polls of this channel before it
        # alarms; the count resets as soon as the finding is absent from a poll.
        suspect = {key: n + 1 for key, n in stored.get('suspect', {}).get(channel, {}).items()
                   if key in raw}
        suspect.update({key: 1 for key in raw if is_inventory(key) and key not in suspect})
        current = {key: value for key, value in raw.items()
                   if not is_inventory(key) or suspect[key] >= cfg['persist_polls']}
        # A finding that stops being eased alerts again, so forget its receipts.
        for key in set(stored.get('eased', [])) - eased:
            if key in current:
                old.pop(key, None)
        fresh = {key: value for key, value in current.items()
                 if channel not in old.get(key, [])}
        # An eased finding that already alarmed on this channel stays quiet until it is no longer eased.
        quiet = {key for key in eased if key in current and channel in old.get(key, [])}
        # An unavailable reader does not prove that its previous alarms cleared.
        preserved = {key: receipts for key, receipts in old.items()
                     if ((key in raw and key not in current)
                         or 'config' in raw
                         or ('quota-read' in raw and key.startswith(('quota:', 'stale:', 'relogin:', 'pool', 'ignored:')))
                         or ('mate-read' in raw and key.startswith(('silent:', 'mate-read:', 'malformed-status:')))
                         or (key.startswith('silent:') and 'mate-read:' + key[7:] in raw)
                         or (key.startswith('top-stream-') and not key.startswith('top-stream-read:')
                             and ('mate-read' in raw or 'mate-read:' + key.split(':', 1)[1] in raw
                                  or 'top-stream-read:' + key.split(':', 1)[1] in raw
                                  or key.split(':', 1)[1] in not_collected))
                         or (key.startswith(('silent:', 'mate-read:'))
                             and key.split(':', 1)[1] in not_collected))}
        alarms = [key for key in current if not key.startswith('ignored:') and key not in quiet]
        cleared = channel == 'timer' and not alarms and timer_open and not preserved
        now = time.time()
        timer_state = stored.get('timer_state', 'question' if timer_open else None)
        wait_record = stored.get('wait')
        held_silent = [key for key in preserved if key.startswith('silent:') and key not in current]
        holding = alarms + held_silent
        all_silent = bool(holding) and all(key.startswith('silent:') for key in holding)
        if channel == 'timer':
            if not any(key.startswith('silent:') for key in holding):
                wait_record = None
            elif all_silent and wait_record is None:
                wait_record = {'since': now, 'until': now + cfg.get('stale_minutes', 120) * 60}
        expired = (channel == 'timer' and all_silent and timer_state != 'expired'
                   and wait_record is not None and now >= wait_record['until'])
        regroup = channel == 'timer' and all_silent and timer_state == 'question'
        if (fresh if channel == 'check' else set(fresh) & set(alarms)) or cleared or expired or regroup:
            shown = [key for key in (current if channel == 'timer' else fresh) if key not in quiet]
            details = [raw[key] for key in shown]
            if channel == 'timer':
                details += [f'Secondmate holding work silent, inventory not currently readable: {key[7:]}'
                            for key in held_silent]
            if quota_info and any(key.startswith(('quota:', 'stale:', 'relogin:', 'pool', 'ignored:', 'quota-read'))
                                  for key in shown):
                details.append(quota_info)
            text = '; '.join(details).replace('\n', ' ')
            if channel == 'timer':
                if not (CONFIG / 'fleet-ledger').exists():
                    raise ValueError('timer requires config/fleet-ledger for Captain\'s Log delivery')
                status_path = STATE / 'fleet-alarm.status'
                stamp = f'[at={int(now)}]'
                with status_path.open('a') as status:
                    # Alarms that are all silent secondmates are an external wait, not a question for
                    # the captain: name the dependency, when it should recover, and recheck then. A wait
                    # still silent at its recheck time becomes one needs-decision [cause=external].
                    if cleared:
                        status.write(f'resolved {stamp} [key=fleet-alarm]: Fleet alarm conditions cleared\n')
                        timer_state = None
                    elif all_silent:
                        since = time.strftime('%Y-%m-%dT%H:%MZ', time.gmtime(wait_record['since']))
                        until = time.strftime('%Y-%m-%dT%H:%MZ', time.gmtime(wait_record['until']))
                        if expired or timer_state == 'expired':
                            minutes = int((now - wait_record['since']) // 60)
                            status.write(f'needs-decision {stamp} [cause=external] [key=fleet-alarm]: {text}; '
                                         f'down since {since} ({minutes} minutes); was expected back by {until} '
                                         'when the secondmate reported again\n')
                            timer_state = 'expired'
                        else:
                            if timer_state == 'question':
                                status.write(f'resolved {stamp} [key=fleet-alarm]: Fleet alarm question superseded by an external wait\n')
                            status.write(f'paused {stamp} [cause=external] [key=fleet-alarm]: {text}; '
                                         f'expected back when the secondmate reports again; until {until}\n')
                            timer_state = 'wait'
                    else:
                        cause = cause_of([key for key in alarms if not key.startswith('silent:')])
                        status.write(f'needs-decision {stamp} [cause={cause}] [key=fleet-alarm]: {text}\n')
                        timer_state = 'question'
                run([BIN / 'fm-fleet-ledger.sh', 'appended', CONFIG, status_path], 3)
                timer_open = not cleared
            else:
                print(text)
        announced = dict(stored.get('drain', {}).get(channel, {}))
        changes = []
        bounds = None
        # The highest count seen while the drain is on, shared by every channel, so an ON notice that a later poll sends
        # names the count that turned the drain on, not only the lower count it is sent at.
        peaks = {repo: peak for repo, peak in stored.get('drain_peak', {}).items() if drain.get(repo, ('on',))[0] == 'on'}
        # The alarm's own first on observation of each repo and the count it read then, kept while the drain stays on or
        # any channel has not yet announced it off (the latch may have set it earlier). The first off read closes it by
        # adding its time, and the next on read starts a new one.
        first_on = dict(stored.get('drain_first_on', {}))
        for repo, (side, count, why) in drain.items():
            if side == 'on' and len(first_on.get(repo, ())) != 2:
                first_on[repo] = [int(now), int(count) if count.isdigit() and not why else 0]
            elif side == 'off' and len(first_on.get(repo, ())) == 2:
                first_on[repo] = [*first_on[repo], int(now)]
            if side == 'on' and count.isdigit():
                peaks[repo] = max(peaks.get(repo, 0), int(count))
        for repo, (side, count, why) in sorted(drain.items()):
            if side == announced.get(repo, 'off'):
                continue
            announced[repo] = side
            if bounds is None:
                # The start and lift points are bin/fm-pr-drain.py's; an unread answer drops the numbers, never the notice.
                try:
                    words = run(['python3', BIN / 'fm-pr-drain.py', 'thresholds'], 5).split()
                    bounds = (words[1], words[3]) if words[::2] == ['start', 'lift'] and all(w.isdigit() for w in words[1::2]) else ()
                except (ValueError, OSError, subprocess.SubprocessError):
                    bounds = ()
            start, lift = (f'{bounds[0]} or more', f'{bounds[1]} or fewer') if bounds else ('the start point', 'the lift point')
            if side != 'on' or not count.isdigit():
                tripped = f'has {count} eligible open PRs'
            elif bounds and not why and peaks.get(repo, 0) < int(bounds[0]):
                tripped = f'reached {bounds[0]} or more eligible open PRs ({count} now)'
            elif peaks.get(repo, 0) > int(count):
                tripped = f'reached {peaks[repo]} eligible open PRs ({count} now)'
            else:
                tripped = f'has {count} eligible open PRs'
            # 'since' only when this alarm's first on read was already at the start point; otherwise the latch may have set it earlier.
            first_at, first_count = first_on.get(repo, [int(now), 0])[:2]
            at = time.strftime('%H:%MZ', time.gmtime(first_at))
            crossed = bool(bounds) and first_count >= int(bounds[0])
            when = f'since {at}' if crossed else f'seen ON at {at}'
            released = None
            if side == 'off' and why != '(drain off by config/pr-drain-off)' and not why.startswith('(not in config/pr-drain-projects'):
                released = release_text(repo, count, bounds, now, first_on.get(repo, [None])[0])
            if side == 'on':
                relay = (f'PR drain ON, {when}: {repo} {tripped}; the latch holds it on until the count is {lift}. '
                         f'Only exempt work and PR landing run there until then. '
                         f'No reply needed; homes with parked {repo} branches act on it.')
            else:
                relay = (f'PR drain OFF: {repo} {released or f"has {count} eligible open PRs"}. Ordinary ship work may resume there. '
                         'No reply needed.')
            changes.append((f'pr-drain-{repo}', side == 'on', f'PR drain {side}{f", {when}" if side == "on" else ""}: {repo} '
                            + (f'{tripped} (on at {start}{"; " + why[1:-1] if why.startswith("(") else ""}); only exempt work and PR '
                               f'landing may run there until it is {lift}'
                               if side == 'on' else released if released
                               else f'has {count} eligible open PRs (switched off by config/pr-drain-off)' if why == '(drain off by config/pr-drain-off)'
                               else f'has {count} eligible open PRs (no longer in config/pr-drain-projects)')
                            + ('' if side == 'on' else '; ordinary ship work may resume there')
                            + f'; main: relay drain-{side} to every home as a notice with no corr and no reply expected, by running fm-send.sh <home> --notice "{relay}"'))
        # CI slots: announce only a change between over (open PRs P above the slots S) and within.
        slots_announced = dict(stored.get('ci_slots', {}).get(channel, {}))
        for repo, (open_prs, declared) in sorted(slots.items()):
            side = 'over' if open_prs > declared else 'within'
            if side == slots_announced.get(repo, 'within'):
                continue
            slots_announced[repo] = side
            changes.append((f'ci-slots-over-{repo}', side == 'over',
                            f'CI slots over: {repo} has {open_prs} open PRs against {declared} CI slots; only exempt work and PR landing '
                            f'should start there until its open PRs are back to {declared} or fewer' if side == 'over' else
                            f'CI slots back within: {repo} has {open_prs} open PRs against {declared} CI slots; ordinary ship work may resume there'))
        # Branch cap: announce only a change between at (working branches at or above twice the PR cap) and under.
        # A count with an unread source below the cap is a lower bound, so it keeps the previous side.
        branches_announced = dict(stored.get('branch_cap', {}).get(channel, {}))
        for repo, (total, cap, parts, partial, split) in sorted(branches.items()):
            side = 'at' if total >= cap else 'under'
            if (side == 'under' and partial) or side == branches_announced.get(repo, 'under'):
                continue
            branches_announced[repo] = side
            changes.append((f'branch-cap-{repo}', side == 'at',
                            f'Branch cap reached: {repo} has {total} working branches against a cap of {cap} (2 x the PR cap; {parts}'
                            f'{"; " + split if split else ""}); '
                            f'no new ship starts there until a PR lands or a branch is cleaned up' if side == 'at' else
                            f'Branch cap clear: {repo} has {total} working branches against a cap of {cap} ({parts}'
                            f'{"; " + split if split else ""}); ordinary ship work may resume there'))
        queue_reported = dict(stored.get('queue', {}).get(channel, {}))
        unread = set(not_collected) | {key.split(':', 1)[1] for key in raw if key.startswith('mate-read:')}
        queue_changes = [] if 'mate-read' in raw or 'config' in raw else queue_reports(queue, queue_reported, unread)
        # FLEET-531: finished child workspaces still open. Reports for the owning home and main, change only, never alarms.
        stray_first = dict(stored.get('stray_first', {}))
        stray_seen = dict(stored.get('stray_seen', {}).get(channel, {}))
        stray_reported = dict(stored.get('stray', {}).get(channel, {}))
        stray_changes = []
        stray_rows, stray_hosts = strays
        if stray_hosts is not None and 'config' not in raw:
            found = stray_findings(stray_rows, stray_hosts, stray_first, stray_seen, time.time(), cfg)
            for key, (why, text, target) in sorted(found.items()):
                if stray_reported.get(key) != why:
                    stray_reported[key] = why
                    stray_changes.append((key, True, text, target))
            for key in [k for k in stray_reported if k not in found and k.split(':')[1] in stray_hosts]:
                del stray_reported[key]
                stray_changes.append((key, False, f'Finished Herdr workspace cleared: {key.replace(":", " ")}', None))
        tmp_side = stored.get('tmp_quota', {}).get(channel, 'under')
        limit = None if 'config' in raw else tmp_quota_limit()
        used = tmp_files_used() if limit else None
        if used is not None:
            side = 'over' if used * 100 >= limit * 60 else 'under'
            if side != tmp_side:
                tmp_side = side
                node = os.uname().nodename.split('.')[0]
                share = f'{used} files, {used * 100 // limit}% of the {limit}-file per-user limit (alarm at 60%)'
                changes.append((f'tmp-quota-{node}', side == 'over',
                                f'/tmp file quota on {node}: {share}; at 100% every job that writes to /tmp fails with EDQUOT. '
                                'Trash the stale sources under the clean-up rules and tell main' if side == 'over' else
                                f'/tmp file quota on {node} back under 60%: {share}'))
        announced_orphans = stored.get('orphans', {}).get(channel, 0)
        if orphans is not None:
            host = os.uname().nodename.split('.')[0]
            change = orphan_change(announced_orphans, orphans, cfg.get('orphan_proc_hours', 3), host)
            if change:
                changes.append(change)
            announced_orphans = orphans[0]
        if changes and channel == 'timer':
            if not (CONFIG / 'fleet-ledger').exists():
                raise ValueError('timer requires config/fleet-ledger for Captain\'s Log delivery')
            status_path = STATE / 'fleet-alarm.status'
            with status_path.open('a') as status:
                for key, opens, text in changes:
                    # The first change of a repository opens a keyed phase for it and the reverse change resolves it.
                    slug = re.sub(r'[^a-z0-9]+', '-', key.lower())
                    verb = 'working' if opens else 'resolved'
                    status.write(f'{verb} [at={int(now)}] [key={slug}]: {text}\n')
            run([BIN / 'fm-fleet-ledger.sh', 'appended', CONFIG, status_path], 3)
        elif changes:
            print('\n'.join(text for _, _, text in changes))
        if queue_changes and channel == 'timer':
            status_path = STATE / 'fleet-alarm.status'
            with status_path.open('a') as status:
                for key, opens, text, home in queue_changes:
                    slug = re.sub(r'[^a-z0-9]+', '-', key.lower())
                    status.write(f"{'working' if opens else 'resolved'} [at={int(now)}] [key={slug}]: {text}\n")
            run([BIN / 'fm-fleet-ledger.sh', 'appended', CONFIG, status_path], 3)
            # Best-effort delivery to the named home's own inbox; the status line above is the record.
            for key, opens, text, home in queue_changes:
                if opens:
                    try:
                        run([BIN / 'fm-send.sh', f'fm-{home}', '--fire-and-forget',
                             hashlib.sha256(f'{key}-{queue[key][0]}-{now}'.encode()).hexdigest()[:16], text], 20)
                    except ReaderUnavailable as error:
                        print(f'fleet-alarm: queue report for fm-{home} not delivered (fm-send exit {error})',
                              file=sys.stderr)
        elif queue_changes:
            print('\n'.join(text for _, opens, text, _ in queue_changes if opens))
        if stray_changes and channel == 'timer':
            status_path = STATE / 'fleet-alarm.status'
            with status_path.open('a') as status:
                for key, opens, text, target in stray_changes:
                    slug = re.sub(r'[^a-z0-9]+', '-', key.lower())
                    status.write(f"{'working' if opens else 'resolved'} [at={int(now)}] [key={slug}]: {text}\n")
            run([BIN / 'fm-fleet-ledger.sh', 'appended', CONFIG, status_path], 3)
            # Best-effort wake of the owning home's own inbox (the queue-report path); main reads the status line above.
            for key, opens, text, target in stray_changes:
                if opens and target:
                    try:
                        run([BIN / 'fm-send.sh', f'fm-{target}', '--fire-and-forget',
                             hashlib.sha256(f'{key}-{stray_reported[key]}-{now}'.encode()).hexdigest()[:16], text], 20)
                    except ReaderUnavailable as error:
                        print(f'fleet-alarm: stray workspace report for fm-{target} not delivered (fm-send exit {error})',
                              file=sys.stderr)
        elif stray_changes:
            print('\n'.join(text for _, opens, text, _ in stray_changes if opens))
        stuck_state = {repo: dict(value) for repo, value in stored.get('stuck', {}).get(channel, {}).items()}
        stuck_changes = []
        parked_keys_retired = stored.get('stuck_parked_retired', False)
        if channel == 'timer' and not parked_keys_retired:
            stuck_changes = [(key, False, 'Per-branch parked alert retired', None)
                             for key in retired_parked_keys(STATE / 'fleet-alarm.status')]
            parked_keys_retired = True
        if stuck and 'config' not in raw:
            entries, excluded, stacks = navigator_records(home_ids)
            releases = releases_by_repo(entries, stuck, default_release_repo)
            for repo, obs in sorted(stuck.items()):
                stuck_changes.extend(stuck_update(stuck_state.setdefault(repo, {}), obs, now, cfg,
                                                 releases.get(repo, ()), excluded, home_ids, stacks))
        if stuck_changes and channel == 'timer':
            status_path = STATE / 'fleet-alarm.status'
            with status_path.open('a') as status:
                for key, opens, text, _ in stuck_changes:
                    slug = re.sub(r'[^a-z0-9]+', '-', key.lower()).strip('-')
                    status.write(f"{'working' if opens else 'resolved'} [at={int(now)}] [key={slug}]: {text}\n")
            run([BIN / 'fm-fleet-ledger.sh', 'appended', CONFIG, status_path], 3)
            deliveries = {}
            for key, opens, text, target in stuck_changes:
                if opens and target:
                    deliveries.setdefault(target, []).append((key, text))
            for target, opened in deliveries.items():
                try:
                    run([BIN / 'fm-send.sh', f'fm-{target}', '--fire-and-forget',
                         hashlib.sha256(f"stuck-{now}-{'|'.join(key for key, _ in opened)}".encode()).hexdigest()[:16],
                         '\n'.join(text for _, text in opened)], 20)
                except ReaderUnavailable as error:
                    print(f'fleet-alarm: stuck-branch report for fm-{target} not delivered (fm-send exit {error})', file=sys.stderr)
        elif stuck_changes:
            print('\n'.join(text for _, opens, text, _ in stuck_changes if opens))
        new = {key: sorted(set(old.get(key, [])) | ({channel} if key in fresh else set()))
               for key in current}
        new.update(preserved)
        with tempfile.NamedTemporaryFile(mode='w', dir=STATE, prefix='.fleet-alarm-', delete=False) as file:
            json.dump({'conditions': new, 'timer_open': timer_open, 'timer_state': timer_state,
                       'wait': wait_record, 'not_collected': not_collected, 'eased': sorted(eased | {key for key in stored.get('eased', []) if key not in current and key in preserved}),
                       'suspect': {**stored.get('suspect', {}), channel: suspect},
                       'drain': {**stored.get('drain', {}), channel: announced},
                       'drain_peak': peaks,
                       'drain_first_on': {repo: seen for repo, seen in first_on.items() if drain.get(repo, ('on',))[0] == 'on'
                                          or any(said.get(repo) == 'on' for said in {**stored.get('drain', {}), channel: announced}.values())},
                       'ci_slots': {**stored.get('ci_slots', {}), channel: slots_announced},
                       'branch_cap': {**stored.get('branch_cap', {}), channel: branches_announced},
                       'stuck': {**stored.get('stuck', {}), channel: stuck_state}, 'stuck_ahead': ahead_cache,
                       'stuck_parked_retired': parked_keys_retired,
                       'malformed_seen': malformed_seen,
                       'top_seen': {**stored.get('top_seen', {}), channel: top_seen},
                       'queue': {**stored.get('queue', {}), channel: queue_reported},
                       'stray_first': stray_first, 'stray_seen': {**stored.get('stray_seen', {}), channel: stray_seen},
                       'stray': {**stored.get('stray', {}), channel: stray_reported},
                       'tmp_quota': {**stored.get('tmp_quota', {}), channel: tmp_side},
                       'orphans': {**stored.get('orphans', {}), channel: announced_orphans}}, file)
            temporary = file.name
        os.replace(temporary, record)
        if channel == 'timer':
            quota = ('quota unreadable' if 'quota-read' in raw
                     else quota_info.removeprefix(QUOTA_PREFIX) or 'quota not read')
            open_alerts = len(holding)
            unread = f"; PR drain unread: {', '.join(drain_unread)}"[:60] if drain_unread else ''
            unread += f"; stuck-branch unread: {', '.join(stuck_unread)}"[:60] if stuck_unread else ''
            # Every poll reports the branch count, so the cap is visible below it too: count/cap and the three parts, `+` for a partial count.
            counted = ''.join(f"; branch cap {repo} {total}{'+' if partial else ''}/{cap}{', ' + split if split else ''} ({parts})"
                              for repo, (total, cap, parts, partial, split) in sorted(branches.items()))[:130 if any(b[4] for b in branches.values()) else 100]
            summary = ((f'{open_alerts} alert(s) open' if open_alerts else 'no alerts') + f'; {quota}')[:200 - len(counted) - len(unread)] + counted + unread
            print('RUN-RESULT ' + json.dumps({'summary': summary, 'counts': {'alerts': open_alerts}}))


def setup(action):
    command = [sys.executable, str(Path(__file__).resolve()), 'timer']
    if action == 'arm':
        STATE.mkdir(parents=True, exist_ok=True)
        shim = STATE / 'fleet-alarm.check.sh'
        if shim.exists() or shim.is_symlink():
            raise ValueError('check already exists; unregister it before arming again')
        with shim.open('x') as file:
            file.write('#!/usr/bin/env bash\nexport FM_HOME=' + shlex.quote(str(HOME)) +
                       '\nexec ' + shlex.join(command[:-1] + ['check']) + '\n')
        shim.chmod(0o700)
        subprocess.run([BIN / 'fm-check-register.sh', ID], check=True)
        return
    platform, directory = sys.argv[2:]
    directory = Path(directory)
    directory.mkdir(parents=True, exist_ok=True)
    environment = {'FM_HOME': str(HOME), 'PATH': os.environ['PATH']}
    if platform == 'darwin':
        value = dict(Label='com.firstmate.fleet-alarm', ProgramArguments=command,
                     EnvironmentVariables=environment, StartInterval=300, RunAtLoad=True)
        with (directory / 'com.firstmate.fleet-alarm.plist').open('xb') as file:
            plistlib.dump(value, file)
    elif platform == 'linux':
        def quote(value):
            return '"' + value.replace('\\', '\\\\').replace('"', '\\"').replace('%', '%%') + '"'
        service = '[Service]\nType=oneshot\n' + ''.join(
            'Environment=' + quote(k + '=' + v) + '\n' for k, v in environment.items())
        service += 'ExecStart=' + ' '.join(quote(v) for v in command) + '\n'
        with (directory / 'firstmate-fleet-alarm.service').open('x') as file:
            file.write(service)
        with (directory / 'firstmate-fleet-alarm.timer').open('x') as file:
            file.write('[Timer]\nOnBootSec=1min\nOnUnitActiveSec=5min\n'
                       '[Install]\nWantedBy=timers.target\n')
    else:
        raise ValueError('platform must be linux or darwin')


if __name__ == '__main__':
    os.umask(0o077)
    try:
        action = sys.argv[1]
        if action in ('check', 'timer') and len(sys.argv) == 2:
            check(action)
        elif (action == 'arm' and len(sys.argv) == 2) or (action == 'timer-files' and len(sys.argv) == 4):
            setup(action)
        else:
            raise ValueError(__doc__)
    except (ValueError, OSError, subprocess.SubprocessError) as error:
        print(f'fleet-alarm: {error}', file=sys.stderr)
        sys.exit(1)
