---
name: officer-roles
description: Load on a `check:` wake from `state/officer-<id>.check.sh`, on any `OFFICER:` session-start line, before adding, registering, or retiring an officer, and before reading or acting on an officer's findings.
user-invocable: false
metadata:
  internal: true
---

# Officer roles

An officer is a role agent owned by the primary home.
It reads fleet records on its own cadence (daily, or every N hours), writes only its findings lane, and reports one line to its first mate.
It never acts on the fleet.
[`docs/configuration/officers.md`](../../../docs/configuration/officers.md) "Officers (data/officers.md)" owns the registry schema, and `bin/fm-officer.sh`'s header owns the mechanics.

## Authority

An officer may:

- read fleet records: this home's and local second mate homes' `state/` status logs, meta, and fleet ledger, `data/<id>/` reports, the backlog, the session archive, GitHub read-only, and, for a friction officer, the Captain's Log cards and tap replies fleet-app serves at `GET /api/captains-log`, `GET /api/captains-log/archive` and `GET /api/captains-log/replies`; a progress officer also reads Linear and registered remote homes read-only; a surgeon officer also reads the fleet app's `GET /api/runs`, each live nightly job's latest result and `GET /api/sweeper-results`; a page-check officer reads each fleet-app page's `GET` endpoint, this home's status logs, the standing rules in `data/captain-shared.md`, and a card's PR state through `gh-axi api GET`, all read-only; a corpus officer reads only the counts, timestamps and names its script returns from each corpus input, over `ssh -o BatchMode=yes` (never a transcript, a corpus row or a harvested memory record); a library officer reads the librarian-audit job's newest `result.json` and `findings.json`; an engineer officer reads the fleet app's `GET /api/engine-room/*` (stage timings, test durations, coverage), all read-only; an improvement officer reads GitHub with `gh-axi api GET` only, the landing-truth facts file, each readable home's fleet ledger and status logs, the gate-usage records, and the archive manifests' PR URLs, costs and token counts (never a transcript), all read-only;
- write its own lane, `data/officers/<id>/`: dated findings (including the friction officer's velocity file, the progress officer's state and executable start requests, the page-check officer's `state.json`, and the corpus and library officers' `reported.json`, with the corpus officer's `nights.json`, and the improvement officer's `prs.json`), its digest marker, `runs.log`, and its `check-record.*` files;
- print its one report line from its watcher check;
- for any Linear write, only when its registry line says `writes: linear`: what it may file, update or raise, its team, labels and caps are in [`docs/officers/contract.md`](../../../docs/officers/contract.md) and its own rubric under `docs/officers/` (a fleet finding files in team FLEET, not team PC); the landing officer's grant is the bullet below;
- for a landing officer, unless its registry line says `writes: none`, reopen or report what PropertyCompass2's release path missed, through `linear-axi` `--dry-run` then `--verify`, at most `max-corrections` written items a run (skips do not count):
  never write Done or Released; for an item not Done or Released whose every linked PR the landing-truth facts show merged and in production, with no open sub-issue and no open PR naming it, comment once (not repeated for the same item and PRs) on the release-path issue (`--release-issue`, PC-4688) naming the item, PR URLs and production version, or move a Done item the facts name, with a linked PR merged that never reached main (`on_main` false) or any release, to its `reopen-state` (default Backlog: the officer sees no live worker); a Done item on main but not yet in production is release lag, reported and never written;
  no Linear write is made when the facts name no `production_sha` or their `generated_at` is missing or older than `max-facts-age` hours (default 36), and a `stale-facts` finding is raised instead;
  each correction first re-checks that Linear still shows the state the facts recorded, then writes an evidence comment quoting the landing-truth record it used, and is logged with that record in its findings.

An officer may never:

- drain, acknowledge, or otherwise touch the wake queue;
- spawn, steer, interrupt, relaunch, merge, land, or clean up any worker or second mate;
- answer, hold, or close a captain call, or edit Captain's Log cards;
- write to a project, another home, or any record outside its lane, Linear aside as above, or post its findings to fleet-app or any other service (the fleet app pulls a friction officer's velocity findings file and a progress officer's `progress-state.json` from its lane);
- write In Staging, or make any Linear change beyond the landing officer's reopen and release-miss comment above and the writes its registry line, `docs/officers/contract.md` and its rubric allow;
- collect landing facts itself: the fleet-app landing-truth job owns them, and the officer only judges them;
- run crew of its own, or call a model in slice 1 (`model: none`).
- for an improvement officer, write or file anything beyond its lane: it is `writes: none` and its weekly digest proposes nothing ([`docs/officers/improvement-rubric.md`](../../../docs/officers/improvement-rubric.md)).

