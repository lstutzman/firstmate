#!/usr/bin/env bash
# Progress officer behavior through the registered officer's run interface.
set -u

# shellcheck source=tests/officer-helpers.sh
. "$(dirname "${BASH_SOURCE[0]}")/officer-helpers.sh"

OFFICER="$ROOT/bin/fm-officer.sh"
TMP_ROOT=$(fm_test_tmproot fm-officer-progress)
DATE=2026-10-25
NOW=1792994400
export TZ=UTC

make_world() {
  WORLD="$TMP_ROOT/$1"
  WORLD_HOME="$WORLD/home"
  officer_home "$WORLD_HOME"
  FAKEBIN=$(fm_fakebin "$WORLD")
  mkdir -p "$WORLD/linear"
  printf '{"rows":[]}\n' > "$WORLD/top-of-mind.json"
  stub_python
  printf -- '- progress - Finds authorised work to start (role: progress; cadence: daily 07:00; team: PC; repos: example/project; requested: PC-10; model: none; added 2026-10-26)\n' > "$WORLD_HOME/data/officers.md"
  printf '## In flight\n\n## Queued\n\n## Done\n' > "$WORLD_HOME/data/backlog.md"
  printf '{"ok":true,"data":{"issues":[]}}\n' > "$WORLD/linear/list.json"
  printf '[]\n' > "$WORLD/prs.json"
  cat > "$FAKEBIN/linear-axi" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$PROGRESS_WORLD/calls"
printf '%s\n' "${LINEAR_JOB-}" >> "$PROGRESS_WORLD/linear-jobs"
# Linear paused by a rate limit after this run's discovery began: triage then starts paused.
[ ! -e "$PROGRESS_WORLD/pause-during-run" ] || cp "$PROGRESS_WORLD/pause-during-run" "$FM_HOME/data/officers/progress/linear-resume-after.json"
case "$1 $2" in
  'issue list')
    python3 -I - "$PROGRESS_WORLD/linear" "$@" <<'PYLIST'
import json, pathlib, sys
root, args = pathlib.Path(sys.argv[1]), sys.argv[2:]
def opt(flag, default=None):
    return args[args.index(flag) + 1] if flag in args else default
cursor, state, unblocked = opt('--after', 'first'), opt('--state'), '--unblocked' in args
if (root / 'page-cap').exists():
    n = 0 if cursor == 'first' else int(cursor)
    issues = [] if unblocked or state != 'unstarted' else [
        {'identifier': 'PC-' + str(n + 100), 'title': 'Bug: paged item', 'state': 'Todo'}]
    print(json.dumps({'ok': True, 'data': {'issues': issues,
                                           'pagination': {'hasNextPage': bool(issues), 'endCursor': str(n + 1)}}}))
    sys.exit()
if (root / 'padding').exists() and not unblocked and state != 'unstarted':
    n = 0 if cursor == 'first' else int(cursor)
    more = n + 1 < int((root / 'padding').read_text())
    print(json.dumps({'ok': True, 'data': {'issues': [], 'pagination': {'hasNextPage': more, 'endCursor': str(n + 1)}}}))
    sys.exit()
page = root / ('page-%s.json' % cursor)
if state != 'unstarted' or not page.exists():
    page = root / ('unblocked.json' if unblocked and (root / 'unblocked.json').exists() else 'list.json')
try:
    doc = json.loads(page.read_text())
except ValueError:
    print(page.read_text())
    sys.exit()
if cursor == 'second' and state == 'unstarted' and (root / 'rate-left').exists():
    remaining = int((root / 'rate-left').read_text())
    if remaining:
        (root / 'rate-left').write_text(str(remaining - 1))
    else:
        doc = {'ok': True, 'data': {'issues': [], 'pagination': {'hasNextPage': False}}}
types = {'Done': 'completed', 'In Progress': 'started', 'Backlog': 'backlog'}
data = doc.get('data')
if isinstance(data, dict) and isinstance(data.get('issues'), list):
    data['issues'] = [i for i in data['issues'] if (i.get('stateType') or types.get(i.get('state'), 'unstarted')) == state]
    if '--fields' in args:
        keep = {'identifier', 'title', 'state', 'team'} | set(opt('--fields').split(','))
        data['issues'] = [{k: v for k, v in i.items() if k in keep} for i in data['issues']]
    data.setdefault('pagination', {'hasNextPage': False})
print(json.dumps(doc))
PYLIST
    ;;
  'issue view')
    python3 -I - "$PROGRESS_WORLD/linear" "$3" <<'PYFIX'
import json, pathlib, sys
root, ident = pathlib.Path(sys.argv[1]), sys.argv[2]
path = root / (ident + '.json')
if path.exists() and not path.read_text().lstrip().startswith('{'):
    sys.stdout.write(path.read_text())
    sys.exit()
doc = json.loads(path.read_text()) if path.exists() else {'ok':True,'data':{'issue':{'identifier':ident,'title':'Requested root','state':'Done'}}}
children = []
for candidate in root.glob('PC-*.json'):
    if not candidate.read_text().lstrip().startswith('{'):
        continue
    entry = json.loads(candidate.read_text()).get('data', {}).get('issue', {})
    if (entry.get('parent') or '').split(' ')[0] == ident:
        children.append(entry)
if 'data' in doc:
    doc['data'].setdefault('subIssues', children)
print(json.dumps(doc))
PYFIX
    ;;
  'issue update')
    case " $* " in *' --verify '*)
      python3 -I - "$PROGRESS_WORLD/linear" "$3" "$5" <<'PYSET'
import json, pathlib, sys
root, ident, priority = pathlib.Path(sys.argv[1]), sys.argv[2], int(sys.argv[3])
path = root / (ident + '.json')
if path.exists():
    doc = json.loads(path.read_text())
    doc['data']['issue']['priority'] = priority
    path.write_text(json.dumps(doc))
listed = json.loads((root / 'list.json').read_text())
for issue in listed['data']['issues']:
    if issue['identifier'] == ident:
        issue['priority'] = priority
(root / 'list.json').write_text(json.dumps(listed))
PYSET
    esac
    printf '{"ok":true,"data":{"issue":{"identifier":"%s"}}}\n' "$3" ;;
  *) exit 99 ;;
esac
SH
  cat > "$FAKEBIN/gh-axi" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$PROGRESS_WORLD/calls"
[ "$1 $2" = 'api GET' ] || exit 99
case "$3" in
  */pulls/[0-9]*)
    number=${3##*/}
    [ "$4" = --jq ] || exit 99
    # Like gh-axi: a string result prints raw, an object prints as TOON key lines.
    jq -r "$5"' | if type == "string" then . else to_entries[] | "\(.key): \(.value)" end' \
      "$PROGRESS_WORLD/pr-$number.json" || exit 1
    exit ;;
esac
python3 -I - "$PROGRESS_WORLD/prs.json" <<'PY'
import json, sys
for pr in json.load(open(sys.argv[1])):
    print('PRJSON ' + json.dumps(pr))
PY
SH
  cat > "$FAKEBIN/linear-token" <<'SH'
#!/usr/bin/env bash
[ "$1" = header ] && [ "$2" = --print-to-pipe ] || exit 99
printf '%s\n' "$*" >> "$PROGRESS_WORLD/linear-token-args"
printf 'Bearer FIXTURETOKEN0123456789abcdefghijklmnop'
SH
  chmod +x "$FAKEBIN/linear-axi" "$FAKEBIN/gh-axi" "$FAKEBIN/linear-token"
}

stub_python() {
  local real_python
  real_python=$(command -v python3)
  cat > "$FAKEBIN/python3" <<SH
#!/usr/bin/env bash
case "\$2" in
  *fm-officer-progress.py) exec "$real_python" -I -c '
import io, json, os, pathlib, runpy, sys, time, urllib.error, urllib.request, urllib.response
root = pathlib.Path(os.environ["PROGRESS_WORLD"])
def changes(request, query, body):
    # The incremental read: changed issues since the cursor, and the identifiers with no blocking relation.
    with (root / "delta-calls").open("a") as log: log.write(json.dumps(dict(body, kind="clear" if "hasBlockedByRelations" in query else "delta")) + "\n")
    if (root / "delta-status").exists():
        raise urllib.error.HTTPError(request.full_url, int((root / "delta-status").read_text()), "fixture", {}, None)
    if "hasBlockedByRelations" in query:
        listing = root / "linear" / ("unblocked.json" if (root / "linear" / "unblocked.json").exists() else "list.json")
        ids = [i["identifier"] for i in json.loads(listing.read_text())["data"]["issues"]] if body["state"] == "unstarted" else []
        nodes = [{"identifier": i} for i in ids]
    else:
        nodes = json.loads((root / "delta.json").read_text()) if (root / "delta.json").exists() else []
    page = {"nodes": nodes, "pageInfo": {"hasNextPage": False, "endCursor": None}}
    return urllib.response.addinfourl(io.BytesIO(json.dumps({"data": {"issues": page}}).encode()), {}, request.full_url, 200)
def graphql(request):
    payload = json.loads(request.data)
    if "OfficerLinkedPr" in payload["query"]:
        with (root / "linear" / "pr-link-calls").open("a") as log: log.write(payload["variables"]["id"] + "\n")
        if (root / "linear" / "pr-links-status").exists():
            raise urllib.error.HTTPError(request.full_url, int((root / "linear" / "pr-links-status").read_text()), "fixture", {}, None)
        links = json.loads((root / "linear" / "pr-links.json").read_text()) if (root / "linear" / "pr-links.json").exists() else {}
        node = {"attachments": {"nodes": links.get(payload["variables"]["id"], [])}}
        return urllib.response.addinfourl(io.BytesIO(json.dumps({"data": {"issue": node}}).encode()), {}, request.full_url, 200)
    if "updatedAt:{gte" in payload["query"] or "hasBlockedByRelations" in payload["query"]:
        return changes(request, payload["query"], payload["variables"])
    body = payload["variables"]
    with (root / "graphql-calls").open("a") as log: log.write(json.dumps(body) + " auth=" + str(request.get_header("Authorization")) + "\n")
    headers = json.loads((root / "labels-headers").read_text()) if (root / "labels-headers").exists() else {}
    if (root / "labels-status").exists():
        raise urllib.error.HTTPError(request.full_url, int((root / "labels-status").read_text()), "fixture", headers, None)
    labels = json.loads((root / "labels.json").read_text()) if (root / "labels.json").exists() else {}
    names = sorted(labels)
    size = int((root / "labels-page-size").read_text()) if (root / "labels-page-size").exists() else 100
    start = int(body["after"] or 0)
    nodes = [{"identifier": n, "labels": {"nodes": [{"name": x} for x in labels[n]]}} for n in names[start:start + size]]
    more = start + size < len(names)
    page = {"nodes": nodes, "pageInfo": {"hasNextPage": more, "endCursor": str(start + size) if more else None}}
    return urllib.response.addinfourl(io.BytesIO(json.dumps({"data": {"issues": page}}).encode()), headers, request.full_url, 200)
def fetch(url, timeout):
    if hasattr(url, "full_url"): return graphql(url)
    with (root / "fetches").open("a") as log: log.write(str(url) + " " + str(timeout) + "\n")
    if (root / "fetch-failure").exists(): raise OSError("fixture unavailable")
    return io.BytesIO((root / "top-of-mind.json").read_bytes())
urllib.request.urlopen = fetch
if (root / "stub-sleep").exists():
    clock = [time.monotonic()]
    time.monotonic = lambda: clock[0]
    def wait(s):
        if s < 0.1: return
        clock[0] += s
        if s >= 1: (root / "sleeps").open("a").write("%g\n" % s)
    time.sleep = wait
sys.argv = sys.argv[2:]
runpy.run_path(sys.argv[0], run_name="__main__")' "\$@" ;;
esac
exec "$real_python" "\$@"
SH
  chmod +x "$FAKEBIN/python3"
}

stub_sleep() {
  touch "$WORLD/stub-sleep"
}

run_progress() {
  # A test that rewrites the Linear fixtures between runs expects each run to read them whole, so a run starts
  # without the saved cursor unless the test sets KEEP_CURSOR (test_linear_cursor_reads_only_changes does).
  local cursor="$WORLD_HOME/data/officers/progress/linear-cursor.json"
  [ -n "${KEEP_CURSOR:-}" ] || [ ! -e "$cursor" ] || mv "$cursor" "$cursor.prev"
  FM_LOCAL_JEV="$WORLD/local-jev.py" PROGRESS_WORLD="$WORLD" PATH="$FAKEBIN:$PATH" FM_HOME="$WORLD_HOME" FM_OFFICER_NOW="$NOW" \
    bash "$OFFICER" run progress --date "$DATE"
}

linear_item() {  # <id> <title>
  python3 -I - "$WORLD" "$1" "$2" <<'PY'
import json, sys
root, ident, title = sys.argv[1:]
issue = {'identifier':ident,'title':title,'state':'Todo','stateType':'unstarted','priority':0}
json.dump({'ok':True,'data':{'issues':[issue]}},open(root+'/linear/list.json','w'))
json.dump({'ok':True,'data':{'issue':dict(issue,parent=None,description='')}},open(root+'/linear/'+ident+'.json','w'))
PY
}

test_partial_coverage_starts() {
  make_world partial-starts
  stub_sleep
  python3 -I - "$WORLD/linear" <<'PYFIX'
import json, pathlib, sys
root = pathlib.Path(sys.argv[1])
spec = [
    ('PC-61', '[scheduled-review] Check boundaries', None, ''),
    ('PC-62', 'Bug: business health crashes', None, ''),
    ('PC-63', 'Bug: hidden hold', None, '(hold: Lee decides)'),
    ('PC-64', 'Bug: unreadable parent', 'PC-65', ''),
    ('PC-66', 'Bug: approve pricing', None, 'Ask Lee: approve pricing'),
    ('PC-67', 'Bug: merge a fix', None, 'Decision for Lee: merge the fix'),
    ('PC-68', 'Bug: business health pricing decision', None, ''),
    ('PC-69', 'Bug: productize results', None, ''),
]
listed = []
for ident, title, parent, description in spec:
    issue = dict(identifier=ident, title=title, state='Todo', stateType='unstarted')
    listed.append({k: v for k, v in issue.items() if k != 'assignee'})
    (root / (ident + '.json')).write_text(json.dumps(dict(ok=True, data=dict(
        issue=dict(issue, parent=parent, description=description)))))
(root / 'list.json').write_text(json.dumps(dict(ok=True, data=dict(issues=listed))))
(root / 'PC-65.json').write_text(json.dumps(dict(ok=False, error=dict(code='NOT_FOUND'))))
# A separate requested tree fails, without invalidating checked candidates.
(root / 'PC-10.json').write_text(json.dumps(dict(ok=False, error=dict(code='NOT_FOUND'))))
PYFIX
  run_progress > "$WORLD/output" || fail 'partial coverage run failed'
  local lane="$WORLD_HOME/data/officers/progress" file="$WORLD_HOME/data/officers/progress/$DATE.json"
  assert_equals 'PC-61 PC-62 PC-68 PC-69' "$(jq -r '[.start_requests[].id] | join(" ")' "$file")" \
    'checked review and technical bugs start despite unrelated discovery gaps'
  assert_equals 'code-review linear-title-prefix:scheduled-review' \
    "$(jq -r '.start_requests[0] | .authorising_class + " " + .tag_source' "$file")" 'scheduled review prefix authorises review work'
  assert_equals 'PC-63 PC-64' "$(jq -r '[.excluded[].id] | sort | join(" ")' "$file")" \
    'held and unreadable-parent items never start'
  assert_equals 'PC-66 PC-67' "$(jq -r '[.asks_for_lee[].id] | sort | join(" ")' "$file")" \
    'choice words outside known names and restricted work ask for cards'
  assert_contains "$(jq -r '.asking[].question' "$lane/progress-state.json")" \
    "Needs a Captain's Log card: Bug: merge a fix; Outside automatic-start authority: merge" 'restricted work needs a card'
  assert_contains "$(jq -r '.coverage[]' "$file")" 'start check PC-64: NOT_FOUND' 'unreadable candidate is named'
  assert_not_contains "$(jq -r '.coverage[]' "$file")" 'Linear labels' 'readable labels leave no label gap'
  assert_contains "$(cat "$WORLD/linear-token-args")" 'header --print-to-pipe' 'the officer passes --print-to-pipe to linear-token'
  assert_contains "$(jq -r '.asking[].question' "$lane/progress-state.json")" "Needs a Captain's Log card:" 'choices name the needed card'
  assert_equals 'null' "$(jq -r '.filler' "$file")" 'partial coverage never proves idleness'
  printf '#!/usr/bin/env bash\nexit 1\n' > "$FAKEBIN/gh-axi"
  run_progress >/dev/null || fail 'PR discovery failure must still publish state'
  assert_equals '0' "$(jq '.start_requests | length' "$file")" 'failed PR discovery starts nothing'
  assert_contains "$(jq -r '.excluded[].id' "$file")" 'PC-61' 'checked work waits for PR evidence'
  assert_contains "$(jq -r '.coverage[]' "$file")" \
    'Starts held: duplicate-start check unavailable: open PR discovery unavailable or incomplete' 'the held reason is named'
  assert_equals '1' "$(jq '[.coverage[] | select(contains("open PR discovery"))] | length' "$file")" 'the held reason is named once'
  [ ! -s "$lane/$DATE.start-requests.sh" ] || ! grep -q 'PC-61' "$lane/$DATE.start-requests.sh" \
    || fail 'failed PR discovery must not hand off a start'
  pass 'progress: checked items start with partial coverage and choices ask for cards'
}

test_backlog_asks_require_a_request() {
  make_world backlog-asks
  stub_sleep
  python3 -I - "$WORLD/linear" <<'PYFIX'
import json, pathlib, sys
root = pathlib.Path(sys.argv[1])
spec = [('PC-90', 'Change pricing tiers', '(kind: feature) (requested-by: Lee)'),
        ('PC-91', 'Export copy', 'Lee, 2026-10-14: approved the billing copy')]
issues = []
for ident, title, description in spec:
    issue = dict(identifier=ident, title=title, state='Todo', stateType='unstarted', priority=0, description=description)
    issues.append(issue)
    (root / (ident + '.json')).write_text(json.dumps(dict(ok=True, data=dict(issue=dict(issue, parent=None)))))
(root / 'list.json').write_text(json.dumps(dict(ok=True, data=dict(issues=issues))))
PYFIX
  cat > "$WORLD_HOME/data/backlog.md" <<'MD'
## In flight

- [ ] PC-3449 - Fix billing rounding (kind: bug)

## Queued

- [ ] fleet-app-pr56-deploy - Deploy /business-health; Lee decides the business choice
- [ ] pc-2186-nav-guards - Navigation guards for pricing
- [ ] pc-2680-slice2 - Trial controls; needs Lee's merge word for payments/trials (kind: feature) (requested-by: Lee)
- [ ] slice2-merged - Trial controls; needs Lee's merge word for payments/trials (kind: feature) (requested-by: Lee) (pr: https://github.com/example/project/pull/4400)
- [ ] slice2-open - Trial controls; needs Lee's merge word for payments/trials (kind: feature) (requested-by: Lee) (pr: https://github.com/other/repo/pull/4401)
- [ ] slice2-closed - Trial controls; needs Lee's merge word for payments/trials (kind: feature) (requested-by: Lee) (pr: https://github.com/other/repo/pull/4402)
- [ ] slice2-unread - Trial controls; needs Lee's merge word for payments/trials (kind: feature) (requested-by: Lee) (pr: https://github.com/other/repo/pull/4403)
- [ ] known-name - Business health dashboard
- [ ] feature-path - Add /pricing navigation (kind: feature) (requested-by: Lee)
- [ ] real-choice - Lee to choose the export format
- [ ] explicit-action - Ask Lee: review the export format
- [ ] security-merge-note - Rotate production credentials; needs Lee's merge word (kind: security)
- [ ] held-choice - Export format (hold-kind: captain) (hold: Lee to choose format)
- [ ] worker-choice - Lee to choose pricing (kind: feature) (requested-by: Lee)
- [ ] recorded-start - Lee to choose pricing (kind: feature) (requested-by: Lee)
- [ ] tiers - Change pricing tiers (kind: feature) (requested-by: Lee)
- [ ] dated-citation - Lee, 2026-10-14: approved the billing copy
MD
  printf 'kind=ship\n' > "$WORLD_HOME/state/worker-choice.meta"
  printf '{"state":"closed","merged":true}\n' > "$WORLD/pr-4400.json"
  printf '{"state":"open","merged":false}\n' > "$WORLD/pr-4401.json"
  printf '{"state":"closed","merged":false}\n' > "$WORLD/pr-4402.json"
  printf 'working [at=1]: started\n' > "$WORLD_HOME/state/recorded-start.status"
  run_progress >/dev/null || fail 'backlog ask classification failed'
  local file="$WORLD_HOME/data/officers/progress/$DATE.json"
  assert_equals 'PC-90 explicit-action real-choice security-merge-note tiers' "$(jq -r '[.asks_for_lee[].id] | sort | join(" ")' "$file")" \
    'only actual Lee requests and classified choices become asks; names, notes, citations, and started work do not'
  assert_equals 'Lee decides the pricing choice|Lee decides the pricing choice' \
    "$(jq -r '[.asks_for_lee[] | select(.id == "PC-90" or .id == "tiers") | .reason] | join("|")' "$file")" \
    'a classified choice routes the same from Linear and the backlog'
  assert_equals '5' "$(jq '.unclassified' "$file")" 'loose words and dated Lee citations leave unclassified work counted'
  assert_contains "$(jq -r '.doing[].id' "$file")" 'PC-3449' 'the billing bug stays in flight'
  assert_contains "$(jq -r '.excluded[].id' "$file")" 'held-choice' 'existing captain holds remain held'
  assert_contains "$(jq -r '.start_requests[].id' "$file")" 'pc-2680-slice2' 'a merge-word note gates merging, not starting'
  assert_not_contains "$(jq -r '[.start_requests[], .asks_for_lee[], .excluded[]] | .[].id' "$file")" 'slice2-merged' \
    'the same merge-note task with a merged PR is dropped, never restarted'
  assert_contains "$(cat "$WORLD/calls")" '/repos/example/project/pulls/4400' 'a merge note still reads its PR state'
  assert_not_contains "$(jq -r '[.start_requests[], .asks_for_lee[]] | .[].id' "$file")" 'slice2-open' \
    'the same merge-note task with an open PR in another repo never starts twice'
  assert_contains "$(jq -r '.excluded[].id' "$file")" 'slice2-open' 'an open merge-note PR excludes the start'
  assert_equals 'PR closed unmerged: check whether still needed' \
    "$(jq -r '.excluded[] | select(.id == "slice2-closed") | .reason' "$file")" 'a closed unmerged merge-note PR stays excluded for a check'
  assert_contains "$(jq -r '.excluded[].id' "$file")" 'slice2-unread' 'an unreadable merge-note PR never authorises a start'
  assert_contains "$(jq -r '.coverage[]' "$file")" 'pull/4403' 'the failed PR read is named in coverage'
  assert_not_contains "$(jq -r '[.start_requests[], .asks_for_lee[]] | .[].id' "$file")" 'slice2-closed' 'closed work is not restarted'
  assert_not_contains "$(jq -r '[.start_requests[], .asks_for_lee[]] | .[].id' "$file")" 'slice2-unread' 'unread work is not started'
  pass 'progress: backlog asks require an actual request from Lee'
}

test_review_words_and_explicit_asks() {
  make_world review-words
  stub_sleep
  python3 -I - "$WORLD/linear" <<'PYFIX'
import json, pathlib, sys
root = pathlib.Path(sys.argv[1])
spec = [
    ('PC-2857', 'Code review finding: delete bypasses validation', 'Outside automatic-start authority: delete'),
    ('PC-3763', '[scheduled-review] Legal billing error handling', 'Lee decides the legal choice'),
    ('PC-3764', 'Bug: billing export fails', 'Ask Lee: approve pricing before work starts'),
    ('PC-3765', 'Bug: credential parser fails', 'Needs Lee to rotate production credentials'),
    ('PC-3766', 'Bug: delete action skips validation', 'Billing code drops the wrong row'),
    ('PC-3767', '[scheduled-review] Merge-word classifier drops findings', 'Related closed PR: https://github.com/example/project/pull/4069'),
    ('PC-3768', 'Security: leaked production credential must be rotated', ''),
    ('PC-3769', 'Bug: stale cache', 'Decision: keep the old API, fix in follow-up'),
    ('PC-3770', 'Bug: slow report', 'Decision-making notes: Lee chose option A on 20 Oct'),
]
issues = []
for ident, title, description in spec:
    issue = dict(identifier=ident, title=title, state='Todo', stateType='unstarted', description=description)
    if ident == 'PC-3767': issue['url'] = 'https://github.com/example/project/pull/4069'
    issues.append(dict(issue, description=''))
    (root / (ident + '.json')).write_text(json.dumps(dict(ok=True, data=dict(issue=issue))))
(root / 'list.json').write_text(json.dumps(dict(ok=True, data=dict(issues=issues))))
PYFIX
  printf '{"state":"closed","merged":true}\n' > "$WORLD/pr-4069.json"
  run_progress > "$WORLD/output" || fail 'review word classification failed'
  local file="$WORLD_HOME/data/officers/progress/$DATE.json"
  assert_equals 'PC-2857 PC-3763 PC-3766 PC-3767 PC-3769 PC-3770' "$(jq -r '[.start_requests[].id] | join(" ")' "$file")" \
    'review findings start when sensitive words describe code, old classifier reasons, or recorded decisions'
  assert_equals 'PC-3764 PC-3765 PC-3768' "$(jq -r '[.asks_for_lee[].id] | sort | join(" ")' "$file")" \
    'explicit Lee asks and restricted security titles retain approval boundaries'
  assert_equals 'Outside automatic-start authority: production' \
    "$(jq -r '.asks_for_lee[] | select(.id == "PC-3768") | .reason' "$file")" 'security titles keep the restricted-word gate'
  assert_contains "$(cat "$WORLD/calls")" 'issue view PC-3764 --full' 'full candidate reads check explicit asks'
  pass 'progress: review findings start and explicit Lee asks remain asks'
}

