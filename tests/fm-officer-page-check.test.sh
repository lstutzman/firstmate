#!/usr/bin/env bash
# Behavior tests for the page-check officer, driven through bin/fm-officer.sh
# against fixture fleet-app pages (a fake curl) and fixture home records.
#
# Covers: the registry (an https app is required), each finding kind (a card a
# standing rule settles, stale cards of every sort including a PR the forge
# says is merged, a card shown after its record was settled by a status line
# or by the app's own card record, pages older than their normal cadence,
# unpublished pages and failing jobs, Bosun's results page past its 26-hour
# gap), a rules file with no rule line as a coverage note, JSON of an
# unexpected shape as an unreadable page rather than a crash, the new-finding count that keeps an
# unchanged page set quiet until the reminder window passes, an unreachable
# app as a finding rather than a failed run, the interval slot key the
# scheduler gives a run, and the read-only boundary (GET only, no write
# tool, nothing written outside the lane).
#
# With writes: linear (a fake linear-axi that logs every call): every open
# finding filed once in team FLEET, as Bug alone, with
# no card words in the item, a later day raising the Found line in place, the
# create cap naming its overflow, a start request only for a page defect
# (page-old, shown-after-done) and never for a card a rule settles, a settled
# production-deploy card that is re-shown still starting its page fix (the reserved
# classes judge the fix, not the card's question), a finding whose own fix is in a
# reserved class held as one keyed needs-decision line, and a page defect's bad
# pattern remembered once, with no second line for a repeat.
set -u

# shellcheck source=tests/officer-helpers.sh
. "$(dirname "${BASH_SOURCE[0]}")/officer-helpers.sh"

OFFICER="$ROOT/bin/fm-officer.sh"
TMP_ROOT=$(fm_test_tmproot fm-officer-page-check)
KEY=2026-10-31T14
NOW=1793457000          # 2026-10-31T14:30:00Z
E=1793437200            # 2026-10-31T09:00:00Z
export TZ=UTC

# fake_linear <bindir>: linear-axi driven by $FAKE_LINEAR_DIR (labels.txt, exists.txt, state.<id>); it logs every
# call to $FAKE_LINEAR_DIR/log and refuses to run without that variable, so no test can reach the real Linear.
fake_linear() {
  cat > "$1/linear-axi" <<'SH'
#!/usr/bin/env bash
d=${FAKE_LINEAR_DIR:-}
[ -n "$d" ] || { echo '{"ok":false,"error":{"code":"UNKNOWN","message":"no fake linear dir"}}'; exit 1; }
printf '%s\n' "$*" >> "$d/log"
case "$1 $2" in
  "label list")
    printf '{"ok":true,"data":{"labels":['
    sep=''; while IFS= read -r l; do printf '%s{"name":"%s"}' "$sep" "$l"; sep=','; done < "$d/labels.txt"
    echo ']}}' ;;
  "issue search")
    q=${3#page-check-fp:}
    if [ -n "$q" ] && grep -qF -- "$q" "$d/exists.txt" 2>/dev/null; then
      echo '{"ok":true,"data":{"issues":[{"identifier":"PC-55"}]}}'
    else echo '{"ok":true,"data":{"issues":[]}}'; fi ;;
  "issue list")  # no open bundle of an exact title yet, unless a test seeds issues.<team>.json or list-fail.<team>
    t=; prev=; for a in "$@"; do [ "$prev" = "--team" ] && t=$a; prev=$a; done
    if [ -f "$d/list-fail.$t" ]; then echo '{"ok":false,"error":{"code":"UNKNOWN","message":"list refused"}}'; exit 1; fi
    if [ -f "$d/issues.$t.json" ]; then echo '{"ok":true,"data":{"issues":'"$(cat "$d/issues.$t.json")"'}}'
    else echo '{"ok":true,"data":{"issues":[]}}'; fi ;;
  "issue view")
    if [ -f "$d/view.$3" ]; then echo '{"ok":true,"data":{"issue":'"$(cat "$d/view.$3")"'}}'; exit 0; fi
    st=$(cat "$d/state.$3" 2>/dev/null || echo Todo)
    case "$st" in Done) ty=completed ;; *) ty=unstarted ;; esac
    desc="Found: $(cat "$d/count.$3" 2>/dev/null || echo 1) times (first 2026-10-20, last 2026-10-20, by page-check)"
    [ "$3" = PC-55 ] && desc="$desc\\npage-check-fp:$(tr -d '\n' < "$d/exists.txt")"
    echo '{"ok":true,"data":{"issue":{"identifier":"'"$3"'","state":"'"$st"'","stateType":"'"$ty"'","description":"'"$desc"'"}}}' ;;
  "issue create")
    case " $* " in
      *" --verify "*)
        n=$(( $(cat "$d/created" 2>/dev/null || echo 100) + 1 )); echo "$n" > "$d/created"
        for a in "$@"; do [ "${prev:-}" = "--body-file" ] && cat "$a" >> "$d/bodies" && echo >> "$d/bodies"; prev=$a; done
        echo '{"ok":true,"data":{"issue":{"identifier":"PC-'"$n"'"}}}' ;;
      *) echo '{"ok":true,"data":{"dryRun":true}}' ;;
    esac ;;
  "issue update")
    if [ -f "$d/fail-update.$3" ]; then echo '{"ok":false,"error":{"code":"UNKNOWN","message":"move refused"}}'; exit 1; fi
    case " $* " in
      *" --verify "*)
        echo "UPDATE $3" >> "$d/updates"
        prev=
        for a in "$@"; do [ "$prev" = "--state" ] && echo "$a" > "$d/state.$3"; prev=$a; done ;;
    esac
    echo '{"ok":true,"data":{"issue":{"identifier":"'"$3"'"}}}' ;;
  "issue comment")
    case " $* " in *" --verify "*) echo "COMMENT $3" >> "$d/comments" ;; esac
    echo '{"ok":true,"data":{"dryRun":true}}' ;;
  "issue relation") echo '{"ok":true,"data":{"dryRun":true}}' ;;
  *) echo '{"ok":false,"error":{"code":"UNKNOWN","message":"unexpected call"}}'; exit 1 ;;
esac
SH
  chmod +x "$1/linear-axi"
}
LINEAR_BIN="$TMP_ROOT/linear-bin"
mkdir -p "$LINEAR_BIN"
fake_linear "$LINEAR_BIN"
export PATH="$LINEAR_BIN:$PATH"

write_pages() {  # <dir>: the fleet app's pages, one file per GET path.
  local d=$1 k1 k2 k3
  k1="task-k-k1-$(printf 'task-k\0k1' | sha256sum | cut -c1-10)"
  k2="task-k-k2-$(printf 'task-k\0k2' | sha256sum | cut -c1-10)"
  k3="task-k-k3-$(printf 'task-k\0k3' | sha256sum | cut -c1-10)"
  mkdir -p "$d"
  jq -n --arg k1 "$k1" --arg k2 "$k2" --arg k3 "$k3" '{at: "2026-10-31T14:00:00Z", value: {updated: "2026-10-31T14:00:00Z", cards: [
    {id: "fine", band: "now", question: "Pick the logo", advice: "a", replies: ["a"], asked: "2026-10-31T12:00:00Z", state: "asked"},
    {id: "cleanup", band: "now", question: "Approve deleting 475 stale branches?", advice: "yes", replies: ["yes"], asked: "2026-10-31T12:00:00Z", state: "asked"},
    {id: "old-ask", band: "now", question: "Which colour?", advice: "a", replies: ["a"], asked: "2026-10-20T12:00:00Z", state: "asked"},
    {id: "parked-later", band: "later", question: "Free sign-up for test packs?", advice: "a", replies: ["a"], asked: "2026-10-20T12:00:00Z", state: "asked"},
    {id: "snoozed-old", band: "later", question: "Revisit the export", advice: "a", replies: ["a"], asked: "2026-10-20T12:00:00Z", state: "snoozed", until: "2026-10-28T00:00:00Z"},
    {id: "snoozed-future-closed-pr", band: "later", question: "Merge word for https://github.com/ex/repo/pull/10?", advice: "a", replies: ["a"], asked: "2026-10-20T12:00:00Z", state: "snoozed", until: "2026-12-01T00:00:00Z"},
    {id: "snoozed-past-closed-pr", band: "later", question: "Merge word for https://github.com/ex/repo/pull/10?", advice: "a", replies: ["a"], asked: "2026-10-20T12:00:00Z", state: "snoozed", until: "2026-10-28T00:00:00Z"},
    {id: "pr-card", band: "now", question: "Merge https://github.com/ex/repo/pull/7 and https://github.com/ex/repo/pull/8?", advice: "a", replies: ["a"], asked: "2026-10-31T12:00:00Z", state: "asked"},
    {id: "answered-shown", band: "now", question: "Sign off?", advice: "a", replies: ["a"], asked: "2026-10-31T12:00:00Z", state: "asked", answer: {text: "yes", at: "2026-10-31T13:00:00Z"}},
    {id: $k1, band: "now", question: "Which key?", advice: "a", replies: ["a"], asked: "2026-10-31T10:00:00Z", state: "asked"},
    {id: $k2, band: "now", question: "Which mode?", advice: "a", replies: ["a"], asked: "2026-10-31T08:00:00Z", state: "asked"},
    {id: $k3, band: "now", question: "Which size?", advice: "a", replies: ["a"], asked: "2026-10-31T10:00:00Z", state: "asked"},
    {id: "bosun-ep", band: "now", question: "Bosun asks about an episode", advice: "a", replies: ["a"], asked: "2026-10-31T05:40:00Z", reasked: "2026-10-31T05:40:00Z", state: "asked"},
    {id: "done-card", band: "now", question: "Already answered", advice: "a", replies: ["a"], asked: "2026-10-20T12:00:00Z", state: "answered", answer: {text: "x", at: "2026-10-21T12:00:00Z"}}]}}' > "$d/_api_captains-log"
  jq -n '{source: "bosun", cards: [{id: "bosun-ep", lifecycle: "closed"}, {id: "other", lifecycle: "open"}]}' > "$d/_api_captains-log_facts_source_bosun"
  jq -n '{generated_at: "2026-10-31T12:00:00Z", homes: [{home: "main", node: "n", observed_at: "2026-10-31T13:00:00Z", asks: 1}], rows: []}' > "$d/_api_top-of-mind"
  jq -n '{value: {outcome: "ok", state: {written_at: "2026-10-31T07:00:00Z", stale_after_minutes: 2880}}}' > "$d/_api_progress-officer"
  jq -n '{sources: {workers: {homes: [{observed_at: "2026-10-31T14:10:00Z"}]}, prs: {observed_at: "2026-10-31T14:10:00Z"}, usage: {observed_at: "2026-10-31T14:10:00Z"}}}' > "$d/_api_cost-cycle"
  jq -n '{value: {generated_at: "2026-10-31T06:00:00Z"}}' > "$d/_api_ideation"
  jq -n '{value: {generated_at: "2026-10-29T06:00:00Z"}}' > "$d/_api_business-health"
  jq -n '{jobs: [{id: "ok-job", state: "live", health: "working", latest: {status: "finished", summary: "ok", finishedAt: "2026-10-31T04:00:00Z"}}, {id: "mute-job", label: "Mute job", officer: "bosun", state: "live", health: "working", latest: {status: "finished", summary: "", finishedAt: "2026-10-31T04:00:00Z"}}, {id: "busy-job", state: "live", health: "working", latest: {status: "running", summary: null}}, {id: "busy-mute-job", label: "Busy mute job", officer: "navigator", state: "live", health: "working", latest: {status: "running", summary: null}, lastDone: {status: "finished", summary: null, finishedAt: "2026-10-31T03:00:00Z"}}, {id: "idle-job", state: "live", health: "working", latest: null}, {id: "bad-job", label: "Bad job", officer: "bosun", state: "live", health: "failing", nextDueAt: "2026-11-01T00:00:00Z"}, {id: "gone", state: "retired", health: "failing"}]}' > "$d/_api_runs"
  jq -n '{status: "ok"}' > "$d/_api_health"
  jq -n '{runs: [{run: {startedAt: "2026-10-29T04:37:00Z"}}, {run: {startedAt: "2026-10-31T04:37:00Z"}}]}' > "$d/_api_runs_bosun-maintenance_results"
  # _api_velocity-audit is absent: the page was never published (404).
}

# make_world <name>: a home with a status log, standing rules and fake curl and gh.
make_world() {
  local name=$1 home dir fakebin
  home="$TMP_ROOT/$name/home"
  dir="$TMP_ROOT/$name/pages"
  officer_home "$home"
  home=$(cd "$home" && pwd -P)
  write_pages "$dir"
  cat > "$home/state/task-k.status" <<EOF
needs-decision [at=$((E - 600))] [key=k1]: pick a key
resolved [key=k1] [at=$((E + 60))]: answered: Lee chose
needs-decision [at=$((E - 600))] [key=k2]: pick a mode
resolved [key=k2] [at=$((E + 60))]: answered: Lee chose
needs-decision [at=$((E - 600))] [key=k3]: pick a size
resolved [key=k3] [at=$((E + 60))]: decision-sweep
EOF
  cat > "$home/data/captain-shared.md" <<'EOF'
# Shared
- standing-rule routine-cleanup /(delet|clean-?up|prune)/ - routine clean-up needs no approval (Lee, 2026-10-31)
- standing-rule broken /(unclosed/ - an invalid pattern
Free text that is not a rule.
EOF
  printf -- '- page-check - Checks the fleet app pages (role: pagecheck; cadence: every 2h; app: https://app.test; model: none; added 2026-10-31)\n' \
    > "$home/data/officers.md"
  fakebin=$(fm_fakebin "$TMP_ROOT/$name")
  cat > "$fakebin/curl" <<SH
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$fakebin/curl.calls"
[ -f "$TMP_ROOT/$name/unreachable" ] && exit 7
url=\${@: -1}
f="$dir/\$(printf '%s' "\${url#https://app.test}" | tr '/?=' '___')"
if [ -f "\$f" ]; then cat "\$f"; printf '\n200'; else printf '\n404'; fi
SH
  cat > "$fakebin/gh-axi" <<SH
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$fakebin/gh.calls"
case "\$2 \$3" in
  "GET /repos/ex/repo/pulls/7") echo 'PRSTATE {"state":"closed","merged":true}' ;;
  "GET /repos/ex/repo/pulls/9") echo 'PRSTATE {"state":"closed","merged":true}' ;;
  "GET /repos/ex/repo/pulls/10") echo 'PRSTATE {"state":"closed","merged":false}' ;;
  "GET /repos/ex/repo/pulls/8") echo 'PRSTATE {"state":"open","merged":false}' ;;
  *) exit 1 ;;
esac
SH
  chmod +x "$fakebin/curl" "$fakebin/gh-axi"
  fake_officer_graphql "$fakebin"
  printf '%s\n' "$home"
}

officer() {  # <name> <args...>
  local name=$1 fakebin
  shift
  fakebin="$TMP_ROOT/$name/fakebin"
  PATH="$fakebin:$PATH" FM_OFFICER_NOW=$NOW FM_HOME="$TMP_ROOT/$name/home" "$OFFICER" "$@"
}

ids() {  # <json> <kind>
  jq -r --arg k "$2" '[.findings[] | select(.kind == $k) | .id] | sort | join(" ")' "$1"
}

test_a_repo_keyed_standing_rule_fires_on_the_pr_repository() {
  local home json
  home=$(make_world repokey)
  jq -n '{at: "2026-10-31T14:00:00Z", value: {updated: "2026-10-31T14:00:00Z", cards: [
    {id: "mw-skills", band: "now", question: "Merge words for 12 Dec, part 1: skills PR 656", advice: "a", replies: ["a"], asked: "2026-10-31T12:00:00Z", state: "asked"},
    {id: "mw-fleet-app", band: "now", question: "Merge word for fleet app PR 12 and firstmate PR 13?", advice: "a", replies: ["a"], asked: "2026-10-31T12:00:00Z", state: "asked"},
    {id: "mw-url", band: "now", question: "Merge word", advice: "a", detail: "https://github.com/lstutzman/skills/pull/660", replies: ["a"], asked: "2026-10-31T12:00:00Z", state: "asked"},
    {id: "mw-plural", band: "now", question: "Merge words for 12 Dec: skills PRs 656 and 657", advice: "a", replies: ["a"], asked: "2026-10-31T12:00:00Z", state: "asked"},
    {id: "mw-bare-next", band: "now", question: "Merge words for 12 Dec: skills PR 656 and PR 657", advice: "a", replies: ["a"], asked: "2026-10-31T12:00:00Z", state: "asked"},
    {id: "mw-list-pc", band: "now", question: "Merge words for 12 Dec: skills PR 656, PR 657 and PropertyCompass2 PRs 6001, 6002", advice: "a", replies: ["a"], asked: "2026-10-31T12:00:00Z", state: "asked"},
    {id: "mw-pc", band: "now", question: "Merge words for 12 Dec, part 1: PropertyCompass2 PR 6001", advice: "a", replies: ["a"], asked: "2026-10-31T12:00:00Z", state: "asked"},
    {id: "mw-mixed", band: "now", question: "Merge words: skills PR 656 and PropertyCompass2 PR 6001", advice: "a", replies: ["a"], asked: "2026-10-31T12:00:00Z", state: "asked"},
    {id: "mw-credential", band: "now", question: "Merge words for 12 Dec: skills PR 657 rotates a credential", advice: "a", replies: ["a"], asked: "2026-10-31T12:00:00Z", state: "asked"},
    {id: "mw-nopr", band: "now", question: "Merge words for 12 Dec, nothing named", advice: "a", replies: ["a"], asked: "2026-10-31T12:00:00Z", state: "asked"},
    {id: "unkeyed-hit", band: "now", question: "Approve deleting 475 stale branches?", advice: "a", replies: ["a"], asked: "2026-10-31T12:00:00Z", state: "asked"}]}}' > "$TMP_ROOT/repokey/pages/_api_captains-log"
  cat > "$home/data/captain-shared.md" <<'EOF'
- standing-rule merge-word-requested repo=fleet-app|firstmate|skills /^(?![\s\S]*credential)[\s\S]*merge words? / - merges on green with no card
- standing-rule routine-cleanup /(delet|clean-?up|prune)/ - routine clean-up needs no approval
EOF
  officer repokey run page-check --date "$KEY" >/dev/null || fail "run must succeed"
  json="$home/data/officers/page-check/$KEY.json"
  assert_equals "standing-rule:Captain's Log:mw-bare-next:merge-word-requested standing-rule:Captain's Log:mw-fleet-app:merge-word-requested standing-rule:Captain's Log:mw-plural:merge-word-requested standing-rule:Captain's Log:mw-skills:merge-word-requested standing-rule:Captain's Log:mw-url:merge-word-requested standing-rule:Captain's Log:unkeyed-hit:routine-cleanup" \
    "$(ids "$json" standing-rule)" \
    "a repo-keyed rule fires on skills, fleet app and URL-named PRs, plural PRs and a bare PR after a skills PR; not on a PropertyCompass2, mixed or listed-PropertyCompass2 card, a credential card, or a card naming no PR; an unkeyed rule is unchanged"
  pass "fm-officer page-check: a repo-keyed standing rule fires only when every PR the card names is in its repositories"
}

test_registry_needs_an_https_app() {
  local home out
  home=$(make_world registry)
  printf -- '- page-check - Checks pages (role: pagecheck; cadence: every 2h; model: none; added 2026-10-31)\n' > "$home/data/officers.md"
  out=$(officer registry run page-check 2>&1) && fail "a pagecheck line without an app must be refused"
  assert_contains "$out" "a pagecheck officer needs app" "the refusal names the missing field"
  printf -- '- page-check - Checks pages (role: pagecheck; cadence: every 2h; app: http://app.test; model: none; added 2026-10-31)\n' > "$home/data/officers.md"
  out=$(officer registry run page-check 2>&1) && fail "a plain-http app must be refused"
  printf -- '- page-check - Checks pages (role: pagecheck; cadence: every 25h; app: https://app.test; model: none; added 2026-10-31)\n' > "$home/data/officers.md"
  assert_contains "$(officer registry run page-check 2>&1)" 'cadence must be "daily HH:MM" or "every Nh"' "an interval over 24 hours is refused"
  pass "fm-officer page-check: the registry needs an https app and a valid cadence"
}

