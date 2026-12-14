#!/usr/bin/env bash
# fm-send --base-branch: the explicit option that changes a task's recorded base.
#
# A task spawned on one base and later steered to stack on another branch kept
# its old base_branch= in state/<id>.meta, so every reader (review, release,
# relaunch) went on using the old base. These tests drive the real fm-send
# executable and read the result through the real consumers:
#   1. The option rewrites base_branch= in place and delivers the steer, and
#      bin/fm-review-diff.sh then compares against the new base.
#   2. A record with no base_branch= gains one, placed before pr=.
#   3. A branch origin does not carry is refused: meta unchanged, nothing sent.
#   4. A steer without the option leaves the record unchanged, even when its
#      text names another branch.
#   5. Misuse (--key, --notice, no text, duplicate option) is refused with
#      nothing changed.
#   6. A project with no origin accepts a local branch and refuses a missing one.
#   7. A project on a forge, and a task that is not a ship or scout, are refused
#      with nothing changed.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# shellcheck source=/dev/null
. "$ROOT/bin/fm-backend.sh"

SEND="$ROOT/bin/fm-send.sh"
DIFF="$ROOT/bin/fm-review-diff.sh"
TMP_ROOT=$(fm_test_tmproot fm-send-base-branch)

make_stubs() {  # <dir> -> echoes fakebin dir
  local fb="$1/fakebin"
  mkdir -p "$fb"
  cat > "$fb/tmux" <<'SH'
#!/usr/bin/env bash
case "${1:-}" in
  display-message)
    for a in "$@"; do case "$a" in *cursor_y*) printf '1\n'; exit 0 ;; esac; done
    printf 'fakepane\n'; exit 0 ;;
  capture-pane) printf '╭────╮\n│    │\n╰────╯\n'; exit 0 ;;
  list-windows) printf '%s\n' fm-t1; exit 0 ;;
esac
exit 0
SH
  printf '#!/usr/bin/env bash\nexit 0\n' > "$fb/sleep"
  chmod +x "$fb/tmux" "$fb/sleep"
  printf '%s\n' "$fb"
}

# setup <name>: a home, a bare origin with staging and a parent branch one
# commit ahead of it, a project clone, and a task worktree on fm/t1 (one commit
# on top of the parent). Sets HOME_DIR, PROJ, WT, FB.
setup() {
  local dir="$TMP_ROOT/$1-$RANDOM" g="git -c user.name=t -c user.email=t@t"
  mkdir -p "$dir/home/state"
  HOME_DIR="$dir/home"
  git init -q --bare -b staging "$dir/origin.git"
  git clone -q "$dir/origin.git" "$dir/proj" 2>/dev/null
  PROJ="$dir/proj"
  $g -C "$PROJ" checkout -q -b staging
  echo base > "$PROJ/f"; $g -C "$PROJ" add f; $g -C "$PROJ" commit -q -m base
  git -C "$PROJ" push -q origin staging
  $g -C "$PROJ" checkout -q -b feature/parent
  echo parent > "$PROJ/p"; $g -C "$PROJ" add p; $g -C "$PROJ" commit -q -m parent
  git -C "$PROJ" push -q origin feature/parent
  git -C "$PROJ" worktree add -q -b fm/t1 "$dir/wt" feature/parent
  WT="$dir/wt"
  echo child > "$WT/c"; $g -C "$WT" add c; $g -C "$WT" commit -q -m child
  FB=$(make_stubs "$dir")
}

run_send() {  # <fm-send args...>
  env PATH="$FB:$PATH" FM_ROOT_OVERRIDE="$HOME_DIR" FM_HOME="$HOME_DIR" \
    FM_SEND_LOG="$HOME_DIR/send.log" FM_SEND_SETTLE=0 "$SEND" "$@" 2>"$HOME_DIR/send.err"
}

write_meta() {  # <extra lines...>
  fm_write_meta "$HOME_DIR/state/t1.meta" "window=sess:fm-t1" "kind=ship" \
    "mode=no-mistakes" "project=$PROJ" "worktree=$WT" "branch=fm/t1" "$@"
}

review_files() {
  env FM_ROOT_OVERRIDE="$HOME_DIR" FM_HOME="$HOME_DIR" "$DIFF" t1 --stat 2>&1
}

