#!/usr/bin/env bash
# fm-warm-compact-lib.sh - warm-cache compaction for a Claude primary, the
# supervision host's engine conversation, and idle Claude workers (one owner of
# all three).
#
# Sourced, never executed. The supervision host (bin/fm-supervision-host.sh)
# calls the primary and engine parts while it is parked, so that trigger lives on
# the Claude adapter path; bin/fm-idle-worker-compact.sh calls the worker part
# (see "Idle worker compaction" below).
# A home with the host switched off calls fm_warm_compact_stop_hook from the
# Claude Stop hook's park instead (bin/fm-claude-stop-autoarm.sh), when it opts
# in with no-host=1.
# docs/configuration/supervision.md "Warm-cache compaction" owns the home gate and its
# tunables.
#
# WHY. A session that sits idle past its prompt-cache lifetime re-writes its
# whole context at the cache-write price on the next turn. Compacting while the
# cache is still warm reads the old context at the read price, so the next turn
# writes only the summary.
#
# THE GATE (config/warm-compact). Absent means off. A present file enables it;
# its optional lines are
#   idle-seconds=<n>          idle time before a session is due (default 2700)
#   min-context-tokens=<n>    context size below which no session is due (80000)
#   no-host=1                 also act from the Stop hook's park on a home that
#                             runs no supervision host (default: only the host acts)
# Blank lines and lines starting with # are ignored; an unusable value keeps
# its default.
#
# A DUE SESSION is idle for at least idle-seconds, holds at least
# min-context-tokens of context (the last request's input + cache_read +
# cache_creation usage in its transcript), and has not been compacted in this
# idle episode. fm_warm_compact_verdict names the first guard that holds a
# session back; the actions below act only on "due".
#
# THE PRIMARY. fm_warm_compact_primary types /compact through the backend's
# verified submit primitive (fm_backend_send_text_submit, the one the away-mode
# daemon injects through), only when the backend reports the agent not busy and
# the composer provably empty. It never uses raw pane send-text or send-keys.
#
# THE ENGINE. fm_warm_compact_engine resumes the engine conversation with
# /compact as a bounded headless turn (fm_supervision_engine_turn).
#
# A compaction is internal housekeeping: these functions print one verdict word
# and write nothing the captain sees.

FM_WARM_COMPACT_IDLE_DEFAULT=2700
FM_WARM_COMPACT_MIN_DEFAULT=80000
FM_WARM_COMPACT_ENGINE_TIMEOUT_DEFAULT=300

# fm_warm_compact_config <config-dir>: succeed and set FM_WARM_COMPACT_IDLE,
# FM_WARM_COMPACT_MIN and FM_WARM_COMPACT_NO_HOST when the home opted in; fail
# when it did not.
fm_warm_compact_config() {
  local file=$1/warm-compact line key value
  [ -f "$file" ] || return 1
  FM_WARM_COMPACT_IDLE=$FM_WARM_COMPACT_IDLE_DEFAULT
  FM_WARM_COMPACT_MIN=$FM_WARM_COMPACT_MIN_DEFAULT
  FM_WARM_COMPACT_NO_HOST=0
  while IFS= read -r line || [ -n "$line" ]; do
    key=${line%%=*}
    value=${line#*=}
    case "$value" in '' | 0* | *[!0-9]*) continue ;; esac
    case "$key" in
      idle-seconds) FM_WARM_COMPACT_IDLE=$value ;;
      min-context-tokens) FM_WARM_COMPACT_MIN=$value ;;
      no-host) [ "$value" != 1 ] || FM_WARM_COMPACT_NO_HOST=1 ;;
    esac
  done < "$file"
  return 0
}

