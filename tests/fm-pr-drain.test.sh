#!/usr/bin/env bash
# Behavior tests for bin/fm-pr-drain.py (the open-PR drain state of a project's GitHub repository) and the
# brief text bin/fm-brief.sh writes from it. A fake gh on PATH answers `gh pr list --state open` from
# open.json and `--state closed` from closed.json, so each case drives a PR timeline with no network.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
assert_match() { printf '%s' "$1" | grep -Eq -- "$2" || fail "${3:-no match}: wanted /$2/ in: $1"; }

TMP_ROOT=$(fm_test_tmproot fm-pr-drain)
DRAIN="$ROOT/bin/fm-pr-drain.py"
FAKEBIN=$(fm_fakebin "$TMP_ROOT")
GHDATA="$TMP_ROOT/gh"
mkdir -p "$GHDATA"
cat > "$FAKEBIN/gh" <<'SH'
#!/usr/bin/env bash
[ -z "${FAKE_GH_FAIL:-}" ] || { echo "HTTP 502: bad gateway" >&2; exit 1; }
# Each repository label is its own record: fm-pr-drain (the drain record) in label.json, any other label in label-<name>.json.
label_file() { if [ "$1" = fm-pr-drain ]; then echo "$FAKE_GH_DATA/label.json"; else echo "$FAKE_GH_DATA/label-$1.json"; fi; }
if [ "${1:-}" = api ] && [ "${2#repos/}" != "${2:-}" ]; then
  # The drain record, the repository label fm-pr-drain, which GitHub (here label.json) holds for every machine.
  case ${FAKE_GH_LABEL_FAIL:-} in
    '') ;;
    403) echo "HTTP 403: Resource not accessible by personal access token" >&2; exit 1 ;;
    *) echo "HTTP 502: bad gateway" >&2; exit 1 ;;
  esac
  file=$(label_file "${2##*/}")
  [ -e "$file" ] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
  cat "$file"
  exit 0
fi
if [ "${1:-} ${2:-}" = "label create" ]; then
  [ -z "${FAKE_GH_LABEL_WRITE_FAIL:-}" ] || { echo "HTTP 403: Resource not accessible by integration" >&2; exit 1; }
  name=$3 description=
  while [ $# -gt 0 ]; do case $1 in --description) description=$2 ;; esac; shift; done
  python3 -I -c 'import json, sys; json.dump({"name": sys.argv[1], "description": sys.argv[2]}, open(sys.argv[3], "w"))' \
    "$name" "$description" "$(label_file "$name")"
  exit 0
fi
if [ "${1:-}" = api ]; then
  # `gh api graphql` for branches-ahead: refs.json is the first page; a page asked for with after=<cursor> is refs-<cursor>.json.
  page=refs
  for arg in "$@"; do case $arg in after=*) page=refs-${arg#after=} ;; esac; done
  cat "$FAKE_GH_DATA/$page.json"
  exit 0
fi
state= limit=30 search= fields=
while [ $# -gt 0 ]; do
  case $1 in --state) state=$2 ;; --limit) limit=$2 ;; --search) search=1 ;; --json) fields=$2 ;; esac
  shift
done
# GitHub's search API returns at most 1000 results, whatever --limit asks for.
[ -z "$search" ] || [ "$limit" -le 1000 ] || limit=1000
# Like real gh, return only the fields named in --json.
python3 -I -c 'import json, sys
keep = sys.argv[3].split(",")
print(json.dumps([{k: v for k, v in pr.items() if k in keep} for pr in json.load(open(sys.argv[1]))[:int(sys.argv[2])]]))' \
  "$FAKE_GH_DATA/$state.json" "$limit" "$fields"
SH
chmod +x "$FAKEBIN/gh"
export FAKE_GH_DATA="$GHDATA" PATH="$FAKEBIN:$PATH"

PROJECT="$TMP_ROOT/project"
fm_git_init_commit "$PROJECT"
git -C "$PROJECT" remote add origin git@github.com:o/r.git

# timeline <open-created-hours-ago...> -- <closed created:closed hours-ago...>
timeline() {
  python3 -I - "$GHDATA" "$@" <<'PY'
import json, sys, time
def iso(hours):
    return time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime(time.time() - float(hours) * 3600))
out, args = sys.argv[1], sys.argv[2:]
cut = args.index('--')
json.dump([{'createdAt': iso(h)} for h in args[:cut]], open(out + '/open.json', 'w'))
json.dump([{'createdAt': iso(c), 'closedAt': iso(d)} for c, d in (a.split(':') for a in args[cut + 1:])],
          open(out + '/closed.json', 'w'))
PY
}

# A peak of 24 PRs opened 10 hours ago, of which all but <open> closed an hour ago.
peak_then() {  # <open>
  local args=() i
  for ((i = 0; i < $1; i++)); do args+=(10); done
  args+=(--)
  for ((i = $1; i < 24; i++)); do args+=(10:1); done
  timeline "${args[@]}"
}

test_non_github_origin_is_not_applicable() {
  local other="$TMP_ROOT/other"
  fm_git_init_commit "$other"
  git -C "$other" remote add origin "file://$TMP_ROOT/nowhere.git"
  assert_equals "none" "$(FAKE_GH_FAIL=1 "$DRAIN" state "$other")" "a non-GitHub origin was queried"
  pass "a clone whose origin is not on github.com is outside the rule"
}

test_classes_are_validated() {
  local value
  for value in cve security sdlc-fix brittle-test gate-speed lee-explicit restack red-gate-fix returned-pr-fix review; do
    "$DRAIN" class "$value" || fail "$value was not accepted as a drain class"
  done
  "$DRAIN" class production-outage || fail "production-outage was not accepted as a declaration"
  "$DRAIN" class feature && fail "an unknown drain class was accepted"
  pass "every exemption class and landing job is accepted and nothing else"
}

brief() {  # <id> <mode> <args...>
  local id=$1 mode=$2
  shift 2
  FM_HOME="$TMP_ROOT/home" "$ROOT/bin/fm-brief.sh" "$id" r --mode "$mode" --project "$PROJECT" "$@" >"$TMP_ROOT/brief.out" 2>&1
}

# The PR drain check line a brief hands its worker, or nothing.
drain_check() {  # <id>
  # shellcheck disable=SC2016 # literal backticks, not an expansion
  sed -n 's/^PR drain check: .*run `\([^`]*\)` from your worktree\.$/\1/p' "$TMP_ROOT/home/data/$1/brief.md"
}

test_brief_tells_workers_to_check_drain_before_a_pr() {
  local home="$TMP_ROOT/home" id check
  mkdir -p "$home/data"
  peak_then 0
  for id in calm-nm:no-mistakes calm-direct:direct-PR; do
    brief "${id%%:*}" "${id#*:}" || fail "the ${id#*:} brief did not scaffold: $(cat "$TMP_ROOT/brief.out")"
    check=$(drain_check "${id%%:*}")
    [ -n "$check" ] || fail "a ${id#*:} brief written outside drain has no PR drain check"
    assert_grep "If your branch already has an open pull request, skip this check and finish through the Definition of done, /no-mistakes included." \
      "$home/data/${id%%:*}/brief.md" "the ${id#*:} drain check does not spare a branch that already has a pull request"
    assert_no_regex "^# PR drain$" "$home/data/${id%%:*}/brief.md" "a brief written outside drain has a PR drain section"
  done
  # The command the brief hands the worker reads the live state from the worktree.
  peak_then 8
  assert_equals "on o/r 8" "$(cd "$PROJECT" && FM_HOME="$home" eval "$check")" "the brief's drain check did not read the live drain"
  peak_then 0
  assert_equals "off o/r 0" "$(cd "$PROJECT" && FM_HOME="$home" eval "$check")" "the brief's drain check did not see the drain end"
  brief local local-only || fail "the local-only brief did not scaffold"
  assert_no_grep "PR drain" "$home/data/local/brief.md" "a local-only brief mentions the PR drain"
  peak_then 8
  brief drained no-mistakes || fail "the drained brief did not scaffold"
  grep -qx "# PR drain" "$home/data/drained/brief.md" || fail "a brief written in drain has no PR drain section"
  assert_grep "it takes no new pull requests until its eligible open PRs are 6 or fewer." "$home/data/drained/brief.md" \
    "the drained brief does not name the lift point of 6 or fewer (FLEET-570)"
  [ -n "$(drain_check drained)" ] || fail "a brief written in drain has no PR drain check"
  assert_grep "A PR drain holds pull request openings, never ship starts: build and test as usual" "$home/data/drained/brief.md" \
    "the drained brief does not say the ship builds as usual and only its PR opening is held"
  for id in sdlc-fix brittle-test gate-speed restack red-gate-fix returned-pr-fix review; do
    brief "x-$id" no-mistakes --pr-drain "$id" || fail "the $id brief did not scaffold"
    assert_no_grep "PR drain check" "$home/data/x-$id/brief.md" "a $id brief was told to check the drain"
    assert_no_regex "^# PR drain$" "$home/data/x-$id/brief.md" "a $id brief in drain was told not to open a PR"
    assert_grep "PR drain: $id" "$home/data/x-$id/brief.md" "--pr-drain did not record $id"
  done
  # A product bug fix has no exempt class: Lee, main chat, 2026-12-04T09:30:41Z, "let's not mean a bug fix in Property Compass".
  "$DRAIN" class bug && fail "bug was accepted as a drain exemption class"
  brief x-cve no-mistakes --pr-drain cve && fail "a cve brief with no --linear was scaffolded"
  assert_grep "needs --linear" "$TMP_ROOT/brief.out" "the cve refusal did not name --linear"
  brief x-cve no-mistakes --pr-drain cve --linear PC-5174 || fail "a cve brief with --linear did not scaffold: $(cat "$TMP_ROOT/brief.out")"
  assert_no_regex "^# PR drain$" "$home/data/x-cve/brief.md" "a cve brief in drain was told not to open a PR"
  brief x-bug no-mistakes --pr-drain bug && fail "a bug fix was given a drain exemption"
  brief x-bugfix no-mistakes || fail "the unclassed brief did not scaffold"
  [ -n "$(drain_check x-bugfix)" ] || fail "a product bug-fix brief at 8 or more open PRs carries no drain check"
  # production-outage only skips the CI-slots cap: the drain still holds its PR (fleet rules v39 and section 3).
  "$DRAIN" slots-class production-outage || fail "production-outage did not pass slots-class"
  brief x-outage no-mistakes --pr-drain production-outage || fail "the production-outage brief did not scaffold"
  grep -qx "# PR drain" "$home/data/x-outage/brief.md" || fail "a production-outage brief in drain has no PR drain section, so the drain would not hold it"
  [ -n "$(drain_check x-outage)" ] || fail "a production-outage brief in drain has no PR drain check"
  peak_then 0
  brief calm-outage no-mistakes --pr-drain production-outage || fail "the production-outage brief outside drain did not scaffold"
  [ -n "$(drain_check calm-outage)" ] || fail "a production-outage brief written outside drain has no PR drain check, so a later drain would not hold its PR"
  brief calm-sdlc no-mistakes --pr-drain sdlc-fix || fail "the sdlc-fix brief outside drain did not scaffold"
  [ -z "$(drain_check calm-sdlc)" ] || fail "an exempt sdlc-fix brief written outside drain was given a PR drain check"
  peak_then 8
  # wolverine, lee-research, officer and scheduled are no longer drain exemptions (fleet rules v39).
  for value in wolverine lee-research officer scheduled; do
    "$DRAIN" class "$value" && fail "$value was accepted as a drain declaration"
    brief "x-$value" no-mistakes --pr-drain "$value" && fail "a $value brief was given a drain exemption"
  done
  brief bad no-mistakes --pr-drain feature && fail "an unknown --pr-drain class was accepted"
  FM_HOME="$home" "$ROOT/bin/fm-brief.sh" scouted r --scout --pr-drain cve >/dev/null 2>&1 &&
    fail "--pr-drain was accepted on a scout"
  pass "PR-opening briefs carry a live drain check, landing jobs and cve skip it, and --pr-drain is validated"
}

