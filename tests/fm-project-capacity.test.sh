#!/usr/bin/env bash
# Behavior tests for project capacity admission: a project that declares how
# many workers it admits at once on this machine never gets a fresh worker
# launched beyond that number (bin/fm-project-capacity-lib.sh owns the
# contract; bin/fm-spawn.sh runs the check). The opt-in lane capacity spawn
# gate (config/lane-capacity admit-spawns; bin/fm-capacity.sh owns the verdict)
# is covered here too, because it defers through the same spawn path.
#
# Every case drives the real bin/fm-spawn.sh against a real project clone with
# an origin, fake tmux and treehouse binaries that log every call, and a real
# markdown backlog when tasks-axi is installed. A deferred spawn is judged by
# what it left behind - no task record, no rendered launch brief, no endpoint,
# no worktree allocation, and a backlog item still queued - never by wording
# alone. The landing-lag cases below drive the same admission point for
# a project whose oldest ready PR has waited too long to land.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"

unset TASKS_AXI_BACKEND || :

SPAWN="$ROOT/bin/fm-spawn.sh"
TEARDOWN="$ROOT/bin/fm-teardown.sh"
TMP_ROOT=$(fm_test_tmproot fm-project-capacity)
DEFER_EXIT=75
HAVE_TASKS_AXI=0
command -v tasks-axi >/dev/null 2>&1 && HAVE_TASKS_AXI=1

# --- fixture ----------------------------------------------------------------

write_brief() {  # <home> <id>
  mkdir -p "$1/data/$2"
  cat > "$1/data/$2/brief.md" <<EOF
# Task
## Captain's intent
Run the project's heavy suite for $2.

## Firstmate spec
Exercise project capacity admission.

# Definition of done
Delivery contract: mode=no-mistakes
EOF
}

# A Firstmate home with its own backlog (when tasks-axi is installed) and a
# brief for every named task.
make_home() {  # <home> [task-id...]
  local home=$1 id
  shift
  mkdir -p "$home/state" "$home/config" "$home/data" "$home/projects"
  touch "$home/state/.last-watcher-beat"
  printf '%s\n' codex > "$home/config/crew-harness"
  if [ "$HAVE_TASKS_AXI" = 1 ]; then
    printf '%s\n' '# Backlog' '' '## In flight' '' '## Queued' '' '## Done' \
      > "$home/data/backlog.md"
    cat > "$home/.tasks.toml" <<'EOF'
backend = "markdown"

[markdown]
path = "data/backlog.md"
EOF
  fi
  for id in "$@"; do
    write_brief "$home" "$id"
    add_item "$home" "$id"
  done
}

# A case: one home, a project clone with an origin, and fake tmux/treehouse
# that record every call so a deferral can be proved to have created nothing.
make_case() {  # <name> [task-id...]
  local name=$1 case_dir fakebin
  shift
  case_dir="$TMP_ROOT/$name"
  mkdir -p "$case_dir"
  fakebin=$(fm_fakebin "$case_dir")
  : > "$case_dir/calls.log"
  cat > "$fakebin/tmux" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FM_FAKE_CALL_LOG"
window_file="$FM_FAKE_CALL_LOG.window"
case "$*" in
  *"#{pane_current_path}"*)
    # A spawn that is told to hold waits here, after its capacity check and
    # while it still holds the project lock, until the test releases it.
    if [ -n "${FM_FAKE_HOLD:-}" ]; then
      : > "$FM_FAKE_HOLD.reached"
      i=0
      while [ ! -f "$FM_FAKE_HOLD.release" ]; do
        i=$((i + 1))
        [ "$i" -lt 400 ] || exit 1
        sleep 0.05
      done
    fi
    printf '%s\n' "${FM_FAKE_PANE_PATH:-}"
    exit 0
    ;;
esac
case "${1:-}" in
  display-message) printf 'firstmate\n' ;;
  list-windows) [ ! -s "$window_file" ] || cat "$window_file" ;;
  new-window)
    name=
    previous=
    for arg in "$@"; do
      [ "$previous" = -n ] && name=$arg
      previous=$arg
    done
    grep -Fqx -- "$name" "$window_file" 2>/dev/null || printf '%s\n' "$name" >> "$window_file"
    ;;
  kill-window)
    target=
    previous=
    for arg in "$@"; do
      [ "$previous" = -t ] && target=$arg
      previous=$arg
    done
    target=${target##*:}
    target=${target#=}
    grep -Fvx -- "$target" "$window_file" 2>/dev/null > "$window_file.tmp" || true
    mv "$window_file.tmp" "$window_file"
    ;;
esac
exit 0
SH
  cat > "$fakebin/treehouse" <<'SH'
#!/usr/bin/env bash
printf 'treehouse %s\n' "$*" >> "$FM_FAKE_CALL_LOG"
exit 0
SH
  chmod +x "$fakebin/tmux" "$fakebin/treehouse"
  fm_fake_exit0 "$fakebin" gh gh-axi no-mistakes
  fm_git_init_commit "$case_dir/project"
  fm_git_add_origin "$case_dir/project" "$case_dir/project.origin.git"
  fm_git_init_commit "$case_dir/other-project"
  fm_git_add_origin "$case_dir/other-project" "$case_dir/other-project.origin.git"
  make_home "$case_dir/home" "$@"
  printf '%s\n' "$case_dir"
}

add_item() {  # <home> <id>
  [ "$HAVE_TASKS_AXI" = 1 ] || return 0
  tasks-axi add "$2" "item for $2" --kind ship --file "$1/data/backlog.md" >/dev/null
}

row_state() {  # <home> <id>
  tasks-axi show "$2" --file "$1/data/backlog.md" 2>/dev/null |
    sed -n 's/^  state: *//p' | head -1
}

declare_capacity() {  # <home> <line>...
  local home=$1
  shift
  printf '%s\n' "$@" > "$home/config/project-capacity"
}

# A live worker already on a project: the record shape bin/fm-spawn.sh
# publishes, with its backlog item In flight so cleanup can close it.
write_live() {  # <home> <id> <project-dir> [extra-line...]
  local home=$1 id=$2 project=$3
  shift 3
  fm_write_meta "$home/state/$id.meta" \
    "window=firstmate:fm-$id" \
    "endpoint_task_id=$id" \
    "worktree=$home/absent-worktree-$id" \
    "project=$project" \
    "harness=codex" \
    "kind=ship" \
    "mode=no-mistakes" \
    "yolo=off" \
    "spawn_gen=s-$id" \
    "$@"
  if [ "$HAVE_TASKS_AXI" = 1 ]; then
    add_item "$home" "$id"
    tasks-axi start "$id" --file "$home/data/backlog.md" >/dev/null
  fi
}

# One isolated worktree per spawn, so every admitted launch has its own copy.
new_worktree() {  # <case-dir> <name>
  git -C "$1/project" worktree add --quiet -b "wt-$2" "$1/wt-$2"
  printf '%s\n' "$1/wt-$2"
}

run_spawn() {  # <case-dir> <home> <pane-path> <args...>
  local case_dir=$1 home=$2 pane=$3
  shift 3
  FM_ROOT_OVERRIDE='' FM_HOME="$home" \
    FM_STATE_OVERRIDE='' FM_DATA_OVERRIDE='' FM_PROJECTS_OVERRIDE='' FM_CONFIG_OVERRIDE='' \
    FM_SPAWN_NO_GUARD=1 TMUX="fake,1,0" FM_BACKEND=tmux \
    FM_FAKE_PANE_PATH="$pane" FM_FAKE_CALL_LOG="$case_dir/calls.log" \
    PATH="$case_dir/fakebin:$PATH" \
    "$SPAWN" "$@" 2>&1
}

spawn_ship() {  # <case-dir> <id> [pane-path]
  local case_dir=$1 id=$2 pane=${3:-}
  [ -n "$pane" ] || pane=$(new_worktree "$case_dir" "$id")
  run_spawn "$case_dir" "$case_dir/home" "$pane" "$id" "$case_dir/project" --mode no-mistakes --yolo off
}

# Pick a locale whose collation sorts live1.meta before live-z.meta, as
# en_GB.UTF-8 does and C does not: the first installed en_*.UTF-8 locale, else
# en_GB.UTF-8 compiled into <case-dir> with localedef, else the ambient locale.
# Sets COLLATE_LOCPATH, COLLATE_LC_ALL and COLLATE_SOURCE.
collating_locale() {  # <case-dir>
  local case_dir=$1 probe=$1/collate-probe first
  COLLATE_LOCPATH=${LOCPATH:-}
  COLLATE_LC_ALL=$(locale -a 2>/dev/null | grep -E -m 1 '^en_[A-Z]+\.(UTF-8|utf8)$') || COLLATE_LC_ALL=
  COLLATE_SOURCE="installed locale $COLLATE_LC_ALL"
  if [ -z "$COLLATE_LC_ALL" ] && command -v localedef >/dev/null 2>&1 && [ -f /usr/share/i18n/locales/en_GB ] &&
    localedef -i en_GB -f UTF-8 "$case_dir/en_GB.UTF-8" >/dev/null 2>&1; then
    COLLATE_LOCPATH=$case_dir
    COLLATE_LC_ALL=en_GB.UTF-8
    COLLATE_SOURCE="en_GB.UTF-8 compiled by localedef in $case_dir"
  fi
  if [ -z "$COLLATE_LC_ALL" ]; then
    COLLATE_LC_ALL=${LC_ALL:-}
    COLLATE_SOURCE="the ambient locale (no en_*.UTF-8 locale installed or compilable)"
    return 0
  fi
  mkdir -p "$probe"
  : > "$probe/live-z.meta"
  : > "$probe/live1.meta"
  first=$(LOCPATH="$COLLATE_LOCPATH" LC_ALL="$COLLATE_LC_ALL" bash -c 'for f in "$1"/*.meta; do printf "%s\n" "${f##*/}"; break; done' _ "$probe" 2>&1)
  [ "$first" = live1.meta ] ||
    fail "$COLLATE_SOURCE does not collate live1.meta before live-z.meta (first: $first)"
}

# Everything a deferred spawn must not have created for <id>; <worktrees-before>
# is worktree_list taken before the spawn.
assert_nothing_created() {  # <case-dir> <home> <id> <calls-before> <worktrees-before>
  local case_dir=$1 home=$2 id=$3 before=$4 worktrees=$5 after
  assert_absent "$home/state/$id.meta" "a deferred spawn published a task record for $id"
  assert_absent "$home/data/$id/launch-brief.md" "a deferred spawn rendered a launch brief for $id"
  after=$(call_count "$case_dir")
  [ "$after" -eq "$before" ] ||
    fail "a deferred spawn touched the terminal or worktree pool for $id: $(tail -n +"$((before + 1))" "$case_dir/calls.log")"
  assert_equals "$worktrees" "$(worktree_list "$case_dir")" "a deferred spawn left a git worktree for $id"
  if [ "$HAVE_TASKS_AXI" = 1 ]; then
    [ "$(row_state "$home" "$id")" = queued ] ||
      fail "a deferred spawn moved $id's backlog item: $(row_state "$home" "$id")"
  fi
}

call_count() { wc -l < "$1/calls.log" | tr -d ' '; }

worktree_list() { git -C "$1/project" worktree list --porcelain; }

# --- cases ------------------------------------------------------------------

# The reported incident's shape before any declaration: the project is already
# busy, and nothing caps a further launch. Absent a declaration that stays true.
test_undeclared_capacity_keeps_dispatch_uncapped() {
  local case_dir home out rc=0
  case_dir=$(make_case undeclared task-c)
  home="$case_dir/home"
  write_live "$home" live-a "$case_dir/project"
  write_live "$home" live-b "$case_dir/project"
  out=$(spawn_ship "$case_dir" task-c) || rc=$?
  expect_code 0 "$rc" "an undeclared project refused a spawn: $out"
  assert_contains "$out" "spawned task-c" "an undeclared project did not launch the worker"
  assert_present "$home/state/task-c.meta" "an undeclared project's spawn published no record"
  pass "a project with no declared capacity keeps today's uncapped dispatch"
}

test_available_capacity_admits_the_worker() {
  local case_dir home out rc=0
  case_dir=$(make_case available task-c)
  home="$case_dir/home"
  declare_capacity "$home" "# heavy suite serves two workers" "project 2" "other-project 1"
  write_live "$home" live-a "$case_dir/project"
  out=$(spawn_ship "$case_dir" task-c) || rc=$?
  expect_code 0 "$rc" "a spawn with a free place was refused: $out"
  assert_contains "$out" "spawned task-c" "a spawn with a free place did not launch"
  assert_not_contains "$out" "deferred:" "a spawn with a free place reported a deferral"
  if [ "$HAVE_TASKS_AXI" = 1 ]; then
    [ "$(row_state "$home" task-c)" = in_flight ] || fail "an admitted spawn did not move its item In flight"
  fi
  pass "a spawn is admitted while its project still has a free place"
}

test_exhausted_capacity_defers_without_leaving_anything_behind() {
  local case_dir home out rc=0 before worktrees
  case_dir=$(make_case exhausted task-c)
  home="$case_dir/home"
  declare_capacity "$home" "project 2"
  write_live "$home" live-a "$case_dir/project"
  write_live "$home" live-b "$case_dir/project"
  before=$(call_count "$case_dir")
  worktrees=$(worktree_list "$case_dir")
  out=$(spawn_ship "$case_dir" task-c "$case_dir/unused") || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "a spawn beyond capacity was not deferred: $out"
  assert_contains "$out" "deferred: project project admits 2 worker(s) at once on this machine ($home/config/project-capacity) and 2 already hold a place (live-a, live-b)" \
    "the deferral did not name the capacity and its holders"
  assert_contains "$out" "task task-c was not launched and its backlog item stays queued" \
    "the deferral did not say the task stays queued"
  assert_nothing_created "$case_dir" "$home" task-c "$before" "$worktrees"
  pass "a spawn beyond capacity is deferred before any record, brief, endpoint, worktree, or backlog move exists"
}

# The capacity is the last field, so a project whose clone directory name holds
# spaces can be declared. An indented '#' line is still a comment.
test_spaced_project_name_is_declared() {
  local case_dir home spaced out rc=0
  case_dir=$(make_case spaced task-c)
  home="$case_dir/home"
  spaced="$case_dir/my  heavy project"
  git clone -q "$(git -C "$case_dir/project" remote get-url origin)" "$spaced"
  declare_capacity "$home" "   # my  heavy project 9" "my  heavy project 1" "project 5"
  write_live "$home" live-a "$spaced"
  out=$(run_spawn "$case_dir" "$home" "$case_dir/unused" task-c "$spaced" --mode no-mistakes --yolo off) || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "a project whose name holds spaces was not capped by its declaration: $out"
  assert_contains "$out" "deferred: project my  heavy project admits 1 worker(s) at once" \
    "the deferral did not use the spaced project's declared capacity"
  assert_absent "$home/state/task-c.meta" "the deferred spaced-name spawn published a record"
  pass "a project name with spaces is declared by taking the capacity from the last field"
}

# A clone directory may be named with a leading '#'. That name is declared when
# the '#' is written against the rest of the name and the line ends with the
# capacity. A '#' followed by whitespace stays a comment even when the line
# ends with a number, and a '#' note that is not a capacity stays a comment.
test_hash_prefixed_project_name_is_declared() {
  local case_dir home hashed spaced out rc=0 wt
  case_dir=$(make_case hash-name task-c task-d)
  home="$case_dir/home"
  hashed="$case_dir/#hash-project"
  spaced="$case_dir/# serves"
  git clone -q "$(git -C "$case_dir/project" remote get-url origin)" "$hashed"
  git clone -q "$(git -C "$case_dir/other-project" remote get-url origin)" "$spaced"
  declare_capacity "$home" "# serves 2" "#not-a-capacity" "#hash-project 1"
  write_live "$home" live-a "$hashed"
  out=$(run_spawn "$case_dir" "$home" "$case_dir/unused" task-c "$hashed" --mode no-mistakes --yolo off) || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "a project whose name begins with # was not capped by its declaration: $out"
  assert_contains "$out" "deferred: project #hash-project admits 1 worker(s) at once" \
    "the deferral did not use the hash-prefixed project's declared capacity"
  assert_absent "$home/state/task-c.meta" "the deferred hash-prefixed spawn published a record"

  write_live "$home" live-b "$spaced"
  write_live "$home" live-c "$spaced"
  git -C "$spaced" worktree add --quiet -b wt-d "$case_dir/wt-d"
  wt="$case_dir/wt-d"
  rc=0
  out=$(run_spawn "$case_dir" "$home" "$wt" task-d "$spaced" --mode no-mistakes --yolo off) || rc=$?
  expect_code 0 "$rc" "a '#' comment that ends with a number was read as a capacity: $out"
  assert_contains "$out" "spawned task-d" "a project whose declaration line is a comment did not stay uncapped"
  pass "a project name beginning with # is declared, and a # comment stays a comment"
}

# A home reached through a symlink is still one home: its workers hold one
# place each, not one per spelling of its state directory.
test_symlinked_home_counts_each_worker_once() {
  local case_dir home out rc=0
  case_dir=$(make_case symlinked-home task-c)
  home="$case_dir/home"
  ln -s "$home" "$case_dir/home-link"
  declare_capacity "$home" "project 2"
  write_live "$home" live-a "$case_dir/project"
  out=$(run_spawn "$case_dir" "$case_dir/home-link" "$(new_worktree "$case_dir" task-c)" \
    task-c "$case_dir/project" --mode no-mistakes --yolo off) || rc=$?
  expect_code 0 "$rc" "a spawn through a symlinked home counted its own worker twice: $out"
  assert_contains "$out" "spawned task-c" "a spawn through a symlinked home did not launch"
  pass "a home reached through a symlink counts each of its workers once"
}

# A fresh spawn that restarts an existing task id replaces that task's own
# record, so the record does not hold a place against it. Any other task on the
# project still sees that record as a holder.
test_ready_branch_frees_a_place() {
  local case_dir home out rc=0
  case_dir=$(make_case ready-branch task-c task-d)
  home="$case_dir/home"
  declare_capacity "$home" "project 2"
  write_live "$home" live-a "$case_dir/project"
  write_live "$home" live-b "$case_dir/project"
  out=$(spawn_ship "$case_dir" task-c "$case_dir/unused") || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "the full project admitted a worker: $out"
  # A ship parked as a pushed, verified branch with no PR (the CI slots gate) frees its place like a recorded PR.
  out=$(FM_HOME="$home" "$ROOT/bin/fm-ready-branch.sh" live-a fm/live-a 2>&1) || fail "fm-ready-branch.sh failed: $out"
  grep -qx 'ready_branch=fm/live-a' "$home/state/live-a.meta" || fail "fm-ready-branch.sh did not record ready_branch= in the task record"
  out=$(FM_HOME="$home" "$ROOT/bin/fm-ready-branch.sh" live-a fm/live-a 2>&1) || fail "recording the same ready branch twice failed: $out"
  [ "$(grep -c '^ready_branch=' "$home/state/live-a.meta")" -eq 1 ] || fail "a second record wrote a second ready_branch= line"
  FM_HOME="$home" "$ROOT/bin/fm-ready-branch.sh" nope fm/nope >/dev/null 2>&1 && fail "fm-ready-branch.sh recorded a task with no record"
  rc=0
  out=$(spawn_ship "$case_dir" task-c) || rc=$?
  expect_code 0 "$rc" "a recorded ready branch did not free a place: $out"
  rc=0
  out=$(spawn_ship "$case_dir" task-d "$case_dir/unused") || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "one freed place admitted two workers: $out"
  assert_contains "$out" "2 already hold a place (live-b, task-c)" "the new worker did not take the place the ready branch freed"
  pass "a ship parked as a ready branch with no PR frees its project-capacity place like a recorded ready PR"
}

test_restart_does_not_count_its_own_record() {
  local case_dir home out rc=0
  case_dir=$(make_case restart task-c task-d)
  home="$case_dir/home"
  declare_capacity "$home" "project 1"
  fm_write_meta "$home/state/task-c.meta" \
    "window=firstmate:fm-task-c" \
    "project=$case_dir/project" \
    "kind=ship"
  out=$(spawn_ship "$case_dir" task-c) || rc=$?
  assert_not_contains "$out" "deferred:" "a restart was deferred by its own record"
  [ "$rc" -ne "$DEFER_EXIT" ] || fail "a restart exited with the deferral code: $out"
  rc=0
  out=$(spawn_ship "$case_dir" task-d "$case_dir/unused") || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "another task ignored the restarted task's place: $out"
  assert_contains "$out" "1 already hold a place (task-c)" "another task did not count the restarted task"
  pass "a restart of a task id does not count that task's own record"
}

# A place frees when a worker records its ready PR and when a task is cleaned
# up; each release admits exactly one more worker.
test_release_frees_a_place() {
  local case_dir home out rc=0
  case_dir=$(make_case release task-c task-d)
  home="$case_dir/home"
  declare_capacity "$home" "project 2"
  write_live "$home" live-a "$case_dir/project"
  write_live "$home" live-b "$case_dir/project"
  out=$(spawn_ship "$case_dir" task-c "$case_dir/unused") || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "the full project admitted a worker: $out"

  # PR handoff: the line bin/fm-pr-check.sh records for a ready PR.
  printf 'pr=%s\n' "https://github.com/o/r/pull/7" >> "$home/state/live-a.meta"
  rc=0
  out=$(spawn_ship "$case_dir" task-c) || rc=$?
  expect_code 0 "$rc" "a recorded PR handoff did not free a place: $out"
  rc=0
  out=$(spawn_ship "$case_dir" task-d "$case_dir/unused") || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "one freed place admitted two workers: $out"
  assert_contains "$out" "2 already hold a place (live-b, task-c)" "the new worker did not take the freed place"

  # Cleanup: the real teardown removes the record, which frees its place.
  rc=0
  out=$(FM_ROOT_OVERRIDE='' FM_HOME="$home" FM_STATE_OVERRIDE='' FM_DATA_OVERRIDE='' FM_CONFIG_OVERRIDE='' \
    FM_FAKE_CALL_LOG="$case_dir/calls.log" PATH="$case_dir/fakebin:$PATH" \
    "$TEARDOWN" live-b 2>&1) || rc=$?
  expect_code 0 "$rc" "cleanup of a live worker failed: $out"
  assert_absent "$home/state/live-b.meta" "cleanup left the worker's record"
  rc=0
  out=$(spawn_ship "$case_dir" task-d) || rc=$?
  expect_code 0 "$rc" "cleanup did not free a place: $out"
  pass "a recorded PR handoff or a cleanup each frees exactly one place"
}

# Only workers on the same project identity hold places: a secondmate record, a
# record for another project, and a scout on another project are ignored, while
# a scout and a legacy record without kind= on this project count.
test_occupancy_counts_only_this_projects_workers() {
  local case_dir home out rc=0
  case_dir=$(make_case occupancy task-c)
  home="$case_dir/home"
  declare_capacity "$home" "project 3"
  write_live "$home" scout-a "$case_dir/project"
  sed -i.bak 's/^kind=ship$/kind=scout/' "$home/state/scout-a.meta" && rm -f "$home/state/scout-a.meta.bak"
  fm_write_meta "$home/state/legacy-b.meta" "window=firstmate:fm-legacy-b" "project=$case_dir/project"
  write_live "$home" other-c "$case_dir/other-project"
  fm_write_meta "$home/state/mate-d.meta" "window=remote:mate-d" "project=$case_dir/project" "kind=secondmate"
  out=$(spawn_ship "$case_dir" task-c) || rc=$?
  expect_code 0 "$rc" "records outside this project's workers took a place: $out"
  rc=0
  write_brief "$home" task-e
  add_item "$home" task-e
  out=$(spawn_ship "$case_dir" task-e "$case_dir/unused") || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "the third worker on the project was not counted: $out"
  assert_contains "$out" "3 already hold a place (legacy-b, scout-a, task-c)" \
    "occupancy counted the wrong records"
  pass "only this project's ship and scout records hold places"
}

# Capacity belongs to the machine: a local secondmate home's workers on a
# separate clone of the same origin count, the declaration comes from the root
# home even when the secondmate spawns, and a remote home's workers never count.
test_capacity_is_shared_by_every_local_home() {
  local case_dir root mate out rc=0 mate_project
  case_dir=$(make_case machine)
  root="$case_dir/home"
  mate="$case_dir/mate"
  make_home "$mate" task-m
  mate_project="$mate/projects/project"
  git clone -q "$(git -C "$case_dir/project" remote get-url origin)" "$mate_project"
  printf '%s\n' schema=fm-secondmate-parent.v1 route=local "parent_home=$root" > "$mate/.fm-secondmate-parent"
  printf -- '- mate - a local mate (home: %s; scope: project work; projects: project; added 2026-09-01)\n' "$mate" \
    > "$root/data/secondmates.md"
  printf -- '- far - a remote mate (host: far.example; root: /srv/fm; home: %s/remote-home; scope: other; projects: project; added 2026-09-01)\n' "$case_dir" \
    >> "$root/data/secondmates.md"
  mkdir -p "$case_dir/remote-home/state"
  fm_write_meta "$case_dir/remote-home/state/far-x.meta" "window=w" "project=$case_dir/project" "kind=ship"
  declare_capacity "$root" "project 1"
  write_live "$root" live-a "$case_dir/project"
  git -C "$mate_project" worktree add --quiet -b wt-m "$case_dir/wt-m"
  out=$(run_spawn "$case_dir" "$mate" "$case_dir/wt-m" task-m "$mate_project" --mode no-mistakes --yolo off) || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "a local secondmate launched past the machine's capacity: $out"
  assert_contains "$out" "admits 1 worker(s) at once on this machine ($root/config/project-capacity) and 1 already hold a place (live-a in $root)" \
    "the secondmate did not count the root home's worker against the root's declaration"
  assert_absent "$mate/state/task-m.meta" "the deferred secondmate spawn published a record"
  printf 'pr=%s\n' "https://github.com/o/r/pull/8" >> "$root/state/live-a.meta"
  rc=0
  out=$(run_spawn "$case_dir" "$mate" "$case_dir/wt-m" task-m "$mate_project" --mode no-mistakes --yolo off) || rc=$?
  expect_code 0 "$rc" "the remote home's worker, or a handed-off one, took the machine's place: $out"
  pass "every local home shares one declared capacity per project origin, and remote homes do not count"
}

# A local home's state directory or task record that cannot be read could hide a
# holder, so admission refuses instead of counting without it.
test_unreadable_holders_refuse_admission() {
  local case_dir root mate out rc=0
  if [ "$(id -u)" = 0 ]; then
    printf 'ok - skipped the unreadable-holder case (root reads files regardless of mode)\n'
    return 0
  fi
  case_dir=$(make_case unreadable-holders task-c)
  root="$case_dir/home"
  mate="$case_dir/mate"
  make_home "$mate"
  printf '%s\n' schema=fm-secondmate-parent.v1 route=local "parent_home=$root" > "$mate/.fm-secondmate-parent"
  printf -- '- mate - a local mate (home: %s; scope: project work; projects: project; added 2026-09-01)\n' "$mate" \
    > "$root/data/secondmates.md"
  declare_capacity "$root" "project 2"

  write_live "$root" live-a "$case_dir/project"
  chmod 000 "$root/state/live-a.meta"
  out=$(spawn_ship "$case_dir" task-c "$case_dir/unused") || rc=$?
  chmod 600 "$root/state/live-a.meta"
  expect_code 1 "$rc" "an unreadable task record did not refuse admission: $out"
  assert_contains "$out" "task record $root/state/live-a.meta cannot be read" \
    "the refusal did not name the unreadable task record"
  assert_absent "$root/state/task-c.meta" "a spawn published past an unreadable task record"

  chmod 000 "$mate/state"
  rc=0
  out=$(spawn_ship "$case_dir" task-c "$case_dir/unused") || rc=$?
  chmod 755 "$mate/state"
  expect_code 1 "$rc" "an unreadable local state directory did not refuse admission: $out"
  assert_contains "$out" "local Firstmate state directory $mate/state cannot be read" \
    "the refusal did not name the unreadable state directory"
  assert_absent "$root/state/task-c.meta" "a spawn published past an unreadable state directory"

  rc=0
  out=$(spawn_ship "$case_dir" task-c) || rc=$?
  expect_code 0 "$rc" "a readable machine did not admit the worker: $out"
  pass "an unreadable state directory or task record refuses admission rather than undercounting"
}

# Two spawns racing for the last place: the one holding the project lock
# publishes, the other cannot publish while it waits and is deferred afterwards.
test_concurrent_spawns_cannot_both_take_the_last_place() {
  local case_dir home out rc=0 hold i wt
  case_dir=$(make_case concurrent task-a task-b)
  home="$case_dir/home"
  declare_capacity "$home" "project 1"
  hold="$case_dir/hold"
  wt=$(new_worktree "$case_dir" task-a)
  FM_FAKE_HOLD="$hold" spawn_ship "$case_dir" task-a "$wt" > "$case_dir/a.out" 2>&1 &
  i=0
  while [ ! -f "$hold.reached" ]; do
    i=$((i + 1))
    [ "$i" -lt 400 ] || fail "the first spawn never reached its launch: $(cat "$case_dir/a.out")"
    sleep 0.05
  done
  out=$(spawn_ship "$case_dir" task-b "$case_dir/unused") || rc=$?
  [ "$rc" -ne 0 ] || fail "a concurrent spawn launched while the last place was being taken: $out"
  assert_absent "$home/state/task-b.meta" "a concurrent spawn published past the last place"
  : > "$hold.release"
  wait || true
  assert_contains "$(cat "$case_dir/a.out")" "spawned task-a" "the lock-holding spawn did not finish"
  rc=0
  out=$(spawn_ship "$case_dir" task-b "$case_dir/unused") || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "the retried spawn was not deferred once the place was taken: $out"
  assert_absent "$home/state/task-b.meta" "the retried spawn published past capacity"
  pass "concurrent spawns can never both take the last place"
}

# A spawn that fails after admission removes nothing it did not create and
# leaves no record, so it holds no place afterwards.
test_failed_spawn_after_admission_holds_no_place() {
  local case_dir home out rc=0
  case_dir=$(make_case failed task-a task-b)
  home="$case_dir/home"
  declare_capacity "$home" "project 1"
  printf '%s\n' '# Task' "## Captain's intent" '{TASK}' '' '## Firstmate spec' 'x' > "$home/data/task-a/brief.md"
  out=$(spawn_ship "$case_dir" task-a "$case_dir/unused") || rc=$?
  [ "$rc" -ne 0 ] && [ "$rc" -ne "$DEFER_EXIT" ] || fail "an invalid brief did not fail after admission (exit $rc): $out"
  assert_contains "$out" "still contains {TASK}" "the spawn did not fail where expected"
  assert_absent "$home/state/task-a.meta" "the failed spawn left a record"
  rc=0
  out=$(spawn_ship "$case_dir" task-b) || rc=$?
  expect_code 0 "$rc" "a failed spawn kept holding the only place: $out"
  pass "a spawn that fails after admission leaves no record and holds no place"
}

# A capacity deferral is an intended retry, often after the brief's 30-minute age limit: the deferral records the
# brief's hash, so the retry of that same unchanged brief spawns without --reuse-brief (FLEET-793). An edited
# brief, or one that was never deferred, still gets the age check.
test_deferred_brief_retries_past_the_age_limit() {
  local case_dir home out rc=0 old
  old=$(date -u -d '@'"$(($(date +%s) - 1860))" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -r "$(($(date +%s) - 1860))" +%Y-%m-%dT%H:%M:%SZ)
  case_dir=$(make_case deferred-age task-a task-b task-c)
  home="$case_dir/home"
  declare_capacity "$home" "project 1"
  write_live "$home" live-a "$case_dir/project"
  for id in task-a task-b task-c; do
    printf '\n# Setup\nDispatched: %s\n' "$old" >> "$home/data/$id/brief.md"
  done
  # Never deferred: a 31-minute-old brief is refused for its age (the capacity check passes first for task-c below).
  rm "$home/state/live-a.meta"
  out=$(FM_TEST_BRIEF_AGE='' spawn_ship "$case_dir" task-c "$case_dir/unused") || rc=$?
  assert_contains "$out" "brief for task-c was written 31 minutes ago" "a never-deferred stale brief was not refused"
  # Deferred at capacity, then the place frees and the unchanged brief retries.
  write_live "$home" live-a "$case_dir/project"
  rc=0
  out=$(FM_TEST_BRIEF_AGE='' spawn_ship "$case_dir" task-a "$case_dir/unused") || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "the spawn was not deferred: $out"
  assert_not_contains "$out" "was written" "the deferral ran the age check"
  rm "$home/state/live-a.meta"
  rc=0
  out=$(FM_TEST_BRIEF_AGE='' spawn_ship "$case_dir" task-a) || rc=$?
  assert_not_contains "$out" "was written" "the retry of a deferred, unchanged brief was refused for its age: $out"
  [ -f "$home/state/task-a.meta" ] || fail "the retried spawn wrote no task record: $out"
  # Deferred, then edited: the age check applies again.
  rm "$home/state/task-a.meta"
  write_live "$home" live-a "$case_dir/project"
  rc=0
  out=$(FM_TEST_BRIEF_AGE='' spawn_ship "$case_dir" task-b "$case_dir/unused") || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "the second spawn was not deferred: $out"
  printf 'edited\n' >> "$home/data/task-b/brief.md"
  rm "$home/state/live-a.meta"
  rc=0
  out=$(FM_TEST_BRIEF_AGE='' spawn_ship "$case_dir" task-b) || rc=$?
  assert_contains "$out" "brief for task-b was written 31 minutes ago" "an edited, once-deferred brief skipped the age check: $out"
  pass "a capacity-deferred brief retries past the age limit unchanged, and is checked once edited"
}

# A deferral's hash covers only the pending retry: once that retry launches, a later re-run of the same old brief
# (the FLEET-793 incident: fm-brief refused 'already exists' and the chain spawned anyway) is refused for its age.
test_launched_deferred_brief_is_checked_again() {
  local case_dir home out rc=0 old
  old=$(date -u -d '@'"$(($(date +%s) - 1860))" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -r "$(($(date +%s) - 1860))" +%Y-%m-%dT%H:%M:%SZ)
  case_dir=$(make_case deferred-relaunch task-a)
  home="$case_dir/home"
  declare_capacity "$home" "project 1"
  write_live "$home" live-a "$case_dir/project"
  printf '\n# Setup\nDispatched: %s\n' "$old" >> "$home/data/task-a/brief.md"
  out=$(FM_TEST_BRIEF_AGE='' spawn_ship "$case_dir" task-a "$case_dir/unused") || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "the spawn was not deferred: $out"
  rm "$home/state/live-a.meta"
  rc=0
  out=$(FM_TEST_BRIEF_AGE='' spawn_ship "$case_dir" task-a) || rc=$?
  [ -f "$home/state/task-a.meta" ] || fail "the retried spawn wrote no task record: $out"
  rm "$home/state/task-a.meta"
  rc=0
  out=$(FM_TEST_BRIEF_AGE='' spawn_ship "$case_dir" task-a "$case_dir/unused") || rc=$?
  assert_contains "$out" "brief for task-a was written 31 minutes ago" "a re-run of a launched, once-deferred brief skipped the age check: $out"
  [ ! -f "$home/state/task-a.meta" ] || fail "the refused re-run wrote a task record: $out"
  pass "a deferred brief that has launched is checked for its age again"
}

# The landing-lag deferral (not a capacity one) records the brief too.
test_landing_lag_deferred_brief_retries_past_the_age_limit() {
  local case_dir home out rc=0 old
  old=$(date -u -d '@'"$(($(date +%s) - 1860))" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -r "$(($(date +%s) - 1860))" +%Y-%m-%dT%H:%M:%SZ)
  case_dir=$(make_case lag-age task-c)
  home="$case_dir/home"
  register_landing_lag "$home" 24
  printf '\n# Setup\nDispatched: %s\n' "$old" >> "$home/data/task-c/brief.md"
  write_ready "$home" ready-a "$case_dir/project" 1 30
  out=$(FM_TEST_BRIEF_AGE='' spawn_ship "$case_dir" task-c "$case_dir/unused") || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "the lagging spawn was not deferred: $out"
  rm "$home/state/ready-a.meta"
  rc=0
  out=$(FM_TEST_BRIEF_AGE='' spawn_ship "$case_dir" task-c) || rc=$?
  assert_not_contains "$out" "was written" "the retry after a landing-lag deferral was refused for its age: $out"
  [ -f "$home/state/task-c.meta" ] || fail "the retried spawn wrote no task record: $out"
  pass "a landing-lag-deferred brief retries past the age limit"
}

test_unreadable_declaration_refuses_every_spawn() {
  local case_dir home out rc label body before worktrees
  case_dir=$(make_case unreadable task-c)
  home="$case_dir/home"
  while IFS='|' read -r label body; do
    [ -n "$label" ] || continue
    printf '%b' "$body" > "$home/config/project-capacity"
    before=$(call_count "$case_dir")
    worktrees=$(worktree_list "$case_dir")
    rc=0
    out=$(spawn_ship "$case_dir" task-c "$case_dir/unused") || rc=$?
    expect_code 1 "$rc" "$label: an unreadable declaration did not refuse: $out"
    assert_contains "$out" "the project capacity declaration is unreadable" "$label: the refusal did not name the declaration"
    assert_nothing_created "$case_dir" "$home" task-c "$before" "$worktrees"
  done <<'ROWS'
missing capacity|project\n
zero capacity|project 0\n
non-numeric capacity|other-project two\n
trailing text|project 2 # suite\n
named twice|project 2\nproject 3\n
ROWS
  rm -f "$home/config/project-capacity"
  mkdir "$home/config/project-capacity"
  rc=0
  out=$(spawn_ship "$case_dir" task-c "$case_dir/unused") || rc=$?
  expect_code 1 "$rc" "a declaration that is not a file did not refuse: $out"
  pass "an unreadable declaration refuses every fresh spawn rather than guessing the limit"
}

test_batch_reports_a_deferred_pair() {
  local case_dir home out rc=0
  case_dir=$(make_case batch task-c)
  home="$case_dir/home"
  declare_capacity "$home" "project 1"
  write_live "$home" live-a "$case_dir/project"
  out=$(run_spawn "$case_dir" "$home" "$case_dir/unused" "task-c=$case_dir/project" --mode no-mistakes --yolo off) || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "a batch whose only pair was deferred did not exit with the deferral status: $out"
  assert_contains "$out" "batch: DEFERRED task-c ($case_dir/project) - its project or this machine's lanes are at capacity, its project's landing lags or its project is at its branch cap, so it stays queued" \
    "the batch did not report the deferral"
  assert_not_contains "$out" "batch: FAILED" "the batch reported a deferral as a failure"
  pass "a batch reports a capacity deferral as deferred, not failed"
}

# Orca owns its own worktrees and never takes the Treehouse allocation lock, so
# a declared capacity is what makes an Orca spawn take the shared project lock,
# even from an uncapped clone of a capped origin whose worker would still hold a
# place: it refuses while another holder has it, and defers at capacity before
# asking Orca for anything but its runtime status.
test_orca_spawn_is_admitted_under_the_shared_project_lock() {
  local case_dir home out out2 rc=0 rc2 holder i
  command -v node >/dev/null 2>&1 || {
    printf 'ok - skipped the Orca capacity case (node, which the Orca status check needs, is not installed)\n'
    return 0
  }
  case_dir=$(make_case orca task-o)
  home="$case_dir/home"
  cat > "$case_dir/fakebin/orca" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = status ]; then
  printf '{"ok":true,"result":{"runtime":{"reachable":true,"state":"ready"}}}\n'
  exit 0
fi
printf 'orca %s\n' "$*" >> "$FM_FAKE_CALL_LOG"
exit 1
SH
  chmod +x "$case_dir/fakebin/orca"
  git clone -q "$(git -C "$case_dir/project" remote get-url origin)" "$case_dir/project-2"
  declare_capacity "$home" "project 1"

  # shellcheck disable=SC2016 # expanded by the holder's own shell
  FM_HOME="$home" FM_STATE_OVERRIDE='' bash -c '
    . "$1/bin/fm-wake-lib.sh"
    lock=$(fm_treehouse_project_lock_path "$2") || exit 1
    fm_lock_try_acquire "$lock" || exit 1
    : > "$3.held"
    while [ ! -f "$3.release" ]; do sleep 0.05; done
    fm_lock_release "$lock"
  ' _ "$ROOT" "$case_dir/project" "$case_dir/holder" &
  holder=$!
  i=0
  while [ ! -f "$case_dir/holder.held" ]; do
    i=$((i + 1))
    [ "$i" -lt 200 ] || fail "the lock holder never took the project lock"
    sleep 0.05
  done
  out=$(run_spawn "$case_dir" "$home" "$case_dir/unused" task-o "$case_dir/project" \
    --backend orca --mode no-mistakes --yolo off) || rc=$?
  rc2=0
  out2=$(run_spawn "$case_dir" "$home" "$case_dir/unused" task-o "$case_dir/project-2" \
    --backend orca --mode no-mistakes --yolo off) || rc2=$?
  : > "$case_dir/holder.release"
  wait "$holder" || true
  expect_code 1 "$rc" "an Orca spawn ignored a held project lock: $out"
  assert_contains "$out" "another spawn or cleanup holds the shared project lock for $case_dir/project; refusing to race its capacity admission" \
    "the Orca spawn did not refuse on the shared project lock"
  expect_code 1 "$rc2" "an Orca spawn from an uncapped same-origin clone ignored the held project lock: $out2"
  assert_contains "$out2" "another spawn or cleanup holds the shared project lock for $case_dir/project-2" \
    "the uncapped same-origin clone's Orca spawn did not refuse on the shared project lock"
  assert_absent "$home/state/task-o.meta" "the uncapped clone's Orca spawn published a record while the lock was held"
  assert_no_grep "orca " "$case_dir/calls.log" "the Orca spawn asked Orca for more than its runtime status"

  write_live "$home" live-a "$case_dir/project"
  rc=0
  out=$(run_spawn "$case_dir" "$home" "$case_dir/unused" task-o "$case_dir/project" \
    --backend orca --mode no-mistakes --yolo off) || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "an Orca spawn beyond capacity was not deferred: $out"
  assert_absent "$home/state/task-o.meta" "the deferred Orca spawn published a record"
  assert_no_grep "orca " "$case_dir/calls.log" "the deferred Orca spawn created an Orca worktree"
  pass "an Orca spawn takes the shared project lock whenever a same-origin clone is capped and defers before creating anything"
}

