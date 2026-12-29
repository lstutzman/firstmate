#!/usr/bin/env bash
# Record a PR-ready task: store one validated canonical pr=<url> and the forge's
# exact pr_head=<sha> when available, then atomically arm a static merge poll.
# The poll also wakes when a ready pull request or merge request degrades
# after its ready report - a failing check on GitHub, a failed head pipeline
# on GitLab (the readable trace of a merge train dropping the merge request) -
# one wake per head/pipeline transition naming the failed jobs, the forge's
# failure reasons, and the pipeline or check URL, so the worker can be steered
# to fix it; the merged wake itself is unchanged.
# Refuses when bin/fm-dod-lib.sh will not accept the named head as reachable
# outside the worker's disposable copy; in no-mistakes mode a forge-reported
# head is that named head and is already stored on the forge. Registration is
# the gate caller that refreshes the copy's remote-tracking refs before it
# refuses (FM_DOD_REFRESH_REMOTES), because a no-mistakes pipeline pushes from
# its own gate clone and nothing else fetches that push into the copy; the
# fetch also leaves the refs that the gate's other callers read. The
# merge-time re-record (FM_PR_CHECK_MERGE=1) refreshes the same way, while
# bin/fm-pr-merge.sh holds that one task's control lock. Either way a
# project's registered ready evidence (bin/fm-dod-lib.sh) runs here, its
# verdict is recorded as ready_evidence= in the task metadata, and a fail
# refuses - including on the merge-time re-record. A parked task without a
# worktree reuses a recorded pass for this URL and the live forge head, or
# runs the evidence against that head when its parked_head= is still the live
# head and its last done line names this URL; otherwise it refuses.
# The published check is a byte-for-byte copy of bin/fm-pr-poll.sh bound by its
# own registration, so a later repository update does not invalidate it; task and
# PR data live only in a private sidecar and are never interpolated into shell
# source.
# A GitHub pull request URL, a GitLab merge request URL, and a Gerrit change URL
# are all accepted, including a merge request or change on a self-hosted
# instance and a GitHub Enterprise pull request on a host this home names in
# config/github-hosts.
# A GitHub pull request the forge reports as a draft is refused, naming the draft
# state and recording and arming nothing: a draft cannot be merged, so a poll armed on it
# would wait for an event that cannot occur while nobody is asked to act.
# Mark the pull request ready for review, then arm again; a lane that keeps a
# draft on purpose declares a wait instead of reporting done. An unreadable
# draft state does not refuse, matching how the head read below is optional.
# bin/fm-pr-merge.sh records through this script with FM_PR_CHECK_MERGE=1 and
# skips this refusal, because its own merge-time draft refusal is authoritative.
# That merge-time re-record also skips the degraded baseline read below, so it
# makes no forge read the merge's own live reads would duplicate.
# The recorded pr= also frees the task's place in a declared project capacity,
# and pr_at=<epoch>, the time this PR was first recorded, is the ready age that
# landing-lag admission reads (bin/fm-project-capacity-lib.sh).
# A ship task whose project another home merges (merger=<home>,
# bin/fm-project-mode.sh) also hands its PR to that home here, once per PR and
# head; pr_check_merge_handoff below owns the rules.
#
# scan records every task whose status reports a PR that nobody recorded, so
# merge monitoring never depends on the supervisor remembering this command.
# bin/fm-watch.sh runs it at the start of each check sweep. A task reports a PR
# only when its newest crew-declared status line (last_crew_status_line in
# bin/fm-classify-lib.sh) is a done: line in a ready shape
# (fm_dod_ready_note_url in bin/fm-dod-lib.sh) naming a supported PR URL, so
# prose around the URL, a line saying the PR is not ready, and any later crew
# line each leave nothing to record. The one later crew line read past is a
# paused: line whose every PR URL is that ready PR and that names it at least
# once, because a worker declares its review wait right after reporting ready.
# Punctuation around a PR URL in that line and a #fragment after it are ignored.
# A candidate is a task record that is not a
# secondmate or scout and has no pr= line, has the reported pr= but no valid
# published poll, has the reported pr= and a valid poll but a merge handoff
# withheld for a steer (state/<task>.merge-handoff-withheld) that a newer done
# line has cleared, or has a pr= that its status log named and the reported PR
# now replaces; a pr= the log never named is the supervisor's own choice and stays,
# and a merged or retired pr= is never replaced. Each candidate is recorded
# through the ordinary path above, so every refusal still applies. A refusal
# queues a check wake and prints one line naming the task, the URL, and the
# reason, once per task and URL (state/<task>.pr-register-refused), and the scan
# retries silently on later sweeps, so a draft later marked ready is recorded
# without help. The wake is queued before the once-only marker is written, so a
# stop between the two repeats a notice rather than losing it. Each sweep
# starts just after the last task the previous sweep attempted
# (state/.pr-check-scan-cursor), so a registration that hangs or is refused
# cannot take the whole budget on every sweep. Registrations
# stop FM_CHECK_TIMEOUT (default 30) minus 5 seconds after the scan starts; a
# registration cut at that bound reports the same way that the PR merge watch
# could not be armed, once per task and URL (state/<task>.pr-register-timed-out),
# and is retried.
# A registration's remote-ref refresh ends 5 seconds before that bound
# (FM_DOD_REFRESH_DEADLINE), so a registration still refused after it reports
# that refusal instead of being cut. Once that time has passed, the sweep
# starts no further registration, so the cursor stays on the last task that
# had a full turn; the first registration of a sweep still runs, and with no
# time left to fetch it decides on the last-known refs.
#
# release attempts the no-mistakes run release that pr_check_release_nm_run
# below owns for every task, printing one line per failed attempt.
# Usage: fm-pr-check.sh <task-id> <pr-url>
#        fm-pr-check.sh scan
#        fm-pr-check.sh release
set -eu

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
DEGRADED_WATCH_ENABLED=0
[ ! -e "${FM_CONFIG_OVERRIDE:-$FM_HOME/config}/pr-degraded-watch" ] || DEGRADED_WATCH_ENABLED=1

# shellcheck source=bin/fm-pr-lib.sh
. "$SCRIPT_DIR/fm-pr-lib.sh"
# shellcheck source=bin/fm-wake-lib.sh
. "$SCRIPT_DIR/fm-wake-lib.sh"
# shellcheck source=bin/fm-parent-channel-lib.sh
. "$SCRIPT_DIR/fm-parent-channel-lib.sh"
# shellcheck source=bin/fm-dod-lib.sh
. "$SCRIPT_DIR/fm-dod-lib.sh"
# shellcheck source=bin/fm-timeout-lib.sh
. "$SCRIPT_DIR/fm-timeout-lib.sh"