A second mate home never runs officers; the primary home's officers already read the fleet.

## Adding and retiring

Add the registry line, then run `bin/fm-officer.sh register <id>`, which installs and trusts `state/officer-<id>.check.sh`.
Retire with `bin/fm-officer.sh retire <id>`; it removes the check and the line and keeps the findings.
Never hand-write the check script or its trust record.

Before registering an officer, answer these design questions in its registry notes or rubric:

1. What triggers it?
2. What does it do, and which services does it read and write?
3. What does it trigger next?
4. Where does a human re-enter?
5. What stops two runs doing the same work?

Every officer is a ticket source and starts work, so also answer what stops it filing the same ticket twice.
The answers to 5 and the duplicate question already exist: the stable key or fingerprint search, the local-jev duplicate check above 0.85 and the found count in `docs/officers/contract.md`, and the handled-once start rule.
A new officer points at them and states only what it adds.
(Adapted from mattpocock/skills, MIT, the software-factory skill.)

## Session memory and quota ceiling

An officer with a named session follows [Officer session memory](../../../docs/configuration/officers.md#officer-session-memory-named-sessions), which owns the contract.
In short: store `officer-<id>`, read the lane's latest state and run one bounded `memory_search` in that store on every launch or relaunch, write only to that store, and treat the lane files as the record.
Before placing an officer session on a Claude account, honour `config/officer-session-quota-ceiling` when the home has one ([Officer session quota ceiling](../../../docs/configuration/officers.md#officer-session-quota-ceiling-configofficer-session-quota-ceiling)).

## Handling an officer wake

A `check:` wake from `state/officer-<id>.check.sh` reading `officer <id>: <date>: <n> actionable finding(s) in <path>` is one new digest.
The officer's `consumer:` field decides who that digest wakes: main only when `main` is listed, and each listed office through its own `lane:<id>` source, which that office handles under `office-roles`; the failure line always wakes main.
Main leaves a digest it is not a consumer of to that office.

1. Read the digest file it names; the `.json` beside it holds every session fact behind each finding.
2. Treat ordinary findings as evidence, not authorization; progress start requests use the standing authority and execution contract in [Progress officer](../../../docs/configuration/officers-progress.md#progress-officer), and surgeon start requests the same execution contract under [`docs/officers/surgeon-rubric.md`](../../../docs/officers/surgeon-rubric.md).
3. Route work the evidence supports through ordinary intake; file a tracker item only under the captain's standing rules for findings, and hold a real captain call through `bin/fm-captain-hold.sh hold`.
4. Do not re-wake the captain for a digest with nothing new; the check already stays silent on repeats and empty digests.
5. An office captures its outcome for each finding it acts on under `office-roles` "Capturing officer-finding outcomes".

An officer's digest line reaches main only when its registry `consumer:` field lists `main` (the default), and reaches an office through that office's `lane:<officer-id>` wake source; the failure line always reaches main.
A surgeon digest's `findings` are intake findings (real, won't fix, or needs a decision, with `tracked` and `filing` fields), and its `archive_findings` are the session join's.

For a progress, surgeon, friction, corpus or library digest, firstmate runs the adjacent `<date>.start-requests.sh` to enqueue the automatic starts addressed to its home, then processes those inbox notes through ordinary intake without another prioritization decision; a `start-home` office's own lane check delivers the requests addressed to it.
Apply the linked contract's freshness and readiness checks first; route its `asks_for_lee` to Captain's Log cards through the ordinary hold path.
The officer itself still never spawns or steers; executing the handoff and dispatching are firstmate's actions.

For a page-check digest, route each finding by its `route` line: cl-keeper closes or corrects the named card, and a page owner fixes a stale or failing page; the officer itself never edits a card or a page.
Read the friction digest's `repeat-ask` findings as a standing request: make the instruction automatic work, then tell Lee once.

A wake reading `officer <id>: <key>: run failed <n> time(s): <reason>` means the scheduled run gave up for that run key (a date, or an interval officer's `YYYY-MM-DDTHH` slot).
Fix the named cause, then rerun it with `bin/fm-officer.sh run <id> --date <key>`.

## Session-start OFFICER lines

Each `OFFICER:` line names its fix.
An unregistered or out-of-date check is repaired with `bin/fm-officer.sh register <id>`, which also covers a home that moved hosts or firstmate copies.
A stale officer has not finished a run within two cadences; read its `runs.log` and `run-output.log` before rerunning.
