---
layout: default
title: Headless Agentic Harness Adapter
---

# Headless Agentic Harness Adapter

> **Headless Agentic Harness Adapter** — multi-model iterative development agent plugin with cross-model worker/reviewer architecture, Agent Skills (`.agents/skills/`), Stop hooks, and SHIP/REVISE decision engine.

[Read the Full Documentation ->](./README.md) | [Deployment Guide ->](./deploy/)

## What is the Headless Agentic Harness Adapter?

A two-phase iterative workflow where a **worker** model implements the task and an independent **reviewer** model provides cross-model verification, iterating until the reviewer issues **"SHIP"** (or `<promise>DONE</promise>` in in-session Stop-hook mode).

```text
+----------+      WORK PHASE       +----------+
|   TASK   | --------------------> |  WORKER  |
|  / SPEC  |     fresh context     | (Model A)|
+----------+                       +-----+----+
                                         |
                                         v
                           +--------------------+
                           |   Submit Work +    |
                           |      Summary       |
                           +---------+----------+
                                     |
                                     v
+----------+     REVIEW PHASE      +----------+
| REVIEWER | <-------------------- |   WORK   |
| (Model B)|   cross-model review  |  OUTPUT  |
+----+-----+                       +----------+
     |
     v
+----------+
| DECISION | ------> SHIP (Complete)
|          | ------> REVISE (Next Iteration)
+----------+
```

## Key Features

- **Agent Plugins v1.0.0 & Agent Skills Compliant**: Root `plugin.json`, `mcp.json`, and canonical `.agents/skills/headless-agentic-harness-adapter/` skill layout.
- **Cross-Platform Polyglot Script Runner (`bin/script-runner`)**: Single polyglot runner valid in both POSIX `sh`/`bash` and PowerShell (`pwsh` / `powershell.exe`) that automatically dispatches to `.sh` on Linux/macOS and `.ps1` on Windows.
- **Generic `shebang-mcp-sdk` (`bin/mcp-sdk.sh` & `bin/mcp-sdk.psm1`)**: Full JSON-RPC 2.0 MCP implementation supporting both **`stdio`** and **`streamable-http`** (`POST`, `GET` SSE `text/event-stream`, `DELETE`, `Mcp-Session-Id`) transports with deterministic on-exit cleanup handlers.
- **13 MCP Tools**: Complete workflow control (`Haha_initialize`, `Haha_get_task`, `Haha_submit_work`, `Haha_get_work`, `Haha_submit_review`, `Haha_get_feedback`, `Haha_get_status`, `Haha_get_config`, `Haha_reset`, `Haha_block`, `Haha_run`, `Haha_decide`, and `Haha_add_hint`).
- **Goal-Tree Decision Model**: `Haha_decide` evaluates a goal-tree node as `COMPLETE`, `REVISIT`, or `INDETERMINATE` (configured with `Haha_GOAL_DECISION_*`).
- **Optional Typed Decisions API Layer**: typed decision provider layer (`openai`, `azure-openai`, `gemini`, `microsoft-foundry`, `microsoft-copilot`, `openrouter`, `opencode`, `nvidia`, `bifrost`, `typesafe`, `aisense`, `llamacpp`) that strengthens the review judgment while the generative reviewer keeps ownership of `REVISE` feedback, `SHIP` confirmation, and fallback. See [Decision Model and Decision Provider Layer](./README.md#decision-model-and-decision-provider-layer).
- **In-Session Stop Hooks (`io.github.sheldonrobinson.headless-agentic-harness-adapter/hooks/`)**: Cross-platform `stop-hook.sh` and `stop-hook.ps1` that block premature session exit until `<promise>DONE</promise>` or `SHIP` is reached.
- **Tiered Harness Profiles**: select any catalog harness with `--profile <harness>` or `--profile <harness>|<tier>` (`ultra`, `pro`, `lite`) with adaptive tier switching and rate-limit backoff.
- **Refreshed Harness / Provider Catalog**: 5 single-family `provider/agent` harnesses (`anthropic/claude-code`, `openai/codex`, `google/antigravity`, `microsoft/copilot`, `opencode/opencode`) plus 42 generated `provider/agent/family` keys - the `goose`, `codewhale` and `oh-my-pi` agents can each serve all 7 model families (`groq-hosted`, `openrouter`, `openrouter-nvidia`, `nvidia`, `enterprise-closed`, `enterprise-open`, `professional-open`) through their listed providers (`bifrost`, `groq`, `openrouter`, `nvidia`) - for 47 harnesses in total, along with a chainable alias map and a provider catalog (API key env, base URL, CLI, API family, Decisions endpoint/model). See [Available Harnesses and Providers](./README.md#available-harnesses-and-providers).

## Quick Start

### 1. Install Skill to `.agents/skills/`
```bash
# Linux / macOS
mkdir -p .agents/skills
cp -R skills/headless-agentic-harness-adapter .agents/skills/headless-agentic-harness-adapter
```
```powershell
# Windows (PowerShell)
New-Item -ItemType Directory -Path .agents/skills -Force | Out-Null
Copy-Item -Recurse -Force skills/headless-agentic-harness-adapter .agents/skills/headless-agentic-harness-adapter
```

### 2. Run via Polyglot Script Runner
```bash
# Linux / macOS (Bash)
./bin/script-runner.sh Haha "Implement user authentication with JWT tokens" --profile 'nvidia/goose/nvidia|pro'

# Or start MCP Server (stdio)
./bin/script-runner.sh Haha --stdio

# Or start Streamable HTTP Service (http://127.0.0.1:8080/mcp)
./bin/script-runner.sh start-http-server start --host 127.0.0.1 --port 8080
```

```powershell
# Windows (PowerShell)
pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 Haha "Implement user authentication with JWT tokens" --profile 'nvidia/goose/nvidia|pro'

# Or start MCP Server (stdio)
pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 Haha --stdio

# Or start Streamable HTTP Service (http://127.0.0.1:8080/mcp)
pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 start-http-server start --host 127.0.0.1 --port 8080
```

## Documentation

- [Full Reference (`docs/README.md`)](./README.md) — Architecture, MCP tools, polyglot runner, and state management
- [Deployment Guide (`/deploy/`)](./deploy/) — Installation, `mcp.json` configuration, and Streamable HTTP setup

## Repository & Specifications

- **Source:** [github.com/sheldonrobinson/headless-agentic-harness-adapter](https://github.com/sheldonrobinson/headless-agentic-harness-adapter)
- **Agent Plugins Spec:** [agent-plugins.org](https://agent-plugins.org)
- **Agent Skills Spec:** [agentskills.io/specification](https://agentskills.io/specification)
- **MCP Spec:** [modelcontextprotocol.io](https://modelcontextprotocol.io)

## License

MIT


