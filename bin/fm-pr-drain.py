#!/usr/bin/env python3
"""PR-drain state of one project's GitHub repository (the captain's open-PR drain rule).

Usage: fm-pr-drain.py state <project-dir> [<project-name>]
       fm-pr-drain.py open <project-dir>
       fm-pr-drain.py gate <project-dir> [<project-name> [<task-id>]]
       fm-pr-drain.py crossing <owner/repo>
       fm-pr-drain.py thresholds
       fm-pr-drain.py promotion-head
       fm-pr-drain.py branch-cap
       fm-pr-drain.py branch-prs <project-dir>
       fm-pr-drain.py branches-ahead <project-dir>
       fm-pr-drain.py class <value>
       fm-pr-drain.py slots-class <value>
       fm-pr-drain.py branch-exempt <value>
       fm-pr-drain.py evidence < <captain's-intent-text>
       fm-pr-drain.py security <PC-n>

A repository enters drain at THRESHOLD (8) or more eligible open PRs and leaves it only at LIFT (6) or fewer; between the
two it keeps its previous state (Lee, main chat, 2026-12-04T08:38:19Z: "no new property compass work until our PR account
goes down below 8"; the lift point moved to 6 when Lee tapped "Accept all recommendations" on Captain's Log card
pc-drain-hysteresis at 2026-12-09T13:35:27Z, accepting recommendation (a), FLEET-570, after the drain flapped between 7
and 8). The drain applies
only to the projects the home's config/pr-drain-projects lists (one registered project name per line, `#` comments allowed;
same config directory and inheritance as config/ci-slots); any other project reads `off <owner/repo> <n> (not in
config/pr-drain-projects: ...)` however many PRs it has, and so does every project when the file is absent. An eligible PR is
a ready (non-draft) open PR that is not a promotion PR (head branch `staging`, or base `main` with head `release/*-promote`) and does not carry the label `held`. The label
is the one hold signal: a PR waiting for the captain's merge word, held for a release day (Wednesday) or held for another
home's wait is left out only when its holding home labels it. No local task record or cached home summary is read, so every
home on every machine counts the same PRs from the same GitHub list.
One function, tally, counts for state and open, so the two read the same PRs. A landing pile (a PR whose head branch
starts `landing/pile-`) is a landing vehicle, not work, so it is never counted, whatever its body says and whether or not
it is a draft; the member PRs it carries stay open and count on their own as ordinary PRs.
A stack counts once: an open PR whose base branch is the head branch of another open PR folds into the bottom PR of its
chain (fold_stacks), whose draft and held state decide the stack; the branch cap still counts each member.
state prints one line and exits 0:
  on <owner/repo> <open>       in drain
  off <owner/repo> <open>      not in drain
  unknown <owner/repo> <why>   GitHub or config/pr-drain-projects could not be read
  none                         the clone's origin is not on github.com, so the rule does not apply
The eligible count comes from GitHub itself (one `gh pr list` of open PRs, no walk-back through closed PRs). The previous
state comes from the drain record, which GitHub holds, one per repository: the repository label `fm-pr-drain` (DRAIN_LABEL),
whose description is `on` or `off`. It is written (`gh label create --force`) only when a read crosses a bound and the
record does not already hold that side: a count of THRESHOLD or more records `on`, LIFT or fewer records `off`, and a count
between them reads the recorded side. Every home on every machine, the fleet alarm's reads included, reads and updates that
one record, so every home reads the same side (FLEET-636). Two homes writing at once each write the side their own count
decides, so the record always holds the side of a recent crossing. With no record (no such label) or an unreadable one (a
GitHub error, or a description other than `on` or `off`) a count between the bounds reads `on`, with a note, and records
nothing: a missing record is never taken as `off`. A record that cannot be written leaves the answer of that read
unchanged. Only a listed, not switched-off project with a readable count touches the record. FM_PR_DRAIN_TIMEOUT (default
20) bounds each read in seconds.
The read that writes the drain record first writes the crossing record (FLEET-789): a second repository label,
`fm-pr-drain-crossing` (CROSSING_LABEL), whose description is `<side> <count> <UTC time>`, that read's own side, eligible
count and time, so an `off` crossing names the count that released the drain. It is a separate label because code from
before it reads any drain-record description other than `on` or `off` as unreadable. A failed crossing write never stops
the drain-record write; the next crossing writes both again.
crossing <owner/repo> prints that record as one line (bin/fm-fleet-alarm.py's OFF notice reads it):
  crossing <owner/repo> <side> <count> <time>   the last crossing a read recorded
  unrecorded <owner/repo> <why>                 no crossing record, or GitHub or its description could not be read
When the home's config/pr-drain-off also lists a listed project (same format and inheritance), state prints
`off <owner/repo> <n> (drain off by config/pr-drain-off)`: Lee, main chat, 2026-11-26T14:29:24Z: "pr drain: go with (a) -
switch the drain off for PropertyCompass2 now and amend the rule by PR so only the CI-slot gate holds PRs". A malformed
pr-drain-off (unreadable, or a project named twice) is named in the line and ignored; a malformed pr-drain-projects makes
the state unknown. gate, open and the CI-slot count are unchanged.
open prints one line, the CI-slot count (P: the eligible count state reads, so drafts, promotion PRs, PRs labelled `held`
and landing piles are left out) that bin/fm-fleet-alarm.py compares with a project's
CI slots (config/ci-slots; bin/fm-project-capacity-lib.sh owns it), from one `gh pr list` read:
  open <owner/repo> <n>        the repository has n eligible open PRs
  unknown <owner/repo> <why>   GitHub could not be read
  none                         the clone's origin is not on github.com
thresholds prints `start <THRESHOLD> lift <LIFT>`, the two bounds, for bin/fm-fleet-alarm.py's drain notices.
promotion-head prints PROMOTION_HEAD (`staging`), never a release/*-promote head, for bin/fm-pr-merge.sh's dead-base guard.
branch-cap prints the working-branch cap, 2 x the PR cap THRESHOLD (Lee, main chat, 2026-12-06T13:55:34Z: "Limit the number of
working branches on PC2 to 2X the available PR slots - ~16"). branch-prs prints the first of the cap's three parts, from one
`gh pr list` read: every open PR of the clone's repository that is a working branch, drafts and held PRs included, and
promotion PRs and landing piles (landing vehicles, not work) left out:
  open <owner/repo> <n>        the repository has n open PR branches, then one `head <branch>` line for each
  unknown <owner/repo> <why>   GitHub could not be read
  none                         the clone's origin is not on github.com
bin/fm-project-capacity-lib.sh (fm_project_branches) owns the other two parts and the sum; bin/fm-spawn.sh holds a fresh
ship at the cap.
branches-ahead prints the remote branches that carry commits ahead of origin's `staging` and have no open PR, from
GitHub's GraphQL API (read-only; bin/fm-fleet-alarm.py's stuck-branch alarm reads it; FM_PR_DRAIN_TIMEOUT bounds each page):
  ahead <owner/repo> <n>      n such branches, then one `branch <name> <commits-ahead>` line for each, then one
                              `open <name>` line for each branch that is the head of an open PR (not counted in n)
  unknown <owner/repo> <why>  GitHub could not be read, or a page of it was cut short
  none                        the clone's origin is not on github.com
`staging`, the default branch and the landing vehicles (head branch under `landing/`: piles and release cuts, which Slarti
lands) are left out, as is a branch whose comparison GitHub could not give. A branch that is behind staging by nothing has
its commits in staging already and is not listed.
gate is the worker's pre-PR check, run just before it opens a pull request (bin/fm-dod-lib.sh writes the step into
a brief, passing the task id). It prints one line:
  hold <reason>               exit 1: a no-PR order, a PR freeze, the home's pre-open check or the PR drain applies, so the worker pushes its branch and stops
  open <owner/repo>           no hold applies
  unknown <owner/repo> <why>  config/pr-freeze, the production version or the home's pre-open check could not be read; never a silent open
  none                        the clone's origin is not on github.com (a task no-PR order still holds)
No cap on open PRs exists: the CI slots cap running gates, never open PRs (Lee, main chat, 2026-11-24T07:55:24Z: "I don't
want you limiting the number of slots or anything like that. We need to keep pressing."). Four things hold, in this order:
  state/<task-id>.no-pr       the task's own order (contents: the reason). bin/fm-brief.sh --no-pr writes the brief line,
                              bin/fm-spawn.sh writes the file at launch, bin/fm-teardown.sh removes it.
  config/pr-freeze            a project release freeze, same config directory as config/ci-slots. The first line is the
                              reason. An optional `project <name>` line limits it to that registered project (without one
                              it holds every project the home gates). An optional `until-live <version-url>` line ends the
                              freeze once the JSON `version` field at that URL equals the project's
                              origin/<default branch>:VERSION (read from the local clone, no fetch); while they differ the
                              freeze holds. Any other line, a missing VERSION or an unreadable URL reads `unknown`.
  config/pr-open-check        a home's own pre-open check, after the freeze and before the drain, for every class (the home's
                              command decides its own exemptions). One line, `<command...>`, run as `<command...> <task-id>`
                              with a FM_PR_OPEN_CHECK_TIMEOUT-second limit (default 90): exit 0 no hold, exit 1 `hold` with
                              its first stdout line (a leading `hold: ` stripped), any other exit, a crash or a timeout
                              `unknown`. No file, or no task id, is no check.
  the PR drain                while state() reads `on` for the project, gate prints `hold` for a task unless the task's
                              declared drain class is a drain exemption (DRAIN_OPEN: cve, security, sdlc-fix, brittle-test, gate-speed or a LANDING job). The class is the brief's
                              `PR drain: <class>` line (data/<task-id>/brief.md); a security or cve class that
                              bin/fm-spawn.sh could not prove (state/<task-id>.meta pr_drain_unexempt=1), no class, no task id
                              production-outage and lee-explicit (work Lee named is exempt from the CI-slots cap, not from the drain) are all held. Fleet rules section 3: the drain stops every new non-fix
                              pull request; a product bug fix does not open. It is the drain's own count (THRESHOLD, LIFT),
                              read only for a project config/pr-drain-projects lists (PropertyCompass2), so every other
                              project is never held by it; an unreadable drain state is `open`, as for the worker's own
                              state check. The hold applies to opening a PR, never to starting or building a ship.
FM_PR_FREEZE_VERSION_READER names an executable that replaces the HTTP read (tests): it gets the URL as its argument and
prints the JSON. FM_PR_DRAIN_TIMEOUT bounds the read.
class exits 0 when <value> is a recognised drain declaration: an exemption class (cve, security, sdlc-fix, brittle-test, gate-speed, lee-explicit) or a landing job (restack,
red-gate-fix, returned-pr-fix, review) or `production-outage` (a declaration that only skips the CI-slots cap and
is still held by the drain, fleet rules v39 and section 3), and 2 otherwise. bin/fm-brief.sh --pr-drain writes it into a
brief and bin/fm-spawn.sh reads it back.
slots-class exits 0 when <value> is a drain declaration that also bypasses the CI-slots cap: production-outage, cve,
security, lee-explicit and the four landing jobs; sdlc-fix, brittle-test and gate-speed stay held. It is
bin/fm-brief.sh's one list of the classes whose briefs carry no CI slots check.
branch-exempt exits 0 when <value> is a drain exemption class (EXEMPT: cve, security, sdlc-fix, brittle-test, gate-speed,
lee-explicit), the classes a ship may declare to start past the branch cap; landing jobs and production-outage are not.
bin/fm-spawn.sh reads it, so the cap and the drain share one list.
evidence reads a brief's `## Captain's intent` section body on stdin (bin/fm-spawn.sh extracts it with
bin/fm-brief-heading-lib.sh) and exits 0 when it holds a quoted captain instruction with a timestamp,
the proof a `lee-explicit` brief needs: at least one double-quoted span, and an ISO-8601 UTC timestamp (YYYY-MM-DDTHH:MM:SSZ) on the same line as a quote or on the line before it.
It exits 2 and names what is missing otherwise. It does not check that the quote is real.
security reads the Linear item <PC-n> (read-only) and exits 0 when it carries the label `security` (any case)
and its priority is Urgent (1) or High (2), the proof a `security` or `cve` brief needs (fleet rules s3: high or critical
security fixes start at once; Lee, main chat, 2026-12-04T10:37:45Z). It exits 2 and names the item and what is missing otherwise, including when Linear
cannot be read. Linear is read through one helper, read_item: a read-only GraphQL query authenticated by
`linear-token header --print-to-pipe` (the credential linear-axi uses; never printed or stored).
FM_PR_DRAIN_LINEAR_READER names an executable that replaces it (tests): it gets the item id as its argument and
prints JSON such as {"priority": 1, "labels": ["Bug", "security"]}. FM_PR_DRAIN_LINEAR_URL replaces the GraphQL
endpoint (tests).
"""
import json
import os
import re
import signal
import subprocess
import sys
import time
import urllib.request

