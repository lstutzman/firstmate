# Firstmate portable test shards

`bin/fm-test-run.sh` owns portable lane composition and execution.
`bin/fm-test-isolation-proof.sh` owns the proven-isolated candidate set.
`tests/fm-test-ci-timings.tsv` holds the committed per-script CI duration hints the packer reads.

## Verification inputs

Balance hints come from serial runs of the real lanes on `ubuntu-24.04`.
The concurrent isolation proof in [fm-test-isolation-proof.md](fm-test-isolation-proof.md) establishes concurrency safety, not serial CI duration.
Local timings are not interchangeable with CI timings: platform and machine load can affect each script differently and change their relative weights.

`tests/fm-test-ci-timings.tsv` is the committed table the packer reads; the 2026-11-25 upstream sync moved the hints there from heredocs in `bin/fm-test-run.sh`.
It keeps this fork's own measured value for every script the fork measured, and upstream's value only for scripts the fork never measured (mostly real-Herdr members the portable lanes do not run).
The fork's measured durations are higher than upstream's for most shared scripts (for example `tests/fm-test-run.test.sh` 536229 ms against 328204 ms), so upstream's 15-minute packing target was not adopted; the budget is 1260000 ms (see the 2026-12-05 refresh below).
Failed or cancelled scripts are ignored, so a timeout does not become a packing weight.
Upstream split `tests/fm-captain-hold-lifecycle.test.sh` into itself and `tests/fm-captain-hold-teardown.test.sh`, and `tests/fm-watch-triage.test.sh` into itself and `tests/fm-watch-triage-busy.test.sh`.
The four split-member rows are the fork's measured parent duration divided in upstream's split proportions, pending a refresh from green CI.
The 2026-12-04 upstream sync adopted upstream's median hints (main CI runs 47097184207, 47088910373, 47083511760, 46952505319, 46917905059, 46836205214, 46804713521, refreshed 2026-12-03) for the eighteen scripts the fork had not measured and for the seven scripts upstream added.
`tests/fm-mail-check.test.sh` carries upstream's 24500 ms, its measured sample plus the budget timeouts its new `.env` cases wait out, pending a refresh from green CI.
Every other value stays this fork's own measurement.

The current portable serial hints use the mean successful `duration_ms` per script from fifteen pull-request CI runs on `lstutzman/firstmate` (49392394575, 49393267241, 49395760897, 49427316523, 49437749223, 49453699857, 49461718108, 49485865840, 49487179384, 49517656524, 49518873862, 49527224413, 49619631795, 49622827563, 49630066086), covering all 405 serial members; four members that had no hint now have one.
The slowest-of-runs figure used before would sum to 1279 s per shard, above the 1260 s packing budget, so the mean is the packing weight and the budget is unchanged.
The earlier hints (four main runs, 2026-12-05 to 2026-12-08) had drifted: the slowest of the 21 serial jobs ran 22.1 to 25.8 minutes (mean 23.2) while the model said 20.3, and the slowest shard's script time averaged 1365 s in a replay of those fifteen runs.
The 21 serial shards now model 1069 s each (every shard within a second), and the same replay puts the slowest shard at 1224 s mean, 1307 s worst; holding each run out of its own hints gives 1232 s mean and 1318 s worst.
That is about 140 s less wall time, with the same 21 shards and no workflow change; a 22nd shard would save about 50 s more and needs the `ci.yml` matrix edited.
`tests/fm-watch-triage.test.sh` (970 s median, 1275 s slowest) still sets the floor.
The portable parallel hints retain their previous values so the Pi typecheck stays in parallel shard 3, which has its required prerequisite check.
`tests/fm-watch-triage-pause.test.sh` is the one serial row refreshed after that window (FLEET-813).
It gained the control-park and job-wait cases on 2026-12-15 to 2026-12-17, so its 796430 ms hint modeled shard 3 at 1076 s while the shard ran 1338 s on a green run (50036750433) and timed out at the 27-minute step limit on run 50039575761, where that script alone took 1332300 ms.
That refresh set the row to 1096112 ms, the mean of six green runs that ran the current case set (50012995159, 50021337975, 50029140163, 50030629714, 50035501890, 50036750433), and cut the watcher poll in its launches from 1 s to 0.2 s.
After PR 615's three-at-a-time change, the row is now the mean of six green pull-request runs on 2026-12-19 (50432136729, 50459376572, 50476362087, 50496057817, 50524040598, 50541933866: 430800, 374170, 275954, 545121, 287435, 363810 ms), 379548 ms (FLEET-901).

