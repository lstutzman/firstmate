#!/usr/bin/env bash
# tests/lib.sh - shared primitives for firstmate behavior tests.
#
# Source this from a test file:
#   # shellcheck source=tests/lib.sh
#   . "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
#
# It provides the boilerplate every test file used to re-roll: ok/not-ok
# reporters, TAP plan and completion (fm_test_run), a self-cleaning temp root,
# fakebin/PATH-shim helpers, deterministic git identity and fixture builders,
# state/<id>.meta writers, and the common string/exit-code/file assertions. Shared fake-toolchain and spawn-world
# builders live in tests/fixtures.sh; wake-queue mocks in wake-helpers.sh;
# secondmate-lifecycle mocks in secondmate-helpers.sh; supervision-host
# fixtures in supervision-host-helpers.sh. Suite-specific fakes
# that encode a single test's terminal or lifecycle assumptions still belong
# with the tests that own them.
#
# ROOT is exported as the firstmate repo root (this file lives in tests/), so a
# sourcing test can use "$ROOT/bin/..." without recomputing it.

# Idempotent guard: behavior-area helper files (secondmate-helpers.sh,
# wake-helpers.sh, fixtures.sh) source this library for ROOT/fail/pass, and the
# test that includes them may also source it directly. Re-sourcing must not wipe
# the registered-cleanup array or reset state.
if [ -n "${FM_TEST_LIB_SOURCED:-}" ]; then
  return 0
fi
FM_TEST_LIB_SOURCED=1

# Pin the fixture umask. Firstmate's state-root and process-event contracts
# refuse group- or world-writable state directories, and a permissive ambient
# umask (e.g. 0002) makes every `mkdir state` fixture fail that contract before
# the behavior under test can even run. 022 is the conventional default this
# suite's fixtures were written against.
umask 022

# Fixture Git isolation for every suite that reaches this library; the helper's
# header owns the invariant and the layers it deliberately leaves in force.
# shellcheck source=tests/git-config-helpers.sh
. "$(dirname "${BASH_SOURCE[0]}")/git-config-helpers.sh"

# Exempt firstmate's own test suite from the gate-lifecycle refusal
# (bin/fm-gate-refuse-lib.sh). The no-mistakes gate runs this suite FROM a gate
# worktree - the exact environment that guard refuses - so without this every
# test that drives the real fm-spawn/fm-send/fm-teardown would be refused during
# firstmate's own validation. A confused gate agent never sources this helper, so
# the boundary against the real hazard is unaffected. tests/fm-gate-refuse.test.sh
# strips this to verify real refusal.
export FM_GATE_REFUSE_BYPASS=1

# Arms the test-only seams bin/ scripts expose (e.g. fm-afk-launch.sh's
# FM_TEST_HARNESS harness pin). Normal primary launches do not arm it, so a
# leaked harness pin alone stays inert outside a suite.
export FM_TEST_SEAM=1

# Most suites hold a task with a short fixture reason; bin/fm-captain-hold.sh
# skips its options-and-recommendation check for them under the seam above.
# tests/fm-captain-hold-lifecycle.test.sh and tests/fm-pr-merge.test.sh unset it
# for the cases that pin the check.
export FM_TEST_HOLD_SHAPE=off

# Every suite that spawns a ship would be refused for want of a batch-overlap review verdict
# (bin/fm-batch-overlap.sh); the seam above switches the check off. tests/fm-batch-overlap.test.sh
# unsets it to drive the real refusal.
export FM_TEST_BATCH_OVERLAP=off

# Suites that hand-write a brief.md carry no Dispatched stamp, which bin/fm-spawn.sh refuses on a fresh
# spawn; the seam above switches that check off. tests/fm-spawn-brief-age.test.sh unsets it.
export FM_TEST_BRIEF_AGE=off

# Launch-wiring suites spawn ship tasks on every adapter; the production table
# (bin/fm-harness-safety-lib.sh) refuses a ship on a harness with no wired safety
# hooks, so the suite applies a permissive table. tests/fm-spawn-harness-safety.test.sh
# unsets it to test the real table.
FM_HARNESS_SAFETY_TABLE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/fixtures/harness-safety-permissive"
export FM_HARNESS_SAFETY_TABLE

# A codex ship or scout spawn first reads the installed Codex's hook inventory
# (bin/fm-codex-hook-inventory.sh); a host without codex, or with an untrusted
# hook, would refuse every codex ship in the launch suites, so the seam above
# swaps in an inventory that reports every hook trusted. Suites that drive the
# real helper against the fixture codex stub unset it.
FM_CODEX_HOOK_INVENTORY="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/fixtures/codex-hook-inventory-trusted"
export FM_CODEX_HOOK_INVENTORY

# Clear the task-worker marker bin/fm-spawn.sh exports into ship and scout
# panes. This suite builds git-init fixture repositories whose primary checkout
# it runs a copied bin/fm-test-run.sh in, and that runner refuses the primary
# under the marker. A case that verifies the refusal sets FM_TASK_ID itself.
unset FM_TASK_ID

# Clear the launcher identity, terminal marker, runtime-backend selector, and
# home/state overrides a suite inherits from the terminal that started it. A
# session running inside herdr exports HERDR_ENV/HERDR_PANE_ID/HERDR_SOCKET_PATH/...
# into every child process, an operator or lab shell may export FM_BACKEND (as
# bin/fm-live-lab.sh's lab environment does), which outranks config/backend and
# runtime auto-detection, and a supervisor's own shell may export a home or
# state override. Spawn and backend fixtures then bind to the host's REAL herdr
# session instead of the isolated one their case creates: on a herdr-hosted
# machine several spawn/backend suites failed with `herdr launcher pane '...'
# belongs to the server at ... not session 'default'`, or recorded a real
# workspace's pane path as a fixture worktree,
# while the same suites passed in CI. bin/fm-test-run.sh already clears the
# overrides and FM_BACKEND per worker; this covers a direct run and the herdr
# identity, so every suite that sources this library starts from the environment
# CI gives it. A case that deliberately exercises a launcher identity, a backend,
# or a home/state override exports its own value after this point (or inside its
# own subshell).
unset HERDR_ENV HERDR_PANE_ID HERDR_TAB_ID HERDR_WORKSPACE_ID HERDR_SOCKET_PATH \
  HERDR_SESSION HERDR_BIN_PATH TERM_PROGRAM \
  FM_BACKEND FM_HOME FM_ROOT FM_ROOT_OVERRIDE FM_STATE_OVERRIDE FM_DATA_OVERRIDE \
  FM_CONFIG_OVERRIDE FM_PROJECTS_OVERRIDE

# Clear the tasks-axi env overrides. An operator shell exports TASKS_AXI_FILE
# (and may export TASKS_AXI_BACKEND) at its real home's backlog, and tasks-axi
# resolves that env AHEAD of the .tasks.toml a fixture copies, so a suite that
# seeds a temp home with bare `tasks-axi` would silently write the operator's
# live backlog instead - tests/fm-public-followup.test.sh did exactly that. Every
# fixture addresses its own data/backlog.md through its copied .tasks.toml, an
# explicit --file, or bin/fm-tasks-axi.sh; a case that verifies the wrapper
# against an ambient override sets TASKS_AXI_FILE itself.
unset TASKS_AXI_FILE TASKS_AXI_BACKEND

# Clear the Rex block identity an operator's terminal exports. Run directly
# inside a Rex block, the suite would otherwise auto-detect the rex backend
# (bin/fm-backend.sh's fm_backend_detect) and place fixture tasks into the
# operator's live Rex session. REX_BIN_DIR stays so the real-server smoke test
# can find the CLI; a case that verifies detection sets these itself.
unset REX_SESSION REX_BLOCK

# Clear the contributions reply-age override an operator shell exports; a
# positive value adds a read to the contributions poll and changes the poll
# cases' results. tests/fm-contributions.test.sh sets it in the cases that need it.
unset FM_CONTRIBUTIONS_REPLY_AGE

# Clear the event payload path GitHub Actions sets for every step. On a pull
# request labelled full-ci, bin/fm-ci-select.sh would otherwise report full for
# every pull_request case. tests/fm-ci-select.test.sh sets it in the label cases.
unset GITHUB_EVENT_PATH

# Write the tracked default backlog configuration into a fixture home. Never copy
# "$ROOT/.tasks.toml": an operator's primary checkout keeps a gitignored override
# there (for example a beads backend at its live backlog), so a copy points the
# fixture at the operator's queue and produces false failures. This mirrors the
# tracked .tasks.toml defaults.
fm_test_tasks_toml() {  # <destination-file>
  cat > "$1" <<'TOML'
backend = "markdown"

[markdown]
path = "data/backlog.md"
done_keep = 10
TOML
}

