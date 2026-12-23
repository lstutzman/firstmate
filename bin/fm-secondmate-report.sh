#!/usr/bin/env bash
# fm-secondmate-report.sh - append a correlated parent report, an uncorrelated line or a landing return.
#
# A secondmate answering a marked from-firstmate request must report on the
# parent status channel with the request's corr=<id> token
# (docs/secondmate-parent-channel.md); this helper writes that line.
#
# The write destination is mechanical: this helper never takes a status path.
# It resolves the parent channel through fm_parent_channel_destination
# (bin/fm-parent-channel-lib.sh): a local mate writes the parent home's
# state/<id>.status, and a remote mate writes this home's
# state/parent-replies.status. Call it from the secondmate home with FM_HOME
# set to that home.
#
# The verb says the request was answered, not that the work behind it is
# finished. With config/reply-child-state present in this home, --task <child>
# names the child task the request concerns: the helper
# reads that child's current state through bin/fm-crew-state.sh in this home and
# appends it to the line as "child=<id> child-state=<verdict>", which the parent
# records beside the request outcome (bin/fm-pending-reply-lib.sh). A child
# that cannot be read has the verdict unknown. Without --task naming a plain
# task id, the line carries no marker and the parent records unknown.
# Without config/reply-child-state, the helper emits its original line with no child marker
# and accepts only the original arguments. The parent opts in separately to
# recording the result (docs/configuration/secondmates-and-offices.md).
#
# Usage:
#   fm-secondmate-report.sh [--task <child>] <verb> <corr_id> <note...>
#   fm-secondmate-report.sh [--task <child>] --doc <verb> <corr_id> <doc-path> <note...>
#   fm-secondmate-report.sh --pr-return <GitHub PR URL> <one-line cause>
#   fm-secondmate-report.sh --line "<state> [tags]: <text>"
#
# --line is the mate's own uncorrelated line (a blocker, a decision, a wait, a
# finish with no marked request behind it). It takes no corr id and no path. The
# first word must be a status state bin/fm-classify-lib.sh recognizes, or it is
# refused with exit 2; a line that commits ("from now on") with no [commitment=<id>]
# mark is refused with exit 2 as below; a line with no [at=<epoch>] is stamped,
# and one whose [at=...] tag is not a valid epoch is refused with exit 2;
# and the line is appended through bin/fm-parent-channel-lib.sh, followed by the
# opt-in fleet ledger (config/fleet-ledger) and the opt-in fast-wake doorbell.
#
# <corr_id> is the 16 hex characters after "corr=" in the marked request. When
# it is wrong or missing and the parent's pending-reply records are readable
# (a local mate), the refusal names the open expected id and prints the
# corrected command to rerun, so a retry is one step.
#
# A correlated report that commits ("from now on") with no [commitment=<id>] mark
# is refused with exit 2 before anything is written
# (bin/fm-commitment-refuse-lib.sh), so the request stays open for a retry.
#
# Examples:
#   fm-secondmate-report.sh done abcdef0123456789 "audit clean"
#   fm-secondmate-report.sh --task repack-panels done abcdef0123456789 "spinner fix verified"
#   fm-secondmate-report.sh --doc done abcdef0123456789 data/x/report.md "see report"
#   The first appends: done [corr=abcdef0123456789]: audit clean (via-helper)
set -eu

CALLER_FM_HOME=${FM_HOME:-}
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=bin/fm-pending-reply-lib.sh
. "$SCRIPT_DIR/fm-pending-reply-lib.sh"
# shellcheck source=bin/fm-parent-channel-lib.sh
. "$SCRIPT_DIR/fm-parent-channel-lib.sh"
# shellcheck source=bin/fm-commitment-refuse-lib.sh
. "$SCRIPT_DIR/fm-commitment-refuse-lib.sh"

