#!/usr/bin/env bash
# Behavior tests for "no probe, no card" (bin/fm-probe-lib.sh) through bin/fm-status.sh and
# bin/fm-lee-step.sh: a credential or policy ask for the captain to act is refused without a
# recorded probe; an approval-only ask and every other cause are unaffected.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-probe-guard)
HOME_DIR="$TMP_ROOT/home"
FILE="$HOME_DIR/state/t1.status"
mkdir -p "$HOME_DIR/state" "$HOME_DIR/config"
printf 'slartibartfast\n' >"$HOME_DIR/config/lee-step-host"

st() { FM_HOME="$HOME_DIR" bash "$ROOT/bin/fm-status.sh" t1 "$@"; }
step() { FM_HOME="$HOME_DIR" bash "$ROOT/bin/fm-lee-step.sh" "$@"; }
ASK='click Settings, then turn off On PR open on PC and FLEET'

test_status_refused_without_probe() {
  local cause err
  for cause in credential policy; do
    rm -f "$FILE"
    err=$(st needs-decision --cause "$cause" --key k "$ASK" 2>&1) && fail "an unprobed $cause ask for Lee to click was accepted"
    assert_contains "$err" 'No probe, no card' "the refusal for $cause names the rule"
    [ ! -e "$FILE" ] || fail "a refused $cause ask wrote a status line"
  done
  for ask in 'Lee needs to click four screens in Linear' 'the captain must toggle it' \
    'then click Settings and turn off the hook' 'you must run the migration on staging' \
    'Lee should set the flag on the admin page'; do
    rm -f "$FILE"
    st needs-decision --cause policy --key k "$ask" >/dev/null 2>&1 && fail "an unprobed policy ask was accepted: $ask"
    [ ! -e "$FILE" ] || fail "a refused ask wrote a status line: $ask"
  done
  rm -f "$FILE"
  st blocked --cause policy "run the migration on staging by hand" >/dev/null 2>&1 && fail 'a blocked policy ask to run something by hand was accepted unprobed'
  [ ! -e "$FILE" ] || fail 'a refused blocked ask wrote a status line'
}

# Each line asks Lee to perform the step himself; the guard must refuse it without a probe.
test_right_refusals_stay_refused() {
  local ask err
  for ask in "Lee's call remains: 1) run production step 4 by hand: ssh -t host 'bash /x/step4.sh' - recommend yes" \
    'click Settings, then turn off On PR open on PC and FLEET' \
    'Open the settings page, paste the new key and press Save' \
    '1) Log in to the vendor console and rotate it. Recommend yes' \
    'you can run the backfill yourself on staging' \
    'please toggle the flag off, then sign in again' \
    'Lee has to disable the hook in the Linear settings by hand' \
    '1) turn off On PR open in Linear settings, 2) leave it. Recommend 1' \
    'Recommend yes: set the flag in the Azure portal.' \
    'run bash /x/step4.sh by hand' \
    '1) run scripts/fix.sh yourself on the MacBook' \
    'run /x/a.sh with ssh -t host' \
    'then run the script on v1.2 by hand' \
    'please run the migration by hand' \
    'please set the flag yourself in the Azure portal' \
    'Lee must login to the Azure portal' \
    '1) login to the vendor console and rotate it' \
    'you must signin first' \
    'I need Lee to run the migration on staging' \
    'Can you run the migration on staging?' \
    'Once you change the default I rebase' \
    'Blocked until you run the migration on staging' \
    'please login and rotate' \
    "turn off the hook in Linear's settings" \
    'set the flag at the Azure portal'; do
    rm -f "$FILE"
    err=$(st needs-decision --cause policy --key k "$ask" 2>&1) && fail "a step for Lee was accepted unprobed: $ask"
    assert_contains "$err" 'No probe, no card' "the probe rule refuses: $ask"
    [ ! -e "$FILE" ] || fail "a refused ask wrote a status line: $ask"
  done
}

# Each line asks firstmate for a yes or no and the agent acts, or only names an action word;
# the guard must pass it with no option.
test_wrong_refusals_now_pass() {
  local ask
  for ask in 'I then open the PR, record the review marker and run the admission. Recommend yes' \
    'Reply yes so I open the PR and run review marker' \
    'Adds a suite only (one line: run scripts/test_check.py). Rest of task continues' \
    'Delta review is small, and run ONE last delta review? Recommend yes' \
    '1) Run the PC-2748 runbook step 4 through an operator, staging first? Recommend yes' \
    '1. Set Email__AdminNotificationEmail on the web app so 9 of 13 alert emails (login abuse included) reach someone? Recommend yes' \
    'Gate edits: +2 lines (run and no-skips for scripts/check.test.sh) = tighten-only' \
    'Options A) keep; B) turn off. Recommend A' \
    'Q1: run it on staging anyway as a full rescore? Recommend yes' \
    'The flags were turned on by hand last week. Options A) record; B) turn off.' \
    'Recommend 1) set the flag, 2) change the default, 3) disable the job' \
    'Please decide: enable the feature on staging, then switch it off again? Recommend yes' \
    'After your yes I will run the migration on staging and report' \
    'Login failures rose; recommend we change the lockout and run a rescan' \
    'I need a yes from Lee to run the migration on staging' \
    'I need a go from Lee to enable the flag on staging' \
    'Yes from you to run the backfill on staging? Recommend yes' \
    '1) Set Email__AdminNotificationEmail in the web app settings, staging first? Recommend yes' \
    'Recommend yes: set the flag in the App Service settings on staging' \
    'Recommend yes: change the card order on the member dashboard' \
    'Recommend yes: run scripts/a.sh on staging. The last run was by hand.' \
    'Run the migration on staging? Recommend yes'; do
    rm -f "$FILE"
    st needs-decision --cause policy --key k "$ask" >/dev/null 2>&1 || fail "an agent-run ask was refused: $ask"
  done
}