BIN = os.path.dirname(os.path.abspath(__file__))
# Lee, main chat, 2026-12-04T08:38:19Z: "no new property compass work until our PR account goes down below 8. So I'm changing it from 24 to 8."
THRESHOLD = 8
# FLEET-570: Lee tapped "Accept all recommendations" on Captain's Log card pc-drain-hysteresis at 2026-12-09T13:35:27Z,
# accepting its recommendation (a): keep the start at 8 and lift the drain only at 6.
LIFT = 6
PROMOTION_HEAD = 'staging'
# FLEET-979: a release is promoted into main from a branch such as release/v1.88.0-promote.
RELEASE_PROMOTE = re.compile(r'release/.+-promote')
# The drain record (FLEET-636): one repository label whose description is the side, `on` or `off`. GitHub holds it, so every
# home on every machine reads and writes the same record.
DRAIN_LABEL = 'fm-pr-drain'
DRAIN_LABEL_COLOR = 'BFD4F2'
# The crossing record (FLEET-789): `<side> <count> <time>` of the read that last wrote the drain record. A label of its own,
# because older code reads a drain-record description other than `on` or `off` as unreadable.
CROSSING_LABEL = 'fm-pr-drain-crossing'
CROSSING = re.compile(r'^(on|off) ([0-9]+) (\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z)$')
REPO = re.compile(r'^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$')
# The one hold signal: the label a holding home sets on a PR it holds (Wednesday pile, waiting for the captain's word) and
# removes when the hold ends. The PR uses no CI slot, so it leaves the slot counts; every home reads it from GitHub.
HELD_LABEL = 'held'
# A landing pile (Slarti's merge train: several member PRs merged onto one branch, gated once on its merged tree) is a PR
# whose head branch starts with PILE_HEAD. It is a landing vehicle, not work, so tally leaves it out; its members stay open
# and count on their own. Piles are told by head branch only, never by title or body wording.
PILE_HEAD = 'landing/pile-'
EXEMPT = ('cve', 'security', 'sdlc-fix', 'brittle-test', 'gate-speed', 'lee-explicit')
LANDING = ('restack', 'red-gate-fix', 'returned-pr-fix', 'review')
# The classes whose PR opening gate() lets through while the drain is on: fleet rules section 3 exempts only SDLC fixes,
# drain-rate work (brittle-test, gate-speed, landing work) and high or critical security fixes. lee-explicit is in EXEMPT
# (it starts past the branch cap and skips the CI-slots cap) but is not a drain exemption: the drain still holds its PR.
DRAIN_OPEN = ('cve', 'security', 'sdlc-fix', 'brittle-test', 'gate-speed') + LANDING
# Not a drain exemption (fleet rules v39: the drain still holds an outage fix's PR), but still a recognised declaration:
# fleet rules section 3 keeps production outages exempt from the CI-slots cap (SLOTS_EXEMPT).
SLOTS_ONLY = ('production-outage',)
# The classes that bypass the CI-slots cap (config/ci-slots): drain exemptions that carry real urgency or the
# captain's word, and the landing jobs, which open no new PR. sdlc-fix, brittle-test and gate-speed stay held.
SLOTS_EXEMPT = SLOTS_ONLY + ('cve', 'security', 'lee-explicit') + LANDING
STAMP = re.compile(r'\b\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(?::\d{2}(?:\.\d+)?)?Z\b')
ITEM = re.compile(r'^PC-[0-9]+$')
PRIORITIES = {1: 'Urgent', 2: 'High'}
QUOTE = re.compile(r'"[^"\n]+"')
ORIGIN = re.compile(r'^(?:git@github\.com:|ssh://git@github\.com/|https://github\.com/)'
                    r'([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+?)(?:\.git)?/?$')


