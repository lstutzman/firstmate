#!/usr/bin/env bash
# End-to-end tests for captain-held tasks: the one primitive behind "a decision
# is simply a task waiting on the captain", its completion gate, its recorded
# answers, the record-divergence guard over its two records, and the legacy
# compatibility for pre-collapse decision identities.
set -u

# shellcheck source=tests/lib.sh
# shellcheck disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=bin/fm-timeout-lib.sh
. "$ROOT/bin/fm-timeout-lib.sh"

TEARDOWN="$ROOT/bin/fm-teardown.sh"
BEARINGS="$ROOT/bin/fm-bearings-snapshot.sh"
TMP_ROOT=$(fm_test_tmproot fm-captain-hold)
TASKS_AXI_BIN=$(command -v tasks-axi || true)

command -v jq >/dev/null 2>&1 || { echo "skip: jq not found"; exit 0; }
command -v tasks-axi >/dev/null 2>&1 || { echo "skip: tasks-axi not found"; exit 0; }

# shellcheck source=tests/captain-hold-helpers.sh
. "$(dirname "${BASH_SOURCE[0]}")/captain-hold-helpers.sh"


# --- markdown-to-beads migration resolution ----------------------------------
#
# A home on the Beads backend no longer carries the legacy markdown ids a scout
# report attested: fm-hold-migration rehomed each held row under a prefixed fm-
# id and recorded its markdown identity in the row's notes as the exact line
# "migrated from data/backlog.md id <legacy id>". The fixture graph is driven
# through bd directly where possible because the npm-published tasks-axi ships
# the markdown backend only; the hold itself needs a beads-capable tasks-axi,
# so that family probes once and skips itself with an explicit reason on
# markdown-only installs, mirroring tests/fm-control-relaunch.test.sh.


TASKS_AXI_BEADS_OK=0
if bd --version >/dev/null 2>&1 && jq --version >/dev/null 2>&1 \
   && probe_tasks_axi_beads; then
  TASKS_AXI_BEADS_OK=1
fi


test_verify_resolves_a_hold_migrated_to_beads_notes() {
  local fixture home beads scout
  require_tasks_axi_beads "verify against a beads-migrated hold" || return 0
  fixture=$(make_beads_home migrated-notes)
  home=${fixture%%|*}
  beads=${fixture##*|}
  scout=sample-beads-scout
  (cd "$home" && BEADS_ACTOR=fixture tasks-axi add fm-herald-github-delete \
    "Delete the herald repo" --repo herald) >/dev/null 2>&1 \
    || fail "could not create the migrated hold fixture"
  (cd "$home" && BEADS_ACTOR=fixture tasks-axi hold fm-herald-github-delete \
    --kind captain --reason "captain must confirm the delete") >/dev/null 2>&1 \
    || fail "could not hold the migrated fixture row"
  bdrow "$beads" note fm-herald-github-delete \
    "Origin: herald-retire
Decision key: github-delete
State: awaiting captain decision.

migrated from data/backlog.md id herald-retire-decision-github-delete on 2026-09-04" \
    >/dev/null 2>&1 || fail "could not record the migration marker note"
  write_scout_with_attested_inventory "$home" "$scout" \
    herald-retire-decision-github-delete

  run_captain "$home" verify "$scout" >/dev/null \
    || fail "verify did not resolve the attested legacy id through its migrated beads row"
  pass "verify resolves a captain hold migrated to a beads row with a marker note"
}

# A tasks-axi stub that knows ONLY the row ids it is given. The real
# beads-capable tasks-axi resolves a bare legacy id onto its prefixed row
# itself, answering before any migration lookup runs; against this stub the
# migrated-hold resolution order is what has to answer.
write_known_rows_stub() {  # <fakebin> <row-id...>
  local fb=$1 known
  shift
  known=$(printf '%s|' "$@")
  cat > "$fb/tasks-axi" <<'SH'
#!/usr/bin/env bash
case "${1:-}" in
  --version) printf '%s\n' '0.2.6' ;;
  update)
    [ "${2:-}" = --help ] || exit 1
    printf '%s\n' '--archive-body'
    ;;
  mv)
    [ "${2:-}" = --help ] || exit 1
    printf '%s\n' 'usage: tasks-axi mv [<id>...]'
    ;;
  hold)
    [ "${2:-}" = --help ] || exit 1
    printf '%s\n' '  --kind captain'
    ;;
  show)
    case "${2:-}" in
      @KNOWN@) ;;
      *) printf 'error: no task %s in this backlog\ncode: NOT_FOUND\n' "${2:-}" >&2; exit 1 ;;
    esac
    printf '%s\n' 'task:'
    printf '  id: %s\n' "$2"
    printf '%s\n' '  state: queued' '  held: yes' '  blocked: no' \
      '  hold_kind: captain' '  body: ""'
    ;;
  *) exit 1 ;;
esac
SH
  sed -i.bak "s%@KNOWN@%${known%|}%" "$fb/tasks-axi"
  rm -f "$fb/tasks-axi.bak"
  chmod +x "$fb/tasks-axi"
}

test_verify_resolves_a_hold_migrated_under_the_configured_prefix() {
  local fixture home scout out
  require_tasks_axi_beads "verify against a prefix-migrated hold" || return 0
  fixture=$(make_beads_home migrated-prefix)
  home=${fixture%%|*}
  scout=sample-prefix-scout
  (cd "$home" && BEADS_ACTOR=fixture tasks-axi add fm-other-legacy-row \
    "Second migrated hold" --repo sample) >/dev/null 2>&1 \
    || fail "could not create the prefix-migrated fixture row"
  (cd "$home" && BEADS_ACTOR=fixture tasks-axi hold fm-other-legacy-row \
    --kind captain --reason "captain must decide") >/dev/null 2>&1 \
    || fail "could not hold the prefix-migrated fixture row"
  # No row in this graph carries a marker note, so the narrowed prefix guess is
  # the only resolution left for the attested legacy id.
  write_known_rows_stub "$(fm_fakebin "$home")" fm-other-legacy-row
  write_scout_with_attested_inventory "$home" "$scout" other-legacy-row

  run_captain "$home" verify "$scout" >/dev/null \
    || fail "verify did not resolve the legacy id under the configured prefix"
  out=$(run_captain "$home" complete "$scout" other-legacy-row) \
    || fail "the completion gate refused the prefix-resolved hold"
  assert_contains "$out" "other-legacy-row=fm-other-legacy-row" \
    "completion did not name the row the prefix guess attested against"
  pass "verify resolves a captain hold whose id is the legacy id under the configured prefix"
}

# The prefix guess is a name, not evidence: when a row actually carries the
# migration marker, that row is the one attested even though an unrelated
# captain-held task occupies the <prefix>-<legacy id> name.
test_marker_noted_row_wins_over_a_prefix_namesake() {
  local fixture home beads scout row out
  require_tasks_axi_beads "prefer a marker-noted row over a prefix namesake" || return 0
  fixture=$(make_beads_home migrated-marker-wins)
  home=${fixture%%|*}
  beads=${fixture##*|}
  scout=sample-marker-wins-scout
  for row in fm-dual-row fm-marked-dual-row fm-solo-row; do
    (cd "$home" && BEADS_ACTOR=fixture tasks-axi add "$row" "Captain call $row" \
      --repo sample) >/dev/null 2>&1 || fail "could not create the fixture row $row"
    (cd "$home" && BEADS_ACTOR=fixture tasks-axi hold "$row" --kind captain \
      --reason "captain must decide") >/dev/null 2>&1 \
      || fail "could not hold the fixture row $row"
  done
  bdrow "$beads" note fm-marked-dual-row \
    "migrated from data/backlog.md id dual-row on 2026-09-04" \
    >/dev/null 2>&1 || fail "could not record the migration marker note"
  write_known_rows_stub "$(fm_fakebin "$home")" \
    fm-dual-row fm-marked-dual-row fm-solo-row
  write_scout_with_attested_inventory "$home" "$scout" "dual-row,solo-row"

  out=$(run_captain "$home" complete "$scout" dual-row solo-row) \
    || fail "the completion gate refused an inventory carrying both migrated shapes"
  assert_not_contains "$out" "dual-row=fm-dual-row" \
    "the bare prefix namesake shadowed the row carrying the migration marker"
  assert_contains "$out" "solo-row=fm-solo-row" \
    "completion did not name the row the prefix guess attested against"
  run_captain "$home" verify "$scout" >/dev/null \
    || fail "verify did not re-resolve both migrated shapes after completion"
  pass "the marker-noted row wins over an unrelated row holding the prefix namesake"
}

test_complete_accepts_a_migrated_inventory_on_beads() {
  local fixture home scout
  require_tasks_axi_beads "complete against a beads-migrated hold" || return 0
  fixture=$(make_beads_home migrated-complete)
  home=${fixture%%|*}
  beads=${fixture##*|}
  scout=sample-complete-scout
  (cd "$home" && BEADS_ACTOR=fixture tasks-axi add fm-herald-github-delete \
    "Delete the herald repo" --repo herald) >/dev/null 2>&1 \
    || fail "could not create the migrated hold fixture"
  (cd "$home" && BEADS_ACTOR=fixture tasks-axi hold fm-herald-github-delete \
    --kind captain --reason "captain must confirm the delete") >/dev/null 2>&1 \
    || fail "could not hold the migrated fixture row"
  bdrow "$beads" note fm-herald-github-delete \
    "migrated from data/backlog.md id herald-retire-decision-github-delete on 2026-09-04" \
    >/dev/null 2>&1 || fail "could not record the migration marker note"
  fm_write_meta "$home/state/$scout.meta" \
    "window=firstmate:fm-$scout" \
    "worktree=$home/projects/missing-$scout" \
    "project=$home/projects/sample" \
    "harness=codex" \
    "kind=scout" \
    "spawn_gen=fixture-$scout"
  printf 'done: report complete\n' > "$home/state/$scout.status"
  mkdir -p "$home/data/$scout"
  printf '# Report\n\nThe investigation finished.\n' > "$home/data/$scout/report.md"

  run_captain "$home" complete "$scout" herald-retire-decision-github-delete >/dev/null \
    || fail "the completion gate refused an inventory resolved through a migrated beads row"
  assert_grep "decision_keys=herald-retire-decision-github-delete" \
    "$home/state/$scout.meta" \
    "the attestation did not record the attested legacy id"
  run_captain "$home" verify "$scout" >/dev/null \
    || fail "verify did not re-resolve the attested legacy id after completion"
  pass "the completion gate attests an inventory resolved through a migrated beads row"
}

test_verify_names_the_unresolvable_legacy_id_once() {
  local fixture home scout err rc
  require_tasks_axi_beads "verify an unresolvable beads legacy id" || return 0
  fixture=$(make_beads_home migrated-absent)
  home=${fixture%%|*}
  scout=sample-absent-scout
  write_scout_with_attested_inventory "$home" "$scout" ghost-legacy-id

  rc=0
  err=$(run_captain "$home" verify "$scout" 2>&1) || rc=$?
  [ "$rc" -ne 0 ] || fail "verify accepted an attested id that resolves to nothing"
  assert_contains "$err" "ghost-legacy-id" \
    "the refusal did not name the id it could not resolve"
  [ "$(printf '%s\n' "$err" | grep -c '^fm-captain-hold:')" = 1 ] \
    || fail "the refusal emitted more than one line: $err"
  pass "an unresolvable legacy id is refused once, naming the id"
}

test_verify_resolves_a_pre_collapse_key_through_its_derived_marker() {
  local fixture home beads scout
  require_tasks_axi_beads "verify a derived pre-collapse key" || return 0
  fixture=$(make_beads_home migrated-derived)
  home=${fixture%%|*}
  beads=${fixture##*|}
  scout=sample-derived-scout
  # The row was migrated under the DERIVED pre-collapse identity, keyed by a
  # bare decision key the origin's old metadata attests.
  (cd "$home" && BEADS_ACTOR=fixture tasks-axi add fm-dec-call \
    "Migrated pre-collapse call" --repo sample) >/dev/null 2>&1 \
    || fail "could not create the derived-marker fixture row"
  (cd "$home" && BEADS_ACTOR=fixture tasks-axi hold fm-dec-call \
    --kind captain --reason "captain must decide") >/dev/null 2>&1 \
    || fail "could not hold the derived-marker fixture row"
  bdrow "$beads" note fm-dec-call \
    "migrated from data/backlog.md id $scout-decision-github-delete on 2026-09-04" \
    >/dev/null 2>&1 || fail "could not record the derived-id marker note"
  write_scout_with_attested_inventory "$home" "$scout" github-delete

  run_captain "$home" verify "$scout" >/dev/null \
    || fail "verify did not probe the derived pre-collapse identity for its migrated row"
  pass "a pre-collapse key resolves through its derived identity's migration marker"
}

# The captain-hold mutation wrapper must address the configured backend like
# the transition library does: on a beads-configured home its hold/answer/done
# calls reach tasks-axi with no markdown file override. Fully portable - the
# stubbed tasks-axi fakes the beads backend, so no bd or beads-capable install
# is needed.
test_captain_hold_mutations_address_the_beads_backend() {
  local home id fb log
  home="$TMP_ROOT/captain-stub-beads/home"
  mkdir -p "$home/data" "$home/config" "$home/projects" "$home/state"
  cat > "$home/.tasks.toml" <<'EOF'
backend = "beads"

[beads]
path = "graph/.beads"
binary = "bd"
prefix = "fm"
EOF
  id=fm-stub-held-row
  fb=$(fm_fakebin "$home")
  log="$home/tasks-axi-calls"
  cat > "$fb/tasks-axi" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "@LOG@"
case "${1:-}" in
  --version) printf '%s\n' '0.2.6' ;;
  update)
    if [ "${2:-}" = --help ]; then
      printf '%s\n' '--archive-body'
      exit 0
    fi
    case " $* " in
      *" --file "*)
        printf '%s\n' 'error: beads update received a markdown file override' >&2
        exit 1
        ;;
    esac
    stub_prev=
    stub_path=
    for stub_arg in "$@"; do
      if [ "$stub_prev" = --body-file ]; then stub_path=$stub_arg; fi
      stub_prev=$stub_arg
    done
    [ -n "$stub_path" ] && cp -- "$stub_path" "@HOME@/last-body"
    printf 'ok: update %s\n' "${2:-}"
    ;;
  mv)
    [ "${2:-}" = --help ] || exit 1
    printf '%s\n' 'usage: tasks-axi mv [<id>...]'
    ;;
  hold)
    case " $* " in
      *" --help "*) printf '%s\n' '  --kind captain' ; exit 0 ;;
      *" --file "*)
        printf '%s\n' 'error: beads hold received a markdown file override' >&2
        exit 1
        ;;
    esac
    printf 'ok: hold %s\n' "${2:-}"
    ;;
  done)
    [ "${2:-}" = "@ID@" ] || exit 1
    case " $* " in
      *" --file "*)
        printf '%s\n' 'error: beads done received a markdown file override' >&2
        exit 1
        ;;
    esac
    printf 'ok: done %s\n' "${2:-}"
    ;;
  show)
    [ "${2:-}" = "@ID@" ] || exit 1
    case " $* " in
      *" --file "*)
        printf '%s\n' 'error: beads show received a markdown file override' >&2
        exit 1
        ;;
    esac
    printf '%s\n' 'task:'
    printf '  id: %s\n' "@ID@"
    printf '%s\n' '  state: queued' '  held: yes' '  blocked: no' \
      '  hold_kind: captain'
    if [ -f "@HOME@/last-body" ]; then
      printf '%s' '  body: '
      perl -MJSON::PP -e 'local $/; print encode_json(<STDIN>)' < "@HOME@/last-body"
      printf '\n'
    else
      printf '%s\n' '  body: ""'
    fi
    ;;
  *) exit 1 ;;
esac
SH
  sed -i.bak "s|@HOME@|$home|g; s|@ID@|$id|g; s|@LOG@|$log|g" "$fb/tasks-axi"
  rm -f "$fb/tasks-axi.bak"
  chmod +x "$fb/tasks-axi"

  PATH="$fb:$PATH" REAL_TASKS_AXI="$TASKS_AXI_BIN" \
    FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" \
    FM_DATA_OVERRIDE="$home/data" FM_CONFIG_OVERRIDE="$home/config" \
    "$ROOT/bin/fm-captain-hold.sh" hold "$id" --reason "captain must decide" >/dev/null \
    || fail "holding on a beads-configured home failed without a markdown backlog"
  assert_grep "hold $id" "$log" \
    "the captain-hold mutation never reached the configured backend"

  decision="$home/captain-decision.txt"
  printf 'Ship the gold-only plan.\n' > "$decision"
  PATH="$fb:$PATH" REAL_TASKS_AXI="$TASKS_AXI_BIN" \
    FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" \
    FM_DATA_OVERRIDE="$home/data" FM_CONFIG_OVERRIDE="$home/config" \
    "$ROOT/bin/fm-captain-hold.sh" answer "$id" --decision-file "$decision" >/dev/null \
    || fail "answering on a beads-configured home failed without a markdown backlog"
  assert_grep "update $id --body-file" "$log" \
    "the captain answer never reached the configured backend"
  assert_grep "done $id" "$log" \
    "the captain answer close never reached the configured backend"
  assert_no_grep " --file " "$log" \
    "a captain-hold mutation passed a markdown file override to a beads home"
  pass "captain-hold mutations address the beads backend without a markdown override"
}

# A Beads workspace with due.required and no types.custom captain type is the
# live fleet shape. hold must still create a fresh captain row there: waive
# due rather than invent one, and map to native type task rather than register
# a Beads captain issue type.
test_hold_creates_a_captain_row_when_beads_requires_due_without_custom_type() {
  local fixture home beads id show issue_type
  require_tasks_axi_beads "captain-hold create under due.required without types.custom" || return 0
  fixture=$(make_beads_home due-required-no-custom-type)
  home=${fixture%%|*}
  beads=${fixture##*|}
  printf '\ndue:\n    required: true\n' >> "$beads/config.yaml"
  if bdrow "$beads" create "raw task" --id fm-raw-task --type task --json >/dev/null 2>&1; then
    fail "bd created a task without --due; the due.required fixture is not in force"
  fi
  if bdrow "$beads" create "raw captain" --id fm-raw-captain --type captain --due 2099-01-01 --json >/dev/null 2>&1; then
    fail "bd accepted --type captain; the fixture still has a types.custom captain registration"
  fi
  id=fm-fresh-captain-call
  run_captain "$home" hold "$id" --title "Choose the sample route" \
    --reason "captain must decide" --repo sample >/dev/null \
    || fail "hold could not create a captain row under due.required without types.custom"
  show=$(tasks_in "$home" show "$id") || fail "the created captain row is missing"
  assert_contains "$show" "hold_kind: captain" \
    "the created row is not captain-held"
  assert_contains "$show" "kind: captain" \
    "the created row lost its captain backlog kind"
  issue_type=$(bdrow "$beads" show "$id" --json \
    | jq -r 'if type == "array" then .[0].issue_type else .issue_type end')
  [ "$issue_type" = task ] \
    || fail "create did not map to native Beads type task, got ${issue_type:-empty}"
  pass "hold creates a captain row when Beads requires due and has no captain type"
}

# Reproduces the loss exactly with privacy-safe synthetic names: the investigation
# and visual review have ended, the only genuine unresolved captain call is report
# prose, no held backlog item or open status exists, and the authoritative
# Bearings view correctly omits it. Completion must now refuse before teardown can
# erase the source.
test_uninventoried_report_decision_refuses_completion() {
  local home id json rc
  home=$(make_home omitted-decision)
  id=sample-route-review
  mkdir -p "$home/data/$id"
  cat > "$home/data/backlog.md" <<EOF
## In flight
- [ ] $id - Investigate sample routing (repo: sample) (kind: scout) (since 2026-07-14)

## Queued

## Done
EOF
  write_origin_meta "$home" "$id"
  printf 'done: report and visual review complete\n' > "$home/state/$id.status"
  cat > "$home/data/$id/report.md" <<'EOF'
# Sample route review

The evidence is complete.
The captain still needs to choose route north or route south before follow-up work starts.
EOF

  json=$(run_bearings "$home") || fail "Bearings failed for unresolved-call regression"
  printf '%s' "$json" | jq -e '
    (.decisions_open | length) == 0
      and (.gates | length) == 0
      and (.reports | any(.id == "sample-route-review"))
  ' >/dev/null || fail "the pre-policy omission shape was not reproduced: $json"

  set +e
  run_teardown "$home" "$id" > "$home/teardown.out" 2> "$home/teardown.err"
  rc=$?
  set -e
  [ "$rc" -ne 0 ] || fail "completed investigation teardown erased a report-only unresolved captain call"
  assert_present "$home/state/$id.meta" "refused completion must preserve investigation metadata"
  assert_grep "REFUSED" "$home/teardown.err" "refusal must be explicit"
  pass "report-only unresolved captain call is reproduced and completion refuses before loss"
}

# The completion gate on the collapsed primitive: an origin with open keyed
# status decisions refuses --none, refuses an inventory naming absent tasks,
# attests a verified inventory of captain-held task ids, and transfers every
# still-open status decision to that durable inventory.
test_completion_gate_attests_and_transfers() {
  local home id json open before after
  home=$(make_home completion-gate)
  id=sample-systems-review
  mkdir -p "$home/data/$id"
  tasks_in "$home" add "$id" "Investigate sample systems" --kind scout --repo sample --start >/dev/null \
    || fail "could not create investigation backlog fixture"
  write_origin_meta "$home" "$id"
  cat > "$home/state/$id.status" <<'EOF'
working: report drafted
needs-decision [key=route]: choose route north or route south
needs-decision [key=access]: choose open or restricted sample access
EOF
  cat > "$home/data/$id/report.md" <<'EOF'
# Sample systems review

Two choices remain unresolved: the route and the sample access level.
A separate recommendation is already resolved and requires no captain action.
EOF

  if run_captain "$home" complete "$id" --none > "$home/none.out" 2> "$home/none.err"; then
    fail "--none attested while captain calls were still open in the status stream"
  fi
  assert_no_grep "decisions_reviewed=1" "$home/state/$id.meta" \
    "failed completion recorded a false completion attestation"
  if run_captain "$home" complete "$id" sample-route-call > "$home/absent.out" 2> "$home/absent.err"; then
    fail "completion accepted an inventory entry that names no task"
  fi

  run_captain "$home" hold sample-route-call \
    --title "Choose route: north, south" --reason "captain route and access choices pending" \
    --repo sample --origin "$id" >/dev/null \
    || fail "could not register the captain-held task"
  run_captain "$home" hold sample-route-call \
    --title "Choose route: north, south" --reason "captain route and access choices pending" \
    --repo sample >/dev/null \
    || fail "idempotent hold retry failed"
  [ "$(grep -cE "^- \[ \] sample-route-call -" "$home/data/backlog.md")" = 1 ] \
    || fail "idempotent retry duplicated the captain-held task"
  if run_captain "$home" hold sample-route-call --title "A different title" \
    --reason "captain route and access choices pending" > "$home/title.out" 2> "$home/title.err"; then
    fail "hold accepted a changed title on an existing task"
  fi

  FM_STATE_OVERRIDE="$home/state" bash -c '
    . "$1"
    fm_wake_status_mark_current "$2" "$3"
  ' _ "$ROOT/bin/fm-wake-lib.sh" "$home/state" "$home/state/$id.status" \
    || fail "could not prime the announced decision baseline"
  run_captain "$home" complete "$id" sample-route-call >/dev/null \
    || fail "shared investigation completion gate failed"
  FM_STATE_OVERRIDE="$home/state" bash -c '
    . "$1"; fm_wake_signal_seen_current "$2" "$3"
  ' _ "$ROOT/bin/fm-wake-lib.sh" "$home/state" "$home/state/$id.status" \
    || fail "captain-held bookkeeping closes re-woke their own home"
  assert_grep "decisions_reviewed=1" "$home/state/$id.meta" "completion attestation missing"
  assert_grep "decision_keys=sample-route-call" "$home/state/$id.meta" "inventory was not recorded as task ids"
  open=$(bash -c '. "$1"; status_open_decisions "$2"' _ \
    "$ROOT/bin/fm-classify-lib.sh" "$home/state/$id.status")
  [ -z "$open" ] || fail "captain-held transfer did not close the live status decisions: $open"
  sed -E 's/ \[at=[0-9]+\]//' "$home/state/$id.status" | grep -F 'captain-held [key=route]: tracked by sample-route-call' >/dev/null \
    || fail "the transfer line does not name the tracking inventory"

  before=$(shasum -a 256 "$home/data/backlog.md" | awk '{print $1}')
  json=$(run_bearings "$home") || fail "Bearings failed with a captain-held task"
  after=$(shasum -a 256 "$home/data/backlog.md" | awk '{print $1}')
  [ "$before" = "$after" ] || fail "Bearings mutated the authoritative backlog"
  printf '%s' "$json" | jq -e '
    (.decisions_open | any(.id == "sample-route-call" and .verb == "captain-hold" and .owner == "(main)"))
      and (.gates | any(.id == "sample-route-call") | not)
  ' >/dev/null || fail "Bearings did not surface the captain-held task: $json"

  run_teardown "$home" "$id" >/dev/null 2> "$home/teardown.err" \
    || fail "reviewed investigation teardown failed: $(cat "$home/teardown.err")"
  tasks_in "$home" "done" "$id" --report "data/$id/report.md" --keep 0 >/dev/null \
    || fail "could not archive completed investigation"
  json=$(run_bearings "$home") || fail "Bearings failed after source teardown and archival"
  printf '%s' "$json" | jq -e '
    (.decisions_open | any(.id == "sample-route-call" and .verb == "captain-hold"))
      and (.in_flight | any(.id == "sample-systems-review") | not)
  ' >/dev/null || fail "teardown or archival erased a captain-held task: $json"
  pass "the completion gate attests captain-held inventory and transfers open status decisions"
}

# The recorded-answer rule: answering closes with the captain's exact words, an
# exact retry is idempotent, a drifted retry is rejected, dependent work routed
# behind the answered task is released by the close, and the completion gate is
# satisfied only by a recorded answer.
test_answer_records_and_closes() {
  local home id json show shape
  home=$(make_home answer-close)
  touch "$home/config/hold-answer-words"
  id=sample-guard-review
  mkdir -p "$home/data/$id"
  tasks_in "$home" add "$id" "Guard the answer path" --kind scout --repo sample --start >/dev/null \
    || fail "could not create the answer-guard origin"
  write_origin_meta "$home" "$id"
  printf 'done: report complete\n' > "$home/state/$id.status"
  printf '# Guard review\n\nOne captain choice remains.\n' > "$home/data/$id/report.md"
  run_captain "$home" hold sample-guard-call \
    --title "Choose the guard option" --reason "captain guard choice pending" --repo sample >/dev/null \
    || fail "could not register the captain-held task"
  run_captain "$home" complete "$id" sample-guard-call >/dev/null \
    || fail "completion failed for the held inventory"
  tasks_in "$home" add sample-guard-work "Apply the guard option" \
    --kind ship --repo sample --blocked-by sample-guard-call >/dev/null \
    || fail "could not route work behind the captain-held task"

  printf '' > "$home/empty.txt"
  if run_captain "$home" answer sample-guard-call --decision-file "$home/empty.txt" \
    > "$home/empty-answer.out" 2> "$home/empty-answer.err"; then
    fail "answer accepted an empty captain decision"
  fi
  for shape in A b 7 '(c)' 'D.' 'e)' 'A ' ' b'; do
    printf '%s\n' "$shape" > "$home/option-only.txt"
    if run_captain "$home" answer sample-guard-call --decision-file "$home/option-only.txt" \
      > "$home/option-answer.out" 2> "$home/option-answer.err"; then
      fail "answer accepted option $shape without its displayed meaning"
    fi
    assert_grep "include the displayed option words" "$home/option-answer.err" \
      "the refusal of option $shape did not ask for the displayed option words"
  done
  if run_captain "$home" answer sample-guard-call > "$home/bare-answer.out" 2> "$home/bare-answer.err"; then
    fail "answer accepted a close with no captain decision file at all"
  fi
  printf 'An answer the captain never gave.\n' > "$home/invented.txt"
  if run_captain "$home" answer sample-absent-call --decision-file "$home/invented.txt" \
    > "$home/absent-answer.out" 2> "$home/absent-answer.err"; then
    fail "answer invented a resolution for a task that does not exist"
  fi
  if run_captain "$home" answer sample-guard-work --decision-file "$home/invented.txt" \
    > "$home/unheld-answer.out" 2> "$home/unheld-answer.err"; then
    fail "answer closed a task that is not held for the captain"
  fi
  show=$(tasks_in "$home" show sample-guard-call --full)
  assert_contains "$show" "state: queued" "a refused answer closed the captain-held task"
  assert_contains "$show" "held: yes" "a refused answer released the captain-held task"

  printf 'Captain chose the guard option.\n' > "$home/guard-decision.txt"
  run_captain "$home" answer sample-guard-call --decision-file "$home/guard-decision.txt" >/dev/null \
    || fail "answer could not close the captain-held task"
  show=$(tasks_in "$home" show sample-guard-call --full)
  assert_contains "$show" "state: done" "an answered captain-held task did not close"
  assert_contains "$show" "Resolution recorded by fm-captain-hold" "the answered task lost the decision record"
  assert_contains "$show" "Resolution mode: answered" "the answered task did not record its close path"
  assert_contains "$show" "Captain chose the guard option." \
    "the answered task did not record the captain decision text"
  assert_contains "$show" "Selected answer: Captain chose the guard option." \
    "the answered task did not expose its deterministic selected-answer field"
  run_captain "$home" answer sample-guard-call --decision-file "$home/guard-decision.txt" >/dev/null \
    || fail "identical answer retry was not idempotent"
  printf 'Captain chose something else entirely.\n' > "$home/drifted.txt"
  if run_captain "$home" answer sample-guard-call --decision-file "$home/drifted.txt" \
    > "$home/drifted-answer.out" 2> "$home/drifted-answer.err"; then
    fail "answer retry accepted a different captain decision"
  fi
  # The answered call releases the work routed behind it: a Done blocker reads
  # as resolved everywhere.
  show=$(tasks_in "$home" show sample-guard-work --full)
  assert_contains "$show" "blocked: no" "the recorded answer did not release dependent work"
  run_captain "$home" verify "$id" >/dev/null \
    || fail "an answered captain call did not satisfy the completion gate"
  json=$(run_bearings "$home") || fail "Bearings failed after the answer"
  printf '%s' "$json" | jq -e '
    (.decisions_open | any(.id == "sample-guard-call") | not)
      and (.gates | any(.id == "sample-guard-call") | not)
      and (.landed | any(.id == "sample-guard-call") | not)
  ' >/dev/null || fail "an answered captain call still renders somewhere it should not: $json"
  pass "answer records the captain's words, closes idempotently, and releases routed work"
}

# `answered` is the read-only predicate the merge admission gate asks: only a
# call the captain actually answered, and that is not held again, counts.
test_answered_reports_only_a_recorded_captain_answer() {
  local home rc
  home=$(make_home answered-predicate)
  answered_rc() { local rc=0; run_captain "$home" answered "$1" >/dev/null 2>&1 || rc=$?; printf '%s' "$rc"; }
  [ "$(answered_rc sample-absent)" = 1 ] || fail "answered accepted a task that does not exist"
  tasks_in "$home" add sample-plain "An ordinary task" --kind ship --repo sample >/dev/null
  [ "$(answered_rc sample-plain)" = 1 ] || fail "answered accepted a task never held for the captain"
  run_captain "$home" hold sample-admit --title "Admit the sample PR" \
    --reason "captain word needed" --repo sample >/dev/null || fail "could not hold the sample call"
  [ "$(answered_rc sample-admit)" = 1 ] || fail "answered accepted a call still held for the captain"
  printf 'Yes, merge it.\n' > "$home/yes.txt"
  run_captain "$home" answer sample-admit --decision-file "$home/yes.txt" >/dev/null \
    || fail "could not answer the sample call"
  [ "$(answered_rc sample-admit)" = 0 ] || fail "answered rejected a call the captain answered"
  rc=0
  run_captain "$home" answered sample-admit --title "Admit the sample PR" >/dev/null 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || fail "answered rejected the title the call was held with (status $rc)"
  rc=0
  run_captain "$home" answered sample-admit --title "Admit another PR" >/dev/null 2>&1 || rc=$?
  [ "$rc" -eq 1 ] || fail "answered accepted an answer given for a different title (status $rc)"
  rc=0
  run_captain "$home" answered sample-admit --title >/dev/null 2>&1 || rc=$?
  [ "$rc" -eq 2 ] || fail "answered accepted --title with no title (status $rc)"

  run_captain "$home" hold sample-plain --reason "captain go needed" >/dev/null
  run_captain "$home" answer sample-plain --decision-file "$home/yes.txt" --release --no-phases >/dev/null \
    || fail "could not release the held work"
  [ "$(answered_rc sample-plain)" = 0 ] || fail "answered rejected a released captain answer"
  run_captain "$home" hold sample-plain --reason "a second captain call" >/dev/null
  [ "$(answered_rc sample-plain)" = 1 ] || fail "answered accepted an earlier answer while a new call is held"

  run_captain "$home" hold sample-moot --title "A call that went moot" \
    --reason "captain word needed" --repo sample >/dev/null
  request_reconciles "$home" sample-board sample-moot || fail "could not request the reconcile"
  printf 'The PR was closed.\n' > "$home/evidence.txt"
  run_captain "$home" reconcile close sample-moot --evidence-file "$home/evidence.txt" >/dev/null \
    || fail "could not reconcile the moot call"
  [ "$(answered_rc sample-moot)" = 1 ] || fail "answered accepted reconciliation evidence as the captain's words"

  rc=0
  run_captain "$home" answered 'bad/id' >/dev/null 2>&1 || rc=$?
  [ "$rc" -eq 2 ] || fail "answered did not refuse an unsafe task id (status $rc)"
  pass "answered reports only a recorded captain answer on a call not held again"
}

# A release names every remaining phase of the approved plan as an open backlog
# item, or says there are none; the record shows which.
test_release_requires_phases_filed() {
  local home show rc out
  home=$(make_home release-phases)
  tasks_in "$home" add sample-gated "Gated work" --kind ship --repo sample >/dev/null \
    || fail "could not create the gated item"
  tasks_in "$home" add sample-golive "Go-live phase" --kind ship --repo sample >/dev/null \
    || fail "could not create the open phase"
  tasks_in "$home" add sample-built "Built phase" --kind ship --repo sample >/dev/null \
    || fail "could not create the finished phase"
  tasks_in "$home" "done" sample-built >/dev/null || fail "could not close the finished phase"
  run_captain "$home" hold sample-gated --reason "captain go needed" >/dev/null \
    || fail "could not hold the gated item"
  printf 'Go, in phases.\n' > "$home/go.txt"
  rel() { run_captain "$home" answer sample-gated --decision-file "$home/go.txt" --release "$@" 2>&1; }
  set +e
  rel >/dev/null; rc=$?
  [ "$rc" -ne 0 ] || fail "--release with neither phase flag succeeded"
  rel --phases-filed sample-golive --no-phases >/dev/null; rc=$?
  [ "$rc" -ne 0 ] || fail "--release with both phase flags succeeded"
  rel --phases-filed sample-missing >/dev/null; rc=$?
  [ "$rc" -ne 0 ] || fail "--release accepted a phase that is not in the backlog"
  rel --phases-filed sample-golive,sample-built >/dev/null; rc=$?
  [ "$rc" -ne 0 ] || fail "--release accepted a Done phase"
  run_captain "$home" answer sample-gated --decision-file "$home/go.txt" --phases-filed sample-golive >/dev/null 2>&1; rc=$?
  [ "$rc" -ne 0 ] || fail "--phases-filed was accepted without --release"
  set -e
  show=$(tasks_in "$home" show sample-gated --full)
  assert_contains "$show" "held: yes" "a refused release lifted the hold"
  rel --phases-filed sample-golive >/dev/null || fail "--release with an open phase failed"
  show=$(tasks_in "$home" show sample-gated --full)
  assert_contains "$show" "Phases: filed sample-golive" "the release did not record its filed phases"
  assert_contains "$show" "held: no" "a release with an open phase kept the hold"

  tasks_in "$home" add sample-single "Single step" --kind ship --repo sample >/dev/null \
    || fail "could not create the unphased item"
  run_captain "$home" hold sample-single --reason "captain go needed" >/dev/null \
    || fail "could not hold the unphased item"
  run_captain "$home" answer sample-single --decision-file "$home/go.txt" --release --no-phases >/dev/null \
    || fail "--release --no-phases failed"
  assert_contains "$(tasks_in "$home" show sample-single --full)" "Phases: none" \
    "the release did not record that there are no phases"
  tasks_in "$home" add sample-bare "Bare release row" --kind ship --repo sample >/dev/null \
    || fail "could not create the bare-row item"
  run_captain "$home" hold sample-bare --reason "captain go needed" >/dev/null \
    || fail "could not hold the bare-row item"
  set +e
  out=$(printf 'sample-bare\tgo\t\trelease\n' | run_captain "$home" answers --source "bare release fixture" 2>&1)
  rc=$?
  set -e
  [ "$rc" -ne 0 ] || fail "the intake released on a bare release row"
  assert_contains "$out" "skipped: sample-bare (a release line needs" "the bare release row was not explained"
  assert_contains "$(tasks_in "$home" show sample-bare --full)" "held: yes" "a bare release row lifted the hold"
  out=$(printf 'sample-bare\tgo\t\trelease:sample-golive\n' | run_captain "$home" answers --source "phased release fixture") \
    || fail "the intake refused a release row naming an open phase"
  assert_contains "$(tasks_in "$home" show sample-bare --full)" "Phases: filed sample-golive" "the intake release lost its phases"
  pass "release requires every remaining phase filed open, or an explicit no-phases"
}

# FLEET-534: a decision that declares its post-merge step on its own key line
# cannot release as having no phases; a decision without one releases as before.
test_release_refuses_no_phases_for_a_declared_post_merge_step() {
  local home rc
  home=$(make_home declared-step)
  tasks_in "$home" add sample-gated "Gated work" --kind ship --repo sample >/dev/null \
    || fail "could not create the gated item"
  tasks_in "$home" add sample-jobs "Create the jobs" --kind ship --repo sample >/dev/null \
    || fail "could not create the step item"
  run_captain "$home" hold sample-gated --reason "captain go needed" >/dev/null \
    || fail "could not hold the gated item"
  printf 'Merge it.\nPost-merge step: create the weekly jobs\n' > "$home/go.txt"
  set +e
  run_captain "$home" answer sample-gated --decision-file "$home/go.txt" --release --no-phases >/dev/null 2>&1; rc=$?
  set -e
  [ "$rc" -ne 0 ] || fail "--no-phases released a decision that declares a post-merge step"
  assert_contains "$(tasks_in "$home" show sample-gated --full)" "held: yes" "the refused release lifted the hold"
  printf 'Merge it, nothing follows.\n' > "$home/plain.txt"
  run_captain "$home" answer sample-gated --decision-file "$home/plain.txt" --release --no-phases >/dev/null \
    || fail "a decision with no post-merge step was refused"
  assert_contains "$(tasks_in "$home" show sample-gated --full)" "Phases: none" "the plain release changed"
  pass "a declared post-merge step refuses --no-phases; a plain release is unchanged"
}

test_answer_words_are_opt_in() {
  local home settings path out show answer label
  for settings in unconfigured existing-settings; do
    home=$(make_home "answer-default-$settings")
    if [ "$settings" = existing-settings ]; then
      touch "$home/config/hold-pr-settle" "$home/config/park-on-review" "$home/config/auto-land"
    fi
    for path in direct bare labelled blank free-text release; do
      run_captain "$home" hold "sample-$path" --title "Choose the start state" \
        --reason "A: Off until checks pass. B: On now." --repo sample >/dev/null \
        || fail "could not register $settings $path call"
      answer=A label=''
      case "$path" in
        direct|release)
          printf 'A\n' > "$home/decision.txt"
          if [ "$path" = release ]; then
            out=$(run_captain "$home" answer "sample-$path" --decision-file "$home/decision.txt" --release --no-phases) \
              || fail "$settings release refused a bare option"
          else
            out=$(run_captain "$home" answer "sample-$path" --decision-file "$home/decision.txt") \
              || fail "$settings answer refused a bare option"
          fi
          ;;
        *)
          case "$path" in
            labelled) label='Off until checks pass.' ;;
            blank) label=' ' ;;
            free-text) answer='Keep it off for now' ;;
          esac
          out=$(printf 'sample-%s\t%s\t%s\n' "$path" "$answer" "$label" \
            | run_captain "$home" answers --source "default fixture") \
            || fail "$settings answers refused $path input"
          assert_contains "$out" "closed: sample-$path" "$settings $path did not close"
          ;;
      esac
      show=$(tasks_in "$home" show "sample-$path" --full)
      if [ "$path" = release ]; then
        assert_contains "$show" "state: queued" "default release completed the work"
        assert_contains "$show" "Resolution mode: released" "default release lost its mode"
      else
        assert_contains "$show" "state: done" "$settings $path left the call open"
        assert_contains "$show" "Resolution mode: answered" "$settings $path lost its mode"
      fi
      case "$show" in
        *"Selected answer:"*) fail "$settings $path added an opt-in resolution field" ;;
      esac
      case "$path" in
        bare|labelled|blank|free-text)
          assert_contains "$show" "Answer: $answer" "$settings $path lost the raw answer"
          if [ -n "$label" ]; then
            assert_contains "$show" "Answer as shown to the captain: $label" \
              "$settings $path changed the existing label record"
          fi
          ;;
      esac
    done
  done
  pass "answer intake and resolution records stay unchanged without the dedicated opt-in"
}

