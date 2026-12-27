#!/usr/bin/env bash
# tests/fm-classify-decision-key.test.sh - decision-key position tolerance in
# the open-decisions fold (bin/fm-classify-lib.sh). A "[key=<slug>]" token is
# documented between the verb and the colon (needs-decision [key=x]: note), but
# workers commonly write the colon first (needs-decision: [key=x] note); that
# stated key must be honored, never silently folded into the shared "default"
# bucket where an answer can close the wrong record (issue #2109). Also covers
# status_line_verb's bracket-tag stripping: a remote secondmate reply prepends
# a "[corr=...]" correlation tag before (or without) "[key=...]", and every
# such tag before the colon must be stripped so the leading word is the bare
# verb, regardless of order or count. These tests drive the REAL
# status_line_verb / status_open_decisions / status_open_decisions_incremental
# functions over crafted status files and assert their folded output, never the
# fold's own source text. Also covers status_event_recorded: a recorded line
# stays recorded across a later resolved line for its key. Also covers
# status_key_closing_verb, which reports how
# the status side currently reads one key so a consumer can tell a settled key
# from one handed to a durable captain-held task (bin/fm-captain-hold.sh
# diverged). Cross-drain cursor persistence and the incremental
# cost bound live in tests/fm-wake-drain-open-decisions-cursor.test.sh; the
# drain wiring lives in tests/fm-wake-drain-open-decisions.test.sh.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# shellcheck source=bin/fm-classify-lib.sh
. "$ROOT/bin/fm-classify-lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-classify-decision-key-tests)

# Fresh per-case dir so each case's incremental cursor sidecar cannot leak into
# another case.
case_dir() {  # <name>
  local d="$TMP_ROOT/$1"
  mkdir -p "$d"
  printf '%s' "$d"
}

# Assert the whole-file fold of <status-file> equals <expected>, and that the
# incremental fold agrees with it on the exact same input - the two consumption
# strategies must never diverge on what is open.
assert_fold() {  # <status-file> <expected> <label>
  local f=$1 expected=$2 label=$3 full incr
  full=$(status_open_decisions "$f")
  incr=$(status_open_decisions_incremental "$f")
  [ "$full" = "$expected" ] \
    || fail "$label: full fold mismatch: got '$full' want '$expected'"
  [ "$incr" = "$full" ] \
    || fail "$label: incremental fold diverged from the full fold: got '$incr' want '$full'"
}

test_stated_key_is_honored_in_both_positions() {
  local dir before after expected
  dir=$(case_dir positions)
  printf 'needs-decision [key=api-shape]: pick REST or RPC\n' > "$dir/before.status"
  printf 'needs-decision: [key=api-shape] pick REST or RPC\n' > "$dir/after.status"
  expected=$(printf 'api-shape\tneeds-decision\tpick REST or RPC\n')

  assert_fold "$dir/before.status" "$expected" "documented before-colon form"
  assert_fold "$dir/after.status" "$expected" "colon-first form"

  # Equivalence is byte-for-byte: both positions yield the same key AND the
  # same note (a consumed note-head token is key metadata, not note text).
  before=$(status_open_decisions "$dir/before.status")
  after=$(status_open_decisions "$dir/after.status")
  [ "$before" = "$after" ] \
    || fail "the two key positions folded to different records: '$before' vs '$after'"
  pass "a stated [key=X] opens X whether it precedes or follows the verb colon"
}

test_key_after_a_note_head_cause_tag_is_honored() {
  local dir opener row
  dir=$(case_dir cause-then-key)
  # The real Slarti sequence (state/slarti.status lines 17520-17525 and 18600):
  # the decision was opened with its cause tag AHEAD of the key after the colon,
  # so the line states no key and opens the synthetic u-<epoch>-<corr> entry; a
  # done on another corr and a resolved on another key leave it open, and the
  # later resolved line with the exact key must close it.
  opener='needs-decision [corr=b43c750e736da8fc] [at=1794922660]: [cause=decision] [key=pc-2499-sev1-test] pick the Sev 1 test'
  row=$(printf 'u-1794922660-b43c750e736da8fc\tneeds-decision\t[cause=decision] [key=pc-2499-sev1-test] pick the Sev 1 test\n')
  {
    printf '%s\n' "$opener"
    printf 'done [corr=d7ae96f24cd47d29] [at=1794922727]: closed out; the Sev 1 test stays an open call (key pc-2499-sev1-test)\n'
    printf 'resolved [key=captain-hold-pc-2499-sev1-test-1] [at=1794922861]: answered\n'
  } > "$dir/a.status"
  assert_fold "$dir/a.status" "$row" "a key behind a cause tag opens the corr-carrying unkeyed entry"
  [ -n "$(status_open_decisions_incremental "$dir/a.status" '' timed)" ] \
    || fail "the timed view should hold the entry open before its resolution"
  printf 'resolved [key=pc-2499-sev1-test] [at=1795308143]: answered by Lee\n' >> "$dir/a.status"
  assert_fold "$dir/a.status" "" "an exact-key resolved line closes it"
  assert_equals "" "$(status_open_decisions_incremental "$dir/a.status" '' timed)" \
    "the timed view that fm-watch wakes on closes it too"
  assert_equals "resolved" "$(status_key_closing_verb "$dir/a.status" u-1794922660-b43c750e736da8fc)" \
    "the closing verb names the exact-key resolution"

  printf 'blocked [at=1794922660]: [dep=pr/o/r/1] [cause=external] [key=k] wait\n' > "$dir/dep.status"
  printf 'captain-held [key=k]: handed to the captain\n' >> "$dir/dep.status"
  assert_fold "$dir/dep.status" "" "a held line with the key closes a key behind a dep and cause run"
  pass "a note-head [key=X] behind leading [cause=..] and [dep=..] tags closes on that key"
}

# Before the exact-key rule, such a line was closed by a later corr-only done or
# resolved line with its corr; that closure must survive, through the persisted
# incremental cursor too, so no historical decision reopens.
test_key_behind_a_cause_tag_still_closes_by_corr() {
  local dir closer opener f
  dir=$(case_dir cause-then-key-corr)
  opener='needs-decision [corr=b43c750e736da8fc] [at=1794922660]: [cause=decision] [key=pc-2499-sev1-test] pick the Sev 1 test'
  for closer in \
    'done [corr=b43c750e736da8fc] [at=1794922700]: settled with the captain' \
    'resolved [corr=b43c750e736da8fc] [at=1794922700]: settled with the captain'; do
    f="$dir/${closer%% *}.status"
    printf '%s\n' "$opener" > "$f"
    printf 'working [at=1794922690]: still going\n' >> "$f"
    printf '%s\n' "$closer" >> "$f"
    assert_fold "$f" "" "${closer%% *} with the opener's corr closes it"
    assert_equals "" "$(status_open_decisions_incremental "$f" '' timed)" \
      "${closer%% *} with the opener's corr closes it in the timed view"
    # Cut the incremental fold between the opener and the closer, so the
    # closure has to come through the saved cursor. An empty file leaves a
    # current cursor, so the budget slices the appended bytes instead of the
    # one-pass rebuild reading them all.
    : > "$f.cut"
    status_open_decisions_incremental "$f.cut" > /dev/null
    cat "$f" >> "$f.cut"
    [ -n "$(FM_OPEN_DECISIONS_FOLD_BUDGET_BYTES=$(( ${#opener} + 1 )) status_open_decisions_incremental "$f.cut")" ] \
      || fail "${closer%% *}: the first budget slice should leave the entry open"
    assert_equals "" "$(status_open_decisions_incremental "$f.cut")" \
      "${closer%% *} closes it across a saved cursor"
  done

  # A key in first position keeps exact-key-only closure: a corr-only done
  # never closes it.
  printf 'needs-decision [corr=b43c750e736da8fc] [at=1794922660]: [key=k] q\n' > "$dir/first.status"
  printf 'done [corr=b43c750e736da8fc] [at=1794922700]: done\n' >> "$dir/first.status"
  assert_fold "$dir/first.status" "$(printf 'k\tneeds-decision\tq\n')" \
    "a corr-only done leaves a first-position key open"
  pass "a key behind a cause tag still closes on a corr-only done or resolved line"
}

