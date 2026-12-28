#!/usr/bin/env bash
# fm-project-capacity-lib.sh - how many workers a project admits at once on this
# machine, whether a fresh worker spawn still fits, and whether the project's
# landing lags too far behind to start another ship.
#
# A project can depend on a machine-local resource that only a few workers can
# use at the same time: a heavy test suite, a local editor stack, a device.
# Firstmate cannot see which part of a worker's life touches that resource, so
# the captain declares how many workers the project admits on this machine, and
# bin/fm-spawn.sh defers a fresh worker beyond that number instead of launching
# it only to spend full-context turns retrying the resource. A deferred task
# keeps its queued backlog item and is dispatched again when a place frees.
# Without a declaration nothing changes and dispatch stays uncapped
# (AGENTS.md section 7).
#
# This file is the single owner of the declaration format, of what holds a
# place, and of the admission verdict. docs/configuration/capacity.md "Project capacity"
# is the operator reference, and bin/fm-spawn.sh owns where the check runs.
#
# Declaration: config/project-capacity in the local root Firstmate home (the home
# bin/fm-wake-lib.sh's fm_firstmate_root_home resolves), so every home on this
# machine reads the same number for the same machine's resources. One line per
# project:
#   <project-name> <capacity>
# <project-name> is the project's registered name, which is the basename of its
# clone directory, and <capacity> is a positive integer of at most six digits.
# The capacity is the last whitespace-separated field, so the name before it may
# contain spaces. Blank lines are ignored. A line is a comment when it is `#`,
# when `#` is followed by whitespace, or when it starts with `#` and its last
# field is not an integer. A project whose name begins with `#` is declared by
# writing that `#` immediately against the rest of the name and ending the line
# with the capacity, for example `#repo 2`. A name that is `#`, or that begins
# with `#` followed by a space, is the same spelling as a comment and cannot be
# declared. Any other shape, a project named twice, or an unreadable file makes
# the whole declaration unreadable, and bin/fm-spawn.sh then refuses every fresh
# ship or scout spawn from this machine's homes rather than guessing which limit
# was meant.
#
# Occupancy: a place is held by every task record, in any local Firstmate home on
# this machine (fm_local_firstmate_state_dirs in bin/fm-wake-lib.sh), that
#   - is not a secondmate, which is a persistent home rather than a worker,
#   - names the same project identity, meaning its project resolves to the same
#     shared project lock path (fm_treehouse_project_lock_path), which is keyed
#     by the project's resolved origin, so workers in any clone of that origin
#     are counted, and
#   - has no recorded PR handoff: the pr= line bin/fm-pr-check.sh records when a
#     worker's PR is ready, after which the worker waits on review or merge and
#     no longer uses local resources, or the ready_branch= line
#     bin/fm-ready-branch.sh records when the worker parked a pushed, verified
#     branch with no PR because the CI slots gate held its opening.
# A place therefore frees when a PR-based ship records its ready PR or ready branch, or when any
# task is cleaned up and its record removed. A local-only ship and a scout have
# no recorded handoff and hold their place until cleanup. A worker that is
# steered back into work after its PR handoff is not counted again.
# The declaration is matched by the spawning clone's directory name, so clones
# of one origin share the cap only when they use that same directory name. A
# clone of that origin under a different directory name finds no declaration
# and is not capped, though its workers still count as holders for a
# same-origin clone that is capped.
# A record whose project directory no longer exists cannot be matched and holds
# no place. Remote homes never hold a place, because their workers run on another
# machine.
#
# Race safety: bin/fm-spawn.sh evaluates admission while holding the shared
# project lock and keeps holding it until the new task record is published, so
# two concurrent spawns for one project can never both publish from the same
# count. A spawn on an uncapped project can still publish a holder for a capped
# same-origin clone, so every backend takes that lock whenever the declaration
# caps any project; Orca, which otherwise never takes it, is included. Freeing a
# place needs no lock, because removing a record or adding pr= only ever lowers
# the count.
#
# Landing lag: a project registered with landing-lag=<hours> in the spawning
# home's data/projects.md (bin/fm-project-mode.sh owns the token) starts no new
# ship while its oldest ready PR has waited more than that many hours to land.
# A ready PR is a task record of the same project identity, found by the same
# local-homes walk as occupancy above, that carries pr=; its age is now minus
# the pr_at=<epoch> bin/fm-pr-check.sh records when that PR is first recorded.
# Only a ready PR that can land counts. One is left out when its task's
# recorded yolo is not on, because it waits for the captain's merge word by
# definition, or when the task's row in its own home's backlog is held for the
# captain (bin/fm-captain-hold.sh) or has an unresolved blocked-by dependency.
# bin/fm-spawn.sh owns the verdict and the exemptions: a relaunch, a scout, a
# secondmate, and a ship spawned with --landing-exempt (a fix or landing work)
# are never held. A project with no landing-lag token is never held.
# Unlike occupancy, a signal that cannot be read never holds a spawn: when the
# local homes or a record cannot be read, the spawn goes ahead with one warning
# line. A ready PR whose wait is unknown, because it has no pr_at= (one
# recorded before ready times existed) or because its home's backlog or its
# backlog row cannot be read, also lets the spawn go ahead with one warning
# line, unless a PR whose age is known already exceeds the lag, since the
# oldest PR is at least that old. A home that keeps no backlog holds no PR back.
# A registered value that is not a whole number of hours still refuses the
# spawn, like an unreadable capacity declaration.
# Known limit, by the captain's decision until firstmate has a signal for it:
# a paused landing is not read. A PR another home holds counts unless it carries
# HELD_LABEL (bin/fm-pr-drain.py). A merged PR also counts until its task is cleaned up.
# Remote homes count through their cached summaries (Remote homes, below).
#
# Branch cap: a project the drain applies to (config/pr-drain-projects, PropertyCompass2 in
# practice) starts no new ship while its working branches are at or above twice the PR cap
# (Lee, main chat, 2026-12-06T13:55:34Z: "Branches with no slot to create a PR exhibit the same issues that too
# many open PRs does - too many changes away from staging head. Limit the number of working branches on PC2 to
# 2X the available PR slots - ~16."). fm_project_branch_prs and fm_project_branch_records count three parts and sum them: the project
# repository's open PRs (bin/fm-pr-drain.py branch-prs, which also owns the cap, branch-cap, as 2 x the PR cap
# THRESHOLD, so the cap follows the PR cap), the parked branches (a task record with ready_branch= and no pr=),
# and the ships in flight (a ship record with neither pr= nor ready_branch=), over the same local-homes walk as
# occupancy above plus the remote homes' cached summaries (Remote homes, below). Each branch counts once, by
# its branch name: a task record with pr= is already an open PR, and so is a record (or remote ship) whose
# branch is the head of an open PR before its record says so, or one that another record already counted;
# a scout and a secondmate hold no branch. A home whose parent is on another machine (route=remote) cannot
# read the parent's tree, so it counts the parent's published rows instead (config/parent-branch-rows, written by
# bin/fm-parent-branch-rows.sh and pushed by bin/fm-remote-inherit-push.sh; fm_parent_branch_rows_read), and names
# the parent fleet's branches as unread when that copy is missing, stale or unusable instead of passing its own
# tree off as the fleet.
# bin/fm-spawn.sh owns the verdict and the exemptions: a relaunch, a scout, a secondmate, a production hotfix ship
# (--base-branch main, the hotfix and emergency lanes, which add no drift from staging; Lee, main chat,
# 2026-12-06T20:18:21Z: "We cannot have a hotfix take seven hours. ... it has to be able to be done in about less
# than 30 minutes") and every project the drain does not list are never held (a --landing-exempt ship still
# adds a branch, so it is held), and a held fresh ship exits 75
# with its item still queued. A source that cannot be read (GitHub, the local task records, a remote home's
# summary) never reads as zero: it is named on one warning line and the spawn goes ahead, like landing lag,
# unless the parts that were read already reach the cap, since the real count is at least that high.
# bin/fm-branch-cap.sh prints the same count on demand, and bin/fm-fleet-alarm.py announces it at the cap.
#
# CI slots: config/ci-slots in the spawning home's own config/ (inherited from
# the primary by bin/fm-config-inherit-lib.sh, so every dispatching home reads
# the same file) holds one `<project-name> <slots>` line per project, in the
# same format as project-capacity, where <slots> (S) is the total concurrent
# gate and admission slots across every host. They never hold a ship start
# (Lee, 2026-11-21T20:15:32Z): bin/fm-spawn.sh reads neither S nor any
# open-PR cap (only the branch cap above holds a ship), and a ship builds to a finished branch whatever the queue. No cap on open
# PRs exists (Lee, main chat, 2026-11-24T07:55:24Z: "I don't want you limiting the
# number of slots or anything like that. We need to keep pressing."), so the worker's
# pre-PR step, `bin/fm-pr-drain.py gate`, holds for a task no-PR order, a PR freeze or (PR drain on, class not exempt) the drain, never for an open-PR count. The GitHub label
# HELD_LABEL is the one hold record the drain and CI-slot counts read (bin/fm-pr-drain.py owns the count, from
# GitHub alone, so every home on every machine counts the same PRs); a home holding a PR for the captain's merge
# word sets it, automatic labelling is FLEET-635, and docs/configuration/projects-and-forges.md owns the rule.
# bin/fm-project-mode.sh --ci-slots reads S back; bin/fm-fleet-alarm.py announces P > S.
#
# PR drain projects: config/pr-drain-projects (one project name per line, same config
# directory and inheritance as ci-slots) lists the only projects bin/fm-pr-drain.py
# state can put in drain; fm-project-mode.sh --pr-drain-projects reads it back.
# PR drain off: config/pr-drain-off (same format) switches state off for a listed
# project; fm-project-mode.sh --pr-drain-off reads it back.
#
# Remote homes: a remote secondmate's task records live on its own host and are
# never walked. Its ships reach the landing-lag check and the branch cap through
# the ships[] list of the home summary bin/fm-fleet-snapshot.sh caches in the root
# home's state/secondmate-summary-cache (one copy per registered remote home,
# refreshed whenever the fleet snapshot runs). Only a copy at most
# FM_REMOTE_SHIP_MAX_AGE seconds old (default 7200) counts; a copy that is
# missing, unreadable or older is skipped with one warning line, naming the home,
# on stderr, and never refuses or defers a spawn, as for an unreadable landing
# signal. A remote ship counts by its project's directory
# name, the same way the declaration is matched. Known limits: a remote ship's
# brief is not read, and the
# project capacity (a machine-local resource) never counts remote homes.
#
# Requires bin/fm-wake-lib.sh (root home, local homes, project lock path),
# bin/fm-secondmate-registry-lib.sh (which the local-homes walk reads),
# bin/fm-backend.sh (fm_meta_get), and bin/fm-tasks-axi-lib.sh with
# bin/fm-backlog-transition-lib.sh (the backlog row a ready PR is held by) to be
# sourced first. The remote-ships read (fm_remote_ship_rows) loads the wake and
# registry libraries itself when they are missing and warns on stderr when it
# cannot, so it never returns no rows without saying why. No side effects on source.