# The opt-in must preserve the displayed words without inferring missing labels.
test_option_answers_keep_their_displayed_words() {
  local home show out rc shape n=0
  home=$(make_home option-words)
  touch "$home/config/hold-answer-words"
  for shape in A b 7 '(c)' 'D.' 'e)' 'A ' ' b'; do
    n=$((n + 1))
    run_captain "$home" hold "sample-option-$n" --title "Choose the start state" \
      --reason "Should the feature start enabled? A: Off until checks pass. B: On now." \
      --repo sample >/dev/null || fail "could not register option call $n"
    rc=0
    out=$(printf 'sample-option-%s\t%s\t\n' "$n" "$shape" \
      | run_captain "$home" answers --source "option fixture") || rc=$?
    [ "$rc" -ne 0 ] || fail "answers reported success for option $shape without its displayed meaning"
    assert_contains "$out" "skipped: sample-option-$n (option $shape requires its displayed meaning)" \
      "answers did not name the missing meaning for option $shape"
    show=$(tasks_in "$home" show "sample-option-$n" --full)
    assert_contains "$show" "held: yes" "option $shape without its meaning released the call"
    assert_contains "$show" "state: queued" "option $shape without its meaning closed the call"
  done

  rc=0
  out=$(printf 'sample-option-1\tA\t \n' \
    | run_captain "$home" answers --source "option fixture") || rc=$?
  [ "$rc" -ne 0 ] || fail "answers reported success for option A with a blank label"
  assert_contains "$out" "skipped: sample-option-1 (option A requires its displayed meaning)" \
    "answers did not name the missing meaning for option A with a blank label"
  show=$(tasks_in "$home" show sample-option-1 --full)
  assert_contains "$show" "held: yes" "option A with a blank label released the call"

  out=$(printf 'sample-option-1\tA\tOff until checks pass.\n' \
    | run_captain "$home" answers --source "option fixture") \
    || fail "answers refused an option with its displayed meaning"
  assert_contains "$out" "closed: sample-option-1" "the labelled option did not close its call"
  show=$(tasks_in "$home" show sample-option-1 --full)
  assert_contains "$show" "state: done" "the labelled option left its call open"
  assert_contains "$show" "Answer: A" "the labelled option lost the raw selection"
  assert_contains "$show" "Answer as shown to the captain: Off until checks pass." \
    "the labelled option lost its displayed meaning"
  assert_contains "$show" "Selected answer: Off until checks pass." \
    "the labelled option did not expose its selected-answer field"

  out=$(printf 'sample-option-2\tKeep it off for now\t\n' \
    | run_captain "$home" answers --source "option fixture") \
    || fail "answers refused a free-text answer without a label"
  assert_contains "$out" "closed: sample-option-2" "the free-text answer did not close its call"
  show=$(tasks_in "$home" show sample-option-2 --full)
  assert_contains "$show" "state: done" "the free-text answer left its call open"
  assert_contains "$show" "Selected answer: Keep it off for now" \
    "the free-text answer did not expose its selected-answer field"

  out=$(printf 'sample-option-6\tKeep it off for now\t \n' \
    | run_captain "$home" answers --source "option fixture") \
    || fail "answers refused a free-text answer with a blank label"
  assert_contains "$out" "closed: sample-option-6" "the blank-label free-text answer did not close its call"
  show=$(tasks_in "$home" show sample-option-6 --full)
  assert_contains "$show" "Selected answer: Keep it off for now" \
    "a blank label hid the free-text selected answer"
  case "$show" in
    *"Answer as shown to the captain:"*) fail "a blank label was recorded as displayed words: $show" ;;
  esac

  printf 'From chat:\nAnswer: Off until checks pass.\nBecause the gate is flaky.\n' > "$home/multi.txt"
  run_captain "$home" answer sample-option-3 --decision-file "$home/multi.txt" >/dev/null \
    || fail "answer refused a multi-line decision"
  show=$(tasks_in "$home" show sample-option-3 --full)
  case "$show" in
    *"Selected answer: Off until checks pass."*"Because the gate is flaky."*)
      fail "the selected-answer field carried a second line: $show" ;;
  esac
  assert_contains "$show" "Selected answer: Off until checks pass." \
    "the multi-line decision did not expose its selected answer"

  printf 'Answer: Off until checks pass.\nBecause the gate is flaky.\n' > "$home/first-line.txt"
  run_captain "$home" answer sample-option-4 --decision-file "$home/first-line.txt" >/dev/null \
    || fail "answer refused a decision whose first line is the answer marker"
  show=$(tasks_in "$home" show sample-option-4 --full)
  assert_contains "$show" "Selected answer: Off until checks pass." \
    "a first-line answer marker did not expose its selected answer"

  printf 'Answer as shown to the captain: Off until checks pass.\nAnswer: A\n' > "$home/first-line-label.txt"
  run_captain "$home" answer sample-option-5 --decision-file "$home/first-line-label.txt" >/dev/null \
    || fail "answer refused a decision whose first line is the displayed-answer marker"
  show=$(tasks_in "$home" show sample-option-5 --full)
  assert_contains "$show" "Selected answer: Off until checks pass." \
    "a first-line displayed-answer marker lost priority to a later raw answer"
  pass "option answers keep their displayed words and expose one selected-answer line"
}

# --release lifts the hold instead of closing, preserving the work item's own
# body under the record; a re-held task later accepts a new answer.
test_answer_reads_the_decision_from_stdin() {
  local home show
  home=$(make_home answer-stdin)
  run_captain "$home" hold sample-stdin-call \
    --title "Choose the stdin option" --reason "captain stdin choice pending" --repo sample >/dev/null \
    || fail "could not register the captain-held task"
  if run_captain "$home" answer sample-stdin-call --decision-file <(printf 'Piped.\n') \
    > "$home/pipe.out" 2> "$home/pipe.err"; then
    fail "answer accepted a process-substitution decision file"
  fi
  assert_contains "$(cat "$home/pipe.err")" "process substitution is not supported" \
    "a non-regular decision file was not explained"
  printf 'Captain chose the stdin option.\n' \
    | run_captain "$home" answer sample-stdin-call --decision-file - >/dev/null \
    || fail "answer could not read the captain decision from stdin"
  show=$(tasks_in "$home" show sample-stdin-call --full)
  assert_contains "$show" "state: done" "a stdin-answered captain-held task did not close"
  assert_contains "$show" "Captain chose the stdin option." \
    "the stdin-answered task did not record the captain decision text"
  pass "answer reads the captain decision from stdin and explains a non-regular decision file"
}

test_release_frees_held_work() {
  local home show out snap
  home=$(make_home release-work)
  cat > "$home/widget-body.txt" <<'EOF'
The widget plan body. Literal escape: \n. Unicode: café.
Captain hold set: 2025-01-02T03:04:05Z
EOF
  tasks_in "$home" add sample-widget "Ship the sample widget" --kind ship --repo sample \
    --body-file "$home/widget-body.txt" >/dev/null \
    || fail "could not create the held work item"
  FM_CAPTAIN_HOLD_NOW=2026-06-01T12:00:00Z run_captain "$home" hold sample-widget \
    --reason "captain go needed before shipping" >/dev/null \
    || fail "could not hold the work item for the captain"
  printf 'Not urgent; ship it as planned.\n' > "$home/go.txt"
  run_captain "$home" answer sample-widget --decision-file "$home/go.txt" --release --no-phases >/dev/null \
    || fail "answer --release failed on the held work item"
  show=$(tasks_in "$home" show sample-widget --full)
  assert_contains "$show" "state: queued" "a released work item did not stay queued"
  assert_contains "$show" "held: no" "a released work item kept its hold"
  assert_contains "$show" "Resolution mode: released" "the release did not record its close path"
  assert_contains "$show" "Not urgent; ship it as planned." "the release lost the captain's words"
  assert_contains "$show" "The widget plan body." "the release destroyed the work item body"
  assert_contains "$show" 'Literal escape: \\n. Unicode: café.' \
    "the release corrupted escaped or Unicode body text"
  assert_contains "$show" "Captain hold set: 2025-01-02T03:04:05Z" \
    "hold stamping deleted matching user content outside the leading stamp"
  run_captain "$home" answer sample-widget --decision-file "$home/go.txt" --release --no-phases >/dev/null \
    || fail "identical release retry was not idempotent"
  if run_captain "$home" answer sample-widget --decision-file "$home/go.txt" \
    > "$home/wrong-mode.out" 2> "$home/wrong-mode.err"; then
    fail "a released answer replay without --release reported completion"
  fi
  assert_grep "mode released" "$home/wrong-mode.err" \
    "the mismatched replay did not name the recorded release mode"
  show=$(tasks_in "$home" show sample-widget --full)
  assert_contains "$show" "state: queued" "a mismatched release replay closed the work item"
  assert_contains "$show" "held: no" "a mismatched release replay re-held the work item"

  tasks_in "$home" add sample-empty-label-widget "Ship without a display label" \
    --kind ship --repo sample >/dev/null
  run_captain "$home" hold sample-empty-label-widget --reason "captain go needed" >/dev/null
  out=$(printf 'sample-empty-label-widget\tgo\t\trelease:none\n' \
    | run_captain "$home" answers --source "empty-label release fixture") \
    || fail "an empty answer label shifted the release close mode"
  assert_contains "$out" "closed: sample-empty-label-widget" \
    "the empty-label release was not accepted"
  show=$(tasks_in "$home" show sample-empty-label-widget --full)
  assert_contains "$show" "state: queued" "an empty-label release completed its work item"
  assert_contains "$show" "held: no" "an empty-label release did not lift the hold"
  assert_contains "$show" "Resolution mode: released" \
    "an empty-label release recorded the wrong close mode"

  # A NEW captain gate on the same task later takes a NEW answer.
  FM_CAPTAIN_HOLD_NOW=2026-07-14T12:00:00Z run_captain "$home" hold sample-widget \
    --reason "captain pricing call needed" >/dev/null \
    || fail "could not re-hold the released work item"
  snap=$(PATH="$home/fakebin:$PATH" FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" \
    FM_DATA_OVERRIDE="$home/data" FM_CONFIG_OVERRIDE="$home/config" \
    FM_PROJECTS_OVERRIDE="$home/projects" FM_SNAPSHOT_NOW=2026-07-14T12:00:00Z \
    "$ROOT/bin/fm-fleet-snapshot.sh" --json) || fail "fleet snapshot failed after re-hold"
  printf '%s' "$snap" | jq -e '
    .backlog.records[] | select(.id == "sample-widget")
    | .hold_set == "2026-07-14T12:00:00Z"
      and .hold_age_days == 0
      and .hold_bucket == "live"
  ' >/dev/null || fail "a new hold lifecycle reused historical timestamp or answer text: $snap"
  printf 'Price it at nine dollars.\n' > "$home/price.txt"
  run_captain "$home" answer sample-widget --decision-file "$home/price.txt" --release --no-phases >/dev/null \
    || fail "a re-held task refused a new answer"
  show=$(tasks_in "$home" show sample-widget --full)
  assert_contains "$show" "Price it at nine dollars." "the new answer was not recorded"
  assert_contains "$show" "Not urgent; ship it as planned." "the new answer erased the earlier record"

  tasks_in "$home" "done" sample-widget >/dev/null \
    || fail "could not complete the released work item normally"
  if run_captain "$home" answer sample-widget --decision-file "$home/price.txt" \
    > "$home/closed-wrong-mode.out" 2> "$home/closed-wrong-mode.err"; then
    fail "a completed release replay without --release reported an answer"
  fi
  assert_grep "mode released" "$home/closed-wrong-mode.err" \
    "the completed replay did not name the recorded release mode"
  show=$(tasks_in "$home" show sample-widget --full)
  assert_contains "$show" "state: done" "a refused completed replay changed task state"
  pass "release frees held work with the captain's words recorded and the body preserved"
}

# A captain hold is released only in an attended session: the away posture
# record and the away daemon flag each refuse --release, through `answer` and
# the keyed-answer intake alike, before anything is written. No record and a
# quiet record both release, and a closing answer is not gated by posture.
test_release_is_attended_only() {
  local home show out rc
  home=$(make_home release-attended)
  tasks_in "$home" add sample-widget "Ship the sample widget" --kind ship --repo sample >/dev/null \
    || fail "could not create the held work item"
  run_captain "$home" hold sample-widget --reason "captain go needed before shipping" >/dev/null \
    || fail "could not hold the work item for the captain"
  printf 'Not urgent; ship it as planned.\n' > "$home/go.txt"
  FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" "$ROOT/bin/fm-afk-contract.sh" enter \
    --words 'merge green work' >/dev/null 2>&1 || fail "away entry failed"

  rc=0
  run_captain "$home" answer sample-widget --decision-file "$home/go.txt" --release --no-phases \
    >/dev/null 2>"$home/away.err" || rc=$?
  [ "$rc" -ne 0 ] || fail "answer --release succeeded while the away record exists"
  assert_grep "attended session" "$home/away.err" \
    "the away refusal did not name the attended-session requirement"
  show=$(tasks_in "$home" show sample-widget --full)
  assert_contains "$show" "held: yes" "the away refusal lifted the hold"
  assert_not_contains "$show" "Resolution mode" "the away refusal wrote a resolution record"

  out=$(printf 'sample-widget\tgo\t\trelease:none\n' \
    | run_captain "$home" answers --source "away release fixture") \
    && fail "the keyed-answer intake released held work while away"
  assert_contains "$out" "refused: sample-widget" "the intake did not report the away refusal"
  show=$(tasks_in "$home" show sample-widget --full)
  assert_contains "$show" "held: yes" "the intake lifted the hold while away"

  run_captain "$home" hold sample-question --title "Pick the widget colour" \
    --reason "captain must pick the colour" --repo sample >/dev/null \
    || fail "could not hold the question for the captain"
  printf 'Blue.\n' > "$home/blue.txt"
  run_captain "$home" answer sample-question --decision-file "$home/blue.txt" >/dev/null \
    || fail "a closing answer was refused while away"
  show=$(tasks_in "$home" show sample-question --full)
  assert_contains "$show" "state: done" "a closing answer while away did not close the question"

  rm -f "$home/state/.afk-contract"
  printf 'away\n%s\n' "$(date +%s)" > "$home/state/.afk"
  rc=0
  run_captain "$home" answer sample-widget --decision-file "$home/go.txt" --release --no-phases \
    >/dev/null 2>&1 || rc=$?
  [ "$rc" -ne 0 ] || fail "answer --release succeeded while the away daemon flag exists"
  show=$(tasks_in "$home" show sample-widget --full)
  assert_contains "$show" "held: yes" "the daemon-flag refusal lifted the hold"

  rm -f "$home/state/.afk"
  run_captain "$home" answer sample-widget --decision-file "$home/go.txt" --release --no-phases >/dev/null \
    || fail "answer --release failed with no away record"
  show=$(tasks_in "$home" show sample-widget --full)
  assert_contains "$show" "held: no" "an attended release kept the hold"
  assert_contains "$show" "Resolution mode: released" "an attended release recorded no release"

  run_captain "$home" hold sample-widget --reason "second captain go needed" >/dev/null \
    || fail "could not re-hold the released work item"
  printf 'quiet\n%s\n' "$(date +%s)" > "$home/state/.afk"
  FM_AFK_MODE=quiet FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" \
    "$ROOT/bin/fm-afk-contract.sh" enter --words 'keep routine wakes off my main' >/dev/null 2>&1 \
    || fail "quiet entry failed"
  printf 'Still ship it.\n' > "$home/go-quiet.txt"
  run_captain "$home" answer sample-widget --decision-file "$home/go-quiet.txt" --release --no-phases >/dev/null \
    || fail "answer --release failed in quiet mode"
  show=$(tasks_in "$home" show sample-widget --full)
  assert_contains "$show" "held: no" "a quiet-mode release kept the hold"
  pass "a captain hold is released only in an attended session: away refuses, quiet and no record release"
}

# A release that waits behind another task action must recheck the away posture
# once it holds the task control lock: the captain can enter away mode during
# the wait, and the release then refuses with the hold still in place.
test_release_rechecks_away_after_waiting_on_task_lock() {
  local home show rc holder i
  home=$(make_home release-race)
  tasks_in "$home" add sample-widget "Ship the sample widget" --kind ship --repo sample >/dev/null \
    || fail "could not create the held work item"
  run_captain "$home" hold sample-widget --reason "captain go needed before shipping" >/dev/null \
    || fail "could not hold the work item for the captain"
  printf 'Ship it.\n' > "$home/go-race.txt"

  bash -c '. "$1/bin/fm-wake-lib.sh"; fm_lock_acquire_wait "$2" && : > "$3" && sleep 30' _ \
    "$ROOT" "$home/state/.control-sample-widget.lock" "$home/control-held" &
  holder=$!
  for i in $(seq 1 100); do [ -e "$home/control-held" ] && break; sleep 0.1; done
  [ -e "$home/control-held" ] || fail "the task control lock was not taken"

  rc=0
  run_captain "$home" answer sample-widget --decision-file "$home/go-race.txt" --release --no-phases \
    >/dev/null 2>"$home/race.err" &
  local release_pid=$!
  sleep 1
  FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" "$ROOT/bin/fm-afk-contract.sh" enter \
    --words 'merge green work' >/dev/null 2>&1 || fail "away entry failed"
  kill "$holder" 2>/dev/null || true
  pkill -P "$holder" 2>/dev/null || true
  rm -rf "$home/state/.control-sample-widget.lock"
  wait "$release_pid" || rc=$?
  [ "$rc" -ne 0 ] || fail "a release that waited on the task lock lifted the hold after away entry"
  assert_grep "attended session" "$home/race.err" "the late refusal did not name the attended-session requirement"
  show=$(tasks_in "$home" show sample-widget --full)
  assert_contains "$show" "held: yes" "the waiting release lifted the hold while the away record exists"
  pass "a release waiting on the task lock rechecks the away posture under the lock"
}

# The hold-set stamp must be durable before the captain hold becomes visible.
# A wrapper observes the real tasks-axi hold boundary, and a forced stamp-write
# failure proves the command never publishes the hold without its timestamp.
test_hold_stamp_precedes_hold_visibility() {
  local home show
  home=$(make_home hold-stamp-order)
  cat > "$home/data/backlog.md" <<'EOF'
## In flight

## Queued
- [ ] sample-old-call - Existing old task (repo: sample) (kind: ship) (since 2026-01-01)
- [ ] sample-stamp-failure - Existing task whose stamp fails (repo: sample) (kind: ship) (since 2026-01-01)

## Done
EOF
  cat > "$home/fakebin/tasks-axi" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = update ] && [ "${2:-}" = sample-stamp-failure ]; then
  exit 92
fi
if [ "${1:-}" = hold ] && [ "${2:-}" = sample-old-call ]; then
  show=$("$REAL_TASKS_AXI" show "$2" --full) || exit 93
  printf '%s\n' "$show" | grep -F 'Captain hold set: 2026-07-14T12:00:00Z' >/dev/null || exit 94
  : > "$FM_HOME/hold-observed-after-stamp"
fi
exec "$REAL_TASKS_AXI" "$@"
EOF
  chmod +x "$home/fakebin/tasks-axi"

  FM_CAPTAIN_HOLD_NOW=2026-07-14T12:00:00Z run_captain "$home" hold sample-old-call \
    --reason "captain route choice pending" >/dev/null \
    || fail "hold was published before its hold-set stamp"
  assert_present "$home/hold-observed-after-stamp" \
    "the tasks-axi hold boundary was not observed"
  show=$(tasks_in "$home" show sample-old-call --full)
  assert_contains "$show" "hold_kind: captain" "the stamped task was not captain-held"
  assert_contains "$show" "Captain hold set: 2026-07-14T12:00:00Z" \
    "the visible captain hold lost its timestamp"

  if FM_CAPTAIN_HOLD_NOW=2026-07-14T12:00:00Z run_captain "$home" hold sample-stamp-failure \
    --reason "captain route choice pending" > "$home/stamp-failure.out" 2> "$home/stamp-failure.err"; then
    fail "hold succeeded after its timestamp update failed"
  fi
  show=$(tasks_in "$home" show sample-stamp-failure --full)
  assert_contains "$show" "held: no" "a failed timestamp update still published the hold"
  assert_contains "$show" 'hold_kind: "-"' "a failed timestamp update retained captain-hold provenance"
  pass "captain holds become visible only after their hold-set timestamp is durable"
}

test_interrupted_answer_preserves_hold_age() {
  local home snap show
  home=$(make_home interrupted-answer-age)
  cat > "$home/data/backlog.md" <<'EOF'
## In flight

## Queued
- [ ] sample-interrupted-call - Existing old task (repo: sample) (kind: ship) (since 2026-01-01)

## Done
EOF
  FM_CAPTAIN_HOLD_NOW=2026-07-14T12:00:00Z run_captain "$home" hold sample-interrupted-call \
    --reason "captain route choice pending" >/dev/null \
    || fail "could not hold the interrupted-answer fixture"
  printf 'Not urgent in the historical answer.\n' > "$home/interrupted-answer.txt"
  mkdir -p "$home/at-close"
  cat > "$home/fakebin/tasks-axi" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = done ] && [ "${2:-}" = sample-interrupted-call ] \
  && [ ! -e "$FM_HOME/close-failed-once" ]; then
  cp "$FM_HOME/data/backlog.md" "$FM_HOME/at-close/backlog.md" || exit 93
  : > "$FM_HOME/close-failed-once"
  exit 92
fi
if [ "${1:-}" = update ] && [ "${2:-}" = sample-interrupted-call ] \
  && [ ! -e "$FM_HOME/normalize-failed-once" ]; then
  state=$("$REAL_TASKS_AXI" show "$2" --full | sed -n 's/^  state: //p' | head -1)
  if [ "$state" = done ]; then
    : > "$FM_HOME/normalize-failed-once"
    exit 94
  fi
