#requires -Version 7
# HAHA Worktree Checkpoint Manager
# Save/restore worktree state for agent tasks.
# Part of Headless Agentic Harness Adapter (HAHA) v1.5.1+
# MIT License

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# --- Constants ---
$script:ScriptDir = $PSScriptRoot
$script:DefaultStateBase = if ($env:HAHA_STATE_BASE) { $env:HAHA_STATE_BASE } else { Join-Path $HOME '.haha' }

# --- Helpers ---
function Get-StateBase {
    return $script:DefaultStateBase
}

function Get-CheckpointDir {
    param([string]$PoolId)
    $stateBase = Get-StateBase
    return Join-Path $stateBase "pool\$PoolId\checkpoints"
}

function Get-CheckpointPath {
    param([string]$PoolId, [string]$TaskId)
    $checkpointDir = Get-CheckpointDir -PoolId $PoolId
    return Join-Path $checkpointDir "$TaskId.json"
}

function Get-WorktreeDir {
    param([string]$PoolId, [string]$TaskId)
    $stateBase = Get-StateBase
    return Join-Path $stateBase "pool\$PoolId\worktrees\$TaskId"
}

$script:ScriptName = Split-Path -Leaf $PSCommandPath
function Show-Usage {
    Write-Host @"
Usage:
  $script:ScriptName checkpoint <poolId> <taskId> [-Message "..."]
  $script:ScriptName restore <poolId> <taskId>
  $script:ScriptName list <poolId>
  $script:ScriptName delete <poolId> <taskId>

Examples:
  $script:ScriptName checkpoint pool-123 t1 -Message "Before review"
  $script:ScriptName restore pool-123 t1
  $script:ScriptName list pool-123
"@
    exit 1
}

# --- Checkpoint Creation ---
function Invoke-WorktreeCheckpoint {
    param(
        [Parameter(Mandatory=$true)][string]$PoolId,
        [Parameter(Mandatory=$true)][string]$TaskId,
        [string]$Message = ""
    )

    $checkpointDir = Get-CheckpointDir -PoolId $PoolId
    $checkpointPath = Get-CheckpointPath -PoolId $PoolId -TaskId $TaskId
    $worktreeDir = Get-WorktreeDir -PoolId $PoolId -TaskId $TaskId

    # Ensure checkpoint directory exists
    if (-not (Test-Path $checkpointDir)) {
        $null = New-Item -ItemType Directory -Path $checkpointDir -Force
    }

    # Get git info
    $gitBranch = "unknown"
    $gitCommit = "unknown"
    $gitStatus = ""
    if (Test-Path (Join-Path $worktreeDir ".git")) {
        try {
            $gitBranch = & git -C $worktreeDir symbolic-ref --short HEAD 2>$null
            if (-not $gitBranch) { $gitBranch = "unknown" }
        } catch { $gitBranch = "unknown" }
        try {
            $gitCommit = & git -C $worktreeDir rev-parse HEAD 2>$null
            if (-not $gitCommit) { $gitCommit = "unknown" }
        } catch { $gitCommit = "unknown" }
        try {
            $gitStatus = & git -C $worktreeDir status --porcelain 2>$null
            if (-not $gitStatus) { $gitStatus = "" }
        } catch { $gitStatus = "" }
    }

    # Get unstaged changes
    $unstagedChanges = @()
    if ($gitStatus) {
        $gitStatus -split "`n" | ForEach-Object {
            if ($_ -match "^\?\? (.+)") {
                $unstagedChanges += $matches[1]
            } elseif ($_ -match "^[MADRC] (.+)") {
                $unstagedChanges += $matches[1]
            }
        }
    }

    # Get metadata from pool state
    $poolStatePath = Join-Path (Get-StateBase) "pool\$PoolId\pool-state.json"
    $agent = "unknown"
    $step = "unknown"
    $attempt = 0
    if (Test-Path $poolStatePath) {
        try {
            $poolState = Get-Content $poolStatePath | ConvertFrom-Json
            $task = $poolState.tasks | Where-Object { $_.id -eq $TaskId } | Select-Object -First 1
            if ($task) {
                $agent = if ($task.claimedBy) { $task.claimedBy } else { "unknown" }
                $step = if ($task.state) { $task.state } else { "unknown" }
                $attempt = if ($task.attempts) { $task.attempts } else { 0 }
            }
        } catch { }
    }

    # Create checkpoint object
    $timestamp = Get-Date -Format "yyyy-MM-ddTHH:mm:ssZ"
    $checkpoint = @{
        poolId = $PoolId
        taskId = $TaskId
        timestamp = $timestamp
        gitBranch = $gitBranch
        gitCommit = $gitCommit
        unstagedChanges = $unstagedChanges
        metadata = @{
            agent = $agent
            step = $step
            attempt = $attempt
            message = $Message
        }
    }

    # Save checkpoint
    $checkpoint | ConvertTo-Json -Depth 6 | Out-File -FilePath $checkpointPath -Encoding utf8

    # Save git stash (if there are unstaged changes)
    if ($unstagedChanges.Count -gt 0) {
        try {
            $stashOutput = & git -C $worktreeDir stash push --include-untracked --message "HAHA checkpoint: $timestamp" 2>$null
            $stashHash = & git -C $worktreeDir rev-parse HEAD@{1} 2>$null
            if ($stashHash) {
                $checkpoint.stashHash = $stashHash
                $checkpoint | ConvertTo-Json -Depth 6 | Out-File -FilePath $checkpointPath -Encoding utf8
            }
        } catch { }
    }

    Write-Host "Checkpoint saved: $checkpointPath"
}

