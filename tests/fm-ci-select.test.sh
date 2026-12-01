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

printf '#!/usr/bin/env bash\n' >"$clone/bin/fm-zz-unmapped-probe.sh"
git -C "$clone" add -A && git -C "$clone" commit -q -m "unmapped bin"
out=$(select_in_clone pull_request)
case "$out" in full=true*) pass "an unmapped path runs the full suite" ;; *) fail "unmapped: $out" ;; esac
