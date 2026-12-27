#!/usr/bin/env bash
# Behavior tests for bin/fm-tree-park.sh: a finished ship whose pushed PR head
# waits on another home's merger returns its copy to the pool and keeps its
# record; a steer brings back a fresh copy at that head; every unsafe copy keeps
# today's behaviour; and cleanup after the merge still works on a parked record.
#
# Each case is a lab home with a scratch bare remote, a project clone, and a
# scratch pool, so no real forge, pool, or endpoint is touched. treehouse, gh,
# no-mistakes, and herdr are fakes on PATH, and the control plane is a stub in a
# copied code root: the control plane's own suites own exit and relaunch.
set -u

# shellcheck source=tests/lib.sh disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=/dev/null
. "$ROOT/bin/fm-pr-lib.sh"
# shellcheck source=/dev/null
. "$ROOT/bin/fm-wake-lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-tree-park)
fm_git_identity fmtest fmtest@example.invalid
BRANCH=fm/lab-task
URL=https://github.com/o/r/pull/42
ID=task-a

# make_lab <name>: print the case directory. Layout:
#   remote.git        scratch bare remote; project/ is its clone
#   pool/1/project    the task's leased slot, on $BRANCH at the pushed head
#   home/             the lab FM_HOME; root/bin is a copy of bin/ with a
#                     control-plane stub; fakebin/ holds the fake CLIs
make_lab() {
  local name=$1 dir head
  dir="$TMP_ROOT/$name"
  mkdir -p "$dir/home/state" "$dir/home/data" "$dir/home/config" "$dir/pool" "$dir/fakebin" "$dir/root"
  git init -q --bare "$dir/remote.git"
  git clone -q "$dir/remote.git" "$dir/project" 2>/dev/null
  git -C "$dir/project" commit -q --allow-empty -m init
  git -C "$dir/project" push -q origin HEAD:refs/heads/main
  git -C "$dir/project" checkout -q -b "$BRANCH"
  printf 'change\n' > "$dir/project/change.txt"
  git -C "$dir/project" add change.txt
  git -C "$dir/project" commit -q -m change
  git -C "$dir/project" push -q origin "$BRANCH"
  git -C "$dir/project" checkout -q --detach
  printf '{}\n' > "$dir/pool/treehouse-state.json"
  mkdir -p "$dir/pool/1"
  git -C "$dir/project" worktree add -q "$dir/pool/1/project" "$BRANCH"
  git -C "$dir/pool/1/project" branch -q --set-upstream-to="origin/$BRANCH"
  head=$(git -C "$dir/pool/1/project" rev-parse HEAD)
  printf '%s\n' "$head" > "$dir/gh-head"
  printf '%s\n' '- project [no-mistakes merger=slarti] - fixture (added 2026-01-01)' > "$dir/home/data/projects.md"

  cp -R "$ROOT/bin" "$dir/root/bin"
  cat > "$dir/root/bin/fm-control.sh" <<'SH'
#!/usr/bin/env bash
# Control-plane stub: records each verb; relaunch records the copy it was
# given so a case can check the replacement starts on the right head.
printf '%s\n' "$*" >> "$FM_TEST_LAB/control.log"
case "${2:-}" in
  exit)
    printf 'exit lock-owner=%s held-by=%s\n' "$(cat "$FM_TEST_LAB/home/state/.control-$1.lock/pid" 2>/dev/null)" \
      "${FM_CONTROL_LOCK_HELD_BY:-}" >> "$FM_TEST_LAB/control-lock.log"
    [ -z "${FM_TEST_CONTROL_EXIT_HOOK:-}" ] || eval "$FM_TEST_CONTROL_EXIT_HOOK"
    exit "${FM_TEST_CONTROL_EXIT_RC:-0}"
    ;;
  relaunch)
    printf 'relaunch lock-owner=%s held-by=%s\n' "$(cat "$FM_TEST_LAB/home/state/.control-$1.lock/pid" 2>/dev/null)" \
      "${FM_CONTROL_LOCK_HELD_BY:-}" >> "$FM_TEST_LAB/control-lock.log"
    wt=$(grep '^worktree=' "$FM_TEST_LAB/home/state/$1.meta" | tail -1 | cut -d= -f2-)
    printf 'relaunch worktree=%s head=%s branch=%s\n' "$wt" "$(git -C "$wt" rev-parse HEAD)" \
      "$(git -C "$wt" symbolic-ref --quiet --short HEAD)" >> "$FM_TEST_LAB/control.log"
    [ "${3:-}" != --note-file ] || cp "$4" "$FM_TEST_LAB/relaunch-note"
    grep '^base_branch=' "$FM_TEST_LAB/home/state/$1.meta" | tail -1 > "$FM_TEST_LAB/relaunch-base"
    exit "${FM_TEST_CONTROL_RELAUNCH_RC:-0}"
    ;;
esac
exit 2
SH
  chmod +x "$dir/root/bin/fm-control.sh"

  cat > "$dir/fakebin/treehouse" <<'SH'
#!/usr/bin/env bash
# Scratch pool: get --lease adds the next slot, return resets and frees it.
printf '%s\n' "$*" >> "$FM_TEST_LAB/treehouse.log"
pool=$FM_TEST_LAB/pool
case "${1:-}" in
  get)
    n=1
    while [ -e "$pool/$n" ]; do n=$((n + 1)); done
    mkdir -p "$pool/$n"
    git -C "$PWD" worktree add -q --detach "$pool/$n/project" >/dev/null 2>&1 || exit 1
    printf '%s\n' "$pool/$n/project"
    ;;
  return)
    [ "${FM_TEST_TH_RETURN_RC:-0}" = 0 ] || { echo "return refused" >&2; exit "$FM_TEST_TH_RETURN_RC"; }
    wt=${3:-}
    git -C "$wt" checkout -q --detach && git -C "$wt" reset -q --hard && git -C "$wt" clean -fdq
    ;;
  *) exit 2 ;;
esac
SH
  cat > "$dir/fakebin/gh" <<'SH'
#!/usr/bin/env bash
[ "${1:-} ${2:-}" = "pr view" ] || exit 2
printf '%s %s\n' "${FM_TEST_GH_STATE:-OPEN}" "$(cat "$FM_TEST_LAB/gh-head")"
SH
  cat > "$dir/fakebin/no-mistakes" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FM_TEST_LAB/nm.log"
[ "${1:-} ${2:-}" != "axi handoff" ] || exit 0
[ "${1:-} ${2:-}" = "axi status" ] || exit 2
printf 'run:\n  id: r1\n  status: %s\n' "${FM_TEST_NM_STATUS:-handed_off}"
[ "${FM_TEST_NM_STATUS:-handed_off}" != handed_off ] || printf '  outcome: handed-off\n'
SH
  # A reachable session whose recorded pane is structurally gone, as it is once
  # treehouse return has stopped everything in the returned slot.
  cat > "$dir/fakebin/herdr" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FM_TEST_LAB/herdr.log"
case "${1:-} ${2:-}" in
  "session list") printf '{"sessions":[{"name":"lab","running":true,"socket_path":"%s/herdr.sock"}]}\n' "$FM_TEST_LAB" ;;
  "status --json") printf '%s\n' '{"server":{"running":true}}' ;;
  "pane get") printf '%s\n' '{"error":{"code":"pane_not_found"}}'; exit 1 ;;
  *) exit 1 ;;
esac
SH
  chmod +x "$dir/fakebin/treehouse" "$dir/fakebin/gh" "$dir/fakebin/no-mistakes" "$dir/fakebin/herdr"

  fm_write_meta "$dir/home/state/$ID.meta" \
    "window=lab:p1" \
    "endpoint_task_id=$ID" \
    "backend=herdr" \
    "herdr_session=lab" \
    "herdr_workspace_id=w1" \
    "herdr_tab_id=w1:t1" \
    "herdr_pane_id=p1" \
    "harness=claude" \
    "spawn_gen=fm.lab123456" \
    "worktree=$dir/pool/1/project" \
    "project=$dir/project" \
    "kind=ship" \
    "mode=no-mistakes" \
    "pr_at=1700000050" \
    "pr=$URL" \
    "pr_head=$head"
  chmod 0600 "$dir/home/state/$ID.meta"
  printf 'done [at=1700000100]: PR %s checks green\n' "$URL" > "$dir/home/state/$ID.status"
  printf '%s %s\n' "$URL" "$head" > "$dir/home/state/$ID.merge-handoff"
  cp "$dir/home/state/$ID.merge-handoff" "$dir/home/state/$ID.nm-released"
  FM_HOME="$dir/home" fm_treehouse_slot_owner_claim "$dir/pool/1/project" "$ID" "$dir/home" \
    || fail "$name: could not claim the lab slot"
  local gen
  gen=$("$ROOT/bin/fm-busy-event.sh" arm "$dir/home/state" "$ID") || fail "$name: could not arm busy state"
  "$ROOT/bin/fm-busy-event.sh" apply "$dir/home/state" "$ID" idle --gen "$gen" --source claude-hook --event stop \
    || fail "$name: could not record an idle agent"
  : > "$dir/control.log"
  : > "$dir/treehouse.log"
  printf '%s\n' "$dir"
}

lab_env() {  # <dir> <command...>
  local dir=$1
  shift
  FM_TEST_LAB="$dir" FM_HOME="$dir/home" FM_ROOT_OVERRIDE="$dir/root" FM_CONFIG_OVERRIDE="$dir/home/config" \
    PATH="$dir/fakebin:$PATH" "$@"
}

park() {  # <dir>
  lab_env "$1" "$1/root/bin/fm-tree-park.sh" park "$ID"
}

meta_value() {  # <dir> <key>
  grep "^$2=" "$1/home/state/$ID.meta" | tail -1 | cut -d= -f2- || true
}

assert_not_parked() {  # <dir> <label>
  local dir=$1 label=$2
  [ "$(meta_value "$dir" parked)" != 1 ] || fail "$label: an unsafe copy was parked"
  [ "$(meta_value "$dir" worktree)" = "$dir/pool/1/project" ] || fail "$label: the record stopped naming its copy"
  ! grep -q '^return' "$dir/treehouse.log" || fail "$label: an unsafe copy was returned to the pool"
  [ -d "$dir/pool/1/project" ] || fail "$label: the copy is gone"
}

test_parks_a_clean_handed_off_task() {
  local dir head out
  dir=$(make_lab park-clean)
  head=$(cat "$dir/gh-head")
  # Harness wiring in the copy is not work, so it does not stop a park.
  mkdir -p "$dir/pool/1/project/.claude"
  printf '{}\n' > "$dir/pool/1/project/.claude/settings.local.json"
  out=$(park "$dir" 2>"$dir/err") || fail "park-clean: a clean handed-off task did not park: $(cat "$dir/err")"
  case "$out" in "parked: $ID"*) ;; *) fail "park-clean: park did not report the release: $out" ;; esac
  [ "$(meta_value "$dir" parked)" = 1 ] || fail "park-clean: the record is not marked parked"
  [ -z "$(meta_value "$dir" worktree)" ] || fail "park-clean: the record still names the returned slot"
  [ "$(meta_value "$dir" parked_head)" = "$head" ] || fail "park-clean: the parked head is not the PR head"
  [ "$(meta_value "$dir" parked_branch)" = "$BRANCH" ] || fail "park-clean: the parked branch is wrong"
  [ "$(meta_value "$dir" parked_worktree)" = "$dir/pool/1/project" ] || fail "park-clean: the returned slot is not recorded"
  fm_pr_metadata_identity_parse "$dir/home/state/$ID.meta" && [ "$FM_PR_META_URL" = "$URL" ] \
    || fail "park-clean: the parked record no longer parses as a PR record"
  grep -qx "$ID exit --stop-background" "$dir/control.log" || fail "park-clean: the agent was not stopped through the control plane"
  grep -qx "return --force $dir/pool/1/project" "$dir/treehouse.log" || fail "park-clean: the slot was not returned"
  [ ! -e "$dir/pool/1/.fm-slot-owner" ] || fail "park-clean: the slot claim was left behind"
  [ ! -e "$dir/pool/1/project/.claude/settings.local.json" ] || fail "park-clean: the harness wiring stayed in the returned slot"
  [ -f "$dir/home/state/$ID.status" ] && [ -f "$dir/home/state/$ID.merge-handoff" ] \
    || fail "park-clean: the task's status or handoff record was removed"
  [ "$(wc -l < "$dir/home/state/$ID.status" | tr -d ' ')" = 1 ] || fail "park-clean: park wrote to the task's status"
  bash -c '. "$1/bin/fm-classify-lib.sh"; . "$1/bin/fm-office-authority-lib.sh"; fm_office_task_landing "$2" "$3" main' \
    _ "$ROOT" "$dir/home/state" "$ID" \
    || fail "park-clean: the parked task no longer reads as landing, so the watcher would alarm on its stopped worker"
  out=$(lab_env "$dir" "$dir/root/bin/fm-crew-state.sh" "$ID" 2>/dev/null) || true
  case "$out" in "state: done"*parked*) ;; *) fail "park-clean: crew state does not read the parked task as done: $out" ;; esac
  pass "a clean handed-off ship whose head is the pushed PR head returns its copy and keeps its record"
}

