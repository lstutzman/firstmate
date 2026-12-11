#!/usr/bin/env bash
# fm-parent-channel-lib.sh - the one owner of a secondmate home's parent channel.
#
# WHY THIS EXISTS. A secondmate is a firstmate in its own home, and nobody reads
# its chat: the captain and the main firstmate see only what is appended to the
# parent channel. A mate can satisfy AGENTS.md's address rule in local chat
# while skipping the charter's return-channel instruction, so a PR-ready result,
# finding, decision, blocker, or failure never reaches the parent.
# Four such misses were observed on 2026-09-02 across two mate homes; the
# watcher had delivered the parent's request each time and the work was done.
# The problem is therefore not one missed PR notice but every captain-facing
# outcome that depends on the model remembering to write to the channel.
# The fix is structural: every script that RECORDS a captain-facing outcome in a
# mate home publishes it on the parent channel itself, so delivery never
# depends on the model. This library owns where that channel lives and how a
# line is appended to it. The publishers are:
#   - bin/fm-inactive-reconcile.sh   a direct child's terminal done or failed
#                                    ledger line, on every watcher poll, plus
#                                    the silent-ledger inactive-outcome fallback
#   - bin/fm-pr-check.sh             a registered PR-ready line carrying the
#                                    canonical URL, and the merge handoff of a
#                                    project another home merges
#   - bin/fm-captain-hold.sh         a task held for the captain and its answer
#   - bin/fm-merge-outcome-lib.sh    a merged PR
#   - bin/fm-teardown.sh             the child's final ledger line, refusing to
#                                    remove the child while it is undelivered
#   - bin/fm-secondmate-report.sh     a marked request's correlated answer,
#                                    with this resolver choosing its destination
#   - bin/fm-inbox.sh                machine-service notices and blockers
# The mate's own appends are reserved for judgement (bin/fm-brief.sh charter).
# docs/secondmate-parent-channel.md records the design and its coverage.
#
# THE CHANNEL. It is resolved from the home's own durable identity and parent
# binding, never from a caller's choice:
#   - the .fm-secondmate-home marker names the mate's id in its parent home;
#   - the .fm-secondmate-parent record (bin/fm-secondmate-parent-lib.sh) names
#     the route: a local route reports into the parent home's
#     state/<mate-id>.status, a remote route into this home's own
#     state/parent-replies.status, which the parent's remote reply adapter
#     mirrors line for line into that same parent file
#     (docs/remote-secondmates.md).
# The parent watcher classifies lines there exactly as it classifies any
# crewmate's status stream, so a captain-relevant line becomes a parent wake.
#
# Line syntax and retry equivalence are owned by fm-classify-lib.sh.
# An existing destination must be a regular, non-symlinked file; a missing one
# is created with its directory.
#
# Return codes, shared by every entry point that resolves the channel:
#   0  resolved, or appended / already present
#   1  this is a main home (no .fm-secondmate-home marker): nothing to report
#   2  the identity marker exists but is unusable (symlink, NUL, bad id)
#   3  the parent binding is missing or unreadable
#   4  the append itself failed
# A caller that has already recorded the outcome locally must surface a
# non-zero return rather than treat it as delivered.
#
# Sourced by the publishers above and by tests. No side effects on source.

_FM_PARENT_CHANNEL_LIB_DIR="$(d=${BASH_SOURCE[0]%/*}; [ "$d" != "${BASH_SOURCE[0]}" ] || d=.; cd "${d:-/}" && pwd)"
# shellcheck source=bin/fm-secondmate-parent-lib.sh
. "$_FM_PARENT_CHANNEL_LIB_DIR/fm-secondmate-parent-lib.sh"
# shellcheck source=bin/fm-classify-lib.sh
. "$_FM_PARENT_CHANNEL_LIB_DIR/fm-classify-lib.sh"

# shellcheck disable=SC2034 # Output globals read by sourcing callers.
FM_PARENT_CHANNEL_ID=
# shellcheck disable=SC2034 # Output globals read by sourcing callers.
FM_PARENT_CHANNEL_ROUTE=

