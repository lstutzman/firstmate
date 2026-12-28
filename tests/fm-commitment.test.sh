#!/usr/bin/env bash
# Behavior tests for bin/fm-commitment.sh: the register it writes, what it refuses, and retire.
# The officer's evaluation of these rows is covered in tests/fm-officer-page-check.test.sh.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

COMMIT="$ROOT/bin/fm-commitment.sh"
TMP_ROOT=$(fm_test_tmproot fm-commitment)
HOME_DIR="$TMP_ROOT/quartermaster"
REG="$HOME_DIR/data/standing-commitments.json"
mkdir -p "$HOME_DIR/data"
HOOK="$TMP_ROOT/landing-hook.sh"
printf '#!/bin/sh\nexec gate-ledger.py "$@"\n' > "$HOOK"

commit() {  # <args...>: runs the recorder in the fixture home
  FM_HOME="$HOME_DIR" bash "$COMMIT" "$@"
}

add() {  # <id> <enforcement> <verify> [extra args]: records one row with fixed words
  local id=$1 enf=$2 ver=$3
  shift 3
  commit add --id "$id" --commitment "Landing runs the ledger on every red pile" \
    --lee-words 'Lee, main chat, 2026-11-25: "from now on"' --enforcement "$enf" --verify "$ver" "$@"
}

test_add_records_one_row_with_every_field() {
  add landing-ledger "file:$HOOK#contains=gate-ledger.py" 'log:/var/log/landing/*.log;regex=^==> dotnet build(?!.*skipped);max-count=1;max-age=48h' \
    >/dev/null 2>&1 || fail "a well-formed row was refused"
  python3 -I - "$REG" "$HOOK" <<'PY' || fail "the stored row is wrong"
import json, re, sys
doc = json.load(open(sys.argv[1]))
assert doc["version"] == 1 and len(doc["rows"]) == 1, doc
r = doc["rows"][0]
assert r["id"] == "landing-ledger" and r["owner"] == "quartermaster", r
assert r["commitment"] == "Landing runs the ledger on every red pile", r
assert r["lee_words"] == 'Lee, main chat, 2026-11-25: "from now on"', r
assert r["enforcement"] == "file:%s#contains=gate-ledger.py" % sys.argv[2], r
assert r["verify"].endswith(";max-count=1;max-age=48h") and r["retired"] is None, r
assert re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ", r["recorded_at"]), r
PY
  pass "add stores the commitment, Lee's words, owner (this home by default), both specs and recorded_at"
}

test_a_row_may_be_recorded_for_another_home() {
  add navigator-hook none none --owner navigator >/dev/null 2>&1 || fail "an owner-relayed row was refused"
  assert_equals "navigator" "$(jq -r '.rows[] | select(.id == "navigator-hook") | .owner' "$REG")" "the owner is the named home"
  pass "add records a row on another home's behalf"
}

test_memory_and_none_are_accepted() {
  add slarti-memory memory none --owner slarti >/dev/null 2>&1 || fail "memory enforcement must be accepted"
  add no-proof none none >/dev/null 2>&1 || fail "none enforcement and none verification must be accepted"
  pass "memory and none specs are accepted (and always red when the officer evaluates them)"
}

test_malformed_specs_are_refused() {
  local out
  out=$(add bad-1 'script:/x' none 2>&1) && fail "an unknown enforcement type must be refused"
  assert_contains "$out" "enforcement must be" "the refusal names the enforcement grammar"
  out=$(add bad-2 'file:relative/path' none 2>&1) && fail "a relative enforcement path must be refused"
  assert_contains "$out" "must be absolute" "the refusal names the path rule"
  out=$(add bad-3 "file:$HOOK#contains=" none 2>&1) && fail "an empty contains literal must be refused"
  out=$(add bad-4 "file:$TMP_ROOT/no-such-hook.sh" none 2>&1) && fail "an enforcement file that does not exist must be refused"
  assert_contains "$out" "does not exist" "the refusal says the file is missing"
  out=$(add bad-5 "file:$HOOK#contains=never-in-it" none 2>&1) && fail "an enforcement file lacking the literal must be refused"
  assert_contains "$out" "lacks the required text" "the refusal says the check is not wired in"
  out=$(add bad-6 none 'sql:select 1' 2>&1) && fail "an unknown verify type must be refused"
  out=$(add bad-7 none 'file:relative/*.log' 2>&1) && fail "a relative verify path must be refused"
  out=$(add bad-8 none 'file:/x/*.log;max-age=0h' 2>&1) && fail "max-age of 0 must be refused"
  out=$(add bad-9 none 'file:/x/*.log;max-age=6' 2>&1) && fail "max-age without h must be refused"
  out=$(add bad-10 none 'log:/x/a.log' 2>&1) && fail "a log spec with no regex must be refused"
  out=$(add bad-11 none 'log:/x/a.log;regex=(unclosed' 2>&1) && fail "a regex that does not compile must be refused"
  assert_contains "$out" "does not compile" "the refusal names the regex"
  out=$(add bad-12 none 'log:/x/a.log;regex=x;max-count=many' 2>&1) && fail "a non-numeric max-count must be refused"
  out=$(add bad-13 none 'status:;regex=x' 2>&1) && fail "a status spec with no home must be refused"
  out=$(add bad-14 none 'status:navigator;regex=x;max-count=1' 2>&1) && fail "max-count on a status spec must be refused"
  out=$(add 'Bad Id' none none 2>&1) && fail "an id that is not a slug must be refused"
  out=$(commit add --id missing-fields --enforcement none 2>&1) && fail "a row with missing fields must be refused"
  assert_contains "$out" "--commitment" "the refusal names the missing flag"
  out=$(commit add --id multi --commitment $'two\nlines' --lee-words w --enforcement none --verify none 2>&1) && fail "a multi-line commitment must be refused"
  assert_equals "0" "$(jq '[.rows[] | select(.id | startswith("bad-") or . == "multi" or . == "missing-fields")] | length' "$REG")" "no refused row is recorded"
  pass "malformed or unfulfilled specs and fields are refused and record nothing"
}

test_a_home_relative_enforcement_path_resolves_under_home() {
  local fakehome out
  fakehome="$TMP_ROOT/fake-user-home"
  mkdir -p "$fakehome/.claude/hooks"
  printf 'BLOCKED (fixture)\n' > "$fakehome/.claude/hooks/guard.sh"
  HOME="$fakehome" add home-ok 'file:~/.claude/hooks/guard.sh#contains=BLOCKED (fixture)' none >/dev/null 2>&1 \
    || fail "a ~/ enforcement path to a file under HOME was refused"
  out=$(HOME="$fakehome" add home-missing 'file:~/.claude/hooks/no-such-guard.sh' none 2>&1) \
    && fail "a ~/ enforcement path to a missing file must be refused"
  assert_contains "$out" "$fakehome/.claude/hooks/no-such-guard.sh does not exist" "the refusal names the missing file under HOME"
  out=$(HOME="$fakehome" add home-user 'file:~lee/.claude/hooks/guard.sh' none 2>&1) && fail "a ~user path must be refused"
  assert_contains "$out" "must be absolute" "only a leading ~/ is expanded"
  pass "a file: enforcement path with a leading ~/ resolves under HOME, and a missing file there is still refused"
}

test_a_regex_may_hold_a_semicolon_and_options_follow_it() {
  add semi none 'log:/x/*.log;regex=a;b;max-count=2;max-age=6h' >/dev/null 2>&1 || fail "a regex with a semicolon must be accepted"
  add status-ok none 'status:navigator;regex=^done;max-age=12h' >/dev/null 2>&1 || fail "a status spec must be accepted"
  add file-ok none 'file:/x/receipts/*.json;max-age=26h' >/dev/null 2>&1 || fail "a file spec with max-age must be accepted"
  pass "log, status and file verify specs parse, including a regex with ; before the options"
}

test_a_duplicate_id_is_refused_and_retire_keeps_the_row() {
  local out
  out=$(add landing-ledger none none 2>&1) && fail "a duplicate id must be refused"
  assert_contains "$out" "exists already" "the refusal names the duplicate"
  commit retire --id landing-ledger --reason 'replaced by a hook' >/dev/null 2>&1 || fail "retire was refused"
  assert_equals "replaced by a hook" "$(jq -r '.rows[] | select(.id == "landing-ledger") | .retired.reason' "$REG")" "retire records the reason"
  assert_contains "$(jq -r '.rows[] | select(.id == "landing-ledger") | .retired.at' "$REG")" "T" "retire records when"
  out=$(add landing-ledger none none 2>&1) && fail "a retired row's id stays taken"
  out=$(commit retire --id landing-ledger --reason again 2>&1) && fail "retiring twice must be refused"
  out=$(commit retire --id no-such-row --reason x 2>&1) && fail "retiring an unknown row must be refused"
  out=$(commit retire --id navigator-hook 2>&1) && fail "retire without a reason must be refused"
  pass "a duplicate or retired id is refused; retire marks the row and never deletes it"
}