def gh(repo, *args):
    result = subprocess.run(['gh', 'pr', 'list', '-R', repo, *args], stdin=subprocess.DEVNULL,
                            capture_output=True, text=True,
                            timeout=float(os.environ.get('FM_PR_DRAIN_TIMEOUT', 20)), check=False)
    if result.returncode:
        raise ValueError((result.stderr.strip().splitlines() or ['gh failed'])[0][:160])
    return json.loads(result.stdout)


def repo_of(project):
    """The clone's origin as owner/repo, or None when it is not on github.com."""
    # The configured URL first, then its insteadOf expansion, so either spelling of a GitHub origin counts.
    match = None
    for argv in (['config', '--get', 'remote.origin.url'], ['remote', 'get-url', 'origin']):
        origin = subprocess.run(['git', '-C', project, *argv], capture_output=True, text=True,
                                check=False).stdout.strip()
        match = match or ORIGIN.match(origin)
    return match.group(1) if match else None


def is_promotion(head, base):
    """A promotion PR: head `staging` into any base, or a release promotion (base `main`, head `release/<x>-promote`)."""
    return head == PROMOTION_HEAD or (base == 'main' and bool(RELEASE_PROMOTE.fullmatch(head or '')))


def normal(pr):
    """One PR from `gh pr list --json` as the fields every count reads."""
    return {'number': pr.get('number'), 'createdAt': pr.get('createdAt'), 'closedAt': pr.get('closedAt'),
            'isDraft': bool(pr.get('isDraft')), 'url': pr.get('url') or '', 'head': pr.get('headRefName') or '',
            'base': pr.get('baseRefName') or '',
            'body': pr.get('body') or '', 'promotion': is_promotion(pr.get('headRefName'), pr.get('baseRefName')),
            'labelHeld': any(label.get('name') == HELD_LABEL for label in pr.get('labels') or [])}


