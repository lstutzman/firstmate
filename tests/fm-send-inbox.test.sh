#!/usr/bin/env bash
# tests/fm-send-inbox.test.sh - fm-send's inbox data plane.
#
# An ordinary text steer to a task recorded in this home no longer types its
# payload: fm-send appends a durable sequenced record to state/<id>.inbox/ and
# rings one constant self-describing doorbell line, best-effort. These tests
# drive the real fm-send executable over a stubbed tmux and pin:
#   1. The payload is durably recorded and never typed; only the doorbell
#      crosses the terminal, and the send exits 0 at enqueue.
#      The doorbell names the inbox once and never grows with the home's depth.
#   2. Multi-line steers are legal and round-trip byte-exact.
#   3. A re-send enqueues a NEW sequence and still never retypes a payload,
#      so the terminal can never truncate, garble, or duplicate a steer.
#   4. The composer pre-check is advisory: visibly pending text skips the ring
#      with a notice, and the steer is still durably sent (exit 0).
#   5. A failed doorbell is still a sent steer (exit 0, record durable): the
#      watcher's re-ring ladder owns delivery from the record on. A
#      fire-and-forget record whose ring did not land is owed one retry ring.
#   6. Carve-outs keep the typed plane: a leading "/" (any harness), a leading
#      "$" to codex, an explicit backend target, and the --key path.
#   7. A marked secondmate steer carries its marker + corr token in the record
#      body, and the pending-reply expectation is marked delivered at enqueue.
#   8. Pending-reply bookkeeping failure after enqueue never reports a
#      retryable send failure that could duplicate the durable instruction.
#   9. An unwritable inbox is a real local failure: nonzero exit, nothing
#      typed, and a just-created pending-reply expectation is discarded.
#  10. An empty or whitespace-only text steer is refused before anything is
#      marked, recorded, or typed - on the marked secondmate path that means
#      no marker-only record and no pending-reply expectation.
#  11. A plain short steer is an inline steer: recorded already taken, rung with
#      its body after a constant prefix; 301 characters, a newline, a tab or an
#      escape keep the pointer doorbell; an inline ring that did not land falls
#      back to an unhandled record for the watcher's ladder.
#  12. A plain short steer is inline only to an agent the backend reports idle:
#      a busy agent queues typed input and reads an empty composer, so an
#      inline (born taken) record would be unreachable by the watcher's ladder
#      if that queued line were lost. A busy or unreadable agent, and one that
#      turns busy between the probe and the ring, keep the pointer doorbell and
#      an unhandled record.
# Every case below that passes a literal `$...` message quotes it on purpose
# (the point is sending an unexpanded `$` line), so SC2016 is disabled.
# shellcheck disable=SC2016
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=/dev/null
. "$ROOT/bin/fm-marker-lib.sh"

SEND="$ROOT/bin/fm-send.sh"

# A plain short steer is an inline steer (bin/fm-task-inbox-lib.sh); a second
# line keeps a message on the pointer-doorbell path these cases pin.
ptr() { printf '%s\n%s' "$1" "(pointer path)"; }

TMP_ROOT=$(fm_test_tmproot fm-send-inbox)
TMP_ROOT=$(cd "$TMP_ROOT" && pwd)

# Stub tmux: logs literal typed text to FM_SEND_LOG and lets the submit and
# composer paths reach clean verdicts. FM_FAKE_TMUX_COMPOSER=pending renders a
# composer visibly holding text; FM_FAKE_TMUX_SEND_FAIL=1 fails send-keys.
make_stubs() { # <dir> -> echoes fakebin dir
  local dir=$1 fb="$1/fakebin"
  mkdir -p "$fb"
  cat >"$fb/tmux" <<'SH'
#!/usr/bin/env bash
set -u
case "${1:-}" in
  send-keys)
    [ "${FM_FAKE_TMUX_SEND_FAIL:-0}" = 1 ] && exit 1
    # FM_FAKE_TMUX_FAIL_FIRST=<marker>: fail exactly the first send-keys call.
    if [ -n "${FM_FAKE_TMUX_FAIL_FIRST:-}" ] && [ ! -e "$FM_FAKE_TMUX_FAIL_FIRST" ]; then
      : > "$FM_FAKE_TMUX_FAIL_FIRST"
      exit 1
    fi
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
      printf '%s\n' "${1:-}" >> "$FM_SEND_LOG"
    fi
    exit 0 ;;
  display-message)
    for a in "$@"; do case "$a" in *cursor_y*) printf '1\n'; exit 0 ;; esac; done
    printf 'fakepane\n'; exit 0 ;;
  capture-pane)
    if [ "${FM_FAKE_TMUX_COMPOSER:-}" = pending ]; then
      printf '╭──────────────╮\n│ leftover txt │\n╰──────────────╯\n'
    else
      printf '╭────╮\n│    │\n╰────╯\n'
    fi
    exit 0 ;;
  list-windows) printf 'fm-t1\nwin\n'; exit 0 ;;
esac
exit 0
SH
  chmod +x "$fb/tmux"
  cat >"$fb/sleep" <<'SH'
#!/usr/bin/env bash
exit 0
SH
  chmod +x "$fb/sleep"
  printf '%s\n' "$fb"
}

setup_case() { # <name> [harness] -> echoes case dir with home/state + t1 meta
  local name=$1 harness=${2:-claude} dir
  dir="$TMP_ROOT/$name"
  mkdir -p "$dir/home/state"
  make_stubs "$dir" >/dev/null
  fm_write_meta "$dir/home/state/t1.meta" "window=sess:fm-t1" "kind=ship" "harness=$harness"
  printf '%s\n' "$dir"
}

run_send() { # <case-dir> <err-file> [env...] -- <fm-send args...>
  local dir=$1 err=$2
  shift 2
  local envs=()
  while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do
    envs+=("$1")
    shift
  done
  shift
  : >"$dir/send.log"
  env PATH="$dir/fakebin:$PATH" \
    FM_ROOT_OVERRIDE="$dir/home" FM_HOME="$dir/home" FM_SEND_LOG="$dir/send.log" \
    FM_SEND_SETTLE=0 ${envs[@]+"${envs[@]}"} \
    "$SEND" "$@" >/dev/null 2>"$err"
}

record_body() { # <record>
  bash -c '. "$1"; fm_task_inbox_body "$2"' _ "$ROOT/bin/fm-task-inbox-lib.sh" "$2"
}

