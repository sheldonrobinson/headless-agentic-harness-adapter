---
type: Design Review
title: "Design review of the Headless Agentic Harness Adapter"
description: "Evidence-based assessment: strengths, risks, and prioritized recommendations derived from working sessions 001–003 and the v1.5.0 repository."
tags: [review, architecture, risks, recommendations]
resource: https://github.com/sheldonrobinson/headless-agentic-harness-adapter
sources:
  - id: repo
    resource: https://github.com/sheldonrobinson/headless-agentic-harness-adapter
    title: "Headless Agentic Harness Adapter repository (local checkout v1.5.0)"
    author: "human:sheldonrobinson"
  - id: ws1
    resource: file:///F:/Projects/ralph-wiggum-loop/references/working-session-001.json
    title: "Goose session export 20261124_1"
    last_modified: "2026-12-30T05:02:00Z"
  - id: ws2
    resource: file:///F:/Projects/ralph-wiggum-loop/references/working-session-002.json
    title: "Goose session export 20261206_1"
    last_modified: "2026-12-30T05:04:00Z"
  - id: ws3
    resource: file:///F:/Projects/ralph-wiggum-loop/references/working-session-003.json
    title: "Goose session export 20261130_1"
    last_modified: "2026-12-30T05:05:00Z"
generated: { by: "goose/agent", at: "2026-12-30T05:10:00Z" }
status: stable
---

# Verdict

**Sound architecture, operationally proven, with two structural debts: dual-engine duplication and missing workspace isolation for concurrent runs.** The decision-layer design (typed judgments vs. generative feedback, tri-state goal-tree termination) is well-reasoned and clearly better than the alternatives considered. The system ships and survives an 11-day autonomous sprint; its main observed failure mode is external (provider flakiness), and its main internal risk is drift between the Bash and PowerShell engines.

# Strengths

1. **Separation of judgment from explanation.** The typed Decisions API layer returns probabilities; the generative reviewer — a *different harness* than the worker — owns actionable `REVISE` feedback, confirms typed `SHIP`, and covers every fallback.[^ws2] This avoids the classic failure of asking a chat model to both judge and justify in one shot, and cross-model review (`crossModelReviewEnforced: true`) reduces self-agreement bias.[^ws3]
2. **Tri-state termination semantics.** `COMPLETE | REVISIT | INDETERMINATE` on goal-tree nodes is more expressive than binary SHIP/REVISE: `REVISIT` carries session/history information forward (a memory-feedback loop), and `INDETERMINATE` expands child nodes instead of guessing — an explicit epistemic-humility gate.[^ws2]
3. **Portable harness abstraction.** 47 catalog keys + chaining aliases + tier-aware adaptive switching (ladder filtered to tiers the harness exposes) give provider/CLI portability; `decisionCompatibility` and `decisionDiagnostics.fallbackReason` surface incompatible pairings instead of silently degrading.[^repo]
4. **Feature-parity discipline.** v1.4.0 verified every agent's session/resume/auto-approval flags against live `--help` probes; contract tests pin all manifests to `VERSION`; `server.json` integrity hashes guard published artifacts — good supply-chain hygiene.[^repo]
5. **Operational maturity.** Per-run session isolation, structured JSON failure results (`stage`/`reason`), log pruning (7 days / 50 MB), and Monitor checkpoints (`monitor-checkpoint.json`) for interrupt/resume in interactive mode.[^repo][^ws2]
6. **Dual-transport MCP.** Persistent stdio plus streamable-http with process lifecycle management (start/status/stop, PID file, endpoint) — and session 001 shows the stdio handshake bug was actually root-caused and fixed, not papered over.[^ws1]

# Risks