# A routed handoff: the project has no merger= binding, so this home merges it,
# and bin/fm-pr-merge.sh's routed-class refusal wrote state/<id>.merge-handoff as
# "<url> <head>" (tests/fm-pr-merge.test.sh checks that exact record). That
# record alone must release the no-mistakes run and park the copy, as a
# merge-via handoff's does; without it neither happens.
test_routed_handoff_record_releases_and_parks() {
  local dir head
  for dir in routed unrouted; do
    dir=$(make_lab "$dir")
    printf '%s\n' '- project [no-mistakes] - fixture (added 2026-01-01)' > "$dir/home/data/projects.md"
    rm -f "$dir/home/state/$ID.merge-handoff" "$dir/home/state/$ID.nm-released"
    : > "$dir/nm.log"
  done
  dir=$TMP_ROOT/routed
  head=$(cat "$dir/gh-head")
  printf '%s %s\n' "$URL" "$head" > "$dir/home/state/$ID.merge-handoff"
  FM_TEST_NM_STATUS=succeeded lab_env "$dir" "$dir/root/bin/fm-pr-check.sh" release >/dev/null 2>"$dir/err" \
    || fail "routed: the release sweep failed: $(cat "$dir/err")"
  grep -qx 'axi handoff' "$dir/nm.log" || fail "routed: no-mistakes axi handoff did not run"
  cmp -s "$dir/home/state/$ID.merge-handoff" "$dir/home/state/$ID.nm-released" \
    || fail "routed: the release was not recorded for the routed handoff"
  park "$dir" >/dev/null 2>"$dir/err" || fail "routed: the released task did not park: $(cat "$dir/err")"
  [ "$(meta_value "$dir" parked)" = 1 ] || fail "routed: the record is not marked parked"
  grep -qx "return --force $dir/pool/1/project" "$dir/treehouse.log" || fail "routed: the slot was not returned"

  dir=$TMP_ROOT/unrouted
  FM_TEST_NM_STATUS=succeeded lab_env "$dir" "$dir/root/bin/fm-pr-check.sh" release >/dev/null 2>&1 || true
  [ ! -e "$dir/home/state/$ID.nm-released" ] || fail "unrouted: a task with no handoff record was released"
  ! grep -qx 'axi handoff' "$dir/nm.log" || fail "unrouted: no-mistakes axi handoff ran without a handoff record"
  park "$dir" >/dev/null 2>"$dir/err" && fail "unrouted: a task with no handoff record was parked"
  grep -q "PR not handed to another home's merger" "$dir/err" || fail "unrouted: park did not refuse for the missing handoff: $(cat "$dir/err")"
  assert_not_parked "$dir" unrouted
  pass "a routed handoff record, with no merger binding, releases the no-mistakes run and parks the copy"
}

test_sweep_parks_once_per_handoff() {
  local dir out i
  dir=$(make_lab sweep)
  out=$(lab_env "$dir" "$dir/root/bin/fm-tree-park.sh" sweep 2>&1) || fail "sweep: the sweep failed: $out"
  [ -z "$out" ] || fail "sweep: a successful launch printed output: $out"
  i=0
  until [ "$(meta_value "$dir" parked)" = 1 ] || [ "$i" -ge 100 ]; do sleep 0.1; i=$((i + 1)); done
  [ "$(meta_value "$dir" parked)" = 1 ] || fail "sweep: the detached park never finished: $(cat "$dir/home/state/$ID.park-log" 2>/dev/null)"
  lab_env "$dir" "$dir/root/bin/fm-tree-park.sh" sweep >/dev/null 2>&1 || fail "sweep: a second sweep failed"
  [ "$(grep -c '^return' "$dir/treehouse.log")" = 1 ] || fail "sweep: the copy was returned more than once"
  pass "the watcher sweep parks a candidate once per handoff, outside its own check bound"
}

test_sweep_reports_a_failure_after_the_agent_stopped_once() {
  local dir out
  dir=$(make_lab sweep-report)
  FM_TEST_TH_RETURN_RC=1 park "$dir" >/dev/null 2>&1 && fail "sweep-report: a failed return reported success"
  out=$(lab_env "$dir" "$dir/root/bin/fm-tree-park.sh" sweep 2>&1) || true
  case "$out" in *"$ID"*"treehouse return failed"*) ;; *) fail "sweep-report: the sweep did not report the failed return: $out" ;; esac
  out=$(lab_env "$dir" "$dir/root/bin/fm-tree-park.sh" sweep 2>&1) || true
  case "$out" in *"treehouse return failed"*) fail "sweep-report: the failure was reported twice: $out" ;; esac
  [ "$(meta_value "$dir" worktree)" = "$dir/pool/1/project" ] || fail "sweep-report: a failed return dropped the copy from the record"
  grep -q "^relaunch " "$dir/control.log" || fail "sweep-report: the agent stopped for a return that failed was not relaunched: $(cat "$dir/control.log")"
  grep -q "^$ID relaunch --note-file .* --reason park-restore$" "$dir/control.log" || fail "sweep-report: the restoring relaunch did not name its reason: $(cat "$dir/control.log")"
  pass "a park that fails after it stopped the agent is reported once and keeps the record naming its copy"
}

# arm_merge_poll <dir>: the merge poll bin/fm-pr-check.sh publishes for the lab
# task's PR, written through the same library calls so its registration is genuine.
arm_merge_poll() {  # <dir>
  (
    # shellcheck source=/dev/null
    . "$ROOT/bin/fm-pr-lib.sh"
    fm_pr_poll_prepare "$1/home/state" "$ID" github "$URL" github.com o/r "${URL##*/}" "$1/root/bin/fm-pr-poll.sh" \
      && fm_pr_poll_publish_prepared
  )
}

# A lane handed to its merger and then steered, as PropertyCompass lanes were
# (FLEET-197): the steer was read after the worker's done line, the merge poll is
# armed, and the worker stopped again. The steer must not keep the copy out of
# the pool; a steer still waiting to be read, or no armed poll, still must.
test_parks_a_steered_handed_lane_whose_merge_poll_is_armed() {
  local dir msg
  dir=$(make_lab handed-steered)
  arm_merge_poll "$dir" || fail "handed-steered: could not arm the merge poll"
  mkdir -p "$dir/home/state/$ID.inbox/handled"
  msg="$dir/home/state/$ID.inbox/handled/0001.msg"
  printf 'schema=fm-task-inbox.v1\nat=%s\n--\nhanded to the merger, stand by\n' "$(date -u -d '@1700000200' +%Y-%m-%dT%H:%M:%SZ)" > "$msg"
  park "$dir" >/dev/null 2>"$dir/err" || fail "handed-steered: a handled steer kept an armed, handed lane out of the pool: $(cat "$dir/err")"
  [ "$(meta_value "$dir" parked)" = 1 ] || fail "handed-steered: the lane was not recorded as parked"

  dir=$(make_lab handed-steered-unread)
  arm_merge_poll "$dir" || fail "handed-steered-unread: could not arm the merge poll"
  mkdir -p "$dir/home/state/$ID.inbox"
  printf 'restack\n' > "$dir/home/state/$ID.inbox/0001.msg"
  park "$dir" >/dev/null 2>&1 && fail "handed-steered-unread: a lane with an unread steer was parked"
  assert_not_parked "$dir" handed-steered-unread

  dir=$(make_lab handed-steered-unarmed)
  mkdir -p "$dir/home/state/$ID.inbox/handled"
  printf 'schema=fm-task-inbox.v1\nat=%s\n--\nhanded\n' "$(date -u -d '@1700000200' +%Y-%m-%dT%H:%M:%SZ)" > "$dir/home/state/$ID.inbox/handled/0001.msg"
  park "$dir" >/dev/null 2>&1 && fail "handed-steered-unarmed: a steered lane with no merge poll was parked"
  assert_not_parked "$dir" handed-steered-unarmed

  dir=$(make_lab handed-steered-open-decision)
  arm_merge_poll "$dir" || fail "handed-steered-open-decision: could not arm the merge poll"
  printf 'needs-decision [at=1700000150] [key=q1]\n' >> "$dir/home/state/$ID.status"
  mkdir -p "$dir/home/state/$ID.inbox/handled"
  printf 'schema=fm-task-inbox.v1\nat=%s\n--\nhanded\n' "$(date -u -d '@1700000200' +%Y-%m-%dT%H:%M:%SZ)" > "$dir/home/state/$ID.inbox/handled/0001.msg"
  park "$dir" >/dev/null 2>&1 && fail "handed-steered-open-decision: an armed, handed lane with an open decision was parked"
  assert_not_parked "$dir" handed-steered-open-decision

  dir=$(make_lab handed-steered-handoff-decision)
  arm_merge_poll "$dir" || fail "handed-steered-handoff-decision: could not arm the merge poll"
  printf 'needs-decision [at=1700000150] [key=merge-handoff-%s]: merge it\n' "${URL##*/}" >> "$dir/home/state/$ID.status"
  mkdir -p "$dir/home/state/$ID.inbox/handled"
  printf 'schema=fm-task-inbox.v1\nat=%s\n--\nhanded\n' "$(date -u -d '@1700000200' +%Y-%m-%dT%H:%M:%SZ)" > "$dir/home/state/$ID.inbox/handled/0001.msg"
  park "$dir" >/dev/null 2>"$dir/err" || fail "handed-steered-handoff-decision: an open merge-handoff decision kept an armed, handed lane out of the pool: $(cat "$dir/err")"
  [ "$(meta_value "$dir" parked)" = 1 ] || fail "handed-steered-handoff-decision: the lane was not recorded as parked"
  pass "a handed lane steered after its done line parks once its merge poll is armed, never with an unread steer, an open decision or no poll"
}

test_refuses_each_unsafe_copy() {
  local dir
  dir=$(make_lab unsafe-dirty)
  printf 'edit\n' >> "$dir/pool/1/project/change.txt"
  park "$dir" >/dev/null 2>&1 && fail "unsafe-dirty: a tracked edit was parked"
  assert_not_parked "$dir" unsafe-dirty
  [ ! -s "$dir/control.log" ] || fail "unsafe-dirty: the agent was stopped for an unsafe copy"

  dir=$(make_lab unsafe-untracked)
  printf 'new\n' > "$dir/pool/1/project/new.txt"
  park "$dir" >/dev/null 2>&1 && fail "unsafe-untracked: an untracked file was parked"
  assert_not_parked "$dir" unsafe-untracked

  dir=$(make_lab unsafe-unpushed)
  git -C "$dir/pool/1/project" commit -q --allow-empty -m unpushed
  git -C "$dir/pool/1/project" rev-parse HEAD > "$dir/gh-head"
  park "$dir" >/dev/null 2>&1 && fail "unsafe-unpushed: an unpushed commit was parked"
  assert_not_parked "$dir" unsafe-unpushed

  dir=$(make_lab unsafe-mismatch)
  printf '%s\n' 1111111111111111111111111111111111111111 > "$dir/gh-head"
  park "$dir" >/dev/null 2>&1 && fail "unsafe-mismatch: a copy that is not the PR head was parked"
  assert_not_parked "$dir" unsafe-mismatch

  dir=$(make_lab unsafe-live-run)
  FM_TEST_NM_STATUS=running park "$dir" >/dev/null 2>&1 && fail "unsafe-live-run: a copy under a live run was parked"
  assert_not_parked "$dir" unsafe-live-run

  dir=$(make_lab unsafe-unreleased)
  rm -f "$dir/home/state/$ID.nm-released"
  park "$dir" >/dev/null 2>&1 && fail "unsafe-unreleased: a copy whose run was not released was parked"
  assert_not_parked "$dir" unsafe-unreleased

  dir=$(make_lab unsafe-steered)
  mkdir -p "$dir/home/state/$ID.inbox"
  printf 'restack\n' > "$dir/home/state/$ID.inbox/0001.msg"
  park "$dir" >/dev/null 2>&1 && fail "unsafe-steered: a task with a waiting steer was parked"
  assert_not_parked "$dir" unsafe-steered

  dir=$(make_lab unsafe-tmux)
  sed -i.bak 's/^backend=herdr$/backend=tmux/' "$dir/home/state/$ID.meta"
  park "$dir" >/dev/null 2>&1 && fail "unsafe-tmux: a task whose backend cannot relaunch it was parked"
  assert_not_parked "$dir" unsafe-tmux

  dir=$(make_lab unsafe-busy)
  "$ROOT/bin/fm-busy-event.sh" apply "$dir/home/state" "$ID" busy --current-gen --source claude-hook --event prompt \
    || fail "unsafe-busy: could not record a busy agent"
  park "$dir" >/dev/null 2>&1 && fail "unsafe-busy: a busy agent's copy was parked"
  assert_not_parked "$dir" unsafe-busy

  dir=$(make_lab unsafe-unstopped)
  FM_TEST_CONTROL_EXIT_RC=1 park "$dir" >/dev/null 2>&1 && fail "unsafe-unstopped: a copy was parked without a proven stop"
  assert_not_parked "$dir" unsafe-unstopped
  pass "dirty, untracked, unpushed, mismatched, live-run, unreleased, steered, tmux, busy, and unstopped copies are never parked"
}

# make_codex_lab <name> <last-lifecycle|none>: a lab whose worker is Codex, with a
# session rollout bound to the leased copy. Codex arms no busy record, so the
# claude busy files the lab wrote are removed and CODEX_HOME points at the
# lab's own rollouts.
make_codex_lab() {
  local name=$1 last=$2 dir wt day
  dir=$(make_lab "$name")
  wt="$dir/pool/1/project"
  sed -i.bak -e 's/^harness=claude$/harness=codex/' \
    -e "s/^spawn_gen=.*/spawn_gen=s$(( $(date +%s) - 60 )).1.1/" "$dir/home/state/$ID.meta"
  rm -f "$dir/home/state/$ID.busy-state" "$dir/home/state/$ID.busy-gen" "$dir/home/state/$ID.meta.bak"
  day="$dir/codex-home/sessions/2026/11/09"
  mkdir -p "$day"
  [ "$last" = none ] && { printf '%s\n' "$dir"; return 0; }
  {
    printf '{"timestamp":"2026-11-09T08:00:00.000Z","ordinal":0,"type":"session_meta","payload":{"cwd":"%s"}}\n' "$wt"
    printf '{"timestamp":"2026-11-09T08:00:01.000Z","ordinal":1,"type":"event_msg","payload":{"type":"task_started","turn_id":"t1"}}\n'
    printf '{"timestamp":"2026-11-09T08:00:02.000Z","ordinal":2,"type":"response_item","payload":{"type":"message","text":"a {\\"type\\":\\"task_complete\\"} mention"}}\n'
    [ "$last" != task_complete ] || printf '{"timestamp":"2026-11-09T08:30:00.000Z","ordinal":3,"type":"event_msg","payload":{"type":"task_complete","turn_id":"t1"}}\n'
  } > "$day/rollout-2026-11-09T08-00-00-aaaa.jsonl"
  printf '%s\n' "$dir"
}