test_text_steer_rides_inbox() {
  local dir err rc rec body typed
  dir=$(setup_case rides)
  err="$dir/send.err"
  run_send "$dir" "$err" -- t1 "$(ptr "please rebase onto main")"
  rc=$?
  expect_code 0 "$rc" "an inbox-plane steer should exit 0 at enqueue"
  rec="$dir/home/state/t1.inbox/001.msg"
  [ -f "$rec" ] || fail "the steer was not durably recorded at $rec"
  body=$(record_body _ "$rec")
  [ "$body" = "$(ptr "please rebase onto main")" ] || fail "the recorded body differs: $body"
  typed=$(cat "$dir/send.log")
  assert_contains "$typed" "Firstmate instruction waiting: list \"\$FM_TASK_INBOX\"/*.msg in your 't1.inbox' steering inbox" \
    "the doorbell should direct the worker to drain the inbox"
  case "$typed" in
  *"please rebase onto main"*) fail "the payload must never be typed:"$'\n'"$typed" ;;
  esac
  pass "fm-send inbox: the payload is recorded durably and only the doorbell is typed"
}

# A home nested deep must not lengthen the doorbell: a long line wraps past
# what a composer read can prove, so a Herdr submit reports it never reached
# the pane and every re-ring fails the same way.
test_deep_home_doorbell_stays_short() {
  local shallow deep home err rest typed shallow_typed found
  shallow=$(setup_case shallow-home)
  run_send "$shallow" "$shallow/send.err" -- t1 "$(ptr "please continue")" || fail "the shallow-home send failed"
  shallow_typed=$(cat "$shallow/send.log")
  deep="$TMP_ROOT/deep-home"
  home="$deep/one/two/three/four/five/six/seven/eight-secondmate-homes-nest-under-long-worktree-paths"
  mkdir -p "$home/state"
  make_stubs "$deep" >/dev/null
  fm_write_meta "$home/state/t1.meta" "window=sess:fm-t1" "kind=ship" "harness=claude"
  err="$deep/send.err"
  env PATH="$deep/fakebin:$PATH" \
    FM_ROOT_OVERRIDE="$home" FM_HOME="$home" FM_SEND_LOG="$deep/send.log" \
    FM_SEND_SETTLE=0 "$SEND" t1 "$(ptr "please continue")" >/dev/null 2>"$err" ||
    fail "the deep-home send failed: $(cat "$err")"
  [ -f "$home/state/t1.inbox/001.msg" ] || fail "the deep-home steer was not durably recorded"
  typed=$(cat "$deep/send.log")
  [ "$typed" = "$shallow_typed" ] ||
    fail "the doorbell should not depend on the home's depth:"$'\n'"shallow: $shallow_typed"$'\n'"deep:    $typed"
  [ "${#typed}" -le 200 ] || fail "the doorbell should stay under 200 characters, got ${#typed}: $typed"
  case "$typed" in
  *"$deep"* | *"$TMP_ROOT"*) fail "the doorbell should not carry the home's absolute path: $typed" ;;
  esac
  rest=${typed#*t1.inbox}
  [ "$rest" != "$typed" ] || fail "the doorbell should name the inbox: $typed"
  case "$rest" in
  *t1.inbox*) fail "the doorbell should name the inbox once: $typed" ;;
  esac
  found=$(cd / && FM_TASK_INBOX="$home/state/t1.inbox" bash -c 'ls "$FM_TASK_INBOX"/*.msg') ||
    fail "a shell with FM_TASK_INBOX exported could not list the deep inbox"
  [ "$found" = "$home/state/t1.inbox/001.msg" ] ||
    fail "the doorbell's list instruction did not resolve the deep inbox from an unrelated cwd: $found"
  (cd / && FM_TASK_INBOX="$home/state/t1.inbox" bash -c 'mv "$FM_TASK_INBOX"/001.msg "$FM_TASK_INBOX"/handled/') ||
    fail "the doorbell's mv instruction did not acknowledge through FM_TASK_INBOX"
  [ -f "$home/state/t1.inbox/handled/001.msg" ] || fail "the acknowledged record did not land in handled/"
  pass "fm-send inbox: a deep home rings the same short doorbell naming the inbox once"
}

# An inline steer (bin/fm-task-inbox-lib.sh): a plain short steer is recorded
# already taken and its doorbell carries the body.
test_inline_steer_is_recorded_taken_and_rung_with_its_body() {
  local dir rec body typed
  dir=$(setup_herdr_case inline)
  run_herdr_send "$dir" -- t1 "don't wait for CI; rebase onto main" || fail "an inline steer should exit 0"
  rec="$dir/home/state/t1.inbox/handled/001.msg"
  [ -f "$rec" ] || fail "the inline steer was not recorded already taken at $rec"
  [ ! -e "$dir/home/state/t1.inbox/001.msg" ] || fail "an inline steer must never be unhandled"
  body=$(record_body _ "$rec")
  [ "$body" = "don't wait for CI; rebase onto main" ] || fail "the recorded body differs: $body"
  typed=$(cat "$dir/herdr.log.submitted")
  [ "$typed" = ": 'Firstmate inline steer, already recorded and taken, no inbox read needed: don'\\''t wait for CI; rebase onto main'" ] \
    || fail "the inline doorbell should carry the quoted body after the constant prefix, got: $typed"
  [ "$("$ROOT/bin/fm-task-inbox.sh" take "$dir/home/state/t1.inbox")" = "inbox empty" ] \
    || fail "an inline steer must leave nothing for take"
  pass "fm-send inbox: a plain short steer to an idle agent is recorded taken and rung with its body"
}

# Eligibility edges at the send surface: exactly 300 printable characters is
# inline; 301, a newline, a tab, an escape and a fire-and-forget delivery keep
# the pointer doorbell and an unhandled record.
test_inline_eligibility_edges_at_the_send_surface() {
  local dir err long label msg
  long=$(printf 'a%.0s' $(seq 1 300))
  dir=$(setup_herdr_case edge-300)
  run_herdr_send "$dir" -- t1 "$long" || fail "a 300 character steer should send"
  [ -f "$dir/home/state/t1.inbox/handled/001.msg" ] || fail "exactly 300 characters should be inline"
  case "$(cat "$dir/herdr.log.submitted")" in *"$long'") ;; *) fail "the 300 character body was not rung inline" ;; esac
  for label in 301 newline tab escape; do
    case "$label" in
    301) msg="${long}a" ;;
    newline) msg=$'one\ntwo' ;;
    tab) msg=$'tab\there' ;;
    escape) msg=$'esc\033[0m' ;;
    esac
    dir=$(setup_herdr_case "edge-$label")
    run_herdr_send "$dir" -- t1 "$msg" || fail "a $label steer should send"
    [ -f "$dir/home/state/t1.inbox/001.msg" ] || fail "a $label steer must stay an unhandled pointer record"
    [ ! -e "$dir/home/state/t1.inbox/handled/001.msg" ] || fail "a $label steer must not be born taken"
    assert_contains "$(cat "$dir/herdr.log.submitted")" "Firstmate instruction waiting" "a $label steer should ring the pointer doorbell"
  done
  pass "fm-send inbox: inline holds at 300 characters; 301, newline, tab and escape keep the pointer doorbell"
}

