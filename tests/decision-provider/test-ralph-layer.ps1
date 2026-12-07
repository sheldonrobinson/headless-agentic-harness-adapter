# Parity tests for the Ralph decision-provider orchestration layer (PowerShell).
# The bash twin lives in tests/decision-provider/test-ralph-layer.sh and must
# produce identical results for hints, monitor checkpoints, status exposure and
# the hybrid review policy.
#
# Usage: pwsh -NoProfile -ExecutionPolicy Bypass -File tests/decision-provider/test-ralph-layer.ps1

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$testDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$repoRoot = (Resolve-Path (Join-Path $testDir '..\..')).Path

$script:Pass = 0
$script:Fail = 0

function Assert-Eq {
    param([string]$Label, $Expected, $Actual)
    $e = if ($null -eq $Expected) { '<null>' } else { [string]$Expected }
    $a = if ($null -eq $Actual) { '<null>' } else { [string]$Actual }
    if ($e -eq $a) {
        $script:Pass++
        Write-Host "  ok   $Label"
    }
    else {
        $script:Fail++
        Write-Host "  FAIL $Label : expected '$e' but got '$a'"
    }
}

function Assert-True {
    param([string]$Label, [bool]$Condition)
    if ($Condition) {
        $script:Pass++
        Write-Host "  ok   $Label"
    }
    else {
        $script:Fail++
        Write-Host "  FAIL $Label"
    }
}

