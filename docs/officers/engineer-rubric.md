# Engineer officer rubric

This is the Chief Engineer's rubric: what it treats as work, how it scores it, what it starts by itself, and what it only files.
Lee reads and edits this file, and `bin/fm-officer-engineer.py` reads the lines under "Settings the code reads" on every run.
A rubric can only narrow what the code allows.
The reserved classes below are fixed in the code, so no line here can admit one.
Lee asked for this officer on 2026-12-28 (main chat, relayed by main): "We need one for sure, it should have its own page on the fleet app. I want to see timings of each stage in the pipeline - this should be granular and we should track historical data so we can see if we are slowing or speeding. I also want details about our tests including coverage, how long they take etc. It should also have a continual task of determining ways we can improve."

## Thresholds are starting values

Every threshold under "Settings the code reads" is a starting value taken from the Chief Engineer probe (epic FLEET-1052), not a settled figure.
Check them against about two weeks of data the fleet app's collector has gathered before the officer files anything.
Until then register it with `writes: none`: it reads the Engine room API, writes its digest and files and starts nothing.
Once the thresholds are checked, edit the settings here and change the registry line to `writes: linear`.

## What counts as work

The officer reads only `GET <app>/api/engine-room/*` and judges it with rules, never a model.
Each finding class is one `source` the settings name, and one fingerprint per class and subject (a stage, a gate step or a test), so a recurring finding is one line whose found count grows.

- `stage-regression`: a stage's last-7-day median is slower than its prior 28 days by at least `stage-regression-pct` percent and `stage-regression-s` seconds (the API only offers the comparison from 10 passing runs on each side).
  A stage whose `week_over_week` has `prior28_partial` true (a backfill is still filling its prior window) raises no `stage-regression` or `failure-rise`, and while the gate stage is partial no `step-regression` either; the digest's coverage section lists it as `prior window partial since <prior28_first_at>`, and reported.json keeps that class's earlier entries, so the regression is not new again once the window is complete.
  A missing `prior28_partial` (an older app) counts as not partial.
- `step-regression`: a gate step that sits on the critical path of at least half of a sample of its recent runs, and whose median grew by `step-regression-pct` percent and `step-regression-s` seconds.
  A bounded sample of `step-sample` runs a side is read, spread evenly over the window.
- `step-failure`: a gate step that failed in `step-failure-points` more percentage points of the gate's runs this week than in the prior 28 days (each window's passing and failing run listings), with at least `step-failure-min-runs` failing runs this week.
- `failure-rise`: a stage whose failure share this week is `failure-rise-points` percentage points above its prior 28 days, with at least `failure-min-runs` runs and `failure-min-failed` failures this week.
  A stage with no `week_over_week` (so no `prior28_partial`) whose first collected run came more than 2 days after its prior window's start has a partial prior window all the same: it raises no `failure-rise`, the coverage section lists it as `prior window partial since <first run> (its first run)`, and reported.json keeps the class's earlier entries.
  A `boat-full` error run whose lanes never ran (a launcher refusal: a failing step that says `lanes did not run`, or `did not finish (boat rc=1|2)` with no lane peak memory) is left out of that stage's run and failure counts; the digest notes the refusals on their own, and a finding's evidence carries them as `launcher_refusals_last7` and `launcher_refusals_prior`.
  When the `boat-full` error-run listing cannot be read or reaches the row cap, that stage's failure rise is not judged and reported.json keeps the class's earlier entries.
- `slow-test`: a test in the last 7 days' slowest `slow-test-list` whose median grew against its 35-day figure by `slow-test-pct` percent and `slow-test-ms` milliseconds, or that is a new entrant (every slow sighting of it is inside the last 7 days) with a median of at least `slow-test-new-ms`.
  A test seen on fewer than `slow-test-min-runs` runs is not judged.
  When no listed test has more runs in the 35-day listing than in the last 7 days, the stored test history does not reach back before the last 7 days: no test is a new entrant and none can have grown, so the class raises nothing, the digest's coverage section says `no test history before the last 7 days`, and reported.json keeps the class's earlier entries.
  When the summary says a stage that reports tests (`gate` or `nightly-e2e`) has a partial prior window, the test history before the last 7 days is partial too: the class raises nothing, the coverage section says `slow tests: prior window partial`, and reported.json keeps the class's earlier entries.
- `brittle-test`: a test that failed and passed on one tree in the last 7 days, or passed only on a retry (the nightly's triage rerun).
- `wait-growth`: a stage's median wait before it starts (each run's `wait_s`) is `wait-pct` percent and `wait-s` seconds above its prior 28 days, from `wait-min-runs` runs on each side.
  No stage reports a wait yet, so this class files nothing until a collector records one.
- `coverage-drop`: a project's line or branch coverage from one source fell by `coverage-drop-points` percentage points between its two latest points.
  No gate produces coverage yet, so this class files nothing until a coverage run does.
- Not work, and never filed: a coverage gap.
  A source the API says does not exist yet (queue and slot wait, pile wait, host admission steps, coverage), a collector that looks stale (`gate` or `nightly-e2e` with no run for `stale-hours`), and an endpoint that is unreachable, never published or unreadable are named in the digest and printed as `Coverage gap:` lines.
  A source that cannot be read is never "no findings": the classes it feeds are not judged, and their earlier entries are kept so the next good read does not report them as new.

## How severity and priority are scored

| Finding | Severity |
|---|---|
| A stage regression of `stage-regression-high-pct` percent and `stage-regression-high-s` seconds or more | high |
| A failure rise of `failure-rise-high-points` points or more | high |
| A coverage drop of `coverage-drop-high-points` points or more | high |
| Every other finding | medium |