# An inline steer is never in the ladder, so a ring that did not land is handed
# back to it: the record turns into an ordinary unhandled one the watcher owns.
test_inline_ring_that_does_not_land_falls_back_to_the_ladder() {
  local dir
  # The inline ring fails, the pointer ring lands: the record turns into an
  # ordinary unhandled one the watcher owns, rung once at once.
  dir=$(setup_herdr_case inline-fallback)
  run_herdr_send "$dir" FM_FAKE_HERDR_SEND_FAIL_FIRST="$dir/failed-once" -- t1 "steer past one lost ring" ||
    fail "a failed inline ring then landed pointer ring must not fail the send"
  [ -f "$dir/home/state/t1.inbox/001.msg" ] || fail "the fallback must leave an unhandled pointer record"
  [ ! -e "$dir/home/state/t1.inbox/handled/001.msg" ] || fail "the failed inline record stayed taken"
  grep -q '^inline=' "$dir/home/state/t1.inbox/001.msg" && fail "the fallback record kept its inline header"
  assert_contains "$(cat "$dir/herdr.log.submitted")" "Firstmate instruction waiting" \
    "the fallback should ring the pointer doorbell at once"
  case "$(cat "$dir/herdr.log.submitted")" in
  *"steer past one lost ring"*) fail "the fallback pointer ring must not carry the body" ;;
  esac
  assert_not_contains "$(cat "$dir/send.err")" "did not reach" "a landed pointer ring should leave no failed-ring notice"
  pass "fm-send inbox: an inline ring that did not land falls back to an unhandled pointer record"
}

# A stateful stub herdr: `pane send-text` fills the composer, Enter submits it
# (logged to $FM_HERDR_LOG.submitted) and empties it, as a busy Claude does when
# it queues the input; `agent get` reports $FM_FAKE_AGENT_STATUS.
make_herdr_stub() { # <dir>
  local fb="$1/fakebin"
  mkdir -p "$fb"
  cat >"$fb/herdr" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FM_HERDR_LOG"
C="$FM_HERDR_LOG.composer"
case "$*" in
  *"status --json"*) printf '{"server":{"running":true,"socket":""}}\n' ;;
  *"agent get"*)
    # FM_FAKE_AGENT_FLIP_AFTER_FIRST=<status>: the first read says idle, every
    # later one says <status>, as an agent that starts a turn mid-send does.
    st=${FM_FAKE_AGENT_STATUS:-idle}
    if [ -n "${FM_FAKE_AGENT_FLIP_AFTER_FIRST:-}" ]; then
      if [ -e "$FM_HERDR_LOG.flipped" ]; then st=$FM_FAKE_AGENT_FLIP_AFTER_FIRST; else : > "$FM_HERDR_LOG.flipped"; st=idle; fi
    fi
    printf '{"result":{"agent":{"agent_status":"%s","agent":"claude"}}}\n' "$st" ;;
  *"pane get"*) printf '{"result":{"pane":{"foreground_cwd":"/x","agent_status":"%s"}}}\n' "${FM_FAKE_AGENT_STATUS:-idle}" ;;
  *"pane read"*) printf '\n────────────────────────────────────────\n❯ %s\n────────────────────────────────────────\n  ⏵⏵ bypass permissions on (shift+tab to cycle)\n' "$(cat "$C" 2>/dev/null)" ;;
  *"pane send-text"*)
    # FM_FAKE_HERDR_SEND_FAIL_FIRST=<marker>: fail exactly the first send-text.
    if [ -n "${FM_FAKE_HERDR_SEND_FAIL_FIRST:-}" ] && [ ! -e "$FM_FAKE_HERDR_SEND_FAIL_FIRST" ]; then
      : > "$FM_FAKE_HERDR_SEND_FAIL_FIRST"; exit 1
    fi
    shift 3; printf '%s' "$1" > "$C" ;;
  *"pane send-keys"*)
    case "$*" in
      *ctrl+u*) : > "$C" ;;
      *enter*) { cat "$C"; printf '\n'; } >> "$FM_HERDR_LOG.submitted"; : > "$C" ;;
    esac ;;
  *) printf '{"result":{}}\n' ;;
esac
exit 0
SH
  chmod +x "$fb/herdr"
}

setup_herdr_case() { # <name> -> echoes case dir with home/state + a herdr-backed t1 meta
  local dir="$TMP_ROOT/$1"
  mkdir -p "$dir/home/state"
  make_herdr_stub "$dir"
  : >"$dir/herdr.log"
  fm_write_meta "$dir/home/state/t1.meta" "window=lab:w1:p1" "endpoint_task_id=t1" "kind=ship" \
    "harness=claude" "backend=herdr" "herdr_session=lab" "herdr_workspace_id=w1" \
    "herdr_tab_id=w1:t1" "herdr_pane_id=w1:p1"
  printf '%s\n' "$dir"
}

run_herdr_send() { # <case-dir> [env...] -- <fm-send args...>; the typed doorbells land in herdr.log.submitted
  local dir=$1
  shift
  local envs=()
  while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do
    envs+=("$1")
    shift
  done
  shift
  env PATH="$dir/fakebin:$PATH" FM_ROOT_OVERRIDE="$dir/home" FM_HOME="$dir/home" \
    FM_HERDR_LOG="$dir/herdr.log" FM_SEND_SETTLE=0 ${envs[@]+"${envs[@]}"} \
    "$SEND" "$@" >/dev/null 2>"$dir/send.err"
}

# A busy agent queues what is typed into it and reads an empty composer, so the
# ring cannot tell a queued doorbell from a delivered one; an inline record is
# born taken and no ladder re-rings it. A plain short steer therefore goes
# inline only to an agent the backend reports idle.
test_inline_steer_needs_a_proven_idle_agent() {
  local dir rec status
  # Only an agent the backend reports idle gets an inline record; a busy agent,
  # an unreadable one (tmux has no busy read) and one that turns busy between
  # fm-send's probe and its ring all take the pointer path.
  for status in working flip; do
    dir=$(setup_herdr_case "inline-$status")
    if [ "$status" = flip ]; then
      run_herdr_send "$dir" FM_FAKE_AGENT_FLIP_AFTER_FIRST=working -- t1 "steer to an agent that turns busy" ||
        fail "a steer to a flipping agent should send"
    else
      run_herdr_send "$dir" FM_FAKE_AGENT_STATUS=working -- t1 "steer to a $status agent" ||
        fail "a steer to a $status agent should send"
    fi
    rec="$dir/home/state/t1.inbox/001.msg"
    [ -f "$rec" ] || fail "a steer to a $status agent must stay an unhandled record the ladder owns"
    [ ! -e "$dir/home/state/t1.inbox/handled/001.msg" ] || fail "a steer to a $status agent was born taken"
    grep -q '^inline=' "$rec" && fail "a steer to a $status agent kept its inline header"
    assert_contains "$(cat "$dir/herdr.log.submitted")" "Firstmate instruction waiting" \
      "a $status agent should be rung with the pointer doorbell"
    case "$(cat "$dir/herdr.log.submitted")" in
    *"steer to a"*) fail "the body must not ride the doorbell of a $status agent" ;;
    esac
  done
  dir=$(setup_case inline-unknown)
  run_send "$dir" "$dir/send.err" -- t1 "steer to an unreadable agent" || fail "a steer to an unreadable agent should send"
  [ -f "$dir/home/state/t1.inbox/001.msg" ] || fail "a steer to an agent with no busy read must stay an unhandled record"
  [ ! -e "$dir/home/state/t1.inbox/handled/001.msg" ] || fail "a steer to an agent with no busy read was born taken"
  assert_contains "$(cat "$dir/send.log")" "Firstmate instruction waiting" "an unreadable agent should be rung with the pointer doorbell"
  pass "fm-send inbox: a plain short steer goes inline only to a proven idle agent, otherwise to an unhandled pointer record"
}