pr_check_reported_url() (  # <status-file> [tolerant]
  local line url rest='' n wait word edge named words waits=()
  [ -f "$1" ] && [ ! -L "$1" ] || exit 1
  line=$(last_crew_status_line "$1")
  if [ "$(status_line_verb "$line")" = "${FM_CLASSIFY_PAUSED_VERB:-$FM_CLASSIFY_PAUSED_VERB_DEFAULT}" ]; then
    rest=$(mktemp) || exit 1
    trap 'rm -f -- "$rest" "$rest.next"' EXIT
    cp -- "$1" "$rest" || exit 1
    while [ "$(status_line_verb "$line")" = "${FM_CLASSIFY_PAUSED_VERB:-$FM_CLASSIFY_PAUSED_VERB_DEFAULT}" ]; do
      waits+=("$(status_line_note "$line")")
      n=$(grep -nFx -- "$line" "$rest" | tail -1 | cut -d: -f1)
      [ -n "$n" ] && head -n "$((n - 1))" "$rest" > "$rest.next" && mv -f -- "$rest.next" "$rest" || exit 1
      line=$(last_crew_status_line "$rest")
    done
  fi
  [ "$(status_line_verb "$line")" = "done" ] || exit 1
  # "tolerant" (the parked-without-copy clause only) reads the URL from a note
  # with prose after it ("PR <url> head <sha> (ready, ...)"); every other
  # caller keeps the strict ready-note shapes.
  if [ "${2:-}" = tolerant ]; then
    url=$(fm_dod_pr_url_from_done_note "$(status_line_note "$line")") || exit 1
  else
    url=$(fm_dod_ready_note_url "$(status_line_note "$line")") || exit 1
  fi
  fm_pr_url_parse "$url" || exit 1
  url=$FM_PR_URL
  # A later wait keeps the ready report only when every PR it names is this one.
  if [ -n "$rest" ]; then
    for wait in ${waits[@]+"${waits[@]}"}; do
      [ -n "$wait" ] || exit 1
      named=0
      read -r -a words <<< "$wait"
      for word in "${words[@]}"; do
        word=${word%%#*}
        edge=${word%%[!\(\[\<\"\']*}
        word=${word#"$edge"}
        edge=${word##*[!.,\;:\!?\)\]\>\"\']}
        word=${word%"$edge"}
        fm_pr_url_parse "$word" || continue
        [ "$FM_PR_URL" = "$url" ] || exit 1
        named=1
      done
      [ "$named" = 1 ] || exit 1
    done
  fi
  printf '%s\n' "$url"
)

pr_check_rotate() {  # <last-id>: start the lines on stdin just after the line for last-id, wrapping
  awk -v last="$1" '{ a[NR] = $0; split($0, f, " "); if (f[1] == last) s = NR } END { for (i = 0; i < NR; i++) print a[(i + s) % NR + 1] }'
}

pr_check_pr_retired() {  # <id> <recorded-url>
  [ -n "$2" ] && fm_pr_url_parse "$2" || return 1
  fm_pr_poll_merge_already_notified "$STATE" "$1" "$FM_PR_PROVIDER" "$FM_PR_HOST" "$FM_PR_PATH" "$FM_PR_NUMBER" && return 0
  fm_pr_poll_retirement_parse "$STATE/$1.pr-poll-retirement" && [ "$FM_PR_RETIRE_URL" = "$2" ]
}

# A no-mistakes ship whose PR another home merges would otherwise keep its run
# watching the PR for the merge, holding one of the machine's few pipeline
# slots until that home lands it. Once the PR is handed off
# (state/<id>.merge-handoff, written by pr_check_merge_handoff below) and the
# worker's latest status event reports that PR checks green, the report a
# worker gives only after its drive call returned checks-passed, which
# `no-mistakes axi handoff` requires, the run is released with that command in
# the task's copy. state/<id>.nm-released records the handed-off PR and head
# that were attempted, so each head is attempted once: a run that
# `no-mistakes axi status` already reads handed_off (the worker released it
# itself, as its brief's done step does) is recorded with no command and no
# line, a success prints a released: line, and a failure prints an actionable: line on stderr and
# leaves the run as it is. An attempt cut short by a caller budget below the
# full bound is not an attempt: it records and reports nothing, so a later
# sweep tries that head again. Nothing is written to the task's status, so an
# office still counts the finished ship as landing. A project this home
# merges, and a task held for the captain, have no handoff record and are
# never released. Registration attempts it straight after the handoff, except
# a scan registration, which discards a registered task's stderr. Every check
# sweep, bin/fm-watch.sh runs `fm-pr-check.sh release`, which attempts it for
# every task, so a PR whose checks go green after its handoff is released too.
pr_check_meta_value() {  # <meta> <key>
  grep "^$2=" "$1" | tail -1 | cut -d= -f2- || true
}

PR_CHECK_RELEASE_BOUND=120
pr_check_release_nm_run() {  # <id> <seconds>
  local id=$1 seconds=$2 meta="$STATE/$1.meta" record="$STATE/$1.merge-handoff" marker="$STATE/$1.nm-released"
  local kind sent url wt last note out rc=0 tmp already=0
  [ -f "$meta" ] && [ ! -L "$meta" ] && [ -f "$record" ] && [ ! -L "$record" ] || return 0
  kind=$(pr_check_meta_value "$meta" kind)
  [ "${kind:-ship}" = ship ] && [ "$(pr_check_meta_value "$meta" mode)" = no-mistakes ] || return 0
  sent=$(cat "$record" 2>/dev/null) || return 0
  url=${sent%% *}
  [ -n "$url" ] && [ "$(pr_check_meta_value "$meta" pr)" = "$url" ] || return 0
  if [ -f "$marker" ] && [ ! -L "$marker" ] && [ "$(cat "$marker" 2>/dev/null)" = "$sent" ]; then
    return 0
  fi
  wt=$(pr_check_meta_value "$meta" worktree)
  [ -n "$wt" ] && [ -d "$wt" ] || return 0
  last=$(_fm_status_latest_event "$STATE/$id.status" merge-handoff-)
  [ "$(status_line_verb "$last")" = "done" ] || return 0
  note=$(status_line_note "$last")
  fm_dod_note_reports_ci_ready "$note" || return 0
  case " $note " in
    *"$url"[^[:alnum:]]*) ;;
    *) return 0 ;;
  esac
  out=$(cd "$wt" && fm_run_timed "$(( seconds < 20 ? seconds : 20 ))" no-mistakes axi status 2>/dev/null) || out=
  if [ "$(fm_nm_strip_quotes "$(fm_nm_field "$out" status)")" = handed_off ]; then
    already=1
  else
    out=$(cd "$wt" && fm_run_timed "$seconds" no-mistakes axi handoff 2>&1) || rc=$?
    ! fm_timed_out "$rc" || [ "$seconds" -ge "$PR_CHECK_RELEASE_BOUND" ] || return 0
  fi
  { tmp=$(mktemp "$STATE/.fm-nm-released.XXXXXX") && printf '%s\n' "$sent" > "$tmp" && mv -f -- "$tmp" "$marker"; } \
    || { [ -z "${tmp:-}" ] || rm -f -- "$tmp"; printf 'actionable: %s could not record its no-mistakes run release, so a later sweep attempts it again\n' "$id" >&2; }
  if [ "$rc" -eq 0 ]; then
    [ "$already" = 1 ] || printf 'released: the no-mistakes run of %s, whose PR %s waits on another home to merge it\n' "$id" "$url"
  else
    out=$(printf '%s' "$out" | tr '\n' ' ' | cut -c1-200)
    printf 'actionable: %s could not release its no-mistakes run after its PR %s was handed off (rc=%s), so the run still holds a pipeline slot: %s\n' "$id" "$url" "$rc" "$out" >&2
  fi
}

pr_check_release_sweep() {
  local budget start meta id left err
  budget=${FM_CHECK_TIMEOUT:-30}
  case "$budget" in ''|*[!0-9]*) budget=30 ;; esac
  budget=$((budget - 5))
  start=$(date +%s)
  for meta in "$STATE"/*.meta; do
    [ -f "$meta" ] && [ ! -L "$meta" ] || continue
    id=${meta##*/}
    id=${id%.meta}
    fm_pr_task_id_valid "$id" || continue
    left=$((start + budget - $(date +%s)))
    [ "$left" -gt 0 ] || break
    [ "$left" -le "$PR_CHECK_RELEASE_BOUND" ] || left=$PR_CHECK_RELEASE_BOUND
    err=$(pr_check_release_nm_run "$id" "$left" 2>&1 >/dev/null) || true
    [ -z "$err" ] || printf '%s\n' "${err#actionable: }"
  done
}

# 0 when task <id>'s steering inbox holds a steer written after its latest done
# line, so the supervisor has told the worker something its done line does not
# answer. The watcher's own job-wait notice is no steer (fm_office_steer_after in
# bin/fm-office-authority-lib.sh: its body opens with a fixed sentence, because a
# record carries no sender); any unhandled record counts. A done line with no
# readable time withholds nothing, so the handoff waits only on what it can read.
pr_check_steer_after_done() {  # <id>
  local status="$STATE/$1.status" line done_at
  if ! declare -F fm_office_inbox_quiet_since >/dev/null; then
    # shellcheck source=bin/fm-office-authority-lib.sh
    . "$SCRIPT_DIR/fm-office-authority-lib.sh"
  fi
  [ -f "$status" ] && [ ! -L "$status" ] && [ -r "$status" ] || return 1
  line=$(grep -E '^[[:space:]]*done([[:space:]:[]|$)' "$status" 2>/dev/null | tail -n 1) || return 1
  [ -n "$line" ] || return 1
  done_at=$(status_line_at_epoch "$line") || return 1
  ! fm_office_inbox_quiet_since "$STATE" "$1" "$done_at"
}

pr_check_scan() {
  local budget start meta id kind url recorded replaces left refused timed_out marker note line err rc tmp candidates='' cursor_file cursor
  local refresh_deadline attempted now
  budget=${FM_CHECK_TIMEOUT:-30}
  case "$budget" in ''|*[!0-9]*) budget=30 ;; esac
  budget=$((budget - 5))
  start=$(date +%s)
  export FM_HOME FM_STATE_OVERRIDE="$STATE"
  for meta in "$STATE"/*.meta; do
    [ -f "$meta" ] && [ ! -L "$meta" ] || continue
    id=${meta##*/}
    id=${id%.meta}
    fm_pr_task_id_valid "$id" || continue
    kind=$(sed -n 's/^kind=//p' "$meta" | tail -1)
    case "$kind" in secondmate|scout) continue ;; esac
    url=$(pr_check_reported_url "$STATE/$id.status") || continue
    recorded=$(grep '^pr=' "$meta" | tail -1 | cut -d= -f2- || true)
    pr_check_pr_retired "$id" "$recorded" && continue
    replaces=
    if [ "$recorded" = "$url" ]; then
      if fm_pr_poll_artifacts_valid "$STATE" "$id" "$SCRIPT_DIR/fm-pr-poll.sh"; then
        # A handoff withheld for a steer is owed again once a newer done line clears it.
        [ -f "$STATE/$id.merge-handoff-withheld" ] && [ ! -L "$STATE/$id.merge-handoff-withheld" ] || continue
        ! pr_check_steer_after_done "$id" || continue
      fi
    elif [ -n "$recorded" ]; then
      fm_dod_status_names_pr "$STATE/$id.status" "$recorded" || continue
      replaces=$recorded
    fi
    candidates="$candidates$id $url $replaces"$'\n'
  done
  cursor_file="$STATE/.pr-check-scan-cursor"
  cursor=$(cat "$cursor_file" 2>/dev/null || true)
  candidates=$(printf '%s' "$candidates" | pr_check_rotate "$cursor")
  refresh_deadline=$((start + budget - 5))
  attempted=0
  while IFS=' ' read -r id url replaces; do
    [ -n "$id" ] || continue
    now=$(date +%s)
    left=$((start + budget - now))
    [ "$left" -gt 0 ] || break
    [ "$attempted" = 0 ] || [ "$now" -lt "$refresh_deadline" ] || break
    attempted=1
    refused="$STATE/$id.pr-register-refused"
    timed_out="$STATE/$id.pr-register-timed-out"
    printf '%s\n' "$id" > "$cursor_file" 2>/dev/null || true
    rc=0
    # The grace lets a registration cut at the bound run its cleanup trap.
    err=$( (fm_exec_timed "$left" 2 env FM_PR_CHECK_SCAN=1 FM_PR_CHECK_SCAN_REPLACES="$replaces" \
      FM_DOD_REFRESH_DEADLINE="$refresh_deadline" \
      bash "$SCRIPT_DIR/fm-pr-check.sh" "$id" "$url") 2>&1 >/dev/null) || rc=$?
    if [ "$rc" -eq 0 ]; then
      rm -f -- "$refused" "$timed_out"
      printf '%s\n' "$err" | sed -n 's/^actionable: //p' | while IFS= read -r note; do
        line="$id registered $url, but $note"
        fm_wake_append check pr-register "check: pr-register: $line" || continue
        printf '%s\n' "$line"
      done
      continue
    fi
    if fm_timed_out "$rc"; then
      marker=$timed_out
      note="its PR merge watch could not be armed: registration timed out after ${left}s, and later sweeps keep retrying"
    else
      marker=$refused
      err=$(printf '%s\n' "$err" | sed -n 's/^error: //p' | head -1)
      if [[ $err =~ ^ready\ evidence\ [^\ ]+\ refused\ [^\ ]+\ at\ [0-9a-f]+:\ deferred:\  ]]; then
        # A ready-evidence command's own "not yet, by design" (a stacked lower member): mark it and retry silently each sweep.
        if [ ! -f "$marker" ] || [ -L "$marker" ] || [ "$(cat "$marker")" != "$url" ]; then
          if tmp=$(mktemp "$STATE/.pr-register-refused.XXXXXX"); then
            { printf '%s\n' "$url" > "$tmp" && mv -f -- "$tmp" "$marker"; } || rm -f -- "$tmp"
          fi
        fi
        continue
      fi
      note="it was not recorded: ${err:-registration failed}"
    fi
    if [ -f "$marker" ] && [ ! -L "$marker" ] && [ "$(cat "$marker")" = "$url" ]; then
      continue
    fi
    line="$id reported $url in a done line, but $note"
    fm_wake_append check pr-register "check: pr-register: $line" || continue
    if tmp=$(mktemp "$STATE/.pr-register-refused.XXXXXX"); then
      { printf '%s\n' "$url" > "$tmp" && mv -f -- "$tmp" "$marker"; } || rm -f -- "$tmp"
    fi
    printf '%s\n' "$line"
  done <<EOF_SCAN
$candidates
EOF_SCAN
}

