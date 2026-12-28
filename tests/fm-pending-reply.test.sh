#!/usr/bin/env bash
# Parent-owned secondmate pending-reply guards (bin/fm-pending-reply-lib.sh).
#
# Reproduces the missed-report experience: a marked request is delivered, the
# target turn completes, and no correlated parent report arrives. The parent
# must notice without scraping conversation, send exactly one recovery repost,
# and escalate once if that recovery turn is also missed.
#
# Coverage:
#   1. Normal correlated reply resolves once
#   2. Completed turn with no report triggers one recovery only
#   3. Recovery reply resolves the original expectation
#   4. Second missed turn escalates once and remains durable
#   5. Transport success cannot masquerade as reply success
#   6. Unrelated events and stale correlation ids cannot resolve a request
#      - including another mate's line that echoes the request's token, or a
#        token embedded in a longer word
#   7. Restart/compaction preserves the expectation and exact parent destination
#   8. Wrong-home reports are detected but do not silently acknowledge
#   9. Direct unmarked captain input creates no expectation
#  10. fm-send secondmate path embeds corr and creates durable pending records
#  11. Backend busy/idle observation works through the shared busy abstraction
#      used by Pi/Claude secondmate backends (no conversation scrape)
#  12. A remote mate's repost waits for its asynchronous reply mirror to be read
#      past the turn, so a mirrored reply is never nagged and a real miss still
#      gets its one repost
#  13. A same-basename self-home corr= line is restatement-copied onto the parent
#      channel and resolves, including after recovery delivery fails, instead of
#      escalating as a false miss
#  14. The mechanical helper writes the parent channel from (verb, corr, note)
#  15. Remote parent-replies.status is not classified as wrong-home
#  16. An escalated correlation stays retryable while undelivered, is never reset
#      once delivered, and its delivery-unknown decision still closes on resolve
#  17. Recovery and escalation grace are measured from the relevant turn's
#      completion, never from delivery or send time, and each takes one fresh,
#      uncached status read - accepting any verb - immediately before firing
#  18. A same-kind escalation after an operator close appends again and reopens
#      the decision; a retry while that decision is still open appends nothing
#  19. A poll over many open records folds each log once and tests only the lines
#      holding a record's token
#  20. A recovery repost the wait-no-turns hold keeps back for longer than the
#      hold bound is escalated once, durably, and a restart does not repeat it;
#      the hold still holds when the open-decision fold cannot write its files,
#      including on a full disk, while the drain scan keeps its trusted set
#  21. The wrong-home scan reads a child log from a remembered byte offset: a 1 MB
#      log costs only the bytes appended since, a rotated or truncated log is read
#      from its start once, a partial last line is held until it completes
#  22. A request summary keeps accented letters, drops control characters, and
#      caps at 120 characters without splitting one under any caller locale
#      without being lost or counted twice, and the watcher beats between logs
#  23. The correlation id falls back to sha256sum or shasum when openssl is
#      absent, and prints nothing when neither hashing tool is available
# The hold tests run in subshells that set the clock and the config location.
# shellcheck disable=SC2030,SC2031
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=bin/fm-marker-lib.sh
. "$ROOT/bin/fm-marker-lib.sh"
# shellcheck source=bin/fm-pending-reply-lib.sh
. "$ROOT/bin/fm-pending-reply-lib.sh"

SEND="$ROOT/bin/fm-send.sh"
REPORT="$ROOT/bin/fm-secondmate-report.sh"
TMP_ROOT=$(fm_test_tmproot fm-pending-reply)

export FM_PENDING_REPLY_GRACE_SECS=0
export FM_SEND_SETTLE=0

# --- fixtures ---------------------------------------------------------------

make_stubs() {  # <dir> -> fakebin
  local dir=$1 fb="$1/fakebin"
  mkdir -p "$fb"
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
  cat > "$fb/sleep" <<'SH'
#!/usr/bin/env bash
exit 0
SH
  chmod +x "$fb/sleep"
  printf '%s\n' "$fb"
}

setup_parent() {  # <name> -> home
  local home="$TMP_ROOT/$1-$RANDOM"
  mkdir -p "$home/state"
  printf '%s\n' "$home"
}

# Seed a local secondmate home bound to <parent> with identity <id>.
bind_local_mate() {  # <parent-home> <id> -> mate-home
  local parent=$1 id=$2 mate
  mate="$TMP_ROOT/${id}-home-$RANDOM"
  mkdir -p "$mate/state"
  printf '%s\n' "$id" > "$mate/.fm-secondmate-home"
  cat > "$mate/.fm-secondmate-parent" <<EOF
schema=fm-secondmate-parent.v1
route=local
parent_home=$parent
EOF
  printf '%s\n' "$mate"
}

run_send() {
  local fb=$1 home=$2 log=$3; shift 3
  : > "$log"
  env PATH="$fb:$PATH" \
    FM_ROOT_OVERRIDE="$home" FM_HOME="$home" FM_SEND_LOG="$log" FM_SEND_SETTLE=0 \
    FM_PENDING_REPLY_GRACE_SECS=0 \
    "$SEND" "$@" 2>/dev/null
}

phase_of() {  # <state> <corr>
  fm_pending_reply_get "$(fm_pending_reply_path "$1" "$2")" phase
}

# A local steer now rides the durable steering inbox rather than the typed
# channel, so marker/corr assertions read the latest enqueued record through
# the production owner (bin/fm-task-inbox-lib.sh).
latest_record_body() {  # <home> <task>
  local rec
  rec=$(find "$1/state/$2.inbox" -maxdepth 1 -name '*.msg' 2>/dev/null | sort | tail -1)
  [ -n "$rec" ] || return 1
  bash -c '. "$1"; fm_task_inbox_body "$2"' _ "$ROOT/bin/fm-task-inbox-lib.sh" "$rec"
}

# --- tests ------------------------------------------------------------------

test_create_records_request_prs() {
  local home state corr rec
  home=$(setup_parent request-fields)
  state="$home/state"
  corr=$(fm_pending_reply_create "$home" "$state" "hibit" \
    "merge https://github.com/o/r/pull/7 then https://github.com/o/r/pull/9; see https://github.com/o/r/pull/7 again")
  rec=$(fm_pending_reply_path "$state" "$corr")
  [ "$(fm_pending_reply_get "$rec" request_prs)" = "https://github.com/o/r/pull/7,https://github.com/o/r/pull/9" ] \
    || fail "request_prs must hold each PR URL once, in order: $(fm_pending_reply_get "$rec" request_prs)"
  corr=$(fm_pending_reply_create "$home" "$state" "hibit" "no links here")
  rec=$(fm_pending_reply_path "$state" "$corr")
  grep -qx 'request_prs=' "$rec" || fail "a request with no PRs records request_prs empty"
  pass "a new expectation records the PR URLs of its full request"
}

test_normal_correlated_reply_resolves_once() {
  local home state corr status rec
  home=$(setup_parent resolve-once)
  state="$home/state"
  export FM_PENDING_REPLY_NOW=1000
  corr=$(fm_pending_reply_create "$home" "$state" "hibit" "audit the ledger")
  fm_pending_reply_mark_delivered "$state" "$corr"
  status="$state/hibit.status"
  if fm_pending_reply_try_resolve "$state" "$corr"; then
    fail "missing status must not resolve"
  fi
  printf 'done [corr=%s]: ledger clean\n' "$corr" > "$status"
  fm_pending_reply_try_resolve "$state" "$corr" || fail "correlated status should resolve"
  [ "$(phase_of "$state" "$corr")" = resolved ] || fail "phase should be resolved"
  # Idempotent second resolve.
  fm_pending_reply_try_resolve "$state" "$corr" || fail "second resolve must stay successful"
  [ "$(phase_of "$state" "$corr")" = resolved ] || fail "phase must remain resolved"
  rec=$(fm_pending_reply_path "$state" "$corr")
  [ "$(fm_pending_reply_get "$rec" resolved_via)" = status ] \
    || fail "resolved_via should be status"
  pass "normal correlated reply resolves once (idempotent)"
}

test_completed_turn_no_report_triggers_one_recovery() {
  local home state corr hook_log rec
  home=$(setup_parent one-recovery)
  state="$home/state"
  hook_log="$TMP_ROOT/recovery-hook.log"
  : > "$hook_log"
  export FM_PENDING_REPLY_NOW=2000
  export FM_PENDING_REPLY_SEND_HOOK='printf "%s\t%s\n" >>"'"$hook_log"'"'
  # The hook above is wrong for eval form - use a function.
  # Invoked indirectly through FM_PENDING_REPLY_SEND_HOOK.
  # shellcheck disable=SC2329
  recovery_hook() {
    printf '%s\t%s\n' "$1" "$2" >> "$hook_log"
  }
  export -f recovery_hook
  export FM_PENDING_REPLY_SEND_HOOK='recovery_hook'

  corr=$(fm_pending_reply_create "$home" "$state" "hibit" "status of phase 7")
  fm_pending_reply_mark_delivered "$state" "$corr"
  # Turn completes with no parent report (the Hi Bit missed-report shape).
  fm_pending_reply_observe_busy "$state" "$corr" busy
  fm_pending_reply_observe_busy "$state" "$corr" idle
  fm_pending_reply_send_recovery "$state" "$corr" \
    || fail "recovery should send after completed turn + grace"
  [ "$(phase_of "$state" "$corr")" = recovery_sent ] \
    || fail "phase should be recovery_sent, got $(phase_of "$state" "$corr")"
  [ -s "$hook_log" ] || fail "recovery hook should have been invoked once"
  # Second attempt must not re-send.
  if fm_pending_reply_send_recovery "$state" "$corr" 2>/dev/null; then
    fail "second recovery must refuse"
  fi
  lines=$(wc -l < "$hook_log" | tr -d ' ')
  [ "$lines" = 1 ] || fail "expected exactly one recovery send, got $lines"
  rec=$(fm_pending_reply_path "$state" "$corr")
  case "$(cat "$hook_log")" in
    *"corr=$corr"*) : ;;
    *) fail "recovery message must carry the original corr"$'\n'"$(cat "$hook_log")" ;;
  esac
  case "$(cat "$hook_log")" in
    *REPOST\ REQUIRED*) : ;;
    *) fail "recovery message must ask for a repost"$'\n'"$(cat "$hook_log")" ;;
  esac
  pass "completed turn with no report triggers exactly one recovery"
}

# A mate waiting on its own open decision is never poked by the recovery; the
# recovery stays unattempted and runs once the decision closes.
test_recovery_waits_while_the_mate_has_an_open_decision() {
  local home state corr hook_log
  home=$(setup_parent decision-wait)
  state="$home/state"
  hook_log="$TMP_ROOT/decision-wait-hook.log"
  : > "$hook_log"
  export FM_PENDING_REPLY_NOW=2500
  mkdir -p "$home/config"
  : > "$home/config/wait-no-turns"
  FM_CONFIG_OVERRIDE="$home/config"
  # Invoked indirectly through FM_PENDING_REPLY_SEND_HOOK.
  # shellcheck disable=SC2329
  decision_wait_hook() {
    printf '%s\n' "$1" >> "$hook_log"
  }
  export -f decision_wait_hook
  export FM_PENDING_REPLY_SEND_HOOK=decision_wait_hook

  corr=$(fm_pending_reply_create "$home" "$state" "hibit" "status of phase 8")
  fm_pending_reply_mark_delivered "$state" "$corr"
  fm_pending_reply_observe_busy "$state" "$corr" busy
  fm_pending_reply_observe_busy "$state" "$corr" idle
  printf 'needs-decision [key=scope]: narrow or wide?\n' >> "$state/hibit.status"
  if fm_pending_reply_send_recovery "$state" "$corr" 2>/dev/null; then
    fail "recovery must wait while the mate waits on its own decision"
  fi
  [ ! -s "$hook_log" ] || fail "recovery poked a mate waiting on its decision"
  [ "$(phase_of "$state" "$corr")" = awaiting_report ] \
    || fail "a deferred recovery must stay unattempted, got $(phase_of "$state" "$corr")"

  printf 'resolved [key=scope]: answered: narrow\n' >> "$state/hibit.status"
  fm_pending_reply_send_recovery "$state" "$corr" || fail "recovery should send once the decision closes"
  [ "$(wc -l < "$hook_log" | tr -d ' ')" = 1 ] || fail "expected exactly one recovery send"
  unset FM_PENDING_REPLY_SEND_HOOK
  unset FM_CONFIG_OVERRIDE
  pass "recovery never pokes a mate waiting on its own decision, and runs once it closes"
}

# Without the flag, an open decision does not hold the recovery.
test_recovery_sends_during_an_open_decision_without_the_flag() {
  local home state corr hook_log
  home=$(setup_parent decision-wait-off)
  state="$home/state"
  hook_log="$TMP_ROOT/decision-wait-off-hook.log"
  : > "$hook_log"
  mkdir -p "$home/config"
  FM_CONFIG_OVERRIDE="$home/config"
  export FM_PENDING_REPLY_NOW=2500
  # shellcheck disable=SC2329
  decision_wait_off_hook() {
    printf '%s\n' "$1" >> "$hook_log"
  }
  export -f decision_wait_off_hook
  export FM_PENDING_REPLY_SEND_HOOK=decision_wait_off_hook
  corr=$(fm_pending_reply_create "$home" "$state" "hibit" "status of phase 8")
  fm_pending_reply_mark_delivered "$state" "$corr"
  fm_pending_reply_observe_busy "$state" "$corr" busy
  fm_pending_reply_observe_busy "$state" "$corr" idle
  printf 'needs-decision [key=scope]: narrow or wide?\n' >> "$state/hibit.status"
  fm_pending_reply_send_recovery "$state" "$corr" \
    || fail "recovery should send while a decision is open when the flag is absent"
  [ "$(wc -l < "$hook_log" | tr -d ' ')" = 1 ] || fail "expected the recovery to send"
  unset FM_PENDING_REPLY_SEND_HOOK
  unset FM_CONFIG_OVERRIDE
  pass "recovery sends during an open decision when config/wait-no-turns is absent"
}

test_recovery_grace_measures_from_turn_completion() {
  local home state corr hook_log lines
  home=$(setup_parent grace-from-completion)
  state="$home/state"
  hook_log="$TMP_ROOT/grace-from-completion.log"
  : > "$hook_log"
  # Invoked indirectly through FM_PENDING_REPLY_SEND_HOOK.
  # shellcheck disable=SC2329
  recovery_hook() { printf '%s\n' ok >> "$hook_log"; }
  export -f recovery_hook
  export FM_PENDING_REPLY_SEND_HOOK='recovery_hook'
  export FM_PENDING_REPLY_GRACE_SECS=120

  export FM_PENDING_REPLY_NOW=20000
  corr=$(fm_pending_reply_create "$home" "$state" "hibit" "long turn then missed report")
  fm_pending_reply_mark_delivered "$state" "$corr"
  fm_pending_reply_observe_busy "$state" "$corr" busy
  # The request turn runs long: it completes 300s after delivery, well past
  # the 120s grace if grace were still measured from delivery.
  export FM_PENDING_REPLY_NOW=20300
  fm_pending_reply_observe_busy "$state" "$corr" idle
  [ "$(fm_pending_reply_get "$(fm_pending_reply_path "$state" "$corr")" request_turn_completed_epoch)" = 20300 ] \
    || fail "setup: turn should complete at 20300"

  # One second after the turn completed: grace has not elapsed from that
  # completion (age 1), even though it long ago elapsed from delivery (age
  # 301). On the tip this fires immediately because grace is measured from
  # delivery.
  export FM_PENDING_REPLY_NOW=20301
  if fm_pending_reply_send_recovery "$state" "$corr" 2>/dev/null; then
    fail "recovery must not fire before grace elapses from the turn's completion"
  fi
  [ ! -s "$hook_log" ] || fail "recovery must not have sent before completion grace elapsed"
  [ "$(phase_of "$state" "$corr")" = awaiting_report ] \
    || fail "phase must stay awaiting_report before completion grace elapsed"

  # 121s after completion: grace has now elapsed from the turn's completion.
  export FM_PENDING_REPLY_NOW=20421
  fm_pending_reply_send_recovery "$state" "$corr" \
    || fail "recovery should fire once grace elapses from the turn's completion"
  lines=$(wc -l < "$hook_log" | tr -d ' ')
  [ "$lines" = 1 ] || fail "expected exactly one recovery send, got $lines"
  [ "$(phase_of "$state" "$corr")" = recovery_sent ] \
    || fail "phase should be recovery_sent, got $(phase_of "$state" "$corr")"

  export FM_PENDING_REPLY_GRACE_SECS=0
  pass "recovery grace is measured from the request turn's completion, not delivery"
}

test_recovery_fresh_status_read_resolves_before_firing() {
  local home state corr status rec
  home=$(setup_parent fresh-read-before-fire)
  state="$home/state"
  status="$state/hibit.status"
  export FM_PENDING_REPLY_SEND_HOOK=true
  export FM_PENDING_REPLY_GRACE_SECS=120
  export FM_PENDING_REPLY_NOW=30000
  corr=$(fm_pending_reply_create "$home" "$state" "hibit" "reply lands just before the demand fires")
  fm_pending_reply_mark_delivered "$state" "$corr"
  fm_pending_reply_observe_busy "$state" "$corr" busy
  export FM_PENDING_REPLY_NOW=30300
  fm_pending_reply_observe_busy "$state" "$corr" idle

  # An earlier resolve attempt with nothing to find caches the current status
  # file's scan signature.
  if fm_pending_reply_try_resolve "$state" "$corr"; then
    fail "setup: nothing should resolve yet"
  fi

  # The correlated reply lands, carrying a non-terminal verb, in a write the
  # cached signature cannot see (for example a same-size rewrite inside the
  # stat timestamp granularity): the cache now matches the file that holds it,
  # so only a read that bypasses the cache can find the reply.
  rec=$(fm_pending_reply_path "$state" "$corr")
  printf 'working [corr=%s]: still wrapping up\n' "$corr" >> "$status"
  fm_pending_reply_set "$rec" parent_status_scan_signature "$(fm_pending_reply_file_signature "$status")"
  if fm_pending_reply_try_resolve "$state" "$corr"; then
    fail "setup: the cached signature should hide the reply from a cached read"
  fi

  # Grace has elapsed from the turn's completion, so the demand is otherwise
  # eligible to fire; its own fresh, uncached read must catch the reply first.
  export FM_PENDING_REPLY_NOW=30421
  if fm_pending_reply_send_recovery "$state" "$corr" 2>/dev/null; then
    fail "recovery must not fire once a correlated reply has landed"
  fi
  [ "$(phase_of "$state" "$corr")" = resolved ] \
    || fail "the fresh pre-fire read should have resolved the record, got $(phase_of "$state" "$corr")"
  [ "$(fm_pending_reply_get "$rec" resolved_via)" = status ] \
    || fail "resolved_via should be status"

  # The missed-report escalation takes the same fresh read before firing.
  export FM_PENDING_REPLY_NOW=31000
  corr=$(fm_pending_reply_create "$home" "$state" "hibit" "reply lands just before the escalation fires")
  rec=$(fm_pending_reply_path "$state" "$corr")
  fm_pending_reply_mark_delivered "$state" "$corr"
  fm_pending_reply_mark_turn_completed "$state" "$corr" request
  export FM_PENDING_REPLY_NOW=31120
  fm_pending_reply_send_recovery "$state" "$corr" || fail "setup: recovery send failed"
  fm_pending_reply_mark_turn_completed "$state" "$corr" recovery
  printf 'working [corr=%s]: still wrapping up\n' "$corr" >> "$status"
  fm_pending_reply_set "$rec" parent_status_scan_signature "$(fm_pending_reply_file_signature "$status")"
  export FM_PENDING_REPLY_NOW=31240
  fm_pending_reply_maybe_escalate "$state" "$corr" 2>/dev/null \
    || fail "the escalation's fresh read should resolve the record"
  [ "$(phase_of "$state" "$corr")" = resolved ] \
    || fail "the fresh pre-escalation read should have resolved the record, got $(phase_of "$state" "$corr")"
  if grep -qF "blocked [key=pending-reply-$corr]" "$status"; then
    fail "escalation must not publish once a correlated reply has landed"
  fi

  unset FM_PENDING_REPLY_SEND_HOOK
  export FM_PENDING_REPLY_GRACE_SECS=0
  pass "one fresh status read immediately before firing catches a just-landed reply, any verb"
}

test_partial_resolve_write_blocks_firing() {
  local home state status hook_log
  home=$(setup_parent partial-resolve-write)
  state="$home/state"
  status="$state/hibit.status"
  hook_log="$TMP_ROOT/partial-resolve-write.log"
  : > "$hook_log"
  # A resolve that commits phase=resolved and then fails a later field write
  # must still stop the repost and the escalation. Run in a subshell so the
  # injected write failure cannot leak into later tests.
  (
    # Invoked indirectly through FM_PENDING_REPLY_SEND_HOOK.
    # shellcheck disable=SC2329
    recovery_hook() { printf '%s\n' sent >> "$hook_log"; }
    eval "_orig_$(declare -f fm_pending_reply_set)"
    fm_pending_reply_set() {
      [ "$2" != resolved_epoch ] || [ "${FAIL_RESOLVED_EPOCH:-0}" != 1 ] || return 1
      _orig_fm_pending_reply_set "$@"
    }

    corr=$(fm_pending_reply_create "$home" "$state" "hibit" "partial resolve before recovery")
    fm_pending_reply_mark_delivered "$state" "$corr"
    fm_pending_reply_mark_turn_completed "$state" "$corr" request
    printf 'working [corr=%s]: still wrapping up\n' "$corr" >> "$status"
    if FAIL_RESOLVED_EPOCH=1 FM_PENDING_REPLY_SEND_HOOK=recovery_hook fm_pending_reply_send_recovery "$state" "$corr" 2>/dev/null; then
      fail "recovery must not fire after a partial resolve"
    fi
    [ "$(phase_of "$state" "$corr")" = resolved ] \
      || fail "partial resolve should leave phase resolved, got $(phase_of "$state" "$corr")"
    [ ! -s "$hook_log" ] || fail "recovery was sent after a partial resolve"

    corr=$(fm_pending_reply_create "$home" "$state" "hibit" "partial resolve before escalation")
    fm_pending_reply_mark_delivered "$state" "$corr"
    fm_pending_reply_mark_turn_completed "$state" "$corr" request
    FM_PENDING_REPLY_SEND_HOOK=true fm_pending_reply_send_recovery "$state" "$corr" \
      || fail "setup: recovery send failed"
    fm_pending_reply_mark_turn_completed "$state" "$corr" recovery
    printf 'working [corr=%s]: still wrapping up\n' "$corr" >> "$status"
    FAIL_RESOLVED_EPOCH=1 fm_pending_reply_maybe_escalate "$state" "$corr" 2>/dev/null || true
    [ "$(phase_of "$state" "$corr")" = resolved ] \
      || fail "partial resolve should block escalation, got $(phase_of "$state" "$corr")"
    if grep -qF "blocked [key=pending-reply-$corr]" "$status"; then
      fail "escalation must not publish after a partial resolve"
    fi
  ) || exit 1
  pass "a resolve that fails after committing resolved still blocks repost and escalation"
}

