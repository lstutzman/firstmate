#!/usr/bin/env bash
# fm-task-inbox-lib.sh - the per-task steering inbox: durable records plus a
# constant doorbell.
#
# ONE owner of the steering-inbox contract: the record format, sequence
# allocation, the idempotent re-enqueue dedup, the handled/ acknowledgement,
# the self-describing doorbell line, and the watcher's re-ring ladder policy.
# bin/fm-send.sh writes and rings locally, the host-local remote steer leg
# (bin/fm-remote-secondmate-control.sh cmd_send) writes idempotently and rings
# the pointer doorbell on the remote host, bin/fm-watch.sh polls and re-rings, and the brief
# scaffold (bin/fm-brief.sh) names bin/fm-task-inbox.sh take, the worker's
# one read-and-acknowledge command; none of them restates the format.
#
# Design (captain-adopted, data/fm-send-reliability-reframe-s1/report.md): the
# payload moves to the filesystem, which is reliable; the backend endpoint carries
# only a short doorbell line: a constant pointer, or for an inline steer (below)
# the short body itself. While the endpoint remains available, that
# line does not need to be reliable because ringing it again is free. A
# duplicated doorbell is a no-op by construction (the worker finds the inbox
# empty or already handled), and a swallowed doorbell is detected by the
# absence of the worker's acknowledgement and re-rung on a bounded schedule.
# A positively dead or missing endpoint bypasses that schedule without being
# submitted to, and its unhandled record surfaces through the ordinary stale wake
# into stuck-crewmate-recovery.
#
# Layout under <state-dir>:
#   <task>.inbox/NNN.msg       one durable steer, numeric sequence, atomic rename
#   <task>.inbox/handled/      the worker's `mv` here IS the acknowledgement; an
#                              inline steer is written here directly (below)
#   <task>.inbox/archive/      handled records older than the retention window
#                              (see "Bounded history" below); kept, never read
#   <task>.inbox/.seq.lock     serializes sequence allocation across writers
#                              (the session and the away daemon)
#   <task>.inbox/.ring-state   watcher re-ring ladder: "<msg>\t<count>\t<epoch>"
#   <task>.inbox/.busy-state   consecutive busy deferrals: "<msg>\t<count>\t<since-epoch>"
#   <task>.inbox/.escalated    oldest-message name already surfaced as stale,
#                              so later polls suppress another escalation
#   <task>.inbox/.retry-ring   name of a fire-and-forget record still owed its
#                              one retry ring (fm_task_inbox_mark_retry)
#
# Record format (fm_task_inbox_write / fm_task_inbox_body):
#   schema=fm-task-inbox.v1
#   at=<utc timestamp>
#   body-terminator=1          present on records written with a synthetic final newline
#   delivery=fire-and-forget   present only when the re-ring ladder must ignore it
#                              (it still gets one retry ring; see below)
#   inline=1                   present only on an inline steer (see below)
#   --
#   <exact message text; newlines are legal; a marked secondmate request keeps
#    its from-firstmate marker and corr token verbatim in this body>
#
# Inline steer (fm_task_inbox_inline_eligible): a plain short steer - one line,
# at most FM_TASK_INBOX_INLINE_MAX (300) printable ASCII characters, no routing
# mark - skips the take round trip. Its record is written straight into
# handled/ with `inline=1`, so it is durable and already taken, and the
# doorbell carries the body itself after the constant FM_TASK_INBOX_INLINE_PREFIX
# (the body is single-quoted so a bare shell still runs nothing). Because it is
# never unhandled, the watcher's ladder never rings or escalates it. When the
# ring does not land the sender calls fm_task_inbox_untake, which turns it back
# into an ordinary unhandled record with the pointer doorbell (rung once at
# once, then the ladder's), so a lost inline ring degrades to today's path
# instead of losing the steer. For an inline record fm_task_inbox_ring counts
# only a submit verdict of exactly `empty` as landed (return 4 otherwise), so a
# swallowed Enter is never read as delivery; an ambiguous verdict may therefore
# repeat the steer once through the pointer record, never lose it. Inline
# applies to local steers only: every remote secondmate steer is marked, and a
# marked steer is never inline, so the remote leg always rings the pointer.
# A local steer is inline only to an agent the backend reports exactly idle
# (bin/fm-send.sh, and again in fm_task_inbox_ring before anything is typed): a
# busy or unreadable agent queues typed input and reads an empty composer, so a
# lost queued line could not be told from a delivered one, and only an
# unhandled record stays in the ladder. Backends with no idle read (tmux,
# zellij, orca, cmux, paseo) therefore always ring the pointer. Everything else
# keeps the pointer doorbell.
#
# Sequence numbers are never reused within a task: allocation scans both the
# inbox root and handled/, so a message is processed at most once per worker
# lifetime even if every doorbell is duplicated. Concurrent writers serialize
# on .seq.lock; the worst racing outcome is ordering, never loss.
#
# Bounded history: a long-lived inbox must not make a write slower with every
# message, so both the sequence allocation and the idempotent dedup read only
# a recent window and never fork per record. fm_task_inbox_write_idempotent
# compares the new body against the records of the newest
# FM_TASK_INBOX_DEDUP_WINDOW sequence numbers (default 200), root and handled/,
# with fire-and-forget and normal records still never matching each other; a
# recovery resend is a repeat of a recent request, so it still lands on its
# existing record. Retention is owned by _fm_task_inbox_retain_locked, run
# under .seq.lock by every writer: handled records whose sequence is more than
# FM_TASK_INBOX_HANDLED_KEEP (default 500) behind the newest move into
# <task>.inbox/archive/ - moved, never deleted. Unhandled records never move.
# The newest records always stay in the root or handled/, so a sequence is
# still never reissued. A resend of a request older than the window enqueues
# again; the keep bound is therefore at least the dedup window.
#
# Re-ring ladder (fm_task_inbox_due_action): an unhandled message older than
# FM_TASK_INBOX_GRACE_SECS is due one delivery attempt per grace period; an
# attempt may ring or be skipped to protect another draft in a proven pending
# composer; an unsubmitted copy of this doorbell is retried. After
# FM_TASK_INBOX_RING_MAX attempts without an acknowledgement it escalates. The
# caller owns the busy and recovery-grade endpoint checks: due actions deferred
# by the caller's delivery guard consume a separate durable consecutive-poll budget,
# FM_TASK_INBOX_BUSY_MAX. At that bound the same escalation path surfaces a
# stuck-busy reason without submission. With config/task-inbox-busy-bound present,
# the watcher instead waits for BUSY_TURN_MAX_SECS since the first consecutive
# busy-deferred due check; the reason includes elapsed seconds and deferral count.
# An allowed due check or acknowledgement resets both the count and start time.
# Legacy two-field busy records start their time bound on the next busy check.
# fm-busy-lib.sh owns the backend-specific delivery guard.
# Fire-and-forget retries remain outside escalation. A positively
# dead or missing endpoint skips delivery and the ladder and escalates directly.
# This library owns the schedule, durable budgets, and escalation marker.
# If delivery-attempt or busy-deferral bookkeeping fails while the record remains unhandled,
# the caller surfaces that failure instead of retrying silently; a concurrently
# removed inbox is a quiet no-op. Escalation deliberately queues the wake before
# writing the deduplication marker: normal polls surface a message once, while a
# crash or marker failure may produce a rare duplicate rather than silently lose
# a wake.
#
# Retry ring (fm_task_inbox_mark_retry): only while config/wait-no-turns is
# present. A fire-and-forget record never enters the ladder, but when
# fm-send's ring at enqueue did not land
# (fm_task_inbox_ring returned 1 or 2) it marks the record, and one grace later
# the due action is `retry`: once the worker has no open decision of its own,
# the watcher rings once more and spends the mark
# whatever the result, so the record never rings a third time and never
# escalates. A waiting worker does not poll its inbox (bin/fm-brief.sh), so
# without this retry the record could sit unread until a checkpoint. A pending ordinary record's
# ladder rings the same inbox, so the retry waits behind it, and an
# acknowledged record drops its mark. The remote steer leg has no watcher
# ladder and owes no retry.
#
# Inbox names containing bytes outside printable ASCII are unsupported. The
# doorbell refuses them rather than sending terminal control bytes to a pane.
#
# fm_task_inbox_ring requires bin/fm-backend.sh's dispatch (sourced below) and
# bin/fm-busy-lib.sh's classifier (sourced on first use); the other helpers are
# dependency-light. Sourced by bin/fm-send.sh, bin/fm-watch.sh, and tests. No
# side effects on source beyond its sourced libraries.
#
# Tunables (env):
#   FM_TASK_INBOX_GRACE_SECS   default 90; delivery-attempt grace and spacing
#   FM_TASK_INBOX_RING_LOCK_WAIT_SECS default 8; how long a ring waits for a concurrent ring into the same pane
#   FM_TASK_INBOX_RING_LOCK_DIR default /tmp/fm-ring-locks-<uid>; the host-wide directory of per-pane ring locks
#   FM_TASK_INBOX_RING_MAX     default 3; delivery attempts before escalation
#   FM_TASK_INBOX_BUSY_MAX     default 2; consecutive busy-deferred due polls before escalation
#   FM_TASK_INBOX_DEDUP_WINDOW default 200; newest sequence numbers the idempotent write compares
#   FM_TASK_INBOX_HANDLED_KEEP default 500; handled records kept in handled/ (older move to archive/)

