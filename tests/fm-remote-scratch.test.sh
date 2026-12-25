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
#   mark   new folder                        -> created, marker written, host recorded once
#   mark   another owner's marker            -> refused, marker unchanged, nothing recorded
#   mark   existing unmarked folder          -> refused (empty or not), left unmarked
#   mark   another home marks this one's     -> refused, the first marker stays
#   clear  recorded host (mark round trip)   -> cleared without --host
#   clear  no marker / another owner's marker-> kept with the reason, never deleted
#   clear  landed repo                       -> cleared, siblings untouched
#   clear  uncommitted / unpushed / stashed  -> kept with the reason, not removed
#   clear  kept for work, ignored build output -> bin, obj, node_modules removed (FLEET-1001); every
#          untracked, changed, unpushed and stashed work survives, the freed size is reported
#   clear  tracked bin, .env, logs, TestResults, nested repos, symlinked node_modules -> survive
#   clear  bin with no ignore rule, only ignored files in it -> survives, not counted as output
#   clear  output that cannot be listed or fully removed -> said in the kept line, exit 0
#   clear  unreadable repo / unmarked / other-owner / foreign-user folder -> output untouched
#   clear  clean folder with build output    -> still cleared whole
#   clear  unreadable folder                 -> kept, reported
#   clear  files that cannot be removed      -> kept, reported, exit 0
#   clear  files owned by another user       -> kept, reported, nothing removed
#   clear  unreachable host                  -> noted, exit 0, other hosts still done
#   clear  unreachable then reachable        -> the second run clears (no sticky state)
#   clear  other folder names                -> never touched (prefix, dot, slash, symlink)
#   clear  no hosts configured               -> no ssh call at all
#   sweep  closed tasks of this home         -> listed with size and verdict, deletes nothing
#   sweep  unmarked / other-owner folders    -> listed with why they are never deleted
#   sweep  kept folder with build output     -> says how much is rebuildable, deletes nothing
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
[ -z "${FAKE_REMOTE_TMPDIR:-}" ] || export TMPDIR="$FAKE_REMOTE_TMPDIR"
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

# mark <world> <name>: mark the folder as this home's on host box through the
# real mark command, then forget the host record so each test picks its hosts.
mark() {
  run_script "$1" mark "$2" box
  assert_equals 0 "$(rc_of "$1")" "mark $2 must succeed: $(cat "$1/stderr")"
  rm -f "$1/state/$2.remote-scratch-hosts"
}

# foreign_marker <world> <name>: a marker another home wrote.
foreign_marker() {
  mkdir -p "$1/remote/fm-scratch/$2"
  printf 'home=elsewhere:/other/home\ntask=%s\n' "$2" > "$1/remote/fm-scratch/$2/.fm-scratch-owner"
}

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
  mkdir -p "$w/remote/fm-scratch/task-a-b" "$w/remote/fm-scratch/other"
  mark "$w" task-a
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
    mark "$w" task-a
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
  mark "$w" task-a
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
  mark "$w" task-a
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
  mark "$w" task-a
  printf 'x\n' > "$w/remote/fm-scratch/task-a/f"
  run_script "$w" clear task-a --host down --host box
  assert_equals 0 "$(rc_of "$w")" "an unreachable host must not fail the clear"
  assert_grep "host unreachable" "$w/stderr" "the unreachable host must be reported"
  assert_absent "$w/remote/fm-scratch/task-a" "the reachable host must still be cleared"
  # Recovery: the failed host left nothing behind, and a later run on a good host works.
  mark "$w" task-a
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
  mark "$w" task-a
  : > "$w/ssh.log"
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

test_mark_writes_the_owner_marker_and_records_the_host_once() {
  local w; w=$(make_world mark)
  run_script "$w" mark task-a box
  assert_equals 0 "$(rc_of "$w")" "mark must exit 0"
  assert_grep "task=task-a" "$w/remote/fm-scratch/task-a/.fm-scratch-owner" "the marker must name the task"
  assert_grep "remote scratch marked: box:" "$w/stdout" "the mark must be reported"
  run_script "$w" mark task-a box
  assert_equals 0 "$(rc_of "$w")" "marking again must succeed"
  assert_equals box "$(cat "$w/state/task-a.remote-scratch-hosts")" "the host must be recorded exactly once"
  printf 'x\n' > "$w/remote/fm-scratch/task-a/build.log"
  run_script "$w" clear task-a
  assert_absent "$w/remote/fm-scratch/task-a" "clear must use the host the task recorded"
  assert_grep "remote scratch cleared: box:" "$w/stdout" "the clear must be reported"
  run_script "$w" mark task-a down
  assert_equals 1 "$(rc_of "$w")" "marking on an unreachable host must fail"
  assert_no_grep down "$w/state/task-a.remote-scratch-hosts" "an unreachable host must not be recorded"
  pass "mark writes the owner marker, records the host once, and clear uses that record"
}