if [ "$#" -eq 1 ] && [ "$1" = scan ]; then
  pr_check_scan
  exit 0
fi
if [ "$#" -eq 1 ] && [ "$1" = release ]; then
  pr_check_release_sweep
  exit 0
fi


if [ "$#" -ne 2 ]; then
  echo "error: invalid PR check request" >&2
  exit 2
fi
ID=$1
RAW_URL=$2
if ! fm_pr_task_id_valid "$ID" || ! fm_pr_url_parse "$RAW_URL"; then
  echo "error: invalid PR check request" >&2
  exit 2
fi
URL=$FM_PR_URL
PROVIDER=$FM_PR_PROVIDER
HOST=$FM_PR_HOST
PROJECT_PATH=$FM_PR_PATH
NUMBER=$FM_PR_NUMBER
# gh and gh-axi address github.com unless told otherwise, so a GitHub Enterprise
# host is exported once here and every forge read this run makes, including the
# bin/fm-dod-lib.sh children, addresses the host the recorded identity names.
# A gitlab, gerrit, or forgejo run keeps its own per-call host handling.
if [ "$PROVIDER" = github ]; then
  fm_pr_github_host_export "$HOST"
fi

# Task-derived paths are constructed only after the canonical ID validation.
META="$STATE/$ID.meta"
if [ ! -f "$META" ] || [ -L "$META" ] || [ "$(fm_pr_file_link_count "$META")" != 1 ]; then
  echo "error: task metadata is unavailable" >&2
  exit 1