# Exit status of a spawn deferred because the project is at capacity: the
# sysexits "temporary failure" code, so a caller can tell a deferral that leaves
# the task queued from an ordinary failure.
# shellcheck disable=SC2034 # read by bin/fm-spawn.sh after sourcing.
FM_PROJECT_CAPACITY_DEFER_EXIT=75

# The config directory holding this machine's declaration: the spawning home's
# own <config-dir> when that home is the local root (so an override of it
# applies), otherwise the root home's config/.
fm_project_capacity_config_dir() {  # <spawning-home> <spawning-config-dir>
  local home=$1 config=$2 root home_real
  root=$(fm_firstmate_root_home "$home") || return 1
  home_real=$(CDPATH='' cd -- "$home" 2>/dev/null && pwd -P) || return 1
  if [ "$root" = "$home_real" ]; then
    printf '%s\n' "$config"
  else
    printf '%s/config\n' "$root"
  fi
}

# Read one project's number from a `<project-name> <number>` declaration file
# (the shared parser behind config/project-capacity and config/ci-slots; the
# format is described in this file's header).
# Sets FM_DECLARED_FILE to the declaration path, FM_DECLARED to the project's
# number or to empty when the project declares none, and FM_DECLARED_ANY to 1
# when the declaration names any project at all. Returns 1 with
# FM_DECLARED_ERROR when the declaration is unreadable. <noun> words the
# refusal ("capacity", "slot count").
fm_declared_number_lookup() {  # <declaration-file> <project-name> <noun>
  local name=$2 noun=$3 line lineno=0 pname pcap seen='|'
  FM_DECLARED_FILE=$1
  FM_DECLARED=
  FM_DECLARED_ANY=
  FM_DECLARED_ERROR=
  if [ ! -e "$FM_DECLARED_FILE" ] && [ ! -L "$FM_DECLARED_FILE" ]; then
    return 0
  fi
  if [ ! -f "$FM_DECLARED_FILE" ] || [ ! -r "$FM_DECLARED_FILE" ]; then
    FM_DECLARED_ERROR="$FM_DECLARED_FILE is not a readable regular file"
    return 1
  fi
  while IFS= read -r line || [ -n "$line" ]; do
    lineno=$((lineno + 1))
    line=${line%$'\r'}
    line=${line#"${line%%[![:space:]]*}"}
    line=${line%"${line##*[![:space:]]}"}
    # '#' followed by whitespace is always a comment, including one that ends
    # with a number. A line that begins with '#' glued to the rest of a name is
    # a declaration only when its last field is an integer; any other such line
    # stays a comment, so a note does not refuse every spawn.
    case "$line" in
      '' | '#' | '#'[[:space:]]*) continue ;;
      '#'*)
        case "${line##*[[:space:]]}" in
          *[!0-9]*) continue ;;
        esac
        ;;
    esac
    # The number is the last field, so the name before it may hold spaces.
    pcap=${line##*[[:space:]]}
    pname=${line%"$pcap"}
    pname=${pname%"${pname##*[![:space:]]}"}
    if [ -z "$pname" ]; then
      FM_DECLARED_ERROR="$FM_DECLARED_FILE line $lineno is not '<project-name> <$noun>'"
      FM_DECLARED=
      return 1
    fi
    case "$pcap" in
      '' | *[!0-9]* | 0*)
        FM_DECLARED_ERROR="$FM_DECLARED_FILE line $lineno gives $pname a $noun that is not a positive integer"
        FM_DECLARED=
        return 1
        ;;
    esac
    if [ "${#pcap}" -gt 6 ]; then
      FM_DECLARED_ERROR="$FM_DECLARED_FILE line $lineno gives $pname a $noun longer than six digits"
      FM_DECLARED=
      return 1
    fi
    case "$seen" in
      *"|$pname|"*)
        FM_DECLARED_ERROR="$FM_DECLARED_FILE line $lineno names $pname a second time"
        FM_DECLARED=
        return 1
        ;;
    esac
    seen="$seen$pname|"
    [ "$pname" != "$name" ] || FM_DECLARED=$pcap
  done < "$FM_DECLARED_FILE"
  [ "$seen" = '|' ] || FM_DECLARED_ANY=1
  return 0
}

# Read the declared capacity for one project.
# Sets FM_PROJECT_CAPACITY_FILE to the declaration path, FM_PROJECT_CAPACITY
# to the project's capacity, or to empty when the project declares none, and
# FM_PROJECT_CAPACITY_ANY to 1 when the declaration caps any project at all.
# Returns 1 with FM_PROJECT_CAPACITY_ERROR when the declaration is unreadable.
fm_project_capacity_lookup() {  # <config-dir> <project-name>
  local rc=0
  fm_declared_number_lookup "$1/project-capacity" "$2" capacity || rc=$?
  FM_PROJECT_CAPACITY_FILE=$FM_DECLARED_FILE
  FM_PROJECT_CAPACITY=$FM_DECLARED
  FM_PROJECT_CAPACITY_ANY=$FM_DECLARED_ANY
  FM_PROJECT_CAPACITY_ERROR=$FM_DECLARED_ERROR
  return "$rc"
}