test_unmarked_and_other_owner_folders_are_never_deleted() {
  local w; w=$(make_world owners)
  mkdir -p "$w/remote/fm-scratch/task-a"
  printf 'x\n' > "$w/remote/fm-scratch/task-a/f"
  foreign_marker "$w" task-b
  printf 'x\n' > "$w/remote/fm-scratch/task-b/f"
  run_script "$w" clear task-a --host box
  assert_present "$w/remote/fm-scratch/task-a/f" "an unmarked folder must be kept"
  assert_grep "kept: no owner marker" "$w/stderr" "the unmarked folder must be reported"
  run_script "$w" clear task-b --host box
  assert_present "$w/remote/fm-scratch/task-b/f" "another home's folder must be kept"
  assert_grep "kept: marked by another home or task" "$w/stderr" "the other owner must be reported"
  run_script "$w" mark task-b box
  assert_equals 1 "$(rc_of "$w")" "mark must refuse another owner's folder"
  assert_grep "home=elsewhere:/other/home" "$w/remote/fm-scratch/task-b/.fm-scratch-owner" "another owner's marker must stay"
  [ ! -e "$w/state/task-b.remote-scratch-hosts" ] || fail "a refused mark must record no host"
  mkdir -p "$w/remote/fm-scratch/task-e"
  for name in task-a task-e; do
    run_script "$w" mark "$name" box
    assert_equals 1 "$(rc_of "$w")" "mark must refuse the existing unmarked folder $name"
    assert_grep "without an owner marker" "$w/stderr" "the refused unmarked folder $name must be reported"
    [ ! -e "$w/remote/fm-scratch/$name/.fm-scratch-owner" ] || fail "a refused mark must leave $name unmarked"
    [ ! -e "$w/state/$name.remote-scratch-hosts" ] || fail "a refused mark must record no host for $name"
  done
  run_script "$w" clear task-e --host box
  assert_present "$w/remote/fm-scratch/task-e" "an empty unmarked folder must be kept"
  pass "an unmarked or other-owner folder is kept and reported, and mark never takes it over"
}

test_a_second_home_cannot_mark_a_folder_this_home_marked() {
  local w; w=$(make_world second-home)
  run_script "$w" mark task-a box
  assert_equals 0 "$(rc_of "$w")" "the first mark must succeed"
  cp "$w/remote/fm-scratch/task-a/.fm-scratch-owner" "$w/first-marker"
  FM_HOME=/some/other/home run_script "$w" mark task-a box
  assert_equals 1 "$(rc_of "$w")" "another home's mark must be refused"
  assert_grep "already marked by another home or task" "$w/stderr" "the refusal must name the other owner"
  cmp -s "$w/first-marker" "$w/remote/fm-scratch/task-a/.fm-scratch-owner" || fail "the first marker must stay unchanged"
  FM_HOME=/some/other/home run_script "$w" clear task-a --host box
  assert_present "$w/remote/fm-scratch/task-a/.fm-scratch-owner" "another home's clear must keep the folder"
  run_script "$w" clear task-a --host box
  assert_absent "$w/remote/fm-scratch/task-a" "the marking home's clear must clear the folder it created"
  pass "a second home cannot mark or clear a folder the first home created and marked"
}

test_keeps_a_folder_holding_files_of_another_user() {
  local w; w=$(make_world foreign-user)
  mark "$w" task-a
  printf 'x\n' > "$w/remote/fm-scratch/task-a/f"
  FM_TEST_REMOTE_SCRATCH_UID=$(( $(id -u) + 1 )) run_script "$w" clear task-a --host box
  assert_equals 0 "$(rc_of "$w")" "clear must exit 0"
  assert_present "$w/remote/fm-scratch/task-a/f" "a folder with another user's files must be kept whole"
  assert_grep "holds files owned by another user" "$w/stderr" "the other user's files must be reported"
  assert_no_grep "removal failed" "$w/stderr" "no removal may be attempted"
  pass "clear keeps a folder holding another user's files without starting a removal"
}