# --- landing lag -------------------------------------------------------------

register_landing_lag() {  # <home> <hours>
  printf -- '- project [no-mistakes landing-lag=%s] - the heavy project (added 2026-01-01)\n' "$2" \
    > "$1/data/projects.md"
}

# A worker whose PR is ready: the pr_at= and pr= lines bin/fm-pr-check.sh
# records, with pr_at= <hours-ago> hours (and one minute) before now, or no
# pr_at= at all for a record made before ready times were recorded. The task's
# recorded yolo is on unless <yolo> says otherwise; its later line wins.
write_ready() {  # <home> <id> <project-dir> <pr-number> <hours-ago|untimed> [yolo]
  local at=()
  [ "$5" = untimed ] || at=("pr_at=$(($(date +%s) - $5 * 3600 - 60))")
  write_live "$1" "$2" "$3" "yolo=${6:-on}" "${at[@]+"${at[@]}"}" "pr=https://github.com/o/r/pull/$4"
}

test_unregistered_landing_lag_keeps_dispatch_unchanged() {
  local case_dir home out rc=0
  case_dir=$(make_case lag-unregistered task-c)
  home="$case_dir/home"
  printf -- '- project [no-mistakes] - the heavy project (added 2026-01-01)\n' > "$home/data/projects.md"
  write_ready "$home" ready-a "$case_dir/project" 1 500
  out=$(spawn_ship "$case_dir" task-c) || rc=$?
  expect_code 0 "$rc" "a project with no landing-lag token deferred a spawn: $out"
  assert_contains "$out" "spawned task-c" "a project with no landing-lag token did not launch the worker"
  assert_not_contains "$out" "landing lag" "a project with no landing-lag token printed a landing-lag line"
  pass "a project with no landing-lag token keeps today's dispatch even with a long-waiting ready PR"
}

test_lagging_landing_defers_without_leaving_anything_behind() {
  local case_dir home out rc=0 before worktrees
  case_dir=$(make_case lag-exceeded task-c)
  home="$case_dir/home"
  register_landing_lag "$home" 24
  write_ready "$home" ready-a "$case_dir/project" 1 30
  write_ready "$home" ready-b "$case_dir/project" 2 5
  before=$(call_count "$case_dir")
  worktrees=$(worktree_list "$case_dir")
  out=$(spawn_ship "$case_dir" task-c "$case_dir/unused") || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "a spawn while landing lags was not deferred: $out"
  assert_contains "$out" "deferred: project project lets a ready PR wait 24 hour(s) to land (landing-lag=24 in $home/data/projects.md), and https://github.com/o/r/pull/1 (task ready-a) has waited 30 hour(s); task task-c was not launched and its backlog item stays queued - dispatch it again once that PR lands or its task is cleaned up, or pass --landing-exempt for a fix or landing work" \
    "the deferral did not name the limit, the oldest ready PR, and its age"
  assert_nothing_created "$case_dir" "$home" task-c "$before" "$worktrees"
  pass "a ship spawn while the oldest ready PR exceeds the landing lag is deferred before anything exists"
}

# Only ready PRs on this project count, and a worker with no ready PR is not
# waiting to land.
test_landing_within_its_lag_admits_the_worker() {
  local case_dir home out rc=0
  case_dir=$(make_case lag-within task-c)
  home="$case_dir/home"
  register_landing_lag "$home" 24
  write_ready "$home" ready-a "$case_dir/project" 1 20
  write_ready "$home" other-b "$case_dir/other-project" 2 500
  write_live "$home" live-c "$case_dir/project"
  out=$(spawn_ship "$case_dir" task-c) || rc=$?
  expect_code 0 "$rc" "a spawn within the landing lag was refused: $out"
  assert_contains "$out" "spawned task-c" "a spawn within the landing lag did not launch"
  assert_not_contains "$out" "landing lag" "a spawn within the landing lag printed a landing-lag line"
  pass "a spawn is admitted while this project's oldest ready PR is within its landing lag"
}

# A ready PR recorded before ready times existed has no age: the spawn goes
# ahead with one warning, unless a PR whose age is known already exceeds the
# lag, because the oldest PR is at least that old.
test_unknown_ready_age_warns_once_and_admits() {
  local case_dir home out rc=0
  case_dir=$(make_case lag-unknown task-c task-d)
  home="$case_dir/home"
  register_landing_lag "$home" 24
  write_ready "$home" legacy-a "$case_dir/project" 1 untimed
  write_ready "$home" legacy-b "$case_dir/project" 2 untimed
  out=$(spawn_ship "$case_dir" task-c) || rc=$?
  expect_code 0 "$rc" "an unknown landing lag refused the spawn: $out"
  assert_contains "$out" "spawned task-c" "an unknown landing lag did not launch the worker"
  assert_contains "$out" "warning: landing lag for project project is unknown: 2 ready PR(s) have an unknown wait (legacy-a, legacy-b); launching task task-c anyway" \
    "an unknown landing lag did not warn"
  [ "$(printf '%s\n' "$out" | grep -c 'landing lag')" -eq 1 ] || fail "an unknown landing lag printed more than one line: $out"

  write_ready "$home" ready-e "$case_dir/project" 3 30
  rc=0
  out=$(spawn_ship "$case_dir" task-d "$case_dir/unused") || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "a known lagging PR beside unknown ones did not defer: $out"
  assert_contains "$out" "https://github.com/o/r/pull/3 (task ready-e) has waited 30 hour(s)" \
    "the deferral did not name the PR whose age is known"
  pass "an unknown ready age warns once and admits, unless a known age already exceeds the lag"
}