test_findings_of_every_kind() {
  local home out json
  home=$(make_world kinds)
  out=$(officer kinds run page-check --date "$KEY") || fail "run must succeed: $out"
  json="$home/data/officers/page-check/$KEY.json"
  assert_contains "$out" "DIGEST $KEY " "the run prints a digest for the slot key"
  assert_equals "standing-rule:Captain's Log:cleanup:routine-cleanup" "$(ids "$json" standing-rule)" \
    "only the card the standing rule matches is flagged, and the invalid rule does not abort the pass"
  assert_contains "$(cat "$home/data/officers/page-check/$KEY.md")" "standing rule(s) broken have an invalid regex" \
    "an invalid rule is reported as a coverage note"
  assert_equals "stale-card:Captain's Log:answered-shown:answered stale-card:Captain's Log:old-ask:unanswered stale-card:Captain's Log:pr-card:ex/repo#7 stale-card:Captain's Log:snoozed-old:snooze stale-card:Captain's Log:snoozed-past-closed-pr:ex/repo#10 stale-card:Captain's Log:snoozed-past-closed-pr:snooze stale-card:Captain's Log:task-k-k2-$(printf 'task-k\0k2' | sha256sum | cut -c1-10):resolved" \
    "$(ids "$json" stale-card)" "stale cards: answered, unanswered for days, a merged PR (not the open one), snooze ended, resolved elsewhere; a card snoozed to a future date is skipped even when it names a closed PR, the same card past its snooze still flags"
  assert_equals "shown-after-done:Captain's Log:bosun-ep shown-after-done:Captain's Log:task-k-k1-$(printf 'task-k\0k1' | sha256sum | cut -c1-10)" \
    "$(ids "$json" shown-after-done)" "a card re-raised after an answered status line, and one the app records closed; a routing-only resolve (k3) is not flagged"
  assert_equals "page-old:Business health:business-health page-old:Runs:bad-job page-old:Runs:busy-mute-job page-old:Runs:mute-job page-old:Velocity audit:velocity-audit" \
    "$(ids "$json" page-old)" "an old page, a failing live job (not the retired one), a finished run with no summary, including the last finished run of a job now running (not one with a summary, a running one with no finished run, or a never-run job), and a page never published"
  assert_equals "$(jq '.findings | length' "$json")" "$(jq '.new | length' "$json")" "every first-seen finding is new"
  pass "fm-officer page-check: each finding kind is raised for the right object"
}

test_a_new_hold_on_the_same_task_is_not_shown_after_done() {
  local home pages json
  home=$(make_world rehold)
  pages="$TMP_ROOT/rehold/pages"
  cat > "$home/state/task-ra.status" <<STATUS
needs-decision [at=$((E - 600))] [key=captain-hold-rehold-a-1]: first ask
resolved [at=$((E + 60))] [key=captain-hold-rehold-a-1]: answered: Lee chose
needs-decision [at=$((E + 3600))] [key=captain-hold-rehold-a-2]: second ask
STATUS
  cat > "$home/state/task-rb.status" <<STATUS
needs-decision [at=$((E - 600))] [key=captain-hold-rehold-b-1]: first ask
resolved [at=$((E + 60))] [key=captain-hold-rehold-b-1]: answered: Lee chose
STATUS
  cat > "$home/state/task-rc.status" <<STATUS
needs-decision [at=$((E - 600))] [key=captain-hold-rehold-c-1]: first ask
resolved [at=$((E + 60))] [key=captain-hold-rehold-c-1]: answered: Lee chose
needs-decision [at=$((E + 600))] [key=captain-hold-rehold-c-2]: second ask
resolved [at=$((E + 1200))] [key=captain-hold-rehold-c-2]: answered: Lee chose again
STATUS
  jq '.value.cards += [
    {id: "rehold-a", band: "now", question: "Second ask", advice: "a", replies: ["a"], asked: "2026-10-31T10:30:00Z", state: "asked"},
    {id: "rehold-b", band: "now", question: "Re-raised ask", advice: "a", replies: ["a"], asked: "2026-10-31T10:30:00Z", state: "asked"},
    {id: "rehold-c", band: "now", question: "Shown after both answered", advice: "a", replies: ["a"], asked: "2026-10-31T11:00:00Z", state: "asked"}]' \
    "$pages/_api_captains-log" > "$pages/log.tmp" && mv "$pages/log.tmp" "$pages/_api_captains-log"
  officer rehold run page-check --date "$KEY" >/dev/null || fail "run must succeed"
  json="$home/data/officers/page-check/$KEY.json"
  assert_equals "" "$(jq -r '[.findings[] | select(.id | test("rehold-a")) | .id] | join(" ")' "$json")" \
    "a new hold (-2) opened after the first (-1) was resolved leaves the card open, not shown after done"
  assert_equals "shown-after-done:Captain's Log:rehold-b shown-after-done:Captain's Log:rehold-c" \
    "$(jq -r '[.findings[] | select(.kind == "shown-after-done" and (.id | test("rehold-[bc]"))) | .id] | sort | join(" ")' "$json")" \
    "the same key resolved then shown again is flagged, and so is a card whose newest hold is also resolved"
  pass "fm-officer page-check: a new hold on the same task reopens its card instead of flagging it"
}

test_live_decisions_are_not_stale() {
  local home json k3 k4 k5 k6 pages
  home=$(make_world live)
  pages="$TMP_ROOT/live/pages"
  k3="task-k-k3-$(printf 'task-k\0k3' | sha256sum | cut -c1-10)"
  k4="task-k-k4-$(printf 'task-k\0k4' | sha256sum | cut -c1-10)"
  k5="task-k-k5-$(printf 'task-k\0k5' | sha256sum | cut -c1-10)"
  k6="task-k-k6-$(printf 'task-k\0k6' | sha256sum | cut -c1-10)"
  cat >> "$home/state/task-k.status" <<STATUS
needs-decision [at=$((E - 600))] [key=k3]: category word
resolved [key=k3] [at=$((E + 60))]: decision-sweep: PR landed
needs-decision [at=$((E - 600))] [key=k4]: category word
resolved [key=k4] [at=$((E + 60))]: captain hold k4: answered
needs-decision [at=$((E - 600))] [key=k5]: category word
resolved [key=k5] [at=$((E + 60))]: captain hold k5: released
needs-decision [at=$((E - 600))] [key=k6]: category word
resolved [key=k6] [at=$((E + 60))]: captain hold k6: reconciled
STATUS
  jq --arg k3 "$k3" --arg k4 "$k4" --arg k5 "$k5" --arg k6 "$k6" '.value.cards += [
    {id: "deploy-index", band: "now", question: "Deploy the index to production? https://github.com/ex/repo/pull/9", advice: "a", replies: ["a"], asked: "2026-10-31T12:00:00Z", state: "asked"},
    {id: "mentions-merge", band: "now", question: "Deploy the index to production now that the merge landed? https://github.com/ex/repo/pull/9", advice: "a", replies: ["a"], asked: "2026-10-31T12:00:00Z", state: "asked"},
    {id: "deploy-index-pc-1", band: "now", question: "Go for the index? https://github.com/ex/repo/pull/9", advice: "a", replies: ["a"], asked: "2026-10-31T12:00:00Z", state: "asked"},
    {id: "approve-fix", band: "now", question: "Approve https://github.com/ex/repo/pull/9? It will apply the fix", advice: "a", replies: ["a"], asked: "2026-10-31T12:00:00Z", state: "asked"},
    {id: "hold-ask", band: "now", question: "Release the hold for https://github.com/ex/repo/pull/9?", advice: "a", replies: ["a"], asked: "2026-10-31T12:00:00Z", state: "asked"},
    {id: "merge-word", band: "now", question: "Merge word for https://github.com/ex/repo/pull/9 to production?", advice: "a", replies: ["a"], asked: "2026-10-31T12:00:00Z", state: "asked"},
    {id: "approve-ci-run", band: "now", question: "Approve https://github.com/ex/repo/pull/9? Its CI run is green", advice: "a", replies: ["a"], asked: "2026-10-31T12:00:00Z", state: "asked"},
    {id: "hold-enables", band: "now", question: "Release the hold for https://github.com/ex/repo/pull/9? It enables the cache", advice: "a", replies: ["a"], asked: "2026-10-31T12:00:00Z", state: "asked"},
    {id: "mem-infra-v4-install", band: "now", question: "Go for v4? https://github.com/ex/repo/pull/9", advice: "a", replies: ["a"], asked: "2026-10-31T12:00:00Z", state: "asked"},
    {id: "skills-118-token-scope-probe-golive", band: "now", question: "Go for the probe? https://github.com/ex/repo/pull/9", advice: "a", replies: ["a"], asked: "2026-10-31T12:00:00Z", state: "asked"},
    {id: "run-these", band: "now", question: "Run these steps for https://github.com/ex/repo/pull/9?", advice: "a", replies: ["a"], asked: "2026-10-31T12:00:00Z", state: "asked"},
    {id: "linear-status-released", band: "now", question: "Add a Linear status named Released? https://github.com/ex/repo/pull/9", advice: "a", replies: ["a"], asked: "2026-10-31T12:00:00Z", state: "asked"},
    {id: "approve-prod-deploy", band: "now", question: "Approve the production deploy of https://github.com/ex/repo/pull/9?", advice: "a", replies: ["a"], asked: "2026-10-31T12:00:00Z", state: "asked"},
    {id: "hold-rollout", band: "now", question: "Lift the hold and roll out https://github.com/ex/repo/pull/9?", advice: "a", replies: ["a"], asked: "2026-10-31T12:00:00Z", state: "asked"},
    {id: "pc-123-review-golive", band: "now", question: "Go for the probe? https://github.com/ex/repo/pull/9", advice: "a", replies: ["a"], asked: "2026-10-31T12:00:00Z", state: "asked"},
    {id: "linear-status-was-held", band: "now", question: "Add a Linear status? https://github.com/ex/repo/pull/9 was on hold for review", advice: "a", replies: ["a"], asked: "2026-10-31T12:00:00Z", state: "asked"},
    {id: "review-ask", band: "now", question: "Review https://github.com/ex/repo/pull/9 before it ships?", advice: "a", replies: ["a"], asked: "2026-10-31T12:00:00Z", state: "asked"},
    {id: "closed-install", band: "now", question: "Install https://github.com/ex/repo/pull/10?", advice: "a", replies: ["a"], asked: "2026-10-31T12:00:00Z", state: "asked"},
    {id: "closed-deploy", band: "now", question: "Deploy https://github.com/ex/repo/pull/10 to production?", advice: "a", replies: ["a"], asked: "2026-10-31T12:00:00Z", state: "asked"},
    {id: $k3, band: "now", question: "Which category word?", advice: "a", replies: ["a"], asked: "2026-10-31T08:00:00Z", state: "asked"},
    {id: $k4, band: "now", question: "Which category word?", advice: "a", replies: ["a"], asked: "2026-10-31T08:00:00Z", state: "asked"},
    {id: $k5, band: "now", question: "Which category word?", advice: "a", replies: ["a"], asked: "2026-10-31T08:00:00Z", state: "asked"},
    {id: $k6, band: "now", question: "Which category word?", advice: "a", replies: ["a"], asked: "2026-10-31T08:00:00Z", state: "asked"}]' \
    "$pages/_api_captains-log" > "$pages/log.tmp" && mv "$pages/log.tmp" "$pages/_api_captains-log"
  officer live run page-check --date "$KEY" >/dev/null || fail "run must succeed"
  json="$home/data/officers/page-check/$KEY.json"
  assert_equals "approve-ci-run:ex/repo#9 approve-fix:ex/repo#9 closed-deploy:ex/repo#10 closed-install:ex/repo#10 hold-ask:ex/repo#9 hold-enables:ex/repo#9 merge-word:ex/repo#9 review-ask:ex/repo#9 snoozed-past-closed-pr:ex/repo#10" \
    "$(jq -r '[.findings[] | select(.kind == "stale-card" and (.id | test(":ex/repo#(9|10)$"))) | .id | sub("^stale-card:Captain.s Log:"; "")] | sort | join(" ")' "$json")" \
    "a merged PR stales a merge-word, approve or hold card even when it mentions a run or what the PR enables, a review ask too, but not a production card (even one worded approve or hold), a card that asks to run, install or go live, or one that asks for a Linear status, even when a hold or review word describes the PR; a closed-unmerged PR still flags"
  assert_equals "$(printf '%s\n' "$k4:resolved" "$k5:resolved" | sort | paste -sd' ')" \
    "$(jq -r --arg a "$k3" --arg b "$k4" --arg c "$k5" --arg d "$k6" '[.findings[] | select(.kind == "stale-card" and (.id | test("(" + $a + "|" + $b + "|" + $c + "|" + $d + "):resolved$"))) | .id | sub("^stale-card:Captain.s Log:"; "")] | sort | join(" ")' "$json")" \
    "a captain answer or release stales a card, not a routing sweep or a reconcile"
  pass "fm-officer page-check: an open production action and an unanswered decision are not stale"
}

test_a_card_snoozed_to_a_future_date_is_not_resolved_stale() {
  local home json k7 k8 pages
  home=$(make_world snoozed-resolved)
  pages="$TMP_ROOT/snoozed-resolved/pages"
  k7="task-k-k7-$(printf 'task-k\0k7' | sha256sum | cut -c1-10)"
  k8="task-k-k8-$(printf 'task-k\0k8' | sha256sum | cut -c1-10)"
  cat >> "$home/state/task-k.status" <<STATUS
needs-decision [at=$((E - 600))] [key=k7]: pick a tier
resolved [key=k7] [at=$((E + 60))]: answered: Lee chose
needs-decision [at=$((E - 600))] [key=k8]: pick a tier
resolved [key=k8] [at=$((E + 60))]: answered: Lee chose
STATUS
  jq --arg k7 "$k7" --arg k8 "$k8" '.value.cards += [
    {id: $k7, band: "later", question: "Which tier?", advice: "a", replies: ["a"], asked: "2026-10-31T08:00:00Z", state: "snoozed", until: "2026-12-01T00:00:00Z"},
    {id: $k8, band: "later", question: "Which tier?", advice: "a", replies: ["a"], asked: "2026-10-31T08:00:00Z", state: "snoozed", until: "2026-10-28T00:00:00Z"}]' \
    "$pages/_api_captains-log" > "$pages/log.tmp" && mv "$pages/log.tmp" "$pages/_api_captains-log"
  officer snoozed-resolved run page-check --date "$KEY" >/dev/null || fail "run must succeed"
  json="$home/data/officers/page-check/$KEY.json"
  assert_equals "$(printf '%s\n' "$k8:resolved" "$k8:snooze" | sort | paste -sd' ')" \
    "$(jq -r --arg a "$k7" --arg b "$k8" '[.findings[] | select(.id | test("(" + $a + "|" + $b + "):")) | .id | sub("^stale-card:Captain.s Log:"; "")] | sort | join(" ")' "$json")" \
    "a card snoozed to a future date is not stale even when its status line was answered elsewhere; the same card past its snooze still flags"
  pass "fm-officer page-check: a card snoozed to a future date is not resolved-stale"
}

test_bosun_rules_and_unexpected_shapes() {
  local home d out json md
  home=$(make_world shapes)
  d="$TMP_ROOT/shapes/pages"
  jq -n '{runs: [{run: {startedAt: "2026-10-30T12:00:00Z"}}, {run: {startedAt: "2026-10-29T04:37:00Z"}}]}' > "$d/_api_runs_bosun-maintenance_results"
  jq -n '[]' > "$d/_api_runs"
  jq -n '{value: {state: {written_at: "2026-10-31T14:00:00Z", stale_after_minutes: "soon"}}}' > "$d/_api_progress-officer"
  jq -n '{source: "bosun", cards: ["bosun-ep", 3, {id: "bosun-ep", lifecycle: "closed"}]}' > "$d/_api_captains-log_facts_source_bosun"
  jq '.value.suggestions = "none" | .value.choice = [1, "x"]' "$d/_api_captains-log" > "$d/log.tmp" && mv "$d/log.tmp" "$d/_api_captains-log"
  printf '# Shared\nRoutine clean-up needs no approval (Lee, 2026-10-31).\n' > "$home/data/captain-shared.md"
  out=$(officer shapes run page-check --date "$KEY") || fail "unexpected JSON shapes must not fail the run: $out"
  json="$home/data/officers/page-check/$KEY.json"
  md="$home/data/officers/page-check/$KEY.md"
  assert_equals "page-old:Bosun:results page-old:Business health:business-health page-old:Progress officer:progress-officer page-old:Runs:runs page-old:Velocity audit:velocity-audit" \
    "$(ids "$json" page-old)" "Bosun's newest result is 26.5 hours old, a list for Runs and a word for the gap are unreadable pages"
  assert_contains "$(cat "$md")" "Runs: unreadable" "the Runs page that answered a list is named unreadable"
  assert_contains "$(cat "$md")" "shown-after-done] Captain's Log - bosun-ep" "a closed card record among malformed entries is still read"
  assert_contains "$(cat "$md")" "Coverage: no standing-rule lines in $home/data/captain-shared.md" \
    "a rules file with only prose is a coverage note, not a silent empty check"
  assert_equals "" "$(ids "$json" standing-rule)" "no rule line means no standing-rule finding"
  pass "fm-officer page-check: Bosun's page gap, an empty rules file and unexpected JSON shapes are findings or notes, not crashes"
}

test_unchanged_pages_stay_quiet_until_the_reminder() {
  local home first later
  home=$(make_world quiet)
  first=$(officer quiet run page-check --date "$KEY") || fail "first run must succeed"
  assert_not_contains "$first" "DIGEST $KEY 0 " "the first run reports its findings as new"
  assert_contains "$(officer quiet run page-check --date "$KEY")" "DIGEST $KEY 0 " "an unchanged page set reports nothing new"
  assert_no_grep "NEW" "$home/data/officers/page-check/$KEY.md" "nothing is marked new on the repeat"
  later=$(FM_OFFICER_NOW=$((NOW + 25 * 3600)) PATH="$TMP_ROOT/quiet/fakebin:$PATH" FM_HOME="$home" "$OFFICER" run page-check --date "$KEY") \
    || fail "a later run must succeed"
  assert_not_contains "$later" "DIGEST $KEY 0 " "a finding nobody fixed is reported again after the reminder window"
  rm -f "$TMP_ROOT/quiet/pages/_api_runs"
  assert_contains "$(FM_OFFICER_NOW=$((NOW + 25 * 3600)) PATH="$TMP_ROOT/quiet/fakebin:$PATH" FM_HOME="$home" "$OFFICER" run page-check --date "$KEY")" \
    "DIGEST $KEY 1 " "only the finding that appeared is new"
  pass "fm-officer page-check: an unchanged page set is quiet until the reminder window passes"
}

test_unreachable_app_is_a_finding_not_a_failed_run() {
  local home out
  home=$(make_world down)
  : > "$TMP_ROOT/down/unreachable"
  out=$(officer down run page-check --date "$KEY") || fail "an unreachable app must not fail the run: $out"
  assert_contains "$(cat "$home/data/officers/page-check/$KEY.md")" "Home: app unreachable" "the md names the unreachable app"
  assert_contains "$out" "DIGEST $KEY " "the run still produces its digest"
  pass "fm-officer page-check: an unreachable app is a finding, not a failed run"
}

test_scheduled_slot_and_read_only_boundary() {
  local home calls
  home=$(make_world slot)
  officer slot run page-check >/dev/null || fail "run with no date must succeed"
  assert_present "$home/data/officers/page-check/$KEY.json" "a run with no date takes the interval slot key"
  assert_equals "$KEY" "$(awk '{print $2}' "$home/data/officers/page-check/runs.log" | tail -1)" "runs.log is keyed by the slot"
  calls=$(cat "$TMP_ROOT/slot/fakebin/curl.calls")
  assert_not_contains "$calls" "-X" "no request carries a method override"
  assert_not_contains "$calls" "--data" "no request carries a body"
  assert_not_contains "$calls" "PUT" "no request writes"
  assert_equals 1 "$(grep -c '/api/captains-log$' "$TMP_ROOT/slot/fakebin/curl.calls")" "the Captain's Log is fetched once a run"
  assert_equals "" "$(grep -v '^api GET ' "$TMP_ROOT/slot/fakebin/gh.calls" || true)" "the forge is only read with GET requests"
  assert_equals "" "$(cd "$home" && find . -path ./data/officers/page-check -prune -o -newer "$home/data/officers.md" -type f -print | grep -v '^./state/' || true)" \
    "nothing outside the lane is written"
  pass "fm-officer page-check: a scheduled run takes the slot key and only reads"
}


count_lines() {  # <pattern> <file>: how many lines match; 0 when the file does not exist
  local n
  n=$(grep -c -- "$1" "$2" 2>/dev/null || true)
  echo "${n:-0}"
}

creates() {  # <log>: the number of verified creates in a fake Linear log
  count_lines "^issue create .*--verify" "$1"
}