# A cursor folded under fold version 11 kept the unkeyed entry open past the
# exact-key resolution; it must be discarded and rebuilt, not trusted.
test_stale_cursor_with_the_unkeyed_entry_is_refolded() {
  local dir f cf size
  dir=$(case_dir stale-cursor)
  f="$dir/s.status"
  printf 'needs-decision [corr=b43c750e736da8fc] [at=1794922660]: [cause=decision] [key=pc-2499-sev1-test] pick\n' > "$f"
  [ -n "$(status_open_decisions_incremental "$f")" ] || fail "the opener should open the entry"
  printf 'resolved [key=pc-2499-sev1-test] [at=1795308143]: answered by Lee\n' >> "$f"
  cf=$(_fm_open_decisions_cursor_path "$f")
  size=$(wc -c < "$f"); size=${size//[[:space:]]/}
  sed -i -e 's/^version=[0-9]*/version=11/' -e "s/^offset=.*/offset=$size/" "$cf"
  assert_equals "" "$(status_open_decisions_incremental "$f")" \
    "a version-11 cursor holding the entry is rebuilt and the entry closes"
  pass "a stale cursor holding the unkeyed entry is refolded"
}

test_bare_keyless_line_still_folds_to_default() {
  local dir
  dir=$(case_dir keyless)
  printf 'needs-decision: which color\n' > "$dir/bare.status"
  assert_fold "$dir/bare.status" "$(printf 'default\tneeds-decision\twhich color\n')" \
    "bare keyless line"

  # And a bare keyless resolution still closes it - the historical
  # one-open-decision-per-task behavior is unchanged.
  printf 'resolved: went with blue\n' >> "$dir/bare.status"
  assert_fold "$dir/bare.status" "" "bare keyless resolution"
  pass "a keyless needs-decision still opens and closes the default key"
}

test_resolution_closes_across_positions() {
  local dir
  dir=$(case_dir cross-close)
  # Opened colon-first, closed in the documented form (what fm-send's
  # --resolve-key writes): the exact failure from issue #2109.
  printf 'needs-decision: [key=seam-max-bound] pick the bound\n' > "$dir/a.status"
  printf 'resolved [key=seam-max-bound]: answered: use 4\n' >> "$dir/a.status"
  assert_fold "$dir/a.status" "" "documented resolution closing a colon-first open"

  # And the mirror: opened documented, closed colon-first.
  printf 'needs-decision [key=seam-max-bound]: pick the bound\n' > "$dir/b.status"
  printf 'resolved: [key=seam-max-bound] answered: use 4\n' >> "$dir/b.status"
  assert_fold "$dir/b.status" "" "colon-first resolution closing a documented open"
  pass "a resolution closes its decision regardless of either line's key position"
}

test_blocked_is_position_tolerant_like_needs_decision() {
  local dir expected
  dir=$(case_dir blocked)
  expected=$(printf 'creds\tblocked\twaiting on the deploy token\n')
  printf 'blocked [key=creds]: waiting on the deploy token\n' > "$dir/before.status"
  printf 'blocked: [key=creds] waiting on the deploy token\n' > "$dir/after.status"
  assert_fold "$dir/before.status" "$expected" "documented blocked form"
  assert_fold "$dir/after.status" "$expected" "colon-first blocked form"
  pass "blocked [key=X] opens X in both key positions"
}

test_two_colon_form_decisions_stay_distinct() {
  local dir expected
  dir=$(case_dir distinct)
  # The concrete hazard behind the silent collapse: two colon-form decisions on
  # one task used to share the default bucket, so answering one could close the
  # other. They must stay independently open and independently closable.
  printf 'needs-decision: [key=alpha] first question\n' > "$dir/t.status"
  printf 'needs-decision: [key=beta] second question\n' >> "$dir/t.status"
  expected=$(printf 'alpha\tneeds-decision\tfirst question\nbeta\tneeds-decision\tsecond question\n')
  assert_fold "$dir/t.status" "$expected" "two colon-form decisions"

  printf 'resolved [key=alpha]: answered: yes\n' >> "$dir/t.status"
  assert_fold "$dir/t.status" "$(printf 'beta\tneeds-decision\tsecond question\n')" \
    "closing one of two colon-form decisions"
  pass "two colon-form keyed decisions never collapse into one shared bucket"
}

test_mid_note_prose_mention_is_not_a_stated_key() {
  local dir
  dir=$(case_dir prose)
  # Only a token at the head of the note states a key; a summary merely
  # mentioning "[key=x]" deeper in must neither open nor close that key.
  printf 'needs-decision: pick a [key=red] or [key=blue] theme\n' > "$dir/t.status"
  assert_fold "$dir/t.status" \
    "$(printf 'default\tneeds-decision\tpick a [key=red] or [key=blue] theme\n')" \
    "mid-note prose mention"

  printf 'needs-decision [key=red]: which shade\n' >> "$dir/t.status"
  printf 'working: still thinking about [key=red] here\n' >> "$dir/t.status"
  assert_fold "$dir/t.status" \
    "$(printf 'default\tneeds-decision\tpick a [key=red] or [key=blue] theme\nred\tneeds-decision\twhich shade\n')" \
    "prose mention leaves the open set untouched"
  pass "a [key=x] mentioned mid-note is prose, never an opened or closed key"
}

test_malformed_stated_key_never_collapses_to_default() {
  local dir
  dir=$(case_dir malformed)
  # A stated-but-invalid slug is rejected in BOTH positions - identically,
  # and never rewritten into the shared default bucket.
  printf 'needs-decision [key=bad key]: before-colon malformed\n' > "$dir/before.status"
  printf 'needs-decision: [key=bad key] colon-first malformed\n' > "$dir/after.status"
  assert_fold "$dir/before.status" "" "malformed before-colon key"
  assert_fold "$dir/after.status" "" "malformed colon-first key"
  pass "a malformed stated key is rejected in both positions, never folded as default"
}

# A remote secondmate reply routinely prepends a "[corr=<hex>]" correlation
# tag ahead of "[key=...]" (issue: a remote reply's "needs-decision
# [corr=d448ea86afa4bf67] [key=x]: ..." folded to no open decision at all,
# because the verb parser only stripped a leading "[key=...]" token and left
# the corr tag glued onto the returned verb word). These cases drive the real
# status_line_verb directly, over every bracket-tag shape that precedes the
# colon, to pin the general fix: strip EVERY "[name=value]" tag there, not
# just "[key=...]", regardless of order or count.
test_status_line_verb_strips_every_bracket_tag_before_colon() {
  local v

  v=$(status_line_verb 'needs-decision [corr=d448ea86afa4bf67] [key=loan-installment-cadence-amount]: fill in the terms')
  [ "$v" = "needs-decision" ] || fail "corr-then-key tag order: got '$v'"

  v=$(status_line_verb 'needs-decision [key=loan-installment-cadence-amount] [corr=d448ea86afa4bf67]: fill in the terms')
  [ "$v" = "needs-decision" ] || fail "key-then-corr tag order: got '$v'"

  v=$(status_line_verb 'needs-decision [corr=d448ea86afa4bf67]: fill in the terms')
  [ "$v" = "needs-decision" ] || fail "corr-only tag: got '$v'"

  v=$(status_line_verb 'blocked [corr=aaaa1111bbbb2222] [key=creds]: waiting on the deploy token')
  [ "$v" = "blocked" ] || fail "blocked with corr+key: got '$v'"

  v=$(status_line_verb 'resolved [corr=aaaa1111bbbb2222] [key=creds]: answered: rotated')
  [ "$v" = "resolved" ] || fail "resolved with corr+key: got '$v'"

  pass "status_line_verb strips every bracket tag before the colon, in any order, and recovers the bare verb"
}

test_corr_and_key_tags_open_and_close_under_the_stated_key() {
  local dir expected
  dir=$(case_dir corr-and-key)
  printf 'needs-decision [corr=d448ea86afa4bf67] [key=loan-installment-cadence-amount]: pick the cadence\n' \
    > "$dir/t.status"
  expected=$(printf 'loan-installment-cadence-amount\tneeds-decision\tpick the cadence\n')
  assert_fold "$dir/t.status" "$expected" "corr-then-key opens under the stated key"

  printf 'resolved [corr=d448ea86afa4bf67] [key=loan-installment-cadence-amount]: answered: monthly\n' \
    >> "$dir/t.status"
  assert_fold "$dir/t.status" "" "corr-then-key resolution closes the same stated key"
  pass "a [corr=...] tag ahead of [key=...] no longer swallows the verb: opens and closes under the stated key"
}

test_corr_only_tag_opens_as_default_like_a_bare_line() {
  local dir bare corred
  dir=$(case_dir corr-only)
  printf 'needs-decision: which vendor\n' > "$dir/bare.status"
  printf 'needs-decision [corr=d448ea86afa4bf67]: which vendor\n' > "$dir/corred.status"

  bare=$(status_open_decisions "$dir/bare.status")
  corred=$(status_open_decisions "$dir/corred.status")
  [ "$corred" = "$bare" ] \
    || fail "a corr-only tag folded differently than the bare line: '$corred' vs '$bare'"
  assert_fold "$dir/corred.status" "$(printf 'default\tneeds-decision\twhich vendor\n')" "corr-only tag"
  pass "a [corr=...] tag with no stated key opens under 'default', exactly like a bare needs-decision line"
}

test_key_only_before_colon_still_opens_no_regression() {
  local dir
  dir=$(case_dir key-only-no-corr)
  printf 'needs-decision [key=loan-installment-cadence-amount]: pick the cadence\n' > "$dir/t.status"
  assert_fold "$dir/t.status" \
    "$(printf 'loan-installment-cadence-amount\tneeds-decision\tpick the cadence\n')" \
    "key-only before colon, no corr tag"
  pass "a [key=x] tag alone (no corr tag) still opens x - no regression from the tag-stripping fix"
}

test_blocked_and_resolved_are_tag_order_independent() {
  local dir
  dir=$(case_dir blocked-tag-order)
  printf 'blocked [corr=aaaa1111bbbb2222] [key=creds]: waiting on the deploy token\n' > "$dir/a.status"
  assert_fold "$dir/a.status" "$(printf 'creds\tblocked\twaiting on the deploy token\n')" \
    "blocked corr-then-key"

  printf 'blocked [key=creds] [corr=aaaa1111bbbb2222]: waiting on the deploy token\n' > "$dir/b.status"
  assert_fold "$dir/b.status" "$(printf 'creds\tblocked\twaiting on the deploy token\n')" \
    "blocked key-then-corr"

  printf 'blocked [corr=aaaa1111bbbb2222] [key=creds]: waiting on the deploy token\n' > "$dir/c.status"
  printf 'resolved [corr=aaaa1111bbbb2222] [key=creds]: answered: rotated\n' >> "$dir/c.status"
  assert_fold "$dir/c.status" "" "blocked/resolved corr+key close together regardless of tag order"
  pass "blocked/resolved parse their bare verb with any bracket-tag order preceding the colon"
}

test_incremental_agrees_with_full_fold_across_appends() {
  local dir f expected
  dir=$(case_dir incremental)
  f="$dir/t.status"
  # assert_fold already pins incremental==full per snapshot; this case pins the
  # agreement ACROSS appends, where the incremental path folds only the new
  # bytes on top of its persisted open set while the full fold re-reads
  # everything from scratch.
  printf 'needs-decision: [key=seam-max-bound] pick the bound\n' > "$f"
  expected=$(printf 'seam-max-bound\tneeds-decision\tpick the bound\n')
  assert_fold "$f" "$expected" "colon-first open, first read"

  printf 'working: routine progress note\n' >> "$f"
  printf 'needs-decision: [key=other] a second colon-form question\n' >> "$f"
  expected=$(printf 'seam-max-bound\tneeds-decision\tpick the bound\nother\tneeds-decision\ta second colon-form question\n')
  assert_fold "$f" "$expected" "colon-first opens buried under later appends"

  printf 'resolved [key=seam-max-bound]: answered: use 4\n' >> "$f"
  printf 'resolved: [key=other] cleared on its own\n' >> "$f"
  assert_fold "$f" "" "cross-position resolutions close both"
  pass "the incremental fold matches the full fold across appends in both key positions"
}

# status_open_decisions folds the whole file with one awk pass, while the
# reference fold applies _fm_decision_fold_line to the text set line by line.
# Both must agree on membership AND order (a reopened key moves last) across
# many open keys, closes, and a ship terminal reset.
test_in_memory_fold_matches_the_text_set_fold() {
  local dir f kind line acc want got i
  dir=$(case_dir in-memory-fold)
  f="$dir/t.status"
  for ((i = 0; i < 60; i++)); do
    printf 'needs-decision [key=k%s]: question %s\n' "$((i % 23))" "$i"
    printf 'blocked: [key=b%s] note-head blocker %s\n' "$((i % 7))" "$i"
    printf 'working: progress %s\n' "$i"
    [ "$((i % 5))" != 0 ] || printf 'resolved [key=k%s]: answered\n' "$((i % 23))"
    [ "$((i % 9))" != 0 ] || printf 'captain-held [key=b%s]: held\n' "$((i % 7))"
    [ "$((i % 11))" != 0 ] || printf 'needs-decision: keyless %s\n' "$i"
    [ "$i" != 30 ] || printf 'done: terminal reset for ship kinds\n'
  done > "$f"
  for kind in ship secondmate; do
    acc=''
    while IFS= read -r line || [ -n "$line" ]; do
      _fm_decision_fold_line "$acc" "$line" resolved captain-held "$kind" '' acc
    done < "$f"
    want=$acc
    got=$(status_open_decisions "$f" "$kind")
    [ -n "$want" ] || fail "$kind reference fold unexpectedly empty"
    [ "$got" = "$want" ] || fail "$kind in-memory fold diverged from the text-set fold"
  done
  pass "the in-memory whole-file fold matches the text-set fold in membership and order"
}

test_in_memory_fold_matches_the_text_set_fold
test_stated_key_is_honored_in_both_positions
test_key_after_a_note_head_cause_tag_is_honored
test_key_behind_a_cause_tag_still_closes_by_corr
test_stale_cursor_with_the_unkeyed_entry_is_refolded
test_bare_keyless_line_still_folds_to_default
test_resolution_closes_across_positions
test_blocked_is_position_tolerant_like_needs_decision
test_two_colon_form_decisions_stay_distinct
test_mid_note_prose_mention_is_not_a_stated_key
test_malformed_stated_key_never_collapses_to_default
test_status_line_verb_strips_every_bracket_tag_before_colon
test_corr_and_key_tags_open_and_close_under_the_stated_key
test_corr_only_tag_opens_as_default_like_a_bare_line
test_key_only_before_colon_still_opens_no_regression
test_blocked_and_resolved_are_tag_order_independent
test_incremental_agrees_with_full_fold_across_appends

# status_key_closing_verb reports HOW the status side currently reads one key,
# which is what lets a consumer tell a settled key from a key handed to a
# durable captain-held task. The two closing verbs must stay distinguishable:
# `resolved` claims the question is settled outright, while `captain-held` is
# the verified transfer to that task, so treating them alike would either lose
# the record-divergence signal or invent one on every correct transfer.
# After the unkeyed cutover, every stamped unkeyed needs-decision or blocked
# line opens its own entry under the synthetic key u-<at-epoch>, so a later
# unkeyed ask no longer replaces an earlier one still waiting on the captain.
test_unkeyed_asks_after_cutover_each_stay_open() {
  local dir expected
  dir=$(case_dir unkeyed-cutover)
  printf 'needs-decision [at=1000]: merge PR one?\n' > "$dir/s.status"
  printf 'working [at=1500]: unrelated\n' >> "$dir/s.status"
  printf 'blocked [at=2000]: need the vendor key\n' >> "$dir/s.status"
  expected=$(printf 'u-1000\tneeds-decision\tmerge PR one?\nu-2000\tblocked\tneed the vendor key\n')
  FM_CLASSIFY_UNKEYED_CUTOVER=500 assert_fold "$dir/s.status" "$expected" "unkeyed asks after the cutover"
  pass "unkeyed asks after the cutover each stay open under a synthetic key"
}
test_unkeyed_asks_after_cutover_each_stay_open

# A stamped unkeyed resolution after the cutover closes an unkeyed entry only
# when exactly one is open in its scope (the task, or the task plus its
# correlation id); with several open it closes none, and each closes by its
# synthetic key. Unstamped and pre-cutover lines keep the shared default bucket.
test_unkeyed_resolution_after_cutover_closes_only_a_lone_ask() {
  local dir corr=0123456789abcdef expected
  dir=$(case_dir unkeyed-resolve)
  printf 'needs-decision [at=1000]: lone ask\n' > "$dir/lone.status"
  printf 'resolved [at=1100]: answered\n' >> "$dir/lone.status"
  FM_CLASSIFY_UNKEYED_CUTOVER=500 assert_fold "$dir/lone.status" "" "a lone unkeyed ask"

  printf 'needs-decision [at=1000]: first ask\n' > "$dir/two.status"
  printf 'needs-decision [at=2000]: second ask\n' >> "$dir/two.status"
  printf 'resolved [at=2100]: answered one of them\n' >> "$dir/two.status"
  expected=$(printf 'u-1000\tneeds-decision\tfirst ask\nu-2000\tneeds-decision\tsecond ask\n')
  FM_CLASSIFY_UNKEYED_CUTOVER=500 assert_fold "$dir/two.status" "$expected" "two unkeyed asks and a bare resolution"
  printf 'resolved [key=u-1000] [at=2200]: answered: A\n' >> "$dir/two.status"
  expected=$(printf 'u-2000\tneeds-decision\tsecond ask\n')
  FM_CLASSIFY_UNKEYED_CUTOVER=500 assert_fold "$dir/two.status" "$expected" "closing one synthetic key by name"

  printf 'needs-decision [corr=%s] [at=1000]: correlated ask\n' "$corr" > "$dir/corr.status"
  printf 'needs-decision [at=2000]: uncorrelated ask\n' >> "$dir/corr.status"
  printf 'resolved corr=%s [at=2100]: answered the correlated ask\n' "$corr" >> "$dir/corr.status"
  expected=$(printf 'u-2000\tneeds-decision\tuncorrelated ask\n')
  FM_CLASSIFY_UNKEYED_CUTOVER=500 assert_fold "$dir/corr.status" "$expected" "a correlated resolution in task-plus-id scope"

  printf 'needs-decision [at=100]: legacy first\n' > "$dir/legacy.status"
  printf 'needs-decision: legacy unstamped\n' >> "$dir/legacy.status"
  expected=$(printf 'default\tneeds-decision\tlegacy unstamped\n')
  FM_CLASSIFY_UNKEYED_CUTOVER=500 assert_fold "$dir/legacy.status" "$expected" "pre-cutover and unstamped lines"
  printf 'resolved [at=1100]: closes the lone legacy entry\n' >> "$dir/legacy.status"
  FM_CLASSIFY_UNKEYED_CUTOVER=500 assert_fold "$dir/legacy.status" "" "a post-cutover resolution closing a lone legacy entry"
  pass "an unkeyed resolution after the cutover closes only a lone ask in its scope"
}
test_unkeyed_resolution_after_cutover_closes_only_a_lone_ask

# The watcher's span classifier must surface a stamped unkeyed ask that the
# fold holds open under its synthetic key, as a needs-decision, and must stop
# surfacing it once a later unkeyed resolution in the same span closes it. A
# classifier keyed "default" while the fold keys "u-<at>" never finds the open
# ask, so the wake lands as a plain signal and the decision is missed.
test_span_surfaces_an_open_unkeyed_ask_after_the_cutover() {
  local dir start rc record needs
  dir=$(case_dir unkeyed-span)
  printf 'working [at=900]: building the review\n' > "$dir/s.status"
  start=$(wc -c < "$dir/s.status")
  printf 'needs-decision [at=1000]: review ready for the captain\n' >> "$dir/s.status"
  record=''; needs=0
  FM_CLASSIFY_UNKEYED_CUTOVER=500 status_span_first_actionable_record "$dir/s.status" "$start" record needs
  rc=$?
  assert_equals 0 "$rc" "an open unkeyed ask after the cutover is actionable: $record"
  assert_equals 1 "$needs" "an open unkeyed ask after the cutover is a needs-decision"
  assert_contains "$record" "needs-decision [at=1000]: review ready for the captain" "the span names the ask"
  printf 'resolved [at=1100]: captain said yes\n' >> "$dir/s.status"
  record=''; needs=0
  FM_CLASSIFY_UNKEYED_CUTOVER=500 status_span_first_actionable_record "$dir/s.status" "$start" record needs
  rc=$?
  assert_equals 1 "$rc" "an unkeyed ask closed later in the span is not actionable: $record"
  assert_equals 0 "$needs" "a closed unkeyed ask is not a needs-decision"
  pass "the span classifier surfaces an open unkeyed ask under its synthetic key and drops it once resolved"
}
test_span_surfaces_an_open_unkeyed_ask_after_the_cutover

# An unstamped bare resolution still clears a worker's single open ask when that
# ask was stamped after the cutover, as it did before synthetic keys; with
# several asks open it closes none.
test_unstamped_resolution_closes_a_lone_stamped_ask() {
  local dir expected
  dir=$(case_dir unkeyed-unstamped-resolve)
  printf 'needs-decision [at=1000]: merge it?\n' > "$dir/lone.status"
  printf 'resolved: captain said yes\n' >> "$dir/lone.status"
  FM_CLASSIFY_UNKEYED_CUTOVER=500 assert_fold "$dir/lone.status" "" "an unstamped resolution of a lone stamped ask"

  printf 'needs-decision [at=1000]: merge it?\n' > "$dir/held.status"
  printf 'captain-held: waiting on the captain\n' >> "$dir/held.status"
  FM_CLASSIFY_UNKEYED_CUTOVER=500 assert_fold "$dir/held.status" "" "an unstamped captain-held line on a lone stamped ask"

  printf 'needs-decision [at=1000]: first ask\n' > "$dir/two.status"
  printf 'needs-decision [at=2000]: second ask\n' >> "$dir/two.status"
  printf 'resolved: answered one of them\n' >> "$dir/two.status"
  expected=$(printf 'u-1000\tneeds-decision\tfirst ask\nu-2000\tneeds-decision\tsecond ask\n')
  FM_CLASSIFY_UNKEYED_CUTOVER=500 assert_fold "$dir/two.status" "$expected" "an unstamped resolution with two stamped asks open"
  pass "an unstamped resolution closes only a lone stamped ask"
}
test_unstamped_resolution_closes_a_lone_stamped_ask

# An unkeyed copy (synthetic key u-<epoch>-<corr>) closes when a later line of the
# same log carries its corr and is a keyed ask, a done, or a resolved. The
# fixture is the alchemist channel that left a card asked for good.
test_corr_covered_lines_close_the_unkeyed_copy() {
  local dir f c=c9d9b505f8244bd0 d=5a511dd7007b4b7b expected
  dir=$(case_dir unkeyed-corr-close)
  f="$dir/alchemist.status"
  printf 'blocked [corr=%s] [at=1794325928]: [cause=policy] [dep=pr/lstutzman/local-jev/30] PR is NOT merged\n' "$c" > "$f"
  expected=$(printf 'u-1794325928-%s\tblocked\t[cause=policy] [dep=pr/lstutzman/local-jev/30] PR is NOT merged\n' "$c")
  assert_fold "$f" "${expected%$'\n'}" "the unkeyed copy alone"
  printf 'blocked [corr=%s] [key=lj-pr30-merge] [cause=policy] [dep=pr/lstutzman/local-jev/30] [at=1794325935]: PR is NOT merged\n' "$c" >> "$f"
  expected=$(printf 'lj-pr30-merge\tblocked\tPR is NOT merged')
  assert_fold "$f" "$expected" "the keyed copy supersedes the unkeyed one"
  printf 'done [corr=%s] [at=1794326003]: timer installed\n' "$c" >> "$f"
  assert_fold "$f" "$expected" "a done does not close the stated key"
  printf 'resolved [key=lj-pr30-merge] [at=1794326100]: merged\n' >> "$f"
  assert_fold "$f" "" "the stated key closes by its own resolution"
  assert_equals "blocked" "$(status_key_closing_verb "$f" "u-1794325928-$c")" "the unkeyed key reads as closed by the keyed copy"

  printf 'blocked [corr=%s] [at=1794345160]: ask\n' "$d" > "$dir/done.status"
  printf 'done [corr=%s] [at=1794345200]: finished\n' "$d" >> "$dir/done.status"
  assert_fold "$dir/done.status" "" "a same-corr done closes the unkeyed copy"
  assert_equals "done" "$(status_key_closing_verb "$dir/done.status" "u-1794345160-$d")" \
    "a same-corr done is the closing verb of the unkeyed key"

  printf 'needs-decision [corr=%s] [at=1794345160]: ask\n' "$d" > "$dir/res.status"
  printf 'resolved [key=other] [corr=%s] [at=1794345200]: answered\n' "$d" >> "$dir/res.status"
  assert_fold "$dir/res.status" "" "a same-corr resolved closes the unkeyed copy"
  pass "a later keyed ask, done or resolved with the same corr closes the unkeyed copy"
}
FM_CLASSIFY_UNKEYED_CUTOVER=500 test_corr_covered_lines_close_the_unkeyed_copy

test_corr_close_negatives() {
  local dir f c=c9d9b505f8244bd0 other=5a511dd7007b4b7b expected
  dir=$(case_dir unkeyed-corr-negatives)
  f="$dir/a.status"
  expected=$(printf 'u-1000-%s\tblocked\task' "$c")
  {
    printf 'blocked [corr=%s] [at=1000]: ask\n' "$c"
    printf 'done [corr=%s] [at=1100]: other request finished\n' "$other"
    printf 'blocked [corr=%s] [key=k] [at=1200]: other keyed ask\n' "$other"
    printf 'resolved [key=k] [corr=%s] [at=1300]: other answered\n' "$other"
  } > "$f"
  assert_fold "$f" "$expected" "lines with another corr leave it open"
  {
    printf 'working [corr=%s] [at=1400]: still going\n' "$c"
    printf 'paused [corr=%s] [at=1500]: waiting\n' "$c"
  } >> "$f"
  assert_fold "$f" "$expected" "working and paused lines with the same corr leave it open"
  printf 'captain-held [key=k] [corr=%s] [at=1600]: tracked elsewhere\n' "$c" >> "$f"
  assert_fold "$f" "$expected" "a keyed captain-held line with the same corr leaves it open"
  printf 'blocked [at=1000]: no corr\n' > "$dir/b.status"
  printf 'done [corr=%s] [at=1100]: finished\n' "$c" >> "$dir/b.status"
  assert_fold "$dir/b.status" "$(printf 'u-1000\tblocked\tno corr')" "a synthetic key without corr keeps today's behaviour"
  printf 'blocked [corr=%s] [key=k] [at=1000]: keyed ask\n' "$c" > "$dir/c.status"
  printf 'done [corr=%s] [at=1100]: finished\n' "$c" >> "$dir/c.status"
  assert_fold "$dir/c.status" "$(printf 'k\tblocked\tkeyed ask')" "a keyed decision is not closed by a same-corr done"
  pass "corr close leaves other-corr, working, paused, captain-held, corr-less and keyed entries alone"
}
FM_CLASSIFY_UNKEYED_CUTOVER=500 test_corr_close_negatives

# An unkeyed resolved with a corr closes every open unkeyed copy of that corr,
# as a same-corr done does; one with no corr still closes none of several.
test_unkeyed_corr_resolved_closes_every_copy() {
  local dir c=c9d9b505f8244bd0
  dir=$(case_dir unkeyed-corr-resolved-copies)
  {
    printf 'blocked [corr=%s] [at=1000]: ask\n' "$c"
    printf 'blocked [corr=%s] [at=1007]: ask again\n' "$c"
  } > "$dir/corr.status"
  assert_fold "$dir/corr.status" "$(printf 'u-1000-%s\tblocked\task\nu-1007-%s\tblocked\task again' "$c" "$c")" \
    "both unkeyed copies open"
  printf 'resolved [corr=%s] [at=1100]: answered\n' "$c" >> "$dir/corr.status"
  assert_fold "$dir/corr.status" "" "an unkeyed same-corr resolved closes both copies"
  assert_equals "resolved" "$(status_key_closing_verb "$dir/corr.status" "u-1000-$c")" "first copy reads resolved"
  assert_equals "resolved" "$(status_key_closing_verb "$dir/corr.status" "u-1007-$c")" "second copy reads resolved"
  {
    printf 'blocked [at=1000]: ask\n'
    printf 'blocked [at=1007]: ask again\n'
    printf 'resolved [at=1100]: answered\n'
  } > "$dir/nocorr.status"
  assert_fold "$dir/nocorr.status" "$(printf 'u-1000\tblocked\task\nu-1007\tblocked\task again')" \
    "an unkeyed resolved with no corr closes neither of two open entries"
  pass "an unkeyed same-corr resolved closes every copy; a corr-less one still needs a single open entry"
}
FM_CLASSIFY_UNKEYED_CUTOVER=500 test_unkeyed_corr_resolved_closes_every_copy

# Deep Thought's two real cases: same-second unkeyed asks, then corr-only
# resolutions. Each u-<epoch>-<corr> entry closes and reads as resolved.
test_same_second_corr_asks_close_by_corr_only_resolutions() {
  local dir f a=15e00346d8ea0f2d b=4e92380d5e45b0f1
  dir=$(case_dir unkeyed-corr-same-second)
  f="$dir/deepthought.status"
  {
    printf 'needs-decision [corr=%s] [at=1794227607]: PC-4636 ask\n' "$a"
    printf 'needs-decision [corr=%s] [at=1794227607]: PC-4647 ask\n' "$b"
  } > "$f"
  assert_fold "$f" "$(printf 'u-1794227607-%s\tneeds-decision\tPC-4636 ask\nu-1794227607-%s\tneeds-decision\tPC-4647 ask' "$a" "$b")" \
    "both same-second asks open"
  {
    printf 'resolved [corr=%s] [at=1794230232]: answered 4636\n' "$a"
    printf 'resolved [corr=%s] [at=1794230232]: answered 4647\n' "$b"
  } >> "$f"
  assert_fold "$f" "" "both corr-only resolutions close their entries"
  assert_equals "resolved" "$(status_key_closing_verb "$f" "u-1794227607-$a")" "first entry reads resolved"
  assert_equals "resolved" "$(status_key_closing_verb "$f" "u-1794227607-$b")" "second entry reads resolved"
  pass "Deep Thought's same-second corr asks both close, each reading resolved"
}
FM_CLASSIFY_UNKEYED_CUTOVER=500 test_same_second_corr_asks_close_by_corr_only_resolutions

# status_key_closing_verb names the verb of the same-corr line that closed an
# unkeyed entry: a keyed needs-decision or blocked, a done, or a resolved.
test_closing_verb_names_the_same_corr_closer() {
  local dir f c=c9d9b505f8244bd0 closer
  dir=$(case_dir unkeyed-corr-closing-verb)
  for closer in 'needs-decision [corr=%s] [key=k] [at=1100]: keyed' 'blocked [corr=%s] [key=k] [at=1100]: keyed' \
    'done [corr=%s] [at=1100]: finished' 'resolved [corr=%s] [at=1100]: answered'; do
    f="$dir/${closer%% *}.status"
    printf 'blocked [corr=%s] [at=1000]: ask\n' "$c" > "$f"
    assert_equals "blocked" "$(status_key_closing_verb "$f" "u-1000-$c")" "open entry reads as its opening verb"
    # shellcheck disable=SC2059
    printf "$closer\n" "$c" >> "$f"
    assert_equals "${closer%% *}" "$(status_key_closing_verb "$f" "u-1000-$c")" "closer ${closer%% *} is the closing verb"
  done
  pass "status_key_closing_verb returns the verb of the same-corr line that closed the entry"
}
FM_CLASSIFY_UNKEYED_CUTOVER=500 test_closing_verb_names_the_same_corr_closer

# status_key_closing_verb reads a synthetic unkeyed key the way the fold does:
# open while its ask is open, and the closing verb once it is closed.
test_closing_verb_reads_a_synthetic_unkeyed_key() {
  local dir
  dir=$(case_dir unkeyed-closing-verb)
  printf 'needs-decision [at=1000]: first ask\n' > "$dir/s.status"
  printf 'needs-decision [at=2000]: second ask\n' >> "$dir/s.status"
  assert_equals "needs-decision" "$(FM_CLASSIFY_UNKEYED_CUTOVER=500 status_key_closing_verb "$dir/s.status" u-1000)" \
    "an open synthetic key should read as its opening verb"
  printf 'captain-held [key=u-1000] [at=2100]: transferred\n' >> "$dir/s.status"
  assert_equals "captain-held" "$(FM_CLASSIFY_UNKEYED_CUTOVER=500 status_key_closing_verb "$dir/s.status" u-1000)" \
    "a transferred synthetic key should read as captain-held"
  pass "status_key_closing_verb reads a synthetic unkeyed key like the fold"
}
test_closing_verb_reads_a_synthetic_unkeyed_key

test_closing_verb_separates_resolution_from_durable_transfer() {
  local dir f
  dir=$(case_dir closing-verb)
  f="$dir/a.status"
  cat > "$f" <<'EOF'
working: started
needs-decision [key=route]: north or south
resolved [key=route]: answered: north
needs-decision [key=access]: open or restricted
captain-held [key=access]: tracked by sample-access-call
blocked [key=creds]: need the deploy token
done: everything else shipped
EOF
  [ "$(status_key_closing_verb "$f" route)" = resolved ] \
    || fail "a resolved key did not report the resolve verb: '$(status_key_closing_verb "$f" route)'"
  [ "$(status_key_closing_verb "$f" access)" = captain-held ] \
    || fail "a durable-transfer close reported the wrong verb: '$(status_key_closing_verb "$f" access)'"
  [ "$(status_key_closing_verb "$f" creds)" = blocked ] \
    || fail "a still-open key must report its opening verb: '$(status_key_closing_verb "$f" creds)'"
  [ -z "$(status_key_closing_verb "$f" never-mentioned)" ] \
    || fail "a key with no transition line reported a verb"
  [ -z "$(status_key_closing_verb "$dir/absent.status" route)" ] \
    || fail "an absent status file reported a verb"
  pass "status_key_closing_verb separates resolution, durable transfer, and still-open"
}

# The reported verb is the LAST transition, read through the same fold rule as
# everything else: the colon-first key position counts, a re-opened key reports
# open again, and a prose mention is never a transition.
test_closing_verb_tracks_the_last_transition_in_both_positions() {
  local dir f
  dir=$(case_dir closing-verb-last)
  f="$dir/a.status"
  cat > "$f" <<'EOF'
needs-decision: [key=route] colon-first open
resolved: [key=route] colon-first close
EOF
  [ "$(status_key_closing_verb "$f" route)" = resolved ] \
    || fail "a colon-first resolution was not seen: '$(status_key_closing_verb "$f" route)'"

  printf 'needs-decision [key=route]: re-opened after a bad answer\n' >> "$f"
  [ "$(status_key_closing_verb "$f" route)" = needs-decision ] \
    || fail "a re-opened key still reported closed: '$(status_key_closing_verb "$f" route)'"

  printf 'resolved [key=route]: answered: south after all\n' >> "$f"
  [ "$(status_key_closing_verb "$f" route)" = resolved ] \
    || fail "the last of several transitions was not reported: '$(status_key_closing_verb "$f" route)'"

  printf 'working: a later append that only mentions [key=route] as prose\n' >> "$f"
  [ "$(status_key_closing_verb "$f" route)" = resolved ] \
    || fail "a prose mention changed the reported verb: '$(status_key_closing_verb "$f" route)'"
  pass "status_key_closing_verb reports the last real transition, in either key position"
}

test_closing_verb_separates_resolution_from_durable_transfer
test_closing_verb_tracks_the_last_transition_in_both_positions

# The per-key read pre-selects candidate lines by their leading verb before the
# bash fold sees them, and the resolve/durable-transfer verbs are overridable, so
# an overridden verb buried behind unrelated history must still close its key.
test_closing_verb_honors_overridden_transition_verbs() {
  local dir f i
  dir=$(case_dir closing-verb-overrides)
  f="$dir/task.status"
  printf 'kind=ship\n' > "$dir/task.meta"
  printf 'blocked [key=route]: waiting\n' > "$f"
  for ((i = 0; i < 200; i++)); do
    printf 'note: routine reply\nworking: still going\nContinuation prose here.\n' >> "$f"
  done
  printf 'answered [key=route]: settled\n' >> "$f"
  [ "$(FM_CLASSIFY_RESOLVE_VERB=answered status_key_closing_verb "$f" route)" = answered ] \
    || fail "an overridden resolve verb stopped closing its key"
  [ "$(status_key_closing_verb "$f" route)" = blocked ] \
    || fail "without the override the same line must leave the key open"
  printf 'blocked [key=access]: waiting\nawaiting-captain [key=access]: handed off\n' >> "$f"
  [ "$(FM_CLASSIFY_CAPTAIN_HELD_VERB=awaiting-captain status_key_closing_verb "$f" access)" = awaiting-captain ] \
    || fail "an overridden durable-transfer verb stopped closing its key"
  pass "overridden resolve and durable-transfer verbs still close keys behind unrelated history"
}

test_closing_verb_filters_unrelated_history_without_subshell_growth() {
  local dir f want tag size i level small large
  dir=$(case_dir closing-verb-processes)
  f="$dir/task.status"
  printf 'kind=secondmate\n' > "$dir/task.meta"
  for want in route default; do
    tag="[key=$want]"
    [ "$want" != default ] || tag=''
    for size in 1 1000; do
      printf 'blocked corr=0123456789abcdef %s: waiting\n' "$tag" > "$f"
      for ((i = 0; i < size; i++)); do
        printf 'note: routine reply\nworking: mentions [key=%s] in prose\ndone: another task finished\nfailed: unrelated work\nPR ready https://example.com/pull/1\n\n' "$want" >> "$f"
        if [ "$want" != default ]; then
          printf 'blocked [key=other]: another question\nresolved [key=other]: answered\n' >> "$f"
        fi
      done
      printf 'resolved corr=0123456789abcdef: %s answered\nnote: cleanup complete\n' "$tag" >> "$f"
      : > "$dir/children-$size"
      (
        level=$BASH_SUBSHELL
        set -T
        trap 'if [ "$BASH_SUBSHELL" -gt "$level" ]; then printf x >> "$dir/children-$size"; fi' DEBUG
        status_key_closing_verb "$f" "$want" > "$dir/output"
      )
      [ "$(cat "$dir/output")" = resolved ] || fail "$want lost its resolution behind unrelated history"
    done
    small=$(wc -c < "$dir/children-1")
    large=$(wc -c < "$dir/children-1000")
    [ "$large" -le "$((small + 20))" ] || fail "$want launches subprocess work for unrelated history ($small -> $large)"
  done
  pass "per-key reads retain resolutions without subprocess work growing with unrelated history"
}

test_closing_verb_filter_preserves_terminal_chronology() {
  local dir f kind want tag terminal expected
  dir=$(case_dir closing-verb-terminals)
  f="$dir/task.status"
  for kind in ship scout secondmate; do
    printf 'kind=%s\n' "$kind" > "$dir/task.meta"
    for want in access default; do
      tag="[key=$want]"
      [ "$want" != default ] || tag=''
      for terminal in 'done' failed; do
        printf 'blocked %s: waiting\n' "$tag" > "$f"
        case "$terminal" in
          done) printf 'done: report saved\n' >> "$f" ;;
          failed) printf 'failed corr=0123456789abcdef [key=other]: task failed\n' >> "$f" ;;
        esac
        printf 'note: cleanup complete\n' >> "$f"
        expected=$terminal
        [ "$kind" != secondmate ] || expected=blocked
        [ "$(status_key_closing_verb "$f" "$want")" = "$expected" ] || fail "$kind/$want lost $terminal chronology"
        printf 'needs-decision: [key=%s] reopened\nnote: more cleanup\n' "$want" >> "$f"
        [ "$(status_key_closing_verb "$f" "$want")" = needs-decision ] || fail "$kind/$want lost a post-terminal reopening"
      done
    done
  done
  pass "per-key filtering retains ship/scout terminals, reopenings, and secondmate blockers"
}

