---
type: Technical Overview
title: "Headless Agentic Harness Adapter — system description"
description: "Technical description of the haha engines, MCP surface, decision layers, harness catalog, execution modes, packaging, and tests as of v1.5.0."
tags: [architecture, mcp, llm, cli]
resource: https://github.com/sheldonrobinson/headless-agentic-harness-adapter
sources:
  - id: repo
    resource: https://github.com/sheldonrobinson/headless-agentic-harness-adapter
    title: "Headless Agentic Harness Adapter repository (local checkout v1.5.0)"
    author: "human:sheldonrobinson"
  - id: ws2
    resource: file:///F:/Projects/ralph-wiggum-loop/references/working-session-002.json
    title: "Goose session export 20261206_1 (decision-model build-out)"
    last_modified: "2026-12-30T05:04:00Z"
  - id: ws3
    resource: file:///F:/Projects/ralph-wiggum-loop/references/working-session-003.json
    title: "Goose session export 20261130_1 (Decisions APIs and agent pools)"
    last_modified: "2026-12-30T05:05:00Z"
  - id: okf
    resource: https://github.com/open-knowledge-format/open-knowledge-format
    title: "Open Knowledge Format v0.3 specification"
generated: { by: "goose/agent", at: "2026-12-30T05:10:00Z" }
status: stable
---

# What it is

A cross-platform **Agent Plugin + MCP server + loop runner** implementing a two-phase iterative workflow: a **worker** model does the work, a **reviewer** model — always a *different* harness than the worker (`crossModelReviewEnforced: true`) — reviews, and the loop iterates until the reviewer says **SHIP**. It runs headless (no TTY), across 10+ agent CLIs and providers, with typed decision gates layered on top.[^repo][^ws3]

# Engines (dual parity, Bash + PowerShell)

| Component | Bash | PowerShell |
|---|---|---|
| Loop engine | `bin/haha.sh` (4,698 lines) | `bin/haha.ps1` (4,105 lines) |
| Decision provider | `bin/decision-provider.sh` (1,207) | `bin/decision-provider.psm1` (1,720) |
| MCP SDK | `bin/mcp-sdk.sh` (764) | `bin/mcp-sdk.psm1` (862) |
| Polyglot runner | `bin/script-runner.sh` (303) | `bin/script-runner.ps1` (303) |
| Packaging | `bin/package-mcpb.sh` | `bin/package-mcpb.ps1` |
| Installer | `install.sh` (186) | `install.ps1` (386) |

`jq` is a hard dependency on *both* engines (used even from PowerShell for loop JSON processing); Bash streamable-http additionally needs `socat`/`nc`, while PowerShell uses .NET `HttpListener`.[^repo]

# Execution flow

Work → Review iterations, wrapped by the [Decision Architecture](design/decision-architecture.md):

1. Resolve harness key → worker/reviewer/monitor models + providers + agents.
2. Run Work → Review autonomously; each run gets an isolated per-session state directory and log under `<state-base>/adapter-logs/`.
3. After every review, run the **goal-tree decision phase**: node → `COMPLETE` (end) | `REVISIT` (update task with session/history info, continue) | `INDETERMINATE` (add child goal nodes to gather info, continue).
4. The **Monitor Stage** may interrupt and inject hints around both Worker and Reviewer.
5. Return `SHIP` (reviewer) or `COMPLETE` (decision model), or `REVISE` + actionable feedback.

# Execution modes

- **Interactive (`-i`):** on a Monitor interrupt, exit code 2 (CLI) / `interrupted: true` (MCP); state persisted to `monitor-checkpoint.json`; resume via `Haha_resume` / `--session-id`.
- **Autonomous (default, no flag):** auto-resolve blockers — adaptive tier switch → hint injection → retry, up to `--max-autonomous-retries`.
- `Haha_add_hint` injects contextual guidance before the next Work or Review stage in both modes.[^repo]

# MCP surface

Transports: `stdio` (persistent JSON-RPC over stdin, per OS: `Haha`, `Haha-sh`, `Haha-pwsh`, `Haha-powershell` in `mcp.json`) and `streamable-http` (`Haha-http`, served at `http://127.0.0.1:8080/mcp` with start/status/stop subcommands). Tools include: `Haha_run`, `Haha_resume`, `Haha_add_hint`, `Haha_decide`, `Haha_list_harnesses`, `Haha_get_config`, `Haha_reset`, `Haha_harness_adapter_run`, `Haha_harness_adapter_mixed_mode`. Adapter failures return structured JSON (`success:false` + `stage`/`reason`) without killing the server; adapter logs prune after 7 days / 50 MB.[^repo][^ws2]