# Fixes and landing work are exempt only when marked at spawn, and a scout or a
# relaunch is never held for lag.
test_landing_exempt_spawn_is_admitted() {
  local case_dir home out rc=0
  case_dir=$(make_case lag-exempt task-c task-s)
  home="$case_dir/home"
  register_landing_lag "$home" 24
  write_ready "$home" ready-a "$case_dir/project" 1 30
  out=$(run_spawn "$case_dir" "$home" "$(new_worktree "$case_dir" task-c)" task-c "$case_dir/project" \
    --mode no-mistakes --yolo off --landing-exempt) || rc=$?
  expect_code 0 "$rc" "a spawn marked --landing-exempt was held for lag: $out"
  assert_contains "$out" "spawned task-c" "a spawn marked --landing-exempt did not launch"
  rc=0
  out=$(run_spawn "$case_dir" "$home" "$(new_worktree "$case_dir" task-s)" task-s "$case_dir/project" --scout) || rc=$?
  expect_code 0 "$rc" "a scout was held for lag: $out"
  rc=0
  out=$(run_spawn "$case_dir" "$home" "$case_dir/unused" task-s "$case_dir/project" --scout --landing-exempt) || rc=$?
  expect_code 1 "$rc" "--landing-exempt on a scout was not refused: $out"
  assert_contains "$out" "--landing-exempt applies only to ship spawns" "the scout refusal did not explain itself"
  pass "only an explicitly exempt ship skips the landing lag, and scouts are never held for it"
}

# The oldest ready PR may belong to another local home on this machine.
test_landing_lag_reads_every_local_home() {
  local case_dir root mate out rc=0 mate_project
  case_dir=$(make_case lag-machine)
  root="$case_dir/home"
  mate="$case_dir/mate"
  make_home "$mate" task-m
  mate_project="$mate/projects/project"
  git clone -q "$(git -C "$case_dir/project" remote get-url origin)" "$mate_project"
  printf '%s\n' schema=fm-secondmate-parent.v1 route=local "parent_home=$root" > "$mate/.fm-secondmate-parent"
  printf -- '- mate - a local mate (home: %s; scope: project work; projects: project; added 2026-09-01)\n' "$mate" \
    > "$root/data/secondmates.md"
  register_landing_lag "$mate" 24
  write_ready "$root" ready-a "$case_dir/project" 1 30
  git -C "$mate_project" worktree add --quiet -b wt-m "$case_dir/wt-m"
  out=$(run_spawn "$case_dir" "$mate" "$case_dir/wt-m" task-m "$mate_project" --mode no-mistakes --yolo off) || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "another local home's lagging PR did not defer the spawn: $out"
  assert_contains "$out" "https://github.com/o/r/pull/1 (task ready-a in $root) has waited 30 hour(s)" \
    "the deferral did not name the other home's ready PR"
  pass "landing lag reads ready PRs from every local home on this machine"
}

# A registered limit that is not whole hours is the captain's limit unknown, so
# the spawn refuses rather than launching as if no limit were registered.
test_malformed_landing_lag_refuses_the_spawn() {
  local case_dir home out rc=0
  case_dir=$(make_case lag-malformed task-c)
  home="$case_dir/home"
  register_landing_lag "$home" 2d
  out=$(spawn_ship "$case_dir" task-c "$case_dir/unused") || rc=$?
  expect_code 1 "$rc" "a malformed landing lag did not refuse the spawn: $out"
  assert_contains "$out" "error: spawn refused: the landing-lag limit registered for project in $home/data/projects.md is unreadable" \
    "the refusal did not name the unreadable limit"
  assert_absent "$home/state/task-c.meta" "a malformed landing lag still published a record"
  pass "a malformed landing-lag limit refuses the spawn"
}

# The Admission rule counts only a ready PR that can land. A PR whose task is
# yolo=off waits for the captain's merge word by definition, as a payments PR
# does, so it never holds a spawn however long it has waited.
test_yolo_off_ready_pr_does_not_hold_a_spawn() {
  local case_dir home out rc=0
  case_dir=$(make_case lag-yolo-off task-c)
  home="$case_dir/home"
  register_landing_lag "$home" 48
  write_ready "$home" payments-a "$case_dir/project" 1 49 off
  out=$(spawn_ship "$case_dir" task-c) || rc=$?
  expect_code 0 "$rc" "a 49-hour yolo-off payments PR deferred a spawn under landing-lag=48: $out"
  assert_contains "$out" "spawned task-c" "a yolo-off ready PR kept the worker from launching"
  assert_not_contains "$out" "landing lag" "a yolo-off ready PR printed a landing-lag line"
  pass "a ready PR waiting for the captain's merge word (yolo off) does not count toward landing lag"
}

# A ready PR whose task is held for the captain in its backlog does not count,
# and it counts again once the hold is lifted.
test_captain_held_ready_pr_does_not_hold_a_spawn() {
  local case_dir home out rc=0
  if [ "$HAVE_TASKS_AXI" = 0 ]; then
    pass "a captain-held ready PR does not count toward landing lag (skipped: tasks-axi is not installed)"
    return 0
  fi
  case_dir=$(make_case lag-captain-hold task-c task-d)
  home="$case_dir/home"
  register_landing_lag "$home" 24
  write_ready "$home" ready-a "$case_dir/project" 1 30
  FM_ROOT_OVERRIDE='' FM_HOME="$home" FM_STATE_OVERRIDE='' FM_DATA_OVERRIDE='' \
    "$ROOT/bin/fm-captain-hold.sh" hold ready-a --reason "payments PR waits for the merge word" >/dev/null 2>&1 ||
    fail "the captain hold on ready-a could not be recorded"
  out=$(spawn_ship "$case_dir" task-c) || rc=$?
  expect_code 0 "$rc" "a captain-held ready PR deferred a spawn: $out"
  assert_contains "$out" "spawned task-c" "a captain-held ready PR kept the worker from launching"
  assert_not_contains "$out" "landing lag" "a captain-held ready PR printed a landing-lag line"
  tasks-axi unhold ready-a --file "$home/data/backlog.md" >/dev/null
  rc=0
  out=$(spawn_ship "$case_dir" task-d "$case_dir/unused") || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "a ready PR whose captain hold was lifted did not defer: $out"
  pass "a ready PR held for the captain does not count toward landing lag until the hold is lifted"
}

# A ready PR with an unresolved blocked-by dependency does not count; once its
# blocker is done it counts again.
test_blocked_ready_pr_does_not_hold_a_spawn() {
  local case_dir home out rc=0
  if [ "$HAVE_TASKS_AXI" = 0 ]; then
    pass "a blocked ready PR does not count toward landing lag (skipped: tasks-axi is not installed)"
    return 0
  fi
  case_dir=$(make_case lag-blocked task-c task-d dep-x)
  home="$case_dir/home"
  register_landing_lag "$home" 24
  write_ready "$home" ready-a "$case_dir/project" 1 30
  tasks-axi block ready-a --by dep-x --file "$home/data/backlog.md" >/dev/null
  out=$(spawn_ship "$case_dir" task-c) || rc=$?
  expect_code 0 "$rc" "a ready PR blocked by an open dependency deferred a spawn: $out"
  assert_contains "$out" "spawned task-c" "a blocked ready PR kept the worker from launching"
  assert_not_contains "$out" "landing lag" "a blocked ready PR printed a landing-lag line"
  tasks-axi "done" dep-x --file "$home/data/backlog.md" >/dev/null
  rc=0
  out=$(spawn_ship "$case_dir" task-d "$case_dir/unused") || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "a ready PR whose dependency resolved did not defer: $out"
  pass "a ready PR with an unresolved blocked-by dependency does not count toward landing lag"
}

# A home whose backlog cannot be read leaves its ready PR's wait unknown: the
# spawn warns and launches, but a PR in another home whose age is known to
# exceed the lag still defers it, whichever record is walked first.
test_unreadable_backlog_does_not_hide_a_known_lag() {
  local case_dir root mate out rc=0 mate_project
  if [ "$HAVE_TASKS_AXI" = 0 ]; then
    pass "an unreadable backlog does not hide a known landing lag (skipped: tasks-axi is not installed)"
    return 0
  fi
  case_dir=$(make_case lag-unreadable-backlog)
  root="$case_dir/home"
  mate="$case_dir/mate"
  make_home "$mate" task-m task-n
  mate_project="$mate/projects/project"
  git clone -q "$(git -C "$case_dir/project" remote get-url origin)" "$mate_project"
  printf '%s\n' schema=fm-secondmate-parent.v1 route=local "parent_home=$root" > "$mate/.fm-secondmate-parent"
  printf -- '- mate - a local mate (home: %s; scope: project work; projects: project; added 2026-09-01)\n' "$mate" \
    > "$root/data/secondmates.md"
  register_landing_lag "$mate" 24
  write_ready "$root" ready-b "$case_dir/project" 2 5
  rm "$root/data/backlog.md"
  mkdir "$root/data/backlog.md"
  git -C "$mate_project" worktree add --quiet -b wt-m "$case_dir/wt-m"
  out=$(run_spawn "$case_dir" "$mate" "$case_dir/wt-m" task-m "$mate_project" --mode no-mistakes --yolo off) || rc=$?
  expect_code 0 "$rc" "an unreadable backlog alone refused the spawn: $out"
  assert_contains "$out" "warning: landing lag for project project is unknown: 1 ready PR(s) have an unknown wait (ready-b in $root (backlog unreadable)); launching task task-m anyway" \
    "an unreadable backlog did not warn that the wait is unknown"
  write_ready "$mate" ready-a "$mate_project" 1 30
  rc=0
  out=$(run_spawn "$case_dir" "$mate" "$case_dir/unused" task-n "$mate_project" --mode no-mistakes --yolo off) || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "an unreadable backlog hid a ready PR known to exceed the lag: $out"
  assert_contains "$out" "https://github.com/o/r/pull/1 (task ready-a) has waited 30 hour(s)" \
    "the deferral did not name the PR whose age is known"
  pass "an unreadable backlog leaves a PR's wait unknown without hiding a known landing lag"
}

# Another home's backlog that times out on a read leaves its ready PR's wait
# unknown, and the bounded-read latch that timeout sets must not refuse the
# spawning home's own healthy backlog reads afterwards.
test_timed_out_backlog_read_lets_the_spawn_launch() {
  local case_dir root mate out rc=0 mate_project real_axi
  if [ "$HAVE_TASKS_AXI" = 0 ]; then
    pass "a timed-out backlog read in another home lets the spawn launch (skipped: tasks-axi is not installed)"
    return 0
  fi
  case_dir=$(make_case lag-slow-backlog task-c)
  root="$case_dir/home"
  mate="$case_dir/mate"
  make_home "$mate"
  mate_project="$mate/projects/project"
  git clone -q "$(git -C "$case_dir/project" remote get-url origin)" "$mate_project"
  printf '%s\n' schema=fm-secondmate-parent.v1 route=local "parent_home=$root" > "$mate/.fm-secondmate-parent"
  printf -- '- mate - a local mate (home: %s; scope: project work; projects: project; added 2026-09-01)\n' "$mate" \
    > "$root/data/secondmates.md"
  register_landing_lag "$root" 24
  write_ready "$mate" ready-b "$mate_project" 2 5
  real_axi=$(command -v tasks-axi)
  cat > "$case_dir/fakebin/tasks-axi" <<SH
#!/usr/bin/env bash
if [ "\${1:-}" = show ] && [ "\$(pwd -P)" = "\$(cd "$mate" && pwd -P)" ]; then
  sleep 30
fi
exec "$real_axi" "\$@"
SH
  chmod +x "$case_dir/fakebin/tasks-axi"
  out=$(FM_BACKLOG_ROW_TIMEOUT_SECS=3 spawn_ship "$case_dir" task-c) || rc=$?
  expect_code 0 "$rc" "another home's timed-out backlog read refused the spawn: $out"
  assert_contains "$out" "spawned task-c" "another home's timed-out backlog read kept the worker from launching"
  assert_contains "$out" "warning: landing lag for project project is unknown: 1 ready PR(s) have an unknown wait (ready-b in $mate (backlog unreadable)); launching task task-c anyway" \
    "a timed-out backlog read did not warn that the wait is unknown"
  pass "a timed-out backlog read in another home leaves the wait unknown and lets the spawn launch"
}

test_batch_reports_a_landing_lag_deferral() {
  local case_dir home out rc=0
  case_dir=$(make_case lag-batch task-c)
  home="$case_dir/home"
  register_landing_lag "$home" 24
  write_ready "$home" ready-a "$case_dir/project" 1 30
  out=$(run_spawn "$case_dir" "$home" "$case_dir/unused" "task-c=$case_dir/project" --mode no-mistakes --yolo off) || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "a batch whose only pair lagged did not exit with the deferral status: $out"
  assert_contains "$out" "batch: DEFERRED task-c ($case_dir/project) - its project or this machine's lanes are at capacity, its project's landing lags or its project is at its branch cap, so it stays queued" \
    "the batch did not report the landing-lag deferral"
  pass "a batch reports a landing-lag deferral as deferred, not failed"
}

# --- office authority ----------------------------------------------------------
# An office home (bin/fm-office-authority-lib.sh) spawns only inside its
# published authority record, and defers past its wip= exactly like a capacity
# deferral. Each case's home is the office "navigator", which dispatches to
# the fixture project and hands its merges to slarti.
make_office() {  # <home> [record-line...] (each replaces the default line with its key)
  local home=$1 kv key old
  shift
  local -a rec=(id=navigator dispatch=project merge=none merge-via=project=slarti auto-merge-classes=none wip=2 admission-sha256=)
  for kv in "$@"; do
    key=${kv%%=*}
    local -a kept=()
    for old in "${rec[@]}"; do [ "${old%%=*}" = "$key" ] || kept+=("$old"); done
    rec=("${kept[@]}" "$kv")
  done
  fm_write_office_home "$home" navigator "${rec[@]}"
}

office_refused() {  # <case-dir> <id> <rc> <out> <fragment> <label>
  local case_dir=$1 home=$1/home
  [ "$3" -ne 0 ] && [ "$3" -ne "$DEFER_EXIT" ] || fail "$6: expected a refusal, got exit $3: $4"
  assert_contains "$4" "$5" "$6: the refusal did not give the office reason"
  assert_absent "$home/state/$2.meta" "$6: a refused office spawn published a task record"
}

test_office_spawns_inside_its_record() {
  local case_dir home out rc=0
  case_dir=$(make_case office-admits task-c)
  home="$case_dir/home"
  make_office "$home"
  out=$(run_spawn "$case_dir" "$home" "$(new_worktree "$case_dir" task-c)" task-c "$case_dir/project" --mode no-mistakes --yolo on) || rc=$?
  expect_code 0 "$rc" "an office spawn inside its record was refused: $out"
  assert_contains "$out" "spawned task-c" "an office spawn inside its record did not launch"
  grep -qx 'office=navigator' "$home/state/task-c.meta" || fail "an office spawn did not record office=navigator"
  pass "an office spawns inside its authority record and records office=<id>"
}

test_non_office_spawn_records_no_office() {
  local case_dir home out rc=0
  case_dir=$(make_case office-stray-mate task-c)
  home="$case_dir/home"
  printf 'navigator\n' > "$home/.fm-secondmate-home"
  printf '%s\n' fm-office-authority-v1 id=navigator dispatch=none > "$home/config/office-authority"
  out=$(spawn_ship "$case_dir" task-c) || rc=$?
  expect_code 0 "$rc" "a plain second mate with a stray authority record refused a spawn: $out"
  assert_contains "$out" "spawned task-c" "a plain second mate with a stray record did not launch"
  ! grep -q '^office=' "$home/state/task-c.meta" || fail "a plain second mate's task record gained office="
  pass "a home that is not an office spawns as before, even with a stray authority record"
}

test_office_refuses_spawns_outside_its_record() {
  local case_dir home out rc
  case_dir=$(make_case office-unpublished task-c)
  make_office "$case_dir/home"
  rm -f "$case_dir/home/config/office-authority" "$case_dir/home/config/.fm-inherit-office-authority.generation"
  rc=0; out=$(spawn_ship "$case_dir" task-c "$case_dir/unused") || rc=$?
  office_refused "$case_dir" task-c "$rc" "$out" "no published authority record" "unpublished record"
  assert_contains "$out" "bin/fm-office.sh ensure" "unpublished record: the refusal did not name the repair"

  case_dir=$(make_case office-inconsistent task-c)
  make_office "$case_dir/home"
  printf '# Charter\n' > "$case_dir/home/data/charter.md"
  rc=0; out=$(spawn_ship "$case_dir" task-c "$case_dir/unused") || rc=$?
  office_refused "$case_dir" task-c "$rc" "$out" 'lacks the "# Office authority" heading' "marker without heading"

  case_dir=$(make_case office-dispatch task-c)
  make_office "$case_dir/home"
  rc=0; out=$(run_spawn "$case_dir" "$case_dir/home" "$case_dir/unused" task-c "$case_dir/other-project" --mode no-mistakes --yolo off) || rc=$?
  office_refused "$case_dir" task-c "$rc" "$out" "dispatches only to project" "project not in dispatch"
  rc=0; out=$(run_spawn "$case_dir" "$case_dir/home" "$case_dir/unused" task-c "$case_dir/other-project" --scout) || rc=$?
  office_refused "$case_dir" task-c "$rc" "$out" "dispatches only to project" "scout project not in dispatch"

  case_dir=$(make_case office-yolo task-c)
  make_office "$case_dir/home" dispatch=project,other-project
  rc=0; out=$(run_spawn "$case_dir" "$case_dir/home" "$case_dir/unused" task-c "$case_dir/other-project" --mode no-mistakes --yolo on) || rc=$?
  office_refused "$case_dir" task-c "$rc" "$out" "is in neither its merge= nor its merge-via=" "yolo on outside merge"

  case_dir=$(make_case office-consent task-c)
  make_office "$case_dir/home"
  rc=0; out=$(run_spawn "$case_dir" "$case_dir/home" "$case_dir/unused" task-c "$case_dir/project" --mode no-mistakes --yolo on --upstream-consent github.com/example/repo) || rc=$?
  office_refused "$case_dir" task-c "$rc" "$out" "cannot grant itself --upstream-consent" "upstream consent"

  case_dir=$(make_case office-secondmate)
  make_office "$case_dir/home"
  mkdir -p "$case_dir/mate"
  rc=0; out=$(run_spawn "$case_dir" "$case_dir/home" "$case_dir/unused" mate-y "$case_dir/mate" --secondmate) || rc=$?
  office_refused "$case_dir" mate-y "$rc" "$out" "never creates or relaunches a second mate" "secondmate spawn"
  pass "an office refuses every spawn its authority record does not cover"
}

test_office_wip_defers_without_leaving_anything_behind() {
  local case_dir home out rc=0 before worktrees
  case_dir=$(make_case office-wip task-c)
  home="$case_dir/home"
  make_office "$home" wip=1
  write_live "$home" live-a "$case_dir/other-project"
  before=$(call_count "$case_dir")
  worktrees=$(worktree_list "$case_dir")
  out=$(spawn_ship "$case_dir" task-c "$case_dir/unused") || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "an office spawn past its wip was not deferred: $out"
  assert_contains "$out" "deferred: office navigator runs at most 1 task(s) at once (its authority record's wip=) and 1 are live (live-a)" \
    "the office deferral did not name its wip and live tasks"
  assert_nothing_created "$case_dir" "$home" task-c "$before" "$worktrees"
  pass "an office spawn past its wip is deferred before anything exists"
}

# A ready PR handed to its merger, whose worker reported done: a landing task
# (bin/fm-office-authority-lib.sh), which holds no place under the office's wip=.
write_landing() {  # <home> <id> <project-dir> <pr-number> <hours-ago>
  write_ready "$1" "$2" "$3" "$4" "$5"
  printf 'done [at=%s]: PR https://github.com/o/r/pull/%s checks green\n' "$(($(date +%s) - 60))" "$4" > "$1/state/$2.status"
  printf 'https://github.com/o/r/pull/%s abc123\n' "$4" > "$1/state/$2.merge-handoff"
}

test_office_landing_task_frees_a_place() {
  local case_dir home out rc=0 before worktrees
  case_dir=$(make_case office-landing task-c task-d)
  home="$case_dir/home"
  make_office "$home" wip=1
  write_landing "$home" landing-a "$case_dir/project" 1 1
  out=$(spawn_ship "$case_dir" task-c) || rc=$?
  expect_code 0 "$rc" "an office whose only task is landing deferred a spawn: $out"
  assert_contains "$out" "spawned task-c" "an office whose only task is landing did not launch the worker"

  printf 'needs-decision [at=%s] [cause=decision] [key=nm-r1-review]: ask-user findings=f1\n' "$(date +%s)" >> "$home/state/landing-a.status"
  rm -f "$home/state/task-c.meta"
  before=$(call_count "$case_dir")
  worktrees=$(worktree_list "$case_dir")
  rc=0; out=$(spawn_ship "$case_dir" task-d "$case_dir/unused") || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "an office whose task has an open finding was not deferred: $out"
  assert_contains "$out" "deferred: office navigator runs at most 1 task(s) at once (its authority record's wip=) and 1 are live (landing-a)" \
    "the office deferral did not count the task with an open finding"
  assert_nothing_created "$case_dir" "$home" task-d "$before" "$worktrees"
  pass "an office's landing task frees its place in the spawn gate, and one with an open finding does not"
}

# A ship that finished as a pushed ready branch with no PR (bin/fm-ready-branch.sh):
# a parked ready branch, which holds no place under the office's wip=.
write_parked() {  # <home> <id> <project-dir>
  write_live "$1" "$2" "$3" "ready_branch=fm/$2"
  printf 'done [at=%s]: ready branch fm/%s pushed\n' "$(($(date +%s) - 60))" "$2" > "$1/state/$2.status"
}

test_office_parked_ready_branch_frees_a_place() {
  local case_dir home out rc=0 before worktrees
  case_dir=$(make_case office-parked task-c task-d)
  home="$case_dir/home"
  make_office "$home" wip=1
  write_parked "$home" parked-a "$case_dir/other-project"
  write_parked "$home" parked-b "$case_dir/other-project"
  out=$(spawn_ship "$case_dir" task-c) || rc=$?
  expect_code 0 "$rc" "an office whose only tasks are parked ready branches deferred a spawn: $out"
  assert_contains "$out" "spawned task-c" "an office whose only tasks are parked ready branches did not launch the worker"

  printf 'working [at=%s]: restacking\n' "$(date +%s)" >> "$home/state/parked-a.status"
  rm -f "$home/state/task-c.meta"
  before=$(call_count "$case_dir")
  worktrees=$(worktree_list "$case_dir")
  rc=0; out=$(spawn_ship "$case_dir" task-d "$case_dir/unused") || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "an office whose parked branch went back to work was not deferred: $out"
  assert_contains "$out" "and 1 are live (parked-a), while 1 parked ready branch(es) hold no place (parked-b)" \
    "the office deferral did not count the resumed branch and name the parked one"
  assert_nothing_created "$case_dir" "$home" task-d "$before" "$worktrees"
  pass "an office's parked ready branches free their places in the spawn gate, and one back at work does not"
}