# Resolve the repo root from this library's own location. Consumed by sourcing
# test files, not by this library, so it reads as "unused" here.
# shellcheck disable=SC2034
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Keep tests off the host's real homes when fm-office.sh ensure looks for peer clones.
export FM_TREEHOUSE_PEER_ROOTS=/nonexistent
# Keep tests off the host's real systemd user units when bootstrap checks the no-mistakes daemon drop-in.
export FM_NM_DAEMON_UNIT_DIR=/nonexistent
# Keep tests from writing Linear usage lines into the real ~/.local/state (an unwritable sink is a no-op).
export FM_LINEAR_USAGE_DIR=/dev/null/linear-usage

# --- reporters --------------------------------------------------------------

fail() {
  printf 'not ok - %s\n' "$1" >&2
  exit 1
}

pass() {
  printf 'ok - %s\n' "$1"
}

# fm_test_run <test-function>...
# Print a TAP plan 1..N derived from the function names (N is $#), run each
# function (each must emit exactly one `ok - ` line via pass), then print
# FM_TEST_COMPLETE. Adding a test is adding a name to this call; N is not a
# separately maintained numeral. The names given are the names run.
# bin/fm-test-tap-verify.sh is the completeness checker the stock macOS Bash
# job uses against that plan and marker.
# A suite whose cases start processes that must not outlive the case defines
# fm_test_after_case; fm_test_run calls it after every case.
fm_test_run() {
  local name kind
  [ "$#" -gt 0 ] || fail "fm_test_run: no tests registered"
  printf '1..%s\n' "$#"
  while [ "$#" -gt 0 ]; do
    name=$1
    shift
    kind=$(type -t "$name" 2>/dev/null || true)
    [ "$kind" = function ] || fail "fm_test_run: $name is not a function"
    "$name"
    if declare -F fm_test_after_case >/dev/null; then
      fm_test_after_case
    fi
  done
  printf 'FM_TEST_COMPLETE\n'
}

# fm_test_run_concurrent <jobs> <test-function>...
# Opt-in. fm_test_run is the default runner and is unchanged; one suite
# (tests/fm-watch-triage-pause.test.sh) calls this one.
# The fm_test_run contract (plan, one ok line per case, FM_TEST_COMPLETE, a
# failed case fails the suite), with the cases running in concurrent subshells,
# at most <jobs> at a time and never more than 3: gate hosts and CI share their
# CPUs. Output is replayed in plan order, so the stream reads as a serial run.
# A case starts as soon as a slot is free.
# Only for a suite whose cases share nothing: every case builds its own fixture
# directory, state directory and environment, and none reads a variable an
# earlier case set, because each case now starts from this shell's state at the
# call, not from the previous case's. Cases that wait on a watcher's polls gain
# the most. A case that fails exits its own subshell; this function stops the
# suite at the first failed case in plan order and signals the case subshells
# still running.
# bin/fm-test-run.sh owns which scripts may run concurrently with each other
# (--jobs, the proven-isolated set and the concurrent-safe families, 4 workers
# at most for watcher-wake-lock); this runner never changes that, and a portable
# serial CI lane still runs one script at a time.
fm_test_run_concurrent() {
  local jobs=$1 root name kind idx=0 i rc running pid
  local -a pids=() names=()
  shift
  [ "$#" -gt 0 ] || fail "fm_test_run_concurrent: no tests registered"
  case "$jobs" in ''|*[!0-9]*|0) jobs=1 ;; esac
  [ "$jobs" -le 3 ] || jobs=3
  for name in "$@"; do
    kind=$(type -t "$name" 2>/dev/null || true)
    [ "$kind" = function ] || fail "fm_test_run_concurrent: $name is not a function"
  done
  root=$(fm_test_tmproot fm-test-concurrent) || fail "fm_test_run_concurrent: no scratch directory"
  printf '1..%s\n' "$#"
  for name in "$@"; do
    # A slot is free when fewer than <jobs> started cases are still running.
    while :; do
      running=0
      for pid in ${pids[@]+"${pids[@]}"}; do
        ! kill -0 "$pid" 2>/dev/null || running=$((running + 1))
      done
      [ "$running" -ge "$jobs" ] || break
      sleep 0.1
    done
    (
      "$name"
      if declare -F fm_test_after_case >/dev/null; then
        fm_test_after_case
      fi
    ) > "$root/$idx.out" 2> "$root/$idx.err" &
    pids[idx]=$!
    names[idx]=$name
    idx=$((idx + 1))
  done
  i=0
  while [ "$i" -lt "$idx" ]; do
    rc=0
    wait "${pids[i]}" || rc=$?
    cat "$root/$i.out"
    cat "$root/$i.err" >&2
    if [ "$rc" -ne 0 ]; then
      kill "${pids[@]:$((i + 1))}" 2>/dev/null || true
      printf 'not ok - %s exited %s\n' "${names[i]}" "$rc" >&2
      exit 1
    fi
    i=$((i + 1))
  done
  printf 'FM_TEST_COMPLETE\n'
}

