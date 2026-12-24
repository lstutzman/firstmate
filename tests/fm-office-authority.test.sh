#!/usr/bin/env bash
# Behavior tests for bin/fm-office-authority-lib.sh: whether a home is an
# office, and the authority record an office may act on. bin/fm-spawn.sh and
# bin/fm-pr-merge.sh enforce what these functions return; their own suites
# cover that enforcement.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-office-authority)
LIB="$ROOT/bin/fm-office-authority-lib.sh"

# shellcheck disable=SC2054 # Commas are inside record values, not separators.
GOOD=(id=quartermaster dispatch=firstmate,skills merge=firstmate merge-via=skills=slarti
  auto-merge-classes=none wip=2
  admission-sha256=firstmate:0000000000000000000000000000000000000000000000000000000000000000)

# resolve <home>: prints "<rc> <office-id> <error>" from fm_office_resolve.
resolve() {
  bash -c '. "$1"; rc=0; fm_office_resolve "$2" "$2/data" "$2/config" || rc=$?; printf "%s|%s|%s\n" "$rc" "$FM_OFFICE_ID" "$FM_OFFICE_ERROR"' _ "$LIB" "$1"
}

expect_not_office() {  # <home> <label>
  assert_equals "0||" "$(resolve "$1")" "$2: a home that is not an office"
}

expect_refused() {  # <home> <label> <error-fragment>
  local out
  out=$(resolve "$1")
  case "$out" in 1\|\|*) ;; *) fail "$2: expected a refusal, got '$out'" ;; esac
  assert_contains "$out" "$3" "$2: refusal reason"
  assert_contains "$out" "bin/fm-office.sh ensure" "$2: refusal names the repair"
}

test_homes_that_are_not_offices() {
  local h="$TMP_ROOT/main"
  mkdir -p "$h/data" "$h/config"
  expect_not_office "$h" "main home"
  h="$TMP_ROOT/plain-mate"
  mkdir -p "$h/data" "$h/config"
  printf 'slarti\n' > "$h/.fm-secondmate-home"
  printf '# Charter\n\nIdle by default.\n' > "$h/data/charter.md"
  expect_not_office "$h" "plain second mate"
  printf '%s\n' fm-office-authority-v1 "${GOOD[@]}" > "$h/config/office-authority"
  expect_not_office "$h" "plain second mate with a stray authority record"
  pass "a main home and a plain second mate are not offices, even with a stray record"
}

test_inconsistent_signals_refuse() {
  local h
  h="$TMP_ROOT/no-sm"
  fm_write_office_home "$h" quartermaster
  mv "$h/.fm-secondmate-home" "$h/.gone"
  expect_refused "$h" "marker without .fm-secondmate-home" "not a seeded second mate"
  h="$TMP_ROOT/no-heading"
  fm_write_office_home "$h" quartermaster
  printf '# Charter\n' > "$h/data/charter.md"
  expect_refused "$h" "marker without heading" "lacks the"
  h="$TMP_ROOT/no-marker"
  fm_write_office_home "$h" quartermaster
  mv "$h/.fm-office" "$h/.gone"
  expect_refused "$h" "heading without marker" "no .fm-office marker"
  h="$TMP_ROOT/id-mismatch"
  fm_write_office_home "$h" quartermaster
  printf 'navigator\n' > "$h/.fm-office"
  expect_refused "$h" "id mismatch" "names office 'navigator'"
  h="$TMP_ROOT/symlink-marker"
  fm_write_office_home "$h" quartermaster
  mv "$h/.fm-office" "$h/office-id"
  ln -s office-id "$h/.fm-office"
  expect_refused "$h" "symlinked marker" "not a readable regular file"
  pass "every inconsistent combination of office signals refuses"
}

