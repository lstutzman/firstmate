#!/usr/bin/env bash
# Behavior tests for bin/fm-remote-scratch.sh (FLEET-727): clearing a task's
# scratch folder on other hosts and listing closed tasks' folders there.
#
# The "remote" is a local temp directory standing in for the host's home: a fake
# ssh (fakebin/fakessh, passed as FM_SSH_BIN, never named ssh and ending in
# /bin/bash by absolute path, so it cannot resolve back to itself) runs the
# piped script with HOME set to that directory. The host name "down" refuses the
# connection the way ssh does (exit 255).
#
# Matrix:
#   clear  landed repo                       -> cleared, siblings untouched
#   clear  uncommitted / unpushed / stashed  -> kept with the reason, not removed
#   clear  unreadable folder                 -> kept, reported
#   clear  files that cannot be removed      -> kept, reported, exit 0
#   clear  unreachable host                  -> noted, exit 0, other hosts still done
#   clear  unreachable then reachable        -> the second run clears (no sticky state)
#   clear  other folder names                -> never touched (prefix, dot, slash, symlink)
#   clear  no hosts configured               -> no ssh call at all
#   sweep  closed tasks of this home only    -> listed with size and verdict, deletes nothing
#   sweep  unreachable host                  -> error exit, never an empty list
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SCRIPT="$ROOT/bin/fm-remote-scratch.sh"
TMP_ROOT=$(fm_test_tmproot fm-remote-scratch)

# make_world <name>: a home (state, data, config), a remote home and the fake ssh.
make_world() {
  local w="$TMP_ROOT/$1"
  mkdir -p "$w/state" "$w/data" "$w/config" "$w/remote/fm-scratch" "$w/fakebin"
  : > "$w/ssh.log"
  cat > "$w/fakebin/fakessh" <<'FAKE'
#!/bin/bash
while [ $# -gt 0 ]; do
  case $1 in
    -o) shift 2 ;;
    --) shift; break ;;
    *) break ;;
  esac
done
host=$1
shift
printf '%s %s\n' "$host" "$*" >> "$FAKE_SSH_LOG"
if [ "$host" = down ]; then
  echo "ssh: connect to host down port 22: Connection refused" >&2
  exit 255
fi
shift # the word bash
HOME="$FAKE_REMOTE_HOME" exec /bin/bash "$@"
FAKE
  chmod +x "$w/fakebin/fakessh"
  printf '%s\n' "$w"
}

# run_script <world> <args...>: run the script in the world; stdout, stderr and the exit code are saved.
run_script() {
  local w=$1 rc=0
  shift
  FM_STATE_OVERRIDE="$w/state" FM_DATA_OVERRIDE="$w/data" FM_CONFIG_OVERRIDE="$w/config" \
    FM_SSH_BIN="$w/fakebin/fakessh" FAKE_SSH_LOG="$w/ssh.log" FAKE_REMOTE_HOME="$w/remote" \
    "$SCRIPT" "$@" > "$w/stdout" 2> "$w/stderr" < /dev/null || rc=$?
  printf '%s\n' "$rc" > "$w/rc"
}

rc_of() { cat "$1/rc"; }

# A repository with a pushed commit; clones of it have a remote-tracking branch.
make_origin() {  # <world>
  git init -q --bare --initial-branch=main "$1/origin.git"
  git clone -q "$1/origin.git" "$1/seed" 2>/dev/null
  git -C "$1/seed" -c user.email=t@t -c user.name=t commit -q --allow-empty -m seed
  git -C "$1/seed" push -q origin HEAD:refs/heads/main 2>/dev/null
}

clone_into() {  # <world> <dir>
  git clone -q "$1/origin.git" "$2" 2>/dev/null
}

test_clears_a_landed_folder_and_only_that_folder() {
  local w; w=$(make_world landed)
  make_origin "$w"
  mkdir -p "$w/remote/fm-scratch/task-a" "$w/remote/fm-scratch/task-a-b" "$w/remote/fm-scratch/other"
  clone_into "$w" "$w/remote/fm-scratch/task-a/repo"
  printf 'log\n' > "$w/remote/fm-scratch/task-a/build.log"
  printf 'keep\n' > "$w/remote/fm-scratch/task-a-b/keep.txt"
  printf 'keep\n' > "$w/remote/fm-scratch/other/keep.txt"
  run_script "$w" clear task-a --host box
  assert_equals 0 "$(rc_of "$w")" "clear must exit 0"
  assert_absent "$w/remote/fm-scratch/task-a" "a landed folder must be cleared"
  assert_present "$w/remote/fm-scratch/task-a-b/keep.txt" "a folder that only starts with the task id must stay"
  assert_present "$w/remote/fm-scratch/other/keep.txt" "an unrelated folder must stay"
  assert_grep "remote scratch cleared: box:" "$w/stdout" "the clear must be reported"
  pass "clear removes a landed folder and nothing else"
}

