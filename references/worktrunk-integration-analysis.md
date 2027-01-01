# worktrunk Integration Analysis for haha Pool Runner

**Date:** 2026-12-31  
**Status:** Analysis complete — current pool runner is functional; worktrunk offers enhanced worktree management, hooks, and merge pipeline

---

## Executive Summary

The current pool runner (`bin/pool-runner.sh` / `bin/pool-runner.ps1`) implements its own git worktree management:
- Creates worktrees at `$poolDir/worktrees/<taskId>`
- Branches named `haha/pool/<poolId>/<taskId>`
- Uses `git worktree add/remove`, manual merge with test gate
- Custom coordinator, claim/requeue, REVISE logic, capsule ledger

**worktrunk (wt v0.86.0)** is a dedicated git worktree management CLI with:
- Template-based worktree paths (`wt switch --create`)
- Agent launch via `--execute` (`wt switch --execute claude`)
- Full merge pipeline with hooks (`wt merge`)
- JSON status output (`wt list --format=json`)
- PR/MR integration, CI status, LLM commit messages
- Hook system (pre-start, post-start, pre-merge, etc.)

**Recommendation:** Integrate worktrunk as the worktree backend for the pool runner — replace low-level `git worktree` calls with `wt` commands, keep high-level orchestration (DAG, coordinator, REVISE, capsules).


## QuickStart Install

Linux/MacOS
```Bash
curl -fsSL https://github.com/max-sixty/worktrunk/releases/latest/download/worktrunk-installer.sh | sh
```

Windows
```PowerShell
iex ( irm "https://github.com/max-sixty/worktrunk/releases/latest/download/worktrunk-installer.ps1" )
```


---

## Current Pool Runner Worktree Operations

| Operation | Current Implementation |
|-----------|------------------------|
| Create worktree | `git worktree add [-b] <path> <branch>` |
| Run in worktree | `cd <path> && <command>` / `Start-Job -WorkingDirectory` |
| Commit changes | `git -C <wt> add -A && git commit` |
| Merge to base | `git -C <repo> merge <branch>` + test gate |
| Cleanup | `git worktree remove --force <wt> && git branch -d <branch>` |
| Status | Custom JSON state in `pool-state.json` |

---

## worktrunk Equivalents

| Operation | worktrunk Command |
|-----------|-------------------|
| Create worktree | `wt switch --create --path <path> <branch>` |
| Run in worktree | `wt switch --execute <cmd> <branch>` or `wt switch <branch> --no-cd -x <cmd>` |
| Commit + merge | `wt merge [--no-squash] [--no-rebase] [--no-remove]` |
| Cleanup | `wt merge` (auto) or `wt remove --delete-branch` |
| Status | `wt list --format=json` |

---

## Integration Architecture

```
┌─────────────────────────────────────────────────────────────────┐
│                    HAHA POOL RUNNER                             │
│  ┌─────────────┐  ┌─────────────┐  ┌─────────────┐             │
│  │ Task DAG    │  │ Coordinator │  │ Capsule     │  (KEEP)     │
│  │ Dependencies│  │ Claim/Requeue│ │ Ledger      │             │
│  └──────┬──────┘  └──────┬──────┘  └──────┬──────┘             │
│         │                │                │                    │
│         ▼                ▼                ▼                    │
│  ┌─────────────────────────────────────────────────────────┐   │
│  │              WORKTRUNK BACKEND (NEW)                    │   │
│  │  wt switch --create    │  wt switch --execute  │ wt merge │
│  │  wt list --json        │  wt hook              │ wt remove│
│  └─────────────────────────────────────────────────────────┘   │
└─────────────────────────────────────────────────────────────────┘
```

---

## Mapping: Pool Runner → worktrunk

### 1. Worktree Creation (Task Claim)

**Current (bash):**
```bash
_pr_branch="haha/pool/$_pr_pool/$_pr_task_id"
_pr_wt="$_pr_dir/worktrees/$_pr_task_id"
git -C "$_pr_repo" worktree add -b "$_pr_branch" "$_pr_wt" "refs/heads/$_pr_base"
```

**worktrunk:**
```bash
# Project config sets worktree-path template
# .config/wt.toml:
# worktree-path = "{{ repo_path }}/.haha/pool/{{ branch | sanitize }}"

# Or use --path for explicit control:
wt switch --create --path "$_pr_dir/worktrees/$_pr_task_id" \
    "haha/pool/$_pr_pool/$_pr_task_id" --base "$_pr_base"
```

**Benefits:**
- Centralized path template in `.config/wt.toml`
- Automatic path sanitization
- Hooks: `pre-start` (setup), `post-start` (dev server)

### 2. Agent Execution in Worktree

