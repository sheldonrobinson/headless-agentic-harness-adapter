<#>
.SYNOPSIS
    haha-harness-adapter.ps1 - Haha Loop Headless Agentic Harness Adapter (PowerShell)
.DESCRIPTION
    A headless agentic harness adapter that wraps the Haha Loop with harness catalog
    integration. Instead of specifying individual worker/reviewer/monitor model+provider+agent
    parameters, you specify a single harness key (e.g. 'bifrost/goose/nvidia') and the adapter
    resolves everything from the dynamic harness catalog.

    Designed for headless / unattended operation: no TTY required, runs fully via CLI or MCP.
#>

#Requires -Version 5.1
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:AdapterName = 'haha-harness-adapter'
$script:AdapterVersion = '1.0.0'

# --- ADAPTER CONFIG -----------------------------------------------------------
# Default harness used when none is specified.
$script:DefaultHarness = 'anthropic/claude-code'

# --- CORE: Read a variable from the host script scope with a fallback ---------
# The adapter is dot-sourced into the Haha engine's scope (or loaded inside a
# Start-Job worker that evaluates the engine first). This helper reads engine
# configuration without tripping strict mode when a variable is absent.
function Get-AdapterVar {
    param([string]$Name, $Default)
    $v = Get-Variable -Name $Name -Scope Script -ErrorAction SilentlyContinue
    if ($null -ne $v -and $null -ne $v.Value -and "$($v.Value)" -ne '') { return $v.Value }
    return $Default
}

# --- CORE: Resolve harness to worker/reviewer/monitor settings ----------------
function Resolve-HarnessSettings {
    param(
        [string]$Harness,
        [string]$DefaultTier = 'ultra'
    )
    if (-not $Harness) { $Harness = $script:DefaultHarness }

    $resolved = Resolve-HarnessName -Harness $Harness
    if (-not $resolved) {
        Write-Host "[ERROR] Unknown harness: $Harness" -ForegroundColor Red
        return $null
    }

    $spec = Resolve-ProfileSpec -ProfileValue "$resolved|$DefaultTier"
    if (-not $spec) {
        Write-Host "[ERROR] Cannot resolve harness spec: $Harness|$DefaultTier" -ForegroundColor Red
        return $null
    }

    return @{
        Harness          = $resolved
        Tier             = $spec.Tier
        Agent            = $spec.Agent
        WorkerModel      = $spec.WorkerModel
        WorkerProvider   = $spec.WorkerProvider
        ReviewerModel    = $spec.ReviewerModel
        ReviewerProvider = $spec.ReviewerProvider
        MonitorModel     = $spec.MonitorModel
        MonitorProvider  = $spec.MonitorProvider
    }
}