# fm_warm_compact_context_tokens <transcript>: print the context size of the
# transcript's last request, or nothing when it cannot be read.
fm_warm_compact_context_tokens() {
  local transcript=$1
  [ -r "$transcript" ] || return 1
  tail -n 400 "$transcript" 2>/dev/null | jq -R -r '
      fromjson? | select(.type == "assistant") | .message.usage // empty
      | select(type == "object")
      | (.input_tokens // 0) + (.cache_read_input_tokens // 0) + (.cache_creation_input_tokens // 0)
    ' 2>/dev/null | tail -n 1
}

# fm_warm_compact_verdict <config-dir> <idle-seconds> <context-tokens> <compacted 0|1>
# prints off|episode|young|small|due.
fm_warm_compact_verdict() {
  local config=$1 idle=$2 tokens=$3 compacted=$4
  fm_warm_compact_config "$config" || { printf 'off\n'; return 0; }
  if [ "$compacted" = 1 ]; then printf 'episode\n'; return 0; fi
  case "$idle" in '' | *[!0-9]*) printf 'young\n'; return 0 ;; esac
  if [ "$idle" -lt "$FM_WARM_COMPACT_IDLE" ]; then printf 'young\n'; return 0; fi
  case "$tokens" in '' | *[!0-9]*) printf 'small\n'; return 0 ;; esac
  if [ "$tokens" -lt "$FM_WARM_COMPACT_MIN" ]; then printf 'small\n'; return 0; fi
  printf 'due\n'
}

# fm_warm_compact_primary <config-dir> <backend> <target> <idle-seconds> <transcript> <compacted 0|1>
# prints off|episode|young|small|busy|composer|sent|failed. "sent" and "failed"
# both mean a /compact was attempted, so the caller marks the episode.
fm_warm_compact_primary() {
  local config=$1 backend=$2 target=$3 idle=$4 transcript=$5 compacted=$6
  local tokens verdict state
  tokens=$(fm_warm_compact_context_tokens "$transcript")
  verdict=$(fm_warm_compact_verdict "$config" "$idle" "$tokens" "$compacted")
  if [ "$verdict" != due ]; then printf '%s\n' "$verdict"; return 0; fi
  if [ "$(fm_backend_busy_state "$backend" "$target" 2>/dev/null)" != idle ]; then
    printf 'busy\n'
    return 0
  fi
  state=$(fm_backend_composer_state "$backend" "$target" 2>/dev/null)
  if [ "$state" != empty ]; then printf 'composer\n'; return 0; fi
  if [ "$(fm_backend_send_text_submit "$backend" "$target" /compact 3 0.4 0.4 2>/dev/null)" = empty ]; then
    printf 'sent\n'
  else
    printf 'failed\n'
  fi
}

# fm_warm_compact_transcript_idle <transcript>: print the seconds since the
# transcript last changed (the session's last message), or nothing when it
# cannot be read.
fm_warm_compact_transcript_idle() {
  local transcript=$1 mtime
  [ -r "$transcript" ] || return 1
  mtime=$(stat -c %Y "$transcript" 2>/dev/null || stat -f %m "$transcript" 2>/dev/null) || return 1
  case "$mtime" in '' | *[!0-9]*) return 1 ;; esac
  printf '%s\n' $(($(date +%s) - mtime))
}

# fm_warm_compact_stop_hook <config-dir> <transcript>
# prints the verdict words of fm_warm_compact_primary, plus off when the home
# did not opt in to no-host=1. The Stop hook's park of a home with no
# supervision host calls it; it needs fm-backend.sh and
# fm-supervisor-target-lib.sh sourced. Idle is the transcript's age, not the
# park's, because one park outlives the turns a captain adds. The caller marks
# the episode on "sent" and "failed" and skips the call after that.
fm_warm_compact_stop_hook() {
  local config=$1 transcript=$2 idle target backend
  fm_warm_compact_config "$config" && [ "$FM_WARM_COMPACT_NO_HOST" = 1 ] || { printf 'off\n'; return 0; }
  idle=$(fm_warm_compact_transcript_idle "$transcript")
  if ! target=$(discover_supervisor_target) || ! backend=$(discover_supervisor_backend); then
    printf 'off\n'
    return 0
  fi
  fm_warm_compact_primary "$config" "$backend" "$target" "$idle" "$transcript" 0
}