# Harness argument assertions reuse the emitted prefix rather than duplicating
# its per-spawn env-file path. The dispatch suite executes it separately to prove
# credential preservation, hooks-path selection and invalid-count refusal.
fm_test_launch_git_prefix() {  # <launch>
  local launch=$1 helper tail end=' || return 1 2>/dev/null || exit 1; '
  case "$launch" in
    *' env-file '*"$end"*) ;;
    *) fail "launch has no complete Git configuration prefix" ;;
  esac
  helper=${launch%%' env-file '*}
  helper=${helper##*; }
  tail=${launch#*' env-file '}
  tail=${tail%%"$end"*}
  printf '%s env-file %s%s' "$helper" "$tail" "$end"
}

# The launch with its OSC 7501 reporter frame removed: the arm statement ending
# the first line and the disarm line after the agent command. Suites asserting
# the exact launch compare the rest in its one-line shape; an empty launch
# stays empty so "nothing was sent" assertions still hold.
fm_test_launch_unframe() {  # <launch>
  local launch=$1 nl=$'\n' head body last
  [ -n "$launch" ] || return 0
  case "$launch" in
    *fm-osc7501.sh*' arm --task '*" || true$nl"*"$nl"*fm-osc7501.sh*' disarm --state '*' || true'*) ;;
    *) fail "launch has no OSC 7501 arm/disarm frame: $launch" ;;
  esac
  head=${launch%%"$nl"*}
  body=${launch#*"$nl"}
  last=${body##*"$nl"}
  body=${body%"$nl"*}
  printf '%s; %s%s' "${head%; *fm-osc7501.sh*}" "$body" "${last##*' || true'}"
}

# The command a pane runs after the launch's Git configuration prefix and its
# leading export statements, for suites that split it into arguments.
fm_test_launch_command() {  # <launch>
  local command=$1 end=' || return 1 2>/dev/null || exit 1; '
  case "$command" in *"$end"*) command=${command#*"$end"} ;; esac
  while [[ "$command" == export\ *\;* ]]; do
    command=${command#*; }
  done
  printf '%s' "$command"
}

# --- self-cleaning temp root ------------------------------------------------
#
# fm_test_tmproot <prefix> echoes a fresh temp dir and registers it for removal
# on EXIT/INT/TERM. A test file that needs extra teardown (e.g. killing a
# daemon) should define its own EXIT trap and call fm_test_cleanup from inside
# it so registered dirs are still removed.
#
# The call site is almost always `TMP_ROOT=$(fm_test_tmproot prefix)`, which
# forks a subshell to capture stdout. Anything that function does to the
# current shell's state - an array append, a trap - dies with that subshell
# and never reaches the real caller, so registration cannot go through
# in-process state. `$$` is the one thing bash keeps stable across that
# boundary (it always resolves to the invoking shell's PID, not the
# subshell's - see `man bash` on `$$`), so fm_test_tmproot records the
# directory in a `$$`-keyed registry file instead, and the trap that reaps
# that file is armed once, here, at source time - which always runs in the
# real caller, never a subshell.

# fm_test_tmpdir: directory used for registries and fixture roots.
# Resolves absolute or relative TMPDIR to an existing physical directory,
# falling back to /tmp if resolution fails or the directory contains .git.
# Keep registries out of git worktree roots so concurrent git add -A cannot
# accidentally stage live test state.
fm_test_tmpdir() {
  local base=${TMPDIR:-/tmp} physical
  base=${base%/}
  [ -n "$base" ] || base=/tmp
  case "$base" in
    /*) ;;
    *)
      if physical=$(CDPATH='' cd -- "$base" 2>/dev/null && pwd -P); then
        base=$physical
      else
        base=/tmp
      fi
      ;;
  esac
  if physical=$(CDPATH='' cd -- "$base" 2>/dev/null && pwd -P); then
    base=$physical
  else
    base=/tmp
  fi
  if [ -e "$base/.git" ]; then
    printf '%s\n' /tmp
    return 0
  fi
  printf '%s\n' "$base"
}

FM_TEST_TMPDIR=$(fm_test_tmpdir) || return 1

FM_TEST_CLEANUP_DIRS=()
FM_TEST_CLEANUP_REGISTRY=$(mktemp "$FM_TEST_TMPDIR/.fm-test-cleanup.$$.XXXXXX") || return 1

fm_test_pid_identity() {
  local pid=$1
  FM_STATE_OVERRIDE="$FM_TEST_TMPDIR" bash -c \
    '. "$1"; fm_pid_identity "$2"' _ "$ROOT/bin/fm-wake-lib.sh" "$pid"
}

# fm_test_await_exec <pid> <expected command line>
# `cmd &` returns at fork, before the child execs cmd, so a pid identity read at
# once can record the forked shell's command line (or, on Linux, the empty one
# seen mid-exec) and never match a later recompute of the same live pid
# (FLEET-1062). Block until ps reports the exec'd command line before reading an
# identity; the bound only turns a child that never execs into a failure. A
# readable /proc cmdline is read first because Git Bash's ps rejects -o.
# Exported so fixtures' `bash -c` probes can call it.
fm_test_await_exec() {
  local i=0 args
  while :; do
    if [ -r "/proc/$1/cmdline" ]; then
      args=$(tr '\0' ' ' < "/proc/$1/cmdline" 2>/dev/null)
      args=${args% }
    else
      args=$(ps -o args= -p "$1" 2>/dev/null)
    fi
    [ "$args" = "$2" ] && return 0
    [ "$i" -lt 200 ] || return 1
    sleep 0.05
    i=$((i + 1))
  done
}
export -f fm_test_await_exec

FM_TEST_OWNER_IDENTITY=$(fm_test_pid_identity "$$") || {
  rm -f "$FM_TEST_CLEANUP_REGISTRY"
  return 1
}

# --- process-event runner reaping -------------------------------------------
#
# A process-event runner is detached into its own process group and reparents to
# init, so removing a fixture directory does not stop one: only sweeping the home
# that owns it does. Registration goes through a `$$`-keyed registry file for the
# same reason the temp roots do - a fixture home is almost always built inside a
# command substitution (`home=$(make_home x)`), and an array append there never
# reaches the caller, so a suite that tracked its homes in a shell array was
# silently tracking nothing and left every runner it started behind.
#
# The sweep is scoped to the exact home (and its claim root when the suite uses a
# private one). It never matches on a script or process name, which would reach
# into another home's live runners.

FM_TEST_PROCEVENT_REGISTRY=$(mktemp "$FM_TEST_TMPDIR/.fm-test-procevent.$$.XXXXXX") || return 1

fm_test_track_procevent_home() {  # <home> [claim-root]
  [ -n "${1:-}" ] || return 1
  printf '%s\t%s\n' "$1" "${2-}" >> "$FM_TEST_PROCEVENT_REGISTRY"
}

fm_test_reap_procevent_homes() {
  local home claim_root seen=$'\n'
  [ -f "$FM_TEST_PROCEVENT_REGISTRY" ] || return 0
  while IFS=$'\t' read -r home claim_root; do
    [ -n "$home" ] || continue
    case "$seen" in *$'\n'"$home"$'\n'*) continue ;; esac
    seen+="$home"$'\n'
    [ -d "$home/state/procevent" ] || continue
    if [ -n "$claim_root" ]; then
      FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" FM_PROCEVENT_CLAIM_ROOT="$claim_root" \
        "$ROOT/bin/fm-procevent.sh" sweep-home >/dev/null 2>&1 || true
    else
      FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" \
        "$ROOT/bin/fm-procevent.sh" sweep-home >/dev/null 2>&1 || true
    fi
  done < "$FM_TEST_PROCEVENT_REGISTRY"
  rm -f "$FM_TEST_PROCEVENT_REGISTRY"
}

# --- armed watcher reaping ----------------------------------------------------
#
# A real bin/fm-watch.sh a suite arms for a temporary home is a long-lived
# process that outlives the test on its own; only stopping the exact watcher the
# home's lock names ends it. Registration goes through a `$$`-keyed registry
# file for the same reason the runners above do. The reap is scoped to each
# tracked state directory: it reads the home that watcher recorded in its own
# lock and drives the arm's home-scoped --stop against it, which identity-checks
# the pid before signalling, so it never matches on a script or process name and
# never reaches another home's watcher. A tracked state directory a test already
# deleted has no lock and is skipped; that watcher exits on its own home-gone
# check within one poll.

FM_TEST_WATCHER_REGISTRY=$(mktemp "$FM_TEST_TMPDIR/.fm-test-watcher.$$.XXXXXX") || return 1

fm_test_track_watcher_state() {  # <state-dir>
  [ -n "${1:-}" ] || return 1
  printf '%s\n' "$1" >> "$FM_TEST_WATCHER_REGISTRY"
}

fm_test_reap_watchers() {
  local state lock_home seen=$'\n'
  [ -f "$FM_TEST_WATCHER_REGISTRY" ] || return 0
  while IFS= read -r state; do
    [ -n "$state" ] || continue
    case "$seen" in *$'\n'"$state"$'\n'*) continue ;; esac
    seen+="$state"$'\n'
    [ -f "$state/.watch.lock/pid" ] || continue
    # A fixture that fabricates a lock naming this test process (the
    # drain-liveness assertion writes $$ with the runner's own identity) is not
    # an armed watcher. Stopping it would signal the runner, and the suite's
    # TERM trap re-enters this reap, looping forever. Never reap our own pid.
    [ "$(cat "$state/.watch.lock/pid" 2>/dev/null || true)" != "$$" ] || continue
    lock_home=$(cat "$state/.watch.lock/fm-home" 2>/dev/null || true)
    [ -n "$lock_home" ] || continue
    FM_HOME="$lock_home" FM_STATE_OVERRIDE="$state" \
      "$ROOT/bin/fm-watch-arm.sh" --stop >/dev/null 2>&1 || true
  done < "$FM_TEST_WATCHER_REGISTRY"
  rm -f "$FM_TEST_WATCHER_REGISTRY"
}

# --- recorded-pid reaping -----------------------------------------------------
#
# A process a suite starts in the background whose command line does not name
# its fixture root - a real bin/fm-watch.sh run against a fixture state
# directory, or a plain `sleep` lock holder - is invisible to the root-path reap
# below, so a test that fails before its own kill leaves it running. The suite
# records each such pid as it starts it, and teardown signals exactly those
# pids, TERM and then KILL, each followed by a bounded 2s wait. A pid is
# signalled only while it still has the start time recorded with it, so a pid
# the kernel reused for an unrelated process is never touched; the start time
# survives exec, so a record taken right after `&` still names the process the
# child execs into. Registration goes through a `$$`-keyed registry file for the
# same reason the registries above do.

FM_TEST_PID_REGISTRY=$(mktemp "$FM_TEST_TMPDIR/.fm-test-pid.$$.XXXXXX") || return 1

fm_test_pid_start() {  # <pid>
  FM_PROC_ROOT_OVERRIDE='' FM_STATE_OVERRIDE="$FM_TEST_TMPDIR" bash -c \
    '. "$1"; fm_pid_start_time "$2"' _ "$ROOT/bin/fm-wake-lib.sh" "$1"
}

fm_test_track_pid() {  # <pid>...
  local pid start
  for pid in "$@"; do
    # A child that already exited has nothing left to reap.
    start=$(fm_test_pid_start "$pid" 2>/dev/null) || continue
    printf '%s\t%s\n' "$pid" "$start" >> "$FM_TEST_PID_REGISTRY"
  done
}

# True while <pid> is the recorded process and has not yet exited; a zombie
# child of this shell keeps its start time but has nothing left to signal.
fm_test_tracked_pid_live() {  # <pid> <start>
  local stat
  [ "$(fm_test_pid_start "$1" 2>/dev/null)" = "$2" ] || return 1
  stat=$(ps -p "$1" -o stat= 2>/dev/null || true)
  case "$stat" in Z*) return 1 ;; esac
}

fm_test_reap_tracked_pids() {
  local pid start signal entry reap_pending reap_survivors i
  [ -f "$FM_TEST_PID_REGISTRY" ] || return 0
  for signal in TERM KILL; do
    reap_pending=()
    while IFS=$'\t' read -r pid start; do
      [ -n "$pid" ] || continue
      fm_test_tracked_pid_live "$pid" "$start" || continue
      kill -s "$signal" "$pid" 2>/dev/null || true
      reap_pending+=("$pid"$'\t'"$start")
    done < "$FM_TEST_PID_REGISTRY"
    i=0
    while [ "${#reap_pending[@]}" -gt 0 ] && [ "$i" -lt 20 ]; do
      sleep 0.1
      reap_survivors=()
      for entry in "${reap_pending[@]}"; do
        fm_test_tracked_pid_live "${entry%%$'\t'*}" "${entry#*$'\t'}" \
          && reap_survivors+=("$entry")
      done
      reap_pending=("${reap_survivors[@]+"${reap_survivors[@]}"}")
      i=$((i + 1))
    done
    [ "${#reap_pending[@]}" -gt 0 ] || break
  done
  rm -f "$FM_TEST_PID_REGISTRY"
}

# Ceiling on how long a fixture's blocking stub may keep polling. A stub that
# waits for a trigger file by re-running `sleep` is a high-frequency source of
# process spawns, and one that outlives its test - because the test was killed
# before any cleanup ran - is what turned leftover fixtures into a host-wide
# process storm. Every blocking stub this suite writes stops itself at this
# bound, so an escaped one is bounded in duration and cost on its own, before
# its owner's guard reaps it.
FM_TEST_STUB_MAX_BLOCK_SECONDS=${FM_TEST_STUB_MAX_BLOCK_SECONDS:-120}
export FM_TEST_STUB_MAX_BLOCK_SECONDS
# The suite's own pid, for a polling fixture to stop once its suite is gone
# (`kill -0 "$FM_TEST_SUITE_PID"` in its loop condition), which bounds it to one
# poll past a runner killed too hard for any cleanup to run.
FM_TEST_SUITE_PID=$$
export FM_TEST_SUITE_PID

# fm_test_nonplatform_binary <binary> <dir>: print a path that runs <binary> as
# a non-platform process. macOS hides a platform binary's environment from
# `ps -E`, so a holder whose environment a fixture must read cannot run Apple's
# own copy, such as /usr/bin/jq. On Darwin this copies <binary> into <dir> and
# ad-hoc signs the copy, which drops its platform identity; elsewhere it prints
# <binary> unchanged.
fm_test_nonplatform_binary() {
  local bin=$1 dir=$2 copy
  [ "$(uname -s)" = Darwin ] || { printf '%s\n' "$bin"; return 0; }
  copy="$dir/$(basename "$bin")-nonplatform"
  cp "$bin" "$copy" || return 1
  codesign --force --sign - "$copy" >/dev/null 2>&1 || return 1
  printf '%s\n' "$copy"
}

# Remove a fixture tree even when it holds a read-only directory, such as the
# spawn-owned state/<id>.git-hooks strip directory.
fm_test_remove_tree() {
  local dir=$1
  if [ -d "$dir" ] && [ ! -L "$dir" ]; then
    find "$dir" -type d -exec chmod u+rwx {} + 2>/dev/null || true
  fi
  rm -rf "$dir"
}

# --- fixture-root process reaping -------------------------------------------
#
# A fixture process whose command line names a fixture root - a stub, a script
# run from a fixture checkout whose bin links back here, or a fake harness
# session - can reparent to init and keep polling after its test ends, and
# removing the root only turns its wait into one that can never finish. Before a
# root is removed, every process naming that exact mktemp root is signalled,
# TERM and then KILL, each followed by a bounded 2s wait. The match is the
# unique per-run root path, never a script or process name, so it cannot reach
# another home's processes; this shell and its ancestors are never signalled.
fm_test_reap_root_processes() {  # <root>
  local root=${1%/} chain pid pids signal i
  [ -n "$root" ] && [ "$root" != / ] || return 0
  chain=" "
  pid=$$
  while [ -n "$pid" ] && [ "$pid" -gt 1 ] 2>/dev/null; do
    chain="$chain$pid "
    pid=$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d '[:space:]')
  done
  for signal in TERM KILL; do
    i=0
    while [ "$i" -lt 20 ]; do
      pids=$(ps -ww -eo pid=,args= 2>/dev/null \
        | FM_TEST_REAP_ROOT="$root/" awk -v chain="$chain" \
          'index($0, ENVIRON["FM_TEST_REAP_ROOT"]) && index(chain, " " $1 " ") == 0 { print $1 }')
      [ -n "$pids" ] || return 0
      # shellcheck disable=SC2086 # one argument per pid
      [ "$i" -gt 0 ] || kill -s "$signal" $pids 2>/dev/null
      sleep 0.1
      i=$((i + 1))
    done
  done
}

fm_test_cleanup() {
  local d
  fm_test_reap_tracked_pids
  fm_test_reap_watchers
  fm_test_reap_procevent_homes
  for d in "${FM_TEST_CLEANUP_DIRS[@]:-}"; do
    [ -n "$d" ] && fm_test_remove_tree "$d"
  done
  if [ -f "$FM_TEST_CLEANUP_REGISTRY" ]; then
    while IFS= read -r d; do
      [ -n "$d" ] || continue
      fm_test_reap_root_processes "$d"
      fm_test_remove_tree "$d"
    done < "$FM_TEST_CLEANUP_REGISTRY"
    rm -f "$FM_TEST_CLEANUP_REGISTRY"
  fi
}

fm_test_tmproot() {
  local prefix=${1:-fm-test} root tmp_base
  tmp_base=$(fm_test_tmpdir)
  tmp_base=${tmp_base%/}
  root=$(mktemp -d "$tmp_base/${prefix}.XXXXXX") || return 1
  root=$(cd -P -- "$root" && pwd -P) || return 1
  if ! printf '%s\n%s\n' "$$" "$FM_TEST_OWNER_IDENTITY" > "$root/.fm-test-fixture" ||
    ! printf '%s\n' "$root" >> "$FM_TEST_CLEANUP_REGISTRY"; then
    rm -rf "$root"
    return 1
  fi
  printf '%s\n' "$root"
}

# fm_test_share_repo_clones: make every `git clone "$ROOT" <dir>` in this test
# (fm-home-seed.sh seeds a home that way) borrow its objects from one cheap
# `git clone --shared` of $ROOT instead of copying every loose object into each
# home. TMPDIR is usually on another filesystem than the repository, so a plain
# clone copies all of them: a review-run repository with about 22,000 loose
# objects turned 40 seeded homes into 860,000 files in /tmp. The scripts under
# test still run from the working tree; only where `git clone` reads from changes.
# Call once, after the cleanup traps exist; the shared clone lives in a
# fm_test_tmproot folder, so it is reaped with the rest.
fm_test_share_repo_clones() {
  local src n
  src=$(fm_test_tmproot fm-shared-src) || return 1
  git clone --quiet --shared "$ROOT" "$src/repo" || return 1
  n=${GIT_CONFIG_COUNT:-0}
  export "GIT_CONFIG_KEY_$n=url.$src/repo.insteadOf" "GIT_CONFIG_VALUE_$n=$ROOT"
  export GIT_CONFIG_COUNT=$((n + 1))
}

trap fm_test_cleanup EXIT
trap 'fm_test_cleanup; exit 130' INT
trap 'fm_test_cleanup; exit 143' TERM
trap 'fm_test_cleanup; exit 129' HUP
trap 'fm_test_cleanup; exit 131' QUIT

# Keep every suite's local-jev receipts (bin/fm-jev-receipts.py) off the
# operator's real per-machine stream: the resolver, fm-spawn, fm-teardown, and
# the officer libraries append one whenever they run. A writable fixture
# directory, never an unwritable path, so no suite sees a receipt warning; a
# case that inspects receipts reads or replaces this directory itself.
FM_JEV_RECEIPTS_DIR=$(fm_test_tmproot fm-jev-receipts) || return 1
export FM_JEV_RECEIPTS_DIR

# Keep every suite's teardown off the operator's real ~/fm-scratch: teardown
# deletes the folder named for the task id it retires (bin/fm-teardown.sh "Task
# scratch"), and fixture ids such as task-x1 could match a real folder there.
# FM_SCRATCH_ROOT is a test-only seam, honored only under FM_TEST_SEAM=1.
FM_SCRATCH_ROOT=$(fm_test_tmproot fm-scratch-root) || return 1
export FM_SCRATCH_ROOT

# Keep every suite's doorbell rings off the host-wide ring lock directory
# (bin/fm-task-inbox-lib.sh), so parallel shards ringing the same fixture
# target never block each other or a live ring on this machine.
FM_TASK_INBOX_RING_LOCK_DIR=$(fm_test_tmproot fm-ring-locks) || return 1
export FM_TASK_INBOX_RING_LOCK_DIR

TREEHOUSE_ROOT=$(fm_test_tmproot fm-treehouse-pool)
export TREEHOUSE_ROOT

# fm_test_reap_orphans: best-effort sweep for fixture roots left behind by a
# prior run that was killed hard enough to skip the traps above (e.g. a
# SIGKILL timeout). Only removes directories carrying the .fm-test-fixture
# marker fm_test_tmproot writes, so it never touches unrelated fm-* tmp dirs
# from real (non-test) firstmate commands. The marker identifies the owning
# shell across PID reuse, so the same live owner always wins over the age
# fallback for dead or unowned roots.
FM_TEST_ORPHAN_MAX_AGE_SECONDS=${FM_TEST_ORPHAN_MAX_AGE_SECONDS:-3600}

fm_test_reap_orphans() {
  local marker dir mtime now owner_pid owner_identity current_identity
  now=$(date +%s)
  for marker in "$FM_TEST_TMPDIR"/fm-*/.fm-test-fixture; do
    [ -e "$marker" ] || continue
    owner_pid=$(sed -n '1p' "$marker" 2>/dev/null) || owner_pid=
    owner_identity=$(sed -n '2,$p' "$marker" 2>/dev/null) || owner_identity=
    case "$owner_pid" in
      '' | *[!0-9]*) ;;
      *)
        current_identity=$(fm_test_pid_identity "$owner_pid" 2>/dev/null) || current_identity=
        if [ -n "$owner_identity" ] && [ "$current_identity" = "$owner_identity" ]; then
          continue
        fi
        ;;
    esac
    mtime=$(stat -c %Y "$marker" 2>/dev/null || stat -f %m "$marker" 2>/dev/null) || continue
    [ $((now - mtime)) -ge "$FM_TEST_ORPHAN_MAX_AGE_SECONDS" ] || continue
    dir=$(dirname "$marker")
    fm_test_reap_root_processes "$dir"
    fm_test_remove_tree "$dir"
  done
}