test_list_shows_active_rows_and_all_on_request() {
  local out
  out=$(commit list)
  assert_not_contains "$out" "landing-ledger" "a retired row is not listed by default"
  assert_contains "$out" "navigator-hook" "an active row is listed"
  assert_contains "$(commit list --all)" "landing-ledger	quartermaster	retired" "--all lists the retired row with its state"
  assert_equals "true" "$(commit list --all --json | jq 'map(.id) | index("landing-ledger") != null')" "--json lists rows as JSON"
  pass "list shows active rows, and retired ones with --all"
}

test_an_unreadable_register_is_not_overwritten() {
  local out
  printf 'not json' > "$REG"
  out=$(add after-corruption none none 2>&1) && fail "add must not overwrite an unreadable register"
  assert_equals "not json" "$(cat "$REG")" "the unreadable register is left as it was"
  pass "an unreadable register stops add and is left untouched"
}

# ---- Lee rules: the rules seed file, typed outcome checks and the rating -------------------------------------------

THIS_TEST="tests/fm-commitment.test.sh"

new_home() {  # <name>: an empty fixture home; echoes its path
  local dir="$TMP_ROOT/$1"
  mkdir -p "$dir/data"
  printf '%s' "$dir"
}

rules_json() {  # <file> <python expression building the rules list from `rule(n, **overrides)`>: writes a rules seed file
  python3 -I - "$1" "$2" <<'PY'
import json, sys
def rule(n, **kw):
    r = {"id": "r%d-test" % n, "rule": n, "owner": "quartermaster", "commitment": "Rule %d" % n, "lee_words": "Lee, 2026-12-13: \"words %d\"" % n,
         "source": "a source", "enforcement": "none", "refusal": "none quoted", "checks": []}
    r.update(kw)
    return r
json.dump({"version": 1, "rules": eval(sys.argv[2])}, open(sys.argv[1], "w"))
PY
}

fake_gh() {  # <dir>: a gh-axi that answers GET /search/issues from <dir>/gh-mode (a number, fail or junk) and logs its arguments
  local fakebin
  fakebin=$(fm_fakebin "$1")
  cat > "$fakebin/gh-axi" <<SH
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$1/gh.calls"
mode=\$(cat "$1/gh-mode")
case "\$mode" in
  fail) echo "HTTP 502: bad gateway" >&2; exit 1 ;;
  junk) echo "not a number" ;;
  *) echo "\$mode" ;;
esac
SH
  chmod +x "$fakebin/gh-axi"
  printf '%s' "$fakebin"
}

colours_of() {  # <home> [PATH prefix]: "<id>=<colour> ..." from check --json
  FM_HOME="$1" PATH="${2:-$PATH}" bash "$COMMIT" check --json | jq -r 'sort_by(.id) | map("\(.id)=\(.colour)") | join(" ")'
}

test_seed_records_the_tracked_rules_and_is_idempotent() {
  local home out
  home=$(new_home seed-all)
  out=$(FM_HOME="$home" bash "$COMMIT" seed 2>&1) || fail "seeding the tracked rules was refused: $out"
  assert_equals "12" "$(jq '[.rows[] | select(.kind == "lee-rule")] | length' "$home/data/standing-commitments.json")" "every rule becomes a row"
  assert_equals "1 2 3 4 5 6 7 9 10 11 12 13" "$(jq -r '[.rows[].rule] | sort | map(tostring) | join(" ")' "$home/data/standing-commitments.json")" "the rows number the rules 1 to 13, with 8 retired from the file"
  assert_equals "true" "$(jq '[.rows[] | (.lee_words | length > 0) and (.source | length > 0) and (.refusal | length > 0) and (.owner | length > 0)] | all' "$home/data/standing-commitments.json")" "each row carries his words, source, refusal and owner"
  out=$(FM_HOME="$home" bash "$COMMIT" seed) || fail "a second seed failed"
  assert_equals "12" "$(grep -c '^unchanged ' <<<"$out")" "seeding again changes nothing"
  assert_equals "0" "$(jq '[.rows[] | select(.history)] | length' "$home/data/standing-commitments.json")" "a repeat seed records no history"
  pass "seed records the 12 tracked rules once, each with Lee's words, source, refusal and owner, and a repeat seed changes nothing"
}

test_check_refreshes_rule_rows_from_the_rules_file_without_writing_the_register() {
  local home file before out
  home=$(new_home refresh)
  file="$TMP_ROOT/refresh.json"
  rules_json "$file" '[rule(1, enforcement="none")]'
  FM_HOME="$home" bash "$COMMIT" seed --file "$file" >/dev/null || fail "the first seed failed"
  assert_equals "r1-test=red" "$(FM_LEE_RULES_FILE="$file" colours_of "$home")" "an unwired rule is red"
  rules_json "$file" '[rule(1, enforcement="repo:bin/fm-commitment.sh#contains=exec python3")]'
  before=$(cat "$home/data/standing-commitments.json")
  assert_equals "r1-test=amber" "$(FM_LEE_RULES_FILE="$file" colours_of "$home")" "a rules file edited after seeding is judged with no hand-run seed"
  assert_equals "$before" "$(cat "$home/data/standing-commitments.json")" "and check writes nothing to the register"
  out=$(FM_HOME="$home" bash "$COMMIT" seed --file "$file") || fail "a later seed failed"
  assert_contains "$out" "updated r1-test" "seed still sees the row as changed, so it stays the only writer"
  printf 'not json' > "$file"
  assert_equals "r1-test=amber" "$(FM_LEE_RULES_FILE="$file" colours_of "$home")" "a malformed rules file leaves the row as recorded"
  pass "check refreshes Lee-rule rows from the rules file in memory, never writes the register, and keeps the rows as recorded when the file is bad"
}

test_seed_updates_a_changed_rule_with_history_and_refuses_a_bad_file() {
  local home file out before
  home=$(new_home seed-update)
  file="$TMP_ROOT/seed-update.json"
  rules_json "$file" '[rule(1), rule(2)]'
  FM_HOME="$home" bash "$COMMIT" seed --file "$file" >/dev/null || fail "the first seed failed"
  rules_json "$file" '[rule(1, enforcement="repo:bin/fm-commitment.sh#contains=exec python3", refusal_test="'"$THIS_TEST"'::test_seed_updates_a_changed_rule_with_history_and_refuses_a_bad_file"), rule(2)]'
  out=$(FM_HOME="$home" bash "$COMMIT" seed --file "$file") || fail "the changed seed failed"
  assert_contains "$out" "updated r1-test (enforcement, refusal_test)" "the update names the changed fields"
  assert_contains "$out" "unchanged r2-test" "an untouched rule is left alone"
  assert_equals "enforcement refusal_test" "$(jq -r '.rows[] | select(.id == "r1-test") | .history[0].changed | join(" ")' "$home/data/standing-commitments.json")" "the row's history records the change"
  assert_equals "repo:bin/fm-commitment.sh#contains=exec python3" "$(jq -r '.rows[] | select(.id == "r1-test") | .enforcement' "$home/data/standing-commitments.json")" "the field holds the new value"
  rules_json "$file" '[rule(1), rule(2)]'
  FM_HOME="$home" bash "$COMMIT" seed --file "$file" >/dev/null || fail "dropping the optional fields failed"
  assert_equals "null" "$(jq -c '.rows[] | select(.id == "r1-test") | .refusal_test' "$home/data/standing-commitments.json")" "a field dropped from the seed is dropped from the row"
  before=$(cat "$home/data/standing-commitments.json")
  for bad in 'rule(1, checks=[{"id": "c", "kind": "gh", "repo": "o/r", "q": "is:pr"}])' \
             'rule(1, checks=[{"id": "c", "kind": "git", "args": ["push"], "max": 1}])' \
             'rule(1, checks=[{"id": "c", "kind": "git", "args": ["log", "--output=x"], "max": 1}])' \
             'rule(1, checks=[{"id": "c", "kind": "gh", "repo": "o/r", "q": "x", "max": 1}, {"id": "c", "kind": "gh", "repo": "o/r", "q": "y", "max": 1}])' \
             'rule(1, checks=[{"id": "c", "kind": "ftp", "max": 1}])' \
             'rule(1, refusal_test="tests/x.test.sh::test_x")' \
             'rule(1, checks=[{"id": "c", "kind": "backlog", "home": "x", "max": 0}])' \
             'rule(1, checks=[{"id": "c", "kind": "backlog", "home": "x", "regex": "", "max": 0}])' \
             'rule(1, enforcement="repo:/etc/passwd")' \
             'rule(1, enforcement="repo:../x")' \
             'rule(1, owner="Bad Owner")' \
             'rule(1), rule(1)' \
             'rule(1), rule(2, rule=1)' \
             'rule(1, surprise="x")'; do
    rules_json "$file" "[$bad]"
    out=$(FM_HOME="$home" bash "$COMMIT" seed --file "$file" 2>&1) && fail "a bad seed was accepted: $bad"
    assert_contains "$out" "fm-commitment.sh:" "the refusal is the recorder's own: $bad"
  done
  assert_equals "$before" "$(cat "$home/data/standing-commitments.json")" "a refused seed records nothing"
  pass "seed updates a changed rule with a history entry, drops removed fields, and refuses malformed rules and checks without touching the register"
}

