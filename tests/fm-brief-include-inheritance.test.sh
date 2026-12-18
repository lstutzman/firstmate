#!/usr/bin/env bash
# Behavior tests for config/brief-include.md inheritance: the primary's text is
# every secondmate home's base, and the home's own lines below that base are
# kept across every later push, on both the local and the remote route.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# shellcheck source=/dev/null
. "$ROOT/bin/fm-config-inherit-lib.sh"

# shellcheck source=/dev/null
. "$ROOT/bin/fm-brief-include-lib.sh"

BASE_PATH=${FM_TEST_BASE_PATH:-/usr/bin:/bin:/usr/sbin:/sbin}
TMP_ROOT=$(fm_test_tmproot fm-brief-include)

new_home_pair() {
  local base="$TMP_ROOT/$1"
  mkdir -p "$base/primary/config" "$base/second/config"
  printf '%s\n' "$base/primary|$base/second"
}

push_local() {  # <primary> <second> <report>
  FM_INHERITABLE_CONFIG=brief-include.md FM_CONFIG_INHERIT_REPORT="$3" \
    propagate_inheritable_config "$1/config" "$2/config" "$1"
}

report_status() {  # <report>
  awk -F '\t' '$1 == "brief-include.md" { s = $2 } END { print s }' "$1"
}

expect_bytes() {  # <file> <expected-bytes> <message>
  [ "$(cat "$1"; printf x)" = "$2"x ] || fail "$3"$'\n'"got:"$'\n'"$(cat "$1")"
}

