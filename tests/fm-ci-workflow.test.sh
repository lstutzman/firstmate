#!/usr/bin/env bash
# Contract tests for .github/workflows/ci.yml's runner-spend safeguards.
#
# Origin: the 2026-09-12 GitHub Actions starvation incident. firstmate CI had no
# concurrency deduplication, so every superseded PR head kept its full job
# fan-out, and four jobs carried no timeout at all. These tests hold both
# safeguards: PR runs supersede within one PR while close main pushes keep only
# the newest run, and every CI job carries a finite hang tripwire drawn from the
# three-tier timeout policy that docs/fm-test-portable-shards.md "Timeouts"
# owns (fast, normal, heavy), so no job drifts back to a one-off number.
#
# They also hold the outside pull request gate the maintainer approved in
# DOP-167 (keep public CI within GitHub's 40-job limit): a PR from an author
# without write access runs only the quick checks and a failing Full suite
# verdict until the full-ci label is added, the label and later pushes run the
# whole suite, any other label neither starts nor cancels a run, and close main
# pushes keep only the newest run.
#
# They also hold the fork opt-out: the repository variables FM_CI_SKIP_PUSH and
# FM_CI_SKIP_MACOS let a fork skip the push run and the macOS job through a
# job-level condition, while with neither set every job runs exactly as before.
# FM_CI_NIGHTLY and FM_CI_MACOS_SCOPE are opt-in too, and FM_CI_RUNS_ON moves
# the Linux jobs onto a fork's own runners, with FM_CI_LINT_RUNS_ON overriding
# it for the lint job alone.
#
# The workflow is parsed as YAML and its concurrency and job-level `if`
# expressions are resolved against simulated pull_request and push contexts,
# so the assertions describe what GitHub would do, not how the file happens
# to be spelled.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

CI_WORKFLOW="$ROOT/.github/workflows/ci.yml"
TMP_ROOT=$(fm_test_tmproot fm-ci-workflow)

assert_present "$CI_WORKFLOW" ".github/workflows/ci.yml is missing"
command -v ruby >/dev/null 2>&1 \
  || fail "ruby is required to parse .github/workflows/ci.yml as YAML"

# Evaluate the subset of GitHub's expression language that ci.yml uses -
# string literals, context lookups (including object filters such as
# labels.*.name, simulated as arrays), the status functions, contains(),
# fromJSON(), !,
# ==, !=, &&, ||, and parentheses - against a simulated context hash, following the
# documented operator precedence, the case-insensitive string comparison, and
# the `a || b` fallback that returns the first truthy operand rather than a
# boolean. The status functions read the simulated outcome of the needed jobs
# from the context key "needs.status" (success, failure, or cancelled), which
# defaults to success. Each ruby -e below prepends this so every resolver shares one
# evaluator.
# shellcheck disable=SC2016  # the ${{ }} below is Ruby text, not a shell expansion
EXPRESSION_RUBY='
require "strscan"
require "json"
class Expression
  def self.evaluate(source, context)
    new(source, context).parse
  end

  STATUS_FUNCTIONS = %w[always() success() failure() cancelled()].freeze

  # A job or step `if` is a bare expression or one wrapped in ${{ }}, an
  # absent condition means the job runs, and a condition that calls no status
  # function gets the implicit success() check GitHub documents.
  def self.condition(raw, context)
    source = raw.to_s.strip
    source = Regexp.last_match(1) if source =~ /\A\$\{\{(.*)\}\}\z/m
    source = "success()" if source.empty?
    source = "success() && (#{source})" unless new(source, context).status_check?
    truthy?(evaluate(source, context))
  end

  # A result is truthy unless it is false, nil, or the empty string.
  def self.truthy?(value)
    value != false && !value.nil? && value != ""
  end

  def initialize(source, context)
    @context = context
    @tokens = []
    scanner = StringScanner.new(source)
    until scanner.eos?
      next if scanner.skip(/\s+/)
      if scanner.scan(/\x27([^\x27]*)\x27/) then @tokens << [:string, scanner[1]]
      elsif scanner.scan(/\|\||&&|==|!=|[()!,]/) then @tokens << [:operator, scanner.matched]
      elsif scanner.scan(/[A-Za-z_][\w.\-*]*(?:\(\))?/) then @tokens << [:name, scanner.matched]
      else raise "unsupported expression syntax at: #{scanner.rest}"
      end
    end
  end

  def status_check?
    @tokens.any? { |kind, value| kind == :name && STATUS_FUNCTIONS.include?(value) }
  end

  def parse
    result = parse_or
    raise "unexpected trailing token: #{@tokens.first.inspect}" unless @tokens.empty?
    result
  end

  private

  def take?(operator)
    return false unless @tokens.first == [:operator, operator]
    @tokens.shift
    true
  end

  def parse_or
    left = parse_and
    while take?("||")
      right = parse_and
      left = Expression.truthy?(left) ? left : right
    end
    left
  end

  def parse_and
    left = parse_comparison
    while take?("&&")
      right = parse_comparison
      left = Expression.truthy?(left) ? right : left
    end
    left
  end

  def parse_comparison
    left = parse_unary
    loop do
      operator = ["==", "!="].find { |candidate| take?(candidate) } or break
      right = parse_unary
      unless left.class == right.class
        raise "the resolver only compares operands of one type: #{left.inspect} #{operator} #{right.inspect}"
      end
      equal = left.is_a?(String) ? left.casecmp?(right) : left == right
      left = operator == "==" ? equal : !equal
    end
    left
  end

  def parse_unary
    return !Expression.truthy?(parse_unary) if take?("!")
    parse_primary
  end

  def parse_primary
    if take?("(")
      inner = parse_or
      raise "missing closing parenthesis" unless take?(")")
      return inner
    end
    kind, value = @tokens.shift
    raise "expected an operand, got #{kind.inspect}" unless kind == :string || kind == :name
    return value if kind == :string
    if STATUS_FUNCTIONS.include?(value)
      status = @context.fetch("needs.status", "success")
      return value == "always()" || value == "#{status}()"
    end
    if value == "fromJSON" && take?("(")
      argument = parse_or
      raise "missing closing parenthesis" unless take?(")")
      return JSON.parse(argument.to_s)
    end
    if value == "contains" && take?("(")
      haystack = parse_or
      raise "contains() takes two arguments" unless take?(",")
      needle = parse_or
      raise "missing closing parenthesis" unless take?(")")
      return Array(haystack).any? { |item| item.to_s.casecmp?(needle.to_s) } if haystack.is_a?(Array)
      return haystack.to_s.downcase.include?(needle.to_s.downcase)
    end
    raise "unresolvable context reference: #{value}" unless @context.key?(value)
    @context.fetch(value)
  end
end
'

# Build a simulated GitHub context from KEY=VALUE overrides on top of an
# outside contributor's fork PR synchronize event: no labels, no write access,
# fork variables unset, and needed jobs successful. Short keys: event, action,
# label (the label an event adds), labels (comma-separated labels on the PR),
# association, head (head repository), number, run_id, skip_push, skip_macos,
# runs_on, lint_runs_on, nightly, macos_scope (the FM_CI_RUNS_ON,
# FM_CI_LINT_RUNS_ON, FM_CI_NIGHTLY and FM_CI_MACOS_SCOPE repository variables),
# needs (success, failure, or cancelled: the needed jobs' results that job
# conditions and the Full suite verdict read), outcome (how every job that runs
# concludes, read only by published_checks). A push event clears the PR fields,
# which GitHub leaves empty there. Each resolver prepends this.
# shellcheck disable=SC2016  # Ruby text, not shell expansions
CONTEXT_RUBY='
def simulated_context(workflow_name, overrides)
  o = {
    "event" => "pull_request", "action" => "synchronize", "label" => "",
    "labels" => "", "association" => "NONE", "head" => "contributor/firstmate",
    "number" => "108", "run_id" => "900001", "skip_push" => "", "skip_macos" => "", "runs_on" => "", "lint_runs_on" => "", "nightly" => "", "macos_scope" => "",
    "needs" => "success", "outcome" => "success",
    "base_sha" => "", "head_sha" => "", "before" => "", "sha" => "",
  }
  if overrides.any? { |pair| pair == "event=push" || pair == "event=schedule" }
    o.merge!("action" => "", "association" => "", "head" => "", "number" => "")
  end
  overrides.each do |pair|
    key, value = pair.split("=", 2)
    raise "unknown context key #{key}" unless o.key?(key)
    o[key] = value.to_s
  end
  {
    "github.workflow" => workflow_name,
    "github.repository" => "kunchenguid/firstmate",
    "github.event_name" => o["event"],
    "github.event.action" => o["action"],
    "github.event.label.name" => o["label"],
    "github.event.pull_request.labels.*.name" => o["labels"].split(","),
    "github.event.pull_request.author_association" => o["association"],
    "github.event.pull_request.head.repo.full_name" => o["head"],
    "github.event.pull_request.number" => o["number"],
    "github.run_id" => o["run_id"],
    "github.event.pull_request.base.sha" => o["base_sha"],
    "github.event.pull_request.head.sha" => o["head_sha"],
    "github.event.before" => o["before"],
    "github.sha" => o["sha"],
    "vars.FM_CI_SKIP_PUSH" => o["skip_push"],
    "vars.FM_CI_SKIP_MACOS" => o["skip_macos"],
    "vars.FM_CI_RUNS_ON" => o["runs_on"],
    "vars.FM_CI_LINT_RUNS_ON" => o["lint_runs_on"],
    "vars.FM_CI_NIGHTLY" => o["nightly"],
    "vars.FM_CI_MACOS_SCOPE" => o["macos_scope"],
    "needs.status" => o["needs"],
    "needs.*.result" => [o["needs"]],
    "simulated.outcome" => o["outcome"],
  }
