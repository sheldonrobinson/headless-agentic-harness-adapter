---
type: Design Concept
title: "Decision architecture: goal-tree model, typed provider layer, Monitor Stage"
description: "The two independent decision layers and the Monitor Stage that wraps Worker and Reviewer with interrupts and hint injection."
tags: [decision-model, monitor, interrupts, hints]
sources:
  - id: ws2
    resource: file:///F:/Projects/ralph-wiggum-loop/references/working-session-002.json
    title: "Goose session export 20261206_1"
    last_modified: "2026-12-30T05:04:00Z"
  - id: ws3
    resource: file:///F:/Projects/ralph-wiggum-loop/references/working-session-003.json
    title: "Goose session export 20261130_1"
    last_modified: "2026-12-30T05:05:00Z"
  - id: repo
    resource: https://github.com/sheldonrobinson/headless-agentic-harness-adapter
    title: "Headless Agentic Harness Adapter repository (v1.5.0)"
    author: "human:sheldonrobinson"
generated: { by: "goose/agent", at: "2026-12-30T05:10:00Z" }
status: stable
---

# Decision architecture

The loop deliberately separates **what to do next** (typed, probabilistic) from **why / what to change** (generative, textual). Two independent, optional layers plus a Monitor Stage implement this.[^ws2][^repo]

```
                 ┌──────────────────────────────────────────┐
                 │  Monitor Stage (interrupts + hints)       │
                 │  ┌────────────────┐  ┌────────────────┐    │
                 │  │  Worker LLM    │  │  Reviewer LLM  │    │
                 │  │ (harness ≠    │  │ (cross-model   │    │
                 │  │  reviewer)    │  │  enforced)      │    │
                 │  └───────┬───────┘  └───────┬────────┘    │
                 └──────────┼──────────────────┼─────────────┘
                            │   SHIP / REVISE   │
                            ▼                  ▼
        ┌───────────────────────────────────────────────────┐
        │ Typed decision layer (optional service)          │
        │ providers: openai · azure-openai · gemini ·      │
        │ microsoft-foundry · microsoft-copilot ·          │
        │ openrouter · opencode · nvidia · bifrost ·        │
        │ typesafe · aisense · llamacpp                    │
        │ thresholds: SHIP ≥ 0.95 · REVISE ≥ 0.80          │
        └───────────────────────┬───────────────────────────┘
                                ▼
        ┌───────────────────────────────────────────────────┐
        │ Goal-tree decision (Haha_decide)                 │
        │ COMPLETE | REVISIT | INDETERMINATE               │
        └───────────────────────────────────────────────────┘
```

## 1. Goal-tree decision model

`Haha_decide` evaluates the current goal-tree node and returns exactly one of:

- **COMPLETE** — the task has completed; loop ends successfully.
- **REVISIT** — update the task and continue running it, enriched with information from the session/history (a memory-feedback loop).
- **INDETERMINATE** — insufficient information; child nodes are added to gather more, and the loop continues.

Config: `HAHA_GOAL_DECISION_MODEL`, `HAHA_GOAL_DECISION_PROVIDER`, `HAHA_GOAL_DECISION_AGENT`, `HAHA_GOAL_DECISION_STRATEGY`. Runs after every review.[^repo]

## 2. Typed Decisions API layer

An optional provider service callable by the Monitor, Worker, or Reviewer. Returns **typed judgments and probabilities** — never actionable written feedback. Twelve providers are supported (see diagram). Config: `HAHA_DECISION_PROVIDER`, `HAHA_DECISION_MODEL`, `HAHA_DECISION_SHIP_MIN_PROBABILITY`, `HAHA_DECISION_REVISE_MIN_PROBABILITY` (implementation default thresholds 0.95/0.80[^ws3]), `HAHA_DECISION_TIMEOUT_SECONDS`. The generative reviewer always remains responsible for actionable `REVISE` feedback, for confirming a typed `SHIP`, and for every fallback. `HAHA_DECISION_AUTO_PROVIDER=false` disables automatic matrix-default selection; incompatible explicit providers are reported in `decisionDiagnostics.fallbackReason`.[^repo]

Design rationale (from session 002's analysis): decision-endpoint models such as `gpt-6-luna`, `gemini-decision-1`, and `Microsoft-Decision-1.1` were explicitly **rejected as ordinary reviewer models** — typed judgments and written critiques are different jobs, and mixing them degrades both.[^ws2]

## 3. Monitor Stage

Wraps both the Worker and Reviewer LLMs and can **interrupt** processing and **inject hints**:

- **Interactive (`-i`):** interrupt → exit code 2 (CLI) / `interrupted: true` (MCP); state saved to `monitor-checkpoint.json`; resume later (`Haha_resume`).
- **Autonomous (default):** resolve blockers automatically — adaptive tier switch → hint injection (`Haha_add_hint`) → retry, bounded by `--max-autonomous-retries`.[^repo]

## 4. Compatibility matrix

`Haha_list_harnesses` exposes `decisionCompatibility` derived from the reference matrix: `claude-code`→TypeSafe, `codex`→OpenAI, `copilot`→Microsoft Copilot, `antigravity`→Gemini, and `oh-my-pi`/`opencode`/`codewhale`/`goose`→AISense (default), OpenRouter, OpenCode, Bifrost, NVIDIA, or LlaMaCpp. AISense uses the `rules` decision model per its public decide-API endpoint documentation.[^ws3]

[^ws2]: Goose working-session export `working-session-002.json`, session `20261206_1`.
[^ws3]: Goose working-session export `working-session-003.json`, session `20261130_1`.
[^repo]: Local checkout `F:\Projects\ralph-wiggum-loop` at v1.5.0 (README.md §Decision Model, SKILL.md §5).
