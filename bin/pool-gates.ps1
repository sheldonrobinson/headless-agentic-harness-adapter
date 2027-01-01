#requires -Version 7
# HAHA Multi-Stage Gates
# Extends pool-runner with sequential validation gates (lint → test → review → merge).
# Part of Headless Agentic Harness Adapter (HAHA) v1.5.1+
# MIT License

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# --- Constants ---
$script:ScriptDir = $PSScriptRoot
$script:GateTypeCommand = "command"
$script:GateTypeAgent = "agent"
$script:GateTypeManual = "manual"

$script:GateStatusPending = "pending"
$script:GateStatusRunning = "running"
$script:GateStatusPassed = "passed"
$script:GateStatusFailed = "failed"
$script:GateStatusSkipped = "skipped"

# --- Helpers ---
function Get-PoolNow {
    return (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
}

function Write-GateLog {
    param(
        [string]$PoolId,
        [string]$TaskId,
        [string]$GateName,
        [string]$Message
    )
    $timestamp = Get-PoolNow
    Write-Host "[$timestamp] [Pool:$PoolId] [Task:$TaskId] [Gate:$GateName] $Message"
}

# --- Gate Execution ---
function Invoke-PoolGate {
    param(
        [Parameter(Mandatory=$true)][string]$PoolDir,
        [Parameter(Mandatory=$true)][string]$PoolId,
        [Parameter(Mandatory=$true)][string]$TaskId,
        [Parameter(Mandatory=$true)][object]$Gate
    )

    $worktreeDir = Join-Path $PoolDir "worktrees\$TaskId"
    $gateName = if ($Gate.name) { $Gate.name } else { "unnamed" }
    $gateType = if ($Gate.type) { $Gate.type } else { $script:GateTypeCommand }
    $gateCommand = $Gate.command
    $gateHarness = $Gate.harness
    $gateFailOnError = if ($Gate.failOnError -ne $null) { $Gate.failOnError } else { $true }
    $gateTimeout = if ($Gate.timeoutSeconds) { $Gate.timeoutSeconds } else { 300 }

    Write-GateLog -PoolId $PoolId -TaskId $TaskId -GateName $gateName -Message "Starting gate (type=$gateType)"

    switch ($gateType) {
        $script:GateTypeCommand {
            if ([string]::IsNullOrEmpty($gateCommand)) {
                Write-GateLog -PoolId $PoolId -TaskId $TaskId -GateName $gateName -Message "ERROR: No command specified"
                return 1
            }
            try {
                $process = Start-Process -FilePath "sh" -ArgumentList "-c`, `$gateCommand" -WorkingDirectory $worktreeDir -NoNewWindow -PassThru
                $process.WaitForExit($gateTimeout * 1000)
                if ($process.ExitCode -ne 0) {
                    Write-GateLog -PoolId $PoolId -TaskId $TaskId -GateName $gateName -Message "FAILED (exit code: $($process.ExitCode))"
                    if ($gateFailOnError) {
                        return 1
                    } else {
                        Write-GateLog -PoolId $PoolId -TaskId $TaskId -GateName $gateName -Message "Warning: Command failed but failOnError=false"
                        return 0
                    }
                } else {
                    Write-GateLog -PoolId $PoolId -TaskId $TaskId -GateName $gateName -Message "PASSED"
                    return 0
                }
            } catch {
                Write-GateLog -PoolId $PoolId -TaskId $TaskId -GateName $gateName -Message "ERROR: $($_.Exception.Message)"
                return 1
            }
        }
        $script:GateTypeAgent {
            if ([string]::IsNullOrEmpty($gateHarness)) {
                Write-GateLog -PoolId $PoolId -TaskId $TaskId -GateName $gateName -Message "ERROR: No harness specified"
                return 1
            }
            $gatePrompt = "Review the changes in this worktree for task $TaskId. Focus on: $gateCommand"
            try {
                if (-not (Get-Command Invoke-HahaHarnessAdapterRun -ErrorAction SilentlyContinue)) {
                    . (Join-Path $script:ScriptDir "haha-harness-adapter.ps1")
                }
                $result = Invoke-HahaHarnessAdapterRun -Harness $gateHarness -Task $gatePrompt -MaxIterations 1 -MaxRetries 1 -WorkGuidelines "" -ReviewGuidelines "" -Prefix "gate-$PoolId-$TaskId-$gateName" -Tier "ultra" -MaxParallel 0 -TimeoutSeconds 300
                if (-not $result.success) {
                    Write-GateLog -PoolId $PoolId -TaskId $TaskId -GateName $gateName -Message "FAILED (agent review)"
                    return 1
                }
                Write-GateLog -PoolId $PoolId -TaskId $TaskId -GateName $gateName -Message "PASSED"
                return 0
            } catch {
                Write-GateLog -PoolId $PoolId -TaskId $TaskId -GateName $gateName -Message "ERROR: $($_.Exception.Message)"
                return 1
            }
        }
        $script:GateTypeManual {
            Write-GateLog -PoolId $PoolId -TaskId $TaskId -GateName $gateName -Message "PENDING manual approval"
            return 2
        }
        default {
            Write-GateLog -PoolId $PoolId -TaskId $TaskId -GateName $gateName -Message "ERROR: Unknown gate type: $gateType"
            return 1
        }
    }
}

# --- Run All Gates for a Task ---
function Invoke-PoolGates {
    param(
        [Parameter(Mandatory=$true)][string]$PoolDir,
        [Parameter(Mandatory=$true)][string]$PoolId,
        [Parameter(Mandatory=$true)][string]$TaskId,
        [Parameter(Mandatory=$true)][array]$Gates
    )

    if ($Gates.Count -eq 0) {
        Write-GateLog -PoolId $PoolId -TaskId $TaskId -GateName "gates" -Message "No gates configured, skipping"
        return 0
    }

    $passed = 0
    $failed = 0
    $manual = 0

    for ($i = 0; $i -lt $Gates.Count; $i++) {
        $gate = $Gates[$i]
        $gateName = if ($gate.name) { $gate.name } else { "unnamed" }
        Write-GateLog -PoolId $PoolId -TaskId $TaskId -GateName $gateName -Message "Running gate $($i+1)/$($Gates.Count)"

        $result = Invoke-PoolGate -PoolDir $PoolDir -PoolId $PoolId -TaskId $TaskId -Gate $gate
        if ($result -eq 0) {
            $passed++
        } elseif ($result -eq 2) {
            $manual++
            break
        } else {
            $failed++
            break
        }
    }

    if ($manual -gt 0) {
        Write-GateLog -PoolId $PoolId -TaskId $TaskId -GateName "gates" -Message "Manual approval required"
        return 2
    } elseif ($failed -gt 0) {
        Write-GateLog -PoolId $PoolId -TaskId $TaskId -GateName "gates" -Message "FAILED ($failed/$($Gates.Count) gates failed)"
        return 1
    } else {
        Write-GateLog -PoolId $PoolId -TaskId $TaskId -GateName "gates" -Message "PASSED ($passed/$($Gates.Count) gates passed)"
        return 0
    }
}

# --- Validate Gates in Manifest ---
function Test-PoolManifestGates {
    param([Parameter(Mandatory=$true)][object]$Manifest)

    if (-not $Manifest.tasks) {
        return $true
    }

    foreach ($task in $Manifest.tasks) {
        # Check if task has gates property and it's not null/empty
        $gates = $null
        if ($task.PSObject.Properties.Name -contains 'gates') {
            $gates = $task.gates
        }
        if ($null -eq $gates -or $gates.Count -eq 0) {
            continue
        }
        foreach ($gate in $gates) {
            if ([string]::IsNullOrEmpty($gate.name)) {
                Write-Error "Gate in task $($task.id) has no name"
                return $false
            }
            switch ($gate.type) {
                $script:GateTypeCommand {
                    if ([string]::IsNullOrEmpty($gate.command)) {
                        Write-Error "Command gate '$($gate.name)' in task $($task.id) has no command"
                        return $false
                    }
                }
                $script:GateTypeAgent {
                    if ([string]::IsNullOrEmpty($gate.harness)) {
                        Write-Error "Agent gate '$($gate.name)' in task $($task.id) has no harness"
                        return $false
                    }
                }
                $script:GateTypeManual {
                    # No validation needed
                }
                default {
                    Write-Error "Unknown gate type '$($gate.type)' in gate '$($gate.name)' (task $($task.id))"
                    return $false
                }
            }
        }
    }

    return $true
}

# --- Public API ---
function Invoke-TaskGates {
    param(
        [Parameter(Mandatory=$true)][string]$PoolDir,
        [Parameter(Mandatory=$true)][string]$PoolId,
        [Parameter(Mandatory=$true)][string]$TaskId,
        [Parameter(Mandatory=$true)][object]$Manifest
    )

    # Extract gates for this task
    $task = $Manifest.tasks | Where-Object { $_.id -eq $TaskId } | Select-Object -First 1
    $gates = if ($task.gates) { $task.gates } else { @() }

    if ($gates.Count -eq 0) {
        # Fall back to testCommand if no gates are defined
        if (-not [string]::IsNullOrEmpty($task.testCommand)) {
            $gates = @({
                name = "testCommand"
                type = "command"
                command = $task.testCommand
                failOnError = $true
            })
        }
    }

    return (Invoke-PoolGates -PoolDir $PoolDir -PoolId $PoolId -TaskId $TaskId -Gates $gates)
}

function Test-ManifestGates {
    param([Parameter(Mandatory=$true)][object]$Manifest)
    return (Test-PoolManifestGates -Manifest $Manifest)
}

# Alias for backward compatibility
Set-Alias -Name Test-ManifestGates -Value Test-PoolManifestGates -Scope Script