# Harness catalog

Generated from `references/headless-agent-harness-adapter-list.md` (22.5 KB `config.json`): **47 harness keys** = 5 single-family (`anthropic/claude-code`, `openai/codex`, `google/antigravity`, `microsoft/copilot`, `opencode/opencode`) + 42 `provider/agent/family` keys via the multi-family agents `goose`, `codewhale`, `oh-my-pi` (CLI `omp`). Families: `groq-hosted`, `openrouter`, `openrouter-nvidia`, `nvidia`, `enterprise-closed`, `enterprise-open`, `professional-open`, each served through `bifrost`/`groq`/`openrouter`/`nvidia` with three tiers (`ultra|pro|lite`, default `ultra`) — e.g. `nvidia/goose/nvidia|pro` = `nvidia/nemotron-3.5-super-vl`. Aliases chain (`goose/goose` → `nvidia/goose/nvidia`); adaptive tier switching filters the ladder to tiers the active harness exposes. `Haha_list_harnesses` also exposes `decisionCompatibility` (claude-code→TypeSafe, codex→OpenAI, copilot→Microsoft Copilot, antigravity→Gemini, goose/omp/opencode/codewhale→AISense/OpenRouter/OpenCode/Bifrost/NVIDIA/LlaMaCpp) and `Haha_get_config` exposes `decisionDiagnostics` (resolved/normalized provider, alias, compatibility, `fallbackReason`).[^repo][^ws2]

# Agent feature parity (v1.4.0)

Per-session state isolation; session create/resume for every CLI (claude UUIDs, codex `exec … resume`, copilot `--name=/--resume=`, opencode `ses_`, omp `--session-id=`, goose named sessions; explicit stateless flags otherwise); headless-safe auto-approval flags per agent (`--dangerously-bypass-approvals-and-sandbox`, `--yolo`, `--permission-mode full-access`, …), all verified against live `--help` probes.[^repo]

# Packaging, plugins, tests

- **Packaging:** `plugin.json` (Agent Plugins v1.0.0), `mcp.json`, `server.json` (with integrity hashes), `bpkg.json`, two MCPB manifests, `io.github.sheldonrobinson.headless-agentic-harness-adapter/` (Stop hook via `${PLUGIN_ROOT}/bin/script-runner stop-hook`; commands `haha-loop`, `cancel-haha`, `help`), canonical Agent Skill at `skills/headless-agentic-harness-adapter/` (~40 KB SKILL.md).
- **Versioning:** `VERSION` is the single source of truth; `tests/decision-provider/test-version-contract.*` asserts all manifests match it.
- **Tests:** 8 suites mirrored per engine — decision-provider, haha-layer, mcp-tools, paths-contract, provider-catalog-parity, tool-coverage, vendor-conformance, version-contract — plus fixtures and a runner.[^repo]

# Known limitations

`Haha_harness_adapter_mixed_mode` runs every harness on the *same* task in the *same* working directory — redundant race, not a heterogeneous pool — **verified at code level in v1.5.0**: neither engine's multi-runner (`bin/haha-harness-adapter.sh:392` bash; `bin/haha-harness-adapter.ps1:337` PowerShell) creates workspaces or changes directory; the only `cd` calls resolve `SCRIPT_DIR`/`PLUGIN_ROOT`. What the runners *do* provide: process isolation (bash job-control process groups, after a documented `setsid` fix because workers are shell functions; PowerShell `Start-Job` + PID files + `Stop-HahaProcessTree`), per-run session ids/logs, `maxParallel` + per-run timeouts, up-front harness validation, and aggregated per-harness JSON results. What they still lack: workspace isolation (git worktrees), per-instance task dispatch, claim/heartbeat coordination, and a merge queue — the pool design from [Session 003](sessions/session-003-decisions-apis-and-agent-pools.md) is not yet implemented. Both engines ship tests for registration, unknown-harness rejection, aggregate success, and the timeout path.[^ws3][^repo]

[^repo]: Local checkout `F:\Projects\ralph-wiggum-loop` at v1.5.0 (README.md, bin/, tests/, manifests).
[^ws2]: Goose working-session export `working-session-002.json`, session `20261206_1`.
[^ws3]: Goose working-session export `working-session-003.json`, session `20261130_1`.
[^okf]: OKF v0.3 — this bundle is authored against the current spec; the originally referenced GoogleCloudPlatform repo is deprecated in favor of open-knowledge-format/open-knowledge-format.
