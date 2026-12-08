# ralph-wiggum-loop

> **Multi-model iterative development agent plugin** â€” Ralph Loop with cross-model worker/reviewer architecture, spec-driven development skills, Stop hooks, and SHIP/REVISE decision engine.

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)
[![Agent Plugin](https://img.shields.io/badge/Agent--Plugins-v1.0.0-blue)](https://agent-plugins.org)
[![GitHub Pages](https://github.com/sheldonrobinson/ralph-wiggum-loop/actions/workflows/pages.yml/badge.svg)](https://sheldonrobinson.github.io/ralph-wiggum-loop)

## Overview

The Ralph Loop implements a two-phase iterative workflow where a **worker** model does the work and a **reviewer** model provides cross-model review, iterating until the reviewer says **"SHIP"**.

This project is a **cross-platform Agent Plugin** (`plugin.json`, `mcp.json`, `.agents/skills/ralph-wiggum-loop/` & `skills/ralph-wiggum-loop/`) with native implementations for:
- **Linux / macOS (Bash):** `bin/ralph-wiggum-loop.sh` (using `bin/mcp-sdk.sh`)
- **Windows (PowerShell):** `bin/ralph-wiggum-loop.ps1` (using `bin/mcp-sdk.psm1`)
- **Polyglot Runner:** `bin/script-runner.sh` / `bin/script-runner.ps1` (runs in both POSIX `sh`/`bash` and PowerShell)

## Prerequisites

- **All platforms:** [`jq`](https://jqlang.org/) must be installed and available on `PATH`. The Bash CLI, MCP server, and packaging script use it for JSON processing. The PowerShell implementation also uses `jq`: it is registered in `$script:SafeCommands` in `bin/ralph-wiggum-loop.ps1` as an allowed command for loop operations. PowerShell's MCP JSON-RPC transport itself is implemented in PowerShell.
- **Linux / macOS / WSL (Bash):** Bash is required. When using WSL, install `jq` inside the WSL distribution.
- **Windows (PowerShell):** Windows PowerShell 5.1 or PowerShell 7+ (`pwsh`) and `jq` are required.
- **Bash `streamable-http` mode:** `socat` or `nc` must also be installed. The PowerShell HTTP service uses the built-in .NET `HttpListener` instead.
- **Running worker/reviewer loops:** At least one supported LLM CLI must be installed and configured. This is not needed merely to start the MCP server or list its tools.

Install `jq` using your platform's package manager:

```bash
# Ubuntu / Debian / WSL
sudo apt update && sudo apt install -y jq

# macOS
brew install jq
```

```powershell
# Windows (PowerShell)
# For WSL, use the WSL installation command above instead.
winget install jqlang.jq
```

Verify that the CLI and server can find it:

```bash
# Bash
command -v jq
jq --version
```

```powershell
# PowerShell
Get-Command jq
jq --version
```

## Install on Windows (PowerShell)

From the repository root, run the native PowerShell installer:

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
```

This installs the complete plugin and the canonical Agent Skill to:

```text
$HOME\.agents\ralph-wiggum-loop\
$HOME\.agents\skills\ralph-wiggum-loop\
```

The installer uses only PowerShell file operations; no deployment module is required. Run the same command again to update an installation. The `bin`, embedded skill, canonical skill, and hooks/commands directories are mirrored, so stale files in those managed directories are removed.

Use `-AgentsRoot` to install both destinations below a different base directory:

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 -AgentsRoot C:\Temp\ralph-agents
```

For independent destinations, use `-PluginRoot` and `-SkillRoot` together:

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 `
  -PluginRoot D:\AgentPlugins\ralph-wiggum-loop `
  -SkillRoot D:\AgentSkills\ralph-wiggum-loop
```

After installation, use `$HOME\.agents\ralph-wiggum-loop` as `<install-folder>` in the MCP commands below, or substitute your custom plugin destination.

## Install Only the Agent Skill (`.agents/skills/`)

Per the [Agent Skills Specification](https://agentskills.io/specification), install just the skill to `.agents/skills/`:

```bash
# Project-level (.agents/skills/ralph-wiggum-loop) or User-level (~/.agents/skills/ralph-wiggum-loop)
mkdir -p .agents/skills
cp -R skills/ralph-wiggum-loop .agents/skills/ralph-wiggum-loop
```
```powershell
New-Item -ItemType Directory -Path .agents/skills -Force | Out-Null
Copy-Item -Recurse -Force skills/ralph-wiggum-loop .agents/skills/ralph-wiggum-loop
```
[![Ralph Wiggum Loop MCP server](https://mcprush.com/badge/ralph-wiggum-loop-mcp/card.svg)](https://mcprush.com/to/ralph-wiggum-loop-mcp?ref=badge)

## OS-Specific MCP Servers (`mcp.json`)

| MCP Server Name | OS / Runtime | Transport | Command / Endpoint |
|---|---|---|---|
| `ralph-wiggum-loop` | Linux / macOS (Bash) | `stdio` | `./bin/script-runner ralph-wiggum-loop --stdio` |
| `ralph-wiggum-loop-sh` | Linux / macOS (POSIX `sh` wrapper) | `stdio` | `sh ${PLUGIN_ROOT}/bin/script-runner.sh --use-sh ralph-wiggum-loop --stdio` |
| `ralph-wiggum-loop-pwsh` | Windows (PowerShell 7+) | `stdio` | `pwsh -NoProfile -ExecutionPolicy Bypass -File ${PLUGIN_ROOT}/bin/script-runner.ps1 --use-pwsh ralph-wiggum-loop --stdio` |
| `ralph-wiggum-loop-powershell` | Windows (PowerShell 5.1) | `stdio` | `powershell.exe -NoProfile -ExecutionPolicy Bypass -File ${PLUGIN_ROOT}/bin/script-runner.ps1 --use-pwsh ralph-wiggum-loop --stdio` |
| `ralph-wiggum-loop-http` | Cross-Platform | `streamable-http` | `http://127.0.0.1:8080/mcp` |

## Quick Start

### 1. CLI Mode
- **Linux / macOS (Bash):**
  ```bash
  ./bin/ralph-wiggum-loop.sh "Implement user authentication with JWT tokens" --profile nvidia/goose/nvidia|pro
  ```
- **Windows (PowerShell):**
  ```powershell
  pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\ralph-wiggum-loop.ps1 "Implement user authentication with JWT tokens" --profile nvidia/goose/nvidia|pro
  ```

### 2. MCP Server (`stdio` Mode)
- **Linux / macOS (Bash):**
  ```bash
  ./bin/script-runner.sh ralph-wiggum-loop --stdio
  ```
- **Windows (PowerShell):**
  ```powershell
  pwsh -NoProfile -ExecutionPolicy Bypass -File "<install-folder>\bin\script-runner.ps1" --use-pwsh ralph-wiggum-loop --stdio
  ```

> Use `--stdio` exactly (not `-Stdio`). MCP stdio is a persistent JSON-RPC channel: the client keeps stdin open while sending requests, and the server streams responses without waiting for EOF. Closing stdin ends the server session. Both Bash and PowerShell environments require `jq` on `PATH` as described in [Prerequisites](#prerequisites).

### 3. MCP Server (`streamable-http` Service Mode)
- **Linux / macOS (Bash):**
  ```bash
  ./bin/script-runner.sh start-http-server start --host 127.0.0.1 --port 8080
  ```
- **Windows (PowerShell):**
  ```powershell
  pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 start-http-server start --host 127.0.0.1 --port 8080
  ```

**Verify the server is responding:**
```bash
# Check status
./bin/script-runner.sh start-http-server status --host 127.0.0.1 --port 8080

# List available tools (POST to the MCP endpoint)
curl -X POST http://127.0.0.1:8080/mcp \
  -H "Content-Type: application/json" \
  -H "mcp-session-id: test-session" \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}'
```

**Stop the server:**
```bash
./bin/script-runner.sh start-http-server stop --host 127.0.0.1 --port 8080
```

> **Port conflict:** If port `8080` is already in use by another process, the server will fail to bind. Check with `netstat -ano | findstr :8080` (Windows) or `lsof -i :8080` (Linux/macOS), then either free the port or use a different one (`--port 8081`).

## Documentation

- [Skill & Agent Instructions](./skills/ralph-wiggum-loop/SKILL.md) â€” OS selection rules, loop execution modes, and Streamable HTTP setup
- [Full Documentation](./docs/README.md) â€” API reference, tools, state management
- [Deployment Guide](https://sheldonrobinson.github.io/ralph-wiggum-loop/deploy) â€” Install and configure

## Decision Model and Decision Provider Layer

The loop includes two optional, independent decision layers:

- **Goal-tree decision model** - `ralph_loop_decide` evaluates the current goal-tree node and returns exactly one of
  `COMPLETE` (task completed), `REVISIT` (update the task and continue with information from the session/history), or
  `INDETERMINATE` (insufficient information - add child nodes to gather more). Configure with `RALPH_GOAL_DECISION_MODEL`,
  `RALPH_GOAL_DECISION_PROVIDER`, `RALPH_GOAL_DECISION_AGENT`, and `RALPH_GOAL_DECISION_STRATEGY`.
- **Typed Decisions API layer** - an optional provider (`openai`, `azure-openai`, `gemini`, `microsoft-foundry`) that can be
  called by the Monitor Stage, Worker, or Reviewer as a standalone service. It returns typed judgments and probabilities
  (not actionable written feedback). Configure with `RALPH_DECISION_PROVIDER`, `RALPH_DECISION_MODEL`,
  `RALPH_DECISION_SHIP_MIN_PROBABILITY`, `RALPH_DECISION_REVISE_MIN_PROBABILITY`, and `RALPH_DECISION_TIMEOUT_SECONDS`.
  The generative reviewer always remains responsible for actionable `REVISE` feedback, for confirming a typed `SHIP`, and
  for every fallback. The `off` / `shadow` / `hybrid` modes have been removed - the decision provider is invoked directly
  as a callable tool.

See [skills/ralph-wiggum-loop/SKILL.md](./skills/ralph-wiggum-loop/SKILL.md) section 5 for the full contract.

## Headless Harness Adapter

The **Headless Harness Adapter** runs the Ralph Loop without requiring a TTY or interactive terminal. It resolves all worker/reviewer/monitor models, providers, and agents from a single harness catalog key, then executes the full Worker/Reviewer loop autonomously with automatic interrupt resolution.

```bash
# Run headlessly with a harness catalog key
./bin/ralph-wiggum-loop.sh "Implement user authentication" --profile bifrost/goose/nvidia --stdio

# Or via MCP tool: ralph_harness_adapter_run
# { "name": "ralph_harness_adapter_run", "arguments": { "task": "...", "harness": "bifrost/goose/nvidia", "maxAutonomousRetries": 3 } }
```

The adapter:
1. Resolves the harness key from the dynamic catalog (e.g. `bifrost/goose/nvidia` → worker/reviewer/monitor models+providers+agents)
2. Initializes a Ralph Loop session with the resolved configuration
3. Runs Work → Review iterations autonomously
4. Auto-resolves interrupts via adaptive tier switching, hint injection, and retry
5. Returns `SHIP` when approved, or `REVISE` with feedback

See [skills/ralph-wiggum-loop/SKILL.md](./skills/ralph-wiggum-loop/SKILL.md) section 4.2 for the full contract.

## Interactive vs Autonomous Mode

The Ralph Loop supports two execution modes for handling interrupts and hint injections:

### Interactive vs Autonomous mode

**Interactive mode (`-i`):** When the Monitor Stage requests an interrupt (e.g., via the decision provider), the loop exits with code 2 (CLI) or returns an `interrupted: true` result (MCP). The session state is persisted to `monitor-checkpoint.json`, and the user can resume later:

```bash
# Run interactively - exits on interrupt
./bin/ralph-wiggum-loop.sh "Implement feature X" --profile nvidia/goose/nvidia|pro -i

# Resume from the interrupted checkpoint
./bin/ralph-wiggum-loop.sh "Implement feature X" --session-id ralph-20261207120000 -i
```

MCP equivalent:
```json
{ "name": "ralph_loop_resume", "arguments": { "sessionId": "ralph-20261207120000", "i": true } }
```

**Autonomous mode (default):** When `-i` is absent, the loop attempts to resolve blockers automatically: it tries an adaptive tier switch, injects a guidance hint, and retries — up to `--max-autonomous-retries` times. If all attempts fail, the loop blocks and exits.

```bash
# Auto-resolve blockers up to 5 times (default mode, no -i flag)
./bin/ralph-wiggum-loop.sh "Implement feature X" \
  --profile nvidia/goose/nvidia|pro \
  --max-autonomous-retries 5
```

MCP equivalent:
```json
{ "name": "ralph_loop_run", "arguments": { "task": "Implement feature X", "i": false, "maxAutonomousRetries": 5 } }
```

Both modes support `ralph_loop_add_hint` to inject contextual guidance before the next Work or Review stage.

## Available Harnesses and Providers

The agent/provider catalog is sourced from
[`references/headless-agent-harness-adapter-list.md`](./references/headless-agent-harness-adapter-list.md).

Harness keys come in two shapes:

- `provider/agent` - a single-family harness (one provider, one agent CLI).
- `provider/agent/family` - one model family served through `provider` by the `agent` CLI. The `goose`, `codewhale` and
  `pi` agents can each serve every model family listed below.

Select a harness with `--profile <harness>` or `--profile <harness>|<tier>` (tiers: `ultra`, `pro`, `plus`, `lite`).

### Single-family harnesses

| Harness | Provider | Agent CLI |
|---|---|---|
| `anthropic/claude-code` | `anthropic` | `claude` |
| `openai/codex` | `openai` | `codex` |
| `google/antigravity` | `google` | `agy` |
| `microsoft/copilot` | `microsoft` | `copilot` |
| `opencode/opencode` | `opencode` | `opencode` |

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

Legacy names and the bare `provider/agent` keys still resolve (aliases may chain):

| Alias | Resolves to |
|---|---|
| `anthropic/claude` | `anthropic/claude-code` |
| `gemini/antigravity` | `google/antigravity` |
| `copilot/copilot` | `microsoft/copilot` |
| `goose/goose` | `nvidia/goose` -> `nvidia/goose/nvidia` |
| `nvidia/goose` | `nvidia/goose/nvidia` |
| `bifrost/goose` | `bifrost/goose/enterprise-closed` |
| `openrouter/pi` | `openrouter/pi/openrouter` |
| `nvidia/codewhale` | `nvidia/codewhale/professional-open` |
| `bifrost/codewhale` | `bifrost/codewhale/enterprise-open` |

Adaptive tier switching is tier-aware: the strategy ladder is filtered down to the tiers the active harness actually
exposes, so the three-tier families (`ultra`, `pro`, `lite`) still step down or up instead of stalling on a tier they
do not have. The `ralph_loop_list_harnesses` MCP tool returns the canonical harnesses, the alias map and the provider
catalog (API key env, base URL, CLI, API family, Decisions endpoint and model).

See [skills/ralph-wiggum-loop/SKILL.md](./skills/ralph-wiggum-loop/SKILL.md) section 4.1 for the full model tables.

## Repository

- **Source:** <https://github.com/sheldonrobinson/ralph-wiggum-loop>
- **Agent Plugin Spec:** <https://agent-plugins.org>
- **MCP Spec:** <https://modelcontextprotocol.io>

## License

MIT