fi

# A secondmate is a persistent worker, not a delivery lane: it never owns a
# pull request of its own. A URL reported on its routed status channel belongs
# to a task inside the mate's own home, which records and watches it there;
# arming a merge watch here would queue the mate itself for teardown as landed
# work once that pull request merges.
KIND=$(grep '^kind=' "$META" | tail -1 | cut -d= -f2- || true)
if [ "$KIND" = secondmate ]; then
  echo "error: $ID is a secondmate, not a delivery lane - $URL was reported on its status channel but belongs to a task in the mate's own home, which arms its own merge watch" >&2
  exit 1
fi

# A prior exact merged result may have queued its durable wake immediately
# before interruption.
# Finish only its identity-bound receipt before publishing a replacement poll.
fm_pr_poll_retirement_recover_one "$STATE" "$ID" "$SCRIPT_DIR/fm-pr-poll.sh" || {
  echo "error: pending PR poll retirement could not be validated" >&2
  exit 1
}

# Refuse to arm a watch with no CLI on PATH to read it. The poll is silent on
# every error by design, so a missing CLI would be indistinguishable from a
# change that is never merged. Arming is the one point where that can be
# reported, so the absent tool stops the watch here instead of watching nothing.
# The Gerrit poll also needs jq, because Gerrit's status has to be read out of a
# structured record rather than off a rendered line: the tool's own table prints
# a change's subject before its status, and a subject is free text.
if [ "$PROVIDER" = gitlab ] && ! command -v glab >/dev/null 2>&1; then
  echo "error: watching a GitLab merge request requires glab on PATH" >&2
  exit 1
fi
# The GitLab poll reads the merge request as JSON (glab -F json), the same
# read the merge path makes, because its head pipeline state - the readable
# trace of a merge train dropping the merge request - exists only there. A
# missing jq would leave the poll silent on every read, so arming refuses for
# the same reason it refuses without glab.
if [ "$PROVIDER" = gitlab ] && [ "$DEGRADED_WATCH_ENABLED" = 1 ] && ! command -v jq >/dev/null 2>&1; then
  echo "error: watching a GitLab merge request requires jq on PATH" >&2
  exit 1
fi
if [ "$PROVIDER" = gerrit ]; then
  if ! command -v gerrit-axi >/dev/null 2>&1; then
    echo "error: watching a Gerrit change requires gerrit-axi on PATH" >&2
    exit 1
  fi
  if ! command -v jq >/dev/null 2>&1; then
    echo "error: watching a Gerrit change requires jq on PATH" >&2
    exit 1
  fi
fi

# Refuse to arm a Forgejo watch with no tea or jq on PATH, for the same reason
# as the GitLab and Gerrit cases above. tea also addresses a repo by slug only, resolving the
# host from a named "tea login" rather than from the URL the way gh and glab
# do, so a poll can only ever succeed when exactly one registered login
# matches this host; refuse now rather than watch something that can never
# resolve. This duplicates bin/fm-pr-poll.sh's own login match deliberately:
# that script is a static, standalone watcher body with no sourced
# dependency, so it re-derives the same match at every poll instead of
# trusting a name recorded here.
if [ "$PROVIDER" = forgejo ]; then
  if ! command -v tea >/dev/null 2>&1 || ! command -v jq >/dev/null 2>&1; then
    echo "error: watching a Forgejo pull request requires tea and jq on PATH" >&2
    exit 1
  fi
  fm_pr_forgejo_login "$HOST" >/dev/null || {
    echo "error: watching a Forgejo pull request at $HOST requires exactly one 'tea login' registered for that host (see 'tea login list')" >&2
    exit 1
  }
fi

# The draft state is read before anything is recorded or armed. Only a positive
# draft reading refuses, because an unreadable one must not block arming.
if [ "$PROVIDER" = github ] && [ "${FM_PR_CHECK_MERGE:-}" != 1 ] && command -v gh >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
  DRAFT_JSON=$(gh pr view "$URL" --json isDraft 2>/dev/null || true)
  if [ "$(fm_pr_json_draft_state "$DRAFT_JSON")" = true ]; then
    echo "error: $URL is a draft pull request; a draft cannot be merged, so merge monitoring would wait for an event that cannot occur - mark it ready for review and arm again, or declare a wait instead of done if the draft is deliberate" >&2
    exit 1
  fi
fi

"$FM_ROOT/bin/fm-guard.sh" || true

# pr_head is recorded only when the forge's CLI can supply it. gh exposes the
# head commit as a selectable field; plain glab exposes it only inside its JSON
# output, which would need a JSON processor firstmate does not require, and
# tea's single-PR view ignores field selection entirely, so neither a GitLab
# nor a Forgejo task records a pr_head here, and neither does a Gerrit task: a
# Gerrit revision names one patch set, every amend or rebase is a new patch set,
# and bin/fm-review-diff.sh has no Gerrit path to resolve a current head with,
# so a recorded revision would silently become the reviewed content. Both
# consumers already treat it as optional:
# bin/fm-teardown.sh reads the head from the forge at teardown rather than from
# metadata and falls back to its provider-agnostic content check, and
# bin/fm-review-diff.sh fetches a pull request head from the remote when none is
# recorded and otherwise diffs the local branch, which is the current content.
# bin/fm-pr-merge.sh reads a GitLab or Forgejo head live at merge time for the
# same reason, and treats a recorded value that disagrees as stale rather than
# authoritative.
WT=$(fm_dod_meta_value "$META" worktree)
MODE=$(fm_dod_meta_value "$META" mode)
PARKED_WITHOUT_COPY=0
if [ "${KIND:-ship}" = ship ] && [ "$MODE" != local-only ] \
  && [ "$(fm_dod_meta_value "$META" parked)" = 1 ] && ! grep -q '^worktree=' "$META"; then
  PARKED_WITHOUT_COPY=1
fi
# Adopted and parked tasks have no worker copy. gh can read a full PR URL
# from the state directory.
HEAD_DIR=
if [ -n "$WT" ] && [ -d "$WT" ]; then
  HEAD_DIR=$WT
elif [ "$PARKED_WITHOUT_COPY" = 1 ] || [ "$(fm_dod_meta_value "$META" adopted)" = 1 ]; then
  HEAD_DIR=$STATE
fi
PR_HEAD=
if [ "$PROVIDER" = github ] && [ -n "$HEAD_DIR" ] && command -v gh >/dev/null 2>&1; then
  if REMOTE_HEAD=$(cd "$HEAD_DIR" && gh pr view "$URL" --json headRefOid -q .headRefOid 2>/dev/null) \
    && fm_pr_head_valid "$REMOTE_HEAD"; then
    PR_HEAD=$REMOTE_HEAD
  fi
fi

PROJECT=$(grep '^project=' "$META" | tail -1 | cut -d= -f2- || true)
# The gate is asked about the ready report this task's worker was told to give;
# on a Gerrit change both publishing modes report the same published line.
case "$PROVIDER:$MODE" in
  gerrit:*) DONE_LINE="done: PR $URL published for review" ;;
  *:no-mistakes|*:) DONE_LINE="done: PR $URL checks green" ;;
  *) DONE_LINE="done: PR $URL" ;;