# shellcheck source=bin/fm-brief-heading-lib.sh
. "$ROOT/bin/fm-brief-heading-lib.sh"

# A brief file whose `## Captain's intent` section holds the given lines.
intent_brief() {  # <name> <intent-line>...
  local file="$TMP_ROOT/intent-$1.md"
  shift
  { printf '# Task\n## Captain'"'"'s intent\n'; printf '%s\n' "$@"; printf '\n## Firstmate spec\nLee (x, 2026-11-16T18:19:06Z): "outside the section"\n'; } >"$file"
  printf '%s' "$file"
}

# Run the evidence check on a brief the way bin/fm-spawn.sh does.
brief_evidence() {  # <brief-file>
  fm_brief_task_heading_body "$1" "## Captain's intent" | "$DRAIN" evidence
}

test_lee_explicit_evidence_needs_a_quote_and_a_timestamp() {
  local file
  file=$(intent_brief same 'Lee (main chat, 2026-11-16T18:19:06Z): "build the gate"')
  brief_evidence "$file" 2>/dev/null || fail "a quote with a timestamp on its line was refused"
  file=$(intent_brief prev 'Lee, main chat 2026-11-16T18:19:06Z:' '"build the gate"')
  brief_evidence "$file" 2>/dev/null || fail "a quote with a timestamp on the line before was refused"
  file=$(intent_brief noquote 'Lee (main chat, 2026-11-16T18:19:06Z): build the gate')
  brief_evidence "$file" 2>"$TMP_ROOT/err" && fail "a brief with no quote was accepted"
  assert_grep "double-quoted" "$TMP_ROOT/err" "the refusal did not name the missing quote"
  file=$(intent_brief nostamp 'Lee (main chat): "build the gate"')
  brief_evidence "$file" 2>"$TMP_ROOT/err" && fail "a brief with no timestamp was accepted"
  assert_grep "timestamp" "$TMP_ROOT/err" "the refusal did not name the missing timestamp"
  file=$(intent_brief far '2026-11-16T18:19:06Z' 'context' 'Lee: "build the gate"')
  brief_evidence "$file" 2>/dev/null && fail "a timestamp two lines before the quote was accepted"
  file=$(intent_brief fenced 'Lee pasted:' '```sh' '# rerun the gate' 'make gate' '```' 'Lee (main chat, 2026-11-16T18:19:06Z): "build the gate"')
  brief_evidence "$file" 2>/dev/null || fail "a quote after a fenced block with a # comment was refused"
  file="$TMP_ROOT/intent-outside.md"
  printf '# Task\n## Captain'"'"'s intent\nbuild the gate\n\n# Notes\n## Captain'"'"'s intent\nLee (x, 2026-11-16T18:19:06Z): "outside the task"\n' >"$file"
  brief_evidence "$file" 2>/dev/null && fail "a quote under a second intent heading outside # Task was accepted"
  pass "lee-explicit evidence needs a quoted instruction and a UTC timestamp in the captain's intent, and names what is missing"
}

# A stub Linear reader: prints the JSON in $FAKE_LINEAR_JSON, or fails when FAKE_LINEAR_FAIL is set.
cat > "$TMP_ROOT/linear-reader" <<'SH'
#!/usr/bin/env bash
[ -z "${FAKE_LINEAR_FAIL:-}" ] || { echo "Linear request failed: boom" >&2; exit 1; }
printf '%s' "$FAKE_LINEAR_JSON"
SH
chmod +x "$TMP_ROOT/linear-reader"

security_check() {  # <item> <json>
  FM_PR_DRAIN_LINEAR_READER="$TMP_ROOT/linear-reader" FAKE_LINEAR_JSON=$2 "$DRAIN" security "$1" 2>"$TMP_ROOT/err"
}

test_security_needs_the_label_and_urgent_or_high_priority() {
  security_check PC-5174 '{"priority": 1, "labels": ["Bug", "agent", "Security"]}' || fail "an Urgent item labelled Security was refused"
  security_check PC-5174 '{"priority": 2, "labels": ["security"]}' || fail "a High item labelled security was refused"
  security_check PC-5174 '{"priority": 1, "labels": ["Bug", "agent"]}' && fail "an item with no security label was accepted"
  assert_grep "PC-5174" "$TMP_ROOT/err" "the refusal did not name the item"
  assert_grep "label \`security\`" "$TMP_ROOT/err" "the refusal did not name the missing label"
  security_check PC-5174 '{"priority": 3, "labels": ["security"]}' && fail "a Medium item was accepted"
  assert_grep "priority Urgent or High" "$TMP_ROOT/err" "the refusal did not name the priority"
  security_check PC-5174 '{"priority": 4, "labels": ["security"]}' && fail "a Low item was accepted"
  security_check PC-5174 '{"priority": 0, "labels": ["security"]}' && fail "an item with no priority was accepted"
  security_check PC-5174 '{"priority": 1, "labels": ["security-review"]}' && fail "a similarly named label was accepted"
  security_check PC-5174 'not json' && fail "an unreadable answer was accepted"
  FAKE_LINEAR_FAIL=1 security_check PC-5174 '' && fail "an unreadable Linear was accepted"
  assert_grep "readable Linear item" "$TMP_ROOT/err" "the refusal did not say Linear could not be read"
  security_check 'PC-5174; x' '{"priority": 1, "labels": ["security"]}' && fail "a malformed item id was accepted"
  FM_PR_DRAIN_LINEAR_READER="$TMP_ROOT/nowhere" "$DRAIN" security PC-1 2>/dev/null && fail "a missing reader was accepted"
  pass "security needs the label (any case) and Urgent or High priority, and names what is missing or unreadable"
}

