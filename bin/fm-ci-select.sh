#!/usr/bin/env bash
# fm-ci-select.sh - decide whether a CI event runs the full suite or only the
# tests selected by bin/fm-test-run.sh --changed.
#
# Usage: fm-ci-select.sh <event-name> <base-ref>
#
# Prints "full=true|false" and "reason=<text>" lines (GITHUB_OUTPUT format).
# Only a pull_request event can select the narrow run; main pushes and the
# nightly schedule always print full=true. The default is conservative: any
# failure of the selection (an unmapped path, a missing base ref), a change to
# CI plumbing or a shared test library, or a selection that reaches the
# real-Herdr or hc families (which have their own dedicated lanes) prints
# full=true.
set -eu

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 1

event=${1:-}
base=${2:-}

emit() {
  printf 'full=%s\nreason=%s\n' "$1" "$2"
  exit 0
}

[ "$event" = pull_request ] || emit true "event $event always runs the full suite"
[ -n "$base" ] || emit true "no base ref given"
git rev-parse --verify "$base" >/dev/null 2>&1 || emit true "base ref $base not found"

changed=$(git diff --name-only "$base...HEAD") || emit true "could not list changed files"
[ -n "$changed" ] || emit true "empty diff"

while IFS= read -r path; do
  case "$path" in
    .github/*|bin/fm-test-run.sh|bin/fm-test-isolation-proof.sh|bin/fm-ci-select.sh|\
    tests/lib.sh|tests/fixtures.sh|tests/*-helpers.sh|tests/*-fixture.sh|\
    tests/fm-test-ci-timings.tsv|.no-mistakes.yaml)
      emit true "shared CI or test plumbing changed: $path"
      ;;
  esac
done <<<"$changed"

selected=$(bin/fm-test-run.sh --changed --list --base "$base" 2>/dev/null) \
  || emit true "changed-test selection refused (unmapped path)"

for family in real-herdr-gated hc; do
  members=$(bin/fm-test-run.sh --list --family "$family") || emit true "could not list family $family"
  while IFS= read -r script; do
    [ -n "$script" ] || continue
    if printf '%s\n' "$members" | grep -Fxq "$script"; then
      emit true "selection reaches the $family family: $script"
    fi
  done <<<"$selected"
done

emit false "changed selection: $(printf '%s\n' "$selected" | grep -c . || true) scripts"