test_codex_task_parks_only_once_its_rollout_proves_it_settled() {
  local dir
  dir=$(make_codex_lab codex-settled task_complete)
  CODEX_HOME="$dir/codex-home" park "$dir" >/dev/null 2>"$dir/err" \
    || fail "codex-settled: a finished Codex ship with a merge handoff did not park: $(cat "$dir/err")"
  [ "$(meta_value "$dir" parked)" = 1 ] || fail "codex-settled: the record is not marked parked"
  grep -qx "$ID exit --stop-background" "$dir/control.log" || fail "codex-settled: the agent was not stopped through the control plane"

  dir=$(make_codex_lab codex-midturn task_started)
  CODEX_HOME="$dir/codex-home" park "$dir" >/dev/null 2>&1 && fail "codex-midturn: a Codex worker mid-turn was parked"
  assert_not_parked "$dir" codex-midturn
  [ ! -s "$dir/control.log" ] || fail "codex-midturn: a mid-turn Codex worker was stopped"

  dir=$(make_codex_lab codex-norollout none)
  CODEX_HOME="$dir/codex-home" park "$dir" >/dev/null 2>&1 && fail "codex-norollout: a Codex worker with no rollout evidence was parked"
  assert_not_parked "$dir" codex-norollout
  pass "a finished Codex ship parks, while a mid-turn or unevidenced Codex worker stays unparked"
}

test_transient_refusals_are_retried_on_a_later_sweep() {
  local dir head gen i
  dir=$(make_lab retry)
  head=$(cat "$dir/gh-head")
  # A worker still finishing its turn: the sweep waits and spends no attempt.
  "$ROOT/bin/fm-busy-event.sh" apply "$dir/home/state" "$ID" busy --current-gen --source claude-hook --event prompt \
    || fail "retry: could not record a busy agent"
  lab_env "$dir" "$dir/root/bin/fm-tree-park.sh" sweep >/dev/null 2>&1 || fail "retry: the busy sweep failed"
  [ ! -e "$dir/home/state/$ID.park-attempt" ] || fail "retry: a busy agent spent the handoff's park attempt"
  [ ! -s "$dir/control.log" ] || fail "retry: a busy agent was stopped"
  "$ROOT/bin/fm-busy-event.sh" apply "$dir/home/state" "$ID" idle --current-gen --source claude-hook --event stop \
    || fail "retry: could not record the agent idle again"
  # An unreadable forge head refuses this attempt and frees it for a retry.
  printf 'unreadable\n' > "$dir/gh-head"
  cp "$dir/home/state/$ID.merge-handoff" "$dir/home/state/$ID.park-attempt"
  park "$dir" >/dev/null 2>&1 && fail "retry: a copy whose PR head could not be read was parked"
  assert_not_parked "$dir" retry
  [ ! -e "$dir/home/state/$ID.park-attempt" ] || fail "retry: an unreadable forge head spent the park attempt"
  printf '%s\n' "$head" > "$dir/gh-head"
  lab_env "$dir" "$dir/root/bin/fm-tree-park.sh" sweep >/dev/null 2>&1 || fail "retry: the retry sweep failed"
  i=0
  until [ "$(meta_value "$dir" parked)" = 1 ] || [ "$i" -ge 100 ]; do sleep 0.1; i=$((i + 1)); done
  [ "$(meta_value "$dir" parked)" = 1 ] || fail "retry: the later sweep did not park: $(cat "$dir/home/state/$ID.park-log" 2>/dev/null)"
  # Unsafe work keeps the attempt spent, so it is not retried every sweep.
  dir=$(make_lab retry-dirty)
  printf 'edit\n' >> "$dir/pool/1/project/change.txt"
  cp "$dir/home/state/$ID.merge-handoff" "$dir/home/state/$ID.park-attempt"
  park "$dir" >/dev/null 2>&1 && fail "retry-dirty: a dirty copy was parked"
  [ -e "$dir/home/state/$ID.park-attempt" ] || fail "retry-dirty: a dirty copy freed its attempt for endless retries"
  pass "a busy agent or an unreadable forge head defers the park to a later sweep, and unsafe work does not"
}

test_steer_unparks_on_the_recorded_head() {
  local dir head out new
  dir=$(make_lab unpark)
  head=$(cat "$dir/gh-head")
  park "$dir" >/dev/null 2>"$dir/err" || fail "unpark: setup park failed: $(cat "$dir/err")"
  # The returned slot is handed to other work meanwhile.
  git -C "$dir/pool/1/project" checkout -q --detach origin/main
  out=$(lab_env "$dir" "$dir/root/bin/fm-send.sh" "$ID" "restack onto main" 2>&1) \
    || fail "unpark: the steer to a parked task failed: $out"
  new=$(meta_value "$dir" worktree)
  [ -n "$new" ] && [ "$new" != "$dir/pool/1/project" ] || fail "unpark: the task was not given a fresh copy: $new"
  [ -z "$(meta_value "$dir" parked)" ] && [ -z "$(meta_value "$dir" parked_head)" ] \
    || fail "unpark: the parked fields stayed on the record"
  [ "$(git -C "$new" rev-parse HEAD)" = "$head" ] || fail "unpark: the fresh copy is not at the recorded head"
  [ "$(git -C "$new" symbolic-ref --quiet --short HEAD)" = "$BRANCH" ] || fail "unpark: the fresh copy is not on the PR branch"
  grep -qx "relaunch worktree=$new head=$head branch=$BRANCH" "$dir/control.log" \
    || fail "unpark: the worker was not relaunched in the fresh copy at the head: $(cat "$dir/control.log")"
  grep -q "^$ID relaunch --note-file .* --reason unpark$" "$dir/control.log" || fail "unpark: the relaunch did not name its reason: $(cat "$dir/control.log")"
  assert_grep "$head" "$dir/relaunch-note" "unpark: the relaunch note does not name the head"
  FM_HOME="$dir/home" fm_treehouse_slot_owner_state "$new" "$ID"
  [ "$FM_TREEHOUSE_SLOT_OWNER" = mine ] || fail "unpark: the fresh slot was not claimed for the task"
  grep -q "get --lease --lease-holder $ID" "$dir/treehouse.log" || fail "unpark: the fresh slot was not leased to the task"
  ls "$dir/home/state/$ID.inbox/"*.msg >/dev/null 2>&1 || fail "unpark: the steer was not recorded after the relaunch"
  grep -rqF 'restack onto main' "$dir/home/state/$ID.inbox" || fail "unpark: the recorded steer lost its text"
  pass "a steer to a parked task leases a fresh copy at the recorded PR head, relaunches the worker there, then records the steer"
}

test_steer_with_base_branch_relaunches_on_the_new_base() {
  local dir out
  dir=$(make_lab unpark-base)
  park "$dir" >/dev/null 2>"$dir/err" || fail "unpark-base: setup park failed: $(cat "$dir/err")"
  out=$(lab_env "$dir" "$dir/root/bin/fm-send.sh" "$ID" --base-branch main "stack on main now" 2>&1) \
    || fail "unpark-base: the steer with --base-branch to a parked task failed: $out"
  grep -q "^$ID relaunch --note-file .* --reason unpark$" "$dir/control.log" \
    || fail "unpark-base: the parked task was not relaunched: $(cat "$dir/control.log")"
  [ "$(cat "$dir/relaunch-base")" = base_branch=main ] \
    || fail "unpark-base: the relaunch read a stale base: '$(cat "$dir/relaunch-base")'"
  [ "$(meta_value "$dir" pr)" = "$URL" ] || fail "unpark-base: the PR record was lost"
  grep -rqF 'stack on main now' "$dir/home/state/$ID.inbox" || fail "unpark-base: the steer was not recorded"
  pass "a steer with --base-branch to a parked task records the new base before the unpark relaunch reads it"
}

# push_moved_head <dir>: the merger home restacks the PR branch while the task
# is parked; prints the new head, which the forge now reports.
push_moved_head() {
  local dir=$1 head
  git -C "$dir/project" checkout -q "$BRANCH"
  git -C "$dir/project" commit -q --allow-empty -m restacked
  git -C "$dir/project" push -q origin "$BRANCH"
  head=$(git -C "$dir/project" rev-parse HEAD)
  git -C "$dir/project" checkout -q --detach
  printf '%s\n' "$head" > "$dir/gh-head"
  printf '%s\n' "$head"
}

test_steer_follows_a_moved_pr_head() {
  local dir old new out wt
  dir=$(make_lab unpark-moved)
  old=$(cat "$dir/gh-head")
  park "$dir" >/dev/null 2>"$dir/err" || fail "unpark-moved: setup park failed: $(cat "$dir/err")"
  new=$(push_moved_head "$dir")
  out=$(lab_env "$dir" "$dir/root/bin/fm-send.sh" "$ID" "fix the finding" 2>&1) \
    || fail "unpark-moved: a steer to a parked task whose PR head moved was refused: $out"
  wt=$(meta_value "$dir" worktree)
  [ -n "$wt" ] && [ "$(meta_value "$dir" parked)" != 1 ] || fail "unpark-moved: the task was not given a fresh copy"
  [ "$(git -C "$wt" rev-parse HEAD)" = "$new" ] || fail "unpark-moved: the fresh copy is not at the moved PR head"
  grep -qx "relaunch worktree=$wt head=$new branch=$BRANCH" "$dir/control.log" \
    || fail "unpark-moved: the worker was not relaunched at the moved head: $(cat "$dir/control.log")"
  assert_grep "moved from $old to $new" "$dir/relaunch-note" "unpark-moved: the relaunch note does not tell the worker the head moved"
  grep -rqF 'fix the finding' "$dir/home/state/$ID.inbox" || fail "unpark-moved: the steer was not recorded"

  # With the forge unreadable, the pushed branch head is the one to follow.
  dir=$(make_lab unpark-moved-noforge)
  park "$dir" >/dev/null 2>"$dir/err" || fail "unpark-moved-noforge: setup park failed: $(cat "$dir/err")"
  new=$(push_moved_head "$dir")
  printf 'unreadable\n' > "$dir/gh-head"
  out=$(lab_env "$dir" "$dir/root/bin/fm-send.sh" "$ID" "fix the finding" 2>&1) \
    || fail "unpark-moved-noforge: an unreadable forge refused the unpark: $out"
  [ "$(git -C "$(meta_value "$dir" worktree)" rev-parse HEAD)" = "$new" ] \
    || fail "unpark-moved-noforge: the fresh copy is not at origin's moved head"
  pass "a steer to a parked task whose PR head moved checks out the new head and tells the worker it moved"
}

assert_stays_parked() {  # <dir> <label> <returns expected in treehouse.log>
  local dir=$1 label=$2
  [ "$(meta_value "$dir" parked)" = 1 ] && [ -z "$(meta_value "$dir" worktree)" ] \
    || fail "$label: a refused unpark did not leave the task parked"
  ! ls "$dir/home/state/$ID.inbox/"*.msg >/dev/null 2>&1 || fail "$label: a refused unpark still recorded the steer"
  ! grep -q relaunch "$dir/control.log" || fail "$label: a refused unpark relaunched the worker"
  [ "$(grep -c '^return' "$dir/treehouse.log")" = "$3" ] || fail "$label: the fresh slot was not returned: $(cat "$dir/treehouse.log")"
}

test_refused_unpark_stays_parked_and_sends_nothing() {
  local dir out
  dir=$(make_lab unpark-merged)
  park "$dir" >/dev/null 2>"$dir/err" || fail "unpark-merged: setup park failed: $(cat "$dir/err")"
  out=$(FM_TEST_GH_STATE=MERGED lab_env "$dir" "$dir/root/bin/fm-send.sh" "$ID" "fix the finding" 2>&1) \
    && fail "unpark-merged: a steer was sent to a task whose PR merged: $out"
  case "$out" in *"$URL is merged"*) ;; *) fail "unpark-merged: the refusal does not say the PR merged: $out" ;; esac
  assert_stays_parked "$dir" unpark-merged 2

  dir=$(make_lab unpark-branch-gone)
  park "$dir" >/dev/null 2>"$dir/err" || fail "unpark-branch-gone: setup park failed: $(cat "$dir/err")"
  git -C "$dir/project" push -q origin --delete "$BRANCH"
  out=$(lab_env "$dir" "$dir/root/bin/fm-send.sh" "$ID" "fix the finding" 2>&1) \
    && fail "unpark-branch-gone: a steer was sent although the PR branch is gone: $out"
  case "$out" in *"$BRANCH is gone"*) ;; *) fail "unpark-branch-gone: the refusal does not say the branch is gone: $out" ;; esac
  assert_stays_parked "$dir" unpark-branch-gone 2

  dir=$(make_lab unpark-relaunch-fails)
  park "$dir" >/dev/null 2>"$dir/err" || fail "unpark-relaunch-fails: setup park failed: $(cat "$dir/err")"
  out=$(FM_TEST_CONTROL_RELAUNCH_RC=1 lab_env "$dir" "$dir/root/bin/fm-send.sh" "$ID" "fix the finding" 2>&1) \
    && fail "unpark-relaunch-fails: a steer was sent with no relaunched worker: $out"
  case "$out" in *"so it was parked again"*) ;; *) fail "unpark-relaunch-fails: the failure does not say it was parked again: $out" ;; esac
  [ "$(meta_value "$dir" parked)" = 1 ] && [ -z "$(meta_value "$dir" worktree)" ] \
    || fail "unpark-relaunch-fails: a failed relaunch did not leave the task parked"
  ! ls "$dir/home/state/$ID.inbox/"*.msg >/dev/null 2>&1 || fail "unpark-relaunch-fails: the steer was recorded with no worker"

  out=$(lab_env "$dir" "$dir/root/bin/fm-send.sh" "$ID" --key Enter 2>&1) \
    && fail "unpark-relaunch-fails: a key was sent to a parked task: $out"
  case "$out" in *parked*) ;; *) fail "unpark-relaunch-fails: the key refusal does not say the task is parked: $out" ;; esac
  pass "an unpark whose PR merged, whose branch is gone, or whose worker cannot relaunch leaves the task parked and records no steer"
}