test_security_reads_linear_graphql_without_echoing_the_credential() {
  local server="$TMP_ROOT/linear-server.py" port token='Bearer lin_api_test_SECRET_9f3c' answer
  cat > "$FAKEBIN/linear-token" <<SH
#!/usr/bin/env bash
[ "\$*" = "header --print-to-pipe" ] || exit 2
printf '%s\n' '$token'
SH
  chmod +x "$FAKEBIN/linear-token"
  cat > "$server" <<'SERVER'
import http.server, json, os, sys
root = sys.argv[1]
class Handler(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        with open(f'{root}/linear-request.json', 'w') as f:
            json.dump({'authorization': self.headers.get('Authorization'), 'body': body}, f)
        with open(f'{root}/linear-answer') as f:
            status, answer = f.read().split('\n', 1)
        self.send_response(int(status))
        self.send_header('Content-Type', 'application/json')
        self.end_headers()
        self.wfile.write(answer.encode())
    def log_message(self, *args):
        pass
server = http.server.HTTPServer(('127.0.0.1', 0), Handler)
with open(f'{root}/linear-port.tmp', 'w') as f:
    f.write(str(server.server_port))
os.rename(f'{root}/linear-port.tmp', f'{root}/linear-port')
server.serve_forever()
SERVER
  python3 -I "$server" "$TMP_ROOT" >/dev/null 2>&1 &
  LINEAR_SERVER_PID=$!
  trap 'kill "$LINEAR_SERVER_PID" 2>/dev/null; fm_test_cleanup' EXIT
  for _ in $(seq 50); do [ -s "$TMP_ROOT/linear-port" ] && break; sleep 0.1; done
  port=$(cat "$TMP_ROOT/linear-port") || fail "the stub Linear server did not start"
  live() {  # <status> <answer>
    printf '%s\n%s' "$1" "$2" > "$TMP_ROOT/linear-answer"
    FM_PR_DRAIN_LINEAR_URL="http://127.0.0.1:$port/graphql" "$DRAIN" security PC-5174 2>"$TMP_ROOT/err"
  }
  live 200 '{"data":{"issue":{"identifier":"PC-5174","priority":1,"labels":{"nodes":[{"name":"Bug"},{"name":"agent"},{"name":"security"}]}}}}' ||
    fail "an Urgent item labelled security was refused over GraphQL: $(cat "$TMP_ROOT/err")"
  python3 -I -c 'import json, sys
r = json.load(open(sys.argv[1]))
assert r["authorization"] == sys.argv[2], "the linear-token header was not sent"
assert r["body"]["variables"] == {"id": "PC-5174"}, r["body"]["variables"]' "$TMP_ROOT/linear-request.json" "$token" ||
    fail "the GraphQL request did not carry the credential and the item id"
  live 200 '{"data":{"issue":{"identifier":"PC-5174","priority":3,"labels":{"nodes":[{"name":"security"}]}}}}' &&
    fail "a Medium item was accepted over GraphQL"
  assert_grep "priority Urgent or High" "$TMP_ROOT/err" "the GraphQL refusal did not name the priority"
  for answer in '{"data":{"issue":null}}' '{"data":null,"errors":[{"message":"Entity not found"}]}' 'not json'; do
    live 200 "$answer" && fail "an unusable GraphQL answer was accepted: $answer"
    assert_grep "readable Linear item" "$TMP_ROOT/err" "the refusal did not say Linear was unreadable for: $answer"
    assert_no_grep "SECRET" "$TMP_ROOT/err" "the credential reached stderr for: $answer"
  done
  live 401 '{"errors":[{"message":"Authentication required, got Bearer lin_api_test_SECRET_9f3c"}]}' &&
    fail "a refused GraphQL read was accepted"
  assert_grep "readable Linear item" "$TMP_ROOT/err" "the 401 refusal did not say Linear was unreadable"
  assert_no_grep "SECRET" "$TMP_ROOT/err" "the credential reached stderr on a 401"
  kill "$LINEAR_SERVER_PID"
  trap fm_test_cleanup EXIT
  printf '#!/usr/bin/env bash\nexit 1\n' > "$FAKEBIN/linear-token"
  live 200 '' && fail "a security item was accepted with no Linear credential"
  assert_grep "readable Linear item" "$TMP_ROOT/err" "a missing credential did not refuse as unreadable"
  pass "security reads the item over Linear GraphQL with the linear-token header, refuses null, errors, non-JSON and 401 answers, and never echoes the credential"
}

test_security_brief_needs_a_linear_item() {
  local home="$TMP_ROOT/home"
  mkdir -p "$home/data"
  peak_then 0
  brief sec-none no-mistakes --pr-drain security && fail "a security brief with no --linear was scaffolded"
  assert_grep "needs --linear" "$TMP_ROOT/brief.out" "the refusal did not name --linear"
  cat > "$FAKEBIN/linear-axi" <<'STUB'
#!/usr/bin/env bash
printf 'issue:\n  identifier: %s\n  description: "Acceptance:\\n- fixed"\n' "$3"
STUB
  chmod +x "$FAKEBIN/linear-axi"
  peak_then 7
  brief sec-ok no-mistakes --pr-drain security --linear PC-5174 || fail "a security brief with --linear did not scaffold: $(cat "$TMP_ROOT/brief.out")"
  assert_grep "PR drain: security" "$home/data/sec-ok/brief.md" "--pr-drain did not record security"
  assert_no_grep "PR drain check" "$home/data/sec-ok/brief.md" "a security brief was told to check the drain"
  assert_no_regex "^# PR drain$" "$home/data/sec-ok/brief.md" "a security brief in drain was told not to open a PR"
  pass "a security brief refuses to scaffold without --linear and skips the drain wording with it"
}

test_open_count_reads_one_repository() {
  local other="$TMP_ROOT/other-open"
  timeline 1 2 3 --
  assert_equals "open o/r 3" "$("$DRAIN" open "$PROJECT")" "the open PR count was not read"
  peak_then 0
  assert_equals "open o/r 0" "$("$DRAIN" open "$PROJECT")" "an empty repository did not read as 0 open PRs"
  assert_contains "$(FAKE_GH_FAIL=1 "$DRAIN" open "$PROJECT")" "unknown o/r GitHub unreadable: HTTP 502" "an unreadable GitHub was not reported"
  fm_git_init_commit "$other"
  git -C "$other" remote add origin "file://$TMP_ROOT/nowhere.git"
  assert_equals "none" "$(FAKE_GH_FAIL=1 "$DRAIN" open "$other")" "a non-GitHub origin was queried"
  pass "open prints the open PR count, unknown when GitHub is unreadable, and none off github.com"
}

# A project's open PRs as GitHub reports them: <ready> ready ones numbered 1.., then <drafts> drafts.
open_prs() {  # <ready> <drafts> [<promotion>]: the last <promotion> ready PRs come from the head branch staging
  python3 -I -c 'import json, sys
ready, drafts, promo = int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4])
json.dump([{"createdAt": "2026-11-01T00:00:00Z", "isDraft": n > ready, "url": f"https://github.com/o/r/pull/{n}",
            "headRefName": "staging" if ready - promo < n <= ready else f"fm/b{n}"}
           for n in range(1, ready + drafts + 1)], open(sys.argv[1], "w"))' "$GHDATA/open.json" "$1" "$2" "${3:-0}"
}

test_open_leaves_drafts_out_of_the_count() {
  peak_then 5
  open_prs 2 3
  assert_equals "open o/r 2" "$("$DRAIN" open "$PROJECT")" "drafts were counted in the open PR count"
  assert_contains "$("$DRAIN" state "$PROJECT")" " 2" "state counted drafts in the eligible count"
  timeline 1 2 --
  assert_equals "open o/r 2" "$("$DRAIN" open "$PROJECT")" "a PR with no isDraft field was not counted as ready"
  pass "open leaves drafts out of the count, and state leaves them out of the eligible count"
}

GATE_HOME="$TMP_ROOT/gate-home"
mkdir -p "$GATE_HOME/config" "$GATE_HOME/state" "$GATE_HOME/data"
printf '%s\n' r > "$GATE_HOME/config/pr-drain-projects"
gate() {  # prints the verdict line for project r
  FM_HOME="$GATE_HOME" "$DRAIN" gate "$PROJECT" r
}

gate_for() {  # <task> [<project name>]: the verdict line for a task, against the fixed-count open.json
  FM_HOME="$GATE_HOME" "$DRAIN" gate "$PROJECT" "${2:-r}" "$1"
}
declare_class() {  # <task> <class>: a brief that declares the PR drain class, as bin/fm-brief.sh --pr-drain writes it
  mkdir -p "$GATE_HOME/data/$1"
  printf '%s\n' '# Setup' "PR drain: $2" > "$GATE_HOME/data/$1/brief.md"
}

test_gate_holds_a_non_exempt_pr_opening_only_while_the_drain_is_on() {
  # Fleet rules section 3: while the drain is on it stops every new non-fix pull request; only SDLC fixes, drain-rate work,
  # landing work and high or critical security fixes still open. The hold is the drain's own count (8 on, 6 off), never the
  # open-PR cap that cc2be422 removed, and it reads no CI slots or retired cap file.
  local class
  rm -f "$GATE_HOME/config/ci-slots" "$GATE_HOME/config/pr-freeze" "$GATE_HOME/state/"*.no-pr "$GATE_HOME/state/"*.meta
  rm -rf "${GATE_HOME:?}/data/"*
  mkdir -p "$GATE_HOME/data/plain"
  printf '%s\n' '# Setup' > "$GATE_HOME/data/plain/brief.md"
  open_prs 3 0
  assert_equals "open o/r" "$(gate_for plain)" "3 eligible PRs held a PR opening"
  open_prs 7 0
  assert_equals "open o/r" "$(gate_for plain)" "7 eligible PRs, never in drain, held a PR opening"
  open_prs 8 0
  assert_contains "$(gate_for plain)" "hold PR drain: o/r has 8 eligible open PRs" "a task with no class opened while the drain was on"
  assert_contains "$(gate_for nobrief)" "hold PR drain:" "a task with no brief opened while the drain was on"
  assert_contains "$(FM_HOME="$GATE_HOME" "$DRAIN" gate "$PROJECT" r)" "hold PR drain:" "a gate with no task id opened while the drain was on"
  FM_HOME="$GATE_HOME" "$DRAIN" gate "$PROJECT" r plain >/dev/null && fail "the drain hold exited 0"
  open_prs 40 0
  assert_contains "$(gate_for plain)" "hold PR drain: o/r has 40 eligible open PRs" "the hold did not follow the count"
  for class in cve security sdlc-fix brittle-test gate-speed restack red-gate-fix returned-pr-fix review; do
    declare_class "t-$class" "$class"
    assert_equals "open o/r" "$(gate_for "t-$class")" "the exempt class $class was held while the drain was on"
  done
  # lee-explicit skips the CI-slots and branch caps, not the drain (fleet rules section 3).
  declare_class t-lee lee-explicit
  assert_contains "$(gate_for t-lee)" "hold PR drain:" "lee-explicit opened while the drain was on"
  declare_class t-outage production-outage
  assert_contains "$(gate_for t-outage)" "hold PR drain:" "production-outage opened while the drain was on (fleet rules v39: the drain still holds it)"
  declare_class t-bogus product-fix
  assert_contains "$(gate_for t-bogus)" "hold PR drain:" "an unrecognised class opened while the drain was on"
  # A security or cve class that spawn could not prove carries pr_drain_unexempt=1 and is held like any ship.
  declare_class t-unproven security
  printf '%s\n' 'kind=ship' 'pr_drain_unexempt=1' > "$GATE_HOME/state/t-unproven.meta"
  assert_contains "$(gate_for t-unproven)" "hold PR drain:" "an unproven security class opened while the drain was on"
  mkdir -p "$GATE_HOME/data/t-wording"
  printf '%s\n' '# Task' 'This is an sdlc-fix and a brittle-test fix.' > "$GATE_HOME/data/t-wording/brief.md"
  assert_contains "$(gate_for t-wording)" "hold PR drain:" "a class named only in free text opened"
  open_prs 6 0
  assert_equals "open o/r" "$(gate_for t-lee)" "lee-explicit was held with the drain off"
  open_prs 8 0
  assert_contains "$(gate_for t-lee)" "hold PR drain:" "lee-explicit opened when the drain came back on"
  # Between the bounds the drain keeps its side: 7 after 8 still holds, 6 lifts it.
  open_prs 7 0
  assert_contains "$(gate_for plain)" "hold PR drain:" "7 eligible PRs lifted the drain before the lift point"
  open_prs 6 0
  assert_equals "open o/r" "$(gate_for plain)" "6 eligible PRs still held after the lift point"
  # Another project (one the drain does not list), a non-GitHub origin and an unreadable GitHub are never held.
  open_prs 40 0
  assert_equals "open o/r" "$(gate_for plain other)" "a project the drain does not list was held"
  assert_equals "none" "$(FM_HOME="$GATE_HOME" "$DRAIN" gate "$TMP_ROOT/other" r plain)" "a non-GitHub origin was queried"
  assert_equals "open o/r" "$(FAKE_GH_FAIL=1 gate_for plain)" "an unreadable GitHub held a PR opening"
  # The retired cap files and CI slots change nothing below the drain.
  open_prs 6 0
  printf '%s\n' 'r 1' > "$GATE_HOME/config/open-pr-cap"
  printf '%s\n' 'r 1' > "$GATE_HOME/config/ci-slots"
  assert_equals "open o/r" "$(gate_for plain)" "a leftover open-pr-cap or ci-slots file held a PR opening below the drain"
  rm -f "$GATE_HOME/config/open-pr-cap" "$GATE_HOME/config/ci-slots" "$GATE_HOME/state/t-unproven.meta"
  pass "gate holds a non-exempt PR opening while the drain is on, opens each exempt class, never holds off the drain, other projects or unreadable GitHub"
}

