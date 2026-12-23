#!/usr/bin/env bash
# fm-probe-lib.sh - "no probe, no card": an ask that hands the captain a step to
# perform for cause credential or policy must carry
# what the asker tried with an agent credential, or why no safe probe exists.
# Sourced by fm-lee-step.sh, fm-status.sh and fm-captain-hold.sh (FLEET friction,
# 2026-12-21: four screens of Linear clicks were carded without a probe, and a
# no-op write with the fleet app token then succeeded).
#
# Options the three scripts take (parsed by each caller, checked here):
#   --probed "<what was tried with which agent credential, and what came back>"
#   --probe-unsafe "<why no safe probe exists>"
#   --approval   (status and hold only: the captain gives a yes/no word and an agent then runs the action)
#
# fm-lee-step.sh always asks the captain to run a command, so it always needs one
# of the two probe options for cause credential or policy. A status line or hold
# reason is prose, so the guard fires only when its text reads as a step for the
# captain to perform (fm_probe_text_asks_action); a pure approval passes untouched.
# That text test is a heuristic: --approval declares a false positive, and an ask
# that avoids every action word, or uses one an agent can do without saying that the
# captain does it, is not caught here (cl-keeper owns that rule).

# The rule: a verb only a person can do (click, toggle, paste, press, log in, open settings) is a
# step for the captain when it opens a clause or follows "then", "please", "and", "you" or "Lee must". A verb an
# agent can do as well (run, set, change, enable, disable, turn or switch on/off) counts only when the
# text names the captain as the doer ("Lee must run", "you run"), says "by hand", "yourself" or
# "ssh -t" later in the sentence, or places it in a settings screen, console or portal (app settings
# are configuration an agent sets, so they do not count).
# A yes to act ("a yes from Lee to run X", "Recommend yes: run X") passes, but "Recommend yes: set X in
# the Azure portal" is still a step.
fm_probe_text_asks_action() {  # <text> -> 0 when it reads as a step for the captain
  local hands='click|toggle|paste|press|log in|sign in|(login|signin) (to|at|with|on|into)|open (the )?(settings|browser|console|dashboard|portal)'
  local agent='run|turn (it |this |that )?(on|off)|switch (it |this )?(on|off)|set|change|enable|disable'
  local who='(you|(you|lee|captain) (must|needs? to|ha(ve|s) to|should|can|to))'
  local lead="(^|[.;:,(!)]|(^|[^a-z])(then|please|and|${who}))[[:space:]]*"
  local gap='[^a-z.;!?]([^.;!?]|[.;!?][^[:space:]]){0,100}'
  local place="(in|on|at) ([a-z0-9'-]+ ){0,3}(settings|console|portal)([^a-z.-]|[.][[:space:]]|[.]?\$)"
  local lc
  lc=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]' \
    | sed -E 's/(yes|go|go-ahead|word|approval|ok) from (you|lee|(the )?captain) to /yes to /g; s/(^|[^a-z])app (service )?settings/\1app config/g')
  printf '%s' "$lc" | grep -Eq "${lead}(${hands})([^a-z]|\$)" && return 0
  printf '%s' "$lc" | grep -Eq "(^|[^a-z])(${who}[[:space:]]*(${agent})|(then|please|${who})[[:space:]]*(login|signin))([^a-z]|\$)" && return 0
  printf '%s' "$lc" | grep -Eq "${lead}(${agent})${gap}(by hand|yourself|ssh -t|${place})"
}

# fm_probe_gate <cause> <asks-action 0|1> <probed> <probe-unsafe> <approval 0|1>
# Prints the refusal on stderr and returns 1 when the ask needs a probe and has none.
fm_probe_gate() {
  local cause=$1 asks=$2 probed=$3 unsafe=$4 approval=${5:-0}
  case "$cause" in credential | policy) ;; *) return 0 ;; esac
  if [ -n "$probed" ] && [ -n "$unsafe" ]; then
    echo "error: give --probed or --probe-unsafe, not both" >&2
    return 1
  fi
  [ "$asks" = 1 ] || return 0
  if [ "$approval" = 1 ]; then
    [ -z "$probed$unsafe" ] || { echo "error: --approval means no step for the captain, so it takes no probe option" >&2; return 1; }
    return 0
  fi
  [ -n "${probed//[[:space:]]/}" ] || [ -n "${unsafe//[[:space:]]/}" ] && return 0
  echo "error: a $cause ask for the captain to act needs a probe first: try the step yourself with an agent credential (a read, then a no-op write where safe) and rerun with --probed '<what you tried with which credential and what came back>', or --probe-unsafe '<why no safe probe exists>'; if the captain only gives a yes/no word and an agent then runs it, add --approval. No probe, no card." >&2
  return 1
}

# fm_probe_suffix <probed> <probe-unsafe> -> the text appended to a status line or reason
fm_probe_suffix() {
  if [ -n "${1//[[:space:]]/}" ]; then printf ' (probed: %s)' "$1"
  elif [ -n "${2//[[:space:]]/}" ]; then printf ' (no safe probe: %s)' "$2"
  fi
}
