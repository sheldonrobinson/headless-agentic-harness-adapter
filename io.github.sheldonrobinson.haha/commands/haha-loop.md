---
description: "Start a HaHa Wiggum iterative loop in the current session (Linux/macOS Bash or Windows PowerShell)"
argument-hint: "PROMPT [--max-iterations N] [--completion-promise TEXT]"
---

# HaHa Loop Command

## Step 1: Select OS-Specific Runner & MCP Server

The HaHa Wiggum Loop uses **Bash on Linux/macOS** and **PowerShell on Windows** (installed under `.agents/skills/ha-ha/` or `skills/ha-ha/`):

- **Linux / macOS (Bash):**
  - Initialize in-session state (`.agents/HaHa-loop.local.md`):
    ```bash
    "${PLUGIN_ROOT:-.}/bin/script-runner.sh" setup-HaHa-loop $ARGUMENTS
    ```
  - Or run the full multi-model loop via CLI:
    ```bash
    "${PLUGIN_ROOT:-.}/bin/script-runner.sh" ha-ha $ARGUMENTS
    ```
  - MCP Server (`mcp.json`): Use `ha-ha` / `ha-ha-sh` (`stdio`) or `ha-ha-http` (`streamable-http`).

- **Windows (PowerShell):**
  - Initialize in-session state (`.agents/HaHa-loop.local.md`):
    ```powershell
    pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 setup-HaHa-loop $ARGUMENTS
    ```
    *(If `pwsh` is unavailable, use `powershell.exe`.)*
  - Or run the full multi-model loop via CLI:
    ```powershell
    pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 ha-ha $ARGUMENTS
    ```
  - MCP Server (`mcp.json`): Use `ha-ha-pwsh` (PowerShell 7+), `ha-ha-powershell` (Windows PowerShell 5.1), or `ha-ha-http` (`streamable-http`).

## Step 2: Iterate Until Verifiable Completion

1. Implement the required changes and verify all acceptance criteria.
2. Run automated tests and linters to create backpressure.
3. If using the MCP multi-model review flow, submit your work with `ha_ha_submit_work` and inspect Reviewer feedback via `ha_ha_get_feedback`.
4. When you attempt to exit, the Stop hook will feed the prompt back for the next iteration until completion.

CRITICAL RULE: If a completion promise (`<promise>...</promise>`) is configured, ONLY output it when every acceptance criterion and test requirement is 100% satisfied.

## Step 3 (Optional): Decision Model and Decision Provider Layer

- **Goal-tree decision model:** After each review, `ha_ha_decide` evaluates the current goal-tree node and returns
  exactly one of `COMPLETE` (task completed), `REVISIT` (update the task and continue with information from the
  session/history), or `INDETERMINATE` (insufficient information - add child nodes to gather more). Configure with
  `HA_HA_GOAL_DECISION_MODEL`, `HA_HA_GOAL_DECISION_PROVIDER`, `HA_HA_GOAL_DECISION_AGENT`, and
  `HA_HA_GOAL_DECISION_STRATEGY`.
- **Typed Decisions API layer (optional):** A standalone callable service that can be invoked by the Monitor Stage,
  Worker, or Reviewer. It returns typed judgments and probabilities (not actionable written feedback). Configure with
  `HA_HA_DECISION_PROVIDER`, `HA_HA_DECISION_MODEL`, `HA_HA_DECISION_SHIP_MIN_PROBABILITY`,
  `HA_HA_DECISION_REVISE_MIN_PROBABILITY`, and `HA_HA_DECISION_TIMEOUT_SECONDS`. Providers: `openai`,
  `azure-openai`, `gemini`, `microsoft-foundry`. The existing generative reviewer always remains responsible for actionable
  `REVISE` feedback, for confirming a typed `SHIP`, and for every fallback.
- **Monitor stage:** The monitor stage wraps the Work and Review stages and can interrupt the loop or inject hints. Add
  hints with `ha_ha_add_hint`; an interrupt is reported as `interrupted` with a monitor checkpoint so the same
  session can be resumed.
- **Execution modes:** `-i` (interactive) exits on interrupt and waits for the user to resume via `ha_ha_resume`;
  absent `-i` (autonomous, default) auto-resolves blockers via adaptive tier switch, hint injection, and retry, up to
  `--max-autonomous-retries` times.
- **Harness / provider selection:** `--profile <harness>` or `--profile <harness>|<tier>` selects from the refreshed
  catalog (tiers `ultra`, `pro`, `plus`, `lite`). Single-family harnesses are `anthropic/claude-code`, `openai/codex`,
  `google/antigravity`, `microsoft/copilot` and `opencode/opencode`. The `goose`, `codewhale` and `pi` agents can each
  serve all seven model families (`groq-hosted`, `openrouter`, `openrouter-nvidia`, `nvidia`, `enterprise-closed`,
  `enterprise-open`, `professional-open`) through their listed providers (`bifrost`, `groq`, `openrouter`, `nvidia`),
  addressed as `provider/agent/family` (e.g. `bifrost/goose/enterprise-open`, `nvidia/codewhale/professional-open`).
  Legacy names such as `goose/goose` and the bare `provider/agent` keys still resolve through the alias map. Use
  `ha_ha_list_harnesses` and `ha_ha_get_models` to inspect the catalog and the provider metadata at runtime.

