#!/usr/bin/env bash
# Merge a task's PR or MR after recording pr= and any available pr_head= through
# bin/fm-pr-check.sh, so teardown can verify landed work after squash merges.
# The full canonical URL is parsed by bin/fm-pr-lib.sh. A GitHub pull request is
# addressed through gh by the derived owner and repository on the derived host,
# exported as GH_HOST for the whole run, which is github.com or a GitHub
# Enterprise host this home names in config/github-hosts; a GitLab merge
# request is addressed through glab by the project URL rebuilt from the parsed
# host and path, so any instance works and no host is hardcoded; a Forgejo
# pull request is addressed through tea by the derived owner and repository
# plus a "tea login" resolved fresh from the parsed host on every run. A Gerrit
# change is refused outright: that adapter is read-only, and the refusal at the
# parse below owns why.
#
# Usage:
#   fm-pr-merge.sh <task-id> <pr-url> [--attended-override] [--update-branch]
#     [--expected-head <full-sha>]
#     [--allow-red <check>] [--allow-missing <check>] [--allow-no-pipeline]
#     [--allow-flatten <reason>] [-- <forge merge flags>]
#   fm-pr-merge.sh -h | --help
#
# Merge method on GitHub defaults to --squash when the caller passes none of
# --squash, --merge, --rebase, or --method after the optional -- separator.
# A project whose registry entry carries merge=commit (bin/fm-project-mode.sh
# owns the token) takes merge commits only: the default becomes a merge commit
# on GitHub and Forgejo, and a squash or rebase, in any spelling the caller
# passes (including --stack's --squash or --rebase), is refused before any forge
# call, naming the project and the token. A malformed binding refuses too.
# A GitHub pull request whose commits include any merge commit is refused under
# the default method, because a squash flattens the merge and loses its
# ancestry, and its parents cannot tell an upstream sync from the base merged in
# to update the branch: re-run with "-- --merge" to keep the history, or with
# "-- --squash" when the merge only brought the base in. An explicit squash or
# rebase is still refused when a merge commit brings in history the base branch
# lacks (an extra parent the base does not contain). An attended
# --allow-flatten <reason>, given once, permits the flattening and records the
# reason as merge_flatten_override= in the task's meta once the forge accepts
# the merge; it is refused while the away-posture record exists, for an office,
# and for --stack. A --stack merge applies the same check to every member
# before anything merges, and refuses the whole stack, naming the member.
# A single GitHub pull request whose base is a branch gone from origin, or one
# whose tip is still the head of a merged or closed pull request (with none
# open), is refused with the gh pr edit --base fix, because the merge would land
# on a dead branch; the default branch and the promotion head are never refused.
# The one exception is the merge commit this script's own --update-branch
# created for the task: when the update lands, it appends
# merge_update_branch=<new head> <base tip> to the task's meta, the base tip
# read just before the update was requested, and a merge commit whose sha is
# that new head and whose only extra parent is that base tip does not count.
# Any other merge commit, including one pushed on top of the update, still does.
# When the forge's commit list cannot be read (GitHub lists at most 250 commits
# of a pull request, so a longer one counts as unreadable), the default method
# is refused and an explicit method is asked for; an explicitly named method
# proceeds after one warning.
# With the opt-in config/pr-squash-summary presence flag, a GitHub squash merge
# whose caller passed no subject or body takes the PR title and the body's
# "## What Changed" section as its commit text; github_add_squash_summary owns it.
# On Forgejo the merge style defaults to the repository's own
# default_merge_style, read live, and a merge is refused when it cannot be read.
# A GitHub merge is refused unless every pre-merge condition holds, each read
# live at merge time rather than taken from recorded metadata: the pull request
# is open, not a draft, mergeable, free of conflicts, every unwaived check
# is green at the exact current head commit, where github_checks_not_green in bin/fm-pr-lib.sh
# owns what makes a check green and judges each one by its current run, and
# every unwaived check the forge requires for the base branch has reported at
# that head. When mergeable is the only failing condition and reads UNKNOWN,
# meaning GitHub has not finished recomputing it, the caller re-reads and
# re-checks every condition after a short bounded wait instead of refusing;
# once that bound is spent it reports mergeability still pending rather than
# unmergeable, with the same nonzero exit as any other refusal.
# A required check that never reported is absent from the checks
# list rather than red, so github_read_required_contexts (bin/fm-pr-lib.sh) reads the
# required set from classic branch protection and active rulesets. Check-run
# requirements retain their producer app binding: a same-named check run from another app cannot
# satisfy them, and a duplicate name-only entry cannot weaken that binding.
# Unbound requirements match by name. A bound requirement reported as a check
# run also needs a matching producer in the check-runs read at the verified
# head, while one reported as a commit status matches by name, because the
# status carries no app id to compare. Status-creator app binding is not verified
# here, so an attended --attended-override -- --admin merge can bypass that
# protection without a missing-check waiver when a same-named status reported.
# An unreadable producer read still refuses.
# The base branch's .github/required-checks.list, when it exists, adds its listed
# contexts to that required set by name, for a repository whose forge sets no
# required checks; github_read_listed_contexts (bin/fm-pr-lib.sh) owns the file format. A repository
# without the file keeps the forge-only behavior, and an unreadable file refuses.
# Successfully read requirements remain checked even if another
# source fails, so known missing checks and all read errors are reported together.
# github_branch_rules_unavailable_on_plan owns the narrow plan-unavailable
# exception; every other unreadable required source refuses.
# Every failing condition is reported, not just the first.
# The verified head is then passed to gh as
# --match-head-commit, so a push that lands between that read and the merge
# fails the merge instead of landing commits nothing verified.
# An optional --expected-head <full-sha> pins the commit the caller already
# reviewed. It must be one full lowercase hex commit of 40 or 64 characters,
# given once as its own argument. The initial live head must equal it or the
# request is refused before any forge write. The forge head match receives that same
# supplied value on GitHub, GitLab, and Forgejo. A later preflight in this run
# does not replace it with a newly read head. Omitting the flag keeps the
# previous behavior: the live head read at verification is the matched value.
# Reading that state needs gh and jq, and either one absent stops the merge before any
# state is recorded. An attended --allow-red <check-name> may be passed once,
# with the name as a separate argument; it waives only checks with that exact
# name, still requires every other check green, and still binds the head. Its
# twin, an attended --allow-missing <check-name>, follows the same rules for one
# required check that has not reported: it waives only that exact name, still
# requires every other required check to have reported and every check to be
# green unless separately waived by --allow-red. It matches the required
# context name even for an app-bound requirement, and never waives an unreadable
# required source or producer read. Both are
# refused while the away-posture record exists, and neither
# applies on GitLab, where a merge already requires the head pipeline to have
# succeeded, or on Forgejo, where a merge already requires the head's combined
# commit status to have succeeded. After gh returns success, GitHub's live
# state is read back and
# accepted only when the pull request is merged or in the merge queue. gh's
# GraphQL API supplies that queue-aware read; when that read fails, gh-axi's
# own view still proves a landed merge, and every outcome it cannot prove
# refuses, reporting the failed gh read and naming both failed reads when the
# gh-axi view could not prove the outcome either.
# A source-branch update is only a substep of an already-authorized merge
# request: fm-pr-merge resolves the merge authority, passes the captain-hold
# check and full live preflight, then re-resolves authority under the merge
# locks before it updates. This helper has no standalone branch-update path;
# any refused pre-update guard stops before the update.
# Updating a green BEHIND GitHub PR requires explicit --update-branch consent on the
# authorized merge request; without it, refusal leaves the source branch alone.
# Consent includes retaining the update if checks on the new head later fail.
# With that opt-in, any merge method may update the branch.
# A supplied --expected-head remains pinned through the update: the source
# branch may advance under explicit consent, but merging that new head needs
# a new authorized request naming it as the expected head.
# The REST update is bound to the verified old head with expected_head_sha;
# a concurrent push refuses the update without changing that replacement head,
# and this request never retries against the newly observed head.
# An accepted update uses GitHub's merge-commit default, recorded as
# merge_update_branch= so a later run's merge-commit check does not count it
# (see the merge-method paragraph above). Under the merge and
# away locks, a shared polling budget (15 seconds by default) covers waiting for
# the new head to appear, recording it, and waiting for its checks and a transient
# UNKNOWN mergeable state to settle. Every poll repeats the full preflight,
# even before the updated head appears. A draft, closed PR, conflict, unreadable
# required-check source or producer, or any other non-transient refusal stops
# the wait immediately, even while checks are pending or missing. Any unwaived
# failed check also refuses immediately. These refusals release both locks and
# report the actual reason without advice to retry once checks pass. Only an
# unseen updated head, unsettled checks, or UNKNOWN mergeability are awaited.
# If that budget expires, the helper stops without merging and says to run
# the merge again once checks pass.
# If the pull request remains open and the base branch has an effective
# merge_queue rule, an attended refusal names the queue's configured merge
# method and exact --attended-override -- --auto --<method> retry flags. While
# the away-posture record exists, asynchronous merge requests are refused and
# queue retry flags are not offered because they would outlive away authority.
# An attended caller that already passed the configured method with --auto is
# told instead that the accepted request has not entered the queue and its queue
# state has to be re-checked.
# No method is selected for the caller in any case. A rules response that names
# no queue rule, one that could not be read, rules that disagree, and a method
# this script does not recognise are four distinct outcomes and are reported
# apart, because each one leaves the operator somewhere different.
# A caller-requested --auto that leaves the pull request neither merged nor
# queued is refused the same way and says auto-merge was armed with nothing
# landed or queued yet, or, when the merge command itself failed, that auto-merge
# was only requested; both are read from the caller's own arguments rather than
# from the forge's prose.
# Every refusal that follows a merge command which returned success quotes that
# command's own output, marked as the forge's text and kept apart from this
# script's verdict, including the refusal for an outcome that cannot be read;
# a merge command that failed keeps its original error surfaced raw and first.
# GitLab adds no method flag at all: its merge method is the project's own
# setting, which the merge API applies, and imposing squash there would override
# that convention rather than mirror the GitHub default.
#
# A GitLab merge is refused unless every pre-merge condition holds, each read
# live at merge time rather than taken from recorded metadata: the merge request
# is open, detailed_merge_status is mergeable, has_conflicts is false,
# blocking_discussions_resolved is true, and the head pipeline succeeded at the
# exact current head commit. Every failing condition is reported, not just the
# first. An attended --allow-no-pipeline, for a repository that deliberately
# runs no merge request pipeline, waives only the pipeline condition and only
# when GitLab reports head_pipeline as present and null: a failed, running,
# canceled, or stale pipeline still refuses, every other condition still
# holds, and a project that requires a pipeline to succeed still refuses
# through detailed_merge_status. It is refused while the away-posture record
# exists and on any forge other than GitLab. The verified head is then passed
# to glab as --sha, so a push that lands between that read and the merge fails
# the merge instead of landing commits nothing verified. A recorded pr_head that disagrees with the live head is
# reported rather than trusted, because a rebase moves the head and leaves the
# recorded value stale. Reading that state needs glab and jq, and either one
# absent stops the merge before any state is recorded.
#
# A Forgejo merge is refused unless every pre-merge condition holds, each read
# live at merge time: the pull request is open, not a draft, mergeable is
# true, and the combined commit status at the exact current head, read across
# every status page, is success (an unconfigured status, reported as "none",
# refuses rather than being treated as nothing to check, the same reading
# GitLab's null head_pipeline gets above). Every
# failing condition is reported, not just the first. tea exposes no head-
# binding flag on its own merge subcommand, so the verified head is instead
# passed as head_commit_id to a direct call against Forgejo/Gitea's REST API
# (through "tea api"), which rejects a mismatched value with "head out of
# date" - verified against a real instance, along with every claim below about
# tea's and the API's exact behavior. Also unlike gh and glab, that API call
# reports an HTTP-level failure with exit status 0, so the merge is never
# judged by its own exit status: only a follow-up read confirming merged=true
# counts as landed. tea addresses a repository by owner/repository slug only;
# the host comes from a named "tea login" rather than the URL the way gh and
# glab take one, so the login registered for the parsed host is re-resolved
# fresh at merge time (bin/fm-pr-check.sh already required one at arm time,
# but a login can be renamed or removed afterwards). Reading and merging both
# need tea and jq, and either one absent stops the merge before any state is
# recorded. Forgejo has no merge-queue or scheduled-merge concept, so unlike
# GitHub and GitLab there is no away-mode async/queued case to detect: every
# accepted Forgejo merge here is immediate, and any caller-passed extra
# argument beyond a merge method is refused rather than silently dropped,
# because there is no established translation from a gh/glab-style flag into
# a Forgejo API field yet.
#
# A project registered with merger=<home> is refused from every other home
# before any other forge command, naming the merger and the handoff line to
# use; a project that also registers ready-evidence=<n> first runs that
# evidence and, on a fail, prints its reason instead of the handoff line. The
# merger-home block below owns how this home knows its own id.
#
# A project registered with admission=<config> is merged only when the captain
# has answered for every class its own classifier flags in the pull request's
# changed files (bin/fm-admission-lib.sh owns the config and the classifier
# contract). The changed-file list is read from GitHub between two reads of
# the verified head, and refuses when the head moved or the list is
# incomplete; a stack checks each member. A flagged class is admitted only by
# a captain answer recorded through bin/fm-captain-hold.sh answer on task
# <task-id>-admit-<pr-number>-<class>, held with the title
# "Admit <pr-url>: <class>", and the refusal prints the exact hold and answer
# commands. A closed call cannot be held again, so a re-raise takes the name
# with -2 to -9 appended; the same title binds it to this PR and class. The answer is bound to that PR and to the classes it was given
# for, never to a head: a later push that flags no new class keeps it, while a
# different PR or a newly flagged class needs the captain's word again. The answer is the captain's words, not a yes bit: as with a
# released captain hold, firstmate runs the merge only on a yes. A missing or
# malformed config, a classifier that fails, and a non-GitHub forge all refuse,
# and neither yolo, --attended-override, nor the away posture skips the check.
# A flagged class the config routes (route.<class>=handoff:<home>) is never
# admitted here, not even by a captain answer: the refusal prints the merger
# handoff line instead of the hold commands, telling home <home> to merge only
# after a fresh non-author reviewer records on the PR that it loosens no check.
# A route naming this home itself refuses with no handoff. In an office the
# route is read from the same config its authority record's admission-sha256
# pins, so an edited route refuses like any other edit.
# In an office home the same refusal then prints the two commands the main home runs for the PR: bin/fm-pr-adopt.sh adopt-<pr-number> <pr-url> --mode no-mistakes --yolo on, then bin/fm-pr-merge.sh adopt-<pr-number> <pr-url>.
# A project with no admission token merges exactly as before.
#
# In an office home (bin/fm-office-authority-lib.sh owns detection and the
# authority record), a merge is also refused, after the merger-home check and
# before any forge command, when the home's office signals disagree or its
# published authority record is missing or unproven; for a stack, for
# --attended-override, --allow-red, or --allow-missing; for a project not in the
# record's merge=; for a task whose record names a different office= or lacks
# office=; for a project with no admission= binding; and when that admission
# config or its rules no longer match the record's admission-sha256.
# An office task without yolo=on also needs a recorded captain answer on
# <task-id>-merge-<pr-number> (or a -2 to -9 re-raise), held
# with the title "Merge <pr-url> at <head-sha>", where <head-sha> is the full
# head this run verifies just before the forge merge. A word for another PR or another head
# refuses. The refusal prints the hold and answer commands for the first
# absent call or open call with the matching title. The office runs the merge
# only on a yes. A home that is not an office never runs the office checks.
#
# Before either forge merge, the task's existing per-task control lock
# serializes the captain-hold check through the forge command. A still-held or
# unreadable row refuses before that command, so a captain approval must be
# recorded as an `answer --release` before this entrypoint is invoked. While
# an away record exists (a quiet-mode record is a present captain, so its
# merges stay attended: bin/fm-afk-contract.sh mode) any green merge may
# proceed under away authority:
# the record's presence is the whole mechanical fact, and which merge the
# captain's away words meant is the supervision session's reading
# (bin/fm-branch-prompt.sh "Postures"). An unreadable record refuses rather
# than being skipped, neither posture releases a captain hold, and away
# authority lapses when the record is archived.
# The authority read and synchronous forge command share the away record's
# cross-subsystem lock, which bin/fm-afk-contract.sh owns, closing the common
# live-owner TOCTOU; failure to take it refuses before the forge call. Async and
# queued paths are refused while away. Two confused-agent-grade limitations are
# accepted rather than hidden: queue or base changes after GitHub's preflight can
# still enqueue, and killing this shell can orphan a forge child after stale-lock
# recovery. docs/architecture.md owns those away-merge limits, while
# docs/captain-hold-lifecycle.md owns the separate merge-to-cleanup residual.
# A failed forge command releases the lock after it returns. A successful one
# retains the lock until the accepted merge authority is persisted against the
# still-matching task metadata.
#
# Extra args must not include --repo or -R in any form, including a bundled
# short-option cluster such as -yR, because the repository comes only from the
# URL, nor --sha or --match-head-commit. The head match is the live read, or
# the supplied --expected-head when the caller passed one. An existing task-meta
# pr= must equal the requested canonical URL,
# unless that bound PR has already merged - proven by its recorded merge
# notification - in which case the task's next PR is accepted so several PRs
# from one task can each merge in turn; while the bound PR is still unmerged a
# different URL is refused. Auto-merge (--auto), a protection bypass
# (--admin), and branch
# deletion (--delete-branch, -d and short-flag clusters, and GitLab's
# --remove-source-branch) are refused by default; --attended-override, parsed
# before the optional -- separator, re-enables those forge flags for an
# explicit captain instruction and never skips the live green check, the
# away-record read, or a captain hold.
#
# Stack mode merges a GitHub stacked pull request set (GitHub's stacked pull
# requests, built with the gh stack extension) through this same guarded path.
# The caller names the gated head commit, the top pull request with its task,
# and every other pull request in the stack with its own task; each constituent
# pull request belongs to exactly one task. It is GitHub-only and attended-only:
# merging a stack needs GitHub's asynchronous merge API, so stack mode is refused
# while the away-posture record exists, like any other asynchronous merge path.
# --attended-override, --allow-red, and --allow-missing are refused in stack
# mode, and the only extra argument accepted is one of --squash, --merge, or
# --rebase (squash by default, a merge commit for a merge=commit project). Every constituent task's control lock is held,
# and its captain hold must be released, exactly as for a single merge. The
# merge is refused unless every condition holds, each read live:
#   - the top pull request's live head is the gated head commit;
#   - every constituent task already recorded exactly this pull request as its
#     pr= and a pr_head= (through bin/fm-pr-check.sh), read before this run
#     re-records them, and each pull request's live head still equals that
#     recorded head, so nothing changed since it was recorded;
#   - GitHub reports exactly one open stack containing the top pull request,
#     its members are exactly the named pull requests, every one is open, not a
#     draft, and unmerged, and they chain linearly from the stack's base branch
#     (the trunk) to the named top, so the top is the stack's top;
#   - every member passes the single-merge mergeability and check verification,
#     with required checks read from the trunk for every member, because GitHub
#     applies the trunk's merge requirements to the whole stack;
#   - the trunk's head is an ancestor of the gated head, so the merged trunk
#     tree can equal the gated tree.
# The stack is then merged with one asynchronous merge request on the top pull
# request (PUT pulls/<top>/merge-async with sha=<gated head> and
# merge_action=direct_merge), which binds the gated head and never enqueues; the
# request is polled on a bounded cadence. gh stack merge is not used because it
# cannot bind a head commit. Success is never taken from that request's status:
# every member must read back as merged, each member individually proven merged
# gets its merge outcome recorded as a single merge would, and any unproven
# member refuses the run while its merge poll stays armed. After every member is
# proven merged, the top pull request's merge commit tree must equal the gated
# commit's tree; a mismatch or an unreadable tree is reported as actionable and
# exits nonzero, while the landed merge stays recorded. GitHub's asynchronous
# merge request binds only the top's head, so a push to a lower member between
# its verification and the merge is not refused by the forge; that tree check is
# what detects any such unverified content reaching the trunk.
#
# Usage: fm-pr-merge.sh <task-id> <pr-url> [--attended-override] [--update-branch] [--expected-head <full-sha>] [--allow-red <check-name>] [--allow-missing <check-name>] [--allow-no-pipeline] [--allow-flatten <reason>] [-- <extra forge merge args>]
#        fm-pr-merge.sh --stack <gated-head-sha> <top-task-id> <top-pr-url> --member <task-id> <pr-url> [--member <task-id> <pr-url>]... [-- --squash|--merge|--rebase]
#
# On GitLab, this script confirms the MR is actually merged before reporting it;
# an auto-merge-queued or unconfirmed request leaves the poll armed and records
# no landed outcome. bin/fm-merge-outcome-lib.sh owns a confirmed merge's
# destination, normal-case deduplication, and at-least-once recovery.
# A landed merge whose outcome cannot be written is reported loudly rather than
# misreported as a failed merge.
set -eu

