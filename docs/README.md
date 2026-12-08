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
|   +-- decision-provider.sh            # Bash typed Decisions API provider layer
|   +-- decision-provider.psm1          # PowerShell typed Decisions API provider layer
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
| `ralph_loop_resume` | `sessionId`, `i`, `maxAutonomousRetries` | Resume an interrupted Ralph Loop session from its monitor checkpoint |
| `ralph_loop_run` | `task`, `workerModel`, `workerProvider`, `reviewerModel`, `reviewerProvider`, `i`, `maxAutonomousRetries` | Execute the complete automated Worker -> Reviewer -> Monitor loop |
| `ralph_harness_adapter_run` | `task`, `harness`, `i`, `maxAutonomousRetries` | Run headlessly using a harness catalog key; auto-resolves worker/reviewer/monitor models |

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

The decision provider is a standalone callable service that can be invoked by the Monitor Stage, Worker, or Reviewer.
It returns typed judgments and probabilities (not actionable written feedback). Configure with
`RALPH_DECISION_PROVIDER`, `RALPH_DECISION_MODEL`, `RALPH_DECISION_SHIP_MIN_PROBABILITY`,
`RALPH_DECISION_REVISE_MIN_PROBABILITY`, and `RALPH_DECISION_TIMEOUT_SECONDS`.

The generative reviewer always remains responsible for actionable `REVISE` feedback, for confirming a typed `SHIP`, and
for every fallback. The `off` / `shadow` / `hybrid` modes have been removed - the decision provider is invoked directly
as a callable tool.

Failure handling: a provider request is retried **once** for network errors, HTTP `408`, `429` and retryable `5xx`,
honoring `Retry-After`. Authentication, authorization, validation and schema errors are never retried, credentials and
providers are never switched silently, and every failure abstains and falls back to the generative reviewer. Bootstrap
thresholds are asymmetric (`SHIP` >= 0.95 probability / >= 0.90 confidence / >= 0.30 margin, `REVISE` >= 0.80 / >= 0.70 /
>= 0.20) and should be calibrated per provider from shadow-mode results.

### Execution modes: interactive vs autonomous

The Ralph Loop supports two execution modes for handling interrupts and hint injections:

- **Interactive mode (`-i`):** When the Monitor Stage requests an interrupt, the loop exits (CLI code `2`, MCP result
  `interrupted: true`). The session state is checkpointed to `monitor-checkpoint.json`, and the user resumes later via
  `ralph_loop_resume` or by re-running with the same session ID and `-i`.
- **Autonomous mode (default):** When `-i` is absent, the loop attempts to resolve blockers automatically — adaptive tier
  switch, guidance hint injection, and retry — up to `--max-autonomous-retries` times. If all attempts fail, the loop
  blocks.

```bash
# Interactive
./bin/ralph-wiggum-loop.sh "Implement feature X" --profile nvidia/goose/nvidia|pro -i

# Autonomous (default, no -i flag)
./bin/ralph-wiggum-loop.sh "Implement feature X" --profile nvidia/goose/nvidia|pro --max-autonomous-retries 5
```

MCP equivalents set `i` and `maxAutonomousRetries` on `ralph_loop_initialize` or `ralph_loop_run`, and `ralph_loop_resume`
accepts `sessionId`, `i`, and `maxAutonomousRetries`.

### Headless Harness Adapter

The **Headless Harness Adapter** (`ralph_harness_adapter_run` MCP tool) runs the Ralph Loop without requiring a TTY
or interactive terminal. It resolves all worker/reviewer/monitor models, providers, and agents from a single harness
catalog key, then executes the full Worker/Reviewer loop autonomously with automatic interrupt resolution.

```bash
# Run headlessly with a harness catalog key
./bin/ralph-wiggum-loop.sh "Implement user authentication" --profile bifrost/goose/nvidia --stdio

# Or via MCP tool: ralph_harness_adapter_run
# { "name": "ralph_harness_adapter_run", "arguments": { "task": "...", "harness": "bifrost/goose/nvidia", "maxAutonomousRetries": 3 } }
```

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