test_multiline_steer_is_legal() {
  local dir err rc body
  dir=$(setup_case multiline)
  err="$dir/send.err"
  run_send "$dir" "$err" -- t1 $'first line\nsecond line\nthird: with punctuation'
  rc=$?
  expect_code 0 "$rc" "a multi-line steer should succeed"
  body=$(record_body _ "$dir/home/state/t1.inbox/001.msg")
  [ "$body" = $'first line\nsecond line\nthird: with punctuation' ] ||
    fail "the multi-line body did not round-trip:"$'\n'"$body"
  case "$(cat "$dir/send.log")" in
  *"second line"*) fail "a payload line leaked onto the typed channel" ;;
  esac
  pass "fm-send inbox: newlines are legal and the terminal can no longer truncate a steer"
}

test_resend_enqueues_new_sequence() {
  local dir err doorbells typed
  dir=$(setup_case resend)
  err="$dir/send.err"
  run_send "$dir" "$err" -- t1 "$(ptr "check the CI result")" || fail "first send failed"
  run_send "$dir" "$err" -- t1 "$(ptr "check the CI result")" || fail "second send failed"
  [ -f "$dir/home/state/t1.inbox/001.msg" ] && [ -f "$dir/home/state/t1.inbox/002.msg" ] ||
    fail "a re-send should enqueue a new sequence:"$'\n'"$(ls "$dir/home/state/t1.inbox")"
  doorbells=$(grep -cF 'Firstmate instruction waiting' "$dir/send.log" || true)
  [ "$doorbells" = 1 ] || fail "each send rings once (the log is truncated per send), got $doorbells"
  typed=$(cat "$dir/send.log")
  assert_contains "$typed" "numeric order" \
    "a newer record's doorbell should preserve inbox sequence ordering"
  case "$typed" in
  *"check the CI result"*) fail "a re-send typed the payload" ;;
  esac
  pass "fm-send inbox: a re-send is a new durable record, never a retyped payload"
}

test_pending_composer_skips_ring_advisorily() {
  local dir err rc
  dir=$(setup_case pendingskip)
  err="$dir/send.err"
  run_send "$dir" "$err" FM_FAKE_TMUX_COMPOSER=pending -- t1 "steer past a stuck composer"
  rc=$?
  expect_code 0 "$rc" "a skipped ring is still a sent steer"
  [ -f "$dir/home/state/t1.inbox/001.msg" ] || fail "the steer was not recorded"
  [ ! -s "$dir/send.log" ] || fail "a visibly pending composer should skip the ring:"$'\n'"$(cat "$dir/send.log")"
  assert_contains "$(cat "$err")" "watcher will re-ring" \
    "the skip notice should point at the re-ring"
  pass "fm-send inbox: a visibly pending composer skips the ring, and the steer stays durably sent"
}

test_failed_ring_is_still_sent() {
  local dir err rc
  dir=$(setup_case ringfail)
  err="$dir/send.err"
  run_send "$dir" "$err" FM_FAKE_TMUX_SEND_FAIL=1 -- t1 "steer into a dead pane"
  rc=$?
  expect_code 0 "$rc" "a failed doorbell must not fail the send"
  [ -f "$dir/home/state/t1.inbox/001.msg" ] || fail "the steer was not recorded"
  assert_contains "$(cat "$err")" "watcher will re-ring" \
    "the failed-ring notice should point at the re-ring"
  pass "fm-send inbox: a failed doorbell is still a durably sent steer"
}

# Contract: a fire-and-forget record stays outside the re-ring ladder, so a
# ring that did not land at enqueue is owed exactly one retry by the watcher.
test_fire_and_forget_unlanded_ring_owes_one_retry() {
  local dir err rc
  dir=$(setup_case faf-retry)
  mkdir -p "$dir/home/config"
  : > "$dir/home/config/wait-no-turns"
  err="$dir/send.err"
  # The stub lists only window fm-t1, so the secondmate takes it over.
  rm -f "$dir/home/state/t1.meta"
  fm_write_secondmate_meta "$dir/home/state/domain.meta" "$dir/home" "sess:fm-t1" alpha claude
  run_send "$dir" "$err" FM_FAKE_TMUX_COMPOSER=pending -- \
    fm-domain --fire-and-forget 0123456789abcdef "reconcile your books"; rc=$?
  expect_code 0 "$rc" "a skipped fire-and-forget ring is still a sent steer"
  [ "$(cat "$dir/home/state/domain.inbox/.retry-ring" 2>/dev/null)" = 001.msg ] \
    || fail "a skipped fire-and-forget ring did not owe its one retry"
  assert_contains "$(cat "$err")" "the watcher will ring it once more" \
    "the skip notice should promise exactly one retry"

  run_send "$dir" "$err" -- fm-domain --fire-and-forget 1123456789abcdef "reconcile again"; rc=$?
  expect_code 0 "$rc" "a rung fire-and-forget steer should succeed"
  [ "$(cat "$dir/home/state/domain.inbox/.retry-ring" 2>/dev/null)" = 001.msg ] \
    || fail "a ring that landed must not owe a retry for its own record"

  dir=$(setup_case ordinary-no-retry)
  err="$dir/send.err"
  run_send "$dir" "$err" FM_FAKE_TMUX_COMPOSER=pending -- t1 "ordinary steer"
  [ ! -e "$dir/home/state/t1.inbox/.retry-ring" ] \
    || fail "an ordinary record rides the ladder and must not owe a separate retry"
  pass "fm-send inbox: a fire-and-forget ring that did not land owes one retry ring"
}