# linear_world <name> [extra registry fields]: a world whose page-check line writes Linear items through the fake.
# Call it directly, not in $(...): it sets LW_HOME and FAKE_LINEAR_DIR for the test.
linear_world() {
  local name=$1 home
  home=$(make_world "$name")
  LW_HOME=$home
  printf -- '- page-check - Checks the fleet app pages (role: pagecheck; cadence: every 2h; app: https://app.test; writes: linear; jev: /nonexistent/jev.py%s; model: none; added 2026-10-31)\n' \
    "${2:-}" > "$home/data/officers.md"
  export FAKE_LINEAR_DIR="$TMP_ROOT/$name/linear"
  mkdir -p "$FAKE_LINEAR_DIR"
  printf '%s\n' Bug agent area:fleet > "$FAKE_LINEAR_DIR/labels.txt"
}

later_day() {  # <name> <key>: a run one day after the first
  local name=$1
  FM_OFFICER_NOW=$((NOW + 86400)) PATH="$TMP_ROOT/$name/fakebin:$PATH" FM_HOME="$TMP_ROOT/$name/home" "$OFFICER" run page-check --date "$2"
}

test_findings_are_filed_in_linear_under_the_contract() {
  local home json dir log n b
  linear_world filing
  home=$LW_HOME
  dir=$FAKE_LINEAR_DIR
  log=$dir/log
  json="$home/data/officers/page-check/$KEY.json"
  officer filing run page-check --date "$KEY" >/dev/null || fail "run must succeed"
  n=$(jq '.findings | length' "$json")
  b=$(jq '[.findings[].linear.issue] | unique | length' "$json")
  assert_equals "$b" "$(jq '[.findings[] | .page] | unique | length' "$json")" "the open findings go to one bundle per page"
  assert_equals "$b" "$(creates "$log")" "one item per bundle, not one per finding"
  assert_equals "$b" "$(grep -c '^issue create .*--dry-run' "$log")" "every create is a dry run first, then a verified write"
  assert_equals "$b" "$(count_lines '^issue create --team FLEET --title Automated findings: .* (page check) .*--label Bug --verify' "$log")" \
    "each item is titled by its page, with one Type, in team FLEET"
  assert_equals "0" "$(count_lines '^issue create .*\(--label agent\|--label area:fleet\|--project\)' "$log")" "with no Source label, no area label and no project"
  assert_equals "$b" "$(count_lines '^Location\(:\| unknown:\)' "$dir/bodies")" "every page item has a code location or a reason"
  assert_equals 0 "$(count_lines '^issue create .*--estimate' "$log")" "a disabled FLEET scale leaves estimates unset"
  assert_equals "$n" "$(count_lines '^- \[ \] page-check-fp:' "$dir/bodies")" "every finding is one checklist line carrying its fingerprint"
  assert_equals "$b" "$(count_lines '^page-check-fp:' "$dir/bodies")" "and each bundle's own marker is alone on its line"
  assert_no_grep "Approve deleting 475" "$dir/bodies" "no card question reaches Linear"
  assert_no_grep "Which key" "$dir/bodies" "no card question reaches Linear"
  assert_no_grep "Approve deleting 475" "$log" "nor a title or search"
  assert_contains "$(<"${json%.json}.md")" "- Linear: writes linear;" "the digest has a Linear line"
  assert_equals "true" "$(jq '[.findings[] | select(.linear.issue != null)] | all(.linear.found >= 1 and .linear.score > 0)' "$json")" \
    "the digest shows each filed finding's found count and score"

  officer filing run page-check --date "$KEY" >/dev/null || fail "a same-day re-run must succeed"
  assert_equals "$b" "$(creates "$log")" "a re-run the same day files nothing again"
  assert_equals "0" "$(count_lines '^UPDATE' "$dir/updates")" "and rewrites no bundle"

  later_day filing 2026-11-01T14 >/dev/null || fail "a later-day run must succeed"
  json="$home/data/officers/page-check/2026-11-01T14.json"
  assert_equals "" "$(grep '^issue create .*--verify' "$log" | sed 's/.*--title \(.*\) --body-file.*/\1/' | sort | uniq -d)" \
    "a later day opens no second bundle for a page, though pages that aged overnight add new findings"
  assert_equals "0" "$(count_lines '^COMMENT' "$dir/comments")" "a bundle gets no per-finding comment"
  assert_equals "true" "$(jq '[.findings[] | select(.id == "page-old:Velocity audit:velocity-audit")][0].linear | .found == 2 and .score == 6.34' "$json")" \
    "the finding's own found count of 2 lifts a high finding's score from 4 to 6.34"
  pass "fm-officer page-check: every finding is filed once in its page's bundle, its found count rises, and no card words are sent"
}

test_page_defects_start_and_settled_cards_do_not() {
  local home json office
  linear_world starts
  home=$LW_HOME
  json="$home/data/officers/page-check/$KEY.json"
  officer starts run page-check --date "$KEY" >/dev/null || fail "run must succeed"
  assert_equals "page-old:Velocity audit:velocity-audit" "$(jq -r '[.start_requests[] | select(.kind == "page-check-finding") | .id] | join(",")' "$json")" \
    "only the high page defect starts at found 1; a medium one needs a higher found count"
  assert_equals "0" "$(jq '[.start_requests[] | select(.id // "" | startswith("standing-rule") or startswith("stale-card"))] | length' "$json")" \
    "a card a standing rule settles, or a stale card, is filed and never started"
  assert_equals "true" "$(jq --arg h "$home" '[.start_requests[] | .execute |
      (.action == "start" and .env.FM_HOME == $h and (.request_id | test("^page-check-2026-10-31-[0-9a-f]{16}$")) and (.argv | length) == 7
       and (.argv[0] | endswith("/fm-inbox.sh")) and .argv[1:6] == ["note", "--request-id", .request_id, "--json", "--"])] | all' "$json")" \
    "the request is the inbox note call an office delivers, addressed to this home without a start-home"
  assert_equals "page-check-officer" "$(jq -r .source "$json")" "the digest names its source so an office delivers its start requests"
  assert_equals "$(jq '.start_requests | length' "$json")" "$(grep -c 'fm-inbox.sh' "$home/data/officers/page-check/$KEY.start-requests.sh")" \
    "this home's requests are also written as a shell handoff"
  officer starts run page-check --date "$KEY" >/dev/null || fail "a same-day re-run must succeed"
  assert_equals "1" "$(jq '[.start_requests[] | select(.kind == "page-check-finding")] | length' "$json")" "the request repeats on every run of the same day"
  later_day starts 2026-11-01T14 >/dev/null || fail "a later-day run must succeed"
  assert_equals "0" "$(jq '[.start_requests[] | select(.kind == "page-check-finding" and .id == "page-old:Velocity audit:velocity-audit")] | length' \
    "$home/data/officers/page-check/2026-11-01T14.json")" "a later day never asks twice"

  office="$TMP_ROOT/starts/office"
  mkdir -p "$office/state/inbox"
  PATH="$TMP_ROOT/starts/fakebin:$PATH" python3 -I "$ROOT/bin/fm-officer-page-check.py" run --key "$KEY" --out "$TMP_ROOT/starts/direct" \
    --app https://app.test --now "$NOW" --fm-home "$home" --start-home "$office=firstmate,skills,fleet-app=quartermaster=the fleet" \
    --writes linear --jev /nonexistent/jev.py >/dev/null || fail "a run with a start-home must succeed"
  assert_equals "$office" "$(jq -r '[.start_requests[].execute.env.FM_HOME] | unique | join(",")' "$TMP_ROOT/starts/direct/$KEY.json")" \
    "a page defect goes to the office that dispatches the fleet repositories"
  pass "fm-officer page-check: a page defect starts through the Quartermaster, a settled card never does"
}

test_no_writes_a_missing_label_and_the_cap() {
  local home json dir
  linear_world nowrites
  home=$LW_HOME
  printf -- '- page-check - Checks pages (role: pagecheck; cadence: every 2h; app: https://app.test; model: none; added 2026-10-31)\n' > "$home/data/officers.md"
  officer nowrites run page-check --date "$KEY" >/dev/null || fail "run must succeed"
  assert_absent "$FAKE_LINEAR_DIR/log" "without writes: linear no Linear call is made"
  assert_equals "0" "$(jq '.start_requests | length' "$home/data/officers/page-check/$KEY.json")" "and nothing starts"

  linear_world nolabel
  home=$LW_HOME
  dir=$FAKE_LINEAR_DIR
  printf '%s\n' agent area:fleet > "$dir/labels.txt"
  officer nolabel run page-check --date "$KEY" >/dev/null || fail "a run with a missing label must succeed"
  assert_equals "0" "$(creates "$dir/log")" "a Type label team FLEET lacks means nothing is filed"
  assert_contains "$(<"$home/data/officers/page-check/$KEY.md")" "Not filed" "and the digest says so"
  assert_equals "0" "$(jq '.start_requests | length' "$home/data/officers/page-check/$KEY.json")" "an unfiled finding is not started"

  linear_world capped "; max-creates: 2"
  home=$LW_HOME
  dir=$FAKE_LINEAR_DIR
  json="$home/data/officers/page-check/$KEY.json"
  officer capped run page-check --date "$KEY" >/dev/null || fail "a capped run must succeed"
  assert_equals "2" "$(creates "$dir/log")" "max-creates bounds the items one run creates"
  assert_contains "$(<"${json%.json}.md")" "Not filed (over max-creates for this run)" "the overflow is named in the digest"
  assert_equals "true" "$(jq '. as $d | [.start_requests[] | select(.kind == "page-check-finding") | .id] | all(. as $i | [$d.findings[] | select(.id == $i)][0].linear.issue != null)' "$json")" \
    "only a finding whose item exists is started"
  pass "fm-officer page-check: no writes, a missing label and the create cap bound what is filed and started"
}

# raise_to_start <name> <finding id>: files the world's findings, then makes the given finding's found count 2, so the
# next day raises it to 3, which lifts a medium finding to the start minimum of 4. Prints the next day's digest path.
raise_to_start() {
  local name=$1 id=$2 json issue fp day2=2026-11-01T14
  officer "$name" run page-check --date "$KEY" >/dev/null || fail "run must succeed"
  json="$LW_HOME/data/officers/page-check/$KEY.json"
  issue=$(jq -r --arg i "$id" '[.findings[] | select(.id == $i)][0].linear.issue' "$json")
  assert_not_contains "$issue" "null" "the finding $id is filed"
  printf 2 > "$FAKE_LINEAR_DIR/count.$issue"
  # A bundled finding keeps its own found count: the later day makes it 3, enough to start.
  fp=$(printf '%s\0%s\0%s' "${id%%:*}" "$(cut -d: -f2 <<<"$id")" "$id" | sha256sum | cut -d' ' -f1)
  jq --arg fp "$fp" '.members[$fp].count = 2' "$LW_HOME/data/officers/page-check/found.json" > "$LW_HOME/data/officers/page-check/found.tmp" \
    && mv "$LW_HOME/data/officers/page-check/found.tmp" "$LW_HOME/data/officers/page-check/found.json"
  later_day "$name" "$day2" >/dev/null || fail "a later-day run must succeed"
  printf '%s\n' "$LW_HOME/data/officers/page-check/$day2.json"
}

test_a_closed_item_is_never_reopened() {
  local home json dir fp n
  linear_world closedprobe
  officer closedprobe run page-check --date "$KEY" >/dev/null || fail "probe run must succeed"
  fp=$(sed -n 's/^- \[ \] page-check-fp:\([0-9a-f]*\) Velocity audit: page-old velocity-audit .*/\1/p' "$FAKE_LINEAR_DIR/bodies" | head -1)
  n=$(creates "$FAKE_LINEAR_DIR/log")
  assert_not_contains "$fp" " " "the probe finds the velocity-audit fingerprint"
  linear_world closedhit
  home=$LW_HOME
  dir=$FAKE_LINEAR_DIR
  printf '%s\n' "$fp" > "$dir/exists.txt"
  echo Done > "$dir/state.PC-55"
  json="$home/data/officers/page-check/$KEY.json"
  officer closedhit run page-check --date "$KEY" >/dev/null || fail "run must succeed"
  assert_equals "PC-55" "$(jq -r '[.findings[] | select(.id == "page-old:Velocity audit:velocity-audit")][0].linear.recurrence_of' "$json")" \
    "the repeat of a closed item matches it by fingerprint and names it"
  assert_equals 0 "$(grep -cE '^issue (update|comment) PC-55 ' "$dir/log")" "the closed item is never written or commented"
  assert_equals 1 "$(grep -cF -- "page-check-fp:$fp Velocity audit: page-old velocity-audit" "$dir/bodies")" "the recurrence goes on the page's bundle once"
  assert_contains "$(cat "$dir/bodies")" "recurred, was in PC-55" "its line names the closed item"
  pass "fm-officer page-check: a recurring closed finding never reopens its item; it goes to the page's bundle naming it"
}

test_a_settled_production_card_shown_again_starts_its_page_fix() {
  local json
  linear_world prodcard
  jq '.value.cards += [{id: "payments-legal-merge-asks-2026-11-07", band: "now", question: "Go for production deploy of 1.2.3?", advice: "a", replies: ["a"], asked: "2026-10-31T12:00:00Z", state: "asked"}]' \
    "$TMP_ROOT/prodcard/pages/_api_captains-log" > "$TMP_ROOT/prodcard/captains-log.json"
  cp "$TMP_ROOT/prodcard/captains-log.json" "$TMP_ROOT/prodcard/pages/_api_captains-log"
  jq '.cards += [{id: "payments-legal-merge-asks-2026-11-07", lifecycle: "closed"}]' "$TMP_ROOT/prodcard/pages/_api_captains-log_facts_source_bosun" > "$TMP_ROOT/prodcard/facts.json"
  cp "$TMP_ROOT/prodcard/facts.json" "$TMP_ROOT/prodcard/pages/_api_captains-log_facts_source_bosun"
  json=$(raise_to_start prodcard "shown-after-done:Captain's Log:payments-legal-merge-asks-2026-11-07" | tail -n 1)
  assert_no_grep "production deploy" "$FAKE_LINEAR_DIR/bodies" "the card's words never reach Linear"
  assert_equals "1" "$(jq '[.start_requests[] | select(.kind == "page-check-finding" and .id == "shown-after-done:Captain'"'"'s Log:payments-legal-merge-asks-2026-11-07")] | length' "$json")" \
    "the re-shown card's page fix starts at the start minimum, though the card asks for a production deploy"
  assert_equals "0" "$(jq '[.held[] | select(.title | contains("payments-legal-merge-asks-2026-11-07"))] | length' "$json")" "and it is not held for Lee"
  pass "fm-officer page-check: a settled production-deploy card whose id names payments starts its fleet-app page fix when shown again"
}

test_a_fix_in_a_reserved_class_is_held_for_lee() {
  local json
  linear_world held
  jq '.jobs += [{id: "stripe-billing-sync", label: "Billing sync", officer: "bosun", state: "live", health: "failing", nextDueAt: "2026-11-01T00:00:00Z"}]' \
    "$TMP_ROOT/held/pages/_api_runs" > "$TMP_ROOT/held/runs.json"
  cp "$TMP_ROOT/held/runs.json" "$TMP_ROOT/held/pages/_api_runs"
  json=$(raise_to_start held "page-old:Runs:stripe-billing-sync" | tail -n 1)
  assert_equals "0" "$(jq '[.start_requests[] | select(.id == "page-old:Runs:stripe-billing-sync")] | length' "$json")" "a fix to a billing job is never started"
  assert_equals "1" "$(jq '.asks_for_lee | length' "$json")" "the run carries one needs-decision line"
  assert_equals "page-check-holds-2026-11-01" "$(jq -r '.asks_for_lee[0].key' "$json")" "it is keyed for the day"
  assert_contains "$(jq -r '.asks_for_lee[0].line' "$json")" "Runs job stripe-billing-sync: page-old (payments-billing)" "the line names the finding and its reserved class"
  pass "fm-officer page-check: a finding whose own fix is in a reserved class is filed and held for Lee, never started"
}

nightly_world() {  # <name>: a failing nightly-e2e job whose finding the ledger already ties to the legacy umbrella PC-4420
  local name=$1 fp
  linear_world "$name"
  jq '.jobs += [{id: "nightly-e2e", label: "Nightly E2E", officer: "surgeon", state: "live", health: "failing", nextDueAt: "2026-11-01T00:00:00Z"}]' \
    "$TMP_ROOT/$name/pages/_api_runs" > "$TMP_ROOT/$name/runs.json"
  cp "$TMP_ROOT/$name/runs.json" "$TMP_ROOT/$name/pages/_api_runs"
  fp=$(printf '%s\0%s\0%s' page-old Runs "page-old:Runs:nightly-e2e" | sha256sum | cut -d' ' -f1)
  mkdir -p "$LW_HOME/data/officers/page-check"
  jq -n --arg fp "$fp" '{($fp): "PC-4420"}' > "$LW_HOME/data/officers/page-check/filed-fingerprints.json"
}

test_the_nightly_job_finding_names_per_failure_items_and_files_no_umbrella() {
  local json log
  nightly_world nightly
  printf '%s\n' '[{"identifier":"PC-190","title":"Automated findings: Explore (nightly E2E)","stateType":"unstarted"},
{"identifier":"PC-191","title":"Automated findings: Billing (flaky tests) part 2","stateType":"started"},
{"identifier":"PC-192","title":"Automated findings: Old (nightly E2E)","stateType":"completed"},
{"identifier":"PC-193","title":"Automated findings: Explore (code review)","stateType":"unstarted"}]' > "$FAKE_LINEAR_DIR/issues.PC.json"
  printf '%s\n' '[{"identifier":"FLEET-90","title":"Automated findings: fleet-app (nightly E2E)","stateType":"unstarted"}]' > "$FAKE_LINEAR_DIR/issues.FLEET.json"
  officer nightly run page-check --date "$KEY" >/dev/null || fail "run must succeed"
  json="$LW_HOME/data/officers/page-check/$KEY.json"
  log="$FAKE_LINEAR_DIR/log"
  assert_equals "per-failure" "$(jq -r '.findings[] | select(.id == "page-old:Runs:nightly-e2e") | .linear.action' "$json")" \
    "the nightly-e2e finding is reported as pointing at per-failure items"
  assert_equals "null" "$(jq -r '.findings[] | select(.id == "page-old:Runs:nightly-e2e") | .linear.issue' "$json")" "and it carries no item of its own"
  assert_equals "FLEET-90 PC-190 PC-191" "$(jq -r '.findings[] | select(.id == "page-old:Runs:nightly-e2e") | .linear.per_failure_items | join(" ")' "$json")" \
    "it names the open nightly E2E and flaky-test bundles of teams PC and FLEET, not a closed one or another family"
  assert_no_grep "PC-4420" "$log" "the legacy umbrella is never viewed, reopened or bumped"
  assert_no_grep "nightly-e2e" "$FAKE_LINEAR_DIR/bodies" "no item or bundle line is filed for the umbrella finding"
  assert_not_contains "$(jq -r '.findings[] | select(.id == "page-old:Runs:bad-job") | .linear.issue' "$json")" "null" "other Runs jobs are still filed"
  assert_contains "$(cat "$LW_HOME/data/officers/page-check/$KEY.md")" "FLEET-90, PC-190, PC-191" "the digest names the per-failure items"
  pass "fm-officer page-check: a failing nightly-e2e job names the surgeon's open per-failure items and files no umbrella item"
}

test_the_nightly_job_finding_with_no_open_item_is_reported_and_files_nothing() {
  local json
  nightly_world nightlynone
  printf '%s\n' '[{"identifier":"PC-192","title":"Automated findings: Old (nightly E2E)","stateType":"completed"}]' > "$FAKE_LINEAR_DIR/issues.PC.json"
  officer nightlynone run page-check --date "$KEY" >/dev/null || fail "run must succeed"
  json="$LW_HOME/data/officers/page-check/$KEY.json"
  assert_equals "1" "$(jq '[.findings[] | select(.id == "page-old:Runs:nightly-e2e")] | length' "$json")" "the finding is still in the digest"
  assert_contains "$(jq -r '.findings[] | select(.id == "page-old:Runs:nightly-e2e") | .linear.reason' "$json")" "no open per-failure item" \
    "which says no per-failure item is open"
  assert_no_grep "PC-4420" "$FAKE_LINEAR_DIR/log" "and the umbrella is left alone"
  assert_no_grep "nightly-e2e" "$FAKE_LINEAR_DIR/bodies" "and nothing is filed for it"
  pass "fm-officer page-check: a failing nightly-e2e job with no open per-failure item stays in the digest and opens no item"
}