esac
FM_DOD_REFRESH_REMOTES=1
# A forge-reported no-mistakes head is the named head and skips that gate. Any
# other mode is given the forge head too, because a copy that moved on to another
# branch is judged against the PR's head rather than its own HEAD.
# A merge-time re-record runs under the control lock bin/fm-pr-merge.sh already
# holds (it exports FM_MERGE_HOLDS_CONTROL_LOCK), so the gate is told to skip
# that lock while still taking the live metadata lock.
if [ "$PARKED_WITHOUT_COPY" = 0 ] \
  && { [ -z "$PR_HEAD" ] || ! fm_dod_forge_head_is_named_head "$MODE"; } \
  && fm_dod_should_gate_ship_done "${KIND:-ship}" "$MODE" "$DONE_LINE" \
  && ! GATE_REASON=$(fm_dod_accept_named_head "${KIND:-ship}" "$MODE" "$WT" "$PROJECT" "$DONE_LINE" "$STATE" "$ID" "$META" \
    "${FM_MERGE_HOLDS_CONTROL_LOCK:+control-locked}" "$PR_HEAD"); then
  echo "error: $GATE_REASON" >&2
  exit 1
fi
# Registration is where a project's ready evidence runs; its recorded verdict
# is what every later done gate reads (bin/fm-dod-lib.sh).
if [ "$PARKED_WITHOUT_COPY" = 0 ] && [ "${KIND:-ship}" = ship ] \
  && ! GATE_REASON=$(fm_dod_ready_evidence_register "$META" "$MODE" "$WT" "$PROJECT" "$URL" "$PR_HEAD"); then
  echo "error: $GATE_REASON" >&2
  exit 1
fi
# A parked task has no copy to read a head from, and pc-ready reads only the
# URL, the head and the project clone. It registers against the live forge head
# when the task's last done line names this URL and the head it parked at
# (parked_head=, which park proves equal to the PR head at that done) is still
# the live head. A moved head, another URL, or a recorded pass for this head
# and URL leaves the check below to decide (FLEET-576 owns the recorded-pass path).
if [ "$PARKED_WITHOUT_COPY" = 1 ] && [ -n "$PR_HEAD" ] \
  && [ "$(fm_dod_meta_value "$META" parked_head)" = "$PR_HEAD" ] \
  && [ "$(fm_dod_meta_value "$META" ready_evidence)" != "pass $PR_HEAD $URL" ] \
  && [ "$(pr_check_reported_url "$STATE/$ID.status" tolerant 2>/dev/null || true)" = "$URL" ] \
  && ! GATE_REASON=$(fm_dod_ready_evidence_register "$META" no-mistakes "" "$PROJECT" "$URL" "$PR_HEAD"); then
  echo "error: $GATE_REASON" >&2
  exit 1
fi

META_TMP=
BASELINE_BACKUP=
BASELINE_BACKUP_COMPLETE=0
META_LOCK=
META_LOCK_HELD=0
MERGE_NOTICE_LOCK=
MERGE_NOTICE_LOCK_HELD=0
PR_POLL_PUBLISH_LOCK=
PR_POLL_PUBLISH_LOCK_HELD=0
CONTROL_LOCK=
CONTROL_LOCK_HELD=0
pr_check_cleanup() {
  if [ -n "$BASELINE_BACKUP" ] && [ -d "$BASELINE_BACKUP" ] \
    && declare -F restore_baselines >/dev/null; then
    if restore_baselines; then
      rm -rf -- "$BASELINE_BACKUP"
      BASELINE_BACKUP=
    else
      echo "error: could not restore previous PR poll registration; backup retained at $BASELINE_BACKUP" >&2
    fi
  fi
  fm_pr_poll_cleanup
  [ -z "$META_TMP" ] || rm -f -- "$META_TMP"
  if [ "$PR_POLL_PUBLISH_LOCK_HELD" = 1 ]; then
    fm_lock_release "$PR_POLL_PUBLISH_LOCK" || true
    PR_POLL_PUBLISH_LOCK_HELD=0
  fi
  if [ "$CONTROL_LOCK_HELD" = 1 ]; then
    fm_lock_release "$CONTROL_LOCK" || true
    CONTROL_LOCK_HELD=0
  fi
  if [ "$MERGE_NOTICE_LOCK_HELD" = 1 ]; then
    fm_lock_release "$MERGE_NOTICE_LOCK" || true
    MERGE_NOTICE_LOCK_HELD=0
  fi
  if [ "$META_LOCK_HELD" = 1 ]; then
    fm_lock_release "$META_LOCK" || true
    META_LOCK_HELD=0
  fi
}
trap pr_check_cleanup EXIT
trap 'exit 1' HUP INT TERM
fm_pr_poll_prepare "$STATE" "$ID" "$PROVIDER" "$URL" "$HOST" "$PROJECT_PATH" "$NUMBER" "$SCRIPT_DIR/fm-pr-poll.sh" \
  || { echo "error: could not prepare PR poll" >&2; exit 1; }

# The degraded dedupe baseline is the poll's own reading at the ready report:
# a change already degraded is not news, and a merge request already on its
# merge train arms the wake for its drop. It is read first, under the task's
# control lock the watcher holds while it reads and dedupes, and before the
# metadata is rewritten: a stalled or failed read fails registration with the
# task metadata and the previously published poll unchanged. Lock order is
# control -> meta -> publish. A merge-time re-record neither takes the lock
# (bin/fm-pr-merge.sh already holds it) nor reads or rewrites the baseline: it
# records before any forge call, and the marker it leaves is keyed to the PR
# identity, so it can only ever match the PR it was written for.
BASELINE_TRAIN=0
BASELINE_DEGRADED=
if [ "${FM_PR_CHECK_MERGE:-}" != 1 ] && [ "$DEGRADED_WATCH_ENABLED" = 1 ]; then
  CONTROL_LOCK="$STATE/.control-$ID.lock"
  fm_lock_acquire_wait "$CONTROL_LOCK" || exit 1
  CONTROL_LOCK_HELD=1
  # The read runs under the control lock the watcher waits on, so it is
  # bounded by the watcher's own check bound.
  BASELINE_RC=0
  BASELINE=$(fm_run_timed "${FM_CHECK_TIMEOUT:-30}" "$SCRIPT_DIR/fm-pr-poll.sh" --baseline "$PROVIDER" "$URL" "$HOST" "$PROJECT_PATH" "$NUMBER" 2>/dev/null) || BASELINE_RC=$?
  if [ "$BASELINE_RC" != 0 ] && [ "$BASELINE_RC" != 3 ]; then
    if [ "$BASELINE_RC" = 124 ]; then
      echo "error: baseline read of the PR poll timed out" >&2
    else
      echo "error: baseline read of the PR poll failed" >&2
    fi
    exit 1
  fi
  BASELINE_TRAIN_UNKNOWN=0
  while IFS= read -r baseline_line; do
    case $baseline_line in
      ontrain) BASELINE_TRAIN=1 ;;
      train=unknown) BASELINE_TRAIN_UNKNOWN=1 ;;
      'degraded head='*|'degraded pipeline='*)
        BASELINE_DEGRADED=${baseline_line#degraded }
        BASELINE_DEGRADED=${BASELINE_DEGRADED%% *}
        ;;
    esac
  done <<EOF
$BASELINE
EOF
  if [ "$BASELINE_TRAIN_UNKNOWN" = 1 ]; then
    echo "error: merge-train baseline read was inconclusive" >&2
    exit 1
  fi
fi

META_LOCK=$(fm_meta_lock_path "$META") || exit 1
fm_lock_acquire_wait "$META_LOCK"
META_LOCK_HELD=1
[ -f "$META" ] && [ ! -L "$META" ] && [ "$(fm_pr_file_link_count "$META")" = 1 ] \
  || { echo "error: task metadata is unavailable" >&2; exit 1; }
if [ "$PARKED_WITHOUT_COPY" = 1 ]; then
  if [ "$(fm_dod_meta_value "$META" parked)" != 1 ] || grep -q '^worktree=' "$META"; then
    echo "error: task $ID changed while reading the PR head. Retry registration." >&2
    exit 1
  fi
  if [ -z "$PR_HEAD" ] || [ "$(fm_dod_meta_value "$META" ready_evidence)" != "pass $PR_HEAD $URL" ]; then
    echo "error: task $ID is parked and needs a relaunch. No passing ready evidence matches the live head of $URL." >&2
    exit 1
  fi
fi
# A scan gathers its candidates before it registers them, so the supervisor may
# have recorded another PR meanwhile; that choice is never overwritten. Only the
# exact pr= the scan chose to replace gives way, and only while its merge is
# unrecorded: the merge-notification lock bin/fm-merge-outcome-lib.sh records a
# merge under is held from that recheck through the pr= write, so a replacement
# never interleaves with the record of the PR it replaces.
if [ "${FM_PR_CHECK_SCAN:-}" = 1 ]; then
  RECORDED_PR=$(grep '^pr=' "$META" | tail -1 | cut -d= -f2- || true)
  if [ -n "${FM_PR_CHECK_SCAN_REPLACES:-}" ] && [ "$RECORDED_PR" = "$FM_PR_CHECK_SCAN_REPLACES" ]; then
    MERGE_NOTICE_LOCK="$STATE/$ID.pr-poll-merge-notified.lock"
    fm_lock_acquire_wait "$MERGE_NOTICE_LOCK"
    MERGE_NOTICE_LOCK_HELD=1
    pr_check_pr_retired "$ID" "$RECORDED_PR" && exit 0
    if [ "$RECORDED_PR" = "${FM_PR_CHECK_SCAN_REPLACES:-}" ]; then
      reported=$(pr_check_reported_url "$STATE/$ID.status") || exit 0
      [ "$reported" = "$URL" ] || exit 0
    fi
  fi
  [ -z "$RECORDED_PR" ] || [ "$RECORDED_PR" = "$URL" ] \
    || [ "$RECORDED_PR" = "${FM_PR_CHECK_SCAN_REPLACES:-}" ] || exit 0
fi
META_DEVICE=$(fm_pr_file_device "$META") || exit 1
STATE_DEVICE=$(fm_pr_file_device "$STATE") || exit 1
[ "$META_DEVICE" = "$STATE_DEVICE" ] || { echo "error: task metadata is unavailable" >&2; exit 1; }
META_TMP=$(mktemp "$STATE/.fm-pr-meta.XXXXXX") || exit 1
OLD_PR=
OLD_PR_AT=
while IFS= read -r line || [ -n "$line" ]; do
  case "$line" in
    pr=*) OLD_PR=${line#pr=} ;;
    pr_at=*) OLD_PR_AT=${line#pr_at=} ;;
    pr_head=*) ;;
    *) printf '%s\n' "$line" >> "$META_TMP" || exit 1 ;;
  esac