fi
exec "$REAL_TASKS_AXI" "$@"
EOF
  chmod +x "$home/fakebin/tasks-axi"

  if run_captain "$home" answer sample-interrupted-call \
    --decision-file "$home/interrupted-answer.txt" > "$home/answer.out" 2> "$home/answer.err"; then
    fail "the forced answer close failure reported success"
  fi
  snap=$(PATH="$home/fakebin:$PATH" FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" \
    FM_DATA_OVERRIDE="$home/at-close" FM_CONFIG_OVERRIDE="$home/config" \
    FM_PROJECTS_OVERRIDE="$home/projects" FM_SNAPSHOT_NOW=2026-07-14T12:00:00Z \
    "$ROOT/bin/fm-fleet-snapshot.sh" --json) || fail "fleet snapshot failed at interrupted close boundary"
  printf '%s' "$snap" | jq -e '
    .backlog.records[] | select(.id == "sample-interrupted-call")
    | .captain_actionable == true
      and .hold_set == "2026-07-14T12:00:00Z"
      and .hold_age_days == 0
      and .hold_bucket == "live"
  ' >/dev/null || fail "an interrupted answer lost the fresh hold age basis: $snap"

  if run_captain "$home" answer sample-interrupted-call \
    --decision-file "$home/interrupted-answer.txt" > "$home/normalize.out" 2> "$home/normalize.err"; then
    fail "the forced post-close normalization failure reported success"
  fi
  show=$(tasks_in "$home" show sample-interrupted-call --full)
  assert_contains "$show" "state: done" "the normalization failure undid the successful close"
  run_captain "$home" answer sample-interrupted-call \
    --decision-file "$home/interrupted-answer.txt" >/dev/null \
    || fail "the closed answer could not normalize on retry"
  show=$(tasks_in "$home" show sample-interrupted-call --full)
  assert_contains "$show" 'body: "Resolution recorded by fm-captain-hold.' \
    "the matching done retry did not restore resolution-first body ordering"
  pass "an interrupted answer preserves its hold age until close retry"
}