test_closing_verb_filters_unrelated_history_without_subshell_growth
test_closing_verb_honors_overridden_transition_verbs
test_closing_verb_filter_preserves_terminal_chronology

test_bare_prose_cannot_impersonate_a_terminal_declaration() {
  local dir f kind word open
  dir=$(case_dir prose-terminal)
  open=$(printf 'route\tneeds-decision\tA or B?\n')
  for kind in ship scout; do
    for word in 'done' failed; do
      f="$dir/$kind-$word.status"
      printf 'kind=%s\n' "$kind" > "$dir/$kind-$word.meta"
      printf 'needs-decision [key=route]: A or B?\npaused: waiting on the vendor\nSteps remaining:\n %s\n' \
        "$word" > "$f"
      assert_fold "$f" "$open" "$kind: bare '$word' prose"
      [ "$(status_key_closing_verb "$f" route)" = needs-decision ] \
        || fail "$kind: bare '$word' prose closed a still-open key"
      f="$dir/$kind-$word-real.status"
      printf 'kind=%s\n' "$kind" > "$dir/$kind-$word-real.meta"
      printf 'needs-decision [key=route]: A or B?\n%s: real outcome\n' "$word" > "$f"
      assert_fold "$f" '' "$kind: genuine $word supersedes"
      [ "$(status_key_closing_verb "$f" route)" = "$word" ] \
        || fail "$kind: genuine $word no longer supersedes the open key"
    done
  done
  pass "prose without a colon cannot impersonate a ship or scout terminal declaration"
}