test_check_colours_follow_tested_refusals_and_checks() {
  local home file out fakebin
  home=$(new_home colours)
  file="$TMP_ROOT/colours.json"
  fakebin=$(fake_gh "$TMP_ROOT/colours-gh")
  printf '0' > "$TMP_ROOT/colours-gh/gh-mode"
  local enf='repo:bin/fm-commitment.sh#contains=exec python3'
  local ref="$THIS_TEST::test_check_colours_follow_tested_refusals_and_checks"
  local gh='{"id": "c", "kind": "gh", "repo": "o/r", "q": "is:pr", "max": 0}'
  rules_json "$file" "[rule(1, enforcement='$enf', refusal_test='$ref'),
    rule(2, enforcement='$enf', refusal_test='$THIS_TEST::test_no_such_function'),
    rule(3, enforcement='$enf'),
    rule(4),
    rule(5, enforcement='repo:bin/fm-commitment.sh#contains=text that is not in the file', refusal_test='$ref'),
    rule(6, enforcement='$enf', refusal_test='$ref', scope_gap='covers one path only'),
    rule(7, enforcement='$enf', refusal_test='$ref', scope_gap='covers one path only', checks=[$gh]),
    rule(8, checks=[$gh]),
    rule(9, enforcement='$enf', refusal_test='$ref', checks=[$gh])]"
  FM_HOME="$home" bash "$COMMIT" seed --file "$file" >/dev/null || fail "the fixture rules were refused"
  assert_equals "r1-test=green r2-test=amber r3-test=amber r4-test=red r5-test=red r6-test=amber r7-test=green r8-test=green r9-test=green" \
    "$(colours_of "$home" "$fakebin:$PATH")" \
    "colours: a tested refusal is green, an untested or unresolved one amber, a lost enforcement point or no watch red, a gap caps a tested refusal and not a passing check"
  out=$(FM_HOME="$home" bash "$COMMIT" check --id r2-test)
  assert_contains "$out" "refusal test: refusal test test_no_such_function is not defined" "an unresolved test names what is missing"
  out=$(FM_HOME="$home" bash "$COMMIT" check --id r5-test)
  assert_contains "$out" "enforcement: enforcement file" "a lost enforcement point is named"
  pass "check rates a row green only from a tested refusal or a passing outcome check, never because a file exists"
}

test_a_failed_read_is_amber_and_never_a_zero_count() {
  local home file fakebin out
  home=$(new_home gh-read)
  file="$TMP_ROOT/gh-read.json"
  fakebin=$(fake_gh "$TMP_ROOT/gh-read-bin")
  rules_json "$file" '[rule(1, checks=[{"id": "none-allowed", "kind": "gh", "repo": "o/r", "q": "is:pr is:merged merged:>={-7d} NOT PC", "max": 0, "label": "L"}]),
                        rule(2, checks=[{"id": "at-least-two", "kind": "gh", "repo": "o/r", "q": "is:pr", "min": 2}])]'
  FM_HOME="$home" bash "$COMMIT" seed --file "$file" >/dev/null || fail "the fixture rules were refused"
  printf 'fail' > "$TMP_ROOT/gh-read-bin/gh-mode"
  assert_equals "r1-test=amber r2-test=amber" "$(colours_of "$home" "$fakebin:$PATH")" "an unreadable GitHub is amber, even where a count of 0 would pass max=0"
  out=$(FM_HOME="$home" PATH="$fakebin:$PATH" bash "$COMMIT" check --id r1-test)
  assert_contains "$out" "unread: GitHub read failed (exit 1): HTTP 502" "the result says the read failed and why"
  printf 'junk' > "$TMP_ROOT/gh-read-bin/gh-mode"
  assert_equals "r1-test=amber r2-test=amber" "$(colours_of "$home" "$fakebin:$PATH")" "an answer that is not a number is amber"
  printf '0' > "$TMP_ROOT/gh-read-bin/gh-mode"
  assert_equals "r1-test=green r2-test=red" "$(colours_of "$home" "$fakebin:$PATH")" "valid input after the failure: 0 passes max=0 and fails min=2"
  printf '3' > "$TMP_ROOT/gh-read-bin/gh-mode"
  assert_equals "r1-test=red r2-test=green" "$(colours_of "$home" "$fakebin:$PATH")" "3 fails max=0 and passes min=2"
  out=$(FM_HOME="$home" PATH="$fakebin:$PATH" bash "$COMMIT" check --id r1-test --json)
  assert_equals "gh-axi api GET /search/issues?q=repo:o/r is:pr is:merged merged:>=$(date -u -d '7 days ago' +%F) NOT PC" "$(jq -r '.[0].checks[0].query' <<<"$out")" "the evidence carries the query with the date filled in"
  assert_contains "$(jq -r '.[0].checks[0].link' <<<"$out")" "https://github.com/o/r/pulls?q=" "the evidence carries a GitHub link"
  assert_equals "3 (limit max 0)" "$(jq -r '.[0].checks[0].result' <<<"$out")" "the evidence carries the result"
  assert_no_grep 'POST\|PUT\|PATCH\|DELETE' "$TMP_ROOT/gh-read-bin/gh.calls" "a check makes only GET reads"
  pass "a failed or unreadable GitHub read is amber, never a zero count; valid input afterwards is rated on its count; the evidence is the query, result and link"
}

test_linear_checks_read_the_team_without_echoing_the_credential() {
  local home file out port token='Bearer lin_api_test_SECRET_9f3c' server="$TMP_ROOT/linear-server.py" fakebin
  home=$(new_home linear-read)
  file="$TMP_ROOT/linear-read.json"
  fakebin=$(fm_fakebin "$TMP_ROOT/linear-bin")
  cat > "$fakebin/linear-token" <<SH
#!/usr/bin/env bash
[ "\$*" = "header --print-to-pipe" ] || exit 2
[ ! -e "$TMP_ROOT/linear-no-token" ] || exit 1
printf '%s\n' '$token'
SH
  chmod +x "$fakebin/linear-token"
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
  rules_json "$file" '[rule(1, checks=[{"id": "open-bugs", "kind": "linear", "team": "FLEET", "filter": {"state": {"type": {"eq": "started"}}}, "max": 2}])]'
  FM_HOME="$home" bash "$COMMIT" seed --file "$file" >/dev/null || fail "the fixture rules were refused"
  live() {  # <status> <answer>: the rule's colour and the combined output for one stubbed Linear answer
    printf '%s\n%s' "$1" "$2" > "$TMP_ROOT/linear-answer"
    FM_HOME="$home" PATH="$fakebin:$PATH" FM_COMMITMENT_LINEAR_URL="http://127.0.0.1:$port/graphql" bash "$COMMIT" check --json 2>&1
  }
  out=$(live 200 '{"data":{"organization":{"urlKey":"acme"},"issues":{"nodes":[{"identifier":"FLEET-1"},{"identifier":"FLEET-2"}],"pageInfo":{"hasNextPage":false}}}}')
  assert_equals "green" "$(jq -r '.[0].colour' <<<"$out")" "2 items pass max=2"
  assert_equals "https://linear.app/acme/team/FLEET/all" "$(jq -r '.[0].checks[0].link' <<<"$out")" "the evidence links the team"
  python3 -I -c 'import json, sys
r = json.load(open(sys.argv[1]))
assert r["authorization"] == sys.argv[2], "the linear-token header was not sent"
assert r["body"]["variables"]["filter"] == {"state": {"type": {"eq": "started"}}, "team": {"key": {"eq": "FLEET"}}}, r["body"]' "$TMP_ROOT/linear-request.json" "$token" \
    || fail "the GraphQL request did not carry the credential and the team filter"
  assert_not_contains "$out" "SECRET" "the credential is never printed"
  out=$(live 200 '{"data":{"organization":{"urlKey":"acme"},"issues":{"nodes":[{"identifier":"A"},{"identifier":"B"},{"identifier":"C"}],"pageInfo":{"hasNextPage":false}}}}')
  assert_equals "red" "$(jq -r '.[0].colour' <<<"$out")" "3 items fail max=2"
  out=$(live 200 '{"data":{"organization":{"urlKey":"acme"},"issues":{"nodes":[{"identifier":"A"},{"identifier":"B"}],"pageInfo":{"hasNextPage":true}}}}')
  assert_equals "red" "$(jq -r '.[0].colour' <<<"$out")" "a page that reaches max with more behind it fails"
  out=$(live 200 '{"data":{"organization":{"urlKey":"acme"},"issues":{"nodes":[{"identifier":"A"}],"pageInfo":{"hasNextPage":true}}}}')
  assert_equals "amber" "$(jq -r '.[0].colour' <<<"$out")" "a page under max with more behind it has an unknown count"
  for answer in '500|{"data":null}' '200|{"data":null,"errors":[{"message":"Entity not found"}]}' '200|not json' '200|{"data":{"issues":{"nodes":null}}}'; do
    out=$(live "${answer%%|*}" "${answer#*|}")
    assert_equals "amber" "$(jq -r '.[0].colour' <<<"$out")" "an unreadable Linear answer is amber: $answer"
    assert_not_contains "$out" "SECRET" "the credential is never printed on a failure"
  done
  : > "$TMP_ROOT/linear-no-token"
  out=$(live 200 '{"data":{"organization":{"urlKey":"acme"},"issues":{"nodes":[],"pageInfo":{"hasNextPage":false}}}}')
  assert_equals "amber" "$(jq -r '.[0].colour' <<<"$out")" "no credential is amber, never a zero count"
  rm -f "$TMP_ROOT/linear-no-token"
  out=$(live 200 '{"data":{"organization":{"urlKey":"acme"},"issues":{"nodes":[],"pageInfo":{"hasNextPage":false}}}}')
  assert_equals "green" "$(jq -r '.[0].colour' <<<"$out")" "valid input after the failures: 0 items pass max=2"
  kill "$LINEAR_SERVER_PID" 2>/dev/null || true
  pass "a Linear check reads one team through linear-token and GraphQL, rates its count, never echoes the credential, and is amber when unread"
}

