#!/usr/bin/env bash
# fm-status.sh - a worker's status line, built and checked in code.
#
# Usage: fm-status.sh <task-id> <state> [--key <slug>] [--cause <cause>] [--dep <kind>/<ref>]
#                     [--probed <result> | --probe-unsafe <why> | --approval]
#                     [--wait-job --wait-log <path> --wait-marker <text> [--wait-host <host>]] [--until <YYYY-MM-DDTHH:MMZ>] [--corr <16-hex>] "<one short line>"
#
# Appends one line to <state>/<task-id>.status, rings the opt-in fast-wake doorbell (config/watch-fast-wake),
# then tells the opt-in fleet ledger (docs/fleet-ledger.md) when config/fleet-ledger exists, exactly as a worker's hand-written
# append does. The line reads:
#   <state> [key=<slug>] [cause=<cause>] [dep=<dep>] [wait=job] [corr=<id>] [at=<epoch>]: <text>[; until <time>]
# The stamp is the clock's own epoch (status_stamp_line), so a worker never types one.
# bin/fm-classify-lib.sh owns the grammar; this script only checks a line against it and refuses a
# malformed one with exit 2 before anything is written:
#   - the state must be working, needs-decision, blocked, done, failed, resolved, note or the configured
#     pause verb (FM_CLASSIFY_PAUSED_VERB, default paused);
#   - --cause takes policy, credential, sudo, tool, decision, physical or external, on blocked,
#     needs-decision and the pause verb only;
#   - --dep takes <kind>/<ref> in the A-Za-z0-9._/- charset, on blocked, needs-decision and the pause verb;
#   - --wait-job is for the pause verb only (a declared wait on the worker's own background job), and it
#     takes --wait-log and --wait-marker: a bare --wait-job is refused (FLEET-934), because this script runs
#     as a plain subprocess and cannot see a harness's task list, and a job started with a shell `&` wakes
#     nothing when it ends. The worker runs the job with run_in_background or a Monitor task, writing a log
#     that ends with a done marker, and names both here so the watcher can wake it;
#   - --wait-log and --wait-marker (together, with --wait-job) name the job's log and the text its last line
#     ends with when it is done; --wait-host names the ssh host that holds the log. They write
#     <state>/<task-id>.job-wait (at=, log=, marker=, host=), tied to this line by its at= stamp, so the watcher
#     (bin/fm-watch.sh) can steer the worker once the log ends with the marker or a line of config/job-wait-end-lines (FLEET-798); a marker that ends in a zero result is refused;
#   - --key takes A-Za-z0-9._- only, --corr exactly 16 hex digits, --until a UTC minute that parses and is later than now;
#   - the text is one non-empty line; words that are not options are joined with single spaces, so an
#     unquoted note works. A word starting with a dash is an option, so text that holds one goes after
#     `--` as exactly one quoted argument;
#   - pause-verb text must not start with a typed [wait=job] or [at=<epoch>] tag: the options add them.
#   - --probed, --probe-unsafe and --approval belong on blocked and needs-decision only. A cause credential
#     or policy line whose text reads as a step for the captain is refused without
#     --probed "<what was tried with which agent credential and what came back>" or --probe-unsafe "<why>";
#     the probe text is appended to the line. --approval says the captain gives only a yes/no word and an
#     agent then runs the action. bin/fm-probe-lib.sh owns the rule.
# Home resolution: FM_HOME (default: the code root), with FM_STATE_OVERRIDE and FM_CONFIG_OVERRIDE
# for the state and config directories, as bin/fm-brief.sh resolves them.
# A text that commits ("from now on") with no [commitment=<id>] mark is refused (bin/fm-commitment-refuse-lib.sh).
# Exit codes: 0 appended; 2 refused (nothing written); 1 the append itself failed.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_HOME="${FM_HOME:-$(cd "$SCRIPT_DIR/.." && pwd)}"
# shellcheck source=bin/fm-classify-lib.sh
. "$SCRIPT_DIR/fm-classify-lib.sh"
# shellcheck source=bin/fm-probe-lib.sh
. "$SCRIPT_DIR/fm-probe-lib.sh"
# shellcheck source=bin/fm-commitment-refuse-lib.sh
. "$SCRIPT_DIR/fm-commitment-refuse-lib.sh"

