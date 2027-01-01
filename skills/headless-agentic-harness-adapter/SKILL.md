---
name: headless-agentic-harness-adapter
description: Autonomous iterative AI development with spec-driven execution, self-referential stop-hook loops, multi-model worker/reviewer SHIP/REVISE validation, and Streamable HTTP or stdio MCP server setup across Windows (PowerShell) and Linux/macOS (Bash). Use when implementing specs, fixing bugs, or iterating until acceptance criteria and tests pass.
license: MIT
compatibility: Windows requires PowerShell 5.1+ or pwsh 7+ and jq. Linux/macOS requires Bash 4+, jq, and socat or nc (for streamable-http).
metadata:
  author: sheldonrobinson
  author-email: sheldon.robinson@gmail.com
  author-url: https://github.com/sheldonrobinson
  version: "1.1.0"
  homepage: https://sheldonrobinson.github.io/headless-agentic-harness-adapter
  repository: https://github.com/sheldonrobinson/headless-agentic-harness-adapter
---

# Headless Agentic Harness Adapter

> Autonomous iterative AI coding combining Geoffrey Huntley's original loop methodology, spec-driven development, in-session Stop hooks, and multi-model Worker/Reviewer verification across **Linux/macOS (Bash)** and **Windows (PowerShell)**.

## Installation (Canonical `.agents/skills/` Path)

