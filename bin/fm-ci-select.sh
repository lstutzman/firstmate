#!/usr/bin/env bash
# fm-ci-select.sh - decide whether a CI event runs the full suite or only the
# tests selected by bin/fm-test-run.sh --changed.
#
# Usage: fm-ci-select.sh <event-name> <base-ref>
#
# Prints "full=true|false", "stock_parse=true|false", "stock_suites=true|false"
# and "reason=<text>" lines (GITHUB_OUTPUT format). stock_parse and
# stock_suites drive the stock macOS Bash job: the Bash 3.2 parse sweep runs
# when a shell file changed, the stock-bash suites run when
# bin/fm-test-tap-verify.sh, one of those suites, or bin/fm-wake-lib.sh
# changed, and both run whenever full=true.
# A pull request labelled full-ci (read from $GITHUB_EVENT_PATH) also prints
# full=true.
# Only a pull_request event can select the narrow run; main pushes and the
# nightly schedule always print full=true. The default is conservative: any
# failure of the selection (an unmapped path, a missing base ref), a change to
# CI plumbing or a shared test library, or a selection that reaches the
# real-Herdr or hc families (which have their own dedicated lanes) prints
# full=true. So does a selection whose estimated serial duration exceeds
# CHANGED_MAX_EST_MS: the narrow run is one job on one runner under the 30
# minute normal tier, and a narrow PR must never be slower than the sharded
# full run.
set -eu

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 1

event=${1:-}
base=${2:-}

# Cap on the summed duration hints of a narrow selection. It equals the
# portable serial shard packing target (PORTABLE_SERIAL_MAX_WEIGHT_MS in
# bin/fm-test-run.sh, 21 minutes of script time), which keeps a shard's worth
# of work inside the runner's 30-minute job with room for setup. The estimate
# is a serial sum, so concurrent admission only makes the real run faster.
# Keep it equal to that constant (docs/fm-test-portable-shards.md).
CHANGED_MAX_EST_MS=1260000
# Weight of a script with no hint, as in bin/fm-test-run.sh.
UNHINTED_MS=45000

emit() {
  if [ "$1" = true ]; then
    stock_parse=true
    stock_suites=true
  fi
  printf 'full=%s\nstock_parse=%s\nstock_suites=%s\nreason=%s\n' \
    "$1" "$stock_parse" "$stock_suites" "$2"
  exit 0
}

[ "$event" = pull_request ] || emit true "event $event always runs the full suite"
# A pull request carrying the full-ci label runs the full suite. Labels come
# from the event payload; a missing or unreadable file keeps the selection.
if [ -n "${GITHUB_EVENT_PATH:-}" ] && [ -r "$GITHUB_EVENT_PATH" ] \
  && jq -e '[.pull_request.labels[]?.name] | index("full-ci") != null' \
    "$GITHUB_EVENT_PATH" >/dev/null 2>&1; then
  emit true "full-ci label"
fi
[ -n "$base" ] || emit true "no base ref given"
git rev-parse --verify "$base" >/dev/null 2>&1 || emit true "base ref $base not found"

changed=$(git diff --name-only "$base...HEAD") || emit true "could not list changed files"
[ -n "$changed" ] || emit true "empty diff"

stock_parse=false
stock_suites=false
while IFS= read -r path; do
  case "$path" in
    bin/*|*.sh) stock_parse=true ;;
  esac
  case "$path" in
    bin/fm-test-tap-verify.sh|tests/fm-fleet-snapshot-view.test.sh|\
    tests/fm-bearings-snapshot.test.sh|tests/fm-public-followup.test.sh|\
    tests/fm-watch-triage.test.sh|tests/fm-fork-free-helpers.test.sh|\
    tests/fm-backend.test.sh|tests/fm-bash32-empty-array.test.sh|\
    bin/fm-wake-lib.sh)
      stock_suites=true
      ;;
  esac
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

count=$(printf '%s\n' "$selected" | grep -c . || true)
est_ms=$(printf '%s\n' "$selected" | awk -F'\t' -v dflt="$UNHINTED_MS" '
  NR == FNR { if ($1 !~ /^#/ && $2 ~ /^[0-9]+$/) d[$1] = $2; next }
  NF { n = $0; sub(/^.*\//, "", n); n = "tests/" n; total += (n in d) ? d[n] : dflt }
  END { print total + 0 }' tests/fm-test-ci-timings.tsv -) \
  || emit true "could not estimate the selection duration"
[ "$est_ms" -le "$CHANGED_MAX_EST_MS" ] \
  || emit true "changed selection of $count scripts is estimated at ${est_ms}ms, over the ${CHANGED_MAX_EST_MS}ms cap for one runner"

emit false "changed selection: $count scripts, estimated ${est_ms}ms of the ${CHANGED_MAX_EST_MS}ms cap"