end

# Whether the workflow triggers start a run for this simulated event at all:
# a pull_request action outside on.pull_request.types (the GitHub default when
# absent is opened, synchronize, reopened) starts no run and publishes nothing.
# Psych reads the bare key `on` as true.
def triggered?(doc, context)
  return true unless context["github.event_name"] == "pull_request"
  triggers = doc[true] || doc["on"]
  types = triggers.fetch("pull_request", nil).to_h.fetch("types", %w[opened synchronize reopened])
  types.include?(context["github.event.action"])
end

def interpolate(raw, context)
  raw.to_s.gsub(/\$\{\{(.+?)\}\}/m) { Expression.evaluate(Regexp.last_match(1), context).to_s }
end
'

# Resolve the workflow's concurrency contract under one simulated event and
# print "<group><TAB><cancel-in-progress>".
resolve_concurrency() {  # [KEY=VALUE]...
  ruby -ryaml -e "$EXPRESSION_RUBY" -e "$CONTEXT_RUBY" -e '
doc = YAML.load_file(ARGV.shift)
concurrency = doc.fetch("concurrency")
context = simulated_context(doc.fetch("name"), ARGV)
puts [interpolate(concurrency.fetch("group"), context),
      interpolate(concurrency.fetch("cancel-in-progress"), context)].join("\t")
' "$CI_WORKFLOW" "$@"
}

# Print, one per line in workflow order, the jobs whose job-level `if`
# resolves true under one simulated context; an unset repository variable
# reads as the empty string, as GitHub documents.
jobs_running_under() {  # [KEY=VALUE]...
  ruby -ryaml -e "$EXPRESSION_RUBY" -e "$CONTEXT_RUBY" -e '
doc = YAML.load_file(ARGV.shift)
context = simulated_context(doc.fetch("name"), ARGV)
exit unless triggered?(doc, context)
doc.fetch("jobs").each do |name, job|
  puts name if Expression.condition(job["if"], context)
end
' "$CI_WORKFLOW" "$@"
}