usage() {
  sed -n '2,${/^#/!q;p;}' "$0" | sed 's/^# \{0,1\}//'
}

case "${1:-}" in
  -h | --help)
    usage
    exit 0
    ;;
esac

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"

# shellcheck source=bin/fm-pr-lib.sh
. "$SCRIPT_DIR/fm-pr-lib.sh"
# shellcheck source=bin/fm-backlog-transition-lib.sh
. "$SCRIPT_DIR/fm-backlog-transition-lib.sh"
# shellcheck source=bin/fm-merge-outcome-lib.sh
. "$SCRIPT_DIR/fm-merge-outcome-lib.sh"
# shellcheck source=bin/fm-merge-authority-lib.sh
. "$SCRIPT_DIR/fm-merge-authority-lib.sh"
# shellcheck source=bin/fm-afk-contract.sh
. "$SCRIPT_DIR/fm-afk-contract.sh"
# shellcheck source=bin/fm-admission-lib.sh
. "$SCRIPT_DIR/fm-admission-lib.sh"

# Stack-mode state is assigned here rather than inherited from the environment,
# so nothing outside this run can switch a single merge into stack behavior.
STACK_MODE=false
STACK_GATED_HEAD=
STACK_MERGE_METHOD=squash
STACK_METHOD_EXPLICIT=false
# The merge method the project's registry binding (merge=commit) forces, empty
# when the project registers none. Set once, before any forge call.
FM_PR_BOUND_METHOD=
STACK_IDS=()
STACK_URLS=()
STACK_LOCKS=()
FM_PR_STACK_TRUNK=
FM_PR_STACK_API_VERSION=2026-03-10
if [ "${1:-}" = --stack ]; then
  if [ "$#" -lt 4 ]; then
    echo "error: invalid stack merge request" >&2
    exit 2
  fi
  STACK_MODE=true
  STACK_GATED_HEAD=$2
  shift 2
  if ! fm_pr_head_valid "$STACK_GATED_HEAD"; then
    echo "error: --stack requires the gated head commit as a full commit id" >&2
    exit 2
  fi
fi

if [ "$#" -lt 2 ]; then
  echo "error: invalid PR merge request" >&2
  exit 2
fi
ID=$1
RAW_URL=$2
if ! fm_pr_task_id_valid "$ID" || ! fm_pr_url_parse "$RAW_URL"; then
  echo "error: invalid PR merge request" >&2
  exit 2
fi
URL=$FM_PR_URL
PROVIDER=$FM_PR_PROVIDER
PR_HOST=$FM_PR_HOST
PR_PATH=$FM_PR_PATH
PR_OWNER=$FM_PR_OWNER
PR_REPO=$FM_PR_REPO
PR_NUMBER=$FM_PR_NUMBER
# gh and gh-axi address github.com unless told otherwise, so a GitHub Enterprise
# host is exported once here and every forge call this run makes addresses the
# host the parsed identity names, including the gh merge command that carries
# only owner and repository. A gitlab, gerrit, or forgejo run keeps its own
# per-call host handling.
if [ "$PROVIDER" = github ]; then
  fm_pr_github_host_export "$PR_HOST"
fi
# glab resolves the instance from the project URL passed to -R, so the host is
# rebuilt from the parsed identity rather than read from any ambient default.
PROJECT_URL="https://$FM_PR_HOST/$FM_PR_PATH"
# Firstmate never submits a Gerrit change, even though gerrit-axi can, so the
# refusal is stated rather than left as a silently absent provider branch.
# Submitting a Gerrit change means first recording a Code-Review+2, which is a
# positive attributed claim that a named human approved the change, read by
# colleagues and by any audit of the repository. Firstmate must not manufacture
# one. The server permitting self-approval is what makes this a policy boundary
# rather than a capability limit, so it is enforced here rather than assumed.
if [ "$PROVIDER" = gerrit ]; then
  echo "error: firstmate does not submit a Gerrit change: submitting requires an attributed human approval it must not manufacture, so a human submits the change on the server" >&2
  exit 2
fi
shift 2
ATTENDED_OVERRIDE=false
UPDATE_BRANCH=false
ALLOW_NO_PIPELINE=false
ALLOW_FLATTEN=
ALLOW_RED=()
ALLOW_MISSING=()
EXPECTED_HEAD=
while [ "$#" -gt 0 ]; do
  case "$1" in
    --attended-override)
      ATTENDED_OVERRIDE=true
      shift
      ;;
    --update-branch)
      UPDATE_BRANCH=true
      shift
      ;;
    --update-branch=*)
      echo "error: --update-branch takes no value" >&2
      exit 2
      ;;
    --attended-override=*)
      echo "error: --attended-override takes no value" >&2
      exit 2
      ;;
    --allow-red)
      [ -n "${2:-}" ] || { echo "error: --allow-red requires a check name" >&2; exit 2; }
      [ "${#ALLOW_RED[@]}" -eq 0 ] || { echo "error: --allow-red may be specified only once" >&2; exit 2; }
      ALLOW_RED+=("$2")
      shift 2
      ;;
    --allow-red=*)
      echo "error: --allow-red requires a separate check name argument" >&2
      exit 2
      ;;
    --allow-missing)
      [ -n "${2:-}" ] || { echo "error: --allow-missing requires a check name" >&2; exit 2; }
      [ "${#ALLOW_MISSING[@]}" -eq 0 ] || { echo "error: --allow-missing may be specified only once" >&2; exit 2; }
      ALLOW_MISSING+=("$2")
      shift 2
      ;;
    --allow-missing=*)
      echo "error: --allow-missing requires a separate check name argument" >&2
      exit 2
      ;;
    --member)
      [ "$STACK_MODE" = true ] || { echo "error: --member applies only to a --stack merge" >&2; exit 2; }
      [ -n "${2:-}" ] && [ -n "${3:-}" ] || { echo "error: --member requires a task id and a PR URL" >&2; exit 2; }
      STACK_IDS+=("$2")
      STACK_URLS+=("$3")
      shift 3
      ;;
    --allow-flatten)
      [ -z "$ALLOW_FLATTEN" ] || { echo "error: --allow-flatten may be specified only once" >&2; exit 2; }
      case "${2:-}" in
        ''|--*) echo "error: --allow-flatten requires a reason as a separate argument" >&2; exit 2 ;;
      esac
      case "$2" in
        *[![:print:]]*) echo "error: --allow-flatten reason must be one printable line" >&2; exit 2 ;;
      esac
      ALLOW_FLATTEN=$2
      shift 2
      ;;
    --allow-flatten=*)
      echo "error: --allow-flatten requires a separate reason argument" >&2
      exit 2
      ;;
    --allow-no-pipeline)
      ALLOW_NO_PIPELINE=true
      shift
      ;;
    --allow-no-pipeline=*)
      echo "error: --allow-no-pipeline takes no value" >&2
      exit 2
      ;;
    --expected-head)
      if [ -n "$EXPECTED_HEAD" ]; then
        echo "error: --expected-head may be specified only once" >&2
        exit 2
      fi
      case "${2:-}" in
        ''|--*)
          echo "error: --expected-head requires a full commit sha" >&2
          exit 2
          ;;
      esac
      EXPECTED_HEAD=$2
      shift 2
      ;;
    --expected-head=*)
      echo "error: --expected-head requires a separate full commit sha argument" >&2
      exit 2
      ;;
    --) shift; break ;;
    *) break ;;
  esac
done
if [ "$UPDATE_BRANCH" = true ] && [ "$PROVIDER" != github ]; then
  echo "error: --update-branch applies only to GitHub" >&2
  exit 2
fi
if [ -n "$ALLOW_FLATTEN" ] && [ "$PROVIDER" != github ]; then
  echo "error: --allow-flatten applies only to GitHub" >&2
  exit 2
fi
if [ -n "$EXPECTED_HEAD" ] && ! fm_pr_head_valid "$EXPECTED_HEAD"; then
  echo "error: --expected-head requires a full lowercase commit sha" >&2
  exit 2
fi
# --allow-red names one check run to waive, which only GitHub's per-check
# reading can match. GitLab and Forgejo each collapse their checks into a
# single head verdict - a head pipeline status and a combined commit status -
# so there is no per-check name to waive there; GitLab's only waiver is the
# whole-pipeline absence --allow-no-pipeline covers. Refuse the combination
# rather than accept a flag that would be silently dropped into a refusal the
# caller cannot explain.
if [ "${#ALLOW_RED[@]}" -gt 0 ]; then
  case "$PROVIDER" in
    gitlab)
      echo "error: --allow-red does not apply to GitLab, where a merge already requires the head pipeline to have succeeded; --allow-no-pipeline waives only a merge request with no head pipeline at all" >&2
      exit 2
      ;;
    forgejo)
      echo "error: --allow-red does not apply to Forgejo, where a merge already requires the head's combined commit status to have succeeded" >&2
      exit 2
      ;;
  esac
fi
# --allow-no-pipeline waives only GitLab's own reading of a merge request that
# has no head pipeline at all. GitHub's per-check waivers and Forgejo's
# combined status have no such state to waive, so it is refused there too.
if [ "$ALLOW_NO_PIPELINE" = true ] && [ "$PROVIDER" != gitlab ]; then
  echo "error: --allow-no-pipeline applies only to GitLab, where it waives a merge request that has no head pipeline at all" >&2
  exit 2
fi
if [ "${#ALLOW_MISSING[@]}" -gt 0 ]; then
  case "$PROVIDER" in
    gitlab)
      echo "error: --allow-missing does not apply to GitLab, where a merge already requires the head pipeline to have succeeded; --allow-no-pipeline waives only a merge request with no head pipeline at all" >&2
      exit 2
      ;;
    forgejo)
      echo "error: --allow-missing does not apply to Forgejo, where a merge already requires the head's combined commit status to have succeeded" >&2
      exit 2
      ;;
  esac
fi

# Validate a stack merge request before any state is read. The top task and
# pull request become entry 0 of STACK_IDS and STACK_URLS, ahead of the members.
stack_validate_request() {
  local i j member_id member_url parsed parsed_provider parsed_repo parsed_url
  if [ "$PROVIDER" != github ]; then
    echo "error: --stack merges only a GitHub stacked pull request set" >&2
    return 1
  fi
  if [ "$ATTENDED_OVERRIDE" = true ] || [ "${#ALLOW_RED[@]}" -gt 0 ] || [ "${#ALLOW_MISSING[@]}" -gt 0 ] || [ -n "$ALLOW_FLATTEN" ]; then
    echo "error: --stack does not accept --attended-override, --allow-red, --allow-missing, or --allow-flatten; every guard stays absolute for a stack" >&2
    return 1
  fi
  if [ -n "$EXPECTED_HEAD" ]; then
    echo "error: --stack does not accept --expected-head; the gated head commit argument already names the expected head" >&2
    return 1
  fi
  if [ "${#STACK_IDS[@]}" -eq 0 ]; then
    echo "error: --stack requires at least one --member below the top pull request" >&2
    return 1
  fi
  case "$#" in
    0) ;;
    1)
      STACK_METHOD_EXPLICIT=true
      case "$1" in
        --squash) STACK_MERGE_METHOD=squash ;;
        --merge) STACK_MERGE_METHOD=merge ;;
        --rebase) STACK_MERGE_METHOD=rebase ;;
        *)
          echo "error: --stack accepts only --squash, --merge, or --rebase as an extra argument" >&2
          return 1
          ;;
      esac
      ;;
    *)
      echo "error: --stack accepts only --squash, --merge, or --rebase as an extra argument" >&2
      return 1
      ;;
  esac
  STACK_IDS=("$ID" ${STACK_IDS[@]+"${STACK_IDS[@]}"})
  STACK_URLS=("$URL" ${STACK_URLS[@]+"${STACK_URLS[@]}"})
  i=1
  while [ "$i" -lt "${#STACK_IDS[@]}" ]; do
    member_id=${STACK_IDS[$i]}
    member_url=${STACK_URLS[$i]}
    # Parsed in a subshell so FM_PR_* stays the top pull request's identity.
    if ! fm_pr_task_id_valid "$member_id" \
      || ! parsed=$(fm_pr_url_parse "$member_url" \
        && printf '%s %s %s\n' "$FM_PR_PROVIDER" "$FM_PR_HOST/$FM_PR_PATH" "$FM_PR_URL"); then
      echo "error: invalid stack member" >&2
      return 1
    fi
    read -r parsed_provider parsed_repo parsed_url <<PARSED
$parsed
PARSED
    if [ "$parsed_provider" != github ] || [ "$parsed_repo" != "$PR_HOST/$PR_PATH" ]; then
      echo "error: stack member $parsed_url is not in the same GitHub repository as $URL" >&2
      return 1
    fi
    STACK_URLS[i]=$parsed_url
    i=$((i + 1))
  done
  i=0
  while [ "$i" -lt "${#STACK_IDS[@]}" ]; do
    j=$((i + 1))
    while [ "$j" -lt "${#STACK_IDS[@]}" ]; do
      if [ "${STACK_IDS[$i]}" = "${STACK_IDS[$j]}" ] || [ "${STACK_URLS[$i]}" = "${STACK_URLS[$j]}" ]; then
        echo "error: a stack merge names each task and each pull request exactly once" >&2
        return 1
      fi
      j=$((j + 1))
    done
    i=$((i + 1))
  done
}
if [ "$STACK_MODE" = true ]; then
  stack_validate_request "$@" || exit 2
  set --
fi

caller_has_merge_method() {
  local arg
  for arg in "$@"; do
    case "$arg" in
      --squash|--merge|--rebase|--method|--method=*) return 0 ;;
    esac
  done
  return 1
}

# The merge method the caller's own extra arguments named, in the --flag,
# --method <value> and --method=<value> forms caller_has_merge_method accepts.
caller_merge_method() {
  local arg method='' pending=false
  for arg in "$@"; do
    if [ "$pending" = true ]; then
      method=$arg
      pending=false
      continue
    fi
    case "$arg" in
      --squash) method=squash ;;
      --merge) method=merge ;;
      --rebase) method=rebase ;;
      --method) pending=true ;;
      --method=*) method=${arg#--method=} ;;
    esac
  done
  printf '%s' "$method"
}

# Whether the caller's own extra arguments asked for auto-merge, including the
# --flag=value spelling the forge's flag parser accepts. --disable-auto cancels
# the request, and gh exposes no short option that could bundle either flag.
caller_requested_auto_merge() {
  local arg requested=1
  for arg in "$@"; do
    case "$arg" in
      --auto) requested=0 ;;
      --auto=*)
        case "${arg#--auto=}" in
          [tT]|[tT][rR][uU][eE]|1) requested=0 ;;
          *) requested=1 ;;
        esac
        ;;
      --disable-auto) requested=1 ;;
    esac
  done
  return "$requested"
}

# Whether the caller's own extra arguments set the commit subject or body,
# including gh's -t, -b, and -F short options inside a short-option cluster.
caller_has_commit_text() {
  local arg
  for arg in "$@"; do
    case "$arg" in
      --subject|--subject=*|--body|--body=*|--body-file|--body-file=*) return 0 ;;
      --*) ;;
      -*[tbF]*) return 0 ;;
    esac
  done
  return 1
}

# The "## What Changed" section of the PR body on stdin, without its heading
# or surrounding blank lines. It ends at the next level-two heading or the
# no-mistakes attestation comment; nothing is printed when it is absent.
# Lines inside a fenced code block (``` or ~~~, closed by a run of the same
# character at least as long) are never read as a heading or that comment;
# a ``` line whose info string holds a backtick is inline code, not a fence.
what_changed_section() {
  tr -d '\r' | awk '
    # The fence run a line opens or closes with: up to three spaces of
    # indent, then three or more backticks or tildes; empty when none. A
    # backtick run followed by another backtick is inline code, not a fence.
    function fence_run(line,   s, c, n) {
      s = line
      sub(/^ ? ? ?/, "", s)
      c = substr(s, 1, 1)
      if (c != "`" && c != "~") return ""
      n = 0
      while (substr(s, n + 1, 1) == c) n++
      if (n < 3) return ""
      if (c == "`" && index(substr(s, n + 1), "`")) return ""
      return substr(s, 1, n)
    }
    {
      run = fence_run($0)
      if (fence != "") {
        rest = $0
        sub(/^ ? ? ?/, "", rest)
        rest = substr(rest, length(run) + 1)
        if (run != "" && substr(run, 1, 1) == substr(fence, 1, 1) \
          && length(run) >= length(fence) && rest ~ /^[[:space:]]*$/) fence = ""
        if (inside) lines[++n] = $0
        next
      }
      if (run != "") {
        fence = run
        if (inside) lines[++n] = $0
        next
      }
    }
    /^## / { if (inside) exit; if ($0 ~ /^## What Changed[[:space:]]*$/) { inside = 1; next } }
    inside && /^<!-- no-mistakes-/ { exit }
    inside { lines[++n] = $0 }
    END {
      first = 1; last = n
      while (first <= last && lines[first] ~ /^[[:space:]]*$/) first++
      while (last >= first && lines[last] ~ /^[[:space:]]*$/) last--
      for (i = first; i <= last; i++) print lines[i]
    }'
}

# Opt-in config/pr-squash-summary: a GitHub squash merge whose caller passed no
# commit text of its own gets the PR title plus " (#N)" as its subject and the
# body's What Changed section as its body. Without that section, or when the PR
# text cannot be read, the repository's own squash text stands.
github_add_squash_summary() {
  local json title body
  [ -z "$FM_PR_BOUND_METHOD" ] || return 0
  case "$(caller_merge_method "$@")" in
    ''|[sS][qQ][uU][aA][sS][hH]) ;;
    *) return 0 ;;
  esac
  [ -e "${FM_CONFIG_OVERRIDE:-$FM_HOME/config}/pr-squash-summary" ] || return 0
  caller_has_commit_text "$@" && return 0
  if ! json=$(gh pr view "$URL" --json title,body 2>/dev/null) \
    || ! title=$(printf '%s' "$json" | jq -er '.title | strings | select(length > 0)' 2>/dev/null) \
    || ! body=$(printf '%s' "$json" | jq -r '.body // "" | strings' 2>/dev/null); then
    printf 'note: could not read the title and body of %s; the squash commit keeps the repository default text\n' "$URL" >&2
    return 0
  fi
  body=$(printf '%s\n' "$body" | what_changed_section)
  [ -n "$body" ] || return 0
  merge_args+=(--subject "$title (#$PR_NUMBER)" --body "$body")
}