- Linear priority follows severity: high is High, medium is Medium.
  Nothing is critical, because a slow pipeline is never an outage.
- The found count is a priority lever: score = severity weight x log2(1 + found), with weights critical 8, high 4, medium 2, low 1.
  A medium finding reaches the start score of 4 at found 3, a high one on first sight.
  The digest shows each finding's found count and score.

## Where findings are filed

- Tooling findings (a stage of `gate-host`, `boat-precheck`, `boat-admission` or `pile`, and every `wait-growth`) are Fleet work: team FLEET, one Type label (`Improvement`), no Source, area label or project ([contract](contract.md#file)).
- PropertyCompass2 SDLC findings (the gate and its steps, deploys, nightly and post-pile checks, tests and coverage) are filed in team PC with Type `Improvement`, Source `agent` and area `ci-cd`.
  A missing label means the finding is reported and not filed; the officer never creates a label.
- Each area's findings share one [bundle](contract.md#bundles) of the family `engine room`: `pipeline timing`, `pipeline reliability`, `queue wait`, `test health`, `coverage` and `production deploy` (release and rollback findings only, so their hold stops no other bundle).
  Fleet and PropertyCompass2 findings never share a bundle.
- A line carries the finding's stable title, its location (a pipeline stage, a gate step or a test) and its severity.
  The measured figures are in the digest and in a new line's first note, because a title that changed would rewrite the line every day.
- Duplicates, recurrences of closed items and the call budget follow the shared [filing rules](contract.md#file).

## What starts by itself

- A real finding whose item exists and whose score reaches the minimum below, in a class `start-sources` names, starts its bundle once: one request asking for every open line in one pull request.
- A PropertyCompass2 SDLC finding goes to the Navigator (speed and reliability fixes in the gate, deploys and tests); a Fleet finding goes to the Quartermaster.
  The `start-home` offices decide where each lands, as for the other officers.
- With `writes: none` nothing is filed, so nothing starts and no hold is put to Lee; the digest still lists every finding.

## What only files, and holds for Lee

- `coverage-drop` is filed and never started, because the right fix (add tests, or accept a lower figure) is a judgement.
- A `release` or `rollback` finding names the production deploy path, so it matches the contract's `production-actions` class: it is filed, and the digest carries one keyed `needs-decision` line `engineer-holds-<date>` for it.
- The seven reserved classes: payments or billing, legal text, product decisions, member-facing copy, credentials, production actions and data-rewriting changes.
  A finding that matches one is still filed, and its whole bundle is held.

## Design questions

Each answer points at the mechanism that already exists, and states only what this officer adds.

1. What triggers it?
   The registry `cadence: daily 07:40`, after the 06:40 blocker record and the 04:00 landing facts ([Officers](../configuration/officers.md#engineer-officer)).
   Its run date is yesterday's, as for every daily officer.
2. What does it do, and which services does it read and write?
   It reads the fleet app's Engine room API (GET only) and, with `writes: linear`, Linear, and it writes its lane (`data/officers/<id>/<date>.json` and `<date>.md`, the ledger and bundle state), Linear items in FLEET or PC under the [contract](contract.md), and start requests.
   It never writes to GitHub, a gate host or the fleet app, and it calls no model.
3. What does it trigger next?
   Start requests on the progress officer's path, to the Navigator (PropertyCompass2 SDLC speed and reliability fixes) or the Quartermaster (fleet tooling), once per bundle.
   The "ways to improve" model step is a separate weekly fleet-app job; this officer will read its proposals as one more source when that job exists.
4. Where does a human re-enter?
   At a reserved-class hold (the keyed `engineer-holds-<date>` needs-decision, which Skipper puts on the Captain's Log), at the Linear items (the progress officer triages them, then ordinary review), and at the digest main reads.
   The officer never answers or closes a captain call.
5. What stops two runs doing the same work, and the same ticket being filed twice?
   The lane's `.run.lock` and the per-date run key in `bin/fm-officer.sh`, a stable `engineer-fp:<sha256>` of the finding class and its subject (a stage, step or test, never a date) so a recurring regression raises its found count, the lane's `filed-fingerprints.json`, the local-jev check above 0.85, bundles per area, and the contract's closed-match recurrence rule.

## Settings the code reads

These lines can narrow the code's allowances and tune what counts as a finding, and nothing else.
A value the code does not allow is ignored and named as a coverage gap; a threshold that is not a positive number keeps its starting value.
`start-min-score` can be raised above 4 and never lowered.
A missing rubric means nothing starts, and the run says so.
Pipeline findings are not bugs or code-review findings, so pattern memory is off.

- start-severities: medium, high
- start-sources: stage-regression, step-regression, step-failure, failure-rise, slow-test, brittle-test, wait-growth
- start-min-score: 4
- pattern-memory: off
- hold-classes: payments-billing, legal, product, member-copy, credentials, production-actions, data-rewriting
- stage-regression-pct: 15
- stage-regression-s: 60
- stage-regression-high-pct: 30
- stage-regression-high-s: 300
- step-regression-pct: 15
- step-regression-s: 30
- step-min-runs: 5
- step-sample: 30
- failure-rise-points: 10
- failure-rise-high-points: 20
- failure-min-runs: 10
- failure-min-failed: 3
- step-failure-points: 5
- step-failure-min-runs: 3
- slow-test-pct: 25
- slow-test-ms: 500
- slow-test-min-runs: 3
- slow-test-new-ms: 2000
- slow-test-list: 20
- wait-pct: 25
- wait-s: 60
- wait-min-runs: 10
- coverage-drop-points: 1
- coverage-drop-high-points: 5
- coverage-stale-days: 3
- stale-hours: 36
