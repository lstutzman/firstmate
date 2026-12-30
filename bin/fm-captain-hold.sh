#!/usr/bin/env bash
# fm-captain-hold.sh - deterministic mechanics for tasks held for the captain.
#
# The semantic policy is owned once by
# .agents/skills/captain-hold-lifecycle/SKILL.md. This script never reads
# report, visual-review, chat, or terminal prose to guess whether the captain
# owes an answer. The invoking agent decides what is genuinely waiting on the
# captain; this script supplies guarded creation, a durable record of what the
# captain actually said, the investigation completion gate, and the one
# keyed-answer intake every channel feeds.
#
# There is no separate decision type. A captain call is an ordinary backlog
# task held for the captain through this script's mandatory `hold` subcommand,
# and its identity is simply the task id. Older installs created derived
# `<origin>-decision-<key>` identities through bin/fm-decision-hold.sh; those
# rows are already plain task ids, so they keep working here unchanged, and
# the legacy inputs noted below resolve them without a migration.
# All backlog reads and mutations address the active home's configured data
# directory the way bin/fm-backlog-transition-lib.sh does, which keeps main-home
# and secondmate-home ownership aligned with the work that discovered the call.
#
# Usage:
#   fm-captain-hold.sh hold <task-id> --reason <reason> \
#     [--title <title>] [--repo <repo>] [--origin <origin-id>] [--origin-key <key>] [--until YYYY-MM-DD [--standing]] \
#     [--cause <policy|credential|sudo|tool|decision|physical|external>]   (why the ask exists; default decision)
#     [--probed <result> | --probe-unsafe <why> | --approval]   (a credential or policy reason that asks the captain to act
#       is refused without --probed or --probe-unsafe; --approval says the captain gives only a yes/no word; bin/fm-probe-lib.sh)
#     [--recommend <answer> --default-by <YYYY-MM-DDTHH:MM:SSZ> --class <class> [--touches <path>]...]
#     [--cutoff <YYYY-MM-DDTHH:MM[:SS]Z> [--release-blocking]]   (UTC decision cutoff; see DECISION CUTOFF)
#   fm-captain-hold.sh answer <task-id> --decision-file <path|-> [--release (--phases-filed <id>[,<id>...] | --no-phases)]   (- reads stdin)
#   fm-captain-hold.sh answer <task-id> --deadline-default
#   fm-captain-hold.sh defaults-due
#   fm-captain-hold.sh cutoffs-due   (open calls past or near their decision cutoff)
#   fm-captain-hold.sh page <task-id>   (page the captain again for an open call with a cutoff)
#   fm-captain-hold.sh relay-pages   (push each captain page a secondmate forwarded to this home through its command: channel, once)
#   fm-captain-hold.sh pr-policy <task-id> <PR-url> <merged|closed|terminal> (close | release (--phases-filed <id>[,<id>...] | --no-phases))
#   fm-captain-hold.sh settle-pr <task-id> <PR-url>
#   fm-captain-hold.sh phases-open <task-id>   (exit 0 nothing outstanding; 1 lists a recorded phase missing from the backlog; 2 a row could not be read)
#   fm-captain-hold.sh answers [<legacy-origin> | --any-origin] --source <provenance>   (keyed answers on stdin)
#   fm-captain-hold.sh reconcile-requests --source-id <source-id> --source <provenance>   (task ids on stdin)
#   fm-captain-hold.sh bind <source-id> [<legacy-origin> | --any-origin]
#   fm-captain-hold.sh unbind <source-id>
#   fm-captain-hold.sh binding <source-id>
#   fm-captain-hold.sh complete <origin-id> (--none | <task-id>...)
#   fm-captain-hold.sh verify <origin-id>
#   fm-captain-hold.sh open <task-id> [--identity] [--distinguish-absent]
#   fm-captain-hold.sh open-prefix <id-prefix>
#   fm-captain-hold.sh answered <task-id> [--title <title>]
#   fm-captain-hold.sh tracking <task-id> <key>
#   fm-captain-hold.sh diverged
#   fm-captain-hold.sh reconcile list
#   fm-captain-hold.sh reconcile close <task-id> --evidence-file <path>
#   fm-captain-hold.sh reconcile note <task-id> --note-file <path>
#   fm-captain-hold.sh handed-back <secondmate-id> <key> --reason <reason>
#
# `hold` places an existing task under an active captain hold, or creates the
# task first when no work item exists to hold (--title required to create; the
# optional --origin records provenance in the new task's body and supplies the
# default repo from that origin's metadata). Prefer holding the work item the
# question gates over minting a new row. Creating a missing row uses
# `tasks-axi add --kind captain`: that kind is backlog metadata, and the Beads
# adapter maps it to native issue type `task`. Captain holds have no due
# semantics (`--until` is the optional hold deferral), so the create waives
# Beads `due.required` through `BD_DUE_REQUIRED` rather than inventing a due
# date or registering a `types.custom` captain issue type. The command records
# a UTC `Captain hold set:` timestamp in the task body: repeating an active
# hold preserves the existing timestamp, while re-holding released work starts
# a new lifecycle. A task already closed is refused rather than reopened.
# `--origin` also records the origin on a `Captain hold origin:` body line, which
# `complete` and `verify` check. The reason may hold parentheses and line breaks:
# tasks-axi refuses them, so `hold` escapes them where it writes the reason and
# readers decode them (bin/fm-hold-reason-lib.sh owns the encoding).
# `--until` records the captain's own deferral date through `tasks-axi hold
# --until`, so a "revisit later" answer is stored as a date instead of a live
# card.
#
# `hold` refuses a choice (--cause decision or policy) whose reason names no
# options or no recommendation, with one error naming what is missing: list the
# choices ("1) A, 2) B", an "options" word, or yes or no) and say "Recommend ...",
# or pass --recommend. A wait that is not a choice (--cause external or tool), a
# step the captain runs (credential, sudo, physical) and a deferral re-hold
# (--until) are exempt.
#
# `answer` records the captain's exact words and resolves the call in the same
# act. It requires a non-empty captain decision file of at most 8192 bytes.
# With config/hold-answer-words present, it also refuses a file holding only
# an option selection (one letter or digit, bare, in parentheses, or followed
# by `.` or `)`, with any surrounding blanks), because the displayed option
# words must be recorded with it. It writes a resolution block while
# preserving the leading hold-set stamp until the close succeeds (the previous
# body is preserved and archived through tasks-axi --archive-body). It closes
# a question with `tasks-axi done` - or, with `--release`, lifts the hold with
# `tasks-axi unhold` so a captain-gated WORK item resumes without closing - and
# restores resolution-first body ordering. `--release` also requires exactly one of `--phases-filed
# <id>[,<id>...]` or `--no-phases`: an approval whose plan has phases is released
# only when every remaining phase, the go-live step included, is a filed open
# backlog item in this home, so no approved phase lives only in prose. Each id
# must exist and not be Done, and the resolution record carries a `Phases:` line
# naming the ids or `none`. A step the captain names to run after the merge is a
# phase: file it as its own open backlog item and release with `--phases-filed
# <id>`; `--no-phases` attests that the answer names no step after the merge.
# The recorder also writes one `Post-merge step: <what runs after the merge>` line
# (any case) into the decision file for each such step, and a decision file with
# that line refuses `--no-phases`.
# `phases-open` reads only the newest record's `Phases: filed` ids; fm-teardown.sh
# asks it before closing a ship row, and a recorded phase absent from the backlog
# keeps the row open (retained) instead of archiving it as done. `--release` is attended-only: while the away-posture record exists
# (state/.afk-contract, or the daemon flag state/.afk, read as away; a quiet
# record is a present captain) it is refused before anything is written, so an
# unattended supervisor cannot free held work with its own words and then steer
# it; the captain releases the hold in an attended session. A closing answer
# without `--release` is not gated by posture. An exact retry also completes
# unfinished ordering normalization and
# is idempotent only when its requested close mode
# matches the newest record; a changed decision or a mode mismatch is rejected.
# A re-held task may record a new answer on top. On a task already closed outside this script,
# `answer` records the missing resolution block (the old `repair` path) only
# when the task still carries the captain-hold provenance tasks-axi preserves
# through a close, so an ordinary finished task cannot be dressed up as an
# answered captain call. A hold that expired by date (`--until` in the past) is
# still answerable: the surviving hold annotations, not tasks-axi's live
# `held:` bit, prove the captain owned it.
#
# DEADLINE DEFAULT (ported from doitdigital0495/firstmate@78c946be9, MIT).
# A hold may carry a recommended answer and a UTC deadline: `hold --recommend
# <answer> --default-by <stamp> --class <class>`. The three come together and
# are stored in a private record under `state/captain-hold-default/`, tied to
# the hold-set stamp of the lifecycle that made them, so a re-held call never
# inherits a stale default. It never touches the task body.
# Only a non-reserved call may carry one. `hold` refuses (before writing
# anything) a class in any reserved class (payments, billing, legal, product,
# member copy, credentials, production, data-rewriting, security, outward-facing,
# money, destructive, irreversible), a class this script does not recognise as
# safe (the allowed classes are fleet, tooling, docs and process, so an unknown
# class cannot be determined and refuses), a `--cause` of policy or credential,
# and any `--touches <path>` that bin/fm-reserved-classify.sh flags under the
# home's config/admission/captain-hold-defaults.rules (a missing rules file with
# --touches refuses). The deadline must be later than the hold-set time and,
# with --until, later than the start of that date. An active call re-held with
# a different default refuses unless the re-hold is a deferral. A deferral (the
# captain's "later", `hold --until <date>` on an active call) is a real answer:
# it removes the call's default record, logs "default cleared: captain deferred
# to <date>" with the task and hold stamp, and says so on the parent channel,
# unless it carries a fresh --default-by, which replaces the old default.
# `defaults-due` lists calls whose deadline passed, still open, not deferred to
# a later `--until`, as `<task-id>\t<deadline>\t<recommendation>\t<class>\t<mode>\t<logged>\t<title>`,
# and changes nothing. `answer --deadline-default` is the only way to act on one,
# and what it does depends on config/captain-hold-defaults, one word: `dry-run`
# (the default when the file is absent or says anything else) or `live`.
# Dry-run only appends what it would have answered, when and for which task to
# state/captain-hold-default.log, and answers nothing. Live rechecks the call is
# due and its class is still allowed, generates the words itself, and records
# them through the same guarded answer path with `Resolution mode:
# deadline-default` and the label "Deadline default (not the captain's words):".
# `answered` never treats that mode as the captain's answer, and every
# parent-channel line it publishes says it was a deadline default, not the
# captain. A captain answer that arrives first closes the call, so the default
# is refused; one that arrives after a default is recorded on top as a
# `repaired` record that names the default it supersedes.
#
# DECISION CUTOFF (deadline-aware captain calls, FLEET-815).
# A call the captain must answer by a fixed time (the dependent's latest safe
# start, minus the time the answer needs to be acted on) carries `--cutoff
# <UTC>`. The caller computes it; this script only validates, records and
# watches it. `--release-blocking` is an explicit flag the caller passes, never
# inferred from prose: a release-blocking `--cause policy` call with no
# `--cutoff` is refused before anything is written. A cutoff is refused with
# `--cause external`, `--default-by` (the call keeps no default answer) and
# `--until`. A call with no `--cutoff` behaves exactly as before.
# The cutoff is stored as `(decision cutoff UTC: <stamp>)` in the hold reason
# (so on the task and on the needs-decision line the parent sees) and in a
# private record under `state/captain-hold-cutoff/`, tied to the hold-set stamp
# of its lifecycle so a re-held call never inherits it; a re-hold without
# `--cutoff` (a deferral with --until, or --cause external) clears the record.
# Filing pages the captain's phone through the `command:` directives in
# config/wedge-alarm (bin/fm-wedge-alarm-lib.sh); a desktop banner or herdr
# message never counts. Delivery is the channel's own exit status: a failed or
# absent phone channel is published at once as a keyed
# `blocked [cause=tool]` line on the parent channel, and a later successful
# `page` resolves it. A second mate or office home with no `command:` channel
# forwards the page on that line as a CAPTAIN PAGE and prints `forwarded:`;
# a forward is not confirmed, so it resolves nothing. A home that has a `command:`
# channel (main) relays each page a registered secondmate forwarded to it
# through that same channel (`relay-pages`, run by the watcher): once per
# forwarding home and key, recorded `relayed` in `captain-hold-page.log` and
# `state/captain-page-relay.ledger`, a failed push reported and never counted
# as delivered. `cutoffs-due` lists open calls within the lead window
# (FM_CAPTAIN_CUTOFF_LEAD_SECS, default 7200) of, or past, their cutoff as
# `<task-id>\t<cutoff>\t<near|past>\t<release-blocking yes|no>\t<seconds-left>\t<title>`;
# the wake drain prints them and the supervise daemon's housekeeping wakes the
# home once per call and band. Nothing answers the call at the cutoff.
#
# ONE KEYED-ANSWER INTAKE, FED BY EVERY CHANNEL.
# "A keyed answer resolves its matching captain-held task" is a single
# capability, owned here and nowhere else. `answers` reads
# `<task-id>\t<answer>\t<label>[\t<mode>]` lines on stdin and resolves each named
# task through the very same `answer` path above, so every guard applies
# identically no matter which channel the answer arrived on. The key IS the
# task id - no identity arithmetic. With config/hold-answer-words present, an
# answer that is only an option selection (surrounding blanks ignored) needs
# the label carrying the option words as the captain saw them; a missing or
# blank label reports the row `skipped:` and
# feeds nothing, because missing words are never inferred. With that same flag,
# blank labels are omitted and a resolution record that is neither a
# reconcile nor a deadline-default close ends with one
# `Selected answer:` line only when it holds a single-line selection: the
# displayed label when present, else the answer, else a decision that is one
# line long. A multi-line decision with no `Answer:` or `Answer as shown to
# the captain:` line has no `Selected answer:` line.
# The optional fourth field selects the close:
# empty or `done` completes the task, `release` lifts the hold so held work
# resumes (written `release:<id>[,<id>...]` or `release:none`, the same two phase
# answers as `answer --release`; a bare `release` is refused); anything else is skipped. A `release` line while the away-posture
# record exists is reported as `refused:` under the same attended-only rule as
# `answer --release` and feeds nothing. A key that names no task, a task that is
# not held for the captain, or a task already closed is reported as `skipped:`
# and feeds nothing. A replayed delivery whose answer digest and requested
# close mode both match the newest record is reported `closed:` and is a no-op;
# a mode mismatch is skipped. The command exits nonzero when any key was
# skipped. `--source` is provenance text recorded in the
# durable decision, never a behavior switch: this command has no per-channel
# branch and no knowledge of chat, review decks, or any transport.
# Legacy input: an optional positional origin (or a stored concrete-origin
# binding) makes a key that names no task fall back to the old
# `<origin>-decision-<key>` identity, so an in-flight pre-collapse channel
# keeps closing its rows; `--any-origin` and the stored `(any)` marker mean
# what an absent origin means and are accepted for the same reason.
#
# RECONCILE IS RESERVED AT THIS INTAKE, NOT FILTERED IN A CHANNEL.
# The exact answer value `reconcile` means "go re-check reality", never "the
# captain answered". `answers` matches it before it reads the close mode,
# visibly refuses it, and never passes it to `answer`, so no channel and no
# card-declared mode can turn it into a close, release, or request. A separate
# `reconcile-requests` intake verifies a captured source's binding before it
# records a durable request under `state/reconcile-requests/`.
#
# `reconcile` is the verify-then-decide half. Both outcomes require the pending
# request created by the captain's board selection. `close` is the moot outcome:
# it requires the evidence that made the call moot, writes a `reconciled` resolution record
# under a `Reconciliation evidence:` label so it can never read as the
# captain's words, and closes the task. `note` is the still-active outcome: it
# appends one dated `Captain hold reconciled:` note and leaves the hold in
# place. A normal answer also retires the request because the call is settled.
# `list` is the read-only enumeration.
# docs/captain-hold-lifecycle.md owns the semantics.
#
# A channel's ONLY job is to turn whatever it received into those keyed lines
# and pipe them here. It must never map keys to tasks, build decision records,
# choose a close mode beyond what its card declared, or close anything itself.
#
# `bind`, `unbind`, and `binding` record that a captured-answer SOURCE feeds
# this intake, for any channel whose answers arrive detached from their origin
# (a process-event source id, for example). The binding is a private record
# under `state/decision-bindings/`; a source with no binding feeds nothing, so
# this whole path is opt-in per source and an unbound source behaves as if it
# did not exist. `bind` deliberately does not require the source to exist yet,
# so a channel can be bound BEFORE it is armed. The optional second argument
# exists only for legacy pre-collapse records and callers: a concrete origin is
# stored verbatim and used as the composition fallback above, and
# `--any-origin` stores the same `(any)` marker a plain `bind <source-id>`
# stores. `binding` prints the stored value verbatim and `answers` accepts it,
# so the process-event runner's feed seam is unchanged.
#
# `complete` is the shared investigation and visual-review completion gate.
# It attests, in the origin task's metadata, the reviewed inventory of
# captain-held tasks that carry the origin's unresolved captain calls.
# `--none` is an explicit semantic attestation that the just-reviewed surface
# has no unresolved captain call, and is refused while the origin still has an
# open keyed status decision. With a non-empty inventory, every listed task is
# verified durable (docs/captain-hold-lifecycle.md owns the inventory checks),
# is never the origin itself, and, when `hold --origin` recorded another origin,
# counts as carried there (named `carried by <origin>` in the output, never
# held a second time, and never given this origin's keyed status decisions); a
# hold with no recorded origin is accepted on durability alone and named in
# the output,
# the inventory is unioned idempotently into the metadata, and every still-open
# keyed status decision is transferred to its durable owner with a
# `captain-held [key=...]` status close naming the inventory. Later review
# passes may add ids. A post-teardown visual review can complete against the
# surviving report and tasks without recreating task state.
# `verify` is read-only and is called by scout teardown, so teardown cannot
# erase a source before this gate has succeeded: every recorded inventory
# entry must still satisfy the same durability check as `complete`,
# and no keyed status decision may be open.
# `complete` and `verify` also read an entry that markdown Done retention moved
# into the configured Done archive, where it counts only through a recorded
# resolution; no other subcommand reads the archive.
# Metadata compatibility: the attestation keeps the historical
# `decisions_reviewed=1` and `decision_keys=` keys, and an inventory entry that
# names no existing task resolves through the legacy `<origin>-decision-<entry>`
# identity, so pre-collapse metadata written by fm-decision-hold.sh verifies
# unchanged. An entry that exists as a task id is always that task. On the
# Beads backend an attested legacy markdown id that resolves to no task is
# accepted through the migrated row fm-hold-migration produced, found by the
# authoritative evidence first: a row whose notes carry the marker line
# "migrated from data/backlog.md id <legacy id>", alone or followed by
# " on <date>". Only when no row carries that line is the legacy id tried under
# the configured beads prefix, and that name-only guess is accepted solely for
# a single row still held for the captain; two such rows refuse rather than
# attest, and `complete` names each prefix-resolved row beside its attested
# legacy id so the guess stays auditable.
#
# `open` is the read-only predicate a mechanical closer asks before it may
# retire a task's row: is this task still an open captain call? Exit 0 means it
# is (not Done, hold kind captain), 1 means it is not, and 2 means the answer
# could not be established, so a caller that must never close a live call can
# treat "cannot tell" as its own case instead of as a no. With
# `--distinguish-absent`, an absent local task returns 3 instead of 1; a home
# with no backlog file counts as absent, because it records no captain calls.
# It prints nothing on these predicate results and mutates nothing, unless
# `--identity` asks it to print this call's
# LIFECYCLE identity, which it does on an exit 0 only. That identity - the
# hold-set stamp and the count of recorded answers - is what distinguishes two
# successive calls on one task id: re-holding released work starts a new
# lifecycle without necessarily touching the task's status log, so a consumer
# that bounds repeated work per call cannot use the task id alone.
# bin/fm-teardown.sh asks it before its automatic
# backlog close and, on 0, returns the row to Queued with its deliverable
# recorded instead (bin/fm-backlog-transition-lib.sh owns that transition), so
# holding the very work item a question gates is safe; only `answer` with the
# captain's words, evidence-backed `reconcile close`, or the opt-in PR policy
# below settles the call.
#
# `open-prefix` is the same read-only predicate over a family of calls: exit 0
# when any still-open captain call has an id that starts with <id-prefix>, 1
# when none does, and 2 when the data directory cannot be resolved. It prints nothing
# and mutates nothing. bin/fm-watch.sh asks it for `<task>-admit-<pr>-` to
# recognise a finished PR that waits on the captain's word (wedge_skip_landing).
# bin/fm-watch.sh asks it when an ordinary
# crew task reaches a due stale alarm - its open backlog hold need not appear in
# the task's last status line - and on a 0 bounds repeated alarms from new pane
# hashes for the decision.
#
# `answered` is the read-only predicate bin/fm-pr-merge.sh's admission gate
# asks: does this task carry the captain's own recorded answer for its latest
# call? Exit 0 means the task is not an open captain call and its newest
# resolution record carries the captain's words (mode answered, released, or
# repaired); 1 means it does not (absent, still held, never answered, or
# closed on reconciliation evidence, or its title is not the --title given);
# 2 or any other status means it could not be established. --title binds the
# answer to what the call was about: the title is fixed when the task is held
# and `hold` refuses a different one. It prints nothing and mutates nothing.
#
# `tracking` is the read-only lookup bin/fm-send.sh asks: which open captain-held
# task tracks decision key <key> of task <task-id>? It tries the key as a task id,
# then the legacy `<task-id>-decision-<key>` id, then every hold whose current
# occurrence recorded the key through `hold --origin-key` and whose recorded
# origin, compared by backend identity, is this task (or none). A hold set with
# `--cause external` is a wait, not a question for the captain, so it is skipped;
# `hold` marks one under state/captain-hold-external, and a hold with no marker
# counts as the captain's. Exit 0 prints the held task's id; 1 means no hold
# tracks the key; 3 means no captain's question does, but an external wait holds
# the key's own id, which it prints; 2 or any other status means a read failed,
# named on stderr. Only a definite "not found" counts as not held.
#
# `diverged` is the read-only guard over the seam between the two records of
# one captain call. See "record divergence" beside command_diverged below.
#
# `handed-back` is the parent home's close for a decision a second mate relayed
# into this home's state/<secondmate-id>.status and later closed in its own home
# by handing it to another owner, so no resolution ever reached this log. It is
# never the captain's answer: it touches no backlog row and records no decision.
# It appends one line, stamped and self-announced the way
# bin/fm-decision-sweep.sh appends, then recorded in the fleet ledger when
# config/fleet-ledger exists:
#   resolved [key=<key>] [at=<epoch>]: handed-back: <secondmate-id> closed this relayed decision in its own home: <reason>
# The `resolved` verb is what folds the key shut; the `handed-back:` note keeps
# the wording free of the captain, so nothing reads the close as his word.
# It refuses, writing nothing, unless state/<secondmate-id>.meta records
# kind=secondmate, the key is open as needs-decision in the whole-file fold, the
# key is outside a reserved namespace (a `pending-reply-` key closes only through
# bin/fm-pending-reply-sweep.sh), and this home holds no open captain call named
# by the key or by its legacy `<secondmate-id>-decision-<key>` identity, because
# that call is settled through `answer` or `reconcile`, and closing its status
# twin would raise a record divergence. --reason is required and must not name
# Lee or the captain, because bin/fm-officer-friction.py counts a resolution
# that does as his answer. A rerun on a key
# whose latest line is already a hand-back close prints `already handed back`
# and appends nothing; a key closed any other way refuses. After the append the
# fold is read again, and a key still open fails. Exit 0 closed or already
# handed back, 1 refused or failed, 2 usage.
#
# With config/hold-pr-settle present, pr-policy declares which forge events
# answer this particular hold. It adds the structured PR link and atomically
# records data/<task>/hold-pr-policy.json: schema fm-hold-pr.v1, task, url, on,
# action, phases, fingerprint (SHA-256 of the shown reason, title without its
# structured links, hold-set timestamp and resolution count), occurrence.
# `close` asserts the task contains only the decision; `release` preserves
# unfinished work and, like `answer --release`, takes exactly one of
# `--phases-filed <id>[,<id>...]` or `--no-phases` (phases is the id list,
# "none", or null for `close`). settle-pr checks every named phase is still an
# open backlog item and writes the same `Phases:` line before releasing. `terminal` accepts either merge or unmerged closure.
# No policy is inferred from links or prose. Re-holding invalidates the policy,
# and editing the reason or title makes it stale; linking another PR does not.
# A policy that can no longer settle is removed: silently once the task is done
# or no longer a captain hold, and with a non-zero exit naming the cause when
# the question changed or the PR ended in the other terminal state.
# A `release` policy waits while the home is away, like `answer --release`, and
# a later settle-pr applies it. Only github.com PRs supported
# by the contribution observer qualify. settle-pr reads that observer's durable,
# validated terminal evidence, never caller-supplied state or a captain answer.
# It records forge-closed/forge-released reconciliation evidence before changing
# the task, and retries interrupted settlement without duplicating the record.
# Successful settlement removes the policy after parent-channel publication.
# Removing the presence flag disables policy registration and settlement.
#
# Resolution records: the block written into the body names this script, the
# decision digest, and a `Resolution mode:` of answered, released, repaired,
# reconciled, deadline-default, forge-closed, or forge-released.
# Records written by the retired fm-decision-hold.sh (routed,
# declined, answered, repaired) are recognized everywhere a record is read, so
# nothing already closed needs rewriting.
#
# Parent channel: inside a secondmate home a task held for the captain, and its
# answer, are captain-facing facts the moment they are recorded, so `hold`
# publishes `needs-decision [key=captain-hold-<task>-<n>]` (a hold with
# `--cause external` waits on another home, not the captain, so it publishes
# `paused [cause=external] [key=captain-hold-<task>-<n>]` instead, a declared
# wait that opens no decision) and `answer` (and
# `answers`) the matching `resolved` line on the parent channel through
# bin/fm-parent-channel-lib.sh, whether or not the mate model appends anything.
# <n> is the count of resolution records the body already carries plus one, so
# a released and re-held task opens and closes a distinct parent decision with
# no new persisted state, and an exact retry republishes the same line, which
# the channel deduplicates against that key's latest line, so a hold re-dated
# back to an earlier `--until` is still delivered. A `hold --origin-key <key>` adds
# the structured `[origin-key=<key>]` field to that line (a re-hold of the same occurrence
# keeps the recorded key; a hold with none recorded adds nothing),
# so a consumer can tell which plain needs-decision key the open hold already
# covers and card only the hold; the key fold ignores the field. A hold with both
# --origin and --origin-key, and a cause other than external, also closes that key
# on the origin's own stream with `captain-held [key=<k>]: tracked by <task>` when it
# is still open there, so the origin's lane no longer reads as waiting on it.
# A `hold --until` adds the
# structured `[until=YYYY-MM-DD]` field to that line, which the parent watcher's
# open-decision reminders read to keep the relayed key quiet until that date
# (bin/fm-watch.sh open_decision_reminder_tick). A `hold --until <date> --standing`
# (a recurring dated check, not a captain call) records a marker for that occurrence
# under state/captain-hold-standing and publishes nothing for it, hold or answer, so
# no needs-decision key exists for the reminder to re-arm; the date gate stays in
# the backlog. --standing needs --until, and is refused over an active hold that
# already published its decision. A hold without it behaves as before. A main home
# has no channel and publishes nothing.
# The hold or answer is already durable in the backlog, so a channel that
# cannot be written is reported as `actionable:` on stderr rather than undoing
# the record; bin/fm-inactive-reconcile.sh's diagnostics name a broken binding.
# Answering or releasing a hold also closes the `needs-decision` key it was raised
# from (`hold --origin-key <key>`, else the task id) when that exact key is still
# open on the channel, so the call is not asked again; reconcile does not.
set -eu

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"