# The source is this merger's inbox, including taken and archived handoffs.
# If there is no matching machine-delivered handoff or its owner is ambiguous,
# leave the return on the parent channel for manual relay.
pr_return_owner() (  # <inbox> <merger> <url>
  # shellcheck source=/dev/null
  . "$SCRIPT_DIR/fm-task-inbox-lib.sh"
  local inbox=$1 merger=$2 url=$3 file message first metadata owner='' candidate expected
  local marker_re='^delivery=[a-f0-9]{16} '
  expected=$(fm_merge_handoff_line "$merger" "$url")
  for file in "$inbox"/*.msg "$inbox"/handled/*.msg "$inbox"/archive/*.msg; do
    [ -f "$file" ] && [ ! -L "$file" ] || continue
    grep -Fq -- "$url is ready to merge" "$file" || continue
    message=$(fm_task_inbox_body "$file") || continue
    first=${message%%$'\n'*}
    [[ $first == "$FM_FROMFIRST_MARK"* ]] || continue
    first=${first#"$FM_FROMFIRST_MARK"}
    [[ $first =~ $marker_re ]] || continue
    _fm_status_untimed "${first#* }" first
    [ "$first" = "$expected" ] || continue
    metadata=${message#*$'\n'}
    metadata=${metadata%%$'\n'*}
    [[ $metadata == owner-home=* ]] || continue
    candidate=${metadata#owner-home=}
    _fm_parent_channel_id_valid "$candidate" && [ "$candidate" != "$merger" ] || continue
    [ -z "$owner" ] || [ "$owner" = "$candidate" ] || return 1
    owner=$candidate
  done
  [ -n "$owner" ] || return 1
  printf '%s\n' "$owner"
)

# A return waits on the owner home, not on the captain, so it is a paused wait
# and never a blocked or needs-decision line: it opens no decision, so nothing
# counts it as a captain ask, while bin/fm-classify-lib.sh still surfaces it to
# the parent, which relays it (docs/configuration/projects-and-forges.md owns
# the line's shape).
report_pr_return() {  # <url> <cause>
  local url=$1 cause merger state dest inbox owner='' line dep number
  local LC_ALL=C
  local github_pr='^https://github[.]com/([A-Za-z0-9._-]+)/([A-Za-z0-9._-]+)/pull/([0-9]+)$'
  if ! [[ $url =~ $github_pr ]]; then
    printf '%s\n' 'error: --pr-return requires a GitHub pull request URL' >&2
    return 1
  fi
  number=${BASH_REMATCH[3]} dep="pr/${BASH_REMATCH[1]}/${BASH_REMATCH[2]}/$number"
  cause=$(fm_parent_channel_clean_note "$2")
  if [[ $cause != *[![:space:]]* || $cause == *[[:cntrl:]]* ]]; then
    printf '%s\n' 'error: --pr-return requires a one-line cause' >&2
    return 1
  fi
  cause=${cause#"${cause%%[![:space:]]*}"}
  state=${FM_STATE_OVERRIDE:-$CALLER_FM_HOME/state}
  if [ -z "$CALLER_FM_HOME" ] || ! merger=$(fm_parent_channel_home_id "$CALLER_FM_HOME") \
    || ! dest=$(fm_parent_channel_destination "$CALLER_FM_HOME" "$state"); then
    printf '%s\n' 'error: --pr-return requires FM_HOME for a secondmate with a parent channel' >&2
    return 1
  fi
  fm_secondmate_parent_record_parse "$CALLER_FM_HOME/.fm-secondmate-parent" || return 1
  case "$FM_SECONDMATE_PARENT_ROUTE" in
    local) inbox="$FM_SECONDMATE_PARENT_HOME/state/$merger.inbox" ;;
    remote) inbox="$CALLER_FM_HOME/state/parent-route/$merger.inbox" ;;
  esac
  case "${FM_TASK_INBOX:-}" in */"$merger.inbox") inbox=$FM_TASK_INBOX ;; esac
  owner=$(pr_return_owner "$inbox" "$merger" "$url") || owner=''
  if [ -z "$owner" ]; then
    cause="$cause (parent relay required because the handoff did not identify an owner home)"
  fi
  line=$(status_stamp_line "paused [key=pr-return-$number] [cause=external] [dep=$dep]: ${owner:+[handoff=$owner] }$url returned: $cause")
  if [ -n "$owner" ] && [ "$FM_SECONDMATE_PARENT_ROUTE" = local ]; then
    if fm_merge_handoff_deliver "$FM_SECONDMATE_PARENT_HOME" "$owner" "$line" "$merger:$line" \
      "${FM_REMOTE_REPLY_HANDOFF_BUDGET:-10}" "$SCRIPT_DIR/fm-send.sh"; then
      line=$(status_stamp_line "working: PR return delivered to home $owner inbox: $url")
    else
      line="$line (parent relay required because delivery to owner home $owner was unconfirmed)"
    fi
  fi
  fm_parent_channel_append "$dest" "$line"
}

