# Contributing

Thanks for wanting to contribute.
One rule up front:

**Human-authored pull requests targeting `main` must be raised through [`no-mistakes`](https://github.com/kunchenguid/no-mistakes).**
We require this to reduce the maintainer's burden of reviewing and merging contributions.

`no-mistakes` puts a local git proxy in front of your real remote.
Pushing through it runs an AI-driven review/test/lint pipeline in an isolated worktree, forwards the push upstream only after every check passes, and opens a clean PR automatically.

A GitHub Actions check (`Require no-mistakes`) runs on PRs targeting `main` or a stacked `fm/**` branch and requires both the deterministic signature and a parseable structured attestation from no-mistakes v1.46.0 or newer.
The attestation must bind to the current PR head commit and report the review, test, and document steps as completed, so a stale attestation, a missing `head_sha`, or a skipped required step fails.
It evaluates every PR opening and body edit independently, reruns after head synchronization or reopening, and prevents a later edit from replacing an earlier pending compliance check.
GitHub Actions and Dependabot are exempt so their automation keeps working, but other contributor PRs that do not satisfy the attestation contract will not be reviewed or merged.

## Workflow

1. Fork the repo, then clone the parent repo or set your local `origin` back to the parent (`git@github.com:kunchenguid/firstmate.git`).
2. Create a branch and make your changes.
3. Initialize the gate with your fork as the push target: `no-mistakes init --fork-url git@github.com:<you>/firstmate.git` (contributing to firstmate requires **no-mistakes v1.46.0+** for structured attestation; without a fork, plain `no-mistakes init` still works for maintainers with push access).
4. Commit your changes.
5. Push through the gate instead of pushing to `origin`:

   ```sh
   git push no-mistakes
   ```

6. Run `no-mistakes` to attach to the pipeline, watch findings, authorize auto-fixes, and review ask-user findings as needed.
   Follow the installed no-mistakes version's SKILL.md and live `axi` help for gate mechanics.
7. Once the pipeline passes, it pushes the branch to your fork and opens the PR against the parent repo for you.

### The `full-ci` label

CI on a pull request from an author without write access runs only the quick checks at first: `Test coverage guard`, `Repo invariants`, and the no-mistakes body check.
Lint and the behavior suites wait for a maintainer, or the maintainer's fleet, to add the `full-ci` label when the pull request is picked up for review.
Until then the `Full suite` check fails with a message naming the label; that is expected and needs no action from you.
Adding the label runs the pull request's full suite, and every later push to that pull request runs it again.
This keeps the repository's public CI within GitHub's limit on jobs running at once, while no-mistakes already reviews, tests, and lints your change locally.
Pull requests from this repository's own branches or from authors with write access run their tests without the label, the full suite or only the changed tests as described under [Maintaining required checks](#maintaining-required-checks); the label makes them run the full suite.

See the [no-mistakes quick start](https://kunchenguid.github.io/no-mistakes/start-here/quick-start/) for the full first-run walkthrough.

## Agent-driven contributions

Before dispatching an agent-driven contribution, follow the [Firstmate role and task-consent policy](docs/configuration/home-and-state.md#firstmate-role-configfirstmate-role); clone-and-run use alone grants no publication authority.

## Maintaining required checks

No GitHub ruleset or branch protection is configured on main today, so GitHub itself requires no check.
The merge gate is `bin/fm-pr-merge.sh`: it refuses a merge while any check reported at the exact head is red, cancelled or still pending.
It also refuses a check the forge requires for the base branch that never reported, which today means none.
Its own list closes that gap: [`.github/required-checks.list`](.github/required-checks.list) names the job contexts that every merge must see green, one per line, with blank lines and `#` comment lines ignored.
The script reads that file from the base branch of the pull request (for a `--stack` merge, the stack's trunk), never from the pull request head, and a listed context that has not reported at the head refuses the merge and is named in the refusal.
An attended `--allow-missing <context>` waives exactly one listed context by name, a base branch without the file keeps the forge-only behavior, and a file that cannot be read refuses the merge.
An added job can be listed in the same pull request that adds it, because the base list does not name it yet.
To rename or retire a listed job, first remove the old name from the list in its own pull request, which merges because the old job still reports, and then change the job.
A GitHub ruleset would add forge-side enforcement and is a repository-settings change, separate from committing workflow YAML and from the list above.
When such a ruleset is created, preserve any existing pull-request, merge-method, linear-history, deletion, non-fast-forward, and administrator-bypass settings.
Add required status checks with `strict_required_status_checks_policy: false`; a main update alone must not force a branch update and retest.
Bind the checks to the GitHub Actions app already producing them, rather than accepting the same context from any integration.
No new app installation or manual runner setup is needed for that setting.

The listed contexts are the actual job contexts: `Full suite`, the `Lint`, `Behavior portable` and other lane jobs, and `PR must be raised via no-mistakes`.
`tests/fm-ci-workflow.test.sh` fails when the list and the job contexts that `ci.yml` and `no-mistakes-required.yml` produce differ in either direction, so keep the two in step.
The last listed name is the compliance job context, not its workflow title; its existing automation exceptions remain unchanged.
The timing aggregate is not a substitute for individual jobs because it can succeed while collecting evidence from a failed run.
The individual lanes skip on an outside pull request until it has the `full-ci` label, and a skipped job satisfies a required check, so `Full suite` must be listed too: it fails until the label is on and whenever a lane failed or was cancelled.
On a pull request, `Select tests` (`bin/fm-ci-select.sh`) picks the narrow run: only `bin/fm-test-run.sh --changed` runs, in `Behavior tests (changed)`, and every lane job still reports its own name with its steps skipped, because a lane that never starts would leave its required context pending. Main pushes and the nightly schedule run the full suite, and so does any pull request that carries the `full-ci` label, changes CI or test plumbing, has an unmapped path, reaches the real-Herdr or hc families, or selects scripts whose summed duration hints exceed the 1260000 ms cap that fits one runner. On a narrow pull request, `Stock macOS Bash snapshot compatibility` runs its Bash 3.2 parse sweep when a shell file changed and its stock-bash suites when `bin/fm-test-tap-verify.sh`, one of those suites, or `bin/fm-wake-lib.sh` changed.

Apply the ruleset only after the corresponding workflow is green and landed, confirming exact names and the Actions integration id from real checks first.
Snapshot the current ruleset, amend or create the rule with the authenticated GitHub API or settings UI, and read back both the ruleset and effective branch rules.
Verify missing or red checks prevent ordinary merging without creating a test merge; administrator override intentionally remains available.
Coordinate any workflow rollback with its required-check names so a retired check cannot leave ordinary merges waiting forever.

## Repo conventions

- This repo is a template for running a firstmate orchestrator agent.
  [`AGENTS.md`](AGENTS.md) owns the supervisor contract, role boundary, and bundled firstmate skill triggers; `CLAUDE.md` is a real `@AGENTS.md` pointer to it, and `.claude/skills` is a symlink to `.agents/skills`.
- Only shared material is tracked: `AGENTS.md`, `README.md`, `CONTRIBUTING.md`, `.tasks.toml`, `.github/workflows/`, `bin/`, `.agents/skills/`, and `skills/`.
  `.agents/skills/` holds agent-loaded skills that assume a live firstmate home and carry `metadata.internal: true` so installers such as [skills.sh](https://skills.sh) hide them from discovery; `skills/` holds standalone, installer-facing public skills with no firstmate dependency (see [Two-tier skill layout](docs/configuration/built-in-skills.md#two-tier-skill-layout)).
  `.claude/mods/` holds Claude Code mods, plugins whose behavior lives in one function-hooks module; each is reached through an `.agents/skills/<mod>` symlink because Claude Code adopts project plugins only from `.claude/skills`, carries no `SKILL.md` so every other harness's skill loader ignores that entry, and imports only files physically inside its own folder because Claude Code refuses anything else.
  A module may load through `CLAUDE_CODE_ENABLE_FUNCTION_HOOKS` or Claude Code's `tengu_plugin_hooks_modules` rollout flag, but the Calm mod activates only when `CLAUDE_CODE_ENABLE_FUNCTION_HOOKS` is exactly `1` and is otherwise a complete no-op; Firstmate never sets that variable in any settings file, and [`docs/calm.md`](docs/calm.md) owns the contract.
  Everything personal to one captain's fleet (`.env`, `data/`, `state/`, `config/`, `projects/`, `.no-mistakes/`) is gitignored; never commit it.
  The root `.tasks.toml` is tracked `tasks-axi` config for `data/backlog.md`; compatible `tasks-axi` is the default backend for routine backlog mutations, with the compatibility definition owned by [`docs/configuration/backlog-and-decisions.md`](docs/configuration/backlog-and-decisions.md) ("Backlog backend").
  A local `config/backlog-backend=manual` opt-out forces firstmate's routine backlog updates to hand-editing and stays gitignored; validated secondmate handoffs still delegate through `tasks-axi mv`.
  A local `config/backend` file stays gitignored; [runtime backend configuration](docs/configuration/runtime-backend.md#runtime-backend-configbackend--fm_backend) owns supported values, selection, and limits.
  It does not make `data/` tracked.
- Shell helpers in `bin/` are plain bash.
  Each starts with a usage header comment; keep it accurate when you change behavior.
  Test scripts and helpers in `tests/` are plain bash too.
  `bin/fm-lint.sh` must pass: it is the single owner of the lint definition (the shellcheck file set, config, pinned shellcheck version, pinned actionlint workflow lint, the backend-purity check rejecting direct Beads CLI calls in core `bin/` scripts, and the stricter ratchet check enforced on every shell file not listed in `bin/fm-lint-ratchet.exceptions`; `bin/fm-lint-ratchet.sh` owns moving files off that list, and the byte-pin check that keeps `AGENTS.md` and `CLAUDE.md` under `docs/instruction-size-pins.json`; `bin/fm-instruction-size-check.sh` owns that check).
  CI pull requests lint changed canonical files with full source-aware analysis (upgrading to the full set when lint tooling changes); main pushes keep the full canonical gate across seven partitions.
  The no-mistakes pre-push gate uses its context-selected default.
  `docs/fm-test-portable-shards.md` owns partition verification and performance evidence.
  Its header and `--help` output own the exact local lint modes, file-set selection, and analysis flags.
  A malformed `.github/workflows/*.yml`, including a self-broken `ci.yml`, fails that local lint path before merge because a broken workflow cannot report its own breakage.
  It pins one exact shellcheck version and one exact actionlint version and refuses to run under any other.
  Print the shellcheck pin with `bin/fm-lint.sh --required-version` and the actionlint pin with `bin/fm-lint-workflows.sh --required-version`.
  Use `bin/fm-install-shellcheck.sh` and `bin/fm-install-actionlint.sh` to install those exact builds locally; each installer's header owns its destination usage and supported platforms.
- Harness-adapter ownership spans detection in `bin/fm-harness.sh`, launch and hook mechanics in `bin/fm-spawn.sh`, spawn-time Claude workspace-trust and external-CLAUDE.md-import pre-approval in `bin/fm-claude-trust.sh`, semantic busy sources and trust gates in `bin/fm-busy-lib.sh`, delivery-only rendered guards in `bin/fm-composer-lib.sh`, cleanup in `bin/fm-teardown.sh`, and facts in the skill tree rooted at `.agents/skills/harness-adapters/SKILL.md`; the `firstmate-coding-guidelines` skill owns the validation policy for checks that depend on those harnesses.
- Changes to runtime session backends (`bin/fm-backend.sh`, `bin/backends/`, and the scripts that dispatch through them) keep current setup and limits in the relevant backend guide and active empirical evidence in [`docs/verification/runtime-backends.md`](docs/verification/runtime-backends.md).
- [`docs/documentation-audiences.md`](docs/documentation-audiences.md) and its machine-consumed inventory own prose classification; run `bin/fm-doc-audience-check.sh` after documentation changes.
- In Markdown, put each full sentence on its own line.
- `README.md` stays a concise overview plus pointers: it never carries a wall of inline detail.
  Route detail to the most specific `docs/` file (architecture, configuration, or a backend guide) and link to it instead.

## Development

Tracked changes to firstmate itself - `AGENTS.md`, `README.md`, `CONTRIBUTING.md`, `.tasks.toml`, `.github/workflows/`, `bin/`, `.agents/skills/`, and `skills/` - ship through the `no-mistakes` pipeline on a feature branch and require an explicit merge approval.
Before making any such change, load the agent-only `firstmate-coding-guidelines` skill (`.agents/skills/firstmate-coding-guidelines/SKILL.md`).
It has the knowledge-placement rules that keep `AGENTS.md` from regrowing after each diet pass.
Firstmate adds this skill's load line to firstmate-repo briefs by hand; the [coding-guidelines skill](.agents/skills/firstmate-coding-guidelines/SKILL.md#trigger-hygiene) owns the scaffold's detection limits.
A crewmate picking up such a brief should load the skill even if the brief predates this instruction.
When supervising live crewmates, keep firstmate's own long validation or build commands in the background so watcher wakes can still be handled.
Crewmate validation follows the installed no-mistakes version's SKILL.md and live `axi` help instead of duplicating gate mechanics in firstmate docs.
Firstmate's wrapper still matters: crewmates route every `ask-user` finding to firstmate, which applies `ask-user-authority`, and crewmates never pass `--yes` or `-y` because either flag bypasses that check and any required captain escalation.
[`docs/configuration.md`](docs/configuration/prs-and-pipeline.md#gate-defaults-no-mistakesyaml) owns the tracked `.no-mistakes.yaml` gate defaults.
The `firstmate-coding-guidelines` skill owns the rule that local no-mistakes Test stays intent-targeted rather than configuring `commands.test`.
Verify the same way the gate does: reach for `bin/fm-test-run.sh` with the subjects you care about rather than chaining `bash tests/a.test.sh && bash tests/b.test.sh`, because a list of script paths gets the same bounded concurrency as `--changed`.
The pipeline publishes that evidence itself, so never hand-commit `.no-mistakes/` paths onto a feature branch; CI rejects them as tracked personal fleet paths.

Check and test the toolbelt before pushing:

```sh
while IFS= read -r script; do /bin/bash -n "$script" || exit; done < <(bin/fm-lint.sh --list-files)   # syntax-check the shell surface fm-lint.sh will cover (changed files plus their source consumers locally, full set in CI/on main)
bin/fm-lint.sh   # lint that shell surface plus GitHub workflows via pinned actionlint; the single owner CI and the no-mistakes gate both run
bin/fm-test-run.sh tests/<subject>.test.sh   # one script (primary local focus path, timed)
bin/fm-test-run.sh tests/<a>.test.sh tests/<b>.test.sh   # several subjects at once: bounded automatic concurrency
bin/fm-test-run.sh --family pure-contract-unit   # ordinary family-scoped local path (serial, timed)
bin/fm-test-run.sh --changed   # normal changed-file-informed path with automatic bounded concurrency
bin/fm-test-run.sh --changed --jobs 1   # explicit serial override
bin/fm-test-run.sh --changed --max-wall-ms 300000   # same automatic path with a post-run five-minute result check
bin/fm-test-run.sh --proven-isolated --jobs 4   # explicit local parallel of the individually proven set
bin/fm-test-run.sh --lane portable-serial   # portable serial remainder (watcher/AFK/tmux/stateful)
bin/fm-test-run.sh --list-lanes   # discover exact lane names, including the current CI serial shards
bin/fm-test-run.sh --check-coverage   # prove portable shards + serial + serial shards + Herdr equal the full inventory
bin/fm-test-run.sh --all   # deliberate complete regression (optional local full walk; not no-mistakes Test)
bin/fm-test-linux.sh   # opt-in: run the tests changed on this branch in a Debian container with GNU userland (needs docker or podman)
bin/fm-test-isolation-proof.sh --list   # proven portable parallel candidate set
bin/fm-test-isolation-proof.sh --jobs 4 --json /tmp/fm-isolation-proof.json   # re-run the portable candidate proof
bin/fm-test-isolation-proof.sh --pool watcher-wake-lock --jobs 4   # re-run an admitted family proof
[ ! -L CLAUDE.md ] && cmp -s CLAUDE.md - <<'EOF'
<!-- Points Claude at AGENTS.md via import; edit AGENTS.md, not this file. -->
@AGENTS.md
EOF
[ "$(readlink .claude/skills)" = "../.agents/skills" ]
tmp=$(mktemp -d) && printf 'done: smoke\n' > "$tmp/smoke.status" && FM_STATE_OVERRIDE="$tmp" FM_SIGNAL_GRACE=1 FM_POLL=1 FM_HEARTBEAT=999999 bin/fm-watch-arm.sh  # watcher re-arm smoke test (prints arm status, then an actionable signal)
```

`bin/fm-test-run.sh` is the single owner of behavior-suite selection, portable CI lane composition, bounded concurrency admission, per-script timing markers, family totals, the coverage guard, and the optional JSON timing artifact.
Its header and `--help` own the flags, family labels, lanes, and changed-file map; this section only documents the entry points.
`bin/fm-test-isolation-proof.sh` remains the single owner of the portable candidate proof and reusable family proof harness; see `docs/fm-test-isolation-proof.md`.
Portable shard balance evidence lives in `docs/fm-test-portable-shards.md`.
`bin/fm-test-linux.sh` is optional and never part of CI: on macOS, run it before publishing a branch whose tests depend on `stat`, `date`, or process behavior, because BSD and GNU tools differ.
Its header owns selection, runtime detection, and exit codes.
Family selection is the ordinary local path; `--all` is deliberate full regression only.
CI owns broad regression across required portable parallel shards, the portable serial lane's separate-runner shards, the Herdr lane, lint, invariants, the coverage guard, and stock macOS Bash compatibility in [`.github/workflows/ci.yml`](.github/workflows/ci.yml).
Pushing a new head to a pull request cancels that pull request's still-running CI so only the current head is validated, and a newer push to `main` cancels the older `main` run so only the newest merge's run finishes; the workflow owns that contract, the `full-ci` gate described under [The `full-ci` label](#the-full-ci-label), and their rationale.
A fork can set the repository variable `FM_CI_SKIP_PUSH` to `1` to skip the push run of `CI`, and `FM_CI_SKIP_MACOS` to `1` to skip the stock macOS Bash job, without a tracked edit that drifts from upstream.
A scheduled nightly run does nothing unless the repository variable `FM_CI_NIGHTLY` is `1`; then it is a full run of `main`, so a fork that skips the push run still gets a daily check.
The stock macOS Bash job keeps its usual triggers unless `FM_CI_MACOS_SCOPE` is `nightly-main`, which limits it to `main` pushes and the nightly run.
A fork can set the repository variable `FM_CI_RUNS_ON` to a JSON string or array of runner labels (for example `["self-hosted","fm-ci"]`) to move every Linux job onto its own runners; unset, they run on `ubuntu-24.04`.
The lint job alone reads the repository variable `FM_CI_LINT_RUNS_ON` (same format) first, falling back to `FM_CI_RUNS_ON`, so a fork can give lint its own runner pool.
Only attach self-hosted runners to a private repository, because a public one would let outside pull requests run code on them.
Each skip is a job-level condition, so a skipped job reports success rather than leaving the pull request pending, and with none of these variables set every job runs on upstream and on every fork exactly as before.
Use `bin/fm-test-run.sh --list-lanes` for exact lane names and `--help` for `--jobs` rules and required gate-skip flags when reproducing a lane locally.
Leave the `sleep 0.1` cadence in the suites' bounded condition waits alone.
Those sleeps look like recoverable overhead - the watch-triage suite (`fm-watch-triage.test.sh`, `fm-watch-triage-pause.test.sh`, `fm-watch-triage-wedge-defer.test.sh`, and `fm-watch-triage-busy.test.sh`) issues about 1,900 of them, each paying a flat ~100ms scheduler wake-up penalty on macOS - but they are not overhead added to the clock; they are how a test waits for a subject that only moves on `fm-watch.sh`'s own `FM_POLL` cadence (one second by default; the pause suite and some busy-suite launches set 0.2 seconds).
Sampling less often does not remove that wait, it only delays detection: raising the interval to 0.5s and charging each sample proportionally measured the unsplit suite at 435s and 440s against 390s and 393s for the unchanged script, back to back on 2026-09-03, because each of its ~40 poll-cycle waits and ~73 process-exit waits paid up to half a second more.
Some of those loops are also catching a transient rather than waiting for a settled condition, so a coarser sample can step over the state they assert on.
Discover tests by listing `tests/*.test.sh`: each is a self-contained bash script named `<subject>.test.sh`, and its header comment describes what it covers, so pass one to `bin/fm-test-run.sh` to focus on a subject with canonical timing output.
Shared test helpers live in `tests/lib.sh` (reporters, temp roots, git fixtures), `tests/fixtures.sh` (fake toolchain and spawn-world builders), `tests/wake-helpers.sh`, `tests/secondmate-helpers.sh`, `tests/supervision-host-helpers.sh` (stub-engine fixtures for the split supervision-host suites), `tests/watch-triage-helpers.sh` (shared fixtures for the split watch-triage suites), `tests/captain-hold-helpers.sh` (shared fixtures for the split captain-hold suites), and `tests/git-config-helpers.sh` (fixture Git isolation from the host's global and system configuration and from an inherited repository location such as `GIT_DIR`, already sourced by `tests/lib.sh` and `tests/herdr-test-safety.sh`; a suite that sources neither must source it itself before its first Git operation so a direct invocation stays isolated).
Source those instead of copying a fake toolchain into a new suite.
Resolve every host tool a fixture execs with `command -v` instead of hardcoding a `/bin` path, and pass the result to the fake-tool shim either interpolated into the shim body (`tests/fm-backlog-atomicity.test.sh`) or through an environment variable (`tests/fm-watcher-lock.test.sh`): `/bin` holds only `sh` on some supported hosts, so a shim that execs a hardcoded `/bin/ln`, `/bin/rm`, or `/bin/ps` names a path that does not exist. The same host makes a `sleep` renamed through `exec -a` dispatch on `argv[0]` and exit at once, so a holder that only needs a distinguishing name gets it as a plain argument instead; keep `exec -a` only where `argv[0]` naming is itself the subject.
A fixture may shorten a production timeout to keep a failure path prompt, but never below what the real work inside that window costs on a loaded machine: a fork, an exec, a lock acquisition, a beacon publication, or a first-poll check.
Where a case's assertion is not about the timeout itself, give that window headroom over the measured loaded cost, and bound the test's own waiting with iteration-counted poll loops, which stretch under load where a wall-clock budget does not.
Supervision host and Stop-hook hand-back waits are the exception: use `wait_until_deadline` (a wall-clock budget well above the loaded hand-back cost, usually 60s and longer where a case's loaded work needs it, but always below any park bound the case relies on) so a timeout dumps `host.out`, `hook.out`/`hook.err`, the supervision-host log, health file, and a process tree.
Tests that need a real optional backend or an explicit opt-in (real herdr/zellij/cmux/paseo/rex/tern/hc smoke tests, the live Pi regression) skip themselves and print the tool or environment gate needed to enable them, so the portable suite remains safe on machines without those tools.
The complete [`tests/fm-watch-triage-pause.test.sh`](tests/fm-watch-triage-pause.test.sh) suite requires compatible `tasks-axi` on `PATH`, as specified in [Backlog backend](docs/configuration/backlog-and-decisions.md#backlog-backend-taskstoml--configbacklog-backend).
[`tests/rex-test-safety.sh`](tests/rex-test-safety.sh) owns the real-Rex suites' private-server isolation and capability gates.
The [Herdr backend guide](docs/herdr-backend.md#destructive-lab-safety) owns the lane's isolation boundary, while [runtime backend verification](docs/verification/runtime-backends.md#herdr) owns active empirical evidence; live harness credential tests remain opt-in.

## Questions

Open an issue, or talk to me on [Discord](https://discord.gg/Wsy2NpnZDu).