# shellcheck source=bin/fm-classify-lib.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/fm-classify-lib.sh"
# shellcheck source=bin/fm-tasks-axi-lib.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/fm-tasks-axi-lib.sh"
# shellcheck source=bin/fm-backlog-transition-lib.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/fm-backlog-transition-lib.sh"
# shellcheck source=bin/fm-wake-lib.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/fm-wake-lib.sh"
# shellcheck source=bin/fm-hold-reason-lib.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/fm-hold-reason-lib.sh"
# shellcheck source=bin/fm-probe-lib.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/fm-probe-lib.sh"
# shellcheck source=bin/fm-parent-channel-lib.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/fm-parent-channel-lib.sh"
# shellcheck source=bin/fm-secondmate-registry-lib.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/fm-secondmate-registry-lib.sh"
# shellcheck source=bin/fm-afk-contract.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/fm-afk-contract.sh"
# shellcheck source=bin/fm-line-cap-lib.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/fm-line-cap-lib.sh"

# `hold --standing` records this marker for the hold occurrence; the occurrence
# then publishes nothing to the parent channel, hold or resolution.
standing_path() { printf '%s/captain-hold-standing/%s-%s\n' "$STATE" "$1" "$2"; }

# `hold --cause external` records this marker for the hold occurrence, named by
# the backend's own task id. No marker means the hold is the captain's.
external_path() { printf '%s/captain-hold-external/%s-%s\n' "$STATE" "$1" "$2"; }

PARENT_HOLD_PUBLISHED=0
publish_parent_hold() {  # <task-id> <occurrence> <verb> <note> [<cause>] [until-date] [origin-key]
  local id=$1 occurrence=$2 verb=$3 note=$4 cause=${5:-} until=${6:-} origin_key=${7:-} rc=0 tag='' head body destination line rest latest='' key
  PARENT_HOLD_PUBLISHED=0
  # Nothing was published for a standing occurrence, so there is nothing to close.
  if [ -e "$(standing_path "$id" "$occurrence")" ]; then
    PARENT_HOLD_PUBLISHED=1
    return 0
  fi
  key="captain-hold-$id-$occurrence"
  [ -z "$cause" ] || tag=" [cause=$cause]"
  head="$verb [key=$key]"
  [ -z "$until" ] || head="$head [until=$until]"
  [ -z "$origin_key" ] || head="$head [origin-key=$origin_key]"
  body=": captain hold $id: $(fm_parent_channel_clean_note "$note")"
  # Only the key's latest line decides a repeat, so a hold re-dated back to an
  # earlier --until is still delivered; the cause tag is ignored in the match.
  if destination=$(fm_parent_channel_destination "$FM_HOME" "$STATE") && [ -f "$destination" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      [ "$(_fm_decision_key "$line" '')" = "$key" ] || continue
      _fm_status_untimed "$line" latest
    done < <(grep -F "[key=$key]" "$destination" || true)
    rest=${latest#"$head"}
    if [ "$rest" != "$latest" ]; then
      case "$rest" in " [cause="*) rest=${rest#*\]} ;; esac
      if [ "$rest" = "$body" ]; then
        PARENT_HOLD_PUBLISHED=1
        return 0
      fi
    fi
  fi
  fm_parent_channel_report "$FM_HOME" "$STATE" "$head$tag$body" "$key" || rc=$?
  case "$rc" in
    0|1) PARENT_HOLD_PUBLISHED=1 ;;
    *) printf 'actionable: task %s is held for the captain in this home but that did not reach the parent channel (rc=%s)\n' "$id" "$rc" >&2 ;;
  esac
}

# A decision hold moved to an external wait keeps its key, and the paused line
# does not close an open needs-decision, so the captain's card would stay. Close
# it first; a key with no open needs-decision is left alone.
close_open_hold_decision() {  # <task-id> <occurrence>
  local id=$1 key="captain-hold-$1-$2" channel rc=0
  channel=$(fm_parent_channel_destination "$FM_HOME" "$STATE") && [ -f "$channel" ] || return 0
  [ "$(_fm_open_set_verb "$(status_open_decisions "$channel")" "$key")" = needs-decision ] || return 0
  fm_parent_channel_report "$FM_HOME" "$STATE" \
    "resolved [key=$key]: hold $id moved to a wait on another home" "$key" || rc=$?
  case "$rc" in
    0|1) : ;;
    *) printf 'actionable: task %s moved to an external wait but its needs-decision %s did not close on the parent channel (rc=%s)\n' "$id" "$key" "$rc" >&2 ;;
  esac
}

# The needs-decision key a hold was raised from lives in a small state file named
# for the held task and its hold occurrence, written by `hold --origin-key`.
# Absent that, a call raised as `needs-decision [key=<task-id>]` and held under
# the same task id is its own key.
# Answering or releasing the hold closes that key too, or the parent's fold keeps
# re-asking it. Exact key only, and only while it is still open as a
# needs-decision, so an unrelated, blocked, or already-resolved key is untouched.
origin_key_path() { printf '%s/captain-hold-origin-key/%s-%s\n' "$STATE" "$1" "$2"; }

resolve_parent_origin_key() {  # <task-id> <occurrence> <note>
  local id=$1 occurrence=$2 note=$3 key channel open rc=0
  key=$(cat "$(origin_key_path "$id" "$occurrence")" 2>/dev/null) || key=$id
  channel=$(fm_parent_channel_destination "$FM_HOME" "$STATE") || return 0
  open=$(status_open_decisions "$channel")
  [ "$(_fm_open_set_verb "$open" "$key")" = needs-decision ] || return 0
  fm_parent_channel_report "$FM_HOME" "$STATE" \
    "resolved [key=$key]: captain hold $id: $(fm_parent_channel_clean_note "$note")" || rc=$?
  case "$rc" in
    0|1) : ;;
    *) printf 'actionable: task %s was answered but its originating key %s did not close on the parent channel (rc=%s); rerun the answer\n' "$id" "$key" "$rc" >&2 ;;
  esac
}

CAPTAIN_META_LOCK=
CAPTAIN_META_LOCK_HELD=0
CAPTAIN_CONTROL_LOCK=
CAPTAIN_CONTROL_LOCK_HELD=0
captain_hold_cleanup() {
  if [ "$CAPTAIN_META_LOCK_HELD" = 1 ]; then
    fm_lock_release "$CAPTAIN_META_LOCK" || true
    CAPTAIN_META_LOCK_HELD=0
  fi
  if [ "$CAPTAIN_CONTROL_LOCK_HELD" = 1 ]; then
    fm_lock_release "$CAPTAIN_CONTROL_LOCK" || true
    CAPTAIN_CONTROL_LOCK_HELD=0
  fi
  fm_afk_contract_lock_release || true
}
trap captain_hold_cleanup EXIT

usage() {
  awk '
    NR == 1 { next }
    /^#/ { sub(/^# ?/, ""); print; next }
    { exit }
  ' "$0"
}

fail() {
  printf 'fm-captain-hold: %s\n' "$*" >&2
  exit 1
}

validate_slug() {  # <label> <value>
  local label=$1 value=$2
  case "$value" in
    ''|*[!A-Za-z0-9._-]*) fail "$label must be a non-empty privacy-safe slug: $value" ;;
  esac
}

validate_one_line() {  # <label> <value>
  local label=$1 value=$2
  [ -n "$value" ] || fail "$label must not be empty"
  case "$value" in
    *$'\n'*|*$'\r'*) fail "$label must be one line" ;;
  esac
}

acquire_task_control_lock() {  # <task-id>
  CAPTAIN_CONTROL_LOCK="$STATE/.control-$1.lock"
  fm_lock_acquire_wait "$CAPTAIN_CONTROL_LOCK"
  CAPTAIN_CONTROL_LOCK_HELD=1
}

release_task_control_lock() {
  [ "$CAPTAIN_CONTROL_LOCK_HELD" = 1 ] || return 0
  fm_lock_release "$CAPTAIN_CONTROL_LOCK"
  CAPTAIN_CONTROL_LOCK_HELD=0
  CAPTAIN_CONTROL_LOCK=
}

sha256_text() {  # <text>
  if command -v shasum >/dev/null 2>&1; then
    printf '%s' "$1" | shasum -a 256 | awk '{print $1}'
  elif command -v sha256sum >/dev/null 2>&1; then
    printf '%s' "$1" | sha256sum | awk '{print $1}'
  else
    fail "shasum or sha256sum is required"
  fi
}

# The legacy derived identity older installs minted for a captain call.
# Kept only to resolve pre-collapse rows, metadata entries, and channel keys.
legacy_hold_id() {  # <origin-id> <key>
  printf '%s-decision-%s' "$1" "$2"
}

# The legacy any-origin binding marker. Slug validation rejects parentheses, so
# no real origin id or task id can collide with it.
BINDING_ANY='(any)'

DECISION_TEXT=''
DECISION_DIGEST=''

is_blank() {  # <text>
  case "$1" in *[![:space:]]*) return 1 ;; esac
  return 0
}

# Surrounding blanks never turn a bare option into its displayed words.
is_option_selection() {  # <text>
  local text=$1
  text=${text#"${text%%[![:space:]]*}"}
  text=${text%"${text##*[![:space:]]}"}
  case "$text" in
    [A-Za-z0-9]|\([A-Za-z0-9]\)|[A-Za-z0-9][.\)]) return 0 ;;
  esac
  return 1
}

load_decision() {  # <path>, or - for stdin; sets DECISION_TEXT and DECISION_DIGEST
  local path=$1 decision
  [ -n "$path" ] || fail "--decision-file is required"
  if [ "$path" = - ]; then
    decision=$(cat)
  else
    [ -f "$path" ] || fail "decision file must be a regular file (process substitution is not supported): $path"
    decision=$(cat "$path")
  fi
  [ -n "$decision" ] || fail "decision file must not be empty"
  [ "$(printf '%s' "$decision" | LC_ALL=C wc -c | tr -d ' ')" -le 8192 ] \
    || fail "decision file exceeds 8192 bytes"
  if [ -f "$CONFIG/hold-answer-words" ] && is_option_selection "$decision"; then
    fail "decision file contains only option $decision; include the displayed option words"
  fi
  DECISION_TEXT=$decision
  DECISION_DIGEST=$(sha256_text "$decision")
}

# Mutations address the configured data directory's backlog from its root, the
# way bin/fm-backlog-transition-lib.sh addresses every transition, so a home
# with a relocated data directory keeps one backlog. The explicit --file file
# belongs to the markdown backend only; a non-markdown backend is addressed by
# the root's own tasks-axi configuration, exactly like the transition library's
# mutate path.
tasks_axi() {
  local data file root backend
  data=$(fm_backlog_data_absolute "$DATA") || fail "data directory cannot be resolved: $DATA"
  root=$(fm_backlog_root "$data") || fail "$FM_BACKLOG_TRANSITION_ERROR"
  backend=$(fm_tasks_axi_backend "$root") || return 2
  if [ "$backend" = markdown ]; then
    file=$(fm_backlog_file "$data") || fail "$FM_BACKLOG_TRANSITION_ERROR"
    (cd "$root" && tasks-axi "$@" --file "$file")
  else
    (cd "$root" && tasks-axi "$@")
  fi
}

require_tasks_axi() {
  fm_tasks_axi_compatible || fail "compatible tasks-axi is required"
  tasks-axi hold --help 2>&1 | grep -F -- '--kind captain' >/dev/null \
    || fail "tasks-axi does not expose the captain-hold contract"
}

# Read one row into TASK_SHOW_OUTPUT; a non-zero return means the row is
# absent. A read that could not finish inside its bound is NOT absence, and
# every caller below would otherwise spend it as one - minting a duplicate task,
# skipping a keyed answer, or reporting a task that exists as missing. So the
# bound's own status stops the command instead, loudly and by name, and it
# leaves 124 intact rather than collapsing to fail's 1 so a caller running this
# inside a command substitution can still tell a wedged backend from a
# genuinely unknown id.
TASK_SHOW_OUTPUT=
task_show() {  # <id>; sets TASK_SHOW_OUTPUT
  local data status=0 reason
  data=$(fm_backlog_data_absolute "$DATA") || fail "data directory cannot be resolved: $DATA"
  TASK_SHOW_OUTPUT=$(fm_backlog_row_show "$data" "$1" --full 2>/dev/null) || status=$?
  if [ "$status" -eq 124 ]; then
    reason=${TASK_SHOW_OUTPUT%%$'\n'*}
    printf 'fm-captain-hold: %s\n' \
      "${reason:-tasks-axi show $1 exceeded its backlog read bound}" >&2
    exit 124
  fi
  return "$status"
}

# Read one row into `show`, failing with <absence-message> only when the read
# genuinely failed; a read-bound hit (124) stops the command by name instead.
# task_show must be called in THIS shell, not inside a command substitution:
# it carries the row in TASK_SHOW_OUTPUT, which a subshell cannot hand back.
task_show_or_fail() {  # <id> <absence-message>; sets show
  task_show "$1" || {
    [ "$?" -ne 124 ] || fail "the backlog backend exceeded its read bound reading $1"
    fail "$2"
  }
  show=$TASK_SHOW_OUTPUT
}

show_field() {  # <show-output> <field>
  local output=$1 field=$2
  printf '%s\n' "$output" | sed -n "s/^  $field: //p" | head -1
}

# A shown scalar field arrives as a JSON-encoded bare string, which decode_json
# accepts only where the installed JSON::PP defaults allow_nonref on. Older
# libraries default it off and reject the whole value as "must be object or
# array", so ask for it explicitly rather than inheriting the local default.
decode_shown_value() {  # <shown-field>
  local value=$1
  case "$value" in
    \"*\")
      printf '%s' "$value" | perl -MJSON::PP -e '
        local $/;
        my $value = JSON::PP->new->utf8->allow_nonref->decode(<STDIN>);
        binmode STDOUT, ":raw";
        utf8::encode($value) if utf8::is_utf8($value);
        print $value;
      '
      ;;
    *) printf '%s' "$value" ;;
  esac
}

# Decode show-encoded scalar fields and normalize the empty marker.
show_field_value() {  # <show-output> <field>
  local value
  value=$(decode_shown_value "$(show_field "$1" "$2")")
  [ "$value" != '-' ] || value=''
  printf '%s' "$value"
}

origin_exists_here() {  # <origin-id>
  [ -f "$STATE/$1.meta" ] && return 0
  [ -f "$DATA/$1/report.md" ] && return 0
  task_show "$1"
}

list_has_key() {  # <comma-list> <key>
  case ",$1," in
    *",$2,"*) return 0 ;;
    *) return 1 ;;
  esac
}

sorted_key_union() {  # <comma-list> <newline-or-space-separated-new-keys>
  local existing=$1 new=$2
  {
    printf '%s\n' "$existing" | tr ',' '\n'
    printf '%s\n' "$new" | tr ' ' '\n'
  } | sed '/^$/d' | LC_ALL=C sort -u | paste -sd, -
}

meta_value() {  # <meta> <key>
  grep "^$2=" "$1" 2>/dev/null | tail -1 | cut -d= -f2- || true
}

# A resolution record written by this script or by the retired
# fm-decision-hold.sh. Both carry the same leader-then-captain-decision shape.
body_has_resolution_record() {  # <task-body>
  case "$1" in
    *"Resolution recorded by fm-captain-hold."*"Captain decision:"*) return 0 ;;
    *"Resolution recorded by fm-decision-hold."*"Captain decision:"*) return 0 ;;
    *"Resolution recorded by fm-captain-hold."*"Reconciliation evidence:"*) return 0 ;;
    *"Resolution recorded by fm-captain-hold."*"$DEADLINE_DEFAULT_LABEL"*) return 0 ;;
  esac
  return 1
}

# The recorded decision digest of either record format, from the show-escaped
# body (multi-line bodies print as one quoted line with \n escapes). Records
# are prepended, so the first match is the newest record.
recorded_decision_digest() {  # <task-body>
  local rest=$1
  case "$rest" in
    *"Decision digest: "*) rest=${rest#*"Decision digest: "} ;;
    *) return 1 ;;
  esac
  rest=${rest%%\\n*}
  rest=${rest%%$'\n'*}
  printf '%s' "$rest"
}

# How many resolution records the shown body carries, in either record format.
resolution_record_count() {  # <task-body>
  local body
  body=$(decode_shown_value "$1") || return 1
  printf '%s\n' "$body" \
    | grep -Ec '^Resolution recorded by fm-(captain|decision)-hold\.$' || true
}

# The newest record's `Resolution mode:` value; empty for a record predating it.
recorded_resolution_mode() {  # <task-body>
  local rest=$1
  case "$rest" in
    *"Resolution mode: "*) rest=${rest#*"Resolution mode: "} ;;
    *) return 1 ;;
  esac
  rest=${rest%%\\n*}
  rest=${rest%%$'\n'*}
  printf '%s' "$rest"
}

closed_answer_replay_mode_compatible() {  # <mode> <task-body>
  case "$1" in
    answered|repaired|routed) return 0 ;;
    deadline-default) [ "$DEADLINE_DEFAULT" = 1 ] && return 0 ;;
  esac
  return 1
}

# The record's label is what keeps an evidence-backed reconciliation from
# reading as the captain's own words. Reconciliation modes carry evidence;
# answer modes carry what the captain said.
DEADLINE_DEFAULT_LABEL="Deadline default (not the captain's words):"
DEADLINE_DEFAULT=0
SUPERSEDES_DEFAULT=0
PHASES_RECORD=''
resolution_block() {  # <mode>
  local label='Captain decision:'
  local selected='' lines
  case "$1" in reconciled|forge-closed|forge-released) label='Reconciliation evidence:' ;; esac
  [ "$1" != deadline-default ] || label=$DEADLINE_DEFAULT_LABEL
  printf 'Resolution recorded by fm-captain-hold.\nDecision digest: %s\nResolution mode: %s\n' "$DECISION_DIGEST" "$1"
  [ -z "$PHASES_RECORD" ] || printf 'Phases: %s\n' "$PHASES_RECORD"
  [ "$SUPERSEDES_DEFAULT" != 1 ] || printf 'Supersedes the deadline default recorded below.\n'
  printf '\n%s\n%s\n' "$label" "$DECISION_TEXT"
  [ -f "$CONFIG/hold-answer-words" ] || return 0
  case "$1" in
    reconciled|forge-closed|forge-released|deadline-default) return 0 ;;
  esac
  # The leading newline lets one pattern find a marker that opens the text.
  lines=$'\n'$DECISION_TEXT
  case "$lines" in
    *$'\nAnswer as shown to the captain: '*)
      selected=${lines##*$'\nAnswer as shown to the captain: '} ;;
    *$'\nAnswer: '*) selected=${lines##*$'\nAnswer: '} ;;
    $'\n'*$'\n'*) ;;
    *) selected=$DECISION_TEXT ;;
  esac
  selected=${selected%%$'\n'*}
  is_blank "$selected" || printf 'Selected answer: %s\n' "$selected"
}

# Durable state of one captain call: an active captain hold (annotations
# surviving even when a date gate has expired) or a recorded captain answer.
# Without captain annotations, an open task's leading stamp can signal an
# incomplete re-hold or unfinished release normalization; the old record alone
# cannot vouch for that state. Done tasks retain their recorded resolution as
# evidence, and verify_entry_durable separately checks the stored origin.
verify_hold_durable() {  # <task-id>
  local id=$1 show state hold_kind body archived_status
  task_show "$id" || {
    [ "$?" -ne 124 ] || fail "the backlog backend exceeded its read bound reading $id"
    task_show_archived "$id" || {
      archived_status=$?
      [ "$archived_status" -ne 124 ] || exit 124
      fail "captain-held task $id is absent from this home's configured backlog (data directory $DATA)"
    }
  }
  show=$TASK_SHOW_OUTPUT
  state=$(show_field "$show" state)
  hold_kind=$(show_field_value "$show" hold_kind)
  body=$(show_field "$show" body)
  if [ "$state" != "done" ] && [ "$hold_kind" = captain ]; then
    return 0
  fi
  if body_has_resolution_record "$body"; then
    if [ "$state" != "done" ] \
      && [ -n "$(body_hold_set_timestamp "$(decode_shown_value "$body")")" ]; then
      fail "captain-held task $id carries a recorded answer from an earlier call, but its newer hold never completed; re-run the hold or answer it again"
    fi
    return 0
  fi
  fail "captain-held task $id is neither held for the captain nor closed with a recorded captain answer"
}

# --- migrated legacy-id resolution on the Beads backend ---------------------
#
# A home that moved its backlog from markdown to Beads no longer carries the
# legacy hold ids a scout report attested: the migration rehomed every held
# row under a prefixed fm- id and recorded its markdown identity in the row's
# notes as "migrated from data/backlog.md id <legacy id>", alone or followed by
# " on <date>" (fm-hold-migration wrote the dated form on 2026-09-04). When an
# attested legacy id resolves to no task, the beads backend accepts the row the
# migration produced, found by scanning the configured graph's notes for either
# form of that marker line, and only when no row carries the marker by
# prepending the configured prefix to the legacy id - a name-only guess, so it
# is accepted solely for a row still held for the captain and only when it is
# the single such row. A markdown home keeps its legacy rows verbatim, so its
# exact-id resolution is unchanged.

CAPTAIN_MIGRATION_SCAN_LOADED=0
CAPTAIN_MIGRATION_SCAN_JSON=
NL_SEP=$'\n'

# Section-aware extraction from a .tasks.toml: only the named keys inside the
# named section, comments stripped. Prints "<key> <value>" lines.
captain_toml_section_entries() {  # <toml-file> <section> <key-alternation>
  [ -f "$1" ] || return 0
  LC_ALL=C awk -v section="[$2]" -v keys="^($3)[[:space:]]*=" '
    function trim(v) { sub(/^[[:space:]]+/, "", v); sub(/[[:space:]]+$/, "", v); return v }
    BEGIN { insection = 0 }
    {
      line = $0
      sub(/[[:space:]]*#.*/, "", line)
      line = trim(line)
      if (line ~ /^\[[^]]+\]$/) { insection = (line == section); next }
      if (!insection) next
      if (line ~ keys) {
        key = line
        sub(/[[:space:]]*=.*/, "", key)
        sub(/^[^=]*=[[:space:]]*/, "", line)
        gsub(/^"|"$/, "", line); gsub(/^'\''|'\''$/, "", line)
        printf "%s %s\n", key, line
      }
    }
  ' "$1"
}

