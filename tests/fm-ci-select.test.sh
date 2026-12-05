#!/usr/bin/env bash
# Behavior tests for bin/fm-ci-select.sh: which CI events run the full suite and
# which run only the --changed selection. Each case works in a scratch clone so
# the diff is exact.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-ci-select)

clone="$TMP_ROOT/clone"
git clone -q --no-hardlinks "$ROOT" "$clone" || fail "could not clone the repository"
git -C "$clone" config user.email t@example.invalid
git -C "$clone" config user.name t
git -C "$clone" config commit.gpgsign false
git -C "$clone" add -A >/dev/null 2>&1
# Carry the working copy of the code under test into the clone.
cp "$ROOT/bin/fm-ci-select.sh" "$clone/bin/fm-ci-select.sh"
cp "$ROOT/bin/fm-test-run.sh" "$clone/bin/fm-test-run.sh"
git -C "$clone" add -A && git -C "$clone" commit -q -m base --allow-empty
git -C "$clone" branch -f basepoint HEAD

select_in_clone() {  # <event> -> prints the select output
  (cd "$clone" && bin/fm-ci-select.sh "$1" basepoint)
}

out=$(select_in_clone push)
case "$out" in full=true*) pass "a push always runs the full suite" ;; *) fail "push: $out" ;; esac

out=$(select_in_clone pull_request)
case "$out" in full=true*"empty diff"*) pass "an empty diff runs the full suite" ;; *) fail "empty: $out" ;; esac

out=$(cd "$clone" && bin/fm-ci-select.sh pull_request no-such-ref)
case "$out" in full=true*) pass "a missing base ref runs the full suite" ;; *) fail "base: $out" ;; esac

printf '# x\n' >>"$clone/.github/workflows/ci.yml"
git -C "$clone" commit -q -am "ci plumbing"
out=$(select_in_clone pull_request)
case "$out" in full=true*"plumbing"*) pass "a workflow change runs the full suite" ;; *) fail "plumbing: $out" ;; esac
git -C "$clone" reset -q --hard basepoint

printf 'note\n' >"$clone/docs/ci-select-probe.md"
git -C "$clone" add -A && git -C "$clone" commit -q -m "docs only"
out=$(select_in_clone pull_request)
case "$out" in full=false*) pass "a docs-only change runs only the changed selection" ;; *) fail "docs: $out" ;; esac
git -C "$clone" reset -q --hard basepoint

# FLEET-378: a pull request carrying the full-ci label runs the full suite. The
# labels come from the event payload at $GITHUB_EVENT_PATH.
printf 'note\n' >"$clone/docs/ci-select-probe.md"
git -C "$clone" add -A && git -C "$clone" commit -q -m "docs only"
labeled_event="$TMP_ROOT/event-labeled.json"
plain_event="$TMP_ROOT/event-plain.json"
printf '{"pull_request":{"labels":[{"name":"bug"},{"name":"full-ci"}]}}\n' >"$labeled_event"
printf '{"pull_request":{"labels":[{"name":"bug"}]}}\n' >"$plain_event"
out=$(cd "$clone" && GITHUB_EVENT_PATH="$labeled_event" bin/fm-ci-select.sh pull_request basepoint)
case "$out" in
  "full=true"$'\n'*"reason=full-ci label") pass "a pull request with the full-ci label runs the full suite" ;;
  *) fail "full-ci label: $out" ;;
esac
out=$(cd "$clone" && GITHUB_EVENT_PATH="$plain_event" bin/fm-ci-select.sh pull_request basepoint)
case "$out" in full=false*) pass "a pull request without the label keeps the changed selection" ;; *) fail "no label: $out" ;; esac
out=$(cd "$clone" && GITHUB_EVENT_PATH="$TMP_ROOT/missing.json" bin/fm-ci-select.sh pull_request basepoint)
case "$out" in full=false*) pass "a missing event file keeps the changed selection" ;; *) fail "missing event: $out" ;; esac
printf 'not json\n' >"$TMP_ROOT/event-bad.json"
out=$(cd "$clone" && GITHUB_EVENT_PATH="$TMP_ROOT/event-bad.json" bin/fm-ci-select.sh pull_request basepoint)
case "$out" in full=false*) pass "an unreadable event file keeps the changed selection" ;; *) fail "bad event: $out" ;; esac
git -C "$clone" reset -q --hard basepoint

# Built at run time: a literal name here would make this test file a reference
# that --changed maps the probe to.
unmapped_probe="fm-zz-unmapped-$$-probe.sh"
printf '#!/usr/bin/env bash\n' >"$clone/bin/$unmapped_probe"
git -C "$clone" add -A && git -C "$clone" commit -q -m "unmapped bin"
out=$(select_in_clone pull_request)
case "$out" in full=true*) pass "an unmapped path runs the full suite" ;; *) fail "unmapped: $out" ;; esac
git -C "$clone" reset -q --hard basepoint