test_sweep_lists_closed_unmarked_and_other_owner_folders_and_deletes_nothing() {
  local w; w=$(make_world sweep)
  make_origin "$w"
  mark "$w" closed-clean; mark "$w" closed-dirty; mark "$w" open-task
  : > "$w/state/open-task.meta"
  mkdir -p "$w/remote/fm-scratch/not-mine"
  foreign_marker "$w" theirs
  head -c 3000000 /dev/zero > "$w/remote/fm-scratch/closed-clean/blob"
  clone_into "$w" "$w/remote/fm-scratch/closed-dirty/repo"
  printf 'x\n' > "$w/remote/fm-scratch/closed-dirty/repo/new.txt"
  printf 'x\n' > "$w/remote/fm-scratch/open-task/f"
  printf 'x\n' > "$w/remote/fm-scratch/not-mine/f"
  run_script "$w" sweep --host box
  assert_equals 0 "$(rc_of "$w")" "sweep must exit 0"
  grep -E $'^closed-clean\t[0-9]+\tclearable' "$w/stdout" >/dev/null || fail "a clean folder must show a size and verdict clearable: $(cat "$w/stdout")"
  grep -E $'^closed-dirty\t[0-9]+\tkept\t' "$w/stdout" >/dev/null || fail "a dirty folder must show verdict kept: $(cat "$w/stdout")"
  grep -E $'^not-mine\t[0-9]+\tunmarked\t.*never deleted' "$w/stdout" >/dev/null || fail "an unmarked folder must be listed as never deleted: $(cat "$w/stdout")"
  grep -E $'^theirs\t[0-9]+\tother-owner\t.*never deleted' "$w/stdout" >/dev/null || fail "another owner's folder must be listed as never deleted: $(cat "$w/stdout")"
  assert_no_grep "open-task" "$w/stdout" "this home's open task must not be listed"
  assert_present "$w/remote/fm-scratch/closed-clean/blob" "sweep must delete nothing"
  assert_present "$w/remote/fm-scratch/closed-dirty/repo/new.txt" "sweep must delete nothing"
  assert_present "$w/remote/fm-scratch/not-mine/f" "sweep must delete nothing"
  assert_grep "1 folder(s) of this home's open tasks skipped" "$w/stderr" "the open task must be counted"
  run_script "$w" sweep
  assert_grep "deepthought " "$w/ssh.log" "the default host must be deepthought"
  pass "sweep lists closed, unmarked and other-owner folders with size and verdict and deletes nothing"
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

# A clone whose .gitignore names the rebuildable output and other ignored
# files, with a tracked file under tracked/bin that the ignore rule also
# matches. The clone has one local commit on top of the pushed one only when
# the test makes it, so a plain clone holds no work.
seed_ignore_rules() {  # <world>
  printf 'bin/\nobj/\nnode_modules/\n.env\n*.log\nTestResults/\n' > "$1/seed/.gitignore"
  mkdir -p "$1/seed/tracked/bin"
  printf 'tool\n' > "$1/seed/tracked/bin/tool.js"
  printf 'readme\n' > "$1/seed/README"
  git -C "$1/seed" add .gitignore README
  git -C "$1/seed" add -f tracked/bin/tool.js
  git -C "$1/seed" -c user.email=t@t -c user.name=t commit -q -m rules
  git -C "$1/seed" push -q origin HEAD:refs/heads/main 2>/dev/null
}

# build_output <repo> [<mib>]: ignored output a build leaves, plus other ignored files.
build_output() {
  local repo=$1 mib=${2:-0}
  mkdir -p "$repo/bin/Debug" "$repo/obj" "$repo/node_modules/pkg" "$repo/src/obj" "$repo/TestResults"
  printf 'x\n' > "$repo/bin/Debug/app.dll"
  printf 'x\n' > "$repo/obj/project.assets.json"
  printf 'x\n' > "$repo/node_modules/pkg/index.js"
  printf 'x\n' > "$repo/src/obj/o.txt"
  printf 'x\n' > "$repo/TestResults/r.trx"
  printf 'SECRET=1\n' > "$repo/.env"
  printf 'log\n' > "$repo/build.log"
  [ "$mib" -eq 0 ] || head -c $((mib * 1048576)) /dev/zero > "$repo/bin/Debug/big.bin"
}

test_a_kept_folder_loses_its_rebuildable_output_and_keeps_all_work() {
  local w kind repo
  for kind in untracked changed unpushed stashed; do
    w=$(make_world "strip-$kind")
    make_origin "$w"; seed_ignore_rules "$w"
    mark "$w" task-a
    repo="$w/remote/fm-scratch/task-a/repo"
    clone_into "$w" "$repo"
    build_output "$repo" 5
    case $kind in
      untracked) printf 'x\n' > "$repo/probe.txt" ;;
      changed) printf 'edit\n' >> "$repo/README" ;;
      unpushed) git -C "$repo" -c user.email=t@t -c user.name=t commit -q --allow-empty -m local ;;
      stashed)
        printf 'edit\n' >> "$repo/README"
        git -C "$repo" -c user.email=t@t -c user.name=t stash push -q -m s
        ;;
    esac
    run_script "$w" clear task-a --host box
    assert_equals 0 "$(rc_of "$w")" "$kind: clear must exit 0"
    assert_absent "$repo/bin" "$kind: an ignored bin must go"
    assert_absent "$repo/obj" "$kind: an ignored obj must go"
    assert_absent "$repo/node_modules" "$kind: an ignored node_modules must go"
    assert_absent "$repo/src/obj" "$kind: an ignored obj below the top must go"
    assert_present "$repo/.git" "$kind: the git copy must stay"
    assert_present "$w/remote/fm-scratch/task-a/.fm-scratch-owner" "$kind: the folder and its marker must stay"
    assert_grep "kept: git repository" "$w/stderr" "$kind: the folder must still be reported as kept for the same reason"
    grep -E 'freed [5-9] MiB of rebuildable output' "$w/stderr" >/dev/null || fail "$kind: the freed size must be reported: $(cat "$w/stderr")"
    assert_present "$repo/.env" "$kind: an ignored .env must stay"
    assert_present "$repo/build.log" "$kind: a log must stay"
    assert_present "$repo/TestResults/r.trx" "$kind: TestResults must stay"
    assert_present "$repo/tracked/bin/tool.js" "$kind: a tracked bin file must stay"
    case $kind in
      untracked) assert_present "$repo/probe.txt" "$kind: the untracked file must stay" ;;
      changed) assert_grep edit "$repo/README" "$kind: the changed file must stay" ;;
      unpushed) [ "$(git -C "$repo" log --oneline origin/main..HEAD | wc -l)" -eq 1 ] || fail "$kind: the unpushed commit must stay" ;;
      stashed) [ "$(git -C "$repo" stash list | wc -l)" -eq 1 ] || fail "$kind: the stash must stay" ;;
    esac
  done
  pass "a kept folder loses ignored bin, obj and node_modules only; every kind of work and the freed size survive"
}