# Run the Full suite job's steps under one simulated context exactly as the
# runner would: each step's env expressions are resolved, then its script runs
# under bash with that environment. Prints the scripts' output; the exit status
# is the job's.
run_full_suite_verdict() {  # [KEY=VALUE]...
  local script
  script=$(ruby -ryaml -rshellwords -e "$EXPRESSION_RUBY" -e "$CONTEXT_RUBY" -e '
doc = YAML.load_file(ARGV.shift)
context = simulated_context(doc.fetch("name"), ARGV)
doc.fetch("jobs").fetch("full-suite").fetch("steps").each do |step|
  env = step.fetch("env", {}).map { |k, v| "#{k}=#{interpolate(v, context).shellescape}" }.join(" ")
  puts "#{env} bash -c #{step.fetch("run").shellescape} || exit $?"
end
' "$CI_WORKFLOW" "$@") || fail "could not resolve the Full suite steps"
  bash -c "$script" 2>&1
}

# Print the checks one simulated run publishes, one "<name><TAB><conclusion>"
# per line: GitHub publishes a check for every job, running or skipped, so a
# skipped job still appears with conclusion skipped. Matrix jobs are expanded
# even when skipped, the stricter assumption about how GitHub names them. Job
# conditions read the needs prerequisite status as given; every running job
# concludes with the simulated outcome, and the Full suite verdict is executed
# by run_full_suite_verdict with that outcome as its needed jobs' results.
published_checks() {  # [KEY=VALUE]...
  local rows name conclusion outcome=success arg
  for arg in "$@"; do
    case $arg in outcome=*) outcome=${arg#outcome=} ;; esac
  done
  rows=$(ruby -ryaml -e "$EXPRESSION_RUBY" -e "$CONTEXT_RUBY" -e '
doc = YAML.load_file(ARGV.shift)
context = simulated_context(doc.fetch("name"), ARGV)
exit unless triggered?(doc, context)
doc.fetch("jobs").each do |id, job|
  runs = Expression.condition(job["if"], context)
  matrix = job.dig("strategy", "matrix") || {}
  expansions = matrix.empty? ? [{}] : matrix.flat_map { |k, values| values.map { |v| { "matrix.#{k}" => v.to_s } } }
  expansions.each do |extra|
    name = interpolate(job.fetch("name", id), context.merge(extra))
    conclusion = !runs ? "skipped" : id == "full-suite" ? "verdict" : context.fetch("simulated.outcome")
    puts [name, conclusion].join("\t")
  end
end
' "$CI_WORKFLOW" "$@") || fail "could not resolve the published checks"
  [ -n "$rows" ] || return 0
  while IFS=$'\t' read -r name conclusion; do
    if [ "$conclusion" = verdict ]; then
      if run_full_suite_verdict "$@" needs="$outcome" >/dev/null; then conclusion=success; else conclusion=failure; fi
    fi
    printf '%s\t%s\n' "$name" "$conclusion"
  done <<<"$rows"
}

# Print the PR's visible checks after several runs on one head, given in the
# order their checks finish: per check name, the later run's check replaces
# the earlier one, as GitHub and bin/fm-pr-merge.sh's newest-check handling
# both read it. Each argument is one run's KEY=VALUE list.
checks_after_runs() {  # <run KEY=VALUE list>...
  local run all=
  for run in "$@"; do
    # shellcheck disable=SC2086  # each argument is a deliberate word list
    all=$all$(published_checks $run)$'\n' || exit 1
  done
  printf '%s' "$all" | awk -F '\t' 'NF { latest[$1] = $2; if (!($1 in seen)) { seen[$1] = 1; names[n++] = $1 } }
    END { for (i = 0; i < n; i++) print names[i] "\t" latest[names[i]] }'
}

job_timeout() {
  ruby -ryaml -e '
puts YAML.load_file(ARGV[0]).fetch("jobs").fetch(ARGV[1]).fetch("timeout-minutes", "none")
' "$CI_WORKFLOW" "$1"
}

# Tier membership is the executable inventory of the timeout policy: a new job
# must join a tier, and a job-level value outside these tiers is exactly the
# one-off number the policy removed.
FAST_TIER_JOBS='select test-coverage invariants tests-timing-aggregate full-suite'
NORMAL_TIER_JOBS='lint tests-changed tests-portable-parallel-1 tests-portable-parallel-2 tests-portable-parallel-3 tests-portable-serial macos-stock-bash'
HEAVY_TIER_JOBS='tests-herdr tests-hc'

# Print the one timeout every listed job shares; fail on any disagreement.
tier_timeout() {  # <tier> <job>...
  local tier=$1 job first actual
  shift
  first=
  for job in "$@"; do
    actual=$(job_timeout "$job") || fail "could not read the $job timeout"
    case "$actual" in ''|*[!0-9]*) fail "$job ($tier tier) has no integer timeout, got $actual" ;; esac
    if [ -z "$first" ]; then
      first=$actual
    elif [ "$actual" != "$first" ]; then
      fail "$tier tier jobs must share one timeout, got $first and $actual ($job)"
    fi
  done
  printf '%s\n' "$first"
}

# Print every job id in the workflow, one per line.
workflow_jobs() {
  ruby -ryaml -e 'puts YAML.load_file(ARGV[0]).fetch("jobs").keys' "$CI_WORKFLOW"
}

group_of() { printf '%s\n' "$1" | cut -f1; }
cancel_of() { printf '%s\n' "$1" | cut -f2; }

test_pr_pushes_supersede_within_one_pr() {
  local first second
  first=$(resolve_concurrency number=108 run_id=900001) || fail "could not resolve PR concurrency"
  second=$(resolve_concurrency number=108 run_id=900002) || fail "could not resolve PR concurrency"
  [ "$(group_of "$first")" = "$(group_of "$second")" ] \
    || fail "two runs of one PR must share a concurrency group, got $(group_of "$first") and $(group_of "$second")"
  [ "$(cancel_of "$first")" = true ] \
    || fail "PR runs must cancel the in-progress run, got $(cancel_of "$first")"
  pass "a newer push to one PR supersedes that PR's in-flight CI"
}

test_separate_prs_do_not_cancel_each_other() {
  local one two
  one=$(resolve_concurrency number=108 run_id=900001) || fail "could not resolve PR concurrency"
  two=$(resolve_concurrency number=109 run_id=900003) || fail "could not resolve PR concurrency"
  [ "$(group_of "$one")" != "$(group_of "$two")" ] \
    || fail "distinct PRs must not share a concurrency group ($(group_of "$one"))"
  pass "distinct PRs get distinct concurrency groups"
}

# DOP-167 "newest merge's run only": main pushes share one group that cancels
# the older run, and never share a group with a PR run.
test_main_pushes_keep_only_the_newest_run() {
  local first second pr
  first=$(resolve_concurrency event=push run_id=900010) || fail "could not resolve push concurrency"
  second=$(resolve_concurrency event=push run_id=900011) || fail "could not resolve push concurrency"
  pr=$(resolve_concurrency number=108 run_id=900012) || fail "could not resolve PR concurrency"
  [ "$(group_of "$first")" = "$(group_of "$second")" ] \
    || fail "main pushes must share one concurrency group, got $(group_of "$first") and $(group_of "$second")"
  [ "$(cancel_of "$first")" = true ] \
    || fail "a newer main push must cancel the older main run, got $(cancel_of "$first")"
  [ "$(group_of "$first")" != "$(group_of "$pr")" ] \
    || fail "a PR run must never share the main push group ($(group_of "$first"))"
  pass "close main pushes keep only the newest run, apart from every PR group"
}

# DOP-167: adding any other label neither starts nor cancels a run, while the
# full-ci label joins the PR's group so it replaces the quick-check run.
test_only_the_full_ci_label_joins_the_pr_group() {
  local push other another full
  push=$(resolve_concurrency number=108 run_id=900020) || fail "could not resolve PR concurrency"
  other=$(resolve_concurrency number=108 run_id=900021 action=labeled label=bug labels=bug) \
    || fail "could not resolve unrelated label concurrency"
  another=$(resolve_concurrency number=108 run_id=900022 action=labeled label=documentation labels=bug,documentation) \
    || fail "could not resolve unrelated label concurrency"
  full=$(resolve_concurrency number=108 run_id=900023 action=labeled label=full-ci labels=full-ci) \
    || fail "could not resolve full-ci label concurrency"
  [ "$(group_of "$other")" != "$(group_of "$push")" ] && [ "$(group_of "$other")" != "$(group_of "$another")" ] \
    || fail "an unrelated label event must get its own group, got $(group_of "$other")"
  [ "$(cancel_of "$other")" = false ] \
    || fail "an unrelated label event must not cancel anything, got $(cancel_of "$other")"
  [ "$(group_of "$full")" = "$(group_of "$push")" ] && [ "$(cancel_of "$full")" = true ] \
    || fail "the full-ci label must supersede within the PR group, got $full"
  pass "only the full-ci label joins and supersedes the PR's group; other labels cancel nothing"
}

QUICK_JOBS='test-coverage invariants full-suite'

# DOP-167 direction A: an outside PR without the label runs only the quick
# checks and the Full suite verdict, which fails naming the label.
test_outside_pr_without_label_runs_only_quick_checks() {
  local action association actual out
  # The associations open fork PRs to firstmate carried on 2026-10-29.
  for association in CONTRIBUTOR FIRST_TIME_CONTRIBUTOR NONE; do
    for action in opened synchronize reopened; do
      actual=$(jobs_running_under action="$action" association="$association" | tr '\n' ' ') \
        || fail "could not resolve outside $association $action jobs"
      [ "$actual" = "$QUICK_JOBS " ] \
        || fail "an unlabelled outside PR ($association, $action) must run only $QUICK_JOBS, ran: $actual"
    done
  done
  if out=$(run_full_suite_verdict); then
    fail "the Full suite verdict must fail on an unlabelled outside PR:"$'\n'"$out"
  fi
  printf '%s\n' "$out" | grep -q 'full-ci' \
    || fail "the Full suite failure must name the full-ci label, got:"$'\n'"$out"
  pass "an unlabelled outside PR runs only the quick checks and a failing Full suite naming full-ci"
}

# DOP-167: the full-ci label and every later push run the whole suite, and the
# verdict then follows the lanes.
test_full_ci_label_runs_the_whole_suite() {
  local all actual out
  all=$(workflow_jobs | tr '\n' ' ') || fail "could not list ci.yml jobs"
  actual=$(jobs_running_under action=labeled label=full-ci labels=full-ci | tr '\n' ' ') \
    || fail "could not resolve full-ci label jobs"
  [ "$actual" = "$all" ] || fail "adding full-ci must run every job, ran: $actual"
  actual=$(jobs_running_under labels=bug,full-ci | tr '\n' ' ') || fail "could not resolve labelled push jobs"
  [ "$actual" = "$all" ] || fail "a later push to a full-ci PR must run every job, ran: $actual"
  out=$(run_full_suite_verdict labels=full-ci) \
    || fail "the Full suite verdict must pass on a labelled PR whose lanes passed:"$'\n'"$out"
  if out=$(run_full_suite_verdict labels=full-ci needs=failure); then
    fail "the Full suite verdict must fail when a lane failed:"$'\n'"$out"
  fi
  if out=$(run_full_suite_verdict labels=full-ci needs=cancelled); then
    fail "the Full suite verdict must fail when a lane was cancelled:"$'\n'"$out"
  fi
  pass "the full-ci label and later pushes run every job, and the verdict follows the lanes"
}

# DOP-167: main, own branches and write-access authors run everything as today.
test_trusted_runs_are_unchanged() {
  local all context actual out
  all=$(workflow_jobs | tr '\n' ' ') || fail "could not list ci.yml jobs"
  for context in event=push association=OWNER association=MEMBER association=COLLABORATOR head=kunchenguid/firstmate 'event=schedule nightly=1'; do
    # shellcheck disable=SC2086  # a context may hold several KEY=VALUE words
    actual=$(jobs_running_under $context | tr '\n' ' ') || fail "could not resolve jobs for $context"
    [ "$actual" = "$all" ] || fail "$context must run every job as before, ran: $actual"
    # shellcheck disable=SC2086
    out=$(run_full_suite_verdict $context) \
      || fail "the Full suite verdict must pass for $context when its lanes passed:"$'\n'"$out"
  done
  pass "main pushes, own branches, write-access authors and the opted-in nightly run every job and pass the verdict"
}

# DOP-167: another label neither starts nor cancels a run: no job runs, not
# even the Full suite verdict, whose waiting failure the PR's push already
# published (Greptile review on PR #7949: a verdict from that never-cancelled
# run could otherwise finish after, and mask, a later full-ci pass).
test_unrelated_label_starts_no_job() {
  local labels association actual
  while read -r labels association; do
    actual=$(jobs_running_under action=labeled label=bug labels="$labels" association="$association") \
      || fail "could not resolve unrelated label jobs for labels=$labels association=$association"
    [ -z "$actual" ] \
      || fail "an unrelated label (labels=$labels association=$association) must run no job, ran: $(printf '%s' "$actual" | tr '\n' ' ')"
  done <<'TABLE'
bug         NONE
full-ci,bug NONE
bug         OWNER
TABLE
  pass "an unrelated label runs no job on a waiting, labelled or owner PR"
}

# Greptile review on PR #7949: an unrelated label added before full-ci starts
# a run that is never cancelled; even if its checks finish after the approved
# full-ci run, the passing Full suite must stay the visible verdict.
test_late_unrelated_label_run_never_masks_a_full_ci_pass() {
  local after
  after=$(checks_after_runs "outcome=success" \
    "action=labeled label=full-ci labels=bug,full-ci outcome=success" \
    "action=labeled label=bug labels=bug outcome=success") \
    || fail "could not merge the three runs"
  printf '%s\n' "$after" | grep -qx $'Full suite\tsuccess' \
    || fail "a late unrelated label run must leave Full suite passing, got:"$'\n'"$after"
  printf '%s\n' "$after" | grep -qx $'Lint 1\tsuccess' \
    || fail "a late unrelated label run must leave the lanes passing, got:"$'\n'"$after"
  pass "a late-finishing unrelated label run leaves a full-ci pass visible"
}

# sequence must leave the earlier failure visible under its own check names.
test_unrelated_label_never_masks_an_earlier_failure() {
  local first label expect want before after name conclusion
  while IFS='|' read -r first label expect; do
    # shellcheck disable=SC2086  # each column is a deliberate word list
    before=$(published_checks $first) || fail "could not resolve the first run for $first"
    # Every canonical check the first run published must hold the expected
    # conclusion, so the label run below has a real failure to mask.
    while IFS=$'\t' read -r name conclusion; do
      case "$expect:$name" in
        all-failed:*) want=failure ;;
        waiting:'Full suite') want=failure ;;
        waiting:'Test coverage guard'|waiting:'Repo invariants') want=success ;;
        waiting:*) want=skipped ;;
      esac
      [ "$conclusion" = "$want" ] \
        || fail "the first run ($first) must publish $name as $want before the label event, got $conclusion"
    done <<<"$before"
    after=$(checks_after_runs "$first" "$label") || fail "could not merge runs for $first"
    while IFS=$'\t' read -r name conclusion; do
      printf '%s\n' "$after" | grep -qxF "$name"$'\t'"$conclusion" \
        || fail "after an unrelated label, $name must still read $conclusion (first run: $first), got:"$'\n'"$after"
    done <<<"$before"
  done <<'TABLE'