# One uncorrelated line from the mate: the same destination, commitment refusal,
# stamp and append as a correlated report, with no pending-reply guard behind it.
report_line() {  # <line>
  local line=$1 verb home state dest dest_state dest_cfg
  case "$line" in *$'\n'* | *$'\r'*) echo "error: --line takes one line" >&2; return 2 ;; esac
  case "$line" in *:*) ;; *) echo "error: --line needs '<state> [tags]: <text>'" >&2; return 2 ;; esac
  status_line_verb "$line" verb
  if ! _fm_status_verb_recognized "$verb"; then
    echo "error: '${verb:-$line}' is not a status state; the line must start with working, needs-decision, blocked, ${FM_CLASSIFY_PAUSED_VERB:-$FM_CLASSIFY_PAUSED_VERB_DEFAULT}, done, failed, resolved or note" >&2
    return 2
  fi
  case "${line#*:}" in *[![:space:]]*) ;; *) echo "error: --line needs text after the colon" >&2; return 2 ;; esac
  fm_commitment_refuse "$line" || return 2
  line=$(status_stamp_line "$line")
  if ! status_line_at_epoch "$line" >/dev/null; then
    echo "error: the line has no usable time stamp; leave the [at=...] tag out and the command writes it" >&2
    return 2
  fi
  home=$CALLER_FM_HOME
  if [ -z "$home" ]; then
    echo "error: FM_HOME is required so the helper can resolve the parent channel" >&2
    return 1
  fi
  state="${FM_STATE_OVERRIDE:-$home/state}"
  if ! dest=$(fm_parent_channel_destination "$home" "$state") || [ -z "$dest" ]; then
    echo "error: cannot resolve the parent channel from this home (not a seeded secondmate?)" >&2
    return 1
  fi
  fm_parent_channel_append "$dest" "$line" || return 1
  dest_state=${dest%/*}
  dest_cfg="${dest_state%/*}/config"
  if [ -e "$dest_cfg/fleet-ledger" ]; then
    "$SCRIPT_DIR/fm-fleet-ledger.sh" appended "$dest_cfg" "$dest" >/dev/null 2>&1 || true
  fi
  # shellcheck source=bin/fm-watch-doorbell.sh
  . "$SCRIPT_DIR/fm-watch-doorbell.sh"
  fm_watcher_ring_doorbell "$dest_state" "$dest_cfg" >/dev/null 2>&1 || true
}

CHILD_RESULTS=0
TASK_USAGE=
if fm_pending_reply_child_result_enabled "$CALLER_FM_HOME"; then
  CHILD_RESULTS=1
  TASK_USAGE='[--task <child>] '
fi

# Print, best effort, the open correlation ids the parent expects from this
# mate and the command to rerun. Falls back to a generic hint when the parent's
# records are not readable from here (a remote mate, or an unseeded home).
corr_hint() {  # <rerun-head> <rerun-tail>
  local head=$1 tail=$2 home=${FM_HOME:-} state id dir rec c ids=
  if [ -n "$home" ]; then
    state="${FM_STATE_OVERRIDE:-$home/state}"
    if fm_parent_channel_destination "$home" "$state" >/dev/null 2>&1 \
      && id=$(fm_parent_channel_home_id "$home" 2>/dev/null) \
      && [ "$FM_PARENT_CHANNEL_ROUTE" = local ]; then
      dir=$(fm_pending_reply_dir "$FM_SECONDMATE_PARENT_HOME/state")
      for rec in "$dir"/*; do
        [ -f "$rec" ] || continue
        [ "$(fm_pending_reply_get "$rec" task_id)" = "$id" ] || continue
        [ -z "$(fm_pending_reply_get "$rec" resolved_epoch)" ] || continue
        ids="$ids $(fm_pending_reply_get "$rec" corr_id)"
      done
    fi
  fi
  if [ -n "$ids" ]; then
    for c in $ids; do
      echo "hint: the open request from the parent expects corr=$c; rerun: $0 $head $c $tail" >&2
    done
  else
    echo "hint: take <corr_id> from the marked request's corr=<id> token; rerun: $0 $head <corr_id> $tail" >&2
  fi
}

usage() {
  cat <<EOF >&2
Usage:
  fm-secondmate-report.sh ${TASK_USAGE}<verb> <corr_id> <note...>
  fm-secondmate-report.sh ${TASK_USAGE}--doc <verb> <corr_id> <doc-path> <note...>
  fm-secondmate-report.sh --pr-return <GitHub PR URL> <one-line cause>
  fm-secondmate-report.sh --line "<state> [tags]: <text>"
Example (appends: done [corr=<id>]: audit clean (via-helper)):
  fm-secondmate-report.sh done abcdef0123456789 "audit clean"
EOF
  exit 2
}

if [ "${1:-}" = --line ]; then
  [ "$#" -eq 2 ] || usage
  rc=0
  report_line "$2" || rc=$?
  exit "$rc"
fi

if [ "${1:-}" = --pr-return ]; then
  [ "$#" -eq 3 ] || usage
  report_pr_return "$2" "$3"
  exit
fi

DOC_MODE=0
CHILD=
if [ "$CHILD_RESULTS" = 1 ]; then
  while [ $# -gt 0 ]; do
    case "$1" in
      --doc) DOC_MODE=1; shift ;;
      --task)
        [ $# -ge 2 ] && [ -n "$2" ] || usage
        CHILD=$2
        shift 2
        ;;
      *) break ;;
    esac
  done
elif [ "${1:-}" = "--doc" ]; then
  DOC_MODE=1
  shift
fi

[ $# -ge 2 ] || usage
VERB=$1
CORR=$2
shift 2

CORR_PREFIXED=0
case "$CORR" in
  corr=*) CORR=${CORR#corr=}; CORR_PREFIXED=1 ;;
esac
case "$CORR" in
  [a-fA-F0-9][a-fA-F0-9][a-fA-F0-9][a-fA-F0-9][a-fA-F0-9][a-fA-F0-9][a-fA-F0-9][a-fA-F0-9][a-fA-F0-9][a-fA-F0-9][a-fA-F0-9][a-fA-F0-9][a-fA-F0-9][a-fA-F0-9][a-fA-F0-9][a-fA-F0-9]) ;;
  *)
    echo "error: corr_id must be 16 hex characters (got '$CORR')" >&2
    if [ "$CORR_PREFIXED" = 0 ] && [ -n "$CORR" ]; then
      case "$CORR" in
        *[!a-fA-F0-9]*) set -- "$CORR" "$@" ;;
        *) [ "${#CORR}" -ge 8 ] || set -- "$CORR" "$@" ;;
      esac
    fi
    if [ "$DOC_MODE" = 1 ]; then
      if [ $# -ge 1 ]; then
        doc=$1
        shift
        corr_hint "${CHILD:+--task $CHILD }--doc $VERB" "$doc${*:+ \"$*\"}"
      else
        corr_hint "${CHILD:+--task $CHILD }--doc $VERB" "<doc-path> \"<note>\""
      fi
    else
      corr_hint "${CHILD:+--task $CHILD }$VERB" "\"${*:-<note>}\""
    fi
    exit 1
    ;;
esac

if [ "$DOC_MODE" = 1 ]; then
  [ $# -ge 1 ] && [ -n "$1" ] || usage
else
  [ $# -ge 1 ] && [ -n "$*" ] || usage
fi

HOME_DIR=$CALLER_FM_HOME
case "$HOME_DIR" in
  '')
    echo "error: FM_HOME is required so the helper can resolve the parent channel" >&2
    exit 1
    ;;
esac
STATE_DIR="${FM_STATE_OVERRIDE:-$HOME_DIR/state}"

DESTINATION=
DEST_RC=0
DESTINATION=$(fm_parent_channel_destination "$HOME_DIR" "$STATE_DIR") || DEST_RC=$?
if [ "$DEST_RC" -ne 0 ] || [ -z "$DESTINATION" ]; then
  echo "error: cannot resolve the parent channel from this home (not a seeded secondmate?)" >&2
  exit 1
fi

# The child's state is read last, immediately before the line is written.
CHILD_MARKER=
if fm_pending_reply_child_id_valid "$CHILD"; then
  CHILD_STATE=unknown
  CHILD_RAW=$(FM_HOME="$HOME_DIR" "$SCRIPT_DIR/fm-crew-state.sh" "$CHILD" 2>/dev/null | head -1) || true
  case "$CHILD_RAW" in
    'state: '*) CHILD_STATE=${CHILD_RAW#state: }; CHILD_STATE=${CHILD_STATE%% *} ;;
  esac
  CHILD_MARKER=" $(fm_pending_reply_child_marker "$CHILD" "$CHILD_STATE")"
fi

token=$(fm_pending_reply_corr_token "$CORR")
if [ "$DOC_MODE" = 1 ]; then
  DOC_PATH=$1
  shift
  NOTE=$*
  if [ -n "$NOTE" ]; then
    printf -v line '%s [%s]: %s (%s via-helper%s)' "$VERB" "$token" "$NOTE" "$DOC_PATH" "$CHILD_MARKER"
  else
    printf -v line '%s [%s]: %s (via-helper%s)' "$VERB" "$token" "$DOC_PATH" "$CHILD_MARKER"
  fi
else
  NOTE=$*
  printf -v line '%s [%s]: %s (via-helper%s)' "$VERB" "$token" "$NOTE" "$CHILD_MARKER"
fi
fm_commitment_refuse "$line" || exit 2
mkdir -p "$(dirname "$DESTINATION")" 2>/dev/null || true
if [ ! -d "$(dirname "$DESTINATION")" ]; then
  echo "error: cannot create parent directory for status file '$DESTINATION'" >&2
  exit 1
fi
fm_parent_channel_append "$DESTINATION" "$(status_stamp_line "$line")" || exit 1
dest_state=${DESTINATION%/*}
dest_cfg="${dest_state%/*}/config"
# shellcheck source=bin/fm-watch-doorbell.sh
. "$SCRIPT_DIR/fm-watch-doorbell.sh"
fm_watcher_ring_doorbell "$dest_state" "$dest_cfg" >/dev/null 2>&1 || true
