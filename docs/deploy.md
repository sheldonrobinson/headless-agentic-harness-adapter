---
layout: default
title: Deployment Guide - Headless Agentic Harness Adapter
permalink: /deploy/
---

# Deployment Guide

## 1. Install from Source

One-shot install without cloning:

```bash
# Linux / macOS (Bash)
curl -fsSL https://raw.githubusercontent.com/sheldonrobinson/headless-agentic-harness-adapter/main/install.sh | bash
```

```powershell
# Windows (PowerShell)
irm https://raw.githubusercontent.com/sheldonrobinson/headless-agentic-harness-adapter/main/install.ps1 | iex
```

The installers download the repository archive, install the complete plugin and the canonical
Agent Skill to the default `$HOME/.agents/...` destinations, and can be re-run to update.
Set `HAHA_AGENTS_ROOT` / `HAHA_PLUGIN_ROOT` / `HAHA_SKILL_ROOT` to override destinations and
`HAHA_INSTALL_REF` to pin a branch or release tag (default `main`).

Or clone and install from a checkout:

```bash
git clone https://github.com/sheldonrobinson/headless-agentic-harness-adapter
cd headless-agentic-harness-adapter
chmod +x bin/haha.sh bin/script-runner.sh bin/script-runner
```

### Windows: Install the Plugin and Agent Skill

Run the native PowerShell installer from the repository root:

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
```

The default destinations are:

```text
$HOME\.agents\headless-agentic-harness-adapter\          # Complete plugin
$HOME\.agents\skills\headless-agentic-harness-adapter\  # Canonical Agent Skill
```

No deployment module is required. The installer validates the source manifests, copies the top-level plugin files, and mirrors `bin`, the embedded and canonical skills, and hooks/commands with native PowerShell file operations. Repeating the command updates changed files and removes stale content from those managed directories.

To stage or test an installation without touching your real `.agents` directory, choose a temporary base:

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 -AgentsRoot C:\Temp\adapter-agents
```

This creates `C:\Temp\adapter-agents\headless-agentic-harness-adapter` and `C:\Temp\adapter-agents\skills\headless-agentic-harness-adapter`. You can instead set `-PluginRoot` and `-SkillRoot` independently:

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 `
  -PluginRoot D:\AgentPlugins\headless-agentic-harness-adapter `
  -SkillRoot D:\AgentSkills\headless-agentic-harness-adapter
```

Use the resulting plugin destination as `PLUGIN_ROOT` when configuring MCP. For example, the default installed Windows stdio launch is:

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File "$HOME\.agents\headless-agentic-harness-adapter\bin\script-runner.ps1" --use-pwsh Haha --stdio
```

### Linux / macOS: Install the Plugin and Agent Skill

Run the native Bash installer from the repository root:

```bash
./install.sh
```

The default destinations are:

```text
$HOME/.agents/headless-agentic-harness-adapter/          # Complete plugin
$HOME/.agents/skills/headless-agentic-harness-adapter/  # Canonical Agent Skill
```

The installer validates the source manifests, copies the top-level plugin files, and mirrors
`bin`, the embedded and canonical skills, and hooks/commands with native Bash file operations.
Repeating the command updates changed files and removes stale content from those managed
directories, and executable bits are restored on the installed `.sh` scripts and
`bin/script-runner`. `HAHA_AGENTS_ROOT`, `HAHA_PLUGIN_ROOT`, and `HAHA_SKILL_ROOT` are the
environment-variable equivalents of the Windows installer parameters.

Use the resulting plugin destination as `PLUGIN_ROOT` when configuring MCP. For example, the
default installed Linux/macOS stdio launch is:

```bash
"$HOME/.agents/headless-agentic-harness-adapter/bin/script-runner.sh" Haha --stdio
```

### Install Only the Agent Skill to `.agents/skills/`