The earlier 2026-12-05 portable serial refresh used twelve green runs on `lstutzman/firstmate` (47447627249, 47447581652, 47377862941, 47365347512, 47348165805, 47342596512, 47337375723, 47336954670, 47333406709, 47326824250, 47323975759, 47265184673), covering all 387 serial members at the time.
It used the slowest successful `duration_ms` per script from those runs' `fm-test-timing-portable-serial-*` artifacts and replaced the split-file, `tests/fm-mail-check.test.sh` and unhinted rows that were still estimates.
The previous hints modeled every one of the nineteen shards at 1127 s, but the same twelve runs summed the real script time of the slowest shard to 1285 to 1557 s, so the slowest shard ran 2.5 to 7 minutes above its model, and "Behavior portable serial 14" was cancelled at the 30-minute job limit in run 47379136824 (PR 437).
Job time is script time plus about 30 s of setup (measured on run 47447627249: 22 to 36 s over 19 jobs).
The lane moved from nineteen to twenty-one shards and the packing budget from 1400000 to 1260000 ms.
The hints from that refresh modeled the slowest shard at 1212 s (20.2 minutes), leaving about 9 minutes under the 30-minute limit.
A twenty-second shard would have saved only 49 s because `tests/fm-watch-triage.test.sh` (1161 s) set the floor.
`bin/fm-ci-select.sh` copies the budget as `CHANGED_MAX_EST_MS`, so a narrow pull request selection is capped at the same 21 minutes of script time.
Replaying each run's real durations against the 21-shard packing puts the slowest shard at 1207 s in the worst run and 1118 s at the median across runs; those figures share their samples with the hints, so they show the packing, not an out-of-sample forecast.
The portable serial hint table was refreshed on 2026-11-11 from eight green Ubuntu CI runs on `lstutzman/firstmate` (43033498585, 43035551247, 43040775586, 43048626902, 43054650715, 43060395564, 43065245021, 43071495585), covering all 349 serial members.
It holds the slowest successful `duration_ms` per script from those runs' `fm-test-timing-portable-serial-*` artifacts, with no local or provisional exception.
Six members joined the lane during that window and have fewer samples: two for `tests/fm-claude-tool-exclude-live.test.sh`, `tests/fm-lavish-url.test.sh`, `tests/fm-remote-herdr-identity.test.sh`, `tests/fm-stow-guard.test.sh`, and `tests/fm-supervision-host-herdr-live-e2e.test.sh`, and seven for `tests/fm-secret-scan.test.sh`.
The previous hints modeled the largest of fifteen shards at 20.6 minutes, while the slowest real serial job in those runs took 23.4 to 24.4 minutes, so the serial shards were the critical path of the whole run.
The same eight runs sum to about 297 minutes of median serial script time, and each job adds about 27 seconds of setup.
The lane moved from fifteen to nineteen shards: re-packing those hints and replaying each held-out run's real durations against it (hints from six runs, scored on the other two, all four ways) put the slowest shard at a median 17.9 and worst 19.1 minutes of job time, against 22.3 and 22.6 for fifteen shards.
Nineteen is the smallest count whose slowest shard falls below the longest indivisible member, `tests/fm-watch-triage.test.sh` (951 to 1122 s), plus setup; twenty modeled 17.3 and more shards only add setup time and runners, because that one script then sets the floor.
The earlier 2026-11-06 refresh used five runs (42259522502, 42252576912, 42249761061, 42243881424, 42238131810) and the 2026-11-02 refresh eight (41056282922, 41207534722, 41207547671, 41210211924, 41211333584, 41214986542, 41218007432, 41220570713).
The packing budget moved from 1200000 to 1400000 ms because `tests/fm-watch-triage.test.sh` alone once ran 1174-1351 s.