# A mate id is used as a file-name component in the parent home, so it is
# accepted only when it is path-safe: no empty value, leading dot, slash, or
# character outside [A-Za-z0-9._-].
_fm_parent_channel_id_valid() {  # <id>
  local id=${1-}
  local LC_ALL=C
  case "$id" in
    ''|.*|*/*|*[!A-Za-z0-9._-]*) return 1 ;;
  esac
}

# The secondmate identity of <home>, printed, or non-zero for a main home (1)
# or an unusable identity marker (2).
fm_parent_channel_home_id() {  # <home>
  local home=$1 marker id bytes stripped
  marker="$home/.fm-secondmate-home"
  if [ ! -e "$marker" ] && [ ! -L "$marker" ]; then
    return 1
  fi
  [ -f "$marker" ] && [ ! -L "$marker" ] || return 2
  # Sequential $(), never both in one test: a TERM in the first fires a TERM
  # trap while bash parses the second, which fails under bash 5.2.
  bytes=$(wc -c < "$marker") || return 2
  stripped=$(LC_ALL=C tr -d '\0' < "$marker" | wc -c) || return 2
  [ "$bytes" -eq "$stripped" ] || return 2
  id=$(cat "$marker" 2>/dev/null) || return 2
  _fm_parent_channel_id_valid "$id" || return 2
  printf '%s\n' "$id"
}

# Resolve the channel destination for <home> whose state dir is <state>.
# Prints the destination path and sets FM_PARENT_CHANNEL_ID and
# FM_PARENT_CHANNEL_ROUTE. Returns 1 for a main home, 2 for an unusable
# marker, 3 for a missing or unreadable parent binding.
fm_parent_channel_destination() {  # <home> <state>
  local home=$1 state=$2 id rc=0
  FM_PARENT_CHANNEL_ID=
  FM_PARENT_CHANNEL_ROUTE=
  id=$(fm_parent_channel_home_id "$home") || rc=$?
  [ "$rc" -eq 0 ] || return "$rc"
  fm_secondmate_parent_record_parse "$home/.fm-secondmate-parent" || return 3
  case "$FM_SECONDMATE_PARENT_ROUTE" in
    local)
      [ -n "$FM_SECONDMATE_PARENT_HOME" ] || return 3
      # shellcheck disable=SC2034 # Output globals read by sourcing callers.
      FM_PARENT_CHANNEL_ID=$id
      # shellcheck disable=SC2034 # Output globals read by sourcing callers.
      FM_PARENT_CHANNEL_ROUTE=local
      printf '%s/state/%s.status\n' "$FM_SECONDMATE_PARENT_HOME" "$id"
      ;;
    remote)
      # shellcheck disable=SC2034 # Output globals read by sourcing callers.
      FM_PARENT_CHANNEL_ID=$id
      # shellcheck disable=SC2034 # Output globals read by sourcing callers.
      FM_PARENT_CHANNEL_ROUTE=remote
      printf '%s/parent-replies.status\n' "$state"
      ;;
    *) return 3 ;;
  esac
}

# The outbound parent-channel status path that lives INSIDE <state>, printed,
# when <home> is a remote mate; non-zero for a main home, a local mate, or an
# unusable identity or binding. Only the remote route resolves the channel into
# the mate's own state dir, so parent-replies.status there is the mate's parent
# channel rather than a self-home task status file: a home's own status scans
# and decision folds exclude exactly this resolved path (the same special case
# fm-pending-reply-lib.sh's wrong-home detection applies). A local mate's
# channel lives in the parent home's state/<id>.status, which the parent's
# scans must keep classifying, so only the remote route resolves here.
fm_parent_channel_outbound_status() {  # <home> <state>
  local home=$1 state=$2 destination rc=0
  destination=$(fm_parent_channel_destination "$home" "$state") || rc=$?
  [ "$rc" -eq 0 ] || return 1
  # The substitution above ran the resolver in a subshell, so its route global
  # died with it; resolve once more in this shell (stdout discarded, the same
  # shape fm-pending-reply-lib.sh's wrong-home detection uses) so the route
  # check reads the resolver's own verdict rather than re-deriving it.
  fm_parent_channel_destination "$home" "$state" >/dev/null || return 1
  [ "$FM_PARENT_CHANNEL_ROUTE" = remote ] || return 1
  printf '%s\n' "$destination"
}

# Fold <text> onto one bounded line, so a note copied from a child ledger or a
# hold reason cannot break the channel's line framing.
fm_parent_channel_clean_note() {  # <text>
  printf '%s' "$1" | LC_ALL=C tr '\t\r\n' '   ' | cut -c1-1200
}

# Append <line> even when an identical line is already there, for a caller
# whose own record proves the event is new. The caller stamps it.
fm_parent_channel_append() {  # <path> <line>
  local path=$1 line=$2
  local return_key=' \[key=(pr-return-|return-[0-9])'
  local return_body='^(\[handoff=[^] ]+\] )?https://[^ ]+ returned: '
  if [[ $line == working:* || $line == 'working '* ]] \
    && [[ ${line%%:*} =~ $return_key || ${line#*: } =~ $return_body ]]; then
    printf '%s\n' 'error: write PR returns as paused [key=pr-return-<n>] [cause=external] [dep=pr/<owner>/<repo>/<n>]: [handoff=<owner-home>] <url> returned: <cause>' >&2
    return 1
  fi
  if [ -e "$path" ] || [ -L "$path" ]; then
    [ -f "$path" ] && [ ! -L "$path" ] || return 1
  else
    mkdir -p "$(dirname "$path")" || return 1
  fi
  printf '%s\n' "$line" >> "$path"
}

# Append <line> once, using fm-classify-lib.sh's retry contract. Time-insensitive:
# the caller declaring a new event is the one that stamps it. With <key>, the
# line is compared only against that key's latest line, not the whole history.
fm_parent_channel_append_once() {  # <path> <line> [key]
  local path=$1 line=$2 key=${3:-} latest wanted
  if [ -f "$path" ] && [ ! -L "$path" ]; then
    if [ -n "$key" ]; then
      _fm_parent_channel_latest_for_key "$path" "$key" latest
      _fm_status_untimed "$line" wanted
      [ "$latest" != "$wanted" ] || return 0
    elif status_event_recorded "$path" "$line"; then
      return 0
    fi
  fi
  fm_parent_channel_append "$path" "$line"
}

# The unstamped line that hands <pr-url> to merger home <home>, the one owner of
# the handoff that bin/fm-pr-check.sh publishes and bin/fm-pr-merge.sh prints on
# its merger refusal; <suffix> is appended after "is ready to merge". It is an
# open keyed blocked line, never a needs-decision: a handoff waits on another
# home, not on the captain, so it must not read as a captain ask, yet a line
# that stays on the parent channel stays open until the PR merges. For a GitHub
# PR URL it carries [dep=pr/<owner>/<repo>/<n>], so bin/fm-decision-sweep.sh
# settles it then; a delivered handoff is replaced by a silent working line.
fm_merge_handoff_line() {  # <home> <pr-url> [suffix]
  local dep='' rest=${2#https://github.com/}
  if [ "$rest" != "$2" ] && [[ $rest =~ ^([A-Za-z0-9._-]+)/([A-Za-z0-9._-]+)/pull/([0-9]+)$ ]]; then
    dep=" [dep=pr/${BASH_REMATCH[1]}/${BASH_REMATCH[2]}/${BASH_REMATCH[3]}]"
  fi
  printf 'blocked [key=merge-handoff-%s] [cause=external]%s: [handoff=%s] %s is ready to merge%s' \
    "${2##*/}" "$dep" "$1" "$2" "${3:-}"
}