Per the [Agent Skills Specification](https://agentskills.io/specification), install just the skill to `.agents/skills/` (project-level `<project>/.agents/skills/headless-agentic-harness-adapter` or user-level `~/.agents/skills/headless-agentic-harness-adapter`):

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

---

## 2. Configure as MCP Server (`mcp.json`)

The plugin includes `mcp.json` conforming to the Agent Plugins v1.0.0 specification (`https://agent-plugins.org/schemas/1.0.0/mcp.schema.json`) using the polyglot `script-runner`:

- **Universal (`stdio`):** `Haha` (`./bin/script-runner`)
- **Linux / macOS (Bash `stdio`):** `Haha-sh` (`./bin/script-runner.sh --use-sh`)
- **Windows (PowerShell 7+ `stdio`):** `Haha-pwsh` (`pwsh -File ${PLUGIN_ROOT}/bin/script-runner.ps1 --use-pwsh`)
- **Windows (Windows PowerShell 5.1 `stdio`):** `Haha-powershell` (`powershell.exe -File ${PLUGIN_ROOT}/bin/script-runner.ps1 --use-pwsh`)
- **Streamable HTTP (`http://127.0.0.1:8080/mcp`):** `Haha-http`

### Linux / macOS (`stdio`)
```json
{
  "mcpServers": {
    "Haha-sh": {
      "type": "stdio",
      "command": "./bin/script-runner.sh",
      "args": ["--use-sh", "Haha", "--stdio"],
      "cwd": "${PLUGIN_ROOT}",
      "env": {
        "HAHA_STATE_BASE": "${PLUGIN_DATA}/state",
        "HAHA_RECIPE_DIR": "${PLUGIN_ROOT}/recipes"
      }
    }
  }
}
```

### Windows — PowerShell (`stdio`)
```json
{
  "mcpServers": {
    "Haha-pwsh": {
      "type": "stdio",
      "command": "pwsh",
      "args": [
        "-NoProfile",
        "-ExecutionPolicy",
        "Bypass",
        "-File",
        "${PLUGIN_ROOT}/bin/script-runner.ps1",
        "--use-pwsh",
        "Haha",
        "--stdio"
      ],
      "cwd": "${PLUGIN_ROOT}",
      "env": {
        "HAHA_STATE_BASE": "${PLUGIN_DATA}/state",
        "HAHA_RECIPE_DIR": "${PLUGIN_ROOT}/recipes"
      }
    }
  }
}
```
*(Use `"command": "powershell.exe"` on Windows PowerShell 5.1.)*

---

## 3. Streamable HTTP Service (`streamable-http`)

To use the `Haha-http` entry (`http://127.0.0.1:8080/mcp`), start the HTTP service for your OS using `script-runner`:

- **Linux / macOS (Bash — requires `jq` and `socat` or `nc`):**
  ```bash
  # Start background service
  ./bin/script-runner.sh start-http-server start --host 127.0.0.1 --port 8080

  # Check status / Stop service
  ./bin/script-runner.sh start-http-server status
  ./bin/script-runner.sh start-http-server stop
  ```

- **Windows (PowerShell — uses built-in `.NET HttpListener`):**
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
| `HAHA_WORKER_MODEL` | `-` | Worker LLM model name (e.g., `claude-3-5-sonnet`, `gpt-4o`) |
| `HAHA_WORKER_PROVIDER` | `-` | Worker provider (`anthropic`, `openai`, `google`, `copilot`, `goose`, `nvidia`) |
| `HAHA_WORKER_AGENT` | `goose` | Worker agent |
| `HAHA_REVIEWER_MODEL` | `-` | Reviewer LLM model name |
| `HAHA_REVIEWER_PROVIDER` | `-` | Reviewer provider |
| `HAHA_REVIEWER_AGENT` | `goose` | Reviewer agent |
| `HAHA_MAX_ITERATIONS` | `10` | Maximum iterations (`-1` for unlimited) |
| `HAHA_PROFILE` | `-` | Quality profile (`lite`, `pro`, `ultra`) |
| `HAHA_MONITOR_MODEL` | `-` | Monitor model (fallback parser) |
| `HAHA_MONITOR_PROVIDER` | `-` | Monitor provider |
| `HAHA_MAX_RETRIES` | `3` | Max rate-limit retries |
| `HAHA_INITIAL_BACKOFF` | `5` | Initial retry backoff in seconds |
| `HAHA_THROTTLE_DELAY` | `0` | Proactive throttle delay in seconds |
| `HAHA_STATE_BASE` | `${PLUGIN_DATA}/state` or `.haha` | Session state directory |
| `HAHA_RECIPE_DIR` | `${PLUGIN_ROOT}/recipes` | Recipes directory |
| `HAHA_ADAPTER_LOG_MAX_MB` | `50` | Total size cap for `<state-base>/adapter-logs`; oldest logs are pruned first |
| `MCP_TRANSPORT` | `stdio` | MCP transport (`stdio` or `streamable-http`) |
| `MCP_HTTP_HOST` | `127.0.0.1` | Streamable HTTP bind host |
| `MCP_HTTP_PORT` | `8080` | Streamable HTTP TCP port |
| `MCP_HTTP_ENDPOINT` | `/mcp` | Streamable HTTP endpoint path |

---

## 5. Harness Profiles

Profiles are resolved from the dynamic harness catalog (see
[Available Harnesses and Providers](./README.md#available-harnesses-and-providers)). Select one with
`--profile <harness>` or `--profile <harness>|<tier>` (tiers: `ultra`, `pro`, `lite`), or set
`HAHA_PROFILE` to the same value. The `|` is a shell metacharacter, so quote the whole value:
`--profile 'nvidia/goose/nvidia|pro'`.

| Example | Meaning |
|---------|---------|
| `--profile nvidia/goose/nvidia` | `nvidia/goose/nvidia` harness at the default `ultra` tier |
| `--profile nvidia/goose/nvidia\|pro` | `nvidia/goose/nvidia` harness at the `pro` tier |
| `--profile bifrost/goose/enterprise-open\|pro` | `bifrost/goose/enterprise-open` harness at the `pro` tier |
| `--profile openai/codex\|lite` | `openai/codex` harness at the `lite` tier |

Harness keys are either `provider/agent` (single-family harnesses) or `provider/agent/family` (the `goose`, `codewhale`
and `oh-my-pi` agents with one of the seven model families). Legacy names such as `nvidia/goose` still resolve through the
alias map.

Adaptive switching moves a session between the tiers of the active harness (`ultra` -> `pro` -> `lite`)
according to the selected strategy (`quality`, `price`, `balanced`). The ladder is filtered down to the tiers the active
harness actually exposes, so the three-tier model families still step down or up instead of stalling.

---

## 6. Prerequisites

- `jq` — JSON processor
  - Linux: `apt-get install jq` / `yum install jq` / `apk add jq`
  - macOS: `brew install jq`
  - Windows: `choco install jq` / `winget install jqlang.jq` / `scoop install jq`
- Bash (Linux/macOS) or PowerShell 5.1+ / `pwsh` 7+ (Windows)
- `socat` or `nc` (Linux/macOS only, when running `streamable-http` service)
- At least one agent CLI installed (`claude`, `codex`, `agy`, `copilot`, `opencode`, `omp` (oh-my-pi), `codewhale`, or `goose`)

---

## 7. Supported Agents and CLIs

The headless loop dispatches every Worker, Reviewer, Monitor, and Decision-model call through one
of eight agent CLIs. As of v1.4.0 all agents have feature parity: per-session state directories,
session create/resume, and headless tool auto-approval. All patterns below were verified against
each CLI's `--help` output and live probes.

| Agent (CLI) | Invocation pattern | Notes |
|-------------|--------------------|-------|
| claude | `echo "<prompt>" \| claude --model <model> --print --permission-mode bypassPermissions` | Stateless runs add `--no-session-persistence`; new sessions add `--session-id <uuid>`; existing sessions add `--resume <uuid>`. UUIDs are derived deterministically from the haha session id. |
| codex | `echo "<prompt>" \| codex exec --model <model> [--ephemeral] --sandbox danger-full-access --dangerously-bypass-approvals-and-sandbox --dangerously-bypass-hook-trust` | Stateless runs pass `--ephemeral`; existing sessions append `resume <session-id>`. `exec` options must precede the `resume` subcommand, which self-heals unknown ids into a new session. `exec` has no `--no-stream`/`--ask-for-approval`. |
| agy (Antigravity) | `echo "<prompt>" \| agy --model "<model>" --dangerously-skip-permissions --project <slug>` | The prompt is read from stdin (no `-p`, no `--format`). Model names contain spaces and must be quoted. `--project` is an idempotent open-or-select. |
| copilot | `copilot -p "<prompt>" --yolo --silent` | The prompt must be the `-p` value (piped stdin is context only). New sessions add `--name=<id>`; existing sessions add `--resume=<id>`. |
| opencode | `opencode run --model <model> --auto "<prompt>"` | Session runs add `--session ses_<id>` (continues or creates). Session ids are normalized to the `ses_` prefix opencode requires. |
| omp (oh-my-pi) | `omp --model <model> --print --auto-approve --approval-mode=yolo "<prompt>"` | Stateless runs add `--no-session`; session runs add `--session-id=<uuid>` (lowercase UUID, open-or-start). |
| codewhale | `codewhale exec --model <model> --auto --permission-mode full-access "<prompt>"` | Stateless: `exec` cannot start a session under a caller-supplied id (`--session-id`/`--resume` are resume-only and `--fresh` is not an `exec` flag). |
| goose | `env GOOSE_MODEL=<model> GOOSE_PROVIDER=<provider> goose run --text "<prompt>"` | Stateless runs add `--no-session`; session runs add `--name <id>` (goose resumes or creates the named session). |

Providers (Anthropic, OpenAI, Google, Microsoft, NVIDIA, Groq, OpenRouter, ...) are served through
these agents. Single-family harnesses map one provider to one agent (`anthropic/claude-code`,
`openai/codex`, `google/antigravity`, `microsoft/copilot`, `opencode/opencode`), while the
multi-family agents (`goose`, `codewhale`, `oh-my-pi`) serve every model family — e.g. NVIDIA NIM
via `nvidia/goose`, `nvidia/codewhale`, or `openrouter/oh-my-pi`.

---

## 8. CLI & In-Session Usage

```bash
# Run automated Worker/Reviewer loop via CLI (Linux/macOS)
./bin/script-runner.sh Haha "Implement user authentication with JWT tokens" --profile 'nvidia/goose/nvidia|pro'

# Start in-session Stop-hook loop (.agents/haha-loop.local.md)
./bin/script-runner.sh setup-haha "Implement user authentication with JWT tokens" --max-iterations 20 --completion-promise "DONE"

# Run as MCP server (stdio mode)
./bin/script-runner.sh Haha --stdio
```

```powershell
# Run automated Worker/Reviewer loop via CLI (Windows PowerShell)
pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 Haha "Implement user authentication with JWT tokens" --profile 'nvidia/goose/nvidia|pro'

# Start in-session Stop-hook loop (.agents/haha-loop.local.md)
pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 setup-haha "Implement user authentication with JWT tokens" --max-iterations 20 --completion-promise "DONE"

# Run as MCP server (stdio mode)
pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 Haha --stdio
```

### Interactive vs Autonomous mode

```bash
# Interactive mode (-i): exits on interrupt, resume later with same session ID
./bin/script-runner.sh Haha "Implement feature X" --profile 'nvidia/goose/nvidia|pro' -i

# Autonomous mode (default): auto-resolve blockers via tier switch + hint + retry, up to N times
./bin/script-runner.sh Haha "Implement feature X" --profile 'nvidia/goose/nvidia|pro' --max-autonomous-retries 5
```

```powershell
# Interactive mode (-i)
pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 Haha "Implement feature X" --profile 'nvidia/goose/nvidia|pro' -i

# Autonomous mode (default)
pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 Haha "Implement feature X" --profile 'nvidia/goose/nvidia|pro' --max-autonomous-retries 5
```

MCP tools that support these modes: `Haha_initialize`, `Haha_run`, `Haha_add_hint`, `Haha_resume`.

---

## 9. State Storage

Multi-model MCP session state is stored in `${HAHA_STATE_BASE}/<sessionId>/` (defaults to `${PLUGIN_DATA}/state/<sessionId>/` or `<workspace>/.haha/<sessionId>/`), and in-session Stop-hook state is stored in `.agents/haha-loop.local.md`:

```text
<workspace>/.haha/my-feature/
+-- config.json          # Worker/reviewer/monitor config
+-- task.json            # Original task
+-- work.json            # Current work submission (Haha_submit_work)
+-- review.json          # Current review (Haha_submit_review)
+-- work-complete.txt    # Worker completion flag
+-- review-result.txt    # SHIP/REVISE decision
+-- review-feedback.txt  # Reviewer feedback
+-- Haha-BLOCKED.md     # Blocking reason (if any)
+-- history/
    +-- iteration_1/
    |   +-- work.json
    |   +-- review.json
    |   +-- work.out
    |   +-- review.out
    +-- iteration_2/
        +-- ...
```


