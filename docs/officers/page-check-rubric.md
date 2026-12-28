# Page-check officer rubric

This is the page-check officer's rubric: what it treats as work, how it scores it, what it starts by itself, and what it only files.
Lee reads and edits this file, and `bin/fm-officer-page-check.py` reads the lines under "Settings the code reads" on every run.
A rubric can only narrow what the code allows.
The reserved classes below are fixed in the code, so no line here can admit one.

## What counts as work

- A defect on a fleet-app page: something the page shows that it should not, or fails to show.
  Every open finding is one line on its page's bundle, keyed by its kind, page and object, so the same defect is the same line every run.
- `standing-rule`: a card or suggestion Lee is shown that a standing rule in `data/captain-shared.md` already settles.
- `stale-card`: a shown card past its snooze date (a card snoozed to a future date is not checked until its snooze ends), unanswered for a week (a card in the Later band is parked on purpose and is not aged), already answered, naming a closed PR or a merged PR whose opening ask is to merge, review, approve or release a hold on that PR (not a production or activation action on it, however worded), or whose status line was settled elsewhere.
- `shown-after-done`: a card shown although its record was settled by a captain answer or is closed in the app's own card record.
- `page-old`: a page older than its normal cadence allows, a failing job on the Runs page, a Runs job whose latest finished run has no summary (a run still in progress is not itself judged, and a job that never ran is not flagged), or a page that is unreachable, unreadable or never published.
  The failing `nightly-e2e` job is the exception: it is red whenever any test fails, so its finding names the open per-failure nightly E2E and flaky-test bundles of teams PC and FLEET and files no item of its own.
  So is a failing `post-pile-specs` job whose latest finished run says only that tests failed on staging (the run's own words for a red run, or for a tick that is still red and gives a listed harmless reason for not testing again, such as a staging tip that was already tested or a wait for another run, a gate or a release): it stays in the digest with the route "Slarti: find the cause of the failed spec" and files no item, bundle line or start request.
  A run that is INVALID or missed, a tick that could not look at staging, or a summary that is blank or not recognized, is a broken job and is filed and started as for any other job.
- `commitment-unproven`: a row in a home's standing-commitments register (`data/standing-commitments.json`, owned by `bin/fm-commitment.sh`) that is not retired and that `bin/fm-commitment.sh` rates red: an enforcement point that is missing, or is `memory` or `none` with no outcome check, a verification that finds nothing, or an outcome check that fails. A row is green only from a passing outcome check or a tested refusal, never because a file exists; an amber row (watched but unproven, for example an unread check) is listed in the digest and files nothing.
  A row with only a memory note is not enforced, so it is red.
  The evidence says which part failed.
- `commitment-unrecorded`: a status line from the last 48 hours in any read home that says "from now on", "every time" or "standing" about the home's own behaviour (quoted words, a list of the trigger terms joined by "or", "outstanding", the Linear Standing label and a rule id do not count) and carries no `[commitment=<id>]` mark naming a recorded row.
  A second mate's line copied into its parent's `state/<mate>.status` counts once, in the mate's own home.
  Its finding names the home, task and time, never the line's words.
- `linear-new-item-incomplete`: a Linear item in team FLEET or PC created in the previous 24 hours that is missing a priority, a code location, or an estimate when its team enables estimates.
  A code location is a filled-in `Location:`, `Location unknown:` or `File:` line in the description, a `Location` or `Code location` Markdown heading with a non-blank line under it before the next heading, or a bullet that names a file in the list directly under a `Files to read first:` line, the form the bug sweeper writes.
  A file named there needs an extension, so a bare `Makefile` does not count.
  One list call within the existing Linear budget samples up to 100 items daily, including completed and canceled items.
  The digest names each sampled item's missing fields and reports if the sample is limited or unavailable.
  This finding is report-only and never files, updates, or starts a Linear item.
- Other findings follow the shared [filing rules](contract.md#file), so their found count can grow while the finding remains open.
- Not work: a live decision (a card that names a merged PR but asks for something else, such as a Linear status or a production action, or a routing acknowledgement that is not a captain answer), which the officer never flags.

## How severity and priority are scored

| Finding | Linear severity |
|---|---|
| A page that is unreachable, unreadable or never published, or an unreadable Runs page or app health | high |
| A standing commitment with no enforcement or no proof (`commitment-unproven`) | high |
| A page past its normal cadence, a failing job, a finished run with no summary, a page with no publish time, a card shown after it was settled, a status line that makes a commitment with no recorded row (`commitment-unrecorded`) | medium |
| A card a rule settles, or any other stale card | low |

- Linear priority follows severity: high is High, medium and low are Medium.
  Nothing is critical, because a stale page is never an outage.
- The found count is a priority lever: score = severity weight x log2(1 + found), with weights critical 8, high 4, medium 2, low 1.
  The found count is the number of days the finding was seen, kept on the Linear item's `Found:` line.
  The score orders what is filed and what starts, and the digest shows each finding's found count and score.

## Where findings are filed

- A commitment finding is filed on the `Standing commitments` page's bundle; its item names the row by home and id and never carries the commitment's text or a status line's words.
- Team FLEET (fleet work: [contract](contract.md#file)), Type Bug, no Source, area label or project, because team FLEET has none; the officer's identity is in each item's fingerprint marker and description.
- Each page's findings share one [bundle](contract.md#bundles), grouped by route.
- Duplicates, recurrences, and the call budget follow the shared [filing rules](contract.md#file).
- A line carries the page, the kind, the object id and the severity, under its route; an older single item's body carries the page, the kind, the object id, the evidence and the route.
  It carries no card question or answer, because Linear is third-party storage; the card is named by its id.

## Closing its own items

This is the one close any officer makes (Lee, main chat, 2026-11-12), and [the contract](contract.md#file) names it as the single exception.

- It covers only a single item this officer filed itself: its body opens with the officer's own `Filed by the page-check officer` line, carries its `Kind` line and its own `page-check-fp` marker for that finding, and is not a bundle.
  A person-authored item, an edited-into-another-shape item and a bundle are never closed.
- It never closes an item that's already closed, started, assigned, or in a reserved class.
- Rule (a), card settled: a `standing-rule`, `stale-card` or `shown-after-done` item closes at once when its finding is gone from the check and the Captain's Log no longer shows the card it names.
- Rule (b), not recurred: any item, a `page-old` one included, closes when its finding was absent from this check and the check before it.
  A check counts only if the page the finding concerns was read in it, so an unreachable app never closes anything, and, for a card finding, every input its kind needs was read too: the standing rules file for `standing-rule`, every PR the cards name for `stale-card`, and the app's card records for `shown-after-done`; a Captain's Log with no card list counts for no card finding.
  For a commitment finding every local home's register must have been read (a missing register is empty, an unreadable one counts for nothing), and a check in which one of a row's outcome checks was unread counts for nothing toward that row's own item, while every other item still counts it.
  A check in which the finding is present clears its count, even when filing stopped early.
- A close whose comment landed but whose move to Done failed retries only the move, so an item never gets a second close comment.
- A `page-old` item closes on rule (b) only.
- Each close posts one comment first (`Closed by the page-check officer: card <id> settled at <time>.` or `... not recurred in two checks: <check keys>.`) and then moves the item to Done.
  The comment and the move count against the Linear call budget.
- Without `writes: linear` nothing is closed.
- A finding that returns follows the shared [recurrence rule](contract.md#file).

## What starts by itself

- A `page-old` or `shown-after-done` finding starts once its item exists and its score reaches the minimum below: a high finding on first sight (4 at found 1), a medium finding at found 3.
- The request goes to the Quartermaster, who owns the fleet repositories; fleet-app merges stay with Slarti through the existing merge handoff.
- A request is repeated on every run of the same day until the day ends, and a later day never asks twice.
- A page-old or shown-after-done finding is a bug in fleet code, so once its item exists its bad pattern is remembered once: the kind and the page or Runs job as the anti-pattern and the route as the safe form, with no timestamps and never a card's id or words.
  A pattern goes to the Quartermaster in one batched pattern-memory start request and in the digest's `patterns` for memory capture once the same defect has been seen on at least two findings (another card or page sighting raises the count); a repeat of the same finding adds no second line.
  `standing-rule` and `stale-card` findings are not bug patterns and are never remembered, and neither is a page-old finding routed `page owner: fix the job` (a failing job restates a stale run, not a code anti-pattern).

## What only files, and holds for Lee

These never start by themselves, whatever the score:

- `standing-rule` and `stale-card` findings: the card is cleared by cl-keeper, and the rule is Lee's, so the officer never starts a fix for either.
- `commitment-unproven` and `commitment-unrecorded` findings: the owner home enforces, records or retires the commitment, so the route is `owner home: enforce or retire the commitment` and the officer never starts work for either.
- The seven reserved classes: payments or billing, legal text, product decisions, member-facing copy, credentials, production actions and data-rewriting changes.
  The check judges what the started fix would change, so it reads the finding's own kind, page, evidence and route, and the object id only when the object is the fix target (a page or a Runs job), never a card's id or question:
  a settled card asking for a production deploy that the app re-shows is a fleet-app page fix, and starts like any other.
  A finding whose own fix is in a reserved class is still filed, and the digest carries one keyed needs-decision line for the run.

## Settings the code reads

These lines can narrow the code's allowances and nothing else.
A value the code does not allow is ignored and named as a coverage gap.
`start-min-score` can be raised above 4 and never lowered.
A missing rubric means nothing starts, and the run says so.
Page-old and shown-after-done findings are filed as bugs, so pattern memory is on, as Lee asked for bugs: "for bugs and code review findings, the specific bad pattern should be remembered so it is not repeated" (main chat, 2026-11-05T18:06:23Z).

- start-severities: high, medium
- start-sources: page-old, shown-after-done
- start-min-score: 4
- pattern-memory: on
- hold-classes: payments-billing, legal, product, member-copy, credentials, production-actions, data-rewriting