# Deliver merge handoff <line> straight into merger <merger>'s durable inbox,
# through <send-script> (bin/fm-send.sh) run in <parent-home>, where the merger
# must be a recorded secondmate (local or remote, as that home's fm-send routes
# it). The delivery id is a hash of <seed>, so a retry with the same seed is
# idempotent, and --fire-and-forget arms no reply expectation. Each send is
# bounded by <budget> seconds. Non-zero means the delivery was not confirmed:
# the caller keeps the waking keyed line. The two callers are the worker home
# that registers the PR (bin/fm-pr-check.sh, seed "<url> <head>") and the parent
# home that ingests a remote worker home's line (bin/fm-procevent-remote-reply.sh,
# seed the line itself, because the remote line carries no head).
fm_merge_handoff_deliver() {  # <parent-home> <merger> <line> <seed> <budget> <send-script>
  local parent=$1 merger=$2 line=$3 seed=$4 budget=$5 send=$6 id
  _fm_parent_channel_id_valid "$merger" || return 1
  grep -qx 'kind=secondmate' "$parent/state/$merger.meta" 2>/dev/null || return 1
  id=$(printf '%s' "$seed" | LC_ALL=C sha256sum | cut -c1-16) || return 1
  [ -n "$id" ] || return 1
  env -u FM_STATE_OVERRIDE -u FM_CONFIG_OVERRIDE FM_HOME="$parent" FM_SEND_REMOTE_BUDGET="$budget" \
    "$send" "fm-$merger" --fire-and-forget "$id" "$line" >/dev/null 2>&1
}