test_unpublished_or_unproven_record_refuses() {
  local h
  h="$TMP_ROOT/unpublished"
  fm_write_office_home "$h" quartermaster
  expect_refused "$h" "no record" "no published authority record"
  printf '%s\n' fm-office-authority-v1 "${GOOD[@]}" > "$h/config/office-authority"
  expect_refused "$h" "record without receipt" "no published authority record"
  h="$TMP_ROOT/stale"
  fm_write_office_home "$h" quartermaster "${GOOD[@]}"
  sed -i.bak 's/^wip=2$/wip=9/' "$h/config/office-authority"
  expect_refused "$h" "edited after publish" "diverges from the receipt"
  h="$TMP_ROOT/absent"
  fm_write_office_home "$h" quartermaster "${GOOD[@]}"
  mv "$h/config/office-authority" "$h/config/.gone"
  (. "$ROOT/bin/fm-config-inherit-lib.sh"; fm_inherit_receipt_commit "$h/config/.fm-inherit-office-authority.generation" "$h/config/office-authority")
  expect_refused "$h" "published absence" "published no authority"
  pass "a missing, unproven, or absent authority record refuses"
}

test_valid_record_loads() {
  local h="$TMP_ROOT/valid" out
  fm_write_office_home "$h" quartermaster "${GOOD[@]}"
  assert_equals "0|quartermaster|" "$(resolve "$h")" "valid record"
  out=$(bash -c '. "$1"; fm_office_resolve "$2" "$2/data" "$2/config"; printf "%s;%s;%s;%s;%s\n" "$FM_OFFICE_DISPATCH" "$FM_OFFICE_MERGE" "$FM_OFFICE_MERGE_VIA" "$FM_OFFICE_WIP" "$FM_OFFICE_AUTO_MERGE_CLASSES"' _ "$LIB" "$h")
  assert_equals "firstmate,skills;firstmate;skills=slarti;2;" "$out" "loaded authority"
  pass "a published, proven record loads the office's authority"
}

test_two_digit_wip_loads() {
  local h n out
  for n in 9 10 20 99; do
    h="$TMP_ROOT/wip-$n"
    fm_write_office_home "$h" quartermaster "${GOOD[@]/wip=2/wip=$n}"
    assert_equals "0|quartermaster|" "$(resolve "$h")" "wip=$n loads"
    out=$(bash -c '. "$1"; fm_office_resolve "$2" "$2/data" "$2/config"; printf "%s\n" "$FM_OFFICE_WIP"' _ "$LIB" "$h")
    assert_equals "$n" "$out" "wip=$n is what the office enforces"
  done
  pass "a two-digit wip loads and is the number the office enforces"
}

test_malformed_record_refuses() {
  local name line h
  while IFS='|' read -r name line; do
    h="$TMP_ROOT/bad-$name"
    local -a rec=()
    local kv
    for kv in "${GOOD[@]}"; do
      [ "${kv%%=*}" = "${line%%=*}" ] || rec+=("$kv")
    done
    [ "$line" = "-" ] || rec+=("$line")
    fm_write_office_home "$h" quartermaster "${rec[@]}"
    case "$(resolve "$h")" in 1\|\|*) ;; *) fail "malformed record $name was accepted" ;; esac
  done <<'EOF'
auto-class|auto-merge-classes=authority
other-id|id=navigator
wip-zero|wip=0
wip-hundred|wip=100
wip-leading-zero|wip=02
wip-sign|wip=-2
merge-outside|merge=nuggets
via-overlap|merge-via=firstmate=slarti
no-sha|admission-sha256=
sha-other|admission-sha256=skills:0000000000000000000000000000000000000000000000000000000000000000
no-dispatch|dispatch=
unknown|colour=blue
EOF
  h="$TMP_ROOT/bad-missing-key"
  fm_write_office_home "$h" quartermaster "${GOOD[@]:0:5}"
  expect_refused "$h" "missing key" "has no wip= line"
  pass "a malformed record refuses, including any auto-merge class"
}