reject_repo_overrides() {
  local arg
  for arg in "$@"; do
    case "$arg" in
      --repo|--repo=*)
        echo "error: extra merge arguments must not override the repository" >&2
        return 1
        ;;
      --*) ;;
      # A single-dash argument is a short-option cluster, which both CLIs expand
      # one character at a time, so -yR carries --repo exactly as a bare -R does.
      -*R*)
        echo "error: extra merge arguments must not override the repository" >&2
        return 1
        ;;
    esac
  done
}

reject_head_overrides() {
  local arg
  for arg in "$@"; do
    case "$arg" in
      --sha|--sha=*|--match-head-commit|--match-head-commit=*)
        echo "error: extra merge arguments must not override the head commit" >&2
        return 1
        ;;
    esac
  done
}

reject_protected_forge_args() {
  local arg
  [ "$ATTENDED_OVERRIDE" = true ] && return 0
  for arg in "$@"; do
    case "$arg" in
      --auto|--auto=*|--admin|--admin=*|--delete-branch|--delete-branch=*|--remove-source-branch|--remove-source-branch=*)
        echo "error: extra merge arguments must not request auto-merge, a protection bypass, or branch deletion; pass --attended-override only for an explicit captain instruction" >&2
        return 1
        ;;
      --*) ;;
      # A single-dash argument is a short-option cluster. -d is gh's
      # --delete-branch, and -yd carries it the same way -yR carries --repo.
      -*d*)
        echo "error: extra merge arguments must not request auto-merge, a protection bypass, or branch deletion; pass --attended-override only for an explicit captain instruction" >&2
        return 1
        ;;
    esac
  done
}

reject_repo_overrides "$@" || exit 1
reject_head_overrides "$@" || exit 1
reject_protected_forge_args "$@" || exit 1

FM_PR_GITHUB_AUTO_REQUESTED=false
if [ "$PROVIDER" = github ] && caller_requested_auto_merge "$@"; then
  FM_PR_GITHUB_AUTO_REQUESTED=true
fi
FM_PR_GITLAB_ASYNC_REQUESTED=false
if [ "$PROVIDER" = gitlab ]; then
  for arg in "$@"; do
    case "$arg" in
      --auto-merge|--when-pipeline-succeeds) FM_PR_GITLAB_ASYNC_REQUESTED=true ;;
      --auto-merge=*|--when-pipeline-succeeds=*)
        case "${arg#*=}" in
          [tT]|[tT][rR][uU][eE]|1) FM_PR_GITLAB_ASYNC_REQUESTED=true ;;
          [fF]|[fF][aA][lL][sS][eE]|0) FM_PR_GITLAB_ASYNC_REQUESTED=false ;;
        esac
        ;;
    esac
  done
fi
FM_PR_AWAY_POSTURE=false

fm_backlog_directory_present "$STATE" "state directory" || {
  echo "error: PR merge refused: $FM_BACKLOG_TRANSITION_ERROR" >&2
  exit 1
}
META="$STATE/$ID.meta"

# shellcheck source=bin/fm-wake-lib.sh
. "$SCRIPT_DIR/fm-wake-lib.sh"
# Role partition: merging is MAIN-owned while attended; the Pi supervision
# branch reports the green PR and never merges (contract: bin/fm-lease-lib.sh;
# no-op in homes without a branch actor). While the away-posture record exists
# main is parked and this one action relocates to the branch, which then meets
# exactly the same gates below as main would: green at its live head,
# synchronous, under the record lock. This precedes
# reading the task record, because the wrong actor is refused for its role
# whatever that record says.
# shellcheck source=bin/fm-lease-lib.sh
. "$SCRIPT_DIR/fm-lease-lib.sh"
fm_lease_forbid_branch "PR merge (fm-pr-merge)" --away-relocated

if [ ! -f "$META" ] || [ -L "$META" ]; then
  echo "error: task metadata is unavailable" >&2
  exit 1
fi
if ! fm_backlog_meta_spawn_gen_optional "$META" "$STATE"; then
  echo "error: PR merge refused: $FM_BACKLOG_TRANSITION_ERROR" >&2
  exit 1
fi
MERGE_EXPECTED_SPAWN_GEN=$FM_BACKLOG_META_SPAWN_GEN

# Merger home: a project whose registry entry carries merger=<home> is merged
# only from that home (bin/fm-project-mode.sh owns the binding). This home's
# id is its seeded .fm-secondmate-home marker, the same secondmate id its
# parent routes and hands off by, and `main` for a home without a marker. The
# check runs before any forge command, and an unreadable binding refuses rather
# than falling back to every home merging. A stack is checked through its top
# task, because every member is already proven to be the same repository.
MERGE_PROJECT=$(sed -n 's/^project=//p' "$META" | head -n 1)
MERGE_SELF=main
if [ -f "$FM_HOME/.fm-secondmate-home" ] && [ ! -L "$FM_HOME/.fm-secondmate-home" ]; then
  MERGE_SELF=$(tr -d '[:space:]' < "$FM_HOME/.fm-secondmate-home")
  [ -n "$MERGE_SELF" ] || MERGE_SELF=main
fi
# Prints the command that hands <status-line> to merger home <home>: through
# this home's parent channel, or straight to the merger from a main home.
print_merge_handoff() {  # <home> <status-line>
  local rc=0 dest
  dest=$(fm_parent_channel_destination "$FM_HOME" "$STATE") || rc=$?
  case "$rc" in
    0) printf 'printf %%s\\\\n %q >> %q\n' "$2" "$dest" >&2 ;;
    1) printf '%q fm-%s %q\n' "$SCRIPT_DIR/fm-send.sh" "$1" "$2" >&2 ;;
    *) echo "error: this home's parent channel cannot be resolved, so report '$2' to the captain by hand" >&2 ;;
  esac
}
# The handoff printed below is gated like bin/fm-pr-check.sh's: a project
# registered with ready-evidence=<n> runs that command set against the PR's
# live GitHub head first (an unreadable head is passed as empty), and a fail
# prints its reason and no handoff. Nothing is recorded in the task metadata.
merger_handoff_ready_evidence() (
  local name head=''
  # shellcheck source=bin/fm-dod-lib.sh
  . "$SCRIPT_DIR/fm-dod-lib.sh" || { echo "the ready-evidence library cannot be loaded"; exit 1; }
  name=$(fm_dod_ready_evidence_binding "$MERGE_PROJECT") || { printf '%s\n' "$name"; exit 1; }
  [ -n "$name" ] || exit 0
  if [ "$PROVIDER" = github ]; then
    head=$(cd "$STATE" && gh pr view "$URL" --json headRefOid -q .headRefOid 2>/dev/null) || head=''
    fm_pr_head_valid "$head" || head=''
  fi
  fm_dod_ready_evidence_run "$name" "$MERGE_PROJECT" "$URL" "$head"
)
if [ -n "$MERGE_PROJECT" ]; then
  if ! MERGE_MERGER=$("$SCRIPT_DIR/fm-project-mode.sh" --merger "$(basename "$MERGE_PROJECT")" 2>/dev/null); then
    echo "error: PR merge refused: the merger binding for $(basename "$MERGE_PROJECT") cannot be read (run bin/fm-project-mode.sh --merger $(basename "$MERGE_PROJECT") for the refusal)" >&2
    exit 1
  fi
  if [ -n "$MERGE_MERGER" ] && [ "$MERGE_SELF" != "$MERGE_MERGER" ]; then
    if ! MERGE_EVIDENCE_REASON=$(merger_handoff_ready_evidence); then
      echo "error: PR merge refused: $(basename "$MERGE_PROJECT") is merged only by home $MERGE_MERGER, and this PR is not ready to hand to it: $MERGE_EVIDENCE_REASON" >&2
      exit 1
    fi
    echo "error: PR merge refused: $(basename "$MERGE_PROJECT") is merged only by home $MERGE_MERGER, and this home is $MERGE_SELF; hand the PR to that home instead:" >&2
    print_merge_handoff "$MERGE_MERGER" \
      "$(status_stamp_line "$(fm_merge_handoff_line "$MERGE_MERGER" "$URL")")"
    exit 1
  fi
fi

captain_merge_call_answered() {  # <call-id> <title> <call-kind>
  local call=$1 title=$2 kind=$3 suffix rc
  # A closed call cannot be held again. Re-raises keep the same title.
  for suffix in '' -2 -3 -4 -5 -6 -7 -8 -9; do
    rc=0
    FM_HOME="$FM_HOME" FM_STATE_OVERRIDE="$STATE" \
      "$SCRIPT_DIR/fm-captain-hold.sh" answered "$call$suffix" --title "$title" || rc=$?
    case "$rc" in
      0) return 0 ;;
      1) ;;
      *)
        echo "error: PR merge refused: whether the captain answered $kind call $call$suffix could not be read" >&2
        return 2
        ;;
    esac
  done
  return 1
}

print_captain_merge_call() {  # <call-id> <title> <reason>
  # bin/fm-captain-hold.sh refuses a decision hold that names no options and no
  # recommendation, so the printed hold carries both.
  printf 'FM_HOME=%q %q hold %q --title %q --reason %q --repo %q\n' \
    "$FM_HOME" "$SCRIPT_DIR/fm-captain-hold.sh" "$1" "$2" \
    "$3. Options: 1) merge it, 2) do not merge it. Recommend 1 once review and checks are green; this call only records your word" \
    "$(basename "$MERGE_PROJECT")" >&2
  printf 'FM_HOME=%q %q answer %q --decision-file <file-with-the-captains-words>\n' \
    "$FM_HOME" "$SCRIPT_DIR/fm-captain-hold.sh" "$1" >&2
}

OFFICE_MERGE_NEEDS_WORD=

# Office authority: in an office home (bin/fm-office-authority-lib.sh owns
# detection and the record), a merge is refused unless the office's published
# authority names this project in merge=, the task was spawned by this office,
# and no captain-only override or stack is requested. An office needs yolo on
# or a recorded captain answer for this PR at its verified head
# (require_office_merge_answer). Other homes skip these checks.
# merge-via projects already stopped at the merger= handoff above.
# shellcheck source=bin/fm-office-authority-lib.sh
. "$SCRIPT_DIR/fm-office-authority-lib.sh"
if ! fm_office_resolve "$FM_HOME" "${FM_DATA_OVERRIDE:-$FM_HOME/data}" "${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"; then
  echo "error: PR merge refused: $FM_OFFICE_ERROR" >&2
  exit 1
fi
if [ -n "$FM_OFFICE_ID" ]; then
  office_refuse() {
    echo "error: PR merge refused: office $FM_OFFICE_ID $1" >&2
    exit 1
  }
  [ "$STACK_MODE" = false ] || office_refuse "never merges a stack; stack merges are attended-only"
  [ "$ATTENDED_OVERRIDE" = false ] || office_refuse "is never an attended captain, so --attended-override is refused"
  [ "${#ALLOW_RED[@]}" -eq 0 ] || office_refuse "is never an attended captain, so --allow-red is refused"
  [ "${#ALLOW_MISSING[@]}" -eq 0 ] || office_refuse "is never an attended captain, so --allow-missing is refused"
  [ -z "$ALLOW_FLATTEN" ] || office_refuse "is never an attended captain, so --allow-flatten is refused"
  MERGE_OFFICE_PROJECT=$(basename "${MERGE_PROJECT:-}")
  { [ -n "$MERGE_PROJECT" ] && fm_office_in "$MERGE_OFFICE_PROJECT" "$FM_OFFICE_MERGE"; } \
    || office_refuse "may merge only ${FM_OFFICE_MERGE:-no project} (its authority record's merge=), not ${MERGE_OFFICE_PROJECT:-a task with no recorded project}"
  [ "$(sed -n 's/^office=//p' "$META" | head -n 1)" = "$FM_OFFICE_ID" ] \
    || office_refuse "merges only a task it spawned itself, and task $ID's record does not name office=$FM_OFFICE_ID"
  [ "$(sed -n 's/^yolo=//p' "$META" | head -n 1)" = on ] || OFFICE_MERGE_NEEDS_WORD=true
fi

# Admission: read and validate the project's admission binding and config
# before any forge command, so a broken opt-in refuses instead of merging.
MERGE_ADMISSION=
if [ -n "$MERGE_PROJECT" ]; then
  if ! MERGE_ADMISSION=$("$SCRIPT_DIR/fm-project-mode.sh" --admission "$(basename "$MERGE_PROJECT")" 2>/dev/null); then
    echo "error: PR merge refused: the admission binding for $(basename "$MERGE_PROJECT") cannot be read (run bin/fm-project-mode.sh --admission $(basename "$MERGE_PROJECT") for the refusal)" >&2
    exit 1
  fi
  if [ -n "$MERGE_ADMISSION" ]; then
    if [ "$PROVIDER" != github ]; then
      echo "error: PR merge refused: $(basename "$MERGE_PROJECT") needs the captain's word for flagged classes, and the admission check reads a pull request's changed files only from GitHub, not $PROVIDER" >&2
      exit 1
    fi
    if ! fm_admission_load "${FM_CONFIG_OVERRIDE:-$FM_HOME/config}/admission/$MERGE_ADMISSION"; then
      echo "error: PR merge refused: $FM_ADMISSION_ERROR" >&2
      exit 1
    fi
  fi
fi
# Merge method binding: a project registered merge=commit takes merge commits
# only (bin/fm-project-mode.sh owns the token). A squash or rebase the caller
# names is refused here, before any forge command, and an unnamed method
# becomes a merge commit. An unreadable binding refuses rather than falling
# back to the squash default the binding exists to stop.
# Prints the first extra argument that asks for a method other than a merge
# commit, deny by default: any spelling of --squash or --rebase (with or
# without =value, so --squash=false is refused too), --method with a missing,
# empty or non-merge value, and any short-flag cluster carrying s or r.
# Nothing is printed for a bare --merge or no method.
caller_non_merge_method() {
  local arg pending=false
  for arg in "$@"; do
    if [ "$pending" = true ]; then
      [ "$arg" = merge ] || { printf '%s' "--method $arg"; return 0; }
      pending=false
      continue
    fi
    case "$arg" in
      --squash|--squash=*|--rebase|--rebase=*) printf '%s' "$arg"; return 0 ;;
      --method) pending=true ;;
      --method=merge) ;;
      --method=*) printf '%s' "$arg"; return 0 ;;
    esac
    case "$arg" in
      --*) ;;
      -?*)
        case "${arg%%=*}" in
          *[sr]*) printf '%s' "$arg"; return 0 ;;
        esac
        ;;
    esac
  done
  [ "$pending" = false ] || printf '%s' '--method (no value)'
  return 0
}
if [ -n "$MERGE_PROJECT" ]; then
  MERGE_BINDING_NAME=$(basename "$MERGE_PROJECT")
  if ! MERGE_BINDING=$("$SCRIPT_DIR/fm-project-mode.sh" --merge-method "$MERGE_BINDING_NAME" 2>/dev/null); then
    echo "error: PR merge refused: the merge binding for $MERGE_BINDING_NAME cannot be read (run bin/fm-project-mode.sh --merge-method $MERGE_BINDING_NAME for the refusal)" >&2
    exit 1
  fi
  if [ "$MERGE_BINDING" = commit ]; then
    if [ "$STACK_MODE" = true ]; then
      asked=$STACK_MERGE_METHOD
      [ "$STACK_METHOD_EXPLICIT" = true ] && [ "$asked" != merge ] || asked=
    else
      asked=$(caller_non_merge_method "$@")
    fi
    if [ -n "$asked" ]; then
      echo "error: PR merge refused: $MERGE_BINDING_NAME is registered merge=commit and takes merge commits only, so the requested $asked merge of $URL is refused; merge it with -- --merge (or pass no method), because a squash or rebase destroys the merge commit that promotion reads" >&2
      exit 1
    fi
    FM_PR_BOUND_METHOD=merge
    [ "$STACK_MODE" != true ] || STACK_MERGE_METHOD=merge
  fi
fi
# An office merges only a project its own reserved-class classifier judges,
# and only with the classifier config and rules its authority record pinned.
if [ -n "$FM_OFFICE_ID" ]; then
  [ -n "$MERGE_ADMISSION" ] \
    || office_refuse "merges only a project with a reserved-class classifier, and $MERGE_OFFICE_PROJECT has no admission= in this home's data/projects.md"
  MERGE_OFFICE_DIGEST=$(fm_office_admission_digest "${FM_CONFIG_OVERRIDE:-$FM_HOME/config}" "$MERGE_ADMISSION") \
    || office_refuse "cannot read the admission config $MERGE_ADMISSION to check it against its authority record"
  case ",$FM_OFFICE_ADMISSION_SHA256," in
    *",$MERGE_OFFICE_PROJECT:$MERGE_OFFICE_DIGEST,"*) ;;
    *) office_refuse "found admission config $MERGE_ADMISSION or its rules changed since the main home published its authority record (admission-sha256); $FM_OFFICE_REPAIR" ;;
  esac
fi

MERGE_CONTROL_LOCK=
MERGE_META_LOCK=
merge_control_cleanup() {
  local stack_lock
  [ -z "$MERGE_META_LOCK" ] || fm_lock_release "$MERGE_META_LOCK" || true
  fm_afk_contract_lock_release || true
  for stack_lock in "${STACK_LOCKS[@]+"${STACK_LOCKS[@]}"}"; do
    fm_lock_release "$stack_lock" || true
  done
  STACK_LOCKS=()
  [ -z "$MERGE_CONTROL_LOCK" ] || fm_lock_release "$MERGE_CONTROL_LOCK" || true
}
trap merge_control_cleanup EXIT
MERGE_CONTROL_LOCK="$STATE/.control-$ID.lock"
fm_lock_acquire_wait "$MERGE_CONTROL_LOCK"
# This run now holds the task's control lock, so any gate it runs must not take
# that same lock again: a local-only named-head pin would otherwise deadlock
# against its own merge. Exported for bin/fm-pr-check.sh, which passes
# control-locked to fm_dod_accept_ship_done when it sees this marker.
FM_MERGE_HOLDS_CONTROL_LOCK=1
export FM_MERGE_HOLDS_CONTROL_LOCK
if ! fm_backlog_meta_spawn_gen_optional "$META" "$STATE"; then
  echo "error: task $ID changed while waiting to merge; refusing: $FM_BACKLOG_TRANSITION_ERROR" >&2
  exit 1
fi
if [ "$FM_BACKLOG_META_SPAWN_GEN" != "$MERGE_EXPECTED_SPAWN_GEN" ]; then
  echo "error: task $ID changed incarnation while waiting to merge; refusing" >&2
  exit 1
fi

# A stack merge holds every constituent task's control lock, taken after the
# top task's in task-id order, with the same incarnation check the top passed.
stack_lock_members() {
  local member_id member_meta expected_gen lock
  while IFS= read -r member_id; do
    [ -n "$member_id" ] || continue
    member_meta="$STATE/$member_id.meta"
    if [ ! -f "$member_meta" ] || [ -L "$member_meta" ]; then
      echo "error: task metadata is unavailable for stack member $member_id" >&2
      return 1
    fi
    if ! fm_backlog_meta_spawn_gen_optional "$member_meta" "$STATE"; then
      echo "error: PR merge refused: $FM_BACKLOG_TRANSITION_ERROR" >&2
      return 1
    fi
    expected_gen=$FM_BACKLOG_META_SPAWN_GEN
    lock="$STATE/.control-$member_id.lock"
    fm_lock_acquire_wait "$lock"
    STACK_LOCKS+=("$lock")
    if ! fm_backlog_meta_spawn_gen_optional "$member_meta" "$STATE"; then
      echo "error: task $member_id changed while waiting to merge; refusing: $FM_BACKLOG_TRANSITION_ERROR" >&2
      return 1
    fi
    if [ "$FM_BACKLOG_META_SPAWN_GEN" != "$expected_gen" ]; then
      echo "error: task $member_id changed incarnation while waiting to merge; refusing" >&2
      return 1
    fi
  done <<IDS
$(printf '%s\n' "${STACK_IDS[@]:1}" | LC_ALL=C sort)
IDS
}
if [ "$STACK_MODE" = true ]; then
  stack_lock_members || exit 1