# Without the flag a skipped fire-and-forget ring is not owed a retry.
test_fire_and_forget_retry_stays_off_without_the_flag() {
  local dir err rc
  dir=$(setup_case faf-retry-off)
  err="$dir/send.err"
  [ ! -e "$dir/home/config/wait-no-turns" ]
  rm -f "$dir/home/state/t1.meta"
  fm_write_secondmate_meta "$dir/home/state/domain.meta" "$dir/home" "sess:fm-t1" alpha claude
  run_send "$dir" "$err" FM_FAKE_TMUX_COMPOSER=pending -- \
    fm-domain --fire-and-forget 0123456789abcdef "reconcile your books"; rc=$?
  expect_code 0 "$rc" "a skipped fire-and-forget ring is still a sent steer"
  [ ! -e "$dir/home/state/domain.inbox/.retry-ring" ] \
    || fail "an absent flag still owed a fire-and-forget retry"
  assert_contains "$(cat "$err")" "the watcher will re-ring" \
    "an absent flag should keep the ordinary re-ring notice"
  pass "fm-send inbox: without config/wait-no-turns a fire-and-forget ring is not retried"
}

test_harness_invocations_stay_typed() {
  local dir err typed
  # A slash command must reach the harness's own parser, on any harness.
  dir=$(setup_case slash)
  err="$dir/send.err"
  run_send "$dir" "$err" -- t1 "/no-mistakes" || fail "a slash send should succeed"
  typed=$(cat "$dir/send.log")
  assert_contains "$typed" "/no-mistakes" "the slash command should be typed literally"
  [ ! -d "$dir/home/state/t1.inbox" ] || fail "a slash command must not be routed to the inbox"
  # A codex `$<skill>` invocation likewise stays typed.
  dir=$(setup_case codexskill codex)
  err="$dir/send.err"
  run_send "$dir" "$err" -- t1 '$no-mistakes' || fail "a codex \$skill send should succeed"
  assert_contains "$(cat "$dir/send.log")" '$no-mistakes' "the codex \$skill should be typed literally"
  [ ! -d "$dir/home/state/t1.inbox" ] || fail "a codex \$skill must not be routed to the inbox"
  # The same `$` message to a non-codex harness is plain text: inbox plane.
  dir=$(setup_case dollartext claude)
  err="$dir/send.err"
  run_send "$dir" "$err" -- t1 '$5/month is cheap' || fail "a claude \$-text send should succeed"
  [ -f "$dir/home/state/t1.inbox/001.msg" ] || fail "a non-codex \$-message should ride the inbox"
  assert_contains "$(cat "$dir/send.log")" "Firstmate instruction waiting" \
    "a non-codex \$-message should ring the pointer doorbell"
  pass "fm-send planes: slash and codex \$skill invocations stay typed; plain \$-text rides the inbox"
}

test_explicit_target_stays_typed() {
  local dir err
  dir=$(setup_case explicit)
  err="$dir/send.err"
  run_send "$dir" "$err" -- sess:win "hello there" || fail "an explicit-target send should succeed"
  assert_contains "$(cat "$dir/send.log")" "hello there" \
    "an explicit backend target should receive the literal text"
  [ -z "$(find "$dir/home/state" -maxdepth 1 -name '*.inbox' -print 2>/dev/null)" ] ||
    fail "an explicit target has no task record here and must not grow an inbox"
  pass "fm-send planes: an explicit backend target keeps the typed plane"
}

test_key_path_never_touches_inbox() {
  local dir err
  dir=$(setup_case keypath)
  err="$dir/send.err"
  run_send "$dir" "$err" -- t1 --key Enter || fail "a --key send should succeed"
  [ ! -d "$dir/home/state/t1.inbox" ] || fail "the --key path must never write an inbox record"
  pass "fm-send planes: the --key lifecycle path never touches the inbox"
}

test_secondmate_marker_and_enqueue_delivery() {
  local dir err body corr pr_rec delivered
  dir=$(setup_case secondmate)
  err="$dir/send.err"
  fm_write_secondmate_meta "$dir/home/state/domain.meta" "$dir/home" "sess:fm-domain"
  run_send "$dir" "$err" -- fm-domain "please summarize fleet health" ||
    fail "a secondmate steer should succeed"
  body=$(record_body _ "$dir/home/state/domain.inbox/001.msg")
  case "$body" in
  "$FM_FROMFIRST_MARK"corr=*) : ;;
  *) fail "the recorded body lost the from-firstmate marker/corr framing:"$'\n'"$body" ;;
  esac
  corr=$(printf '%s' "$body" | grep -oE 'corr=[a-f0-9]{16}' | head -1 | cut -d= -f2)
  [ -n "$corr" ] || fail "no corr token in the recorded body"
  pr_rec="$dir/home/state/pending-replies/$corr"
  [ -f "$pr_rec" ] || fail "no pending-reply expectation was recorded at $pr_rec"
  delivered=$(grep '^delivered_epoch=' "$pr_rec" | cut -d= -f2)
  [ -n "$delivered" ] || fail "enqueue IS delivery: delivered_epoch should be set at enqueue time:"$'\n'"$(cat "$pr_rec")"
  case "$(cat "$dir/send.log")" in
  *"summarize fleet health"*) fail "the marked payload was typed" ;;
  esac
  pass "fm-send inbox: a secondmate steer records marker+corr in the body and is delivered at enqueue"
}

test_notice_records_no_corr_and_no_pending_reply() {
  local dir err body n1 n2 recs
  dir=$(setup_case notice)
  err="$dir/send.err"
  fm_write_secondmate_meta "$dir/home/state/domain.meta" "$dir/home" "sess:fm-domain"
  run_send "$dir" "$err" -- fm-domain --notice "PR drain OFF: o/r has 0 eligible open PRs. No reply needed." ||
    fail "a notice send should succeed: $(cat "$err")"
  body=$(record_body _ "$dir/home/state/domain.inbox/001.msg")
  case "$body" in
  "$FM_FROMFIRST_MARK"delivery=*) : ;;
  *) fail "the notice record lost the marker/delivery framing:"$'\n'"$body" ;;
  esac
  case "$body" in
  *corr=*) fail "a notice record carries a corr mark:"$'\n'"$body" ;;
  esac
  assert_contains "$body" "No reply needed." "the notice body must be recorded"
  [ -z "$(find "$dir/home/state/pending-replies" -type f -not -name '.*' 2>/dev/null)" ] ||
    fail "a notice created a pending-reply record"
  # A second identical notice is a distinct record: the minted ids differ.
  run_send "$dir" "$err" -- fm-domain --notice "PR drain OFF: o/r has 0 eligible open PRs. No reply needed." ||
    fail "a second notice should succeed"
  recs=$(find "$dir/home/state/domain.inbox" -name '*.msg' | wc -l | tr -d ' ')
  [ "$recs" = 2 ] || fail "the second identical notice did not land as its own record ($recs)"
  n1=$(record_body _ "$dir/home/state/domain.inbox/001.msg" | grep -oE 'delivery=[a-f0-9]{16}')
  n2=$(record_body _ "$dir/home/state/domain.inbox/002.msg" | grep -oE 'delivery=[a-f0-9]{16}')
  [ -n "$n1" ] && [ "$n1" != "$n2" ] || fail "notice delivery ids were not distinct: $n1 / $n2"
  # An ordinary marked send still arms a reply expectation.
  run_send "$dir" "$err" -- fm-domain "ordinary steer" || fail "ordinary send failed"
  [ -n "$(find "$dir/home/state/pending-replies" -type f -not -name '.*' 2>/dev/null)" ] ||
    fail "an ordinary marked send no longer creates a pending-reply record"
  # --notice cannot accompany --fire-and-forget or --resolve-key.
  run_send "$dir" "$err" -- fm-domain --notice --fire-and-forget 0123456789abcdef "x" && fail "--notice with --fire-and-forget should refuse"
  run_send "$dir" "$err" -- fm-domain --notice --resolve-key k "x" && fail "--notice with --resolve-key should refuse"
  pass "fm-send inbox: --notice records no corr and no pending reply; an ordinary send still does"
}

