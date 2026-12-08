<#>
.SYNOPSIS
    ralph-harness-adapter.ps1 - Ralph Loop Headless Agentic Harness Adapter (PowerShell)
.DESCRIPTION
    A headless agentic harness adapter that wraps the Ralph Loop with harness catalog
    integration. Instead of specifying individual worker/reviewer/monitor model+provider+agent
    parameters, you specify a single harness key (e.g. 'bifrost/goose/nvidia') and the adapter
    resolves everything from the dynamic harness catalog.

    Designed for headless / unattended operation: no TTY required, runs fully via CLI or MCP.
#>

#Requires -Version 5.1
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:AdapterName = 'ralph-harness-adapter'
$script:AdapterVersion = '1.0.0'

# --- ADAPTER CONFIG -----------------------------------------------------------
# Default harness used when none is specified.
$script:DefaultHarness = 'anthropic/claude-code'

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

# --- ADAPTER RUN: Headless Ralph Loop ----------------------------------------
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

    if (-not $SessionId) { $SessionId = "ralph-adapter-$(Get-Date -Format 'yyyyMMddHHmmss')" }

    Write-Host "[ADAPTER] Harness: $($settings.Harness) | Tier: $($settings.Tier) | Agent: $($settings.Agent)" -ForegroundColor Cyan
    Write-Host "[ADAPTER] Worker: $($settings.WorkerModel) via $($settings.WorkerProvider)/$($settings.Agent)" -ForegroundColor Cyan
    Write-Host "[ADAPTER] Reviewer: $($settings.ReviewerModel) via $($settings.ReviewerProvider)" -ForegroundColor Cyan
    Write-Host "[ADAPTER] Session: $SessionId" -ForegroundColor Cyan

    # Initialize the Ralph session
    Set-Task -SessionId $SessionId -Task $Task
    Set-Config -SessionId $SessionId `
        -WorkerModel $settings.WorkerModel -WorkerProvider $settings.WorkerProvider -WorkerAgent $settings.Agent `
        -ReviewerModel $settings.ReviewerModel -ReviewerProvider $settings.ReviewerProvider -ReviewerAgent $settings.Agent `
        -MonitorModel $settings.MonitorModel -MonitorProvider $settings.MonitorProvider -MonitorAgent $settings.Agent `
        -MaxIterations $MaxIterations -CrossModelEnforced $true `
        -WorkGuidelines $WorkGuidelines -ReviewGuidelines $ReviewGuidelines `
        -InitialBackoff 5 -ThrottleDelay 0 -MaxRetries 3 `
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
Export-ModuleMember -Function Invoke-RalphHarnessAdapterRun, Resolve-HarnessSettings