test_failed_rollback_names_the_copy_it_still_holds() {
  local dir out fresh
  dir=$(make_lab unpark-rollback-fails)
  park "$dir" >/dev/null 2>"$dir/err" || fail "unpark-rollback-fails: setup park failed: $(cat "$dir/err")"
  fresh="$dir/pool/2/project"
  out=$(FM_TEST_CONTROL_RELAUNCH_RC=1 FM_TEST_TH_RETURN_RC=1 lab_env "$dir" "$dir/root/bin/fm-send.sh" "$ID" "fix the finding" 2>&1) \
    && fail "unpark-rollback-fails: a steer was sent with no relaunched worker: $out"
  case "$out" in *"so it was parked again"*) fail "unpark-rollback-fails: an unfinished rollback was reported as finished: $out" ;; esac
  case "$out" in *"could not be returned"*"$fresh"*|*"$fresh"*"could not be returned"*) ;;
    *) fail "unpark-rollback-fails: the failure does not name the fresh copy still leased: $out" ;; esac
  [ "$(meta_value "$dir" parked_worktree)" = "$fresh" ] || fail "unpark-rollback-fails: the record does not name the copy it still holds"
  FM_HOME="$dir/home" fm_treehouse_slot_owner_state "$fresh" "$ID"
  [ "$FM_TREEHOUSE_SLOT_OWNER" = mine ] || fail "unpark-rollback-fails: the claim on a still-leased copy was dropped"
  pass "a rollback whose slot return fails keeps the claim and names the copy still leased"
}

test_watcher_sweep_parks_and_wakes_once_on_a_report() {
  local dir out i
  dir=$(make_lab watch)
  # A report a failed park left for the sweep to surface; its wake ends the
  # watcher's cycle.
  printf '%s\n' "$ID's agent was stopped to park its copy, but lab failure" > "$dir/home/state/$ID.park-report"
  out=$(lab_env "$dir" env FM_CHECK_INTERVAL=0 FM_POLL=0.02 FM_HEARTBEAT=999999 FM_SIGNAL_GRACE=0 \
    perl -e 'alarm 60; exec @ARGV' "$dir/root/bin/fm-watch.sh" 2>"$dir/watch.err") || fail "watch: the watcher failed: $(cat "$dir/watch.err")"
  [ "$(printf '%s\n' "$out" | grep -c 'check: tree-park: ')" = 1 ] \
    || fail "watch: the sweep's report did not wake the home exactly once: $out"
  [ "$(grep -c 'check: tree-park: ' "$dir/home/state/.wake-queue" 2>/dev/null)" -le 1 ] \
    || fail "watch: the report was queued as more than one wake"
  case "$out" in *"check: tree-park: $ID's agent was stopped to park its copy, but lab failure"*) ;;
    *) fail "watch: the wake does not carry the report: $out" ;; esac
  i=0
  until [ "$(meta_value "$dir" parked)" = 1 ] || [ "$i" -ge 100 ]; do sleep 0.1; i=$((i + 1)); done
  [ "$(meta_value "$dir" parked)" = 1 ] || fail "watch: the watcher's sweep did not park the finished ship: $(cat "$dir/home/state/$ID.park-log" 2>/dev/null)"
  pass "the watcher's check sweep parks a finished ship and wakes once on a park report"
}

test_teardown_after_merge_on_a_parked_task() {
  local dir out
  dir=$(make_lab teardown)
  park "$dir" >/dev/null 2>"$dir/err" || fail "teardown: setup park failed: $(cat "$dir/err")"
  : > "$dir/treehouse.log"
  printf '%s\n' '## In flight' '' '## Queued' '' '## Done' > "$dir/home/data/backlog.md"
  printf 'manual\n' > "$dir/home/config/backlog-backend"
  out=$(lab_env "$dir" "$dir/root/bin/fm-teardown.sh" "$ID" 2>&1) || fail "teardown: cleanup of a parked task failed: $out"
  [ ! -e "$dir/home/state/$ID.meta" ] || fail "teardown: the parked record was not removed"
  ! grep -q '^return' "$dir/treehouse.log" || fail "teardown: cleanup returned a slot the parked task no longer holds"
  [ ! -e "$dir/home/state/$ID.park-attempt" ] && [ ! -e "$dir/home/state/$ID.merge-handoff" ] \
    || fail "teardown: the park records were left behind"
  pass "cleanup of a parked task after its merge removes the record without touching the pool"
}

# make_ready_lab <name>: a ship that finished as a pushed ready branch with no PR
# (the CI slots gate held its opening), as bin/fm-ready-branch.sh records it: no
# pr= lines, no merge handoff or released run, ready_branch= appended, and a done
# line that says so. The forge is unusable here, since no PR exists to ask.
make_ready_lab() {
  local name=$1 dir
  dir=$(make_lab "$name")
  grep -vE '^(pr_at|pr|pr_head)=' "$dir/home/state/$ID.meta" > "$dir/meta.new"
  printf 'ready_branch=%s\n' "$BRANCH" >> "$dir/meta.new"
  cat "$dir/meta.new" > "$dir/home/state/$ID.meta"
  rm -f "$dir/meta.new" "$dir/home/state/$ID.merge-handoff" "$dir/home/state/$ID.nm-released"
  printf 'done [at=1700000100]: branch %s pushed, no PR (CI slots)\n' "$BRANCH" > "$dir/home/state/$ID.status"
  printf '#!/bin/sh\necho "gh must not be asked about a branch with no PR" >&2\nexit 1\n' > "$dir/fakebin/gh"
  # A ready branch never ran a pipeline: `axi status` answers with no run on
  # the copy's branch (the shape tests/fm-crew-state.test.sh pins), unless a
  # case sets FM_TEST_NM_STATUS to stand a run up on it.
  cat > "$dir/fakebin/no-mistakes" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FM_TEST_LAB/nm.log"
[ "${1:-} ${2:-}" = "axi status" ] || exit 2
if [ -z "${FM_TEST_NM_STATUS:-}" ]; then
  printf 'current_branch: %s\nruns_on_current_branch: 0\n' "${FM_TEST_NM_BRANCH:-$(git symbolic-ref --quiet --short HEAD)}"
  exit 0
fi
printf 'current_branch: %s\nruns_on_current_branch: 1\nrun:\n  id: r1\n  branch: %s\n  status: %s\n' \
  "$(git symbolic-ref --quiet --short HEAD)" "$(git symbolic-ref --quiet --short HEAD)" "$FM_TEST_NM_STATUS"
SH
  chmod +x "$dir/fakebin/no-mistakes"
  printf '%s\n' "$dir"
}

test_ready_branch_parks_and_returns_its_copy() {
  local dir head out
  dir=$(make_ready_lab ready-park)
  head=$(git -C "$dir/pool/1/project" rev-parse HEAD)
  mkdir -p "$dir/pool/1/project/.claude"
  printf '{}\n' > "$dir/pool/1/project/.claude/settings.local.json"
  out=$(park "$dir" 2>"$dir/err") || fail "ready-park: a clean pushed ready branch did not park: $(cat "$dir/err")"
  case "$out" in "parked: $ID"*"$BRANCH"*) ;; *) fail "ready-park: park did not name the branch it holds: $out" ;; esac
  [ "$(meta_value "$dir" parked)" = 1 ] || fail "ready-park: the record is not marked parked"
  [ -z "$(meta_value "$dir" worktree)" ] || fail "ready-park: the record still names the returned slot"
  [ "$(meta_value "$dir" parked_head)" = "$head" ] || fail "ready-park: the parked head is not the pushed head"
  [ "$(meta_value "$dir" parked_branch)" = "$BRANCH" ] || fail "ready-park: the parked branch is wrong"
  [ "$(meta_value "$dir" parked_worktree)" = "$dir/pool/1/project" ] || fail "ready-park: the returned slot is not recorded"
  [ "$(meta_value "$dir" ready_branch)" = "$BRANCH" ] || fail "ready-park: the ready branch record was lost"
  [ -z "$(meta_value "$dir" pr)" ] || fail "ready-park: parking invented a PR record"
  grep -qx "$ID exit --stop-background" "$dir/control.log" || fail "ready-park: the agent was not stopped through the control plane"
  grep -qx "return --force $dir/pool/1/project" "$dir/treehouse.log" || fail "ready-park: the slot was not returned"
  [ ! -e "$dir/pool/1/.fm-slot-owner" ] || fail "ready-park: the slot claim was left behind"
  [ ! -e "$dir/pool/1/project/.claude/settings.local.json" ] || fail "ready-park: the harness wiring stayed in the returned slot"
  git -C "$dir/remote.git" rev-parse --verify --quiet "refs/heads/$BRANCH" >/dev/null || fail "ready-park: the pushed branch is gone from the remote"
  [ "$(wc -l < "$dir/home/state/$ID.status" | tr -d ' ')" = 1 ] || fail "ready-park: park wrote to the task's status"
  out=$(lab_env "$dir" "$dir/root/bin/fm-crew-state.sh" "$ID" 2>/dev/null) || true
  case "$out" in "state: done"*"$BRANCH"*parked*) ;; *) fail "ready-park: crew state does not read the parked branch as done: $out" ;; esac
  case "$out" in *"PR  "*|*"PR waits"*) fail "ready-park: crew state describes a branch with no PR as a PR: $out" ;; esac
  out=$(FM_HOME="$dir/home" "$dir/root/bin/fm-ready-branch.sh" list)
  case "$out" in "$ID $BRANCH "*) ;; *) fail "ready-park: the parked branch left the ready-branch list: $out" ;; esac
  pass "a ready branch whose copy is clean and equals its pushed head returns the copy and keeps its record"
}

test_ready_branch_refuses_each_unsafe_copy() {
  local dir
  dir=$(make_ready_lab ready-dirty)
  printf 'edit\n' >> "$dir/pool/1/project/change.txt"
  park "$dir" >/dev/null 2>"$dir/err" && fail "ready-dirty: a tracked edit was parked"
  grep -q 'uncommitted' "$dir/err" || fail "ready-dirty: the refusal does not say why: $(cat "$dir/err")"
  assert_not_parked "$dir" ready-dirty
  [ ! -s "$dir/control.log" ] || fail "ready-dirty: the agent was stopped for an unsafe copy"

  dir=$(make_ready_lab ready-untracked)
  printf 'new\n' > "$dir/pool/1/project/new.txt"
  park "$dir" >/dev/null 2>&1 && fail "ready-untracked: an untracked file was parked"
  assert_not_parked "$dir" ready-untracked

  dir=$(make_ready_lab ready-unpushed)
  git -C "$dir/pool/1/project" commit -q --allow-empty -m unpushed
  park "$dir" >/dev/null 2>"$dir/err" && fail "ready-unpushed: an unpushed commit was parked"
  grep -q 'not on origin' "$dir/err" || fail "ready-unpushed: the refusal does not say why: $(cat "$dir/err")"
  assert_not_parked "$dir" ready-unpushed

  dir=$(make_ready_lab ready-other-branch)
  git -C "$dir/pool/1/project" checkout -q -b fm/other
  git -C "$dir/pool/1/project" push -q origin fm/other
  park "$dir" >/dev/null 2>"$dir/err" && fail "ready-other-branch: a copy on another branch was parked"
  grep -q 'not the recorded ready branch' "$dir/err" || fail "ready-other-branch: the refusal does not say why: $(cat "$dir/err")"
  assert_not_parked "$dir" ready-other-branch

  dir=$(make_ready_lab ready-live-run)
  FM_TEST_NM_STATUS=running park "$dir" >/dev/null 2>"$dir/err" && fail "ready-live-run: a copy under a live run was parked"
  grep -q 'still active' "$dir/err" || fail "ready-live-run: the refusal does not say why: $(cat "$dir/err")"
  assert_not_parked "$dir" ready-live-run

  dir=$(make_ready_lab ready-no-run-elsewhere)
  FM_TEST_NM_BRANCH=fm/other park "$dir" >/dev/null 2>&1 && fail "ready-no-run-elsewhere: a no-run answer for another branch was parked"
  assert_not_parked "$dir" ready-no-run-elsewhere

  dir=$(make_ready_lab ready-steered)
  mkdir -p "$dir/home/state/$ID.inbox"
  printf 'run it now\n' > "$dir/home/state/$ID.inbox/0001.msg"
  park "$dir" >/dev/null 2>&1 && fail "ready-steered: a task with a waiting steer was parked"
  assert_not_parked "$dir" ready-steered

  dir=$(make_ready_lab ready-working)
  printf 'working [at=1700000200]: back at it\n' >> "$dir/home/state/$ID.status"
  park "$dir" >/dev/null 2>&1 && fail "ready-working: a worker that resumed work was parked"
  assert_not_parked "$dir" ready-working

  dir=$(make_ready_lab ready-open-decision)
  printf 'needs-decision [at=1700000200] [key=q1]: which way\n' >> "$dir/home/state/$ID.status"
  park "$dir" >/dev/null 2>&1 && fail "ready-open-decision: a task with an open decision was parked"
  assert_not_parked "$dir" ready-open-decision

  dir=$(make_ready_lab ready-tmux)
  sed -i.bak 's/^backend=herdr$/backend=tmux/' "$dir/home/state/$ID.meta"
  park "$dir" >/dev/null 2>&1 && fail "ready-tmux: a task whose backend cannot relaunch it was parked"
  assert_not_parked "$dir" ready-tmux

  dir=$(make_ready_lab ready-busy)
  "$ROOT/bin/fm-busy-event.sh" apply "$dir/home/state" "$ID" busy --current-gen --source claude-hook --event prompt \
    || fail "ready-busy: could not record a busy agent"
  park "$dir" >/dev/null 2>&1 && fail "ready-busy: a busy agent's copy was parked"
  assert_not_parked "$dir" ready-busy

  dir=$(make_ready_lab ready-unstopped)
  FM_TEST_CONTROL_EXIT_RC=1 park "$dir" >/dev/null 2>&1 && fail "ready-unstopped: a copy was parked without a proven stop"
  assert_not_parked "$dir" ready-unstopped

  dir=$(make_lab no-ready-record)
  grep -vE '^(pr_at|pr|pr_head)=' "$dir/home/state/$ID.meta" > "$dir/meta.new"
  cat "$dir/meta.new" > "$dir/home/state/$ID.meta"
  park "$dir" >/dev/null 2>&1 && fail "no-ready-record: a ship with neither a PR nor a ready branch was parked"
  assert_not_parked "$dir" no-ready-record
  pass "a ready branch with a dirty, untracked, unpushed, off-branch, live-run, steered, resumed, undecided, tmux, busy, or unstopped copy is never parked"
}