# A parent coordinator can reap once before it starts isolated child sections.
# Those children use their own EXIT cleanup and must not spend their bounded
# execution window repeating the same global stale-fixture scan.
if [ "${FM_TEST_SKIP_ORPHAN_REAP:-0}" != 1 ]; then
  fm_test_reap_orphans
fi

# --- bounded child waits ----------------------------------------------------
#
# Every wait on a background child is bounded, and a timeout fails with a
# diagnostic rather than hanging the shard. Never signal a newly forked subshell
# of the test shell to stop it: a TERM that lands before the subshell resets the
# traps it inherited is either dropped or runs the suite's TERM and EXIT traps
# inside the subshell, which tears the fixture down under the running test. The
# helpers poll with /bin/sleep so a fixture's recording sleep on PATH never
# counts them.

# True once <pid>, a child of this shell, has exited (a zombie or gone).
fm_test_child_exited() { # <pid>
  local state
  state=$(ps -o state= -p "$1" 2>/dev/null) || return 0
  case "$state" in ''|*Z*) return 0 ;; esac
  return 1
}

# Reap child <pid> within <grace> seconds and return its exit status. A child
# still running at the bound is killed and the test fails with the process and
# its direct children plus the tail of each named log. The killed child is left
# unreaped so its pid cannot be reused before teardown reaps it.
fm_test_bounded_wait() { # <pid> <label> <grace-seconds> [log...]
  local pid=$1 label=$2 grace=$3 deadline log
  shift 3
  deadline=$((SECONDS + grace))
  until fm_test_child_exited "$pid"; do
    if [ "$SECONDS" -ge "$deadline" ]; then
      {
        printf 'bounded wait diagnostics: pid %s (%s) and its children:\n' "$pid" "$label"
        ps -A -o pid= -o ppid= -o pgid= -o stat= -o command= 2>/dev/null \
          | awk -v p="$pid" '$1 == p || $2 == p' || true
        for log in "$@"; do
          printf -- '--- %s\n' "$log"
          tail -n 40 "$log" 2>/dev/null || true
        done
      } >&2
      kill -KILL "$pid" 2>/dev/null || true
      fail "bounded wait timed out: pid $pid ($label) still running after ${grace}s"
    fi
    /bin/sleep 0.05
  done
  wait "$pid" 2>/dev/null
}