test_only_ignored_whole_directories_named_exactly_are_removed() {
  local w repo
  w=$(make_world strip-select)
  make_origin "$w"; seed_ignore_rules "$w"
  mark "$w" task-a
  repo="$w/remote/fm-scratch/task-a/repo"
  clone_into "$w" "$repo"
  printf 'x\n' > "$repo/probe.txt"
  mkdir -p "$repo/node_modules/inner" "$repo/binx" "$repo/mybin" "$repo/other/bin"
  printf 'x\n' > "$repo/node_modules/inner/f"
  printf 'x\n' > "$repo/binx/f"
  printf 'x\n' > "$repo/mybin/f"
  printf 'x\n' > "$repo/other/bin/f"
  # a nested repository inside an ignored directory is not output
  mkdir -p "$repo/obj/vendored"
  git init -q "$repo/obj/vendored"
  printf 'x\n' > "$repo/obj/vendored/f"
  # an unrelated ignored directory, and a bin that is not ignored here
  printf 'cache/\n' >> "$repo/.git/info/exclude"
  mkdir -p "$repo/cache"
  printf 'x\n' > "$repo/cache/f"
  run_script "$w" clear task-a --host box
  assert_equals 0 "$(rc_of "$w")" "clear must exit 0"
  assert_absent "$repo/node_modules" "a whole ignored node_modules must go"
  assert_absent "$repo/other/bin" "an ignored bin below the top must go"
  assert_present "$repo/binx/f" "a name that only starts with bin must stay"
  assert_present "$repo/mybin/f" "a name that only ends with bin must stay"
  assert_present "$repo/cache/f" "another ignored directory must stay"
  assert_present "$repo/obj/vendored/f" "a nested git repository must keep its ignored directory"
  assert_present "$repo/tracked/bin/tool.js" "a directory holding a tracked file must stay"
  pass "only wholly ignored directories named exactly bin, obj or node_modules go; nested repos and tracked files stay"
}