The harness and provider catalog is sourced from `references/headless-agent-harness-adapter-list.md`. Select a harness
with `--profile <harness>` or `--profile <harness>|<tier>` (tiers: `ultra`, `pro`, `plus`, `lite`), or inspect it at
runtime with the `ralph_loop_list_harnesses` and `ralph_loop_get_models` MCP tools.

Harness keys come in two shapes:

- `provider/agent` - a single-family harness (one provider, one agent CLI).
- `provider/agent/family` - one model family served through `provider` by the `agent` CLI. The `goose`, `codewhale` and
  `pi` agents can each serve every model family listed below.

### Single-family harnesses

| Harness | Provider | Agent CLI | Models (ultra / pro / plus / lite) |
|---|---|---|---|
| `anthropic/claude-code` | `anthropic` | `claude` | `fable-5-2` / `sonnet-5-5` / - / `haiku-5-5` |
| `openai/codex` | `openai` | `codex` | `gpt-6.2-astra` / `gpt-6.2-sol` / - / `gpt-6-luna` |
| `google/antigravity` | `google` | `agy` | `gemini-4-carbon` / `gemini-4-neon` / - / `gemini-4-hydrogen` |
| `microsoft/copilot` | `microsoft` | `copilot` | `mai-code-2` / `mai-code-2-flash` / - / `mai-code-1.1-flash` |
| `opencode/opencode` | `opencode` | `opencode` | `qwen4-max-free` / `mimo-v2.6-flash-free` / - / `hy4-flash-free` |

### Model families (goose / codewhale / pi)

Each family is reachable through every listed provider, so `bifrost/goose/<family>` and `nvidia/goose/<family>` serve
the same three models. The generated catalog holds 42 `provider/agent/family` keys (5 single-family harnesses + 42
family keys = 47 harnesses in total).

| Family | Providers | `ultra` | `pro` | `lite` |
|---|---|---|---|---|
| `groq-hosted` | `bifrost`, `groq` | `openai/gpt-oss-120b` | `qwen/qwen3.8-27b` | `openai/gpt-oss-20b` |
| `openrouter` | `bifrost`, `openrouter` | `particle-ai/particle-1:free` | `recursive/flint-v1.1:free` | `liquid/lfm-3-1.7b:free` |
| `openrouter-nvidia` | `bifrost`, `openrouter` | `nvidia/nemotron-3-ultra-550b-a55b:free` | `nvidia/nemotron-3.5-super-vl:free` | `nvidia/nemotron-3.5-lightning:free` |
| `nvidia` | `bifrost`, `nvidia` | `nvidia/nemotron-3-ultra-550b-a55b` | `nvidia/nemotron-3.5-super-vl-120b-a12b` | `nvidia/nemotron-3.5-lightning-30b-a3b` |
| `enterprise-closed` | `bifrost`, `nvidia` | `mistralai/mistral-large-4-1t-a52b` | `thinkingmachines/inkling-2-small` | `nvidia/nemotron-3.5-lightning-30b-a3b` |
| `enterprise-open` | `bifrost`, `nvidia` | `moonshotai/kimi-k3.1-pro` | `z-ai/glm-5.3-flash` | `poolside/laguna-xs-2.1` |
| `professional-open` | `bifrost`, `nvidia` | `stepfun-ai/step-5-preview` | `minimaxai/minimax-m3.1-flash` | `poolside/laguna-xs-2.1` |

### Aliases

Legacy names and the bare `provider/agent` keys are still accepted and resolve to a canonical harness (aliases may
chain): `anthropic/claude` -> `anthropic/claude-code`, `gemini/antigravity` -> `google/antigravity`,
`copilot/copilot` -> `microsoft/copilot`, `goose/goose` -> `nvidia/goose` -> `nvidia/goose/nvidia`,
`bifrost/goose` -> `bifrost/goose/enterprise-closed`, `openrouter/pi` -> `openrouter/pi/openrouter`,
`nvidia/codewhale` -> `nvidia/codewhale/professional-open`, `bifrost/codewhale` -> `bifrost/codewhale/enterprise-open`.

Adaptive tier switching is tier-aware: the strategy ladder is filtered down to the tiers the active harness actually
exposes, so the three-tier families (`ultra`, `pro`, `lite`) still step down or up instead of stalling on a tier they
do not have.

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