test_bare_prose_cannot_impersonate_a_terminal_declaration

test_bare_prose_cannot_open_or_close_a_decision() {
  local dir f word blocked
  dir=$(case_dir prose-decision)
  blocked=$(printf 'default\tblocked\tneed release access\n')
  for word in blocked needs-decision resolved; do
    f="$dir/open-$word.status"
    printf 'kind=ship\n' > "$dir/open-$word.meta"
    printf 'working: investigating the deploy\nOptions considered:\n %s\n' "$word" > "$f"
    assert_fold "$f" '' "bare '$word' prose opened a decision"

    f="$dir/close-$word.status"
    printf 'kind=ship\n' > "$dir/close-$word.meta"
    printf 'blocked: need release access\nSteps remaining:\n %s\n' "$word" > "$f"
    assert_fold "$f" "$blocked" "bare '$word' prose moved an open decision"
  done

  f="$dir/keyed-colonless.status"
  printf 'kind=ship\n' > "$dir/keyed-colonless.meta"
  printf 'blocked [key=access]\n' > "$f"
  assert_fold "$f" "$(printf 'access\tblocked\tblocked [key=access]\n')" \
    "a keyed colonless line stopped opening its key"
  printf 'resolved [key=access]\n' >> "$f"
  assert_fold "$f" '' "a keyed colonless line stopped closing its key"

  f="$dir/real-resolution.status"
  printf 'kind=ship\n' > "$dir/real-resolution.meta"
  printf 'blocked: need release access\nresolved: access granted\n' > "$f"
  assert_fold "$f" '' "a genuine resolution stopped closing its decision"
  pass "only a colon-bearing or keyed line is a decision transition in the fold"
}

