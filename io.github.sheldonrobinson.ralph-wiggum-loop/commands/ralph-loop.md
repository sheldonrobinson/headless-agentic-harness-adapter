---
description: "Start a Ralph Wiggum iterative loop in the current session (Linux/macOS Bash or Windows PowerShell)"
argument-hint: "PROMPT [--max-iterations N] [--completion-promise TEXT]"
---

# Ralph Loop Command

## Step 1: Select OS-Specific Runner & MCP Server

The Ralph Wiggum Loop uses **Bash on Linux/macOS** and **PowerShell on Windows** (installed under `.agents/skills/ralph-wiggum-loop/` or `skills/ralph-wiggum-loop/`):

- **Linux / macOS (Bash):**
  - Initialize in-session state (`.agents/ralph-loop.local.md`):
    ```bash
    "${PLUGIN_ROOT:-.}/bin/script-runner.sh" setup-ralph-loop $ARGUMENTS
    ```
  - Or run the full multi-model loop via CLI:
    ```bash
    "${PLUGIN_ROOT:-.}/bin/script-runner.sh" ralph-wiggum-loop $ARGUMENTS
    ```
  - MCP Server (`mcp.json`): Use `ralph-wiggum-loop` / `ralph-wiggum-loop-sh` (`stdio`) or `ralph-wiggum-loop-http` (`streamable-http`).

- **Windows (PowerShell):**
  - Initialize in-session state (`.agents/ralph-loop.local.md`):
    ```powershell
    pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 setup-ralph-loop $ARGUMENTS
    ```
    *(If `pwsh` is unavailable, use `powershell.exe`.)*
  - Or run the full multi-model loop via CLI:
    ```powershell
    pwsh -NoProfile -ExecutionPolicy Bypass -File .\bin\script-runner.ps1 ralph-wiggum-loop $ARGUMENTS
    ```
  - MCP Server (`mcp.json`): Use `ralph-wiggum-loop-pwsh` (PowerShell 7+), `ralph-wiggum-loop-powershell` (Windows PowerShell 5.1), or `ralph-wiggum-loop-http` (`streamable-http`).

## Step 2: Iterate Until Verifiable Completion

1. Implement the required changes and verify all acceptance criteria.
2. Run automated tests and linters to create backpressure.
3. If using the MCP multi-model review flow, submit your work with `ralph_loop_submit_work` and inspect Reviewer feedback via `ralph_loop_get_feedback`.
4. When you attempt to exit, the Stop hook will feed the prompt back for the next iteration until completion.

CRITICAL RULE: If a completion promise (`<promise>...</promise>`) is configured, ONLY output it when every acceptance criterion and test requirement is 100% satisfied.

## Step 3 (Optional): Decision Model and Decision Provider Layer

- **Goal-tree decision model:** After each review, `ralph_loop_decide` evaluates the current goal-tree node and returns
  exactly one of `COMPLETE` (task completed), `REVISIT` (update the task and continue with information from the
  session/history), or `INDETERMINATE` (insufficient information - add child nodes to gather more). Configure with
  `RALPH_GOAL_DECISION_MODEL`, `RALPH_GOAL_DECISION_PROVIDER`, `RALPH_GOAL_DECISION_AGENT`, and
  `RALPH_GOAL_DECISION_STRATEGY`.
- **Typed Decisions API layer (optional):** A standalone callable service that can be invoked by the Monitor Stage,
  Worker, or Reviewer. It returns typed judgments and probabilities (not actionable written feedback). Configure with
  `RALPH_DECISION_PROVIDER`, `RALPH_DECISION_MODEL`, `RALPH_DECISION_SHIP_MIN_PROBABILITY`,
  `RALPH_DECISION_REVISE_MIN_PROBABILITY`, and `RALPH_DECISION_TIMEOUT_SECONDS`. Providers: `openai`,
  `azure-openai`, `gemini`, `microsoft-foundry`. The existing generative reviewer always remains responsible for actionable
  `REVISE` feedback, for confirming a typed `SHIP`, and for every fallback.
- **Monitor stage:** The monitor stage wraps the Work and Review stages and can interrupt the loop or inject hints. Add
  hints with `ralph_loop_add_hint`; an interrupt is reported as `interrupted` with a monitor checkpoint so the same
  session can be resumed.
- **Execution modes:** `-i` (interactive) exits on interrupt and waits for the user to resume via `ralph_loop_resume`;
  absent `-i` (autonomous, default) auto-resolves blockers via adaptive tier switch, hint injection, and retry, up to
  `--max-autonomous-retries` times.
- **Harness / provider selection:** `--profile <harness>` or `--profile <harness>|<tier>` selects from the refreshed
  catalog (tiers `ultra`, `pro`, `plus`, `lite`). Single-family harnesses are `anthropic/claude-code`, `openai/codex`,
  `google/antigravity`, `microsoft/copilot` and `opencode/opencode`. The `goose`, `codewhale` and `pi` agents can each
  serve all seven model families (`groq-hosted`, `openrouter`, `openrouter-nvidia`, `nvidia`, `enterprise-closed`,
  `enterprise-open`, `professional-open`) through their listed providers (`bifrost`, `groq`, `openrouter`, `nvidia`),
  addressed as `provider/agent/family` (e.g. `bifrost/goose/enterprise-open`, `nvidia/codewhale/professional-open`).
  Legacy names such as `goose/goose` and the bare `provider/agent` keys still resolve through the alias map. Use
  `ralph_loop_list_harnesses` and `ralph_loop_get_models` to inspect the catalog and the provider metadata at runtime.
