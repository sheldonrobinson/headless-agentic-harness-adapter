---
layout: default
title: Documentation - Headless Agentic Harness Adapter
---

# Headless Agentic Harness Adapter

> **Headless Agentic Harness Adapter** — multi-model iterative development agent plugin with cross-model worker/reviewer architecture, Agent Skills (`.agents/skills/`), Stop hooks, and SHIP/REVISE decision engine.

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)
[![Agent Plugin](https://img.shields.io/badge/Agent--Plugins-v1.0.0-blue)](https://agent-plugins.org)
[![Agent Skills](https://img.shields.io/badge/Agent--Skills-v1.0-green)](https://agentskills.io/specification)
[![GitHub Pages](https://github.com/sheldonrobinson/headless-agentic-harness-adapter/actions/workflows/pages.yml/badge.svg)](https://sheldonrobinson.github.io/headless-agentic-harness-adapter)

## Overview

The **Headless Agentic Harness Adapter** plugin implements an iterative development workflow combining:
1. **Multi-Model Worker/Reviewer Architecture:** A **Worker** model implements changes while an independent **Reviewer** model (from a different LLM provider/family) evaluates the submission and renders a **`SHIP`** or **`REVISE`** verdict.
2. **In-Session Self-Referential Stop Hooks:** A `Stop` hook intercepts session exit and re-feeds the prompt until `<promise>DONE</promise>` or `SHIP` is reached.
3. **Cross-Platform Polyglot Execution:** Native Bash (`bin/haha.sh` + `bin/mcp-sdk.sh`) for Linux/macOS and PowerShell (`bin/haha.ps1` + `bin/mcp-sdk.psm1`) for Windows, unified behind the polyglot `bin/script-runner`.

---

## Package Structure

```text
headless-agentic-harness-adapter/
+-- plugin.json                         # Agent Plugins v1.0.0 manifest
+-- mcp.json                            # MCP Server configurations (stdio & streamable-http)
+-- bin/
|   +-- script-runner                   # Polyglot runner (POSIX sh / Bash & PowerShell)
|   +-- script-runner.cmd               # Windows CMD launcher -> script-runner.ps1
|   +-- script-runner.sh                # Polyglot runner (.sh entry point)
|   +-- script-runner.ps1               # Polyglot runner (.ps1 entry point)
|   +-- mcp-sdk.sh                      # Generic Bash MCP SDK (stdio + streamable-http)
|   +-- mcp-sdk.psm1                    # Generic PowerShell MCP SDK (stdio + streamable-http)
|   +-- haha.sh            # Bash MCP server & CLI loop runner
|   +-- haha.ps1           # PowerShell MCP server & CLI loop runner
|   +-- decision-provider.sh            # Bash typed Decisions API provider layer
|   +-- decision-provider.psm1          # PowerShell typed Decisions API provider layer
+-- .agents/skills/headless-agentic-harness-adapter/   # Canonical Agent Skills installation path
|   +-- SKILL.md                        # Skill metadata & instructions
|   +-- references/
|   |   +-- spec-template.md            # Feature specification template
|   |   +-- checklist.md                # Worker & Reviewer quality checklist
|   +-- scripts/
|       +-- setup-haha.{sh,ps1}   # Initialize .agents/haha-loop.local.md
|       +-- start-http-server.{sh,ps1}  # Manage streamable-http MCP service
+-- skills/headless-agentic-harness-adapter/           # Agent Plugins v1.0.0 fixed skill discovery mirror
+-- io.github.sheldonrobinson.headless-agentic-harness-adapter/          # Client extension hooks & slash commands
|   +-- hooks/
|   |   +-- hooks.json
|   |   +-- stop-hook.{sh,ps1}
|   +-- commands/
|       +-- haha-loop.md
|       +-- cancel-haha.md
|       +-- help.md
```

---

## MCP Servers (`mcp.json`)

| Server Key | Platform / Runtime | Transport | Command / Endpoint |
|---|---|---|---|
| `Haha` | Cross-Platform (`script-runner`) | `stdio` | `./bin/script-runner Haha --stdio` |
| `Haha-sh` | Linux / macOS (Bash) | `stdio` | `./bin/script-runner.sh --use-sh Haha --stdio` |
| `Haha-pwsh` | Windows (PowerShell 7+) | `stdio` | `pwsh -NoProfile -ExecutionPolicy Bypass -File ${PLUGIN_ROOT}/bin/script-runner.ps1 --use-pwsh Haha --stdio` |
| `Haha-powershell` | Windows (PowerShell 5.1) | `stdio` | `powershell.exe -NoProfile -ExecutionPolicy Bypass -File ${PLUGIN_ROOT}/bin/script-runner.ps1 --use-pwsh Haha --stdio` |
| `Haha-http` | Cross-Platform | `streamable-http` | `http://127.0.0.1:8080/mcp` |

---

## MCP Tools Reference

| Tool Name | Required Arguments | Description |
|---|---|---|
| `Haha_initialize` | `task`, `workerModel`, `workerProvider`, `reviewerModel`, `reviewerProvider` | Initialize a new Headless Agentic Harness Adapter session |
| `Haha_get_task` | *(optional `sessionId`)* | Retrieve the task description and guidelines for the Worker phase |
| `Haha_submit_work` | `work`, `summary`, `iteration` | Submit Worker implementation and summary, transitioning to `REVIEW` |
| `Haha_get_work` | *(optional `sessionId`)* | Retrieve submitted Worker output and summary for the Reviewer phase |
| `Haha_submit_review` | `decision` (`SHIP` \| `REVISE`), `iteration` *(+ `feedback` if `REVISE`)* | Submit Reviewer verdict (`SHIP` completes session; `REVISE` advances iteration) |
| `Haha_get_feedback` | *(optional `sessionId`)* | Retrieve Reviewer feedback for the next Worker iteration |
| `Haha_get_status` | *(optional `sessionId`)* | Inspect current iteration, phase (`WORK`, `REVIEW`, `COMPLETE`), and status |
| `Haha_get_config` | *(optional `sessionId`)* | Inspect configured Worker, Reviewer, and Monitor models/providers |
| `Haha_reset` | *(optional `sessionId`)* | Clean up and delete session state |
| `Haha_block` | `reason` | Mark the current iteration as blocked (`Haha-BLOCKED.md`) |
| `Haha_decide` | `iteration` *(+ `task`, `work`, `summary`, `feedback`)* | Evaluate the goal-tree node: `COMPLETE`, `REVISIT`, or `INDETERMINATE` |
| `Haha_add_hint` | `text` *(+ `type`, `source`, `sessionId`)* | Add a hint injected into the next Work and Review stages (interrupt/resume workflow) |
| `Haha_resume` | `sessionId`, `i`, `maxAutonomousRetries` | Resume an interrupted Headless Agentic Harness Adapter session from its monitor checkpoint |
| `Haha_run` | `task`, `workerModel`, `workerProvider`, `reviewerModel`, `reviewerProvider`, `i`, `maxAutonomousRetries` | Execute the complete automated Worker -> Reviewer -> Monitor loop |
| `Haha_harness_adapter_run` | `task`, `harness`, `i`, `maxAutonomousRetries` | Run headlessly using a harness catalog key; auto-resolves worker/reviewer/monitor models |

---

## Decision Model and Decision Provider Layer

Two optional, independent decision layers sit on top of the Worker -> Reviewer loop:

### Goal-tree decision model

`Haha_decide` evaluates the current goal-tree node and returns exactly one of:

| Decision | Meaning |
|---|---|
| `COMPLETE` | The task has completed; the loop terminates successfully |
| `REVISIT` | Update the task and continue running with information from the session/history |
| `INDETERMINATE` | Insufficient information to decide; child nodes are added to gather more information |

Configure with `HAHA_GOAL_DECISION_MODEL`, `HAHA_GOAL_DECISION_PROVIDER`, `HAHA_GOAL_DECISION_AGENT`, and
`HAHA_GOAL_DECISION_STRATEGY`. The state is stored in `decision.json` (with `reasoning` and `childNodes`) and copied
into `history/iteration_N/`.

### Typed Decisions API provider layer (optional)

A separate provider layer wraps the existing review flow with typed judgments from the native Decisions APIs:

| Provider | Endpoint | Model example |
|---|---|---|
| `openai` | `/v1/decisions` | `gpt-6-luna` |
| `azure-openai` | `/openai/v1/decisions` | Azure deployment name |
| `gemini` | `/v1beta/decisions` | `gemini-decision-1` |
| `microsoft-foundry` | `/providers/microsoft/v1/systemone` | Foundry deployment name |
| `microsoft-copilot` | `/v1/decisions` | `microsoft-decision-1.1` |
| `openrouter` | `/decisions` | `perplexity/pplx-decider-v1.3:free` |
| `opencode` | `/systemone` | `jev-1.13-free` |
| `nvidia` | `/v1/systemone` | `perplexity-ai/pplx-decider-v1.3` |
| `bifrost` | `/v1/systemone` | `SystemOne/LiquidAI/d1-Omni-2B-GGUF:Q8_0` |
| `llamacpp` | `/v1/systemone` | `LiquidAI/d1-Omni-2B-GGUF:Q8_0` |
| `typesafe` | `/systemone` | `jev-latest` |
| `aisense` | `/v1/decide` | `rules` |

Agent compatibility (`Haha_list_harnesses` -> `decisionCompatibility`): `claude-code` -> TypeSafe, `codex` -> OpenAI,
`copilot` -> Microsoft Copilot, `antigravity` -> Gemini, and `oh-my-pi` / `opencode` / `codewhale` / `goose` -> AISense
(default), OpenRouter, OpenCode, Bifrost, NVIDIA, or LlaMaCpp.

All of the above provider configuration is externalized to the `decisionProviderConfig` section of `config.json`
(questions and options, option descriptions, question instructions, thresholds, provider/agent aliases, the
default-provider map, goose-family lists, and one contract per provider: `displayName`, `defaultModel`, request
contract `decisions` | `systemone` | `systemone-instructions`, endpoint `path`, `baseUrl` env/default/host:port mode,
and `auth` header/env chain - secrets are referenced by env-var name only, never values). Both engines overlay the
section per key on identical built-in defaults, so an absent file/section keeps today's behavior and a partial section
only overrides the keys it mentions. Discovery order: `HAHA_CONFIG` env path, else `<plugin-root>/config.json`, else
script-relative `../config.json`.

The decision provider is a standalone callable service that can be invoked by the Monitor Stage, Worker, or Reviewer.
It returns typed judgments and probabilities (not actionable written feedback). Configure with
`HAHA_DECISION_PROVIDER`, `HAHA_DECISION_MODEL`, `HAHA_DECISION_SHIP_MIN_PROBABILITY`,
`HAHA_DECISION_REVISE_MIN_PROBABILITY`, and `HAHA_DECISION_TIMEOUT_SECONDS`.

`Haha_get_config` returns `decisionDiagnostics`, which reports the resolved `provider` (also exposed as
`normalizedProvider`), the raw configured `alias` before normalization, `displayName`, the `agent` the
selection was made for, `compatible`, `supported`, and `fallbackReason`.

The generative reviewer always remains responsible for actionable `REVISE` feedback, for confirming a typed `SHIP`, and
for every fallback. The decision provider is a standalone callable service that is always invoked directly - there are
no `off` / `shadow` / `hybrid` modes.

Failure handling: a provider request is retried **once** for network errors, HTTP `408`, `429` and retryable `5xx`,
honoring `Retry-After`. Authentication, authorization, validation and schema errors are never retried, credentials and
providers are never switched silently, and every failure abstains and falls back to the generative reviewer. Bootstrap
thresholds are asymmetric (`SHIP` >= 0.95 probability / >= 0.90 confidence / >= 0.30 margin, `REVISE` >= 0.80 / >= 0.70 /
>= 0.20) and should be calibrated per provider from representative provider results.

Vendor-conformance fixtures verify locally generated requests against repository expectations; they are not live vendor
response captures. The changed Gemini, Microsoft Copilot, NVIDIA, and Bifrost contracts still require credentialed live
verification before external API acceptance can be claimed.

### Execution modes: interactive vs autonomous

The Headless Agentic Harness Adapter supports two execution modes for handling interrupts and hint injections:

- **Interactive mode (`-i`):** When the Monitor Stage requests an interrupt, the loop exits (CLI code `2`, MCP result
  `interrupted: true`). The session state is checkpointed to `monitor-checkpoint.json`, and the user resumes later via
  `Haha_resume` or by re-running with the same session ID and `-i`.
- **Autonomous mode (default):** When `-i` is absent, the loop attempts to resolve blockers automatically — adaptive tier
  switch, guidance hint injection, and retry — up to `--max-autonomous-retries` times. If all attempts fail, the loop
  blocks.

```bash
# Interactive
./bin/haha.sh "Implement feature X" --profile 'nvidia/goose/nvidia|pro' -i

# Autonomous (default, no -i flag)
./bin/haha.sh "Implement feature X" --profile 'nvidia/goose/nvidia|pro' --max-autonomous-retries 5
```

MCP equivalents set `i` and `maxAutonomousRetries` on `Haha_initialize` or `Haha_run`, and `Haha_resume`
accepts `sessionId`, `i`, and `maxAutonomousRetries`.

### Headless Agentic Harness Adapter

The **Headless Agentic Harness Adapter** (`Haha_harness_adapter_run` MCP tool) runs without requiring a TTY
or interactive terminal. It resolves all worker/reviewer/monitor models, providers, and agents from a single harness
catalog key, then executes the full Worker/Reviewer loop autonomously with automatic interrupt resolution.

```bash
# Run headlessly with a harness catalog key
./bin/haha.sh "Implement user authentication" --profile bifrost/goose/nvidia --stdio

# Or via MCP tool: Haha_harness_adapter_run
# { "name": "Haha_harness_adapter_run", "arguments": { "task": "...", "harness": "bifrost/goose/nvidia", "maxAutonomousRetries": 3 } }
```

Parity test suites (Bash and PowerShell twins, same expectations):

```bash
bash tests/decision-provider/test-decision-provider.sh
bash tests/decision-provider/test-haha-layer.sh
bash tests/decision-provider/test-mcp-tools.sh
```

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File tests/decision-provider/test-decision-provider.ps1
pwsh -NoProfile -ExecutionPolicy Bypass -File tests/decision-provider/test-haha-layer.ps1
pwsh -NoProfile -ExecutionPolicy Bypass -File tests/decision-provider/test-mcp-tools.ps1
```

## Agent Feature Parity

As of v1.4.0 every supported agent CLI receives the same feature set from the Headless Agentic
Harness Adapter — there are no second-class agents:

- **Per-session state:** each invocation runs inside an isolated per-session state directory
  (the loop enters it and restores the previous directory afterwards), keeping agent session data,
  logs, and scratch files contained per session.
- **Session create/resume:** Worker, Reviewer, and Monitor calls create a session on the first
  iteration and resume the same session on later iterations. claude uses deterministic UUIDs
  (`--session-id` / `--resume`), codex uses `exec ... resume <id>` (self-healing), copilot uses
  `--name=` / `--resume=`, opencode uses `ses_`-prefixed ids, oh-my-pi uses `--session-id=<uuid>`
  (open-or-start), and goose uses named sessions. Runs without a session id are stateless
  (claude `--no-session-persistence`, codex `--ephemeral`, oh-my-pi `--no-session`, goose
  `--no-session`). codewhale `exec` runs stateless because it cannot start a session under a
  caller-supplied id.
- **Tool auto-approval:** headless-safe approval flags are applied for every agent so autonomous
  iterations never block on a TTY prompt (`--permission-mode bypassPermissions`,
  `--dangerously-bypass-approvals-and-sandbox`, `--dangerously-skip-permissions`, `--yolo`,
  `--auto`, `--auto-approve --approval-mode=yolo`, `--permission-mode full-access`).

All invocation patterns were verified against each CLI's `--help` output and live probes; see
[docs/deploy.md § 7](./deploy.md#7-supported-agents-and-clis) for the per-agent commands.

## Available Harnesses and Providers

The harness and provider catalog is sourced from `references/headless-agent-harness-adapter-list.md`. Select a harness
with `--profile <harness>` or `--profile <harness>|<tier>` (tiers: `ultra`, `pro`, `lite`), or inspect it at
runtime with the `Haha_list_harnesses` and `Haha_get_models` MCP tools. The `|` is a shell
metacharacter, so quote the whole value in CLI commands: `--profile 'nvidia/goose/nvidia|pro'`.

Harness keys come in two shapes:

- `provider/agent` - a single-family harness (one provider, one agent CLI).
- `provider/agent/family` - one model family served through `provider` by the `agent` CLI. The `goose`, `codewhale` and
  `oh-my-pi` agents can each serve every model family listed below.

### Single-family harnesses

| Harness | Provider | Agent CLI | Models (ultra / pro / lite) |
|---|---|---|---|
| `anthropic/claude-code` | `anthropic` | `claude` | `fable-5-2` / `sonnet-5-5` / - / `haiku-5-5` |
| `openai/codex` | `openai` | `codex` | `gpt-6.2-astra` / `gpt-6.2-sol` / - / `gpt-6-luna` |
| `google/antigravity` | `google` | `agy` | `gemini-4-carbon` / `gemini-4-neon` / - / `gemini-4-hydrogen` |
| `microsoft/copilot` | `microsoft` | `copilot` | `mai-code-2` / `mai-code-2-flash` / - / `mai-code-1.1-flash` |
| `opencode/opencode` | `opencode` | `opencode` | `qwen4-max-free` / `mimo-v2.6-flash-free` / - / `hy4-flash-free` |

### Multi-family agents

The three multi-family agents are driven by these CLIs:

| Agent | Agent CLI |
|---|---|
| `goose` | `goose` |
| `codewhale` | `codewhale` |
| `oh-my-pi` | `omp` |

The `oh-my-pi` agent is driven by the `omp` CLI - see <https://omp.sh/docs/cli> (source:
<https://github.com/can1357/oh-my-pi>).

### Model families (goose / codewhale / oh-my-pi)

Each family is reachable through every listed provider, so `bifrost/goose/<family>` and `nvidia/goose/<family>` serve
the same three models. The generated catalog holds 42 `provider/agent/family` keys (5 single-family harnesses + 42
family keys = 47 harnesses in total).

| Family | Providers | `ultra` | `pro` | `lite` |
|---|---|---|---|---|
| `groq-hosted` | `bifrost`, `groq` | `openai/gpt-oss-120b` | `qwen/qwen3.8-27b` | `openai/gpt-oss-20b` |
| `openrouter` | `bifrost`, `openrouter` | `meta/muse-ember-1.1:free` | `recursive/flint-v1.1:free` | `liquid/lfm-3-1.7b:free` |
| `openrouter-nvidia` | `bifrost`, `openrouter` | `nvidia/nemotron-3-ultra-550b-a55b:free` | `nvidia/nemotron-3.5-super-vl:free` | `nvidia/nemotron-3.5-lightning:free` |
| `nvidia` | `bifrost`, `nvidia` | `nvidia/nemotron-3-ultra-550b-a55b` | `nvidia/nemotron-3.5-super-vl-120b-a12b` | `nvidia/nemotron-3.5-lightning-30b-a3b` |
| `enterprise-closed` | `bifrost`, `nvidia` | `thinkingmachines/inkling-2-small` | `nvidia/nemotron-3.5-super-vl-120b-a12b` | `thinkingmachines/inkling-2-mini` |
| `enterprise-open` | `bifrost`, `nvidia` | `moonshotai/kimi-k3.1-pro` | `z-ai/glm-5.3-flash` | `poolside/laguna-xs-2.1` |
| `professional-open` | `bifrost`, `nvidia` | `stepfun-ai/step-5-preview` | `minimaxai/minimax-m3.1-flash` | `poolside/laguna-xs-2.1` |

### Aliases

Legacy names and the bare `provider/agent` keys are still accepted and resolve to a canonical harness (aliases may
chain): `anthropic/claude` -> `anthropic/claude-code`, `gemini/antigravity` -> `google/antigravity`,
`copilot/copilot` -> `microsoft/copilot`, `goose/goose` -> `nvidia/goose` -> `nvidia/goose/nvidia`,
`bifrost/goose` -> `bifrost/goose/enterprise-closed`, `openrouter/oh-my-pi` -> `openrouter/oh-my-pi/openrouter`,
`nvidia/codewhale` -> `nvidia/codewhale/professional-open`, `bifrost/codewhale` -> `bifrost/codewhale/enterprise-open`.

Adaptive tier switching is tier-aware: the strategy ladder is filtered down to the tiers the active harness actually
exposes, so the three-tier families (`ultra`, `pro`, `lite`) still step down or up instead of stalling on a tier they
do not have.

`Haha_list_harnesses` returns the canonical harness list, the legacy alias map and the provider catalog
(api key env, base URL, CLI, API family, Decisions endpoint and Decisions model per provider).

## Polyglot Script Runner (`bin/script-runner`)

Both `bin/script-runner.sh` and `bin/script-runner.ps1` (and `bin/script-runner`) share identical polyglot source code that runs natively in both POSIX `sh`/`bash` and PowerShell:

```bash
# Run on Linux/macOS (or Git Bash):
./bin/script-runner.sh Haha --stdio
./bin/script-runner.sh setup-haha "Implement feature X" --max-iterations 10
./bin/script-runner.sh start-http-server start --host 127.0.0.1 --port 8080
./bin/script-runner.sh stop-hook
```

```powershell
# Run on Windows PowerShell:
pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 Haha --stdio
pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 setup-haha "Implement feature X" --max-iterations 10
pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 start-http-server start --host 127.0.0.1 --port 8080
pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 stop-hook
```

## Links

- [Deployment Guide](./deploy.md) — Full installation, MCP configuration, and Streamable HTTP service guide
- [Source Repository](https://github.com/sheldonrobinson/headless-agentic-harness-adapter)
- [Agent Plugins Specification](https://agent-plugins.org)
- [Agent Skills Specification](https://agentskills.io/specification)
- [Model Context Protocol Specification](https://modelcontextprotocol.io)