captain_beads_toml_entries() {  # <toml-file>
  captain_toml_section_entries "$1" beads 'prefix|path|binary'
}

captain_beads_setting() {  # <entries-output> <setting>
  printf '%s\n' "$1" | sed -n "s/^$2 //p" | head -1
}

# Read the configured beads graph's row listing for a migration-note scan.
# The listing is deliberately re-read per unresolvable key: the cache below
# lives and dies with the command-substitution subshell every resolve_entry
# call site runs in, so it cannot persist across keys - bounded by a scout
# report's handful of attested ids. Returns 0 when the listing loads, and 2
# with the reason on stderr when the graph cannot be read.
captain_migration_scan_load() {  # <resolved-data-dir>
  local data=$1 root entries bd_bin bd_path backend
  [ "$CAPTAIN_MIGRATION_SCAN_LOADED" = 1 ] && return 0
  root=$(fm_backlog_root "$data") || {
    printf 'fm-captain-hold: the configured data directory cannot be resolved for a migration scan: %s\n' "$FM_BACKLOG_TRANSITION_ERROR" >&2
    return 2
  }
  backend=$(fm_tasks_axi_backend "$root") || return 2
  if [ "$backend" != beads ]; then
    CAPTAIN_MIGRATION_SCAN_LOADED=1
    return 0
  fi
  entries=$(captain_beads_toml_entries "$root/.tasks.toml")
  bd_bin=$(captain_beads_setting "$entries" binary)
  bd_path=$(captain_beads_setting "$entries" path)
  bd_bin=${bd_bin:-bd}
  if [ -z "$bd_path" ]; then
    printf 'fm-captain-hold: the beads backend carries no graph path in %s, so a migrated hold cannot be found\n' "$root/.tasks.toml" >&2
    return 2
  fi
  # A relative [beads] path resolves against the backlog root, the same rule
  # every other .tasks.toml path consumer uses, never against the process CWD.
  case "$bd_path" in
    /*) ;;
    *) bd_path="$root/$bd_path" ;;
  esac
  command -v "$bd_bin" >/dev/null 2>&1 || {
    printf 'fm-captain-hold: the beads binary %s is not on PATH, so a migrated hold cannot be found\n' "$bd_bin" >&2
    return 2
  }
  command -v jq >/dev/null 2>&1 || {
    printf 'fm-captain-hold: jq is required to scan the beads graph for a migrated hold\n' >&2
    return 2
  }
  local bd_err
  bd_err=$(mktemp "${TMPDIR:-/tmp}/fm-captain-hold-bd.XXXXXX") || {
    printf 'fm-captain-hold: cannot stage the beads graph read diagnostics\n' >&2
    return 2
  }
  if ! CAPTAIN_MIGRATION_SCAN_JSON=$(BEADS_DIR="$bd_path" "$bd_bin" list --all --json 2>"$bd_err"); then
    printf 'fm-captain-hold: reading the beads graph at %s failed (%s), so a migrated hold cannot be found\n' \
      "$bd_path" "$(sanitize_field "$(head -c 200 "$bd_err" | tr '\n' ' ')")" >&2
    rm -f "$bd_err"
    return 2
  fi
  rm -f "$bd_err"
  CAPTAIN_MIGRATION_SCAN_LOADED=1
  return 0
}

# Resolve one attested legacy id to the migrated row that carries it on the
# beads backend. Prints "<row id> <how>" and returns 0 when exactly one
# migration matches, returns 1 when none does, and returns 2 with the reason on
# stderr when the scan itself cannot run or is ambiguous. The marker note is the
# authoritative evidence and is scanned first; the bare configured prefix is a
# guess, so it only runs when no marker line matches any identity and it accepts
# a row solely when that row is itself still held for the captain.
resolve_migrated_entry() {  # <origin-or-empty> <entry>
  local origin=$1 entry=$2 data root entries prefix derived show backend
  local candidate candidate_matches prefixed matches count prefixed_matches prefixed_count
  data=$(fm_backlog_data_absolute "$DATA") || {
    printf 'fm-captain-hold: the migrated hold of %s cannot be resolved: %s\n' \
      "$entry" "${FM_BACKLOG_TRANSITION_ERROR:-the configured data directory $DATA cannot be resolved}" >&2
    return 2
  }
  root=$(fm_backlog_root "$data") || {
    printf 'fm-captain-hold: the migrated hold of %s cannot be resolved: %s\n' \
      "$entry" "${FM_BACKLOG_TRANSITION_ERROR:-the configured data directory $DATA cannot be resolved}" >&2
    return 2
  }
  backend=$(fm_tasks_axi_backend "$root") || return 2
  [ "$backend" = beads ] || return 1
  # Every identity this entry could have been migrated under: the raw entry,
  # and - for a pre-collapse channel key - the derived legacy identity its
  # origin would have minted, because fm-hold-migration recorded the DERIVED
  # id in each migrated row's marker note.
  CAPTAIN_MIGRATION_IDENTITIES=$entry
  if [ -n "$origin" ] && [ "$origin" != "$BINDING_ANY" ]; then
    derived=$(legacy_hold_id "$origin" "$entry")
    if [ "$derived" != "$entry" ]; then
      CAPTAIN_MIGRATION_IDENTITIES="$CAPTAIN_MIGRATION_IDENTITIES $derived"
    fi
  fi
  captain_migration_scan_load "$data" || return 2
  matches=
  if [ -n "$CAPTAIN_MIGRATION_SCAN_JSON" ]; then
    for candidate in $CAPTAIN_MIGRATION_IDENTITIES; do
      candidate_matches=$(printf '%s\n' "$CAPTAIN_MIGRATION_SCAN_JSON" | jq -r \
        --arg exact "migrated from data/backlog.md id $candidate" \
        --arg dated "migrated from data/backlog.md id $candidate on " \
        '.[] | select(((.notes // "") | split("\n")) | any(. == $exact or startswith($dated))) | .id' 2>/dev/null) || {
        printf 'fm-captain-hold: the beads graph scan for the migrated hold of %s could not be parsed\n' "$candidate" >&2
        return 2
      }
      matches="${matches}${matches:+$NL_SEP}${candidate_matches}"
    done
    count=$(printf '%s\n' "$matches" | sed '/^$/d' | wc -l | tr -d ' ')
    case "$count" in
      0) : ;;
      1) printf '%s migrated-note' "$(printf '%s\n' "$matches" | sed '/^$/d' | sed -n 1p)"; return 0 ;;
      *)
        printf 'fm-captain-hold: the migrated hold of %s is ambiguous: %s rows carry its marker line (identities tried: %s)\n' \
          "$entry" "$count" "$(printf '%s' "$CAPTAIN_MIGRATION_IDENTITIES" | tr ' ' ',')" >&2
        return 2
        ;;
    esac
  fi
  # No marker line anywhere: a mechanical migration keeps the legacy id under
  # the configured prefix, but that name alone is evidence of nothing, so only
  # a row still held for the captain - and only one of them - is accepted.
  entries=$(captain_beads_toml_entries "$root/.tasks.toml")
  prefix=$(captain_beads_setting "$entries" prefix)
  [ -n "$prefix" ] || return 1
  prefixed_matches=
  for candidate in $CAPTAIN_MIGRATION_IDENTITIES; do
    case "$prefix" in
      *-) prefixed="$prefix$candidate" ;;
      *) prefixed="$prefix-$candidate" ;;
    esac
    # Same shell rule as task_show_or_fail: the row is read out of
    # TASK_SHOW_OUTPUT, so the read cannot sit inside a command substitution.
    task_show "$prefixed" 2>/dev/null || {
      [ "$?" -ne 124 ] || return 124
      continue
    }
    show=$TASK_SHOW_OUTPUT
    [ "$(show_field_value "$show" hold_kind)" = captain ] || continue
    prefixed_matches="${prefixed_matches}${prefixed_matches:+$NL_SEP}$prefixed"
  done
  prefixed_count=$(printf '%s\n' "$prefixed_matches" | sed '/^$/d' | wc -l | tr -d ' ')
  case "$prefixed_count" in
    0) return 1 ;;
    1) printf '%s migrated-prefix' "$prefixed_matches"; return 0 ;;
  esac
  printf 'fm-captain-hold: the migrated hold of %s is ambiguous: %s captain-held rows carry the configured prefix (identities tried: %s)\n' \
    "$entry" "$prefixed_count" "$(printf '%s' "$CAPTAIN_MIGRATION_IDENTITIES" | tr ' ' ',')" >&2
  return 2
}

# Resolve one inventory entry or channel key to the task that carries it: the
# exact task id when it exists, else the legacy derived identity, else - on the
# beads backend - the migrated row the markdown-to-beads hold migration wrote.
# Prints "<resolved id> <how>", where <how> is exact, legacy, migrated-note or
# migrated-prefix, so a caller can record which evidence carried the attestation.
resolve_entry() {  # <origin-or-empty> <entry>; prints "<id> <how>" or fails
  local origin=$1 entry=$2 legacy migrated rc
  if task_show "$entry"; then
    printf '%s exact' "$entry"
    return 0
  fi
  if [ -n "$origin" ] && [ "$origin" != "$BINDING_ANY" ]; then
    legacy=$(legacy_hold_id "$origin" "$entry")
    if task_show "$legacy"; then
      printf '%s legacy' "$legacy"
      return 0
    fi
  fi
  rc=0
  migrated=$(resolve_migrated_entry "$origin" "$entry") || rc=$?
  case "$rc" in
    0) printf '%s' "$migrated"; return 0 ;;
    2) return 2 ;;
    124) return 124 ;;
  esac
  if [ -n "$origin" ] && [ "$origin" != "$BINDING_ANY" ]; then
    legacy=$(legacy_hold_id "$origin" "$entry")
    fail "no captain-held task $entry and no migrated hold for it in this home's configured backlog (data directory $DATA); the nearest legacy identity $legacy also resolves to nothing"
  fi
  fail "no captain-held task $entry and no migrated hold for it in this home's configured backlog (data directory $DATA)"
}

body_hold_set_timestamp() {  # <decoded-task-body>
  printf '%s\n' "$1" \
    | sed -n \
      -e '1s/^Captain hold set: \([0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z\)$/\1/p' \
      -e '1s/^Captain hold set: \([0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]\)$/\1/p' \
    | head -1
}

write_hold_set_stamp() {  # <task-id> <shown-body> <timestamp> <preserve-existing-0-or-1>
  local id=$1 body=$2 hold_set=$3 preserve=$4 existing new_body tmp
  body=$(decode_shown_value "$body") \
    || fail "could not decode the existing body for $id"
  existing=$(body_hold_set_timestamp "$body")
  if [ "$preserve" = 1 ] && [ -n "$existing" ]; then
    return 0
  fi
  if [ -n "$existing" ]; then
    body=${body#"Captain hold set: $existing"}
    case "$body" in
      $'\n\n'*) body=${body#$'\n\n'} ;;
      $'\n'*) body=${body#$'\n'} ;;
    esac
  fi
  new_body=$(printf 'Captain hold set: %s' "$hold_set")
  if [ -n "$body" ]; then
    new_body=$(printf '%s\n\n%s' "$new_body" "$body")
  fi
  tmp=$(umask 077; mktemp "${TMPDIR:-/tmp}/fm-captain-hold-stamp.XXXXXX") \
    || fail "cannot stage the hold-set stamp"
  if ! printf '%s\n' "$new_body" > "$tmp"; then
    rm -f -- "$tmp"
    fail "cannot stage the hold-set stamp for $id"
  fi
  if ! tasks_axi update "$id" --body-file "$tmp" >/dev/null; then
    rm -f -- "$tmp"
    fail "could not record the hold-set stamp on $id"
  fi
  rm -f -- "$tmp"
}

# The origin a hold was recorded for lives in the held task's own body, on a
# line of its own, so `complete` can tell a call held for this origin from one
# held for another. Omitting --origin leaves any existing association intact.
body_hold_origin() {  # <decoded-task-body>
  printf '%s\n' "$1" | sed -n 's/^Captain hold origin: \(.*\)$/\1/p' | head -1
}

task_identity() {
  local id=$1
  if task_show "$id"; then
    id=$(show_field_value "$TASK_SHOW_OUTPUT" id)
    validate_slug backend-task-id "$id"
  elif ! printf '%s\n' "$TASK_SHOW_OUTPUT" | grep -q '^code: NOT_FOUND$'; then
    fail "could not resolve the backend identity of $id"
  fi
  printf '%s' "$id"
}

write_hold_origin() {  # <task-id> <shown-body> <origin>
  local id=$1 body=$2 origin=$3 stamp rest new_body tmp
  body=$(decode_shown_value "$body") \
    || fail "could not decode the existing body for $id"
  stamp=$(printf '%s\n' "$body" | sed -n 1p)
  [ -n "$(body_hold_set_timestamp "$body")" ] \
    || fail "task $id lost its hold-set stamp before its origin was recorded"
  rest=$(printf '%s\n' "$body" | sed 1d | awk '!/^Captain hold origin: /' \
    | awk 'NF || started { started = 1; print }')
  new_body=$(printf '%s\nCaptain hold origin: %s' "$stamp" "$origin")
  if [ -n "$rest" ]; then
    new_body=$(printf '%s\n\n%s' "$new_body" "$rest")
  fi
  tmp=$(umask 077; mktemp "${TMPDIR:-/tmp}/fm-captain-hold-origin.XXXXXX") \
    || fail "cannot stage the hold origin"
  if ! printf '%s\n' "$new_body" > "$tmp"; then
    rm -f -- "$tmp"
    fail "cannot stage the hold origin for $id"
  fi
  if ! tasks_axi update "$id" --body-file "$tmp" >/dev/null; then
    rm -f -- "$tmp"
    printf 'fm-captain-hold: could not record the hold origin on %s\n' "$id" >&2
    return 1
  fi
  rm -f -- "$tmp"
}

# Best-effort restoration removes a refused hold attempt's stamp while
# preserving the prior body; the new origin has not been published yet.
# tasks-axi cannot write an empty body, and a task that began empty carries no
# earlier answer for a stale stamp to mislabel, so that case keeps its body.
restore_hold_body() {  # <task-id> <shown-original-body>
  local id=$1 body tmp
  body=$(decode_shown_value "$2") || return 1
  [ -n "$body" ] || return 0
  tmp=$(umask 077; mktemp "${TMPDIR:-/tmp}/fm-captain-hold-restore.XXXXXX") || return 1
  if ! printf '%s\n' "$body" > "$tmp" || ! tasks_axi update "$id" --body-file "$tmp" >/dev/null; then
    rm -f -- "$tmp"
    printf 'fm-captain-hold: could not restore the body of %s after an incomplete hold\n' "$id" >&2
    return 1
  fi
  rm -f -- "$tmp"
}

refuse_self_inventory() {
  local origin=$1 entry=$2 meta="$STATE/$1.meta"
  if list_has_key "$(meta_value "$meta" decision_keys)" "$entry"; then
    fail "origin $origin cannot be its own captain-call inventory entry; historical decision_keys in $meta still contains $entry; hold a separate captain task with --origin $origin, replace only $entry in the final decision_keys= line with that task id while preserving all other entries, then re-run complete $origin <task-id>"
  fi
  fail "origin $origin cannot be its own captain-call inventory entry; hold a separate captain task for the call and list that task"
}

# --- Done-archive reads on the markdown backend -----------------------------
#
# Done retention moves closed markdown rows into the configured archive, which
# tasks-axi show never reads, so an answered call a scout attested would read as
# absent once retention ran. Only the completion gate consults the archive: an
# archived row is closed, so it can satisfy the gate solely through a recorded
# resolution, and every mutating path keeps seeing it as absent.

# The [markdown] archive key tasks-axi would honour, resolved with tasks-axi's
# own source precedence: the backlog root's .tasks.toml first, then the
# user-level $HOME/.tasks-axi/config.toml. Empty when neither sets it; a relative
# value resolves against the backlog root wherever it was configured, the way
# tasks-axi resolves it.
captain_markdown_archive_setting() {  # <backlog-root>
  local root=$1 archive
  archive=$(captain_toml_section_entries "$root/.tasks.toml" markdown archive | sed -n 's/^archive //p' | head -1)
  if [ -z "$archive" ] && [ -n "${HOME:-}" ]; then
    archive=$(captain_toml_section_entries "$HOME/.tasks-axi/config.toml" markdown archive | sed -n 's/^archive //p' | head -1)
  fi
  printf '%s\n' "$archive"
}

# The archive tasks-axi writes: the [markdown] archive key resolved against the
# backlog root, else done-archive.md beside the addressed backlog file. Returns
# 1 when the configured backend keeps no markdown archive.
captain_markdown_archive_path() {
  local data root backend archive file
  data=$(fm_backlog_data_absolute "$DATA") || return 1
  root=$(fm_backlog_root "$data") || return 1
  backend=$(fm_tasks_axi_backend "$root" 2>/dev/null) || return 1
  [ "$backend" = markdown ] || return 1
  archive=$(captain_markdown_archive_setting "$root")
  case "$archive" in
    '')
      file=$(fm_backlog_file "$data") || return 1
      archive="${file%/*}/done-archive.md"
      ;;
    /*) ;;
    *) archive="$root/$archive" ;;
  esac
  printf '%s\n' "$archive"
}

# Read an archived row into TASK_SHOW_OUTPUT exactly as tasks-axi shows a live
# one, by replaying its newest archived block under a scratch Done section. A
# reused id can be archived more than once, and retention appends, so the last
# block is the newest. Returns 1 when the row is not archived.
task_show_archived() {  # <id>; sets TASK_SHOW_OUTPUT
  local id=$1 archive dir status=0 secs=${FM_BACKLOG_ROW_TIMEOUT_SECS:-10}
  TASK_SHOW_OUTPUT=
  case "$secs" in ''|*[!0-9]*) secs=10 ;; esac
  [ "$secs" -gt 0 ] 2>/dev/null || secs=10
  archive=$(captain_markdown_archive_path) || return 1
  [ -f "$archive" ] || return 1
  dir=$(umask 077; mktemp -d "${TMPDIR:-/tmp}/fm-captain-hold-archive.XXXXXX") \
    || fail "cannot stage the Done archive read for $id"
  printf 'backend = "markdown"\n' > "$dir/.tasks.toml"
  {
    printf '## Done\n'
    LC_ALL=C awk -v id="$id" '
      /^- \[.\] / {
        rest = substr($0, 7)
        inrow = (rest == id || index(rest, id " ") == 1)
        if (inrow) block = $0 "\n"
        next
      }
      inrow && ($0 == "" || $0 ~ /^[[:space:]]/) { block = block $0 "\n"; next }
      { inrow = 0 }
      END { printf "%s", block }
    ' "$archive"
  } > "$dir/backlog.md" || status=1
  if [ "$status" -eq 0 ]; then
    # The replayed archive read gets the same bound as a live backlog read, so a
    # wedged tasks-axi cannot hang verify, or complete while it holds the origin
    # metadata lock. A bound hit is not absence, so it stops loudly with 124.
    # shellcheck disable=SC2016  # Expansion is deliberately deferred to the child shell.
    TASK_SHOW_OUTPUT=$(fm_run_timed "$secs" bash -c \
      'cd "$1" 2>/dev/null || exit 1; shift; exec tasks-axi show "$@"' \
      _ "$dir" "$id" --full --file "$dir/backlog.md" 2>/dev/null)
    status=$?
    if [ "$status" -eq 124 ]; then
      printf 'fm-captain-hold: tasks-axi show %s exceeded its %ss Done-archive read bound\n' "$id" "$secs" >&2
    elif [ "$status" -ne 0 ]; then
      status=1
    fi
  fi
  rm -f -- "$dir/backlog.md" "$dir/.tasks.toml"
  rmdir -- "$dir" 2>/dev/null || true
  return "$status"
}

# The archived row an entry names, under its exact id or its legacy identity.
# A read that hit its bound is not absence: it returns 124 so the caller stops
# loudly instead of reading the row as unarchived.
archived_entry() {  # <origin-or-empty> <entry>; prints the archived id
  local origin=$1 entry=$2 legacy status=0
  task_show_archived "$entry" || status=$?
  if [ "$status" -eq 0 ]; then
    printf '%s' "$entry"
    return 0
  fi
  [ "$status" -ne 124 ] || return 124
  if [ -n "$origin" ] && [ "$origin" != "$BINDING_ANY" ]; then
    legacy=$(legacy_hold_id "$origin" "$entry")
    status=0
    task_show_archived "$legacy" || status=$?
    if [ "$status" -eq 0 ]; then
      printf '%s' "$legacy"
      return 0
    fi
    [ "$status" -ne 124 ] || return 124
  fi
  return 1
}

# Resolve one entry and verify the row it names is durably captain-held. A
# resolution failure that is not the read bound keeps resolve_entry's own
# status - its stderr already named the entry; 124 means the backend never
# answered, which is not the same as an unknown entry and must not be spent
# as absence. The result carries the attestation evidence and whether an
# origin was recorded, so completion can disclose the legacy fallback.
verify_entry_durable() {  # <origin-or-empty> <entry>; prints "<id> <how> <origin-state>"
  local origin=$1 entry=$2 resolved resolve_status=0 id how stored origin_state=unrecorded origin_id stored_id resolve_err archived archived_status
  # The origin task is never its own captain-call inventory: it is the work the
  # calls were found in, so accepting it would let a refused hold look recorded.
  if [ -n "$origin" ] && [ "$origin" != "$BINDING_ANY" ] && [ "$entry" = "$origin" ]; then
    refuse_self_inventory "$origin" "$entry"
  fi
  resolve_err=$(mktemp "${TMPDIR:-/tmp}/fm-captain-hold-resolve.XXXXXX") \
    || fail "cannot stage the resolution diagnostics for $entry"
  resolved=$(resolve_entry "$origin" "$entry" 2>"$resolve_err") || resolve_status=$?
  if [ "$resolve_status" -eq 1 ]; then
    archived_status=0
    archived=$(archived_entry "$origin" "$entry") || archived_status=$?
    if [ "$archived_status" -eq 0 ]; then
      resolved="$archived archived"
      resolve_status=0
    elif [ "$archived_status" -eq 124 ]; then
      rm -f -- "$resolve_err"
      exit 124
    else
      cat "$resolve_err" >&2
    fi
  else
    cat "$resolve_err" >&2
  fi
  rm -f -- "$resolve_err"
  if [ "$resolve_status" -ne 0 ]; then
    [ "$resolve_status" -ne 124 ] \
      || fail "the backlog backend exceeded its read bound resolving $entry"
    exit "$resolve_status"
  fi
  id=${resolved%% *}
  how=${resolved##* }
  verify_hold_durable "$id"
  id=$(show_field_value "$TASK_SHOW_OUTPUT" id)
  validate_slug backend-task-id "$id"
  stored=$(body_hold_origin "$(decode_shown_value "$(show_field "$TASK_SHOW_OUTPUT" body)")")
  origin_id=$origin
  if [ -n "$origin" ] && [ "$origin" != "$BINDING_ANY" ]; then
    origin_id=$(task_identity "$origin") || exit $?
    [ "$id" != "$origin_id" ] || refuse_self_inventory "$origin" "$entry"
  fi
  if [ -n "$stored" ]; then
    if [ -n "$origin" ] && [ "$origin" != "$BINDING_ANY" ]; then
      stored_id=$(task_identity "$stored") || exit $?
      # A durable call held for another origin is carried there: it counts
      # for this origin and is named, never held a second time.
      if [ "$stored_id" != "$origin_id" ]; then
        printf '%s %s carried=%s\n' "$id" "$how" "$stored"
        return 0
      fi
    fi
    origin_state=recorded
  fi
  printf '%s %s %s\n' "$id" "$how" "$origin_state"
}

# --- deadline defaults (ported from doitdigital0495/firstmate@78c946be9, MIT) --
#
# The header's DEADLINE DEFAULT section owns the contract. The default is a
# private record next to the hold, never part of the task body, so it adds no
# second decision store and a re-held call (new hold-set stamp) ignores it.

DEFAULT_ALLOWED_CLASSES='fleet tooling docs process'
DEFAULT_RESERVED_CLASSES='payments billing legal product member-copy copy credentials credential production data-rewriting security outward-facing money destructive irreversible'
DEFAULT_RECORD_DIR="$STATE/captain-hold-default"
DEFAULT_LOG="$STATE/captain-hold-default.log"
DEFAULT_RULES="$CONFIG/admission/captain-hold-defaults.rules"
DEFAULT_RECOMMEND=''
DEFAULT_BY=''
DEFAULT_CLASS=''
DEFAULT_TOUCHES=()
CUTOFF=''
RELEASE_BLOCKING=0
CUTOFF_RECORD_DIR="$STATE/captain-hold-cutoff"

default_record_path() { printf '%s/%s.default\n' "$DEFAULT_RECORD_DIR" "$1"; }

# dry-run unless config/captain-hold-defaults says exactly `live`.
default_mode() {
  local line mode=dry-run
  if [ -f "$CONFIG/captain-hold-defaults" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      line=${line%%#*}
      line=$(printf '%s' "$line" | tr -d '[:space:]')
      [ -n "$line" ] || continue
      [ "$line" != live ] || mode=live
      break
    done < "$CONFIG/captain-hold-defaults"
  fi
  printf '%s\n' "$mode"
}

# Fails with the reason a class can never carry a default; allowed classes pass.
require_default_class_allowed() {  # <class>
  local class=$1 c
  for c in $DEFAULT_RESERVED_CLASSES; do
    [ "$c" != "$class" ] \
      || fail "a call in the reserved class $class can never carry a deadline default; it waits for the captain"
  done
  for c in $DEFAULT_ALLOWED_CLASSES; do
    [ "$c" != "$class" ] || return 0
  done
  fail "cannot determine that class '$class' is safe for a deadline default; declare one of: $DEFAULT_ALLOWED_CLASSES"
}

valid_utc_stamp() {  # <value>
  local v=$1 mo d h mi se
  case "$v" in
    [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z) : ;;
    *) return 1 ;;
  esac
  mo=${v:5:2}; d=${v:8:2}; h=${v:11:2}; mi=${v:14:2}; se=${v:17:2}
  [ $((10#$mo)) -ge 1 ] && [ $((10#$mo)) -le 12 ] && [ $((10#$d)) -ge 1 ] && [ $((10#$d)) -le 31 ] \
    && [ $((10#$h)) -le 23 ] && [ $((10#$mi)) -le 59 ] && [ $((10#$se)) -le 59 ]
}

# Validates the --recommend/--default-by/--class/--touches set before anything
# is written. A hold with none of them is untouched by deadline defaults.
validate_default_request() {  # <cause> <hold-set> <until>
  local cause=$1 hold_set=$2 until=$3 verdict classes
  [ -n "$DEFAULT_RECOMMEND$DEFAULT_BY$DEFAULT_CLASS" ] || [ "${#DEFAULT_TOUCHES[@]}" -eq 0 ] \
    || fail "--touches needs --recommend, --default-by and --class"
  [ -n "$DEFAULT_RECOMMEND$DEFAULT_BY$DEFAULT_CLASS" ] || return 0
  [ -n "$DEFAULT_RECOMMEND" ] && [ -n "$DEFAULT_BY" ] && [ -n "$DEFAULT_CLASS" ] \
    || fail "a deadline default needs --recommend, --default-by and --class together"
  case "$cause" in
    policy|credential) fail "a call raised for $cause can never carry a deadline default; it waits for the captain" ;;
  esac
  validate_one_line recommendation "$DEFAULT_RECOMMEND"
  [ "${#DEFAULT_RECOMMEND}" -le 500 ] || fail "--recommend must be at most 500 characters"
  case "$DEFAULT_RECOMMEND" in
    *[[:cntrl:]]*) fail "--recommend must not contain control characters" ;;
  esac
  valid_utc_stamp "$DEFAULT_BY" || fail "--default-by must be a UTC YYYY-MM-DDTHH:MM:SSZ stamp: $DEFAULT_BY"
  [[ "$DEFAULT_BY" > "$hold_set" ]] \
    || fail "--default-by must be later than the hold time so the captain can see the call first: $DEFAULT_BY"
  [ -z "$until" ] || [[ "$DEFAULT_BY" > "${until}T00:00:00Z" ]] \
    || fail "--default-by must be later than --until $until so the deferred call resurfaces before its default: $DEFAULT_BY"
  require_default_class_allowed "$DEFAULT_CLASS"
  if [ "${#DEFAULT_TOUCHES[@]}" -gt 0 ]; then
    [ -f "$DEFAULT_RULES" ] \
      || fail "cannot classify --touches paths: no rules file at $DEFAULT_RULES, so the call cannot take a deadline default"
    verdict=$(printf '%s\n' "${DEFAULT_TOUCHES[@]}" | "$SCRIPT_DIR/fm-reserved-classify.sh" --rules "$DEFAULT_RULES" 2>/dev/null) \
      || fail "cannot classify --touches paths with $DEFAULT_RULES, so the call cannot take a deadline default"
    classes=$(printf '%s' "$verdict" | tr '\n' ' ')
    [ "$verdict" = none ] \
      || fail "the touched paths fall in reserved class(es) ${classes% }; the call can never carry a deadline default"
  fi
}

# Reads the record into DR_HOLD_SET/DR_BY/DR_CLASS/DR_RECOMMEND; nonzero when absent.
read_default_record() {  # <task-id>
  local path line
  DR_HOLD_SET='' DR_BY='' DR_CLASS='' DR_RECOMMEND=''
  path=$(default_record_path "$1")
  [ -f "$path" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      hold_set=*) DR_HOLD_SET=${line#hold_set=} ;;
      by=*) DR_BY=${line#by=} ;;
      class=*) DR_CLASS=${line#class=} ;;
      recommend=*) DR_RECOMMEND=${line#recommend=} ;;
    esac
  done < "$path"
  [ -n "$DR_HOLD_SET" ] && [ -n "$DR_BY" ] && [ -n "$DR_CLASS" ] && [ -n "$DR_RECOMMEND" ]
}

write_default_record() {  # <task-id> <hold-set-stamp>
  local path tmp
  path=$(default_record_path "$1")
  mkdir -p "$DEFAULT_RECORD_DIR" || return 1
  tmp=$(umask 077; mktemp "$DEFAULT_RECORD_DIR/.tmp.XXXXXX") || return 1
  if ! printf 'schema=fm-captain-hold-default.v1\nhold_set=%s\nby=%s\nclass=%s\nrecommend=%s\n' \
      "$2" "$DEFAULT_BY" "$DEFAULT_CLASS" "$DEFAULT_RECOMMEND" > "$tmp" \
    || ! mv -f -- "$tmp" "$path"; then
    rm -f -- "$tmp"
    return 1
  fi
}

# Whether this call may proceed on its default now; fills DR_*. Prints nothing.
# Open, held for the captain, the record belongs to this hold, the deadline has
# passed, the class is still allowed, and a later `--until` has not deferred it.
deadline_default_due() {  # <task-show-output> <task-id> <now-stamp>
  local show=$1 id=$2 now=$3 hold_until stamp
  [ "$(show_field "$show" state)" != "done" ] || return 1
  [ "$(show_field_value "$show" hold_kind)" = captain ] || return 1
  read_default_record "$id" || return 1
  stamp=$(body_hold_set_timestamp "$(show_field_value "$show" body)")
  [ -n "$stamp" ] && [ "$stamp" = "$DR_HOLD_SET" ] || return 1
  hold_until=$(show_field_value "$show" hold_until)
  case "$hold_until" in
    ''|-) : ;;
    *) if [[ "$hold_until" > "${now%%T*}" ]]; then return 1; fi ;;
  esac
  [[ "$DR_BY" < "$now" || "$DR_BY" = "$now" ]] || return 1
  ( require_default_class_allowed "$DR_CLASS" ) >/dev/null 2>&1 || return 1
}

default_log_key() { printf 'task=%s hold=%s by=%s' "$1" "$2" "$3"; }
default_logged() {  # <task-id> <hold-set> <by>
  [ -f "$DEFAULT_LOG" ] && grep -qF -- "$(default_log_key "$1" "$2" "$3")" "$DEFAULT_LOG"
}

# A hold that raises a choice for the captain (cause decision or policy) must say
# what the choices are and which one to take, so the card he reads is answerable
# in one word. Waits that are not choices (external, tool) and steps he runs
# (credential, sudo, physical) are exempt, and so is a deferral re-hold (--until),
# which records his "later". Options are an "option(s)/choice(s)/alternative(s)"
# word, at least two enumerators such as "1)" or "(b)", or a yes/no pair; a
# recommendation is the word "recommend" in any form, or --recommend.
require_decision_shape() {  # <cause> <reason> <until> <recommend-flag>
  local cause=$1 reason until=$3 recommend=$4 enumerators='' missing='' rest
  reason=$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]')
  case "$cause" in decision | policy) ;; *) return 0 ;; esac
  [ -z "$until" ] || return 0
  # Test seam: tests/lib.sh arms FM_TEST_SEAM, and the many suites that hold a
  # task with a short fixture reason set FM_TEST_HOLD_SHAPE=off. Outside a suite
  # neither is set, so the check always runs.
  [ "${FM_TEST_SEAM:-}" = 1 ] && [ "${FM_TEST_HOLD_SHAPE:-}" = off ] && return 0
  rest=$reason
  local re='(^|[[:space:](:;])\(?([0-9]|[a-d])[.)]([[:space:]]|$)' count=0
  while [[ $rest =~ $re ]]; do
    count=$((count + 1))
    rest=${rest#*"${BASH_REMATCH[0]}"}
  done
  enumerators=$count
  if ! [[ $reason =~ (^|[^[:alnum:]])(options?|choices?|alternatives?)([^[:alnum:]]|$) ]] \
    && [ "$enumerators" -lt 2 ] \
    && ! [[ $reason =~ (^|[^[:alnum:]])yes([^[:alnum:]]|[[:space:]]+or[[:space:]]+|/)no([^[:alnum:]]|$) ]]; then
    missing='no options'
  fi
  if [[ $reason != *recommend* ]] && [ -z "$recommend" ]; then
    missing="${missing:+$missing and }no recommendation"
  fi
  [ -z "$missing" ] || fail "a $cause hold names ${missing}: its reason must list the choices (for example \"1) A, 2) B\") and say which one you recommend (for example \"Recommend 1\"); a wait that is not a choice uses --cause external or tool"
}

# Normalises a UTC cutoff (HH:MMZ or HH:MM:SSZ) to HH:MM:SSZ on stdout.
normalize_cutoff() {  # <value>
  local v=$1
  case "$v" in
    [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]Z) v="${v%Z}:00Z" ;;
  esac
  valid_utc_stamp "$v" || return 1
  fm_utc_iso_to_epoch "$v" >/dev/null || return 1
  printf '%s\n' "$v"
}

fm_cutoff_lead_secs() {
  local lead=${FM_CAPTAIN_CUTOFF_LEAD_SECS:-7200}
  case "$lead" in ''|*[!0-9]*) lead=7200 ;; esac
  printf '%s\n' "$lead"
}

cutoff_record_path() { printf '%s/%s.cutoff\n' "$CUTOFF_RECORD_DIR" "$1"; }

# Reads the record into CR_HOLD_SET/CR_CUTOFF/CR_RELEASE_BLOCKING/CR_OCCURRENCE; nonzero when absent.
read_cutoff_record() {  # <task-id>
  local path line
  CR_HOLD_SET='' CR_CUTOFF='' CR_RELEASE_BLOCKING='' CR_OCCURRENCE=''
  path=$(cutoff_record_path "$1")
  [ -f "$path" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      hold_set=*) CR_HOLD_SET=${line#hold_set=} ;;
      cutoff=*) CR_CUTOFF=${line#cutoff=} ;;
      release_blocking=*) CR_RELEASE_BLOCKING=${line#release_blocking=} ;;
      occurrence=*) CR_OCCURRENCE=${line#occurrence=} ;;
    esac
  done < "$path"
  [ -n "$CR_HOLD_SET" ] && [ -n "$CR_CUTOFF" ] && [ -n "$CR_OCCURRENCE" ]
}

write_cutoff_record() {  # <task-id> <hold-set-stamp> <occurrence>
  local path tmp
  path=$(cutoff_record_path "$1")
  mkdir -p "$CUTOFF_RECORD_DIR" || return 1
  tmp=$(umask 077; mktemp "$CUTOFF_RECORD_DIR/.tmp.XXXXXX") || return 1
  if ! printf 'schema=fm-captain-hold-cutoff.v1\nhold_set=%s\ncutoff=%s\nrelease_blocking=%s\noccurrence=%s\n' \
      "$2" "$CUTOFF" "$RELEASE_BLOCKING" "$3" > "$tmp" \
    || ! mv -f -- "$tmp" "$path"; then
    rm -f -- "$tmp"
    return 1
  fi
}

# Pages the captain's phone: only `command:` channels from config/wedge-alarm
# (bin/fm-wedge-alarm-lib.sh) count, because a desktop banner or a herdr
# message does not reach the captain away from the machine. Delivery is the
# channel's own exit status. Runs in a subshell so the sourced library and
# its globals never reach this script. Returns 0 only when a phone push
# channel delivered. A home with no working phone channel that has a parent
# channel (a second mate or office) forwards the page there instead and
# returns 3: the parent has the line, nobody has confirmed the captain did,
# so a forward is never a delivery. The forward is the keyed blocked line, so
# the parent surfaces it. A `command:` channel that is configured and fails
# stays a failure (1), and so does a home with no parent channel or an `off`
# directive. The parent's name lands in `$STATE/captain-hold-page.forwarded`.
# With a third argument `relay` it only pushes: it never forwards (`relay-pages`
# gates on a `command:` channel first), so a failed push is a plain failure.
page_captain() {  # <summary> <page-key> [relay]
  (
    # shellcheck disable=SC2329 # Called by the sourced wedge-alarm library.
    log() { printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >> "$STATE/captain-hold-page.log" 2>/dev/null || true; }
    # shellcheck source=bin/fm-wedge-alarm-lib.sh
    . "$SCRIPT_DIR/fm-wedge-alarm-lib.sh" || exit 1
    page_channels=$(wedge_alarm_configured_channels)
    ! printf '%s\n' "$page_channels" | grep -Fxq off || exit 1
    delivered=1
    has_phone=1
    while IFS= read -r ch; do
      case "$ch" in
        command:*) has_phone=0; wedge_alarm_emit command "$1" "${ch#command:}" && delivered=0 ;;
      esac
    done <<EOF
$page_channels
EOF
    [ "$delivered" = 0 ] && exit 0
    # A relay (relay-pages) pushes a page another home forwarded to this one: it
    # never forwards further, so a home with no working command: channel fails.
    [ "${3:-}" != relay ] || exit 1
    if [ "$has_phone" = 1 ] && fm_parent_channel_destination "$FM_HOME" "$STATE" >/dev/null; then
      if [ "$FM_PARENT_CHANNEL_ROUTE" = local ]; then parent=$(basename "$FM_SECONDMATE_PARENT_HOME"); else parent="the parent channel"; fi
      if fm_parent_channel_report "$FM_HOME" "$STATE" \
          "blocked [key=$2] [cause=tool]: CAPTAIN PAGE from $(fm_parent_channel_home_id "$FM_HOME") forwarded to $parent for the captain's phone, not confirmed; notify the captain on their phone now: $1" "$2"; then
        log "captain page: forwarded to $parent, not confirmed (no phone push (command:) channel in config/wedge-alarm)"
        printf '%s\n' "$parent" > "$STATE/captain-hold-page.forwarded"
        exit 3
      fi
      log "captain page: no phone push (command:) channel and the forward to $parent failed"
      exit 1
    fi
    log "captain page: no phone push (command:) channel delivered; set one in config/wedge-alarm"
    exit 1
  )
}

# Pages for one open cutoff call and publishes a failure at once. A delivered
# page resolves an earlier failure for the same occurrence; a forward is
# published on the same key and keeps the page-failed marker, because the
# captain is not confirmed reached.
page_cutoff_call() {  # <task-id> <occurrence> <cutoff> <title-or-id>
  local id=$1 occurrence=$2 cutoff=$3 label=$4 key rc=0 page_rc=0 failed_marker parent
  key="captain-hold-$id-$occurrence-page"
  failed_marker="$CUTOFF_RECORD_DIR/$id.$occurrence.page-failed"
  rm -f -- "$STATE/captain-hold-page.forwarded"
  page_captain "captain call $label needs your answer by $cutoff UTC (task $id)" "$key" || page_rc=$?
  if [ "$page_rc" = 0 ]; then
    if [ -e "$failed_marker" ]; then
      fm_parent_channel_report "$FM_HOME" "$STATE" "resolved [key=$key]: the page for call $id reached the captain" "$key" || true
      rm -f -- "$failed_marker"
    fi
    printf 'paged: %s (cutoff %s)\n' "$id" "$cutoff"
    return 0
  fi
  if [ "$page_rc" = 3 ]; then
    parent=$(cat "$STATE/captain-hold-page.forwarded" 2>/dev/null || printf 'the parent channel')
    rm -f -- "$STATE/captain-hold-page.forwarded"
    mkdir -p "$CUTOFF_RECORD_DIR" && : > "$failed_marker"
    printf 'forwarded: %s to %s, not confirmed (cutoff %s)\n' "$id" "$parent" "$cutoff"
    return 0
  fi
  mkdir -p "$CUTOFF_RECORD_DIR" && : > "$failed_marker"
  fm_parent_channel_report "$FM_HOME" "$STATE" \
    "blocked [key=$key] [cause=tool]: page for call $id (cutoff $cutoff UTC) was NOT delivered; the captain has not been reached. Check config/wedge-alarm, then run fm-captain-hold.sh page $id" "$key" || rc=$?
  printf 'actionable: the page for call %s (cutoff %s) was not delivered; the captain has not been reached\n' "$id" "$cutoff" >&2
  return 1
}

command_page() {  # <task-id>
  local id=${1:-} ids
  [ "$#" -eq 1 ] || { usage >&2; exit 2; }
  validate_slug task-id "$id"
  read_cutoff_record "$id" || fail "task $id has no decision cutoff record"
  require_tasks_axi
  ids=$(open_captain_task_ids) || fail "cannot read the backlog"
  printf '%s\n' "$ids" | grep -Fxq -- "$id" || fail "task $id is not an open captain call"
  page_cutoff_call "$id" "$CR_OCCURRENCE" "$CR_CUTOFF" "$id" || exit 1
}

# --- Relay of forwarded captain pages (FLEET-1065) --------------------------
# A secondmate home with no `command:` channel forwards a captain page as a
# keyed line on its parent channel, which lands in this home's
# state/<mate-id>.status; another home's own forwarder writes the same
# "CAPTAIN PAGE from <home>" line under a `captain-page-` key. That line reaches
# the captain only while a terminal or Remote Control is attached. `relay-pages`
# pushes each such line once through this home's own `command:` channel, the
# same push and exit-status check main's own pages use (page_captain), so no
# channel is added. The scan is strict: only a registered secondmate's own
# status file counts, the line body must start `CAPTAIN PAGE from` (any state
# word, any key), and only while the key's latest line is still the page (a
# resolved or replaced forward never pages). A home with no `command:` channel (an office
# that forwards further up) does nothing, as before.
#
# STATE/captain-page-relay.ledger (schema line, then `state<TAB>epoch<TAB>mate<TAB>key`
# rows; state is delivered, seeded or failed) dedupes per forwarding home, key and text.
# A missing ledger is the first run: every page already present is recorded
# `seeded` and never relayed, so rollout cannot re-page an old forward. A ledger
# that is unreadable, a symlink or malformed fails closed: nothing is paged and
# one check wake names the file. A `failed` row is retried after
# FM_CAPTAIN_PAGE_RELAY_RETRY_SECS (default 600) and only the first failure wakes.
RELAY_LEDGER_SCHEMA='schema=fm-captain-page-relay.v1'

relay_log() { printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >> "$STATE/captain-hold-page.log" 2>/dev/null || true; }

# 0 when this home pushes through at least one `command:` channel and no `off`.
phone_channel_configured() {
  (
    # shellcheck disable=SC2329 # Called by the sourced wedge-alarm library.
    log() { :; }
    # shellcheck source=bin/fm-wedge-alarm-lib.sh
    . "$SCRIPT_DIR/fm-wedge-alarm-lib.sh" || exit 1
    phone_directives=$(wedge_alarm_configured_channels)
    ! printf '%s\n' "$phone_directives" | grep -Fxq off || exit 1
    printf '%s\n' "$phone_directives" | grep -q '^command:'
  )
}

# Prints `<mate-id><TAB><key><TAB><text>` for each forwarded page still current:
# a line whose body starts `CAPTAIN PAGE from`, under any state word and any key
# (a keyless line reads as key `nokey`).
relay_candidates() {  # <registry>
  local reg=$1 exclude f id line key latest head note text seen
  exclude=$(status_scan_parent_channel_exclude "$STATE")
  for f in "$STATE"/*.status; do
    [ -f "$f" ] && [ ! -L "$f" ] && [ -r "$f" ] || continue
    [ "$f" != "$exclude" ] || continue
    id=${f##*/}; id=${id%.status}
    secondmate_registry_line_for_id "$reg" "$id" || continue
    seen=''
    while IFS= read -r line || [ -n "$line" ]; do
      key=$(_fm_decision_key "$line" '') || continue
      if [ -n "$key" ]; then
        case $'\n'"$seen" in *$'\n'"$key"$'\n'*) continue ;; esac
        seen="$seen$key"$'\n'
        _fm_parent_channel_latest_for_key "$f" "$key" latest
      else
        key=nokey
        _fm_status_untimed "$line" latest
      fi
      _fm_status_head "$latest" head
      note=${latest#"$head":}; note=${note# }
      case "$note" in 'CAPTAIN PAGE from '*) ;; *) continue ;; esac
      case "$note" in *'phone now: '*) text=${note#*'phone now: '} ;; *) text=$note ;; esac
      text=$(printf '%s' "$text" | LC_ALL=C tr '\000-\037\177' ' ' | cut -c1-1000)
      printf '%s\t%s\t%s\n' "$id" "$key" "$text"
    done < <(grep -F 'CAPTAIN PAGE from ' "$f" || true)
  done
}

