# Parity tests for the typed Decisions API provider layer (PowerShell implementation).
# The bash twin lives in tests/decision-provider/test-decision-provider.sh and must
# produce identical normalized results and threshold verdicts.
#
# Usage: pwsh -NoProfile -ExecutionPolicy Bypass -File tests/decision-provider/test-decision-provider.ps1

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$testDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$repoRoot = (Resolve-Path (Join-Path $testDir '..\..')).Path
$fixtures = Join-Path $testDir 'fixtures'

Import-Module (Join-Path $repoRoot 'bin\decision-provider.psm1') -Force -DisableNameChecking -WarningAction SilentlyContinue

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

function Assert-Contains {
    param([string]$Label, [string]$Needle, [string]$Haystack)
    if ($Haystack -and $Haystack.Contains($Needle)) {
        $script:Pass++
        Write-Host "  ok   $Label"
    }
    else {
        $script:Fail++
        Write-Host "  FAIL $Label : '$Needle' not found in '$Haystack'"
    }
}

function Get-Fixture {
    param([string]$Name)
    return (Get-Content (Join-Path $fixtures $Name) -Raw | ConvertFrom-Json)
}

$reviewOptions = @('ship', 'revise', 'insufficient_evidence')
$monitorOptions = @('proceed', 'interrupt')
$settings = Get-DecisionProviderSettings -Config @{ decisionMode = 'shadow' }

Write-Host '== powershell decision provider parity =='

# 1. OpenAI style ordered answers array, SHIP
$n = ConvertTo-NormalizedDecision -Provider 'openai' -Model 'gpt-6-luna' -Question 'haha_review' -Options $reviewOptions -Response (Get-Fixture 'openai-ship.json')
Assert-Eq 'openai-ship status' 'answered' $n.status
Assert-Eq 'openai-ship selected' 'ship' $n.selected
Assert-Eq 'openai-ship decision' 'SHIP' $n.decision
Assert-Eq 'openai-ship probability' '0.97' $n.selectedProbability
Assert-Eq 'openai-ship confidence' '0.93' $n.confidence
Assert-Eq 'openai-ship schemaVersion' '1' $n.schemaVersion
$v = Test-DecisionThresholds -Normalized $n -Settings $settings
Assert-Eq 'openai-ship accepted' 'true' $v.accepted
Assert-Eq 'openai-ship verdict' 'SHIP' $v.decision

# 2. OpenAI style ordered answers array, REVISE
$n = ConvertTo-NormalizedDecision -Provider 'openai' -Model 'gpt-6-luna' -Question 'haha_review' -Options $reviewOptions -Response (Get-Fixture 'openai-revise.json')
Assert-Eq 'openai-revise decision' 'REVISE' $n.decision
Assert-Eq 'openai-revise probabilities keyed by option id' '0.94' $n.probabilities.revise
$v = Test-DecisionThresholds -Normalized $n -Settings $settings
Assert-Eq 'openai-revise accepted' 'true' $v.accepted
Assert-Eq 'openai-revise verdict' 'REVISE' $v.decision

# 3. Gemini style object map, insufficient_evidence always abstains
$n = ConvertTo-NormalizedDecision -Provider 'gemini' -Model 'gemini-decision-1' -Question 'haha_review' -Options $reviewOptions -Response (Get-Fixture 'gemini-insufficient-evidence.json')
Assert-Eq 'gemini-insufficient status' 'answered' $n.status
Assert-Eq 'gemini-insufficient selected' 'insufficient_evidence' $n.selected
Assert-Eq 'gemini-insufficient decision' $null $n.decision
$v = Test-DecisionThresholds -Normalized $n -Settings $settings
Assert-Eq 'gemini-insufficient not accepted' 'false' $v.accepted
Assert-Contains 'gemini-insufficient reason' 'insufficient_evidence' $v.reason

# 4. Gemini object map, SHIP but low confidence -> abstains on confidence
$n = ConvertTo-NormalizedDecision -Provider 'gemini' -Model 'gemini-decision-1' -Question 'haha_review' -Options $reviewOptions -Response (Get-Fixture 'gemini-ship-low-confidence.json')
Assert-Eq 'gemini-low-confidence decision' 'SHIP' $n.decision
Assert-Eq 'gemini-low-confidence confidence' '0.55' $n.confidence
$v = Test-DecisionThresholds -Normalized $n -Settings $settings
Assert-Eq 'gemini-low-confidence not accepted' 'false' $v.accepted
Assert-Contains 'gemini-low-confidence reason' 'confidence' $v.reason

