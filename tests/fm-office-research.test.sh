#!/usr/bin/env bash
# Behavior test for the follow-through section of bin/fm-office-research.py, run through its command line
# against fixture homes and a fixture git repository.
#
# Covers: a report is adopted when a backlog line (not its own item) or a commit message names its task or a PC id in
# its recommendation, with the boundary rule (no letter, digit, underscore or hyphen either side, so a longer name or
# a suffixed name does not count); a commit on a branch other than the checked-out one counts; a report with no
# commit or backlog mention is listed as not adopted; a report with no recommendation heading is counted apart;
# and the git cost does not grow with the number of reports (one git log call per run).
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SCRIPT="$ROOT/bin/fm-office-research.py"
TMP_ROOT=$(fm_test_tmproot fm-office-research)
export TZ=UTC

report() {  # <home> <task> <recommendation-body>
  mkdir -p "$1/data/$2"
  printf '# Report\n\n## Recommendation\n\n%s\n' "$3" > "$1/data/$2/report.md"
}

build_world() {
  local w=$TMP_ROOT/world
  rm -rf "$w"
  mkdir -p "$w/runs/2026-12-01" "$w/record" "$w/homeA/data" "$w/homeB/data" "$w/bin"
  printf '%s\n' 2026-11-24 > "$w/record/research.seen"
  printf '# Report\n' > "$w/runs/2026-12-01/report.md"
  printf '[]\n' > "$w/runs/2026-12-01/suggestions.json"
  printf '{}\n' > "$w/runs/2026-12-01/result.json"
  : > "$w/knowledge.md"
  report "$w/homeA" by-backlog "Do the thing."
  report "$w/homeA" by-commit "Do the thing."
  report "$w/homeA" by-branch-commit "Do the thing."
  report "$w/homeA" by-pc-id "Ship PC-4242 soon."
  report "$w/homeA" too-long-name "Do the thing."
  report "$w/homeA" suffix-name "Do the thing."
  report "$w/homeB" never-named "Do the thing."
  report "$w/homeB" own-item-only "Do the thing."
  mkdir -p "$w/homeB/data/no-heading"
  printf '# Report\n\nNothing recommended here.\n' > "$w/homeB/data/no-heading/report.md"
  printf -- '- [ ] own-item-only the report'"'"'s own card\n- [ ] by-backlog follow up from the backlog\n- [ ] other-card waits on by-backlog\n' > "$w/homeA/data/backlog.md"
  fm_git_init_commit "$w/repo"
  git -C "$w/repo" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m 'Land by-commit research

Body mentions nothing else.'
  git -C "$w/repo" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m 'Adopt (PC-4242): wire it'
  git -C "$w/repo" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m 'Mention too-long-name-extended and suffix-name_v2 only'
  git -C "$w/repo" checkout -q -b side
  git -C "$w/repo" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m 'Branch work for by-branch-commit'
  git -C "$w/repo" checkout -q main
}

digest_for() {  # prints the follow-through section of the digest
  local w=$TMP_ROOT/world
  rm -f "$w/record/research.week"
  python3 -I "$SCRIPT" --office test --runs "$w/runs" --knowledge "$w/knowledge.md" --record "$w/record" \
    --code-root "$w/repo" --home "$w/homeA" --home "$w/homeB" --now 1796000000 > "$w/out.txt" || fail "script exited non-zero"
  cat "$w/record/research/2026-12-01.md"
}

test_adopted_and_not_adopted() {
  build_world
  local d
  d=$(digest_for)
  assert_contains "$d" 'Adopted (a backlog line or commit names the report or a PC id in its recommendation): 4. No recommendation heading: 1.' "adopted and skipped counts"
  assert_contains "$d" 'Not adopted: 4' "not adopted count"
  assert_contains "$d" '- too-long-name (homeA)' "a longer name in a commit does not adopt"
  assert_contains "$d" '- suffix-name (homeA)' "a suffixed name in a commit does not adopt"
  assert_contains "$d" '- never-named (homeB)' "an unnamed report is not adopted"
  assert_not_contains "$d" '- by-commit (' "a commit naming the task adopts it"
  assert_not_contains "$d" '- by-branch-commit (' "a commit on another branch adopts it"
  assert_not_contains "$d" '- by-pc-id (' "a commit naming a PC id adopts it"
  assert_not_contains "$d" '- by-backlog (' "a backlog line adopts it"
  assert_contains "$d" '- own-item-only (homeB)' "a report's own backlog item does not adopt it"
  pass "follow-through adopts by backlog, commit message, other branch and PC id, with the name boundary"
}

test_one_git_log_per_run() {
  build_world
  local w=$TMP_ROOT/world real calls
  real=$(command -v git)
  printf '#!/usr/bin/env bash\necho x >> "%s/git-calls"\nexec "%s" "$@"\n' "$w" "$real" > "$w/bin/git"
  chmod +x "$w/bin/git"
  : > "$w/git-calls"
  rm -f "$w/record/research.week"
  PATH="$w/bin:$PATH" python3 -I "$SCRIPT" --office test --runs "$w/runs" --knowledge "$w/knowledge.md" --record "$w/record" \
    --code-root "$w/repo" --home "$w/homeA" --home "$w/homeB" --now 1796000000 > /dev/null || fail "script exited non-zero"
  calls=$(wc -l < "$w/git-calls" | tr -d ' ')
  assert_equals 1 "$calls" "git calls per run, with several reports needing the commit search"
  pass "the commit search reads messages with one git call per run"
}

fm_test_run test_adopted_and_not_adopted test_one_git_log_per_run