def open_prs(project):
    """(repo, [normalised open PRs]) for the clone's open PRs, or a one-line answer string:
    `unknown <owner/repo> <why>` when GitHub cannot be read, or `none` off github.com."""
    repo = repo_of(project)
    if not repo:
        return 'none'
    try:
        prs = gh(repo, '--state', 'open', '--limit', '1000', '--json', 'number,createdAt,isDraft,url,headRefName,baseRefName,labels,body')
        return repo, [normal(pr) for pr in prs]
    except (ValueError, KeyError, TypeError, OSError, subprocess.TimeoutExpired, AttributeError) as error:
        return f'unknown {repo} GitHub unreadable: {error}'.replace('\n', ' ')


def fold_stacks(prs):
    """A stack counts once (Lee, main chat, 2026-12-13T15:24:29Z: "a"): an open PR whose base branch is the head branch of
    another open PR joins that PR's chain, and only the bottom PR of the chain stays in the list, so the bottom's draft and
    held state decide the whole stack. A promotion PR (is_promotion) is never a chain's bottom, so a PR based on its
    head branch stays its own. A base whose PR is closed or merged is not in the list, so that PR counts normally. The branch cap reads
    the unfolded list."""
    owner = {}
    for pr in prs:
        if pr['head'] and not pr['promotion']:
            owner.setdefault(pr['head'], pr)
    folded = set()
    for pr in prs:
        parent = owner.get(pr['base'])
        # A PR is never its own parent, and a cycle (a based on b, b based on a) is left unfolded rather than emptied.
        seen = {pr['head']}
        while parent and parent['head'] not in seen:
            seen.add(parent['head'])
            if not owner.get(parent['base']):
                folded.add(id(pr))
                break
            parent = owner.get(parent['base'])
    return [pr for pr in prs if id(pr) not in folded]


def tally(prs):
    """The one count behind `state` and `open`, from the GitHub list alone. Returns a dict: `units`, the eligible PRs
    (ready, not a promotion PR, not a landing pile, not labelled held), and the counts left out of it: `drafts`,
    `promotion`, `piles` (ready landing piles) and `labelled` (labelled held). `labelled` PRs use no CI slot, so `units`
    is the CI-slot count (state and open)."""
    piles = [pr for pr in prs if pr['head'].startswith(PILE_HEAD)]
    prs = [pr for pr in prs if not pr['head'].startswith(PILE_HEAD)]
    prs = fold_stacks(prs)
    ready = [pr for pr in prs if not pr['isDraft'] and not pr['promotion']]
    return {'units': [pr for pr in ready if not pr['labelHeld']], 'drafts': sum(1 for pr in prs if pr['isDraft']),
            'promotion': sum(1 for pr in prs if pr['promotion'] and not pr['isDraft']),
            'labelled': sum(1 for pr in ready if pr['labelHeld']), 'piles': sum(1 for pr in piles if not pr['isDraft'])}


def open_count(project):
    """The CI-slot count of the clone's repository, as one line like state: `open <owner/repo> <n>`."""
    found = open_prs(project)
    if isinstance(found, str):
        return found
    repo, prs = found
    return f"open {repo} {len(tally(prs)['units'])}"


def branch_cap():
    """The working-branch cap: twice the PR cap, so it follows THRESHOLD and is never written down a second time."""
    return 2 * THRESHOLD


def branch_prs(project):
    """The open-PR part of the branch cap, as one line like open: `open <owner/repo> <n>`."""
    found = open_prs(project)
    if isinstance(found, str):
        return found
    repo, prs = found
    work = [pr for pr in prs if not pr['promotion'] and not pr['head'].startswith(PILE_HEAD)]
    # One `head <branch>` line per counted PR follows the count, so the caller counts a task's branch that already
    # has one of these PRs once (bin/fm-project-capacity-lib.sh fm_project_branch_records).
    return '\n'.join([f"open {repo} {len(work)}"] + [f"head {pr['head']}" for pr in work if pr['head']])