test_keeps_a_folder_with_uncommitted_unpushed_or_stashed_work() {
  local w kind
  for kind in uncommitted untracked unpushed stashed detached; do
    w=$(make_world "work-$kind")
    make_origin "$w"
    mkdir -p "$w/remote/fm-scratch/task-a"
    clone_into "$w" "$w/remote/fm-scratch/task-a/repo"
    local repo="$w/remote/fm-scratch/task-a/repo"
    case $kind in
      uncommitted) printf 'x\n' >> "$repo/f.txt"; git -C "$repo" add f.txt ;;
      untracked) printf 'x\n' > "$repo/new.txt" ;;
      unpushed) git -C "$repo" -c user.email=t@t -c user.name=t commit -q --allow-empty -m local ;;
      stashed)
        printf 'x\n' > "$repo/s.txt"; git -C "$repo" add s.txt
        git -C "$repo" -c user.email=t@t -c user.name=t stash push -q -m s
        ;;
      detached)
        git -C "$repo" checkout -q --detach
        git -C "$repo" -c user.email=t@t -c user.name=t commit -q --allow-empty -m d
        ;;
    esac
    run_script "$w" clear task-a --host box
    assert_equals 0 "$(rc_of "$w")" "$kind: clear must exit 0"
    assert_present "$repo/.git" "$kind: a folder with unlanded work must be kept"
    assert_grep "kept: git repository" "$w/stderr" "$kind: the kept folder must be reported"
  done
  pass "clear keeps uncommitted, untracked, unpushed, stashed and detached work and says so"
}

test_keeps_and_reports_an_unreadable_folder() {
  local w; w=$(make_world unreadable)
  mkdir -p "$w/remote/fm-scratch/task-a/locked"
  printf 'x\n' > "$w/remote/fm-scratch/task-a/locked/f"
  chmod 000 "$w/remote/fm-scratch/task-a/locked"
  run_script "$w" clear task-a --host box
  chmod 755 "$w/remote/fm-scratch/task-a/locked"
  assert_equals 0 "$(rc_of "$w")" "clear must exit 0"
  assert_present "$w/remote/fm-scratch/task-a/locked/f" "an unreadable folder must be kept"
  assert_grep "unreadable" "$w/stderr" "the unreadable folder must be reported"
  pass "clear keeps and reports a folder it cannot read"
}

test_keeps_and_reports_files_that_cannot_be_removed() {
  local w; w=$(make_world unremovable)
  mkdir -p "$w/remote/fm-scratch/task-a/ro"
  printf 'x\n' > "$w/remote/fm-scratch/task-a/ro/f"
  chmod 555 "$w/remote/fm-scratch/task-a/ro"
  run_script "$w" clear task-a --host box
  chmod 755 "$w/remote/fm-scratch/task-a/ro"
  assert_equals 0 "$(rc_of "$w")" "a failed removal must not fail the clear"
  assert_present "$w/remote/fm-scratch/task-a/ro/f" "a file that cannot be removed must remain"
  assert_grep "removal failed" "$w/stderr" "the failed removal must be reported"
  pass "clear reports a removal it could not finish and exits 0"
}

test_an_unreachable_host_is_reported_and_never_blocks() {
  local w; w=$(make_world unreachable)
  mkdir -p "$w/remote/fm-scratch/task-a"
  printf 'x\n' > "$w/remote/fm-scratch/task-a/f"
  run_script "$w" clear task-a --host down --host box
  assert_equals 0 "$(rc_of "$w")" "an unreachable host must not fail the clear"
  assert_grep "host unreachable" "$w/stderr" "the unreachable host must be reported"
  assert_absent "$w/remote/fm-scratch/task-a" "the reachable host must still be cleared"
  # Recovery: the failed host left nothing behind, and a later run on a good host works.
  mkdir -p "$w/remote/fm-scratch/task-a"
  run_script "$w" clear task-a --host down
  assert_present "$w/remote/fm-scratch/task-a" "an unreachable answer must never count as an empty or cleared host"
  run_script "$w" clear task-a --host box
  assert_absent "$w/remote/fm-scratch/task-a" "the same folder clears once the host answers"
  pass "an unreachable host never blocks and is never read as a cleared one"
}

test_other_folder_names_are_never_touched() {
  local w name; w=$(make_world names)
  mkdir -p "$w/remote/fm-scratch/task-a" "$w/remote/fm-scratch/.hidden" "$w/outside"
  printf 'keep\n' > "$w/remote/fm-scratch/.hidden/f"
  printf 'keep\n' > "$w/outside/f"
  ln -s "$w/outside" "$w/remote/fm-scratch/link-a"
  for name in ../outside .hidden . .. 'a/b' link-a ''; do
    run_script "$w" clear "$name" --host box
  done
  assert_present "$w/remote/fm-scratch/.hidden/f" "a dot folder must never be cleared"
  assert_present "$w/outside/f" "a symlink or ../ name must never reach outside fm-scratch"
  assert_present "$w/remote/fm-scratch/task-a" "an unnamed folder must stay"
  [ -L "$w/remote/fm-scratch/link-a" ] || fail "a symlinked folder must stay"
  pass "clear touches only the one folder named exactly the task id"
}

