#requires -Version 7
# HAHA Agent Memory System
# Persistent memory for agents across tasks and sessions.
# Part of Headless Agentic Harness Adapter (HAHA) v1.5.1+
# MIT License

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# --- Constants ---
$script:ScriptDir = $PSScriptRoot
$script:DefaultMemoryBase = "$env:HAHA_STATE_BASE\memory"
if (-not $script:DefaultMemoryBase) {
    $script:DefaultMemoryBase = Join-Path $env:HOME '.haha\memory'
}

# --- Memory Types ---
$script:MemoryTypeEpisodic = "episodic"
$script:MemoryTypeSemantic = "semantic"
$script:MemoryTypeProcedural = "procedural"
$script:MemoryTypeReflective = "reflective"

# --- Memory File Structure ---
# <memory_base>\<pool_id>\<task_id>\<memory_type>.jsonl
# Each line is a JSON object: {timestamp, content, metadata: {source, confidence, tags}}

# --- Helpers ---
function Get-MemoryDir {
    param(
        [string]$PoolId,
        [string]$TaskId = ""
    )
    $memoryBase = if ($env:HAHA_MEMORY_BASE) { $env:HAHA_MEMORY_BASE } else { $script:DefaultMemoryBase }
    
    if ($TaskId) {
        return Join-Path $memoryBase (Join-Path $PoolId $TaskId)
    } elseif ($PoolId) {
        return Join-Path $memoryBase $PoolId
    } else {
        return $memoryBase
    }
}

function Get-MemoryFile {
    param(
        [string]$PoolId,
        [string]$TaskId,
        [string]$MemoryType
    )
    $memoryDir = Get-MemoryDir -PoolId $PoolId -TaskId $TaskId
    return Join-Path $memoryDir "${MemoryType}.jsonl"
}

