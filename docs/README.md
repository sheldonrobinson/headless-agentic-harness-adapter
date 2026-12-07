---
layout: default
title: Documentation - ralph-wiggum-loop
---

# ralph-wiggum-loop

> **Multi-model iterative development agent plugin** — Ralph Loop with cross-model worker/reviewer architecture, Agent Skills (`.agents/skills/`), Stop hooks, and SHIP/REVISE decision engine.

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)
[![Agent Plugin](https://img.shields.io/badge/Agent--Plugins-v1.0.0-blue)](https://agent-plugins.org)
[![Agent Skills](https://img.shields.io/badge/Agent--Skills-v1.0-green)](https://agentskills.io/specification)
[![GitHub Pages](https://github.com/sheldonrobinson/ralph-wiggum-loop/actions/workflows/pages.yml/badge.svg)](https://sheldonrobinson.github.io/ralph-wiggum-loop)

## Overview

The **Ralph Wiggum Loop** plugin implements an iterative development workflow combining:
1. **Multi-Model Worker/Reviewer Architecture:** A **Worker** model implements changes while an independent **Reviewer** model (from a different LLM provider/family) evaluates the submission and renders a **`SHIP`** or **`REVISE`** verdict.
2. **In-Session Self-Referential Stop Hooks:** A `Stop` hook intercepts session exit and re-feeds the prompt until `<promise>DONE</promise>` or `SHIP` is reached.
3. **Cross-Platform Polyglot Execution:** Native Bash (`bin/ralph-wiggum-loop.sh` + `bin/mcp-sdk.sh`) for Linux/macOS and PowerShell (`bin/ralph-wiggum-loop.ps1` + `bin/mcp-sdk.psm1`) for Windows, unified behind the polyglot `bin/script-runner`.

---

## Package Structure

```text
ralph-wiggum-loop/
+-- plugin.json                         # Agent Plugins v1.0.0 manifest
+-- mcp.json                            # MCP Server configurations (stdio & streamable-http)
+-- bin/
|   +-- script-runner                   # Polyglot runner (POSIX sh / Bash & PowerShell)
|   +-- script-runner.cmd               # Windows CMD launcher -> script-runner.ps1
|   +-- script-runner.sh                # Polyglot runner (.sh entry point)
|   +-- script-runner.ps1               # Polyglot runner (.ps1 entry point)
|   +-- mcp-sdk.sh                      # Generic Bash MCP SDK (stdio + streamable-http)
|   +-- mcp-sdk.psm1                    # Generic PowerShell MCP SDK (stdio + streamable-http)
|   +-- ralph-wiggum-loop.sh            # Bash MCP server & CLI loop runner
|   +-- ralph-wiggum-loop.ps1           # PowerShell MCP server & CLI loop runner
+-- .agents/skills/ralph-wiggum-loop/   # Canonical Agent Skills installation path
|   +-- SKILL.md                        # Skill metadata & instructions
|   +-- references/
|   |   +-- spec-template.md            # Feature specification template
|   |   +-- checklist.md                # Worker & Reviewer quality checklist
|   +-- scripts/
|       +-- setup-ralph-loop.{sh,ps1}   # Initialize .agents/ralph-loop.local.md
|       +-- start-http-server.{sh,ps1}  # Manage streamable-http MCP service
+-- skills/ralph-wiggum-loop/           # Agent Plugins v1.0.0 fixed skill discovery mirror
+-- io.github.sheldonrobinson.ralph-wiggum-loop/          # Client extension hooks & slash commands
|   +-- hooks/
|   |   +-- hooks.json
|   |   +-- stop-hook.{sh,ps1}
|   +-- commands/
|       +-- ralph-loop.md
|       +-- cancel-ralph.md
|       +-- help.md
+-- profiles/                           # Quality profiles (lite, plus, pro, super, ultra)
```

---

## MCP Servers (`mcp.json`)

| Server Key | Platform / Runtime | Transport | Command / Endpoint |
|---|---|---|---|
| `ralph-wiggum-loop` | Cross-Platform (`script-runner`) | `stdio` | `./bin/script-runner ralph-wiggum-loop --stdio` |
| `ralph-wiggum-loop-sh` | Linux / macOS (Bash) | `stdio` | `./bin/script-runner.sh --use-sh ralph-wiggum-loop --stdio` |
| `ralph-wiggum-loop-pwsh` | Windows (PowerShell 7+) | `stdio` | `pwsh -NoProfile -ExecutionPolicy Bypass -File ${PLUGIN_ROOT}/bin/script-runner.ps1 --use-pwsh ralph-wiggum-loop --stdio` |
| `ralph-wiggum-loop-powershell` | Windows (PowerShell 5.1) | `stdio` | `powershell.exe -NoProfile -ExecutionPolicy Bypass -File ${PLUGIN_ROOT}/bin/script-runner.ps1 --use-pwsh ralph-wiggum-loop --stdio` |
| `ralph-wiggum-loop-http` | Cross-Platform | `streamable-http` | `http://127.0.0.1:8080/mcp` |

---

## MCP Tools Reference

| Tool Name | Required Arguments | Description |
|---|---|---|
| `ralph_loop_initialize` | `task`, `workerModel`, `workerProvider`, `reviewerModel`, `reviewerProvider` | Initialize a new Ralph Loop session |
| `ralph_loop_get_task` | *(optional `sessionId`)* | Retrieve the task description and guidelines for the Worker phase |
| `ralph_loop_submit_work` | `work`, `summary`, `iteration` | Submit Worker implementation and summary, transitioning to `REVIEW` |
| `ralph_loop_get_work` | *(optional `sessionId`)* | Retrieve submitted Worker output and summary for the Reviewer phase |
| `ralph_loop_submit_review` | `decision` (`SHIP` \| `REVISE`), `iteration` *(+ `feedback` if `REVISE`)* | Submit Reviewer verdict (`SHIP` completes session; `REVISE` advances iteration) |
| `ralph_loop_get_feedback` | *(optional `sessionId`)* | Retrieve Reviewer feedback for the next Worker iteration |
| `ralph_loop_get_status` | *(optional `sessionId`)* | Inspect current iteration, phase (`WORK`, `REVIEW`, `COMPLETE`), and status |
| `ralph_loop_get_config` | *(optional `sessionId`)* | Inspect configured Worker, Reviewer, and Monitor models/providers |
| `ralph_loop_reset` | *(optional `sessionId`)* | Clean up and delete session state |
| `ralph_loop_block` | `reason` | Mark the current iteration as blocked (`RALPH-BLOCKED.md`) |
| `ralph_loop_decide` | `iteration` *(+ `task`, `work`, `summary`, `feedback`)* | Evaluate the goal-tree node: `COMPLETE`, `REVISIT`, or `INDETERMINATE` |
| `ralph_loop_add_hint` | `text` *(+ `type`, `source`, `sessionId`)* | Add a hint injected into the next Work and Review stages (interrupt/resume workflow) |
| `ralph_loop_run` | `task`, `workerModel`, `workerProvider`, `reviewerModel`, `reviewerProvider` | Execute the complete automated Worker -> Reviewer -> Monitor loop |

---

## Decision Model and Decision Provider Layer

Two optional, independent decision layers sit on top of the Worker -> Reviewer loop:

### Goal-tree decision model

`ralph_loop_decide` evaluates the current goal-tree node and returns exactly one of:

| Decision | Meaning |
|---|---|
| `COMPLETE` | The task has completed; the loop terminates successfully |
| `REVISIT` | Update the task and continue running with information from the session/history |
| `INDETERMINATE` | Insufficient information to decide; child nodes are added to gather more information |

Configure with `RALPH_GOAL_DECISION_MODEL`, `RALPH_GOAL_DECISION_PROVIDER`, `RALPH_GOAL_DECISION_AGENT`, and
`RALPH_GOAL_DECISION_STRATEGY`. The state is stored in `decision.json` (with `reasoning` and `childNodes`) and copied
into `history/iteration_N/`.

### Typed Decisions API provider layer (optional)

A separate provider layer wraps the existing review flow with typed judgments from the native Decisions APIs:

| Provider | Endpoint | Model example |
|---|---|---|
| `openai` | `/v1/decisions` | `gpt-6-luna` |
| `azure-openai` | `/openai/v1/decisions` | Azure deployment name |
| `gemini` | `/v1beta/decisions` | `gemini-decision-1` |
| `microsoft-foundry` | `/providers/microsoft/v1/systemone` | Foundry deployment name |

| Mode | Behaviour |
|---|---|
| `off` (default) | Current behaviour; no decision-service request |
| `shadow` | Decision service and reviewer both run; the reviewer decides while agreement/telemetry is recorded |
| `hybrid` | Accepted typed `REVISE` forces a feedback-specific reviewer prompt; accepted typed `SHIP` requires generative confirmation; abstentions fall back to the full reviewer |

Configuration: `RALPH_DECISION_MODE`, `RALPH_DECISION_PROVIDER`, `RALPH_DECISION_MODEL`,
`RALPH_DECISION_SHIP_MIN_PROBABILITY`, `RALPH_DECISION_REVISE_MIN_PROBABILITY`, `RALPH_DECISION_TIMEOUT_SECONDS`
(plus CLI equivalents `--decision-mode`, `--decision-provider`, `--decision-model`,
`--decision-ship-min-probability`, `--decision-revise-min-probability`, `--decision-timeout`).

The same non-secret values can be pinned in a legacy JSON profile (`profiles/lite.json`, `plus.json`, `pro.json`,
`super.json`, `ultra.json`):

```json
{
  "decisionMode": "off",
  "decisionServiceProvider": "",
  "decisionServiceModel": "",
  "decisionShipMinProbability": "0.95",
  "decisionReviseMinProbability": "0.80",
  "decisionTimeoutSeconds": "30"
}
```

The monitor stage wraps both the Work and Review stages: in `hybrid` mode it can `interrupt` processing (checkpointing to
`monitor-checkpoint.json` and reporting `interrupted`) and inject `hints` (persisted in `hints.json`, added manually via
`ralph_loop_add_hint`). `ralph_loop_submit_review` is unchanged - `REVISE` still requires non-empty `feedback`.

Failure handling: a provider request is retried **once** for network errors, HTTP `408`, `429` and retryable `5xx`,
honoring `Retry-After`. Authentication, authorization, validation and schema errors are never retried, credentials and
providers are never switched silently, and every failure abstains and falls back to the generative reviewer. Bootstrap
thresholds are asymmetric (`SHIP` >= 0.95 probability / >= 0.90 confidence / >= 0.30 margin, `REVISE` >= 0.80 / >= 0.70 /
>= 0.20) and should be calibrated per provider from shadow-mode results.

Parity test suites (Bash and PowerShell twins, same expectations):

```bash
bash tests/decision-provider/test-decision-provider.sh
bash tests/decision-provider/test-ralph-layer.sh
bash tests/decision-provider/test-mcp-tools.sh
```

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File tests/decision-provider/test-decision-provider.ps1
pwsh -NoProfile -ExecutionPolicy Bypass -File tests/decision-provider/test-ralph-layer.ps1
pwsh -NoProfile -ExecutionPolicy Bypass -File tests/decision-provider/test-mcp-tools.ps1
```

## Available Harnesses and Providers

The harness and provider catalog is sourced from `references/headless-agent-harness-adapter-list.md`. A harness is a
`provider/agent` pair; the agent half is the CLI that drives the model. Select one with `--profile <harness>` or
`--profile <harness>|<tier>` (tiers: `ultra`, `pro`, `plus`, `lite`), or inspect it at runtime with the
`ralph_loop_list_harnesses` and `ralph_loop_get_models` MCP tools.

| Harness | Provider | Agent CLI | Models (ultra / pro / plus / lite) |
|---|---|---|---|
| `anthropic/claude-code` | `anthropic` | `claude` | `fable-5-2` / `sonnet-5-5` / - / `haiku-5-5` |
| `openai/codex` | `openai` | `codex` | `gpt-6.2-astra` / `gpt-6.2-sol` / - / `gpt-6-luna` |
| `google/antigravity` | `google` | `agy` | `gemini-4-carbon` / `gemini-4-neon` / `gemini-4-hydrogen` / - |
| `microsoft/copilot` | `microsoft` | `copilot` | `mai-code-2` / `mai-code-2-flash` / - / `mai-code-1.1-flash` |
| `opencode/opencode` | `opencode` | `opencode` | `qwen4-max-free` / `mimo-v2.6-flash-free` / - / `hy4-flash-free` |
| `openrouter/pi` | `openrouter` | `pi` | `particle-ai/particle-1:free` / `baidu/ernie-5.5-flash-preview:free` / - / `recursive/flint-v1.1:free` |
| `nvidia/codewhale` | `nvidia` | `codewhale` | `stepfun-ai/step-5-preview` / `minimaxai/minimax-m3.1-flash` / - / `poolside/laguna-xs-2.1` |
| `bifrost/codewhale` | `bifrost` | `codewhale` | `moonshotai/kimi-k3.1-pro` / `z-ai/glm-5.3-flash` / - / `poolside/laguna-xs-2.1` |
| `nvidia/goose` | `nvidia` | `goose` | `nvidia/nemotron-3-ultra-550b-a55b` / `nvidia/nemotron-3.5-super-vl-120b-a12b` / - / `nvidia/nemotron-3.5-lightning-30b-a3b` |
| `bifrost/goose` | `bifrost` | `goose` | `mistralai/mistral-large-4-1t-a52b` / `thinkingmachines/inkling-2-small` / - / `nvidia/nemotron-3.5-lightning-30b-a3b` |

Legacy harness names are still accepted and are resolved to their canonical harness: `anthropic/claude` ->
`anthropic/claude-code`, `gemini/antigravity` -> `google/antigravity`, `copilot/copilot` -> `microsoft/copilot`,
`goose/goose` -> `nvidia/goose`.

`ralph_loop_list_harnesses` returns the canonical harness list, the legacy alias map and the provider catalog
(api key env, base URL, CLI, API family, Decisions endpoint and Decisions model per provider).

## Polyglot Script Runner (`bin/script-runner`)

Both `bin/script-runner.sh` and `bin/script-runner.ps1` (and `bin/script-runner`) share identical polyglot source code that runs natively in both POSIX `sh`/`bash` and PowerShell:

```bash
# Run on Linux/macOS (or Git Bash):
./bin/script-runner.sh ralph-wiggum-loop --stdio
./bin/script-runner.sh setup-ralph-loop "Implement feature X" --max-iterations 10
./bin/script-runner.sh start-http-server start --host 127.0.0.1 --port 8080
./bin/script-runner.sh stop-hook
```

```powershell
# Run on Windows PowerShell:
pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 ralph-wiggum-loop --stdio
pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 setup-ralph-loop "Implement feature X" --max-iterations 10
pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 start-http-server start --host 127.0.0.1 --port 8080
pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 stop-hook
```

## Links

- [Deployment Guide](./deploy.md) — Full installation, MCP configuration, and Streamable HTTP service guide
- [Source Repository](https://github.com/sheldonrobinson/ralph-wiggum-loop)
- [Agent Plugins Specification](https://agent-plugins.org)
- [Agent Skills Specification](https://agentskills.io/specification)
- [Model Context Protocol Specification](https://modelcontextprotocol.io)
