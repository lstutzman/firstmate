#!/usr/bin/env bash
# End-to-end tests for deadline-aware captain calls (`hold --cutoff`,
# `--release-blocking`, `page`, `cutoffs-due`) and their wake-drain and
# supervise-daemon readers. The push channel is always the FM_WEDGE_ALARM_EXEC
# recorder below: no test can page the captain. Shared fixtures live in
# tests/captain-hold-helpers.sh.
set -u

# shellcheck source=tests/lib.sh
# shellcheck disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=bin/fm-timeout-lib.sh
. "$ROOT/bin/fm-timeout-lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-captain-hold-cutoff)
TASKS_AXI_BIN=$(command -v tasks-axi || true)

command -v jq >/dev/null 2>&1 || { echo "skip: jq not found"; exit 0; }
command -v tasks-axi >/dev/null 2>&1 || { echo "skip: tasks-axi not found"; exit 0; }

# shellcheck source=tests/captain-hold-helpers.sh
. "$(dirname "${BASH_SOURCE[0]}")/captain-hold-helpers.sh"

HOLD_AT=2026-12-17T12:00:00Z
CUTOFF_AT=2026-12-17T15:00:00Z
REASON="Choose 1) ship the release or 2) wait. Recommend 1."

# A recorder that stands in for the phone push: it appends each page to
# $FM_TEST_PAGE_LOG and exits $FM_TEST_PAGE_RC (default 0).
make_recorder() {  # <home>
  local rec="$1/page-recorder"
  cat > "$rec" <<'EOF'
#!/bin/sh
printf '%s\t%s\n' "$1" "$2" >> "${FM_TEST_PAGE_LOG:-/dev/null}"
exit "${FM_TEST_PAGE_RC:-0}"
EOF
  chmod +x "$rec"
  printf '%s\n' "$rec"
}

# Home with a recorder channel and a parent home the channel lines land in.
make_paged_home() {  # <name>
  local home parent
  home=$(make_home "$1")
  parent=$(make_home "$1-parent")
  printf '%s-mate\n' "$1" > "$home/.fm-secondmate-home"
  printf 'schema=fm-secondmate-parent.v1\nroute=local\nparent_home=%s\n' "$parent" > "$home/.fm-secondmate-parent"
  make_recorder "$home" >/dev/null
  printf '%s\n' "$home"
}

# The parent's own classifier, run on the lines a page appended after
# <offset>: the first actionable record must be the forwarded page.
assert_parent_surfaces() {  # <home> <offset> <message>
  local file record
  file="$1-parent/state/$(cat "$1/.fm-secondmate-home").status"
  record=$(
    # shellcheck source=bin/fm-classify-lib.sh
    . "$ROOT/bin/fm-classify-lib.sh"
    status_is_captain_relevant "$(tail -n 1 "$file")" || exit 1
    status_span_first_actionable_record "$file" "$2"
  ) || fail "$3"
  assert_contains "$record" "CAPTAIN PAGE" "$3"
}

cutoff_hold() {  # <home> <id> [<extra hold args...>]
  local home=$1 id=$2
  shift 2
  FM_CAPTAIN_HOLD_NOW=$HOLD_AT FM_TEST_PAGE_LOG="$home/pages.log" \
    FM_WEDGE_ALARM_CHANNEL="command:true" FM_WEDGE_ALARM_EXEC="$home/page-recorder" \
    run_captain "$home" hold "$id" --title "Release call $id" --reason "$REASON" --repo sample \
    --cause policy "$@"
}

parent_lines() {  # <home>
  cat "$1-parent/state/$(cat "$1/.fm-secondmate-home").status" 2>/dev/null || true
}