test_label_held_prs_leave_the_slot_count() {
  printf '%s\n' 'r 4' > "$GATE_HOME/config/ci-slots"
  python3 -I - "$GHDATA" 8 3 <<'PY2'
import json, sys
total, labelled = int(sys.argv[2]), int(sys.argv[3])
pr = lambda n: {'createdAt': '2026-11-01T00:00:00Z', 'isDraft': False, 'url': f'https://github.com/o/r/pull/{n}', 'headRefName': f'fm/b{n}',
                'labels': [{'name': 'held'}] if n <= labelled else [{'name': 'other'}]}
json.dump([pr(n) for n in range(1, total + 1)], open(sys.argv[1] + '/open.json', 'w'))
PY2
  assert_equals "open o/r 5" "$("$DRAIN" open "$PROJECT")" "3 PRs labelled held were counted in the CI-slot count of 8 ready PRs"
  python3 -I - "$GHDATA" <<'PY2'
import json, sys
json.dump([{'createdAt': '2026-11-01T00:00:00Z', 'isDraft': False, 'url': f'https://github.com/o/r/pull/{n}', 'headRefName': f'fm/b{n}'} for n in range(1, 9)],
          open(sys.argv[1] + '/open.json', 'w'))
PY2
  assert_equals "open o/r 8" "$("$DRAIN" open "$PROJECT")" "unlabelled PRs did not count as before"
  pass "a PR labelled held leaves the CI-slot count; an unlabelled one, or one with no labels field, counts as before"
}

# state as a listed project r (the drain starts at 8 eligible PRs and lifts only at 6 or fewer).
state_r() {
  FM_HOME="$GATE_HOME" "$DRAIN" state "$PROJECT" r
}

test_every_home_counts_the_same_prs() {
  # One open-PR list read by two homes on different machines: home A holds local task records for two of the PRs,
  # home B holds none.
  # Counted: plain 1-3 and 10-12, pile members 8-9. Left out: draft 4, promotion 5, labelled held 6, the pile 7.
  local other="$TMP_ROOT/home-unseen" side
  mkdir -p "$other/config" "$other/state"
  printf '%s\n' r > "$other/config/pr-drain-projects"
  rm -f "$GATE_HOME"/state/held-*.meta
  python3 -I - "$GHDATA" <<'PY2'
import json, sys
def pr(n, head='fm/b%d', labels=(), isDraft=False):
    return {'number': n, 'createdAt': '2026-11-01T00:00:00Z', 'isDraft': isDraft, 'url': f'https://github.com/o/r/pull/{n}',
            'headRefName': head % n if '%d' in head else head, 'labels': [{'name': x} for x in labels], 'body': ''}
json.dump([pr(1), pr(2), pr(3), pr(4, isDraft=True), pr(5, head='staging'), pr(6, labels=['held']),
           pr(7, head='landing/pile-x'), pr(8), pr(9), pr(10), pr(11), pr(12)], open(sys.argv[1] + '/open.json', 'w'))
PY2
  # A yolo-off ship handed to the merger and a yolo-on ship, both with ready PRs, recorded only in home A.
  fm_write_meta "$GATE_HOME/state/held-10.meta" "project=$PROJECT" "kind=ship" "yolo=off" "pr=https://github.com/o/r/pull/10"
  fm_write_meta "$GATE_HOME/state/held-11.meta" "project=$PROJECT" "kind=ship" "yolo=on" "pr=https://github.com/o/r/pull/11"
  assert_equals "open o/r 8" "$(FM_HOME="$GATE_HOME" "$DRAIN" open "$PROJECT")" "home A's local records changed its count"
  assert_equals "open o/r 8" "$(FM_HOME="$other" "$DRAIN" open "$PROJECT")" "home B, with no records, counted differently"
  for side in off on; do
    latch_seed "$side"
    assert_equals "on o/r 8" "$(state_r)" "home A did not read the drain on at 8 from a recorded $side"
    assert_equals "on o/r 8" "$(FM_HOME="$other" "$DRAIN" state "$PROJECT" r)" "home B did not read the same drain as home A"
  done
  rm -f "$GATE_HOME"/state/held-*.meta
  pass "every home counts the same PRs from the one GitHub list: drafts, promotion PRs, labelled held PRs and piles are out, and a local task record changes nothing"
}

# A project's open PRs for the pile tests: plain ready 1-2, draft 3, promotion 4, labelled held 5, then the pile 6 that
# carries ready members 7-9. The pile body is whatever the caller passes, so the count is shown not to depend on it.
pile_prs() {  # <pile-draft: 0|1> [<pile-body>] [<pile-title>]
  python3 -I - "$GHDATA" "$1" "${2-}" "${3-}" <<'PY2'
import json, sys
draft, body, title = sys.argv[2] == '1', sys.argv[3], sys.argv[4]
def pr(n, head='fm/b%d', labels=(), isDraft=False, body='', title=''):
    return {'number': n, 'createdAt': '2026-11-01T00:00:00Z', 'isDraft': isDraft, 'url': f'https://github.com/o/r/pull/{n}',
            'headRefName': head % n if '%d' in head else head, 'labels': [{'name': x} for x in labels], 'body': body, 'title': title}
json.dump([pr(1), pr(2), pr(3, isDraft=True), pr(4, head='staging'), pr(5, labels=['held']),
           pr(6, head='landing/pile-x', isDraft=draft, body=body, title=title), pr(7), pr(8), pr(9)], open(sys.argv[1] + '/open.json', 'w'))
PY2
}

test_a_pile_is_left_out_and_its_members_count_in_every_subcommand() {
  printf '%s\n' 'r 4' > "$GATE_HOME/config/ci-slots"
  rm -f "$GATE_HOME"/state/held-*.meta
  printf '[]' > "$GHDATA/closed.json"
  # The current Slarti body format, which names its members as `Pile cx611: PR 7 (...)`, and no `Member:` clause.
  pile_prs 0 'Pile cx611: PR 7 (one), PR 8 (two) and PR 9 (three). Linear: PC-1' 'Pile cx611'
  # Counted: plain 1 and 2 and members 7-9. Left out: the pile 6, draft 3, promotion 4, labelled held 5.
  assert_equals "open o/r 5" "$(FM_HOME="$GATE_HOME" "$DRAIN" open "$PROJECT")" "open counted the pile, or dropped a member"
  assert_equals "off o/r 5" "$(state_r)" "state counted the pile, or dropped a member"
  pass "a landing pile is left out of open and state, its members count, and the two agree on a mixed list"
}

test_a_pile_is_left_out_whatever_its_body_title_or_draft_state() {
  printf '%s\n' 'r 4' > "$GATE_HOME/config/ci-slots"
  printf '[]' > "$GHDATA/closed.json"
  pile_prs 0 'Solo pile cx614 on staging 527839393c: PR 7658 (one).' 'Solo pile cx614'
  assert_equals "open o/r 5" "$(FM_HOME="$GATE_HOME" "$DRAIN" open "$PROJECT")" "a solo pile in the current body format was counted"
  pile_prs 0 'Members in order: PR 7 and PR 8 and PR 9.' 'A plain title'
  assert_equals "open o/r 5" "$(FM_HOME="$GATE_HOME" "$DRAIN" open "$PROJECT")" "a pile with a Members clause folded members or was counted"
  pile_prs 0 '' ''
  assert_equals "open o/r 5" "$(FM_HOME="$GATE_HOME" "$DRAIN" open "$PROJECT")" "a pile with an empty body was counted"
  # A draft pile is out of the count too, and its members still stand alone.
  pile_prs 1 'Pile cx611: PR 7 (one), PR 8 (two) and PR 9 (three).' 'Pile cx611'
  assert_equals "open o/r 5" "$(FM_HOME="$GATE_HOME" "$DRAIN" open "$PROJECT")" "a draft pile was counted, or folded its members"
  pass "a pile is left out by head branch alone, ready or draft, and its members always count"
}

# A stack counts once (a PR whose base is another open PR's head folds into the chain's bottom PR); the cases below
# drive `open` from one PR list each.
stack_count() {  # <python list of (number, head, base, extras) tuples>
  python3 -I - "$GHDATA" "$1" <<'PY2'
import json, sys
rows = eval(sys.argv[2])
def pr(n, head, base, isDraft=False, labels=()):
    return {'number': n, 'createdAt': '2026-11-01T00:00:00Z', 'isDraft': isDraft, 'url': f'https://github.com/o/r/pull/{n}',
            'headRefName': head, 'baseRefName': base, 'labels': [{'name': x} for x in labels], 'body': ''}
json.dump([pr(*row[:3], **(row[3] if len(row) > 3 else {})) for row in rows], open(sys.argv[1] + '/open.json', 'w'))
PY2
  "$DRAIN" open "$PROJECT"
}

test_a_stack_counts_once() {
  assert_equals "open o/r 1" "$(stack_count "[(1,'a','main'),(2,'b','a'),(3,'c','b')]")" "a 3-member stack did not count once"
  assert_equals "open o/r 1" "$(stack_count "[(3,'c','b'),(2,'b','a'),(1,'a','main')]")" "list order changed the stack count"
  assert_equals "open o/r 2" "$(stack_count "[(1,'a','main'),(2,'b','staging')]")" "a PR based on staging did not count on its own"
  assert_equals "open o/r 1" "$(stack_count "[(2,'b','gone-merged-branch')]")" "a PR based on a merged or closed PR's branch did not count"
  assert_equals "open o/r 3" "$(stack_count "[(1,'a','main'),(2,'x','main'),(3,'y','main')]")" "unrelated PRs changed count"
  assert_equals "open o/r 0" "$(stack_count "[(1,'a','main',{'isDraft':True}),(2,'b','a')]")" "the bottom draft did not decide the stack"
  assert_equals "open o/r 0" "$(stack_count "[(1,'a','main',{'labels':['held']}),(2,'b','a')]")" "the bottom held label did not decide the stack"
  assert_equals "open o/r 1" "$(stack_count "[(1,'a','main'),(2,'b','a',{'labels':['held']})]")" "a held member changed the bottom's count"
  assert_equals "open o/r 2" "$(stack_count "[(1,'a','b'),(2,'b','a')]")" "a base cycle was folded away"
  assert_equals "open o/r 1" "$(stack_count "[(1,'staging','main'),(2,'a','staging')]")" "a PR on the promotion PR's branch was folded into it"
  pass "a stack counts once at its bottom PR; staging, closed-base and unrelated PRs count as before"
}