# --- Checkpoint Restoration ---
function Invoke-WorktreeRestore {
    param(
        [Parameter(Mandatory=$true)][string]$PoolId,
        [Parameter(Mandatory=$true)][string]$TaskId
    )

    $checkpointPath = Get-CheckpointPath -PoolId $PoolId -TaskId $TaskId
    $worktreeDir = Get-WorktreeDir -PoolId $PoolId -TaskId $TaskId

    if (-not (Test-Path $checkpointPath)) {
        Write-Error "Checkpoint not found: $checkpointPath"
        exit 1
    }

    # Load checkpoint
    $checkpoint = Get-Content $checkpointPath | ConvertFrom-Json
    $gitBranch = $checkpoint.gitBranch
    $gitCommit = $checkpoint.gitCommit
    $stashHash = $checkpoint.stashHash

    # Restore git branch
    if ($gitBranch -and $gitBranch -ne "unknown") {
        try {
            & git -C $worktreeDir checkout $gitBranch 2>$null
        } catch {
            Write-Warning "Failed to checkout branch $gitBranch"
        }
    }

    # Restore git commit
    if ($gitCommit -and $gitCommit -ne "unknown") {
        try {
            & git -C $worktreeDir reset --hard $gitCommit 2>$null
        } catch {
            Write-Warning "Failed to reset to commit $gitCommit"
        }
    }

    # Restore stash (if exists)
    if ($stashHash) {
        try {
            & git -C $worktreeDir stash apply $stashHash 2>$null
        } catch {
            Write-Warning "Failed to apply stash $stashHash"
        }
    }

    Write-Host "Checkpoint restored: $checkpointPath"
}

# --- List Checkpoints ---
function Get-WorktreeCheckpointList {
    param([string]$PoolId)

    $checkpointDir = Get-CheckpointDir -PoolId $PoolId
    if (-not (Test-Path $checkpointDir)) {
        Write-Host "No checkpoints found for pool: $PoolId"
        return
    }

    Write-Host "Checkpoints for pool ${PoolId}:"
    Get-ChildItem -Path $checkpointDir -Filter "*.json" | ForEach-Object {
        $taskId = $_.BaseName
        $checkpoint = Get-Content $_.FullName | ConvertFrom-Json
        Write-Host "  - ${taskId}: $($checkpoint.timestamp) ($($checkpoint.metadata.message))"
    }
}

# --- Delete Checkpoint ---
function Remove-WorktreeCheckpoint {
    param(
        [Parameter(Mandatory=$true)][string]$PoolId,
        [Parameter(Mandatory=$true)][string]$TaskId
    )

    $checkpointPath = Get-CheckpointPath -PoolId $PoolId -TaskId $TaskId
    if (-not (Test-Path $checkpointPath)) {
        Write-Error "Checkpoint not found: $checkpointPath"
        exit 1
    }

    Remove-Item -Path $checkpointPath -Force
    Write-Host "Checkpoint deleted: $checkpointPath"
}

# --- Main ---
# Only run the CLI when executed directly, not when dot-sourced.
if ($MyInvocation.InvocationName -ne '.') {
$command = if ($args.Count -gt 0) { $args[0] } else { "" }

switch ($command) {
    "checkpoint" {
        if ($args.Count -lt 3) { Show-Usage }
        $PoolId = $args[1]
        $TaskId = $args[2]
        $Message = ""
        for ($i = 3; $i -lt $args.Count; $i++) {
            if ($args[$i] -eq "-Message") {
                $Message = $args[$i + 1]
                $i++
            }
        }
        Invoke-WorktreeCheckpoint -PoolId $PoolId -TaskId $TaskId -Message $Message
    }
    "restore" {
        if ($args.Count -lt 3) { Show-Usage }
        Invoke-WorktreeRestore -PoolId $args[1] -TaskId $args[2]
    }
    "list" {
        if ($args.Count -lt 2) { Show-Usage }
        Get-WorktreeCheckpointList -PoolId $args[1]
    }
    "delete" {
        if ($args.Count -lt 3) { Show-Usage }
        Remove-WorktreeCheckpoint -PoolId $args[1] -TaskId $args[2]
    }
    default {
        Show-Usage
    }
}
}