# Deferral is a date, not a live card: hold --until keeps the task out of
# captain_actionable until due, tasks-axi's own date-gate expiry keeps the task
# answerable, and Bearings renders the wait as a dated gate.
test_deferral_leaves_captains_call_until_due() {
  local home json snap show
  home=$(make_home deferral)
  cat > "$home/data/backlog.md" <<'EOF'
## In flight

## Queued
- [ ] sample-existing-call - Decide an existing sample task (repo: sample) (kind: captain) (since 2026-06-01)
- [ ] sample-near-marker - Decide a deferred sample route (repo: sample) (kind: captain) (since 2026-07-14) (hold: choose the sample route) (hold-kind: captain)
  Captain hold set: 2026-07-14T12:00:00Z
  abcdefghij abcdefghij abcdefghij abcdefghij abcdefghij abcdefghij abcdefghij abcdefghij abcdefghij abcdefghij abcdefghij abcdefghij abcdefghij abcdefghij abcdefghij abcdefghij abcdefghij abcdefghij abcdefghij abcdefghij DEFERRED
- [ ] sample-late-marker - Decide a documented sample route (repo: sample) (kind: captain) (since 2026-07-14) (hold: choose the sample route) (hold-kind: captain)
  This deliberately long decision context fills the bounded display excerpt without changing the durable classification contract. Additional synthetic context keeps extending the body beyond that display boundary while remaining ordinary task prose. More synthetic context places the presentation marker after the excerpt cutoff. DEFERRED

## Done
EOF
  FM_CAPTAIN_HOLD_NOW=2026-07-14T12:00:00Z run_captain "$home" hold sample-existing-call \
    --reason "captain choice on existing work" >/dev/null \
    || fail "could not hold the existing task"
  FM_CAPTAIN_HOLD_NOW=2026-07-20T12:00:00Z run_captain "$home" hold sample-existing-call \
    --reason "captain choice on existing work" >/dev/null \
    || fail "could not repeat the existing task hold"
  run_captain "$home" hold sample-later-call --title "Revisit the sample plan" \
    --reason "captain deferred revisit later" --repo sample --until 2026-08-01 >/dev/null \
    || fail "could not register the deferred captain call"
  run_captain "$home" hold sample-now-call --title "Decide the sample cut" \
    --reason "captain cut choice pending" --repo sample >/dev/null \
    || fail "could not register the live captain call"
  if run_captain "$home" hold sample-bad-date --title "Bad date" \
    --reason "captain choice" --until 2026-8-1 > "$home/bad-date.out" 2> "$home/bad-date.err"; then
    fail "hold accepted a malformed --until date"
  fi

  snap=$(PATH="$home/fakebin:$PATH" FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" \
    FM_DATA_OVERRIDE="$home/data" FM_CONFIG_OVERRIDE="$home/config" \
    FM_PROJECTS_OVERRIDE="$home/projects" FM_SNAPSHOT_NOW=2026-07-14T12:00:00Z \
    "$ROOT/bin/fm-fleet-snapshot.sh" --json) || fail "fleet snapshot failed"
  printf '%s' "$snap" | jq -e '
    ([.backlog.records[] | select(.id == "sample-later-call")][0]) as $later
    | ([.backlog.records[] | select(.id == "sample-now-call")][0]) as $now
    | ([.backlog.records[] | select(.id == "sample-existing-call")][0]) as $existing
    | $later.captain_actionable == false and $later.hold_until == "2026-08-01"
      and $now.captain_actionable == true and $now.hold_until == null
      and $existing.since == "2026-06-01" and $existing.hold_set == "2026-07-14T12:00:00Z"
      and $existing.hold_age_days == 0 and $existing.hold_bucket == "live"
      and ([.backlog.records[] | select(.id == "sample-near-marker")][0].hold_bucket == "live")
      and ([.backlog.records[] | select(.id == "sample-late-marker")][0].hold_bucket == "live")
      and ($later.title | contains("hold-until") | not)
  ' >/dev/null || fail "the due gate, hold-set age, or hold-until parsing is wrong: $snap"

  json=$(run_bearings "$home") || fail "Bearings failed with a deferred call"
  printf '%s' "$json" | jq -e '
    (.decisions_open | any(.id == "sample-now-call"))
      and (.decisions_open | any(.id == "sample-existing-call"))
      and (.decisions_open | any(.id == "sample-later-call") | not)
      and (.gates | any(.id == "sample-later-call" and (.reason | startswith("until 2026-08-01"))))
  ' >/dev/null || fail "the deferred call did not render as a dated gate: $json"

  # On its date the call is due again - and still answerable even though
  # tasks-axi reports the expired hold as no longer held.
  snap=$(PATH="$home/fakebin:$PATH" FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" \
    FM_DATA_OVERRIDE="$home/data" FM_CONFIG_OVERRIDE="$home/config" \
    FM_PROJECTS_OVERRIDE="$home/projects" FM_SNAPSHOT_NOW=2026-08-01T12:00:00Z \
    "$ROOT/bin/fm-fleet-snapshot.sh" --json) || fail "fleet snapshot failed at the due date"
  printf '%s' "$snap" | jq -e '
    ([.backlog.records[] | select(.id == "sample-later-call")][0]) as $later
    | ([.backlog.records[] | select(.id == "sample-existing-call")][0]) as $existing
    | $later.captain_actionable == true
      and $existing.hold_age_days == 18 and $existing.hold_bucket == "aged"
  ' >/dev/null || fail "a due deferral did not resurface or a stamped hold did not age from its hold date"
  show=$(tasks_in "$home" show sample-later-call --full)
  assert_contains "$show" "hold_kind: captain" "the expired deferral lost its captain-hold annotations"
  printf 'Answered on the due date.\n' > "$home/due.txt"
  run_captain "$home" answer sample-later-call --decision-file "$home/due.txt" >/dev/null \
    || fail "an expired deferral was not answerable"
  pass "a deferred captain call leaves the live Captain's Call until its date and stays answerable"
}

# The recorded-answer guard survives an out-of-band close: a bare tasks-axi done
# fails verify until answer records the captain's word, and an ordinary finished
# task can never be dressed up as an answered captain call.
test_out_of_band_close_is_recordable() {
  local home id show
  home=$(make_home out-of-band)
  id=sample-fullrun-review
  mkdir -p "$home/data/$id"
  tasks_in "$home" add "$id" "Investigate the sample full run" --kind scout --repo sample --start >/dev/null \
    || fail "could not create out-of-band origin"
  write_origin_meta "$home" "$id"
  printf 'done: report complete\n' > "$home/state/$id.status"
  printf '# Sample full run review\n\nOne captain choice remains.\n' > "$home/data/$id/report.md"
  run_captain "$home" hold sample-submission-call --title "Choose the sample submission" \
    --reason "captain submission choice pending" --repo sample --origin "$id" >/dev/null \
    || fail "could not register the captain-held task"
  run_captain "$home" complete "$id" sample-submission-call >/dev/null \
    || fail "completion failed before the out-of-band close"

  tasks_in "$home" "done" sample-submission-call >/dev/null \
    || fail "could not reproduce the direct out-of-band close"
  if run_captain "$home" verify "$id" > "$home/broken-verify.out" 2> "$home/broken-verify.err"; then
    fail "verification passed a captain call closed with no recorded answer"
  fi
  if run_teardown "$home" "$id" > "$home/broken-teardown.out" 2> "$home/broken-teardown.err"; then
    fail "teardown proceeded while a captain call had no recorded answer"
  fi
  assert_present "$home/state/$id.meta" "refused teardown removed investigation metadata"

  printf 'Declined: do not submit the sample full run upstream.\n' > "$home/submission.txt"
  run_captain "$home" answer sample-submission-call --decision-file "$home/submission.txt" >/dev/null \
    || fail "answer could not record the missing captain decision on the closed task"
  show=$(tasks_in "$home" show sample-submission-call --full)
  assert_contains "$show" "state: done" "recording the answer reopened the closed task"
  assert_contains "$show" "Resolution mode: repaired" "the retroactive record did not name its path"
  assert_contains "$show" "Declined: do not submit the sample full run upstream." \
    "the retroactive record lost the captain decision text"
  run_captain "$home" verify "$id" >/dev/null \
    || fail "the recorded answer did not satisfy the completion gate"
  run_captain "$home" answer sample-submission-call --decision-file "$home/submission.txt" >/dev/null \
    || fail "identical retroactive retry was not idempotent"
  printf 'A different answer entirely.\n' > "$home/drifted.txt"
  if run_captain "$home" answer sample-submission-call --decision-file "$home/drifted.txt" \
    > "$home/drifted.out" 2> "$home/drifted.err"; then
    fail "a drifted retry overwrote the recorded captain decision"
  fi
  run_teardown "$home" "$id" >/dev/null 2> "$home/teardown.err" \
    || fail "teardown still refused after the answer was recorded: $(cat "$home/teardown.err")"

  # An ordinary finished task was never the captain's item; recording an
  # invented answer on it must be refused.
  tasks_in "$home" add sample-ordinary-work "Ordinary finished work" --kind ship --repo sample >/dev/null
  tasks_in "$home" "done" sample-ordinary-work >/dev/null
  printf 'An answer the captain never gave.\n' > "$home/invented.txt"
  if run_captain "$home" answer sample-ordinary-work --decision-file "$home/invented.txt" \
    > "$home/never-held.out" 2> "$home/never-held.err"; then
    fail "an ordinary finished task was dressed up as an answered captain call"
  fi
  assert_grep "never held for the captain" "$home/never-held.err" \
    "the refusal must say the task carries no captain-hold provenance"
  pass "an out-of-band close is recordable with the captain's word and nothing else"
}

# A post-teardown visual review completes against the surviving report and
# durable tasks, with no volatile task metadata and no second decision database.
test_visual_review_uses_shared_completion_owner() {
  local home id json
  home=$(make_home visual-review)
  id=sample-board-review
  mkdir -p "$home/data/$id"
  tasks_in "$home" add "$id" "Review the sample board" --kind scout --repo sample --start >/dev/null
  write_origin_meta "$home" "$id"
  printf 'done: investigation complete\n' > "$home/state/$id.status"
  printf '# Sample board investigation\n\nThe initial findings need no captain choice.\n' > "$home/data/$id/report.md"
  run_captain "$home" complete "$id" --none >/dev/null \
    || fail "initial investigation could not pass the shared completion owner"
  run_teardown "$home" "$id" >/dev/null 2> "$home/visual-teardown.err" \
    || fail "completed investigation teardown failed: $(cat "$home/visual-teardown.err")"
  tasks_in "$home" "done" "$id" --report "data/$id/report.md" --keep 0 >/dev/null

  mkdir -p "$home/.lavish"
  printf '<html><body>Synthetic sample board</body></html>\n' > "$home/.lavish/sample-board.html"
  run_captain "$home" hold sample-layout-call --title "Choose the sample layout" \
    --reason "captain layout choice pending" --repo sample --origin "$id" >/dev/null \
    || fail "post-teardown visual review could not use the shared hold owner"
  run_captain "$home" complete "$id" sample-layout-call >/dev/null \
    || fail "post-teardown visual review could not use the shared completion owner"
  json=$(run_bearings "$home") || fail "Bearings failed after the ended visual review"
  printf '%s' "$json" | jq -e '
    .decisions_open | any(.id == "sample-layout-call" and .verb == "captain-hold")
  ' >/dev/null || fail "ended visual review did not leave its durable Captain Call: $json"
  [ ! -e "$home/data/visual-review-decisions.json" ] \
    || fail "visual review created a second decision database"
  pass "ended visual review follows the same captain-hold completion owner"
}

test_none_inventory_and_resolved_prose_do_not_create_holds() {
  local home id json
  home=$(make_home no-false-holds)
  id=sample-resolved-review
  mkdir -p "$home/data/$id"
  tasks_in "$home" add "$id" "Review a resolved sample finding" --kind scout --repo sample --start >/dev/null
  write_origin_meta "$home" "$id"
  printf 'resolved [key=old-choice]: the sample choice was already recorded\ndone: report complete\n' \
    > "$home/state/$id.status"
  cat > "$home/data/$id/report.md" <<'EOF'
# Resolved sample finding

Decision record: the earlier choice is resolved.
The recommendation is informational and needs no captain action.
EOF
  run_captain "$home" complete "$id" --none >/dev/null \
    || fail "explicit no-call inventory failed"
  json=$(run_bearings "$home") || fail "Bearings failed for no-call inventory"
  printf '%s' "$json" | jq -e '
    (.decisions_open | any(.id | startswith("sample-resolved-review")) | not)
  ' >/dev/null || fail "resolved findings or decision-like prose created a false captain call: $json"
  pass "resolved findings and decision-like prose do not create captain-held tasks"
}

test_completion_keeps_an_armed_pr_identity_last() {
  local home id url=https://github.com/example/sample/pull/7
  home=$(make_home armed-pr-completion)
  id=sample-armed-review
  mkdir -p "$home/data/$id"
  tasks_in "$home" add "$id" "Review an armed sample change" --kind scout --repo sample --start >/dev/null
  write_origin_meta "$home" "$id"
  printf 'pr=%s\n' "$url" >> "$home/state/$id.meta"
  printf 'done: review complete\n' > "$home/state/$id.status"
  run_captain "$home" complete "$id" --none >/dev/null \
    || fail "completion with an armed PR identity failed"
  assert_grep "decisions_reviewed=1" "$home/state/$id.meta" "completion attestation missing"
  bash -c '. "$1"; fm_pr_metadata_identity_parse "$2" && [ "$FM_PR_META_URL" = "$3" ]' _ \
    "$ROOT/bin/fm-pr-lib.sh" "$home/state/$id.meta" "$url" \
    || fail "completion broke the armed PR identity the merge poll authenticates:"$'\n'"$(cat "$home/state/$id.meta")"
  pass "completion keeps an armed PR identity last in the task record"
}

test_completion_replaces_a_pair_recorded_after_pr() {
  local home id=sample-legacy-review url=https://github.com/example/sample/pull/8 meta
  home=$(make_home legacy-completion-after-pr)
  mkdir -p "$home/data/$id"
  tasks_in "$home" add "$id" "Review a legacy sample change" --kind scout --repo sample --start >/dev/null
  write_origin_meta "$home" "$id"
  for out in old-call new-call; do
    run_captain "$home" hold "$out" --title "Call $out" --reason "Choose" --origin "$id" >/dev/null \
      || fail "could not create $out"
  done
  meta="$home/state/$id.meta"
  # The previous writer appended the completion pair after an armed pr= line.
  printf 'pr=%s\ndecisions_reviewed=1\ndecision_keys=old-call\n' "$url" >> "$meta"
  printf 'done: review complete\n' > "$home/state/$id.status"
  run_captain "$home" complete "$id" new-call >/dev/null \
    || fail "completion over a legacy record failed"
  assert_equals "decision_keys=new-call,old-call" "$(grep '^decision_keys=' "$meta")" \
    "completion kept a stale inventory alongside the new one"
  assert_equals 1 "$(grep -c '^decisions_reviewed=' "$meta")" "completion duplicated the attestation"
  run_captain "$home" verify "$id" >/dev/null || fail "the rewritten inventory did not verify"
  bash -c '. "$1"; fm_pr_metadata_identity_parse "$2" && [ "$FM_PR_META_URL" = "$3" ]' _ \
    "$ROOT/bin/fm-pr-lib.sh" "$meta" "$url" \
    || fail "completion left a legacy pair after the armed PR identity:"$'\n'"$(cat "$meta")"
  pass "completion replaces a completion pair recorded after pr= by the previous writer"
}

test_terminal_single_owner_status_decision_does_not_block_empty_inventory() {
  local home id open secondmate
  home=$(make_home stale-terminal-decision)
  id=sample-terminal-review
  mkdir -p "$home/data/$id"
  tasks_in "$home" add "$id" "Review a terminal sample finding" --kind scout --repo sample --start >/dev/null
  write_origin_meta "$home" "$id"
  printf 'blocked [key=access]: waiting\ndone: report complete\nnote: cleanup complete\n' \
    > "$home/state/$id.status"
  printf '# Terminal sample review\n\nNo unresolved captain choice remains.\n' > "$home/data/$id/report.md"
  open=$(bash -c '. "$1"; status_open_decisions "$2"' _ \
    "$ROOT/bin/fm-classify-lib.sh" "$home/state/$id.status")
  [ -z "$open" ] || fail "the shared fold retained a pre-terminal blocker"
  run_captain "$home" complete "$id" --none >/dev/null \
    || fail "terminal single-owner stale status decision blocked empty inventory completion"
  run_captain "$home" verify "$id" >/dev/null \
    || fail "terminal single-owner stale status decision blocked inventory verification"
  printf 'blocked [key=access]: reopened\nnote: more cleanup\n' >> "$home/state/$id.status"
  if run_captain "$home" complete "$id" --none > "$home/reopened.out" 2> "$home/reopened.err"; then
    fail "completion accepted a genuinely reopened post-terminal decision"
  fi
  if run_captain "$home" verify "$id" > "$home/reopened-verify.out" 2> "$home/reopened-verify.err"; then
    fail "verification accepted a genuinely reopened post-terminal decision"
  fi
  printf 'resolved [key=access]: answered\nfailed: investigation ended\nnote: final cleanup\n' >> "$home/state/$id.status"
  run_captain "$home" complete "$id" --none >/dev/null || fail "resolved reopening blocked completion"
  run_captain "$home" verify "$id" >/dev/null || fail "resolved reopening blocked verification"
  run_teardown "$home" "$id" >/dev/null 2> "$home/terminal-teardown.err" \
    || fail "terminal single-owner stale status decision blocked teardown: $(cat "$home/terminal-teardown.err")"

  secondmate=sample-secondmate
  write_origin_meta "$home" "$secondmate" secondmate
  printf 'blocked [key=route]: waiting\ndone: heartbeat complete\nnote: cleanup complete\n' \
    > "$home/state/$secondmate.status"
  if run_captain "$home" complete "$secondmate" --none \
    > "$home/secondmate-terminal.out" 2> "$home/secondmate-terminal.err"; then
    fail "secondmate terminal status decision was incorrectly cleared"
  fi
  pass "terminal single-owner stale status decisions do not block empty inventory"
}

test_secondmate_hold_stays_in_authoritative_home() {
  local parent mate fakebin origin json
  parent=$(make_home main-routing)
  mate="$TMP_ROOT/sample-mate-home"
  mkdir -p "$mate/data" "$mate/state" "$mate/config" "$mate/projects" "$mate/bin"
  fm_test_tasks_toml "$mate/.tasks.toml"
  printf '# Synthetic secondmate home\n' > "$mate/AGENTS.md"
  printf 'sample-mate\n' > "$mate/.fm-secondmate-home"
  # A seeded home always carries its parent binding; teardown delivers the
  # scout's final line through it before removing the record.
  printf 'schema=fm-secondmate-parent.v1\nroute=local\nparent_home=%s\n' "$parent" \
    > "$mate/.fm-secondmate-parent"
  cat > "$mate/data/backlog.md" <<'EOF'
## In flight

## Queued

## Done
EOF
  fakebin=$(fm_fakebin "$mate")
  fm_fake_exit0 "$fakebin" tmux treehouse no-mistakes gh gh-axi
  origin=sample-mate-review
  mkdir -p "$mate/data/$origin"
  tasks_in "$mate" add "$origin" "Investigate secondmate sample" --kind scout --repo sample --start >/dev/null
  write_origin_meta "$mate" "$origin"
  printf 'done: report and visual review complete\n' > "$mate/state/$origin.status"
  printf '# Sample secondmate review\n\nOne captain choice remains.\n' > "$mate/data/$origin/report.md"
  run_captain "$mate" hold sample-release-call --title "Choose the sample release" \
    --reason "captain release choice pending" --repo sample --origin "$origin" >/dev/null \
    || fail "secondmate-owned hold creation failed"
  run_captain "$mate" complete "$origin" sample-release-call >/dev/null \
    || fail "secondmate-owned completion failed"
  # The parent registers the mate before its children are ever torn down;
  # teardown resolves that registration to deliver the scout's final line.
  printf -- '- sample-mate - synthetic scope (home: %s; scope: sample reviews; projects: sample; added 2026-07-14)\n' \
    "$mate" > "$parent/data/secondmates.md"
  fm_write_secondmate_meta "$parent/state/sample-mate.meta" "$mate" \
    "firstmate:fm-sample-mate" sample
  run_teardown "$mate" "$origin" >/dev/null 2> "$mate/teardown.err" \
    || fail "secondmate investigation teardown failed: $(cat "$mate/teardown.err")"
  tasks_in "$mate" "done" "$origin" --report "data/$origin/report.md" --keep 0 >/dev/null
  grep -Eq "^done \\[key=child-outcome-$origin-done-[0-9a-f]{8}\\] \\[at=[0-9]+\\]: child $origin done: report and visual review complete mode=scout report=data/$origin/report.md$" \
    "$parent/state/sample-mate.status" \
    || fail "the scout's final line did not reach the parent at teardown"

  json=$(run_bearings "$parent") || fail "parent Bearings could not read the secondmate captain call"
  printf '%s' "$json" | jq -e '
    .decisions_open | any(.owner == "sample-mate" and .verb == "captain-hold"
      and (.id | endswith("sample-release-call")))
  ' >/dev/null || fail "secondmate captain call did not surface with authoritative owner: $json"
  assert_no_grep "sample-release-call" "$parent/data/backlog.md" "secondmate call leaked into the main backlog"
  assert_grep "sample-release-call" "$mate/data/backlog.md" "secondmate call left its authoritative backlog"
  pass "main-home and secondmate-home captain calls remain correctly routed"
}

# Inside a secondmate home a hold and its answer reach the parent channel from
# the script itself, keyed per hold occurrence, so a re-held task opens and
# closes a distinct parent decision and a retry never duplicates a line. A main
# home publishes nothing anywhere.
test_secondmate_home_publishes_holds_and_answers() {
  local parent mate fakebin channel decision out
  parent=$(make_home parent-channel)
  mate="$TMP_ROOT/channel-mate-home"
  mkdir -p "$mate/data" "$mate/state" "$mate/config" "$mate/projects"
  fm_test_tasks_toml "$mate/.tasks.toml"
  printf '# Synthetic secondmate home\n' > "$mate/AGENTS.md"
  printf 'channel-mate\n' > "$mate/.fm-secondmate-home"
  printf 'schema=fm-secondmate-parent.v1\nroute=local\nparent_home=%s\n' "$parent" \
    > "$mate/.fm-secondmate-parent"
  cat > "$mate/data/backlog.md" <<'EOF'
## In flight

## Queued

## Done
EOF
  fakebin=$(fm_fakebin "$mate")
  fm_fake_exit0 "$fakebin" tmux treehouse no-mistakes gh gh-axi
  channel="$parent/state/channel-mate.status"
  decision="$mate/decision.txt"

  tasks_in "$mate" add quoted-record-call "Choose quoted record handling" --kind ship --repo sample \
    --body 'Documentation quote: Resolution recorded by fm-captain-hold.' >/dev/null \
    || fail "could not create quoted-record captain call"
  run_captain "$mate" hold quoted-record-call --reason "quoted record choice pending" \
    --origin quoted-origin >/dev/null || fail "quoted-record hold failed"
  assert_grep 'needs-decision [key=captain-hold-quoted-record-call-1] [cause=decision]: captain hold quoted-record-call: quoted record choice pending' \
    <(sed -E 's/ \[at=[0-9]+\]//' "$channel") "body prose was incorrectly counted as a resolution record"

  run_captain "$mate" hold dated-call --title "Choose the dated release" \
    --reason "dated choice pending" --repo sample --until 2099-01-01 >/dev/null \
    || fail "dated mate hold failed"
  assert_grep 'needs-decision [key=captain-hold-dated-call-1] [until=2099-01-01] [cause=decision]: captain hold dated-call: dated choice pending' \
    <(sed -E 's/ \[at=[0-9]+\]//' "$channel") "a dated hold did not publish its structured deferral date"
  # Re-holding A -> B -> A keeps one key, and the parent fold reads that key's
  # latest line, so the final A must reach the channel; an exact retry of the
  # latest state stays suppressed.
  run_captain "$mate" hold dated-call --reason "dated choice pending" --until 2099-02-01 >/dev/null \
    || fail "re-dated mate hold failed"
  run_captain "$mate" hold dated-call --reason "dated choice pending" --until 2099-01-01 >/dev/null \
    || fail "restored-date mate hold failed"
  assert_equals 'needs-decision [key=captain-hold-dated-call-1] [until=2099-01-01] [cause=decision]: captain hold dated-call: dated choice pending' \
    "$(grep -F 'captain-hold-dated-call-1' "$channel" | tail -n 1 | sed -E 's/ \[at=[0-9]+\]//')" \
    "a hold restored to an earlier date did not reach the parent channel"
  run_captain "$mate" hold dated-call --reason "dated choice pending" --until 2099-01-01 >/dev/null \
    || fail "retried dated mate hold failed"
  assert_equals 3 "$(grep -c 'captain-hold-dated-call-1' "$channel")" \
    "an exact retry of the latest hold state duplicated the parent line: $(cat "$channel")"

  run_captain "$mate" hold mate-call --title "Choose the mate release" \
    --reason "release choice pending" --repo sample >/dev/null \
    || fail "mate hold failed"
  assert_grep 'needs-decision [key=captain-hold-mate-call-1] [cause=decision]: captain hold mate-call: release choice pending' \
    <(sed -E 's/ \[at=[0-9]+\]//' "$channel") "the mate's hold did not reach the parent channel"
  run_captain "$mate" hold mate-call --reason "release choice pending" >/dev/null \
    || fail "repeated mate hold failed"
  [ "$(grep -c 'captain-hold-mate-call-1' "$channel")" = 1 ] \
    || fail "a repeated hold duplicated the parent decision: $(cat "$channel")"

  printf 'ship it later\n' > "$decision"
  run_captain "$mate" answer mate-call --decision-file "$decision" --release --no-phases >/dev/null \
    || fail "mate release answer failed"
  assert_grep 'resolved [key=captain-hold-mate-call-1]: captain hold mate-call: released' \
    <(sed -E 's/ \[at=[0-9]+\]//' "$channel") "the released answer did not close the parent decision"

  run_captain "$mate" hold mate-call --reason "second release choice" >/dev/null \
    || fail "re-hold after release failed"
  assert_grep 'needs-decision [key=captain-hold-mate-call-2] [cause=decision]: captain hold mate-call: second release choice' \
    <(sed -E 's/ \[at=[0-9]+\]//' "$channel") "a re-held task did not open a distinct parent decision"
  tasks_in "$mate" add cause-call "Approve the cleanup" --kind ship --repo sample >/dev/null \
    || fail "could not create cause captain call"
  if run_captain "$mate" hold cause-call --reason "cleanup approval" --cause bogus >/dev/null 2>&1; then
    fail "an unknown --cause was accepted"
  fi
  run_captain "$mate" hold cause-call --reason "cleanup approval" --cause policy >/dev/null \
    || fail "hold with --cause policy failed"
  cause_line=$(grep -F 'captain-hold-cause-call-1' "$channel") || fail "cause hold did not reach the parent channel"
  [ "$(bash -c '. "$1/bin/fm-classify-lib.sh"; status_line_cause "$2"' _ "$ROOT" "$cause_line")" = policy ] \
    || fail "status_line_cause did not read back the written cause: $cause_line"
  [ "$(bash -c '. "$1/bin/fm-classify-lib.sh"; status_line_cause "$2"' _ "$ROOT" "$(grep -F 'captain-hold-mate-call-2' "$channel")")" = decision ] \
    || fail "a hold without --cause did not default to decision"
  run_captain "$mate" hold cause-call --reason "cleanup approval" >/dev/null \
    || fail "re-hold with a different cause failed"
  [ "$(grep -c 'captain-hold-cause-call-1' "$channel")" = 1 ] \
    || fail "a re-hold with a different cause duplicated the parent decision: $(cat "$channel")"
  tasks_in "$mate" add probe-call "Turn off the automation" --kind ship --repo sample >/dev/null \
    || fail "could not create probe captain call"
  # No probe, no card: a policy call asking the captain to click is refused unprobed (bin/fm-probe-lib.sh).
  if run_captain "$mate" hold probe-call --reason "click Settings and turn off the automation. 1) done, 2) not. Recommend 1" --cause policy >/dev/null 2>"$mate/probe-err"; then
    fail "an unprobed policy ask for the captain to click was accepted"
  fi
  assert_grep 'No probe, no card' "$mate/probe-err" "the hold refusal did not state the probe rule"
  run_captain "$mate" hold probe-call --reason "click Settings and turn off the automation. 1) done, 2) not. Recommend 1" --cause policy \
    --probed "no-op write with the agent token returned 403" >/dev/null || fail "a probed policy hold was refused"
  assert_grep '(probed: no-op write with the agent token returned 403)' <(cat "$channel") "the probe text did not reach the parent card"
  sed -i.bak 's/\(captain-hold-mate-call-2\]\) \[cause=decision\]/\1/' "$channel" && rm -f "$channel.bak"
  grep -F 'captain-hold-mate-call-2' "$channel" | grep -qF 'cause=' && fail "legacy hold fixture still carries a cause"
  run_captain "$mate" hold mate-call --reason "second release choice" >/dev/null \
    || fail "re-hold of a legacy untagged hold failed"
  [ "$(grep -c 'captain-hold-mate-call-2' "$channel")" = 1 ] \
    || fail "a re-hold duplicated a legacy untagged parent decision: $(cat "$channel")"
  printf 'ship it\n' > "$decision"
  run_captain "$mate" answer mate-call --decision-file "$decision" >/dev/null \
    || fail "mate close answer failed"
  assert_grep 'resolved [key=captain-hold-mate-call-2]: captain hold mate-call: answered' \
    <(sed -E 's/ \[at=[0-9]+\]//' "$channel") "the closing answer did not close the second parent decision"
  run_captain "$mate" answer mate-call --decision-file "$decision" >/dev/null \
    || fail "idempotent answer retry failed"
  [ "$(grep -c 'captain-hold-mate-call-2' "$channel")" = 2 ] \
    || fail "an answer retry duplicated a parent line: $(cat "$channel")"
  [ "$(grep -c 'captain-hold-mate-call' "$channel")" = 4 ] \
    || fail "unexpected parent channel contents: $(cat "$channel")"

  run_captain "$mate" hold batch-call --title "Choose the batch release" \
    --reason "batch choice pending" --repo sample >/dev/null \
    || fail "batch hold failed"
  mv "$channel" "$channel.saved"
  mkdir "$channel"
  out=$(printf 'batch-call\tship now\t\n' \
    | run_captain "$mate" answers --source "batch retry fixture" 2>&1) \
    || fail "batch answer did not preserve its durable close: $out"
  printf '%s\n' "$out" | grep -Fq 'actionable:' \
    || fail "failed batch parent delivery was not actionable: $out"
  rmdir "$channel"
  mv "$channel.saved" "$channel"
  printf 'batch-call\tship now\t\n' \
    | run_captain "$mate" answers --source "batch retry fixture" >/dev/null \
    || fail "idempotent batch answer retry failed"
  [ "$(grep -c 'resolved \[key=captain-hold-batch-call-1\]' "$channel")" = 1 ] \
    || fail "batch retry did not restore exactly one parent resolution: $(cat "$channel")"

  run_captain "$parent" hold main-call --title "Choose the main release" \
    --reason "main choice pending" --repo sample >/dev/null || fail "main hold failed"
  [ ! -e "$parent/state/parent-replies.status" ] || fail "a main home wrote a parent reply"
  assert_no_grep 'captain-hold-main-call' "$channel" "a main home's hold leaked onto a mate channel"
  pass "a secondmate home publishes each hold occurrence and its answer on the parent channel"
}

# A hold whose cause is external waits on another home, not the captain, so it
# reaches the parent channel as a declared wait and never as a needs-decision.
# Answering or releasing it still closes its key; every other cause is unchanged.
test_external_hold_publishes_a_declared_wait_not_a_decision() {
  local parent mate channel decision open line
  parent=$(make_home external-hold-parent)
  mate=$(make_home external-hold-mate)
  printf 'external-hold-mate\n' > "$mate/.fm-secondmate-home"
  printf 'schema=fm-secondmate-parent.v1\nroute=local\nparent_home=%s\n' "$parent" \
    > "$mate/.fm-secondmate-parent"
  channel="$parent/state/external-hold-mate.status"
  decision="$mate/decision.txt"
  printf 'done waiting\n' > "$decision"

  run_captain "$mate" hold ext-call --title "Wait on Slarti" --reason "waiting on another home" \
    --repo sample --cause external >/dev/null || fail "external hold failed"
  run_captain "$mate" hold dec-call --title "Pick a release" --reason "a real captain call" \
    --repo sample --cause decision >/dev/null || fail "decision hold failed"
  line=$(grep -F 'captain-hold-ext-call-1' "$channel" | sed -E 's/ \[at=[0-9]+\]//') \
    || fail "external hold did not reach the parent channel"
  assert_equals 'paused [key=captain-hold-ext-call-1] [cause=external]: captain hold ext-call: waiting on another home' \
    "$line" "an external hold did not publish a paused line"
  grep -F 'needs-decision' "$channel" | grep -F 'captain-hold-ext-call' >/dev/null \
    && fail "an external hold published a needs-decision: $(cat "$channel")"
  assert_grep 'needs-decision [key=captain-hold-dec-call-1] [cause=decision]: captain hold dec-call: a real captain call' \
    <(sed -E 's/ \[at=[0-9]+\]//' "$channel") "a decision hold stopped publishing needs-decision"

  open=$(bash -c '. "$1"; status_open_decisions "$2"' _ "$ROOT/bin/fm-classify-lib.sh" "$channel")
  printf '%s\n' "$open" | grep -Fq 'captain-hold-ext-call' \
    && fail "an external hold opened a decision key: $open"
  printf '%s\n' "$open" | grep -Fq 'captain-hold-dec-call-1' \
    || fail "a decision hold did not open its key: $open"

  run_captain "$mate" answer ext-call --decision-file "$decision" >/dev/null \
    || fail "external answer failed"
  assert_grep 'resolved [key=captain-hold-ext-call-1]: captain hold ext-call: answered' \
    <(sed -E 's/ \[at=[0-9]+\]//' "$channel") "answering an external hold did not close its key"

  run_captain "$mate" hold ext-rel --title "Wait on Gilligan" --reason "waiting on Gilligan" \
    --repo sample --cause external >/dev/null || fail "second external hold failed"
  run_captain "$mate" answer ext-rel --decision-file "$decision" --release --no-phases >/dev/null \
    || fail "external release failed"
  assert_grep 'paused [key=captain-hold-ext-rel-1] [cause=external]: captain hold ext-rel: waiting on Gilligan' \
    <(sed -E 's/ \[at=[0-9]+\]//' "$channel") "the second external hold did not publish paused"
  assert_grep 'resolved [key=captain-hold-ext-rel-1]: captain hold ext-rel: released' \
    <(sed -E 's/ \[at=[0-9]+\]//' "$channel") "releasing an external hold did not close its key"
  pass "an external hold publishes a declared wait, not a needs-decision, and answer and release close it"
}

# Re-holding an active decision hold as external moves it to a wait on another
# home, so the earlier needs-decision closes and only the paused wait stays open.
test_external_rehold_closes_the_earlier_decision() {
  local parent mate channel open norm
  parent=$(make_home rehold-parent)
  mate=$(make_home rehold-mate)
  printf 'rehold-mate\n' > "$mate/.fm-secondmate-home"
  printf 'schema=fm-secondmate-parent.v1\nroute=local\nparent_home=%s\n' "$parent" \
    > "$mate/.fm-secondmate-parent"
  channel="$parent/state/rehold-mate.status"

  run_captain "$mate" hold moved-call --title "Moved call" --reason "needs the captain" \
    --repo sample --cause decision >/dev/null || fail "decision hold failed"
  run_captain "$mate" hold moved-call --reason "now waiting on Slarti" \
    --repo sample --cause external >/dev/null || fail "external re-hold failed"
  norm=$(sed -E 's/ \[at=[0-9]+\]//' "$channel")
  assert_grep 'resolved [key=captain-hold-moved-call-1]: hold moved-call moved to a wait on another home' \
    <(printf '%s\n' "$norm") "the external re-hold did not close the earlier needs-decision"
  python3 -I - "$ROOT/bin/fm-officer-friction.py" \
    "$(grep -F 'resolved [key=captain-hold-moved-call-1]' "$channel")" <<'PY' \
    || fail "the friction officer reads the automatic close as the captain's answer"
import importlib.util, sys
spec = importlib.util.spec_from_file_location("fm_officer_friction", sys.argv[1])
friction = importlib.util.module_from_spec(spec)
spec.loader.exec_module(friction)
parsed = friction.parse_status_line(sys.argv[2])
assert parsed and parsed[0] == "resolved", parsed
assert not friction.LEE_RE.search(parsed[3]), parsed[3]
PY
  assert_grep 'paused [key=captain-hold-moved-call-1] [cause=external]: captain hold moved-call: now waiting on Slarti' \
    <(printf '%s\n' "$norm") "the external re-hold did not publish the paused wait"
  open=$(bash -c '. "$1"; status_open_decisions "$2"' _ "$ROOT/bin/fm-classify-lib.sh" "$channel")
  printf '%s\n' "$open" | grep -Fq 'needs-decision' \
    && fail "a needs-decision stayed open after the external re-hold: $open"

  run_captain "$mate" hold fresh-ext --title "Fresh wait" --reason "waiting on Gilligan" \
    --repo sample --cause external >/dev/null || fail "fresh external hold failed"
  grep -F 'captain-hold-fresh-ext-1' "$channel" | grep -Fq 'resolved' \
    && fail "an external hold with no earlier decision published a resolved line: $(cat "$channel")"

  run_captain "$mate" hold stay-dec --title "Stay decision" --reason "first ask" \
    --repo sample --cause decision >/dev/null || fail "stay-dec hold failed"
  run_captain "$mate" hold stay-dec --reason "second ask" \
    --repo sample --cause decision >/dev/null || fail "stay-dec re-hold failed"
  grep -F 'captain-hold-stay-dec-1' "$channel" | grep -Fq 'resolved' \
    && fail "a decision re-hold closed its own needs-decision: $(cat "$channel")"
  open=$(bash -c '. "$1"; status_open_decisions "$2"' _ "$ROOT/bin/fm-classify-lib.sh" "$channel")
  printf '%s\n' "$open" | grep -Fq 'captain-hold-stay-dec-1' \
    || fail "a decision re-hold did not stay open: $open"
  pass "an external re-hold closes the earlier needs-decision; other holds are unchanged"
}

# A call first raised as `needs-decision [key=<task-id>]` and then held under that
# task id must close that original key when the hold is answered or released, so
# the parent's open-decision fold stops re-asking an answered call.
test_hold_answer_closes_originating_decision_key() {
  local parent mate channel decision open
  parent=$(make_home origin-key-parent)
  mate=$(make_home origin-key-mate)
  printf 'origin-key-mate\n' > "$mate/.fm-secondmate-home"
  printf 'schema=fm-secondmate-parent.v1\nroute=local\nparent_home=%s\n' "$parent" \
    > "$mate/.fm-secondmate-parent"
  channel="$parent/state/origin-key-mate.status"
  decision="$mate/decision.txt"
  printf 'ship it\n' > "$decision"
  printf '%s\n' \
    'needs-decision [at=1] [key=pillow-calls]: three card calls' \
    'needs-decision [at=2] [key=pillow-release]: one more call' \
    'needs-decision [at=3] [key=unrelated-call]: not a hold' \
    'needs-decision [at=4] [key=recorded-key]: call held under another task' \
    'needs-decision [at=5] [key=moot-key]: call reconciled on evidence' >> "$channel"

  run_captain "$mate" hold pillow-calls --title "Pillow calls" --reason "three card calls" \
    --repo sample >/dev/null || fail "pillow hold failed"
  run_captain "$mate" hold pillow-release --title "Pillow release" --reason "one more call" \
    --repo sample >/dev/null || fail "pillow release hold failed"
  run_captain "$mate" answer pillow-calls --decision-file "$decision" >/dev/null \
    || fail "pillow answer failed"
  run_captain "$mate" answer pillow-release --decision-file "$decision" --release --no-phases >/dev/null \
    || fail "pillow release answer failed"

  run_captain "$mate" hold gates-work --title "Gated work" --reason "held under another id" \
    --repo sample --origin-key recorded-key >/dev/null || fail "origin-key hold failed"
  run_captain "$mate" answer gates-work --decision-file "$decision" --release --no-phases >/dev/null \
    || fail "origin-key answer failed"
  run_captain "$mate" hold moot-task --title "Moot task" --reason "may be moot" \
    --repo sample --origin-key moot-key >/dev/null || fail "moot hold failed"
  request_reconciles "$mate" origin-key-board moot-task || fail "could not request the reconcile"
  printf 'The call is moot.\n' > "$mate/evidence.txt"
  run_captain "$mate" reconcile close moot-task --evidence-file "$mate/evidence.txt" >/dev/null \
    || fail "could not reconcile the moot task"

  open=$(bash -c '. "$1"; status_open_decisions "$2"' _ "$ROOT/bin/fm-classify-lib.sh" "$channel")
  printf '%s\n' "$open" | grep -Fq 'recorded-key' \
    && fail "a hold with a recorded origin key left that key open: $open"
  printf '%s\n' "$open" | grep -Fq 'moot-key' \
    || fail "a reconcile closed the origin key: $open"
  printf '%s\n' "$open" | grep -Fq 'pillow-calls' \
    && fail "an answered hold left its originating key open: $open"
  printf '%s\n' "$open" | grep -Fq 'pillow-release' \
    && fail "a released hold left its originating key open: $open"
  printf '%s\n' "$open" | grep -Fq 'unrelated-call' \
    || fail "an unrelated key was closed: $open"

  printf '%s\n' 'needs-decision [at=6] [key=gates-work]: call raised under the task id' >> "$channel"
  run_captain "$mate" hold gates-work --title "Gated work" --reason "held again" \
    --repo sample >/dev/null || fail "re-hold without an origin key failed"
  printf 'ship it again\n' > "$mate/decision-again.txt"
  run_captain "$mate" answer gates-work --decision-file "$mate/decision-again.txt" >/dev/null \
    || fail "re-held answer failed"
  open=$(bash -c '. "$1"; status_open_decisions "$2"' _ "$ROOT/bin/fm-classify-lib.sh" "$channel")
  printf '%s\n' "$open" | grep -Fq 'gates-work' \
    && fail "a re-hold reused the earlier hold's origin key and left the task-id key open: $open"

  # The published hold line carries the origin key as a bracket token only when
  # --origin-key was passed, and the open-decision fold is unchanged by it.
  grep -F 'needs-decision [key=captain-hold-gates-work-1] [origin-key=recorded-key]' "$channel" >/dev/null \
    || fail "an origin-key hold did not publish the [origin-key=...] token: $(cat "$channel")"
  grep -F 'needs-decision [key=captain-hold-pillow-calls-1]' "$channel" | grep -F 'origin-key' >/dev/null \
    && fail "a hold without --origin-key published an origin-key token"
  printf '%s\n' 'needs-decision [key=captain-hold-fold-1] [origin-key=fold-key] [cause=decision]: captain hold fold: pending' \
    > "$mate/fold.status"
  open=$(bash -c '. "$1"; status_open_decisions "$2"' _ "$ROOT/bin/fm-classify-lib.sh" "$mate/fold.status")
  printf '%s\n' "$open" | grep -Fq 'captain-hold-fold-1' \
    || fail "the origin-key token hid the hold from the open-decision fold: $open"
  printf '%s\n' "$open" | grep -Fq 'fold-key' \
    && fail "the origin-key token was read as a decision key: $open"
  run_captain "$mate" hold deferred-call --title "Deferred call" --reason "deferred choice" \
    --repo sample --origin-key deferred-key >/dev/null || fail "deferred origin-key hold failed"
  run_captain "$mate" hold deferred-call --reason "deferred choice" --until 2099-01-01 >/dev/null \
    || fail "captain deferral re-hold failed"
  grep -F '[key=captain-hold-deferred-call-1]' "$channel" | tail -n 1 | grep -F '[until=2099-01-01]' \
    | grep -F '[origin-key=deferred-key]' >/dev/null \
    || fail "a re-hold without --origin-key dropped the stored origin key from the hold line: $(cat "$channel")"

  run_captain "$mate" answer pillow-calls --decision-file "$decision" >/dev/null \
    || fail "answer retry failed"
  [ "$(sed -E 's/ \[at=[0-9]+\]//' "$channel" | grep -c '^resolved \[key=pillow-calls\]')" = 1 ] \
    || fail "a retry duplicated the origin resolution: $(cat "$channel")"
  pass "answering or releasing a hold closes the needs-decision key it was raised from"
}

# A hold raised from an origin's own open needs-decision key carries that call, so
# the origin's status stream gets the same captain-held transfer line `complete`
# writes. Without it the origin's lane reads as parked on a call already held.
test_hold_closes_the_origin_key_on_the_origin_stream() {
  local home status open verb n err
  home=$(make_home origin-key-transfer)
  status="$home/state/ok-origin.status"
  err="$home/hold.err"
  printf '%s\n' \
    'needs-decision [at=1] [key=k] [cause=policy]: host steps' \
    'needs-decision [at=2] [key=j] [cause=decision]: a separate call' \
    'needs-decision [at=3] [key=closed-k] [cause=decision]: already answered' \
    'resolved [at=4] [key=closed-k]: answered' > "$status"

  run_captain "$home" hold ok-call --title "Carry k" --reason "captain must decide k" \
    --repo sample --origin ok-origin --origin-key k >/dev/null 2> "$err" \
    || fail "origin-key hold failed: $(cat "$err")"
  verb=$(bash -c '. "$1"; status_key_closing_verb "$2" "$3"' _ "$ROOT/bin/fm-classify-lib.sh" "$status" k)
  [ "$verb" = captain-held ] || fail "the hold left key k closed by '$verb', not captain-held: $(cat "$status")"
  open=$(bash -c '. "$1"; status_open_decisions "$2"' _ "$ROOT/bin/fm-classify-lib.sh" "$status")
  printf '%s\n' "$open" | grep -E '^k	' >/dev/null && fail "key k stayed open on the origin stream: $open"
  printf '%s\n' "$open" | grep -E '^j	' >/dev/null \
    || fail "the hold closed a key it was not raised from: $open"
  sed -E 's/ \[at=[0-9]+\]//' "$status" | grep -Fx 'captain-held [key=k]: tracked by ok-call' >/dev/null \
    || fail "the transfer line is not the form complete writes: $(cat "$status")"

  # A re-hold of the same occurrence appends nothing more.
  run_captain "$home" hold ok-call --title "Carry k" --reason "captain must decide k" \
    --repo sample --origin ok-origin --origin-key k >/dev/null 2>&1 || fail "origin-key re-hold failed"
  n=$(grep -c 'captain-held \[key=k\]' "$status")
  [ "$n" = 1 ] || fail "a re-hold appended the transfer again ($n lines): $(cat "$status")"

  # A key that is already closed gets no append.
  run_captain "$home" hold ok-closed --title "Carry closed" --reason "captain must decide it" \
    --repo sample --origin ok-origin --origin-key closed-k >/dev/null 2>&1 || fail "closed-key hold failed"
  grep -F 'captain-held [key=closed-k]' "$status" >/dev/null \
    && fail "a transfer was appended over an already closed key: $(cat "$status")"

  # Without --origin-key nothing is known to close: the key stays open.
  run_captain "$home" hold ok-plain --title "Plain" --reason "captain must decide j" \
    --repo sample --origin ok-origin >/dev/null 2>&1 || fail "hold without origin key failed"
  open=$(bash -c '. "$1"; status_open_decisions "$2"' _ "$ROOT/bin/fm-classify-lib.sh" "$status")
  printf '%s\n' "$open" | grep -E '^j	' >/dev/null || fail "a hold with no origin key closed key j: $open"
  grep -F 'captain-held [key=j]' "$status" >/dev/null && fail "a hold with no origin key wrote a transfer"

  # A missing origin status file gets no append and the hold still succeeds.
  run_captain "$home" hold ok-nostatus --title "No status" --reason "captain must decide k" \
    --repo sample --origin ok-ghost --origin-key k >/dev/null 2>&1 || fail "hold with no origin status failed"
  [ ! -e "$home/state/ok-ghost.status" ] || fail "a missing origin status file was created"

  # An external cause is a declared wait, not a call: no transfer.
  printf '%s\n' 'needs-decision [at=1] [key=ext-k] [cause=external]: waiting' > "$home/state/ok-ext.status"
  run_captain "$home" hold ok-ext-call --title "External" --reason "waits on another home" \
    --repo sample --cause external --origin ok-ext --origin-key ext-k >/dev/null 2>&1 \
    || fail "external hold failed"
  grep -F 'captain-held' "$home/state/ok-ext.status" >/dev/null \
    && fail "an external-cause hold wrote a captain-held transfer"

  # A later line the watcher has not classified leaves the append to the watcher:
  # that is not a failure, so no actionable line and exactly one transfer.
  printf '%s\n' 'needs-decision [at=1] [key=lag-k] [cause=decision]: host steps' \
    'working [at=2]: still going' > "$home/state/ok-lag.status"
  run_captain "$home" hold ok-lag-call --title "Lagging" --reason "captain must decide lag-k" \
    --repo sample --origin ok-lag --origin-key lag-k >/dev/null 2> "$err" \
    || fail "a lagging origin stream failed the hold: $(cat "$err")"
  grep -E '^actionable: .*ok-lag' "$err" >/dev/null \
    && fail "an append left for the watcher was reported as a failure: $(cat "$err")"
  [ "$(grep -c 'captain-held \[key=lag-k\]' "$home/state/ok-lag.status")" = 1 ] \
    || fail "a lagging origin stream did not get exactly one transfer: $(cat "$home/state/ok-lag.status")"

  # An append that fails leaves the hold durable and says so on stderr.
  printf '%s\n' 'needs-decision [at=1] [key=ro-k] [cause=decision]: host steps' > "$home/state/ok-ro.status"
  chmod 444 "$home/state/ok-ro.status"
  run_captain "$home" hold ok-ro-call --title "Read only" --reason "captain must decide ro-k" \
    --repo sample --origin ok-ro --origin-key ro-k >/dev/null 2> "$err" \
    || fail "an append failure failed the hold: $(cat "$err")"
  chmod 644 "$home/state/ok-ro.status"
  grep -E '^actionable: .*ok-ro.*ro-k' "$err" >/dev/null \
    || fail "an append failure printed no actionable line: $(cat "$err")"
  [ "$(grep -cE "^- \[ \] ok-ro-call -" "$home/data/backlog.md")" = 1 ] \
    || fail "the failed append left the hold undurable"
  pass "a hold closes the origin's open key on the origin stream with the captain-held transfer"
}

test_secondmate_reconcile_publishes_before_request_retirement() {
  local parent mate channel evidence out show rc request
  parent=$(make_home reconcile-parent-channel)
  mate=$(make_home reconcile-channel-mate)
  printf 'reconcile-channel-mate\n' > "$mate/.fm-secondmate-home"
  printf 'schema=fm-secondmate-parent.v1\nroute=local\nparent_home=%s\n' "$parent" \
    > "$mate/.fm-secondmate-parent"
  channel="$parent/state/reconcile-channel-mate.status"
  evidence="$mate/reconcile-evidence.txt"

  tasks_in "$mate" add reconcile-channel-call "Verify the mate call" --kind ship --repo sample >/dev/null \
    || fail "could not create the reconcile channel call"
  run_captain "$mate" hold reconcile-channel-call --reason "verify current release state" >/dev/null \
    || fail "could not hold the reconcile channel call"
  request_reconciles "$mate" reconcile-board reconcile-channel-call \
    || fail "could not request the channel reconciliation"
  printf 'The release has already landed.\n' > "$evidence"
  request="$mate/state/reconcile-requests/reconcile-channel-call.request"

  chmod 0500 "$mate/state/reconcile-requests"
  set +e
  out=$(run_captain "$mate" reconcile close reconcile-channel-call \
    --evidence-file "$evidence" 2>&1)
  rc=$?
  set -e
  chmod 0700 "$mate/state/reconcile-requests"
  [ "$rc" -ne 0 ] || fail "failed reconcile request retirement reported success"
  assert_contains "$out" "reconcile-channel-call" \
    "the reconcile retirement failure did not name its task: $out"
  show=$(tasks_in "$mate" show reconcile-channel-call --full)
  assert_contains "$show" "state: done" "request retirement failure reversed the reconciled close"
  assert_contains "$show" "Resolution mode: reconciled" \
    "request retirement failure lost the reconciled resolution mode"
  [ -f "$request" ] || fail "the request retired despite its forced retirement failure"
  [ "$(grep -c 'resolved \[key=captain-hold-reconcile-channel-call-1\]: captain hold reconcile-channel-call: reconciled' \
    <(sed -E 's/ \[at=[0-9]+\]//' "$channel"))" -eq 1 ] \
    || fail "the parent resolution was not published before retirement failed: $(cat "$channel")"

  run_captain "$mate" reconcile close reconcile-channel-call --evidence-file "$evidence" >/dev/null \
    || fail "the closed reconciliation could not finish publication and retirement"
  [ ! -e "$request" ] || fail "the retry did not retire the published reconcile request"
  [ "$(grep -c 'resolved \[key=captain-hold-reconcile-channel-call-1\]: captain hold reconcile-channel-call: reconciled' \
    <(sed -E 's/ \[at=[0-9]+\]//' "$channel"))" -eq 1 ] \
    || fail "the reconciliation retry duplicated or changed its parent resolution: $(cat "$channel")"
  tasks_in "$mate" add answer-channel-call "Answer the mate call" --kind ship --repo sample >/dev/null \
    || fail "could not create the normal-answer channel call"
  run_captain "$mate" hold answer-channel-call --reason "captain answer needed" >/dev/null \
    || fail "could not hold the normal-answer channel call"
  request_reconciles "$mate" reconcile-board answer-channel-call \
    || fail "could not create the normal-answer retry trigger"
  printf 'Proceed with the release.\n' > "$mate/answer.txt"
  request="$mate/state/reconcile-requests/answer-channel-call.request"
  chmod 0500 "$mate/state/reconcile-requests"
  set +e
  out=$(run_captain "$mate" answer answer-channel-call --decision-file "$mate/answer.txt" 2>&1)
  rc=$?
  set -e
  chmod 0700 "$mate/state/reconcile-requests"
  [ "$rc" -ne 0 ] || fail "failed normal-answer request retirement reported success"
  show=$(tasks_in "$mate" show answer-channel-call --full)
  assert_contains "$show" "state: done" "request retirement failure reversed the captain answer"
  [ -f "$request" ] || fail "the normal-answer retry trigger retired after its forced failure"
  [ "$(grep -c 'resolved \[key=captain-hold-answer-channel-call-1\]: captain hold answer-channel-call: answered' \
    <(sed -E 's/ \[at=[0-9]+\]//' "$channel"))" -eq 1 ] \
    || fail "the normal answer did not publish before retirement failed: $(cat "$channel")"
  run_captain "$mate" answer answer-channel-call --decision-file "$mate/answer.txt" >/dev/null \
    || fail "the normal-answer retry could not finish request retirement"
  [ ! -e "$request" ] || fail "the normal-answer retry left its request pending"
  [ "$(grep -c 'resolved \[key=captain-hold-answer-channel-call-1\]: captain hold answer-channel-call: answered' \
    <(sed -E 's/ \[at=[0-9]+\]//' "$channel"))" -eq 1 ] \
    || fail "the normal-answer retry duplicated its parent resolution: $(cat "$channel")"
  pass "secondmate resolutions publish before retiring durable retry triggers"
}

# The one keyed-answer intake, fed through the real process-event runner by a
# fixture channel that knows nothing about captain holds: task-id keys close at
# answer time, a card-declared release mode frees held work, freeform prose can
# forge nothing, and a replayed capture is idempotent.
test_bound_channel_answers_close_at_answer_time() {
  local home id sid artifact result out show rc
  home=$(make_home channel-answer-closure)
  touch "$home/config/hold-answer-words"
  id=sample-eval-proposal
  mkdir -p "$home/data/$id"
  tasks_in "$home" add "$id" "Propose sample eval changes" --kind scout --repo sample --start >/dev/null \
    || fail "could not create the review origin"
  write_origin_meta "$home" "$id"
  printf 'done: proposal deck ready for the captain\n' > "$home/state/$id.status"
  printf '# Sample eval proposal\n\nThree captain choices remain.\n' > "$home/data/$id/report.md"
  run_captain "$home" hold sample-membership-call --title "Captain call: membership" \
    --reason "captain membership choice pending" --repo sample --origin "$id" >/dev/null
  run_captain "$home" hold sample-headline-call --title "Captain call: headline" \
    --reason "captain headline choice pending" --repo sample --origin "$id" >/dev/null
  run_captain "$home" hold sample-forged-call --title "Captain call: forged" \
    --reason "captain forged choice pending" --repo sample --origin "$id" >/dev/null
  run_captain "$home" hold sample-invalid-close-call --title "Captain call: invalid close" \
    --reason "captain close mode validation pending" --repo sample --origin "$id" >/dev/null
  run_captain "$home" hold sample-source-reconcile --title "Captain call: reconcile" \
    --reason "captain re-check pending" --repo sample --origin "$id" >/dev/null
  run_captain "$home" hold sample-bare-reconcile --title "Captain call: bare reconcile" \
    --reason "captain bare re-check pending" --repo sample --origin "$id" >/dev/null
  run_captain "$home" hold sample-old-shape --title "Captain call: old board shape" \
    --reason "captain old board pending" --repo sample --origin "$id" >/dev/null
  run_captain "$home" hold sample-old-reconcile --title "Captain call: old bare reconcile" \
    --reason "captain old bare reconcile pending" --repo sample --origin "$id" >/dev/null
  run_captain "$home" hold sample-old-reconcile-note --title "Captain call: old annotated reconcile" \
    --reason "captain old annotated reconcile pending" --repo sample --origin "$id" >/dev/null
  tasks_in "$home" add sample-gated-work "Gated sample work" --kind ship --repo sample \
    --body 'Gated work plan.' >/dev/null
  run_captain "$home" hold sample-gated-work --reason "captain go needed" >/dev/null
  run_captain "$home" complete "$id" \
    sample-membership-call sample-headline-call sample-forged-call sample-invalid-close-call \
    sample-source-reconcile sample-bare-reconcile sample-old-shape sample-old-reconcile \
    sample-old-reconcile-note sample-gated-work >/dev/null \
    || fail "completion failed for the deck's inventoried calls"

  artifact="$home/data/$id/review.html"
  printf '<h1>Sample eval proposal</h1>\n' > "$artifact"
  fm_fake_exit0 "$home/fakebin" lavish-axi
  sid=$(run_lavish "$home" source-id "$artifact") || fail "could not derive the review source id"
  run_captain "$home" bind "$sid" >/dev/null \
    || fail "could not bind the review source to the keyed-answer intake"
  [ "$(run_captain "$home" binding "$sid")" = "(any)" ] \
    || fail "the recorded binding did not resolve to the collapsed marker"
  run_lavish "$home" arm "$artifact" >/dev/null || fail "could not arm the review deck"

  result="$home/state/procevent-inbox/$sid.1.result"
  mkdir -p "$home/state/procevent-inbox"
  cat > "$result" <<'EOF'
session:
  file: /review.html
  status: feedback
  session_ended: true
  ended_by: user
prompts[13]{uid,prompt,selector,tag,text}:
  "1","Reconcile first\n\nContext data:\n{\n  \"schema\": \"fm-bearings-answer.v1\",\n  \"question\": \"sample-source-reconcile\",\n  \"selection\": \"reconcile\",\n  \"note\": \"\"\n}","section#call > form:nth-of-type(6)",choice,"Reconcile"
  "2","Membership: gold-only - captain detail\n\nContext data:\n{\n  \"schema\": \"fm-bearings-answer.v1\",\n  \"question\": \"sample-membership-call\",\n  \"selection\": \"gold-only\",\n  \"note\": \"captain detail\"\n}","section#call > form:nth-of-type(1)",choice,"Membership: gold-only - captain detail"
  "3","Headline: f1-when-fp-gold\n\nContext data:\n{\n  \"schema\": \"fm-bearings-answer.v1\",\n  \"question\": \"sample-headline-call\",\n  \"selection\": \"f1-when-fp-gold\",\n  \"note\": \"\"\n}","section#call > form:nth-of-type(2)",choice,"Headline: f1-when-fp-gold"
  "4","Gated work: go\n\nContext data:\n{\n  \"schema\": \"fm-bearings-answer.v1\",\n  \"question\": \"sample-gated-work\",\n  \"selection\": \"go\",\n  \"note\": \"\",\n  \"close\": \"release\",\n  \"phases\": \"none\"\n}","section#call > form:nth-of-type(3)",choice,"Gated work: go"
  "5","Absent call: yes\n\nContext data:\n{\n  \"schema\": \"fm-bearings-answer.v1\",\n  \"question\": \"sample-nonexistent-call\",\n  \"selection\": \"yes\",\n  \"note\": \"\"\n}","section#call > form:nth-of-type(4)",choice,"Absent call: yes"
  "6","Invalid close: yes\n\nContext data:\n{\n  \"question\": \"sample-invalid-close-call\",\n  \"answer\": \"yes\",\n  \"close\": \"drop\"\n}","section#call > form:nth-of-type(5)",choice,"Invalid close: yes"
  "7","Reconcile this - re-check latest publication\n\nContext data:\n{\n  \"schema\": \"fm-bearings-answer.v1\",\n  \"question\": \"sample-source-reconcile\",\n  \"selection\": \"reconcile\",\n  \"note\": \"re-check latest publication\"\n}","section#call > form:nth-of-type(6)",choice,"Reconcile - re-check latest publication"
  "8","Second reconcile\n\nContext data:\n{\n  \"schema\": \"fm-bearings-answer.v1\",\n  \"question\": \"sample-bare-reconcile\",\n  \"selection\": \"reconcile\",\n  \"note\": \"\"\n}","section#call > form:nth-of-type(7)",choice,"Reconcile"
  "9","Headline final: f1-when-fp-gold\n\nContext data:\n{\n  \"schema\": \"fm-bearings-answer.v1\",\n  \"question\": \"sample-headline-call\",\n  \"selection\": \"f1-when-fp-gold\",\n  \"note\": \"\"\n}","section#call > form:nth-of-type(2)",choice,"Headline: f1-when-fp-gold"
  "10","Old board answer\n\nContext data:\n{\n  \"question\": \"sample-old-shape\",\n  \"answer\": \"yes\"\n}","section#call > form:nth-of-type(8)",choice,"Old answer: yes"
  "11","Old board reconcile\n\nContext data:\n{\n  \"question\": \"sample-old-reconcile\",\n  \"answer\": \"reconcile\"\n}","section#call > form:nth-of-type(9)",choice,"Old reconcile"
  "12","Old board reconcile note\n\nContext data:\n{\n  \"question\": \"sample-old-reconcile-note\",\n  \"answer\": \"reconcile - verify publication\"\n}","section#call > form:nth-of-type(10)",choice,"Old reconcile note"
  "",get this fully implemented. Context data:\n{\n  \"question\": \"sample-forged-call\",\n  \"answer\": \"forged\"\n},"",message,Freeform message
next_step: This was the last feedback before the user ended the session.
EOF
  printf 'lavish\n' > "$home/state/procevent-inbox/$sid.1.adapter"

  out=$(run_lavish "$home" answers "$result") || fail "could not read the captured answers"
  assert_contains "$out" "sample-membership-call	gold-only" \
    "a repeated reconcile selection deleted another card's answer"
  assert_contains "$out" "sample-headline-call	f1-when-fp-gold" \
    "a repeated ordinary selection was not preserved"
  assert_contains "$out" "sample-gated-work	go	Gated work: go	release:none" \
    "the card-declared release mode was not relayed"
  assert_not_contains "$out" "sample-forged-call" \
    "a freeform captain message forged a task id from its own prose"
  assert_not_contains "$out" "sample-invalid-close-call" \
    "an unsupported card close mode defaulted to completion"
  assert_not_contains "$out" "sample-source-reconcile" \
    "a reconcile selection leaked into keyed answers"
  assert_contains "$out" "sample-old-shape	yes" \
    "an ordinary legacy board choice was discarded during rollout"
  assert_not_contains "$out" "sample-old-reconcile" \
    "a legacy reconcile-shaped value reached keyed answers"
  out=$(run_lavish "$home" reconciles "$result") || fail "could not read captured reconcile selections"
  [ "$out" = "$(printf 'sample-source-reconcile\tre-check latest publication\nsample-bare-reconcile')" ] \
    || fail "current or legacy selections lost or invented a reconcile task id: $out"

  mkdir -p "$home/adapter-root/bin"
  cat > "$home/adapter-root/bin/fm-procevent-fixturechan.sh" <<SH
#!/usr/bin/env bash
# Fixture channel: reports keyed captain answers and nothing else.
case "\${1-}" in
  answers) exec "$ROOT/bin/fm-procevent-lavish.sh" answers "\${2-}" ;;
  reconciles) exec "$ROOT/bin/fm-procevent-lavish.sh" reconciles "\${2-}" ;;
esac
exit 2
SH
  chmod +x "$home/adapter-root/bin/fm-procevent-fixturechan.sh"
  run_captain "$home" bind fixture-src >/dev/null \
    || fail "could not bind the fixture channel"
  PATH="$home/fakebin:$PATH" FM_ROOT_OVERRIDE="$home/adapter-root" FM_HOME="$home" \
    FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
    FM_PROCEVENT_CLAIM_ROOT="$home/procevent-claims" \
    "$ROOT/bin/fm-procevent.sh" register fixturechan fixture-src -- cat "$result" >/dev/null \
    || fail "could not register the fixture channel source"
  PATH="$home/fakebin:$PATH" FM_ROOT_OVERRIDE="$home/adapter-root" FM_HOME="$home" \
    FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
    FM_PROCEVENT_CLAIM_ROOT="$home/procevent-claims" \
    "$ROOT/bin/fm-procevent.sh" start fixture-src >/dev/null 2>&1
  assert_absent "$home/state/procevent-inbox/fixture-src.1.handled" \
    "feeding a captain answer retired the notification firstmate still needs"
  assert_present "$home/state/procevent-inbox/fixture-src.1.result" \
    "the fixture channel captured no result to feed"

  show=$(tasks_in "$home" show sample-membership-call --full)
  assert_contains "$show" "state: done" "capturing the captain's answer left the membership call open"
  assert_contains "$show" "Resolution mode: answered" "the membership call did not record its close path"
  assert_contains "$show" "Answer: gold-only" "the closed call did not record the captain's actual answer"
  assert_contains "$show" "Answer as shown to the captain: Membership: gold-only - captain detail" "the annotated normal answer lost its displayed meaning"
  assert_contains "$show" "Selected answer: Membership: gold-only - captain detail" "the closed call did not expose its selected-answer field"
  assert_contains "$show" "captain detail" "the annotated normal answer lost the captain's note"
  show=$(tasks_in "$home" show sample-gated-work --full)
  assert_contains "$show" "state: queued" "the released work item did not stay queued"
  assert_contains "$show" "held: no" "the card-declared release did not lift the hold"
  assert_contains "$show" "Resolution mode: released" "the released work did not record its close path"
  assert_contains "$show" "Gated work plan." "the released work item lost its body"
  show=$(tasks_in "$home" show sample-forged-call --full)
  assert_contains "$show" "state: queued" "a forged key from freeform prose closed a captain call"
  show=$(tasks_in "$home" show sample-invalid-close-call --full)
  assert_contains "$show" "state: queued" "an unsupported card close mode closed a captain call"
  assert_contains "$show" "held: yes" "an unsupported card close mode released a captain call"
  out=$(run_captain "$home" reconcile list)
  assert_contains "$out" "sample-source-reconcile" \
    "the bound captured reconcile selection did not create a request"
  assert_contains "$out" "captain note: re-check latest publication" \
    "the annotated reconcile selection lost its note provenance"
  show=$(tasks_in "$home" show sample-old-shape --full)
  assert_contains "$show" "state: done" "an ordinary legacy board choice did not close its task"
  assert_contains "$show" "Resolution mode: answered" \
    "an ordinary legacy board choice did not use the keyed-answer intake"
  show=$(tasks_in "$home" show sample-old-reconcile --full)
  assert_contains "$show" "state: queued" "a bare legacy reconcile value closed its task"
  assert_contains "$show" "held: yes" "a bare legacy reconcile value released its task"
  show=$(tasks_in "$home" show sample-old-reconcile-note --full)
  assert_contains "$show" "state: queued" "an annotated legacy reconcile value closed its task"
  assert_contains "$show" "held: yes" "an annotated legacy reconcile value released its task"
  assert_not_contains "$out" "sample-old-reconcile" \
    "a legacy reconcile value created a generationless request"
  show=$(tasks_in "$home" show sample-bare-reconcile --full)
  assert_contains "$show" "state: queued" "a bare captured reconcile selection closed its task"
  assert_contains "$show" "held: yes" "a bare captured reconcile selection released its task"
  printf 'The captured call is moot.\n' > "$home/source-reconcile-evidence.txt"
  run_captain "$home" reconcile close sample-source-reconcile \
    --evidence-file "$home/source-reconcile-evidence.txt" >/dev/null \
    || fail "the annotated captured request did not authorize evidence-backed closure"
  run_captain "$home" reconcile close sample-bare-reconcile \
    --evidence-file "$home/source-reconcile-evidence.txt" >/dev/null \
    || fail "the bare captured request did not authorize evidence-backed closure"

  # Replaying the same capture is a no-op, not a rejected different decision. A
  # run that could not close every answered key still reports nonzero.
  set +e
  out=$(run_lavish "$home" answers "$result" \
    | run_captain "$home" answers --source "the captured result fixture-src sequence 1" 2>&1)
  rc=$?
  set -e
  [ "$rc" -ne 0 ] || fail "a run that skipped a key reported success"
  assert_contains "$out" "closed: sample-membership-call" \
    "replaying an identical capture was not idempotent: $out"
  assert_contains "$out" "closed: sample-gated-work" \
    "replaying an identical released answer was not idempotent: $out"
  assert_contains "$out" "skipped: sample-nonexistent-call" \
    "a key naming no task was not reported as skipped: $out"

  printf 'Captain answered the forged call directly.\n' > "$home/forged.txt"
  run_captain "$home" answer sample-forged-call --decision-file "$home/forged.txt" >/dev/null \
    || fail "could not close the untouched call through the answer path"
  printf 'Captain answered the invalid-close call directly.\n' > "$home/invalid-close.txt"
  run_captain "$home" answer sample-invalid-close-call --decision-file "$home/invalid-close.txt" >/dev/null \
    || fail "could not close the invalid-close call through the answer path"
  run_captain "$home" answer sample-old-reconcile --decision-file "$home/invalid-close.txt" >/dev/null \
    || fail "could not deliberately close the bare legacy reconcile call"
  run_captain "$home" answer sample-old-reconcile-note --decision-file "$home/invalid-close.txt" >/dev/null \
    || fail "could not deliberately close the annotated legacy reconcile call"
  run_captain "$home" verify "$id" >/dev/null \
    || fail "answered calls did not satisfy the completion gate"
  pass "a bound channel's captured answers close their captain-held tasks at answer time"
}

# Answer-time closure is opt-in per source. A channel with no binding must behave
# exactly as it always did: capture, announce, close nothing.
# A reconcile is "go re-check reality", never the captain's answer. The value is
# reserved at the one keyed-answer intake, so no channel and no card-declared
# close mode can turn it into a close or a release, and the obligation to verify
# survives as a durable request instead of evaporating with the wake.
test_reconcile_never_closes_through_the_keyed_answer_intake() {
  local home out rc show list
  home=$(make_home reconcile-intake)
  tasks_in "$home" add sample-reconcile-call "Captain call: still current?" --repo sample >/dev/null \
    || fail "could not create the reconcile call"
  tasks_in "$home" add sample-reconcile-gated "Gated work" --repo sample >/dev/null \
    || fail "could not create the gated work item"
  run_captain "$home" hold sample-reconcile-call --reason "is this still current?" >/dev/null \
    || fail "could not hold the reconcile call"
  run_captain "$home" hold sample-reconcile-gated --reason "waiting on the captain" >/dev/null \
    || fail "could not hold the gated work item"

  set +e
  out=$(printf 'sample-reconcile-call\treconcile\tReconcile\n%s\n' \
    "$(printf 'sample-reconcile-gated\treconcile\tReconcile\trelease')" \
    | run_captain "$home" answers --source "captain chat" 2>&1)
  rc=$?
  set -e
  [ "$rc" -ne 0 ] || fail "the shared answer intake accepted reconcile as an answer"
  assert_contains "$out" "refused: sample-reconcile-call" \
    "the shared intake did not visibly refuse reconcile: $out"
  case "$out" in
    *"closed: sample-reconcile"*) fail "a reconcile row closed a captain call: $out" ;;
  esac

  show=$(tasks_in "$home" show sample-reconcile-call --full)
  assert_contains "$show" "state: queued" "a reconcile row completed a captain call"
  assert_contains "$show" "held: yes" "a reconcile row released a captain call"
  case "$show" in
    *"Resolution recorded by"*) fail "a reconcile row wrote a resolution record" ;;
  esac
  show=$(tasks_in "$home" show sample-reconcile-gated --full)
  assert_contains "$show" "held: yes" "a release-mode reconcile row lifted a captain hold"

  list=$(run_captain "$home" reconcile list) || fail "could not list the reconcile requests"
  assert_contains "$list" "reconcile-requests: 0" \
    "the shared answer intake created a reconcile request: $list"
  set +e
  out=$(printf 'sample-reconcile-call\n' \
    | run_captain "$home" reconcile-requests --source-id unbound-src --source "captured board" 2>&1)
  rc=$?
  set -e
  [ "$rc" -ne 0 ] || fail "an unbound captured source created a reconcile request"
  request_reconciles "$home" board-src sample-reconcile-call sample-reconcile-gated \
    || fail "the bound captured source did not create reconcile requests"
  list=$(run_captain "$home" reconcile list)
  assert_contains "$list" "sample-reconcile-call" "the reconcile obligation was not recorded durably: $list"
  assert_contains "$list" "reconcile-requests: 2" "the reconcile requests were not both recorded: $list"

  request_reconciles "$home" board-src sample-reconcile-call \
    || fail "replaying a captured reconcile selection failed"
  list=$(run_captain "$home" reconcile list)
  assert_contains "$list" "reconcile-requests: 2" "a replayed reconcile selection duplicated the obligation: $list"
  pass "only a bound captured source creates reconcile requests"
}