fi

# Reading the merge request state needs both tools. Report them together and
# before anything is recorded, so a missing tool is a named prerequisite rather
# than a merge that is armed and then refused for an unexplained reason.
GITLAB_MISSING=
if [ "$PROVIDER" = gitlab ]; then
  command -v glab >/dev/null 2>&1 || GITLAB_MISSING="glab"
  if ! command -v jq >/dev/null 2>&1; then
    GITLAB_MISSING="${GITLAB_MISSING:+$GITLAB_MISSING and }jq"
  fi
  if [ -n "$GITLAB_MISSING" ]; then
    echo "error: merging a GitLab merge request requires $GITLAB_MISSING on PATH" >&2
    exit 1
  fi
fi
GITHUB_MISSING=
if [ "$PROVIDER" = github ]; then
  command -v gh >/dev/null 2>&1 || GITHUB_MISSING="gh"
  if ! command -v jq >/dev/null 2>&1; then
    GITHUB_MISSING="${GITHUB_MISSING:+$GITHUB_MISSING and }jq"
  fi
  if [ -n "$GITHUB_MISSING" ]; then
    echo "error: merging a GitHub pull request requires $GITHUB_MISSING on PATH" >&2
    exit 1
  fi
fi
# tea addresses a repo by slug only; the host comes from a named "tea login"
# rather than the URL, so the login registered for this exact host is
# resolved here too (bin/fm-pr-check.sh already refused arming without one,
# but a login can be removed or renamed after arming, so this is re-derived
# fresh rather than trusted from that earlier check).
FORGEJO_MISSING=
FORGEJO_LOGIN=
if [ "$PROVIDER" = forgejo ]; then
  command -v tea >/dev/null 2>&1 || FORGEJO_MISSING="tea"
  if ! command -v jq >/dev/null 2>&1; then
    FORGEJO_MISSING="${FORGEJO_MISSING:+$FORGEJO_MISSING and }jq"
  fi
  if [ -n "$FORGEJO_MISSING" ]; then
    echo "error: merging a Forgejo pull request requires $FORGEJO_MISSING on PATH" >&2
    exit 1
  fi
  FORGEJO_LOGIN=$(fm_pr_forgejo_login "$PR_HOST") || {
    echo "error: merging a Forgejo pull request at $PR_HOST requires exactly one 'tea login' registered for that host (see 'tea login list')" >&2
    exit 1
  }
fi

# The recorded head is read before bin/fm-pr-check.sh rewrites the metadata,
# because that script re-records pr= and drops a pr_head= it cannot resolve.
RECORDED_HEAD=
if [ "$PROVIDER" = gitlab ] || [ "$PROVIDER" = forgejo ]; then
  RECORDED_HEAD=$(grep '^pr_head=' "$META" | tail -1 | cut -d= -f2- || true)
fi

# Pre-merge conditions for a GitLab merge request, read from one live view of
# the merge request. Sets FM_PR_MERGE_HEAD to the verified head on success and
# returns non-zero after reporting every condition that failed.
FM_PR_MERGE_HEAD=
FM_PR_GITLAB_ASYNC_CONFIGURED=false
FM_PR_EXPECTED_HEAD_REFUSAL=

note_expected_head() {
  if [ -n "$EXPECTED_HEAD" ] && [ "$1" != "$EXPECTED_HEAD" ]; then
    FM_PR_EXPECTED_HEAD_REFUSAL="  - the live head is \"$1\", not the expected head $EXPECTED_HEAD"
  else
    FM_PR_EXPECTED_HEAD_REFUSAL=
  fi
}