# Reads the ledger rows (without the schema line) into <out-var>; nonzero when
# the file is not a regular, readable, well-formed ledger.
relay_ledger_read() {  # <path> <out-var>
  local path=$1 head body
  [ -f "$path" ] && [ ! -L "$path" ] && [ -r "$path" ] || return 1
  head=$(head -n 1 "$path") || return 1
  [ "$head" = "$RELAY_LEDGER_SCHEMA" ] || return 1
  body=$(tail -n +2 "$path") || return 1
  if [ -n "$body" ]; then
    printf '%s\n' "$body" | awk -F '\t' '
      !(NF == 4 && $1 ~ /^(delivered|seeded|failed)$/ && $2 ~ /^[0-9]+$/ \
        && $3 ~ /^[A-Za-z0-9._-]+$/ && $4 ~ /^[A-Za-z0-9._-]+$/) { bad = 1 }
      END { exit bad }' || return 1
  fi
  printf -v "$2" '%s' "$body"
}

relay_ledger_write() {  # <path> <rows>
  local tmp
  tmp=$(umask 077; mktemp "$1.XXXXXX") || return 1
  if ! { printf '%s\n' "$RELAY_LEDGER_SCHEMA"; [ -z "$2" ] || printf '%s\n' "$2"; } > "$tmp" \
    || ! mv -f -- "$tmp" "$1"; then
    rm -f -- "$tmp"
    return 1
  fi
}

command_relay_pages() {
  local reg ledger marker rows='' baseline=0 cands mid key text now retry prev prev_state prev_ts
  local new_state rc=0 seeded=0 tab lkey
  [ "$#" -eq 0 ] || { usage >&2; exit 2; }
  reg="$DATA/secondmates.md"
  [ -f "$reg" ] && [ ! -L "$reg" ] || return 0
  phone_channel_configured || return 0
  tab=$(printf '\t')
  retry=${FM_CAPTAIN_PAGE_RELAY_RETRY_SECS:-600}
  case "$retry" in ''|*[!0-9]*) retry=600 ;; esac
  RELAY_LOCK="$STATE/.captain-page-relay.lock"
  fm_lock_try_acquire "$RELAY_LOCK" || return 0
  trap 'fm_lock_release "$RELAY_LOCK"' EXIT
  ledger="$STATE/captain-page-relay.ledger"
  marker="$STATE/.captain-page-relay-corrupt"
  if [ -e "$ledger" ] || [ -L "$ledger" ]; then
    if ! relay_ledger_read "$ledger" rows; then
      relay_log "captain page relay: ledger $ledger is unreadable or malformed; nothing relayed"
      if [ ! -e "$marker" ]; then
        : > "$marker" 2>/dev/null || true
        fm_wake_append check "captain-page-relay:ledger" \
          "check: captain page relay ledger $ledger is unreadable or malformed; forwarded captain pages are NOT being relayed to the phone until it is repaired" || true
      fi
      printf 'actionable: the captain page relay ledger %s is unreadable or malformed; no forwarded page was relayed\n' "$ledger" >&2
      return 1
    fi
    rm -f -- "$marker"
  else
    baseline=1
  fi
  cands=$(relay_candidates "$reg") || fail "cannot read the forwarded captain pages"
  now=$(date +%s)
  while IFS=$tab read -r mid key text; do
    [ -n "$mid" ] || continue
    lkey=$key.$(printf '%s' "$text" | cksum | cut -d ' ' -f 1)
    prev=$(printf '%s\n' "$rows" | awk -F '\t' -v i="$mid" -v k="$lkey" '$3 == i && $4 == k { print $1 "\t" $2; exit }')
    prev_state=${prev%%"$tab"*}; prev_ts=${prev#*"$tab"}
    if [ "$baseline" = 1 ]; then
      rows="${rows:+$rows$'\n'}seeded${tab}${now}${tab}${mid}${tab}${lkey}"
      seeded=$((seeded + 1))
      continue
    fi
    case "$prev_state" in
      delivered|seeded) continue ;;
      failed) [ "$((now - prev_ts))" -ge "$retry" ] || continue ;;
    esac
    if page_captain "Forwarded captain page from $mid: $text" "$key" relay; then
      new_state=delivered
      relay_log "captain page relay: relayed $key from $mid through the command: channel (delivered)"
      printf 'relayed: %s from %s\n' "$key" "$mid"
    else
      new_state=failed
      rc=1
      relay_log "captain page relay: relay of $key from $mid FAILED; the captain has not been reached"
      printf 'actionable: the forwarded captain page %s from %s was not relayed; the captain has not been reached\n' "$key" "$mid" >&2
      if [ "$prev_state" != failed ]; then
        fm_wake_append check "captain-page-relay:$mid:$key" \
          "check: forwarded captain page $key from $mid was NOT relayed to the captain's phone; the captain has not been reached. Check config/wedge-alarm, then run fm-captain-hold.sh relay-pages" || true
      fi
    fi
    rows=$(printf '%s\n' "$rows" | awk -F '\t' -v i="$mid" -v k="$lkey" 'NF && !($3 == i && $4 == k)')
    rows="${rows:+$rows$'\n'}${new_state}${tab}${now}${tab}${mid}${tab}${lkey}"
    if ! relay_ledger_write "$ledger" "$rows"; then
      relay_log "captain page relay: could not record $key from $mid in $ledger; stopping"
      printf 'actionable: the captain page relay ledger %s could not be written\n' "$ledger" >&2
      return 1
    fi
  done <<EOF