# unpark_ready <dir>: the steer that releases a parked branch (ship-landing).
unpark_ready() {
  lab_env "$1" "$1/root/bin/fm-send.sh" "$ID" "the CI slots are open: run /no-mistakes on the branch" 2>&1
}

test_ready_branch_steer_leases_a_fresh_copy_at_the_pushed_branch() {
  local dir head out new
  dir=$(make_ready_lab ready-unpark)
  head=$(git -C "$dir/pool/1/project" rev-parse HEAD)
  park "$dir" >/dev/null 2>"$dir/err" || fail "ready-unpark: setup park failed: $(cat "$dir/err")"
  git -C "$dir/pool/1/project" checkout -q --detach origin/main
  out=$(unpark_ready "$dir") || fail "ready-unpark: the steer to a parked branch failed: $out"
  new=$(meta_value "$dir" worktree)
  [ -n "$new" ] && [ "$new" != "$dir/pool/1/project" ] || fail "ready-unpark: the task was not given a fresh copy: $new"
  [ -z "$(meta_value "$dir" parked)" ] && [ -z "$(meta_value "$dir" parked_head)" ] || fail "ready-unpark: the parked fields stayed on the record"
  [ "$(meta_value "$dir" ready_branch)" = "$BRANCH" ] || fail "ready-unpark: the ready branch record was lost"
  [ "$(git -C "$new" rev-parse HEAD)" = "$head" ] || fail "ready-unpark: the fresh copy is not at the pushed head"
  [ "$(git -C "$new" symbolic-ref --quiet --short HEAD)" = "$BRANCH" ] || fail "ready-unpark: the fresh copy is not on the ready branch"
  grep -qx "relaunch worktree=$new head=$head branch=$BRANCH" "$dir/control.log" \
    || fail "ready-unpark: the worker was not relaunched in the fresh copy: $(cat "$dir/control.log")"
  assert_grep "CI slot" "$dir/relaunch-note" "ready-unpark: the relaunch note does not say the branch waited for a CI slot"
  assert_grep "$BRANCH" "$dir/relaunch-note" "ready-unpark: the relaunch note does not name the branch"
  FM_HOME="$dir/home" fm_treehouse_slot_owner_state "$new" "$ID"
  [ "$FM_TREEHOUSE_SLOT_OWNER" = mine ] || fail "ready-unpark: the fresh slot was not claimed for the task"
  grep -rqF 'run /no-mistakes on the branch' "$dir/home/state/$ID.inbox" || fail "ready-unpark: the steer was not recorded after the relaunch"

  # A branch pushed to since the park is followed, with the forge never asked.
  dir=$(make_ready_lab ready-unpark-moved)
  park "$dir" >/dev/null 2>"$dir/err" || fail "ready-unpark-moved: setup park failed: $(cat "$dir/err")"
  git -C "$dir/project" checkout -q "$BRANCH"
  git -C "$dir/project" commit -q --allow-empty -m moved
  git -C "$dir/project" push -q origin "$BRANCH"
  head=$(git -C "$dir/project" rev-parse HEAD)
  git -C "$dir/project" checkout -q --detach
  out=$(unpark_ready "$dir") || fail "ready-unpark-moved: the steer was refused: $out"
  [ "$(git -C "$(meta_value "$dir" worktree)" rev-parse HEAD)" = "$head" ] || fail "ready-unpark-moved: the fresh copy is not at the moved head"
  assert_grep "moved from" "$dir/relaunch-note" "ready-unpark-moved: the relaunch note does not say the head moved"
  pass "a steer to a parked ready branch leases a fresh copy at the pushed branch and relaunches the worker there"
}

test_ready_branch_refused_unpark_stays_parked() {
  local dir out
  dir=$(make_ready_lab ready-unpark-gone)
  park "$dir" >/dev/null 2>"$dir/err" || fail "ready-unpark-gone: setup park failed: $(cat "$dir/err")"
  git -C "$dir/project" push -q origin --delete "$BRANCH"
  out=$(unpark_ready "$dir") && fail "ready-unpark-gone: a steer was sent although the branch is gone: $out"
  case "$out" in *"$BRANCH is gone"*) ;; *) fail "ready-unpark-gone: the refusal does not say the branch is gone: $out" ;; esac
  assert_stays_parked "$dir" ready-unpark-gone 2

  dir=$(make_ready_lab ready-unpark-relaunch)
  park "$dir" >/dev/null 2>"$dir/err" || fail "ready-unpark-relaunch: setup park failed: $(cat "$dir/err")"
  out=$(FM_TEST_CONTROL_RELAUNCH_RC=1 unpark_ready "$dir") && fail "ready-unpark-relaunch: a steer was sent with no worker: $out"
  [ "$(meta_value "$dir" parked)" = 1 ] && [ -z "$(meta_value "$dir" worktree)" ] || fail "ready-unpark-relaunch: a failed relaunch did not leave the task parked"
  out=$(lab_env "$dir" "$dir/root/bin/fm-send.sh" "$ID" --key Enter 2>&1) && fail "ready-unpark-relaunch: a key was sent to a parked branch: $out"
  case "$out" in *"waits for a CI slot"*) ;; *) fail "ready-unpark-relaunch: the key refusal does not say the branch waits for a CI slot: $out" ;; esac
  pass "an unpark whose branch is gone or whose worker cannot relaunch leaves the branch parked and records no steer"
}

# fm-ready-branch.sh records the parked branch and then gives the copy back
# at once; when the copy cannot be given back it says why and still records.
test_recording_a_ready_branch_returns_the_copy_or_says_why() {
  local dir out
  dir=$(make_ready_lab record-park)
  grep -v '^ready_branch=' "$dir/home/state/$ID.meta" > "$dir/meta.new"
  cat "$dir/meta.new" > "$dir/home/state/$ID.meta"
  out=$(lab_env "$dir" "$dir/root/bin/fm-ready-branch.sh" "$ID" "$BRANCH" 2>&1) || fail "record-park: recording failed: $out"
  [ "$(meta_value "$dir" ready_branch)" = "$BRANCH" ] || fail "record-park: the ready branch was not recorded"
  [ "$(meta_value "$dir" parked)" = 1 ] || fail "record-park: recording did not return the copy: $out"
  grep -qx "return --force $dir/pool/1/project" "$dir/treehouse.log" || fail "record-park: the slot was not returned"
  case "$out" in *"recorded ready branch $BRANCH"*"parked: $ID"*) ;; *) fail "record-park: the output does not report both steps: $out" ;; esac

  # The branch was released, held at the gate and reported again: the record
  # already exists, and the park still runs.
  out=$(unpark_ready "$dir") || fail "record-park: the release steer failed: $out"
  mkdir -p "$dir/home/state/$ID.inbox/handled"
  mv "$dir/home/state/$ID.inbox/"*.msg "$dir/home/state/$ID.inbox/handled/"
  printf 'done [at=%s]: branch %s pushed, no PR (CI slots)\n' "$(( $(date +%s) + 30 ))" "$BRANCH" >> "$dir/home/state/$ID.status"
  out=$(lab_env "$dir" "$dir/root/bin/fm-ready-branch.sh" "$ID" "$BRANCH" 2>&1) || fail "record-park: a repeated record failed: $out"
  case "$out" in *"already records"*"parked: $ID"*) ;; *) fail "record-park: a repeated record did not park again: $out" ;; esac
  [ "$(meta_value "$dir" parked)" = 1 ] || fail "record-park: a repeated record left the copy held"

  dir=$(make_ready_lab record-dirty)
  grep -v '^ready_branch=' "$dir/home/state/$ID.meta" > "$dir/meta.new"
  cat "$dir/meta.new" > "$dir/home/state/$ID.meta"
  printf 'edit\n' >> "$dir/pool/1/project/change.txt"
  out=$(lab_env "$dir" "$dir/root/bin/fm-ready-branch.sh" "$ID" "$BRANCH" 2>&1) || fail "record-dirty: a refused park failed the record: $out"
  [ "$(meta_value "$dir" ready_branch)" = "$BRANCH" ] || fail "record-dirty: the ready branch was not recorded"
  case "$out" in *"copy kept"*"uncommitted"*) ;; *) fail "record-dirty: the output does not say why the copy was kept: $out" ;; esac
  assert_not_parked "$dir" record-dirty
  pass "recording a ready branch returns its copy at once, parks again on a repeat record, and says why when it keeps the copy"
}

# A direct park spends the done line's one attempt as a sweep park does, so a
# sweep that runs after the release relaunched the worker but before its steer
# is recorded does not stop the fresh worker to park it again.
test_ready_branch_direct_park_spends_the_sweep_attempt() {
  local dir out
  dir=$(make_ready_lab ready-direct-attempt)
  park "$dir" >/dev/null 2>"$dir/err" || fail "ready-direct-attempt: setup park failed: $(cat "$dir/err")"
  out=$(lab_env "$dir" "$dir/root/bin/fm-tree-park.sh" unpark "$ID" 2>&1) || fail "ready-direct-attempt: unpark failed: $out"
  [ -n "$(meta_value "$dir" worktree)" ] && [ -z "$(meta_value "$dir" parked)" ] || fail "ready-direct-attempt: unpark did not give a fresh copy"
  : > "$dir/control.log"
  lab_env "$dir" "$dir/root/bin/fm-tree-park.sh" sweep >/dev/null 2>&1 || fail "ready-direct-attempt: the sweep failed"
  [ ! -e "$dir/home/state/$ID.park-log" ] || fail "ready-direct-attempt: the sweep started a park of the released branch: $(cat "$dir/home/state/$ID.park-log")"
  [ -z "$(meta_value "$dir" parked)" ] || fail "ready-direct-attempt: the sweep parked the just-released branch again"
  ! grep -q 'exit' "$dir/control.log" || fail "ready-direct-attempt: the sweep stopped the relaunched worker: $(cat "$dir/control.log")"
  [ "$(grep -c '^return' "$dir/treehouse.log")" = 1 ] || fail "ready-direct-attempt: the copy was returned again: $(cat "$dir/treehouse.log")"
  pass "a direct park spends the done line's attempt, so a sweep during a release leaves the relaunched worker alone"
}

# The sweep spends one attempt per done line, so a branch that is released, hits
# the gate again and reports a new done line is parked again.
test_ready_branch_sweep_parks_again_after_a_new_done_line() {
  local dir i out
  dir=$(make_ready_lab ready-sweep)
  lab_env "$dir" "$dir/root/bin/fm-tree-park.sh" sweep >/dev/null 2>&1 || fail "ready-sweep: the sweep failed"
  i=0
  until [ "$(meta_value "$dir" parked)" = 1 ] || [ "$i" -ge 100 ]; do sleep 0.1; i=$((i + 1)); done
  [ "$(meta_value "$dir" parked)" = 1 ] || fail "ready-sweep: the sweep did not park the ready branch: $(cat "$dir/home/state/$ID.park-log" 2>/dev/null)"
  lab_env "$dir" "$dir/root/bin/fm-tree-park.sh" sweep >/dev/null 2>&1 || fail "ready-sweep: a second sweep failed"
  [ "$(grep -c '^return' "$dir/treehouse.log")" = 1 ] || fail "ready-sweep: the copy was returned more than once"
  out=$(unpark_ready "$dir") || fail "ready-sweep: the release steer failed: $out"
  # The worker took the steer, ran its gate check, held, and reported again.
  mkdir -p "$dir/home/state/$ID.inbox/handled"
  mv "$dir/home/state/$ID.inbox/"*.msg "$dir/home/state/$ID.inbox/handled/"
  printf 'done [at=%s]: branch %s pushed, no PR (CI slots)\n' "$(( $(date +%s) + 30 ))" "$BRANCH" >> "$dir/home/state/$ID.status"
  lab_env "$dir" "$dir/root/bin/fm-tree-park.sh" sweep >/dev/null 2>&1 || fail "ready-sweep: the sweep after the release failed"
  i=0
  until [ "$(meta_value "$dir" parked)" = 1 ] || [ "$i" -ge 100 ]; do sleep 0.1; i=$((i + 1)); done
  [ "$(meta_value "$dir" parked)" = 1 ] || fail "ready-sweep: a released branch that reported again was not parked again: $(cat "$dir/home/state/$ID.park-log" 2>/dev/null)"
  [ "$(grep -c "^return" "$dir/treehouse.log")" = 2 ] || fail "ready-sweep: the second park did not return its copy: $(cat "$dir/treehouse.log")"
  pass "the sweep parks a ready branch once per done line and again after a release reports a new one"
}

# Cleanup of a ready branch is the same whether its copy is held or parked: the
# branch stays on the remote, which is what makes the copy safe to give up.
# Parking adds no discard path, and a parked record has no slot to return.
test_teardown_of_a_parked_ready_branch_matches_an_unparked_one() {
  local dir out mode
  for mode in plain parked; do
    dir=$(make_ready_lab "ready-teardown-$mode")
    [ "$mode" = plain ] || park "$dir" >/dev/null 2>"$dir/err" || fail "ready-teardown-$mode: setup park failed: $(cat "$dir/err")"
    : > "$dir/treehouse.log"
    printf '%s\n' '## In flight' '' '## Queued' '' '## Done' > "$dir/home/data/backlog.md"
    printf 'manual\n' > "$dir/home/config/backlog-backend"
    out=$(lab_env "$dir" "$dir/root/bin/fm-teardown.sh" "$ID" 2>&1) || fail "ready-teardown-$mode: cleanup failed: $out"
    [ ! -e "$dir/home/state/$ID.meta" ] || fail "ready-teardown-$mode: the record was not removed"
    git -C "$dir/remote.git" rev-parse --verify --quiet "refs/heads/$BRANCH" >/dev/null \
      || fail "ready-teardown-$mode: cleanup deleted the pushed branch"
    if [ "$mode" = parked ]; then
      ! grep -q '^return' "$dir/treehouse.log" || fail "ready-teardown-parked: cleanup returned a slot the parked task no longer holds"
    else
      grep -qx "return --force $dir/pool/1/project" "$dir/treehouse.log" || fail "ready-teardown-plain: cleanup did not return the held slot"
    fi
  done
  pass "cleanup of a parked ready branch leaves the pushed branch and the pool alone, as for a held copy"
}

