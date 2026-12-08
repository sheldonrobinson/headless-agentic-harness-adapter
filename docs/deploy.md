---
layout: default
title: Deployment Guide - ha-ha
permalink: /deploy/
---

# Deployment Guide

## 1. Install from Source

```bash
git clone https://github.com/sheldonrobinson/ha-ha
cd ha-ha
chmod +x bin/ha-ha.sh bin/script-runner.sh bin/script-runner
```

### Windows: Install the Plugin and Agent Skill

Run the native PowerShell installer from the repository root:

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
```

The default destinations are:

```text
$HOME\.agents\ha-ha\          # Complete plugin
$HOME\.agents\skills\ha-ha\  # Canonical Agent Skill
```

No deployment module is required. The installer validates the source manifests, copies the top-level plugin files, and mirrors `bin`, the embedded and canonical skills, and hooks/commands with native PowerShell file operations. Repeating the command updates changed files and removes stale content from those managed directories.

To stage or test an installation without touching your real `.agents` directory, choose a temporary base:

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 -AgentsRoot C:\Temp\HaHa-agents
```

This creates `C:\Temp\HaHa-agents\ha-ha` and `C:\Temp\HaHa-agents\skills\ha-ha`. You can instead set `-PluginRoot` and `-SkillRoot` independently:

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 `
  -PluginRoot D:\AgentPlugins\ha-ha `
  -SkillRoot D:\AgentSkills\ha-ha
```

Use the resulting plugin destination as `PLUGIN_ROOT` when configuring MCP. For example, the default installed Windows stdio launch is:

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File "$HOME\.agents\ha-ha\bin\script-runner.ps1" --use-pwsh ha-ha --stdio
```

### Install Only the Agent Skill to `.agents/skills/`

