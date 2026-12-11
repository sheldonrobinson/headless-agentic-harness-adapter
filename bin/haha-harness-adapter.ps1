<#>
.SYNOPSIS
    haha-harness-adapter.ps1 - Headless Agentic Harness Adapter (PowerShell)
.DESCRIPTION
    A headless agentic harness adapter that runs the iterative Worker/Reviewer loop with harness catalog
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

# --- Logging: stderr keeps MCP stdout clean; jobs may also tee to a file. ----
function Write-AdapterLog {
    param([string]$Message)
    [Console]::Error.WriteLine($Message)
    $logFile = Get-Variable -Name AdapterLogFile -Scope Script -ErrorAction SilentlyContinue
    if ($logFile -and $logFile.Value) { Add-Content -Path $logFile.Value -Value $Message -Encoding UTF8 }
}

# --- Process tree termination -------------------------------------------------
# Stop-Job only tears down the PowerShell job; agent CLIs spawned by the job
# (claude, goose, codex, ...) can survive as orphaned children. When the worker
# records its own PID we can kill the whole tree with taskkill /T.
function Remove-AdapterLogsOverSizeCap {
    param([string]$LogDir)
    # Log lifecycle: enforce a total size cap so a long-running workspace
    # cannot fill the disk with adapter logs. The cap defaults to 50 MB and
    # can be overridden with HAHA_ADAPTER_LOG_MAX_MB.
    if (-not $LogDir -or -not (Test-Path -LiteralPath $LogDir)) { return }
    $maxMb = 50
    $configured = [Environment]::GetEnvironmentVariable('HAHA_ADAPTER_LOG_MAX_MB')
    if ($configured -match '^\d+$') { $maxMb = [int]$configured }
    $maxBytes = [int64]$maxMb * 1024 * 1024
    $files = @(Get-ChildItem -LiteralPath $LogDir -Filter '*.log' -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime)
    $total = [int64]0
    foreach ($f in $files) { $total += [int64]$f.Length }
    if ($total -le $maxBytes) { return }
    foreach ($f in $files) {
        if ($total -le $maxBytes) { break }
        $total -= [int64]$f.Length
        Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue
    }
}