gitlab_verify_mergeable() {
  local json fields line pipeline_waived
  local total=0 named=0 refusals=''
  local state='' detail='' conflicts='' discussions=''
  local live_head='' pipeline_sha='' pipeline_status='' pipeline_absent='' async_configured=''

  # GITLAB_HOST is set to the same host the project URL already carries, so the
  # instance is taken from the parsed URL by both signals and never from the
  # operator's configured default.
  if ! json=$(GITLAB_HOST="$FM_PR_HOST" glab mr view "$PR_NUMBER" -R "$PROJECT_URL" -F json 2>/dev/null) \
    || [ -z "$json" ]; then
    echo "error: could not read the GitLab merge request state before merging" >&2
    return 1
  fi
  # One named field per line. The names keep a trailing empty value readable
  # after command substitution strips blank lines, and an absent or null field
  # becomes an empty string or the literal "null", neither of which satisfies any
  # check below, so an unreadable field refuses the merge instead of passing it.
  if ! fields=$(printf '%s' "$json" | jq -r '
      if type == "object" then
        "state=" + ((.state // "") | tostring),
        "detail=" + ((.detailed_merge_status // "") | tostring),
        "conflicts=" + (.has_conflicts | tostring),
        "discussions=" + (.blocking_discussions_resolved | tostring),
        "head=" + ((.sha // "") | tostring),
        "pipeline_sha=" + ((.head_pipeline.sha // "") | tostring),
        "pipeline_status=" + ((.head_pipeline.status // "") | tostring),
        "pipeline_absent=" + (if has("head_pipeline") and .head_pipeline == null then "true" else "false" end),
        "async_configured=" + (if .merge_when_pipeline_succeeds == true or (.merge_after != null) then "true" else "false" end)
      else
        error("merge request payload is not an object")
      end' 2>/dev/null); then
    echo "error: could not read the GitLab merge request state before merging" >&2
    return 1
  fi
  while IFS= read -r line; do
    total=$((total + 1))
    case "$line" in
      state=*) state=${line#state=} ;;
      detail=*) detail=${line#detail=} ;;
      conflicts=*) conflicts=${line#conflicts=} ;;
      discussions=*) discussions=${line#discussions=} ;;
      head=*) live_head=${line#head=} ;;
      pipeline_sha=*) pipeline_sha=${line#pipeline_sha=} ;;
      pipeline_status=*) pipeline_status=${line#pipeline_status=} ;;
      pipeline_absent=*) pipeline_absent=${line#pipeline_absent=} ;;
      async_configured=*) async_configured=${line#async_configured=} ;;
      *) continue ;;
    esac
    named=$((named + 1))
  done <<FIELDS
$fields
FIELDS
  # Every field named exactly once and no unnamed line: a value carrying a
  # newline would split into a line no name matches, so it is refused here
  # rather than silently truncated into a value a check could accept.
  if [ "$named" -ne 9 ] || [ "$total" -ne 9 ]; then
    echo "error: could not read the GitLab merge request state before merging" >&2
    return 1
  fi

  if ! fm_pr_head_valid "$live_head"; then
    echo "error: could not read the GitLab merge request head commit before merging" >&2
    return 1
  fi
  # A rebase moves the head and leaves the recorded value behind, so the
  # disagreement is reported and the live head is what gets verified and merged.
  if [ -n "$RECORDED_HEAD" ] && [ "$RECORDED_HEAD" != "$live_head" ]; then
    printf 'notice: recorded head %s disagrees with the live head %s; verifying the live head\n' \
      "$RECORDED_HEAD" "$live_head" >&2
  fi

  [ "$state" = opened ] \
    || refusals="$refusals  - state is \"${state:-unreadable}\", not open
"
  [ "$detail" = mergeable ] \
    || refusals="$refusals  - detailed_merge_status is \"${detail:-unreadable}\", not mergeable
"
  [ "$conflicts" = false ] \
    || refusals="$refusals  - has_conflicts is \"${conflicts:-unreadable}\", not false
"
  [ "$discussions" = true ] \
    || refusals="$refusals  - blocking_discussions_resolved is \"${discussions:-unreadable}\", not true
"
  # The waiver covers only a head_pipeline GitLab reports as null; a failed,
  # running, canceled, or stale pipeline is a verdict, not an absence of one.
  pipeline_waived=false
  if [ "$ALLOW_NO_PIPELINE" = true ] && [ "$pipeline_absent" = true ]; then
    pipeline_waived=true
  else
    [ "$pipeline_status" = success ] \
      || refusals="$refusals  - the head pipeline status is \"${pipeline_status:-none}\", not success
"
    [ "$pipeline_sha" = "$live_head" ] \
      || refusals="$refusals  - the head pipeline ran at \"${pipeline_sha:-none}\", not at the current head $live_head
"
  fi

  note_expected_head "$live_head"
  if [ -n "$FM_PR_EXPECTED_HEAD_REFUSAL" ]; then
    refusals="$refusals$FM_PR_EXPECTED_HEAD_REFUSAL
"
  fi

  if [ -n "$refusals" ]; then
    printf 'error: refusing to merge %s\n' "$URL" >&2
    printf '%s' "$refusals" >&2
    return 1
  fi

  if [ "$pipeline_waived" = true ]; then
    printf 'verified: %s is open and mergeable at head %s, with no head pipeline, waived by --allow-no-pipeline\n' \
      "$URL" "$live_head" >&2
  else
    printf 'verified: %s is open and mergeable, with a successful pipeline at head %s\n' \
      "$URL" "$live_head" >&2
  fi
  FM_PR_MERGE_HEAD=$live_head
  FM_PR_GITLAB_ASYNC_CONFIGURED=$async_configured
}

# Pre-merge conditions for a Forgejo pull request, read from one live view of
# it. tea's single-PR view ignores field selection entirely (verified against
# a real instance), so the raw API is read directly through "tea api" instead
# of any tea subcommand, exactly like glab's JSON view above but through
# Forgejo/Gitea's REST API. Sets FM_PR_MERGE_HEAD to the verified head on
# success and returns non-zero after reporting every condition that failed.
#
# Forgejo has no merge-queue or scheduled-merge concept to detect, so unlike
# GitHub and GitLab this never sets an async/queued signal: every accepted
# Forgejo merge here is immediate. Shares FM_PR_MERGE_HEAD, declared above.
forgejo_verify_mergeable() {
  local pr_json status_json fields line
  local total=0 named=0 refusals=''
  local state='' mergeable='' draft='' live_head='' ci_state='' page_state='' page_count='' page=1

  if ! pr_json=$(tea api --login "$FORGEJO_LOGIN" --repo "$PR_OWNER/$PR_REPO" \
      "/repos/{owner}/{repo}/pulls/$PR_NUMBER" 2>/dev/null) || [ -z "$pr_json" ]; then
    echo "error: could not read the Forgejo pull request state before merging" >&2
    return 1
  fi
  if ! fields=$(printf '%s' "$pr_json" | jq -r '
      if type == "object" then
        "state=" + ((.state // "") | tostring),
        "mergeable=" + (.mergeable | tostring),
        "draft=" + (.draft | tostring),
        "head=" + ((.head.sha // "") | tostring)
      else
        error("pull request payload is not an object")
      end' 2>/dev/null); then
    echo "error: could not read the Forgejo pull request state before merging" >&2
    return 1
  fi
  while IFS= read -r line; do
    total=$((total + 1))
    case "$line" in
      state=*) state=${line#state=} ;;
      mergeable=*) mergeable=${line#mergeable=} ;;
      draft=*) draft=${line#draft=} ;;
      head=*) live_head=${line#head=} ;;
      *) continue ;;
    esac
    named=$((named + 1))
  done <<FIELDS
$fields
FIELDS
  if [ "$named" -ne 4 ] || [ "$total" -ne 4 ]; then
    echo "error: could not read the Forgejo pull request state before merging" >&2
    return 1
  fi

  if ! fm_pr_head_valid "$live_head"; then
    echo "error: could not read the Forgejo pull request head commit before merging" >&2
    return 1
  fi
  if [ -n "$RECORDED_HEAD" ] && [ "$RECORDED_HEAD" != "$live_head" ]; then
    printf 'notice: recorded head %s disagrees with the live head %s; verifying the live head\n' \
      "$RECORDED_HEAD" "$live_head" >&2
  fi

  # An absent combined status (no statuses on any page, as a repo with no
  # configured Actions reports) is a real "none" here rather than nothing to
  # check, the same reading GitLab's null head_pipeline gets above. The
  # endpoint computes its combined state from one page of the latest status
  # per context, so every page is read until an empty one and the head is
  # green only when each non-empty page is; the first page that is not
  # success, or that cannot be read, decides the refusal.
  ci_state=none
  while :; do
    if ! status_json=$(tea api --login "$FORGEJO_LOGIN" --repo "$PR_OWNER/$PR_REPO" \
        "/repos/{owner}/{repo}/commits/$live_head/status?limit=50&page=$page" 2>/dev/null) \
      || ! fields=$(printf '%s' "$status_json" | jq -r '
          if type == "object" and ((.statuses // []) | type) == "array" then
            "count=" + ((.statuses // []) | length | tostring),
            "state=" + ((.state // "") | tostring)
          else
            error("status payload is not a combined status")
          end' 2>/dev/null); then
      ci_state=unreadable
      break
    fi
    page_count='' page_state=''
    while IFS= read -r line; do
      case "$line" in
        count=*) page_count=${line#count=} ;;
        state=*) page_state=${line#state=} ;;
      esac
    done <<FIELDS
$fields
FIELDS
    [ "$page_count" != 0 ] || break
    if [ "$page_state" != success ]; then
      ci_state=${page_state:-unreadable}
      break
    fi
    ci_state=success
    page=$((page + 1))
    # A server that ignores the page parameter would repeat a non-empty page
    # forever, so an implausible page count is unreadable rather than green.
    if [ "$page" -gt 100 ]; then
      ci_state=unreadable
      break
    fi
  done

  [ "$state" = open ] \
    || refusals="$refusals  - state is \"${state:-unreadable}\", not open
"
  [ "$mergeable" = true ] \
    || refusals="$refusals  - mergeable is \"${mergeable:-unreadable}\", not true
"
  # Only a positive draft reading refuses: an instance too old to report the
  # field still refuses a work-in-progress merge server side.
  [ "$draft" != true ] \
    || refusals="$refusals  - the pull request is a draft
"
  [ "$ci_state" = success ] \
    || refusals="$refusals  - the combined commit status is \"$ci_state\", not success
"

  note_expected_head "$live_head"
  if [ -n "$FM_PR_EXPECTED_HEAD_REFUSAL" ]; then
    refusals="$refusals$FM_PR_EXPECTED_HEAD_REFUSAL
"
  fi

  if [ -n "$refusals" ]; then
    printf 'error: refusing to merge %s\n' "$URL" >&2
    printf '%s' "$refusals" >&2
    return 1
  fi
  printf 'verified: %s is open and mergeable, with a successful combined status at head %s\n' \
    "$URL" "$live_head" >&2
  FM_PR_MERGE_HEAD=$live_head
}

# The caller's own extra arguments may only name a merge method, in the same
# forms caller_merge_method reads. There is no translation from a gh/glab-style
# flag such as --auto, --admin, or --delete-branch into a Forgejo API field
# yet (reject_protected_forge_args above already forbids those exact spellings
# outright), so anything else is refused rather than silently dropped.
forgejo_reject_unsupported_args() {
  local arg pending=false
  for arg in "$@"; do
    if [ "$pending" = true ]; then
      pending=false
      continue
    fi
    case "$arg" in
      --squash|--merge|--rebase) ;;
      --method) pending=true ;;
      --method=*) ;;
      *)
        echo "error: extra merge arguments are not yet supported for Forgejo merges" >&2
        return 1
        ;;
    esac
  done
}

# The merge style a Forgejo merge uses when the caller names none: the
# repository's own default_merge_style, read live through the same tea login,
# so a repository that allows only squash or rebase merges is not sent a merge
# commit it refuses. An unreadable or unrecognized value is refused rather than
# replaced by a style chosen here.
forgejo_default_merge_style() {
  local repo_json style
  repo_json=$(tea api --login "$FORGEJO_LOGIN" --repo "$PR_OWNER/$PR_REPO" \
    "/repos/{owner}/{repo}" 2>/dev/null) || repo_json=
  style=$(printf '%s' "$repo_json" | jq -r '
    if type == "object" and (.default_merge_style | type) == "string"
    then .default_merge_style else "" end' 2>/dev/null) || style=
  case "$style" in
    merge|rebase|rebase-merge|squash|fast-forward-only) printf '%s' "$style" ;;
    *)
      echo "error: refusing to merge $URL: the repository's default merge style could not be read; name one with --merge, --rebase, --squash, or --method <style>" >&2
      return 1
      ;;
  esac
}

# Pre-merge conditions from a live PR view, base requirements, and head producers.
# Sets FM_PR_MERGE_HEAD to the verified head on success. Returns 3, rather than
# the usual 1, when mergeable=UNKNOWN is the only failing condition, so the
# caller can retry a still-computing mergeability read instead of refusing.
github_verify_mergeable() {
  local json fields line red failed name covered missing unreported producers pending
  local total=0 named=0 refusals='' mergeable_refusal=''
  local state='' draft='' mergeable='' merge_state='' live_head='' base=''
  FM_PR_GITHUB_BEHIND=false
  FM_PR_GITHUB_CHECKS_PENDING=false
  FM_PR_GITHUB_CHECKS_FAILED=false
  FM_PR_GITHUB_OTHER_REFUSAL=false
  FM_PR_GITHUB_UNREPORTED=false
  FM_PR_GITHUB_LIVE_HEAD=

  if ! json=$(gh pr view "$URL" --json state,isDraft,mergeable,mergeStateStatus,headRefOid,baseRefName,statusCheckRollup 2>/dev/null) \
    || [ -z "$json" ]; then
    echo "error: could not read the GitHub pull request state before merging" >&2
    return 1
  fi
  if ! fields=$(printf '%s' "$json" | jq -r '
      if type == "object" then
        "state=" + ((.state // "") | tostring),
        "mergeable=" + ((.mergeable // "") | tostring),
        "merge_state=" + ((.mergeStateStatus // "") | tostring),
        "head=" + ((.headRefOid // "") | tostring),
        "base=" + ((.baseRefName // "") | tostring)
      else
        error("pull request payload is not an object")
      end' 2>/dev/null); then
    echo "error: could not read the GitHub pull request state before merging" >&2
    return 1
  fi
  while IFS= read -r line; do
    total=$((total + 1))
    case "$line" in
      state=*) state=${line#state=} ;;
      mergeable=*) mergeable=${line#mergeable=} ;;
      merge_state=*) merge_state=${line#merge_state=} ;;
      head=*) live_head=${line#head=} ;;
      base=*) base=${line#base=} ;;
      *) continue ;;
    esac
    named=$((named + 1))
  done <<FIELDS
$fields
FIELDS
  if [ "$named" -ne 5 ] || [ "$total" -ne 5 ] || [ -z "$base" ]; then
    echo "error: could not read the GitHub pull request state before merging" >&2
    return 1
  fi

  draft=$(fm_pr_json_draft_state "$json")
  if ! fm_pr_head_valid "$live_head"; then
    echo "error: could not read the GitHub pull request head commit before merging" >&2
    return 1
  fi
  FM_PR_GITHUB_LIVE_HEAD=$live_head
  [ "$merge_state" != BEHIND ] || FM_PR_GITHUB_BEHIND=true
  if ! red=$(github_checks_not_green "$json"); then
    echo "error: could not read the GitHub pull request state before merging" >&2
    return 1
  fi
  # Reuse current-run supersession when separating settled failures from waits.
  if ! failed=$(github_checks_not_green "$json" true); then
    echo "error: could not read the GitHub pull request checks before merging" >&2
    return 1
  fi
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    [ "${#ALLOW_RED[@]}" -eq 0 ] || [ "${ALLOW_RED[0]}" != "$name" ] || continue
    FM_PR_GITHUB_CHECKS_FAILED=true
  done <<EOF
$failed
EOF
  pending=$(printf '%s' "$json" | jq -r '.statusCheckRollup[] |
    if .__typename == "CheckRun" and .status != "COMPLETED" then .name // "(unnamed check)"
    elif .__typename == "StatusContext" and (.state == "PENDING" or .state == "EXPECTED") then .context // "(unnamed check)"
    else empty end' 2>/dev/null) || pending=''
  [ -z "$pending" ] || FM_PR_GITHUB_CHECKS_PENDING=true

  case "$state" in
    [oO][pP][eE][nN]) ;;
    *)
      FM_PR_GITHUB_OTHER_REFUSAL=true
      refusals="$refusals  - state is \"${state:-unreadable}\", not open
"
      ;;
  esac
  if [ "$draft" != false ]; then
    FM_PR_GITHUB_OTHER_REFUSAL=true
    refusals="$refusals  - the pull request is a draft
"
  fi
  if [ "$mergeable" != MERGEABLE ]; then
    mergeable_refusal="  - mergeable is \"${mergeable:-unreadable}\", not MERGEABLE
"
    [ "$mergeable" = UNKNOWN ] || FM_PR_GITHUB_OTHER_REFUSAL=true
  fi
  if [ "$merge_state" = DIRTY ]; then
    FM_PR_GITHUB_OTHER_REFUSAL=true
    refusals="$refusals  - mergeStateStatus is DIRTY (conflicts)
"
  fi

  uncovered=''
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    covered=0
    if [ "${#ALLOW_RED[@]}" -gt 0 ]; then
      for check in "${ALLOW_RED[@]}"; do
        [ "$check" = "$name" ] && covered=1
      done
    fi
    [ "$covered" -eq 1 ] || {
      refusals="$refusals  - check '$name' is not green
"
      uncovered="${uncovered:+$uncovered, }$name"
    }
  done <<EOF
$red
EOF

  unreported=''
  # A stack member's own base is the branch below it; GitHub applies the
  # trunk's merge requirements to the whole stack, so stack mode reads those.
  if ! github_read_required_contexts "${FM_PR_STACK_TRUNK:-$base}"; then
    FM_PR_GITHUB_OTHER_REFUSAL=true
    while IFS= read -r line; do
      refusals="$refusals  - $line, so a required check that has not reported cannot be ruled out
"
    done <<EOF
$FM_PR_GITHUB_REQUIRED_ERROR
EOF
  fi
  if ! github_read_listed_contexts "${FM_PR_STACK_TRUNK:-$base}"; then
    refusals="$refusals  - $FM_PR_LISTED_ERROR, so a listed check that has not reported cannot be ruled out
"
  fi
  if ! github_read_required_producers "$live_head"; then
    FM_PR_GITHUB_OTHER_REFUSAL=true
    refusals="$refusals  - required check producers at head $live_head could not be read
"
  fi
  producers=$FM_PR_GITHUB_PRODUCERS
  if ! missing=$(github_required_checks_missing "$json" "$FM_PR_GITHUB_REQUIRED" "$producers"); then
    FM_PR_GITHUB_OTHER_REFUSAL=true
    refusals="$refusals  - the GitHub pull request check rollup could not be read
"
  else
    while IFS= read -r name; do
      [ -n "$name" ] || continue
      [ "${#ALLOW_MISSING[@]}" -gt 0 ] && [ "${ALLOW_MISSING[0]}" = "$name" ] && continue
      refusals="$refusals  - required check '$name' has not reported at head $live_head
"
      FM_PR_GITHUB_UNREPORTED=true
      unreported="${unreported:+$unreported, }$name"
    done <<EOF
$missing
EOF
  fi

  note_expected_head "$live_head"
  if [ -n "$FM_PR_EXPECTED_HEAD_REFUSAL" ]; then
    FM_PR_GITHUB_OTHER_REFUSAL=true
    refusals="$refusals$FM_PR_EXPECTED_HEAD_REFUSAL
"
  fi

  if [ -n "$mergeable_refusal" ]; then
    if [ -z "$refusals" ] && [ "$mergeable" = UNKNOWN ]; then
      return 3
    fi
    refusals="$refusals$mergeable_refusal"
  fi

  if [ -n "$refusals" ]; then
    printf 'error: refusing to merge %s\n' "$URL" >&2
    printf '%s' "$refusals" >&2
    [ -z "$uncovered" ] || printf 'error: these checks are not green: %s\n' "$uncovered" >&2
    [ -z "$unreported" ] || printf 'error: these required checks have not reported: %s\n' "$unreported" >&2
    return 1
  fi
  printf 'verified: %s is open and mergeable, with every unwaived required check reported and every unwaived check green at head %s\n' \
    "$URL" "$live_head" >&2
  FM_PR_MERGE_HEAD=$live_head
  FM_PR_GITHUB_BASE=$base
}

# A dependent pull request stays based on its parent's head branch after the
# parent merges unless GitHub retargets it, and GitHub retargets only when that
# branch is deleted, which this merger refuses by default. Merging the child
# then reports success while its commits land on the dead parent branch. Refuse
# a base that no longer exists, or whose current tip is still the head of a
# merged or closed pull request (with no open one): a kept parent branch takes
# no further commits, while a trunk moves on after a release PR from it merges.
# One GraphQL read answers all of it; an unreadable answer refuses, because the
# base cannot be ruled out. An open parent stays allowed and --stack never
# reaches this check. The repository's default branch and the promotion head
# (PROMOTION_HEAD in bin/fm-pr-drain.py) are never dead, so neither a back-merge
# PR nor a just-merged promotion PR whose head is that branch refuses its PRs.
github_refuse_dead_base() {
  local fields line promotion base_exists='' tip='' more='' default='' dead='' open='' number state oid parent_base='' refusals=''
  promotion=$(python3 "$SCRIPT_DIR/fm-pr-drain.py" promotion-head 2>/dev/null) && [ -n "$promotion" ] || {
    echo "error: refusing to merge $URL: could not read the promotion head branch from bin/fm-pr-drain.py" >&2
    return 1
  }
  [ "$FM_PR_GITHUB_BASE" != "$promotion" ] || return 0
  # shellcheck disable=SC2016  # GraphQL variables are literal query syntax.
  if ! fields=$(gh api graphql \
    -f query='query($owner:String!,$repo:String!,$ref:String!,$head:String!){repository(owner:$owner,name:$repo){defaultBranchRef{name} ref(qualifiedName:$ref){target{oid}} pullRequests(headRefName:$head,states:[OPEN,MERGED,CLOSED],first:20){pageInfo{hasNextPage} nodes{number state baseRefName headRefOid headRepository{nameWithOwner}}}}}' \
    -f "owner=$PR_OWNER" -f "repo=$PR_REPO" -f "ref=refs/heads/$FM_PR_GITHUB_BASE" -f "head=$FM_PR_GITHUB_BASE" \
    --jq '.data.repository | "default=" + (.defaultBranchRef.name // ""), "ref=" + (if .ref == null then "no" else "yes" end), "tip=" + (.ref.target.oid // ""), "more=" + (.pullRequests.pageInfo.hasNextPage | tostring), (.pullRequests.nodes[] | "pr=" + (.number | tostring) + ":" + .state + ":" + .baseRefName + ":" + (.headRefOid // "") + ":" + (.headRepository.nameWithOwner // ""))' \
    2>/dev/null) || [ -z "$fields" ]; then
    echo "error: refusing to merge $URL: could not read whether its base branch $FM_PR_GITHUB_BASE is still live" >&2
    return 1
  fi
  while IFS= read -r line; do
    case "$line" in
      default=*) default=${line#default=} ;;
      ref=*) base_exists=${line#ref=} ;;
      tip=*) tip=${line#tip=} ;;
      more=*) more=${line#more=} ;;
      pr=*)
        number=${line#pr=}
        state=${number#*:}
        number=${number%%:*}
        # A fork can reuse the branch name; only this repository's PRs count.
        [ "${state##*:}" = "$PR_OWNER/$PR_REPO" ] || continue
        state=${state%:*}
        oid=${state##*:}
        state=${state%:*}
        case "$state" in
          OPEN:*) open=$number ;;
          MERGED:* | CLOSED:*)
            [ -n "$oid" ] && [ "$oid" = "$tip" ] || continue
            dead=${dead:-$number}
            [ -n "$parent_base" ] || parent_base=${state#*:}
            ;;
        esac
        ;;
    esac
  done <<FIELDS
$fields
FIELDS
  [ -z "$default" ] || [ "$default" != "$FM_PR_GITHUB_BASE" ] || return 0
  if [ -z "$default" ] || [ -z "$base_exists" ] || [ "$more" != false ] || { [ "$base_exists" != no ] && [ -z "$tip" ]; }; then
    echo "error: refusing to merge $URL: could not read whether its base branch $FM_PR_GITHUB_BASE is still live" >&2
    return 1
  fi
  [ -z "$open" ] || [ "$base_exists" = no ] || return 0
  if [ "$base_exists" = no ]; then
    refusals="base branch $FM_PR_GITHUB_BASE no longer exists on origin"
  elif [ -n "$dead" ]; then
    refusals="base branch $FM_PR_GITHUB_BASE is still at the head of pull request #$dead, which is not open"
  else
    return 0
  fi
  echo "error: refusing to merge $URL: $refusals, so the merge would land on a dead parent branch and never reach the trunk" >&2
  echo "error: retarget it first: gh pr edit ${URL##*/} --repo $PR_OWNER/$PR_REPO --base ${parent_base:-<parent-base-branch>}" >&2
  return 1
}

# mergeable reads UNKNOWN for a short while after a push or base-branch change
# while GitHub recomputes it; retry a bounded number of times, re-reading and
# re-checking every live condition on each attempt, rather than refusing a pull
# request that is simply still being computed. The delay is capped at 0-10
# seconds so the wait stays short under the lock.
github_mergeable_retry_delay() {
  local delay=${FM_PR_GITHUB_MERGEABLE_RETRY_DELAY:-3}
  case "$delay" in
    [0-9] | 10) ;;
    *) delay=3 ;;
  esac
  printf '%s\n' "$delay"
}

github_verify_mergeable_with_retry() {
  local mergeable_retry_delay mergeable_attempt=1 mergeable_status
  mergeable_retry_delay=$(github_mergeable_retry_delay)
  while :; do
    mergeable_status=0
    github_verify_mergeable || mergeable_status=$?
    if [ "$mergeable_status" -eq 0 ]; then
      return 0
    fi
    if [ "$mergeable_status" -ne 3 ] || [ "$mergeable_attempt" -ge 5 ]; then
      break
    fi
    sleep "$mergeable_retry_delay"
    mergeable_attempt=$((mergeable_attempt + 1))
  done
  if [ "$mergeable_status" -eq 3 ]; then
    printf 'error: mergeability for %s is still being computed by GitHub; retry shortly\n' "$URL" >&2
  fi
  return 1
}

github_update_behind_branch() {
  local old_head=$FM_PR_MERGE_HEAD new_head='' attempt_error status
  local poll deadline base_tip meta_lock recorded
  poll=$(github_mergeable_retry_delay)
  deadline=$((SECONDS + poll * 5))
  attempt_error=$(mktemp "${TMPDIR:-/tmp}/fm-pr-merge-update.XXXXXX") || return 1
  base_tip=$(gh api "repos/$PR_OWNER/$PR_REPO/branches/$(github_urlencode_path_segment "$FM_PR_GITHUB_BASE")" 2>/dev/null \
    | jq -r '.commit.sha // empty' 2>/dev/null) || base_tip=
  fm_pr_head_valid "$base_tip" || base_tip=
  if ! gh api --method PUT "repos/$PR_OWNER/$PR_REPO/pulls/$PR_NUMBER/update-branch" \
    -f "expected_head_sha=$old_head"; then
    rm -f "$attempt_error"
    return 1
  fi
  while :; do
    status=0
    github_verify_mergeable 2> "$attempt_error" || status=$?
    if [ -z "$FM_PR_GITHUB_LIVE_HEAD" ]; then
      cat "$attempt_error" >&2
      rm -f "$attempt_error"
      return 1
    fi
    if [ -z "$new_head" ] && [ "$FM_PR_GITHUB_LIVE_HEAD" != "$old_head" ]; then
      new_head=$FM_PR_GITHUB_LIVE_HEAD
      if ! record_pr_metadata || ! grep -qxF "pr_head=$new_head" "$META"; then
        echo "error: could not record the updated GitHub head $new_head" >&2
        rm -f "$attempt_error"
        return 1
      fi
      if [ -n "$base_tip" ]; then
        if ! meta_lock=$(fm_meta_lock_path "$META") || ! fm_lock_acquire_wait "$meta_lock"; then
          echo "error: could not record the branch update $new_head" >&2
          rm -f "$attempt_error"
          return 1
        fi
        recorded=true
        printf 'merge_update_branch=%s %s\n' "$new_head" "$base_tip" >> "$META" || recorded=false
        fm_lock_release "$meta_lock" || recorded=false
        if [ "$recorded" != true ]; then
          echo "error: could not record the branch update $new_head" >&2
          rm -f "$attempt_error"
          return 1
        fi
      fi
    fi
    if [ -n "$new_head" ] && [ "$FM_PR_GITHUB_LIVE_HEAD" != "$new_head" ]; then
      echo "error: the GitHub pull request head moved again after its branch update" >&2
      rm -f "$attempt_error"
      return 1
    fi
    if [ "$status" -ne 0 ] && [ "$status" -ne 3 ] && { [ "$FM_PR_GITHUB_CHECKS_FAILED" = true ] \
      || [ "$FM_PR_GITHUB_OTHER_REFUSAL" = true ] || {
      [ "$FM_PR_GITHUB_CHECKS_PENDING" != true ] \
      && [ "$FM_PR_GITHUB_UNREPORTED" != true ]; }; }; then
      cat "$attempt_error" >&2
      rm -f "$attempt_error"
      return 1
    fi
    if [ "$status" -eq 0 ] && [ -n "$new_head" ]; then
      if [ "$FM_PR_GITHUB_BEHIND" = false ]; then
        cat "$attempt_error" >&2
        rm -f "$attempt_error"
        return 0
      fi
      echo "error: the GitHub pull request head or base moved again after its branch update" >&2
      rm -f "$attempt_error"
      return 1
    fi
    if [ "$SECONDS" -ge "$deadline" ]; then
      cat "$attempt_error" >&2
      if [ -z "$new_head" ]; then
        echo "error: $URL was updated but its new head is not visible yet; run the merge again once its checks pass" >&2
      else
        echo "error: $URL was updated to $new_head but its checks are not ready; run the merge again once its checks pass" >&2
      fi
      rm -f "$attempt_error"
      return 1
    fi
    sleep "$poll"
  done
}

# Read one live GitHub pull request view after gh returns. The selected
# fields distinguish a landed pull request from a merge-queue entry and retain
# the concrete state needed for a refusal. gh supplies the complete queue-aware
# view; if that post-merge read becomes unavailable, gh-axi is the degradation
# path that can prove only a landed merge. gh remains a pre-merge prerequisite.
FM_PR_GITHUB_STATE=
FM_PR_GITHUB_MERGED=
FM_PR_GITHUB_QUEUED=
FM_PR_GITHUB_BASE=
FM_PR_GITHUB_QUEUE_OBSERVED=false
github_read_outcome_with_gh() {
  local fields line
  local total=0 named=0
  local state='' merged='' queued='' base=''

  # shellcheck disable=SC2016  # GraphQL variables are literal query syntax.
  if ! fields=$(gh api graphql \
    -f query='query($owner:String!,$repo:String!,$number:Int!){repository(owner:$owner,name:$repo){pullRequest(number:$number){state merged isInMergeQueue baseRefName}}}' \
    -F "owner=$PR_OWNER" -F "repo=$PR_REPO" -F "number=$PR_NUMBER" \
    --jq '.data.repository.pullRequest | "state=" + (.state // ""), "merged=" + (.merged | tostring), "queued=" + (.isInMergeQueue | tostring), "base=" + (.baseRefName // "")' \
    2>/dev/null) || [ -z "$fields" ]; then
    return 1
  fi
  while IFS= read -r line; do
    total=$((total + 1))
    case "$line" in
      state=*) state=${line#state=} ;;
      merged=*) merged=${line#merged=} ;;
      queued=*) queued=${line#queued=} ;;
      base=*) base=${line#base=} ;;
      *) continue ;;
    esac
    named=$((named + 1))
  done <<FIELDS
$fields
FIELDS
  if [ "$named" -ne 4 ] || [ "$total" -ne 4 ] || [ -z "$state" ] \
    || { [ "$merged" != true ] && [ "$merged" != false ]; } \
    || { [ "$queued" != true ] && [ "$queued" != false ]; } \
    || [ -z "$base" ]; then
    return 1
  fi

  FM_PR_GITHUB_STATE=$state
  FM_PR_GITHUB_MERGED=$merged
  FM_PR_GITHUB_QUEUED=$queued
  FM_PR_GITHUB_BASE=$base
  FM_PR_GITHUB_QUEUE_OBSERVED=true
}

github_read_outcome_with_gh_axi() {
  local output state
  if ! output=$(gh-axi pr view "$PR_NUMBER" --repo "$PR_OWNER/$PR_REPO" 2>/dev/null); then
    return 1
  fi
  if ! state=$(printf '%s\n' "$output" | awk '
    $1 == "state:" { count++; value=$2 }
    END { if (count == 1 && value != "") print value; else exit 1 }
  '); then
    return 1
  fi
  case "$state" in
    merged)
      FM_PR_GITHUB_STATE=MERGED
      FM_PR_GITHUB_MERGED=true
      FM_PR_GITHUB_QUEUED=false
      ;;
    *)
      FM_PR_GITHUB_STATE=$state
      FM_PR_GITHUB_MERGED=false
      FM_PR_GITHUB_QUEUED=unknown
      ;;
  esac
  FM_PR_GITHUB_BASE=
  FM_PR_GITHUB_QUEUE_OBSERVED=false
}

github_read_outcome() {
  if ! command -v gh >/dev/null 2>&1; then
    if github_read_outcome_with_gh_axi && [ "$FM_PR_GITHUB_MERGED" = true ]; then
      return 0
    fi
    echo "error: could not read the GitHub pull request outcome after the merge attempt; PR metadata and merge poll remain recorded" >&2
    return 1
  fi
  # Only a failed gh read falls back. A gh read that completes and reports the
  # pull request as neither merged nor queued is a concrete outcome, not a
  # missing one, so it keeps its own refusal. The gh-axi view cannot observe the
  # merge queue, so it can only turn this into a proved merge or into a refusal.
  github_read_outcome_with_gh && return 0
  if github_read_outcome_with_gh_axi && [ "$FM_PR_GITHUB_MERGED" = true ]; then
    return 0
  fi
  echo "error: could not read the GitHub pull request outcome after the merge attempt: the gh read failed and the gh-axi view could not prove the outcome either; PR metadata and merge poll remain recorded" >&2
  return 1
}

# Read the effective merge-queue method for the observed base branch. The four
# situations the refusal has to keep apart - no queue rule, a rules response
# that could not be read, several rules that disagree, and a rule whose method
# this script does not recognise - are reported as a status rather than folded
# into one failure, because each one means something different to the operator.
FM_PR_GITHUB_QUEUE_METHOD=
FM_PR_GITHUB_QUEUE_METHODS=
FM_PR_GITHUB_QUEUE_STATUS=unreadable
github_read_queue_method() {
  local methods line candidate method='' count=0 branch_path
  local unrecognised=false conflicting=false api_err api_err_text
  FM_PR_GITHUB_QUEUE_METHOD=
  FM_PR_GITHUB_QUEUE_METHODS=
  FM_PR_GITHUB_QUEUE_STATUS=unreadable
  command -v gh >/dev/null 2>&1 || return 0
  [ -n "$FM_PR_GITHUB_BASE" ] || return 0
  branch_path=$(github_urlencode_path_segment "$FM_PR_GITHUB_BASE")
  api_err=$(mktemp "${TMPDIR:-/tmp}/fm-pr-merge-queue-rules.XXXXXX") || return 0
  if ! methods=$(gh api \
    --paginate "repos/$PR_OWNER/$PR_REPO/rules/branches/$branch_path" \
    --jq '.[] | select(.type == "merge_queue") | "merge_method=" + (.parameters.merge_method // "")' \
    2>"$api_err"); then
    api_err_text=$(cat "$api_err" 2>/dev/null)
    rm -f "$api_err"
    # A repository that cannot have branch rules cannot have a merge_queue
    # rule either, so that specific refusal resolves to no queue rather than
    # the generic unreadable status.
    if github_branch_rules_unavailable_on_plan "$api_err_text"; then
      FM_PR_GITHUB_QUEUE_STATUS=none
    fi
    return 0
  fi
  rm -f "$api_err"
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    case "$line" in
      merge_method=*) candidate=${line#merge_method=} ;;
      *) return 0 ;;
    esac
    count=$((count + 1))
    case "$candidate" in
      MERGE|SQUASH|REBASE) ;;
      *) unrecognised=true ;;
    esac
    if [ -z "$FM_PR_GITHUB_QUEUE_METHODS" ] && [ "$count" -eq 1 ]; then
      FM_PR_GITHUB_QUEUE_METHODS=$candidate
    else
      case ",$FM_PR_GITHUB_QUEUE_METHODS," in
        *",$candidate,"*) ;;
        *)
          FM_PR_GITHUB_QUEUE_METHODS="$FM_PR_GITHUB_QUEUE_METHODS,$candidate"
          conflicting=true
          ;;
      esac
    fi
    method=$candidate
  done <<METHODS
$methods
METHODS
  if [ "$count" -eq 0 ]; then
    FM_PR_GITHUB_QUEUE_STATUS=none
  elif [ "$conflicting" = true ]; then
    FM_PR_GITHUB_QUEUE_STATUS=conflicting
  elif [ "$unrecognised" = true ]; then
    FM_PR_GITHUB_QUEUE_STATUS=unrecognised
  else
    FM_PR_GITHUB_QUEUE_STATUS=single
    FM_PR_GITHUB_QUEUE_METHOD=$method
  fi
}

record_pr_metadata() {
  if ! FM_PR_CHECK_MERGE=1 "$SCRIPT_DIR/fm-pr-check.sh" "$ID" "$URL"; then
    return 1
  fi
  grep -qxF "pr=$URL" "$META" || {
    echo "error: PR metadata recording failed" >&2
    return 1
  }
}

require_released_captain_hold() {
  local hold_status=0
  FM_HOME="$FM_HOME" FM_STATE_OVERRIDE="$STATE" \
    "$SCRIPT_DIR/fm-captain-hold.sh" open "$ID" --distinguish-absent || hold_status=$?
  case "$hold_status" in
    0)
      echo "error: task $ID is still held for the captain; release it before merging" >&2
      return 1
      ;;
    1|3) return 0 ;;
    *)
      echo "error: could not determine whether task $ID is still held for the captain; refusing to merge" >&2
      return 1
      ;;
  esac
}

# Records state/<id>.merge-handoff as "<url> <head>", the file bin/fm-pr-check.sh
# writes for a handoff to the project's merger, for a PR that an admission route
# hands to another home. A failed write only leaves the task counted, so it warns.
record_routed_handoff() {  # <verified-head>
  local record="$STATE/$ID.merge-handoff" tmp
  [ -f "$STATE/$ID.meta" ] && [ ! -L "$STATE/$ID.meta" ] && [ ! -L "$record" ] || return 0
  tmp=$(mktemp "$STATE/.fm-merge-handoff.XXXXXX") && printf '%s %s\n' "$URL" "$1" > "$tmp" && mv -f -- "$tmp" "$record" \
    || echo "warning: the routed handoff of $URL could not be recorded, so an office keeps counting task $ID" >&2
}

# An office's yolo-off merge word, bound to this PR and <verified-head>.
require_office_merge_answer() {  # <verified-head>
  local head=$1 call="$ID-merge-$PR_NUMBER" title="Merge $URL at $1" suffix rc=0 row shown_title
  [ "$OFFICE_MERGE_NEEDS_WORD" = true ] || return 0
  captain_merge_call_answered "$call" "$title" merge || rc=$?
  [ "$rc" -eq 1 ] || return "$rc"
  echo "error: PR merge refused: office $FM_OFFICE_ID needs the captain's recorded word to merge $URL at $head. Hold the merge for the captain, then record the captain's exact words:" >&2
  for suffix in '' -2 -3 -4 -5 -6 -7 -8 -9; do
    rc=0
    FM_HOME="$FM_HOME" FM_STATE_OVERRIDE="$STATE" \
      "$SCRIPT_DIR/fm-captain-hold.sh" open "$call$suffix" --distinguish-absent >/dev/null 2>&1 || rc=$?
    case "$rc" in
      0)
        # A hold for a different head keeps its title and occupies this ID.
        # shellcheck source=bin/fm-tasks-axi-lib.sh
        . "$SCRIPT_DIR/fm-tasks-axi-lib.sh"
        if ! row=$(fm_backlog_row_show "${FM_DATA_OVERRIDE:-$FM_HOME/data}" "$call$suffix" --full); then
          echo "error: PR merge refused: could not read the title of merge call $call$suffix" >&2
          return 1
        fi
        shown_title=$(printf '%s\n' "$row" | sed -n 's/^  title: //p' | head -n 1)
        case "$shown_title" in
          "$title" | \""$title"\") ;;
          '')
            echo "error: PR merge refused: merge call $call$suffix has no readable title" >&2
            return 1
            ;;
          *) continue ;;
        esac
        ;;
      3) ;;
      1) continue ;;
      *)
        echo "error: PR merge refused: whether merge call $call$suffix is closed could not be read" >&2
        return 1
        ;;
    esac
    print_captain_merge_call "$call$suffix" "$title" "$URL at $head needs the captain's word before it merges"
    return 1
  done
  echo "error: PR merge refused: merge calls $call to $call-9 have no available ID to hold for $URL at $head" >&2
  return 1
}

# The admission check for the selected pull request, bound to <verified-head>:
# the header owns the contract. Reads the changed files, then the head again,
# so the list is the verified head's.
require_admission_answers() {  # <verified-head>
  local head=$1 paths files listed pull live_head changed class flagged missing='' routed='' rc call home
  [ -n "$MERGE_ADMISSION" ] || return 0
  paths=$(mktemp "${TMPDIR:-/tmp}/fm-pr-merge-admission.XXXXXX") || return 1
  # --paginate prints one JSON array per page; jq reads them as one stream.
  # A path with a line break would reach the classifier as two paths, so it
  # refuses rather than being split.
  if ! files=$(gh api --paginate "repos/$PR_OWNER/$PR_REPO/pulls/$PR_NUMBER/files?per_page=100" 2>/dev/null) \
    || ! printf '%s' "$files" \
      | jq -r '.[] | .filename, (.previous_filename // empty)
          | if test("[\n\r]") then error("line break") else . end' > "$paths" 2>/dev/null \
    || ! listed=$(printf '%s' "$files" | jq -s '[.[][]] | length' 2>/dev/null) \
    || ! pull=$(gh api "repos/$PR_OWNER/$PR_REPO/pulls/$PR_NUMBER" 2>/dev/null \
      | jq -r '"\(.head.sha) \(.changed_files)"' 2>/dev/null); then
    rm -f "$paths"
    echo "error: PR merge refused: the changed files of $URL could not be read for its admission check" >&2
    return 1
  fi
  read -r live_head changed <<< "$pull"
  if [ "$live_head" != "$head" ]; then
    rm -f "$paths"
    echo "error: PR merge refused: $URL moved from $head to $live_head while its changed files were read for the admission check" >&2
    return 1
  fi
  if [ "$changed" != "$listed" ]; then
    rm -f "$paths"
    echo "error: PR merge refused: GitHub listed $listed of the $changed changed files in $URL, so its admission check cannot see every change" >&2
    return 1
  fi
  if ! fm_admission_classify "$MERGE_PROJECT" "$paths"; then
    rm -f "$paths"
    echo "error: PR merge refused: $FM_ADMISSION_ERROR" >&2
    return 1
  fi
  rm -f "$paths"
  flagged=$FM_ADMISSION_FLAGGED
  while IFS= read -r class; do
    [ -n "$class" ] || continue
    home=$(fm_admission_route "$class")
    if [ -n "$home" ]; then
      routed="$routed $class:$home"
      continue
    fi
    rc=0
    call="$ID-admit-$PR_NUMBER-$class"
    captain_merge_call_answered "$call" "Admit $URL: $class" admission || rc=$?
    case "$rc" in
      0) ;;
      1) missing="$missing $class" ;;
      *) return 1 ;;
    esac
  done <<< "$flagged"
  [ -n "$missing" ] || [ -n "$routed" ] || return 0
  if [ -n "$routed" ]; then
    # One PR has one merger, and the handoff key merge-handoff-<pr> is what
    # bin/fm-decision-sweep.sh settles once the PR merges.
    home=$(tr ' ' '\n' <<< "${routed# }" | sed 's/^[^:]*://' | LC_ALL=C sort -u)
    class=$(tr ' ' '\n' <<< "${routed# }" | sed 's/:.*//' | tr '\n' ' ')
    class=${class% }
    if [ "$home" != "${home%%$'\n'*}" ]; then
      echo "error: PR merge refused: $URL changes $class, which its admission config hands to more than one home ($(printf '%s' "$home" | tr '\n' ' ')); one PR has one merger" >&2
    elif [ "$home" = "$MERGE_SELF" ]; then
      echo "error: PR merge refused: $URL changes $class, which its admission config hands to home $home, and this home is $home; a routed class is never merged by this script" >&2
    else
      echo "error: PR merge refused: $URL changes $class, which is never merged from this home; hand the PR to home $home, which merges it only after a fresh reviewer who did not write it records on the PR that it loosens no check:" >&2
      print_merge_handoff "$home" \
        "$(status_stamp_line "$(fm_merge_handoff_line "$home" "$URL" " once a fresh reviewer who did not write it records on the PR that its $class change loosens no check; a change that loosens one goes to the captain")")"
      # The PR now has another home's merger, so record it where bin/fm-pr-check.sh records a handoff:
      # an office then stops counting this task under wip (fm_office_task_landing).
      record_routed_handoff "$head"
    fi
  fi
  [ -n "$missing" ] || return 1
  echo "error: PR merge refused: $URL changes${missing}, which need the captain's recorded word for this PR before merging; hold each class for the captain, then record the captain's exact words:" >&2
  for class in $missing; do
    print_captain_merge_call "$ID-admit-$PR_NUMBER-$class" "Admit $URL: $class" \
      "$URL changes $class, which needs the captain's word before it merges"
  done
  if [ -n "$FM_OFFICE_ID" ]; then
    # An office never admits these classes itself; the main home merges the PR
    # through the same guards once it adopts the PR (bin/fm-pr-adopt.sh).
    echo "after the captain's word, the main home merges it through every guard and starts the post-merge home update, from the main home's own checkout:" >&2
    printf 'bin/fm-pr-adopt.sh %q %q --mode no-mistakes --yolo on\n' "adopt-$PR_NUMBER" "$URL" >&2
    printf 'bin/fm-pr-merge.sh %q %q\n' "adopt-$PR_NUMBER" "$URL" >&2
  fi
  return 1
}

FM_PR_MERGE_AUTHORITY=
# The authority read. bin/fm-merge-authority-lib.sh owns what the away-posture
# record's presence means; this function owns what a merge run may do about it,
# so the answer the merge poll later tags its ledger row with is the same answer
# resolved here. An unreadable record refuses rather than being skipped.
resolve_merge_authority() {
  FM_PR_MERGE_AUTHORITY=
  if fm_merge_authority_resolve "$FM_HOME" "$STATE" "$META" "$ID"; then
    FM_PR_MERGE_AUTHORITY=$FM_MERGE_AUTHORITY
    return 0
  fi
  echo "error: PR merge refused - the away-posture record could not be read; nothing was merged" >&2
  return 1
}

# Take the away record's own lock (bin/fm-afk-contract.sh owns it) so that
# record cannot be published, replaced, or archived between the authority read
# below and the forge command that acts on it. Refuses without the lock: a merge
# on authority nothing is holding still is exactly what this closes. This is the
# only path that holds both the per-task control lock and the away-record lock,
# and it always takes them in that order; the away-record side takes only its own
# lock, so the pair cannot deadlock.
hold_away_record_for_merge() {
  fm_afk_contract_lock_hold "$STATE" && return 0
  echo "error: PR merge refused - the away-posture record could not be locked for the merge; nothing was merged" >&2
  return 1
}

require_current_away_authority() {
  FM_PR_AWAY_POSTURE=false
  if fm_afk_contract_away_present "$STATE"; then
    FM_PR_AWAY_POSTURE=true
    if [ "$PROVIDER" = github ] && [ "$FM_PR_GITHUB_AUTO_REQUESTED" = true ]; then
      echo "error: --auto is attended-only; while the away-posture record exists only a synchronous merge may run under its authority lock" >&2
      return 2
    fi
    if [ "$PROVIDER" = gitlab ] \
      && { [ "$FM_PR_GITLAB_ASYNC_REQUESTED" = true ] || [ "$FM_PR_GITLAB_ASYNC_CONFIGURED" = true ]; }; then
      echo "error: GitLab auto-merge is attended-only; while the away-posture record exists only an immediate merge may run under its authority lock" >&2
      return 2
    fi
  fi
  fm_lease_forbid_branch "PR merge (fm-pr-merge)" --away-relocated
  resolve_merge_authority || return 1
  if [ "$FM_PR_AWAY_POSTURE" = true ] && [ "${#ALLOW_RED[@]}" -gt 0 ]; then
    echo "error: --allow-red is attended-only; while the away-posture record exists the green check is absolute" >&2
    return 2
  fi
  if [ "$FM_PR_AWAY_POSTURE" = true ] && [ "${#ALLOW_MISSING[@]}" -gt 0 ]; then
    echo "error: --allow-missing is attended-only; while the away-posture record exists every required check must report" >&2
    return 2
  fi
  if [ "$FM_PR_AWAY_POSTURE" = true ] && [ -n "$ALLOW_FLATTEN" ]; then
    echo "error: --allow-flatten is attended-only; while the away-posture record exists a squash or rebase of merge commits is refused" >&2
    return 2
  fi
  if [ "$FM_PR_AWAY_POSTURE" = true ] && [ "$ALLOW_NO_PIPELINE" = true ]; then
    echo "error: --allow-no-pipeline is attended-only; while the away-posture record exists a GitLab merge requires a successful head pipeline" >&2
    return 2
  fi
}

FM_PR_FLATTEN_RECORD=
persist_accepted_merge_authority() {
  local status=0
  MERGE_META_LOCK=$(fm_meta_lock_path "$META") || return 1
  fm_lock_acquire_wait "$MERGE_META_LOCK" || return 1
  fm_merge_authority_persist "$STATE" "$ID" "$META" \
    "$PROVIDER" "$PR_HOST" "$PR_PATH" "$PR_NUMBER" "$FM_PR_MERGE_AUTHORITY" \
    || status=1
  if [ "$status" -eq 0 ] && [ -n "$FM_PR_FLATTEN_RECORD" ]; then
    printf 'merge_flatten_override=%s\n' "$FM_PR_FLATTEN_RECORD" >> "$META" || status=1
  fi
  fm_lock_release "$MERGE_META_LOCK" || status=1
  MERGE_META_LOCK=
  if [ "$status" -eq 0 ]; then
    return 0
  fi
  printf 'actionable: the forge accepted the merge request for %s but its merge authority could not be persisted; the merge poll remains armed\n' \
    "$URL" >&2
  return 1
}

# While away, a merge proceeds only when the base branch's rules prove no
# merge queue, because a queued merge can land after its away authority
# lapses with the record's archive. A repository whose
# plan does not expose branch rules at all (GitHub's "Upgrade to GitHub Pro or
# make this repository public" 403) proves that on its own, since such a
# repository cannot have a merge_queue rule either; see
# github_read_queue_method, which resolves that specific 403 to status=none.
# Every other failure to read the queue state (auth, rate limit, network, a
# 404, or an unrelated 403) stays unreadable and refuses the merge. The merge
# stays synchronous (--auto is refused earlier) and every other gate still
# applies.
refuse_github_queue_while_away() {
  [ "$FM_PR_AWAY_POSTURE" = true ] || return 0
  # Accepted confused-agent-grade limitation, as in bin/fm-lease-lib.sh, not an
  # oversight: a queue rule or PR base change after this preflight can still
  # enqueue the merge, which can land after its away authority lapses.
  github_read_queue_method
  [ "$FM_PR_GITHUB_QUEUE_STATUS" = none ] && return 0
  echo "error: GitHub merge refused while away because the base branch's merge-queue state does not prove an immediate merge; nothing was handed to the forge" >&2
  return 2
}

require_recorded_pr_identity() {
  local existing
  existing=$(grep '^pr=' "$META" | tail -1 | cut -d= -f2- || true)
  [ -n "$existing" ] || return 0
  [ "$existing" = "$URL" ] && return 0
  # Parsed in a subshell so FM_PR_* stays the new URL's identity for every
  # caller after this gate; only the already-notified verdict escapes.
  if ( fm_pr_url_parse "$existing" \
    && fm_pr_poll_merge_already_notified "$STATE" "$ID" \
      "$FM_PR_PROVIDER" "$FM_PR_HOST" "$FM_PR_PATH" "$FM_PR_NUMBER" ); then
    return 0
  fi
  echo "error: task $ID is bound to $existing, not $URL" >&2
  return 1
}

FM_PR_GITHUB_MERGE_ACCEPTED=false
FM_PR_GITHUB_CALLER_METHOD=

# The single gate every statement about what the forge accepted, armed, or
# reported has to pass. A merge command that failed accepted nothing, so no
# such statement may be made on its path, and routing them all through one
# predicate keeps a later one from being written without the gate.
github_merge_command_succeeded() {
  [ "$FM_PR_GITHUB_MERGE_ACCEPTED" = true ]
}

github_report_forge_output() {
  local output=$1 line
  github_merge_command_succeeded || return 0
  [ -n "$output" ] || return 0
  echo "error: the merge command's own output follows, quoted; it is the forge CLI's report, not this script's verdict:" >&2
  while IFS= read -r line; do
    printf 'error: > %s\n' "$line" >&2
  done <<OUTPUT
$output
OUTPUT
}

github_state_is_open() {
  case "$FM_PR_GITHUB_STATE" in
    [oO][pP][eE][nN]) return 0 ;;
    *) return 1 ;;
  esac
}

# Whether the caller's own named method is the one the queue is configured for,
# compared without regard to the spelling either side happens to use.
github_caller_method_is() {
  case "$FM_PR_GITHUB_CALLER_METHOD" in
    [mM][eE][rR][gG][eE]) [ "$1" = merge ] ;;
    [sS][qQ][uU][aA][sS][hH]) [ "$1" = squash ] ;;
    [rR][eE][bB][aA][sS][eE]) [ "$1" = rebase ] ;;
    *) return 1 ;;
  esac
}