test_office_landing_keeps_project_capacity_and_landing_lag() {
  local case_dir home out rc=0 before worktrees
  case_dir=$(make_case office-landing-capacity task-c)
  home="$case_dir/home"
  make_office "$home" wip=2
  declare_capacity "$home" "project 1"
  write_landing "$home" landing-a "$case_dir/project" 1 1
  write_live "$home" live-b "$case_dir/project"
  before=$(call_count "$case_dir")
  worktrees=$(worktree_list "$case_dir")
  out=$(spawn_ship "$case_dir" task-c "$case_dir/unused") || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "a spawn past the project's capacity was admitted because a landing task freed an office place: $out"
  assert_not_contains "$out" "deferred: office" "the office wip deferred a spawn that its landing task left room for"
  assert_contains "$out" "deferred: project project admits 1 worker(s) at once on this machine ($home/config/project-capacity) and 1 already hold a place (live-b)" \
    "the project capacity did not defer the spawn"
  assert_nothing_created "$case_dir" "$home" task-c "$before" "$worktrees"

  case_dir=$(make_case office-landing-lag task-c)
  home="$case_dir/home"
  make_office "$home" wip=1
  register_landing_lag "$home" 24
  write_landing "$home" landing-a "$case_dir/project" 1 30
  before=$(call_count "$case_dir")
  worktrees=$(worktree_list "$case_dir")
  rc=0; out=$(spawn_ship "$case_dir" task-c "$case_dir/unused") || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "a spawn while landing lags was admitted because a landing task freed an office place: $out"
  assert_not_contains "$out" "deferred: office" "the office wip deferred a spawn that its landing task left room for"
  assert_contains "$out" "https://github.com/o/r/pull/1 (task landing-a) has waited 30 hour(s)" "landing lag did not defer the spawn"
  assert_nothing_created "$case_dir" "$home" task-c "$before" "$worktrees"
  pass "a landing task frees an office place but project capacity and landing lag still defer the spawn"
}

# A full lane cap gates nothing until config/lane-capacity asks for the gate.
test_lane_capacity_gate_is_opt_in() {
  local case_dir home out rc=0
  case_dir=$(make_case lane-opt-in task-c)
  home="$case_dir/home"
  printf '0\n' > "$home/config/lane-capacity"
  out=$(spawn_ship "$case_dir" task-c) || rc=$?
  expect_code 0 "$rc" "a lane cap without admit-spawns refused a spawn: $out"
  assert_contains "$out" "spawned task-c" "a lane cap without admit-spawns did not launch the worker"
  assert_absent "$home/state/.lane-admission.lock" "a spawn without admit-spawns touched the lane admission lock"
  pass "a full lane cap without admit-spawns never gates a spawn"
}

test_lane_capacity_gate_defers_without_leaving_anything_behind() {
  local case_dir home out rc=0 before worktrees
  case_dir=$(make_case lane-defer task-c)
  home="$case_dir/home"
  printf '1\nadmit-spawns\n' > "$home/config/lane-capacity"
  write_live "$home" live-a "$case_dir/project"
  before=$(call_count "$case_dir")
  worktrees=$(worktree_list "$case_dir")
  out=$(spawn_ship "$case_dir" task-c "$case_dir/unused") || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "a spawn beyond the lane cap was not deferred: $out"
  # The reasons depend on this host's own probes, so only the verdict's owner is asserted.
  assert_contains "$out" "deferred: lane capacity of this home ($home/config/lane-capacity) does not admit another lane: " \
    "the deferral did not name the lane capacity verdict"
  assert_contains "$out" "task task-c was not launched and its backlog item stays queued" "the deferral did not say the task stays queued"
  assert_nothing_created "$case_dir" "$home" task-c "$before" "$worktrees"
  assert_absent "$home/state/.lane-admission.lock" "a deferred spawn left the lane admission lock held"
  rc=0
  out=$(FM_SPAWN_IGNORE_LANE_CAPACITY=1 spawn_ship "$case_dir" task-c "$case_dir/unused") || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "an environment variable bypassed the lane capacity verdict: $out"
  assert_nothing_created "$case_dir" "$home" task-c "$before" "$worktrees"
  pass "admit-spawns defers a spawn the lane verdict refuses, leaves nothing behind, and nothing in the environment bypasses it"
}

test_lane_capacity_gate_refuses_an_unreadable_opt_in() {
  local case_dir home out rc=0 before worktrees
  case_dir=$(make_case lane-invalid task-c)
  home="$case_dir/home"
  printf 'twelve\nadmit-spawns\n' > "$home/config/lane-capacity"
  before=$(call_count "$case_dir")
  worktrees=$(worktree_list "$case_dir")
  out=$(spawn_ship "$case_dir" task-c "$case_dir/unused") || rc=$?
  expect_code 1 "$rc" "an unreadable opted-in lane capacity did not refuse: $out"
  assert_contains "$out" "this home's lane capacity cannot be read" "the refusal did not name the lane capacity"
  assert_nothing_created "$case_dir" "$home" task-c "$before" "$worktrees"
  printf 'auto\n' > "$home/config/lane-capacity"
  chmod 000 "$home/config/lane-capacity"
  if [ ! -r "$home/config/lane-capacity" ]; then
    rc=0
    out=$(spawn_ship "$case_dir" task-c "$case_dir/unused") || rc=$?
    expect_code 1 "$rc" "a lane capacity file that cannot be read did not refuse: $out"
    assert_contains "$out" "this home's lane capacity cannot be read" "the refusal did not name the unreadable lane capacity"
    assert_nothing_created "$case_dir" "$home" task-c "$before" "$worktrees"
  fi
  chmod 600 "$home/config/lane-capacity"
  printf 'twelve\n' > "$home/config/lane-capacity"
  rc=0
  out=$(spawn_ship "$case_dir" task-c) || rc=$?
  expect_code 0 "$rc" "a malformed lane capacity without admit-spawns refused a spawn: $out"
  pass "a malformed lane capacity refuses spawns only when it asks for the gate, and one that cannot be read always refuses"
}

# --- PR drain ----------------------------------------------------------------

# Point the project at a GitHub origin and answer bin/fm-pr-drain.py's reads:
# <open> open PRs created an hour ago and no recent closes, or a failing gh for
# "fail". Every other gh call still exits 0. A drained repository holds 8 or more PRs and
# the branch cap is 16, so the drain cases use 8: in drain, and eight ships under the cap.
drain_gh() {  # <case-dir> <open|fail> [head-branch...]  (the heads name the first open PRs' branches)
  # Fetches still reach the local bare origin; only the configured URL names GitHub.
  git -C "$1/project" config "url.$(git -C "$1/project" remote get-url origin).insteadOf" git@github.com:o/r.git
  git -C "$1/project" remote set-url origin git@github.com:o/r.git
  # The drain applies only to the projects config/pr-drain-projects lists (FLEET-446).
  mkdir -p "$1/home/config"
  printf '%s\n' "$(basename "$1/project")" > "$1/home/config/pr-drain-projects"
  python3 -I -c 'import json, sys, time
stamp = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - 3600))
prs = [{"createdAt": stamp} for _ in range(int(sys.argv[1]))]
for pr, head in zip(prs, sys.argv[2:]):
    pr["headRefName"] = head
json.dump(prs, sys.stdout)' "${2/fail/0}" "${@:3}" > "$1/open.json"
  cat > "$1/fakebin/gh" <<SH
#!/usr/bin/env bash
[ "\$1 \$2" = "pr list" ] || exit 0
[ "$2" != fail ] || { echo "HTTP 502" >&2; exit 1; }
case "\$*" in *"--state open"*) cat "$1/open.json" ;; *) echo '[]' ;; esac
SH
  chmod +x "$1/fakebin/gh"
}

test_pr_drain_starts_a_ship_without_a_class() {
  local case_dir out rc=0
  case_dir=$(make_case drain-starts task-c)
  drain_gh "$case_dir" 8
  out=$(spawn_ship "$case_dir" task-c) || rc=$?
  expect_code 0 "$rc" "a ship spawn on a drained repository was refused: $out"
  assert_contains "$out" "spawned task-c" "a ship on a drained repository did not launch: $out"
  assert_not_contains "$out" "deferred" "a drain deferred a ship start: $out"
  pass "a ship with no declared class starts while its repository is in PR drain; the drain holds only its PR opening"
}

test_pr_drain_admits_every_class_and_landing_job() {
  local case_dir home out rc class
  case_dir=$(make_case drain-classes)
  home="$case_dir/home"
  drain_gh "$case_dir" 8
  for class in production-outage sdlc-fix brittle-test gate-speed restack red-gate-fix returned-pr-fix review; do
    write_brief "$home" "d-$class"
    printf 'PR drain: %s\n' "$class" >> "$home/data/d-$class/brief.md"
    add_item "$home" "d-$class"
    rc=0
    out=$(spawn_ship "$case_dir" "d-$class") || rc=$?
    expect_code 0 "$rc" "a $class ship on a drained repository was refused: $out"
    assert_contains "$out" "spawned d-$class" "a $class ship on a drained repository did not launch"
    # Hand the ship off, so the eight launches together stay under the branch cap.
    printf 'pr=https://github.com/o/r/pull/%s\n' "$class" >> "$home/state/d-$class.meta"
  done
  pass "every exemption class and landing job launches on a repository in PR drain"
}

test_spawn_writes_the_no_pr_order_from_the_brief() {
  local case_dir home out rc=0
  case_dir=$(make_case no-pr-order)
  home="$case_dir/home"
  write_brief "$home" nopr-a
  printf 'No PR: push-only brief\n' >> "$home/data/nopr-a/brief.md"
  add_item "$home" nopr-a
  write_brief "$home" nopr-b
  add_item "$home" nopr-b
  out=$(spawn_ship "$case_dir" nopr-a) || rc=$?
  expect_code 0 "$rc" "a ship with a No PR line was refused: $out"
  assert_equals "push-only brief" "$(cat "$home/state/nopr-a.no-pr" 2>/dev/null)" "spawn did not write the task's no-PR order"
  out=$(spawn_ship "$case_dir" nopr-b) || rc=$?
  [ ! -e "$home/state/nopr-b.no-pr" ] || fail "a ship with no No PR line got an order"
  pass "bin/fm-spawn.sh turns a brief's No PR line into state/<task>.no-pr and writes none otherwise"
}

test_pr_drain_lee_explicit_needs_the_quoted_word() {
  local case_dir home out rc=0
  case_dir=$(make_case drain-lee-explicit lx-ok lx-bare)
  home="$case_dir/home"
  drain_gh "$case_dir" 8
  write_brief "$home" lx-ok
  sed -i "s|^Run the project's heavy suite.*|Lee (main chat, 2026-11-16T18:19:06Z): \"build it\"|" "$home/data/lx-ok/brief.md"
  printf 'PR drain: lee-explicit\n' >> "$home/data/lx-ok/brief.md"
  add_item "$home" lx-ok
  out=$(spawn_ship "$case_dir" lx-ok) || rc=$?
  expect_code 0 "$rc" "a lee-explicit ship with a quote and timestamp was refused: $out"
  write_brief "$home" lx-bare
  printf 'PR drain: lee-explicit\n' >> "$home/data/lx-bare/brief.md"
  add_item "$home" lx-bare
  rc=0
  out=$(spawn_ship "$case_dir" lx-bare) || rc=$?
  expect_code 1 "$rc" "a lee-explicit ship with no quote was not refused: $out"
  assert_contains "$out" "double-quoted" "the refusal did not name the missing quote: $out"
  assert_absent "$home/state/lx-bare.meta" "a refused lee-explicit spawn published a task record"
  pass "a lee-explicit ship launches with the captain's quoted word and timestamp and is refused without them"
}

test_pr_drain_security_needs_a_qualifying_linear_item() {
  local case_dir home out rc reader id json rl
  case_dir=$(make_case drain-security sec-ok sec-nolabel sec-low sec-noitem sec-down)
  home="$case_dir/home"
  drain_gh "$case_dir" 8
  declare_slots "$home" "project 4"
  reader="$case_dir/linear-reader"
  cat > "$reader" <<'STUB'
#!/usr/bin/env bash
[ -z "${FAKE_LINEAR_FAIL:-}" ] || { echo boom >&2; exit 1; }
printf %s "$FAKE_LINEAR_JSON"
STUB
  chmod +x "$reader"
  export FM_PR_DRAIN_LINEAR_READER="$reader"
  for id in sec-ok sec-nolabel sec-low sec-noitem sec-down; do
    write_brief "$home" "$id"
    printf 'PR drain: security\n' >> "$home/data/$id/brief.md"
    [ "$id" = sec-noitem ] || printf '> Quoted from Linear PC-5174 (read-only, verbatim). Stub.\n' >> "$home/data/$id/brief.md"
    add_item "$home" "$id"
  done
  rc=0
  out=$(FAKE_LINEAR_JSON='{"priority": 1, "labels": ["Bug", "agent", "security"]}' spawn_ship "$case_dir" sec-ok) || rc=$?
  expect_code 0 "$rc" "a security ship with a qualifying item was refused: $out"
  assert_contains "$out" "spawned sec-ok" "a qualifying security ship did not launch in drain"
  grep -q 'PR drain check:' "$home/data/sec-ok/launch-brief.md" &&
    fail "a qualifying security ship lost its PR drain exemption"
  grep -q 'CI slots check:' "$home/data/sec-ok/launch-brief.md" &&
    fail "a qualifying security ship lost its CI slots exemption"
  rc=0
  out=$(FAKE_LINEAR_JSON='{"priority": 1, "labels": ["Bug"]}' spawn_ship "$case_dir" sec-nolabel) || rc=$?
  expect_code 0 "$rc" "a security ship without the label was refused a start: $out"
  assert_contains "$out" "PC-5174" "the warning did not name the item: $out"
  assert_contains "$out" "label" "the warning did not name the missing label: $out"
  rc=0
  out=$(FAKE_LINEAR_JSON='{"priority": 3, "labels": ["security"]}' spawn_ship "$case_dir" sec-low) || rc=$?
  expect_code 0 "$rc" "a security ship at Medium priority was refused a start: $out"
  assert_contains "$out" "priority Urgent or High" "the warning did not name the priority: $out"
  rc=0
  json='{"priority": 1, "labels": ["security"]}'
  out=$(FAKE_LINEAR_JSON=$json spawn_ship "$case_dir" sec-noitem) || rc=$?
  expect_code 0 "$rc" "a security ship with no Linear item was refused a start: $out"
  assert_contains "$out" "names no Linear item" "the warning did not name the missing item: $out"
  rc=0
  out=$(FAKE_LINEAR_FAIL=1 FAKE_LINEAR_JSON=$json spawn_ship "$case_dir" sec-down) || rc=$?
  expect_code 0 "$rc" "a security ship with Linear unreadable was refused a start: $out"
  assert_contains "$out" "readable Linear item" "the warning did not say Linear was unreadable: $out"
  unset FM_PR_DRAIN_LINEAR_READER
  for id in sec-nolabel sec-low sec-noitem sec-down; do
    [ -f "$home/state/$id.meta" ] || fail "an unqualified security ship published no task record for $id"
    grep -q 'PR drain check: just before you open a new pull request' "$home/data/$id/launch-brief.md" ||
      fail "an unqualified security ship $id kept its PR drain exemption: its launch brief has no PR drain check"
    grep -q 'CI slots check: just before you open a new pull request' "$home/data/$id/launch-brief.md" ||
      fail "an unqualified security ship $id kept its CI slots exemption: its launch brief has no CI slots check"
  done
  rl="$case_dir/relaunch"
  mkdir -p "$rl/fake"
  fm_test_fake_tmux_relaunch "$rl/fakebin"
  printf 'zsh' > "$rl/fake/command"
  sed -n 's/^window=.*:\(.*\)$/\1/p' "$home/state/sec-nolabel.meta" > "$rl/fake/windows"
  sed -n 's/^worktree=//p' "$home/state/sec-nolabel.meta" | tr -d '\n' > "$rl/fake/cwd"
  : > "$rl/fake/literal"
  : > "$rl/fake/keys"
  rc=0
  out=$(FM_ROOT_OVERRIDE='' FM_HOME="$home" \
    FM_STATE_OVERRIDE='' FM_DATA_OVERRIDE='' FM_PROJECTS_OVERRIDE='' FM_CONFIG_OVERRIDE='' \
    FM_SPAWN_NO_GUARD=1 TMUX="fake,1,0" FM_BACKEND=tmux FM_FAKE_DIR="$rl/fake" \
    PATH="$rl/fakebin:$case_dir/fakebin:$PATH" "$SPAWN" sec-nolabel --relaunch 2>&1) || rc=$?
  expect_code 0 "$rc" "an unqualified security ship could not be relaunched: $out"
  assert_contains "$out" "spawned sec-nolabel" "the unqualified security ship did not relaunch: $out"
  grep -q 'PR drain check: just before you open a new pull request' "$home/data/sec-nolabel/launch-brief.md" ||
    fail "a relaunch gave an unqualified security ship its PR drain exemption back"
  grep -q 'CI slots check: just before you open a new pull request' "$home/data/sec-nolabel/launch-brief.md" ||
    fail "a relaunch gave an unqualified security ship its CI slots exemption back"
  write_brief "$home" sec-local
  sed -i 's/^Delivery contract: mode=no-mistakes$/Delivery contract: mode=local-only/' "$home/data/sec-local/brief.md"
  printf 'PR drain: security\n> Quoted from Linear PC-5174 (read-only, verbatim). Stub.\n' >> "$home/data/sec-local/brief.md"
  add_item "$home" sec-local
  printf '#!/usr/bin/env bash\ntouch "%s/linear-called"\nprintf %%s %s\n' "$case_dir" "'{\"priority\": 3, \"labels\": []}'" > "$reader"
  rc=0
  out=$(FM_PR_DRAIN_LINEAR_READER="$reader" run_spawn "$case_dir" "$home" "$(new_worktree "$case_dir" sec-local)" sec-local "$case_dir/project" --mode local-only --yolo off) || rc=$?
  expect_code 0 "$rc" "a local-only security ship in drain was refused a start: $out"
  assert_contains "$out" "spawned sec-local" "a local-only security ship in drain did not launch: $out"
  assert_absent "$case_dir/linear-called" "a local-only security ship, which opens no pull request, read Linear"
  grep -q 'PR drain check:\|CI slots check:' "$home/data/sec-local/launch-brief.md" &&
    fail "a local-only security ship, which opens no pull request, got a PR drain or CI slots check"
  pass "a security ship in drain always launches, and keeps its PR drain exemption only with a qualifying Linear item, across a relaunch too"
}

test_unqualified_drain_class_keeps_the_freeze_and_no_pr_gate() {
  local case_dir home out rc reader id
  case_dir=$(make_case drain-unqualified-freeze sec-frozen sec-nopr)
  home="$case_dir/home"
  # In drain (8 or more open PRs) but under the branch cap of 16, so only the freeze and the No PR line are in play.
  drain_gh "$case_dir" 9
  reader="$case_dir/linear-reader"
  printf '#!/usr/bin/env bash\nprintf %%s %s\n' "'{\"priority\": 3, \"labels\": []}'" > "$reader"
  chmod +x "$reader"
  for id in sec-frozen sec-nopr; do
    write_brief "$home" "$id"
    printf 'PR drain: security\n> Quoted from Linear PC-5174 (read-only, verbatim). Stub.\n' >> "$home/data/$id/brief.md"
    add_item "$home" "$id"
  done
  printf 'No PR: push-only brief\n' >> "$home/data/sec-nopr/brief.md"
  printf '%s\n' 'Release freeze' > "$home/config/pr-freeze"
  rc=0
  out=$(FM_PR_DRAIN_LINEAR_READER="$reader" spawn_ship "$case_dir" sec-frozen) || rc=$?
  expect_code 0 "$rc" "an unqualified security ship on a frozen project was refused a start: $out"
  grep -q 'gate \. project sec-frozen' "$home/data/sec-frozen/launch-brief.md" ||
    fail "an unqualified security ship on a frozen project with no CI slots got no pre-PR check with its task id"
  rm -f "$home/config/pr-freeze"
  rc=0
  out=$(FM_PR_DRAIN_LINEAR_READER="$reader" spawn_ship "$case_dir" sec-nopr) || rc=$?
  expect_code 0 "$rc" "an unqualified security ship with a No PR line was refused a start: $out"
  grep -q 'CI slots check: this task has a no-PR order' "$home/data/sec-nopr/launch-brief.md" ||
    fail "an unqualified security ship with a No PR line did not get the no-PR rule"
  grep -q 'no PR (CI slots)' "$home/data/sec-nopr/launch-brief.md" &&
    fail "an unqualified security ship with a No PR line was told to park its branch for a later release"
  pass "a drain class that did not qualify still gets the pre-PR check for a freeze, and the no-PR rule for a No PR line"
}

test_pr_drain_cve_needs_the_same_linear_proof_as_security() {
  # Lee, main chat, 2026-12-04T10:37:45Z: high and critical security fixes may open PRs during the drain.
  local case_dir home out rc reader id
  case_dir=$(make_case drain-cve cve-ok cve-low cve-noitem)
  home="$case_dir/home"
  drain_gh "$case_dir" 8
  reader="$case_dir/linear-reader"
  cat > "$reader" <<'STUB'
#!/usr/bin/env bash
printf %s "$FAKE_LINEAR_JSON"
STUB
  chmod +x "$reader"
  export FM_PR_DRAIN_LINEAR_READER="$reader"
  for id in cve-ok cve-low cve-noitem; do
    write_brief "$home" "$id"
    printf 'PR drain: cve\n' >> "$home/data/$id/brief.md"
    [ "$id" = cve-noitem ] || printf '> Quoted from Linear PC-5174 (read-only, verbatim). Stub.\n' >> "$home/data/$id/brief.md"
    add_item "$home" "$id"
  done
  rc=0
  out=$(FAKE_LINEAR_JSON='{"priority": 1, "labels": ["security"]}' spawn_ship "$case_dir" cve-ok) || rc=$?
  expect_code 0 "$rc" "a cve ship with a qualifying item was refused: $out"
  grep -q 'PR drain check:' "$home/data/cve-ok/launch-brief.md" && fail "a qualifying cve ship lost its PR drain exemption"
  rc=0
  out=$(FAKE_LINEAR_JSON='{"priority": 3, "labels": ["security"]}' spawn_ship "$case_dir" cve-low) || rc=$?
  expect_code 0 "$rc" "a cve ship at Medium priority was refused a start: $out"
  assert_contains "$out" "class cve" "the warning did not name the cve class: $out"
  assert_contains "$out" "priority Urgent or High" "the warning did not name the priority: $out"
  rc=0
  out=$(FAKE_LINEAR_JSON='{"priority": 1, "labels": ["security"]}' spawn_ship "$case_dir" cve-noitem) || rc=$?
  assert_contains "$out" "names no Linear item" "the warning did not name the missing item: $out"
  unset FM_PR_DRAIN_LINEAR_READER
  for id in cve-low cve-noitem; do
    grep -q 'PR drain check: just before you open a new pull request' "$home/data/$id/launch-brief.md" ||
      fail "an unproven cve ship $id kept its PR drain exemption"
  done
  pass "a cve ship keeps its PR drain exemption only with a qualifying Linear item, as a security ship does"
}

test_pr_drain_security_out_of_drain_launches() {
  local case_dir home out rc reader id
  case_dir=$(make_case drain-security-off sec-off sec-unknown)
  home="$case_dir/home"
  reader="$case_dir/linear-reader"
  printf '#!/usr/bin/env bash\ntouch "%s/linear-called"\nexit 1\n' "$case_dir" > "$reader"
  chmod +x "$reader"
  for id in sec-off sec-unknown; do
    write_brief "$home" "$id"
    printf 'PR drain: security\n> Quoted from Linear PC-5174 (read-only, verbatim). Stub.\n' >> "$home/data/$id/brief.md"
    add_item "$home" "$id"
  done
  drain_gh "$case_dir" 0
  rc=0
  out=$(FM_PR_DRAIN_LINEAR_READER="$reader" spawn_ship "$case_dir" sec-off) || rc=$?
  expect_code 0 "$rc" "a security ship out of drain was refused: $out"
  assert_contains "$out" "spawned sec-off" "a security ship out of drain did not launch: $out"
  drain_gh "$case_dir" fail
  rc=0
  out=$(FM_PR_DRAIN_LINEAR_READER="$reader" spawn_ship "$case_dir" sec-unknown) || rc=$?
  expect_code 0 "$rc" "a security ship with an unknown drain state was refused: $out"
  assert_contains "$out" "spawned sec-unknown" "a security ship with an unknown drain state did not launch: $out"
  grep -q 'PR drain check:\|CI slots check:' "$home/data/sec-off/launch-brief.md" "$home/data/sec-unknown/launch-brief.md" &&
    fail "a security ship out of drain got a PR drain or CI slots check"
  pass "a security ship out of drain or with an unknown drain state launches with no added check"
}

