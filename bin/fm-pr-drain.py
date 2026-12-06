#!/usr/bin/env python3
"""PR-drain state of one project's GitHub repository (the captain's open-PR drain rule).

Usage: fm-pr-drain.py state <project-dir> [<project-name>]
       fm-pr-drain.py open <project-dir>
       fm-pr-drain.py gate <project-dir> [<project-name>]
       fm-pr-drain.py branch-cap
       fm-pr-drain.py branch-prs <project-dir>
       fm-pr-drain.py class <value>
       fm-pr-drain.py slots-class <value>
       fm-pr-drain.py evidence < <captain's-intent-text>
       fm-pr-drain.py security <PC-n>

A repository enters drain at 8 or more eligible open PRs and leaves it as soon as its eligible count is below 8 (Lee,
main chat, 2026-12-04T08:38:19Z: "no new property compass work until our PR account goes down below 8"). The drain applies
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
The state is derived from GitHub itself, so every home on every machine reads the same answer with no shared marker:
the one open list gives the eligible count now, and there is no walk-back through closed PRs. Read-only: one `gh pr list`
of open PRs. FM_PR_DRAIN_TIMEOUT (default 20) bounds each read in seconds.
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
branch-cap prints the working-branch cap, 2 x the PR cap THRESHOLD (Lee, main chat, 2026-12-06T13:55:34Z: "Limit the number of
working branches on PC2 to 2X the available PR slots - ~16"). branch-prs prints the first of the cap's three parts, from one
`gh pr list` read: every open PR of the clone's repository that is a working branch, drafts and held PRs included, and
promotion PRs and landing piles (landing vehicles, not work) left out:
  open <owner/repo> <n>        the repository has n open PR branches
  unknown <owner/repo> <why>   GitHub could not be read
  none                         the clone's origin is not on github.com
bin/fm-project-capacity-lib.sh (fm_project_branches) owns the other two parts and the sum; bin/fm-spawn.sh holds a fresh
ship at the cap.
gate is the worker's pre-PR check, run just before it opens a pull request (bin/fm-dod-lib.sh writes the step into
a brief). It prints `open <owner/repo>`, or `none` off github.com, and never holds: no cap on open PRs exists, because
the CI slots cap running gates, never open PRs (Lee, main chat, 2026-11-24T07:55:24Z: "I don't want you limiting the
number of slots or anything like that. We need to keep pressing."). It reads neither GitHub nor config.
class exits 0 when <value> is a recognised drain declaration: an exemption class (cve, security, sdlc-fix, brittle-test, gate-speed, lee-explicit) or a landing job (restack,
red-gate-fix, returned-pr-fix, review) or `production-outage` (a declaration that only skips the CI-slots cap and
is still held by the drain, fleet rules v39 and section 3), and 2 otherwise. bin/fm-brief.sh --pr-drain writes it into a
brief and bin/fm-spawn.sh reads it back.
slots-class exits 0 when <value> is a drain declaration that also bypasses the CI-slots cap: production-outage, cve,
security, lee-explicit and the four landing jobs; sdlc-fix, brittle-test and gate-speed stay held. It is
bin/fm-brief.sh's one list of the classes whose briefs carry no CI slots check.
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
import subprocess
import sys
import urllib.request

BIN = os.path.dirname(os.path.abspath(__file__))
# Lee, main chat, 2026-12-04T08:38:19Z: "no new property compass work until our PR account goes down below 8. So I'm changing it from 24 to 8."
THRESHOLD = 8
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
    return f"open {repo} {sum(1 for pr in prs if not pr['promotion'] and not pr['head'].startswith(PILE_HEAD))}"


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


# Never holds: Lee, 2026-11-24T08:17:21Z, "cap active gates, not open PRs"; 2026-11-24T07:55:24Z, "I don't want you limiting the number of gates. I don't want you limiting the number of slots"; no tool measures running gates against S today.
def gate(project, name):
    """The worker's pre-PR check: `open`, or `none` off github.com, as one line. No open-PR cap exists, so it never holds."""
    repo = repo_of(project)
    return f'open {repo}' if repo else 'none'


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
    return f"{'on' if count >= THRESHOLD else 'off'} {found[0]} {count}{note}"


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
    elif len(sys.argv) in (3, 4) and sys.argv[1] == 'gate':
        print(gate(sys.argv[2], sys.argv[3] if len(sys.argv) == 4 else os.path.basename(os.path.abspath(sys.argv[2]))))
    elif len(sys.argv) == 2 and sys.argv[1] == 'branch-cap':
        print(branch_cap())
    elif len(sys.argv) == 3 and sys.argv[1] == 'branch-prs':
        print(branch_prs(sys.argv[2]))
    elif len(sys.argv) == 3 and sys.argv[1] == 'slots-class':
        sys.exit(0 if sys.argv[2] in SLOTS_EXEMPT else 2)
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