github_report_queue_rules() {
  local queue_method methods_display
  if [ "$FM_PR_AWAY_POSTURE" = true ]; then
    printf 'error: the direct merge did not land while the away-posture record exists; merge-queue retry flags are unavailable because a queued merge would outlive its authority\n' >&2
    return 0
  fi
  github_read_queue_method
  case "$FM_PR_GITHUB_QUEUE_STATUS" in
    single)
      case "$FM_PR_GITHUB_QUEUE_METHOD" in
        MERGE) queue_method=merge ;;
        SQUASH) queue_method=squash ;;
        REBASE) queue_method=rebase ;;
      esac
      if github_merge_command_succeeded \
        && [ "$FM_PR_GITHUB_AUTO_REQUESTED" = true ] \
        && github_caller_method_is "$queue_method"; then
        printf 'error: this run refuses even though the request for %s was accepted with the exact flags base branch %s requires (--auto --%s): the pull request has still not entered the merge queue, so no landed or queued outcome is proven; re-check the pull request'"'"'s merge queue state before retrying\n' \
          "$URL" "$FM_PR_GITHUB_BASE" "$queue_method" >&2
      else
        printf 'error: base branch %s requires the merge queue; retry with: %s %s %s --attended-override -- --auto --%s\n' \
          "$FM_PR_GITHUB_BASE" "$0" "$ID" "$URL" "$queue_method" >&2
      fi
      ;;
    conflicting)
      printf 'error: base branch %s has conflicting merge queue methods (%s); exact retry flags are ambiguous\n' \
        "$FM_PR_GITHUB_BASE" "${FM_PR_GITHUB_QUEUE_METHODS//,/, }" >&2
      ;;
    unrecognised)
      methods_display=${FM_PR_GITHUB_QUEUE_METHODS//,/, }
      [ -n "$methods_display" ] || methods_display='<none reported>'
      printf 'error: base branch %s requires the merge queue, but its configured merge method (%s) is not one this script recognises, so exact retry flags cannot be named\n' \
        "$FM_PR_GITHUB_BASE" "$methods_display" >&2
      ;;
    unreadable)
      printf 'error: the branch rules for base branch %s could not be read, so a merge queue requirement can be neither confirmed nor ruled out here\n' \
        "${FM_PR_GITHUB_BASE:-<unknown>}" >&2
      ;;
  esac
}