# hold_lock <lock-path>: a live process that holds the lock until killed. Sets
# HELD_PID. The holder is a bash that execs sleep, so the pid the lock records
# stays the pid to kill.
hold_lock() {
  local lock=$1 i=0
  bash -c '. "$1/bin/fm-wake-lib.sh"; fm_lock_try_acquire "$2" || exit 1; exec sleep 120' _ "$ROOT" "$lock" &
  HELD_PID=$!
  until [ -e "$lock" ] || [ "$i" -ge 100 ]; do sleep 0.1; i=$((i + 1)); done
  [ -e "$lock" ] || fail "could not hold $lock"
}

release_held() {
  kill "$HELD_PID" 2>/dev/null || true
  wait "$HELD_PID" 2>/dev/null || true
}

# The lifecycle lock is taken before the agent is stopped: a task whose lock
# another action holds keeps its running agent and its copy for this sweep.
test_busy_lifecycle_lock_leaves_the_agent_running() {
  local dir
  dir=$(make_lab lock-busy)
  cp "$dir/home/state/$ID.merge-handoff" "$dir/home/state/$ID.park-attempt"
  hold_lock "$dir/home/state/.control-$ID.lock"
  park "$dir" >/dev/null 2>"$dir/err" && { release_held; fail "lock-busy: a task whose lifecycle lock was held was parked"; }
  release_held
  grep -q "another lifecycle action is running" "$dir/err" || fail "lock-busy: park did not say why it skipped: $(cat "$dir/err")"
  [ ! -s "$dir/control.log" ] || fail "lock-busy: the agent was stopped or relaunched while the lock was busy: $(cat "$dir/control.log")"
  assert_not_parked "$dir" lock-busy
  [ ! -e "$dir/home/state/$ID.park-attempt" ] || fail "lock-busy: a busy lock spent the handoff's park attempt"
  [ ! -e "$dir/home/state/$ID.park-report" ] || fail "lock-busy: a skipped park left a failure report: $(cat "$dir/home/state/$ID.park-report")"
  pass "a busy lifecycle lock skips the park before the agent is stopped and frees the attempt for a later sweep"
}

# The stop runs under the lock park took, so no other action can start in the
# gap between the stop and the return.
test_park_holds_the_lifecycle_lock_across_the_stop() {
  local dir owner held
  dir=$(make_lab lock-held)
  park "$dir" >/dev/null 2>"$dir/err" || fail "lock-held: park failed: $(cat "$dir/err")"
  owner=$(sed -n 's/^exit lock-owner=\([0-9]*\) .*/\1/p' "$dir/control-lock.log")
  held=$(sed -n 's/^exit .* held-by=\([0-9]*\)$/\1/p' "$dir/control-lock.log")
  [ -n "$owner" ] || fail "lock-held: the lifecycle lock was not held while the agent was stopped: $(cat "$dir/control-lock.log")"
  [ "$owner" = "$held" ] || fail "lock-held: the stop was not told which process holds the lock ($owner vs $held)"
  [ ! -e "$dir/home/state/.control-$ID.lock" ] || fail "lock-held: park left the lifecycle lock behind"
  pass "park holds the task's lifecycle lock across the agent stop and hands the stop its holder"
}

# A step that refuses after the stop must not leave the task stopped: the copy
# is still held, so the agent comes back in it with a note, and the reason is
# reported once.
test_refusal_after_the_stop_relaunches_the_agent() {
  local dir out
  # A project lock another slot allocation holds past the bounded wait.
  dir=$(make_lab after-lock)
  cp "$dir/home/state/$ID.merge-handoff" "$dir/home/state/$ID.park-attempt"
  # shellcheck disable=SC2016 # $1 and $2 expand in the inner shell
  hold_lock "$(lab_env "$dir" bash -c '. "$1/bin/fm-wake-lib.sh"; fm_treehouse_project_lock_path "$2"' _ "$dir/root" "$dir/project")"
  FM_PARK_PROJECT_LOCK_WAIT=1 park "$dir" >/dev/null 2>"$dir/err" && { release_held; fail "after-lock: a park with the project lock held succeeded"; }
  release_held
  grep -q "^relaunch " "$dir/control.log" || fail "after-lock: the stopped agent was not relaunched: $(cat "$dir/control.log")"
  grep -q "^relaunch lock-owner=[0-9][0-9]* held-by=[0-9][0-9]*$" "$dir/control-lock.log" || fail "after-lock: the relaunch did not run under the lifecycle lock"
  grep -q "waited for a CI slot\|returned to the pool" "$dir/relaunch-note" 2>/dev/null || fail "after-lock: the relaunched worker got no note about the park"
  assert_not_parked "$dir" after-lock
  [ ! -e "$dir/home/state/$ID.park-attempt" ] || fail "after-lock: a busy project lock spent the park attempt"
  out=$(lab_env "$dir" "$dir/root/bin/fm-tree-park.sh" sweep 2>&1) || true
  case "$out" in *"$ID"*"project lock"*"relaunched"*) ;; *) fail "after-lock: the reason was not reported: $out" ;; esac

  # A copy that changed while the agent was exiting is unsafe work: relaunch,
  # keep the attempt spent.
  dir=$(make_lab after-dirty)
  cp "$dir/home/state/$ID.merge-handoff" "$dir/home/state/$ID.park-attempt"
  FM_TEST_CONTROL_EXIT_HOOK="printf 'late\n' >> '$dir/pool/1/project/change.txt'" park "$dir" >/dev/null 2>"$dir/err" \
    && fail "after-dirty: a copy that changed during the stop was parked"
  grep -q "^relaunch " "$dir/control.log" || fail "after-dirty: the stopped agent was not relaunched: $(cat "$dir/control.log")"
  assert_not_parked "$dir" after-dirty
  [ -e "$dir/home/state/$ID.park-attempt" ] || fail "after-dirty: unsafe work freed its attempt for endless retries"

  # A relaunch that fails is reported with the command that finishes it.
  dir=$(make_lab after-relaunch-fails)
  FM_TEST_CONTROL_RELAUNCH_RC=1 FM_TEST_CONTROL_EXIT_HOOK="printf 'late\n' >> '$dir/pool/1/project/change.txt'" park "$dir" >/dev/null 2>"$dir/err" \
    && fail "after-relaunch-fails: a copy that changed during the stop was parked"
  { grep -q "could not be relaunched" "$dir/err" && grep -q "fm-control.sh $ID relaunch" "$dir/err"; } \
    || fail "after-relaunch-fails: the failed relaunch was not named with its command: $(cat "$dir/err")"
  pass "a refusal after the stop relaunches the agent in its copy, reports why, and names the command when that fails"
}


# --- idle stop (FLEET-401) ---------------------------------------------------

# make_wait_lab <name> <status-line>: a lab task that is no park candidate (no
# merge handoff) whose only status line is <status-line>, long quiet and idle.
make_wait_lab() {
  local dir
  dir=$(make_lab "$1")
  rm -f "$dir/home/state/$ID.merge-handoff" "$dir/home/state/$ID.nm-released"
  printf '%s\n' "$2" > "$dir/home/state/$ID.status"
  printf '%s\n' "$dir"
}

stop_task() {  # <dir>
  lab_env "$1" "$1/root/bin/fm-tree-park.sh" stop "$ID"
}

assert_not_stopped() {  # <dir> <label>
  [ ! -e "$1/home/state/$ID.idle-stop" ] || fail "$2: a stop record was written"
  ! grep -q " exit" "$1/control.log" || fail "$2: the agent was stopped: $(cat "$1/control.log")"
}

test_idle_stop_stops_a_worker_waiting_on_something_outside_it() {
  local dir out tag
  for tag in '[cause=external]' '[dep=pr/o/r/7]' '[wait=admission]'; do
    dir=$(make_wait_lab "stop-$(printf '%s' "$tag" | tr -dc '[:lower:]')" "paused [at=1700000100] $tag: waiting for admission")
    out=$(stop_task "$dir" 2>"$dir/err") || fail "stop $tag: a worker waiting on something outside it was not stopped: $(cat "$dir/err")"
    case "$out" in "stopped: $ID"*) ;; *) fail "stop $tag: stop did not report: $out" ;; esac
    grep -qx "$ID exit" "$dir/control.log" || fail "stop $tag: the agent was not stopped through the control plane with a plain exit"
    assert_grep "$tag" "$dir/home/state/$ID.idle-stop" "stop $tag: the record does not hold the declaring line"
    [ "$(meta_value "$dir" worktree)" = "$dir/pool/1/project" ] || fail "stop $tag: the record stopped naming its copy"
    [ -z "$(meta_value "$dir" parked)" ] || fail "stop $tag: the task was marked parked"
    ! grep -q '^return' "$dir/treehouse.log" || fail "stop $tag: the copy was returned to the pool"
    [ "$(wc -l < "$dir/home/state/$ID.status" | tr -d ' ')" = 1 ] || fail "stop $tag: stop wrote to the task's status"
    out=$(lab_env "$dir" "$dir/root/bin/fm-crew-state.sh" "$ID" 2>/dev/null) || true
    case "$out" in "state: paused"*"source: idle-stop"*) ;; *) fail "stop $tag: crew state does not read the stopped worker's declared wait: $out" ;; esac
  done
  pass "a worker idle on a declared external wait has its agent stopped, keeping its copy, record, and status"
}

test_idle_stop_refuses_each_near_miss() {
  local dir msg
  dir=$(make_wait_lab stop-job 'paused [at=1700000100] [wait=job] [cause=external]: boat run, then admission')
  stop_task "$dir" >/dev/null 2>"$dir/err" && fail "stop-job: a worker waiting on its own job was stopped"
  assert_grep "no external wait" "$dir/err" "stop-job: the refusal does not say why"
  assert_not_stopped "$dir" stop-job

  dir=$(make_wait_lab stop-plain 'paused [at=1700000100]: boat.dev focused rerun running')
  stop_task "$dir" >/dev/null 2>&1 && fail "stop-plain: an untagged pause was stopped"
  assert_not_stopped "$dir" stop-plain

  dir=$(make_wait_lab stop-tag-in-note 'paused [at=1700000100]: waiting, see [dep=pr/o/r/7] later')
  stop_task "$dir" >/dev/null 2>&1 && fail "stop-tag-in-note: a tag in the note text was read as a declaration"
  assert_not_stopped "$dir" stop-tag-in-note

  dir=$(make_wait_lab stop-working 'working [at=1700000100]: building')
  stop_task "$dir" >/dev/null 2>&1 && fail "stop-working: a working worker was stopped"
  assert_not_stopped "$dir" stop-working

  dir=$(make_wait_lab stop-decision 'paused [at=1700000100] [cause=external]: waiting')
  printf 'needs-decision [at=1700000110] [key=q1]: pick one\n' >> "$dir/home/state/$ID.status"
  stop_task "$dir" >/dev/null 2>&1 && fail "stop-decision: a worker with an open decision was stopped"
  assert_not_stopped "$dir" stop-decision

  dir=$(make_wait_lab stop-unread 'paused [at=1700000100] [cause=external]: waiting')
  mkdir -p "$dir/home/state/$ID.inbox"
  printf 'restack\n' > "$dir/home/state/$ID.inbox/0001.msg"
  stop_task "$dir" >/dev/null 2>&1 && fail "stop-unread: a worker with an unread steer was stopped"
  assert_not_stopped "$dir" stop-unread

  dir=$(make_wait_lab stop-steered 'paused [at=1700000100] [cause=external]: waiting')
  mkdir -p "$dir/home/state/$ID.inbox/handled"
  msg="$dir/home/state/$ID.inbox/handled/0001.msg"
  printf 'schema=fm-task-inbox.v1\nat=%s\n--\nrestack\n' "$(date -u -d '@1700000200' +%Y-%m-%dT%H:%M:%SZ)" > "$msg"
  stop_task "$dir" >/dev/null 2>&1 && fail "stop-steered: a worker steered since its line was stopped"
  assert_not_stopped "$dir" stop-steered

  dir=$(make_wait_lab stop-recent "paused [at=$(date +%s)] [cause=external]: waiting")
  stop_task "$dir" >/dev/null 2>"$dir/err" && fail "stop-recent: a worker quiet for less than the window was stopped"
  assert_grep "quiet for less than" "$dir/err" "stop-recent: the refusal does not say why"
  assert_not_stopped "$dir" stop-recent

  dir=$(make_wait_lab stop-turn 'paused [at=1700000100] [cause=external]: waiting')
  : > "$dir/home/state/$ID.turn-ended"
  stop_task "$dir" >/dev/null 2>&1 && fail "stop-turn: a worker whose turn just ended was stopped"
  assert_not_stopped "$dir" stop-turn

  dir=$(make_wait_lab stop-busy 'paused [at=1700000100] [cause=external]: waiting')
  "$ROOT/bin/fm-busy-event.sh" apply "$dir/home/state" "$ID" busy --current-gen --source claude-hook --event prompt \
    || fail "stop-busy: could not record a busy agent"
  stop_task "$dir" >/dev/null 2>&1 && fail "stop-busy: a busy agent was stopped"
  assert_not_stopped "$dir" stop-busy

  dir=$(make_wait_lab stop-run 'paused [at=1700000100] [cause=external]: waiting')
  FM_TEST_NM_STATUS=running stop_task "$dir" >/dev/null 2>&1 && fail "stop-run: a worker with a live no-mistakes run was stopped"
  assert_not_stopped "$dir" stop-run

  dir=$(make_wait_lab stop-secondmate 'paused [at=1700000100] [cause=external]: waiting')
  sed -i 's/^kind=ship$/kind=secondmate/' "$dir/home/state/$ID.meta"
  stop_task "$dir" >/dev/null 2>&1 && fail "stop-secondmate: a second mate was stopped"
  assert_not_stopped "$dir" stop-secondmate

  dir=$(make_wait_lab stop-unproven 'paused [at=1700000100] [cause=external]: waiting')
  FM_TEST_CONTROL_EXIT_RC=1 stop_task "$dir" >/dev/null 2>&1 && fail "stop-unproven: an unproven stop reported success"
  [ ! -e "$dir/home/state/$ID.idle-stop" ] || fail "stop-unproven: an unproven stop kept its record"
  pass "a job wait, an untagged pause, a note-only tag, working, an open decision, a steer, a recent line or turn, a busy agent, a live run, a second mate, or an unproven stop is never recorded as stopped"
}