test_escalation_grace_measures_from_recovery_turn_completion() {
  local home state corr hook_log status_line escalations recheck
  home=$(setup_parent escalation-grace-from-completion)
  state="$home/state"
  hook_log="$TMP_ROOT/escalation-grace-from-completion.log"
  : > "$hook_log"
  # Invoked indirectly through FM_PENDING_REPLY_SEND_HOOK.
  # shellcheck disable=SC2329
  recovery_hook() { printf '%s\n' ok >> "$hook_log"; }
  export -f recovery_hook
  export FM_PENDING_REPLY_SEND_HOOK='recovery_hook'
  export FM_PENDING_REPLY_GRACE_SECS=120

  export FM_PENDING_REPLY_NOW=40000
  corr=$(fm_pending_reply_create "$home" "$state" "hibit" "recovery also runs long")
  fm_pending_reply_mark_delivered "$state" "$corr"
  fm_pending_reply_mark_turn_completed "$state" "$corr" request
  export FM_PENDING_REPLY_NOW=40120
  fm_pending_reply_send_recovery "$state" "$corr" || fail "recovery send failed"
  [ "$(phase_of "$state" "$corr")" = recovery_sent ] || fail "phase should be recovery_sent"

  # The recovery turn also runs long: it completes 300s after the recovery
  # was sent.
  export FM_PENDING_REPLY_NOW=40420
  fm_pending_reply_mark_turn_completed "$state" "$corr" recovery

  # One second after the recovery turn completed: grace has not elapsed from
  # that completion. On the tip nothing gates this at all, so escalation
  # fires the instant completion is observed.
  export FM_PENDING_REPLY_NOW=40421
  if fm_pending_reply_maybe_escalate "$state" "$corr" 2>/dev/null; then
    fail "escalation must not fire before grace elapses from the recovery turn's completion"
  fi
  [ "$(phase_of "$state" "$corr")" = recovery_sent ] \
    || fail "phase must stay recovery_sent before escalation grace elapsed"
  if grep -qF 'pending-reply-missed' "$state/hibit.status" 2>/dev/null; then
    fail "escalation must not have published before grace elapsed"
  fi

  # 121s after the recovery turn completed: grace has now elapsed.
  export FM_PENDING_REPLY_NOW=40541
  fm_pending_reply_maybe_escalate "$state" "$corr" || fail "escalation should fire once grace elapses"
  [ "$(phase_of "$state" "$corr")" = escalated ] || fail "phase should be escalated"
  status_line=$(tail -1 "$state/hibit.status")
  case "$status_line" in
    "blocked [key=pending-reply-$corr]"*pending-reply-missed:*pending-reply-id=$corr*) : ;;
    *) fail "parent status should carry one blocked missed-report line"$'\n'"$status_line" ;;
  esac
  escalations=$(grep -Fc "blocked [key=pending-reply-$corr]" "$state/hibit.status")
  [ "$escalations" = 1 ] || fail "missed recovery should publish exactly one escalation, got $escalations"
  [ "$(bash -c '. "$1/bin/fm-classify-lib.sh"; status_line_cause "$2"' _ "$ROOT" "$status_line")" = external ] \
    || fail "missed escalation should carry cause=external: $status_line"
  # The recovery time is the request's creation (40000) plus the documented
  # 24-hour default hold bound: 126400 is 1970-01-02T11:06:40Z.
  case "$status_line" in
    *" until 1970-01-02T11:06Z") : ;;
    *) fail "missed escalation should state the request's recovery time: $status_line" ;;
  esac
  # No reply arrived and that time has passed, so the re-check wakes the home.
  recheck=$(FM_HOME="$home" "$ROOT/bin/fm-external-wait-recheck.sh")
  case "$recheck" in
    *"file=hibit.status dep=reply/$corr verdict=overdue new=1 "*) : ;;
    *) fail "an unanswered escalation past its recovery time should be overdue"$'\n'"$recheck" ;;
  esac
  python3 -I - "$ROOT/bin/fm-officer-friction.py" "$status_line" "$corr" <<'PY' \
    || fail "the friction officer should read the escalation as a self-clearing wait, and the same line with no dependency as friction"
import importlib.util, sys
spec = importlib.util.spec_from_file_location("fm_officer_friction", sys.argv[1])
friction = importlib.util.module_from_spec(spec)
spec.loader.exec_module(friction)
def label(line):
    state, key, at, text, cause, dep = friction.parse_status_line(line)
    return friction.status_label({"state": state, "key": key, "at": at, "text": text, "stated": cause, "dep": dep})
line, corr = sys.argv[2], sys.argv[3]
assert label(line) is None, label(line)
assert label(line.replace(" [dep=reply/%s]" % corr, "")) is not None
PY
  [ -n "$(fm_pending_reply_escalation_line "$state/hibit.status" "$(fm_pending_reply_path "$state" "$corr")" "$corr")" ] \
    || fail "the cause-tagged escalation must still be recognised"
  # An escalation written before the cause tag existed is still recognised and
  # is not re-posted as a new episode when the escalation retries.
  sed -i.bak 's/ \[cause=external\] \[dep=[^]]*\]//; s/ until [0-9TZ:-]*$//' "$state/hibit.status" && rm -f "$state/hibit.status.bak"
  grep -qF 'cause=' "$state/hibit.status" && fail "legacy fixture still carries a cause"
  [ -n "$(fm_pending_reply_escalation_line "$state/hibit.status" "$(fm_pending_reply_path "$state" "$corr")" "$corr")" ] \
    || fail "a legacy untagged escalation must still be recognised"
  fm_pending_reply_set "$(fm_pending_reply_path "$state" "$corr")" phase recovery_sent
  fm_pending_reply_maybe_escalate "$state" "$corr" || fail "retried escalation failed"
  [ "$(grep -Fc "blocked [key=pending-reply-$corr]" "$state/hibit.status")" = 1 ] \
    || fail "a legacy escalation was re-posted as a new episode"

  export FM_PENDING_REPLY_GRACE_SECS=0
  pass "missed-report escalation grace is measured from the recovery turn's completion"
}

test_escalation_reply_dependency_clears_once_the_reply_resolves() {
  local home state corr now recheck
  home=$(setup_parent escalation-reply-dependency)
  state="$home/state"
  # Invoked indirectly through FM_PENDING_REPLY_SEND_HOOK.
  # shellcheck disable=SC2329
  recovery_hook() { :; }
  export -f recovery_hook
  export FM_PENDING_REPLY_SEND_HOOK='recovery_hook'
  now=$(date +%s)
  export FM_PENDING_REPLY_NOW=$now
  corr=$(fm_pending_reply_create "$home" "$state" "hibit" "answer the open question")
  fm_pending_reply_mark_delivered "$state" "$corr"
  fm_pending_reply_mark_turn_completed "$state" "$corr" request
  fm_pending_reply_send_recovery "$state" "$corr" || fail "recovery send failed"
  fm_pending_reply_mark_turn_completed "$state" "$corr" recovery
  fm_pending_reply_maybe_escalate "$state" "$corr" || fail "escalation should fire"
  unset FM_PENDING_REPLY_NOW
  # The recovery time is a day away and the mate has not replied: still waiting.
  recheck=$(FM_HOME="$home" "$ROOT/bin/fm-external-wait-recheck.sh")
  case "$recheck" in
    *"file=hibit.status dep=reply/$corr verdict=waiting new=0 until="*) : ;;
    *) fail "an unanswered escalation inside its recovery time should be waiting"$'\n'"$recheck" ;;
  esac
  # Once the record is resolved the dependency answers and the wait is cleared.
  fm_pending_reply_set "$(fm_pending_reply_path "$state" "$corr")" phase resolved
  recheck=$(FM_HOME="$home" "$ROOT/bin/fm-external-wait-recheck.sh")
  case "$recheck" in
    *"file=hibit.status dep=reply/$corr verdict=cleared new=1 "*) : ;;
    *) fail "an escalation whose reply resolved should be cleared"$'\n'"$recheck" ;;
  esac
  pass "a missed-report escalation names its reply as a re-checked dependency"
}

test_recovery_attempt_is_never_reinjected() {
  local home state corr rec hook_log lines live_corr live_rec live_pid live_identity
  home=$(setup_parent recovery-at-most-once)
  state="$home/state"
  hook_log="$TMP_ROOT/recovery-at-most-once.log"
  : > "$hook_log"
  export FM_PENDING_REPLY_NOW=2500
  recovery_fail_hook() {
    printf 'attempted\n' >> "$hook_log"
    return 1
  }
  export -f recovery_fail_hook
  export FM_PENDING_REPLY_SEND_HOOK=recovery_fail_hook
  corr=$(fm_pending_reply_create "$home" "$state" hibit "at most once")
  fm_pending_reply_mark_delivered "$state" "$corr"
  fm_pending_reply_mark_turn_completed "$state" "$corr" request
  if fm_pending_reply_send_recovery "$state" "$corr"; then
    fail "failed recovery transport should report failure"
  fi
  [ "$(phase_of "$state" "$corr")" = recovery_failed ] \
    || fail "failed recovery attempt should preserve failed delivery"
  [ -z "$(fm_pending_reply_get "$(fm_pending_reply_path "$state" "$corr")" recovery_sent_epoch)" ] \
    || fail "failed recovery must not record a sent epoch"
  if fm_pending_reply_send_recovery "$state" "$corr" 2>/dev/null; then
    fail "committed recovery attempt must refuse reinjection"
  fi
  lines=$(wc -l < "$hook_log" | tr -d ' ')
  [ "$lines" = 1 ] || fail "recovery transport should be attempted once, got $lines"
  fm_pending_reply_maybe_escalate "$state" "$corr" \
    || fail "failed recovery delivery should escalate explicitly"
  grep -Fq "pending-reply-recovery-delivery-failed:" "$state/hibit.status" \
    || fail "failed recovery escalation should name delivery failure"
  live_corr=$(fm_pending_reply_create "$home" "$state" hibit "live recovery")
  fm_pending_reply_mark_delivered "$state" "$live_corr"
  fm_pending_reply_mark_turn_completed "$state" "$live_corr" request
  live_rec=$(fm_pending_reply_path "$state" "$live_corr")
  live_pid=${BASHPID:-$$}
  live_identity=$(fm_pending_reply_pid_identity "$live_pid") \
    || fail "live sender identity should be observable"
  fm_pending_reply_set "$live_rec" recovery_attempted_epoch 2500 || fail "live attempt precommit failed"
  fm_pending_reply_set "$live_rec" recovery_sender_pid "$live_pid" || fail "live sender pid commit failed"
  fm_pending_reply_set "$live_rec" recovery_sender_identity "$live_identity" \
    || fail "live sender identity commit failed"
  fm_pending_reply_set "$live_rec" phase recovery_sending || fail "live sending phase failed"
  fm_pending_reply_tick_one "$state" "$live_corr" unknown || fail "live recovery tick failed"
  [ "$(phase_of "$state" "$live_corr")" = recovery_sending ] \
    || fail "live recovery must remain in progress without elapsed-time inference"
  corr=$(fm_pending_reply_create "$home" "$state" hibit "crashed recovery")
  fm_pending_reply_mark_delivered "$state" "$corr"
  fm_pending_reply_mark_turn_completed "$state" "$corr" request
  rec=$(fm_pending_reply_path "$state" "$corr")
  fm_pending_reply_set "$rec" recovery_attempted_epoch 2500 || fail "attempt precommit failed"
  fm_pending_reply_set "$rec" phase recovery_sending || fail "sending phase precommit failed"
  fm_pending_reply_tick_one "$state" "$corr" unknown || fail "recovery reconciliation failed"
  [ "$(phase_of "$state" "$corr")" = escalated ] \
    || fail "interrupted recovery attempt should escalate unknown delivery"
  [ "$(fm_pending_reply_get "$rec" recovery_delivery_outcome)" = unknown ] \
    || fail "interrupted recovery should preserve unknown delivery outcome"
  [ -z "$(fm_pending_reply_get "$rec" recovery_sent_epoch)" ] \
    || fail "unknown recovery must not record a sent epoch"
  grep -Fq "pending-reply-recovery-delivery-unknown:" "$state/hibit.status" \
    || fail "unknown recovery escalation should name delivery uncertainty"
  lines=$(wc -l < "$hook_log" | tr -d ' ')
  [ "$lines" = 1 ] || fail "reconciliation must not call recovery transport, got $lines attempts"
  unset FM_PENDING_REPLY_SEND_HOOK
  pass "recovery attempts reconcile without reinjection"
}

test_recovery_reply_resolves_original() {
  local home state corr hook_log
  home=$(setup_parent recovery-resolve)
  state="$home/state"
  hook_log="$TMP_ROOT/recovery-resolve-hook.log"
  : > "$hook_log"
  # Invoked indirectly through FM_PENDING_REPLY_SEND_HOOK.
  # shellcheck disable=SC2329
  recovery_hook() { printf '%s\n' "$2" >> "$hook_log"; }
  export -f recovery_hook
  export FM_PENDING_REPLY_SEND_HOOK='recovery_hook'
  export FM_PENDING_REPLY_NOW=3000

  corr=$(fm_pending_reply_create "$home" "$state" "hibit" "phase 7 status")
  fm_pending_reply_mark_delivered "$state" "$corr"
  fm_pending_reply_mark_turn_completed "$state" "$corr" request
  fm_pending_reply_send_recovery "$state" "$corr" || fail "recovery send failed"
  printf 'done [corr=%s]: phase 7 is Done (reposted)\n' "$corr" > "$state/hibit.status"
  fm_pending_reply_try_resolve "$state" "$corr" || fail "recovery reply should resolve original"
  [ "$(phase_of "$state" "$corr")" = resolved ] || fail "expected resolved after recovery reply"
  pass "recovery reply resolves the original expectation"
}

test_second_missed_turn_escalates_once_and_stays_durable() {
  local home state corr hook_log rec status_line escalations
  home=$(setup_parent escalate-once)
  state="$home/state"
  hook_log="$TMP_ROOT/escalate-hook.log"
  : > "$hook_log"
  # Invoked indirectly through FM_PENDING_REPLY_SEND_HOOK.
  # shellcheck disable=SC2329
  recovery_hook() { printf '%s\n' ok >> "$hook_log"; }
  export -f recovery_hook
  export FM_PENDING_REPLY_SEND_HOOK='recovery_hook'
  export FM_PENDING_REPLY_NOW=4000
  # Do not export STATE into the test process: fm-send resolves
  # FM_STATE_OVERRIDE/STATE from the environment and a leak breaks later cases.

  corr=$(fm_pending_reply_create "$home" "$state" "hibit" "why is phase 7 stuck")
  fm_pending_reply_mark_delivered "$state" "$corr"
  fm_pending_reply_mark_turn_completed "$state" "$corr" request
  fm_pending_reply_send_recovery "$state" "$corr" || fail "recovery send failed"
  # Recovery turn also completes with no correlated report.
  fm_pending_reply_mark_turn_completed "$state" "$corr" recovery
  fm_pending_reply_maybe_escalate "$state" "$corr" || fail "escalation should fire"
  [ "$(phase_of "$state" "$corr")" = escalated ] || fail "phase should be escalated"
  status_line=$(tail -1 "$state/hibit.status")
  case "$status_line" in
    "blocked [key=pending-reply-$corr]"*pending-reply-missed:*pending-reply-id=$corr*) : ;;
    *) fail "parent status should carry one blocked missed-report line"$'\n'"$status_line" ;;
  esac
  [ ! -s "$state/.wake-queue" ] || fail "direct escalation must not enqueue a duplicate check wake"
  # Second escalate must be a no-op (phase no longer recovery_sent).
  if fm_pending_reply_maybe_escalate "$state" "$corr" 2>/dev/null; then
    # Function returns 1 when phase is not recovery_sent - good.
    :
  fi
  [ "$(phase_of "$state" "$corr")" = escalated ] || fail "phase must stay escalated"
  escalations=$(grep -Fc "blocked [key=pending-reply-$corr]" "$state/hibit.status")
  [ "$escalations" = 1 ] || fail "missed recovery should publish one escalation, got $escalations"
  # Durable record retained (never silently expired).
  rec=$(fm_pending_reply_path "$state" "$corr")
  [ -f "$rec" ] || fail "escalated record must remain on disk"
  [ "$(fm_pending_reply_get "$rec" parent_status)" = "$state/hibit.status" ] \
    || fail "parent destination must remain exact"
  # Unrelated status activity still does not resolve.
  printf 'working: unrelated churn\n' >> "$state/hibit.status"
  if fm_pending_reply_try_resolve "$state" "$corr"; then
    fail "unrelated status must not resolve an escalated miss"
  fi
  [ "$(phase_of "$state" "$corr")" = escalated ] || fail "must remain escalated after unrelated status"
  pass "second missed turn escalates once and remains durable"
}

# Wake-gate helpers reading the production seen-signature owner directly, so
# these assertions consume the exact gate the watcher's signal scan uses.
seen_gate() {  # <state> <file>: 0 when every byte is already announced
  FM_STATE_OVERRIDE="$1" bash -c '. "$1"; fm_wake_signal_seen_current "$2" "$3"' \
    _ "$ROOT/bin/fm-wake-lib.sh" "$1" "$2"
}
prime_seen() {  # <state> <file>
  FM_STATE_OVERRIDE="$1" bash -c '
    . "$1"; fm_wake_status_mark_current "$2" "$3"
  ' _ "$ROOT/bin/fm-wake-lib.sh" "$1" "$2"
}

test_escalation_wakes_and_its_close_stays_quiet() {
  local home state corr
  home=$(setup_parent escalation-wake-gate)
  state="$home/state"
  export FM_PENDING_REPLY_SEND_HOOK='true'
  export FM_PENDING_REPLY_NOW=4200
  corr=$(fm_pending_reply_create "$home" "$state" "hibit" "confirm the notarization")
  fm_pending_reply_mark_delivered "$state" "$corr"
  fm_pending_reply_mark_turn_completed "$state" "$corr" request
  fm_pending_reply_send_recovery "$state" "$corr" || fail "recovery send failed"
  fm_pending_reply_mark_turn_completed "$state" "$corr" recovery
  : > "$state/hibit.status"
  prime_seen "$state" "$state/hibit.status" || fail "could not prime the announced baseline"
  # A NEW blocker must wake: the escalation append leaves unannounced bytes.
  fm_pending_reply_maybe_escalate "$state" "$corr" || fail "escalation should fire"
  if seen_gate "$state" "$state/hibit.status"; then
    fail "a new pending-reply escalation was hidden from the watcher's signal gate"
  fi
  prime_seen "$state" "$state/hibit.status" || fail "could not mark the escalation announced"
  # A genuinely new correlated reply must wake too.
  printf 'done [corr=%s]: notarization confirmed\n' "$corr" >> "$state/hibit.status"
  if seen_gate "$state" "$state/hibit.status"; then
    fail "a new correlated reply was hidden from the watcher's signal gate"
  fi
  prime_seen "$state" "$state/hibit.status" || fail "could not mark the reply announced"
  # The home's own escalation CLOSE is bookkeeping and stays quiet.
  fm_pending_reply_try_resolve "$state" "$corr" || fail "correlated reply should resolve"
  grep -Fq "resolved [key=pending-reply-$corr]" "$state/hibit.status" \
    || fail "resolution did not close the escalation decision"
  seen_gate "$state" "$state/hibit.status" \
    || fail "the home's own escalation close re-woke its own watcher gate"
  pass "escalations and replies wake; the home's own escalation close stays quiet"
}

test_escalation_publication_failure_retries() {
  local home state corr rec target escalations
  home=$(setup_parent escalation-retry)
  state="$home/state"
  export FM_PENDING_REPLY_NOW=4500
  corr=$(fm_pending_reply_create "$home" "$state" "hibit" "retry escalation")
  fm_pending_reply_mark_delivered "$state" "$corr"
  fm_pending_reply_mark_turn_completed "$state" "$corr" request
  export FM_PENDING_REPLY_SEND_HOOK='true'
  fm_pending_reply_send_recovery "$state" "$corr" || fail "recovery send failed"
  fm_pending_reply_mark_turn_completed "$state" "$corr" recovery
  rec=$(fm_pending_reply_path "$state" "$corr")
  target="$state/escalation-target"
  mkdir -p "$target"
  fm_pending_reply_set "$rec" parent_status "$target" || fail "failed to set escalation target"
  if fm_pending_reply_maybe_escalate "$state" "$corr" 2>/dev/null; then
    fail "escalation should fail when its durable status cannot be written"
  fi
  [ "$(phase_of "$state" "$corr")" = recovery_sent ] \
    || fail "publication failure must leave escalation retryable"
  rmdir "$target"
  fm_pending_reply_maybe_escalate "$state" "$corr" || fail "escalation retry should succeed"
  [ "$(phase_of "$state" "$corr")" = escalated ] || fail "successful retry should commit escalation"
  escalations=$(grep -Fc "blocked [key=pending-reply-$corr]" "$target")
  [ "$escalations" = 1 ] || fail "successful retry should publish exactly once, got $escalations"
  pass "failed escalation publication remains retryable and publishes once"
}

test_legacy_escalation_closes_default_decision() {
  local home state corr rec open
  home=$(setup_parent legacy-close)
  state="$home/state"
  export FM_PENDING_REPLY_NOW=4725
  corr=$(fm_pending_reply_create "$home" "$state" "hibit" "legacy close")
  fm_pending_reply_mark_delivered "$state" "$corr"
  rec=$(fm_pending_reply_path "$state" "$corr")
  fm_pending_reply_set "$rec" phase escalated
  fm_pending_reply_set "$rec" escalated_epoch 4700
  printf 'blocked: pending-reply-missed: task=hibit pending-reply-id=%s request=legacy close\n' "$corr" \
    > "$state/hibit.status"
  printf 'done [corr=%s]: delayed legacy reply\n' "$corr" >> "$state/hibit.status"

  fm_pending_reply_try_resolve "$state" "$corr" || fail "legacy reply should resolve its record"
  [ "$(sed -E 's/ \[at=[0-9]+\]//' "$state/hibit.status" | grep -Fxc "resolved [key=default]: pending-reply-resolved: task=hibit pending-reply-id=$corr via=status")" -eq 1 ] \
    || fail "legacy escalation did not append one guarded default-key resolution"
  open=$(status_open_decisions "$state/hibit.status")
  [ -z "$open" ] || fail "resolved legacy escalation remained open: $open"
  [ -n "$(fm_pending_reply_get "$rec" escalation_closed_epoch)" ] \
    || fail "legacy escalation closure was not recorded"
  pass "legacy escalation closes under the shared default key"
}

test_legacy_escalation_does_not_close_taken_default_decision() {
  local home state corr rec open
  home=$(setup_parent legacy-escalation)
  state="$home/state"
  export FM_PENDING_REPLY_NOW=4750
  corr=$(fm_pending_reply_create "$home" "$state" "hibit" "legacy escalation")
  fm_pending_reply_mark_delivered "$state" "$corr"
  rec=$(fm_pending_reply_path "$state" "$corr")
  fm_pending_reply_set "$rec" phase escalated
  fm_pending_reply_set "$rec" escalated_epoch 4700
  printf 'blocked: pending-reply-missed: task=hibit pending-reply-id=%s request=legacy escalation\n' "$corr" \
    > "$state/hibit.status"
  printf 'blocked: unrelated operator decision\n' >> "$state/hibit.status"
  printf 'done [corr=%s]: delayed legacy reply\n' "$corr" >> "$state/hibit.status"

  fm_pending_reply_try_resolve "$state" "$corr" || fail "legacy reply should resolve its record"
  if grep -Fq 'resolved [key=default]' "$state/hibit.status"; then
    fail "legacy escalation emitted an unsafe default-key resolution"
  fi
  fm_pending_reply_tick "$state" || fail "legacy close retry failed"
  open=$(status_open_decisions "$state/hibit.status")
  assert_contains "$open" "unrelated operator decision" \
    "legacy escalation closure hid an unrelated default-key decision"
  pass "legacy escalation cannot close an unrelated default-key decision"
}

test_foreign_blocker_is_not_selected_as_escalation() {
  local home state corr rec open
  home=$(setup_parent foreign-blocker)
  state="$home/state"
  export FM_PENDING_REPLY_NOW=4775
  export FM_PENDING_REPLY_SEND_HOOK=true
  corr=$(fm_pending_reply_create "$home" "$state" "hibit" "foreign blocker")
  fm_pending_reply_mark_delivered "$state" "$corr"
  fm_pending_reply_mark_turn_completed "$state" "$corr" request
  fm_pending_reply_send_recovery "$state" "$corr" || fail "recovery send failed"
  fm_pending_reply_mark_turn_completed "$state" "$corr" recovery
  fm_pending_reply_maybe_escalate "$state" "$corr" || fail "genuine escalation failed"
  rec=$(fm_pending_reply_path "$state" "$corr")
  printf 'blocked [key=release]: foreign decision pending-reply-id=%s corr=%s\n' \
    "$corr" "$corr" >> "$state/hibit.status"

  fm_pending_reply_try_resolve "$state" "$corr" || fail "correlated foreign blocker should resolve the record"
  open=$(status_open_decisions "$state/hibit.status")
  assert_contains "$open" $'release\tblocked\tforeign decision' \
    "pending-reply closure cleared the foreign release decision"
  assert_not_contains "$open" "pending-reply-$corr" \
    "genuine keyed escalation remained open"
  assert_no_grep 'resolved [key=release]' "$state/hibit.status" \
    "foreign release decision was selected as the pending-reply escalation"
  [ -n "$(fm_pending_reply_get "$rec" escalation_closed_epoch)" ] \
    || fail "genuine keyed escalation closure was not recorded"
  pass "foreign correlated blocker cannot impersonate a pending-reply escalation"
}