$cands
EOF
  if [ "$baseline" = 1 ]; then
    relay_ledger_write "$ledger" "$rows" || { printf 'actionable: the captain page relay ledger %s could not be written\n' "$ledger" >&2; return 1; }
    relay_log "captain page relay: first run, $seeded forwarded page(s) already present were recorded as seeded, not relayed"
  fi
  return "$rc"
}

# Open calls past or near their cutoff, one tab-separated row each:
# <task-id> <cutoff> <near|past> <release-blocking yes|no> <seconds-left> <title>.
# Read-only on a per-wake path, like `defaults-due`: what it cannot read stays quiet.
command_cutoffs_due() {
  local ids id now now_epoch cutoff_epoch left band stamp rb
  [ "$#" -eq 0 ] || { usage >&2; exit 2; }
  [ -d "$CUTOFF_RECORD_DIR" ] || return 0
  command -v tasks-axi >/dev/null 2>&1 || return 0
  now=${FM_CAPTAIN_HOLD_NOW:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}
  now_epoch=$(fm_utc_iso_to_epoch "$now") || return 0
  ids=$(open_captain_task_ids) || return 0
  while IFS= read -r id; do
    [ -n "$id" ] || continue
    read_cutoff_record "$id" || continue
    task_show "$id" || continue
    [ "$(show_field "$TASK_SHOW_OUTPUT" state)" != "done" ] || continue
    stamp=$(body_hold_set_timestamp "$(show_field_value "$TASK_SHOW_OUTPUT" body)")
    [ -n "$stamp" ] && [ "$stamp" = "$CR_HOLD_SET" ] || continue
    cutoff_epoch=$(fm_utc_iso_to_epoch "$CR_CUTOFF") || continue
    left=$(( cutoff_epoch - now_epoch ))
    if [ "$left" -le 0 ]; then band=past
    elif [ "$left" -le "$(fm_cutoff_lead_secs)" ]; then band=near
    else continue
    fi
    rb=no
    [ "$CR_RELEASE_BLOCKING" != 1 ] || rb=yes
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$id" "$CR_CUTOFF" "$band" "$rb" "$left" \
      "$(sanitize_field "$(show_field_value "$TASK_SHOW_OUTPUT" title)")"
  done <<EOF
$ids
EOF
}

# Close <origin-key> on the origin's own status stream with the captain-held
# transfer line `complete` writes, when this hold carries a call still open there.
# A missing or unreadable stream, a closed key or an external wait appends nothing.
# The hold is already durable, so an append failure is only reported.
transfer_origin_key() {  # <origin> <origin-key> <hold-task-id> <cause>
  local origin=$1 key=$2 id=$3 cause=$4 status_file rc=0
  # An external cause is a declared wait, not a captain call, so the origin key is not transferred.
  [ -n "$key" ] && [ "$cause" != external ] || return 0
  status_file="$STATE/$origin.status"
  [ -f "$status_file" ] || return 0
  status_open_decisions "$status_file" 2>/dev/null \
    | awk -F'\t' -v k="$key" '$1 == k { f = 1 } END { exit !f }' || return 0
  fm_wake_status_append_self_announced "$STATE" "$status_file" \
    "captain-held [key=$key]: tracked by $id" || rc=$?
  [ "$rc" -ne 2 ] \
    || printf 'actionable: could not append the captain-held transfer for %s/%s to %s; append it with the self-announced status append, or answer the call\n' \
      "$origin" "$key" "$status_file" >&2
  return 0
}

command_hold() {
  local id=${1:-} title='' reason='' repo='' origin='' until='' show state existing_title body='' hold_kind hold_set occurrence
  local cause=decision parent_verb origin_key='' existing_hold_kind='' existing_held='' preserve_hold_set=0 stored_reason original_body='' hold_status=0
  local external_marker clear_default=0 standing=0 probed='' probe_unsafe='' approval=0 asks_action=0
  [ "$#" -ge 1 ] || { usage >&2; exit 2; }
  shift
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --title) shift; title=${1:-} ;;
      --reason) shift; reason=${1:-} ;;
      --repo) shift; repo=${1:-} ;;
      --origin) shift; origin=${1:-} ;;
      --origin-key) shift; origin_key=${1:-} ;;
      --until) shift; until=${1:-} ;;
      --standing) standing=1 ;;
      --cause) shift; cause=${1:-} ;;
      --probed) shift; probed=${1:-} ;;
      --probe-unsafe) shift; probe_unsafe=${1:-} ;;
      --approval) approval=1 ;;
      --recommend) shift; DEFAULT_RECOMMEND=${1:-} ;;
      --default-by) shift; DEFAULT_BY=${1:-} ;;
      --class) shift; DEFAULT_CLASS=${1:-} ;;
      --cutoff) shift; CUTOFF=${1:-} ;;
      --release-blocking) RELEASE_BLOCKING=1 ;;
      --touches) shift; [ -n "${1:-}" ] || fail "--touches needs a path"; DEFAULT_TOUCHES+=("$1") ;;
      *) usage >&2; exit 2 ;;
    esac
    shift
  done
  validate_slug task-id "$id"
  [ "$standing" = 0 ] || [ -n "$until" ] || fail "--standing needs --until: a standing item keeps its date gate"
  # status_line_cause owns the vocabulary; a value it cannot read back is unknown.
  [ "$(status_line_cause "needs-decision [cause=$cause]:")" = "$cause" ] \
    || fail "--cause must be one of policy, credential, sudo, tool, decision, physical, external: $cause"
  [ -n "$reason" ] || fail "reason must not be empty"
  ! fm_probe_text_asks_action "$reason" || asks_action=1
  fm_probe_gate "$cause" "$asks_action" "$probed" "$probe_unsafe" "$approval" || exit 2
  reason="$reason$(fm_probe_suffix "$probed" "$probe_unsafe")"
  require_decision_shape "$cause" "$reason" "$until" "$DEFAULT_RECOMMEND"
  if [ -n "$CUTOFF" ]; then
    CUTOFF=$(normalize_cutoff "$CUTOFF") || fail "--cutoff must be a UTC ISO 8601 time ending in Z (YYYY-MM-DDTHH:MM[:SS]Z): $CUTOFF"
    [ "$cause" != external ] || fail "--cutoff needs a call the captain owes; --cause external waits on another home"
    [ -z "$DEFAULT_BY" ] || fail "--cutoff cannot be combined with --default-by: a call with a cutoff keeps no default answer"
    [ -z "$until" ] || fail "--cutoff cannot be combined with --until: a deferral is not a decision cutoff"
    reason="$reason (decision cutoff UTC: $CUTOFF)"
  elif [ "$RELEASE_BLOCKING" = 1 ] && [ "$cause" = policy ]; then
    fail "a release-blocking policy call needs --cutoff <UTC>: compute it back from the dependent's latest safe start"
  fi
  # bin/fm-hold-reason-lib.sh owns the storage constraint and reversible encoding.
  stored_reason=$(fm_hold_reason_encode "$reason") || fail "could not encode the hold reason"
  if [ -n "$origin" ]; then
    validate_slug origin-id "$origin"
  fi
  [ -z "$origin_key" ] || validate_slug origin-key "$origin_key"
  if [ -n "$until" ]; then
    case "$until" in
      [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) : ;;
      *) fail "--until must be a YYYY-MM-DD date: $until" ;;
    esac
  fi
  hold_set=${FM_CAPTAIN_HOLD_NOW:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}
  case "$hold_set" in
    [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z) : ;;
    *) fail "FM_CAPTAIN_HOLD_NOW must be a UTC YYYY-MM-DDTHH:MM:SSZ timestamp" ;;
  esac
  # Refused before any write, so a refused default leaves the backlog untouched.
  validate_default_request "$cause" "$hold_set" "$until"
  [ -z "$CUTOFF" ] || [[ "$CUTOFF" > "$hold_set" ]] \
    || fail "--cutoff must be later than the hold time so the captain can still answer: $CUTOFF"
  acquire_task_control_lock "$id"
  require_tasks_axi
  if task_show "$id"; then
    show=$TASK_SHOW_OUTPUT
    state=$(show_field "$show" state)
    if [ "$state" = "done" ]; then
      case "$id" in
        *-admit-*-*)
          fail "task $id is already closed; re-raise an admission call as <task-id>-admit-<pr-number>-<class> with the first unused suffix from -2 up to -9: bin/fm-pr-merge.sh reads those names"
          ;;
      esac
      fail "task $id is already closed; a new captain call needs its own task"
    fi
    existing_hold_kind=$(show_field_value "$show" hold_kind)
    existing_held=$(show_field_value "$show" held)
    if [ "$existing_hold_kind" = captain ] && [ "$existing_held" = yes ]; then
      preserve_hold_set=1
      # An open parent decision for this occurrence would never close under a standing marker.
      if [ "$standing" = 1 ] \
        && [ ! -e "$(standing_path "$id" "$(( $(resolution_record_count "$(show_field "$show" body)") + 1 ))")" ]; then
        fail "active call $id already published a parent decision; answer it before holding it --standing"
      fi
      # An active call keeps the default it published; only an identical repeat
      # passes. A deferral (--until) is the captain's answer: it drops the
      # default unless it brings a fresh one, which replaces it.
      if read_default_record "$id" \
        && [ "$DR_HOLD_SET" = "$(body_hold_set_timestamp "$(show_field_value "$show" body)")" ]; then
        if [ -n "$until" ]; then
          [ -n "$DEFAULT_BY" ] || clear_default=1
        elif [ -n "$DEFAULT_BY" ] && { [ "$DR_BY" != "$DEFAULT_BY" ] || [ "$DR_CLASS" != "$DEFAULT_CLASS" ] \
          || [ "$DR_RECOMMEND" != "$DEFAULT_RECOMMEND" ]; }; then
          fail "active call $id already carries a different deadline default; resolve it before publishing a new one"
        fi
      fi
    fi
    if [ -n "$title" ]; then
      existing_title=$(show_field_value "$show" title)
      [ "$existing_title" = "$title" ] || fail "existing task $id has a different title"
    fi
  else
    [ -n "$title" ] || fail "--title is required to create task $id"
    validate_one_line title "$title"
    if [ -z "$repo" ] && [ -n "$origin" ] && [ -f "$STATE/$origin.meta" ]; then
      repo=$(meta_value "$STATE/$origin.meta" project)
      repo=${repo%/}
      repo=${repo##*/}
    fi
    [ -n "$repo" ] || repo=firstmate
    validate_one_line repo "$repo"
    [ -z "$origin" ] || body=$(printf 'Origin: %s' "$origin")
    # tasks-axi add never passes --due. Beads due.required would refuse this
    # create, and captain holds have no due semantics, so waive it for this
    # call only. --kind captain stays metadata; Beads native type is task.
    if [ -n "$body" ]; then
      BD_DUE_REQUIRED=false tasks_axi add "$id" "$title" --kind captain --repo "$repo" --body "$body" >/dev/null \
        || fail "could not create task $id"
    else
      BD_DUE_REQUIRED=false tasks_axi add "$id" "$title" --kind captain --repo "$repo" >/dev/null \
        || fail "could not create task $id"
    fi
  fi
  # A repeated hold may ask a different question even if it keeps its timestamp.
  rm -f -- "$DATA/$id/hold-pr-policy.json"
  # Publish the timestamp before the captain-hold annotation. A concurrent
  # snapshot may see the harmless stamp by itself, but can never see a newly
  # held task without the timestamp that defines this hold lifecycle's age.
  # Resolve the origin identity before stamping or holding. A lookup failure
  # leaves an existing task untouched, but a missing row was already created.
  if [ -n "$origin" ]; then
    origin=$(task_identity "$origin") || exit $?
  fi
  task_show_or_fail "$id" "task $id disappeared before recording its hold-set stamp"
  original_body=$(show_field "$show" body)
  write_hold_set_stamp "$id" "$(show_field "$show" body)" "$hold_set" "$preserve_hold_set"
  task_show_or_fail "$id" "task $id disappeared while recording its hold-set stamp"
  [ -n "$(body_hold_set_timestamp "$(show_field_value "$show" body)")" ] \
    || fail "task $id did not retain its hold-set stamp"
  if [ -n "$until" ]; then
    tasks_axi hold "$id" --reason "$stored_reason" --kind captain --until "$until" >/dev/null \
      || hold_status=$?
  else
    tasks_axi hold "$id" --reason "$stored_reason" --kind captain >/dev/null \
      || hold_status=$?
  fi
  if [ "$hold_status" -ne 0 ]; then
    # Restore the body without resolving its old origin again. The new origin
    # is still unpublished even if this best-effort restoration fails.
    restore_hold_body "$id" "$original_body" || true
    fail "could not hold task $id for the captain"
  fi
  task_show "$id" || fail "task $id disappeared while holding it"
  show=$TASK_SHOW_OUTPUT
  hold_kind=$(show_field_value "$show" hold_kind)
  [ "$hold_kind" = captain ] || fail "task $id did not retain its captain hold"
  [ -n "$(body_hold_set_timestamp "$(show_field_value "$show" body)")" ] \
    || fail "task $id lost its hold-set stamp while being held"
  occurrence=$(( $(resolution_record_count "$(show_field "$show" body)") + 1 ))
  external_marker=$(external_path "$(show_field_value "$show" id)" "$occurrence")
  if [ "$cause" = external ]; then
    { mkdir -p "$(dirname "$external_marker")" && : > "$external_marker"; } \
      || fail "could not record the external marker for $id"
  else
    rm -f -- "$external_marker"
  fi
  if [ -n "$origin_key" ]; then
    { mkdir -p "$(dirname "$(origin_key_path "$id" "$occurrence")")" \
      && printf '%s\n' "$origin_key" > "$(origin_key_path "$id" "$occurrence")"; } \
      || fail "could not record the origin key for $id"
  else
    origin_key=$(cat "$(origin_key_path "$id" "$occurrence")" 2>/dev/null || true)
  fi
  if [ "$standing" = 1 ]; then
    { mkdir -p "$(dirname "$(standing_path "$id" "$occurrence")")" \
      && : > "$(standing_path "$id" "$occurrence")"; } \
      || fail "could not record the standing marker for $id"
  else
    rm -f -- "$(standing_path "$id" "$occurrence")"
  fi
  if [ -n "$DEFAULT_BY" ]; then
    write_default_record "$id" "$(body_hold_set_timestamp "$(show_field_value "$show" body)")" \
      || fail "could not record the deadline default for $id"
    reason="$reason (deadline default, not the captain: if unanswered by $DEFAULT_BY, Firstmate may proceed on its recommendation: $DEFAULT_RECOMMEND)"
  elif [ "$clear_default" = 1 ]; then
    if ! { printf '%s default cleared: captain deferred to %s task=%s hold=%s\n' "$hold_set" "$until" "$id" "$DR_HOLD_SET" >> "$DEFAULT_LOG" \
      && rm -f -- "$(default_record_path "$id")"; }; then
      fail "could not clear the deadline default for $id"
    fi
    reason="$reason (default cleared: captain deferred to $until)"
  fi
  # An external-cause hold waits on another home, not on the captain, so it goes
  # out as a declared wait and never becomes a captain-facing needs-decision.
  parent_verb=needs-decision
  if [ "$cause" = external ]; then
    parent_verb=paused
    close_open_hold_decision "$id" "$occurrence"
  fi
  if [ -n "$CUTOFF" ]; then
    local cutoff_stamp cutoff_repeat=0
    cutoff_stamp=$(body_hold_set_timestamp "$(show_field_value "$show" body)")
    if read_cutoff_record "$id" && [ "$CR_HOLD_SET" = "$cutoff_stamp" ] && [ "$CR_CUTOFF" = "$CUTOFF" ] \
      && [ "$CR_OCCURRENCE" = "$occurrence" ]; then
      cutoff_repeat=1
    fi
    write_cutoff_record "$id" "$cutoff_stamp" "$occurrence" \
      || fail "could not record the decision cutoff for $id"
  elif [ -e "$(cutoff_record_path "$id")" ]; then
    if [ -e "$CUTOFF_RECORD_DIR/$id.$occurrence.page-failed" ]; then
      fm_parent_channel_report "$FM_HOME" "$STATE" \
        "resolved [key=captain-hold-$id-$occurrence-page]: call $id was re-held without a decision cutoff; no page is owed" \
        "captain-hold-$id-$occurrence-page" || true
    fi
    rm -f -- "$(cutoff_record_path "$id")" "$CUTOFF_RECORD_DIR/$id".*.page-failed \
      || fail "could not clear the decision cutoff for $id"
  fi
  publish_parent_hold "$id" "$occurrence" "$parent_verb" "$reason" "$cause" "$until" "$origin_key"
  if [ -n "$origin" ]; then
    write_hold_origin "$id" "$(show_field "$show" body)" "$origin" || exit $?
    transfer_origin_key "$origin" "$origin_key" "$id" "$cause"
  fi
  # Page at filing (not on an identical repeat); a failed page is published at once.
  if [ -n "$CUTOFF" ] && [ "$cutoff_repeat" = 0 ]; then
    page_cutoff_call "$id" "$occurrence" "$CUTOFF" "$id" >&2 || true
  fi
  printf '%s\n' "$id"
}

# Record a resolution block beneath any leading active hold-set stamp,
# preserving the previous body below it and archiving the pristine original.
# Successful closure removes the stamp to restore resolution-first ordering.
write_resolution_record() {  # <task-id> <mode> <shown-body>
  local id=$1 mode=$2 body=$3 new_body tmp hold_set
  new_body=$(resolution_block "$mode")
  body=$(decode_shown_value "$body") \
    || fail "could not decode the existing body for $id"
  hold_set=$(body_hold_set_timestamp "$body")
  if [ -n "$hold_set" ]; then
    body=${body#"Captain hold set: $hold_set"}
    case "$body" in
      $'\n\n'*) body=${body#$'\n\n'} ;;
      $'\n'*) body=${body#$'\n'} ;;
    esac
    new_body=$(printf 'Captain hold set: %s\n\n%s' "$hold_set" "$new_body")
  fi
  if [ -n "$body" ]; then
    new_body=$(printf '%s\n\n%s' "$new_body" "$body")
  fi
  tmp=$(umask 077; mktemp "${TMPDIR:-/tmp}/fm-captain-hold-body.XXXXXX") \
    || fail "cannot stage the resolution record"
  if ! printf '%s\n' "$new_body" > "$tmp"; then
    rm -f -- "$tmp"
    fail "cannot stage the resolution record for $id"
  fi
  if ! tasks_axi update "$id" --body-file "$tmp" --archive-body >/dev/null; then
    rm -f -- "$tmp"
    fail "could not record the captain decision on $id"
  fi
  rm -f -- "$tmp"
}

report_retained_artifact_failure() {  # <task-id> <marker-path>
  printf 'fm-captain-hold: cannot apply the artifact recorded for %s in %s: %s\n' \
    "$1" "$2" "${FM_BACKLOG_TRANSITION_ERROR:-no reason reported}" >&2
}

apply_pending_retained_artifact() {  # <task-id>
  local id=$1 marker label
  local -a args=()
  RETAINED_CLOSE_ARGS=()
  marker=$(fm_backlog_close_marker_path "$STATE" "$id") || return 1
  [ -e "$marker" ] || [ -L "$marker" ] || return 0
  fm_backlog_close_marker_validate "$marker" "$DATA" "$id" "$STATE" \
    || { report_retained_artifact_failure "$id" "$marker"; return 1; }
  [ "$FM_BACKLOG_CLOSE_VALIDATED_MODE" = retain ] || return 0
  args=("${FM_BACKLOG_CLOSE_VALIDATED_ARGS[@]+"${FM_BACKLOG_CLOSE_VALIDATED_ARGS[@]}"}")
  case "${args[0]-}" in
    --pr|--report)
      if [ "${args[0]}" = --pr ] && label=$(fm_backlog_pr_note_label "${args[1]-}"); then
        RETAINED_CLOSE_ARGS=(--note "$label ${args[1]}")
        return 0
      fi
      fm_backlog_row_artifact_supported "$id" ${args[@]+"${args[@]}"} || return 0
      fm_backlog_mutate "$DATA" update "$id" ${args[@]+"${args[@]}"} \
        || { report_retained_artifact_failure "$id" "$marker"; return 1; }
      ;;
  esac
}

# A captain hold is released only in an attended session. The away daemon flag
# (state/.afk, bin/fm-wake-lib.sh fm_afk_mode) and the posture record
# (state/.afk-contract, bin/fm-afk-contract.sh mode) are both read: either one
# reading away refuses, a quiet record is a present captain, and no record is
# attended. The check runs before any write, so a refusal leaves the hold and
# the body untouched.
RELEASE_AWAY_REASON='the away-posture record exists, and a captain hold is released only by the captain in an attended session; retry --release after the return archives the record'
release_attended() {
  if [ -e "$STATE/.afk" ] && [ "$(fm_afk_mode "$STATE")" = away ]; then
    return 1
  fi
  ! fm_afk_contract_away_present "$STATE"
}

close_answered() {  # <task-id> <release-0-or-1>
  if [ "$2" = 1 ]; then
    tasks_axi unhold "$1" >/dev/null
  else
    apply_pending_retained_artifact "$1" || return 1
    tasks_axi "done" "$1" "${RETAINED_CLOSE_ARGS[@]+"${RETAINED_CLOSE_ARGS[@]}"}" >/dev/null
  fi
}