test_an_unignored_bin_and_a_repository_with_no_commit_yet() {
  local w repo
  w=$(make_world strip-nocommit)
  mark "$w" task-a
  repo="$w/remote/fm-scratch/task-a/repo"
  git init -q "$repo"
  printf 'bin/\n' > "$repo/.gitignore"
  mkdir -p "$repo/bin" "$repo/obj"
  printf 'x\n' > "$repo/bin/f"
  printf 'x\n' > "$repo/obj/f"
  run_script "$w" clear task-a --host box
  assert_absent "$repo/bin" "an ignored bin in a repository with no commit must go"
  assert_present "$repo/obj/f" "an obj that is not ignored (untracked work) must stay"
  assert_present "$repo/.gitignore" "the untracked .gitignore must stay"
  assert_grep "kept: git repository" "$w/stderr" "the folder must be kept"
  pass "a repository with no commit yet is handled, and an unignored directory is never removed"
}

test_a_bin_that_only_holds_ignored_files_but_is_not_ignored_itself_survives() {
  local w repo
  w=$(make_world strip-not-itself)
  mark "$w" task-a
  repo="$w/remote/fm-scratch/task-a/repo"
  git init -q "$repo"
  printf '*.log\n.env\n' > "$repo/.gitignore"
  mkdir -p "$repo/bin/sub"
  head -c 3145728 /dev/zero > "$repo/bin/run.log"
  printf 'SECRET=1\n' > "$repo/bin/sub/.env"
  run_script "$w" sweep --host box
  assert_grep "; 0 MiB of it is rebuildable output" "$w/stdout" "sweep must not call those files rebuildable"
  run_script "$w" clear task-a --host box
  assert_equals 0 "$(rc_of "$w")" "clear must exit 0"
  assert_present "$repo/bin/run.log" "a log in a bin that no rule ignores must stay"
  assert_present "$repo/bin/sub/.env" "an .env in a bin that no rule ignores must stay"
  assert_grep "freed 0 MiB" "$w/stderr" "nothing may be reported freed"
  assert_no_grep "could not be read or removed" "$w/stderr" "a directory that is not output is no failure"
  pass "a bin that no rule ignores stays, even when every file in it is ignored"
}

test_output_that_cannot_be_listed_or_removed_is_reported() {
  local w repo
  w=$(make_world strip-failure)
  make_origin "$w"; seed_ignore_rules "$w"
  mark "$w" task-a
  repo="$w/remote/fm-scratch/task-a/repo"
  clone_into "$w" "$repo"
  build_output "$repo"
  printf 'x\n' > "$repo/probe.txt"
  FAKE_REMOTE_TMPDIR="$w/no-such-dir" run_script "$w" sweep --host box
  assert_grep "some output could not be read or removed" "$w/stdout" "sweep must report output it could not list"
  FAKE_REMOTE_TMPDIR="$w/no-such-dir" run_script "$w" clear task-a --host box
  assert_equals 0 "$(rc_of "$w")" "a failed listing must not fail the clear"
  assert_present "$repo/bin/Debug/app.dll" "output that was never listed must stay"
  assert_grep "some output could not be read or removed" "$w/stderr" "clear must report output it could not list"
  chmod 555 "$repo/node_modules/pkg"
  run_script "$w" clear task-a --host box
  chmod 755 "$repo/node_modules/pkg"
  assert_equals 0 "$(rc_of "$w")" "a failed strip must not fail the clear"
  assert_present "$repo/node_modules/pkg/index.js" "a file that cannot be removed must remain"
  assert_absent "$repo/bin" "the other output must still go"
  assert_grep "some output could not be read or removed" "$w/stderr" "the failed removal must be reported"
  run_script "$w" clear task-a --host box
  assert_absent "$repo/node_modules" "a later clear must remove the rest"
  assert_no_grep "could not be read or removed" "$w/stderr" "a complete strip reports no failure"
  pass "output that cannot be listed or removed is reported and never fails the clear"
}