test_no_hosts_means_no_ssh_call() {
  local w; w=$(make_world nohosts)
  mkdir -p "$w/remote/fm-scratch/task-a"
  run_script "$w" clear task-a
  assert_equals 0 "$(rc_of "$w")" "clear with no hosts must exit 0"
  [ ! -s "$w/ssh.log" ] || fail "no host configured must mean no ssh call"
  assert_present "$w/remote/fm-scratch/task-a" "nothing may be cleared without a host"
  printf '# gate hosts\n\nbox   # the gate host\n' > "$w/config/remote-scratch-hosts"
  run_script "$w" clear task-a
  assert_absent "$w/remote/fm-scratch/task-a" "a host in config/remote-scratch-hosts must be used"
  assert_grep "box " "$w/ssh.log" "the configured host name must be the one ssh got"
  pass "hosts come from config/remote-scratch-hosts, and none means nothing runs"
}

test_sweep_lists_only_this_homes_closed_tasks_and_deletes_nothing() {
  local w; w=$(make_world sweep)
  make_origin "$w"
  mkdir -p "$w/data/closed-clean" "$w/data/closed-dirty" "$w/data/open-task" "$w/data/closed-gone"
  : > "$w/state/open-task.meta"
  mkdir -p "$w/remote/fm-scratch/closed-clean" "$w/remote/fm-scratch/closed-dirty" \
    "$w/remote/fm-scratch/open-task" "$w/remote/fm-scratch/not-mine"
  head -c 3000000 /dev/zero > "$w/remote/fm-scratch/closed-clean/blob"
  clone_into "$w" "$w/remote/fm-scratch/closed-dirty/repo"
  printf 'x\n' > "$w/remote/fm-scratch/closed-dirty/repo/new.txt"
  printf 'x\n' > "$w/remote/fm-scratch/open-task/f"
  printf 'x\n' > "$w/remote/fm-scratch/not-mine/f"
  run_script "$w" sweep --host box
  assert_equals 0 "$(rc_of "$w")" "sweep must exit 0"
  assert_grep "closed-clean" "$w/stdout" "a closed clean task must be listed"
  grep -E $'^closed-clean\t[0-9]+\tclearable' "$w/stdout" >/dev/null || fail "a clean folder must show a size and verdict clearable: $(cat "$w/stdout")"
  grep -E $'^closed-dirty\t[0-9]+\tkept\t' "$w/stdout" >/dev/null || fail "a dirty folder must show verdict kept: $(cat "$w/stdout")"
  assert_no_grep "open-task" "$w/stdout" "an open task must not be listed"
  assert_no_grep "not-mine" "$w/stdout" "a folder this home does not own must not be listed"
  assert_no_grep "closed-gone" "$w/stdout" "an owned task with no remote folder must not be listed"
  assert_present "$w/remote/fm-scratch/closed-clean/blob" "sweep must delete nothing"
  assert_present "$w/remote/fm-scratch/closed-dirty/repo/new.txt" "sweep must delete nothing"
  assert_grep "1 owned folder(s) skipped because the task is still open" "$w/stderr" "the open task must be counted"
  run_script "$w" sweep
  assert_grep "deepthought " "$w/ssh.log" "the default host must be deepthought"
  pass "sweep lists this home's closed tasks with size and verdict and deletes nothing"
}

test_sweep_on_an_unreachable_host_is_an_error_not_an_empty_list() {
  local w; w=$(make_world sweep-down)
  mkdir -p "$w/data/closed-clean"
  run_script "$w" sweep --host down
  assert_equals 1 "$(rc_of "$w")" "an unreachable host must fail the sweep"
  assert_grep "cannot list down:fm-scratch" "$w/stderr" "the failure must be named"
  assert_no_grep "closed-clean" "$w/stdout" "no row may be invented"
  pass "sweep treats an unanswered host as an error, never as an empty list"
}

fm_test_run \
  test_clears_a_landed_folder_and_only_that_folder \
  test_keeps_a_folder_with_uncommitted_unpushed_or_stashed_work \
  test_keeps_and_reports_an_unreadable_folder \
  test_keeps_and_reports_files_that_cannot_be_removed \
  test_an_unreachable_host_is_reported_and_never_blocks \
  test_other_folder_names_are_never_touched \
  test_no_hosts_means_no_ssh_call \
  test_sweep_lists_only_this_homes_closed_tasks_and_deletes_nothing \
  test_sweep_on_an_unreachable_host_is_an_error_not_an_empty_list
