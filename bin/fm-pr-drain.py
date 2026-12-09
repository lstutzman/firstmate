#!/usr/bin/env python3
"""PR-drain state of one project's GitHub repository (the captain's open-PR drain rule).

Usage: fm-pr-drain.py state <project-dir> [<project-name>]
       fm-pr-drain.py open <project-dir>
       fm-pr-drain.py gate <project-dir> [<project-name> [<task-id>]]
       fm-pr-drain.py thresholds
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
a ready (non-draft) open PR that is not a promotion PR (head branch `staging`) and, where a local task record shows it, not
waiting for the captain's merge word; a PR held for a release day (Wednesday) or another home's wait is left out when its
holding home labels it `held`.
One function, tally, counts for state and open, so the two read the same PRs. A landing pile (a PR whose head branch
starts `landing/pile-`) is a landing vehicle, not work, so it is never counted, whatever its body says and whether or not
it is a draft; the member PRs it carries stay open and count on their own as ordinary PRs.
state prints one line and exits 0:
  on <owner/repo> <open>       in drain
  off <owner/repo> <open>      not in drain
  unknown <owner/repo> <why>   GitHub or config/pr-drain-projects could not be read
  none                         the clone's origin is not on github.com, so the rule does not apply
The eligible count comes from GitHub itself (one `gh pr list` of open PRs, no walk-back through closed PRs). The previous
state comes from the drain record that every home of this user on this machine shares, one file per repository:
<dir>/<owner>-<repo>.json (an `owner/repo: on|off` entry), where <dir> is FM_PR_DRAIN_STATE_DIR, else
$XDG_STATE_HOME/fm-pr-drain, else ~/.local/state/fm-pr-drain. It is written under a lock and replaced atomically, only when a
read crosses a bound: a count of THRESHOLD or more records `on`, LIFT or fewer records `off`, and a count between them
reads the recorded side. Every home's read, and so the fleet alarm's, updates the same record, so every home on the
machine reads the same side; the record is never shared across machines. With no readable record for the repository a
count between the bounds reads `on`, with a note, and records nothing: a missing record is never taken as `off`. A
record that cannot be written leaves the answer of that read unchanged. Only a listed, not
switched-off project with a readable count touches the record. FM_PR_DRAIN_TIMEOUT (default 20) bounds each read in seconds.
When the home's config/pr-drain-off also lists a listed project (same format and inheritance), state prints
`off <owner/repo> <n> (drain off by config/pr-drain-off)`: Lee, main chat, 2026-11-26T14:29:24Z: "pr drain: go with (a) -
switch the drain off for PropertyCompass2 now and amend the rule by PR so only the CI-slot gate holds PRs". A malformed
pr-drain-off (unreadable, or a project named twice) is named in the line and ignored; a malformed pr-drain-projects makes
the state unknown. gate, open and the CI-slot count are unchanged.
open prints one line, the CI-slot count (P: the eligible count state reads, so drafts, promotion PRs, PRs waiting for the
captain, PRs labelled `held` and landing piles are left out) that bin/fm-fleet-alarm.py compares with a project's
CI slots (config/ci-slots; bin/fm-project-capacity-lib.sh owns it), from one `gh pr list` read:
  open <owner/repo> <n>        the repository has n eligible open PRs
  unknown <owner/repo> <why>   GitHub could not be read
  none                         the clone's origin is not on github.com
thresholds prints `start <THRESHOLD> lift <LIFT>`, the two bounds, for bin/fm-fleet-alarm.py's drain notices.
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
  ahead <owner/repo> <n>      n such branches, then one `branch <name> <commits-ahead>` line for each
  unknown <owner/repo> <why>  GitHub could not be read, or a page of it was cut short
  none                        the clone's origin is not on github.com
`staging`, the default branch and the landing vehicles (head branch under `landing/`: piles and release cuts, which Slarti
lands) are left out, as is a branch whose comparison GitHub could not give. A branch that is behind staging by nothing has
its commits in staging already and is not listed.
gate is the worker's pre-PR check, run just before it opens a pull request (bin/fm-dod-lib.sh writes the step into
a brief, passing the task id). It prints one line:
  hold <reason>               exit 1: a no-PR order or a PR freeze applies, so the worker pushes its branch and stops
  open <owner/repo>           no hold applies
  unknown <owner/repo> <why>  config/pr-freeze or the production version could not be read; never a silent open
  none                        the clone's origin is not on github.com (a task no-PR order still holds)
No cap on open PRs exists: the CI slots cap running gates, never open PRs (Lee, main chat, 2026-11-24T07:55:24Z: "I don't
want you limiting the number of slots or anything like that. We need to keep pressing."). Two things hold, task order first:
  state/<task-id>.no-pr       the task's own order (contents: the reason). bin/fm-brief.sh --no-pr writes the brief line,
                              bin/fm-spawn.sh writes the file at launch, bin/fm-teardown.sh removes it.
  config/pr-freeze            a project release freeze, same config directory as config/ci-slots. The first line is the
                              reason. An optional `project <name>` line limits it to that registered project (without one
                              it holds every project the home gates). An optional `until-live <version-url>` line ends the
                              freeze once the JSON `version` field at that URL equals the project's
                              origin/<default branch>:VERSION (read from the local clone, no fetch); while they differ the
                              freeze holds. Any other line, a missing VERSION or an unreadable URL reads `unknown`.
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
import fcntl
import json
import os
import re
import subprocess
import sys
import tempfile
import urllib.request

BIN = os.path.dirname(os.path.abspath(__file__))
# Lee, main chat, 2026-12-04T08:38:19Z: "no new property compass work until our PR account goes down below 8. So I'm changing it from 24 to 8."
THRESHOLD = 8
# FLEET-570: Lee tapped "Accept all recommendations" on Captain's Log card pc-drain-hysteresis at 2026-12-09T13:35:27Z,
# accepting its recommendation (a): keep the start at 8 and lift the drain only at 6.
LIFT = 6
PROMOTION_HEAD = 'staging'
# The one label a holding home sets on a PR it holds (Wednesday pile, waiting for the captain's word) and removes when the
# hold ends: the PR uses no CI slot, so it leaves the slot counts.
HELD_LABEL = 'held'
# A landing pile (Slarti's merge train: several member PRs merged onto one branch, gated once on its merged tree) is a PR
# whose head branch starts with PILE_HEAD. It is a landing vehicle, not work, so tally leaves it out; its members stay open
# and count on their own. Piles are told by head branch only, never by title or body wording.
PILE_HEAD = 'landing/pile-'
EXEMPT = ('cve', 'security', 'sdlc-fix', 'brittle-test', 'gate-speed', 'lee-explicit')
LANDING = ('restack', 'red-gate-fix', 'returned-pr-fix', 'review')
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


def normal(pr):
    """One PR from `gh pr list --json` as the fields every count reads."""
    return {'number': pr.get('number'), 'createdAt': pr.get('createdAt'), 'closedAt': pr.get('closedAt'),
            'isDraft': bool(pr.get('isDraft')), 'url': pr.get('url') or '', 'head': pr.get('headRefName') or '',
            'body': pr.get('body') or '', 'promotion': pr.get('headRefName') == PROMOTION_HEAD,
            'labelHeld': any(label.get('name') == HELD_LABEL for label in pr.get('labels') or [])}


def open_prs(project):
    """(repo, [normalised open PRs]) for the clone's open PRs, or a one-line answer string:
    `unknown <owner/repo> <why>` when GitHub cannot be read, or `none` off github.com."""
    repo = repo_of(project)
    if not repo:
        return 'none'
    try:
        prs = gh(repo, '--state', 'open', '--limit', '1000', '--json', 'number,createdAt,isDraft,url,headRefName,labels,body')
        return repo, [normal(pr) for pr in prs]
    except (ValueError, KeyError, TypeError, OSError, subprocess.TimeoutExpired, AttributeError) as error:
        return f'unknown {repo} GitHub unreadable: {error}'.replace('\n', ' ')


def tally(project, prs):
    """The one count behind `state` and `open`. Returns a dict: `units`, the eligible PRs (ready, not a promotion PR, not a
    landing pile, not labelled held, not waiting for the captain), and the counts left out of it: `drafts`, `promotion`,
    `piles` (ready landing piles), `held` (waiting for the captain, by a task record) and `labelled` (labelled held, no
    record showing them waiting for the captain). `held` and `labelled` PRs use no CI slot, so `units` is the CI-slot
    count (state and open)."""
    piles = [pr for pr in prs if pr['head'].startswith(PILE_HEAD)]
    prs = [pr for pr in prs if not pr['head'].startswith(PILE_HEAD)]
    ready = [pr for pr in prs if not pr['isDraft'] and not pr['promotion']]
    urls = [pr['url'] for pr in ready]
    recorded = held_urls(project, urls) if urls else set()
    held = recorded & {pr['url'] for pr in ready}
    units = [pr for pr in ready if pr['url'] not in held and not pr['labelHeld']]
    labelled = sum(1 for pr in ready if pr['labelHeld'] and pr['url'] not in held)
    return {'units': units, 'drafts': sum(1 for pr in prs if pr['isDraft']),
            'held': len(held), 'promotion': sum(1 for pr in prs if pr['promotion'] and not pr['isDraft']),
            'labelled': labelled, 'piles': sum(1 for pr in piles if not pr['isDraft'])}


def open_count(project):
    """The CI-slot count of the clone's repository, as one line like state: `open <owner/repo> <n>`."""
    found = open_prs(project)
    if isinstance(found, str):
        return found
    repo, prs = found
    return f"open {repo} {len(tally(project, prs)['units'])}"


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
    each. Branch.compare(headRef: staging) takes the branch as base, so its behindBy is the branch's commits ahead of staging."""
    repo = repo_of(project)
    if not repo:
        return 'none'
    owner, name = repo.split('/')
    found, after = [], None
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
                ahead = (node.get('compare') or {}).get('behindBy')
                if (isinstance(ahead, int) and ahead > 0 and node['name'] not in skip and not node['name'].startswith(LANDING_HEAD)
                        and not node['associatedPullRequests']['totalCount']):
                    found.append((node['name'], ahead))
            info = data['refs']['pageInfo']
            if not info['hasNextPage']:
                return '\n'.join([f'ahead {repo} {len(found)}'] + [f'branch {n} {a}' for n, a in found])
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