# The forward handoff inbox record carries the origin alongside the canonical
# line. Return tooling reads that record, including after it has been taken.
fm_merge_handoff_message() {  # <line> <owner-home> <pr-url>
  printf '%s' "$1"
  if [[ $1 == *' [dep=pr/'* ]]; then
    printf '\nowner-home=%s\nTo return this PR, run bin/fm-secondmate-report.sh --pr-return %q %q' \
      "$2" "$3" '<one-line cause>'
  fi
}

# Return the destination and URL only when the key and dependency both name
# the same PR. A parent-only return has no handoff tag and never parses here.
# The older blocked spelling, still written by a remote merger home on an older
# release, routes the same way.
fm_pr_return_route() {  # <status-line> -> <owner-home> <pr-url>
  local LC_ALL=C
  local re='^(paused|blocked) \[key=pr-return-([0-9]+)\] \[cause=external\] \[dep=(pr/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+/[0-9]+)\]( \[at=[0-9]+\])?: \[handoff=([A-Za-z0-9_-][A-Za-z0-9._-]*)\] (https://[^[:space:][:cntrl:]]+) returned: [^[:space:][:cntrl:]][^[:cntrl:]]*$'
  [[ $1 =~ $re ]] || return 1
  local number=${BASH_REMATCH[2]} dep=${BASH_REMATCH[3]} owner=${BASH_REMATCH[5]} url=${BASH_REMATCH[6]}
  [ "${url##*/}" = "$number" ] && [ "$(status_dep_pr_url "$dep")" = "$url" ] || return 1
  printf '%s %s\n' "$owner" "$url"
}

# The untimed last line of <path> that states decision key <key>, into
# <out-var>; empty when none does. The fold reads a key's latest line as its
# state, so this is the line a keyed append compares against.
_fm_parent_channel_latest_for_key() {  # <path> <key> <out-var>
  local __fm_pc_line __fm_pc_last=''
  if [ -f "$1" ]; then
    while IFS= read -r __fm_pc_line || [ -n "$__fm_pc_line" ]; do
      [ "$(_fm_decision_key "$__fm_pc_line" '')" = "$2" ] || continue
      _fm_status_untimed "$__fm_pc_line" __fm_pc_last
    done < <(grep -F "[key=$2]" "$1" || true)
  fi
  printf -v "$3" '%s' "$__fm_pc_last"
}

# Publish one parent-facing line from <home>. See the return codes above.
# With <key>, the line is a keyed state update: it is suppressed only when it
# repeats that key's latest line, so a state that returns to an earlier value
# (a hold re-dated A -> B -> A) is still delivered.
fm_parent_channel_report() {  # <home> <state> <line> [key]
  local home=$1 state=$2 line=$3 key=${4:-} destination rc=0
  destination=$(fm_parent_channel_destination "$home" "$state") || rc=$?
  [ "$rc" -eq 0 ] || return "$rc"
  fm_parent_channel_append_once "$destination" "$(status_stamp_line "$line")" "$key" || return 4
}