test_admission_digest() {
  local c="$TMP_ROOT/digest" a b
  mkdir -p "$c/admission"
  digest() { bash -c '. "$1"; fm_office_admission_digest "$2" "$3"' _ "$LIB" "$c" "$1"; }
  digest fm >/dev/null && fail "a missing admission config produced a digest"
  printf 'command=x\nclasses=authority\n' > "$c/admission/fm"
  a=$(digest fm)
  [[ "$a" =~ ^[0-9a-f]{64}$ ]] || fail "digest is not a sha256: $a"
  assert_equals "$a" "$(digest fm)" "digest is stable"
  printf 'bin/** authority\n' > "$c/admission/fm.rules"
  b=$(digest fm)
  assert_not_equals "$a" "$b" "adding the rules file changes the digest"
  printf 'AGENTS.md authority\n' > "$c/admission/fm.rules"
  assert_not_equals "$b" "$(digest fm)" "editing the rules file changes the digest"
  pass "the admission digest covers the config and its rules file"
}

test_admission_digest_follows_rules_argument() {
  local c="$TMP_ROOT/digest-rules" a b
  mkdir -p "$c/admission" "$c/elsewhere"
  digest() { bash -c '. "$1"; fm_office_admission_digest "$2" "$3"' _ "$LIB" "$c" "$1"; }
  printf 'bin/** authority\n' > "$c/elsewhere/fleet.rules"
  printf 'command=/x/fm-reserved-classify.sh --rules %s\nclasses=authority\n' "$c/elsewhere/fleet.rules" > "$c/admission/fleet-app"
  a=$(digest fleet-app) || fail "a config naming an absolute --rules file produced no digest"
  printf 'AGENTS.md authority\n' > "$c/elsewhere/fleet.rules"
  b=$(digest fleet-app)
  assert_not_equals "$a" "$b" "editing the --rules file outside the conventional name changes the digest"
  printf 'unrelated authority\n' > "$c/admission/fleet-app.rules"
  assert_equals "$b" "$(digest fleet-app)" "with --rules, the conventional rules file is not what is pinned"
  printf 'command=/x/fm-reserved-classify.sh --rules elsewhere/fleet.rules\nclasses=authority\n' > "$c/admission/rel"
  digest rel >/dev/null && fail "a relative --rules path produced a digest"
  printf 'command=/x/fm-reserved-classify.sh --rules %s\nclasses=authority\n' "$c/elsewhere/missing.rules" > "$c/admission/gone"
  digest gone >/dev/null && fail "a missing --rules file produced a digest"
  printf 'command=/x/fm-reserved-classify.sh --rules\nclasses=authority\n' > "$c/admission/bare"
  digest bare >/dev/null && fail "a --rules with no path produced a digest"
  pass "the admission digest pins the --rules file the classifier reads and refuses a relative or missing one"
}

test_admission_digest_matches_a_byte_identical_office_copy() {
  local main="$TMP_ROOT/digest-main" office="$TMP_ROOT/digest-office"
  mkdir -p "$main/admission" "$office/admission"
  printf 'bin/** authority\n' > "$main/admission/firstmate.rules"
  printf 'command=/x/fm-reserved-classify.sh --rules %s\nclasses=authority\n' "$main/admission/firstmate.rules" > "$main/admission/firstmate"
  cp "$main/admission/firstmate" "$main/admission/firstmate.rules" "$office/admission/"
  digest() { bash -c '. "$1"; fm_office_admission_digest "$2" firstmate' _ "$LIB" "$1"; }
  assert_equals "$(digest "$main")" "$(digest "$office")" "a byte-identical office copy whose --rules names the main home's admission dir"
  pass "the admission digest of a byte-identical office copy matches the master's"
}

test_live_tasks() {
  local s="$TMP_ROOT/live-state" out
  mkdir -p "$s"
  fm_write_meta "$s/a.meta" kind=ship
  fm_write_meta "$s/b.meta" kind=scout
  fm_write_meta "$s/c.meta" kind=secondmate
  fm_write_meta "$s/self.meta" kind=ship
  out=$(bash -c '. "$1"; fm_office_live_tasks "$2" self; printf "%s %s\n" "$FM_OFFICE_LIVE" "$FM_OFFICE_LIVE_IDS"' _ "$LIB" "$s")
  assert_equals "2 a, b" "$out" "live task count"
  pass "live tasks count every ship and scout but this one and any second mate"
}