# fm_warm_compact_engine_transcript <session-id>: print the engine
# conversation's transcript path, or fail when none exists.
fm_warm_compact_engine_transcript() {
  local session=$1 root=${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects dir
  case "$session" in '' | */* | *..*) return 1 ;; esac
  for dir in "$root"/*/; do
    [ -f "$dir$session.jsonl" ] || continue
    printf '%s\n' "$dir$session.jsonl"
    return 0
  done
  return 1
}

# fm_warm_compact_engine <config-dir> <idle-seconds> <session> <engine> <model> <prompt-file> <compacted 0|1> [pid-file]
# prints off|episode|young|small|compacted|failed. Needs
# fm-supervision-engine-lib.sh sourced and STATE set.
fm_warm_compact_engine() {
  local config=$1 idle=$2 session=$3 engine=$4 model=$5 prompt=$6 compacted=$7 pid_file=${8:-}
  local transcript tokens verdict msg result errors rc
  transcript=$(fm_warm_compact_engine_transcript "$session") || transcript=
  tokens=$(fm_warm_compact_context_tokens "$transcript")
  verdict=$(fm_warm_compact_verdict "$config" "$idle" "$tokens" "$compacted")
  if [ "$verdict" != due ]; then printf '%s\n' "$verdict"; return 0; fi
  # shellcheck disable=SC2153 # STATE is the sourcing host's state directory.
  msg=$(mktemp "$STATE/.supervision-host-warm.msg.XXXXXX") || { printf 'failed\n'; return 0; }
  result=$(mktemp "$STATE/.supervision-host-warm.result.XXXXXX") || { rm -f "$msg"; printf 'failed\n'; return 0; }
  errors=$(mktemp "$STATE/.supervision-host-warm.err.XXXXXX") || { rm -f "$msg" "$result"; printf 'failed\n'; return 0; }
  printf '/compact' > "$msg"
  rc=0
  fm_supervision_engine_turn "$engine" "$model" "$prompt" "$msg" "$session" resume \
    "${FM_WARM_COMPACT_ENGINE_TIMEOUT:-$FM_WARM_COMPACT_ENGINE_TIMEOUT_DEFAULT}" "$result" "$errors" "$pid_file" || rc=$?
  if [ "$rc" -eq 0 ] && [ "$(fm_supervision_engine_result "$engine" "$result" | sed -n 's/^error=\([01]\).*/\1/p')" = 0 ]; then
    printf 'compacted\n'
  else
    printf 'failed\n'
  fi
  rm -f "$msg" "$result" "$errors"
}

# --- Idle worker compaction ---------------------------------------------------
#
# A Claude ship or scout worker waiting on a review, an approval, or a merge
# often sits idle past the one-hour prompt cache. fm_idle_compact_tick, run by
# bin/fm-idle-worker-compact.sh from the watcher's regular tick, has such a
# worker compacted shortly before the hour, while the cache is still warm.
# docs/configuration/supervision.md "Idle worker compaction" owns the switch and
# the settings.
#
# THE GATE (config/idle-worker-compact). Off by default; absent means off, and
# only an enabled=1 line turns it on. Its lines are
#   enabled=0|1               1 turns it on, 0 (or no line) leaves it off
#   min-context-tokens=<n>    context size below which no worker is due (150000)
#   window-start-seconds=<n>  idle seconds before a worker is due (3300, 55 min)
#   window-end-seconds=<n>    idle seconds after which the window is missed (3480, 58 min)
# Blank lines and lines starting with # are ignored; an unusable value keeps its
# default, and a start that is not below the end restores both window defaults.
#
# A DUE WORKER (fm_idle_compact_verdict names the first guard that holds one
# back) is a local kind=ship|scout harness=claude task whose busy record
# (bin/fm-busy-lib.sh, written by Claude's turn hooks) reads idle, that
#   - ended its turn between window-start and window-end seconds ago, and whose
#     last request is no older than window-end: a missed window does nothing,
#     because compacting a cold conversation costs more than leaving it;
#   - has not been acted on in this idle spell (one busy-record idle event);
#   - has no compaction marker after its last request (after a compaction the last
#     usage record still shows the old size, so size alone would compact twice);
#   - holds at least min-context-tokens;
#   - has no unread steer: an untaken record in its steering inbox;
#   - is not parked: its newest status event is not needs-decision or blocked, and
#     no captain hold is open;
#   - has no declared pause that ends before the cache lapses, because the worker
#     wakes warm then.
# A worker mid-turn, including one in a long foreground call such as a
# no-mistakes drive, reads busy in the busy record, so it is never due.
#
# DELIVERY. The pass types nothing itself: it runs the control plane's closed
# `compact` verb (bin/fm-control.sh), which re-checks the busy verdict and the
# composer, builds the /compact line, and submits it. A refusal records nothing
# and is retried while the window lasts; an attempt the verb could not confirm is
# recorded as failed and never retried in its spell.
#
# RECORDS. state/<id>.idle-compact holds the spell acted on and, until it is
# settled, the pending confirmation. A later tick confirms the compaction by a
# marker newer than the /compact, or gives up after FM_IDLE_COMPACT_CONFIRM_SECS.
# Each outcome appends one line to state/idle-worker-compact.log:
#   at=<epoch of the /compact> task=<id> tokens=<size before> result=compacted|failed [reason=<why>]
# Nothing reaches the captain or wakes firstmate.

FM_IDLE_COMPACT_START_DEFAULT=3300
FM_IDLE_COMPACT_END_DEFAULT=3480
FM_IDLE_COMPACT_HORIZON=3600
FM_IDLE_COMPACT_MIN_DEFAULT=150000
FM_IDLE_COMPACT_CONFIRM_SECS=300

# fm_idle_compact_config <config-dir>: succeed and set FM_IDLE_COMPACT_MIN,
# FM_IDLE_COMPACT_START and FM_IDLE_COMPACT_END when the home turned the feature
# on; fail otherwise.
fm_idle_compact_config() {
  local file=$1/idle-worker-compact line key value enabled=0
  FM_IDLE_COMPACT_MIN=$FM_IDLE_COMPACT_MIN_DEFAULT
  FM_IDLE_COMPACT_START=$FM_IDLE_COMPACT_START_DEFAULT
  FM_IDLE_COMPACT_END=$FM_IDLE_COMPACT_END_DEFAULT
  [ -f "$file" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    key=${line%%=*}
    value=${line#*=}
    case "$key:$value" in
      enabled:0) enabled=0 ;;
      enabled:1) enabled=1 ;;
      *:'' | *:0* | *:*[!0-9]*) ;;
      min-context-tokens:*) FM_IDLE_COMPACT_MIN=$value ;;
      window-start-seconds:*) FM_IDLE_COMPACT_START=$value ;;
      window-end-seconds:*) FM_IDLE_COMPACT_END=$value ;;
    esac
  done < "$file"
  [ "$enabled" = 1 ] || return 1
  if [ "$FM_IDLE_COMPACT_START" -ge "$FM_IDLE_COMPACT_END" ]; then
    FM_IDLE_COMPACT_START=$FM_IDLE_COMPACT_START_DEFAULT
    FM_IDLE_COMPACT_END=$FM_IDLE_COMPACT_END_DEFAULT
  fi
  return 0
}