test_an_unreadable_item_list_is_not_read_as_no_open_item() {
  local json reason
  nightly_world nightlyfail
  : > "$FAKE_LINEAR_DIR/list-fail.PC"
  printf '%s\n' '[{"identifier":"FLEET-90","title":"Automated findings: fleet-app (nightly E2E)","stateType":"unstarted"}]' > "$FAKE_LINEAR_DIR/issues.FLEET.json"
  officer nightlyfail run page-check --date "$KEY" >/dev/null || fail "run must succeed"
  json="$LW_HOME/data/officers/page-check/$KEY.json"
  reason=$(jq -r '.findings[] | select(.id == "page-old:Runs:nightly-e2e") | .linear.reason' "$json")
  assert_contains "$reason" "not read" "an unreadable list says so"
  assert_not_contains "$reason" "no open per-failure item" "and is never reported as an empty list"
  assert_not_contains "$reason" "FLEET-90" "nor as the readable team's items alone"
  rm -f "$FAKE_LINEAR_DIR/list-fail.PC"
  printf '%s\n' '[{"identifier":"PC-190","title":"Automated findings: Explore (nightly E2E)","stateType":"unstarted"}]' > "$FAKE_LINEAR_DIR/issues.PC.json"
  later_day nightlyfail 2026-11-01T14 >/dev/null || fail "a later run must succeed"
  assert_equals "FLEET-90 PC-190" "$(jq -r '.findings[] | select(.id == "page-old:Runs:nightly-e2e") | .linear.per_failure_items | join(" ")' \
    "$LW_HOME/data/officers/page-check/2026-11-01T14.json")" "the next run with a readable list names the open item"
  pass "fm-officer page-check: an unreadable PC item list is reported as not read, and the next readable run recovers"
}

pps_world() {  # <name> <summary> [tie]: a failing post-pile-specs job whose latest finished run ends with <summary>; "tie" ledgers its finding to PC-4420
  local name=$1 fp
  linear_world "$name"
  jq --arg s "$2" '.jobs += [{id: "post-pile-specs", label: "Post-pile specs", officer: "surgeon", state: "live", health: "failing", nextDueAt: "2026-11-01T00:00:00Z", latest: {status: "finished", summary: $s, finishedAt: "2026-10-31T04:00:00Z"}}]' \
    "$TMP_ROOT/$name/pages/_api_runs" > "$TMP_ROOT/$name/runs.json"
  cp "$TMP_ROOT/$name/runs.json" "$TMP_ROOT/$name/pages/_api_runs"
  [ "${3:-}" = tie ] || return 0
  fp=$(printf '%s\0%s\0%s' page-old Runs "page-old:Runs:post-pile-specs" | sha256sum | cut -d' ' -f1)
  mkdir -p "$LW_HOME/data/officers/page-check"
  jq -n --arg fp "$fp" '{($fp): "PC-4420"}' > "$LW_HOME/data/officers/page-check/filed-fingerprints.json"
}

pps_runs() {  # <name> <latest json> <lastDone json>: replaces the post-pile-specs job's latest and last finished runs
  jq --argjson l "$2" --argjson d "$3" '(.jobs[] | select(.id == "post-pile-specs")) |= (.latest = $l | .lastDone = $d)' \
    "$TMP_ROOT/$1/pages/_api_runs" > "$TMP_ROOT/$1/runs.json" && cp "$TMP_ROOT/$1/runs.json" "$TMP_ROOT/$1/pages/_api_runs"
}

assert_pps_started() {  # <name> <what broke>
  local json
  json=$(raise_to_start "$1" "page-old:Runs:post-pile-specs" | tail -n 1)
  assert_equals "1" "$(jq '[.start_requests[] | select(.id == "page-old:Runs:post-pile-specs")] | length' "$json")" "a broken job ($2) is filed and started"
}

assert_pps_held_back() {  # <name> <expected count> <expected sha>
  local json="$LW_HOME/data/officers/page-check/$KEY.json" f='.findings[] | select(.id == "page-old:Runs:post-pile-specs")'
  assert_equals "1" "$(jq "[$f] | length" "$json")" "the finding is in the digest"
  assert_equals "failed-spec" "$(jq -r "$f | .linear.action" "$json")" "it files no item"
  assert_equals "null" "$(jq -r "$f | .linear.issue" "$json")" "and carries none"
  assert_contains "$(jq -r "$f | .route" "$json")" "Slarti" "its route sends the failed spec to Slarti"
  assert_contains "$(jq -r "$f | .evidence" "$json")" "$2 failed test(s) on staging $3" "its evidence carries the parsed count and commit"
  assert_equals "0" "$(jq '[.start_requests[] | select(.id == "page-old:Runs:post-pile-specs")] | length' "$json")" "no start request is made"
  assert_no_grep "post-pile-specs" "$FAKE_LINEAR_DIR/bodies" "no bundle line is filed"
  assert_no_grep "PC-4420" "$FAKE_LINEAR_DIR/log" "an open bundle line is neither reopened nor bumped"
}

test_a_post_pile_run_failed_by_a_test_is_reported_for_slarti_and_not_filed() {
  local name count summary i=0
  while IFS='|' read -r count summary; do
    i=$((i + 1)); name=pps$i
    pps_world "$name" "$summary" tie
    officer "$name" run page-check --date "$KEY" >/dev/null || fail "run must succeed"
    assert_pps_held_back "$name" " $count" 641de4b01
    assert_contains "$(cat "$LW_HOME/data/officers/page-check/$KEY.md")" "Slarti" "the digest shows the Slarti route"
  done <<'EOF'
1|1 of 142 tests failed on staging 641de4b01
3|removed a node_modules symlink; 3 of 142 tests failed on staging 641de4b01
4|nothing new: staging tip 641de4b01 was tested last; staging tip 641de4b01 is still red (RED, 4 failed)
3|no spec file changed between 641de4b01 and 8f72f3d4f; staging tip 641de4b01 is still red (RED, 3 failed)
2|waiting: another post-pile run is live; staging tip 641de4b01 is still red (RED, 2 failed)
12|waiting: inside the nightly window; staging tip 641de4b01 is still red (RED, 12 failed)
6|waiting: a nightly run holds its lock; staging tip 641de4b01 is still red (RED, 6 failed)
7|waiting: staging tip 641de4b01 is the commit last tested; staging tip 641de4b01 is still red (RED, 7 failed)
8|waiting: staging serves 8f72f3d4f, not the tip; staging tip 641de4b01 is still red (RED, 8 failed)
1|waiting: on slartibartfast: a pile gate or landing holds /home/lee/fm-homes/slarti/state/.staging-lock; staging tip 641de4b01 is still red (RED, 1 failed)
9|waiting: an E2E or Playwright test run is live: pid 4242; staging tip 641de4b01 is still red (RED, 9 failed)
10|waiting: on slartibartfast: release worker process 4242; staging tip 641de4b01 is still red (RED, 10 failed)
5|removed a node_modules symlink; waiting: inside the nightly window; staging tip 641de4b01 is still red (RED, 5 failed)
EOF
  pass "fm-officer page-check: a post-pile-specs run that failed on a test is digest-only for Slarti, in every summary form"
}

test_a_post_pile_job_that_broke_is_still_filed_and_started() {
  local name summary i=0
  for summary in "INVALID: the Playwright report holds no tests (e2e.sh exit 1)" "" "something new nobody planned for" \
    "1 of 142 tests failed on staging 641de4b01 and more" "waiting: inside the nightly window; staging tip 641de4b01 is still red (INVALID, 0 failed)" \
    "waiting: inside the nightly window; staging tip 641de4b01 is still red (RED, 0 failed)" \
    "could not read the staging tip; staging tip 641de4b01 is still red (RED, 1 failed)" \
    "waiting: could not read the staging branch from GitHub; staging tip 641de4b01 is still red (RED, 1 failed)" \
    "waiting: clone failed; staging tip 641de4b01 is still red (RED, 1 failed)" \
    "waiting: fetch failed; staging tip 641de4b01 is still red (RED, 1 failed)" \
    "waiting: could not plan the run; staging tip 641de4b01 is still red (RED, 1 failed)" \
    "waiting: cannot ask slartibartfast whether a pile gate or release is live (ssh exit 255); staging tip 641de4b01 is still red (RED, 1 failed)" \
    "waiting: ssh to the gate host timed out; staging tip 641de4b01 is still red (RED, 1 failed)" \
    "nothing new: something else; staging tip 641de4b01 is still red (RED, 1 failed)" \
    "removed a node_modules symlink; waiting: fetch failed; staging tip 641de4b01 is still red (RED, 1 failed)" \
    "No finish report"; do
    i=$((i + 1)); name=ppsb$i
    pps_world "$name" "$summary"
    assert_pps_started "$name" "summary: $summary"
  done
  pass "fm-officer page-check: a post-pile-specs job with an INVALID, blank or unknown summary is still filed and started"
}

test_a_running_post_pile_job_is_judged_by_its_last_finished_run() {
  local running='{"status":"running","summary":null}'
  pps_world ppsrun "" tie
  pps_runs ppsrun "$running" '{"status":"finished","summary":"2 of 142 tests failed on staging 641de4b01","finishedAt":"2026-10-31T04:00:00Z"}'
  officer ppsrun run page-check --date "$KEY" >/dev/null || fail "run must succeed"
  assert_pps_held_back ppsrun " 2" 641de4b01
  pps_world ppsruninv ""
  pps_runs ppsruninv "$running" '{"status":"finished","summary":"INVALID: the Playwright report holds no tests (e2e.sh exit 1)","finishedAt":"2026-10-31T04:00:00Z"}'
  assert_pps_started ppsruninv "running after an INVALID run"
  pass "fm-officer page-check: a running post-pile-specs job is judged by its last finished run"
}

test_a_missed_post_pile_run_after_a_red_run_is_still_filed_and_started() {
  pps_world ppsmissed ""
  pps_runs ppsmissed '{"status":"missed","summary":null}' '{"status":"finished","summary":"1 of 142 tests failed on staging 641de4b01","finishedAt":"2026-10-31T04:00:00Z"}'
  assert_pps_started ppsmissed "missed after a red run"
  pass "fm-officer page-check: a post-pile-specs job that stopped running after a red run is still filed and started"
}

test_a_healthy_post_pile_job_with_a_red_summary_raises_no_finding() {
  local json
  pps_world ppsok "1 of 142 tests failed on staging 641de4b01"
  jq '(.jobs[] | select(.id == "post-pile-specs") | .health) = "working"' "$TMP_ROOT/ppsok/pages/_api_runs" > "$TMP_ROOT/ppsok/runs.json" \
    && cp "$TMP_ROOT/ppsok/runs.json" "$TMP_ROOT/ppsok/pages/_api_runs"
  officer ppsok run page-check --date "$KEY" >/dev/null || fail "run must succeed"
  json="$LW_HOME/data/officers/page-check/$KEY.json"
  assert_equals "0" "$(jq '[.findings[] | select(.id == "page-old:Runs:post-pile-specs")] | length' "$json")" "a job whose health is not failing raises no finding"
  pass "fm-officer page-check: a red summary on a job that is not failing raises no finding"
}

test_another_failing_job_with_a_red_looking_summary_is_unchanged() {
  local json
  pps_world otherjob "1 of 142 tests failed on staging 641de4b01"
  jq '(.jobs[] | select(.id == "bad-job") | .latest) = {status: "finished", summary: "1 of 142 tests failed on staging 641de4b01", finishedAt: "2026-10-31T04:00:00Z"}' \
    "$TMP_ROOT/otherjob/pages/_api_runs" > "$TMP_ROOT/otherjob/runs.json" && cp "$TMP_ROOT/otherjob/runs.json" "$TMP_ROOT/otherjob/pages/_api_runs"
  officer otherjob run page-check --date "$KEY" >/dev/null || fail "run must succeed"
  json="$LW_HOME/data/officers/page-check/$KEY.json"
  assert_not_contains "$(jq -r '.findings[] | select(.id == "page-old:Runs:bad-job") | .linear.issue' "$json")" "null" "another failing job is still filed"
  pass "fm-officer page-check: only post-pile-specs gets the failed-spec treatment"
}

test_a_page_defect_pattern_is_remembered_once() {
  local home json day2
  linear_world patterns
  home=$LW_HOME
  json="$home/data/officers/page-check/$KEY.json"
  officer patterns run page-check --date "$KEY" >/dev/null || fail "run must succeed"
  assert_equals "1" "$(jq '[.patterns.new[] | select(.line | startswith("Anti-pattern: page-old on Velocity audit "))] | length' "$json")" \
    "a new page-old finding yields one pattern line"
  assert_equals "1" "$(jq '[.findings[] | select(.id == "page-old:Runs:bad-job" and .linear.issue != null)] | length' "$json")" \
    "the failing-job finding (route: page owner: fix the job) is still filed for its owner"
  assert_equals "0" "$(jq '[.patterns.new[].line | select(contains("bad-job") or contains("Safe form: page owner: fix the job."))] | length' "$json")" \
    "a failing-job finding is a stale run, not a code anti-pattern, so it yields no pattern line"
  assert_contains "$(jq -r '[.patterns.new[] | select(.line | contains("Velocity audit"))][0].line' "$json")" "Safe form: page owner: restore the page's feed" \
    "its safe form is the finding's route"
  assert_equals "true" "$(jq '[.patterns.new[].line] | all(startswith("Anti-pattern: page-old on ") or startswith("Anti-pattern: shown-after-done on "))' "$json")" \
    "a card a rule settles, or a stale card, is not a bug pattern"
  assert_equals "0" "$(jq '[.patterns.new[].line | select(contains("Bosun asks about an episode") or contains("bosun-ep"))] | length' "$json")" \
    "a pattern never carries a card's words or id"
  assert_equals "0" "$(jq '[.patterns.new[].line | select(test("[0-9]{4}-[0-9]{2}-[0-9]{2}|[0-9]+ hour"))] | length' "$json")" "a pattern carries no timestamp or age"
  assert_equals "1 2" "$(jq -r '[.patterns.new[] | select(.line | startswith("Anti-pattern: shown-after-done on "))] | "\(length) \(.[0].count)"' "$json")" \
    "two cards re-shown on the same page are one pattern, counted twice"
  assert_equals "1 true" "$(jq -r '[.start_requests[] | select(.kind == "pattern-memory") | .patterns[]] | "\(length) \(all(.line | startswith("Anti-pattern: shown-after-done on ") and contains(". Safe form: ")))"' "$json")" \
    "only the twice-seen shown-after-done pattern (not the one-off page-old ones) goes on in the pattern-memory start request, with its route as the safe form"
  officer patterns run page-check --date "$KEY" >/dev/null || fail "a same-day re-run must succeed"
  assert_equals "1" "$(jq '[.patterns.new[] | select(.line | contains("Velocity audit"))] | length' "$json")" "a same-day re-run adds no second line"
  day2=2026-11-01T14
  later_day patterns "$day2" >/dev/null || fail "a later-day run must succeed"
  assert_equals "1" "$(jq '[.patterns[] | select(.title | contains("Velocity audit"))] | length' "$home/data/officers/page-check/patterns.json")" \
    "a repeat of the finding on a later day does not duplicate its pattern"
  assert_equals "1" "$(jq '[.patterns[] | select(.title | contains("Velocity audit"))][0].count' "$home/data/officers/page-check/patterns.json")" \
    "nor counts it again"
  assert_not_equals "$(jq -r '[.findings[] | select(.id | startswith("page-old:Business health"))][0].title' "$json")" \
    "$(jq -r '[.findings[] | select(.id | startswith("page-old:Business health"))][0].title' "$home/data/officers/page-check/$day2.json")" \
    "the Business health page is seen old on both days with a different age"
  assert_equals "1" "$(jq '[.patterns[] | select(.title | contains("Business health"))] | length' "$home/data/officers/page-check/patterns.json")" \
    "two sightings of the same old page with different timestamps give one pattern"
  assert_equals "0" "$(jq '[.patterns.new[] | select(.line | contains("Velocity audit"))] | length' "$home/data/officers/page-check/$day2.json")" \
    "and the later day lists it as known, not new"
  pass "fm-officer page-check: a page defect's bad pattern is remembered once, with its route as the safe form"
}


# seed_own_item <id> <kind> <page> <ref> [opening] [extra issue json fields] [evidence]: a single item the officer
# filed on an earlier day, as its ledger and the fake Linear hold it. Sets SEED_FP; the lane state is the world's.
seed_own_item() {
  local id=$1 kind=$2 page=$3 ref=$4 opening=${5:-Filed by the page-check officer from the 2026-11-07T10 page check.} extra=${6:-\{\}} evidence=${7:-the card was open}
  local lane="$LW_HOME/data/officers/page-check" desc
  SEED_FP=$(printf '%s\0%s\0%s' "$kind" "$page" "$kind:$page:$ref" | sha256sum | cut -c1-64)
  desc="$opening
What it is for: a fleet-app page that shows a card a rule already settles, a stale card, a card shown after it was settled, or an old page.
Epic: not assigned; whoever triages this picks one.

Severity: low. Kind: $kind. Page: $page. Object: $ref.
Found: 1 times (first 2026-11-07, last 2026-11-07, by page-check)
Evidence: $evidence.
Route: cl-keeper: close.
page-check-fp:$SEED_FP"
  mkdir -p "$lane"
  jq -n --arg id "$id" --arg d "$desc" --argjson x "$extra" '{identifier: $id, title: "Captain'"'"'s Log: seeded", state: "Todo", stateType: "unstarted", description: $d} + $x' \
    > "$FAKE_LINEAR_DIR/view.$id"
  [ -f "$lane/filed-fingerprints.json" ] || echo '{}' > "$lane/filed-fingerprints.json"
  jq --arg fp "$SEED_FP" --arg id "$id" '.[$fp] = $id' "$lane/filed-fingerprints.json" > "$lane/l.tmp" && mv "$lane/l.tmp" "$lane/filed-fingerprints.json"
}

closes_of() {  # <id>: the verified close moves of an item in the fake Linear log
  count_lines "^issue update $1 --state Done --verify" "$FAKE_LINEAR_DIR/log"
}

test_the_officer_closes_its_own_items_when_the_finding_is_over() {
  local dir log lc ln
  linear_world autoclose
  dir=$FAKE_LINEAR_DIR
  log=$dir/log
  seed_own_item PC-71 stale-card "Captain's Log" "gone-card:unanswered"
  seed_own_item PC-72 page-old "Business health" "business-health-old"
  seed_own_item PC-73 stale-card "Captain's Log" "fine:unanswered"
  officer autoclose run page-check --date "$KEY" >/dev/null || fail "run must succeed"
  assert_equals "1" "$(closes_of PC-71)" "an item whose card is gone from the Captain's Log closes at once"
  lc=$(grep -n '^issue comment PC-71 .*--verify' "$log" | head -1 | cut -d: -f1)
  ln=$(grep -n '^issue update PC-71 --state Done --verify' "$log" | cut -d: -f1)
  assert_equals "true" "$([ -n "$lc" ] && [ -n "$ln" ] && [ "$lc" -lt "$ln" ] && echo true || echo false)" "the reason comment is posted before the move to Done"
  assert_contains "$(grep '^issue comment PC-71 .*--dry-run' "$log" | head -1)" "card gone-card settled at" "the comment says the card settled, and when"
  assert_equals "0" "$(closes_of PC-72)" "a page-old item does not close on its first absent check"
  assert_equals "0" "$(closes_of PC-73)" "a stale-card item whose card is still shown does not close on rule (a)"
  assert_contains "$(<"$LW_HOME/data/officers/page-check/$KEY.md")" "Closed own item PC-71: card gone-card settled" "the digest names the close"
  officer autoclose run page-check --date "$KEY" >/dev/null || fail "a same-key re-run must succeed"
  assert_equals "0" "$(closes_of PC-72)" "a re-run of the same check is not a second check"
  assert_equals "1" "$(closes_of PC-71)" "and a closed item is not closed again"
  later_day autoclose 2026-11-01T14 >/dev/null || fail "a later check must succeed"
  assert_equals "1" "$(closes_of PC-72)" "an item closes once its finding is absent from two checks"
  assert_equals "1" "$(closes_of PC-73)" "and so does a card item whose card is still shown"
  assert_contains "$(grep '^issue comment PC-72 .*--dry-run' "$log" | head -1)" "not recurred in two checks: $KEY, 2026-11-01T14" "the comment names the two checks"
  assert_equals "0" "$(count_lines 'delete' "$log")" "nothing is ever deleted"
  pass "fm-officer page-check: an own item closes when its card settles or its finding is absent from two checks, comment first"
}