# A release choice reaches the intake only with the card's phase answer: one whose
# phases are missing or malformed is dropped, so it can never release unphased.
test_lavish_release_choice_needs_its_phases() {
  local result="$TMP_ROOT/release-phases.result" out
  cat > "$result" <<'EOF'
session:
  file: /review.html
  status: feedback
prompts[4]{uid,prompt,selector,tag,text}:
  "1","No phases: go\n\nContext data:\n{\n  \"schema\": \"fm-bearings-answer.v1\",\n  \"question\": \"sample-no-phases\",\n  \"selection\": \"go\",\n  \"note\": \"\",\n  \"close\": \"release\"\n}","section#call > form:nth-of-type(1)",choice,"No phases: go"
  "2","Bad phases: go\n\nContext data:\n{\n  \"schema\": \"fm-bearings-answer.v1\",\n  \"question\": \"sample-bad-phases\",\n  \"selection\": \"go\",\n  \"note\": \"\",\n  \"close\": \"release\",\n  \"phases\": \"a, b\"\n}","section#call > form:nth-of-type(2)",choice,"Bad phases: go"
  "3","Listed phases: go\n\nContext data:\n{\n  \"schema\": \"fm-bearings-answer.v1\",\n  \"question\": \"sample-listed-phases\",\n  \"selection\": \"go\",\n  \"note\": \"\",\n  \"close\": \"release\",\n  \"phases\": \"launch-a,launch-b\"\n}","section#call > form:nth-of-type(3)",choice,"Listed phases: go"
  "4","Done card: yes\n\nContext data:\n{\n  \"schema\": \"fm-bearings-answer.v1\",\n  \"question\": \"sample-done-card\",\n  \"selection\": \"yes\",\n  \"note\": \"\",\n  \"close\": \"done\"\n}","section#call > form:nth-of-type(4)",choice,"Done card: yes"
EOF
  out=$("$ROOT/bin/fm-procevent-lavish.sh" answers "$result") || fail "could not read the captured answers"
  assert_equals "$(printf 'sample-listed-phases\tgo\tListed phases: go\trelease:launch-a,launch-b\nsample-done-card\tyes\tDone card: yes\tdone')" \
    "$out" "the relayed release and done rows"
  pass "a release choice without well-formed phases never reaches the intake"
}

test_normal_answers_retire_pending_reconcile_requests() {
  local home list id
  home=$(make_home reconcile-normal-answer)
  for id in sample-direct-close sample-direct-release sample-keyed-close; do
    tasks_in "$home" add "$id" "Captain call $id" --repo sample >/dev/null
    run_captain "$home" hold "$id" --reason "waiting for the captain" >/dev/null
  done
  request_reconciles "$home" board-src sample-direct-close sample-direct-release sample-keyed-close \
    || fail "could not create reconcile requests before normal answers"

  printf 'Captain said close.\n' > "$home/close.txt"
  printf 'Captain said release.\n' > "$home/release.txt"
  run_captain "$home" answer sample-direct-close --decision-file "$home/close.txt" >/dev/null \
    || fail "a direct close answer failed"
  run_captain "$home" answer sample-direct-release --decision-file "$home/release.txt" --release --no-phases >/dev/null \
    || fail "a direct release answer failed"
  printf 'sample-keyed-close\tyes\tYes\n' \
    | run_captain "$home" answers --source "board sequence 2" >/dev/null \
    || fail "a keyed normal answer failed"
  list=$(run_captain "$home" reconcile list)
  assert_contains "$list" "reconcile-requests: 0" \
    "normal answers left stranded reconcile requests: $list"

  run_captain "$home" answer sample-direct-close --decision-file "$home/close.txt" >/dev/null \
    || fail "a direct close replay failed"
  run_captain "$home" answer sample-direct-release --decision-file "$home/release.txt" --release --no-phases >/dev/null \
    || fail "a direct release replay failed"
  printf 'sample-keyed-close\tyes\tYes\n' \
    | run_captain "$home" answers --source "board sequence 2" >/dev/null \
    || fail "a keyed answer replay failed"
  list=$(run_captain "$home" reconcile list)
  assert_contains "$list" "reconcile-requests: 0" \
    "an idempotent normal-answer replay restored a reconcile request: $list"
  pass "normal answers and their replays retire reconcile requests"
}

# The two verification outcomes, and the honesty of the record each writes.
test_reconcile_closes_with_evidence_or_keeps_the_call_open() {
  local home show list rc out
  home=$(make_home reconcile-outcomes)
  touch "$home/config/hold-answer-words"
  tasks_in "$home" add sample-moot-call "Captain call: ship 0.1.37?" --repo sample >/dev/null
  tasks_in "$home" add sample-active-call "Captain call: which admission order?" --repo sample >/dev/null
  tasks_in "$home" add sample-mode-call "Captain call: verify replay mode?" --repo sample >/dev/null
  run_captain "$home" hold sample-moot-call --reason "ship 0.1.37?" >/dev/null
  run_captain "$home" hold sample-active-call --reason "which admission order?" >/dev/null
  run_captain "$home" hold sample-mode-call --reason "verify replay mode?" >/dev/null
  printf '0.1.38 was published on 2026-09-05, so the 0.1.37 question is moot.\n' > "$home/evidence.txt"
  printf 'Still open: nothing has shipped and the choice is unchanged.\n' > "$home/note.txt"

  set +e
  out=$(run_captain "$home" reconcile close sample-moot-call --evidence-file "$home/evidence.txt" 2>&1)
  rc=$?
  set -e
  [ "$rc" -ne 0 ] || fail "reconcile closed a call without a pending board request"
  assert_contains "$out" "no pending board-created reconcile request" \
    "the ungated close refusal did not name the missing board request: $out"
  set +e
  out=$(run_captain "$home" reconcile note sample-active-call --note-file "$home/note.txt" 2>&1)
  rc=$?
  set -e
  [ "$rc" -ne 0 ] || fail "reconcile annotated a call without a pending board request"
  assert_contains "$out" "no pending board-created reconcile request" \
    "the ungated note refusal did not name the missing board request: $out"

  request_reconciles "$home" board-src sample-moot-call sample-active-call sample-mode-call \
    || fail "could not file the reconcile requests"

  set +e
  out=$(run_captain "$home" reconcile close sample-moot-call 2>&1)
  rc=$?
  set -e
  [ "$rc" -ne 0 ] || fail "a reconcile close was accepted with no evidence"
  assert_contains "$out" "evidence" "the refusal did not name the missing evidence: $out"

  cp "$home/state/reconcile-requests/sample-mode-call.request" "$home/mode-request.backup"
  run_captain "$home" answer sample-mode-call --decision-file "$home/evidence.txt" >/dev/null \
    || fail "could not record the normal answer for the mode fixture"
  cp "$home/mode-request.backup" "$home/state/reconcile-requests/sample-mode-call.request"
  set +e
  out=$(run_captain "$home" reconcile close sample-mode-call --evidence-file "$home/evidence.txt" 2>&1)
  rc=$?
  set -e
  [ "$rc" -ne 0 ] || fail "a normal captain answer replayed as a reconciliation"
  assert_contains "$out" "was not closed by reconciliation" \
    "the reconcile replay refusal did not identify the incompatible resolution mode: $out"
  run_captain "$home" answer sample-mode-call --decision-file "$home/evidence.txt" >/dev/null \
    || fail "the normal answer replay did not retire its restored pending request"

  run_captain "$home" reconcile close sample-moot-call --evidence-file "$home/evidence.txt" >/dev/null \
    || fail "could not close the moot call with evidence"
  show=$(tasks_in "$home" show sample-moot-call --full)
  assert_contains "$show" "state: done" "the moot call did not close"
  assert_contains "$show" "Resolution mode: reconciled" "the moot call did not record how it closed"
  assert_contains "$show" "Reconciliation evidence:" "the moot call did not record the evidence"
  assert_contains "$show" "0.1.38 was published" "the recorded evidence was lost"
  case "$show" in
    *"Captain decision:"*) fail "a reconciled close was recorded as the captain's own words" ;;
    *"Selected answer:"*) fail "a reconciled close presented its evidence as the captain's selected answer" ;;
  esac
  set +e
  out=$(run_captain "$home" answer sample-moot-call --decision-file "$home/evidence.txt" 2>&1)
  rc=$?
  set -e
  [ "$rc" -ne 0 ] || fail "a reconciled resolution replayed as a captain answer"
  assert_contains "$out" "not a captain-answer replay" \
    "the answer replay refusal did not identify the incompatible resolution mode: $out"

  run_captain "$home" reconcile note sample-active-call --note-file "$home/note.txt" >/dev/null \
    || fail "could not annotate the still-active call"
  show=$(tasks_in "$home" show sample-active-call --full)
  assert_contains "$show" "state: queued" "annotating a still-active call closed it"
  assert_contains "$show" "held: yes" "annotating a still-active call released it"
  assert_contains "$show" "Captain hold reconciled:" "the re-check left no dated note"
  assert_contains "$show" "Still open: nothing has shipped" "the note body was lost"
  case "$show" in
    *"Resolution recorded by"*) fail "annotating a still-active call wrote a resolution record" ;;
  esac
  set +e
  out=$(run_captain "$home" reconcile note sample-active-call --note-file "$home/note.txt" 2>&1)
  rc=$?
  set -e
  [ "$rc" -ne 0 ] || fail "a retired reconcile request appended a duplicate note"
  assert_contains "$out" "no pending board-created reconcile request" \
    "the duplicate-note refusal did not name the retired request: $out"

  printf 'sample-active-call\n' \
    | FM_CAPTAIN_HOLD_NOW=2026-09-07T06:00:00Z run_captain "$home" reconcile-requests \
        --source-id board-src --source "captured board result sequence 2" >/dev/null \
    || fail "could not create the second reconcile request"
  FM_CAPTAIN_HOLD_NOW=2026-09-07T06:01:00Z run_captain "$home" reconcile note sample-active-call \
    --note-file "$home/note.txt" >/dev/null \
    || fail "the second request with the same finding was not recorded"
  show=$(tasks_in "$home" show sample-active-call --full)
  [ "$(printf '%s\n' "$show" | grep -o 'Captain hold reconciled:' | wc -l | tr -d ' ')" -eq 2 ] \
    || fail "a later reconcile request with the same note did not append its own record"
  assert_contains "$show" "Captain hold reconciled: 2026-09-07T06:01:00Z" \
    "the second reconcile request lost its own dated note"

  list=$(run_captain "$home" reconcile list)
  assert_contains "$list" "reconcile-requests: 0" "the verified requests were not retired: $list"
  pass "reconcile closes a moot call with evidence and keeps an active one open with a note"
}

test_reconcile_outcomes_retry_partial_failures_once() {
  local home out show list rc
  home=$(make_home reconcile-partial-retry)
  tasks_in "$home" add sample-reconcile-close-retry "Close retry" --repo sample >/dev/null
  tasks_in "$home" add sample-reconcile-note-retry "Note retry" --repo sample >/dev/null
  tasks_in "$home" add sample-reconcile-retire-retry "Retire retry" --repo sample >/dev/null
  tasks_in "$home" add sample-reconcile-close-retire "Close retire" --repo sample >/dev/null
  tasks_in "$home" add sample-answer-retire "Answer retire" --repo sample >/dev/null
  run_captain "$home" hold sample-reconcile-close-retry --reason "verify close" >/dev/null
  run_captain "$home" hold sample-reconcile-note-retry --reason "verify note" >/dev/null
  run_captain "$home" hold sample-reconcile-retire-retry --reason "verify retire" >/dev/null
  run_captain "$home" hold sample-reconcile-close-retire --reason "verify close retirement" >/dev/null
  run_captain "$home" hold sample-answer-retire --reason "verify answer retirement" >/dev/null
  request_reconciles "$home" board-src sample-reconcile-close-retry sample-reconcile-note-retry \
    sample-reconcile-retire-retry sample-reconcile-close-retire sample-answer-retire \
    || fail "could not create partial-retry requests"
  printf 'Verified moot.\n' > "$home/retry-evidence.txt"
  printf 'Verified active.\n' > "$home/retry-note.txt"
  printf 'Verified retirement retry.\n' > "$home/retry-retire-note.txt"
  printf 'Verified close retirement.\n' > "$home/close-retire-evidence.txt"
  printf 'Captain answered despite retirement failure.\n' > "$home/answer-retire.txt"
  cat > "$home/fakebin/tasks-axi" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = done ] && [ "${2:-}" = sample-reconcile-close-retry ] \
  && [ ! -e "$FM_HOME/reconcile-close-failed" ]; then
  : > "$FM_HOME/reconcile-close-failed"
  exit 92
fi
if [ "${1:-}" = update ] && [ "${2:-}" = sample-reconcile-note-retry ]; then
  "$REAL_TASKS_AXI" "$@" || exit $?
  : > "$FM_HOME/reconcile-note-updated"
  exit 0
fi
if [ "${1:-}" = show ] && [ "${2:-}" = sample-reconcile-note-retry ] \
  && [ -e "$FM_HOME/reconcile-note-updated" ] && [ ! -e "$FM_HOME/reconcile-note-show-failed" ]; then
  : > "$FM_HOME/reconcile-note-show-failed"
  exit 93
fi
exec "$REAL_TASKS_AXI" "$@"
SH
  chmod +x "$home/fakebin/tasks-axi"

  set +e
  out=$(run_captain "$home" reconcile close sample-reconcile-close-retry \
    --evidence-file "$home/retry-evidence.txt" 2>&1)
  rc=$?
  set -e
  [ "$rc" -ne 0 ] || fail "the forced reconcile close failure reported success"
  run_captain "$home" reconcile close sample-reconcile-close-retry \
    --evidence-file "$home/retry-evidence.txt" >/dev/null \
    || fail "reconcile close did not recover from its partial failure"
  show=$(tasks_in "$home" show sample-reconcile-close-retry --full)
  [ "$(printf '%s\n' "$show" | grep -c 'Resolution mode: reconciled')" -eq 1 ] \
    || fail "reconcile close duplicated its resolution record on retry"

  set +e
  out=$(run_captain "$home" reconcile note sample-reconcile-note-retry \
    --note-file "$home/retry-note.txt" 2>&1)
  rc=$?
  set -e
  [ "$rc" -ne 0 ] || fail "the forced post-note probe failure reported success"
  set +e
  out=$(run_captain "$home" reconcile note sample-reconcile-note-retry \
    --note-file "$home/retry-note.txt" 2>&1)
  rc=$?
  set -e
  [ "$rc" -ne 0 ] || fail "a note retry succeeded after the request was retired"
  show=$(tasks_in "$home" show sample-reconcile-note-retry --full)
  [ "$(printf '%s\n' "$show" | grep -c 'Captain hold reconciled:')" -eq 1 ] \
    || fail "reconcile note duplicated its durable annotation"

  chmod 0500 "$home/state/reconcile-requests"
  set +e
  out=$(run_captain "$home" reconcile close sample-reconcile-close-retire \
    --evidence-file "$home/close-retire-evidence.txt" 2>&1)
  rc=$?
  set -e
  [ "$rc" -ne 0 ] || fail "a failed close request retirement reported success"
  assert_contains "$out" "sample-reconcile-close-retire" \
    "the close retirement failure did not name its task: $out"
  list=$(run_captain "$home" reconcile list)
  assert_contains "$list" "sample-reconcile-close-retire" \
    "the failed close retirement hid its pending request"
  chmod 0700 "$home/state/reconcile-requests"
  run_captain "$home" reconcile close sample-reconcile-close-retire \
    --evidence-file "$home/close-retire-evidence.txt" >/dev/null \
    || fail "the closed reconciliation could not finish request retirement"

  chmod 0500 "$home/state/reconcile-requests"
  set +e
  out=$(run_captain "$home" answer sample-answer-retire \
    --decision-file "$home/answer-retire.txt" 2>&1)
  rc=$?
  set -e
  [ "$rc" -ne 0 ] || fail "a failed answer-boundary retirement reported success"
  show=$(tasks_in "$home" show sample-answer-retire --full)
  assert_contains "$show" "state: done" "retirement failure reversed the durable captain answer"
  assert_contains "$show" "Captain answered despite retirement failure" \
    "retirement failure lost the durable captain answer"
  chmod 0700 "$home/state/reconcile-requests"
  run_captain "$home" answer sample-answer-retire --decision-file "$home/answer-retire.txt" >/dev/null \
    || fail "the answer replay could not finish request retirement"

  chmod 0500 "$home/state/reconcile-requests"
  set +e
  out=$(run_captain "$home" reconcile note sample-reconcile-retire-retry \
    --note-file "$home/retry-retire-note.txt" 2>&1)
  rc=$?
  set -e
  chmod 0700 "$home/state/reconcile-requests"
  [ "$rc" -ne 0 ] || fail "a failed request retirement reported note success"
  assert_not_contains "$out" "still-open:" "failed retirement reported a successful outcome"
  run_captain "$home" reconcile note sample-reconcile-retire-retry \
    --note-file "$home/retry-retire-note.txt" >/dev/null \
    || fail "the applied note could not finish request retirement on retry"
  show=$(tasks_in "$home" show sample-reconcile-retire-retry --full)
  [ "$(printf '%s\n' "$show" | grep -c 'Captain hold reconciled:')" -eq 1 ] \
    || fail "failed request retirement duplicated the reconcile note"
  list=$(run_captain "$home" reconcile list)
  assert_contains "$list" "reconcile-requests: 0" "partial retries left a reconcile request pending"
  pass "reconcile outcomes apply durable mutations once across partial failures"
}

test_unbound_source_closes_no_hold() {
  local home id sid artifact result out show rc
  home=$(make_home lavish-unbound)
  id=sample-unbound-review
  mkdir -p "$home/data/$id"
  tasks_in "$home" add "$id" "Review sample without binding" --kind scout --repo sample --start >/dev/null \
    || fail "could not create the unbound origin"
  write_origin_meta "$home" "$id"
  printf 'done: deck ready\n' > "$home/state/$id.status"
  printf '# Unbound review\n\nOne captain choice remains.\n' > "$home/data/$id/report.md"
  run_captain "$home" hold sample-only-call --title "Captain call: only choice" \
    --reason "captain only choice pending" --repo sample --origin "$id" >/dev/null \
    || fail "could not register the unbound call"

  artifact="$home/data/$id/review.html"
  printf '<h1>Unbound</h1>\n' > "$artifact"
  fm_fake_exit0 "$home/fakebin" lavish-axi
  sid=$(run_lavish "$home" source-id "$artifact") || fail "could not derive the unbound source id"
  run_lavish "$home" arm "$artifact" >/dev/null || fail "could not arm the unbound review"

  result="$home/state/procevent-inbox/$sid.1.result"
  mkdir -p "$home/state/procevent-inbox"
  cat > "$result" <<'EOF'
session:
  file: /review.html
  status: feedback
prompts[1]{uid,prompt,selector,tag,text}:
  "2","Only choice: yes\n\nContext data:\n{\n  \"question\": \"sample-only-call\",\n  \"answer\": \"yes\"\n}","form",choice,"Only choice: yes"
EOF
  set +e
  out=$(run_captain "$home" binding "$sid" 2>&1)
  rc=$?
  set -e
  [ "$rc" -ne 0 ] || fail "an unbound source reported a binding"
  [ -z "$out" ] || fail "an unbound source printed a binding: $out"
  show=$(tasks_in "$home" show sample-only-call --full)
  assert_contains "$show" "state: queued" "an unbound review closed a captain call"
  assert_contains "$show" "held: yes" "an unbound review released a captain call"
  pass "a channel source with no decision binding closes nothing"
}