# Read the declared CI slots (S) for one project from <config-dir>/ci-slots, the
# same format as project-capacity but read from the spawning home's own config/.
# Sets FM_CI_SLOTS_FILE, FM_CI_SLOTS (the project's S, or empty when it declares
# none) and FM_CI_SLOTS_ERROR; returns 1 when the declaration is unreadable.
fm_ci_slots_lookup() {  # <config-dir> <project-name>
  local rc=0
  fm_declared_number_lookup "$1/ci-slots" "$2" "slot count" || rc=$?
  FM_CI_SLOTS_FILE=$FM_DECLARED_FILE
  FM_CI_SLOTS=$FM_DECLARED
  FM_CI_SLOTS_ERROR=$FM_DECLARED_ERROR
  return "$rc"
}

# Read a one-name-per-line project list from <config-dir>/<file-name> ('#' comments
# and blank lines skipped), the same config directory and inheritance as ci-slots.
# Sets FM_LISTED to 1 when <project-name> is listed, else empty, and FM_LISTED_ERROR;
# returns 1 when the file is unreadable or names a project twice.
fm_project_list_lookup() {  # <config-dir> <file-name> <project-name>
  local file=$1/$2 name=$3 line seen='|'
  FM_LISTED=
  FM_LISTED_ERROR=
  if [ ! -e "$file" ] && [ ! -L "$file" ]; then
    return 0
  fi
  if [ ! -f "$file" ] || [ ! -r "$file" ]; then
    FM_LISTED_ERROR="$file is not a readable regular file"
    return 1
  fi
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line%$'\r'}
    line=${line#"${line%%[![:space:]]*}"}
    line=${line%"${line##*[![:space:]]}"}
    case "$line" in '' | '#'*) continue ;; esac
    case "$seen" in
      *"|$line|"*)
        FM_LISTED=
        FM_LISTED_ERROR="$file names $line a second time"
        return 1
        ;;
    esac
    seen="$seen$line|"
    [ "$line" != "$name" ] || FM_LISTED=1
  done < "$file"
  return 0
}

# config/pr-drain-off: FM_PR_DRAIN_OFF / FM_PR_DRAIN_OFF_ERROR.
fm_pr_drain_off_lookup() {  # <config-dir> <project-name>
  local rc=0
  fm_project_list_lookup "$1" pr-drain-off "$2" || rc=$?
  FM_PR_DRAIN_OFF=$FM_LISTED
  FM_PR_DRAIN_OFF_ERROR=$FM_LISTED_ERROR
  return "$rc"
}

# config/pr-drain-projects: FM_PR_DRAIN_PROJECTS / FM_PR_DRAIN_PROJECTS_ERROR.
fm_pr_drain_projects_lookup() {  # <config-dir> <project-name>
  local rc=0
  fm_project_list_lookup "$1" pr-drain-projects "$2" || rc=$?
  FM_PR_DRAIN_PROJECTS=$FM_LISTED
  FM_PR_DRAIN_PROJECTS_ERROR=$FM_LISTED_ERROR
  return "$rc"
}

# config/branch-stream-reserve, `<project-name> <places>` lines in the spawning home's own config/ (same
# format as ci-slots, not inherited): how many of the project's branch-cap places are kept for stream work.
# Sets FM_BRANCH_RESERVE (the project's places, or empty when it declares none: no reservation), FM_DECLARED_FILE
# (the declaration path) and FM_BRANCH_RESERVE_ERROR; returns 1 when the declaration is unreadable.
fm_branch_reserve_lookup() {  # <config-dir> <project-name>
  local rc=0
  fm_declared_number_lookup "$1/branch-stream-reserve" "$2" "reserved place count" || rc=$?
  FM_BRANCH_RESERVE=$FM_DECLARED
  FM_BRANCH_RESERVE_ERROR=$FM_DECLARED_ERROR
  return "$rc"
}