test_merge_ask_pr_state() {
  make_world merge-state
  stub_sleep
  python3 -I - "$WORLD/linear" <<'PYFIX'
import json, pathlib, sys
root = pathlib.Path(sys.argv[1])
issues = [dict(identifier='PC-4069', title='Bug: payment retry fails', description=''),
          dict(identifier='PC-4200', title='Pricing fix', description='Merge word needed: https://github.com/example/project/pull/4200')]
for issue in issues:
    issue.update(state='Todo', stateType='unstarted', priority=0)
    (root / (issue['identifier'] + '.json')).write_text(json.dumps(dict(ok=True, data=dict(issue=dict(issue, parent=None)))))
(root / 'list.json').write_text(json.dumps(dict(ok=True, data=dict(issues=issues))))
PYFIX
  cat > "$WORLD_HOME/data/backlog.md" <<'MD'
## Queued

- [ ] merged - Merge payments fix (kind: captain) (hold: merge word) (hold-kind: captain) (pr: https://github.com/example/project/pull/4069) (linear: PC-4069)
- [ ] closed - Merge legal fix (kind: captain) (hold: merge word) (hold-kind: captain) (pr: https://github.com/example/project/pull/4078)
- [ ] open - Ask Lee: Merge payments fix (kind: bug) (pr: https://github.com/example/project/pull/4095)
- [ ] unread - Merge billing fix (kind: captain) (hold: merge word) (hold-kind: captain) (pr: https://github.com/example/project/pull/4112)
- [ ] linked - Merge pricing fix (kind: captain) (hold: merge word) (hold-kind: captain) (linear: PC-4200)
MD
  printf '{"state":"closed","merged":true}\n' > "$WORLD/pr-4069.json"
  printf '{"state":"closed","merged":true}\n' > "$WORLD/pr-4200.json"
  printf '{"state":"closed","merged":false}\n' > "$WORLD/pr-4078.json"
  printf '{"state":"open","merged":false}\n' > "$WORLD/pr-4095.json"
  run_progress > "$WORLD/output" || fail 'merge ask reconciliation failed'
  local file="$WORLD_HOME/data/officers/progress/$DATE.json"
  assert_contains "$(jq -r '.asks_for_lee[].id' "$file")" 'open' 'an explicit merge ask on an open PR reaches Lee'
  assert_equals 'closed open unread' "$(jq -r '[.asks_for_lee[].id, .excluded[].id] | sort | join(" ")' "$file")" \
    'merged PR merge asks disappear, including PRs named only in linked Linear text, while other asks remain'
  assert_equals 'PR closed unmerged: check whether still needed' \
    "$(jq -r '[.asks_for_lee[], .excluded[]] | .[] | select(.id == "closed") | .reason' "$file")" 'closed unmerged PR asks are relabelled'
  assert_contains "$(jq -r '.coverage[]' "$file")" 'pull/4112' 'failed PR state read is named in coverage'
  assert_equals '0' "$(jq '.start_requests | length' "$file")" 'a closed merge ask never resurfaces as unchecked linked work'
  assert_not_contains "$(jq -r '.asking[].key' "$WORLD_HOME/data/officers/progress/progress-state.json")" 'merged' 'merged PR card is absent from page'
  assert_contains "$(cat "$WORLD/calls")" '/repos/example/project/pulls/4069' 'merge ask reads exact PR state'
  pass 'progress: merge asks require a current open PR'
}

test_merged_pr_asks_follow_effective_class() {
  make_world merged-effective-class
  stub_sleep
  python3 -I - "$WORLD/linear" <<'PYFIX'
import json, pathlib, sys
root = pathlib.Path(sys.argv[1])
spec = [('PC-10', 'Requested rollout', 'started', None, ''),
        ('PC-95', 'Merge pricing rollout', 'unstarted', None,
         '(kind: feature) (requested-by: Lee)\nRollout PR: https://github.com/example/project/pull/4300'),
        ('PC-97', 'Merge pricing rollout', 'unstarted', 'PC-10', 'Rollout PR: https://github.com/example/project/pull/4301'),
        ('PC-98', 'Merge pricing follow-up', 'unstarted', 'PC-10', 'Follow-up PR: https://github.com/example/project/pull/4302')]
issues = []
for ident, title, state, parent, description in spec:
    issue = dict(identifier=ident, title=title, state='Todo', stateType=state, priority=0, description=description)
    issues.append(issue)
    (root / (ident + '.json')).write_text(json.dumps(dict(ok=True, data=dict(
        issue=dict(issue, parent=parent + ' Parent' if parent else None)))))
(root / 'list.json').write_text(json.dumps(dict(ok=True, data=dict(issues=issues))))
PYFIX
  cat > "$WORLD_HOME/data/backlog.md" <<'MD'
## Queued

- [ ] rollout - Merge pricing rollout (linear: PC-95)
MD
  printf '{"state":"closed","merged":true}\n' > "$WORLD/pr-4300.json"
  printf '{"state":"closed","merged":true}\n' > "$WORLD/pr-4301.json"
  printf '{"state":"open","merged":false}\n' > "$WORLD/pr-4302.json"
  run_progress > "$WORLD/output" || fail 'effective-class merge reconciliation failed'
  local file="$WORLD_HOME/data/officers/progress/$DATE.json"
  assert_equals 'PC-98' "$(jq -r '[.asks_for_lee[].id] | join(" ")' "$file")" \
    'merged PRs drop asks classified through linked Linear text or a requested root; an open PR still asks'
  assert_contains "$(cat "$WORLD/calls")" '/repos/example/project/pulls/4300' 'a linked Linear class reads the PR'
  assert_contains "$(cat "$WORLD/calls")" '/repos/example/project/pulls/4301' 'a requested-root child reads the PR'
  pass 'progress: merged-PR drops follow the class judge applies'
}

test_work_items_under_one_issue_get_distinct_ids() {
  make_world shared-issue
  cat > "$WORLD_HOME/data/backlog.md" <<'MD'
## In flight

- [ ] pc23-a - PC-23 first piece (kind: bug) (pr: https://github.com/example/project/pull/4596)
- [ ] pc23-b - PC-23 second piece (kind: bug) (pr: https://github.com/example/project/pull/4602)
- [ ] pc23-c - PC-23 third piece (kind: bug) (pr: https://github.com/example/project/pull/4626)

## Done

- [x] pc27-a - PC-2700 one outcome (kind: bug)
- [x] pc27-b - PC-2700 two outcome (kind: bug)
MD
  local file="$WORLD_HOME/data/officers/progress/progress-state.json" before
  run_progress >/dev/null || fail 'shared-issue run failed'
  assert_equals '3' "$(jq '.doing | length' "$file")" 'every work item under one issue is listed'
  assert_equals '3' "$(jq '[.doing[].id] | unique | length' "$file")" 'work items under one issue get distinct doing ids'
  assert_equals '2' "$(jq '[.done[].id] | unique | length' "$file")" 'work items under one issue get distinct done ids'
  assert_equals '0' "$(jq '[.doing[].id | length | select(. > 80)] | length' "$file")" 'ids stay inside the reader limit'
  before=$(jq -c '[.doing[].id, .done[].id] | sort' "$file")
  run_progress >/dev/null || fail 'second shared-issue run failed'
  assert_equals "$before" "$(jq -c '[.doing[].id, .done[].id] | sort' "$file")" 'ids are stable across runs'
  assert_equals '2' "$(jq '.done | length' "$file")" 'reported outcomes stay on the page'
  pass 'progress: work items under one Linear issue get distinct, stable page ids'
}

test_page_ids_ignore_sibling_count() {
  make_world sibling-count
  local file="$WORLD_HOME/data/officers/progress/progress-state.json" lone_id lone_started first_done previous_now=$NOW
  cat > "$WORLD_HOME/data/backlog.md" <<'MD'
## In flight

- [ ] pc23-a - PC-23 first piece (kind: bug)

## Done

- [x] pc27-a - PC-2700 one outcome (kind: bug)
MD
  run_progress >/dev/null || fail 'single-item run failed'
  lone_id=$(jq -r '.doing[0].id' "$file")
  lone_started=$(jq -r '.doing[0].started_at' "$file")
  first_done=$(jq -r '.done[0].id' "$file")
  cat > "$WORLD_HOME/data/backlog.md" <<'MD'
## In flight

- [ ] pc23-a - PC-23 first piece (kind: bug) (pr: https://github.com/example/project/pull/4596)
- [ ] pc23-b - PC-23 second piece (kind: bug) (pr: https://github.com/example/project/pull/4602)

## Done

- [x] pc27-a - PC-2700 one outcome (kind: bug)
- [x] pc27-b - PC-2700 two outcome (kind: bug)
MD
  NOW=$((NOW + 60))
  run_progress >/dev/null || fail 'sibling-added run failed'
  NOW=$previous_now
  assert_equals '2' "$(jq '[.doing[].id] | unique | length' "$file")" 'a second item under one issue gets its own id'
  assert_equals 'https://github.com/example/project/pull/4596' \
    "$(jq -r --arg id "$lone_id" '.doing[] | select(.id == $id) | .link' "$file")" 'an item keeps its id when its PR link appears'
  assert_contains "$(jq -r '.doing[].id' "$file")" "$lone_id" 'an existing item keeps its id when a sibling appears'
  assert_equals "$lone_started" "$(jq -r --arg id "$lone_id" '.doing[] | select(.id == $id) | .started_at' "$file")" \
    'an existing item keeps its start time when a sibling appears'
  assert_equals '2' "$(jq '.done | length' "$file")" 'a second outcome under a reported issue is shown'
  assert_contains "$(jq -r '.done[].id' "$file")" "$first_done" 'the reported outcome keeps its id'
  cat > "$WORLD_HOME/data/backlog.md" <<'MD'
## In flight

- [ ] pc23-a - PC-23 first piece (kind: bug) (pr: https://github.com/example/project/pull/4596)

## Done

- [x] pc27-a - PC-2700 one outcome (kind: bug)
- [x] pc27-b - PC-2700 two outcome (kind: bug)
MD
  NOW=$((NOW + 120))
  run_progress >/dev/null || fail 'sibling-removed run failed'
  NOW=$previous_now
  assert_equals "$lone_id" "$(jq -r '[.doing[].id] | join(" ")' "$file")" 'the remaining item keeps its id when a sibling leaves'
  assert_equals "$lone_started" "$(jq -r '.doing[0].started_at' "$file")" 'the remaining item keeps its start time'
  assert_equals '2' "$(jq '.done | length' "$file")" 'both reported outcomes stay on the page'
  pass 'progress: page ids do not change as sibling items come and go or a PR link appears'
}

test_legacy_page_ids_carry_over() {
  make_world legacy-ids
  local file="$WORLD_HOME/data/officers/progress/progress-state.json" previous_now=$NOW
  cat > "$WORLD_HOME/data/backlog.md" <<'MD'
## In flight

- [ ] pc23-a - PC-23 first piece (kind: bug) (pr: https://github.com/example/project/pull/4596)

## Done

- [x] pc27-a - PC-2700 one outcome (kind: bug)
- [x] pc27-b - PC-2700 two outcome (kind: bug)
MD
  run_progress >/dev/null || fail 'legacy-id first run failed'
  # The page as an earlier release wrote it: bare issue keys, shared by items under one issue.
  jq '.doing |= map(.id = "PC-23" | .started_at = "2026-01-01T00:00:00Z")
      | .done |= map(.id = "PC-2700" | .at = "2026-01-02T00:00:00Z")' "$file" > "$file.new" && mv "$file.new" "$file"
  NOW=$((NOW + 60))
  run_progress >/dev/null || fail 'legacy-id second run failed'
  NOW=$previous_now
  assert_equals '2' "$(jq '[.done[].id] | unique | length' "$file")" 'reported outcomes under a legacy id stay on the page'
  assert_equals '2026-01-02T00:00:00Z 2026-01-02T00:00:00Z' "$(jq -r '[.done[].at] | join(" ")' "$file")" \
    'each outcome keeps the legacy time'
  assert_equals '2026-01-01T00:00:00Z' "$(jq -r '.doing[0].started_at' "$file")" 'doing keeps the legacy start time'
  assert_equals '0' "$(jq '[.doing[].id, .done[].id] | map(select(. == "PC-23" or . == "PC-2700")) | length' "$file")" \
    'only new ids are written'
  NOW=$((NOW + 120))
  run_progress >/dev/null || fail 'legacy-id third run failed'
  NOW=$previous_now
  assert_equals '2026-01-02T00:00:00Z 2026-01-02T00:00:00Z' "$(jq -r '[.done[].at] | join(" ")' "$file")" \
    'times stay after the ids settle'
  pass 'progress: page state written with legacy ids keeps its outcomes and times'
}

test_open_pr_listing_failures() {
  local file stub lane
  make_world pr-listing
  lane="$WORLD_HOME/data/officers/progress"
  stub_sleep
  linear_item PC-61 'Bug: checked work starts'
  file="$WORLD_HOME/data/officers/progress/$DATE.json"
  # Stub: fail the first N listing calls with a stderr cause; N comes from the "fail-count" file.
  stub="$WORLD/gh-axi-real"
  cp "$FAKEBIN/gh-axi" "$stub"
  cat > "$FAKEBIN/gh-axi" <<SH
#!/usr/bin/env bash
case "\$3" in
  */pulls\?*)
    n=\$(cat "\$PROGRESS_WORLD/fail-count" 2>/dev/null || echo 0)
    if [ "\$n" -gt 0 ]; then
      echo \$((n - 1)) > "\$PROGRESS_WORLD/fail-count"
      echo "Get https://api.github.com/repos/x: dial tcp: i/o timeout token=FIXTURESECRET0123456789abcdefghijklmnopqrstuv" >&2
      exit 1
    fi ;;
esac
exec "$stub" "\$@"
SH
  chmod +x "$FAKEBIN/gh-axi"
  # Transient: one failure is retried and starts go through.
  echo 1 > "$WORLD/fail-count"
  run_progress >/dev/null 2>"$WORLD/stderr" || fail 'a retried PR listing must publish state'
  assert_equals 'null' "$(jq -r '[.coverage[] | select(contains("Starts held"))] | first' "$file")" 'a transient failure does not hold starts'
  assert_equals '1' "$(jq '.start_requests | length' "$file")" 'a retried listing lets the start through'
  assert_contains "$(cat "$lane/.run.err")" 'open PR listing failed for example/project (attempt 1)' 'the retried failure is logged'
  # Persistent: both attempts fail, starts stay held and the blocker names the repo and the cause.
  echo 5 > "$WORLD/fail-count"
  run_progress >/dev/null 2>"$WORLD/stderr" || fail 'a failed PR listing must still publish state'
  assert_equals '0' "$(jq '.start_requests | length' "$file")" 'a persistent failure still holds starts'
  assert_contains "$(jq -r '.coverage[]' "$file")" 'Starts held: duplicate-start check unavailable: open PR discovery unavailable or incomplete' \
    'the held reason stays'
  assert_contains "$(jq -r '.coverage[]' "$file")" 'example/project: gh-axi read failed (exit 1): Get https://api.github.com/repos/x: dial tcp: i/o timeout token [redacted]' \
    'the blocker names the real failure'
  assert_not_contains "$(jq -r '.coverage[]' "$file")$(cat "$lane/.run.err")" 'FIXTURESECRET' 'no token reaches the digest or the log'
  assert_contains "$(cat "$lane/.run.err")" '(attempt 2)' 'the run log names both attempts'
  # An unexpected line beside PR data holds starts, and the blocker quotes it.
  rm "$WORLD/fail-count"
  cat > "$FAKEBIN/gh-axi" <<SH
#!/usr/bin/env bash
case "\$3" in */pulls\?*) echo 'notice: a new gh-axi version is available' ;; esac
exec "$stub" "\$@"
SH
  python3 -I - "$WORLD/prs.json" <<'PY'
import json, sys
json.dump([{"title": "Some open PR", "number": 1, "html_url": "https://github.com/example/project/pull/1"}], open(sys.argv[1], "w"))
PY
  run_progress >/dev/null 2>&1 || fail 'an unexpected listing line must still publish state'
  assert_equals '0' "$(jq '.start_requests | length' "$file")" 'an unexpected listing line holds starts'
  assert_contains "$(jq -r '.coverage[]' "$file")" 'example/project: unexpected GitHub output: notice: a new gh-axi version is available' \
    'the blocker names the repo and the unexpected line'
  assert_contains "$(cat "$lane/.run.err")" 'open PR listing failed for example/project (attempt 2): unexpected GitHub output' \
    'the run log names the unexpected line'
  pass 'progress: PR listing failures are named and retried once, and persistent ones still hold starts'
}

test_github_reads_respect_deadline() {
  make_world github-deadline
  stub_sleep
  cat > "$WORLD_HOME/data/backlog.md" <<'MD'
## Queued

- [ ] merged - Merge payments fix (kind: captain) (hold: merge word) (hold-kind: captain) (pr: https://github.com/example/project/pull/4069)
MD
  printf '{"state":"closed","merged":true}\n' > "$WORLD/pr-4069.json"
  FM_OFFICER_RUN_TIMEOUT=30 run_progress > "$WORLD/output" || fail 'deadline-bounded GitHub reads failed'
  local file="$WORLD_HOME/data/officers/progress/$DATE.json"
  assert_contains "$(jq -r '.coverage[]' "$file")" 'pull/4069 (run deadline reached)' 'skipped PR state read is a named gap'
  assert_contains "$(jq -r '.coverage[]' "$file")" 'open PR discovery unavailable' 'skipped open PR listing is a named gap'
  assert_not_contains "$(cat "$WORLD/calls" 2>/dev/null)" 'pulls' 'no GitHub read starts after the run deadline'
  assert_equals 'merged' "$(jq -r '.excluded[].id' "$file")" 'an unchecked merge ask stays listed'
  pass 'progress: GitHub reads stop at the run deadline and publish the gap'
}

linear_items() {  # <id>=<title> ...: list them all as unstarted, each readable in full
  python3 -I - "$WORLD" "$@" <<'PY'
import json, sys
root, specs = sys.argv[1], sys.argv[2:]
listed = []
for spec in specs:
    ident, title = spec.split('=', 1)
    issue = {'identifier': ident, 'title': title, 'state': 'Todo', 'stateType': 'unstarted', 'priority': 0}
    listed.append(issue)
    json.dump({'ok': True, 'data': {'issue': dict(issue, parent=None, description='')}}, open(root + '/linear/' + ident + '.json', 'w'))
json.dump({'ok': True, 'data': {'issues': listed}}, open(root + '/linear/list.json', 'w'))
PY
}

shaped_items() {  # <id>=<title>[=<stateType>] ...: the whole open set, each entry as `linear-axi issue list` gives it
  python3 -I - "$WORLD" "$@" <<'PY'
import json, sys
root, specs = sys.argv[1], sys.argv[2:]
listed = []
for spec in specs:
    ident, title, *kind = spec.split('=')
    kind = kind[0] if kind else 'unstarted'
    issue = {'identifier': ident, 'title': title, 'state': 'Todo', 'team': 'PC', 'stateType': kind, 'priority': 3,
             'url': 'https://linear.app/x/issue/' + ident, 'project': None, 'description': 'Body of ' + ident, 'assignee': None}
    listed.append(issue)
    json.dump({'ok': True, 'data': {'issue': dict(issue, parent=None)}}, open(root + '/linear/' + ident + '.json', 'w'))
json.dump({'ok': True, 'data': {'issues': listed}}, open(root + '/linear/list.json', 'w'))
PY
}

changed_node() {  # <id> <title> <stateType> [extra jq object]: one issue as Linear's change query returns it
  jq -n --arg id "$1" --arg title "$2" --arg type "$3" --argjson extra "${4:-{\}}" \
    '{identifier: $id, title: $title, description: ("Body of " + $id), priority: 3, url: ("https://linear.app/x/issue/" + $id),
      updatedAt: "2026-10-25T05:00:00.000Z", archivedAt: null, trashed: null, previousIdentifiers: [],
      state: {name: "Todo", type: $type}, team: {key: "PC"}, project: null, assignee: null} + $extra'
}

test_linear_cursor_reads_only_changes() {
  make_world cursor
  local lane="$WORLD_HOME/data/officers/progress" file KEEP_CURSOR=1
  file="$lane/$DATE.json"
  shaped_items 'PC-81=Bug: first' 'PC-82=Bug: second' 'PC-83=Bug: third' 'PC-85=Bug: moved away' 'PC-86=Bug: archived'
  run_progress > "$WORLD/output" || fail 'the first run must succeed'
  assert_contains "$(cat "$WORLD/output")" 'Linear coverage: scan full' 'a run with no cursor sweeps in full'
  assert_contains "$(cat "$WORLD/calls")" 'issue list' 'the sweep lists the team with linear-axi'
  assert_equals '0' "$(jq '.runs_since_full' "$lane/linear-cursor.json")" 'a sweep leaves the count at zero'
  assert_equals '5' "$(jq '.entries | length' "$lane/linear-cursor.json")" 'the cursor keeps every open item read'
  # Changes: PC-82 renamed, PC-83 closed, PC-84 new, PC-85 moved to another team, PC-86 archived.
  { changed_node PC-82 'Bug: second, renamed' unstarted
    changed_node PC-83 'Bug: third' completed
    changed_node PC-84 'Bug: fourth' unstarted
    changed_node FLEET-9 'Bug: moved away' unstarted '{"team": {"key": "FLEET"}, "previousIdentifiers": ["PC-85"]}'
    changed_node PC-86 'Bug: archived' unstarted '{"archivedAt": "2026-10-25T04:00:00.000Z"}'; } | jq -s . > "$WORLD/delta.json"
  shaped_items 'PC-81=Bug: first' 'PC-82=Bug: second, renamed' 'PC-84=Bug: fourth'
  jq '.cursor = "2026-10-20T00:00:00.000Z"' "$lane/linear-cursor.json" > "$WORLD/c.json" && cp "$WORLD/c.json" "$lane/linear-cursor.json"
  : > "$WORLD/calls"; : > "$WORLD/graphql-calls"; : > "$WORLD/delta-calls"
  run_progress > "$WORLD/output" || fail 'the incremental run must succeed'
  assert_contains "$(cat "$WORLD/output")" 'Linear coverage: scan incremental, 5 changed items' 'a run with a cursor reads only the changes'
  assert_not_contains "$(cat "$WORLD/calls")" 'issue list' 'an incremental run lists nothing with linear-axi'
  assert_equals 'PC-81 PC-82 PC-84' "$(jq -r '[.start_requests[].id] | join(" ")' "$file")" \
    'changed, closed, moved, archived and new items all land as a full read would put them'
  assert_equals '2026-10-20T00:00:00.000Z' "$(head -n 1 "$WORLD/delta-calls" | jq -r '.since')" 'the change read starts at the saved cursor'
  assert_equals '1' "$(jq '.runs_since_full' "$lane/linear-cursor.json")" 'an incremental run counts toward the next sweep'
  assert_equals '2026-10-25T04:55:00.000Z' "$(jq -r '.cursor' "$lane/linear-cursor.json")" \
    'the cursor is the newest update seen, five minutes back'
  cp "$file" "$WORLD/incremental.json"; cp "$lane/$DATE.md" "$WORLD/incremental.md"
  # The same data read in full gives the same findings.
  mv "$lane/linear-cursor.json" "$lane/linear-cursor.json.prev"; : > "$WORLD/calls"
  run_progress > "$WORLD/output" || fail 'the full run must succeed'
  assert_contains "$(cat "$WORLD/calls")" 'issue list' 'a missing cursor sweeps in full'
  assert_equals "$(jq -S 'del(.linear_coverage)' "$WORLD/incremental.json")" "$(jq -S 'del(.linear_coverage)' "$file")" \
    'an incremental run and a full run over the same data publish the same digest data'
  assert_equals "$(grep -v '^- Linear:' "$WORLD/incremental.md")" "$(grep -v '^- Linear:' "$lane/$DATE.md")" \
    'and the same digest text, apart from the counts of what was read'
  # A failed run leaves the cursor where the last good run put it.
  cp "$lane/linear-cursor.json" "$WORLD/cursor-good.json"
  printf '404\n' > "$WORLD/delta-status"
  printf 'not json\n' > "$WORLD/linear/list.json"
  run_progress > "$WORLD/output" 2> "$WORLD/err" || fail 'a run with unreadable Linear must still publish'
  assert_contains "$(cat "$lane/.run.err")" 'Linear delta read failed, so the run swept in full' 'a failed change read falls back to a sweep'
  assert_contains "$(jq -r '.coverage[]' "$file")" 'Linear discovery' 'an unreadable listing is a named gap'
  assert_equals "$(cat "$WORLD/cursor-good.json")" "$(cat "$lane/linear-cursor.json")" 'a run whose listing failed does not advance the cursor'
  # A change read that fails alone is a sweep that still succeeds, and it resets the schedule.
  shaped_items 'PC-81=Bug: first' 'PC-82=Bug: second, renamed' 'PC-84=Bug: fourth'
  run_progress > "$WORLD/output" 2> /dev/null || fail 'the sweep fallback must succeed'
  assert_contains "$(cat "$WORLD/output")" 'Linear coverage: scan full' 'the fallback is a full sweep'
  assert_equals '0' "$(jq '.runs_since_full' "$lane/linear-cursor.json")" 'a good sweep resets the count'
  mv "$WORLD/delta-status" "$WORLD/delta-status.prev"
  # The scheduled sweep: every 7th run, and after a week.
  jq '.runs_since_full = 6' "$lane/linear-cursor.json" > "$WORLD/c.json" && cp "$WORLD/c.json" "$lane/linear-cursor.json"
  run_progress > "$WORLD/output" || fail 'the scheduled run must succeed'
  assert_contains "$(cat "$WORLD/output")" 'Linear coverage: scan full' 'the 7th run sweeps in full'
  jq --argjson t "$((NOW - 8 * 86400))" '.last_full = $t' "$lane/linear-cursor.json" > "$WORLD/c.json" && cp "$WORLD/c.json" "$lane/linear-cursor.json"
  run_progress > "$WORLD/output" || fail 'the aged run must succeed'
  assert_contains "$(cat "$WORLD/output")" 'Linear coverage: scan full' 'a cursor older than a week sweeps in full'
  assert_equals "$NOW" "$(jq '.last_full' "$lane/linear-cursor.json")" 'a sweep records when it ran'
  run_progress > "$WORLD/output" || fail 'the next run must succeed'
  assert_contains "$(cat "$WORLD/output")" 'Linear coverage: scan incremental' 'the run after a sweep reads only changes'
  # A sweep that read an entry the run cannot use is not a good run, so it saves no cursor.
  mv "$lane/linear-cursor.json" "$lane/linear-cursor.json.prev"
  python3 -I - "$WORLD/linear/list.json" <<'PY2'
import json, sys
doc = json.load(open(sys.argv[1]))
del doc['data']['issues'][0]['title']
json.dump(doc, open(sys.argv[1], 'w'))
PY2
  run_progress > "$WORLD/output" || fail 'a run with a malformed entry must still publish'
  assert_contains "$(jq -r '.coverage[]' "$file")" 'malformed issue data' 'the malformed entry is a named gap'
  assert_absent "$lane/linear-cursor.json" 'a sweep whose rows could not be built saves no cursor'
  shaped_items 'PC-81=Bug: first' 'PC-82=Bug: second, renamed' 'PC-84=Bug: fourth'
  run_progress > "$WORLD/output" || fail 'the repaired run must succeed'
  # A different team list is a different listing, so it sweeps.
  sed -i.bak 's/team: PC;/team: PC,FLEET;/' "$WORLD_HOME/data/officers.md"
  run_progress > "$WORLD/output" || fail 'the two-team run must succeed'
  assert_contains "$(cat "$WORLD/output")" 'Linear coverage: scan full' 'a changed team list sweeps in full'
  pass 'progress: the Linear cursor reads only changes, advances only on success, and sweeps on schedule'
}

test_linear_labels_classify_starts() {
  make_world labels
  stub_sleep
  linear_items 'PC-71=Plain unlabelled title' 'PC-72=Harden the login form' 'PC-73=Fix the invoice total' \
    'PC-74=Crash on empty watchlist' 'PC-75=Quarterly review pass'
  printf '{"PC-72":["security","agent"],"PC-73":["Bug","billing"],"PC-74":["Bug","agent"],"PC-75":["scheduled-review"]}\n' > "$WORLD/labels.json"
  printf '1\n' > "$WORLD/labels-page-size"
  local file="$WORLD_HOME/data/officers/progress/$DATE.json" lane="$WORLD_HOME/data/officers/progress" usage="$WORLD/usage/usage.jsonl"
  # Linear's published rate-limit headers (developers.linear.app, Rate limiting).
  printf '{"X-RateLimit-Requests-Limit":"2500","X-RateLimit-Requests-Remaining":"2400","X-RateLimit-Complexity-Limit":"3000000","X-RateLimit-Complexity-Remaining":"2990000","X-Complexity":"120"}\n' \
    > "$WORLD/labels-headers"
  FM_LINEAR_USAGE_DIR="$WORLD/usage" FM_LINEAR_USAGE_NO_POST=1 run_progress >/dev/null 2>&1 || fail 'a labelled run must publish state'
  assert_equals '4' "$(wc -l < "$usage" | tr -d ' ')" 'each label page read writes one Linear usage line'
  assert_equals 'officer:progress 200 2500 2400 3000000 2990000 120 linear-token null' \
    "$(jq -r '[.job, .status, .requests_limit, .requests_remaining, .complexity_limit, .complexity_remaining, .complexity, .key, .retry_after] | map(tostring) | join(" ")' "$usage" | sort -u)" \
    'a usage line names the job, the HTTP status, the rate-limit headers and only the key name'
  assert_equals 'officer:progress' "$(sort -u "$WORLD/linear-jobs")" 'every linear-axi call is attributed to the progress officer'
  assert_equals 'PC-72 PC-74 PC-75' "$(jq -r '[.start_requests[].id] | join(" ")' "$file")" \
    'security, bug and scheduled-review labels start work and an unlabelled item does not'
  assert_equals 'security linear-label:security' "$(jq -r '.start_requests[0] | .authorising_class + " " + .tag_source' "$file")" \
    'a label authorises its class and the start names the label'
  assert_equals 'code-review linear-label:scheduled-review' "$(jq -r '.start_requests[2] | .authorising_class + " " + .tag_source' "$file")" \
    'the scheduled-review label places an item in the code-review class'
  assert_not_contains "$(jq -r '[.start_requests[].id, .excluded[].id] | join(" ")' "$file")" 'PC-73' \
    'a billing label keeps a bug label from authorising a start'
  assert_equals '2' "$(jq '.unclassified' "$file")" 'the unlabelled and the billing-labelled items stay unclassified'
  assert_equals '4' "$(wc -l < "$WORLD/graphql-calls" | tr -d ' ')" 'the label read pages through every answer (4 labelled items, page size 1)'
  assert_contains "$(cat "$WORLD/graphql-calls")" 'auth=Bearer ' 'the label read sends the fleet credential'
  assert_not_contains "$(jq -r '.coverage[]' "$file")" 'Linear labels' 'a successful label read leaves no label gap'
  assert_not_contains "$(cat "$file" "$lane/$DATE.md" "$lane/.run.err" 2>/dev/null)" 'FIXTURETOKEN' 'the credential never reaches the digest or the log'
  # A failed read is a named gap and classification falls back to titles and tags.
  printf '429\n' > "$WORLD/labels-status"
  printf '{"Retry-After":"60","X-RateLimit-Requests-Limit":"2500","X-RateLimit-Requests-Remaining":"0"}\n' > "$WORLD/labels-headers"
  : > "$usage"; : > "$WORLD/linear-jobs"
  LINEAR_JOB=fleet:caller FM_LINEAR_USAGE_DIR="$WORLD/usage" FM_LINEAR_USAGE_NO_POST=1 run_progress >/dev/null 2>&1 \
    || fail 'a failed label read must still publish state'
  assert_equals 'fleet:caller 429 0 60' "$(jq -r '[.job, .status, .requests_remaining, .retry_after] | map(tostring) | join(" ")' "$usage")" \
    'a rate-limited read writes one usage line with its status and Retry-After, under the job the caller set'
  assert_equals 'fleet:caller' "$(sort -u "$WORLD/linear-jobs")" 'a LINEAR_JOB the caller set is kept for linear-axi'
  assert_equals '0' "$(jq '.start_requests | length' "$file")" 'without labels the unlabelled items do not start'
  assert_contains "$(jq -r '.coverage[]' "$file")" 'Linear labels unavailable: Linear GraphQL answered HTTP 429 (rate limited)' \
    'the label gap names its cause'
  assert_equals 'null' "$(jq -r '.filler' "$file")" 'a label gap never looks like an idle fleet'
  pass 'progress: Linear labels classify starts, reserved labels do not, and a failed read is a named gap'
}

test_linear_reads_survive_one_bad_root() {
  make_world bad-root
  stub_sleep
  sed -i 's/requested: PC-10;/requested: PC-10,PC-11,PC-12;/' "$WORLD_HOME/data/officers.md"
  python3 -I - "$WORLD/linear" <<'PY'
import json, pathlib, sys
root = pathlib.Path(sys.argv[1])
for ident, title in (('PC-11', 'Good root'), ('PC-12', 'Last root')):
    (root / (ident + '.json')).write_text(json.dumps({'ok': True, 'data': {'issue': {
        'identifier': ident, 'title': title, 'state': 'Todo', 'stateType': 'unstarted', 'parent': None, 'description': ''}}}))
(root / 'PC-10.json').write_text('Update available: linear-sdk-axi 0.3.0\n')
PY
  local file="$WORLD_HOME/data/officers/progress/$DATE.json"
  run_progress >/dev/null 2>&1 || fail 'a bad root must still publish state'
  assert_contains "$(jq -r '.coverage[]' "$file")" 'requested tree PC-10: invalid JSON response (exit 0; 39 bytes; first line: Update available: linear-sdk-axi 0.3.0)' \
    'the bad root is named with what the CLI printed'
  assert_not_contains "$(jq -r '.coverage[]' "$file")" 'queued hierarchy reads skipped' 'the rest of the queue is not skipped'
  assert_contains "$(cat "$WORLD/calls")" 'issue view PC-11' 'the root after the bad one is read'
  assert_contains "$(cat "$WORLD/calls")" 'issue view PC-12' 'the last root is read'
  assert_equals '2' "$(grep -c 'issue view PC-10' "$WORLD/calls")" 'an unreadable body is read once more before it is a gap'
  # Notice lines around a valid object are tolerated, so that root reads normally.
  python3 -I - "$WORLD/linear/PC-10.json" <<'PY'
import json, sys
body = json.dumps({'ok': True, 'data': {'issue': {'identifier': 'PC-10', 'title': 'Noisy root', 'state': 'Todo',
                   'stateType': 'unstarted', 'parent': None, 'description': ''}, 'subIssues': []}})
open(sys.argv[1], 'w').write('warning: linear-sdk-axi 0.3.0 is available\n' + body + '\nrun update to upgrade\n')
PY
  run_progress >/dev/null 2>&1 || fail 'a noisy answer must still publish state'
  assert_not_contains "$(jq -r '.coverage[]' "$file")" 'PC-10' 'notice lines beside a valid object do not make a gap'
  pass 'progress: one unreadable root skips only itself, and notice lines beside valid JSON are tolerated'
}

test_open_pr_discovery_is_per_repo() {
  make_world pr-per-repo
  stub_sleep
  sed -i 's#repos: example/project;#repos: example/project,example/other,example/PropertyCompass2;#' "$WORLD_HOME/data/officers.md"
  printf -- '## Queued\n\n- [ ] other-bug - Bug: other repo crash (repo: example/other)\n- [ ] project-bug - Bug: project crash (repo: example/project)\n- [ ] loose-bug - Bug: loose crash\n' > "$WORLD_HOME/data/backlog.md"
  linear_item PC-61 'Bug: team work for the app'
  local stub="$WORLD/gh-axi-real" file="$WORLD_HOME/data/officers/progress/$DATE.json" lane="$WORLD_HOME/data/officers/progress"
  cp "$FAKEBIN/gh-axi" "$stub"
  # limit-<repo> holds how many more listings of that repo answer with GitHub's rate-limit error; a blank-<repo>
  # file makes that repo answer as gh-axi does for zero open PRs: one newline.
  cat > "$FAKEBIN/gh-axi" <<SH
#!/usr/bin/env bash
case "\$3" in
  */pulls\?*)
    name=\${3#/repos/example/}; name=\${name%%/*}
    echo "\$3" >> "\$PROGRESS_WORLD/listings-\$name"
    n=\$(cat "\$PROGRESS_WORLD/limit-\$name" 2>/dev/null || echo 0)
    if [ "\$n" -gt 0 ]; then echo \$((n - 1)) > "\$PROGRESS_WORLD/limit-\$name"; echo 'API rate limit exceeded for installation' >&2; exit 1; fi
    if [ -e "\$PROGRESS_WORLD/blank-\$name" ]; then printf '\n'; exit 0; fi ;;
esac
exec "$stub" "\$@"
SH
  chmod +x "$FAKEBIN/gh-axi"
  clear_listings() { rm -f "$WORLD"/sleeps "$WORLD"/listings-* "$WORLD"/limit-* "$WORLD"/blank-*; }
  start_ids() { jq -r '[.start_requests[].id] | sort | join(" ")' "$file"; }
  # A lone newline is a repo with no open PRs: no retry, no wait, and every start goes ahead.
  touch "$WORLD/blank-project" "$WORLD/blank-other" "$WORLD/blank-PropertyCompass2"
  run_progress >/dev/null 2>&1 || fail 'repos with no open PRs must publish state'
  assert_equals '1' "$(wc -l < "$WORLD/listings-other" | tr -d ' ')" 'a blank answer is read once'
  assert_equals 'no sleeps' "$([ -e "$WORLD/sleeps" ] && cat "$WORLD/sleeps" || echo 'no sleeps')" 'a blank answer is never waited on'
  assert_equals 'PC-61 loose-bug other-bug project-bug' "$(start_ids)" 'zero open PRs holds no start'
  assert_not_contains "$(jq -r '.coverage[]' "$file")" 'Starts held' 'zero open PRs is not a coverage gap'
  clear_listings
  # A rate-limited answer is retried with backoff and the starts go through.
  echo 2 > "$WORLD/limit-other"
  run_progress >/dev/null 2>&1 || fail 'a retried rate-limited listing must publish state'
  assert_equals '3' "$(wc -l < "$WORLD/listings-other" | tr -d ' ')" 'a rate-limited answer is retried with backoff (two limits, then the list)'
  assert_equals '2 8' "$(tr '\n' ' ' < "$WORLD/sleeps" | sed 's/ $//')" 'the waits back off 2 then 8 seconds'
  assert_equals 'PC-61 loose-bug other-bug project-bug' "$(start_ids)" 'every start goes through once the list arrives'
  assert_not_contains "$(jq -r '.coverage[]' "$file")" 'Starts held' 'a recovered listing holds nothing'
  clear_listings
  # One repo stays limited: its starts and unclaimed starts are held, and the gap is named per repo.
  echo 99 > "$WORLD/limit-other"
  run_progress >/dev/null 2>&1 || fail 'a persistently limited repo must publish state'
  assert_equals '4' "$(wc -l < "$WORLD/listings-other" | tr -d ' ')" 'a limited repo is tried four times in all'
  assert_equals '1' "$(wc -l < "$WORLD/listings-project" | tr -d ' ')" 'each answering repo is listed once per run'
  assert_equals 'PC-61 project-bug' "$(start_ids)" 'starts for the repos that answered still go'
  assert_contains "$(jq -r '.excluded[] | .id + ": " + .reason' "$file")" 'other-bug: Start deferred because the duplicate-start check is unavailable for example/other' \
    'the limited repo holds its own start'
  assert_contains "$(jq -r '.excluded[] | .id + ": " + .reason' "$file")" 'loose-bug: Start deferred because no repository claims it and the duplicate-start check is unavailable for example/other' \
    'work no repo claims is held while a list is missing'
  assert_contains "$(jq -r '.coverage[]' "$file")" 'Starts held for example/other: duplicate-start check unavailable: open PR discovery unavailable or incomplete (example/other: gh-axi read failed (exit 1): API rate limit exceeded for installation); unclaimed starts held too: loose-bug' \
    'the gap names the repo, the cause and the unclaimed start'
  assert_not_contains "$(jq -r '.coverage[]' "$file")" 'example/project' 'the repo that answered is not named as a gap'
  assert_not_contains "$(jq -r '.coverage[]' "$file")" 'Starts held: duplicate-start check unavailable' 'one repo never holds every start'
  clear_listings
  # The PropertyCompass2 list fails while another repo answers: the team Linear item is held, the others rank.
  echo 99 > "$WORLD/limit-PropertyCompass2"
  run_progress >/dev/null 2>&1 || fail 'a limited PropertyCompass2 listing must publish state'
  assert_equals 'other-bug project-bug' "$(start_ids)" 'rows from the answering repos still rank'
  assert_contains "$(jq -r '.excluded[] | .id + ": " + .reason' "$file")" 'PC-61: Start deferred because the duplicate-start check is unavailable for example/PropertyCompass2' \
    'a team Linear item is held with its PropertyCompass2 repo'
  clear_listings
  # Every repo limited: no PR evidence at all, so every start waits.
  echo 99 > "$WORLD/limit-project"; echo 99 > "$WORLD/limit-other"; echo 99 > "$WORLD/limit-PropertyCompass2"
  run_progress >/dev/null 2>&1 || fail 'all repos limited must still publish state'
  assert_equals '' "$(start_ids)" 'with every list missing nothing starts'
  assert_contains "$(jq -r '.coverage[]' "$file")" 'Starts held: duplicate-start check unavailable: open PR discovery unavailable or incomplete (example/PropertyCompass2: gh-axi read failed (exit 1): API rate limit exceeded for installation; example/other: ' \
    'every repo is named'
  assert_contains "$(cat "$lane/.run.err")" 'open PR listing failed for example/project (attempt 4)' 'a rate-limit error is retried four times'
  clear_listings
  # A fleet item filed in team PC lives in a fleet repo, so it is held while firstmate's list is missing even
  # though PropertyCompass2's list answers; team app work still ranks.
  sed -i 's#example/PropertyCompass2;#example/PropertyCompass2,example/firstmate;#' "$WORLD_HOME/data/officers.md"
  python3 -I - "$WORLD" <<'PY'
import json, sys
root = sys.argv[1]
issues = [dict(identifier=i, title=t, state='Todo', stateType='unstarted', priority=0)
          for i, t in (('PC-61', 'Bug: team work for the app'), ('PC-62', 'Bug: officer digest drops a line'))]
json.dump({'ok': True, 'data': {'issues': issues}}, open(root + '/linear/list.json', 'w'))
for issue in issues:
    json.dump({'ok': True, 'data': {'issue': dict(issue, parent=None, description='')}}, open(root + '/linear/' + issue['identifier'] + '.json', 'w'))
json.dump({'PC-62': ['area:fleet']}, open(root + '/labels.json', 'w'))
PY
  echo 99 > "$WORLD/limit-firstmate"
  run_progress >/dev/null 2>&1 || fail 'a limited firstmate listing must publish state'
  assert_equals 'PC-61 other-bug project-bug' "$(start_ids)" 'app and repo-tagged work still ranks'
  assert_contains "$(jq -r '.excluded[] | .id + ": " + .reason' "$file")" 'PC-62: Start deferred because no repository claims it and the duplicate-start check is unavailable for example/firstmate' \
    'an area:fleet team item is not attributed to PropertyCompass2'
  pass 'progress: open PR discovery retries limits, reads a blank list as no PRs, and holds only the failed repo and unclaimed work'
}

test_ancestor_asks_hold_only_routed_asks() {
  make_world ancestor-asks
  python3 -I - "$WORLD/linear" <<'PYFIX'
import json, pathlib, sys
root = pathlib.Path(sys.argv[1])
spec = [('PC-10', 'Requested fleet tooling', 'started', None),
        ('PC-24', 'Billing settings redesign', 'started', 'PC-10'),
        ('PC-25', 'Add settings form', 'unstarted', 'PC-24'),
        ('PC-26', 'Bug: billing rounding', 'unstarted', None),
        ('PC-27', 'Bug: rounding test missing', 'unstarted', 'PC-26'),
        ('PC-28', 'Choose pricing tier', 'unstarted', 'PC-10'),
        ('PC-29', 'Implement tier screen', 'unstarted', 'PC-28')]
issues = []
for ident, title, state, parent in spec:
    issue = dict(identifier=ident, title=title, state='Todo', stateType=state, priority=0)
    issues.append(issue)
    (root / (ident + '.json')).write_text(json.dumps(dict(ok=True, data=dict(
        issue=dict(issue, parent=parent + ' Parent' if parent else None, description='')))))
(root / 'list.json').write_text(json.dumps(dict(ok=True, data=dict(issues=issues))))
PYFIX
  cat > "$WORLD_HOME/data/backlog.md" <<'MD'
## Queued

- [ ] rounding-test - Rounding test missing (kind: bug) (linear: PC-27)
- [ ] rounding - Fix billing rounding (linear: PC-26)
MD
  run_progress > "$WORLD/output" || fail 'ancestor ask run failed'
  local file="$WORLD_HOME/data/officers/progress/$DATE.json"
  assert_equals 'PC-25 PC-26 PC-27' "$(jq -r '[.start_requests[].linear_id] | sort | join(" ")' "$file")" \
    'children of in-flight or startable ancestors start'
  assert_equals 'PC-28' "$(jq -r '[.asks_for_lee[].linear_id] | join(" ")' "$file")" 'an unstarted pricing choice asks Lee'
  assert_equals 'PC-29' "$(jq -r '[.excluded[].linear_id] | join(" ")' "$file")" 'only a child of a listed ask waits'
  pass 'progress: descendants wait only for ancestors listed as Lee asks'
}

test_linear_rate_limit_recovers() {
  make_world rate-recovery
  stub_sleep
  printf '{"ok":true,"data":{"issues":[],"pagination":{"hasNextPage":true,"endCursor":"second"}}}\n' > "$WORLD/linear/page-first.json"
  printf '{"ok":false,"error":{"code":"RATE_LIMITED"}}\n' > "$WORLD/linear/page-second.json"
  printf '3\n' > "$WORLD/linear/rate-left"
  run_progress > "$WORLD/output" || fail 'rate-limited page recovery failed'
  local file="$WORLD_HOME/data/officers/progress/$DATE.json"
  assert_equals '3' "$(jq '.linear_coverage.rate_limit_retries' "$file")" 'run-wide backoff survives more than two rate limits'
  assert_equals '8' "$(jq '.linear_coverage.pages_fetched' "$file")" 'team and unblocked discovery finish after recovery'
  assert_not_contains "$(jq -r '.coverage[]' "$file")" 'RATE_LIMITED' 'successful retry completes discovery'
  assert_contains "$(cat "$WORLD/sleeps")" '120' 'repeated rate limits increase backoff'
  assert_contains "$(cat "$WORLD/sleeps")" '12' 'remaining requests retain slower pacing'
  make_world rate-deadline
  stub_sleep
  printf '{"ok":false,"error":{"code":"RATE_LIMITED"}}\n' > "$WORLD/linear/list.json"
  FM_OFFICER_RUN_TIMEOUT=70 run_progress > "$WORLD/output" || fail 'rate-limit deadline reporting failed'
  file="$WORLD_HOME/data/officers/progress/$DATE.json"
  assert_contains "$(jq -r '.coverage[]' "$file")" 'run deadline reached before rate-limit retry' 'rate-limit waits preserve the run deadline'
  assert_equals '1' "$(jq '.linear_coverage.rate_limit_retries' "$file")" 'no retry exceeds the remaining run time'
  assert_equals '30' "$(paste -sd' ' "$WORLD/sleeps")" 'deadline stops backoff before another long wait'
  pass 'progress: rate-limited pages recover within the run budget'
}

test_linear_pagination() {
  make_world pagination
  printf '{"ok":true,"data":{"issues":[{"identifier":"PC-1","title":"Bug: first","state":"Todo"}],"pagination":{"hasNextPage":true,"endCursor":"second"}}}\n' > "$WORLD/linear/page-first.json"
  printf '{"ok":true,"data":{"issues":[{"identifier":"PC-2","title":"Bug: second","state":"Todo"},{"identifier":"PC-3","title":"Tidy docs","state":"Todo"}],"pagination":{"hasNextPage":false,"endCursor":"last"}}}\n' > "$WORLD/linear/page-second.json"
  printf '{"ok":true,"data":{"issue":{"identifier":"PC-10","title":"Root","state":"Done"},"subIssues":[]}}\n' > "$WORLD/linear/PC-10.json"
  printf '{"ok":true,"data":{"issue":{"identifier":"PC-1","title":"Bug: first","state":"Todo","parent":null}}}\n' > "$WORLD/linear/PC-1.json"
  printf '{"ok":true,"data":{"issue":{"identifier":"PC-2","title":"Bug: second","state":"Todo","parent":null}}}\n' > "$WORLD/linear/PC-2.json"
  run_progress > "$WORLD/output" || fail 'paged discovery failed'
  local file="$WORLD_HOME/data/officers/progress/$DATE.json"
  assert_equals 'PC-1 PC-2' "$(jq -r '[.start_requests[].id] | join(" ")' "$file")" 'all team pages are classified'
  assert_equals '8 6' "$(jq -r '.linear_coverage | "\(.pages_fetched) \(.items_seen)"' "$file")" 'every state pass counts pages and items'
  assert_contains "$(cat "$WORLD/calls")" '--state started' 'the team listing reads open states'
  assert_not_contains "$(cat "$WORLD/calls")" '--state completed' 'completed issues are never listed'
  assert_not_contains "$(cat "$WORLD/calls")" '--state canceled' 'canceled issues are never listed'
  assert_not_contains "$(grep -e '--unblocked' "$WORLD/calls")" '--state started' 'the unblocked listing reads only unstarted states'
  assert_contains "$(cat "$WORLD/calls")" 'issue view PC-1 --full' 'start candidates are read in full'
  assert_not_contains "$(cat "$WORLD/calls")" 'issue view PC-3' 'ordinary list items never cause view calls'
  assert_contains "$(cat "$WORLD_HOME/data/officers/progress/$DATE.md")" '8 pages' 'digest reports coverage counts'
  assert_contains "$(cat "$WORLD/output")" '8 pages' 'run log reports coverage counts'
  pass 'progress: paginates open-state listings and reads only start candidates'
}

test_linear_rate_limit() {
  make_world rate-limit
  printf '{"ok":true,"data":{"issues":[{"identifier":"PC-1","title":"Bug: first","state":"Todo"}],"pagination":{"hasNextPage":true,"endCursor":"second"}}}\n' > "$WORLD/linear/page-first.json"
  printf '{"ok":false,"error":{"code":"UNKNOWN","message":"rate limit exceeded; never echo external secrets"}}\n' > "$WORLD/linear/page-second.json"
  stub_sleep
  run_progress > "$WORLD/output" || fail 'rate limit must publish available evidence'
  local file="$WORLD_HOME/data/officers/progress/$DATE.json"
  assert_contains "$(jq -r '.coverage[]' "$file")" 'RATE_LIMITED' 'coverage names the actual failure'
  assert_equals '30 60 120' "$(paste -sd' ' "$WORLD/sleeps")" 'a limit that outlasts the short backoff is not waited on further'
  assert_contains "$(cat "$WORLD/output")" 'Linear quota exhausted, discovery resumes after' 'run log transport includes the cause'
  assert_contains "$(cat "$WORLD_HOME/data/officers/progress/$DATE.md")" 'RATE_LIMITED' 'digest includes cause'
  assert_not_contains "$(cat "$WORLD/output")" 'never echo' 'external messages stay private'
  assert_equals '3' "$(jq '.linear_coverage.rate_limit_retries' "$file")" 'an exhausted quota stops further Linear requests'
  assert_equals '0' "$(jq '.start_requests | length' "$file")" 'incomplete discovery suppresses automatic starts'
  assert_contains "$(jq -r '.excluded[].id' "$file")" 'PC-1' 'successfully fetched items are still classified'
  # The quota is hourly: resume one hour after the limit, never inside this run.
  local resume lane="$WORLD_HOME/data/officers/progress"
  resume=$(jq '.resume_after' "$lane/linear-resume-after.json")
  [ "$resume" -ge $((NOW + 3600 + 210)) ] && [ "$resume" -le $((NOW + 3600 + 300)) ] \
    || fail "resume time is one hour after the exhausting limit (got $resume)"
  assert_contains "$(jq -r '.coverage[]' "$file")" "$(date -u -d "@$resume" +%Y-%m-%dT%H:%M:%SZ)" 'coverage names the resume time'
  : > "$WORLD/calls"
  NOW=$((NOW + 1800)) run_progress > "$WORLD/output" || fail 'run inside the quota window failed'
  assert_not_contains "$(cat "$WORLD/calls")" 'issue list' 'runs before the resume time skip Linear discovery'
  assert_contains "$(jq -r '.coverage[]' "$file")" 'Linear quota exhausted earlier; discovery skipped until' 'the skipped discovery is a named gap'
  printf '{"ok":true,"data":{"issues":[],"pagination":{"hasNextPage":false}}}\n' > "$WORLD/linear/page-second.json"
  : > "$WORLD/calls"
  NOW=$((resume + 1)) run_progress > "$WORLD/output" || fail 'run after the quota window failed'
  assert_contains "$(cat "$WORLD/calls")" 'issue list' 'discovery resumes after the resume time'
  assert_not_contains "$(jq -r '.coverage[]' "$file")" 'RATE_LIMITED' 'resumed discovery completes'
  assert_not_contains "$(jq -r '.coverage[]' "$file")" 'quota exhausted' 'no quota gap once the window has passed'
  pass 'progress: an exhausted Linear quota defers discovery to a later run'
}

test_linear_page_cap() {
  make_world page-cap
  touch "$WORLD/linear/page-cap"
  run_progress > "$WORLD/output" || fail 'page cap must publish coverage'
  local file="$WORLD_HOME/data/officers/progress/$DATE.json"
  assert_contains "$(jq -r '.coverage[]' "$file")" 'page cap reached (100 pages)' 'cap has a specific cause'
  assert_equals '105 100' "$(jq -r '.linear_coverage | "\(.pages_fetched) \(.team_items)"' "$file")" 'page cap retains exact progress'
  assert_equals '0' "$(jq '.start_requests | length' "$file")" 'capped reads suppress automatic starts'
  assert_contains "$(cat "$WORLD/output")" 'page cap reached' 'cap reaches run log transport'
  assert_not_contains "$(cat "$WORLD/calls")" 'issue view' 'an incomplete team listing skips requested-tree reads'
  pass 'progress: page cap names the bound and preserves progress'
}

test_linear_child_cap() {
  make_world child-cap
  python3 -I - "$WORLD/linear/PC-10.json" <<'PYCHILD'
import json,sys
json.dump({'ok':True,'data':{'issue':{'identifier':'PC-10','title':'Root','state':'Todo'},
 'subIssues':[{'identifier':'PC-'+str(n)} for n in range(50)]}},open(sys.argv[1],'w'))
PYCHILD
  sed -i 's/requested: PC-10;/requested: PC-10,PC-11;/' "$WORLD_HOME/data/officers.md"
  run_progress > "$WORLD/output" || fail 'child cap must publish coverage'
  local file="$WORLD_HOME/data/officers/progress/$DATE.json"
  assert_contains "$(jq -r '.coverage[]' "$file")" 'sub-issues page cap reached' 'unpageable child connection never claims complete coverage'
  assert_not_contains "$(jq -r '.coverage[]' "$file")" 'PC-11' 'a failed root never skips the other requested roots'
  assert_contains "$(cat "$WORLD/calls")" 'issue view PC-11' 'the root after the failed one is still read'
  python3 -I - "$WORLD/linear" <<'PYDESC'
import json,os,sys
root=sys.argv[1]
json.dump({'ok':True,'data':{'issue':{'identifier':'PC-10','title':'Root','state':'Todo'},
 'subIssues':[{'identifier':'PC-55'},{'identifier':'PC-56'}]}},open(os.path.join(root,'PC-10.json'),'w'))
json.dump({'ok':False,'error':{'code':'NOT_FOUND'}},open(os.path.join(root,'PC-55.json'),'w'))
PYDESC
  run_progress > "$WORLD/output" || fail 'descendant failure must publish coverage'
  assert_contains "$(jq -r '.coverage[]' "$file")" 'requested-tree descendant PC-55: NOT_FOUND (exit 0); its descendants were not read' \
    'a failed descendant read is named as a descendant'
  assert_contains "$(cat "$WORLD/calls")" 'issue view PC-56' 'a sibling after the failed descendant is still read'
  assert_equals '0' "$(jq '.start_requests | length' "$file")" 'incomplete hierarchy suppresses starts'
  pass 'progress: hidden CLI child limit is an explicit coverage gap'
}

test_start_candidate_checks() {
  make_world start-checks
  python3 -I - "$WORLD" <<'PY'
import json, os, sys
root = sys.argv[1]
cut = '\n... (truncated, 400 chars total - use --full to see complete body)'
spec = [('PC-30', 'Parent epic', None, '', ''),
        ('PC-31', 'Bug: child of a blocked parent', 'PC-30', '', ''),
        ('PC-32', 'Bug: held in the full text', None, 'Details' + cut, 'Details (hold: Lee decides)'),
        ('PC-33', 'Tidy docs', None, 'Notes' + cut, 'Notes'),
        ('PC-34', 'Bug: ready', None, '', '')]
listed = []
for ident, title, parent, short, full in spec:
    doc = {'identifier':ident, 'title':title, 'state':'Todo', 'stateType':'unstarted', 'priority':0}
    listed.append(dict(doc, description=short))
    json.dump({'ok':True,'data':{'issue':dict(doc, parent=parent and parent + ' Parent title', description=full)}},
              open(os.path.join(root,'linear',ident+'.json'),'w'))
json.dump({'ok':True,'data':{'issues':listed}}, open(os.path.join(root,'linear','list.json'),'w'))
json.dump({'ok':True,'data':{'issues':listed[1:]}}, open(os.path.join(root,'linear','unblocked.json'),'w'))
PY
  local file="$WORLD_HOME/data/officers/progress/$DATE.json"
  run_progress >/dev/null || fail 'start check run failed'
  assert_equals 'PC-34' "$(jq -r '[.start_requests[].id] | join(" ")' "$file")" 'only fully checked candidates start'
  assert_equals 'PC-31 PC-32' "$(jq -r '[.excluded[].id] | sort | join(" ")' "$file")" \
    'a blocked parent and a hold after the listing cut both stop a start'
  assert_contains "$(cat "$WORLD/calls")" 'issue view PC-30 --full' 'a candidate parent chain is read'
  assert_not_contains "$(cat "$WORLD/calls")" 'issue view PC-33' 'non-candidates are never read'
  assert_equals '1' "$(jq '.linear_coverage.descriptions_truncated' "$file")" 'unread cut descriptions are counted'
  printf '{"ok":false,"error":{"code":"NOT_FOUND"}}\n' > "$WORLD/linear/PC-34.json"
  run_progress >/dev/null || fail 'failed start check must publish coverage'
  assert_contains "$(jq -r '.coverage[]' "$file")" 'start check PC-34: NOT_FOUND' 'a failed candidate read names its cause'
  assert_equals '0' "$(jq '.start_requests | length' "$file")" 'a candidate whose read failed is not started'
  pass 'progress: start candidates are read in full with their parent chains'
}

test_start_check_budget() {
  make_world start-budget
  stub_sleep
  python3 -I - "$WORLD" <<'PY'
import json, os, sys
root = sys.argv[1]
spec = [('PC-41', 'Bug: lowest ranked', 2), ('PC-42', 'Bug: second', 1), ('PC-43', 'Security: highest ranked', 3)]
listed = []
for ident, title, priority in spec:
    doc = {'identifier':ident, 'title':title, 'state':'Todo', 'stateType':'unstarted', 'priority':priority}
    listed.append(doc)
    json.dump({'ok':True,'data':{'issue':dict(doc, parent=None, description='')}},
              open(os.path.join(root,'linear',ident+'.json'),'w'))
json.dump({'ok':True,'data':{'issues':listed}}, open(os.path.join(root,'linear','list.json'),'w'))
PY
  # 3 padded team states x 98 pages + 1 unstarted page + 2 unblocked pages + 1 requested root = 298 of 300 requests.
  printf '98\n' > "$WORLD/linear/padding"
  local file="$WORLD_HOME/data/officers/progress/$DATE.json"
  run_progress > "$WORLD/output" || fail 'budget-limited start checks must publish state'
  assert_equals 'PC-43 PC-42' "$(jq -r '[.start_requests[].id] | join(" ")' "$file")" \
    'the two highest-ranked checked candidates still start'
  assert_equals 'PC-41' "$(jq -r '[.excluded[].id] | join(" ")' "$file")" 'the lowest-ranked candidate is left unchecked'
  assert_contains "$(jq -r '.coverage[]' "$file")" 'start check PC-41: request budget reached' 'the gap names the candidate and cause'
  assert_equals '1 300' "$(jq -r '.linear_coverage | "\(.unverified_starts) \(.requests)"' "$file")" \
    'unverified candidates are counted within the request budget'
  assert_contains "$(cat "$WORLD/output")" 'Coverage gap: Linear discovery: start check PC-41' 'the run log names the gap'
  pass 'progress: start checks run in rank order and an over-budget candidate alone is withheld'
}

test_backlog_discovery() {
  make_world backlog
  linear_item PC-1 'Bug: reported crash'
  cat > "$WORLD_HOME/data/backlog.md" <<'MD'
## In flight

- [ ] busy - Fix a bug already moving (repo: project) (kind: bug)

## Queued

- [ ] bug-one - Fix a reported crash (repo: project) (kind: bug) (linear: PC-1)
- [ ] cve-fix - Fix CVE-2026-12345 (repo: project) (kind: cve)
- [ ] feature-one - Add the requested export (repo: project) (kind: feature) (requested-by: Lee) (reference: CVE-2026-12345)
- [ ] unasked - Add an unrequested feature (repo: project) (kind: feature)

## Done

- [x] finished - Fix the old crash (repo: project) (kind: bug)
MD
  local out file
  out=$(run_progress) || fail "progress officer run failed: $out"
  file="$WORLD_HOME/data/officers/progress/$DATE.json"
  assert_equals 'cve-fix bug-one feature-one' "$(jq -r '[.start_requests[].id] | join(" ")' "$file")" \
    'only authorised unstarted backlog work is requested, CVE first'
  assert_equals 'null' "$(jq -r '.start_requests[0].linear_id' "$file")" 'a CVE identifier is not a Linear id'
  assert_equals 'PC-1' "$(jq -r '.start_requests[1].linear_id' "$file")" 'Linear evidence is retained'
  assert_equals "$WORLD_HOME" "$(jq -r '.start_requests[1].owner_home' "$file")" 'owning home is named'
  assert_equals 'bug' "$(jq -r '.start_requests[1].authorising_class' "$file")" 'authority is explicit'
  assert_equals '1' "$(jq '.unclassified' "$file")" 'an unrequested feature is counted, not asked'
  assert_equals '0' "$(jq '.asks_for_lee | length' "$file")" 'missing authority alone is not a Lee ask'
  assert_equals 'busy' "$(jq -r '.doing[0].id' "$file")" 'moving work appears in doing'
  assert_equals 'finished' "$(jq -r '.done[0].id' "$file")" 'finished work appears in done'
  assert_contains "$out" "DIGEST $DATE" 'the existing digest protocol is retained'
  assert_not_contains "$(cat "$WORLD/calls")" 'issue view CVE-' 'non-team references never become hierarchy roots'
  pass 'progress: discovers and separates backlog work'
}

test_linear_trees_and_exclusions() {
  make_world linear
  python3 -I - "$WORLD" <<'PY'
import json, os, sys
root = sys.argv[1]
spec = [
 ('PC-10', 'Requested fleet tooling', 'In Progress', None, 3),
 ('PC-11', 'Intermediate work', 'Done', 'PC-10', 3),
 ('PC-12', 'Implement a leaf', 'Todo', 'PC-11', 3),
 ('PC-13', 'Choose pricing for the leaf', 'Todo', 'PC-12', 1),
 ('PC-14', 'Fix CVE-2026-12345', 'Backlog', None, 1),
 ('PC-15', 'Bug: crash on save', 'Todo', None, 2),
 ('PC-16', 'Code review finding: missing bounds check', 'Todo', None, 1),
 ('PC-17', 'Bug: already has a PR', 'Todo', None, 1),
 ('PC-18', 'Bug: carded elsewhere', 'Todo', None, 1),
 ('PC-19', 'Security: token exposure', 'Todo', None, 2),
 ('PC-20', 'Bug: blocked by another issue', 'Todo', None, 1),
 ('PC-21', 'Implement pricing child', 'Todo', 'PC-13', 1),
 ('PC-22', 'Old finished work', 'Done', None, 1),
 ('PC-23', 'Implement the leaf screen', 'Todo', 'PC-13', 1),
 ('PC-24', 'Bug: shipped and released', 'Released', None, 1),
]
listed = []
for ident, title, state, parent, priority in spec:
    doc = {'identifier':ident, 'title':title, 'state':state, 'priority':priority,
           'stateType': 'started' if state == 'In Progress' else 'completed' if state == 'Done' else 'unstarted'}
    if state == 'Released':
        del doc['stateType']  # no stateType: the state name alone must read as finished
    listed.append(doc)
    json.dump({'ok':True,'data':{'issue':dict(doc, parent=parent + ' Parent title' if parent else None,
                                              description='')}},
              open(os.path.join(root,'linear',ident+'.json'),'w'))
json.dump({'ok':True,'data':{'issues':listed}}, open(os.path.join(root,'linear','list.json'),'w'))
json.dump([{'number':17,'title':'PC-17 fix crash','body':'Linear: PC-17',
            'html_url':'https://github.com/example/project/pull/17','head':{'ref':'fix-crash'}}],
          open(os.path.join(root,'prs.json'),'w'))
PY
  cat > "$WORLD_HOME/data/backlog.md" <<'MD'
## Queued

- [ ] carded - Bug: carded elsewhere (kind: bug) (linear: PC-18) (hold: Lee decides) (hold-kind: captain)
- [ ] blocked-bug - Bug: blocked by another issue (kind: bug) (linear: PC-20) (blocked-by: dependency)
- [ ] wording - Ask Lee: Choose revised wording (kind: bug)
- [ ] legal - Change legal text (kind: security)
- [ ] payments - Change payments behavior (kind: bug)
- [ ] business - Make a business decision (kind: fleet) (requested-by: Lee)
- [ ] product - Make a product decision (kind: feature) (requested-by: Lee)
- [ ] open-branch - Fix a crash with an existing PR (kind: bug)
MD
  python3 -I - "$WORLD/prs.json" <<'PY'
import json,sys
path=sys.argv[1]
prs=json.load(open(path))
prs.append({'title':'Fix a crash','body':'','head':{'ref':'fm/open-branch'}})
json.dump(prs,open(path,'w'))
PY
  local file="$WORLD_HOME/data/officers/progress/$DATE.json"
  run_progress >/dev/null || fail 'linear discovery failed'
  assert_equals 'PC-14 PC-19 PC-16 PC-15  PC-12' \
    "$(jq -r '[.start_requests[].linear_id] | join(" ")' "$file")" \
    'security then review/bugs by severity then deeply nested requested work'
  assert_equals 'linear-title-prefix:CVE linear-title-prefix:Security linear-title-prefix:Code review linear-title-prefix:Bug backlog requested-root:PC-10' \
    "$(jq -r '[.start_requests[].tag_source] | join(" ")' "$file")" 'each start names the source of its authority'
  assert_equals '0' "$(jq '.unclassified' "$file")" 'every open item in the tree is classified'
  assert_equals 'PC-10' "$(jq -r '[.doing[].id] | join(" ")' "$file")" 'the requested root in progress is doing'
  assert_equals 'requested-feature' \
    "$(jq -r '.start_requests[] | select(.linear_id == "PC-12") | .authorising_class' "$file")" \
    'a leaf inherits the recorded root request across completed parents'
  assert_equals 'PC-13 PC-21 business legal product wording' \
    "$(jq -r '[.asks_for_lee[].id] | sort | join(" ")' "$file")" 'choices need Lee, including descendants'
  assert_equals 'PC-17 PC-23 blocked-bug carded open-branch' \
    "$(jq -r '[.excluded[].id] | sort | join(" ")' "$file")" 'PRs, blocks, and existing cards exclude starts'
  assert_contains "$(jq -r '.excluded[] | select(.id == "PC-23") | .reason' "$file")" 'PC-13' \
    "a descendant waits for its ancestor's open Lee ask"
  assert_equals 'null' "$(jq -r '.filler' "$file")" 'no filler while authorised work is ready'
  assert_not_contains "$(cat "$WORLD/calls")" 'issue view PC-22' 'finished issues outside a tree are never read one by one'
  assert_not_contains "$(cat "$WORLD/calls")" 'issue view PC-24' 'a Released issue is finished like Done and never read one by one'
  assert_equals '0' "$(jq '[.start_requests[], .doing[], .asks_for_lee[], .excluded[]] | map(select(.id == "PC-24")) | length' "$file")" \
    'a Released issue is never started, doing, asked or excluded work'
  assert_contains "$(cat "$WORLD/calls")" 'issue view PC-11' 'finished ancestors are still read for lineage'
  assert_equals '' "$(jq -r '.done[].id' "$file")" 'Linear history does not fill done'
  assert_contains "$(cat "$WORLD_HOME/data/officers/progress/$DATE.md")" 'PC-12' 'ranked digest includes leaf'
  pass 'progress: discovers deep Linear children, ranks work, and keeps choices for Lee'
}

test_filler_and_failure_coverage() {
  make_world filler
  local file="$WORLD_HOME/data/officers/progress/$DATE.json" out
  out=$(run_progress) || fail 'empty run failed'
  assert_equals 'standing-authority:filler' "$(jq -r '.filler.tag_source' "$file")" 'complete idle evidence proposes filler'
  assert_contains "$out" "DIGEST $DATE 1" 'the filler generates a digest for firstmate'
  assert_equals '0' "$(jq '.start_requests | length' "$file")" 'idle evidence creates no ranked work item'
  assert_equals '0' "$(jq '.coverage | length' "$file")" 'complete idle evidence reports no gap'
  printf 'bad response\n' > "$WORLD/linear/list.json"
  run_progress >/dev/null || fail 'coverage gaps must still publish state'
  assert_equals 'null' "$(jq -r '.filler' "$file")" 'missing evidence never looks like an idle fleet'
  assert_equals '6' "$(jq '.coverage | length' "$file")" 'every failed listing pass is reported'
  printf '{"ok":true,"data":{"issues":[{"identifier":"PC-90","title":"Some work","state":"Todo","stateType":"unstarted"}]}}\n' > "$WORLD/linear/list.json"
  printf '{"PC-90":["Bug"]}\n' > "$WORLD/linear/labels.json"
  mv "$WORLD/linear/labels.json" "$WORLD/labels.json"
  printf '500\n' > "$WORLD/labels-status"
  run_progress >/dev/null || fail 'an unreadable label read must still publish state'
  assert_contains "$(jq -r '.coverage[]' "$file")" 'Linear labels unavailable: Linear GraphQL answered HTTP 500' 'a failed label read is named with its cause'
  assert_equals 'null' "$(jq -r '.filler' "$file")" 'unreadable labels cannot prove an idle fleet'
  pass 'progress: proposes filler only with complete idle evidence'
}

test_linear_free_text_source() {
  make_world freetext
  python3 -I - "$WORLD" <<'PY'
import json, os, sys
root = sys.argv[1]
spec = [('PC-5', 'Add export', '(kind: feature) (requested-by: Lee)'),
        ('PC-6', 'Add another export', ''),
        ('PC-7', 'Product page redesign', ''),
        ('PC-8', 'Fix production login timeout', '')]
listed = []
for ident, title, description in spec:
    doc = {'identifier':ident, 'title':title, 'priority':0,
           'state': 'In Progress' if ident == 'PC-7' else 'Todo',
           'stateType': 'started' if ident == 'PC-7' else 'unstarted', 'description':description}
    listed.append(doc)
    json.dump({'ok':True,'data':{'issue':dict(doc, parent=None, description=description)}},
              open(os.path.join(root,'linear',ident+'.json'),'w'))
json.dump({'ok':True,'data':{'issues':listed}}, open(os.path.join(root,'linear','list.json'),'w'))
PY
  printf '## Done\n\n- [x] billing-export - Billing export\n' > "$WORLD_HOME/data/backlog.md"
  local file="$WORLD_HOME/data/officers/progress/$DATE.json"
  run_progress >/dev/null || fail 'free-text Linear run failed'
  assert_equals 'PC-5' "$(jq -r '[.start_requests[].id] | join(" ")' "$file")" \
    'a free-text tagged Linear item starts and an untagged one does not'
  assert_equals 'requested-feature linear-free-text:requested-by' \
    "$(jq -r '.start_requests[0] | .authorising_class + " " + .tag_source' "$file")" 'the start names its free-text source'
  assert_contains "$(cat "$WORLD_HOME/data/officers/progress/$DATE.md")" 'source: linear-free-text:requested-by' \
    'the digest shows where the authority came from'
  assert_equals '0' "$(jq '.doing + .done + .asks_for_lee | length' "$file")" \
    'choice words alone never place moving or finished Linear or backlog work in doing, done, or asks'
  assert_equals '3' "$(jq '.unclassified' "$file")" 'untagged, moving choice, and restricted-word items are counted'
  rm "$WORLD/linear/PC-5.json"
  jq '.data.issues |= map(select(.identifier != "PC-5"))' "$WORLD/linear/list.json" > "$WORLD/list.new"
  mv "$WORLD/list.new" "$WORLD/linear/list.json"
  run_progress >/dev/null || fail 'idle free-text Linear run failed'
  assert_equals '0' "$(jq '.asks_for_lee | length' "$file")" 'moving choice work never becomes a new card'
  assert_equals 'standing-authority:filler' "$(jq -r '.filler.tag_source' "$file")" 'readable labels and complete coverage allow filler'
  printf 'kind=ship\ntitle=Bug: meta-only crash\n' > "$WORLD_HOME/state/meta-bug.meta"
  run_progress >/dev/null || fail 'meta-only run failed'
  assert_equals 'meta-bug task-meta' "$(jq -r '.doing[] | .id + " " + .tag_source' "$file")" \
    'a task known only from its meta file is not labelled as backlog'
  pass 'progress: Linear free-text authority starts work and names its source'
}

test_linear_block_and_model_boundary() {
  make_world dependency
  linear_item PC-1 'Security: fix exposure'
  printf '## Queued\n\n- [ ] exposure - Fix exposure (kind: security) (linear: PC-1)\n' > "$WORLD_HOME/data/backlog.md"
  printf '{"ok":true,"data":{"issues":[]}}\n' > "$WORLD/linear/unblocked.json"
  local file="$WORLD_HOME/data/officers/progress/$DATE.json"
  run_progress >/dev/null || fail 'blocked Linear run failed'
  assert_equals '0' "$(jq '.start_requests | length' "$file")" 'Linear dependency blocks an otherwise authorised start'
  assert_equals 'exposure' "$(jq -r '.excluded[0].id' "$file")" 'blocked Linear issue stays visible'
  printf '{"ok":true,"data":{"issues":[],"pagination":{"hasNextPage":true}}}\n' > "$WORLD/linear/list.json"
  run_progress >/dev/null || fail 'truncated read run failed'
  assert_equals 'null' "$(jq -r '.filler' "$file")" 'capped Linear reads never trigger filler'
  assert_contains "$(jq -r '.coverage[]' "$file")" 'Linear discovery' 'capped read is incomplete coverage'
  printf -- '- progress - Invalid model (role: progress; cadence: daily 07:00; repos: example/project; model: cheap; added 2026-10-26)\n' > "$WORLD_HOME/data/officers.md"
  if run_progress > "$WORLD/refusal" 2>&1; then fail 'model use must be refused'; fi
  assert_contains "$(cat "$WORLD/refusal")" 'model "cheap" is not available' 'no model path is silently enabled'
  pass 'progress: Linear dependencies and partial reads suppress unsafe starts'
}

test_state_schema_and_idempotence() {
  make_world schema
  cat > "$WORLD_HOME/data/backlog.md" <<'MD'
## Queued

- [ ] fleet-request - Add requested operator tooling (kind: fleet) (requested-by: Lee)
- [ ] feature-request - Add requested export (kind: feature) (requested-by: Lee)
- [ ] unclassified - Investigate an unclassified request
- [ ] critical - Critical crash (kind: bug) (severity: critical)
MD
  run_progress >/dev/null || fail 'schema run failed'
  local file="$WORLD_HOME/data/officers/progress/$DATE.json" first
  first=$(cat "$file")
  python3 -I - "$ROOT/docs/schemas/progress-run.schema.json" "$file" <<'PY' || fail 'state schema validation failed'
import datetime, json, sys
schema, doc = [json.load(open(p)) for p in sys.argv[1:]]
# Validate the schema's supported vocabulary without a third-party dependency.
types = {'object':dict, 'array':list, 'string':str, 'integer':int, 'null':type(None)}
def validate(value, spec):
    if '$ref' in spec:
        spec = schema['$defs'][spec['$ref'].split('/')[-1]]
    if 'type' in spec:
        ts = spec['type'] if isinstance(spec['type'],list) else [spec['type']]
        assert any(type(value) is types[t] for t in ts), (value,spec)
    if 'const' in spec: assert value == spec['const']
    if 'enum' in spec: assert value in spec['enum'], value
    if isinstance(value,dict):
        assert set(spec.get('required',[])) <= set(value), value
        props = spec.get('properties',{})
        if spec.get('additionalProperties') is False: assert set(value) <= set(props)
        for k,v in value.items(): validate(v,props[k])
    if isinstance(value,list):
        for v in value: validate(v,spec['items'])
validate(doc,schema)
datetime.date.fromisoformat(doc['date'])
assert datetime.datetime.fromisoformat(doc['generated_at'].replace('Z','+00:00')).tzinfo
assert [r['rank'] for r in doc['start_requests']] == list(range(1,len(doc['start_requests'])+1))
assert doc['start_requests'][0]['id'] == 'critical'
assert any(r['authorising_class'] == 'requested-fleet' for r in doc['start_requests'])
assert any(r['authorising_class'] == 'requested-feature' for r in doc['start_requests'])
PY
  run_progress >/dev/null || fail 'repeat run failed'
  assert_equals "$first" "$(cat "$file")" 'unchanged inputs and clock produce identical state'
  pass 'progress: versioned state schema and repeatable output'
}

test_executable_start_requests() {
  make_world executable
  cat > "$WORLD_HOME/data/backlog.md" <<'MD'
## Queued

- [ ] safe - Fix a crash $(touch injected) (kind: bug)
- [ ] legal - Revise legal text (kind: feature) (requested-by: Lee)
MD
  run_progress >/dev/null || fail 'executable request generation failed'
  local lane="$WORLD_HOME/data/officers/progress" file="$WORLD_HOME/data/officers/progress/$DATE.json" count
  assert_present "$lane/$DATE.start-requests.sh" 'firstmate receives an executable handoff'
  FM_HOME="$WORLD_HOME" bash "$lane/$DATE.start-requests.sh" > "$WORLD/executed" || fail 'start handoff failed'
  FM_HOME="$WORLD_HOME" bash "$lane/$DATE.start-requests.sh" > "$WORLD/repeated" || fail 'repeated handoff failed'
  count=$(FM_HOME="$WORLD_HOME" bash "$ROOT/bin/fm-inbox.sh" receipts --all-pending)
  assert_contains "$count" 'Fix a crash' 'the firstmate inbox receives the authorised start'
  assert_not_contains "$count" 'Revise legal text' 'Lee choices never become executable starts'
  assert_not_contains "$count" 'Captain intent' 'officer findings are never relabeled as captain speech'
  assert_contains "$(cat "$WORLD/repeated")" 'replay' 'repeated execution never duplicates an intake request'
  assert_absent "$ROOT/injected" 'titles cannot execute shell substitutions'
  assert_equals 'start' "$(jq -r '.start_requests[0].execute.action' "$file")" 'JSON exposes automatic-start action'
  pass 'progress: executable starts use the existing idempotent firstmate intake'
}

request_home() {  # <handoff file> <task id>: the FM_HOME the task's start request is addressed to.
  awk -v id="\"id\": \"$2\"" '/^FM_HOME=/ {home = $1} index($0, id) {print home}' "$1"
}

test_non_work_and_duplicates_are_dropped_and_reported() {
  make_world nonwork
  local file="$WORLD_HOME/data/officers/progress/$DATE.json" digest
  cat > "$WORLD_HOME/data/backlog.md" <<'MD'
## In flight

- [ ] flying - Repair the cache (kind: ship)

## Queued

- [ ] dup-a - Fix the importer crash (kind: bug)
- [ ] same-title - Fix the importer crash (kind: bug)
- [ ] tidy-a - Tidy the logs
- [ ] tidy-b - Tidy the logs
- [ ] tom-later - Add CSV export (kind: feature) (requested-by: Lee)
- [ ] release-ship - Ship glossary same release as PR 4593 (kind: bug)
- [ ] json - Add JSON export

## Done
MD
  python3 -I - "$WORLD/linear" <<'PYFIX'
import json, os, sys
issue = {'identifier':'PC-10','title':'export PATH=/opt/bin breaks gh auth','state':'Todo','stateType':'unstarted','priority':0}
json.dump({'ok':True,'data':{'issues':[issue]}}, open(os.path.join(sys.argv[1],'list.json'),'w'))
json.dump({'ok':True,'data':{'issue':dict(issue,parent=None,description=''),'subIssues':[]}}, open(os.path.join(sys.argv[1],'PC-10.json'),'w'))
PYFIX
  cat > "$WORLD/prs.json" <<'JSON'
[{"title":"Fix the upload crash","html_url":"https://github.com/example/project/pull/7","head":{"ref":"fm/other-name"}}]
JSON
  cat > "$WORLD/top-of-mind.json" <<'JSON'
{"rows":[
 {"id":"release","words":"same release as PR N","status":"not-started","work":[],"links":[]},
 {"id":"stamp","words":"Last updated: November 2026","status":"not-started","work":[],"links":[]},
 {"id":"shell","words":"sudo lvextend -r -L +300g ubuntu-vg/ubuntu-lv","status":"not-started","work":[],"links":[]},
 {"id":"cmd","words":"export PATH=<set> gh auth login -h github.com","status":"not-started","work":[],"links":[]},
 {"id":"cp-sed","words":"cp ~/.zshenv ~/.zshenv.bak-allowgate && sed -i \"\" 's/a/b/' ~/.zshenv","status":"not-started","work":[],"links":[]},
 {"id":"csv","words":"Add CSV export.","status":"not-started","work":[],"links":[]},
 {"id":"json-ask","words":"Add JSON export.","status":"not-started","work":[],"links":[]},
 {"id":"curl","words":"curl timeouts in importer","status":"not-started","work":[],"links":[]},
 {"id":"quoted","words":"make \"Save draft\" work offline","status":"not-started","work":[],"links":[]},
 {"id":"retries","words":"make retries > 3 configurable","status":"not-started","work":[],"links":[]},
 {"id":"redirect","words":"cat x > /tmp/y","status":"not-started","work":[],"links":[]},
 {"id":"cache","words":"Repair the cache!","status":"not-started","work":[],"links":[]},
 {"id":"dup-b","words":"Fix the importer crash!","status":"not-started","work":[],"links":[]},
 {"id":"pr-dup","words":"Fix the upload crash.","status":"not-started","work":[],"links":[]},
 {"id":"tidy","words":"Tidy the logs","status":"not-started","work":[],"links":[]},
 {"id":"real","words":"Fix the export crash","status":"not-started","work":[],"links":[]}
]}
JSON
  run_progress >/dev/null || fail 'filter run failed'
  digest=$(cat "$WORLD_HOME/data/officers/progress/$DATE.md")
  assert_equals 'PC-10 curl dup-a json quoted real release-ship retries same-title tidy-a tidy-b tom-later' "$(jq -r '[.start_requests[].id] | sort | join(" ")' "$file")" \
    'real work, including a fleet record that shares a title, a command word used as prose, a release mention in a task, and a command-like Linear title, survives the filter'
  assert_contains "$(jq -r '.top_of_mind[]' "$file")" 'csv - Add CSV export.: Unstarted work authorised by requested-feature' 'an ask restating a fleet row up to punctuation joins it, even when the ask sorts first'
  assert_contains "$(jq -r '.top_of_mind[]' "$file")" 'json-ask - Add JSON export.: Unstarted work authorised by requested-feature' 'an ask joins an unclassified backlog row that differs only by punctuation'
  assert_equals 'requested-feature' "$(jq -r '.start_requests[] | select(.id == "json") | .authorising_class' "$file")" 'the joined unclassified backlog row starts as Lee-requested work'
  assert_equals '' "$(jq -r '.excluded[] | select(.id == "csv" or .id == "json-ask" or .id == "dup-b" or .id == "cache") | .id' "$file")" 'no ask that joins existing work is dropped as a separate duplicate'
  assert_contains "$digest" 'release - same release as PR N' 'a dropped release note is listed'
  assert_equals 'Not a work item: a release note' "$(jq -r '.excluded[] | select(.id == "release") | .reason' "$file")" 'a release note is dropped with its reason'
  assert_equals 'Not a work item: a date or status stamp' "$(jq -r '.excluded[] | select(.id == "stamp") | .reason' "$file")" 'a status stamp is dropped with its reason'
  assert_equals 'Not a work item: a shell command' "$(jq -r '.excluded[] | select(.id == "shell") | .reason' "$file")" 'a pasted Top of Mind command is dropped'
  assert_equals 'Not a work item: a shell command' "$(jq -r '.excluded[] | select(.id == "cmd") | .reason' "$file")" 'a pasted assignment command is dropped'
  assert_equals 'Not a work item: a shell command' "$(jq -r '.excluded[] | select(.id == "cp-sed") | .reason' "$file")" 'a pasted command chain is dropped'
  assert_equals 'Not a work item: a shell command' "$(jq -r '.excluded[] | select(.id == "redirect") | .reason' "$file")" 'a pasted redirect to a path is dropped'
  assert_contains "$(jq -r '.top_of_mind[]' "$file")" 'dup-b - Fix the importer crash!: Unstarted work authorised by bug' 'an ask restating a start joins it instead of starting again'
  assert_equals 'Duplicate of open-PR work: https://github.com/example/project/pull/7' "$(jq -r '.excluded[] | select(.id == "pr-dup") | .reason' "$file")" 'work an open PR already covers is dropped'
  assert_contains "$(jq -r '.top_of_mind[]' "$file")" 'cache - Repair the cache!: Already in flight: flying' 'an ask for work already in flight joins it and never starts'
  assert_contains "$(jq -r '.top_of_mind[]' "$file")" 'stamp - Last updated: November 2026: Not a work item: a date or status stamp' 'the Top of Mind section reports each dropped ask'
  assert_not_contains "$(cat "$WORLD_HOME/data/officers/progress/$DATE.start-requests.sh")" 'lvextend' 'no dropped item reaches the handoff'
  pass 'progress: non-work and duplicate candidates are dropped before handoff and reported with a reason'
}

test_declined_requests_are_not_resent() {
  make_world decline
  local lane="$WORLD_HOME/data/officers/progress" file="$WORLD_HOME/data/officers/progress/$DATE.start-requests.sh" md="$WORLD_HOME/data/officers/progress/$DATE.md" id ok out
  printf '## Queued\n\n- [ ] pc-crash - Fix a crash (kind: bug) (repo: firstmate)\n- [ ] pc-leak - Fix a leak (kind: bug) (repo: firstmate)\n' > "$WORLD_HOME/data/backlog.md"
  run_progress >/dev/null || fail 'first run failed'
  FM_HOME="$WORLD_HOME" bash "$file" >/dev/null || fail 'handoff must run'
  out=$(FM_HOME="$WORLD_HOME" bash "$ROOT/bin/fm-inbox.sh" receipts --all-pending)
  id=$(jq -r '.pending[] | select(.body | contains("pc-crash")) | .id' <<<"$out")
  ok=$(jq -r '.pending[] | select(.body | contains("pc-leak")) | .id' <<<"$out")
  [ -n "$id" ] && [ -n "$ok" ] || fail 'both requests must be pending'
  run_progress >/dev/null || fail 'unanswered run failed'; out=$(cat "$md")
  assert_contains "$out" '0 declined requests not re-sent' 'an unanswered request is delivered as before'
  assert_contains "$(cat "$file")" pc-crash 'an unanswered request is re-sent'
  FM_HOME="$WORLD_HOME" bash "$ROOT/bin/fm-inbox.sh" drain --ack "$id" "$ok" >/dev/null || fail 'ack failed'
  FM_HOME="$WORLD_HOME" bash "$ROOT/bin/fm-inbox.sh" reply "$id" 'declined: not ours' >/dev/null || fail 'reply failed'
  FM_HOME="$WORLD_HOME" bash "$ROOT/bin/fm-inbox.sh" reply "$ok" 'queued, will start when a lane frees' >/dev/null || fail 'accept reply failed'
  run_progress >/dev/null || fail 'declined run failed'; out=$(cat "$md")
  assert_contains "$out" '1 declined requests not re-sent' 'the digest counts only the declined request'
  assert_not_contains "$(cat "$file")" pc-crash 'a declined request is not re-sent'
  assert_contains "$(cat "$file")" pc-leak 'an acceptance reply is not a decline, so that request is still sent'
  assert_equals "pc-leak:1" "$(jq -r '[.start_requests[] | "\(.id):\(.rank)"] | join(",")' "$lane/$DATE.json")" 'a declined request is no longer a ranked start and the rest are re-ranked'
  assert_contains "$(jq -r '.excluded[] | select(.id == "pc-crash") | .reason' "$lane/$DATE.json")" "Declined by $WORLD_HOME" 'a declined request is listed as excluded with the decline'
  assert_not_contains "$(jq -r '.asking[].question // empty' "$lane/progress-state.json")" 'Fix a crash' 'the officer page does not ask to start a declined request'
  printf '## Queued\n\n- [ ] pc-crash - Fix a crash (kind: bug) (repo: firstmate) (pr: https://example.test/pull/9)\n' > "$WORLD_HOME/data/backlog.md"
  run_progress >/dev/null || fail 'changed-evidence run failed'
  assert_contains "$(cat "$file")" pc-crash 'changed evidence makes the request deliverable again'
  printf '## Queued\n\n- [ ] pc-crash - Fix a crash (kind: bug) (repo: firstmate)\n' > "$WORLD_HOME/data/backlog.md"
  NOW=$((NOW + 400 * 86400)) run_progress >/dev/null || fail 'expiry run failed'; out=$(cat "$md")
  assert_contains "$out" '0 declined requests not re-sent' 'a decline older than 14 days no longer skips'
  assert_contains "$(cat "$file")" pc-crash 'an expired decline is re-sent'
  pass 'progress: declined requests are skipped until evidence changes or 14 days pass'
}

test_declined_filler_is_not_resent() {
  make_world declinefiller
  local lane="$WORLD_HOME/data/officers/progress" file="$WORLD_HOME/data/officers/progress/$DATE.start-requests.sh" id kind
  printf '## Queued\n\n## Done\n' > "$WORLD_HOME/data/backlog.md"
  run_progress >/dev/null || fail 'filler run failed'
  kind=$(jq -r '.filler.kind' "$lane/$DATE.json")
  [ -n "$kind" ] && [ "$kind" != null ] || fail 'an empty backlog must propose a filler'
  FM_HOME="$WORLD_HOME" bash "$file" >/dev/null || fail 'handoff must run'
  id=$(FM_HOME="$WORLD_HOME" bash "$ROOT/bin/fm-inbox.sh" receipts --all-pending | jq -r '.pending[0].id')
  [ -n "$id" ] && [ "$id" != null ] || fail 'the filler request must be pending'
  FM_HOME="$WORLD_HOME" bash "$ROOT/bin/fm-inbox.sh" drain --ack "$id" >/dev/null || fail 'ack failed'
  FM_HOME="$WORLD_HOME" bash "$ROOT/bin/fm-inbox.sh" reply "$id" 'declined: no capacity for discovery' >/dev/null || fail 'reply failed'
  run_progress >/dev/null || fail 'declined filler run failed'
  assert_equals "null 1" "$(jq -r '"\(.filler) \(.declined)"' "$lane/$DATE.json")" 'a declined filler is dropped and counted'
  assert_not_contains "$(cat "$file")" "$kind" 'a declined filler is not re-sent'
  assert_not_contains "$(jq -r '.asking[].question // empty' "$lane/progress-state.json")" "Start an extra $kind" 'the officer page does not ask for a declined filler'
  pass 'progress: a declined filler is not re-sent'
}

read_declines() {  # <home-source>: the declined_items JSON for a start-home
  PROGRESS_WORLD="$WORLD" PATH="$FAKEBIN:$PATH" python3 -I - "$ROOT/bin/fm-officer-progress.py" "$1" "$NOW" <<'PYREAD'
import importlib.util, json, sys
spec = importlib.util.spec_from_file_location("progress", sys.argv[1])
mod = importlib.util.module_from_spec(spec); spec.loader.exec_module(mod)
print(json.dumps(mod.declined_items(sys.argv[2], int(sys.argv[3])), sort_keys=True))
PYREAD
}

request_ids() { grep -o 'progress-[0-9a-f-]*' "$1" | sort -u | tr '\n' ' '; }

test_request_ids_are_stable_across_days() {
  make_world reqid
  local lane="$WORLD_HOME/data/officers/progress" first second third
  printf '## Queued\n\n- [ ] pc-crash - Fix a crash (kind: bug) (repo: firstmate)\n' > "$WORLD_HOME/data/backlog.md"
  run_progress >/dev/null || fail 'first run failed'
  first=$(request_ids "$lane/$DATE.start-requests.sh")
  [ -n "$first" ] || fail 'the handoff carries a request id'
  DATE=2026-10-26 run_progress >/dev/null || fail 'next-day run failed'
  second=$(request_ids "$lane/2026-10-26.start-requests.sh")
  assert_equals "$first" "$second" 'the same item with the same evidence keeps one request id on the next day, so the inbox deduplicates it'
  printf '## Queued\n\n- [ ] pc-crash - Fix a crash (kind: bug) (repo: firstmate) (pr: https://example.test/pull/9)\n' > "$WORLD_HOME/data/backlog.md"
  DATE=2026-10-27 run_progress >/dev/null || fail 'changed-evidence run failed'
  third=$(request_ids "$lane/2026-10-27.start-requests.sh")
  [ -n "$third" ] && [ "$third" != "$first" ] || fail "changed evidence must mint a new request id ($first -> $third)"
  pass 'progress: a start request keeps its id across days until its evidence changes'
}

test_every_unexpired_decline_of_an_item_counts() {
  local order name lane file md id out inbox
  for order in later earlier; do
    make_world "multidecline$order"
    lane="$WORLD_HOME/data/officers/progress"; file="$lane/$DATE.start-requests.sh"; md="$lane/$DATE.md"; inbox="$WORLD_HOME/state/inbox"
    printf '## Queued\n\n- [ ] pc-crash - Fix a crash (kind: bug) (repo: firstmate)\n' > "$WORLD_HOME/data/backlog.md"
    run_progress >/dev/null || fail 'first run failed'
    FM_HOME="$WORLD_HOME" bash "$file" >/dev/null || fail 'handoff must run'
    id=$(FM_HOME="$WORLD_HOME" bash "$ROOT/bin/fm-inbox.sh" receipts --all-pending | jq -r '.pending[0].id')
    [ -n "$id" ] && [ "$id" != null ] || fail 'the request must be pending'
    FM_HOME="$WORLD_HOME" bash "$ROOT/bin/fm-inbox.sh" drain --ack "$id" >/dev/null || fail 'ack failed'
    FM_HOME="$WORLD_HOME" bash "$ROOT/bin/fm-inbox.sh" reply "$id" 'declined: not ours' >/dev/null || fail 'reply failed'
    # Another officer's declined note for the same item carries evidence of another shape; it sorts after or before the progress note.
    if [ "$order" = later ]; then name="zz-other"; else name="00-other"; fi
    printf 'body\nnot a quotation from Lee:\n%s' '{"id":"pc-crash","evidence":["another officer saw this"],"linear_ids":[],"link":""}' > "$inbox/handled/$name.note"
    printf 'at=%s\n--\ndeclined: triaged elsewhere\n' "$(date -u -d "@$NOW" +%Y-%m-%dT%H:%M:%SZ)" > "$inbox/.replies/$name"
    run_progress >/dev/null || fail 'second run failed'; out=$(cat "$md")
    assert_contains "$out" '1 declined requests not re-sent' "a progress decline still counts when another decline of the item sorts $order"
    assert_not_contains "$(cat "$file")" pc-crash "the declined request is not re-sent when another decline sorts $order"
    printf '## Queued\n\n- [ ] pc-crash - Fix a crash (kind: bug) (repo: firstmate) (pr: https://example.test/pull/9)\n' > "$WORLD_HOME/data/backlog.md"
    run_progress >/dev/null || fail 'changed-evidence run failed'
    assert_contains "$(cat "$file")" pc-crash "changed evidence matching neither decline is sent again ($order)"
    printf '## Queued\n\n- [ ] pc-crash - Fix a crash (kind: bug) (repo: firstmate)\n' > "$WORLD_HOME/data/backlog.md"
    NOW=$((NOW + 400 * 86400)) run_progress >/dev/null || fail 'expiry run failed'
    assert_contains "$(cat "$file")" pc-crash "both declines lapse after 14 days ($order)"
  done
  pass 'progress: every unexpired decline of an item counts, whatever order the notes sort in'
}

decline_fixture() {  # <home> <item> <reply epoch or -> <reply text> <outcome line or ->: one handled note, its request and its records
  local home=$1 item=$2 rat=$3 rtext=$4 outline=$5 inbox="$1/state/inbox"
  mkdir -p "$inbox/handled" "$inbox/.replies" "$inbox/.requests" "$inbox/.outcomes"
  printf 'body\nnot a quotation from Lee:\n%s' "{\"id\":\"$item\",\"evidence\":[\"e\"],\"linear_ids\":[],\"link\":\"\"}" > "$inbox/handled/n-$item.note"
  printf 'n-%s\n' "$item" > "$inbox/.requests/rid-$item"
  [ "$rat" = - ] || printf 'at=%s\n--\n%s\n' "$(date -u -d "@$rat" +%Y-%m-%dT%H:%M:%SZ)" "$rtext" > "$inbox/.replies/n-$item"
  [ "$outline" = - ] || printf '%s\n' "$outline" > "$inbox/.outcomes/rid-$item"
}

outcome_line() {  # <epoch> <state and detail>
  printf 'at=%s %s' "$(date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ)" "$2"
}

test_outcome_declines_count_when_the_reply_does_not_show_them() {
  make_world outcomedecline
  local home="$WORLD/outcome-home" out day=86400
  officer_home "$home"
  # A decline that lapsed on its reply and was renewed by an outcome, and an outcome decline after a reply that was no decline.
  decline_fixture "$home" renewed "$((NOW - 20 * day))" 'declined: not ours' "$(outcome_line "$((NOW - 20 * day))" 'declined not ours')
$(outcome_line "$NOW" 'declined still not ours')"
  decline_fixture "$home" afterreply "$((NOW - 5 * day))" 'accepted, will start' "$(outcome_line "$((NOW - 60))" 'declined no capacity')"
  # A newer started or deferred outcome means the item is not declined, whatever the reply says.
  decline_fixture "$home" restarted "$((NOW - 100))" 'declined: not ours' "$(outcome_line "$((NOW - 50))" 'started task-1')"
  decline_fixture "$home" deferred "$((NOW - 100))" 'declined: not ours' "$(outcome_line "$((NOW - 50))" 'deferred PR drain on')"
  # A reply written after the outcome is the newest record.
  decline_fixture "$home" lateredecline "$((NOW - 50))" 'declined: not ours again' "$(outcome_line "$((NOW - 100))" 'started task-2')"
  # A malformed or unreadable outcomes record falls back to the reply.
  decline_fixture "$home" malformed "$((NOW - 100))" 'declined: not ours' 'garbage with no time or state'
  decline_fixture "$home" unreadable "$((NOW - 100))" 'declined: not ours' -
  mkdir "$home/state/inbox/.outcomes/rid-unreadable"
  decline_fixture "$home" badreply "$((NOW - 100))" 'accepted' 'garbage with no time or state'
  # A note with no outcome keeps the reply rule.
  decline_fixture "$home" plain "$((NOW - 100))" 'declined: not ours' -
  out=$(read_declines "$home") || fail 'the decline read must not raise'
  assert_equals 'afterreply lateredecline malformed plain renewed unreadable' "$(printf '%s' "$out" | jq -r 'keys | join(" ")')" 'only items whose newest record is a decline count'
  assert_equals "$(date -u -d "@$NOW" +%F)" "$(printf '%s' "$out" | jq -r '.renewed[0][1]')" 'a renewed decline counts from the outcome, not from the lapsed reply'
  # The 14 days run from the newest decline: the reply is 20 days old and the outcome 10.
  decline_fixture "$home" lapse "$((NOW - 20 * day))" 'declined: not ours' "$(outcome_line "$((NOW - 10 * day))" 'declined not ours')"
  assert_contains "$(read_declines "$home")" '"lapse"' 'a decline renewed 10 days ago still counts'
  out=$(NOW=$((NOW + 5 * day)) read_declines "$home")
  assert_not_contains "$out" '"lapse"' 'the decline lapses 14 days after the outcome, not the reply'
  pass 'progress: the newest of a note reply and its outcome decides whether the request is declined'
}

test_repeating_the_same_decline_on_a_later_day_renews_it() {
  make_world redecline
  local home="$WORLD/redecline-home" day=86400 item log later
  officer_home "$home"
  touch "$home/.fm-office"
  later=$((NOW + 16 * day))
  log="$home/state/inbox/.outcomes/rid-again"
  outcome_at() { FM_OFFICE_NOW=$1 FM_HOME="$home" bash "$ROOT/bin/fm-office.sh" outcome "${@:2}" >/dev/null || fail "outcome ${*:2} must record"; }
  for item in again begun waiting; do
    decline_fixture "$home" "$item" "$NOW" 'declined: not ours' -
  done
  outcome_at "$NOW" rid-again declined not ours
  outcome_at "$((NOW + 3600))" rid-again declined not ours
  assert_equals 1 "$(wc -l < "$log" | tr -d ' ')" 'a repeat of the decline on the same day adds no line'
  assert_not_contains "$(NOW=$later read_declines "$home")" '"again"' 'the first decline has lapsed 16 days later'
  outcome_at "$later" rid-again declined not ours
  assert_equals 2 "$(wc -l < "$log" | tr -d ' ')" 'the same decline on a later day adds a line'
  assert_equals "$(date -u -d "@$later" +%F)" "$(NOW=$later read_declines "$home" | jq -r '.again[0][1]')" 'the same decline on a later day counts from that day'
  outcome_at "$((later + 3600))" rid-again declined not ours
  assert_equals 2 "$(wc -l < "$log" | tr -d ' ')" 'a same-day repeat of the renewed decline adds no line'
  outcome_at "$NOW" rid-begun started task-1
  outcome_at "$later" rid-begun started task-1
  outcome_at "$NOW" rid-waiting deferred PR drain on
  outcome_at "$later" rid-waiting deferred PR drain on
  assert_equals '1 1' "$(for item in begun waiting; do wc -l < "$home/state/inbox/.outcomes/rid-$item"; done | xargs)" 'a repeated started or deferred outcome adds no line on any day'
  pass 'progress: repeating a decline with the same reason on a later day renews it, and a same-day repeat adds nothing'
}

test_remote_decline_is_read_over_ssh() {
  make_world remotedecline
  local remote="$WORLD/remote-home" out
  officer_home "$remote"
  mkdir -p "$remote/state/inbox/handled" "$remote/state/inbox/.replies"
  printf 'body\nnot a quotation from Lee:\n%s' '{"id":"pc-crash","evidence":["e"],"linear_ids":[],"link":""}' > "$remote/state/inbox/handled/n1.note"
  printf 'at=%s\n--\ndeclined: not ours\n' "$(date -u -d "@$NOW" +%Y-%m-%dT%H:%M:%SZ)" > "$remote/state/inbox/.replies/n1"
  cat > "$FAKEBIN/ssh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$PROGRESS_WORLD/calls"
for arg in "$@"; do remote=$arg; done
case "$remote" in
  'python3 -I - declines --home '*) exec bash -c "$remote" ;;
  *) exit 99 ;;
esac
SH
  chmod +x "$FAKEBIN/ssh"
  out=$(read_declines "fixture:$remote") || fail 'a remote decline read must not raise'
  assert_contains "$out" '"pc-crash"' 'a decline recorded in a remote start-home is read over ssh'
  assert_contains "$(cat "$WORLD/calls")" 'declines --home' 'the remote read goes through the declines scan'
  printf '#!/usr/bin/env bash\nexit 255\n' > "$FAKEBIN/ssh"
  out=$(read_declines "unreachable:$remote") || fail 'an unreadable remote must not raise'
  assert_equals '{}' "$out" 'an unreachable remote start-home is never skipped'
  pass 'progress: a remote start-home decline is read over ssh, and an unreadable one skips nothing'
}

test_start_home_decline_is_not_resent() {
  make_world startdecline
  local nav="$WORLD/navigator" lane="$WORLD_HOME/data/officers/progress" id
  officer_home "$nav"
  printf '## In flight\n\n## Queued\n\n## Done\n' > "$nav/data/backlog.md"
  printf 'navigator\n' > "$nav/.fm-office"
  printf 'schema=fm-secondmate-parent.v1\nroute=local\nparent_home=%s\n' "$WORLD_HOME" > "$nav/.fm-secondmate-parent"
  printf -- '- navigator - nav (home: %s; scope: office; projects: PropertyCompass2; added 2026-11-04)\n' "$nav" > "$WORLD_HOME/data/secondmates.md"
  printf -- '- navigator - nav (role: navigator; dispatch: PropertyCompass2; sources: tick,lane:progress; added 2026-11-04)\n' > "$WORLD_HOME/data/offices.md"
  FM_HOME="$nav" "$ROOT/bin/fm-office.sh" register-sources >/dev/null || fail 'register-sources must succeed in the navigator home'
  printf '## Queued\n\n- [ ] pc-crash - Fix a PropertyCompass crash (kind: bug) (repo: PropertyCompass2)\n' > "$WORLD_HOME/data/backlog.md"
  sed -i 's/model: none;/start-home: navigator; model: none;/' "$WORLD_HOME/data/officers.md"
  run_progress >/dev/null || fail 'a run with start-home must succeed'
  FM_OFFICE_NOW=$NOW FM_HOME="$nav" bash "$ROOT/bin/fm-office.sh" check lane:progress >/dev/null
  id=$(FM_HOME="$nav" bash "$ROOT/bin/fm-inbox.sh" receipts --all-pending | jq -r '.pending[0].id')
  [ -n "$id" ] && [ "$id" != null ] || fail "the navigator's request must be pending"
  FM_HOME="$nav" bash "$ROOT/bin/fm-inbox.sh" drain --ack "$id" >/dev/null || fail 'ack failed'
  FM_HOME="$nav" bash "$ROOT/bin/fm-inbox.sh" reply "$id" 'declined: already triaged' >/dev/null || fail 'reply failed'
  run_progress >/dev/null || fail 'declined start-home run failed'
  assert_equals "0" "$(jq '[.start_requests[] | select(.id == "pc-crash")] | length' "$lane/$DATE.json")" "the office's declined request is not a start request"
  assert_contains "$(jq -r '.excluded[] | select(.id == "pc-crash") | .reason' "$lane/$DATE.json")" "Declined by $nav" "the office's decline is recorded"
  assert_equals "1" "$(jq '.declined' "$lane/$DATE.json")" 'the run counts the office decline'
  pass "progress: a start-home office's decline stops the re-send to that office"
}

# start_home_world <name>: a progress world whose PropertyCompass2 start requests go to the navigator office,
# with one such request (pc-crash) delivered into that office's inbox. Sets nav, lane and rid.
start_home_world() {
  make_world "$1"
  nav="$WORLD/navigator" lane="$WORLD_HOME/data/officers/progress"
  officer_home "$nav"
  printf '## In flight\n\n## Queued\n\n## Done\n' > "$nav/data/backlog.md"
  printf 'navigator\n' > "$nav/.fm-office"
  printf 'schema=fm-secondmate-parent.v1\nroute=local\nparent_home=%s\n' "$WORLD_HOME" > "$nav/.fm-secondmate-parent"
  printf -- '- navigator - nav (home: %s; scope: office; projects: PropertyCompass2; added 2026-11-04)\n' "$nav" > "$WORLD_HOME/data/secondmates.md"
  printf -- '- navigator - nav (role: navigator; dispatch: PropertyCompass2; sources: tick,lane:progress; added 2026-11-04)\n' > "$WORLD_HOME/data/offices.md"
  FM_HOME="$nav" "$ROOT/bin/fm-office.sh" register-sources >/dev/null || fail 'register-sources must succeed in the navigator home'
  printf '## Queued\n\n- [ ] pc-crash - Fix a PropertyCompass crash (kind: bug) (repo: PropertyCompass2)\n' > "$WORLD_HOME/data/backlog.md"
  sed -i 's/model: none;/start-home: navigator; model: none;/' "$WORLD_HOME/data/officers.md"
  run_progress >/dev/null || fail 'a run with start-home must succeed'
  FM_OFFICE_NOW=$NOW FM_HOME="$nav" bash "$ROOT/bin/fm-office.sh" check lane:progress >/dev/null
  rid=$(basename "$(compgen -G "$nav/state/inbox/.requests/progress-*" | head -n 1)")
  [ -n "$rid" ] || fail "the navigator's request must be delivered"
}

# note_delivered_at <office home> <request id> <epoch>: sets the note's at= line, so a test places delivery against NOW.
note_delivered_at() {
  local note path
  note=$(head -n 1 "$1/state/inbox/.requests/$2")
  path="$1/state/inbox/$note.note"; [ -f "$path" ] || path="$1/state/inbox/handled/$note.note"
  sed -i "s/^at=.*/at=$(date -u -d "@$3" +%Y-%m-%dT%H:%M:%SZ)/" "$path"
}

test_unanswered_start_request_is_reported_until_an_outcome_is_recorded() {
  local nav lane rid
  start_home_world unanswered
  note_delivered_at "$nav" "$rid" $((NOW - 1 * 3600))
  run_progress >/dev/null || fail 'a run inside the grace period must succeed'
  assert_equals "0" "$(jq '.unanswered' "$lane/$DATE.json")" 'a request delivered an hour ago is not yet unanswered'
  note_delivered_at "$nav" "$rid" $((NOW - 7 * 3600))
  run_progress >/dev/null || fail 'a run past the grace period must succeed'
  assert_equals "1" "$(jq '.unanswered' "$lane/$DATE.json")" 'a request delivered 7 hours ago with no outcome is unanswered'
  assert_equals "1" "$(jq '[.start_requests[] | select(.id == "pc-crash")] | length' "$lane/$DATE.json")" 'an unanswered request stays a ranked start request: it is re-raised, not dropped'
  assert_contains "$(jq -r '.start_requests[] | select(.id == "pc-crash") | .unanswered' "$lane/$DATE.json")" 'no outcome' 'the row says why it is flagged'
  assert_contains "$(cat "$lane/$DATE.md")" '1 start request(s) delivered with no outcome' 'the markdown digest reports it'
  assert_contains "$(cat "$lane/$DATE.md")" "$rid" 'and names the request id'
  FM_HOME="$nav" bash "$ROOT/bin/fm-office.sh" outcome "$rid" deferred 'PR drain on' >/dev/null || fail 'recording an outcome must succeed'
  run_progress >/dev/null || fail 'a run after the outcome must succeed'
  assert_equals "0" "$(jq '.unanswered' "$lane/$DATE.json")" 'a deferred outcome answers the request'
  assert_equals "null" "$(jq '.start_requests[] | select(.id == "pc-crash") | .unanswered // null' "$lane/$DATE.json")" 'the row is no longer flagged'
  pass 'progress: a delivered start request with no outcome is reported unanswered until the office records one'
}

test_unanswered_ignores_requests_it_cannot_read_and_this_homes_own() {
  local nav lane rid
  start_home_world unansweredunknown
  note_delivered_at "$nav" "$rid" $((NOW - 7 * 3600))
  rm "$nav/state/inbox/.requests/$rid"
  run_progress >/dev/null || fail 'a run with no delivery record must succeed'
  assert_equals "0" "$(jq '.unanswered' "$lane/$DATE.json")" 'a request with no delivery record is not claimed unanswered'
  printf '## Queued\n\n- [ ] fleet-fix - Fix a fleet crash (kind: bug) (repo: firstmate)\n' >> "$WORLD_HOME/data/backlog.md"
  run_progress >/dev/null || fail 'a run with a request for this home must succeed'
  FM_HOME="$WORLD_HOME" bash "$lane/$DATE.start-requests.sh" >/dev/null || fail 'the handoff must run'
  NOW=$((NOW + 30 * 3600)) run_progress >/dev/null || fail 'a later run must succeed'
  assert_equals "0" "$(jq '.unanswered' "$lane/$DATE.json")" "a request addressed to the main home is not an office's to answer"
  pass 'progress: unanswered covers only requests an office home was delivered and can answer'
}

read_outcomes() {  # <home-source> <request ids, comma separated>: the request_outcomes JSON for a start-home
  PROGRESS_WORLD="$WORLD" PATH="$FAKEBIN:$PATH" python3 -I - "$ROOT/bin/fm-officer-progress.py" "$1" "$2" <<'PYREAD'
import importlib.util, json, sys
spec = importlib.util.spec_from_file_location("progress", sys.argv[1])
mod = importlib.util.module_from_spec(spec); spec.loader.exec_module(mod)
print(json.dumps(mod.request_outcomes(sys.argv[2], sys.argv[3].split(",")), sort_keys=True))
PYREAD
}

test_remote_outcomes_are_read_over_ssh_and_an_unreadable_home_claims_nothing() {
  make_world remoteoutcome
  local remote="$WORLD/remote-home" out
  officer_home "$remote"
  mkdir -p "$remote/state/inbox/.requests" "$remote/state/inbox/.outcomes" "$remote/state/inbox/handled"
  printf 'n1\n' > "$remote/state/inbox/.requests/progress-aaaaaaaaaaaaaaaa"
  printf 'n2\n' > "$remote/state/inbox/.requests/progress-bbbbbbbbbbbbbbbb"
  printf 'id=n1\nat=2026-10-26T01:00:00Z\n--\nbody\n' > "$remote/state/inbox/handled/n1.note"
  printf 'id=n2\nat=2026-10-26T01:00:00Z\n--\nbody\n' > "$remote/state/inbox/n2.note"
  printf 'at=2026-10-26T02:00:00Z deferred capacity\nat=2026-10-26T03:00:00Z started q-pc-9\n' > "$remote/state/inbox/.outcomes/progress-aaaaaaaaaaaaaaaa"
  cat > "$FAKEBIN/ssh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$PROGRESS_WORLD/calls"
for arg in "$@"; do remote=$arg; done
case "$remote" in
  'python3 -I - outcomes --home '*) exec bash -c "$remote" ;;
  *) exit 99 ;;
esac
SH
  chmod +x "$FAKEBIN/ssh"
  out=$(read_outcomes "fixture:$remote" progress-aaaaaaaaaaaaaaaa,progress-bbbbbbbbbbbbbbbb,progress-cccccccccccccccc) || fail 'a remote outcome read must not raise'
  assert_equals 'started q-pc-9' "$(jq -r '."progress-aaaaaaaaaaaaaaaa".outcome' <<<"$out")" 'the latest outcome of a delivered request is read over ssh'
  assert_equals '' "$(jq -r '."progress-bbbbbbbbbbbbbbbb".outcome' <<<"$out")" 'a pending note with no outcome reads as unanswered'
  assert_equals 'null' "$(jq -c '."progress-cccccccccccccccc"' <<<"$out")" 'a request the home was never delivered is absent'
  assert_contains "$(cat "$WORLD/calls")" 'outcomes --home' 'the remote read goes through the outcomes scan'
  printf '#!/usr/bin/env bash\nexit 255\n' > "$FAKEBIN/ssh"
  out=$(read_outcomes "unreachable:$remote" progress-bbbbbbbbbbbbbbbb) || fail 'an unreadable remote must not raise'
  assert_equals '{}' "$out" 'an unreachable start-home claims nothing, so no request is flagged unanswered'
  pass 'progress: a remote start-home outcome is read over ssh, and an unreadable one flags nothing'
}

test_legacy_declined_reply_counts_as_an_outcome() {
  local nav lane rid note
  start_home_world legacydecline
  note_delivered_at "$nav" "$rid" $((NOW - 7 * 3600))
  note=$(head -n 1 "$nav/state/inbox/.requests/$rid")
  FM_HOME="$nav" bash "$ROOT/bin/fm-inbox.sh" drain --ack "$note" >/dev/null || fail 'ack failed'
  FM_HOME="$nav" bash "$ROOT/bin/fm-inbox.sh" reply "$note" 'declined: not ours' >/dev/null || fail 'reply failed'
  run_progress >/dev/null || fail 'a run after a bare decline reply must succeed'
  assert_equals "0" "$(jq '.unanswered' "$lane/$DATE.json")" 'a declined: reply recorded with fm-inbox.sh reply is an outcome'
  pass 'progress: a declined: reply recorded before the outcome command existed is not reported unanswered'
}

test_start_home_routes_requests_by_project() {
  make_world starthome
  local nav="$WORLD/navigator" lane="$WORLD_HOME/data/officers/progress" file="$WORLD_HOME/data/officers/progress/$DATE.start-requests.sh"
  officer_home "$nav"
  printf '## In flight\n\n## Queued\n\n## Done\n' > "$nav/data/backlog.md"
  printf 'navigator\n' > "$nav/.fm-office"
  printf 'schema=fm-secondmate-parent.v1\nroute=local\nparent_home=%s\n' "$WORLD_HOME" > "$nav/.fm-secondmate-parent"
  printf -- '- navigator - nav (home: %s; scope: office; projects: PropertyCompass2; added 2026-11-04)\n' "$nav" > "$WORLD_HOME/data/secondmates.md"
  printf -- '- navigator - nav (role: navigator; dispatch: PropertyCompass2; sources: tick,lane:progress; added 2026-11-04)\n' > "$WORLD_HOME/data/offices.md"
  FM_HOME="$nav" "$ROOT/bin/fm-office.sh" register-sources >/dev/null || fail 'register-sources must succeed in the navigator home'
  cat > "$WORLD_HOME/data/backlog.md" <<'MD'
## Queued

- [ ] pc-crash - Fix a PropertyCompass crash (kind: bug) (repo: PropertyCompass2)
- [ ] fm-crash - Fix a firstmate crash (kind: bug) (repo: firstmate)
MD
  run_progress >/dev/null || fail 'a run without start-home must succeed'
  assert_equals "FM_HOME=$WORLD_HOME FM_HOME=$WORLD_HOME" "$(request_home "$file" pc-crash) $(request_home "$file" fm-crash)" 'without start-home every request goes to this home'
  sed -i 's/model: none;/start-home: navigator; model: none;/' "$WORLD_HOME/data/officers.md"
  run_progress >/dev/null || fail 'a run with start-home must succeed'
  assert_equals "" "$(request_home "$file" pc-crash)" "the office's request is not in this home's shell handoff"
  assert_equals "FM_HOME=$WORLD_HOME" "$(request_home "$file" fm-crash)" 'a project no office dispatches stays with this home'
  assert_equals "$nav" "$(jq -r '.start_requests[] | select(.id == "pc-crash") | .execute.env.FM_HOME' "$lane/$DATE.json")" 'the digest addresses the PropertyCompass2 request to the navigator'
  assert_contains "$(FM_OFFICE_NOW=$NOW FM_HOME="$nav" bash "$ROOT/bin/fm-office.sh" check lane:progress)" "1 start request(s) delivered to this office's inbox" "the navigator's own lane check delivers its request"
  FM_HOME="$WORLD_HOME" bash "$file" >/dev/null || fail "this home's handoff must run"
  assert_contains "$(FM_HOME="$nav" bash "$ROOT/bin/fm-inbox.sh" receipts --all-pending)" 'Fix a PropertyCompass crash' "the navigator's inbox receives its start"
  assert_not_contains "$(FM_HOME="$nav" bash "$ROOT/bin/fm-inbox.sh" receipts --all-pending)" 'Fix a firstmate crash' "the navigator never receives this home's start"
  assert_contains "$(FM_HOME="$WORLD_HOME" bash "$ROOT/bin/fm-inbox.sh" receipts --all-pending)" 'Fix a firstmate crash' "this home's handoff still delivers its own start"
  assert_not_contains "$(FM_HOME="$WORLD_HOME" bash "$ROOT/bin/fm-inbox.sh" receipts --all-pending)" 'Fix a PropertyCompass crash' "this home never receives the navigator's start"
  printf -- '- navigator - nav (role: navigator; dispatch: PropertyCompass2; sources: tick; added 2026-11-04)\n' > "$WORLD_HOME/data/offices.md"
  run_progress >/dev/null || fail 'a run whose start-home office stopped reading the lane must succeed'
  assert_equals "FM_HOME=$WORLD_HOME" "$(request_home "$file" pc-crash)" 'an office that no longer reads lane:progress gets no requests, so they stay with this home'
  pass 'progress: start-home sends each request to the office that dispatches its project'
}

test_start_home_routes_project_less_asks_by_scope() {
  make_world scope
  cat > "$WORLD/local-jev.py" <<'PY'
import os, sys
text = sys.stdin.read()
open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "jev-env"), "a").write(os.environ.get("LOCAL_JEV_RECEIPTS", "unset") + "\n")
open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "jev-calls"), "a").write(sys.argv[1] + " [" + sys.argv[2] + "]: " + text + "\n")
options = [a.split("=", 1)[0] for a in sys.argv if "=" in a and not a.startswith("-")]
if "DOWN" in text:
    sys.exit(3)
if "GARBAGE" in text:
    print("not json")
    sys.exit(0)
if sys.argv[1] == "noul":
    question = sys.argv[2]
    if "agent fleet" in question:
        value = 0.05 if "tea" in text or "holiday" in text else (0.25 if "LOWSCOPE" in text else 0.6)
    elif "pricing, legal text" in question:
        value = 0.93 if "price" in text else 0.02
    else:
        value = 0.91 if "LEEASK" in text else 0.1
    print('{"type":"noul","noul":%s}' % value)
    sys.exit(0)
if "main" in options:
    sys.exit(4)
label, confidence = "quartermaster", 0.3
for mark, wanted, conf in (("HIGHNAV", "navigator", 0.91), ("HIGHQM", "quartermaster", 0.88),
                           ("LOWQM", "quartermaster", 0.55), ("holiday", "quartermaster", 0.8),
                           ("tea", "navigator", 0.76), ("price", "navigator", 0.9)):
    if mark in text and wanted in options:
        label, confidence = wanted, conf
print('{"type":"choice","choice":"%s","confidence":%s}' % (label, confidence))
PY
  : > "$WORLD/jev-calls"
  local suite_receipts=$FM_JEV_RECEIPTS_DIR
  export FM_JEV_RECEIPTS_DIR="$WORLD/receipts"
  local lane="$WORLD_HOME/data/officers/progress" file="$WORLD_HOME/data/officers/progress/$DATE.json" office dir
  : > "$WORLD_HOME/data/secondmates.md"
  : > "$WORLD_HOME/data/offices.md"
  for office in navigator:PropertyCompass2 quartermaster:firstmate,skills,fleet-app; do
    dir="$WORLD/${office%%:*}"
    officer_home "$dir"
    printf '## In flight\n\n## Queued\n\n## Done\n' > "$dir/data/backlog.md"
    printf '%s\n' "${office%%:*}" > "$dir/.fm-office"
    printf 'schema=fm-secondmate-parent.v1\nroute=local\nparent_home=%s\n' "$WORLD_HOME" > "$dir/.fm-secondmate-parent"
    printf -- '- %s - office (home: %s; scope: office; projects: %s; added 2026-11-04)\n' "${office%%:*}" "$dir" "${office#*:}" >> "$WORLD_HOME/data/secondmates.md"
    printf -- '- %s - Works the %s mandate (role: %s; dispatch: %s; sources: tick,lane:progress; added 2026-11-04)\n' "${office%%:*}" "${office%%:*}" "${office%%:*}" "${office#*:}" >> "$WORLD_HOME/data/offices.md"
    FM_HOME="$dir" "$ROOT/bin/fm-office.sh" register-sources >/dev/null || fail "register-sources must succeed in the ${office%%:*} home"
  done
  sed -i 's/team: PC;/team: PC,FLEET;/; s/model: none;/start-home: navigator,quartermaster; model: none;/' "$WORLD_HOME/data/officers.md"
  printf '## Queued\n\n- [ ] linked - Repair the linked report (kind: bug) (linear: PC-90)\n- [ ] fleet-linked - Repair the digest (kind: bug) (linear: FLEET-7)\n' > "$WORLD_HOME/data/backlog.md"
  linear_item PC-3504 'Fleet rules'
  cp "$WORLD/linear/list.json" "$WORLD/fleet-rules.json"
  linear_item PC-91 'Search revamp ranking'
  jq '.data.issues[0].project = "Search revamp"' "$WORLD/linear/list.json" > "$WORLD/linear-project.json"
  jq '.data.issue.project = "Search revamp"' "$WORLD/linear/PC-91.json" > "$WORLD/linear-project-issue.json"
  mv "$WORLD/linear-project-issue.json" "$WORLD/linear/PC-91.json"
  linear_items 'PC-90=Bug: linked report' 'FLEET-7=Bug: digest drops a line'
  jq -s '.[0].data.issues += .[1].data.issues + .[2].data.issues | .[0]' "$WORLD/linear/list.json" "$WORLD/fleet-rules.json" "$WORLD/linear-project.json" > "$WORLD/list.json.new"
  mv "$WORLD/list.json.new" "$WORLD/linear/list.json"
  cat > "$WORLD/top-of-mind.json" <<'JSON'
{"rows":[
 {"id":"rules","words":"Finish the fleet rules PC-3504 in the skills repo","status":"not-started","work":[],"links":[]},
 {"id":"ranked","words":"Get PC-91 done","status":"not-started","work":[],"links":[]},
 {"id":"pc-link","words":"Tidy the listings page","status":"not-started","work":[],"links":[{"url":"https://github.com/lstutzman/PropertyCompass2/pull/5"}]},
 {"id":"skills-link","words":"Tidy the guides","status":"not-started","work":[],"links":[{"url":"https://github.com/lstutzman/skills/issues/3"}]},
 {"id":"app-link","words":"Tidy the dashboard","status":"not-started","work":[],"links":[{"url":"https://github.com/lstutzman/fleet-app"}]},
 {"id":"fm-text","words":"The firstmate wake queue needs a tidy","status":"not-started","work":[],"links":[]},
 {"id":"pc-text","words":"Property Compass needs faster search","status":"not-started","work":[],"links":[]},
 {"id":"link-first","words":"Tidy the pile and Property Compass","status":"not-started","work":[],"links":[{"url":"https://github.com/lstutzman/firstmate/pull/9"}]},
 {"id":"both","words":"Align PropertyCompass2 with firstmate naming","status":"not-started","work":[],"links":[]},
 {"id":"other-repo","words":"Try the new toy","status":"not-started","work":[],"links":[{"url":"https://github.com/example/toy"}]},
 {"id":"bare","words":"Make the tea better","status":"not-started","work":[],"links":[]},
 {"id":"fix-tap","words":"Start fix: Make the tea better","status":"not-started","work":[],"links":[]},
 {"id":"fix-tap-pc","words":"Start fix: Property Compass tea is slow","status":"not-started","work":[],"links":[]},
 {"id":"jev-nav","words":"HIGHNAV tidy the search","status":"not-started","work":[],"links":[]},
 {"id":"jev-qm","words":"HIGHQM tidy the queue","status":"not-started","work":[],"links":[]},
 {"id":"jev-low","words":"LOWQM maybe tidy the queue","status":"not-started","work":[],"links":[]},
 {"id":"jev-main","words":"HIGHQM LEEASK approve it","status":"not-started","work":[],"links":[]},
 {"id":"holiday","words":"Research holiday flights for March","status":"not-started","work":[],"links":[]},
 {"id":"price","words":"Change the premium price to £12","status":"not-started","work":[],"links":[]},
 {"id":"low-scope","words":"HIGHQM LOWSCOPE tidy the queue","status":"not-started","work":[],"links":[]},
 {"id":"pc-price","words":"Raise the PropertyCompass2 annual plan price","status":"not-started","work":[],"links":[]},
 {"id":"pc-hold","words":"PropertyCompass2 calendar export is not ready yet, LEEASK hold it","status":"not-started","work":[],"links":[]},
 {"id":"fix-lee","words":"Start fix: LEEASK sort the wake queue","status":"not-started","work":[],"links":[]},
 {"id":"fix-price","words":"Start fix: set the trial price lower","status":"not-started","work":[],"links":[]}
]}
JSON
  run_progress >/dev/null || fail 'a run with two start-home offices must succeed'
  routed() { jq -r --arg id "$1" '.start_requests[] | select(.id == $id) | .execute.env.FM_HOME' "$file"; }
  local nav="$WORLD/navigator" qm="$WORLD/quartermaster" id
  assert_equals "$nav" "$(routed pc-link)" 'a PropertyCompass2 link goes to the PropertyCompass2 office'
  assert_equals "$qm" "$(routed skills-link)" 'a skills link goes to the fleet office'
  assert_equals "$qm" "$(routed app-link)" 'a fleet-app link goes to the fleet office'
  assert_equals "$nav" "$(routed linked)" 'a PC Linear id goes to the PropertyCompass2 office'
  assert_equals "$qm" "$(routed fleet-linked)" 'a FLEET Linear id goes to the office with the quartermaster role'
  assert_equals "$qm" "$(routed fm-text)" 'a project name in the words goes to the office that dispatches it'
  assert_equals "$nav" "$(routed pc-text)" 'a spaced project name in the words matches'
  assert_equals "$qm" "$(routed link-first)" 'a linked repository outranks a project name in the words'
  assert_equals "$qm" "$(routed fix-tap)" 'a Start fix tap goes to the office with the quartermaster role'
  assert_equals "$nav" "$(routed fix-tap-pc)" 'a Start fix tap that names a project goes to that project office'
  assert_equals "$qm" "$(routed PC-3504)" 'a project name in an ask outranks the team Linear id it joins'
  assert_equals "$nav" "$(routed PC-91)" 'an ask joined to a Linear item in a Linear project goes by its team Linear id'
  assert_equals "$nav" "$(routed jev-nav)" 'a confident local-jev label routes to that office'
  assert_equals "$qm" "$(routed low-scope)" 'a scope score above the low bar still routes'
  assert_equals "$qm" "$(routed jev-qm)" 'a confident local-jev label routes to the fleet office'
  assert_equals "$qm" "$(routed fix-lee)" 'a Start fix tap is never held as a constraint, since the captain started it'
  for id in both other-repo bare jev-low jev-main holiday price pc-price pc-hold fix-price; do
    assert_equals "FM_HOME=$WORLD_HOME" "$(request_home "$lane/$DATE.start-requests.sh" "$id")" "$id stays with this home"
  done
  assert_contains "$(jq -r '.start_requests[] | select(.id == "both") | .unrouted' "$file")" 'ambiguous' 'an ask that fits two offices is reported as ambiguous'
  assert_contains "$(jq -r '.start_requests[] | select(.id == "jev-low") | .unrouted' "$file")" 'local-jev unsure: quartermaster at 0.55' 'a low-confidence label stays with this home and names the confidence'
  assert_contains "$(jq -r '.start_requests[] | select(.id == "jev-main") | .unrouted' "$file")" 'a constraint, answer or decision for Lee, not a request for work (0.91)' 'a confident office pick still stays with main when the ask is for Lee himself'
  assert_contains "$(jq -r '.start_requests[] | select(.id == "bare") | .unrouted' "$file")" 'fits no office scope (0.05' 'an ask that is neither app nor fleet work stays with this home even after a confident office pick'
  assert_contains "$(jq -r '.start_requests[] | select(.id == "holiday") | .unrouted' "$file")" 'fits no office scope (0.05' 'an out-of-scope request for work stays with this home and is reported'
  assert_contains "$(jq -r '.start_requests[] | select(.id == "price") | .unrouted' "$file")" 'changes pricing, legal text, payments or spending, which Lee decides (0.93)' 'a pricing change is held for Lee even when it is app work'
  assert_contains "$(jq -r '.start_requests[] | select(.id == "pc-price") | .unrouted' "$file")" 'changes pricing, legal text, payments or spending, which Lee decides (0.93)' 'a pricing change that names a project is held for Lee'
  assert_contains "$(jq -r '.start_requests[] | select(.id == "pc-hold") | .unrouted' "$file")" 'a constraint, answer or decision for Lee, not a request for work (0.91)' 'a constraint that names a project is not started'
  assert_contains "$(jq -r '.start_requests[] | select(.id == "fix-price") | .unrouted' "$file")" 'changes pricing, legal text, payments or spending, which Lee decides (0.93)' 'a pricing Start fix tap is held for Lee'
  assert_equals '0' "$(sort -u "$WORLD/jev-env")" 'jev.py runs with LOCAL_JEV_RECEIPTS=0 so officer calls are not recorded twice'
  assert_equals '' "$(grep -c ' - ' "$WORLD/jev-calls" | grep -v '^0$')" 'local-jev is sent only the ask words, never record ids'
  assert_not_contains "$(cat "$WORLD/jev-calls")" 'Top of Mind' 'no Top of Mind record text goes to local-jev'
  assert_not_contains "$(grep -E '^(choice|noul \[Does this concern)' "$WORLD/jev-calls")" 'listings page' 'an ask the evidence placed is never sent to the office or scope questions'
  assert_not_contains "$(grep -E '^(choice|noul \[Does this concern)' "$WORLD/jev-calls")" 'Start fix' 'an ask its source placed is never sent to the office or scope questions'
  assert_contains "$(grep '^noul \[Is this a change to pricing' "$WORLD/jev-calls")" 'listings page' 'an ask the evidence placed still gets the pricing check'
  assert_not_contains "$(grep '^noul \[Which is this' "$WORLD/jev-calls")" 'Start fix' 'a Start fix tap skips the not-a-start check'
  assert_equals 'null' "$(jq -r '.start_requests[] | select(.id == "pc-link") | .unrouted' "$file")" 'a routed ask carries no unrouted reason'
  assert_contains "$(cat "$lane/$DATE.md")" 'unrouted, stays with this home: ambiguous' 'the Markdown digest lists the unrouted ask'
  assert_equals '26' "$(jq '[.start_requests[] | select(.execute.env.FM_HOME != null)] | length' "$file")" 'all twenty-four asks and the two backlog rows become addressed requests'
  assert_equals '0' "$(jq '.excluded | length' "$file")" 'no ask is dropped'
  local r
  r=$(cat "$WORLD/receipts"/*.jsonl)
  assert_equals 'navigator 0.91 0.7 jev.py:choice navigator model false' \
    "$(jq -r --slurp 'map(select(.subject == "jev-nav" and .caller == "progress-place")) | (map(select(.kind == "call"))[0]) as $c
      | (map(select(.kind == "decision" and .receipt_id == $c.receipt_id))[0]) as $d
      | [$c.pick, $c.confidence, $c.floor, $c.route, $d.decision, $d.source, $d.overridden] | map(tostring) | join(" ")' <<<"$r")" \
    'a confident office pick is a call receipt and a model decision naming the office'
  assert_equals 'abstain null abstain' \
    "$(jq -r --slurp 'map(select(.subject == "jev-low" and .caller == "progress-place")) | (map(select(.kind == "call"))[0]) as $c
      | (map(select(.kind == "decision" and .receipt_id == $c.receipt_id))[0]) as $d | [$c.pick, $d.decision, $d.source] | map(tostring) | join(" ")' <<<"$r")" \
    'a pick below the floor is recorded as an abstention that left the ask with this home'
  assert_equals 'rule true 0.85' \
    "$(jq -r --slurp '[(map(select(.subject == "jev-main" and .kind == "decision" and .caller == "progress-place"))[0].source),
      (map(select(.subject == "jev-main" and .kind == "call" and .caller == "progress-hold" and (.request.question | startswith("Which is this"))))[0] | .pick, .floor)]
      | map(tostring) | join(" ")' <<<"$r")" \
    'a placed ask a hold check keeps for Lee is a rule decision, and the hold check its own call'
  assert_equals "$(jq -r 'select(.kind == "call") | .receipt_id' <<<"$r" | sort)" "$(jq -r 'select(.kind == "decision") | .receipt_id' <<<"$r" | sort)" \
    'every progress call receipt has exactly one decision receipt'
  printf '{"rows":[{"id":"d1","words":"DOWN first ask","status":"not-started","work":[],"links":[]},{"id":"d2","words":"DOWN second ask","status":"not-started","work":[],"links":[]},{"id":"d3","words":"GARBAGE third ask","status":"not-started","work":[],"links":[]},{"id":"d4","words":"DOWN tidy the PropertyCompass2 export","status":"not-started","work":[],"links":[]}]}\n' > "$WORLD/top-of-mind.json"
  : > "$WORLD/jev-calls"
  run_progress >/dev/null || fail 'an unreachable local-jev must never fail the run'
  assert_equals '1' "$(grep -cE 'DOWN|GARBAGE' "$WORLD/jev-calls")" 'after local-jev fails the run stops asking it'
  assert_equals 'local-jev unavailable' "$(jq -r '[.start_requests[] | select(.id | test("^d[1-4]$")) | .unrouted[:21]] | unique[0]' "$file")" 'an unreachable local-jev leaves the asks with this home and says why'
  assert_equals '4 4' "$(jq -r '[.start_requests[] | select(.id | test("^d[1-4]$"))] | "\(length) \([.[] | select(.execute.env.FM_HOME == "'"$WORLD_HOME"'")] | length)"' "$file")" 'every ask is still addressed to this home'
  assert_equals 'true fallback:main' \
    "$(jq -r --slurp 'map(select(.subject == "d1")) | (map(select(.kind == "call"))[0]) as $c
      | (map(select(.kind == "decision" and .receipt_id == $c.receipt_id))[0]) as $d | [($c.error != null), $d.source] | map(tostring) | join(" ")' \
      "$WORLD/receipts"/*.jsonl)" 'an unreachable local-jev is a call receipt with its error and a fallback decision'
  export FM_JEV_RECEIPTS_DIR=$suite_receipts
  pass 'progress: project-less asks route to the office their own evidence names, else stay with this home and are reported'
}

triage_world() {  # <name> <registry fields before model: none>: offices, and officer-filed and other Linear items
  make_world "$1"
  local office dir
  : > "$WORLD_HOME/data/secondmates.md"
  : > "$WORLD_HOME/data/offices.md"
  for office in navigator:PropertyCompass2 quartermaster:firstmate,skills,fleet-app; do
    dir="$WORLD/${office%%:*}"
    officer_home "$dir"
    printf '## In flight\n\n## Queued\n\n## Done\n' > "$dir/data/backlog.md"
    printf '%s\n' "${office%%:*}" > "$dir/.fm-office"
    printf 'schema=fm-secondmate-parent.v1\nroute=local\nparent_home=%s\n' "$WORLD_HOME" > "$dir/.fm-secondmate-parent"
    printf -- '- %s - office (home: %s; scope: office; projects: %s; added 2026-11-04)\n' "${office%%:*}" "$dir" "${office#*:}" >> "$WORLD_HOME/data/secondmates.md"
    printf -- '- %s - Works the %s mandate (role: %s; dispatch: %s; sources: tick,lane:progress; added 2026-11-04)\n' "${office%%:*}" "${office%%:*}" "${office%%:*}" "${office#*:}" >> "$WORLD_HOME/data/offices.md"
    FM_HOME="$dir" "$ROOT/bin/fm-office.sh" register-sources >/dev/null || fail "register-sources must succeed in the ${office%%:*} home"
  done
  sed -i "s|model: none;|$2 start-home: navigator,quartermaster; model: none;|" "$WORLD_HOME/data/officers.md"
  python3 -I - "$WORLD/linear" <<'PY'
import json, sys
root = sys.argv[1]
fp = lambda c: 'progress-officer-fp:' + c * 64
found = lambda n: 'Found: %d times (first 2026-11-01, last 2026-11-05, by surgeon)' % n
spec = [  # id, title, priority, assignee, project, description
    ('PC-201', 'Bug: filed three times', 2, None, None, 'Finding: x.\n' + found(3) + '\nsurgeon-fp:' + 'a' * 64),
    ('PC-202', 'Bug: someone took it', 3, 'lee', None, 'Finding: y.\n' + found(9) + '\nsurgeon-fp:' + 'b' * 64),
    ('PC-203', 'Bug: fleet finding', 3, None, 'Fleet', 'Finding: z.\n' + found(1) + '\ncorpus-fp:' + 'c' * 64),
    ('PC-204', 'Bug: filed by a person', 0, None, None, 'A person wrote this one.'),
    ('PC-205', 'Bug: key problem', 0, None, None, 'Finding: bad. Rotate the API key.\n' + found(1) + '\nsurgeon-fp:' + 'd' * 64),
    ('PC-206', 'Bug: medium seen thrice', 3, None, None, 'Finding: m.\nSeverity: medium.\n' + found(3) + '\nsurgeon-fp:' + 'e' * 64),
    ('PC-207', 'Bug: low seen thrice', 3, None, None, 'Finding: l.\nSeverity: low.\n' + found(3) + '\nsurgeon-fp:' + 'f' * 64),
    ('FLEET-209', 'Bug: fleet item, no project', 3, None, None, 'Finding: f.\n' + found(1) + '\ncorpus-fp:' + '1' * 64),
    ('PC-208', 'Bug: long story', 3, None, None, 'Finding: the migration rewrites existing rows in the member table.' + '\n... (truncated, 9000 chars)'),
]
issues, listed = {}, []
for ident, title, priority, assignee, project, description in spec:
    issue = {'identifier': ident, 'title': title, 'state': 'Todo', 'stateType': 'unstarted', 'priority': priority,
             'assignee': assignee, 'project': project, 'description': description}
    listed.append(issue)
    json.dump({'ok': True, 'data': {'issue': dict(issue, parent=None)}}, open('%s/%s.json' % (root, ident), 'w'))
json.dump({'ok': True, 'data': {'issues': listed}}, open(root + '/list.json', 'w'))
PY
}

test_triage_ignores_a_lee_assignment_that_a_linked_pr_made() {
  triage_world triage-pr-link 'writes: linear;'
  local file="$WORLD_HOME/data/officers/progress/$DATE.json"
  python3 -I - "$WORLD/linear" <<'PYFIX'
import json, sys
root = sys.argv[1]
who = {'PC-201': 'Lee', 'PC-206': 'Sam'}  # PC-202 stays 'lee' with no PR link
listing = json.load(open(root + '/list.json'))
for issue in listing['data']['issues']:
    if issue['identifier'] in who:
        issue['assignee'] = who[issue['identifier']]
        json.dump({'ok': True, 'data': {'issue': dict(issue, parent=None)}}, open('%s/%s.json' % (root, issue['identifier']), 'w'))
json.dump(listing, open(root + '/list.json', 'w'))
pr = [{'sourceType': 'github', 'url': 'https://github.com/lstutzman/PropertyCompass2/pull/9050'}]
json.dump({'PC-201': pr, 'PC-206': pr}, open(root + '/pr-links.json', 'w'))
PYFIX
  run_progress >/dev/null || fail 'triage run failed'
  assert_equals 'set 2 1' "$(jq -r '.start_requests[] | select(.linear_id=="PC-201") | .triage.action + " " + (.triage.priority_was|tostring) + " " + (.triage.priority|tostring)' "$file")" \
    'an item assigned to Lee whose only link is a GitHub PR is triaged as unassigned'
  assert_equals 'kept assigned to a person' "$(jq -r '.start_requests[] | select(.linear_id=="PC-206") | .triage.action + " " + .triage.why' "$file")" \
    'an item assigned to someone else is still held when it has a linked PR'
  assert_equals 'kept assigned to a person' "$(jq -r '.start_requests[] | select(.linear_id=="PC-202") | .triage.action + " " + .triage.why' "$file")" \
    'an item assigned to Lee with no linked PR is still held'
  pass 'fm-officer-progress: triage ignores a Lee assignment on an item with a linked GitHub PR and keeps every other assignment'
}

test_triage_holds_a_lee_item_when_the_linked_pr_read_is_rate_limited() {
  triage_world triage-pr-limit 'writes: linear;'
  local file="$WORLD_HOME/data/officers/progress/$DATE.json"
  python3 -I - "$WORLD/linear" <<'PYFIX'
import json, sys
root = sys.argv[1]
listing = json.load(open(root + '/list.json'))
for issue in listing['data']['issues']:
    if issue['identifier'] == 'PC-201':
        issue['assignee'] = 'Lee'
        json.dump({'ok': True, 'data': {'issue': dict(issue, parent=None)}}, open(root + '/PC-201.json', 'w'))
json.dump(listing, open(root + '/list.json', 'w'))
PYFIX
  printf '429\n' > "$WORLD/linear/pr-links-status"
  run_progress >/dev/null || fail 'a rate-limited linked-PR read crashed the triage run'
  assert_equals 'kept assigned to a person' "$(jq -r '.start_requests[] | select(.linear_id=="PC-201") | .triage.action + " " + .triage.why' "$file")" \
    'an item assigned to Lee stays held when its linked-PR read is rate limited'
  assert_contains "$(jq -r '.coverage[]' "$file")" 'triage stopped at PC-201' 'the rate-limited read is named as a gap'
  assert_equals 'kept assigned to a person' "$(jq -r '.start_requests[] | select(.linear_id=="PC-202") | .triage.action + " " + .triage.why' "$file")" \
    'a later item assigned to Lee stays held'
  assert_equals 1 "$(wc -l < "$WORLD/linear/pr-link-calls")" 'one RATE_LIMITED answer stops every later linked-PR read in the run'
  pass 'fm-officer-progress: a rate-limited linked-PR read stops triage writes with a gap and keeps the Lee item held'
}

test_paused_triage_sends_no_linked_pr_read() {
  triage_world triage-pr-paused 'writes: linear;'
  local file="$WORLD_HOME/data/officers/progress/$DATE.json"
  python3 -I - "$WORLD/linear" <<'PYFIX'
import json, sys
root = sys.argv[1]
listing = json.load(open(root + '/list.json'))
for issue in listing['data']['issues']:
    if issue['identifier'] == 'PC-201':
        issue['assignee'] = 'Lee'
        json.dump({'ok': True, 'data': {'issue': dict(issue, parent=None)}}, open(root + '/PC-201.json', 'w'))
json.dump(listing, open(root + '/list.json', 'w'))
pr = [{'sourceType': 'github', 'url': 'https://github.com/lstutzman/PropertyCompass2/pull/9050'}]
json.dump({'PC-201': pr, 'PC-202': pr}, open(root + '/pr-links.json', 'w'))
PYFIX
  mkdir -p "$WORLD_HOME/data/officers/progress"
  printf '{"resume_after": %d}\n' $((NOW + 1800)) > "$WORLD/pause-during-run"
  run_progress >/dev/null || fail 'a triage run while Linear is paused failed'
  assert_contains "$(jq -r '.coverage[]' "$file")" 'Linear paused after a rate limit' 'triage names the pause as a gap'
  assert_equals 0 "$(wc -l 2>/dev/null < "$WORLD/linear/pr-link-calls" || echo 0)" 'a run that starts while Linear is paused sends no linked-PR read'
  assert_equals 'kept assigned to a person' "$(jq -r '.start_requests[] | select(.linear_id=="PC-201") | .triage.action + " " + .triage.why' "$file")" \
    'an item assigned to Lee with a linked PR stays held while Linear is paused'
  assert_equals 'kept assigned to a person' "$(jq -r '.start_requests[] | select(.linear_id=="PC-202") | .triage.action + " " + .triage.why' "$file")" \
    'every Lee-assigned item stays held while Linear is paused'
  pass 'fm-officer-progress: a paused run sends no linked-PR read and keeps Lee-assigned items held'
}

test_triage_counts_only_a_github_pr_link_for_lee() {
  triage_world triage-pr-kinds 'writes: linear;'
  local file="$WORLD_HOME/data/officers/progress/$DATE.json"
  python3 -I - "$WORLD/linear" <<'PYFIX'
import json, sys
root = sys.argv[1]
who = {'PC-201': 'lee@propertycompass.co.uk', 'PC-206': 'Lee'}  # PC-202 stays 'lee'
listing = json.load(open(root + '/list.json'))
for issue in listing['data']['issues']:
    if issue['identifier'] in who:
        issue['assignee'] = who[issue['identifier']]
        json.dump({'ok': True, 'data': {'issue': dict(issue, parent=None)}}, open('%s/%s.json' % (root, issue['identifier']), 'w'))
json.dump(listing, open(root + '/list.json', 'w'))
json.dump({'PC-201': [{'sourceType': 'github', 'url': 'https://github.com/lstutzman/PropertyCompass2/pull/9050'}],
           'PC-206': [{'sourceType': 'github', 'url': 'https://github.com/lstutzman/PropertyCompass2/issues/12'}],
           'PC-202': [{'sourceType': 'slack', 'url': 'https://example.slack.com/archives/C1/pull/1'}]},
          open(root + '/pr-links.json', 'w'))
PYFIX
  run_progress >/dev/null || fail 'triage run failed'
  assert_equals 'set' "$(jq -r '.start_requests[] | select(.linear_id=="PC-201") | .triage.action' "$file")" \
    'an item assigned to Lee by email with a linked GitHub PR is triaged as unassigned'
  assert_equals 'kept assigned to a person' "$(jq -r '.start_requests[] | select(.linear_id=="PC-206") | .triage.action + " " + .triage.why' "$file")" \
    'a GitHub issue link is not a PR link: the Lee item stays held'
  assert_equals 'kept assigned to a person' "$(jq -r '.start_requests[] | select(.linear_id=="PC-202") | .triage.action + " " + .triage.why' "$file")" \
    'a non-GitHub attachment is not a PR link, even with /pull/ in its URL: the Lee item stays held'
  pass 'fm-officer-progress: only a linked GitHub PR lifts a Lee assignment, whether Linear names him or his email'
}

test_officer_filed_items_are_triaged() {
  triage_world triage 'writes: linear;'
  local file="$WORLD_HOME/data/officers/progress/$DATE.json" md="$WORLD_HOME/data/officers/progress/$DATE.md" lane="$WORLD_HOME/data/officers/progress"
  run_progress >/dev/null || fail 'triage run failed'
  assert_equals 'set 2 1' "$(jq -r '.start_requests[] | select(.linear_id=="PC-201") | .triage.action + " " + (.triage.priority_was|tostring) + " " + (.triage.priority|tostring)' "$file")" \
    'an officer-filed item found 3 times (score 8) is raised from High to Urgent'
  assert_equals 'kept assigned to a person' "$(jq -r '.start_requests[] | select(.linear_id=="PC-202") | .triage.action + " " + .triage.why' "$file")" \
    'an assigned item is not re-prioritised'
  assert_equals 'kept 3' "$(jq -r '.start_requests[] | select(.linear_id=="PC-203") | .triage.action + " " + (.triage.priority|tostring)' "$file")" \
    'a Medium item with a score under 4 stays Medium'
  assert_equals 'null' "$(jq -r '.start_requests[] | select(.linear_id=="PC-204") | .triage' "$file")" 'an item with no officer marker is not triaged'
  assert_equals 'set 3 2' "$(jq -r '.start_requests[] | select(.linear_id=="PC-206") | .triage.action + " " + (.triage.priority_was|tostring) + " " + (.triage.priority|tostring)' "$file")" \
    'a medium finding found 3 times (score 4) is raised from Medium to High'
  assert_equals 'kept low 2' "$(jq -r '.start_requests[] | select(.linear_id=="PC-207") | .triage.action + " " + .triage.severity + " " + (.triage.score|floor|tostring)' "$file")" \
    'a low finding filed at Medium is scored as low (1 x log2 4 = 2), not medium'
  assert_equals 'PC-201 PC-206 FLEET-209 PC-202 PC-203 PC-207 PC-204' "$(jq -r '[.start_requests[] | .linear_id] | join(" ")' "$file")" \
    'the ranked list orders by the triaged priority, and the reserved-class items are not among the starts'
  assert_equals 'navigator navigator quartermaster navigator quartermaster navigator null' "$(jq -r '[.start_requests[] | .owner_office] | map(. // "null") | join(" ")' "$file")" \
    'the owner office is named: the Navigator for PropertyCompass2 work (project-less included), the Quartermaster for the Fleet project and any team FLEET item'
  assert_equals "$WORLD/navigator $WORLD/navigator $WORLD/quartermaster $WORLD/navigator $WORLD/quartermaster $WORLD/navigator" "$(jq -r '[.start_requests[] | select(.owner_office) | .execute.env.FM_HOME] | join(" ")' "$file")" \
    'a triaged request goes to its owner office home'
  assert_equals "PC-205 progress-holds-$DATE PC-208 progress-holds-$DATE" "$(jq -r '[.asks_for_lee[] | .linear_id + " " + .ask_key] | sort | join(" ")' "$file")" \
    'a reserved class is held as one keyed needs-decision, also when the description was cut short'
  assert_contains "$(jq -r '.coverage[]' "$file")" 'PC-208 not triaged: its description was not read in full' 'a cut-short description is a named gap'
  assert_contains "$(cat "$md")" "needs-decision [key=progress-holds-$DATE]: 2 item(s) held for Lee" 'the digest carries the keyed line'
  local calls
  calls=$(grep '^issue update' "$WORLD/calls")
  assert_contains "$calls" 'issue update PC-201 --priority 1 --dry-run --output json' 'the priority write dry-runs first'
  assert_contains "$calls" 'issue update PC-201 --priority 1 --verify --output json' 'and then verifies'
  assert_contains "$calls" 'issue update PC-205 --priority 3 --dry-run' 'a held item is still prioritised'
  assert_equals '6' "$(printf '%s\n' "$calls" | wc -l | tr -d ' ')" 'only the three raised items are written'
  assert_equals '1 high' "$(jq -r '."PC-201" | "\(.priority) \(.severity)"' "$lane/triage-state.json")" 'the lane records the priority it left and the severity it fixed'
  : > "$WORLD/calls"
  run_progress >/dev/null || fail 'unchanged triage run failed'
  assert_equals '0' "$(grep -c '^issue update' "$WORLD/calls")" 'a second run with no new Found sighting writes nothing'
  assert_equals 'kept 2' "$(jq -r '.start_requests[] | select(.linear_id=="PC-206") | .triage.action + " " + (.triage.priority|tostring)' "$file")" \
    'the lane never reads its own raise as a higher severity'
  python3 -I - "$WORLD/linear" <<'PY'
import json, sys
for ident, priority in (('PC-201', 4),):
    path = '%s/%s.json' % (sys.argv[1], ident)
    doc = json.load(open(path))
    doc['data']['issue']['priority'] = priority
    json.dump(doc, open(path, 'w'))
    listed = json.load(open(sys.argv[1] + '/list.json'))
    for issue in listed['data']['issues']:
        if issue['identifier'] == ident:
            issue['priority'] = priority
    json.dump(listed, open(sys.argv[1] + '/list.json', 'w'))
PY
  : > "$WORLD/calls"
  run_progress >/dev/null || fail 'second triage run failed'
  assert_equals 'kept a person changed the priority' "$(jq -r '.start_requests[] | select(.linear_id=="PC-201") | .triage.action + " " + .triage.why' "$file")" \
    'a priority a person changed since the lane left it is never raised again'
  assert_equals '0' "$(grep -c '^issue update PC-201' "$WORLD/calls")" 'and is not written'
  pass 'progress: officer-filed items are triaged before their start request, and a person-touched item is left alone'
}

test_triage_writes_need_linear_and_a_rubric() {
  triage_world triage-none ''
  local file="$WORLD_HOME/data/officers/progress/$DATE.json"
  run_progress >/dev/null || fail 'writes none run failed'
  assert_equals 'would-set 1' "$(jq -r '.start_requests[] | select(.linear_id=="PC-201") | .triage.action + " " + (.triage.priority|tostring)' "$file")" \
    'without writes: linear the score is shown and nothing is written'
  assert_equals '0' "$(grep -c '^issue update' "$WORLD/calls")" 'writes none makes no Linear write'
  triage_world triage-rubric 'writes: linear; rubric: /nonexistent/progress-rubric.md;'
  file="$WORLD_HOME/data/officers/progress/$DATE.json"
  run_progress >/dev/null || fail 'missing rubric run failed'
  assert_equals '0' "$(grep -c '^issue update' "$WORLD/calls")" 'a missing rubric makes no Linear write'
  assert_contains "$(jq -r '.coverage[]' "$file")" 'progress-rubric.md unreadable, so no triage priority is written' 'and names the gap'
  assert_not_contains "$(jq -r '.coverage[]' "$file")" 'nothing starts by itself' 'and does not claim that starts stopped'
  assert_equals 'FLEET-209 PC-201 PC-202 PC-203 PC-204 PC-206 PC-207' "$(jq -r '[.start_requests[] | .linear_id] | sort | join(" ")' "$file")" 'the same items still start'
  assert_equals 'PC-205 PC-208' "$(jq -r '[.asks_for_lee[] | .linear_id] | sort | join(" ")' "$file")" 'the reserved class is still held'
  pass 'progress: triage writes need writes: linear and a readable rubric, and starts do not depend on them'
}

test_remote_home_and_missing_home() {
  make_world remote
  local other="$WORLD/remote-home" file="$WORLD_HOME/data/officers/progress/$DATE.json"
  officer_home "$other"
  printf '## Queued\n\n- [ ] remote-bug - Fix remote crash (kind: bug)\n' > "$other/data/backlog.md"
  printf -- '- remote - Remote fixtures (host: fixture; root: /fixture/root; home: %s; scope: fixtures; projects: project; added 2026-10-26)\n' \
    "$other" > "$WORLD_HOME/data/secondmates.md"
  cat > "$FAKEBIN/ssh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$PROGRESS_WORLD/calls"
for arg in "$@"; do remote=$arg; done
case "$remote" in
  'python3 -I - scan --home '*) exec bash -c "$remote" ;;
  *) exit 99 ;;
esac
SH
  chmod +x "$FAKEBIN/ssh"
  run_progress >/dev/null || fail 'remote home read failed'
  assert_equals "fixture:$other" "$(jq -r '.start_requests[0].owner_home' "$file")" 'remote owner is retained'
  assert_equals 'remote-bug' "$(jq -r '.start_requests[0].id' "$file")" 'remote backlog is discovered'
  printf -- '- missing - Missing fixtures (home: %s; scope: fixtures; projects: project; added 2026-10-26)\n' \
    "$WORLD/missing" >> "$WORLD_HOME/data/secondmates.md"
  run_progress >/dev/null || fail 'missing-home report failed'
  assert_equals '0' "$(jq '.start_requests | length' "$file")" 'an unreadable home leaves no duplicate-start check to pass'
  assert_contains "$(jq -r '.excluded[].id' "$file")" 'remote-bug' 'checked work waits for every home'
  assert_contains "$(jq -r '.coverage[]' "$file")" 'Starts held: duplicate-start check unavailable: home records unavailable' 'the held reason is named'
  assert_equals 'null' "$(jq -r '.filler' "$file")" 'an unreadable home never proves idleness'
  assert_contains "$(jq -r '.coverage[]' "$file")" 'home records unavailable' 'missing local home is not skipped silently'
  pass 'progress: registered remote homes are read and unavailable homes are reported'
}

test_fleet_app_page_schema() {
  make_world page
  cat > "$WORLD_HOME/data/officers.md" <<'MD'
- progress - Tracks progress (role: progress; cadence: daily 07:00; repos: example/project; captains-log: https://fleet.example/api/captains-log; model: none; added 2026-10-26)
MD
  cat > "$WORLD_HOME/data/backlog.md" <<'MD'
## In flight

- [ ] working - Fix current crash (kind: bug)

## Queued

- [ ] ready - Fix the next crash (kind: bug)
- [ ] choice - Change pricing (kind: feature)
- [ ] existing-card - Choose legal text (kind: captain) (hold: Lee decides) (hold-kind: captain)

## Done

- [x] finished - Fix old crash (kind: bug)
MD
  run_progress >/dev/null || fail 'page run failed'
  local file="$WORLD_HOME/data/officers/progress/progress-state.json"
  assert_equals '1' "$(jq '.schema_version' "$file")" 'page schema is version 1'
  assert_equals 'progress' "$(jq -r '.officer' "$file")" 'page names registered officer'
  assert_equals 'bug' "$(jq -r '.doing[0].source' "$file")" 'page maps the authorising class to its agreed source'
  assert_equals 'bug' "$(jq -r '.done[0].source' "$file")" 'page records the completed source'
  assert_equals 'firstmate' "$(jq -r '.asking[] | select(.question == "Start authorised work: Fix the next crash") | .waiting_on' "$file")" 'start requests wait on firstmate'
  assert_equals 'captains_log' "$(jq -r '.asking[] | select(.key == "existing-card") | .kind' "$file")" 'existing Log cards remain references'
  assert_equals 'key kind link' "$(jq -r '.asking[] | select(.key == "existing-card") | keys | join(" ")' "$file")" 'a Log reference repeats no decision text'
  assert_equals 'https://fleet.example/captains-log#existing-card' \
    "$(jq -r '.asking[] | select(.key == "existing-card") | .link' "$file")" 'Log reference uses the existing card key'
  assert_equals '0' "$(jq '[keys[] | select(. == "start_requests" or . == "coverage" or . == "filler")] | length' "$file")" 'execution details stay out of the page contract'
  python3 -I - "$ROOT/docs/schemas/progress-state.schema.json" "$ROOT/tests/fixtures/progress/state-v1.json" "$file" <<'PY' || fail 'page schema contract failed'
import datetime, json, re, sys
schema = json.load(open(sys.argv[1]))
types = {'object':dict, 'array':list, 'string':str, 'integer':int, 'null':type(None)}
def validate(value, spec):
    if '$ref' in spec: spec = schema['$defs'][spec['$ref'].split('/')[-1]]
    if 'oneOf' in spec:
        matches=0
        for candidate in spec['oneOf']:
            try: validate(value,candidate)
            except AssertionError: continue
            matches+=1
        assert matches==1,(value,matches)
        return
    if 'type' in spec: assert type(value) is types[spec['type']],(value,spec)
    if 'const' in spec: assert value==spec['const']
    if 'enum' in spec: assert value in spec['enum']
    if isinstance(value,str):
        assert len(value)>=spec.get('minLength',0)
        assert len(value)<=spec.get('maxLength',len(value))
        if 'pattern' in spec: assert re.search(spec['pattern'],value),value
        if spec.get('format')=='date-time': assert datetime.datetime.fromisoformat(value.replace('Z','+00:00')).tzinfo
    if type(value) is int: assert spec.get('minimum',value)<=value<=spec.get('maximum',value)
    if isinstance(value,dict):
        assert set(spec.get('required',[]))<=set(value),value
        props=spec.get('properties',{})
        if spec.get('additionalProperties') is False: assert set(value)<=set(props),value
        for k,v in value.items(): validate(v,props[k])
    if isinstance(value,list):
        assert len(value)<=spec.get('maxItems',len(value))
        for v in value: validate(v,spec['items'])
for path in sys.argv[2:]:
    doc=json.load(open(path))
    validate(doc,schema)
    for key,field in [('doing','id'),('done','id'),('asking','key')]:
        assert len({r[field] for r in doc[key]})==len(doc[key])
PY
  local first_started first_asked previous_now=$NOW
  first_started=$(jq -r '.doing[0].started_at' "$file")
  first_asked=$(jq -r '.asking[] | select(.question == "Start authorised work: Fix the next crash") | .asked_at' "$file")
  NOW=$((NOW + 60))
  run_progress >/dev/null || fail 'second page observation failed'
  NOW=$previous_now
  assert_equals "$first_started" "$(jq -r '.doing[0].started_at' "$file")" 'watch start remains the first observation'
  assert_equals "$first_asked" "$(jq -r '.asking[] | select(.question == "Start authorised work: Fix the next crash") | .asked_at' "$file")" 'waiting time survives repeat observations'
  jq '.done = []' "$file" > "$file.new" && mv "$file.new" "$file"
  printf -- '- [x] fresh - Fix new crash (kind: bug)\n' >> "$WORLD_HOME/data/backlog.md"
  NOW=$((NOW + 120))
  run_progress >/dev/null || fail 'third page observation failed'
  NOW=$previous_now
  assert_equals 'Recorded work outcome: Fix new crash' "$(jq -r '[.done[].description] | join("|")' "$file")" \
    'an outcome reported earlier and off the page does not return as new; a new outcome does'
  pass 'progress: fleet-app state matches the agreed schema and Slarti sample'
}

test_home_status_and_boundary() {
  make_world homes
  linear_item PC-91 'Bug: remote crash'
  local other="$WORLD/other" file="$WORLD_HOME/data/officers/progress/$DATE.json" before after
  officer_home "$other"
  printf -- '- other - Owns fixtures (home: %s; scope: fixtures; projects: project; added 2026-10-26)\n' \
    "$other" > "$WORLD_HOME/data/secondmates.md"
  cat > "$other/data/backlog.md" <<'MD'
## Queued

- [ ] remote-bug - Fix remote crash (kind: bug) (linear: PC-91)
- [ ] card - Fix a held bug (kind: bug)
- [ ] active - Fix an active bug (kind: bug)
MD
  printf 'needs-decision [at=1] [key=choice]: Lee decides\nworking [at=2]: working\n' > "$other/state/card.status"
  printf 'kind=ship\n' > "$other/state/active.meta"
  printf 'working [at=2]: started\n' > "$other/state/active.status"
  cat > "$WORLD_HOME/data/backlog.md" <<'MD'
## Queued

- [ ] duplicate - Fix same remote crash (kind: bug) (linear: PC-91)
MD
  # Any forbidden command becomes a visible failure in the invocation log.
  local cmd
  for cmd in fm-send.sh fm-spawn.sh fm-pr-merge.sh curl; do
    cat > "$FAKEBIN/$cmd" <<'SH'
#!/usr/bin/env bash
printf 'forbidden %s\n' "$0" >> "$PROGRESS_WORLD/calls"
exit 99
SH
    chmod +x "$FAKEBIN/$cmd"
  done
  before=$(python3 -I - "$WORLD_HOME" "$other" <<'PY'
import hashlib, os, sys
for root in sys.argv[1:]:
 for base, dirs, files in os.walk(root):
  dirs[:] = [d for d in dirs if d != 'officers']
  for f in sorted(files):
   p = os.path.join(base,f)
   print(p,hashlib.sha256(open(p,'rb').read()).hexdigest())
PY
)
  run_progress >/dev/null || fail 'home discovery failed'
  assert_equals '1' "$(jq '.start_requests | length' "$file")" 'duplicate Linear requests collapse'
  assert_equals 'active' "$(jq -r '.doing[0].id' "$file")" 'meta suppresses restarting a queued item'
  assert_equals 'card' "$(jq -r '.excluded[0].id' "$file")" 'working never closes a keyed Lee call'
  after=$(python3 -I - "$WORLD_HOME" "$other" <<'PY'
import hashlib, os, sys
for root in sys.argv[1:]:
 for base, dirs, files in os.walk(root):
  dirs[:] = [d for d in dirs if d != 'officers']
  for f in sorted(files):
   p = os.path.join(base,f)
   print(p,hashlib.sha256(open(p,'rb').read()).hexdigest())
PY
)
  assert_equals "$before" "$after" 'all home records outside the findings lane are unchanged'
  assert_not_contains "$(cat "$WORLD/calls")" 'forbidden' 'officer never dispatches, steers, merges, or posts'
  assert_not_contains "$(cat "$WORLD/calls")" 'issue update' 'officer never writes Linear'
  pass 'progress: reads other homes and status without acting on them'
}

test_top_of_mind_start() {
  make_world top-start
  cat > "$WORLD/top-of-mind.json" <<'JSON'
{"rows":[{"id":"repair-export","words":"Fix the export crash","status":"not-started","work":[],"links":[],"priority":2}]}
JSON
  run_progress >/dev/null || fail 'Top of Mind run failed'
  local file="$WORLD_HOME/data/officers/progress/$DATE.json"
  assert_equals 'repair-export' "$(jq -r '.start_requests[0].id' "$file")" 'a startable Top of Mind ask becomes a request'
  assert_equals 'start' "$(jq -r '.start_requests[0].execute.action' "$file")" 'Top of Mind uses the existing executable handoff'
  assert_equals '1' "$(wc -l < "$WORLD/fetches" | tr -d ' ')" 'Top of Mind is read once'
  pass 'progress: Top of Mind start requests'
}

test_top_of_mind_dispositions() {
  make_world top-dispositions
  stub_sleep
  cat > "$WORLD_HOME/data/backlog.md" <<'MD'
## Queued

- [ ] held - Fix held crash (kind: bug) (hold: Lee decides) (hold-kind: captain)
- [ ] blocked - Fix blocked crash (kind: bug) (blocked-by: running)
- [ ] running - Fix running crash (kind: bug)
- [ ] linked - Fix linked crash (kind: bug) (linear: PC-90)
MD
  printf 'kind=ship\n' > "$WORLD_HOME/state/running.meta"
  printf 'working [at=1]: running\n' > "$WORLD_HOME/state/running.status"
  linear_item PC-90 'Bug: linked crash'
  printf '%s\n' '{"ok":true,"data":{"issue":{"identifier":"PC-92","title":"Repair remote logs","state":"Todo","stateType":"unstarted"}}}' > "$WORLD/linear/PC-92.json"
  cat > "$WORLD/prs.json" <<'JSON'
[{"title":"Fix PR crash","html_url":"https://github.com/example/project/pull/12","head":{"ref":"fm/pr-crash"}}]
JSON
  cat > "$WORLD/top-of-mind.json" <<'JSON'
{"rows":[
 {"id":"held-ask","words":"Fix held crash","status":"not-started","work":[],"links":[]},
 {"id":"blocked-ask","words":"Fix blocked crash","status":"not-started","work":[],"links":[]},
 {"id":"running-ask","words":"Fix running crash","status":"not-started","work":[],"links":[]},
 {"id":"pr-ask","words":"Fix PR crash","status":"waiting","work":[],"links":[{"url":"https://github.com/example/project/pull/12"}]},
 {"id":"linked-ask","words":"Fix linked crash","status":"not-started","work":[],"links":[{"url":"https://linear.app/example/issue/PC-90"}]},
 {"id":"stalled","words":"Repair missing report","status":"under-way","work":[{"home":"main","title":"Repair missing report","status":"under-way","priority":1}],"links":[]},
 {"id":"stalled-again","words":"Repair missing report","status":"not-started","work":[],"links":[]},
 {"id":"waiting-stalled","words":"Repair missing export","status":"waiting","work":[],"links":[]},
 {"id":"remote","words":"Repair remote report","status":"not-started","work":[{"home":"slarti","status":"not-started"}],"links":[]},
 {"id":"remote-linear","words":"Repair remote logs","status":"not-started","work":[{"home":"slarti","status":"not-started"}],"links":[{"url":"https://linear.app/example/issue/PC-92"}]},
 {"id":"legal","words":"Choose legal wording","status":"not-started","work":[],"links":[]},
 {"id":"finished","words":"Already finished","status":"done","work":[],"links":[]}
]}
JSON
  run_progress >/dev/null || fail 'Top of Mind disposition run failed'
  local lane="$WORLD_HOME/data/officers/progress" file="$WORLD_HOME/data/officers/progress/$DATE.json" digest
  digest=$(cat "$lane/$DATE.md")
  assert_equals 'linked stalled' "$(jq -r '[.start_requests[].id] | sort | join(" ")' "$file")" 'backlog and Linear duplicates start once; stalled asks become candidates'
  assert_contains "$digest" 'held-ask - Fix held crash: Waiting on Lee: held' 'existing holds explain the wait'
  assert_contains "$digest" 'blocked-ask - Fix blocked crash: Already held, blocked, or carded' 'dependency blocks keep their own reason'
  assert_not_contains "$digest" 'blocked-ask - Fix blocked crash: Waiting on Lee' 'dependency blocks never claim to wait on Lee'
  assert_contains "$digest" 'running-ask - Fix running crash: Already in flight: running' 'a live task prevents a second start'
  assert_contains "$digest" 'pr-ask - Fix PR crash: Already in flight: https://github.com/example/project/pull/12' 'open PRs prevent a second start'
  assert_contains "$digest" 'remote - Repair remote report: Owned by another home: slarti' 'other home ownership is named'
  assert_contains "$digest" 'remote-linear - Repair remote logs: Owned by another home: slarti' 'a Linear match retains the Top of Mind owner'
  assert_contains "$digest" 'waiting-stalled - Repair missing export: waiting (Top of Mind status)' 'waiting asks are listed without starting'
  assert_contains "$digest" 'legal - Choose legal wording: Waiting on Lee:' 'restricted choices retain existing authority rules'
  assert_not_contains "$digest" 'finished - Already finished' 'done asks do not restart'
  pass 'progress: Top of Mind holds, ownership, stalled asks, and duplicate prevention'
}

test_top_of_mind_matched_dispositions() {
  make_world top-matched
  local other="$WORLD/deepthought" file="$WORLD_HOME/data/officers/progress/$DATE.json" digest
  officer_home "$other"
  printf -- '- deepthought - Builds fixtures (home: %s; scope: fixtures; projects: project; added 2026-10-26)\n' \
    "$other" > "$WORLD_HOME/data/secondmates.md"
  printf '## Queued\n\n- [ ] deep-bug - Fix deep crash (kind: bug)\n' > "$other/data/backlog.md"
  printf '## Queued\n\n- [ ] issue-row - Fix issue row crash (kind: bug) (linear: PC-95)\n' > "$WORLD_HOME/data/backlog.md"
  python3 -I - "$WORLD" <<'PY'
import json, sys
root = sys.argv[1]
issues = [{'identifier':'PC-95','title':'Bug: issue-only crash','state':'Todo','stateType':'unstarted','priority':0},
          {'identifier':'PC-96','title':'Code review finding: triage crash','state':'Triage','stateType':'triage','priority':0}]
json.dump({'ok':True,'data':{'issues':issues}},open(root+'/linear/list.json','w'))
for issue in issues:
    json.dump({'ok':True,'data':{'issue':dict(issue,parent=None,description='')}},open(root+'/linear/'+issue['identifier']+'.json','w'))
PY
  cat > "$WORLD/top-of-mind.json" <<'JSON'
{"rows":[
 {"id":"deep-ask","words":"Fix deep crash","status":"not-started","work":[{"home":"deepthought","status":"not-started"}],"links":[]},
 {"id":"new-deep-ask","words":"Repair deep report","status":"not-started","work":[{"home":"deepthought","status":"not-started"}],"links":[]},
 {"id":"issue-ask","words":"Bug: issue-only crash","status":"waiting","work":[],"links":[]},
 {"id":"triage-ask","words":"Fix triage crash","status":"not-started","work":[],"links":[{"url":"https://linear.app/example/issue/PC-96"}]}
]}
JSON
  run_progress >/dev/null || fail 'matched Top of Mind run failed'
  digest=$(cat "$WORLD_HOME/data/officers/progress/$DATE.md")
  assert_equals "deep-bug $other|new-deep-ask $other" \
    "$(jq -r '[.start_requests[] | .id + " " + .owner_home] | sort | join("|")' "$file")" \
    'asks naming a scanned second mate home start there'
  assert_not_contains "$digest" 'Owned by another home' 'a scanned home is not routed elsewhere'
  assert_not_contains "$(jq -r '.start_requests[].id' "$file")" 'issue-row' 'a waiting ask matched through Linear never starts the linking row'
  assert_contains "$digest" 'issue-ask - Bug: issue-only crash: waiting (Top of Mind status)' 'the Linear match keeps the waiting reason'
  assert_contains "$digest" 'triage-ask - Fix triage crash: Linear state is not unstarted: triage' 'triage asks show their actual reason'
  assert_not_contains "$digest" 'Done/unknown' 'asks that are not done are never labelled done'
  assert_equals "$(jq -r '.top_of_mind[] | "- " + .' "$file")" \
    "$(sed -n '/^## Top of Mind$/,/^## Ranked/p' "$WORLD_HOME/data/officers/progress/$DATE.md" | grep '^- ')" \
    'the digest lists the JSON dispositions'
  pass 'progress: matched Top of Mind asks keep owner homes and actual reasons'
}

test_finished_merge_ask_row_renders() {
  make_world finished-merge-ask
  cat > "$WORLD_HOME/data/backlog.md" <<'MD'
## Queued

- [ ] merge-run - Merge word for the production run (kind: captain) (hold: merge word) (hold-kind: captain) (pr: https://github.com/example/project/pull/4467)
MD
  printf '{"state":"closed","merged":true}\n' > "$WORLD/pr-4467.json"
  cat > "$WORLD/top-of-mind.json" <<'JSON'
{"rows":[{"id":"merge-run-ask","words":"Merge word for the production run","status":"waiting","work":[],"links":[{"url":"https://github.com/example/project/pull/4467"}]}]}
JSON
  run_progress >/dev/null || fail 'a finished merge ask from Top of Mind broke the run'
  local lane="$WORLD_HOME/data/officers/progress" file="$WORLD_HOME/data/officers/progress/$DATE.json"
  assert_equals 'Done/unknown: linked merge request is completed' \
    "$(jq -r '.excluded[] | select(.id == "merge-run") | .reason' "$file")" 'the finished merge ask is excluded with its reason'
  assert_equals 'null' "$(jq -c '.excluded[] | select(.id == "merge-run") | .tag_source' "$file")" 'every excluded row carries a tag_source'
  [ -s "$lane/$DATE.md" ] || fail 'the Markdown digest was not written'
  pass 'progress: a finished merge ask from Top of Mind renders'
}

test_top_of_mind_failure() {
  make_world top-failure
  stub_sleep
  cat > "$WORLD/top-of-mind.json" <<'JSON'
{"rows":[{"id":"fresh","words":"Repair report","status":"not-started","work":[]}]}
JSON
  run_progress >/dev/null || fail 'initial Top of Mind run failed'
  local file="$WORLD_HOME/data/officers/progress/$DATE.json"
  assert_equals 'fresh' "$(jq -r '.start_requests[0].id' "$file")" 'initial source starts'
  touch "$WORLD/fetch-failure"
  run_progress >/dev/null || fail 'failed fetch should still publish a digest'
  assert_equals '0' "$(jq '.start_requests | length' "$file")" 'failed fetch never reuses stale candidates'
  assert_contains "$(jq -r '.coverage[]' "$file")" 'Top of Mind coverage-incomplete' 'fetch failure names incomplete coverage'
  printf '## Queued\n\n- [ ] independent - Fix independent crash (kind: bug)\n' > "$WORLD_HOME/data/backlog.md"
  run_progress >/dev/null || fail 'independent work run failed'
  assert_equals 'independent' "$(jq -r '.start_requests[0].id' "$file")" 'failed Top of Mind does not block other sources'
  mv "$WORLD/fetch-failure" "$WORLD/fetch-failure.saved"
  printf '{"rows":[{"id":"valid","words":"Repair valid report","status":"not-started","work":[]},{"id":"bad"}]}\n' > "$WORLD/top-of-mind.json"
  run_progress >/dev/null || fail 'malformed Top of Mind should still publish'
  assert_equals 'independent' "$(jq -r '.start_requests[0].id' "$file")" 'malformed payload starts nothing from a partially parsed source'
  assert_equals '1' "$(jq '.start_requests | length' "$file")" 'other work continues after parse failure'
  assert_contains "$(jq -r '.coverage[]' "$file")" 'Top of Mind coverage-incomplete' 'parse failure names incomplete coverage'
  pass 'progress: Top of Mind failure never reuses stale data or blocks other discovery'
}

test_top_of_mind_skips() {
  make_world top-skips
  local file="$WORLD_HOME/data/officers/progress/$DATE.json"
  printf '## Queued\n\n- [ ] export-row - Build export dashboard (linear: PC-97)\n' > "$WORLD_HOME/data/backlog.md"
  python3 -I - "$WORLD" <<'PY'
import json, sys
issue = {'identifier':'PC-97','title':'Build export dashboard','state':'Todo','stateType':'unstarted','priority':0}
json.dump({'ok':True,'data':{'issues':[issue]}},open(sys.argv[1]+'/linear/list.json','w'))
json.dump({'ok':True,'data':{'issue':dict(issue,parent=None,description='')}},open(sys.argv[1]+'/linear/PC-97.json','w'))
PY
  cat > "$WORLD/top-of-mind.json" <<'JSON'
{"rows":[{"id":"ign","words":"Ignore this, its not a big deal","status":"not-started","work":[]},
{"id":"yes","words":"yes","status":"not-started","work":[]},
{"id":"why","words":"Why are we worried about this?","status":"not-started","work":[]},
{"id":"appr","words":"approve PR 5269 at 45c238aa51","status":"not-started","work":[]},
{"id":"fix1","words":"Start fix: a tool agents need is missing: bc","status":"not-started","work":[]},
{"id":"fix2","words":"Start fix: a tool agents need is missing: dig","status":"not-started","work":[]},
{"id":"sur","words":"surgeon weaknesses start now","status":"not-started","work":[]},
{"id":"sur2","words":"Surgeon weaknesses start now","status":"not-started","work":[]},
{"id":"logs","words":"keep every local session log; do NOT let the Bosun trash archived local logs","status":"not-started","work":[]},
{"id":"appr-bare","words":"approved","status":"not-started","work":[]},
{"id":"appr-thanks","words":"Approved, thanks","status":"not-started","work":[]},
{"id":"appr-linear","words":"Approved PC-555","status":"not-started","work":[]},
{"id":"appr-linear-sha","words":"approve PC-123 at 45c238aa51","status":"not-started","work":[]},
{"id":"merge-it","words":"Merge it","status":"not-started","work":[]},
{"id":"appr-join","words":"approve PR 77 for PC-97","status":"not-started","work":[]},
{"id":"imp-skip","words":"Skip flaky e2e retries in CI for PC-1234","status":"not-started","work":[]},
{"id":"imp-drop","words":"Drop the unused Redis cache","status":"not-started","work":[]},
{"id":"imp-do","words":"Do the PC-4321 calculator rework next","status":"not-started","work":[]},
{"id":"imp-merge","words":"Merge the two dashboards into one view","status":"not-started","work":[]},
{"id":"imp-release","words":"Merge release-2 branch into main","status":"not-started","work":[]},
{"id":"imp-gpt","words":"Approve gpt-4 for the summariser","status":"not-started","work":[]}]}
JSON
  run_progress >/dev/null || fail 'skip run failed'
  assert_equals 'imp-gpt logs sur' "$(jq -r '[.start_requests[].id] | sort | join(" ")' "$file")" 'only real asks start, once each'
  local reasons
  reasons="$(jq -r '.excluded[] | .id + "=" + .reason' "$file")"
  assert_contains "$reasons" 'ign=Not a work item: an answer or dismissal' 'a dismissal is skipped'
  assert_contains "$reasons" 'yes=Not a work item: an answer or dismissal' 'a bare yes is skipped'
  assert_contains "$reasons" 'why=Not a work item: a question' 'a question is skipped'
  assert_contains "$reasons" 'appr=Not a new start: an approval or merge word for existing work' 'an unmatched approval is listed, not started'
  assert_contains "$reasons" 'appr-bare=Not a new start: an approval' 'a bare approval reply is listed, not started'
  assert_contains "$reasons" 'appr-thanks=Not a new start: an approval' 'an approval with thanks is listed, not started'
  assert_contains "$reasons" 'appr-linear=Not a new start: an approval' 'an approval naming a Linear issue is listed, not started'
  assert_contains "$reasons" 'appr-linear-sha=Not a new start: an approval' 'an approval naming a Linear issue and SHA is listed, not started'
  assert_contains "$reasons" 'merge-it=Not a new start: an approval' 'a bare merge word is listed, not started'
  assert_contains "$reasons" 'fix1=Routed to the friction lane' 'a Start fix row is routed to the friction lane'
  assert_contains "$reasons" 'fix2=Routed to the friction lane' 'every Start fix row is routed'
  assert_contains "$reasons" 'sur2=Duplicate of another Top of Mind ask' 'a same-run duplicate is skipped'
  local imp
  imp="$(jq -r '.top_of_mind[] | select(startswith("imp-"))' "$file")"
  assert_equals 6 "$(printf '%s\n' "$imp" | grep -c '^imp-')" 'every imperative ask gets a disposition'
  assert_not_contains "$imp" 'Not a work item' 'an imperative is never read as an answer or question'
  assert_not_contains "$imp" 'Not a new start' 'an imperative merge is never read as an approval'
  assert_not_contains "$reasons" 'appr-join=' 'an approval naming linked work joins it instead of being listed'
  assert_not_contains "$(jq -r '.start_requests[].id' "$file")" 'export-row' \
    'an approval never makes the work it joins a Lee-requested start'
  pass 'progress: Top of Mind skips answers, questions, approvals, friction asks and duplicates'
}

test_top_of_mind_false_starts() {
  make_world false-starts
  stub_sleep
  local file="$WORLD_HOME/data/officers/progress/$DATE.json"
  # FLEET-761's case: a backlog row named *-call mentions a Bug-labelled scan fix and inherited its class.
  printf '## Queued\n\n- [ ] ta-rescrub-call - raise the re-scrub call for stored copies after the PC-71 scan fix lands\n- [ ] archive-rescrub - Re-scrub the stored archive copies (kind: security)\n' > "$WORLD_HOME/data/backlog.md"
  linear_items 'PC-71=Scan fix: lone surrogate hides a secret' 'PC-72=Fix the export crash'
  printf '{"PC-71":["Bug"],"PC-72":["Bug"]}\n' > "$WORLD/labels.json"
  cat > "$WORLD/top-of-mind.json" <<'JSON'
{"rows":[
{"id":"keep","words":"(1) Keep it as it is","status":"not-started","kind":"ask","work":[],"links":[],
 "said":[{"words":"(1) Keep it as it is","at":"2026-12-16T20:39:20.000Z","place":"Captain's Log","home":"main"}]},
{"id":"btn-letter","words":"(A) Yes, turn it on (recommended)","status":"not-started","kind":"ask","work":[],"links":[],
 "said":[{"words":"(A) Yes, turn it on (recommended)","at":"2026-12-26T08:00:00.000Z","place":"Captain's Log","home":"main"}]},
{"id":"btn-num","words":"(2) Move prod deploys to our runners","status":"not-started","kind":"ask","work":[],"links":[],
 "said":[{"words":"(2) Move prod deploys to our runners","at":"2026-12-26T08:00:00.000Z","place":"Captain's Log","home":"main"}]},
{"id":"btn-all","words":"Accept all recommendations","status":"not-started","kind":"ask","work":[],"links":[],
 "said":[{"words":"Accept all recommendations","at":"2026-12-26T08:00:00.000Z","place":"Captain's Log","home":"main"}]},
{"id":"btn-appr","words":"(A) Approve PC-72","status":"not-started","kind":"ask","work":[],"links":[],
 "said":[{"words":"(A) Approve PC-72","at":"2026-12-26T08:00:00.000Z","place":"Captain's Log","home":"main"}]},
{"id":"cost","words":"66 gbp for 100 houses is not a sustainable cost","status":"not-started","kind":"ask","work":[],"links":[],
 "said":[{"words":"66 gbp for 100 houses is not a sustainable cost","at":"2026-12-10T07:26:18.000Z","place":"Captain's Log","home":"main"}]},
{"id":"agency","words":"I only said no personal details. I did not say to not keep agency details. Start keeping agency details","status":"not-started","kind":"ask","work":[],"links":[],
 "said":[{"words":"x","at":"2026-12-10T06:56:29.000Z","place":"Captain's Log","home":"main"}]},
{"id":"drain","words":"For this drain, get the open count to 0 before we start anything else. After that resume the SDLC speed suite items","status":"under-way","kind":"ask","work":[],"links":[],
 "said":[{"words":"x","at":"2026-12-05T12:34:00.000Z","place":"chat, relayed by main","home":"slarti"}]},
{"id":"fresh","words":"Add a retry to the export job","status":"not-started","kind":"ask","work":[],"links":[],
 "said":[{"words":"x","at":"2026-12-16T09:00:00.000Z","place":"chat","home":"main"}]},
{"id":"log-appr","words":"Approved PC-72","status":"not-started","kind":"ask","work":[],"links":[],
 "said":[{"words":"Approved PC-72","at":"2026-12-16T10:00:00.000Z","place":"Captain's Log","home":"main"}]},
{"id":"log-stmt","words":"PC-72 crashes the export for every member","status":"not-started","kind":"statement","work":[],"links":[],
 "said":[{"words":"PC-72 crashes the export for every member","at":"2026-12-16T11:00:00.000Z","place":"Captain's Log","home":"main"}]}]}
JSON
  run_progress >/dev/null || fail 'false-start run failed'
  assert_equals 'PC-72 fresh' "$(jq -r '[.start_requests[].id] | sort | join(" ")' "$file")" \
    'only the real open ask and the unrelated Bug start'
  local reasons
  reasons="$(jq -r '.excluded[] | .id + "=" + .reason' "$file")"
  assert_contains "$reasons" 'cost=Not a work item: a reply to a Captain' 'a free-text Captain'"'"'s Log reply is listed, not started'
  assert_contains "$reasons" 'agency=Not a work item: a reply to a Captain' 'a routed free-text Captain'"'"'s Log reply is listed, not started'
  assert_contains "$reasons" 'drain=Already under way' 'an under-way ask never starts'
  assert_contains "$(jq -r '.asks_for_lee[] | .id + "=" + .reason' "$file")" 'ta-rescrub-call=Lee'"'"'s call' \
    'a call row is listed for Lee, not started'
  assert_contains "$(jq -r '.asks_for_lee[] | .id + "=" + .reason' "$file")" 'archive-rescrub=Outside automatic-start authority: re-scrub' \
    'a re-scrub is reserved for Lee, not started'
  local digest
  digest="$(cat "$WORLD_HOME/data/officers/progress/$DATE.md")"
  assert_not_contains "$digest" '(A) Yes, turn it on' 'a lettered button label is in no digest section'
  assert_not_contains "$digest" '(2) Move prod deploys' 'a numbered button label is in no digest section'
  assert_not_contains "$digest" 'Accept all recommendations' 'the accept-all tap is in no digest section'
  assert_not_contains "$digest" '(1) Keep it as it is' 'a numbered button label is in no digest section'
  assert_equals '4' "$(jq -r '.log_replies_dropped' "$file")" 'every dropped button label is counted'
  assert_contains "$digest" "- Captain's Log card replies dropped: 4" 'the digest Coverage names the dropped-reply count'
  local replies
  replies="$(sed -n '/^## Captain'"'"'s Log replies, not started automatically: judge each$/,/^## /p' "$WORLD_HOME/data/officers/progress/$DATE.md")"
  assert_contains "$replies" '- agency: I only said no personal details. I did not say to not keep agency details. Start keeping agency details' \
    'a free-text Captain'"'"'s Log reply that may be a directive is listed for judgement'
  assert_contains "$replies" '- cost: 66 gbp for 100 houses is not a sustainable cost' 'a free-text card reply is listed for judgement'
  assert_not_contains "$replies" 'btn-' 'a button label is not listed for judgement'
  assert_not_contains "$replies" 'fresh' 'a chat ask is not listed as a Captain'"'"'s Log reply'
  assert_contains "$digest" 'Add a retry to the export job' 'a real ask is still in the digest'
  assert_contains "$(jq -r '.start_requests[] | select(.id == "PC-72") | .evidence[]' "$file")" 'Top of Mind: log-appr - Approved PC-72' \
    'a Captain'"'"'s Log approval still joins its work as evidence'
  assert_contains "$(jq -r '.start_requests[] | select(.id == "PC-72") | .evidence[]' "$file")" 'Top of Mind: btn-appr - (A) Approve PC-72' \
    'an approval-worded Captain'"'"'s Log button label still joins its work as evidence and is not dropped'
  assert_not_contains "$replies" 'btn-appr' 'an approval-worded button label is not listed for judgement'
  assert_contains "$(jq -r '.start_requests[] | select(.id == "PC-72") | .evidence[]' "$file")" 'Top of Mind: log-stmt - PC-72 crashes the export for every member' \
    'a Captain'"'"'s Log statement still joins its work as evidence and is not dropped'
  pass 'progress: Top of Mind answers, under-way asks and Lee calls are never starts'
}

test_top_of_mind_kind() {
  make_world top-kind
  local file="$WORLD_HOME/data/officers/progress/$DATE.json"
  cat > "$WORLD/top-of-mind.json" <<'JSON'
{"rows":[{"id":"pillow","words":"Still waiting for permission from Pillow Partners","status":"not-started","kind":"statement","work":[]},
{"id":"promo","words":"any promotion-blocking test should be deemed as serious as just about anything","status":"not-started","kind":"ask","work":[]},
{"id":"legacy","words":"Fix the legacy export crash","status":"not-started","work":[]}]}
JSON
  run_progress >/dev/null || fail 'kind run failed'
  assert_equals 'legacy promo' "$(jq -r '[.start_requests[].id] | sort | join(" ")' "$file")" 'asks and rows without kind start; statements do not'
  printf '{"rows":[{"id":"bad","words":"Repair report","status":"not-started","kind":"maybe","work":[]}]}\n' > "$WORLD/top-of-mind.json"
  run_progress >/dev/null || fail 'invalid kind run failed'
  assert_equals '0' "$(jq '.start_requests | length' "$file")" 'an invalid kind rejects the source'
  assert_contains "$(jq -r '.coverage[]' "$file")" 'Top of Mind coverage-incomplete' 'invalid kind names incomplete coverage'
  printf '## Queued\n\n- [ ] pillow-row - Pillow Partners integration\n' > "$WORLD_HOME/data/backlog.md"
  python3 -I - "$WORLD" <<'PY'
import json, sys
root = sys.argv[1]
issue = {'identifier':'PC-97','title':'Integrate Pillow feed','state':'Todo','stateType':'unstarted','priority':0}
json.dump({'ok':True,'data':{'issues':[issue]}},open(root+'/linear/list.json','w'))
json.dump({'ok':True,'data':{'issue':dict(issue,parent=None,description='')}},open(root+'/linear/PC-97.json','w'))
PY
  cat > "$WORLD/top-of-mind.json" <<'JSON'
{"rows":[{"id":"pillow","words":"Still waiting for permission from Pillow Partners","status":"not-started","kind":"statement",
 "work":[{"home":"main","title":"Pillow Partners integration","status":"not-started"}],"links":[{"url":"https://linear.app/example/issue/PC-97"}]}]}
JSON
  run_progress >/dev/null || fail 'matched statement run failed'
  assert_equals '0' "$(jq '.start_requests | length' "$file")" 'a matched statement lends no authority to existing work'
  assert_equals '2' "$(jq '.unclassified' "$file")" 'work a statement names stays unauthorised'
  pass 'progress: only Top of Mind asks start work'
}

test_linear_cursor_reads_only_changes
test_linear_labels_classify_starts
test_linear_reads_survive_one_bad_root
test_open_pr_discovery_is_per_repo
test_declined_requests_are_not_resent
test_start_home_decline_is_not_resent
test_unanswered_start_request_is_reported_until_an_outcome_is_recorded
test_unanswered_ignores_requests_it_cannot_read_and_this_homes_own
test_remote_outcomes_are_read_over_ssh_and_an_unreadable_home_claims_nothing
test_legacy_declined_reply_counts_as_an_outcome
test_declined_filler_is_not_resent
test_request_ids_are_stable_across_days
test_every_unexpired_decline_of_an_item_counts
test_outcome_declines_count_when_the_reply_does_not_show_them
test_repeating_the_same_decline_on_a_later_day_renews_it
test_remote_decline_is_read_over_ssh
test_start_home_routes_requests_by_project
test_non_work_and_duplicates_are_dropped_and_reported
test_top_of_mind_start
test_top_of_mind_kind
test_top_of_mind_skips
test_top_of_mind_false_starts
test_top_of_mind_dispositions
test_top_of_mind_matched_dispositions
test_top_of_mind_failure
test_finished_merge_ask_row_renders
test_backlog_asks_require_a_request
test_progress_reads_several_teams() {
  make_world teams
  stub_sleep
  sed -i 's#team: PC;#team: PC,FLEET; writes: linear;#' "$WORLD_HOME/data/officers.md"
  linear_items 'PC-81=Bug: app crash' 'FLEET-5=Bug: officer digest drops a line'
  printf '{}\n' > "$WORLD/labels.json"
  local file="$WORLD_HOME/data/officers/progress/$DATE.json"
  run_progress >/dev/null 2>&1 || fail 'a progress officer with team PC,FLEET must publish state'
  assert_contains "$(cat "$WORLD/calls")" 'issue list --team PC ' 'team PC is listed'
  assert_contains "$(cat "$WORLD/calls")" 'issue list --team FLEET ' 'team FLEET is listed'
  assert_not_contains "$(cat "$WORLD/calls")" 'PC,FLEET' 'no Linear call gets the joined team list'
  assert_contains "$(jq -r '[.start_requests[].id] | join(" ")' "$file")" 'FLEET-5' 'an unstarted FLEET item enters discovery'
  assert_contains "$(jq -r '[.start_requests[].id] | join(" ")' "$file")" 'PC-81' 'the PC item still enters discovery'
  assert_equals 'FLEET PC' "$(sed 's/ auth=.*//' "$WORLD/graphql-calls" | jq -r '.team' | sort -u | tr '\n' ' ' | sed 's/ $//')" 'the label read covers both teams'
  sed -i 's#team: PC,FLEET;#team: FLEET,PC;#' "$WORLD_HOME/data/officers.md"
  local out
  out=$(run_progress 2>&1 || true)
  assert_contains "$out" 'team PC only' 'a team list that does not start with PC is refused'
  sed -i 's#team: FLEET,PC; writes: linear;#team: FLEET,PC;#' "$WORLD_HOME/data/officers.md"
  out=$(run_progress 2>&1 || true)
  assert_contains "$out" 'team PC only' 'a misordered team list is refused at the default writes: none'
  pass 'progress: team PC,FLEET reads both teams and the registry accepts it'
}

test_ancestor_asks_hold_only_routed_asks
test_linear_rate_limit_recovers
test_merge_ask_pr_state
test_merged_pr_asks_follow_effective_class
test_github_reads_respect_deadline
test_open_pr_listing_failures
test_work_items_under_one_issue_get_distinct_ids
test_page_ids_ignore_sibling_count
test_legacy_page_ids_carry_over
test_review_words_and_explicit_asks
test_partial_coverage_starts
test_linear_pagination
test_linear_rate_limit
test_linear_page_cap
test_linear_child_cap
test_start_candidate_checks
test_start_check_budget
test_backlog_discovery
test_linear_trees_and_exclusions
test_filler_and_failure_coverage
test_home_status_and_boundary
test_linear_free_text_source
test_linear_block_and_model_boundary
test_state_schema_and_idempotence
test_executable_start_requests
test_start_home_routes_project_less_asks_by_scope
test_officer_filed_items_are_triaged
test_triage_ignores_a_lee_assignment_that_a_linked_pr_made
test_triage_holds_a_lee_item_when_the_linked_pr_read_is_rate_limited
test_paused_triage_sends_no_linked_pr_read
test_triage_counts_only_a_github_pr_link_for_lee
test_triage_writes_need_linear_and_a_rubric
test_remote_home_and_missing_home
test_fleet_app_page_schema
test_progress_reads_several_teams