# ---------------------------------------------------------------------------
# Load the Ralph functions without running the main entry point.
# ---------------------------------------------------------------------------
$env:RALPH_STATE_BASE = Join-Path ([System.IO.Path]::GetTempPath()) ("ralph-layer-ps-" + [System.Guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $env:RALPH_STATE_BASE -Force | Out-Null

$source = Get-Content (Join-Path $repoRoot 'bin\ralph-wiggum-loop.ps1') -Raw
$marker = '# MAIN ENTRY POINT'
$cut = $source.IndexOf($marker)
if ($cut -lt 0) { throw 'Could not locate the MAIN ENTRY POINT marker in ralph-wiggum-loop.ps1' }
$prefix = $source.Substring(0, $cut)

# The script derives its own directory from $MyInvocation; when the functions are
# evaluated from this test that would point at the tests directory, so pin it.
$scriptDirLine = '$script:ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path'
if ($prefix.Contains($scriptDirLine)) {
    $prefix = $prefix.Replace($scriptDirLine, "`$script:ScriptDir = '" + (Join-Path $repoRoot 'bin').Replace("'", "''") + "'")
}
Invoke-Expression $prefix

$session = 'test-session'

Write-Host '== powershell ralph decision layer =='

# 0. The legacy static JSON profile mechanism has been removed. Only the dynamic
#    harness catalog remains, and the goal-tree decision model no longer falls
#    back to the RALPH_DECISION_* names.
Assert-True 'legacy JSON profile directory removed' (-not (Test-Path (Join-Path $repoRoot 'profiles')))
Assert-True 'legacy Apply-Profile removed' (-not (Get-Command Apply-Profile -ErrorAction SilentlyContinue))
Assert-True 'legacy Resolve-ProfilePath removed' (-not (Get-Command Resolve-ProfilePath -ErrorAction SilentlyContinue))
Assert-True 'legacy Get-ProfileValue removed' (-not (Get-Command Get-ProfileValue -ErrorAction SilentlyContinue))
Assert-Eq 'goal tree model ignores RALPH_DECISION_MODEL fallback' '' $script:DecisionModel
Assert-Eq 'goal tree provider ignores RALPH_DECISION_PROVIDER fallback' '' $script:DecisionProvider
Assert-Eq 'decision service mode default' 'off' $script:DecisionServiceMode
Assert-Eq 'decision ship threshold default' '0.95' $script:DecisionShipMinProbability
Assert-Eq 'decision revise threshold default' '0.80' $script:DecisionReviseMinProbability
Assert-Eq 'decision timeout default' '30' $script:DecisionTimeoutSeconds

# 1. Hints are stored and rendered
$hint = Add-RalphHint -SessionId $session -Text 'Prefer small diffs' -Type 'guidance' -Source 'manual'
Assert-True 'hint id present' ([bool]($hint.id))
Assert-Eq 'hint count' '1' (@(Get-RalphHints -SessionId $session).Count)
Assert-Eq 'hint text' '- [guidance] Prefer small diffs' (Get-RalphHintText -SessionId $session)

# 2. Monitor stage in off mode never changes loop behaviour but still injects hints
Set-Config -SessionId $session -WorkerModel 'wm' -WorkerProvider 'wp' -ReviewerModel 'rm' -ReviewerProvider 'rp' `
    -MaxIterations 10 -CrossModelEnforced $true -WorkerAgent 'goose' -ReviewerAgent 'goose' `
    -DecisionModel 'goose' -DecisionProvider 'goal-tree' -DecisionAgent 'goose' -DecisionStrategy 'goal-tree' `
    -DecisionMode 'off'
$mon = Invoke-RalphMonitorStage -SessionId $session -Stage 'work' -Iteration 1 -Task 'task'
Assert-Eq 'off mode action' 'continue' $mon.action
Assert-Eq 'off mode not interrupted' 'False' $mon.interrupted
Assert-Eq 'off mode injects hints' '- [guidance] Prefer small diffs' $mon.hintText

# 3. Hybrid mode without a configured provider degrades to continue
Set-Config -SessionId $session -DecisionMode 'hybrid'
$mon = Invoke-RalphMonitorStage -SessionId $session -Stage 'work' -Iteration 1 -Task 'task'
Assert-Eq 'hybrid without provider action' 'continue' $mon.action
Assert-Eq 'hybrid without provider reason' 'decision provider not configured' $mon.reason

# 4. Review orchestration in off mode uses only the generative reviewer
$rev = Invoke-RalphReview -Task 'task' -Work 'work' -Summary 'summary' -Feedback '' -Iteration 1 -SessionId $session `
    -ReviewerModel 'rm' -ReviewerProvider 'rp' -ReviewerAgent 'no-such-agent'
Assert-Eq 'off mode review failed (no reviewer)' 'True' $rev.failed
Assert-Eq 'off mode review has no provider result' '<null>' $rev.providerResult
Assert-Eq 'off mode review not blocked' 'False' $rev.blocked

# 5. Monitor checkpoints drive the INTERRUPTED status
Save-MonitorCheckpoint -SessionId $session -Stage 'review' -Iteration 2 -Reason 'decision provider requested an interrupt' `
    -Status 'interrupted' -HintText '- [guidance] Prefer small diffs' | Out-Null
$cp = Get-MonitorCheckpoint -SessionId $session
Assert-Eq 'checkpoint status' 'interrupted' $cp['status']
Assert-Eq 'checkpoint stage' 'review' $cp['stage']
$status = Get-Status -SessionId $session -MaxIterations 10
Assert-Eq 'status phase interrupted' 'INTERRUPTED' $status['phase']
Assert-Eq 'status interrupted' 'interrupted' $status['status']
Assert-Eq 'status pending hints' '1' @($status['pendingHints']).Count
Assert-Eq 'status monitor checkpoint stage' 'review' $status['monitorCheckpoint']['stage']
Assert-Eq 'status decision mode' 'hybrid' $status['decisionMode']

Clear-MonitorCheckpoint -SessionId $session
$status = Get-Status -SessionId $session -MaxIterations 10
Assert-Eq 'status phase after clear' 'WORK' $status['phase']

# 6. Decision service metadata is persisted for shadow calibration
Save-DecisionServiceMetadata -SessionId $session -ProviderResult ([ordered]@{ status = 'answered'; selected = 'ship' }) `
    -Mode 'shadow' -Agreement $true -Outcome 'shadow' -LatencyMs 42
$meta = Get-DecisionServiceMetadata -SessionId $session
Assert-Eq 'metadata mode' 'shadow' $meta['mode']
Assert-Eq 'metadata agreement' 'True' $meta['agreement']
Assert-Eq 'metadata latency' '42' $meta['latencyMs']
$historyFile = Get-StateFile -SessionId $session -FileName 'decision-service-history.jsonl'
Assert-Eq 'metadata history lines' '1' (@(Get-Content $historyFile)).Count

# ---------------------------------------------------------------------------
# Hybrid policy (the typed judgment routes the review, the generative reviewer
# still owns feedback, confirmation and fallback).
# ---------------------------------------------------------------------------
Set-Config -SessionId $session -DecisionMode 'hybrid' -DecisionServiceProvider 'gemini' -DecisionServiceModel 'gemini-decision-1'

$global:RalphStubProviderResult = [ordered]@{
    schemaVersion      = 1
    provider           = 'gemini'
    model              = 'gemini-decision-1'
    status             = 'answered'
    question           = 'ralph_review'
    selected           = 'revise'
    decision           = 'REVISE'
    selectedProbability = 0.94
    confidence         = 0.89
    probabilities       = [ordered]@{ ship = 0.02; revise = 0.94; insufficient_evidence = 0.04 }
    fallbackReason      = $null
}
$global:RalphStubReviewerOutput = "DECISION: REVISE"

function Invoke-RalphDecisionProvider {
    param($Provider, $Model, $Question, $Options, $Evidence, $Settings)
    return $global:RalphStubProviderResult
}

function Call-ReviewerLlm {
    param($Task, $Work, $Summary, $Iteration, $SessionId, $ReviewerModel, $ReviewerProvider, $ReviewerAgent,
          $ReviewGuidelines, $IsExisting = $false, $Hints = '', $ForcedDecision = '')
    return $global:RalphStubReviewerOutput
}

# 7a. Typed REVISE but the reviewer produced no feedback -> block, never invent feedback
$rev = Invoke-RalphReview -Task 'task' -Work 'work' -Summary 'summary' -Feedback '' -Iteration 1 -SessionId $session `
    -ReviewerModel 'rm' -ReviewerProvider 'rp' -ReviewerAgent 'goose'
Assert-Eq 'hybrid revise without feedback blocks' 'True' $rev.blocked
Assert-Eq 'hybrid revise without feedback decision' 'REVISE' $rev.decision
Assert-Eq 'hybrid revise without feedback stays empty' '' $rev.feedback
Assert-True 'hybrid revise without feedback reason' ("$($rev.fallbackReason)".Contains('actionable feedback'))

# 7b. Typed REVISE but the reviewer says SHIP -> unresolvable disagreement blocks
$global:RalphStubReviewerOutput = "DECISION: SHIP"
$rev = Invoke-RalphReview -Task 'task' -Work 'work' -Summary 'summary' -Feedback '' -Iteration 1 -SessionId $session `
    -ReviewerModel 'rm' -ReviewerProvider 'rp' -ReviewerAgent 'goose'
Assert-Eq 'hybrid disagreement blocks' 'True' $rev.blocked
Assert-True 'hybrid disagreement reason' ("$($rev.fallbackReason)".Contains('unresolvable disagreement'))

# 7c. Typed REVISE confirmed with actionable feedback -> REVISE with that feedback
$global:RalphStubReviewerOutput = "DECISION: REVISE`nFEEDBACK: the parser drops the last record"
$rev = Invoke-RalphReview -Task 'task' -Work 'work' -Summary 'summary' -Feedback '' -Iteration 1 -SessionId $session `
    -ReviewerModel 'rm' -ReviewerProvider 'rp' -ReviewerAgent 'goose'
Assert-Eq 'hybrid revise with feedback decision' 'REVISE' $rev.decision
Assert-Eq 'hybrid revise with feedback text' 'the parser drops the last record' $rev.feedback
Assert-Eq 'hybrid revise with feedback not blocked' 'False' $rev.blocked

# 7d. Typed SHIP downgraded when the generative reviewer reports REVISE
$global:RalphStubProviderResult = [ordered]@{
    schemaVersion      = 1
    provider           = 'gemini'
    model              = 'gemini-decision-1'
    status             = 'answered'
    question           = 'ralph_review'
    selected           = 'ship'
    decision           = 'SHIP'
    selectedProbability = 0.97
    confidence         = 0.93
    probabilities       = [ordered]@{ ship = 0.97; revise = 0.02; insufficient_evidence = 0.01 }
    fallbackReason      = $null
}
$rev = Invoke-RalphReview -Task 'task' -Work 'work' -Summary 'summary' -Feedback '' -Iteration 1 -SessionId $session `
    -ReviewerModel 'rm' -ReviewerProvider 'rp' -ReviewerAgent 'goose'
Assert-Eq 'typed ship downgraded to revise' 'REVISE' $rev.decision
Assert-Eq 'typed ship downgrade keeps feedback' 'the parser drops the last record' $rev.feedback
Assert-Eq 'typed ship downgrade not blocked' 'False' $rev.blocked

# 7e. Typed SHIP confirmed by the generative reviewer -> SHIP
$global:RalphStubReviewerOutput = "DECISION: SHIP"
$rev = Invoke-RalphReview -Task 'task' -Work 'work' -Summary 'summary' -Feedback '' -Iteration 1 -SessionId $session `
    -ReviewerModel 'rm' -ReviewerProvider 'rp' -ReviewerAgent 'goose'
Assert-Eq 'typed ship confirmed' 'SHIP' $rev.decision
Assert-Eq 'typed ship confirmed not blocked' 'False' $rev.blocked
Assert-Eq 'typed ship confirmed agreement' 'True' $rev.agreement

# ---------------------------------------------------------------------------
# MCP compatibility: ralph_loop_submit_review is unchanged and add_hint exists.
# ---------------------------------------------------------------------------
$toolText = (Handle-ListTools -Id 1 | Out-String)
Assert-True 'submit_review tool present' ($toolText.Contains('ralph_loop_submit_review'))
Assert-True 'add_hint tool present' ($toolText.Contains('ralph_loop_add_hint'))
$toolsObj = $toolText | ConvertFrom-Json
$submitTool = @($toolsObj.result.tools | Where-Object { $_.name -eq 'ralph_loop_submit_review' })
Assert-Eq 'submit_review decision enum' 'SHIP,REVISE' (($submitTool[0].inputSchema.properties.decision.enum) -join ',')

# ---------------------------------------------------------------------------
# Harness / provider catalog refreshed from the adapter list (bash parity).
# ---------------------------------------------------------------------------
foreach ($h in @('anthropic/claude-code','openai/codex','google/antigravity','microsoft/copilot','opencode/opencode','openrouter/pi','nvidia/codewhale','bifrost/codewhale','nvidia/goose','bifrost/goose')) {
    Assert-True "catalog has $h" $script:HarnessModelCatalog.ContainsKey($h)
}
Assert-True 'catalog dropped legacy anthropic/claude key' (-not $script:HarnessModelCatalog.ContainsKey('anthropic/claude'))

Assert-Eq 'alias anthropic/claude resolves' 'anthropic/claude-code' (Resolve-HarnessName -Harness 'anthropic/claude')
Assert-Eq 'alias gemini/antigravity resolves' 'google/antigravity' (Resolve-HarnessName -Harness 'gemini/antigravity')
Assert-Eq 'alias copilot/copilot resolves' 'microsoft/copilot' (Resolve-HarnessName -Harness 'copilot/copilot')
Assert-Eq 'alias goose/goose resolves' 'nvidia/goose' (Resolve-HarnessName -Harness 'goose/goose')
Assert-Eq 'canonical harness resolves to itself' 'openai/codex' (Resolve-HarnessName -Harness 'openai/codex')
Assert-Eq 'unknown harness resolves empty' '' (Resolve-HarnessName -Harness 'nope/nope')
Assert-Eq 'alias harness agent' 'claude' (Get-HarnessAgent -Harness 'anthropic/claude')
Assert-Eq 'antigravity harness agent' 'agy' (Get-HarnessAgent -Harness 'google/antigravity')
Assert-Eq 'agent agy maps to harness' 'google/antigravity' (Get-HarnessForAgent -Agent 'agy')
Assert-Eq 'agent codewhale maps to harness' 'nvidia/codewhale' (Get-HarnessForAgent -Agent 'codewhale')

$aliasSpec = Resolve-ProfileSpec -ProfileValue 'goose/goose'
Assert-Eq 'profile spec resolves legacy alias' 'nvidia/goose' $aliasSpec.Harness
$canonicalSpec = Resolve-ProfileSpec -ProfileValue 'openrouter/pi|lite'
Assert-Eq 'profile spec resolves canonical harness' 'openrouter/pi' $canonicalSpec.Harness
Assert-Eq 'profile spec rejects unknown harness' '' (Resolve-ProfileSpec -ProfileValue 'nope/nope' | ForEach-Object { if ($_) { 'unexpected' } else { '' } })
Assert-Eq 'profile spec rejects legacy profile name' '' (Resolve-ProfileSpec -ProfileValue 'pro' | ForEach-Object { if ($_) { 'unexpected' } else { '' } })

# Adaptive switching only understands harness|tier specs; the legacy static
# profile names are gone.
Assert-Eq 'adaptive switch ignores legacy profile name' '' (Get-AdaptiveProfileSwitch -Strategy 'quality' -Trigger 'resource' -CurrentProfile 'pro' | ForEach-Object { if ($_) { 'unexpected' } else { '' } })
Assert-Eq 'adaptive switch resolves harness spec' 'nvidia/goose|pro' (Get-AdaptiveProfileSwitch -Strategy 'quality' -Trigger 'resource' -CurrentProfile 'nvidia/goose|ultra')
Assert-Eq 'adaptive switch rejects unknown harness' '' (Get-AdaptiveProfileSwitch -Strategy 'quality' -Trigger 'resource' -CurrentProfile 'nope/nope|ultra' | ForEach-Object { if ($_) { 'unexpected' } else { '' } })

# Harness profiles drive the session configuration; the legacy JSON profile
# mechanism has been removed.
$harnessSpec = Resolve-ProfileSpec -ProfileValue 'nvidia/goose|pro'
Assert-Eq 'harness profile resolves tier' 'pro' $harnessSpec.Tier
Assert-Eq 'harness profile resolves agent' 'goose' $harnessSpec.Agent
Assert-Eq 'harness profile resolves worker model' 'nvidia/nemotron-3.5-super-vl-120b-a12b' $harnessSpec.WorkerModel
Assert-Eq 'harness profile resolves worker provider' 'nvidia' $harnessSpec.WorkerProvider

$profileSession = 'profile-session'
Set-Config -SessionId $profileSession -WorkerModel $harnessSpec.WorkerModel -WorkerProvider $harnessSpec.WorkerProvider `
    -ReviewerModel $harnessSpec.ReviewerModel -ReviewerProvider $harnessSpec.ReviewerProvider -MaxIterations 10 `
    -CrossModelEnforced $true -WorkerAgent $harnessSpec.Agent -ReviewerAgent $harnessSpec.Agent `
    -MonitorModel $harnessSpec.MonitorModel -MonitorProvider $harnessSpec.MonitorProvider -MonitorAgent $harnessSpec.Agent
$profileConfig = JsonToDict (Get-Config -SessionId $profileSession)
Assert-Eq 'harness profile worker model recorded' 'nvidia/nemotron-3.5-super-vl-120b-a12b' $profileConfig['workerModel']
Assert-Eq 'harness profile reviewer provider recorded' 'nvidia' $profileConfig['reviewerProvider']
Assert-Eq 'profile decision mode' 'off' $profileConfig['decisionMode']
Assert-Eq 'profile decision ship threshold' '0.95' $profileConfig['decisionShipMinProbability']
Assert-Eq 'profile decision revise threshold' '0.80' $profileConfig['decisionReviseMinProbability']
Assert-Eq 'profile decision timeout' '30' $profileConfig['decisionTimeoutSeconds']

Assert-Eq 'provider catalog openai decisions url' 'https://api.openai.com/v1/decisions' $script:ProviderCatalog['openai'].decisionsUrl
Assert-Eq 'provider catalog google api key env' 'GEMINI_API_KEY' $script:ProviderCatalog['google'].apiKeyEnv
Assert-Eq 'provider catalog microsoft decisions model' 'microsoft-decision-1.1' $script:ProviderCatalog['microsoft'].decisionsModel
Assert-True 'provider catalog has typesafe' $script:ProviderCatalog.ContainsKey('typesafe')
Assert-True 'provider catalog has aisense' $script:ProviderCatalog.ContainsKey('aisense')
Assert-True 'provider catalog has groq' $script:ProviderCatalog.ContainsKey('groq')

Remove-Item -Recurse -Force $env:RALPH_STATE_BASE -ErrorAction SilentlyContinue

Write-Host "== passed: $($script:Pass), failed: $($script:Fail) =="
if ($script:Fail -gt 0) { exit 1 }
exit 0