# A stated [key=default] is the shared decision bucket --resolve-key default
# writes. It must keep closing a keyless decision, and it must not cancel a
# keyless live wait that only prints as default. A worker's own keyless
# resolved: still retracts that wait, and neither form closes a differently
# keyed wait.
test_keyless_wait_survives_stated_default_retraction() {
  local dir f
  dir=$(case_dir keyless-wait)
  f="$dir/live.status"
  printf 'needs-decision: which color\n' > "$f"
  printf 'paused: waiting on the vendor release\n' >> "$f"
  assert_fold "$f" "$(printf 'default\tneeds-decision\twhich color\n')" \
    "keyless decision stays open beside the wait"
  [ "$(status_open_activities "$f")" = "$(printf 'default\tpaused\twaiting on the vendor release\n')" ] \
    || fail "keyless pause did not open as its own default phase: '$(status_open_activities "$f")'"

  printf 'resolved [key=default]: answered: blue\n' >> "$f"
  assert_fold "$f" "" "stated default retraction closes the keyless decision"
  [ "$(status_open_activities "$f")" = "$(printf 'default\tpaused\twaiting on the vendor release\n')" ] \
    || fail "stated default retraction cancelled the unrelated keyless wait: '$(status_open_activities "$f")'"

  printf 'paused: waiting on the vendor release\nresolved: [key=default] answered: blue\n' \
    > "$dir/colon-first.status"
  [ "$(status_open_activities "$dir/colon-first.status")" = "$(printf 'default\tpaused\twaiting on the vendor release\n')" ] \
    || fail "a colon-first stated default retraction cancelled the keyless wait: '$(status_open_activities "$dir/colon-first.status")'"

  printf 'paused: waiting on the vendor release\n' > "$dir/self.status"
  printf 'resolved: the vendor shipped\n' >> "$dir/self.status"
  [ -z "$(status_open_activities "$dir/self.status")" ] \
    || fail "a keyless self-retraction left the keyless wait open: '$(status_open_activities "$dir/self.status")'"

  printf 'paused [key=legal]: awaiting counsel\n' > "$dir/keyed.status"
  printf 'resolved [key=default]: answered: blue\n' >> "$dir/keyed.status"
  printf 'resolved: unrelated keyless close\n' >> "$dir/keyed.status"
  [ "$(status_open_activities "$dir/keyed.status")" = "$(printf 'legal\tpaused\tawaiting counsel\n')" ] \
    || fail "a default or keyless retraction closed a keyed wait: '$(status_open_activities "$dir/keyed.status")'"

  printf 'paused [key=default]: named default wait\n' > "$dir/stated.status"
  printf 'resolved [key=default]: that wait cleared\n' >> "$dir/stated.status"
  [ -z "$(status_open_activities "$dir/stated.status")" ] \
    || fail "a stated default retraction did not close the stated default wait"

  printf 'working: legacy start\ndone: legacy completion\n' > "$dir/legacy.status"
  [ -z "$(status_open_activities "$dir/legacy.status")" ] \
    || fail "a keyless terminal stopped superseding the keyless working phase"

  printf 'paused: waiting on the vendor release\nneeds-decision [key=default]: which color\n' \
    > "$dir/stated-open.status"
  [ "$(status_open_activities "$dir/stated-open.status")" = "$(printf 'default\tpaused\twaiting on the vendor release\n')" ] \
    || fail "a stated default decision cancelled the keyless wait: '$(status_open_activities "$dir/stated-open.status")'"
  pass "a stated default retraction closes its decision and leaves an unrelated keyless wait standing"
}

