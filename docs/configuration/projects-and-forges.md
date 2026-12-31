# Projects and forges

Part of the [configuration reference](../configuration.md).

## Linear-required projects (config/linear-required-projects)

`PropertyCompass2` is always Linear-required, with no file needed.
The optional local, gitignored `config/linear-required-projects` lists, one project name per line, more projects whose ship and scout briefs must name their Linear item; blank lines and `#` comments are ignored.
For a required project, `bin/fm-brief.sh` stops a ship brief before writing anything unless the call passes `--linear <PC-n>`; a ship brief has no opt-out.
A scout brief for a required project also accepts `--no-linear "<reason>"` instead, which records `Linear item: none (<reason>)` under the brief's `## Captain's intent`; `--no-linear` is scout-only and conflicts with `--linear`.
When `bin/fm-spawn.sh` refuses a brief whose forge or PR-text binding disagrees with the registry, its re-scaffold command carries the brief's quoted `--linear <PC-n>`.
An unlisted project changes nothing.
`bin/fm-brief.sh`'s header owns the matching rule.

## Forge selection (data/projects.md forge= token)

A project with no `forge=` token is served by the GitHub tooling, `gh` and `gh-axi`, exactly as before the token existed, and the token changes nothing for existing entries.
A remote-backed project on a Forgejo or Gitea server is registered with `forge=forgejo`, one value of the same closed `forge=` binding that Gerrit uses; `bin/fm-project-mode.sh`'s header owns its grammar, values, and refusals, and `bin/fm-project-mode.sh --forge <name>` reads it back.
Firstmate passes the binding to `bin/fm-brief.sh --forge` at intake the same way it passes `--mode`, and `bin/fm-spawn.sh` refuses a brief whose forge disagrees with the registry; on `forgejo` the generated ship brief names `tea` instead of `gh-axi`.
The URL-driven provider dispatch in [`bin/fm-pr-lib.sh`](../../bin/fm-pr-lib.sh) recognizes a GitHub, GitLab, Gerrit, or Forgejo PR/MR/change URL once one exists, regardless of this token.

A Forgejo (or Gitea) project needs `tea` on `PATH` plus a `tea login` registered for that project's host (`tea login add`); the login is matched to a PR's host automatically, never configured per project.
A GitLab project needs no forge token, only `glab` on `PATH`, authenticated via `glab auth login`.
[`docs/gitlab-merge-watch.md`](../gitlab-merge-watch.md) and [`docs/forgejo-tea-integration.md`](../forgejo-tea-integration.md) hold the empirically verified CLI behavior each provider's watch and merge path depends on.

A project whose reviews are created by a review tool that uploads its own snapshot of the worker's commits is registered `[direct-PR forge=external]`; it is never detected, ships `direct-PR` only, carries no yolo, and needs the [external review tool](#external-review-tool-configexternal-reviewmd-configexternal-review-url-configexternal-review-backup) configuration below.
[`docs/external-review-forge.md`](../external-review-forge.md) is the design.

## Merger home (data/projects.md merger= token)

A project entry may name the one home that merges its PRs with `merger=<home>`, the merging home's secondmate id or `main` for the primary home, for example `- PropertyCompass2 [no-mistakes +yolo merger=slarti] - ...`.
`bin/fm-pr-merge.sh` then refuses a merge from any other home before any other forge call, naming the merger and printing the one command that hands the PR to it; a project that also registers `ready-evidence=` first passes that evidence (see [Ready evidence](#ready-evidence-dataprojectsmd-ready-evidence-token-configready-evidence)).
In a secondmate home that command appends a stamped `blocked [key=merge-handoff-<PR number>] [cause=external] [dep=pr/<owner>/<repo>/<PR number>]: [handoff=<home>] <PR URL> is ready to merge` line (a handoff waits on another home, not on the captain, so it is an open blocked wait and never a needs-decision or captain ask; `bin/fm-decision-sweep.sh` settles it once the PR merges; the older `needs-decision [key=merge-handoff-<PR number>] [cause=external]: [handoff=<home>] ...` spelling is still accepted on input) to the home's parent channel (the destination `fm_parent_channel_destination` in [`bin/fm-parent-channel-lib.sh`](../../bin/fm-parent-channel-lib.sh) resolves), and the parent home relays it to the merger; for a remote secondmate home, the parent's reply adapter instead delivers it into the merger's inbox with no model turn as it mirrors the line, when the parent records the merger as a secondmate, and leaves the line to wake the parent when it cannot; in a home with no parent it is `bin/fm-send.sh fm-<home>` with that same line.
`bin/fm-pr-check.sh` publishes that same line itself when a ship task's PR is registered in any other home, once per PR and head, delivered the same way: on the parent channel, or with `bin/fm-send.sh fm-<home>` in a home with no parent; a secondmate home with a local parent route whose parent records the merger as a secondmate instead delivers it straight into the merger's inbox through that parent home's `bin/fm-send.sh` (fire-and-forget, one delivery id per PR head) and leaves only a silent `working` line on the parent channel, falling back to the keyed `blocked` handoff line, which stays open until `bin/fm-decision-sweep.sh` settles it when the PR merges, when the delivery fails; a task held for the captain and the merger home itself publish none, a task whose inbox holds a steer newer than its latest done line publishes none until a newer done line clears it, and its header owns the rules.
When landing fails and you return a GitHub PR to its owner, run the `bin/fm-secondmate-report.sh --pr-return <PR URL> <one-line cause>` command included in the merger's handoff message.
The helper reads the owner home from that PR's received handoff and writes `paused [key=pr-return-<n>] [cause=external] [dep=pr/<owner>/<repo>/<n>]: [handoff=<owner-home>] <url> returned: <one-line cause>` with a timestamp.
A return waits on the owner home, not on the captain, so it is a paused wait that opens no decision and is never a captain ask, yet it still wakes the parent to relay it.
Confirmed delivery to the owner's inbox leaves a silent `working` receipt on the parent channel.
When the handoff lacks an unambiguous owner or delivery can't be confirmed, the parent channel keeps the `paused` return with the reason it needs manual relay.
The parent-channel writer refuses a PR return declared as `working`.
A no-mistakes worker releases its own run with `no-mistakes axi handoff` before its checks-green done line, as its brief's done step says.
Once a handed-off no-mistakes ship reports that PR checks green, `bin/fm-pr-check.sh` also runs `no-mistakes axi handoff` in the task's copy, unless `no-mistakes axi status` there already reads handed_off, at registration or on the watcher's next check sweep (`fm-pr-check.sh release`), so the run stops holding one of the machine's pipeline slots while it waits for the merger; each PR head is attempted once and a failed attempt is reported once (a `check: nm-release:` wake from the sweep), and the same header owns the rules.
On a Herdr or Rex home the watcher's check sweep (`bin/fm-tree-park.sh sweep`) also returns a handed-off ship's copy to the pool once its worker reported the PR and any no-mistakes run was released, when the copy is clean and its head is the pushed PR head, keeping the task record, and a later text steer to the task leases a fresh copy at the PR's current head, which a restack may have moved, and relaunches the worker before the steer is recorded; a park that fails after stopping the worker relaunches it and is reported once as a `check: tree-park:` wake, and that script's header owns the rules.
The same sweep, and `bin/fm-ready-branch.sh` when it records one, parks a ship whose pushed branch waits for a CI slot with no PR, under the same safety checks but with the pushed branch as the proof instead of a PR head.
It also parks a finished ship that `bin/fm-pr-check.sh` does not hand over because the task has an open captain hold, when another home merges its project and its ready evidence passes for the copy's head; only the slot goes back, with no handoff written and the hold kept.
The same sweep stops the agent of a worker that has waited idle for 15 minutes on something outside it, keeping its copy: a paused line tagged `[cause=external]`, `[dep=...]`, or a `[wait=...]` other than `[wait=job]`, or a done ship whose PR this home merges itself.
A text steer relaunches it in its own copy, and the same header owns the rules.
The watcher's check sweep also runs `bin/fm-nm-stall-check.sh sweep`, which reads `no-mistakes axi status` in each local no-mistakes ship's copy and raises one `check: nm-stall:` wake when a run has sat pending with no step started for 5 minutes while a run slot is free (running runs are counted machine-wide against `max_concurrent_runs`; an unreadable count is reported as unknown, never as free), or parked at a gate for 30 minutes with no answer.
A gate wake names the gate and who owes the answer: the captain through firstmate when a finding's action is ask-user, otherwise the task's own worker.
Each task, run and state wakes once, the state clears as soon as the run moves, and the check never cancels or answers a run.
The one run it restarts is a run that failed with the run error `daemon shutting down`: it reruns that run once, detached, with `no-mistakes rerun` in the task's copy, and wakes to say so.
The thresholds, the slot rule and the record are owned by the script's header.
The same check sweep then closes a stopped finished task's Herdr workspace, a parked one included, and keeps its record ([`herdr-backend.md`](../herdr-backend.md#closing-a-finished-tasks-workspace)).
A home's own id is its seeded `.fm-secondmate-home` marker, and a home without one is `main`, so a fleet has exactly one primary home.
The binding is read from the merging home's own `data/projects.md`, which is not inherited, so every home that could merge the project must carry the same `merger=<home>` token on its own registry line; a home whose line lacks it is not refused.
A project with no `merger=` token keeps every home's merge authority exactly as before, and `yolo` still decides whether the merger home merges without the captain's word.
`bin/fm-project-mode.sh --merger <name>` reads the binding back, and its header owns the grammar and refusals.

## Merge method (data/projects.md merge= token)

A project entry may declare that it takes merge commits only with `merge=commit`, for example `- PropertyCompass2 [no-mistakes +yolo merger=slarti merge=commit] - ...`.
Use it when something downstream reads the merge commit's parents, because a squash or rebase destroys them.
`bin/fm-pr-merge.sh` then merges with a merge commit when the caller names no method, on GitHub and Forgejo, and for a `--stack` merge.
It refuses a squash or rebase before any forge call, naming the project and the token, in any spelling the caller passes: `--squash` or `--rebase` with or without a value, `--method` with a missing or non-merge value, and any single-dash short-flag cluster carrying `s` or `r` (`-s`, `-r`, `-sb text`, `-s=true`).
A merge commit adds no squash summary, even with `config/pr-squash-summary` present.
A project with no `merge=` token keeps today's defaults exactly: squash on GitHub, and the repository's own style on Forgejo.
`merge=commit` is the only value, and a malformed value refuses the merge rather than falling back to the default it exists to stop.
Like `merger=`, the token is read from the merging home's own `data/projects.md`, which is not inherited, so every home that could merge the project must carry it on its own registry line.
`bin/fm-project-mode.sh --merge-method <name>` reads the binding back, and its header owns the grammar and refusals.

## Landing lag (data/projects.md landing-lag= token)

A project entry may limit how long its oldest ready PR may wait to land with `landing-lag=<hours>`, a positive whole number of hours, for example `- PropertyCompass2 [no-mistakes +yolo merger=slarti landing-lag=48] - ...`.
While any ready PR for the project on this machine has waited longer than that, `bin/fm-spawn.sh` launches no new ship for it: it creates nothing, leaves the backlog item queued, prints one `deferred:` line naming the oldest ready PR and its age, and exits 75, exactly like a [project capacity](capacity.md#project-capacity-configproject-capacity) deferral.
A PR's wait starts when `bin/fm-pr-check.sh` first records it as ready, and ready PRs in every local home on this machine count, as do those a remote home reports in its cached home summary (less than two hours old, otherwise skipped with one `warning:` line).
Only a ready PR that can land counts: one whose task records `yolo=off` waits for the captain's merge word, so it does not count, and neither does one whose task's row in its home's backlog is held for the captain (`bin/fm-captain-hold.sh`) or has an unresolved `blocked-by` dependency.
A ship spawned with `--landing-exempt` is never held for landing lag (the [branch cap](#branch-cap-configpr-drain-projects) still applies), and that flag is how a fix or landing work is marked; a relaunch, a scout, and a secondmate are never held either.
When a ready PR's wait is unknown, because it was recorded before ready times existed or its home's backlog cannot be read, the spawn goes ahead with one `warning:` line, unless another ready PR is already known to exceed the limit.
A value that is not a whole number of hours refuses every fresh ship spawn for the project until it is corrected.
A project with no `landing-lag=` token is never held, and the token is read from the spawning home's own `data/projects.md`, so each home that dispatches the project carries it on its own line.
One part of the admission rule is a known limit, by the captain's decision, until firstmate has a signal for it: a paused landing is not read. A PR another home holds counts unless it carries the `held` label (see below). A merged PR also counts until its task is cleaned up, so choose a limit with those in mind.
[`bin/fm-project-capacity-lib.sh`](../../bin/fm-project-capacity-lib.sh) owns which records count and how an unreadable signal is handled, and `bin/fm-project-mode.sh --landing-lag <name>` reads the limit back.

## PR drain (open-PR drain rule)

A project is in PR drain from the moment its repository has 8 or more eligible open PRs until its eligible count is 6 or fewer; between 6 and 8 it keeps its previous state (Lee, main chat, 2026-12-04T08:38:19Z: "no new property compass work until our PR account goes down below 8"; it was 24, with an exit at its CI slots S).
The lift point moved from below 8 to 6 or fewer when Lee tapped "Accept all recommendations" on Captain's Log card pc-drain-hysteresis at 2026-12-09T13:35:27Z, accepting its recommendation (a) to keep the start at 8 and lift the drain only at 6 (FLEET-570), because a lift at 7 released parked branches whose PRs pushed the count straight back to 8.
A fix PR that raises the drain rate stays exempt (Lee, main chat, 2026-12-04T09:30:41Z: "by a fix PR, let's not mean a bug fix in Property Compass. What we're talking about for a fix is a fix to the SDLC or anything that will increase the drain rate"): declare the class `sdlc-fix`, `brittle-test`, `gate-speed` or a landing job. The exemption is exactly SDLC fixes and drain-rate work (`sdlc-fix`, `brittle-test`, `gate-speed` and the landing jobs) plus high and critical security fixes (Lee, main chat, 2026-12-04T10:37:45Z: "Yes, high and critical security fixes can still open PRs during the drain."), declared as `security` or `cve`, each needing its Linear proof (below). The `production-outage` class is not exempt from the drain (main, corr b44a0e08c4722330, matching fleet rules v39): the drain still holds an outage fix's PR. It stays a recognised `--pr-drain` declaration whose only effect is to skip the CI slots check, because fleet rules section 3 keeps production outages exempt from the CI-slots cap (main, 2026-12-04). A product bug fix declares none and is held while the drain is on.
The drain applies only to the projects the optional local, gitignored `config/pr-drain-projects` lists, one registered project name per line, `#` comments allowed, read from the same config directory and with the same inheritance as [`config/ci-slots`](#ci-slots-configci-slots); a home that runs PropertyCompass2 work lists `PropertyCompass2` there. Any other project, with any number of open PRs, and every project in a home with no such file, reads `off <owner/repo> <n> (not in config/pr-drain-projects: ...)`. A malformed file (unreadable, or a project named twice) reads `unknown`, so workers open pull requests as usual. `bin/fm-project-mode.sh --pr-drain-projects <name>` reads it back.
An eligible PR is a ready (non-draft) open PR that is not a promotion PR (head branch `staging`, or base `main` with head `release/*-promote`) and does not carry the `held` label (`HELD_LABEL` in `bin/fm-pr-drain.py`), the one hold record the drain reads ([CI slots](#ci-slots-configci-slots) owns it): a home holding a PR for the captain's merge word sets the label, and FLEET-635 tracks automatic labelling.
The eligible count is derived from the one open-PR list on every read, with no closed-PR walk-back: 8 or more eligible PRs (`THRESHOLD`) is `on`, 6 or fewer (`LIFT`) is `off`, and 7 reads the side recorded in the drain record, which `bin/fm-pr-drain.py` writes only when a read crosses a bound into the side the record does not already hold.
The drain record is the repository label `fm-pr-drain` on GitHub, whose description is `on` or `off`, so every home on every machine, the fleet alarm's reads included, reads and updates one record and reads the same side at 7 (FLEET-636); the only writes the drain makes to the repository are that label and the crossing record below, made with the same `gh` login that reads the PR list, so that login needs permission to create and edit the repository's labels.
The read that writes the drain record first writes the crossing record, the repository label `fm-pr-drain-crossing`, whose description is `<side> <count> <UTC time>`: that read's own side, eligible count and time, so an `off` crossing is the count that released the drain (FLEET-789).
It is a label of its own because code from before it reads any `fm-pr-drain` description other than `on` or `off` as unreadable and would hold 7 on.
`bin/fm-pr-drain.py crossing <owner/repo>` prints it as `crossing <owner/repo> <side> <count> <time>`, or `unrecorded <owner/repo> <why>` when it is missing or cannot be read; the fleet alarm's drain-off notice reads it.
A record on GitHub was chosen over a per-machine record because the side cannot be derived from GitHub data alone: the draft and `held` label history behind past counts is not in the open-PR list.
Two homes writing at once each write the side their own count decides, so the record always holds the side of a recent crossing.
With no record (no such label) or an unreadable one at 7, the state reads `on` with a note and records nothing, so a missing record never opens the drain; a record that cannot be written leaves that read's answer unchanged.
`bin/fm-pr-drain.py thresholds` prints both bounds.
A drain holds PR openings only, and a ship start only at the [branch cap](#branch-cap-configpr-drain-projects) (Lee, 2026-11-21): `bin/fm-spawn.sh` launches a ship for a drained repository as usual, with or without a class, so work for the next release keeps building while the drain lasts.
A class declared with `bin/fm-brief.sh --pr-drain <class>`, or with `bin/fm-promote.sh --pr-drain <class>` for a promoted scout (which refuses `security` and `cve`, because a promotion cannot check their Linear proof), exempts the ship's PR opening from the hold: `cve`, `security`, `sdlc-fix`, `brittle-test`, `gate-speed` or a landing job (`restack`, `red-gate-fix`, `returned-pr-fix`, `review`). `lee-explicit` and `production-outage` skip other caps but not this hold: their PR opening waits for the drain like any ship's.
When GitHub cannot be read, or `config/pr-drain-projects` is malformed, the state is unknown and a worker opens its pull request as usual; scouts, relaunches and secondmates are never held.
Every ship brief that opens a pull request (no-mistakes or direct-PR on a forge with pull requests) and declares no `--pr-drain` class, or declares `production-outage`, carries a PR drain check in its Definition of done: just before opening a new pull request the worker runs `bin/fm-pr-drain.py state` in its worktree, and while that prints `on` it pushes its branch only, opens no pull request and reports the branch; at `off`, `unknown` or `none` it opens the pull request as usual. A worker whose branch already has an open pull request, such as an unclassed fix to a returned or red PR, skips the check and finishes through its Definition of done, /no-mistakes included.
A ship brief scaffolded with `--project` while its repository is in drain also gets a `# PR drain` section saying so, unless its class is `cve`, `security`, `sdlc-fix`, `brittle-test`, `gate-speed` or a landing job; for `lee-explicit` that section carries the same check, and for `production-outage` it points to the check in the Definition of done.
A brief declaring `lee-explicit` (the captain's own explicit instruction) is refused at spawn unless its `## Captain's intent` section holds at least one double-quoted span and an ISO-8601 UTC timestamp such as `2026-11-16T18:19:06Z` on the same line or the line before it; the refusal names what is missing, and the quote itself is not verified.
A brief declaring `security` or `cve` (a high or critical security fix, which starts at once) must name its Linear item with `bin/fm-brief.sh --linear <PC-n>` to keep its exemption: while the repository is in drain, `bin/fm-spawn.sh` runs a read-only Linear query and keeps the exemption only when that item carries the label `security` (any case) and priority Urgent (1) or High (2). Otherwise the ship still launches, with a `warning:` line that names the item and what is missing (including when Linear cannot be read), and loses only its exemption: its launch brief carries the PR drain check, and the [CI slots](#ci-slots-configci-slots) check when the project declares slots, so its PR opening waits like any ship's. A brief that opens no pull request (local-only, Gerrit or external review) gets no Linear read and no added check. Out of drain, or when the drain state is unknown, it launches like any other brief with no added check; the same Linear query still runs, because it decides the brief's [branch-cap](#branch-cap-configpr-drain-projects) exemption.
The optional local, gitignored `config/pr-drain-off` switches the drain off for a listed project: one registered project name per line, `#` comments allowed, read from the same config directory and with the same inheritance as [`config/ci-slots`](#ci-slots-configci-slots). While a project is listed, `bin/fm-pr-drain.py state` prints `off <owner/repo> <n> (drain off by config/pr-drain-off)`, so no ship brief parks a PR on the drain and `gate` holds none on it; `open` and the CI-slot count are unchanged. To put PropertyCompass2 back in drain, list it in `config/pr-drain-projects` and remove it from this file. A malformed file (unreadable, or a project named twice) is named in the line and ignored. `bin/fm-project-mode.sh --pr-drain-off <name>` reads it back. Reason (Lee, main chat, 2026-11-26T14:29:24Z): "pr drain: go with (a) — switch the drain off for PropertyCompass2 now and amend the rule by PR so only the CI-slot gate holds PRs".
[`bin/fm-pr-drain.py`](../../bin/fm-pr-drain.py) owns the state, the start and lift points (`THRESHOLD` and `LIFT`), the drain record and the accepted classes, and the fleet alarm announces each change ([Fleet quota and secondmate alarm](away-and-alarms.md#fleet-quota-and-secondmate-alarm-configfleet-alarmjson)).

## Branch cap (config/pr-drain-projects)

A project the PR drain lists starts no new ship while its working branches are at or above twice the PR cap (Lee, main chat, 2026-12-06T13:55:34Z: "Branches with no slot to create a PR exhibit the same issues that too many open PRs does - too many changes away from staging head. Limit the number of working branches on PC2 to 2X the available PR slots - ~16.").
The cap is `2 x THRESHOLD` in [`bin/fm-pr-drain.py`](../../bin/fm-pr-drain.py) (`branch-cap` prints it), so it follows the PR cap and is currently 16.
The count has three parts, summed across every home:

- The repository's open PRs (`bin/fm-pr-drain.py branch-prs`): every open PR except a promotion PR (defined under [PR drain](#pr-drain-open-pr-drain-rule)) and a landing pile, drafts and held PRs included.
- Parked branches: a task record with `ready_branch=` and no `pr=` ([`bin/fm-ready-branch.sh`](../../bin/fm-ready-branch.sh)), a pushed branch with no PR.
- Ships in flight: a ship record with neither `pr=` nor `ready_branch=`.

Each branch counts once, by its branch name: a task record with `pr=`, or whose branch is the head of an open PR, is already one of the open PRs, and so is a record on a branch another record already counted. A scout or secondmate holds no branch.
Records come from every local home on this machine and from a remote home's cached summary (less than two hours old), the same sources [landing lag](#landing-lag-dataprojectsmd-landing-lag-token) reads.
A home whose parent is on another machine cannot read the parent's tree, so it counts its own tree, the summaries it holds and the parent's published rows (`config/parent-branch-rows`, built by `bin/fm-parent-branch-rows.sh` with each branch's stream mark and pushed to each remote home by the remote inherit push and by the parent watcher's remote-summary refresh every `FM_REMOTE_SUMMARY_INTERVAL_SECS`, default 1800 seconds, less the rows the parent learned from that home itself), once per branch name; a missing, stale (over `FM_PARENT_ROWS_MAX_AGE`, default 7200 seconds) or unusable copy is named as unread, never counted as zero.
`bin/fm-spawn.sh` reads GitHub before it takes the project lock and the task records under it, and defers a fresh ship at or above the cap like a landing-lag deferral: it creates nothing, leaves the backlog item queued, prints one `deferred:` line naming the count, the cap and the three parts, and exits 75.
A relaunch, a scout and a secondmate are never held, and neither is a project the drain does not list.
A ship whose branch is already one of the counted working branches (an open PR's head, a parked branch or a ship in flight, for example a pushed stack child relaunched after its parent merged) is not held either, because it adds no working branch; it prints one `branch-cap: task <id> resumes counted branch <branch> at <n> of <cap>` line on stderr, and its branch still counts once.
A production hotfix ship, one spawned with `--base-branch main` (the hotfix and emergency lanes), is never held either, because it adds no drift from staging (Lee, main chat, 2026-12-06T20:18:21Z: "We cannot have a hotfix take seven hours. If there had been an actual emergency ... it has to be able to be done in about less than 30 minutes").
A ship spawned with `--landing-exempt` is held like any other fresh ship, because it still adds a branch.
A ship that opens a pull request and declares a PR-drain exemption class with `bin/fm-brief.sh --pr-drain <class>` is not held either: `cve`, `security`, `sdlc-fix`, `brittle-test`, `gate-speed` or `lee-explicit` (the SDLC and gate-speed work, high and critical security fixes, and work Lee named), the list `bin/fm-pr-drain.py branch-exempt` reads from the drain's own exemption classes (Lee's standing rule, main chat 2026-12-06T13:55:34Z, routed by main, corr c7c59ca1084d78a8).
A `lee-explicit` brief still needs the quoted, timestamped word in its `## Captain's intent` section or the spawn is refused, and a `security` or `cve` ship is exempt only when its Linear item is labelled `security` with Urgent or High priority (the drain's own proof, read at spawn whether or not the drain is on); one that does not qualify is held like any other.
The landing jobs and `production-outage` are not exempt.
Each exempt spawn prints one `branch-cap: exempt (<class>) at <n> of <cap>` line on stderr, and `branch-cap: exempt (lee-explicit) at <n> of <cap> task <id>` for `lee-explicit`, whose quote is already in the brief; a value that cannot be read prints as `?`, and a project the drain does not list prints no count.
Nothing is discarded to get under the cap: the cap lifts as PRs land or branches are cleaned up.
A source that cannot be read (GitHub, this machine's task records, a remote home's summary, or the parent fleet's published rows, for a home whose parent is on another machine) is never counted as zero: the spawn names it on one `warning:` line and launches, unless the parts that were read already reach the cap.
`bin/fm-branch-cap.sh <project-dir>` prints the count on demand, for example `branches o/r 6/16 open=4 parked=1 in_flight=1`, and the fleet alarm announces each crossing ([Fleet quota and secondmate alarm](away-and-alarms.md#fleet-quota-and-secondmate-alarm-configfleet-alarmjson)).
[`bin/fm-project-capacity-lib.sh`](../../bin/fm-project-capacity-lib.sh) (`fm_project_branches`) owns the count and what an unreadable source means.

### Stream reservation (config/branch-stream-reserve)

Lee, main chat, 2026-12-27 ~20:18Z: "A - reserve 4 of the 16 PropertyCompass2 branch places for stream work in my order".
The reservation sets places aside within the cap; it adds none.
The optional local, gitignored `config/branch-stream-reserve` in the spawning home's own `config/` (read like [`config/ci-slots`](#ci-slots-configci-slots), but not inherited, so each home that spawns the project's ships carries the line) declares, per project, how many of its branch-cap places are kept for stream work, one `<project-name> <places>` line per project, `#` comments allowed. A home that spawns PropertyCompass2 ships carries:

```
PropertyCompass2 4
```

A project with no line has no reservation and the cap behaves as described above. A malformed file (unreadable, a count that is not a positive integer, or a project named twice) is the reservation unknown: `bin/fm-spawn.sh` names it on one `warning: branch-stream reserve for project <name> is unknown: ...` line and launches.
A brief marks stream work with one `Stream: <name>` line, read the way `bin/fm-spawn.sh` reads `PR drain:`. `none` in any case, an empty value or no line is not stream work. The streams are those in Lee's order: Wolverine, FSM, UX Beautiful, Sourced deals, Deal Modeller, Localisation, AI and Auth0.
A counted branch is stream work only when its task's brief, in the home that owns the task, carries that line: an open PR's head maps to a task through a task record's `branch=` (or `ready_branch=`), else to a remote home's ship with that branch, else through the branch name after its prefix; a parked or in-flight branch is its record's own task. Anything else counts as non-stream: a dependabot or landing branch, and a task with no brief or no line. A branch whose mark cannot be read (a brief that exists but is unreadable, or a ship on a remote home, whose brief this machine cannot read) counts as non-stream too but is also unknown.
For a fresh ship of a project with a reservation, `bin/fm-spawn.sh` defers a non-stream ship, one declaring a PR-drain exemption class included, while the non-stream branches are at or above the cap less the reserved places (12 of 16 with 4 reserved). The `deferred:` line, exit 75 and nothing created are the same as for the cap, and the line names the non-stream and stream counts, the total, the limit and the reservation. A stream ship starts whenever the total is under the cap, exactly as before: it prints one `branch-cap: task <id> is stream work (<name>) at <n> of <cap>` line on stderr, and at the cap the ordinary deferral holds it too.
A relaunch, a scout, a secondmate, a production hotfix ship and a ship resuming an already counted branch are never held by the reservation. Neither is a security or cve ship whose Linear item qualifies (labelled security, Urgent or High, the same test as its drain exemption) or a production-outage ship: each passes with one `branch-cap: task <id> passes the stream reservation (<why>)` line on stderr. A production-outage ship still meets the full cap (it is no branch-cap exemption); a qualified security or cve ship is exempt from the cap as well. An unqualified security or cve ship, lee-explicit and every other class stay held. Like the cap's own unreadable sources, an unknown mark never holds a ship alone: the spawn holds a ship only when the non-stream branches whose marks are known already reach the limit (the `deferred:` line then names what could not be read). When only the unknown marks keep the count under the limit, it names them on one `warning: branch-stream reserve for project <name> is unknown: ...` line and launches.
For a project with a reservation `bin/fm-branch-cap.sh` appends the split to its line, `branches o/r 12/16 open=8 parked=1 in_flight=3 stream=4 nonstream=8 reserve=4` (`stream=4+` when a brief could not be read or a remote ship's brief is out of reach, so the count is a lower bound), and the fleet alarm shows it as `<s> stream, <ns> non-stream` beside the count. Both stay as they were for a project with no reservation.
[`bin/fm-project-capacity-lib.sh`](../../bin/fm-project-capacity-lib.sh) (`fm_branch_reserve_lookup`, `fm_brief_stream` and `fm_project_branch_streams`) owns the file format and the classification.

## CI slots (config/ci-slots)

The optional local, gitignored `config/ci-slots` declares, per project, the total concurrent gate and admission slots across every host (S), so the fleet's running gates and admissions are measured against one number. They never cap open PRs (Lee, main chat, 2026-11-24T07:55:24Z: "I don't want you limiting the number of slots or anything like that. We need to keep pressing."; Lee, Captain's Log card sdlc-jam-fixes-after-cut item 4, 2026-11-24T08:17:21Z: "Accept all recommendations", cap active gates, not open PRs).
It holds one `<project> <slots>` line per project, in the same format as [project capacity](capacity.md#project-capacity-configproject-capacity): the project's registered name, then a positive whole number, with `#` comments and blank lines ignored.
The main home writes it (for PropertyCompass2 today, `PropertyCompass2 4`, Slarti's 2 slots plus Deep Thought's 2; to be confirmed with Slarti), and the inherited-local-material push copies it to every second-mate home, local and remote, so each dispatching home reads its own copy.
A project with no line is never held.
No cap on open PRs exists: a ship starts, builds to a finished, verified branch, and opens its PR at once (`bin/fm-spawn.sh` reads neither S nor any open-PR cap; only the [branch cap](#branch-cap-configpr-drain-projects) holds a ship start).
A brief for a ship of a project that declares S carries a CI slots check that the worker runs just before it opens a pull request, as it does the [PR drain](#pr-drain-open-pr-drain-rule) check, and passes the task id: `python3 bin/fm-pr-drain.py gate . <project> <task>`.
`gate` prints `open <owner/repo>` (or `none` off github.com) and holds no PR on an open-PR count cap, because none exists; it reads GitHub only for the [PR drain](#pr-drain-open-pr-drain-rule), after the two holds below, and an unreadable GitHub never holds.
It holds for three reasons, task order first, and then prints `hold <reason>` and exits 1: the task's own no-PR order, `state/<task>.no-pr` (written by `bin/fm-spawn.sh` from the `No PR:` line that `bin/fm-brief.sh --no-pr <reason>` puts in a push-only brief, removed at cleanup), a project freeze in the optional local `config/pr-freeze` (same config directory and inheritance as `config/ci-slots`), or the PR drain: while `state` reads `on` for the project, `gate` holds every task whose brief does not declare an exempt `PR drain: <class>` (`cve`, `security`, `sdlc-fix`, `brittle-test`, `gate-speed` or a landing job; `lee-explicit`, `production-outage`, an unproven `security` or `cve` class, no class and no task id are held), with `hold PR drain: ...`. The drain holds the PR opening only, never a ship start, and a project the drain does not list is never held by it (fleet rules section 3; the exempt classes are `DRAIN_OPEN` in `bin/fm-pr-drain.py`, a narrower set than `branch-exempt`).
`config/pr-freeze` holds the freeze reason on its first line; blank lines and `#` comments are ignored.
An optional `project <name>` line limits it to one registered project; without it the freeze holds every project the home gates.
An optional `until-live <version-url>` line makes the freeze clear itself: it holds while the JSON `version` field at that URL differs from the project's `origin/<default branch>:VERSION` in the local clone, and `gate` prints `open` once they match.
A malformed file, an unreadable URL or a missing `VERSION` prints `unknown <owner/repo> <why>`, never `open`, and the brief treats `unknown` as `hold`.
A brief for a `--no-pr` task, or for a project with a `config/pr-freeze` file, carries the check even without CI slots.
The optional local `config/pr-open-check` (same config directory as `config/pr-freeze`, but read from this home's config directory only and not inherited by secondmates, unlike `config/pr-freeze`) names a home's own pre-open check: one line holding a command, `#` comments allowed.
`gate` runs it as `<command...> <task-id>` after the task order and the freeze and before the drain, for every task with an id and a github.com repository, drain-exempt classes included, so the home's command decides its own exemptions (FLEET-895).
Exit 0 changes nothing, exit 1 prints `hold <first stdout line>` (a leading `hold: ` is stripped) and exits 1, and any other exit, a crash, an unreadable file or a timeout prints `unknown <owner/repo> <why>`, which the brief treats as `hold`.
The command has 90 seconds, or `FM_PR_OPEN_CHECK_TIMEOUT` seconds when set.
No file means no check.
The parked-branch flow stays in the brief, [`bin/fm-ready-branch.sh`](../../bin/fm-ready-branch.sh) and [ship landing](../../.agents/skills/ship-landing/SKILL.md): while `gate` prints `hold` or `unknown`, the worker pushes the branch, reports `done: branch <branch> pushed, no PR (CI slots)` and stops, and firstmate records it with `bin/fm-ready-branch.sh <task> <branch>` and releases it when `gate`, run with that task's id, prints `open`.
A `--no-pr` task is never parked or released: its brief tells the worker to push the branch whatever `gate` prints and report `done: branch <branch> pushed, no PR (no-PR order)`, which is the task's finished outcome; nobody opens a pull request for it.
`bin/fm-pr-drain.py state` and `open` count eligible PRs through one function, so they read the same PRs. A landing pile (a PR whose head branch starts `landing/pile-`, draft or ready) is a landing vehicle, not work, so it is never counted, whatever its title or body says; the member PRs it carries stay open and count on their own as ordinary PRs.
A stack counts once: an open PR whose base branch is the head branch of another open PR folds into the bottom PR of its chain, and that bottom PR's draft and `held` state decide the whole stack; a PR based on `staging` or another promotion PR's head branch, or on a branch whose PR is closed or merged, counts on its own, and the [branch cap](#branch-cap-configpr-drain-projects) still counts each member.
A draft PR is left out because GitHub says so (`isDraft`), and a promotion PR because of its branches ([PR drain](#pr-drain-open-pr-drain-rule) defines it).
A held PR (Slarti's Wednesday pile, a PR waiting for the captain's merge word) carries the GitHub label `held` (`HELD_LABEL` in `bin/fm-pr-drain.py`, the one definition).
The `held` label is the one hold record the drain and CI-slot counts read, and the only thing that leaves a ready PR out of them (the drain's eligible count and `open`, P).
A home holding a PR for the captain, waiting for Lee's merge word, sets the label at hold time, and the same home removes it when the hold ends; firstmate sets and removes nothing until automatic labelling, tracked as FLEET-635, lands.
No task record or cached home summary is read, so every home on every machine counts the same PRs: a task's `yolo` that is not on, or a backlog row held for the captain, leaves nothing out until its PR carries the label.
The count reads the label from the open-PR list it already makes, with no extra GitHub call per PR.
A brief declaring one of these `bin/fm-brief.sh --pr-drain` classes carries no CI slots check: `production-outage` (which the drain still holds), `cve`, `security` (unless its Linear item loses the exemption, above), `lee-explicit`, and the landing jobs `restack`, `red-gate-fix`, `returned-pr-fix` and `review`, which open no new PR.
The other drain classes (`sdlc-fix`, `brittle-test`, `gate-speed`) carry it, and a scout never does. `wolverine`, `lee-research`, `officer` and `scheduled` are no longer drain classes (main, corr 1bcca874e2229fbf, matching fleet rules v39): such work stays subject to the drain, and an officer or scheduled item that is really a brittle-test or SDLC fix declares that class.
A promoted scout's instructions carry it too.
A malformed file makes `state` read `unknown` (`gate` does not read it); it never refuses a spawn.
The fleet alarm announces a change only: a `working [key=ci-slots-over-<owner>-<repo>]` line when P, drafts left out, exceeds S and a `resolved` line with that key once P is back at or under S, each naming P and S ([Fleet quota and secondmate alarm](away-and-alarms.md#fleet-quota-and-secondmate-alarm-configfleet-alarmjson)).
[`bin/fm-project-capacity-lib.sh`](../../bin/fm-project-capacity-lib.sh) owns the file formats, [`bin/fm-pr-drain.py`](../../bin/fm-pr-drain.py) owns the open count, the held label, the gate and the exempt classes, [`bin/fm-ready-branch.sh`](../../bin/fm-ready-branch.sh) records and lists parked ready branches, and `bin/fm-project-mode.sh --ci-slots <name>` reads S back.

## Admission by class (data/projects.md admission= token, config/admission/)

A project entry may name an admission config with `admission=<config>`, for example `- PropertyCompass2 [no-mistakes +yolo merger=slarti admission=pc2] - ...`, so that `bin/fm-pr-merge.sh` merges a PR only after the captain has answered for every class of change that needs the captain's word.
The name points at this home's `config/admission/<config>`, a LOCAL, gitignored file with one `command=` line naming the project's own diff classifier, one `classes=` line listing the classes that need the captain's word, and an optional `clear=` line listing the verdict words that need nothing:

```
command=scripts/ci/classify-diff.sh --risk --stdin
classes=payments legal-text data-rewriting-migration protected-gate production
clear=none
```

The classifier runs in the home's copy of the project, never the PR's head, so a PR cannot rewrite the classifier that judges it.
It reads the PR's changed paths on stdin, one per line and including a renamed file's old path, and prints verdict words on stdout; every word must appear in `classes=` or `clear=`, and at least one must be printed, so a classifier that ignores its mode and prints another verdict refuses rather than admitting every change.
For each flagged class the merge is refused until task `<task-id>-admit-<pr-number>-<class>`, held with the title `Admit <pr-url>: <class>`, carries the captain's answer, recorded through `bin/fm-captain-hold.sh answer`; the refusal names each class and prints the exact `hold` and `answer` commands.
A closed call cannot be held again, so a re-raised call takes that task name with the first unused suffix from `-2` to `-9` and the same title; the merge check reads each of those names.
An answer is bound to its PR and to the classes it was given for, not to a head: a later push that flags no new class keeps it, while a different PR or a newly flagged class needs the captain's word again.
The answer is the captain's words: as with any captain hold, firstmate merges only when those words say yes.
A missing or malformed config, a classifier that fails or prints an empty or undeclared verdict, an unreadable or incomplete changed-file list, and a forge other than GitHub all refuse the merge rather than skipping the check, and neither `yolo`, `--attended-override`, nor the away posture skips it.
An optional `route.<class>=handoff:<home>` line hands a flagged class to merger home `<home>` instead of the captain: the merge is refused even with a captain answer, and in place of the `hold` and `answer` commands the refusal prints the `[handoff=<home>]` merger-handoff line, keyed `merge-handoff-<pr-number>` so `bin/fm-decision-sweep.sh` settles it once the PR merges, telling that home to merge only after a fresh reviewer who did not write the change records on the PR that it loosens no check (a change that loosens one goes to the captain); routed classes that name more than one home refuse with no handoff, because one PR has one merger.
The routed class must be one of `classes=`, a route naming the `authority` class is a config error that refuses every merge, and a route naming the merging home itself refuses with no handoff, so a route never admits or merges anything in its own home.
A class with no route keeps the captain-answer path above, and in an office the route is pinned by the same `admission-sha256` as the rest of the config.
For example, a `config/admission/transcript-archive` (and `local-jev`, the same with its own rules file) for the Alchemist office hands the scan gate to Slarti and keeps deploy and unit changes with the captain:

```
command=/path/to/bin/fm-reserved-classify.sh --rules /path/to/config/admission/transcript-archive.rules
classes=authority scan-gate
clear=none
route.scan-gate=handoff:slarti
```

```
**/scrub.py scan-gate
**/archive.py scan-gate
**/private-projects.json scan-gate
**/pii_gate.py scan-gate
deploy/** authority
systemd/** authority
```

A master in the main home may write each home path as the literal token `@OFFICE_HOME@`: `bin/fm-home-seed.sh --office` and every office authority push (`bin/fm-office.sh publish`, `bin/fm-config-push.sh`) copy the config and its `.rules` file with the token replaced by the office home, `bin/fm-office.sh publish` pins the digest of the master with the same replacement so it equals the digest of the office's own copy, and the main home reads the token as itself; a `--rules` path of `@OFFICE_HOME@/config/admission/<file>` reads the master's own `<file>`, and a master with literal paths is copied unchanged and seeds only the office home it names.
A project with no `admission=` token merges exactly as before, and like `merger=` the token is read from the merging home's own registry, which is not inherited.
`bin/fm-admission-lib.sh` owns the config format and classifier contract, `bin/fm-pr-merge.sh`'s header owns the merge-time check, and `bin/fm-project-mode.sh --admission <name>` reads the binding back.

### Path-rule classifier (bin/fm-reserved-classify.sh)

A project with no diff classifier of its own can use `bin/fm-reserved-classify.sh --rules <rules-file>` as its `command=`, for example `command=/path/to/bin/fm-reserved-classify.sh --rules /path/to/config/admission/firstmate.rules`.
The rules file is a LOCAL file in this home with one `<glob> <class>` rule per line; `#` comments and blank lines are ignored.
For each changed path the first matching rule decides its class, and a path matching no rule is clear.
The classifier prints the flagged classes sorted and one per line, or `none` when nothing is flagged, so `clear=none` and a `classes=` line naming every class the rules use complete the admission config.
Globs match the whole path and are case sensitive: `*` and `?` stay inside one path segment, `**` crosses segments (and `**/` also matches no directory), and `{a,b}` offers alternatives.
A rules file that is missing, has a line that is not exactly `<glob> <class>`, has an unbalanced brace, has a glob the platform's regex engine will not compile (BSD/macOS rejects an empty brace alternative such as `config{,.local}.json`, which glibc accepts), or names a class outside `[A-Za-z0-9._-]` (or `none`) makes the classifier exit 1 with nothing printed, so the merge is refused rather than admitted.
A path rule sees only paths, never content, so it cannot tell a data-rewriting change from an additive one; such classes stay with the captain.
`bin/fm-reserved-classify.sh`'s header owns the glob syntax and the refusal rules.

## Project git hooks (data/projects.md hooks= token)

A project entry may declare its own git hook installer with `hooks=<repo-relative path>`, for example `- PropertyCompass2 [no-mistakes +yolo hooks=scripts/install-git-hooks.sh] - ...`.
The installer must be a tracked file in the clone and only set the clone's `core.hooksPath`; only the token declares it, and firstmate never infers an installer from file names.
A clone whose installer never ran has no project hooks, so every commit made there skips the project's own pre-commit checks.
Project initialization runs the installer once after the clone exists, and `bin/fm-fleet-sync.sh` runs it after a successful refresh of any clone whose hooks are not live, printing one `<project>: hooks: repaired` or `<project>: hooks: failed: <reason>` line.
Fleet sync skips a clone it does not refresh (dirty, off its default branch, stuck, offline, or with no origin), so its hooks stay inert until `bin/fm-project-hooks.sh ensure <project>` runs by hand.
Session start prints a `HOOKS_INERT:` diagnostic for each registered clone whose declared hooks are not live, naming that command, and for each clone whose `hooks=` token is refused.
Live means the clone's own config sets `core.hooksPath` and the directory it names exists; the check ignores the `GIT_CONFIG_*` override that every firstmate-launched session injects.
A project with no `hooks=` token is never touched, and the registry is not inherited, so every home that clones the project must carry the token.
`bin/fm-project-mode.sh --hooks <name>` reads the binding back and refuses a malformed value, and `bin/fm-project-hooks.sh`'s header owns the check and repair.

## Ready evidence (data/projects.md ready-evidence= token, config/ready-evidence/)

A project entry may name a ready-evidence command set with `ready-evidence=<name>`, for example `- PropertyCompass2 [no-mistakes +yolo merger=slarti ready-evidence=pc-ready] - ...`.
The command set is the local, gitignored bash file `config/ready-evidence/<name>` in the same home, run from the project clone with the PR or review URL as `$1`, the named head as `$2`, and `FM_BIN` set to the home's `bin` directory, under `bash -e -o pipefail` so every command in it must succeed.
It runs only where a done is registered: `bin/fm-pr-check.sh`, including the merge-time re-record that runs before the merge, and `bin/fm-review-check.sh`.
Registration runs it before `bin/fm-pr-check.sh` hands a PR to its `merger=` home, and `bin/fm-pr-merge.sh` runs it, without recording a verdict, before it prints the handoff line on a merger refusal, so a fail hands nothing off; in a home with `config/pr-register-scan`, the next watcher scan sweep runs it again, and elsewhere the PR is registered again by hand.
Each run records its verdict in the task's metadata as one `ready_evidence=<pass|fail> <head> <url> [<line>]` line, and a fail refuses the registration.
Every other done check, such as `bin/fm-crew-state.sh` and fleet snapshots, only reads that record and never runs a command: a recorded fail reads blocked with its line (a recorded deferral, below, reads paused instead, because it waits on someone else), and a done whose URL or head has no matching record reads blocked as not yet checked until registration runs the evidence.
The file lives in captain-private config rather than the project or the worker's copy, because a worker that can edit its own evidence check has no check.
A missing file, a missing clone, a malformed token, or a run longer than its limit is a fail.
A command whose first output line, after dropping `gh`'s own wait hints, starts `deferred:` and that exits 1 says "not yet, by design" (for example a lower stack member, admitted only at its top): the registration is still refused, but the scan in `bin/fm-pr-check.sh` marks it and queues no `check: pr-register` wake, and retries it on every sweep.
The limit is `FM_READY_EVIDENCE_TIMEOUT` when set, else the `# fm-ready-evidence-timeout: <seconds>` line in the command set's first five lines, else 30 seconds.
A local-only project has no registration step, so it must not register ready evidence.
Like `merger=`, the registry is not inherited, so every home that checks the project's handoffs must carry the token and the file.
A project with no `ready-evidence=` token keeps today's done gate exactly.
`bin/fm-project-mode.sh --ready-evidence <name>` reads the binding back, and `bin/fm-dod-lib.sh`'s header owns how the command set runs.

For PropertyCompass2, whose `scripts/claude-hooks/verify-pr-review.py` reads a PreToolUse payload on stdin and always exits 0, the command set tests the hook's decision and the PR body headings, then requires the PR's last `pc-pre-handoff:v1` admission receipt and a `review-evidence` marker to name its live head (`bin/fm-pr-head-evidence.sh` owns that check):

```bash
decision=$(printf '{"tool_name":"Bash","tool_input":{"command":"gh pr merge %s --merge --match-head-commit %s"}}' "$1" "$2" \
  | python3 scripts/claude-hooks/verify-pr-review.py)
printf '%s' "$decision" | jq -e '.hookSpecificOutput.permissionDecision == "allow"' >/dev/null \
  || { printf '%s' "$decision" | jq -r '.hookSpecificOutput.permissionDecisionReason'; exit 1; }
body=$(gh pr view "$1" --json body -q .body | tr -d '\r')
for heading in Testing Risk 'How to revert'; do
  grep -Eq "^#+ $heading\$" <<<"$body" || { echo "PR body has no $heading heading"; exit 1; }
done
"$FM_BIN/fm-pr-head-evidence.sh" --receipt pc-pre-handoff:v1 admission --marker review-evidence "$1" "$2"
```

## Stacked tasks (bin/fm-brief.sh --stacked-on)

A ship whose work builds on an unmerged pull request is dispatched stacked on it, not held until the parent merges.
Lee, main chat, 2026-12-13T15:11:44Z: "YES, start using it again. It saved a lot of time".
A project's own rule says the same where it has one, for example PropertyCompass2's `.claude/rules/sdlc.md` "Stacked PRs are the default".
The parent is the task whose record in `state/<parent>.meta` has a `pr=` and a `branch=` that origin already carries.
Either the child's backlog item has a `blocked-by` edge to that task, or the captain names it.
Stacking reuses the base-branch machinery.
The child's base is the parent's branch, so its copy starts at `origin/<parent-branch>`, its pull request opens against that branch, and `base_branch=` in its task record carries it.
Dispatch is three steps.

1. Release the dependency edge with `bin/fm-tasks-axi.sh unblock <child> --by <parent>` and note `stacked on <parent> <PR URL>` in the item, because `bin/fm-spawn.sh` refuses a blocked backlog item.
2. Scaffold the brief with `bin/fm-brief.sh <child> <repo> --mode <mode> --stacked-on <parent-branch>`, plus the project's usual `--branch-prefix` and other flags.
   It writes the `Base branch:` line and a `Stacked on:` line under `# Setup`.
   The Definition of done tells the worker to open its PR against the parent, to merge `origin/<parent-branch>` into its branch (a normal merge, never a rebase) when the parent moves, and to republish without a force-push.
   On direct-PR that is a plain `git push origin <branch>`; on no-mistakes it is a new `no-mistakes axi run` with the same `--base-branch`.
   `bin/fm-dod-lib.sh` (`fm_stack_valid`, `fm_stack_note`) owns the rules and the text: no-mistakes or direct-PR on no forge, never local-only.
3. Spawn with `bin/fm-spawn.sh <child> <project> --mode <mode> --yolo <on|off> --base-branch <parent-branch>`, the same branch the brief names.

A task spawned on one base and later steered onto a parent branch changes its record with `bin/fm-send.sh <task> --base-branch <parent-branch> <steer text>`.
It checks that the branch exists on the project's origin (a local branch for a project with no origin), rewrites `base_branch=` in the task record before the steer is delivered, and refuses with the record unchanged otherwise.
A parked task's unpark relaunch and every later reader of the record then use the new base; steer text alone never changes it.
The stored brief is not rewritten, so the steer text states the new base and the restack command.

The capacity guards treat a stacked ship like any other fresh ship.
It holds one project place and one working branch, counted once under its branch name and then as an open PR.
The landing lag and the branch cap hold it, because stacking does not reduce its branch count; only the `--base-branch main` hotfix lane is exempt, and the branch cap admits a ship that resumes an already-counted branch ([Branch cap](#branch-cap-configpr-drain-projects)).
The project's merger lands each PR, and `bin/fm-pr-merge.sh --stack` merges a GitHub stacked pull request set in attended posture.
GitHub retargets the child to the parent's base only when the parent's head branch is deleted on merge, so the Definition of done tells the worker to retarget a PR still based on a merged or deleted parent branch with `gh pr edit <n> --base <parent's base>` and recheck it before it reports the PR ready.
The single-PR path of `bin/fm-pr-merge.sh` also refuses a GitHub PR whose base is a merged, closed or deleted parent branch, and prints that retarget command.
A base counts as a dead parent only while its current tip is still the head of a merged or closed PR, so a trunk that has taken commits since a release PR from it merged is live.
The repository's default branch and the `staging` promotion head (`PROMOTION_HEAD` in `bin/fm-pr-drain.py`, read with `bin/fm-pr-drain.py promotion-head`) are never refused, so PRs into `staging` keep merging right after a promotion PR merges.

## PR text selection (data/projects.md pr= token)

A project with no `pr=` token keeps today's behavior: the no-mistakes pipeline's `pr` step writes the pull request title and body and refreshes them on every validated push.
A project whose outside maintainer reviews and merges, and whose hand-written PR text the pipeline would overwrite, is registered `[no-mistakes pr=manual]`.
`pr=manual` is the one accepted value, off by default, read like `forge=`: `bin/fm-project-mode.sh --pr <name>` reads it back, and its header owns the grammar and refusals.
It applies to a `no-mistakes` ship on a project with no `forge=` binding only, so the registry refuses it on `direct-PR`, which already leaves the PR text to the worker, on `local-only`, which opens no PR, and beside a forge.
Firstmate passes it to `bin/fm-brief.sh --pr manual` at intake the same way it passes `--forge`, `bin/fm-spawn.sh` refuses a brief whose `pr=` disagrees with the registry, and `bin/fm-promote.sh` reads it from the registry.
The generated brief then has the worker pass `--skip pr,ci` on every `no-mistakes axi run`, write the PR title and body itself, open or update the PR with `gh-axi`, and wait for the PR's checks; `bin/fm-dod-lib.sh` owns that text.
The token is the thin registry form of no-mistakes' own keep-text option, [kunchenguid/no-mistakes#1648](https://github.com/kunchenguid/no-mistakes/issues/1648), and is meant to map onto it once that exists.

## GitHub Enterprise hosts (config/github-hosts)

`config/github-hosts` is an optional local, gitignored file naming the GitHub Enterprise hosts whose pull request URLs this home accepts, one lowercase hostname per line, such as `leadsonline.ghe.com`.
The PR library reads `github-hosts` from `FM_CONFIG_OVERRIDE` when nonempty, otherwise from `$FM_HOME/config`, falling back when `FM_HOME` is unset or empty to `config/` under the library's own code root, captured when the library is sourced.
`github.com` needs no line and is always accepted.
Blank lines, `#` comments, and any other line authorize nothing: only a line equal to the host is a match, so the file cannot be made to allow more than it spells out.
An absent, unreadable, or symlinked file authorizes no Enterprise hosts.

GitHub pull request URLs are otherwise identical on every GitHub host, so a hostname's shape cannot show whether it is a GitHub host or a look-alike such as `github.com.evil`, and [`bin/fm-pr-lib.sh`](../../bin/fm-pr-lib.sh)'s `fm_github_host_allowed` accepts an Enterprise host only when this file names it.
That covers registration through `bin/fm-pr-check.sh`, the merge poll, `bin/fm-pr-merge.sh`, and the merge-outcome and teardown reads, which all carry the parsed host through `gh` and `gh-axi` via `GH_HOST`.
A host named here still needs its own `gh` authentication (`gh auth login --hostname <host>`), exactly as `gh` itself requires.

The file is local to each home and not part of secondmate inherited configuration, so a secondmate home that serves such a project names the host in its own copy.
The host is part of each recorded PR identity, so removing a host while a task's pull request is still open stops that task's merge monitoring rather than pointing it at another host.

## External review tool (config/external-review.md, config/external-review-url, config/external-review-backup)

These optional local, gitignored files configure a home's `forge=external` projects; a home with no such project needs none of them.

| File | Required | Meaning |
| --- | --- | --- |
| `config/external-review.md` | yes, for any `forge=external` scaffold or spawn | Worker instructions for the home's review tool: how to validate, upload, and read review state, and which state is the stopping point. `bin/fm-dod-lib.sh` appends it verbatim to the Definition of done under `## Review tool instructions (home configuration)`. |
| `config/external-review-url` | no | One extended regular expression a ready review URL must match in full. Without it, any `https://` URL with no whitespace, control characters, query, or fragment that is not a forge pull request URL is accepted. |
| `config/external-review-backup` | no | Line 1 names a git remote in the project clone that is the captain's personal backup remote; an optional line 2, `prefix=<ref-prefix>`, sets the backup ref prefix, default `backup/`. |

A missing, unreadable, or empty adapter stops the scaffold or spawn, as does an adapter carrying its own `Delivery contract: mode=` line, because a worker with no upload instructions would otherwise improvise a push.
A backup remote named `origin`, absent from the project clone, or pointing at one of origin's URLs stops the spawn, as does a backup prefix that is empty, invalid, or equal to or starting with the task branch prefix.
The files are static, never executed, and local to each home rather than part of secondmate inherited configuration.
`bin/fm-external-review-lib.sh`'s header owns the readers, and [`docs/external-review-forge.md`](../external-review-forge.md) owns the backup rule and its teardown consequence.
