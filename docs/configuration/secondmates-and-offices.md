# Secondmates and offices

Part of the [configuration reference](../configuration.md).

## Post-merge update (config/no-post-merge-update)

When a firstmate pull request merges, the primary home starts `bin/fm-update.sh` detached through `bin/fm-post-merge-update.sh`, so every local and remote secondmate home and code root fast-forwards without waiting for `/updatefirstmate`.
Two paths start it:

- the primary home records the merge itself, and the task's project shares firstmate's repository lineage;
- a secondmate or office home records the merge and reports `done [key=merged-<id>]: merged <id> <pr-url>` on its parent channel. The primary's watcher reads the newly appended status lines and checks the pull request itself: the URL must name the repository `fm-update.sh` fetches from (the code root's origin or its `config/self-update-source` remote), and a read-only `gh` or `gh-axi` read must show it merged. The first scan in a home only records where each status log ends, so merges reported earlier start nothing.

A durable per-PR marker under `state/.post-merge-update/` means a pull request seen by both paths, or reported twice, starts one update; merges in other projects start nothing, and a secondmate or office home never starts one itself.
`fm-update.sh` holds a per-home lock, so this run and a manual `/updatefirstmate` wait for each other (up to `FM_UPDATE_LOCK_WAIT` seconds, default 900) instead of racing.
It carries every guard `fm-update.sh` has (clean tree, ancestry, branch, self-update source) and never forces, stashes, restarts, or relaunches a session; restarts stay with `/updatefirstmate`.
Success is silent; a skipped home, a failed update, or a child-reported merge that `gh` could not read raises one `check:` wake in the primary home.
When a remote secondmate is skipped, including a malformed update result, that wake also names a kept copy of the `fm-update.sh` output under `state/.post-merge-update/raw-update-*.log` (the newest five are kept), which quotes the host's last stdout and stderr lines.
Create the empty, home-local `config/no-post-merge-update` file to opt that home out.

## Secondmate routes (data/secondmates.md)