# bash <= 5.2 can drop a single TERM. When the signal lands while the signalled
# shell is parsing a command substitution, the shell runs the trap action with
# a stale parser state ("trap: line 2: unexpected EOF while looking for
# matching `)'"), the action fails to parse, and that TERM is consumed with no
# effect. bash 5.3 fixed it. Reproduction, which hangs in about one run in six
# on bash 5.2.21 and never on 5.3.9:
#   trap 'exit 0' TERM; f() { local x; x="$(: <100 KB of words>)"; }
#   while :; do f; done        # send one TERM at a random moment
# CI runs ubuntu-24.04 (bash 5.2); the fleet hosts run 5.3, so local runs never
# show it. Production tolerates it: a replacement stops a worker with TERM and
# escalates to KILL (fm_remote_job_stop_worker_tree), and the Linux supervisor
# forwards a second stop signal. A test that asserts a graceful TERM shutdown
# therefore re-sends TERM, and only TERM, at a fixed interval within its usual
# bound, and keeps every post-condition assert. The interval is longer than a
# worker's one-second idle wait, so a re-send never lands while the first TERM
# is still pending. A burst of TERMs is a different case and stays unchanged.
FM_TEST_TERM_RESEND_TICKS=40 # 40 polls of 0.05 s, about 2 s

# Poll <command...> every 0.05 s until it succeeds, re-sending TERM to <pid> every
# FM_TEST_TERM_RESEND_TICKS polls. Return 1 once <grace> seconds pass.
fm_test_resend_term_until() { # <pid> <grace-seconds> <command...>
  local pid=$1 grace=$2 deadline ticks=0
  shift 2
  deadline=$((SECONDS + grace))
  until "$@"; do
    [ "$SECONDS" -lt "$deadline" ] || return 1
    /bin/sleep 0.05
    ticks=$((ticks + 1))
    if [ $((ticks % FM_TEST_TERM_RESEND_TICKS)) -eq 0 ]; then
      kill -TERM "$pid" 2>/dev/null || true
    fi
  done
}

# fm_test_bounded_wait for a child the caller has already sent its first TERM:
# re-sends TERM as above, then reaps it or fails with the same diagnostics.
fm_test_wait_resending_term() { # <pid> <label> <grace-seconds> [log...]
  local pid=$1 label=$2 grace=$3
  shift 3
  fm_test_resend_term_until "$pid" "$grace" fm_test_child_exited "$pid" || true
  fm_test_bounded_wait "$pid" "$label" 0 "$@"
}

# Teardown for child <pid>: TERM it (again, in case a TERM was dropped), KILL
# it after about two seconds, and reap it. Never fails and never blocks longer.
fm_test_stop_child() { # <pid>
  local pid=$1 tries=0
  [ -n "$pid" ] || return 0
  while [ "$tries" -lt 40 ] && ! fm_test_child_exited "$pid"; do
    kill -TERM "$pid" 2>/dev/null || true
    tries=$((tries + 1))
    /bin/sleep 0.05
  done
  kill -KILL "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
}

# --- live-capability gate ---------------------------------------------------
#
# fm_live_gate <policy> <vars> [tool ...]
#
# The single gate every live-harness guard opens with, so "can this host run
# this guard for real, and should it?" is decided in one place instead of in
# two dozen hand-rolled env checks. It returns 0 when the guard should run, and
# otherwise ends the script with one runner-readable line:
#
#   skip: live: <tool> absent                 this host cannot run the guard
#   skip: live: disabled by <VAR>=0           an explicit local opt-out
#   skip: live: opt-in; set <VAR>=1 to run    a guard that spends model tokens
#
# <policy> is default-on for a guard that spends no model tokens, so it runs
# wherever its tools are installed - notably on the machine the product and its
# validation actually run on - and opt-in for a guard that submits prompts,
# which stays deliberate. <vars> is the guard's own control variable, or a
# comma-separated list when a guard has more than one entry point.
#
# Setting any of those variables to 1 (or FM_LIVE=1, for every guard at once)
# both turns the guard on and makes an absent tool a hard failure rather than a
# skip, which is how "run it after a harness upgrade" keeps proving the guard
# actually ran. Setting one to 0 (or FM_LIVE=0) turns it off; a guard's own
# variable wins over FM_LIVE.
#
# Sourcing this library also exports FM_GATE_REFUSE_BYPASS=1, which is what
# lets a live guard drive the real fm-spawn/fm-send/fm-teardown from inside a
# no-mistakes gate worktree instead of being refused by
# bin/fm-gate-refuse-lib.sh.
#
# Every path that lets a live run proceed also exports DISABLE_AUTOUPDATER=1,
# so a live harness invocation never lets Claude Code's auto-updater rewrite
# the installed binary out from under the host.

fm_live_gate() {
  local policy=$1 vars=$2
  shift 2
  local var value rest primary requested=0 disabled_by='' tool
  local -a var_list=()

  case "$policy" in
    default-on | opt-in) ;;
    *) fail "fm_live_gate: unknown policy '$policy' (expected default-on or opt-in)" ;;
  esac

  rest=$vars
  while [ -n "$rest" ]; do
    var=${rest%%,*}
    if [ "$var" = "$rest" ]; then
      rest=''
    else
      rest=${rest#*,}
    fi
    [ -n "$var" ] && var_list+=("$var")
  done
  [ "${#var_list[@]}" -gt 0 ] || fail "fm_live_gate: at least one control variable is required"
  primary=${var_list[0]}

  for var in "${var_list[@]}"; do
    value=${!var:-}
    case "$value" in
      1) requested=1 ;;
      0) [ -n "$disabled_by" ] || disabled_by=$var ;;
    esac
  done

  if [ "$requested" -eq 0 ]; then
    if [ -n "$disabled_by" ]; then
      printf 'skip: live: disabled by %s=0\n' "$disabled_by"
      exit 0
    fi
    case "${FM_LIVE:-}" in
      0)
        printf 'skip: live: disabled by FM_LIVE=0\n'
        exit 0
        ;;
      1) requested=1 ;;
      *)
        if [ "$policy" = opt-in ]; then
          printf 'skip: live: opt-in; set %s=1 to run\n' "$primary"
          exit 0
        fi
        ;;
    esac
  fi

  for tool in "$@"; do
    command -v "$tool" >/dev/null 2>&1 && continue
    if [ "$requested" -eq 1 ]; then
      printf 'not ok - %s was requested but %s is not installed\n' "$primary" "$tool" >&2
      exit 1
    fi
    printf 'skip: live: %s absent\n' "$tool"
    exit 0
  done

  export DISABLE_AUTOUPDATER=1
  return 0
}