done < "$META"
# The ready time is when this PR was first recorded, so recording the same PR
# again keeps it. It precedes pr= because the identity parse rejects any
# unrecognised line after pr=.
case "$OLD_PR_AT" in
  '' | *[!0-9]*) OLD_PR_AT= ;;
esac
if [ "$OLD_PR" = "$URL" ] && [ -n "$OLD_PR_AT" ]; then
  PR_AT=$OLD_PR_AT
else
  PR_AT=$(date +%s)
fi
printf 'pr_at=%s\n' "$PR_AT" >> "$META_TMP" || exit 1
printf 'pr=%s\n' "$URL" >> "$META_TMP" || exit 1
[ -z "$PR_HEAD" ] || printf 'pr_head=%s\n' "$PR_HEAD" >> "$META_TMP" || exit 1
chmod 0600 "$META_TMP" || exit 1
fm_pr_private_file_valid "$META_TMP" 600 "$STATE_DEVICE" || exit 1
fm_pr_metadata_identity_parse "$META_TMP" || exit 1
[ "$FM_PR_META_PROVIDER" = "$PROVIDER" ] && [ "$FM_PR_META_URL" = "$URL" ] \
  && [ "$FM_PR_META_HOST" = "$HOST" ] && [ "$FM_PR_META_PATH" = "$PROJECT_PATH" ] \
  && [ "$FM_PR_META_NUMBER" = "$NUMBER" ] || exit 1
fm_pr_regular_destination_on_device_or_absent "$META" "$STATE_DEVICE" || exit 1

# Keep the current registration recoverable until all replacement files commit.
if [ "${FM_PR_CHECK_MERGE:-}" != 1 ] && { [ "$DEGRADED_WATCH_ENABLED" = 1 ] || { [ "${FM_PR_CHECK_SCAN:-}" = 1 ] && [ "${RECORDED_PR:-}" = "${FM_PR_CHECK_SCAN_REPLACES:-}" ] && [ -n "${RECORDED_PR:-}" ]; }; }; then
  BASELINE_BACKUP=$(mktemp -d "$STATE/.fm-pr-baseline.XXXXXX") || exit 1
  restore_baselines() {
    local artifact backup
    for artifact in "$META" "$STATE/$ID.pr-poll-degraded" "$STATE/$ID.pr-poll-train" \
      "$STATE/$ID.check.sh" "$STATE/$ID.pr-poll" "$STATE/$ID.pr-poll-registration"; do
      backup="$BASELINE_BACKUP/$(basename "$artifact")"
      if [ -e "$backup" ]; then
        rm -f -- "$artifact" || return 1
        mv -- "$backup" "$artifact" || return 1
      elif [ "$BASELINE_BACKUP_COMPLETE" = 1 ]; then
        rm -f -- "$artifact" || return 1
      fi
    done
  }
  baseline_failure() {
    exit 1
  }
  for artifact in "$META" "$STATE/$ID.pr-poll-degraded" "$STATE/$ID.pr-poll-train" \
    "$STATE/$ID.check.sh" "$STATE/$ID.pr-poll" "$STATE/$ID.pr-poll-registration"; do
    [ -e "$artifact" ] || [ -L "$artifact" ] || continue
    [ -f "$artifact" ] && [ ! -L "$artifact" ] \
      && [ "$(fm_pr_file_device "$artifact")" = "$STATE_DEVICE" ] \
      && [ "$(fm_pr_file_link_count "$artifact")" = 1 ] || { rm -rf -- "$BASELINE_BACKUP"; exit 1; }
  done
  for artifact in "$META" "$STATE/$ID.pr-poll-degraded" "$STATE/$ID.pr-poll-train"; do
    [ -e "$artifact" ] || [ -L "$artifact" ] || continue
    mv -- "$artifact" "$BASELINE_BACKUP/$(basename "$artifact")" || baseline_failure
  done
fi
mv -f -- "$META_TMP" "$META" || { [ -z "${BASELINE_BACKUP:-}" ] || baseline_failure; exit 1; }
META_TMP=
fm_pr_private_file_valid "$META" 600 "$STATE_DEVICE" || { [ -z "${BASELINE_BACKUP:-}" ] || baseline_failure; exit 1; }
fm_pr_metadata_identity_parse "$META" || { [ -z "${BASELINE_BACKUP:-}" ] || baseline_failure; exit 1; }
[ "$FM_PR_META_PROVIDER" = "$PROVIDER" ] && [ "$FM_PR_META_URL" = "$URL" ] \
  && [ "$FM_PR_META_HOST" = "$HOST" ] && [ "$FM_PR_META_PATH" = "$PROJECT_PATH" ] \
  && [ "$FM_PR_META_NUMBER" = "$NUMBER" ] || { [ -z "${BASELINE_BACKUP:-}" ] || baseline_failure; exit 1; }