AHEAD_QUERY = ('query($owner:String!,$name:String!,$after:String){repository(owner:$owner,name:$name){defaultBranchRef{name} '
               'refs(refPrefix:"refs/heads/",first:100,after:$after){pageInfo{hasNextPage endCursor} nodes{name '
               'compare(headRef:"' + PROMOTION_HEAD + '"){behindBy} associatedPullRequests(first:1,states:OPEN){totalCount}}}}}')
# A repository with more branches than this many pages (100 each) is read as cut short, never as complete.
AHEAD_PAGES = 30
LANDING_HEAD = 'landing/'


def branches_ahead(project):
    """Branches with commits ahead of staging and no open PR, as `ahead <owner/repo> <n>` and one `branch <name> <n>` line
    each, then one `open <name>` line for every branch that is the head of an open PR (same read). Branch.compare(headRef: staging) takes the branch as base, so its behindBy is the branch's commits ahead of staging."""
    repo = repo_of(project)
    if not repo:
        return 'none'
    owner, name = repo.split('/')
    found, heads, after = [], [], None
    try:
        for _ in range(AHEAD_PAGES):
            argv = ['gh', 'api', 'graphql', '-f', f'query={AHEAD_QUERY}', '-f', f'owner={owner}', '-f', f'name={name}']
            if after:
                argv += ['-f', f'after={after}']
            result = subprocess.run(argv, stdin=subprocess.DEVNULL, capture_output=True, text=True,
                                    timeout=float(os.environ.get('FM_PR_DRAIN_TIMEOUT', 20)), check=False)
            if result.returncode:
                raise ValueError((result.stderr.strip().splitlines() or ['gh failed'])[0][:160])
            data = json.loads(result.stdout)['data']['repository']
            skip = {PROMOTION_HEAD, (data.get('defaultBranchRef') or {}).get('name')}
            for node in data['refs']['nodes']:
                if node['associatedPullRequests']['totalCount']:
                    heads.append(node['name'])
                ahead = (node.get('compare') or {}).get('behindBy')
                if (isinstance(ahead, int) and ahead > 0 and node['name'] not in skip and not node['name'].startswith(LANDING_HEAD)
                        and not node['associatedPullRequests']['totalCount']):
                    found.append((node['name'], ahead))
            info = data['refs']['pageInfo']
            if not info['hasNextPage']:
                return '\n'.join([f'ahead {repo} {len(found)}'] + [f'branch {n} {a}' for n, a in found]
                                 + [f'open {n}' for n in heads])
            after = info['endCursor']
        raise ValueError(f'more than {AHEAD_PAGES} pages of branches')
    except (ValueError, KeyError, TypeError, OSError, subprocess.TimeoutExpired, AttributeError) as error:
        return f'unknown {repo} GitHub unreadable: {error}'.replace('\n', ' ')


def project_mode(flag, name):
    """What bin/fm-project-mode.sh answers for a project (S or the drain-off switch), or raises ValueError when it refuses."""
    out = subprocess.run([os.path.join(BIN, 'fm-project-mode.sh'), flag, name], stdin=subprocess.DEVNULL,
                         capture_output=True, text=True, check=False,
                         timeout=float(os.environ.get('FM_PR_DRAIN_TIMEOUT', 20)))
    if out.returncode:
        raise ValueError((out.stderr.strip().splitlines() or ['unreadable'])[0][:160])
    return out.stdout.strip()


TASK_ID = re.compile(r'^[A-Za-z0-9][A-Za-z0-9._-]*$')


def home_dir(sub, override):
    return os.environ.get(override) or os.path.join(os.environ.get('FM_HOME') or os.path.dirname(BIN), sub)


def task_no_pr(task):
    """The reason in state/<task>.no-pr, or None when the task has no such order."""
    if not task:
        return None
    path = os.path.join(home_dir('state', 'FM_STATE_OVERRIDE'), f'{task}.no-pr')
    if not os.path.isfile(path):
        return None
    try:
        with open(path, encoding='utf-8') as handle:
            return handle.readline().strip() or 'open no pull request for this task'
    except OSError:
        return 'open no pull request for this task'


def live_version(url):
    """The `version` field of the JSON at url, as a string. Raises ValueError when it cannot be read."""
    reader = os.environ.get('FM_PR_FREEZE_VERSION_READER')
    timeout = float(os.environ.get('FM_PR_DRAIN_TIMEOUT', 20))
    try:
        if reader:
            body = subprocess.run([reader, url], stdin=subprocess.DEVNULL, capture_output=True, text=True,
                                  timeout=timeout, check=True).stdout
        else:
            if not url.startswith(('https://', 'http://')):
                raise ValueError('the version URL is not http or https')
            with urllib.request.urlopen(url, timeout=timeout) as response:
                body = response.read().decode('utf-8')
        version = json.loads(body)['version']
    except (OSError, subprocess.SubprocessError, KeyError, TypeError, UnicodeDecodeError, json.JSONDecodeError) as error:
        raise ValueError(f'production version unreadable: {error}'.replace('\n', ' ')[:200])
    if not isinstance(version, str) or not version.strip():
        raise ValueError('production version unreadable: no version string')
    return version.strip()


