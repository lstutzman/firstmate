#!/usr/bin/env bash
# fm-ci-hang-watch.sh - record what a CI job was doing when it was cancelled.
#
# A job that reaches its time limit is cancelled with no verdict, and its log
# ends at the last line the test run printed. This helper leaves two records
# that a later `if: always()` step can still read, because the cancelled step
# and everything it started are gone by then:
#   - which test script was running (the runner's progress journal), and
#   - the process tree, sampled every few seconds by a detached watcher.
#
# Usage:
#   fm-ci-hang-watch.sh start <dir> [interval-secs]
#       Create <dir>, start a detached watcher that rewrites <dir>/proctree.txt
#       every interval-secs (default 20), and print
#       FM_TEST_PROGRESS_FILE=<dir>/progress.tsv on stdout. Append that line to
#       $GITHUB_ENV so bin/fm-test-run.sh writes its progress journal there.
#   fm-ci-hang-watch.sh report <dir>
#       Stop the watcher and print the report: every script the journal shows
#       as begun and not ended, with how long it had been running, then the
#       last process-tree sample and its age. The same text is saved to
#       <dir>/report.txt so an artifact upload keeps it when the job log is
#       lost. Always exits 0.
#
# The journal format is documented in bin/fm-test-run.sh. A script that is
# unreaped in a parallel lane when the job dies is reported as running; that is
# the safe direction for a diagnostic.

set -u

die() {
  printf 'fm-ci-hang-watch: %s\n' "$*" >&2
  exit 2
}

snapshot() {  # <dir>
  local dir=$1 tmp
  tmp="$dir/proctree.tmp.$$"
  {
    printf 'sampled_epoch=%s\n' "$(date +%s)"
    printf 'sampled_at=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    # --forest is procps; fall back to a flat listing where it is missing.
    ps -eo pid,ppid,etimes,stat,args --forest 2>/dev/null \
      || ps -eo pid,ppid,etime,stat,command 2>/dev/null \
      || true
  } >"$tmp" 2>/dev/null && mv -f "$tmp" "$dir/proctree.txt"
}

watch_loop() {  # <dir> <interval>
  local dir=$1 interval=$2
  # The watcher records its own pid: setsid may fork, so $! is not reliable.
  printf '%s\n' "$$" >"$dir/watch.pid"
  while :; do
    snapshot "$dir"
    sleep "$interval"
  done
}

cmd_start() {
  local dir=${1:-} interval=${2:-20}
  [ -n "$dir" ] || die "start needs a directory"
  case "$interval" in
    '' | *[!0-9]* | 0) die "interval must be a positive number of seconds" ;;
  esac
  mkdir -p "$dir" || die "cannot create $dir"
  : >"$dir/progress.tsv"
  snapshot "$dir"
  # Detach fully: new session, no inherited stdout, so neither the Actions step
  # nor a caller's command substitution waits on the watcher's pipes.
  if command -v setsid >/dev/null 2>&1; then
    setsid bash "$0" _watch "$dir" "$interval" >/dev/null 2>&1 </dev/null &
  else
    nohup bash "$0" _watch "$dir" "$interval" >/dev/null 2>&1 </dev/null &
  fi
  printf 'FM_TEST_PROGRESS_FILE=%s\n' "$dir/progress.tsv"
}

print_report() {  # <dir> <now>
  local dir=$1 now=$2
  printf '::group::FM_CI_HANG_REPORT\n'
  if [ -s "$dir/progress.tsv" ]; then
    # begin<TAB>epoch<TAB>script and end<TAB>epoch<TAB>script lines; a script
    # that begins again after an end is a fresh run of it.
    awk -F'\t' -v now="$now" '
      $1 == "begin" { start[$3] = $2; next }
      $1 == "end" { delete start[$3] }
      END {
        n = 0
        for (s in start) {
          printf "FM_CI_RUNNING script=%s elapsed_s=%d\n", s, now - start[s]
          n++
        }
        if (n == 0) print "FM_CI_RUNNING none (every script that began has ended)"
      }
    ' "$dir/progress.tsv"
  else
    printf 'FM_CI_RUNNING unknown (no progress journal: the job ran no test script)\n'
  fi
  if [ -s "$dir/proctree.txt" ]; then
    printf 'Last process tree sample:\n'
    awk -F= -v now="$now" '
      /^sampled_epoch=/ { age = now - $2; next }
      /^sampled_at=/ { at = $2; next }
      { if (!shown) { printf "sampled_at=%s age_s=%d\n", at, age; shown = 1 } print }
    ' "$dir/proctree.txt"
  else
    printf 'No process tree sample was recorded.\n'
  fi
  printf '::endgroup::\n'
}

cmd_report() {
  local dir=${1:-} pid now out
  [ -n "$dir" ] || die "report needs a directory"
  if [ -r "$dir/watch.pid" ]; then
    pid=$(cat "$dir/watch.pid" 2>/dev/null || true)
    case "$pid" in
      '' | *[!0-9]*) ;;
      *) kill "$pid" 2>/dev/null || true ;;
    esac
  fi
  now=$(date +%s)
  out=$(print_report "$dir" "$now")
  printf '%s\n' "$out"
  # A directory that cannot be written still gets the printed report.
  printf '%s\n' "$out" >"$dir/report.txt" 2>/dev/null || true
  return 0
}

case "${1:-}" in
  start) shift; cmd_start "$@" ;;
  report) shift; cmd_report "$@" ;;
  _watch) shift; watch_loop "$@" ;;
  *) die "usage: fm-ci-hang-watch.sh start <dir> [interval-secs] | report <dir>" ;;
esac
