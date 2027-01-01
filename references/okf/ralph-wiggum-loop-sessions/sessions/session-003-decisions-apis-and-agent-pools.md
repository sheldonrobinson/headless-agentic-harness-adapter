---
type: Session Analysis
title: "Session 003 — Decisions APIs and heterogeneous agent pools (20261130_1)"
description: "Integration evaluation of provider Decisions APIs and the recommended architecture for a 7-instance heterogeneous agent pool with git-worktree isolation."
tags: [decisions-api, multi-agent, pool, worktrees, design]
x-goose-session-id: "20261130_1"
x-goose-session-name: "Decisions API CLI integration"
x-goose-model: "glm-5.3-flash-free (custom_nararouter_1)"
x-goose-window: "2026-11-30T07:33:34Z → 2026-12-30T04:59:42Z (revived session)"
sources:
  - id: ws3
    resource: file:///F:/Projects/ralph-wiggum-loop/references/working-session-003.json
    title: "Goose session export 20261130_1"
    last_modified: "2026-12-30T05:05:00Z"
generated: { by: "goose/agent", at: "2026-12-30T05:10:00Z" }
status: stable
---

# Session 003 — Decisions APIs and agent pools

**Model** `glm-5.3-flash-free` (custom_nararouter_1, thinking max) · **Window** created 2026-11-30, last activity 2026-12-30 (minutes before this bundle was built) · **83 messages / 116 conversation entries / 79 tool calls / 2.89M tokens**[^ws3]

## Part 1 — Provider Decisions APIs

Evaluated API-oriented CLIs and docs (Google Gemini `https://aistudio.google.com/docs/decisions-api`, `google-gemini/gemini-api-cli`, Anthropic claude CLI, and others) for folding **typed Decisions APIs** into a loop that reaches a textual SHIP/REVISE decision. Resolution: adopt them as a **standalone typed layer** callable by the Monitor, Worker, or Reviewer — returning typed judgments and probabilities, never replacing the generative reviewer's actionable feedback. The implementation now names the endpoint contracts `decisions`/`systemone`; one recorded failure during the session was *"chat_completion_stream is not supported by SystemOne"*, confirming contract variance across providers. See [Decision Architecture](../design/decision-architecture.md).

## Part 2 — Heterogeneous agent pool (1× goose, 2× omp, 1× opencode, 3× codewhale)

**Verified current capabilities** (live inspection of `haha.sh` ~1264–1320 / 1764–1824, `haha.ps1` 3827/4346):

| Capability | Status |
|---|---|
| All four harnesses registered (`goose`, `omp`/oh-my-pi, `opencode`, `codewhale`) with CLI dispatch in worker/reviewer/monitor call paths | ✅ |
| `Haha_harness_adapter_mixed_mode`: parallel full worker→reviewer loops, `maxParallel`, per-run timeout, process-group isolation, per-run logs | ✅ |
| Per-run session-state isolation (`prefix-N` session ids, `adapter-logs/<session>.log`) | ✅ |
| Decision layer: thresholds 0.95 SHIP / 0.80 REVISE, contracts `decisions`/`systemone` | ✅ |
| Cross-model review enforced | ✅ |

**Two gaps for a 7-instance pool:**

1. **No workspace isolation** — all concurrent harnesses share one working directory: seven instances editing one checkout corrupt each other and race on `git index.lock`.
2. **Redundant, not heterogeneous** — `mixed-mode` gives every harness the *same* task (a race); a pool implies division of labor over a task queue.

**Recommended architecture:** spec-kit SDD (specify → plan → tasks.md) → planner converts to `pool-task-manifest.json` (explicit DAG: `{id, title, prompt, dependsOn[], files[]}`) → **Pool Coordinator** (`pool-state.json`: claim/heartbeat/done/failed; ready-queue dispatch to idle instances, ≤1 in-flight each) → per-instance **git worktrees** (verified headless `wt run` mode of `nekocode/agent-worktree`) and branches `ralph/pool/<instance>/<task>` → cross-model review gate on the worktree diff (SHIP/REVISE + decision provider) → **strictly sequential merge queue** (rebase → test gate → merge; conflicts/hook failure → REVISE back to a worker instance).[^ws3]

## Outcome

📐 **Advisory complete, implementation open.** The typed Decisions API layer was adopted (session 002); the pool coordinator, worktree isolation, task DAG, and merge queue remain designs — no pool-runner exists in `bin/`. This is the P0 item in the [Design Review](../design-review.md).

[^ws3]: Goose working-session export `working-session-003.json`, session `20261130_1`.