test_post_enqueue_bookkeeping_failure_is_not_retryable() {
  local dir err rc rec body
  dir=$(setup_case bookkeeping-failure)
  err="$dir/send.err"
  fm_write_secondmate_meta "$dir/home/state/domain.meta" "$dir/home" "sess:fm-domain"
  cat >"$dir/fakebin/mv" <<'SH'
#!/usr/bin/env bash
set -u
source_arg=${@: -2:1}
target_arg=${@: -1}
if [ "${FM_FAIL_DELIVERY_CONFIRM:-0}" = 1 ] \
  && grep -q '^confirmed=' "$source_arg" 2>/dev/null; then
  # Simulate losing both the delivery commit and its prepared recovery marker.
  rm -f "$target_arg"
  exit 1
fi
exec /bin/mv "$@"
SH
  chmod +x "$dir/fakebin/mv"

  run_send "$dir" "$err" FM_FAIL_DELIVERY_CONFIRM=1 -- domain "durable once"
  rc=$?
  # The durable record IS the delivery: even with the commit AND its recovery
  # marker both lost, the steer was delivered, so fm-send must not signal a
  # status that invites a resend (a nonzero would make automated callers
  # enqueue the same instruction again under a new sequence). The degradation
  # surfaces as its own distinct do-not-resend condition instead.
  expect_code 0 "$rc" "a delivered steer must not report a resend-inviting failure over lost bookkeeping"
  rec="$dir/home/state/domain.inbox/001.msg"
  [ -f "$rec" ] || fail "bookkeeping failure test did not durably enqueue the steer"
  [ "$(find "$dir/home/state/domain.inbox" -maxdepth 1 -name '*.msg' | wc -l | tr -d ' ')" = 1 ] ||
    fail "the delivered steer was duplicated:"$'\n'"$(ls "$dir/home/state/domain.inbox")"
  body=$(record_body _ "$rec")
  case "$body" in
  "$FM_FROMFIRST_MARK"corr=*) : ;;
  *) fail "bookkeeping failure test lost the secondmate marker: $body" ;;
  esac
  assert_contains "$(cat "$err")" "reply-tracking-degraded" \
    "lost bookkeeping should surface as its own distinct degraded condition"
  assert_contains "$(cat "$err")" "do not resend" \
    "the degraded condition should give explicit do-not-resend guidance"
  assert_contains "$(cat "$err")" "durably recorded at" \
    "the degraded condition should name the already-delivered record"
  pass "fm-send inbox: lost reply bookkeeping never invites a resend, and the delivered steer is never duplicated"
}

test_delivery_lock_serializes_enqueue() {
  local dir err lock sender rc=0 waiting i=0
  dir=$(setup_case delivery-lock)
  err="$dir/send.err"
  waiting="$dir/delivery-lock-waiting"
  . "$ROOT/bin/fm-task-inbox-lib.sh"
  lock=$(fm_task_inbox_delivery_lock_path "$dir/home/state" t1)
  fm_task_inbox_lock_acquire "$lock" || fail "could not acquire the inbox delivery lock"
  cat > "$dir/fakebin/sleep" <<'SH'
#!/usr/bin/env bash
[ "${FM_TEST_DELIVERY_LOCK_WAITING:-}" = "" ] || : > "$FM_TEST_DELIVERY_LOCK_WAITING"
exec /bin/sleep "$@"
SH
  chmod +x "$dir/fakebin/sleep"
  run_send "$dir" "$err" FM_TASK_INBOX_LOCK_WAIT_SECS=10 FM_TEST_DELIVERY_LOCK_WAITING="$waiting" -- t1 "$(ptr "arrived during parking")" &
  sender=$!
  # Wait on the real condition: the marker appears, or the sender exits first.
  # The 30 s ceiling is only a hang guard; fm-send startup (fm-guard included)
  # can take seconds on a busy machine.
  while [ ! -e "$waiting" ] && kill -0 "$sender" 2>/dev/null && [ "$i" -lt 3000 ]; do
    /bin/sleep 0.01
    i=$((i + 1))
  done
  [ -e "$waiting" ] || {
    local why="still running after the 30 s ceiling"
    kill -0 "$sender" 2>/dev/null || why="exited before reaching the wait"
    fm_lock_release "$lock"
    wait "$sender" 2>/dev/null || true
    fail "fm-send did not reach the held delivery-lock wait ($why): $(cat "$err" 2>/dev/null)"
  }
  kill -0 "$sender" 2>/dev/null || fail "fm-send exited while the delivery lock was held"
  [ ! -e "$dir/home/state/t1.inbox/001.msg" ] || {
    fm_lock_release "$lock"
    wait "$sender" 2>/dev/null || true
    fail "fm-send wrote the instruction while parking held the delivery lock"
  }
  fm_lock_release "$lock"
  wait "$sender" || rc=$?
  [ "$rc" -eq 0 ] || fail "fm-send failed after the delivery lock cleared: $(cat "$err")"
  [ -f "$dir/home/state/t1.inbox/001.msg" ] || fail "fm-send did not enqueue after the delivery lock cleared"
  pass "fm-send waits for the inbox delivery lock before enqueueing an instruction"
}