# 5. Refusal is treated as abstention, never as negative review evidence
$n = ConvertTo-NormalizedDecision -Provider 'microsoft-foundry' -Model 'Microsoft-Decision-1.1' -Question 'haha_review' -Options $reviewOptions -Response (Get-Fixture 'foundry-refusal.json')
Assert-Eq 'foundry-refusal status' 'refused' $n.status
Assert-Eq 'foundry-refusal decision' $null $n.decision
$v = Test-DecisionThresholds -Normalized $n -Settings $settings
Assert-Eq 'foundry-refusal not accepted' 'false' $v.accepted

# 6. Unknown option names produce no decision
$n = ConvertTo-NormalizedDecision -Provider 'openai' -Model 'gpt-6-luna' -Question 'haha_review' -Options $reviewOptions -Response (Get-Fixture 'malformed-unknown-option.json')
Assert-Eq 'unknown-option status' 'abstained' $n.status
Assert-Eq 'unknown-option selected' $null $n.selected
$v = Test-DecisionThresholds -Normalized $n -Settings $settings
Assert-Eq 'unknown-option not accepted' 'false' $v.accepted

# 7. Monitor question maps the interrupt option to the INTERRUPT verdict
$n = ConvertTo-NormalizedDecision -Provider 'gemini' -Model 'gemini-decision-1' -Question 'haha_monitor' -Options $monitorOptions -Response (Get-Fixture 'gemini-monitor-interrupt.json')
Assert-Eq 'monitor selected' 'interrupt' $n.selected
Assert-Eq 'monitor hints' 'Only modify files listed in the acceptance criteria.' @($n.hints)[0]
$v = Test-DecisionThresholds -Normalized $n -Settings $settings
Assert-Eq 'monitor accepted' 'true' $v.accepted
Assert-Eq 'monitor verdict' 'INTERRUPT' $v.decision

# 8. Base URL rules: HTTPS required except for loopback
if (Test-DecisionBaseUrl -Url 'https://api.openai.com/v1') { $script:Pass++; Write-Host '  ok   https base url accepted' } else { $script:Fail++; Write-Host '  FAIL https base url rejected' }
if (Test-DecisionBaseUrl -Url 'http://example.com/v1') { $script:Fail++; Write-Host '  FAIL remote http base url accepted' } else { $script:Pass++; Write-Host '  ok   remote http base url rejected' }
if (Test-DecisionBaseUrl -Url 'http://127.0.0.1:8080/v1') { $script:Pass++; Write-Host '  ok   loopback http base url accepted' } else { $script:Fail++; Write-Host '  FAIL loopback http base url rejected' }

# 9. Request body shapes per provider
$body = New-DecisionRequestBody -Provider 'openai' -Model 'gpt-6-luna' -Question 'haha_review' -Options $reviewOptions -Evidence (@{ task = 't' })
Assert-Eq 'openai body has input' 't' (($body.input | ConvertFrom-Json).task)
Assert-Eq 'openai body question type' 'choice' $body.questions[0].type
Assert-Eq 'openai body choices count' '3' @($body.questions[0].choices).Count
$body = New-DecisionRequestBody -Provider 'gemini' -Model 'gemini-decision-1' -Question 'haha_review' -Options $reviewOptions -Evidence (@{ task = 't' })
Assert-Eq 'gemini body question map' 'choice' $body.questions.haha_review.type
Assert-Eq 'gemini body criteria keys' '3' @($body.questions.haha_review.criteria.Keys).Count
$body = New-DecisionRequestBody -Provider 'microsoft-foundry' -Model 'Microsoft-Decision-1.1' -Question 'haha_review' -Options $reviewOptions -Evidence (@{ task = 't' })
Assert-Eq 'foundry body uses state' 't' (($body.state | ConvertFrom-Json).task)

