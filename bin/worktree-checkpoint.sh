#!/usr/bin/env bash
# HAHA Worktree Checkpoint Manager
# Save/restore worktree state for agent tasks.
# Part of Headless Agentic Harness Adapter (HAHA) v1.5.1+
# MIT License

set -euo pipefail

# --- Constants ---
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/haha.sh" 2>/dev/null || true  # Load HAHA functions if available

# Default state base (override via HAHA_STATE_BASE)
DEFAULT_STATE_BASE="${HAHA_STATE_BASE:-${HOME}/.haha}"

# --- Helpers ---
_usage() {
  cat <<EOF
Usage:
  $(basename "$0") checkpoint <poolId> <taskId> [--message "..."]
  $(basename "$0") restore <poolId> <taskId>
  $(basename "$0") list <poolId>
  $(basename "$0") delete <poolId> <taskId>

Examples:
  $(basename "$0") checkpoint pool-123 t1 --message "Before review"
  $(basename "$0") restore pool-123 t1
  $(basename "$0") list pool-123
EOF
  exit 1
}

_get_state_base() {
  echo "${HAHA_STATE_BASE:-$DEFAULT_STATE_BASE}"
}

_get_checkpoint_dir() {
  local poolId="$1"
  local state_base="$(_get_state_base)"
  echo "${state_base}/pool/${poolId}/checkpoints"
}

_get_checkpoint_path() {
  local poolId="$1"
  local taskId="$2"
  local checkpoint_dir="$(_get_checkpoint_dir "$poolId")"
  echo "${checkpoint_dir}/${taskId}.json"
}

_get_worktree_dir() {
  local poolId="$1"
  local taskId="$2"
  local state_base="$(_get_state_base)"
  echo "${state_base}/pool/${poolId}/worktrees/${taskId}"
}