labels=full-ci outcome=failure|action=labeled label=bug labels=full-ci,bug|all-failed
association=OWNER outcome=failure|action=labeled label=bug labels=bug association=OWNER|all-failed
outcome=success|action=labeled label=bug labels=bug|waiting
TABLE
  pass "an unrelated label after a failed or waiting suite leaves every earlier check as it was"
}

test_every_job_has_a_finite_timeout() {
  local reported
  reported=$(ruby -ryaml -e '
YAML.load_file(ARGV[0]).fetch("jobs").each do |name, job|
  timeout = job["timeout-minutes"]
  next if timeout.is_a?(Integer) && timeout > 0
  puts "#{name}: #{timeout.inspect}"
end
' "$CI_WORKFLOW") || fail "could not read job timeouts from ci.yml"
  [ -z "$reported" ] || fail "these CI jobs have no finite hang tripwire:"$'\n'"$reported"
  pass "every ci.yml job carries a finite timeout"
}

# Every job sits in exactly one tier, and the workflow carries exactly three
# distinct job-level timeouts: one per tier, no one-off numbers.
test_every_job_belongs_to_exactly_one_timeout_tier() {
  local expected actual distinct
  # shellcheck disable=SC2086
  expected=$(printf '%s\n' $FAST_TIER_JOBS $NORMAL_TIER_JOBS $HEAVY_TIER_JOBS | LC_ALL=C sort)
  [ "$(printf '%s\n' "$expected" | LC_ALL=C sort -u)" = "$expected" ] \
    || fail "a job is listed in more than one timeout tier:"$'\n'"$expected"
  actual=$(workflow_jobs | LC_ALL=C sort) || fail "could not list ci.yml jobs"
  [ "$actual" = "$expected" ] \
    || fail "ci.yml jobs and the timeout tiers disagree; every job must join one tier"$'\n'"workflow: $(printf '%s' "$actual" | tr '\n' ' ')"$'\n'"tiers: $(printf '%s' "$expected" | tr '\n' ' ')"
  distinct=$(for job in $expected; do job_timeout "$job"; done | LC_ALL=C sort -u | wc -l | tr -d ' ')
  [ "$distinct" = 3 ] \
    || fail "ci.yml must carry exactly three distinct job timeouts (fast, normal, heavy), got $distinct"
  pass "every ci.yml job belongs to one of the three timeout tiers"
}

# Fast tier: seconds-long checks share one short tripwire in the 5-10 minute band.
test_fast_tier_shares_one_short_tripwire() {
  local fast
  # shellcheck disable=SC2086
  fast=$(tier_timeout fast $FAST_TIER_JOBS) || exit 1
  [ "$fast" -ge 5 ] && [ "$fast" -le 10 ] \
    || fail "fast tier must be a 5-10 minute hang tripwire, got $fast"
  pass "fast tier jobs share one $fast minute tripwire"
}

# Normal tier: every test or lint lane shares ONE fixed 30-minute budget,
# above the fast tier. That budget is a hang tripwire, not a packing estimate.
test_normal_tier_shares_one_budget() {
  local fast normal
  # shellcheck disable=SC2086
  fast=$(tier_timeout fast $FAST_TIER_JOBS) || exit 1
  # shellcheck disable=SC2086
  normal=$(tier_timeout normal $NORMAL_TIER_JOBS) || exit 1
  [ "$normal" -gt "$fast" ] \
    || fail "normal tier ($normal) must exceed the fast tier ($fast)"
  [ "$normal" = 30 ] \
    || fail "normal tier must be the single 30-minute shared budget, got $normal"
  pass "normal tier jobs share one $normal minute budget"
}

# Heavy tier: Herdr alone carries a job-level last-resort backstop above the
# normal tier, while its family-run step owns a tighter tripwire so the
# always() cleanup and timing upload still run after a hang.
test_heavy_tier_keeps_a_step_tripwire_under_a_job_backstop() {
  local normal heavy step
  # shellcheck disable=SC2086
  normal=$(tier_timeout normal $NORMAL_TIER_JOBS) || exit 1
  # shellcheck disable=SC2086
  heavy=$(tier_timeout heavy $HEAVY_TIER_JOBS) || exit 1
  [ "$heavy" -gt "$normal" ] \
    || fail "heavy tier backstop ($heavy) must exceed the normal tier ($normal)"
  [ "$heavy" -ge 60 ] && [ "$heavy" -le 75 ] \
    || fail "heavy tier backstop must stay a 60-75 minute last resort, got $heavy"
  # Each heavy lane's family-run step owns the same 20-minute tripwire shape:
  # its own timeout, an always() cleanup step that must come after it, and a
  # bound below the shared job backstop.
  while read -r lane run_step cleanup_step; do
    step=$(ruby -ryaml -e '
steps = YAML.load_file(ARGV[0]).fetch("jobs").fetch(ARGV[1]).fetch("steps")
index = steps.index { |s| s["id"] == ARGV[2] }
raise "no #{ARGV[2]} step" unless index
teardown = steps.index { |s| s["id"] == ARGV[3] }
raise "no #{ARGV[3]} step" unless teardown
raise "teardown must follow the family-run step" unless teardown > index
teardown_if = steps[teardown]["if"].to_s.strip
raise "teardown must run under always()" unless teardown_if.match?(/\A(\S{3} )?always\(\)( && needs\.select\.outputs\.full == '"'"'true'"'"')?( \}\})?\z/)
puts steps[index].fetch("timeout-minutes", "none")
' "$CI_WORKFLOW" "$lane" "$run_step" "$cleanup_step") || fail "could not read the $lane family-run step"
    case "$step" in ''|*[!0-9]*) fail "the $lane family-run step needs its own timeout-minutes, got $step" ;; esac
    [ "$step" = 20 ] \
      || fail "the $lane family-run step must be the 20-minute tripwire, got $step"
    [ "$step" -lt "$heavy" ] \
      || fail "the $lane step tripwire ($step) must stay below the job backstop ($heavy)"
  done <<'LANES'
tests-herdr run-real-herdr-family cleanup-herdr-lab-sessions
tests-hc run-real-hc-family cleanup-hc-lab-sessions
LANES
  pass "each heavy lane keeps a 20 minute step tripwire under a $heavy minute job backstop"
}

# A job-level timeout cancels the job and every later step with it, so the
# hang report and its artifact never run (FLEET-594: serial shard 9 of PR 507
# ran 35 minutes, left no log and no timing artifact). The serial shard's test
# step therefore owns a tripwire that fires first: above the slowest healthy
# shard so a healthy run is never cut short, and leaving the job at least three
# minutes (setup is before it) for the report and the evidence upload, both of
# which must run when that step fails or is cancelled. The healthy maximum is
# measured: 1442 s (24.03 minutes) across 27 CI runs from 2026-12-05 to
# 2026-12-10, so 25 minutes is the floor. Re-measure before raising it.
SERIAL_STEP_ID='run-portable-serial-shard'
SERIAL_HEALTHY_MAX_MIN=25
test_serial_shard_step_tripwire_leaves_room_to_report() {
  local job step
  job=$(job_timeout tests-portable-serial) || fail "could not read the serial job timeout"
  step=$(ruby -ryaml -e '
steps = YAML.load_file(ARGV[0]).fetch("jobs").fetch("tests-portable-serial").fetch("steps")
index = steps.index { |s| s["id"] == ARGV[1] }
raise "no #{ARGV[1]} step" unless index
puts steps[index].fetch("timeout-minutes", "none")
' "$CI_WORKFLOW" "$SERIAL_STEP_ID") || fail "could not read the serial shard test step"
  case "$step" in ''|*[!0-9]*) fail "the serial shard test step needs its own timeout-minutes, got $step" ;; esac
  [ "$step" -gt "$SERIAL_HEALTHY_MAX_MIN" ] \
    || fail "the serial step tripwire ($step) must exceed the measured ${SERIAL_HEALTHY_MAX_MIN}-minute healthy maximum"
  [ "$step" -le $((job - 3)) ] \
    || fail "the serial step tripwire ($step) must leave 3 minutes of the $job-minute job for reporting"
  pass "the serial shard test step trips at $step minutes, inside the $job-minute job"
}

# The report step prints the evidence to a log that a cancelled job may never
# store, so the same evidence is also uploaded as an artifact, from a step that
# runs exactly when the job did not succeed.
test_serial_shard_uploads_hang_evidence() {
  local body out
  body=$(cat <<'RUBY'
doc = YAML.load_file(ARGV[0])
steps = doc.fetch("jobs").fetch("tests-portable-serial").fetch("steps")
up = steps.select { |s| s["uses"].to_s.start_with?("actions/upload-artifact@") && s.dig("with", "name").to_s.include?("hang") }
raise "tests-portable-serial needs exactly one hang evidence upload, found #{up.length}" unless up.length == 1
up = up.first
report = steps.index { |s| Shellwords.split(s["run"].to_s).first(2) == ["bin/fm-ci-hang-watch.sh", "report"] }
raise "no hang report step" unless report
raise "the evidence upload must follow the report step" unless steps.index(up) > report
base = simulated_context(doc.fetch("name"), ["event=push"])
%w[success failure cancelled].each do |status|
  ctx = base.merge("needs.select.outputs.full" => "true", "job.status" => status)
  got = Expression.condition(up["if"], ctx)
  raise "the evidence upload must run exactly when the job did not succeed (job=#{status}: got #{got})" unless got == (status != "success")
end
raise "the evidence upload must name the hang directory" unless up.dig("with", "path").to_s.include?("fm-hang")
raise "the evidence upload must name its shard" unless up.dig("with", "name").to_s.include?("matrix.shard")
puts "ok"
RUBY
)
  out=$(ruby -ryaml -rshellwords -e "$EXPRESSION_RUBY" -e "$CONTEXT_RUBY" -e "$body" "$CI_WORKFLOW" 2>&1) \
    || fail "serial hang evidence upload: $out"
  pass "the serial shard uploads its hang evidence whenever the job did not succeed"
}