test_pr_drain_unknown_or_off_launches() {
  local case_dir out rc=0
  case_dir=$(make_case drain-unknown task-c task-d)
  drain_gh "$case_dir" fail
  out=$(spawn_ship "$case_dir" task-c) || rc=$?
  expect_code 0 "$rc" "a ship spawn with an unreadable drain state was refused: $out"
  assert_not_contains "$out" "PR drain" "an unknown drain state mentioned the drain at spawn: $out"
  drain_gh "$case_dir" 0
  out=$(spawn_ship "$case_dir" task-d) || rc=$?
  expect_code 0 "$rc" "a ship spawn outside drain was refused: $out"
  assert_not_contains "$out" "PR drain" "a ship spawn outside drain mentioned the drain: $out"
  pass "an unknown drain state and a repository out of drain both launch silently"
}

# --- CI slots (config/ci-slots): they hold PR openings, never ship starts -----

declare_slots() {  # <home> <line>...
  local home=$1
  shift
  printf '%s\n' "$@" > "$home/config/ci-slots"
}

# The repository's open PRs as GitHub reports them: <ready> ready ones numbered 1.., then <drafts> drafts.
open_prs() {  # <case-dir> <ready> <drafts>
  python3 -I -c 'import json, sys, time
stamp = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - 3600))
ready, drafts = int(sys.argv[2]), int(sys.argv[3])
json.dump([{"createdAt": stamp, "isDraft": n > ready, "url": f"https://github.com/o/r/pull/{n}"}
           for n in range(1, ready + drafts + 1)], open(sys.argv[1], "w"))' "$1/open.json" "$2" "$3"
}

# The verdict a worker's CI slots check reads for this case's project.
slots_gate() {  # <case-dir>
  FM_HOME="$1/home" PATH="$1/fakebin:$PATH" python3 "$ROOT/bin/fm-pr-drain.py" gate "$1/project" project
}

test_ci_slots_never_hold_a_ship_start() {
  local case_dir home out rc=0 line
  case_dir=$(make_case slots-no-hold task-c task-d task-e)
  home="$case_dir/home"
  declare_slots "$home" "project 1"
  drain_gh "$case_dir" 9
  out=$(spawn_ship "$case_dir" task-c) || rc=$?
  expect_code 0 "$rc" "a ship was refused because open PRs reached the CI slots: $out"
  assert_contains "$out" "spawned task-c" "a ship did not launch with 9 open PRs against 1 CI slot"
  assert_not_contains "$out" "CI slot" "the spawn still talks about CI slots: $out"
  rc=0
  out=$(spawn_ship "$case_dir" task-d) || rc=$?
  expect_code 0 "$rc" "a second ship was refused because open PRs and ships in flight reached the CI slots: $out"
  open_prs "$case_dir" 4 4
  rc=0
  out=$(spawn_ship "$case_dir" task-e) || rc=$?
  expect_code 0 "$rc" "a ship was refused because open PRs outnumbered the CI slots: $out"
  for line in "project four" "project 0" "project" "project 4 5"; do
    declare_slots "$home" "$line"
    write_brief "$home" "m-${#line}"
    add_item "$home" "m-${#line}"
    rc=0
    out=$(spawn_ship "$case_dir" "m-${#line}") || rc=$?
    expect_code 0 "$rc" "a malformed ci-slots line '$line' refused a ship start: $out"
  done
  pass "open PRs against the CI slots never refuse, queue or warn about a ship start"
}

test_ready_branch_list_shows_parked_branches_only() {
  local case_dir home
  case_dir=$(make_case ready-branch-list)
  home="$case_dir/home"
  assert_equals "" "$(FM_HOME="$home" "$ROOT/bin/fm-ready-branch.sh" list)" "a home with no records listed a parked branch"
  write_live "$home" parked-a "$case_dir/project" "ready_branch=fm/parked-a"
  write_live "$home" opened-b "$case_dir/project" "ready_branch=fm/opened-b" "pr=https://github.com/o/r/pull/7"
  write_live "$home" live-c "$case_dir/project"
  assert_equals "parked-a fm/parked-a $case_dir/project" "$(FM_HOME="$home" "$ROOT/bin/fm-ready-branch.sh" list)" \
    "list did not show exactly the parked branch with no PR"
  pass "list shows each task with a recorded ready branch and no PR, with its branch and project"
}

remote_mate_with_summary() {  # <case-dir> <ships-json> <age-seconds>
  local case_dir=$1 ships=$2 age=$3 root key home="$1/remote-home" now
  root="$case_dir/home"
  printf -- '- far - a remote mate (host: far.example; root: /srv/fm; home: %s; scope: other; projects: project; added 2026-09-01)\n' \
    "$home" >> "$root/data/secondmates.md"
  key=$(printf '%s\n%s\n%s\n' far far.example "$home" | sha256sum | awk '{print $1}')
  mkdir -p "$root/state/secondmate-summary-cache" && chmod 700 "$root/state/secondmate-summary-cache"
  now=$(date +%s)
  jq -n --arg home "$home" --argjson at "$((now - age))" --argjson ships "$ships" \
    '{schema:"fm-secondmate-home-summary.v1",hold_classifier_schema:"fm-captain-hold-buckets.v1",
      home:$home,generated:"x",generated_epoch:$at,valid:true,state:"no_active_work",
      invalidity:{kind:null,ids:[]},active_children:[],decisions_open:[],holds:[],queued:[],landed:[],
      endpoints:[],counts:{},omitted:[],ships:$ships}' > "$root/state/secondmate-summary-cache/$key.json"
  chmod 600 "$root/state/secondmate-summary-cache/$key.json"
}

test_landing_lag_reads_a_remote_homes_ready_pr_from_its_cached_summary() {
  local case_dir home out rc=0 at
  case_dir=$(make_case lag-remote task-c task-d)
  home="$case_dir/home"
  register_landing_lag "$home" 24
  at=$(( $(date +%s) - 30 * 3600 - 60 ))
  remote_mate_with_summary "$case_dir" \
    "[{\"id\":\"far-r\",\"kind\":\"ship\",\"project\":\"project\",\"yolo\":\"on\",\"pr\":\"https://github.com/o/r/pull/5\",\"pr_at\":$at,\"captain_held\":true,\"blocked\":false},
      {\"id\":\"far-t\",\"kind\":\"ship\",\"project\":\"project\",\"yolo\":\"on\",\"pr\":\"https://github.com/o/r/pull/7\",\"pr_at\":$at,\"captain_held\":false,\"blocked\":true},
      {\"id\":\"far-s\",\"kind\":\"ship\",\"project\":\"project\",\"yolo\":\"off\",\"pr\":\"https://github.com/o/r/pull/6\",\"pr_at\":$at,\"captain_held\":false,\"blocked\":false}]" 60
  out=$(spawn_ship "$case_dir" task-c) || rc=$?
  expect_code 0 "$rc" "a held, blocked or not-yolo remote PR held the spawn: $out"

  remote_mate_with_summary "$case_dir" \
    "[{\"id\":\"far-r\",\"kind\":\"ship\",\"project\":\"project\",\"yolo\":\"on\",\"pr\":\"https://github.com/o/r/pull/5\",\"pr_at\":$at,\"captain_held\":false,\"blocked\":false}]" 60
  rc=0
  out=$(spawn_ship "$case_dir" task-d "$case_dir/unused") || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "a lagging remote ready PR did not defer the spawn: $out"
  assert_contains "$out" "https://github.com/o/r/pull/5 (task far-r on far) has waited 30 hour(s)" \
    "the deferral did not name the remote home's ready PR: $out"
  pass "landing lag reads a remote home's landable ready PRs from its cached summary"
}

test_the_capacity_lib_reads_remote_ships_when_sourced_alone() {
  local case_dir home out
  case_dir=$(make_case lib-alone)
  home="$case_dir/home"
  remote_mate_with_summary "$case_dir" \
    '[{"id":"far-r","kind":"ship","project":"project","yolo":"on","pr":"https://github.com/o/r/pull/5","pr_at":1,"captain_held":false,"blocked":false}]' 60
  # shellcheck disable=SC2016  # the inner script is single-quoted on purpose: it expands in the child shell.
  out=$(env -i PATH="$PATH" HOME="$case_dir" FM_HOME="$home" bash -c '
    . "$1/bin/fm-project-capacity-lib.sh"
    fm_remote_ship_rows project "$(date +%s)"
    printf "%s\n" "${#FM_REMOTE_SHIP_ROWS[@]}" "${FM_REMOTE_SHIP_ROWS[0]%%$(printf "\037")*}"' _ "$ROOT" 2>&1)
  assert_equals "1
far-r on far" "$out" "the capacity lib sourced alone did not read the remote home's ship: $out"
  pass "the capacity lib loads its own dependencies, so a remote ship is counted when it is sourced alone"
}

test_the_capacity_lib_says_so_when_its_dependencies_are_missing() {
  local case_dir home lonely out
  case_dir=$(make_case lib-lonely)
  home="$case_dir/home"
  remote_mate_with_summary "$case_dir" '[]' 60
  lonely="$case_dir/lonely-bin"
  mkdir -p "$lonely"
  cp "$ROOT/bin/fm-project-capacity-lib.sh" "$lonely/"
  # shellcheck disable=SC2016  # the inner script is single-quoted on purpose: it expands in the child shell.
  out=$(env -i PATH="$PATH" HOME="$case_dir" FM_HOME="$home" bash -c '
    . "$1/fm-project-capacity-lib.sh"
    fm_remote_ship_rows project "$(date +%s)"; echo "rc=$?"' _ "$lonely" 2>&1)
  assert_contains "$out" "cannot read remote homes' ships" "a lib with no sibling libraries returned no rows without saying why: $out"
  assert_contains "$out" "rc=0" "the missing-dependency warning refused instead of warning"
  pass "the capacity lib warns on stderr, never silently, when it cannot load what it needs"
}

test_ci_slots_count_ignores_local_hold_records() {
  local case_dir home
  if [ "$HAVE_TASKS_AXI" = 0 ]; then
    pass "a local task record never changes the CI-slot count (skipped: tasks-axi is not installed)"
    return 0
  fi
  case_dir=$(make_case slots-held)
  home="$case_dir/home"
  declare_slots "$home" "project 3"
  drain_gh "$case_dir" 0
  open_prs "$case_dir" 4 0
  # The count comes from GitHub alone (the held label), so a home on another machine that cannot see these records
  # counts the same PRs (FLEET-634): a yolo-off record or a backlog row held for the captain leaves nothing out.
  write_ready "$home" held-a "$case_dir/project" 1 5
  write_ready "$home" held-b "$case_dir/project" 2 5 off
  write_ready "$home" ready-c "$case_dir/project" 3 5
  assert_equals "open o/r" "$(slots_gate "$case_dir")" "the gate held a PR opening although no open-PR cap exists"
  assert_equals "open o/r 4" "$(FM_HOME="$home" PATH="$case_dir/fakebin:$PATH" python3 "$ROOT/bin/fm-pr-drain.py" open "$case_dir/project")" \
    "a yolo-off record left its PR out of the CI-slot count"
  FM_ROOT_OVERRIDE='' FM_HOME="$home" FM_STATE_OVERRIDE='' FM_DATA_OVERRIDE='' \
    "$ROOT/bin/fm-captain-hold.sh" hold held-a --reason "payments PR waits for the merge word" >/dev/null 2>&1 ||
    fail "the captain hold on held-a could not be recorded"
  assert_equals "open o/r 4" "$(FM_HOME="$home" PATH="$case_dir/fakebin:$PATH" python3 "$ROOT/bin/fm-pr-drain.py" open "$case_dir/project")" \
    "a backlog row held for the captain left its PR out of the CI-slot count"
  pass "a local task record (yolo off, or held for the captain in its backlog) never changes the CI-slot count"
}

test_ci_slots_count_a_pr_no_local_record_owns() {
  local case_dir home
  case_dir=$(make_case slots-unseen)
  home="$case_dir/home"
  declare_slots "$home" "project 4"
  drain_gh "$case_dir" 0
  open_prs "$case_dir" 4 0
  # A remote home's PR, or a Wednesday pile, leaves no local sign that it waits, so it counts against the slots.
  assert_equals "open o/r 4" "$(FM_HOME="$home" PATH="$case_dir/fakebin:$PATH" python3 "$ROOT/bin/fm-pr-drain.py" open "$case_dir/project")" "an unowned open PR was left out of the count"
  assert_equals "open o/r" "$(slots_gate "$case_dir")" "the gate held a PR opening at 4 open PRs against 4 CI slots"
  pass "an open PR no local record shows to be waiting for the captain still counts"
}

test_ci_slots_count_ignores_remote_hold_rows() {
  local case_dir home
  case_dir=$(make_case slots-remote-held)
  home="$case_dir/home"
  declare_slots "$home" "project 2"
  drain_gh "$case_dir" 0
  open_prs "$case_dir" 4 0
  # A remote home's cached summary is seen only on the machine that caches it, so it never changes the count.
  remote_mate_with_summary "$case_dir" \
    '[{"id":"far-a","kind":"ship","project":"project","yolo":"on","pr":"https://github.com/o/r/pull/1","pr_at":1790000000,"captain_held":true,"blocked":false},
      {"id":"far-b","kind":"ship","project":"project","yolo":"off","pr":"https://github.com/o/r/pull/2","pr_at":1790000000,"captain_held":false,"blocked":false}]' 60
  assert_equals "open o/r 4" "$(FM_HOME="$home" PATH="$case_dir/fakebin:$PATH" python3 "$ROOT/bin/fm-pr-drain.py" open "$case_dir/project")" \
    "a remote home's cached hold row left its PR out of the CI-slot count"
  pass "a remote home's cached summary row never changes the CI-slot count"
}

# --- branch cap --------------------------------------------------------------

# Twice the PR cap (16) working branches: a ship in flight, a parked branch (ready_branch= and no
# pr=) and an open PR each hold one; a record with pr= is one of the open PRs, so it counts once.
branch_ships() {  # <home> <project-dir> <prefix> <count> [extra-line...]
  local home=$1 project=$2 prefix=$3 count=$4 i
  shift 4
  # Each record is its own branch (a ready_branch= line ending in {id} names it after the record).
  for ((i = 1; i <= count; i++)); do write_live "$home" "$prefix$i" "$project" "${@//\{id\}/$prefix$i}"; done
}

test_branch_cap_admits_a_ship_under_the_cap_and_defers_at_it() {
  local case_dir home out rc=0 before worktrees
  case_dir=$(make_case branch-cap task-c task-d)
  home="$case_dir/home"
  drain_gh "$case_dir" 9
  branch_ships "$home" "$case_dir/project" park 3 "ready_branch=fm/{id}"
  branch_ships "$home" "$case_dir/project" live 3
  # A record with a PR, a scout and a record of another project are not working branches of this project.
  write_ready "$home" ready-a "$case_dir/project" 1 2
  write_live "$home" scout-a "$case_dir/project" "kind=scout"
  write_live "$home" other-a "$case_dir/other-project"
  out=$(spawn_ship "$case_dir" task-c) || rc=$?
  expect_code 0 "$rc" "a ship at 15 of 16 working branches was refused: $out"
  assert_contains "$out" "spawned task-c" "a ship under the branch cap did not launch"
  assert_not_contains "$out" "branch cap" "a ship under the branch cap printed a branch-cap line: $out"
  before=$(call_count "$case_dir")
  worktrees=$(worktree_list "$case_dir")
  rc=0
  out=$(spawn_ship "$case_dir" task-d "$case_dir/unused") || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "a ship at 16 of 16 working branches was not deferred: $out"
  assert_contains "$out" "deferred: project project has 16 working branches, at or above its cap of 16 (2 x the PR cap): 9 open PRs, 3 parked branches with no PR (park1, park2, park3) and 4 ships in flight (live1, live2, live3, task-c); task task-d was not launched and its backlog item stays queued - dispatch it again once a PR lands or a branch is cleaned up" \
    "the deferral did not name the count, the cap and the three parts"
  assert_nothing_created "$case_dir" "$home" task-d "$before" "$worktrees"
  pass "a ship spawn is admitted below twice the PR cap and deferred at it, naming open PRs, parked branches and ships in flight"
}

test_branch_cap_rows_name_who_holds_each_branch() {
  local case_dir home out
  case_dir=$(make_case branch-cap-rows)
  home="$case_dir/home"
  drain_gh "$case_dir" 2 fm/open-a fm/open-b
  branch_ships "$home" "$case_dir/project" park 2 "ready_branch=fm/{id}"
  branch_ships "$home" "$case_dir/project" live 1 "branch=fm/{id}"
  # A record whose branch is an open PR's head is already an open PR: it is no row.
  write_live "$home" held-a "$case_dir/project" "ready_branch=fm/open-a"
  out=$(FM_ROOT_OVERRIDE='' FM_HOME="$home" FM_STATE_OVERRIDE='' FM_DATA_OVERRIDE='' FM_PROJECTS_OVERRIDE='' FM_CONFIG_OVERRIDE='' \
    PATH="$case_dir/fakebin:$PATH" "$ROOT/bin/fm-branch-cap.sh" --rows "$case_dir/project" 2>&1)
  assert_equals "branches o/r 5/16 open=2 parked=2 in_flight=1
row inflight fm/live1 live1
row parked fm/park1 park1
row parked fm/park2 park2
rows-end" "$out" "--rows did not follow the count with one row per parked or in-flight branch and end with rows-end"
  out=$(FM_ROOT_OVERRIDE='' FM_HOME="$home" FM_STATE_OVERRIDE='' FM_DATA_OVERRIDE='' FM_PROJECTS_OVERRIDE='' FM_CONFIG_OVERRIDE='' \
    PATH="$case_dir/fakebin:$PATH" "$ROOT/bin/fm-branch-cap.sh" "$case_dir/project" 2>&1)
  assert_equals "branches o/r 5/16 open=2 parked=2 in_flight=1" "$out" "the plain form changed"
  pass "fm-branch-cap.sh --rows names each parked and in-flight branch with its task, leaves out open-PR branches, and ends with rows-end"
}

test_branch_cap_holds_an_exempt_ship_but_never_a_relaunch_a_scout_or_another_project() {
  local case_dir home out rc=0 rl before worktrees
  case_dir=$(make_case branch-cap-exempt task-c task-s task-x task-o)
  home="$case_dir/home"
  drain_gh "$case_dir" 9
  out=$(spawn_ship "$case_dir" task-c) || rc=$?
  expect_code 0 "$rc" "the first ship was refused: $out"
  branch_ships "$home" "$case_dir/project" live 6
  rc=0
  out=$(spawn_ship "$case_dir" task-x "$case_dir/unused") || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "the fixture is not at the branch cap: $out"
  rc=0
  out=$(run_spawn "$case_dir" "$home" "$(new_worktree "$case_dir" task-s)" task-s "$case_dir/project" --scout) || rc=$?
  expect_code 0 "$rc" "a scout was held at the branch cap: $out"
  # A --landing-exempt ship escapes landing lag, not the branch cap: it still adds a branch.
  before=$(call_count "$case_dir")
  worktrees=$(worktree_list "$case_dir")
  rc=0
  out=$(run_spawn "$case_dir" "$home" "$case_dir/unused" task-x "$case_dir/project" \
    --mode no-mistakes --yolo off --landing-exempt) || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "a --landing-exempt ship was not held at the branch cap: $out"
  assert_contains "$out" "deferred: project project has 16 working branches" "a --landing-exempt ship was not deferred by the branch cap"
  assert_nothing_created "$case_dir" "$home" task-x "$before" "$worktrees"
  # A project the drain does not list is never counted, whatever the other project holds.
  rc=0
  out=$(run_spawn "$case_dir" "$home" "$(new_worktree "$case_dir" task-o)" task-o "$case_dir/other-project" \
    --mode no-mistakes --yolo off) || rc=$?
  expect_code 0 "$rc" "a ship of a project the drain does not list was held at the branch cap: $out"
  assert_not_contains "$out" "branch cap" "a project outside the drain printed a branch-cap line: $out"
  # A relaunch replaces a worker that already holds its branch.
  rl="$case_dir/relaunch"
  mkdir -p "$rl/fake"
  fm_test_fake_tmux_relaunch "$rl/fakebin"
  printf 'zsh' > "$rl/fake/command"
  sed -n 's/^window=.*:\(.*\)$/\1/p' "$home/state/task-c.meta" > "$rl/fake/windows"
  sed -n 's/^worktree=//p' "$home/state/task-c.meta" | tr -d '\n' > "$rl/fake/cwd"
  : > "$rl/fake/literal"
  : > "$rl/fake/keys"
  rc=0
  out=$(FM_ROOT_OVERRIDE='' FM_HOME="$home" \
    FM_STATE_OVERRIDE='' FM_DATA_OVERRIDE='' FM_PROJECTS_OVERRIDE='' FM_CONFIG_OVERRIDE='' \
    FM_SPAWN_NO_GUARD=1 TMUX="fake,1,0" FM_BACKEND=tmux FM_FAKE_DIR="$rl/fake" \
    PATH="$rl/fakebin:$case_dir/fakebin:$PATH" "$SPAWN" task-c --relaunch 2>&1) || rc=$?
  expect_code 0 "$rc" "a relaunch was held at the branch cap: $out"
  assert_contains "$out" "spawned task-c" "a relaunch did not launch at the branch cap"
  pass "a --landing-exempt ship is held at the branch cap, and a scout, a ship of an unlisted project and a relaunch are never held"
}

test_branch_cap_admits_ships_declaring_an_exempt_drain_class() {
  local case_dir home out rc=0 class before worktrees reader count=16
  case_dir=$(make_case branch-cap-classes task-x task-l)
  home="$case_dir/home"
  drain_gh "$case_dir" 9
  branch_ships "$home" "$case_dir/project" live 7
  # At 16 of 16: an ordinary ship and a --landing-exempt ship are deferred.
  before=$(call_count "$case_dir")
  worktrees=$(worktree_list "$case_dir")
  out=$(spawn_ship "$case_dir" task-x "$case_dir/unused") || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "an ordinary ship was not held at the branch cap: $out"
  assert_nothing_created "$case_dir" "$home" task-x "$before" "$worktrees"
  # security and cve keep their exemption only with a qualifying Linear item (stubbed here).
  reader="$case_dir/linear-reader"
  printf '%s\n' '#!/usr/bin/env bash' 'printf %s "{\"priority\": 1, \"labels\": [\"security\"]}"' > "$reader"
  chmod +x "$reader"
  export FM_PR_DRAIN_LINEAR_READER="$reader"
  # Each exemption class is admitted, and the spawn logs it.
  for class in cve security sdlc-fix brittle-test gate-speed lee-explicit; do
    write_brief "$home" "e-$class"
    if [ "$class" = lee-explicit ]; then
      sed -i "s|^Run the project's heavy suite.*|Lee (main chat, 2026-11-16T18:19:06Z): \"build it\"|" "$home/data/e-$class/brief.md"
    fi
    printf 'PR drain: %s\n' "$class" >> "$home/data/e-$class/brief.md"
    case "$class" in cve | security) printf '> Quoted from Linear PC-5174 (read-only, verbatim). Stub.\n' >> "$home/data/e-$class/brief.md" ;; esac
    add_item "$home" "e-$class"
    rc=0
    out=$(spawn_ship "$case_dir" "e-$class") || rc=$?
    expect_code 0 "$rc" "a $class ship was held at the branch cap: $out"
    assert_contains "$out" "spawned e-$class" "a $class ship did not launch at the branch cap"
    # 9 open PRs and 7 live ships, plus one in-flight branch for each exempt ship launched before.
    if [ "$class" = lee-explicit ]; then
      assert_contains "$out" "branch-cap: exempt (lee-explicit) at $count of 16 task e-$class" "a lee-explicit exemption was not logged with its count and task id"
    else
      assert_contains "$out" "branch-cap: exempt ($class) at $count of 16" "a $class exemption was not logged with its count"
    fi
    count=$((count + 1))
  done
  # A lee-explicit declaration with no quoted, timestamped word is still refused at spawn.
  write_brief "$home" e-bare
  printf 'PR drain: lee-explicit\n' >> "$home/data/e-bare/brief.md"
  add_item "$home" e-bare
  rc=0
  out=$(spawn_ship "$case_dir" e-bare) || rc=$?
  expect_code 1 "$rc" "a bare lee-explicit ship was not refused: $out"
  assert_absent "$home/state/e-bare.meta" "a refused lee-explicit spawn published a task record"
  # A landing job is not exempt and --landing-exempt is still counted.
  write_brief "$home" e-restack
  printf 'PR drain: restack\n' >> "$home/data/e-restack/brief.md"
  add_item "$home" e-restack
  rc=0
  out=$(spawn_ship "$case_dir" e-restack "$case_dir/unused") || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "a restack ship was admitted past the branch cap: $out"
  rc=0
  out=$(run_spawn "$case_dir" "$home" "$case_dir/unused" task-l "$case_dir/project" \
    --mode no-mistakes --yolo off --landing-exempt) || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "a --landing-exempt ship was admitted past the branch cap: $out"
  # With GitHub unreadable, the exempt ship still launches and logs ? for the count.
  drain_gh "$case_dir" fail
  write_brief "$home" e-unread
  printf 'PR drain: sdlc-fix\n' >> "$home/data/e-unread/brief.md"
  add_item "$home" e-unread
  rc=0
  out=$(spawn_ship "$case_dir" e-unread) || rc=$?
  expect_code 0 "$rc" "an exempt ship was held when GitHub could not be read: $out"
  assert_contains "$out" "spawned e-unread" "an exempt ship did not launch when GitHub could not be read"
  assert_contains "$out" "branch-cap: exempt (sdlc-fix) at ? of 16" "an exempt ship did not log ? for an unread count: $out"
  pass "a ship declaring an exemption class starts at the branch cap and logs the count; bare lee-explicit, landing jobs, --landing-exempt and ordinary ships do not"
}

test_branch_cap_holds_an_unqualified_security_or_cve_ship_whatever_the_drain_state() {
  local case_dir home out rc reader id
  case_dir=$(make_case branch-cap-security sec-on cve-on sec-off cve-off)
  home="$case_dir/home"
  drain_gh "$case_dir" 9
  branch_ships "$home" "$case_dir/project" live 7
  reader="$case_dir/linear-reader"
  cat > "$reader" <<'STUB'
#!/usr/bin/env bash
printf %s "$FAKE_LINEAR_JSON"
STUB
  chmod +x "$reader"
  for id in sec-on cve-on sec-off cve-off; do
    write_brief "$home" "$id"
    printf 'PR drain: %s\n> Quoted from Linear PC-5174 (read-only, verbatim). Stub.\n' "${id%-*}" | sed 's/^PR drain: sec$/PR drain: security/' >> "$home/data/$id/brief.md"
    add_item "$home" "$id"
  done
  # At 16 of 16 in drain: a Low-priority item and an unlabelled item each keep the ship counted.
  rc=0
  out=$(FM_PR_DRAIN_LINEAR_READER="$reader" FAKE_LINEAR_JSON='{"priority": 4, "labels": ["security"]}' spawn_ship "$case_dir" sec-on "$case_dir/unused") || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "a Low-priority security ship in drain was admitted past the branch cap: $out"
  assert_not_contains "$out" "branch-cap: exempt" "an unqualified security ship in drain was logged as exempt: $out"
  rc=0
  out=$(FM_PR_DRAIN_LINEAR_READER="$reader" FAKE_LINEAR_JSON='{"priority": 1, "labels": ["Bug"]}' spawn_ship "$case_dir" cve-on "$case_dir/unused") || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "an unlabelled cve ship in drain was admitted past the branch cap: $out"
  # The drain switched off for the project, as PropertyCompass2's is: the same proof still decides the cap.
  basename "$case_dir/project" > "$home/config/pr-drain-off"
  rc=0
  out=$(FM_PR_DRAIN_LINEAR_READER="$reader" FAKE_LINEAR_JSON='{"priority": 4, "labels": ["security"]}' spawn_ship "$case_dir" sec-off "$case_dir/unused") || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "a Low-priority security ship with the drain off was admitted past the branch cap: $out"
  assert_not_contains "$out" "branch-cap: exempt" "an unqualified security ship with the drain off was logged as exempt: $out"
  rc=0
  out=$(FM_PR_DRAIN_LINEAR_READER="$reader" FAKE_LINEAR_JSON='{"priority": 1, "labels": ["Bug"]}' spawn_ship "$case_dir" cve-off "$case_dir/unused") || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "an unlabelled cve ship with the drain off was admitted past the branch cap: $out"
  for id in sec-on cve-on sec-off cve-off; do
    assert_absent "$home/state/$id.meta" "a deferred $id ship published a task record"
  done
  # A qualifying item with the drain off still starts past the cap.
  rc=0
  out=$(FM_PR_DRAIN_LINEAR_READER="$reader" FAKE_LINEAR_JSON='{"priority": 2, "labels": ["security"]}' spawn_ship "$case_dir" sec-off) || rc=$?
  expect_code 0 "$rc" "a qualifying security ship with the drain off was held at the branch cap: $out"
  assert_contains "$out" "branch-cap: exempt (security)" "a qualifying security exemption with the drain off was not logged"
  pass "a security or cve ship whose Linear item does not qualify is held at the branch cap with the drain on or off"
}

test_branch_cap_never_holds_a_production_hotfix_ship() {
  local case_dir home out rc=0 before worktrees
  case_dir=$(make_case branch-cap-hotfix task-h task-x)
  home="$case_dir/home"
  drain_gh "$case_dir" 9
  branch_ships "$home" "$case_dir/project" live 7
  # The fixture is at 16 of 16: an ordinary ship, and one based on a branch other than main, are deferred.
  before=$(call_count "$case_dir")
  worktrees=$(worktree_list "$case_dir")
  out=$(run_spawn "$case_dir" "$home" "$case_dir/unused" task-x "$case_dir/project" \
    --mode no-mistakes --yolo off --base-branch staging) || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "a ship based on staging was not held at the branch cap: $out"
  assert_contains "$out" "deferred: project project has 16 working branches" "a ship based on staging was not deferred by the branch cap"
  assert_nothing_created "$case_dir" "$home" task-x "$before" "$worktrees"
  # A production hotfix ship (--base-branch main) adds no drift from staging, so the cap never holds it.
  # Its brief records the base, as bin/fm-brief.sh --base-branch main scaffolds it.
  printf '\n# Setup\nYou are in a disposable git worktree of project, at a detached HEAD on a clean copy of its base branch.\nBase branch: main\n' >> "$home/data/task-h/brief.md"
  rc=0
  out=$(run_spawn "$case_dir" "$home" "$(new_worktree "$case_dir" task-h)" task-h "$case_dir/project" \
    --mode no-mistakes --yolo off --base-branch main) || rc=$?
  expect_code 0 "$rc" "a production hotfix ship was held at the branch cap: $out"
  assert_contains "$out" "spawned task-h" "a production hotfix ship did not launch at the branch cap"
  assert_not_contains "$out" "branch cap" "a production hotfix ship printed a branch-cap line: $out"
  pass "a production hotfix ship (--base-branch main) is admitted at the branch cap, while an ordinary ship is deferred"
}

test_branch_cap_names_every_unreadable_source_and_never_counts_it_as_zero() {
  local case_dir home out rc=0 before worktrees
  case_dir=$(make_case branch-cap-unread task-c task-d)
  home="$case_dir/home"
  drain_gh "$case_dir" fail
  branch_ships "$home" "$case_dir/project" live 2
  out=$(spawn_ship "$case_dir" task-c) || rc=$?
  expect_code 0 "$rc" "an unreadable GitHub refused a spawn: $out"
  assert_contains "$out" "warning: branch cap for project project is unknown: open PRs of o/r (GitHub unreadable: HTTP 502); 2 of 16 working branches counted; launching task task-c anyway" \
    "an unreadable GitHub was not named"
  # The parts that were read already reach the cap, so the real count is at least that high.
  branch_ships "$home" "$case_dir/project" more 13
  before=$(call_count "$case_dir")
  worktrees=$(worktree_list "$case_dir")
  rc=0
  out=$(spawn_ship "$case_dir" task-d "$case_dir/unused") || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "an unreadable GitHub let a spawn through although the readable parts were at the cap: $out"
  assert_contains "$out" "not read: open PRs of o/r (GitHub unreadable: HTTP 502); task task-d was not launched" \
    "the deferral did not name the unread source"
  assert_nothing_created "$case_dir" "$home" task-d "$before" "$worktrees"
  # A remote home with no current summary is named by its home, and a task record that cannot be read is named.
  case_dir=$(make_case branch-cap-unread-2 task-e task-f)
  home="$case_dir/home"
  drain_gh "$case_dir" 0
  remote_mate_with_summary "$case_dir" '[{"id":"far-a","kind":"ship","project":"project","yolo":"on"}]' 99999
  rc=0
  out=$(spawn_ship "$case_dir" task-e) || rc=$?
  expect_code 0 "$rc" "a stale remote summary refused a spawn: $out"
  assert_contains "$out" "warning: remote home far has no current inventory (summary is older than 7200 seconds); its ships are not counted" \
    "a stale remote summary was not named"
  out=$(FM_ROOT_OVERRIDE='' FM_HOME="$home" FM_STATE_OVERRIDE='' FM_DATA_OVERRIDE='' FM_PROJECTS_OVERRIDE='' FM_CONFIG_OVERRIDE='' \
    PATH="$case_dir/fakebin:$PATH" "$ROOT/bin/fm-branch-cap.sh" --rows "$case_dir/project" 2>/dev/null)
  assert_contains "$out" "unread: remote homes' ships (far (summary is older than 7200 seconds))" \
    "fm-branch-cap.sh did not name a stale remote home as unread, so its rows read as a complete ownership answer: $out"
  write_live "$home" locked-a "$case_dir/project"
  chmod 000 "$home/state/locked-a.meta"
  rc=0
  out=$(spawn_ship "$case_dir" task-f) || rc=$?
  chmod 600 "$home/state/locked-a.meta"
  expect_code 0 "$rc" "an unreadable task record refused a spawn: $out"
  assert_contains "$out" "warning: branch cap for project project is unknown: this machine's task records (task record $home/state/locked-a.meta cannot be read)" \
    "an unreadable task record was not named"
  pass "a source that cannot be read is named and the spawn goes ahead, unless the parts read already reach the cap"
}

test_branch_cap_counts_every_local_home_and_the_remote_homes_cached_summaries() {
  local case_dir root mate mate_project out rc=0
  case_dir=$(make_case branch-cap-homes task-c)
  root="$case_dir/home"
  mate="$case_dir/mate"
  drain_gh "$case_dir" 9
  make_home "$mate"
  mate_project="$mate/projects/project"
  git clone -q "$(git -C "$case_dir/project" remote get-url origin)" "$mate_project"
  printf '%s\n' schema=fm-secondmate-parent.v1 route=local "parent_home=$root" > "$mate/.fm-secondmate-parent"
  printf -- '- mate - a local mate (home: %s; scope: project work; projects: project; added 2026-09-01)\n' "$mate" \
    > "$root/data/secondmates.md"
  branch_ships "$root" "$case_dir/project" live 3
  write_live "$mate" mate-a "$mate_project"
  assert_equals "branches o/r 13/16 open=9 parked=0 in_flight=4" "$(FM_HOME="$root" PATH="$case_dir/fakebin:$PATH" "$ROOT/bin/fm-branch-cap.sh" "$case_dir/project")" \
    "another local home's ship was not counted"
  remote_mate_with_summary "$case_dir" \
    '[{"id":"far-a","kind":"ship","project":"project","yolo":"on","pr":null},
      {"id":"far-b","kind":"ship","project":"project","yolo":"on","pr":null,"parked":true},
      {"id":"far-c","kind":"ship","project":"project","yolo":"on","pr":"https://github.com/o/r/pull/5"},
      {"id":"far-d","kind":"scout","project":"project","yolo":"on","pr":null}]' 60
  assert_equals "branches o/r 15/16 open=9 parked=1 in_flight=5" "$(FM_HOME="$root" PATH="$case_dir/fakebin:$PATH" "$ROOT/bin/fm-branch-cap.sh" "$case_dir/project")" \
    "a remote home's ships with no PR were not counted, or one with a PR or a scout was"
  write_live "$root" live-z "$case_dir/project"
  collating_locale "$case_dir"
  printf '# the deferral runs under %s\n' "$COLLATE_SOURCE"
  out=$(LOCPATH="$COLLATE_LOCPATH" LC_ALL="$COLLATE_LC_ALL" spawn_ship "$case_dir" task-c "$case_dir/unused") || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "ships in other homes did not count toward the branch cap: $out"
  assert_contains "$out" "9 open PRs, 1 parked branches with no PR (far-b on far) and 6 ships in flight (live-z, live1, live2, live3, mate-a in $mate, far-a on far)" \
    "the deferral did not name the other homes' ships"
  pass "the branch cap counts every local home and a remote home's cached summary, leaving out a remote PR and scout"
}

test_branch_cap_counts_a_branch_once_when_its_ship_already_has_an_open_pr() {
  local case_dir root mate mate_project
  case_dir=$(make_case branch-cap-once)
  root="$case_dir/home"
  mate="$case_dir/mate"
  drain_gh "$case_dir" 5 feature/a feature/b feature/c feature/d
  make_home "$mate"
  mate_project="$mate/projects/project"
  git clone -q "$(git -C "$case_dir/project" remote get-url origin)" "$mate_project"
  printf '%s\n' schema=fm-secondmate-parent.v1 route=local "parent_home=$root" > "$mate/.fm-secondmate-parent"
  printf -- '- mate - a local mate (home: %s; scope: project work; projects: project; added 2026-09-01)\n' "$mate" \
    > "$root/data/secondmates.md"
  # A ship whose PR is open but whose record has no pr= yet (the el-gate-category case): the PR is the branch.
  write_live "$root" ship-a "$case_dir/project" "branch=feature/a"
  # A parked branch that later got its PR, in another local home.
  write_live "$mate" parked-b "$mate_project" "branch=feature/b" "ready_branch=feature/b"
  # Two records on one branch are one branch; a ship on a branch with no PR still counts.
  write_live "$root" ship-e "$case_dir/project" "branch=feature/e"
  write_live "$mate" ship-e2 "$mate_project" "branch=feature/e"
  # A remote ship with an open PR counts once too, and one with no PR counts.
  remote_mate_with_summary "$case_dir" \
    '[{"id":"far-c","kind":"ship","project":"project","yolo":"on","pr":null,"branch":"feature/c"},
      {"id":"far-f","kind":"ship","project":"project","yolo":"on","pr":null,"branch":"feature/f"},
      {"id":"far-old","kind":"ship","project":"project","yolo":"on","pr":null}]' 60
  assert_equals "branches o/r 8/16 open=5 parked=0 in_flight=3" "$(FM_HOME="$root" PATH="$case_dir/fakebin:$PATH" "$ROOT/bin/fm-branch-cap.sh" "$case_dir/project")" \
    "a ship or parked branch whose PR is open, or two records on one branch, counted twice (5 PRs + ship-e + far-f + far-old, a remote record with no branch field, is 8)"
  pass "a branch counts once: a ship or parked branch with an open PR, two records on one branch and a remote ship are not counted twice"
}