test_the_officer_leaves_items_it_may_not_close() {
  local dir fp id
  linear_world keepopen
  dir=$FAKE_LINEAR_DIR
  seed_own_item PC-81 stale-card "Captain's Log" "gone-card:a" "A person wrote this item."
  seed_own_item PC-82 stale-card "Captain's Log" "gone-card:b" "" '{"stateType":"started","state":"In Progress"}'
  seed_own_item PC-83 stale-card "Captain's Log" "gone-card:c" "" '{"assignee":"lee"}'
  seed_own_item PC-84 stale-card "Captain's Log" "gone-card:d" "" '{}' "rotate the signing keys"
  seed_own_item PC-85 stale-card "Captain's Log" "gone-card:e" "" '{"stateType":"completed","state":"Done"}'
  # An item whose finding is still in the check: the Business health page is old, so its finding recurs.
  id="page-old:Business health:business-health"
  seed_own_item PC-86 page-old "Business health" "business-health"
  fp=$(printf '%s\0%s\0%s' page-old "Business health" "$id" | sha256sum | cut -c1-64)
  jq --arg fp "$fp" '.[$fp] = "PC-86"' "$LW_HOME/data/officers/page-check/filed-fingerprints.json" > "$dir/l.tmp" && mv "$dir/l.tmp" "$LW_HOME/data/officers/page-check/filed-fingerprints.json"
  jq --arg fp "$fp" '.description |= sub("page-check-fp:.*$"; "page-check-fp:" + $fp)' "$dir/view.PC-86" > "$dir/v.tmp" && mv "$dir/v.tmp" "$dir/view.PC-86"
  officer keepopen run page-check --date "$KEY" >/dev/null || fail "run must succeed"
  later_day keepopen 2026-11-01T14 >/dev/null || fail "a later check must succeed"
  for id in PC-81 PC-82 PC-83 PC-84 PC-85 PC-86; do
    assert_equals "0" "$(closes_of "$id")" "$id is not closed"
  done
  assert_equals "0" "$(count_lines '^issue comment PC-8[1-6] --body Closed by' "$dir/log")" "and gets no close comment"
  assert_contains "$(<"$LW_HOME/data/officers/page-check/2026-11-01T14.md")" "PC-82 is started" "a started item is named, not closed"
  assert_contains "$(<"$LW_HOME/data/officers/page-check/2026-11-01T14.md")" "PC-84 is in a reserved class" "a reserved-class item is named, not closed"
  pass "fm-officer page-check: a person's, started, assigned, reserved-class, person-closed or still-recurring item is never closed"
}

test_closing_needs_writes_linear_and_budget() {
  local home dir
  linear_world nowriteclose
  home=$LW_HOME
  dir=$FAKE_LINEAR_DIR
  seed_own_item PC-91 stale-card "Captain's Log" "gone-card:a"
  printf -- '- page-check - Checks pages (role: pagecheck; cadence: every 2h; app: https://app.test; model: none; added 2026-10-31)\n' > "$home/data/officers.md"
  officer nowriteclose run page-check --date "$KEY" >/dev/null || fail "run must succeed"
  later_day nowriteclose 2026-11-01T14 >/dev/null || fail "a later run must succeed"
  assert_absent "$dir/log" "without writes: linear no Linear call is made, so nothing is closed"

  linear_world budgetclose "; max-linear-calls: 3"
  dir=$FAKE_LINEAR_DIR
  seed_own_item PC-92 stale-card "Captain's Log" "gone-card:a"
  officer budgetclose run page-check --date "$KEY" >/dev/null || fail "a run that exhausts its budget must succeed"
  assert_equals "0" "$(closes_of PC-92)" "an exhausted call budget closes nothing"
  assert_equals "true" "$([ "$(wc -l < "$dir/log" | tr -d ' ')" -le 3 ] && echo true || echo false)" "and no call goes past the budget"
  pass "fm-officer page-check: no close without writes: linear, and none past the call budget"
}

test_a_check_that_could_not_see_the_finding_does_not_count() {
  local dir pages fakebin
  linear_world unreadclose
  dir=$FAKE_LINEAR_DIR
  pages="$TMP_ROOT/unreadclose/pages"
  fakebin="$TMP_ROOT/unreadclose/fakebin"
  seed_own_item PC-93 page-old "Business health" "business-health-old"
  seed_own_item PC-94 stale-card "Captain's Log" "pr-card:ex/repo#7" "" '{}' "names ex/repo#7, which is merged"
  mv "$pages/_api_business-health" "$pages/business-health.saved"
  cp "$fakebin/gh-axi" "$fakebin/gh-axi.saved"
  printf '#!/usr/bin/env bash\nexit 1\n' > "$fakebin/gh-axi"
  officer unreadclose run page-check --date "$KEY" >/dev/null || fail "run must succeed"
  later_day unreadclose 2026-11-01T14 >/dev/null || fail "a later check must succeed"
  assert_equals "0" "$(closes_of PC-93)" "two checks that could not read the item's page do not close it"
  assert_equals "0" "$(closes_of PC-94)" "two checks that could not read the PR a stale-card item names do not close it"
  assert_equals "0" "$(count_lines '^issue comment PC-9[34] ' "$dir/log")" "and neither item gets a close comment"
  mv "$pages/business-health.saved" "$pages/_api_business-health"
  mv "$fakebin/gh-axi.saved" "$fakebin/gh-axi"
  later_day unreadclose 2026-11-01T16 >/dev/null || fail "a readable check must succeed"
  assert_equals "0" "$(closes_of PC-93)" "the first check that read the page is only one check"
  later_day unreadclose 2026-11-01T18 >/dev/null || fail "a second readable check must succeed"
  assert_equals "1" "$(closes_of PC-93)" "the second check that read the page closes the item"
  assert_equals "0" "$(closes_of PC-94)" "a stale-card item whose PR finding recurs once the PR is read stays open"
  pass "fm-officer page-check: a check that could not read a finding's page or PR does not count toward closing it"
}

test_an_unread_rules_file_or_card_record_does_not_count() {
  local dir home pages
  linear_world unreadinputs
  dir=$FAKE_LINEAR_DIR
  home=$LW_HOME
  pages="$TMP_ROOT/unreadinputs/pages"
  seed_own_item PC-96 standing-rule "Captain's Log" "cleanup:routine-cleanup"
  seed_own_item PC-97 shown-after-done "Captain's Log" "bosun-ep"
  mv "$home/data/captain-shared.md" "$home/data/captain-shared.saved"
  mv "$pages/_api_captains-log_facts_source_bosun" "$pages/facts.saved"
  officer unreadinputs run page-check --date "$KEY" >/dev/null || fail "run must succeed"
  later_day unreadinputs 2026-11-01T14 >/dev/null || fail "a later check must succeed"
  assert_equals "0" "$(closes_of PC-96)" "two checks that could not read the standing rules do not close a standing-rule item"
  assert_equals "0" "$(closes_of PC-97)" "two checks that could not read the card record do not close a shown-after-done item"
  assert_equals "0" "$(count_lines '^issue comment PC-9[67] ' "$dir/log")" "and neither item gets a close comment"
  pass "fm-officer page-check: an unread rules file or card record does not count toward closing a card item"
}

test_a_log_without_cards_does_not_count() {
  local dir pages
  linear_world nocards
  dir=$FAKE_LINEAR_DIR
  pages="$TMP_ROOT/nocards/pages"
  seed_own_item PC-99 stale-card "Captain's Log" "old-ask:unanswered"
  jq '.value = null' "$pages/_api_captains-log" > "$pages/log.tmp" && mv "$pages/log.tmp" "$pages/_api_captains-log"
  officer nocards run page-check --date "$KEY" >/dev/null || fail "run must succeed"
  later_day nocards 2026-11-01T14 >/dev/null || fail "a later check must succeed"
  assert_equals "0" "$(closes_of PC-99)" "two checks of a Captain's Log with no card list do not close a card item"
  assert_equals "0" "$(count_lines '^issue comment PC-99 ' "$dir/log")" "and it gets no close comment"
  pass "fm-officer page-check: a Captain's Log read without a card list does not count toward closing a card item"
}

test_a_recurrence_in_a_blocked_check_resets_the_count() {
  local dir home pages reg
  linear_world blockedreset
  dir=$FAKE_LINEAR_DIR
  home=$LW_HOME
  pages="$TMP_ROOT/blockedreset/pages"
  reg=$(<"$home/data/officers.md")
  seed_own_item PC-98 page-old "Business health" "business-health"
  jq -n '{value: {generated_at: "2026-10-31T14:00:00Z"}}' > "$pages/_api_business-health"
  officer blockedreset run page-check --date "$KEY" >/dev/null || fail "a check without the finding must succeed"
  jq -n '{value: {generated_at: "2026-10-29T06:00:00Z"}}' > "$pages/_api_business-health"
  printf '%s\n' "${reg/; model:/; max-linear-calls: 1; model:}" > "$home/data/officers.md"
  later_day blockedreset 2026-11-01T14 >/dev/null || fail "a check whose filing stops must succeed"
  assert_contains "$(<"$home/data/officers/page-check/2026-11-01T14.md")" "stopped:" "the check with the finding back stops on its call budget"
  printf '%s\n' "$reg" > "$home/data/officers.md"
  jq -n '{value: {generated_at: "2026-11-01T14:00:00Z"}}' > "$pages/_api_business-health"
  later_day blockedreset 2026-11-01T16 >/dev/null || fail "a third check must succeed"
  assert_equals "0" "$(closes_of PC-98)" "a finding absent, back in a stopped check, then absent again has one absent check, not two"
  pass "fm-officer page-check: a finding present in a check whose filing stopped still resets its absent count"
}

test_a_failed_move_is_retried_without_a_second_comment() {
  local dir
  linear_world retryclose
  dir=$FAKE_LINEAR_DIR
  seed_own_item PC-95 stale-card "Captain's Log" "gone-card:a"
  touch "$dir/fail-update.PC-95"
  officer retryclose run page-check --date "$KEY" >/dev/null || fail "a run whose move fails must succeed"
  assert_equals "1" "$(count_lines '^issue comment PC-95 .*--verify' "$dir/log")" "the reason comment lands before the failed move"
  assert_equals "0" "$(closes_of PC-95)" "the move did not land"
  mv "$dir/fail-update.PC-95" "$dir/fail-update.off"
  later_day retryclose 2026-11-01T14 >/dev/null || fail "a later check must succeed"
  assert_equals "1" "$(closes_of PC-95)" "the next check retries the move"
  assert_equals "1" "$(count_lines '^issue comment PC-95 .*--verify' "$dir/log")" "and posts no second close comment"
  pass "fm-officer page-check: a close whose move failed is retried without a second comment"
}

# commit_world <name>: a world whose home carries a register covering every spec type, green and red, and a second
# local home (navigator, through data/secondmates.md) with a status log. Prints the home.
commit_world() {
  local name=$1 home nav t="$TMP_ROOT/$1" hook logs
  home=$(make_world "$name")
  nav="$t/navigator"
  mkdir -p "$nav/state" "$nav/data" "$t/proof"
  nav=$(cd "$nav" && pwd -P)
  printf -- '- navigator - nav (home: %s; scope: office; projects: none; added 2026-11-04)\n' "$nav" > "$home/data/secondmates.md"
  hook="$t/proof/landing-hook.sh"
  printf '#!/bin/sh\nexec gate-ledger.py "$@"\n' > "$hook"
  logs="$t/proof/logs"
  mkdir -p "$logs"
  printf '%s\n' '==> dotnet build ok' '==> dotnet build skipped (cached)' > "$logs/admission-one.log"
  printf '%s\n' '==> dotnet build ok' '==> dotnet build again' > "$logs/admission-two.log"
  printf '%s\n' '==> dotnet build skipped' > "$logs/admission-three.log"
  printf '[at=%d] gate-ledger recorded\n' "$((NOW - 3600))" > "$logs/ledger-fresh.log"
  printf '[at=%d] gate-ledger recorded\n' "$((NOW - 30 * 3600))" > "$logs/ledger-old.log"
  : > "$t/proof/receipt-fresh.json"
  : > "$t/proof/receipt-old.json"
  touch -d "@$((NOW - 2 * 3600))" "$t/proof/receipt-fresh.json"
  touch -d "@$((NOW - 40 * 3600))" "$t/proof/receipt-old.json"
  printf 'working [at=%d]: ledger attributed\n' "$((NOW - 7200))" > "$nav/state/task-n.status"
  row() {  # <id> <enforcement> <verify> [add args]
    local id=$1 enf=$2 ver=$3
    shift 3
    FM_HOME="$home" bash "$ROOT/bin/fm-commitment.sh" add --id "$id" --commitment "The $id commitment" \
      --lee-words 'Lee, main chat, 2026-11-25: "from now on"' --enforcement "$enf" --verify "$ver" "$@" >/dev/null \
      || fail "could not record row $id"
  }
  row g-file "file:$hook#contains=gate-ledger.py" "file:$t/proof/receipt-*.json;max-age=26h" --owner navigator
  row r-file-stale "file:$hook" "file:$t/proof/receipt-old.json;max-age=26h"
  row r-file-none "file:$hook" "file:$t/proof/no-such-*.json"
  row g-log "file:$hook" "log:$logs/ledger-*.log;regex=gate-ledger recorded;max-age=6h"
  row r-log-old "file:$hook" "log:$logs/ledger-old.log;regex=gate-ledger recorded;max-age=6h"
  row r-log-nomatch "file:$hook" "log:$logs/ledger-fresh.log;regex=attributed"
  row g-count "file:$hook" "log:$logs/admission-one.log;regex=^==> dotnet build(?!.*skipped);max-count=1"
  row r-count "file:$hook" "log:$logs/admission-*.log;regex=^==> dotnet build(?!.*skipped);max-count=1"
  row g-status "file:$hook" "status:navigator;regex=ledger attributed;max-age=12h"
  row r-status-old "file:$hook" "status:navigator;regex=ledger attributed;max-age=1h"
  row r-status-home "file:$hook" "status:nowhere;regex=x"
  row r-memory memory none --owner slarti
  row r-none-both none none --owner navigator
  printf '#!/bin/sh\nexec gate-ledger.py "$@"\n' > "$t/proof/removed-hook.sh"
  row r-hook-gone "file:$t/proof/removed-hook.sh#contains=gate-ledger.py" "file:$t/proof/receipt-fresh.json"
  # Move the hook away (CI runners have no trash tool) so its recorded path is gone.
  mv "$t/proof/removed-hook.sh" "$t/proof/removed-hook.sh.gone" || fail "could not move the fixture hook away"
  row retired-red none none
  FM_HOME="$home" bash "$ROOT/bin/fm-commitment.sh" retire --id retired-red --reason 'superseded' >/dev/null || fail "could not retire"
  # A hand-edited row whose enforcement spec is malformed.
  jq '.rows += [{id: "r-malformed", commitment: "bad", lee_words: "w", owner: "x", enforcement: "bogus", verify: "none", recorded_at: "2026-11-25T00:00:00Z", retired: null}]' \
    "$home/data/standing-commitments.json" > "$t/reg.tmp" && mv "$t/reg.tmp" "$home/data/standing-commitments.json"
  printf '%s\n' "$home"
}

commit_ids() {  # <json> <kind>
  jq -r --arg k "$2" '[.findings[] | select(.kind == $k) | .id | sub("^[^:]*:Standing commitments:"; "")] | sort | join(" ")' "$1"
}

test_every_spec_type_is_green_or_red_in_the_digest() {
  local home json md
  home=$(commit_world commits)
  officer commits run page-check --date "$KEY" >/dev/null || fail "run must succeed"
  json="$home/data/officers/page-check/$KEY.json"
  md=$(<"$home/data/officers/page-check/$KEY.md")
  assert_equals "$(basename "$home"):r-count $(basename "$home"):r-file-none $(basename "$home"):r-file-stale $(basename "$home"):r-hook-gone $(basename "$home"):r-log-nomatch $(basename "$home"):r-log-old $(basename "$home"):r-malformed $(basename "$home"):r-memory $(basename "$home"):r-none-both $(basename "$home"):r-status-home $(basename "$home"):r-status-old" \
    "$(commit_ids "$json" commitment-unproven)" "every red row is one commitment-unproven finding; green rows and the retired row raise none"
  assert_equals "high" "$(jq -r '[.findings[] | select(.kind == "commitment-unproven") | .severity] | unique | join(",")' "$json")" "commitment-unproven is high"
  assert_equals "owner home: enforce or retire the commitment" "$(jq -r '[.findings[] | select(.kind == "commitment-unproven") | .route] | unique | join(",")' "$json")" "the route names the owner home"
  assert_contains "$md" "## Standing commitments" "the digest has a Standing commitments section"
  assert_contains "$md" "15 row(s): 0 green, 4 amber, 11 red. 1 retired row(s) not checked." "the section counts every unretired row and the retired one; a file and an agent's own log are never green"
  assert_contains "$md" "AMBER $(basename "$home")/g-file" "a row whose file exists and whose proof passes is amber, not green"
  assert_contains "$md" "AMBER $(basename "$home")/g-status" "a status row with a fresh matching line is amber: an agent's own status is not an outcome check"
  assert_contains "$md" "enforcement: enforcement is a memory note only, which is not enforcement" "a memory row is red and says so"
  assert_contains "$md" "enforcement: no enforcement point is named; verification: no verification is named" "a none/none row names both parts"
  assert_contains "$md" "enforcement: enforcement file" "a vanished enforcement file is named as the failed part"
  assert_contains "$md" "enforcement spec is malformed" "a malformed stored spec is red, not a crash"
  assert_contains "$md" "admission-two.log has 2 line(s) matching" "a count breach names the file and its count"
  assert_not_contains "$md" "admission-one.log has" "a file within the count is not named as a breach"
  assert_contains "$md" "home nowhere is not read by this officer" "a status row naming an unread home is red"
  assert_contains "$md" "no file matches" "a file glob with no match is red"
  assert_contains "$md" "is 40.0h old; the limit is 26h" "a stale file is red with its age"
  assert_contains "$md" "newest match in" "a stamped log match is judged by its newest stamp"
  assert_not_contains "$md" "retired-red" "a retired row is skipped, in the digest and in the findings"
  assert_equals "15" "$(jq '.commitments | length' "$json")" "the json digest lists every unretired row"
  assert_equals "false" "$(jq '[.findings[].id] | any(contains("retired-red"))' "$json")" "a retired row raises no finding"
  assert_equals "" "$(jq -r '[.start_requests[] | select(.id | startswith("commitment-"))] | map(.id) | join(" ")' "$json")" "a commitment finding never starts work"
  pass "fm-officer page-check: every spec type is amber or red, memory and none are red, a retired row is skipped, and the digest lists the whole register"
}

test_green_needs_a_passing_outcome_check_or_a_tested_refusal() {
  local home json md fakebin id
  home=$(make_world ruleregs)
  fakebin="$TMP_ROOT/ruleregs/fakebin"
  cat > "$fakebin/gh-axi" <<SH
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$fakebin/gh.calls"
case "\$*" in
  *unread*) echo "HTTP 502: bad gateway" >&2; exit 1 ;;
  *fail*) echo 3 ;;
  *pass*) echo 0 ;;
  *) exit 1 ;;
esac
SH
  chmod +x "$fakebin/gh-axi"
  python3 -I - "$TMP_ROOT/ruleregs/rules.json" <<'PY'
import json, sys
def rule(n, **kw):
    r = {"id": "rule-%d" % n, "rule": n, "owner": "quartermaster", "commitment": "Rule %d" % n, "lee_words": "Lee, 2026-12-13: \"w\"",
         "source": "src", "enforcement": "none", "refusal": "none quoted", "checks": []}
    r.update(kw)
    return r
check = lambda cid: {"id": "c-" + cid, "kind": "gh", "repo": "o/r", "q": "is:pr " + cid, "max": 0}
enf = "repo:bin/fm-commitment.sh#contains=exec python3"
json.dump({"version": 1, "rules": [
    rule(1, enforcement=enf, refusal_test="tests/fm-officer-page-check.test.sh::test_green_needs_a_passing_outcome_check_or_a_tested_refusal"),
    rule(2, checks=[check("pass")]), rule(3, checks=[check("fail")]), rule(4, checks=[check("unread")]), rule(5)]}, open(sys.argv[1], "w"))
PY
  FM_HOME="$home" bash "$ROOT/bin/fm-commitment.sh" seed --file "$TMP_ROOT/ruleregs/rules.json" >/dev/null || fail "could not seed the rules"
  officer ruleregs run page-check --date "$KEY" >/dev/null || fail "run must succeed"
  json="$home/data/officers/page-check/$KEY.json"
  md=$(<"$home/data/officers/page-check/$KEY.md")
  id=$(basename "$home")
  assert_contains "$md" "5 row(s): 2 green, 1 amber, 2 red." "a tested refusal and a passing check are green, an unread check amber, a failing check and an unwatched rule red"
  assert_equals "$id:rule-3 $id:rule-5" "$(commit_ids "$json" commitment-unproven)" "only the red rules are filed; an amber rule files nothing"
  assert_contains "$md" "GREEN $id/rule-1" "a tested refusal is green"
  assert_contains "$md" "AMBER $id/rule-4" "an unread check is amber"
  assert_contains "$md" "unread: GitHub read failed (exit 1): HTTP 502" "the amber row says why its read failed"
  assert_contains "$md" "check c-fail fail: 3 (limit max 0) (query: gh-axi api GET /search/issues?q=repo:o/r is:pr fail; link: https://github.com/o/r/pulls?q=" \
    "a check's line carries its query, result and link"
  assert_equals "3" "$(jq -r '.commitments[] | select(.id == "rule-3") | .checks[0].result | split(" ")[0]' "$json")" "the json digest carries the check evidence"
  assert_equals "0" "$(grep -c -E 'POST|PUT|PATCH|DELETE' "$fakebin/gh.calls")" "the checks read GitHub only"
  pass "fm-officer page-check: a row is green only from a passing outcome check or a tested refusal; amber files nothing; checks quote their query, result and link"
}