def held_urls(project, urls):
    """The ready PR URLs that wait for the captain's merge word, an empty set when that cannot be read."""
    try:
        out = subprocess.run([os.path.join(BIN, 'fm-ci-slots-held.sh'), project], input='\n'.join(urls) + '\n',
                             capture_output=True, text=True, check=False,
                             timeout=float(os.environ.get('FM_PR_DRAIN_TIMEOUT', 20)))
        return set(out.stdout.split()) & set(urls) if not out.returncode else set()
    except (OSError, subprocess.TimeoutExpired):
        return set()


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


def gate(project, name, task=None):
    """The worker's pre-PR check as one line: `hold <reason>` (a task no-PR order, then a project freeze),
    `unknown <owner/repo> <why>`, `open <owner/repo>`, or `none` off github.com. No open-PR cap exists."""
    reason = task_no_pr(task)
    if reason:
        return f'hold {reason}'
    repo = repo_of(project)
    if not repo:
        return 'none'
    frozen = freeze_hold(project, name)
    if frozen is None:
        return f'open {repo}'
    return frozen.replace('unknown ', f'unknown {repo} ', 1) if frozen.startswith('unknown ') else frozen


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
    count = len(tally(project, found[1])['units'])
    if not listed:
        return f'off {found[0]} {count} (not in config/pr-drain-projects: the drain applies only to the projects it lists)'
    if switched_off:
        return f'off {found[0]} {count} (drain off by config/pr-drain-off)'
    side, held = latch(found[0], count)
    return f"{side} {found[0]} {count}{held}{note}"