_FM_TASK_INBOX_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Both dependencies are canonical lint roots in their own right. Keep them as
# analysis boundaries here so ShellCheck's external-source traversal does not
# recursively duplicate the full backend graph for every inbox consumer.
# shellcheck source=/dev/null
. "$_FM_TASK_INBOX_LIB_DIR/fm-wake-lib.sh"
# shellcheck source=/dev/null
. "$_FM_TASK_INBOX_LIB_DIR/fm-backend.sh"

FM_TASK_INBOX_SCHEMA='fm-task-inbox.v1'
FM_TASK_INBOX_GRACE_DEFAULT=90
FM_TASK_INBOX_RING_MAX_DEFAULT=3
FM_TASK_INBOX_BUSY_MAX_DEFAULT=2
FM_TASK_INBOX_LOCK_WAIT_DEFAULT=5
FM_TASK_INBOX_RING_LOCK_WAIT_DEFAULT=8
FM_TASK_INBOX_DEDUP_WINDOW_DEFAULT=200
FM_TASK_INBOX_HANDLED_KEEP_DEFAULT=500
FM_TASK_INBOX_INLINE_MAX=300
FM_TASK_INBOX_INLINE_PREFIX=": 'Firstmate inline steer, already recorded and taken, no inbox read needed: "
FM_TASK_INBOX_DOORBELL_HEAD=': Firstmate instruction waiting:'

fm_task_inbox_grace_secs() {
  local g=${FM_TASK_INBOX_GRACE_SECS:-$FM_TASK_INBOX_GRACE_DEFAULT}
  case "$g" in ''|*[!0-9]*) g=$FM_TASK_INBOX_GRACE_DEFAULT ;; esac
  printf '%s' "$g"
}

fm_task_inbox_ring_max() {
  local m=${FM_TASK_INBOX_RING_MAX:-$FM_TASK_INBOX_RING_MAX_DEFAULT}
  case "$m" in ''|*[!0-9]*) m=$FM_TASK_INBOX_RING_MAX_DEFAULT ;; esac
  printf '%s' "$m"
}

fm_task_inbox_busy_max() {
  local m=${FM_TASK_INBOX_BUSY_MAX:-$FM_TASK_INBOX_BUSY_MAX_DEFAULT}
  case "$m" in ''|*[!0-9]*) m=$FM_TASK_INBOX_BUSY_MAX_DEFAULT ;; esac
  # Check the length before numeric comparison so oversized input cannot overflow.
  if [ "${#m}" -gt 9 ] || [ "$m" -eq 0 ]; then
    m=$FM_TASK_INBOX_BUSY_MAX_DEFAULT
  fi
  printf '%s' "$m"
}

# Persist before returning "<count> <since-epoch>", so a fresh watcher continues
# the same bounded wait. A removed or acknowledged record is a quiet no-op.
fm_task_inbox_record_busy() {  # <state-dir> <task-id> <record-path>
  local dir base previous count since now
  dir=$(fm_task_inbox_dir "$1" "$2")
  base=${3##*/}
  { IFS=$(printf '\t') read -r previous count since < "$dir/.busy-state"; } 2>/dev/null || true
  [ "${previous:-}" = "$base" ] || { count=0; since=; }
  case "${count:-}" in ''|*[!0-9]*) count=0; since= ;; esac
  [ -f "$3" ] || { printf '0 0'; return 0; }
  now=$(date +%s)
  case "${since:-}" in ''|*[!0-9]*) since=$now ;; esac
  if [ "${#since}" -gt 10 ] || [ "$since" -eq 0 ] || [ "$since" -gt "$now" ]; then
    since=$now
  fi
  since=$((10#$since))
  count=$((count + 1))
  if ! { printf '%s\t%s\t%s\n' "$base" "$count" "$since" > "$dir/.busy-state"; } 2>/dev/null; then
    [ -f "$3" ] || { printf '0 0'; return 0; }
    return 1
  fi
  printf '%s %s' "$count" "$since"
}

fm_task_inbox_clear_busy() {  # <state-dir> <task-id>
  local dir
  dir=$(fm_task_inbox_dir "$1" "$2")
  rm -f "$dir/.busy-state" 2>/dev/null
}

fm_task_inbox_dir() {  # <state-dir> <task-id>
  printf '%s/%s.inbox' "$1" "$2"
}

# Serializes a local inbox enqueue with parking the same task.
fm_task_inbox_delivery_lock_path() {  # <state-dir> <task-id>
  printf '%s/.%s.inbox-delivery.lock' "$1" "$2"
}

fm_task_inbox_handled_dir() {  # <state-dir> <task-id>
  printf '%s/%s.inbox/handled' "$1" "$2"
}

# Numeric sequence of one record basename, or fail for a non-record name.
fm_task_inbox_seq_of() {  # <basename>
  local n=${1%.msg}
  [ "$n" != "$1" ] || return 1
  case "$n" in ''|*[!0-9]*) return 1 ;; esac
  printf '%s' "$((10#$n))"
}