test_local_push_keeps_child_lines() {
  local rec primary second report before
  rec=$(new_home_pair local)
  primary=${rec%%|*}
  second=${rec#*|}
  report="$TMP_ROOT/local.report"

  printf '%s\n' "base rule one" > "$primary/config/brief-include.md"
  printf '%s\n' "child rule A" > "$second/config/brief-include.md"
  : > "$report"
  push_local "$primary" "$second" "$report" || fail "first local push failed"
  [ "$(report_status "$report")" = pushed ] || fail "first local push did not report pushed"
  expect_bytes "$second/config/brief-include.md" $'base rule one\nchild rule A\n' \
    "first push did not put the base above the child's existing lines"

  printf '%s\n' "child rule B" >> "$second/config/brief-include.md"
  before="$TMP_ROOT/local.before"
  cp "$second/config/brief-include.md" "$before"
  : > "$report"
  push_local "$primary" "$second" "$report" || fail "unchanged-base local push failed"
  [ "$(report_status "$report")" = unchanged ] || fail "an unchanged base re-push did not report unchanged"
  cmp -s "$before" "$second/config/brief-include.md" \
    || fail "an unchanged base re-push changed the child's file"

  printf '%s\n' "base rule one, revised" "base rule two" > "$primary/config/brief-include.md"
  : > "$report"
  push_local "$primary" "$second" "$report" || fail "changed-base local push failed"
  [ "$(report_status "$report")" = pushed ] || fail "a changed base did not report pushed"
  expect_bytes "$second/config/brief-include.md" \
    $'base rule one, revised\nbase rule two\nchild rule A\nchild rule B\n' \
    "a changed base did not replace the old base while keeping the child's lines"

  rm -f "$primary/config/brief-include.md"
  : > "$report"
  push_local "$primary" "$second" "$report" || fail "absent-base local push failed"
  expect_bytes "$second/config/brief-include.md" $'child rule A\nchild rule B\n' \
    "a removed primary file did not leave exactly the child's own lines"
  pass "local push puts the primary's text above the child's lines and keeps them on every re-push"
}

test_local_first_push_does_not_duplicate_a_verbatim_copy() {
  local rec primary second report
  rec=$(new_home_pair verbatim)
  primary=${rec%%|*}
  second=${rec#*|}
  report="$TMP_ROOT/verbatim.report"
  printf '%s\n' "base rule one" > "$primary/config/brief-include.md"
  printf '%s\n' "base rule one" "child rule A" > "$second/config/brief-include.md"
  : > "$report"
  push_local "$primary" "$second" "$report" || fail "verbatim first push failed"
  expect_bytes "$second/config/brief-include.md" $'base rule one\nchild rule A\n' \
    "a child that already began with the base got the base twice"
  pass "a first push into a home that already copied the base verbatim adds no duplicate"
}

test_base_without_trailing_newline_is_stable() {
  local rec primary second report before
  rec=$(new_home_pair no-newline)
  primary=${rec%%|*}
  second=${rec#*|}
  report="$TMP_ROOT/no-newline.report"
  printf '%s' "base rule one" > "$primary/config/brief-include.md"
  printf '%s\n' "child rule A" > "$second/config/brief-include.md"
  : > "$report"
  push_local "$primary" "$second" "$report" || fail "no-newline first push failed"
  expect_bytes "$second/config/brief-include.md" $'base rule one\nchild rule A\n' \
    "a base without a trailing newline was joined onto the child's first line"
  before="$TMP_ROOT/no-newline.before"
  cp "$second/config/brief-include.md" "$before"
  push_local "$primary" "$second" "$report" || fail "no-newline re-push failed"
  cmp -s "$before" "$second/config/brief-include.md" \
    || fail "a base without a trailing newline drifted on re-push"
  pass "a base without a trailing newline composes and re-pushes byte-stably"
}

remote_push() {  # <home> <payload-or-empty> <generation>
  local home=$1 payload=$2 generation=$3 empty bytes hash
  if [ -n "$payload" ]; then
    bytes=$(LC_ALL=C wc -c < "$payload" | tr -d ' ')
    hash=$(fm_inherit_sha256 "$payload") || fail "cannot hash remote payload"
    PATH="$BASE_PATH" FM_HOME="$home" "$ROOT/bin/fm-remote-inherit.sh" \
      put config/brief-include.md "$bytes" "$hash" "$generation" < "$payload" 2>&1
  else
    empty="$TMP_ROOT/remote-empty"
    : > "$empty"
    hash=$(fm_inherit_sha256 "$empty") || fail "cannot hash empty payload"
    PATH="$BASE_PATH" FM_HOME="$home" "$ROOT/bin/fm-remote-inherit.sh" \
      absent config/brief-include.md 0 "$hash" "$generation" < /dev/null 2>&1
  fi
}

test_remote_push_keeps_child_lines() {
  local home source out before
  home="$TMP_ROOT/remote/home"
  source="$TMP_ROOT/remote/source.md"
  mkdir -p "$home/config"
  printf '%s\n' "base rule one" > "$source"
  printf '%s\n' "child rule A" > "$home/config/brief-include.md"
  out=$(remote_push "$home" "$source" 1) || fail "remote first push failed: $out"
  assert_contains "$out" "pushed: config/brief-include.md" "remote first push did not publish"
  expect_bytes "$home/config/brief-include.md" $'base rule one\nchild rule A\n' \
    "remote first push did not put the base above the child's lines"

  printf '%s\n' "child rule B" >> "$home/config/brief-include.md"
  before="$TMP_ROOT/remote/before"
  cp "$home/config/brief-include.md" "$before"
  out=$(remote_push "$home" "$source" 2) || fail "remote unchanged-base push failed: $out"
  assert_contains "$out" "unchanged: config/brief-include.md" "remote unchanged base did not report unchanged"
  cmp -s "$before" "$home/config/brief-include.md" || fail "remote unchanged base changed the child's file"

  printf '%s\n' "base rule two" > "$source"
  out=$(remote_push "$home" "$source" 3) || fail "remote changed-base push failed: $out"
  expect_bytes "$home/config/brief-include.md" $'base rule two\nchild rule A\nchild rule B\n' \
    "remote changed base did not replace the old base while keeping the child's lines"

  out=$(remote_push "$home" "" 4) || fail "remote absent push failed: $out"
  expect_bytes "$home/config/brief-include.md" $'child rule A\nchild rule B\n' \
    "remote absent base did not leave exactly the child's own lines"
  out=$(remote_push "$home" "" 4) || fail "a same-generation absent re-send conflicted with its own commitment: $out"
  expect_bytes "$home/config/brief-include.md" $'child rule A\nchild rule B\n' \
    "a same-generation absent re-send changed the child's own lines"
  pass "remote push puts the primary's text above the child's lines and keeps them on every re-push"
}

# A push that dies before the composed file is published must leave the
# generation record on the base the file still carries; otherwise the next
# push no longer recognises the old base and keeps it as the home's own lines.
test_remote_failed_publish_keeps_the_old_base_recognised() {
  local home source out
  home="$TMP_ROOT/remote-failed/home"
  source="$TMP_ROOT/remote-failed/source.md"
  mkdir -p "$home/config"
  printf '%s\n' "base rule one" > "$source"
  printf '%s\n' "child rule A" > "$home/config/brief-include.md"
  out=$(remote_push "$home" "$source" 1) || fail "remote first push failed: $out"

  printf '%s\n' "base rule two" > "$source"
  chmod 000 "$home/config/brief-include.md"
  if out=$(remote_push "$home" "$source" 2); then
    chmod 600 "$home/config/brief-include.md"
    fail "a push that could not read the destination still succeeded: $out"
  fi
  chmod 600 "$home/config/brief-include.md"

  out=$(remote_push "$home" "$source" 3) || fail "remote push after a failed publish failed: $out"
  expect_bytes "$home/config/brief-include.md" $'base rule two\nchild rule A\n' \
    "a failed publish left the old base copied into the child's own lines"
  pass "a remote push that fails before publishing keeps the old base recognised on the next push"
}

# fm_brief_include_compose is called with the real function: <base> <dest>
# <prior-bytes> <prior-sha256> <out>; the prior pair is what the generation
# record proves, "0 -" when it proves nothing.
compose_into() {  # <base> <dest> <prior-bytes> <prior-sha> <out>
  fm_brief_include_compose "$@" || fail "compose failed"
}

test_compose_is_idempotent_across_repeats_and_base_changes() {
  local d="$TMP_ROOT/idem" base2 sha n
  mkdir -p "$d"
  printf '%s\n' "base one" "base two" > "$d/base"
  printf '%s\n' "own A" "own B" > "$d/dest"
  n=$(LC_ALL=C wc -c < "$d/base" | tr -d ' ')
  compose_into "$d/base" "$d/dest" 0 - "$d/out1"
  cp "$d/out1" "$d/dest"
  sha=$(fm_inherit_sha256 "$d/base")
  compose_into "$d/base" "$d/dest" "$n" "$sha" "$d/out2"
  cp "$d/out2" "$d/dest"
  compose_into "$d/base" "$d/dest" "$n" "$sha" "$d/out3"
  expect_bytes "$d/out3" $'base one\nbase two\nown A\nown B\n' "a third compose with the same base changed the file"
  base2="$d/base2"
  printf '%s\n' "base one revised" "base two" "base three" > "$base2"
  cp "$d/out3" "$d/dest"
  compose_into "$base2" "$d/dest" "$n" "$sha" "$d/out4"
  expect_bytes "$d/out4" $'base one revised\nbase two\nbase three\nown A\nown B\n' \
    "a changed base kept a copy of the old base"
  pass "compose is idempotent across repeats and a changed base"
}

test_compose_heals_a_file_with_the_base_repeated() {
  local d="$TMP_ROOT/heal" n sha
  mkdir -p "$d"
  printf '%s\n' "base one" "base two" > "$d/base"
  { cat "$d/base" "$d/base" "$d/base"; printf '%s\n' "own A" "" "own B"; } > "$d/dest"
  n=$(LC_ALL=C wc -c < "$d/base" | tr -d ' ')
  sha=$(fm_inherit_sha256 "$d/base")
  compose_into "$d/base" "$d/dest" "$n" "$sha" "$d/out"
  expect_bytes "$d/out" $'base one\nbase two\nown A\n\nown B\n' \
    "a file with the base three times was not healed to one base plus its own lines"
  cp "$d/out" "$d/dest"
  compose_into "$d/base" "$d/dest" "$n" "$sha" "$d/out2"
  cmp -s "$d/out" "$d/out2" || fail "a healed file changed on the next compose"
  pass "compose heals a file that repeats the base, keeping the own lines once and in order"
}

test_compose_heals_a_repeated_prior_base() {
  local d="$TMP_ROOT/heal-prior" n sha
  mkdir -p "$d"
  printf '%s\n' "rule one" "rule two old" > "$d/old"
  printf '%s\n' "rule one" "rule two" > "$d/base"
  { cat "$d/old" "$d/old"; printf '%s\n' "own A"; } > "$d/dest"
  n=$(LC_ALL=C wc -c < "$d/old" | tr -d ' ')
  sha=$(fm_inherit_sha256 "$d/old")
  compose_into "$d/base" "$d/dest" "$n" "$sha" "$d/out"
  expect_bytes "$d/out" $'rule one\nrule two\nown A\n' "a repeated prior base was kept as own lines"
  pass "compose drops a repeated copy of the prior base when its bytes are proven"
}

test_compose_heals_a_repeated_base_without_trailing_newline() {
  local d="$TMP_ROOT/heal-no-newline" sha
  mkdir -p "$d"
  printf '%s' "a" > "$d/base"
  printf '%s\n' "a" "a" "own" > "$d/dest"
  sha=$(fm_inherit_sha256 "$d/base")
  compose_into "$d/base" "$d/dest" 1 "$sha" "$d/out"
  expect_bytes "$d/out" $'a\nown\n' "a repeated base without a trailing newline left a stray blank line"
  pass "compose heals a repeated base that has no trailing newline"
}

test_compose_keeps_an_unproven_older_base_as_own_lines() {
  local d="$TMP_ROOT/keep-old"
  mkdir -p "$d"
  printf '%s\n' "rule one" "rule two" > "$d/base"
  { printf '%s\n' "rule one" "rule two old"; printf '%s\n' "own A"; } > "$d/dest"
  compose_into "$d/base" "$d/dest" 0 - "$d/out"
  expect_bytes "$d/out" $'rule one\nrule two\nrule one\nrule two old\nown A\n' \
    "an unproven older base was guessed at instead of kept as own lines"
  pass "compose keeps an older base it cannot prove as own lines"
}

test_compose_keeps_own_lines_that_repeat_a_line() {
  local d="$TMP_ROOT/keep-repeat"
  mkdir -p "$d"
  printf '%s\n' "rule one" "---" "" > "$d/base"
  { printf '%s\n' "rule one" "---" ""; printf $'own A\n```\ncode\n```\nown A\n```\nmore\n```\n---\n\n\nown B'; } > "$d/dest"
  compose_into "$d/base" "$d/dest" 0 - "$d/out"
  expect_bytes "$d/out" $'rule one\n---\n\nown A\n```\ncode\n```\nown A\n```\nmore\n```\n---\n\n\nown B' \
    "own lines that repeat a line, a base line, a fence or a blank line were altered"
  pass "compose keeps own lines that repeat a line, fences, rules and blanks, and a missing final newline"
}

# FLEET-866: a home that edited one line inside its old base copy leaves that
# copy unproven (its prefix hash fails), so it survived whole after the next base
# change. Each unchanged line of it that is 40 bytes or longer and sits in the
# same block context as its base line goes; the edited line, short lines, fenced
# lines and <!-- --> markers stay.
test_compose_drops_unchanged_lines_of_an_edited_older_base_copy() {
  local d="$TMP_ROOT/edited-old" n sha i
  mkdir -p "$d"
  : > "$d/old"
  for i in 1 2 3 4; do printf 'Rule %s: keep every worker visible and report only through the status script.\n' "$i" >> "$d/old"; done
  printf '%s\n' '---' '```' 'A fenced example line that is long enough to count as one.' '```' \
    '<!-- project: some-long-project-name, another-long-project-name -->' \
    'A project line that is long enough to count as a base line.' '<!-- /project -->' >> "$d/old"
  { cat "$d/old"; printf '%s\n' 'Rule 5: a base line added by the newer base for every home to follow.'; } > "$d/base"
  n=$(LC_ALL=C wc -c < "$d/old" | tr -d ' ')
  sha=$(fm_inherit_sha256 "$d/old")
  # The home's file: the old base with Rule 2 edited, then its own lines.
  { sed 's/^Rule 2: keep/Rule 2: always keep/' "$d/old"; printf '%s\n' 'own A' '```' 'own B'; } > "$d/dest"
  compose_into "$d/base" "$d/dest" "$n" "$sha" "$d/out"
  { cat "$d/base"
    printf '%s\n' 'Rule 2: always keep every worker visible and report only through the status script.' \
      '---' '```' 'A fenced example line that is long enough to count as one.' '```' \
      '<!-- project: some-long-project-name, another-long-project-name -->' '<!-- /project -->' \
      'own A' '```' 'own B'
  } > "$d/want"
  cmp -s "$d/out" "$d/want" \
    || fail "an edited older base copy kept unchanged long lines or lost a kept one"$'\n'"got:"$'\n'"$(cat "$d/out")"
  cp "$d/out" "$d/dest"
  compose_into "$d/base" "$d/dest" 0 - "$d/out2"
  cmp -s "$d/out" "$d/out2" || fail "a line-dropped file changed on the next compose"
  pass "compose drops unchanged long lines of an edited older base copy and keeps edits, short lines, fences and markers"
}

# FLEET-866: a repeated base line goes only in the same block context and at 40
# bytes or more. A copy under another project or kind block, an untagged copy of
# a tagged base line, a fenced copy and a 39-byte copy all stay.
test_compose_line_drop_keeps_copies_in_another_context_or_under_40_bytes() {
  local d="$TMP_ROOT/line-context" l39 l40 lp lu
  mkdir -p "$d"
  l39='A base line that is exactly 39 bytes...'
  l40='A base line that is exactly 40 bytes....'
  lp='A project-tagged base line that is long enough to count.'
  lu='An untagged base line that is long enough to count here.'
  [ "${#l39}" = 39 ] && [ "${#l40}" = 40 ] || fail "threshold fixture lengths are wrong"
  printf '%s\n' "$l39" "$l40" "$lu" '<!-- project: alpha -->' "$lp" '<!-- /project -->' \
    '<!-- kind: ship -->' "$lu" '<!-- /kind -->' > "$d/base"
  printf '%s\n' 'own start' "$l39" "$l40" "$lp" '<!-- project: beta -->' "$lp" "$lu" '<!-- /project -->' \
    '<!-- kind: scout -->' "$lu" '<!-- /kind -->' '```' "$lu" '```' \
    '<!-- project: alpha -->' "$lp" '<!-- /project -->' '<!-- kind: ship -->' "$lu" '<!-- /kind -->' "$lu" > "$d/dest"
  compose_into "$d/base" "$d/dest" 0 - "$d/out"
  { cat "$d/base"
    printf '%s\n' 'own start' "$l39" "$lp" '<!-- project: beta -->' "$lp" "$lu" '<!-- /project -->' \
      '<!-- kind: scout -->' "$lu" '<!-- /kind -->' '```' "$lu" '```' \
      '<!-- project: alpha -->' '<!-- /project -->' '<!-- kind: ship -->' '<!-- /kind -->'
  } > "$d/want"
  cmp -s "$d/out" "$d/want" \
    || fail "the line drop ignored block context or the 40-byte threshold"$'\n'"got:"$'\n'"$(cat "$d/out")"
  pass "compose drops a repeated base line only in the same context and at 40 bytes or more"
}

# FLEET-866: the drop can leave a project block empty (its marker pair stays).
# fm_brief_include_body must still render it.
test_brief_include_body_tolerates_an_empty_project_block() {
  local d="$TMP_ROOT/empty-block" want repo
  mkdir -p "$d"
  printf '%s\n' 'A line before the block that is long enough to count.' \
    '<!-- project: widget -->' '<!-- /project -->' 'A line after the block that is long enough to count.' > "$d/inc"
  want=$'A line before the block that is long enough to count.\nA line after the block that is long enough to count.'
  for repo in widget other; do
    [ "$(fm_brief_include_body "$d/inc" "$repo" ship)" = "$want" ] \
      || fail "an empty project block broke the include body for $repo"
  done
  pass "an empty project block renders cleanly"
}

# State A of FLEET-854: the local route writes the file, then the generation
# record. A second push that overlaps that gap reads a record that does not
# match the file, so a base that changed again is kept as the home's own lines.
# P1 is held between its file write and its record commit; P2 pushes a newer
# base meanwhile, which also changes the primary file P1 is still recording.
# The lock the remote route takes makes P2 wait for P1's record, and a snapshot
# of the base keeps that record on the base P1 wrote.
test_overlapping_local_pushes_do_not_duplicate_the_base() {
  local rec primary second d="$TMP_ROOT/overlap"
  rec=$(new_home_pair overlap)
  primary=${rec%%|*}
  second=${rec#*|}
  mkdir -p "$d"
  printf '%s\n' "base v1" > "$primary/config/brief-include.md"
  printf '%s\n' "own A" > "$second/config/brief-include.md"
  : > "$d/r0"
  push_local "$primary" "$second" "$d/r0" || fail "initial overlap push failed"
  printf '%s\n' "base v2" > "$primary/config/brief-include.md"
  # Each push is its own process, as every real caller is, so the lock sees two owners.
  cat > "$d/push.sh" <<'PUSH'
set -u
root=$1 primary=$2 second=$3 mode=$4 dir=$5
. "$root/bin/fm-config-inherit-lib.sh"
if [ "$mode" = hold ]; then
  orig=$(declare -f fm_inherit_receipt_commit)
  eval "orig_${orig}"
  fm_inherit_receipt_commit() {
    : > "$dir/p1.paused"
    until [ -e "$dir/p1.release" ]; do sleep 0.05; done
    orig_fm_inherit_receipt_commit "$@"
  }
fi
FM_INHERITABLE_CONFIG=brief-include.md FM_CONFIG_INHERIT_REPORT="$dir/$mode.report" \
  propagate_inheritable_config "$primary/config" "$second/config" "$primary"
: > "$dir/$mode.done"
PUSH
  bash "$d/push.sh" "$ROOT" "$primary" "$second" hold "$d" &
  # shellcheck disable=SC2016 # positional params expand in the child shell.
  timeout 30 bash -c 'until [ -e "$1" ]; do sleep 0.05; done' _ "$d/p1.paused" || fail "the first push never reached its record commit"
  printf '%s\n' "base v3" > "$primary/config/brief-include.md"
  bash "$d/push.sh" "$ROOT" "$primary" "$second" free "$d" &
  # Unlocked, the second push finishes while the first is held. Locked, it waits.
  for _ in $(seq 1 30); do
    [ -e "$d/free.done" ] && break
    sleep 0.1
  done
  : > "$d/p1.release"
  # shellcheck disable=SC2016 # positional params expand in the child shell.
  timeout 30 bash -c 'until [ -e "$1" ] && [ -e "$2" ]; do sleep 0.05; done' _ "$d/hold.done" "$d/free.done" \
    || fail "an overlapping push never finished"
  expect_bytes "$second/config/brief-include.md" $'base v3\nown A\n' \
    "overlapping local pushes kept an older base copy as the home's own lines"
  pass "overlapping local pushes leave one base copy and the home's own lines"
}

test_local_push_keeps_child_lines
test_local_first_push_does_not_duplicate_a_verbatim_copy
test_base_without_trailing_newline_is_stable
test_remote_push_keeps_child_lines
test_remote_failed_publish_keeps_the_old_base_recognised
test_compose_is_idempotent_across_repeats_and_base_changes
test_compose_heals_a_file_with_the_base_repeated
test_compose_heals_a_repeated_prior_base
test_compose_heals_a_repeated_base_without_trailing_newline
test_compose_keeps_an_unproven_older_base_as_own_lines
test_compose_keeps_own_lines_that_repeat_a_line
test_compose_drops_unchanged_lines_of_an_edited_older_base_copy
test_compose_line_drop_keeps_copies_in_another_context_or_under_40_bytes
test_brief_include_body_tolerates_an_empty_project_block
test_overlapping_local_pushes_do_not_duplicate_the_base

echo "# all fm-brief-include-inheritance tests passed"