die() {
  echo "fm-status.sh: $*" >&2
  echo "usage: fm-status.sh <task-id> <state> [--key <slug>] [--cause <cause>] [--dep <kind>/<ref>] [--probed <result> | --probe-unsafe <why> | --approval] [--wait-job --wait-log <path> --wait-marker <text> [--wait-host <host>]] [--until <YYYY-MM-DDTHH:MMZ>] [--corr <16-hex>] \"<one short line>\"" >&2
  exit 2
}

[ "$#" -ge 3 ] || die "expected a task id, a state and a line of text"
TASK=$1
STATE_WORD=$2
shift 2
case "$TASK" in
'' | *[!A-Za-z0-9._-]* | -*) die "the task id must be A-Za-z0-9._- and not start with a dash: $TASK" ;;
esac

PAUSED=${FM_CLASSIFY_PAUSED_VERB:-$FM_CLASSIFY_PAUSED_VERB_DEFAULT}
case "$STATE_WORD" in
working | needs-decision | blocked | done | failed | resolved | note) ;;
"$PAUSED") ;;
*) die "unknown state '$STATE_WORD'; use working, needs-decision, blocked, $PAUSED, done, failed, resolved or note" ;;
esac

KEY=''
CAUSE=''
DEP=''
UNTIL=''
CORR=''
WAIT_JOB=0
WAIT_LOG=''
WAIT_MARKER=''
WAIT_HOST=''
PROBED=''
PROBE_UNSAFE=''
APPROVAL=0
TEXT=''
HAVE_TEXT=0
while [ "$#" -gt 0 ]; do
  case "$1" in
  --key | --cause | --dep | --until | --corr | --wait-log | --wait-marker | --wait-host | --probed | --probe-unsafe)
    [ "$#" -ge 2 ] || die "$1 needs a value"
    case "$1" in
    --key) KEY=$2 ;;
    --cause) CAUSE=$2 ;;
    --dep) DEP=$2 ;;
    --until) UNTIL=$2 ;;
    --corr) CORR=$2 ;;
    --wait-log) WAIT_LOG=$2 ;;
    --wait-marker) WAIT_MARKER=$2 ;;
    --wait-host) WAIT_HOST=$2 ;;
    --probed) PROBED=$2 ;;
    --probe-unsafe) PROBE_UNSAFE=$2 ;;
    esac
    shift 2
    ;;
  --approval)
    APPROVAL=1
    shift
    ;;
  --wait-job)
    WAIT_JOB=1
    shift
    ;;
  --)
    [ "$HAVE_TEXT" -eq 0 ] || die "text given before --"
    shift
    [ "$#" -eq 1 ] || die "expected exactly one text argument after --"
    TEXT=$1
    HAVE_TEXT=1
    shift
    ;;
  -*) die "unknown option $1" ;;
  *)
    if [ "$HAVE_TEXT" -eq 0 ]; then TEXT=$1; else TEXT="$TEXT $1"; fi
    HAVE_TEXT=1
    shift
    ;;
  esac
done

[ "$HAVE_TEXT" -eq 1 ] || die "the line of text is missing"
case "$TEXT" in *$'\n'* | *$'\r'*) die "the text must be one line" ;; esac
case "$TEXT" in *[![:space:]]*) ;; *) die "the text is empty" ;; esac
if [ "$STATE_WORD" = "$PAUSED" ]; then
  lead=${TEXT#"${TEXT%%[![:space:]]*}"}
  case "$lead" in
  \[wait=job\]* | \[at=[0-9]*\]*)
    die "the text starts with a status tag; declare the wait with the command and let it add the tag and the stamp: $PAUSED --wait-job --wait-log <log> --wait-marker <marker> --until <YYYY-MM-DDTHH:MMZ> \"<job>\""
    ;;
  esac
fi

waiting=0
case "$STATE_WORD" in blocked | needs-decision | "$PAUSED") waiting=1 ;; esac