# parked_world <dir>: a state dir with one live worker and parked ready branches
# p1 and p2 (ready_branch= and no pr=, a stamped done line, no steer).
parked_world() {
  local s=$1 id
  mkdir -p "$s"
  fm_write_meta "$s/live.meta" kind=ship
  printf 'working [at=1000]: building\n' > "$s/live.status"
  for id in p1 p2; do
    fm_write_meta "$s/$id.meta" kind=ship ready_branch="fm/$id"
    printf 'done [at=1000]: ready branch pushed\n' > "$s/$id.status"
  done
}

# live_counts <state-dir>: "<live> <live-ids> | <parked> <parked-ids> | <landing>".
live_counts() {
  bash -c '. "$1"; fm_office_live_tasks "$2" self; printf "%s %s | %s %s | %s\n" "$FM_OFFICE_LIVE" "$FM_OFFICE_LIVE_IDS" "$FM_OFFICE_PARKED" "$FM_OFFICE_PARKED_IDS" "$FM_OFFICE_LANDING"' _ "$LIB" "$1"
}

test_parked_ready_branches_hold_no_place() {
  local s="$TMP_ROOT/parked-state"
  parked_world "$s"
  assert_equals "1 live | 2 p1, p2 | 0" "$(live_counts "$s")" "parked ready branches"
  pass "an office with wip=2, one live worker and two parked ready branches counts one live task"
}

test_parked_ready_branch_steered_back_counts() {
  local s="$TMP_ROOT/parked-steer-state"
  parked_world "$s"
  mkdir -p "$s/p1.inbox"
  printf 'restack\n' > "$s/p1.inbox/0001.msg"
  assert_equals "2 live, p1 | 1 p2 | 0" "$(live_counts "$s")" "an unhandled steer"
  mkdir -p "$s/p1.inbox/handled"
  mv "$s/p1.inbox/0001.msg" "$s/p1.inbox/handled/"
  printf 'schema\nat=2999-01-01T00:00:00Z\nrestack\n' > "$s/p1.inbox/handled/0001.msg"
  assert_equals "2 live, p1 | 1 p2 | 0" "$(live_counts "$s")" "a handled steer after the done line"
  rm "$s/p1.inbox/handled/0001.msg"
  printf 'working [at=1100]: fixing\n' >> "$s/p2.status"
  assert_equals "2 live, p2 | 1 p1 | 0" "$(live_counts "$s")" "a later working event"
  pass "a parked ready branch steered back into work counts"
}

# fm_office_inbox_quiet_since and fm_office_inbox_steer_settled, for a done line at epoch 1000.
AUTO_STEER="Your declared job wait is over: /tmp/run.log now ends with '== done'. Read the log and carry on."
inbox_verdicts() {  # <handled-at-epoch> <body> -> "<quiet rc> <settled rc>"
  local s="$TMP_ROOT/inbox-verdict" q=0 t=0
  rm -rf "$s"; mkdir -p "$s/w.inbox/handled"
  printf 'schema=fm-task-inbox.v1\nat=%s\nbody-terminator=1\n--\n%s\n' "$(date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ)" "$2" > "$s/w.inbox/handled/0001.msg"
  bash -c '. "$3"; . "$1"; fm_office_inbox_quiet_since "$2" w 1000' _ "$LIB" "$s" "$ROOT/bin/fm-classify-lib.sh" || q=$?
  bash -c '. "$3"; . "$1"; fm_office_inbox_steer_settled "$2" w 1000 0' _ "$LIB" "$s" "$ROOT/bin/fm-classify-lib.sh" || t=$?
  printf '%s %s\n' "$q" "$t"
}