test_concurrent_resolution_closes_escalation_once() {
  local home state corr rec
  home=$(setup_parent concurrent-resolution)
  state="$home/state"
  export FM_PENDING_REPLY_NOW=4800
  corr=$(fm_pending_reply_create "$home" "$state" "hibit" "concurrent resolution")
  fm_pending_reply_mark_delivered "$state" "$corr"
  rec=$(fm_pending_reply_path "$state" "$corr")
  fm_pending_reply_set "$rec" phase escalated
  fm_pending_reply_set "$rec" escalated_epoch 4750
  printf 'blocked [key=pending-reply-%s]: pending-reply-missed: task=hibit pending-reply-id=%s request=concurrent resolution\n' \
    "$corr" "$corr" > "$state/hibit.status"
  printf 'done [corr=%s]: concurrent delayed reply\n' "$corr" >> "$state/hibit.status"

  for _ in 1 2 3 4 5 6 7 8; do
    fm_pending_reply_try_resolve "$state" "$corr" &
  done
  wait

  [ "$(phase_of "$state" "$corr")" = resolved ] \
    || fail "concurrent resolvers left the expectation unresolved"
  [ "$(grep -Fc "pending-reply-resolved: task=hibit pending-reply-id=$corr" "$state/hibit.status")" -eq 1 ] \
    || fail "concurrent resolvers did not append exactly one decision close"
  [ -n "$(fm_pending_reply_get "$rec" escalation_closed_epoch)" ] \
    || fail "concurrent resolution did not record the closed escalation"
  pass "concurrent resolution closes one keyed escalation exactly once"
}

test_concurrent_escalation_yields_to_late_reply() {
  local home state corr rec
  home=$(setup_parent concurrent-escalation)
  state="$home/state"
  export FM_PENDING_REPLY_NOW=4900
  corr=$(fm_pending_reply_create "$home" "$state" "hibit" "concurrent escalation")
  fm_pending_reply_mark_delivered "$state" "$corr"
  rec=$(fm_pending_reply_path "$state" "$corr")
  fm_pending_reply_set "$rec" phase recovery_sent
  fm_pending_reply_set "$rec" recovery_turn_completed_epoch 4850
  printf 'done [corr=%s]: late concurrent reply\n' "$corr" > "$state/hibit.status"

  for _ in 1 2 3 4 5 6 7 8; do
    fm_pending_reply_maybe_escalate "$state" "$corr" &
    fm_pending_reply_try_resolve "$state" "$corr" &
  done
  wait

  [ "$(phase_of "$state" "$corr")" = resolved ] \
    || fail "concurrent escalation overwrote a resolved expectation"
  assert_no_grep "pending-reply-id=$corr" "$state/hibit.status" \
    "concurrent escalation published a false missed-reply blocker"
  [ -z "$(fm_pending_reply_get "$rec" escalated_epoch)" ] \
    || fail "concurrent escalation committed after the reply resolved"
  pass "concurrent escalation yields to a late correlated reply"
}

test_transport_success_is_not_reply_success() {
  local home state corr
  home=$(setup_parent transport-not-reply)
  state="$home/state"
  export FM_PENDING_REPLY_NOW=5000
  corr=$(fm_pending_reply_create "$home" "$state" "hibit" "ping")
  fm_pending_reply_mark_delivered "$state" "$corr" || fail "mark delivered failed"
  [ "$(phase_of "$state" "$corr")" = awaiting_report ] \
    || fail "delivery must leave phase awaiting_report, got $(phase_of "$state" "$corr")"
  if fm_pending_reply_try_resolve "$state" "$corr"; then
    fail "delivery alone must not resolve"
  fi
  pass "transport success cannot masquerade as reply success"
}

test_undelivered_records_are_scan_immutable() {
  (
    local home state sm_home corr rec before after
    home=$(setup_parent undelivered-scan)
    state="$home/state"
    sm_home="$home/sm"
    mkdir -p "$sm_home/state"
    # This fixture clock is intentionally scoped to the isolated subshell.
    # shellcheck disable=SC2030,SC2031
    export FM_PENDING_REPLY_NOW=5500
    corr=$(fm_pending_reply_create "$home" "$state" hibit "not delivered yet")
    rec=$(fm_pending_reply_path "$state" "$corr")
    printf 'done [corr=%s]: arrived too early\n' "$corr" > "$state/hibit.status"
    printf 'done [corr=%s]: wrong home too early\n' "$corr" > "$sm_home/state/hibit.status"
    fm_write_secondmate_meta "$state/hibit.meta" "$sm_home" "sess:fm-hibit"
    before=$(cat "$rec")
    if fm_pending_reply_try_resolve "$state" "$corr"; then
      fail "undelivered expectation must not resolve"
    fi
    fm_pending_reply_detect_wrong_home "$state" "$corr" "$sm_home" \
      || fail "undelivered wrong-home check should be inert"
    fm_pending_reply_tick_one "$state" "$corr" busy "$sm_home" \
      || fail "undelivered direct tick should be inert"
    fm_backend_busy_state() { fail "undelivered watcher tick must not probe the backend"; }
    fm_backend_capture() { fail "undelivered watcher tick must not capture the backend"; }
    fm_pending_reply_tick "$state" || fail "undelivered watcher tick should succeed"
    after=$(cat "$rec")
    [ "$after" = "$before" ] || fail "scan paths must not mutate an undelivered record"
    fm_pending_reply_mark_delivered "$state" "$corr" || fail "delivery marker should succeed"
    fm_pending_reply_tick_one "$state" "$corr" unknown "$sm_home" \
      || fail "delivered direct tick should succeed"
    [ "$(phase_of "$state" "$corr")" = resolved ] \
      || fail "correlated parent status should resolve after delivery"
  ) || fail "undelivered scan immutability regression failed"
  pass "undelivered records remain immutable across scan paths"
}

test_delivery_confirmation_fallback_reconciles() {
  (
    local home state corr rec marker rc prepared_corr prepared_rec prepared_marker escalations
    local reported_corr reported_rec reported_marker
    home=$(setup_parent delivery-confirmation)
    state="$home/state"
    # This fixture clock is intentionally scoped to the isolated subshell.
    # shellcheck disable=SC2030,SC2031
    export FM_PENDING_REPLY_NOW=5750
    corr=$(fm_pending_reply_create "$home" "$state" hibit "confirmed delivery")
    rec=$(fm_pending_reply_path "$state" "$corr")
    fm_pending_reply_mark_delivered() { return 1; }
    if fm_pending_reply_confirm_delivery "$state" "$corr"; then
      fail "primary delivery commit failure should be reported"
    else
      rc=$?
    fi
    [ "$rc" = 2 ] || fail "durable fallback should return status 2, got $rc"
    marker=$(fm_pending_reply_delivery_confirmation_path "$state" "$corr")
    [ -f "$marker" ] || fail "delivery confirmation fallback marker should persist"
    [ -z "$(fm_pending_reply_get "$rec" delivered_epoch)" ] \
      || fail "failed primary commit should leave delivered_epoch empty"
    . "$ROOT/bin/fm-pending-reply-lib.sh"
    fm_pending_reply_tick_one "$state" "$corr" unknown \
      || fail "watcher should reconcile the delivery marker"
    [ "$(fm_pending_reply_get "$rec" delivered_epoch)" = 5750 ] \
      || fail "watcher should restore the confirmed delivery epoch"
    [ ! -e "$marker" ] || fail "reconciled delivery marker should be removed"
    prepared_corr=$(fm_pending_reply_create "$home" "$state" hibit "prepared delivery")
    prepared_rec=$(fm_pending_reply_path "$state" "$prepared_corr")
    fm_pending_reply_prepare_delivery "$state" "$prepared_corr" \
      || fail "delivery preparation should persist before transport"
    fm_pending_reply_set "$prepared_rec" grace_secs 10 \
      || fail "delivery-unknown grace fixture should persist"
    prepared_marker=$(fm_pending_reply_delivery_confirmation_path "$state" "$prepared_corr")
    [ -f "$prepared_marker" ] || fail "prepared delivery marker should persist"
    fm_pending_reply_tick_one "$state" "$prepared_corr" unknown \
      || fail "watcher should preserve interrupted delivery state"
    [ "$(phase_of "$state" "$prepared_corr")" = awaiting_report ] \
      || fail "attempted delivery should remain pending during bounded grace"
    [ -z "$(fm_pending_reply_get "$prepared_rec" delivered_epoch)" ] \
      || fail "attempted delivery must never be promoted without confirmation"
    [ -e "$prepared_marker" ] || fail "unknown delivery marker should remain durable"
    export FM_PENDING_REPLY_NOW=5760
    fm_pending_reply_write_delivery_confirmation \
      "$state" "$prepared_corr" attempted 5750 \
      || fail "orphaned attempt fixture should persist"
    fm_pending_reply_tick_one "$state" "$prepared_corr" unknown \
      || fail "orphaned delivery attempt should escalate"
    [ "$(phase_of "$state" "$prepared_corr")" = escalated ] \
      || fail "orphaned delivery attempt should become one durable escalation"
    [ -z "$(fm_pending_reply_get "$prepared_rec" delivered_epoch)" ] \
      || fail "delivery-unknown escalation must not manufacture delivery"
    grep -Fq "pending-reply-delivery-unknown:" "$state/hibit.status" \
      || fail "delivery uncertainty should use its distinct escalation"
    fm_pending_reply_tick_one "$state" "$prepared_corr" unknown \
      || fail "repeated delivery-unknown tick should be inert"
    escalations=$(grep -Fc "blocked [key=pending-reply-$prepared_corr]" "$state/hibit.status")
    [ "$escalations" = 1 ] \
      || fail "delivery-unknown escalation should publish once, got $escalations"
    printf 'done [corr=%s]: late report proves delivery\n' "$prepared_corr" >> "$state/hibit.status"
    fm_pending_reply_tick "$state" || fail "watcher should accept a late delivery report"
    [ "$(phase_of "$state" "$prepared_corr")" = resolved ] \
      || fail "late report should resolve escalated delivery-unknown"
    [ "$(fm_pending_reply_get "$prepared_rec" delivered_epoch)" = 5760 ] \
      || fail "late report should provide delivery evidence"
    escalations=$(grep -Fc "blocked [key=pending-reply-$prepared_corr]" "$state/hibit.status")
    [ "$escalations" = 1 ] || fail "late report must not re-escalate delivery-unknown"
    fm_pending_reply_tick "$state" || fail "resolved late report should remain idempotent"
    [ "$(phase_of "$state" "$prepared_corr")" = resolved ] \
      || fail "late report resolution should remain durable"
    export FM_PENDING_REPLY_NOW=5800
    reported_corr=$(fm_pending_reply_create "$home" "$state" hibit "reported delivery")
    reported_rec=$(fm_pending_reply_path "$state" "$reported_corr")
    fm_pending_reply_prepare_delivery "$state" "$reported_corr" \
      || fail "reported delivery attempt should persist"
    reported_marker=$(fm_pending_reply_delivery_confirmation_path "$state" "$reported_corr")
    printf 'done [corr=%s]: report proves delivery\n' "$reported_corr" >> "$state/hibit.status"
    fm_pending_reply_try_resolve "$state" "$reported_corr" \
      || fail "attempted delivery with a report should resolve directly"
    [ "$(phase_of "$state" "$reported_corr")" = resolved ] \
      || fail "correlated report should resolve attempted delivery"
    [ "$(fm_pending_reply_get "$reported_rec" delivered_epoch)" = 5800 ] \
      || fail "correlated report should provide delivery evidence"
    [ ! -e "$reported_marker" ] || fail "resolved delivery marker should be removed"
    fm_pending_reply_tick_one "$state" "$reported_corr" unknown \
      || fail "resolved attempted delivery should remain inert in watcher"
    if grep -Fq "pending-reply-id=$reported_corr" "$state/hibit.status"; then
      fail "reported attempted delivery must not escalate as delivery-unknown"
    fi
  ) || fail "delivery confirmation fallback regression failed"
  pass "delivery confirmation fallback reconciles durably"
}

test_delivery_confirmation_serializes_with_reconciliation() {
  (
    local home state corr rec calls entered release confirm_pid reconcile_pid count i
    home=$(setup_parent delivery-confirm-reconcile-race)
    state="$home/state"
    # This fixture clock is intentionally scoped to the isolated subshell.
    # shellcheck disable=SC2030,SC2031
    export FM_PENDING_REPLY_NOW=5900
    corr=$(fm_pending_reply_create "$home" "$state" hibit "serialized delivery")
    rec=$(fm_pending_reply_path "$state" "$corr")
    calls="$home/mark-delivered.calls"
    entered="$home/mark-delivered.entered"
    release="$home/mark-delivered.release"
    fm_pending_reply_mark_delivered() {
      local pending_state=$1 pending_corr=$2 pending_epoch=$3 pending_rec phase
      printf '%s\n' "${BASHPID:-$$}" >> "$calls"
      : > "$entered"
      while [ ! -e "$release" ]; do /bin/sleep 0.01; done
      pending_rec=$(fm_pending_reply_path "$pending_state" "$pending_corr")
      fm_pending_reply_set "$pending_rec" delivered_epoch "$pending_epoch" || return 1
      phase=$(fm_pending_reply_get "$pending_rec" phase)
      [ "$phase" != delivery_unknown ] \
        || fm_pending_reply_set "$pending_rec" phase awaiting_report
    }
    fm_pending_reply_confirm_delivery "$state" "$corr" &
    # The background PID is consumed within this isolated test subshell.
    # shellcheck disable=SC2031
    confirm_pid=$!
    for i in $(seq 1 100); do
      [ -e "$entered" ] && break
      /bin/sleep 0.01
    done
    [ -e "$entered" ] || fail "delivery confirmation did not reach its commit boundary"
    fm_pending_reply_reconcile_delivery "$state" "$corr" &
    # The background PID is consumed within this isolated test subshell.
    # shellcheck disable=SC2031
    reconcile_pid=$!
    /bin/sleep 0.1
    : > "$release"
    wait "$confirm_pid" || fail "delivery confirmation should commit"
    wait "$reconcile_pid" || fail "reconciliation should observe committed delivery"
    count=$(wc -l < "$calls" | tr -d ' ')
    [ "$count" = 1 ] \
      || fail "confirmation and reconciliation raced through $count delivery commits"
    [ "$(fm_pending_reply_get "$rec" delivered_epoch)" = 5900 ] \
      || fail "serialized confirmation should retain delivered_epoch"
    [ "$(phase_of "$state" "$corr")" = awaiting_report ] \
      || fail "serialized confirmation should retain awaiting_report phase"
    [ ! -e "$(fm_pending_reply_delivery_confirmation_path "$state" "$corr")" ] \
      || fail "serialized delivery marker should be removed"
  ) || fail "delivery confirmation serialization regression failed"
  pass "delivery confirmation serializes with reconciliation"
}

test_unrelated_and_stale_corr_cannot_resolve() {
  local home state corr other
  home=$(setup_parent stale-corr)
  state="$home/state"
  # Reset the fixture clock after isolated subshell tests.
  # shellcheck disable=SC2031
  export FM_PENDING_REPLY_NOW=6000
  corr=$(fm_pending_reply_create "$home" "$state" "hibit" "need answer")
  fm_pending_reply_mark_delivered "$state" "$corr"
  other=$(fm_pending_reply_new_id)
  printf 'done [corr=%s]: wrong token\n' "$other" > "$state/hibit.status"
  if fm_pending_reply_try_resolve "$state" "$corr"; then
    fail "stale/wrong corr must not resolve"
  fi
  printf 'working: still thinking\n' >> "$state/hibit.status"
  if fm_pending_reply_try_resolve "$state" "$corr"; then
    fail "unrelated working line must not resolve"
  fi
  printf 'done: finished without corr\n' >> "$state/hibit.status"
  if fm_pending_reply_try_resolve "$state" "$corr"; then
    fail "status without corr must not resolve"
  fi
  [ "$(phase_of "$state" "$corr")" = awaiting_report ] || fail "phase must stay awaiting_report"
  pass "unrelated events and stale correlation ids cannot resolve"
}

test_another_mates_echo_cannot_resolve() {
  local home state corr_a corr_b
  home=$(setup_parent two-mates)
  state="$home/state"
  # shellcheck disable=SC2031
  export FM_PENDING_REPLY_NOW=6100
  corr_a=$(fm_pending_reply_create "$home" "$state" "alpha" "need alpha's answer")
  corr_b=$(fm_pending_reply_create "$home" "$state" "beta" "need beta's answer")
  fm_pending_reply_mark_delivered "$state" "$corr_a"
  fm_pending_reply_mark_delivered "$state" "$corr_b"
  # Beta's reply echoes alpha's token; remote reply ingest hands every corr= in
  # beta's payload over together with beta's own status log.
  printf 'done [corr=%s]: answered, and alpha still owes corr=%s\n' "$corr_b" "$corr_a" \
    > "$state/beta.status"
  if fm_pending_reply_try_resolve "$state" "$corr_a" "$state/beta.status"; then
    fail "another mate's line echoing the token must not resolve the request"
  fi
  [ "$(phase_of "$state" "$corr_a")" = awaiting_report ] || fail "alpha's request must stay open"
  fm_pending_reply_try_resolve "$state" "$corr_b" "$state/beta.status" \
    || fail "beta's own correlated line should resolve beta's request"
  printf 'done corr=%sff: a longer token is a different token\n' "$corr_a" > "$state/alpha.status"
  printf 'done xcorr=%s: so is a prefixed one\n' "$corr_a" >> "$state/alpha.status"
  if fm_pending_reply_try_resolve "$state" "$corr_a"; then
    fail "a token embedded in a longer word must not resolve"
  fi
  printf 'done [corr=%s]: alpha answered\n' "$corr_a" >> "$state/alpha.status"
  fm_pending_reply_try_resolve "$state" "$corr_a" "$state/alpha.status" \
    || fail "alpha's own correlated line should resolve alpha's request"
  pass "another mate's echoed token cannot resolve a request"
}