# Highest sequence present in the inbox root or handled/ (0 when empty), into
# the variable named by $2. Pure bash: no fork per record.
_fm_task_inbox_max_seq_into() {  # <inbox-dir> <var>
  local _dir=$1 _d _f _n _hi=0
  for _d in "$_dir" "$_dir/handled"; do
    for _f in "$_d"/*.msg; do
      [ -e "$_f" ] || continue
      _n=${_f##*/}; _n=${_n%.msg}
      case "$_n" in ''|*[!0-9]*) continue ;; esac
      _n=$((10#$_n))
      [ "$_n" -le "$_hi" ] || _hi=$_n
    done
  done
  printf -v "$2" '%s' "$_hi"
}

# Next unused sequence, scanning the inbox root AND handled/ so an
# acknowledged sequence is never reissued. Caller must hold .seq.lock.
fm_task_inbox_next_seq() {  # <inbox-dir>
  local max
  _fm_task_inbox_max_seq_into "$1" max
  printf '%03d' "$((max + 1))"
}

_fm_task_inbox_positive_env() {  # <value> <default>
  case "$1" in ''|*[!0-9]*|0*) printf '%s' "$2" ;; *) [ "${#1}" -le 9 ] && printf '%s' "$1" || printf '%s' "$2" ;; esac
}

# Move handled records more than FM_TASK_INBOX_HANDLED_KEEP sequences behind the
# newest into archive/ (batched mv, never delete). Caller must hold .seq.lock.
# Best-effort: a failure leaves records in place and never fails the write.
_fm_task_inbox_retain_locked() {  # <inbox-dir>
  local dir=$1 keep max cutoff f n i=0
  local -a stale_handled=()
  keep=$(_fm_task_inbox_positive_env "${FM_TASK_INBOX_HANDLED_KEEP:-}" "$FM_TASK_INBOX_HANDLED_KEEP_DEFAULT")
  _fm_task_inbox_max_seq_into "$dir" max
  cutoff=$((max - keep))
  [ "$cutoff" -gt 0 ] || return 0
  for f in "$dir/handled"/*.msg; do
    [ -e "$f" ] || continue
    n=${f##*/}; n=${n%.msg}
    case "$n" in ''|*[!0-9]*) continue ;; esac
    [ "$((10#$n))" -le "$cutoff" ] || continue
    stale_handled+=("$f")
  done
  [ "${#stale_handled[@]}" -gt 0 ] || return 0
  mkdir -p "$dir/archive" || return 0
  while [ "$i" -lt "${#stale_handled[@]}" ]; do
    mv -f -- "${stale_handled[@]:i:200}" "$dir/archive/" 2>/dev/null || true
    i=$((i + 200))
  done
  return 0
}

fm_task_inbox_lock_acquire() {  # <lock-path>
  local lock=$1 wait=${FM_TASK_INBOX_LOCK_WAIT_SECS:-$FM_TASK_INBOX_LOCK_WAIT_DEFAULT}
  local deadline probe
  case "$wait" in ''|*[!0-9]*) wait=$FM_TASK_INBOX_LOCK_WAIT_DEFAULT ;; esac
  probe=$(mktemp "${lock%/*}/.lock-probe.XXXXXX") || return 1
  rm -f "$probe" || return 1
  if [ ! -e "$lock" ] && [ ! -L "$lock" ]; then
    fm_lock_try_create "$lock" && return 0
  fi
  deadline=$(( $(date +%s) + wait ))
  while ! fm_lock_try_acquire "$lock"; do
    [ "$(date +%s)" -lt "$deadline" ] || return 1
    sleep 0.1
  done
}

# Write one record into the next sequence slot: temp-write, then atomic
# rename. Prints the record path. Caller must hold .seq.lock.
_fm_task_inbox_write_record_locked() {  # <inbox-dir> <text> [delivery-mode] [inline]
  local dir=$1 text=$2 delivery_mode=${3:-} inline=${4:-} seq tmp rec status=0
  _fm_task_inbox_retain_locked "$dir"
  seq=$(fm_task_inbox_next_seq "$dir")
  rec="$dir/$seq.msg"
  [ "$inline" != inline ] || rec="$dir/handled/$seq.msg"
  tmp=$(mktemp "$dir/.staging.XXXXXX") || return 1
  {
    printf 'schema=%s\n' "$FM_TASK_INBOX_SCHEMA"
    printf 'at=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    case "$text" in
      *$'\n') : ;;
      *) printf 'body-terminator=1\n' ;;
    esac
    [ "$delivery_mode" != fire-and-forget ] || printf 'delivery=fire-and-forget\n'
    [ "$inline" != inline ] || printf 'inline=1\n'
    printf -- '--\n'
    case "$text" in
      *$'\n') printf '%s' "$text" ;;
      *) printf '%s\n' "$text" ;;
    esac
  } > "$tmp" && mv "$tmp" "$rec" || status=1
  [ "$status" -eq 0 ] || { rm -f "$tmp"; return 1; }
  printf '%s' "$rec"
}

# Durably enqueue one steer: temp-write, then atomic rename into the next
# sequence slot. Prints the record path. Fails without a partial record.
fm_task_inbox_write() {  # <state-dir> <task-id> <text> [delivery-mode] [inline]
  local state=$1 task=$2 text=$3 delivery_mode=${4:-} inline=${5:-} dir lock rec status=0
  dir=$(fm_task_inbox_dir "$state" "$task")
  mkdir -p "$dir/handled" || return 1
  lock="$dir/.seq.lock"
  fm_task_inbox_lock_acquire "$lock" || return 1
  rec=$(_fm_task_inbox_write_record_locked "$dir" "$text" "$delivery_mode" "$inline") || status=1
  fm_lock_release "$lock"
  [ "$status" -eq 0 ] || return 1
  printf '%s' "$rec"
}