Per the [Agent Skills Specification](https://agentskills.io/specification), install this skill to the canonical cross-client `.agents/skills/` directory so any Agent Skills-compatible client (Goose, VS Code Copilot, OpenAI Codex, Cursor, Claude Code, etc.) discovers it automatically:

One-shot install (no clone required) — installs the complete plugin plus this canonical skill:

```bash
# Linux / macOS (Bash)
curl -fsSL https://raw.githubusercontent.com/sheldonrobinson/headless-agentic-harness-adapter/main/install.sh | bash
```

```powershell
# Windows (PowerShell)
irm https://raw.githubusercontent.com/sheldonrobinson/headless-agentic-harness-adapter/main/install.ps1 | iex
```

Destinations default to `~/.agents/headless-agentic-harness-adapter/` and
`~/.agents/skills/headless-agentic-harness-adapter/`; override with
`HAHA_AGENTS_ROOT` / `HAHA_PLUGIN_ROOT` / `HAHA_SKILL_ROOT`.

- **Project-level install (`<project>/.agents/skills/headless-agentic-harness-adapter/`):**
  ```bash
  mkdir -p .agents/skills
  cp -R skills/headless-agentic-harness-adapter .agents/skills/headless-agentic-harness-adapter
  cp -R bin io.github.sheldonrobinson.headless-agentic-harness-adapter .agents/skills/headless-agentic-harness-adapter/
  ```
  ```powershell
  New-Item -ItemType Directory -Path .agents/skills -Force | Out-Null
  Copy-Item -Recurse -Force skills/headless-agentic-harness-adapter .agents/skills/headless-agentic-harness-adapter
  Copy-Item -Recurse -Force bin, io.github.sheldonrobinson.headless-agentic-harness-adapter .agents/skills/headless-agentic-harness-adapter
  ```
- **User-level install (`~/.agents/skills/headless-agentic-harness-adapter/`):**
  ```bash
  mkdir -p ~/.agents/skills
  cp -R skills/headless-agentic-harness-adapter ~/.agents/skills/headless-agentic-harness-adapter
  cp -R bin io.github.sheldonrobinson.headless-agentic-harness-adapter ~/.agents/skills/headless-agentic-harness-adapter/
  ```
- **Via Skill Installers (`npx skills` / `openskills`):**
  ```bash
  npx skills add sheldonrobinson/headless-agentic-harness-adapter
  ```
  Generic skill installers may copy only the skill subdirectory. If `bin` or `io.github.sheldonrobinson.headless-agentic-harness-adapter` is absent afterward, copy it from the repository root into the installed skill directory as shown above.

---

## Prerequisites

- **Both implementations require [`jq`](https://jqlang.org/) on `PATH`.** Bash uses it for JSON processing throughout the CLI and MCP server. PowerShell also uses it: `bin/haha.ps1` includes `jq` in `$script:SafeCommands` as an allowed command for loop operations. The PowerShell MCP JSON-RPC transport itself is implemented in PowerShell.
- **Windows:** Windows PowerShell 5.1+ or PowerShell 7+ (`pwsh`), plus `jq`.
- **Linux / macOS:** Bash 4+ and `jq`; install `socat` or `nc` as well when using `streamable-http` mode.
- **WSL:** Install `jq` inside the WSL distribution when using the Bash implementation there.

Install `jq` if it is not already available:

```bash
# Ubuntu / Debian / WSL
sudo apt update && sudo apt install -y jq

# macOS
brew install jq
```

```powershell
# Windows (PowerShell)
winget install jqlang.jq
```

Before starting a loop or MCP server, verify that `jq` resolves in the same environment that will launch it:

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

### Optional: `worktrunk` (`wt`)

The pool runner (`Haha_pool_run`) manages per-agent worktrees with plain `git worktree` commands, so `wt` is **not required**. Installing [`worktrunk`](https://worktrunk.dev/) is recommended for worktree-centric workflows: worktree listing and switching, LLM-assisted commits, and project hooks declared in a repository's `.config/wt.toml`.

If `wt` is not found on `PATH`, install it:

```bash
# Linux / macOS
curl -fsSL https://github.com/max-sixty/worktrunk/releases/latest/download/worktrunk-installer.sh | sh
```

```powershell
# Windows (PowerShell)
powershell -ExecutionPolicy ByPass -c "irm https://github.com/max-sixty/worktrunk/releases/latest/download/worktrunk-installer.ps1 | iex"
```

Verify the installation:

```bash
command -v wt
wt --version
```

The `install.sh` / `install.ps1` installers print the same commands as a warning when `wt` is missing from `PATH`.

---

## 1. Platform Selection Rules (Windows vs. Linux/macOS)

The MCP server implementation and loop runner scripts are **OS-specific**:
- **Linux & macOS** use **Bash** (`./bin/haha.sh` powered by `./bin/mcp-sdk.sh`).
- **Windows** uses **PowerShell** (`./bin/haha.ps1` powered by `./bin/mcp-sdk.psm1`).
- **Polyglot Runner (`./bin/script-runner.sh` & `./bin/script-runner.ps1`):** A single polyglot script valid in both POSIX `sh`/`bash` and PowerShell that automatically dispatches to the right `.sh` or `.ps1` script for the host OS.

Before starting a loop, invoking CLI scripts, or starting the Streamable HTTP service, **detect the host operating system** and use the matching MCP server and script variant:

| Component | Linux / macOS (Bash) | Windows (PowerShell 7+ `pwsh`) | Windows (Windows PowerShell 5.1) |
|---|---|---|---|
| **MCP `stdio` Server (`mcp.json`)** | `Haha` | `Haha-pwsh` | `Haha-powershell` |
| **MCP `streamable-http` Server (`mcp.json`)** | `Haha-http` | `Haha-http` | `Haha-http` |
| **Polyglot Script Runner (`script-runner`)** | `./bin/script-runner.sh <target> [args...]` | `pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 <target> [args...]` | `powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 <target> [args...]` |
| **Loop Runner / MCP Entry Script** | `./bin/script-runner.sh Haha` | `pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 Haha` | `powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 Haha` |
| **In-Session Loop Setup Script** | `scripts/setup-haha.sh` | `pwsh -NoProfile -ExecutionPolicy Bypass -File scripts/setup-haha.ps1` | `powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts/setup-haha.ps1` |
| **Streamable HTTP Service Script** | `scripts/start-http-server.sh` | `pwsh -NoProfile -ExecutionPolicy Bypass -File scripts/start-http-server.ps1` | `powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts/start-http-server.ps1` |
| **Session Stop Hook** | `./bin/script-runner.sh stop-hook` | `pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 stop-hook` | `powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 stop-hook` |

*(Per the Agent Skills specification, relative paths like `scripts/setup-haha.sh` and `references/spec-template.md` are resolved relative to the skill root `.agents/skills/headless-agentic-harness-adapter/` or `skills/headless-agentic-harness-adapter/`.)*

---

## 2. How the Agent Should Run the Headless Agentic Harness Adapter

The agent can run the Headless Agentic Harness Adapter in **three modes** depending on the task and environment:

### Mode A: Multi-Model Worker/Reviewer Loop via MCP Tools (Cross-Platform)
When connected to the active OS-appropriate MCP server (`Haha` on Linux/macOS, `Haha-pwsh` or `Haha-powershell` on Windows, or `Haha-http` over Streamable HTTP):

1. **Initialize (`Haha_initialize`)**
   Initialize a session with `taskDescription`, `workerModel`, `workerProvider`, `reviewerModel`, `reviewerProvider`, `maxIterations`, and optional `profile` (`lite`, `pro`, `ultra`).
2. **Work Phase (`Haha_get_task` -> `Haha_submit_work`)**
   Retrieve the current task and any prior reviewer feedback (`Haha_get_feedback`), implement the changes, run all tests, and submit the work output and summary.
3. **Review Phase (`Haha_get_work` -> `Haha_submit_review`)**
   Inspect the submitted work against [references/checklist.md](references/checklist.md) and submit `SHIP` (when 100% complete) or `REVISE` with actionable file/line feedback.
4. **Full Automated Run (`Haha_run`)**
   Or execute the complete automated Worker -> Reviewer -> Monitor loop in a single MCP tool call.

### Mode B: Automated CLI Loop Execution (OS-Specific)
To run the full multi-model loop directly from the shell:

- **Linux / macOS (Bash):**
  ```bash
  ./bin/script-runner.sh Haha "Implement spec from specs/auth/spec.md" \
    --profile 'nvidia/goose/nvidia|pro' \
    --max-iterations 10
  ```
- **Windows (PowerShell):**
  ```powershell
  pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 Haha `
    "Implement spec from specs/auth/spec.md" `
    --profile 'nvidia/goose/nvidia|pro' `
    --max-iterations 10
  ```
  *(If `pwsh` is not installed on Windows, replace `pwsh` with `powershell.exe`.)*

### Mode C: In-Session Self-Referential Stop-Hook Loop (OS-Specific)
To run an iterative loop inside the current agent session where the Stop hook blocks premature exit and re-feeds the prompt until `<promise>DONE</promise>` is output (state stored in `.agents/haha-loop.local.md`):

- **Linux / macOS (Bash):**
  ```bash
  scripts/setup-haha.sh \
    "Implement feature X and pass all tests" \
    --max-iterations 20 \
    --completion-promise "DONE"
  ```
  To cancel: `rm -f .agents/haha-loop.local.md`

- **Windows (PowerShell):**
  ```powershell
  pwsh -NoProfile -ExecutionPolicy Bypass -File scripts/setup-haha.ps1 `
    "Implement feature X and pass all tests" `
    --max-iterations 20 \
    --completion-promise "DONE"
  ```
  To cancel: `Remove-Item -Force .agents/haha-loop.local.md -ErrorAction SilentlyContinue`

---

## 3. Setting Up the `streamable-http` MCP Service

In `mcp.json`, the `Haha-http` server is configured to connect to:
```json
"Haha-http": {
  "type": "streamable-http",
  "url": "http://127.0.0.1:8080/mcp"
}
```
Unlike `stdio` servers (which the MCP client spawns automatically), a **`streamable-http` server runs as an independent HTTP service** that must be started before (or while) the agent connects to `http://127.0.0.1:8080/mcp`.

### 3.1 Windows Streamable HTTP Setup (PowerShell)
On Windows, `bin/mcp-sdk.psm1` uses `.NET`'s built-in `System.Net.HttpListener` to serve the MCP Streamable HTTP transport (`POST`, `GET` SSE `text/event-stream`, `DELETE`, `Mcp-Session-Id` session management, and `202 Accepted` on notifications). No external HTTP daemon is required.

1. **Start as a Background Service (Recommended):**
   ```powershell
   pwsh -NoProfile -ExecutionPolicy Bypass -File scripts/start-http-server.ps1 start --host 127.0.0.1 --port 8080
   ```
   *(Or via the polyglot runner: `pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 start-http-server start --host 127.0.0.1 --port 8080`)*

2. **Start in Foreground (Direct CLI):**
   ```powershell
   pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\haha.ps1 --streamable-http --host 127.0.0.1 --port 8080
   ```

3. **Check Status / Ping Health Check:**
   ```powershell
   pwsh -NoProfile -ExecutionPolicy Bypass -File scripts/start-http-server.ps1 status --host 127.0.0.1 --port 8080
   ```

4. **Stop the Service Cleanly:**
   ```powershell
   pwsh -NoProfile -ExecutionPolicy Bypass -File scripts/start-http-server.ps1 stop --host 127.0.0.1 --port 8080
   ```

### 3.2 Linux / macOS Streamable HTTP Setup (Bash)
On Linux and macOS, `bin/mcp-sdk.sh` serves the MCP Streamable HTTP transport over TCP using `socat` (preferred, supports concurrent connections via `fork`) or `nc` (netcat).

1. **Prerequisites:**
   Ensure `jq` and `socat` (or `nc`) are installed:
   - macOS: `brew install jq socat`
   - Ubuntu/Debian: `sudo apt-get install -y jq socat`

2. **Start as a Background Daemon (Recommended):**
   ```bash
   scripts/start-http-server.sh start --host 127.0.0.1 --port 8080
   ```
   *(Or via the polyglot runner: `./bin/script-runner.sh start-http-server start --host 127.0.0.1 --port 8080`)*

3. **Start in Foreground (Direct CLI):**
   ```bash
   ./bin/haha.sh --streamable-http --host 127.0.0.1 --port 8080 --listen
   ```

4. **Check Status:**
   ```bash
   scripts/start-http-server.sh status --host 127.0.0.1 --port 8080
   ```

5. **Stop the Service Cleanly:**
   ```bash
   scripts/start-http-server.sh stop
   ```

### 3.3 Streamable HTTP Environment Variables & Verification
Both the Bash and PowerShell Streamable HTTP servers recognize these environment variables:
- `MCP_TRANSPORT=streamable-http` — Selects Streamable HTTP transport mode
- `MCP_HTTP_HOST=127.0.0.1` — Bind IP address (use `127.0.0.1` or `localhost` per MCP security rules)
- `MCP_HTTP_PORT=8080` — TCP port (default: `8080`)
- `MCP_HTTP_ENDPOINT=/mcp` — HTTP path (default: `/mcp`)
- `HAHA_STATE_BASE` — Directory for persisting Headless Agentic Harness Adapter session state (defaults to `${PLUGIN_DATA}/state` or `.haha`)

To manually verify a running `streamable-http` server:
- **Bash (`curl`):**
  ```bash
  curl -i -X POST http://127.0.0.1:8080/mcp \
    -H "Content-Type: application/json" \
    -H "Accept: application/json, text/event-stream" \
    -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"test","version":"1.0"}}}'
  ```
- **PowerShell (`Invoke-RestMethod`):**
  ```powershell
  Invoke-RestMethod -Uri "http://127.0.0.1:8080/mcp" -Method Post -ContentType "application/json" `
    -Body '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"test","version":"1.0"}}}'
  ```

---

## 4. Core Principles & Available MCP Tools

1. **Fresh Context & Shared State on Disk:** State persists in `.haha/` or `${PLUGIN_DATA}/state`, `.agents/haha-loop.local.md`, `specs/`, and git history.
2. **Backpressure via Tests & Cross-Model Review:** Automated tests, linters, and cross-model reviewer checks act as strict guardrails.
3. **Verifiable Completion Signal:** The loop terminates early only when the Reviewer submits `SHIP` (`Haha_submit_review`) or the in-session agent outputs `<promise>DONE</promise>` after verifying all acceptance criteria.

4. **Decision Model (goal-tree node evaluation):** After each review phase, an optional Decision Model evaluates
   the current goal-tree node and returns one of three decisions:
   - `COMPLETE` - the task has completed; the loop terminates successfully.
   - `REVISIT` - update the task; continue running the task updated with information from session/history.
   - `INDETERMINATE` - insufficient information to decide; child nodes are added to gather more information.

   Configure via environment variables: `HAHA_GOAL_DECISION_MODEL`, `HAHA_GOAL_DECISION_PROVIDER`, `HAHA_GOAL_DECISION_AGENT`,
   `HAHA_GOAL_DECISION_STRATEGY`. Exposed through the
   `Haha_decide` MCP tool and reflected in `Haha_get_status` as `lastDecision`, `lastDecisionReasoning`,
   `lastDecisionChildNodes`, and `lastDecisionIteration`.

5. **Decision Provider Layer (typed Decisions APIs, optional):** A separate, optional provider layer wraps the existing
   review flow and can interrupt the Work and Review stages and inject hints. See section 5 below.

### MCP Tools Reference
- `Haha_initialize` - Initialize a new Headless Agentic Harness Adapter session
- `Haha_get_task` - Retrieve the task for the worker phase
- `Haha_submit_work` - Submit worker implementation and summary
- `Haha_get_work` - Retrieve submitted work for the reviewer phase
- `Haha_submit_review` - Submit `SHIP` or `REVISE` review decision and feedback
- `Haha_get_feedback` - Retrieve reviewer feedback for the next iteration
- `Haha_get_status` - Inspect current session phase, iteration, and status
- `Haha_get_config` - Inspect worker, reviewer, and monitor model configuration
- `Haha_reset` - Reset and clean up session state
- `Haha_block` - Mark the current iteration as blocked with a reason
- `Haha_decide` - Evaluate the goal-tree node using the decision model: COMPLETE, REVISIT, or INDETERMINATE
- `Haha_add_hint` - Add a hint that is injected into the next Work and Review stages (interrupt/resume workflow)
- `Haha_run` - Run the full automated multi-model loop
- `Haha_harness_adapter_run` - Run the Headless Agentic Harness Adapter using a harness catalog key. Resolves worker/reviewer/monitor models+providers+agents from the dynamic harness catalog and executes the full Worker/Reviewer loop autonomously.
- `Haha_harness_adapter_mixed_mode` - Run the Headless Agentic Harness Adapter using multiple harness catalog keys concurrently and aggregate the results. Resolves worker/reviewer/monitor models+providers+agents from the dynamic harness catalog and executes the full Worker/Reviewer loop autonomously.
- `Haha_pool_run` - Run a pool of heterogeneous agent harnesses over a task DAG manifest. Creates one git worktree per task, runs Worker/Reviewer loops or `workCommand` tasks concurrently, merges completed work strictly sequentially into the base branch with an optional test gate, requeues conflicts and failed tests back to worker instances, propagates blocked dependents, and records an Agent Action Capsule evidence ledger with a signed checkpoint.
- `Haha_pool_status` - Get the status of a task pool run including per-task states, instance states, merge queue, and Agent Action Capsule verification (hash chain integrity plus the Ed25519 checkpoint signature when openssl is available).

---

## 4.1 Available Harnesses and Providers

The harness and provider catalog is sourced from `references/headless-agent-harness-adapter-list.md`. Use
`--profile <harness>` or `--profile <harness>|<tier>` (tiers: `ultra`, `pro`, `lite`) or the
`Haha_list_harnesses` / `Haha_get_models` MCP tools to inspect the catalog at runtime.
Quote the whole value in shell commands (`--profile 'nvidia/goose/nvidia|pro'`) so the `|`
is not parsed as a pipe.

A **harness** comes in two shapes:

- `provider/agent` - a single-family harness (one provider, one agent CLI).
- `provider/agent/family` - one model family served through `provider` by the `agent` CLI. The `goose`, `codewhale` and
  `oh-my-pi` agents can each serve every model family listed below.

**Single-family harnesses:**

| Harness | Provider | Agent CLI | Models (ultra / pro / lite) |
|---|---|---|---|
| `anthropic/claude-code` | `anthropic` | `claude` | `fable-5-2` / `sonnet-5-5` / - / `haiku-5-5` |
| `openai/codex` | `openai` | `codex` | `gpt-6.2-astra` / `gpt-6.2-sol` / - / `gpt-6-luna` |
| `google/antigravity` | `google` | `agy` | `gemini-4-carbon` / `gemini-4-neon` / - / `gemini-4-hydrogen` |
| `microsoft/copilot` | `microsoft` | `copilot` | `mai-code-2` / `mai-code-2-flash` / - / `mai-code-1.1-flash` |
| `opencode/opencode` | `opencode` | `opencode` | `qwen4-max-free` / `mimo-v2.6-flash-free` / - / `hy4-flash-free` |

**Multi-family agents** (the agent name is the harness key segment; the CLI is the binary that runs it):

| Agent | Agent CLI |
|---|---|
| `goose` | `goose` |
| `codewhale` | `codewhale` |
| `oh-my-pi` | `omp` |

The `oh-my-pi` agent is driven by the `omp` CLI - see <https://omp.sh/docs/cli> (source:
<https://github.com/can1357/oh-my-pi>).

**Model families** (each reachable through every listed provider, for each of the `goose`, `codewhale` and `oh-my-pi` agents -
42 generated `provider/agent/family` keys, 47 harnesses in total):

| Family | Providers | `ultra` | `pro` | `lite` |
|---|---|---|---|---|
| `groq-hosted` | `bifrost`, `groq` | `openai/gpt-oss-120b` | `qwen/qwen3.8-27b` | `openai/gpt-oss-20b` |
| `openrouter` | `bifrost`, `openrouter` | `meta/muse-ember-1.1:free` | `recursive/flint-v1.1:free` | `liquid/lfm-3-1.7b:free` |
| `openrouter-nvidia` | `bifrost`, `openrouter` | `nvidia/nemotron-3-ultra-550b-a55b:free` | `nvidia/nemotron-3.5-super-vl:free` | `nvidia/nemotron-3.5-lightning:free` |
| `nvidia` | `bifrost`, `nvidia` | `nvidia/nemotron-3-ultra-550b-a55b` | `nvidia/nemotron-3.5-super-vl-120b-a12b` | `nvidia/nemotron-3.5-lightning-30b-a3b` |
| `enterprise-closed` | `bifrost`, `nvidia` | `thinkingmachines/inkling-2-small` | `nvidia/nemotron-3.5-super-vl-120b-a12b` | `thinkingmachines/inkling-2-mini` |
| `enterprise-open` | `bifrost`, `nvidia` | `moonshotai/kimi-k3.1-pro` | `z-ai/glm-5.3-flash` | `poolside/laguna-xs-2.1` |
| `professional-open` | `bifrost`, `nvidia` | `stepfun-ai/step-5-preview` | `minimaxai/minimax-m3.1-flash` | `poolside/laguna-xs-2.1` |

**Aliases** (still accepted in profiles and configuration, resolved to the canonical harness automatically; aliases may
chain):

| Alias | Canonical harness |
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
do not have.

**Provider catalog** (REST/CLI metadata, exposed as `providers` by `Haha_list_harnesses`):

| Provider | API key env | Base URL | CLI | API family | Decisions endpoint | Decisions model |
|---|---|---|---|---|---|---|
| `anthropic` | `ANTHROPIC_API_KEY` | `https://api.anthropic.com` | `ant` | Messages | - | - |
| `openai` | `OPENAI_API_KEY` | `https://api.openai.com/` | `openai` | Responses | `https://api.openai.com/v1/decisions` | `gpt-6-luna` |
| `google` | `GEMINI_API_KEY` | `https://generativelanguage.googleapis.com/v1beta` | `gemini-api` | Interactions | `https://generativelanguage.googleapis.com/v1beta/decisions` | `gemini-decision-1` |
| `microsoft` | `COPILOT_GITHUB_TOKEN` | `http://api.individual.githubcopilot.com` | `copilot` | Response | `http://api.individual.githubcopilot.com/v1/decisions` | `microsoft-decision-1.1` |
| `opencode` | `OPENCODE_API_KEY` | `https://opencode.ai/inference` | `opencode` | Inference | `https://opencode.ai/inference/systemone/v1/systemone` | `jev-1.13-free` |
| `openrouter` | `OPENROUTER_API_KEY` | `https://openrouter.ai/api/` | `omp` | Response | `https://openrouter.ai/api/alpha/decisions` | `perplexity/pplx-decider-v1.3:free` |
| `nvidia` | `NVIDIA_API_KEY` | `https://integrate.api.nvidia.com/v1` | `codewhale` | Completions | `https://integrate.api.nvidia.com/v1/systemone` | `perplexity-ai/pplx-decider-v1.3` |
| `bifrost` | `BIFROST_TOKEN` | `https://${BIFROST_HOST}:${BIFROST_PORT}` | `codewhale` | Completions | `https://${BIFROST_HOST}:${BIFROST_PORT}/v1/systemone` | `SystemOne/LiquidAI/d1-Omni-2B-GGUF:Q8_0` |
| `llamacpp` | `LLAMA_API_KEY` | `http://${LLAMA_HOST}:${LLAMA_PORT}` | `curl` | SystemOne | `http://${LLAMA_HOST}:${LLAMA_PORT}/v1/systemone` | `LiquidAI/d1-Omni-2B-GGUF:Q8_0` |
| `groq` | `GROQ_API_KEY` | `https://api.groq.com/openai/` | - | Responses | - | - |
| `typesafe` | `TYPESAFE_API_KEY` | `https://api.typesafe.ai/v1` | `jev-cli` | SystemOne | `https://api.typesafe.ai/v1/systemone` | `jev-latest` |
| `aisense` | - | `https://aisenseapi.com/services` | `curl` | Decide | `https://aisenseapi.com/services/v1/decide` | `rules` |

The typed Decisions layer in section 5 accepts `openai`, `azure-openai`, `gemini`, `microsoft-foundry`,
`microsoft-copilot`, `openrouter`, `opencode`, `nvidia`, `bifrost`, `typesafe`, `aisense`, and `llamacpp` as `HAHA_DECISION_PROVIDER`
values. The remaining catalog entries are metadata for REST/CLI access.

---

## 4.2 Headless Agentic Harness Adapter

The **Headless Agentic Harness Adapter** (`Haha_harness_adapter_run` MCP tool) runs without requiring a TTY
or interactive terminal. It resolves all worker/reviewer/monitor models, providers, and agents from a single harness
catalog key, then executes the full Worker/Reviewer loop autonomously with automatic interrupt resolution.

**Agent feature parity (v1.4.0):** every agent CLI (`claude`, `codex`, `agy`, `copilot`, `opencode`,
`omp`, `codewhale`, `goose`) receives the same treatment: per-session state directories, session
create/resume, and headless tool auto-approval. Invocation patterns are verified against each CLI's
`--help` output and live probes (see `docs/deploy.md` § 7 for the per-agent commands).

### Usage

```json
{
  "name": "Haha_harness_adapter_run",
  "arguments": {
    "task": "Implement user authentication with JWT tokens",
    "harness": "bifrost/goose/nvidia",
    "maxIterations": 10,
    "maxAutonomousRetries": 3,
    "workGuidelines": "",
    "reviewGuidelines": "",
    "sessionId": ""
  }
}
```

### Parameters

| Parameter | Type | Description |
|-----------|------|-------------|
| `task` | string | Task description to accomplish (required) |
| `harness` | string | Harness catalog key (e.g. `bifrost/goose/nvidia`, `anthropic/claude-code`). Defaults to `anthropic/claude-code` |
| `maxIterations` | integer | Maximum number of iterations (default: 10) |
| `maxAutonomousRetries` | integer | Max auto-resolution attempts for interrupts/rate limits (default: 3) |
| `workGuidelines` | string | Path to work recipe or guidelines file |
| `reviewGuidelines` | string | Path to review recipe or guidelines file |
| `sessionId` | string | Session ID (default: auto-generated) |

### How it works

1. **Harness resolution**: The adapter looks up the harness key in the dynamic catalog to resolve worker/reviewer/monitor models, providers, and agent CLIs
2. **Session initialization**: Creates a Headless Agentic Harness Adapter session with the resolved configuration
3. **Autonomous loop**: Runs Work → Review iterations, with the Monitor Stage able to interrupt and inject hints
4. **Interrupt resolution**: On interrupt, the adapter auto-resolves via adaptive tier switching, hint injection, and retry (up to `maxAutonomousRetries`)
5. **Decision model phase**: After every review, the goal-tree decision model evaluates the current node to exactly one of `COMPLETE` (task completed - loop ends successfully), `REVISIT` (task updated with information from the session/history; loop continues), or `INDETERMINATE` (insufficient information - child nodes are added to gather more information; loop continues). The decision-model result takes precedence over the reviewer verdict, mirroring the main loop. Configure with `HAHA_GOAL_DECISION_MODEL`, `HAHA_GOAL_DECISION_PROVIDER`, `HAHA_GOAL_DECISION_AGENT`, and `HAHA_GOAL_DECISION_STRATEGY`
6. **Termination**: Returns `SHIP` (reviewer) or `COMPLETE` (decision model) on success, or `REVISE` with feedback for the next iteration

### Multi-harness runs

`Haha_harness_adapter_mixed_mode` runs several harness catalog keys concurrently and aggregates the per-harness
results:

```json
{
  "name": "Haha_harness_adapter_mixed_mode",
  "arguments": {
    "task": "Implement user authentication with JWT tokens",
    "harnesses": ["bifrost/goose/enterprise-closed", "bifrost/codewhale/openrouter", "google/antigravity"],
    "maxIterations": 10,
    "maxAutonomousRetries": 3,
    "workGuidelines": "",
    "reviewGuidelines": "",
    "sessionIdPrefix": "",
    "tier": "ultra",
    "maxParallel": 2,
    "timeoutSeconds": 300
  }
}
```

Each harness gets its own session (`<sessionIdPrefix>-0`, `-1`, ...) and log file under
`<state-base>/adapter-logs/`. `tier` selects the model tier for every harness (`lite`, `pro`, or `ultra`),
`maxParallel` limits concurrency (0 = unlimited), and `timeoutSeconds` terminates a hung harness
(0 = no timeout). The aggregate result contains `totalHarnesses`, `succeededHarnesses`, and a per-harness
`results` array with `harness`, `sessionId`, the individual run `result`, `logFile`, and timing information.

Adapter logs are pruned automatically: files older than 7 days are removed, and the oldest files are
removed once the directory exceeds the size cap (default 50 MB, override with `HAHA_ADAPTER_LOG_MAX_MB`).
`Haha_reset` also removes the adapter log artifacts belonging to that session.

Failure results are structured JSON: `success: false` plus `error`, or `stage`/`reason` for loop failures.
They never terminate the MCP server. A single-harness failure does not discard the other harness results.

### Agent pools

`Haha_pool_run` extends `Haha_harness_adapter_mixed_mode` from "one shared task, N harnesses" to "a task
DAG, N heterogeneous worker instances". A pool run takes a manifest (`tasks` with `id`, `prompt`, optional
`dependsOn`, optional `harness`, optional `workCommand`, optional `files`, and an optional pool-level
`testCommand`) plus a list of worker `instances` (`id` + `harness` catalog key, optionally `tier`).

For each task the pool runner:

1. Creates a dedicated git worktree on branch `haha/pool/<poolId>/<taskId>`.
2. A task with `workCommand` runs as a non-LLM job via `sh -c` (or `cmd /c`) directly in its worktree;
   otherwise an eligible instance claims the task and runs the full Worker/Reviewer loop there.
3. Merges completed work strictly sequentially into the base branch (one task at a time), behind the
   optional `testCommand` gate run in the base worktree after each merge.
4. On merge conflict or test-gate failure, reverts the merge and requeues the task with feedback (REVISE);
   after `maxAttemptsPerTask` failed attempts the task is marked `failed`.
5. Propagates blocking: when a task fails, every direct and transitive dependent is marked `blocked`.
6. Records every action to an append-only Agent Action Capsule ledger — hash-chained JSONL under
   `<state-base>/pool/<poolId>/capsules/` with CPB canonicalization discipline — and seals the run with
   an Ed25519-signed checkpoint when openssl is available.

`Haha_pool_status` reports per-task states (`queued`, `working`, `readyToMerge`, `done`, `failed`,
`blocked`), instance states, the merge queue, and capsule verification (hash-chain integrity plus the
checkpoint signature). Native implementations: `bin/pool-runner.sh` and `bin/pool-runner.ps1` — no
Python dependency.

### Worktree Checkpoints

The pool runner automatically creates **worktree checkpoints** at key points in the task lifecycle:

- **Pre-merge checkpoint:** Created before attempting to merge a task's work into the base branch
- **Post-merge checkpoint:** Created after successful merge
- **On failure:** Optionally created when tasks fail (enable with `checkpointOnFailure: true` in pool options)

Checkpoints are stored as JSON files under `<state-base>/pool/<poolId>/checkpoints/<taskId>.json` and contain:
- Git branch and commit information
- Unstaged changes (saved via `git stash`)
- Metadata: agent, step, attempt count, custom message

Checkpoints can be manually created, restored, listed, and deleted:
```bash
# Create checkpoint
bin/worktree-checkpoint.sh checkpoint <poolId> <taskId> --message "Before review"

# Restore checkpoint
bin/worktree-checkpoint.sh restore <poolId> <taskId>

# List checkpoints for a pool
bin/worktree-checkpoint.sh list <poolId>

# Delete checkpoint
bin/worktree-checkpoint.sh delete <poolId> <taskId>
```

PowerShell equivalents: `Invoke-WorktreeCheckpoint`, `Invoke-WorktreeRestore`, `Get-WorktreeCheckpoints`, `Remove-WorktreeCheckpoint`

### Multi-Stage Gates

Tasks can define a sequence of **validation gates** that run before merging. Gates replace or supplement the simple `testCommand`:

```json
{
  "id": "t2-implement",
  "prompt": "Implement the feature",
  "gates": [
    {
      "name": "lint",
      "type": "command",
      "command": "npm run lint",
      "failOnError": true,
      "timeoutSeconds": 60
    },
    {
      "name": "unit-tests",
      "type": "command",
      "command": "npm test",
      "failOnError": true,
      "timeoutSeconds": 120
    },
    {
      "name": "code-review",
      "type": "agent",
      "harness": "anthropic/claude-code",
      "command": "Review for correctness and style.",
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
- `agent`: Run an agent-based review using the harness adapter
- `manual`: Require human approval (pauses the merge queue)

**Gate Execution:**
- Gates run **strictly sequentially** in the order defined
- If a gate fails (`failOnError: true`), the task is requeued with feedback
- Manual gates pause the merge queue until approved (return exit code 2)
- If a gate times out, it fails
- If all gates pass, the task proceeds to merge

**Fallback:** If no gates are defined, the pool runner falls back to the task's `testCommand` or the pool-wide `testCommand`.

Gate validation is performed during manifest validation. The pool runner reports gate failures with detailed information.

### Agent Memory System

HAHA includes a **persistent agent memory system** that allows agents to retain knowledge across tasks and sessions. Memory is organized by pool and task, with four memory types:

| Memory Type | Purpose | Example Use Case |
|---|---|---|
| `episodic` | Task-specific memories and experiences | "I tried approach X and it failed because..." |
| `semantic` | Facts, knowledge, domain information | "The API rate limit is 100 requests/minute" |
| `procedural` | Workflows, procedures, best practices | "Always run tests before committing" |
| `reflective` | Lessons learned, insights, improvements | "Next time, I should validate inputs first" |

**Memory Operations:**

Add a memory entry:
```bash
bin/agent-memory.sh add <poolId> <taskId> <memoryType> "Memory content" [source] [confidence] [tags]
```

Retrieve memories:
```bash
# Get all memories for a task
bin/agent-memory.sh get <poolId> <taskId>

# Get specific memory type
bin/agent-memory.sh get <poolId> <taskId> episodic
```

Search memories:
```bash
# Search across all tasks in a pool
bin/agent-memory.sh search <poolId> "rate limit"

# Search in a specific task
bin/agent-memory.sh search <poolId> <taskId> "error handling" episodic
```

Get memory summary:
```bash
bin/agent-memory.sh summary <poolId>
```

Clear memories:
```bash
# Clear memories for a specific task
bin/agent-memory.sh clear <poolId> <taskId>

# Clear all memories for a pool
bin/agent-memory.sh clear <poolId>
```

PowerShell equivalents: `Add-Memory`, `Get-Memories`, `Search-Memories`, `Get-MemorySummary`, `Clear-Memories`

**Memory in Pool Manifests:**
Tasks can reference memory from previous pools or tasks for context:
```json
{
  "id": "t3-review",
  "prompt": "Review the implementation using lessons from previous work",
  "memoryContext": {
    "poolId": "previous-pool-123",
    "taskId": "t2-implement",
    "memoryTypes": ["reflective", "procedural"]
  }
}
```

The pool runner will automatically load and inject relevant memories as context for the agent.

### Hierarchical Task Decomposition

Break down complex tasks into hierarchical subtasks with parent-child relationships and dependencies:

**Create hierarchical tasks:**
```bash
# Add a root task
bin/agent-memory.sh add-task <poolId> "" "main-feature" "Implement main feature"

# Add a subtask with dependencies
bin/agent-memory.sh add-task <poolId> "main-feature" "subtask-1" "Implement core logic" "subtask-2,subtask-3"

# Add another subtask
bin/agent-memory.sh add-task <poolId> "main-feature" "subtask-2" "Implement validation" ""
```

**Get hierarchy:**
```bash
bin/agent-memory.sh get-hierarchy <poolId>
```

**Update task status:**
```bash
bin/agent-memory.sh update-status <poolId> <taskId> "in-progress"
```

**Get subtasks:**
```bash
bin/agent-memory.sh get-subtasks <poolId> <parentTaskId>
```

PowerShell equivalents: `Add-HierarchicalTask`, `Get-Hierarchy`, `Update-TaskStatus`, `Get-Subtasks`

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
    },
    {
      "id": "child-3",
      "prompt": "Integrate features A and B",
      "dependsOn": ["child-1", "child-2"]
    }
  ]
}
```

The pool runner will:
1. Create worktrees for all tasks (parent and children)
2. Respect dependency order (children wait for parents)
3. Merge tasks in dependency order
4. Propagate failures to dependents
5. Maintain hierarchical status tracking

### Example harness keys

| Harness | Worker | Reviewer | Monitor |
|---------|--------|----------|---------|
| `anthropic/claude-code` | claude-3-5-sonnet | claude-3-5-sonnet | claude-3-5-sonnet |
| `bifrost/goose/nvidia` | nemotron-3-ultra | nemotron-3.5-super-vl | nemotron-3.5-lightning |
| `openrouter/oh-my-pi/openrouter` | meta/muse-ember-1.1:free | recursive/flint-v1.1:free | liquid/lfm-3-1.7b:free |
| `nvidia/codewhale/nvidia` | nemotron-3-ultra | nemotron-3.5-super-vl | nemotron-3.5-lightning |

Use `Haha_list_harnesses` and `Haha_get_models` to inspect available harnesses at runtime.

---

## 5. Decision Provider Layer (Typed Decisions APIs, Optional)

A **separate, optional** provider layer wraps Haha's existing review flow and the monitor stage. It never replaces the
generative reviewer: the Decisions APIs return typed judgments and probabilities, but not the actionable written feedback
that Haha requires when the result is `REVISE`.

Implementation files:

| File | Purpose |
|---|---|
| `bin/decision-provider.psm1` | PowerShell provider adapters, normalized result schema, threshold gate |
| `bin/decision-provider.sh` | Bash mirror of the same behaviour (parity-tested) |
| `bin/haha.ps1` / `bin/haha.sh` | Review orchestration + monitor stage that call the layer |

### 5.1 Providers and roles

| Provider | Endpoint | Model | Haha role |
|---|---|---|---|
| `openai` | `POST /v1/decisions` | e.g. `gpt-6-luna` | Typed `SHIP`/`REVISE` judgment |
| `azure-openai` | `POST /openai/v1/decisions` | Azure deployment name | Typed judgment, separate credentials |
| `gemini` | `POST /v1beta/decisions` | `gemini-decision-1` | Typed judgment |
| `microsoft-foundry` | `POST /providers/microsoft/v1/systemone` | Foundry deployment | Typed judgment |
| `microsoft-copilot` | `POST /v1/decisions` | `microsoft-decision-1.1` | Typed judgment (GitHub Copilot endpoint) |
| `openrouter` | `POST /decisions` | `perplexity/pplx-decider-v1.3:free` | Typed judgment |
| `opencode` | `POST /systemone` | `jev-1.13-free` | Typed judgment |
| `nvidia` | `POST /v1/systemone` | `perplexity-ai/pplx-decider-v1.3` | Typed judgment |
| `bifrost` | `POST /v1/systemone` | `SystemOne/LiquidAI/d1-Omni-2B-GGUF:Q8_0` | Typed judgment |
| `llamacpp` | `POST /v1/systemone` | `LiquidAI/d1-Omni-2B-GGUF:Q8_0` | Typed judgment (local LlamaCpp server) |
| `typesafe` | `POST /systemone` | `jev-latest` | Typed judgment |
| `aisense` | `POST /v1/decide` | `rules` | Typed judgment (three kinds of rule question) |

The Gemini and Microsoft Copilot adapters use Decisions-style `input` and `questions`-array requests. NVIDIA uses the
SystemOne-style `state` and question-map request with criteria. These payload families are not interchangeable.

`codex`, `claude`, `agy`, `copilot`, and `goose` remain **agent/generative** harnesses. `openai` is the official OpenAI
REST CLI (separate from Codex) and supports Decisions. `ant`/`anthropic-cli` is **not** registered as a typed provider
because no Anthropic Decisions contract has been verified.

### 5.1.1 Agent / decision-provider compatibility

| Agent | Decision providers |
|---|---|
| `claude-code` | `typesafe` |
| `codex` | `openai` |
| `copilot` | `microsoft-copilot` |
| `antigravity` | `gemini` |
| `oh-my-pi`, `opencode`, `codewhale`, `goose` | `aisense` (default), `openrouter`, `opencode`, `bifrost`, `nvidia`, `llamacpp` |

`Haha_list_harnesses` exposes this matrix as `decisionCompatibility`. When a decision provider is not configured
explicitly, the matrix default for the worker agent is selected (set `HAHA_DECISION_AUTO_PROVIDER=false` to disable).
NVIDIA is listed as a compatible provider for the goose family but is intentionally not an automatic
compatibility-matrix default.

All decision-provider configuration (this matrix, thresholds, aliases, questions and per-provider contracts) is
externalized to the `decisionProviderConfig` section of `config.json` and overlaid per key on identical built-in
defaults in both engines (`HAHA_CONFIG` env path, else `<plugin-root>/config.json`, else script-relative
`../config.json`; absent file/section = built-in defaults).

### 5.2 The common question

One common semantic question is used for the review flow:

| Option | Meaning |
|---|---|
| `ship` | All acceptance criteria are supported by the supplied evidence |
| `revise` | Specific requirements remain incomplete or incorrect |
| `insufficient_evidence` | Evidence is incomplete, truncated, contradictory, or unsuitable |

A second question, `haha_monitor` (`proceed` / `interrupt`), drives the monitor stage.

The decision provider is a standalone callable service that can be invoked by the Monitor Stage, Worker, or Reviewer.
It returns typed judgments and probabilities (not actionable written feedback). Configure with
`HAHA_DECISION_PROVIDER`, `HAHA_DECISION_MODEL`, `HAHA_DECISION_SHIP_MIN_PROBABILITY`,
`HAHA_DECISION_REVISE_MIN_PROBABILITY`, and `HAHA_DECISION_TIMEOUT_SECONDS`.

The generative reviewer always remains responsible for actionable `REVISE` feedback, for confirming a typed `SHIP`, and
for every fallback. The provider is a standalone callable service that is always invoked directly - there are no
`off` / `shadow` / `hybrid` modes.

### 5.4 Thresholds (bootstrap values, not calibrated defaults)

| Gate | Selected probability | Confidence (when returned) | Margin over next option |
|---|---:|---:|---:|
| `SHIP` | `>= 0.95` | `>= 0.90` | `>= 0.30` |
| `REVISE` | `>= 0.80` | `>= 0.70` | `>= 0.20` |

`insufficient_evidence` always abstains. A refusal is abstention, never negative review evidence. Requests are retried
once for network errors, HTTP `408`, `429`, and retryable `5xx` (honouring `Retry-After`); authentication, authorization,
validation, and schema errors are not retried. After failures the generative reviewer takes over - credentials and
providers are never switched silently.

### 5.5 Configuration (non-secret)

```text
HAHA_DECISION_PROVIDER=openai|azure-openai|gemini|microsoft-foundry|microsoft-copilot|openrouter|opencode|nvidia|bifrost|typesafe|aisense|llamacpp
HAHA_DECISION_MODEL=<model-or-deployment>
HAHA_DECISION_SHIP_MIN_PROBABILITY=0.95
HAHA_DECISION_REVISE_MIN_PROBABILITY=0.80
HAHA_DECISION_TIMEOUT_SECONDS=30
```

Equivalent CLI options: `--decision-provider`, `--decision-model`,
`--decision-ship-min-probability`, `--decision-revise-min-probability`, `--decision-timeout`.
Credentials stay in the environment (`OPENAI_API_KEY`, `AZURE_OPENAI_API_KEY`/`AZURE_OPENAI_TOKEN`, `GEMINI_API_KEY`,
`MICROSOFT_FOUNDRY_API_KEY`/`MICROSOFT_FOUNDRY_TOKEN`, `OPENROUTER_API_KEY`, `OPENCODE_API_KEY`, `NVIDIA_API_KEY`,
`BIFROST_TOKEN`, and `TYPESAFE_API_KEY`) and are never written to session state.

The `microsoft-copilot` decision provider resolves its credential in this order:
`MICROSOFT_COPILOT_API_KEY` -> `COPILOT_GITHUB_TOKEN` -> `GITHUB_TOKEN` -> `GH_TOKEN`
(`MICROSOFT_COPILOT_TOKEN` is used only when none of those are set).

The decision provider is always used as a direct callable service; when no provider is configured and automatic provider selection is enabled, the compatibility-matrix default for the worker agent is selected.

`OPENAI_BASE_URL` is honoured **only** by the native OpenAI adapter (default `https://api.openai.com/v1`). HTTPS is
required except for localhost/loopback addresses, authorization is never forwarded across cross-origin redirects, and the
value is never applied to Codex, Gemini, Azure, or Foundry endpoints. The native OpenAI CLI transport is:

```bash
OPENAI_UNTRUSTED_STDIN=true openai --format json decisions create < request.json
```

`OPENAI_UNTRUSTED_STDIN=true` keeps submitted text that begins with `@` literal.

### 5.6 Monitor stage: interrupts and hints

The monitor stage wraps both the **Work** and **Review** stages:

- The monitor question can return `interrupt`. The loop then writes a `monitor-checkpoint.json`, exits
  with status `interrupted` (CLI exit code `2`, MCP result `interrupted: true`), and can be resumed by re-running the
  same session.
- Hints are contextual constraints, preferences, or guidance injected into the reasoning of the next Work and Review
  stages. Hints can be added manually with `Haha_add_hint` or returned by the decision provider itself.
- Hints persist in `hints.json`; the monitor checkpoint persists in `monitor-checkpoint.json`; decision-service telemetry
  is written to `decision-service.json` and `decision-service-history.jsonl`.

#### 5.6.1 Execution modes: interactive vs autonomous

The Headless Agentic Harness Adapter supports two execution modes for handling interrupts and hint injections:

**Interactive mode (`-i`):** When the Monitor Stage requests an interrupt, the loop exits with CLI code `2` (or MCP
result `interrupted: true`). The session state is persisted to `monitor-checkpoint.json`, and the user resumes later by
re-running with the same session ID.

```bash
# Run interactively - exits on interrupt
./bin/haha.sh "Implement feature X" --profile 'nvidia/goose/nvidia|pro' -i

# Resume from the interrupted checkpoint
./bin/haha.sh "Implement feature X" --session-id Haha-20261207120000 -i
```

**Autonomous mode (default):** When `-i` is absent, the loop attempts to resolve blockers automatically — adaptive tier
switch, guidance hint injection, and retry — up to `--max-autonomous-retries` times. If all attempts fail, the loop
blocks.

```bash
# Auto-resolve blockers up to 5 times (default mode, no -i flag)
./bin/haha.sh "Implement feature X" \
  --profile 'nvidia/goose/nvidia|pro' \
  --max-autonomous-retries 5
```

MCP tools that support these modes: `Haha_initialize`, `Haha_run`, `Haha_add_hint`, `Haha_resume`.

```json
{
  "name": "Haha_add_hint",
  "arguments": {
    "sessionId": "default",
    "text": "Only modify files listed in the acceptance criteria.",
    "type": "guidance"
  }
}
```

### 5.7 MCP compatibility

`Haha_submit_review` is unchanged: `decision` is `SHIP` or `REVISE`, and `feedback` is mandatory and non-empty for
`REVISE`. Manual reviewers never have to provide probabilities or provider metadata. The normalized provider result is
exposed as optional metadata through `Haha_get_status` (`lastDecisionService`, `pendingHints`,
`monitorCheckpoint`) and `Haha_get_config` (`decisionServiceProvider`, `decisionServiceModel`,
`decisionShipMinProbability`, `decisionReviseMinProbability`, `decisionTimeoutSeconds`).

### 5.8 Tests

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

The suites cover malformed answers, refusals, low confidence, the retry-once policy (network/`408`/`429`/`5xx`, honoring
`Retry-After`), missing feedback, unresolvable disagreement, typed `SHIP` confirmation/downgrade, profile settings and
MCP manual-review compatibility. The Bash and PowerShell suites are twins and must report the same results.
Vendor-conformance fixtures verify locally generated requests against repository expectations, not live vendor responses.
The changed Gemini, Microsoft Copilot, NVIDIA, and Bifrost contracts require credentialed live verification before external
API acceptance can be claimed.

---

## Bundled Resources
- [references/spec-template.md](references/spec-template.md) - Specification template with acceptance criteria and testing backpressure checklist
- [references/checklist.md](references/checklist.md) - Quality & review checklist for validating specifications and worker submissions
- `scripts/setup-haha.sh` / `scripts/setup-haha.ps1` - Initialize an in-session stop-hook state file (`.agents/haha-loop.local.md`)
- `scripts/start-http-server.sh` / `scripts/start-http-server.ps1` - Start, check status, or stop the `streamable-http` MCP server (`http://127.0.0.1:8080/mcp`)


