# Harnesses

Part of the [configuration reference](../configuration.md).

## Harness support

claude, codex, opencode, pi, pi-signed, grok, kimi, cursor, and omp are empirically verified for crewmate and secondmate launches; gemini is verified for crewmate and scout launches only.
[Requirements](#requirements) lists the verified primary harnesses.

### Requirements

- A verified primary agent harness: Claude Code, Grok, Pi, `pi-signed`, Oh My Pi (`omp`), Codex, OpenCode, Cursor Agent CLI, or Antigravity CLI (`agy`).
- Git and the GitHub CLI, authenticated through `gh auth login`.
- The CLI and dependencies for your selected runtime backend; tmux is the reference default.

The first mate detects supported missing or outdated tools and offers their install or upgrade after you approve.
Backend-specific setup is linked in [Related documentation](built-in-skills.md#related-documentation).

### Recommended harnesses

**Claude Code, Grok, and Pi are equal co-primary recommendations** for running the primary firstmate session, with `pi-signed` supported as Pi's distinct signed-wrapper identity.
Claude Code uses tracked Stop and StopFailure hooks for [tokenless watcher re-arm and rewake](../watcher-continuity.md#claude-stop-hook), including API-error turn ends, Grok uses background-notify wake cycles, and Pi uses its tracked primary watcher extension.
All three have verified turn-end guard paths when launched with their documented setup.
Pick whichever one matches your subscription and workflow.

Oh My Pi (`omp`), a Pi fork, is verified as a primary with the same extension-owned watcher model as Pi and a stronger turn-end guard: its blocking `session_stop` hook compels a continuation instead of requesting one.
Codex and OpenCode are also verified and supported as primary harnesses.
Codex uses bounded foreground checkpoints by default and offers a [model-free native Stop park](supervision.md#codex-native-stop-park-configcodex-stop-park).
OpenCode uses a TUI plugin.
Cursor Agent CLI is verified as a primary too, using a tracked project-scope `.cursor/hooks.json` whose `stop` hook parks on the watcher between turns, closest in shape to Claude Code's.
Launch it with `--trust`, or none of its project hooks load; it also has no turn-end hook in headless `cursor-agent -p`, so run the primary session interactively.
Antigravity CLI (`agy`) is verified as a primary too, using a tracked project-local `.agents/hooks.json` whose Stop hook parks on the watcher between turns like Cursor's by default and offers an opt-in background rewaker (`config/agy-async`) so the session idles between turns like Claude Code's; see [its supervision protocol](../supervision-protocols/agy.md).

### Install and launch

```sh
gh auth login
git clone https://github.com/kunchenguid/firstmate
cd firstmate
```

Then launch a supported harness from the checkout; [AGENTS.md](../../AGENTS.md) takes over from there:

**Claude Code**

```sh
claude
```

**Grok**

```sh
grok --trust
```

**Pi**

```sh
pi
# or, when the signed wrapper is installed
FM_PI_HARNESS=pi-signed pi-signed
```

**Oh My Pi**

```sh
omp
# or, when starting from inside a Claude Code pane
FM_OMP_HARNESS=omp omp
```

Start `omp` with this checkout as its working directory: it auto-discovers the tracked `.omp/extensions/*.ts` files with no trust dialog, and naming them with `-e` as well would load each twice.

For Grok, `--trust` is needed once per clone so project hooks and the turn-end guard load; `/hooks-trust` inside Grok works too.
For Pi, approve the project trust prompt once per clone on first launch so the tracked `.pi/extensions/*.ts` files auto-load.
The `/calm` toggle on Pi, and on Claude Code behind its default-off early-access function-hooks flag, hides supported transcript chrome, including canonically classified Firstmate operational user rows, and uses a Calm-only animated working presentation, a boat during active runs by default or, on Pi, the ambient spaceship that `config/calm-ship` selects, while preserving all model context and session data.
Calm changes only presentation, not the user-role delivery, ordering, authority, persistence, or exports of the operational inputs it hides.
The preference persists for the effective Firstmate home, and toggling it off restores ordinary rendering.
[Calm's current behavior and supported limits](../calm.md) are separate from its [version-scoped maintainer evidence](../calm-mode-feasibility.md).
Pi's `/supervision-model` command pins a cheaper model and a shallower reasoning effort for the supervision branch alone, from the eligible models and thinking levels Pi itself reports, and with no pin the branch normally follows your own conversation's model and effort; see the [configuration schema](supervision.md#pi-supervision-branch-model-and-effort-configsupervision-branch-model-configsupervision-branch-effort).

### Example request

```text
> ahoy! look at my github project xyz, then fix the flaky login test and add dark mode

# firstmate checks its toolchain (asking your consent before installing or upgrading anything),
# clones the project under projects/ and spawns two isolated workers in the active backend.
# Minutes later:

  PR ready for review, captain: https://github.com/you/xyz/pull/42
  (fix flaky login test - risk: low - CI green)

> alright merge it
```

### More backends

Setup guides for tmux (the default) and every other supported backend (herdr, zellij, Orca, cmux, Paseo, Rex, T3 Code, tern, hc) are linked in [Related documentation](built-in-skills.md#related-documentation).

A ship crewmate or a secondmate also needs wired safety hooks, so by default `fm-spawn.sh` refuses one on most of these harnesses; [Safety-hook capability](#safety-hook-capability) owns that rule.

### Harness restrictions and credentials

`fm-spawn.sh` refuses kimi on cmux and Orca at preflight, because answering Kimi's folder-trust dialog needs a verified viewport-only capture those backends lack; [its adapter reference](../../.agents/skills/harness-adapters/references/harness/kimi.md#readiness-gated-start) owns the trust-dialog handling.
It also never answers a Kimi folder prompt that announces project MCP servers, pages what trusting would activate, or is collapsed for a short terminal, so no project MCP server starts without a consent decision that covers it; the launch fails with that reason, and the same adapter reference owns the exact rules.
A cursor secondmate or primary runs the tracked project-scope `.cursor/hooks.json` in its own home and must be launched with `--trust`, or no project hook loads; [`docs/supervision-protocols/cursor.md`](../supervision-protocols/cursor.md) owns its supervision protocol.

Cursor typed-submit confirmation is verified on tmux and Herdr only.
On Zellij, cmux, Orca, Paseo, and tern a typed-plane Cursor send (a harness-native invocation or an explicit backend target; ordinary text steers ride the durable inbox and exit 0 at enqueue) lands, but `fm-send` reports delivery unconfirmed and exits non-zero because their shared submit core does not consult the busy footer; [runtime backend verification](../verification/runtime-backends.md#cursor-agent-cli) owns the evidence and transcript-state boundary.

### Safety-hook capability

`fm-spawn.sh` refuses a ship task or a secondmate (spawn or relaunch) on a harness that has no wired safety hooks (the deletion, secret, push, and gate guards), because the fleet rules limit such a harness to a read-only scout; the refusal names a hooked harness, and a scout is never refused by this rule.
[`bin/fm-harness-safety-lib.sh`](../../bin/fm-harness-safety-lib.sh) owns the built-in table: claude, codex, and agy are hooked, pi, pi-signed, omp, and kimi are not, and every other harness defaults to not hooked until a harness reference records its guards.
A home states its own answers in `config/harness-safety-hooks`, one `<harness> yes|no` line each (exact harness names only, no wildcard), where blank lines and `#` comments are ignored and the last matching line wins.
A raw launch command names no verified adapter, so it counts as not hooked unless a `config/harness-safety-hooks` line for its harness name says `yes`.

muse is verified for crewmate and scout launches ONLY, and `fm-spawn.sh` refuses it for a secondmate, because muse ships no usable hook surface for a primary session's turn-end supervision; [`docs/verification/muse.md`](../verification/muse.md) owns that evidence.
muse also needs a worker-reachable credential before spawning, and the portable fleet path is the `<config>/muse/auth.json` credential stored by `muse login`, because a caller-only `META_API_KEY` does not cross a long-lived backend daemon.

gemini is likewise refused for secondmates because it has no primary supervision protocol; [its adapter reference](../../.agents/skills/harness-adapters/references/harness/gemini.md) owns the credential precondition, canonical-launch wiring, and raw-launch limitations.
rovo is likewise verified for crewmate and scout launches ONLY, refused for a secondmate for the same reason - no turn-end hook and no primary supervision protocol; [`docs/verification/rovo.md`](../verification/rovo.md) owns that evidence, including the OAuth token's silent background refresh from a stored refresh token and both tmux and herdr pane liveness (herdr placement is verified live, with a Herdr-side agent-detection gap left open for recovery classification).

An agy secondmate or primary runs the tracked project-scope `.agents/hooks.json` in its own home, and `bin/fm-spawn.sh` pre-registers a secondmate home in agy's workspace trust store through `bin/fm-agy-trust.sh`; [`docs/supervision-protocols/agy.md`](../supervision-protocols/agy.md) owns its supervision protocol and [`docs/verification/agy.md`](../verification/agy.md) owns the evidence.
Create the empty, home-local `config/agy-async` file to opt an agy primary or persistent secondmate home into the detached background rewaker (`bin/fm-agy-rewake.sh`) so the CLI returns to its idle composer between turns instead of holding the synchronous Stop-hook park.
The feature is off when `config/agy-async` is absent, is not inherited by secondmate homes, and removing the file returns the next cycle to the default synchronous Stop-hook park.

kiro (Kiro CLI, V2 engine only) is likewise verified for crewmate and scout launches ONLY, refused for a secondmate because it has no primary supervision protocol; it is claude-shaped, so its per-task turn-end and busy hooks live in a firstmate-owned agent config the spawn writes under `state/<id>.kiro-home` and reaches by relocating `KIRO_HOME` (never the worktree's own `.kiro/`), with the `--trust-all-tools` modal suppressed by a seeded `chat.disableTrustAllConfirmation` setting; [`docs/verification/kiro.md`](../verification/kiro.md) owns that evidence, and the v3/KAS engine is out of scope and unsupported on Amazon Linux 2.
A kiro hook command must be one unquoted token, so a kiro spawn refuses before launch when that per-task home path contains whitespace or a shell-special character (such as a quote or `$`) and asks for an `FM_HOME` or `FM_STATE_OVERRIDE` free of them.

devin is verified for crewmate and scout launches only; a secondmate is refused because Devin has no verified primary supervision protocol.

Its private worker config disables Claude Code imports (including the captain's hooks) and, unless the home sets `config/keep-ai-trailers` (see "Commit attribution"), Devin commit attribution without editing user or project config; [`fm-devin-config.sh`](../../bin/fm-devin-config.sh) owns these enforced settings and [Devin verification](../verification/devin.md) owns the live evidence and observed model availability.

cortex (Snowflake's Cortex Code) is likewise verified for crewmate and scout launches only; a secondmate is refused because Cortex has no verified primary supervision protocol.
It runs only on the tmux and Herdr backends; a zellij, cmux, orca, paseo, rex, or t3code launch is refused because those backends supply no Cortex pane identity to prove its titled composer empty.
Its busy-state and turn-end hooks reach the worker through a private per-task plugin directory passed with `--plugin-dir`, so no user or project Cortex or Claude config is edited; [`fm-cortex-plugin.sh`](../../bin/fm-cortex-plugin.sh) owns it and teardown removes it.
The launch clears `CLAUDECODE` so Herdr's Claude integration hook cannot claim the pane, and it uses `--dangerously-allow-all-tool-calls`, which also skips the project trust dialog without recording the project in Cortex's trust file.
Cortex loads Claude-compatible hook files with no switch to disable the import, so a worker in a project with Claude hooks runs them.
[Cortex verification](../verification/cortex.md) owns the live evidence, the Herdr pane-claim behavior, and the unverified items.
abacusai (the Abacus AI CLI) is verified for crewmate and scout launches only; a secondmate is refused because it has no verified primary supervision protocol.
It runs only on the tmux and Herdr backends, and a home with `config/launch-env-allowlist` is refused as a precaution, because that file starts the worker under `env -i`, which is not verified safe for the abacusai login.
Its busy-state and turn-end hooks reach the worker through a private per-task settings file passed with `--settings`, so no user or project abacusai config is edited, and the launch clears `CLAUDECODE` and every `CLAUDE_CODE_*` variable in the pane.
It launches untrusted: Firstmate never answers abacusai's workspace-trust dialog, and the spawn fails and closes the pane when that dialog renders.
`--model` takes the display name abacusai shows on its status line, and the spawn is refused when the status line names any other model, because abacusai silently runs an unknown model name on its default router; abacusai has no effort setting, so `--effort` is recorded and omitted.
[The adapter reference](../../.agents/skills/harness-adapters/references/harness/abacusai.md) owns the launch facts and [abacusai verification](../verification/abacusai.md) owns the live evidence, the unverified items, and the standing screen-reading debt.
commandcode (Command Code) is verified for crewmate and scout launches only; a secondmate is refused because Command Code has no verified primary supervision protocol.
It runs only on the tmux and Herdr backends; a zellij, cmux, orca, paseo, or tern launch is refused because those backends supply no Command Code pane identity, without which its idle composer placeholder never reads empty and steering stalls, and a rex launch is refused until Command Code is live-verified there.
Its busy-state wiring is a tracked mod loaded per process with `--mod`, so no user or project Command Code settings are edited; [its adapter reference](../../.agents/skills/harness-adapters/references/harness/commandcode.md) owns the launch facts and [Command Code verification](../verification/commandcode.md) owns the live evidence.

Hermes Agent is verified for crewmate and scout TUI launches on tmux only; primary and secondmate use and other backends are refused.
Its native profile selects the model and reasoning, and the profile's own gateway may run only if it is idle at dispatch.
The [Hermes adapter reference](../../.agents/skills/harness-adapters/references/harness/hermes.md) owns operating limits, [`fm-spawn.sh`](../../bin/fm-spawn.sh)'s header owns the per-spawn profile flag, and [Hermes verification](../verification/hermes.md) owns live evidence.

quarscope (QuarScope Harness) is verified for crewmate and scout TUI launches on tmux only; primary and secondmate use and other backends are refused.
Its interactive TUI runs `--tui --allow-shell --no-auto-skills` with the per-task channel directories granted through repeatable `--add-dir`, a firstmate-owned `QUARSCOPE_DATA_DIR` under `state/`, and the brief pointer as the positional prompt.
A `QUARSCOPE_LIFECYCLE_HOOK` command translates QuarScope's `turn_start` and `turn_end` events into the generation-bound busy record and the watcher's turn-ended notification, and `--model` passes the selected model id through to the active OpenAI-compatible backend.
QuarScope has no effort setting, so `--effort` is recorded and omitted; a home with `config/launch-env-allowlist` is refused until scrubbed-environment launch is verified.
[The adapter reference](../../.agents/skills/harness-adapters/references/harness/quarscope.md) owns operating facts and [QuarScope verification](../verification/quarscope.md) owns live evidence.

Polytoken is verified for crewmate and scout launches only; [its adapter reference](../../.agents/skills/harness-adapters/references/harness/polytoken.md) owns the operating contract and [verification record](../verification/polytoken.md) owns the live evidence.
It has no primary or secondmate supervision protocol.
The launch generates a private per-task config directory that mirrors the operator's provider/model configuration and enforces unattended permissions without modifying global configuration.
The first-start license dialog requires an operator decision and is never accepted automatically.

### Verification and primary supervision

New harnesses get verified through a supervised trial task before joining the set.
The verified adapter evidence - each harness's busy-state source, interrupt and exit behavior, skill-invocation syntax, and per-harness quirks - lives in the skill tree rooted at [`.agents/skills/harness-adapters/SKILL.md`](../../.agents/skills/harness-adapters/SKILL.md).

The executable interrupt and exit mechanics live in [`bin/fm-control-lib.sh`](../../bin/fm-control-lib.sh), and [`docs/agent-control.md`](../agent-control.md) owns their lifecycle-control architecture.
Launch mechanics, including the verified command templates, live in [`bin/fm-spawn.sh`](../../bin/fm-spawn.sh).
A Claude worker's launch brief is published as an operational record in the receiving home's state and delivered as a printable doorbell; if publication fails, the spawn reports the failure and launches nothing rather than sending a marker that Claude Code would strip.
Other harnesses retain the typed operational-marker launch path.

Pi-family launches adapt the regular-TUI safeguard to the installed CLI's capabilities; [`fm-spawn.sh --help`](../../bin/fm-spawn.sh) owns the exact version-safe launch mechanics.
Enabled primary-session turn-end guard integrations are tracked as repo-level hook files and documented in [`docs/turnend-guard.md`](../turnend-guard.md).

Kimi remains outside the primary turn-end guard integrations; [`docs/turnend-guard.md`](../turnend-guard.md#compatibility-limits) owns its separate captain-approved crew wake hook.
Primary-session watcher wake protocols are rendered at session start by [`bin/fm-supervision-instructions.sh`](../../bin/fm-supervision-instructions.sh) from [`docs/supervision-protocols/`](../supervision-protocols/).

Claude uses [hook-owned tokenless re-arm cycles](../watcher-continuity.md#claude-stop-hook), Cursor's stop hook parks on the watcher, Grok uses background-notify cycles, Codex selects its mode under the [native Stop park policy](supervision.md#codex-native-stop-park-configcodex-stop-park), Pi and pi-signed use the same two tracked primary extensions, omp uses its own two tracked `.omp/extensions/` files with a blocking `session_stop` turn-end hook, and OpenCode uses its TUI plugin.

### Choose the worker harness

`config/crew-harness` is a local, gitignored file containing one adapter name for crewmate and scout launches.
When pi-signed is selected, Firstmate preserves `FM_PI_HARNESS=pi-signed` and refuses the launch if the selected executable is unavailable rather than falling back to pi; [`fm-spawn.sh --help`](../../bin/fm-spawn.sh) owns executable resolution and launch mechanics.

Plain Pi launches set `FM_PI_HARNESS=pi`, so a signed primary's environment cannot relabel a plain Pi worker.
When it is absent or contains `default`, crewmates mirror the firstmate's own harness.

### Choose the secondmate harness

`config/secondmate-harness` is a separate local, gitignored file containing the adapter the primary uses to launch secondmate agents, optionally followed by model and effort tokens on the same line. The file belongs to the primary, is not inherited by secondmate homes, and secondmates do not launch secondmates.
Without a `mate <secondmate-id>:` declaration, the first non-empty, non-comment line supplies the default, parsed as `<harness> [<model>] [<effort>]`; later lines and additional tokens retain their legacy ignored behavior.
With an override declaration, at most one non-empty, non-comment line without that prefix supplies the default.
Any number of override lines can pin named secondmates rather than the whole home:

```text
mate <secondmate-id>: <harness> [<model>] [<effort>]
```

Override ids use letters, digits, dots, underscores, and hyphens, and matching is case-sensitive.
A mate line replaces the default line for that exact secondmate id, so raising the default pin cannot migrate a mate the captain pinned separately.
Precedence is the override for that mate's id, then the default line, then `config/crew-harness`, then the primary's own harness.
An override whose harness token is `default` skips the file's default line and falls back to `config/crew-harness`, then the primary's own harness, contributing no model or effort.
Blank lines and `#` comments stay legal anywhere, and a mate line is honored wherever it sits in the file.
In a file that declares an override, a second default line, two overrides for one id, an override with no tokens or more than three, or a `mate` keyword naming an invalid secondmate id is an actionable error: resolution exits nonzero naming the file's line number and prints no token, so malformed pin config cannot resolve to a fallback in silence.
In a file that declares no override, none of that applies: the legacy first-line rule governs, so an existing, already-valid file is read exactly as it was before this grammar existed.

A bare `<harness>` preserves the previous behavior: harness only, with no model or effort launch flag.
When the harness token is absent or `default`, secondmate launch falls back through `config/crew-harness` and then the primary's own harness, and no model or effort is read from that file.

[`fm-harness.sh`](../../bin/fm-harness.sh)'s header owns the resolver commands and optional secondmate-id argument.
Without an id they select the default line only; model and effort output is empty when no token applies.
When the file declares an override, every resolver read validates the whole file, even when no id is supplied or the malformed line concerns another mate.
Every resolution site that knows which mate it is launching passes that id, so spawn, control-plane relaunch, and secondmate restart all land on one decision.
`config/crew-harness` remains a bare adapter-name file and is never parsed for a model.
Changing this pin affects the next secondmate spawn or control-plane relaunch; the relaunch profile rules are owned by [`docs/agent-control.md`](../agent-control.md#transactional-relaunch).
For a separate account choice for one local secondmate, see [per-secondmate account pins](worker-launch.md#per-secondmate-account-pins).
The regression coverage is in [`fm-secondmate-harness.test.sh`](../../tests/fm-secondmate-harness.test.sh), [`fm-control-relaunch.test.sh`](../../tests/fm-control-relaunch.test.sh), and [`fm-secondmate-restart.test.sh`](../../tests/fm-secondmate-restart.test.sh).

### Per-launch overrides and inherited defaults

An explicit harness argument to `fm-spawn.sh` still overrides either config file for that spawn only.
An explicit `--model` or `--effort` overrides the matching token from `config/secondmate-harness`; for a local route, an explicit harness or raw launch command starts with clean model and effort defaults unless those flags are also passed.
An explicit harness also bypasses reading the pin file during spawn or control-plane relaunch, so malformed unused pin configuration cannot block that override. A relaunch supplying explicit `--harness`, `--model`, and `--effort` therefore does not read this configuration.

Remote secondmate routes accept verified harness adapters only and reject raw launch commands.
When `config/crew-dispatch.json` exists, crewmate and scout spawns require an explicit resolved harness instead of automatically falling back to `config/crew-harness`.
Such a spawn also refuses until `bin/fm-dispatch-resolve.sh data/<id>/brief.md` has written that task's record, `data/<id>/dispatch-resolution.json`.
Both paths are under `FM_DATA_OVERRIDE` instead of `data/` when it is set.
When the record is `clear`, the spawn must match its harness, and its model and effort where the record sets them, with no raw launch command, unless `--dispatch-override <reason>` records a task override in `state/<id>.meta` as `dispatch_override=<reason>`.
A model or effort the record leaves empty is not bound, so the documented effort fallback still applies.
When the record is `ambiguous`, `escalate`, `error`, or `off`, the explicit flags from the manual intake are enough.
An `fm-spawn.sh --relaunch` skips this check.

The inherited-local-material contract is owned by [`secondmate-provisioning`](../../.agents/skills/secondmate-provisioning/SKILL.md); its harness-relevant consequence is that a secondmate's own crewmates use the primary's dispatch profiles and static harness value.
Those inherited values are defaults and rules only; `fm-spawn` still permits a consciously chosen explicit runtime outside the config.

`config/secondmate-harness` is not inherited because secondmates do not launch secondmates.

### Installed hooks and launch details

For grok, `fm-spawn.sh` installs one firstmate-owned global turn-end hook under `$GROK_HOME/hooks/`, or `~/.grok/hooks/` when `GROK_HOME` is unset, and drops a per-task `.fm-grok-turnend` pointer in the worktree, with teardown removing the task token and pointer.
For Kimi crews, `fm-spawn.sh` runs `fm-kimi-turnend-hook.sh install`, drops a per-task `.fm-kimi-turnend` pointer in the worktree, and records the matching private registry token for teardown.

Kimi continues to use the captain's normal Kimi home, including the existing config, skills, and memory; Firstmate does not create an isolated Kimi home.
The Kimi installer requires an existing regular non-symlink `~/.kimi-code/config.toml`, `python3` with `tomllib`, and `jq`; it validates but never serializes the captain's TOML and refuses before writing when the config is missing, malformed, or surprising or when either tool requirement is unavailable.

Its `remove` action excises only the marker-delimited Firstmate region and removes Firstmate's hook files.
For Pi and pi-signed secondmate launches, `fm-spawn.sh` starts the selected executable with `-e` pointed at the secondmate home's own tracked `.pi/extensions/fm-primary-pi-watch.ts` and `.pi/extensions/fm-primary-turnend-guard.ts`, both already present from the secondmate home's git worktree, plus the parent home's `state/<id>.pi-ext.ts` busy extension.
Pi-family secondmates can start unattended in Firstmate-seeded homes without accepting project trust manually; [`fm-spawn.sh --help`](../../bin/fm-spawn.sh) owns the capability requirement, session-only approval scope, and older-version fallback, with [regression evidence](../verification/runtime-backends.md#pi-seeded-secondmate-project-trust).

For omp secondmate launches, `fm-spawn.sh` names only the parent home's `state/<id>.omp-ext.ts` busy extension with `-e`: omp auto-discovers the home's tracked `.omp/extensions/` with no trust gate, and naming a discovered file with `-e` as well loads it twice; every omp launch also carries the tracked `.omp/fm-worker-overlay.yml` posture overlay through `--config`, which [`fm-spawn.sh --help`](../../bin/fm-spawn.sh) owns.

For a Claude secondmate, `fm-spawn.sh` writes the busy hooks into the parent home's `state/<id>.claude-settings.json` and passes that file as Claude Code's one `--settings` value.
The same file carries `feedbackDrafts`, the composer-writing plugin override that [the Claude adapter reference](../../.agents/skills/harness-adapters/references/harness/claude.md#composer-ghost) explains, and, unless `config/keep-ai-trailers` is present, the attribution policy every other Claude launch puts in its inline `--settings` JSON.
Claude Code applies `--settings` for that session and does not write the file into the mate home.
A key the file sets overrides the same key in user, project, and local settings.
A key it omits keeps the file-based value, so a `.claude/settings.local.json` already in the home is left untouched.
Hook entries merge across settings files rather than replacing each other, so the home's tracked Stop guard still runs beside these hooks.
The CLI reference documents the one file-or-JSON flag, the settings page documents session precedence, and the hooks page documents the hooks merge: <https://code.claude.com/docs/en/cli-reference>, <https://code.claude.com/docs/en/settings>, <https://code.claude.com/docs/en/hooks>.
[`fm-spawn.sh`](../../bin/fm-spawn.sh) owns the file and the flag.

### Codex automatic approval review

Codex crewmate, scout, and secondmate launches default to `--dangerously-bypass-approvals-and-sandbox`.
The local, gitignored `config/codex-approval-mode` accepts one whitespace-trimmed token: absent or `bypass` retains that default; `approve-for-me` selects `--approve-for-me`.
Malformed values and unreadable files refuse before spawn mutation, and the setting applies to relaunches and is inherited into secondmate homes.
`backend=t3code` always runs Codex at T3's `full-access`, so it refuses `approve-for-me` before mutation; [`t3code-backend.md`](../t3code-backend.md#active-limits) owns that backend limit.
The fallback uses a model reviewer in the workspace-write sandbox, which starts with network access disabled and reviews writes outside the working directory.
It remedies a managed policy that leaves bypass launches with user-reviewed approvals even when its sandbox bypass applies.
Firstmate targets current CLIs rather than detecting versions or emulating older approval flags.
Crew and scout launches first read Codex's hook inventory: with every enabled hook trusted they launch with hooks on, otherwise the ship or scout refuses naming the untrusted hooks; both retain their notification wiring, while secondmates retain their primary-session hooks.
See the [current verification and limits](../verification/runtime-backends.md#codex-automatic-approval-review) for observed task-channel and network access.

## Claude permission mode (config/claude-permission-mode)

The optional local, gitignored `config/claude-permission-mode` selects the permission flag for Firstmate-built Claude command lines: crewmates, scouts, Claude secondmates, and control-plane relaunches.

### Accepted values and refusals

The token is the file's whitespace-trimmed content.

| Token | Launch permission flag |
| --- | --- |
| `auto` | `--permission-mode auto` |
| `bypass` | `claude --dangerously-skip-permissions` |

An absent file defaults to bypass, preserving `--dangerously-skip-permissions` for unconfigured homes.
Auto uses a model reviewer and avoids managed policies that block bypass-permission sessions.
It is selected by an explicit setting or the firstmate-invoked failover below.
Only the permission flag changes between the two modes.
The environment prefix, session settings, model, effort flags, and the task-channel `--add-dir` grant below stay the same in both.

Every Firstmate-built Claude command line, in both modes, also passes `--add-dir` for exactly this task's Firstmate channel directories, resolved to real paths: a secondmate gets the parent home's `state/<id>.inbox` it reads its steers from; a ship or scout worker gets this home's `state/operational-inbox` (its launch record), `state/<id>.inbox` (its steers), `data/<id>` (its brief and report), and the code root's `.agents/skills`.
The grant exists because Claude Code path-checks the Read/Glob/Grep file tools against cwd plus `--add-dir`, and since 2.1.257 the first outside read in `auto` mode parks the pane on a one-time interactive question, while a "Block" answer there writes `permissions.blockReadsOutsideWorkingDirectories` into user settings and then refuses the same reads under bypass too.
It never covers the whole `state/` or anything wider.

Any other value or an unreadable file refuses every spawn from that home, whichever harness it would launch.
This happens before any endpoint, worktree, or task record exists.
The diagnostic names the accepted values; Firstmate never falls back to a permission posture the captain did not choose.

### When changes apply and inheritance

`bin/fm-spawn.sh` reads the file on every spawn and relaunch, so a change takes effect at the next launch without a restart.
Both approval-mode files follow the primary-authoritative [`secondmate-provisioning`](../../.agents/skills/secondmate-provisioning/SKILL.md) inherited-local-material contract.
T3 Code owns its provider command and always uses `full-access`, so `backend=t3code` accepts the default `bypass` posture and refuses `auto` before mutation; [`t3code-backend.md`](../t3code-backend.md#active-limits) owns that backend limit.

The [Claude adapter reference](../../.agents/skills/harness-adapters/references/harness/claude.md) records the permission-mode observations and the distinct startup dialogs.

## Codex permission mode (config/codex-permission-mode)

The optional local, gitignored `config/codex-permission-mode` selects the permission flags for Codex crewmates, scouts, secondmates, and relaunches started by this home.

| File content | Launch permission flags |
| --- | --- |
| Absent or `bypass` | The [Codex approval mode](#codex-automatic-approval-review) flag, `--dangerously-bypass-approvals-and-sandbox` by default |
| `restricted` | `--sandbox workspace-write --ask-for-approval on-request` |

Create the file containing exactly one of the two tokens, optionally followed by a newline.
An absent file preserves the existing launch command.
Restricted mode changes only the permission flags; model, effort, and hook wiring stay the same.
It replaces whichever flag `config/codex-approval-mode` selects, and the task record reports `restricted`, so managed approval failover never treats the launch as bypass.
It grants no additional writable directories, including the shared Firstmate state directory.
Writes outside the worker's worktree, including status reports and steering-inbox acknowledgements, remain subject to operator approval.
Codex `--sandbox workspace-write` also disables network access and does not permit writes to shared Git metadata by default, so `git commit`, `git push`, `gh`, and no-mistakes pipeline steps from a restricted worker likewise stop at an approval prompt.
Choose restricted mode only when that approval workflow is available.

`bin/fm-spawn.sh` reads and validates the setting before any spawn or relaunch mutation, regardless of the selected harness.
Any other content, an unreadable or non-regular file, or a dangling symlink refuses the launch instead of falling back to bypass.
Changes take effect at the next launch without a restart.
The file is not inherited into secondmate homes; configure it separately in each home that should also restrict its own Codex workers.
`backend=t3code` always runs Codex at T3's `full-access`, so it refuses `restricted` before mutation; [`t3code-backend.md`](../t3code-backend.md#active-limits) owns that backend limit.

## Persistent managed-policy failover

After firstmate observes a Codex command-approval prompt under its bypass flag or a Claude managed-policy refusal of a bypass session, it asks the captain for explicit approval to save a lasting worker permission setting and relaunch the worker.
Only after that approval does firstmate invoke `bin/fm-approval-failover.sh`; the script's header and help own the command and recovery mechanics.
There is no automatic detection, polling, startup window, or approval-prompt answering.
The command saves Codex's `approve-for-me` or Claude's `auto` in the owning home's absent mode file, so later launches use the model-reviewed remedy without retrying bypass.
Existing explicit settings are never overwritten, including invalid or empty files, directories and dangling symlinks; a concurrent setting wins too.
To retain a secondmate's remedy across convergence, select it in the primary home under the [inherited-local-material contract](../../.agents/skills/secondmate-provisioning/SKILL.md).
Recovery uses the existing [lifecycle control plane](../agent-control.md), respecting its leases and supported-runtime limits; incomplete recovery is reported with the saved setting and work preserved.
A `backend=t3code` task refuses before any change, because T3 already runs it at `full-access` and its spawns refuse both fallbacks; approve the pending request in T3 Code itself or choose another backend.
Generic login failures do not establish a defeated bypass, and managed hook review remains a separate operator decision.
Neither fallback is unrestricted execution, and Firstmate does not change vendor or security-agent settings.

## Worker tool exclusions (config/crew-exclude-tools)

The optional local, gitignored `config/crew-exclude-tools` hides named tools from this home's ship and scout workers, for example to keep an MCP server's write tools out of reach while its read tools stay available, or to stop sending the schemas of tools a worker never calls with every model request.
The contract is runtime-neutral: a runtime must support hiding the listed tool names or refuse the launch, and a non-empty list is never silently ignored by the launch (Claude name typos are the exception, see [Validation](#validation)).
With no file, or a file with no entries, every launch on every runtime is unchanged.

Create the file with one tool name per line, such as `mcp__<server>__<tool>` for an MCP tool.
Blank lines and lines beginning with `#` are allowed, and surrounding whitespace on a line is trimmed; a trailing comment on an entry line is not allowed.
The file is read from this home's own configuration directory on every launch, so a change reaches the next worker or relaunch without a restart.
It is not in the inherited configuration set, so no other home, including a secondmate home, receives it; create the file in each home that wants it.
It does not apply to a secondmate's own agent, which neither reads nor refuses on it.

### Runtime support

| Runtime | With a non-empty list |
| --- | --- |
| `claude` | Launches with `--disallowedTools '<names>'`, so each listed tool's schema is absent from every model request, not only denied at call time. An entry may also be an MCP server name such as `mcp__<server>`, which hides all of that server's tools. Applies to every ship and scout spawn and relaunch. |
| `pi`, `pi-signed` | Hides listed tool names, MCP tools included, on every ship and scout spawn and relaunch. |
| Every other runtime, and a raw launch command | The launch refuses with an error naming `config/crew-exclude-tools`, because that runtime has no verified way to hide tools. |

An entry may also be the reserved `claude.ai-connectors`, described under [Lean worker tools](#lean-worker-tools-configcrew-opt-in-tools), which turns off automatic claude.ai connector loading for every Claude worker.

A relaunch validates the list and the replacement runtime's support before stopping the running worker, so an exclusion-list refusal preserves the running agent.

### Trimming Claude tool schemas

Claude Code sends every enabled tool's schema with each model call, and a long-lived worker resends them on every turn.
List a tool the workers do not use to remove its schema from that fixed cost, for example `Workflow` or the artifact tools; the measured examples are in `docs/verification/runtime-backends.md`.
To hide a tool only from the tasks that do not need it, list it in [`config/crew-opt-in-tools`](#lean-worker-tools-configcrew-opt-in-tools) instead.
Claude Code can supply a built-in `Artifact` tool when the artifacts MCP server is disallowed, so hide both `mcp__<artifacts-server>` and `Artifact` to remove every artifact schema.
Only a name that matches a tool present in the worker's session has any effect; [Validation](#validation) explains why Claude names go unchecked, so confirm the saving from a worker's first request or `/context`.
The measured effect on a Claude Code 2.1.319 worker launch is recorded in [`docs/verification/runtime-backends.md`](../verification/runtime-backends.md).

### Validation

An entry may use only `A-Z`, `a-z`, `0-9`, `_`, `.`, and `-`.
An entry with any other character, including internal whitespace, a comma, or a `*`, refuses the launch and names the offending entry.
An unreadable or nonregular file, or a path inspection error, also refuses and names the configuration file.
For a new worker, these checks run before its endpoint, local copy, or task record is created; Firstmate never launches with a partial list.
Only exact tool names are accepted, not wildcard patterns.
Firstmate checks syntax and runtime support before launch but never runs `pi mcp list` or otherwise connects to servers to validate names.
Claude workers get no post-launch name check, so a misspelled Claude entry is silently ineffective.
When its first agent run starts, after Pi's startup tool-loading boundary, the worker extension compares the launch's exclusion list with its own loaded-tool registry and appends a timestamped warning note to `state/<task-id>.status` naming the configuration file and every unmatched entry for the supervisor.
The check runs before worker actions so it cannot supersede a terminal status emitted during the turn.
An unmatched entry is reported as **unverified**, not valid: Pi versions that omit excluded tools from the registry cannot distinguish a correct exclusion from a typo, and a server that has not connected cannot verify its tools either.
Names present in the registry produce no report; unknown or unverified names do not refuse the launch.
Each relaunch installs a fresh worker extension with the home's current list, so the replacement performs the same check.

[`bin/fm-exclude-tools-lib.sh`](../../bin/fm-exclude-tools-lib.sh) implements parsing and pre-launch validation for this contract; [`bin/fm-spawn.sh`](../../bin/fm-spawn.sh)'s header owns the launch-flag mechanics.

## Lean worker tools (config/crew-opt-in-tools)

The optional local, gitignored `config/crew-opt-in-tools` keeps extra tools out of this home's ship and scout workers unless a task opts in to them, so a short-lived worker stops sending the schemas of tools its task never uses with every model request.
Every worker launches without the listed tools, firstmate names the ones a task needs when it dispatches that task, and only that task gets them.
With no file, or a file with no entries, every launch on every runtime is unchanged.
The file names what to hide rather than what to keep, so a newly added MCP server or connector loads on workers until it is listed in `config/crew-opt-in-tools`.

### Entries

The file follows the [exclusion list's format and validation](#validation): one entry per line, blank lines and `#` comment lines allowed, and a malformed entry or an unreadable file refuses every ship or scout launch from this home before anything is created.
An entry is a tool name such as `Artifact` or `mcp__<server>__<tool>`, a whole MCP server such as `mcp__<server>`, or the reserved entry `claude.ai-connectors`, which turns off Claude Code's automatic loading of the account's claude.ai connectors.
A single claude.ai connector is named `mcp__claude_ai_<Name>`, for example `mcp__claude_ai_Higgsfield`; list each of the account's connectors individually alongside `claude.ai-connectors` so a task can opt in to one of them.
Hide both `Artifact` and the artifacts MCP server to drop every artifact schema, as [Trimming Claude tool schemas](#trimming-claude-tool-schemas) explains.

```text
# opt-in tools: a task gets one only when its dispatch names it
mcp__claude-in-chrome
mcp__meta-ads
mcp__google-ads-ro
Artifact
claude.ai-connectors
mcp__claude_ai_Higgsfield
mcp__claude_ai_Gmail
mcp__claude_ai_Google_Drive
```

### Opting a task in

A ship or scout spawn names the entries its task needs as `bin/fm-spawn.sh --opt-in-tools <entry>[,<entry>...]`, for example `--opt-in-tools mcp__meta-ads,mcp__google-ads-ro` for an ad analysis, `--opt-in-tools mcp__claude_ai_Higgsfield` for drink images, or `--opt-in-tools mcp__claude-in-chrome` for UI work.
An opt-in only restores a tool this file hides and never grants anything new, so an entry the file does not list, including any opt-in in a home without the file, refuses the spawn before anything is created.
The spawn records the list as `opt_in_tools=` in the task record and on its `spawned` line.
While the list applies, the worker's launch brief gains a short `# Worker tools` section naming its opted-in tools and the listed tools it does not have.
A batch spawn and a secondmate spawn refuse the flag, because it names one task's tools; there is no home-wide exception.
`bin/fm-promote.sh --opt-in-tools <list>` replaces a promoted scout's recorded opt-in under the same validation, and without the flag the scout's opt-in stays.
The promoted worker keeps the tools it launched with, so promotion prints the relaunch that adopts a changed list.

### Precedence

1. `config/crew-exclude-tools` hides its entries from every worker, and no opt-in restores them; a spawn or promotion naming one refuses.
2. A task's opt-in restores the entries of `config/crew-opt-in-tools` it names.
3. An opted-in `mcp__claude_ai_<Name>` entry turns automatic claude.ai connector loading on for that task even though the file lists `claude.ai-connectors`, so a connector the file does not list also loads for that task.
   The spawn or promotion refuses such an opt-in when `config/crew-exclude-tools` hides `claude.ai-connectors`, or when the file lists no other `mcp__claude_ai_<Name>` entry, because loading would then restore every connector.
   An explicit `"disableClaudeAiConnectors": true` in the worker's Claude settings (the worktree's `.claude/settings.json` or the worker's user `settings.json`) wins over an opted-in `claude.ai-connectors` or `mcp__claude_ai_<Name>` entry, so the worker starts without claude.ai connectors, and the spawn prints a notice saying so.
4. Every other entry of `config/crew-opt-in-tools` stays hidden from that task.

### Runtime behavior

| Runtime | With a non-empty lean list |
| --- | --- |
| `claude` | Hidden names join `--disallowedTools`. A hidden `claude.ai-connectors` adds `"disableClaudeAiConnectors":true` to the launch's inline `--settings` JSON, and whenever the lean list applies and `ENABLE_TOOL_SEARCH` is otherwise unset, `auto`, or `auto:N` that JSON also pins `"env":{"ENABLE_TOOL_SEARCH":"true"}`, because under `ENABLE_TOOL_SEARCH=auto` Claude Code turns tool search off once the hidden servers drop the deferrable schemas below its threshold and then sends every deferrable built-in tool eagerly, so the lean launch would cost more than the full one ([measured](../verification/runtime-backends.md#lean-worker-tools)). Of the settings files the worker reads itself, the highest-precedence one whose `env` sets `ENABLE_TOOL_SEARCH` decides, in Claude Code's order: the worktree's `.claude/settings.json`, then the worker's user settings (`settings.json` under its `CLAUDE_CONFIG_DIR`, or `~/.claude`). The worktree's `.claude/settings.local.json` is Firstmate's own hooks file for the worker, so it never sets the key. A value other than `auto` or `auto:N` there leaves `ENABLE_TOOL_SEARCH` out of the JSON, because the worker reads that file itself. Otherwise an explicit value in the launch environment is carried literally into the JSON in place of the pin, and a value with any character other than letters, digits, colon, dot, underscore, and hyphen is carried nowhere and prints a notice naming `ENABLE_TOOL_SEARCH`. Both travel in the emitted launch command itself, because a terminal daemon's pane does not inherit the launcher's environment. |
| `pi`, `pi-signed` | Hidden names join `--exclude-tools`. Entries for Claude-only tools and settings, such as `Artifact` and `claude.ai-connectors`, have no effect there, and the worker's [unmatched-entry warning](#validation) covers only `config/crew-exclude-tools`. |
| Every other runtime, a raw launch command, and `backend=t3code` | The lean list is skipped: the launch proceeds with the worker's usual tools and prints a `notice:` naming the file, because T3 Code starts the agent itself and no Firstmate-built flag reaches it. A non-empty `config/crew-exclude-tools` still refuses every other runtime and a raw launch command. |

### Changes, relaunch, and secondmate homes

The file is read on every spawn and relaunch, so an edit reaches the next launch without a restart.
A [relaunch](../agent-control.md) reuses the task's recorded opt-in, including across a harness switch, checks both files before it stops the running worker, and refuses a new `--opt-in-tools`.
An entry a recorded opt-in names that the file no longer lists is simply available, while a newly added hard exclusion wins over it.
A recorded `mcp__claude_ai_<Name>` opt-in that the files no longer allow, as described under [Precedence](#precedence), leaves connector loading off and the brief lists that connector as not loaded, instead of refusing the relaunch.
The file is not inherited: a secondmate home's workers follow that home's own `config/crew-opt-in-tools`, so create the file in each home that wants it, and a secondmate's own agent is not covered.
[`bin/fm-exclude-tools-lib.sh`](../../bin/fm-exclude-tools-lib.sh) owns the resolution, and [`bin/fm-spawn.sh`](../../bin/fm-spawn.sh)'s header owns the launch mechanics.