test_automatic_job_wait_notice_is_not_a_steer_after_done() {
  assert_equals "0 0" "$(inbox_verdicts 1000 "$AUTO_STEER")" "automatic notice in the done second"
  assert_equals "0 0" "$(inbox_verdicts 1004 "$AUTO_STEER")" "automatic notice seconds after done"
  assert_equals "1 0" "$(inbox_verdicts 1000 'restack onto main')" "ordinary steer in the done second"
  assert_equals "1 0" "$(inbox_verdicts 1004 "Note: $AUTO_STEER")" "a steer that merely quotes the notice"
  local s="$TMP_ROOT/inbox-verdict"
  printf 'schema=fm-task-inbox.v1\nat=2999-01-01T00:00:00Z\n--\n%s\n' "$AUTO_STEER" > "$s/w.inbox/handled/0001.msg"
  printf 'x\n' > "$s/w.inbox/0002.msg"
  bash -c '. "$3"; . "$1"; fm_office_inbox_quiet_since "$2" w 1000' _ "$LIB" "$s" "$ROOT/bin/fm-classify-lib.sh" && fail "an unhandled automatic notice did not block"
  rm "$s/w.inbox/0002.msg"; printf 'garbage\n' > "$s/w.inbox/handled/0001.msg"
  bash -c '. "$3"; . "$1"; fm_office_inbox_quiet_since "$2" w 1000' _ "$LIB" "$s" "$ROOT/bin/fm-classify-lib.sh" && fail "an unreadable handled message did not count as later"
  pass "the automatic job-wait notice never counts as a steer after the done line; real steers, unreadable ones and unhandled ones still do"
}

test_parked_ready_branch_counts_on_any_doubt() {
  local s="$TMP_ROOT/parked-doubt-state"
  parked_world "$s"
  printf 'needs-decision [at=1050] [cause=decision] [key=q1]: which base?\n' >> "$s/p1.status"
  fm_write_meta "$s/p2.meta" kind=ship ready_branch=fm/p2 pr=https://example.test/pr/9
  fm_write_meta "$s/p3.meta" kind=scout ready_branch=fm/p3
  printf 'done [at=1000]: ok\n' > "$s/p3.status"
  fm_write_meta "$s/p4.meta" kind=ship ready_branch=fm/p4
  assert_equals "5 live, p1, p2, p3, p4 | 0  | 0" "$(live_counts "$s")" "an open decision, a recorded PR, a scout and a missing status"
  pass "an open decision, a pr=, a non-ship or no status counts the task"
}

NAV_LINE='- navigator - Drive progress (role: navigator; runs-on: slartibartfast; dispatch: PropertyCompass2; merge: none; merge-via: PropertyCompass2=slarti; auto-merge-classes: none; wip: 2; tick: every 2h; sources: tick; added 2026-11-04)'

# payload <main> <dest-id> <dest-home>: "<rc>|<record or ABSENT>|<error>" from
# fm_office_inherit_payload against the main home <main>.
payload() {
  bash -c '. "$1"; out="$2/staged"; rc=0
    fm_office_inherit_payload "$2/config" "$2/data" "$3" "$4" "$out" || rc=$?
    if [ -f "$out" ]; then rec=$(cat "$out"); else rec=ABSENT; fi
    printf "%s|%s|%s\n" "$rc" "$rec" "$FM_OFFICE_ERROR"' _ "$LIB" "$1" "$2" "$3"
}

payload_main() {  # <name>: a main home registering navigator, with a local office home
  local m="$TMP_ROOT/$1"
  mkdir -p "$m/data" "$m/config"
  printf '# Offices\n\n%s\n' "$NAV_LINE" > "$m/data/offices.md"
  fm_write_office_home "$m/navigator" navigator
  printf '%s\n' "$m"
}