The parallel hint table was refreshed on 2026-11-07 from three green Ubuntu CI runs on `lstutzman/firstmate` (42307116729, 42306871627, 42300071367), using the slowest successful `duration_ms` per script from their `fm-test-timing-portable-parallel-*` artifacts, covering all 26 parallel members.
The 2026-09-30 hints had drifted: lane 2 ran about 25 minutes against lane 1's 19 while the hint sums matched within 0.1 percent, so lane 2 was the slowest job of the whole CI run.
The serial table before the 2026-11-02 refresh was refreshed on 2026-09-30 from five Ubuntu CI runs: [36583881812](https://github.com/kunchenguid/firstmate/actions/runs/36583881812), [36658498535](https://github.com/kunchenguid/firstmate/actions/runs/36658498535), [36663947738](https://github.com/kunchenguid/firstmate/actions/runs/36663947738), [36664663190](https://github.com/kunchenguid/firstmate/actions/runs/36664663190), and [36669175457](https://github.com/kunchenguid/firstmate/actions/runs/36669175457).
Use the slowest successful `duration_ms` per script across their uploaded portable timing artifacts and completed `FM_TEST_END` log markers, with two version/platform exceptions: the Windows hint below and the then pre-optimization session-start maximum.
All artifact records were cross-checked against the corresponding job's markers.
This covered all 24 parallel and 201 serial members at that refresh; an existing live-capability skip is a portable-runner measurement, not a timing claim for the unavailable live integration.
Observed maxima provide conservative packing weights, not an upper bound on future durations.
A passing coverage guard does not establish a healthy job duration; refresh the table from uploaded timing artifacts when a member grows or the lane gains scripts.

The native-Windows-only `tests/fm-pi-windows-shell-invocation.test.sh` is skipped by the portable CI shards, and the table records that Ubuntu skip duration.
Measure a real Windows duration through the focused Git Bash runner rather than a portable skip.

The supervision-host suite is four serial members so no one file occupies a whole CI shard: `tests/fm-supervision-host-drain.test.sh` (report, dispatch, BRANCH OUTCOMES), `tests/fm-supervision-host-hook.test.sh` (Claude Stop-hook re-arm and hand-back), `tests/fm-supervision-host.test.sh` (host loop wakes, closes, mirror, return), and `tests/fm-supervision-host-park.test.sh` (latch, park boundary, compaction, lock ownership).
The single file had run 1192918 ms alone in a serial shard in run [39642852135](https://github.com/kunchenguid/firstmate/actions/runs/39642852135) and was cancelled at the 30-minute job cap in run 39765114423.
The remote secondmate lifecycle suite is two serial members so neither fills a CI shard: `tests/fm-remote-secondmate-lifecycle-e2e.test.sh` (provisioning, spawn, inheritance, reply, liveness on the herdr route) and `tests/fm-remote-secondmate-lifecycle-rex-e2e.test.sh` (rex backend and retirement), sharing `tests/remote-secondmate-lifecycle-fixture.sh`.
The single file ran 1679557 ms in the cancelled 2026-11-07 CI shard (run [42419007195](https://github.com/lstutzman/firstmate/actions/runs/42419007195)).
The native-Windows-only `tests/fm-pi-windows-shell-invocation.test.sh` capability-skips on the portable Ubuntu shards, so its hint is that skip's duration; its native-Windows cost is measured through the focused Git Bash runner instead.
`test_portable_serial_packing_budget_boundary` pins every other fixture script to 1 ms, so packing exactly at the budget is accepted and one millisecond above it is refused even when real serial members have no hint.
`tests/fm-park.test.sh` and `tests/fm-arm-pretool-check.test.sh` are portable parallel members; their lane follows the packing.
The coverage-guard test owns modeled real-hint headroom under that budget.
Do not discount a local speedup from CI packing weights; refresh from CI artifacts instead.
`tests/fm-backend-t3code.test.sh` and `tests/fm-t3-mcp.test.sh` run in the portable parallel lanes, so their hints sit in `tests/fm-test-ci-timings.tsv` and follow the 2026-11-07 parallel refresh above: every case id the backend suite spawns carries a per-run suffix and its cleanup removes only the `$TMPDIR/fm-<id>` directories that run created, and both suites passed running concurrently with each other and beside another parallel suite (see [`fm-test-isolation-proof.md`](fm-test-isolation-proof.md)).

The table's header comments name the rows that are provisional estimates rather than CI samples; the next CI refresh replaces them.

The new `tests/fm-ask-freshness.test.sh` serial hint is provisionally 1000 ms, above the slowest of five successful local macOS arm64 `bin/fm-test-run.sh` samples (613-635 ms) on 2026-11-13, until the next CI refresh replaces it with an Ubuntu timing-artifact median.
The 2026-12-02 `tests/fm-abacusai-harness.test.sh` serial hint of 15000 ms is provisional pending a Linux CI measurement, lowered so the suite packs into the existing 19 serial shards; local runs took about 35000 ms on Linux arm64 and up to 46979 ms on macOS arm64.
The 2026-11-30 `tests/fm-abacusai-signals-live-e2e.test.sh` hint of 345 ms is the slowest of three skipped opt-in runs (328-345 ms) on a macOS arm64 host.
The 2026-12-18 `tests/fm-quarscope-harness.test.sh` serial hint of 12000 ms is provisional pending a Linux CI measurement; one local Linux WSL run measured 11643 ms.
The 2026-12-18 `tests/fm-quarscope-signals-live-e2e.test.sh` hint of 400 ms is the measured skipped opt-in run (394 ms) on that host.
Replace these provisional hints with Ubuntu timing-artifact maxima at the next CI refresh; this is not whole-shard CI timing evidence.

## Parallel lanes

The three parallel lanes use longest-processing-time assignment over those hints.
Two lanes modeled at 26 minutes of script time and ran 22 to 28 minutes of job time on CI, the slowest job of the whole run; three model at 17.4 minutes each with the same members.
[`tests/fm-pi-primary-types.test.sh`](../tests/fm-pi-primary-types.test.sh) owns its typecheck dependencies, so it does not depend on the locked Pi package that each parallel lane installs with [`bin/fm-install-ci-npm.sh`](../bin/fm-install-ci-npm.sh).
`tests/fm-test-ci-timings.tsv` holds the duration values, and [`bin/fm-test-run.sh`](../bin/fm-test-run.sh) assigns membership by longest-processing-time packing (`portable_parallel_assignments`, `PORTABLE_PARALLEL_SHARDS=3`), so lane membership follows the hints.
The lane that holds `tests/fm-pi-primary-types.test.sh` is the one whose CI job passes `--fail-on-gate-skip` for the Pi extension typecheck prerequisite; `tests/fm-ci-workflow.test.sh` requires the flag on exactly that lane, so a packing change that moves the test moves the flag with it.
Read the derived packing estimates with that runner's `--check-coverage`; its header and `--help` own the output fields and the selection-specific `--list-scheduled` weight rules.
The largest individual hint sets a lower bound on the estimated duration of any split, regardless of how evenly the remaining work is assigned.
The CI cap follows the three-tier timeout policy in [Timeouts](#timeouts) below.

CI runs each parallel lane with `--jobs 2`, which the runner admits only because every member is individually proven isolated.
Measured on 150 green or failed CI runs from 2026-11-08 to 2026-11-17, the parallel jobs ran serially and were the slowest job of the run in 99 runs (lane 1 in 55, lane 2 in 44): median wall 25.2 minutes against a median slowest-job runtime of 23.4, so runner queueing was not the cost.
With two workers a lane's wall time is bounded by its longest script (`tests/fm-pr-merge.test.sh`, `tests/fm-captain-hold-lifecycle.test.sh` and `tests/fm-test-run.test.sh`, 7 to 11 minutes at the median) instead of the 15 to 18 minutes of summed script time.
Portable serial shards stay at one worker (the runner refuses `--jobs` there), so after this change the longest serial shard sets the run's wall time.

[`tests/fm-test-run.test.sh`](../tests/fm-test-run.test.sh), in `test_portable_parallel_lanes_stay_duration_balanced`, requires every parallel member to have a hint and the largest and smallest lane sums to differ by no more than five percent of the largest.
Its scheduling regressions also check stored parallel lane order and preserve serial-weight scheduling for other selections.
These checks do not detect a script outgrowing an existing hint or establish measured job headroom.
Refresh `tests/fm-test-ci-timings.tsv` with the slowest completed `duration_ms` per script from several green CI runs' `fm-test-timing-portable-parallel-*` artifacts whenever the parallel set gains scripts or a member grows materially.

The remote-secondmate lifecycle hint is 1005249 ms, its completed, passing `FM_TEST_END` sample from Ubuntu run [41289019354](https://github.com/kunchenguid/firstmate/actions/runs/41289019354). Rex lifecycle coverage outgrew the previous 345655 ms hint; serial shard 9 then reached the 30-minute job cap while running later tests. Eleven serial shards then accommodated the refreshed weight within the unchanged modeled budget and timeout policy. This is a completed-script measurement from a partial run, not a successful whole-shard timing or a guarantee of future headroom.

## Portable serial remainder

`portable-serial` includes every `tests/*.test.sh` that is neither proven-isolated nor `real-herdr-gated`.
It keeps watcher, lock, AFK, real tmux, daemon, secondmate lifecycle, bootstrap, the `live-harness-optin` family, GUI-backend, and other unproven work serial.
Membership is derived rather than enumerated, so a newly added test lands here by default.

## Portable serial CI shards

`portable-serial-<k>of<n>` splits the remainder across `n` separate CI runners.
Each shard is still strictly serial in itself, and separate runners mean no two of these stateful scripts ever share a machine, so the split needs no concurrency isolation proof.

`bin/fm-test-run.sh` owns `n` (currently 21) and refuses any lane whose `of<n>` disagrees with it.
`.github/workflows/ci.yml` derives the same `n` from `strategy.job-total` rather than a literal, so changing the shard count in either file without the other fails the lane loudly instead of leaving part of the required suite unrun.

Assignment is longest-processing-time bin packing over the committed duration hints.
A script with no hint gets the conservative `PORTABLE_SERIAL_DEFAULT_WEIGHT_MS` default.
Hints only affect balance: the coverage guard keeps the partition complete and disjoint whatever they say, so a stale hint costs a slower shard rather than lost coverage.
The packing target is 1260000 ms (`serial_budget_ms=1260000`), which leaves at least 8 minutes of the 30-minute job limit after setup.
`bin/fm-ci-select.sh` copies it as `CHANGED_MAX_EST_MS`, the cap above which a pull request's narrow selection falls back to the full suite, so change both together.
`--check-coverage` refuses a modeled multi-script shard above that target; an indivisible suite may occupy a shard alone when its own hint is already above it.
`bin/fm-test-run.sh --check-coverage` reports the unmeasured share as `serial_unhinted=` and refuses past `PORTABLE_SERIAL_MAX_UNHINTED_PERCENT`.

`bin/fm-test-run.sh` owns the per-shard packing, so its `--check-coverage` output is the current account of lane size and coverage rather than a copied inventory.
[`tests/fm-test-run.test.sh`](../tests/fm-test-run.test.sh), in `test_portable_serial_packing_budget_boundary`, verifies acceptance exactly at the budget, a singleton overflow, and refusal of a multi-script overflow through the executable runner.
`tests/fm-ci-workflow.test.sh` compares the parsed CI matrix to the executable runner lanes, and the runner rejects parallel `--jobs` on a serial lane even when that shard has only one member.

## Coverage guard

`bin/fm-test-run.sh --check-coverage` verifies that both parallel lanes partition the proven-isolated set.
It also verifies that the parallel lanes, portable serial lane, and real-Herdr family are disjoint and cover every `tests/*.test.sh` script.
It separately verifies that the portable serial CI shards are non-empty, disjoint, and together equal the portable serial lane.
Its hint-coverage and modeled-budget checks are described in [Portable serial CI shards](#portable-serial-ci-shards); neither replaces inspection of actual CI timing artifacts.

## Timing artifacts

Portable shards, each portable serial shard, and the Herdr lane upload runner-generated timing JSON.
`bin/fm-test-run.sh --aggregate-json` creates the combined summary artifact.
The timing-aggregate job then runs `bin/fm-ci-budget-warn.sh`, which emits a GitHub warning annotation (never a failure) when any lane or lint partition's measured command time is at or above 20 minutes.
`.github/workflows/ci.yml` owns the exact artifact names and aggregation wiring.

## Cancelled and hung jobs

A job cancelled at its time limit has no verdict, and its log ends at the last line the run printed.
The portable parallel shards, the portable serial shards and the test coverage guard therefore start `bin/fm-ci-hang-watch.sh` before the test step and run its `report` command in an `if: always()` step that only does anything when the job did not succeed.
`bin/fm-test-run.sh` appends a begin line when a script starts and an end line when its result is recorded to the file named by `FM_TEST_PROGRESS_FILE`, so a killed run leaves the script it was running as a begin line with no end line.
The watcher, detached from the step that started it, rewrites a process-tree sample every 20 seconds, because the report step runs after the cancelled step and everything it started are gone.
The report prints `FM_CI_RUNNING script=<path> elapsed_s=<n>` for every script that began and did not end, then the last process-tree sample and its age.
A coverage-guard job that hangs after printing `FM_TEST_COVERAGE ok` has no running script, so its report is the process tree alone.
The header of `bin/fm-ci-hang-watch.sh` owns the commands; `tests/fm-ci-hang-watch.test.sh` proves them against a runner killed mid-script.
A report is at most one sample old, so it shows what was alive within the last 20 seconds, not the instant of cancellation.
A job-level timeout cancels the report step with the job, so a lane reports a hang only when a step tripwire fires first; of the lanes above, only the portable serial shards carry one (see [Timeouts](#timeouts)).

## Lint partitions and end-to-end latency

`bin/fm-lint.sh` owns the canonical CI partitions (`<k>of<n>`; CI runs seven), each attempting full source-aware ShellCheck analysis and running workflow validation and backend-purity checks.
Pull requests pass `--changed` so only the canonical-set files changed since the merge-base are analyzed, still with `--external-sources` and full dataflow, split across the same seven partitions.
A change to lint definition files (`bin/fm-lint.sh`, `bin/fm-lint-workflows.sh`, the pinned installers, or `bin/fm-timeout-lib.sh`), including a delete or rename of any of those paths, upgrades that PR to the full canonical set.
A change to a file that another canonical script sources, found from `# shellcheck source=` directives rather than a hand list, also upgrades to the full set so an unchanged consumer cannot hide a new ShellCheck finding from the PR and then fail the full gate on main.
A delete or rename of that helper counts, including the old path of a rename.
Main pushes keep the full canonical gate.
CI caches the pinned ShellCheck and actionlint binaries and skips the download when the pin is already present.
`FM_LINT_JOBS=1` stays in force because a second concurrent ShellCheck process does not fit the hosted runner's memory envelope.
CI requires its per-root bounds, so an unenforceable deadline or address-space limit refuses lint rather than running uncapped; the script header owns the envelope, per-root execution contract, and memory fallback.
Its `--list-files` interface exposes partition membership; `tests/fm-lint.test.sh` verifies complete/disjoint executed roots, initial analysis flags, and fallback reporting.
The workflow uploads each partition's quiet telemetry plus its per-root lifecycle sidecar to distinguish analysis cost, memory use, cache hits, and host contention.
No fast mode or paid runner provisioning is part of this layout; changed-only analysis applies to pull requests alone, and the result cache below applies to both.
A root's cost tracks the sourced library closure, not its own size, so partitions are packed on the byte total of each root plus every file ShellCheck can follow from it: that proxy correlates 0.65 with measured per-root time against 0.43 for the root's own bytes, and it is a scheduling weight only, never a skip rule.
Measured on three green main-branch PR runs of 2026-11-11 (678 roots, one ShellCheck process per runner because each analysis peaks near 8 GiB), per-root time summed to 4170 to 4740 seconds.
Byte-packed into four partitions that left runners at 700 to 1430 seconds of lint; the same measurements packed on closure weight model at 667 to 783 seconds for the worst of seven partitions (six models 780 to 878), so no partition passes the 14-minute target or nears the limit without touching the timeout tier.

Each partition restores `actions/cache` data keyed `fm-lint-cache-v1-<k>of<n>-<sha>` with the same prefix as the restore key, which starts it from the newest earlier run of that partition.
What that data holds and when a root may be skipped belongs to the `bin/fm-lint.sh` header: a root is skipped only when a marker for the exact key (lint definition, ShellCheck version, analysis mode, ratchet listing, and path plus content hash of the root and every sourced file) exists, and a marker is written only for a root that passed with reason `ok`, or with reason `memory-fallback` under a key that also names the memory cap and address-space limit.
A cached memory-fallback pass is still the weaker check (full dataflow without sources, plus three cross-file codes from a source-following pass without dataflow; SC2329 is not checked), so a hit says so in the lint output and records that sources were not followed.
`tests/fm-lint.test.sh` proves the closure against the real ShellCheck, including a change two sources deep that must break a root and a changed definition that must miss.

The longer-term performance objective remains a complete green run under fifteen minutes including start delay, but the watch-triage members (now four files after upstream's busy-pane split) still sum to about 37 minutes of median CI test time (2026-11-11 refresh), and the largest single member sets the floor of any serial split.
The immediate packing target is the runner's modeled script budget, not a claim that more shards alone can make an indivisible script faster.
The layout uses thirty-two long-lived Linux jobs (twenty-one serial, three parallel, Herdr, seven lint), plus short checks and macOS; insufficient shared account capacity can erase the packing gain.
Compare complete before/after runs, preserve cancelled and partial-run evidence, and measure a representative normal-run sample before claiming a P95 improvement.
The workflow retains per-PR supersession and keeps only the newest of close main pushes' runs, without changing the compliance workflow's event semantics.

## Local entry points

[CONTRIBUTING.md](../CONTRIBUTING.md) owns the local test policy and common entry points.
`bin/fm-test-run.sh --help` owns exact lane names, selection flags, and bounded `--jobs` mechanics.

## Timeouts

CI job timeouts follow one three-tier policy, so the workflow reads as a policy rather than as a collection of per-job numbers.
Every tier is a hang tripwire with headroom above the healthy duration, never a packing estimate or a runtime target.
A lane that reaches its tier bound needs investigation and a distribution or runtime fix, not a larger timeout to fit the same work.

| Tier | Jobs | Bound | Rationale |
|---|---|---|---|
| Fast | coverage guard, repo invariants, timing aggregate, Full suite verdict | 5 minutes | Seconds-long local work, so the tripwire only catches a hung runner. |
| Normal | lint partitions, portable parallel shards, portable serial shards, macOS stock Bash | 30 minutes, one value shared by every job in the tier | One shared hang tripwire keeps every ordinary test and lint lane on the same policy instead of allowing per-lane packing estimates or one-off caps to set the bound. |
| Heavy | Herdr | family-run step 20 minutes under a 75-minute job-level last-resort backstop | Healthy runs finish in about 7-10 minutes, so the step tripwire fails a wedged suite while the `always()` cleanup and timing upload still run, and the job cap only catches a hang outside that step. |

A job-level timeout cancels the job and every later step, so it leaves no report.
Each portable serial shard therefore also carries a 27-minute step tripwire on its test step, above the slowest healthy shard (1442 s, 24.03 minutes, across 27 CI runs from 2026-12-05 to 2026-12-10) and 3 minutes inside the 30-minute job limit.
A hung shard fails that step, and the `if: always()` report and evidence steps then run: `bin/fm-ci-hang-watch.sh report` prints the running script and last process tree, and the `fm-hang-evidence-portable-serial-<shard>` artifact keeps `report.txt`, the progress journal and the last process-tree sample for a job whose log was lost (FLEET-594).
The step tripwire changes no job-level value, so the three tiers above are unchanged.

[`.github/workflows/ci.yml`](../.github/workflows/ci.yml) holds the executable values and names each job's tier beside its `timeout-minutes`.
[`tests/fm-ci-workflow.test.sh`](../tests/fm-ci-workflow.test.sh) holds the policy against the parsed workflow: every job belongs to exactly one tier, the workflow carries exactly three distinct job-level values, the fast tier stays within 5-10 minutes, the normal jobs share one 30-minute budget, the Herdr family-run step is the 20-minute tripwire below its job backstop with an `always()` teardown after it, and the portable serial test step trips above its healthy maximum and at least 3 minutes inside its job, with a hang evidence upload after the report step that runs whenever the job did not succeed.
A passing coverage guard does not establish a healthy job duration; refresh the healthy figures above from the lanes' uploaded timing artifacts.