remove_interrupted_answer_stamp() {  # <task-id>
  local id=$1 show body existing tmp
  task_show_or_fail "$id" "task $id disappeared after closing"
  body=$(decode_shown_value "$(show_field "$show" body)") \
    || fail "could not decode the closed body for $id"
  existing=$(body_hold_set_timestamp "$body")
  [ -n "$existing" ] || return 0
  body=${body#"Captain hold set: $existing"}
  case "$body" in
    $'\n\n'*) body=${body#$'\n\n'} ;;
    $'\n'*) body=${body#$'\n'} ;;
  esac
  tmp=$(umask 077; mktemp "${TMPDIR:-/tmp}/fm-captain-hold-normalize.XXXXXX") \
    || fail "cannot stage the closed body for $id"
  if ! printf '%s\n' "$body" > "$tmp" \
    || ! tasks_axi update "$id" --body-file "$tmp" >/dev/null; then
    rm -f -- "$tmp"
    fail "could not restore the resolution record ordering for $id"
  fi
  rm -f -- "$tmp"
}

# Resolves `answer --deadline-default`: in dry-run it logs what it would have
# answered and returns 3 (nothing answered); live it stages the owner-generated
# words in DEADLINE_DECISION_FILE. The captain never supplies these words.
DEADLINE_DECISION_FILE=
prepare_deadline_default() {  # <task-id>
  local id=$1 show now mode words stamp
  require_tasks_axi
  task_show "$id" || fail "captain-held task $id is absent from this home's configured backlog (data directory $DATA)"
  show=$TASK_SHOW_OUTPUT
  now=${FM_CAPTAIN_HOLD_NOW:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}
  # A call that is no longer open reaches the answer guard instead, which
  # replays this default's own record and refuses anything the captain said.
  if [ "$(show_field "$show" state)" = "done" ]; then
    read_default_record "$id" && [ "$(default_mode)" = live ] \
      || fail "task $id has no deadline default due: it is already closed"
  else
    deadline_default_due "$show" "$id" "$now" \
      || fail "task $id has no deadline default due: it is answered, deferred, has no default for this hold, or its deadline has not passed"
  fi
  words="No captain answer arrived by $DR_BY, so Firstmate proceeded on its recommendation: $DR_RECOMMEND. These are not the captain's words (deadline default, class $DR_CLASS)."
  mode=$(default_mode)
  if [ "$mode" != live ]; then
    stamp=$DR_HOLD_SET
    if ! default_logged "$id" "$stamp" "$DR_BY"; then
      mkdir -p "$STATE"
      printf '%s dry-run would-answer %s class=%s recommend=%s\n' \
        "$now" "$(default_log_key "$id" "$stamp" "$DR_BY")" "$DR_CLASS" "$(sanitize_field "$DR_RECOMMEND")" >> "$DEFAULT_LOG" \
        || fail "cannot write the dry-run log at $DEFAULT_LOG"
    fi
    printf 'dry-run: would answer %s with the recommendation "%s" (deadline %s, class %s); nothing was answered. Set live in config/captain-hold-defaults to apply it.\n' \
      "$id" "$(sanitize_field "$DR_RECOMMEND")" "$DR_BY" "$DR_CLASS"
    return 3
  fi
  DEADLINE_DECISION_FILE=$(umask 077; mktemp "${TMPDIR:-/tmp}/fm-captain-hold-default.XXXXXX") \
    || fail "cannot stage the deadline default"
  printf '%s\n' "$words" > "$DEADLINE_DECISION_FILE" || fail "cannot stage the deadline default"
}

# Every phase id must be an open (not Done) item in this home's backlog.
verify_phases_filed() {  # <released-task-id> <comma-separated ids>
  local released=$1 phase ids
  IFS=, read -ra ids <<< "$2"
  for phase in "${ids[@]}"; do
    validate_slug phase-id "$phase"
    [ "$phase" != "$released" ] || fail "task $released cannot be its own remaining phase"
    task_show "$phase" || fail "task $released is not released: phase $phase is not in this home's backlog; file it first"
    [ "$(show_field "$TASK_SHOW_OUTPUT" state)" != "done" ] \
      || fail "task $released is not released: phase $phase is already Done, so it is not a remaining phase; file the open phase"
  done
}

# The ids the newest resolution record names with `Phases: filed <ids>`; empty
# for a record with none, with `Phases: none`, or with no record. Reads only that
# structured line, never the decision prose.
recorded_filed_phases() {  # <shown-task-body>
  decode_shown_value "$1" | awk '
    /^Resolution recorded by fm-(captain|decision)-hold\.$/ { if (seen) exit; seen = 1; next }
    seen && /^Phases: filed / { sub(/^Phases: filed /, ""); print; exit }
  '
}

# A decision that declares its own post-merge step (an explicit key line, not
# prose understood by a model) cannot be released as having no phases.
decision_declares_post_merge_step() {  # <decision-text>
  printf '%s\n' "$1" | grep -Eiq '^[[:space:]]*post-merge step[[:space:]]*:[[:space:]]*[^[:space:]]'
}

# Reads one row into TASK_SHOW_OUTPUT; returns 1 only when the row is genuinely
# absent and exits 2 on any other read failure.
phases_row_read() {  # <id>
  local data
  case "$1" in
    ''|*[!A-Za-z0-9._-]*) printf 'fm-captain-hold: recorded id is not a privacy-safe slug: %s\n' "$1" >&2; exit 2 ;;
  esac
  task_show "$1" && return 0
  data=$(fm_backlog_data_absolute "$DATA") \
    || { printf 'fm-captain-hold: data directory cannot be resolved: %s\n' "$DATA" >&2; exit 2; }
  if ! fm_backlog_row_probe "$data" "$1" && [ "$FM_BACKLOG_ROW_RESULT" = not_found ]; then
    return 1
  fi
  printf 'fm-captain-hold: task %s could not be read%s\n' "$1" "${FM_BACKLOG_ROW_ERROR:+: $FM_BACKLOG_ROW_ERROR}" >&2
  exit 2
}

command_phases_open() {  # <task-id>
  local id=${1:-} phases phase ids missing=''
  [ "$#" -eq 1 ] || { usage >&2; exit 2; }
  phases_row_read "$id" || return 0
  phases=$(recorded_filed_phases "$(show_field "$TASK_SHOW_OUTPUT" body)") || exit 2
  [ -n "$phases" ] || return 0
  IFS=, read -ra ids <<< "$phases"
  for phase in "${ids[@]}"; do
    phases_row_read "$phase" || missing="${missing:+$missing,}$phase"
  done
  [ -z "$missing" ] && return 0
  printf '%s\n' "$missing"
  return 1
}

command_answer() {
  local id=${1:-} decision_file='' release=0 deadline_default=0 phases_filed='' no_phases=0 show state hold_kind body outcome recorded_mode occurrence prep_rc=0
  [ "$#" -ge 1 ] || { usage >&2; exit 2; }
  shift
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --decision-file) shift; decision_file=${1:-} ;;
      --release) release=1 ;;
      --phases-filed) shift; phases_filed=${1:-}; [ -n "$phases_filed" ] || fail "--phases-filed needs at least one backlog item id" ;;
      --no-phases) no_phases=1 ;;
      --deadline-default) deadline_default=1 ;;
      *) usage >&2; exit 2 ;;
    esac
    shift
  done
  validate_slug task-id "$id"
  if [ "$release" = 1 ]; then
    { [ -n "$phases_filed" ] && [ "$no_phases" = 1 ]; } \
      && fail "--release takes --phases-filed or --no-phases, not both"
    [ -n "$phases_filed" ] || [ "$no_phases" = 1 ] \
      || fail "task $id is not released: --release needs --phases-filed <id>[,<id>...] naming a filed open backlog item for every remaining phase of the approved plan (the go-live step included), or --no-phases when the plan has none"
  else
    [ -z "$phases_filed" ] && [ "$no_phases" = 0 ] || fail "--phases-filed and --no-phases belong to --release"
  fi
  if [ "$deadline_default" = 1 ]; then
    # The owner chooses the words and the close, so no caller can supply them.
    [ -z "$decision_file" ] && [ "$release" = 0 ] \
      || fail "--deadline-default takes no --decision-file or --release"
    prepare_deadline_default "$id" || prep_rc=$?
    [ "$prep_rc" -ne 3 ] || return 0
    [ "$prep_rc" -eq 0 ] || exit "$prep_rc"
    DEADLINE_DEFAULT=1
    decision_file=$DEADLINE_DECISION_FILE
  fi
  if [ "$release" = 1 ] && ! release_attended; then
    fail "task $id stays held: $RELEASE_AWAY_REASON"
  fi
  load_decision "$decision_file"
  [ -z "$DEADLINE_DECISION_FILE" ] || rm -f -- "$DEADLINE_DECISION_FILE"
  if [ "$no_phases" = 1 ] && decision_declares_post_merge_step "$DECISION_TEXT"; then
    fail "task $id is not released: the decision declares a post-merge step, so --no-phases is refused; file that step as an open backlog item and pass --phases-filed <id>"
  fi
  acquire_task_control_lock "$id"
  if [ "$release" = 1 ]; then
    fm_afk_contract_lock_hold "$STATE" || fail "task $id stays held: the away-posture record is locked"
    release_attended || fail "task $id stays held: $RELEASE_AWAY_REASON"
  fi
  require_tasks_axi
  task_show "$id" || fail "captain-held task $id is absent from this home's configured backlog (data directory $DATA)"
  show=$TASK_SHOW_OUTPUT
  state=$(show_field "$show" state)
  hold_kind=$(show_field_value "$show" hold_kind)
  body=$(show_field "$show" body)
  if [ "$release" = 1 ]; then outcome=released
  elif [ "$DEADLINE_DEFAULT" = 1 ]; then outcome="deadline-default"
  else outcome=answered; fi
  # A captain answer may have landed between the due check and this lock; the
  # default then yields, and the answer guard below refuses to overwrite it.
  if [ "$DEADLINE_DEFAULT" = 1 ] && [ "$state" != "done" ]; then
    deadline_default_due "$show" "$id" "${FM_CAPTAIN_HOLD_NOW:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}" \
      || fail "task $id has no deadline default due any more: it was answered, deferred or re-held"
  fi
  # The occurrence the parent line names: the record about to be written is
  # one past those already in the body, and a retry names the newest one.
  occurrence=$(( $(resolution_record_count "$body") + 1 ))

  if [ "$state" = "done" ]; then
    if body_has_resolution_record "$body"; then
      recorded_mode=$(recorded_resolution_mode "$body" || true)
      # A captain answer that arrives after a deadline default supersedes it:
      # recorded on top, labelled as the captain's, naming the default it replaces.
      if [ "$recorded_mode" = deadline-default ] && [ "$DEADLINE_DEFAULT" != 1 ] \
        && [ "$(recorded_decision_digest "$body" || true)" != "$DECISION_DIGEST" ]; then
        [ "$release" = 0 ] || fail "task $id is already closed; --release cannot reopen it"
        [ "$hold_kind" = captain ] || fail "task $id was never held for the captain; nothing to record an answer on"
        SUPERSEDES_DEFAULT=1
        write_resolution_record "$id" repaired "$body"
        remove_interrupted_answer_stamp "$id"
        task_show "$id" || fail "task $id disappeared while recording the answer"
        [ "$(show_field "$TASK_SHOW_OUTPUT" state)" = "done" ] || fail "recording the answer reopened closed task $id"
        publish_parent_resolution_then_retire "$id" "$occurrence" "answered by the captain (supersedes the deadline default)"
        printf 'superseded: %s\n' "$id"
        return 0
      fi
      # An exact compatible retry is an idempotent no-op; drift is rejected.
      [ "$(recorded_decision_digest "$body" || true)" = "$DECISION_DIGEST" ] \
        || fail "captain-held task $id records a different captain decision"
      closed_answer_replay_mode_compatible "$recorded_mode" "$body" \
        || fail "task $id records this resolution with mode ${recorded_mode:-unknown}; it is not a captain-answer replay"
      [ "$release" = 0 ] \
        || fail "task $id records this answer with mode ${recorded_mode:-unknown}; --release cannot reopen a closed task"
      remove_interrupted_answer_stamp "$id"
      if [ "$recorded_mode" = repaired ]; then
        publish_parent_resolution_then_retire "$id" $((occurrence - 1)) "answered (repaired)"
      else
        publish_parent_resolution_then_retire "$id" $((occurrence - 1)) answered
      fi
      if [ "$DEADLINE_DEFAULT" = 1 ]; then printf 'deadline-default: %s\n' "$id"; else printf 'answered: %s\n' "$id"; fi
      return 0
    fi
    [ "$release" = 0 ] || fail "task $id is already closed; --release cannot reopen it"
    [ "$DEADLINE_DEFAULT" != 1 ] || fail "task $id was closed without a recorded default; a deadline default never repairs a closed call"
    # Closed outside this script: record the captain's answer retroactively.
    # tasks-axi keeps hold_kind through a close, so it is the surviving proof
    # this really was the captain's item rather than ordinary finished work.
    [ "$hold_kind" = captain ] \
      || fail "task $id was never held for the captain; nothing to record an answer on"
    write_resolution_record "$id" repaired "$body"
    remove_interrupted_answer_stamp "$id"
    task_show "$id" || fail "task $id disappeared while recording the answer"
    show=$TASK_SHOW_OUTPUT
    [ "$(show_field "$show" state)" = "done" ] || fail "recording the answer reopened closed task $id"
    body_has_resolution_record "$(show_field "$show" body)" \
      || fail "captain-held task $id did not retain its durable resolution record"
    publish_parent_resolution_then_retire "$id" "$occurrence" "answered (repaired)"
    printf 'repaired: %s\n' "$id"
    return 0
  fi

  if [ "$hold_kind" = captain ]; then
    # Actively the captain's item (a date-expired hold keeps its annotations
    # and stays answerable). A matching record means an interrupted close to
    # finish; a different digest is a NEW answer on a re-held task and gets
    # its own record on top. Either way the close mode is the caller's flag,
    # checked against an interrupted close's recorded mode so a retry cannot
    # silently flip a release into a close.
    if body_has_resolution_record "$body" \
      && [ "$(recorded_decision_digest "$body" || true)" = "$DECISION_DIGEST" ]; then
      recorded_mode=$(recorded_resolution_mode "$body" || true)
      case "$recorded_mode" in
        released) [ "$release" = 1 ] || fail "task $id records this answer as a release; retry with --release" ;;
        answered|routed) [ "$release" = 0 ] || fail "task $id records this answer as a close; retry without --release" ;;
        deadline-default)
          [ "$DEADLINE_DEFAULT" = 1 ] || fail "task $id records this text as a deadline default, which is not the captain's answer; record the captain's words instead"
          ;;
        *) fail "task $id records this resolution with mode ${recorded_mode:-unknown}; it is not a captain-answer replay" ;;
      esac
      if ! close_answered "$id" "$release"; then
        fail "could not close answered captain-held task $id"
      fi
      remove_interrupted_answer_stamp "$id"
      publish_parent_resolution_then_retire "$id" $((occurrence - 1)) "$outcome"
      printf '%s: %s\n' "$outcome" "$id"
      return 0
    fi
    if [ "$release" = 1 ]; then
      if [ "$no_phases" = 1 ]; then PHASES_RECORD=none; else
        verify_phases_filed "$id" "$phases_filed"
        PHASES_RECORD="filed $phases_filed"
      fi
    fi
    write_resolution_record "$id" "$outcome" "$body"
    if ! close_answered "$id" "$release"; then
      fail "could not close answered captain-held task $id"
    fi
    remove_interrupted_answer_stamp "$id"
    task_show "$id" || fail "task $id disappeared after closing"
    show=$TASK_SHOW_OUTPUT
    body_has_resolution_record "$(show_field "$show" body)" \
      || fail "captain-held task $id did not retain its durable resolution record"
    publish_parent_resolution_then_retire "$id" "$occurrence" "$outcome"
    printf '%s: %s\n' "$outcome" "$id"
    return 0
  fi

  # Not held and not closed: only an already-recorded release replays cleanly.
  if body_has_resolution_record "$body"; then
    recorded_mode=$(recorded_resolution_mode "$body" || true)
    [ "$(recorded_decision_digest "$body" || true)" = "$DECISION_DIGEST" ] \
      || fail "task $id records a different captain decision with mode ${recorded_mode:-unknown}"
    [ "$recorded_mode" = released ] && [ "$release" = 1 ] \
      || fail "task $id records this answer with mode ${recorded_mode:-unknown}; replay requires matching --release"
    remove_interrupted_answer_stamp "$id"
    publish_parent_resolution_then_retire "$id" $((occurrence - 1)) released
    printf 'released: %s\n' "$id"
    return 0
  fi
  fail "task $id is not held for the captain; hold it first or name the right task"
}

# --- the one keyed-answer intake, and the source bindings that feed it --------

BINDING_DIR="$STATE/decision-bindings"
BINDING_SCHEMA=fm-decision-binding.v1

validate_source_id() {  # <source-id>
  validate_slug source-id "$1"
  [ "${#1}" -le 64 ] || fail "source-id must be at most 64 characters: $1"
}

binding_path() { printf '%s/%s.origin\n' "$BINDING_DIR" "$1"; }

# The stored binding value, or empty when the source is unbound. An unreadable
# or wrong-schema record is a hard error rather than a silent "unbound":
# feeding nothing is the safe direction only when it is a deliberate choice,
# never when it is a corrupted record.
read_binding() {  # <source-id>
  local path origin schema
  path=$(binding_path "$1")
  [ -e "$path" ] || return 0
  [ -f "$path" ] && [ ! -L "$path" ] || fail "decision binding is unsafe: $path"
  schema=$(sed -n 's/^schema=//p' "$path" | head -1)
  [ "$schema" = "$BINDING_SCHEMA" ] || fail "decision binding has an incompatible schema: $path"
  origin=$(sed -n 's/^origin=//p' "$path" | head -1)
  if [ "$origin" != "$BINDING_ANY" ]; then
    case "$origin" in
      ''|*[!A-Za-z0-9._-]*) fail "decision binding has an invalid origin id: $path" ;;
    esac
  fi
  printf '%s\n' "$origin"
}

command_bind() {
  local source=${1:-} origin=${2:-} dest tmp
  [ "$#" -ge 1 ] && [ "$#" -le 2 ] || { usage >&2; exit 2; }
  validate_source_id "$source"
  if [ -z "$origin" ] || [ "$origin" = --any-origin ]; then
    origin=$BINDING_ANY
  else
    validate_slug legacy-origin "$origin"
  fi
  (umask 077; mkdir -p "$BINDING_DIR") || fail "cannot create $BINDING_DIR"
  [ -d "$BINDING_DIR" ] && [ ! -L "$BINDING_DIR" ] || fail "decision binding dir is unsafe: $BINDING_DIR"
  dest=$(binding_path "$source")
  tmp=$(umask 077; mktemp "$BINDING_DIR/.origin.XXXXXX") || fail "cannot stage the decision binding"
  if ! { printf 'schema=%s\norigin=%s\n' "$BINDING_SCHEMA" "$origin" > "$tmp" \
    && chmod 0600 "$tmp" && mv -f -- "$tmp" "$dest"; }; then
    rm -f -- "$tmp"
    fail "cannot record the decision binding for $source"
  fi
  printf 'bound: %s -> %s\n' "$source" "$origin"
}

command_unbind() {
  local source=${1:-}
  [ "$#" -eq 1 ] || { usage >&2; exit 2; }
  validate_source_id "$source"
  rm -f -- "$(binding_path "$source")"
  printf 'unbound: %s\n' "$source"
}

command_binding() {
  local source=${1:-} origin
  [ "$#" -eq 1 ] || { usage >&2; exit 2; }
  validate_source_id "$source"
  origin=$(read_binding "$source") || exit 1
  [ -n "$origin" ] || return 1
  printf '%s\n' "$origin"
}

# The durable captain decision one keyed answer records. Pure function of its
# inputs, so the same answer delivered twice is idempotent rather than a
# conflicting decision.
keyed_decision_text() {  # <source> <task-id> <answer> <label>
  printf 'Captain answered this call through %s.\n' "$1"
  printf 'Task: %s\n' "$2"
  printf 'Answer: %s\n' "$3"
  [ -z "$4" ] || printf 'Answer as shown to the captain: %s\n' "$4"
}

legacy_keyed_decision_text() {  # <source> <key> <answer> <label>
  printf 'Captain answered this decision through %s.\n' "$1"
  printf 'Decision key: %s\n' "$2"
  printf 'Answer: %s\n' "$3"
  [ -z "$4" ] || printf 'Answer as shown to the captain: %s\n' "$4"
}

sanitize_field() {  # <text>
  printf '%s' "$1" | tr '\n\r\t' '   ' | LC_ALL=C tr -d '\000-\037\177' | cut -c1-512
}

sanitize_reconcile_provenance() {
  printf '%s' "$1" | tr '\n\r\t' '   ' | LC_ALL=C tr -d '\000-\037\177' | cut -c1-1024
}

command_answers() {
  local origin='' source='' row rest key answer label mode id show state hold_kind body digest legacy_digest legacy_key
  local recorded_digest recorded_mode occurrence tmp err closed=0 skipped=0 reason release_flag tab=$'\t'
  local resolve_rc phase_args=()
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --source) shift; source=${1:-} ;;
      --any-origin) origin=$BINDING_ANY ;;
      --*) usage >&2; exit 2 ;;
      *)
        [ -z "$origin" ] || { usage >&2; exit 2; }
        origin=$1
        ;;
    esac
    shift
  done
  if [ -n "$origin" ] && [ "$origin" != "$BINDING_ANY" ]; then
    validate_slug legacy-origin "$origin"
  fi
  [ -n "$source" ] || fail "--source provenance is required so the durable decision records where the answer came from"
  source=$(sanitize_field "$source")
  require_tasks_axi
  tmp=$(umask 077; mktemp "${TMPDIR:-/tmp}/fm-keyed-decision.XXXXXX") || fail "cannot stage the captain decision"
  err=$(umask 077; mktemp "${TMPDIR:-/tmp}/fm-keyed-decision-err.XXXXXX") \
    || { rm -f -- "$tmp"; fail "cannot stage the captain decision diagnostics"; }
  while IFS= read -r row; do
    key=${row%%"$tab"*}
    rest=''
    case "$row" in *"$tab"*) rest=${row#*"$tab"} ;; esac
    answer=${rest%%"$tab"*}
    case "$rest" in *"$tab"*) rest=${rest#*"$tab"} ;; *) rest='' ;; esac
    label=${rest%%"$tab"*}
    case "$rest" in *"$tab"*) mode=${rest#*"$tab"} ;; *) mode='' ;; esac
    [ -n "${key:-}" ] || continue
    case "$key" in *[!A-Za-z0-9._-]*) continue ;; esac
    [ "${#key}" -le 128 ] || continue
    answer=$(sanitize_field "${answer:-}")
    [ -n "$answer" ] || continue
    label=$(sanitize_field "${label:-}")
    if [ -f "$CONFIG/hold-answer-words" ]; then
      ! is_blank "$label" || label=''
      if [ -z "$label" ] && is_option_selection "$answer"; then
        printf 'skipped: %s (option %s requires its displayed meaning)\n' "$key" "$answer"
        skipped=$((skipped + 1))
        continue
      fi
    fi
    if [ "$answer" = "$RECONCILE_VALUE" ]; then
      printf 'refused: %s (reconcile requests require a bound captured source)\n' "$key"
      skipped=$((skipped + 1))
      continue
    fi
    release_flag=''
    phase_args=()
    case "${mode:-}" in
      ''|done) : ;;
      release:none) release_flag=--release; phase_args=(--no-phases) ;;
      release:?*)
        release_flag=--release; phase_args=(--phases-filed "${mode#release:}") ;;
      release)
        printf 'skipped: %s (a release line needs release:<id>[,<id>...] or release:none)\n' "$key"
        skipped=$((skipped + 1))
        continue
        ;;
      *)
        printf 'skipped: %s (unknown close mode %s)\n' "$key" "$(sanitize_field "$mode")"
        skipped=$((skipped + 1))
        continue
        ;;
    esac
    if [ "$release_flag" = --release ] && ! release_attended; then
      printf 'refused: %s (%s)\n' "$key" "$RELEASE_AWAY_REASON"
      skipped=$((skipped + 1))
      continue
    fi
    resolve_rc=0
    id=$(resolve_entry "$origin" "$key" 2>"$err") || resolve_rc=$?
    id=${id%% *}
    if [ "$resolve_rc" = 2 ]; then
      reason=$(tr -d '\n' < "$err")
      printf 'skipped: %s (migrated-hold scan refused%s)\n' "$key" "${reason:+: $reason}"
      skipped=$((skipped + 1))
      continue
    fi
    if [ "$resolve_rc" -ne 0 ]; then
      # resolve_entry runs in a command substitution, so task_show's exit
      # cannot stop this loop; only its status crosses back. 124 means the
      # backend never answered, which is not the same as an unknown key and
      # must not be spent as a skip.
      [ "$resolve_rc" -ne 124 ] \
        || fail "the backlog backend exceeded its read bound resolving $key"
      printf 'skipped: %s (no captain-held task with that id)\n' "$key"
      skipped=$((skipped + 1))
      continue
    fi
    keyed_decision_text "$source" "$id" "$answer" "$label" > "$tmp" \
      || fail "cannot stage the captain decision for $id"
    digest=$(sha256_text "$(cat "$tmp")")
    legacy_digest=''
    if [ "$id" != "$key" ]; then
      legacy_key=$key
    elif { [ -z "$origin" ] || [ "$origin" = "$BINDING_ANY" ]; } \
      && [ "${id#*-decision-}" != "$id" ]; then
      legacy_key=${id#*-decision-}
    else
      legacy_key=''
    fi
    if [ -n "$legacy_key" ]; then
      legacy_digest=$(sha256_text "$(legacy_keyed_decision_text "$source" "$legacy_key" "$answer" "$label")")
    fi
    task_show "$id" || { printf 'skipped: %s (absent)\n' "$id"; skipped=$((skipped + 1)); continue; }
    show=$TASK_SHOW_OUTPUT
    state=$(show_field "$show" state)
    hold_kind=$(show_field_value "$show" hold_kind)
    body=$(show_field "$show" body)
    recorded_digest=$(recorded_decision_digest "$body" || true)
    recorded_mode=$(recorded_resolution_mode "$body" || true)
    if body_has_resolution_record "$body" \
      && { [ "$recorded_digest" = "$digest" ] \
        || { case "$body" in *"Resolution recorded by fm-decision-hold."*) true ;; *) false ;; esac \
          && [ -n "$legacy_digest" ] && [ "$recorded_digest" = "$legacy_digest" ]; }; }; then
      if { [ -z "$release_flag" ] && [ "$state" = "done" ] \
          && closed_answer_replay_mode_compatible "$recorded_mode" "$body"; } \
        || { [ "$release_flag" = --release ] && [ "$state" != "done" ] \
          && [ "$hold_kind" != captain ] && [ "$recorded_mode" = released ]; }; then
        occurrence=$(resolution_record_count "$body")
        case "$recorded_mode" in
          repaired) publish_parent_resolution_then_retire "$id" "$occurrence" "answered (repaired)" ;;
          released) publish_parent_resolution_then_retire "$id" "$occurrence" released ;;
          *) publish_parent_resolution_then_retire "$id" "$occurrence" answered ;;
        esac
        printf 'closed: %s\n' "$id"
        closed=$((closed + 1))
        continue
      fi
    fi
    # A call closed by a deadline default still takes the captain's own answer:
    # the answer path records it on top and names the default it supersedes.
    if [ "$state" = "done" ] && ! { [ "$recorded_mode" = deadline-default ] \
        && [ "$hold_kind" = captain ] && [ -z "$release_flag" ]; }; then
      printf 'skipped: %s (already closed)\n' "$id"
      skipped=$((skipped + 1))
      continue
    fi
    if [ "$hold_kind" != captain ]; then
      printf 'skipped: %s (not held for the captain)\n' "$id"
      skipped=$((skipped + 1))
      continue
    fi
    if "$0" answer "$id" --decision-file "$tmp" ${release_flag:+"$release_flag" "${phase_args[@]}"} </dev/null >/dev/null 2>"$err"; then
      # A parent-channel delivery problem is reported on stderr by the answer
      # path even when the close succeeded; keep it visible.
      [ ! -s "$err" ] || cat "$err" >&2
      printf 'closed: %s\n' "$id"
      closed=$((closed + 1))
    else
      reason=$(tr -d '\n' < "$err" | sed 's/^fm-captain-hold: //')
      printf 'skipped: %s (%s)\n' "$id" "$reason"
      skipped=$((skipped + 1))
    fi
  done
  rm -f -- "$tmp" "$err"
  printf 'answers: closed=%s skipped=%s\n' "$closed" "$skipped"
  [ "$skipped" -eq 0 ]
}