# Collect this machine's worker task records for one project identity.
# <project-lock> is fm_treehouse_project_lock_path for the project being
# admitted, and <project-dir> is that project's own directory, which matches
# without recomputing its identity. The local homes come from
# fm_local_firstmate_state_dirs <first-state>. <own-id> is the task being
# admitted; its own record in <first-state> is the one this spawn replaces, so
# it is skipped, and secondmate records are skipped.
# Sets FM_PROJECT_RECORDS to the record paths and FM_PROJECT_RECORD_LABELS to
# their task ids, each outside <first-state> qualified with its home. Returns 1
# with FM_PROJECT_CAPACITY_ERROR when the local homes cannot be enumerated, or
# when a state directory or task record in them cannot be read.
fm_project_records() {  # <project-lock> <project-dir> <first-state> <own-id>
  local want=$1 own=$2 first=$3 self=$4 state meta kind project lock id label i
  local -a cache_dirs cache_locks
  FM_PROJECT_RECORDS=()
  FM_PROJECT_RECORD_LABELS=()
  FM_PROJECT_CAPACITY_ERROR=
  fm_local_firstmate_state_dirs "$first" || {
    FM_PROJECT_CAPACITY_ERROR=$FM_LOCAL_FIRSTMATE_ERROR
    return 1
  }
  cache_dirs=("$own")
  cache_locks=("$want")
  for state in "${FM_LOCAL_FIRSTMATE_STATES[@]}"; do
    if [ -e "$state" ] && { [ ! -d "$state" ] || [ ! -r "$state" ] || [ ! -x "$state" ]; }; then
      FM_PROJECT_CAPACITY_ERROR="local Firstmate state directory $state cannot be read"
      return 1
    fi
    # The glob sorts by the locale's collation, which sets the order the
    # deferral names ships in; sort it in the C locale so that order is the
    # same everywhere (LC_ALL beats LC_COLLATE, so the subshell sets LC_ALL).
    while IFS= read -r -d '' meta; do
      [ -f "$meta" ] && [ ! -L "$meta" ] || continue
      [ "$meta" != "$first/$self.meta" ] || continue
      [ -r "$meta" ] || {
        FM_PROJECT_CAPACITY_ERROR="task record $meta cannot be read"
        return 1
      }
      kind=$(fm_meta_get "$meta" kind)
      [ "$kind" != secondmate ] || continue
      project=$(fm_meta_get "$meta" project)
      [ -n "$project" ] || continue
      lock=
      i=0
      while [ "$i" -lt "${#cache_dirs[@]}" ]; do
        if [ "${cache_dirs[$i]}" = "$project" ]; then
          lock=${cache_locks[$i]}
          break
        fi
        i=$((i + 1))
      done
      if [ "$i" -ge "${#cache_dirs[@]}" ]; then
        lock=$(fm_treehouse_project_lock_path "$project" 2>/dev/null) || lock=
        cache_dirs+=("$project")
        cache_locks+=("$lock")
      fi
      [ -n "$lock" ] && [ "$lock" = "$want" ] || continue
      id=$(basename "$meta" .meta)
      label=$id
      [ "$state" = "$first" ] || label="$id in $(dirname "$state")"
      FM_PROJECT_RECORDS+=("$meta")
      FM_PROJECT_RECORD_LABELS+=("$label")
    done < <(LC_ALL=C; printf '%s\0' "$state"/*.meta)
  done
  return 0
}

# Count the task records holding a place in one project's capacity: every
# fm_project_records record with no recorded pr= handoff.
# Sets FM_PROJECT_CAPACITY_OCCUPANTS to the count and
# FM_PROJECT_CAPACITY_OCCUPANT_IDS to a comma-separated list of the holders.
# Returns 1 with FM_PROJECT_CAPACITY_ERROR when fm_project_records does, since
# skipping an unreadable record could undercount the holders.
fm_project_capacity_occupants() {  # <project-lock> <project-dir> <first-state> <own-id>
  local i=0
  FM_PROJECT_CAPACITY_OCCUPANTS=0
  FM_PROJECT_CAPACITY_OCCUPANT_IDS=
  fm_project_records "$@" || return 1
  while [ "$i" -lt "${#FM_PROJECT_RECORDS[@]}" ]; do
    if [ -z "$(fm_meta_get "${FM_PROJECT_RECORDS[$i]}" pr)" ] && [ -z "$(fm_meta_get "${FM_PROJECT_RECORDS[$i]}" ready_branch)" ]; then
      FM_PROJECT_CAPACITY_OCCUPANTS=$((FM_PROJECT_CAPACITY_OCCUPANTS + 1))
      FM_PROJECT_CAPACITY_OCCUPANT_IDS="${FM_PROJECT_CAPACITY_OCCUPANT_IDS:+$FM_PROJECT_CAPACITY_OCCUPANT_IDS, }${FM_PROJECT_RECORD_LABELS[$i]}"
    fi
    i=$((i + 1))
  done
  return 0
}

# The remote ships of one project, from the parent's cached home summaries.
# Sets FM_REMOTE_SHIP_ROWS to one record per ship of <project-name>, its fields
# joined by the unit separator in this order: label ("<id> on <mate>"), kind,
# pr, pr_at, yolo, held, blocked, parked (those three true or false), branch (empty from a home
# whose summary predates the field). A remote home that lists the project
# and has no current summary prints one warning line on stderr, once per
# process. Never fails: an unreadable signal is a warning, not a refusal.
FM_REMOTE_SHIP_MAX_AGE=${FM_REMOTE_SHIP_MAX_AGE:-7200}
FM_REMOTE_SHIP_WARNED=
FM_CAPACITY_LIB_DIR=$(d=${BASH_SOURCE[0]%/*}; [ "$d" != "${BASH_SOURCE[0]}" ] || d=.; cd "${d:-/}" && pwd)

# Load the two libraries fm_remote_ship_rows reads when the caller has not, so a
# caller that sources only this file still counts remote ships. When one cannot
# be loaded it warns on stderr, once per process, and the caller gets no rows: a
# silent empty answer reads as "no remote ships" and lets a spawn through.
fm_remote_ship_deps() {
  declare -F fm_firstmate_root_home >/dev/null 2>&1 \
    || {
      # shellcheck source=bin/fm-wake-lib.sh
      . "$FM_CAPACITY_LIB_DIR/fm-wake-lib.sh" 2>/dev/null; }
  declare -F secondmate_registry_parse_line >/dev/null 2>&1 \
    || {
      # shellcheck source=bin/fm-secondmate-registry-lib.sh
      . "$FM_CAPACITY_LIB_DIR/fm-secondmate-registry-lib.sh" 2>/dev/null; }
  declare -F fm_firstmate_root_home >/dev/null 2>&1 \
    && declare -F secondmate_registry_parse_line >/dev/null 2>&1 \
    && command -v jq >/dev/null 2>&1 && return 0
  case "$FM_REMOTE_SHIP_WARNED" in *"|deps|"*) ;; *)
    FM_REMOTE_SHIP_WARNED="$FM_REMOTE_SHIP_WARNED|deps|"
    echo "warning: cannot read remote homes' ships: fm-wake-lib.sh, fm-secondmate-registry-lib.sh or jq is unavailable (looked in $FM_CAPACITY_LIB_DIR); remote ships are not counted" >&2
    ;;
  esac
  return 1
}

fm_remote_ship_rows() {  # <project-name> <now-epoch>
  local name=$1 now=$2 root reg cache line mate host home projects key file status row why max=$FM_REMOTE_SHIP_MAX_AGE
  FM_REMOTE_SHIP_ROWS=()
  FM_REMOTE_SHIP_UNREAD=
  fm_remote_ship_deps || { FM_REMOTE_SHIP_UNREAD="every remote home (libraries or jq unavailable)"; return 0; }
  root=$(fm_firstmate_root_home "$FM_HOME" 2>/dev/null) || return 0
  reg="$root/data/secondmates.md"
  [ -f "$reg" ] && [ ! -L "$reg" ] || return 0
  cache=${FM_SNAPSHOT_CACHE_DIR:-$root/state/secondmate-summary-cache}
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in "- "*) ;; *) continue ;; esac
    secondmate_registry_parse_line "$line" || continue
    [ "$SECONDMATE_REGISTRY_REMOTE" -eq 1 ] || continue
    mate=$SECONDMATE_REGISTRY_ID host=$SECONDMATE_REGISTRY_HOST home=$SECONDMATE_REGISTRY_HOME
    projects=",$(printf '%s' "$SECONDMATE_REGISTRY_PROJECTS" | tr -d ' '),"
    if command -v shasum >/dev/null 2>&1; then
      key=$(printf '%s\n%s\n%s\n' "$mate" "$host" "$home" | shasum -a 256 | awk '{print $1}')
    else
      key=$(printf '%s\n%s\n%s\n' "$mate" "$host" "$home" | sha256sum | awk '{print $1}')
    fi
    file="$cache/$key.json"
    status=
    if [ -f "$file" ] && [ ! -L "$file" ] && [ "$(LC_ALL=C wc -c < "$file" | tr -d ' ')" -le 262144 ]; then
      status=$(jq -r --arg home "$home" --argjson now "$now" --argjson max "$max" '
        if .schema == "fm-secondmate-home-summary.v1" and .home == $home
           and (.generated_epoch | type) == "number" and (.ships | type) == "array"
        then (if ($now - .generated_epoch) > $max then "stale" else "ok" end) else "" end' "$file" 2>/dev/null) || status=
    fi
    if [ "$status" = ok ]; then
      while IFS= read -r row; do
        [ -n "$row" ] && FM_REMOTE_SHIP_ROWS+=("$row")
      done <<EOF
$(jq -r --arg name "$name" --arg mate "$mate" '
  .ships[] | select(type == "object" and .project == $name
      and (.id | type) == "string" and (.id | test("^[A-Za-z0-9._-]+$")))
  | [(.id + " on " + $mate), (.kind // "ship"), ((.pr // "") | tostring), ((.pr_at // "") | tostring),
     (.yolo // ""), ((.captain_held // false) | tostring), ((.blocked // false) | tostring),
     ((.parked // false) | tostring), ((.branch // "") | tostring)]
  | select(all(.[]; test("[[:cntrl:]]") | not))
  | join("\u001f")' "$file" 2>/dev/null)
EOF
    else
      case "$projects" in *",$name,"*)
        if [ "$status" = stale ]; then
          why="summary is older than $max seconds"
        else
          why="no readable cached summary"
        fi
        FM_REMOTE_SHIP_UNREAD="${FM_REMOTE_SHIP_UNREAD:+$FM_REMOTE_SHIP_UNREAD, }$mate ($why)"
        # One line per home per process, so a spawn that checks both the slots and the lag warns once.
        case "$FM_REMOTE_SHIP_WARNED" in *"|$mate|"*) ;; *)
          FM_REMOTE_SHIP_WARNED="$FM_REMOTE_SHIP_WARNED|$mate|"
          echo "warning: remote home $mate has no current inventory ($why); its ships are not counted" >&2
          ;;
        esac
        ;;
      esac
    fi
  done < "$reg"
  return 0
}

# Find one project's oldest ready PR that can land: the fm_project_records
# record carrying pr= and yolo=on, whose backlog row is neither held for the
# captain nor blocked, with the earliest pr_at=. A record in <first-state> reads
# the backlog in <first-config> and <first-data>; one in another local home
# reads that home's config/ and data/.
# Sets FM_PROJECT_LANDING_AGE to that PR's age in seconds at <now-epoch>, or to
# empty when no such PR has a readable pr_at=, FM_PROJECT_LANDING_PR to its URL,
# and FM_PROJECT_LANDING_TASK to its task label. Sets
# FM_PROJECT_LANDING_UNTIMED to a comma-separated list of the task labels of
# yolo=on ready PRs whose wait is unknown: their pr_at= is missing or not an
# epoch, or their home's backlog or backlog row cannot be read, each of the
# latter labelled "(backlog unreadable)". Sets FM_PROJECT_LANDING_UNTIMED_COUNT
# to their number. Returns 1 with FM_PROJECT_CAPACITY_ERROR when
# fm_project_records does. A backlog read that exceeds its bound latches
# FM_BACKLOG_ROW_SHOW_WEDGED only for the rest of this walk, so another home's
# slow backlog never refuses the caller's own later backlog reads.
fm_project_landing_oldest() {  # <project-lock> <project-dir> <first-state> <own-id> <first-config> <first-data> <now-epoch>
  local first=$3 now=$7 i=0 meta label pr at age state config data id rc row rpr_at yolo held blocked
  local wedged=$FM_BACKLOG_ROW_SHOW_WEDGED
  FM_PROJECT_LANDING_AGE=
  FM_PROJECT_LANDING_PR=
  FM_PROJECT_LANDING_TASK=
  FM_PROJECT_LANDING_UNTIMED=
  FM_PROJECT_LANDING_UNTIMED_COUNT=0
  fm_project_records "$1" "$2" "$3" "$4" || return 1
  while [ "$i" -lt "${#FM_PROJECT_RECORDS[@]}" ]; do
    meta=${FM_PROJECT_RECORDS[$i]}
    label=${FM_PROJECT_RECORD_LABELS[$i]}
    i=$((i + 1))
    pr=$(fm_meta_get "$meta" pr)
    [ -n "$pr" ] && [ "$(fm_meta_get "$meta" yolo)" = on ] || continue
    state=$(dirname "$meta")
    if [ "$state" = "$first" ]; then
      config=$5
      data=$6
    else
      config="$(dirname "$state")/config"
      data="$(dirname "$state")/data"
    fi
    id=$(basename "$meta" .meta)
    rc=0
    fm_backlog_transition_applies "$config" "$data" ship || rc=$?
    if [ "$rc" -eq 0 ]; then
      if fm_backlog_row_probe "$data" "$id"; then
        row=${FM_BACKLOG_ROW_STATE%% *}
        [ "$row" = "done" ] || [ "$FM_BACKLOG_ROW_HOLD_KIND" != captain ] || continue
        [ "${FM_BACKLOG_ROW_STATE##* }" != yes ] || continue
      elif [ "$FM_BACKLOG_ROW_RESULT" != not_found ]; then
        rc=2
      fi
    fi
    at=$(fm_meta_get "$meta" pr_at)
    if [ "$rc" -eq 2 ]; then
      FM_PROJECT_LANDING_UNTIMED_COUNT=$((FM_PROJECT_LANDING_UNTIMED_COUNT + 1))
      FM_PROJECT_LANDING_UNTIMED="${FM_PROJECT_LANDING_UNTIMED:+$FM_PROJECT_LANDING_UNTIMED, }$label (backlog unreadable)"
    elif [ -z "$at" ] || [ -n "${at//[0-9]/}" ]; then
      FM_PROJECT_LANDING_UNTIMED_COUNT=$((FM_PROJECT_LANDING_UNTIMED_COUNT + 1))
      FM_PROJECT_LANDING_UNTIMED="${FM_PROJECT_LANDING_UNTIMED:+$FM_PROJECT_LANDING_UNTIMED, }$label"
    else
      age=$((now - 10#$at))
      if [ -z "$FM_PROJECT_LANDING_AGE" ] || [ "$age" -gt "$FM_PROJECT_LANDING_AGE" ]; then
        FM_PROJECT_LANDING_AGE=$age
        FM_PROJECT_LANDING_PR=$pr
        FM_PROJECT_LANDING_TASK=$label
      fi
    fi
  done
  # Remote homes: a ready PR that can land is one whose remote backlog row is neither held nor blocked
  # (the summary says so) and whose task has yolo on; its pr_at is read like a local one.
  fm_remote_ship_rows "$(basename "$2")" "$now"
  for row in ${FM_REMOTE_SHIP_ROWS[@]+"${FM_REMOTE_SHIP_ROWS[@]}"}; do
    IFS=$'\037' read -r label _ pr rpr_at yolo held blocked _ <<EOF
$row
EOF
    [ -n "$pr" ] && [ "$yolo" = on ] && [ "$held" = false ] && [ "$blocked" = false ] || continue
    at=$rpr_at
    if [ -z "$at" ] || [ -n "${at//[0-9]/}" ]; then
      FM_PROJECT_LANDING_UNTIMED_COUNT=$((FM_PROJECT_LANDING_UNTIMED_COUNT + 1))
      FM_PROJECT_LANDING_UNTIMED="${FM_PROJECT_LANDING_UNTIMED:+$FM_PROJECT_LANDING_UNTIMED, }$label"
    else
      age=$((now - 10#$at))
      if [ -z "$FM_PROJECT_LANDING_AGE" ] || [ "$age" -gt "$FM_PROJECT_LANDING_AGE" ]; then
        FM_PROJECT_LANDING_AGE=$age
        FM_PROJECT_LANDING_PR=$pr
        FM_PROJECT_LANDING_TASK=$label
      fi
    fi
  done
  FM_BACKLOG_ROW_SHOW_WEDGED=$wedged
  return 0
}

# The open-PR part of one project's branch cap, and the cap itself (the header's Branch cap). This is
# the one network read, so bin/fm-spawn.sh runs it before it takes the shared project lock.
# Sets FM_BRANCH_CAP, FM_BRANCH_OPEN (empty when unread), FM_BRANCH_OPEN_HEADS (the counted PRs' head
# branches, one per line, so fm_project_branch_records counts a branch once), FM_BRANCH_REPO (owner/repo,
# when GitHub named it) and FM_BRANCH_UNREAD, a "; "-separated list naming each source that could not be read and why.
# Returns 1 only when the cap itself cannot be derived, with FM_BRANCH_UNREAD naming it.
fm_project_branch_prs() {  # <project-dir>
  local out word repo rest head
  FM_BRANCH_CAP=
  FM_BRANCH_OPEN=
  FM_BRANCH_OPEN_HEADS=
  FM_BRANCH_REPO=
  FM_BRANCH_UNREAD=
  out=$(python3 "$FM_CAPACITY_LIB_DIR/fm-pr-drain.py" branch-cap 2>&1) || out=
  case "$out" in
    '' | *[!0-9]*)
      FM_BRANCH_UNREAD="the PR cap (bin/fm-pr-drain.py branch-cap gave '${out:-nothing}')"
      return 1
      ;;
  esac
  FM_BRANCH_CAP=$out
  out=$(python3 "$FM_CAPACITY_LIB_DIR/fm-pr-drain.py" branch-prs "$1" 2>/dev/null) || out=
  read -r word repo rest <<EOF
$out
EOF
  case "$word" in
    open)
      case "$rest" in
        '' | *[!0-9]*) FM_BRANCH_UNREAD="open PRs (bin/fm-pr-drain.py branch-prs gave '$out')" ;;
        *)
          FM_BRANCH_OPEN=$rest
          FM_BRANCH_REPO=$repo
          while IFS=' ' read -r word head; do
            if [ "$word" = head ] && [ -n "$head" ]; then
              FM_BRANCH_OPEN_HEADS="$FM_BRANCH_OPEN_HEADS$head"$'\n'
            fi
          done <<EOF
$out
EOF
          ;;
      esac
      ;;
    none) FM_BRANCH_OPEN=0 ;;
    unknown)
      FM_BRANCH_REPO=$repo
      FM_BRANCH_UNREAD="open PRs of ${repo:-the project} (${rest:-unknown})"
      ;;
    *) FM_BRANCH_UNREAD="open PRs (bin/fm-pr-drain.py branch-prs gave '${out:-nothing}')" ;;
  esac
  return 0
}

# Count one parked or in-flight working branch of the project, once per branch: a branch that is already
# one of FM_BRANCH_OPEN_HEADS (its PR is open) or that an earlier record counted is the same branch, so
# it adds nothing (a ship whose PR opened before its record says so, a parked branch that later got a PR,
# two records on one branch). A record with no branch name cannot be matched and counts.
# <parked|inflight> <label> <branch>
fm_branch_count_one() {
  local part=$1 label=$2 branch=$3
  if [ -n "$branch" ]; then
    case "$FM_BRANCH_SEEN" in *$'\n'"$branch"$'\n'*) return 0 ;; esac
    FM_BRANCH_SEEN="$FM_BRANCH_SEEN$branch"$'\n'
  fi
  [ -z "$branch" ] || FM_BRANCH_ROWS="$FM_BRANCH_ROWS$part $branch $label"$'\n'
  if [ "$part" = parked ]; then
    FM_BRANCH_PARKED=$((FM_BRANCH_PARKED + 1))
    FM_BRANCH_PARKED_IDS="${FM_BRANCH_PARKED_IDS:+$FM_BRANCH_PARKED_IDS, }$label"
  else
    FM_BRANCH_INFLIGHT=$((FM_BRANCH_INFLIGHT + 1))
    FM_BRANCH_INFLIGHT_IDS="${FM_BRANCH_INFLIGHT_IDS:+$FM_BRANCH_INFLIGHT_IDS, }$label"
  fi
}

# The home holding this home's remote parent binding when its top-most parent is on another machine (the walk of
# fm_local_firstmate_state_dirs stops there, so the parent's own tree and its other homes' task records are out of
# reach), else nothing. The binding's parent_host= names the SSH alias that reaches a remote home from its parent,
# never the parent's own machine, so nothing here reports it as the parent's host.
fm_branch_remote_parent_root() {
  local root
  root=$(fm_firstmate_root_home "$FM_HOME" 2>/dev/null) || return 0
  [ -f "$root/.fm-secondmate-parent" ] && [ ! -L "$root/.fm-secondmate-parent" ] || return 0
  declare -F fm_secondmate_parent_record_parse >/dev/null 2>&1 \
    || {
      # shellcheck source=bin/fm-secondmate-parent-lib.sh
      . "$FM_CAPACITY_LIB_DIR/fm-secondmate-parent-lib.sh" 2>/dev/null; } || return 0
  fm_secondmate_parent_record_parse "$root/.fm-secondmate-parent" || return 0
  [ "$FM_SECONDMATE_PARENT_ROUTE" = remote ] || return 0
  printf '%s\n' "$root"
}

# The parent fleet's counted branch rows, as the parent published them to this remote home (config/parent-branch-rows,
# an inherited item: bin/fm-parent-branch-rows.sh writes it, bin/fm-remote-inherit-push.sh sends it). The copy is read
# from <root-home>/config, the home holding the remote binding, so a local child of that home reads it too. Grammar,
# one record per line, one block per project the parent's drain lists:
#   fm-parent-branch-rows-v1
#   generated=<epoch seconds the parent built it>
#   project=<project directory name>
#   unread=<a source the parent could not read for this project>    (any number)
#   row <parked|inflight> <branch> <1|0|?> <task id>               (a counted branch; the mark is stream, non-stream, unknown)
#   head <branch> <1|0|?>                                           (an open PR's head branch and its mark)
#   unnamed <n>                                                     (counted branches the parent could not name)
# Only a copy at most FM_PARENT_ROWS_MAX_AGE seconds old counts. A missing, unreadable, stale or malformed copy, or one
# with no block for the project, reads nothing and is named in FM_PARENT_ROWS_UNREAD (never as zero branches).
# Sets FM_PARENT_ROWS (one `<parked|inflight>\037<branch>\037<task id> via parent` entry per row),
# FM_PARENT_MARKS (`<branch> <mark>` lines, rows and heads) and FM_PARENT_ROWS_UNREAD. Always returns 0.
# <root-home> <project-name> <now-epoch>
FM_PARENT_ROWS_MAX_AGE=${FM_PARENT_ROWS_MAX_AGE:-7200}
fm_parent_branch_rows_read() {
  local root=$1 name=$2 now=$3 file line word a b c d generated='' seen='' inblock=0 first=1 why='' bytes
  FM_PARENT_ROWS=()
  FM_PARENT_MARKS=
  FM_PARENT_ROWS_UNREAD=
  file="$root/config/parent-branch-rows"
  if [ ! -e "$file" ] && [ ! -L "$file" ]; then
    FM_PARENT_ROWS_UNREAD="the parent has sent no copy of its branch rows"
    return 0
  fi
  if [ ! -f "$file" ] || [ -L "$file" ]; then
    FM_PARENT_ROWS_UNREAD="the parent's copy of its branch rows is unreadable"
    return 0
  fi
  bytes=$(LC_ALL=C wc -c < "$file" 2>/dev/null | tr -d ' ')
  case "$bytes" in '' | *[!0-9]*) bytes=9999999 ;; esac
  if [ "$bytes" -gt 1048576 ]; then
    FM_PARENT_ROWS_UNREAD="the parent's copy of its branch rows is unreadable"
    return 0
  fi
  while IFS= read -r line || [ -n "$line" ]; do
    if [ "$first" -eq 1 ]; then
      first=0
      [ "$line" = fm-parent-branch-rows-v1 ] || { why="the parent's copy of its branch rows is malformed"; break; }
      continue
    fi
    case "$line" in
      generated=*)
        generated=${line#generated=}
        case "$generated" in '' | *[!0-9]*) why="the parent's copy of its branch rows is malformed"; break ;; esac
        ;;
      project=*)
        [ "${line#project=}" = "$name" ] && { inblock=1; seen=1; } || inblock=0
        ;;
      *)
        [ "$inblock" -eq 1 ] || continue
        read -r word a b c d <<EOF
$line
EOF
        case "$word" in
          unread=*) FM_PARENT_ROWS_UNREAD="${FM_PARENT_ROWS_UNREAD:+$FM_PARENT_ROWS_UNREAD; }the parent could not read ${line#unread=}" ;;
          row)
            case "$a" in parked | inflight) ;; *) why="the parent's copy of its branch rows is malformed"; break ;; esac
            case "$b" in '' | *[!A-Za-z0-9._/@+-]*) why="the parent's copy of its branch rows is malformed"; break ;; esac
            case "$c" in 1 | 0 | '?') ;; *) why="the parent's copy of its branch rows is malformed"; break ;; esac
            case "$d" in '' | *[!A-Za-z0-9._-]*) why="the parent's copy of its branch rows is malformed"; break ;; esac
            FM_PARENT_ROWS+=("$a"$'\037'"$b"$'\037'"$d via parent")
            FM_PARENT_MARKS="$FM_PARENT_MARKS$b $c"$'\n'
            ;;
          head)
            case "$a" in '' | *[!A-Za-z0-9._/@+-]*) why="the parent's copy of its branch rows is malformed"; break ;; esac
            case "$b" in 1 | 0 | '?') ;; *) why="the parent's copy of its branch rows is malformed"; break ;; esac
            FM_PARENT_MARKS="$FM_PARENT_MARKS$a $b"$'\n'
            ;;
          unnamed)
            case "$a" in '' | *[!0-9]*) why="the parent's copy of its branch rows is malformed"; break ;; esac
            [ "$a" -eq 0 ] || FM_PARENT_ROWS_UNREAD="${FM_PARENT_ROWS_UNREAD:+$FM_PARENT_ROWS_UNREAD; }$a of the parent's branches have no name"
            ;;
          *) why="the parent's copy of its branch rows is malformed"; break ;;
        esac
        ;;
    esac
  done < "$file"
  if [ -z "$why" ] && [ -z "$generated" ]; then why="the parent's copy of its branch rows is malformed"; fi
  if [ -z "$why" ] && [ "$((now - generated))" -gt "$FM_PARENT_ROWS_MAX_AGE" ]; then
    why="the parent's copy of its branch rows is older than $FM_PARENT_ROWS_MAX_AGE seconds"
  fi
  if [ -z "$why" ] && [ -z "$seen" ]; then why="the parent's copy of its branch rows has no entry for $name"; fi
  if [ -n "$why" ]; then
    FM_PARENT_ROWS=()
    FM_PARENT_MARKS=
    FM_PARENT_ROWS_UNREAD=$why
  fi
  return 0
}

# The mark (1 stream, 0 non-stream, ? unknown) the parent gave <branch>, printed; nothing when it gave none.
fm_parent_mark_get() {  # <branch>
  printf '%s' "${FM_PARENT_MARKS:-}" | awk -v b="$1" '$1 == b { print $2; exit }'
}

# The other two parts of the branch cap and the sum, after fm_project_branch_prs. <project-lock>,
# <project-dir>, <first-state> and <own-id> are fm_project_records' arguments, and bin/fm-spawn.sh
# calls this under the shared project lock so two spawns never count the same ships. The task being
# admitted is not counted: its own record is not yet published. Each branch counts once
# (fm_branch_count_one): by its branch name, a task record's ready_branch= (else branch=) or a remote
# ship's branch, against the open PRs' head branches and the records already counted.
# Sets FM_BRANCH_ROWS too, one `<parked|inflight> <branch> <label>` line per counted branch that has a name
# (bin/fm-branch-cap.sh --rows prints them; bin/fm-fleet-alarm.py's stuck-branch alarm reads who owns which branch),
# FM_BRANCH_PARKED and FM_BRANCH_PARKED_IDS, FM_BRANCH_INFLIGHT and FM_BRANCH_INFLIGHT_IDS (the
# ids; a record in another home is "<id> in <home>", a remote ship "<id> on <mate>"), FM_BRANCH_TOTAL
# (the sum of the parts that were read, so a lower bound while FM_BRANCH_UNREAD names a source) and
# adds the task records to FM_BRANCH_UNREAD when this machine's records cannot be read. A remote home
# with no current summary warns on stderr by name (fm_remote_ship_rows), is not counted and is named in
# FM_BRANCH_UNREAD (fm_remote_ship_rows sets FM_REMOTE_SHIP_UNREAD). A home
# whose parent is on another machine reads its own tree, the cached summaries it holds and the parent's published rows
# (fm_parent_branch_rows_read), counted after its own so a branch counts once; with no current copy of those rows it
# names the parent fleet's branches as unread (Slarti read 19 where main, reading every home, read 75).
# Always returns 0: an unreadable source is a named gap, never a zero.
fm_project_branch_records() {  # <project-lock> <project-dir> <first-state> <own-id>
  local i=0 meta label row rkind rpr rparked rbranch branch parent_root
  FM_BRANCH_PARKED=0
  FM_BRANCH_ROWS=
  FM_BRANCH_PARKED_IDS=
  FM_BRANCH_INFLIGHT=0
  FM_BRANCH_INFLIGHT_IDS=
  FM_BRANCH_SEEN=$'\n'"${FM_BRANCH_OPEN_HEADS:-}"
  if fm_project_records "$1" "$2" "$3" "$4"; then
    while [ "$i" -lt "${#FM_PROJECT_RECORDS[@]}" ]; do
      meta=${FM_PROJECT_RECORDS[$i]}
      label=${FM_PROJECT_RECORD_LABELS[$i]}
      i=$((i + 1))
      [ "$(fm_meta_get "$meta" kind)" = ship ] || continue
      [ -z "$(fm_meta_get "$meta" pr)" ] || continue
      branch=$(fm_meta_get "$meta" ready_branch)
      if [ -n "$branch" ]; then
        fm_branch_count_one parked "$label" "$branch"
      else
        fm_branch_count_one inflight "$label" "$(fm_meta_get "$meta" branch)"
      fi
    done
  else
    FM_BRANCH_UNREAD="${FM_BRANCH_UNREAD:+$FM_BRANCH_UNREAD; }this machine's task records ($FM_PROJECT_CAPACITY_ERROR)"
  fi
  parent_root=$(fm_branch_remote_parent_root)
  # Remote homes: a ship with no PR holds a branch there too; a parked one says so in its summary.
  fm_remote_ship_rows "$(basename "$2")" "$(date +%s)"
  [ -z "$FM_REMOTE_SHIP_UNREAD" ] || FM_BRANCH_UNREAD="${FM_BRANCH_UNREAD:+$FM_BRANCH_UNREAD; }remote homes' ships ($FM_REMOTE_SHIP_UNREAD)"
  for row in ${FM_REMOTE_SHIP_ROWS[@]+"${FM_REMOTE_SHIP_ROWS[@]}"}; do
    IFS=$'\037' read -r label rkind rpr _ _ _ _ rparked rbranch <<EOF
$row
EOF
    [ "$rkind" = ship ] && [ -z "$rpr" ] || continue
    if [ "$rparked" = true ]; then
      fm_branch_count_one parked "$label" "$rbranch"
    else
      fm_branch_count_one inflight "$label" "$rbranch"
    fi
  done
  # A home whose parent is on another machine cannot read the parent's tree: the parent's counted rows come from the copy
  # it published here (fm_parent_branch_rows_read), after every row this home read itself, so a branch counts once.
  FM_PARENT_ROWS=()
  FM_PARENT_MARKS=
  if [ -n "$parent_root" ]; then
    fm_parent_branch_rows_read "$parent_root" "$(basename "$2")" "$(date +%s)"
    [ -z "$FM_PARENT_ROWS_UNREAD" ] || FM_BRANCH_UNREAD="${FM_BRANCH_UNREAD:+$FM_BRANCH_UNREAD; }the parent fleet's branches ($FM_PARENT_ROWS_UNREAD)"
    for row in ${FM_PARENT_ROWS[@]+"${FM_PARENT_ROWS[@]}"}; do
      IFS=$'\037' read -r rkind rbranch label <<EOF
$row
EOF
      fm_branch_count_one "$rkind" "$label" "$rbranch"
    done
  fi
  FM_BRANCH_TOTAL=$((${FM_BRANCH_OPEN:-0} + FM_BRANCH_PARKED + FM_BRANCH_INFLIGHT))
  return 0
}

# Whether <branch> is a working branch the count above already holds (an open PR's head, a parked
# branch or a ship in flight), after fm_project_branch_records. A ship that resumes such a branch (a
# stack child whose parent merged, its branch already pushed) adds no working branch, so the branch
# cap never holds it; it is counted once by name, never twice. Returns 1 for a new or empty name.
# <branch>
fm_branch_is_counted() {
  [ -n "$1" ] || return 1
  case "${FM_BRANCH_SEEN:-}" in *$'\n'"$1"$'\n'*) return 0 ;; esac
  return 1
}

# The stream a brief names with its `^Stream: <name>` line (read like `^PR drain:`), printed; nothing for no line,
# an empty value or `none` in any case. `One Ring` is the renamed stream `Deal Modeller`. Returns 1 only when the
# brief exists and cannot be read; a missing brief is no stream.
# <brief-file>
fm_brief_stream() {
  local file=$1 line lower
  [ -e "$file" ] || return 0
  [ -f "$file" ] && [ -r "$file" ] || return 1
  line=$(sed -n 's/^Stream:[[:space:]]*\(.*[^[:space:]]\)[[:space:]]*$/\1/p' "$file") || return 1
  line=${line%%$'\n'*}
  lower=$(printf '%s' "$line" | tr '[:upper:]' '[:lower:]')
  case "$lower" in
    '' | none) ;;
    'one ring') printf '%s\n' 'Deal Modeller' ;;
    *) printf '%s\n' "$line" ;;
  esac
}

# Sets FM_STREAM_PROBE to the stream <brief-file> names (empty for none); a brief that cannot be read is named in
# FM_BRANCH_STREAM_UNREAD and counted in FM_BRANCH_STREAM_UNKNOWN, and reads as no stream.
fm_stream_probe() {  # <brief-file>
  local rc=0
  FM_STREAM_PROBE=$(fm_brief_stream "$1") || rc=$?
  if [ "$rc" -ne 0 ]; then
    FM_STREAM_PROBE=
    FM_BRANCH_STREAM_UNKNOWN=$((FM_BRANCH_STREAM_UNKNOWN + 1))
    FM_BRANCH_STREAM_UNREAD="${FM_BRANCH_STREAM_UNREAD:+$FM_BRANCH_STREAM_UNREAD, }brief $1 cannot be read"
  fi
}

# How many of the counted working branches are stream work, after fm_project_branch_records. A counted branch is
# stream work only when its task's brief, in the home that owns the task, carries `Stream: <name>` other than none;
# a dependabot or landing branch and a task with no brief or no line count as non-stream; a branch whose brief cannot
# be read (a brief that exists but is unreadable, or a ship on a remote home, whose brief this machine cannot read)
# counts as non-stream too but is also unknown. An open PR's head maps to a task through a task record's branch= (or
# ready_branch=), else a remote home's ship with that branch (unknown), else the branch name after its prefix; a parked or in-flight branch is its row's task
# (FM_BRANCH_ROWS labels: `<id>`, `<id> in <home>`, `<id> on <mate>`). It reads the records and homes
# fm_project_records already walked. <first-state> and <first-data> are the spawning home's own state and data
# directories; every other local home's data is <home>/data.
# Sets FM_BRANCH_STREAM, FM_BRANCH_NONSTREAM (FM_BRANCH_TOTAL less FM_BRANCH_STREAM), FM_BRANCH_STREAM_UNKNOWN (how
# many of the non-stream branches might be stream work: the branches whose brief could not be read, all of them when
# this machine's task records cannot be read) and FM_BRANCH_STREAM_UNREAD, a ", "-separated list naming each source
# that could not be read (a brief, the task records, remote ships). Like the branch cap's own count, an unknown never
# reads as zero and never lets the count be held up by itself: a caller holds a ship only when
# FM_BRANCH_NONSTREAM less FM_BRANCH_STREAM_UNKNOWN already reaches the limit. Always returns 0.
fm_project_branch_streams() {  # <first-state> <first-data>
  local first=$1 first_data=$2 i=0 state meta label id head part branch rest data dir row rbranch remote='' pmark pmark_unknown=0 before
  local -a rec_id rec_branch rec_ready rec_data data_dirs
  FM_BRANCH_STREAM=0
  FM_BRANCH_NONSTREAM=0
  FM_BRANCH_STREAM_UNKNOWN=0
  FM_BRANCH_STREAM_UNREAD=
  FM_BRANCH_MARKS=
  rec_id=()
  rec_branch=()
  rec_ready=()
  rec_data=()
  data_dirs=("$first_data")
  if [ -n "${FM_PROJECT_CAPACITY_ERROR:-}" ]; then
    FM_BRANCH_STREAM_UNREAD="this machine's task records ($FM_PROJECT_CAPACITY_ERROR)"
  else
    for state in ${FM_LOCAL_FIRSTMATE_STATES[@]+"${FM_LOCAL_FIRSTMATE_STATES[@]}"}; do
      [ "$state" = "$first" ] || data_dirs+=("$(dirname "$state")/data")
    done
    while [ "$i" -lt "${#FM_PROJECT_RECORDS[@]}" ]; do
      meta=${FM_PROJECT_RECORDS[$i]}
      i=$((i + 1))
      state=$(dirname "$meta")
      rec_id+=("$(basename "$meta" .meta)")
      rec_branch+=("$(fm_meta_get "$meta" branch)")
      rec_ready+=("$(fm_meta_get "$meta" ready_branch)")
      if [ "$state" = "$first" ]; then rec_data+=("$first_data"); else rec_data+=("$(dirname "$state")/data"); fi
    done
  fi
  # Open PRs' head branches.
  while IFS= read -r head; do
    [ -n "$head" ] || continue
    id=
    data=
    i=0
    while [ "$i" -lt "${#rec_id[@]}" ]; do
      if [ "${rec_branch[$i]}" = "$head" ] || [ "${rec_ready[$i]}" = "$head" ]; then
        id=${rec_id[$i]}
        data=${rec_data[$i]}
        break
      fi
      i=$((i + 1))
    done
    if [ -z "$id" ]; then
      for row in ${FM_REMOTE_SHIP_ROWS[@]+"${FM_REMOTE_SHIP_ROWS[@]}"}; do
        IFS=$'\037' read -r label _ _ _ _ _ _ _ rbranch <<EOF
$row
EOF
        [ "$rbranch" = "$head" ] || continue
        id=$label
        break
      done
      if [ -n "$id" ]; then
        FM_BRANCH_STREAM_UNKNOWN=$((FM_BRANCH_STREAM_UNKNOWN + 1))
        remote="${remote:+$remote, }$id"
        FM_BRANCH_MARKS="$FM_BRANCH_MARKS$head ?"$'\n'
        continue
      fi
      id=${head#*/}
      case "$id" in '' | .* | *[!A-Za-z0-9._-]*) FM_BRANCH_MARKS="$FM_BRANCH_MARKS$head 0"$'\n'; continue ;; esac
      for dir in "${data_dirs[@]}"; do
        if [ -e "$dir/$id/brief.md" ]; then
          data=$dir
          break
        fi
      done
      if [ -z "$data" ]; then
        # No brief on this machine: the parent's own mark for the head, when it published one.
        pmark=$(fm_parent_mark_get "$head")
        if [ -n "$pmark" ]; then
          FM_BRANCH_MARKS="$FM_BRANCH_MARKS$head $pmark"$'\n'
          case "$pmark" in
            1) FM_BRANCH_STREAM=$((FM_BRANCH_STREAM + 1)) ;;
            '?')
              FM_BRANCH_STREAM_UNKNOWN=$((FM_BRANCH_STREAM_UNKNOWN + 1))
              pmark_unknown=$((pmark_unknown + 1))
              ;;
          esac
        else
          FM_BRANCH_MARKS="$FM_BRANCH_MARKS$head 0"$'\n'
        fi
        continue
      fi
    fi
    before=$FM_BRANCH_STREAM_UNKNOWN
    fm_stream_probe "$data/$id/brief.md"
    [ -z "$FM_STREAM_PROBE" ] || FM_BRANCH_STREAM=$((FM_BRANCH_STREAM + 1))
    if [ "$FM_BRANCH_STREAM_UNKNOWN" -gt "$before" ]; then pmark='?'; elif [ -n "$FM_STREAM_PROBE" ]; then pmark=1; else pmark=0; fi
    FM_BRANCH_MARKS="$FM_BRANCH_MARKS$head $pmark"$'\n'
  done <<EOF
