#!/usr/bin/env bash
# fm-commitment.sh - the standing-commitments register: record, list and retire a home's "from now on" promises.
#
# Usage:
#   fm-commitment.sh add --id <slug> --commitment <text> --lee-words <quoted words, where and when>
#                        [--owner <home id>] --enforcement <spec> --verify <spec> [--refusal-test <tests/file.test.sh::function>]
#   fm-commitment.sh retire --id <slug> --reason <text>
#   fm-commitment.sh list [--all] [--json]
#   fm-commitment.sh seed [--file <rules json>]
#   fm-commitment.sh check [--id <id>] [--json]
#
# Why: a promise to behave differently "from now on" that nothing enforces is how a fix gets announced and never turned on.
# Every home keeps its own register at <FM_HOME>/data/standing-commitments.json ({"version":1,"rows":[...]}), and the
# page-check officer (bin/fm-officer-page-check.py) evaluates every unretired row of every home it reads on each run.
# A row: id, commitment, lee_words, owner, enforcement, verify, recorded_at (UTC), retired (null, or {at, reason}).
# --owner defaults to this home's id (the basename of FM_HOME); a row may be recorded here on another home's behalf.
# A status line that makes the commitment carries the mark [commitment=<id>] so the officer sees it was recorded;
# the status writers refuse one without a mark (bin/fm-commitment-refuse-lib.sh).
# Rows are never deleted: retire marks one (the officer then skips it), and its id stays taken.
#
# Specs (typed and read-only: the officer never runs a shell command from a row). Both are validated at add; a malformed
# one is refused with exit 2.
#   --enforcement  the check, hook or guard that makes the old behaviour fail:
#     file:<absolute path>                        the file must exist (refused at add when it does not); a leading ~/ is the user's home
#     file:<absolute path>#contains=<literal>     and contain that literal, proving the check is wired in
#     repo:<relative path>[#contains=<literal>]   the same, in this firstmate checkout (no .. part)
#     memory | none                               accepted, always red: a memory note is not enforcement
#   --verify  the proof that the commitment ran, which must exist after each occurrence:
#     file:<absolute path or glob>[;max-age=<N>h]                  a matching file exists, newer than N hours when given
#     log:<absolute path or glob>;regex=<re>[;max-count=<N>][;max-age=<N>h]
#                                                                  a line matches (Python re, per line, so lookaheads can
#                                                                  exclude lines); with max-age the newest stamped match
#                                                                  (an [at=<epoch>] or leading ISO stamp), else the file's
#                                                                  mtime, must be recent enough. With max-count every
#                                                                  matching file is checked on its own and the row is red
#                                                                  when any one holds more than N matching lines; the evidence
#                                                                  names the file and its count. max-age then keeps only
#                                                                  files modified within N hours.
#     status:<home id>;regex=<re>[;max-age=<N>h]                   a line of that home's state/*.status matches
#     none                                                         accepted, always red
#   A status home id is the home folder's basename. When several homes the officer reads share it, it names the first one
#   passed, which is the officer's own home when that home is one of them.
#   Every path and glob is resolved on the machine that runs the officer, so a row's files and logs must be readable there.
#   The regex is everything between `regex=` and the trailing options, so it may contain `;`. A path holds no `;`.
#   Logs are read from their last 8 MiB, each line cut to 4000 characters.
#
# Lee rules (row kind "lee-rule"). A standing rule of Lee's is a row of the same register, so one register and one officer
# serve both. docs/officers/lee-rules.json is the tracked owner of the rules; `seed` adds each rule as a row and, when a rule
# changed there, updates the row and appends {at, changed} to its history (it never deletes or retires a row, and it refuses
# the whole file when any rule is malformed). A rule carries: id, rule (its number), commitment, lee_words (his words, where
# and when), source (the file or card that holds them), owner (a home id) and owner_note, enforcement (a spec above; none when
# nothing refuses the old behaviour), refusal (the refusal quoted from the code with its file:line), refusal_test
# (tests/<file>.test.sh::<function>, a test that drives the refusal and asserts it refuses), checks, correction (where it
# differs from an earlier claim) and scope_gap (what the refusal does not cover). Optional lee_review (may-retire or
# conflicts-with-written-rule, with a one-line lee_review_note) says that only Lee may settle the rule when it turns red; the
# page-check officer's weekly report asks him for exactly those rules and starts work for the others.
# A guard that builds a rule's refusal or check fills its row by editing that file and running `seed`.
# Every read of a register (list, check, and so the page-check officer) first refreshes the existing rule rows from this checkout's copy
# of that file, in memory, so a merge that edits the file counts at once; a missing or malformed file leaves the rows as recorded,
# and `seed` stays the only writer.
#
# Outcome checks (a rule's `checks`, each {id, kind, max and/or min, label}): a typed, read-only count of something Lee can see,
# never an agent's own status or log line, and each result carries the query, the count and a link so a report can quote it.
#   gh       {repo, q}       GitHub search of issues and PRs through gh-axi (GET /search/issues); `{-7d}` in q is the date 7 days ago
#   linear   {team, filter}  Linear GraphQL IssueFilter on one team (at most 250 items read), with the header from linear-token,
#                            which is never printed; the endpoint is fixed (a test may redirect it under FM_TEST_SEAM=1)
#   git      {args}          a read-only git list of this checkout: rev-list, log, ls-files or for-each-ref (no --output); with
#                            --count the number it prints, otherwise the number of lines
#   backlog  {home, regex}   lines of that home's data/backlog.md matching the regex
#   stack    {repo, team, window_hours, line_merged_files}  open PRs of the repo, and PRs closed or merged inside window_hours (default 48), read with
#                            gh-axi GET /repos/<repo>/pulls and grouped by Linear relation (the <team>-n items a PR's title, branch or
#                            body cites; a shared Linear parent or a blocks link makes two PRs related, read through linear-token). The
#                            count is the groups with two or more open PRs, however old, and no PR (open, or closed inside the window)
#                            based on another group member's head branch. Two PRs for the same item are not related.
#                            Independence notes (always on): an unstacked group is left out when every pair of its open PRs cites
#                            children of one shared Linear parent (any parent), has no blocks link, and both PRs carry a
#                            line 'pc-independence-note: other=<n> head=<sha> other-head=<sha> merge-tree=clean' (PR body or
#                            comment) whose SHAs prefix both current heads; any conflict note at those heads keeps it counted.
#                            line_merged_files (optional, distinct names or repository paths; a name with a slash is a whole path, any
#                            other a base name) leaves out an unstacked group when every pair of its open PRs has no blocks link and
#                            shares at least one changed file and only files on that list (GET /repos/<repo>/pulls/<n>/files, paginated,
#                            renames counted under both names), with no note. Any other shared file keeps the pair
#                            counted unless the independence-note rule above covers it. Source of the list: PropertyCompass2
#                            assemble-pile.py (files it merges line by line), kept in step by hand; see docs/officers/lee-rules.json.
#   file     {path, regex, max_age}  lines of the last 1 MB of one absolute-path file matching the regex; a file that is
#                            missing, unreadable or modified more than max_age seconds ago (60 to 2592000) is unread
# A read that fails, times out or answers something unexpected is unread: amber, never a count of 0.
#
# Colour (`check` prints it; the page-check officer shows it): derived on every run, never stored.
#   green  a passing outcome check, or a tested refusal: refusal_test names an existing function in an existing test file of
#          this checkout and the enforcement point is present. An existing file alone is never green.
#   amber  watched but unproven: an unread check, an enforcement point with no refusal test and no check, an unresolved
#          refusal test, or a tested refusal whose scope_gap says it does not cover the rule.
#   red    unwatched (no enforcement point and no check), a failing outcome check, or an enforcement point that is gone.
# A legacy commitment row (verify reads an agent's own logs) is red when a part fails, amber when both pass, and green only
# with a tested refusal. `check` prints one line per row and one per check; --json prints the same as JSON for a report.
#
# Exit: 0 done, 2 refused (usage, malformed spec, missing enforcement file, duplicate or unknown id), 1 unreadable register.
# The register is rewritten atomically under a lock (data/.standing-commitments.lock); docs/configuration/home-and-state.md
# places it among the home's data files.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec python3 -I "$SCRIPT_DIR/fm-commitment.py" "$@"