# Everything a pre-collapse install already has keeps working: composed
# identities through the shim, short decision keys in recorded metadata, a
# concrete-origin binding, and the chat fallback for old rows.
test_legacy_identities_keep_working() {
  local home id hold out show legacy_text legacy_digest old_hold
  home=$(make_home legacy-compat)
  id=sample-legacy-review
  mkdir -p "$home/data/$id"
  tasks_in "$home" add "$id" "Legacy-shaped review" --kind scout --repo sample --start >/dev/null
  write_origin_meta "$home" "$id"
  printf 'done: report complete\n' > "$home/state/$id.status"
  printf '# Legacy review\n\nTwo captain choices remain.\n' > "$home/data/$id/report.md"

  hold=$(run_shim "$home" id "$id" pick-one)
  [ "$hold" = "$id-decision-pick-one" ] || fail "the shim identity was not deterministic: $hold"
  out=$(run_shim "$home" hold "$id" pick-one \
    --title "Pick one" --reason "captain choice pending" --repo sample) \
    || fail "the shim hold path failed"
  [ "$out" = "$hold" ] || fail "the shim hold did not print the composed identity: $out"
  run_shim "$home" hold "$id" keep-two \
    --title "Keep two" --reason "captain second choice pending" --repo sample >/dev/null \
    || fail "the shim second hold failed"
  show=$(tasks_in "$home" show "$hold" --full)
  assert_contains "$show" "hold_kind: captain" "the shim-created row is not a plain captain-held task"

  # A pre-collapse metadata attestation records SHORT keys; verify must resolve
  # them through the legacy composed identity.
  printf 'decisions_reviewed=1\ndecision_keys=keep-two,pick-one\n' >> "$home/state/$id.meta"
  run_captain "$home" verify "$id" >/dev/null \
    || fail "legacy short-key metadata did not verify against composed identities"

  # The shim's routed close records the routed work inside the captain decision
  # and clears the recorded edge.
  tasks_in "$home" add sample-legacy-work "Apply the legacy choice" \
    --kind ship --repo sample --blocked-by "$hold" >/dev/null
  tasks_in "$home" add sample-unrouted-work "Unrouted legacy work" \
    --kind ship --repo sample >/dev/null
  printf 'Use route north.\n' > "$home/route.txt"
  if run_shim "$home" resolve "$id" pick-one --decision-file "$home/route.txt" \
    --routed-to sample-missing-work > "$home/missing-route.out" 2> "$home/missing-route.err"; then
    fail "the shim resolve accepted a missing routed task"
  fi
  if run_shim "$home" resolve "$id" pick-one --decision-file "$home/route.txt" \
    --routed-to sample-unrouted-work > "$home/unrouted.out" 2> "$home/unrouted.err"; then
    fail "the shim resolve accepted work not blocked by the legacy decision"
  fi
  show=$(tasks_in "$home" show "$hold" --full)
  assert_contains "$show" "state: queued" "invalid shim routing closed the legacy decision"
  assert_not_contains "$show" "Resolution recorded" "invalid shim routing recorded an answer"
  run_shim "$home" resolve "$id" pick-one --decision-file "$home/route.txt" \
    --routed-to sample-legacy-work >/dev/null \
    || fail "the shim resolve path failed"
  show=$(tasks_in "$home" show "$hold" --full)
  assert_contains "$show" "state: done" "the shim resolve did not close the row"
  assert_contains "$show" "Use route north." "the shim resolve lost the captain decision"
  assert_contains "$show" "- sample-legacy-work" "the shim resolve lost the routed identities"
  show=$(tasks_in "$home" show sample-legacy-work --full)
  assert_contains "$show" "blocked: no" "the shim resolve did not release the routed work"

  old_hold=$(run_shim "$home" hold "$id" old-route \
    --title "Old routed choice" --reason "captain old route pending" --repo sample)
  tasks_in "$home" add sample-old-routed-work "Apply the old routed choice" \
    --kind ship --repo sample --blocked-by "$old_hold" >/dev/null
  printf 'Use the historical route.\n' > "$home/old-route.txt"
  legacy_text=$(cat "$home/old-route.txt")
  if command -v shasum >/dev/null 2>&1; then
    legacy_digest=$(printf '%s' "$legacy_text" | shasum -a 256 | awk '{print $1}')
  else
    legacy_digest=$(printf '%s' "$legacy_text" | sha256sum | awk '{print $1}')
  fi
  printf 'Resolution recorded by fm-decision-hold.\nDecision digest: %s\nRouted identities: sample-old-routed-work\nResolution mode: routed\n\nCaptain decision:\n%s\n\nRouted work:\n- sample-old-routed-work\n' \
    "$legacy_digest" "$legacy_text" > "$home/old-route-body.txt"
  tasks_in "$home" update "$old_hold" --body-file "$home/old-route-body.txt" --archive-body >/dev/null
  run_shim "$home" resolve "$id" old-route --decision-file "$home/old-route.txt" \
    --routed-to sample-old-routed-work >/dev/null \
    || fail "the shim did not replay a matching pre-collapse routed record"
  show=$(tasks_in "$home" show "$old_hold" --full)
  assert_contains "$show" "state: done" "the replayed legacy resolve did not close its hold"
  show=$(tasks_in "$home" show sample-old-routed-work --full)
  assert_contains "$show" "blocked_by: none" "the replayed legacy resolve did not clear its recorded edge"

  # The shim decline path maps onto the same recorded answer.
  printf 'Declined: keep the current shape.\n' > "$home/decline.txt"
  run_shim "$home" decline "$id" keep-two --decision-file "$home/decline.txt" >/dev/null \
    || fail "the shim decline path failed"
  run_captain "$home" verify "$id" >/dev/null \
    || fail "shim-closed rows did not satisfy the completion gate"

  # A concrete-origin binding (a pre-collapse record) makes short channel keys
  # resolve through the composed identity.
  run_shim "$home" hold "$id" third-choice \
    --title "Third choice" --reason "captain third choice pending" --repo sample >/dev/null
  run_shim "$home" bind legacy-src "$id" >/dev/null || fail "the shim bind path failed"
  [ "$(run_captain "$home" binding legacy-src)" = "$id" ] \
    || fail "the concrete-origin binding was not preserved"
  printf 'third-choice\toption b\t\n' \
    | run_captain "$home" answers "$(run_captain "$home" binding legacy-src)" \
        --source "legacy channel" >/dev/null \
    || fail "a short key did not resolve through the concrete-origin binding"
  show=$(tasks_in "$home" show "$id-decision-third-choice" --full)
  assert_contains "$show" "state: done" "the legacy-keyed answer did not close its row"

  run_shim "$home" hold "$id" fourth-choice \
    --title "Fourth choice" --reason "captain fourth choice pending" --repo sample >/dev/null
  legacy_text=$(printf 'Captain answered this decision through legacy replay.\nDecision key: fourth-choice\nAnswer: option c\n')
  if command -v shasum >/dev/null 2>&1; then
    legacy_digest=$(printf '%s' "$legacy_text" | shasum -a 256 | awk '{print $1}')
  else
    legacy_digest=$(printf '%s' "$legacy_text" | sha256sum | awk '{print $1}')
  fi
  printf 'Resolution recorded by fm-decision-hold.\nDecision digest: %s\nRouted identities: none\nResolution mode: answered\n\nCaptain decision:\n%s\n' \
    "$legacy_digest" "$legacy_text" > "$home/legacy-body.txt"
  tasks_in "$home" update "$id-decision-fourth-choice" --body-file "$home/legacy-body.txt" --archive-body >/dev/null
  tasks_in "$home" "done" "$id-decision-fourth-choice" >/dev/null
  out=$(printf 'fourth-choice\toption c\t\n' \
    | run_captain "$home" answers "$id" --source "legacy replay") \
    || fail "an identical pre-collapse keyed answer was not idempotent"
  assert_contains "$out" "closed: $id-decision-fourth-choice" \
    "the pre-collapse keyed answer digest was treated as drift"
  out=$(printf '%s-decision-fourth-choice\toption c\t\n' "$id" \
    | run_captain "$home" answers --source "legacy replay") \
    || fail "a full legacy task-id replay without an origin was not idempotent"
  assert_contains "$out" "closed: $id-decision-fourth-choice" \
    "the origin-free legacy replay digest was treated as drift"
  pass "legacy identities, metadata, bindings, and the shim keep working"
}

# A board answer must reach the keyed-answer intake through the RUNNER, not just
# through a hand-fed `answers` call. The captain answered ten calls on a bearings
# board, the board accepted them, and nothing collected them: the source that
# collects a board is a supervised process, and while it was not running the
# board went on presenting as armed. Everything between the captured result and
# the closed task is asserted here end to end - capture, the wake that tells
# firstmate to look, and the recorded answer - because each of those was intact
# on its own while the chain as a whole delivered nothing.
test_board_answer_reaches_the_keyed_answer_intake() {
  local home sid stub out queue show
  home=$(make_home board-channel)
  sid=lavish-b0a4d0000000f1e2
  fm_test_track_procevent_home "$home" "$home/procevent-claims"

  run_captain "$home" hold sample-board-call --title "Choose the sample board route" \
    --reason "captain board route choice pending" --repo sample >/dev/null \
    || fail "could not register the board call"

  # One published Lavish poll response carrying the captain's structured answer,
  # in the shape the adapter's own reader parses: a declared field order, an
  # indented CSV row, and the versioned answer context inside its prompt.
  stub="$home/board-source.sh"
  cat > "$stub" <<'SH'
#!/usr/bin/env bash
cat <<'OUT'
session:
  status: feedback
  session_ended: false
prompts[1]{tag,text,prompt}:
  "choice","Take the north route","Context data: {\"schema\":\"fm-bearings-answer.v1\",\"question\":\"sample-board-call\",\"selection\":\"north\",\"note\":\"\"}"
OUT
SH
  chmod +x "$stub"

  run_procevent "$home" register lavish "$sid" -- "$stub" >/dev/null \
    || fail "could not register the board source"
  run_captain "$home" bind "$sid" >/dev/null \
    || fail "could not bind the board source to the keyed-answer intake"

  out=$(run_procevent "$home" start "$sid" 2>&1) \
    || fail "the board source runner did not complete: $out"
  assert_contains "$out" "$sid.1.result" "the board answer was never durably captured: $out"
  assert_contains "$out" "answers-fed: $sid" \
    "the captured board answer never reached the keyed-answer intake: $out"

  queue=$(cat "$home/state/.wake-queue" 2>/dev/null || true)
  assert_contains "$queue" "check: procevent lavish $sid 1" \
    "the captured board answer produced no wake: $queue"

  show=$(tasks_in "$home" show sample-board-call --full)
  assert_contains "$show" "state: done" "the board answer did not close the captain call"
  assert_contains "$show" "north" "the board answer lost the captain's selection"
  assert_contains "$show" "the captured result $sid sequence 1" \
    "the recorded answer did not name the board result that carried it"
  pass "a board answer reaches the keyed-answer intake and wakes firstmate"
}

# The intake is channel-agnostic, so chat must reach it the same way a captured
# review does - for a task-id key, and for a legacy composed identity.
test_chat_channel_feeds_the_same_keyed_answer_intake() {
  local home id fb show list
  home=$(make_home chat-channel)
  id=sample-chat-review
  mkdir -p "$home/data/$id"
  tasks_in "$home" add "$id" "Review sample chat routing" --kind scout --repo sample --start >/dev/null \
    || fail "could not create the chat-channel origin"
  write_origin_meta "$home" "$id" ship
  printf 'needs-decision [key=chat-choice]: pick option A or option B\n' > "$home/state/$id.status"
  printf '# Chat review\n\nTwo captain choices remain.\n' > "$home/data/$id/report.md"
  run_shim "$home" hold "$id" chat-choice \
    --title "Choose the sample chat option" --reason "captain chat choice pending" --repo sample >/dev/null \
    || fail "could not register the legacy chat row"
  run_captain "$home" hold sample-chat-followup --title "Choose the chat follow-up" \
    --reason "captain follow-up choice pending" --repo sample >/dev/null \
    || fail "could not register the task-id chat call"
  run_captain "$home" hold sample-chat-reconcile --title "Reconcile from chat" \
    --reason "captain chat reconcile pending" --repo sample >/dev/null \
    || fail "could not register the chat reconcile call"
  run_captain "$home" complete "$id" "$id-decision-chat-choice" sample-chat-followup \
    sample-chat-reconcile >/dev/null \
    || fail "completion failed for the chat calls"
  grep -F 'captain-held [key=chat-choice]' "$home/state/$id.status" >/dev/null \
    || fail "precondition: completion did not transfer the decision to its durable owner"

  fb="$home/fakebin"
  cat > "$fb/tmux" <<'SH'
#!/usr/bin/env bash
set -u
case "${1:-}" in
  send-keys)
    shift
    literal=0
    while [ $# -gt 0 ]; do
      case "$1" in
        -t) shift 2 ;;
        -l) literal=1; shift ;;
        *) break ;;
      esac
    done
    if [ "$literal" = 1 ]; then
      printf '%s' "${1:-}" >> "$FM_SEND_LOG"
    fi
    exit 0 ;;
  display-message)
    for a in "$@"; do case "$a" in *cursor_y*) printf '1\n'; exit 0 ;; esac; done
    printf 'fakepane\n'; exit 0 ;;
  capture-pane) printf '╭────╮\n│    │\n╰────╯\n'; exit 0 ;;
  list-windows) exit 0 ;;
esac
exit 0
SH
  chmod +x "$fb/tmux"

  # A captain-held key takes no answer without an explicit --answerer: the
  # refusal sends nothing and leaves the call open (FLEET-829).
  : > "$home/send.log"
  if env PATH="$fb:$PATH" FM_ROOT_OVERRIDE="$home" FM_HOME="$home" \
    FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
    FM_SEND_LOG="$home/send.log" FM_SEND_SETTLE=0 \
    "$ROOT/bin/fm-send.sh" "$id" --resolve-key chat-choice "go with option A" \
    >/dev/null 2>"$home/chat-choice-bare.err"; then
    fail "an answer to a captain-held key was accepted without --answerer"
  fi
  assert_grep "captain-held" "$home/chat-choice-bare.err" "the refusal did not name the captain-held key"
  assert_grep "--answerer" "$home/chat-choice-bare.err" "the refusal did not name --answerer"
  [ ! -e "$home/state/$id.inbox/001.msg" ] || fail "a refused hold answer still reached the worker's inbox"
  show=$(tasks_in "$home" show "$id-decision-chat-choice" --full)
  assert_contains "$show" "state: queued" "a refused hold answer closed the call"

  # A firstmate answer to a captain-held key is refused too (FLEET-829).
  if env PATH="$fb:$PATH" FM_ROOT_OVERRIDE="$home" FM_HOME="$home" \
    FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
    FM_SEND_LOG="$home/send.log" FM_SEND_SETTLE=0 \
    "$ROOT/bin/fm-send.sh" "$id" --resolve-key chat-choice --answerer firstmate "go with option A" \
    >/dev/null 2>"$home/chat-choice-fm.err"; then
    fail "a firstmate answer to a captain-held key was accepted"
  fi
  show=$(tasks_in "$home" show "$id-decision-chat-choice" --full)
  assert_contains "$show" "state: queued" "a refused firstmate answer closed the call"

  : > "$home/send.log"
  env PATH="$fb:$PATH" FM_ROOT_OVERRIDE="$home" FM_HOME="$home" \
    FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
    FM_SEND_LOG="$home/send.log" FM_SEND_SETTLE=0 \
    "$ROOT/bin/fm-send.sh" "$id" --resolve-key chat-choice --answerer captain-relay "go with option A" \
    >/dev/null 2>"$home/chat-choice.err" \
    || fail "an answer to a transferred legacy decision was refused by the chat channel"
  # The answer rides fm-send's durable inbox plane: the record carries the
  # text while the typed channel carries only the doorbell.
  grep -qF "go with option A" "$home/state/$id.inbox/001.msg" \
    || fail "the answer text never reached the worker's durable inbox record"
  show=$(tasks_in "$home" show "$id-decision-chat-choice" --full)
  assert_contains "$show" "state: done" "a chat answer left the legacy row open"
  assert_contains "$show" "Answer: go with option A" "the chat-answered row lost the captain answer"

  : > "$home/send.log"
  env PATH="$fb:$PATH" FM_ROOT_OVERRIDE="$home" FM_HOME="$home" \
    FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
    FM_SEND_LOG="$home/send.log" FM_SEND_SETTLE=0 \
    "$ROOT/bin/fm-send.sh" "$id" --resolve-key sample-chat-followup --answerer captain-relay "B" \
    >/dev/null 2>"$home/chat-followup.err" \
    || fail "an answer keyed by a task id was refused by the chat channel"
  show=$(tasks_in "$home" show sample-chat-followup --full)
  assert_contains "$show" "state: done" "a chat answer left the task-id call open"
  assert_contains "$show" "Resolution mode: answered" "the chat-answered call did not record its close path"
  assert_contains "$show" "Answer: B" "the chat-answered call lost the captain answer"
  assert_contains "$show" "a captain-relay answer sent to $id" "the chat-answered call lost its answerer and channel provenance"
  case "$show" in
    *"Selected answer:"*) fail "default chat intake added an opt-in resolution field" ;;
  esac

  : > "$home/send.log"
  set +e
  env PATH="$fb:$PATH" FM_ROOT_OVERRIDE="$home" FM_HOME="$home" \
    FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
    FM_SEND_LOG="$home/send.log" FM_SEND_SETTLE=0 \
    "$ROOT/bin/fm-send.sh" "$id" --resolve-key sample-chat-reconcile --answerer captain-relay reconcile >/dev/null 2>&1
  set -e
  show=$(tasks_in "$home" show sample-chat-reconcile --full)
  assert_contains "$show" "state: queued" "a chat reconcile answer closed the call"
  list=$(run_captain "$home" reconcile list)
  assert_contains "$list" "reconcile-requests: 0" "a chat reconcile answer created a board request"
  printf 'Chat cannot authorize this closure.\n' > "$home/chat-reconcile.txt"
  if run_captain "$home" reconcile close sample-chat-reconcile \
    --evidence-file "$home/chat-reconcile.txt" >/dev/null 2>&1; then
    fail "a chat reconcile answer authorized evidence-backed closure"
  fi
  run_captain "$home" answer sample-chat-reconcile --decision-file "$home/chat-reconcile.txt" >/dev/null \
    || fail "could not close the chat reconcile fixture normally"

  if env PATH="$fb:$PATH" FM_ROOT_OVERRIDE="$home" FM_HOME="$home" \
    FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
    FM_SEND_LOG="$home/send.log" FM_SEND_SETTLE=0 \
    "$ROOT/bin/fm-send.sh" "$id" --resolve-key sample-chat-followup "again" \
    > "$home/closed-key.out" 2> "$home/closed-key.err"; then
    fail "a key already closed in both ledgers was accepted"
  fi
  run_captain "$home" verify "$id" >/dev/null \
    || fail "chat-answered calls did not satisfy the completion gate"
  touch "$home/config/hold-answer-words"
  run_captain "$home" hold sample-chat-opt-in --title "Choose the start state" \
    --reason "A: Off until checks pass. B: On now." --repo sample >/dev/null \
    || fail "could not register the opt-in chat call"
  if env PATH="$fb:$PATH" FM_ROOT_OVERRIDE="$home" FM_HOME="$home" \
    FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
    FM_SEND_LOG="$home/send.log" FM_SEND_SETTLE=0 \
    "$ROOT/bin/fm-send.sh" "$id" --resolve-key sample-chat-opt-in --answerer captain-relay A \
    > "$home/opt-in-chat.out" 2> "$home/opt-in-chat.err"; then
    fail "opt-in chat intake closed a call with a bare option"
  fi
  assert_grep "could not be closed" "$home/opt-in-chat.err" "chat lost the failed-close diagnostic"
  show=$(tasks_in "$home" show sample-chat-opt-in --full)
  assert_contains "$show" "held: yes" "opt-in bare chat answer released the call"
  env PATH="$fb:$PATH" FM_ROOT_OVERRIDE="$home" FM_HOME="$home" \
    FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
    FM_SEND_LOG="$home/send.log" FM_SEND_SETTLE=0 \
    "$ROOT/bin/fm-send.sh" "$id" --resolve-key sample-chat-opt-in --answerer captain-relay "A: Off until checks pass." >/dev/null 2>&1 \
    || fail "opt-in chat intake refused the option words"
  show=$(tasks_in "$home" show sample-chat-opt-in --full)
  assert_contains "$show" "Selected answer: A: Off until checks pass." "chat lost the selected answer"
  pass "the chat channel feeds the same keyed-answer intake a captured review does"
}

# A key tracked by an open captain-held task is a call only the captain may
# answer, whichever way the hold was made: under the key's own id, the legacy
# composed id, or a different id raised with `hold --origin-key <key>`. Whether
# or not the origin's status log still holds the key open, --answerer firstmate
# and a missing --answerer are refused with nothing sent, and only a relay of
# the captain's words (--answerer captain-relay) closes both records, once
# (FLEET-829 reopened).
send_in() {  # <home> <fakebin> <err-file> <fm-send args...>
  local home=$1 fb=$2 err=$3
  shift 3
  : > "$home/send.log"
  env PATH="$fb:$PATH" FM_ROOT_OVERRIDE="$home" FM_HOME="$home" \
    FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
    FM_SEND_LOG="$home/send.log" FM_SEND_SETTLE=0 \
    "$ROOT/bin/fm-send.sh" "$@" >/dev/null 2>"$err"
}

check_key_in() {  # <home> <task-id> <key>
  env PATH="$1/fakebin:$PATH" FM_ROOT_OVERRIDE="$1" FM_HOME="$1" \
    FM_STATE_OVERRIDE="$1/state" FM_DATA_OVERRIDE="$1/data" \
    "$ROOT/bin/fm-send.sh" --check-key "$2" "$3"
}

status_open_keys() {  # <status-file>
  bash -c '. "$1"; status_open_decisions "$2" | cut -f1' _ "$ROOT/bin/fm-classify-lib.sh" "$1"
}

write_send_tmux() {  # <fakebin>
  local fb=$1
  cat > "$fb/tmux" <<'SH'
#!/usr/bin/env bash
set -u
case "${1:-}" in
  send-keys)
    shift
    literal=0
    while [ $# -gt 0 ]; do
      case "$1" in
        -t) shift 2 ;;
        -l) literal=1; shift ;;
        *) break ;;
      esac
    done
    if [ "$literal" = 1 ]; then
      printf '%s' "${1:-}" >> "$FM_SEND_LOG"
    fi
    exit 0 ;;
  display-message)
    for a in "$@"; do case "$a" in *cursor_y*) printf '1\n'; exit 0 ;; esac; done
    printf 'fakepane\n'; exit 0 ;;
  capture-pane) printf '╭────╮\n│    │\n╰────╯\n'; exit 0 ;;
  list-windows) exit 0 ;;
esac
exit 0
SH
  chmod +x "$fb/tmux"
}

test_send_refuses_a_non_captain_answer_to_a_held_key() {
  local home fb err id hold key show answerer rc
  home=$(make_home send-held-answerer)
  fb="$home/fakebin"
  err="$home/send.err"
  write_send_tmux "$fb"

  # Hold made BEFORE the scout's status line, under an id that differs from the
  # key: the reported order of steps. The status key stays open.
  id=held-scout-a hold=held-call-a key=held-key-a
  write_origin_meta "$home" "$id" scout
  run_captain "$home" hold "$hold" --title "Held call a" --reason "captain call pending" \
    --repo sample --origin "$id" --origin-key "$key" >/dev/null 2>&1 \
    || fail "could not hold the call with --origin-key"
  printf 'needs-decision [key=%s]: pick A or B\n' "$key" > "$home/state/$id.status"
  for answerer in firstmate none; do
    rc=0
    if [ "$answerer" = firstmate ]; then
      send_in "$home" "$fb" "$err" "$id" --resolve-key "$key" --answerer firstmate "go with A" || rc=$?
    else
      send_in "$home" "$fb" "$err" "$id" --resolve-key "$key" "go with A" || rc=$?
    fi
    [ "$rc" = 4 ] || fail "an origin-key held answer ($answerer) was not refused with exit 4: $(cat "$err")"
    assert_grep "$hold" "$err" "the refusal did not name the held task"
    assert_grep "captain-relay" "$err" "the refusal did not offer --answerer captain-relay"
    assert_grep 'go\ with\ A' "$err" "the refusal lost the message"
    grep -q 'away posture' "$err" && fail "the refusal still offers --answerer firstmate under the away posture"
    [ ! -s "$home/send.log" ] && [ ! -e "$home/state/$id.inbox/001.msg" ] \
      || fail "a refused held answer ($answerer) reached the worker"
    status_open_keys "$home/state/$id.status" | grep -Fx "$key" >/dev/null \
      || fail "a refused held answer ($answerer) closed the status key"
    show=$(tasks_in "$home" show "$hold" --full)
    assert_contains "$show" "state: queued" "a refused held answer ($answerer) closed the held task"
  done

  # A plain steer without the flag still delivers and closes nothing.
  send_in "$home" "$fb" "$err" "$id" "just keep going" || fail "a plain steer was refused: $(cat "$err")"
  grep -qF "just keep going" "$home/state/$id.inbox/001.msg" || fail "the plain steer never reached the inbox"
  status_open_keys "$home/state/$id.status" | grep -Fx "$key" >/dev/null || fail "a plain steer closed the key"

  # The captain's relayed words close BOTH records, once.
  send_in "$home" "$fb" "$err" "$id" --resolve-key "$key" --answerer captain-relay "Lee said: go with A" \
    || fail "a captain-relay answer was refused: $(cat "$err")"
  status_open_keys "$home/state/$id.status" | grep -Fx "$key" >/dev/null && fail "the relay left the status key open"
  [ "$(grep -c "resolved \[.*key=$key\]" "$home/state/$id.status")" = 1 ] \
    || fail "the status key was not closed exactly once: $(cat "$home/state/$id.status")"
  show=$(tasks_in "$home" show "$hold" --full)
  assert_contains "$show" "state: done" "the relay left the held task open"
  assert_contains "$show" "Answer: Lee said: go with A" "the held task lost the relayed answer"
  [ "$(printf '%s' "$show" | grep -o 'Resolution recorded by fm-captain-hold' | wc -l)" -le 1 ] \
    || fail "the held task was closed more than once"

  # An answered hold no longer blocks a later send for the same key.
  printf 'needs-decision [key=%s]: a fresh question under the same key\n' "$key" >> "$home/state/$id.status"
  send_in "$home" "$fb" "$err" "$id" --resolve-key "$key" --answerer firstmate "ok" \
    || fail "an answered hold still blocked a firstmate answer: $(cat "$err")"

  # Hold made AFTER the status line: the hold's own transfer closes the status
  # key, and the held task alone remains.
  id=held-scout-b hold=held-call-b key=held-key-b
  write_origin_meta "$home" "$id" scout
  printf 'needs-decision [key=%s]: pick A or B\n' "$key" > "$home/state/$id.status"
  run_captain "$home" hold "$hold" --title "Held call b" --reason "captain call pending" \
    --repo sample --origin "$id" --origin-key "$key" >/dev/null 2>&1 \
    || fail "could not hold the call after the status line"
  assert_equals open "$(check_key_in "$home" "$id" "$key")" "--check-key missed a hold that took the key over"
  rc=0
  send_in "$home" "$fb" "$err" "$id" --resolve-key "$key" --answerer firstmate "go with A" || rc=$?
  [ "$rc" = 4 ] || fail "a held answer after the status line was not refused with exit 4: $(cat "$err")"
  assert_grep "$hold" "$err" "the refusal did not name the held task"
  [ ! -e "$home/state/$id.inbox/001.msg" ] || fail "a refused held answer reached the worker"
  send_in "$home" "$fb" "$err" "$id" --resolve-key "$key" --answerer captain-relay "Lee said: A" \
    || fail "the relay was refused after the status line: $(cat "$err")"
  show=$(tasks_in "$home" show "$hold" --full)
  assert_contains "$show" "state: done" "the relay left the held task open (hold after status)"
  assert_equals closed "$(check_key_in "$home" "$id" "$key")" "--check-key kept an answered hold open"

  # A hold under the key's own id, with the status key still open: the shape
  # that used to take the status-log branch and skip the check.
  id=held-scout-c key=held-key-c
  write_origin_meta "$home" "$id" scout
  printf 'needs-decision [key=%s]: pick A or B\n' "$key" > "$home/state/$id.status"
  run_captain "$home" hold "$key" --title "Held call c" --reason "captain call pending" \
    --repo sample >/dev/null 2>&1 || fail "could not hold under the key's own id"
  rc=0
  send_in "$home" "$fb" "$err" "$id" --resolve-key "$key" --answerer firstmate "go with A" || rc=$?
  [ "$rc" = 4 ] || fail "a same-id held answer was not refused with exit 4: $(cat "$err")"
  status_open_keys "$home/state/$id.status" | grep -Fx "$key" >/dev/null || fail "the refusal closed the status key"

  # A key with no captain-held task keeps today's behaviour.
  id=held-scout-d key=plain-key-d
  write_origin_meta "$home" "$id" scout
  printf 'needs-decision [key=%s]: pick A or B\n' "$key" > "$home/state/$id.status"
  send_in "$home" "$fb" "$err" "$id" --resolve-key "$key" --answerer firstmate "go with A" \
    || fail "a key with no held task was refused: $(cat "$err")"
  status_open_keys "$home/state/$id.status" | grep -Fx "$key" >/dev/null && fail "an unheld key stayed open"

  # A hold for another origin carrying the same key does not block this scout.
  id=held-scout-e key=shared-key
  write_origin_meta "$home" "$id" scout
  write_origin_meta "$home" held-scout-f scout
  printf 'needs-decision [key=%s]: pick A or B\n' "$key" > "$home/state/$id.status"
  run_captain "$home" hold held-call-f --title "Held call f" --reason "captain call pending" \
    --repo sample --origin held-scout-f --origin-key "$key" >/dev/null 2>&1 \
    || fail "could not hold another origin's call"
  send_in "$home" "$fb" "$err" "$id" --resolve-key "$key" --answerer firstmate "go with A" \
    || fail "another origin's hold blocked this scout: $(cat "$err")"
  pass "fm-send refuses a firstmate or missing answerer for a captain-held key and closes both records on a relay"
}

# A backend that prefixes row ids stores the origin under its own id, and a body
# may quote the sentence a resolution record opens with. Neither hides the hold.
test_send_finds_a_hold_by_backend_identity_and_real_records() {
  local home fb err show rc
  home=$(make_home send-held-alias)
  fb="$home/fakebin"
  err="$home/send.err"
  write_send_tmux "$fb"
  tasks_in "$home" add fm-o "Origin" --kind scout --repo sample >/dev/null || fail "could not create the origin"
  cat > "$fb/tasks-axi" <<'SH'
#!/usr/bin/env bash
if [ "${2:-}" = o ]; then set -- "$1" fm-o "${@:3}"; fi
exec "$REAL_TASKS_AXI" "$@"
SH
  chmod +x "$fb/tasks-axi"
  export REAL_TASKS_AXI="$TASKS_AXI_BIN"
  write_origin_meta "$home" o scout
  run_captain "$home" hold alias-call --title "Alias call" --reason "captain call pending" \
    --repo sample --origin o --origin-key alias-key >/dev/null 2>&1 || fail "could not hold for the aliased origin"
  assert_contains "$(tasks_in "$home" show alias-call --full)" 'Captain hold origin: fm-o' \
    "the fixture did not store the backend origin id"
  printf 'needs-decision [key=alias-key]: pick A or B\n' > "$home/state/o.status"
  rc=0
  send_in "$home" "$fb" "$err" o --resolve-key alias-key --answerer firstmate "go with A" || rc=$?
  assert_equals 4 "$rc" "a firstmate answer to an aliased origin's held key was not refused: $(cat "$err")"
  assert_grep alias-call "$err" "the refusal did not name the aliased origin's hold"
  send_in "$home" "$fb" "$err" o --resolve-key alias-key --answerer captain-relay "Lee said: A" \
    || fail "the relay to an aliased origin was refused: $(cat "$err")"
  assert_contains "$(tasks_in "$home" show alias-call --full)" "state: done" "the relay left the aliased hold open"

  tasks_in "$home" add quote-call "Quote call" --kind captain --repo sample \
    --body 'The note says: Resolution recorded by fm-captain-hold. That is only a quotation.' >/dev/null \
    || fail "could not create the quoting task"
  write_origin_meta "$home" quote-scout scout
  run_captain "$home" hold quote-call --reason "captain call pending" \
    --origin quote-scout --origin-key quote-key >/dev/null 2>&1 || fail "could not hold the quoting task"
  printf 'needs-decision [key=quote-key]: pick A or B\n' > "$home/state/quote-scout.status"
  rc=0
  send_in "$home" "$fb" "$err" quote-scout --resolve-key quote-key --answerer firstmate "go with A" || rc=$?
  assert_equals 4 "$rc" "a quoted resolution sentence hid the hold: $(cat "$err")"
  assert_grep quote-call "$err" "the refusal did not name the quoting hold"
  unset REAL_TASKS_AXI
  pass "fm-send finds a held key by backend identity and counts only real resolution records"
}

