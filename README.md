# Headless Agentic Harness Adapter

> **Headless Agentic Harness Adapter** — multi-model iterative development agent plugin with cross-model worker/reviewer architecture, spec-driven development skills, Stop hooks, and SHIP/REVISE decision engine.

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)
[![Agent Plugin](https://img.shields.io/badge/Agent--Plugins-v1.0.0-blue)](https://agent-plugins.org)
[![GitHub Pages](https://github.com/sheldonrobinson/headless-agentic-harness-adapter/actions/workflows/pages.yml/badge.svg)](https://sheldonrobinson.github.io/headless-agentic-harness-adapter)

## Overview

The Headless Agentic Harness Adapter implements a two-phase iterative workflow where a **worker** model does the work and a **reviewer** model provides cross-model review, iterating until the reviewer says **"SHIP"**.

This project is a **cross-platform Agent Plugin** (`plugin.json`, `mcp.json`, `.agents/skills/headless-agentic-harness-adapter/` & `skills/headless-agentic-harness-adapter/`) with native implementations for:
- **Linux / macOS (Bash):** `bin/haha.sh` (using `bin/mcp-sdk.sh`)
- **Windows (PowerShell):** `bin/haha.ps1` (using `bin/mcp-sdk.psm1`)
- **Polyglot Runner:** `bin/script-runner.sh` / `bin/script-runner.ps1` (runs in both POSIX `sh`/`bash` and PowerShell)

## Prerequisites

- **All platforms:** [`jq`](https://jqlang.org/) must be installed and available on `PATH`. The Bash CLI, MCP server, and packaging script use it for JSON processing. The PowerShell implementation also uses `jq`: it is registered in `$script:SafeCommands` in `bin/haha.ps1` as an allowed command for loop operations. PowerShell's MCP JSON-RPC transport itself is implemented in PowerShell.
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

**Optional:** [`worktrunk`](https://worktrunk.dev/) (`wt`) for worktree-centric workflows (worktree management, LLM-assisted commits, project hooks via `.config/wt.toml`). The pool runner itself uses plain `git worktree` and does not require it. Install it if not found:

```bash
# Linux / macOS
curl -fsSL https://github.com/max-sixty/worktrunk/releases/latest/download/worktrunk-installer.sh | sh
```

```powershell
# Windows (PowerShell)
powershell -ExecutionPolicy ByPass -c "irm https://github.com/max-sixty/worktrunk/releases/latest/download/worktrunk-installer.ps1 | iex"
```

## Install on Windows (PowerShell)

One-shot install without cloning:

```powershell
irm https://raw.githubusercontent.com/sheldonrobinson/headless-agentic-harness-adapter/main/install.ps1 | iex
```

Set `$env:HAHA_AGENTS_ROOT` (or `HAHA_PLUGIN_ROOT` / `HAHA_SKILL_ROOT`) to override destinations, and `$env:HAHA_INSTALL_REF` to pin a branch or release tag (defaults to `main`).

From the repository root, run the native PowerShell installer:

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
```

This installs the complete plugin and the canonical Agent Skill to:

```text
$HOME\.agents\headless-agentic-harness-adapter\
$HOME\.agents\skills\headless-agentic-harness-adapter\
```

The installer uses only PowerShell file operations; no deployment module is required. Run the same command again to update an installation. The `bin`, embedded skill, canonical skill, and hooks/commands directories are mirrored, so stale files in those managed directories are removed.

Use `-AgentsRoot` to install both destinations below a different base directory:

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 -AgentsRoot C:\Temp\adapter-agents
```

For independent destinations, use `-PluginRoot` and `-SkillRoot` together:

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 `
  -PluginRoot D:\AgentPlugins\headless-agentic-harness-adapter `
  -SkillRoot D:\AgentSkills\headless-agentic-harness-adapter
```

After installation, use `$HOME\.agents\headless-agentic-harness-adapter` as `<install-folder>` in the MCP commands below, or substitute your custom plugin destination.

## Install on Linux / macOS (Bash)

One-shot install without cloning:

```bash
curl -fsSL https://raw.githubusercontent.com/sheldonrobinson/headless-agentic-harness-adapter/main/install.sh | bash
```

Set `HAHA_AGENTS_ROOT` (or `HAHA_PLUGIN_ROOT` / `HAHA_SKILL_ROOT`) to override destinations, and `HAHA_INSTALL_REF` to pin a branch or release tag (defaults to `main`).

From the repository root, run the native Bash installer:

```bash
./install.sh
```

This installs the complete plugin and the canonical Agent Skill to:

```text
$HOME/.agents/headless-agentic-harness-adapter/
$HOME/.agents/skills/headless-agentic-harness-adapter/
```

Run the same command again to update an installation: the `bin`, embedded skill, canonical skill, and hooks/commands directories are mirrored, so stale files in those managed directories are removed. Executable bits are restored on the installed `.sh` scripts and `bin/script-runner`.

After installation, use `$HOME/.agents/headless-agentic-harness-adapter` as `<install-folder>` in the MCP commands below, or substitute your custom plugin destination.

## Install Only the Agent Skill (`.agents/skills/`)

Per the [Agent Skills Specification](https://agentskills.io/specification), install just the skill to `.agents/skills/`:

```bash
# Project-level (.agents/skills/headless-agentic-harness-adapter) or User-level (~/.agents/skills/headless-agentic-harness-adapter)
mkdir -p .agents/skills
cp -R skills/headless-agentic-harness-adapter .agents/skills/headless-agentic-harness-adapter
```
```powershell
New-Item -ItemType Directory -Path .agents/skills -Force | Out-Null
Copy-Item -Recurse -Force skills/headless-agentic-harness-adapter .agents/skills/headless-agentic-harness-adapter
```
[![Headless Agentic Harness Adapter MCP server](https://mcprush.com/badge/Haha-mcp/card.svg)](https://mcprush.com/to/Haha-mcp?ref=badge)

## OS-Specific MCP Servers (`mcp.json`)

| MCP Server Name | OS / Runtime | Transport | Command / Endpoint |
|---|---|---|---|
| `Haha` | Linux / macOS (Bash) | `stdio` | `./bin/script-runner Haha --stdio` |
| `Haha-sh` | Linux / macOS (POSIX `sh` wrapper) | `stdio` | `sh ${PLUGIN_ROOT}/bin/script-runner.sh --use-sh Haha --stdio` |
| `Haha-pwsh` | Windows (PowerShell 7+) | `stdio` | `pwsh -NoProfile -ExecutionPolicy Bypass -File ${PLUGIN_ROOT}/bin/script-runner.ps1 --use-pwsh Haha --stdio` |
| `Haha-powershell` | Windows (PowerShell 5.1) | `stdio` | `powershell.exe -NoProfile -ExecutionPolicy Bypass -File ${PLUGIN_ROOT}/bin/script-runner.ps1 --use-pwsh Haha --stdio` |
| `Haha-http` | Cross-Platform | `streamable-http` | `http://127.0.0.1:8080/mcp` |

## Quick Start

### 1. CLI Mode
- **Linux / macOS (Bash):**
  ```bash
  ./bin/haha.sh "Implement user authentication with JWT tokens" --profile 'nvidia/goose/nvidia|pro'
  ```
- **Windows (PowerShell):**
  ```powershell
  pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\haha.ps1 "Implement user authentication with JWT tokens" --profile 'nvidia/goose/nvidia|pro'
  ```

### 2. MCP Server (`stdio` Mode)
- **Linux / macOS (Bash):**
  ```bash
  ./bin/script-runner.sh Haha --stdio
  ```
- **Windows (PowerShell):**
  ```powershell
  pwsh -NoProfile -ExecutionPolicy Bypass -File "<install-folder>\bin\script-runner.ps1" --use-pwsh Haha --stdio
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

- [Skill & Agent Instructions](./skills/headless-agentic-harness-adapter/SKILL.md) — OS selection rules, loop execution modes, and Streamable HTTP setup
- [Full Documentation](./docs/README.md) — API reference, tools, state management
- [Deployment Guide](https://sheldonrobinson.github.io/headless-agentic-harness-adapter/deploy) — Install and configure

## Decision Model and Decision Provider Layer

The loop includes two optional, independent decision layers:

- **Goal-tree decision model** - `Haha_decide` evaluates the current goal-tree node and returns exactly one of
  `COMPLETE` (task completed), `REVISIT` (update the task and continue with information from the session/history), or
  `INDETERMINATE` (insufficient information - add child nodes to gather more). Configure with `HAHA_GOAL_DECISION_MODEL`,
  `HAHA_GOAL_DECISION_PROVIDER`, `HAHA_GOAL_DECISION_AGENT`, and `HAHA_GOAL_DECISION_STRATEGY`.
- **Typed Decisions API layer** - an optional provider (`openai`, `azure-openai`, `gemini`, `microsoft-foundry`, `microsoft-copilot`, `openrouter`, `opencode`, `nvidia`, `bifrost`, `typesafe`, `aisense`, `llamacpp`) that can be
  called by the Monitor Stage, Worker, or Reviewer as a standalone service. It returns typed judgments and probabilities
  (not actionable written feedback). Configure with `HAHA_DECISION_PROVIDER`, `HAHA_DECISION_MODEL`,
  `HAHA_DECISION_SHIP_MIN_PROBABILITY`, `HAHA_DECISION_REVISE_MIN_PROBABILITY`, and `HAHA_DECISION_TIMEOUT_SECONDS`.
  The generative reviewer always remains responsible for actionable `REVISE` feedback, for confirming a typed `SHIP`, and
  for every fallback. The decision provider is always invoked directly as a callable service.

See [skills/headless-agentic-harness-adapter/SKILL.md](./skills/headless-agentic-harness-adapter/SKILL.md) section 5 for the full contract.

### Agent / decision-provider compatibility

`Haha_list_harnesses` exposes `decisionCompatibility`, derived from the reference compatibility matrix:
`claude-code` → TypeSafe, `codex` → OpenAI, `copilot` → Microsoft Copilot, `antigravity` → Gemini,
and `oh-my-pi` / `opencode` / `codewhale` / `goose` → AISense (default), OpenRouter, OpenCode, Bifrost, NVIDIA, or LlaMaCpp.
When no provider is configured and automatic provider selection is enabled, settings select the matrix default for the worker agent. Set `HAHA_DECISION_AUTO_PROVIDER=false` to disable that selection. Explicit provider/model overrides remain supported; incompatible explicit providers are reported in diagnostics/fallbackReason.

`Haha_get_config` returns `decisionDiagnostics`, which includes the resolved `provider` (and the identical
`normalizedProvider`), the raw configured `alias` (e.g. `microsoft` before it is normalized to
`microsoft-copilot`), `displayName`, `agent`, `compatible`, `supported`, and `fallbackReason`.

## Headless Agentic Harness Adapter

The **Headless Agentic Harness Adapter** runs without requiring a TTY or interactive terminal. It resolves all worker/reviewer/monitor models, providers, and agents from a single harness catalog key, then executes the full Worker/Reviewer loop autonomously with automatic interrupt resolution.

```bash
# Run headlessly with a harness catalog key
./bin/haha.sh "Implement user authentication" --profile bifrost/goose/nvidia --stdio

# Or via MCP tool: Haha_harness_adapter_run
# { "name": "Haha_harness_adapter_run", "arguments": { "task": "...", "harness": "bifrost/goose/nvidia", "maxAutonomousRetries": 3 } }
```

The adapter:
1. Resolves the harness key from the dynamic catalog (e.g. `bifrost/goose/nvidia` → worker/reviewer/monitor models+providers+agents)
2. Initializes a Headless Agentic Harness Adapter session with the resolved configuration
3. Runs Work → Review iterations autonomously
4. Auto-resolves interrupts via adaptive tier switching, hint injection, and retry
5. Runs the **goal-tree decision model phase** after every review: each goal-tree node evaluates to exactly one of
   `COMPLETE` (task completed - loop ends successfully), `REVISIT` (task updated with information from the
   session/history and the loop continues), or `INDETERMINATE` (insufficient information - child nodes are added to
   gather more information and the loop continues). Configure with `Haha_GOAL_DECISION_*`.
6. Returns `SHIP` (reviewer) or `COMPLETE` (decision model) on success, or `REVISE` with feedback

**Multi-harness runs:** `Haha_harness_adapter_mixed_mode` executes several harness catalog keys concurrently and
aggregates per-harness results:

```json
{ "name": "Haha_harness_adapter_mixed_mode", "arguments": { "task": "...", "harnesses": ["bifrost/goose/enterprise-closed", "google/antigravity"], "maxIterations": 5, "tier": "ultra", "maxParallel": 2, "timeoutSeconds": 300 } }
```

Both adapter tools accept `tier` (`lite`, `pro`, or `ultra`; default `ultra`). Multi runs also accept
`maxParallel` (0 = unlimited) and `timeoutSeconds` (0 = no timeout). Each harness gets an isolated
session and a log file under `<state-base>/adapter-logs/`; aggregate results include per-harness
`result`, `logFile`, and timing information. Adapter failures are returned as structured JSON results
(`success: false` with `error` or `stage`/`reason`) without terminating the MCP server.
Adapter logs are pruned after 7 days and once the log directory exceeds 50 MB
(`HAHA_ADAPTER_LOG_MAX_MB`); `Haha_reset` removes the logs belonging to that session.

See [skills/headless-agentic-harness-adapter/SKILL.md](./skills/headless-agentic-harness-adapter/SKILL.md) section 4.2 for the full contract.

**Agent pools (task DAG + worktrees + merge queue):** `Haha_pool_run` extends `mixed-mode` from "one shared task, N harnesses" to "a task DAG, N heterogeneous worker instances". Each task gets its own git worktree on branch `haha/pool/<poolId>/<taskId>`; worker instances (resolved from the same harness catalog as `mixed-mode`) claim tasks through a coordinator with dead-worker requeue; completed work merges strictly sequentially into the base branch behind an optional `testCommand` gate; merge conflicts and test-gate failures are requeued back to worker instances with feedback (REVISE); tasks whose dependencies fail are marked `blocked`. Tasks with a `workCommand` run as non-LLM jobs via `sh -c` (or `cmd /c`) directly in their worktree. Every pool action — start, claim, merge, gate, revise, blocked, complete — is recorded to an append-only Agent Action Capsule ledger (hash-chained JSONL, CPB canonicalization discipline) with an Ed25519-signed checkpoint when openssl is available.

```json
{
  "name": "Haha_pool_run",
  "arguments": {
    "manifest": {
      "tasks": [
        { "id": "t1", "workCommand": "make gen" },
        { "id": "t2", "prompt": "Implement feature X", "dependsOn": ["t1"] }
      ],
      "testCommand": "make test"
    },
    "instances": [
      { "id": "i0", "harness": "anthropic/claude-code" },
      { "id": "i1", "harness": "bifrost/goose/enterprise-closed" }
    ],
    "repoPath": ".",
    "maxAttemptsPerTask": 3,
    "maxParallel": 0,
    "poolTimeoutSeconds": 0
  }
}
```

`Haha_pool_status` reports per-task states (`queued`, `working`, `readyToMerge`, `done`, `failed`, `blocked`), instance states, the merge queue, and capsule verification (hash-chain integrity plus the Ed25519 checkpoint signature). Pool state lives under `<state-base>/pool/<poolId>/` with `pool-state.json`, `worktrees/`, and `capsules/`. Native implementations: `bin/pool-runner.sh` (bash) and `bin/pool-runner.ps1` (PowerShell) — no Python required.

## Worktree Checkpoints and Multi-Stage Gates

The pool runner now supports **worktree checkpoints** and **multi-stage gates** for enhanced reliability and validation:

### Worktree Checkpoints
Automatically save and restore worktree state at key points:
- **Pre-merge checkpoint:** Created before attempting to merge a task's work
- **Post-merge checkpoint:** Created after successful merge
- **On failure:** Checkpoints can be created when tasks fail (configurable via `checkpointOnFailure`)

Checkpoint format:
```json
{
  "poolId": "haha-pool-123",
  "taskId": "t1",
  "timestamp": "2026-12-31T16:00:00Z",
  "gitBranch": "haha/pool/haha-pool-123/t1",
  "gitCommit": "abc123...",
  "unstagedChanges": ["file1.cpp", "file2.hpp"],
  "metadata": {
    "agent": "anthropic/claude-code",
    "step": "readyToMerge",
    "attempt": 1,
    "message": "Pre-merge checkpoint"
  }
}
```

### Multi-Stage Gates
Replace or supplement the simple `testCommand` with a sequence of validation gates:

```json
{
  "id": "t2-add-feature",
  "prompt": "Add new API endpoint",
  "gates": [
    {
      "name": "lint",
      "type": "command",
      "command": "clang-format --dry-run --Werror src/*.cpp",
      "failOnError": true,
      "timeoutSeconds": 30
    },
    {
      "name": "compile-check",
      "type": "command",
      "command": "make -j4",
      "failOnError": true,
      "timeoutSeconds": 120
    },
    {
      "name": "code-review",
      "type": "agent",
      "harness": "anthropic/claude-code",
      "command": "Review the implementation for correctness and style.",
      "failOnError": true,
      "timeoutSeconds": 300
    },
    {
      "name": "manual-approval",
      "type": "manual"
    }
  ]
}
```

**Gate Types:**
- `command`: Run a shell command (e.g., linter, tests, build)
- `agent`: Run an agent-based review (uses the harness adapter)
- `manual`: Require human approval (pauses the merge queue)

Gate execution is **strictly sequential** - if any gate fails, the task is requeued with feedback. Manual gates pause the merge queue until approved.

## Agent Memory System

HAHA now includes a **persistent agent memory system** that allows agents to retain knowledge across tasks and sessions:

### Memory Types
- **Episodic:** Task-specific memories and experiences
- **Semantic:** Facts, knowledge, and domain information
- **Procedural:** Workflows, procedures, and best practices
- **Reflective:** Lessons learned, insights, and improvements

### Usage

**Add a memory entry:**
```bash
# Bash
./bin/agent-memory.sh add <pool_id> <task_id> <memory_type> "Memory content" [source] [confidence] [tags]

# PowerShell
Add-Memory -PoolId <pool_id> -TaskId <task_id> -MemoryType <type> -Content "Memory content"
```

**Retrieve memories:**
```bash
# Get all memories for a task
./bin/agent-memory.sh get <pool_id> <task_id>

# Get specific memory type
./bin/agent-memory.sh get <pool_id> <task_id> episodic

# PowerShell
Get-Memories -PoolId <pool_id> -TaskId <task_id> -MemoryType episodic
```

**Search memories:**
```bash
./bin/agent-memory.sh search <pool_id> [task_id] <query> [memory_type]
```

**Memory in Pool Manifests:**
Tasks can reference memory for context:
```json
{
  "id": "t3-review",
  "prompt": "Review the implementation using previous lessons learned",
  "memoryContext": {
    "poolId": "previous-pool",
    "taskId": "t2-implement",
    "memoryTypes": ["reflective", "procedural"]
  }
}
```

## Hierarchical Task Decomposition

Break down complex tasks into hierarchical subtasks with dependencies:

**Create hierarchical tasks:**
```bash
# Add a root task
./bin/agent-memory.sh add-task <pool_id> "" "main-task" "Main implementation task"

# Add a subtask
./bin/agent-memory.sh add-task <pool_id> "main-task" "subtask-1" "Implement core logic" "subtask-2,subtask-3"

# PowerShell
Add-HierarchicalTask -PoolId <pool_id> -ParentTaskId "main-task" -TaskId "subtask-1" -Description "Implement core logic"
```

**Get hierarchy:**
```bash
./bin/agent-memory.sh get-hierarchy <pool_id>
```

**Update task status:**
```bash
./bin/agent-memory.sh update-status <pool_id> <task_id> "in-progress"
```

**Hierarchy in Pool Manifests:**
```json
{
  "id": "parent-task",
  "prompt": "Main implementation",
  "children": [
    {
      "id": "child-1",
      "prompt": "Implement feature A",
      "dependsOn": []
    },
    {
      "id": "child-2",
      "prompt": "Implement feature B",
      "dependsOn": ["child-1"]
    }
  ]
}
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
[docs/deploy.md § 7](./docs/deploy.md#7-supported-agents-and-clis) for the per-agent commands.

## Interactive vs Autonomous Mode

The Headless Agentic Harness Adapter supports two execution modes for handling interrupts and hint injections:

### Interactive vs Autonomous mode

**Interactive mode (`-i`):** When the Monitor Stage requests an interrupt (e.g., via the decision provider), the loop exits with code 2 (CLI) or returns an `interrupted: true` result (MCP). The session state is persisted to `monitor-checkpoint.json`, and the user can resume later:

```bash
# Run interactively - exits on interrupt
./bin/haha.sh "Implement feature X" --profile 'nvidia/goose/nvidia|pro' -i

# Resume from the interrupted checkpoint
./bin/haha.sh "Implement feature X" --session-id Haha-20261207120000 -i
```

MCP equivalent:
```json
{ "name": "Haha_resume", "arguments": { "sessionId": "Haha-20261207120000", "i": true } }
```

**Autonomous mode (default):** When `-i` is absent, the loop attempts to resolve blockers automatically: it tries an adaptive tier switch, injects a guidance hint, and retries — up to `--max-autonomous-retries` times. If all attempts fail, the loop blocks and exits.

```bash
# Auto-resolve blockers up to 5 times (default mode, no -i flag)
./bin/haha.sh "Implement feature X" \
  --profile 'nvidia/goose/nvidia|pro' \
  --max-autonomous-retries 5
```

MCP equivalent:
```json
{ "name": "Haha_run", "arguments": { "task": "Implement feature X", "i": false, "maxAutonomousRetries": 5 } }
```

Both modes support `Haha_add_hint` to inject contextual guidance before the next Work or Review stage.

## Available Harnesses and Providers

The agent/provider catalog is sourced from
[`references/headless-agent-harness-adapter-list.md`](./references/headless-agent-harness-adapter-list.md).

Harness keys come in two shapes:

- `provider/agent` - a single-family harness (one provider, one agent CLI).
- `provider/agent/family` - one model family served through `provider` by the `agent` CLI. The `goose`, `codewhale` and
  `oh-my-pi` agents can each serve every model family listed below.

Select a harness with `--profile <harness>` or `--profile <harness>|<tier>` (tiers: `ultra`, `pro`, `lite`).
Quote the whole value in shell commands (`--profile 'nvidia/goose/nvidia|pro'`) so the `|` is not
parsed as a pipe.

### Single-family harnesses

| Harness | Provider | Agent CLI |
|---|---|---|
| `anthropic/claude-code` | `anthropic` | `claude` |
| `openai/codex` | `openai` | `codex` |
| `google/antigravity` | `google` | `agy` |
| `microsoft/copilot` | `microsoft` | `copilot` |
| `opencode/opencode` | `opencode` | `opencode` |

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

Legacy names and the bare `provider/agent` keys still resolve (aliases may chain):

| Alias | Resolves to |
|---|---|
| `anthropic/claude` | `anthropic/claude-code` |
| `gemini/antigravity` | `google/antigravity` |
| `copilot/copilot` | `microsoft/copilot` |
| `goose/goose` | `nvidia/goose` -> `nvidia/goose/nvidia` |
| `nvidia/goose` | `nvidia/goose/nvidia` |
| `bifrost/goose` | `bifrost/goose/enterprise-closed` |
| `openrouter/oh-my-pi` | `openrouter/oh-my-pi/openrouter` |
| `nvidia/codewhale` | `nvidia/codewhale/professional-open` |
| `bifrost/codewhale` | `bifrost/codewhale/enterprise-open` |

Adaptive tier switching is tier-aware: the strategy ladder is filtered down to the tiers the active harness actually
exposes, so the three-tier families (`ultra`, `pro`, `lite`) still step down or up instead of stalling on a tier they
do not have. The `Haha_list_harnesses` MCP tool returns the canonical harnesses, the alias map and the provider
catalog (API key env, base URL, CLI, API family, Decisions endpoint and model).

See [skills/headless-agentic-harness-adapter/SKILL.md](./skills/headless-agentic-harness-adapter/SKILL.md) section 4.1 for the full model tables.

## Repository

- **Source:** <https://github.com/sheldonrobinson/headless-agentic-harness-adapter>
- **Agent Plugin Spec:** <https://agent-plugins.org>
- **MCP Spec:** <https://modelcontextprotocol.io>

### Versioning

The repository `VERSION` file is the single source of truth for the package version. Both engines
report it as their MCP `serverInfo.version`, the packaging scripts default to it, and
`tests/decision-provider/test-version-contract.sh` (and its PowerShell twin) assert that every
manifest (`plugin.json`, `server.json`, `bpkg.json`, and the two MCPB manifests) still matches it.

## License

MIT