Persistent secondmate routes live locally in `data/secondmates.md`.
The concise single-line route contract is owned by the [`secondmate-provisioning` skill](../../.agents/skills/secondmate-provisioning/SKILL.md#routing-table), including the parser-compatible fields, one-sentence summary requirement, `home:` pointer to the seeded charter, and limit on extra registry prose.

### Remote routes and validation

A remote route adds `host:` and `root:` before the existing fields and places the whole secondmate home on that SSH host; it does not make ordinary workers remotely placeable.
[`remote-secondmates.md`](../remote-secondmates.md) owns current remote setup, operation, and safety behavior.

#### Remote Herdr session (`~/.firstmate/remote-herdr-session`)

On the remote host's account, this optional file names the Herdr session its remote second mates use.
Without it, they use the code root's reserved `fm-remote` session (or `fm-remote-<root-id>` for a second root on the account), exactly as before.
The file holds one session name on its first line and nothing else, for example `default` to put the mates in the Herdr you watch.
The name uses letters, digits, dot, underscore, and dash, starts with a letter or digit, stays within 64 characters, and is never `fm-remote` or `fm-remote-*`.
The file must be a plain file; a symlink, a second line, or an unusable name makes launch, route, and the readiness doctor refuse and name the file, and makes state read `unverified`.
Every remote control verb and `bin/fm-remote-doctor.sh` read it on the host, so the parent's configuration needs no change.
A selected session is yours: the doctor only checks that its server is running (and, on macOS, was born in the login session), reports each gap as a human step, and never creates, owns, reloads, or stops it.
Remote [launch](../remote-secondmates.md#launch-or-recover) records the plain session name only when the host reports it as selected.
Changing or removing the file does not move an existing mate: the host refuses an endpoint recorded in another session until it is rebound with [`adopt`](../remote-secondmates.md#adopt-an-agent-that-is-already-running).

Use `fm-home-seed.sh validate` to check the complete operational registry contract documented by the command itself.
The main first mate routes by reading those scopes with judgment; the project list is provisioning data, not exclusive ownership.

### Provision a local home

Use `fm-home-seed.sh <id> - {<project>...|--no-projects}` to lease a fresh local firstmate worktree for the secondmate home.
For remote provisioning, including supplied project origins, follow [Remote second mates](../remote-secondmates.md#provision-a-route).

Use the deliberate `--no-projects` signal only for a firstmate-repo domain that needs no separate project clones.
It cannot be combined with a project list, and omitting both still fails loudly.

A project-less seed requires no existing project clones or `data/projects.md` entries in the home, so it refuses a populated-home conversion without changing that home.
A preexisting project-bearing charter is also refused until it is re-scaffolded with `--no-projects` or removed.

The lease is held under the secondmate id until explicit retirement or seed rollback returns it, so normal restarts do not free or recycle the home.
Teardown of a leased home fails closed if `treehouse return` cannot release the lease; plain-clone homes with no treehouse pool slot are removed directly.

### Project modes and backlog handoff

Secondmate routes cover `no-mistakes` and `direct-PR` projects; `local-only` projects remain main-firstmate work.
For `no-mistakes` projects, seeding initializes only projects newly cloned into a secondmate home and refuses to mutate a preexisting clone that is not already initialized.

After creating a secondmate, move existing main-backlog queued items that you have judged in-scope with `fm-backlog-handoff.sh <secondmate-id> <item-key>...`; it refuses In flight, Done, or non-secondmate homes, and its [script header](../../bin/fm-backlog-handoff.sh) owns route-specific wake outcomes and retries.
Set `FM_SECONDMATE_CHARTER` to seed from inline charter text when no filled charter brief exists; set `FM_SECONDMATE_SCOPE` when the routing scope should differ from the charter text.

The seeded home's `data/charter.md` owns the standard secondmate lifecycle and escalation contract; the route file points to it through the existing `home:` field instead of adding another pointer.

### Identity markers and upgrades

Each seed writes an `.fm-secondmate-home` identity marker at the home root, alongside a durable `.fm-secondmate-parent` record of the home's route to its parent (see "Provision a route" in [`docs/remote-secondmates.md`](../remote-secondmates.md)).
The tracked root `.gitignore` ignores both markers, so validation can read them without making a freshly seeded home appear dirty to porcelain-based safety checks.

This does not relax protection for any other untracked file.
An existing linked-worktree home that predates this rule advances through its marker-only state during its next bootstrap or spawn local sync, after which Git ignores the marker normally.

A local standalone-clone home cannot receive a primary-local commit through that no-fetch sync, so it receives the rule through `/updatefirstmate` instead.

## Correlated reply child state (config/reply-child-state)

The optional local, gitignored `config/reply-child-state` presence flag enables child results on correlated secondmate replies.
Create the empty file in both the parent home and each participating secondmate home to enable the complete record path.
The file is not inherited, and no other setting enables this behavior.
As with other config files, `FM_CONFIG_OVERRIDE` selects the effective config directory.

In an opted-in secondmate, the report helper accepts `--task <child>` and appends the child's current `bin/fm-crew-state.sh` verdict.
In an opted-in parent, resolving a request adds the child fields and overall label to its pending-reply record, and an escalation close includes that result.
A charter generated by an opted-in parent includes the child-report instruction, conditional on the secondmate also opting in.
[`bin/fm-pending-reply-lib.sh`](../../bin/fm-pending-reply-lib.sh) owns the fields, verdict mapping, and missing-result rules.

Without this file, helper arguments and output, new pending-reply records, escalation-close notes, and generated charters retain their original behavior.
Removing the file disables future child-state reads and recording without deleting results already recorded.
The parent still resolves correlated replies regardless of either home's setting.
Routine replies do not display the overall label, even when recording is enabled.

## Offices (data/offices.md)

An office is a second mate that runs a standing role mandate instead of idling.
`bin/fm-office.sh`'s header owns the mechanics; this section owns the registry schema.
Offices live in the primary home's `data/offices.md`, one line per office, in the same line family as [Officers](officers.md#officers-dataofficersmd), whose grammar `bin/fm-registry-line-lib.sh` owns:

```text
- <id> - <one-sentence mandate> (role: <role>; runs-on: <hosts>; dispatch: <projects>; merge: none | <projects>; merge-via: none | <project>=<home>,...; auto-merge-classes: none; wip: 1-99; tick: every Nh; sources: <sources>; added YYYY-MM-DD)
```

| Field | Meaning |
| --- | --- |
| `<id>` | The id of a second mate registered in `data/secondmates.md`; the office's home is that mate's home |
| `role` | `navigator`, `quartermaster`, `alchemist` or `librarian`; any other role name is refused |
| `runs-on` | Comma-separated hosts; the second mate's `host:` (or this host, for a local route) must be in it, and `macbook` is refused |
| `dispatch` | Comma-separated project names; each must be listed in the office home's `data/projects.md` |
| `merge` | `none`, or the projects the office merges: a subset of `dispatch`, each carrying `admission=<name>` in the office home's `data/projects.md` |
| `merge-via` | `<project>=<home>` pairs for projects another home merges: a subset of `dispatch`, disjoint from `merge`, each carrying `merger=<home>` in the office home's `data/projects.md` |
| `auto-merge-classes` | Must be `none`; no class auto-merges yet |
| `wip` | The most live tasks the office may run at once, 1 to 99; a landing task, a ship whose ready PR is handed to another home's merger with nothing left open, holds no place, and neither does a parked ready branch, a ship that finished as a pushed branch with no PR (`ready_branch=` and no `pr=`), no open decision, a stamped done line as its latest event and no steer since, while [project capacity](capacity.md#project-capacity-configproject-capacity) and [landing lag](projects-and-forges.md#landing-lag-dataprojectsmd-landing-lag-token) still bound every spawn (`bin/fm-office-authority-lib.sh` owns the definition) |
| `tick` | `every Nh` (N from 1 to 24) |
| `sources` | Comma-separated `tick`, `upstream`, `ratchet`, `research`, `idle-maintenance`, `lane:<officer-id>` or `lane:<officer-id>:high`; each officer id must be listed in `data/officers.md` |

Each source is a watcher check in the office home's own `state/`, so it wakes the office and never main.
`bin/fm-office.sh register-sources`, run in the office home, installs and trusts one `state/office-<source>.check.sh` per listed source, and `bin/fm-office.sh check <source>` is its body; the script's header owns what each prints and when it stays silent.
`tick` fires once per slot of the office's `tick` cadence, and again at once when the live count falls (a task finished, was torn down or had its PR handed off), when a place under `wip` is free and work could start; `lane:<officer-id>` fires once per new digest of that officer in the parent home (on a remote office, in the copy the parent pushed); `lane:<officer-id>:high` fires only for findings the digest's `.json` marks high or critical; either also delivers a progress, surgeon, friction, corpus or library digest's start requests addressed to the office (see [Progress officer](officers-progress.md#progress-officer), [Surgeon](officers.md#surgeon), the friction officer's started-by-default findings above, the [Corpus officer](officers.md#corpus-officer) and the [Library officer](officers.md#library-officer)).
`upstream` is the daily check for new commits on the firstmate upstream: the optional local `config/firstmate-upstream` holds one line, `<remote-or-url> [<branch>] [<fork-ref>]` (branch defaults to `main`, fork-ref to `origin/main`), and the source wakes the office once per new upstream head with the commit count, the merge-base..head range and the newest subjects; it is silent when the fork already has everything, when the file is absent, and on a transient fetch failure (a failure lasting 24 hours is reported once).
It is the one source that contacts another host, and `bin/fm-office.sh` owns its attempt cadence and records.
The check only wakes the office; the sync itself is ordinary dispatched work.
`ratchet` is the daily clock of firstmate's lint ratchet: once per UTC day, while `bin/fm-lint-ratchet.exceptions` in the office's code root still lists a file, it wakes the office with the next file (`bin/fm-lint-ratchet.sh next`) and the count left, and it is silent when the list is empty; [Office provisioning](../office-provisioning.md) step 10 lists it on the Quartermaster's line.
While a ratchet PR for that file is still open the office skips the day; otherwise it dispatches one ordinary ship worker for that file, which fixes it until `bin/fm-lint-ratchet.sh check <file>` passes, retires it with `bin/fm-lint-ratchet.sh retire <file>`, and opens one pull request.
`idle-maintenance` is the opt-in enforcement of the standing rule that an idle office runs maintenance: listing it in `sources` turns it on, and an office that does not list it starts nothing.
When the PR drain of a project the office dispatches to (`bin/fm-pr-drain.py state`) reads `on`, forward work is parked, so the source enqueues one start request per missing kind of lane into the office's own inbox through `fm-inbox.sh note --request-id`; the office then dispatches each as ordinary routed work.
The kinds are `bosun` (clean-up under the standing approvals in `fleet-rules-cleanup.md` rules a to g only, run by the office until a Bosun home exists), `linear` (triage and validation) and `sdlc` (review and sharpening), recognised by the task-id prefixes `bosun-` or `maint-bosun`, `linear-triage-`, `linear-validate-` or `maint-linear`, and `sdlc-review-` or `maint-sdlc`.
A kind is skipped when a live task of the office has one of its prefixes, when its request is still unhandled in the inbox, when a lane of its prefixes was dispatched (its `data/<task-id>/brief.md` written) within one read interval before the episode opened, live or already finished (the kind is then recorded in `.sent`; a lane briefed after the episode opened holds off its kind only while it is live), or when it was already sent in this idle episode, which runs from the first `on` to the next `off`; a drain read of `unknown` or `none` changes nothing, and a project that reads `none` (no GitHub remote) does not hold an episode open.
The PR drain is the only trigger wired: a demo freeze, a line stop and a quota hold start nothing until something publishes a structured record of them.
The source prints nothing, because the inbox note wakes the office, and it appends one line per start to `data/office/idle-maintenance.log` (`<UTC time> started <kind> request idle-maint-<kind>-<hex> (PR drain on for <project>)`), the record that a first real start happened.
The optional local `config/idle-maintenance-evidence` holds lines `<kind> <command>`: before a request is sent, the command runs from the home under a 10-second timeout, and exit 1 skips that kind and logs `<UTC time> skipped <kind>: no new evidence (<command>)`.
Exit 0, no line for the kind or no file keeps the request; a command that errors or times out also sends and logs an `evidence <kind>: ...; sending` line.
The optional local `config/idle-maintenance-interval` holds lines `<kind> <hours>`: a kind sends at most one start request per that many hours, counted from its last start request across episodes (recorded per kind in `data/office/idle-maintenance.last`). The default is 12 hours for `bosun` and no minimum for `linear` and `sdlc`; `0` turns a kind's minimum off. A kind held back logs `<UTC time> skipped <kind>: last start <UTC time>, minimum interval <h> h` once per held span (recorded in `data/office/idle-maintenance.held`), is not recorded in `.sent`, and sends at the first read after its interval passes, within the same episode too; a missing or unreadable record holds nothing back.
To skip a kind when a pass would find nothing new, use `config/idle-maintenance-evidence` above rather than the interval.
A skipped kind is not recorded in `.sent`, so the command runs again at the next read and a later exit 0 still sends within the same episode.
A kind skipped for no new evidence, or for a lane dispatched before the episode opened, writes its own `skipped <kind>: ...` line, so a check of the log can tell "nothing new" from "the source stopped".
It reads the drain at most every `FM_OFFICE_IDLE_MAINT_SECS` seconds (default 900); its other records are `idle-maintenance.try`, `.episode`, `.sent`, `.last` and `.held` in the office's `data/office/`.
On the Quartermaster's line only, the `tick` check also runs `bin/fm-session-weight.sh`, which wakes the office at most once per UTC day with one line when a `claude` or `codex` process is older than 24 hours (home lock holders, recorded-task agents and "Lee steps"/"Terminal" panes are exempt from the age check) or on a retired model (default pattern `claude-opus-4`, overridable in the local `config/session-weight-retired`); it infers context from account-level request sizes, never per session, and never signals a process (its header owns the details).

`research` is the weekly tooling-research lane: once per complete run directory under `config/tooling-research-runs` (default the Slarti home's `data/tooling-research/runs`) it appends the run's "Lines for knowledge.md" to `config/tooling-research-knowledge` (default `data/tooling-research/knowledge.md`) and writes a digest of the run's proposals, with once a week the adopted-or-not follow-through of the `data/*/report.md` reports of the main and office homes.
It leaves out the run's bookmark copy, delivers none of the runs already present when it first runs, lists any line it could not place in the digest, and reports a helper failure once failures span an hour.
It starts and files nothing, and a malformed `suggestions.json` is reported rather than guessed; `bin/fm-office.sh` owns the wake line and `bin/fm-office-research.py` the mechanics and records; [Office provisioning](../office-provisioning.md) step 11 lists it on the Quartermaster's line.

A local office home also carries a `.fm-office` marker holding the office id and a `data/charter.md` with a `# Office authority` heading.
`bin/fm-brief.sh <id> --secondmate --office <id>` writes that role charter, a standing mandate that replaces the second mate's idle-by-default clauses, and `bin/fm-home-seed.sh ... --office <id>` seeds the home with the marker, the merge tokens and admission copies its line needs, and its source checks; each script's header owns its checks and refusals, and the `office-roles` skill owns each role's mandate.
[Office provisioning](../office-provisioning.md) gives the ordered steps that create the offices.
`bin/fm-office.sh list` prints each office and its gap count.
Session start runs `bin/fm-office.sh ensure`, which prints one `OFFICE:` line per gap and nothing when the registry and the homes agree.
It also prints one `OFFICE: pool:` line when clones of one project (same origin URL) under `~/fm-homes` differ on `max_trees` in their untracked `treehouse.toml`, because treehouse shares one pool directory per project but counts it against each clone's own cap.
When the seed (`bin/fm-home-seed.sh`, or `bin/fm-remote-home-provision.sh` on a remote host) clones a project and a peer clone on the host already has a `treehouse.toml`, it copies that file in, taking the largest `max_trees` and the other keys from the first peer found, and never overwrites an existing one; it also lists `/treehouse.toml` in the new clone's `.git/info/exclude` so the copy never makes the clone read as dirty to fleet sync (`bin/fm-treehouse-toml-lib.sh`; `FM_TREEHOUSE_PEER_ROOTS` overrides the default `~/fm-homes` search root).
An absent `data/offices.md` means no offices.
In a primary home (it keeps `data/offices.md` and has no `.fm-secondmate-home` or `.fm-office` marker), `ensure` also prints `OFFICE: approved office <role> not provisioned` for every role in `FM_OFFICE_ROLES` (`bin/fm-office-authority-lib.sh`) that has neither a `data/offices.md` line nor a valid deferral; the watcher repeats that as a `check: office-provisioning` wake at most once a day until it is gone.
`bin/fm-office.sh unprovisioned` runs that check alone against the home `FM_HOME` names, so pointing it at a scratch copy of a primary home shows the alarm for a role missing from that copy's `data/offices.md`.
`list` and `ensure` only read: they seed, publish, spawn and grant nothing.

### Office deferrals (data/office-deferrals.md)

A deferral records that the captain chose not to build an approved office yet.
It is one line per role in the registry line family:

```text
- <role> - "<the captain's quoted words>" (said: <where and when>; until: YYYY-MM-DD; added YYYY-MM-DD)
```

`<role>` must be a known office role, the words must be quoted, and `said` is required; `until` is optional and the deferral holds through that UTC date, after which the alarm returns.
The fields must not contain parentheses, because the line's last ` (` opens them; write a relay citation as `said: main chat, relayed by main, corr <id>`, and a line with parentheses inside its fields is reported with that cause.
A malformed or expired line is reported as `OFFICE: deferral <role> ... defers nothing` and never silences the alarm.

An office acts only inside the authority record the main home publishes into it as `config/office-authority`, proven by the receipt `config/.fm-inherit-office-authority.generation`; `bin/fm-office-authority-lib.sh`'s header owns the record grammar, the receipt rule, the admission digest, and which home receives which record.
The main home builds each destination's record from that destination's own line, so every other second mate receives an absence and a plain second mate gains no file; every inheritance push (a second-mate spawn, the bootstrap sweep, `bin/fm-config-push.sh`) publishes it, and `bin/fm-office.sh publish <id>` publishes one local office's record now.
The record pins each merge project's admission config from the main home's master copy in `config/admission/`, so republishing never blesses an edit made in the office home; each push first copies the master config and its `.rules` file into the office home, and a failed copy is an error; `bin/fm-office.sh`'s header owns that step.
In an office home, `bin/fm-spawn.sh` and `bin/fm-pr-merge.sh` refuse whatever that record does not cover, and refuse everything when the record is missing or unproven or the home's office signals disagree; their headers own each check.
For an office task without `yolo=on`, the merge wrapper also requires a recorded captain answer for that pull request at the head it verifies.
An office never lands locally: `bin/fm-merge-local.sh` refuses every local landing and every `--approve-revision` record in an office home, and the parent home lands local-only work.
An office on a remote host (`runs-on` names the second mate's remote `host:`) is seeded by `bin/fm-remote-home-seed.sh --office`, and `bin/fm-office.sh publish <id>` pushes its record and receipt through the remote inherit push.
It cannot read the parent's files, so the same push carries `config/office-feed`, a copy of its own `data/offices.md` line and of each lane officer's digest, `.json` and start requests addressed to it; every source check there reads that copy, and a missing, mismatched or over 36-hour-old copy leaves them silent.
`bin/fm-office-feed-lib.sh` owns the copy's format, and `bin/fm-office.sh`'s header owns when it is sent.
These checks only refuse, and a home that is not an office never runs them.

### Office status (data/office-status.json)

`bin/fm-office.sh status` runs inside an office home and projects that home's own work onto `data/office-status.json`, the file the fleet app's Status page pulls.
It reads only the home's `data/backlog.md`, `data/office-decisions.md` and `state/<task>.meta`, writes only `data/office-status.json` and `state/office-status.seen.json`, prints nothing on success, and does nothing in a home without a `.fm-office` marker.
`bin/fm-office-status.py` owns the mechanics.

```json
{
  "schema_version": 1,
  "office": "navigator",
  "title": "Navigator",
  "written_at": "2026-11-04T10:05:00Z",
  "cards": [
    { "id": "pc-4701-fix", "title": "...", "state": "working", "link": "https://github.com/...", "since": "2026-11-03T00:00:00Z" },
    { "id": "pc-4712", "title": "...", "state": "next", "link": "", "waiting": "Lee" },
    { "id": "pc-4690-fix", "title": "...", "state": "done", "link": "https://github.com/...", "done_at": "2026-11-04T09:40:00Z" }
  ],
  "queue": { "total": 12, "unheld": 11, "oldest_since": "2026-11-01" },
  "decisions": [
    { "date": "2026-11-05", "source": "10-article research, rank 8", "finding": "...", "call": "Needs Lee: ...", "action": "Asked Lee, key alert-wakes-agent" }
  ]
}
```

| Lane | Source in the office home | Rule |
| --- | --- | --- |
| `working` | Every `## In flight` item | `link` is the task's `pr=` from its meta record, else the first `https://` URL in the row; `since` is the row's `since` date at 00:00 UTC |
| `next` | The first 10 `## Queued` items, in backlog order | `link` is the first `https://` URL in the row, or empty; `waiting` is `"Lee"` when the row carries `hold-kind: captain`, else empty |
| `done` | `## Done` items first seen done within the last 24 hours | `link` is the first `https://` URL in the row, or empty; `done_at` is the time the status check first saw the item done, not its completion time |

`office` is the `.fm-office` marker and `title` is that id with its first letter capitalized.
`title` on a card is the row text without its trailing `(key: value)` groups and URL, cut to 200 characters.
Cards are ordered working, then next, then done (newest first).

`queue` covers the whole `## Queued` lane, past the 10 cards: `total` rows, `unheld` rows (no `(hold` marker), and `oldest_since`, the earliest `since` date among the unheld rows (`null` when none is dated).

`decisions` lists the findings the office judged important, projected from the home's `data/office-decisions.md`, so they show on the Status page and not only in notes.
That file holds a markdown table with the columns `Date | Source | Finding | Call | Action`; cells split on unescaped `|` only, and `\|` inside a cell reads as `|`; the header, separator and any line that is not a five-cell row with an ISO `YYYY-MM-DD` date and a non-empty finding and call are skipped, and an absent or unreadable file gives an empty list.
Each object carries its five cells as plain text (a link in a cell stays as written), ordered newest date first (rows of the same date newest line first) and capped at 20.
The key was added to schema version 1; readers that ignore unknown keys are unaffected.
Filing a decision stays with the office; this projection only reads the file.

The backlog records only a date (`merged` or `done`) for a finished item, so the check keeps the time it first saw each done item in `state/office-status.seen.json`, a JSON object of item id to UTC time, replaced atomically.
A done card shows while that first-seen time is at most 24 hours old, then leaves, which the page shows as a finished card leaving.
The stamp outlives the card, so a later run never brings an expired card back, even after `data/office-status.json` is deleted; stamps older than 7 days are pruned.
An item with no stamp is stamped and shown only when its recorded date is today or yesterday (UTC); an item dated before yesterday is treated as expired and never stamped, so a missing or corrupt seen file, which is read as empty, cannot bring old items back.

The projection is replaced atomically (temp file in `data/`, then rename).
A run whose cards match the existing file leaves it alone unless its `written_at` is older than `FM_OFFICE_STATUS_REFRESH_SECS` (default 900), so a quiet office still reports in well inside the reader's 30-minute staleness limit.
A failure prints one line to stderr, exits 1 and leaves the previous file in place.
`FM_OFFICE_NOW` pins the clock for tests.

`bin/fm-office.sh arm-status`, run once in the office home, makes `status` that home's silent watcher check.
It writes `state/office-status.check.sh` (mode 0700, a shim that exports the home's absolute path as `FM_HOME` and execs `fm-office.sh status`) and binds it with `bin/fm-check-register.sh office-status`, so every watcher sweep refreshes the file and prints nothing unless the projection fails.
Running it again rewrites the same bytes.
`bin/fm-office.sh disarm-status` retires the check through `bin/fm-check-unregister.sh office-status`.
Both refuse, with one stderr line and exit 1, in a home without a `.fm-office` marker.

### Fleet work feed (state/fleet-work.json)

`bin/fm-fleet-work.sh export` runs in every firstmate home, main, office or secondmate, and projects that home's own live work onto `state/fleet-work.json`, the file the fleet app's Fleet work page pulls.
It reads `state/*.meta`, each task's `state/<task>.status`, `data/backlog.md` and `bin/fm-crew-state.sh`, writes only `state/fleet-work.json`, and prints nothing on success.
`bin/fm-fleet-work.py` owns the mechanics.
The watcher runs it at most once every `FM_FLEET_WORK_INTERVAL_SECS` (default 60, `0` turns it off), detached and bounded at 120 seconds, and it never wakes anyone.
A home gets the feed when it fast-forwards to a firstmate that carries the script.

```json
{
  "schema": "fleet-work.v1",
  "home": "navigator",
  "host": "slartibartfast",
  "written_at": "2026-12-08T01:00:00Z",
  "workers": [
    {
      "task": "prog-pc-6124", "kind": "ship", "project": "PropertyCompass2",
      "title": "...", "linear": "PC-6124", "branch": "fm/prog-pc-6124", "head": "<sha>",
      "pr": "https://github.com/...", "started_at": "...Z", "last_progress_at": "...Z",
      "state": "working", "state_note": "...", "stalled": false
    }
  ],
  "parked_branches": [
    { "task": "...", "project": "...", "branch": "...", "head": "<sha>", "reason": "ci-slots", "since": "...Z" }
  ]
}
```

| Field | Rule |
| --- | --- |
| `home` | The `.fm-secondmate-home` id, or `main` for a primary home; an unusable marker fails the export |
| `host` | `hostname -s` |
| `kind` | The task record's `kind`: `ship`, `scout` or `secondmate`; any other value reads `office-task` |
| `project` | The backlog row's `(repo: ...)`, else the last path segment of the record's `project=`, else `null` |
| `title`, `linear` | The backlog row text without its trailing `(key: value)` groups and URL, cut to 200 characters (the task id when the row is absent); `linear` is the first `ABC-123` in it, else `null` |
| `branch`, `head` | The record's `branch=` (`null` when absent); `head` is `git rev-parse HEAD` in the recorded worktree, `null` when the branch, worktree or read is missing |
| `pr` | The record's `pr=`, else `null` |
| `started_at` | The epoch in the record's `spawn_gen=`, else the record file's modification time |
| `last_progress_at` | The newest stamped status line (`state [at=<epoch>]: ...`, or `state [at=<epoch>] text` with no colon after the tags) other than a `resolved` or `wake` line, else `null` |
| `state`, `state_note` | The state word and detail of `bin/fm-crew-state.sh <task>` (forge read off: `FM_CREW_STATE_NO_FORGE=1`); an unreadable or timed-out read is `unknown`. When that state is `unknown` and the latest status line other than `wake` declares `paused`, `blocked`, or `needs-decision`, that line supplies the state and note instead. When crew-state reads `source: status-log` and that latest line is a `state [tags] text` line with no `:` after its tags and the same state, the note is the whole text after the tags |
| `stalled` | `true` for a worker that should be moving and is not: the state is `unknown` and its detail says the endpoint is gone, dead or unreachable, or the state is `working` and there has been no progress (`last_progress_at`, else `started_at`) for more than 2 hours. A task in a declared wait (`paused`, `blocked`, `needs-decision`) is never stalled |
| `reason` | The newest `done` line of a parked task: `drain` for "drain", `ci-slots` for "CI slots", `branch-cap` for "branch cap", else `parked-review` |
| `since` | The record's `parked_at=` epoch, else the newest `done` line's time, else the record's start time |

`workers` lists each recorded task except a parked branch, and except a task whose `fm-crew-state.sh` state is `done` or `parked`, so it shows what is being worked on now.
`parked_branches` lists each task whose record has `ready_branch=` and no `pr=` (the list `bin/fm-ready-branch.sh list` prints); `head` is the record's `parked_head=`, else the worktree's head.
`state_note` and `title` are scrubbed: tokens and secret-shaped values read `<redacted>`, a path inside the home is shown relative to it, any other absolute path reads `<path>`, and `state_note` stops at 200 characters.
Each crew-state read is bounded at 25 seconds and the whole export at 80 seconds; a task not read in time is `unknown`.

The file is replaced atomically (temp file in `state/`, then rename).
A failure prints one line to stderr, exits 1, leaves the previous file in place and writes the same line to `state/.fleet-work.error`; the next success removes that file.
`FM_FLEET_WORK_HOST` and `FM_FLEET_WORK_NOW` pin the host and clock for tests; `FM_FLEET_WORK_SECS` (default 100) bounds `export`, and `FM_FLEET_WORK_CREW_STATE` names a replacement for `bin/fm-crew-state.sh`.