test_meta_lock_contention_fails_bounded() {
  local dir err rc holder marker lock i
  dir=$(setup_case meta-lock)
  err="$dir/send.err"
  marker="$dir/meta-lock-held"
  lock="$dir/home/state/.meta-t1.lock"
  bash -c '
    . "$1"
    fm_lock_acquire_wait "$2"
    touch "$3"
    sleep 30
  ' _ "$ROOT/bin/fm-wake-lib.sh" "$lock" "$marker" &
  holder=$!
  i=0
  while [ ! -e "$marker" ] && [ "$i" -lt 100 ]; do
    sleep 0.05
    i=$((i + 1))
  done
  [ -e "$marker" ] || {
    kill "$holder" 2>/dev/null
    fail "the metadata lock holder did not start"
  }
  run_send "$dir" "$err" FM_TASK_INBOX_LOCK_WAIT_SECS=0 -- t1 "must not hang"
  rc=$?
  kill "$holder" 2>/dev/null
  wait "$holder" 2>/dev/null
  [ "$rc" -ne 0 ] || fail "metadata lock contention should fail after the bounded wait"
  [ ! -d "$dir/home/state/t1.inbox" ] || fail "a lock refusal must not enqueue a record"
  assert_contains "$(cat "$err")" "metadata could not be locked" \
    "the bounded metadata lock refusal should be explicit"
  pass "fm-send inbox: metadata lock contention fails bounded without enqueue"
}

test_unwritable_inbox_fails_loudly() {
  local dir err rc
  dir=$(setup_case unwritable)
  err="$dir/send.err"
  fm_write_secondmate_meta "$dir/home/state/domain.meta" "$dir/home" "sess:fm-domain"
  : >"$dir/home/state/domain.inbox" # a FILE where the inbox dir must go
  run_send "$dir" "$err" -- fm-domain "this cannot be recorded"
  rc=$?
  [ "$rc" -ne 0 ] || fail "an unwritable inbox must fail the send"
  assert_contains "$(cat "$err")" "inbox record could not be written" \
    "the failure should name the unwritable inbox"
  [ ! -s "$dir/send.log" ] || fail "a failed enqueue still typed something:"$'\n'"$(cat "$dir/send.log")"
  [ -z "$(find "$dir/home/state/pending-replies" -type f -not -name '.*' 2>/dev/null)" ] ||
    fail "a failed enqueue should discard the just-created pending-reply expectation"
  pass "fm-send inbox: an unwritable record is a loud local failure that leaves no false expectation"
}

test_lone_dash_body_reads_stdin() {
  local dir err rc body n
  # Piped multi-line stdin is the message, newlines kept, one trailing newline dropped.
  dir=$(setup_case dash-stdin)
  err="$dir/send.err"
  printf 'first\nsecond: line\n\nfourth\n' >"$dir/in.txt"
  run_send "$dir" "$err" -- t1 - <"$dir/in.txt"
  rc=$?
  expect_code 0 "$rc" "a lone '-' body with piped stdin should succeed"
  body=$(record_body _ "$dir/home/state/t1.inbox/001.msg")
  [ "$body" = $'first\nsecond: line\n\nfourth' ] ||
    fail "the stdin body did not round-trip:"$'\n'"$body"

  # The same body also works after an option.
  dir=$(setup_case dash-stdin-opt)
  err="$dir/send.err"
  fm_write_secondmate_meta "$dir/home/state/domain.meta" "$dir/home" "sess:fm-domain"
  run_send "$dir" "$err" -- fm-domain --notice - <<<'noticed text'
  expect_code 0 $? "a lone '-' after --notice to a secondmate should read stdin"
  body=$(record_body _ "$dir/home/state/domain.inbox/001.msg")
  assert_contains "$body" "noticed text" "the --notice stdin body should be recorded"

  # A tty stdin is refused and nothing is delivered.
  dir=$(setup_case dash-tty)
  err="$dir/send.err"
  : >"$dir/send.log"
  python3 - "$SEND" "$dir" "$err" <<'PY2'
import os, pty, subprocess, sys
send, d, err = sys.argv[1:4]
m, sl = pty.openpty()
env = dict(os.environ, PATH=d + "/fakebin:" + os.environ["PATH"], FM_ROOT_OVERRIDE=d + "/home",
           FM_HOME=d + "/home", FM_SEND_LOG=d + "/send.log", FM_SEND_SETTLE="0")
with open(err, "w") as e:
    rc = subprocess.run([send, "t1", "-"], stdin=sl, stdout=subprocess.DEVNULL, stderr=e, env=env).returncode
open(d + "/tty.rc", "w").write(str(rc))
PY2
  [ "$(cat "$dir/tty.rc")" != 0 ] || fail "a lone '-' with a tty stdin should refuse"
  assert_contains "$(cat "$err")" "stdin is a terminal" "the tty refusal should be explicit"
  [ ! -d "$dir/home/state/t1.inbox" ] || fail "a tty '-' still wrote an inbox record"
  [ ! -s "$dir/send.log" ] || fail "a tty '-' still typed something"

  # Empty and whitespace-only stdin are refused and nothing is delivered.
  for n in empty blank; do
    dir=$(setup_case "dash-$n")
    err="$dir/send.err"
    if [ "$n" = empty ]; then : >"$dir/in.txt"; else printf ' \n\t\n' >"$dir/in.txt"; fi
    run_send "$dir" "$err" -- t1 - <"$dir/in.txt"
    rc=$?
    [ "$rc" -ne 0 ] || fail "a lone '-' with $n stdin should refuse"
    assert_contains "$(cat "$err")" "stdin was empty" "the $n stdin refusal should be explicit"
    [ ! -d "$dir/home/state/t1.inbox" ] || fail "an $n stdin '-' still wrote an inbox record"
    [ ! -s "$dir/send.log" ] || fail "an $n stdin '-' still typed something"
  done

  # '-' among other words, and a plain body, stay literal; stdin is ignored.
  dir=$(setup_case dash-literal)
  err="$dir/send.err"
  run_send "$dir" "$err" -- t1 'a - b' <<<'ignored stdin'
  expect_code 0 $? "a body containing '-' should send"
  body=$(record_body _ "$dir/home/state/t1.inbox/001.msg")
  [ "$body" = 'a - b' ] || fail "a body containing '-' changed: $body"
  run_send "$dir" "$err" -- t1 - extra <<<'ignored stdin'
  expect_code 0 $? "'-' followed by more words should send literally"
  body=$(record_body _ "$dir/home/state/t1.inbox/002.msg")
  [ "$body" = '- extra' ] || fail "'- extra' changed: $body"
  pass "fm-send inbox: a lone '-' body reads stdin, refuses tty or empty stdin, and other bodies stay literal"
}