# fm_idle_compact_window <idle-seconds> prints young|late|due. Needs
# fm_idle_compact_config to have run.
fm_idle_compact_window() {
  case "$1" in '' | *[!0-9]*) printf 'late\n'; return 0 ;; esac
  if [ "$1" -lt "$FM_IDLE_COMPACT_START" ]; then printf 'young\n'
  elif [ "$1" -ge "$FM_IDLE_COMPACT_END" ]; then printf 'late\n'
  else printf 'due\n'
  fi
}

# fm_idle_compact_verdict <config-dir> <idle-seconds> <request-age> <tokens>
#   <compacted-after 0|1> <spell-done 0|1> <turn-end-epoch> [pause-until-epoch]
# prints off|spell|young|late|compacted|small|paused|due.
fm_idle_compact_verdict() {
  local config=$1 idle=$2 age=$3 tokens=$4 compacted=$5 spell=$6 ended=$7 until=${8:-} window
  fm_idle_compact_config "$config" || { printf 'off\n'; return 0; }
  if [ "$spell" = 1 ]; then printf 'spell\n'; return 0; fi
  window=$(fm_idle_compact_window "$idle")
  if [ "$window" != due ]; then printf '%s\n' "$window"; return 0; fi
  if [ "$(fm_idle_compact_window "$age")" = late ]; then printf 'late\n'; return 0; fi
  if [ "$compacted" != 0 ]; then printf 'compacted\n'; return 0; fi
  case "$tokens" in '' | *[!0-9]*) printf 'small\n'; return 0 ;; esac
  if [ "$tokens" -lt "$FM_IDLE_COMPACT_MIN" ]; then printf 'small\n'; return 0; fi
  case "$until:$ended" in
    *[!0-9:]* | :* | *:) ;;
    *) if [ "$until" -lt $((ended + FM_IDLE_COMPACT_HORIZON)) ]; then printf 'paused\n'; return 0; fi ;;
  esac
  printf 'due\n'
}