def main_version(project):
    """The project's origin/<default branch>:VERSION from the local clone. Raises ValueError when it cannot be read."""
    ref = subprocess.run(['git', '-C', project, 'symbolic-ref', '--short', 'refs/remotes/origin/HEAD'],
                         capture_output=True, text=True, check=False).stdout.strip() or 'origin/main'
    out = subprocess.run(['git', '-C', project, 'show', f'{ref}:VERSION'], capture_output=True, text=True, check=False)
    if out.returncode or not out.stdout.strip():
        raise ValueError(f'{ref}:VERSION is unreadable')
    return out.stdout.strip()


def freeze_hold(project, name):
    """None when no freeze holds, `hold <reason>` while one does, or `unknown <why>` when config/pr-freeze or the version
    cannot be read."""
    path = os.path.join(home_dir('config', 'FM_CONFIG_OVERRIDE'), 'pr-freeze')
    if not os.path.exists(path):
        return None
    try:
        with open(path, encoding='utf-8') as handle:
            lines = [line.strip() for line in handle if line.strip() and not line.strip().startswith('#')]
    except (OSError, UnicodeDecodeError) as error:
        return f'unknown config/pr-freeze is unreadable: {error}'.replace('\n', ' ')
    if not lines:
        return 'unknown config/pr-freeze has no reason line'
    reason, url, scope = lines[0], None, None
    for line in lines[1:]:
        key, _, value = line.partition(' ')
        if key == 'until-live' and value.strip() and url is None:
            url = value.strip()
        elif key == 'project' and value.strip() and scope is None:
            scope = value.strip()
        else:
            return f'unknown config/pr-freeze has an unrecognised line: {line[:80]}'
    if scope is not None and scope != name:
        return None
    if url is None:
        return f'hold {reason}'
    try:
        live, main = live_version(url), main_version(project)
    except ValueError as error:
        return f'unknown {error}'
    return None if live == main else f'hold {reason} (production serves {live}, main VERSION is {main})'


def task_drain_class(task):
    """The PR drain class a task's brief declares (its `PR drain: <class>` line under `# Setup`, written by
    bin/fm-brief.sh --pr-drain), or '' when the task declares none, has no brief or its brief is unreadable. A security
    or cve declaration that bin/fm-spawn.sh could not prove (state/<task>.meta carries pr_drain_unexempt=1) counts as
    none. The class is read from this one line, never inferred from the task's wording."""
    if not task:
        return ''
    try:
        with open(os.path.join(home_dir('data', 'FM_DATA_OVERRIDE'), task, 'brief.md'), encoding='utf-8') as handle:
            found = [m.group(1) for m in (re.match(r'PR drain: (\S+)$', line.rstrip('\n')) for line in handle) if m]
    except (OSError, UnicodeDecodeError):
        return ''
    if not found:
        return ''
    try:
        with open(os.path.join(home_dir('state', 'FM_STATE_OVERRIDE'), f'{task}.meta'), encoding='utf-8') as handle:
            if any(line.rstrip('\n') == 'pr_drain_unexempt=1' for line in handle):
                return ''
    except (OSError, UnicodeDecodeError):
        pass
    return found[0]


PRE_OPEN_TIMEOUT = 90