test_a_release_promotion_pr_is_left_out() {
  local promo="(9,'release/v1.88.0-promote','main')" six="(1,'a','main'),(2,'b','main'),(3,'c','main'),(4,'d','main'),(5,'e','main'),(6,'f','main')"
  assert_equals "open o/r 1" "$(stack_count "[(1,'a','main'),$promo]")" "a release promotion PR into main was counted by open"
  assert_equals "open o/r 1
head a" "$("$DRAIN" branch-prs "$PROJECT")" "a release promotion PR into main was counted by branch-prs"
  assert_equals "open o/r 2" "$(stack_count "[(1,'a','main'),(9,'release/v1.88.0-promote','staging')]")" "a release/*-promote head into another base stopped counting"
  assert_equals "open o/r 2" "$(stack_count "[(1,'a','main'),(9,'release/v1.88.0','main')]")" "another release/ head into main stopped counting"
  assert_equals "open o/r 2" "$(stack_count "[(1,'a','main'),(9,'hotfix/x','main')]")" "a hotfix into main stopped counting"
  assert_equals "open o/r 2" "$(stack_count "[(1,'a','main'),(9,'release/v1.88.0-promote-fix','main')]")" "a release/*-promote-fix head into main was left out"
  assert_equals "open o/r 1" "$(stack_count "[(1,'a','main'),(9,'staging','release/v1.88.0-promote')]")" "a staging head into another base was counted as work"
  assert_equals "open o/r 2" "$(stack_count "[(1,'a','main'),$promo,(10,'b','release/v1.88.0-promote')]")" "a PR based on the release promotion branch was folded into it"
  open_prs 8 0
  assert_equals "on o/r 8" "$(state_r)" "8 eligible PRs did not read on"
  stack_count "[$six,$promo]" >/dev/null
  assert_equals "off o/r 6" "$(state_r)" "6 eligible PRs plus a release promotion PR did not lift the drain"
  pass "a release/*-promote PR into main is left out of state, open and branch-prs; the near misses still count"
}

test_config_pr_drain_off_switches_only_the_drain_off() {
  local i args=()
  for ((i = 0; i < 96; i++)); do args+=(3); done
  timeline "${args[@]}" --
  rm -f "$GATE_HOME/config/ci-slots"
  assert_equals "on o/r 96" "$(state_r)" "96 eligible PRs did not read on with no file"
  printf '%s\n' '# the drain is off here' 'other' 'r' > "$GATE_HOME/config/pr-drain-off"
  assert_equals "off o/r 96 (drain off by config/pr-drain-off)" "$(state_r)" "a listed project did not read off at 96 eligible PRs"
  printf '%s\n' 'other' > "$GATE_HOME/config/pr-drain-off"
  assert_equals "on o/r 96" "$(state_r)" "an unlisted project changed"
  printf '%s\n' 'r' 'r' > "$GATE_HOME/config/pr-drain-off"
  assert_contains "$(state_r)" "on o/r 96 (config/pr-drain-off is malformed and ignored:" "a malformed file did not leave the state as before and name itself"
  assert_contains "$(state_r)" "names r a second time" "a malformed file's cause was not named"
  printf '%s\n' 'r' > "$GATE_HOME/config/pr-drain-off"
  printf '%s\n' 'r 4' > "$GATE_HOME/config/ci-slots"
  assert_equals "open o/r 96" "$(FM_HOME="$GATE_HOME" "$DRAIN" open "$PROJECT")" "the file changed the CI-slot count"
  assert_equals "open o/r" "$(gate)" "the file changed the gate"
  rm -f "$GATE_HOME/config/pr-drain-off" "$GATE_HOME/config/ci-slots"
  pass "config/pr-drain-off switches the drain off for a listed project only; a malformed file is named and ignored; gate and open are unchanged"
}

test_brief_carries_the_ci_slots_gate_only_when_slots_are_declared() {
  local home="$TMP_ROOT/home" id
  mkdir -p "$home/data" "$home/config"
  rm -f "$home/config/ci-slots"
  peak_then 0
  brief no-slots no-mistakes || fail "the no-slots brief did not scaffold"
  assert_no_grep "CI slots check" "$home/data/no-slots/brief.md" "a project with no CI slots got the CI slots check"
  printf '%s\n' 'r 4' > "$home/config/ci-slots"
  for id in classless:none sdlc-fix:sdlc-fix brittle-test:brittle-test gate-speed:gate-speed; do
    if [ "${id#*:}" = none ]; then brief "gate-${id%%:*}" no-mistakes; else brief "gate-${id%%:*}" no-mistakes --pr-drain "${id#*:}"; fi || fail "the ${id%%:*} brief did not scaffold"
    assert_grep "CI slots check: just before you open a new pull request" "$home/data/gate-${id%%:*}/brief.md" "a ${id%%:*} brief lacks the CI slots check"
    assert_grep "gate . r" "$home/data/gate-${id%%:*}/brief.md" "the ${id%%:*} brief's gate command does not name the project"
    assert_grep "no PR (CI slots)" "$home/data/gate-${id%%:*}/brief.md" "the ${id%%:*} brief does not say how to park the branch"
  done
  for id in production-outage cve security lee-explicit restack red-gate-fix returned-pr-fix review; do
    brief "gate-x-$id" no-mistakes --pr-drain "$id" --linear PC-1 2>/dev/null || brief "gate-x-$id" no-mistakes --pr-drain "$id" || continue
    assert_no_grep "CI slots check" "$home/data/gate-x-$id/brief.md" "a $id brief, exempt from the CI slots, carries the CI slots check"
  done
  brief gate-local local-only || fail "the local-only brief did not scaffold"
  assert_no_grep "CI slots check" "$home/data/gate-local/brief.md" "a local-only brief carries the CI slots check"
  rm "$home/config/ci-slots"
  pass "a PR-opening brief carries the CI slots check only when its project declares slots, and the exempt classes and local-only briefs never do"
}

test_slots_classes_are_the_urgent_and_landing_ones() {
  local value
  for value in production-outage cve security lee-explicit restack red-gate-fix returned-pr-fix review; do
    "$DRAIN" slots-class "$value" || fail "$value was not accepted as exempt from the CI-slots cap"
  done
  for value in sdlc-fix brittle-test gate-speed wolverine feature ""; do
    "$DRAIN" slots-class "$value" && fail "'$value' was accepted as exempt from the CI-slots cap"
  done
  pass "only the urgent classes, lee-explicit and the landing jobs are exempt from the CI-slots cap"
}

# The drain applies only to the projects in config/pr-drain-projects (Lee, main chat, 2026-12-04T08:38:19Z).
mkdir -p "$TMP_ROOT/home/config"
printf '%s\n' '# PropertyCompass2 stands in as r' 'r' > "$TMP_ROOT/home/config/pr-drain-projects"

# The drain record for o/r: the repository label fm-pr-drain, whose description is the side (bin/fm-pr-drain.py keeps the
# previous side there; the count alone decides only outside 7). The fake gh keeps it in $GHDATA/label.json, one record that
# every simulated home and machine reads.
latch_seed() {  # <description>: the record a poll starts from
  python3 -I -c 'import json, sys; json.dump({"name": "fm-pr-drain", "description": sys.argv[1]}, open(sys.argv[2], "w"))' \
    "$1" "$GHDATA/label.json"
}
latch_clear() { rm -f "$GHDATA/label.json"; }
latch_side() {  # prints the recorded side, or "missing"
  if [ -e "$GHDATA/label.json" ]; then
    python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1]))["description"])' "$GHDATA/label.json"
  else
    echo missing
  fi
}

test_drain_starts_at_eight_and_lifts_only_at_six() {
  local n
  latch_seed '{"o/r": "off"}'
  for n in 8 9 23 96; do
    peak_then 0
    open_prs "$n" 0
    assert_equals "on o/r $n" "$(state_r)" "$n eligible PRs did not read on"
  done
  # FLEET-570: once on, 7 holds it on, read after read, and only 6 or fewer lifts it.
  open_prs 7 0
  assert_equals "on o/r 7" "$(state_r)" "7 eligible PRs lifted a drain that was on"
  assert_equals "on o/r 7" "$(state_r)" "a second read at 7 lifted a drain that was on"
  open_prs 6 0
  assert_equals "off o/r 6" "$(state_r)" "6 eligible PRs did not lift the drain"
  # Once off, 7 keeps it off; 8 turns it on again.
  open_prs 7 0
  assert_equals "off o/r 7" "$(state_r)" "7 eligible PRs turned on a drain that was off"
  for n in 4 0; do
    open_prs "$n" 0
    assert_equals "off o/r $n" "$(state_r)" "$n eligible PRs did not read off"
  done
  # A history of 24 PRs earlier in the window keeps nothing in drain: the open count and the record decide.
  peak_then 7
  assert_equals "off o/r 7" "$(state_r)" "7 open PRs after an earlier peak of 24 went into drain"
  # Drafts, promotion PRs and PRs labelled held leave the count: 13 ready, 5 promotion = 8, plus 30 drafts.
  open_prs 13 30 5
  assert_equals "on o/r 8" "$(state_r)" "8 eligible PRs among 13 ready, 5 promotion and 30 drafts did not read on"
  open_prs 11 30 5
  assert_equals "off o/r 6" "$(state_r)" "6 eligible PRs among 11 ready, 5 promotion and 30 drafts did not read off"
  assert_equals "start 8 lift 6" "$("$DRAIN" thresholds)" "thresholds did not print the two bounds"
  pass "the drain starts at 8 eligible open PRs, holds at 7 in either state, lifts only at 6 or fewer, and counts only eligible PRs"
}