test_option_rewrites_meta_and_readers_follow() {
  local rc out
  setup rewrite
  write_meta "base_branch=staging" "yolo=on"
  out=$(review_files)
  assert_contains "$out" "p " "precondition: against the stale base the review folds in the parent layer"
  run_send t1 --base-branch feature/parent "stack on feature/parent now"; rc=$?
  expect_code 0 "$rc" "a steer with --base-branch should succeed"
  [ "$(fm_meta_get "$HOME_DIR/state/t1.meta" base_branch)" = feature/parent ] \
    || fail "base_branch= was not updated: $(cat "$HOME_DIR/state/t1.meta")"
  [ "$(grep -c '^base_branch=' "$HOME_DIR/state/t1.meta")" = 1 ] || fail "base_branch= must appear exactly once"
  grep -qxF 'yolo=on' "$HOME_DIR/state/t1.meta" || fail "other meta lines must be preserved"
  grep -qF "stack on feature/parent now" "$(fm_inbox_record "$HOME_DIR/state/t1.inbox" 001)" \
    || fail "the steer text should be delivered"
  out=$(review_files)
  if printf '%s' "$out" | grep -qE '(^| )p( |$)'; then fail "review still folds the parent layer after the base change: $out"; fi
  assert_contains "$out" "c " "the review should still show the task's own change"
  pass "fm-send --base-branch: rewrites the record, delivers the steer, and review-diff reads the new base"
}

test_missing_base_branch_line_is_added_before_pr() {
  local rc
  setup add
  write_meta "pr=https://example.invalid/o/r/pull/9"
  run_send t1 --base-branch=feature/parent "restack"; rc=$?
  expect_code 0 "$rc" "the option should succeed on a record with no base_branch="
  [ "$(fm_meta_get "$HOME_DIR/state/t1.meta" base_branch)" = feature/parent ] || fail "base_branch= not added"
  [ "$(grep -n '^base_branch=' "$HOME_DIR/state/t1.meta" | cut -d: -f1)" -lt "$(grep -n '^pr=' "$HOME_DIR/state/t1.meta" | cut -d: -f1)" ] \
    || fail "base_branch= must come before pr=: $(cat "$HOME_DIR/state/t1.meta")"
  pass "fm-send --base-branch: a record without a base gains one before pr="
}

test_unknown_branch_refused_and_meta_unchanged() {
  local rc before
  setup missing
  write_meta "base_branch=staging"
  before=$(cat "$HOME_DIR/state/t1.meta")
  run_send t1 --base-branch feature/does-not-exist "restack"; rc=$?
  [ "$rc" -ne 0 ] || fail "a branch origin does not carry must be refused"
  [ "$(cat "$HOME_DIR/state/t1.meta")" = "$before" ] || fail "meta changed on a refused base"
  [ ! -e "$HOME_DIR/state/t1.inbox/001.msg" ] && [ ! -e "$HOME_DIR/state/t1.inbox/handled/001.msg" ] \
    || fail "nothing may be sent on a refused base"
  grep -qF "was not found on origin" "$HOME_DIR/send.err" || fail "the refusal should say why: $(cat "$HOME_DIR/send.err")"
  run_send t1 --base-branch -bad "restack"; rc=$?
  [ "$rc" -ne 0 ] || fail "an invalid branch name must be refused"
  [ "$(cat "$HOME_DIR/state/t1.meta")" = "$before" ] || fail "meta changed on an invalid base name"
  pass "fm-send --base-branch: an unknown or invalid branch is refused, meta unchanged, nothing sent"
}

test_steer_without_option_leaves_meta() {
  local rc before
  setup plain
  write_meta "base_branch=staging"
  before=$(cat "$HOME_DIR/state/t1.meta")
  run_send t1 "please stack on --base-branch feature/parent from now on"; rc=$?
  expect_code 0 "$rc" "a plain steer should succeed"
  [ "$(cat "$HOME_DIR/state/t1.meta")" = "$before" ] || fail "free steer text must never change the record"
  pass "fm-send: a steer without --base-branch leaves base_branch= unchanged"
}