function Get-PoolNow {
    return (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
}

# --- Memory Operations ---

function Add-Memory {
    param(
        [Parameter(Mandatory=$true)][string]$PoolId,
        [Parameter(Mandatory=$true)][string]$TaskId,
        [Parameter(Mandatory=$true)][ValidateSet($script:MemoryTypeEpisodic, $script:MemoryTypeSemantic, $script:MemoryTypeProcedural, $script:MemoryTypeReflective)]
        [string]$MemoryType,
        [Parameter(Mandatory=$true)][string]$Content,
        [string]$Source = "agent",
        [double]$Confidence = 0.8,
        [string]$Tags = ""
    )
    
    $memoryFile = Get-MemoryFile -PoolId $PoolId -TaskId $TaskId -MemoryType $MemoryType
    
    # Ensure directory exists
    $memoryDir = [System.IO.Path]::GetDirectoryName($memoryFile)
    if (-not (Test-Path -LiteralPath $memoryDir)) {
        New-Item -ItemType Directory -Path $memoryDir -Force | Out-Null
    }
    
    # Create memory entry
    $timestamp = Get-PoolNow
    $tagsArray = if ($Tags) { $Tags -split ',' } else { @() }
    
    $entry = [ordered]@{
        timestamp = $timestamp
        content = $Content
        metadata = [ordered]@{
            source = $Source
            confidence = $Confidence
            tags = $tagsArray
        }
    }
    
    # Append to memory file
    $entry | ConvertTo-Json -Depth 10 -Compress | Out-File -LiteralPath $memoryFile -Append -Encoding utf8
    
    Write-Host "[$timestamp] Added $MemoryType memory for pool=$PoolId, task=$TaskId"
}

function Get-Memories {
    param(
        [Parameter(Mandatory=$true)][string]$PoolId,
        [Parameter(Mandatory=$true)][string]$TaskId,
        [string]$MemoryType = ""
    )
    
    $memoryDir = Get-MemoryDir -PoolId $PoolId -TaskId $TaskId
    
    if ($MemoryType) {
        $memoryFile = Get-MemoryFile -PoolId $PoolId -TaskId $TaskId -MemoryType $MemoryType
        if (Test-Path -LiteralPath $memoryFile) {
            return Get-Content -LiteralPath $memoryFile -Raw
        }
        return ""
    } else {
        # Get all memory types
        $results = @()
        foreach ($mt in $script:MemoryTypeEpisodic, $script:MemoryTypeSemantic, $script:MemoryTypeProcedural, $script:MemoryTypeReflective) {
            $memoryFile = Get-MemoryFile -PoolId $PoolId -TaskId $TaskId -MemoryType $mt
            if (Test-Path -LiteralPath $memoryFile) {
                $results += "=== $mt ==="
                $results += (Get-Content -LiteralPath $memoryFile -Raw)
                $results += "`n"
            }
        }
        return $results -join "`n"
    }
}

function Search-Memories {
    param(
        [Parameter(Mandatory=$true)][string]$PoolId,
        [string]$TaskId = "",
        [Parameter(Mandatory=$true)][string]$Query,
        [string]$MemoryType = ""
    )
    
    $results = @()
    
    if ($TaskId) {
        # Search in specific task
        $memoryDir = Get-MemoryDir -PoolId $PoolId -TaskId $TaskId
        
        if ($MemoryType) {
            $memoryFile = Get-MemoryFile -PoolId $PoolId -TaskId $TaskId -MemoryType $MemoryType
            if (Test-Path -LiteralPath $memoryFile) {
                $content = Get-Content -LiteralPath $memoryFile -Raw
                $lines = $content -split "`n"
                foreach ($line in $lines) {
                    if ($line -match $Query) {
                        $results += $line
                    }
                }
            }
        } else {
            foreach ($mt in $script:MemoryTypeEpisodic, $script:MemoryTypeSemantic, $script:MemoryTypeProcedural, $script:MemoryTypeReflective) {
                $memoryFile = Get-MemoryFile -PoolId $PoolId -TaskId $TaskId -MemoryType $mt
                if (Test-Path -LiteralPath $memoryFile) {
                    $content = Get-Content -LiteralPath $memoryFile -Raw
                    $lines = $content -split "`n"
                    foreach ($line in $lines) {
                        if ($line -match $Query) {
                            $results += $line
                        }
                    }
                }
            }
        }
    } else {
        # Search across all tasks in pool
        $poolDir = Get-MemoryDir -PoolId $PoolId
        if (Test-Path -LiteralPath $poolDir) {
            $taskDirs = Get-ChildItem -LiteralPath $poolDir -Directory
            foreach ($taskDir in $taskDirs) {
                $taskIdFromDir = $taskDir.Name
                $results += (Search-Memories -PoolId $PoolId -TaskId $taskIdFromDir -Query $Query -MemoryType $MemoryType)
            }
        }
    }
    
    return $results -join "`n"
}

function Get-MemorySummary {
    param(
        [Parameter(Mandatory=$true)][string]$PoolId
    )
    
    $poolDir = Get-MemoryDir -PoolId $PoolId
    
    if (-not (Test-Path -LiteralPath $poolDir)) {
        Write-Host "No memory found for pool: $PoolId"
        return
    }
    
    Write-Host "Memory Summary for Pool: $PoolId"
    Write-Host "===================================="
    
    $taskDirs = Get-ChildItem -LiteralPath $poolDir -Directory
    foreach ($taskDir in $taskDirs) {
        $taskId = $taskDir.Name
        Write-Host "`nTask: $taskId"
        Write-Host "----------------"
        
        foreach ($mt in $script:MemoryTypeEpisodic, $script:MemoryTypeSemantic, $script:MemoryTypeProcedural, $script:MemoryTypeReflective) {
            $memoryFile = Join-Path $taskDir.Name "${mt}.jsonl"
            if (Test-Path -LiteralPath (Join-Path $taskDir.FullName "${mt}.jsonl")) {
                $count = (Get-Content -LiteralPath (Join-Path $taskDir.FullName "${mt}.jsonl") -Raw).Trim() -split "`n" | Where-Object { $_ } | Measure-Object | Select-Object -ExpandProperty Count
                Write-Host "  $mt: $count entries"
            }
        }
    }
}

function Clear-Memories {
    param(
        [Parameter(Mandatory=$true)][string]$PoolId,
        [string]$TaskId = ""
    )
    
    if ($TaskId) {
        $memoryDir = Get-MemoryDir -PoolId $PoolId -TaskId $TaskId
        if (Test-Path -LiteralPath $memoryDir) {
            Remove-Item -LiteralPath "$memoryDir\*.jsonl" -Force -ErrorAction SilentlyContinue
            Write-Host "Cleared memories for pool=$PoolId, task=$TaskId"
        }
    } else {
        $poolDir = Get-MemoryDir -PoolId $PoolId
        if (Test-Path -LiteralPath $poolDir) {
            Remove-Item -LiteralPath "$poolDir\*" -Recurse -Force -ErrorAction SilentlyContinue
            Write-Host "Cleared all memories for pool: $PoolId"
        }
    }
}

# --- Hierarchical Task Decomposition ---

function Add-HierarchicalTask {
    param(
        [Parameter(Mandatory=$true)][string]$PoolId,
        [string]$ParentTaskId = "",
        [Parameter(Mandatory=$true)][string]$TaskId,
        [Parameter(Mandatory=$true)][string]$Description,
        [string]$Dependencies = ""
    )
    
    $stateBase = if ($env:HAHA_STATE_BASE) { $env:HAHA_STATE_BASE } else { "$env:HOME\.haha" }
    $hierarchyFile = Join-Path $stateBase ("pool\${PoolId}\hierarchy.json")
    
    # Ensure directory exists
    $hierarchyDir = [System.IO.Path]::GetDirectoryName($hierarchyFile)
    if (-not (Test-Path -LiteralPath $hierarchyDir)) {
        New-Item -ItemType Directory -Path $hierarchyDir -Force | Out-Null
    }
    
    # Create or update hierarchy
    $hierarchy = @{ tasks = @() }
    if (Test-Path -LiteralPath $hierarchyFile) {
        $hierarchy = Get-Content -LiteralPath $hierarchyFile -Raw | ConvertFrom-Json
    }
    
    # Parse dependencies
    $depsArray = if ($Dependencies) { $Dependencies -split ',' } else { @() }
    
    # Create task entry
    $taskEntry = [ordered]@{
        id = $TaskId
        description = $Description
        parent = $ParentTaskId
        dependencies = $depsArray
        children = @()
        status = "pending"
        createdAt = Get-PoolNow
    }
    
    # Update hierarchy
    if ($ParentTaskId) {
        # Find parent and add as child
        $parent = $hierarchy.tasks | Where-Object { $_.id -eq $ParentTaskId } | Select-Object -First 1
        if ($parent) {
            $parent.children += $taskEntry
        } else {
            # Parent not found, add as root
            $hierarchy.tasks += $taskEntry
        }
    } else {
        # Add as root task
        $hierarchy.tasks += $taskEntry
    }
    
    $hierarchy | ConvertTo-Json -Depth 10 | Out-File -LiteralPath $hierarchyFile -Encoding utf8
    Write-Host "Added hierarchical task: $TaskId (parent: $ParentTaskId)"
}

function Get-Hierarchy {
    param(
        [Parameter(Mandatory=$true)][string]$PoolId
    )
    
    $stateBase = if ($env:HAHA_STATE_BASE) { $env:HAHA_STATE_BASE } else { "$env:HOME\.haha" }
    $hierarchyFile = Join-Path $stateBase ("pool\${PoolId}\hierarchy.json")
    
    if (Test-Path -LiteralPath $hierarchyFile) {
        return Get-Content -LiteralPath $hierarchyFile -Raw | ConvertFrom-Json
    } else {
        return @{ tasks = @() }
    }
}

function Update-TaskStatus {
    param(
        [Parameter(Mandatory=$true)][string]$PoolId,
        [Parameter(Mandatory=$true)][string]$TaskId,
        [Parameter(Mandatory=$true)][string]$Status
    )
    
    $hierarchy = Get-Hierarchy -PoolId $PoolId
    
    # Update status recursively
    $updateStatus = { param($node)
        if ($node.id -eq $TaskId) { $node.status = $Status }
        if ($node.children) {
            foreach ($child in $node.children) {
                & $updateStatus $child
            }
        }
    }
    
    foreach ($task in $hierarchy.tasks) {
        & $updateStatus $task
    }
    
    $stateBase = if ($env:HAHA_STATE_BASE) { $env:HAHA_STATE_BASE } else { "$env:HOME\.haha" }
    $hierarchyFile = Join-Path $stateBase ("pool\${PoolId}\hierarchy.json")
    $hierarchy | ConvertTo-Json -Depth 10 | Out-File -LiteralPath $hierarchyFile -Encoding utf8
    
    Write-Host "Updated status for task $TaskId to: $Status"
}

function Get-Subtasks {
    param(
        [Parameter(Mandatory=$true)][string]$PoolId,
        [Parameter(Mandatory=$true)][string]$ParentTaskId
    )
    
    $hierarchy = Get-Hierarchy -PoolId $PoolId
    $parent = $hierarchy.tasks | Where-Object { $_.id -eq $ParentTaskId } | Select-Object -First 1
    
    if ($parent) {
        return $parent.children
    }
    return @()
}

# --- Module Export ---
if ($MyInvocation.MyCommand.ScriptBlock.Module) {
    Export-ModuleMember -Function \
        Add-Memory, Get-Memories, Search-Memories, Get-MemorySummary, Clear-Memories,
        Add-HierarchicalTask, Get-Hierarchy, Update-TaskStatus, Get-Subtasks
}