# fm_tmux_isolation_gate [<tmux-tmp-base>...] is the gate a test opens with
# before it starts, kills, or cleans up a tmux server of its own. tmux resolves
# its socket under TMUX_TMPDIR only while that directory exists and otherwise
# silently falls back to /tmp, so one wrong tmux call reaches the user's own
# server. The test runs only when no live tmux server answers on any socket in
# <base>/tmux-<uid> for each base (default: /tmp, plus TMUX_TMPDIR when set),
# which holds under a private /tmp such as
#   unshare -Urm sh -c 'mount -t tmpfs tmpfs /tmp && exec bin/fm-test-run.sh <test>'
# and on a disposable CI runner. Each probe is bounded by
# FM_TMUX_ISOLATION_PROBE_SECONDS (default 5): a server that does not answer
# in time, stopped or stuck, counts as live. Otherwise it ends the script with
#   skip: tmux isolation: <why>; <how to run it>
fm_tmux_isolation_gate() {
  local base socket probe rc why='' seconds=${FM_TMUX_ISOLATION_PROBE_SECONDS:-5}
  local -a bases=("$@")
  case $seconds in '' | *[!0-9]* | 0) seconds=5 ;; esac
  # shellcheck source=bin/fm-timeout-lib.sh
  declare -F fm_run_timed >/dev/null || . "$(dirname "${BASH_SOURCE[0]}")/../bin/fm-timeout-lib.sh"
  if [ "${#bases[@]}" -eq 0 ]; then
    bases=(/tmp)
    [ -z "${TMUX_TMPDIR:-}" ] || bases+=("$TMUX_TMPDIR")
  fi
  for base in "${bases[@]}"; do
    for socket in "${base%/}/tmux-$(id -u)"/*; do
      [ -S "$socket" ] || continue
      probe=$(fm_run_timed "$seconds" env -u TMUX tmux -S "$socket" list-sessions 2>&1 >/dev/null)
      rc=$?
      if fm_timed_out "$rc"; then
        why="the tmux server on $socket did not answer within ${seconds}s"
      elif [ "$rc" -eq 0 ] || [ "${probe#*no server running}" = "$probe" ]; then
        why="a live tmux server answers on $socket"
      else
        continue
      fi
      break 2
    done
  done
  [ -n "$why" ] || return 0
  printf 'skip: tmux isolation: %s; run under a private /tmp (unshare -Urm sh -c '"'"'mount -t tmpfs tmpfs /tmp && exec bin/fm-test-run.sh <test>'"'"')\n' "$why"
  exit 0
}

# --- fakebin / PATH shims ---------------------------------------------------
#
# fm_fakebin <dir> creates <dir>/fakebin and echoes it; prepend it to PATH to
# shadow real tools with stubs. fm_fake_exit0 drops trivial exit-0 stubs for the
# named tools into a fakebin dir. fm_fake_crash_injector drops the shim a fake
# uses to crash the process under test deterministically. fm_fake_version_tool
# drops a stub for a tool whose installed version bootstrap gates, so a fixture
# cannot be reported as an unparseable build simply for answering `--version`
# with nothing.

fm_fakebin() {
  local dir=$1 fakebin="$1/fakebin"
  mkdir -p "$fakebin"
  printf '%s\n' "$fakebin"
}

# fm_test_export_term_in_substitution <target-file>
# Export a `sleep` shell function to every bash started after this call. When
# the shell calling it is the pid written in <target-file>, the first call
# sends that shell TERM from inside one command substitution and then parses a
# second, so its TERM trap runs inside that parse, the bash 5.2 hazard
# described at watcher_stop_signals in bin/fm-watch.sh. Every call then runs
# the real sleep by absolute path, so the function never calls itself. Start
# the processes under test right after this call, then run `unset -f sleep`
# so later processes get the real sleep. <target-file>.sent records the firing.
fm_test_export_term_in_substitution() {
  FM_TEST_TERM_TARGET=$1
  FM_TEST_REAL_SLEEP=$(command -v sleep) || return 1
  export FM_TEST_TERM_TARGET FM_TEST_REAL_SLEEP
  # shellcheck disable=SC2329 # Exported to, and called by, the processes under test.
  sleep() {
    local self=${BASHPID:-$$} target='' _
    if [ -s "$FM_TEST_TERM_TARGET" ] && [ ! -e "$FM_TEST_TERM_TARGET.sent" ]; then
      IFS= read -r target < "$FM_TEST_TERM_TARGET" || true
      if [ "$target" = "$self" ]; then
        : > "$FM_TEST_TERM_TARGET.sent"
        _=$(kill -TERM "$self")$(:)
      fi
    fi
    "$FM_TEST_REAL_SLEEP" "$@"
  }
  export -f sleep
}

# fm_fake_gnu_stat <fakebin>
# Drops a `stat` that answers GNU `-c FORMAT` on a BSD host. A fixture that fakes
# a non-Darwin uname steers product mtime readers to GNU `stat -c`, which BSD
# stat rejects; on a GNU host the shim simply runs the real stat.
fm_fake_gnu_stat() {
  local fakebin=$1 real
  real=$(command -v stat) || return 1
  cat > "$fakebin/stat" <<SH
#!/usr/bin/env bash
real='$real'
SH
  cat >> "$fakebin/stat" <<'SH'
"$real" -c %Y / >/dev/null 2>&1 && exec "$real" "$@"
args=()
while [ "$#" -gt 0 ]; do
  if [ "$1" = -c ] && [ "$#" -ge 2 ]; then
    gnu=$2 bsd= i=0
    while [ "$i" -lt "${#gnu}" ]; do
      c=${gnu:i:1}
      if [ "$c" = % ]; then
        i=$((i + 1))
        case ${gnu:i:1} in
          Y) bsd+=%m ;; s) bsd+=%z ;;
          d) bsd+=%d ;; i) bsd+=%i ;;
          u) bsd+=%u ;; a) bsd+=%Lp ;; h) bsd+=%l ;;
          *) printf 'unsupported stat specifier: %%%s\n' "${gnu:i:1}" >&2; exit 1 ;;
        esac
      else
        bsd+=$c
      fi
      i=$((i + 1))
    done
    args+=(-f "$bsd")
    shift 2
  else
    args+=("$1")
    shift
  fi
done
exec "$real" "${args[@]}"
SH
  chmod +x "$fakebin/stat"
}

fm_fake_exit0() {
  local fakebin=$1 tool
  shift
  for tool in "$@"; do
    cat > "$fakebin/$tool" <<'SH'
#!/usr/bin/env bash
exit 0
SH
    chmod +x "$fakebin/$tool"
  done
}

# fm_fake_crash_injector <fakebin>
# Drops an `fm-crash-inject <pid>` shim that a PATH fake calls to simulate a
# hard crash of the process under test. It SIGKILLs <pid> and then returns only
# once that process is observably gone, so the fake never resumes work while its
# victim could still be running. Sleeping a fixed interval instead makes the
# injection a wall-clock bet that a loaded host loses: the fake wakes up and
# completes the very operation the case needs left unfinished. Exits non-zero
# with a diagnostic if the target outlives the signal, so a broken injection
# fails loudly rather than silently changing what the case measures.
fm_fake_crash_injector() {
  local fakebin=$1
  cat > "$fakebin/fm-crash-inject" <<'SH'
#!/usr/bin/env bash
set -u
target=${1:?fm-crash-inject: <pid> required}
case "$target" in
  ''|*[!0-9]*)
    echo "fm-crash-inject: '$target' is not a pid" >&2
    exit 1
    ;;
esac
kill -KILL "$target" 2>/dev/null || true
waited=0
while [ "$waited" -lt 600 ]; do
  case "$(ps -o state= -p "$target" 2>/dev/null | tr -d '[:space:]')" in
    ''|Z*) exit 0 ;;
  esac
  waited=$((waited + 1))
  sleep 0.05
done
echo "fm-crash-inject: pid $target still running 30s after SIGKILL" >&2
exit 1
SH
  chmod +x "$fakebin/fm-crash-inject"
}

# fm_fake_blind_ancestry <fakebin>
# Blind the parent-chain walks: a query of the FIELD-FIRST per-pid form those walks
# use - `ps -o comm=|args=|ppid= -p <pid>`, the shape in bin/fm-harness.sh,
# bin/fm-session-lock-lib.sh, bin/fm-sessionstart-nudge.sh and bin/fm-backend.sh's
# cmux ancestor detection - reports a bash ancestor terminating at pid 1, so ancestry
# proves nothing and the marker a case sets is the only evidence left. A case that pins
# its harness with a marker (CLAUDECODE=1 and friends) needs this, because a structural
# ancestor of a DIFFERENT harness outranks a marker - without it, the harness the SUITE
# was launched from decides the verdict.
# Every other ps query reaches the real ps untouched, and the pid-first form is
# deliberately among them: bin/fm-tmux-lib.sh and bin/backends/tmux.sh read pane and
# cursor identity with `ps -p <pid> -o args=`, so intercepting that shape too would make
# a pane assertion under a PATH-wide blind read `bash` and reject every cursor pane.
fm_fake_blind_ancestry() {
  local fakebin=$1 real_ps
  real_ps=$(command -v ps) || return 1
  cat > "$fakebin/ps" <<SH
#!/usr/bin/env bash
case "\$*" in
  '-o comm= -p '*) printf '%s\n' bash ;;
  '-o args= -p '*) printf '%s\n' bash ;;
  '-o ppid= -p '*) printf '%s\n' 1 ;;
  *) exec "$real_ps" "\$@" ;;
esac
SH
  chmod +x "$fakebin/ps"
}

# fm_fake_version_tool <fakebin> <tool> <override-env-var> <default-version>
# The stub answers `--version` with <override-env-var> when that variable is set
# and non-empty, and with <default-version> otherwise; every other invocation
# exits 0. A case that needs to drive a version floor exports the variable.
fm_fake_version_tool() {
  local fakebin=$1 tool=$2 override=$3 default=$4
  cat > "$fakebin/$tool" <<SH
#!/usr/bin/env bash
if [ "\${1:-}" = --version ]; then
  printf '%s\n' "\${$override:-$default}"
  exit 0
fi
exit 0
SH
  chmod +x "$fakebin/$tool"
}

# fm_fake_claude_outside_read_gate <fakebin>
# Drops a claude stub that models the 2.1.257 outside-read gate instead of
# answering like a generic exit-0 tool: it resolves its own cwd and every
# --add-dir argument to real paths, then fails with "would prompt" unless each
# required Firstmate channel path lies within one of them - the launch record
# its own doorbell argument names, plus every path listed one per line in the
# file FM_FAKE_CLAUDE_REQUIREMENTS names (absent file or unset var: doorbell
# record only). Paths need not exist; a nonexistent leaf resolves through its
# parent so a lazily created channel dir is still checked. Evaluating the
# captured launch command under this binary exercises the real spawn output
# the way Claude Code's working-directory check would consume it.
fm_fake_claude_outside_read_gate() {
  local fakebin=$1
  cat > "$fakebin/claude" <<'SH'
#!/usr/bin/env bash
set -u
cwd=$(pwd -P) || exit 3
allowed=$cwd
argv=("$@")
last=${argv[$((${#argv[@]} - 1))]:-}
for ((i = 0; i < ${#argv[@]}; i++)); do
  if [ "${argv[$i]}" = --add-dir ]; then
    d=${argv[$((i + 1))]:-}
    [ -n "$d" ] || { echo "fake-claude: --add-dir with no value" >&2; exit 3; }
    r=$(cd "$d" 2>/dev/null && pwd -P) || r=$d
    allowed="$allowed
$r"
    i=$((i + 1))
  fi
done
resolve_target() {  # <path> -> real path even when the leaf does not exist yet
  local p=$1
  if [ -d "$p" ]; then
    (cd "$p" && pwd -P)
  elif pdir=$(cd "$(dirname "$p")" 2>/dev/null && pwd -P); then
    printf '%s/%s\n' "$pdir" "$(basename "$p")"
  else
    return 1
  fi
}
covered() {  # <path>
  local want dir
  want=$(resolve_target "$1") || return 1
  while IFS= read -r dir; do
    case "$want/" in "$dir/"*) return 0 ;; esac
  done <<EOF2
$allowed
EOF2
  return 1
}
failures=
record=$(printf '%s' "$last" | sed -n "s/.*: Firstmate operational input waiting: read '\([^']*\)'.*/\1/p")
while IFS= read -r need; do
  [ -n "$need" ] || continue
  covered "$need" || failures="$failures$need