# 10. Evidence envelope is bounded and flagged when truncated
$ev = New-DecisionEvidence -Task 'task' -Work 'work' -Summary 'summary' -Feedback 'feedback' -Guidelines 'guidelines' -Stage 'review' -Iteration 1
Assert-Eq 'evidence truncated flag' 'false' $ev.truncated
Assert-Eq 'evidence question' 'haha_review' $ev.question
$ev = New-DecisionEvidence -Task ('x' * 9000) -Work 'work' -Summary 'summary' -Feedback 'feedback' -Guidelines 'guidelines' -Stage 'review' -Iteration 1
Assert-Eq 'long evidence truncated' 'true' $ev.truncated

# 11. Retry policy: retry exactly once for 408/429/5xx, honour Retry-After,
#     never retry auth errors. The request implementation is injected so the
#     retry loop can be exercised without a network.
function New-RequestStub {
    param([int[]]$Codes, [string]$RetryAfter = '', [string]$ErrorMessage = '')
    $global:HahaStubState = @{ codes = @($Codes); retryAfter = $RetryAfter; error = $ErrorMessage }
    return {
        param($Uri, $Headers, $Body, $TimeoutSeconds)
        $state = $global:HahaStubState
        $code = 200
        if ($state.codes.Count -gt 0) {
            $code = [int]$state.codes[0]
            if ($state.codes.Count -gt 1) { $state.codes = @($state.codes | Select-Object -Skip 1) }
            else { $state.codes = @() }
        }
        return [ordered]@{
            ok         = ($code -ge 200 -and $code -lt 300)
            statusCode = $code
            content    = '{"answers":[]}'
            error      = $state.error
            retryAfter = $state.retryAfter
        }
    }
}

$transportParams = @{
    Provider       = 'gemini'
    Uri            = 'https://example.invalid/decisions'
    Headers        = @{}
    Body           = '{}'
    TimeoutSeconds = 5
    Transport      = 'rest'
    BaseUrl        = 'https://example.invalid'
    RequestFile    = ''
}

$r = Invoke-DecisionTransport @transportParams -RequestScript (New-RequestStub @(429, 200))
Assert-Eq 'retry on 429 attempts' '2' $r.attempts
Assert-Eq 'retry on 429 final code' '200' $r.statusCode

$r = Invoke-DecisionTransport @transportParams -RequestScript (New-RequestStub @(503, 503))
Assert-Eq 'retry on 5xx happens only once' '2' $r.attempts
Assert-Eq 'retry on 5xx final code' '503' $r.statusCode

$r = Invoke-DecisionTransport @transportParams -RequestScript (New-RequestStub @(401, 200))
Assert-Eq 'auth error is not retried' '1' $r.attempts
Assert-Eq 'auth error code preserved' '401' $r.statusCode

$sw = [System.Diagnostics.Stopwatch]::StartNew()
$r = Invoke-DecisionTransport @transportParams -RequestScript (New-RequestStub @(429, 200) -RetryAfter '1')
$sw.Stop()
Assert-Eq 'retry-after is reported' '1' $r.retryAfter
if ($sw.Elapsed.TotalSeconds -ge 1) {
    $script:Pass++
    Write-Host '  ok   retry-after delay honoured'
}
else {
    $script:Fail++
    Write-Host "  FAIL retry-after delay honoured : waited $($sw.Elapsed.TotalSeconds)s"
}

# 12. Retry classification helpers (parity with dp_retryable_code / dp_retry_delay)
Assert-Eq '408 is retryable' 'True' (Test-DecisionRetryable -StatusCode 408)
Assert-Eq '429 is retryable' 'True' (Test-DecisionRetryable -StatusCode 429)
Assert-Eq '503 is retryable' 'True' (Test-DecisionRetryable -StatusCode 503)
Assert-Eq 'network error is retryable' 'True' (Test-DecisionRetryable -StatusCode 0 -ErrorMessage 'network request failed')
Assert-Eq '401 is not retryable' 'False' (Test-DecisionRetryable -StatusCode 401)
Assert-Eq '400 is not retryable' 'False' (Test-DecisionRetryable -StatusCode 400)
Assert-Eq '200 is not retryable' 'False' (Test-DecisionRetryable -StatusCode 200)
Assert-Eq 'retry delay default' '1' (Get-DecisionRetryDelay -RetryAfter '')
Assert-Eq 'retry delay honours retry-after' '3' (Get-DecisionRetryDelay -RetryAfter '3')
Assert-Eq 'retry delay ignores garbage retry-after' '1' (Get-DecisionRetryDelay -RetryAfter 'soon')