# Only a definite "not found" means not held: any other failed read refuses.
test_send_refuses_when_the_backlog_cannot_be_read() {
  local home fb err out key rc
  home=$(make_home send-held-unreadable)
  fb="$home/fakebin"
  err="$home/send.err"
  write_send_tmux "$fb"
  write_origin_meta "$home" ur-scout scout
  run_captain "$home" hold ur-call --title "Unreadable call" --reason "captain call pending" \
    --repo sample --origin ur-scout --origin-key ur-key >/dev/null 2>&1 || fail "could not hold the call"
  printf 'needs-decision [key=%s]: pick A or B\n' ur-key own-call > "$home/state/ur-scout.status"
  cat > "$fb/tasks-axi" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = show ]; then
  case "${2:-}" in
    ur-call|own-call) printf 'error: backlog is locked\ncode: READ_FAILED\n' >&2; exit 2 ;;
  esac
fi
exec "$REAL_TASKS_AXI" "$@"
SH
  chmod +x "$fb/tasks-axi"
  export REAL_TASKS_AXI="$TASKS_AXI_BIN"
  for key in ur-key own-call; do
    rc=0
    send_in "$home" "$fb" "$err" ur-scout --resolve-key "$key" --answerer firstmate "go with A" || rc=$?
    assert_equals 4 "$rc" "an unreadable backlog let a firstmate answer to $key through: $(cat "$err")"
    assert_grep 'backlog is locked' "$err" "the refusal did not name the failed read"
    [ ! -e "$home/state/ur-scout.inbox/001.msg" ] || fail "a refused answer reached the worker"
    status_open_keys "$home/state/ur-scout.status" | grep -Fx "$key" >/dev/null || fail "a refused answer closed $key"
  done
  # The captain's words still go through for a key the status log holds open, and
  # the send says that it could not close a hold.
  rc=0
  send_in "$home" "$fb" "$err" ur-scout --resolve-key ur-key --answerer captain-relay "Lee said: A" || rc=$?
  assert_equals 0 "$rc" "a relay for an open status key was refused over an unreadable backlog: $(cat "$err")"
  grep -qF "Lee said: A" "$home/state/ur-scout.inbox/001.msg" || fail "the relay never reached the worker"
  status_open_keys "$home/state/ur-scout.status" | grep -Fx ur-key >/dev/null && fail "the relay left the status key open"
  assert_contains "$(tasks_in "$home" show ur-call --full)" "state: queued" "the relay closed a hold it could not read"
  assert_grep 'closes only the status key' "$err" "the relay did not warn that a hold may still be open"
  assert_grep 'backlog is locked' "$err" "the relay warning did not name the failed read"

  # With the key closed there, nothing the send can see would close: refuse.
  rc=0
  send_in "$home" "$fb" "$err" ur-scout --resolve-key ur-key --answerer captain-relay "Lee said: A" || rc=$?
  assert_equals 4 "$rc" "a relay that could close nothing was not refused: $(cat "$err")"
  assert_grep 'backlog is locked' "$err" "the relay refusal did not name the failed read"
  [ ! -e "$home/state/ur-scout.inbox/002.msg" ] || fail "a refused relay reached the worker"
  if out=$(check_key_in "$home" ur-scout ur-key 2>"$err"); then
    fail "--check-key reported '$out' over an unreadable backlog"
  fi
  assert_equals '' "$out" "--check-key printed a state it could not know"
  assert_grep 'backlog is locked' "$err" "--check-key did not name the failed read"
  unset REAL_TASKS_AXI
  pass "with an unreadable backlog fm-send refuses firstmate, relays only for an open status key with a warning, and --check-key reports no state"
}

# An external-cause hold is a wait on another home, so firstmate may answer its
# key. The same hold without its marker, or re-held as a decision, is the captain's.
test_send_lets_firstmate_answer_an_external_wait() {
  local home fb err rc
  home=$(make_home send-held-external)
  fb="$home/fakebin"
  err="$home/send.err"
  write_send_tmux "$fb"
  write_origin_meta "$home" ext-scout scout
  printf 'needs-decision [key=ext-key]: waiting\n' > "$home/state/ext-scout.status"
  run_captain "$home" hold ext-call --title "External call" --reason "waits on another home" \
    --repo sample --cause external --origin ext-scout --origin-key ext-key >/dev/null 2>&1 \
    || fail "could not make the external hold"
  send_in "$home" "$fb" "$err" ext-scout --resolve-key ext-key --answerer firstmate "the wait is over" \
    || fail "an external wait refused firstmate: $(cat "$err")"
  status_open_keys "$home/state/ext-scout.status" | grep -Fx ext-key >/dev/null && fail "the external wait's key stayed open"
  assert_contains "$(tasks_in "$home" show ext-call --full)" "state: queued" "the status answer closed the external hold"

  # Named by its own id and absent from the status log, the wait itself closes.
  assert_equals open "$(check_key_in "$home" ext-scout ext-call)" "--check-key missed the external wait"
  send_in "$home" "$fb" "$err" ext-scout --resolve-key ext-call --answerer firstmate "the wait is over" \
    || fail "an external wait named by its own id refused firstmate: $(cat "$err")"
  assert_contains "$(tasks_in "$home" show ext-call --full)" "state: done" "the external wait stayed open"

  # A record from before the marker existed counts as the captain's.
  printf 'needs-decision [key=old-key]: waiting\n' >> "$home/state/ext-scout.status"
  run_captain "$home" hold old-call --title "Old call" --reason "waits on another home" \
    --repo sample --cause external --origin ext-scout --origin-key old-key >/dev/null 2>&1 \
    || fail "could not make the old hold"
  rm -f -- "$home/state/captain-hold-external/old-call-1"
  rc=0
  send_in "$home" "$fb" "$err" ext-scout --resolve-key old-key --answerer firstmate "go" || rc=$?
  assert_equals 4 "$rc" "a hold with no marker was not protected: $(cat "$err")"

  # Re-holding an external wait as a decision makes it the captain's question.
  run_captain "$home" hold moved-call --title "Moved call" --reason "waits on another home" \
    --repo sample --cause external --origin ext-scout --origin-key moved-key >/dev/null 2>&1 \
    || fail "could not make the hold to move"
  run_captain "$home" hold moved-call --reason "captain call pending" >/dev/null 2>&1 \
    || fail "could not re-hold the wait as a decision"
  printf 'needs-decision [key=moved-key]: pick A or B\n' >> "$home/state/ext-scout.status"
  rc=0
  send_in "$home" "$fb" "$err" ext-scout --resolve-key moved-key --answerer firstmate "go" || rc=$?
  assert_equals 4 "$rc" "a wait re-held as a decision was not protected: $(cat "$err")"
  assert_grep moved-call "$err" "the refusal did not name the re-held task"
  pass "fm-send lets firstmate answer an external wait and protects unmarked and re-held calls"
}

test_origin_slug_validation_precedes_path_construction() {
  local home
  home=$(make_home slug-validation)
  if run_captain "$home" complete "../escape" --none > "$home/escape.out" 2> "$home/escape.err"; then
    fail "complete accepted a path-escaping origin id"
  fi
  assert_grep "privacy-safe slug" "$home/escape.err" "the refusal must name the slug contract"
  if run_captain "$home" verify "../escape" > "$home/escape-verify.out" 2> "$home/escape-verify.err"; then
    fail "verify accepted a path-escaping origin id"
  fi
  if run_captain "$home" hold "bad id" --title "x" --reason "y" > "$home/bad-hold.out" 2> "$home/bad-hold.err"; then
    fail "hold accepted an invalid task id"
  fi
  pass "completion and verification validate origins before constructing paths"
}

# --- record divergence ------------------------------------------------------

run_drain() {  # <home>
  local home=$1
  PATH="$home/fakebin:$PATH" REAL_TASKS_AXI="$TASKS_AXI_BIN" \
    FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" \
    FM_DATA_OVERRIDE="$home/data" FM_CONFIG_OVERRIDE="$home/config" \
    "$ROOT/bin/fm-wake-drain.sh" 2>/dev/null
}

# Reconstructs the 2026-08-06 loss with synthetic names: the answer was posted
# as a `resolved [key=...]` line and nothing else, so the status fold went quiet
# while the durable captain-held task stayed open and kept reading as if the
# captain had never spoken. Both identities that can carry a captain call must
# be caught - the collapsed one (the key IS the task id) and the legacy derived
# one a pre-collapse origin minted - and the report must reach the drain, which
# is where firstmate actually looks.
test_status_resolution_over_an_open_hold_is_signalled() {
  local home id out drain
  home=$(make_home divergence-signalled)
  id=sample-route-review
  tasks_in "$home" add "$id" "Investigate sample routing" --kind scout --repo sample --start >/dev/null \
    || fail "could not create the investigation fixture"
  write_origin_meta "$home" "$id"
  run_captain "$home" hold sample-route-call \
    --title "Choose route: north or south" --reason "captain route choice pending" \
    --repo sample --origin "$id" >/dev/null \
    || fail "could not register the collapsed-identity captain call"
  run_captain "$home" hold "$id-decision-access" \
    --title "Open or restricted sample access" --reason "captain access choice pending" \
    --repo sample --origin "$id" >/dev/null \
    || fail "could not register the legacy-identity captain call"
  cat > "$home/state/$id.status" <<'EOF'
working: report drafted
needs-decision [key=sample-route-call]: north or south
resolved [key=sample-route-call]: answered: north
needs-decision [key=access]: open or restricted sample access
resolved [key=access]: answered: restricted
done: report complete
EOF

  out=$(run_captain "$home" diverged) || fail "diverged failed on the reconstructed loss"
  printf '%s\n' "$out" | grep -F "sample-route-call	$id	sample-route-call" >/dev/null \
    || fail "the collapsed-identity divergence was not signalled: $out"
  printf '%s\n' "$out" | grep -F "$id-decision-access	$id	access" >/dev/null \
    || fail "the legacy-identity divergence was not signalled: $out"

  drain=$(run_drain "$home") || fail "the drain failed while reporting divergence"
  printf '%s\n' "$drain" | grep -F 'RECORD DIVERGENCE' >/dev/null \
    || fail "the divergence never reached the drain: $drain"
  printf '%s\n' "$drain" | grep -F 'sample-route-call [key=sample-route-call]' >/dev/null \
    || fail "the drain section omitted the collapsed-identity divergence: $drain"
  printf '%s\n' "$drain" | grep -F "$id-decision-access [key=access]" >/dev/null \
    || fail "the drain section omitted the legacy-identity divergence: $drain"

  # It signals; it never closes. Both records must survive the report unchanged,
  # because closing a captain call wrongly removes it from review entirely.
  assert_grep "sample-route-call" "$home/data/backlog.md" "the report must not remove the captain-held task"
  tasks_in "$home" show sample-route-call --full | grep -E '^  held: yes' >/dev/null \
    || fail "the report released or closed the captain-held task"
  [ "$(grep -c '^resolved \[key=sample-route-call\]' "$home/state/$id.status")" = 1 ] \
    || fail "the report rewrote the status log"

  # And it names BOTH reconciliation directions. A status resolution is not proof
  # the captain ruled: one of the real cases dissolved because its premise was
  # false and another was a question of fact whose first reading was wrong, so
  # the only safe instruction is "reconcile with what actually happened".
  printf '%s\n' "$drain" | grep -F 'fm-captain-hold.sh answer' >/dev/null \
    || fail "the drain section does not say how to record the captain's answer: $drain"
  printf '%s\n' "$drain" | grep -F 're-open the status decision' >/dev/null \
    || fail "the drain section does not offer the re-open direction: $drain"
  pass "a status resolution over a still-open captain-held task is signalled, not closed"
}

# The false-signal boundary, driven by the shapes that are genuinely fine. A
# captain call whose deliverable IS the decision has no routed work item at all,
# and that is legitimate: routed work must never be part of the test. Nor may a
# verified `captain-held` transfer, a still-open status decision, an already
# answered call, or an ordinary task that merely had a keyed question answered.
test_legitimate_holds_produce_no_divergence_signal() {
  local home id out drain answer
  home=$(make_home divergence-no-false-signal)
  id=sample-systems-review
  tasks_in "$home" add "$id" "Investigate sample systems" --kind scout --repo sample --start >/dev/null \
    || fail "could not create the investigation fixture"
  write_origin_meta "$home" "$id"

  # (1) The decision IS the deliverable: held for the captain, nothing routed,
  # no status line anywhere naming it.
  run_captain "$home" hold sample-standalone-call \
    --title "Adopt the sample naming convention" --reason "captain call with no routed work" \
    --repo sample >/dev/null || fail "could not register the deliverable-is-the-decision call"
  # (2) The verified transfer: still open structurally, closed on the status side
  # by the captain-held verb command_complete writes.
  run_captain "$home" hold sample-transfer-call \
    --title "Choose the sample retention window" --reason "captain retention choice pending" \
    --repo sample >/dev/null || fail "could not register the transferred call"
  # (4) An already answered call whose status line reads resolved.
  run_captain "$home" hold sample-answered-call \
    --title "Choose the sample export format" --reason "captain export choice pending" \
    --repo sample >/dev/null || fail "could not register the answered call"
  answer="$home/answer.txt"
  printf 'Export as CSV.\n' > "$answer"
  run_captain "$home" answer sample-answered-call --decision-file "$answer" >/dev/null \
    || fail "could not record the captain answer fixture"
  # (5) An ordinary in-flight work item that is not held for the captain.
  tasks_in "$home" add sample-plain-work "Ordinary sample work" --kind ship --repo sample --start >/dev/null \
    || fail "could not create the ordinary work fixture"

  cat > "$home/state/$id.status" <<'EOF'
working: report drafted
needs-decision [key=sample-transfer-call]: choose the retention window
captain-held [key=sample-transfer-call]: tracked by sample-transfer-call
needs-decision [key=sample-open-call]: still open on both sides
needs-decision [key=sample-answered-call]: choose the export format
resolved [key=sample-answered-call]: answered: CSV
needs-decision [key=sample-plain-work]: worker question about the sample fixture
resolved [key=sample-plain-work]: answered: go ahead
EOF
  # (3) A still-open status decision whose structured twin is also still open.
  run_captain "$home" hold sample-open-call \
    --title "Choose the sample refresh cadence" --reason "captain cadence choice pending" \
    --repo sample >/dev/null || fail "could not register the still-open call"

  out=$(run_captain "$home" diverged) || fail "diverged failed on the legitimate shapes"
  [ -z "$out" ] || fail "legitimate captain holds produced a false divergence signal: $out"

  drain=$(run_drain "$home") || fail "the drain failed on the legitimate shapes"
  if printf '%s\n' "$drain" | grep -F 'RECORD DIVERGENCE' >/dev/null; then
    fail "the drain printed a divergence section with nothing diverging: $drain"
  fi
  printf '%s\n' "$drain" | grep -F 'sample-open-call' >/dev/null \
    || fail "setup error: the still-open decision should still reach OPEN DECISIONS: $drain"
  pass "a captain call with no routed work, a verified transfer, an open decision, and an answered call all stay silent"
}

# A second mate relays its captain calls into this home's log for it, and may
# later close one in its own home by handing it to another owner. That close
# never reaches this log, so the parent closes the relayed key itself. The close
# must fold the key shut everywhere the parent reads it, while nothing that
# reads captain answers - the backlog, `answered`, RECORD DIVERGENCE - sees one.
mate_open_keys() {  # <status-file>
  bash -c '. "$1/bin/fm-classify-lib.sh"; status_open_decisions "$2"; printf -- "--cached--\n"; status_open_decisions_cached "$2"' \
    _ "$ROOT" "$1"
}

test_handed_back_relay_closes_without_an_answer() {
  local home f before out drain open note
  home=$(make_home handed-back)
  f="$home/state/mate.status"
  write_origin_meta "$home" mate secondmate
  write_origin_meta "$home" sample-ship ship
  run_captain "$home" hold sample-own-call --title "Main's own sample call" \
    --reason "this home holds this call itself" --repo sample >/dev/null \
    || fail "could not register this home's own captain call"
  run_captain "$home" hold mate-decision-sample-legacy --title "Main's legacy-identity sample call" \
    --reason "this home holds this call under the legacy identity" --repo sample >/dev/null \
    || fail "could not register this home's legacy-identity captain call"
  cat > "$f" <<'EOF'
needs-decision [key=captain-hold-sample-crm-1] [origin-key=sample-crm-call] [at=1795000000]: captain hold sample-crm: choose the feed order
needs-decision [key=sample-crm-call] [at=1795000001]: choose the feed order
needs-decision [key=sample-kept-call] [at=1795000002]: still the mate's open call
blocked [key=sample-blocker] [at=1795000003]: waiting on a sample service
blocked [key=pending-reply-0123456789abcdef] [at=1795000004]: pending-reply-delivery-unknown: task=mate pending-reply-id=0123456789abcdef
needs-decision [key=sample-own-call] [at=1795000005]: relayed copy of a call this home holds
needs-decision [key=sample-legacy] [at=1795000006]: relayed copy of a legacy-identity call
needs-decision [key=sample-answered-call] [at=1795000007]: already settled
resolved [key=sample-answered-call] [at=1795000008]: answered: go
EOF
  printf 'needs-decision [key=sample-ship-call] [at=1795000009]: a ship worker question\n' > "$home/state/sample-ship.status"
  cp "$home/data/backlog.md" "$home/backlog.before"
  drain=$(run_drain "$home") || fail "the drain failed before the hand-back"
  printf '%s\n' "$drain" | grep -F 'captain-hold-sample-crm-1' >/dev/null \
    || fail "setup error: the relayed hold should reach OPEN DECISIONS before its close: $drain"

  out=$(run_captain "$home" handed-back mate captain-hold-sample-crm-1 \
    --reason "handed back to the Navigator office") \
    || fail "handed-back refused a relayed open hold"
  [ "$out" = "handed-back: mate captain-hold-sample-crm-1" ] || fail "unexpected handed-back output: $out"
  run_captain "$home" handed-back mate sample-crm-call --reason "handed back to the Navigator office" >/dev/null \
    || fail "handed-back refused the relayed plain key"
  note=$(grep -F '[key=captain-hold-sample-crm-1]' "$f" | tail -n 1)
  printf '%s\n' "$note" | grep -E '^resolved \[key=captain-hold-sample-crm-1\] \[at=[0-9]+\]: handed-back: mate closed this relayed decision in its own home: handed back to the Navigator office$' >/dev/null \
    || fail "the hand-back close line has the wrong shape: $note"
  # The friction officer counts a resolution whose note names the captain as
  # his answer, so the fixed wording must never do so.
  if printf '%s\n' "${note#*]: }" | grep -E '\b(Lee|captain|Captain)\b' >/dev/null; then
    fail "the hand-back note reads as the captain's answer: $note"
  fi

  open=$(mate_open_keys "$f")
  if printf '%s\n' "$open" | grep -E '^(captain-hold-sample-crm-1|sample-crm-call)	' >/dev/null; then
    fail "a handed-back key still folds open: $open"
  fi
  printf '%s\n' "$open" | grep -E '^sample-kept-call	needs-decision' >/dev/null \
    || fail "an unrelated relayed call was closed: $open"
  cmp -s "$home/backlog.before" "$home/data/backlog.md" || fail "handed-back changed this home's backlog"
  out=$(run_captain "$home" diverged) || fail "diverged failed after a hand-back"
  [ -z "$out" ] || fail "a hand-back close produced a divergence signal: $out"
  drain=$(run_drain "$home") || fail "the drain failed after a hand-back"
  if printf '%s\n' "$drain" | grep -E 'RECORD DIVERGENCE|sample-crm-call|captain-hold-sample-crm-1' >/dev/null; then
    fail "the drain still shows a handed-back key or a divergence: $drain"
  fi

  # An exact rerun is a no-op that appends nothing.
  cp "$f" "$home/status.before"
  out=$(run_captain "$home" handed-back mate captain-hold-sample-crm-1 --reason "handed back to the Navigator office") \
    || fail "a rerun of a finished hand-back refused"
  [ "$out" = "already handed back: mate captain-hold-sample-crm-1" ] || fail "unexpected rerun output: $out"
  cmp -s "$home/status.before" "$f" || fail "a rerun appended to the status log"

  refuses() {  # <expected stderr text> <handed-back args...>
    local want=$1
    shift
    if run_captain "$home" handed-back "$@" >/dev/null 2> "$home/err"; then
      fail "handed-back accepted: $*"
    fi
    assert_grep "$want" "$home/err" "handed-back $* refused for the wrong reason: $(cat "$home/err")"
  }
  refuses "not a second mate of this home" nomate sample-kept-call --reason r
  refuses "not a second mate of this home" sample-ship sample-ship-call --reason r
  refuses "fm-pending-reply-sweep.sh" mate pending-reply-0123456789abcdef --reason r
  refuses "not an open needs-decision" mate sample-blocker --reason r
  refuses "not an open needs-decision" mate sample-answered-call --reason r
  refuses "not an open needs-decision" mate sample-never-raised --reason r
  refuses "--reason is required" mate sample-kept-call
  refuses "must not name Lee or the captain" mate sample-kept-call --reason "the captain asked to hand it back"
  refuses "must not name Lee or the captain" mate sample-kept-call --reason "Lee said hand it back"
  refuses "must be a non-empty privacy-safe slug" mate 'bad key' --reason r
  refuses "this home holds captain call sample-own-call" mate sample-own-call --reason r
  refuses "this home holds captain call mate-decision-sample-legacy" mate sample-legacy --reason r
  cmp -s "$home/status.before" "$f" || fail "a refused hand-back appended to the status log"
  pass "a handed-back relayed call folds closed without recording an answer, and every unsafe close refuses"
}


# Cleanup rewrites a captain-held row's body to append the finished work's
# deliverable, so every byte of that body has to survive the decode. The
# assertions below are on bytes, not characters: a decoder that prints a
# character string to a stream with no :raw layer emits a codepoint at or below
# U+00FF as one latin-1 byte, which is not valid UTF-8, and the comparison of
# decoded strings would not notice.
#
# The two characters go in separate rows on purpose. A string that holds any
# character above U+00FF is printed as UTF-8 whatever the layer, so mixing them
# in one body hides the latin-1 case entirely.


# tasks-axi refuses parentheses and line breaks in a hold reason and stores the
# rest on one markdown line. The reason is encoded where it is written and
# decoded wherever it is shown, so prose with every awkward character survives.
test_hold_reason_round_trips_awkward_characters() {
  local home id reason stored json shown start verb fields out raw rc raw_rc mode
  local title legacy body quoted_reason quoted_title quoted_legacy expected_reason until_args=()
  local malformed index=0 malformed_reasons=(
    'fm-hold-v1:/w==' 'fm-hold-v1:bm9ydGg=$' 'fm-hold-v1:bm9ydGg' 'fm-hold-v1:Zh=='
  )
  home=$(make_home reason-round-trip)
  title='Investigate literal %28, "fm-hold-v1:bm9ydGg="'
  legacy='Visit https://example.test/%28literal%29 and %0A; fm-hold-v1:bm9ydGg='
  body=$'fm-hold-v1:bm9ydGg=\n  hold_reason: "%28"\n'
  quoted_title=$(jq -cn --arg value "$title" '$value')
  quoted_legacy=$(jq -cn --arg value "$legacy" '$value')
  tasks_in "$home" add sample-legacy-call "$title" --kind captain --repo sample >/dev/null \
    || fail "could not create the legacy call"
  tasks_in "$home" hold sample-legacy-call --reason "$legacy" --kind captain >/dev/null \
    || fail "could not hold the legacy call"
  printf '%s' "$body" > "$home/legacy-body.txt"
  tasks_in "$home" update sample-legacy-call --body-file "$home/legacy-body.txt" >/dev/null \
    || fail "could not write the legacy body"

  # Historical literal reasons are persisted input, not encoder output.
  for malformed in "${malformed_reasons[@]}"; do
    id="sample-malformed-$index"
    index=$((index + 1))
    tasks_in "$home" add "$id" "Historical reason $index" --kind captain --repo sample >/dev/null \
      || fail "could not create $id"
    tasks_in "$home" hold "$id" --reason "$malformed" --kind captain >/dev/null \
      || fail "could not store the historical literal reason"
    for verb in show view; do
      out=$(FM_HOME="$home" "$ROOT/bin/fm-tasks-axi.sh" "$verb" "$id" --full) \
        || fail "public $verb failed on historical literal $malformed"
      raw=$(tasks_in "$home" "$verb" "$id" --full)
      assert_equals "$raw" "$out" "public $verb changed historical literal $malformed"
    done
  done

  for id in sample-reason-call sample-dated-call; do
    until_args=()
    reason=$'  Pick route (north); say "yes" or \'no\' - 100% sure %28x%29, café\t\\slash\r\nSecond line\n\n'
    if [ "$id" = sample-dated-call ]; then
      until_args=(--until 2099-01-01)
      reason='fm-hold-v1:bm9ydGg='
    fi
    quoted_reason=$(jq -cn --arg value "$reason" '$value')
    run_captain "$home" hold "$id" --title "$title" --reason "$reason" \
      --repo sample ${until_args[@]+"${until_args[@]}"} >/dev/null \
      || fail "hold refused the reason for $id"
    stored=$(grep "^- \[ \] $id " "$home/data/backlog.md") \
      || fail "the held row is not on one backlog line"
    assert_contains "$stored" "(hold: fm-hold-v1:" "the persisted reason has no encoding marker"
    assert_contains "$stored" "(hold-kind: captain)" "the reason broke the hold-kind tag"

    for verb in show view; do
      out=$(FM_HOME="$home" "$ROOT/bin/fm-tasks-axi.sh" "$verb" "$id") \
        || fail "public $verb failed for $id"
      shown=$(printf '%s\n' "$out" | sed -n 's/^  hold_reason: //p')
      printf '%s\n' "$shown" | jq -e --arg reason "$reason" '. == $reason' >/dev/null \
        || fail "public $verb changed the reason for $id"
      assert_contains "$out" "  title: $quoted_title" "public $verb changed the title"
    done
    for fields in hold_reason,body body,hold_reason,hold_until; do
      out=$(FM_HOME="$home" "$ROOT/bin/fm-tasks-axi.sh" list --fields "$fields") \
        || fail "public list failed with $fields"
      assert_contains "$out" "$quoted_reason" "public list changed the reason with $fields"
      assert_contains "$out" "$quoted_title" "public list changed the title with $fields"
      raw=$(tasks_in "$home" list --fields "$fields" | grep '^  sample-legacy-call,')
      shown=$(printf '%s\n' "$out" | grep '^  sample-legacy-call,')
      assert_equals "$raw" "$shown" "public list changed legacy or unrelated fields"
      for malformed in "${malformed_reasons[@]}"; do
        assert_contains "$out" "$malformed" "public list changed historical literal $malformed"
      done
    done
    json=$(PATH="$home/fakebin:$PATH" FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" \
      FM_DATA_OVERRIDE="$home/data" FM_CONFIG_OVERRIDE="$home/config" \
      "$ROOT/bin/fm-fleet-snapshot.sh" --json) || fail "fleet snapshot failed"
    printf '%s' "$json" | jq -e --arg id "$id" --arg reason "$reason" --arg title "$title" \
      '.backlog.records[] | select(.id == $id) | .hold_reason == $reason and .title == $title' >/dev/null \
      || fail "fleet changed the reason or title for $id"
    printf '%s' "$json" | jq -e --arg reason "$legacy" --arg title "$title" \
      '.backlog.records[] | select(.id == "sample-legacy-call") |
       .hold_reason == $reason and .title == $title and .body_lines[0] == "fm-hold-v1:bm9ydGg="' >/dev/null \
      || fail "fleet changed legacy or unrelated fields"
    for malformed in "${malformed_reasons[@]}"; do
      printf '%s' "$json" | jq -e --arg reason "$malformed" \
        'any(.backlog.records[]; .hold_reason == $reason)' >/dev/null \
        || fail "fleet changed historical literal $malformed"
    done
  done

  out=$(FM_HOME="$home" "$ROOT/bin/fm-tasks-axi.sh" show sample-legacy-call --full)
  raw=$(tasks_in "$home" show sample-legacy-call --full)
  assert_equals "$raw" "$out" "public show changed legacy or unrelated fields"
  out=$(FM_HOME="$home" "$ROOT/bin/fm-tasks-axi.sh" list)
  raw=$(tasks_in "$home" list)
  assert_equals "$raw" "$out" "public list changed output with no reason column"
  for verb in show list; do
    out=$(FM_HOME="$home" "$ROOT/bin/fm-tasks-axi.sh" "$verb" --help)
    raw=$(tasks_in "$home" "$verb" --help)
    assert_equals "$raw" "$out" "public $verb changed help output"
  done
  out=$(FM_HOME="$home" "$ROOT/bin/fm-tasks-axi.sh" show nonexistent-call 2>&1)
  rc=$?
  raw=$(tasks_in "$home" show nonexistent-call 2>&1)
  raw_rc=$?
  [ "$raw_rc" -ne 0 ] || fail "the missing-task fixture unexpectedly exists"
  expect_code "$raw_rc" "$rc" "public show missing task"
  assert_equals "$raw" "$out" "public show changed a read error"

  expected_reason=$'  Pick route (north); say "yes" or \'no\' - 100% sure %28x%29, café\t\\slash\r\nSecond line\n\n'
  quoted_reason=$(jq -cn --arg value "$expected_reason" '$value')
  for mode in tool manual fallback; do
    case "$mode" in
      manual) printf 'manual\n' > "$home/config/backlog-backend" ;;
      fallback)
        rm "$home/config/backlog-backend"
        cat > "$home/fakebin/tasks-axi" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = list ]; then
  printf 'read failed: literal %%28 and fm-hold-v1:bm9ydGg=\n' >&2
  exit 1