test_cutoff_is_recorded_in_utc_on_task_record_and_line() {
  (
    local home out show
    home=$(make_paged_home cutoff-recorded)
    out=$(cutoff_hold "$home" sample-cut --cutoff 2026-12-17T15:00Z --release-blocking 2>"$home/err") \
      || fail "the cutoff hold was refused: $(cat "$home/err")"
    assert_equals sample-cut "$out" "hold did not print the task id on stdout"
    show=$(cd "$home" && PATH="$home/fakebin:$PATH" FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" \
      FM_DATA_OVERRIDE="$home/data" FM_CONFIG_OVERRIDE="$home/config" tasks-axi show sample-cut 2>&1) || true
    show=$(printf '%s\n' "$show" | sed -n 's/^ *hold_reason: "fm-hold-v1:\(.*\)"$/\1/p' | base64 -d 2>/dev/null)
    assert_contains "$show" "decision cutoff UTC: 2026-12-17T15:00:00Z" "the task does not carry the normalised UTC cutoff"
    assert_grep "cutoff=2026-12-17T15:00:00Z" "$home/state/captain-hold-cutoff/sample-cut.cutoff" "the private cutoff record is missing"
    assert_grep "release_blocking=1" "$home/state/captain-hold-cutoff/sample-cut.cutoff" "the release-blocking flag was not recorded"
    assert_contains "$(parent_lines "$home")" "(decision cutoff UTC: 2026-12-17T15:00:00Z)" "the needs-decision line does not carry the cutoff"
    pass "a cutoff is recorded in UTC on the task, a private record and the needs-decision line"
  )
}

test_release_blocking_policy_call_without_a_cutoff_is_refused() {
  (
    local home
    home=$(make_paged_home cutoff-refused)
    cp "$home/data/backlog.md" "$home/before"
    if cutoff_hold "$home" sample-nocut --release-blocking >/dev/null 2>"$home/err"; then
      fail "a release-blocking policy call with no cutoff was accepted"
    fi
    assert_grep "a release-blocking policy call needs --cutoff" "$home/err" "the refusal did not say why"
    cmp "$home/before" "$home/data/backlog.md" || fail "the refused call changed the backlog"
    [ ! -e "$home/pages.log" ] || fail "the refused call paged the captain"
    # Not release-blocking, or not policy: unchanged behaviour.
    cutoff_hold "$home" sample-plain >/dev/null 2>&1 || fail "a policy call without the flag was refused"
    FM_CAPTAIN_HOLD_NOW=$HOLD_AT run_captain "$home" hold sample-decision --title "Decision call" \
      --reason "$REASON" --repo sample --release-blocking >/dev/null 2>&1 \
      || fail "a release-blocking decision-cause call was refused"
    # Malformed or unsafe cutoffs refuse before writing.
    cp "$home/data/backlog.md" "$home/before"
    cutoff_hold "$home" sample-bad --cutoff 2026-12-17 >/dev/null 2>"$home/err" && fail "a date-only cutoff was accepted"
    cutoff_hold "$home" sample-past --cutoff 2026-12-17T11:00:00Z >/dev/null 2>"$home/err" && fail "a cutoff before the hold time was accepted"
    assert_grep "must be later than the hold time" "$home/err" "a past cutoff did not say why"
    cutoff_hold "$home" sample-default --cutoff "$CUTOFF_AT" --recommend go --default-by 2026-12-18T12:00:00Z --class fleet \
      >/dev/null 2>"$home/err" && fail "a cutoff with a default answer was accepted"
    cmp "$home/before" "$home/data/backlog.md" || fail "a refused cutoff changed the backlog"
    pass "a release-blocking policy call with no cutoff is refused; other calls and bad cutoffs behave as specified"
  )
}

test_page_at_filing_verifies_delivery() {
  (
    local home
    home=$(make_paged_home cutoff-page-ok)
    cutoff_hold "$home" sample-page --cutoff "$CUTOFF_AT" >/dev/null 2>"$home/err" || fail "the hold failed"
    [ "$(wc -l < "$home/pages.log")" -eq 1 ] || fail "filing did not send exactly one page"
    assert_grep "needs your answer by 2026-12-17T15:00:00Z UTC" "$home/pages.log" "the page does not carry the cutoff"
    assert_no_grep "NOT delivered" <(parent_lines "$home") "a delivered page published a failure"
    # An identical repeat of the active hold does not page again.
    cutoff_hold "$home" sample-page --cutoff "$CUTOFF_AT" >/dev/null 2>&1 || fail "the identical repeat was refused"
    [ "$(wc -l < "$home/pages.log")" -eq 1 ] || fail "an identical repeat paged again"
    pass "filing pages once through the channel and the delivery is verified"
  )
}

test_failed_page_is_surfaced_at_once_and_resolved_by_a_later_page() {
  (
    local home lines
    home=$(make_paged_home cutoff-page-fail)
    FM_TEST_PAGE_RC=1 cutoff_hold "$home" sample-fail --cutoff "$CUTOFF_AT" >/dev/null 2>"$home/err" \
      || fail "a failed page must not undo the hold"
    assert_grep "actionable: the page for call sample-fail" "$home/err" "the failed page was not reported on stderr"
    lines=$(parent_lines "$home")
    assert_contains "$lines" "blocked [key=captain-hold-sample-fail-1-page]" "the failed page was not published as a keyed blocked line"
    assert_contains "$lines" "NOT delivered" "the published line does not say the captain was not reached"
    # No channel configured at all is also an undelivered page.
    home=$(make_paged_home cutoff-page-none)
    FM_CAPTAIN_HOLD_NOW=$HOLD_AT FM_WEDGE_ALARM_CHANNEL=off run_captain "$home" hold sample-off --title "Off" \
      --reason "$REASON" --repo sample --cause policy --cutoff "$CUTOFF_AT" >/dev/null 2>"$home/err" || fail "hold failed"
    assert_grep "was not delivered" "$home/err" "an off channel was read as delivered"
    # A later successful page resolves the failure.
    home=$(make_paged_home cutoff-page-retry)
    FM_TEST_PAGE_RC=1 cutoff_hold "$home" sample-retry --cutoff "$CUTOFF_AT" >/dev/null 2>&1 || fail "hold failed"
    FM_CAPTAIN_HOLD_NOW=$HOLD_AT FM_TEST_PAGE_LOG="$home/pages.log" FM_WEDGE_ALARM_CHANNEL="command:true" \
      FM_WEDGE_ALARM_EXEC="$home/page-recorder" run_captain "$home" page sample-retry >/dev/null 2>"$home/err" \
      || fail "the retry page failed: $(cat "$home/err")"
    assert_contains "$(parent_lines "$home")" "resolved [key=captain-hold-sample-retry-1-page]" "the failure was not resolved by a delivered page"
    pass "a failed or absent channel is surfaced at once and a later delivered page resolves it"
  )
}

# A secondmate home with no phone (command:) channel forwards the page to its
# parent channel and records it as forwarded, never delivered (FLEET-1081). A
# desktop banner or a herdr message is not a phone push either.
test_secondmate_without_a_phone_channel_forwards_and_never_claims_delivery() {
  (
    local home lines ch before offset
    for ch in absent osascript herdr auto; do
      home=$(make_paged_home "cutoff-forward-$ch")
      # An earlier failed page left its marker and open blocked line.
      FM_TEST_PAGE_RC=1 cutoff_hold "$home" "sample-$ch" --cutoff "$CUTOFF_AT" >/dev/null 2>&1 || fail "hold failed"
      [ -e "$home/state/captain-hold-cutoff/sample-$ch.1.page-failed" ] || fail "the failed page left no marker"
      before=$(wc -l < "$home/pages.log")
      offset=$(parent_lines "$home" | wc -c)
      if [ "$ch" = absent ]; then
        FM_CAPTAIN_HOLD_NOW=$HOLD_AT run_captain "$home" page "sample-$ch" >"$home/out" 2>"$home/err" \
          || fail "the forward was read as a failure: $(cat "$home/err")"
      else
        FM_CAPTAIN_HOLD_NOW=$HOLD_AT FM_TEST_PAGE_LOG="$home/pages.log" FM_WEDGE_ALARM_CHANNEL=$ch \
          FM_WEDGE_ALARM_EXEC="$home/page-recorder" run_captain "$home" page "sample-$ch" >"$home/out" 2>"$home/err" \
          || fail "a $ch-only page was read as a failure: $(cat "$home/err")"
      fi
      [ "$(wc -l < "$home/pages.log")" -eq "$before" ] || fail "a $ch-only home pushed to a non-phone channel"
      assert_grep "forwarded: sample-$ch" "$home/out" "$ch: the page was not reported as forwarded"
      assert_grep "not confirmed" "$home/out" "$ch: the report does not say the page is unconfirmed"
      assert_no_grep "paged: " "$home/out" "$ch: a forward was reported as paged"
      lines=$(parent_lines "$home")
      assert_contains "$lines" "CAPTAIN PAGE" "$ch: the parent channel got no page line"
      assert_contains "$lines" "needs your answer by 2026-12-17T15:00:00Z UTC" "$ch: the page line lost the cutoff"
      assert_contains "$(printf '%s\n' "$lines" | tail -n 1)" "blocked [key=captain-hold-sample-$ch-1-page] [cause=tool]" "$ch: the forward is not the keyed blocked page line"
      assert_not_contains "$lines" "working [key=" "$ch: the forward was published as a routine working line"
      assert_parent_surfaces "$home" "$offset" "$ch: the parent does not surface the forwarded page"
      assert_not_contains "$lines" "resolved [key=captain-hold-sample-$ch-1-page]" "$ch: a forward resolved the failed page"
      [ -e "$home/state/captain-hold-cutoff/sample-$ch.1.page-failed" ] || fail "$ch: a forward cleared the page-failed marker"
      assert_grep ", not confirmed" "$home/state/captain-hold-page.log" "$ch: the log line does not say forwarded"
      assert_grep "captain page: forwarded to cutoff-forward-$ch-parent, not confirmed" "$home/state/captain-hold-page.log" "$ch: the log line does not name the forward"
      assert_no_grep "reached the captain" "$home/state/captain-hold-page.log" "$ch: the log claims the captain was reached"
    done
    pass "a secondmate with no phone channel forwards the page and records forwarded, not confirmed"
  )
}

test_forward_at_filing_surfaces_at_the_parent_until_a_phone_delivers() {
  (
    local home lines offset
    home=$(make_paged_home cutoff-forward-filing)
    offset=$(parent_lines "$home" | wc -c)
    FM_CAPTAIN_HOLD_NOW=$HOLD_AT run_captain "$home" hold sample-fwd --title "Fwd" --reason "$REASON" --repo sample \
      --cause policy --cutoff "$CUTOFF_AT" >/dev/null 2>"$home/err" || fail "hold failed"
    lines=$(parent_lines "$home")
    assert_contains "$(printf '%s\n' "$lines" | tail -n 1)" "blocked [key=captain-hold-sample-fwd-1-page] [cause=tool]" "filing did not forward the page on the keyed line"
    assert_contains "$lines" "forwarded to cutoff-forward-filing-parent for the captain's phone, not confirmed" "the forward does not say it is unconfirmed"
    assert_not_contains "$lines" "NOT delivered" "a forward was published as a failed page"
    assert_parent_surfaces "$home" "$offset" "the parent does not surface the forwarded page"
    [ -e "$home/state/captain-hold-cutoff/sample-fwd.1.page-failed" ] || fail "a forward left no page-failed marker"
    FM_CAPTAIN_HOLD_NOW=$HOLD_AT FM_TEST_PAGE_LOG="$home/pages.log" FM_WEDGE_ALARM_CHANNEL="command:true" \
      FM_WEDGE_ALARM_EXEC="$home/page-recorder" run_captain "$home" page sample-fwd >/dev/null 2>"$home/err" \
      || fail "the page failed: $(cat "$home/err")"
    assert_contains "$(parent_lines "$home")" "resolved [key=captain-hold-sample-fwd-1-page]" "a delivered page did not resolve the forward"
    [ ! -e "$home/state/captain-hold-cutoff/sample-fwd.1.page-failed" ] || fail "a delivered page left the marker"
    pass "a forward surfaces at the parent and a later phone delivery resolves it"
  )
}

test_a_real_phone_channel_still_records_delivered() {
  (
    local home
    home=$(make_paged_home cutoff-delivered)
    FM_TEST_PAGE_RC=1 cutoff_hold "$home" sample-ok --cutoff "$CUTOFF_AT" >/dev/null 2>&1 || fail "hold failed"
    FM_CAPTAIN_HOLD_NOW=$HOLD_AT FM_TEST_PAGE_LOG="$home/pages.log" FM_WEDGE_ALARM_CHANNEL="command:true" \
      FM_WEDGE_ALARM_EXEC="$home/page-recorder" run_captain "$home" page sample-ok >"$home/out" 2>"$home/err" \
      || fail "the page failed: $(cat "$home/err")"
    assert_grep "paged: sample-ok" "$home/out" "a working command: channel was not reported as paged"
    assert_not_contains "$(parent_lines "$home")" "CAPTAIN PAGE" "a delivered page was also forwarded"
    assert_contains "$(parent_lines "$home")" "the page for call sample-ok reached the captain" "a delivered page did not resolve the failure"
    [ ! -e "$home/state/captain-hold-cutoff/sample-ok.1.page-failed" ] || fail "a delivered page left the marker"
    pass "a working command: channel still records delivered and resolves the failure"
  )
}

test_a_primary_home_with_no_channel_still_fails() {
  (
    local home
    home=$(make_home cutoff-primary)
    FM_CAPTAIN_HOLD_NOW=$HOLD_AT run_captain "$home" hold sample-prim --title "Prim" --reason "$REASON" --repo sample \
      --cause policy --cutoff "$CUTOFF_AT" >/dev/null 2>"$home/err" || fail "hold failed"
    assert_grep "was not delivered" "$home/err" "a primary home with no channel was read as delivered"
    [ -e "$home/state/captain-hold-cutoff/sample-prim.1.page-failed" ] || fail "no page-failed marker for the primary home"
    assert_no_grep "forwarded" "$home/state/captain-hold-page.log" "a primary home claimed a forward"
    pass "a primary home with no phone channel still fails"
  )
}

test_a_failed_forward_is_still_a_failure() {
  (
    local home
    home=$(make_paged_home cutoff-forward-fail)
    # A parent whose state path is a file: the channel line cannot be written.
    mkdir -p "$home-badparent"
    : > "$home-badparent/state"
    printf 'schema=fm-secondmate-parent.v1\nroute=local\nparent_home=%s\n' "$home-badparent" > "$home/.fm-secondmate-parent"
    FM_CAPTAIN_HOLD_NOW=$HOLD_AT run_captain "$home" hold sample-ff --title "FF" --reason "$REASON" --repo sample \
      --cause policy --cutoff "$CUTOFF_AT" >/dev/null 2>"$home/err" || fail "hold failed"
    assert_grep "was not delivered" "$home/err" "an unwritable parent channel was read as a forward"
    [ -e "$home/state/captain-hold-cutoff/sample-ff.1.page-failed" ] || fail "no page-failed marker after a failed forward"
    assert_no_grep "forwarded to" "$home/state/captain-hold-page.log" "a failed forward was logged as forwarded"
    pass "a failed forward is still a failure"
  )
}

test_recheck_lists_calls_before_and_after_the_cutoff_not_on_the_daily_cadence() {
  (
    local home out
    home=$(make_paged_home cutoff-recheck)
    cutoff_hold "$home" sample-due --cutoff "$CUTOFF_AT" --release-blocking >/dev/null 2>&1 || fail "hold failed"
    cutoff_hold "$home" sample-plain >/dev/null 2>&1 || fail "plain hold failed"
    out=$(FM_CAPTAIN_HOLD_NOW=2026-12-17T12:30:00Z run_captain "$home" cutoffs-due) || fail "cutoffs-due failed"
    [ -z "$out" ] || fail "a call 2.5 hours from its cutoff was already due: $out"
    out=$(FM_CAPTAIN_HOLD_NOW=2026-12-17T13:30:00Z run_captain "$home" cutoffs-due) || fail "cutoffs-due failed"
    assert_contains "$out" "sample-due"$'\t'"$CUTOFF_AT"$'\t'"near"$'\t'"yes"$'\t'"5400" "the near-cutoff row is wrong"
    assert_not_contains "$out" "sample-plain" "a call with no cutoff was listed"
    out=$(FM_CAPTAIN_HOLD_NOW=2026-12-17T15:01:00Z run_captain "$home" cutoffs-due) || fail "cutoffs-due failed"
    assert_contains "$out" "sample-due"$'\t'"$CUTOFF_AT"$'\t'"past" "the past-cutoff row is wrong"
    out=$(FM_CAPTAIN_CUTOFF_LEAD_SECS=600 FM_CAPTAIN_HOLD_NOW=2026-12-17T13:30:00Z run_captain "$home" cutoffs-due) || fail "cutoffs-due failed"
    [ -z "$out" ] || fail "the lead window override was ignored: $out"
    printf 'Decision: go\n' > "$home/answer.txt"
    FM_CAPTAIN_HOLD_NOW=2026-12-17T13:00:00Z run_captain "$home" answer sample-due --decision-file "$home/answer.txt" >/dev/null 2>&1 \
      || fail "could not answer the call"
    out=$(FM_CAPTAIN_HOLD_NOW=2026-12-17T15:01:00Z run_captain "$home" cutoffs-due) || fail "cutoffs-due failed"
    assert_not_contains "$out" "sample-due" "an answered call stayed due"
    pass "cutoffs-due lists a call within the lead window and past its cutoff, and never an answered or cutoff-less call"
  )
}

test_calls_without_a_cutoff_behave_as_before() {
  (
    local home out
    home=$(make_paged_home cutoff-none)
    out=$(cutoff_hold "$home" sample-old 2>"$home/err") || fail "an ordinary policy hold failed: $(cat "$home/err")"
    assert_equals sample-old "$out" "an ordinary hold printed something else"
    [ ! -e "$home/pages.log" ] || fail "an ordinary hold paged the captain"
    [ ! -e "$home/state/captain-hold-cutoff" ] || fail "an ordinary hold wrote a cutoff record"
    assert_not_contains "$(parent_lines "$home")" "decision cutoff" "an ordinary hold line mentions a cutoff"
    assert_not_contains "$(parent_lines "$home")" "[key=captain-hold-sample-old-1-page]" "an ordinary hold published a page line"
    [ -z "$(run_captain "$home" cutoffs-due)" ] || fail "an ordinary hold is listed as due"
    pass "a call without a cutoff pages nothing, records nothing and is never due"
  )
}

test_deferring_a_cutoff_call_clears_its_cutoff() {
  (
    local home out
    home=$(make_paged_home cutoff-defer)
    FM_TEST_PAGE_RC=1 cutoff_hold "$home" sample-defer --cutoff "$CUTOFF_AT" --release-blocking >/dev/null 2>&1 || fail "hold failed"
    out=$(FM_CAPTAIN_HOLD_NOW=2026-12-17T15:01:00Z run_captain "$home" cutoffs-due) || fail "cutoffs-due failed"
    assert_contains "$out" "sample-defer" "the call was not due before the deferral"
    # The captain answers "later": the same call is re-held with --until and no cutoff.
    cutoff_hold "$home" sample-defer --until 2026-12-19 >/dev/null 2>"$home/err" \
      || fail "the deferral was refused: $(cat "$home/err")"
    out=$(FM_CAPTAIN_HOLD_NOW=2026-12-17T15:01:00Z run_captain "$home" cutoffs-due) || fail "cutoffs-due failed"
    [ -z "$out" ] || fail "a deferred call stayed due: $out"
    [ ! -e "$home/state/captain-hold-cutoff/sample-defer.cutoff" ] || fail "the deferral kept the cutoff record"
    assert_contains "$(parent_lines "$home")" "resolved [key=captain-hold-sample-defer-1-page]" \
      "the open failed-page line was not resolved by the deferral"
    pass "a re-hold without --cutoff clears the cutoff, so a deferred call is no longer due"
  )
}

# The daemon wakes the home once per call and band, from the same rows
# `cutoffs-due` prints. The hold binary is the existing FM_CAPTAIN_HOLD_BIN seam.
test_daemon_wakes_the_home_once_per_band_before_the_cutoff() {
  (
    local state="$TMP_ROOT/daemon-wake/state" stub="$TMP_ROOT/daemon-wake/hold-stub" buf
    mkdir -p "$state"
    cat > "$stub" <<'STUB'
#!/bin/sh
printf 'sample-due\t2026-12-17T15:00:00Z\t%s\tyes\t%s\tRelease call\n' "$STUB_BAND" "$STUB_LEFT"
STUB
    chmod +x "$stub"
    DAEMON_UNDER_TEST="$ROOT/bin/fm-supervise-daemon.sh"
    # shellcheck source=bin/fm-supervise-daemon.sh
    . "$DAEMON_UNDER_TEST"
    buf="$state/.subsuper-escalations"
    FM_CAPTAIN_HOLD_BIN="$stub" STUB_BAND=near STUB_LEFT=5400 captain_cutoff_wake "$state"
    FM_CAPTAIN_HOLD_BIN="$stub" STUB_BAND=near STUB_LEFT=5000 captain_cutoff_wake "$state"
    [ "$(wc -l < "$buf")" -eq 1 ] || fail "the near band woke more or less than once"
    assert_grep "decision cutoff 2026-12-17T15:00:00Z UTC is near" "$buf" "the wake does not name the cutoff"
    FM_CAPTAIN_HOLD_BIN="$stub" STUB_BAND=past STUB_LEFT=-60 captain_cutoff_wake "$state"
    [ "$(wc -l < "$buf")" -eq 2 ] || fail "the past band did not wake again"
    FM_CAPTAIN_HOLD_BIN="$stub" STUB_BAND=past STUB_LEFT=-120 captain_cutoff_wake "$state"
    [ "$(wc -l < "$buf")" -eq 2 ] || fail "the past band woke twice"
    pass "the daemon wakes once per call and band ahead of and after the cutoff"
  )
}

test_wake_drain_prints_the_cutoffs_due_section() {
  (
    local home out
    home=$(make_paged_home cutoff-drain)
    cutoff_hold "$home" sample-drain --cutoff "$CUTOFF_AT" --release-blocking >/dev/null 2>&1 || fail "hold failed"
    out=$(FM_CAPTAIN_HOLD_NOW=2026-12-17T14:00:00Z PATH="$home/fakebin:$PATH" REAL_TASKS_AXI="$TASKS_AXI_BIN" \
      FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" FM_CONFIG_OVERRIDE="$home/config" \
      bash -c '. "$1/bin/fm-timeout-lib.sh"; . "$1/bin/fm-line-cap-lib.sh"; SCRIPT_DIR="$1/bin"; eval "$(sed -n "/^print_cutoffs_due_section()/,/^}/p" "$1/bin/fm-wake-drain.sh")"; print_cutoffs_due_section' _ "$ROOT") \
      || fail "the cutoffs section failed"
    assert_contains "$out" "CUTOFFS DUE" "the drain did not print the section header"
    assert_contains "$out" "sample-drain: cutoff 2026-12-17T15:00:00Z UTC is near" "the drain did not list the call"
    pass "the wake drain lists a call near its cutoff"
  )
}

test_cutoff_is_recorded_in_utc_on_task_record_and_line
test_release_blocking_policy_call_without_a_cutoff_is_refused
test_page_at_filing_verifies_delivery
test_failed_page_is_surfaced_at_once_and_resolved_by_a_later_page
test_secondmate_without_a_phone_channel_forwards_and_never_claims_delivery
test_forward_at_filing_surfaces_at_the_parent_until_a_phone_delivers
test_a_real_phone_channel_still_records_delivered
test_a_primary_home_with_no_channel_still_fails
test_a_failed_forward_is_still_a_failure
test_recheck_lists_calls_before_and_after_the_cutoff_not_on_the_daily_cadence
test_calls_without_a_cutoff_behave_as_before
test_deferring_a_cutoff_call_clears_its_cutoff
test_daemon_wakes_the_home_once_per_band_before_the_cutoff
test_wake_drain_prints_the_cutoffs_due_section