test_empty_message_refused() {
  local dir err rc
  # The lived defect: an empty marked secondmate steer used to deliver a
  # marker+corr record with no body and mint a pending-reply expectation the
  # parent could never see resolved.
  dir=$(setup_case empty-marked)
  err="$dir/send.err"
  fm_write_secondmate_meta "$dir/home/state/domain.meta" "$dir/home" "sess:fm-domain"
  run_send "$dir" "$err" -- fm-domain
  rc=$?
  [ "$rc" -ne 0 ] || fail "an empty secondmate steer should refuse"
  assert_contains "$(cat "$err")" "nonempty message" \
    "the empty-message refusal should be explicit"
  [ ! -d "$dir/home/state/domain.inbox" ] || fail "an empty steer still wrote an inbox record"
  [ -z "$(find "$dir/home/state/pending-replies" -type f -not -name '.*' 2>/dev/null)" ] ||
    fail "an empty steer still minted a pending-reply expectation"
  [ ! -s "$dir/send.log" ] || fail "an empty steer still typed something:"$'\n'"$(cat "$dir/send.log")"

  # An explicit empty-string argument is the same refusal.
  dir=$(setup_case empty-string-arg)
  err="$dir/send.err"
  run_send "$dir" "$err" -- t1 ""
  rc=$?
  [ "$rc" -ne 0 ] || fail "an explicit empty-string message should refuse"
  assert_contains "$(cat "$err")" "nonempty message" \
    "the empty-string refusal should be explicit"
  [ ! -d "$dir/home/state/t1.inbox" ] || fail "an empty-string steer still wrote an inbox record"

  # A whitespace-only message is equally contentless and refuses.
  dir=$(setup_case whitespace-only)
  err="$dir/send.err"
  run_send "$dir" "$err" -- t1 "   "
  rc=$?
  [ "$rc" -ne 0 ] || fail "a whitespace-only message should refuse"
  assert_contains "$(cat "$err")" "nonempty message" \
    "the whitespace-only refusal should be explicit"
  [ ! -d "$dir/home/state/t1.inbox" ] || fail "a whitespace-only steer still wrote an inbox record"

  # The --key lifecycle path is unaffected: it takes no text at all.
  dir=$(setup_case keypath-after-refusal)
  err="$dir/send.err"
  run_send "$dir" "$err" -- t1 --key Enter || fail "a --key send should still succeed"
  pass "fm-send: an empty or whitespace-only text steer refuses before marking, recording, or typing"
}

# A supervision warning from fm-guard prints before delivery and used to be
# the last thing fm-send said, so a caller read a delivered steer as refused
# and sent it again. A confirmed delivery now ends on a plain "delivered" line.
queue_wake() { # <case-dir>
  printf '%s\n' "1700000000	1	signal	task	signal: crewmate needs a decision" >"$1/home/state/.wake-queue"
}

combined_send() { # <case-dir> [env...] -- <fm-send args...>; sets combined_rc and combined_out
  local dir=$1
  shift
  local envs=()
  while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do
    envs+=("$1")
    shift
  done
  shift
  : >"$dir/send.log"
  combined_rc=0
  env PATH="$dir/fakebin:$PATH" \
    FM_ROOT_OVERRIDE="$dir/home" FM_HOME="$dir/home" FM_SEND_LOG="$dir/send.log" \
    FM_SEND_SETTLE=0 ${envs[@]+"${envs[@]}"} \
    "$SEND" "$@" >"$dir/combined.out" 2>&1 || combined_rc=$?
  combined_out=$(cat "$dir/combined.out")
}

test_delivered_line_ends_inbox_send_after_guard_warning() {
  local dir out last
  dir=$(setup_case delivered-inbox)
  queue_wake "$dir"
  combined_send "$dir" -- t1 "$(ptr "please rebase")"
  out=$combined_out
  expect_code 0 "$combined_rc" "the inbox steer should exit 0"
  assert_contains "$out" "queued wakes pending" "the guard warning should still print"
  last=$(printf '%s\n' "$out" | tail -n 1)
  [ "$last" = "fm-send: delivered to t1 as message 1; do not resend" ] ||
    fail "the last line should state the delivery, got: $last"
  pass "fm-send inbox: a guard warning is followed by a final delivered line"
}

test_delivered_line_survives_a_failed_ring() {
  local dir out last
  dir=$(setup_case delivered-ring-failed)
  combined_send "$dir" FM_FAKE_TMUX_SEND_FAIL=1 -- t1 "$(ptr "please rebase")"
  out=$combined_out
  expect_code 0 "$combined_rc" "a failed doorbell is still a sent steer"
  assert_contains "$out" "durably recorded" "the ring failure should still be reported"
  last=$(printf '%s\n' "$out" | tail -n 1)
  [ "$last" = "fm-send: delivered to t1 as message 1; do not resend" ] ||
    fail "the last line should state the delivery, got: $last"
  pass "fm-send inbox: a failed doorbell still ends on the delivered line"
}

test_delivered_line_ends_typed_send_after_guard_warning() {
  local dir out last
  dir=$(setup_case delivered-typed)
  queue_wake "$dir"
  combined_send "$dir" -- t1 "/status now"
  out=$combined_out
  expect_code 0 "$combined_rc" "the typed steer should exit 0"
  assert_contains "$out" "queued wakes pending" "the guard warning should still print"
  last=$(printf '%s\n' "$out" | tail -n 1)
  case "$last" in
  "fm-send: delivered to "*"; do not resend") ;;
  *) fail "the last line should state the delivery, got: $last" ;;
  esac
  pass "fm-send typed: a guard warning is followed by a final delivered line"
}

test_failed_send_prints_no_delivered_line() {
  local dir out
  dir=$(setup_case delivered-failed)
  queue_wake "$dir"
  combined_send "$dir" FM_FAKE_TMUX_SEND_FAIL=1 -- t1 "/status now"
  out=$combined_out
  [ "$combined_rc" -ne 0 ] || fail "a failed typed send should exit nonzero"
  assert_not_contains "$out" "delivered to" "a failed send must not claim delivery"
  pass "fm-send: a failed send prints no delivered line"
}

test_text_steer_rides_inbox
test_deep_home_doorbell_stays_short
test_inline_steer_is_recorded_taken_and_rung_with_its_body
test_inline_eligibility_edges_at_the_send_surface
test_inline_ring_that_does_not_land_falls_back_to_the_ladder
test_inline_steer_needs_a_proven_idle_agent
test_multiline_steer_is_legal
test_resend_enqueues_new_sequence
test_pending_composer_skips_ring_advisorily
test_failed_ring_is_still_sent
test_fire_and_forget_unlanded_ring_owes_one_retry
test_fire_and_forget_retry_stays_off_without_the_flag
test_harness_invocations_stay_typed
test_explicit_target_stays_typed
test_key_path_never_touches_inbox
test_secondmate_marker_and_enqueue_delivery
test_notice_records_no_corr_and_no_pending_reply
test_post_enqueue_bookkeeping_failure_is_not_retryable
test_meta_lock_contention_fails_bounded
test_delivery_lock_serializes_enqueue
test_unwritable_inbox_fails_loudly
test_empty_message_refused
test_lone_dash_body_reads_stdin
test_delivered_line_ends_inbox_send_after_guard_warning
test_delivered_line_survives_a_failed_ring
test_delivered_line_ends_typed_send_after_guard_warning
test_failed_send_prints_no_delivered_line