# --- Checkpoint Creation ---
_create_checkpoint() {
  local poolId="$1"
  local taskId="$2"
  local message="${3:-}"
  local checkpoint_dir="$(_get_checkpoint_dir "$poolId")"
  local checkpoint_path="$(_get_checkpoint_path "$poolId" "$taskId")"
  local worktree_dir="$(_get_worktree_dir "$poolId" "$taskId")"

  # Ensure checkpoint directory exists
  mkdir -p "$checkpoint_dir"

  # Get git info
  local git_branch git_commit git_status
  if [ -d "$worktree_dir/.git" ] || git -C "$worktree_dir" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    git_branch=$(git -C "$worktree_dir" symbolic-ref --short HEAD 2>/dev/null || echo "unknown")
    git_commit=$(git -C "$worktree_dir" rev-parse HEAD 2>/dev/null || echo "unknown")
    git_status=$(git -C "$worktree_dir" status --porcelain 2>/dev/null || echo "")
  else
    git_branch="unknown"
    git_commit="unknown"
    git_status=""
  fi

  # Get unstaged changes
  local unstaged_changes=()
  if [ -n "$git_status" ]; then
    while IFS= read -r line; do
      if [[ "$line" =~ ^\?\? ]]; then
        unstaged_changes+=("${line#?? }")
      elif [[ "$line" =~ ^[MADRC] ]]; then
        unstaged_changes+=("${line:3}")
      fi
    done <<< "$git_status"
  fi

  # Get metadata from pool state
  local pool_state_path="$(_get_state_base)/pool/${poolId}/pool-state.json"
  local agent="unknown"
  local step="unknown"
  local attempt=0
  if [ -f "$pool_state_path" ]; then
    agent=$(jq -r ".tasks[] | select(.id==\"${taskId}\") | .claimedBy // \"unknown\"" "$pool_state_path" 2>/dev/null || echo "unknown")
    step=$(jq -r ".tasks[] | select(.id==\"${taskId}\") | .state // \"unknown\"" "$pool_state_path" 2>/dev/null || echo "unknown")
    attempt=$(jq -r ".tasks[] | select(.id==\"${taskId}\") | .attempts // 0" "$pool_state_path" 2>/dev/null || echo "0")
  fi

  # Create checkpoint JSON
  local timestamp
  timestamp=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
  local unstaged_json
  unstaged_json=$(printf '%s\n' "${unstaged_changes[@]}" | jq -R . | jq -s . 2>/dev/null || echo "[]")

  jq -n \
    --arg poolId "$poolId" \
    --arg taskId "$taskId" \
    --arg timestamp "$timestamp" \
    --arg git_branch "$git_branch" \
    --arg git_commit "$git_commit" \
    --argjson unstaged_changes "$unstaged_json" \
    --arg agent "$agent" \
    --arg step "$step" \
    --argjson attempt "$attempt" \
    --arg message "$message" \
    '{
      poolId: $poolId,
      taskId: $taskId,
      timestamp: $timestamp,
      gitBranch: $git_branch,
      gitCommit: $git_commit,
      unstagedChanges: $unstaged_changes,
      metadata: {
        agent: $agent,
        step: $step,
        attempt: $attempt,
        message: $message
      }
    }' > "$checkpoint_path"

  # Save git stash (if there are unstaged changes)
  if [ ${#unstaged_changes[@]} -gt 0 ]; then
    git -C "$worktree_dir" stash push --include-untracked --message "HAHA checkpoint: $timestamp" >/dev/null 2>&1 || true
    local stash_hash
    stash_hash=$(git -C "$worktree_dir" rev-parse HEAD@{1} 2>/dev/null || echo "")
    if [ -n "$stash_hash" ]; then
      jq --arg stashHash "$stash_hash" '.stashHash = $stashHash' "$checkpoint_path" > "${checkpoint_path}.tmp" && mv "${checkpoint_path}.tmp" "$checkpoint_path"
    fi
  fi

  echo "Checkpoint saved: $checkpoint_path"
}

# --- Checkpoint Restoration ---
_restore_checkpoint() {
  local poolId="$1"
  local taskId="$2"
  local checkpoint_path="$(_get_checkpoint_path "$poolId" "$taskId")"
  local worktree_dir="$(_get_worktree_dir "$poolId" "$taskId")"

  if [ ! -f "$checkpoint_path" ]; then
    echo "Error: Checkpoint not found: $checkpoint_path" >&2
    exit 1
  fi

  # Load checkpoint
  local git_branch git_commit stash_hash
  git_branch=$(jq -r '.gitBranch' "$checkpoint_path")
  git_commit=$(jq -r '.gitCommit' "$checkpoint_path")
  stash_hash=$(jq -r '.stashHash // ""' "$checkpoint_path")

  # Restore git branch
  if [ "$git_branch" != "unknown" ] && [ "$git_branch" != "null" ]; then
    git -C "$worktree_dir" checkout "$git_branch" >/dev/null 2>&1 || {
      echo "Warning: Failed to checkout branch $git_branch" >&2
    }
  fi

  # Restore git commit
  if [ "$git_commit" != "unknown" ] && [ "$git_commit" != "null" ]; then
    git -C "$worktree_dir" reset --hard "$git_commit" >/dev/null 2>&1 || {
      echo "Warning: Failed to reset to commit $git_commit" >&2
    }
  fi

  # Restore stash (if exists)
  if [ -n "$stash_hash" ]; then
    git -C "$worktree_dir" stash apply "$stash_hash" >/dev/null 2>&1 || {
      echo "Warning: Failed to apply stash $stash_hash" >&2
    }
  fi

  echo "Checkpoint restored: $checkpoint_path"
}

# --- List Checkpoints ---
_list_checkpoints() {
  local poolId="$1"
  local checkpoint_dir="$(_get_checkpoint_dir "$poolId")"

  if [ ! -d "$checkpoint_dir" ]; then
    echo "No checkpoints found for pool: $poolId"
    return
  fi

  echo "Checkpoints for pool $poolId:"
  for checkpoint_path in "$checkpoint_dir"/*.json; do
    if [ -f "$checkpoint_path" ]; then
      local taskId=$(basename "$checkpoint_path" .json)
      local timestamp=$(jq -r '.timestamp' "$checkpoint_path")
      local message=$(jq -r '.metadata.message // ""' "$checkpoint_path")
      echo "  - $taskId: $timestamp ($message)"
    fi
  done
}

# --- Delete Checkpoint ---
_delete_checkpoint() {
  local poolId="$1"
  local taskId="$2"
  local checkpoint_path="$(_get_checkpoint_path "$poolId" "$taskId")"

  if [ ! -f "$checkpoint_path" ]; then
    echo "Error: Checkpoint not found: $checkpoint_path" >&2
    exit 1
  fi

  rm -f "$checkpoint_path"
  echo "Checkpoint deleted: $checkpoint_path"
}

# --- Main ---
# Only run the CLI when executed directly, not when sourced/dot-sourced.
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
case "${1:-}" in
  checkpoint)
    shift
    if [ $# -lt 2 ]; then
      _usage
    fi
    poolId="$1"
    taskId="$2"
    shift 2
    message=""
    while [ $# -gt 0 ]; do
      case "$1" in
        --message)
          message="$2"
          shift 2
          ;;
        *)
          _usage
          ;;
      esac
    done
    _create_checkpoint "$poolId" "$taskId" "$message"
    ;;
  restore)
    if [ $# -lt 2 ]; then
      _usage
    fi
    _restore_checkpoint "$2" "$3"
    ;;
  list)
    if [ $# -lt 1 ]; then
      _usage
    fi
    _list_checkpoints "$2"
    ;;
  delete)
    if [ $# -lt 2 ]; then
      _usage
    fi
    _delete_checkpoint "$2" "$3"
    ;;
  *)
    _usage
    ;;
esac
fi
