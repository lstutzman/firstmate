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
  for ask in '1) turn off On PR open in Linear settings, 2) leave it. Recommend 1' \
    'Lee needs to click four screens in Linear' 'Recommend 1) set the flag' 'the captain must toggle it'; do
    rm -f "$FILE"
    st needs-decision --cause policy --key k "$ask" >/dev/null 2>&1 && fail "an unprobed policy ask was accepted: $ask"
    [ ! -e "$FILE" ] || fail "a refused ask wrote a status line: $ask"
  done
  rm -f "$FILE"
  st blocked --cause policy "run the migration on staging" >/dev/null 2>&1 && fail 'a blocked policy ask to run something was accepted unprobed'
  [ ! -e "$FILE" ] || fail 'a refused blocked ask wrote a status line'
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
  st needs-decision --cause policy --approval --probed x 'run it' >/dev/null 2>&1 && fail '--approval with a probe was accepted'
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
test_status_accepted_with_probed_and_prints_it
test_status_accepted_with_probe_unsafe
test_approval_only_is_unaffected
test_lee_step_needs_probe_for_credential_and_policy
test_sudo_behaviour_unchanged
echo "all fm-probe-guard tests passed"
