# Bundle Update Log

## 2026-12-31 (pool runner shipped)
* **P0 pool orchestration implemented and green.** `run_multi` extended into a task-DAG pool runner: manifest `{tasks:[{id,prompt,dependsOn[],harness?,workCommand?,files[]}],testCommand?}`, instances `[{id,harness,tier}]`, one git worktree per task on `haha/pool/<poolId>/<taskId>`, coordinator with claim/dead-worker requeue, strictly sequential merge queue with optional test gate, REVISE requeue on conflict/test-fail (attempts++), blocked propagation to dependents, and `workCommand` non-LLM tasks run via `sh -c`/`cmd /c` in the worktree.
* Native twin implementations (no Python, per platform constraint): `bin/pool-runner.sh` (bash) and `bin/pool-runner.ps1` (PowerShell, ~1,180 lines with a jq-parity canonicalizer and openssl Ed25519 checkpoint signing).
* Wired into both engines: `Haha_pool_run` + `Haha_pool_status` registered in `bin/haha.sh` and `bin/haha.ps1` (tool list now 20 in each; PS uses lazy-load dot-sourcing of `pool-runner.ps1` in the dispatcher).
* Test results: bash `test-pool-runner.sh` **30/30**; PowerShell `test-pool-runner.ps1` **31/31** (12 test groups: manifest validation, DAG run, capsule chain + Ed25519 signature, tamper rejection, merge-conflict REVISE, test-gate revert, blocked propagation, dirty-repo rejection, MCP stdio registration). Full battery green on both engines (9 bash suites, 9 PS suites).
* Evidence: Agent Action Capsule ledger (hash-chained JSONL, CPB `json-sortkeys-compact-ascii` canonicalization) with `checkpoint.json` Ed25519-signed via openssl; pool state under `<state-base>/pool/<poolId>/`.
* Documentation: README "Agent pools" section and SKILL.md tool bullets + "### Agent pools" section added this date.

## 2026-12-30 (second pass)
* Validated the bundle with `references/validate-okf.py`: fixed a footnote typo in [status](/status.md) (`[^^repo]` → `[^repo]`); confirmed 8 concepts, frontmatter, links, and footnote attributions all conform to OKF v0.3.
* Verified `Haha_harness_adapter_run_multi` claims against v1.5.0 source (bash: `haha-harness-adapter.sh:392`, engine job-control isolation with documented `setsid` fix; PowerShell: `haha-harness-adapter.ps1:337`, `Start-Job` + PID files + `Stop-HahaProcessTree`). Workspace isolation and task-queue dispatch remain unimplemented — confirmed at code level, not just from session-003 notes.

## 2026-12-30
* Created bundle. Consolidated `working-session-001.json`, `working-session-002.json`, and `working-session-003.json` (goose session exports, 66.4 MB combined) into: [status](/status.md), [summary](/summary.md), [overview](/overview.md), [design review](/design-review.md), three [session analyses](/sessions/index.md), a [decision-architecture concept](/design/decision-architecture.md), and the [extraction script](/references/extract-session-stats.py).
* Quantitative claims were computed mechanically from the session exports; repository claims were verified against the local checkout at v1.5.0 (commit `ce97955`).
* All concepts are agent-generated and currently **unverified** (no human confirmation recorded). Repository state will drift; re-run the extraction script to refresh numbers.