${FM_BRANCH_OPEN_HEADS:-}
EOF
  # Parked and in-flight branches: the row's label names the task and its home.
  while IFS=' ' read -r part branch label; do
    [ -n "$branch" ] || continue
    id=${label%% *}
    case "$id" in '' | .* | *[!A-Za-z0-9._-]*) FM_BRANCH_MARKS="$FM_BRANCH_MARKS$branch 0"$'\n'; continue ;; esac
    rest=${label#"$id"}
    rest=${rest# }
    case "$rest" in
      '') data=$first_data ;;
      'in '*) data=${rest#in }/data ;;
      'on '*)
        FM_BRANCH_STREAM_UNKNOWN=$((FM_BRANCH_STREAM_UNKNOWN + 1))
        remote="${remote:+$remote, }$label"
        FM_BRANCH_MARKS="$FM_BRANCH_MARKS$branch ?"$'\n'
        continue
        ;;
      'via parent')
        # A branch only the parent's copy named: its brief is on the parent's machine, so the parent's mark stands.
        pmark=$(fm_parent_mark_get "$branch")
        pmark=${pmark:-?}
        FM_BRANCH_MARKS="$FM_BRANCH_MARKS$branch $pmark"$'\n'
        case "$pmark" in
          1) FM_BRANCH_STREAM=$((FM_BRANCH_STREAM + 1)) ;;
          '?')
            FM_BRANCH_STREAM_UNKNOWN=$((FM_BRANCH_STREAM_UNKNOWN + 1))
            pmark_unknown=$((pmark_unknown + 1))
            ;;
        esac
        continue
        ;;
      *) continue ;;
    esac
    before=$FM_BRANCH_STREAM_UNKNOWN
    fm_stream_probe "$data/$id/brief.md"
    [ -z "$FM_STREAM_PROBE" ] || FM_BRANCH_STREAM=$((FM_BRANCH_STREAM + 1))
    if [ "$FM_BRANCH_STREAM_UNKNOWN" -gt "$before" ]; then pmark='?'; elif [ -n "$FM_STREAM_PROBE" ]; then pmark=1; else pmark=0; fi
    FM_BRANCH_MARKS="$FM_BRANCH_MARKS$branch $pmark"$'\n'
  done <<EOF