def pre_open_hold(task, repo):
    """None when no home check holds, `hold <reason>` or `unknown <repo> <why>` when config/pr-open-check does. The file
    names one command (one line, `#` comments allowed), run as `<command...> <task-id>` with a stated timeout of
    FM_PR_OPEN_CHECK_TIMEOUT seconds (default 90): exit 0 is no hold, exit 1 holds with its first stdout line (a leading
    `hold: ` stripped), and any other exit, a crash or a timeout is `unknown`, which the brief treats as hold. A missing
    file, or no task id, is no check."""
    path = os.path.join(home_dir('config', 'FM_CONFIG_OVERRIDE'), 'pr-open-check')
    if not task or not os.path.exists(path):
        return None
    try:
        with open(path, encoding='utf-8') as handle:
            lines = [line.strip() for line in handle if line.strip() and not line.strip().startswith('#')]
        argv = lines[0].split() if lines else []
    except (OSError, UnicodeDecodeError) as error:
        return f'unknown {repo} config/pr-open-check is unreadable: {error}'.replace('\n', ' ')
    if not argv:
        return f'unknown {repo} config/pr-open-check names no command'
    timeout = float(os.environ.get('FM_PR_OPEN_CHECK_TIMEOUT', PRE_OPEN_TIMEOUT))
    try:
        run = subprocess.Popen([*argv, task], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                               text=True, start_new_session=True)
    except (OSError, ValueError) as error:
        return f'unknown {repo} pre-open check failed to run: {error}'.replace('\n', ' ')[:200]
    try:
        stdout, _ = run.communicate(timeout=timeout)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(run.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        run.wait()
        return f'unknown {repo} pre-open check timed out after {timeout:g}s'
    if run.returncode == 0:
        return None
    if run.returncode == 1:
        first = (stdout.strip().splitlines() or [''])[0].strip().removeprefix('hold: ').strip()
        return f'hold {first or "the home pre-open check holds this PR opening"}'
    return f'unknown {repo} pre-open check exited {run.returncode}'


def gate(project, name, task=None):
    """The worker's pre-PR check as one line: `hold <reason>` (a task no-PR order, a project freeze, then the PR drain),
    `unknown <owner/repo> <why>`, `open <owner/repo>`, or `none` off github.com.
    After the freeze and before the drain, a home's config/pr-open-check command (pre_open_hold) may hold or read unknown,
    for every class, drain-exempt ones included: the home's command decides its own exemptions.
    The PR drain holds a PR opening, never a ship start: while state() reads `on` for the project (only a project
    config/pr-drain-projects lists, which is PropertyCompass2 in practice), a task whose declared class is not a drain
    exemption (DRAIN_OPEN: not lee-explicit, which only skips the CI-slots and branch caps) gets `hold`. An unreadable drain state never holds (state() already says `unknown`).
    No open-PR count cap exists beyond the drain's own thresholds (cc2be422 removed it)."""
    reason = task_no_pr(task)
    if reason:
        return f'hold {reason}'
    repo = repo_of(project)
    if not repo:
        return 'none'
    frozen = freeze_hold(project, name)
    if frozen is not None:
        return frozen.replace('unknown ', f'unknown {repo} ', 1) if frozen.startswith('unknown ') else frozen
    held = pre_open_hold(task, repo)
    if held is not None:
        return held
    if task_drain_class(task) in DRAIN_OPEN:
        return f'open {repo}'
    drain = state(project, name).split()
    if drain and drain[0] == 'on':
        return (f'hold PR drain: {repo} has {drain[2]} eligible open PRs and takes no new pull requests until '
                f'{LIFT} or fewer; only an SDLC fix, drain-rate work, landing work or a high or critical security fix opens')
    return f'open {repo}'


def state(project, name=None):
    repo = repo_of(project)
    if not repo:
        return 'none'
    name = name or os.path.basename(os.path.abspath(project))
    try:
        listed = project_mode('--pr-drain-projects', name) == 'listed'
    except (ValueError, OSError, subprocess.TimeoutExpired) as error:
        return f'unknown {repo} config/pr-drain-projects is unreadable: {error}'.replace('\n', ' ')
    note = ''
    switched_off = False
    try:
        switched_off = project_mode('--pr-drain-off', name) == 'off'
    except (ValueError, OSError, subprocess.TimeoutExpired) as error:
        note = f' (config/pr-drain-off is malformed and ignored: {error})'
    found = open_prs(project)
    if isinstance(found, str):
        return found
    count = len(tally(found[1])['units'])
    if not listed:
        return f'off {found[0]} {count} (not in config/pr-drain-projects: the drain applies only to the projects it lists)'
    if switched_off:
        return f'off {found[0]} {count} (drain off by config/pr-drain-off)'
    side, held = latch(found[0], count)
    return f"{side} {found[0]} {count}{held}{note}"


def drain_gh(*argv):
    """One `gh` call for the drain record, as (returncode, stdout, stderr)."""
    result = subprocess.run(['gh', *argv], stdin=subprocess.DEVNULL, capture_output=True, text=True,
                            timeout=float(os.environ.get('FM_PR_DRAIN_TIMEOUT', 20)), check=False)
    return result.returncode, result.stdout, result.stderr


def read_label(repo, label, valid, wanted):
    """The description of repository label `label` on GitHub: (description | None, why-unreadable | None). None with no
    reason is a missing label; a reason names a label that could not be read or whose description fails valid()."""
    where = f'{"drain" if label == DRAIN_LABEL else "crossing"} record (label {label} on {repo})'
    try:
        code, out, err = drain_gh('api', f'repos/{repo}/labels/{label}')
        if code:
            if 'HTTP 404' in err:
                return None, None
            raise ValueError((err.strip().splitlines() or ['gh failed'])[0][:120])
        description = json.loads(out).get('description')
        if not isinstance(description, str) or not valid(description):
            raise ValueError(f'description is {description!r}, not {wanted}')
        return description, None
    except (ValueError, AttributeError, OSError, subprocess.TimeoutExpired) as error:
        return None, f'{where} is unreadable: {error}'.replace('\n', ' ')[:160]


def read_record(repo):
    """The side the drain record on GitHub holds for repo: ('on' | 'off' | None, why-unreadable | None)."""
    return read_label(repo, DRAIN_LABEL, lambda d: d in ('on', 'off'), 'on or off')


def crossing(repo):
    """The crossing record of repo as one line: `crossing <repo> <side> <count> <time>` or `unrecorded <repo> <why>`."""
    found, broken = read_label(repo, CROSSING_LABEL, CROSSING.match, '<side> <count> <time>')
    if found:
        return f'crossing {repo} {found}'
    return f'unrecorded {repo} {broken or f"no crossing record (label {CROSSING_LABEL} on {repo})"}'


def latch(repo, count):
    """(side, note) for repo at count: the hysteretic drain side, from and into the drain record on GitHub (module notes)."""
    side = 'on' if count >= THRESHOLD else 'off' if count <= LIFT else None
    recorded, broken = read_record(repo)
    if side is None:
        if recorded:
            return recorded, ''
        return 'on', f' ({broken or "no drain record for " + repo}; held until {LIFT} or fewer)'
    if recorded != side:
        # The crossing record first, so whenever this code flips the drain record the crossing record already holds this read. A write that fails
        # leaves this read's answer unchanged; the next crossing read writes both again.
        stamp = time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())
        for label, description in ((CROSSING_LABEL, f'{side} {count} {stamp}'), (DRAIN_LABEL, side)):
            try:
                drain_gh('label', 'create', label, '-R', repo, '--description', description, '--color', DRAIN_LABEL_COLOR,
                         '--force')
            except (OSError, subprocess.TimeoutExpired):
                pass
    return side, ''


def evidence(text):
    """What a lee-explicit brief's `## Captain's intent` text lacks, as a list (empty when complete)."""
    lines = text.splitlines()
    if not text.strip():
        return ["a '## Captain's intent' section"]
    quoted = [i for i, line in enumerate(lines) if QUOTE.search(line)]
    if not quoted:
        return ['a double-quoted captain instruction']
    if not any(STAMP.search(lines[i]) or (i and STAMP.search(lines[i - 1])) for i in quoted):
        return ['an ISO-8601 UTC timestamp (for example 2026-11-16T18:19:06Z) on the quote line or the line before it']
    return []