test_payload_resolves_only_the_destination() {
  local m out
  m=$(payload_main payload-only)
  out=$(payload "$m" navigator "$m/navigator")
  assert_contains "$out" "0|fm-office-authority-v1"$'\n'"id=navigator"$'\n'"dispatch=PropertyCompass2" "navigator's record"
  assert_equals "0|ABSENT|" "$(payload "$m" slarti "$m/navigator")" "another second mate"
  assert_equals "0|ABSENT|" "$(payload "$m" "" "$m/navigator")" "no destination id"
  assert_contains "$(payload "$m" navigator "")" "0|fm-office-authority-v1" "a remote route reads the registry alone"
  rm "$m/navigator/.fm-office"
  assert_equals "0|ABSENT|" "$(payload "$m" navigator "$m/navigator")" "a home with no office marker"
  rm "$m/data/offices.md"
  assert_equals "0|ABSENT|" "$(payload "$m" navigator "$m/navigator")" "no registry"
  pass "the payload is the destination's own line, and an absence for every other home"
}

test_payload_errors() {
  local m
  m=$(payload_main payload-err)
  printf '%s\n' "$NAV_LINE" >> "$m/data/offices.md"
  assert_contains "$(payload "$m" navigator "$m/navigator")" "1|ABSENT|cannot publish office navigator's authority record: $m/data/offices.md has 2 lines for it" "duplicate line"
  printf '# Offices\n\n- navigator - broken\n' > "$m/data/offices.md"
  assert_contains "$(payload "$m" navigator "$m/navigator")" "1|ABSENT|" "malformed line"
  printf '# Offices\n\n%s\n' "${NAV_LINE/auto-merge-classes: none/auto-merge-classes: docs}" > "$m/data/offices.md"
  assert_contains "$(payload "$m" navigator "$m/navigator")" "auto-merge-classes must be none" "an auto-merge class"
  printf '# Offices\n\n%s\n' "${NAV_LINE/wip: 2; /}" > "$m/data/offices.md"
  assert_contains "$(payload "$m" navigator "$m/navigator")" "has no wip: field" "a missing field"
  printf '# Offices\n\n%s\n' "${NAV_LINE/merge: none/merge: PropertyCompass2}" > "$m/data/offices.md"
  assert_contains "$(payload "$m" navigator "$m/navigator")" "has no admission= in" "a merge project with no admission binding"
  assert_contains "$(payload "$m" navigator "")" "cannot be pinned on a remote route" "a remote office that merges"
  pass "a duplicate, malformed, or unpinnable line publishes nothing and says why"
}