# Durably enqueue one steer at most once: when a record with the exact same
# body already exists among the newest FM_TASK_INBOX_DEDUP_WINDOW sequences -
# unhandled or already acknowledged in handled/ - no new record is written and
# the existing record's path is printed instead.
# This is the enqueue primitive for a transport that can fail with completion
# unknown (the remote steer leg over ssh): the caller's safe recovery is to run
# the same enqueue again, and this dedup is what makes the re-run land on the
# same record instead of a duplicate the worker would act on twice. Two
# distinct logical requests never collapse in practice because a marked
# secondmate request embeds a per-request correlation token in its body. The
# local plane keeps plain fm_task_inbox_write: its outcome is synchronous, so
# a repeated identical local steer is a deliberate new instruction.
fm_task_inbox_write_idempotent() {  # <state-dir> <task-id> <text> [delivery-mode]
  local state=$1 task=$2 text=$3 delivery_mode=${4:-} dir lock rec='' status=0
  local window max first s f g have header is_ff body
  dir=$(fm_task_inbox_dir "$state" "$task")
  mkdir -p "$dir/handled" || return 1
  lock="$dir/.seq.lock"
  fm_task_inbox_lock_acquire "$lock" || return 1
  window=$(_fm_task_inbox_positive_env "${FM_TASK_INBOX_DEDUP_WINDOW:-}" "$FM_TASK_INBOX_DEDUP_WINDOW_DEFAULT")
  _fm_task_inbox_max_seq_into "$dir" max
  first=$((max - window + 1))
  [ "$first" -ge 1 ] || first=1
  for ((s = first; s <= max; s++)); do
    printf -v g '%03d.msg' "$s"
    f="$dir/$g"
    have=''
    if [ -e "$f" ] && _fm_task_inbox_read_into "$f" have; then
      :
    else
      f="$dir/handled/$g"
      { [ -e "$f" ] && _fm_task_inbox_read_into "$f" have; } || continue
    fi
    # fm_task_inbox_body's rule: the body starts after the first "--" line.
    case "$have" in *$'\n--\n'*) ;; *) continue ;; esac
    header=${have%%$'\n--\n'*}
    case $'\n'"$header"$'\n' in *$'\ndelivery=fire-and-forget\n'*) is_ff=1 ;; *) is_ff=0 ;; esac
    if [ "$delivery_mode" = fire-and-forget ]; then
      [ "$is_ff" -eq 1 ] || continue
    else
      [ "$is_ff" -eq 0 ] || continue
    fi
    body=${have#*$'\n--\n'}
    # A record marked body-terminator=1 carries one synthetic final newline
    # (fm_task_inbox_body's rule); it is not part of the logical body.
    case $'\n'"$header"$'\n' in *$'\nbody-terminator=1\n'*) body=${body%$'\n'} ;; esac
    [ "$body" = "$text" ] || continue
    [ ! -e "$dir/handled/$g" ] || f="$dir/handled/$g"
    rec=$f
    break
  done
  if [ "$status" -eq 0 ] && [ -z "$rec" ]; then
    rec=$(_fm_task_inbox_write_record_locked "$dir" "$text" "$delivery_mode") || status=1
  fi
  fm_lock_release "$lock"
  [ "$status" -eq 0 ] || return 1
  printf '%s' "$rec"
}

# Whole file into the variable named by $2, byte-exact, without a fork.
_fm_task_inbox_read_into() {  # <path> <var>
  local _content
  IFS= read -r -d '' _content 2>/dev/null < "$1"
  [ -f "$1" ] || return 1
  printf -v "$2" '%s' "$_content"
}

# The exact enqueued text back out of a record.
fm_task_inbox_body() {  # <record-path>
  local meta body_offset synthetic total count
  [ -f "$1" ] || return 1
  meta=$(LC_ALL=C awk '
    $0 == "body-terminator=1" { synthetic=1 }
    { bytes += length($0) + 1 }
    $0 == "--" { printf "%d\t%d\n", bytes, synthetic; exit }
  ' "$1") || return 1
  IFS=$(printf '\t') read -r body_offset synthetic <<EOF
$meta
EOF
  case "$body_offset" in ''|*[!0-9]*) return 1 ;; esac
  total=$(wc -c < "$1") || return 1
  count=$((total - body_offset))
  if [ "$synthetic" = 1 ]; then
    [ "$count" -gt 0 ] || return 1
    count=$((count - 1))
  fi
  dd if="$1" bs=1 skip="$body_offset" count="$count" 2>/dev/null
}

# The constant self-describing doorbell line for the inbox containing a record.
# It names the inbox by the literal "$FM_TASK_INBOX", which bin/fm-spawn.sh
# exports into every launch as the inbox's absolute path, so the worker can
# resolve it from its own environment even after losing its brief context.
# The short `<task>.inbox` name follows as the fallback for a worker launched
# before that export, whose brief carries the full path (bin/fm-dod-lib.sh
# role contract, bin/fm-brief.sh inbox section). No absolute path is printed,
# so the line's length never grows with the home's depth: a long line wraps
# past what a harness composer read can prove, and a Herdr submit then reports
# it did not reach the pane on every re-ring. The leading `: ` is the POSIX
# shell no-op, so the same line typed into a pane whose agent has exited (a
# bare shell) runs nothing; see the dead-pane note in the header. A
# non-printable inbox name fails without output so terminal controls never
# reach the pane's line discipline.
fm_task_inbox_doorbell_line() {  # <record-path>
  local body
  if fm_task_inbox_is_inline "$1"; then
    body=$(fm_task_inbox_body "$1") || return 1
    fm_task_inbox_inline_line "$body"
    return
  fi
  fm_task_inbox_pointer_line "${1%/*}"
}

# The inline doorbell line that carries <text> itself, or fail when the text
# is not inline-eligible.
fm_task_inbox_inline_line() {  # <text>
  local quoted LC_ALL=C
  fm_task_inbox_inline_eligible "$1" || return 1
  quoted=$(printf '%s' "$1" | sed "s/'/'\\\\''/g")
  printf "%s%s'" "$FM_TASK_INBOX_INLINE_PREFIX" "$quoted"
}

# The constant pointer doorbell for one inbox directory (or its handled/),
# which fm_task_inbox_doorbell_line rings for every non-inline record.
fm_task_inbox_pointer_line() {  # <inbox-dir>
  local dir=$1 abs name quoted LC_ALL=C
  abs=$(cd "$dir" 2>/dev/null && pwd) || abs=$dir
  abs=${abs%/handled}
  name=${abs##*/}
  case "$name" in
    ''|*[![:print:]]*) return 1 ;;
  esac
  quoted=$(printf '%s' "$name" | sed "s/'/'\\\\''/g")
  printf "%s list \"\$FM_TASK_INBOX\"/*.msg in your '%s' steering inbox, read and act on each in numeric order, then mv each into its handled/." \
    "$FM_TASK_INBOX_DOORBELL_HEAD" "$quoted"
}

# Whether one text may ride the doorbell itself: a single line of at most
# FM_TASK_INBOX_INLINE_MAX printable ASCII characters (so no newline, tab,
# escape or multibyte byte) that carries no operational-input or from-firstmate
# routing mark. Pure predicate; the caller decides the delivery mode.
fm_task_inbox_inline_eligible() {  # <text>
  local text=$1 LC_ALL=C
  [ -n "$text" ] && [ "${#text}" -le "$FM_TASK_INBOX_INLINE_MAX" ] || return 1
  case "$text" in
    *[![:print:]]*|*FIRSTMATE_OP*|*'[fm-from-firstmate]'*) return 1 ;;
  esac
  [ -n "${text//[[:space:]]/}" ]
}

# Whether the record (in the root or handled/) is an inline steer.
fm_task_inbox_is_inline() {  # <record-path>
  local rec=$1
  [ -f "$rec" ] || rec="${rec%/*}/handled/${rec##*/}"
  [ -f "$rec" ] || return 1
  awk '
    $0 == "--" { exit }
    $0 == "inline=1" { found=1 }
    END { exit(found ? 0 : 1) }
  ' "$rec"
}