# OpenRouter / OpenCode / Bifrost / TypeSafe / AISense adapters.
Assert-Eq 'openrouter base url' 'https://openrouter.ai/api/alpha' (Resolve-DecisionBaseUrl -Provider 'openrouter')
Assert-Eq 'openrouter decisions uri' 'https://openrouter.ai/api/alpha/decisions' (Get-DecisionRequestUri -Provider 'openrouter' -Question 'haha_review' -BaseUrl (Resolve-DecisionBaseUrl -Provider 'openrouter'))
Assert-Eq 'opencode systemone uri' 'https://opencode.ai/inference/systemone/v1/systemone' (Get-DecisionRequestUri -Provider 'opencode' -Question 'haha_review' -BaseUrl (Resolve-DecisionBaseUrl -Provider 'opencode'))
Assert-Eq 'typesafe systemone uri' 'https://api.typesafe.ai/v1/systemone' (Get-DecisionRequestUri -Provider 'typesafe' -Question 'haha_review' -BaseUrl (Resolve-DecisionBaseUrl -Provider 'typesafe'))
Assert-Eq 'aisense decide uri' 'https://aisenseapi.com/services/v1/decide' (Get-DecisionRequestUri -Provider 'aisense' -Question 'haha_review' -BaseUrl (Resolve-DecisionBaseUrl -Provider 'aisense'))
$body = New-DecisionRequestBody -Provider 'openrouter' -Model 'perplexity/pplx-decider-v1.3:free' -Question 'haha_review' -Options $reviewOptions -Evidence (@{ task = 't' })
Assert-Eq 'openrouter body uses questions array' 'choice' $body.questions[0].type
$body = New-DecisionRequestBody -Provider 'opencode' -Model 'jev-1.13-free' -Question 'haha_review' -Options $reviewOptions -Evidence (@{ task = 't' })
Assert-Eq 'opencode body uses state' 't' ($body.state | ConvertFrom-Json).task
Assert-Eq 'opencode body criteria keys' '3' @($body.questions.haha_review.criteria.Keys).Count
$settings = Get-DecisionProviderSettings -Config (@{ decisionServiceProvider = 'openrouter' })
Assert-Eq 'openrouter default model' 'perplexity/pplx-decider-v1.3:free' $settings.model
Assert-Eq 'openrouter supported' 'True' "$($settings.supported)"
$settings = Get-DecisionProviderSettings -Config (@{ decisionServiceProvider = 'aisense';  })
Assert-Eq 'aisense supported' 'True' "$($settings.supported)"

# HAHA env configures the provider; aliases normalize.
$env:HAHA_DECISION_PROVIDER = 'google'
$settings = Get-DecisionProviderSettings -Config (@{ decisionMode = 'shadow' })
Assert-Eq 'haha env wins and google normalizes' 'gemini' $settings.provider
Remove-Item Env:HAHA_DECISION_PROVIDER -ErrorAction SilentlyContinue
$settings = Get-DecisionProviderSettings -Config (@{ decisionMode = 'shadow'; decisionServiceProvider = 'microsoft' })
Assert-Eq 'microsoft alias maps to copilot' 'microsoft-copilot' $settings.provider
Assert-Eq 'alias is preserved for diagnostics' 'microsoft' $settings.alias
Assert-Eq 'normalizedProvider mirrors provider' 'microsoft-copilot' $settings.normalizedProvider
Assert-Eq 'copilot default model' 'microsoft-decision-1.1' $settings.model
Assert-Eq 'copilot endpoint' 'http://api.individual.githubcopilot.com/v1/systemone' (Get-DecisionRequestUri -Provider 'microsoft-copilot' -Question 'haha_review' -BaseUrl (Resolve-DecisionBaseUrl -Provider 'microsoft-copilot'))
$body = New-DecisionRequestBody -Provider 'microsoft-copilot' -Model 'microsoft-decision-1.1' -Question 'haha_review' -Options $reviewOptions -Evidence (@{ task = 't' })
Assert-Eq 'copilot body uses state' 't' ($body.state | ConvertFrom-Json).task