# The supervisors' declared-wait read keeps a pause standing behind answers
# for other keys even when those answers outrun the bounded tail window, and a
# resolved line for the pause's own key still retracts it from there.
test_declared_wait_survives_answers_past_the_event_window() {
  local dir f i
  dir=$(case_dir declared-wait-window)
  f="$dir/answered.status"
  printf 'needs-decision: which color\npaused: waiting on the vendor release\n' > "$f"
  i=0
  while [ "$i" -le "$FM_CLASSIFY_EVENT_WINDOW_LINES" ]; do
    printf 'resolved [key=q%s]: answered\n' "$i" >> "$f"
    i=$((i + 1))
  done
  printf 'resolved [key=default]: answered: blue\n' >> "$f"
  [ "$(status_declared_wait_line "$f")" = 'paused: waiting on the vendor release' ] \
    || fail "answers past the event window cancelled the wait: '$(status_declared_wait_line "$f")'"
  printf 'resolved: the vendor shipped\n' >> "$f"
  [ -z "$(status_declared_wait_line "$f")" ] \
    || fail "the worker's own keyless resolved line did not retract the wait past the window"
  pass "a declared wait outlives answers for other keys beyond the event window, and its own resolved line retracts it"
}

test_keyless_wait_survives_stated_default_retraction
test_declared_wait_survives_answers_past_the_event_window
test_bare_prose_cannot_open_or_close_a_decision

# status_event_recorded is an idempotent retry check: a stamped retry matches,
# and no later resolved line - for another key, outside the reserved-key
# vocabulary, or the real close of that key - makes a recorded line new again.
# The same holds for a note and a done line.
test_recorded_line_stays_recorded_across_a_resolve() {
  local dir f line
  dir=$(case_dir episode)
  f="$dir/task.status"
  line='blocked [key=pending-reply-abc]: pending-reply-delivery-unknown: task=mate pending-reply-id=abc request=wake'
  printf '%s\n' "$line" > "$f"
  status_event_recorded "$f" "$line" \
    || fail "the open blocker was not recorded"
  status_event_recorded "$f" \
    "blocked [key=pending-reply-abc] [at=1700000000]: pending-reply-delivery-unknown: task=mate pending-reply-id=abc request=wake" \
    || fail "a stamp made the recorded blocker look new"
  printf '%s\n' 'resolved [key=other]: answered elsewhere' >> "$f"
  status_event_recorded "$f" "$line" \
    || fail "another key's resolve made the blocker look new"
  printf '%s\n' 'resolved [key=pending-reply-abc]: answered: not this library' >> "$f"
  status_event_recorded "$f" "$line" \
    || fail "a reserved-key resolve outside the vocabulary made the blocker look new"
  printf '%s\n' 'resolved [key=pending-reply-abc] [at=1700000001]: pending-reply-resolved: task=mate pending-reply-id=abc via=operator-resolve-key dismiss' >> "$f"
  [ -z "$(status_open_decisions "$f")" ] \
    || fail "the resolve did not close the decision: $(status_open_decisions "$f")"
  status_event_recorded "$f" "$line" \
    || fail "the resolve of its own key made the blocker look new"
  printf '%s\n' 'note: remote document did not transfer for ios: data/reply/missing.md - absent' \
    > "$dir/note.status"
  printf '%s\n' 'resolved: closed the default decision' >> "$dir/note.status"
  status_event_recorded "$dir/note.status" \
    'note: remote document did not transfer for ios: data/reply/missing.md - absent' \
    || fail "a resolve made a note look new"
  printf '%s\n' 'done [corr=abcd]: shipped' > "$dir/done.status"
  printf '%s\n' 'resolved [key=default]: closed' >> "$dir/done.status"
  status_event_recorded "$dir/done.status" 'done [corr=abcd]: shipped' \
    || fail "a resolve made a done line look new"
  pass "a recorded line stays recorded across a later resolve"
}

test_recorded_line_stays_recorded_across_a_resolve

# Frozen before the single-pass implementation, including every checkpoint so
# later closes cannot hide a difference in an earlier open set. Every prefix
# ends without a newline to cover a final unterminated declaration too.
# Quote snapshots to preserve whitespace in the fixture; a sentinel preserves
# trailing newlines across command substitution. <SP> encodes an input space.
test_whole_fold_matches_captured_stream() {
  local dir kind line
  dir=$(case_dir captured-stream)
  {
    for kind in unknown ship scout secondmate; do
      : > "$dir/$kind.status"
      while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
          '=== '*)
            printf '%s (%s)\n' "$line" "$kind"
            printf '%q\n' "$(status_open_decisions "$dir/$kind.status" "$kind"; printf .)"
            ;;
          *) printf '\n%s' "${line//'<SP>'/' '}" >> "$dir/$kind.status" ;;
        esac
      done < "$ROOT/tests/fixtures/decision-fold.log"
      printf '=== final (%s)\n' "$kind"
      printf '%q\n' "$(status_open_decisions "$dir/$kind.status" "$kind"; printf .)"
    done
  } > "$dir/actual"
  cmp "$ROOT/tests/fixtures/decision-fold.expected" "$dir/actual" \
    || fail "whole-file fold changed the captured stream bytes"
  pass "whole-file fold matches pre-optimization bytes at every corpus checkpoint"
}

test_status_line_cause() {
  local line want
  while IFS='|' read -r want line; do
    assert_equals "$want" "$(status_line_cause "$line")" "cause of: $line"
  done <<'CASES'
sudo|blocked [at=1790000000] [cause=sudo]: needs root
policy|needs-decision [cause=policy] [key=k] [at=1790000000]: rule
unstated|needs-decision: [key=k] [cause=decision] after the colon is prose
unstated|needs-decision: [cause=decision] a note-head tag is prose
tool|blocked [at=10:30] [cause=tool]: readable stamp keeps its colon out of the head
external|blocked corr=0123456789abcdef [cause=external]: waiting on a service
unstated|blocked [at=1790000000]: no cause tag
unstated|blocked [at=1790000000] [cause=whatever]: unknown value
unstated|blocked [at=1790000000] [cause=]: empty value
unstated|blocked without any colon
CASES
  assert_equals "needs-decision" "$(status_line_verb 'needs-decision [at=1] [cause=policy] [key=k]: x')" \
    "a cause tag does not change the verb"
  assert_equals "k" "$(_fm_decision_key 'needs-decision [cause=policy] [key=k]: x')" "a cause tag does not change the key"
  pass "status_line_cause reads the stated cause and falls back to unstated"
}