test_propagation_publishes_per_destination() {
  local m plain out
  m=$(payload_main propagate)
  plain="$TMP_ROOT/propagate-plain"
  mkdir -p "$plain/config" "$plain/data"
  printf 'slarti\n' > "$plain/.fm-secondmate-home"
  out=$(bash -c '. "$1/bin/fm-config-inherit-lib.sh"
    propagate_secondmate_inheritance "$2" "$2/navigator" "$2/config" "$2/data" navigator || exit 1
    propagate_secondmate_inheritance "$2" "$3" "$2/config" "$2/data" slarti || exit 1
    propagate_secondmate_inheritance "$2" "$3" "$2/config" "$2/data" || exit 1' _ "$ROOT" "$m" "$plain" 2>&1) \
    || fail "propagation failed: $out"
  assert_equals "0|navigator|" "$(resolve "$m/navigator")" "the office after propagation"
  assert_absent "$plain/config/office-authority"
  assert_absent "$plain/config/.fm-inherit-office-authority.generation"
  pass "every convergence point publishes an office its own record and leaves a plain second mate untouched"
}

# admission_world <name>: a main home whose navigator office merges project "fm", with a master admission
# config (an @OFFICE_HOME@ template) and rules, and an office home bound to it (admission=fm).
admission_world() {
  local m="$TMP_ROOT/$1"
  mkdir -p "$m/data" "$m/config/admission"
  printf '# Offices\n\n%s\n' "${NAV_LINE/dispatch: PropertyCompass2; merge: none/dispatch: PropertyCompass2,fm; merge: fm}" > "$m/data/offices.md"
  fm_write_office_home "$m/navigator" navigator
  printf '%s\n' '## Projects' '- fm [direct-PR admission=fm] - fixture (added 2026-01-01)' > "$m/navigator/data/projects.md"
  printf 'command=/x/fm-reserved-classify.sh --rules @OFFICE_HOME@/config/admission/fm.rules\nclasses=authority\n' > "$m/config/admission/fm"
  printf 'bin/** authority\n' > "$m/config/admission/fm.rules"
  printf '%s\n' "$m"
}

# push_office <main>: propagate to the navigator home; prints the exit status.
push_office() {
  local rc=0
  bash -c '. "$1/bin/fm-config-inherit-lib.sh"
    propagate_secondmate_inheritance "$2" "$2/navigator" "$2/config" "$2/data" navigator' _ "$ROOT" "$1" >/dev/null 2>&1 || rc=$?
  printf '%s\n' "$rc"
}

pin() { sed -n 's/^admission-sha256=//p' "$1/navigator/config/office-authority"; }
office_digest() { bash -c '. "$1"; fm_office_admission_digest "$2/navigator/config" fm' _ "$LIB" "$1"; }

test_push_carries_admission_files_with_the_pin() {
  local m old
  m=$(admission_world admission-carry)
  assert_equals 0 "$(push_office "$m")" "first push"
  assert_contains "$(cat "$m/navigator/config/admission/fm")" "--rules $m/navigator/config/admission/fm.rules" "the office copy has @OFFICE_HOME@ expanded"
  assert_not_contains "$(cat "$m/navigator/config/admission/fm")" "@OFFICE_HOME@" "no template token is left in the office copy"
  assert_equals "fm:$(office_digest "$m")" "$(pin "$m")" "the pin matches what fm_office_admission_digest reads from the office copy"
  assert_equals "0|navigator|" "$(resolve "$m/navigator")" "the office loads its record"
  old=$(pin "$m")
  printf 'AGENTS.md authority\n' >> "$m/config/admission/fm.rules"
  assert_equals 0 "$(push_office "$m")" "push after a master rules change"
  assert_equals "$(cat "$m/config/admission/fm.rules")" "$(cat "$m/navigator/config/admission/fm.rules")" "the rules file reached the office"
  assert_not_equals "$old" "$(pin "$m")" "the pin moved"
  assert_equals "fm:$(office_digest "$m")" "$(pin "$m")" "the new pin matches the office copy"
  pass "a master admission rules change reaches the office's config and rules files together with the pin"
}

test_push_heals_a_stale_copy_under_an_unchanged_record() {
  local m
  m=$(admission_world admission-heal)
  push_office "$m" >/dev/null
  printf 'stale\n' > "$m/navigator/config/admission/fm.rules"
  assert_not_equals "fm:$(office_digest "$m")" "$(pin "$m")" "the stale copy no longer matches the pin"
  assert_equals 0 "$(push_office "$m")" "push with an unchanged record"
  assert_equals "bin/** authority" "$(cat "$m/navigator/config/admission/fm.rules")" "the stale rules file is replaced"
  assert_equals "fm:$(office_digest "$m")" "$(pin "$m")" "the office copy matches the pin again"
  pass "a stale office copy is healed even when the published record is unchanged"
}

test_failed_admission_copy_keeps_the_old_pin() {
  local m old rec
  m=$(admission_world admission-fail)
  push_office "$m" >/dev/null
  old=$(pin "$m")
  rec=$(cat "$m/navigator/config/office-authority")
  # An unreadable master rules file: the push errors and the old record stays (stale input, then valid input).
  printf 'AGENTS.md authority\n' >> "$m/config/admission/fm.rules"
  chmod 000 "$m/config/admission/fm.rules"
  if [ -r "$m/config/admission/fm.rules" ]; then
    chmod 644 "$m/config/admission/fm.rules"
    printf 'unreadable master rules cannot be simulated here (running as a user that reads mode 000)\n'
  else
    assert_equals 1 "$(push_office "$m")" "push with an unreadable master rules file"
    assert_equals "$rec" "$(cat "$m/navigator/config/office-authority")" "the old record is kept"
    assert_equals "$old" "$(pin "$m")" "and its pin"
    chmod 644 "$m/config/admission/fm.rules"
  fi
  # A destination that cannot be written: the copy fails after the master reads fine.
  chmod 555 "$m/navigator/config/admission"
  if [ -w "$m/navigator/config/admission" ]; then
    chmod 755 "$m/navigator/config/admission"
  else
    assert_equals 1 "$(push_office "$m")" "push into an unwritable admission directory"
    assert_equals "$rec" "$(cat "$m/navigator/config/office-authority")" "the old record is kept when the copy fails"
    assert_equals "$old" "$(pin "$m")" "with its old pin"
    assert_not_contains "$(cat "$m/navigator/config/admission/fm.rules")" "AGENTS.md" "and the old rules file"
    chmod 755 "$m/navigator/config/admission"
  fi
  assert_equals 0 "$(push_office "$m")" "recovery once the input is valid"
  assert_equals "fm:$(office_digest "$m")" "$(pin "$m")" "the pin matches the copied files after recovery"
  assert_not_equals "$old" "$(pin "$m")" "and has advanced past the old pin"
  pass "a failed admission copy leaves the old record and pin, and the next valid push recovers"
}

test_stale_office_rules_keep_the_old_pin() {
  local m old rec out rc=0
  m=$(admission_world admission-stale-rules)
  assert_equals 0 "$(push_office "$m")" "first push"
  old=$(pin "$m")
  rec=$(cat "$m/navigator/config/office-authority")
  # The master drops its rules file; the office's copy would still be hashed by the gate.
  printf 'command=/x/fm-reserved-classify.sh\nclasses=authority\n' > "$m/config/admission/fm"
  mv "$m/config/admission/fm.rules" "$m/fm.rules.moved"
  out=$(bash -c '. "$1/bin/fm-config-inherit-lib.sh"
    propagate_secondmate_inheritance "$2" "$2/navigator" "$2/config" "$2/data" navigator' _ "$ROOT" "$m" 2>&1 >/dev/null) || rc=$?
  assert_not_equals 0 "$rc" "the push fails while the office holds a rules file the master dropped"
  assert_contains "$out" "office navigator holds $m/navigator/config/admission/fm.rules, which the master no longer has: remove or move aside that file in the office home, then re-run the push" "naming the office, the stale file and the repair"
  assert_equals "$rec" "$(cat "$m/navigator/config/office-authority")" "the old record is kept"
  assert_equals "$old" "$(pin "$m")" "with its old pin"
  assert_contains "$(cat "$m/navigator/config/admission/fm")" "--rules" "the office's config is not overwritten before the refusal"
  assert_equals "bin/** authority" "$(cat "$m/navigator/config/admission/fm.rules")" "and its rules file is never removed"
  mv "$m/navigator/config/admission/fm.rules" "$m/navigator/fm.rules.aside"
  assert_equals 0 "$(push_office "$m")" "the push succeeds once the stale file is moved aside"
  assert_equals "fm:$(office_digest "$m")" "$(pin "$m")" "and the new pin matches the office copy"
  assert_not_equals "$old" "$(pin "$m")" "past the old pin"
  pass "a rules file the master dropped blocks the push with the repair named, and keeps the old pin"
}

test_homes_that_are_not_offices
test_inconsistent_signals_refuse
test_unpublished_or_unproven_record_refuses
test_valid_record_loads
test_two_digit_wip_loads
test_malformed_record_refuses
test_admission_digest
test_admission_digest_follows_rules_argument
test_admission_digest_matches_a_byte_identical_office_copy
test_live_tasks
test_parked_ready_branches_hold_no_place
test_parked_ready_branch_steered_back_counts
test_automatic_job_wait_notice_is_not_a_steer_after_done
test_parked_ready_branch_counts_on_any_doubt
test_payload_resolves_only_the_destination
test_payload_errors
test_propagation_publishes_per_destination
test_push_carries_admission_files_with_the_pin
test_push_heals_a_stale_copy_under_an_unchanged_record
test_failed_admission_copy_keeps_the_old_pin
test_stale_office_rules_keep_the_old_pin