test_a_symlinked_node_modules_and_its_target_survive() {
  local w repo
  w=$(make_world strip-symlink)
  make_origin "$w"; seed_ignore_rules "$w"
  printf 'node_modules\nbin\n' >> "$w/seed/.gitignore"
  git -C "$w/seed" -c user.email=t@t -c user.name=t commit -q -am ignore-links
  git -C "$w/seed" push -q origin HEAD:refs/heads/main 2>/dev/null
  mark "$w" task-a
  repo="$w/remote/fm-scratch/task-a/repo"
  clone_into "$w" "$repo"
  printf 'x\n' > "$repo/probe.txt"
  mkdir -p "$w/outside/target" "$w/remote/fm-scratch/task-a/shared"
  printf 'keep\n' > "$w/outside/target/f"
  printf 'keep\n' > "$w/remote/fm-scratch/task-a/shared/f"
  ln -s "$w/outside/target" "$repo/node_modules"
  ln -s "$w/remote/fm-scratch/task-a/shared" "$repo/bin"
  mkdir -p "$repo/obj"
  ln -s "$w/outside/target" "$repo/obj/link"
  run_script "$w" clear task-a --host box
  assert_equals 0 "$(rc_of "$w")" "clear must exit 0"
  [ -L "$repo/node_modules" ] || fail "a symlinked node_modules must stay"
  [ -L "$repo/bin" ] || fail "a symlinked bin must stay"
  assert_present "$w/outside/target/f" "the target outside the folder must stay"
  assert_present "$w/remote/fm-scratch/task-a/shared/f" "the target inside the folder must stay"
  assert_absent "$repo/obj" "a real ignored obj goes, and the link inside it is removed without following it"
  assert_present "$w/outside/target/f" "a symlink inside a removed directory must not be followed"
  pass "a symlinked node_modules or bin and its target survive, and links are never followed"
}

test_an_unreadable_repository_is_left_alone_but_a_sound_one_is_stripped() {
  local w good bad
  w=$(make_world strip-unreadable)
  make_origin "$w"; seed_ignore_rules "$w"
  mark "$w" task-a
  good="$w/remote/fm-scratch/task-a/good"
  bad="$w/remote/fm-scratch/task-a/bad"
  clone_into "$w" "$good"; clone_into "$w" "$bad"
  build_output "$good"; build_output "$bad"
  printf 'x\n' > "$good/probe.txt"
  printf 'garbage\n' > "$bad/.git/HEAD"
  run_script "$w" clear task-a --host box
  assert_equals 0 "$(rc_of "$w")" "clear must exit 0"
  assert_absent "$good/bin" "the sound copy must be stripped"
  assert_present "$bad/bin/Debug/app.dll" "a copy git cannot read must not be touched"
  assert_present "$bad/node_modules/pkg/index.js" "a copy git cannot read must not be touched"
  assert_present "$bad/.git" "the unreadable copy must stay"
  assert_grep "some output could not be read or removed" "$w/stderr" "the skipped copy must be reported"
  assert_grep "kept: git repository" "$w/stderr" "the folder must be kept"
  pass "a copy whose git reads fail is skipped whole while a sound sibling is stripped"
}

test_unmarked_other_owner_and_foreign_user_folders_keep_their_output() {
  local w repo
  w=$(make_world strip-guards)
  make_origin "$w"; seed_ignore_rules "$w"
  for name in task-a task-b; do
    mkdir -p "$w/remote/fm-scratch/$name"
    clone_into "$w" "$w/remote/fm-scratch/$name/repo"
    build_output "$w/remote/fm-scratch/$name/repo"
    printf 'x\n' > "$w/remote/fm-scratch/$name/repo/probe.txt"
  done
  # task-a has no marker; task-b carries another home's marker.
  foreign_marker "$w" task-b
  run_script "$w" clear task-a --host box
  run_script "$w" clear task-b --host box
  for name in task-a task-b; do
    repo="$w/remote/fm-scratch/$name/repo"
    assert_present "$repo/bin/Debug/app.dll" "$name: output of an unmarked or other-owner folder must stay"
    assert_present "$repo/node_modules/pkg/index.js" "$name: output of an unmarked or other-owner folder must stay"
  done
  w=$(make_world strip-foreign)
  make_origin "$w"; seed_ignore_rules "$w"
  mark "$w" task-a
  repo="$w/remote/fm-scratch/task-a/repo"
  clone_into "$w" "$repo"
  build_output "$repo"
  printf 'x\n' > "$repo/probe.txt"
  FM_TEST_REMOTE_SCRATCH_UID=$(( $(id -u) + 1 )) run_script "$w" clear task-a --host box
  assert_equals 0 "$(rc_of "$w")" "clear must exit 0"
  assert_present "$repo/bin/Debug/app.dll" "a folder holding another user's files must keep its output"
  assert_present "$repo/node_modules/pkg/index.js" "a folder holding another user's files must keep its output"
  assert_grep "kept: git repository" "$w/stderr" "the folder must still be reported as kept"
  assert_no_grep "freed" "$w/stderr" "nothing may be reported freed"
  pass "an unmarked, other-owner or foreign-user folder keeps all its output"
}