# Turn an inline steer whose ring did not land back into an ordinary unhandled
# record (same sequence, no inline header), so the pointer doorbell and the
# watcher's ladder own it. Prints the root record path. A record that is not an
# inline one in handled/ is left alone and its path printed.
fm_task_inbox_untake() {  # <record-path>
  local rec=$1 dir name tmp
  case "$rec" in */handled/*) ;; *) printf '%s' "$rec"; return 0 ;; esac
  fm_task_inbox_is_inline "$rec" || { printf '%s' "$rec"; return 0; }
  dir=${rec%/handled/*}
  name=${rec##*/}
  tmp=$(mktemp "$dir/.staging.XXXXXX") || return 1
  if ! awk '
    !past && $0 == "inline=1" { next }
    { print }
    $0 == "--" { past=1 }
  ' "$rec" > "$tmp" || ! mv "$tmp" "$dir/$name"; then
    rm -f "$tmp"
    return 1
  fi
  rm -f "$rec"
  printf '%s' "$dir/$name"
}

# Ring the doorbell, best-effort: one endpoint-liveness pre-check, one advisory
# composer pre-check, then the backend's submit machinery with a minimal retry
# budget, verdict discarded. Rings into one pane are serialized host-wide on a
# lock keyed by backend and target (FM_TASK_INBOX_RING_LOCK_DIR,
# FM_TASK_INBOX_RING_LOCK_WAIT_SECS); a ring that cannot get the lock defers.
# Returns 0 rang, 1 DEFERRED to the watcher's re-ring with nothing typed or
# submitted: the composer PROVENLY holds pending text other than our own
# doorbell, or holds our doorbell while a Claude plugin band kept the keyboard,
# or a recognised dialog is on screen, or the composer held other content
# before the send or did not show the typed line (which was then cleared), or
# another ring holds the pane; 2 the backend send
# failed (the doorbell line could not be built, the backend errored, or a key
# could not be delivered), 3 skipped because the endpoint is positively
# dead or missing (nothing typed; recovery owns the record), 4 an inline
# doorbell whose agent was not reported idle (nothing typed) or whose submit was
# not confirmed empty (typed, but not proven landed).
# After every call FM_TASK_INBOX_RING_STEP is a short stable code for the
# outcome and FM_TASK_INBOX_RING_REASON a one-line sentence (both empty after a
# ring that landed); they never carry message text, and callers print them so a
# deferral or failure names its step. No return value is delivery proof; the
# acknowledgement move is the only delivery signal.
# The skip is deliberately narrow: only an exact `pending` verdict can defer,
# because there our Enter could submit someone's real half-typed content.
# `pending-unproven` and `unknown` still ring - the worst outcome is a garbled
# CONSTANT line the worker recovers semantically, while skipping on ambiguous
# verdicts would starve a harness whose idle screen the classifier cannot
# positively identify (that classifier is advisory here by design).
# A pending composer holding our own doorbell line is a previous ring whose
# Enter never landed (fm_task_inbox_composer_holds decides whether the pending
# input is that doorbell, including the Herdr Claude clipped-prefix fallback), so on an agent not reported busy it is submitted
# rather than skipped; skipping it would block every later ring. On both paths
# a lost first Enter gets one confirmed retry. "Busy" there needs a native busy
# verdict that the recorded task's shared classifier does not overrule
# (fm_task_inbox_ring_busy). Each Enter on that pending line
# first returns the keyboard to the prompt when a Claude plugin band holds it
# (fm_task_inbox_submit_pending), so the Enter submits the line instead of
# pressing a band Button.
fm_task_inbox_ring() {  # <backend> <target> <record-path> [expected-label]
  local dir lock rc=0 wait=${FM_TASK_INBOX_RING_LOCK_WAIT_SECS:-$FM_TASK_INBOX_RING_LOCK_WAIT_DEFAULT}
  FM_TASK_INBOX_RING_STEP=
  FM_TASK_INBOX_RING_REASON=
  case "$wait" in ''|*[!0-9]*) wait=$FM_TASK_INBOX_RING_LOCK_WAIT_DEFAULT ;; esac
  # Rings into one pane are serialized. Two ringers typing into the same
  # composer at once (the remote steer leg and another watcher or home on the
  # same host, or two steers back to back) interleave their keystrokes: each
  # then sees the other's text in the composer, fails its pre-send or payload
  # check and clears the line, so neither doorbell lands. A ringer that cannot
  # get the lock within the bound defers to the watcher's re-ring.
  if lock=$(_fm_task_inbox_ring_lock_path "$1" "$2" "$3"); then
    if ! FM_TASK_INBOX_LOCK_WAIT_SECS=$wait fm_task_inbox_lock_acquire "$lock"; then
      _fm_task_inbox_ring_note ring-in-progress 'another ring into this pane holds the ring lock; the watcher re-rings'
      return 1
    fi
    _fm_task_inbox_ring_locked "$@" || rc=$?
    fm_lock_release "$lock" || true
    return "$rc"
  fi
  # No lock location is usable (no lock directory and no inbox), so there is
  # nothing to serialize against: ring unlocked as before.
  _fm_task_inbox_ring_locked "$@"
}

# The ring lock is keyed by the pane (backend and target), in one host-wide
# directory, so every ringer on the host shares it whichever home or inbox its
# record lives in. FM_TASK_INBOX_RING_LOCK_DIR overrides the directory; when it
# cannot be used (not ours, a symlink) the record's own inbox directory holds
# the lock instead, and a missing inbox means no lock.
_fm_task_inbox_ring_lock_path() {  # <backend> <target> <record-path>
  local base=${FM_TASK_INBOX_RING_LOCK_DIR:-/tmp/fm-ring-locks-$(id -u)} key dir=${3%/*}
  key=$(printf '%s|%s' "$1" "$2" | cksum | awk '{print $1}')
  case "$key" in ''|*[!0-9]*) key= ;; esac
  if [ -n "$key" ]; then
    mkdir -p "$base" 2>/dev/null && chmod 700 "$base" 2>/dev/null
    if [ -d "$base" ] && [ ! -L "$base" ] && [ -O "$base" ]; then
      printf '%s/%s.lock' "$base" "$key"
      return 0
    fi
  fi
  [ "${dir##*/}" != handled ] || dir=${dir%/*}
  [ -d "$dir" ] || return 1
  printf '%s/.ring.lock' "$dir"
}