test_restart_preserves_expectation_and_parent_destination() {
  local home state corr rec parent_status parent_home
  home=$(setup_parent restart)
  state="$home/state"
  export FM_PENDING_REPLY_NOW=7000
  corr=$(fm_pending_reply_create "$home" "$state" "hibit" "survive restart")
  fm_pending_reply_mark_delivered "$state" "$corr"
  rec=$(fm_pending_reply_path "$state" "$corr")
  parent_status=$(fm_pending_reply_get "$rec" parent_status)
  parent_home=$(fm_pending_reply_get "$rec" parent_home)
  # Simulate process restart: re-source library and re-read the same record.
  # shellcheck source=bin/fm-pending-reply-lib.sh
  . "$ROOT/bin/fm-pending-reply-lib.sh"
  [ -f "$rec" ] || fail "record must survive restart"
  [ "$(fm_pending_reply_get "$rec" parent_status)" = "$parent_status" ] \
    || fail "parent_status must be stable across restart"
  [ "$(fm_pending_reply_get "$rec" parent_home)" = "$parent_home" ] \
    || fail "parent_home must be stable across restart"
  [ "$(phase_of "$state" "$corr")" = awaiting_report ] || fail "phase preserved"
  # Compaction-safe: destination is absolute path fields, not chat memory.
  case "$parent_status" in
    /*.status) : ;;
    *) fail "parent_status should be an absolute status path, got $parent_status" ;;
  esac
  pass "restart preserves expectation and exact parent destination"
}

test_wrong_home_detected_not_acknowledged() {
  local home state sm_home corr rec hits
  home=$(setup_parent wrong-home)
  state="$home/state"
  sm_home="$TMP_ROOT/sm-home-$RANDOM"
  mkdir -p "$sm_home/state"
  export FM_PENDING_REPLY_NOW=8000
  corr=$(fm_pending_reply_create "$home" "$state" "hibit" "report to parent")
  fm_pending_reply_mark_delivered "$state" "$corr"
  # Historical incident shape: report written under the secondmate home.
  printf 'done [corr=%s]: stranded in self-home\n' "$corr" > "$sm_home/state/hibit.status"
  fm_pending_reply_detect_wrong_home "$state" "$corr" "$sm_home" \
    || fail "wrong-home detect should succeed"
  rec=$(fm_pending_reply_path "$state" "$corr")
  hits=$(fm_pending_reply_get "$rec" wrong_home_hits)
  [ "$hits" = 1 ] || fail "first wrong-home sighting should count once, got $hits"
  fm_pending_reply_detect_wrong_home "$state" "$corr" "$sm_home" \
    || fail "repeated wrong-home detect should succeed"
  hits=$(fm_pending_reply_get "$rec" wrong_home_hits)
  [ "$hits" = 1 ] || fail "unchanged wrong-home history should remain one hit, got $hits"
  printf 'done [corr=%s]: second stranded report\n' "$corr" >> "$sm_home/state/hibit.status"
  fm_pending_reply_detect_wrong_home "$state" "$corr" "$sm_home" \
    || fail "new wrong-home sighting detect should succeed"
  hits=$(fm_pending_reply_get "$rec" wrong_home_hits)
  [ "$hits" = 2 ] || fail "distinct wrong-home reports should each count once, got $hits"
  fm_pending_reply_detect_wrong_home "$state" "$corr" "$sm_home" \
    || fail "repeated distinct wrong-home detect should succeed"
  hits=$(fm_pending_reply_get "$rec" wrong_home_hits)
  [ "$hits" = 2 ] || fail "repeated polling should preserve two distinct hits, got $hits"
  [ "$(phase_of "$state" "$corr")" = awaiting_report ] \
    || fail "wrong-home must not silently acknowledge (phase=$(phase_of "$state" "$corr"))"
  if fm_pending_reply_try_resolve "$state" "$corr"; then
    fail "wrong-home status must not resolve via parent path"
  fi
  pass "wrong-home reports are detected but do not silently acknowledge"
}

# Bytes the wrong-home scan read from <file> on its <n>th call since the probe
# was cleared (1-based), taken from the scan's test-only read probe.
probe_bytes() {  # <probe-log> <file> <n>
  awk -F'\t' -v f="$2" -v n="$3" '$1 == f { if (++seen == n) { print $2; exit } }' "$1"
}

new_wrong_home_fixture() {  # <name> -> prints "<state> <sm_home> <corr>"
  local home state sm_home corr
  home=$(setup_parent "$1")
  state="$home/state"
  sm_home="$TMP_ROOT/sm-$1-$RANDOM"
  mkdir -p "$sm_home/state"
  export FM_PENDING_REPLY_NOW=8000
  corr=$(fm_pending_reply_create "$home" "$state" "hibit" "report to parent")
  fm_pending_reply_mark_delivered "$state" "$corr"
  printf '%s %s %s\n' "$state" "$sm_home" "$corr"
}

test_wrong_home_scan_reads_only_new_bytes() {
  local state sm_home corr rec log probe first second appended size lines display tail_line
  read -r state sm_home corr <<EOF
$(new_wrong_home_fixture offset-big)
EOF
  rec=$(fm_pending_reply_path "$state" "$corr")
  log="$sm_home/state/child.status"
  probe="$TMP_ROOT/probe-big-$RANDOM"
  # About 1 MB of routine status lines, none naming the request.
  awk 'BEGIN { for (i = 1; i <= 11000; i++) printf "working [at=%d]: routine progress line number %d padded out to a realistic width ......\n", 1788000000 + i, i }' > "$log"
  size=$(wc -c < "$log" | tr -d ' ')
  lines=$(wc -l < "$log" | tr -d ' ')
  [ "$size" -ge 900000 ] || fail "fixture log should be about 1 MB, got $size bytes"
  : > "$probe"
  FM_PENDING_REPLY_SCAN_PROBE="$probe" fm_pending_reply_detect_wrong_home "$state" "$corr" "$sm_home" \
    || fail "first scan should succeed"
  first=$(probe_bytes "$probe" "$log" 1)
  [ "$first" = "$size" ] || fail "first scan should read the whole $size byte log once, read ${first:-nothing}"
  [ "$(fm_pending_reply_get "$rec" wrong_home_hits)" = 0 ] || fail "no sighting expected yet"
  appended=$(printf 'done [corr=%s]: stranded after a long log\n' "$corr")
  printf '%s\n' "$appended" >> "$log"
  : > "$probe"
  FM_PENDING_REPLY_SCAN_PROBE="$probe" fm_pending_reply_detect_wrong_home "$state" "$corr" "$sm_home" \
    || fail "second scan should succeed"
  second=$(probe_bytes "$probe" "$log" 1)
  [ "$second" = "$((${#appended} + 1))" ] \
    || fail "an append of $((${#appended} + 1)) bytes must cost only those bytes, read ${second:-nothing} of $size"
  [ "$(fm_pending_reply_get "$rec" wrong_home_hits)" = 1 ] || fail "the appended report should count once"
  display=$(fm_pending_reply_sighting_display "$(fm_pending_reply_get "$rec" wrong_home_first_sighting)") \
    || fail "the sighting should decode"
  [ "${display##*:}" = "$((lines + 1))" ] \
    || fail "the sighting line number must count from the file start ($((lines + 1))), got ${display##*:}"
  tail_line='working [at=1788999999]: routine tail without the token'
  printf '%s\n' "$tail_line" >> "$log"
  : > "$probe"
  FM_PENDING_REPLY_SCAN_PROBE="$probe" fm_pending_reply_detect_wrong_home "$state" "$corr" "$sm_home" \
    || fail "third scan should succeed"
  [ "$(probe_bytes "$probe" "$log" 1)" = "$((${#tail_line} + 1))" ] \
    || fail "a routine append should read only its own bytes"
  [ "$(fm_pending_reply_get "$rec" wrong_home_hits)" = 1 ] || fail "a routine append must not add a hit"
  pass "wrong-home scan of a 1 MB child log reads only the appended bytes"
}

test_wrong_home_scan_handles_rotation_and_truncation() {
  local state sm_home corr rec log probe new_size
  read -r state sm_home corr <<EOF
$(new_wrong_home_fixture offset-rotate)
EOF
  rec=$(fm_pending_reply_path "$state" "$corr")
  log="$sm_home/state/child.status"
  probe="$TMP_ROOT/probe-rot-$RANDOM"
  : > "$probe"
  printf 'working: one\nworking: two\ndone [corr=%s]: first stranded report\n' "$corr" > "$log"
  FM_PENDING_REPLY_SCAN_PROBE="$probe" fm_pending_reply_detect_wrong_home "$state" "$corr" "$sm_home" || fail "scan 1"
  [ "$(fm_pending_reply_get "$rec" wrong_home_hits)" = 1 ] || fail "first report should count"
  # Rotation: a different file takes the name (new inode) and is larger than the offset.
  printf 'working: a\nworking: b\nworking: c\nworking: d\nworking: e\nworking: f\ndone [corr=%s]: after rotation\n' "$corr" > "$log.new"
  mv -f "$log.new" "$log"
  new_size=$(wc -c < "$log" | tr -d ' ')
  : > "$probe"
  FM_PENDING_REPLY_SCAN_PROBE="$probe" fm_pending_reply_detect_wrong_home "$state" "$corr" "$sm_home" || fail "scan 2"
  [ "$(probe_bytes "$probe" "$log" 1)" = "$new_size" ] \
    || fail "a replaced log must be read from its start, read $(probe_bytes "$probe" "$log" 1) of $new_size"
  [ "$(fm_pending_reply_get "$rec" wrong_home_hits)" = 2 ] || fail "report in the rotated log should count"
  # Truncation in place (same inode): shorter than the remembered offset.
  printf 'x\ndone [corr=%s]: after truncation\n' "$corr" > "$log"
  new_size=$(wc -c < "$log" | tr -d ' ')
  : > "$probe"
  FM_PENDING_REPLY_SCAN_PROBE="$probe" fm_pending_reply_detect_wrong_home "$state" "$corr" "$sm_home" || fail "scan 3"
  [ "$(probe_bytes "$probe" "$log" 1)" = "$new_size" ] || fail "a truncated log must be read from its start"
  [ "$(fm_pending_reply_get "$rec" wrong_home_hits)" = 3 ] || fail "report after truncation should count"
  pass "wrong-home scan restarts a rotated or truncated child log from its start"
}

test_wrong_home_scan_holds_a_partial_last_line() {
  local state sm_home corr rec log probe
  read -r state sm_home corr <<EOF
$(new_wrong_home_fixture offset-partial)
EOF
  rec=$(fm_pending_reply_path "$state" "$corr")
  log="$sm_home/state/child.status"
  probe="$TMP_ROOT/probe-partial-$RANDOM"
  : > "$probe"
  printf 'working: whole line\n' > "$log"
  printf 'done [corr=%s]: half writ' "$corr" >> "$log"
  FM_PENDING_REPLY_SCAN_PROBE="$probe" fm_pending_reply_detect_wrong_home "$state" "$corr" "$sm_home" || fail "scan 1"
  [ "$(fm_pending_reply_get "$rec" wrong_home_hits)" = 0 ] \
    || fail "a line without its newline is still being written and must not count yet"
  printf 'ten\n' >> "$log"
  FM_PENDING_REPLY_SCAN_PROBE="$probe" fm_pending_reply_detect_wrong_home "$state" "$corr" "$sm_home" || fail "scan 2"
  [ "$(fm_pending_reply_get "$rec" wrong_home_hits)" = 1 ] || fail "the completed line should count exactly once"
  printf 'working: next\n' >> "$log"
  FM_PENDING_REPLY_SCAN_PROBE="$probe" fm_pending_reply_detect_wrong_home "$state" "$corr" "$sm_home" || fail "scan 3"
  [ "$(fm_pending_reply_get "$rec" wrong_home_hits)" = 1 ] || fail "the completed line must not count twice"
  [ "$(probe_bytes "$probe" "$log" 3)" = "$(printf 'working: next\n' | wc -c | tr -d ' ')" ] \
    || fail "after completion the third scan should read only the new line"
  pass "wrong-home scan holds a partial last line until it completes"
}

test_wrong_home_scan_beats_between_logs() {
  local state sm_home corr beats i
  read -r state sm_home corr <<EOF
$(new_wrong_home_fixture offset-beat)
EOF
  beats="$TMP_ROOT/beats-$RANDOM"
  : > "$beats"
  for i in a b c; do printf 'working: %s\n' "$i" > "$sm_home/state/$i.status"; done
  (
    # shellcheck disable=SC2329 # Called by the scan through the watcher's beat hook.
    fm_watcher_beat() { echo beat >> "$beats"; }
    fm_pending_reply_detect_wrong_home "$state" "$corr" "$sm_home"
  ) || fail "scan should succeed"
  [ "$(wc -l < "$beats" | tr -d ' ')" -ge 3 ] \
    || fail "the watcher must beat at least once per child log, beat $(wc -l < "$beats" | tr -d ' ') times for 3 logs"
  pass "wrong-home scan beats between child logs"
}

test_wrong_home_scan_cursor_removed_on_resolve() {
  local state sm_home corr cursors
  read -r state sm_home corr <<EOF
$(new_wrong_home_fixture offset-resolve)
EOF
  printf 'working: routine\n' > "$sm_home/state/child.status"
  fm_pending_reply_detect_wrong_home "$state" "$corr" "$sm_home" || fail "scan should succeed"
  cursors=$(find "$state" -maxdepth 1 -name ".pending-reply-wrong-home-$corr*" | wc -l | tr -d ' ')
  [ "$cursors" = 1 ] || fail "the scan should leave one cursor for the open request, found $cursors"
  printf 'done [corr=%s]: reported home\n' "$corr" > "$state/hibit.status"
  fm_pending_reply_try_resolve "$state" "$corr" || fail "correlated status should resolve"
  cursors=$(find "$state" -maxdepth 1 -name ".pending-reply-wrong-home-$corr*" | wc -l | tr -d ' ')
  [ "$cursors" = 0 ] || fail "a resolved request must not keep its wrong-home cursor, found $cursors"
  pass "wrong-home scan cursor is removed when the request resolves"
}

test_unmarked_captain_input_creates_no_expectation() {
  local dir fb log home rc pending_count
  dir="$TMP_ROOT/unmarked"; mkdir -p "$dir"
  fb=$(make_stubs "$dir"); log="$dir/send.log"
  home=$(setup_parent unmarked)
  # Crewmate target stays unmarked and creates no pending-reply record.
  fm_write_meta "$home/state/build.meta" \
    "window=sess:fm-build" "worktree=$home/wt" "project=$home/p" \
    "harness=echo" "kind=ship" "mode=no-mistakes" "yolo=off"
  run_send "$fb" "$home" "$log" "build" "captain says hello"; rc=$?
  expect_code 0 "$rc" "unmarked crewmate send should succeed"
  [ "$(latest_record_body "$home" build)" = "captain says hello" ] \
    || fail "crewmate steer should be recorded unmarked"$'\n'"$(latest_record_body "$home" build | od -An -c)"
  pending_count=$(find "$home/state/pending-replies" -type f 2>/dev/null | wc -l | tr -d ' ')
  [ "$pending_count" = 0 ] || fail "unmarked input must create no pending-reply records (got $pending_count)"
  pass "direct unmarked captain input creates no expectation"
}

test_fm_send_marked_secondmate_creates_pending_and_embeds_corr() {
  local dir fb log home rc got corr rec
  dir="$TMP_ROOT/send-pending"; mkdir -p "$dir"
  fb=$(make_stubs "$dir"); log="$dir/send.log"
  home=$(setup_parent send-pending)
  fm_write_secondmate_meta "$home/state/hibit.meta" "$home/sm" "sess:fm-hibit"
  run_send "$fb" "$home" "$log" "hibit" "audit the build"; rc=$?
  expect_code 0 "$rc" "secondmate send should succeed"
  got=$(latest_record_body "$home" hibit)
  case "$got" in
    "$FM_FROMFIRST_MARK"corr=*) : ;;
    *) fail "secondmate steer record must embed marker+corr"$'\n'"$(printf '%s' "$got" | od -An -c)" ;;
  esac
  corr=$(fm_pending_reply_extract_corr "$got")
  [ "${#corr}" -eq 16 ] || fail "corr id should be 16 hex chars, got '$corr'"
  rec=$(fm_pending_reply_path "$home/state" "$corr")
  [ -f "$rec" ] || fail "pending-reply record must exist after marked send"
  [ "$(fm_pending_reply_get "$rec" phase)" = awaiting_report ] \
    || fail "phase should be awaiting_report after delivery"
  [ -n "$(fm_pending_reply_get "$rec" delivered_epoch)" ] \
    || fail "delivered_epoch must be set after successful send"
  [ "$(fm_pending_reply_get "$rec" task_id)" = hibit ] \
    || fail "task_id must match secondmate id"
  pass "fm-send marked secondmate path creates pending and embeds corr"
}

test_document_pointer_resolves() {
  local home state corr
  home=$(setup_parent doc-pointer)
  state="$home/state"
  export FM_PENDING_REPLY_NOW=9000
  corr=$(fm_pending_reply_create "$home" "$state" "hibit" "deep audit")
  fm_pending_reply_mark_delivered "$state" "$corr"
  printf 'done [corr=%s]: see data/hibit/report.md\n' "$corr" > "$state/hibit.status"
  fm_pending_reply_try_resolve "$state" "$corr" || fail "document pointer status should resolve"
  [ "$(fm_pending_reply_get "$(fm_pending_reply_path "$state" "$corr")" resolved_via)" = document ] \
    || fail "resolved_via should be document"
  pass "status-pointed document resolves the expectation"
}

test_helper_report_resolves() {
  local home state corr sm_home
  home=$(setup_parent helper)
  state="$home/state"
  sm_home=$(bind_local_mate "$home" hibit)
  export FM_PENDING_REPLY_NOW=9100
  corr=$(fm_pending_reply_create "$home" "$state" "hibit" "quick answer")
  fm_pending_reply_mark_delivered "$state" "$corr"
  FM_HOME="$sm_home" "$REPORT" "done" "$corr" "all good" \
    || fail "helper report failed"
  [ -f "$state/hibit.status" ] || fail "helper must write the parent channel"
  if grep -Fq "corr=$corr" "$sm_home/state/hibit.status" 2>/dev/null; then
    fail "helper must not write the mate home's own status file"
  fi
  fm_pending_reply_try_resolve "$state" "$corr" || fail "helper report should resolve"
  [ "$(fm_pending_reply_get "$(fm_pending_reply_path "$state" "$corr")" resolved_via)" = helper ] \
    || fail "resolved_via should be helper"
  pass "optional helper report resolves without being required for correctness"
}

test_busy_idle_observation_via_backend_abstraction() {
  local home state corr
  home=$(setup_parent busy-idle)
  state="$home/state"
  export FM_PENDING_REPLY_NOW=9200
  corr=$(fm_pending_reply_create "$home" "$state" "hibit" "backend turn")
  fm_pending_reply_mark_delivered "$state" "$corr"
  # Simulates Pi/Claude secondmate busy_state from fm_backend_busy_state without
  # reading conversation text (herdr native idle/busy or tmux unknown fallback).
  fm_pending_reply_observe_busy "$state" "$corr" unknown
  [ -z "$(fm_pending_reply_get "$(fm_pending_reply_path "$state" "$corr")" request_turn_completed_epoch)" ] \
    || fail "unknown busy_state must not prove turn completion"
  fm_pending_reply_observe_busy "$state" "$corr" busy
  fm_pending_reply_observe_busy "$state" "$corr" idle
  [ -n "$(fm_pending_reply_get "$(fm_pending_reply_path "$state" "$corr")" request_turn_completed_epoch)" ] \
    || fail "busy->idle must prove turn completion"
  pass "backend busy/idle observation covers Pi/Claude paths without conversation scrape"
}

test_unknown_backend_state_uses_capture_fallback() {
  local backend
  for backend in tmux zellij; do
    (
      local home state corr rec sm_home
      home=$(setup_parent "fallback-$backend")
      state="$home/state"
      sm_home="$home/sm"
      mkdir -p "$sm_home/state"
      export FM_PENDING_REPLY_GRACE_SECS=10
      # These fixture overrides are intentionally scoped to the isolated subshell.
      # shellcheck disable=SC2030,SC2031
      export FM_PENDING_REPLY_NOW=10000
      corr=$(fm_pending_reply_create "$home" "$state" "hibit" "$backend fallback")
      fm_pending_reply_mark_delivered "$state" "$corr"
      fm_write_secondmate_meta "$state/hibit.meta" "$sm_home" "session:fm-hibit" alpha pi
      [ "$backend" = tmux ] || printf 'backend=%s\n' "$backend" >> "$state/hibit.meta"
      fm_backend_busy_state() { printf 'unknown'; }
      fm_backend_capture() { printf '%s' "$FM_PENDING_TEST_CAPTURE"; }
      # Invoked indirectly through FM_PENDING_REPLY_SEND_HOOK.
      # shellcheck disable=SC2329
      recovery_hook() { :; }
      # This hook override is intentionally scoped to the isolated subshell.
      # shellcheck disable=SC2030,SC2031
      export FM_PENDING_REPLY_SEND_HOOK=recovery_hook
      export FM_PENDING_TEST_CAPTURE='idle footer'
      fm_pending_reply_tick "$state"
      rec=$(fm_pending_reply_path "$state" "$corr")
      [ -z "$(fm_pending_reply_get "$rec" request_turn_completed_epoch)" ] \
        || fail "$backend fallback must not accept stale idle before grace"
      # Continue advancing the subshell-local fixture clock.
      # shellcheck disable=SC2030,SC2031
      export FM_PENDING_REPLY_NOW=10010
      fm_pending_reply_tick "$state"
      [ "$(fm_pending_reply_get "$rec" request_turn_completed_epoch)" = 10010 ] \
        || fail "$backend fallback idle past grace should complete the request turn"
      [ "$(phase_of "$state" "$corr")" = awaiting_report ] \
        || fail "$backend recovery must wait a fresh grace period after the turn completes, not fire the moment it completes"
      # Recovery grace runs from that completion, not from delivery: only once
      # a further grace period has elapsed does the repost fire.
      export FM_PENDING_REPLY_NOW=10020
      fm_pending_reply_tick "$state"
      [ "$(phase_of "$state" "$corr")" = recovery_sent ] \
        || fail "$backend fallback idle should trigger recovery after its own grace period"
      export FM_PENDING_REPLY_NOW=10021
      export FM_PENDING_TEST_CAPTURE='Working...'
      fm_pending_reply_tick "$state"
      export FM_PENDING_REPLY_NOW=10022
      export FM_PENDING_TEST_CAPTURE='idle footer'
      fm_pending_reply_tick "$state"
      [ "$(phase_of "$state" "$corr")" = recovery_sent ] \
        || fail "$backend escalation must wait a fresh grace period after the recovery turn completes, not fire the moment it completes"
      # Escalation grace runs from the recovery turn's own completion.
      export FM_PENDING_REPLY_NOW=10032
      fm_pending_reply_tick "$state"
      [ "$(phase_of "$state" "$corr")" = escalated ] \
        || fail "$backend capture busy-to-idle should complete recovery turn"
    ) || fail "$backend unknown-state capture fallback failed"
  done
  pass "tmux and zellij unknown states use bounded capture fallback"
}

test_kimi_capture_fallback_uses_recorded_harness() (
  local home state corr rec sm_home
  home=$(setup_parent kimi-fallback)
  state="$home/state"
  sm_home="$home/sm"
  mkdir -p "$sm_home/state"
  # This fixture clock is intentionally scoped to the isolated subshell.
  # shellcheck disable=SC2030,SC2031
  export FM_PENDING_REPLY_NOW=10020
  corr=$(fm_pending_reply_create "$home" "$state" hibit "kimi fallback")
  fm_pending_reply_mark_delivered "$state" "$corr"
  fm_write_secondmate_meta "$state/hibit.meta" "$sm_home" "session:fm-hibit" alpha kimi
  fm_backend_busy_state() { printf 'unknown'; }
  fm_backend_capture() { printf '%s' "$FM_PENDING_KIMI_CAPTURE"; }
  export FM_PENDING_KIMI_CAPTURE=' 🌑 · Tip: ask Kimi to schedule tasks, e.g. "remind me at 5pm"'

  [ "$(fm_pending_reply_backend_observation tmux session:fm-hibit fm-hibit codex)" = fallback-idle ] \
    || fail "Kimi spinner leaked into another harness"
  export FM_PENDING_KIMI_CAPTURE='Ctrl+c:cancel'
  [ "$(fm_pending_reply_backend_observation tmux session:fm-hibit fm-hibit kimi)" = fallback-idle ] \
    || fail "Grok's exact busy token leaked into Kimi pending-reply observation"
  export FM_PENDING_KIMI_CAPTURE=' 🌑 · Tip: ask Kimi to schedule tasks, e.g. "remind me at 5pm"'
  fm_pending_reply_tick "$state"
  rec=$(fm_pending_reply_path "$state" "$corr")
  [ "$(fm_pending_reply_get "$rec" turn_seen_busy)" = 1 ] \
    || fail "recorded Kimi spinner was not observed as busy"
  [ "$(phase_of "$state" "$corr")" = awaiting_report ] \
    || fail "working Kimi secondmate entered recovery"
  pass "pending replies scope Kimi capture fallback by recorded harness"
)

test_tick_skips_terminal_and_reuses_target_observation() {
  (
    local home state open1 open2 resolved escalated rec probe_log probes scan_log scans snapshot
    home=$(setup_parent observation-cache)
    state="$home/state"
    probe_log="$home/backend-probes.log"
    scan_log="$home/status-scans.log"
    : > "$probe_log"
    : > "$scan_log"
    # This fixture clock is intentionally scoped to the isolated subshell.
    # shellcheck disable=SC2030,SC2031
    export FM_PENDING_REPLY_NOW=10100
    open1=$(fm_pending_reply_create "$home" "$state" hibit "first open request")
    open2=$(fm_pending_reply_create "$home" "$state" hibit "second open request")
    fm_pending_reply_mark_delivered "$state" "$open1"
    fm_pending_reply_mark_delivered "$state" "$open2"
    resolved=$(fm_pending_reply_create "$home" "$state" resolved "resolved request")
    fm_pending_reply_mark_delivered "$state" "$resolved"
    printf 'done [corr=%s]: complete\n' "$resolved" > "$state/resolved.status"
    fm_pending_reply_try_resolve "$state" "$resolved" || fail "resolved fixture should resolve"
    escalated=$(fm_pending_reply_create "$home" "$state" escalated "escalated request")
    fm_pending_reply_mark_delivered "$state" "$escalated"
    rec=$(fm_pending_reply_path "$state" "$escalated")
    fm_pending_reply_set "$rec" phase escalated || fail "escalated fixture should transition"
    mkdir -p "$home/escalated/state"
    printf 'done [corr=%s]: wrong home\n' "$escalated" > "$home/escalated/state/child.status"
    fm_write_secondmate_meta "$state/hibit.meta" "$home/hibit" "sess:fm-hibit"
    fm_write_secondmate_meta "$state/resolved.meta" "$home/resolved" "sess:fm-resolved"
    fm_write_secondmate_meta "$state/escalated.meta" "$home/escalated" "sess:fm-escalated"
    # Runtime overrides called indirectly by the pending-reply tick.
    # shellcheck disable=SC2329
    fm_backend_busy_state() {
      printf '%s\t%s\n' "$1" "$2" >> "$probe_log"
      printf 'busy'
    }
    # shellcheck disable=SC2329
    fm_backend_capture() { fail "native busy observations should not capture"; }
    # shellcheck disable=SC2329
    fm_pending_reply_find_resolve_line() {
      local status_file=$1 corr=$2 line
      printf '%s\t%s\n' "$status_file" "$corr" >> "$scan_log"
      [ -f "$status_file" ] || return 0
      while IFS= read -r line || [ -n "$line" ]; do
        fm_pending_reply_line_resolves "$line" "$corr" || continue
        printf '%s' "$line"
        return 0
      done < "$status_file"
      return 0
    }
    fm_pending_reply_tick "$state"
    probes=$(wc -l < "$probe_log" | tr -d ' ')
    [ "$probes" = 1 ] || fail "two open records for one target should use one probe, got $probes"
    rec=$(fm_pending_reply_path "$state" "$open1")
    [ "$(fm_pending_reply_get "$rec" turn_seen_busy)" = 1 ] \
      || fail "cached observation should update the first open record"
    rec=$(fm_pending_reply_path "$state" "$open2")
    [ "$(fm_pending_reply_get "$rec" turn_seen_busy)" = 1 ] \
      || fail "cached observation should update the second open record"
    rec=$(fm_pending_reply_path "$state" "$escalated")
    snapshot=$(fm_pending_reply_get "$rec" wrong_home_scan_signature)
    [ -n "$snapshot" ] || fail "wrong-home scan should persist its file-set signature"
    fm_pending_reply_tick "$state"
    scans=$(wc -l < "$scan_log" | tr -d ' ')
    [ "$scans" = 3 ] \
      || fail "unchanged records should scan two open and one escalated status only once, got $scans"
    [ "$(fm_pending_reply_get "$rec" wrong_home_scan_signature)" = "$snapshot" ] \
      || fail "unchanged wrong-home logs should retain their scan signature"
  ) || fail "terminal-skip and observation-cache regression failed"
  pass "tick skips terminal records and reuses target observations"
}

test_tick_checkpoints_once_per_selected_record() {
  (
    local home state open1 open2 resolved count_file count
    home=$(setup_parent tick-checkpoint)
    state="$home/state"
    count_file="$home/checkpoints"
    : > "$count_file"
    # This fixture clock is intentionally scoped to the isolated subshell.
    # shellcheck disable=SC2030,SC2031
    export FM_PENDING_REPLY_NOW=10200
    open1=$(fm_pending_reply_create "$home" "$state" hibit "first open request")
    open2=$(fm_pending_reply_create "$home" "$state" hibit "second open request")
    fm_pending_reply_mark_delivered "$state" "$open1"
    fm_pending_reply_mark_delivered "$state" "$open2"
    resolved=$(fm_pending_reply_create "$home" "$state" resolved "resolved request")
    fm_pending_reply_mark_delivered "$state" "$resolved"
    printf 'done [corr=%s]: complete\n' "$resolved" > "$state/resolved.status"
    fm_pending_reply_try_resolve "$state" "$resolved" || fail "resolved fixture should resolve"
    fm_write_secondmate_meta "$state/hibit.meta" "$home/hibit" "sess:fm-hibit"
    # Runtime overrides called indirectly by the pending-reply tick.
    # shellcheck disable=SC2329
    fm_backend_busy_state() { printf 'busy'; }
    # shellcheck disable=SC2329
    fm_backend_capture() { fail "native busy observations should not capture"; }
    # shellcheck disable=SC2329
    checkpoint() { printf 'x\n' >> "$count_file"; }
    fm_pending_reply_tick "$state" checkpoint || fail "tick with a checkpoint should succeed"
    count=$(wc -l < "$count_file" | tr -d ' ')
    [ "$count" = 2 ] \
      || fail "the tick should checkpoint once per record it works (two open ones), saw $count"
    : > "$count_file"
    fm_pending_reply_tick "$state" || fail "tick without a checkpoint should succeed"
    [ ! -s "$count_file" ] || fail "a tick given no checkpoint command called one"
  ) || fail "tick checkpoint regression failed"
  pass "the tick checkpoints once per record it works, and only when asked"
}

# Records are never pruned, so a home accumulates thousands of settled ones. The
# tick selects the records it has work for in one pass and leaves every settled
# record alone: it must not block on a settled record's per-record lock that a
# live foreign process holds, and it still does the work the selected records need.
test_tick_leaves_settled_records_alone() {
  local home state settled closed open_esc awaiting rec i copy holder tick_pid ticked=0 open lib
  local sums_before sums_after holder_lock_pid
  home=$(setup_parent settled-store)
  state="$home/state"
  # Reset the fixture clock after isolated subshell tests.
  # shellcheck disable=SC2031
  export FM_PENDING_REPLY_NOW=5200
  # A resolved record that never escalated, and one whose escalation closed.
  settled=$(fm_pending_reply_create "$home" "$state" hibit "settled request")
  fm_pending_reply_mark_delivered "$state" "$settled"
  printf 'done [corr=%s]: settled reply\n' "$settled" >> "$state/hibit.status"
  fm_pending_reply_try_resolve "$state" "$settled" || fail "settled fixture should resolve"
  closed=$(fm_pending_reply_create "$home" "$state" hibit "closed escalation")
  fm_pending_reply_mark_delivered "$state" "$closed"
  rec=$(fm_pending_reply_path "$state" "$closed")
  fm_pending_reply_set "$rec" phase escalated
  fm_pending_reply_set "$rec" escalated_epoch 5100
  printf 'blocked [key=pending-reply-%s]: pending-reply-missed: task=hibit pending-reply-id=%s request=closed escalation\n' \
    "$closed" "$closed" >> "$state/hibit.status"
  printf 'done [corr=%s]: late reply\n' "$closed" >> "$state/hibit.status"
  fm_pending_reply_try_resolve "$state" "$closed" || fail "closed-escalation fixture should resolve"
  [ -n "$(fm_pending_reply_get "$rec" escalation_closed_epoch)" ] || fail "fixture escalation did not close"
  # Many settled copies, as a long-lived home accumulates.
  i=0
  while [ "$i" -lt 300 ]; do
    copy=$(printf '%016x' $((0x5e7700000000 + i)))
    for rec in "$settled" "$closed"; do
      sed "s/^corr_id=.*/corr_id=$copy/" "$(fm_pending_reply_path "$state" "$rec")" \
        > "$(fm_pending_reply_path "$state" "$copy")"
      copy=$(printf '%016x' $((0x5e7780000000 + i)))
    done
    i=$((i + 1))
  done
  # Work the tick still owes: a resolved record whose escalation close did not
  # land, and a delivered request whose correlated report is in the parent status.
  open_esc=$(fm_pending_reply_create "$home" "$state" esc "open escalation")
  fm_pending_reply_mark_delivered "$state" "$open_esc"
  rec=$(fm_pending_reply_path "$state" "$open_esc")
  printf 'blocked [key=pending-reply-%s]: pending-reply-missed: task=esc pending-reply-id=%s request=open escalation\n' \
    "$open_esc" "$open_esc" > "$state/esc.status"
  printf 'done [corr=%s]: late reply\n' "$open_esc" >> "$state/esc.status"
  fm_pending_reply_set "$rec" escalated_epoch 5150
  fm_pending_reply_set "$rec" resolved_via status
  fm_pending_reply_set "$rec" phase resolved
  awaiting=$(fm_pending_reply_create "$home" "$state" open "awaiting report")
  fm_pending_reply_mark_delivered "$state" "$awaiting"
  printf 'done [corr=%s]: the report\n' "$awaiting" > "$state/open.status"
  sums_before=$(cd "$(fm_pending_reply_dir "$state")" && cksum 00005e77* "$settled" "$closed")
  [ "$(printf '%s\n' "$sums_before" | wc -l | tr -d ' ')" -eq 602 ] || fail "settled fixture store is incomplete"

  # A live foreign process holds one settled record's per-record lock.
  lib="$ROOT/bin/fm-wake-lib.sh"
  bash -c '. "$1"; fm_lock_acquire_wait "$2" && : > "$3"; exec sleep 300' _ \
    "$lib" "$state/.pending-reply-00005e7700000000.lock" "$home/held" &
  holder=$!
  for _ in $(seq 1 100); do [ -e "$home/held" ] && break; sleep 0.1; done
  [ -e "$home/held" ] || { kill "$holder" 2>/dev/null; fail "foreign holder never took the lock"; }

  fm_pending_reply_tick "$state" &
  tick_pid=$!
  for _ in $(seq 1 600); do
    case "$(ps -p "$tick_pid" -o stat= 2>/dev/null)" in ''|Z*) ticked=1; break ;; esac
    sleep 0.1
  done
  [ "$ticked" = 1 ] || kill -TERM "$tick_pid" 2>/dev/null
  wait "$tick_pid" 2>/dev/null || true
  holder_lock_pid=$(cat "$state/.pending-reply-00005e7700000000.lock/pid" 2>/dev/null || true)
  kill -TERM "$holder" 2>/dev/null
  wait "$holder" 2>/dev/null || true

  [ "$ticked" = 1 ] || fail "the tick blocked on a settled record's foreign-held lock"
  [ "$holder_lock_pid" = "$holder" ] || fail "the tick disturbed the foreign holder's lock (pid=$holder_lock_pid)"
  sums_after=$(cd "$(fm_pending_reply_dir "$state")" && cksum 00005e77* "$settled" "$closed")
  [ "$sums_before" = "$sums_after" ] || fail "the tick rewrote settled records"
  [ -n "$(fm_pending_reply_get "$(fm_pending_reply_path "$state" "$open_esc")" escalation_closed_epoch)" ] \
    || fail "the tick did not close the resolved record's open escalation"
  open=$(status_open_decisions "$state/esc.status")
  [ -z "$open" ] || fail "the resolved record's escalation stayed open: $open"
  [ "$(phase_of "$state" "$awaiting")" = resolved ] \
    || fail "the tick did not resolve the awaiting record from its correlated report"
  pass "the tick leaves settled records alone and still does the selected records' work"
}