**Current:**
```bash
# bash: cd to worktree, run command
# PS: Start-Job -WorkingDirectory $wt
```

**worktrunk:**
```bash
# Launch agent directly in worktree (Claude Code, etc.)
wt switch "haha/pool/$_pr_pool/$_pr_task_id" \
    --execute claude -- -p "Your prompt here"

# Or for custom commands:
wt switch "haha/pool/$_pr_pool/$_pr_task_id" --no-cd \
    --execute sh -- -c "cd '{{ worktree_path }}' && make test"
```

**Benefits:**
- Terminal control passed to agent
- Template variables (`{{ worktree_path }}`, `{{ branch }}`)
- Background hooks continue running
- JSON output (`--format=json`) for programmatic use

### 3. Merge Queue (Sequential Merge with Test Gate)

**Current:**
```bash
# Commit worktree changes
git -C "$_pr_wt" add -A && git commit -m "pool: task $_pr_task_id"
# Merge to base
git -C "$_pr_repo" merge "$_pr_branch"
# Run test gate
git -C "$_pr_repo" -c testCommand
# On conflict/failure: revert, requeue with REVISE
```

**worktrunk:**
```bash
# Configure merge behavior in .config/wt.toml:
# [merge]
# squash = true
# rebase = true
# verify = true  # runs pre-merge hooks

# Pre-merge hook = test gate:
# [[pre-merge]]
# test = "make test"

# Merge:
wt merge --branch "haha/pool/$_pr_pool/$_pr_task_id" \
    --format=json
# Returns structured result with success/failure
```

**Benefits:**
- Declarative merge pipeline (commit → squash → rebase → hooks → merge → cleanup)
- Pre-merge hooks = test gate (fail stops merge)
- Automatic worktree/branch cleanup
- JSON output for orchestration
- Conflict handling: leaves rebase open in worktree to resolve

### 4. Status Monitoring

**Current:** Custom `pool-state.json` with task states

**worktrunk:**
```bash
wt list --format=json --branches
# Returns envelope with items[] containing:
# - branch, head, worktree{path, changes}, default_branch{ahead,behind,diff,merge_conflicts}
# - upstream, pr, checks, summary, marker, vars
```

**Benefits:**
- Real-time git status (uncommitted changes, divergence)
- CI status from forge (GitHub/GitLab)
- PR/MR integration
- LLM branch summaries

### 5. Cleanup

**Current:**
```bash
git -C "$_pr_repo" worktree remove --force "$_pr_wt"
git -C "$_pr_repo" branch -d "$_pr_branch"
```

**worktrunk:**
```bash
# Automatic via wt merge --no-remove=false (default)
# Or manual:
wt remove "haha/pool/$_pr_pool/$_pr_task_id" --delete-branch
```

---

## Configuration: `.config/wt.toml` for Pool Runner

```toml
# Project config for haha pool runner
# Place at .config/wt.toml (committed to repo)

# Worktree path template: .haha/pool/<poolId>/<taskId>
worktree-path = "{{ repo_path }}/.haha/pool/{{ branch | sanitize }}"

# Merge pipeline: squash + rebase + pre-merge hooks (test gate) + auto-cleanup
[merge]
squash = true
rebase = true
verify = true   # run pre-merge hooks
remove = true   # cleanup worktree after merge
ff = true       # fast-forward merge

# Pre-merge hook = test gate (configured per-pool via env or template)
# The pool runner sets TEST_COMMAND env var, hook reads it
[[pre-merge]]
test = "sh -c \"$TEST_COMMAND\""

# Hooks for worktree lifecycle
[pre-start]
# Setup: copy .env, install deps, etc.
setup = "cp -n .env.example .env 2>/dev/null || true"

[post-start]
# Optional: start dev server, etc.
# dev = "npm run dev"

# Pre-remove: save artifacts, logs
[pre-remove]
artifacts = "mkdir -p ../artifacts/{{ branch | sanitize }} && cp -r . ../artifacts/{{ branch | sanitize }}/ 2>/dev/null || true"

# Dev server URL for wt list
[list]
url = "http://localhost:{{ branch | hash_port }}"
```

---

## Integration Challenges & Solutions

| Challenge | Solution |
|-----------|----------|
| **Branch naming**: Pool uses `haha/pool/<poolId>/<taskId>` | worktrunk accepts any branch name; template sanitizes for paths |
| **Custom worktree paths**: Pool uses `$poolDir/worktrees/<taskId>` | Use `--path` override or configure template to match |
| **Coordinator/claim logic**: Pool has custom claim/requeue | Keep in pool runner; call `wt switch` on claim |
| **REVISE requeue**: Pool requeues with feedback, increments attempts | On `wt merge` failure, pool runner requeues task; worktree persists for debugging |
| **Capsule ledger**: Pool records every action | Keep capsule recorder; add `wt` command outputs to capsule payload |
| **Dead worker detection**: Pool monitors Start-Job state | `wt list --format=json` shows worktree status; could correlate |
| **Windows paths**: worktrunk is native Windows (Rust) | Native binary, no WSL needed; `--execute` handles cmd/sh |