Per the [Agent Skills Specification](https://agentskills.io/specification), install just the skill to `.agents/skills/` (project-level `<project>/.agents/skills/ha-ha` or user-level `~/.agents/skills/ha-ha`):

```bash
# Linux / macOS
mkdir -p .agents/skills
cp -R skills/ha-ha .agents/skills/ha-ha
```

```powershell
# Windows (PowerShell)
New-Item -ItemType Directory -Path .agents/skills -Force | Out-Null
Copy-Item -Recurse -Force skills/ha-ha .agents/skills/ha-ha
```

---

## 2. Configure as MCP Server (`mcp.json`)

The plugin includes `mcp.json` conforming to the Agent Plugins v1.0.0 specification (`https://agent-plugins.org/schemas/1.0.0/mcp.schema.json`) using the polyglot `script-runner`:

- **Universal (`stdio`):** `ha-ha` (`./bin/script-runner`)
- **Linux / macOS (Bash `stdio`):** `ha-ha-sh` (`./bin/script-runner.sh --use-sh`)
- **Windows (PowerShell 7+ `stdio`):** `ha-ha-pwsh` (`pwsh -File ${PLUGIN_ROOT}/bin/script-runner.ps1 --use-pwsh`)
- **Windows (Windows PowerShell 5.1 `stdio`):** `ha-ha-powershell` (`powershell.exe -File ${PLUGIN_ROOT}/bin/script-runner.ps1 --use-pwsh`)
- **Streamable HTTP (`http://127.0.0.1:8080/mcp`):** `ha-ha-http`

### Linux / macOS (`stdio`)
```json
{
  "mcpServers": {
    "ha-ha-sh": {
      "type": "stdio",
      "command": "./bin/script-runner.sh",
      "args": ["--use-sh", "ha-ha", "--stdio"],
      "cwd": "${PLUGIN_ROOT}",
      "env": {
        "HA_HA_STATE_BASE": "${PLUGIN_DATA}/state",
        "HA_HA_RECIPE_DIR": "${PLUGIN_ROOT}/recipes"
      }
    }
  }
}
```

### Windows Ã¢â‚¬â€ PowerShell (`stdio`)
```json
{
  "mcpServers": {
    "ha-ha-pwsh": {
      "type": "stdio",
      "command": "pwsh",
      "args": [
        "-NoProfile",
        "-ExecutionPolicy",
        "Bypass",
        "-File",
        "${PLUGIN_ROOT}/bin/script-runner.ps1",
        "--use-pwsh",
        "ha-ha",
        "--stdio"
      ],
      "cwd": "${PLUGIN_ROOT}",
      "env": {
        "HA_HA_STATE_BASE": "${PLUGIN_DATA}/state",
        "HA_HA_RECIPE_DIR": "${PLUGIN_ROOT}/recipes"
      }
    }
  }
}
```
*(Use `"command": "powershell.exe"` on Windows PowerShell 5.1.)*

---

## 3. Streamable HTTP Service (`streamable-http`)

To use the `ha-ha-http` entry (`http://127.0.0.1:8080/mcp`), start the HTTP service for your OS using `script-runner`:

- **Linux / macOS (Bash Ã¢â‚¬â€ requires `jq` and `socat` or `nc`):**
  ```bash
  # Start background service
  ./bin/script-runner.sh start-http-server start --host 127.0.0.1 --port 8080

  # Check status / Stop service
  ./bin/script-runner.sh start-http-server status
  ./bin/script-runner.sh start-http-server stop
  ```

- **Windows (PowerShell Ã¢â‚¬â€ uses built-in `.NET HttpListener`):**
  ```powershell
  # Start background service
  pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 start-http-server start --host 127.0.0.1 --port 8080

  # Check status / Stop service
  pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 start-http-server status
  pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 start-http-server stop
  ```

---

## 4. Environment Variables

| Variable | Default | Description |
|----------|---------|-------------|
| `HA_HA_WORKER_MODEL` | `-` | Worker LLM model name (e.g., `claude-3-5-sonnet`, `gpt-4o`) |
| `HA_HA_WORKER_PROVIDER` | `-` | Worker provider (`anthropic`, `openai`, `google`, `copilot`, `goose`, `nvidia`) |
| `HA_HA_WORKER_AGENT` | `goose` | Worker agent |
| `HA_HA_REVIEWER_MODEL` | `-` | Reviewer LLM model name |
| `HA_HA_REVIEWER_PROVIDER` | `-` | Reviewer provider |
| `HA_HA_REVIEWER_AGENT` | `goose` | Reviewer agent |
| `HA_HA_MAX_ITERATIONS` | `10` | Maximum iterations (`-1` for unlimited) |
| `HA_HA_PROFILE` | `-` | Quality profile (`lite`, `plus`, `pro`, `super`, `ultra`) |
| `HA_HA_MONITOR_MODEL` | `-` | Monitor model (fallback parser) |
| `HA_HA_MONITOR_PROVIDER` | `-` | Monitor provider |
| `HA_HA_MAX_RETRIES` | `3` | Max rate-limit retries |
| `HA_HA_INITIAL_BACKOFF` | `5` | Initial retry backoff in seconds |
| `HA_HA_THROTTLE_DELAY` | `0` | Proactive throttle delay in seconds |
| `HA_HA_STATE_BASE` | `${PLUGIN_DATA}/state` or `.HaHa` | Session state directory |
| `HA_HA_RECIPE_DIR` | `${PLUGIN_ROOT}/recipes` | Recipes directory |
| `MCP_TRANSPORT` | `stdio` | MCP transport (`stdio` or `streamable-http`) |
| `MCP_HTTP_HOST` | `127.0.0.1` | Streamable HTTP bind host |
| `MCP_HTTP_PORT` | `8080` | Streamable HTTP TCP port |
| `MCP_HTTP_ENDPOINT` | `/mcp` | Streamable HTTP endpoint path |

---

## 5. Harness Profiles

Profiles are resolved from the dynamic harness catalog (see
[Available Harnesses and Providers](./README.md#available-harnesses-and-providers)). Select one with
`--profile <harness>` or `--profile <harness>|<tier>` (tiers: `ultra`, `pro`, `plus`, `lite`), or set
`HA_HA_PROFILE` to the same value.

| Example | Meaning |
|---------|---------|
| `--profile nvidia/goose/nvidia` | `nvidia/goose/nvidia` harness at the default `ultra` tier |
| `--profile nvidia/goose/nvidia\|pro` | `nvidia/goose/nvidia` harness at the `pro` tier |
| `--profile bifrost/goose/enterprise-open\|pro` | `bifrost/goose/enterprise-open` harness at the `pro` tier |
| `--profile openai/codex\|lite` | `openai/codex` harness at the `lite` tier |

Harness keys are either `provider/agent` (single-family harnesses) or `provider/agent/family` (the `goose`, `codewhale`
and `pi` agents with one of the seven model families). Legacy names such as `nvidia/goose` still resolve through the
alias map.

Adaptive switching moves a session between the tiers of the active harness (`ultra` -> `pro` -> `plus` -> `lite`)
according to the selected strategy (`quality`, `price`, `balanced`). The ladder is filtered down to the tiers the active
harness actually exposes, so the three-tier model families still step down or up instead of stalling.

---

## 6. Prerequisites

- `jq` Ã¢â‚¬â€ JSON processor
  - Linux: `apt-get install jq` / `yum install jq` / `apk add jq`
  - macOS: `brew install jq`
  - Windows: `choco install jq` / `winget install jqlang.jq` / `scoop install jq`
- Bash (Linux/macOS) or PowerShell 5.1+ / `pwsh` 7+ (Windows)
- `socat` or `nc` (Linux/macOS only, when running `streamable-http` service)
- At least one LLM CLI tool installed (`claude`, `openai`, `gemini`, `copilot`, `goose`)

---

## 7. Supported Providers

| Provider | CLI Command | Notes |
|----------|-------------|-------|
| Anthropic | `claude --model <model> --print` | Requires Anthropic API key |
| OpenAI | `openai chat --model <model> --no-stream` | Requires OpenAI API key |
| Google | `gemini --model <model> --format=text` | Requires Google API key |
| GitHub Copilot | `copilot -p --allow-all-tools --model <model>` | Requires `gh auth login` + Copilot subscription |
| Goose | `goose run --recipe <file> --session <id>` | Uses Goose recipes |
| NVIDIA | `nvidia-nim` or compatible | Requires NVIDIA API key |

---

## 8. CLI & In-Session Usage

```bash
# Run automated Worker/Reviewer loop via CLI (Linux/macOS)
./bin/script-runner.sh ha-ha "Implement user authentication with JWT tokens" --profile nvidia/goose/nvidia|pro

# Start in-session Stop-hook loop (.agents/HaHa-loop.local.md)
./bin/script-runner.sh setup-HaHa-loop "Implement user authentication with JWT tokens" --max-iterations 20 --completion-promise "DONE"

# Run as MCP server (stdio mode)
./bin/script-runner.sh ha-ha --stdio
```

```powershell
# Run automated Worker/Reviewer loop via CLI (Windows PowerShell)
pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 ha-ha "Implement user authentication with JWT tokens" --profile nvidia/goose/nvidia|pro

# Start in-session Stop-hook loop (.agents/HaHa-loop.local.md)
pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 setup-HaHa-loop "Implement user authentication with JWT tokens" --max-iterations 20 --completion-promise "DONE"

# Run as MCP server (stdio mode)
pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 ha-ha --stdio
```

### Interactive vs Autonomous mode

```bash
# Interactive mode (-i): exits on interrupt, resume later with same session ID
./bin/script-runner.sh ha-ha "Implement feature X" --profile nvidia/goose/nvidia|pro -i

# Autonomous mode (default): auto-resolve blockers via tier switch + hint + retry, up to N times
./bin/script-runner.sh ha-ha "Implement feature X" --profile nvidia/goose/nvidia|pro --max-autonomous-retries 5
```

```powershell
# Interactive mode (-i)
pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 ha-ha "Implement feature X" --profile nvidia/goose/nvidia|pro -i

# Autonomous mode (default)
pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 ha-ha "Implement feature X" --profile nvidia/goose/nvidia|pro --max-autonomous-retries 5
```

MCP tools that support these modes: `ha_ha_initialize`, `ha_ha_run`, `ha_ha_add_hint`, `ha_ha_resume`.

---

## 9. State Storage

Multi-model MCP session state is stored in `${HA_HA_STATE_BASE}/<sessionId>/` (defaults to `${PLUGIN_DATA}/state/<sessionId>/` or `<workspace>/.HaHa/<sessionId>/`), and in-session Stop-hook state is stored in `.agents/HaHa-loop.local.md`:

```text
<workspace>/.HaHa/my-feature/
+-- config.json          # Worker/reviewer/monitor config
+-- task.json            # Original task
+-- work.json            # Current work submission (ha_ha_submit_work)
+-- review.json          # Current review (ha_ha_submit_review)
+-- work-complete.txt    # Worker completion flag
+-- review-result.txt    # SHIP/REVISE decision
+-- review-feedback.txt  # Reviewer feedback
+-- HaHa-BLOCKED.md     # Blocking reason (if any)
+-- history/
    +-- iteration_1/
    |   +-- work.json
    |   +-- review.json
    |   +-- work.out
    |   +-- review.out
    +-- iteration_2/
        +-- ...
```