def latch(repo, count):
    """(side, note) for repo at count: the hysteretic drain side, from and into the shared drain record (module notes)."""
    side = 'on' if count >= THRESHOLD else 'off' if count <= LIFT else None
    folder = os.environ.get('FM_PR_DRAIN_STATE_DIR') or os.path.join(
        os.environ.get('XDG_STATE_HOME') or os.path.join(os.path.expanduser('~'), '.local', 'state'), 'fm-pr-drain')
    name = repo.replace('/', '-') + '.json'
    path = os.path.join(folder, name)
    broken = None
    try:
        os.makedirs(folder, exist_ok=True)
        with open(os.path.join(folder, '.' + name + '.lock'), 'a') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            try:
                with open(path, encoding='utf-8') as handle:
                    record = json.load(handle)
                if not isinstance(record, dict):
                    raise ValueError('not a JSON object')
            except FileNotFoundError:
                record = {}
            except (OSError, ValueError, UnicodeDecodeError) as error:
                record, broken = {}, f'drain record {path} is unreadable: {error}'.replace('\n', ' ')[:160]
            if side is None:
                if record.get(repo) in ('on', 'off'):
                    return record[repo], ''
            elif record.get(repo) != side:
                record[repo] = side
                with tempfile.NamedTemporaryFile('w', dir=folder, prefix='.' + name + '-', delete=False,
                                                 encoding='utf-8') as out:
                    json.dump(record, out, sort_keys=True)
                os.replace(out.name, path)
    except OSError as error:
        broken = broken or f'drain record {path} is unreadable: {error}'.replace('\n', ' ')[:160]
    if side is not None:
        return side, ''
    return 'on', f' ({broken or "no drain record for " + repo}; held until {LIFT} or fewer)'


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
    elif len(sys.argv) == 2 and sys.argv[1] == 'thresholds':
        print(f'start {THRESHOLD} lift {LIFT}')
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