---

## Migration Plan

### Phase 1: Backend Abstraction (Low Risk)
1. Create `worktrunk-backend.sh` / `worktrunk-backend.ps1` module
2. Implement functions: `wt_create_worktree`, `wt_run_in_worktree`, `wt_merge_task`, `wt_cleanup_task`, `wt_list_status`
3. Keep pool runner logic unchanged; swap backend via config flag
4. Test with existing test suite

### Phase 2: Merge Pipeline (Medium Risk)
1. Replace manual merge + test gate with `wt merge` + pre-merge hooks
2. Map pool runner's REVISE logic to `wt merge` failure handling
3. Preserve capsule ledger recording around `wt` calls

### Phase 3: Agent Launch (Medium Risk)
1. Replace `Start-Job` / `sh -c` with `wt switch --execute`
2. Handle agent-specific launch (Claude Code, Codex, etc.) via `--execute`
3. Use `--format=json` for programmatic result capture

### Phase 4: Advanced Features (Future)
1. PR/MR integration for pool tasks linked to issues
2. CI status in `wt list` for monitoring
3. LLM commit messages for merge commits
4. Interactive picker for manual intervention

---

## Proof-of-Concept Commands

```bash
# 1. Create worktree for task t1 in pool haha-pool-123
wt switch --create --path .haha/pool/haha-pool-123/worktrees/t1 \
    haha/pool/haha-pool-123/t1 --base main

# 2. Run workCommand in worktree
wt switch haha/pool/haha-pool-123/t1 --no-cd \
    --execute sh -- -c "cd '{{ worktree_path }}' && echo one > a.txt"

# 3. Run LLM agent in worktree (Claude Code)
wt switch haha/pool/haha-pool-123/t1 \
    --execute claude -- -p "Implement feature X"

# 4. Merge with test gate (pre-merge hook runs TEST_COMMAND)
TEST_COMMAND="make test" wt merge --branch haha/pool/haha-pool-123/t1 --format=json

# 5. Status
wt list --format=json --branches | jq '.items[] | select(.branch | startswith("haha/pool/"))'

# 6. Cleanup (if merge failed and we want to keep for debugging)
wt remove haha/pool/haha-pool-123/t1 --no-delete-branch
```

---

## Benefits Summary

| Category | Current | With worktrunk |
|----------|---------|----------------|
| **Worktree API** | Manual git commands | Declarative `wt` commands |
| **Path Management** | Hardcoded in pool runner | Template in `.config/wt.toml` |
| **Agent Launch** | Custom subprocess mgmt | `wt switch --execute` with TTY |
| **Merge Pipeline** | Manual + test gate | Declarative (commit→squash→rebase→hooks→merge→cleanup) |
| **Test Gate** | Custom shell command | Pre-merge hook (configurable) |
| **Conflict Handling** | Revert + requeue | Leaves rebase open in worktree |
| **Status/Monitoring** | Custom JSON state | `wt list --json` (git status, CI, PR, summaries) |
| **Hooks** | None | Pre-start, post-start, pre-merge, pre-remove, post-merge |
| **PR/MR Integration** | None | `wt switch pr:123`, CI status in list |
| **LLM Commits** | None | `[commit.generation]` with Claude/Codex/OpenCode |
| **Cross-platform** | bash + PS separate | Single Rust binary (wt.exe) |

---

## Risks

1. **External dependency** - worktrunk binary must be available (installable via `cargo install worktrunk` or release)
2. **Version coupling** - Pool runner must handle worktrunk version differences
3. **Hook approval** - Project hooks require one-time user approval (stored in `approvals.toml`)
4. **Windows TTY** - `--execute` with interactive agents needs proper terminal handling
5. **Learning curve** - Team must learn worktrunk concepts

---

## Conclusion

**worktrunk is a strong complement to the pool runner.** It handles the "git worktree management" layer that the pool runner currently implements manually, adding hooks, merge pipeline, CI integration, and agent launch capabilities.

**Recommended approach:** Incremental backend swap — create a worktrunk backend module, test against existing suite, then migrate merge pipeline and agent launch. The high-level orchestration (DAG, coordinator, REVISE, capsules) stays in the pool runner.

**No blocking issues found** in current implementation — all 61 pool tests pass. Integration is an enhancement, not a fix.