github_report_unmerged_outcome() {
  printf 'error: GitHub merge outcome was not successful: state=%s, merged=%s, isInMergeQueue=%s\n' \
    "$FM_PR_GITHUB_STATE" "$FM_PR_GITHUB_MERGED" "$FM_PR_GITHUB_QUEUED" >&2
  if ! github_state_is_open || [ "$FM_PR_GITHUB_MERGED" != false ] \
    || [ "$FM_PR_GITHUB_QUEUED" = true ]; then
    return 0
  fi
  if [ "$FM_PR_GITHUB_AUTO_REQUESTED" = true ]; then
    if github_merge_command_succeeded; then
      printf 'error: auto-merge was requested and armed for %s, but nothing is merged or in the merge queue yet, so this run refuses instead of reporting an unproved merge\n' \
        "$URL" >&2
    else
      printf 'error: auto-merge was requested for %s, but the merge command itself failed, so nothing was enabled, merged or queued\n' \
        "$URL" >&2
    fi
  fi
  if [ "$FM_PR_GITHUB_QUEUE_OBSERVED" != true ]; then
    if [ "$FM_PR_AWAY_POSTURE" = true ]; then
      printf 'error: the synchronous merge did not land while the away-posture record exists; no asynchronous merge or queue retry is available under away authority\n' >&2
    else
      printf 'error: the merge queue could not be observed for %s because the queue-aware read was unavailable, so a pull request already in the merge queue cannot be told apart from one that never entered it; re-check the pull request'"'"'s merge queue state before retrying\n' \
        "$URL" >&2
    fi
    return 0
  fi
  github_report_queue_rules
}

gitlab_confirm_merged() {
  local json state
  if ! json=$(GITLAB_HOST="$FM_PR_HOST" glab mr view "$PR_NUMBER" \
    -R "$PROJECT_URL" -F json 2>/dev/null) || [ -z "$json" ]; then
    printf 'actionable: GitLab accepted the merge request for %s but its landed state could not be confirmed; the merge poll remains armed\n' \
      "$URL" >&2
    return 2
  fi
  if ! state=$(printf '%s' "$json" | jq -r \
    'if type == "object" and (.state | type == "string") then .state else error("invalid state") end' \
    2>/dev/null); then
    printf 'actionable: GitLab accepted the merge request for %s but its landed state could not be confirmed; the merge poll remains armed\n' \
      "$URL" >&2
    return 2
  fi
  [ "$state" = merged ]
}

# Stack mode. bin/fm-pr-merge.sh's header owns the contract; these functions
# reuse the single-merge gates and recorders by pointing the per-task globals at
# one constituent task and pull request at a time. Entry 0 is the top.
STACK_RECORDED_HEADS=()
STACK_HEAD_REFS=()
STACK_BASES=()
STACK_AUTHORITIES=()
STACK_PROVEN=()

stack_select() {
  ID=${STACK_IDS[$1]}
  META="$STATE/$ID.meta"
  fm_pr_url_parse "${STACK_URLS[$1]}" || return 1
  URL=$FM_PR_URL
  PR_NUMBER=$FM_PR_NUMBER
}

stack_gh_api() {
  gh api -H "X-GitHub-Api-Version: $FM_PR_STACK_API_VERSION" "$@"
}

stack_numbers() {
  local i=0
  while [ "$i" -lt "${#STACK_URLS[@]}" ]; do
    printf '%s\n' "${STACK_URLS[$i]##*/}"
    i=$((i + 1))
  done
}

# Each constituent task must already have recorded this pull request and its
# head. Read before anything here re-records them, so a later live head that
# differs proves the pull request changed after it was recorded.
stack_read_recorded_heads() {
  local i=0 recorded_url head refusals=''
  while [ "$i" -lt "${#STACK_IDS[@]}" ]; do
    stack_select "$i" || return 1
    recorded_url=$(grep '^pr=' "$META" | tail -1 | cut -d= -f2- || true)
    head=$(grep '^pr_head=' "$META" | tail -1 | cut -d= -f2- || true)
    if [ "$recorded_url" != "$URL" ]; then
      refusals="$refusals  - task $ID has not recorded $URL as its pull request
"
    elif ! fm_pr_head_valid "$head"; then
      refusals="$refusals  - task $ID has no recorded head for $URL
"
    fi
    STACK_RECORDED_HEADS[i]=$head
    i=$((i + 1))
  done
  if [ -n "$refusals" ]; then
    printf 'error: refusing to merge the stack topped by %s\n' "${STACK_URLS[0]}" >&2
    printf '%s' "$refusals" >&2
    return 1
  fi
}

# The live stack must be the one this merge names, and every member open.
stack_read_live() {
  local json count stack expected live refusals='' number state draft merged head_ref i
  if ! json=$(stack_gh_api "repos/$PR_OWNER/$PR_REPO/stacks?pull_request=${STACK_URLS[0]##*/}" 2>/dev/null) \
    || [ -z "$json" ] \
    || ! count=$(printf '%s' "$json" | jq -r 'if type == "array" then length else error("unreadable") end' 2>/dev/null); then
    echo "error: could not read the GitHub stack for ${STACK_URLS[0]} before merging" >&2
    return 1
  fi
  if [ "$count" -eq 0 ]; then
    echo "error: refusing to merge: ${STACK_URLS[0]} is not in a GitHub stack" >&2
    return 1
  fi
  if [ "$count" -ne 1 ] || ! stack=$(printf '%s' "$json" | jq -c '
      .[0]
      | if type == "object" and (.open | type) == "boolean"
           and (.base.ref | type) == "string" and (.base.ref | length) > 0
           and (.pull_requests | type) == "array"
        then {
          open,
          trunk: .base.ref,
          prs: [ .pull_requests[]
            | if type == "object" and (.number | type) == "number"
                 and (.state | type) == "string" and (.draft | type) == "boolean"
                 and (.head.ref | type) == "string" and (.head.ref | length) > 0
              then {number, state, draft, merged: (.merged_at != null), head_ref: .head.ref}
              else error("invalid stack member") end ]
        }
        else error("unreadable stack") end' 2>/dev/null); then
    echo "error: could not read the GitHub stack for ${STACK_URLS[0]} before merging" >&2
    return 1
  fi

  FM_PR_STACK_TRUNK=$(printf '%s' "$stack" | jq -r '.trunk')
  printf '%s' "$stack" | jq -e '.open == true' >/dev/null \
    || refusals="$refusals  - the stack is not open
"
  expected=$(stack_numbers | jq -sc 'sort')
  live=$(printf '%s' "$stack" | jq -c '[.prs[].number] | sort')
  [ "$expected" = "$live" ] \
    || refusals="$refusals  - the live stack holds pull requests $live, but this merge names $expected
"
  while read -r number state draft merged head_ref; do
    [ -n "$number" ] || continue
    case "$state" in
      [oO][pP][eE][nN]) ;;
      *) refusals="$refusals  - stack pull request #$number is $state, not open
" ;;
    esac
    [ "$draft" = false ] \
      || refusals="$refusals  - stack pull request #$number is a draft
"
    [ "$merged" = false ] \
      || refusals="$refusals  - stack pull request #$number is already merged
"
    i=0
    while [ "$i" -lt "${#STACK_URLS[@]}" ]; do
      [ "${STACK_URLS[$i]##*/}" != "$number" ] || STACK_HEAD_REFS[i]=$head_ref
      i=$((i + 1))
    done
  done <<MEMBERS
$(printf '%s' "$stack" | jq -r '.prs[] | "\(.number) \(.state) \(.draft) \(.merged) \(.head_ref)"')
MEMBERS

  if [ -n "$refusals" ]; then
    printf 'error: refusing to merge the stack topped by %s\n' "${STACK_URLS[0]}" >&2
    printf '%s' "$refusals" >&2
    return 1
  fi
}

# Every member passes the single-merge verification, required checks read from
# the trunk, and its live head still equals its recorded head; the top's live
# head is the gated head. Every member is checked before refusing.
stack_verify_members() {
  local i=0 failed=0
  while [ "$i" -lt "${#STACK_IDS[@]}" ]; do
    stack_select "$i" || return 1
    if ! github_verify_mergeable_with_retry; then
      failed=1
    elif [ "$FM_PR_MERGE_HEAD" != "${STACK_RECORDED_HEADS[$i]}" ]; then
      printf 'error: refusing to merge the stack: %s moved to %s after task %s recorded head %s\n' \
        "$URL" "$FM_PR_MERGE_HEAD" "$ID" "${STACK_RECORDED_HEADS[$i]}" >&2
      failed=1
    elif [ "$i" -eq 0 ] && [ "$FM_PR_MERGE_HEAD" != "$STACK_GATED_HEAD" ]; then
      printf 'error: refusing to merge the stack: the top %s is at %s, not the gated head %s\n' \
        "$URL" "$FM_PR_MERGE_HEAD" "$STACK_GATED_HEAD" >&2
      failed=1
    elif ! github_guard_merge_commits "$STACK_MERGE_METHOD" "$STACK_METHOD_EXPLICIT"; then
      failed=1
    fi
    STACK_BASES[i]=$FM_PR_GITHUB_BASE
    i=$((i + 1))
  done
  [ "$failed" -eq 0 ]
}

# The members chain linearly from the trunk, each based on the head branch of
# the one below, and the chain ends at the named top.
stack_verify_chain() {
  local i=0 links='' order
  while [ "$i" -lt "${#STACK_URLS[@]}" ]; do
    links="$links$(jq -nc --argjson number "${STACK_URLS[$i]##*/}" \
      --arg head "${STACK_HEAD_REFS[$i]}" --arg base "${STACK_BASES[$i]}" \
      '{number: $number, head: $head, base: $base}')
"
    i=$((i + 1))
  done
  if ! order=$(printf '%s' "$links" | jq -rs --arg trunk "$FM_PR_STACK_TRUNK" '
      . as $prs
      | reduce range(0; $prs | length) as $step ({at: $trunk, order: [], ok: true};
          .at as $at
          | [$prs[] | select(.base == $at)] as $next
          | if .ok and ($next | length) == 1
            then .order += [$next[0].number] | .at = $next[0].head
            else .ok = false end)
      | if .ok then .order | last | tostring else error("not a linear chain") end' 2>/dev/null); then
    printf 'error: refusing to merge: the stack topped by %s does not chain linearly from %s\n' \
      "${STACK_URLS[0]}" "$FM_PR_STACK_TRUNK" >&2
    return 1
  fi
  if [ "$order" != "${STACK_URLS[0]##*/}" ]; then
    printf 'error: refusing to merge: %s is not the top of its stack; #%s is\n' \
      "${STACK_URLS[0]}" "$order" >&2
    return 1
  fi
}

# The trunk's head must be an ancestor of the gated head, or merging the stack
# could not leave the trunk's tree equal to the gated tree.
stack_verify_trunk_ancestry() {
  local json status
  if ! json=$(stack_gh_api "repos/$PR_OWNER/$PR_REPO/compare/$(github_urlencode_path_segment "$FM_PR_STACK_TRUNK")...$STACK_GATED_HEAD" 2>/dev/null) \
    || ! status=$(printf '%s' "$json" | jq -r 'if type == "object" and (.status | type) == "string" then .status else error("unreadable") end' 2>/dev/null); then
    printf 'error: could not read whether %s is an ancestor of the gated head %s before merging\n' \
      "$FM_PR_STACK_TRUNK" "$STACK_GATED_HEAD" >&2
    return 1
  fi
  if [ "$status" != ahead ]; then
    printf 'error: refusing to merge: the gated head %s is %s relative to %s, so the merged %s tree could not equal the gated tree\n' \
      "$STACK_GATED_HEAD" "$status" "$FM_PR_STACK_TRUNK" "$FM_PR_STACK_TRUNK" >&2
    return 1
  fi
}

# Merging a stack needs GitHub's asynchronous merge API, so stack mode is
# attended-only. Each member's merge authority is resolved for persistence.
stack_require_attended() {
  local i=0 away_status
  while [ "$i" -lt "${#STACK_IDS[@]}" ]; do
    stack_select "$i" || return 1
    away_status=0
    require_current_away_authority || away_status=$?
    [ "$away_status" -eq 0 ] || return "$away_status"
    if [ "$FM_PR_AWAY_POSTURE" = true ]; then
      echo "error: --stack is attended-only; while the away-posture record exists only a synchronous merge may run, and a stack merges through GitHub's asynchronous merge API" >&2
      return 2
    fi
    STACK_AUTHORITIES[i]=$FM_PR_MERGE_AUTHORITY
    i=$((i + 1))
  done
}

# Record each member as a single merge does before the forge call, refusing
# when the recording moved a member's head from the one just verified.
stack_record_members() {
  local i=0 head
  while [ "$i" -lt "${#STACK_IDS[@]}" ]; do
    stack_select "$i" || return 1
    require_recorded_pr_identity || return 1
    record_pr_metadata || return 1
    head=$(grep '^pr_head=' "$META" | tail -1 | cut -d= -f2- || true)
    if [ -n "$head" ] && [ "$head" != "${STACK_RECORDED_HEADS[$i]}" ]; then
      printf 'error: refusing to merge the stack: %s moved to %s while it was being recorded\n' "$URL" "$head" >&2
      return 1
    fi
    require_released_captain_hold || return 1
    require_admission_answers "${STACK_RECORDED_HEADS[$i]}" || return 1
    i=$((i + 1))
  done
}

stack_release_locks() {
  local stack_lock
  fm_afk_contract_lock_release || true
  for stack_lock in "${STACK_LOCKS[@]+"${STACK_LOCKS[@]}"}"; do
    fm_lock_release "$stack_lock" || true
  done
  STACK_LOCKS=()
  fm_lock_release "$MERGE_CONTROL_LOCK" || true
  MERGE_CONTROL_LOCK=
}

stack_tree_of() {
  stack_gh_api "repos/$PR_OWNER/$PR_REPO/commits/$1" 2>/dev/null \
    | jq -r 'if type == "object" and (.commit.tree.sha | type) == "string" then .commit.tree.sha else error("unreadable") end' 2>/dev/null
}

# After every member is proven merged, the top's merge commit tree must be the
# gated commit's tree.
stack_verify_merged_tree() {
  local merge_commit merged_tree gated_tree
  stack_select 0 || return 1
  if ! merge_commit=$(stack_gh_api "repos/$PR_OWNER/$PR_REPO/pulls/$PR_NUMBER" 2>/dev/null \
      | jq -r 'if type == "object" and (.merge_commit_sha | type) == "string" then .merge_commit_sha else error("unreadable") end' 2>/dev/null) \
    || ! fm_pr_head_valid "$merge_commit" \
    || ! merged_tree=$(stack_tree_of "$merge_commit") || [ -z "$merged_tree" ] \
    || ! gated_tree=$(stack_tree_of "$STACK_GATED_HEAD") || [ -z "$gated_tree" ]; then
    printf 'actionable: the stack topped by %s landed and is recorded as merged, but whether %s now has the gated tree could not be read\n' \
      "$URL" "$FM_PR_STACK_TRUNK" >&2
    return 1
  fi
  if [ "$merged_tree" != "$gated_tree" ]; then
    printf 'actionable: the stack topped by %s landed and is recorded as merged, but %s at merge commit %s has tree %s, not the gated tree %s of %s\n' \
      "$URL" "$FM_PR_STACK_TRUNK" "$merge_commit" "$merged_tree" "$gated_tree" "$STACK_GATED_HEAD" >&2
    return 1
  fi
  printf 'verified: %s at merge commit %s has the gated tree of %s\n' \
    "$FM_PR_STACK_TRUNK" "$merge_commit" "$STACK_GATED_HEAD"
}

stack_merge() {
  local i status merge_status=0 merge_output merge_err request_status uuid
  local poll_output poll_delay poll_attempts attempt=0 failed=0 unproven='' outcome_rc
  stack_read_recorded_heads || return 1
  stack_read_live || return 1
  stack_verify_members || return 1
  stack_verify_chain || return 1
  stack_verify_trunk_ancestry || return 1
  status=0
  stack_require_attended || status=$?
  [ "$status" -eq 0 ] || return "$status"
  stack_record_members || return 1

  # The away record is locked first, so this last presence and authority read
  # and the forge request below share one live-owner critical section.
  hold_away_record_for_merge || return 1
  status=0
  stack_require_attended || status=$?
  [ "$status" -eq 0 ] || return "$status"

  stack_select 0 || return 1
  merge_err=$(mktemp "${TMPDIR:-/tmp}/fm-pr-merge-stack.XXXXXX") || return 1
  merge_output=$(stack_gh_api --method PUT "repos/$PR_OWNER/$PR_REPO/pulls/$PR_NUMBER/merge-async" \
    -f "sha=$STACK_GATED_HEAD" -f "merge_method=$STACK_MERGE_METHOD" -f merge_action=direct_merge \
    2>"$merge_err") || merge_status=$?
  if [ "$merge_status" -ne 0 ]; then
    stack_release_locks
    [ -z "$merge_output" ] || printf '%s\n' "$merge_output" >&2
    cat "$merge_err" >&2 2>/dev/null || true
    rm -f "$merge_err"
    printf 'error: GitHub refused the stack merge request for %s; nothing is reported as merged and every member'"'"'s merge poll remains armed\n' "$URL" >&2
    return "$merge_status"
  fi
  rm -f "$merge_err"
  FM_PR_GITHUB_MERGE_ACCEPTED=true
  i=0
  while [ "$i" -lt "${#STACK_IDS[@]}" ]; do
    stack_select "$i" || return 1
    FM_PR_MERGE_AUTHORITY=${STACK_AUTHORITIES[$i]}
    persist_accepted_merge_authority || failed=1
    i=$((i + 1))
  done
  [ "$failed" -eq 0 ] || return 1
  stack_release_locks

  # The request runs in the background on GitHub; wait a bounded time for it
  # to settle. Its status only shapes the report: every member is proven below.
  poll_delay=${FM_PR_STACK_POLL_DELAY:-5}
  case "$poll_delay" in
    [0-9] | [12][0-9] | 30) ;;
    *) poll_delay=5 ;;
  esac
  poll_attempts=${FM_PR_STACK_POLL_ATTEMPTS:-60}
  case "$poll_attempts" in
    [1-9] | [1-9][0-9] | [1-9][0-9][0-9]) ;;
    *) poll_attempts=60 ;;
  esac
  request_status=$(printf '%s' "$merge_output" | jq -r '.status // ""' 2>/dev/null || true)
  uuid=$(printf '%s' "$merge_output" | jq -r '.details.uuid // ""' 2>/dev/null || true)
  stack_select 0 || return 1
  while [ "$request_status" = pending ] && [ -n "$uuid" ] && [ "$attempt" -lt "$poll_attempts" ]; do
    sleep "$poll_delay"
    attempt=$((attempt + 1))
    if poll_output=$(stack_gh_api "repos/$PR_OWNER/$PR_REPO/pulls/$PR_NUMBER/merge-async/$uuid" 2>/dev/null) \
      && [ -n "$poll_output" ]; then
      merge_output=$poll_output
      request_status=$(printf '%s' "$poll_output" | jq -r '.status // ""' 2>/dev/null || true)
    fi
  done

  i=0
  while [ "$i" -lt "${#STACK_IDS[@]}" ]; do
    stack_select "$i" || return 1
    STACK_PROVEN[i]=false
    if github_read_outcome && [ "$FM_PR_GITHUB_MERGED" = true ]; then
      STACK_PROVEN[i]=true
      printf 'verified: %s is merged (state=%s, merged=%s, isInMergeQueue=%s)\n' \
        "$URL" "$FM_PR_GITHUB_STATE" "$FM_PR_GITHUB_MERGED" "$FM_PR_GITHUB_QUEUED"
    else
      unproven="${unproven:+$unproven, }$URL"
    fi
    i=$((i + 1))
  done

  # Reached only for members the forge confirmed merged, so each landed
  # constituent records its outcome exactly as a single merge does.
  i=0
  while [ "$i" -lt "${#STACK_IDS[@]}" ]; do
    if [ "${STACK_PROVEN[$i]}" = true ]; then
      stack_select "$i" || return 1
      outcome_rc=0
      fm_merge_outcome_report "$FM_HOME" "$STATE" "$ID" "$URL" self \
        "${STACK_AUTHORITIES[$i]:-}" || outcome_rc=$?
      case "$outcome_rc" in
        0) ;;
        3)
          printf 'actionable: merged %s but could not report it upward: this home has no readable secondmate identity or parent binding (.fm-secondmate-home, .fm-secondmate-parent)\n' \
            "$URL" >&2
          ;;
        *)
          printf 'actionable: merged %s but could not record the outcome for supervision\n' "$URL" >&2
          ;;
      esac
    fi
    i=$((i + 1))
  done

  if [ -n "$unproven" ]; then
    stack_select 0 || return 1
    github_report_forge_output "$merge_output"
    printf 'error: the stack merge request for %s ended %s, and these stack pull requests are not proven merged: %s; this run refuses instead of reporting an unproved merge, and their merge polls remain armed\n' \
      "$URL" "${request_status:-unreadable}" "$unproven" >&2
    return 1
  fi
  stack_verify_merged_tree || return 1
}