# --- ADAPTER RUN: Headless Haha Loop ----------------------------------------
function Invoke-RalphHarnessAdapterRun {
    param(
        [string]$Task,
        [string]$Harness = $script:DefaultHarness,
        [int]$MaxIterations = 10,
        [int]$MaxAutonomousRetries = 3,
        [string]$WorkGuidelines = '',
        [string]$ReviewGuidelines = '',
        [string]$SessionId = ''
    )

    $settings = Resolve-HarnessSettings -Harness $Harness
    if (-not $settings) {
        return @{ success = $false; error = "Unknown harness: $Harness" }
    }

    if (-not $SessionId) { $SessionId = "haha-adapter-$(Get-Date -Format 'yyyyMMddHHmmss')" }

    # Goal-tree decision model configuration: the dedicated Haha_GOAL_DECISION_*
    # environment variables own this model; it never reads Haha_DECISION_*.
    $dmModel = Get-AdapterVar 'DecisionModel' $settings.WorkerModel
    $dmProvider = Get-AdapterVar 'DecisionProvider' $settings.WorkerProvider
    $dmAgent = Get-AdapterVar 'DecisionAgent' $settings.Agent
    $dmStrategy = Get-AdapterVar 'DecisionStrategy' 'goal-tree'

    Write-Host "[ADAPTER] Harness: $($settings.Harness) | Tier: $($settings.Tier) | Agent: $($settings.Agent)" -ForegroundColor Cyan
    Write-Host "[ADAPTER] Worker: $($settings.WorkerModel) via $($settings.WorkerProvider)/$($settings.Agent)" -ForegroundColor Cyan
    Write-Host "[ADAPTER] Reviewer: $($settings.ReviewerModel) via $($settings.ReviewerProvider)" -ForegroundColor Cyan
    Write-Host "[ADAPTER] Session: $SessionId" -ForegroundColor Cyan

    # Initialize the Haha session
    Set-Task -SessionId $SessionId -Task $Task
    Set-Config -SessionId $SessionId `
        -WorkerModel $settings.WorkerModel -WorkerProvider $settings.WorkerProvider -WorkerAgent $settings.Agent `
        -ReviewerModel $settings.ReviewerModel -ReviewerProvider $settings.ReviewerProvider -ReviewerAgent $settings.Agent `
        -MonitorModel $settings.MonitorModel -MonitorProvider $settings.MonitorProvider -MonitorAgent $settings.Agent `
        -MaxIterations $MaxIterations -CrossModelEnforced $true `
        -WorkGuidelines $WorkGuidelines -ReviewGuidelines $ReviewGuidelines `
        -InitialBackoff 5 -ThrottleDelay 0 -MaxRetries 3 `
        -DecisionModel $dmModel -DecisionProvider $dmProvider -DecisionAgent $dmAgent -DecisionStrategy $dmStrategy `
        -DecisionMode 'off' -DecisionServiceProvider '' -DecisionServiceModel ''

    $feedback = ''
    $maxIter = $MaxIterations

    for ($i = 1; $i -le $maxIter; $i++) {
        Write-Host "`n=== Iteration $i / $MaxIterations ===" -ForegroundColor Gray

        # Monitor Work stage
        $monitorWork = Invoke-RalphMonitorStage -SessionId $SessionId -Stage 'work' -Iteration $i -Task $Task -Feedback $feedback -Guidelines $WorkGuidelines
        if ($monitorWork.interrupted) {
            Write-Host "[ADAPTER] INTERRUPTED at WORK stage: $($monitorWork.reason)" -ForegroundColor Yellow
            $resolved = $false
            for ($attempt = 1; $attempt -le $MaxAutonomousRetries; $attempt++) {
                Write-Host "[ADAPTER] Auto-resolve attempt $attempt/$MaxAutonomousRetries" -ForegroundColor Cyan
                Add-RalphHint -SessionId $SessionId -Text "Proceed with the work despite the previous interrupt." -Type 'guidance' -Source 'autonomous-resolver' | Out-Null
                $monitorWork = Invoke-RalphMonitorStage -SessionId $SessionId -Stage 'work' -Iteration $i -Task $Task -Feedback $feedback -Guidelines $WorkGuidelines
                if (-not $monitorWork.interrupted) { $resolved = $true; break }
            }
            if (-not $resolved) {
                Write-Host "[ADAPTER] Failed to resolve WORK-stage interrupt after $MaxAutonomousRetries attempts." -ForegroundColor Red
                return @{ success = $false; interrupted = $true; stage = 'work'; reason = $monitorWork.reason; sessionId = $SessionId; iteration = $i }
            }
            $monitorWork = Invoke-RalphMonitorStage -SessionId $SessionId -Stage 'work' -Iteration $i -Task $Task -Feedback $feedback -Guidelines $WorkGuidelines
            if ($monitorWork.interrupted) {
                Write-Host "[ADAPTER] Still interrupted at WORK stage." -ForegroundColor Red
                return @{ success = $false; interrupted = $true; stage = 'work'; reason = $monitorWork.reason; sessionId = $SessionId; iteration = $i }
            }
        }

        # Worker
        $workerOutput = Call-WorkerLlm -Task $Task -Feedback $feedback -Iteration $i -SessionId $SessionId `
            -WorkerModel $settings.WorkerModel -WorkerProvider $settings.WorkerProvider -WorkerAgent $settings.Agent `
            -WorkGuidelines $WorkGuidelines -IsExisting ($i -gt 1) -Hints $monitorWork.hintText

        if ($workerOutput -like 'RATE_LIMIT_EXCEEDED*' -or (-not $workerOutput)) {
            Write-Host "[ADAPTER] WORK rate limit on iteration $i" -ForegroundColor Yellow
            $resolved = $false
            for ($attempt = 1; $attempt -le $MaxAutonomousRetries; $attempt++) {
                Add-RalphHint -SessionId $SessionId -Text "Retry the work after a rate limit." -Type 'guidance' -Source 'autonomous-resolver' | Out-Null
                Start-Sleep -Seconds 5
                $workerOutput = Call-WorkerLlm -Task $Task -Feedback $feedback -Iteration $i -SessionId $SessionId `
                    -WorkerModel $settings.WorkerModel -WorkerProvider $settings.WorkerProvider -WorkerAgent $settings.Agent `
                    -WorkGuidelines $WorkGuidelines -IsExisting ($i -gt 1)
                if (-not ($workerOutput -like 'RATE_LIMIT_EXCEEDED*') -and $workerOutput) { $resolved = $true; break }
            }
            if (-not $resolved) {
                Write-Host "[ADAPTER] WORK phase failed after $MaxAutonomousRetries attempts." -ForegroundColor Red
                return @{ success = $false; stage = 'work'; reason = 'rate limit'; sessionId = $SessionId; iteration = $i }
            }
        }

        $workOutFile = Get-StateFile -SessionId $SessionId -FileName "work.iteration_$i.out"
        $workerOutput | Out-File -FilePath $workOutFile -Encoding UTF8

        $parsed = Parse-WorkerOutput -Output $workerOutput -OutputFile $workOutFile `
            -MonitorModel $settings.MonitorModel -MonitorProvider $settings.MonitorProvider -MonitorAgent $settings.Agent -SessionId $SessionId
        $work = $parsed.work; $summary = $parsed.summary
        if (-not $work -or -not $summary) {
            Write-Host "[ADAPTER] WORK phase failed: could not parse output." -ForegroundColor Red
            return @{ success = $false; stage = 'work'; reason = 'parse error'; sessionId = $SessionId; iteration = $i }
        }

        Set-Work -SessionId $SessionId -Work $work -Summary $summary -Iteration $i
        Write-Host "Work submitted. Summary: $summary" -ForegroundColor Green

        # Monitor Review stage
        $monitorReview = Invoke-RalphMonitorStage -SessionId $SessionId -Stage 'review' -Iteration $i -Task $Task -Work $work -Summary $summary -Feedback $feedback -Guidelines $ReviewGuidelines
        if ($monitorReview.interrupted) {
            Write-Host "[ADAPTER] INTERRUPTED at REVIEW stage: $($monitorReview.reason)" -ForegroundColor Yellow
            $resolved = $false
            for ($attempt = 1; $attempt -le $MaxAutonomousRetries; $attempt++) {
                Add-RalphHint -SessionId $SessionId -Text "Proceed with the review despite the previous interrupt." -Type 'guidance' -Source 'autonomous-resolver' | Out-Null
                $monitorReview = Invoke-RalphMonitorStage -SessionId $SessionId -Stage 'review' -Iteration $i -Task $Task -Work $work -Summary $summary -Feedback $feedback -Guidelines $ReviewGuidelines
                if (-not $monitorReview.interrupted) { $resolved = $true; break }
            }
            if (-not $resolved) {
                Write-Host "[ADAPTER] Failed to resolve REVIEW-stage interrupt after $MaxAutonomousRetries attempts." -ForegroundColor Red
                return @{ success = $false; interrupted = $true; stage = 'review'; reason = $monitorReview.reason; sessionId = $SessionId; iteration = $i }
            }
            $monitorReview = Invoke-RalphMonitorStage -SessionId $SessionId -Stage 'review' -Iteration $i -Task $Task -Work $work -Summary $summary -Feedback $feedback -Guidelines $ReviewGuidelines
            if ($monitorReview.interrupted) {
                Write-Host "[ADAPTER] Still interrupted at REVIEW stage." -ForegroundColor Red
                return @{ success = $false; interrupted = $true; stage = 'review'; reason = $monitorReview.reason; sessionId = $SessionId; iteration = $i }
            }
        }

        # Reviewer
        $reviewResult = Invoke-RalphReview -Task $Task -Work $work -Summary $summary -Feedback $feedback -Iteration $i -SessionId $SessionId `
            -ReviewerModel $settings.ReviewerModel -ReviewerProvider $settings.ReviewerProvider -ReviewerAgent $settings.Agent `
            -ReviewGuidelines $ReviewGuidelines -IsExisting ($i -gt 1) -Hints $monitorReview.hintText

        if ($reviewResult.failed) {
            Write-Host "[ADAPTER] REVIEW phase failed on iteration $i." -ForegroundColor Yellow
            $resolved = $false
            for ($attempt = 1; $attempt -le $MaxAutonomousRetries; $attempt++) {
                Add-RalphHint -SessionId $SessionId -Text "Retry the review after a rate limit." -Type 'guidance' -Source 'autonomous-resolver' | Out-Null
                Start-Sleep -Seconds 5
                $reviewResult = Invoke-RalphReview -Task $Task -Work $work -Summary $summary -Feedback $feedback -Iteration $i -SessionId $SessionId `
                    -ReviewerModel $settings.ReviewerModel -ReviewerProvider $settings.ReviewerProvider -ReviewerAgent $settings.Agent `
                    -ReviewGuidelines $ReviewGuidelines -IsExisting ($i -gt 1) -Hints $monitorReview.hintText
                if (-not $reviewResult.failed) { $resolved = $true; break }
            }
            if (-not $resolved) {
                Write-Host "[ADAPTER] REVIEW phase failed after $MaxAutonomousRetries attempts." -ForegroundColor Red
                return @{ success = $false; stage = 'review'; reason = 'rate limit'; sessionId = $SessionId; iteration = $i }
            }
        }

        $decision = $reviewResult.decision; $feedback = $reviewResult.feedback
        if ($decision -ne 'SHIP' -and $decision -ne 'REVISE') {
            Write-Host "[ADAPTER] Invalid review decision: $decision" -ForegroundColor Red
            return @{ success = $false; stage = 'review'; reason = "invalid decision: $decision"; sessionId = $SessionId; iteration = $i }
        }

        Set-Review -SessionId $SessionId -Decision $decision -Feedback $feedback -Iteration $i

        # --- Decision Model Phase (goal tree node evaluation) ---
        $dmParsed = Call-DecisionModel -Task $task -Work $work -Summary $summary -Feedback $feedback -Iteration $i `
            -SessionId $SessionId -DecisionModel $dmModel -DecisionProvider $dmProvider -DecisionAgent $dmAgent `
            -DecisionStrategy $dmStrategy -IsExisting ($i -gt 1)
        $decisionModelResult = $dmParsed.decision
        $decisionReasoning = $dmParsed.reasoning
        $decisionChildNodes = $dmParsed.childNodes
        Set-Decision -SessionId $SessionId -Decision $decisionModelResult -Reasoning $decisionReasoning -ChildNodes $decisionChildNodes -Iteration $i
        Write-Host "Decision Model: $decisionModelResult" -ForegroundColor Cyan
        if ($decisionReasoning) { Write-Host "Reasoning: $decisionReasoning" }
        if ($decisionChildNodes) { Write-Host "Child Nodes: $decisionChildNodes" }

        if ($decisionModelResult -eq 'COMPLETE') {
            Write-Host "`n=== COMPLETE after $i iteration(s) (goal tree decision: COMPLETE) ===" -ForegroundColor Green
            return @{ success = $true; decision = 'COMPLETE'; sessionId = $SessionId; iterations = $i; feedback = $feedback }
        }
        if ($decisionModelResult -eq 'REVISIT' -or $decisionModelResult -eq 'INDETERMINATE') {
            # Update the task with decision info from session/history, continue running
            $updatedTask = Update-TaskForRevisit -SessionId $SessionId -Task $task -Reasoning $decisionReasoning -ChildNodes $decisionChildNodes -Iteration $i
            $task = $updatedTask
            Set-Task -SessionId $SessionId -Task $task
            if ($decisionReasoning) { $feedback = $decisionReasoning }
            if ($decisionModelResult -eq 'REVISIT') {
                Write-Host ">> REVISIT - Task updated. Continue running task updated with information from session/history." -ForegroundColor Yellow
            }
            else {
                Write-Host ">> INDETERMINATE - Insufficient information to decide. Child nodes added to gather more information." -ForegroundColor Yellow
            }
            continue
        }

        # No goal-tree decision available (empty parse): fall back to the reviewer result.
        if ($decision -eq 'SHIP') {
            Write-Host "`n=== TASK SHIPPED after $i iteration(s) ===" -ForegroundColor Green
            return @{ success = $true; decision = 'SHIP'; sessionId = $SessionId; iterations = $i; feedback = $feedback }
        }

        # REVISE: feedback goes back to worker for next iteration
        Write-Host "REVISE. Feedback: $feedback" -ForegroundColor Yellow
    }

    Write-Host "[ADAPTER] Max iterations ($MaxIterations) reached without SHIP." -ForegroundColor Yellow
    return @{ success = $false; reason = 'max iterations reached'; sessionId = $SessionId; iterations = $maxIter }
}