test_misuse_refused() {
  local rc before
  setup misuse
  write_meta "base_branch=staging"
  before=$(cat "$HOME_DIR/state/t1.meta")
  run_send t1 --base-branch feature/parent --key Enter; rc=$?
  [ "$rc" -ne 0 ] || fail "--base-branch with --key must be refused"
  run_send t1 --base-branch feature/parent --notice "x"; rc=$?
  [ "$rc" -ne 0 ] || fail "--base-branch with --notice must be refused"
  [ ! -e "$HOME_DIR/state/t1.inbox/001.msg" ] && [ ! -e "$HOME_DIR/state/t1.inbox/handled/001.msg" ] \
    || fail "nothing may be sent on a refused --notice"
  run_send t1 --base-branch feature/parent; rc=$?
  [ "$rc" -ne 0 ] || fail "--base-branch without text must be refused"
  run_send t1 --base-branch feature/parent --base-branch staging "x"; rc=$?
  [ "$rc" -ne 0 ] || fail "a duplicate --base-branch must be refused"
  [ "$(cat "$HOME_DIR/state/t1.meta")" = "$before" ] || fail "meta changed on a refused misuse"
  pass "fm-send --base-branch: --key, --notice, no text and a duplicate option are refused"
}

test_no_origin_uses_local_branches() {
  local rc before
  setup noorigin
  git -C "$PROJ" remote remove origin
  git -C "$PROJ" branch -q feature/local staging
  write_meta "base_branch=staging"
  before=$(cat "$HOME_DIR/state/t1.meta")
  run_send t1 --base-branch feature/nowhere "restack"; rc=$?
  [ "$rc" -ne 0 ] || fail "a branch missing locally must be refused when there is no origin"
  [ "$(cat "$HOME_DIR/state/t1.meta")" = "$before" ] || fail "meta changed on a refused local base"
  run_send t1 --base-branch feature/local "restack on the local branch"; rc=$?
  expect_code 0 "$rc" "a local branch should be accepted when the project has no origin"
  [ "$(fm_meta_get "$HOME_DIR/state/t1.meta" base_branch)" = feature/local ] \
    || fail "base_branch= was not updated to the local branch: $(cat "$HOME_DIR/state/t1.meta")"
  pass "fm-send --base-branch: with no origin, a local branch is accepted and a missing one refused"
}

test_forge_and_kind_refused() {
  local rc before
  setup forge
  mkdir -p "$HOME_DIR/data"
  printf '%s\n' '- proj [no-mistakes forge=gerrit] - fixture (added 2026-01-01)' > "$HOME_DIR/data/projects.md"
  write_meta "base_branch=staging"
  before=$(cat "$HOME_DIR/state/t1.meta")
  run_send t1 --base-branch feature/parent "restack"; rc=$?
  [ "$rc" -ne 0 ] || fail "a base change on a forge project must be refused"
  grep -qF "forge=gerrit" "$HOME_DIR/send.err" || fail "the forge refusal should say why: $(cat "$HOME_DIR/send.err")"
  [ "$(cat "$HOME_DIR/state/t1.meta")" = "$before" ] || fail "meta changed on a forge refusal"
  [ ! -e "$HOME_DIR/state/t1.inbox/001.msg" ] && [ ! -e "$HOME_DIR/state/t1.inbox/handled/001.msg" ] \
    || fail "nothing may be sent on a forge refusal"

  setup kind
  fm_write_meta "$HOME_DIR/state/t1.meta" "window=sess:fm-t1" "kind=secondmate" \
    "mode=no-mistakes" "project=$PROJ" "worktree=$WT" "branch=fm/t1" "base_branch=staging"
  before=$(cat "$HOME_DIR/state/t1.meta")
  run_send t1 --base-branch feature/parent "restack"; rc=$?
  [ "$rc" -ne 0 ] || fail "a base change on a non-ship, non-scout task must be refused"
  grep -qF "kind=secondmate" "$HOME_DIR/send.err" || fail "the kind refusal should say why: $(cat "$HOME_DIR/send.err")"
  [ "$(cat "$HOME_DIR/state/t1.meta")" = "$before" ] || fail "meta changed on a kind refusal"
  pass "fm-send --base-branch: a forge project or a task of another kind is refused, meta unchanged"
}

test_option_rewrites_meta_and_readers_follow
test_missing_base_branch_line_is_added_before_pr
test_unknown_branch_refused_and_meta_unchanged
test_steer_without_option_leaves_meta
test_misuse_refused
test_no_origin_uses_local_branches
test_forge_and_kind_refused