test_branch_cap_admits_a_ship_resuming_a_branch_already_counted() {
  local case_dir home out rc=0 before worktrees
  case_dir=$(make_case branch-cap-resume task-c task-d)
  home="$case_dir/home"
  drain_gh "$case_dir" 9
  # 15 working branches, one of them fm/task-c: parked, its PR-less lane unable to unpark (the parent merged).
  branch_ships "$home" "$case_dir/project" park 5 "ready_branch=fm/{id}"
  branch_ships "$home" "$case_dir/project" live 1
  write_live "$home" old-lane "$case_dir/project" "ready_branch=fm/task-c"
  out=$(FM_ROOT_OVERRIDE='' FM_HOME="$home" FM_STATE_OVERRIDE='' FM_DATA_OVERRIDE='' FM_PROJECTS_OVERRIDE='' FM_CONFIG_OVERRIDE='' \
    PATH="$case_dir/fakebin:$PATH" "$ROOT/bin/fm-branch-cap.sh" "$case_dir/project" 2>&1)
  assert_equals "branches o/r 16/16 open=9 parked=6 in_flight=1" "$out" "the fixture is not at the branch cap"
  # A ship resuming fm/task-c adds no working branch, so the cap does not hold it.
  out=$(spawn_ship "$case_dir" task-c) || rc=$?
  expect_code 0 "$rc" "a ship resuming an already-counted branch was held at the cap: $out"
  assert_contains "$out" "spawned task-c" "the ship resuming a counted branch did not launch"
  assert_contains "$out" "branch-cap: task task-c resumes counted branch fm/task-c at 16 of 16" "the resume did not say why the cap let it through"
  # Its own record joins the parked one on the same branch: still counted once.
  out=$(FM_ROOT_OVERRIDE='' FM_HOME="$home" FM_STATE_OVERRIDE='' FM_DATA_OVERRIDE='' FM_PROJECTS_OVERRIDE='' FM_CONFIG_OVERRIDE='' \
    PATH="$case_dir/fakebin:$PATH" "$ROOT/bin/fm-branch-cap.sh" "$case_dir/project" 2>&1)
  assert_contains "$out" "branches o/r 16/16 " "the resumed branch was counted twice: $out"
  # A ship that needs a new branch at the cap is still deferred.
  before=$(call_count "$case_dir")
  worktrees=$(worktree_list "$case_dir")
  rc=0
  out=$(spawn_ship "$case_dir" task-d "$case_dir/unused") || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "a ship needing a new branch at the cap was not deferred: $out"
  assert_contains "$out" "deferred: project project has 16 working branches" "the new-branch ship was not deferred by the cap"
  assert_nothing_created "$case_dir" "$home" task-d "$before" "$worktrees"
  pass "a ship resuming a branch that is already counted is not held by the branch cap and does not double-count it; a new branch still is"
}

test_branch_cap_reports_the_same_total_from_every_home_that_can_see_the_fleet() {
  local case_dir root mate bound mate_project bound_project want dir
  case_dir=$(make_case branch-cap-same)
  root="$case_dir/home"
  mate="$case_dir/mate"
  bound="$case_dir/bound"
  drain_gh "$case_dir" 4 feature/a
  make_home "$mate"
  make_home "$bound"
  mate_project="$mate/projects/project"
  bound_project="$bound/projects/project"
  git clone -q "$(git -C "$case_dir/project" remote get-url origin)" "$mate_project"
  git clone -q "$(git -C "$case_dir/project" remote get-url origin)" "$bound_project"
  # Each clone names GitHub as its origin and fetches from the same bare origin, like the case project (drain_gh),
  # so every home reads the same PRs and shares the project's lock.
  for dir in "$mate_project" "$bound_project"; do
    git -C "$dir" config "url.$(git -C "$dir" remote get-url origin).insteadOf" git@github.com:o/r.git
    git -C "$dir" remote set-url origin git@github.com:o/r.git
  done
  printf '%s\n' schema=fm-secondmate-parent.v1 route=local "parent_home=$root" > "$mate/.fm-secondmate-parent"
  printf '%s\n' schema=fm-secondmate-parent.v1 route=remote parent_host=far.example > "$bound/.fm-secondmate-parent"
  printf -- '- mate - a local mate (home: %s; scope: project work; projects: project; added 2026-09-01)\n' "$mate" \
    > "$root/data/secondmates.md"
  cp "$root/config/pr-drain-projects" "$mate/config/pr-drain-projects"
  cp "$root/config/pr-drain-projects" "$bound/config/pr-drain-projects"
  write_live "$root" root-a "$case_dir/project" "branch=feature/g"
  write_live "$root" root-b "$case_dir/project" "branch=feature/b" "ready_branch=feature/b"
  write_live "$mate" mate-c "$mate_project" "branch=feature/c"
  write_live "$bound" bound-d "$bound_project" "branch=feature/d"
  want="branches o/r 7/16 open=4 parked=1 in_flight=2"
  assert_equals "$want" "$(FM_HOME="$root" PATH="$case_dir/fakebin:$PATH" "$ROOT/bin/fm-branch-cap.sh" "$case_dir/project")" \
    "the root home did not count its own tree once"
  # The mate's parent is local, so it reads the same tree from the same anchor.
  assert_equals "$want" "$(FM_HOME="$mate" PATH="$case_dir/fakebin:$PATH" "$ROOT/bin/fm-branch-cap.sh" "$mate_project")" \
    "a local child home reported a different total than the root home reading the same records"
  # A home whose parent is on another machine cannot read the parent's tree and the parent has sent no copy of its rows:
  # it counts its own tree and says so, rather than reading as the whole fleet (Slarti counted 19 against main's 75).
  # The binding's parent_host= is the child's own alias, so the line never names it as the parent's machine.
  assert_equals "branches o/r 5/16 open=4 parked=0 in_flight=1 unread: the parent fleet's branches (the parent has sent no copy of its branch rows)" \
    "$(FM_HOME="$bound" PATH="$case_dir/fakebin:$PATH" "$ROOT/bin/fm-branch-cap.sh" "$bound_project")" \
    "a home under a remote parent counted a partial fleet as if it were the whole fleet"
  pass "every home that can see the fleet reports the same total, and a home under a remote parent names what it cannot read"
}

# --- a remote home counts the parent fleet (config/parent-branch-rows) -----------

# A bound home (its parent is on another machine) with its own clone of the case project and one own branch.
remote_bound_home() {  # <case-dir>  (sets BOUND, BOUND_PROJECT)
  local case_dir=$1
  BOUND="$case_dir/bound"
  make_home "$BOUND"
  BOUND_PROJECT="$BOUND/projects/project"
  git clone -q "$(git -C "$case_dir/project" remote get-url origin)" "$BOUND_PROJECT"
  git -C "$BOUND_PROJECT" config "url.$(git -C "$BOUND_PROJECT" remote get-url origin).insteadOf" git@github.com:o/r.git
  git -C "$BOUND_PROJECT" remote set-url origin git@github.com:o/r.git
  printf '%s\n' schema=fm-secondmate-parent.v1 route=remote parent_host=macbook > "$BOUND/.fm-secondmate-parent"
  cp "$case_dir/home/config/pr-drain-projects" "$BOUND/config/pr-drain-projects"
  write_live "$BOUND" bound-d "$BOUND_PROJECT" "branch=feature/d"
}
bound_cap() {  # <case-dir> [args...]
  local case_dir=$1
  shift
  FM_HOME="$BOUND" PATH="$case_dir/fakebin:$PATH" "$ROOT/bin/fm-branch-cap.sh" "$@" "$BOUND_PROJECT" 2>&1
}
# A published copy, generated <age> seconds ago; the remaining arguments are its lines.
parent_copy() {  # <home> <age-seconds> <line...>
  local home=$1 age=$2
  shift 2
  { printf 'fm-parent-branch-rows-v1\ngenerated=%s\n' "$(($(date +%s) - age))"; printf '%s\n' "$@"; } > "$home/config/parent-branch-rows"
}