test_git_and_backlog_checks_read_this_checkout_and_a_home_backlog() {
  local home file out
  home=$(new_home qm-backlog)
  file="$TMP_ROOT/git-backlog.json"
  printf '# Backlog\n- [ ] a - one (repo: firstmate)\n- [ ] b - two (repo: other)\n' > "$home/data/backlog.md"
  rules_json "$file" '[rule(1, checks=[{"id": "has-history", "kind": "git", "args": ["rev-list", "--count", "HEAD"], "min": 1}]),
                        rule(2, checks=[{"id": "one-firstmate", "kind": "backlog", "home": "qm-backlog", "regex": "repo: firstmate", "min": 1, "max": 1}]),
                        rule(3, checks=[{"id": "two-firstmate", "kind": "backlog", "home": "qm-backlog", "regex": "repo: firstmate", "min": 2}]),
                        rule(4, checks=[{"id": "elsewhere", "kind": "backlog", "home": "no-such-home", "regex": "x", "max": 0}])]'
  FM_HOME="$home" bash "$COMMIT" seed --file "$file" >/dev/null || fail "the fixture rules were refused"
  assert_equals "r1-test=green r2-test=green r3-test=red r4-test=amber" "$(colours_of "$home")" \
    "git and backlog counts are rated, and a home that is not read is amber"
  out=$(FM_HOME="$home" bash "$COMMIT" check --id r2-test --json)
  assert_equals "file:$home/data/backlog.md" "$(jq -r '.[0].checks[0].link' <<<"$out")" "a backlog check links its file"
  rm "$home/data/backlog.md"
  assert_equals "r1-test=green r2-test=amber r3-test=amber r4-test=amber" "$(colours_of "$home")" "a missing backlog is amber, never an empty count"
  pass "a git check counts a read-only git answer from this checkout and a backlog check counts matching lines of a home's backlog; an unreadable one is amber"
}

test_a_stack_check_is_red_for_related_open_prs_with_none_stacked() {
  local home file out port fakebin dir="$TMP_ROOT/stack" server="$TMP_ROOT/stack-server.py" now old
  home=$(new_home stack)
  file="$TMP_ROOT/stack.json"
  mkdir -p "$dir"
  fakebin=$(fm_fakebin "$dir")
  now=$(date -u +%FT%TZ)
  old=$(date -u -d '5 days ago' +%FT%TZ)
  cat > "$fakebin/gh-axi" <<SH
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$dir/gh.calls"
[ ! -e "$dir/gh-fail" ] || { echo "HTTP 502: bad gateway" >&2; exit 1; }
case "\$*" in
  */issues/*/comments*) jq -Rc . "$dir/comments-\$(printf '%s' "\$*" | sed 's|.*/issues/\([0-9]*\)/comments.*|\1|').txt" 2>/dev/null || true ;;
  */pulls/*/files*) [ ! -e "$dir/files-fail" ] || { echo "HTTP 502: bad gateway" >&2; exit 1; }; jq -Rc 'split("\\t")' "$dir/files-\$(printf '%s' "\$*" | sed 's|.*/pulls/\([0-9]*\)/files.*|\1|').txt" 2>/dev/null || true ;;
  *state=closed*page=1\ *) cat "$dir/closed.jsonl" 2>/dev/null || true ;;
  *state=closed*) ;;
  *) cat "$dir/pulls.jsonl" ;;
esac
SH
  cat > "$fakebin/linear-token" <<SH
#!/usr/bin/env bash
printf 'Bearer lin_api_stack_SECRET\n'
SH
  chmod +x "$fakebin/gh-axi" "$fakebin/linear-token"
  cat > "$server" <<'SERVER'