test_idle_stop_covers_only_this_homes_own_merges() {
  local dir
  dir=$(make_wait_lab stop-merger "done [at=1700000100]: PR $URL checks green")
  printf '%s\n' '- project [no-mistakes] - fixture (added 2026-01-01)' > "$dir/home/data/projects.md"
  stop_task "$dir" >/dev/null 2>"$dir/err" || fail "stop-merger: a done ship whose PR this home merges was not stopped: $(cat "$dir/err")"
  grep -qx "$ID exit" "$dir/control.log" || fail "stop-merger: the agent was not stopped"
  case "$(lab_env "$dir" "$dir/root/bin/fm-crew-state.sh" "$ID" 2>/dev/null)" in
    "state: done"*"source: idle-stop"*) ;;
    *) fail "stop-merger: crew state does not read the stopped done ship as done" ;;
  esac

  dir=$(make_wait_lab stop-other-merger "done [at=1700000100]: PR $URL checks green")
  stop_task "$dir" >/dev/null 2>"$dir/err" && fail "stop-other-merger: a done ship another home merges was stopped"
  assert_grep "another home merges its PR" "$dir/err" "stop-other-merger: the refusal does not say why"
  assert_not_stopped "$dir" stop-other-merger

  dir=$(make_lab stop-handed)
  stop_task "$dir" >/dev/null 2>"$dir/err" && fail "stop-handed: a handed lane was stopped rather than left to park"
  assert_grep "handed to another home's merger" "$dir/err" "stop-handed: the refusal does not say why"
  assert_not_stopped "$dir" stop-handed
  pass "a done ship is stopped only when this home merges its PR; a handed lane is left to park"
}

test_idle_stop_sweep_attempts_each_line_once() {
  local dir i
  dir=$(make_wait_lab stop-sweep 'paused [at=1700000100] [cause=external]: waiting')
  lab_env "$dir" "$dir/root/bin/fm-tree-park.sh" sweep >/dev/null 2>&1 || fail "stop-sweep: the sweep failed"
  i=0
  # The stop record is written before the agent exit, so wait for the stop's last line.
  until grep -q "^stopped: $ID " "$dir/home/state/$ID.park-log" 2>/dev/null || [ "$i" -ge 100 ]; do sleep 0.1; i=$((i + 1)); done
  grep -q "^stopped: $ID " "$dir/home/state/$ID.park-log" 2>/dev/null || fail "stop-sweep: the detached stop never finished: $(cat "$dir/home/state/$ID.park-log" 2>/dev/null)"
  [ -f "$dir/home/state/$ID.idle-stop" ] || fail "stop-sweep: the stop kept no record"
  rm -f "$dir/home/state/$ID.idle-stop"
  : > "$dir/control.log"
  lab_env "$dir" "$dir/root/bin/fm-tree-park.sh" sweep >/dev/null 2>&1 || fail "stop-sweep: a second sweep failed"
  sleep 0.5
  ! grep -q " exit" "$dir/control.log" || fail "stop-sweep: the same line was attempted twice"
  pass "the watcher sweep stops an idle waiting worker once per declaring line"
}

test_steer_relaunches_a_stopped_worker_in_its_copy() {
  local dir out
  dir=$(make_wait_lab stop-steer 'paused [at=1700000100] [cause=external]: waiting')
  stop_task "$dir" >/dev/null 2>"$dir/err" || fail "stop-steer: setup stop failed: $(cat "$dir/err")"
  out=$(lab_env "$dir" "$dir/root/bin/fm-send.sh" "$ID" "admission passed, hand it off" 2>&1) \
    || fail "stop-steer: the steer to a stopped task failed: $out"
  grep -q "^$ID relaunch --note-file .* --reason idle-stop$" "$dir/control.log" || fail "stop-steer: the worker was not relaunched with its reason: $(cat "$dir/control.log")"
  grep -q "^relaunch worktree=$dir/pool/1/project " "$dir/control.log" || fail "stop-steer: the worker was not relaunched in its own copy"
  [ ! -e "$dir/home/state/$ID.idle-stop" ] || fail "stop-steer: the stop record survived the relaunch"
  ! grep -q '^get' "$dir/treehouse.log" || fail "stop-steer: a fresh copy was leased for a task that kept its own"
  grep -rqF 'admission passed' "$dir/home/state/$ID.inbox" || fail "stop-steer: the steer was not recorded"

  dir=$(make_wait_lab stop-race 'paused [at=1700000100] [cause=external]: waiting')
  stop_task "$dir" >/dev/null 2>&1 || fail "stop-race: setup stop failed"
  mkdir -p "$dir/home/state/$ID.inbox"
  printf 'raced\n' > "$dir/home/state/$ID.inbox/0001.msg"
  lab_env "$dir" "$dir/root/bin/fm-tree-park.sh" sweep >/dev/null 2>&1 || fail "stop-race: the sweep failed"
  i=0
  until [ ! -e "$dir/home/state/$ID.idle-stop" ] || [ "$i" -ge 100 ]; do sleep 0.1; i=$((i + 1)); done
  [ ! -e "$dir/home/state/$ID.idle-stop" ] || fail "stop-race: a stopped worker with an unread steer was not relaunched: $(cat "$dir/home/state/$ID.park-log" 2>/dev/null)"

  dir=$(make_wait_lab stop-relaunch-fails 'paused [at=1700000100] [cause=external]: waiting')
  stop_task "$dir" >/dev/null 2>&1 || fail "stop-relaunch-fails: setup stop failed"
  FM_TEST_CONTROL_RELAUNCH_RC=1 lab_env "$dir" "$dir/root/bin/fm-tree-park.sh" unpark "$ID" >/dev/null 2>&1 \
    && fail "stop-relaunch-fails: a failed relaunch reported success"
  [ -f "$dir/home/state/$ID.idle-stop" ] || fail "stop-relaunch-fails: a failed relaunch dropped the stop record"
  pass "a steer relaunches a stopped worker in its own copy, a raced steer is caught by the sweep, and a failed relaunch keeps it stopped"
}

# Item 2: a handed lane whose agent the idle stop already stopped reads
# `unknown missing`; its record proves the stop, so it still parks.
test_park_accepts_an_agent_the_idle_stop_stopped() {
  local dir
  dir=$(make_lab park-stopped)
  rm -f "$dir/home/state/$ID.busy-state" "$dir/home/state/$ID.busy-gen"
  printf 'paused [at=1700000090] [cause=external]: waiting\n' > "$dir/home/state/$ID.idle-stop"
  park "$dir" >/dev/null 2>"$dir/err" || fail "park-stopped: a handed lane the idle stop stopped was not parked: $(cat "$dir/err")"
  [ "$(meta_value "$dir" parked)" = 1 ] || fail "park-stopped: the record is not marked parked"
  [ ! -e "$dir/home/state/$ID.idle-stop" ] || fail "park-stopped: the stop record outlived the park"

  dir=$(make_lab park-missing)
  rm -f "$dir/home/state/$ID.busy-state" "$dir/home/state/$ID.busy-gen"
  park "$dir" >/dev/null 2>"$dir/err" && fail "park-missing: an agent reading unknown missing with no stop record was parked"
  assert_grep "unknown missing" "$dir/err" "park-missing: the refusal is not the unknown-missing verdict"
  assert_not_parked "$dir" park-missing

  dir=$(make_lab park-stopped-fails)
  rm -f "$dir/home/state/$ID.busy-state" "$dir/home/state/$ID.busy-gen"
  printf 'paused [at=1700000090] [cause=external]: waiting\n' > "$dir/home/state/$ID.idle-stop"
  FM_TEST_TH_RETURN_RC=1 park "$dir" >/dev/null 2>&1 && fail "park-stopped-fails: a failed return reported success"
  ! grep -q '^relaunch' "$dir/control.log" || fail "park-stopped-fails: a failed park relaunched an agent the idle stop had stopped"
  [ -f "$dir/home/state/$ID.idle-stop" ] || fail "park-stopped-fails: the stop record was dropped"
  pass "park accepts an agent the idle stop stopped, refuses one with no record, and keeps it stopped when the park fails"
}

# Claude opens its background-task exit picker for an agent whose background
# work still runs; the stop cancels the exit with Escape and keeps that work.
test_idle_stop_backs_out_of_the_background_work_picker() {
  local dir
  dir=$(make_wait_lab stop-background 'paused [at=1700000100] [cause=external]: waiting on CI')
  cat > "$dir/root/bin/fm-send.sh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FM_TEST_LAB/send.log"
SH
  chmod +x "$dir/root/bin/fm-send.sh"
  FM_TEST_CONTROL_EXIT_RC=3 stop_task "$dir" >/dev/null 2>"$dir/err" && fail "stop-background: a worker with background work was reported stopped"
  assert_grep "background work" "$dir/err" "stop-background: the refusal does not say why"
  grep -qx "$ID --key Escape" "$dir/send.log" || fail "stop-background: the exit picker was not cancelled with Escape: $(cat "$dir/send.log" 2>/dev/null)"
  ! grep -q -- '--stop-background' "$dir/control.log" || fail "stop-background: the idle stop asked to stop background work"
  [ ! -e "$dir/home/state/$ID.idle-stop" ] || fail "stop-background: a stop record was kept for a running agent"
  pass "an idle stop that meets Claude's background-work picker cancels it with Escape and leaves the agent running"
}

# A steer that raced the stop and whose relaunch fails is reported once, and
# the same unread message is not retried on every sweep.
test_raced_steer_relaunch_failure_is_reported_once() {
  local dir out i
  dir=$(make_wait_lab stop-race-fails 'paused [at=1700000100] [cause=external]: waiting')
  stop_task "$dir" >/dev/null 2>&1 || fail "stop-race-fails: setup stop failed"
  mkdir -p "$dir/home/state/$ID.inbox"
  printf 'raced\n' > "$dir/home/state/$ID.inbox/0001.msg"
  : > "$dir/control.log"
  FM_TEST_CONTROL_RELAUNCH_RC=1 lab_env "$dir" "$dir/root/bin/fm-tree-park.sh" sweep >/dev/null 2>&1 || fail "stop-race-fails: the sweep failed"
  i=0
  until [ -s "$dir/home/state/$ID.park-report" ] || [ "$i" -ge 100 ]; do sleep 0.1; i=$((i + 1)); done
  [ -s "$dir/home/state/$ID.park-report" ] || fail "stop-race-fails: the failed relaunch was not reported: $(cat "$dir/home/state/$ID.park-log" 2>/dev/null)"
  out=$(FM_TEST_CONTROL_RELAUNCH_RC=1 lab_env "$dir" "$dir/root/bin/fm-tree-park.sh" sweep 2>&1) || true
  case "$out" in *"$ID's stopped worker could not be relaunched"*) ;; *) fail "stop-race-fails: the sweep did not report the failed relaunch: $out" ;; esac
  out=$(FM_TEST_CONTROL_RELAUNCH_RC=1 lab_env "$dir" "$dir/root/bin/fm-tree-park.sh" sweep 2>&1) || true
  case "$out" in *"could not be relaunched"*) fail "stop-race-fails: the failure was reported twice: $out" ;; esac
  sleep 0.5
  [ "$(grep -c "^$ID relaunch" "$dir/control.log")" = 1 ] || fail "stop-race-fails: the same steer was retried: $(cat "$dir/control.log")"
  [ -f "$dir/home/state/$ID.idle-stop" ] || fail "stop-race-fails: a failed relaunch dropped the stop record"
  pass "a raced steer whose relaunch fails is reported once by the sweep and not retried for the same message"
}

# A home whose supervision host runs engages the lease guard: fm-send holds the
# home-wide lease-command lock, and the real fm-control takes that same lock
# before it relaunches. A steer to a stopped or parked task must not hold it
# across the unpark, or the relaunch waits on its own caller for ever.
# guard_control <dir>: wrap the control stub so it takes the lease guard for
# the task first, as bin/fm-control.sh does, and engage the guard in the home.
guard_control() {
  local dir=$1
  mv "$dir/root/bin/fm-control.sh" "$dir/root/bin/fm-control-stub.sh"
  cat > "$dir/root/bin/fm-control.sh" <<'SH'
#!/usr/bin/env bash
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
STATE=$FM_HOME/state
. "$SCRIPT_DIR/fm-lease-lib.sh"
fm_lease_guard "$1" "lifecycle control (fm-control)"
trap fm_lease_guard_release EXIT
"$SCRIPT_DIR/fm-control-stub.sh" "$@"
SH
  chmod +x "$dir/root/bin/fm-control.sh"
  touch "$dir/home/config/supervision-host"
}

test_steer_unpark_does_not_hold_the_lease_lock_over_the_relaunch() {
  local dir out
  dir=$(make_wait_lab lease-stop 'paused [at=1700000100] [cause=external]: waiting')
  stop_task "$dir" >/dev/null 2>"$dir/err" || fail "lease-stop: setup stop failed: $(cat "$dir/err")"
  guard_control "$dir"
  out=$(timeout 30 env FM_TEST_LAB="$dir" FM_HOME="$dir/home" FM_ROOT_OVERRIDE="$dir/root" FM_CONFIG_OVERRIDE="$dir/home/config" \
    PATH="$dir/fakebin:$PATH" "$dir/root/bin/fm-send.sh" "$ID" "admission passed, hand it off" 2>&1) \
    || fail "lease-stop: the steer to a stopped task did not return: $out"
  grep -q "^$ID relaunch --note-file" "$dir/control.log" || fail "lease-stop: the worker was not relaunched: $(cat "$dir/control.log")"
  [ ! -e "$dir/home/state/$ID.idle-stop" ] || fail "lease-stop: the stop record survived the relaunch"
  grep -rqF 'admission passed' "$dir/home/state/$ID.inbox" || fail "lease-stop: the steer was not recorded"

  dir=$(make_lab lease-park)
  park "$dir" >/dev/null 2>"$dir/err" || fail "lease-park: setup park failed: $(cat "$dir/err")"
  guard_control "$dir"
  out=$(timeout 30 env FM_TEST_LAB="$dir" FM_HOME="$dir/home" FM_ROOT_OVERRIDE="$dir/root" FM_CONFIG_OVERRIDE="$dir/home/config" \
    PATH="$dir/fakebin:$PATH" "$dir/root/bin/fm-send.sh" "$ID" "restack onto main" 2>&1) \
    || fail "lease-park: the steer to a parked task did not return: $out"
  grep -q "^relaunch worktree=" "$dir/control.log" || fail "lease-park: the worker was not relaunched: $(cat "$dir/control.log")"
  [ "$(meta_value "$dir" parked)" != 1 ] || fail "lease-park: the task stayed parked"
  grep -rqF 'restack onto main' "$dir/home/state/$ID.inbox" || fail "lease-park: the steer was not recorded"
  pass "a steer that unparks a stopped or parked task lets the relaunch take the lease guard"
}