_fm_task_inbox_ring_locked() {  # <backend> <target> <record-path> [expected-label]
  local backend=$1 target=$2 rec=$3 label=${4:-} line cstate verdict rc errf send_rc body=
  FM_TASK_INBOX_RING_STEP=
  FM_TASK_INBOX_RING_REASON=
  case "$(fm_backend_agent_state "$backend" "$target" 2>/dev/null || true)" in
    dead|missing)
      _fm_task_inbox_ring_note agent-gone 'the agent is dead or missing'
      return 3
      ;;
  esac
  # An inline record is born taken, so the ring must prove the agent idle at
  # typing time (the sender's probe ran before its locks): anything else types
  # nothing and returns 4, and the sender turns the record into a pointer one.
  if fm_task_inbox_is_inline "$rec" \
    && [ "$(fm_backend_busy_state "$backend" "$target" 2>/dev/null || true)" != idle ]; then
    _fm_task_inbox_ring_note inline-not-idle 'the agent is not reported idle, so the inline doorbell was not typed; the pointer record takes over'
    return 4
  fi
  if ! line=$(fm_task_inbox_doorbell_line "$rec"); then
    _fm_task_inbox_ring_note doorbell-line-build 'the doorbell line could not be built from the record'
    return 2
  fi
  cstate=$(fm_backend_composer_state "$backend" "$target" "$label" 2>/dev/null) || cstate=unknown
  case "$cstate" in
    pending)
      if ! fm_task_inbox_composer_holds "$backend" "$target" "$line" "$label" \
        || fm_task_inbox_ring_busy "$backend" "$target" "$rec" "$label"; then
        _fm_task_inbox_ring_note composer-pending 'the composer holds pending text that is not this doorbell, or the agent is busy'
        return 1
      fi
      rc=0
      FM_TASK_INBOX_SUBMIT_PENDING_STEP=
      fm_task_inbox_submit_pending "$backend" "$target" "$line" "$label" || rc=$?
      case "$rc" in
        0) return 0 ;;
        2)
          _fm_task_inbox_ring_note "submit-pending-${FM_TASK_INBOX_SUBMIT_PENDING_STEP:-key}" \
            "a key for the pending doorbell could not be delivered (${FM_TASK_INBOX_SUBMIT_PENDING_STEP:-key})"
          return 2
          ;;
        *)
          _fm_task_inbox_ring_note band-focus 'a Claude plugin band kept the keyboard, so Enter was not sent'
          return 1
          ;;
      esac
      ;;
  esac
  # Accepted residual race: terminal input and Enter are separate delivery
  # steps, so an agent exiting after the liveness check could leave a bare
  # shell only a suffix; the `: ` prefix protects complete lines only. Do not
  # add process-bound atomic delivery here unless an incident reopens this.
  # The submit's stderr is kept (a private temp file, never the caller's
  # stream) so the failing step can be named; it is sanitized before it is
  # surfaced, because an inline doorbell line carries the steer body.
  errf=$(mktemp "${TMPDIR:-/tmp}/fm-ring-err.XXXXXX" 2>/dev/null) || errf=
  send_rc=0
  if [ -n "$errf" ]; then
    verdict=$(fm_backend_send_text_submit "$backend" "$target" "$line" 2 0.4 0.3 "$label" 2>"$errf") || send_rc=$?
  else
    verdict=$(fm_backend_send_text_submit "$backend" "$target" "$line" 2 0.4 0.3 "$label" 2>/dev/null) || send_rc=$?
  fi
  if fm_task_inbox_is_inline "$rec"; then body=$(fm_task_inbox_body "$rec" 2>/dev/null) || body=; fi
  rc=0
  _fm_task_inbox_ring_classify "$send_rc" "$verdict" "$errf" "$line" "$body" || rc=$?
  [ -z "$errf" ] || rm -f "$errf"
  [ "$rc" -eq 0 ] || return "$rc"
  # The verdict is read only to report a failed keystroke; every other value
  # (empty, pending, unknown, ...) is deliberately ignored, never proof - except
  # for an inline record, which nothing re-rings once taken: only `empty`
  # counts as landed, anything else returns 4 so the sender falls back.
  if [ "$verdict" != empty ] && fm_task_inbox_is_inline "$rec"; then
    _fm_task_inbox_ring_note inline-unconfirmed "the inline doorbell was typed but the submit verdict was '$verdict', not empty"
    return 4
  fi
  return 0
}

# Record why the latest fm_task_inbox_ring returned what it did, in two
# globals the caller reads right after the call (the ring runs in the caller's
# shell, so they survive): FM_TASK_INBOX_RING_STEP is a short stable code and
# FM_TASK_INBOX_RING_REASON a one-line sentence. Neither ever carries message
# text: the reason is built here from fixed words plus a sanitized adapter
# note, never from the doorbell line or the record body.
_fm_task_inbox_ring_note() {  # <step> <reason>
  # shellcheck disable=SC2034 # read by the caller after the ring returns
  FM_TASK_INBOX_RING_STEP=$1
  # shellcheck disable=SC2034 # read by the caller after the ring returns
  FM_TASK_INBOX_RING_REASON=$2
}

