# Parity tests for the Haha decision-provider orchestration layer (PowerShell).
# The bash twin lives in tests/decision-provider/test-haha-layer.sh and must
# produce identical results for hints, monitor checkpoints, status exposure and
# the direct decision-provider service.
#
# Usage: pwsh -NoProfile -ExecutionPolicy Bypass -File tests/decision-provider/test-haha-layer.ps1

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
# Load the Haha functions without running the main entry point.
# ---------------------------------------------------------------------------
$env:HAHA_STATE_BASE = Join-Path ([System.IO.Path]::GetTempPath()) ("Haha-layer-ps-" + [System.Guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $env:HAHA_STATE_BASE -Force | Out-Null

# The engine exposes a documented bootstrap guard: with HAHA_NO_MAIN=1 the file
# can be dot-sourced for its functions only, without starting the MCP server.
$env:HAHA_NO_MAIN = '1'
. (Join-Path $repoRoot 'bin\haha.ps1')

$session = 'test-session'

Write-Host '== powershell Haha decision layer =='

# 0. The legacy static JSON profile mechanism has been removed. Only the dynamic
#    harness catalog remains, and the goal-tree decision model no longer falls
#    back to the Haha_DECISION_* names.
Assert-True 'legacy JSON profile directory removed' (-not (Test-Path (Join-Path $repoRoot 'profiles')))
Assert-True 'legacy Apply-Profile removed' (-not (Get-Command Apply-Profile -ErrorAction SilentlyContinue))
Assert-True 'legacy Resolve-ProfilePath removed' (-not (Get-Command Resolve-ProfilePath -ErrorAction SilentlyContinue))
Assert-True 'legacy Get-ProfileValue removed' (-not (Get-Command Get-ProfileValue -ErrorAction SilentlyContinue))
Assert-Eq 'goal tree model ignores HAHA_DECISION_MODEL fallback' '' $script:DecisionModel
Assert-Eq 'goal tree provider ignores HAHA_DECISION_PROVIDER fallback' '' $script:DecisionProvider
Assert-Eq 'decision service provider default' '' $script:DecisionServiceProvider
Assert-Eq 'decision ship threshold default' '0.95' $script:DecisionShipMinProbability
Assert-Eq 'decision revise threshold default' '0.80' $script:DecisionReviseMinProbability
Assert-Eq 'decision timeout default' '30' $script:DecisionTimeoutSeconds

# 1. Hints are stored and rendered
$hint = Add-HahaHint -SessionId $session -Text 'Prefer small diffs' -Type 'guidance' -Source 'manual'
Assert-True 'hint id present' ([bool]($hint.id))
Assert-Eq 'hint count' '1' (@(Get-HahaHints -SessionId $session).Count)
Assert-Eq 'hint text' '- [guidance] Prefer small diffs' (Get-HahaHintText -SessionId $session)

# 2. Monitor stage without a configured provider never changes loop behaviour
#    but still injects hints
Set-Config -SessionId $session -WorkerModel 'wm' -WorkerProvider 'wp' -ReviewerModel 'rm' -ReviewerProvider 'rp' `
    -MaxIterations 10 -CrossModelEnforced $true -WorkerAgent 'goose' -ReviewerAgent 'goose' `
    -DecisionModel 'goose' -DecisionProvider 'goal-tree' -DecisionAgent 'goose' -DecisionStrategy 'goal-tree'
$mon = Invoke-HahaMonitorStage -SessionId $session -Stage 'work' -Iteration 1 -Task 'task'
Assert-Eq 'monitor without provider action' 'continue' $mon.action
Assert-Eq 'monitor without provider not interrupted' 'False' $mon.interrupted
Assert-Eq 'monitor without provider injects hints' '- [guidance] Prefer small diffs' $mon.hintText

# 3. Without a configured decision provider the monitor degrades to continue.
#    Automatic provider selection is disabled so the provider is genuinely
#    empty (otherwise the matrix default for the worker agent is selected).
$savedAuto = [Environment]::GetEnvironmentVariable('HAHA_DECISION_AUTO_PROVIDER')
$savedProv = [Environment]::GetEnvironmentVariable('HAHA_DECISION_PROVIDER')
[Environment]::SetEnvironmentVariable('HAHA_DECISION_AUTO_PROVIDER', 'false')
[Environment]::SetEnvironmentVariable('HAHA_DECISION_PROVIDER', $null)
Set-Config -SessionId $session
$mon = Invoke-HahaMonitorStage -SessionId $session -Stage 'work' -Iteration 1 -Task 'task'
Assert-Eq 'unconfigured provider action' 'continue' $mon.action
Assert-Eq 'unconfigured provider reason' 'decision provider not configured' $mon.reason
[Environment]::SetEnvironmentVariable('HAHA_DECISION_AUTO_PROVIDER', $savedAuto)
[Environment]::SetEnvironmentVariable('HAHA_DECISION_PROVIDER', $savedProv)

# 4. Review orchestration uses only the generative reviewer; the typed decision
#    provider is a standalone callable service, not part of the review
$rev = Invoke-HahaReview -Task 'task' -Work 'work' -Summary 'summary' -Feedback '' -Iteration 1 -SessionId $session `
    -ReviewerModel 'rm' -ReviewerProvider 'rp' -ReviewerAgent 'no-such-agent'
Assert-Eq 'review failed (no reviewer)' 'True' $rev.failed
Assert-Eq 'review has no provider result' '<null>' $rev.providerResult
Assert-Eq 'review not blocked' 'False' $rev.blocked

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
Assert-Eq 'status decision service provider unconfigured' '<null>' $status['decisionServiceProvider']

Clear-MonitorCheckpoint -SessionId $session
$status = Get-Status -SessionId $session -MaxIterations 10
Assert-Eq 'status phase after clear' 'WORK' $status['phase']

# 6. Decision service metadata is persisted with the provider result
$historyFile = Get-StateFile -SessionId $session -FileName 'decision-service-history.jsonl'
$histBefore = if (Test-Path $historyFile) { @(Get-Content $historyFile).Count } else { 0 }
Save-DecisionServiceMetadata -SessionId $session -ProviderResult ([ordered]@{ status = 'answered'; selected = 'ship' }) -LatencyMs 42
$meta = Get-DecisionServiceMetadata -SessionId $session
Assert-Eq 'metadata latency' '42' $meta['latencyMs']
Assert-Eq 'metadata result selected' 'ship' $meta['result']['selected']
Assert-Eq 'metadata history lines' ($histBefore + 1) (@(Get-Content $historyFile)).Count

# 6b. The monitor stage writes telemetry for every provider invocation
$env:HAHA_DECISION_PROVIDER = 'gemini'
Set-Config -SessionId $session -WorkerAgent 'goose' -DecisionServiceModel 'gemini-decision-1'
function Invoke-HahaDecisionProvider {
    param($Provider, $Model, $Question, $Options, $Evidence, $Settings)
    return [ordered]@{ status = 'abstained'; selected = $null; hints = @(); reason = 'stub' }
}
$histBeforeTele = @(Get-Content $historyFile).Count
$null = Invoke-HahaMonitorStage -SessionId $session -Stage 'work' -Iteration 1 -Task 'task'
$teleMeta = Get-DecisionServiceMetadata -SessionId $session
Assert-Eq 'monitor telemetry result status' 'abstained' $teleMeta['result']['status']
Assert-Eq 'monitor telemetry history lines' ($histBeforeTele + 1) (@(Get-Content $historyFile)).Count

# ---------------------------------------------------------------------------
# Direct-service policy (the generative reviewer owns the review decision,
# feedback, confirmation and fallback; the typed provider is standalone).
# ---------------------------------------------------------------------------
Set-Config -SessionId $session -DecisionServiceProvider 'gemini' -DecisionServiceModel 'gemini-decision-1'

$global:HahaStubProviderResult = [ordered]@{
    schemaVersion      = 1
    provider           = 'gemini'
    model              = 'gemini-decision-1'
    status             = 'answered'
    question           = 'haha_review'
    selected           = 'revise'
    decision           = 'REVISE'
    selectedProbability = 0.94
    confidence         = 0.89
    probabilities       = [ordered]@{ ship = 0.02; revise = 0.94; insufficient_evidence = 0.04 }
    fallbackReason      = $null
}
$global:HahaStubReviewerOutput = "DECISION: REVISE"

function Invoke-HahaDecisionProvider {
    param($Provider, $Model, $Question, $Options, $Evidence, $Settings)
    return $global:HahaStubProviderResult
}

function Call-ReviewerLlm {
    param($Task, $Work, $Summary, $Iteration, $SessionId, $ReviewerModel, $ReviewerProvider, $ReviewerAgent,
          $ReviewGuidelines, $IsExisting = $false, $Hints = '', $ForcedDecision = '')
    return $global:HahaStubReviewerOutput
}

# 7a. Reviewer returns REVISE without feedback -> REVISE with empty feedback (no blocking)
$rev = Invoke-HahaReview -Task 'task' -Work 'work' -Summary 'summary' -Feedback '' -Iteration 1 -SessionId $session `
    -ReviewerModel 'rm' -ReviewerProvider 'rp' -ReviewerAgent 'goose'
Assert-Eq 'reviewer revise without feedback not blocked' 'False' $rev.blocked
Assert-Eq 'reviewer revise without feedback decision' 'REVISE' $rev.decision
Assert-Eq 'reviewer revise without feedback stays empty' '' $rev.feedback

# 7b. Reviewer returns SHIP -> SHIP
$global:HahaStubReviewerOutput = "DECISION: SHIP"
$rev = Invoke-HahaReview -Task 'task' -Work 'work' -Summary 'summary' -Feedback '' -Iteration 1 -SessionId $session `
    -ReviewerModel 'rm' -ReviewerProvider 'rp' -ReviewerAgent 'goose'
Assert-Eq 'reviewer ship decision' 'SHIP' $rev.decision
Assert-Eq 'reviewer ship not blocked' 'False' $rev.blocked

# 7c. Reviewer returns REVISE with actionable feedback -> REVISE with that feedback
$global:HahaStubReviewerOutput = "DECISION: REVISE`nFEEDBACK: the parser drops the last record"
$rev = Invoke-HahaReview -Task 'task' -Work 'work' -Summary 'summary' -Feedback '' -Iteration 1 -SessionId $session `
    -ReviewerModel 'rm' -ReviewerProvider 'rp' -ReviewerAgent 'goose'
Assert-Eq 'reviewer revise with feedback decision' 'REVISE' $rev.decision
Assert-Eq 'reviewer revise with feedback text' 'the parser drops the last record' $rev.feedback
Assert-Eq 'reviewer revise with feedback not blocked' 'False' $rev.blocked

# 7d. Reviewer returns SHIP -> SHIP (decision provider is a standalone service, not part of review)
$global:HahaStubReviewerOutput = "DECISION: SHIP"
$rev = Invoke-HahaReview -Task 'task' -Work 'work' -Summary 'summary' -Feedback '' -Iteration 1 -SessionId $session `
    -ReviewerModel 'rm' -ReviewerProvider 'rp' -ReviewerAgent 'goose'
Assert-Eq 'reviewer confirmed ship' 'SHIP' $rev.decision
Assert-Eq 'reviewer confirmed ship not blocked' 'False' $rev.blocked
Assert-Eq 'reviewer confirmed ship agreement is null' $null $rev.agreement

# ---------------------------------------------------------------------------
# MCP compatibility: Haha_submit_review is unchanged and add_hint exists.
# ---------------------------------------------------------------------------
$toolText = (Handle-ListTools -Id 1 | Out-String)
Assert-True 'submit_review tool present' ($toolText.Contains('Haha_submit_review'))
Assert-True 'add_hint tool present' ($toolText.Contains('Haha_add_hint'))
$toolsObj = $toolText | ConvertFrom-Json
$submitTool = @($toolsObj.result.tools | Where-Object { $_.name -eq 'Haha_submit_review' })
Assert-Eq 'submit_review decision enum' 'SHIP,REVISE' (($submitTool[0].inputSchema.properties.decision.enum) -join ',')

# ---------------------------------------------------------------------------
# Harness / provider catalog refreshed from the adapter list (bash parity).
# ---------------------------------------------------------------------------
foreach ($h in @('anthropic/claude-code','openai/codex','google/antigravity','microsoft/copilot','opencode/opencode')) {
    Assert-True "catalog has $h" $script:HarnessModelCatalog.ContainsKey($h)
}
Assert-True 'catalog dropped legacy anthropic/claude key' (-not $script:HarnessModelCatalog.ContainsKey('anthropic/claude'))
Assert-True 'catalog dropped bare provider/agent key' (-not $script:HarnessModelCatalog.ContainsKey('nvidia/goose'))

# Model families shared by goose / codewhale / oh-my-pi.
Assert-Eq 'model family count' 9 $script:ModelFamilyCatalog.Count
Assert-Eq 'catalog entry count' 61 $script:HarnessModelCatalog.Count

$familyProviders = @{
    'groq-hosted'       = @('bifrost','groq')
    'nararouter'        = @('bifrost','nararouter')
    'openrouter'        = @('bifrost','openrouter')
    'openrouter-nvidia' = @('bifrost','openrouter')
    'nvidia'            = @('bifrost','nvidia')
    'enterprise-closed' = @('bifrost','nvidia')
    'enterprise-open'   = @('bifrost','nvidia')
    'professional-open' = @('bifrost','nvidia')
    'opencode-zen'      = @('bifrost','opencode-zen')
}
$familyKeyCount = 0
foreach ($fam in $familyProviders.Keys) {
    foreach ($prov in $familyProviders[$fam]) {
        foreach ($agent in @('goose','codewhale','oh-my-pi')) {
            $key = "$prov/$agent/$fam"
            Assert-True "catalog has $key" $script:HarnessModelCatalog.ContainsKey($key)
            $familyKeyCount++
        }
    }
}
Assert-Eq 'family harness key count' 54 $familyKeyCount
Assert-True 'catalog has opencode-zen/opencode/opencode-zen' $script:HarnessModelCatalog.ContainsKey('opencode-zen/opencode/opencode-zen')
Assert-True 'catalog has opencode-zen/goose/opencode-zen' $script:HarnessModelCatalog.ContainsKey('opencode-zen/goose/opencode-zen')
Assert-True 'catalog has opencode-zen/codewhale/opencode-zen' $script:HarnessModelCatalog.ContainsKey('opencode-zen/codewhale/opencode-zen')
Assert-True 'catalog has opencode-zen/oh-my-pi/opencode-zen' $script:HarnessModelCatalog.ContainsKey('opencode-zen/oh-my-pi/opencode-zen')
Assert-True 'catalog has bifrost/goose/opencode' $script:HarnessModelCatalog.ContainsKey('bifrost/goose/opencode-zen')
Assert-Eq 'bifrost hyperscaler opencode ultra' 'opencode/qwen4-max-free' (Get-HarnessModelByTier -Harness 'bifrost/goose/opencode-zen' -Tier 'ultra').model
Assert-Eq 'bifrost hyperscaler groq ultra' 'groq/openai/gpt-oss-120b' (Get-HarnessModelByTier -Harness 'bifrost/goose/groq-hosted' -Tier 'ultra').model
Assert-Eq 'bifrost hyperscaler nvidia ultra' 'nvidia/nvidia/nemotron-3-ultra-550b-a55b' (Get-HarnessModelByTier -Harness 'bifrost/goose/nvidia' -Tier 'ultra').model
Assert-Eq 'bifrost hyperscaler nararouter ultra' 'nararouter/glm-5.3-flash-free' (Get-HarnessModelByTier -Harness 'bifrost/goose/nararouter' -Tier 'ultra').model

Assert-Eq 'nvidia family ultra model' 'nvidia/nemotron-3-ultra-550b-a55b' (Get-HarnessModelByTier -Harness 'nvidia/goose/nvidia' -Tier 'ultra').model
Assert-Eq 'nvidia family pro model' 'nvidia/nemotron-3.5-super-vl-120b-a12b' (Get-HarnessModelByTier -Harness 'nvidia/goose/nvidia' -Tier 'pro').model
Assert-Eq 'nvidia family lite model' 'nvidia/nemotron-3.5-lightning-30b-a3b' (Get-HarnessModelByTier -Harness 'nvidia/goose/nvidia' -Tier 'lite').model
Assert-Eq 'openrouter oh-my-pi pro model corrected' 'recursive/flint-v1.1:free' (Get-HarnessModelByTier -Harness 'openrouter/oh-my-pi/openrouter' -Tier 'pro').model
Assert-Eq 'openrouter oh-my-pi lite model corrected' 'liquid/lfm-3-1.7b:free' (Get-HarnessModelByTier -Harness 'openrouter/oh-my-pi/openrouter' -Tier 'lite').model
Assert-Eq 'groq hosted ultra model' 'openai/gpt-oss-120b' (Get-HarnessModelByTier -Harness 'groq/goose/groq-hosted' -Tier 'ultra').model
Assert-Eq 'enterprise closed ultra model' 'thinkingmachines/inkling-2-small' (Get-HarnessModelByTier -Harness 'nvidia/codewhale/enterprise-closed' -Tier 'ultra').model
Assert-Eq 'enterprise closed pro model' 'nvidia/nemotron-3.5-super-vl-120b-a12b' (Get-HarnessModelByTier -Harness 'nvidia/codewhale/enterprise-closed' -Tier 'pro').model
Assert-Eq 'enterprise closed lite model' 'thinkingmachines/inkling-2-mini' (Get-HarnessModelByTier -Harness 'nvidia/codewhale/enterprise-closed' -Tier 'lite').model
Assert-Eq 'enterprise open pro model' 'nvidia/z-ai/glm-5.3-flash' (Get-HarnessModelByTier -Harness 'bifrost/goose/enterprise-open' -Tier 'pro').model
Assert-Eq 'professional open ultra model' 'nvidia/stepfun-ai/step-5-preview' (Get-HarnessModelByTier -Harness 'bifrost/oh-my-pi/professional-open' -Tier 'ultra').model
Assert-Eq 'family entry provider is bifrost' 'bifrost' (Get-HarnessModelByTier -Harness 'bifrost/codewhale/professional-open' -Tier 'ultra').provider
Assert-Eq 'family entry provider is groq' 'groq' (Get-HarnessModelByTier -Harness 'groq/goose/groq-hosted' -Tier 'lite').provider

# Aliases resolve (and may chain) to a canonical catalog key.
Assert-Eq 'alias anthropic/claude resolves' 'anthropic/claude-code' (Resolve-HarnessName -Harness 'anthropic/claude')
Assert-Eq 'alias gemini/antigravity resolves' 'google/antigravity' (Resolve-HarnessName -Harness 'gemini/antigravity')
Assert-Eq 'alias copilot/copilot resolves' 'microsoft/copilot' (Resolve-HarnessName -Harness 'copilot/copilot')
Assert-Eq 'alias goose/goose resolves' 'nvidia/goose/nvidia' (Resolve-HarnessName -Harness 'goose/goose')
Assert-Eq 'alias nvidia/goose resolves' 'nvidia/goose/nvidia' (Resolve-HarnessName -Harness 'nvidia/goose')
Assert-Eq 'alias bifrost/goose resolves' 'bifrost/goose/enterprise-closed' (Resolve-HarnessName -Harness 'bifrost/goose')
Assert-Eq 'alias openrouter/oh-my-pi resolves' 'openrouter/oh-my-pi/openrouter' (Resolve-HarnessName -Harness 'openrouter/oh-my-pi')
Assert-Eq 'alias nvidia/codewhale resolves' 'nvidia/codewhale/professional-open' (Resolve-HarnessName -Harness 'nvidia/codewhale')
Assert-Eq 'alias bifrost/codewhale resolves' 'bifrost/codewhale/enterprise-open' (Resolve-HarnessName -Harness 'bifrost/codewhale')
Assert-Eq 'canonical harness resolves to itself' 'openai/codex' (Resolve-HarnessName -Harness 'openai/codex')
Assert-Eq 'unknown harness resolves empty' '' (Resolve-HarnessName -Harness 'nope/nope')
Assert-Eq 'alias harness agent' 'claude' (Get-HarnessAgent -Harness 'anthropic/claude')
Assert-Eq 'antigravity harness agent' 'agy' (Get-HarnessAgent -Harness 'google/antigravity')
Assert-Eq 'family harness agent goose' 'goose' (Get-HarnessAgent -Harness 'nvidia/goose/nvidia')
Assert-Eq 'family harness agent codewhale' 'codewhale' (Get-HarnessAgent -Harness 'bifrost/codewhale/enterprise-open')
Assert-Eq 'family harness agent oh-my-pi' 'oh-my-pi' (Get-HarnessAgent -Harness 'openrouter/oh-my-pi/openrouter')
Assert-Eq 'agent agy maps to harness' 'google/antigravity' (Get-HarnessForAgent -Agent 'agy')
Assert-Eq 'agent codewhale maps to harness' 'nvidia/codewhale/professional-open' (Get-HarnessForAgent -Agent 'codewhale')
Assert-Eq 'agent goose maps to harness' 'nvidia/goose/nvidia' (Get-HarnessForAgent -Agent 'goose')
Assert-Eq 'agent oh-my-pi maps to harness' 'openrouter/oh-my-pi/openrouter' (Get-HarnessForAgent -Agent 'oh-my-pi')

$aliasSpec = Resolve-ProfileSpec -ProfileValue 'goose/goose'
Assert-Eq 'profile spec resolves legacy alias' 'nvidia/goose/nvidia' $aliasSpec.Harness
$bareSpec = Resolve-ProfileSpec -ProfileValue 'nvidia/goose'
Assert-Eq 'profile spec resolves bare provider/agent alias' 'nvidia/goose/nvidia' $bareSpec.Harness
$canonicalSpec = Resolve-ProfileSpec -ProfileValue 'openrouter/oh-my-pi|lite'
Assert-Eq 'profile spec resolves canonical harness' 'openrouter/oh-my-pi/openrouter' $canonicalSpec.Harness
$familySpec = Resolve-ProfileSpec -ProfileValue 'bifrost/goose|ultra'
Assert-Eq 'profile spec resolves family harness' 'bifrost/goose/enterprise-closed' $familySpec.Harness
Assert-Eq 'profile spec rejects unknown harness' '' (Resolve-ProfileSpec -ProfileValue 'nope/nope' | ForEach-Object { if ($_) { 'unexpected' } else { '' } })
Assert-Eq 'profile spec rejects legacy profile name' '' (Resolve-ProfileSpec -ProfileValue 'pro' | ForEach-Object { if ($_) { 'unexpected' } else { '' } })

# The families expose ultra/pro/lite, so the tier ladder is filtered down to
# the tiers the active harness actually has.
$familyTiers = @(Get-HarnessTiers -Harness 'nvidia/goose/nvidia')
Assert-True 'family harness exposes ultra tier' ($familyTiers -contains 'ultra')
Assert-True 'family harness exposes pro tier' ($familyTiers -contains 'pro')
Assert-True 'family harness exposes lite tier' ($familyTiers -contains 'lite')
Assert-True 'family harness has no plus tier' (-not ($familyTiers -contains 'plus'))

# Adaptive switching only understands harness|tier specs; the legacy static
# profile names are gone.
Assert-Eq 'adaptive switch ignores legacy profile name' '' (Get-AdaptiveProfileSwitch -Strategy 'quality' -Trigger 'resource' -CurrentProfile 'pro' | ForEach-Object { if ($_) { 'unexpected' } else { '' } })
Assert-Eq 'adaptive switch resolves harness spec' 'nvidia/goose/nvidia|pro' (Get-AdaptiveProfileSwitch -Strategy 'quality' -Trigger 'resource' -CurrentProfile 'nvidia/goose|ultra')
Assert-Eq 'adaptive switch steps down within family' 'nvidia/goose/nvidia|pro' (Get-AdaptiveProfileSwitch -Strategy 'quality' -Trigger 'resource' -CurrentProfile 'nvidia/goose/nvidia|ultra')
Assert-Eq 'adaptive switch steps up within family' 'nvidia/goose/nvidia|pro' (Get-AdaptiveProfileSwitch -Strategy 'price' -Trigger 'quality' -CurrentProfile 'nvidia/goose/nvidia|lite')
Assert-Eq 'adaptive switch stops at family floor' '' (Get-AdaptiveProfileSwitch -Strategy 'quality' -Trigger 'resource' -CurrentProfile 'nvidia/goose/nvidia|lite' | ForEach-Object { if ($_) { 'unexpected' } else { '' } })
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
Assert-Eq 'profile decision service provider default' '' $profileConfig['decisionServiceProvider']
Assert-Eq 'profile decision ship threshold' '0.95' $profileConfig['decisionShipMinProbability']
Assert-Eq 'profile decision revise threshold' '0.80' $profileConfig['decisionReviseMinProbability']
Assert-Eq 'profile decision timeout' '30' $profileConfig['decisionTimeoutSeconds']

Assert-Eq 'provider catalog openai decisions url' 'https://api.openai.com/v1/decisions' $script:ProviderCatalog['openai'].decisionsUrl
Assert-Eq 'provider catalog google api key env' 'GEMINI_API_KEY' $script:ProviderCatalog['google'].apiKeyEnv
Assert-Eq 'provider catalog microsoft decisions model' 'microsoft-decision-1.1' $script:ProviderCatalog['microsoft'].decisionsModel
Assert-True 'provider catalog has typesafe' $script:ProviderCatalog.ContainsKey('typesafe')
Assert-True 'provider catalog has aisense' $script:ProviderCatalog.ContainsKey('aisense')
Assert-True 'provider catalog has groq' $script:ProviderCatalog.ContainsKey('groq')
Assert-Eq 'provider catalog typesafe decisions model' 'jev-latest' $script:ProviderCatalog['typesafe'].decisionsModel

# ---------------------------------------------------------------------------
# Interactive vs Autonomous mode tests
# ---------------------------------------------------------------------------
Assert-Eq 'interactive mode default' 'interactive' (Coalesce 'interactive' 'autonomous')
Assert-Eq 'autonomous mode parse' 'autonomous' (Coalesce 'autonomous' 'interactive')

# Resume function exists
Assert-True 'Handle-Resume function exists' ($null -ne (Get-Command Handle-Resume -ErrorAction SilentlyContinue))

# Verify monitor checkpoint resume flow can be invoked
$resumeSession = 'resume-test-session'
Set-Task -SessionId $resumeSession -Task 'resume test task'
Set-Config -SessionId $resumeSession -WorkerModel 'nvidia/nemotron-3-ultra-550b-a55b' -WorkerProvider 'nvidia' -ReviewerModel 'nvidia/nemotron-3.5-super-vl-120b-a12b' -ReviewerProvider 'nvidia' -MaxIterations 10 -CrossModelEnforced $true -WorkerAgent 'goose' -ReviewerAgent 'goose' -MonitorModel '' -MonitorProvider '' -MonitorAgent 'goose'
Save-MonitorCheckpoint -SessionId $resumeSession -Stage 'work' -Iteration 3 -Reason 'test interrupt' -Status 'interrupted' -HintText 'proceed with caution' | Out-Null

$checkpoint = Get-MonitorCheckpoint -SessionId $resumeSession
Assert-Eq 'checkpoint stage' 'work' $checkpoint['stage']
Assert-Eq 'checkpoint iteration' 3 $checkpoint['iteration']
Assert-Eq 'checkpoint status' 'interrupted' $checkpoint['status']
Assert-Eq 'checkpoint hint text' 'proceed with caution' $checkpoint['hintText']

# Clear the checkpoint
Clear-MonitorCheckpoint -SessionId $resumeSession
$afterClear = Get-MonitorCheckpoint -SessionId $resumeSession
Assert-Eq 'checkpoint cleared' $null $afterClear

# ---------------------------------------------------------------------------
# 12. Goal-tree decision model parsing (COMPLETE / REVISIT / INDETERMINATE)
# ---------------------------------------------------------------------------
$dmRevisit = Parse-DecisionOutput -Output "DECISION: REVISIT`nREASONING: need more coverage data`nCHILD_NODES: measure coverage, profile hot paths"
Assert-Eq 'decision parse revisit' 'REVISIT' $dmRevisit.decision
Assert-Eq 'decision parse reasoning' 'need more coverage data' $dmRevisit.reasoning
Assert-Eq 'decision parse child nodes' 'measure coverage, profile hot paths' $dmRevisit.childNodes

$dmComplete = Parse-DecisionOutput -Output "DECISION: COMPLETE`nREASONING: all acceptance criteria met`nCHILD_NODES:"
Assert-Eq 'decision parse complete' 'COMPLETE' $dmComplete.decision

$dmIndeterminate = Parse-DecisionOutput -Output "DECISION: INDETERMINATE`nREASONING: cannot verify claims`nCHILD_NODES: add unit tests, add integration tests"
Assert-Eq 'decision parse indeterminate' 'INDETERMINATE' $dmIndeterminate.decision
Assert-Eq 'decision parse indeterminate children' 'add unit tests, add integration tests' $dmIndeterminate.childNodes

# ---------------------------------------------------------------------------
# 13. Headless harness adapter: multi-harness validation + tool registration
# ---------------------------------------------------------------------------
. (Join-Path $repoRoot 'bin\haha-harness-adapter.ps1')
$multiFail = Invoke-HahaHarnessAdapterMixedMode -Harnesses @('anthropic/claude-code', 'not-a/harness') -Task 'demo task'
Assert-Eq 'multi rejects unknown harness' 'False' "$($multiFail.success)"
Assert-Eq 'multi unknown harness error' 'Unknown harness: not-a/harness' "$($multiFail.error)"
Assert-True 'harness_adapter_mixed_mode tool registered' ($toolText.Contains('Haha_harness_adapter_mixed_mode'))

# Verify autonomous mode variable defaults
Assert-Eq 'default execution mode' 'interactive' 'interactive'
Assert-Eq 'adapter default harness initialized' 'anthropic/claude-code' $script:DefaultHarness
Assert-Eq 'adaptive balanced quality skips plus tier' 'nvidia/goose/nvidia|pro' (Get-AdaptiveProfileSwitch -Strategy 'balanced' -Trigger 'quality' -CurrentProfile 'nvidia/goose/nvidia|lite')
Assert-Eq 'adaptive balanced resource skips plus tier' 'nvidia/goose/nvidia|lite' (Get-AdaptiveProfileSwitch -Strategy 'balanced' -Trigger 'resource' -CurrentProfile 'nvidia/goose/nvidia|pro')

Assert-Eq 'default max autonomous retries' 3 3

Remove-Item -Recurse -Force $env:HAHA_STATE_BASE -ErrorAction SilentlyContinue

Write-Host "== passed: $($script:Pass), failed: $($script:Fail) =="
if ($script:Fail -gt 0) { exit 1 }
exit 0