# A captain-held, finished lane (FLEET: PR 9716 held a slot 2 h 23 m): its merger
# is another home, so bin/fm-pr-check.sh hands nothing over while the captain's
# call is open, and no merge-handoff record exists. The slot still goes back.
# make_held_lab <name>: a lab with no handoff or release record, the ready
# evidence at the PR head, and a captain-hold stub that reads open while
# $dir/hold-open exists.
make_held_lab() {
  local name=$1 dir head
  dir=$(make_lab "$name")
  head=$(cat "$dir/gh-head")
  rm -f "$dir/home/state/$ID.merge-handoff" "$dir/home/state/$ID.nm-released"
  sed -i.bak "/^pr_at=/i ready_evidence=pass $head $URL" "$dir/home/state/$ID.meta"
  rm -f "$dir/home/state/$ID.meta.bak"
  : > "$dir/hold-open"
  cat > "$dir/root/bin/fm-captain-hold.sh" <<'SH'
#!/usr/bin/env bash
# Stub: `open <task> --distinguish-absent` is 0 while the lab's hold exists, 1 after.
[ "${1:-}" = open ] || exit 2
[ -e "$FM_TEST_LAB/hold-open" ]
SH
  chmod +x "$dir/root/bin/fm-captain-hold.sh"
  printf '%s\n' "$dir"
}

test_parks_a_captain_held_finished_lane_without_a_handoff() {
  local dir head out
  dir=$(make_held_lab held)
  head=$(cat "$dir/gh-head")
  : > "$dir/nm.log"
  out=$(park "$dir" 2>"$dir/err") || fail "held: a captain-held finished lane did not park: $(cat "$dir/err")"
  case "$out" in "parked: $ID"*) ;; *) fail "held: park did not report the release: $out" ;; esac
  [ "$(meta_value "$dir" parked)" = 1 ] || fail "held: the record is not marked parked"
  [ -z "$(meta_value "$dir" worktree)" ] || fail "held: the record still names the returned slot"
  [ "$(meta_value "$dir" parked_head)" = "$head" ] || fail "held: the parked head is not the PR head"
  grep -qx "return --force $dir/pool/1/project" "$dir/treehouse.log" || fail "held: the slot was not returned"
  grep -qx "$ID exit --stop-background" "$dir/control.log" || fail "held: the agent was not stopped through the control plane"
  [ ! -e "$dir/home/state/$ID.merge-handoff" ] || fail "held: parking wrote a merge handoff"
  ! grep -q 'axi handoff' "$dir/nm.log" || fail "held: parking handed the run off: $(cat "$dir/nm.log")"
  [ "$(wc -l < "$dir/home/state/$ID.status" | tr -d ' ')" = 1 ] || fail "held: park wrote to the task's status"
  [ -e "$dir/hold-open" ] || fail "held: the captain hold was dropped"
  pass "a captain-held finished lane whose merger is another home returns its slot, sends no handoff and keeps its hold"
}

test_held_lane_refuses_each_near_miss() {
  local dir head
  dir=$(make_held_lab held-no-hold)
  rm -f "$dir/hold-open"
  park "$dir" >/dev/null 2>"$dir/err" && fail "held-no-hold: a lane with no open hold and no handoff was parked"
  grep -q "PR not handed to another home's merger" "$dir/err" || fail "held-no-hold: wrong refusal: $(cat "$dir/err")"
  assert_not_parked "$dir" held-no-hold

  dir=$(make_held_lab held-decision)
  printf 'needs-decision [at=1700000150] [key=q1]: which way\n' >> "$dir/home/state/$ID.status"
  park "$dir" >/dev/null 2>&1 && fail "held-decision: a lane whose latest event is needs-decision was parked"
  assert_not_parked "$dir" held-decision

  dir=$(make_held_lab held-decision-then-done)
  {
    printf 'needs-decision [at=1700000150] [key=q1]: which way\n'
    printf 'done [at=1700000160]: answered, PR %s checks green\n' "$URL"
    printf 'blocked [at=1700000170] [key=q2]: stuck\n'
  } >> "$dir/home/state/$ID.status"
  park "$dir" >/dev/null 2>&1 && fail "held-blocked: a lane with an open blocker was parked"
  assert_not_parked "$dir" held-decision-then-done

  dir=$(make_held_lab held-steered)
  mkdir -p "$dir/home/state/$ID.inbox/handled"
  printf 'schema=fm-task-inbox.v1\nat=%s\n--\nplease change the copy\n' "$(date -u -d '@1700000200' +%Y-%m-%dT%H:%M:%SZ)" > "$dir/home/state/$ID.inbox/handled/0001.msg"
  park "$dir" >/dev/null 2>&1 && fail "held-steered: a lane steered after its done line was parked"
  assert_not_parked "$dir" held-steered

  dir=$(make_held_lab held-unread-steer)
  mkdir -p "$dir/home/state/$ID.inbox"
  printf 'restack\n' > "$dir/home/state/$ID.inbox/0001.msg"
  park "$dir" >/dev/null 2>&1 && fail "held-unread-steer: a lane with a waiting steer was parked"
  assert_not_parked "$dir" held-unread-steer

  dir=$(make_held_lab held-no-evidence)
  sed -i.bak '/^ready_evidence=/d' "$dir/home/state/$ID.meta"
  park "$dir" >/dev/null 2>&1 && fail "held-no-evidence: a lane with no ready evidence was parked"
  assert_not_parked "$dir" held-no-evidence

  dir=$(make_held_lab held-stale-evidence)
  head=$(cat "$dir/gh-head")
  sed -i.bak "s/^ready_evidence=pass $head/ready_evidence=pass 1111111111111111111111111111111111111111/" "$dir/home/state/$ID.meta"
  park "$dir" >/dev/null 2>&1 && fail "held-stale-evidence: evidence for another head was accepted"
  assert_not_parked "$dir" held-stale-evidence

  dir=$(make_held_lab held-failed-evidence)
  sed -i.bak "s/^ready_evidence=pass/ready_evidence=fail/" "$dir/home/state/$ID.meta"
  park "$dir" >/dev/null 2>&1 && fail "held-failed-evidence: failed ready evidence was accepted"
  assert_not_parked "$dir" held-failed-evidence

  dir=$(make_held_lab held-own-merger)
  printf '%s\n' '- project [no-mistakes] - fixture (added 2026-01-01)' > "$dir/home/data/projects.md"
  park "$dir" >/dev/null 2>&1 && fail "held-own-merger: a lane this home merges itself was parked on a hold"
  assert_not_parked "$dir" held-own-merger

  dir=$(make_held_lab held-dirty)
  printf 'edit\n' >> "$dir/pool/1/project/change.txt"
  park "$dir" >/dev/null 2>&1 && fail "held-dirty: a held lane with a dirty copy was parked"
  assert_not_parked "$dir" held-dirty

  dir=$(make_held_lab held-live-run)
  FM_TEST_NM_STATUS=running park "$dir" >/dev/null 2>&1 && fail "held-live-run: a held lane under a live run was parked"
  assert_not_parked "$dir" held-live-run
  pass "a held lane stays put with no hold, a later decision or blocker, a steer, missing or stale evidence, its own merger, a dirty copy or a live run"
}

test_sweep_does_not_retry_a_held_lane_under_a_live_run() {
  local dir i
  dir=$(make_held_lab held-live-sweep)
  FM_TEST_NM_STATUS=running lab_env "$dir" "$dir/root/bin/fm-tree-park.sh" sweep >/dev/null 2>&1 || fail "held-live-sweep: the sweep failed"
  i=0
  until grep -q 'not parked' "$dir/home/state/$ID.park-log" 2>/dev/null || [ "$i" -ge 100 ]; do sleep 0.1; i=$((i + 1)); done
  grep -q 'still active' "$dir/home/state/$ID.park-log" || fail "held-live-sweep: the park did not refuse on the live run: $(cat "$dir/home/state/$ID.park-log" 2>/dev/null)"
  [ -s "$dir/home/state/$ID.park-attempt" ] || fail "held-live-sweep: the refusal freed the attempt, so every sweep retries it"
  FM_TEST_NM_STATUS=running lab_env "$dir" "$dir/root/bin/fm-tree-park.sh" sweep >/dev/null 2>&1 || fail "held-live-sweep: a second sweep failed"
  sleep 1
  [ "$(grep -c 'not parked' "$dir/home/state/$ID.park-log")" = 1 ] || fail "held-live-sweep: a later sweep started the park again: $(cat "$dir/home/state/$ID.park-log")"
  assert_not_parked "$dir" held-live-sweep
  pass "a held lane under a live run is attempted once, not on every sweep"
}

test_sweep_parks_a_held_lane_once_and_a_steer_unparks_it() {
  local dir head out new i
  dir=$(make_held_lab held-sweep)
  head=$(cat "$dir/gh-head")
  lab_env "$dir" "$dir/root/bin/fm-tree-park.sh" sweep >/dev/null 2>&1 || fail "held-sweep: the sweep failed"
  i=0
  until [ "$(meta_value "$dir" parked)" = 1 ] || [ "$i" -ge 100 ]; do sleep 0.1; i=$((i + 1)); done
  [ "$(meta_value "$dir" parked)" = 1 ] || fail "held-sweep: the sweep never parked the held lane: $(cat "$dir/home/state/$ID.park-log" 2>/dev/null)"
  lab_env "$dir" "$dir/root/bin/fm-tree-park.sh" sweep >/dev/null 2>&1 || fail "held-sweep: a second sweep failed"
  [ "$(grep -c '^return' "$dir/treehouse.log")" = 1 ] || fail "held-sweep: the copy was returned more than once"
  # fm-send brings the lane back on a fresh copy at the PR head, hold intact.
  out=$(lab_env "$dir" "$dir/root/bin/fm-send.sh" "$ID" "Lee answered: go" 2>&1) || fail "held-unpark: the steer to a parked held lane failed: $out"
  new=$(meta_value "$dir" worktree)
  [ -n "$new" ] && [ "$new" != "$dir/pool/1/project" ] || fail "held-unpark: the lane got no fresh copy: $new"
  [ "$(meta_value "$dir" parked)" != 1 ] || fail "held-unpark: the lane stayed parked"
  [ "$(git -C "$new" rev-parse HEAD)" = "$head" ] || fail "held-unpark: the fresh copy is not at the PR head"
  grep -q "^$ID relaunch --note-file .* --reason unpark$" "$dir/control.log" || fail "held-unpark: the worker was not relaunched: $(cat "$dir/control.log")"
  [ -e "$dir/hold-open" ] || fail "held-unpark: the captain hold was dropped"
  pass "the sweep parks a held lane once, and a steer through fm-send leases a fresh copy and relaunches it"
}

fm_test_run \
  test_parks_a_clean_handed_off_task \
  test_parks_a_captain_held_finished_lane_without_a_handoff \
  test_held_lane_refuses_each_near_miss \
  test_sweep_parks_a_held_lane_once_and_a_steer_unparks_it \
  test_sweep_does_not_retry_a_held_lane_under_a_live_run \
  test_routed_handoff_record_releases_and_parks \
  test_sweep_parks_once_per_handoff \
  test_sweep_reports_a_failure_after_the_agent_stopped_once \
  test_parks_a_steered_handed_lane_whose_merge_poll_is_armed \
  test_refuses_each_unsafe_copy \
  test_codex_task_parks_only_once_its_rollout_proves_it_settled \
  test_transient_refusals_are_retried_on_a_later_sweep \
  test_steer_unparks_on_the_recorded_head \
  test_steer_with_base_branch_relaunches_on_the_new_base \
  test_steer_follows_a_moved_pr_head \
  test_refused_unpark_stays_parked_and_sends_nothing \
  test_failed_rollback_names_the_copy_it_still_holds \
  test_watcher_sweep_parks_and_wakes_once_on_a_report \
  test_teardown_after_merge_on_a_parked_task \
  test_ready_branch_parks_and_returns_its_copy \
  test_ready_branch_refuses_each_unsafe_copy \
  test_ready_branch_steer_leases_a_fresh_copy_at_the_pushed_branch \
  test_ready_branch_refused_unpark_stays_parked \
  test_recording_a_ready_branch_returns_the_copy_or_says_why \
  test_ready_branch_direct_park_spends_the_sweep_attempt \
  test_ready_branch_sweep_parks_again_after_a_new_done_line \
  test_teardown_of_a_parked_ready_branch_matches_an_unparked_one \
  test_busy_lifecycle_lock_leaves_the_agent_running \
  test_park_holds_the_lifecycle_lock_across_the_stop \
  test_refusal_after_the_stop_relaunches_the_agent \
  test_idle_stop_stops_a_worker_waiting_on_something_outside_it \
  test_idle_stop_refuses_each_near_miss \
  test_idle_stop_covers_only_this_homes_own_merges \
  test_idle_stop_sweep_attempts_each_line_once \
  test_steer_relaunches_a_stopped_worker_in_its_copy \
  test_park_accepts_an_agent_the_idle_stop_stopped \
  test_idle_stop_backs_out_of_the_background_work_picker \
  test_raced_steer_relaunch_failure_is_reported_once \
  test_steer_unpark_does_not_hold_the_lease_lock_over_the_relaunch