# --- EXPORT -----------------------------------------------------------------
function Invoke-HahaHarnessAdapterRunMulti {
    param(
        [string[]]$Harnesses = @($script:DefaultHarness),
        [string]$Task,
        [int]$MaxIterations = 10,
        [int]$MaxAutonomousRetries = 3,
        [string]$WorkGuidelines = '',
        [string]$ReviewGuidelines = '',
        [string]$SessionIdPrefix = ''
    )

    # Validate all harnesses first
    foreach ($h in $Harnesses) {
        $test = Resolve-HarnessSettings -Harness $h
        if (-not $test) {
            return @{ success = $false; error = "Unknown harness: $h" }
        }
    }

    if (-not $SessionIdPrefix) { $SessionIdPrefix = "haha-adapter-multi-$(Get-Date -Format 'yyyyMMddHHmmss')" }

    # Resolve the paths each child job needs: the full Haha engine (evaluated
    # without its main entry point), this adapter, the state base directory and
    # the engine's ScriptDir assignment line (pinned for the job runspace).
    $hahaPath = Join-Path (Get-AdapterVar 'ScriptDir' (Split-Path -Parent $PSCommandPath)) 'haha.ps1'
    $adapterPath = $PSCommandPath
    $stateBase = Get-AdapterVar 'RalphStateBase' $env:Haha_STATE_BASE
    $scriptDirLine = '$script:ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path'
    $realScriptDir = Split-Path -Parent $hahaPath

    $jobs = @()
    $i = 0
    foreach ($h in $Harnesses) {
        $sessionId = "$SessionIdPrefix-$i"
        $job = Start-Job -ScriptBlock {
            param($Task, $SessionId, $Harness, $MaxIterations, $MaxAutonomousRetries, $WorkGuidelines, $ReviewGuidelines, $HahaPath, $AdapterPath, $StateBase, $ScriptDirLine, $RealScriptDir)
            $env:Haha_STATE_BASE = $StateBase
            # Load the Haha engine functions without running its main entry point.
            $source = Get-Content $HahaPath -Raw
            $marker = '# MAIN ENTRY POINT'
            $cut = $source.IndexOf($marker)
            if ($cut -lt 0) { throw 'Could not locate the MAIN ENTRY POINT marker in haha.ps1' }
            $prefix = $source.Substring(0, $cut)
            if ($prefix.Contains($ScriptDirLine)) {
                $prefix = $prefix.Replace($ScriptDirLine, "`$script:ScriptDir = '" + $RealScriptDir.Replace("'", "''") + "'")
            }
            Invoke-Expression $prefix
            # Load the adapter (Export-ModuleMember is guarded for dot-sourcing).
            . $AdapterPath
            Invoke-RalphHarnessAdapterRun -Task $Task -Harness $Harness -MaxIterations $MaxIterations `
                -MaxAutonomousRetries $MaxAutonomousRetries -WorkGuidelines $WorkGuidelines `
                -ReviewGuidelines $ReviewGuidelines -SessionId $SessionId
        } -ArgumentList $Task, $sessionId, $h, $MaxIterations, $MaxAutonomousRetries, $WorkGuidelines, $ReviewGuidelines, $hahaPath, $adapterPath, $stateBase, $scriptDirLine, $realScriptDir

        $jobs += @{ Job = $job; Harness = $h; SessionId = $sessionId }
        $i++
    }

    # Wait for all jobs to complete
    $results = @()
    foreach ($j in $jobs) {
        Wait-Job -Job $j.Job
        $jobOutput = @(Receive-Job -Job $j.Job)
        Remove-Job -Job $j.Job
        $resultObj = $null
        foreach ($r in $jobOutput) {
            if ($r -is [System.Collections.IDictionary]) { $resultObj = $r; break }
        }
        if (-not $resultObj) { $resultObj = @{ success = $false; error = 'no result returned from harness job' } }
        $results += [ordered]@{
            Harness   = $j.Harness
            SessionId = $j.SessionId
            Result    = $resultObj
        }
    }

    $succeeded = @($results | Where-Object { $_.Result.success })
    $allSucceeded = ($succeeded.Count -eq $results.Count)

    return @{
        success               = $allSucceeded
        totalHarnesses        = $results.Count
        succeededHarnesses    = $succeeded.Count
        results               = $results
    }
}

# Export only when loaded as a real module; dot-sourced contexts (MCP handlers,
# Start-Job workers) keep the functions in the caller's scope instead.
if ($MyInvocation.MyCommand.ScriptBlock.Module) {
    Export-ModuleMember -Function Invoke-RalphHarnessAdapterRun, Invoke-HahaHarnessAdapterRunMulti, Resolve-HarnessSettings
}