test_status_accepted_with_probed_and_prints_it() {
  rm -f "$FILE"
  st needs-decision --cause policy --key k --probed 'no-op gitAutomationStateUpdate with the PC Fleet app token: ok' "$ASK" \
    || fail '--probed was refused'
  assert_contains "$(tail -n 1 "$FILE")" '(probed: no-op gitAutomationStateUpdate with the PC Fleet app token: ok)' 'the probe text is on the line'
  assert_equals policy "$(bash -c '. "$1"; status_line_cause "$2"' _ "$ROOT/bin/fm-classify-lib.sh" "$(tail -n 1 "$FILE")")" 'the line still reads back its cause'
}

test_status_accepted_with_probe_unsafe() {
  rm -f "$FILE"
  st blocked --cause credential --probe-unsafe 'the only write is a real charge' 'paste the Stripe key into the vault' \
    || fail '--probe-unsafe was refused'
  assert_contains "$(tail -n 1 "$FILE")" '(no safe probe: the only write is a real charge)' 'the unsafe reason is on the line'
}

test_approval_only_is_unaffected() {
  rm -f "$FILE"
  st needs-decision --cause policy --key k 'approve the cleanup of merged branches; I run it on your yes' || fail 'a pure approval was refused'
  st needs-decision --cause policy --key k2 --approval 'run the migration on staging once you say yes' || fail '--approval was refused'
  st needs-decision --cause decision --key k3 "$ASK" || fail 'cause decision was gated'
  st blocked --cause tool "$ASK" || fail 'cause tool was gated'
  st blocked --cause sudo "$ASK" || fail 'cause sudo was gated on a status line'
  st working "$ASK" || fail 'a working line was gated'
  st needs-decision --cause policy --approval --probed x 'run it by hand' >/dev/null 2>&1 && fail '--approval with a probe was accepted'
  st needs-decision --cause policy --probed a --probe-unsafe b "$ASK" >/dev/null 2>&1 && fail 'both probe options were accepted'
  st working --probed x 'all done' >/dev/null 2>&1 && fail '--probed on a working line was accepted'
}

test_lee_step_needs_probe_for_credential_and_policy() {
  local cause out
  for cause in credential policy; do
    step --cause "$cause" otherhost /x/a.sh >/dev/null 2>&1 && fail "an unprobed $cause step was accepted"
    out=$(step --cause "$cause" --probed 'read ok, no-op write refused 403 with the agent token' otherhost /x/a.sh) || fail "--probed $cause step refused"
    assert_contains "$out" 'Probed: read ok, no-op write refused 403 with the agent token' 'the step prints the probe'
    out=$(step --cause "$cause" --probe-unsafe 'no safe write exists' otherhost /x/a.sh) || fail "--probe-unsafe $cause step refused"
    assert_contains "$out" 'No safe probe: no safe write exists' 'the step prints why no probe'
  done
  for cause in tool physical; do
    step --cause "$cause" otherhost /x/a.sh >/dev/null || fail "$cause step needs no probe"
  done
  step --cause credential --probed '   ' otherhost /x/a.sh >/dev/null 2>&1 && fail 'a blank probe was accepted'
}

test_sudo_behaviour_unchanged() {
  local err
  err=$(step --cause sudo otherhost /x/a.sh 2>&1 >/dev/null) && fail 'sudo with no --no-recipe was accepted'
  assert_contains "$err" 'sudo -n fleet-admin <recipe>' 'the sudo refusal is the old one'
  step --cause sudo --no-recipe 'no recipe installs pam' otherhost /x/a.sh >/dev/null || fail 'sudo with --no-recipe was refused'
  step --cause sudo --no-recipe 'no recipe installs pam' --probed x otherhost /x/a.sh >/dev/null || fail 'sudo with an extra probe was refused'
}

test_status_refused_without_probe
test_right_refusals_stay_refused
test_wrong_refusals_now_pass
test_status_accepted_with_probed_and_prints_it
test_status_accepted_with_probe_unsafe
test_approval_only_is_unaffected
test_lee_step_needs_probe_for_credential_and_policy
test_sudo_behaviour_unchanged
echo "all fm-probe-guard tests passed"