test_correlations_reuse_only_for_matching_open_task() {
  local dir fb log home state got corr1 corr2 corr3 rec
  dir="$TMP_ROOT/corr-reuse"; mkdir -p "$dir"
  fb=$(make_stubs "$dir"); log="$dir/send.log"
  home=$(setup_parent corr-reuse)
  state="$home/state"
  fm_write_secondmate_meta "$state/domain.meta" "$home/domain" "sess:fm-domain"
  fm_write_secondmate_meta "$state/other.meta" "$home/other" "sess:fm-other"
  run_send "$fb" "$home" "$log" domain "first request" || fail "first marked send failed"
  got=$(latest_record_body "$home" domain)
  corr1=$(fm_pending_reply_extract_corr "$got")
  export FM_PENDING_REPLY_EXISTING_CORR=$corr1
  if run_send "$fb" "$home" "$log" other "forwarded request"; then
    fail "an explicit cross-task correlation must be refused"
  fi
  unset FM_PENDING_REPLY_EXISTING_CORR
  if latest_record_body "$home" other >/dev/null 2>&1; then
    fail "a refused cross-task correlation must not enqueue a steer"
  fi
  run_send "$fb" "$home" "$log" other "forwarded request" \
    || fail "fresh cross-task send failed"
  corr2=$(fm_pending_reply_extract_corr "$(latest_record_body "$home" other)")
  [ -n "$corr2" ] && [ "$corr2" != "$corr1" ] \
    || fail "cross-task send must receive a new correlation"
  rec=$(fm_pending_reply_path "$state" "$corr2")
  [ "$(fm_pending_reply_get "$rec" task_id)" = other ] \
    || fail "cross-task expectation must belong to the new target"
  printf 'done [corr=%s]: complete\n' "$corr1" > "$state/domain.status"
  fm_pending_reply_try_resolve "$state" "$corr1" || fail "first expectation should resolve"
  run_send "$fb" "$home" "$log" domain "${FM_FROMFIRST_MARK}corr=${corr1} follow-up" \
    || fail "resolved-correlation follow-up failed"
  corr3=$(fm_pending_reply_extract_corr "$(latest_record_body "$home" domain)")
  [ -n "$corr3" ] && [ "$corr3" != "$corr1" ] \
    || fail "resolved correlation must not guard a new send"
  rec=$(fm_pending_reply_path "$state" "$corr3")
  [ "$(fm_pending_reply_get "$rec" task_id)" = domain ] \
    || fail "replacement expectation must belong to the current target"
  pass "correlations are reused only for matching open task records"
}

test_tick_end_to_end_missed_then_escalate() {
  local home state corr hook_log sm_home
  home=$(setup_parent tick-e2e)
  state="$home/state"
  sm_home="$home/sm"
  mkdir -p "$sm_home/state"
  hook_log="$TMP_ROOT/tick-hook.log"
  : > "$hook_log"
  # Invoked indirectly through FM_PENDING_REPLY_SEND_HOOK.
  # shellcheck disable=SC2329
  recovery_hook() { printf 'recovered\n' >> "$hook_log"; }
  export -f recovery_hook
  # Reset hook and clock fixtures after isolated subshell tests.
  # shellcheck disable=SC2031
  export FM_PENDING_REPLY_SEND_HOOK='recovery_hook'
  # shellcheck disable=SC2031
  export FM_PENDING_REPLY_NOW=9300

  corr=$(fm_pending_reply_create "$home" "$state" "hibit" "e2e miss")
  fm_pending_reply_mark_delivered "$state" "$corr"
  fm_write_secondmate_meta "$state/hibit.meta" "$sm_home" "sess:fm-hibit"
  # Override backend busy via direct tick_one (backend may be unknown in hermetic home).
  fm_pending_reply_tick_one "$state" "$corr" busy "$sm_home"
  fm_pending_reply_tick_one "$state" "$corr" idle "$sm_home"
  [ "$(phase_of "$state" "$corr")" = recovery_sent ] \
    || fail "tick should send recovery after idle+grace, got $(phase_of "$state" "$corr")"
  [ -s "$hook_log" ] || fail "recovery should have been sent via tick"
  # Recovery turn completes empty.
  fm_pending_reply_tick_one "$state" "$corr" busy "$sm_home"
  fm_pending_reply_tick_one "$state" "$corr" idle "$sm_home"
  [ "$(phase_of "$state" "$corr")" = escalated ] \
    || fail "tick should escalate after second miss, got $(phase_of "$state" "$corr")"
  # Expired age must not erase the unresolved record.
  export FM_PENDING_REPLY_NOW=999999
  fm_pending_reply_tick_one "$state" "$corr" idle "$sm_home"
  [ -f "$(fm_pending_reply_path "$state" "$corr")" ] \
    || fail "expiration must never silently erase an unresolved reply"
  [ "$(phase_of "$state" "$corr")" = escalated ] || fail "must stay escalated"
  pass "tick end-to-end: miss -> one recovery -> escalate -> durable"
}

test_remote_repost_waits_for_the_reply_channel() {
  local home state corr hook_log rec lines
  home=$(setup_parent remote-repost)
  state="$home/state"
  hook_log="$TMP_ROOT/remote-repost.log"
  : > "$hook_log"
  export FM_PENDING_REPLY_NOW=5000
  # Invoked indirectly through FM_PENDING_REPLY_SEND_HOOK.
  # shellcheck disable=SC2329
  remote_repost_hook() {
    printf '%s\t%s\n' "$1" "$2" >> "$hook_log"
  }
  export -f remote_repost_hook
  export FM_PENDING_REPLY_SEND_HOOK=remote_repost_hook

  fm_write_meta "$state/ios.meta" \
    "window=fm-remote:w1:p1" "harness=claude" "kind=secondmate" "mode=secondmate" \
    "remote_host=remote-mac" "remote_root=/remote/root" "remote_backend=herdr"
  corr=$(fm_pending_reply_create "$home" "$state" "ios" "status of the iOS build")
  fm_pending_reply_mark_delivered "$state" "$corr"
  fm_pending_reply_observe_busy "$state" "$corr" busy
  fm_pending_reply_observe_busy "$state" "$corr" idle
  rec=$(fm_pending_reply_path "$state" "$corr")

  # The mate's turn ended, but nothing proves the parent has read the remote
  # reply log since: a repost here would nag for a reply already written there.
  if fm_pending_reply_send_recovery "$state" "$corr" 2>/dev/null; then
    fail "a remote repost must not fire before the reply channel is known caught up"
  fi
  [ ! -s "$hook_log" ] || fail "no repost may be sent while the reply channel is behind"
  [ "$(phase_of "$state" "$corr")" = awaiting_report ] \
    || fail "the expectation must stay armed while the reply channel is behind"

  # A watermark from BEFORE the turn ended is still not evidence.
  fm_pending_reply_note_remote_channel_caught_up "$state" ios 4000
  if fm_pending_reply_send_recovery "$state" "$corr" 2>/dev/null; then
    fail "a stale reply-channel watermark must not license a repost"
  fi
  [ ! -s "$hook_log" ] || fail "a stale watermark must not release a repost"

  # Read through the end of the remote log after the turn: the report really is
  # missing, so the one recovery repost fires.
  fm_pending_reply_note_remote_channel_caught_up "$state" ios \
    "$(fm_pending_reply_get "$rec" request_turn_completed_epoch)"
  fm_pending_reply_send_recovery "$state" "$corr" \
    || fail "a genuinely missed remote report must still trigger its recovery repost"
  [ "$(phase_of "$state" "$corr")" = recovery_sent ] \
    || fail "phase should be recovery_sent, got $(phase_of "$state" "$corr")"
  lines=$(wc -l < "$hook_log" | tr -d ' ')
  [ "$lines" = 1 ] || fail "expected exactly one repost, got $lines"
  case "$(cat "$hook_log")" in
    *REPOST\ REQUIRED*) : ;;
    *) fail "the recovery message must ask for a repost"$'\n'"$(cat "$hook_log")" ;;
  esac
  unset FM_PENDING_REPLY_SEND_HOOK
  pass "a remote repost waits for the reply channel and still fires on a real miss"
}

test_mirrored_remote_reply_never_triggers_a_repost() {
  local home state corr hook_log
  home=$(setup_parent remote-mirrored-reply)
  state="$home/state"
  hook_log="$TMP_ROOT/remote-mirrored-reply.log"
  : > "$hook_log"
  export FM_PENDING_REPLY_NOW=6000
  # Invoked indirectly through FM_PENDING_REPLY_SEND_HOOK.
  # shellcheck disable=SC2329
  mirrored_reply_hook() {
    printf '%s\t%s\n' "$1" "$2" >> "$hook_log"
  }
  export -f mirrored_reply_hook
  export FM_PENDING_REPLY_SEND_HOOK=mirrored_reply_hook

  fm_write_meta "$state/ios.meta" \
    "window=fm-remote:w1:p1" "harness=claude" "kind=secondmate" "mode=secondmate" \
    "remote_host=remote-mac" "remote_root=/remote/root" "remote_backend=herdr"
  corr=$(fm_pending_reply_create "$home" "$state" "ios" "did the build go green")
  fm_pending_reply_mark_delivered "$state" "$corr"
  fm_pending_reply_mark_turn_completed "$state" "$corr" request
  # The mirror caught up AND carried the mate's correlated answer.
  printf 'done [corr=%s]: build is green\n' "$corr" > "$state/ios.status"
  fm_pending_reply_note_remote_channel_caught_up "$state" ios 6000

  fm_pending_reply_tick_one "$state" "$corr" idle || fail "tick should succeed"
  [ "$(phase_of "$state" "$corr")" = resolved ] \
    || fail "a mirrored correlated reply must resolve, got $(phase_of "$state" "$corr")"
  [ ! -s "$hook_log" ] || fail "a correlated remote reply must never trigger a repost"
  unset FM_PENDING_REPLY_SEND_HOOK
  pass "a mirrored correlated remote reply resolves without any repost"
}