"
done <<EOF3
$record
$(cat "${FM_FAKE_CLAUDE_REQUIREMENTS:-/dev/null}" 2>/dev/null)
EOF3
if [ -n "$failures" ]; then
  printf 'fake-claude: would prompt outside working directories on:\n%s' "$failures" >&2
  exit 42
fi
exit 0
SH
  chmod +x "$fakebin/claude"
}

# fm_eval_launch <launch-command> <pane-path> <fakebin> [VAR=val ...]
# Runs a captured launch command the way the destination pane would: from the
# pane's cwd with the fakebin on PATH and any extra environment assignments.
# The command is text the suite already received from the spawn, so bash -c
# reproduces the pane's shell read of it.
fm_eval_launch() {
  local launch=$1 pane=$2 fakebin=$3
  shift 3
  (cd "$pane" && env "$@" PATH="$fakebin:${FM_TEST_BASE_PATH:-/usr/bin:/bin:/usr/sbin:/sbin}" bash -c "$launch")
}

# --- agent-named process stand-ins ------------------------------------------
#
# fm_agent_standin <dir> echoes the path of a long-running native executable
# that a liveness case symlinks under a harness name (`ln -s "$standin"
# "$bin/pi"`), so the kernel records the harness name as the process identity
# while a real process runs. Symlink it, never copy it: a copied platform binary
# fails code-signing validation and is killed on macOS arm64.
#
# The target must not dispatch on its own invoked name. A multicall coreutils
# (uutils, the Ubuntu 26.04 default, or busybox) resolves the applet from that
# name: a host `sleep` invoked through a symlink named `pi` refuses or runs the
# wrong applet and exits at once, so the agent-named process never exists. The
# helper compiles a dedicated spinner when a C compiler exists, falls back to the
# host `sleep` only when it demonstrably survives a foreign name, and otherwise
# returns nonzero so the caller can skip with a reason rather than fail.
# fm_agent_standin_alive <path> is that survival check: it starts <path> and
# succeeds only if it is still running a moment later.
fm_agent_standin_alive() {  # <path>
  local pid
  "$1" 60 >/dev/null 2>&1 &
  pid=$!
  sleep 0.2
  kill -0 "$pid" 2>/dev/null || { wait "$pid" 2>/dev/null; return 1; }
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
}

fm_agent_standin() {  # <dir> -> echoes the stand-in path; nonzero when none survives a foreign name
  local dir=$1 cc_bin sleep_bin
  mkdir -p "$dir" || return 1
  cc_bin=$(command -v cc 2>/dev/null || command -v gcc 2>/dev/null || true)
  if [ -n "$cc_bin" ] &&
    printf '%s\n' '#include <unistd.h>' 'int main(void){int i;for(i=0;i<600;i++)sleep(1);return 0;}' > "$dir/standin.c" &&
    "$cc_bin" -o "$dir/standin" "$dir/standin.c" 2>/dev/null &&
    fm_agent_standin_alive "$dir/standin"; then
    printf '%s\n' "$dir/standin"
    return 0
  fi
  rm -f "$dir/standin"
  sleep_bin=$(command -v sleep) || return 1
  ln -s "$sleep_bin" "$dir/standin" 2>/dev/null || return 1
  if ! fm_agent_standin_alive "$dir/standin"; then
    rm -f "$dir/standin"
    return 1
  fi
  printf '%s\n' "$dir/standin"
}

# --- portable file timestamps -----------------------------------------------

# fm_touch_epoch <epoch> <path> [path...]: set each path's modification time to
# an absolute epoch second on every supported host.
#
# There is no portable touch(1) flag that takes an epoch: `touch -d @<epoch>` is
# a GNU extension and BSD touch rejects it outright ("out of range or illegal
# time specification"), leaving the file at its current mtime. A test that wants
# a beacon aged 700 seconds then silently measures a brand-new one.
# `touch -t [[CC]YY]MMDDhhmm[.SS]` is POSIX and both accept it, so the only
# host-specific step left is turning the epoch into that stamp, and date(1)
# spells that two incompatible ways. Probe them in this order: GNU date rejects
# `-r <seconds>` (its -r takes a file), while BSD date rejects `-d` as an
# illegal option, so whichever runs is the one that understood the request.
# TZ is pinned to UTC for date and touch so repeated DST hours stay unambiguous.
fm_touch_epoch() {
  local epoch=$1 stamp
  shift
  stamp=$(TZ=UTC0 date -d "@$epoch" +%Y%m%d%H%M.%S 2>/dev/null) \
    || stamp=$(TZ=UTC0 date -r "$epoch" +%Y%m%d%H%M.%S 2>/dev/null) \
    || fail "fm_touch_epoch: date(1) accepted neither -d @<epoch> nor -r <epoch>"
  TZ=UTC0 touch -t "$stamp" "$@" \
    || fail "fm_touch_epoch: touch -t $stamp failed for $*"
}

