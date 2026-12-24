#!/usr/bin/env bash
# Focused safety tests for bin/fm-herdr-session-cleanup.sh.
# Covers one exact cleanup, every title/journal/topology/agent/process refusal,
# locked revalidation races, focus refusal, read errors, and repeat idempotence.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-herdr-session-cleanup)
FM_TEST_CLEANUP_DIRS+=("$TMP_ROOT")
trap fm_test_cleanup EXIT

export FM_HOME="$TMP_ROOT/home"
export FM_STATE_OVERRIDE="$FM_HOME/state"
export FM_CONFIG_OVERRIDE="$FM_HOME/config"
mkdir -p "$FM_STATE_OVERRIDE" "$FM_CONFIG_OVERRIDE"
touch "$FM_CONFIG_OVERRIDE/herdr-presentation-spaces"
printf '%s\n' herdr > "$FM_CONFIG_OVERRIDE/backend"
FAKEBIN=$(fm_fakebin "$TMP_ROOT")
fm_fake_exit0 "$FAKEBIN" herdr
export PATH="$FAKEBIN:$PATH"
export FM_HERDR_SESSION_CLEANUP_SOURCE_ONLY=1
# shellcheck source=/dev/null
. "$ROOT/bin/fm-herdr-session-cleanup.sh"
unset FM_HERDR_SESSION_CLEANUP_SOURCE_ONLY

# The idle-shell proof now lives in the backend as
# fm_backend_herdr_pane_idle_shell_pid; prove it still reads Linux argv
# arrays (no argv0 field) and rejects malformed executable identities.
FAKE_PS="$TMP_ROOT/fake-ps"
cat > "$FAKE_PS" <<'SH'
#!/usr/bin/env bash
case "$*" in
  "-axo pid=,ppid=") printf '1 0\n67 1\n' ;;
  "-p 67 -o stat=") printf 'Ss\n' ;;
  *) exit 1 ;;
esac
SH
chmod +x "$FAKE_PS"
LINUX_PROCESS_INFO='{"result":{"type":"pane_process_info","process_info":{"pane_id":"w2:p1","shell_pid":67,"foreground_process_group_id":67,"foreground_processes":[{"argv":["/bin/sh"],"name":"sh","pid":67}]}}}'
argv_pid=$(
  # shellcheck disable=SC2329 # invoked indirectly by the idle-shell proof.
  fm_backend_herdr_cli() { printf '%s\n' "$LINUX_PROCESS_INFO"; }
  FM_HERDR_PS_BIN="$FAKE_PS" fm_backend_herdr_pane_idle_shell_pid test w2:p1
) || fail "Linux Herdr process argv array was not accepted"
[ "$argv_pid" = 67 ] || fail "idle-shell proof printed the wrong shell pid: $argv_pid"
if (
  # shellcheck disable=SC2329 # invoked indirectly by the idle-shell proof.
  fm_backend_herdr_cli() { printf '%s\n' '{"result":{"type":"pane_process_info","process_info":{"pane_id":"w2:p1","shell_pid":67,"foreground_process_group_id":67,"foreground_processes":[{"argv":[67],"name":"sh","pid":67}]}}}'; }
  FM_HERDR_PS_BIN="$FAKE_PS" FM_BACKEND_HERDR_IDLE_SHELL_PROOF_POLLS=1 \
    fm_backend_herdr_pane_idle_shell_pid test w2:p1
) >/dev/null 2>&1; then
  fail "non-string Herdr process argv was accepted"
fi
pass "process proof reads Linux Herdr argv arrays and rejects malformed executable identities"

TOKEN=AbCdEfGhIjKlMnOpQrStUv
ID=task
WS=w2
TAB=w2:t1
PANE=w2:p1
TITLE="└ task · p:$TOKEN"
FIXTURE_DIR="$TMP_ROOT/fixture"
LOCK_LOG="$TMP_ROOT/locks.log"
CLOSE_LOG="$TMP_ROOT/closes.log"
mkdir -p "$FIXTURE_DIR"

fm_backend_name() { printf herdr; }
fm_backend_herdr_session() { printf test; }
fm_backend_herdr_presentation_session_lock_path() { printf '%s/presentation.lock' "$TMP_ROOT"; }
fm_lock_try_acquire() {
  printf '%s\n' "$1" >> "$LOCK_LOG"
  mkdir "$1" 2>/dev/null
}
fm_lock_release() { rm -rf -- "$1"; }
fm_backend_herdr_pane_idle_shell_pid() { [ ! -e "$FIXTURE_DIR/process-unsafe" ] && printf '67\n'; }
# A registered agent's process view: agent (live), shell (stale registration).
fm_backend_herdr_pane_process_state() { cat "$FIXTURE_DIR/process-state" 2>/dev/null || printf unknown; }
fm_backend_herdr_projection_focus_snapshot() {
  [ ! -e "$FIXTURE_DIR/focus-unreadable" ] || return 1
  printf 'w1\t%s' "$(cat "$FIXTURE_DIR/active-tab")"
}

fixture_workspace_json() {
  local title=$1 tabs=$2 panes=$3 focused=false active=$TAB
  [ "$(cat "$FIXTURE_DIR/active-tab")" = "$TAB" ] && focused=true
  printf '{"workspace_id":"%s","label":"%s","focused":%s,"active_tab_id":"%s","tab_count":%s,"pane_count":%s}' \
    "$WS" "$title" "$focused" "$active" "$tabs" "$panes"
}

fixture_workspaces() {
  local title tabs panes
  title=$(cat "$FIXTURE_DIR/title")
  # A separate list-title lets a workspace list read an older label than the snapshot.
  [ -z "${FIXTURE_LIST:-}" ] || [ ! -e "$FIXTURE_DIR/list-title" ] || title=$(cat "$FIXTURE_DIR/list-title")
  tabs=$(cat "$FIXTURE_DIR/tabs")
  panes=$(cat "$FIXTURE_DIR/panes")
  printf '[{"workspace_id":"w1","label":"firstmate","focused":%s,"active_tab_id":"w1:t1","tab_count":1,"pane_count":1},' \
    "$( [ "$(cat "$FIXTURE_DIR/active-tab")" = w1:t1 ] && printf true || printf false )"
  fixture_workspace_json "$title" "$tabs" "$panes"
  if [ -e "$FIXTURE_DIR/duplicate-token" ]; then
    printf ',{"workspace_id":"w3","label":"└ copy · p:%s","focused":false,"active_tab_id":"w3:t1","tab_count":1,"pane_count":1}' "$TOKEN"
  fi
  printf ']'
}

fixture_tabs() {
  local count i
  count=$(cat "$FIXTURE_DIR/tabs")
  printf '['
  i=1
  while [ "$i" -le "$count" ]; do
    [ "$i" -eq 1 ] || printf ','
    printf '{"tab_id":"%s:t%s","workspace_id":"%s","focused":false,"label":"fm-task"}' "$WS" "$i" "$WS"
    i=$((i + 1))
  done
  printf ']'
}

