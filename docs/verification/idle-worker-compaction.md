# Verification: idle worker compaction

Evidence for the Claude Code behaviors that idle worker compaction depends on.
[Idle worker compaction](../configuration/supervision.md#idle-worker-compaction-configidle-worker-compact) owns the switch and the settings; this record owns what was checked and what is still unproven.
Because two of the three behaviors below are not proven for a typed `/compact`, the feature ships off by default.

## Method

The evidence was read on the maintainer's MacBook on 2026-12-02.
Only structure was read under `~/.claude/projects`: key names, record counts, and directory names.
No message content was read or recorded.
No live trial typed `/compact` into a worker pane.

## Assumption 1: a compaction leaves a boundary record in the session transcript

Confirmation and the double-compaction guard look for a `type=system`, `subtype=compact_boundary` record in the worker's session `.jsonl`.

- Verified for the record shape.
  168 such records exist under `~/.claude/projects`.
  Their keys are `compactMetadata`, `content`, `cwd`, `entrypoint`, `gitBranch`, `isMeta`, `isSidechain`, `level`, `logicalParentUuid`, `parentUuid`, `sessionId`, `sessionKind`, `slug`, `subtype`, `timestamp`, `type`, `userType`, `uuid`, and `version`.
- Not verified: that a `/compact` typed into a worker pane appends its record to the same `.jsonl` the pass reads.
  These records come from existing sessions, not from a controlled typed trial.

## Assumption 2: the worktree path maps to the project directory

The pass finds a worker's transcript in the `~/.claude/projects` directory named after its worktree path, with every non-alphanumeric character turned into a dash.

- Verified for a treehouse path.
  The directory `-Users-leestutzman--treehouse-firstmate-gilligan-c050d9-3-firstmate-gilligan` exists for the worktree `/Users/leestutzman/.treehouse/firstmate-gilligan-c050d9/3/firstmate-gilligan`.
- Not checked: very long paths or symlinked worktrees.

## Assumption 3: a typed `/compact` leaves the busy record idle

The busy record must not stay `busy` after the compaction, so the worker's `UserPromptSubmit` hook must not fire for `/compact` without a matching `Stop`.

- Unverified.

## Follow-up

FLEET-394 tracks the live lab trial that settles assumption 1 for a typed `/compact` and assumption 3, and the decision to turn the feature on by default.
