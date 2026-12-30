---
name: ship-landing
description: Load when a ship reports a PR or ready branch, when deciding or monitoring landing, and before task cleanup.
user-invocable: false
metadata:
  internal: true
---

# Ship landing

For PR-based ship tasks, the ready signal depends on mode: `no-mistakes` reports `done [at=<epoch>]: PR <url> checks green` after CI is green, while `direct-PR` reports `done [at=<epoch>]: PR <url>` after opening the PR, each only for a non-draft PR; a lane that deliberately holds a draft declares a wait instead, and `bin/fm-pr-check.sh` refuses to arm merge monitoring on a draft.
Run `bin/fm-pr-check.sh <id> <PR url>` with the URL copied from that ready signal or the resolved checks-green `fm-crew-state.sh` line - it records `pr=` and the forge's `pr_head=` when available in the task's meta and arms the watcher's merge poll, which also wakes the supervisor if the ready PR/MR later degrades (failing check, failed head pipeline, merge-train drop) so the worker can be steered to fix it.
With `config/pr-register-scan` present, the watcher can record ready task PRs during its check sweep, including replacing a named PR; see [`docs/configuration.md`](../../../docs/configuration/prs-and-pipeline.md#pr-registration-scan-configpr-register-scan) for the full rule. Handle a `check: pr-register:` notification as you would the same result from a manual run.
`bin/fm-dod-lib.sh` owns the named-head gate on that ready signal: a ship `done:` whose named head exists only in the worker's disposable copy is not ready (`bin/fm-crew-state.sh` reports blocked, `bin/fm-pr-check.sh` refuses to register, and a secondmate does not publish that done upstream).
Of those readers only `bin/fm-pr-check.sh` fetches the copy's remotes before it decides, and a no-mistakes pipeline pushes from its own clone, so a no-mistakes ready signal can read blocked until that registration has run: register it before steering.
A refusal that says it could not refresh a remote decided on the last-known refs, so retry it once that remote is reachable.
Otherwise that blocked reading is the gate working, not a stuck worker, so steer the worker on the commit the refusal names rather than waiting.
For a project with ready evidence, a blocked `ready evidence ... not yet checked` reason is the cue to register the done with `bin/fm-pr-check.sh` (or `bin/fm-review-check.sh`), while a recorded ready-evidence fail line is a real refusal to send back to the worker; `docs/configuration/projects-and-forges.md` "Ready evidence" owns the rule.
A `forge=external` task reports `done [at=<epoch>]: review <url> uploaded for review` instead: run `bin/fm-review-check.sh <id> <review url>` rather than `bin/fm-pr-check.sh`, which arms no merge watch, then always escalate the review URL to the captain whatever the yolo setting, because firstmate can neither observe nor perform its approval or merge.
A direct-PR worker pushes that commit to its PR branch, and a local-only worker commits it on its ship branch.
A no-mistakes worker re-validates it with /no-mistakes so the pipeline stays the one publisher; it never pushes from its copy.
In no-mistakes mode the earlier `done [at=<epoch>]: {summary}` is the pipeline handoff and is not gated.
Tell the captain the PR's full `https://...` URL copied from the worker's ready line, the resolved checks-green crew-state line, or the task's `pr=` metadata, a concise outcome summary, and the no-mistakes risk level when applicable.
A ship brief tells the worker to write `Closes FLEET-<n>` in the PR body when the task finishes a FLEET item, because Linear moves the item to Done on merge; `Refs FLEET-<n>` is only for partial work and leaves it open.
When a worker reports `done: branch <branch> pushed, no PR (CI slots)`, run `bin/fm-ready-branch.sh <task> <branch>`, which records the branch and returns the ship's pool copy once the branch is pushed and the copy is clean; run it again when a released branch holds and reports a new done line.
A worker that reports `done: branch <branch> pushed, no PR (no-PR order)` has finished a task whose brief ordered no pull request: tell the captain the pushed branch, and never record or release it, so no pull request opens for it.
On every heartbeat and after any PR of that project lands, run `bin/fm-ready-branch.sh list`, which prints `<task-id> <branch> <project>`, and re-run `python3 bin/fm-pr-drain.py gate <project-dir> <project-name> <task-id>` for each parked branch, with its own task id.
While it prints `open` for a branch, release that branch: steer each one's worker with `bin/fm-send.sh`, which leases a fresh copy at the pushed branch and relaunches the worker first (a branch whose copy was kept has its worker still running), to run /no-mistakes on the branch, which validates it and opens the PR.
Each released worker re-runs its own pre-PR gate check, which is the race guard, and on `hold` simply parks again.
A brief overshoot of S by a PR opened at the same time from another home is accepted.
A captain instruction to merge is explicit authority; `yolo` is the only standing routine merge authority, and it holds only in the project's registered `merger=` home when the registry names one, because `bin/fm-pr-merge.sh` refuses every other home and prints the command that sends the merger a `[handoff=<home>]` line instead: through the parent channel in a secondmate home, where the parent home relays it, or, for a remote secondmate home, the parent's reply adapter delivers it into the merger's inbox (see `docs/configuration/projects-and-forges.md`), or `bin/fm-send.sh fm-<home>` in a home with no parent.
For an unlanded local-only task revised after its first accepted `done:`, get explicit approval naming the full revised commit and record it with the [`fm-merge-local.sh --approve-revision` operation](../../../bin/fm-merge-local.sh) before invoking the guarded landing step.
A ready PR with no task record in this home (`task metadata is unavailable`) is adopted with `bin/fm-pr-adopt.sh` before `bin/fm-pr-merge.sh`, never by hand-writing a record.
A project registered with `admission=` also needs the captain's recorded answer for each class its classifier flags before any merge, `yolo` included; follow the hold and answer commands `bin/fm-pr-merge.sh` prints, and raise the call with the captain rather than answering it (`docs/configuration/projects-and-forges.md` "Admission by class").
A flagged class with a declared route (`route.<class>=handoff:<home>`) is handed to the merger home the refusal names instead: send the printed handoff line; it is never held for the captain.
For any custom `state/<id>.check.sh` you write yourself, keep it an ordinary single-link mode-`0700` file, print one line only when firstmate should wake, print nothing otherwise, finish before `FM_CHECK_TIMEOUT`, then bind its current bytes with `bin/fm-check-register.sh <id>` before the watcher may execute it.
Retire a custom check only through `bin/fm-check-unregister.sh <id>` (or `bin/fm-teardown.sh` for a spawned task); never hand-compose an `rm` with `$STATE`/`$ID`.

The watcher owns teardown of a merged lane whose merge poll is armed, including a PR merged through `bin/fm-pr-merge.sh`, when the lane is parked or its home has `config/auto-land` ([`docs/configuration.md`](../../../docs/configuration/prs-and-pipeline.md#park-on-review)). Otherwise, firstmate tears it down after landing is confirmed.
A lane parked on review (`bin/fm-park.sh`) has no agent and relaunches itself on review activity; `bin/fm-park.sh park <id>` parks one clean lane on request and `bin/fm-park.sh resume <id> --trigger <text>` relaunches one by hand.

Tear down any other ship task only after landing is confirmed.
A teardown refusal for uncommitted or unlanded work is a stop-and-investigate result, never an obstacle to bypass.
Never force teardown without explicit discard authority.
After successful teardown, record completion, retain only the configured recent Done history, and re-evaluate queued work whose blockers and time gates have cleared.

A secondmate is persistent and an empty queue is healthy.
Retire one only on an explicit captain or main-firstmate decision, after loading `secondmate-provisioning`; its home must contain no work under way, and forced discard still requires explicit captain authority.