test_an_unread_outcome_check_never_closes_its_filed_rule() {
  local home json fakebin
  linear_world rulesunread
  home=$LW_HOME
  fakebin="$TMP_ROOT/rulesunread/fakebin"
  cat > "$fakebin/gh-axi" <<SH
#!/usr/bin/env bash
case "\$*" in *steady*) echo 0; exit 0 ;; esac
case "\$(cat "$fakebin/gh.mode")" in
  unread) echo "HTTP 502: bad gateway" >&2; exit 1 ;;
  fail) echo 3 ;;
  pass) echo 0 ;;
esac
SH
  chmod +x "$fakebin/gh-axi"
  printf '%s\n' '{"version": 1, "rules": [{"id": "rule-3", "rule": 3, "owner": "quartermaster", "commitment": "Rule 3", "lee_words": "Lee, 2026-12-13: \"w\"", "source": "src", "enforcement": "none", "refusal": "none quoted", "checks": [{"id": "c-gh", "kind": "gh", "repo": "o/r", "q": "is:pr x", "max": 0}]}, {"id": "rule-2", "rule": 2, "owner": "quartermaster", "commitment": "Rule 2", "lee_words": "Lee, 2026-12-13: \"w\"", "source": "src", "enforcement": "none", "refusal": "none quoted", "checks": [{"id": "c-steady", "kind": "gh", "repo": "o/r", "q": "is:pr steady", "max": 0}]}]}' \
    > "$TMP_ROOT/rulesunread/rules.json"
  FM_HOME="$home" bash "$ROOT/bin/fm-commitment.sh" seed --file "$TMP_ROOT/rulesunread/rules.json" >/dev/null || fail "could not seed the rule"
  seed_own_item PC-63 commitment-unproven "Standing commitments" "home:rule-3" "Filed by the page-check officer from the 2026-11-07T10 page check." '{}' "owner quartermaster; check c-gh fail"
  seed_own_item PC-64 commitment-unproven "Standing commitments" "home:rule-2" "Filed by the page-check officer from the 2026-11-07T10 page check." '{}' "owner quartermaster; check c-steady fail"
  echo fail > "$fakebin/gh.mode"
  officer rulesunread run page-check --date "$KEY" >/dev/null || fail "run must succeed"
  json="$home/data/officers/page-check/$KEY.json"
  assert_equals "home:rule-3" "$(commit_ids "$json" commitment-unproven)" "a failing check makes the rule red, so its item stays open"
  echo unread > "$fakebin/gh.mode"
  later_day rulesunread 2026-11-01T14 >/dev/null || fail "a check with GitHub down must succeed"
  later_day rulesunread 2026-11-01T16 >/dev/null || fail "a second check with GitHub down must succeed"
  assert_equals "0" "$(closes_of PC-63)" "two checks that could not read the outcome check do not close the rule's item"
  assert_equals "1" "$(closes_of PC-64)" "another row whose check was read and passed still closes while rule-3 is unread"
  json="$home/data/officers/page-check/2026-11-01T16.json"
  assert_contains "$(jq -r '.coverage | join("\n")' "$json")" "commitment rule-3: check c-gh was unread" "the digest names the unread check as a gap"
  echo fail > "$fakebin/gh.mode"
  later_day rulesunread 2026-11-01T18 >/dev/null || fail "a check with GitHub back must succeed"
  assert_equals "0" "$(closes_of PC-63)" "the rule still failing keeps its item open"
  echo pass > "$fakebin/gh.mode"
  later_day rulesunread 2026-11-01T20 >/dev/null || fail "a passing check must succeed"
  later_day rulesunread 2026-11-01T22 >/dev/null || fail "a second passing check must succeed"
  assert_equals "1" "$(closes_of PC-63)" "two read checks that pass close the item"
  pass "fm-officer page-check: an unread outcome check is a coverage gap and holds only its own row's item from closing"
}

# weekly_world <name> <check query of rule-2: pass|fail|deny> [repo]: a home whose register holds three Lee rules (rule-1 and rule-3
# pass), a fake gh-axi that answers by query (deny fails the read with a token-like string on stderr), and a fixture rules file the
# weekly page reads in place of docs/officers/lee-rules.json.
# Every check searches [repo], o/r by default.
# WEEKLY_QS="pass,fail,fail" sets each rule's query in place of <check query of rule-2>; WEEKLY_FLAGS="2:may-retire,3:conflicts-with-written-rule"
# gives those rules a lee_review flag and a note.
weekly_world() {
  local name=$1 home fakebin
  home=$(make_world "$name")
  fakebin="$TMP_ROOT/$name/fakebin"
  cat > "$fakebin/gh-axi" <<SH
#!/usr/bin/env bash
case "\$*" in
  *deny*) echo "denied abcdefghij0123456789klmno" >&2; exit 1 ;;
  *fail*) echo 3 ;;
  *pass*) echo 0 ;;
  *) exit 1 ;;
esac
SH
  chmod +x "$fakebin/gh-axi"
  python3 -I - "$TMP_ROOT/$name/rules.json" "$2" "${3:-o/r}" <<'PY'
import json, os, sys
queries = (os.environ.get("WEEKLY_QS") or "pass,%s,pass" % sys.argv[2]).split(",")
flags = dict(f.split(":") for f in filter(None, os.environ.get("WEEKLY_FLAGS", "").split(",")))
def rule(n, q):
    r = {"id": "rule-%d" % n, "rule": n, "owner": "quartermaster", "commitment": "Rule %d" % n, "lee_words": "Lee, 2026-12-13: \"w\"",
         "source": "src", "enforcement": "none", "refusal": "none quoted",
         "checks": [{"id": "c-%d" % n, "kind": "gh", "repo": sys.argv[3], "q": "is:pr " + q, "max": 0}]}
    if str(n) in flags:
        r.update(lee_review=flags[str(n)], lee_review_note="note for rule %d" % n)
    return r
json.dump({"version": 1, "rules": [rule(n, queries[n - 1]) for n in (1, 2, 3)]}, open(sys.argv[1], "w"))
PY
  FM_HOME="$home" bash "$ROOT/bin/fm-commitment.sh" seed --file "$TMP_ROOT/$name/rules.json" >/dev/null || fail "could not seed the rules"
  printf '%s\n' "$home"
}

# weekly_run <name> <epoch> [extra args]: one page-check run at that time; the script is called directly so the fixture rules file can be named.
# It runs in <name>/home with a start-home office at <name>/office whose role is quartermaster, the owner of every fixture rule;
# WEEKLY_OFFICES=none leaves the office out, so the owner has no office here.
weekly_run() {
  local name=$1 home="$TMP_ROOT/$1/home" at=$2 offices=()
  shift 2
  [ "${WEEKLY_OFFICES:-}" = none ] || offices=(--start-home "$TMP_ROOT/$name/office=firstmate,skills=quartermaster=the fleet")
  FM_LEE_RULES_FILE="$TMP_ROOT/$name/rules.json" PATH="$TMP_ROOT/$name/fakebin:$PATH" python3 -I "$ROOT/bin/fm-officer-page-check.py" run --key "$(date -u -d "@$at" +%Y-%m-%dT%H)" \
    --out "$home/data/officers/page-check" --now "$at" --app https://app.test --rules "$home/data/captain-shared.md" --home "$home" \
    --lee-rules "$TMP_ROOT/$name/rules.json" --fm-home "$home" ${offices[@]+"${offices[@]}"} "$@"
}

# rule_starts <digest json>: the rule ids of the weekly report's start requests; start_ids <digest json>: their request ids;
# rule_cards <digest json>: the keys of its asks for Lee.
rule_starts() { jq -r '[.start_requests[] | select(.kind == "page-check-rule-red") | .id] | sort | join(" ")' "$1"; }
start_ids() { jq -r '[.start_requests[] | select(.kind == "page-check-rule-red") | .execute.request_id] | sort | join(" ")' "$1"; }
rule_cards() { jq -r '[.asks_for_lee[].key | select(startswith("rule-report-") or startswith("override-report-"))] | sort | join(" ")' "$1"; }

# weekly_json <name> <epoch>: the digest json of the run at that time.
weekly_json() {
  printf '%s/%s/home/data/officers/page-check/%s.json\n' "$TMP_ROOT" "$1" "$(date -u -d "@$2" +%Y-%m-%dT%H)"
}

MONDAY=1797206700       # 2026-12-14T00:05:00Z, the first run of 2026-W51
NEXT_MONDAY=1797811500  # 2026-12-21T00:05:00Z, the first run of 2026-W52

# override_log <home> <epoch>...: one override line per epoch, in the spawn guard's format.
override_log() {
  local home=$1 at
  shift
  for at in "$@"; do
    printf '%s\tt-%s\tLee direct ask\twv-ready\n' "$(date -u -d "@$at" +%Y-%m-%dT%H:%M:%SZ)" "$at" >> "$home/data/top-stream-overrides.log"
  done
}

test_the_weekly_page_posts_once_per_iso_week_across_restarts() {
  local home out md first
  home=$(weekly_world weeklyonce fail)
  out="$home/data/officers/page-check"
  weekly_run weeklyonce "$MONDAY" > "$TMP_ROOT/weeklyonce/run1" || fail "the Monday run must succeed"
  md=$(<"$out/weekly-2026-W51.md")
  assert_contains "$md" "GREEN rule 1 (rule-1, owner quartermaster): Rule 1. Evidence: check c-1 pass: 0 (limit max 0) (query: gh-axi api GET /search/issues?q=repo:o/r is:pr pass; link: https://github.com/o/r/pulls?q=" \
    "a rule's line has its colour, then the check's query, result and link"
  assert_contains "$md" "RED rule 2 (rule-2, owner quartermaster)" "a failing check is red on the page"
  assert_equals "3" "$(grep -c -E '^- (GREEN|AMBER|RED|UNRATED) rule' <<<"$md")" "one line per rule of the rules file"
  assert_contains "$(<"$TMP_ROOT/weeklyonce/run1")" "DIGEST 2026-12-14T00 " "the run prints its digest"
  assert_equals "2026-W51" "$(jq -r .week "$out/weekly.json")" "the marker names the posted week"
  assert_equals "true" "$(jq .weekly.posted "$(weekly_json weeklyonce "$MONDAY")")" "the digest says the page was posted"
  assert_contains "$(<"$out/2026-12-14T00.md")" "- Weekly rule report: weekly-2026-W51.md (cards: none; started: rule-2 -> $TMP_ROOT/weeklyonce/office)" \
    "the digest main is pointed at names the page, its cards and the work it started"
  # A restart is a fresh process reading only the lane directory: later runs of the same ISO week post nothing, raise no card and
  # start nothing new: the week's one request is sent again under the same id, so an office reading only the newest digest finds it.
  first=$(start_ids "$(weekly_json weeklyonce "$MONDAY")")
  weekly_run weeklyonce $((MONDAY + 7200)) >/dev/null || fail "the second run must succeed"
  weekly_run weeklyonce $((MONDAY + 5 * 86400)) >/dev/null || fail "the Saturday run must succeed"
  assert_equals "false" "$(jq .weekly.posted "$(weekly_json weeklyonce $((MONDAY + 5 * 86400)))")" "a later run of the same week does not post again"
  assert_not_contains "$(<"$out/$(date -u -d "@$((MONDAY + 5 * 86400))" +%Y-%m-%dT%H).md")" "Weekly rule report" "and its digest names no page"
  assert_equals "" "$(rule_cards "$(weekly_json weeklyonce $((MONDAY + 7200)))")" "and raises no card for the rule"
  assert_equals "$first" "$(start_ids "$(weekly_json weeklyonce $((MONDAY + 5 * 86400)))")" "and starts nothing new: the same request id, not a second one"
  assert_equals "rule-2" "$(rule_starts "$(weekly_json weeklyonce $((MONDAY + 7200)))")" "the second run still carries the one request"
  assert_equals "1" "$(find "$out" -name 'weekly-*.md' | wc -l | tr -d ' ')" "one page exists for the week"
  weekly_run weeklyonce "$NEXT_MONDAY" >/dev/null || fail "the next Monday run must succeed"
  [ -f "$out/weekly-2026-W52.md" ] || fail "the next ISO week posts its own page"
  assert_equals "" "$(rule_starts "$(weekly_json weeklyonce "$NEXT_MONDAY")")" "a rule that was already red last week is not started again"
  assert_equals "" "$(rule_cards "$(weekly_json weeklyonce "$NEXT_MONDAY")")" "or carded"
  pass "fm-officer page-check: the weekly page renders one line per rule and posts once per ISO week across restarts"
}

test_a_rules_file_edited_after_seeding_is_judged_without_a_hand_run_seed() {
  local home reg rules before out md
  home=$(weekly_world weeklyrefresh fail)
  reg="$home/data/standing-commitments.json"
  rules="$TMP_ROOT/weeklyrefresh/rules.json"
  # Edit rule-2's check in the tracked file (fail -> pass) after the register was seeded; nothing runs `seed` again.
  jq '.rules[1].checks[0].q = "is:pr pass"' "$rules" > "$rules.new" && mv "$rules.new" "$rules"
  before=$(cat "$reg")
  weekly_run weeklyrefresh "$MONDAY" >/dev/null || fail "the run must succeed"
  out="$home/data/officers/page-check"
  md=$(<"$out/weekly-2026-W51.md")
  assert_contains "$md" "GREEN rule 2 (rule-2, owner quartermaster)" "the edited rules file is what the page judges, with no hand-run seed"
  assert_equals "" "$(rule_starts "$(weekly_json weeklyrefresh "$MONDAY")")" "so the stale red row starts no work"
  assert_equals "$before" "$(cat "$reg")" "and the officer never writes the register"
  # A malformed rules file leaves the rows as recorded and says so; it is never read as an empty rule set.
  printf 'not json' > "$rules"
  weekly_run weeklyrefresh $((MONDAY + 7200)) >/dev/null || fail "a run with a bad rules file must succeed"
  assert_contains "$(<"$(weekly_json weeklyrefresh $((MONDAY + 7200)))")" "judged as recorded in the register" "a bad rules file is a coverage note"
  pass "fm-officer page-check: a rules file edited after seeding is judged without a hand-run seed, the register stays untouched, and a bad file leaves the rows as recorded"
}

test_the_weekly_page_keeps_a_long_repository_link_whole_and_redacts_a_credential() {
  local md
  # Real register repositories, such as lstutzman/PropertyCompass2, are long and carry a digit, which the generic token scrub
  # redacts. The page builds the query and link from the rules file's repo and query, as GitHub's search URL for the repository's
  # pull requests (https://github.com/<repo>/pulls?q=<percent-encoded query>), and scrubs the free-text query before it is encoded.
  weekly_world weeklylink "deny ghp_abcdefghijklmnop0123" lstutzman/PropertyCompass2 >/dev/null
  weekly_run weeklylink "$MONDAY" >/dev/null || fail "the Monday run must succeed"
  md=$(<"$TMP_ROOT/weeklylink/home/data/officers/page-check/weekly-2026-W51.md")
  assert_contains "$md" "GREEN rule 1 (rule-1, owner quartermaster): Rule 1. Evidence: check c-1 pass: 0 (limit max 0) (query: gh-axi api GET /search/issues?q=repo:lstutzman/PropertyCompass2 is:pr pass; link: https://github.com/lstutzman/PropertyCompass2/pulls?q=is%3Apr%20pass)" \
    "a long, digit-bearing repository keeps its query and link whole"
  assert_contains "$md" "(query: gh-axi api GET /search/issues?q=repo:lstutzman/PropertyCompass2 is:pr deny <token>; link: https://github.com/lstutzman/PropertyCompass2/pulls?q=is%3Apr%20deny%20%3Ctoken%3E)" \
    "a credential in the rules file's query is still redacted from the query and the link"
  assert_contains "$md" "AMBER rule 2" "a failed read is unread, so its rule is amber"
  [[ "$md" != *ghp_* ]] || fail "no credential reaches the weekly page"
  [[ "$md" != *abcdefghij0123456789klmno* ]] || fail "a token-like string in the check's output is still scrubbed from its result"
  pass "fm-officer page-check: the weekly page keeps a long repository link whole and still redacts a credential"
}

test_a_run_that_stops_before_the_marker_posts_the_week_again_under_the_same_keys() {
  local home out first
  home=$(WEEKLY_FLAGS=3:may-retire WEEKLY_QS=pass,fail,fail weekly_world weeklycrash fail)
  out="$home/data/officers/page-check"
  weekly_run weeklycrash "$MONDAY" >/dev/null || fail "the Monday run must succeed"
  first=$(start_ids "$(weekly_json weeklycrash "$MONDAY")")
  [ -n "$first" ] || fail "the Monday run starts the unflagged red rule"
  # A stop between the page and the marker leaves the page and the asks without weekly.json.
  rm -f "$out/weekly.json"
  weekly_run weeklycrash $((MONDAY + 3600)) >/dev/null || fail "the rerun must succeed"
  assert_equals "true" "$(jq .weekly.posted "$(weekly_json weeklycrash $((MONDAY + 3600)))")" "the rerun posts the week again"
  assert_equals "$first" "$(start_ids "$(weekly_json weeklycrash $((MONDAY + 3600)))")" "with the same request id as the first run, which the inbox replays"
  assert_equals "rule-report-2026-W51" "$(rule_cards "$(weekly_json weeklycrash $((MONDAY + 3600)))")" "and under the same card key"
  assert_equals "2026-W51" "$(jq -r .week "$out/weekly.json")" "and writes the marker"
  pass "fm-officer page-check: a run that stops before the weekly marker posts the week again under the same request ids and card keys"
}

test_a_newly_red_rule_is_started_and_three_overrides_raise_one_keyed_card() {
  local home out json
  home=$(weekly_world weeklycards fail)
  out="$home/data/officers/page-check"
  override_log "$home" $((MONDAY - 86400)) $((MONDAY - 2 * 86400)) $((MONDAY - 3 * 86400)) $((MONDAY - 8 * 86400))
  weekly_run weeklycards "$MONDAY" >/dev/null || fail "the Monday run must succeed"
  json=$(weekly_json weeklycards "$MONDAY")
  assert_equals "override-report-home-2026-W51" "$(rule_cards "$json")" "the three overrides in the week (the fourth is older) are one keyed card and the red rule is none"
  assert_equals "rule-2" "$(rule_starts "$json")" "the red rule is a start request instead"
  assert_contains "$(jq -r '.asks_for_lee[] | select(.key | startswith("override-")) | .line' "$json")" "Options: (a)" "the override card states its options"
  assert_contains "$(jq -r '.asks_for_lee[] | select(.key | startswith("override-")) | .line' "$json")" "Recommend (a)" "and a recommendation"
  assert_contains "$(jq -r '.asks_for_lee[] | select(.key | startswith("override-")) | .line' "$json")" "3 times in the last 7 days" "the override card names the count"
  assert_contains "$(<"$out/weekly-2026-W51.md")" "- home: 3" "the page lists the week's override count"
  # The next week the rule is still red and the count is below the limit: nothing new.
  weekly_run weeklycards "$NEXT_MONDAY" >/dev/null || fail "the next Monday run must succeed"
  assert_equals "[]" "$(jq -c '.asks_for_lee' "$(weekly_json weeklycards "$NEXT_MONDAY")")" "a rule that stays red and a quiet week raise no new card"
  assert_equals "" "$(rule_starts "$(weekly_json weeklycards "$NEXT_MONDAY")")" "and start nothing"
  pass "fm-officer page-check: a newly red rule is started and an override count of 3 raises one keyed card with options and a recommendation"
}