# --- reconcile: verify latest state, then close with evidence or annotate ----
#
# The semantics are owned by docs/captain-hold-lifecycle.md; this section owns
# the durable record and the two terminal operations that retire it. Nothing
# here closes a captain call on the strength of a reconcile alone: `close`
# demands the evidence that made the call moot, and `note` leaves it open.

RECONCILE_DIR="$STATE/reconcile-requests"
RECONCILE_SCHEMA=fm-reconcile-request.v1
RECONCILE_VALUE=reconcile

reconcile_request_path() { printf '%s/%s.request\n' "$RECONCILE_DIR" "$1"; }

# Idempotent per task: a repeated reconcile keeps the one request and its
# original timestamp, so a re-delivered board answer never resets the clock on
# an obligation that is already open.
reconcile_request_record() {  # <task-id> <provenance>
  local id=$1 source=$2 path tmp
  path=$(reconcile_request_path "$id")
  [ ! -e "$path" ] || return 0
  (umask 077; mkdir -p "$RECONCILE_DIR") || return 1
  [ -d "$RECONCILE_DIR" ] && [ ! -L "$RECONCILE_DIR" ] || return 1
  tmp=$(umask 077; mktemp "$RECONCILE_DIR/.request.XXXXXX") || return 1
  if {
    printf 'schema=%s\n' "$RECONCILE_SCHEMA"
    printf 'task=%s\n' "$id"
    printf 'requested=%s\n' "${FM_CAPTAIN_HOLD_NOW:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}"
    printf 'source=%s\n' "$(sanitize_reconcile_provenance "$source")"
  } > "$tmp" && chmod 0600 "$tmp" && mv -f -- "$tmp" "$path"; then
    return 0
  fi
  rm -f -- "$tmp"
  return 1
}

reconcile_request_read() {  # <task-id>; sets RECONCILE_REQUESTED/RECONCILE_SOURCE
  local id=$1 path schema task
  path=$(reconcile_request_path "$id")
  [ -f "$path" ] && [ ! -L "$path" ] || return 1
  schema=$(sed -n 's/^schema=//p' "$path" | head -1)
  [ "$schema" = "$RECONCILE_SCHEMA" ] || fail "reconcile request has an incompatible schema: $path"
  task=$(sed -n 's/^task=//p' "$path" | head -1)
  [ "$task" = "$id" ] || fail "reconcile request names a different task: $path"
  RECONCILE_REQUESTED=$(sed -n 's/^requested=//p' "$path" | head -1)
  RECONCILE_SOURCE=$(sed -n 's/^source=//p' "$path" | head -1)
}

reconcile_request_retire() {  # <task-id>
  rm -f -- "$(reconcile_request_path "$1")" \
    || fail "could not retire the pending reconcile request for $1"
}

publish_parent_resolution_then_retire() {  # <task-id> <occurrence> <note>
  local id=$1 occurrence=$2 note=$3 request
  [ "$DEADLINE_DEFAULT" != 1 ] || note="resolved by a deadline default (the captain did not answer by the deadline; these are not the captain's words)"
  request=$(reconcile_request_path "$id")
  publish_parent_hold "$id" "$occurrence" resolved "$note"
  [ "$PARENT_HOLD_PUBLISHED" != 1 ] || resolve_parent_origin_key "$id" "$occurrence" "$note"
  if [ -e "$request" ] && [ "$PARENT_HOLD_PUBLISHED" != 1 ]; then
    fail "could not publish the answered captain-held task $id to its parent"
  fi
  reconcile_request_retire "$id"
}

command_reconcile_requests() {
  local source_id='' source='' origin row id note provenance show show_status=0 created=0 skipped=0 tab=$'\t'
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --source-id) shift; source_id=${1:-} ;;
      --source) shift; source=${1:-} ;;
      *) usage >&2; exit 2 ;;
    esac
    shift
  done
  validate_source_id "$source_id"
  [ -n "$source" ] || fail "--source provenance is required"
  origin=$(read_binding "$source_id") || fail "cannot verify the binding for source $source_id"
  [ -n "$origin" ] || fail "source $source_id is not bound; no reconcile requests were created"
  require_tasks_axi
  while IFS= read -r row; do
    id=${row%%"$tab"*}
    note=''
    case "$row" in *"$tab"*) note=${row#*"$tab"} ;; esac
    [ -n "$id" ] || continue
    case "$id" in
      *[!A-Za-z0-9._-]*) printf 'refused: %s (invalid task id)\n' "$id"; skipped=$((skipped + 1)); continue ;;
    esac
    [ "${#id}" -le 128 ] \
      || { printf 'refused: %s (task id is too long)\n' "$id"; skipped=$((skipped + 1)); continue; }
    acquire_task_control_lock "$id"
    show_status=0
    show=''
    task_show "$id" || show_status=$?
    [ "$show_status" -ne 0 ] || show=$TASK_SHOW_OUTPUT
    if [ "$show_status" -eq 124 ]; then
      fail "the backlog backend exceeded its read bound reading $id"
    fi
    if [ -z "$show" ]; then
      printf 'refused: %s (absent)\n' "$id"
      skipped=$((skipped + 1))
    elif [ "$(show_field "$show" state)" = "done" ]; then
      printf 'refused: %s (already closed)\n' "$id"
      skipped=$((skipped + 1))
    elif [ "$(show_field_value "$show" hold_kind)" != captain ]; then
      printf 'refused: %s (not held for the captain)\n' "$id"
      skipped=$((skipped + 1))
    else
      provenance=$source
      [ -z "$note" ] || provenance="$source; captain note: $(sanitize_field "$note")"
      if reconcile_request_record "$id" "$provenance"; then
        printf 'reconcile: %s\n' "$id"
        created=$((created + 1))
      else
        printf 'refused: %s (cannot record the reconcile request)\n' "$id"
        skipped=$((skipped + 1))
      fi
    fi
    release_task_control_lock || fail "cannot release task control for $id"
  done
  printf 'reconcile-requests: created=%s skipped=%s\n' "$created" "$skipped"
  [ "$skipped" -eq 0 ]
}

pr_hold_fingerprint() { # <show-output>
  local links=, word title=''
  local -a words=()
  # The markdown backend shows structured links inside the title, and linking a
  # follow-up PR or a retained report does not change the question.
  IFS=, read -r -a words <<< "$(show_field_value "$1" links)"
  for word in ${words[@]+"${words[@]}"}; do links="$links${word#*:},"; done
  read -r -a words <<< "$(show_field_value "$1" title)"
  for word in ${words[@]+"${words[@]}"}; do
    case "$links" in *",$word,"*) ;; *) title="$title $word" ;; esac
  done
  sha256_text "$(show_field "$1" hold_reason)
$title
$(body_hold_set_timestamp "$(show_field_value "$1" body)")
$(resolution_record_count "$(show_field "$1" body)")"
}

command_pr_policy() {
  local id=${1:-} url=${2:-} event=${3:-} action=${4:-} phases='' no_phases=0 show dir tmp occurrence fingerprint
  [ "$#" -ge 4 ] || { usage >&2; exit 2; }
  shift 4
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --phases-filed) shift; phases=${1:-}; [ -n "$phases" ] || fail "--phases-filed needs at least one backlog item id" ;;
      --no-phases) no_phases=1 ;;
      *) usage >&2; exit 2 ;;
    esac
    shift
  done
  [ -f "$CONFIG/hold-pr-settle" ] || fail 'config/hold-pr-settle is required'
  validate_slug task-id "$id"
  jq -ne --arg url "$url" '$url | test("^https://github[.]com/[A-Za-z0-9-]+/[A-Za-z0-9._-]+/pull/[1-9][0-9]*$")' >/dev/null \
    || fail 'pr-policy requires a canonical github.com PR URL'
  case "$event" in merged|closed|terminal) ;; *) fail 'event must be merged, closed, or terminal' ;; esac
  case "$action" in close|release) ;; *) fail 'action must be close or release' ;; esac
  if [ "$action" = release ]; then
    { [ -n "$phases" ] && [ "$no_phases" = 1 ]; } \
      && fail "release takes --phases-filed or --no-phases, not both"
    [ -n "$phases" ] || [ "$no_phases" = 1 ] \
      || fail "a release policy needs --phases-filed <id>[,<id>...] naming a filed open backlog item for every remaining phase of the approved plan (the go-live step included), or --no-phases when the plan has none"
    [ "$no_phases" = 0 ] || phases=none
  else
    [ -z "$phases" ] && [ "$no_phases" = 0 ] || fail "--phases-filed and --no-phases belong to a release policy"
  fi
  acquire_task_control_lock "$id"
  require_tasks_axi
  command_open "$id" || fail "task $id is not an open captain hold"
  [ -z "$phases" ] || [ "$phases" = none ] || verify_phases_filed "$id" "$phases"
  tasks_axi update "$id" --pr "$url" >/dev/null || fail "could not link the PR on $id"
  task_show_or_fail "$id" "task $id disappeared while declaring its PR policy"
  fingerprint=$(pr_hold_fingerprint "$show")
  occurrence=$(( $(resolution_record_count "$(show_field "$show" body)") + 1 ))
  dir="$DATA/$id"
  [ ! -L "$dir" ] || fail 'PR policy directory is a symlink'
  mkdir -p "$dir"
  [ ! -L "$dir/hold-pr-policy.json" ] || fail 'PR policy is a symlink'
  [ ! -e "$dir/hold-pr-policy.json" ] || [ -f "$dir/hold-pr-policy.json" ] || fail 'PR policy is not a regular file'
  tmp=$(umask 077; mktemp "$dir/.hold-pr-policy.XXXXXX")
  jq -n --arg task "$id" --arg url "$url" --arg on "$event" --arg action "$action" --arg phases "$phases" \
    --arg fingerprint "$fingerprint" --argjson occurrence "$occurrence" \
    '{schema:"fm-hold-pr.v1",task:$task,url:$url,on:$on,action:$action,phases:(if $phases == "" then null else $phases end),fingerprint:$fingerprint,occurrence:$occurrence}' > "$tmp"
  mv -f -- "$tmp" "$dir/hold-pr-policy.json"
  printf 'pr-policy: %s %s %s %s\n' "$id" "$url" "$event" "$action"
}

command_settle_pr() {
  local id=${1:-} url=${2:-} policy record show body event action phases mode occurrence observed fingerprint evidence
  [ "$#" -eq 2 ] || { usage >&2; exit 2; }
  [ -f "$CONFIG/hold-pr-settle" ] || return 0
  validate_slug task-id "$id"
  policy="$DATA/$id/hold-pr-policy.json"
  [ -f "$policy" ] || return 0
  # An answer can hold this lock for minutes while it waits on the away record;
  # the poll that calls this is cut after 30 seconds, so a busy task defers.
  CAPTAIN_CONTROL_LOCK="$STATE/.control-$id.lock"
  fm_lock_acquire_wait_bounded "$CAPTAIN_CONTROL_LOCK" 1 2>/dev/null || return 0
  CAPTAIN_CONTROL_LOCK_HELD=1
  [ -f "$policy" ] || return 0
  [ ! -L "$DATA/$id" ] && [ ! -L "$policy" ] || fail 'unsafe PR policy path'
  jq -e --arg task "$id" '.schema == "fm-hold-pr.v1" and .task == $task
    and (.on | IN("merged","closed","terminal"))
    and ((.action == "close" and .phases == null) or (.action == "release" and (.phases | type == "string" and length > 0)))
    and (.fingerprint | test("^[a-f0-9]{64}$"))
    and (.occurrence | type == "number" and . > 0 and floor == .)' "$policy" >/dev/null \
    || fail "invalid PR settlement policy for $id"
  [ "$(jq -r .url "$policy")" = "$url" ] || return 0
  record="$DATA/$id/contributions.json"
  [ -f "$record" ] && [ ! -L "$record" ] || return 0
  jq -L "$SCRIPT_DIR" -e --arg task "$id" 'include "fm-contributions"; valid_record and .task == $task' "$record" >/dev/null \
    || fail "invalid forge evidence for $id"
  evidence=$(jq -c --arg url "$url" '[.records[] | select(.url == $url and .kind == "pr" and .error == null
    and .retired == null and .checked_at != null and (.observation.state | IN("merged","closed")))] | first // empty' "$record")
  [ -n "$evidence" ] || return 0
  event=$(printf '%s' "$evidence" | jq -r .observation.state)
  case "$(jq -r .on "$policy")" in
    "$event"|terminal) ;;
    *)
      rm -f -- "$policy"
      fail "dropped the PR policy for $id: the PR is $event and can no longer reach the declared event; the hold stays open"
      ;;
  esac
  observed=$(printf '%s' "$evidence" | jq -r .checked_at)
  action=$(jq -r .action "$policy")
  if [ "$action" = release ]; then
    release_attended && fm_afk_contract_lock_hold "$STATE" 1 2>/dev/null && release_attended || return 0
  fi
  occurrence=$(jq -r .occurrence "$policy")
  fingerprint=$(jq -r .fingerprint "$policy")
  if [ "$action" = close ]; then mode=forge-closed; else mode=forge-released; fi
  DECISION_TEXT="Forge PR $event: $url
Observed at: $observed
Settlement policy: $(jq -r .on "$policy") -> $action"
  DECISION_DIGEST=$(sha256_text "$DECISION_TEXT")
  require_tasks_axi
  task_show_or_fail "$id" "task $id is absent while settling its PR hold"
  body=$(show_field "$show" body)
  if [ "$(recorded_decision_digest "$body" || true)" = "$DECISION_DIGEST" ] \
    && [ "$(recorded_resolution_mode "$body" || true)" = "$mode" ] \
    && [ "$(resolution_record_count "$body")" = "$occurrence" ]; then
    : # Resume an interrupted settlement after its evidence was recorded.
  else
    if [ "$(show_field "$show" state)" = "done" ] || [ "$(show_field_value "$show" hold_kind)" != captain ]; then
      rm -f -- "$policy"
      return 0
    fi
    if [ "$(pr_hold_fingerprint "$show")" != "$fingerprint" ]; then
      rm -f -- "$policy"
      fail "dropped the PR policy for $id: its question changed after the policy was declared; the hold stays open"
    fi
    if [ "$action" = release ]; then
      phases=$(jq -r .phases "$policy")
      if [ "$phases" = none ]; then PHASES_RECORD=none; else
        verify_phases_filed "$id" "$phases"
        PHASES_RECORD="filed $phases"
      fi
    fi
    write_resolution_record "$id" "$mode" "$body"
  fi
  if [ "$action" = close ]; then close_answered "$id" 0
  else tasks_axi unhold "$id" >/dev/null; fi
  remove_interrupted_answer_stamp "$id"
  publish_parent_hold "$id" "$occurrence" resolved "PR $event: $url ($action)"
  [ "$PARENT_HOLD_PUBLISHED" = 1 ] || fail "could not publish PR settlement for $id"
  reconcile_request_retire "$id"
  rm -f -- "$policy"
  printf 'pr-settled: %s %s %s %s\n' "$id" "$url" "$event" "$action"
}

command_reconcile() {
  local action=${1:-}
  [ "$#" -ge 1 ] || { usage >&2; exit 2; }
  shift
  case "$action" in
    list)    reconcile_list "$@" ;;
    close)   reconcile_close "$@" ;;
    note)    reconcile_note "$@" ;;
    *) usage >&2; exit 2 ;;
  esac
}

reconcile_list() {
  local path id count=0
  [ "$#" -eq 0 ] || { usage >&2; exit 2; }
  [ -d "$RECONCILE_DIR" ] || { printf 'reconcile-requests: 0\n'; return 0; }
  for path in "$RECONCILE_DIR"/*.request; do
    [ -e "$path" ] || continue
    id=${path##*/}; id=${id%.request}
    RECONCILE_REQUESTED=''
    RECONCILE_SOURCE=''
    reconcile_request_read "$id" || continue
    printf '%s\trequested=%s\tsource=%s\n' "$id" "$RECONCILE_REQUESTED" "$RECONCILE_SOURCE"
    count=$((count + 1))
  done
  printf 'reconcile-requests: %s\n' "$count"
}

# The moot outcome. The evidence is what closes the call, and the `reconciled`
# resolution mode is what keeps the record from claiming the captain answered.
reconcile_close() {
  local id=${1:-} evidence_file='' show state hold_kind body occurrence recorded_mode
  [ "$#" -ge 1 ] || { usage >&2; exit 2; }
  shift
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --evidence-file) shift; evidence_file=${1:-} ;;
      *) usage >&2; exit 2 ;;
    esac
    shift
  done
  validate_slug task-id "$id"
  [ -n "$evidence_file" ] || fail "--evidence-file is required; a moot call closes on evidence, never on assertion"
  load_decision "$evidence_file"
  acquire_task_control_lock "$id"
  reconcile_request_read "$id" \
    || fail "task $id has no pending board-created reconcile request"
  require_tasks_axi
  task_show_or_fail "$id" "captain-held task $id is absent from this home's configured backlog (data directory $DATA)"
  state=$(show_field "$show" state)
  hold_kind=$(show_field_value "$show" hold_kind)
  body=$(show_field "$show" body)
  occurrence=$(( $(resolution_record_count "$body") + 1 ))
  if [ "$state" = "done" ]; then
    # An exact retry finishes an interrupted close and stays idempotent; a
    # different evidence text on an already closed call is refused.
    body_has_resolution_record "$body" \
      || fail "task $id is already closed with no resolution record; use answer to record what closed it"
    [ "$(recorded_decision_digest "$body" || true)" = "$DECISION_DIGEST" ] \
      || fail "task $id records a different resolution; it cannot be reconciled again"
    [ "$(recorded_resolution_mode "$body" || true)" = reconciled ] \
      || fail "task $id was not closed by reconciliation"
    occurrence=$(resolution_record_count "$body")
    remove_interrupted_answer_stamp "$id"
    publish_parent_hold "$id" "$occurrence" resolved reconciled
    [ "$PARENT_HOLD_PUBLISHED" = 1 ] \
      || fail "could not publish the reconciled captain-held task $id to its parent"
    reconcile_request_retire "$id"
    printf 'reconciled: %s\n' "$id"
    return 0
  fi
  [ "$hold_kind" = captain ] \
    || fail "task $id is not held for the captain; there is no captain call to reconcile"
  if body_has_resolution_record "$body" \
    && [ "$(recorded_decision_digest "$body" || true)" = "$DECISION_DIGEST" ]; then
    recorded_mode=$(recorded_resolution_mode "$body" || true)
    [ "$recorded_mode" = reconciled ] \
      || fail "task $id records this resolution with mode ${recorded_mode:-unknown}; it is not a reconciliation retry"
    occurrence=$(resolution_record_count "$body")
  else
    write_resolution_record "$id" reconciled "$body"
  fi
  close_answered "$id" 0 || fail "could not close reconciled captain-held task $id"
  remove_interrupted_answer_stamp "$id"
  task_show_or_fail "$id" "task $id disappeared after closing"
  body_has_resolution_record "$(show_field "$show" body)" \
    || fail "captain-held task $id did not retain its durable resolution record"
  publish_parent_hold "$id" "$occurrence" resolved reconciled
  [ "$PARENT_HOLD_PUBLISHED" = 1 ] \
    || fail "could not publish the reconciled captain-held task $id to its parent"
  reconcile_request_retire "$id"
  printf 'reconciled: %s\n' "$id"
}

# The still-active outcome. The hold survives, so the call stays the captain's
# and stays on Captain's Call, now carrying what the re-check found.
reconcile_note() {
  local id=${1:-} note_file='' note show body stamp tmp note_digest marker
  [ "$#" -ge 1 ] || { usage >&2; exit 2; }
  shift
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --note-file) shift; note_file=${1:-} ;;
      *) usage >&2; exit 2 ;;
    esac
    shift
  done
  validate_slug task-id "$id"
  [ -n "$note_file" ] || fail "--note-file is required; leaving a call open records what the re-check found"
  [ -f "$note_file" ] || fail "note file does not exist: $note_file"
  note=$(cat "$note_file")
  [ -n "$note" ] || fail "note file must not be empty"
  [ "$(printf '%s' "$note" | LC_ALL=C wc -c | tr -d ' ')" -le 8192 ] \
    || fail "note file exceeds 8192 bytes"
  acquire_task_control_lock "$id"
  reconcile_request_read "$id" \
    || fail "task $id has no pending board-created reconcile request"
  require_tasks_axi
  command_open "$id" \
    || fail "task $id is not an open captain call; a note cannot keep a closed call open"
  task_show_or_fail "$id" "captain-held task $id is absent from this home's configured backlog (data directory $DATA)"
  body=$(decode_shown_value "$(show_field "$show" body)") \
    || fail "could not decode the existing body for $id"
  note_digest=$(sha256_text "$note")
  marker="Reconcile request: $RECONCILE_REQUESTED | $RECONCILE_SOURCE | note digest: $note_digest"
  case "$body" in
    *"$marker"*)
      reconcile_request_retire "$id" \
        || fail "could not retire the applied reconcile request for $id"
      command_open "$id" || fail "recording the reconcile note released captain-held task $id"
      printf 'still-open: %s\n' "$id"
      return 0
      ;;
  esac
  stamp=${FM_CAPTAIN_HOLD_NOW:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}
  tmp=$(umask 077; mktemp "${TMPDIR:-/tmp}/fm-captain-hold-note.XXXXXX") \
    || fail "cannot stage the reconcile note"
  if ! printf '%s\n\nCaptain hold reconciled: %s\n%s\n%s\n' "$body" "$stamp" "$marker" "$note" > "$tmp"; then
    rm -f -- "$tmp"
    fail "cannot stage the reconcile note for $id"
  fi
  if ! tasks_axi update "$id" --body-file "$tmp" --archive-body >/dev/null; then
    rm -f -- "$tmp"
    fail "could not record the reconcile note on $id"
  fi
  rm -f -- "$tmp"
  reconcile_request_retire "$id" \
    || fail "could not retire the applied reconcile request for $id"
  command_open "$id" || fail "recording the reconcile note released captain-held task $id"
  printf 'still-open: %s\n' "$id"
}