test_a_missing_or_unreadable_record_never_opens_the_drain_at_seven() {
  local out
  latch_clear
  open_prs 7 0
  out=$(state_r)
  assert_equals "on o/r 7 (no drain record for o/r; held until 6 or fewer)" "$out" "a missing record at 7 was read as off"
  assert_equals missing "$(latch_side)" "a read at 7 with no record wrote a record from the default"
  open_prs 6 0
  assert_equals "off o/r 6" "$(state_r)" "6 eligible PRs after a missing record did not lift the drain"
  assert_equals off "$(latch_side)" "the crossing at 6 did not record off"
  open_prs 7 0
  assert_equals "off o/r 7" "$(state_r)" "the record written at 6 was not kept"
  # An unreadable record (GitHub fails, or the description is not a side) holds 7 on and is left alone.
  out=$(FAKE_GH_LABEL_FAIL=1 state_r)
  assert_equals "on o/r 7 (drain record (label fm-pr-drain on o/r) is unreadable: HTTP 502: bad gateway; held until 6 or fewer)" \
    "$out" "a GitHub failure on the record at 7 was read as off or not named"
  assert_equals off "$(latch_side)" "a failed record read at 7 changed the record"
  latch_seed 'maybe'
  out=$(state_r)
  assert_contains "$out" "on o/r 7 (drain record (label fm-pr-drain on o/r) is unreadable: description is 'maybe'" \
    "a corrupt record at 7 was read as off or not named: $out"
  open_prs 8 0
  assert_equals "on o/r 8" "$(state_r)" "a crossing did not overwrite a corrupt record"
  open_prs 7 0
  assert_equals "on o/r 7" "$(state_r)" "the record written over the corrupt one was not kept"
  # A record that cannot be written leaves the answer of that read unchanged, and the next crossing writes it.
  latch_seed off
  open_prs 8 0
  assert_equals "on o/r 8" "$(FAKE_GH_LABEL_WRITE_FAIL=1 state_r)" "a refused record write changed the answer at 8"
  assert_equals off "$(latch_side)" "a refused record write changed the record"
  assert_equals "on o/r 8" "$(state_r)" "the next crossing after a refused write did not read on"
  assert_equals on "$(latch_side)" "the next crossing after a refused write did not record on"
  # A project the drain does not apply to, or a GitHub failure, leaves the record alone.
  latch_seed on
  open_prs 0 0
  printf '%s\n' 'r' > "$GATE_HOME/config/pr-drain-off"
  assert_equals "off o/r 0 (drain off by config/pr-drain-off)" "$(state_r)" "config/pr-drain-off changed"
  rm -f "$GATE_HOME/config/pr-drain-off"
  assert_contains "$(FAKE_GH_FAIL=1 state_r)" "unknown o/r GitHub unreadable" "a GitHub failure did not read unknown"
  assert_equals on "$(latch_side)" "a switched-off or unread poll changed the record"
  latch_seed off
  pass "a missing or unreadable record holds the drain on at 7 and records nothing; a refused write keeps the answer; the next crossing records the side"
}

test_two_machines_read_one_drain_record() {
  # FLEET-636: two homes on two machines, each with its own HOME and local state directory, and one GitHub.
  local a="$TMP_ROOT/machine-a" b="$TMP_ROOT/machine-b" side_a side_b
  mkdir -p "$a/home/config" "$a/state" "$b/home/config" "$b/state"
  printf '%s\n' r > "$a/home/config/pr-drain-projects"
  printf '%s\n' r > "$b/home/config/pr-drain-projects"
  on_a() { env HOME="$a" XDG_STATE_HOME="$a/state" FM_HOME="$a/home" "$DRAIN" state "$PROJECT" r; }
  on_b() { env HOME="$b" XDG_STATE_HOME="$b/state" FM_HOME="$b/home" "$DRAIN" state "$PROJECT" r; }
  latch_seed off
  open_prs 9 0
  assert_equals "on o/r 9" "$(on_a)" "9 eligible PRs did not read on on machine A"
  open_prs 7 0
  side_a=$(on_a) side_b=$(on_b)
  assert_equals "on o/r 7" "$side_b" "machine B lifted at 7 a drain machine A had seen start"
  assert_equals "$side_a" "$side_b" "the two machines read different sides at 7 after a crossing at 9"
  open_prs 6 0
  assert_equals "off o/r 6" "$(on_b)" "6 eligible PRs did not lift the drain on machine B"
  open_prs 7 0
  side_a=$(on_a) side_b=$(on_b)
  assert_equals "off o/r 7" "$side_a" "machine A held at 7 a drain machine B had seen lift"
  assert_equals "$side_a" "$side_b" "the two machines read different sides at 7 after a lift at 6"
  pass "every home on every machine reads and updates one drain record on GitHub, so a home that missed a crossing still reads its side at 7"
}

crossing_seed() {  # <description>: the crossing record a poll starts from
  python3 -I -c 'import json, sys; json.dump({"name": "fm-pr-drain-crossing", "description": sys.argv[1]}, open(sys.argv[2], "w"))' \
    "$1" "$GHDATA/label-fm-pr-drain-crossing.json"
}
crossing_clear() { rm -f "$GHDATA/label-fm-pr-drain-crossing.json"; }

test_the_crossing_record_names_the_count_that_released_the_drain() {
  # FLEET-789: the read that flips the drain record also records its own count and time in a second label, which older
  # code never reads, so the OFF notice can name the count that released the latch apart from the count now.
  local out stamp='[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z'
  latch_seed off
  crossing_clear
  open_prs 7 0
  out=$("$DRAIN" crossing o/r)
  assert_equals "unrecorded o/r no crossing record (label fm-pr-drain-crossing on o/r)" "$out" "a missing crossing record was not named"
  open_prs 9 0
  assert_equals "on o/r 9" "$(state_r)" "9 eligible PRs did not read on"
  assert_match "$("$DRAIN" crossing o/r)" "^crossing o/r on 9 $stamp\$" "the crossing at 9 did not record its side, count and time"
  open_prs 7 0
  assert_equals "on o/r 7" "$(state_r)" "7 eligible PRs lifted a drain that was on"
  assert_match "$("$DRAIN" crossing o/r)" "^crossing o/r on 9 " "a read at 7 rewrote the crossing record"
  open_prs 6 0
  assert_equals "off o/r 6" "$(state_r)" "6 eligible PRs did not lift the drain"
  assert_match "$("$DRAIN" crossing o/r)" "^crossing o/r off 6 $stamp\$" "the release at 6 did not record its count"
  # Reads after the release, up or down, keep the count that released it.
  for n in 7 4; do
    open_prs "$n" 0
    assert_equals "off o/r $n" "$(state_r)" "$n eligible PRs changed a drain that was off"
    assert_match "$("$DRAIN" crossing o/r)" "^crossing o/r off 6 " "a read at $n after the release rewrote its count"
  done
  assert_equals off "$(latch_side)" "the crossing record changed the drain record's format"
  # An unreadable or malformed crossing record is named, never read as a count.
  out=$(FAKE_GH_LABEL_FAIL=1 "$DRAIN" crossing o/r)
  assert_equals "unrecorded o/r crossing record (label fm-pr-drain-crossing on o/r) is unreadable: HTTP 502: bad gateway" "$out" \
    "an unreadable crossing record was not named"
  crossing_seed 'off six'
  assert_contains "$("$DRAIN" crossing o/r)" "unrecorded o/r crossing record (label fm-pr-drain-crossing on o/r) is unreadable: description is 'off six'" \
    "a malformed crossing record was read as a count"
  assert_contains "$("$DRAIN" crossing 'bad repo' 2>&1)" "Usage:" "a malformed repository was accepted"
  pass "the read that releases the drain records its count and time apart from the drain record, and later reads keep it"
}

test_a_machine_without_label_access_never_reads_the_drain_off() {
  # A machine with no gh login reads unknown, as before this record moved to GitHub; a machine whose token can read the
  # PR list but neither read nor write the label holds 7 on with a note, whatever side the record holds, and writes nothing.
  local out
  latch_seed off
  open_prs 7 0
  assert_contains "$(FAKE_GH_FAIL=1 state_r)" "unknown o/r GitHub unreadable" "a machine with no gh login did not read unknown"
  out=$(FAKE_GH_LABEL_FAIL=403 FAKE_GH_LABEL_WRITE_FAIL=1 state_r)
  assert_equals "on o/r 7 (drain record (label fm-pr-drain on o/r) is unreadable: HTTP 403: Resource not accessible by personal access token; held until 6 or fewer)" \
    "$out" "a machine that cannot read the label read the drain off at 7"
  open_prs 8 0
  assert_equals "on o/r 8" "$(FAKE_GH_LABEL_FAIL=403 FAKE_GH_LABEL_WRITE_FAIL=1 state_r)" "a machine without label access did not read on at 8"
  open_prs 7 0
  assert_contains "$(FAKE_GH_LABEL_FAIL=403 FAKE_GH_LABEL_WRITE_FAIL=1 state_r)" "on o/r 7 (" "a machine without label access lifted at 7"
  assert_equals off "$(latch_side)" "a machine without label access changed the record"
  pass "a machine with no gh login reads unknown, and one without label access holds 7 on with a note and never reads the drain off"
}

test_drain_applies_only_to_listed_projects() {
  local other="$TMP_ROOT/other-listed" out
  fm_git_init_commit "$other"
  git -C "$other" remote add origin git@github.com:o/fleet.git
  open_prs 96 0
  out=$(FM_HOME="$GATE_HOME" "$DRAIN" state "$other" fleet)
  assert_contains "$out" "off o/fleet 96 (not in config/pr-drain-projects" "an unlisted project with 96 open PRs was in drain: $out"
  rm -f "$GATE_HOME/config/pr-drain-projects"
  assert_contains "$(state_r)" "off o/r 96 (not in config/pr-drain-projects" "a home with no pr-drain-projects file put a project in drain"
  printf '%s\n' 'fleet' > "$GATE_HOME/config/pr-drain-projects"
  assert_contains "$(state_r)" "off o/r 96 (not in config/pr-drain-projects" "a project missing from the list was in drain"
  printf '%s\n' 'r' 'r' > "$GATE_HOME/config/pr-drain-projects"
  assert_contains "$(state_r)" "unknown o/r config/pr-drain-projects is unreadable" "a malformed list did not read unknown"
  printf '%s\n' 'r' > "$GATE_HOME/config/pr-drain-projects"
  assert_equals "on o/r 96" "$(state_r)" "a listed project with 96 open PRs was not in drain"
  assert_equals "open o/fleet" "$(FM_HOME="$GATE_HOME" "$DRAIN" gate "$other" fleet)" "the gate changed for an unlisted project"
  pass "only a project listed in config/pr-drain-projects can be in drain; others read off with the reason, a malformed list reads unknown"
}