# fm_idle_compact_transcript <meta>: print the newest Claude conversation log of
# the task's worktree, or fail when there is none. Claude names a project's log
# directory after the worktree path with every non-alphanumeric character as a
# dash. FM_IDLE_COMPACT_PROJECTS_ROOT overrides the projects root.
fm_idle_compact_transcript() {
  local worktree slug root newest
  worktree=$(fm_meta_get "$1" worktree)
  [ -n "$worktree" ] || return 1
  slug=$(printf '%s' "$worktree" | LC_ALL=C tr -c 'A-Za-z0-9' '-')
  root=${FM_IDLE_COMPACT_PROJECTS_ROOT:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects}
  # shellcheck disable=SC2012 # newest by mtime; names are session uuids.
  newest=$(ls -t "$root/$slug"/*.jsonl 2>/dev/null | head -n 1)
  [ -n "$newest" ] || return 1
  printf '%s\n' "$newest"
}

# fm_idle_compact_observe <transcript> [now]: print "<tokens> <request-age>
# <compacted-after 0|1> <compaction-age|-> <signature>" from the transcript's
# tail, or fail when it holds no usage record. <compacted-after> is 1 when a
# compact_boundary marker follows the last usage record; <signature> changes
# whenever the log is written.
fm_idle_compact_observe() {
  local transcript=$1 now=${2:-$(date +%s)} sig out
  [ -r "$transcript" ] || return 1
  sig=$(stat -c '%i:%s:%Y' "$transcript" 2>/dev/null || stat -f '%i:%z:%m' "$transcript" 2>/dev/null) || return 1
  out=$(tail -n 400 "$transcript" 2>/dev/null | jq -R -s -r --argjson now "$now" '
      def at: (.timestamp // empty | sub("\\.[0-9]+"; "") | fromdateiso8601? // empty);
      split("\n") | map(fromjson? | select(type == "object")) | to_entries as $e
      | ([$e[] | select(.value.type == "assistant" and (.value.message.usage | type) == "object")] | last) as $u
      | ([$e[] | select(.value.type == "system" and .value.subtype == "compact_boundary")] | last) as $c
      | select($u != null)
      | ($u.value.message.usage) as $m
      | (($m.input_tokens // 0) + ($m.cache_read_input_tokens // 0) + ($m.cache_creation_input_tokens // 0)) as $tokens
      | ($u.value | at) as $uat
      | select($uat != null)
      | ($now - $uat) as $age
      | (if $c != null and $c.key > $u.key then 1 else 0 end) as $after
      | (if $c != null then (($c.value | at) as $cat | if $cat == null then "-" else ($now - $cat | tostring) end) else "-" end) as $cage
      | "\($tokens) \($age) \($after) \($cage)"' 2>/dev/null | grep .) || return 1
  printf '%s %s\n' "$out" "$sig"
}

fm_idle_compact_log() {  # <state-dir> <sent-epoch> <id> <tokens> <result> [reason]
  printf 'at=%s task=%s tokens=%s result=%s%s\n' "$2" "$3" "$4" "$5" "${6:+ reason=$6}" >> "$1/idle-worker-compact.log"
}

fm_idle_compact_record_write() {  # <state-dir> <id> <spell> <sent> <tokens> <result>
  local rec=$1/$2.idle-compact tmp
  tmp=$(mktemp "$rec.tmp.XXXXXX") || return 1
  if printf 'spell=%s\nsent=%s\ntokens=%s\nresult=%s\n' "$3" "$4" "$5" "$6" > "$tmp" && mv -f "$tmp" "$rec"; then
    return 0
  fi
  rm -f "$tmp"
  return 1
}

fm_idle_compact_record_get() {  # <state-dir> <id> <key>
  sed -n "s/^$3=//p" "$1/$2.idle-compact" 2>/dev/null | head -n 1
}

# fm_idle_compact_busy_line <state-dir> <id>: print the busy record line when it
# is valid for the task's current generation and reads idle.
fm_idle_compact_busy_line() {
  local verdict
  verdict=$(fm_busy_record_read "$1" "$2" 2>/dev/null) || return 1
  case "$verdict" in idle\ *) ;; *) return 1 ;; esac
  head -n 1 "$(fm_busy_record_path "$1" "$2")" 2>/dev/null
}

# fm_idle_compact_unread <state-dir> <id>: succeed when the steering inbox holds
# a record the worker has not taken (every record in the inbox root; a taken one
# is filed into handled/). Fire-and-forget records count too: the worker has not
# read them either.
fm_idle_compact_unread() {
  local rec
  for rec in "$(fm_task_inbox_dir "$1" "$2")"/*.msg; do
    [ -e "$rec" ] && return 0
  done
  return 1
}

# fm_idle_compact_parked <state-dir> <id>: succeed when the worker waits on a
# decision or a hold: its newest status event is a needs-decision or blocked
# line (a later resolved line is a newer event, so it clears this), or a captain
# hold is open.
fm_idle_compact_parked() {
  local file=$1/$2.status last verb
  last=$(last_status_line "$file" 2>/dev/null) || last=
  status_line_verb "$last" verb
  case "$verb" in needs-decision | blocked) return 0 ;; esac
  status_is_captain_held "$(status_declared_wait_line "$file" 2>/dev/null)"
}

# fm_idle_compact_deliver <state-dir> <id> prints sent|refused|failed: runs the
# control plane's compact verb. A refusal before anything was typed is "refused";
# a failure after the text may have been typed is "failed".
fm_idle_compact_deliver() {
  local state=$1 id=$2 err rc=0
  err=$("${FM_IDLE_COMPACT_CONTROL:-${FM_WARM_COMPACT_BIN:-$(dirname "${BASH_SOURCE[0]}")}/fm-control.sh}" "$id" compact 2>&1 >/dev/null </dev/null) || rc=$?
  if [ "$rc" -eq 0 ]; then printf 'sent\n'; return 0; fi
  case "$err" in
    *'could not be sent'* | *'compact-delivered'*) printf 'failed\n' ;;
    *) printf 'refused\n' ;;
  esac
}

# fm_idle_compact_worker <config-dir> <state-dir> <meta> <id> <now>
# prints skip|off|spell|young|late|compacted|small|paused|busy|parked|unread|
# changed|refused|sent|failed.
fm_idle_compact_worker() {
  local config=$1 state=$2 meta=$3 id=$4 now=$5
  local busy ts spell spell_done=0 idle transcript obs tokens age compacted _cage sig until line verdict result
  case "$(fm_meta_get "$meta" kind)" in ship | scout) ;; *) printf 'skip\n'; return 0 ;; esac
  [ "$(fm_meta_get "$meta" harness)" = claude ] || { printf 'skip\n'; return 0; }
  [ -z "$(fm_meta_get "$meta" remote_host)" ] || { printf 'skip\n'; return 0; }
  fm_control_compact_supported claude "$(fm_backend_of_meta "$meta")" || { printf 'skip\n'; return 0; }
  busy=$(fm_idle_compact_busy_line "$state" "$id") || { printf 'busy\n'; return 0; }
  ts=$(printf '%s\n' "$busy" | sed -n 's/.* ts=\([0-9][0-9]*\).*/\1/p')
  spell=$(printf '%s\n' "$busy" | sed -n 's/.* gen=\([^ ]*\) seq=\([0-9]*\) .*/\1:\2/p')
  [ -n "$ts" ] && [ -n "$spell" ] || { printf 'busy\n'; return 0; }
  [ "$(fm_idle_compact_record_get "$state" "$id" spell)" != "$spell" ] || spell_done=1
  idle=$((now - ts))
  # The cheap timing guards run before the conversation is read.
  verdict=$(fm_idle_compact_verdict "$config" "$idle" 0 "$FM_IDLE_COMPACT_MIN_DEFAULT" 0 "$spell_done" "$ts")
  case "$verdict" in off | spell | young | late) printf '%s\n' "$verdict"; return 0 ;; esac
  if fm_idle_compact_unread "$state" "$id"; then printf 'unread\n'; return 0; fi
  if fm_idle_compact_parked "$state" "$id"; then printf 'parked\n'; return 0; fi
  transcript=$(fm_idle_compact_transcript "$meta") || { printf 'small\n'; return 0; }
  obs=$(fm_idle_compact_observe "$transcript" "$now") || { printf 'small\n'; return 0; }
  read -r tokens age compacted _cage sig <<< "$obs"
  line=$(status_declared_wait_line "$state/$id.status" 2>/dev/null) || line=
  until=$(status_paused_until "$line" 2>/dev/null) || until=
  verdict=$(fm_idle_compact_verdict "$config" "$idle" "$age" "$tokens" "$compacted" "$spell_done" "$ts" "$until")
  [ "$verdict" = due ] || { printf '%s\n' "$verdict"; return 0; }
  # The turn and the transcript must be the ones the idle time was read from.
  if [ "$(fm_idle_compact_busy_line "$state" "$id" 2>/dev/null)" != "$busy" ] \
    || [ "$(fm_idle_compact_observe "$transcript" "$now" | awk '{ print $5 }')" != "$sig" ]; then
    printf 'changed\n'
    return 0
  fi
  result=$(fm_idle_compact_deliver "$state" "$id")
  case "$result" in
    sent) fm_idle_compact_record_write "$state" "$id" "$spell" "$now" "$tokens" pending ;;
    failed)
      fm_idle_compact_record_write "$state" "$id" "$spell" "$now" "$tokens" failed
      fm_idle_compact_log "$state" "$now" "$id" "$tokens" failed submit-unconfirmed
      ;;
  esac
  printf '%s\n' "$result"
}