test_a_remote_home_counts_the_parent_fleets_published_rows_once() {
  local case_dir out
  case_dir=$(make_case parent-rows)
  drain_gh "$case_dir" 4 feature/a
  remote_bound_home "$case_dir"
  out=$(bound_cap "$case_dir")
  assert_equals "branches o/r 5/16 open=4 parked=0 in_flight=1 unread: the parent fleet's branches (the parent has sent no copy of its branch rows)" "$out" \
    "a home with no copy of the parent's rows did not name them as unread"
  # The parent counted two branches this home cannot see, the one this home also counts (feature/d) and an open PR's head.
  parent_copy "$BOUND" 60 project=project 'row parked fm/p1 1 p1' 'row inflight fm/p2 0 p2' 'row inflight feature/d 0 other' 'head feature/a 1'
  out=$(bound_cap "$case_dir")
  assert_equals "branches o/r 7/16 open=4 parked=1 in_flight=2" "$out" \
    "the parent's rows were not counted once each, or feature/d was counted twice"
  assert_not_contains "$out" "unread" "a fresh copy of the parent's rows still read as unread"
  # The stream split counts the parent's marks: p1 and the head feature/a are stream work.
  printf 'project 4\n' > "$BOUND/config/branch-stream-reserve"
  assert_equals "branches o/r 7/16 open=4 parked=1 in_flight=2 stream=2 nonstream=5 reserve=4" "$(bound_cap "$case_dir")" \
    "the parent's stream marks did not reach the stream split"
  # A mark the parent could not read stays unknown, never non-stream and settled.
  parent_copy "$BOUND" 60 project=project 'row parked fm/p1 ? p1' 'row inflight fm/p2 0 p2'
  assert_equals "branches o/r 7/16 open=4 parked=1 in_flight=2 stream=0+ nonstream=7 reserve=4" "$(bound_cap "$case_dir")" \
    "a parent mark of ? read as a settled non-stream branch"
  pass "a home under a remote parent counts the parent's published rows once each, with their stream marks, and an unreadable mark stays unknown"
}

test_a_remote_home_never_reads_a_stale_missing_or_unusable_parent_copy_as_empty() {
  local case_dir out good
  case_dir=$(make_case parent-rows-unusable)
  drain_gh "$case_dir" 4
  remote_bound_home "$case_dir"
  # Recovery: no copy, then a valid one; the same home reads the fleet once it arrives, never the first answer.
  assert_contains "$(bound_cap "$case_dir")" "unread: the parent fleet's branches (the parent has sent no copy of its branch rows)" \
    "a missing copy was not named"
  parent_copy "$BOUND" 60 project=project 'row parked fm/p1 0 p1'
  assert_equals "branches o/r 6/16 open=4 parked=1 in_flight=1" "$(bound_cap "$case_dir")" "a valid copy was not read after a missing one"
  good="$BOUND/config/parent-branch-rows"
  cp "$good" "$case_dir/good-copy"
  parent_copy "$BOUND" 7300 project=project 'row parked fm/p1 0 p1'
  out=$(bound_cap "$case_dir")
  assert_equals "branches o/r 5/16 open=4 parked=0 in_flight=1 unread: the parent fleet's branches (the parent's copy of its branch rows is older than 7200 seconds)" "$out" \
    "a stale copy was counted or read as no branches"
  parent_copy "$BOUND" 60 project=other-project 'row parked fm/p1 0 p1'
  assert_contains "$(bound_cap "$case_dir")" "(the parent's copy of its branch rows has no entry for project)" "a copy with no block for the project was read as no branches"
  parent_copy "$BOUND" 60 project=project 'row sideways fm/p1 0 p1'
  assert_contains "$(bound_cap "$case_dir")" "(the parent's copy of its branch rows is malformed)" "a malformed row was counted"
  printf 'not a copy\n' > "$BOUND/config/parent-branch-rows"
  assert_contains "$(bound_cap "$case_dir")" "(the parent's copy of its branch rows is malformed)" "a file with no header was counted"
  # What the parent could not read, or could not name, stays named on this home's line, and its rows still count.
  parent_copy "$BOUND" 60 project=project 'unread=open PRs of o/r (GitHub unreadable: HTTP 502)' 'row parked fm/p1 0 p1' 'unnamed 2'
  out=$(bound_cap "$case_dir")
  assert_contains "$out" "branches o/r 6/16 open=4 parked=1 in_flight=1 unread: the parent fleet's branches (the parent could not read open PRs of o/r (GitHub unreadable: HTTP 502); 2 of the parent's branches have no name)" \
    "the parent's own gaps were not carried onto this home's line"
  ln -sf "$case_dir/good-copy" "$BOUND/config/parent-branch-rows"
  assert_contains "$(bound_cap "$case_dir")" "(the parent's copy of its branch rows is unreadable)" "a symlinked copy was read"
  pass "a stale, missing, malformed, symlinked or project-less copy of the parent's rows is named as unread and never read as no branches; a valid copy recovers it"
}

test_the_parent_publishes_the_rows_a_remote_home_reads_and_the_two_homes_agree() {
  local case_dir root out want got
  case_dir=$(make_case parent-rows-publish)
  root="$case_dir/home"
  drain_gh "$case_dir" 4 feature/a
  mkdir -p "$root/projects"
  ln -s "$case_dir/project" "$root/projects/project"
  stream_brief "$root" st1 FSM
  write_live "$root" st1 "$case_dir/project" "branch=fm/st1"
  write_live "$root" plain "$case_dir/project" "branch=fm/plain"
  write_live "$root" parked "$case_dir/project" "branch=fm/parked" "ready_branch=fm/parked"
  stream_brief "$root" head1 Wolverine
  write_live "$root" head1 "$case_dir/project" "branch=feature/a"
  printf 'project 4\n' > "$root/config/branch-stream-reserve"
  want=$(FM_HOME="$root" PATH="$case_dir/fakebin:$PATH" "$ROOT/bin/fm-branch-cap.sh" "$case_dir/project")
  assert_equals "branches o/r 7/16 open=4 parked=1 in_flight=2 stream=2 nonstream=5 reserve=4" "$want" "the parent fixture is not the fleet the test expects"
  FM_HOME="$root" PATH="$case_dir/fakebin:$PATH" "$ROOT/bin/fm-parent-branch-rows.sh" "$case_dir/published" 1800000000 || fail "the parent could not publish its rows"
  assert_equals "fm-parent-branch-rows-v1
generated=1800000000
project=project
row parked fm/parked 0 parked
row inflight fm/plain 0 plain
row inflight fm/st1 1 st1
head feature/a 1" "$(cat "$case_dir/published")" "the published rows are not the parent's counted branches with their marks"
  # The copy the remote home receives, read by a home that has no records of its own: the same line main printed, then a
  # sparse one for the project the parent's drain does not list.
  remote_bound_home "$case_dir"
  rm -f "$BOUND/state/bound-d.meta"
  cp "$case_dir/published" "$BOUND/config/parent-branch-rows"
  sed -i "s/^generated=.*/generated=$(date +%s)/" "$BOUND/config/parent-branch-rows"
  printf 'project 4\n' > "$BOUND/config/branch-stream-reserve"
  got=$(bound_cap "$case_dir")
  assert_equals "$want" "$got" "a home under a remote parent did not report the line the parent reports"
  out=$(bound_cap "$case_dir" --rows --marks)
  assert_contains "$out" "row inflight fm/st1 st1 via parent" "the parent's branch was not counted as the parent's"
  assert_contains "$out" "mark fm/st1 1" "the parent's stream mark was lost on the remote home"
  pass "the parent publishes its counted rows with stream marks, and a home under it reports the line the parent reports"
}

test_the_parent_publishes_nothing_for_a_project_the_drain_does_not_list_and_says_so_for_an_unreadable_one() {
  local case_dir root
  case_dir=$(make_case parent-rows-none)
  root="$case_dir/home"
  mkdir -p "$root/projects"
  ln -s "$case_dir/project" "$root/projects/project"
  printf 'stale\n' > "$case_dir/published"
  FM_HOME="$root" "$ROOT/bin/fm-parent-branch-rows.sh" "$case_dir/published" 1800000000 || fail "publishing with no listed project failed"
  assert_absent "$case_dir/published" "a copy was left in place when the parent lists no project"
  drain_gh "$case_dir" fail
  FM_HOME="$root" PATH="$case_dir/fakebin:$PATH" "$ROOT/bin/fm-parent-branch-rows.sh" "$case_dir/published" 1800000000 || fail "publishing an unreadable project failed"
  assert_equals "fm-parent-branch-rows-v1
generated=1800000000
project=project
unread=open PRs of o/r (GitHub unreadable: HTTP 502)" "$(cat "$case_dir/published")" "an unreadable count was published as rows or as nothing"
  pass "the parent publishes no copy when it lists no project, and a block of unread lines when its own count is unreadable"
}

# The real inherit push (bin/fm-remote-inherit-push.sh) over a fake ssh to a local "remote" home, with the allowlist cut to the
# one item under test on both ends.
push_parent_rows() {  # <parent-home> <remote-home> <fake-ssh>
  (
    # shellcheck source=bin/fm-wake-lib.sh
    . "$ROOT/bin/fm-wake-lib.sh"
    # shellcheck source=bin/fm-secondmate-nudge-lib.sh
    . "$ROOT/bin/fm-secondmate-nudge-lib.sh"
    local lock generation
    lock=$(fm_remote_inherit_transaction_lock_path "$1/state" fixture)
    fm_lock_acquire_wait "$lock" || exit 1
    trap 'fm_lock_release "$lock"' EXIT
    generation=$(fm_remote_inherit_generation_next "$1/state" fixture) || exit 1
    FM_HOME="$1" FM_ROOT_OVERRIDE="$ROOT" FM_INHERITABLE_CONFIG=parent-branch-rows PATH="$4:$PATH" \
      FM_FIXTURE_SENDER_LOCK="$lock" FM_FIXTURE_RECEIVER="$2" FM_SSH_BIN="$3" FM_OFFICE_NOW=1800000000 \
      bash "$ROOT/bin/fm-remote-inherit-push.sh" fixture "$generation"
  )
}

test_the_inherit_push_delivers_the_parents_rows_and_mirrors_their_absence() {
  local case_dir parent remote ssh
  case_dir=$(make_case parent-rows-push)
  parent="$case_dir/home"
  remote="$case_dir/receiver"
  ssh="$case_dir/fake-ssh"
  mkdir -p "$remote/config" "$remote/data" "$remote/state" "$parent/projects"
  ln -s "$case_dir/project" "$parent/projects/project"
  drain_gh "$case_dir" 4 feature/a
  write_live "$parent" st1 "$case_dir/project" "branch=fm/st1"
  printf -- '- fixture - Synthetic remote (host: fixture-host; root: %s; home: %s; scope: fixtures; projects: project; added 2026-12-27)\n' "$ROOT" "$remote" \
    > "$parent/data/secondmates.md"
  cat > "$ssh" <<'SH'
#!/usr/bin/env bash
set -eu
while [ "$#" -gt 0 ]; do
  case "$1" in -o) shift 2 ;; --) shift; break ;; *) exit 90 ;; esac
done
[ "$1" = fixture-host ] && [ "$2" = fm-remote-entrypoint.sh ] && [ "$3" = 1 ] || exit 91
decode() { perl -MMIME::Base64=decode_base64 -e 'print decode_base64($ARGV[0])' "$1"; }
root=$(decode "$4")
args=()
while IFS= read -r -d '' arg; do args+=("$arg"); done < <(decode "$6")
[ "${args[0]}" = fm-remote-inherit.sh ] || exit 93
exec env FM_HOME="$FM_FIXTURE_RECEIVER" FM_INHERITABLE_CONFIG=parent-branch-rows bash "$root/bin/${args[0]}" "${args[@]:1}"
SH
  chmod +x "$ssh"
  push_parent_rows "$parent" "$remote" "$ssh" "$case_dir/fakebin" > "$case_dir/push.out" 2>&1 || fail "the inherit push failed: $(cat "$case_dir/push.out")"
  assert_present "$remote/config/parent-branch-rows" "the parent's branch rows did not reach the remote home"
  assert_equals "fm-parent-branch-rows-v1
generated=1800000000
project=project
unread=remote homes' ships (fixture (no readable cached summary))
row inflight fm/st1 0 st1
head feature/a 0" "$(cat "$remote/config/parent-branch-rows")" "the remote home received something other than the parent's counted rows and its own named gaps"
  # The parent lists no project any more: the copy is mirrored as absence, so the remote home cannot keep reading old rows as current.
  : > "$parent/config/pr-drain-projects"
  push_parent_rows "$parent" "$remote" "$ssh" "$case_dir/fakebin" > "$case_dir/push2.out" 2>&1 || fail "the second inherit push failed: $(cat "$case_dir/push2.out")"
  assert_absent "$remote/config/parent-branch-rows" "a copy the parent no longer publishes stayed on the remote home"
  pass "the inherit push delivers the parent's counted rows to a remote home and mirrors their absence"
}

test_the_copy_for_a_remote_home_leaves_out_the_rows_learned_from_that_home() {
  local case_dir root
  case_dir=$(make_case parent-rows-own)
  root="$case_dir/home"
  drain_gh "$case_dir" 4
  mkdir -p "$root/projects"
  ln -s "$case_dir/project" "$root/projects/project"
  write_live "$root" st1 "$case_dir/project" "branch=fm/st1"
  remote_mate_with_summary "$case_dir" '[{"id":"far-a","kind":"ship","project":"project","yolo":"on","pr":null,"branch":"fm/far-a"}]' 60
  FM_HOME="$root" PATH="$case_dir/fakebin:$PATH" "$ROOT/bin/fm-parent-branch-rows.sh" "$case_dir/for-far" 1800000000 far \
    || fail "the parent could not publish its rows for far"
  # far counts its own ship from its own records; a cached row of it would count again once it lands there.
  assert_equals "fm-parent-branch-rows-v1
generated=1800000000
project=project
row inflight fm/st1 0 st1" "$(cat "$case_dir/for-far")" "the copy for far carried far's own ship, or lost the parent's"
  FM_HOME="$root" PATH="$case_dir/fakebin:$PATH" "$ROOT/bin/fm-parent-branch-rows.sh" "$case_dir/for-other" 1800000000 other \
    || fail "the parent could not publish its rows for another home"
  assert_contains "$(cat "$case_dir/for-other")" "row inflight fm/far-a ? far-a" "the copy for another home lost far's ship"
  pass "the parent's copy for a remote home leaves out the rows it learned from that home and keeps them for every other home"
}

test_only_a_changed_item_other_than_the_parents_rows_owes_a_reread() {
  (
    # shellcheck source=bin/fm-secondmate-nudge-lib.sh
    . "$ROOT/bin/fm-secondmate-nudge-lib.sh"
    ! fm_remote_inherit_changed "pushed: config/parent-branch-rows
unchanged: config/backend" || fail "a new copy of the parent's rows alone owed the remote home a reread"
    ! fm_remote_inherit_changed "removed: config/parent-branch-rows" || fail "removing the parent's rows alone owed a reread"
    fm_remote_inherit_changed "pushed: config/parent-branch-rows
pushed: config/backend" || fail "a changed config item next to the rows owed no reread"
    fm_remote_inherit_changed "removed: config/pr-freeze" || fail "a removed config item owed no reread"
  ) || exit 1
  pass "a push that changes only the parent's branch rows owes the remote home no reread; any other changed item does"
}

test_the_periodic_push_sends_the_rows_to_each_remote_home_and_names_a_failure() {
  local case_dir parent remote ssh rc=0 out
  case_dir=$(make_case parent-rows-periodic)
  parent="$case_dir/home"
  remote="$case_dir/receiver"
  ssh="$case_dir/fake-ssh"
  mkdir -p "$remote/config" "$remote/data" "$remote/state" "$parent/projects"
  ln -s "$case_dir/project" "$parent/projects/project"
  drain_gh "$case_dir" 4
  write_live "$parent" st1 "$case_dir/project" "branch=fm/st1"
  printf -- '- fixture - Synthetic remote (host: fixture-host; root: %s; home: %s; scope: fixtures; projects: project; added 2026-12-27)\n' "$ROOT" "$remote" \
    > "$parent/data/secondmates.md"
  cat > "$ssh" <<'SH'
#!/usr/bin/env bash
set -eu
while [ "$#" -gt 0 ]; do
  case "$1" in -o) shift 2 ;; --) shift; break ;; *) exit 90 ;; esac
done
[ -z "${FM_FIXTURE_DOWN:-}" ] || exit 255
[ "$1" = fixture-host ] && [ "$2" = fm-remote-entrypoint.sh ] && [ "$3" = 1 ] || exit 91
decode() { perl -MMIME::Base64=decode_base64 -e 'print decode_base64($ARGV[0])' "$1"; }
root=$(decode "$4")
args=()
while IFS= read -r -d '' arg; do args+=("$arg"); done < <(decode "$6")
[ "${args[0]}" = fm-remote-inherit.sh ] || exit 93
exec env FM_HOME="$FM_FIXTURE_RECEIVER" FM_INHERITABLE_CONFIG=parent-branch-rows bash "$root/bin/${args[0]}" "${args[@]:1}"
SH
  chmod +x "$ssh"
  out=$(FM_HOME="$parent" FM_ROOT_OVERRIDE="$ROOT" PATH="$case_dir/fakebin:$PATH" FM_FIXTURE_RECEIVER="$remote" FM_SSH_BIN="$ssh" \
    FM_OFFICE_NOW=1800000000 "$ROOT/bin/fm-parent-branch-rows.sh" --push 2>&1) || fail "the periodic push failed: $out"
  assert_contains "$(cat "$remote/config/parent-branch-rows" 2>/dev/null)" "row inflight fm/st1 0 st1" "the periodic push did not deliver the parent's rows"
  assert_absent "$parent/state/.secondmate-nudge-pending/fixture.pending" "a push that changed only the rows owed the remote home a reread"
  out=$(FM_HOME="$parent" FM_ROOT_OVERRIDE="$ROOT" PATH="$case_dir/fakebin:$PATH" FM_FIXTURE_RECEIVER="$remote" FM_SSH_BIN="$ssh" \
    FM_FIXTURE_DOWN=1 FM_OFFICE_NOW=1800000100 "$ROOT/bin/fm-parent-branch-rows.sh" --push 2>&1) || rc=$?
  expect_code 1 "$rc" "a failed periodic push exited as a success: $out"
  assert_contains "$out" "warning: config/parent-branch-rows: not pushed to fixture: " "a failed periodic push did not name the home"
  assert_contains "$(cat "$remote/config/parent-branch-rows")" "generated=1800000000" "a failed periodic push changed the remote home's last copy"
  # The shared captain file rides along with every remote inherit push: a changed copy owes the remote home a reread,
  # and with no reachable session the nudge stays owed for the next convergence. The owed reread the failed push left is
  # cleared and a clean push leaves none, so only the captain file can owe the next one.
  rm -f "$parent/state/.secondmate-nudge-pending/fixture.pending"
  out=$(FM_HOME="$parent" FM_ROOT_OVERRIDE="$ROOT" PATH="$case_dir/fakebin:$PATH" FM_FIXTURE_RECEIVER="$remote" FM_SSH_BIN="$ssh" \
    FM_OFFICE_NOW=1800000160 "$ROOT/bin/fm-parent-branch-rows.sh" --push 2>&1) || fail "a clean periodic push failed: $out"
  assert_absent "$parent/state/.secondmate-nudge-pending/fixture.pending" "a clean rows-only push left a reread owed"
  printf '%s\n' '# Shared captain (main-authoritative; read-only in secondmate homes; must not be edited there; edit it in the main firstmate; marked status)' \
    'A new preference.' > "$parent/data/captain-shared.md"
  out=$(FM_HOME="$parent" FM_ROOT_OVERRIDE="$ROOT" PATH="$case_dir/fakebin:$PATH" FM_FIXTURE_RECEIVER="$remote" FM_SSH_BIN="$ssh" \
    FM_OFFICE_NOW=1800000200 "$ROOT/bin/fm-parent-branch-rows.sh" --push 2>&1) || true
  assert_contains "$out" "pushed: data/captain-shared.md" "the shared captain file did not ride along: $out"
  assert_contains "$(cat "$parent/state/.secondmate-nudge-pending/fixture.pending" 2>/dev/null)" "owed=1" \
    "a push that changed the shared captain file left no owed reread"
  pass "the periodic push sends the parent's rows to each remote home, a failed one is named and leaves the last copy, and another changed item stays owed a reread"
}

test_branch_cap_cli_says_when_it_does_not_apply_or_cannot_read() {
  local case_dir home out
  case_dir=$(make_case branch-cap-cli)
  home="$case_dir/home"
  assert_equals "not-applicable project (not in config/pr-drain-projects)" "$(FM_HOME="$home" "$ROOT/bin/fm-branch-cap.sh" "$case_dir/project")" \
    "a project the drain does not list got a branch cap"
  drain_gh "$case_dir" fail
  out=$(FM_HOME="$home" PATH="$case_dir/fakebin:$PATH" "$ROOT/bin/fm-branch-cap.sh" "$case_dir/project")
  assert_equals "branches o/r 0/16 open=unread parked=0 in_flight=0 unread: open PRs of o/r (GitHub unreadable: HTTP 502)" "$out" \
    "an unreadable GitHub was counted as zero without being named"
  printf 'project\nproject\n' > "$home/config/pr-drain-projects"
  out=$(FM_HOME="$home" PATH="$case_dir/fakebin:$PATH" "$ROOT/bin/fm-branch-cap.sh" "$case_dir/project")
  assert_contains "$out" "unknown project $home/config/pr-drain-projects is unreadable" "a malformed drain list was not named"
  pass "the branch-cap command says not-applicable off the drain list, names an unreadable source, and reports an unreadable list"
}

# --- stream reservation (config/branch-stream-reserve) --------------------------

# A brief's `Stream: <name>` line marks stream work; a record's own branch is fm/<id>.
stream_brief() {  # <home> <id> <value>
  write_brief "$1" "$2"
  printf 'Stream: %s\n' "$3" >> "$1/data/$2/brief.md"
}
stream_ship() {  # <home> <project-dir> <id> <stream-value>
  stream_brief "$1" "$3" "$4"
  write_live "$1" "$3" "$2" "branch=fm/$3"
}
reserve() {  # <case-dir> <reserved-places>
  printf '%s %s\n' "$(basename "$1/project")" "$2" > "$1/home/config/branch-stream-reserve"
}

test_stream_reserve_holds_a_non_stream_ship_but_admits_a_stream_ship_under_the_cap() {
  local case_dir home out rc=0 before worktrees
  case_dir=$(make_case stream-reserve task-n task-r task-s task-t)
  home="$case_dir/home"
  drain_gh "$case_dir" 9
  reserve "$case_dir" 4
  stream_brief "$home" task-s "One Ring"
  stream_brief "$home" task-t "Wolverine"
  branch_ships "$home" "$case_dir/project" live 2 "branch=fm/{id}"
  stream_ship "$home" "$case_dir/project" st1 FSM
  # 12 working branches, 11 of them non-stream: the 12th non-stream place is the last one.
  out=$(spawn_ship "$case_dir" task-n) || rc=$?
  expect_code 0 "$rc" "a non-stream ship at 11 non-stream of 12 was refused: $out"
  assert_contains "$out" "spawned task-n" "a non-stream ship under the non-stream limit did not launch"
  assert_not_contains "$out" "deferred" "a non-stream ship under the limit was deferred: $out"
  before=$(call_count "$case_dir")
  worktrees=$(worktree_list "$case_dir")
  rc=0
  out=$(spawn_ship "$case_dir" task-r "$case_dir/unused") || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "a non-stream ship at 12 non-stream was not deferred: $out"
  assert_contains "$out" "deferred: project project has 12 non-stream working branches (1 stream; 13 of 16 counted), at or above its non-stream limit of 12 (cap 16 less 4 places reserved for stream work in $home/config/branch-stream-reserve): task task-r is not stream work and was not launched and its backlog item stays queued" \
    "the reservation deferral did not name the stream and non-stream counts and the reservation"
  assert_nothing_created "$case_dir" "$home" task-r "$before" "$worktrees"
  # A stream ship (One Ring is the renamed Deal Modeller) starts whenever the total is under the cap.
  rc=0
  out=$(spawn_ship "$case_dir" task-s) || rc=$?
  expect_code 0 "$rc" "a stream ship under the cap was refused: $out"
  assert_contains "$out" "spawned task-s" "a stream ship under the cap did not launch"
  assert_contains "$out" "branch-cap: task task-s is stream work (Deal Modeller)" "the stream ship was not logged under its renamed stream"
  # The reservation adds no place: at 16 of 16 a stream ship is deferred by the ordinary cap line.
  stream_ship "$home" "$case_dir/project" st2 AI
  stream_ship "$home" "$case_dir/project" st3 Auth0
  before=$(call_count "$case_dir")
  worktrees=$(worktree_list "$case_dir")
  rc=0
  out=$(spawn_ship "$case_dir" task-t "$case_dir/unused") || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "a stream ship at 16 of 16 was not deferred: $out"
  assert_contains "$out" "deferred: project project has 16 working branches, at or above its cap of 16" "the reservation let a stream ship past the cap"
  assert_nothing_created "$case_dir" "$home" task-t "$before" "$worktrees"
  pass "a reservation holds a non-stream ship at the non-stream limit, admits a stream ship below the cap, and adds no place"
}