if [ -n "$CAUSE" ]; then
  [ "$waiting" -eq 1 ] || die "--cause belongs on blocked, needs-decision or $PAUSED, not $STATE_WORD"
  case "$CAUSE" in
  policy | credential | sudo | tool | decision | physical | external) ;;
  *) die "unknown cause '$CAUSE'; use policy, credential, sudo, tool, decision, physical or external" ;;
  esac
fi
if [ -n "$PROBED$PROBE_UNSAFE" ] || [ "$APPROVAL" -eq 1 ]; then
  case "$STATE_WORD" in blocked | needs-decision) ;; *) die "--probed, --probe-unsafe and --approval belong on blocked or needs-decision, not $STATE_WORD" ;; esac
  case "$PROBED$PROBE_UNSAFE" in *$'\n'* | *$'\r'*) die "the probe text must be one line" ;; esac
fi
if [ -n "$DEP" ]; then
  [ "$waiting" -eq 1 ] || die "--dep belongs on blocked, needs-decision or $PAUSED, not $STATE_WORD"
  case "$DEP" in
  '' | *[!A-Za-z0-9._/-]* | /* | */ | *//*) die "--dep must be <kind>/<ref> in the A-Za-z0-9._/- charset: $DEP" ;;
  */*) ;;
  *) die "--dep must be <kind>/<ref>: $DEP" ;;
  esac
fi
case "$STATE_WORD" in
blocked | needs-decision)
  asks=0
  ! fm_probe_text_asks_action "$TEXT" || asks=1
  fm_probe_gate "$CAUSE" "$asks" "$PROBED" "$PROBE_UNSAFE" "$APPROVAL" || exit 2
  TEXT="${TEXT%"${TEXT##*[![:space:]]}"}$(fm_probe_suffix "$PROBED" "$PROBE_UNSAFE")"
  ;;
esac
if [ "$WAIT_JOB" -eq 1 ] && [ "$STATE_WORD" != "$PAUSED" ]; then
  die "--wait-job belongs on $PAUSED only"
fi
if [ "$WAIT_JOB" -eq 1 ] && [ -z "$WAIT_LOG$WAIT_MARKER" ]; then
  die "$PAUSED --wait-job needs --wait-log <log> --wait-marker <text>: a job you start with a shell & wakes nothing when it ends, and this command cannot see a tracked task. Run the job with Bash run_in_background or a Monitor task, writing a log whose last line ends with a done marker, then declare: $PAUSED --wait-job --wait-log <log> --wait-marker <marker> --until <YYYY-MM-DDTHH:MMZ> \"<job>\""
fi
if [ -n "$WAIT_LOG$WAIT_MARKER$WAIT_HOST" ]; then
  [ "$WAIT_JOB" -eq 1 ] || die "--wait-log, --wait-marker and --wait-host belong with --wait-job"
  [ -n "$WAIT_LOG" ] && [ -n "$WAIT_MARKER" ] || die "--wait-log and --wait-marker go together"
  case "$WAIT_LOG$WAIT_MARKER" in *$'\n'* | *$'\r'*) die "--wait-log and --wait-marker must be one line" ;; esac
  # A failed run ends with another code, so a marker that names success would never be seen.
  if [[ "$WAIT_MARKER" =~ (^|[=:[:space:]])0[[:space:]]*$ ]]; then
    die "--wait-marker must match the last line of a failed run too, so it cannot end in a zero result ('$WAIT_MARKER'). Use text the job prints however it ends, for example HEAVY-DONE, or add your own line with 'echo JOB-ENDED >> <log>' after the job whatever its exit code"
  fi
  case "$WAIT_LOG" in *[!A-Za-z0-9._/+~-]*) die "--wait-log may hold only A-Za-z0-9._/+~- : $WAIT_LOG" ;; esac
  case "$WAIT_HOST" in
  '') ;;
  -* | *[!A-Za-z0-9._@-]*) die "--wait-host must be an ssh host name (A-Za-z0-9._@-, no leading dash): $WAIT_HOST" ;;
  esac
fi
if [ -n "$KEY" ]; then
  _fm_decision_slug_ok "$KEY" || die "--key must be A-Za-z0-9._- and not empty: $KEY"
fi
if [ -n "$CORR" ]; then
  _fm_classify_is_corr_token "corr=$CORR" || die "--corr must be exactly 16 hex digits: $CORR"
fi
if [ -n "$UNTIL" ]; then
  case "$UNTIL" in
  [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]Z) ;;
  *) die "--until must be a UTC minute, YYYY-MM-DDTHH:MMZ: $UNTIL" ;;
  esac
  UNTIL_EPOCH=$(fm_utc_iso_to_epoch "$UNTIL" 2>/dev/null) || die "--until is not a real time: $UNTIL"
  NOW_EPOCH=$(date +%s)
  [ "$UNTIL_EPOCH" -gt "$NOW_EPOCH" ] \
    || die "--until $UNTIL is not in the future (now $(date -u -d "@$NOW_EPOCH" +%Y-%m-%dT%H:%MZ 2>/dev/null || date -u -r "$NOW_EPOCH" +%Y-%m-%dT%H:%MZ)); give a later UTC minute"
  case "$STATE_WORD" in
  "$PAUSED" | blocked | needs-decision) ;;
  *) die "--until belongs on blocked, needs-decision or $PAUSED, not $STATE_WORD" ;;
  esac
  TEXT="${TEXT%"${TEXT##*[![:space:]]}"}; until $UNTIL"
fi
fm_commitment_refuse "$TEXT" || exit 2

HEAD_TAGS=$STATE_WORD
[ -z "$KEY" ] || HEAD_TAGS="$HEAD_TAGS [key=$KEY]"
[ -z "$CAUSE" ] || HEAD_TAGS="$HEAD_TAGS [cause=$CAUSE]"
[ -z "$DEP" ] || HEAD_TAGS="$HEAD_TAGS [dep=$DEP]"
[ "$WAIT_JOB" -eq 0 ] || HEAD_TAGS="$HEAD_TAGS [wait=job]"
[ -z "$CORR" ] || HEAD_TAGS="$HEAD_TAGS [corr=$CORR]"

LINE=$(status_stamp_line "$HEAD_TAGS: $TEXT")
# The stamp is the one thing the clock must supply; a line without it records no time.
status_line_at_epoch "$LINE" >/dev/null || { echo "fm-status.sh: the clock gave no usable time stamp" >&2; exit 1; }

if [ -n "${FM_STATE_OVERRIDE:-}" ]; then STATE_DIR=$FM_STATE_OVERRIDE; else STATE_DIR="$FM_HOME/state"; fi
CONFIG_DIR="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"
STATUS_FILE="$STATE_DIR/$TASK.status"
# The job-wait record goes first, so a watcher that reads it sees a record at least as new as the line;
# the watcher ignores a record whose at= differs from the newest wait line's. A new wait line without
# --wait-log removes the record, so an earlier declaration's log is never read for this one.
if [ "$STATE_WORD" = "$PAUSED" ]; then
  JOB_WAIT_FILE="$STATE_DIR/$TASK.job-wait"
  if [ -n "$WAIT_LOG" ]; then
    printf 'at=%s\nlog=%s\nmarker=%s\nhost=%s\n' "$(status_line_at_epoch "$LINE")" "$WAIT_LOG" "$WAIT_MARKER" "$WAIT_HOST" \
      >"$JOB_WAIT_FILE.tmp.$$" && mv -f "$JOB_WAIT_FILE.tmp.$$" "$JOB_WAIT_FILE" || exit 1
  else
    rm -f "$JOB_WAIT_FILE"
  fi
fi
printf '%s\n' "$LINE" >>"$STATUS_FILE" || exit 1
if [ -e "$CONFIG_DIR/fleet-ledger" ]; then
  "$SCRIPT_DIR/fm-fleet-ledger.sh" appended "$CONFIG_DIR" "$STATUS_FILE" >/dev/null 2>&1 || true
fi
# The opt-in fast-wake doorbell (config/watch-fast-wake) is rung by every status writer, as
# bin/fm-secondmate-report.sh does for a secondmate's lines; with it off, this writes nothing.
# shellcheck source=bin/fm-watch-doorbell.sh
. "$SCRIPT_DIR/fm-watch-doorbell.sh"
fm_watcher_ring_doorbell "$STATE_DIR" "$CONFIG_DIR" >/dev/null 2>&1 || true
exit 0