test_same_basename_self_home_corr_resolves_on_tick() {
  local home state sm_home corr rec parent_status hook_log fb out
  home=$(setup_parent same-basename-repair)
  state="$home/state"
  sm_home=$(bind_local_mate "$home" mate)
  hook_log="$TMP_ROOT/same-basename-repair.log"
  : > "$hook_log"
  # Invoked indirectly through FM_PENDING_REPLY_SEND_HOOK.
  # shellcheck disable=SC2329
  recovery_hook() { printf 'recovered\n' >> "$hook_log"; }
  export -f recovery_hook
  export FM_PENDING_REPLY_SEND_HOOK=recovery_hook
  export FM_PENDING_REPLY_NOW=11000

  corr=$(fm_pending_reply_create "$home" "$state" mate "status of the audit")
  fm_pending_reply_mark_delivered "$state" "$corr"
  rec=$(fm_pending_reply_path "$state" "$corr")
  parent_status=$(fm_pending_reply_get "$rec" parent_status)
  [ "$parent_status" = "$state/mate.status" ] \
    || fail "parent_status should be the parent file, got $parent_status"
  case "$parent_status" in
    "$sm_home"/*) fail "parent_status must not live under the mate home" ;;
  esac
  printf 'done [corr=%s]: stranded in self-home\n' "$corr" > "$sm_home/state/mate.status"
  [ ! -e "$parent_status" ] || fail "parent channel must start empty"
  if fm_pending_reply_try_resolve "$state" "$corr"; then
    fail "a mate-home sighting must not resolve through the parent path"
  fi

  fm_pending_reply_tick_one "$state" "$corr" busy "$sm_home"
  fm_pending_reply_tick_one "$state" "$corr" idle "$sm_home"
  fm_pending_reply_tick_one "$state" "$corr" busy "$sm_home"
  fm_pending_reply_tick_one "$state" "$corr" idle "$sm_home"
  [ "$(phase_of "$state" "$corr")" = resolved ] \
    || fail "same-basename self-home corr must resolve, got $(phase_of "$state" "$corr")"
  [ -n "$(fm_pending_reply_get "$rec" resolved_epoch)" ] \
    || fail "resolved_epoch must be set after the restatement copy"
  grep -Fq "corr=$corr" "$parent_status" \
    || fail "parent channel must receive the restated corr= line"
  if status_line_at_epoch "$(tail -1 "$parent_status")" >/dev/null; then
    fail "a relayed copy must not acquire an emission time: $(cat "$parent_status")"
  fi
  if grep -Fq pending-reply-missed "$parent_status"; then
    fail "same-basename self-home corr must not escalate as pending-reply-missed"
  fi
  [ ! -s "$hook_log" ] || fail "a restated same-basename reply must not trigger recovery"
  [ "$(fm_pending_reply_get "$rec" wrong_home_hits)" = 1 ] \
    || fail "the stranded file should still count as one wrong-home sighting"
  [ "$(fm_pending_reply_sighting_display \
    "$(fm_pending_reply_get "$rec" wrong_home_first_sighting)")" = \
    "$sm_home/state/mate.status:1" ] \
    || fail "first wrong-home sighting must display the readable mate-home path and line"
  fm_pending_reply_restatement_copy_same_basename "$state" "$corr" "$sm_home" \
    || fail "repeated restatement copy should succeed"
  fm_parent_channel_report "$sm_home" "$sm_home/state" "$(cat "$sm_home/state/mate.status")" \
    || fail "publication retry of a recovered reply should succeed"
  cmp -s "$sm_home/state/mate.status" "$parent_status" \
    || fail "recovery and retries must preserve the legacy reply bytes without duplicates"
  fm_write_secondmate_meta "$state/mate.meta" "$sm_home"
  fb=$(make_stubs "$home")
  out=$(PATH="$fb:$PATH" FM_HOME="$home" "$ROOT/bin/fm-fleet-snapshot.sh" --json) \
    || fail "snapshot of the recovered reply should succeed"
  printf '%s' "$out" | jq -e '
    .tasks[] | select(.id == "mate") | .paths.status_log.last_event
    | has("age_seconds") and .age_seconds == null
  ' >/dev/null || fail "recovered legacy reply must retain an unknown age"
  printf '%s' "$out" | jq -e '
    .secondmate_current.records[] | select(.id == "mate") | .parent_event
    | has("age_seconds") and .age_seconds == null
  ' >/dev/null || fail "secondmate summary must retain the recovered reply's unknown age"
  fm_parent_channel_report "$sm_home" "$sm_home/state" 'done: new report' \
    || fail "new publication should succeed"
  status_line_at_epoch "$(tail -1 "$parent_status")" >/dev/null \
    || fail "new publication must still receive an emission time"
  fm_parent_channel_report "$sm_home" "$sm_home/state" 'done: new report' \
    || fail "new publication retry should succeed"
  [ "$(wc -l < "$parent_status")" -eq 2 ] || fail "new publication retry must not duplicate the event"
  unset FM_PENDING_REPLY_SEND_HOOK
  pass "same-basename self-home corr= is restated onto the parent channel and resolves"
}

test_same_basename_reply_resolves_after_recovery_failure() {
  local home state sm_home corr rec parent_status
  home=$(setup_parent same-basename-after-recovery-failure)
  state="$home/state"
  sm_home=$(bind_local_mate "$home" mate)
  export FM_PENDING_REPLY_NOW=11050
  export FM_PENDING_REPLY_SEND_HOOK=false

  corr=$(fm_pending_reply_create "$home" "$state" mate "status after failed recovery")
  fm_pending_reply_mark_delivered "$state" "$corr"
  fm_pending_reply_mark_turn_completed "$state" "$corr" request
  if fm_pending_reply_send_recovery "$state" "$corr" 2>/dev/null; then
    fail "recovery fixture must fail delivery"
  fi
  [ "$(phase_of "$state" "$corr")" = recovery_failed ] \
    || fail "fixture should reach recovery_failed"
  rec=$(fm_pending_reply_path "$state" "$corr")
  parent_status=$(fm_pending_reply_get "$rec" parent_status)
  fm_write_secondmate_meta "$state/mate.meta" "$sm_home"
  printf 'done [corr=%s] [at=11000]: answer landed after recovery failure\n' "$corr" \
    > "$sm_home/state/mate.status"

  fm_pending_reply_tick "$state"
  [ "$(phase_of "$state" "$corr")" = resolved ] \
    || fail "late same-basename reply must resolve before recovery failure escalation"
  grep -Fq "corr=$corr" "$parent_status" \
    || fail "late reply must be restated onto the parent channel"
  cmp -s "$sm_home/state/mate.status" "$parent_status" \
    || fail "recovery must preserve the reply's original emission time"
  if grep -Fq pending-reply-recovery-delivery "$parent_status"; then
    fail "authorized late reply must prevent recovery delivery escalation"
  fi
  unset FM_PENDING_REPLY_SEND_HOOK
  pass "same-basename reply resolves at the recovery failure boundary"
}

test_child_status_wrong_home_is_not_copied() {
  local home state sm_home corr rec hook_log status_file expected_display stored_first
  home=$(setup_parent child-wrong-home)
  state="$home/state"
  sm_home="$TMP_ROOT/team,west-home-$RANDOM"
  mkdir -p "$sm_home/state"
  hook_log="$TMP_ROOT/child-wrong-home.log"
  : > "$hook_log"
  # Invoked indirectly through FM_PENDING_REPLY_SEND_HOOK.
  # shellcheck disable=SC2329
  recovery_hook() { printf 'recovered\n' >> "$hook_log"; }
  export -f recovery_hook
  export FM_PENDING_REPLY_SEND_HOOK=recovery_hook
  export FM_PENDING_REPLY_NOW=11100

  corr=$(fm_pending_reply_create "$home" "$state" mate "status of the audit")
  fm_pending_reply_mark_delivered "$state" "$corr"
  rec=$(fm_pending_reply_path "$state" "$corr")
  status_file="$sm_home/state/"$'child\nphase=resolved\nteam,west.status'
  printf 'done [corr=%s]: leaked into a child file\n' "$corr" > "$status_file"

  fm_pending_reply_tick_one "$state" "$corr" busy "$sm_home"
  fm_pending_reply_tick_one "$state" "$corr" idle "$sm_home"
  fm_pending_reply_tick_one "$state" "$corr" busy "$sm_home"
  fm_pending_reply_tick_one "$state" "$corr" idle "$sm_home"
  [ "$(phase_of "$state" "$corr")" = escalated ] \
    || fail "a child-file sighting must not acknowledge, got $(phase_of "$state" "$corr")"
  [ -z "$(fm_pending_reply_get "$rec" resolved_epoch)" ] \
    || fail "resolved_epoch must stay empty for a child-file sighting"
  grep -Fq pending-reply-missed "$state/mate.status" \
    || fail "a child-file miss should still escalate"
  printf -v expected_display '%q' "$status_file"
  expected_display="$expected_display:1"
  grep -Fq "token seen in $expected_display;" "$state/mate.status" \
    || fail "missed payload must preserve the complete readable child-file path"$'\n'"$(cat "$state/mate.status")"
  stored_first=$(fm_pending_reply_get "$rec" wrong_home_first_sighting)
  [ "$(fm_pending_reply_sighting_display "$stored_first")" = "$expected_display" ] \
    || fail "encoded wrong-home sighting must reversibly preserve the crafted path"
  [ "$(grep -c '^phase=' "$rec")" = 1 ] \
    || fail "crafted filename must not inject a phase field into the pending record"
  if grep -Fq "corr=$corr" "$state/mate.status"; then
    fail "a child status file must not be restatement-copied onto the parent channel"
  fi
  [ "$(fm_pending_reply_get "$rec" wrong_home_hits)" = 1 ] \
    || fail "the child file should count as one wrong-home sighting"
  unset FM_PENDING_REPLY_SEND_HOOK
  pass "a child-file mate-home sighting is not copied and still escalates"
}

test_mechanical_helper_writes_parent_channel() {
  local home state sm_home corr empty_corr rc
  home=$(setup_parent mechanical-helper)
  state="$home/state"
  sm_home=$(bind_local_mate "$home" mate)
  export FM_PENDING_REPLY_NOW=11200
  corr=$(fm_pending_reply_create "$home" "$state" mate "status of the audit")
  fm_pending_reply_mark_delivered "$state" "$corr"
  FM_HOME="$sm_home" "$REPORT" "done" "$corr" "audit clean" \
    || fail "mechanical helper should succeed from a seeded mate home"
  grep -Fq "corr=$corr" "$state/mate.status" \
    || fail "mechanical helper must append to the parent channel"
  if [ -e "$sm_home/state/mate.status" ]; then
    fail "mechanical helper must not write the mate home's same-basename status file"
  fi
  fm_pending_reply_try_resolve "$state" "$corr" \
    || fail "a mechanical helper line on the parent channel must resolve"
  [ "$(phase_of "$state" "$corr")" = resolved ] || fail "phase should be resolved"
  empty_corr=$(fm_pending_reply_create "$home" "$state" mate "answer must not be empty")
  fm_pending_reply_mark_delivered "$state" "$empty_corr"
  rc=0
  FM_HOME="$sm_home" "$REPORT" "done" "$empty_corr" "" 2>/dev/null || rc=$?
  [ "$rc" -ne 0 ] || fail "helper must reject an empty status note"
  if fm_pending_reply_try_resolve "$state" "$empty_corr"; then
    fail "an empty helper report must not resolve an expectation"
  fi
  rc=0
  env -u FM_HOME "$REPORT" "done" "$empty_corr" "must require FM_HOME" \
    2>/dev/null || rc=$?
  [ "$rc" -ne 0 ] || fail "helper must require FM_HOME"
  rc=0
  FM_HOME="$home" "$REPORT" "done" "$corr" "from a main home" 2>/dev/null || rc=$?
  [ "$rc" -ne 0 ] || fail "helper must refuse a main home that has no parent channel"
  pass "mechanical helper writes the parent channel from verb, corr, and note"
}

test_report_refuses_an_unmarked_commitment_until_the_retry() {
  local home state sm_home corr err line rc stub="$TMP_ROOT/failing-python"
  home=$(setup_parent report-commitment-refusal)
  state="$home/state"
  sm_home=$(bind_local_mate "$home" mate)
  export FM_PENDING_REPLY_NOW=11400
  corr=$(fm_pending_reply_create "$home" "$state" mate "status of the audit")
  fm_pending_reply_mark_delivered "$state" "$corr"
  rc=0
  err=$(FM_HOME="$sm_home" "$REPORT" "done" "$corr" "from now on I check first" 2>&1) || rc=$?
  [ "$rc" -eq 2 ] || fail "an unmarked commitment must exit 2, got rc=$rc"
  case "$err" in
    *'"from now on"'*'fm-commitment.sh add'*reword*) ;;
    *) fail "the refusal must name the phrase and both ways out, got: $err" ;;
  esac
  rc=0
  FM_HOME="$sm_home" "$REPORT" --doc "done" "$corr" data/x/report.md "Every time I check first" 2>/dev/null || rc=$?
  [ "$rc" -eq 2 ] || fail "an unmarked commitment in a document report must exit 2, got rc=$rc"
  [ ! -s "$state/mate.status" ] || fail "a refused report was written"
  if fm_pending_reply_try_resolve "$state" "$corr"; then
    fail "a refused report must leave the request open"
  fi
  err=$(FM_HOME="$sm_home" "$REPORT" "done" "$corr" "from now on I check first [commitment=check-first]" 2>&1) \
    || fail "the marked retry was refused: $err"
  [ -z "$err" ] || fail "the marked retry prints nothing, got: $err"
  [ "$(wc -l < "$state/mate.status" | tr -d ' ')" = 1 ] || fail "the retry must leave exactly one line"
  fm_pending_reply_try_resolve "$state" "$corr" || fail "the marked retry must resolve the request"
  for line in 'the page said "from now on" once' "audit clean"; do
    err=$(FM_HOME="$sm_home" "$REPORT" "done" "$corr" "$line" 2>&1) || fail "report refused: $line"
    [ -z "$err" ] || fail "nothing is printed for: $line, got: $err"
  done
  mkdir -p "$stub"
  printf '#!/bin/sh\nexit 1\n' >"$stub/python3"
  chmod +x "$stub/python3"
  err=$(PATH="$stub:$PATH" FM_HOME="$sm_home" "$REPORT" "done" "$corr" "from now on I check first" 2>&1) \
    || fail "a detector that cannot run must not refuse the report"
  [ -z "$err" ] || fail "a detector that cannot run says nothing, got: $err"
  grep -q 'I check first (via-helper' "$state/mate.status" || fail "the report was not written without the detector"
  pass "an unmarked commitment report is refused with the request left open, and the marked retry answers it"
}

test_line_mode_checks_and_stamps_an_uncorrelated_line() {
  local home state sm_home err rc out n remote rstate
  home=$(setup_parent line-mode)
  state="$home/state"
  sm_home=$(bind_local_mate "$home" mate)
  # An unmarked promise is refused with exit 2 and nothing is written.
  rc=0
  err=$(FM_HOME="$sm_home" "$REPORT" --line "done: from now on I check first" 2>&1) || rc=$?
  [ "$rc" -eq 2 ] || fail "an unmarked promise must exit 2, got rc=$rc"
  case "$err" in *'"from now on"'*) ;; *) fail "the refusal must name the phrase, got: $err" ;; esac
  [ ! -s "$state/mate.status" ] || fail "a refused line was written"
  # The marked line is written, with one stamp.
  FM_HOME="$sm_home" "$REPORT" --line "done: from now on I check first [commitment=check-first]" \
    || fail "the marked line was refused"
  [ "$(wc -l < "$state/mate.status" | tr -d ' ')" = 1 ] || fail "the marked line must be written once"
  # An ordinary line is written once with exactly one stamp; a supplied stamp stays.
  FM_HOME="$sm_home" "$REPORT" --line "blocked [key=k1] [cause=tool]: the build host is gone" \
    || fail "an ordinary line was refused"
  out=$(tail -1 "$state/mate.status")
  n=$(printf '%s' "$out" | grep -o '\[at=[0-9]*\]' | wc -l | tr -d ' ')
  [ "$n" = 1 ] || fail "an ordinary line must carry one stamp, got $n: $out"
  [ "$(sed -E 's/ \[at=[0-9]+\]//' <<<"$out")" = "blocked [key=k1] [cause=tool]: the build host is gone" ] \
    || fail "the stamp must be the only change: $out"
  FM_HOME="$sm_home" "$REPORT" --line "working [at=1700000000]: kept stamp" || fail "a stamped line was refused"
  [ "$(tail -1 "$state/mate.status")" = "working [at=1700000000]: kept stamp" ] || fail "a supplied stamp must stay"
  # Quoted words and a marked correlation token pass as they do today.
  FM_HOME="$sm_home" "$REPORT" --line 'done: the page said "from now on" once' || fail "a quoted phrase was refused"
  # An unknown state word, a missing colon, an empty text and an unusable stamp are refused with exit 2.
  n=$(wc -l < "$state/mate.status" | tr -d ' ')
  for out in "parked: waiting" "audit clean" "done:" "" "Done: x" \
    "needs-decision [at=<epoch>] [cause=decision] [key=q1]: which?"; do
    rc=0
    FM_HOME="$sm_home" "$REPORT" --line "$out" >/dev/null 2>&1 || rc=$?
    [ "$rc" -eq 2 ] || fail "line '$out' must exit 2, got rc=$rc"
  done
  [ "$(wc -l < "$state/mate.status" | tr -d ' ')" = "$n" ] || fail "a refused line was written"
  [ ! -e "$sm_home/state/mate.status" ] || fail "--line must not write the mate home's same-basename file"
  # No FM_HOME or a main home has no parent channel: exit 1, nothing written.
  rc=0; env -u FM_HOME "$REPORT" --line "done: x" >/dev/null 2>&1 || rc=$?
  [ "$rc" -eq 1 ] || fail "--line without FM_HOME must exit 1, got rc=$rc"
  rc=0; FM_HOME="$home" "$REPORT" --line "done: x" >/dev/null 2>&1 || rc=$?
  [ "$rc" -eq 1 ] || fail "--line from a main home must exit 1, got rc=$rc"
  # A remote mate's line goes to its own state/parent-replies.status.
  remote="$TMP_ROOT/line-remote-home"
  rstate="$remote/state"
  mkdir -p "$rstate"
  printf '%s\n' remote-mate > "$remote/.fm-secondmate-home"
  cat > "$remote/.fm-secondmate-parent" <<EOF
schema=fm-secondmate-parent.v1
route=remote
EOF
  FM_HOME="$remote" "$REPORT" --line "needs-decision [key=q1] [cause=decision]: which one?" \
    || fail "a remote mate's line was refused"
  grep -q '^needs-decision \[key=q1\] \[cause=decision\] \[at=[0-9]*\]: which one?$' "$rstate/parent-replies.status" \
    || fail "a remote mate's line must go to state/parent-replies.status"
  pass "--line checks the state word and the commitment mark, stamps once, and writes the parent channel"
}

test_helper_refusal_names_expected_corr() {
  local home state sm_home corr err rc
  home=$(setup_parent helper-refusal-hint)
  state="$home/state"
  sm_home=$(bind_local_mate "$home" mate)
  export FM_PENDING_REPLY_NOW=11300
  corr=$(fm_pending_reply_create "$home" "$state" mate "status of the audit")
  fm_pending_reply_mark_delivered "$state" "$corr"
  rc=0
  err=$(FM_HOME="$sm_home" "$REPORT" "done" "audit clean" "all good" 2>&1 >/dev/null) || rc=$?
  [ "$rc" -ne 0 ] || fail "a note in the corr_id position must be refused"
  case "$err" in
    *"expects corr=$corr"*"done $corr"*) ;;
    *) fail "the refusal must name the open corr and the corrected command, got: $err" ;;
  esac
  rc=0
  err=$(FM_HOME="$sm_home" "$REPORT" "done" "audit clean" 2>&1 >/dev/null) || rc=$?
  [ "$rc" -eq 1 ] || fail "a one-note report with the corr left out must be refused with the hint, got rc=$rc"
  case "$err" in
    *"expects corr=$corr"*"done $corr \"audit clean\""*) ;;
    *) fail "the one-note refusal must name the open corr and keep the note, got: $err" ;;
  esac
  rc=0
  err=$(FM_HOME="$sm_home" "$REPORT" "done" audit clean 2>&1 >/dev/null) || rc=$?
  [ "$rc" -eq 1 ] || fail "an unquoted note with the corr left out must be refused, got rc=$rc"
  case "$err" in
    *"done $corr \"audit clean\""*) ;;
    *) fail "the rerun command must keep every word of an unquoted note, got: $err" ;;
  esac
  rc=0
  err=$(FM_HOME="$sm_home" "$REPORT" "done" added tests 2>&1 >/dev/null) || rc=$?
  [ "$rc" -eq 1 ] || fail "a note whose first word is all a-f letters must be refused, got rc=$rc"
  case "$err" in
    *"done $corr \"added tests\""*) ;;
    *) fail "the rerun command must keep a first note word made of a-f letters, got: $err" ;;
  esac
  rc=0
  err=$(FM_HOME="$sm_home" "$REPORT" "done" deadbeef00 "audit clean" 2>&1 >/dev/null) || rc=$?
  [ "$rc" -eq 1 ] || fail "a mistyped corr must be refused, got rc=$rc"
  case "$err" in
    *"done $corr \"audit clean\""*) ;;
    *) fail "a mistyped corr must not be folded into the note, got: $err" ;;
  esac
  rc=0
  err=$(FM_HOME="$sm_home" "$REPORT" --doc "done" data/x/report.md "see report" 2>&1 >/dev/null) || rc=$?
  [ "$rc" -eq 1 ] || fail "a doc report with the corr left out must be refused, got rc=$rc"
  case "$err" in
    *"--doc done $corr data/x/report.md \"see report\""*) ;;
    *) fail "the doc rerun command must keep --doc, the doc path and the note, got: $err" ;;
  esac
  if [ -s "$state/mate.status" ]; then
    fail "a refused report must append nothing"
  fi
  rc=0
  err=$(FM_HOME="$sm_home" "$REPORT" "done" 2>&1 >/dev/null) || rc=$?
  [ "$rc" -eq 2 ] || fail "a missing corr_id and note is a usage error"
  case "$err" in
    *"done [corr=<id>]"*) ;;
    *) fail "usage must show a filled example line, got: $err" ;;
  esac
  pass "helper refusal names the expected corr and the corrected command"
}

test_remote_parent_replies_is_not_wrong_home() {
  local home state sm_home corr rec hits
  home=$(setup_parent remote-parent-replies)
  state="$home/state"
  sm_home="$TMP_ROOT/remote-replies-home-$RANDOM"
  mkdir -p "$sm_home/state"
  printf '%s\n' mate > "$sm_home/.fm-secondmate-home"
  cat > "$sm_home/.fm-secondmate-parent" <<EOF
schema=fm-secondmate-parent.v1
route=remote
parent_host=remote.example
EOF
  export FM_PENDING_REPLY_NOW=11300
  corr=$(fm_pending_reply_create "$home" "$state" mate "did the build go green")
  fm_pending_reply_mark_delivered "$state" "$corr"
  rec=$(fm_pending_reply_path "$state" "$corr")
  printf 'done [corr=%s]: mirrored answer\n' "$corr" > "$sm_home/state/parent-replies.status"
  fm_pending_reply_detect_wrong_home "$state" "$corr" "$sm_home" \
    || fail "wrong-home detect should succeed over a remote channel file"
  hits=$(fm_pending_reply_get "$rec" wrong_home_hits)
  [ "$hits" = 0 ] || fail "parent-replies.status must not increment wrong_home_hits, got $hits"
  printf 'done [corr=%s]: leaked into a child file\n' "$corr" > "$sm_home/state/child.status"
  fm_pending_reply_detect_wrong_home "$state" "$corr" "$sm_home" \
    || fail "wrong-home detect should succeed after a child-file leak"
  hits=$(fm_pending_reply_get "$rec" wrong_home_hits)
  [ "$hits" = 1 ] || fail "a sibling child status file should still count once, got $hits"
  [ "$(phase_of "$state" "$corr")" = awaiting_report ] \
    || fail "detect must not acknowledge a remote-channel or child-file sighting"
  pass "remote parent-replies.status is not classified as wrong-home"
}

test_local_parent_replies_is_wrong_home_evidence() {
  local home state sm_home corr rec hits first
  home=$(setup_parent local-parent-replies)
  state="$home/state"
  sm_home=$(bind_local_mate "$home" mate)
  export FM_PENDING_REPLY_NOW=11350
  corr=$(fm_pending_reply_create "$home" "$state" mate "did the build go green")
  fm_pending_reply_mark_delivered "$state" "$corr"
  rec=$(fm_pending_reply_path "$state" "$corr")
  printf 'done [corr=%s]: written to a local alias\n' "$corr" \
    > "$sm_home/state/parent-replies.status"

  fm_pending_reply_detect_wrong_home "$state" "$corr" "$sm_home" \
    || fail "wrong-home detect should scan a local parent-replies alias"
  hits=$(fm_pending_reply_get "$rec" wrong_home_hits)
  [ "$hits" = 1 ] || fail "local parent-replies.status should count once, got $hits"
  first=$(fm_pending_reply_get "$rec" wrong_home_first_sighting)
  [ "$(fm_pending_reply_sighting_display "$first")" = \
    "$sm_home/state/parent-replies.status:1" ] \
    || fail "local parent-replies sighting must retain its readable path"
  [ "$(phase_of "$state" "$corr")" = awaiting_report ] \
    || fail "local wrong-home evidence must not acknowledge the reply"
  pass "local parent-replies.status remains wrong-home evidence"
}

test_failed_send_discards_undelivered_expectation() {
  local home state corr
  home=$(setup_parent discard)
  state="$home/state"
  export FM_PENDING_REPLY_NOW=9400
  corr=$(fm_pending_reply_create "$home" "$state" "hibit" "never lands")
  # Not delivered: discard is allowed.
  fm_pending_reply_discard_undelivered "$state" "$corr" || fail "discard undelivered failed"
  [ ! -f "$(fm_pending_reply_path "$state" "$corr")" ] \
    || fail "undelivered record should be removed"
  # Delivered records must not be discarded by this path.
  corr=$(fm_pending_reply_create "$home" "$state" "hibit" "landed")
  fm_pending_reply_mark_delivered "$state" "$corr"
  if fm_pending_reply_discard_undelivered "$state" "$corr" 2>/dev/null; then
    fail "delivered record must not be discarded"
  fi
  [ -f "$(fm_pending_reply_path "$state" "$corr")" ] || fail "delivered record must remain"
  pass "failed transport discards undelivered expectation only"
}

test_escalated_undelivered_correlation_stays_retryable() {
  local home state corr rec marker delivered_corr delivered_rec open
  home=$(setup_parent escalated-retry)
  state="$home/state"
  export FM_PENDING_REPLY_NOW=9600
  corr=$(fm_pending_reply_create "$home" "$state" "hibit" "wake after lost transport")
  rec=$(fm_pending_reply_path "$state" "$corr")
  marker=$(fm_pending_reply_delivery_confirmation_path "$state" "$corr")
  # The owner prepared the delivery, the remote transport was lost, and the
  # watcher escalated the unknown delivery before any resend ran.
  fm_pending_reply_prepare_delivery "$state" "$corr" || fail "prepare delivery failed"
  fm_pending_reply_mark_delivery_unknown "$state" "$corr" || fail "mark delivery unknown failed"
  fm_pending_reply_maybe_escalate "$state" "$corr" || fail "delivery-unknown escalation should fire"
  [ "$(phase_of "$state" "$corr")" = escalated ] || fail "phase should be escalated"
  [ -z "$(fm_pending_reply_get "$rec" delivered_epoch)" ] || fail "escalation must not invent delivery"
  [ "$(grep -cF "blocked [key=pending-reply-$corr]" "$state/hibit.status")" = 1 ] \
    || fail "delivery-unknown escalation should publish once"
  fm_pending_reply_corr_reusable "$state" "$corr" hibit \
    || fail "an escalated undelivered correlation must stay reusable by its owner"
  if fm_pending_reply_corr_reusable "$state" "$corr" other 2>/dev/null; then
    fail "an escalated correlation must not be reusable for another task"
  fi
  fm_pending_reply_reset_known_undelivered "$state" "$corr" \
    || fail "an escalated undelivered correlation must reset for its resend"
  [ "$(phase_of "$state" "$corr")" = awaiting_report ] \
    || fail "reset should return the undelivered escalation to awaiting_report"
  [ ! -e "$marker" ] || fail "reset should drop the stale attempted marker"
  [ -n "$(fm_pending_reply_get "$rec" escalated_epoch)" ] \
    || fail "reset must keep the escalation history so its decision can still close"
  open=$(status_open_decisions "$state/hibit.status" | cut -f1)
  [ "$open" = "pending-reply-$corr" ] \
    || fail "the published escalation must stay open until the record resolves, got '$open'"
  # The resend lands and the mate reports: the ordinary resolve closes the
  # delivery-unknown decision the retry left open.
  export FM_PENDING_REPLY_NOW=9601
  fm_pending_reply_prepare_delivery "$state" "$corr" || fail "resend prepare failed"
  fm_pending_reply_confirm_delivery "$state" "$corr" || fail "resend confirm failed"
  [ -n "$(fm_pending_reply_get "$rec" delivered_epoch)" ] || fail "resend should confirm delivery"
  printf 'done [corr=%s]: routed work picked up\n' "$corr" >> "$state/hibit.status"
  fm_pending_reply_try_resolve "$state" "$corr" || fail "correlated report should resolve"
  [ "$(phase_of "$state" "$corr")" = resolved ] || fail "phase should be resolved"
  open=$(status_open_decisions "$state/hibit.status")
  [ -z "$open" ] || fail "resolution left the delivery-unknown decision open: $open"
  # A delivered record escalated for a genuine missed report is never reset.
  export FM_PENDING_REPLY_NOW=9700
  delivered_corr=$(fm_pending_reply_create "$home" "$state" "hibit" "delivered then missed")
  delivered_rec=$(fm_pending_reply_path "$state" "$delivered_corr")
  fm_pending_reply_mark_delivered "$state" "$delivered_corr" || fail "mark delivered failed"
  fm_pending_reply_set "$delivered_rec" phase escalated
  fm_pending_reply_set "$delivered_rec" escalated_epoch 9700
  if fm_pending_reply_corr_reusable "$state" "$delivered_corr" hibit 2>/dev/null; then
    fail "a delivered escalated correlation must not be reusable"
  fi
  if fm_pending_reply_reset_known_undelivered "$state" "$delivered_corr" 2>/dev/null; then
    fail "a delivered escalated correlation must never be reset"
  fi
  [ "$(phase_of "$state" "$delivered_corr")" = escalated ] \
    || fail "refused reset must leave the delivered escalation untouched"
  [ "$(fm_pending_reply_get "$delivered_rec" delivered_epoch)" = 9700 ] \
    || fail "refused reset must keep the confirmed delivery"
  unset FM_PENDING_REPLY_NOW
  pass "an escalated correlation stays retryable only while undelivered"
}

test_same_kind_escalation_reopens_after_operator_close() {
  (
    local dir fb log home state corr status blocked open
    dir="$TMP_ROOT/same-kind-reescalation"
    mkdir -p "$dir"
    fb=$(make_stubs "$dir")
    log="$dir/send.log"
    home=$(setup_parent same-kind)
    state="$home/state"
    fm_write_secondmate_meta "$state/mate.meta" "$home/sm" "sess:fm-mate"
    export FM_PENDING_REPLY_NOW=10000
    corr=$(fm_pending_reply_create "$home" "$state" mate "wake after lost transport")
    status="$state/mate.status"
    fm_pending_reply_prepare_delivery "$state" "$corr" \
      || fail "prepare failed"
    fm_pending_reply_tick_one "$state" "$corr" unknown \
      || fail "first tick failed"
    [ "$(phase_of "$state" "$corr")" = escalated ] \
      || fail "first loss should escalate"
    blocked=$(grep -cF "blocked [key=pending-reply-$corr]" "$status")
    [ "$blocked" = 1 ] \
      || fail "first escalation should append one blocked line, got $blocked"
    fm_pending_reply_reset_known_undelivered "$state" "$corr" \
      || fail "reset before close failed"
    fm_pending_reply_prepare_delivery "$state" "$corr" \
      || fail "retry prepare failed"
    export FM_PENDING_REPLY_NOW=15000
    fm_pending_reply_tick_one "$state" "$corr" unknown \
      || fail "retry tick failed"
    [ "$(phase_of "$state" "$corr")" = escalated ] \
      || fail "retry should escalate the record again"
    blocked=$(grep -cF "blocked [key=pending-reply-$corr]" "$status")
    [ "$blocked" = 1 ] \
      || fail "a retry while the decision is open must not append, got $blocked"
    open=$(status_open_decisions "$status" | cut -f1)
    [ "$open" = "pending-reply-$corr" ] \
      || fail "the first decision must stay open, got '$open'"
    run_send "$fb" "$home" "$log" mate --resolve-key "pending-reply-$corr" \
      "dismiss the unknown-delivery hold" \
      || fail "operator close failed"
    open=$(status_open_decisions "$status")
    [ -z "$open" ] || fail "operator close left the decision open: $open"
    fm_pending_reply_reset_known_undelivered "$state" "$corr" \
      || fail "reset after close failed"
    fm_pending_reply_prepare_delivery "$state" "$corr" \
      || fail "second-episode prepare failed"
    export FM_PENDING_REPLY_NOW=20000
    fm_pending_reply_tick_one "$state" "$corr" unknown \
      || fail "second episode tick failed"
    [ "$(phase_of "$state" "$corr")" = escalated ] \
      || fail "second loss should escalate"
    blocked=$(grep -cF "blocked [key=pending-reply-$corr]" "$status")
    [ "$blocked" = 2 ] \
      || fail "a new escalation after the close should append, got $blocked"
    open=$(status_open_decisions "$status" | cut -f1)
    [ "$open" = "pending-reply-$corr" ] \
      || fail "the second escalation should reopen the decision, got '$open'"
    fm_pending_reply_reset_known_undelivered "$state" "$corr" \
      || fail "reset of the reopened decision failed"
    fm_pending_reply_prepare_delivery "$state" "$corr" \
      || fail "reopened retry prepare failed"
    export FM_PENDING_REPLY_NOW=25000
    fm_pending_reply_tick_one "$state" "$corr" unknown \
      || fail "reopened retry tick failed"
    blocked=$(grep -cF "blocked [key=pending-reply-$corr]" "$status")
    [ "$blocked" = 2 ] \
      || fail "a retry of the reopened decision must not append, got $blocked"
    open=$(status_open_decisions "$status" | cut -f1)
    [ "$open" = "pending-reply-$corr" ] \
      || fail "the reopened decision must stay open across the retry, got '$open'"
  ) || fail "same-kind re-escalation after an operator close failed"
  pass "a same-kind escalation after an operator close opens the decision again"
}

# The cost shape of one watcher poll over many open records of one long log.
# A fork-per-line fold of the whole log for every record is what made a poll
# take minutes, so this pins the work done, not the wall clock: the cursor-backed
# fold reads each byte of the log once however many records ask (the fold's own
# read probe reports what each call folded), and the resolve scan tests only the
# lines that hold a record's own token.
test_tick_folds_each_log_once_however_many_records_are_open() (
  local home state corr rec i n=10 lines=3000 probe line_count whole_count folded size tests_run
  home=$(setup_parent tick-cost)
  state="$home/state"
  mkdir -p "$home/config"
  : > "$home/config/wait-no-turns"
  FM_CONFIG_OVERRIDE="$home/config"
  export FM_PENDING_REPLY_NOW=1000
  unset FM_PENDING_REPLY_SEND_HOOK
  {
    i=1
    while [ "$i" -le "$lines" ]; do
      if [ $((i % 50)) -eq 0 ]; then
        printf 'done [at=%s]: step %s\n' "$i" "$i"
      else
        printf 'working [at=%s]: tick %s\n' "$i" "$i"
      fi
      i=$((i + 1))
    done
  } > "$state/hibit.status"
  i=0
  while [ "$i" -lt "$n" ]; do
    corr=$(fm_pending_reply_create "$home" "$state" hibit "request $i")
    fm_pending_reply_mark_delivered "$state" "$corr"
    fm_pending_reply_observe_busy "$state" "$corr" busy
    fm_pending_reply_observe_busy "$state" "$corr" idle
    # A look-alike in a longer word never resolves, but it does hold the token.
    printf 'note [at=%s]: quoting xcorr=%s\n' "$i" "$corr" >> "$state/hibit.status"
    i=$((i + 1))
  done
  # The hold needs the mate's latest event to be a wait, so the decision comes last.
  printf 'needs-decision [key=ask]: narrow or wide?\n' >> "$state/hibit.status"
  probe="$TMP_ROOT/tick-cost-probe"
  line_count="$TMP_ROOT/tick-cost-lines"
  whole_count="$TMP_ROOT/tick-cost-whole"
  : > "$probe"
  : > "$line_count"
  : > "$whole_count"
  export FM_OPEN_DECISIONS_READ_PROBE="$probe"
  eval "_orig_$(declare -f status_open_decisions)"
  eval "_orig_$(declare -f fm_pending_reply_line_resolves)"
  status_open_decisions() { printf x >> "$whole_count"; _orig_status_open_decisions "$@"; }
  fm_pending_reply_line_resolves() { printf x >> "$line_count"; _orig_fm_pending_reply_line_resolves "$@"; }
  export FM_PENDING_REPLY_NOW=1100
  fm_pending_reply_tick "$state"
  size=$(wc -c < "$state/hibit.status" | tr -d ' ')
  folded=$(awk -F'\t' '{ total += $2 } END { print total + 0 }' "$probe")
  tests_run=$(wc -c < "$line_count" | tr -d ' ')
  [ "$folded" -gt 0 ] || fail "the first poll must have built the open-decision cursor"
  [ "$folded" -le "$size" ] \
    || fail "the poll folded $folded bytes of a $size byte log for $n records; the log must be folded once"
  # The first poll builds the cursor, and that one-pass rebuild is the single
  # whole-log fold; a fold per record would be $n of them.
  [ "$(wc -c < "$whole_count" | tr -d ' ')" -le 1 ] \
    || fail "the poll must not run the whole-log fold for any record"
  [ "$tests_run" -le "$n" ] \
    || fail "the poll tested $tests_run lines for $n records; only lines holding a record's token may be tested"
  : > "$probe"
  fm_pending_reply_tick "$state"
  [ ! -s "$probe" ] || fail "an unchanged log must not be folded again on the next poll"
  for rec in "$state"/pending-replies/*; do
    [ "$(fm_pending_reply_get "$rec" phase)" = awaiting_report ] \
      || fail "a held record must stay unattempted, got $(fm_pending_reply_get "$rec" phase)"
  done
  pass "a poll over $n held records folds the log once and tests only token lines"
)

# A request whose recovery repost the wait-no-turns hold keeps back is flagged
# once after the hold bound, as a durable decision, and then left alone.
hold_fixture() {  # <name> <bound>; sets HOLD_HOME, HOLD_CORR and HOLD_HOOK_LOG and exports the hold environment, so call it directly from a test subshell
  local name=$1 bound=$2 home state corr
  home=$(setup_parent "$name")
  state="$home/state"
  mkdir -p "$home/config"
  : > "$home/config/wait-no-turns"
  HOLD_HOOK_LOG="$TMP_ROOT/$name-hook.log"
  : > "$HOLD_HOOK_LOG"
  export FM_CONFIG_OVERRIDE="$home/config"
  export FM_PENDING_REPLY_HOLD_ESCALATE_SECS=$bound
  export FM_PENDING_REPLY_NOW=1000
  # Invoked indirectly through FM_PENDING_REPLY_SEND_HOOK.
  # shellcheck disable=SC2329
  hold_hook() { printf '%s\n' "$1" >> "$HOLD_HOOK_LOG"; }
  export -f hold_hook
  export HOLD_HOOK_LOG
  export FM_PENDING_REPLY_SEND_HOOK=hold_hook
  corr=$(fm_pending_reply_create "$home" "$state" hibit "relayed ask")
  fm_pending_reply_mark_delivered "$state" "$corr"
  fm_pending_reply_observe_busy "$state" "$corr" busy
  fm_pending_reply_observe_busy "$state" "$corr" idle
  printf 'needs-decision [key=captain-ask]: merge or wait?\n' >> "$state/hibit.status"
  HOLD_HOME=$home
  HOLD_CORR=$corr
}

held_lines() {  # <state> <corr>
  grep -c "pending-reply-held: task=hibit pending-reply-id=$2 " "$1/hibit.status" || true
}

test_hold_bound_leaves_a_younger_hold_alone() (
  local home corr state
  hold_fixture hold-young 1000
  home=$HOLD_HOME
  corr=$HOLD_CORR
  state="$home/state"
  export FM_PENDING_REPLY_NOW=1999
  fm_pending_reply_tick "$state"
  fm_pending_reply_tick "$state"
  [ "$(phase_of "$state" "$corr")" = awaiting_report ] \
    || fail "a hold younger than the bound must stay awaiting_report, got $(phase_of "$state" "$corr")"
  [ "$(held_lines "$state" "$corr")" = 0 ] || fail "nothing may be escalated before the bound"
  [ ! -s "$HOLD_HOOK_LOG" ] || fail "a held record must never be reposted"
  [ "$(fm_pending_reply_hold_escalate_secs)" = 1000 ] || fail "the bound must be configurable"
  unset FM_PENDING_REPLY_HOLD_ESCALATE_SECS
  [ "$(fm_pending_reply_hold_escalate_secs)" = 86400 ] || fail "the default bound must be 24 hours"
  for FM_PENDING_REPLY_HOLD_ESCALATE_SECS in nonsense off 0; do
    [ "$(fm_pending_reply_hold_escalate_secs)" = 86400 ] \
      || fail "bound $FM_PENDING_REPLY_HOLD_ESCALATE_SECS must fall back to the default"
  done
  pass "a wait-no-turns hold younger than the bound changes nothing"
)

test_hold_bound_escalates_once_and_survives_restart() (
  local home corr state open again
  hold_fixture hold-old 1000
  home=$HOLD_HOME
  corr=$HOLD_CORR
  state="$home/state"
  export FM_PENDING_REPLY_NOW=2000
  fm_pending_reply_tick "$state"
  [ "$(phase_of "$state" "$corr")" = escalated ] \
    || fail "a hold past the bound must escalate, got $(phase_of "$state" "$corr")"
  [ "$(held_lines "$state" "$corr")" = 1 ] || fail "expected exactly one held escalation line"
  [ -z "$(fm_pending_reply_get "$(fm_pending_reply_path "$state" "$corr")" recovery_attempted_epoch)" ] \
    || fail "the held record must not have been reposted"
  [ ! -s "$HOLD_HOOK_LOG" ] || fail "the escalation replaces the repost"
  open=$(status_open_decisions "$state/hibit.status" | cut -f1 | grep "^pending-reply-$corr\$" || true)
  [ "$open" = "pending-reply-$corr" ] || fail "the escalation must open a durable keyed decision"
  ! _fm_is_pending_reply_escalation "pending-reply-$corr" "pending-reply-held: task=hibit" \
    || fail "a held escalation is a declared wait and must not count as a waking escalation"
  # Polls after the escalation, and a restarted watcher, add nothing.
  export FM_PENDING_REPLY_NOW=9000
  fm_pending_reply_tick "$state"
  fm_pending_reply_tick "$state"
  # The single quotes keep the restarted shell's own expansions.
  # shellcheck disable=SC2016
  again=$(env FM_PENDING_REPLY_NOW=99999 FM_PENDING_REPLY_HOLD_ESCALATE_SECS=1000 \
    FM_CONFIG_OVERRIDE="$FM_CONFIG_OVERRIDE" FM_PENDING_REPLY_SEND_HOOK=hold_hook HOLD_HOOK_LOG="$HOLD_HOOK_LOG" \
    bash -c '. "$1"; fm_pending_reply_tick "$2"; fm_pending_reply_get "$(fm_pending_reply_path "$2" "$3")" phase' _ \
    "$ROOT/bin/fm-pending-reply-lib.sh" "$state" "$corr")
  [ "$again" = escalated ] || fail "a restarted watcher must find the record still escalated, got $again"
  [ "$(held_lines "$state" "$corr")" = 1 ] || fail "a restart must not escalate again"
  [ ! -s "$HOLD_HOOK_LOG" ] || fail "no repost may follow the escalation"
  pass "a hold past the bound escalates exactly once and a restart does not repeat it"
)

# A held line only says the mate holds its own open decision past the bound, so it
# wakes nobody, yet it stays a keyed open decision that closes on the correlated
# report. The other three escalation kinds still wake.
test_held_line_is_non_waking_but_stays_an_open_decision() (
  local home state corr status record needs kind rc key
  hold_fixture hold-nonwaking 1000
  home=$HOLD_HOME
  corr=$HOLD_CORR
  state="$home/state"
  export FM_PENDING_REPLY_NOW=2000
  fm_pending_reply_tick "$state"
  [ "$(held_lines "$state" "$corr")" = 1 ] || fail "precondition: one held line"
  status="$TMP_ROOT/held-only.status"
  grep "pending-reply-held: task=hibit pending-reply-id=$corr " "$state/hibit.status" > "$status"
  rc=0
  status_span_first_actionable_record "$status" 0 record needs || rc=$?
  [ "$rc" = 1 ] || fail "a held line must produce no wake event, got rc=$rc record=$record"
  [ "$needs" = 0 ] || fail "a held line must not flag a waking decision, got $needs"
  [ "$(status_open_decisions "$status" | cut -f1)" = "pending-reply-$corr" ] \
    || fail "a held line must stay in the open decisions"
  printf 'working [at=1]: answered corr=%s\n' "$corr" >> "$state/hibit.status"
  fm_pending_reply_tick "$state"
  [ -z "$(status_open_decisions "$state/hibit.status" | cut -f1 | grep "^pending-reply-$corr\$" || true)" ] \
    || fail "the correlated report must close the held decision"
  for kind in missed delivery-unknown recovery-delivery-failed recovery-delivery-unknown; do
    key="pending-reply-k$kind"
    status="$TMP_ROOT/kind-$kind.status"
    printf 'blocked [key=%s] [at=1]: pending-reply-%s: task=hibit pending-reply-id=k%s request=x\n' \
      "$key" "$kind" "$kind" > "$status"
    rc=0
    status_span_first_actionable_record "$status" 0 record needs || rc=$?
    [ "$rc" = 0 ] && [ "$needs" = 1 ] || fail "a $kind line must still wake (rc=$rc needs=$needs)"
  done
  pass "a held line wakes nobody yet stays an open decision; the other kinds still wake"
)

test_hold_escalation_closes_when_the_report_arrives() (
  local home corr state open
  hold_fixture hold-close 1000
  home=$HOLD_HOME
  corr=$HOLD_CORR
  state="$home/state"
  export FM_PENDING_REPLY_NOW=2000
  fm_pending_reply_tick "$state"
  printf 'working [at=1]: answered corr=%s\n' "$corr" >> "$state/hibit.status"
  fm_pending_reply_tick "$state"
  [ "$(phase_of "$state" "$corr")" = resolved ] || fail "a late correlated report must still resolve the record"
  open=$(status_open_decisions "$state/hibit.status" | cut -f1 | grep "^pending-reply-$corr\$" || true)
  [ -z "$open" ] || fail "resolving must close the held decision"
  pass "a held escalation closes through the ordinary resolve when the report finally arrives"
)

# The hold is for a mate that is actually waiting. A mate that still carries an
# open decision but has reported later work is reposted once after the grace.
test_working_mate_with_open_decisions_gets_the_repost() (
  local home state corr
  hold_fixture hold-working 1000
  home=$HOLD_HOME
  corr=$HOLD_CORR
  state="$home/state"
  printf 'working [at=1]: back on the build\n' >> "$state/hibit.status"
  export FM_PENDING_REPLY_NOW=1200
  fm_pending_reply_tick "$state"
  [ "$(wc -l < "$HOLD_HOOK_LOG" | tr -d ' ')" = 1 ] \
    || fail "a working mate with open decisions must get the repost, got: $(cat "$HOLD_HOOK_LOG")"
  [ "$(held_lines "$state" "$corr")" = 0 ] || fail "a working mate must not be held-escalated"
  pass "a mate with open decisions but a later working line is reposted after the grace"
)

# A latest paused, captain-held or open keyed needs-decision event holds the
# repost, and the record escalates once as held after the bound.
test_waiting_mate_is_held_and_escalates_once() (
  local home state corr line n=0
  for line in 'paused [at=1]: waiting on the MacBook' \
    "${FM_CLASSIFY_CAPTAIN_HELD_VERB:-captain-held} [at=1]: awaiting the captain" \
    'needs-decision [key=later-ask]: merge or wait?'; do
    n=$((n + 1))
    hold_fixture "hold-waiting-$n" 1000
    home=$HOLD_HOME
    corr=$HOLD_CORR
    state="$home/state"
    printf 'working [at=1]: busy\n%s\n' "$line" >> "$state/hibit.status"
    export FM_PENDING_REPLY_NOW=1200
    fm_pending_reply_tick "$state"
    [ ! -s "$HOLD_HOOK_LOG" ] || fail "a waiting mate ($line) must not be reposted"
    [ "$(phase_of "$state" "$corr")" = awaiting_report ] || fail "a waiting mate ($line) must stay held"
    export FM_PENDING_REPLY_NOW=2000
    fm_pending_reply_tick "$state"
    fm_pending_reply_tick "$state"
    [ "$(phase_of "$state" "$corr")" = escalated ] || fail "a waiting mate ($line) must escalate past the bound"
    [ "$(held_lines "$state" "$corr")" = 1 ] || fail "expected exactly one held escalation for ($line)"
    [ ! -s "$HOLD_HOOK_LOG" ] || fail "the held escalation replaces the repost ($line)"
  done
  pass "a paused, captain-held or open keyed-decision mate is held and escalates once as held"
)

# A held escalation is written into the mate's own log. It must not end the
# wait it reports, or the mate's next record past the bound gets the repost.
test_one_held_escalation_keeps_the_next_record_held() (
  local home state corr second
  hold_fixture hold-two 1000
  home=$HOLD_HOME
  corr=$HOLD_CORR
  state="$home/state"
  second=$(fm_pending_reply_create "$home" "$state" hibit "second ask")
  fm_pending_reply_mark_delivered "$state" "$second"
  fm_pending_reply_observe_busy "$state" "$second" busy
  fm_pending_reply_observe_busy "$state" "$second" idle
  export FM_PENDING_REPLY_NOW=2000
  fm_pending_reply_tick "$state"
  fm_pending_reply_tick "$state"
  [ ! -s "$HOLD_HOOK_LOG" ] || fail "a mate still waiting must not be reposted, got: $(cat "$HOLD_HOOK_LOG")"
  [ "$(phase_of "$state" "$corr")" = escalated ] || fail "the first record must escalate as held"
  [ "$(phase_of "$state" "$second")" = escalated ] || fail "the second record must escalate as held too"
  [ "$(held_lines "$state" "$corr")" = 1 ] || fail "expected one held escalation for the first record"
  [ "$(held_lines "$state" "$second")" = 1 ] || fail "expected one held escalation for the second record"
  pass "one record's held escalation does not end the wait that holds the next one"
)

# Make the fold's <suffix> temp file unwritable: a directory in its place fails
# the open, a link to /dev/full fails the write the way a full disk does.
block_fold_file() {  # <status-file> <suffix> <dir|full>
  local target
  target="$(_fm_open_decisions_cursor_path "$1").$2.$$"
  case "$3" in
    dir) mkdir "$target" ;;
    full) ln -s /dev/full "$target" ;;
  esac
}

hold_with_blocked_fold_file() (  # <name> <suffix> <dir|full>
  local home corr state
  hold_fixture "$1" 1000000
  home=$HOLD_HOME
  corr=$HOLD_CORR
  state="$home/state"
  block_fold_file "$state/hibit.status" "$2" "$3"
  export FM_PENDING_REPLY_NOW=2000
  fm_pending_reply_tick "$state"
  [ ! -f "$(_fm_open_decisions_cursor_path "$state/hibit.status")" ] \
    || fail "the fixture must leave the open-decision cursor unwritten ($2, $3)"
  [ "$(phase_of "$state" "$corr")" = awaiting_report ] \
    || fail "a held mate must stay held when the fold cannot write its $2 file ($3), got $(phase_of "$state" "$corr")"
  [ ! -s "$HOLD_HOOK_LOG" ] || fail "an unwritable $2 file ($3) must not let the recovery repost through"
)

test_hold_survives_an_unwritable_open_decision_cursor() (
  hold_with_blocked_fold_file hold-ro-cursor tmp dir || exit 1
  hold_with_blocked_fold_file hold-ro-span read dir || exit 1
  if [ -c /dev/full ]; then
    hold_with_blocked_fold_file hold-full-cursor tmp full || exit 1
    hold_with_blocked_fold_file hold-full-span read full || exit 1
  fi
  pass "a wait-no-turns hold still holds when the open-decision fold cannot write its files"
)

# The drain's fleet scan keeps the fold's own answer: a span it cannot stage
# still lists the decision the cursor already trusted.
test_drain_scan_keeps_the_trusted_set_when_the_span_cannot_be_written() (
  local home state listed
  home=$(setup_parent drain-span)
  state="$home/state"
  printf 'needs-decision [key=captain-ask]: merge or wait?\n' >> "$state/hibit.status"
  scan_open_decisions_incremental "$state" >/dev/null
  printf 'working: still going\n' >> "$state/hibit.status"
  block_fold_file "$state/hibit.status" read dir
  listed=$(scan_open_decisions_incremental "$state" 2>/dev/null | cut -f1,2)
  [ "$listed" = "$(printf 'hibit\tcaptain-ask')" ] \
    || fail "the drain scan must still list the trusted decision, got: $listed"
  [ "$(status_own_open_decisions "$state/hibit.status" | cut -f1)" = captain-ask ] \
    || fail "the held answer must still see the decision"
  pass "the drain scan lists the trusted set when the fold cannot stage its span"
)

test_hold_bound_without_the_flag_or_the_hold_does_not_escalate() (
  local home corr state
  hold_fixture hold-noflag 1000
  home=$HOLD_HOME
  corr=$HOLD_CORR
  state="$home/state"
  export FM_PENDING_REPLY_NOW=2000
  # The mate answers its own decision: the ordinary repost runs, no hold escalation.
  printf 'resolved [key=captain-ask]: answered: wait\n' >> "$state/hibit.status"
  fm_pending_reply_tick "$state"
  [ "$(held_lines "$state" "$corr")" = 0 ] || fail "a record that is no longer held must not take the hold escalation"
  [ "$(phase_of "$state" "$corr")" = recovery_sent ] || fail "the ordinary repost must run, got $(phase_of "$state" "$corr")"
  pass "only a record the hold actually keeps back takes the hold escalation"
)

test_summary_keeps_accents_and_caps_by_character() {
  local out long cap_chars loc
  out=$(fm_pending_reply_summarize "não faça a correção")
  [ "$out" = "não faça a correção" ] || fail "accented summary must survive unchanged, got '$out'"
  out=$(fm_pending_reply_summarize "$(printf 'a\001b\033c\177d\tnão\r\nfaça')")
  [ "$out" = "abcd não  faça" ] || fail "control characters must be removed and whitespace flattened, got '$out'"
  long=$(printf 'ç%.0s' $(seq 1 130))
  for loc in C "" en_US.UTF-8; do
    out=$(LC_ALL=${loc:-C} fm_pending_reply_summarize "$long")
    cap_chars=$(printf '%s' "$out" | LC_ALL=C tr -d '\200-\277' | LC_ALL=C wc -c | tr -d ' ')
    [ "$cap_chars" = 120 ] || fail "capped accented text must hold 120 characters under locale '${loc:-C}', got $cap_chars"
    printf '%s' "$out" | iconv -f UTF-8 -t UTF-8 >/dev/null 2>&1 \
      || fail "capped accented text must stay valid UTF-8 under locale '${loc:-C}'"
    [ "$out" = "$(printf 'ç%.0s' $(seq 1 117))..." ] || fail "capped text must be 117 characters plus an ellipsis under locale '${loc:-C}'"
  done
  out=$(fm_pending_reply_summarize "$(printf 'x%.0s' $(seq 1 120))")
  [ "${#out}" = 120 ] || fail "a 120-character summary must not be capped, got ${#out}"
  pass "the summary keeps accented letters, drops control characters, and caps by character"
}

# --- child result on a correlated reply ---------------------------------------
# A routed request can be answered while the child task behind it is unfinished,
# so the parent reads the child's fm-crew-state verdict, never the reply's verb.

make_child_stubs() {  # <dir> -> fakebin with a tmux that lists the mate's windows
  local fb="$1/fakebin"
  mkdir -p "$fb"
  cat > "$fb/tmux" <<'SH'
#!/usr/bin/env bash
case "${1:-}" in
  list-windows) sed -n 's/^window=[^:]*://p' "${FM_STATE_OVERRIDE:-${FM_HOME:?}/state}"/*.meta 2>/dev/null ;;
  display-message) printf '%%1\n' ;;
  capture-pane) printf 'all quiet\n> \n' ;;
esac
exit 0
SH
  chmod +x "$fb/tmux"
  printf '%s\n' "$fb"
}

# A child task in <mate-home> whose log ends with <log-line>, working or idle.
make_child() {  # <mate-home> <id> <kind> <busy|idle> <log-line>
  local mate=$1 id=$2 kind=$3 busy=$4 log=$5 wt gen
  wt="$mate/wt-$id"
  mkdir -p "$wt"
  if [ "$kind" = ship ]; then
    git -C "$wt" init -q
    git -C "$wt" commit -q --allow-empty -m init
    git -C "$wt" update-ref refs/remotes/origin/main "$(git -C "$wt" rev-parse HEAD)"
  fi
  printf 'window=fm:fm-%s\nworktree=%s\nkind=%s\nmode=direct-PR\nharness=claude\n' \
    "$id" "$wt" "$kind" > "$mate/state/$id.meta"
  printf '%s\n' "$log" > "$mate/state/$id.status"
  gen=$("$ROOT/bin/fm-busy-event.sh" arm "$mate/state" "$id")
  if [ "$busy" = busy ]; then
    "$ROOT/bin/fm-busy-event.sh" apply "$mate/state" "$id" busy --gen "$gen" \
      --source claude-hook --event user-prompt-submit
  else
    "$ROOT/bin/fm-busy-event.sh" apply "$mate/state" "$id" idle --gen "$gen" \
      --source claude-hook --event stop
  fi
}

# The child result fields of a resolved record, as "<id> <state> <overall>".
recorded_child_result() {  # <state> <corr>
  local rec
  rec=$(fm_pending_reply_path "$1" "$2")
  [ "$(fm_pending_reply_get "$rec" phase)" = resolved ] || fail "request $2 did not resolve"
  printf '%s %s %s' "$(fm_pending_reply_get "$rec" reply_child_id)" \
    "$(fm_pending_reply_get "$rec" reply_child_state)" \
    "$(fm_pending_reply_get "$rec" reply_overall)"
}

# Answer a marked request through the helper and print the recorded child
# result. <task> is a child id or empty; <doc> is a document pointer or empty.
received_result() {  # <fakebin> <mate-home> <parent-home> <mate-id> <task> <doc>
  local fb=$1 mate=$2 home=$3 mate_id=$4 task=$5 doc=$6 corr
  local -a flags=() tail=()
  mkdir -p "$home/config" "$mate/config"
  touch "$home/config/reply-child-state" "$mate/config/reply-child-state"
  [ -z "$task" ] || flags+=(--task "$task")
  [ -z "$doc" ] || { flags+=(--doc); tail+=("$doc"); }
  corr=$(FM_PENDING_REPLY_NOW=9300 fm_pending_reply_create "$home" "$home/state" "$mate_id" "how far is the repacking")
  FM_PENDING_REPLY_NOW=9300 fm_pending_reply_mark_delivered "$home/state" "$corr"
  PATH="$fb:$PATH" FM_HOME="$mate" "$REPORT" "${flags[@]}" "done" "$corr" \
    "${tail[@]}" "narrow fix done" > /dev/null || fail "helper report failed"
  FM_PENDING_REPLY_NOW=9300 fm_pending_reply_try_resolve "$home/state" "$corr" || fail "helper report should resolve the request"
  recorded_child_result "$home/state" "$corr"
}

test_unfinished_child_is_not_reported_finished() {
  local home mate fb out
  fm_git_identity fmtest fmtest@example.invalid
  home=$(setup_parent child-open)
  mate=$(bind_local_mate "$home" kid)
  fb=$(make_child_stubs "$mate")
  make_child "$mate" repack scout busy 'done: spinner fix done; broader repacking work remains unfinished'
  out=$(received_result "$fb" "$mate" "$home" kid repack "")
  [ "$out" = "repack working unfinished" ] \
    || fail "a done reply for a working child must record it unfinished: $out"
  make_child "$mate" nopr ship idle 'done: spinner fix done'
  git -C "$mate/wt-nopr" commit -q --allow-empty -m 'unpublished work'
  out=$(received_result "$fb" "$mate" "$home" kid nopr "")
  [ "$out" = "nopr blocked unfinished" ] \
    || fail "a ship whose commit is not delivered must record blocked and unfinished: $out"
  pass "a done reply for a still-running child or an undelivered ship records unfinished"
}

test_finished_child_reads_finished() {
  local home mate fb out
  fm_git_identity fmtest fmtest@example.invalid
  home=$(setup_parent child-done)
  mate=$(bind_local_mate "$home" kid)
  fb=$(make_child_stubs "$mate")
  make_child "$mate" scoutdone scout idle 'done: report written'
  out=$(received_result "$fb" "$mate" "$home" kid scoutdone "")
  [ "$out" = "scoutdone done finished" ] \
    || fail "a completed scout must record done and finished: $out"
  make_child "$mate" shipready ship idle 'done: ready for merge'
  out=$(received_result "$fb" "$mate" "$home" kid shipready data/x/report.md)
  [ "$out" = "shipready done finished" ] \
    || fail "a ready ship must record done and finished through the document form: $out"
  pass "a completed scout and a ready ship record finished through the document form too"
}

test_missing_child_result_reads_unknown() {
  local home mate fb out
  home=$(setup_parent child-missing)
  mate=$(bind_local_mate "$home" kid)
  fb=$(make_child_stubs "$mate")
  make_child "$mate" scoutdone scout idle 'done: report written'
  out=$(received_result "$fb" "$mate" "$home" kid "" "")
  [ "$out" = "- unknown unknown" ] \
    || fail "a reply without a child must resolve and record unknown, not finished: $out"
  out=$(tail -1 "$home/state/kid.status" | sed -E 's/ \[at=[0-9]+\]//; s/corr=[0-9a-f]{16}/corr=X/')
  [ "$out" = "done [corr=X]: narrow fix done (via-helper)" ] \
    || fail "an opted-in helper line without --task must carry no marker: $out"
  out=$(received_result "$fb" "$mate" "$home" kid no-such-child "")
  [ "$out" = "no-such-child unknown unknown" ] \
    || fail "a child with no record must record unknown and never finished: $out"
  out=$(received_result "$fb" "$mate" "$home" kid ./scoutdone "")
  [ "$out" = "- unknown unknown" ] \
    || fail "a path-shaped id must not read the real child and record finished: $out"
  pass "a reply with no child result, an unreadable one, or a path-shaped id records unknown"
}

test_routine_resolution_appends_no_parent_line() {
  local home mate fb status
  fm_git_identity fmtest fmtest@example.invalid
  home=$(setup_parent routine-no-note)
  mate=$(bind_local_mate "$home" kid)
  fb=$(make_child_stubs "$mate")
  make_child "$mate" repack scout busy 'working: repacking panels'
  received_result "$fb" "$mate" "$home" kid repack "" >/dev/null
  status="$home/state/kid.status"
  [ "$(wc -l < "$status")" -eq 1 ] \
    || fail "a routine resolution must leave only the mate's reply on the parent channel: $(cat "$status")"
  assert_grep 'done [corr=' "$status" \
    "the mate's own reply must stay the parent channel's current line"
  assert_no_grep 'pending-reply-resolved:' "$status" \
    "a routine resolution must not append a bookkeeping note that reads as the mate's state"
  pass "a routine resolution records the child result without appending to the parent channel"
}

test_escalation_close_note_carries_child_result() {
  local home state mate fb corr status
  home=$(setup_parent escalation-child-result)
  state="$home/state"
  mate=$(bind_local_mate "$home" kid)
  mkdir -p "$home/config" "$mate/config"
  touch "$home/config/reply-child-state" "$mate/config/reply-child-state"
  fb=$(make_child_stubs "$mate")
  make_child "$mate" repack scout busy 'working: repacking panels'
  export FM_PENDING_REPLY_SEND_HOOK='true'
  corr=$(FM_PENDING_REPLY_NOW=9500 fm_pending_reply_create "$home" "$state" "kid" "how far is the repacking")
  FM_PENDING_REPLY_NOW=9500 fm_pending_reply_mark_delivered "$state" "$corr"
  FM_PENDING_REPLY_NOW=9500 fm_pending_reply_mark_turn_completed "$state" "$corr" request
  FM_PENDING_REPLY_NOW=9500 fm_pending_reply_send_recovery "$state" "$corr" || fail "recovery send failed"
  FM_PENDING_REPLY_NOW=9500 fm_pending_reply_mark_turn_completed "$state" "$corr" recovery
  FM_PENDING_REPLY_NOW=9500 fm_pending_reply_maybe_escalate "$state" "$corr" || fail "missed-report escalation should fire"
  status="$state/kid.status"
  grep -Fq 'pending-reply-missed' "$status" || fail "escalation did not open a missed-report decision"
  PATH="$fb:$PATH" FM_HOME="$mate" "$REPORT" --task repack "done" "$corr" "narrow fix done" > /dev/null \
    || fail "helper report failed"
  FM_PENDING_REPLY_NOW=9500 fm_pending_reply_try_resolve "$state" "$corr" || fail "late helper reply should resolve the request"
  [ "$(grep -Fc "resolved [key=pending-reply-$corr]" "$status")" -eq 1 ] \
    || fail "resolution did not close the escalation decision once: $(cat "$status")"
  [ "$(grep -Fc "pending-reply-resolved: task=kid pending-reply-id=$corr via=helper child=repack child-state=working overall=unfinished" "$status")" -eq 1 ] \
    || fail "the escalation close note must carry the working child's unfinished result: $(cat "$status")"
  pass "an escalation closed by a helper reply records the child and its unfinished verdict in the close note"
}

test_hand_written_reply_and_forged_note_read_unknown() {
  local home state corr out
  home=$(setup_parent child-forged)
  mkdir -p "$home/config"
  touch "$home/config/reply-child-state"
  state="$home/state"
  corr=$(FM_PENDING_REPLY_NOW=9400 fm_pending_reply_create "$home" "$state" "kid" "how far")
  FM_PENDING_REPLY_NOW=9400 fm_pending_reply_mark_delivered "$state" "$corr"
  printf 'done [corr=%s]: all finished (child=x child-state=done)\n' "$corr" >> "$state/kid.status"
  FM_PENDING_REPLY_NOW=9400 fm_pending_reply_try_resolve "$state" "$corr" || fail "hand-written report should resolve"
  out=$(recorded_child_result "$state" "$corr")
  [ "$out" = "- unknown unknown" ] \
    || fail "only the helper's trailing marker may supply a child result: $out"
  corr=$(FM_PENDING_REPLY_NOW=9400 fm_pending_reply_create "$home" "$state" "kid" "how far now")
  FM_PENDING_REPLY_NOW=9400 fm_pending_reply_mark_delivered "$state" "$corr"
  printf 'done [corr=%s]: all finished (via-helper child=- child-state=done)\n' "$corr" >> "$state/kid.status"
  FM_PENDING_REPLY_NOW=9400 fm_pending_reply_try_resolve "$state" "$corr" || fail "no-child marker line should resolve"
  out=$(recorded_child_result "$state" "$corr")
  [ "$out" = "- unknown unknown" ] \
    || fail "a marker with no child must not carry a verdict: $out"
  pass "a hand-written line quoting a child result, or a no-child marker with a verdict, records unknown"
}

test_child_results_are_off_by_default() {
  local home state mate setting corr rec out expected close
  for setting in none wait-no-turns fleet-ledger ready-after-green; do
    home=$(setup_parent "child-default-$setting")
    state="$home/state"
    mate=$(bind_local_mate "$home" kid)
    if [ "$setting" != none ]; then
      mkdir -p "$home/config" "$mate/config"
      touch "$home/config/$setting" "$mate/config/$setting"
    fi
    corr=$(fm_pending_reply_create "$home" "$state" kid question)
    rec=$(fm_pending_reply_path "$state" "$corr")
    assert_no_grep 'reply_child_' "$rec" "default creation added child fields ($setting)"
    assert_no_grep 'reply_overall=' "$rec" "default creation added an overall field ($setting)"
    fm_pending_reply_mark_delivered "$state" "$corr"
    out=$(FM_HOME="$mate" "$REPORT" 2>&1) && fail "empty helper invocation should fail"
    expected=$(printf 'Usage:\n  fm-secondmate-report.sh <verb> <corr_id> <note...>\n  fm-secondmate-report.sh --doc <verb> <corr_id> <doc-path> <note...>\n  fm-secondmate-report.sh --pr-return <GitHub PR URL> <one-line cause>\n  fm-secondmate-report.sh --line "<state> [tags]: <text>"\nExample (appends: done [corr=<id>]: audit clean (via-helper)):\n  fm-secondmate-report.sh done abcdef0123456789 "audit clean"')
    [ "$out" = "$expected" ] || fail "default usage changed ($setting): $out"
    out=$(FM_HOME="$mate" "$REPORT" --task repack "done" "$corr" answered 2>&1) \
      && fail "--task must not be accepted without opt-in"
    # The fork's helper also prints a rerun hint after the error line.
    [ "${out%%$'\n'*}" = "error: corr_id must be 16 hex characters (got 'repack')" ] \
      || fail "default argument parsing changed ($setting): $out"
    FM_HOME="$mate" "$REPORT" "done" "$corr" answered || fail "default helper failed"
    out=$(tail -1 "$state/kid.status" | sed -E 's/ \[at=[0-9]+\]//')
    [ "$out" = "done [corr=$corr]: answered (via-helper)" ] \
      || fail "default helper output changed ($setting): $out"
    FM_HOME="$mate" "$REPORT" --doc "done" "$corr" data/report.md answered || fail "default document helper failed"
    out=$(tail -1 "$state/kid.status" | sed -E 's/ \[at=[0-9]+\]//')
    [ "$out" = "done [corr=$corr]: answered (data/report.md via-helper)" ] \
      || fail "default document output changed ($setting): $out"
    FM_HOME="$mate" "$REPORT" --doc "done" "$corr" data/report.md || fail "default bare document helper failed"
    out=$(tail -1 "$state/kid.status" | sed -E 's/ \[at=[0-9]+\]//')
    [ "$out" = "done [corr=$corr]: data/report.md (via-helper)" ] \
      || fail "default bare document output changed ($setting): $out"
    fm_pending_reply_try_resolve "$state" "$corr" || fail "default reply did not resolve"
    assert_no_grep 'reply_child_' "$rec" "default resolution added child fields ($setting)"
    assert_no_grep 'reply_overall=' "$rec" "default resolution added an overall field ($setting)"

    corr=$(fm_pending_reply_create "$home" "$state" kid "late reply")
    fm_pending_reply_mark_delivered "$state" "$corr"
    fm_pending_reply_mark_turn_completed "$state" "$corr" request
    FM_PENDING_REPLY_SEND_HOOK=true fm_pending_reply_send_recovery "$state" "$corr" || fail "default recovery failed"
    fm_pending_reply_mark_turn_completed "$state" "$corr" recovery
    fm_pending_reply_maybe_escalate "$state" "$corr" || fail "default escalation failed"
    printf 'done [corr=%s]: answered (via-helper child=repack child-state=working)\n' "$corr" >> "$state/kid.status"
    fm_pending_reply_try_resolve "$state" "$corr" || fail "marked reply did not resolve with recording disabled"
    rec=$(fm_pending_reply_path "$state" "$corr")
    assert_no_grep 'reply_child_' "$rec" "default resolution recorded an opted-in sender ($setting)"
    close=$(tail -1 "$state/kid.status" | sed -E 's/ \[at=[0-9]+\]//')
    expected="resolved [key=pending-reply-$corr]: pending-reply-resolved: task=kid pending-reply-id=$corr via=helper"
    [ "$close" = "$expected" ] || fail "default escalation close changed ($setting): $close"
  done
  pass "unconfigured and existing-setting homes retain the original reply and record outputs"
}

test_new_id_falls_back_without_openssl() {
  local root fb base real_shasum real_sha256sum out rc
  root=$(fm_test_tmproot fm-pending-reply-new-id)
  real_shasum=$(command -v shasum 2>/dev/null || true)
  real_sha256sum=$(command -v sha256sum 2>/dev/null || true)
  [ -n "$real_shasum$real_sha256sum" ] \
    || fail "the pending-reply id fallback test needs shasum or sha256sum on the host"
  # One curated PATH that resolves everything the helper needs except the three
  # tools it probes for, so a probe sees them as absent even on a host that
  # installs them; each case then adds back only the hashing tool under test.
  base=$(fm_test_base_path_sans "$PATH" openssl shasum sha256sum)
  PATH="$base" command -v openssl >/dev/null 2>&1 \
    && fail "the curated PATH still resolves openssl"

  # Only sha256sum available: the shasum probe misses and sha256sum supplies it.
  fb="$root/sha256sum-only"
  mkdir -p "$fb"
  if [ -n "$real_sha256sum" ]; then
    ln -s "$real_sha256sum" "$fb/sha256sum"
  else
    printf '#!/bin/sh\nexec %s -a 256\n' "$real_shasum" > "$fb/sha256sum"
    chmod +x "$fb/sha256sum"
  fi
  out=$(PATH="$fb:$base" fm_pending_reply_new_id); rc=$?
  [ "$rc" -eq 0 ] || fail "the sha256sum-only fallback must not fail, got exit $rc"
  printf '%s' "$out" | grep -qE '^[0-9a-f]{16}$' \
    || fail "the sha256sum-only fallback must yield 16 lowercase hex chars, got '$out'"

  # Only shasum available: the helper prefers it over sha256sum.
  fb="$root/shasum-only"
  mkdir -p "$fb"
  if [ -n "$real_shasum" ]; then
    ln -s "$real_shasum" "$fb/shasum"
  else
    printf '#!/bin/sh\nexec %s\n' "$real_sha256sum" > "$fb/shasum"
    chmod +x "$fb/shasum"
  fi
  out=$(PATH="$fb:$base" fm_pending_reply_new_id); rc=$?
  [ "$rc" -eq 0 ] || fail "the shasum-only fallback must not fail, got exit $rc"
  printf '%s' "$out" | grep -qE '^[0-9a-f]{16}$' \
    || fail "the shasum-only fallback must yield 16 lowercase hex chars, got '$out'"

  # Neither tool: no id is produced, and that is a clean empty result rather
  # than an unbound-variable failure of the unset locals.
  fb="$root/neither"
  mkdir -p "$fb"
  out=$(PATH="$fb:$base" fm_pending_reply_new_id); rc=$?
  [ "$rc" -eq 0 ] || fail "the no-hasher case must not fail, got exit $rc"
  [ -z "$out" ] || fail "the no-hasher case must print nothing, got '$out'"

  pass "the correlation id falls back to an available hasher without openssl"
}

# --- run --------------------------------------------------------------------

test_child_results_are_off_by_default
test_normal_correlated_reply_resolves_once
test_completed_turn_no_report_triggers_one_recovery
test_recovery_waits_while_the_mate_has_an_open_decision
test_recovery_sends_during_an_open_decision_without_the_flag
test_recovery_grace_measures_from_turn_completion
test_recovery_fresh_status_read_resolves_before_firing
test_partial_resolve_write_blocks_firing
test_escalation_grace_measures_from_recovery_turn_completion
test_escalation_reply_dependency_clears_once_the_reply_resolves
test_recovery_attempt_is_never_reinjected
test_recovery_reply_resolves_original
test_second_missed_turn_escalates_once_and_stays_durable
test_escalation_wakes_and_its_close_stays_quiet
test_escalation_publication_failure_retries
test_legacy_escalation_closes_default_decision
test_legacy_escalation_does_not_close_taken_default_decision
test_foreign_blocker_is_not_selected_as_escalation
test_concurrent_resolution_closes_escalation_once
test_concurrent_escalation_yields_to_late_reply
test_transport_success_is_not_reply_success
test_undelivered_records_are_scan_immutable
test_delivery_confirmation_fallback_reconciles
test_delivery_confirmation_serializes_with_reconciliation
test_unrelated_and_stale_corr_cannot_resolve
test_another_mates_echo_cannot_resolve
test_restart_preserves_expectation_and_parent_destination
test_wrong_home_detected_not_acknowledged
test_wrong_home_scan_reads_only_new_bytes
test_wrong_home_scan_handles_rotation_and_truncation
test_wrong_home_scan_holds_a_partial_last_line
test_wrong_home_scan_beats_between_logs
test_wrong_home_scan_cursor_removed_on_resolve
test_unmarked_captain_input_creates_no_expectation
test_fm_send_marked_secondmate_creates_pending_and_embeds_corr
test_document_pointer_resolves
test_helper_report_resolves
test_busy_idle_observation_via_backend_abstraction
test_unknown_backend_state_uses_capture_fallback
test_kimi_capture_fallback_uses_recorded_harness
test_tick_skips_terminal_and_reuses_target_observation
test_tick_checkpoints_once_per_selected_record
test_tick_leaves_settled_records_alone
test_correlations_reuse_only_for_matching_open_task
test_tick_end_to_end_missed_then_escalate
test_failed_send_discards_undelivered_expectation
test_remote_repost_waits_for_the_reply_channel
test_mirrored_remote_reply_never_triggers_a_repost
test_same_basename_self_home_corr_resolves_on_tick
test_same_basename_reply_resolves_after_recovery_failure
test_child_status_wrong_home_is_not_copied
test_mechanical_helper_writes_parent_channel
test_report_refuses_an_unmarked_commitment_until_the_retry
test_line_mode_checks_and_stamps_an_uncorrelated_line
test_helper_refusal_names_expected_corr
test_remote_parent_replies_is_not_wrong_home
test_local_parent_replies_is_wrong_home_evidence
test_escalated_undelivered_correlation_stays_retryable
test_same_kind_escalation_reopens_after_operator_close
test_tick_folds_each_log_once_however_many_records_are_open || exit 1
test_hold_bound_leaves_a_younger_hold_alone || exit 1
test_hold_bound_escalates_once_and_survives_restart || exit 1
test_held_line_is_non_waking_but_stays_an_open_decision || exit 1
test_hold_escalation_closes_when_the_report_arrives || exit 1
test_working_mate_with_open_decisions_gets_the_repost || exit 1
test_waiting_mate_is_held_and_escalates_once || exit 1
test_one_held_escalation_keeps_the_next_record_held || exit 1
test_hold_survives_an_unwritable_open_decision_cursor || exit 1
test_drain_scan_keeps_the_trusted_set_when_the_span_cannot_be_written || exit 1
test_hold_bound_without_the_flag_or_the_hold_does_not_escalate || exit 1

test_create_records_request_prs || exit 1
test_summary_keeps_accents_and_caps_by_character
test_unfinished_child_is_not_reported_finished
test_finished_child_reads_finished
test_missing_child_result_reads_unknown
test_routine_resolution_appends_no_parent_line
test_escalation_close_note_carries_child_result
test_hand_written_reply_and_forged_note_read_unknown
test_new_id_falls_back_without_openssl

printf 'ok - all pending-reply tests passed\n'