# change_and_select <path>: append a comment line to an existing tracked file,
# commit it, print the pull_request selection and reset the clone.
change_and_select() {
  printf '# ci-select probe\n' >>"$clone/$1"
  git -C "$clone" commit -q -am "probe $1"
  select_in_clone pull_request
  git -C "$clone" reset -q --hard basepoint
}

out=$(change_and_select tests/fm-afk-inject-herdr-e2e.test.sh)
case "$out" in
  full=true*"real-herdr-gated family"*) pass "a real-Herdr test change runs the full suite" ;;
  *) fail "real-herdr-gated: $out" ;;
esac

out=$(change_and_select tests/fm-backend-hc.test.sh)
case "$out" in
  full=true*"hc family"*) pass "an hc test change runs the full suite" ;;
  *) fail "hc: $out" ;;
esac

# An officer program selects its own suite and every suite that runs it
# directly, without the transitive expansion through each bin/*.sh that names
# it, so a narrow PR stays narrow and states its estimate against the cap.
# Built at run time so this file is not itself a direct reference.
officer_prog="bin/fm-officer-""friction.py"
printf '# ci-select probe\n' >>"$clone/$officer_prog"
git -C "$clone" commit -q -am "probe $officer_prog"
officer_list=$(cd "$clone" && bin/fm-test-run.sh --changed --list --base basepoint 2>&1)
officer_out=$(select_in_clone pull_request)
git -C "$clone" reset -q --hard basepoint
for want in fm-officer-friction.test.sh fm-velocity-taps.test.sh fm-captain-hold-lifecycle.test.sh; do
  case "$officer_list" in
    *"$want"*) pass "an officer program change selects $want" ;;
    *) fail "officer program selection lacks $want: $officer_list" ;;
  esac
done
case "$officer_out" in
  full=false*"changed selection: "*" scripts, estimated "*"ms of the 1260000ms cap"*)
    pass "an officer program change stays a narrow run and names the cap" ;;
  *) fail "officer program: $officer_out" ;;
esac

# A selection that reaches many scripts is estimated over the cap, so it runs
# the sharded full suite instead of one runner (FLEET-377: 159 scripts took
# over 30 minutes). bin/fm-wake-lib.sh is named by dozens of suites.
out=$(change_and_select bin/fm-wake-lib.sh)
case "$out" in
  full=true*"estimated at "*"ms, over the 1260000ms cap for one runner"*)
    pass "a selection over the duration cap runs the full suite and names the cap" ;;
  *) fail "over cap: $out" ;;
esac

# The stock macOS Bash job: parse sweep on any shell change, stock-bash suites
# only when bin/fm-test-tap-verify.sh or one of those suites changes, and both
# whenever the full suite runs.
expect_stock() {  # <label> <want full> <want parse> <want suites> <output>
  case "$5" in
    "full=$2"$'\n'"stock_parse=$3"$'\n'"stock_suites=$4"$'\n'*) pass "$1" ;;
    *) fail "$1: $5" ;;
  esac
}

expect_stock "a push runs both stock macOS Bash steps" true true true "$(select_in_clone push)"

printf 'note\n' >"$clone/docs/ci-select-probe.md"
git -C "$clone" add -A && git -C "$clone" commit -q -m "docs only"
expect_stock "a docs-only change skips both stock macOS Bash steps" false false false "$(select_in_clone pull_request)"
git -C "$clone" reset -q --hard basepoint

expect_stock "a shell test change runs only the stock Bash parse sweep" false true false \
  "$(change_and_select tests/fm-brief.test.sh)"

expect_stock "a stock-bash suite change runs the stock Bash suites" false true true \
  "$(change_and_select tests/fm-fork-free-helpers.test.sh)"

expect_stock "a TAP verifier change runs the stock Bash suites" false true true \
  "$(change_and_select bin/fm-test-tap-verify.sh)"

# The stock-bash suites the macOS job actually runs (read from ci.yml as YAML)
# are the oracle: changing any one of them must turn the suites step on.
stock_suites=$(ruby -ryaml -rshellwords - "$ROOT/.github/workflows/ci.yml" <<'RUBY'
steps = YAML.load_file(ARGV[0]).fetch("jobs").fetch("macos-stock-bash").fetch("steps")
steps.each do |s|
  s["run"].to_s.gsub("\\\n", " ").lines.each do |line|
    next if line.strip.start_with?("#")
    words = Shellwords.split(line)
    words.each_with_index do |w, i|
      puts words[i + 1] if w == "bin/fm-test-tap-verify.sh" && words[i + 1]
    end
  end
end
RUBY
) || fail "could not read the stock-bash suites from ci.yml"
[ -n "$stock_suites" ] || fail "ci.yml names no stock-bash suites"
while IFS= read -r suite; do
  out=$(change_and_select "$suite")
  case "$out" in
    *"stock_suites=true"*) pass "a change to stock-bash suite $suite runs the stock Bash suites" ;;
    *) fail "stock suite $suite: $out" ;;
  esac
done <<<"$stock_suites"