test_stream_reserve_reads_streams_from_open_pr_heads_other_homes_and_none() {
  local case_dir home mate mate_project out rc=0
  case_dir=$(make_case stream-heads task-n task-r)
  home="$case_dir/home"
  mate="$case_dir/mate"
  drain_gh "$case_dir" 10 fm/pr-st fm/pr-fb
  reserve "$case_dir" 4
  # An open PR's head maps to its task through a record's branch=; a head with no record maps through the name after its prefix.
  stream_brief "$home" pr-st Auth0
  write_live "$home" pr-st "$case_dir/project" "branch=fm/pr-st" "pr=https://github.com/o/r/pull/1"
  stream_brief "$home" pr-fb AI
  # Stream: none (any case) is not stream work; neither is a task with no brief line.
  stream_ship "$home" "$case_dir/project" nn1 NONE
  stream_ship "$home" "$case_dir/project" nn2 none
  write_live "$home" nobrief "$case_dir/project" "branch=fm/nobrief"
  # A ship in another local home is read from that home's own brief.
  make_home "$mate"
  mate_project="$mate/projects/project"
  git clone -q "$(git -C "$case_dir/project" remote get-url origin)" "$mate_project"
  git -C "$mate_project" config "url.$(git -C "$mate_project" remote get-url origin).insteadOf" git@github.com:o/r.git
  git -C "$mate_project" remote set-url origin git@github.com:o/r.git
  printf '%s\n' schema=fm-secondmate-parent.v1 route=local "parent_home=$home" > "$mate/.fm-secondmate-parent"
  printf -- '- mate - a local mate (home: %s; scope: project work; projects: project; added 2026-09-01)\n' "$mate" \
    > "$home/data/secondmates.md"
  stream_ship "$mate" "$mate_project" mate-st Sourced-deals
  out=$(FM_HOME="$home" PATH="$case_dir/fakebin:$PATH" "$ROOT/bin/fm-branch-cap.sh" "$case_dir/project" 2>&1)
  assert_equals "branches o/r 14/16 open=10 parked=0 in_flight=4 stream=3 nonstream=11 reserve=4" "$out" \
    "the count did not split into stream (head mapped by record, head mapped by prefix, ship in another home) and non-stream (none, none, no brief, 8 unmapped PRs)"
  # 11 non-stream: one place left for a non-stream ship, then none.
  out=$(spawn_ship "$case_dir" task-n) || fail "a non-stream ship at 11 non-stream of 12 was refused: $out"
  assert_contains "$out" "spawned task-n" "a non-stream ship at 11 non-stream did not launch"
  out=$(spawn_ship "$case_dir" task-r "$case_dir/unused") || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "a non-stream ship at 12 non-stream was not deferred: $out"
  assert_contains "$out" "12 non-stream working branches (3 stream; 15 of 16 counted)" "the deferral miscounted the split"
  pass "stream marks come from an open PR's record, its branch-name fallback and each home's brief; none and no line count as non-stream"
}

test_stream_reserve_holds_exempt_classes_but_never_a_scout_or_a_hotfix() {
  local case_dir home out rc=0 before worktrees
  case_dir=$(make_case stream-exempt task-x task-y task-s task-h)
  home="$case_dir/home"
  drain_gh "$case_dir" 9
  reserve "$case_dir" 4
  branch_ships "$home" "$case_dir/project" live 3 "branch=fm/{id}"
  printf 'PR drain: sdlc-fix\n' >> "$home/data/task-x/brief.md"
  printf 'PR drain: sdlc-fix\nStream: FSM\n' >> "$home/data/task-y/brief.md"
  before=$(call_count "$case_dir")
  worktrees=$(worktree_list "$case_dir")
  out=$(spawn_ship "$case_dir" task-x "$case_dir/unused") || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "a non-stream exempt-class ship at 12 non-stream was not deferred: $out"
  assert_contains "$out" "non-stream limit of 12" "the exempt-class deferral did not name the reservation"
  assert_nothing_created "$case_dir" "$home" task-x "$before" "$worktrees"
  rc=0
  out=$(spawn_ship "$case_dir" task-y) || rc=$?
  expect_code 0 "$rc" "a stream exempt-class ship under the cap was refused: $out"
  assert_contains "$out" "branch-cap: exempt (sdlc-fix) at 12 of 16" "the stream exempt-class ship lost its exempt line"
  rc=0
  out=$(run_spawn "$case_dir" "$home" "$(new_worktree "$case_dir" task-s)" task-s "$case_dir/project" --scout) || rc=$?
  expect_code 0 "$rc" "a scout was held by the reservation: $out"
  rc=0
  printf '\n# Setup\nYou are in a disposable git worktree of project, at a detached HEAD on a clean copy of its base branch.\nBase branch: main\n' >> "$home/data/task-h/brief.md"
  out=$(run_spawn "$case_dir" "$home" "$(new_worktree "$case_dir" task-h)" task-h "$case_dir/project" \
    --mode no-mistakes --yolo off --base-branch main) || rc=$?
  expect_code 0 "$rc" "a production hotfix was held by the reservation: $out"
  pass "a reservation also holds a non-stream exempt-class ship, and never holds a stream ship, a scout or a hotfix"
}

test_stream_reserve_exempts_qualified_security_and_production_outage_only() {
  local case_dir home out rc=0 before worktrees id reader
  case_dir=$(make_case stream-urgent sec-ok sec-low cve-ok outage lee-x gate-s outage-full)
  home="$case_dir/home"
  drain_gh "$case_dir" 9
  reserve "$case_dir" 4
  reader="$case_dir/linear-reader"
  cat > "$reader" <<'STUB'
#!/usr/bin/env bash
printf %s "$FAKE_LINEAR_JSON"
STUB
  chmod +x "$reader"
  export FM_PR_DRAIN_LINEAR_READER="$reader"
  branch_ships "$home" "$case_dir/project" live 3 "branch=fm/{id}"
  for id in sec-ok sec-low cve-ok; do
    printf '> Quoted from Linear PC-5174 (read-only, verbatim). Stub.\n' >> "$home/data/$id/brief.md"
  done
  printf 'PR drain: security\n' >> "$home/data/sec-ok/brief.md"
  printf 'PR drain: security\n' >> "$home/data/sec-low/brief.md"
  printf 'PR drain: cve\n' >> "$home/data/cve-ok/brief.md"
  printf 'PR drain: production-outage\n' >> "$home/data/outage/brief.md"
  sed -i "s|^Run the project's heavy suite.*|Lee (main chat, 2026-11-16T18:19:06Z): \"build it\"|" "$home/data/lee-x/brief.md"
  printf 'PR drain: lee-explicit\n' >> "$home/data/lee-x/brief.md"
  printf 'PR drain: gate-speed\n' >> "$home/data/gate-s/brief.md"
  # 12 non-stream branches: the reservation holds every non-stream ship from here.
  out=$(FAKE_LINEAR_JSON='{"priority": 1, "labels": ["security"]}' spawn_ship "$case_dir" sec-ok) || rc=$?
  expect_code 0 "$rc" "a qualified security ship was held by the reservation: $out"
  assert_contains "$out" "branch-cap: task sec-ok passes the stream reservation (security fix, high or critical)" "the security pass line is missing"
  rc=0
  out=$(FAKE_LINEAR_JSON='{"priority": 1, "labels": ["security"]}' spawn_ship "$case_dir" cve-ok) || rc=$?
  expect_code 0 "$rc" "a qualified cve ship was held by the reservation: $out"
  assert_contains "$out" "passes the stream reservation (cve fix, high or critical)" "the cve pass line is missing"
  rc=0
  out=$(spawn_ship "$case_dir" outage) || rc=$?
  expect_code 0 "$rc" "a production-outage ship was held by the reservation: $out"
  assert_contains "$out" "branch-cap: task outage passes the stream reservation (production-outage)" "the outage pass line is missing"
  before=$(call_count "$case_dir")
  worktrees=$(worktree_list "$case_dir")
  for id in sec-low lee-x gate-s; do
    rc=0
    out=$(FAKE_LINEAR_JSON='{"priority": 3, "labels": ["security"]}' spawn_ship "$case_dir" "$id" "$case_dir/unused") || rc=$?
    expect_code "$DEFER_EXIT" "$rc" "$id was not held by the reservation: $out"
    assert_contains "$out" "non-stream limit of 12" "$id deferral did not name the reservation"
    assert_nothing_created "$case_dir" "$home" "$id" "$before" "$worktrees"
  done
  # The reservation lifts no cap: at 16 of 16 a production-outage ship still defers on the full cap.
  stream_ship "$home" "$case_dir/project" st1 FSM
  stream_ship "$home" "$case_dir/project" st2 AI
  printf 'PR drain: production-outage\n' >> "$home/data/outage-full/brief.md"
  rc=0
  out=$(spawn_ship "$case_dir" outage-full "$case_dir/unused") || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "a production-outage ship at the full cap was not deferred: $out"
  assert_contains "$out" "at or above its cap of 16" "the full cap did not hold the outage ship"
  pass "a reservation lets a qualified security or cve fix and a production-outage ship pass, holds every other class, and adds no place"
}

test_stream_reserve_never_holds_a_ship_resuming_a_counted_branch() {
  local case_dir home out rc=0
  case_dir=$(make_case stream-resume task-n)
  home="$case_dir/home"
  drain_gh "$case_dir" 9
  reserve "$case_dir" 4
  branch_ships "$home" "$case_dir/project" live 3 "branch=fm/{id}"
  # The new ship's own branch (fm/task-n) is already a counted parked branch, so it adds no place.
  write_live "$home" parked-n "$case_dir/project" "ready_branch=fm/task-n"
  out=$(spawn_ship "$case_dir" task-n) || rc=$?
  expect_code 0 "$rc" "a non-stream ship resuming a counted branch was held at the non-stream limit: $out"
  assert_contains "$out" "spawned task-n" "a ship resuming a counted branch did not launch"
  pass "a ship resuming an already counted branch adds no place, so the reservation never holds it"
}

test_stream_reserve_warns_and_launches_when_a_source_is_unreadable() {
  local case_dir home out rc=0 stamp
  case_dir=$(make_case stream-unread task-n task-m task-k task-j)
  home="$case_dir/home"
  drain_gh "$case_dir" 9
  reserve "$case_dir" 4
  branch_ships "$home" "$case_dir/project" live 3 "branch=fm/{id}"
  # A brief that exists and cannot be read leaves that branch's mark unknown. It never holds a ship alone: with 12
  # readable non-stream branches the limit is already reached, so the ship is held and the line names the brief.
  stream_ship "$home" "$case_dir/project" st1 FSM
  if [ "$(id -u)" != 0 ]; then
    chmod 000 "$home/data/st1/brief.md"
    out=$(spawn_ship "$case_dir" task-j "$case_dir/unused") || rc=$?
    expect_code "$DEFER_EXIT" "$rc" "12 readable non-stream branches and an unreadable brief did not hold a non-stream ship: $out"
    assert_contains "$out" "stream marks not read: brief $home/data/st1/brief.md cannot be read" "the held ship did not name the unreadable brief"
    # With one fewer open PR the unknown mark decides: warn by name and launch.
    stamp=$(date -u +%Y-%m-%dT%H:%M:%SZ)
    python3 -I -c 'import json, sys
json.dump([{"createdAt": sys.argv[1]} for _ in range(8)], sys.stdout)' "$stamp" > "$case_dir/open.json"
    rc=0
    out=$(spawn_ship "$case_dir" task-n) || rc=$?
    chmod 644 "$home/data/st1/brief.md"
    expect_code 0 "$rc" "an unreadable brief refused a non-stream ship that the readable branches do not hold: $out"
    assert_contains "$out" "warning: branch-stream reserve for project project is unknown: brief $home/data/st1/brief.md cannot be read; 12 non-stream working branches counted, 1 of them with an unknown stream mark; launching task task-n anyway" \
      "the unreadable brief was not named"
    assert_contains "$out" "spawned task-n" "an unreadable brief stopped the launch"
  fi
  # A malformed declaration is the captain's reservation unknown: warn by name and launch.
  printf 'project four\n' > "$home/config/branch-stream-reserve"
  rc=0
  out=$(spawn_ship "$case_dir" task-m) || rc=$?
  expect_code 0 "$rc" "a malformed reservation refused a ship: $out"
  assert_contains "$out" "warning: branch-stream reserve for project project is unknown: $home/config/branch-stream-reserve line 1 gives project a reserved place count that is not a positive integer; launching task task-m anyway" \
    "the malformed declaration was not named"
  # Recovery: the same entry point with a valid declaration reads the real counts again. Nothing is kept from the
  # failed reads, and the missing marks were never taken as stream (13 of the 14 counted branches are non-stream).
  reserve "$case_dir" 4
  rc=0
  out=$(spawn_ship "$case_dir" task-k "$case_dir/unused") || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "a valid declaration after the failed reads did not hold a non-stream ship: $out"
  assert_contains "$out" "non-stream limit of 12" "the valid declaration was not applied after the failed reads"
  pass "an unreadable brief or reservation file warns by name and launches unless the readable branches already hold the ship, and a valid one applies again"
}

test_stream_reserve_counts_a_remote_homes_ship_as_unknown_not_as_stream() {
  local case_dir home out rc=0
  case_dir=$(make_case stream-remote task-n task-r)
  home="$case_dir/home"
  drain_gh "$case_dir" 8
  reserve "$case_dir" 4
  branch_ships "$home" "$case_dir/project" live 3 "branch=fm/{id}"
  remote_mate_with_summary "$case_dir" \
    '[{"id":"far-a","kind":"ship","project":"project","yolo":"on","pr":null,"branch":"fm/far-a"},
      {"id":"far-b","kind":"ship","project":"project","yolo":"on","pr":null,"parked":true,"branch":"fm/far-b"}]' 60
  out=$(FM_HOME="$home" PATH="$case_dir/fakebin:$PATH" "$ROOT/bin/fm-branch-cap.sh" "$case_dir/project" 2>&1)
  assert_equals "branches o/r 13/16 open=8 parked=1 in_flight=4 stream=0+ nonstream=13 reserve=4" "$out" \
    "a remote home's ships were not marked as an unknown stream count"
  # 11 readable non-stream branches and two unknown: the unknowns alone never hold a ship.
  out=$(spawn_ship "$case_dir" task-n) || rc=$?
  expect_code 0 "$rc" "remote ships with unknown marks held a non-stream ship: $out"
  assert_contains "$out" "remote homes' ships whose briefs this machine cannot read (far-a on far, far-b on far); 13 non-stream working branches counted, 2 of them with an unknown stream mark; launching task task-n anyway" \
    "the remote ships were not named in the warning"
  # Another readable non-stream branch makes 12: now they are held.
  write_live "$home" live-z "$case_dir/project" "branch=fm/live-z"
  rc=0
  out=$(spawn_ship "$case_dir" task-r "$case_dir/unused") || rc=$?
  expect_code "$DEFER_EXIT" "$rc" "12 readable non-stream branches did not hold a non-stream ship beside remote ships: $out"
  assert_contains "$out" "stream marks not read: remote homes' ships whose briefs this machine cannot read" "the deferral did not name the unread remote ships"
  pass "a remote home's ship counts as non-stream but unknown: it never holds a ship alone, and is named when it decides"
}

test_stream_reserve_counts_a_remote_homes_open_pr_as_unknown_not_as_non_stream() {
  local case_dir home out rc=0
  case_dir=$(make_case stream-remote-pr task-n)
  home="$case_dir/home"
  drain_gh "$case_dir" 9 fm/far-pr
  reserve "$case_dir" 4
  branch_ships "$home" "$case_dir/project" live 3 "branch=fm/{id}"
  remote_mate_with_summary "$case_dir" \
    '[{"id":"far-pr","kind":"ship","project":"project","yolo":"on","pr":"https://github.com/o/r/pull/9","branch":"fm/far-pr"}]' 60
  # 11 readable non-stream branches and one open PR from a remote ship: its mark is unknown, so it never holds a ship alone.
  out=$(FM_HOME="$home" PATH="$case_dir/fakebin:$PATH" "$ROOT/bin/fm-branch-cap.sh" "$case_dir/project" 2>&1)
  assert_equals "branches o/r 12/16 open=9 parked=0 in_flight=3 stream=0+ nonstream=12 reserve=4" "$out" \
    "a remote home's open PR was not marked as an unknown stream count"
  out=$(spawn_ship "$case_dir" task-n) || rc=$?
  expect_code 0 "$rc" "a remote home's open PR with an unknown mark held a non-stream ship: $out"
  assert_contains "$out" "(far-pr on far); 12 non-stream working branches counted, 1 of them with an unknown stream mark; launching task task-n anyway" \
    "the remote ship's open PR was not named in the warning"
  pass "a remote home's ship with an open PR counts as non-stream but unknown, as it does in flight"
}

test_branch_cap_cli_shows_the_stream_split_only_with_a_reservation() {
  local case_dir home out
  case_dir=$(make_case stream-cli)
  home="$case_dir/home"
  drain_gh "$case_dir" 2
  stream_ship "$home" "$case_dir/project" st1 Localisation
  write_live "$home" plain1 "$case_dir/project" "branch=fm/plain1"
  out=$(FM_HOME="$home" PATH="$case_dir/fakebin:$PATH" "$ROOT/bin/fm-branch-cap.sh" "$case_dir/project" 2>&1)
  assert_equals "branches o/r 4/16 open=2 parked=0 in_flight=2" "$out" "a project with no reservation changed its count line"
  reserve "$case_dir" 4
  out=$(FM_HOME="$home" PATH="$case_dir/fakebin:$PATH" "$ROOT/bin/fm-branch-cap.sh" --rows "$case_dir/project" 2>&1)
  assert_equals "branches o/r 4/16 open=2 parked=0 in_flight=2 stream=1 nonstream=3 reserve=4
row inflight fm/plain1 plain1
row inflight fm/st1 st1
rows-end" "$out" "a reserved project did not append its stream split and reservation"
  pass "fm-branch-cap.sh adds the stream split and reservation only for a project with a reservation"
}

test_undeclared_capacity_keeps_dispatch_uncapped
test_available_capacity_admits_the_worker
test_exhausted_capacity_defers_without_leaving_anything_behind
test_spaced_project_name_is_declared
test_hash_prefixed_project_name_is_declared
test_symlinked_home_counts_each_worker_once
test_release_frees_a_place
test_ready_branch_frees_a_place
test_restart_does_not_count_its_own_record
test_occupancy_counts_only_this_projects_workers
test_capacity_is_shared_by_every_local_home
test_unreadable_holders_refuse_admission
test_concurrent_spawns_cannot_both_take_the_last_place
test_failed_spawn_after_admission_holds_no_place
test_deferred_brief_retries_past_the_age_limit
test_landing_lag_deferred_brief_retries_past_the_age_limit
test_launched_deferred_brief_is_checked_again
test_unreadable_declaration_refuses_every_spawn
test_batch_reports_a_deferred_pair
test_orca_spawn_is_admitted_under_the_shared_project_lock
test_unregistered_landing_lag_keeps_dispatch_unchanged
test_lagging_landing_defers_without_leaving_anything_behind
test_landing_within_its_lag_admits_the_worker
test_unknown_ready_age_warns_once_and_admits
test_landing_exempt_spawn_is_admitted
test_landing_lag_reads_every_local_home
test_malformed_landing_lag_refuses_the_spawn
test_yolo_off_ready_pr_does_not_hold_a_spawn
test_captain_held_ready_pr_does_not_hold_a_spawn
test_blocked_ready_pr_does_not_hold_a_spawn
test_unreadable_backlog_does_not_hide_a_known_lag
test_timed_out_backlog_read_lets_the_spawn_launch
test_batch_reports_a_landing_lag_deferral
test_office_spawns_inside_its_record
test_non_office_spawn_records_no_office
test_office_refuses_spawns_outside_its_record
test_office_wip_defers_without_leaving_anything_behind
test_office_landing_task_frees_a_place
test_office_parked_ready_branch_frees_a_place
test_office_landing_keeps_project_capacity_and_landing_lag
test_lane_capacity_gate_is_opt_in
test_lane_capacity_gate_defers_without_leaving_anything_behind
test_lane_capacity_gate_refuses_an_unreadable_opt_in
test_pr_drain_starts_a_ship_without_a_class
test_pr_drain_admits_every_class_and_landing_job
test_spawn_writes_the_no_pr_order_from_the_brief
test_pr_drain_lee_explicit_needs_the_quoted_word
test_pr_drain_security_needs_a_qualifying_linear_item
test_unqualified_drain_class_keeps_the_freeze_and_no_pr_gate
test_pr_drain_cve_needs_the_same_linear_proof_as_security
test_pr_drain_security_out_of_drain_launches
test_pr_drain_unknown_or_off_launches
test_ci_slots_never_hold_a_ship_start
test_ci_slots_count_ignores_local_hold_records
test_ci_slots_count_a_pr_no_local_record_owns
test_ci_slots_count_ignores_remote_hold_rows
test_landing_lag_reads_a_remote_homes_ready_pr_from_its_cached_summary
test_ready_branch_list_shows_parked_branches_only
test_the_capacity_lib_reads_remote_ships_when_sourced_alone
test_the_capacity_lib_says_so_when_its_dependencies_are_missing
test_branch_cap_admits_a_ship_under_the_cap_and_defers_at_it
test_branch_cap_rows_name_who_holds_each_branch
test_branch_cap_holds_an_exempt_ship_but_never_a_relaunch_a_scout_or_another_project
test_branch_cap_never_holds_a_production_hotfix_ship
test_branch_cap_admits_ships_declaring_an_exempt_drain_class
test_branch_cap_holds_an_unqualified_security_or_cve_ship_whatever_the_drain_state
test_branch_cap_names_every_unreadable_source_and_never_counts_it_as_zero
test_branch_cap_counts_every_local_home_and_the_remote_homes_cached_summaries
test_branch_cap_counts_a_branch_once_when_its_ship_already_has_an_open_pr
test_branch_cap_admits_a_ship_resuming_a_branch_already_counted
test_branch_cap_reports_the_same_total_from_every_home_that_can_see_the_fleet
test_a_remote_home_counts_the_parent_fleets_published_rows_once
test_a_remote_home_never_reads_a_stale_missing_or_unusable_parent_copy_as_empty
test_the_parent_publishes_the_rows_a_remote_home_reads_and_the_two_homes_agree
test_the_parent_publishes_nothing_for_a_project_the_drain_does_not_list_and_says_so_for_an_unreadable_one
test_the_inherit_push_delivers_the_parents_rows_and_mirrors_their_absence
test_the_copy_for_a_remote_home_leaves_out_the_rows_learned_from_that_home
test_only_a_changed_item_other_than_the_parents_rows_owes_a_reread
test_the_periodic_push_sends_the_rows_to_each_remote_home_and_names_a_failure
test_branch_cap_cli_says_when_it_does_not_apply_or_cannot_read
test_stream_reserve_holds_a_non_stream_ship_but_admits_a_stream_ship_under_the_cap
test_stream_reserve_reads_streams_from_open_pr_heads_other_homes_and_none
test_stream_reserve_holds_exempt_classes_but_never_a_scout_or_a_hotfix
test_stream_reserve_exempts_qualified_security_and_production_outage_only
test_stream_reserve_never_holds_a_ship_resuming_a_counted_branch
test_stream_reserve_warns_and_launches_when_a_source_is_unreadable
test_stream_reserve_counts_a_remote_homes_ship_as_unknown_not_as_stream
test_stream_reserve_counts_a_remote_homes_open_pr_as_unknown_not_as_non_stream
test_branch_cap_cli_shows_the_stream_split_only_with_a_reservation