def read_item(item):
    """The one Linear read: {'priority': int, 'labels': [names]} for a PC item. Raises ValueError with the reason."""
    reader = os.environ.get('FM_PR_DRAIN_LINEAR_READER')
    timeout = float(os.environ.get('FM_PR_DRAIN_TIMEOUT', 20))
    try:
        if reader:
            out = subprocess.run([reader, item], stdin=subprocess.DEVNULL, capture_output=True, text=True,
                                 timeout=timeout, check=False)
            if out.returncode:
                raise ValueError((out.stderr.strip().splitlines() or ['reader failed'])[0][:160])
            return json.loads(out.stdout)
        token = subprocess.run(['linear-token', 'header', '--print-to-pipe'], stdin=subprocess.DEVNULL,
                               capture_output=True, text=True, timeout=timeout, check=False)
        if token.returncode or not token.stdout.strip():
            raise ValueError('no Linear credential from linear-token')
        query = 'query($id:String!){issue(id:$id){identifier priority labels{nodes{name}}}}'
        request = urllib.request.Request(os.environ.get('FM_PR_DRAIN_LINEAR_URL', 'https://api.linear.app/graphql'),
                                         data=json.dumps({'query': query, 'variables': {'id': item}}).encode(),
                                         headers={'Authorization': token.stdout.strip(), 'Content-Type': 'application/json'})
        try:
            with urllib.request.urlopen(request, timeout=timeout) as response:
                body = json.load(response)
        except Exception:
            # Never echo the exception: a header error can quote the Authorization value.
            raise ValueError('Linear GraphQL read failed') from None
        issue = (body.get('data') or {}).get('issue')
        if not issue:
            raise ValueError('no such item or Linear refused the read')
        return {'priority': issue['priority'], 'labels': [n['name'] for n in issue['labels']['nodes']]}
    except (KeyError, TypeError, OSError, subprocess.TimeoutExpired, json.JSONDecodeError) as error:
        raise ValueError(f'Linear unreadable: {type(error).__name__}') from None


def security(item):
    """What a `security` brief's Linear item lacks, as a list (empty when it qualifies)."""
    if not ITEM.match(item or ''):
        return [f"a Property Compass item id such as PC-123 (got '{item}')"]
    try:
        data = read_item(item)
        labels = {str(name).lower() for name in data['labels']}
        priority = data['priority']
    except (ValueError, KeyError, TypeError) as error:
        return [f'a readable Linear item ({error})']
    missing = []
    if 'security' not in labels:
        missing.append('the label `security`')
    if priority not in PRIORITIES:
        missing.append(f'priority Urgent or High (it is {priority!r})')
    return missing


if __name__ == '__main__':
    if len(sys.argv) in (3, 4) and sys.argv[1] == 'state':
        print(state(sys.argv[2], sys.argv[3] if len(sys.argv) == 4 else None))
    elif len(sys.argv) == 3 and sys.argv[1] == 'open':
        print(open_count(sys.argv[2]))
    elif len(sys.argv) in (3, 4, 5) and sys.argv[1] == 'gate':
        task = sys.argv[4] if len(sys.argv) == 5 else None
        if task is not None and not TASK_ID.match(task):
            print(__doc__, file=sys.stderr)
            sys.exit(2)
        verdict = gate(sys.argv[2], sys.argv[3] if len(sys.argv) >= 4 else os.path.basename(os.path.abspath(sys.argv[2])), task)
        print(verdict)
        sys.exit(1 if verdict.startswith('hold ') else 0)
    elif len(sys.argv) == 3 and sys.argv[1] == 'crossing' and REPO.match(sys.argv[2]):
        print(crossing(sys.argv[2]))
    elif len(sys.argv) == 2 and sys.argv[1] == 'thresholds':
        print(f'start {THRESHOLD} lift {LIFT}')
    elif len(sys.argv) == 2 and sys.argv[1] == 'promotion-head':
        print(PROMOTION_HEAD)
    elif len(sys.argv) == 2 and sys.argv[1] == 'branch-cap':
        print(branch_cap())
    elif len(sys.argv) == 3 and sys.argv[1] == 'branch-prs':
        print(branch_prs(sys.argv[2]))
    elif len(sys.argv) == 3 and sys.argv[1] == 'branches-ahead':
        print(branches_ahead(sys.argv[2]))
    elif len(sys.argv) == 3 and sys.argv[1] == 'slots-class':
        sys.exit(0 if sys.argv[2] in SLOTS_EXEMPT else 2)
    elif len(sys.argv) == 3 and sys.argv[1] == 'branch-exempt':
        sys.exit(0 if sys.argv[2] in EXEMPT else 2)
    elif len(sys.argv) == 3 and sys.argv[1] == 'class':
        sys.exit(0 if sys.argv[2] in EXEMPT + LANDING + SLOTS_ONLY else 2)
    elif len(sys.argv) == 2 and sys.argv[1] == 'evidence':
        missing = evidence(sys.stdin.read())
        if missing:
            print('lee-explicit needs, in the brief\'s "## Captain\'s intent" section: ' + '; '.join(missing), file=sys.stderr)
            sys.exit(2)
    elif len(sys.argv) == 3 and sys.argv[1] == 'security':
        missing = security(sys.argv[2])
        if missing:
            print(f"security needs Linear item {sys.argv[2]} to have: " + '; '.join(missing), file=sys.stderr)
            sys.exit(2)
    else:
        print(__doc__, file=sys.stderr)
        sys.exit(2)