# Copilot credential precedence:
#   MICROSOFT_COPILOT_API_KEY -> COPILOT_GITHUB_TOKEN -> GITHUB_TOKEN -> GH_TOKEN
function Get-CopilotAuth {
    $h = Get-DecisionRequestHeaders -Provider 'microsoft-copilot'
    foreach ($k in $h.Keys) {
        if ($k -eq 'Authorization') { return [string]$h[$k] }
    }
    return ''
}
$copilotEnvNames = @(
    'MICROSOFT_COPILOT_API_KEY', 'MICROSOFT_COPILOT_TOKEN',
    'COPILOT_GITHUB_TOKEN', 'GITHUB_TOKEN', 'GH_TOKEN'
)
foreach ($n in $copilotEnvNames) { [Environment]::SetEnvironmentVariable($n, $null) }
Assert-Eq 'copilot no credential sends no auth header' '' (Get-CopilotAuth)
[Environment]::SetEnvironmentVariable('MICROSOFT_COPILOT_API_KEY', 'api-key-value')
[Environment]::SetEnvironmentVariable('COPILOT_GITHUB_TOKEN', 'copilot-token-value')
[Environment]::SetEnvironmentVariable('GITHUB_TOKEN', 'github-token-value')
[Environment]::SetEnvironmentVariable('GH_TOKEN', 'gh-token-value')
Assert-Eq 'copilot prefers MICROSOFT_COPILOT_API_KEY' 'Bearer api-key-value' (Get-CopilotAuth)
[Environment]::SetEnvironmentVariable('MICROSOFT_COPILOT_API_KEY', $null)
Assert-Eq 'copilot falls back to COPILOT_GITHUB_TOKEN' 'Bearer copilot-token-value' (Get-CopilotAuth)
[Environment]::SetEnvironmentVariable('COPILOT_GITHUB_TOKEN', $null)
Assert-Eq 'copilot falls back to GITHUB_TOKEN' 'Bearer github-token-value' (Get-CopilotAuth)
[Environment]::SetEnvironmentVariable('GITHUB_TOKEN', $null)
Assert-Eq 'copilot falls back to GH_TOKEN' 'Bearer gh-token-value' (Get-CopilotAuth)
[Environment]::SetEnvironmentVariable('MICROSOFT_COPILOT_API_KEY', 'api-key-value')
[Environment]::SetEnvironmentVariable('GITHUB_TOKEN', 'github-token-value')
Assert-Eq 'copilot MICROSOFT_COPILOT_API_KEY outranks GITHUB_TOKEN' 'Bearer api-key-value' (Get-CopilotAuth)
foreach ($n in $copilotEnvNames) { [Environment]::SetEnvironmentVariable($n, $null) }

$settings = Get-DecisionProviderSettings -Config (@{ decisionMode = 'shadow'; workerAgent = 'codex' })
Assert-Eq 'matrix auto provider for codex' 'openai' $settings.provider
$env:HAHA_DECISION_AUTO_PROVIDER = 'false'
$settings = Get-DecisionProviderSettings -Config (@{ decisionMode = 'shadow'; workerAgent = 'codex' })
Assert-Eq 'auto provider can be disabled' '' $settings.provider
Remove-Item Env:HAHA_DECISION_AUTO_PROVIDER -ErrorAction SilentlyContinue
$settings = Get-DecisionProviderSettings -Config (@{ decisionMode = 'shadow'; decisionServiceProvider = 'aisense' })
Assert-Eq 'aisense defaults to rules model' 'rules' $settings.model
Assert-Eq 'aisense supported by default' 'True' "$($settings.supported)"
Assert-Eq 'aisense fallback reason empty' '' $settings.fallbackReason

$settings = Get-DecisionProviderSettings -Config (@{ decisionMode = 'shadow'; decisionServiceProvider = 'bifrost' })
Assert-Eq 'bifrost default model' 'vllm-sr/d3-mini' $settings.model

Write-Host "== passed: $($script:Pass), failed: $($script:Fail) =="
if ($script:Fail -gt 0) { exit 1 }
exit 0