1. **Dual-engine monoliths.** `haha.sh` (4,698 lines) and `haha.ps1` (4,105 lines) duplicate the entire state machine; every feature costs 2× and drift is structural. Parity tests (provider-catalog-parity, paths-contract, tool-coverage) mitigate but do not eliminate it — a shared core (e.g., a jq-driven JSON state machine) with thin platform shims would.[^repo]
2. **Concurrency gap.** `mixed-mode` = same task × same working directory → `git index.lock` races and clobbered edits; it is a redundant race, not division of labor. The pool design (worktrees + `pool-task-manifest.json` DAG + claim/heartbeat coordinator + strictly sequential merge queue) exists only on paper — `bin/` has no pool-runner.[^ws3]
3. **Provider fragility dominated real operations.** 211 errors in one session (44× 400, 38× NVIDIA 503, 28× local-vLLM 503, OpenCode/OpenRouter 429s, stream idle timeouts); 259/446 (58.1%) user turns were manual "retry, continue" prompts, plus a `/compact` for context bloat. Autonomous retry (tier switch → hint → `maxAutonomousRetries`) helps, but there is no circuit breaker or provider health probe.[^ws2]
4. **Token economics.** 1.41B input tokens (96% cache reads) for one sprint signals enormous repeated context. Cache hits make it cheap, but the /compact event and 4,245 thinking parts point to unpruned context between iterations — a context-budget/summarization pass between Work→Review cycles would cut turns and tokens.[^ws2]
5. **Tool-surface inefficiency.** 7,122 tool calls in session 002, 4,702 of them `shell` — the loop drives fine-grained shell edits (1,396 `edit`, 827 `write`). Batch/patch-oriented tools would reduce round-trips and re-reading of large files.[^ws2]
6. **Contract-mapping fragility across providers.** The session-003 failure *"chat_completion_stream is not supported by SystemOne"* shows decision-endpoint contracts vary; the compatibility matrix helps, but per-provider contract conformance tests (beyond today's generic vendor-conformance suite) would harden the 12-provider surface (`openai`, `azure-openai`, `gemini`, `microsoft-foundry`, `microsoft-copilot`, `openrouter`, `opencode`, `nvidia`, `bifrost`, `typesafe`, `aisense`, `llamacpp`).[^ws3][^repo]
7. **`jq` as a hard dependency on Windows.** One external binary can wedge the whole PowerShell engine if absent/mis-PATHed (session 001 spent effort documenting exactly this). Native `ConvertFrom-Json` would remove the footgun at the cost of the nice bash/pwsh parity argument.[^ws1][^repo]
8. **Design churn without a decision log.** Off/shadow/hybrid modes were built then removed; tiers went 4→3; `ha_ha_`→`haha_`; repo URLs pointed at a stale `…/Haha` name until session 003 flagged it. Each change was reasonable; the absence of an ADR-style log made them expensive to verify after the fact. (This bundle's [log](/log.md) is a start.)[^ws2][^ws3]

# Recommendations (prioritized)

| Priority | Recommendation | Evidence |
|---|---|---|
| P0 | Implement the pool: git-worktree isolation, `pool-task-manifest.json` task DAG, coordinator with claim/heartbeat/done/failed, cross-model review gate, strictly sequential merge queue (rebase → test → merge, conflicts → REVISE) | Session 003 gap analysis[^ws3] |
| P1 | Provider resilience: health probes, circuit breaker, exponential backoff + jitter, and checkpoint-resume across provider outages | 211 errors, 58% retry turns[^ws2] |
| P1 | Extract a shared decision/state core to collapse the bash↔pwsh duplication; keep engines as thin transports | 4,698-line + 4,105-line twins[^repo] |
| P2 | Context budgeting between iterations (prune/summarize state, avoid full re-reads) and a patch/batch-oriented edit tool | 1.41B input tokens, /compact[^ws2] |
| P2 | Per-provider decision-contract conformance tests with recorded fixtures | SystemOne stream error[^ws3] |
| P3 | Branding/naming debt: rename repo folder `ralph-wiggum-loop`, update `headless-agent-harness-adapter-list.md` references | v1.5.0 strings[^repo] |
| P3 | Maintain an ADR/decision log going forward | churn history[^ws2] |

[^ws1]: Goose working-session export `working-session-001.json`, session `20261124_1`.
[^ws2]: Goose working-session export `working-session-002.json`, session `20261206_1`.
[^ws3]: Goose working-session export `working-session-003.json`, session `20261130_1`.
[^repo]: Local checkout `F:\Projects\ralph-wiggum-loop` at v1.5.0.