test_branch_cap_is_twice_the_pr_cap_and_branch_prs_counts_every_working_branch() {
  local other="$TMP_ROOT/other-branches" threshold=0
  # The PR cap is the smallest open count at which the drain reads on; the branch cap must be twice that, so it is derived and not written down again.
  while :; do
    open_prs "$threshold" 0
    case "$(state_r)" in on*) break ;; esac
    threshold=$((threshold + 1))
    [ "$threshold" -le 64 ] || fail "the drain never read on, so the PR cap could not be found"
  done
  assert_equals "$((threshold * 2))" "$("$DRAIN" branch-cap)" "the branch cap is not twice the PR cap"
  # 3 ready, 2 drafts, 1 promotion PR (head staging) and 1 landing pile: the pile and the promotion PR are not working branches.
  python3 -I - "$GHDATA" <<'PY2'
import json, sys
pr = lambda n, head, draft=False, labels=(): {'createdAt': '2026-11-01T00:00:00Z', 'isDraft': draft, 'url': f'https://github.com/o/r/pull/{n}',
    'headRefName': head, 'labels': [{'name': name} for name in labels]}
json.dump([pr(1, 'fm/a'), pr(2, 'fm/b', labels=['held']), pr(3, 'fm/c'), pr(4, 'fm/d', draft=True), pr(5, 'fm/e', draft=True),
           pr(6, 'staging'), pr(7, 'landing/pile-x')], open(sys.argv[1] + '/open.json', 'w'))
PY2
  assert_equals "open o/r 5
head fm/a
head fm/b
head fm/c
head fm/d
head fm/e" "$("$DRAIN" branch-prs "$PROJECT")" "branch-prs did not count held PRs and drafts, leave out the promotion PR and the pile, and name the counted heads"
  assert_equals "open o/r 2" "$("$DRAIN" open "$PROJECT")" "the CI-slot count changed"
  assert_contains "$(FAKE_GH_FAIL=1 "$DRAIN" branch-prs "$PROJECT")" "unknown o/r GitHub unreadable: HTTP 502" "an unreadable GitHub was counted as zero"
  fm_git_init_commit "$other"
  git -C "$other" remote add origin "file://$TMP_ROOT/nowhere.git"
  assert_equals "none" "$(FAKE_GH_FAIL=1 "$DRAIN" branch-prs "$other")" "a non-GitHub origin was queried"
  pass "branch-cap is twice the PR cap; branch-prs counts held PRs and drafts, leaves out promotion PRs and piles, and says so when GitHub is unreadable"
}

test_branches_ahead_lists_unowned_code_ahead_of_staging() {
  local other="$TMP_ROOT/other"
  # Page one: staging, main, a landing pile, a branch with an open PR, one already in staging (behindBy 0), one whose
  # comparison is null, and two real ones. Page two (after=c2): one more. GitHub names the branch's commits ahead behindBy.
  python3 -I - "$GHDATA" <<'PY2'
import json, sys
node = lambda name, ahead, prs=0, compare=True: {'name': name, 'compare': {'behindBy': ahead} if compare else None,
                                                   'associatedPullRequests': {'totalCount': prs}}
def page(nodes, more):
    return {'data': {'repository': {'defaultBranchRef': {'name': 'main'},
            'refs': {'pageInfo': {'hasNextPage': more, 'endCursor': 'c2'}, 'nodes': nodes}}}}
json.dump(page([node('staging', 0), node('main', 3), node('landing/pile-x', 2), node('fm/has-pr', 4, prs=1),
                node('fm/merged', 0), node('fm/null-compare', 0, compare=False), node('fm/a', 2), node('fm/b', 7)], True),
          open(sys.argv[1] + '/refs.json', 'w'))
json.dump(page([node('fm/c', 1)], False), open(sys.argv[1] + '/refs-c2.json', 'w'))
PY2
  assert_equals "ahead o/r 3
branch fm/a 2
branch fm/b 7
branch fm/c 1
open fm/has-pr" "$("$DRAIN" branches-ahead "$PROJECT")" "branches-ahead did not list, across pages, only the branches with commits ahead of staging and no open PR, then an open line for each open-PR head"
  assert_contains "$(FAKE_GH_FAIL=1 "$DRAIN" branches-ahead "$PROJECT")" "unknown o/r GitHub unreadable: HTTP 502" "an unreadable GitHub was read as no branches"
  printf '%s\n' 'not json' > "$GHDATA/refs-c2.json"
  assert_contains "$("$DRAIN" branches-ahead "$PROJECT")" "unknown o/r GitHub unreadable" "a cut-short second page was read as the whole list"
  fm_git_init_commit "$other"
  git -C "$other" remote add origin "file://$TMP_ROOT/nowhere.git"
  assert_equals "none" "$(FAKE_GH_FAIL=1 "$DRAIN" branches-ahead "$other")" "a non-GitHub origin was queried"
  pass "branches-ahead lists branches ahead of staging with no open PR across pages, leaves out staging, main, landing vehicles and PR heads, and says so when GitHub is unreadable"
}

# A stubbed production version endpoint: the reader prints the JSON the named URL would answer (no network).
FREEZE_READER="$TMP_ROOT/freeze-reader"
cat > "$FREEZE_READER" <<'SH'
#!/usr/bin/env bash
[ -z "${FAKE_VERSION_FAIL:-}" ] || { echo "connection refused" >&2; exit 7; }
printf '%s\n' "${FAKE_VERSION_BODY:-{\"version\": \"1.2.3\"}}"
SH
chmod +x "$FREEZE_READER"

# Main's VERSION in the project clone, as origin/main:VERSION.
set_main_version() {  # <version>
  printf '%s\n' "$1" > "$PROJECT/VERSION"
  git -C "$PROJECT" add VERSION
  git -C "$PROJECT" -c user.name=t -c user.email=t@example.test commit -q -m "version $1"
  git -C "$PROJECT" update-ref refs/remotes/origin/main HEAD
}

freeze_gate() {  # prints the verdict line and the exit status of the gate for task t1
  local out status=0
  out=$(FM_HOME="$GATE_HOME" FM_PR_FREEZE_VERSION_READER="$FREEZE_READER" "$DRAIN" gate "$PROJECT" r "${1:-t1}") || status=$?
  printf '%s [%s]' "$out" "$status"
}

test_gate_holds_for_a_task_no_pr_order() {
  open_prs 3 0
  rm -f "$GATE_HOME/config/pr-freeze" "$GATE_HOME/state/t1.no-pr"
  assert_equals "open o/r [0]" "$(freeze_gate)" "a task with no order was held"
  printf '%s\n' 'push-only: Lee wants the branch only' > "$GATE_HOME/state/t1.no-pr"
  assert_equals "hold push-only: Lee wants the branch only [1]" "$(freeze_gate)" "the task order did not hold"
  assert_equals "open o/r [0]" "$(freeze_gate t2)" "another task was held by t1's order"
  assert_equals "none" "$(FM_HOME="$GATE_HOME" "$DRAIN" gate "$TMP_ROOT/other" r t2)" "a non-GitHub origin with no order did not read none"
  assert_equals "hold push-only: Lee wants the branch only" "$(FM_HOME="$GATE_HOME" "$DRAIN" gate "$TMP_ROOT/other" r t1)" "the order did not hold off github.com"
  "$DRAIN" gate "$PROJECT" r '../t1' 2>/dev/null && fail "a task id with a path was accepted"
  rm -f "$GATE_HOME/state/t1.no-pr"
  pass "gate holds, exit 1, for the task's own no-PR order only, and prints open without it"
}

test_gate_holds_for_a_freeze_file() {
  open_prs 3 0
  rm -f "$GATE_HOME/state/t1.no-pr"
  printf '%s\n' '# release freeze' 'Release 4.2 freeze: no new PRs' > "$GATE_HOME/config/pr-freeze"
  assert_equals "hold Release 4.2 freeze: no new PRs [1]" "$(freeze_gate)" "the freeze did not hold"
  printf '%s\n' 'Freeze' 'project other' > "$GATE_HOME/config/pr-freeze"
  assert_equals "open o/r [0]" "$(freeze_gate)" "a freeze for another project held this one"
  printf '%s\n' 'Freeze' 'project r' > "$GATE_HOME/config/pr-freeze"
  assert_equals "hold Freeze [1]" "$(freeze_gate)" "a freeze scoped to this project did not hold"
  printf '%s\n' 'Freeze' 'bogus line' > "$GATE_HOME/config/pr-freeze"
  assert_contains "$(freeze_gate)" "unknown o/r config/pr-freeze has an unrecognised line: bogus line [0]" "a malformed freeze file did not read unknown"
  printf '%s\n' '# only a comment' > "$GATE_HOME/config/pr-freeze"
  assert_contains "$(freeze_gate)" "unknown o/r config/pr-freeze has no reason line" "an empty freeze file did not read unknown"
  printf '%s\n' 'Freeze' > "$GATE_HOME/config/pr-freeze"
  printf '%s\n' 'task order wins' > "$GATE_HOME/state/t1.no-pr"
  assert_equals "hold task order wins [1]" "$(freeze_gate)" "the freeze outranked the task order"
  rm -f "$GATE_HOME/config/pr-freeze" "$GATE_HOME/state/t1.no-pr"
  pass "a freeze file holds without a task order, scopes to a named project, reads unknown when malformed, and yields to the task order's reason"
}

test_gate_runs_a_home_declared_pre_open_check() {
  # config/pr-open-check names a command run as `<command...> <task-id>` after the no-PR order and the freeze, before the
  # drain-exempt shortcut: exit 1 holds with its first stdout line, exit 0 changes nothing, any other exit, a crash or a
  # timeout reads unknown, and no file is today's behaviour.
  local check="$TMP_ROOT/pre-open-check.sh" cfg="$GATE_HOME/config/pr-open-check" out status
  rm -f "$GATE_HOME/config/pr-freeze" "$GATE_HOME/state/"*.no-pr "$GATE_HOME/state/"*.meta
  rm -rf "${GATE_HOME:?}/data/"*
  mkdir -p "$GATE_HOME/data/plain"
  printf '%s\n' '# Setup' > "$GATE_HOME/data/plain/brief.md"
  cat > "$check" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$PRE_OPEN_LOG"
case ${PRE_OPEN_MODE:-} in
  hold) printf '%s\n' "hold: band 0 waits ($1)" 'second line'; exit 1 ;;
  holdbare) printf '%s\n' 'no prefix here'; exit 1 ;;
  fail) echo boom >&2; exit 2 ;;
  slow) sleep 5 ;;
  crash) exit 127 ;;