test_status_line_dep() {
  local line want got
  while IFS='|' read -r want line; do
    got=$(status_line_dep "$line" && printf '\t%s' "$(status_dep_pr_url "$(status_line_dep "$line")" || printf none)") || got=none
    assert_equals "$want" "$got" "dependency of: $line"
  done <<'CASES'
pr/o/r/12	https://github.com/o/r/pull/12|needs-decision [at=1790000000] [cause=external] [key=k] [dep=pr/o/r/12]: handed to another home
pr/lstutzman/fleet-app/131	https://github.com/lstutzman/fleet-app/pull/131|blocked [dep=pr/lstutzman/fleet-app/131] [key=k]: tag order is free
pr/o/r/12	https://github.com/o/r/pull/12|paused [at=10:30] [dep=pr/o/r/12]: readable stamp keeps its colon out of the head
mate/navigator	none|blocked [dep=mate/navigator] [key=k]: another kind parses but names no PR
pr/o/r	none|blocked [dep=pr/o/r] [key=k]: a PR dependency needs a number
pr/o/r/x	none|blocked [dep=pr/o/r/x] [key=k]: a PR number is digits only
none|needs-decision: [dep=pr/o/r/12] [key=k] a note-head tag is prose
none|blocked [dep=nokind] [key=k]: no kind separator
none|blocked [dep=pr//12] [key=k]: empty part
none|blocked [dep=/pr/o/r/12] [key=k]: leading separator
none|blocked [dep=pr/o/r/12/] [key=k]: trailing separator
none|blocked [dep=] [key=k]: empty value
none|blocked [at=1790000000] [key=k]: no dependency tag
none|blocked without any colon
CASES
  assert_equals "blocked" "$(status_line_verb 'blocked [at=1] [dep=pr/o/r/1] [key=k]: x')" \
    "a dependency tag does not change the verb"
  assert_equals "k" "$(_fm_decision_key 'blocked [dep=pr/o/r/1] [key=k]: x')" "a dependency tag does not change the key"
  assert_equals "external" "$(status_line_cause 'blocked [cause=external] [dep=pr/o/r/1] [key=k]: x')" \
    "a dependency tag does not change the cause"
  pass "status_line_dep reads a named dependency and status_dep_pr_url its pull request"
}

# The per-line note-head drop forks and scans the whole open set, so the fold
# runs it only when some open note can name the line's key. Count calls by
# shadowing the function after saving the real one.
test_noted_key_drop_runs_only_when_a_note_names_the_key() {
  local dir opener calls
  dir=$(case_dir drop-prefilter)
  calls="$dir/calls"
  : > "$calls"
  eval "_fm_noted_key_drop_real() $(declare -f _fm_noted_key_drop | tail -n +2)"
  # shellcheck disable=SC2329 # the sourced fold calls this shadow
  _fm_noted_key_drop() { printf 'x\n' >> "$calls"; _fm_noted_key_drop_real "$@"; }

  opener='needs-decision [corr=b43c750e736da8fc] [at=1794922660]: [cause=decision] [key=named-key] pick'
  # An empty file leaves a current cursor, so the appended lines fold per line;
  # a rebuild from byte 0 is one awk pass and never calls the shadowed function.
  : > "$dir/none.status"
  status_open_decisions_incremental "$dir/none.status" > /dev/null
  printf '%s\nblocked [at=1794922661] [key=other-key]: unrelated\n' "$opener" >> "$dir/none.status"
  status_open_decisions_incremental "$dir/none.status" > /dev/null
  [ "$(wc -l < "$calls")" -eq 0 ] \
    || fail "_fm_noted_key_drop ran for a keyed line no open note names"

  : > "$calls"
  : > "$dir/named.status"
  status_open_decisions_incremental "$dir/named.status" > /dev/null
  printf '%s\nresolved [at=1794922661] [key=named-key]: answered\n' "$opener" >> "$dir/named.status"
  assert_fold "$dir/named.status" '' "named key still closes its unkeyed ask"
  [ "$(wc -l < "$calls")" -ge 1 ] \
    || fail "_fm_noted_key_drop was skipped although an open note names the key"

  unset -f _fm_noted_key_drop
  eval "_fm_noted_key_drop() $(declare -f _fm_noted_key_drop_real | tail -n +2)"
  unset -f _fm_noted_key_drop_real
  pass "the note-head drop runs only when an open note names the key"
}

# The rebuild path: a missing or version-mismatched cursor refolds the file from
# byte 0. The per-line fold is the reference: fold every line with it and demand
# the same open set and the same cursor bytes the rebuild writes, at every
# corpus checkpoint and for every task kind.
_rebuild_reference() {  # <status-file> <kind> [timed] -> the per-line fold's open set
  local f=$1 kind=$2 timed=${3:-} line open='' resolve held
  resolve=${FM_CLASSIFY_RESOLVE_VERB:-$FM_CLASSIFY_RESOLVE_VERB_DEFAULT}
  held=${FM_CLASSIFY_CAPTAIN_HELD_VERB:-$FM_CLASSIFY_CAPTAIN_HELD_VERB_DEFAULT}
  while IFS= read -r line || [ -n "$line" ]; do
    open=$(_fm_decision_fold_line "$open" "$line" "$resolve" "$held" "$kind" "$timed")
  done < "$f"
  printf '%s' "$open"
}

_rebuild_expected_cursor() {  # <status-file> <kind> <open-set> [timed]
  local suffix=''
  [ "${4:-}" != timed ] || suffix=:timed3
  _fm_status_read_ident_size "$1" || return 1
  printf 'version=%s:%s%s\noffset=%s\nident=%s\n%s' \
    "$FM_OPEN_DECISIONS_FOLD_VERSION" "$2" "$suffix" "$_FM_STAT_SIZE" "$_FM_STAT_IDENTITY" "$3"
}

# Lines the captured corpus lacks but the timed view reads: deferral dates,
# well-formed, malformed and repeated, and republishes that keep or lose the
# open row's first time.
_rebuild_timed_corpus() {  # <file>
  cat > "$1" <<'LOG'
needs-decision [key=hold-a] [until=2026-12-01] [at=1794000000]: defer this
blocked [key=hold-b] [until=2026-13-99x] [at=1794000001]: malformed date
needs-decision [key=hold-c] [until=2026-12-01] [until=2026-12-02] [at=1794000002]: repeated date
needs-decision [key=hold-d] [until=2026-12-01 [at=1794000003]: unterminated
=== deferral dates
needs-decision [key=hold-a] [until=2027-01-15] [at=1794000100]: defer this
blocked [key=hold-b] [at=1794000101]: a changed note
needs-decision [key=hold-c] [at=1794000102]: repeated date
blocked [key=hold-d] [at=1794000103]: unterminated
needs-decision [key=fresh] [at=1794000200]: no earlier row
needs-decision [key=fresh]: an unstamped republish
needs-decision [key=fresh] [at=1794000201]: an unstamped republish
=== republishes
resolved [key=hold-a]: answered
needs-decision [key=hold-a] [at=1794000300]: defer this
needs-decision [at=1794000301]: unkeyed ask
needs-decision [key=trail] [at=1794000400]: tab<TAB>
needs-decision [key=trail] [at=1794000401]: tab<TAB>
=== reopen and unkeyed
LOG
}

_rebuild_corpus_check() {  # <dir> <corpus> <view> -> checkpoints checked on stdout
  local dir=$1 corpus=$2 timed=$3 kind line n=0 mode f st cf want got open
  for kind in unknown ship scout secondmate; do
    f="$dir/prefix-$kind"
    : > "$f"
    while IFS= read -r line || [ -n "$line" ]; do
      case "$line" in
        '=== '*) ;;
        *) line=${line//'<SP>'/' '}; printf '\n%s' "${line//'<TAB>'/$'\t'}" >> "$f"; continue ;;
      esac
      for mode in missing mismatched; do
        n=$((n + 1))
        st="$dir/$kind-$n.status"
        # The task kind lives in the sibling .meta; no .meta reads as unknown.
        [ "$kind" = unknown ] || printf 'kind=%s\n' "$kind" > "${st%.status}.meta"
        cp "$f" "$st"
        cf=$(_fm_open_decisions_cursor_path "$st")
        [ "$timed" != timed ] || cf="$cf.timed"
        if [ "$mode" = mismatched ]; then
          printf 'version=0:%s\noffset=1\nident=stale\nphantom\tblocked\tnot real' "$kind" > "$cf"
        fi
        open=$(_rebuild_reference "$st" "$kind" "$timed")
        got=$(status_open_decisions_incremental "$st" '' "$timed")
        [ "$got" = "$open" ] \
          || fail "$timed $kind $mode checkpoint $n: rebuild open set differs: got '$got' want '$open'"
        want=$(_rebuild_expected_cursor "$st" "$kind" "$open" "$timed"; printf .)
        got=$(LC_ALL=C command cat "$cf"; printf .)
        [ "$got" = "$want" ] \
          || fail "$timed $kind $mode checkpoint $n: rebuilt cursor bytes differ: got '$got' want '$want'"
      done
    done < "$corpus"
  done
  printf '%s' "$n"
}

test_rebuild_matches_the_per_line_fold_over_the_corpus() {
  local dir n
  dir=$(case_dir rebuild-corpus)
  n=$(_rebuild_corpus_check "$dir" "$ROOT/tests/fixtures/decision-fold.log" '') || exit 1
  pass "a missing or version-mismatched cursor rebuilds to the per-line open set and cursor bytes ($n checkpoints)"
}

test_timed_rebuild_matches_the_per_line_timed_fold() {
  local dir n m
  dir=$(case_dir rebuild-corpus-timed)
  mkdir -p "$dir/golden" "$dir/extra"
  n=$(_rebuild_corpus_check "$dir/golden" "$ROOT/tests/fixtures/decision-fold.log" timed) || exit 1
  _rebuild_timed_corpus "$dir/timed.log"
  m=$(_rebuild_corpus_check "$dir/extra" "$dir/timed.log" timed) || exit 1
  # The supplement must reach the rows it was written for, or it proves nothing.
  case "$(_rebuild_reference "$dir/extra/prefix-unknown" unknown timed)" in
    *$'hold-a\tneeds-decision\t1794000300\t-\t'*) ;;
    *) fail "the timed supplement no longer reopens hold-a with its own time" ;;
  esac
  case "$(_rebuild_reference "$dir/extra/prefix-unknown" unknown timed)" in
    *$'hold-c\tneeds-decision\t1794000002\t-\trepeated date'*) ;;
    *) fail "the timed supplement no longer keeps a republished row's first time" ;;
  esac
  pass "a timed rebuild matches the per-line timed fold's rows and cursor bytes ($n golden and $m supplement checkpoints)"
}

# Count calls, never time: a rebuild runs the per-line fold zero times, and the
# appends after it run it once per new line, so the counter is known to count.
test_rebuild_runs_the_per_line_fold_zero_times() {
  local dir f counts line
  dir=$(case_dir rebuild-zero-calls)
  f="$dir/t.status"
  counts="$dir/fold-calls"
  : > "$counts"
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in '=== '*) ;; *) printf '\n%s' "${line//'<SP>'/' '}" >> "$f" ;; esac
  done < "$ROOT/tests/fixtures/decision-fold.log"
  (
    eval "_fm_orig_$(declare -f _fm_decision_fold_line)"
    _fm_decision_fold_line() { echo call >> "$counts"; _fm_orig__fm_decision_fold_line "$@"; }
    status_open_decisions_incremental "$f" > "$dir/rebuilt"
    [ ! -s "$counts" ] || fail "the rebuild ran the per-line fold $(wc -l < "$counts") times"
    printf '%s\n' 'needs-decision [key=late]: one' 'working: two' >> "$f"
    status_open_decisions_incremental "$f" > "$dir/appended"
    [ "$(wc -l < "$counts")" -eq 2 ] \
      || fail "the incremental path should run the per-line fold once per appended line, ran $(wc -l < "$counts")"
    # A version-mismatched cursor rebuilds again with no further per-line calls.
    printf 'version=0:unknown\noffset=1\nident=stale\n' > "$(_fm_open_decisions_cursor_path "$f")"
    : > "$counts"
    status_open_decisions_incremental "$f" > "$dir/rebuilt-again"
    [ ! -s "$counts" ] || fail "the second rebuild ran the per-line fold $(wc -l < "$counts") times"
    status_open_decisions_incremental "$f" '' timed > "$dir/timed"
    [ -s "$dir/timed" ] || fail "the timed rebuild folded nothing"
    [ ! -s "$counts" ] || fail "the timed rebuild ran the per-line fold $(wc -l < "$counts") times"
  ) || exit 1
  [ "$(status_open_decisions "$f")" = "$(LC_ALL=C command cat "$dir/rebuilt-again")" ] \
    || fail "the rebuilt set differs from the whole-file fold"
  pass "a rebuild runs the per-line fold zero times and the incremental path runs it per appended line"
}

