# Claude worker context verification

Audience: maintainer verification.

This record supports the Claude worker context settings owned by [`../../bin/fm-claude-worker-context-lib.sh`](../../bin/fm-claude-worker-context-lib.sh) and described in the Claude adapter's "Worker context" section ([`../../.agents/skills/harness-adapters/references/harness/claude.md`](../../.agents/skills/harness-adapters/references/harness/claude.md#worker-context)).
The spawn tests prove the launched `--settings` JSON is correct; this record proves Claude Code acts on it.

## Live check

Verified 2026-12-02 with Claude Code 2.1.334 and model `claude-haiku-5-5`, run from a Firstmate worktree under a 90-second deadline, with no tools used and nothing written.
Treated run: `claude -p --model claude-haiku-5-5 --dangerously-skip-permissions --settings '<settings>' '<question>'`, where `<settings>` is the `fm_claude_worker_context ship` output merged with `{"feedbackDrafts":"off"}`, giving the keys `claudeMdExcludes`, `env`, and `feedbackDrafts`.
Control run: the same command without `--settings`.
Question: `Answer with only yes or no, then one short sentence. (1) Do your loaded instructions contain the exact line "You are the first mate."? (2) Roughly how many skills are listed in your available-skills list, and are their descriptions present or truncated? Do not use any tools.`
Treated result: (1) no; (2) about 83 skills listed, only some with descriptions and the rest as bare names.
Control result: (1) yes; (2) about 83 skills listed, with full descriptions.

## Conclusion

The inline `env` budget reaches the session and truncates skill descriptions while keeping every skill name.
`claudeMdExcludes` keeps the supervisor `AGENTS.md` out of a Firstmate-lineage worker.
The evidence is the model's own report, so it proves the behavior, not exact token counts.

## Refresh

This check is manual and does not run in CI.
Repeat the treated and control runs after a Claude Code upgrade.