if [ "$MERGE_NOTICE_LOCK_HELD" = 1 ]; then
  fm_lock_release "$MERGE_NOTICE_LOCK"
  MERGE_NOTICE_LOCK_HELD=0
fi

PR_POLL_PUBLISH_LOCK="$STATE/.pr-poll-publish-$ID.lock"
fm_lock_acquire_wait "$PR_POLL_PUBLISH_LOCK" || { [ -z "${BASELINE_BACKUP:-}" ] || baseline_failure; exit 1; }
PR_POLL_PUBLISH_LOCK_HELD=1
if [ -n "${BASELINE_BACKUP:-}" ]; then
  for artifact in "$STATE/$ID.check.sh" "$STATE/$ID.pr-poll" "$STATE/$ID.pr-poll-registration"; do
    [ -e "$artifact" ] || [ -L "$artifact" ] || continue
    mv -- "$artifact" "$BASELINE_BACKUP/$(basename "$artifact")" || baseline_failure
  done
  BASELINE_BACKUP_COMPLETE=1
  if [ -n "$BASELINE_DEGRADED" ]; then
    fm_pr_poll_degraded_mark_notified "$STATE" "$ID" \
      "$PROVIDER" "$HOST" "$PROJECT_PATH" "$NUMBER" "$BASELINE_DEGRADED" || baseline_failure
  else
    rm -f -- "$STATE/$ID.pr-poll-degraded" || baseline_failure
  fi
  if [ "${BASELINE_TRAIN:-0}" = 1 ]; then
    fm_pr_poll_degraded_mark_notified "$STATE" "$ID" \
      "$PROVIDER" "$HOST" "$PROJECT_PATH" "$NUMBER" train=on || baseline_failure
  else
    rm -f -- "$STATE/$ID.pr-poll-train" || baseline_failure
  fi
fi
if fm_pr_poll_publish_prepared; then
  fm_lock_release "$PR_POLL_PUBLISH_LOCK" || { [ -z "${BASELINE_BACKUP:-}" ] || baseline_failure; exit 1; }
  PR_POLL_PUBLISH_LOCK_HELD=0
else
  fm_lock_release "$PR_POLL_PUBLISH_LOCK" || { [ -z "${BASELINE_BACKUP:-}" ] || baseline_failure; exit 1; }
  PR_POLL_PUBLISH_LOCK_HELD=0
  echo "error: could not publish PR poll" >&2
  [ -z "${BASELINE_BACKUP:-}" ] || baseline_failure
  exit 1
fi
fm_lock_release "$META_LOCK" || { [ -z "${BASELINE_BACKUP:-}" ] || baseline_failure; exit 1; }
META_LOCK_HELD=0
if [ "$CONTROL_LOCK_HELD" = 1 ]; then
  fm_lock_release "$CONTROL_LOCK" || { [ -z "${BASELINE_BACKUP:-}" ] || baseline_failure; exit 1; }
  CONTROL_LOCK_HELD=0
fi
if [ -n "${BASELINE_BACKUP:-}" ]; then
  OBSOLETE_BASELINE_BACKUP=$BASELINE_BACKUP
  BASELINE_BACKUP=
  BASELINE_BACKUP_COMPLETE=0
  rm -rf -- "$OBSOLETE_BASELINE_BACKUP"
fi
# A registered PR ends its own gate-edit grant (bin/fm-gate-grant.sh header): the
# grant naming this PR and any grant made before a PR existed. A grant for another
# PR in the same task stays, so a landing task registering its own PR keeps the
# grants of its pile. A refusal never undoes the PR.
"$SCRIPT_DIR/fm-gate-grant.sh" revoke "$ID" --registered "$URL" --reason "PR registered: $URL" >/dev/null \
  || printf 'actionable: PR %s is registered but the gate grant for %s could not be removed; run fm-gate-grant.sh revoke %s --pr %s\n' "$URL" "$ID" "$ID" "$URL" >&2
# Opt-in fleet activity ledger (docs/fleet-ledger.md); off costs one file test.
# The merge-time re-record is not a new review-ready PR, so it writes nothing.
[ ! -e "${FM_CONFIG_OVERRIDE:-$FM_HOME/config}/fleet-ledger" ] || [ "${FM_PR_CHECK_MERGE:-}" = 1 ] \
  || FM_HOME=$FM_HOME FM_STATE_OVERRIDE=$STATE "$SCRIPT_DIR/fm-fleet-ledger.sh" pr_ready "$ID" "$URL" || true
# The contribution observer uses the same authenticated check mechanism and
# owns verdict freshness, required actors and external feedback separately from
# the exact merged-state poll. Registration is local and performs no forge read.
if command -v jq >/dev/null 2>&1; then
  "$SCRIPT_DIR/fm-contributions.sh" arm >/dev/null \
    || printf 'contributions: observation not armed; coverage is unconfirmed\n' >&2
else
  printf 'contributions: jq unavailable; coverage is unconfirmed\n' >&2
fi
# Opt-in config/ready-after-green: a no-mistakes PR is ready only once the
# child's own status holds the checks-green report naming this exact PR, so a
# PR registered while its checks are pending or failing publishes no ready
# line. The report is read with the same test bin/fm-crew-state.sh uses, so
# text around `PR <url> checks green` does not withhold the line.
# The child's later done line still reaches the parent through
# bin/fm-inactive-reconcile.sh, and registering again after the report
# publishes this line. Only the last done line counts, so a later done that
# does not report green withdraws an earlier one.
fm_pr_check_ready_line_waits_for_green() {
  local note
  [ -e "${FM_CONFIG_OVERRIDE:-$FM_HOME/config}/ready-after-green" ] || return 1
  case "$PROVIDER:$PR_MODE" in
    gerrit:*|*:direct-PR|*:local-only) return 1 ;;
  esac
  note=$(grep -E '^done( \[at=[^]]*\])?: ' "$STATE/$ID.status" 2>/dev/null | tail -1 | sed -E 's/^done( \[at=[^]]*\])?: //' || true)
  fm_dod_note_reports_ci_ready "$note" || return 0
  case " $note " in
    *"$URL"[^[:alnum:]]*) return 1 ;;
  esac
  return 0
}

# In a secondmate home the registration itself is a captain-facing fact:
# publish the child's PR-ready line with the canonical URL just recorded, so it
# reaches the parent whether or not the mate model appends anything
# (bin/fm-parent-channel-lib.sh). A main home has no channel and this is a
# silent no-op there. The poll is armed either way; a channel that cannot be
# written is reported as actionable, and bin/fm-inactive-reconcile.sh still
# delivers the child's own ready line on the next supervision poll.
READY_LINE="done [key=child-pr-$ID]: child $ID PR ready: $URL"
PR_MODE=$(grep '^mode=' "$META" | tail -1 | cut -d= -f2- || true)
PR_YOLO=$(grep '^yolo=' "$META" | tail -1 | cut -d= -f2- || true)
[ -z "$PR_MODE" ] || READY_LINE="$READY_LINE mode=$(fm_parent_channel_clean_note "$PR_MODE")"
[ -z "$PR_YOLO" ] || READY_LINE="$READY_LINE yolo=$(fm_parent_channel_clean_note "$PR_YOLO")"
READY_RC=0
if ! fm_pr_check_ready_line_waits_for_green; then
  fm_parent_channel_report "$FM_HOME" "$STATE" "$READY_LINE" || READY_RC=$?
fi
case "$READY_RC" in
  0|1) ;;
  *) printf 'actionable: PR %s is registered but its ready line did not reach the parent channel (rc=%s)\n' "$URL" "$READY_RC" >&2 ;;
esac