# The fork switches are opt-in: with none set every job runs on main pushes and
# pull requests, and a scheduled run does nothing. FM_CI_SKIP_PUSH=1 empties
# only the push run, FM_CI_SKIP_MACOS=1 removes only the macOS job,
# FM_CI_NIGHTLY=1 turns the nightly run into a full run, and
# FM_CI_MACOS_SCOPE=nightly-main limits the macOS job to main pushes and the
# nightly run. A "-" in the table means the variable is unset.
test_fork_switches_are_opt_in() {
  local all event skip_push skip_macos nightly scope expected want actual association
  all=$(workflow_jobs) || fail "could not list ci.yml jobs"
  printf '%s\n' "$all" | grep -qx macos-stock-bash \
    || fail "the macOS job is missing from ci.yml, so the table below would prove nothing"
  while read -r event skip_push skip_macos nightly scope expected; do
    [ "$skip_push" != - ] || skip_push=
    [ "$skip_macos" != - ] || skip_macos=
    [ "$nightly" != - ] || nightly=
    [ "$scope" != - ] || scope=
    case $expected in
      all) want=$all ;;
      none) want= ;;
      all-but-macos) want=$(printf '%s\n' "$all" | grep -vx macos-stock-bash) ;;
      *) fail "unknown expectation $expected" ;;
    esac
    association=
    [ "$event" != pull_request ] || association=OWNER
    actual=$(jobs_running_under event="$event" association="$association" skip_push="$skip_push" skip_macos="$skip_macos" nightly="$nightly" macos_scope="$scope") \
      || fail "could not resolve the job conditions for $event"
    [ "$actual" = "$want" ] \
      || fail "$event skip_push=$skip_push skip_macos=$skip_macos nightly=$nightly macos_scope=$scope must run $expected jobs"$'\n'"ran: $(printf '%s' "$actual" | tr '\n' ' ')"$'\n'"wanted: $(printf '%s' "$want" | tr '\n' ' ')"
  done <<'TABLE'
push         - - - - all
pull_request - - - - all
schedule     - - - - none
schedule     1 - - - none
push         1 - - - none
pull_request 1 - - - all
pull_request - 1 - - all-but-macos
push         - 1 - - all-but-macos
schedule     - - 1 - all
schedule     1 - 1 - all
schedule     - 1 1 - all-but-macos
push         - - - nightly-main all
pull_request - - - nightly-main all-but-macos
schedule     - - 1 nightly-main all
pull_request - - 1 nightly-main all-but-macos
TABLE
  pass "the fork switches change nothing unless set, and each switches only its own behaviour"
}