function Stop-HahaProcessTree {
    param([string]$PidFile)
    if (-not $PidFile) { return }
    try {
        if (-not (Test-Path -LiteralPath $PidFile)) { return }
        $targetPid = (Get-Content -LiteralPath $PidFile -Raw -ErrorAction SilentlyContinue)
        if ([string]::IsNullOrWhiteSpace($targetPid)) { return }
        $targetPid = $targetPid.Trim()
        if ($targetPid -notmatch '^\d+$') { return }
        # Never kill ourselves.
        if ([int]$targetPid -eq $PID) { return }
        $taskkill = Get-Command taskkill.exe -ErrorAction SilentlyContinue
        if ($taskkill) {
            & $taskkill.Source /PID $targetPid /T /F 2>$null | Out-Null
        }
    }
    catch { Write-AdapterLog "[WARN] process-tree kill failed: $($_.Exception.Message)" }
    finally {
        try { if (Test-Path -LiteralPath $PidFile) { Remove-Item -LiteralPath $PidFile -Force -ErrorAction SilentlyContinue } } catch { }
    }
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
        Write-AdapterLog "[ERROR] Unknown harness: $Harness"
        return $null
    }

    $spec = Resolve-ProfileSpec -ProfileValue "$resolved|$DefaultTier"
    if (-not $spec) {
        Write-AdapterLog "[ERROR] Cannot resolve harness spec: $Harness|$DefaultTier"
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

# --- ADAPTER RUN: Headless Agentic Harness Adapter ---------------------------
function Invoke-HahaHarnessAdapterRun {
    param(
        [string]$Task,
        [string]$Harness = $script:DefaultHarness,
        [int]$MaxIterations = 10,
        [int]$MaxAutonomousRetries = 3,
        [string]$WorkGuidelines = '',
        [string]$ReviewGuidelines = '',
        [string]$SessionId = '',
        [string]$Tier = 'ultra'
    )

    $settings = Resolve-HarnessSettings -Harness $Harness -DefaultTier $Tier
    if (-not $settings) {
        return @{ success = $false; error = "Unknown harness: $Harness" }
    }

    if (-not $SessionId) { $SessionId = "haha-adapter-$([guid]::NewGuid().ToString('N').Substring(0, 12))" }

    # Goal-tree decision model configuration: the dedicated HAHA_GOAL_DECISION_*
    # environment variables own this model; it never reads HAHA_DECISION_*.
    $dmModel = Get-AdapterVar 'DecisionModel' $settings.WorkerModel
    $dmProvider = Get-AdapterVar 'DecisionProvider' $settings.WorkerProvider
    $dmAgent = Get-AdapterVar 'DecisionAgent' $settings.Agent
    $dmStrategy = Get-AdapterVar 'DecisionStrategy' 'goal-tree'

    Write-AdapterLog "[ADAPTER] Harness: $($settings.Harness) | Tier: $($settings.Tier) | Agent: $($settings.Agent)"
    Write-AdapterLog "[ADAPTER] Worker: $($settings.WorkerModel) via $($settings.WorkerProvider)/$($settings.Agent)"
    Write-AdapterLog "[ADAPTER] Reviewer: $($settings.ReviewerModel) via $($settings.ReviewerProvider)"
    Write-AdapterLog "[ADAPTER] Session: $SessionId"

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

    if (-not (Get-Config -SessionId $SessionId)) {
        return @{ success = $false; stage = 'init'; reason = 'failed to write session configuration'; sessionId = $SessionId }
    }
    # This is a fresh adapter run, not a resume: remove stale completion state.
    foreach ($stateFile in @('work-complete.txt', 'review-result.txt', 'review-feedback.txt', 'work.json', 'review.json', 'decision.json', 'decision-result.txt', 'decision-reasoning.txt', 'decision-child-nodes.txt')) {
        Remove-Item -Path (Get-StateFile -SessionId $SessionId -FileName $stateFile) -Force -ErrorAction SilentlyContinue
    }

    $feedback = ''
    $maxIter = $MaxIterations

    for ($i = 1; $i -le $maxIter; $i++) {
        Write-AdapterLog "`n=== Iteration $i / $MaxIterations ==="

        # Monitor Work stage
        $monitorWork = Invoke-HahaMonitorStage -SessionId $SessionId -Stage 'work' -Iteration $i -Task $Task -Feedback $feedback -Guidelines $WorkGuidelines
        if ($monitorWork.interrupted) {
            Write-AdapterLog "[ADAPTER] INTERRUPTED at WORK stage: $($monitorWork.reason)"
            $resolved = $false
            for ($attempt = 1; $attempt -le $MaxAutonomousRetries; $attempt++) {
                Write-AdapterLog "[ADAPTER] Auto-resolve attempt $attempt/$MaxAutonomousRetries"
                if ($attempt -eq 1) { Add-HahaHint -SessionId $SessionId -Text "Proceed with the work despite the previous interrupt." -Type 'guidance' -Source 'autonomous-resolver' | Out-Null }
                $monitorWork = Invoke-HahaMonitorStage -SessionId $SessionId -Stage 'work' -Iteration $i -Task $Task -Feedback $feedback -Guidelines $WorkGuidelines
                if (-not $monitorWork.interrupted) { $resolved = $true; break }
            }
            if (-not $resolved) {
                Write-AdapterLog "[ADAPTER] Failed to resolve WORK-stage interrupt after $MaxAutonomousRetries attempts."
                return @{ success = $false; interrupted = $true; stage = 'work'; reason = $monitorWork.reason; sessionId = $SessionId; iteration = $i }
            }
            $monitorWork = Invoke-HahaMonitorStage -SessionId $SessionId -Stage 'work' -Iteration $i -Task $Task -Feedback $feedback -Guidelines $WorkGuidelines
            if ($monitorWork.interrupted) {
                Write-AdapterLog "[ADAPTER] Still interrupted at WORK stage."
                return @{ success = $false; interrupted = $true; stage = 'work'; reason = $monitorWork.reason; sessionId = $SessionId; iteration = $i }
            }
        }

        # Worker
        $workerOutput = Call-WorkerLlm -Task $Task -Feedback $feedback -Iteration $i -SessionId $SessionId `
            -WorkerModel $settings.WorkerModel -WorkerProvider $settings.WorkerProvider -WorkerAgent $settings.Agent `
            -WorkGuidelines $WorkGuidelines -IsExisting ($i -gt 1) -Hints $monitorWork.hintText

        $workRetryReason = if ($workerOutput -like 'RATE_LIMIT_EXCEEDED*') { 'rate limit' } elseif (-not $workerOutput) { 'empty output (model/CLI error)' } else { '' }
        if ($workRetryReason) {
            Write-AdapterLog "[ADAPTER] WORK $workRetryReason on iteration $i"
            $resolved = $false
            for ($attempt = 1; $attempt -le $MaxAutonomousRetries; $attempt++) {
                if ($attempt -eq 1) { Add-HahaHint -SessionId $SessionId -Text "Retry the work after $workRetryReason." -Type 'guidance' -Source 'autonomous-resolver' | Out-Null }
                Start-Sleep -Seconds ([Math]::Min(60, 5 * $attempt))
                $workerOutput = Call-WorkerLlm -Task $Task -Feedback $feedback -Iteration $i -SessionId $SessionId `
                    -WorkerModel $settings.WorkerModel -WorkerProvider $settings.WorkerProvider -WorkerAgent $settings.Agent `
                    -WorkGuidelines $WorkGuidelines -IsExisting ($i -gt 1)
                if (-not ($workerOutput -like 'RATE_LIMIT_EXCEEDED*') -and $workerOutput) { $resolved = $true; break }
            }
            if (-not $resolved) {
                Write-AdapterLog "[ADAPTER] WORK phase failed after $MaxAutonomousRetries attempts."
                return @{ success = $false; stage = 'work'; reason = $workRetryReason; sessionId = $SessionId; iteration = $i }
            }
        }

        $workOutFile = Get-StateFile -SessionId $SessionId -FileName "work.iteration_$i.out"
        [IO.File]::WriteAllText($workOutFile, [string]$workerOutput + [Environment]::NewLine, [Text.UTF8Encoding]::new($false))

        $parsed = Parse-WorkerOutput -Output $workerOutput -OutputFile $workOutFile `
            -MonitorModel $settings.MonitorModel -MonitorProvider $settings.MonitorProvider -MonitorAgent $settings.Agent -SessionId $SessionId
        $work = $parsed.work; $summary = $parsed.summary
        if (-not $work -or -not $summary) {
            Write-AdapterLog "[ADAPTER] WORK phase failed: could not parse output."
            return @{ success = $false; stage = 'work'; reason = 'parse error'; sessionId = $SessionId; iteration = $i }
        }

        Set-Work -SessionId $SessionId -Work $work -Summary $summary -Iteration $i
        Write-AdapterLog "Work submitted. Summary: $summary"

        # Monitor Review stage
        $monitorReview = Invoke-HahaMonitorStage -SessionId $SessionId -Stage 'review' -Iteration $i -Task $Task -Work $work -Summary $summary -Feedback $feedback -Guidelines $ReviewGuidelines
        if ($monitorReview.interrupted) {
            Write-AdapterLog "[ADAPTER] INTERRUPTED at REVIEW stage: $($monitorReview.reason)"
            $resolved = $false
            for ($attempt = 1; $attempt -le $MaxAutonomousRetries; $attempt++) {
                if ($attempt -eq 1) { Add-HahaHint -SessionId $SessionId -Text "Proceed with the review despite the previous interrupt." -Type 'guidance' -Source 'autonomous-resolver' | Out-Null }
                $monitorReview = Invoke-HahaMonitorStage -SessionId $SessionId -Stage 'review' -Iteration $i -Task $Task -Work $work -Summary $summary -Feedback $feedback -Guidelines $ReviewGuidelines
                if (-not $monitorReview.interrupted) { $resolved = $true; break }
            }
            if (-not $resolved) {
                Write-AdapterLog "[ADAPTER] Failed to resolve REVIEW-stage interrupt after $MaxAutonomousRetries attempts."
                return @{ success = $false; interrupted = $true; stage = 'review'; reason = $monitorReview.reason; sessionId = $SessionId; iteration = $i }
            }
            $monitorReview = Invoke-HahaMonitorStage -SessionId $SessionId -Stage 'review' -Iteration $i -Task $Task -Work $work -Summary $summary -Feedback $feedback -Guidelines $ReviewGuidelines
            if ($monitorReview.interrupted) {
                Write-AdapterLog "[ADAPTER] Still interrupted at REVIEW stage."
                return @{ success = $false; interrupted = $true; stage = 'review'; reason = $monitorReview.reason; sessionId = $SessionId; iteration = $i }
            }
        }

        # Reviewer
        $reviewResult = Invoke-HahaReview -Task $Task -Work $work -Summary $summary -Feedback $feedback -Iteration $i -SessionId $SessionId `
            -ReviewerModel $settings.ReviewerModel -ReviewerProvider $settings.ReviewerProvider -ReviewerAgent $settings.Agent `
            -ReviewGuidelines $ReviewGuidelines -IsExisting ($i -gt 1) -Hints $monitorReview.hintText

        if ($reviewResult.failed) {
            Write-AdapterLog "[ADAPTER] REVIEW phase failed on iteration $i."
            $resolved = $false
            for ($attempt = 1; $attempt -le $MaxAutonomousRetries; $attempt++) {
                if ($attempt -eq 1) { Add-HahaHint -SessionId $SessionId -Text "Retry the review after a rate limit." -Type 'guidance' -Source 'autonomous-resolver' | Out-Null }
                Start-Sleep -Seconds ([Math]::Min(60, 5 * $attempt))
                $reviewResult = Invoke-HahaReview -Task $Task -Work $work -Summary $summary -Feedback $feedback -Iteration $i -SessionId $SessionId `
                    -ReviewerModel $settings.ReviewerModel -ReviewerProvider $settings.ReviewerProvider -ReviewerAgent $settings.Agent `
                    -ReviewGuidelines $ReviewGuidelines -IsExisting ($i -gt 1) -Hints $monitorReview.hintText
                if (-not $reviewResult.failed) { $resolved = $true; break }
            }
            if (-not $resolved) {
                Write-AdapterLog "[ADAPTER] REVIEW phase failed after $MaxAutonomousRetries attempts."
                return @{ success = $false; stage = 'review'; reason = 'review failed after retries'; sessionId = $SessionId; iteration = $i }
            }
        }

        $decision = $reviewResult.decision; $feedback = $reviewResult.feedback
        if ($decision -ne 'SHIP' -and $decision -ne 'REVISE') {
            Write-AdapterLog "[ADAPTER] Invalid review decision: $decision"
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
        Write-AdapterLog "Decision Model: $decisionModelResult"
        if ($decisionReasoning) { Write-AdapterLog "Reasoning: $decisionReasoning" }
        if ($decisionChildNodes) { Write-AdapterLog "Child Nodes: $decisionChildNodes" }

        if ($decisionModelResult -eq 'COMPLETE') {
            Write-AdapterLog "`n=== COMPLETE after $i iteration(s) (goal tree decision: COMPLETE) ==="
            return @{ success = $true; decision = 'COMPLETE'; sessionId = $SessionId; iterations = $i; feedback = $feedback }
        }
        if ($decisionModelResult -eq 'REVISIT' -or $decisionModelResult -eq 'INDETERMINATE') {
            # Update the task with decision info from session/history, continue running
            $updatedTask = Update-TaskForRevisit -SessionId $SessionId -Task $task -Reasoning $decisionReasoning -ChildNodes $decisionChildNodes -Iteration $i
            $task = $updatedTask
            Set-Task -SessionId $SessionId -Task $task
            if ($decisionReasoning) { $feedback = $decisionReasoning }
            if ($decisionModelResult -eq 'REVISIT') {
                Write-AdapterLog ">> REVISIT - Task updated. Continue running task updated with information from session/history."
            }
            else {
                Write-AdapterLog ">> INDETERMINATE - Insufficient information to decide. Child nodes added to gather more information."
            }
            continue
        }

        # No goal-tree decision available (empty parse): fall back to the reviewer result.
        if ($decision -eq 'SHIP') {
            Write-AdapterLog "`n=== TASK SHIPPED after $i iteration(s) ==="
            return @{ success = $true; decision = 'SHIP'; sessionId = $SessionId; iterations = $i; feedback = $feedback }
        }

        # REVISE: feedback goes back to worker for next iteration
        Write-AdapterLog "REVISE. Feedback: $feedback"
    }

    Write-AdapterLog "[ADAPTER] Max iterations ($MaxIterations) reached without SHIP."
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
        [string]$SessionIdPrefix = '',
        [string]$Tier = 'ultra',
        [int]$MaxParallel = 0,
        [int]$TimeoutSeconds = 0
    )

    foreach ($h in $Harnesses) {
        if (-not (Resolve-HarnessSettings -Harness $h -DefaultTier $Tier)) {
            return @{ success = $false; error = "Unknown harness: $h" }
        }
    }
    if (-not $SessionIdPrefix) { $SessionIdPrefix = "haha-adapter-multi-$([guid]::NewGuid().ToString('N').Substring(0, 12))" }

    $hahaPath = Join-Path (Get-AdapterVar 'ScriptDir' (Split-Path -Parent $PSCommandPath)) 'haha.ps1'
    $adapterPath = $PSCommandPath
    $stateBase = Get-AdapterVar 'HahaStateBase' $env:HAHA_STATE_BASE
    if (-not $stateBase) { $stateBase = Join-Path (Get-AdapterVar 'Workspace' (Get-Location).Path) '.haha' }
    $logDir = Join-Path $stateBase 'adapter-logs'
    New-Item -ItemType Directory -Path $logDir -Force | Out-Null
    Get-ChildItem -Path $logDir -Filter '*.log' -File -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-7) } | Remove-Item -Force -ErrorAction SilentlyContinue
    Remove-AdapterLogsOverSizeCap -LogDir $logDir

    $jobs = @()
    $i = 0
    foreach ($h in $Harnesses) {
        if ($MaxParallel -gt 0) {
            while (@($jobs | Where-Object { $_.Job.State -eq 'Running' }).Count -ge $MaxParallel) {
                Start-Sleep -Milliseconds 200
            }
        }
        $sessionId = "$SessionIdPrefix-$i"
        $logFile = Join-Path $logDir "$sessionId.log"
        $pidFile = Join-Path $logDir "$sessionId.pid"
        $job = Start-Job -ScriptBlock {
            param($Task, $SessionId, $Harness, $MaxIterations, $MaxAutonomousRetries, $WorkGuidelines, $ReviewGuidelines, $Tier, $HahaPath, $AdapterPath, $StateBase, $LogFile, $PidFile)
            $env:HAHA_STATE_BASE = $StateBase
            # Load the engine functions without executing its main entry point.
            $env:HAHA_NO_MAIN = '1'
            $script:AdapterLogFile = $LogFile
            # Record the worker PID so a timeout can kill the whole process tree.
            try { Set-Content -LiteralPath $PidFile -Value $PID -Encoding ASCII -ErrorAction SilentlyContinue } catch { }
            . $HahaPath
            . $AdapterPath
            Invoke-HahaHarnessAdapterRun -Task $Task -Harness $Harness -MaxIterations $MaxIterations `
                -MaxAutonomousRetries $MaxAutonomousRetries -WorkGuidelines $WorkGuidelines `
                -ReviewGuidelines $ReviewGuidelines -SessionId $SessionId -Tier $Tier
        } -ArgumentList $Task, $sessionId, $h, $MaxIterations, $MaxAutonomousRetries, $WorkGuidelines, $ReviewGuidelines, $Tier, $hahaPath, $adapterPath, $stateBase, $logFile, $pidFile
        $jobs += @{ Job = $job; Harness = $h; SessionId = $sessionId; LogFile = $logFile; PidFile = $pidFile; Started = [DateTime]::UtcNow }
        $i++
    }

    $results = @()
    foreach ($j in $jobs) {
        $resultObj = $null
        $timedOut = $false
        try {
            if ($TimeoutSeconds -gt 0) {
                $remaining = $TimeoutSeconds - ([DateTime]::UtcNow - $j.Started).TotalSeconds
                if ($remaining -gt 0) { Wait-Job -Job $j.Job -Timeout ([Math]::Ceiling($remaining)) | Out-Null }
            }
            else { Wait-Job -Job $j.Job | Out-Null }

            if ($j.Job.State -eq 'Running') {
                $timedOut = $true
                # Kill the worker process tree first (agent CLIs are child processes),
                # then tear down the PowerShell job itself.
                Stop-HahaProcessTree -PidFile $j.PidFile
                Stop-Job -Job $j.Job -ErrorAction SilentlyContinue
                $resultObj = @{ success = $false; timedOut = $true; error = "timeout after $TimeoutSeconds seconds" }
            }
            else {
                try {
                    $jobOutput = @(Receive-Job -Job $j.Job -ErrorAction Stop)
                    foreach ($r in $jobOutput) {
                        if ($r -is [System.Collections.IDictionary]) { $resultObj = $r; break }
                    }
                    if (-not $resultObj) { $resultObj = @{ success = $false; error = 'no result returned from harness job' } }
                }
                catch { $resultObj = @{ success = $false; error = "harness job failed: $($_.Exception.Message)" } }
            }
        }
        catch { $resultObj = @{ success = $false; error = "harness job failed: $($_.Exception.Message)" } }
        finally {
            Stop-HahaProcessTree -PidFile $j.PidFile
            Remove-Job -Job $j.Job -Force -ErrorAction SilentlyContinue
        }
        # Duration is measured from job start, not from collection time.
        $durationMs = [int]([DateTime]::UtcNow - $j.Started).TotalMilliseconds
        if ($durationMs -lt 0) { $durationMs = 0 }
        $results += [ordered]@{
            harness        = $j.Harness
            sessionId      = $j.SessionId
            result         = $resultObj
            logFile        = $j.LogFile
            durationSeconds = [Math]::Round($durationMs / 1000.0, 3)
            durationMs     = $durationMs
            timedOut       = $timedOut
        }
    }

    $succeeded = @($results | Where-Object { $_.result.success })
    $anyTimeout = @($results | Where-Object { $_.timedOut }).Count -gt 0
    return [ordered]@{
        success             = ($succeeded.Count -eq $results.Count)
        totalHarnesses      = $results.Count
        succeededHarnesses  = $succeeded.Count
        timedOut            = $anyTimeout
        results             = $results
    }
}

# Export only when loaded as a real module; dot-sourced contexts (MCP handlers,
# Start-Job workers) keep the functions in the caller's scope instead.
if ($MyInvocation.MyCommand.ScriptBlock.Module) {
    Export-ModuleMember -Function Invoke-HahaHarnessAdapterRun, Invoke-HahaHarnessAdapterRunMulti, Resolve-HarnessSettings
}