# Hand the ready PR straight to the project's merger home, so its landing never
# waits on the parent noticing the ready line above. The line is the one
# bin/fm-pr-merge.sh prints on its merger refusal, delivered the same way: on
# the parent channel in a secondmate home, and straight to fm-<merger> with
# bin/fm-send.sh in a home with no parent. A secondmate home whose parent route
# is local and whose parent home records the merger as a secondmate skips the
# parent's model: pr_check_handoff_direct below sends the line into the
# merger's durable inbox and leaves a silent working line on the channel, and
# only a failed delivery falls back to the waking keyed line. A home whose parent
# route is remote writes the keyed line and the parent's reply adapter does the
# same delivery when it mirrors the line. state/<id>.merge-handoff records the
# last PR and head handed off, so re-registering the same head is silent and a
# new head is announced once; it is written only after a successful delivery,
# so an interrupted run announces again rather than never. A project this home
# merges, a task held for the captain, a task with a steer sent after its latest
# done line (pr_check_steer_after_done; the scan retries it once a newer done
# line clears it), and the merge-time re-record (fm-pr-merge.sh prints its own
# handoff) hand nothing off.
# pr_check_send_budget prints the FM_SEND_REMOTE_BUDGET for a handoff send. A
# scan registration is killed at its scan bound, so its send gets half the time
# left before FM_DOD_REFRESH_DEADLINE (fm-send may retry a lost transport once)
# and fails when none is left, which keeps the fallback and the record inside
# the bound.
pr_check_send_budget() {
  local deadline=${FM_DOD_REFRESH_DEADLINE:-} left
  if [ "${FM_PR_CHECK_SCAN:-}" != 1 ]; then
    printf '%s\n' "${FM_SEND_REMOTE_BUDGET:-30}"
    return 0
  fi
  case "$deadline" in ''|*[!0-9]*) return 1 ;; esac
  left=$(( (deadline - $(date +%s)) / 2 ))
  [ "$left" -ge 1 ] || return 1
  printf '%s\n' "$left"
}

# Deliver the merge handoff <line> for <merger> straight into the merger's
# durable inbox, through fm_merge_handoff_deliver (bin/fm-parent-channel-lib.sh,
# fm-send.sh run in the parent home where the merger is a recorded secondmate,
# local or remote, as that home's fm-send routes it), and leave only a silent
# working line on the parent channel <dest>. The delivery id is a hash of <sent>
# ("<url> <head>"), so a retry of one PR head is idempotent. Returns non-zero
# without sending when this home cannot do it (a remote parent route: the
# remote home has no route back, so the parent's reply adapter delivers the
# keyed line it mirrors, bin/fm-procevent-remote-reply.sh; a merger the parent
# home has no secondmate record for, such as the main home), and after a failed
# send or ledger write, so the caller falls back to the keyed blocked handoff
# line that wakes the parent and stays open until the PR merges.
pr_check_handoff_direct() {  # <merger> <line> <sent> <channel-path> <owner-home>
  local merger=$1 line=$2 sent=$3 dest=$4 owner=$5 budget message
  budget=$(pr_check_send_budget) || return 1
  fm_secondmate_parent_record_parse "$FM_HOME/.fm-secondmate-parent" || return 1
  [ "$FM_SECONDMATE_PARENT_ROUTE" = local ] || return 1
  message=$(fm_merge_handoff_message "$line" "$owner" "$URL")
  fm_merge_handoff_deliver "$FM_SECONDMATE_PARENT_HOME" "$merger" "$message" "$owner:$sent" "$budget" "$FM_ROOT/bin/fm-send.sh" || return 1
  fm_parent_channel_append "$dest" "$(status_stamp_line "working: merge handoff delivered to home $merger inbox: $URL")" || true
}

pr_check_merge_handoff() {
  local name merger self rc=0 record sent line dest tmp budget withheld
  [ "${KIND:-ship}" = ship ] && [ "${FM_PR_CHECK_MERGE:-}" != 1 ] && [ -n "$PROJECT" ] || return 0
  withheld="$STATE/$ID.merge-handoff-withheld"
  name=$(basename "$PROJECT")
  merger=$("$SCRIPT_DIR/fm-project-mode.sh" --merger "$name" 2>/dev/null) \
    || { printf 'actionable: PR %s is registered but the merger binding for %s cannot be read, so it was not handed to its merger\n' "$URL" "$name" >&2; return 0; }
  [ -n "$merger" ] || { rm -f -- "$withheld"; return 0; }
  self=$(fm_parent_channel_home_id "$FM_HOME") || rc=$?
  case "$rc" in
    0) ;;
    1) self=main ;;
    *) printf 'actionable: PR %s is registered but the identity marker of this home is unusable, so it was not handed to home %s\n' "$URL" "$merger" >&2; return 0 ;;
  esac
  [ "$merger" != "$self" ] || { rm -f -- "$withheld"; return 0; }
  rc=0
  FM_HOME="$FM_HOME" FM_STATE_OVERRIDE="$STATE" \
    "$SCRIPT_DIR/fm-captain-hold.sh" open "$ID" --distinguish-absent >/dev/null 2>&1 || rc=$?
  case "$rc" in
    1|3) ;;
    0) rm -f -- "$withheld"; return 0 ;;
    *) printf 'actionable: PR %s is registered but whether task %s is held for the captain cannot be read, so it was not handed to home %s\n' "$URL" "$ID" "$merger" >&2; return 0 ;;
  esac
  record="$STATE/$ID.merge-handoff"
  sent="$URL $PR_HEAD"
  if [ -f "$record" ] && [ ! -L "$record" ] && [ "$(cat "$record")" = "$sent" ]; then
    rm -f -- "$withheld"
    return 0
  fi
  # A steer after the done line means the worker is not finished: keep the PR
  # registered, send nothing, and leave a marker so the scan retries once a newer
  # done line clears it.
  if pr_check_steer_after_done "$ID"; then
    printf '%s\n' "$sent" > "$withheld" 2>/dev/null || true
    return 0
  fi
  rm -f -- "$withheld"
  line=$(status_stamp_line "$(fm_merge_handoff_line "$merger" "$URL")")
  rc=0
  dest=$(fm_parent_channel_destination "$FM_HOME" "$STATE") || rc=$?
  case "$rc" in
    0)
      if pr_check_handoff_direct "$merger" "$line" "$sent" "$dest" "$self"; then
        rc=0
      else
        fm_parent_channel_append "$dest" "$line" || rc=4
      fi
      ;;
    1)
      rc=0
      budget=$(pr_check_send_budget) || rc=4
      [ "$rc" -ne 0 ] || FM_SEND_REMOTE_BUDGET="$budget" \
        "$FM_ROOT/bin/fm-send.sh" "fm-$merger" "$line" >/dev/null 2>&1 || rc=4
      ;;
  esac
  if [ "$rc" -ne 0 ]; then
    printf 'actionable: PR %s is registered but its handoff to home %s could not be written; report this line by hand: %s\n' "$URL" "$merger" "$line" >&2
    return 0
  fi
  tmp=$(mktemp "$STATE/.fm-merge-handoff.XXXXXX") && printf '%s\n' "$sent" > "$tmp" && mv -f -- "$tmp" "$record" \
    || printf 'actionable: PR %s was handed to home %s but the handoff record could not be written, so the next registration announces it again\n' "$URL" "$merger" >&2
  printf 'handed off: %s to home %s\n' "$URL" "$merger"
}
pr_check_merge_handoff
[ "${FM_PR_CHECK_MERGE:-}" = 1 ] || [ "${FM_PR_CHECK_SCAN:-}" = 1 ] || pr_check_release_nm_run "$ID" "$PR_CHECK_RELEASE_BOUND"
printf 'armed: state/%s.check.sh\n' "$ID"