esac
exit 0
SH
  chmod +x "$check"
  export PRE_OPEN_LOG="$TMP_ROOT/pre-open.log"
  : > "$PRE_OPEN_LOG"
  open_prs 3 0
  assert_equals "open o/r" "$(gate_for plain)" "no config file changed the verdict"
  printf '%s\n' "# the home's check" "$check extra" > "$cfg"
  assert_equals "open o/r" "$(gate_for plain)" "an exit 0 check changed the verdict"
  assert_equals "extra plain" "$(tail -n 1 "$PRE_OPEN_LOG")" "the check was not called as <command...> <task-id>"
  out=$(PRE_OPEN_MODE=hold gate_for plain) && status=0 || status=$?
  assert_equals "hold band 0 waits (extra)" "$out" "exit 1 did not hold with its first stdout line, hold: stripped"
  assert_equals "1" "$status" "the pre-open hold did not exit 1"
  assert_equals "hold no prefix here" "$(PRE_OPEN_MODE=holdbare gate_for plain)" "a reason with no hold: prefix was altered"
  assert_contains "$(PRE_OPEN_MODE=fail gate_for plain)" "unknown o/r pre-open check exited 2" "another exit code did not read unknown"
  assert_contains "$(PRE_OPEN_MODE=crash gate_for plain)" "unknown o/r pre-open check exited 127" "a crash did not read unknown"
  local started=$SECONDS
  assert_contains "$(PRE_OPEN_MODE=slow FM_PR_OPEN_CHECK_TIMEOUT=1 gate_for plain)" "unknown o/r pre-open check timed out after 1s" "a timeout did not read unknown"
  (( SECONDS - started < 4 )) || fail "a timed-out check with a child process held gate for $((SECONDS - started))s"
  printf '%s\n' "$TMP_ROOT/no-such-command" > "$cfg"
  assert_contains "$(gate_for plain)" "unknown o/r pre-open check failed to run" "a missing command did not read unknown"
  printf '%s\n' "$check" > "$cfg"
  # The check runs for a drain-exempt class too, and while the drain is on.
  declare_class t-exempt sdlc-fix
  assert_equals "hold band 0 waits (t-exempt)" "$(PRE_OPEN_MODE=hold gate_for t-exempt)" "an exempt class skipped the check"
  open_prs 8 0
  assert_contains "$(PRE_OPEN_MODE=hold gate_for plain)" "hold band 0 waits" "the drain hold outranked the check's reason"
  # A task no-PR order and a project freeze win over the check; no task id, no check.
  : > "$PRE_OPEN_LOG"
  printf '%s\n' 'Freeze' > "$GATE_HOME/config/pr-freeze"
  assert_equals "hold Freeze" "$(PRE_OPEN_MODE=hold gate_for plain)" "the check outranked the freeze"
  printf '%s\n' 'task order' > "$GATE_HOME/state/plain.no-pr"
  assert_equals "hold task order" "$(PRE_OPEN_MODE=hold gate_for plain)" "the check outranked the task order"
  assert_equals "" "$(cat "$PRE_OPEN_LOG")" "the check ran although the order or freeze already held"
  rm -f "$GATE_HOME/config/pr-freeze" "$GATE_HOME/state/plain.no-pr"
  open_prs 3 0
  PRE_OPEN_MODE=hold FM_HOME="$GATE_HOME" "$DRAIN" gate "$PROJECT" r >/dev/null || fail "a gate with no task id ran the check"
  assert_equals "" "$(cat "$PRE_OPEN_LOG")" "the check ran with no task id"
  assert_equals "none" "$(PRE_OPEN_MODE=hold FM_HOME="$GATE_HOME" "$DRAIN" gate "$TMP_ROOT/other" r plain)" "the check ran off github.com"
  rm -f "$cfg"
  unset PRE_OPEN_LOG
  pass "gate runs config/pr-open-check after the order and freeze: exit 1 holds, exit 0 opens, other exits and timeouts read unknown, exempt classes are checked, no file changes nothing"
}

test_freeze_until_live_follows_the_production_version() {
  open_prs 3 0
  rm -f "$GATE_HOME/state/t1.no-pr"
  set_main_version 1.2.3
  printf '%s\n' 'Wait for production' 'until-live https://prod.example.test/version' > "$GATE_HOME/config/pr-freeze"
  assert_equals "open o/r [0]" "$(freeze_gate)" "a freeze whose production version equals main's still held"
  set_main_version 1.2.4
  assert_equals "hold Wait for production (production serves 1.2.3, main VERSION is 1.2.4) [1]" "$(freeze_gate)" "a production version behind main did not hold"
  set_main_version 1.2.3
  assert_equals "open o/r [0]" "$(freeze_gate)" "the freeze did not clear when production caught up"
  assert_contains "$(FAKE_VERSION_FAIL=1 freeze_gate)" "unknown o/r production version unreadable" "an unreachable version URL did not read unknown"
  assert_contains "$(FAKE_VERSION_FAIL=1 freeze_gate)" "[0]" "unknown changed the exit status"
  assert_contains "$(FAKE_VERSION_BODY='not json' freeze_gate)" "unknown o/r production version unreadable" "a body that is not JSON did not read unknown"
  assert_contains "$(FAKE_VERSION_BODY='{"build": 4}' freeze_gate)" "unknown o/r production version unreadable" "a body with no version did not read unknown"
  git -C "$PROJECT" rm -q VERSION
  git -C "$PROJECT" -c user.name=t -c user.email=t@example.test commit -q -m "drop VERSION"
  git -C "$PROJECT" update-ref refs/remotes/origin/main HEAD
  assert_contains "$(freeze_gate)" "unknown o/r origin/main:VERSION is unreadable" "a missing main VERSION did not read unknown"
  rm -f "$GATE_HOME/config/pr-freeze"
  pass "until-live holds while production differs from origin/main:VERSION, opens when they match, and reads unknown, never open, when either side is unreadable"
}

test_brief_with_no_pr_passes_the_task_id_to_the_gate() {
  local home="$TMP_ROOT/home" file
  mkdir -p "$home/data" "$home/config"
  rm -f "$home/config/ci-slots" "$home/config/pr-freeze"
  brief nopr-plain no-mistakes || fail "the plain brief did not scaffold"
  assert_no_grep "CI slots check" "$home/data/nopr-plain/brief.md" "a brief with no slots, freeze or order carries the gate"
  assert_no_regex "^No PR:" "$home/data/nopr-plain/brief.md" "a plain brief carries a No PR line"
  brief nopr-t1 no-mistakes --no-pr 'push-only: Lee asked for the branch only' || fail "the --no-pr brief did not scaffold"
  file="$home/data/nopr-t1/brief.md"
  assert_grep "No PR: push-only: Lee asked for the branch only" "$file" "the brief lacks the No PR line"
  assert_grep "CI slots check: this task has a no-PR order" "$file" "a --no-pr brief lacks the gate"
  assert_grep "gate . r nopr-t1" "$file" "the gate command does not pass the task id"
  assert_grep "no PR (no-PR order)" "$file" "a --no-pr brief does not report the no-PR order on its done line"
  assert_no_grep "no PR (CI slots)" "$file" "a --no-pr brief parks its branch for a later release"
  assert_no_grep "firstmate opens the pull request" "$file" "a --no-pr brief promises a later pull request"
  brief nopr-t2 no-mistakes --no-pr x --pr-drain cve --linear PC-1 2>/dev/null || brief nopr-t2 no-mistakes --no-pr x --pr-drain restack || fail "the exempt-class --no-pr brief did not scaffold"
  assert_grep "gate . r nopr-t2" "$home/data/nopr-t2/brief.md" "an exempt class dropped the gate from a --no-pr brief"
  brief nopr-bad no-mistakes --no-pr '' && fail "an empty --no-pr reason was accepted"
  brief nopr-bad no-mistakes --no-pr $'two\nlines' && fail "a two-line --no-pr reason was accepted"
  FM_HOME="$home" "$ROOT/bin/fm-brief.sh" nopr-scout r --scout --no-pr x >/dev/null 2>&1 && fail "--no-pr was accepted on a scout"
  printf '%s\n' Freeze > "$home/config/pr-freeze"
  brief nopr-freeze no-mistakes || fail "the freeze brief did not scaffold"
  assert_grep "gate . r nopr-freeze" "$home/data/nopr-freeze/brief.md" "a brief for a project with a freeze file lacks the gate with the task id"
  assert_grep "If it prints \`hold\` or \`unknown\`" "$home/data/nopr-freeze/brief.md" "a freeze brief opens a pull request when the freeze cannot be read"
  rm -f "$home/config/pr-freeze"
  pass "--no-pr writes the No PR line and a brief carries the gate with the task id; a freeze file adds the gate too; scouts and empty reasons are refused"
}

fm_test_run \
  test_drain_starts_at_eight_and_lifts_only_at_six \
  test_a_missing_or_unreadable_record_never_opens_the_drain_at_seven \
  test_two_machines_read_one_drain_record \
  test_the_crossing_record_names_the_count_that_released_the_drain \
  test_a_machine_without_label_access_never_reads_the_drain_off \
  test_drain_applies_only_to_listed_projects \
  test_non_github_origin_is_not_applicable \
  test_classes_are_validated \
  test_open_count_reads_one_repository \
  test_open_leaves_drafts_out_of_the_count \
  test_gate_holds_a_non_exempt_pr_opening_only_while_the_drain_is_on \
  test_branch_cap_is_twice_the_pr_cap_and_branch_prs_counts_every_working_branch \
  test_gate_holds_for_a_task_no_pr_order \
  test_gate_holds_for_a_freeze_file \
  test_gate_runs_a_home_declared_pre_open_check \
  test_freeze_until_live_follows_the_production_version \
  test_brief_with_no_pr_passes_the_task_id_to_the_gate \
  test_label_held_prs_leave_the_slot_count \
  test_every_home_counts_the_same_prs \
  test_branches_ahead_lists_unowned_code_ahead_of_staging \
  test_a_pile_is_left_out_and_its_members_count_in_every_subcommand \
  test_a_pile_is_left_out_whatever_its_body_title_or_draft_state \
  test_a_stack_counts_once \
  test_a_release_promotion_pr_is_left_out \
  test_config_pr_drain_off_switches_only_the_drain_off \
  test_brief_carries_the_ci_slots_gate_only_when_slots_are_declared \
  test_slots_classes_are_the_urgent_and_landing_ones \
  test_lee_explicit_evidence_needs_a_quote_and_a_timestamp \
  test_security_needs_the_label_and_urgent_or_high_priority \
  test_security_reads_linear_graphql_without_echoing_the_credential \
  test_security_brief_needs_a_linear_item \
  test_brief_tells_workers_to_check_drain_before_a_pr