# A rebuild has no trusted set to fall back on, so a failed fold or read must
# fail the call; reporting an empty set as complete would drop the task's asks.
test_failed_rebuild_never_reports_an_empty_set_as_complete() {
  local dir f rc out view reader
  dir=$(case_dir rebuild-failure)
  f="$dir/t.status"
  printf 'needs-decision [key=keep] [at=1794000000]: still open\n' > "$f"
  for view in '' timed; do
    out=$(
      status_open_decisions() { return 1; }
      status_open_decisions_incremental "$f" '' "$view"
    ); rc=$?
    [ "$rc" -ne 0 ] && [ "$rc" -ne 3 ] || fail "${view:-plain} view: a failed rebuild fold returned $rc"
    [ -z "$out" ] || fail "${view:-plain} view: a failed rebuild fold printed '$out'"
    [ ! -e "$(_fm_open_decisions_cursor_path "$f")" ] && [ ! -e "$(_fm_open_decisions_cursor_path "$f").timed" ] \
      || fail "${view:-plain} view: a failed rebuild fold wrote a cursor"
  done
  reader="$dir/fail-reader"
  printf '#!/usr/bin/env bash\nexit 1\n' > "$reader"; chmod +x "$reader"
  FM_STATUS_SPAN_READER="$reader" status_open_decisions_incremental "$f" > /dev/null; rc=$?
  [ "$rc" -ne 0 ] && [ "$rc" -ne 3 ] || fail "a failed rebuild read returned $rc"
  [ "$(status_open_decisions_incremental "$f" '' timed | cut -f1,3)" = $'keep\t1794000000' ] \
    || fail "the timed view did not rebuild once the fold could run"
  pass "a rebuild whose fold or read fails returns an error instead of an empty complete set"
}

test_whole_fold_ten_thousand_lines() {
  local dir started elapsed
  dir=$(case_dir ten-thousand)
  awk 'BEGIN {
    for (i = 1; i <= 10000; i++) {
      if (i % 4 == 0) print "blocked [at=1792000000] [key=perf]: repeated blocker"
      else if (i % 4 == 1) print "resolved [key=perf]: answered"
      else print "working [at=1792000000]: ordinary progress"
    }
  }' > "$dir/large.status"
  cat > "$dir/fold.sh" <<'SH'
. "$1"
status_open_decisions "$2"
SH
  started=$SECONDS
  fm_run_timed 5 bash "$dir/fold.sh" \
    "$ROOT/bin/fm-classify-lib.sh" "$dir/large.status" > "$dir/actual" \
    || fail "10,000-line fold exceeded its five-second budget or failed"
  elapsed=$((SECONDS - started))
  printf 'perf\tblocked\trepeated blocker' > "$dir/expected"
  cmp "$dir/expected" "$dir/actual" \
    || fail "10,000-line fold lost the final blocker"
  pass "10,000-line whole-file fold completed within five seconds (${elapsed}s)"
}

# The fold's cost must track the log, not the log times the open set: a task
# with thousands of decisions open at once, each ask or close carrying a
# correlation id, once rescanned every open record for every such line.
test_whole_fold_cost_does_not_grow_with_open_decisions() {
  local dir
  dir=$(case_dir open-set-scale)
  cat > "$dir/fold.sh" <<'SH'
. "$1"
status_open_decisions "$2" secondmate
SH
  # 20,000 keyed asks, each stamped with its own correlation id, then the
  # odd-numbered ones answered by key under that id: 10,000 stay open.
  awk 'BEGIN {
    for (i = 1; i <= 20000; i++)
      printf "needs-decision [at=1792000000] [key=k%d] corr=%016x: ask %d\n", i, i, i
    for (i = 1; i <= 20000; i += 2)
      printf "resolved [key=k%d] corr=%016x: answered\n", i, i
  }' > "$dir/keyed.status"
  fm_run_timed 5 bash "$dir/fold.sh" "$ROOT/bin/fm-classify-lib.sh" "$dir/keyed.status" > "$dir/keyed.actual" \
    || fail "20,000-ask keyed fold exceeded its five-second budget or failed"
  [ "$(wc -l < "$dir/keyed.actual")" -eq 9999 ] \
    || fail "keyed fold did not leave 10,000 decisions open"
  [ "$(head -n 1 "$dir/keyed.actual")" = "$(printf 'k2\tneeds-decision\task 2')" ] \
    || fail "keyed fold lost the first surviving ask"
  [ "$(tail -n 1 "$dir/keyed.actual")" = "$(printf 'k20000\tneeds-decision\task 20000')" ] \
    || fail "keyed fold lost the last ask"

  # 10,000 unkeyed asks that each open a synthetic key, then every one but the
  # last closed by an unkeyed answer carrying its correlation id.
  awk 'BEGIN {
    for (i = 1; i <= 10000; i++)
      printf "needs-decision [at=%d] corr=%016x: ask %d\n", 1792000000 + i, i, i
    for (i = 1; i < 10000; i++)
      printf "resolved [at=%d] corr=%016x: answered\n", 1793000000 + i, i
  }' > "$dir/synthetic.status"
  fm_run_timed 5 bash "$dir/fold.sh" "$ROOT/bin/fm-classify-lib.sh" "$dir/synthetic.status" > "$dir/synthetic.actual" \
    || fail "10,000-ask synthetic fold exceeded its five-second budget or failed"
  [ "$(cat "$dir/synthetic.actual")" = "$(printf 'u-1792010000-0000000000002710\tneeds-decision\task 10000')" ] \
    || fail "synthetic fold did not leave exactly the last ask open"
  pass "folding 20,000 keyed and 10,000 synthetic correlated asks stays within the time budget"
}

test_rebuild_matches_the_per_line_fold_over_the_corpus
test_timed_rebuild_matches_the_per_line_timed_fold
test_rebuild_runs_the_per_line_fold_zero_times
test_failed_rebuild_never_reports_an_empty_set_as_complete
test_whole_fold_ten_thousand_lines
test_whole_fold_cost_does_not_grow_with_open_decisions
test_noted_key_drop_runs_only_when_a_note_names_the_key
test_whole_fold_matches_captured_stream
test_status_line_cause
test_status_line_dep

# status_key_close_record: the first close of a key is authoritative. A later
# resolved line for the already closed key is a note, never a replacement, so a
# worker's "Lee answered" behind fm-send's "answered: by=firstmate" cannot
# change who answered. A reopen starts a new episode. The open fold is unchanged.
test_first_close_wins_and_a_second_close_is_a_note() {
  local dir f want
  dir=$(case_dir first-close-wins)
  f="$dir/a.status"
  printf 'needs-decision [key=k] [at=1000]: ask\n' > "$f"
  assert_equals "" "$(status_key_close_record "$f" k)" "an open key has no close record"
  printf 'resolved [key=k] [at=1100]: answered: by=firstmate: use REST\n' >> "$f"
  assert_equals "$(printf 'close\tresolved\tanswered: by=firstmate: use REST')" "$(status_key_close_record "$f" k)" \
    "the first close is the record"
  printf 'resolved [key=k] [at=1200]: Lee answered\n' >> "$f"
  want=$(printf 'close\tresolved\tanswered: by=firstmate: use REST\nnote\tresolved\tLee answered')
  assert_equals "$want" "$(status_key_close_record "$f" k)" "a second close is folded as a note, the close keeps its answerer"
  assert_equals "resolved" "$(status_key_closing_verb "$f" k)" "closing verb is unchanged"
  assert_fold "$f" "" "the second close leaves the key closed"
  printf 'resolved [key=other] [at=1300]: unrelated\n' >> "$f"
  assert_equals "$want" "$(status_key_close_record "$f" k)" "another key's resolved line is not a note on k"
  pass "first close wins; a later resolved line for a closed key is a note"
}

test_reopen_then_close_starts_a_new_episode() {
  local dir f
  dir=$(case_dir reopen-close)
  f="$dir/b.status"
  {
    printf 'needs-decision [key=k] [at=1000]: ask\n'
    printf 'resolved [key=k] [at=1100]: answered: by=firstmate: first\n'
    printf 'resolved [key=k] [at=1150]: stray\n'
    printf 'needs-decision [key=k] [at=1200]: ask again\n'
  } > "$f"
  assert_equals "" "$(status_key_close_record "$f" k)" "a reopened key has no close record"
  assert_fold "$f" "$(printf 'k\tneeds-decision\task again')" "reopened key is open"
  printf 'resolved [key=k] [at=1300]: answered: by=captain-relay: second\n' >> "$f"
  assert_equals "$(printf 'close\tresolved\tanswered: by=captain-relay: second')" "$(status_key_close_record "$f" k)" \
    "the reopen's own close is the record, earlier notes dropped"
  assert_fold "$f" "" "reopen then close closes the key"
  assert_equals "" "$(status_key_close_record "$dir/missing.status" k)" "a missing file has no record"
  pass "needs-decision, resolved, needs-decision, resolved on one key behaves as before"
}

test_first_close_wins_and_a_second_close_is_a_note
test_reopen_then_close_starts_a_new_episode

# The brief tells a ship or scout worker that its own done or failed closes every
# decision still open on the task; a secondmate's terminal line closes none.
test_ship_and_scout_terminal_closes_open_decisions() {
  local dir f kind term
  dir=$(case_dir ship-terminal-close)
  f="$dir/t.status"
  printf 'needs-decision [key=k]: q\n' > "$f"
  assert_equals "$(printf 'k\tneeds-decision\tq')" "$(status_open_decisions "$f" ship)" "the ask alone is open"
  for kind in ship scout; do
    for term in 'done' 'failed'; do
      printf 'needs-decision [key=k]: q\n%s: finished\n' "$term" > "$f"
      assert_equals "" "$(status_open_decisions "$f" "$kind")" "a $term closes the open decision on a $kind"
    done
  done
  printf 'needs-decision [key=k]: q\ndone: finished\n' > "$f"
  assert_equals "$(printf 'k\tneeds-decision\tq')" "$(status_open_decisions "$f" secondmate)" \
    "a secondmate done leaves the decision open"
  printf 'needs-decision [key=k]: q\nworking: more\n' > "$f"
  assert_equals "$(printf 'k\tneeds-decision\tq')" "$(status_open_decisions "$f" ship)" "a working line closes nothing"
  pass "a ship or scout done or failed closes every open decision; working and a secondmate done do not"
}
test_ship_and_scout_terminal_closes_open_decisions
