# Codex

Verified on 2026-06-11 with codex-cli 0.139.0 unless a fact gives a newer version.

## Operating facts

These command-line and terminal facts apply to pane-backed sessions; for T3 Code, read the [native lifecycle](../../../../../docs/t3code-backend.md#current-lifecycle-and-safety) and [provider-command limits](../../../../../docs/t3code-backend.md#active-limits).

| Fact | Value |
|---|---|
| Busy state | `../../../bin/fm-busy-lib.sh` folds the worker's own session rollout (`${CODEX_HOME:-~/.codex}/sessions/**/rollout-*.jsonl`, bound by exact worktree cwd) as `codex-rollout`, counting only rollouts of the current launch (those modified at or after the launch epoch in the task meta's `spawn_gen=s<epoch>.…`, which each spawn and relaunch renews). A trailing `task_started` in the most recently modified counted rollout is busy, and idle needs every counted rollout to end on `task_complete`; an earlier launch's rollout, even one interrupted mid-turn, is ignored. An interrupted turn writes no `task_complete`, so it reads busy until a newer rollout for the worktree replaces it. Anything else, including no counted rollout, a meta without a parsable `spawn_gen`, a secondmate, or a counted rollout left open, stays `unknown codex-unverified`. The app-server turn lifecycle is unreachable for a pane worker and project lifecycle hooks did not fire, so neither is a source. |
| Exit command | `/quit`; its slash popup needs about one second between text and Enter, which the shared submit path used by the control plane handles. |
| Interrupt | Single Escape. |
| Skill invocation | `$<skill>`, for example `$no-mistakes`; `/<skill>` is Claude-only and Codex rejects it as "Unrecognized command". |
| Resume | `codex resume <session-id>`, using the id printed on quit. |
| Model flag | `--model <model>`. |
| Effort flag | `-c 'model_reasoning_effort="<low\|medium\|high\|xhigh\|max>"'`, verified on codex-cli 0.142.1 whose installed schema contains `model_reasoning_effort`, active config uses it, and bundled catalog advertised only the first four values while omitting `max`; current codex-cli 0.153.4 catalog data at `${CODEX_HOME:-~/.codex}/models_cache.json` advertises `max` for `gpt-5.6-luna`, which Firstmate passes for that model. |
| Model discovery | Open the current interactive session's `/model` picker. |
| Approval posture | See [`Codex automatic approval review`](../../../../../docs/configuration/harnesses.md#codex-automatic-approval-review) and [`persistent failover`](../../../../../docs/configuration/harnesses.md#persistent-managed-policy-failover). |
| Marker | None; identity comes from ancestry, and `../../../bin/fm-harness.sh` is what keeps a retained foreign `CLAUDECODE` from renaming it. Verified on 2026-09-01 with codex-cli 0.152.0: the pane process is the `node` npm shim and the native `codex` binary runs as its foreground child, so a tool subprocess reaches the native name directly while the shim itself is identified from its script path. |

A directory trust dialog appears on the first run for a repository root: "Do you trust the contents of this directory?"
Accept it with Enter and verify the instructions begin processing.
The decision persists for the repository in the launch's `CODEX_HOME`, so later worktrees of the same project skip it, while a worker launched on another [declared Codex account](../../../../../docs/configuration.md#several-codex-accounts-configcodex-accounts) asks once more in that account's home.

## Hook trust

A second dialog, "Hooks need review - N hooks are new or changed", appears whenever the machine's `~/.codex/hooks.json` or a project's own `.codex/hooks.json` carries a hook Codex has not persisted trust for.
It is unanswerable rather than merely inconvenient: its selection starts on "Review hooks", which is neither trusting nor declining, and Firstmate's key plane carries Enter, Escape and Ctrl-C with no arrow navigation.
Writing Codex's own trust store to pre-accept it would manufacture an operator consent that was never given.
So before a pane-backed crewmate or scout launch, `bin/fm-spawn.sh` asks Codex for the hook inventory it would load for the project, under the worker's own `CODEX_HOME`, through the read-only app-server `hooks/list` request (`bin/fm-codex-hook-inventory.sh` owns the exchange and verdict).
The inventory covers user, plugin, managed, and project hooks; codex-cli 0.178.0 reads a linked worktree's project hooks from its main checkout, so the main checkout answers for every worktree.
Codex lists no project hooks for a folder the worker's `CODEX_HOME` does not yet trust, so a project `.codex/hooks.json` that declares a hook but has no project hook in the inventory counts as untrusted (`project-untrusted`).
When every enabled hook is trusted or managed, the worker launches with hooks on, so the operator's machine guards (secret scans, the footgun guard, pre-edit checks) fire in it.
Otherwise a ship or scout refuses before anything is created and names each untrusted or modified hook, or the read failure, and a ship's item stays queued; the operator settles it by reviewing those hooks in an interactive Codex session's `/hooks`, and for a `project-untrusted` line by first trusting the project folder in that account.
Firstmate never passes `--dangerously-bypass-hook-trust`, which RUNS the untrusted hooks, and does not modify the operator's Codex settings or trust store to bypass any of these outcomes.
A crewmate's turn-end signal is the `-c notify=` program on the same launch, and the Firstmate hooks in a project's `.codex/hooks.json` are primary-session infrastructure that stands down in a child worktree.
A secondmate is a primary in its own home and keeps its hooks, so an unanswerable modal there is still possible and is the operator's own hook review to settle.

## Skill popup

A `$<skill>` invocation opens a `$` autocomplete popup.
Submitting too fast lets the popup swallow Enter, so the invocation never lands.
For pane-backed sessions, `../../../bin/fm-send.sh` gives a leading `$` a 1.2-second settle before the first Enter only when the exact task metadata records `harness=codex`, with the target backend's submit retry as the safety net.
That scope is load-bearing because a leading `$` commonly starts ordinary text such as `$5/month` or `$HOME`.
An explicit `session:window` target has no metadata, so its harness is unknown and uses the non-Codex fast path.
This is why `$no-mistakes` reaches a Codex worker instead of being consumed by the popup.

## Primary integration

[`turnend-guard.md`](../../../../../docs/turnend-guard.md#harness-integrations) owns the primary Stop wrapper's scoping, response streams, and bounded continuation; [runtime backend verification](../../../../../docs/verification/runtime-backends.md#stop-response-parsing) owns the current parser evidence.

Verified on 2026-07-08 with codex-cli 0.142.1: Codex runs the Stop command with process PWD set to the hook-loaded project root, while no `CODEX_PROJECT_DIR`, `CODEX_WORKSPACE_ROOT`, or `CODEX_CWD` root variable is set.

Codex CLI 0.163.0 supports the native asynchronous Stop park registered by `bin/fm-codex-stop-park.sh` in a home that opts in with [`config/codex-stop-park`](../../../../../docs/configuration/supervision.md#codex-native-stop-park-configcodex-stop-park), verified in an isolated real CLI lab on 2026-10-19.
The hook waits outside the model and delivers actionable wakes with `codex queue --thread`, including in embedded mode without a shared app-server daemon.
The script owns version and native-session selection under the [minimum-version policy](../../../../../docs/configuration.md#codex-native-stop-park-configcodex-stop-park); [`codex.md`](../../../../../docs/supervision-protocols/codex.md) owns the operating protocol and failure fallback.
Homes without the opt-in, unsupported versions, and sessions without the native registration keep [`codex-checkpoint.md`](../../../../../docs/supervision-protocols/codex-checkpoint.md), the unchanged bounded foreground protocol.
The [supervision host](../../../../../docs/supervision-host.md) retains its existing posture decisions on both paths.
Codex's PreToolUse watcher-arm seatbelt blocks directly through its project hook.