${FM_BRANCH_ROWS:-}
EOF
  [ "$FM_BRANCH_STREAM" -le "$FM_BRANCH_TOTAL" ] || FM_BRANCH_STREAM=$FM_BRANCH_TOTAL
  FM_BRANCH_NONSTREAM=$((FM_BRANCH_TOTAL - FM_BRANCH_STREAM))
  [ -z "$remote" ] || FM_BRANCH_STREAM_UNREAD="${FM_BRANCH_STREAM_UNREAD:+$FM_BRANCH_STREAM_UNREAD, }remote homes' ships whose briefs this machine cannot read ($remote)"
  [ "$pmark_unknown" -eq 0 ] || FM_BRANCH_STREAM_UNREAD="${FM_BRANCH_STREAM_UNREAD:+$FM_BRANCH_STREAM_UNREAD, }the parent fleet's branches whose briefs the parent could not read ($pmark_unknown)"
  # Unreadable task records: no row could be matched to a brief, so any non-stream branch might be stream work.
  [ -z "${FM_PROJECT_CAPACITY_ERROR:-}" ] || FM_BRANCH_STREAM_UNKNOWN=$FM_BRANCH_NONSTREAM
  [ "$FM_BRANCH_STREAM_UNKNOWN" -le "$FM_BRANCH_NONSTREAM" ] || FM_BRANCH_STREAM_UNKNOWN=$FM_BRANCH_NONSTREAM
}

# Both reads in one call, for a caller that holds no lock (bin/fm-branch-cap.sh). Returns 1 only when
# fm_project_branch_prs does.
fm_project_branches() {  # <project-lock> <project-dir> <first-state> <own-id>
  fm_project_branch_prs "$2" || return 1
  fm_project_branch_records "$@"
}