command_complete() {
  local origin=${1:-} meta previous='' supplied='' keys='' entry key status_file open has_meta=0 transfer_rc transfers=() resolved
  local resolved_how attested_by_prefix='' origin_state unrecorded_origin='' carried_by='' own_keys='' tmp
  [ "$#" -ge 2 ] || { usage >&2; exit 2; }
  validate_slug origin-id "$origin"
  shift
  meta="$STATE/$origin.meta"
  [ -f "$meta" ] && has_meta=1
  if [ "$has_meta" = 1 ]; then
    CAPTAIN_META_LOCK=$(fm_meta_lock_path "$meta") || fail "could not resolve task metadata lock"
    fm_lock_acquire_wait "$CAPTAIN_META_LOCK"
    CAPTAIN_META_LOCK_HELD=1
    [ -f "$meta" ] || fail "task metadata disappeared while recording completion"
  fi
  require_tasks_axi
  origin_exists_here "$origin" || fail "origin $origin is not owned by the active home $FM_HOME"
  if [ "$#" -eq 1 ] && [ "$1" = --none ]; then
    supplied=''
  else
    while [ "$#" -gt 0 ]; do
      [ "$1" != --none ] || fail "--none cannot be combined with task ids"
      validate_slug task-id "$1"
      supplied="${supplied}${supplied:+ }$1"
      shift
    done
  fi
  if [ "$has_meta" = 1 ]; then
    previous=$(meta_value "$meta" decision_keys)
  fi
  keys=$(sorted_key_union "$previous" "$supplied")
  if [ -n "$keys" ]; then
    while IFS= read -r entry; do
      [ -n "$entry" ] || continue
      resolved=$(verify_entry_durable "$origin" "$entry") || exit $?
      origin_state=${resolved##* }
      resolved=${resolved% *}
      resolved_how=${resolved##* }
      resolved=${resolved%% *}
      if [ "$origin_state" = unrecorded ]; then
        unrecorded_origin="${unrecorded_origin}${unrecorded_origin:+ }$resolved"
      fi
      if [ "${origin_state#carried=}" != "$origin_state" ]; then
        carried_by="${carried_by}${carried_by:+ }$resolved carried by ${origin_state#carried=}"
      else
        own_keys="${own_keys}${own_keys:+,}$entry"
      fi
      if [ "$resolved_how" = migrated-prefix ]; then
        attested_by_prefix="${attested_by_prefix}${attested_by_prefix:+ }$entry=$resolved"
      fi
    done <<EOF
$(printf '%s\n' "$keys" | tr ',' '\n')
EOF
  fi

  status_file="$STATE/$origin.status"
  open=$(status_open_decisions "$status_file")
  if [ -n "$open" ] && [ -z "$own_keys" ]; then
    if [ -n "$carried_by" ]; then
      fail "origin $origin still has open captain decisions in its status stream; one that a call already held elsewhere covers ($carried_by) is closed with fm-send.sh $origin --resolve-key <key> --answerer <firstmate|captain-relay>, never held again; hold a captain task of its own only for a separate question, or answer it, before attesting"
    fi
    fail "origin $origin still has open captain decisions in its status stream; hold a captain task for what remains, or answer them, before attesting"
  fi

  if [ "$has_meta" = 1 ]; then
    if [ "$(meta_value "$meta" decisions_reviewed)" != 1 ] || [ "$previous" != "$keys" ]; then
      tmp=$(mktemp "$STATE/.$origin.meta.XXXXXX") \
        || fail "cannot stage the completion record for $origin"
      if ! awk -v keys="$keys" '
          /^(decisions_reviewed|decision_keys)=/ { next }
          /^pr=/ && !done { print "decisions_reviewed=1"; print "decision_keys=" keys; done = 1 }
          { print }
          END { if (!done) { print "decisions_reviewed=1"; print "decision_keys=" keys } }
        ' "$meta" > "$tmp" || ! mv -f -- "$tmp" "$meta"; then
        rm -f -- "$tmp"
        fail "cannot record completion for $origin"
      fi
    fi
    fm_lock_release "$CAPTAIN_META_LOCK"
    CAPTAIN_META_LOCK_HELD=0

    # Transfer every still-open status decision to the durable captain-held
    # inventory so the live status fold does not duplicate the same Captain's
    # Call item. The transfer lines are this home's own bookkeeping closes,
    # written by the turn that just reviewed the inventory, so they go through
    # ONE guarded self-announced append (bin/fm-wake-lib.sh) and do not wake
    # this same session; an append failure still fails this command loudly.
    if [ -n "$own_keys" ]; then
      while IFS=$'\t' read -r key _verb _summary; do
        [ -n "$key" ] || continue
        transfers+=("captain-held [key=$key]: tracked by $own_keys")
      done <<EOF
$open
EOF
      if [ "${#transfers[@]}" -gt 0 ]; then
        transfer_rc=0
        fm_wake_status_append_self_announced "$STATE" "$status_file" "${transfers[@]}" || transfer_rc=$?
        [ "$transfer_rc" -ne 2 ] || fail "cannot append the captain-held transfer for $origin"
      fi
    fi
  fi
  printf 'complete: %s captain-call inventory reviewed%s%s%s\n' "$origin" "${keys:+ ($keys)}" \
    "${attested_by_prefix:+ [attested through the configured prefix: $attested_by_prefix]}" \
    "${unrecorded_origin:+ [no recorded origin on: $unrecorded_origin; not checked against $origin]}${carried_by:+ [$carried_by]}"
}

command_verify() {
  local origin=${1:-} meta reviewed keys entry key open resolved
  [ "$#" -eq 1 ] || { usage >&2; exit 2; }
  validate_slug origin-id "$origin"
  meta="$STATE/$origin.meta"
  [ -f "$meta" ] || fail "origin metadata is absent: $meta"
  require_tasks_axi
  reviewed=$(meta_value "$meta" decisions_reviewed)
  [ "$reviewed" = 1 ] || fail "origin $origin has no completed captain-call inventory"
  keys=$(meta_value "$meta" decision_keys)
  if [ -n "$keys" ]; then
    while IFS= read -r entry; do
      [ -n "$entry" ] || continue
      verify_entry_durable "$origin" "$entry" >/dev/null
    done <<EOF
$(printf '%s\n' "$keys" | tr ',' '\n')
EOF
  fi
  open=$(status_open_decisions "$STATE/$origin.status")
  while IFS=$'\t' read -r key _verb _summary; do
    [ -n "$key" ] || continue
    fail "open captain decision $origin/$key is not transferred to the captain-held inventory; re-run complete"
  done <<EOF
$open
EOF
  printf 'verified: %s captain-call inventory\n' "$origin"
}

# --- record divergence ------------------------------------------------------
#
# A captain call can be written down twice, and until now nothing said when
# those two records disagreed. A `resolved [key=...]` line closes the status-log
# fold outright; the structured captain-held task is closed by a SEPARATE act
# (`answer` above). Closing only on the status side therefore looks complete
# there while the durable record still says the captain owes an answer and
# keeps resurfacing it. The defect was never the separation; it was the silence.
#
# `diverged` is a read-only report of that contradiction and nothing else. It
# closes NOTHING. A captain call closed wrongly disappears without review, which
# is strictly worse than the noise this prints, so reconciling a divergence stays
# a human-owned act - and it runs in either direction: record what the captain
# actually said with `answer`, or re-open the status decision when that
# resolution was not the captain's word.
#
# What it flags, and only this: a task that is still open and still carries the
# captain-hold annotations, whose key was closed on the status side by the
# RESOLVE verb. The other closing verb is not a divergence: a `captain-held`
# close is the VERIFIED transfer to that very task, written by command_complete
# only after verifying it, so the structured row staying open behind it is the
# correct state. Neither is a still-open status decision - the OPEN DECISIONS
# fold already owns that one.
#
# Routed work is deliberately irrelevant. When the decision IS the deliverable
# there is nothing to route, so the test is only whether the status side already
# declared this task's key resolved.
# Nor does the report interpret why that resolution exists. A call can turn out
# not to be a captain arbitration at all - a premise can dissolve, or a question
# of fact can prove its first reading wrong - so the report says only that the
# two records disagree and names both reconciliation directions above.
#
# Cost stays flat on a healthy home: one `tasks-axi list`, one key scan per
# status log, and the precise per-key fold only for a key that already names a
# still-open task. If tasks-axi is unavailable or its listing cannot be parsed,
# the guard cannot read the structured record and prints nothing.
#
# Output: one `<task-id>\t<origin>\t<key>\t<title>` line per divergence, in
# status-log then key order; nothing when the two records agree.

# Every still-open task id in this home's backlog, one per line. Only the first
# two comma-separated listing fields are read - both are slugs that precede any
# quoted title - so a title containing commas or quotes cannot shift them.
open_captain_task_ids() {
  local data
  data=$(fm_backlog_data_absolute "$DATA") || return 1
  fm_backlog_row_list "$data" --fields hold_kind 2>/dev/null | awk -F, '
    /^  [A-Za-z0-9._-]+,/ {
      id = $1
      sub(/^ +/, "", id)
      if ($2 != "done" && $NF == "captain") print id
    }
  '
}

open_task_ids() {
  local data
  data=$(fm_backlog_data_absolute "$DATA") || return 1
  fm_backlog_row_list "$data" 2>/dev/null | awk -F, '
    /^  [A-Za-z0-9._-]+,/ {
      id = $1
      sub(/^ +/, "", id)
      if ($2 != "done") print id
    }
  '
}

# Every key token stated anywhere in a status log. A cheap candidate scan: it
# over-includes tokens that are only prose, and status_key_closing_verb below is
# what actually decides what the stream says about a key.
status_log_key_tokens() {  # <status-file>
  grep -o '\[key=[A-Za-z0-9._-]*\]' "$1" 2>/dev/null |
    sed 's/^\[key=//; s/\]$//' | LC_ALL=C sort -u
}

list_has_line() {  # <newline-separated-list> <value>
  case $'\n'"$1"$'\n' in
    *$'\n'"$2"$'\n'*) return 0 ;;
    *) return 1 ;;
  esac
}

command_diverged() {
  local ids resolve f origin tokens id keys key show title
  [ "$#" -eq 0 ] || { usage >&2; exit 2; }
  # Both records must belong to the SAME home or the comparison is meaningless:
  # tasks-axi reads $FM_HOME's backlog, so a state dir pointed somewhere else
  # would report one home's status logs against another home's tasks. Every
  # production caller pairs the two; a mismatch stays silent rather than
  # inventing a cross-home divergence.
  [ "$STATE" = "$FM_HOME/state" ] || return 0
  # A read-only listing on a per-wake path, so it skips the mutation-oriented
  # compatibility floor and its extra probes: a listing this parser cannot read
  # simply yields no candidates and the report stays silent.
  command -v tasks-axi >/dev/null 2>&1 || return 0
  ids=$(open_task_ids) || return 0
  [ -n "$ids" ] || return 0
  resolve=${FM_CLASSIFY_RESOLVE_VERB:-$FM_CLASSIFY_RESOLVE_VERB_DEFAULT}
  for f in "$STATE"/*.status; do
    [ -f "$f" ] && [ -r "$f" ] && [ ! -L "$f" ] || continue
    origin=$(basename "$f"); origin=${origin%.status}
    tokens=$(status_log_key_tokens "$f")
    [ -n "$tokens" ] || continue
    while IFS= read -r id; do
      [ -n "$id" ] || continue
      # The keys that could name this task in THIS log: the collapsed identity
      # (the key IS the task id) and, for a pre-collapse row, the legacy derived
      # one this origin would have minted.
      keys=$id
      case "$id" in
        "$origin-decision-"?*) keys="$keys"$'\n'"${id#"$origin-decision-"}" ;;
      esac
      while IFS= read -r key; do
        list_has_line "$tokens" "$key" || continue
        [ "$(status_key_closing_verb "$f" "$key")" = "$resolve" ] || continue
        task_show "$id" || continue
        show=$TASK_SHOW_OUTPUT
        [ "$(show_field "$show" state)" != "done" ] || continue
        [ "$(show_field_value "$show" hold_kind)" = captain ] || continue
        # The title is the only free-text field here, and the report is
        # TAB-separated, so it goes through the same sanitizer every other
        # emitted field uses rather than being trusted to stay one clean line.
        title=$(sanitize_field "$(show_field_value "$show" title)")
        printf '%s\t%s\t%s\t%s\n' "$id" "$origin" "$key" "$title"
        break
      done <<INNER
$keys
INNER
    done <<EOF
$ids
EOF
  done
}

# Close a decision a second mate relayed here and handed back in its own home.
# The header owns the contract; this never reads or writes the backlog beyond
# the read-only `open` predicate.
command_handed_back() {
  local mate=${1:-} key=${2:-} reason='' f open line verb='' prefix id rc close_max
  [ "$#" -ge 2 ] || { usage >&2; exit 2; }
  shift 2
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --reason) [ "$#" -ge 2 ] || { usage >&2; exit 2; }; shift; reason=$1 ;;
      *) usage >&2; exit 2 ;;
    esac
    shift
  done
  validate_slug secondmate-id "$mate"
  validate_slug key "$key"
  [ -n "$reason" ] || fail "--reason is required; say where the decision went"
  validate_one_line reason "$reason"
  ! printf '%s\n' "$reason" | grep -Ewq 'Lee|captain|Captain' \
    || fail "--reason must not name Lee or the captain; a close that does reads as his answer"
  for prefix in ${FM_CLASSIFY_RESERVED_KEY_PREFIXES:-$FM_CLASSIFY_RESERVED_KEY_PREFIXES_DEFAULT}; do
    case "$key" in
      "$prefix"*) fail "$key is a reserved $prefix key; only its owner closes it (bin/fm-pending-reply-sweep.sh for pending-reply keys)" ;;
    esac
  done
  f="$STATE/$mate.status"
  [ -f "$f" ] && [ -r "$f" ] && [ ! -L "$f" ] && [ "$(_fm_status_kind "$f")" = secondmate ] \
    || fail "$mate is not a second mate of this home (state/$mate.meta must record kind=secondmate beside its status log)"
  open=$(status_open_decisions "$f")
  while IFS=$'\t' read -r line verb _; do
    [ "$line" = "$key" ] && break
    verb=''
  done <<EOF
$open
EOF
  if [ -z "$verb" ]; then
    line=$(grep -aF -- "[key=$key]" "$f" | tail -n 1)
    case "$line" in
      resolved*"]: handed-back: "*)
        printf 'already handed back: %s %s\n' "$mate" "$key"
        return 0
        ;;
    esac
  fi
  [ "$verb" = needs-decision ] \
    || fail "$key is not an open needs-decision in $mate's relayed log${verb:+ (it is open as $verb)}"
  for id in "$key" "$mate-decision-$key"; do
    rc=0
    ( command_open "$id" --distinguish-absent ) >/dev/null 2>&1 || rc=$?
    case "$rc" in
      1|3) ;;
      0) fail "this home holds captain call $id for $key; settle it with answer or reconcile, which close its status twin" ;;
      *) fail "could not tell whether this home holds captain call $id; nothing was written" ;;
    esac
  done
  close_max=$((FM_LINE_CAP_DEFAULT - $(status_stamp_width)))
  fm_cap_line_var "resolved [key=$key]: handed-back: $mate closed this relayed decision in its own home: $reason" "$close_max"
  rc=0
  fm_wake_status_append_self_announced "$STATE" "$f" "$FM_LINE_CAP_LINE" || rc=$?
  [ "$rc" -ne 2 ] || fail "could not append the hand-back close to $f"
  [ ! -e "$CONFIG/fleet-ledger" ] \
    || "$SCRIPT_DIR/fm-fleet-ledger.sh" appended "$CONFIG" "$f" >/dev/null 2>&1 || true
  case $'\n'"$(status_open_decisions "$f")" in
    *$'\n'"$key"$'\t'*) fail "$key is still open in $f after its hand-back close" ;;
  esac
  printf 'handed-back: %s %s\n' "$mate" "$key"
}

# Calls whose deadline default has come due, one tab-separated row each:
# <task-id> <deadline> <recommendation> <class> <mode> <logged> <title>.
# Read-only on a per-wake path, like `diverged`: what it cannot read stays undue.
command_defaults_due() {
  local ids id now mode logged
  [ "$#" -eq 0 ] || { usage >&2; exit 2; }
  [ -d "$DEFAULT_RECORD_DIR" ] || return 0
  command -v tasks-axi >/dev/null 2>&1 || return 0
  now=${FM_CAPTAIN_HOLD_NOW:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}
  mode=$(default_mode)
  ids=$(open_captain_task_ids) || return 0
  while IFS= read -r id; do
    [ -n "$id" ] || continue
    [ -f "$(default_record_path "$id")" ] || continue
    task_show "$id" || continue
    deadline_default_due "$TASK_SHOW_OUTPUT" "$id" "$now" || continue
    logged=no
    ! default_logged "$id" "$DR_HOLD_SET" "$DR_BY" || logged=yes
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$id" "$DR_BY" "$(sanitize_field "$DR_RECOMMEND")" \
      "$DR_CLASS" "$mode" "$logged" "$(sanitize_field "$(show_field_value "$TASK_SHOW_OUTPUT" title)")"
  done <<EOF
$ids
EOF
}

# Still an open captain call? Exit 0 yes, 1 no, 2 cannot tell (see the header).
# A row this home does not carry is 3 when the caller requests the distinction,
# and so is a home with no backlog file at all, because a backlog that does not
# exist holds nothing. Every read failure over a record that DOES exist is a 2,
# printed to stderr, because a mechanical closer must never read "cannot tell"
# as permission to close.
command_open() {  # <task-id> [--identity] [--distinguish-absent]
  local id='' identity=0 distinguish_absent=0 data state root file backend show shown_body
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --identity) identity=1 ;;
      --distinguish-absent) distinguish_absent=1 ;;
      -*) usage >&2; exit 2 ;;
      *)
        [ -z "$id" ] || { usage >&2; exit 2; }
        id=$1
        ;;
    esac
    shift
  done
  case "$id" in
    ''|*[!A-Za-z0-9._-]*)
      printf 'fm-captain-hold: task id must be a non-empty privacy-safe slug: %s\n' "$id" >&2
      exit 2
      ;;
  esac
  data=$(fm_backlog_data_absolute "$DATA") \
    || { printf 'fm-captain-hold: data directory cannot be resolved: %s\n' "$DATA" >&2; exit 2; }
  root=$(fm_backlog_root "$data") \
    || { printf 'fm-captain-hold: %s\n' "$FM_BACKLOG_TRANSITION_ERROR" >&2; exit 2; }
  if ! backend=$(fm_tasks_axi_backend_resolve "$root"); then
    exit 2
  fi
  if [ "$backend" = markdown ]; then
    file=$(fm_backlog_file "$data") \
      || { printf 'fm-captain-hold: %s\n' "$FM_BACKLOG_TRANSITION_ERROR" >&2; exit 2; }
    if [ ! -e "$file" ] && [ ! -L "$file" ]; then
      # No backlog file at all: this home records no captain calls, so the task
      # is absent from it rather than held. A record that EXISTS but cannot be
      # read is a different state and still leaves by the exit 2 paths below,
      # because that one may hide a live hold.
      [ "$distinguish_absent" = 0 ] || return 3
      return 1
    fi
  fi
  fm_tasks_axi_compatible || { printf 'fm-captain-hold: compatible tasks-axi is required\n' >&2; exit 2; }
  if fm_backlog_row_probe "$data" "$id"; then
    state=${FM_BACKLOG_ROW_STATE%% *}
    if [ "$state" != "done" ] && [ "$FM_BACKLOG_ROW_HOLD_KIND" = captain ]; then
      if [ "$identity" -eq 1 ]; then
        task_show "$id" || {
          printf 'fm-captain-hold: captain call %s is open but its record could not be read\n' "$id" >&2
          exit 2
        }
        show=$TASK_SHOW_OUTPUT
        shown_body=$(show_field "$show" body)
        printf '%s#%s\n' \
          "$(body_hold_set_timestamp "$(decode_shown_value "$shown_body")")" \
          "$(resolution_record_count "$shown_body")"
      fi
      return 0
    fi
    return 1
  fi
  if [ "$FM_BACKLOG_ROW_RESULT" = not_found ]; then
    [ "$distinguish_absent" = 0 ] || return 3
    return 1
  fi
  printf 'fm-captain-hold: %s\n' "$FM_BACKLOG_ROW_ERROR" >&2
  exit 2
}

command_open_prefix() {  # <id-prefix>
  local prefix=${1:-} ids
  [ "$#" -eq 1 ] || { usage >&2; exit 2; }
  case "$prefix" in
    ''|*[!A-Za-z0-9._-]*)
      printf 'fm-captain-hold: id prefix must be a non-empty privacy-safe slug: %s\n' "$prefix" >&2
      exit 2
      ;;
  esac
  fm_tasks_axi_compatible || { printf 'fm-captain-hold: compatible tasks-axi is required\n' >&2; exit 2; }
  ids=$(open_captain_task_ids) || { printf 'fm-captain-hold: the backlog could not be read\n' >&2; exit 2; }
  printf '%s\n' "$ids" | awk -v p="$prefix" 'index($0, p) == 1 { found = 1 } END { exit found ? 0 : 1 }'
}

command_answered() {  # <task-id> [--title <title>]
  local id=${1:-} rc=0 body want_title='' check_title=0
  [ "$#" -ge 1 ] || { usage >&2; exit 2; }
  shift
  case "$#:${1:-}" in
    0:) ;;
    2:--title) want_title=$2; check_title=1 ;;
    *) usage >&2; exit 2 ;;
  esac
  (command_open "$id" --distinguish-absent) || rc=$?
  case "$rc" in
    0|3) return 1 ;;
    1) ;;
    *) exit 2 ;;
  esac
  task_show "$id" || exit 2
  if [ "$check_title" -eq 1 ] \
    && [ "$(show_field_value "$TASK_SHOW_OUTPUT" title)" != "$want_title" ]; then
    return 1
  fi
  body=$(show_field "$TASK_SHOW_OUTPUT" body)
  body_has_resolution_record "$body" || return 1
  case "$(recorded_resolution_mode "$body" || true)" in
    answered|released|repaired) return 0 ;;
  esac
  return 1
}

# Read one possible hold for command_tracking. Returns 0 for an open captain-held
# task and 1 for a definite no; a failed read stops the command with 2.
TRACKING_BODY=''
TRACKING_OCCURRENCE=''
TRACKING_EXTERNAL=0
tracking_row() {  # <task-id>
  local rc=0 count shown_body
  (command_open "$1") || rc=$?
  [ "$rc" -ne 1 ] || return 1
  if [ "$rc" -ne 0 ] || ! task_show "$1"; then
    printf 'fm-captain-hold: could not read task %s to tell whether it is held for the captain\n' "$1" >&2
    exit 2
  fi
  shown_body=$(show_field "$TASK_SHOW_OUTPUT" body)
  if ! TRACKING_BODY=$(decode_shown_value "$shown_body") || ! count=$(resolution_record_count "$shown_body"); then
    printf 'fm-captain-hold: could not decode the body of captain-held task %s\n' "$1" >&2
    exit 2
  fi
  TRACKING_OCCURRENCE=$((count + 1))
  TRACKING_EXTERNAL=0
  [ ! -e "$(external_path "$(show_field_value "$TASK_SHOW_OUTPUT" id)" "$TRACKING_OCCURRENCE")" ] || TRACKING_EXTERNAL=1
  return 0
}

command_tracking() {  # <task-id> <key>
  local origin=${1:-} key=${2:-} id f recorded occurrence stored origin_id='' external=''
  [ "$#" -eq 2 ] || { usage >&2; exit 2; }
  (validate_slug task-id "$origin"; validate_slug key "$key") || exit 2
  # A home with no data directory records no captain calls.
  [ -e "$DATA" ] || [ -L "$DATA" ] || return 1
  # Remember the verdict here, so the per-row subshells do not probe again.
  fm_tasks_axi_compatible || true
  for id in "$key" "$(legacy_hold_id "$origin" "$key")"; do
    tracking_row "$id" || continue
    if [ "$TRACKING_EXTERNAL" = 1 ]; then
      external=${external:-$id}
      continue
    fi
    printf '%s\n' "$id"
    return 0
  done
  for f in "$STATE"/captain-hold-origin-key/*-[0-9]*; do
    [ -f "$f" ] || continue
    recorded=$(cat "$f") || { printf 'fm-captain-hold: could not read %s\n' "$f" >&2; exit 2; }
    [ "$recorded" = "$key" ] || continue
    id=${f##*/}
    occurrence=${id##*-}
    id=${id%-*}
    tracking_row "$id" || continue
    [ "$occurrence" = "$TRACKING_OCCURRENCE" ] && [ "$TRACKING_EXTERNAL" = 0 ] || continue
    stored=$(body_hold_origin "$TRACKING_BODY")
    if [ -n "$stored" ] && [ "$stored" != "$origin" ]; then
      [ -n "$origin_id" ] || origin_id=$(task_identity "$origin") || exit 2
      stored=$(task_identity "$stored") || exit 2
      [ "$stored" = "$origin_id" ] || continue
    fi
    printf '%s\n' "$id"
    return 0
  done
  [ -n "$external" ] || return 1
  printf '%s\n' "$external"
  return 3
}

case "${1:-}" in
  hold) shift; command_hold "$@" ;;
  answer) shift; command_answer "$@" ;;
  answers) shift; command_answers "$@" ;;
  reconcile-requests) shift; command_reconcile_requests "$@" ;;
  bind) shift; command_bind "$@" ;;
  unbind) shift; command_unbind "$@" ;;
  binding) shift; command_binding "$@" ;;
  complete) shift; command_complete "$@" ;;
  verify) shift; command_verify "$@" ;;
  open) shift; command_open "$@" ;;
  open-prefix) shift; command_open_prefix "$@" ;;
  answered) shift; command_answered "$@" ;;
  tracking) shift; command_tracking "$@" ;;
  diverged) shift; command_diverged "$@" ;;
  handed-back) shift; command_handed_back "$@" ;;
  defaults-due) shift; command_defaults_due "$@" ;;
  cutoffs-due) shift; command_cutoffs_due "$@" ;;
  page) shift; command_page "$@" ;;
  relay-pages) shift; command_relay_pages "$@" ;;
  reconcile) shift; command_reconcile "$@" ;;
  pr-policy) shift; command_pr_policy "$@" ;;
  settle-pr) shift; command_settle_pr "$@" ;;
  phases-open) shift; command_phases_open "$@" ;;
  -h|--help) usage ;;
  *) usage >&2; exit 2 ;;
esac