fixture_panes() {
  local count i
  count=$(cat "$FIXTURE_DIR/panes")
  printf '['
  i=1
  while [ "$i" -le "$count" ]; do
    [ "$i" -eq 1 ] || printf ','
    printf '{"pane_id":"%s:p%s","tab_id":"%s:t%s","workspace_id":"%s","agent_status":"unknown"}' \
      "$WS" "$i" "$WS" "$i" "$WS"
    i=$((i + 1))
  done
  printf ']'
}

fm_backend_herdr_cli() {
  local _session=$1 first=${2:-} second=${3:-} title tabs panes
  shift
  [ ! -e "$FIXTURE_DIR/error-${first}-${second}" ] || return 1
  if [ -e "$FIXTURE_DIR/closed" ]; then
    case "$first $second" in
      "pane get") printf '%s\n' '{"error":{"code":"pane_not_found"}}' >&2; return 1 ;;
      "workspace list") printf '%s\n' '{"result":{"workspaces":[{"workspace_id":"w1","label":"firstmate","focused":true,"active_tab_id":"w1:t1","tab_count":1,"pane_count":1}]}}'; return 0 ;;
    esac
  fi
  if [ -e "$FIXTURE_DIR/race" ] && [ -e "$FIXTURE_DIR/snapshotted" ] && [ "$first $second" = "workspace list" ]; then
    printf '%s\n' '{"result":{"workspaces":[{"workspace_id":"w1","label":"firstmate","focused":true,"active_tab_id":"w1:t1","tab_count":1,"pane_count":1},{"workspace_id":"w2","label":"renamed","focused":false,"active_tab_id":"w2:t1","tab_count":1,"pane_count":1}]}}'
    return 0
  fi
  title=$(cat "$FIXTURE_DIR/title")
  tabs=$(cat "$FIXTURE_DIR/tabs")
  panes=$(cat "$FIXTURE_DIR/panes")
  case "$first $second" in
    "workspace list")
      printf '{"result":{"workspaces":'; FIXTURE_LIST=1 fixture_workspaces; printf '}}\n'
      ;;
    "workspace get")
      printf '{"result":{"workspace":'; fixture_workspace_json "$title" "$tabs" "$panes"; printf '}}\n'
      ;;
    "tab list")
      printf '{"result":{"tabs":'; fixture_tabs; printf '}}\n'
      ;;
    "pane list")
      printf '{"result":{"panes":'; fixture_panes; printf '}}\n'
      ;;
    "pane get")
      printf '{"result":{"pane":{"pane_id":"%s","tab_id":"%s","workspace_id":"%s"}}}\n' "$PANE" "$TAB" "$WS"
      ;;
    "agent get")
      case "$(cat "$FIXTURE_DIR/agent")" in
        absent) printf '%s\n' '{"error":{"code":"agent_not_found"}}' >&2; return 1 ;;
        live) printf '%s\n' '{"result":{"agent":{"agent_status":"idle"}}}' ;;
        unknown) printf '%s\n' '{"error":{"code":"internal_error"}}' >&2; return 1 ;;
      esac
      ;;
    "api snapshot")
      : > "$FIXTURE_DIR/snapshotted"
      if [ -e "$FIXTURE_DIR/journal-race" ]; then
        write_v1 fm-task
      fi
      printf '{"result":{"snapshot":{"focused_workspace_id":"w1","focused_tab_id":"%s","focused_pane_id":"w1:p1","workspaces":' "$(cat "$FIXTURE_DIR/active-tab")"
      fixture_workspaces
      printf ',"tabs":'; fixture_tabs
      printf ',"panes":'; fixture_panes
      printf '}}}\n'
      ;;
    "session list")
      printf '%s\n' '{"sessions":[{"name":"test","running":true,"socket_path":"/tmp/fake.sock"}]}'
      ;;
    "pane close")
      : > "$FIXTURE_DIR/closed"
      ;;
    *) return 1 ;;
  esac
}

fm_backend_herdr_projection_close_pane_focus_preserving() {
  [ ! -e "$FIXTURE_DIR/focus-refuse" ] || return 1
  case "${3:-}" in no-agent|stale-agent) ;; *) return 1 ;; esac
  printf '%s\n' "$*" >> "$CLOSE_LOG"
  : > "$FIXTURE_DIR/closed"
}

write_v1() { # <id> [token]
  local id=$1 token=${2:-$TOKEN}
  {
    printf 'version=1\n'
    printf 'task_id=%s\n' "$id"
    printf 'projection_id=%s\n' "$token"
  } > "$FM_STATE_OVERRIDE/$id.herdr-presentation"
}

write_v2() { # <home> <workspace> <tab> <pane>
  local home=$1 workspace=$2 tab=$3 pane=$4
  {
    printf 'version=2\n'
    printf 'task_id=%s\n' "$ID"
    printf 'projection_id=%s\n' "$TOKEN"
    printf 'home=%s\n' "$home"
    printf 'session=test\nworkspace_id=%s\ntab_id=%s\npane_id=%s\n' "$workspace" "$tab" "$pane"
    printf 'parent_workspace_id=w1\nparent_label=firstmate\nworkspace_label=%s\ntask_label=fm-%s\n' "$TITLE" "$ID"
  } > "$FM_STATE_OVERRIDE/$ID.herdr-presentation"
}

write_cross_home_v2() {
  mkdir -p "$TMP_ROOT/other-home"
  write_v2 "$TMP_ROOT/other-home" "$WS" "$TAB" "$PANE"
}