test_a_newly_red_rule_with_no_flag_is_work_for_its_owner_home_and_no_ask_for_lee() {
  local home out json md ex
  home=$(weekly_world weeklystart fail)
  out="$home/data/officers/page-check"
  weekly_run weeklystart "$MONDAY" >/dev/null || fail "the Monday run must succeed"
  json=$(weekly_json weeklystart "$MONDAY")
  md=$(<"$out/weekly-2026-W51.md")
  assert_equals "rule-2" "$(rule_starts "$json")" "the one red rule is one start request"
  assert_equals "[]" "$(jq -c '.asks_for_lee' "$json")" "and no ask for Lee, neither a rule card nor an enforce-or-retire question"
  ex=$(jq -c '.start_requests[] | select(.kind == "page-check-rule-red") | .execute' "$json")
  assert_equals "$TMP_ROOT/weeklystart/office" "$(jq -r .env.FM_HOME <<<"$ex")" "it is addressed to the start-home office whose role is the rule's owner"
  assert_equals "$TMP_ROOT/weeklystart/office" "$(jq -r '.start_requests[] | select(.kind == "page-check-rule-red") | .owner_home' "$json")" "and its owner_home says so"
  [[ "$(jq -r .request_id <<<"$ex")" =~ ^page-check-[0-9a-f]{16}$ ]] || fail "the request id is page-check- and 16 hex digits, the form an office's lane check delivers"
  assert_equals "7" "$(jq '.argv | length' <<<"$ex")" "it is the seven-word fm-inbox.sh note call an office runs"
  assert_equals "note --request-id $(jq -r .request_id <<<"$ex") --json --" "$(jq -r '.argv[1:6] | join(" ")' <<<"$ex")" "with the request id and the json flag"
  assert_contains "$(jq -r '.argv[6]' <<<"$ex")" "owner home, quartermaster. Start it under the progress rules" "the note says whose work it is and under which rules"
  assert_contains "$(jq -r '.argv[6]' <<<"$ex")" "not a quotation from Lee" "and never quotes Lee"
  assert_not_contains "$(jq -r '.argv[6]' <<<"$ex")" "retire" "and offers no retire choice"
  assert_equals "1" "$(jq '[.start_requests[] | select(.rank != null)] | length' "$json")" "it is ranked like any start request"
  assert_contains "$md" "## Work started" "the page lists started work"
  assert_contains "$md" "- rule 2 (rule-2): request $(jq -r .request_id <<<"$ex") to $TMP_ROOT/weeklystart/office" "with the request id and the home"
  assert_not_contains "$md" "enforce or retire" "and offers no enforce-or-retire choice"
  assert_not_contains "$(<"$out/2026-12-14T00.start-requests.sh")" "page-check-" "an office's request is not in this home's own handoff, its lane check delivers it"
  # An owner with no office here stays with this home, and the request says so.
  weekly_world weeklypassed fail >/dev/null
  WEEKLY_OFFICES=none weekly_run weeklypassed "$MONDAY" >/dev/null || fail "the run without an office must succeed"
  json=$(weekly_json weeklypassed "$MONDAY")
  assert_equals "$TMP_ROOT/weeklypassed/home" "$(jq -r '.start_requests[] | select(.kind == "page-check-rule-red") | .execute.env.FM_HOME' "$json")" \
    "a rule whose owner has no start-home office is addressed to this home"
  assert_contains "$(jq -r '.start_requests[] | select(.kind == "page-check-rule-red") | .unrouted' "$json")" "owner home quartermaster is not this home or a start-home office" "with the reason named"
  assert_contains "$(<"$TMP_ROOT/weeklypassed/home/data/officers/page-check/2026-12-14T00.start-requests.sh")" "FM_HOME=$TMP_ROOT/weeklypassed/home" "and in this home's own handoff"
  # With no --fm-home nothing starts, and the next week's page starts the rule, because the marker did not record it as red.
  weekly_world weeklynohome fail >/dev/null
  PATH="$TMP_ROOT/weeklynohome/fakebin:$PATH" python3 -I "$ROOT/bin/fm-officer-page-check.py" run --key 2026-12-14T00 \
    --out "$TMP_ROOT/weeklynohome/home/data/officers/page-check" --now "$MONDAY" --app https://app.test --rules "$TMP_ROOT/weeklynohome/home/data/captain-shared.md" \
    --home "$TMP_ROOT/weeklynohome/home" --lee-rules "$TMP_ROOT/weeklynohome/rules.json" >/dev/null || fail "a run without --fm-home must succeed"
  json=$(weekly_json weeklynohome "$MONDAY")
  assert_equals "" "$(rule_starts "$json")" "without --fm-home nothing starts"
  assert_contains "$(jq -r '.coverage | join("\n")' "$json")" "no --fm-home, so no rule was started: rule 2" "and a coverage note names the rule"
  assert_contains "$(<"$TMP_ROOT/weeklynohome/home/data/officers/page-check/weekly-2026-W51.md")" "rule 2 (rule-2): not started, no --fm-home" "and the page says so"
  assert_equals "null" "$(jq '.colours["rule-2"]' "$TMP_ROOT/weeklynohome/home/data/officers/page-check/weekly.json")" "the marker does not record the unstarted rule as red"
  weekly_run weeklynohome "$NEXT_MONDAY" >/dev/null || fail "the next Monday run with --fm-home must succeed"
  assert_equals "rule-2" "$(rule_starts "$(weekly_json weeklynohome "$NEXT_MONDAY")")" "so the next week's page starts it"
  pass "fm-officer page-check: a newly red rule with no flag is a start request to its owner home, never an ask for Lee"
}

test_two_flagged_red_rules_are_one_batched_card_and_an_unflagged_one_still_starts() {
  local home out json line
  home=$(WEEKLY_QS=fail,fail,fail WEEKLY_FLAGS=2:may-retire,3:conflicts-with-written-rule weekly_world weeklyflag pass)
  out="$home/data/officers/page-check"
  weekly_run weeklyflag "$MONDAY" >/dev/null || fail "the Monday run must succeed"
  json=$(weekly_json weeklyflag "$MONDAY")
  assert_equals "rule-report-2026-W51" "$(rule_cards "$json")" "two flagged red rules are exactly one keyed card"
  assert_equals "1" "$(jq '[.asks_for_lee[] | select(.key | startswith("rule-report-"))] | length' "$json")" "one card, not one per rule"
  line=$(jq -r '.asks_for_lee[] | select(.key == "rule-report-2026-W51") | .line' "$json")
  assert_contains "$line" "needs-decision [key=rule-report-2026-W51]: 1. Rule 2 (Rule 2) turned red this week" "the first numbered question names the first flagged rule"
  assert_contains "$line" " 2. Rule 3 (Rule 3) turned red this week" "the second is numbered 2"
  assert_contains "$line" "Its register row says it may be retired: note for rule 2" "the card gives the register's own note for a may-retire row"
  assert_contains "$line" "Its register row says it conflicts with a written rule: note for rule 3" "and for a conflict row"
  assert_equals "2" "$(grep -o "Options: (a)" <<<"$line" | wc -l | tr -d ' ')" "each question states its options"
  assert_equals "2" "$(grep -o "Recommend (a)" <<<"$line" | wc -l | tr -d ' ')" "and a recommendation"
  assert_contains "$line" "Reply yes to accept the recommendation on every numbered question" "worded so that yes accepts the recommendations"
  assert_equals "rule-1" "$(rule_starts "$json")" "the flagged rules start nothing, and the unflagged red rule still does"
  assert_contains "$(<"$out/weekly-2026-W51.md")" "- rule-report-2026-W51" "the page lists the card"
  # A rerun of the same week asks nothing new and starts nothing new.
  weekly_run weeklyflag $((MONDAY + 7200)) >/dev/null || fail "the rerun must succeed"
  assert_equals "" "$(rule_cards "$(weekly_json weeklyflag $((MONDAY + 7200)))")" "a rerun in the same week asks nothing new"
  assert_equals "$(start_ids "$json")" "$(start_ids "$(weekly_json weeklyflag $((MONDAY + 7200)))")" "and starts nothing new (the same request id)"
  weekly_run weeklyflag "$NEXT_MONDAY" >/dev/null || fail "the next Monday run must succeed"
  assert_equals "" "$(rule_cards "$(weekly_json weeklyflag "$NEXT_MONDAY")")$(rule_starts "$(weekly_json weeklyflag "$NEXT_MONDAY")")" "rules still red the next week raise and start nothing"
  # One flagged rule alone is one card too, and a flag the register does not carry is never inferred from the row's words.
  home=$(WEEKLY_QS=pass,fail,pass WEEKLY_FLAGS=2:may-retire weekly_world weeklyflag1 pass)
  weekly_run weeklyflag1 "$MONDAY" >/dev/null || fail "the one-flag run must succeed"
  assert_equals "rule-report-2026-W51" "$(rule_cards "$(weekly_json weeklyflag1 "$MONDAY")")" "one flagged rule is one card"
  assert_equals "" "$(rule_starts "$(weekly_json weeklyflag1 "$MONDAY")")" "and starts nothing"
  home=$(WEEKLY_QS=pass,fail,pass weekly_world weeklyfree pass)
  jq '(.rows[] | select(.id == "rule-2") | .commitment) = "Rule 2 may be retired and conflicts with a written rule"' "$home/data/standing-commitments.json" > "$TMP_ROOT/weeklyfree/register.edit"
  cp "$TMP_ROOT/weeklyfree/register.edit" "$home/data/standing-commitments.json"
  weekly_run weeklyfree "$MONDAY" >/dev/null || fail "the free-text run must succeed"
  assert_equals "" "$(rule_cards "$(weekly_json weeklyfree "$MONDAY")")" "a rule whose words say it may be retired but whose row carries no flag raises no card"
  pass "fm-officer page-check: two flagged red rules are one batched numbered card, an unflagged red rule still starts, a rerun asks and starts nothing new"
}

test_the_register_refuses_a_bad_review_flag_and_the_page_never_reads_one_it_does_not_know() {
  local home out rules="$TMP_ROOT/weeklybadflag-rules.json" json
  home=$(WEEKLY_QS=pass,fail,pass weekly_world weeklybadflag pass)
  out="$home/data/officers/page-check"
  jq '.rules[1].lee_review = "retire-me"' "$TMP_ROOT/weeklybadflag/rules.json" > "$rules"
  FM_HOME="$home" bash "$ROOT/bin/fm-commitment.sh" seed --file "$rules" >/dev/null 2>"$TMP_ROOT/weeklybadflag/seed.err" && fail "a lee_review outside the two kinds must be refused"
  assert_contains "$(<"$TMP_ROOT/weeklybadflag/seed.err")" "lee_review must be one of may-retire, conflicts-with-written-rule" "the seed names the two kinds"
  jq 'del(.rules[1].lee_review_note) | .rules[1].lee_review = "may-retire"' "$TMP_ROOT/weeklybadflag/rules.json" > "$rules"
  FM_HOME="$home" bash "$ROOT/bin/fm-commitment.sh" seed --file "$rules" >/dev/null 2>"$TMP_ROOT/weeklybadflag/seed.err" && fail "a flag with no note must be refused"
  assert_contains "$(<"$TMP_ROOT/weeklybadflag/seed.err")" "needs a lee_review_note" "the seed asks for the note"
  # A hand-edited register row the tracked rules file does not carry, with an unknown value, is a coverage note and not put to Lee.
  # A hand-edited row of a rule the file does carry is refreshed from the file, so the officer never judges the edit.
  jq '(.rows[] | select(.id == "rule-2")) += {lee_review: "retire-me", lee_review_note: "x"} | .rows += [(.rows[] | select(.id == "rule-2") | .id = "rule-9")]' "$home/data/standing-commitments.json" > "$TMP_ROOT/weeklybadflag/register.edit"
  cp "$TMP_ROOT/weeklybadflag/register.edit" "$home/data/standing-commitments.json"
  weekly_run weeklybadflag "$MONDAY" >/dev/null || fail "the run must succeed"
  json=$(weekly_json weeklybadflag "$MONDAY")
  assert_contains "$(jq -r '.coverage | join("\n")' "$json")" "commitment rule-9: lee_review is not one of may-retire, conflicts-with-written-rule" "an unknown flag is a coverage note"
  assert_not_contains "$(jq -r '.coverage | join("\n")' "$json")" "commitment rule-2: lee_review" "and a rule the tracked file carries is refreshed from it first"
  assert_equals "rule-2" "$(rule_starts "$json")" "and the rule starts as an unflagged one"
  assert_equals "" "$(rule_cards "$json")" "and raises no card"
  pass "fm-officer page-check: the register refuses a bad review flag and the page names an unknown one instead of reading it"
}

test_an_unreadable_weekly_marker_posts_the_week_again_under_the_same_request_ids() {
  local home out first
  home=$(weekly_world weeklymarker fail)
  out="$home/data/officers/page-check"
  weekly_run weeklymarker "$MONDAY" >/dev/null || fail "the Monday run must succeed"
  first=$(start_ids "$(weekly_json weeklymarker "$MONDAY")")
  cp "$out/weekly.json" "$TMP_ROOT/weeklymarker/marker.good"
  # Stale input first: an unreadable marker, then one whose start requests have the wrong shape.
  printf '{not json' > "$out/weekly.json"
  weekly_run weeklymarker $((MONDAY + 3600)) >/dev/null || fail "an unreadable marker must not fail the run"
  assert_contains "$(jq -r '.coverage | join("\n")' "$(weekly_json weeklymarker $((MONDAY + 3600)))")" "the weekly marker was unreadable" "the digest names the unreadable marker"
  assert_equals "$first" "$(start_ids "$(weekly_json weeklymarker $((MONDAY + 3600)))")" "the week's request is made again under the same id, never a second one"
  jq '.starts = [{"id": "rule-2", "execute": {"request_id": "not-a-request"}}]' "$TMP_ROOT/weeklymarker/marker.good" > "$out/weekly.json"
  weekly_run weeklymarker $((MONDAY + 7200)) >/dev/null || fail "a marker with a bad request must not fail the run"
  assert_contains "$(jq -r '.coverage | join("\n")' "$(weekly_json weeklymarker $((MONDAY + 7200)))")" "start requests had an unexpected shape" "the digest names the bad request"
  assert_equals "$first" "$(start_ids "$(weekly_json weeklymarker $((MONDAY + 7200)))")" "and it is replaced by the rebuilt request with the same id, not trusted or dropped"
  # Valid input: the rewritten marker is trusted, and nothing new is asked or started.
  weekly_run weeklymarker $((MONDAY + 10800)) >/dev/null || fail "the run with a good marker must succeed"
  assert_equals "false" "$(jq .weekly.posted "$(weekly_json weeklymarker $((MONDAY + 10800)))")" "the recovered marker stops a third post"
  assert_equals "$first" "$(start_ids "$(weekly_json weeklymarker $((MONDAY + 10800)))")" "and still carries the same request"
  assert_equals "" "$(rule_cards "$(weekly_json weeklymarker $((MONDAY + 10800)))")" "and asks nothing"
  pass "fm-officer page-check: an unreadable weekly marker is never read as an empty week: the page and its requests come again under the same ids"
}

test_a_green_week_raises_no_card() {
  local home out json
  home=$(weekly_world weeklygreen pass)
  out="$home/data/officers/page-check"
  override_log "$home" $((MONDAY - 86400)) $((MONDAY - 2 * 86400))
  weekly_run weeklygreen "$MONDAY" >/dev/null || fail "the Monday run must succeed"
  json=$(weekly_json weeklygreen "$MONDAY")
  assert_equals "true" "$(jq .weekly.posted "$json")" "the page is posted"
  assert_equals "[]" "$(jq -c '.asks_for_lee' "$json")" "all green and two overrides (not more than two) raise no card"
  assert_contains "$(<"$out/weekly-2026-W51.md")" "- home: 2" "the two overrides are still listed"
  pass "fm-officer page-check: a green week with two overrides raises no card"
}

test_an_unread_register_or_log_is_not_read_as_an_empty_week() {
  local home out json
  home=$(weekly_world weeklyunread fail)
  out="$home/data/officers/page-check"
  cp "$home/data/standing-commitments.json" "$TMP_ROOT/weeklyunread/register.good"
  printf '{not json' > "$home/data/standing-commitments.json"
  weekly_run weeklyunread "$MONDAY" >/dev/null || fail "an unreadable register must not fail the run"
  json=$(weekly_json weeklyunread "$MONDAY")
  [ ! -e "$out/weekly-2026-W51.md" ] || fail "no page is posted from an unread register"
  [ ! -e "$out/weekly.json" ] || fail "no marker is written while the page is not posted"
  assert_contains "$(jq -r '.coverage | join("\n")' "$json")" "the weekly report was not posted" "the digest names the gap"
  assert_equals "" "$(rule_starts "$json")$(rule_cards "$json")" "an unread register is not read as no red rule: nothing is started or asked, and no marker records the week"
  cp "$TMP_ROOT/weeklyunread/register.good" "$home/data/standing-commitments.json"
  mkdir "$home/data/top-stream-overrides.log"
  weekly_run weeklyunread $((MONDAY + 7200)) >/dev/null || fail "the recovery run must succeed"
  json=$(weekly_json weeklyunread $((MONDAY + 7200)))
  [ -f "$out/weekly-2026-W51.md" ] || fail "the next run, with the register readable, posts the week"
  assert_contains "$(jq -r '.coverage | join("\n")' "$json")" "home home: top-stream-overrides.log was unreadable" "an unreadable override log is a coverage note"
  assert_equals "rule-2" "$(rule_starts "$json")" "the red rule is started once, and the unread register started nothing before it"
  assert_equals "[]" "$(jq -c '.asks_for_lee' "$json")" "no card is raised for it, and no override card comes from an unread log"
  assert_not_contains "$(<"$out/weekly-2026-W51.md")" "- home:" "an unread log is left off the page, not listed as zero"
  pass "fm-officer page-check: an unread register posts nothing and recovers next run; an unread override log is a gap, not zero"
}

# status_line <home> <task> <at> <text>
status_line() {
  printf 'working [at=%d]: %s\n' "$3" "$4" >> "$1/state/$2.status"
}

test_unrecorded_commitments_match_tightly() {
  local home json md recent=$((NOW - 3600)) old=$((NOW - 60 * 3600)) ids
  home=$(make_world unrecorded)
  FM_HOME="$home" bash "$ROOT/bin/fm-commitment.sh" add --id known-row --commitment c --lee-words w --enforcement none --verify none >/dev/null \
    || fail "could not record the known row"
  # Positives: each is its own task, so its finding id names it.
  status_line "$home" pos-from "$recent" 'From now on every landing runs gate-ledger.py on a red pile'
  status_line "$home" pos-clause "$recent" 'Every time a pile goes red, landing runs attribute-failure.py'
  status_line "$home" pos-modal "$recent" 'we will run the ledger every time a gate fails'
  status_line "$home" pos-standing "$recent" 'recorded a new standing rule: gate first'
  printf 'working [at=%d] [commitment=no-such-row]: from now on the mark names nothing\n' "$recent" > "$home/state/pos-badmark.status"
  # Negatives.
  status_line "$home" neg-outstanding "$recent" 'outstanding items remain: 3 standing by for review'
  status_line "$home" neg-label "$recent" 'filed under the Linear Standing label, nothing else'
  status_line "$home" neg-quoted "$recent" 'Lee said "from now on turn it on" and I read it; no change made'
  status_line "$home" neg-title "$recent" 'matched standing-rule routine-cleanup on the card'
  status_line "$home" neg-result "$recent" 'the test fails every time on the old branch'
  status_line "$home" neg-existing "$recent" 'the standing rule settles it, so no card was raised'
  status_line "$home" neg-old "$old" 'from now on this is old news'
  printf 'working [at=%d] [commitment=known-row]: from now on landing runs the ledger\n' "$recent" > "$home/state/neg-marked.status"
  officer unrecorded run page-check --date "$KEY" >/dev/null || fail "run must succeed"
  json="$home/data/officers/page-check/$KEY.json"
  ids=$(jq -r '[.findings[] | select(.kind == "commitment-unrecorded") | .id | split(":")[3]] | sort | join(" ")' "$json")
  assert_equals "pos-badmark pos-clause pos-from pos-modal pos-standing" "$ids" \
    "only first-person or clause-opening commitments, unquoted, from the last 48 hours and with no recorded mark are flagged"
  assert_equals "medium" "$(jq -r '[.findings[] | select(.kind == "commitment-unrecorded") | .severity] | unique | join(",")' "$json")" "commitment-unrecorded is medium"
  assert_equals "false" "$(jq '[.findings[] | select(.kind == "commitment-unrecorded") | .evidence] | any(contains("gate-ledger") or contains("attribute-failure"))' "$json")" \
    "the finding never carries the status line's own words"
  assert_equals "owner home: enforce or retire the commitment" "$(jq -r '[.findings[] | select(.kind == "commitment-unrecorded") | .route] | unique | join(",")' "$json")" "the route is the owner's"
  md=$(<"$home/data/officers/page-check/$KEY.md")
  assert_contains "$md" "1 row(s): 0 green, 0 amber, 1 red." "the section counts the one unretired row, which has no proof"
  pass "fm-officer page-check: an unrecorded commitment is matched tightly (outstanding, the Linear label, quotes, a rule id and results are not)"
}