# Every merge commit in the pull request's own range except one this script's
# --update-branch recorded for the task, one short sha per line in
# FM_PR_GITHUB_MERGE_COMMITS, and those whose extra parents the base branch
# does not already contain in FM_PR_GITHUB_UPSTREAM_MERGE_COMMITS. Returns 1
# when the forge's commit list or a reachability read cannot be read, or when
# the list may be cut short: GitHub lists at most 250 commits of a pull request.
FM_PR_GITHUB_MERGE_COMMITS=
FM_PR_GITHUB_UPSTREAM_MERGE_COMMITS=
github_read_merge_commits() {
  local listed line sha parents parent status unique updates count=0
  FM_PR_GITHUB_MERGE_COMMITS=
  FM_PR_GITHUB_UPSTREAM_MERGE_COMMITS=
  updates=$(sed -n 's/^merge_update_branch=//p' "$META" 2>/dev/null) || updates=
  listed=$(gh api --paginate "repos/$PR_OWNER/$PR_REPO/pulls/$PR_NUMBER/commits?per_page=100" \
    --jq '.[] | "\(.sha) \(.parents[1:] | map(.sha) | join(","))"' 2>/dev/null) || return 1
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    count=$((count + 1))
    [ "$count" -lt 250 ] || return 1
    sha=${line%% *}
    parents=${line#* }
    [ -n "$parents" ] || continue
    ! printf '%s\n' "$updates" | grep -qxF "$sha $parents" || continue
    FM_PR_GITHUB_MERGE_COMMITS="${FM_PR_GITHUB_MERGE_COMMITS:+$FM_PR_GITHUB_MERGE_COMMITS$'\n'}${sha:0:12}"
    unique=false
    while IFS= read -r parent; do
      [ -n "$parent" ] || continue
      status=$(gh api "repos/$PR_OWNER/$PR_REPO/compare/$FM_PR_GITHUB_BASE...$parent" --jq .status 2>/dev/null) || return 1
      case "$status" in
        behind|identical) ;;
        *) unique=true ;;
      esac
    done <<PARENTS
${parents//,/$'\n'}
PARENTS
    [ "$unique" = false ] || FM_PR_GITHUB_UPSTREAM_MERGE_COMMITS="${FM_PR_GITHUB_UPSTREAM_MERGE_COMMITS:+$FM_PR_GITHUB_UPSTREAM_MERGE_COMMITS$'\n'}${sha:0:12}"
  done <<LISTED
$listed
LISTED
}

# Refuse the default method for the selected pull request when it carries any
# merge commit, and an explicit squash or rebase when a merge commit brings in
# history the base lacks, unless --allow-flatten names a reason, which is
# recorded in the task's meta once the forge accepts the merge. Args: <method>
# <explicit: true when the caller named the method>. An unreadable commit list
# refuses the default method and only warns for an explicit one.
github_guard_merge_commits() {
  local method=$1 explicit=$2 listed hint
  [ "$method" != merge ] || return 0
  if ! github_read_merge_commits; then
    if [ "$explicit" = true ]; then
      echo "warning: could not read the full commit list of $URL from the forge, so its merge commits were not checked before the requested $method merge" >&2
      return 0
    fi
    echo "error: refusing the default $method merge of $URL: its full commit list could not be read from the forge, so whether it carries merge commits is unknown; re-run with an explicit method: -- --merge to keep any merge commits, or -- --$method to flatten" >&2
    return 1
  fi
  [ -n "$FM_PR_GITHUB_MERGE_COMMITS" ] || return 0
  listed=${FM_PR_GITHUB_MERGE_COMMITS//$'\n'/, }
  hint=', or pass --allow-flatten <reason> to flatten it deliberately'
  [ "$STACK_MODE" != true ] || hint=
  if [ "$explicit" != true ] && [ -z "$ALLOW_FLATTEN" ]; then
    echo "error: refusing the default $method merge of $URL: it carries merge commit(s) $listed, and $method would flatten that history away; re-run with an explicit method: -- --merge to keep the history (an upstream sync), or -- --$method if the merge only brought the base in and flattening is intended$hint" >&2
    return 1
  fi
  [ "$explicit" != true ] || [ -n "$FM_PR_GITHUB_UPSTREAM_MERGE_COMMITS" ] || return 0
  if [ -n "$ALLOW_FLATTEN" ]; then
    FM_PR_FLATTEN_RECORD=$ALLOW_FLATTEN
    printf 'warning: %s carries merge commit(s) %s and is being %s-merged under --allow-flatten: %s\n' \
      "$URL" "$listed" "$method" "$ALLOW_FLATTEN" >&2
    return 0
  fi
  listed=${FM_PR_GITHUB_UPSTREAM_MERGE_COMMITS//$'\n'/, }
  echo "error: refusing a $method merge of $URL: it carries merge commit(s) $listed that bring in history the base lacks, and $method would flatten that history away; re-run with -- --merge$hint" >&2
  return 1
}

if [ "$STACK_MODE" = true ]; then
  stack_status=0
  stack_merge || stack_status=$?
  exit "$stack_status"
fi

# Unlike gh and glab, "tea api" reports an HTTP-level failure (a rejected or
# malformed merge request included) with exit status 0 and the error only in
# the response body, verified empirically against a real Forgejo instance. So
# this confirmation is not a bonus corroboration of an already-trusted exit
# code the way gitlab_confirm_merged's is: it is the only reliable signal that
# a Forgejo merge landed at all.
forgejo_confirm_merged() {
  local json merged
  if ! json=$(tea api --login "$FORGEJO_LOGIN" --repo "$PR_OWNER/$PR_REPO" \
    "/repos/{owner}/{repo}/pulls/$PR_NUMBER" 2>/dev/null) || [ -z "$json" ]; then
    return 2
  fi
  if ! merged=$(printf '%s' "$json" | jq -r \
    'if type == "object" and (.merged | type == "boolean") then .merged else error("invalid merged field") end' \
    2>/dev/null); then
    return 2
  fi
  [ "$merged" = true ]
}

# Record before either forge call. This arms the merge poll without claiming a
# landed outcome, so even a provider read failure after a real merge cannot
# leave teardown without the PR identity it needs to verify the result.
away_status=0
require_current_away_authority || away_status=$?
[ "$away_status" -eq 0 ] || exit "$away_status"
require_recorded_pr_identity || exit 1
record_pr_metadata || exit 1
require_released_captain_hold || exit 1

# Accepted confused-agent-grade limitation, as in bin/fm-lease-lib.sh, not an
# oversight: if this lock-owning shell dies while its gh or glab child lives,
# stale-owner recovery can release the record for archive or replacement and
# the orphaned forge child can still merge on the lapsed away authority.
case "$PROVIDER" in
  github)
    merge_output=
    merge_args=()
    github_default_method=${FM_PR_BOUND_METHOD:-squash}
    if ! caller_has_merge_method "$@"; then
      merge_args=("--$github_default_method")
    fi
    github_add_squash_summary "$@"
    FM_PR_GITHUB_CALLER_METHOD=$(caller_merge_method "$@")
    github_verify_mergeable_with_retry || exit 1
    github_refuse_dead_base || exit 1
    github_merge_explicit=false
    [ -z "$FM_PR_GITHUB_CALLER_METHOD" ] || github_merge_explicit=true
    github_guard_merge_commits "${FM_PR_GITHUB_CALLER_METHOD:-$github_default_method}" "$github_merge_explicit" || exit 1
    require_office_merge_answer "$FM_PR_MERGE_HEAD" || exit 1
    require_admission_answers "$FM_PR_MERGE_HEAD" || exit 1
    # The away record is locked first, so this last presence and authority read
    # and the forge command below share one live-owner critical section.
    hold_away_record_for_merge || exit 1
    away_status=0
    require_current_away_authority || away_status=$?
    [ "$away_status" -eq 0 ] || exit "$away_status"
    refuse_github_queue_while_away || exit 2
    if [ "$FM_PR_GITHUB_BEHIND" = true ]; then
      if [ "$UPDATE_BRANCH" != true ]; then
        echo "error: $URL is behind its base; updating its source branch requires explicit --update-branch consent on this authorized merge request (the update remains if new checks prevent merging)" >&2
        exit 1
      fi
      github_update_behind_branch || exit 1
    fi
    merge_status=0
    merge_output=$(gh pr merge "$PR_NUMBER" --repo "$PR_OWNER/$PR_REPO" \
      --match-head-commit "$FM_PR_MERGE_HEAD" \
      "${merge_args[@]+"${merge_args[@]}"}" "$@" 2>&1) || merge_status=$?
    if [ "$merge_status" -eq 0 ]; then
      FM_PR_GITHUB_MERGE_ACCEPTED=true
      persist_accepted_merge_authority || exit 1
      fm_afk_contract_lock_release || true
      fm_lock_release "$MERGE_CONTROL_LOCK" || true
      MERGE_CONTROL_LOCK=
    else
      fm_afk_contract_lock_release || true
      fm_lock_release "$MERGE_CONTROL_LOCK" || true
      MERGE_CONTROL_LOCK=
      [ -z "$merge_output" ] || printf '%s\n' "$merge_output" >&2
      if github_read_outcome; then
        if [ "$FM_PR_GITHUB_MERGED" != true ] && [ "$FM_PR_GITHUB_QUEUED" != true ]; then
          github_report_unmerged_outcome
        else
          printf 'actionable: the merge command for %s failed, but the pull request reads back as state=%s, merged=%s, isInMergeQueue=%s\n' \
            "$URL" "$FM_PR_GITHUB_STATE" "$FM_PR_GITHUB_MERGED" "$FM_PR_GITHUB_QUEUED" >&2
        fi
      fi
      exit "$merge_status"
    fi
    if ! github_read_outcome; then
      github_report_forge_output "$merge_output"
      exit 1
    fi
    if [ "$FM_PR_GITHUB_MERGED" = true ]; then
      printf 'verified: %s is merged (state=%s, merged=%s, isInMergeQueue=%s)\n' \
        "$URL" "$FM_PR_GITHUB_STATE" "$FM_PR_GITHUB_MERGED" "$FM_PR_GITHUB_QUEUED"
    elif [ "$FM_PR_GITHUB_QUEUED" = true ]; then
      printf 'verified: %s is queued (state=%s, merged=%s, isInMergeQueue=%s)\n' \
        "$URL" "$FM_PR_GITHUB_STATE" "$FM_PR_GITHUB_MERGED" "$FM_PR_GITHUB_QUEUED"
      exit 0
    else
      github_report_forge_output "$merge_output"
      github_report_unmerged_outcome
      exit 1
    fi
    ;;
  gitlab)
    gitlab_verify_mergeable || exit 1
    # --sha binds the merge to the head this run verified, so a push that lands
    # in between is refused by GitLab instead of merged unverified. --yes only
    # skips the interactive confirmation, which no supervised run can answer;
    # the conditions above are what authorize the merge.
    # The away record is locked first, so this last presence and authority read
    # and the forge command below share one live-owner critical section.
    hold_away_record_for_merge || exit 1
    away_status=0
    require_current_away_authority || away_status=$?
    [ "$away_status" -eq 0 ] || exit "$away_status"
    merge_status=0
    gitlab_merge_args=()
    if [ "$FM_PR_AWAY_POSTURE" = true ]; then
      gitlab_merge_args=(--auto-merge=false)
    fi
    GITLAB_HOST="$FM_PR_HOST" glab mr merge "$PR_NUMBER" -R "$PROJECT_URL" \
      --sha "$FM_PR_MERGE_HEAD" --yes "$@" "${gitlab_merge_args[@]+"${gitlab_merge_args[@]}"}" || merge_status=$?
    if [ "$merge_status" -ne 0 ]; then
      fm_afk_contract_lock_release || true
      fm_lock_release "$MERGE_CONTROL_LOCK" || true
      MERGE_CONTROL_LOCK=
      exit "$merge_status"
    fi
    persist_accepted_merge_authority || exit 1
    fm_afk_contract_lock_release || true
    fm_lock_release "$MERGE_CONTROL_LOCK" || true
    MERGE_CONTROL_LOCK=
    gitlab_confirm_rc=0
    gitlab_confirm_merged || gitlab_confirm_rc=$?
    [ "$gitlab_confirm_rc" -eq 0 ] || exit 0
    ;;
  forgejo)
    forgejo_reject_unsupported_args "$@" || exit 1
    forgejo_method=$(caller_merge_method "$@")
    [ -n "$forgejo_method" ] || forgejo_method=$FM_PR_BOUND_METHOD
    [ -n "$forgejo_method" ] || forgejo_method=$(forgejo_default_merge_style) || exit 1
    forgejo_verify_mergeable || exit 1
    # The away record is locked first, so this last presence and authority
    # read and the forge command below share one live-owner critical section.
    hold_away_record_for_merge || exit 1
    away_status=0
    require_current_away_authority || away_status=$?
    [ "$away_status" -eq 0 ] || exit "$away_status"
    # head_commit_id binds the merge to the head this run verified: Forgejo's
    # REST API rejects a mismatched value with "head out of date" (verified
    # against a real instance), matching --match-head-commit/--sha above. tea
    # exposes no such flag on its own merge subcommand, so the API is called
    # directly through "tea api" instead.
    merge_output=$(tea api --login "$FORGEJO_LOGIN" --repo "$PR_OWNER/$PR_REPO" \
      -X POST "/repos/{owner}/{repo}/pulls/$PR_NUMBER/merge" \
      -f "Do=$forgejo_method" -f "head_commit_id=$FM_PR_MERGE_HEAD" 2>&1) || true
    # "tea api" reports an HTTP-level failure with exit status 0 (also
    # verified against a real instance), so that output is kept only for the
    # failure report below; the merge is judged solely by reading the pull
    # request back through forgejo_confirm_merged. Only an unreadable read-back
    # (status 2) is retried, a bounded number of times, so a transient read
    # failure after a landed merge is not reported as unmerged; a definite
    # merged=false stops at once.
    forgejo_confirm_attempt=1
    while :; do
      forgejo_confirm_rc=0
      forgejo_confirm_merged || forgejo_confirm_rc=$?
      [ "$forgejo_confirm_rc" -eq 2 ] && [ "$forgejo_confirm_attempt" -lt 5 ] || break
      sleep 1
      forgejo_confirm_attempt=$((forgejo_confirm_attempt + 1))
    done
    if [ "$forgejo_confirm_rc" -ne 0 ]; then
      fm_afk_contract_lock_release || true
      fm_lock_release "$MERGE_CONTROL_LOCK" || true
      MERGE_CONTROL_LOCK=
      [ -z "$merge_output" ] || printf 'error: > %s\n' "$merge_output" >&2
      echo "error: Forgejo did not confirm $URL as merged" >&2
      exit 1
    fi
    persist_accepted_merge_authority || exit 1
    fm_afk_contract_lock_release || true
    fm_lock_release "$MERGE_CONTROL_LOCK" || true
    MERGE_CONTROL_LOCK=
    ;;
  *)
    echo "error: invalid PR merge request" >&2
    exit 2
    ;;
esac

# Reached only after the forge confirmed the merge landed: set -e exits on a
# refused or failed merge above, and a queued forge merge exits without an
# outcome while its existing poll remains armed.
outcome_rc=0
fm_merge_outcome_report "$FM_HOME" "$STATE" "$ID" "$URL" self \
  "${FM_PR_MERGE_AUTHORITY:-}" || outcome_rc=$?
case "$outcome_rc" in
  0) ;;
  3)
    printf 'actionable: merged %s but could not report it upward: this home has no readable secondmate identity or parent binding (.fm-secondmate-home, .fm-secondmate-parent)\n' \
      "$URL" >&2
    ;;
  *)
    printf 'actionable: merged %s but could not record the outcome for supervision\n' "$URL" >&2
    ;;
esac