# Make adapter stderr safe to print: drop the doorbell line and the steer body
# wherever they appear, replace control bytes, collapse blanks, cap the length.
_fm_task_inbox_ring_clean() {  # <text> <line> <body>
  local text=$1 line=$2 body=${3:-}
  [ -z "$line" ] || text=${text//"$line"/[doorbell]}
  [ -z "$body" ] || text=${text//"$body"/[body]}
  text=$(printf '%s' "$text" | LC_ALL=C tr '\n\t' '  ' | LC_ALL=C tr -d '\000-\037\177' | LC_ALL=C awk '{$1=$1; print substr($0, 1, 200)}')
  printf '%s' "$text"
}

# Classify one send_text_submit outcome into the ring's return codes.
# Returns 0 to let the ring read the verdict as before; otherwise the ring's
# code with the step noted. A busy-but-healthy agent is DEFERRED (1), not
# failed (2): a recognised dialog on screen, or a composer that held other
# content before anything was typed or that did not show the typed line and
# was cleared, leaves nothing typed, so the watcher's re-ring owns the record.
# Only an error the adapter raised (the endpoint rejected the text or a key) is
# a failure.
_fm_task_inbox_ring_classify() {  # <send-rc> <verdict> <stderr-file> <line> <body>
  local send_rc=$1 verdict=$2 errf=$3 line=$4 body=$5 err='' first
  if [ -n "$errf" ] && [ -s "$errf" ]; then
    err=$(cat "$errf" 2>/dev/null) || err=
  fi
  if [ "$send_rc" -ne 0 ]; then
    case "$err" in
      *'blocked on a prompt'*)
        first=$(printf '%s\n' "$err" | grep -m1 'blocked on a prompt') || first=
        _fm_task_inbox_ring_note dialog-on-screen \
          "the agent is blocked on a prompt ($(_fm_task_inbox_ring_clean "${first#*blocked on a prompt: }" "$line" "$body")); nothing typed"
        return 1
        ;;
    esac
    first=$(printf '%s\n' "$err" | grep -m1 .) || first=
    _fm_task_inbox_ring_note send-text-submit \
      "the backend send errored${first:+: $(_fm_task_inbox_ring_clean "$first" "$line" "$body")}"
    return 2
  fi
  if [ "$verdict" = send-failed ]; then
    case "$err" in
      *'send-failed step: composer-not-empty'*)
        _fm_task_inbox_ring_note composer-not-empty 'the composer held other content before the send; nothing typed'
        return 1
        ;;
      *'send-failed step: payload-not-shown'*)
        _fm_task_inbox_ring_note payload-not-shown 'the typed line did not show in the composer and was cleared; nothing submitted'
        return 1
        ;;
    esac
    first=$(printf '%s\n' "$err" | grep -m1 'send-failed step:') || first=
    _fm_task_inbox_ring_note send-failed \
      "the backend reported send-failed${first:+ ($(_fm_task_inbox_ring_clean "${first#*send-failed step: }" "$line" "$body"))}"
    return 2
  fi
  return 0
}

# Submit <line>, which the caller has proven is the composer's whole pending
# content on an agent not reported busy: at most two Enters, the second only
# while the composer still holds <line>. Before each Enter the keyboard goes
# back to the prompt when a Claude plugin band holds it
# (fm_backend_release_band_focus), because there an Enter presses the band's
# focused Button and leaves <line> unsubmitted. Returns 0 once the Enters are
# sent, with one more Escape before the second Enter when the first left <line>
# pending under a drawn band on a not-busy agent (a band can hold the keyboard
# with no visible focus ring; never a second Escape per call) (not delivery proof; the caller re-reads the composer when it needs
# one), 1 when the band kept the focus so no Enter was sent, 2 when a key could
# not be delivered.
fm_task_inbox_submit_pending() {  # <backend> <target> <line> [expected-label]
  local backend=$1 target=$2 line=$3 label=${4:-} attempt=0 escaped=0 verdict
  while [ "$attempt" -lt 2 ]; do
    if [ "$attempt" -gt 0 ]; then
      sleep 0.3
      fm_task_inbox_composer_holds "$backend" "$target" "$line" "$label" || return 0
    fi
    if [ "$escaped" = 0 ]; then
      verdict=$(fm_backend_release_band_focus "$backend" "$target" "$label")
      case "$verdict" in
        stuck) return 1 ;;
        send-failed) FM_TASK_INBOX_SUBMIT_PENDING_STEP=band-escape; return 2 ;;
        released) escaped=1 ;;
      esac
      # Ring-on-nothing: a band can hold the keyboard with no visible focus
      # ring, so an Enter that left the line pending while a band is drawn gets
      # one Escape before the retry (never a second one, never on a busy agent).
      if [ "$attempt" -gt 0 ] && [ "$escaped" = 0 ] \
        && [ "$(fm_backend_busy_state "$backend" "$target" 2>/dev/null)" != busy ] \
        && fm_backend_band_drawn "$backend" "$target"; then
        fm_backend_send_key "$backend" "$target" Escape "$label" >/dev/null 2>&1 \
          || { FM_TASK_INBOX_SUBMIT_PENDING_STEP=escape; return 2; }
        escaped=1
        sleep 0.2
      fi
    fi
    fm_backend_send_key "$backend" "$target" Enter "$label" >/dev/null 2>&1 \
      || { FM_TASK_INBOX_SUBMIT_PENDING_STEP=enter; return 2; }
    attempt=$((attempt + 1))
  done
  return 0
}

# Whether a positive read shows the composer no longer holds <line>: the
# composer classifies exactly empty, or its content reads successfully and,
# ignoring line wrapping, is other text. A failed or unrecognised read is not
# proof either way, so it returns 1, unlike fm_task_inbox_composer_holds.
fm_task_inbox_composer_left() {  # <backend> <target> <line> [expected-label]
  local cap held
  [ "$(fm_backend_composer_state "$1" "$2" "${4:-}" 2>/dev/null)" = empty ] && return 0
  fm_backend_source "$1" || return 1
  cap=$(fm_backend_capture "$1" "$2" "$FM_COMPOSER_CAPTURE_LINES" "${4:-}" 2>/dev/null) || return 1
  held=$(fm_composer_extract_selected_content styled=0 "$cap") || return 1
  [ -n "$held" ] && [ "$(printf '%s' "$held" | tr -d '[:space:]')" != "$(printf '%s' "$3" | tr -d '[:space:]')" ]
}

# Whether the ring's target is busy: the backend's native verdict is busy and,
# when the record's task has metadata, fm-busy-lib.sh's classifier agrees. A
# native read that is not busy never defers, so a stale recorded busy (a manual
# interrupt fires no Stop hook) cannot strand our doorbell. A native busy alone
# does not defer either: a Herdr `working` left over a Claude pane whose hooks
# report idle would keep skipping our doorbell while the watcher's guard calls
# the pane idle and spends the ladder toward a false escalation. The classifier
# gets the same 40-line tail the watcher passes, so its launch-prompt and
# launch-auth checks apply here too. Without metadata the native verdict stands.
fm_task_inbox_ring_busy() {  # <backend> <target> <record-path> [expected-label]
  local dir=${3%/*} state task harness tail40
  [ "$(fm_backend_busy_state "$1" "$2" 2>/dev/null)" = busy ] || return 1
  dir=${dir%/handled}
  task=${dir##*/}
  task=${task%.inbox}
  state=${dir%/*}
  [ -n "$task" ] && [ -f "$state/$task.meta" ] || return 0
  if ! declare -F fm_busy_is_busy >/dev/null; then
    # shellcheck source=/dev/null
    . "$_FM_TASK_INBOX_LIB_DIR/fm-busy-lib.sh" || return 0
  fi
  harness=$(fm_meta_get "$state/$task.meta" harness)
  tail40=$(fm_backend_capture "$1" "$2" 40 "${4:-}" 2>/dev/null) || tail40=
  fm_busy_is_busy "$1" "$2" "$harness" "$task" "$state" "$tail40" 2>/dev/null
}

# Whether the composer holds the doorbell described by <line>.
fm_task_inbox_composer_holds() (  # <backend> <target> <line> [expected-label]
  local cap held want input head identity
  local blank_row=$'[^[:space:]][[:space:]]*\n[[:space:]]*\n[[:space:]]*[^[:space:]]'
  fm_backend_source "$1" || return 1
  cap=$(fm_backend_capture "$1" "$2" "$FM_COMPOSER_CAPTURE_LINES" "${4:-}" 2>/dev/null) || return 1
  fm_composer_extract_selected_content styled=0 "$cap" held || return 1
  [ -n "$held" ] || return 1
  held=$(printf '%s' "$held" | tr -d '[:space:]')
  want=$(printf '%s' "$3" | tr -d '[:space:]')
  [ "$held" != "$want" ] || return 0
  [ "$1" = herdr ] || return 1
  input=$(fm_composer_selected_claude_input "$cap") || return 1
  fm_composer_normalize_spaces_var input
  [[ ! ${input#*❯} =~ $blank_row ]] || return 1
  input=$(printf '%s' "$input" | tr -d '[:space:]')
  input=${input#❯}
  head=${FM_TASK_INBOX_DOORBELL_HEAD//[[:space:]]/}
  [[ $input != "$want" && $input == "$head"* && $want == "$input"* ]] || return 1
  identity=$(fm_backend_herdr_composer_identity "$2" 2>/dev/null) || return 1
  [ "${identity%%$'\t'*}" = claude ]
)

fm_task_inbox_is_fire_and_forget() {  # <record-path>
  local rec=$1
  if [ ! -f "$rec" ]; then
    rec="${rec%/*}/handled/${rec##*/}"
    [ -f "$rec" ] || return 1
  fi
  awk '
    $0 == "--" { exit }
    $0 == "delivery=fire-and-forget" { found=1 }
    END { exit(found ? 0 : 1) }
  ' "$rec"
}