test_a_parent_channel_line_is_counted_once_and_listed_terms_are_not_commitments() {
  local home json t="$TMP_ROOT/parentcopy" m recent=$((NOW - 3600)) ids
  home=$(make_world parentcopy)
  m="$t/homes/mate"
  mkdir -p "$m/state" "$m/data"
  m=$(cd "$m" && pwd -P)
  printf -- '- mate - m (home: %s; scope: office; projects: none; added 2026-11-04)\n' "$m" > "$home/data/secondmates.md"
  # One promise written in the mate's own home and copied into the main home's state/mate.status: counted once, in the mate's home.
  status_line "$m" parent-replies "$recent" 'from now on landing runs the ledger'
  status_line "$home" mate "$recent" 'from now on landing runs the ledger'
  # A parent copy whose own-home line differs, or is missing, still counts.
  status_line "$home" mate "$((recent + 1))" 'from now on only the parent wrote this'
  # Descriptive lines that only name the trigger phrases.
  status_line "$home" neg-list "$recent" "the check flags a line that says from now on, every time or standing about the home's own behaviour"
  status_line "$home" neg-single "$recent" "the check looks for 'from now on' in status lines"
  # Plain commitments still count.
  status_line "$home" pos-applied "$recent" 'applied from now on'
  status_line "$home" pos-own "$recent" "from now on every line this home writes to main carries [at=$recent]"
  status_line "$home" pos-apostrophe "$recent" "I'll run it every time; the home's rule is from now on"
  officer parentcopy run page-check --date "$KEY" >/dev/null || fail "run must succeed"
  json="$home/data/officers/page-check/$KEY.json"
  ids=$(jq -r '[.findings[] | select(.kind == "commitment-unrecorded") | (.id | split(":")[3])] | sort | join(" ")' "$json")
  assert_equals "mate parent-replies pos-apostrophe pos-applied pos-own" "$ids" \
    "the parent copy of a mate's line is dropped (the mate's own copy and the parent-only line count), listed and single-quoted terms are not commitments, plain ones are"
  pass "fm-officer page-check: a parent-channel copy is counted once and listed or quoted trigger terms are not commitments"
}

test_homes_with_one_basename_are_each_read() {
  local home json t="$TMP_ROOT/samename" a b
  home=$(make_world samename)
  a="$t/zcopy/mate"
  b="$t/acopy/mate"
  mkdir -p "$a/state" "$a/data" "$b/state" "$b/data"
  a=$(cd "$a" && pwd -P)
  b=$(cd "$b" && pwd -P)
  printf -- '- mate-a - a (home: %s; scope: office; projects: none; added 2026-11-04)\n- mate-b - b (home: %s; scope: office; projects: none; added 2026-11-04)\n' "$a" "$b" > "$home/data/secondmates.md"
  FM_HOME="$a" bash "$ROOT/bin/fm-commitment.sh" add --id row-a --commitment c --lee-words w --enforcement memory --verify none >/dev/null || fail "could not record row-a"
  FM_HOME="$b" bash "$ROOT/bin/fm-commitment.sh" add --id row-b --commitment c --lee-words w --enforcement memory --verify none >/dev/null || fail "could not record row-b"
  status_line "$a" task-a "$((NOW - 3600))" 'from now on landing runs the ledger'
  status_line "$b" task-b "$((NOW - 3600))" 'from now on landing runs the ledger'
  status_line "$a" proof-a "$((NOW - 3600))" 'ledger-proof-only-in-first-passed'
  status_line "$b" proof-b "$((NOW - 3600))" 'ledger-proof-only-in-later-passed'
  FM_HOME="$b" bash "$ROOT/bin/fm-commitment.sh" add --id row-first --commitment c --lee-words w --enforcement memory \
    --verify 'status:mate;regex=ledger-proof-only-in-first-passed' >/dev/null || fail "could not record row-first"
  FM_HOME="$b" bash "$ROOT/bin/fm-commitment.sh" add --id row-later --commitment c --lee-words w --enforcement memory \
    --verify 'status:mate;regex=ledger-proof-only-in-later-passed' >/dev/null || fail "could not record row-later"
  officer samename run page-check --date "$KEY" >/dev/null || fail "run must succeed"
  json="$home/data/officers/page-check/$KEY.json"
  assert_equals "4" "$(jq '.commitments | length' "$json")" "both same-named homes' register rows are read"
  assert_not_contains "$(jq -r '.commitments[] | select(.id == "row-first") | .reasons | join("; ")' "$json")" "verification:" \
    "status:<basename> reads the first home passed with that basename"
  assert_contains "$(jq -r '.commitments[] | select(.id == "row-later") | .reasons | join("; ")' "$json")" "no line in home mate status logs matches" \
    "status:<basename> never reads a later home with that basename"
  assert_equals "mate:row-a" "$(jq -r '[.findings[] | select(.kind == "commitment-unproven") | .id | select(endswith(":row-a"))] | .[0] | split(":")[2:] | join(":")' "$json")" \
    "the first home keeps its basename as its id"
  assert_equals "task-a task-b" "$(jq -r '[.findings[] | select(.kind == "commitment-unrecorded") | .id | split(":")[3]] | sort | join(" ")' "$json")" \
    "both same-named homes' unrecorded status lines are found"
  assert_equals "4" "$(jq '[.findings[] | select(.kind == "commitment-unproven") | .id] | unique | length' "$json")" "each row is its own finding"
  pass "fm-officer page-check: two homes with one basename are each read"
}

test_remote_form_homes_are_read_in_place_or_named_as_a_gap() {
  local home json t="$TMP_ROOT/remotehomes" here md
  home=$(make_world remotehomes)
  here="$t/here/slarti"
  mkdir -p "$here/state" "$here/data"
  here=$(cd "$here" && pwd -P)
  printf -- '- slarti - s (host: thishost; root: %s; home: %s; scope: office; projects: none; added 2026-11-04)\n- dt - d (host: otherhost; root: /nowhere/dt; home: /nowhere/dt; scope: office; projects: none; added 2026-11-04)\n' \
    "$here" "$here" > "$home/data/secondmates.md"
  FM_HOME="$here" bash "$ROOT/bin/fm-commitment.sh" add --id row-slarti --commitment c --lee-words w --enforcement memory --verify none >/dev/null || fail "could not record row-slarti"
  status_line "$here" task-s "$((NOW - 3600))" 'from now on landing runs the ledger'
  officer remotehomes run page-check --date "$KEY" >/dev/null || fail "run must succeed with a remote-form home"
  json="$home/data/officers/page-check/$KEY.json"
  md="$home/data/officers/page-check/$KEY.md"
  assert_equals "row-slarti" "$(jq -r '.commitments | map(.id) | join(" ")' "$json")" "a remote-form home that exists here is read in place"
  assert_equals "task-s" "$(jq -r '[.findings[] | select(.kind == "commitment-unrecorded") | .id | split(":")[3]] | join(" ")' "$json")" "its unrecorded status line is found"
  assert_contains "$(jq -r '.coverage | join("\n")' "$json")" "home otherhost:/nowhere/dt is on another host, so its standing commitments were not read" \
    "a remote-form home that does not exist here is a named gap"
  assert_contains "$(<"$md")" "otherhost:/nowhere/dt" "the digest names the gap"
  pass "fm-officer page-check: a remote-form home is read when it is on this machine and named as a gap when it is not"
}

test_an_unreadable_register_is_a_coverage_note_not_a_close() {  # also: no register at all is an empty section
  local home json
  home=$(make_world badreg)
  officer badreg run page-check --date "$KEY" >/dev/null || fail "run must succeed with no register"
  assert_contains "$(<"$home/data/officers/page-check/$KEY.md")" "No standing commitment is recorded in any home read." "no register still gets its section"
  printf 'not json' > "$home/data/standing-commitments.json"
  officer badreg run page-check --date "$KEY" >/dev/null || fail "an unreadable register must not fail the run"
  json="$home/data/officers/page-check/$KEY.json"
  assert_contains "$(jq -r '.coverage | join("\n")' "$json")" "standing-commitments.json is unreadable" "the digest names the unreadable register"
  assert_equals "" "$(commit_ids "$json" commitment-unproven)" "an unreadable register raises no unproven finding"
  printf 'working [at=%d] [commitment=lost-row]: from now on landing runs the ledger\n' "$((NOW - 3600))" > "$home/state/marked.status"
  printf 'working [at=%d]: from now on landing runs the ledger\n' "$((NOW - 3600))" > "$home/state/unmarked.status"
  officer badreg run page-check --date "$KEY" >/dev/null || fail "an unreadable register must not fail the run"
  assert_equals "unmarked" "$(jq -r '[.findings[] | select(.kind == "commitment-unrecorded") | .id | split(":")[3]] | join(" ")' "$json")" \
    "a marked line is not called unrecorded while a register is unreadable; an unmarked one still is"
  pass "fm-officer page-check: an unreadable register is a coverage note"
}

test_commitment_findings_are_filed_and_never_started() {
  local dir home json issue
  linear_world commitfile
  dir=$FAKE_LINEAR_DIR
  home=$LW_HOME
  FM_HOME="$home" bash "$ROOT/bin/fm-commitment.sh" add --id c1 --commitment c --lee-words w --enforcement memory --verify none >/dev/null \
    || fail "could not record the row"
  officer commitfile run page-check --date "$KEY" >/dev/null || fail "run must succeed"
  json="$home/data/officers/page-check/$KEY.json"
  issue=$(jq -r '[.findings[] | select(.kind == "commitment-unproven")][0].linear.issue' "$json")
  assert_contains "$issue" "PC-" "a red commitment is filed in Linear through the shared path"
  assert_equals "0" "$(jq '[.start_requests[] | select((.id // "") | startswith("commitment-"))] | length' "$json")" "and no start request is made for it"
  assert_equals "0" "$(jq '.asks_for_lee | length' "$json")" "and nothing is held for Lee"
  assert_not_contains "$(cat "$dir/bodies")" "The c1 commitment" "the item names the row by id and never carries its text"
  pass "fm-officer page-check: a red commitment is filed in Linear and never started"
}

test_a_commitment_item_closes_once_its_row_is_retired_but_not_while_unread() {
  local home
  linear_world commitclose
  home=$LW_HOME
  seed_own_item PC-61 commitment-unproven "Standing commitments" "home:gone-row" "Filed by the page-check officer from the 2026-11-07T10 page check." '{}' "owner home; enforcement: no enforcement point is named"
  seed_own_item PC-62 commitment-unproven "Standing commitments" "home:also-gone" "Filed by the page-check officer from the 2026-11-07T10 page check." '{}' "owner home; enforcement: no enforcement point is named"
  printf 'not json' > "$home/data/standing-commitments.json"
  officer commitclose run page-check --date "$KEY" >/dev/null || fail "run must succeed"
  later_day commitclose 2026-11-01T14 >/dev/null || fail "a later check must succeed"
  assert_equals "0" "$(closes_of PC-61)" "two checks that could not read the register do not close a commitment item"
  rm -f "$home/data/standing-commitments.json"
  later_day commitclose 2026-11-01T16 >/dev/null || fail "a readable check must succeed"
  assert_equals "0" "$(closes_of PC-61)" "the first check that read the register is only one check"
  later_day commitclose 2026-11-01T18 >/dev/null || fail "a second readable check must succeed"
  assert_equals "1" "$(closes_of PC-61)" "an item whose row is gone from two readable checks closes"
  assert_contains "$(grep '^issue comment PC-61 .*--dry-run' "$FAKE_LINEAR_DIR/log" | head -1)" "not recurred in two checks" "with the usual reason comment"
  pass "fm-officer page-check: a commitment item closes after two readable checks without its finding, never on an unread register"
}

test_daily_linear_sample_reports_only_incomplete_new_items() {
  local home json
  home=$(make_world linearsample)
  cat > "$TMP_ROOT/linearsample/fakebin/linear-issues.json" <<'JSON'
[
  {"identifier":"FLEET-1","createdAt":"2026-10-31T12:00:00Z","priority":0,"description":"Location unknown: no stack trace","estimate":null,"team":{"key":"FLEET","issueEstimationType":"notUsed"}},
  {"identifier":"PC-2","createdAt":"2026-10-31T12:00:00Z","priority":2,"description":"Location: ","estimate":null,"team":{"key":"PC","issueEstimationType":"fibonacci"}},
  {"identifier":"PC-3","createdAt":"2026-10-31T12:00:00Z","priority":3,"description":"Code location: bin/example.py:42","estimate":0,"team":{"key":"PC","issueEstimationType":"fibonacci"}},
  {"identifier":"PC-6","createdAt":"2026-10-31T12:00:00Z","priority":3,"description":"Review finding.\n\n* **File:** `scripts/ci/classify-diff.test.sh`\n* **Lines:** 12-20","estimate":0,"team":{"key":"PC","issueEstimationType":"fibonacci"}},
  {"identifier":"PC-7","createdAt":"2026-10-31T12:00:00Z","priority":3,"description":"Review finding.\n\n* **File:** \n* **Lines:** 12-20","estimate":0,"team":{"key":"PC","issueEstimationType":"fibonacci"}},
  {"identifier":"PC-8","createdAt":"2026-10-31T12:00:00Z","priority":3,"description":"Review finding with no location line.","estimate":0,"team":{"key":"PC","issueEstimationType":"fibonacci"}},
  {"identifier":"PC-9","createdAt":"2026-10-31T12:00:00Z","priority":3,"description":"Sweep finding.\n\nFiles to read first:\n\n* `src/PropertyCompass.Core/Constants/FeatureFlagKeys.cs`\n* `docs/features-inventory.md`","estimate":0,"team":{"key":"PC","issueEstimationType":"fibonacci"}},
  {"identifier":"PC-10","createdAt":"2026-10-31T12:00:00Z","priority":3,"description":"Sweep finding.\n\nFiles to read first:\n\nThen the rest.","estimate":0,"team":{"key":"PC","issueEstimationType":"fibonacci"}},
  {"identifier":"PC-11","createdAt":"2026-10-31T12:00:00Z","priority":3,"description":"Sweep finding.\n\nFiles to read first:\n\n* the flag constants and the inventory","estimate":0,"team":{"key":"PC","issueEstimationType":"fibonacci"}},
  {"identifier":"PC-12","createdAt":"2026-10-31T12:00:00Z","priority":3,"description":"Sweep finding.\n\nFiles to read first:\n\n* the flag constants\n\n* `src/FeatureFlagKeys.cs:42`, then its callers","estimate":0,"team":{"key":"PC","issueEstimationType":"fibonacci"}},
  {"identifier":"PC-13","createdAt":"2026-10-31T12:00:00Z","priority":3,"description":"Sweep finding.\n\nFiles to read first:\n\n* the flag constants, e.g. the .NET 8.0 settings\n* see example.com\n\nThen the rest.\n\n* `src/Later.cs`","estimate":0,"team":{"key":"PC","issueEstimationType":"fibonacci"}},
  {"identifier":"PC-14","createdAt":"2026-10-31T12:00:00Z","priority":3,"description":"Sweep finding.\n\nFiles to read first:\n\n* `README.md`","estimate":0,"team":{"key":"PC","issueEstimationType":"fibonacci"}},
  {"identifier":"PC-4","createdAt":"2026-10-29T12:00:00Z","priority":0,"description":"","estimate":null,"team":{"key":"PC","issueEstimationType":"fibonacci"}},
  {"identifier":"OTHER-5","createdAt":"2026-10-31T12:00:00Z","priority":0,"description":"","estimate":null,"team":{"key":"OTHER","issueEstimationType":"fibonacci"}}
]
JSON
  officer linearsample run page-check --date "$KEY" >/dev/null || fail "run must succeed"
  json="$home/data/officers/page-check/$KEY.json"
  assert_equals 'linear-new-item-incomplete:Linear:FLEET-1 linear-new-item-incomplete:Linear:PC-10 linear-new-item-incomplete:Linear:PC-11 linear-new-item-incomplete:Linear:PC-13 linear-new-item-incomplete:Linear:PC-2 linear-new-item-incomplete:Linear:PC-7 linear-new-item-incomplete:Linear:PC-8' "$(ids "$json" linear-new-item-incomplete)" "only incomplete recent FLEET and PC items are reported"
  assert_equals 'Missing priority
Missing code location
Missing code location
Missing code location
Missing code location, estimate
Missing code location
Missing code location' "$(jq -r '.findings[] | select(.kind == "linear-new-item-incomplete") | .evidence' "$json")" "name the missing fields and honor disabled estimates"
  assert_equals 1 "$(jq '.linear_calls' "$json")" "charge one read to the existing budget"
  officer linearsample run page-check --date 2026-10-31T16 >/dev/null || fail "later slot must run"
  assert_equals 1 "$(wc -l < "$TMP_ROOT/linearsample/fakebin/linear-reads" | tr -d ' ')" "only one sample each day"
  pass "fm-officer page-check: the daily Linear sample reports incomplete items with one read"
}

test_daily_linear_sample_reports_only_incomplete_new_items

test_registry_needs_an_https_app
test_a_repo_keyed_standing_rule_fires_on_the_pr_repository
test_findings_of_every_kind
test_a_new_hold_on_the_same_task_is_not_shown_after_done
test_live_decisions_are_not_stale
test_a_card_snoozed_to_a_future_date_is_not_resolved_stale
test_bosun_rules_and_unexpected_shapes
test_unchanged_pages_stay_quiet_until_the_reminder
test_unreachable_app_is_a_finding_not_a_failed_run
test_scheduled_slot_and_read_only_boundary
test_findings_are_filed_in_linear_under_the_contract
test_page_defects_start_and_settled_cards_do_not
test_no_writes_a_missing_label_and_the_cap
test_a_closed_item_is_never_reopened
test_a_settled_production_card_shown_again_starts_its_page_fix
test_a_fix_in_a_reserved_class_is_held_for_lee
test_the_nightly_job_finding_names_per_failure_items_and_files_no_umbrella
test_a_post_pile_run_failed_by_a_test_is_reported_for_slarti_and_not_filed
test_a_post_pile_job_that_broke_is_still_filed_and_started
test_a_running_post_pile_job_is_judged_by_its_last_finished_run
test_a_missed_post_pile_run_after_a_red_run_is_still_filed_and_started
test_a_healthy_post_pile_job_with_a_red_summary_raises_no_finding
test_another_failing_job_with_a_red_looking_summary_is_unchanged
test_the_nightly_job_finding_with_no_open_item_is_reported_and_files_nothing
test_an_unreadable_item_list_is_not_read_as_no_open_item
test_a_page_defect_pattern_is_remembered_once
test_the_officer_closes_its_own_items_when_the_finding_is_over
test_the_officer_leaves_items_it_may_not_close
test_closing_needs_writes_linear_and_budget
test_a_check_that_could_not_see_the_finding_does_not_count
test_a_failed_move_is_retried_without_a_second_comment
test_an_unread_rules_file_or_card_record_does_not_count
test_a_recurrence_in_a_blocked_check_resets_the_count
test_a_log_without_cards_does_not_count
test_every_spec_type_is_green_or_red_in_the_digest
test_green_needs_a_passing_outcome_check_or_a_tested_refusal
test_an_unread_outcome_check_never_closes_its_filed_rule
test_unrecorded_commitments_match_tightly
test_a_parent_channel_line_is_counted_once_and_listed_terms_are_not_commitments
test_homes_with_one_basename_are_each_read
test_remote_form_homes_are_read_in_place_or_named_as_a_gap
test_an_unreadable_register_is_a_coverage_note_not_a_close
test_commitment_findings_are_filed_and_never_started
test_a_commitment_item_closes_once_its_row_is_retired_but_not_while_unread
test_the_weekly_page_posts_once_per_iso_week_across_restarts
test_a_rules_file_edited_after_seeding_is_judged_without_a_hand_run_seed
test_the_weekly_page_keeps_a_long_repository_link_whole_and_redacts_a_credential
test_a_run_that_stops_before_the_marker_posts_the_week_again_under_the_same_keys
test_a_newly_red_rule_is_started_and_three_overrides_raise_one_keyed_card
test_a_newly_red_rule_with_no_flag_is_work_for_its_owner_home_and_no_ask_for_lee
test_two_flagged_red_rules_are_one_batched_card_and_an_unflagged_one_still_starts
test_the_register_refuses_a_bad_review_flag_and_the_page_never_reads_one_it_does_not_know
test_an_unreadable_weekly_marker_posts_the_week_again_under_the_same_request_ids
test_a_green_week_raises_no_card
test_an_unread_register_or_log_is_not_read_as_an_empty_week