fi
exec "$REAL_TASKS_AXI" "$@"
SH
        chmod +x "$home/fakebin/tasks-axi"
        ;;
    esac
    start=$(PATH="$home/fakebin:$PATH" REAL_TASKS_AXI="$TASKS_AXI_BIN" FM_HOME="$home" \
      FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" FM_CONFIG_OVERRIDE="$home/config" \
      FM_BOOTSTRAP_NETWORK=skip "$ROOT/bin/fm-session-start.sh" 2>&1 || true)
    assert_contains "$start" "$quoted_reason" "startup $mode changed the encoded reason"
    assert_contains "$start" 'Investigate literal %28' "startup $mode changed the title"
    assert_contains "$start" "$legacy" "startup $mode changed the legacy reason"
    assert_contains "$start" '"fm-hold-v1:bm9ydGg="' "startup $mode decoded a reason twice"
    for malformed in "${malformed_reasons[@]}"; do
      assert_contains "$start" "$malformed" "startup $mode changed historical literal $malformed"
    done
    if [ "$mode" = fallback ]; then
      assert_contains "$start" 'read failed: literal %28 and fm-hold-v1:bm9ydGg=' \
        "startup changed unrelated error text"
    fi
  done
  rm "$home/fakebin/tasks-axi"
  out=$(PATH="$home/fakebin:$PATH" FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" \
    FM_DATA_OVERRIDE="$home/data" FM_CONFIG_OVERRIDE="$home/config" \
    "$ROOT/bin/fm-afk-return.sh" check 2>&1 || true)
  assert_contains "$out" "$quoted_reason" "return brief changed the encoded reason"
  assert_contains "$out" "$quoted_title" "return brief changed the title"
  assert_contains "$out" "$quoted_legacy" "return brief changed the legacy reason"
  for malformed in "${malformed_reasons[@]}"; do
    assert_contains "$out" "$malformed" "return brief changed historical literal $malformed"
  done
  pass "marked hold reasons round-trip through public reads, fleet, startup, and return without changing other fields"
}

test_answer_words_are_opt_in
test_hold_reason_round_trips_awkward_characters
test_uninventoried_report_decision_refuses_completion
test_completion_gate_attests_and_transfers
# --- deadline defaults (ported from doitdigital0495/firstmate@78c946be9, MIT) --
# NOW values are fixture clocks: FM_CAPTAIN_HOLD_NOW drives hold-set and due time.
DD_HOLD=2026-07-20T12:00:00Z
DD_BY=2026-07-21T12:00:00Z
dd_hold() {  # <home> <id> <class> [<extra hold args...>]
  local home=$1 id=$2 class=$3
  shift 3
  FM_CAPTAIN_HOLD_NOW=$DD_HOLD run_captain "$home" hold "$id" --title "Pick the wording of $id" \
    --reason "Choose go or wait" --repo sample --recommend "go live" --default-by "$DD_BY" --class "$class" "$@"
}
dd_at() {  # <now> <home> <command args...>
  local now=$1 home=$2
  shift 2
  FM_CAPTAIN_HOLD_NOW=$now run_captain "$home" "$@"
}

test_deadline_default_refuses_every_reserved_class() {
  (
    local home class
    home=$(make_home default-refused)
    for class in payments billing legal product member-copy copy credentials credential production data-rewriting security outward-facing money destructive irreversible; do
      cp "$home/data/backlog.md" "$home/before"
      if dd_hold "$home" "sample-$class" "$class" >/dev/null 2>"$home/err"; then
        fail "a reserved class $class accepted a deadline default"
      fi
      assert_grep "reserved class $class can never carry a deadline default" "$home/err" "wrong refusal for $class"
      cmp "$home/before" "$home/data/backlog.md" || fail "the refused $class default changed the backlog"
    done
    pass "every reserved class refuses a deadline default and writes nothing"
  )
}

test_deadline_default_refuses_unknown_and_malformed_requests() {
  (
    local home
    home=$(make_home default-unknown)
    if dd_hold "$home" sample-unknown mystery >/dev/null 2>"$home/err"; then fail "an unknown class accepted a default"; fi
    assert_grep "cannot determine that class 'mystery'" "$home/err" "an unknown class did not name why it refused"
    if dd_hold "$home" sample-noclass "" >/dev/null 2>"$home/err"; then fail "a default without a class was accepted"; fi
    assert_grep "needs --recommend, --default-by and --class together" "$home/err" "a missing class did not refuse"
    if FM_CAPTAIN_HOLD_NOW=$DD_HOLD run_captain "$home" hold sample-half --title "Half" --reason "r" --repo sample \
      --recommend "go" >/dev/null 2>"$home/err"; then fail "a recommendation without a deadline was accepted"; fi
    assert_grep "together" "$home/err" "a lone recommendation did not refuse"
    if dd_hold "$home" sample-past fleet --cause policy >/dev/null 2>"$home/err"; then fail "a policy call accepted a default"; fi
    assert_grep "raised for policy can never carry" "$home/err" "a policy call did not refuse"
    if dd_hold "$home" sample-cred fleet --cause credential >/dev/null 2>"$home/err"; then fail "a credential call accepted a default"; fi
    if FM_CAPTAIN_HOLD_NOW=2026-07-22T00:00:00Z run_captain "$home" hold sample-late --title "Late" --reason "r" --repo sample \
      --recommend "go" --default-by "$DD_BY" --class fleet >/dev/null 2>"$home/err"; then fail "a deadline in the past was accepted"; fi
    assert_grep "later than the hold time" "$home/err" "a past deadline did not refuse"
    if dd_hold "$home" sample-badstamp fleet --default-by 2026-07-21 >/dev/null 2>"$home/err"; then fail "a date-only deadline was accepted"; fi
    if dd_hold "$home" sample-touch fleet --touches src/a.sh >/dev/null 2>"$home/err"; then fail "touched paths with no rules file were accepted"; fi
    assert_grep "no rules file" "$home/err" "a missing rules file did not refuse"
    mkdir -p "$home/config/admission"
    printf 'infra/** production\nbilling/** payments\n' > "$home/config/admission/captain-hold-defaults.rules"
    if dd_hold "$home" sample-touch fleet --touches billing/invoice.sh >/dev/null 2>"$home/err"; then fail "a touched reserved path was accepted"; fi
    assert_grep "reserved class(es) payments" "$home/err" "the path classifier's verdict was not named"
    dd_hold "$home" sample-touch-ok fleet --touches docs/readme.md >/dev/null 2>"$home/err" \
      || fail "an unflagged touched path refused a default: $(cat "$home/err")"
    if tasks_in "$home" show sample-unknown >/dev/null 2>&1; then fail "a refused default still created its task"; fi
    pass "unknown classes, missing fields, policy and credential calls, past deadlines and reserved paths all refuse"
  )
}

test_deadline_default_dry_run_logs_and_answers_nothing() {
  (
    local home out show rows
    home=$(make_home default-dry)
    dd_hold "$home" sample-dry fleet >/dev/null || fail "could not hold a call with a default"
    [ -z "$(dd_at 2026-07-21T11:00:00Z "$home" defaults-due)" ] || fail "a default listed before its deadline"
    rows=$(dd_at 2026-07-21T12:00:01Z "$home" defaults-due)
    assert_contains "$rows" "sample-dry" "the due default was not listed"
    assert_contains "$rows" "dry-run" "the due list did not name the dry-run mode"
    out=$(dd_at 2026-07-21T12:00:01Z "$home" answer sample-dry --deadline-default) \
      || fail "the dry-run default failed"
    assert_contains "$out" "dry-run: would answer sample-dry" "the dry run did not say what it would answer"
    assert_contains "$out" "nothing was answered" "the dry run did not say it answered nothing"
    show=$(tasks_in "$home" show sample-dry --full)
    assert_contains "$show" "held: yes" "the dry run released the call"
    assert_not_contains "$show" "Resolution mode" "the dry run wrote a resolution record"
    assert_grep "would-answer task=sample-dry" "$home/state/captain-hold-default.log" "the dry run was not logged"
    assert_grep "by=$DD_BY class=fleet recommend=go live" "$home/state/captain-hold-default.log" "the log lost what it would answer"
    dd_at 2026-07-21T12:05:00Z "$home" answer sample-dry --deadline-default >/dev/null
    [ "$(grep -c 'would-answer' "$home/state/captain-hold-default.log")" = 1 ] || fail "a repeated dry run logged twice"
    assert_contains "$(dd_at 2026-07-21T12:05:00Z "$home" defaults-due)" "yes" "a logged default was not marked logged"
    printf 'garbage\n' > "$home/config/captain-hold-defaults"
    dd_at 2026-07-21T12:05:00Z "$home" answer sample-dry --deadline-default | grep -q 'dry-run' \
      || fail "an unreadable mode did not stay dry-run"
    pass "dry-run (the default) logs once, lists the call and answers nothing"
  )
}

test_deadline_default_live_applies_with_the_not_the_captain_label() {
  (
    local home out show
    home=$(make_home default-live)
    printf 'live\n' > "$home/config/captain-hold-defaults"
    dd_hold "$home" sample-live docs >/dev/null || fail "could not hold a call with a default"
    if dd_at 2026-07-21T11:00:00Z "$home" answer sample-live --deadline-default >/dev/null 2>"$home/err"; then
      fail "a default applied before its deadline"
    fi
    assert_grep "no deadline default due" "$home/err" "an early default did not say why it refused"
    if dd_at 2026-07-21T13:00:00Z "$home" answer sample-live --deadline-default --decision-file /dev/null >/dev/null 2>&1; then
      fail "a caller supplied the default's words"
    fi
    out=$(dd_at 2026-07-21T13:00:00Z "$home" answer sample-live --deadline-default) || fail "the live default failed"
    assert_contains "$out" "deadline-default: sample-live" "the live default did not report its mode"
    show=$(tasks_in "$home" show sample-live --full)
    assert_contains "$show" "state: done" "the live default did not close the call"
    assert_contains "$show" "Resolution mode: deadline-default" "the record lost its deadline-default mode"
    assert_contains "$show" "Deadline default (not the captain's words):" "the record lost the not-the-captain label"
    assert_contains "$show" "These are not the captain's words" "the recorded words do not say they are not the captain's"
    assert_not_contains "$show" "Captain decision:" "the default was labelled as a captain decision"
    if run_captain "$home" answered sample-live >/dev/null 2>&1; then fail "answered accepted a deadline default as the captain's word"; fi
    dd_at 2026-07-21T13:05:00Z "$home" answer sample-live --deadline-default >/dev/null \
      || fail "an identical default retry was not idempotent"
    [ -z "$(dd_at 2026-07-21T13:05:00Z "$home" defaults-due)" ] || fail "a closed call stayed in the due list"
    pass "live mode applies the default under a label that says it is not the captain's words"
  )
}

test_deadline_default_with_answer_words_records_no_selected_answer() {
  (
    local home show
    home=$(make_home default-answer-words)
    printf 'live\n' > "$home/config/captain-hold-defaults"
    touch "$home/config/hold-answer-words"
    dd_hold "$home" sample-words docs >/dev/null || fail "could not hold a call with a default"
    dd_at 2026-07-21T13:00:00Z "$home" answer sample-words --deadline-default >/dev/null \
      || fail "the live default failed with answer words enabled"
    show=$(tasks_in "$home" show sample-words --full)
    assert_contains "$show" "Resolution mode: deadline-default" "the record lost its deadline-default mode"
    assert_contains "$show" "Deadline default (not the captain's words):" "the record lost the not-the-captain label"
    assert_not_contains "$show" "Selected answer:" "a deadline default was recorded as the captain's selected answer"
    pass "a deadline default with answer words enabled records no selected answer"
  )
}

test_real_answer_wins_and_later_answer_supersedes_the_default() {
  (
    local home show
    home=$(make_home default-race)
    printf 'live\n' > "$home/config/captain-hold-defaults"
    dd_hold "$home" sample-first docs >/dev/null || fail "could not hold the first call"
    printf 'Wait, do not ship it.\n' > "$home/real.txt"
    dd_at 2026-07-21T00:00:00Z "$home" answer sample-first --decision-file "$home/real.txt" >/dev/null \
      || fail "the captain's answer was refused"
    [ -z "$(dd_at 2026-07-21T13:00:00Z "$home" defaults-due)" ] || fail "an answered call stayed due"
    if dd_at 2026-07-21T13:00:00Z "$home" answer sample-first --deadline-default >/dev/null 2>&1; then
      fail "a default overwrote the captain's answer"
    fi
    show=$(tasks_in "$home" show sample-first --full)
    assert_contains "$show" "Wait, do not ship it." "the captain's answer was lost"
    assert_not_contains "$show" "deadline-default" "a default was recorded over the captain's answer"
    run_captain "$home" answered sample-first >/dev/null || fail "the captain's answer stopped counting"

    dd_hold "$home" sample-second docs >/dev/null || fail "could not hold the second call"
    dd_at 2026-07-21T13:00:00Z "$home" answer sample-second --deadline-default >/dev/null || fail "the default failed"
    printf 'Actually, hold off.\n' > "$home/late.txt"
    dd_at 2026-07-22T00:00:00Z "$home" answer sample-second --decision-file "$home/late.txt" >/dev/null \
      || fail "a late captain answer was refused after a default"
    show=$(tasks_in "$home" show sample-second --full)
    assert_contains "$show" "Actually, hold off." "the late captain answer was not recorded"
    assert_contains "$show" "Supersedes the deadline default" "the late answer did not name the default it replaces"
    assert_contains "$show" "Deadline default (not the captain's words):" "the superseded default's record was lost"
    run_captain "$home" answered sample-second >/dev/null || fail "the late captain answer did not count as the captain's"
    pass "a captain answer first always wins; one after a default supersedes it"
  )
}

test_deadline_default_is_listed_by_the_wake_drain_and_applies_nothing() {
  (
    local home drain show
    home=$(make_home default-drain)
    dd_hold "$home" sample-drain fleet >/dev/null || fail "could not hold the call"
    drain=$(FM_CAPTAIN_HOLD_NOW=2026-07-21T11:00:00Z run_drain "$home") || fail "the drain failed before the deadline"
    assert_not_contains "$drain" "DEFAULTS DUE" "the drain listed a default before its deadline"
    drain=$(FM_CAPTAIN_HOLD_NOW=2026-07-21T13:00:00Z run_drain "$home") || fail "the drain failed after the deadline"
    assert_contains "$drain" "DEFAULTS DUE (dry-run: nothing will be answered" "the dry-run drain header is missing"
    assert_contains "$drain" "sample-drain: no captain answer by $DD_BY" "the drain did not list the due call"
    printf 'live\n' > "$home/config/captain-hold-defaults"
    drain=$(FM_CAPTAIN_HOLD_NOW=2026-07-21T13:00:00Z run_drain "$home") || fail "the live drain failed"
    assert_contains "$drain" "recorded as not the captain's words" "the live drain header does not say the default is not the captain's"
    show=$(tasks_in "$home" show sample-drain --full)
    assert_contains "$show" "held: yes" "the drain applied a default by itself"
    pass "the wake drain lists a due default in both modes and answers nothing"
  )
}

test_deadline_default_parent_channel_lines_say_it_is_not_the_captain() {
  (
    local home mate line
    mate=$(make_home default-parent-mate)
    home=$(make_home default-parent-main)
    printf 'live\n' > "$mate/config/captain-hold-defaults"
    printf 'sample-mate\n' > "$mate/.fm-secondmate-home"
    printf 'schema=fm-secondmate-parent.v1\nroute=local\nparent_home=%s\n' "$home" > "$mate/.fm-secondmate-parent"
    dd_hold "$mate" sample-up fleet >/dev/null || fail "could not hold the call in the mate"
    dd_at 2026-07-21T13:00:00Z "$mate" answer sample-up --deadline-default >/dev/null || fail "the live default failed"
    line=$(cat "$home/state/sample-mate.status" 2>/dev/null) || line=''
    assert_contains "$line" "deadline default, not the captain" "the published hold line does not say it carries a default"
    assert_contains "$line" "resolved [key=captain-hold-sample-up-1]" "the default's resolution was not published"
    assert_contains "$line" "not the captain's words" "the published resolution does not say it is not the captain's"
    pass "parent-channel lines for a deadline default say it is not the captain's"
  )
}

test_deadline_default_deferral_clears_or_replaces_the_default() {
  (
    local home parent show
    home=$(make_home default-deferred)
    parent=$(make_home default-deferred-parent)
    printf 'live\n' > "$home/config/captain-hold-defaults"
    printf 'sample-mate\n' > "$home/.fm-secondmate-home"
    printf 'schema=fm-secondmate-parent.v1\nroute=local\nparent_home=%s\n' "$parent" > "$home/.fm-secondmate-parent"
    cp "$home/data/backlog.md" "$home/before"
    if dd_hold "$home" sample-inside docs --until 2026-08-15 >/dev/null 2>"$home/err"; then
      fail "a default due inside its own deferral was accepted"
    fi
    assert_grep "later than --until 2026-08-15" "$home/err" "a default inside the deferral did not say why it refused"
    cmp "$home/before" "$home/data/backlog.md" || fail "the refused deferral changed the backlog"
    [ ! -e "$home/state/captain-hold-default/sample-inside.default" ] || fail "the refused deferral wrote a default record"

    dd_hold "$home" sample-later docs >/dev/null || fail "could not hold the call"
    cp "$home/data/backlog.md" "$home/before"
    if FM_CAPTAIN_HOLD_NOW=2026-07-20T18:00:00Z run_captain "$home" hold sample-later --reason "Choose go or wait" \
      --until 2026-08-15 --recommend "go live" --default-by 2026-08-15T00:00:00Z --class docs >/dev/null 2>"$home/err"; then
      fail "a re-hold's default at the --until date was accepted"
    fi
    cmp "$home/before" "$home/data/backlog.md" || fail "the refused re-hold changed the backlog"
    assert_grep "by=$DD_BY" "$home/state/captain-hold-default/sample-later.default" "the refused re-hold changed the default"

    FM_CAPTAIN_HOLD_NOW=2026-07-20T18:00:00Z run_captain "$home" hold sample-later --reason "Choose go or wait" \
      --until 2026-08-15 >/dev/null || fail "the captain's later was refused"
    assert_grep "default cleared: captain deferred to 2026-08-15 task=sample-later hold=$DD_HOLD" \
      "$home/state/captain-hold-default.log" "the clearing was not logged"
    assert_grep "captain hold sample-later: Choose go or wait (default cleared: captain deferred to 2026-08-15)" \
      "$parent/state/sample-mate.status" "the parent channel was not told the default was cleared"
    [ -z "$(dd_at 2026-08-15T00:00:00Z "$home" defaults-due)" ] || fail "a deferred call came due on its return"
    if dd_at 2026-08-15T00:00:00Z "$home" answer sample-later --deadline-default >/dev/null 2>&1; then
      fail "a deferred call took its old default"
    fi
    show=$(tasks_in "$home" show sample-later --full)
    assert_not_contains "$show" "Resolution mode" "a deferred call was answered by its old default"

    dd_hold "$home" sample-fresh docs >/dev/null || fail "could not hold the fresh call"
    FM_CAPTAIN_HOLD_NOW=2026-07-20T18:00:00Z run_captain "$home" hold sample-fresh --reason "Choose go or wait" \
      --until 2026-08-15 --recommend "wait" --default-by 2026-08-16T12:00:00Z --class docs >/dev/null \
      || fail "a deferral with a fresh later default was refused"
    [ -z "$(dd_at 2026-08-16T11:00:00Z "$home" defaults-due)" ] || fail "the fresh default came due before its deadline"
    assert_contains "$(dd_at 2026-08-16T13:00:00Z "$home" defaults-due)" "sample-fresh" "the fresh default never came due"
    dd_at 2026-08-16T13:00:00Z "$home" answer sample-fresh --deadline-default >/dev/null || fail "the fresh default failed"
    show=$(tasks_in "$home" show sample-fresh --full)
    assert_contains "$show" "its recommendation: wait." "the fresh default did not replace the old one"
    pass "a deferral clears the default unless it brings a later one, and a default inside the deferral refuses"
  )
}

test_deadline_default_active_rehold_keeps_its_published_default() {
  (
    local home
    home=$(make_home default-rehold)
    dd_hold "$home" sample-again fleet >/dev/null || fail "could not hold the call"
    cp "$home/data/backlog.md" "$home/before"
    cp "$home/state/captain-hold-default/sample-again.default" "$home/record"
    if FM_CAPTAIN_HOLD_NOW=2026-07-20T13:00:00Z run_captain "$home" hold sample-again --reason "Choose go or wait" \
      --recommend "wait" --default-by "$DD_BY" --class fleet >/dev/null 2>"$home/err"; then
      fail "an active call swapped its published default"
    fi
    assert_grep "already carries a different deadline default" "$home/err" "the swap did not say why it refused"
    cmp "$home/before" "$home/data/backlog.md" || fail "the refused swap changed the backlog"
    cmp "$home/record" "$home/state/captain-hold-default/sample-again.default" || fail "the refused swap changed the record"
    FM_CAPTAIN_HOLD_NOW=2026-07-20T13:00:00Z dd_hold "$home" sample-again fleet >/dev/null \
      || fail "an identical re-hold was refused"
    cmp "$home/record" "$home/state/captain-hold-default/sample-again.default" || fail "an identical re-hold changed the record"
    pass "an active call refuses a different default and accepts an identical repeat"
  )
}

test_deadline_default_rehold_after_an_answer_never_inherits_it() {
  (
    local home
    home=$(make_home default-stale)
    printf 'live\n' > "$home/config/captain-hold-defaults"
    tasks_in "$home" add sample-stale "Ship the stale fixture" --kind ship --repo sample >/dev/null
    FM_CAPTAIN_HOLD_NOW=$DD_HOLD run_captain "$home" hold sample-stale --reason "Choose go or wait" \
      --recommend "go live" --default-by "$DD_BY" --class docs >/dev/null || fail "could not hold the call"
    printf 'Go.\n' > "$home/go.txt"
    dd_at 2026-07-20T13:00:00Z "$home" answer sample-stale --decision-file "$home/go.txt" --release --no-phases >/dev/null \
      || fail "the captain's release was refused"
    FM_CAPTAIN_HOLD_NOW=2026-07-20T14:00:00Z run_captain "$home" hold sample-stale --reason "A new question" >/dev/null \
      || fail "could not re-hold the call"
    [ -z "$(dd_at 2026-07-22T00:00:00Z "$home" defaults-due)" ] || fail "a re-held call inherited a stale default"
    if dd_at 2026-07-22T00:00:00Z "$home" answer sample-stale --deadline-default >/dev/null 2>&1; then
      fail "a re-held call took a stale default"
    fi
    pass "a call re-held for a new question never inherits the old default"
  )
}

test_keyed_answer_supersedes_a_deadline_default() {
  (
    local home out show
    home=$(make_home default-keyed)
    printf 'live\n' > "$home/config/captain-hold-defaults"
    dd_hold "$home" sample-keyed docs >/dev/null || fail "could not hold the call"
    dd_at 2026-07-21T13:00:00Z "$home" answer sample-keyed --deadline-default >/dev/null || fail "the default failed"
    out=$(printf 'sample-keyed\tActually, hold off.\tCaptain\n' \
      | dd_at 2026-07-22T00:00:00Z "$home" answers --any-origin --source "keyed supersede fixture") \
      || fail "the keyed answer was refused after a default"
    assert_contains "$out" "closed: sample-keyed" "the keyed answer did not close over the default"
    show=$(tasks_in "$home" show sample-keyed --full)
    assert_contains "$show" "Actually, hold off." "the keyed answer was not recorded"
    assert_contains "$show" "Supersedes the deadline default" "the keyed answer did not name the default it replaces"
    run_captain "$home" answered sample-keyed >/dev/null || fail "the keyed answer did not count as the captain's"
    pass "a keyed captain answer supersedes a deadline default"
  )
}

test_answer_records_and_closes
test_answered_reports_only_a_recorded_captain_answer
test_answer_reads_the_decision_from_stdin
test_option_answers_keep_their_displayed_words
test_release_frees_held_work
test_release_requires_phases_filed
test_release_refuses_no_phases_for_a_declared_post_merge_step
test_release_is_attended_only
test_release_rechecks_away_after_waiting_on_task_lock
test_hold_stamp_precedes_hold_visibility
test_interrupted_answer_preserves_hold_age
test_deferral_leaves_captains_call_until_due
test_out_of_band_close_is_recordable
test_visual_review_uses_shared_completion_owner
test_none_inventory_and_resolved_prose_do_not_create_holds
test_completion_keeps_an_armed_pr_identity_last
test_completion_replaces_a_pair_recorded_after_pr
test_terminal_single_owner_status_decision_does_not_block_empty_inventory
test_secondmate_hold_stays_in_authoritative_home
test_secondmate_home_publishes_holds_and_answers
test_external_hold_publishes_a_declared_wait_not_a_decision
test_external_rehold_closes_the_earlier_decision
test_hold_answer_closes_originating_decision_key
test_hold_closes_the_origin_key_on_the_origin_stream
test_secondmate_reconcile_publishes_before_request_retirement
test_bound_channel_answers_close_at_answer_time
test_lavish_release_choice_needs_its_phases
test_reconcile_never_closes_through_the_keyed_answer_intake
test_normal_answers_retire_pending_reconcile_requests
# A hold that raises a choice (cause decision or policy) must name its options
# and a recommendation before it becomes a card; waits that are not choices and
# a deferral re-hold are exempt. The suite's seam skips the check, so each call
# here runs with it unset and asserts what was published and what was refused.
# A standing dated item (a recurring check, not a captain call) keeps its date
# gate in the backlog but never reaches the parent channel as a needs-decision,
# so the open-decision reminder has no key to re-arm. A hold without --standing
# is unchanged.
test_standing_hold_posts_no_parent_decision() {
  local parent mate fakebin channel decision cc rc
  parent=$(make_home parent-standing)
  mate="$TMP_ROOT/standing-mate-home"
  mkdir -p "$mate/data" "$mate/state" "$mate/config" "$mate/projects"
  fm_test_tasks_toml "$mate/.tasks.toml"
  printf '# Synthetic secondmate home\n' > "$mate/AGENTS.md"
  printf 'standing-mate\n' > "$mate/.fm-secondmate-home"
  printf 'schema=fm-secondmate-parent.v1\nroute=local\nparent_home=%s\n' "$parent" \
    > "$mate/.fm-secondmate-parent"
  printf '## In flight\n\n## Queued\n\n## Done\n' > "$mate/data/backlog.md"
  fakebin=$(fm_fakebin "$mate")
  fm_fake_exit0 "$fakebin" tmux treehouse no-mistakes gh gh-axi
  channel="$parent/state/standing-mate.status"
  decision="$mate/decision.txt"

  rc=0
  run_captain "$mate" hold standing-bad --title "Recurring check" --reason "weekly dated check" \
    --repo sample --standing >/dev/null 2>"$mate/standing-bad.err" || rc=$?
  [ "$rc" -ne 0 ] || fail "--standing without --until was accepted"
  assert_contains "$(cat "$mate/standing-bad.err")" "--standing needs --until" \
    "the refusal did not name the missing --until"

  run_captain "$mate" hold standing-call --title "Recurring check" --reason "weekly dated check" \
    --repo sample --until 2099-01-01 --standing >/dev/null \
    || fail "standing hold failed"
  run_captain "$mate" hold standing-call --reason "weekly dated check" --until 2099-01-08 --standing >/dev/null \
    || fail "standing re-hold failed"
  cc=$(grep -c 'captain-hold-standing-call' "$channel" 2>/dev/null || true)
  [ "${cc:-0}" = 0 ] || fail "a standing hold reached the parent channel: $(cat "$channel")"
  PATH="$mate/fakebin:$PATH" FM_HOME="$mate" FM_STATE_OVERRIDE="$mate/state" \
    FM_DATA_OVERRIDE="$mate/data" FM_CONFIG_OVERRIDE="$mate/config" \
    FM_PROJECTS_OVERRIDE="$mate/projects" FM_SNAPSHOT_NOW=2026-07-14T12:00:00Z \
    "$ROOT/bin/fm-fleet-snapshot.sh" --json \
    | jq -e '[.backlog.records[] | select(.id == "standing-call")][0] | .hold_until == "2099-01-08"' >/dev/null \
    || fail "a standing hold lost its date gate"

  printf 'done\n' > "$decision"
  run_captain "$mate" answer standing-call --decision-file "$decision" --release --no-phases >/dev/null \
    || fail "standing answer failed"
  cc=$(grep -c 'captain-hold-standing-call' "$channel" 2>/dev/null || true)
  [ "${cc:-0}" = 0 ] || fail "answering a standing hold posted a resolved line: $(cat "$channel")"

  # A plain hold on the same task is an ordinary captain call again.
  run_captain "$mate" hold standing-call --reason "now a real choice" >/dev/null \
    || fail "plain re-hold after a standing hold failed"
  assert_grep 'needs-decision [key=captain-hold-standing-call-2]' \
    <(sed -E 's/ \[at=[0-9]+\]//' "$channel") "a plain hold after a standing one did not publish"

  # An active plain hold cannot become a standing one: its open key would never close.
  rc=0
  run_captain "$mate" hold standing-call --reason "now a real choice" --until 2099-02-01 --standing \
    >/dev/null 2>"$mate/standing-active.err" || rc=$?
  [ "$rc" -ne 0 ] || fail "--standing was accepted over an active published hold"
  pass "a standing hold keeps its date gate and posts nothing to the parent channel; plain holds are unchanged"
}

test_decision_hold_refuses_a_reason_without_options_and_recommendation() {
  local home err id rc
  home=$(make_home hold-shape)
  err="$home/shape.err"
  hold_shaped() {  # <id> <args...>: the check on, stderr in $err, rc in $rc
    local hid=$1
    shift
    rc=0
    FM_TEST_HOLD_SHAPE=on run_captain "$home" hold "$hid" --title "Shape $hid" "$@" \
      >/dev/null 2>"$err" || rc=$?
  }

  hold_shaped shape-none --reason "Pick the rollout window"
  [ "$rc" -ne 0 ] || fail "a decision hold with no options and no recommendation was accepted"
  assert_grep 'names no options and no recommendation' "$err" "the refusal did not name both gaps"
  assert_grep 'external or tool' "$err" "the refusal did not point a non-choice wait at its cause"

  hold_shaped shape-no-rec --reason "Options: 1) Monday, 2) Tuesday"
  [ "$rc" -ne 0 ] || fail "a decision hold with no recommendation was accepted"
  assert_grep 'names no recommendation' "$err" "the refusal did not name the missing recommendation"
  assert_no_grep 'no options' "$err" "the refusal named options that were present"

  hold_shaped shape-no-opt --reason "I recommend Monday for the rollout"
  [ "$rc" -ne 0 ] || fail "a decision hold with no options was accepted"
  assert_grep 'names no options' "$err" "the refusal did not name the missing options"
  assert_no_grep 'no recommendation' "$err" "the refusal named a recommendation that was present"

  hold_shaped shape-policy --cause policy --reason "Approve the cleanup"
  [ "$rc" -ne 0 ] || fail "a policy hold with no options and no recommendation was accepted"

  hold_shaped shape-ok --reason "Pick the rollout window: 1) Monday, 2) Tuesday. Recommend 1."
  [ "$rc" -eq 0 ] || fail "a decision hold with enumerated options and a recommendation was refused: $(cat "$err")"
  hold_shaped shape-words --reason "Two options: ship now or wait; my recommendation is wait"
  [ "$rc" -eq 0 ] || fail "a decision hold with an options word and a recommendation was refused: $(cat "$err")"
  hold_shaped shape-yesno --reason "Merge it, yes or no? Recommend yes"
  [ "$rc" -eq 0 ] || fail "a yes-or-no decision hold with a recommendation was refused: $(cat "$err")"

  # Waits that are not choices, steps he runs and a deferral re-hold are exempt.
  for id in external tool credential sudo physical; do
    hold_shaped "shape-$id" --cause "$id" --reason "waiting on the $id"
    [ "$rc" -eq 0 ] || fail "a $id hold was refused for lacking options: $(cat "$err")"
  done
  hold_shaped shape-later --reason "Pick the rollout window later" --until 2099-01-01
  [ "$rc" -eq 0 ] || fail "a deferral re-hold was refused for lacking options: $(cat "$err")"
  pass "a decision or policy hold names its options and a recommendation; waits that are not choices stay exempt"
}

test_standing_hold_posts_no_parent_decision
test_reconcile_closes_with_evidence_or_keeps_the_call_open
test_reconcile_outcomes_retry_partial_failures_once
test_unbound_source_closes_no_hold
test_legacy_identities_keep_working
test_board_answer_reaches_the_keyed_answer_intake
test_chat_channel_feeds_the_same_keyed_answer_intake
test_send_refuses_a_non_captain_answer_to_a_held_key
test_send_finds_a_hold_by_backend_identity_and_real_records
test_send_refuses_when_the_backlog_cannot_be_read
test_send_lets_firstmate_answer_an_external_wait
test_origin_slug_validation_precedes_path_construction
test_status_resolution_over_an_open_hold_is_signalled
test_legitimate_holds_produce_no_divergence_signal
test_handed_back_relay_closes_without_an_answer
test_verify_resolves_a_hold_migrated_to_beads_notes
test_verify_resolves_a_hold_migrated_under_the_configured_prefix
test_marker_noted_row_wins_over_a_prefix_namesake
test_complete_accepts_a_migrated_inventory_on_beads
test_verify_names_the_unresolvable_legacy_id_once
test_verify_resolves_a_pre_collapse_key_through_its_derived_marker
test_captain_hold_mutations_address_the_beads_backend
test_hold_creates_a_captain_row_when_beads_requires_due_without_custom_type
test_deadline_default_refuses_every_reserved_class
test_deadline_default_refuses_unknown_and_malformed_requests
test_deadline_default_dry_run_logs_and_answers_nothing
test_deadline_default_live_applies_with_the_not_the_captain_label
test_deadline_default_with_answer_words_records_no_selected_answer
test_real_answer_wins_and_later_answer_supersedes_the_default
test_deadline_default_deferral_clears_or_replaces_the_default
test_deadline_default_active_rehold_keeps_its_published_default
test_deadline_default_rehold_after_an_answer_never_inherits_it
test_keyed_answer_supersedes_a_deadline_default
test_deadline_default_is_listed_by_the_wake_drain_and_applies_nothing
test_deadline_default_parent_channel_lines_say_it_is_not_the_captain
test_decision_hold_refuses_a_reason_without_options_and_recommendation