# Oldest escalation-tracked unhandled record, or fail when none is due.
fm_task_inbox_oldest_unhandled() {  # <state-dir> <task-id>
  local dir best='' best_n=0 f n
  dir=$(fm_task_inbox_dir "$1" "$2")
  for f in "$dir"/*.msg; do
    [ -e "$f" ] || continue
    fm_task_inbox_is_fire_and_forget "$f" && continue
    n=$(fm_task_inbox_seq_of "${f##*/}") || continue
    if [ -z "$best" ] || [ "$n" -lt "$best_n" ]; then
      best=$f
      best_n=$n
    fi
  done
  [ -n "$best" ] || return 1
  printf '%s' "$best"
}

# Owe a fire-and-forget record its one retry ring (see the header). A newer
# mark replaces an older one: a ring names the whole inbox, not one record.
fm_task_inbox_mark_retry() {  # <state-dir> <task-id> <record-path>
  local dir
  dir=$(fm_task_inbox_dir "$1" "$2")
  { printf '%s\n' "${3##*/}" > "$dir/.retry-ring"; } 2>/dev/null
}

# Spend the retry mark after its ring, only while it still names that record:
# a newer mark written meanwhile is owed its own retry and survives. Fails only
# when the processed record's mark stays behind.
fm_task_inbox_clear_retry() {  # <state-dir> <task-id> <record-path>
  local dir
  dir=$(fm_task_inbox_dir "$1" "$2")
  [ "$(cat "$dir/.retry-ring" 2>/dev/null)" = "${3##*/}" ] || return 0
  rm -f "$dir/.retry-ring" 2>/dev/null
}

# The re-ring ladder decision for one task. Prints exactly one of:
#   quiet                     nothing due (healthy, within grace or spacing,
#                             or already escalated for the current oldest)
#   ring <record-path>        one doorbell re-ring is due
#   escalate <record-path> <count>   attempt budget spent; surface as stale
#   retry <record-path>       a fire-and-forget record's one retry ring is due
# An empty inbox also resets the ladder bookkeeping so the next message starts
# a fresh ladder.
fm_task_inbox_due_action() {  # <state-dir> <task-id>
  local dir oldest base now grace max ladder rec_base count last mark
  dir=$(fm_task_inbox_dir "$1" "$2")
  if ! oldest=$(fm_task_inbox_oldest_unhandled "$1" "$2"); then
    # Normally all absent; test first so an idle poll forks no rm per task.
    for mark in "$dir/.ring-state" "$dir/.escalated" "$dir/.busy-state"; do
      if [ -e "$mark" ] || [ -L "$mark" ]; then rm -f "$mark" 2>/dev/null || true; fi
    done
    # The one retry ring exists only while config/wait-no-turns is present.
    # Absent, a mark is left untouched and the inbox stays quiet, as before.
    if [ -e "${FM_CONFIG_OVERRIDE:-${FM_HOME:-}/config}/wait-no-turns" ]; then
      base=$(cat "$dir/.retry-ring" 2>/dev/null || true)
      if ! fm_task_inbox_seq_of "$base" >/dev/null || [ ! -f "$dir/$base" ]; then
        rm -f "$dir/.retry-ring" 2>/dev/null || true
      elif [ "$(fm_path_age "$dir/.retry-ring")" -ge "$(fm_task_inbox_grace_secs)" ]; then
        printf 'retry %s' "$dir/$base"
        return 0
      fi
    fi
    printf 'quiet'
    return 0
  fi
  base=${oldest##*/}
  grace=$(fm_task_inbox_grace_secs)
  if [ "$(fm_path_age "$oldest")" -lt "$grace" ]; then
    printf 'quiet'
    return 0
  fi
  count=0
  last=0
  ladder=$(cat "$dir/.ring-state" 2>/dev/null || true)
  IFS=$(printf '\t') read -r rec_base count last <<EOF
$ladder
EOF
  if [ -n "$rec_base" ] && [ "$rec_base" != "$base" ]; then
    count=0
    last=0
  fi
  case "$count" in ''|*[!0-9]*) count=0 ;; esac
  case "$last" in ''|*[!0-9]*) last=0 ;; esac
  if [ "$(cat "$dir/.escalated" 2>/dev/null || true)" = "$base" ]; then
    printf 'quiet'
    return 0
  fi
  max=$(fm_task_inbox_ring_max)
  if [ "$count" -ge "$max" ]; then
    printf 'escalate %s %s' "$oldest" "$count"
    return 0
  fi
  now=$(date +%s)
  if [ "$((now - last))" -lt "$grace" ]; then
    printf 'quiet'
    return 0
  fi
  printf 'ring %s' "$oldest"
}

# Advance the ladder after a delivery attempt. A failed ring or a composer-
# protected skip still consumes budget so neither an unreadable pane nor a
# permanently blocked composer can retry silently forever. A positively dead or
# missing endpoint never enters the ladder: the watcher escalates it directly.
# A concurrently removed inbox is a successful no-op; otherwise failure means
# the caller must surface the unwritable ladder while the record remains
# unhandled.
fm_task_inbox_record_ring() {  # <state-dir> <task-id> <record-path>
  local dir base ladder rec_base count last
  dir=$(fm_task_inbox_dir "$1" "$2")
  base=${3##*/}
  count=0
  ladder=$(cat "$dir/.ring-state" 2>/dev/null || true)
  IFS=$(printf '\t') read -r rec_base count last <<EOF
$ladder
EOF
  [ "$rec_base" = "$base" ] || count=0
  case "$count" in ''|*[!0-9]*) count=0 ;; esac
  [ -d "$dir" ] || return 0
  if ! { printf '%s\t%s\t%s\n' "$base" "$((count + 1))" "$(date +%s)" > "$dir/.ring-state"; } 2>/dev/null; then
    [ -d "$dir" ] || return 0
    return 1
  fi
}

# Mark the current oldest as escalated after its stale wake is durably queued,
# suppressing another wake on later polls. Wake-before-marker ordering favors
# at-least-once recovery: a crash or marker failure can cause a rare duplicate;
# stuck-crewmate-recovery owns the message from here.
fm_task_inbox_record_escalated() {  # <state-dir> <task-id> <record-path>
  local dir
  dir=$(fm_task_inbox_dir "$1" "$2")
  [ -d "$dir" ] || return 0
  if ! { printf '%s\n' "${3##*/}" > "$dir/.escalated"; } 2>/dev/null; then
    [ -d "$dir" ] || return 0
    return 1
  fi
}