test_a_clean_folder_with_build_output_is_still_cleared_whole() {
  local w repo
  w=$(make_world strip-clean)
  make_origin "$w"; seed_ignore_rules "$w"
  mark "$w" task-a
  repo="$w/remote/fm-scratch/task-a/repo"
  clone_into "$w" "$repo"
  build_output "$repo"
  run_script "$w" clear task-a --host box
  assert_equals 0 "$(rc_of "$w")" "clear must exit 0"
  assert_absent "$w/remote/fm-scratch/task-a" "a folder with no work must still be cleared whole"
  assert_grep "remote scratch cleared: box:" "$w/stdout" "the clear must be reported"
  assert_no_grep "freed" "$w/stderr" "a whole clear reports no partial strip"
  pass "a clean folder with ignored build output is still cleared whole"
}

test_sweep_reports_rebuildable_output_of_a_kept_folder_and_deletes_nothing() {
  local w repo
  w=$(make_world strip-sweep)
  make_origin "$w"; seed_ignore_rules "$w"
  mark "$w" closed-dirty
  repo="$w/remote/fm-scratch/closed-dirty/repo"
  clone_into "$w" "$repo"
  build_output "$repo" 5
  printf 'x\n' > "$repo/probe.txt"
  run_script "$w" sweep --host box
  assert_equals 0 "$(rc_of "$w")" "sweep must exit 0"
  grep -E $'^closed-dirty\t[0-9]+\tkept\t.*[5-9] MiB of it is rebuildable output' "$w/stdout" >/dev/null || fail "sweep must say how much is rebuildable: $(cat "$w/stdout")"
  assert_present "$repo/bin/Debug/big.bin" "sweep must delete nothing"
  assert_present "$repo/node_modules/pkg/index.js" "sweep must delete nothing"
  pass "sweep shows the rebuildable share of a kept folder and deletes nothing"
}

fm_test_run \
  test_clears_a_landed_folder_and_only_that_folder \
  test_keeps_a_folder_with_uncommitted_unpushed_or_stashed_work \
  test_keeps_and_reports_an_unreadable_folder \
  test_keeps_and_reports_files_that_cannot_be_removed \
  test_an_unreachable_host_is_reported_and_never_blocks \
  test_other_folder_names_are_never_touched \
  test_no_hosts_means_no_ssh_call \
  test_mark_writes_the_owner_marker_and_records_the_host_once \
  test_unmarked_and_other_owner_folders_are_never_deleted \
  test_a_second_home_cannot_mark_a_folder_this_home_marked \
  test_keeps_a_folder_holding_files_of_another_user \
  test_a_kept_folder_loses_its_rebuildable_output_and_keeps_all_work \
  test_only_ignored_whole_directories_named_exactly_are_removed \
  test_an_unignored_bin_and_a_repository_with_no_commit_yet \
  test_a_bin_that_only_holds_ignored_files_but_is_not_ignored_itself_survives \
  test_output_that_cannot_be_listed_or_removed_is_reported \
  test_a_symlinked_node_modules_and_its_target_survive \
  test_an_unreadable_repository_is_left_alone_but_a_sound_one_is_stripped \
  test_unmarked_other_owner_and_foreign_user_folders_keep_their_output \
  test_a_clean_folder_with_build_output_is_still_cleared_whole \
  test_sweep_reports_rebuildable_output_of_a_kept_folder_and_deletes_nothing \
  test_sweep_lists_closed_unmarked_and_other_owner_folders_and_deletes_nothing \
  test_sweep_on_an_unreachable_host_is_an_error_not_an_empty_list