reset_fixture() {
  rm -rf "$FIXTURE_DIR" "$TMP_ROOT"/*.lock "${FM_STATE_OVERRIDE:?}/"* "${FM_STATE_OVERRIDE:?}/".*.lock
  mkdir -p "$FIXTURE_DIR"
  : > "$LOCK_LOG"; : > "$CLOSE_LOG"
  printf '%s\n' "$TITLE" > "$FIXTURE_DIR/title"
  printf '1\n' > "$FIXTURE_DIR/tabs"
  printf '1\n' > "$FIXTURE_DIR/panes"
  printf 'w1:t1\n' > "$FIXTURE_DIR/active-tab"
  printf 'absent\n' > "$FIXTURE_DIR/agent"
  write_v1 "$ID"
}

assert_preserved() { # <case>
  local name=$1 had_journal=0
  [ -f "$FM_STATE_OVERRIDE/$ID.herdr-presentation" ] && had_journal=1
  fm_herdr_session_cleanup >/dev/null 2>&1
  if [ "$had_journal" -eq 1 ]; then
    [ -f "$FM_STATE_OVERRIDE/$ID.herdr-presentation" ] || fail "$name retired the journal"
  fi
  [ ! -s "$CLOSE_LOG" ] || fail "$name closed the pane"
  pass "$name preserves the candidate"
}

reset_fixture
fm_herdr_session_cleanup >/dev/null 2>&1
[ ! -e "$FM_STATE_OVERRIDE/$ID.herdr-presentation" ] || fail "positive cleanup kept the journal"
[ "$(wc -l < "$CLOSE_LOG" | tr -d ' ')" = 1 ] || fail "positive cleanup did not close exactly once"
[ "$(sed -n '1p' "$LOCK_LOG")" = "$FM_STATE_OVERRIDE/.spawn-$ID.lock" ] || fail "task lock was not acquired first"
[ "$(sed -n '2p' "$LOCK_LOG")" = "$TMP_ROOT/presentation.lock" ] || fail "presentation lock was not acquired second"
pass "exact stale projection closes one exact pane under task then presentation locks"
fm_herdr_session_cleanup >/dev/null 2>&1
[ "$(wc -l < "$CLOSE_LOG" | tr -d ' ')" = 1 ] || fail "repeat cleanup closed again"
pass "successful cleanup is idempotent on repeat"

reset_fixture; printf '%s\n' '└ malformed p:AbCdEfGhIjKlMnOpQrStUv' > "$FIXTURE_DIR/title"; assert_preserved "malformed title"
reset_fixture; printf '%s\n' '└ missing-token' > "$FIXTURE_DIR/title"; assert_preserved "missing token"
reset_fixture; printf 'version=1\ntask_id=%s\nprojection_id=short\n' "$ID" > "$FM_STATE_OVERRIDE/$ID.herdr-presentation"; assert_preserved "malformed journal"
reset_fixture; : > "$FIXTURE_DIR/duplicate-token"; assert_preserved "duplicate token"
reset_fixture; printf '%s\n' "└ task · p:$TOKEN p:$TOKEN" > "$FIXTURE_DIR/title"; assert_preserved "duplicate title token"
reset_fixture; rm -f "$FM_STATE_OVERRIDE/$ID.herdr-presentation"; assert_preserved "zero journal match"
reset_fixture; write_v1 fm-task; assert_preserved "multiple journal matches"
reset_fixture; : > "$FIXTURE_DIR/journal-race"; assert_preserved "second matching journal appearing during locked snapshot"
reset_fixture; write_v1 "$ID" ZbCdEfGhIjKlMnOpQrStUv; assert_preserved "exact concise label with a different journal token"
reset_fixture; rm -f "$FM_STATE_OVERRIDE/$ID.herdr-presentation"; write_cross_home_v2; assert_preserved "cross-home journal"

# Both task and fm-task have the same concise label. Only the exact token and
# validated journal can match; unrelated journal files must remain untouched.
reset_fixture
rm -f "$FM_STATE_OVERRIDE/$ID.herdr-presentation"
write_v1 fm-task
write_v1 "$ID" ZbCdEfGhIjKlMnOpQrStUv
write_v1 other-task
fm_herdr_session_cleanup >/dev/null 2>&1
[ ! -e "$FM_STATE_OVERRIDE/fm-task.herdr-presentation" ] || fail "prefixed task journal survived exact match"
[ -f "$FM_STATE_OVERRIDE/$ID.herdr-presentation" ] && [ -f "$FM_STATE_OVERRIDE/other-task.herdr-presentation" ] || fail "unrelated journals were retired"
[ "$(wc -l < "$CLOSE_LOG" | tr -d ' ')" = 1 ] || fail "prefixed task cleanup did not close exactly once"
pass "prefixed task matches despite another concise alias with a different token and another title with the same token"
reset_fixture; write_v2 "$FM_HOME" w9 "$TAB" "$PANE"; assert_preserved "v2 workspace binding mismatch"
reset_fixture; write_v2 "$FM_HOME" "$WS" w9:t1 "$PANE"; assert_preserved "v2 tab binding mismatch"
reset_fixture; write_v2 "$FM_HOME" "$WS" "$TAB" w9:p1; assert_preserved "v2 pane binding mismatch"
reset_fixture; write_v2 "$FM_HOME" "$WS" "$TAB" "$PANE"
fm_herdr_session_cleanup >/dev/null 2>&1
[ ! -e "$FM_STATE_OVERRIDE/$ID.herdr-presentation" ] || fail "matching v2 cleanup kept the journal"
[ "$(wc -l < "$CLOSE_LOG" | tr -d ' ')" = 1 ] || fail "matching v2 cleanup did not close exactly once"
pass "v2 cleanup requires and accepts the exact journal endpoint binding"
reset_fixture; : > "$FM_STATE_OVERRIDE/$ID.meta"; assert_preserved "current task metadata"
reset_fixture; printf 'live\n' > "$FIXTURE_DIR/agent"; assert_preserved "registered agent"
reset_fixture; printf 'unknown\n' > "$FIXTURE_DIR/agent"; assert_preserved "unknown agent"
reset_fixture; printf '2\n' > "$FIXTURE_DIR/tabs"; printf '2\n' > "$FIXTURE_DIR/panes"; assert_preserved "multiple tabs"
reset_fixture; printf '2\n' > "$FIXTURE_DIR/panes"; assert_preserved "multiple panes"
reset_fixture; : > "$FIXTURE_DIR/process-unsafe"; assert_preserved "non-idle shell"
reset_fixture; : > "$FIXTURE_DIR/process-unsafe"; assert_preserved "child process or shell job"
reset_fixture; : > "$FIXTURE_DIR/error-api-snapshot"; assert_preserved "unreadable snapshot"
reset_fixture; : > "$FIXTURE_DIR/error-workspace-get"; assert_preserved "unreadable topology check"
reset_fixture; : > "$FIXTURE_DIR/race"; assert_preserved "revalidation race"
reset_fixture; printf '%s\n' "$TAB" > "$FIXTURE_DIR/active-tab"; assert_preserved "active target"
reset_fixture; : > "$FIXTURE_DIR/focus-refuse"; assert_preserved "focus refusal"

# Finished-task pass: a stopped finished task's own workspace closes; its
# record stays.
META="$FM_STATE_OVERRIDE/$ID.meta"
STATUS="$FM_STATE_OVERRIDE/$ID.status"
write_finished_meta() { # [kind] [workspace] [pane] [backend]
  local kind=${1:-ship} workspace=${2:-$WS} pane=${3:-$PANE} backend=${4:-herdr}
  {
    printf 'window=test:%s\n' "$pane"
    printf 'kind=%s\nbackend=%s\nherdr_session=test\n' "$kind" "$backend"
    printf 'herdr_workspace_id=%s\nherdr_tab_id=%s:t1\nherdr_pane_id=%s\n' "$workspace" "$workspace" "$pane"
    printf 'pr=https://github.com/o/r/pull/7\n'
  } > "$META"
}
reset_finished() {
  reset_fixture
  write_v2 "$FM_HOME" "$WS" "$TAB" "$PANE"
  write_finished_meta
  printf 'done [at=1000]: PR https://github.com/o/r/pull/7 ready\n' > "$STATUS"
}
assert_finished_preserved() { # <case>
  local name=$1
  fm_herdr_finished_cleanup >/dev/null 2>&1
  [ ! -s "$CLOSE_LOG" ] || fail "finished pass: $name closed the pane"
  [ -f "$FM_STATE_OVERRIDE/$ID.herdr-presentation" ] || fail "finished pass: $name retired the journal"
  pass "finished pass: $name preserves the workspace"
}
assert_finished_closed() { # <case> <agent-state>
  local name=$1 journal="$FM_STATE_OVERRIDE/$ID.herdr-presentation"
  cp "$journal" "$TMP_ROOT/finished-journal.before" || fail "could not capture the finished task journal"
  fm_herdr_cleanup_main --finished-only >/dev/null 2>&1
  [ "$(wc -l < "$CLOSE_LOG" | tr -d ' ')" = 1 ] || fail "finished pass: $name did not close exactly once"
  grep -q " $2\$" "$CLOSE_LOG" || fail "finished pass: $name did not close under the observed agent state $2"
  [ -f "$META" ] && [ -f "$STATUS" ] || fail "finished pass: $name did not keep the task record"
  cmp -s "$TMP_ROOT/finished-journal.before" "$journal" || fail "finished pass: $name lost the journal needed by relaunch"
  pass "finished pass: $name closes the exact pane and keeps the task record and journal"
}

reset_finished
: > "$FIXTURE_DIR/error-workspace-list"
assert_finished_preserved "unavailable workspace list before a valid read"
rm -f "$FIXTURE_DIR/error-workspace-list"
assert_finished_closed "done task with no agent" no-agent
[ "$(sed -n '1p' "$LOCK_LOG")" = "$FM_STATE_OVERRIDE/.spawn-$ID.lock" ] \
  && [ "$(sed -n '2p' "$LOCK_LOG")" = "$FM_STATE_OVERRIDE/.control-$ID.lock" ] \
  && [ "$(sed -n '3p' "$LOCK_LOG")" = "$(fm_meta_lock_path "$META")" ] \
  && [ "$(sed -n '4p' "$LOCK_LOG")" = "$TMP_ROOT/presentation.lock" ] \
  || fail "finished pass did not take the spawn, control, record, then presentation locks"
fm_herdr_finished_cleanup >/dev/null 2>&1
[ "$(wc -l < "$CLOSE_LOG" | tr -d ' ')" = 1 ] || fail "finished pass closed again on repeat"
pass "finished pass takes every task lock in order and is idempotent on repeat"
reset_finished; printf 'live\n' > "$FIXTURE_DIR/agent"; printf 'shell\n' > "$FIXTURE_DIR/process-state"
assert_finished_closed "stale registration over a shell" stale-agent
reset_finished; printf 'needs-decision [at=1001] [key=merge-handoff-7] [cause=external]: handed off\n' >> "$STATUS"
assert_finished_closed "done task waiting only on its merge handoff" no-agent
reset_finished; write_v1 "$ID"
assert_finished_closed "version 1 journal" no-agent

# Journal-less finished task: the record's exact binding is the ownership proof.
assert_journalless_closed() { # <case>
  fm_herdr_finished_cleanup >/dev/null 2>&1
  [ "$(wc -l < "$CLOSE_LOG" | tr -d ' ')" = 1 ] || fail "journal-less: $1 did not close exactly once"
  [ -f "$META" ] && [ -f "$STATUS" ] || fail "journal-less: $1 did not keep the task record"
  pass "journal-less: $1 closes the exact pane"
}
assert_journalless_preserved() { # <case>
  fm_herdr_finished_cleanup >/dev/null 2>&1
  [ ! -s "$CLOSE_LOG" ] || fail "journal-less: $1 closed the pane"
  pass "journal-less: $1 preserves the workspace"
}
reset_finished; rm -f "$FM_STATE_OVERRIDE/$ID.herdr-presentation"; printf '%s\n' "$TITLE" > "$FIXTURE_DIR/title"
assert_journalless_closed "exact record binding"
reset_finished; rm -f "$FM_STATE_OVERRIDE/$ID.herdr-presentation"; printf '%s\n' "$TITLE" > "$FIXTURE_DIR/title"
write_finished_meta ship w9 w9:p1; assert_journalless_preserved "record binding names another workspace"
reset_finished; rm -f "$FM_STATE_OVERRIDE/$ID.herdr-presentation"; printf 'Terminal\n' > "$FIXTURE_DIR/title"
assert_journalless_preserved "Lee's Terminal workspace"
reset_finished; rm -f "$FM_STATE_OVERRIDE/$ID.herdr-presentation"; printf 'build shell\n' > "$FIXTURE_DIR/title"
assert_journalless_preserved "Lee's own labeled shell"
reset_finished; rm -f "$FM_STATE_OVERRIDE/$ID.herdr-presentation"; printf '%s\n' "└ other-task · p:$TOKEN" > "$FIXTURE_DIR/title"
assert_journalless_preserved "title of a different task"
reset_finished; rm -f "$FM_STATE_OVERRIDE/$ID.herdr-presentation"; printf '%s\n' "└ $ID" > "$FIXTURE_DIR/title"
assert_journalless_preserved "task name without a projection token"
reset_finished; rm -f "$FM_STATE_OVERRIDE/$ID.herdr-presentation"; printf '%s\n' "$TITLE" > "$FIXTURE_DIR/title"
sed 's/^window=.*/window=test:w2:p9/' "$META" > "$META.x" && mv "$META.x" "$META"; assert_journalless_preserved "window target disagrees with the binding"
reset_finished; rm -f "$FM_STATE_OVERRIDE/$ID.herdr-presentation"; printf '%s\n' "$TITLE" > "$FIXTURE_DIR/title"
cp "$META" "$FM_STATE_OVERRIDE/other.meta"; assert_journalless_preserved "workspace named by another record"
reset_finished; rm -f "$FM_STATE_OVERRIDE/$ID.herdr-presentation"; printf '%s\n' "$TITLE" > "$FIXTURE_DIR/title"
printf 'live\n' > "$FIXTURE_DIR/agent"; printf 'agent\n' > "$FIXTURE_DIR/process-state"; assert_journalless_preserved "live agent"
reset_finished; rm -f "$FM_STATE_OVERRIDE/$ID.herdr-presentation"; printf '%s\n' "$TITLE" > "$FIXTURE_DIR/title"
: > "$FIXTURE_DIR/process-unsafe"; assert_journalless_preserved "non-idle shell"
reset_finished; rm -f "$FM_STATE_OVERRIDE/$ID.herdr-presentation"; printf '%s\n' "$TITLE" > "$FIXTURE_DIR/title"
printf '2\n' > "$FIXTURE_DIR/panes"; assert_journalless_preserved "extra pane"
reset_finished; rm -f "$FM_STATE_OVERRIDE/$ID.herdr-presentation"; write_cross_home_v2
mv "$FM_STATE_OVERRIDE/$ID.herdr-presentation" "$FM_STATE_OVERRIDE/other.herdr-presentation"
assert_journalless_preserved "title matched by another journal"
reset_finished; rm -f "$FM_STATE_OVERRIDE/$ID.herdr-presentation"; printf '%s\n' "└ other-home-task · p:BbCdEfGhIjKlMnOpQrStUv" > "$FIXTURE_DIR/title"
assert_journalless_preserved "another home's worker reusing the workspace id"
reset_finished; mv "$FM_STATE_OVERRIDE/$ID.herdr-presentation" "$TMP_ROOT/real-journal"
ln -s "$TMP_ROOT/real-journal" "$FM_STATE_OVERRIDE/$ID.herdr-presentation"
assert_finished_preserved "symlinked presentation journal"

reset_finished; printf 'live\n' > "$FIXTURE_DIR/agent"; printf 'agent\n' > "$FIXTURE_DIR/process-state"; assert_finished_preserved "live agent"
[ ! -s "$LOCK_LOG" ] || fail "finished pass took a lock for a task whose agent is still live"
pass "finished pass never touches the locks of a task whose agent is still live"
reset_finished; printf 'unknown\n' > "$FIXTURE_DIR/agent"; assert_finished_preserved "unknown agent"
reset_finished; printf 'paused [at=1001]: waiting on CI\n' >> "$STATUS"; assert_finished_preserved "paused latest event"
reset_finished; printf 'working [at=1001]: fixing review\n' >> "$STATUS"; assert_finished_preserved "working latest event"
reset_finished; printf 'needs-decision [at=1001] [key=q1] [cause=decision]: which way?\n' >> "$STATUS"; assert_finished_preserved "decision opened after done"
reset_finished; printf 'needs-decision [at=1001] [key=merge-handoff-8] [cause=external]: other PR\n' >> "$STATUS"; assert_finished_preserved "another PR's handoff"
reset_finished; mkdir -p "$FM_STATE_OVERRIDE/$ID.inbox"; : > "$FM_STATE_OVERRIDE/$ID.inbox/001.msg"; assert_finished_preserved "unhandled steer"
reset_finished; mkdir -p "$FM_STATE_OVERRIDE/$ID.inbox/handled"
printf 'schema=1\nat=1970-01-01T00:30:00Z\n' > "$FM_STATE_OVERRIDE/$ID.inbox/handled/001.msg"; assert_finished_preserved "steer after done"
reset_finished; mkdir -p "$FM_STATE_OVERRIDE/$ID.inbox/handled"
printf 'schema=1\nat=1970-01-01T00:10:00Z\n' > "$FM_STATE_OVERRIDE/$ID.inbox/handled/001.msg"
assert_finished_closed "steer handled before done" no-agent
# The watcher's own "declared job wait is over" notice says a log ended; it never makes a done line stale.
AUTO_STEER='Your declared job wait is over: /tmp/run.log now ends with '"'"'== done'"'"'. Read the log and carry on.'
write_handled_msg() { # <epoch-iso> <body>
  mkdir -p "$FM_STATE_OVERRIDE/$ID.inbox/handled"
  printf 'schema=fm-task-inbox.v1\nat=%s\nbody-terminator=1\n--\n%s\n' "$1" "$2" > "$FM_STATE_OVERRIDE/$ID.inbox/handled/001.msg"
}
reset_finished; write_handled_msg 1970-01-01T00:16:40Z "$AUTO_STEER"; assert_finished_closed "automatic job-wait notice in the done second" no-agent
reset_finished; write_handled_msg 1970-01-01T00:16:45Z "$AUTO_STEER"; assert_finished_closed "automatic job-wait notice after done" no-agent
reset_finished; write_handled_msg 1970-01-01T00:16:40Z 'restack onto main'; assert_finished_preserved "ordinary steer in the done second"
reset_finished; mkdir -p "$FM_STATE_OVERRIDE/$ID.inbox"
printf 'schema=fm-task-inbox.v1\nat=1970-01-01T00:16:45Z\n--\n%s\n' "$AUTO_STEER" > "$FM_STATE_OVERRIDE/$ID.inbox/001.msg"; assert_finished_preserved "unhandled automatic notice"
reset_finished; write_finished_meta secondmate; assert_finished_preserved "secondmate"
reset_finished; write_finished_meta ship "$WS" "$PANE" tmux; assert_finished_preserved "non-Herdr backend"
reset_finished; write_finished_meta ship w9 w9:p1; assert_finished_preserved "record names another workspace"
reset_finished; : > "$FM_STATE_OVERRIDE/$ID.control-relaunch"; assert_finished_preserved "relaunch journal unreadable phase"
reset_finished; printf 'v1\ntask=%s\nphase=launching\n' "$ID" > "$FM_STATE_OVERRIDE/$ID.control-relaunch"; assert_finished_preserved "relaunch in progress"
reset_finished; printf 'v1\ntask=%s\nphase=failed:launching\n' "$ID" > "$FM_STATE_OVERRIDE/$ID.control-relaunch"; assert_finished_preserved "failed relaunch without a rollback"
reset_finished; printf 'v1\ntask=%s\nphase=complete\n' "$ID" > "$FM_STATE_OVERRIDE/$ID.control-relaunch"
assert_finished_closed "relaunch journal at phase complete" no-agent
reset_finished; printf 'v1\ntask=%s\nphase=failed:launching\nrollback=prior-record-kept\n' "$ID" > "$FM_STATE_OVERRIDE/$ID.control-relaunch"
assert_finished_closed "failed relaunch whose rollback kept the prior record" no-agent
reset_finished; printf 'v1\ntask=%s\nphase=failed:launching\nrollback=prior-record-kept-agent-dead\n' "$ID" > "$FM_STATE_OVERRIDE/$ID.control-relaunch"
assert_finished_closed "failed relaunch whose rollback kept the prior record with the agent dead" no-agent
reset_finished; printf 'v1\ntask=%s\nphase=failed:launching\nrollback=none-new-record-kept\n' "$ID" > "$FM_STATE_OVERRIDE/$ID.control-relaunch"
assert_finished_preserved "failed relaunch kept for reconciliation"
reset_finished; printf 'v1\ntask=%s\nphase=failed:launching\nrollback=instructions-restored-agent-state-unknown\n' "$ID" > "$FM_STATE_OVERRIDE/$ID.control-relaunch"
assert_finished_preserved "failed relaunch with the old agent unproven"
reset_finished; printf 'v1\ntask=%s\nphase=failed:launching\nrollback=something-new\n' "$ID" > "$FM_STATE_OVERRIDE/$ID.control-relaunch"
assert_finished_preserved "failed relaunch with an unknown rollback"
reset_finished; mkdir "$FM_STATE_OVERRIDE/.control-$ID.lock"; assert_finished_preserved "busy control lock"
reset_finished; mkdir "$(fm_meta_lock_path "$META")"; assert_finished_preserved "busy record lock"
reset_finished; rm -f "$FM_STATE_OVERRIDE/$ID.herdr-presentation"; write_cross_home_v2; assert_finished_preserved "another home's journal"
reset_finished; write_v2 "$FM_HOME" "$WS" "$TAB" w2:p9; assert_finished_preserved "journal bound to another pane"
reset_finished; printf 'Terminal\n' > "$FIXTURE_DIR/title"; assert_finished_preserved "non-task label"
reset_finished; printf '2\n' > "$FIXTURE_DIR/panes"; assert_finished_preserved "extra pane"
reset_finished; : > "$FIXTURE_DIR/process-unsafe"; assert_finished_preserved "non-idle shell"
reset_finished; printf '%s\n' "$TAB" > "$FIXTURE_DIR/active-tab"; assert_finished_preserved "active target"
reset_finished; : > "$FIXTURE_DIR/error-workspace-list"; assert_finished_preserved "stopped or unreadable session"
reset_finished; : > "$FIXTURE_DIR/focus-refuse"; assert_finished_preserved "focus refusal"
reset_finished; (fm_herdr_cleanup_main) >/dev/null 2>"$TMP_ROOT/main.err" || fail "no-argument run failed"
[ "$(wc -l < "$CLOSE_LOG" | tr -d ' ')" = 1 ] || fail "no-argument run did not close the finished task's pane: $(cat "$CLOSE_LOG" "$TMP_ROOT/main.err" "$LOCK_LOG")"
[ -f "$FM_STATE_OVERRIDE/$ID.herdr-presentation" ] || fail "no-argument run lost the finished task's journal"
pass "the no-argument session-start run also runs the finished-task pass"
reset_finished; fm_herdr_session_cleanup >/dev/null 2>&1
[ ! -s "$CLOSE_LOG" ] || fail "restored-shell pass closed a workspace whose task record exists"
pass "restored-shell pass still preserves every workspace with a task record"

# Scale: a home with many journals and many candidate workspaces (the Navigator
# stalled session start at 219 journals and 93 records). Validation work must
# grow with candidates, not candidates times journals, so count journal
# validations rather than time them.
(
  reset_fixture
  rm -f "$FM_STATE_OVERRIDE/$ID.herdr-presentation"
  JOURNALS=219 CANDIDATES=93 SNAP_COUNT="$TMP_ROOT/snapshot-count"
  : > "$SNAP_COUNT"
  workspaces='' n=1
  while [ "$n" -le "$JOURNALS" ]; do
    tok=$(printf '%022d' "$n")
    write_v1 "s$n" "$tok"
    if [ "$n" -le "$CANDIDATES" ]; then
      label=$(fm_backend_herdr_projection_workspace_label "s$n" "$tok")
      workspaces="$workspaces${workspaces:+,}{\"workspace_id\":\"w$((n + 10))\",\"label\":\"$label\"}"
      printf 'window=test:w%s:p1\nkind=ship\nbackend=herdr\nherdr_session=test\nherdr_workspace_id=w%s\nherdr_tab_id=w%s:t1\nherdr_pane_id=w%s:p1\n' \
        "$((n + 10))" "$((n + 10))" "$((n + 10))" "$((n + 10))" > "$FM_STATE_OVERRIDE/s$n.finished-meta"
    fi
    n=$((n + 1))
  done
  # shellcheck disable=SC2329 # invoked indirectly by the cleanup passes.
  fm_backend_herdr_cli() {
    [ "${2:-} ${3:-}" = "workspace list" ] || return 1
    printf '{"result":{"workspaces":[%s]}}\n' "$workspaces"
  }
  real_snapshot=$(declare -f fm_backend_herdr_projection_journal_snapshot)
  eval "real_$real_snapshot"
  # shellcheck disable=SC2329 # invoked indirectly by the cleanup passes.
  fm_backend_herdr_projection_journal_snapshot() {
    printf x >> "$SNAP_COUNT"
    real_fm_backend_herdr_projection_journal_snapshot "$@"
  }
  fm_herdr_session_cleanup >/dev/null 2>&1
  restored=$(wc -c < "$SNAP_COUNT" | tr -d ' ')
  [ "$restored" -le $((CANDIDATES * 2)) ] \
    || fail "restored-shell pass validated $restored journals for $CANDIDATES candidates among $JOURNALS journals"
  : > "$SNAP_COUNT"
  n=1
  while [ "$n" -le "$CANDIDATES" ]; do
    mv "$FM_STATE_OVERRIDE/s$n.finished-meta" "$FM_STATE_OVERRIDE/s$n.meta"
    printf 'done [at=1000]: PR https://github.com/o/r/pull/7 ready\n' > "$FM_STATE_OVERRIDE/s$n.status"
    sed -i 's|^pr=.*||' "$FM_STATE_OVERRIDE/s$n.meta"
    printf 'pr=https://github.com/o/r/pull/7\n' >> "$FM_STATE_OVERRIDE/s$n.meta"
    n=$((n + 1))
  done
  fm_herdr_finished_cleanup >/dev/null 2>&1
  finished=$(wc -c < "$SNAP_COUNT" | tr -d ' ')
  [ "$finished" -le $((CANDIDATES * 2)) ] \
    || fail "finished pass validated $finished journals for $CANDIDATES tasks among $JOURNALS journals"
  [ "$restored" -gt 0 ] && [ "$finished" -gt 0 ] || fail "scale scenario validated no journals"
) || exit 1
pass "journal validation grows with candidates, not candidates times journals"

# Restored-husk pass (FLEET-654): the Herdr app reopens a closed workspace as an
# empty bare-shell workspace with no task record. It closes only for a task that
# this home's ledger records as torn down.
HUSK_TASK=gone-task
HUSK_LEDGER="$FM_STATE_OVERRIDE/fleet-ledger.jsonl"
write_husk_ledger() { # [events...]; default: dispatched then cleaned_up
  local ev
  : > "$HUSK_LEDGER"
  [ "$#" -gt 0 ] || set -- task.dispatched task.cleaned_up
  for ev in "$@"; do
    printf '{"v":1,"ts":1,"event":"%s","task":"%s"}\n' "$ev" "$HUSK_TASK" >> "$HUSK_LEDGER"
  done
}
reset_husk() { # [label]
  reset_fixture
  rm -f "$FM_STATE_OVERRIDE/$ID.herdr-presentation"
  printf '%s\n' "${1:-[6] └ $HUSK_TASK · p:$TOKEN}" > "$FIXTURE_DIR/title"
  write_husk_ledger
}
assert_husk_closed() { # <case>
  fm_herdr_husk_cleanup >/dev/null 2>&1
  [ "$(wc -l < "$CLOSE_LOG" | tr -d ' ')" = 1 ] || fail "restored husk: $1 did not close exactly once"
  grep -q " no-agent\$" "$CLOSE_LOG" || fail "restored husk: $1 did not close under no-agent"
  grep -q " $PANE " "$CLOSE_LOG" || fail "restored husk: $1 closed a pane other than the exact one"
  pass "restored husk: $1 closes the exact pane"
}
assert_husk_preserved() { # <case>
  fm_herdr_husk_cleanup >/dev/null 2>&1
  [ ! -s "$CLOSE_LOG" ] || fail "restored husk: $1 closed the pane"
  pass "restored husk: $1 is left alone"
}

reset_husk; assert_husk_closed "torn-down task with a position-prefixed label"
fm_herdr_husk_cleanup >/dev/null 2>&1
[ "$(wc -l < "$CLOSE_LOG" | tr -d ' ')" = 1 ] || fail "restored husk: repeat closed again"
reset_husk "└ $HUSK_TASK · p:$TOKEN"; assert_husk_closed "torn-down task with an unprefixed label"
# Stale then valid input: a missing ledger proves nothing, a valid one closes.
reset_husk; rm -f "$HUSK_LEDGER"; assert_husk_preserved "absent ledger"
write_husk_ledger; assert_husk_closed "the same workspace once the ledger is readable"
reset_husk; printf 'not json\n{"event":\n' > "$HUSK_LEDGER"; assert_husk_preserved "unreadable ledger"
reset_husk; write_husk_ledger task.cleaned_up task.dispatched; assert_husk_preserved "task re-dispatched after its teardown"
reset_husk; write_husk_ledger task.dispatched; assert_husk_preserved "task never torn down"
reset_husk "[6] └ other-task · p:$TOKEN"; assert_husk_preserved "unknown label with no teardown record"
reset_husk "[5] Terminal"; printf '{"v":1,"ts":1,"event":"task.cleaned_up","task":"Terminal"}\n' >> "$HUSK_LEDGER"
assert_husk_preserved "Terminal workspace"
reset_husk "[1] Gilligan"; printf '{"v":1,"ts":1,"event":"task.cleaned_up","task":"Gilligan"}\n' >> "$HUSK_LEDGER"
assert_husk_preserved "home workspace"
reset_husk "[1] └ Gilligan · p:$TOKEN"; printf '{"v":1,"ts":1,"event":"task.cleaned_up","task":"Gilligan"}\n' >> "$HUSK_LEDGER"
printf 'live\n' > "$FIXTURE_DIR/agent"; assert_husk_preserved "workspace with a live agent"
reset_husk; printf 'live\n' > "$FIXTURE_DIR/agent"; assert_husk_preserved "torn-down label over a live agent"
reset_husk; : > "$FM_STATE_OVERRIDE/$HUSK_TASK.meta"; assert_husk_preserved "task record in this home"
reset_husk; printf 'version=1\ntask_id=%s\nprojection_id=%s\n' "$HUSK_TASK" "$TOKEN" > "$FM_STATE_OVERRIDE/$HUSK_TASK.herdr-presentation"
assert_husk_preserved "presentation journal carrying the token"
reset_husk; printf 'herdr_workspace_id=%s\n' "$WS" > "$FM_STATE_OVERRIDE/other.meta"; assert_husk_preserved "record naming the workspace"
reset_husk
mkdir -p "$TMP_ROOT/kid/state" "$FM_HOME/data"
printf '%s\n' "- kid - test (home: $TMP_ROOT/kid; scope: x; projects: y; added 2026-12-11)" > "$FM_HOME/data/secondmates.md"
: > "$TMP_ROOT/kid/state/$HUSK_TASK.meta"; assert_husk_preserved "task record in a registered second mate home"
rm -f "$TMP_ROOT/kid/state/$HUSK_TASK.meta"; assert_husk_closed "torn-down task once the second mate home holds no record"
printf '%s\n' "- kid - test (home: $TMP_ROOT/missing; scope: x; projects: y; added 2026-12-11)" > "$FM_HOME/data/secondmates.md"
reset_husk; assert_husk_preserved "unavailable second mate home"
rm -f "$FM_HOME/data/secondmates.md"
reset_husk; printf '2\n' > "$FIXTURE_DIR/tabs"; printf '2\n' > "$FIXTURE_DIR/panes"; assert_husk_preserved "multiple tabs"
reset_husk; printf '2\n' > "$FIXTURE_DIR/panes"; assert_husk_preserved "multiple panes"
reset_husk; : > "$FIXTURE_DIR/process-unsafe"; assert_husk_preserved "non-idle shell"
reset_husk; printf '%s\n' "$TAB" > "$FIXTURE_DIR/active-tab"; assert_husk_preserved "focused tab"
reset_husk; : > "$FIXTURE_DIR/error-api-snapshot"; assert_husk_preserved "unreadable snapshot"
reset_husk; : > "$FIXTURE_DIR/error-workspace-list"; assert_husk_preserved "unreadable workspace list"
reset_husk; : > "$FIXTURE_DIR/focus-refuse"; assert_husk_preserved "focus refusal"
reset_husk; : > "$FIXTURE_DIR/duplicate-token"; assert_husk_preserved "duplicate token"
# A re-dispatch holds the task's spawn lock while it builds the workspace,
# before it writes the task record or its ledger entry.
reset_husk; mkdir "$FM_STATE_OVERRIDE/.spawn-$HUSK_TASK.lock"; assert_husk_preserved "torn-down task being spawned again"
[ -d "$FM_STATE_OVERRIDE/.spawn-$HUSK_TASK.lock" ] && [ ! -e "$TMP_ROOT/presentation.lock" ] \
  || fail "restored husk: a busy spawn lock left the locks changed"
reset_husk; printf '{"v":1,"ts":1,"event":"task.cleaned_up","task":"fm-%s"}\n' "$HUSK_TASK" >> "$HUSK_LEDGER"
mkdir "$FM_STATE_OVERRIDE/.spawn-fm-$HUSK_TASK.lock"; assert_husk_preserved "another task with the same label being spawned"
reset_husk; mkdir "$FM_STATE_OVERRIDE/.spawn-fm-$HUSK_TASK.lock"
assert_husk_preserved "a new same-label task, not yet in the ledger, being spawned"
reset_husk; assert_husk_closed "torn-down task with no spawn in flight"
[ -z "$(find "$FM_STATE_OVERRIDE" "$TMP_ROOT" -maxdepth 1 -name '*.lock')" ] || fail "restored husk: a close left a lock held"
pass "restored husk: a close releases every lock it took"
reset_husk; mkdir "$TMP_ROOT/presentation.lock"; assert_husk_preserved "busy presentation lock"
rm -rf "$TMP_ROOT/presentation.lock"
# An earlier close can renumber a husk's "[<n>] " prefix between the list read and the lock.
reset_husk; printf '%s\n' "[6] └ $HUSK_TASK · p:$TOKEN" > "$FIXTURE_DIR/list-title"
printf '%s\n' "[5] └ $HUSK_TASK · p:$TOKEN" > "$FIXTURE_DIR/title"; assert_husk_closed "label renumbered after the list read"
reset_husk; printf '%s\n' "[6] └ $HUSK_TASK · p:$TOKEN" > "$FIXTURE_DIR/list-title"
printf '%s\n' "[5] └ other-task · p:$TOKEN" > "$FIXTURE_DIR/title"; assert_husk_preserved "label renamed to another task after the list read"
# Ownership is indexed once per pass and once more under the lock, never per candidate walk.
index_calls() { # <expected> <case>
  local count="$TMP_ROOT/index-count"
  : > "$count"
  (
    eval "real_$(declare -f fm_local_firstmate_state_dirs)"
    # shellcheck disable=SC2329 # invoked indirectly by the husk pass.
    fm_local_firstmate_state_dirs() { printf x >> "$count"; real_fm_local_firstmate_state_dirs "$@"; }
    fm_herdr_husk_cleanup >/dev/null 2>&1
  )
  [ "$(wc -c < "$count" | tr -d ' ')" = "$1" ] || fail "restored husk: $2 indexed the homes $(wc -c < "$count" | tr -d ' ') times, wanted $1"
  pass "restored husk: $2 indexes the homes $1 time(s)"
}
reset_husk; : > "$FM_STATE_OVERRIDE/$HUSK_TASK.meta"; index_calls 1 "a live task's workspace"
reset_husk; index_calls 2 "a torn-down task's husk"
reset_husk; fm_herdr_cleanup_main --finished-only >/dev/null 2>&1
[ "$(wc -l < "$CLOSE_LOG" | tr -d ' ')" = 1 ] || fail "the watcher's finished-only run did not close the restored husk"
pass "restored husk: --finished-only closes it"

INTEGRATION_ROOT="$TMP_ROOT/bootstrap-integration"
mkdir -p "$INTEGRATION_ROOT/home/state" "$INTEGRATION_ROOT/home/data" "$INTEGRATION_ROOT/home/config"
cp -R "$ROOT/bin" "$INTEGRATION_ROOT/bin"
TRACE="$INTEGRATION_ROOT/cleanup.trace"
cat > "$INTEGRATION_ROOT/bin/fm-herdr-session-cleanup.sh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "${FM_HOME:?}" >> "${FM_HERDR_CLEANUP_TRACE:?}"
SH
chmod +x "$INTEGRATION_ROOT/bin/fm-herdr-session-cleanup.sh"
printf '%s\n' manual > "$INTEGRATION_ROOT/home/config/backlog-backend"
FM_HOME="$INTEGRATION_ROOT/home" FM_HERDR_CLEANUP_TRACE="$TRACE" FM_BOOTSTRAP_DETECT_ONLY=1 \
  "$INTEGRATION_ROOT/bin/fm-bootstrap.sh" >/dev/null 2>&1
[ ! -e "$TRACE" ] || fail "detect-only bootstrap ran stale projection cleanup"
FM_HOME="$INTEGRATION_ROOT/home" FM_HERDR_CLEANUP_TRACE="$TRACE" \
  "$INTEGRATION_ROOT/bin/fm-bootstrap.sh" >/dev/null 2>&1
[ ! -e "$TRACE" ] || fail "standalone bootstrap ran lock-owned stale projection cleanup"
pass "standalone bootstrap cannot run lock-owned stale projection cleanup"

cat > "$INTEGRATION_ROOT/bin/fm-lock.sh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' 'lock acquired'
SH
chmod +x "$INTEGRATION_ROOT/bin/fm-lock.sh"
FM_HOME="$INTEGRATION_ROOT/home" FM_ROOT_OVERRIDE="$INTEGRATION_ROOT" \
  FM_HERDR_CLEANUP_TRACE="$TRACE" \
  "$INTEGRATION_ROOT/bin/fm-session-start.sh" >/dev/null 2>&1 \
  || fail "lock-owning session start failed"
[ "$(cat "$TRACE")" = "$INTEGRATION_ROOT/home" ] \
  || fail "lock-owning session start did not run cleanup for its exact home"

: > "$TRACE"
cat > "$INTEGRATION_ROOT/bin/fm-lock.sh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' 'error: another live firstmate session holds the lock' >&2
exit 1
SH
chmod +x "$INTEGRATION_ROOT/bin/fm-lock.sh"
FM_HOME="$INTEGRATION_ROOT/home" FM_ROOT_OVERRIDE="$INTEGRATION_ROOT" \
  FM_HERDR_CLEANUP_TRACE="$TRACE" \
  "$INTEGRATION_ROOT/bin/fm-session-start.sh" >/dev/null 2>&1 \
  || fail "read-only session start failed"
[ ! -s "$TRACE" ] || fail "read-only session start ran stale projection cleanup"
pass "session start runs cleanup only after acquiring its home lock"

# The watcher's check pass runs only the finished-task pass, for its own home.
# The stubbed park sweep prints a line so its wake ends the watcher's cycle.
: > "$TRACE"
cat > "$INTEGRATION_ROOT/bin/fm-herdr-session-cleanup.sh" <<'SH'
#!/usr/bin/env bash
printf '%s %s\n' "${FM_HOME:?}" "$*" >> "${FM_HERDR_CLEANUP_TRACE:?}"
SH
cat > "$INTEGRATION_ROOT/bin/fm-tree-park.sh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' 'lab cycle end'
SH
chmod +x "$INTEGRATION_ROOT/bin/fm-herdr-session-cleanup.sh" "$INTEGRATION_ROOT/bin/fm-tree-park.sh"
FM_HOME="$INTEGRATION_ROOT/home" FM_ROOT_OVERRIDE="$INTEGRATION_ROOT" \
  FM_CONFIG_OVERRIDE="$INTEGRATION_ROOT/home/config" FM_STATE_OVERRIDE="$INTEGRATION_ROOT/home/state" \
  FM_HERDR_CLEANUP_TRACE="$TRACE" FM_CHECK_INTERVAL=0 FM_POLL=0.02 FM_HEARTBEAT=999999 FM_SIGNAL_GRACE=0 \
  perl -e 'alarm 60; exec @ARGV' "$INTEGRATION_ROOT/bin/fm-watch.sh" >/dev/null 2>"$INTEGRATION_ROOT/watch.err" \
  || fail "watcher check pass failed: $(cat "$INTEGRATION_ROOT/watch.err")"
[ "$(cat "$TRACE")" = "$INTEGRATION_ROOT/home --finished-only" ] \
  || fail "watcher check pass did not run the finished-task pass for its exact home: $(cat "$TRACE")"
pass "the watcher's check pass runs the finished-task pass for its own home"

printf 'all fm-herdr-session-cleanup tests passed\n'