# fm_idle_compact_confirm <state-dir> <meta> <id> <now> settles a pending record:
# prints pending|compacted|failed, or nothing when none is pending.
fm_idle_compact_confirm() {
  local state=$1 meta=$2 id=$3 now=$4 sent tokens spell obs cage transcript
  [ "$(fm_idle_compact_record_get "$state" "$id" result)" = pending ] || return 0
  sent=$(fm_idle_compact_record_get "$state" "$id" sent)
  tokens=$(fm_idle_compact_record_get "$state" "$id" tokens)
  spell=$(fm_idle_compact_record_get "$state" "$id" spell)
  case "$sent" in '' | *[!0-9]*) sent=0 ;; esac
  cage=-
  if [ -f "$meta" ] && transcript=$(fm_idle_compact_transcript "$meta") && obs=$(fm_idle_compact_observe "$transcript" "$now"); then
    cage=$(printf '%s\n' "$obs" | awk '{ print $4 }')
  fi
  case "$cage" in
    '' | *[!0-9]*) ;;
    *)
      # A marker written after the /compact; the slack covers clock rounding.
      if [ "$cage" -le $((now - sent + 5)) ]; then
        fm_idle_compact_record_write "$state" "$id" "$spell" "$sent" "$tokens" compacted
        fm_idle_compact_log "$state" "$sent" "$id" "$tokens" compacted
        printf 'compacted\n'
        return 0
      fi
      ;;
  esac
  if [ ! -f "$meta" ] || [ $((now - sent)) -ge "$FM_IDLE_COMPACT_CONFIRM_SECS" ]; then
    fm_idle_compact_record_write "$state" "$id" "$spell" "$sent" "$tokens" failed
    fm_idle_compact_log "$state" "$sent" "$id" "$tokens" failed no-marker
    printf 'failed\n'
    return 0
  fi
  printf 'pending\n'
}

# fm_idle_compact_tick <config-dir> <state-dir> [now]: one pass over the home's
# recorded tasks. Needs fm-backend.sh, fm-busy-lib.sh, fm-classify-lib.sh,
# fm-task-inbox-lib.sh and fm-control-lib.sh sourced.
fm_idle_compact_tick() {
  local config=$1 state=$2 now=${3:-$(date +%s)} meta id rec
  for rec in "$state"/*.idle-compact; do
    [ -f "$rec" ] || continue
    id=$(basename "$rec" .idle-compact)
    fm_idle_compact_confirm "$state" "$state/$id.meta" "$id" "$now" >/dev/null
    # A settled record of a task that is gone has nothing left to guard.
    [ -f "$state/$id.meta" ] || [ "$(fm_idle_compact_record_get "$state" "$id" result)" = pending ] || rm -f "$rec"
  done
  fm_idle_compact_config "$config" || return 0
  for meta in "$state"/*.meta; do
    [ -f "$meta" ] || continue
    id=$(basename "$meta" .meta)
    [ "$(fm_idle_compact_record_get "$state" "$id" result)" != pending ] || continue
    fm_idle_compact_worker "$config" "$state" "$meta" "$id" "$now" >/dev/null
  done
}