# The schedule trigger exists (the table above proves it does nothing unless
# FM_CI_NIGHTLY=1), and the run neither joins a PR group nor shares the main push group, so a nightly
# never cancels or is cancelled by a merge.
test_nightly_schedule_has_its_own_concurrency_group() {
  local cron nightly push
  cron=$(ruby -ryaml -e '
doc = YAML.load_file(ARGV[0])
puts Array((doc[true] || doc["on"]).fetch("schedule", nil)).map { |entry| entry.fetch("cron") }
' "$CI_WORKFLOW") || fail "could not read the schedule trigger"
  [ -n "$cron" ] || fail "ci.yml has no schedule trigger for the nightly full run"
  nightly=$(resolve_concurrency event=schedule run_id=900020) || fail "could not resolve schedule concurrency"
  push=$(resolve_concurrency event=push run_id=900021) || fail "could not resolve push concurrency"
  [ "$(group_of "$nightly")" != "$(group_of "$push")" ] \
    || fail "the nightly run must not share the main push group ($(group_of "$push"))"
  pass "a nightly schedule runs the full suite in its own concurrency group"
}

# Print the runs-on value every Linux job (all but the macOS one) resolves to
# under one simulated FM_CI_RUNS_ON, one "<job> <labels>" line per job.
runs_on_under() {  # [KEY=VALUE]...
  ruby -ryaml -rjson -e "$EXPRESSION_RUBY" -e "$CONTEXT_RUBY" -e '
doc = YAML.load_file(ARGV.shift)
context = simulated_context(doc.fetch("name"), ARGV)
doc.fetch("jobs").each do |name, job|
  next if name == "macos-stock-bash"
  puts "#{name} #{JSON.generate(Expression.evaluate(job.fetch("runs-on").to_s.sub(/\A\$\{\{(.*)\}\}\z/m) { Regexp.last_match(1) }, context))}"
end
' "$CI_WORKFLOW" "$@"
}

# With FM_CI_RUNS_ON unset every Linux job stays on ubuntu-24.04, so this can
# merge while the repository is public; set, every Linux job follows it and
# the macOS job stays on its GitHub-hosted runner.
test_linux_jobs_follow_the_runs_on_variable() {
  local unset_out set_out jobs
  jobs=$(workflow_jobs | grep -vx macos-stock-bash) || fail "could not list ci.yml jobs"
  unset_out=$(runs_on_under) || fail "could not resolve runs-on with FM_CI_RUNS_ON unset"
  [ "$(printf '%s\n' "$unset_out" | grep -c .)" -eq "$(printf '%s\n' "$jobs" | grep -c .)" ] \
    || fail "every Linux job must resolve a runs-on: $unset_out"
  ! printf '%s\n' "$unset_out" | grep -qv ' "ubuntu-24.04"$' \
    || fail "with FM_CI_RUNS_ON unset every Linux job must run on ubuntu-24.04: $unset_out"
  set_out=$(runs_on_under 'runs_on=["self-hosted","fm-ci"]') || fail "could not resolve runs-on with FM_CI_RUNS_ON set"
  ! printf '%s\n' "$set_out" | grep -qv ' \["self-hosted","fm-ci"\]$' \
    || fail "with FM_CI_RUNS_ON set every Linux job must follow it: $set_out"
  ruby -ryaml -e '
exit(YAML.load_file(ARGV[0]).fetch("jobs").fetch("macos-stock-bash").fetch("runs-on") == "macos-latest" ? 0 : 1)
' "$CI_WORKFLOW" || fail "the macOS job must stay on its GitHub-hosted runner"
  pass "Linux jobs default to ubuntu-24.04 and follow FM_CI_RUNS_ON; macOS stays hosted"
}

# FM_CI_LINT_RUNS_ON moves the lint job alone; unset, lint follows
# FM_CI_RUNS_ON, and with neither set it stays on ubuntu-24.04.
test_lint_job_follows_its_own_runs_on_variable() {
  local only_lint both fallback
  only_lint=$(runs_on_under 'lint_runs_on=["self-hosted","fm-lint"]') || fail "could not resolve runs-on with FM_CI_LINT_RUNS_ON set"
  [ "$(printf '%s\n' "$only_lint" | grep -c '^lint ')" -eq 1 ] || fail "expected exactly one lint job: $only_lint"
  printf '%s\n' "$only_lint" | grep -qx 'lint \["self-hosted","fm-lint"\]' \
    || fail "FM_CI_LINT_RUNS_ON must move the lint job: $only_lint"
  ! printf '%s\n' "$only_lint" | grep -v '^lint ' | grep -qv ' "ubuntu-24.04"$' \
    || fail "FM_CI_LINT_RUNS_ON must not move any other job: $only_lint"
  both=$(runs_on_under 'runs_on=["self-hosted","fm-ci"]' 'lint_runs_on=["self-hosted","fm-lint"]') || fail "could not resolve runs-on with both variables set"
  printf '%s\n' "$both" | grep -qx 'lint \["self-hosted","fm-lint"\]' || fail "FM_CI_LINT_RUNS_ON must win over FM_CI_RUNS_ON for lint: $both"
  ! printf '%s\n' "$both" | grep -v '^lint ' | grep -qv ' \["self-hosted","fm-ci"\]$' \
    || fail "other Linux jobs must keep following FM_CI_RUNS_ON: $both"
  fallback=$(runs_on_under 'runs_on=["self-hosted","fm-ci"]') || fail "could not resolve runs-on with only FM_CI_RUNS_ON set"
  printf '%s\n' "$fallback" | grep -qx 'lint \["self-hosted","fm-ci"\]' || fail "lint must fall back to FM_CI_RUNS_ON: $fallback"
  pass "the lint job follows FM_CI_LINT_RUNS_ON, then FM_CI_RUNS_ON, then ubuntu-24.04"
}

# Self-hosted runners have no Node, so every job that installs an npm package
# sets up a pinned Node first (Pi needs 22.19 or newer); the hosted
# macOS runner brings its own.
test_npm_jobs_set_up_a_pinned_node_first() {
  local bad
  bad=$(ruby -ryaml -e '
doc = YAML.load_file(ARGV[0])
doc.fetch("jobs").each do |name, job|
  next if name == "macos-stock-bash"
  steps = job.fetch("steps", [])
  first_npm = steps.index { |step| step["run"].to_s.match?(/npm install -g|fm-install-ci-npm\.sh/) } or next
  node = steps.index { |step| step["uses"].to_s.start_with?("actions/setup-node@") }
  version = node && steps[node].dig("with", "node-version").to_s
  next if node && node < first_npm && version =~ /\A\d+\.\d+\.\d+\z/ && Gem::Version.new(version) >= Gem::Version.new("22.19.0")
  puts name
end
' "$CI_WORKFLOW") || fail "could not inspect ci.yml steps"
  [ -z "$bad" ] || fail "jobs that install npm packages without an earlier pinned setup-node (22.19 or newer): $bad"
  pass "every Linux job that installs npm packages pins Node first"
}

# Print true or false: whether one job's job-level `if` resolves true under
# one simulated context.
job_runs_under() {  # <job> [KEY=VALUE]...
  ruby -ryaml -e "$EXPRESSION_RUBY" -e "$CONTEXT_RUBY" -e '
doc = YAML.load_file(ARGV.shift)
job = ARGV.shift
context = simulated_context(doc.fetch("name"), ARGV)
puts Expression.condition(doc.fetch("jobs").fetch(job)["if"], context)
' "$CI_WORKFLOW" "$@"
}

# The aggregate must keep running after a failed lane so its timing summary
# still lands, while the push skip still removes it from a skipped push run.
test_timing_aggregate_still_runs_after_a_failed_lane() {
  local event skip_push expected actual
  while read -r event skip_push expected; do
    [ "$skip_push" != - ] || skip_push=
    actual=$(job_runs_under tests-timing-aggregate event="$event" association=OWNER skip_push="$skip_push" needs=failure) \
      || fail "could not resolve the aggregate condition for $event FM_CI_SKIP_PUSH=$skip_push"
    [ "$actual" = "$expected" ] \
      || fail "after a failed lane, the aggregate on $event with FM_CI_SKIP_PUSH=$skip_push must resolve $expected, got $actual"
  done <<'TABLE'
pull_request - true
push         - true
push         1 false
TABLE
  pass "the timing aggregate still runs after a failed lane unless the push run is skipped"
}

# Run every step of the Repo invariants job under one simulated context in a
# sandbox whose bin/fm-install-gitleaks.sh and bin/fm-secret-scan.sh are fakes
# that log their arguments, the way the runner would: the checkout step is
# checked for full history instead of run, each run step gets its resolved env
# plus RUNNER_TEMP and GITHUB_PATH. Prints the call log, then a line
# "GITHUB_PATH <entry>" per added PATH entry.
run_invariants_steps() {  # <sandbox> [KEY=VALUE]...
  local sandbox=$1 script
  shift
  mkdir -p "$sandbox/bin" "$sandbox/runner-temp"
  : >"$sandbox/calls.log"
  : >"$sandbox/github-path"
  printf '#!/usr/bin/env bash\nprintf "install-gitleaks %%s\\n" "$*" >>"%s"\n' "$sandbox/calls.log" >"$sandbox/bin/fm-install-gitleaks.sh"
  printf '#!/usr/bin/env bash\nprintf "secret-scan %%s\\n" "$*" >>"%s"\n' "$sandbox/calls.log" >"$sandbox/bin/fm-secret-scan.sh"
  chmod +x "$sandbox/bin/fm-install-gitleaks.sh" "$sandbox/bin/fm-secret-scan.sh"
  script=$(ruby -ryaml -rshellwords -e "$EXPRESSION_RUBY" -e "$CONTEXT_RUBY" -e '
doc = YAML.load_file(ARGV.shift)
context = simulated_context(doc.fetch("name"), ARGV)
steps = doc.fetch("jobs").fetch("invariants").fetch("steps")
first = steps.first
abort "the first invariants step must be actions/checkout" unless first["uses"].to_s.start_with?("actions/checkout@")
abort "the invariants checkout must fetch full history (fetch-depth 0), got #{first.dig("with", "fetch-depth").inspect}" unless first.dig("with", "fetch-depth").to_s == "0"
steps.drop(1).each do |step|
  abort "only the first invariants step may be a checkout" if step["uses"].to_s.start_with?("actions/checkout@")
  next unless step["run"]
  env = step.fetch("env", {}).map { |k, v| "#{k}=#{interpolate(v, context).shellescape}" }.join(" ")
  puts "#{env} bash -c #{interpolate(step.fetch("run"), context).shellescape} >/dev/null 2>&1"
end
' "$CI_WORKFLOW" "$@") || fail "could not resolve the Repo invariants steps"
  (cd "$sandbox" && RUNNER_TEMP="$sandbox/runner-temp" GITHUB_PATH="$sandbox/github-path" bash -c "$script")
  cat "$sandbox/calls.log"
  sed 's/^/GITHUB_PATH /' "$sandbox/github-path"
}

# The blocking CI secret scan must see the commits each event adds: a pull
# request scans its base..head and a main push scans before..sha, after a
# full-history checkout and the pinned gitleaks install put on PATH. The
# expected calls come from bin/fm-secret-scan.sh's documented modes and
# GitHub's event payload fields; distinct SHAs catch a swapped variable.
test_invariants_secret_scan_reads_the_event_range() {
  local sandbox out want
  sandbox="$TMP_ROOT/invariants-pr"
  out=$(run_invariants_steps "$sandbox" event=pull_request association=OWNER head=kunchenguid/firstmate \
    base_sha=1111111 head_sha=2222222 before=3333333 sha=4444444) || fail "Repo invariants steps did not resolve"
  want="install-gitleaks $sandbox/runner-temp/bin
secret-scan --range 1111111..2222222
GITHUB_PATH $sandbox/runner-temp/bin"
  [ "$out" = "$want" ] || fail "pull_request: the invariants job must install gitleaks onto PATH, then scan base..head"$'\n'"got:"$'\n'"$out"$'\n'"want:"$'\n'"$want"
  sandbox="$TMP_ROOT/invariants-push"
  out=$(run_invariants_steps "$sandbox" event=push \
    base_sha=1111111 head_sha=2222222 before=3333333 sha=4444444) || fail "Repo invariants steps did not resolve"
  want="install-gitleaks $sandbox/runner-temp/bin
secret-scan --push-range 3333333 4444444
GITHUB_PATH $sandbox/runner-temp/bin"
  [ "$out" = "$want" ] || fail "push: the invariants job must install gitleaks onto PATH, then scan before..sha"$'\n'"got:"$'\n'"$out"$'\n'"want:"$'\n'"$want"
  pass "the Repo invariants secret scan checks out full history, installs gitleaks, and scans exactly the commits each event adds"
}

# .github/required-checks.list is what bin/fm-pr-merge.sh requires before a
# guarded merge: a listed context no workflow produces blocks every merge, and
# a produced context that is not listed is not required. Compare the list with
# the contexts ci.yml (matrix-expanded, on a main push where every job runs)
# and no-mistakes-required.yml publish, in both directions.
test_required_checks_list_matches_workflow_contexts() {
  local list produced extra missing
  list=$(sed -e '/^[[:space:]]*#/d' -e '/^[[:space:]]*$/d' "$ROOT/.github/required-checks.list" | sort -u) \
    || fail "could not read .github/required-checks.list"
  produced=$({
    published_checks event=push | cut -f1
    ruby -ryaml -e 'YAML.load_file(ARGV[0]).fetch("jobs").each { |id, job| puts job.fetch("name", id) }' \
      "$ROOT/.github/workflows/no-mistakes-required.yml"
  } | sort -u) || fail "could not derive the workflow job contexts"
  [ -n "$produced" ] || fail "no workflow job contexts were derived"
  extra=$(comm -23 <(printf '%s\n' "$list") <(printf '%s\n' "$produced"))
  missing=$(comm -13 <(printf '%s\n' "$list") <(printf '%s\n' "$produced"))
  [ -z "$extra" ] || fail "required-checks.list names contexts no workflow produces (they would block every merge):"$'\n'"$extra"
  [ -z "$missing" ] || fail "workflow contexts missing from required-checks.list (they are not required):"$'\n'"$missing"
  pass "required-checks.list names exactly the contexts ci.yml and no-mistakes-required.yml produce"
}

test_ci_matrices_match_executable_partitions() {
  ruby -ryaml -ropen3 -rshellwords - "$CI_WORKFLOW" "$ROOT" <<'RUBY' || fail "CI partition contract"
jobs = YAML.load_file(ARGV[0]).fetch("jobs")
root = ARGV[1]
serial = jobs.fetch("tests-portable-serial").fetch("strategy")
raise "serial failures must not cancel other shards" unless serial.fetch("fail-fast") == false
matrix = serial.fetch("matrix")
raise "unexpected serial dimensions" unless matrix.keys == ["shard"]
shards = matrix.fetch("shard")
lanes, status = Open3.capture2(File.join(root, "bin/fm-test-run.sh"), "--list-lanes")
raise "cannot list runner lanes" unless status.success?
actual = lanes.lines.map(&:strip).select { |l| l.match?(/\Aportable-serial-\d+of\d+\z/) }
expected = shards.map { |s| "portable-serial-#{s}of#{shards.length}" }
raise "CI matrix and runner disagree" unless actual.sort == expected.sort
lint = jobs.fetch("lint").fetch("strategy")
raise "lint failures must not cancel another partition" unless lint.fetch("fail-fast") == false
matrix = lint.fetch("matrix")
raise "unexpected lint dimensions" unless matrix.keys == ["partition"]
parts = matrix.fetch("partition")
raise "lint partitions must be 1..n so each Lint <k> context exists" unless parts == (1..parts.length).to_a
roots = parts.flat_map do |p|
  output, result = Open3.capture2(File.join(root, "bin/fm-lint.sh"), "--partition", "#{p}of#{parts.length}", "--list-files")
  raise "unsupported lint partition" unless result.success?
  output.lines.map(&:strip)
end
# The lane that holds the Pi typecheck test must run with the guard that turns
# its missing-prerequisite skip into a failure, whichever lane it is assigned to.
pi_test = "tests/fm-pi-primary-types.test.sh"
holders = (1..3).select do |n|
  out, st = Open3.capture2(File.join(root, "bin/fm-test-run.sh"), "--list", "--lane", "portable-parallel-#{n}")
  raise "cannot list portable parallel lane #{n}" unless st.success?
  out.lines.map(&:strip).include?(pi_test)
end
raise "the Pi typecheck test must be in exactly one parallel lane" unless holders.length == 1
guard = "Pi extension typecheck prerequisite not found"
proven_out, st = Open3.capture2(File.join(root, "bin/fm-test-isolation-proof.sh"), "--list")
raise "cannot list the proven-isolated set" unless st.success?
proven = proven_out.lines.map(&:strip)
(1..3).each do |n|
  steps = jobs.fetch("tests-portable-parallel-#{n}").fetch("steps")
  run = steps.map { |step| step["run"].to_s }.find { |r| r.include?("--lane portable-parallel-#{n}") }
  raise "parallel lane #{n} has no runner step" unless run
  words = Shellwords.split(run.gsub("\\\n", " "))
  args = words.drop(words.index("bin/fm-test-run.sh") + 1).take_while { |w| !["&&", ";", "||", "|"].include?(w) }
  opts = {}
  i = 0
  while i < args.length
    raise "lane #{n} runner argument #{args[i]} is not an option" unless args[i].start_with?("--")
    opts[args[i]] = args[i + 1]
    i += 2
  end
  raise "parallel lane #{n} must name its own lane" unless opts["--lane"] == "portable-parallel-#{n}"
  raise "parallel lane #{n} must run its scripts two at a time" unless opts["--jobs"] == "2"
  check = args.dup
  j = check.index("--json")
  check.slice!(j, 2) if j
  # List mode parses the CI arguments and resolves the selection; it does not run --jobs admission.
  scheduled, st = Open3.capture2(File.join(root, "bin/fm-test-run.sh"), *check, "--list-scheduled")
  raise "runner cannot parse or select with the CI arguments of parallel lane #{n}" unless st.success?
  members, st = Open3.capture2(File.join(root, "bin/fm-test-run.sh"), "--list", "--lane", "portable-parallel-#{n}")
  raise "cannot list portable parallel lane #{n}" unless st.success?
  raise "CI arguments of lane #{n} schedule other scripts than the lane" unless scheduled.lines.map(&:strip).sort == members.lines.map(&:strip).sort
  # List mode exits before the runner's --jobs admission, so admission is checked here against the published proven-isolated set.
  unproven = members.lines.map(&:strip) - proven
  raise "lane #{n} runs --jobs 2 over unproven scripts: #{unproven.join(' ')}" unless unproven.empty?
  guarded = opts["--fail-on-gate-skip"] == guard
  raise "lane #{n} guard mismatch: lane holding the Pi test must carry the gate-skip guard and no other may" unless guarded == holders.include?(n)
end
canonical, result = Open3.capture2({"CI" => "true"}, File.join(root, "bin/fm-lint.sh"), "--list-files")
raise "lint matrix loses or duplicates canonical roots" unless result.success? && roots.sort == canonical.lines.map(&:strip).sort
RUBY
  pass "CI matrices cover every executable serial lane and canonical lint root exactly once"
}

test_ci_keeps_the_timecap_safeguards() {
  ruby -ryaml - "$CI_WORKFLOW" <<'RUBY' || fail "CI timecap safeguards"
doc = YAML.load_file(ARGV[0])
jobs = doc.fetch("jobs")
lint = jobs.fetch("lint")
raise "lint timeout-minutes must stay 30" unless lint.fetch("timeout-minutes") == 30
raise "lint matrix must be seven partitions" unless lint.fetch("strategy").fetch("matrix").fetch("partition") == [1, 2, 3, 4, 5, 6, 7]
steps = lint.fetch("steps")
raise "lint must cache pinned tools" unless steps.any? { |s| s["uses"].to_s.start_with?("actions/cache@") }
cache = steps.find { |s| s["uses"].to_s.start_with?("actions/cache@") } or raise "lint cache step missing"
key = cache.dig("with", "key").to_s
installer_hash = "hashFiles('bin/fm-install-shellcheck.sh', 'bin/fm-install-actionlint.sh')"
raise "lint tool cache key must hash the installer scripts" unless key.include?(installer_hash)
raise "lint tool cache key must include runner.os and runner.arch" unless key.include?("runner.os") && key.include?("runner.arch")
raise "lint tool cache key must not hardcode checksums" if key.match?(/[0-9a-f]{64}/)
raise "lint checkout must fetch full history for --changed" unless steps.any? { |s|
  s["uses"].to_s.include?("actions/checkout@") && s.dig("with", "fetch-depth") == 0
}
lint_run = steps.find { |s| s["name"] == "Lint canonical partition" } or raise "lint step missing"
raise "PR lint must pass --changed" unless lint_run.fetch("run").include?("--changed")
raise "lint must keep FM_LINT_JOBS=1" unless lint_run.dig("env", "FM_LINT_JOBS") == "1"

serial = jobs.fetch("tests-portable-serial")
raise "serial timeout-minutes must stay 30" unless serial.fetch("timeout-minutes") == 30
shards = serial.fetch("strategy").fetch("matrix").fetch("shard")
raise "serial matrix must be 21 shards" unless shards == (1..21).to_a

%w[tests-portable-parallel-1 tests-portable-parallel-2 tests-portable-parallel-3 tests-portable-serial].each do |name|
  job = jobs.fetch(name)
  raise "#{name} timeout-minutes must stay 30" unless job.fetch("timeout-minutes") == 30
  job_steps = job.fetch("steps")
  tool_cache = job_steps.find { |s|
    s["uses"].to_s.start_with?("actions/cache@") && s.dig("with", "path").to_s.include?("fm-ci-tools")
  } or raise "#{name} must cache pinned tools"
  raise "#{name} tool cache key must hash the installer scripts" unless tool_cache.dig("with", "key").to_s.include?(installer_hash)
end

%w[tests-portable-parallel-1 tests-portable-parallel-2 tests-portable-parallel-3].each do |name|
  job = jobs.fetch(name)
  run = job.fetch("steps").find { |s| s["run"].to_s.include?("fm-test-run.sh --lane") } or raise "#{name} run step missing"
  raise "#{name} must run with --jobs 2" unless run.fetch("run").include?("--jobs 2")
end

agg = jobs.fetch("tests-timing-aggregate")
raise "timing aggregate must depend on lint" unless Array(agg["needs"]).include?("lint")
agg_run = agg.fetch("steps").find { |s| s["run"].to_s.include?("fm-ci-budget-warn.sh") } or raise "budget warn step missing"
raise "budget warn must stay a warning, not a failing gate" if agg_run["continue-on-error"]
lint_up = lint.fetch("steps").find { |s| s["name"] == "Upload lint telemetry" } or raise "lint telemetry upload missing"
raise "lint telemetry upload must not fail the lint job when a partition has no files" unless lint_up.dig("with", "if-no-files-found") == "warn"
raise "lint telemetry download must stay a hard dependency of the aggregate" unless agg.fetch("steps").any? { |s| s["name"] == "Download lint telemetry" }

jobs.each do |name, job|
  next unless job.is_a?(Hash)
  raise "#{name} must not set continue-on-error" if job["continue-on-error"]
  Array(job["steps"]).each do |step|
    raise "#{name} step must not set continue-on-error" if step.is_a?(Hash) && step["continue-on-error"]
  end
end
RUBY
  pass "CI keeps its packing layout, 30-minute caps, tool and lint caches, and warning-only budget check"
}

# The select job's outputs drive the PR-narrow wiring. The selector's own
# output (run on a push, where every key is printed) is the oracle for which
# outputs exist; each step condition must read one of them, the stock macOS
# Bash steps must read the output named for their work, and the changed lane
# must keep the tmux and Pi gate-skip guards its sibling lanes carry.
test_changed_selection_wiring() {
  local keys
  keys=$("$ROOT/bin/fm-ci-select.sh" push | cut -d= -f1 | grep -vx reason | sort | tr '\n' ' ') \
    || fail "could not run bin/fm-ci-select.sh"
  ruby -ryaml -rshellwords - "$CI_WORKFLOW" "$keys" <<'RUBY' || fail "changed-selection wiring"
jobs = YAML.load_file(ARGV[0]).fetch("jobs")
emitted = ARGV[1].split.sort
select = jobs.fetch("select")
outputs = select.fetch("outputs")
raise "select outputs #{outputs.keys.sort} differ from the selector's #{emitted}" unless outputs.keys.sort == emitted
outputs.each do |k, v|
  raise "select output #{k} must read steps.select.outputs.#{k}" unless v.to_s.gsub(/\s/, "") == "${{steps.select.outputs.#{k}}}"
end
jobs.each do |name, job|
  ([job] + job.fetch("steps", [])).each do |item|
    item["if"].to_s.scan(/needs\.select\.outputs\.(\w+)/).flatten.each do |ref|
      raise "#{name} reads undeclared select output #{ref}" unless outputs.key?(ref)
    end
  end
end
macos = jobs.fetch("macos-stock-bash").fetch("steps")
cond = ->(out) { "${{ needs.select.outputs.#{out} == 'true' }}" }
parse = macos.select { |s| s["run"].to_s.include?("fm-lint.sh --list-files") }
raise "macos-stock-bash needs exactly one parse sweep step" unless parse.length == 1
raise "the parse sweep must run on stock_parse" unless parse[0]["if"] == cond.("stock_parse")
suites = macos.select { |s| s["run"].to_s.include?("fm-test-tap-verify.sh") }
raise "macos-stock-bash has no stock-bash suite step" if suites.empty?
suites.each { |s| raise "stock-bash suites must run on stock_suites" unless s["if"] == cond.("stock_suites") }
changed = jobs.fetch("tests-changed").fetch("steps")
run = changed.find { |s| s["run"].to_s.include?("bin/fm-test-run.sh") } or raise "tests-changed has no runner step"
words = Shellwords.split(run["run"].gsub("\\\n", " "))
args = words.drop(words.index("bin/fm-test-run.sh") + 1)
raise "tests-changed must run --changed" unless args.include?("--changed")
i = args.index("--fail-on-gate-skip")
raise "tests-changed must carry the Pi gate-skip guard" unless i && args[i + 1] == "Pi extension typecheck prerequisite not found"
tmux = changed.find { |s| s["run"].to_s.include?("command -v tmux") } or raise "tests-changed must require tmux"
raise "the tmux check must run whenever the changed tests run" unless tmux["if"] == run["if"]
RUBY
  pass "select outputs, stock macOS Bash step conditions and changed-lane guards stay wired"
}

# A lane cancelled at its limit must name the script it was running and keep
# its process tree (bin/fm-ci-hang-watch.sh). In each watched job the start
# step must run whenever the runner step does and come before it, and the
# report step must come after it and run exactly when the job did not succeed,
# cancellation included. Both step scripts are then executed as the runner
# would run them: the start step must hand fm-test-run.sh its journal path
# through GITHUB_ENV, and the report step must read that same directory.
test_hang_watcher_is_wired_into_each_watched_job() {
  local body plan job start report env_file temp journal out
  body=$(cat <<'RUBY'
doc = YAML.load_file(ARGV[0])
jobs = doc.fetch("jobs")
base = simulated_context(doc.fetch("name"), ["event=push"])
%w[test-coverage tests-portable-parallel-1 tests-portable-parallel-2 tests-portable-parallel-3 tests-portable-serial].each do |id|
  steps = jobs.fetch(id).fetch("steps")
  find = lambda do |what, &match|
    hits = steps.each_index.select { |i| match.(steps[i]["run"].to_s) }
    raise "#{id} needs exactly one #{what} step, found #{hits.length}" unless hits.length == 1
    hits.first
  end
  runner = find.("fm-test-run.sh") { |r| r.include?("bin/fm-test-run.sh") }
  start = find.("hang-watch start") { |r| Shellwords.split(r).first(2) == ["bin/fm-ci-hang-watch.sh", "start"] }
  report = find.("hang-watch report") { |r| Shellwords.split(r).first(2) == ["bin/fm-ci-hang-watch.sh", "report"] }
  raise "#{id}: the hang watcher must start before the runner step" unless start < runner
  raise "#{id}: the report step must follow the runner step" unless report > runner
  %w[true false].product(%w[success failure cancelled]).each do |full, status|
    ctx = base.merge("needs.select.outputs.full" => full, "needs.status" => status, "job.status" => status)
    runs = ->(i) { Expression.condition(steps[i]["if"], ctx.merge("needs.status" => "success", "job.status" => "success")) }
    raise "#{id}: the hang watcher must start whenever the runner step runs (full=#{full})" unless runs.(start) == runs.(runner)
    want = runs.(runner) && status != "success"
    got = Expression.condition(steps[report]["if"], ctx)
    raise "#{id}: the report step must run only when the job did not succeed (full=#{full} job=#{status}: got #{got})" unless got == want
  end
  puts [id, steps[start]["run"], steps[report]["run"]].map(&:strip).join("\t")
end
RUBY
)
  plan=$(ruby -ryaml -rshellwords -e "$EXPRESSION_RUBY" -e "$CONTEXT_RUBY" -e "$body" "$CI_WORKFLOW") \
    || fail "hang watcher wiring"
  [ "$(printf '%s\n' "$plan" | grep -c .)" = 5 ] || fail "expected five watched jobs, got: $plan"
  while IFS=$'\t' read -r job start report; do
    temp="$TMP_ROOT/hang-$job"
    env_file="$temp/github-env"
    mkdir -p "$temp" || fail "could not create $temp"
    : >"$env_file"
    (cd "$ROOT" && RUNNER_TEMP="$temp" GITHUB_ENV="$env_file" bash -ec "$start") \
      || fail "$job: the start step failed"
    # shellcheck disable=SC2016  # $1 expands in the inner shell
    timeout 10 bash -c 'until [ -s "$1" ]; do sleep 0.1; done' _ "$temp/fm-hang/watch.pid" \
      || fail "$job: the hang watcher never recorded its pid"
    journal=$(sed -n 's/^FM_TEST_PROGRESS_FILE=//p' "$env_file")
    [ -n "$journal" ] && [ -f "$journal" ] \
      || { (cd "$ROOT" && RUNNER_TEMP="$temp" bash -ec "$report") >/dev/null 2>&1
           fail "$job: the start step must export FM_TEST_PROGRESS_FILE through GITHUB_ENV, got: $(cat "$env_file")"; }
    printf 'begin\t%s\ttests/hang-probe.test.sh\n' "$(date +%s)" >>"$journal"
    out=$(cd "$ROOT" && RUNNER_TEMP="$temp" bash -ec "$report" 2>&1) \
      || fail "$job: the report step failed"
    printf '%s\n' "$out" | grep -q '^FM_CI_RUNNING script=tests/hang-probe.test.sh ' \
      || fail "$job: the report step must read the journal the start step exported"$'\n'"$out"
  done <<<"$plan"
  pass "each watched job starts the hang watcher before its runner and reports when it does not succeed"
}

test_required_checks_list_matches_workflow_contexts
test_hang_watcher_is_wired_into_each_watched_job
test_changed_selection_wiring
test_ci_matrices_match_executable_partitions
test_ci_keeps_the_timecap_safeguards
test_invariants_secret_scan_reads_the_event_range
test_pr_pushes_supersede_within_one_pr
test_separate_prs_do_not_cancel_each_other
test_main_pushes_keep_only_the_newest_run
test_only_the_full_ci_label_joins_the_pr_group
test_outside_pr_without_label_runs_only_quick_checks
test_full_ci_label_runs_the_whole_suite
test_trusted_runs_are_unchanged
test_unrelated_label_starts_no_job
test_late_unrelated_label_run_never_masks_a_full_ci_pass
test_unrelated_label_never_masks_an_earlier_failure
test_fork_switches_are_opt_in
test_nightly_schedule_has_its_own_concurrency_group
test_linux_jobs_follow_the_runs_on_variable
test_lint_job_follows_its_own_runs_on_variable
test_npm_jobs_set_up_a_pinned_node_first
test_timing_aggregate_still_runs_after_a_failed_lane
test_every_job_has_a_finite_timeout
test_every_job_belongs_to_exactly_one_timeout_tier
test_fast_tier_shares_one_short_tripwire
test_normal_tier_shares_one_budget
test_heavy_tier_keeps_a_step_tripwire_under_a_job_backstop
test_serial_shard_step_tripwire_leaves_room_to_report
test_serial_shard_uploads_hang_evidence