import http.server, json, os, sys
root = sys.argv[1]
class Handler(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        if os.path.exists(f'{root}/linear-fail'):
            self.send_response(500)
            self.end_headers()
            return
        db = json.load(open(f'{root}/linear.json'))
        flt = body['variables']['filter']
        team = flt['team']['key']['eq']
        nodes = []
        for number in flt['number']['in']:
            ident = f'{team}-{number}'
            item = db.get(ident)
            if item is None:
                continue
            nodes.append({'identifier': ident,
                          'parent': {'identifier': item['parent']} if item.get('parent') else None,
                          'relations': {'nodes': [{'type': 'blocks', 'relatedIssue': {'identifier': o}} for o in item.get('blocks', [])]},
                          'inverseRelations': {'nodes': [{'type': 'blocks', 'issue': {'identifier': o}} for o in item.get('blocked_by', [])]}})
        self.send_response(200)
        self.send_header('Content-Type', 'application/json')
        self.end_headers()
        self.wfile.write(json.dumps({'data': {'issues': {'nodes': nodes[:body['variables']['first']]}}}).encode())
    def log_message(self, *args):
        pass
server = http.server.HTTPServer(('127.0.0.1', 0), Handler)
with open(f'{root}/port.tmp', 'w') as f:
    f.write(str(server.server_port))
os.rename(f'{root}/port.tmp', f'{root}/port')
server.serve_forever()
SERVER
  python3 -I "$server" "$dir" >/dev/null 2>&1 &
  STACK_SERVER_PID=$!
  trap 'kill "$STACK_SERVER_PID" 2>/dev/null; fm_test_cleanup' EXIT
  for _ in $(seq 50); do [ -s "$dir/port" ] && break; sleep 0.1; done
  port=$(cat "$dir/port") || fail "the stub Linear server did not start"
  rules_json "$file" '[rule(1, checks=[{"id": "unstacked", "kind": "stack", "repo": "o/r", "team": "PC", "window_hours": 48, "max": 0}])]'
  FM_HOME="$home" bash "$COMMIT" seed --file "$file" >/dev/null || fail "the fixture rules were refused"
  pr() {  # <number> <title> <head> <base> <updated> [closed] [sha] [note...]: one pull request line as the GitHub read returns it
    local n=$1 t=$2 h=$3 b=$4 u=$5 c=${6:-} sha=${7:-}
    shift $(( $# < 7 ? $# : 7 ))
    jq -nc --argjson n "$n" --arg t "$t" --arg h "$h" --arg b "$b" --arg u "$u" --arg c "$c" --arg s "$sha" '$ARGS.positional as $notes |
      {n: $n, h: $h, b: $b, t: $t, u: $u, c: (if $c == "" then null else $c end), body: "", s: $s, notes: $notes}' --args "$@"
  }
  verdict() {  # the rule's colour and result for the current stubs
    FM_HOME="$home" PATH="$fakebin:$PATH" FM_TEST_SEAM=1 FM_COMMITMENT_LINEAR_URL="http://127.0.0.1:$port/graphql" bash "$COMMIT" check --json 2>&1
  }
  printf '{"PC-1":{"parent":"PC-100"},"PC-2":{"parent":"PC-100"},"PC-3":{"parent":"PC-200"},"PC-4":{"blocks":["PC-5"]},"PC-5":{}}' > "$dir/linear.json"

  # red: two open PRs under one Linear parent, both on staging, none stacked
  { pr 11 'feat: one (PC-1)' fm/one staging "$now"; pr 12 'feat: two (PC-2)' fm/two staging "$now"; } > "$dir/pulls.jsonl"
  out=$(verdict)
  assert_equals "red" "$(jq -r '.[0].colour' <<<"$out")" "related open PRs with none stacked are red"
  assert_equals "1 (limit max 0): o/r#11, o/r#12 unstacked" "$(jq -r '.[0].checks[0].result' <<<"$out")" "the result names the unstacked pair"
  assert_contains "$(jq -r '.[0].checks[0].link' <<<"$out")" "https://github.com/o/r/pulls?q=" "the evidence carries a link"
  assert_contains "$(jq -r '.[0].checks[0].query' <<<"$out")" "gh-axi api GET /repos/o/r/pulls?state=open" "the evidence carries the query"
  assert_not_contains "$out" "SECRET" "the credential is never printed"

  # a staging-to-main promotion PR is never stacked, so it is left out of the group; the two PRs beside it still count
  { pr 11 'feat: one (PC-1)' fm/one staging "$now"; pr 12 'feat: two (PC-2)' fm/two staging "$now"; pr 15 'release: promote (PC-1)' staging main "$now"; } > "$dir/pulls.jsonl"
  out=$(verdict)
  assert_equals "red" "$(jq -r '.[0].colour' <<<"$out")" "the two PRs beside a promotion PR are still red"
  assert_equals "1 (limit max 0): o/r#11, o/r#12 unstacked" "$(jq -r '.[0].checks[0].result' <<<"$out")" "the promotion PR is not in the reported group"
  { pr 11 'feat: one (PC-1)' fm/one staging "$now"; pr 15 'release: promote (PC-1)' staging main "$now"; } > "$dir/pulls.jsonl"
  assert_equals "green" "$(jq -r '.[0].colour' <<<"$(verdict)")" "a feature PR beside only a promotion PR is green"
  { pr 11 'feat: one (PC-1)' fm/one staging "$now"; pr 16 'fix: hot (PC-2)' fm/hot main "$now"; } > "$dir/pulls.jsonl"
  assert_equals "red" "$(jq -r '.[0].colour' <<<"$(verdict)")" "another PR into main still counts"

  # FLEET-832: a landing pile (head landing/...) carries its members and is never stacked, so it is left out of the group
  { pr 8753 'feat: member (PC-1)' fm/member staging "$now"; pr 8805 'landing: pile cx936 (PC-2)' landing/pile-cx936 staging "$now"; } > "$dir/pulls.jsonl"
  assert_equals "green" "$(jq -r '.[0].colour' <<<"$(verdict)")" "a member beside its own landing pile is green"
  { pr 8753 'feat: member (PC-1)' fm/member staging "$now"; pr 8796 'feat: other (PC-2)' fm/other staging "$now"; pr 8805 'landing: pile cx936 (PC-1, PC-2)' landing/pile-cx936 staging "$now"; } > "$dir/pulls.jsonl"
  out=$(verdict)
  assert_equals "red" "$(jq -r '.[0].colour' <<<"$out")" "two unstacked members beside a landing pile are still red"
  assert_equals "1 (limit max 0): o/r#8753, o/r#8796 unstacked" "$(jq -r '.[0].checks[0].result' <<<"$out")" "the landing pile is not in the reported group"

  # red: a blocked-by link relates PRs that share no parent
  { pr 21 'fix (PC-4)' fm/four staging "$now"; pr 22 'fix (PC-5)' fm/five staging "$now"; } > "$dir/pulls.jsonl"
  assert_equals "red" "$(jq -r '.[0].colour' <<<"$(verdict)")" "a blocks relation makes two PRs related"

  # green: the related pair is stacked, the second PR's base is the first one's head branch
  { pr 11 'feat: one (PC-1)' fm/one staging "$now"; pr 12 'feat: two (PC-2)' fm/two fm/one "$now"; } > "$dir/pulls.jsonl"
  assert_equals "green" "$(jq -r '.[0].colour' <<<"$(verdict)")" "a stacked related pair is green"

  # green: no related PRs (different parents, and a PR that cites no item)
  { pr 11 'feat: one (PC-1)' fm/one staging "$now"; pr 13 'feat: three (PC-3)' fm/three staging "$now"; pr 14 'chore: nothing cited' fm/x staging "$now"; } > "$dir/pulls.jsonl"
  out=$(verdict)
  assert_equals "green" "$(jq -r '.[0].colour' <<<"$out")" "open PRs under different parents are green"
  assert_equals "0 (limit max 0)" "$(jq -r '.[0].checks[0].result' <<<"$out")" "no related PRs counts 0"

  # red: related and unstacked however old the PRs are; an item Linear does not know is no relation
  { pr 11 'feat: one (PC-1)' fm/one staging "$old"; pr 12 'feat: two (PC-2)' fm/two staging "$old"; } > "$dir/pulls.jsonl"
  assert_equals "red" "$(jq -r '.[0].colour' <<<"$(verdict)")" "a related pair with no PR in the window is red"

  # green: a PR merged inside the window was stacked on an open related PR; one merged before the window does not count
  pr 13 'feat: sibling (PC-2)' fm/sibling fm/one "$now" "$now" > "$dir/closed.jsonl"
  assert_equals "green" "$(jq -r '.[0].colour' <<<"$(verdict)")" "a recently merged PR stacked on an open related PR is green"
  pr 13 'feat: sibling (PC-2)' fm/sibling fm/one "$old" "$old" > "$dir/closed.jsonl"
  assert_equals "red" "$(jq -r '.[0].colour' <<<"$(verdict)")" "a PR stacked and closed before the window does not count"
  pr 13 'feat: sibling (PC-2)' fm/sibling fm/one "$now" "$old" > "$dir/closed.jsonl"
  assert_equals "red" "$(jq -r '.[0].colour' <<<"$(verdict)")" "a PR closed before the window and commented on since does not count"
  rm -f "$dir/closed.jsonl"
  { pr 31 'feat (PC-999)' fm/a staging "$now"; pr 32 'feat (PC-998)' fm/b staging "$now"; } > "$dir/pulls.jsonl"
  assert_equals "green" "$(jq -r '.[0].colour' <<<"$(verdict)")" "items Linear does not know are unrelated, not a failed read"

  # amber: a failed GitHub or Linear read is never a count of 0; valid input afterwards is rated
  { pr 11 'feat: one (PC-1)' fm/one staging "$now"; pr 12 'feat: two (PC-2)' fm/two staging "$now"; } > "$dir/pulls.jsonl"
  : > "$dir/gh-fail"
  out=$(verdict)
  assert_equals "amber" "$(jq -r '.[0].colour' <<<"$out")" "an unreadable GitHub is amber"
  assert_contains "$(jq -r '.[0].checks[0].result' <<<"$out")" "unread: GitHub read failed (exit 1): HTTP 502" "the result says why"
  rm -f "$dir/gh-fail"
  : > "$dir/linear-fail"
  assert_equals "amber" "$(jq -r '.[0].colour' <<<"$(verdict)")" "unreadable Linear relations are amber"
  rm -f "$dir/linear-fail"
  assert_equals "red" "$(jq -r '.[0].colour' <<<"$(verdict)")" "valid input after the failures is rated again"
  printf 'not json\n' > "$dir/pulls.jsonl"
  assert_equals "amber" "$(jq -r '.[0].colour' <<<"$(verdict)")" "a pull request line that is not JSON is amber"
  assert_no_grep 'POST\|PUT\|PATCH\|DELETE' "$dir/gh.calls" "the check makes only GET reads"
  for bad in '"kind": "stack", "repo": "o/r", "max": 0' '"kind": "stack", "repo": "o/r", "team": "PC", "window_hours": 0, "max": 0' \
             '"kind": "stack", "repo": "o/r", "team": "pc", "max": 0' '"kind": "stack", "team": "PC", "max": 0'; do
    rules_json "$file" "[rule(1, checks=[{\"id\": \"c\", $bad}])]"
    FM_HOME="$(new_home stack-bad)" bash "$COMMIT" seed --file "$file" >/dev/null 2>&1 && fail "a malformed stack check was accepted: $bad"
  done

  # independence notes: an exemption for open children of any one parent
  local sha_a=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa sha_b=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb sha_c=cccccccccccccccccccccccccccccccccccccccc
  local note_a note_b
  printf '{"PC-1":{"parent":"PC-100"},"PC-2":{"parent":"PC-100"},"PC-3":{"parent":"PC-200"},"PC-6":{"parent":"PC-100"},"PC-7":{"parent":"PC-200"},"PC-8":{"blocks":["PC-6"]},"PC-9":{"parent":"PC-100","blocks":["PC-10"]},"PC-10":{"parent":"PC-100"},"PC-11":{"parent":"PC-200","blocks":["PC-12"]},"PC-12":{"parent":"PC-200"}}' > "$dir/linear.json"
  rules_json "$file" '[rule(1, checks=[{"id": "unstacked", "kind": "stack", "repo": "o/r", "team": "PC", "window_hours": 48, "max": 0, "independence_parents": ["PC-100"]}])]'
  FM_HOME="$(new_home stack-exempt)" bash "$COMMIT" seed --file "$file" >/dev/null 2>&1 && fail "a stack check with independence_parents was accepted"
  rules_json "$file" '[rule(1, checks=[{"id": "unstacked", "kind": "stack", "repo": "o/r", "team": "PC", "window_hours": 48, "max": 0}])]'
  home=$(new_home stack-exempt2)
  FM_HOME="$home" bash "$COMMIT" seed --file "$file" >/dev/null
  note_a="pc-independence-note: other=12 head=${sha_a:0:12} other-head=${sha_b:0:12} merge-tree=clean"
  note_b="pc-independence-note: other=11 head=${sha_b:0:12} other-head=${sha_a:0:12} merge-tree=clean"
  { pr 11 'feat: one (PC-1)' fm/one staging "$now" "" "$sha_a" "$note_a"; pr 12 'feat: two (PC-2)' fm/two staging "$now" "" "$sha_b" "$note_b"; } > "$dir/pulls.jsonl"
  out=$(verdict)
  assert_equals "green" "$(jq -r '.[0].colour' <<<"$out")" "an unstacked pair under an exempt parent, each with a clean note at both heads, is green"
  # a note on only one side, a conflict, or a stale SHA leaves the pair red
  { pr 11 'feat: one (PC-1)' fm/one staging "$now" "" "$sha_a" "$note_a"; pr 12 'feat: two (PC-2)' fm/two staging "$now" "" "$sha_b"; } > "$dir/pulls.jsonl"
  assert_equals "red" "$(jq -r '.[0].colour' <<<"$(verdict)")" "a note on one side only stays red"
  { pr 11 'feat: one (PC-1)' fm/one staging "$now" "" "$sha_a"; pr 12 'feat: two (PC-2)' fm/two staging "$now" "" "$sha_b"; } > "$dir/pulls.jsonl"
  assert_equals "red" "$(jq -r '.[0].colour' <<<"$(verdict)")" "a pair with no note stays red"
  { pr 11 'feat: one (PC-1)' fm/one staging "$now" "" "$sha_a" "$note_a"; pr 12 'feat: two (PC-2)' fm/two staging "$now" "" "$sha_b" "${note_b/clean/conflict}"; } > "$dir/pulls.jsonl"
  assert_equals "red" "$(jq -r '.[0].colour' <<<"$(verdict)")" "a note recording a conflict stays red"
  { pr 11 'feat: one (PC-1)' fm/one staging "$now" "" "$sha_c" "$note_a"; pr 12 'feat: two (PC-2)' fm/two staging "$now" "" "$sha_b" "$note_b"; } > "$dir/pulls.jsonl"
  assert_equals "red" "$(jq -r '.[0].colour' <<<"$(verdict)")" "a note whose SHA no longer matches either head stays red"
  { pr 11 'feat: one (PC-1)' fm/one staging "$now" "" "$sha_a" "pc-independence-note: other=12 head=abc other-head=def merge-tree=clean"; pr 12 'feat: two (PC-2)' fm/two staging "$now" "" "$sha_b" "$note_b"; } > "$dir/pulls.jsonl"
  assert_equals "red" "$(jq -r '.[0].colour' <<<"$(verdict)")" "an abbreviated SHA under seven characters is no note"
  # a note in a PR comment counts, and a comment is read only for a group that shares a parent
  { pr 11 'feat: one (PC-1)' fm/one staging "$now" "" "$sha_a"; pr 12 'feat: two (PC-2)' fm/two staging "$now" "" "$sha_b"; } > "$dir/pulls.jsonl"
  printf 'looks good\n%s\n' "$note_a" > "$dir/comments-11.txt"
  printf '%s\n' "$note_b" > "$dir/comments-12.txt"
  : > "$dir/gh.calls"
  assert_equals "green" "$(jq -r '.[0].colour' <<<"$(verdict)")" "notes in PR comments cover the pair"
  assert_contains "$(cat "$dir/gh.calls")" "/repos/o/r/issues/11/comments" "the comments of an exempt group are read"
  printf '%s\n' "${note_b/clean/conflict}" >> "$dir/comments-12.txt"
  assert_equals "red" "$(jq -r '.[0].colour' <<<"$(verdict)")" "a conflict note at the current heads beats a clean one"
  rm -f "$dir"/comments-*.txt
  # a pair under a parent other than PC-4952 or PC-100 is left out with notes on both PRs, and its comments are read
  { pr 13 'feat: three (PC-3)' fm/three staging "$now" "" "$sha_a" "pc-independence-note: other=14 head=${sha_a:0:12} other-head=${sha_b:0:12} merge-tree=clean"
    pr 14 'feat: seven (PC-7)' fm/seven staging "$now" "" "$sha_b" "pc-independence-note: other=13 head=${sha_b:0:12} other-head=${sha_a:0:12} merge-tree=clean"; } > "$dir/pulls.jsonl"
  assert_equals "green" "$(jq -r '.[0].colour' <<<"$(verdict)")" "a pair under any shared parent, each with a clean note at both heads, is green"
  # the same pair with a stale head SHA on one note stays red
  { pr 13 'feat: three (PC-3)' fm/three staging "$now" "" "$sha_c" "pc-independence-note: other=14 head=${sha_a:0:12} other-head=${sha_b:0:12} merge-tree=clean"
    pr 14 'feat: seven (PC-7)' fm/seven staging "$now" "" "$sha_b" "pc-independence-note: other=13 head=${sha_b:0:12} other-head=${sha_a:0:12} merge-tree=clean"; } > "$dir/pulls.jsonl"
  assert_equals "red" "$(jq -r '.[0].colour' <<<"$(verdict)")" "a stale head SHA under another parent stays red"
  # the same pair with notes on one PR only stays red
  { pr 13 'feat: three (PC-3)' fm/three staging "$now" "" "$sha_a" "pc-independence-note: other=14 head=${sha_a:0:12} other-head=${sha_b:0:12} merge-tree=clean"
    pr 14 'feat: seven (PC-7)' fm/seven staging "$now" "" "$sha_b"; } > "$dir/pulls.jsonl"
  assert_equals "red" "$(jq -r '.[0].colour' <<<"$(verdict)")" "a one-sided note under another parent stays red"
  # a pair related by a blocks link, not a shared parent, stays red even with notes
  { pr 15 'feat: eight (PC-8)' fm/eight staging "$now" "" "$sha_a" "pc-independence-note: other=16 head=${sha_a:0:12} other-head=${sha_b:0:12} merge-tree=clean"
    pr 16 'feat: six (PC-6)' fm/six staging "$now" "" "$sha_b" "pc-independence-note: other=15 head=${sha_b:0:12} other-head=${sha_a:0:12} merge-tree=clean"; } > "$dir/pulls.jsonl"
  assert_equals "red" "$(jq -r '.[0].colour' <<<"$(verdict)")" "a blocked-by pair is not independent lanes, so notes do not cover it"
  { pr 18 'feat: nine (PC-9)' fm/nine staging "$now" "" "$sha_a" "pc-independence-note: other=19 head=${sha_a:0:12} other-head=${sha_b:0:12} merge-tree=clean"
    pr 19 'feat: ten (PC-10)' fm/ten staging "$now" "" "$sha_b" "pc-independence-note: other=18 head=${sha_b:0:12} other-head=${sha_a:0:12} merge-tree=clean"; } > "$dir/pulls.jsonl"
  assert_equals "red" "$(jq -r '.[0].colour' <<<"$(verdict)")" "a blocks link between two children of one parent stays red even with notes"
  { pr 20 'feat: eleven (PC-11)' fm/eleven staging "$now" "" "$sha_a" "pc-independence-note: other=21 head=${sha_a:0:12} other-head=${sha_b:0:12} merge-tree=clean"
    pr 21 'feat: twelve (PC-12)' fm/twelve staging "$now" "" "$sha_b" "pc-independence-note: other=20 head=${sha_b:0:12} other-head=${sha_a:0:12} merge-tree=clean"; } > "$dir/pulls.jsonl"
  assert_equals "red" "$(jq -r '.[0].colour' <<<"$(verdict)")" "a blocks link under another parent stays red even with notes"
  # three PRs: green only when every unstacked pair is covered
  n3() { printf 'pc-independence-note: other=%s head=%s other-head=%s merge-tree=clean' "$1" "$2" "$3"; }
  { pr 11 'feat: one (PC-1)' fm/one staging "$now" "" "$sha_a" "$(n3 12 "${sha_a:0:12}" "${sha_b:0:12}")" "$(n3 17 "${sha_a:0:12}" "${sha_c:0:12}")"
    pr 12 'feat: two (PC-2)' fm/two staging "$now" "" "$sha_b" "$(n3 11 "${sha_b:0:12}" "${sha_a:0:12}")" "$(n3 17 "${sha_b:0:12}" "${sha_c:0:12}")"
    pr 17 'feat: six (PC-6)' fm/six2 staging "$now" "" "$sha_c" "$(n3 11 "${sha_c:0:12}" "${sha_a:0:12}")" "$(n3 12 "${sha_c:0:12}" "${sha_b:0:12}")"; } > "$dir/pulls.jsonl"
  assert_equals "green" "$(jq -r '.[0].colour' <<<"$(verdict)")" "a group of three passes when every pair is covered"
  { pr 11 'feat: one (PC-1)' fm/one staging "$now" "" "$sha_a" "$(n3 12 "${sha_a:0:12}" "${sha_b:0:12}")" "$(n3 17 "${sha_a:0:12}" "${sha_c:0:12}")"
    pr 12 'feat: two (PC-2)' fm/two staging "$now" "" "$sha_b" "$(n3 11 "${sha_b:0:12}" "${sha_a:0:12}")" "$(n3 17 "${sha_b:0:12}" "${sha_c:0:12}")"
    pr 17 'feat: six (PC-6)' fm/six2 staging "$now" "" "$sha_c" "$(n3 11 "${sha_c:0:12}" "${sha_a:0:12}")"; } > "$dir/pulls.jsonl"
  assert_equals "red" "$(jq -r '.[0].colour' <<<"$(verdict)")" "a group of three with one pair uncovered stays red"
  # a failed comment read is amber, never a pass
  { pr 11 'feat: one (PC-1)' fm/one staging "$now" "" "$sha_a"; pr 12 'feat: two (PC-2)' fm/two staging "$now" "" "$sha_b"; } > "$dir/pulls.jsonl"
  : > "$dir/gh-fail"
  assert_equals "amber" "$(jq -r '.[0].colour' <<<"$(verdict)")" "an unreadable GitHub is amber under an exempt parent too"
  rm -f "$dir/gh-fail"
  rules_json "$file" '[rule(1, checks=[{"id": "c", "kind": "gh", "repo": "o/r", "q": "is:pr", "max": 0, "independence_parents": ["PC-100"]}])]'
  FM_HOME="$(new_home stack-bad3)" bash "$COMMIT" seed --file "$file" >/dev/null 2>&1 && fail "independence_parents was accepted on a gh check"
  # line-merged files: overlap confined to files assemble-pile merges line by line is independent with no note and no exempt parent
  rules_json "$file" '[rule(1, checks=[{"id": "unstacked", "kind": "stack", "repo": "o/r", "team": "PC", "window_hours": 48, "max": 0, "line_merged_files": ["ui-text-seed.lock.txt", "docs/pile.txt"]}])]'
  home=$(new_home stack-linemerged)
  FM_HOME="$home" bash "$COMMIT" seed --file "$file" >/dev/null || fail "a line_merged_files check was refused"
  { pr 13 'feat: three (PC-3)' fm/three staging "$now" "" "$sha_a"; pr 14 'feat: seven (PC-7)' fm/seven staging "$now" "" "$sha_b"; } > "$dir/pulls.jsonl"
  printf 'a/one.cs\nsrc/ui-text-seed.lock.txt\n' > "$dir/files-13.txt"
  printf 'b/two.cs\nsrc/ui-text-seed.lock.txt\ndocs/pile.txt\n' > "$dir/files-14.txt"
  assert_equals "green" "$(jq -r '.[0].colour' <<<"$(verdict)")" "overlap only in a line-merged base name is independent with no note"
  printf 'a/one.cs\ndocs/pile.txt\n' > "$dir/files-13.txt"
  assert_equals "green" "$(jq -r '.[0].colour' <<<"$(verdict)")" "overlap only in a line-merged repository path is independent"
  printf 'a/one.cs\nother/pile.txt\n' > "$dir/files-13.txt"
  printf 'b/two.cs\ndocs/pile.txt\n' > "$dir/files-14.txt"
  assert_equals "red" "$(jq -r '.[0].colour' <<<"$(verdict)")" "a path entry does not match the same base name elsewhere"
  printf 'a/one.cs\nsrc/ui-text-seed.lock.txt\nshared/x.cs\n' > "$dir/files-13.txt"
  printf 'b/two.cs\nsrc/ui-text-seed.lock.txt\nshared/x.cs\n' > "$dir/files-14.txt"
  assert_equals "red" "$(jq -r '.[0].colour' <<<"$(verdict)")" "one extra shared file keeps the pair red"
  printf 'a/one.cs\n' > "$dir/files-13.txt"
  printf 'b/two.cs\n' > "$dir/files-14.txt"
  assert_equals "red" "$(jq -r '.[0].colour' <<<"$(verdict)")" "no shared file at all is not line-merged overlap and stays red"
  printf 'a/one.cs\nui-text-seed.lock.txt\n' > "$dir/files-15.txt"
  printf 'b/two.cs\nui-text-seed.lock.txt\n' > "$dir/files-16.txt"
  { pr 15 'feat: eight (PC-8)' fm/eight staging "$now" "" "$sha_a"; pr 16 'feat: six (PC-6)' fm/six staging "$now" "" "$sha_b"; } > "$dir/pulls.jsonl"
  assert_equals "red" "$(jq -r '.[0].colour' <<<"$(verdict)")" "a blocks link keeps a line-merged-only pair red"
  printf 'a/one.cs\nui-text-seed.lock.txt\n' > "$dir/files-13.txt"
  printf 'b/two.cs\nui-text-seed.lock.txt\n' > "$dir/files-14.txt"
  { pr 13 'feat: three (PC-3)' fm/three staging "$now" "" "$sha_a"; pr 14 'feat: seven (PC-7)' fm/seven staging "$now" "" "$sha_b"; } > "$dir/pulls.jsonl"
  : > "$dir/files-fail"
  assert_equals "amber" "$(jq -r '.[0].colour' <<<"$(verdict)")" "an unreadable file list is amber, never a pass"
  rm -f "$dir/files-fail"
  printf 'a/one.cs\tshared/x.cs\nui-text-seed.lock.txt\n' > "$dir/files-13.txt"
  printf 'b/two.cs\nshared/x.cs\nui-text-seed.lock.txt\n' > "$dir/files-14.txt"
  assert_equals "red" "$(jq -r '.[0].colour' <<<"$(verdict)")" "a rename's old name counts as a shared file"
  { for i in $(seq 1600); do printf 'new/%d.cs\told/%d.cs\n' "$i" "$i"; done; printf 'ui-text-seed.lock.txt\n'; } > "$dir/files-13.txt"
  assert_equals "green" "$(jq -r '.[0].colour' <<<"$(verdict)")" "1601 listed files, 1600 of them renames, is a full list"
  { for i in $(seq 2999); do printf 'a/%d.cs\n' "$i"; done; printf 'ui-text-seed.lock.txt\n'; } > "$dir/files-13.txt"
  assert_equals "amber" "$(jq -r '.[0].colour' <<<"$(verdict)")" "a list of 3000 files may be cut short and is amber"
  # with both exemptions, a pair that overlaps elsewhere still needs its notes
  rules_json "$file" '[rule(1, checks=[{"id": "unstacked", "kind": "stack", "repo": "o/r", "team": "PC", "window_hours": 48, "max": 0, "line_merged_files": ["ui-text-seed.lock.txt"]}])]'
  home=$(new_home stack-both)
  FM_HOME="$home" bash "$COMMIT" seed --file "$file" >/dev/null || fail "both exemptions were refused"
  printf 'shared/x.cs\nui-text-seed.lock.txt\n' > "$dir/files-11.txt"
  printf 'shared/x.cs\nui-text-seed.lock.txt\n' > "$dir/files-12.txt"
  { pr 11 'feat: one (PC-1)' fm/one staging "$now" "" "$sha_a" "$note_a"; pr 12 'feat: two (PC-2)' fm/two staging "$now" "" "$sha_b" "$note_b"; } > "$dir/pulls.jsonl"
  assert_equals "green" "$(jq -r '.[0].colour' <<<"$(verdict)")" "a pair overlapping beyond the line-merged files is still green with its notes"
  { pr 11 'feat: one (PC-1)' fm/one staging "$now" "" "$sha_a"; pr 12 'feat: two (PC-2)' fm/two staging "$now" "" "$sha_b"; } > "$dir/pulls.jsonl"
  assert_equals "red" "$(jq -r '.[0].colour' <<<"$(verdict)")" "that pair without notes stays red"
  for bad in '"line_merged_files": "x"' '"line_merged_files": []' '"line_merged_files": ["x", "x"]' '"line_merged_files": [""]' '"line_merged_files": ["/abs"]' '"line_merged_files": [1]'; do
    rules_json "$file" "[rule(1, checks=[{\"id\": \"c\", \"kind\": \"stack\", \"repo\": \"o/r\", \"team\": \"PC\", \"max\": 0, $bad}])]"
    FM_HOME="$(new_home stack-bad4)" bash "$COMMIT" seed --file "$file" >/dev/null 2>&1 && fail "a malformed line_merged_files was accepted: $bad"
  done
  kill "$STACK_SERVER_PID" 2>/dev/null || true
  pass "a stack check is red for a related group of open PRs with none stacked (green when each unstacked pair under an exempt parent carries clean independence notes at both current heads), green when the only files two PRs share are line-merged files, green for a stacked pair, a recently closed stacked member or no related PRs, and amber when GitHub or Linear cannot be read"
}

test_a_file_check_counts_matching_lines_of_a_fresh_file() {
  local home file out dir="$TMP_ROOT/file-check" f line
  home=$(new_home file-check)
  mkdir -p "$dir"
  f="$dir/latest.txt"
  file="$TMP_ROOT/file-check.json"
  line='2026-12-28T00:01:57Z audit-red-piles: 5 red pile gate runs, 0 with alarms, 0 alarm lines'
  rules_json "$file" "[rule(1, checks=[{\"id\": \"fresh-ok\", \"kind\": \"file\", \"path\": \"$f\", \"regex\": \", 0 with alarms, 0 alarm lines\", \"max_age\": 3600, \"min\": 1}])]"
  FM_HOME="$home" bash "$COMMIT" seed --file "$file" >/dev/null || fail "the file check was refused"
  # missing file: unread (amber), never an empty count
  assert_equals "r1-test=amber" "$(colours_of "$home")" "a missing file is amber, never a zero count"
  out=$(FM_HOME="$home" bash "$COMMIT" check --json)
  assert_contains "$(jq -r '.[0].checks[0].result' <<<"$out")" "$f" "a missing file's result names the path"
  assert_contains "$(jq -r '.[0].checks[0].result' <<<"$out")" "unread" "a missing file is unread"
  # fresh file with a matching last line passes
  printf '%s\n' "$line" > "$f"
  assert_equals "r1-test=green" "$(colours_of "$home")" "a fresh file with a matching line is green"
  out=$(FM_HOME="$home" bash "$COMMIT" check --json)
  assert_equals "file:$f" "$(jq -r '.[0].checks[0].link' <<<"$out")" "a file check links its file"
  assert_equals "pass" "$(jq -r '.[0].checks[0].state' <<<"$out")" "the check passes"
  # stale file: not a pass, the age is named
  touch -d '3 hours ago' "$f"
  assert_equals "r1-test=amber" "$(colours_of "$home")" "a stale file is amber, never green"
  out=$(FM_HOME="$home" bash "$COMMIT" check --json)
  assert_contains "$(jq -r '.[0].checks[0].result' <<<"$out")" "s old, over the 3600s limit" "a stale file's result names its age"
  assert_contains "$(jq -r '.[0].checks[0].result' <<<"$out")" "$f" "a stale file's result names the path"
  # fresh again with valid input after the failures: rated again
  touch "$f"
  assert_equals "r1-test=green" "$(colours_of "$home")" "valid input after a stale read is rated again"
  # fresh file whose line does not match: red under min 1
  printf '2026-12-28T00:01:57Z audit-red-piles: 5 red pile gate runs, 2 with alarms, 3 alarm lines\n' > "$f"
  assert_equals "r1-test=red" "$(colours_of "$home")" "a fresh file with no matching line is red"
  # only the tail is read: an old match beyond the last 1 MB does not count
  { printf '%s\n' "$line"; head -c 1100000 /dev/zero | tr '\0' 'x'; printf '\n'; } > "$f"
  assert_equals "r1-test=red" "$(colours_of "$home")" "a match beyond the last 1 MB is not read"
  pass "a file check counts matching lines of a fresh file; a missing or stale file is amber and names the path and age; a fresh non-matching file is red"
}

test_malformed_file_checks_are_refused() {
  local file bad home
  file="$TMP_ROOT/file-bad.json"
  for bad in '"path": "relative/latest.txt", "regex": "x", "max_age": 3600' \
             '"path": "/tmp/x", "regex": "(", "max_age": 3600' \
             '"path": "/tmp/x", "regex": "", "max_age": 3600' \
             '"path": "/tmp/x", "regex": "x"' \
             '"path": "/tmp/x", "regex": "x", "max_age": 59' \
             '"path": "/tmp/x", "regex": "x", "max_age": 2592001' \
             '"path": "/tmp/x", "regex": "x", "max_age": 60.5' \
             '"path": "/tmp/x", "regex": "x", "max_age": True' \
             '"path": "/tmp/x\ny", "regex": "x", "max_age": 3600' \
             '"regex": "x", "max_age": 3600' \
             '"path": "/tmp/x", "regex": "x", "max_age": 3600, "home": "h"'; do
    rules_json "$file" "[rule(1, checks=[{\"id\": \"c\", \"kind\": \"file\", $bad, \"min\": 1}])]"
    home=$(new_home file-bad)
    FM_HOME="$home" bash "$COMMIT" seed --file "$file" >/dev/null 2>&1 && fail "a malformed file check was accepted: $bad"
  done
  rules_json "$file" '[rule(1, checks=[{"id": "c", "kind": "file", "path": "/tmp/x", "regex": "x", "max_age": 60, "min": 1}, {"id": "d", "kind": "file", "path": "/tmp/x", "regex": "x", "max_age": 2592000, "max": 0}])]'
  FM_HOME="$(new_home file-ok)" bash "$COMMIT" seed --file "$file" >/dev/null 2>&1 || fail "the age bounds 60 and 2592000 were refused"
  pass "a file check refuses a relative path, a bad or empty regex, a missing, out-of-range or non-integer max_age, a multi-line path, a missing path and an unknown field"
}

test_a_legacy_row_is_never_green_because_a_file_exists() {
  local home out log
  home=$(new_home legacy)
  log="$TMP_ROOT/legacy.log"
  printf '2026-12-13T10:00:00Z the commitment ran\n' > "$log"
  FM_HOME="$home" bash "$COMMIT" add --id legacy-ok --commitment c --lee-words w --enforcement "file:$HOOK" --verify "log:$log;regex=ran" >/dev/null 2>&1 || fail "the legacy row was refused"
  FM_HOME="$home" bash "$COMMIT" add --id legacy-bad --commitment c --lee-words w --enforcement "file:$HOOK" --verify "log:$log;regex=never" >/dev/null 2>&1 || fail "the failing legacy row was refused"
  FM_HOME="$home" bash "$COMMIT" add --id legacy-tested --commitment c --lee-words w --enforcement "repo:bin/fm-commitment.sh#contains=exec python3" \
    --refusal-test "$THIS_TEST::test_a_legacy_row_is_never_green_because_a_file_exists" --verify "log:$log;regex=ran" >/dev/null 2>&1 || fail "the tested legacy row was refused"
  FM_HOME="$home" bash "$COMMIT" add --id legacy-none --commitment c --lee-words w --enforcement none --verify "log:$log;regex=ran" >/dev/null 2>&1 || fail "the none row was refused"
  assert_equals "legacy-bad=red legacy-none=red legacy-ok=amber legacy-tested=green" "$(colours_of "$home")" \
    "an enforcement file that exists plus a passing agent log is amber; a failing part is red; a tested refusal is green"
  out=$(FM_HOME="$home" bash "$COMMIT" add --id no-point --commitment c --lee-words w --enforcement none --verify none --refusal-test "$THIS_TEST::test_x" 2>&1) && fail "a refusal test with no enforcement point was accepted"
  assert_contains "$out" "--refusal-test needs a file or repo enforcement point" "the refusal says why"
  pass "a standing commitment with an existing enforcement file and a passing log is amber; only a tested refusal makes it green"
}

test_tracked_rules_resolve_against_this_checkout() {
  local home out
  home=$(new_home tracked)
  FM_HOME="$home" bash "$COMMIT" seed >/dev/null || fail "the tracked rules were refused"
  out=$(FM_HOME="$home" PATH="$(fake_gh "$TMP_ROOT/tracked-gh"):$PATH" bash "$COMMIT" check --json)
  # A rule's tested refusal and repo: enforcement point must exist in this checkout; the three hook rows point at installed hooks.
  for n in 01 03 04 05 06 07 09 13; do
    assert_equals "true" "$(jq --arg n "$n" '[.[] | select(.id | startswith("rule-" + $n))] | .[0].reasons | map(select(startswith("refusal test:") or startswith("enforcement:"))) | length == 0' <<<"$out")" \
      "rule $n: its repo: enforcement point and its refusal test resolve in this checkout"
  done
  assert_equals "amber" "$(jq -r '[.[] | select(.id | test("^rule-07"))] | .[0].colour' <<<"$out")" "rule 7: a tested refusal with a named scope gap is amber, not green or red"
  assert_equals "0" "$(jq '[.[] | select(.id | test("^rule-1[012]")) | select(.colour == "green")] | length' <<<"$out")" "an installed hook with no test in this repository is never green"
  pass "the tracked rules resolve: refusal tests and repo: enforcement points exist here, a tested refusal with a scope gap is amber, installed hooks are never green"
}

fm_test_run test_add_records_one_row_with_every_field test_a_row_may_be_recorded_for_another_home \
  test_memory_and_none_are_accepted test_malformed_specs_are_refused test_a_home_relative_enforcement_path_resolves_under_home \
  test_a_regex_may_hold_a_semicolon_and_options_follow_it test_a_duplicate_id_is_refused_and_retire_keeps_the_row \
  test_list_shows_active_rows_and_all_on_request test_an_unreadable_register_is_not_overwritten \
  test_seed_records_the_tracked_rules_and_is_idempotent test_seed_updates_a_changed_rule_with_history_and_refuses_a_bad_file test_check_refreshes_rule_rows_from_the_rules_file_without_writing_the_register \
  test_check_colours_follow_tested_refusals_and_checks test_a_failed_read_is_amber_and_never_a_zero_count \
  test_linear_checks_read_the_team_without_echoing_the_credential test_a_stack_check_is_red_for_related_open_prs_with_none_stacked test_git_and_backlog_checks_read_this_checkout_and_a_home_backlog \
  test_a_file_check_counts_matching_lines_of_a_fresh_file test_malformed_file_checks_are_refused \
  test_a_legacy_row_is_never_green_because_a_file_exists test_tracked_rules_resolve_against_this_checkout