# --- deterministic git identity and fixtures --------------------------------

# fm_git_identity [name] [email]: export a fixed author/committer identity so
# fixture commits never depend on the host git config.
fm_git_identity() {
  export GIT_AUTHOR_NAME=${1:-fmtest} GIT_AUTHOR_EMAIL=${2:-fmtest@example.invalid}
  export GIT_COMMITTER_NAME=$GIT_AUTHOR_NAME GIT_COMMITTER_EMAIL=$GIT_AUTHOR_EMAIL
}

# fm_git_init_commit <dir>: create a git repo at <dir> with a README and one
# commit. Uses an inline identity so it works whether or not fm_git_identity was
# called. The initial branch is pinned rather than inherited from
# init.defaultBranch, so a fixture that names main resolves the same on a
# developer machine and on a runner that still defaults to master.
fm_git_init_commit() {
  local dir=$1
  mkdir -p "$dir"
  git -C "$dir" init -q -b main
  printf '# %s\n' "$(basename "$dir")" > "$dir/README.md"
  git -C "$dir" add README.md
  git -C "$dir" -c user.name='Firstmate Tests' -c user.email='tests@example.invalid' commit -qm initial
}

# fm_git_add_origin <repo> <bare>: clone <repo> bare into <bare> and register it
# as <repo>'s origin via a file:// URL (so later clones resolve an absolute path).
fm_git_add_origin() {
  local repo=$1 remote=$2 remote_abs
  git clone --quiet --bare "$repo" "$remote"
  remote_abs=$(cd "$remote" && pwd)
  git -C "$repo" remote add origin "file://$remote_abs"
}

# fm_git_worktree <repo> <worktree> <branch>: initialize <repo> with one commit
# and a local bare origin, then add a worktree on a fresh branch.
fm_git_worktree() {
  local repo=$1 worktree=$2 branch=$3
  fm_git_init_commit "$repo"
  fm_git_add_origin "$repo" "$repo.origin.git"
  git -C "$repo" worktree add --quiet -b "$branch" "$worktree"
}

# --- state/<id>.meta writers ------------------------------------------------

# Path of one steering-inbox record by sequence: the root when unhandled, else
# handled/ (an inline steer is written there already taken).
fm_inbox_record() {  # <inbox-dir> <seq>
  if [ -e "$1/$2.msg" ]; then printf '%s/%s.msg' "$1" "$2"; else printf '%s/handled/%s.msg' "$1" "$2"; fi
}

# fm_write_meta <file> <key=val> ...: write the given key=val lines to a meta
# file (truncating any prior content).
fm_write_meta() {
  local file=$1 kv
  shift
  : > "$file"
  for kv in "$@"; do
    printf '%s\n' "$kv" >> "$file"
  done
}

# fm_write_secondmate_meta <file> <home> [window] [projects] [harness]: write the
# standard kind=secondmate meta block used across the secondmate suites. Window
# defaults to firstmate:fm-<id>, projects defaults to alpha, and harness defaults
# to echo to match the common case.
fm_write_secondmate_meta() {
  local file=$1 home=$2 id window projects=${4:-alpha} harness=${5:-echo}
  id=$(basename "$file" .meta)
  window=${3:-firstmate:fm-$id}
  fm_write_meta "$file" \
    "window=$window" \
    "endpoint_task_id=$id" \
    "worktree=$home" \
    "project=$home" \
    "harness=$harness" \
    "kind=secondmate" \
    "mode=secondmate" \
    "yolo=off" \
    "home=$home" \
    "projects=$projects"
}

# fm_write_office_home <home> <id> [record-line...]: make <home> an office
# (bin/fm-office-authority-lib.sh): both markers, the charter heading, and,
# when record lines are given, config/office-authority holding the version line
# and those lines, proven by a receipt committed the way the main home's
# publish does. With no record lines nothing is published.
fm_write_office_home() {
  local home=$1 id=$2
  shift 2
  mkdir -p "$home/data" "$home/config"
  printf '%s\n' "$id" > "$home/.fm-secondmate-home"
  printf '%s\n' "$id" > "$home/.fm-office"
  printf '# Charter\n\n# Office authority\n' > "$home/data/charter.md"
  [ "$#" -gt 0 ] || return 0
  printf '%s\n' fm-office-authority-v1 "$@" > "$home/config/office-authority"
  bash -c '. "$1/bin/fm-config-inherit-lib.sh" && fm_inherit_receipt_commit "$2/.fm-inherit-office-authority.generation" "$2/office-authority"' \
    _ "$ROOT" "$home/config" || fail "could not commit the office authority receipt in $home"
}

# --- common assertions ------------------------------------------------------

# assert_equals <expected> <actual> <msg>
assert_equals() {
  [ "$1" = "$2" ] || fail "$3 (expected '$1', got '$2')"
}

# assert_not_equals <unexpected> <actual> <msg>
assert_not_equals() {
  [ "$1" != "$2" ] || fail "$3 (unexpectedly got '$1')"
}

# assert_contains <haystack> <needle> <msg>
assert_contains() {
  case "$1" in
    *"$2"*) : ;;
    *) fail "$3 (missing: '$2')"$'\n'"--- output ---"$'\n'"$1" ;;
  esac
}

# assert_not_contains <haystack> <needle> <msg>
assert_not_contains() {
  case "$1" in
    *"$2"*) fail "$3 (unexpected: '$2')"$'\n'"--- output ---"$'\n'"$1" ;;
    *) : ;;
  esac
}

# expect_code <expected> <actual> <label>
expect_code() {
  local expected=$1 actual=$2 label=$3
  [ "$actual" = "$expected" ] || fail "$label: expected exit $expected, got $actual"
}

# assert_grep <pattern> <file> <msg>: fixed-string grep must match in <file>.
# `--` guards patterns that begin with '-' (e.g. backlog/registry lines).
assert_grep() {
  grep -F -- "$1" "$2" >/dev/null || fail "$3"
}

# assert_no_grep <pattern> <file> <msg>: fixed-string grep must NOT match.
assert_no_grep() {
  ! grep -F -- "$1" "$2" >/dev/null || fail "$3"
}

# assert_no_regex <pattern> <file> <msg>: extended-regex must NOT match.
# assert_*_grep are fixed-string, so an anchored pattern given to them searches
# for a literal caret and can never match - an absence assertion written that
# way passes no matter what the file holds. Use this for any anchored absence.
assert_no_regex() {
  local status=0
  grep -E -- "$1" "$2" >/dev/null || status=$?
  [ "$status" -eq 1 ] || fail "$3 (grep status: $status)"
}

# assert_absent <path> <msg>: path must not exist.
assert_absent() {
  [ ! -e "$1" ] || fail "$2"
}

# assert_present <path> <msg>: path must exist.
assert_present() {
  [ -e "$1" ] || fail "$2"
}

# fm_test_base_path_sans <base_path> <tool...>: returns the path to a single
# curated directory that resolves every tool <base_path> would have resolved,
# except the named ones. Some hosts have real system binaries (node, orca,
# ...) sitting in BASE_PATH; a fixture that simulates a tool as missing by
# omitting it from fakebin still falls through to that host binary via
# BASE_PATH, silently defeating the simulation. Dropping whole directories
# out of BASE_PATH is not a safe fix: on a usr-merged host /bin, /sbin, and
# /usr/sbin are symlinks that collapse to the same directory as /usr/bin, so
# dropping any one of them because it resolves the excluded tool drops every
# other tool a test still needs (git, awk, sed, ...) too. Building a curated
# directory instead hides only the named tool(s). Use only at the specific
# assertions that simulate a tool as absent - every other case keeps using
# bare BASE_PATH.
fm_test_base_path_sans() {
  local base_path=$1 dir src entry name tool skip
  shift
  local tools=("$@")
  dir=$(fm_test_tmproot fm-base-path-sans) || return 1
  local dirs
  IFS=: read -ra dirs <<< "$base_path"
  for src in "${dirs[@]}"; do
    [ -d "$src" ] || continue
    for entry in "$src"/*; do
      [ -e "$entry" ] || [ -L "$entry" ] || continue
      name=${entry##*/}
      [ -e "$dir/$name" ] && continue
      skip=0
      for tool in "${tools[@]}"; do
        if [ "$name" = "$tool" ]; then
          skip=1
          break
        fi
      done
      [ "$skip" -eq 1 ] && continue
      ln -s "$entry" "$dir/$name" 2>/dev/null || true
    done
  done
  printf '%s\n' "$dir"
}

link_real_pi_dependency() {
  local package_dir=$1 fixture=$2 dependency=$3 candidate
  for candidate in "$package_dir/node_modules/$dependency" "$package_dir/../../$dependency"; do
    if [ -f "$candidate/package.json" ]; then
      ln -s "$candidate" "$fixture/node_modules/$dependency" || return 1
      return 0
    fi
  done
  echo "missing Pi dependency $dependency: checked $package_dir/node_modules and $package_dir/../.." >&2
  return 1
}
