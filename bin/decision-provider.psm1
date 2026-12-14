<#
.SYNOPSIS
    decision-provider.psm1 - Optional typed Decisions API provider layer for the Headless Agentic Harness Adapter.

.DESCRIPTION
    This module implements the SEPARATE, OPTIONAL decision-provider layer that wraps Haha's
    existing generative review flow. It is intentionally NOT a reviewer model: Decisions APIs
    return typed judgments and probabilities, never the actionable written feedback Haha
    requires on REVISE. The generative reviewer therefore remains responsible for feedback,
    confirmation and fallback.

    Contents:
      * Normalized internal result schema (schemaVersion 1)
      * One common semantic question "haha_review" with options
        ship / revise / insufficient_evidence
      * A monitor question "haha_monitor" with options proceed / interrupt used by the
        monitor stage that wraps the Work and Review stages (interrupt + hints)
      * Adapters: openai, azure-openai, gemini, microsoft-foundry,
        microsoft-copilot, openrouter, opencode, nvidia, bifrost, typesafe, aisense, llamacpp
      * Asymmetric thresholds and the retry / failure policy
      * OPENAI_BASE_URL handling rules (native OpenAI adapter only)

    The module never persists credentials or raw evidence in session state.
#>

Set-StrictMode -Version Latest

# =============================================================================
# CONSTANTS
# =============================================================================
$script:SchemaVersion = 1
$script:ReviewQuestion = 'haha_review'
$script:ReviewOptions = @('ship', 'revise', 'insufficient_evidence')
$script:MonitorQuestion = 'haha_monitor'
$script:MonitorOptions = @('proceed', 'interrupt')
$script:SupportedProviders = @('openai', 'azure-openai', 'gemini', 'microsoft-foundry', 'microsoft-copilot', 'openrouter', 'opencode', 'nvidia', 'bifrost', 'typesafe', 'aisense', 'llamacpp')

# Bootstrap thresholds (starting values, not calibrated defaults)
$script:ShipMinConfidence = 0.90
$script:ReviseMinConfidence = 0.70
$script:ShipMinMargin = 0.30
$script:ReviseMinMargin = 0.20

# Evidence envelope bounds
$script:MaxFieldChars = 8000

$script:OptionDescriptions = @{
    'ship'                 = 'All acceptance criteria are supported by the supplied evidence; no revision is needed'
    'revise'               = 'Specific requirements remain incomplete or incorrect'
    'insufficient_evidence' = 'The evidence is incomplete, truncated, contradictory, or unsuitable for a reliable decision'
    'proceed'              = 'The stage may proceed; no interruption is required'
    'interrupt'            = 'Processing should be interrupted so a human or another system can supply guidance'
}

# Human-readable question instructions required by SystemOne decision
# servers that validate them (llamacpp + bifrost; per-question
# "instructions" field). Kept in sync with DP_QUESTION_INSTRUCTIONS
# in bin/decision-provider.sh.
$script:QuestionInstructions = @{
    'haha_review'  = 'Based on the supplied evidence, are all acceptance criteria met (ship), do specific requirements remain incomplete or incorrect (revise), or is the evidence insufficient for a reliable decision (insufficient_evidence)? Choose exactly one option.'
    'haha_monitor' = 'Based on the supplied evidence, should processing proceed without interruption (proceed), or must it be interrupted so a human or another system can supply guidance (interrupt)? Choose exactly one option.'
}

# =============================================================================
# SMALL HELPERS
# =============================================================================
function Get-CdpValue {
    param($Value, $Default = '')
    if ($null -ne $Value -and "$Value" -ne '') { return "$Value" }
    return "$Default"
}

function Get-CdpEnv {
    param([string]$Name, [string]$Default = '')
    $v = [Environment]::GetEnvironmentVariable($Name)
    if ($null -ne $v -and $v -ne '') { return $v }
    return $Default
}

function Get-CdpProp {
    param($Object, [string]$Name)
    if ($null -eq $Object) { return $null }
    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name)) { return , $Object[$Name] }
        foreach ($key in $Object.Keys) {
            if ("$key" -eq $Name) { return , $Object[$key] }
        }
        return $null
    }
    if ($Object -is [System.Management.Automation.PSCustomObject]) {
        $prop = $Object.PSObject.Properties[$Name]
        if ($null -ne $prop) { return , $prop.Value }
        return $null
    }
    return $null
}

function Test-CdpHasProp {
    param($Object, [string]$Name)
    return $null -ne (Get-CdpProp -Object $Object -Name $Name)
}

function Get-CdpAsDouble {
    param($Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [double] -or $Value -is [decimal] -or $Value -is [int] -or $Value -is [long]) {
        return [double]$Value
    }
    $parsed = 0.0
    if ([double]::TryParse("$Value", [ref]$parsed)) { return $parsed }
    return $null
}

# Strict decimal-literal probability parse for SETTINGS values: mirrors the
# bash grep validation (plain non-negative decimal notation only, no exponent
# or sign forms) plus a [0,1] range check. Response parsing deliberately
# keeps the lenient Get-CdpAsDouble above (vendors may emit exponent forms).
function ConvertTo-DecisionProbability {
    param($Value, [double]$Fallback)
    if ($null -eq $Value) { return $Fallback }
    $text = ("$Value").Trim()
    if ($text -notmatch '^[0-9]+(\.[0-9]+)?$') { return $Fallback }
    $parsed = 0.0
    if (-not [double]::TryParse($text, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$parsed)) { return $Fallback }
    if ($parsed -lt 0 -or $parsed -gt 1) { return $Fallback }
    return $parsed
}

function ConvertTo-CdpBool {
    param($Value)
    if ($null -eq $Value) { return $false }
    if ($Value -is [bool]) { return [bool]$Value }
    $s = "$Value".ToLowerInvariant()
    return ($s -eq 'true' -or $s -eq '1' -or $s -eq 'yes')
}

function Get-CdpEnvBool {
    param([string]$Name, [bool]$Default = $false)
    $v = [Environment]::GetEnvironmentVariable($Name)
    if ($null -eq $v -or $v -eq '') { return $Default }
    return ConvertTo-CdpBool $v
}

function Get-HahaDecisionEnv {
    param([string]$Suffix, [string]$Default = '')
    $v = [Environment]::GetEnvironmentVariable("HAHA_DECISION_$Suffix")
    if ([string]::IsNullOrEmpty($v)) {
        # Deprecated mixed-case alias (Haha_DECISION_*) - honoured for one cycle.
        $v = [Environment]::GetEnvironmentVariable("Haha_DECISION_$Suffix")
    }
    if ($null -ne $v -and $v -ne '') { return $v }
    return $Default
}

function Get-HahaDecisionQuestion {
    <#
    .SYNOPSIS
    Canonical decision question identifiers shared by the engine and provider layer.
    #>
    param([ValidateSet('review', 'monitor')][string]$Name = 'review')
    if ($Name -eq 'monitor') { return $script:MonitorQuestion }
    return $script:ReviewQuestion
}

function ConvertTo-NormalizedDecisionProvider {
    param([string]$Provider)
    switch ("$Provider".ToLowerInvariant()) {
        { $_ -in @('microsoft','msft','copilot','github-copilot') } { return 'microsoft-copilot' }
        { $_ -in @('foundry','azure-foundry') } { return 'microsoft-foundry' }
        'google' { return 'gemini' }
        { $_ -in @('azure','azureopenai') } { return 'azure-openai' }
        default { return "$Provider".ToLowerInvariant() }
    }
}

function Get-DecisionAgentForSettings {
    param([string]$Agent)
    switch ($Agent) {
        { $_ -in @('anthropic','claude') } { return 'claude-code' }
        'openai' { return 'codex' }
        { $_ -in @('google','gemini') } { return 'antigravity' }
        'microsoft' { return 'copilot' }
        default { return $Agent }
    }
}

function Get-DecisionDefaultProviderForAgent {
    param([string]$Agent)
    switch ($Agent) {
        'claude-code' { return 'typesafe' }
        'codex' { return 'openai' }
        'copilot' { return 'microsoft-copilot' }
        'antigravity' { return 'gemini' }
        { $_ -in @('oh-my-pi','opencode','codewhale','goose') } { return 'aisense' }
        default { return '' }
    }
}

function Test-DecisionProviderCompatible {
    param([string]$Provider, [string]$Agent)
    $normalizedAgent = Get-DecisionAgentForSettings $Agent
    $default = Get-DecisionDefaultProviderForAgent $normalizedAgent
    if (-not $default) { return $true }
    if ($normalizedAgent -in @('oh-my-pi','opencode','codewhale','goose')) {
        return $Provider -in @('openrouter','opencode','aisense','bifrost','nvidia','llamacpp')
    }
    return $Provider -eq $default
}

function Get-DecisionProviderDisplayName {
    param([string]$Provider)
    switch (ConvertTo-NormalizedDecisionProvider $Provider) {
        'openai' { return 'OpenAI' }
        'azure-openai' { return 'Azure OpenAI' }
        'gemini' { return 'Google' }
        'microsoft-foundry' { return 'Microsoft Foundry' }
        'microsoft-copilot' { return 'Microsoft' }
        'openrouter' { return 'OpenRouter' }
        'opencode' { return 'OpenCode' }
        'nvidia' { return 'NVIDIA' }
        'bifrost' { return 'Bifrost' }
        'typesafe' { return 'TypeSafe' }
        'aisense' { return 'AISense' }
        'llamacpp' { return 'LlaMaCpp' }
        default { return $Provider }
    }
}

# =============================================================================
# SETTINGS
# =============================================================================

<#
.SYNOPSIS
    Resolve the effective decision-provider settings.
.DESCRIPTION
    Session configuration (when present and non-empty) wins over the environment,
    which in turn wins over the built-in defaults. Credentials are never read here.
#>
function Get-DecisionProviderSettings {
    param($Config = $null)

    $provider = Get-CdpValue (Get-CdpProp -Object $Config -Name 'decisionServiceProvider') ''
    if (-not $provider) { $provider = Get-HahaDecisionEnv 'PROVIDER' '' }
    $providerAlias = [string]$provider
    $provider = ConvertTo-NormalizedDecisionProvider $provider
    $agentName = Get-CdpValue (Get-CdpProp -Object $Config -Name 'workerAgent') ''
    if (-not $agentName) { $agentName = Get-CdpValue (Get-CdpProp -Object $Config -Name 'reviewerAgent') 'goose' }
    $agentName = Get-DecisionAgentForSettings $agentName
    $autoProvider = Get-HahaDecisionEnv 'AUTO_PROVIDER' 'true'
    if (-not $provider -and $autoProvider -notin @('false','0','no')) {
        $provider = Get-DecisionDefaultProviderForAgent $agentName
    }
    $compatible = (-not $provider) -or (Test-DecisionProviderCompatible -Provider $provider -Agent $agentName)

    $model = Get-CdpValue (Get-CdpProp -Object $Config -Name 'decisionServiceModel') ''
    if (-not $model) { $model = Get-HahaDecisionEnv 'MODEL' '' }
    if (-not $model) {
        switch ($provider) {
            'microsoft-copilot' { $model = 'microsoft-decision-1.1' }
            'openrouter' { $model = 'perplexity/pplx-decider-v1.3:free' }
            'opencode' { $model = 'jev-1.13-free' }
            'nvidia' { $model = 'perplexity-ai/pplx-decider-v1.3' }
            'bifrost' { $model = 'SystemOne/LiquidAI/d1-Omni-2B-GGUF:Q8_0' }
            'typesafe' { $model = 'jev-latest' }
            'aisense' { $model = 'rules' }
            'llamacpp' { $model = 'LiquidAI/d1-Omni-2B-GGUF:Q8_0' }
        }
    }

    $shipMin = Get-CdpValue (Get-CdpProp -Object $Config -Name 'decisionShipMinProbability') ''
    if (-not $shipMin) { $shipMin = Get-HahaDecisionEnv 'SHIP_MIN_PROBABILITY' '0.95' }
    $shipMinValue = ConvertTo-DecisionProbability $shipMin 0.95

    $reviseMin = Get-CdpValue (Get-CdpProp -Object $Config -Name 'decisionReviseMinProbability') ''
    if (-not $reviseMin) { $reviseMin = Get-HahaDecisionEnv 'REVISE_MIN_PROBABILITY' '0.80' }
    $reviseMinValue = ConvertTo-DecisionProbability $reviseMin 0.80

    $timeout = Get-CdpValue (Get-CdpProp -Object $Config -Name 'decisionTimeoutSeconds') ''
    if (-not $timeout) { $timeout = Get-HahaDecisionEnv 'TIMEOUT_SECONDS' '30' }
    $timeoutValue = 30
    $parsedTimeout = 0
    if ("$timeout" -match '^[0-9]+$' -and [int]::TryParse("$timeout", [ref]$parsedTimeout) -and $parsedTimeout -gt 0) { $timeoutValue = $parsedTimeout }

    $shipConfidence = Get-HahaDecisionEnv 'SHIP_MIN_CONFIDENCE' ''
    $shipConfidenceValue = if ($shipConfidence) { ConvertTo-DecisionProbability $shipConfidence $script:ShipMinConfidence } else { $null }
    if ($null -eq $shipConfidenceValue) { $shipConfidenceValue = $script:ShipMinConfidence }

    $reviseConfidence = Get-HahaDecisionEnv 'REVISE_MIN_CONFIDENCE' ''
    $reviseConfidenceValue = if ($reviseConfidence) { ConvertTo-DecisionProbability $reviseConfidence $script:ReviseMinConfidence } else { $null }
    if ($null -eq $reviseConfidenceValue) { $reviseConfidenceValue = $script:ReviseMinConfidence }

    $shipMargin = Get-HahaDecisionEnv 'SHIP_MIN_MARGIN' ''
    $shipMarginValue = if ($shipMargin) { ConvertTo-DecisionProbability $shipMargin $script:ShipMinMargin } else { $null }
    if ($null -eq $shipMarginValue) { $shipMarginValue = $script:ShipMinMargin }

    $reviseMargin = Get-HahaDecisionEnv 'REVISE_MIN_MARGIN' ''
    $reviseMarginValue = if ($reviseMargin) { ConvertTo-DecisionProbability $reviseMargin $script:ReviseMinMargin } else { $null }
    if ($null -eq $reviseMarginValue) { $reviseMarginValue = $script:ReviseMinMargin }

    $monitorMin = Get-HahaDecisionEnv 'MONITOR_MIN_PROBABILITY' ''
    $monitorMinValue = if ($monitorMin) { ConvertTo-DecisionProbability $monitorMin $reviseMinValue } else { $null }
    if ($null -eq $monitorMinValue) { $monitorMinValue = $reviseMinValue }

    $monitorConfidence = Get-HahaDecisionEnv 'MONITOR_MIN_CONFIDENCE' ''
    $monitorConfidenceValue = if ($monitorConfidence) { ConvertTo-DecisionProbability $monitorConfidence $reviseConfidenceValue } else { $null }
    if ($null -eq $monitorConfidenceValue) { $monitorConfidenceValue = $reviseConfidenceValue }

    $monitorMargin = Get-HahaDecisionEnv 'MONITOR_MIN_MARGIN' ''
    $monitorMarginValue = if ($monitorMargin) { ConvertTo-DecisionProbability $monitorMargin $reviseMarginValue } else { $null }
    if ($null -eq $monitorMarginValue) { $monitorMarginValue = $reviseMarginValue }

    $transport = Get-HahaDecisionEnv 'TRANSPORT' 'auto'
    $transport = $transport.ToLowerInvariant()
    if ($transport -notin @('auto', 'rest', 'cli')) { $transport = 'auto' }

    $supported = $script:SupportedProviders -contains $provider
    $fallbackReason = ''
    if (-not $supported -and $provider) {
        $fallbackReason = "unsupported decision provider: $provider"
    }
    elseif (-not $compatible) {
        $fallbackReason = "decision provider $provider is not the matrix default for agent $agentName"
    }

    return [ordered]@{
        provider                = $provider
        normalizedProvider      = $provider
        alias                   = $providerAlias
        displayName             = Get-DecisionProviderDisplayName $provider
        fallbackReason          = $fallbackReason
        agent                   = $agentName
        compatible              = [bool]$compatible
        model                   = $model
        shipMinProbability      = $shipMinValue
        reviseMinProbability    = $reviseMinValue
        shipMinConfidence       = $shipConfidenceValue
        reviseMinConfidence     = $reviseConfidenceValue
        shipMinMargin           = $shipMarginValue
        reviseMinMargin         = $reviseMarginValue
        monitorMinProbability   = $monitorMinValue
        monitorMinConfidence    = $monitorConfidenceValue
        monitorMinMargin        = $monitorMarginValue
        timeoutSeconds          = $timeoutValue
        transport               = $transport
        supported               = $supported
    }
}

# =============================================================================
# BASE URL HANDLING (OPENAI_BASE_URL rules)
# =============================================================================

<#
.SYNOPSIS
    Resolve the endpoint base URL for a provider.
.DESCRIPTION
    OPENAI_BASE_URL is honored ONLY for the native OpenAI adapter (or a genuinely
    compatible endpoint). It is never applied to Codex, Gemini, Azure, Foundry or
    any other agent CLI.
#>
function Resolve-DecisionBaseUrl {
    param([string]$Provider)

    switch ($Provider) {
        'openai' {
            $base = Get-CdpEnv 'OPENAI_BASE_URL' ''
            if (-not $base) { $base = 'https://api.openai.com/v1' }
            return $base.TrimEnd('/')
        }
        'azure-openai' {
            $base = Get-CdpEnv 'AZURE_OPENAI_ENDPOINT' ''
            if (-not $base) { return '' }
            return $base.TrimEnd('/')
        }
        'gemini' {
            $base = Get-CdpEnv 'GEMINI_DECISIONS_BASE_URL' ''
            if (-not $base) { $base = 'https://generativelanguage.googleapis.com/v1beta' }
            return $base.TrimEnd('/')
        }
        'microsoft-foundry' {
            $base = Get-CdpEnv 'MICROSOFT_FOUNDRY_BASE_URL' ''
            if (-not $base) { return '' }
            return $base.TrimEnd('/')
        }
        'microsoft-copilot' {
            $base = [Environment]::GetEnvironmentVariable('MICROSOFT_COPILOT_BASE_URL')
            if (-not $base) { $base = [Environment]::GetEnvironmentVariable('GITHUB_COPILOT_BASE_URL') }
            if (-not $base) { $base = 'http://api.individual.githubcopilot.com' }
            return $base.TrimEnd('/')
        }
        'openrouter' { return (Get-CdpEnv 'OPENROUTER_DECISIONS_BASE_URL' 'https://openrouter.ai/api/alpha').TrimEnd('/') }
        'opencode' { return (Get-CdpEnv 'OPENCODE_DECISIONS_BASE_URL' 'https://opencode.ai/inference/systemone/v1').TrimEnd('/') }
        'nvidia' { return (Get-CdpEnv 'NVIDIA_DECISIONS_BASE_URL' 'https://integrate.api.nvidia.com/v1').TrimEnd('/') }
        'bifrost' {
            $base = Get-CdpEnv 'BIFROST_BASE_URL' ''
            if ($base) { return $base.TrimEnd('/') }
            $hostName = Get-CdpEnv 'BIFROST_HOST' 'localhost'
            $port = Get-CdpEnv 'BIFROST_PORT' '8080'
            if ($hostName -match '^https?://') { return "${hostName}:${port}".TrimEnd('/') }
            if ($hostName -eq 'localhost' -or $hostName -match '^127\.' -or $hostName -eq '[::1]') { return "http://${hostName}:${port}" }
            return "https://${hostName}:${port}"
        }
        'typesafe' { return (Get-CdpEnv 'TYPESAFE_BASE_URL' 'https://api.typesafe.ai/v1').TrimEnd('/') }
        'aisense' { return (Get-CdpEnv 'AISENSE_BASE_URL' 'https://aisenseapi.com/services').TrimEnd('/') }
        'llamacpp' {
            $base = Get-CdpEnv 'LLAMA_BASE_URL' ''
            if ($base) { return $base.TrimEnd('/') }
            $hostName = Get-CdpEnv 'LLAMA_HOST' 'localhost'
            $port = Get-CdpEnv 'LLAMA_PORT' '8080'
            if ($hostName -match '^https?://') { return "${hostName}:${port}".TrimEnd('/') }
            return "http://${hostName}:${port}".TrimEnd('/')
        }
        default { return '' }
    }
}

<#
.SYNOPSIS
    Validate a decision-provider base URL.
.DESCRIPTION
    HTTPS is required except for localhost or literal loopback addresses.
#>
function Test-DecisionPrivateNetworkHost {
    param([string]$HostName)
    # RFC1918 (10/8, 172.16/12, 192.168/16) + link-local (169.254/16) IPv4.
    if ($HostName -notmatch '^(\d+)\.(\d+)\.(\d+)\.(\d+)$') { return $false }
    $a = [int]$Matches[1]; $b = [int]$Matches[2]; $c = [int]$Matches[3]; $d = [int]$Matches[4]
    # Reject non-canonical zero-padded octets other than a bare zero.
    foreach ($raw in $HostName.Split('.')) {
        if ($raw.Length -gt 1 -and $raw.StartsWith('0')) { return $false }
        if ([int]$raw -lt 0 -or [int]$raw -gt 255) { return $false }
    }
    if ($a -eq 10) { return $true }
    if ($a -eq 172 -and $b -ge 16 -and $b -le 31) { return $true }
    if ($a -eq 192 -and $b -eq 168) { return $true }
    if ($a -eq 169 -and $b -eq 254) { return $true }
    return $false
}

function Test-DecisionBaseUrl {
    param([string]$Url)
    if (-not $Url) { return $false }
    $uri = $null
    if (-not [System.Uri]::TryCreate($Url, [System.UriKind]::Absolute, [ref]$uri)) { return $false }
    if ($uri.Scheme -eq 'https') { return $true }
    if ($uri.Scheme -ne 'http') { return $false }
    $hostName = $uri.Host.ToLowerInvariant()
    if ($hostName -eq 'localhost') { return $true }
    if ($hostName -eq 'api.individual.githubcopilot.com') { return $true }
    if ($hostName -eq '127.0.0.1' -or $hostName -eq '::1' -or $hostName -eq '[::1]') { return $true }
    if ($hostName -match '^127\.\d+\.\d+\.\d+$') { return $true }
    # Private-network HTTP is an explicit opt-in: HAHA_DECISION_ALLOW_PRIVATE_HTTP=true
    # plus an RFC1918/link-local IPv4 host. Public plaintext stays blocked.
    if ((Get-CdpEnvBool 'HAHA_DECISION_ALLOW_PRIVATE_HTTP' $false) -and (Test-DecisionPrivateNetworkHost $hostName)) { return $true }
    return $false
}

<#
.SYNOPSIS
    Build the fully qualified endpoint URL for a provider request.
#>
function Get-DecisionRequestUri {
    param([string]$Provider, [string]$Question, [string]$BaseUrl)

    switch ($Provider) {
        'openai' {
            if ($Question -eq $script:MonitorQuestion) { return "$BaseUrl/decisions" }
            return "$BaseUrl/decisions"
        }
        'azure-openai' { return "$BaseUrl/openai/v1/decisions" }
        'gemini' { return "$BaseUrl/decisions" }
        'microsoft-foundry' { return "$BaseUrl/providers/microsoft/v1/systemone" }
        'microsoft-copilot' { return "$BaseUrl/v1/decisions" }
        'openrouter' { return "$BaseUrl/decisions" }
        'bifrost' { return "$BaseUrl/v1/systemone" }
        'llamacpp' { return "$BaseUrl/v1/systemone" }
        'opencode' { return "$BaseUrl/systemone" }
        'nvidia' { return "$BaseUrl/systemone" }
        'typesafe' { return "$BaseUrl/systemone" }
        'aisense' { return "$BaseUrl/v1/decide" }
        default { return '' }
    }
}

# =============================================================================
# EVIDENCE ENVELOPE
# =============================================================================

<#
.SYNOPSIS
    Build the bounded evidence envelope sent to the decision provider.
.DESCRIPTION
    Contains task/acceptance criteria, review guidelines, worker submission and
    summary, previous unresolved feedback, reported tests (clearly marked as
    REPORTED, not independently verified) and an explicit truncated flag.
#>
function New-DecisionEvidence {
    param(
        [string]$Task = '',
        [string]$Work = '',
        [string]$Summary = '',
        [string]$Feedback = '',
        [string]$Guidelines = '',
        [string]$ReportedTests = '',
        [string]$Stage = 'review',
        [int]$Iteration = 1,
        [string[]]$Hints = @(),
        [bool]$Truncated = $false
    )

    $truncated = $Truncated
    $taskText = $Task
    $workText = $Work
    $summaryText = $Summary
    $feedbackText = $Feedback
    $guidelinesText = $Guidelines
    $testsText = $ReportedTests

    foreach ($pair in @(
            @{ name = 'task'; value = $taskText },
            @{ name = 'work'; value = $workText },
            @{ name = 'summary'; value = $summaryText },
            @{ name = 'feedback'; value = $feedbackText },
            @{ name = 'guidelines'; value = $guidelinesText },
            @{ name = 'tests'; value = $testsText })) {
        if ($pair.value.Length -gt $script:MaxFieldChars) {
            $truncated = $true
        }
    }

    if ($taskText.Length -gt $script:MaxFieldChars) { $taskText = $taskText.Substring(0, $script:MaxFieldChars) }
    if ($workText.Length -gt $script:MaxFieldChars) { $workText = $workText.Substring(0, $script:MaxFieldChars) }
    if ($summaryText.Length -gt $script:MaxFieldChars) { $summaryText = $summaryText.Substring(0, $script:MaxFieldChars) }
    if ($feedbackText.Length -gt $script:MaxFieldChars) { $feedbackText = $feedbackText.Substring(0, $script:MaxFieldChars) }
    if ($guidelinesText.Length -gt $script:MaxFieldChars) { $guidelinesText = $guidelinesText.Substring(0, $script:MaxFieldChars) }
    if ($testsText.Length -gt $script:MaxFieldChars) { $testsText = $testsText.Substring(0, $script:MaxFieldChars) }

    $hintList = @()
    foreach ($hint in $Hints) {
        if ($hint) { $hintList += "$hint" }
    }

    return [ordered]@{
        question    = if ($Stage -eq 'monitor') { $script:MonitorQuestion } else { $script:ReviewQuestion }
        stage       = $Stage
        iteration   = $Iteration
        task        = $taskText
        acceptanceCriteria = $taskText
        guidelines  = $guidelinesText
        work        = $workText
        summary     = $summaryText
        previousUnresolvedFeedback = $feedbackText
        reportedTests = [ordered]@{
            note      = 'REPORTED by the worker; NOT independently verified'
            content   = $testsText
        }
        hints       = $hintList
        truncated   = $truncated
    }
}

function ConvertTo-DecisionEvidenceText {
    param($Evidence)
    return ($Evidence | ConvertTo-Json -Depth 10 -Compress)
}

# =============================================================================
# REQUEST BUILDING
# =============================================================================

<#
.SYNOPSIS
    Build the provider-specific request body for a decision question.
#>
function New-DecisionRequestBody {
    param(
        [string]$Provider,
        [string]$Model,
        [string]$Question,
        [string[]]$Options,
        $Evidence
    )

    $evidenceText = ConvertTo-DecisionEvidenceText -Evidence $Evidence
    switch -Regex ($Provider) {
        '^(openai|azure-openai|gemini|microsoft-copilot|aisense)$' {
            $choices = @()
            foreach ($option in $Options) {
                $desc = $script:OptionDescriptions[$option]
                if ($null -eq $desc) { $desc = '' }
                $choices += [ordered]@{ value = $option; description = $desc }
            }
            return [ordered]@{
                model = $Model
                input = $evidenceText
                questions = @([ordered]@{ name = $Question; type = 'choice'; choices = $choices })
            }
        }
        '^(microsoft-foundry|opencode|nvidia|typesafe|openrouter)$' {
            $criteria = [ordered]@{}
            foreach ($option in $Options) { $criteria[$option] = $script:OptionDescriptions[$option] }
            return [ordered]@{
                model = $Model
                state = $evidenceText
                questions = [ordered]@{ $Question = [ordered]@{ type = 'choice'; criteria = $criteria } }
            }
        }
        '^(llamacpp|bifrost)$' {
            # Live contract: these decision servers additionally require a
            # per-question "instructions" string (the question text).
            $instructions = $script:QuestionInstructions[$Question]
            if (-not $instructions) {
                $instructions = 'Answer the question "' + ($Question -replace '_', ' ') + '" by choosing exactly one of: ' + ($Options -join ', ') + '.'
            }
            $criteria = [ordered]@{}
            foreach ($option in $Options) { $criteria[$option] = $script:OptionDescriptions[$option] }
            return [ordered]@{
                model = $Model
                state = $evidenceText
                questions = [ordered]@{ $Question = [ordered]@{ type = 'choice'; instructions = $instructions; criteria = $criteria } }
            }
        }
        default { return $null }
    }
}

<#
.SYNOPSIS
    Build the authentication headers for a provider request.
.DESCRIPTION
    Credentials come from the environment only and are never persisted.
#>
function Get-DecisionRequestHeaders {
    param([string]$Provider)

    $headers = @{ 'Content-Type' = 'application/json' }
    switch ($Provider) {
        'openai' {
            $key = Get-CdpEnv 'OPENAI_API_KEY' ''
            if ($key) { $headers['Authorization'] = "Bearer $key" }
        }
        'azure-openai' {
            $apiKey = Get-CdpEnv 'AZURE_OPENAI_API_KEY' ''
            $token = Get-CdpEnv 'AZURE_OPENAI_TOKEN' ''
            if ($apiKey) { $headers['api-key'] = $apiKey }
            elseif ($token) { $headers['Authorization'] = "Bearer $token" }
        }
        'gemini' {
            $key = Get-CdpEnv 'GEMINI_API_KEY' ''
            if ($key) { $headers['x-goog-api-key'] = $key }
        }
        'openrouter' {
            $key = Get-CdpEnv 'OPENROUTER_API_KEY' ''
            if ($key) { $headers['Authorization'] = "Bearer $key" }
        }
        'opencode' {
            $key = Get-CdpEnv 'OPENCODE_API_KEY' ''
            if ($key) { $headers['Authorization'] = "Bearer $key" }
        }
        'nvidia' {
            $key = Get-CdpEnv 'NVIDIA_API_KEY' ''
            if ($key) { $headers['Authorization'] = "Bearer $key" }
        }
        'bifrost' {
            $key = Get-CdpEnv 'BIFROST_TOKEN' ''
            if ($key) { $headers['x-bf-vk'] = $key }
        }
        'typesafe' {
            $key = Get-CdpEnv 'TYPESAFE_API_KEY' ''
            if ($key) { $headers['Authorization'] = "Bearer $key" }
        }
        'aisense' {
            $key = Get-CdpEnv 'AISENSE_API_KEY' ''
            if ($key) { $headers['Authorization'] = "Bearer $key" }
        }
        'llamacpp' {
            $key = Get-CdpEnv 'LLAMA_API_KEY' ''
            if ($key) { $headers['Authorization'] = "Bearer $key" }
        }
        'microsoft-copilot' {
            # Precedence: MICROSOFT_COPILOT_API_KEY -> COPILOT_GITHUB_TOKEN ->
            # GITHUB_TOKEN -> GH_TOKEN.
            $key = Get-CdpEnv 'MICROSOFT_COPILOT_API_KEY' ''
            if (-not $key) { $key = Get-CdpEnv 'COPILOT_GITHUB_TOKEN' '' }
            if (-not $key) { $key = Get-CdpEnv 'GITHUB_TOKEN' '' }
            if (-not $key) { $key = Get-CdpEnv 'GH_TOKEN' '' }
            $token = [Environment]::GetEnvironmentVariable('MICROSOFT_COPILOT_TOKEN')
            if ($key) { $headers['Authorization'] = "Bearer $key" }
            elseif ($token) { $headers['Authorization'] = "Bearer $token" }
        }
        'microsoft-foundry' {
            $key = Get-CdpEnv 'MICROSOFT_FOUNDRY_API_KEY' ''
            $token = Get-CdpEnv 'MICROSOFT_FOUNDRY_TOKEN' ''
            if ($key) { $headers['Authorization'] = "Bearer $key" }
            elseif ($token) { $headers['Authorization'] = "Bearer $token" }
        }
    }
    return $headers
}

# =============================================================================
# TRANSPORT
# =============================================================================

<#
.SYNOPSIS
    POST a JSON payload to a decision provider endpoint.
.DESCRIPTION
    Redirects are never followed, so authorization is never forwarded across a
    cross-origin redirect.
#>
function Send-DecisionHttpRequest {
    param(
        [string]$Uri,
        [hashtable]$Headers,
        [string]$Body,
        [int]$TimeoutSeconds = 30
    )

    $result = [ordered]@{
        ok         = $false
        statusCode = 0
        content    = ''
        error      = ''
        retryAfter = $null
    }

    try {
        $response = Invoke-WebRequest -Uri $Uri -Method Post -Headers $Headers -Body $Body `
            -ContentType 'application/json' -TimeoutSec $TimeoutSeconds -UseBasicParsing -MaximumRedirection 0
        $result.ok = $true
        $result.statusCode = [int]$response.StatusCode
        $result.content = [string]$response.Content
    }
    catch {
        $exception = $_.Exception
        $result.error = $exception.Message
        if ($exception.Response) {
            try { $result.statusCode = [int]$exception.Response.StatusCode } catch { $result.statusCode = 0 }
            try {
                $retryAfter = $exception.Response.Headers['Retry-After']
                if ($retryAfter) { $result.retryAfter = "$retryAfter" }
            } catch { }
            try {
                $stream = $exception.Response.GetResponseStream()
                if ($stream) {
                    $reader = New-Object System.IO.StreamReader($stream)
                    $result.content = $reader.ReadToEnd()
                    $reader.Close()
                }
            } catch { }
        }
    }
    return $result
}

<#
.SYNOPSIS
    Invoke the native OpenAI CLI transport for Decisions requests.
.DESCRIPTION
    Uses the confirmed invocation:
        OPENAI_UNTRUSTED_STDIN=true openai --format json decisions create < request.json
    OPENAI_UNTRUSTED_STDIN=true keeps submitted code or text beginning with '@' literal.
#>
function Send-DecisionCliRequest {
    param(
        [string]$RequestFile,
        [string]$BaseUrl,
        [int]$TimeoutSeconds = 30
    )

    $result = [ordered]@{
        ok         = $false
        statusCode = 0
        content    = ''
        error      = ''
        retryAfter = $null
    }

    $previousUntrusted = $env:OPENAI_UNTRUSTED_STDIN
    $previousBaseUrl = $env:OPENAI_BASE_URL
    try {
        $env:OPENAI_UNTRUSTED_STDIN = 'true'
        if ($BaseUrl) { $env:OPENAI_BASE_URL = $BaseUrl }
        $output = Get-Content -Path $RequestFile -Raw | openai --format json decisions create 2>&1
        $result.ok = $true
        $result.statusCode = 200
        $result.content = ($output | Out-String)
    }
    catch {
        $result.error = $_.Exception.Message
    }
    finally {
        $env:OPENAI_UNTRUSTED_STDIN = $previousUntrusted
        $env:OPENAI_BASE_URL = $previousBaseUrl
    }
    return $result
}

<#
.SYNOPSIS
    Decide whether a failed provider response may be retried.
.DESCRIPTION
    Retryable: network errors (status 0 with an error message), HTTP 408, HTTP
    429 and retryable 5xx. Authentication, authorization, validation and schema
    errors are never retried.
#>
function Test-DecisionRetryable {
    param([int]$StatusCode, [string]$ErrorMessage = '')

    if ($StatusCode -eq 408 -or $StatusCode -eq 429) { return $true }
    if ($StatusCode -ge 500 -and $StatusCode -le 599) { return $true }
    if ($StatusCode -eq 0 -and $ErrorMessage) { return $true }
    return $false
}

<#
.SYNOPSIS
    Compute the delay before the single retry, honoring Retry-After.
#>
function Get-DecisionRetryDelay {
    param($RetryAfter)

    $delay = 1
    if ($RetryAfter) {
        $parsed = 0
        if ([int]::TryParse("$RetryAfter", [ref]$parsed) -and $parsed -ge 0) {
            $delay = $parsed
        }
    }
    return $delay
}

<#
.SYNOPSIS
    Perform the provider request with the retry policy applied.
.DESCRIPTION
    Retry ONCE for network errors, HTTP 408, HTTP 429 and retryable 5xx, honoring
    Retry-After. Authentication, authorization, validation and schema errors are
    never retried. Credentials and providers are never switched silently.

    -RequestScript allows tests to inject a request implementation (the bash
    implementation achieves the same by stubbing dp_http_request).
#>
function Invoke-DecisionTransport {
    param(
        [string]$Provider,
        [string]$Uri,
        [hashtable]$Headers,
        [string]$Body,
        [int]$TimeoutSeconds = 30,
        [string]$Transport = 'auto',
        [string]$BaseUrl = '',
        [string]$RequestFile = '',
        [scriptblock]$RequestScript = $null
    )

    $response = $null
    $usedCli = $false

    if ($Provider -eq 'openai' -and $Transport -ne 'rest' -and $RequestFile -and -not $RequestScript) {
        if ($Transport -eq 'cli' -or (Get-Command openai -ErrorAction SilentlyContinue)) {
            $response = Send-DecisionCliRequest -RequestFile $RequestFile -BaseUrl $BaseUrl -TimeoutSeconds $TimeoutSeconds
            $usedCli = $true
        }
    }

    if (-not $usedCli) {
        if ($RequestScript) {
            $response = & $RequestScript $Uri $Headers $Body $TimeoutSeconds
        }
        else {
            $response = Send-DecisionHttpRequest -Uri $Uri -Headers $Headers -Body $Body -TimeoutSeconds $TimeoutSeconds
        }
    }

    $attempts = 0
    while ($true) {
        $attempts++
        if ($response.ok) { break }
        $retryable = Test-DecisionRetryable -StatusCode ([int]$response.statusCode) -ErrorMessage ([string]$response.error)
        if (-not $retryable) { break }
        if ($attempts -gt 1) { break }

        $delay = Get-DecisionRetryDelay -RetryAfter $response.retryAfter
        Start-Sleep -Seconds $delay

        if ($usedCli) {
            $response = Send-DecisionCliRequest -RequestFile $RequestFile -BaseUrl $BaseUrl -TimeoutSeconds $TimeoutSeconds
        }
        elseif ($RequestScript) {
            $response = & $RequestScript $Uri $Headers $Body $TimeoutSeconds
        }
        else {
            $response = Send-DecisionHttpRequest -Uri $Uri -Headers $Headers -Body $Body -TimeoutSeconds $TimeoutSeconds
        }
    }

    $response['attempts'] = $attempts
    $response['transport'] = if ($usedCli) { 'cli' } else { 'rest' }
    return $response
}

# =============================================================================
# NORMALIZATION
# =============================================================================

<#
.SYNOPSIS
    Locate the answer entry for a question in a provider response.
#>
function Get-CdpAnswerEntry {
    param($Response, [string]$Question)

    $answers = Get-CdpProp -Object $Response -Name 'answers'
    if ($null -eq $answers) { return $null }

    if ($answers -is [System.Collections.IDictionary]) {
        foreach ($key in $answers.Keys) {
            if ("$key" -eq $Question) { return , $answers[$key] }
        }
        return $null
    }

    # Object map (Gemini / Microsoft Foundry): answers.<question>
    if ($answers -is [System.Management.Automation.PSCustomObject]) {
        $prop = $answers.PSObject.Properties[$Question]
        if ($null -ne $prop) { return , $prop.Value }
        $props = @($answers.PSObject.Properties)
        if ($props.Count -eq 1) { return , $props[0].Value }
        return $null
    }

    # Ordered array (OpenAI / Azure OpenAI)
    $list = @($answers)
    $fallback = $null
    foreach ($entry in $list) {
        $name = Get-CdpValue (Get-CdpProp -Object $entry -Name 'question') ''
        if ($name -eq $Question) { return , $entry }
        if ($null -eq $fallback) { $fallback = $entry }
    }
    if ($list.Count -eq 1) { return , $fallback }
    return $null
}

<#
.SYNOPSIS
    Extract the selected option name from an answer entry.
#>
function Get-CdpSelectedOption {
    param($AnswerEntry, [string[]]$Options)

    foreach ($field in @('value', 'selected', 'answer', 'choice', 'option', 'id', 'name', 'label')) {
        $candidate = Get-CdpValue (Get-CdpProp -Object $AnswerEntry -Name $field) ''
        if (-not $candidate) { continue }
        foreach ($option in $Options) {
            if ($candidate -eq $option) { return $option }
        }
    }
    return ''
}

<#
.SYNOPSIS
    Extract option probabilities, mapping BY OPTION ID (never by request position).
.DESCRIPTION
    Gemini sorts choice keys before evaluation, so probabilities are always keyed
    by the option identifier rather than by the order of the request.
#>
function Get-CdpProbabilities {
    param($AnswerEntry, $Response, [string[]]$Options)

    $probabilities = [ordered]@{}

    $sources = @()
    $entryProbs = Get-CdpProp -Object $AnswerEntry -Name 'probabilities'
    if ($null -ne $entryProbs) { $sources += $entryProbs }
    $responseProbs = Get-CdpProp -Object $Response -Name 'probabilities'
    if ($null -ne $responseProbs) { $sources += $responseProbs }

    foreach ($source in $sources) {
        if ($source -is [System.Collections.IDictionary]) {
            foreach ($key in $source.Keys) {
                $value = Get-CdpAsDouble $source[$key]
                if ($null -eq $value) { continue }
                foreach ($option in $Options) {
                    if ("$key" -eq $option) { $probabilities[$option] = $value }
                }
            }
        }
        elseif ($source -is [System.Management.Automation.PSCustomObject]) {
            foreach ($prop in @($source.PSObject.Properties)) {
                $value = Get-CdpAsDouble $prop.Value
                if ($null -eq $value) { continue }
                foreach ($option in $Options) {
                    if ("$($prop.Name)" -eq $option) { $probabilities[$option] = $value }
                }
            }
        }
        elseif ($source -is [System.Collections.IEnumerable] -and -not ($source -is [string])) {
            foreach ($item in @($source)) {
                $name = Get-CdpValue (Get-CdpProp -Object $item -Name 'value') ''
                if (-not $name) { $name = Get-CdpValue (Get-CdpProp -Object $item -Name 'id') '' }
                if (-not $name) { $name = Get-CdpValue (Get-CdpProp -Object $item -Name 'name') '' }
                $value = Get-CdpAsDouble (Get-CdpProp -Object $item -Name 'probability')
                if ($null -eq $value) { $value = Get-CdpAsDouble (Get-CdpProp -Object $item -Name 'confidence') }
                if ($null -eq $value) { $value = Get-CdpAsDouble (Get-CdpProp -Object $item -Name 'score') }
                if (-not $name -or $null -eq $value) { continue }
                foreach ($option in $Options) {
                    if ($name -eq $option) { $probabilities[$option] = $value }
                }
            }
        }
    }

    foreach ($container in @($AnswerEntry)) {
        foreach ($field in @('choices', 'options')) {
            $list = Get-CdpProp -Object $container -Name $field
            if ($null -eq $list) { continue }
            if ($list -is [string]) { continue }
            foreach ($item in @($list)) {
                $name = Get-CdpValue (Get-CdpProp -Object $item -Name 'value') ''
                if (-not $name) { $name = Get-CdpValue (Get-CdpProp -Object $item -Name 'id') '' }
                if (-not $name) { $name = Get-CdpValue (Get-CdpProp -Object $item -Name 'name') '' }
                $value = Get-CdpAsDouble (Get-CdpProp -Object $item -Name 'probability')
                if ($null -eq $value) { $value = Get-CdpAsDouble (Get-CdpProp -Object $item -Name 'confidence') }
                if ($null -eq $value) { $value = Get-CdpAsDouble (Get-CdpProp -Object $item -Name 'score') }
                if (-not $name -or $null -eq $value) { continue }
                foreach ($option in $Options) {
                    if ($name -eq $option) { $probabilities[$option] = $value }
                }
            }
        }
    }

    return $probabilities
}

<#
.SYNOPSIS
    Convert a provider response into the normalized internal result (schemaVersion 1).
#>
function ConvertTo-NormalizedDecision {
    param(
        [string]$Provider,
        [string]$Model,
        [string]$Question,
        [string[]]$Options,
        $Response,
        [string]$FallbackReason = $null,
        [string]$Status = 'answered'
    )

    $result = [ordered]@{
        schemaVersion      = $script:SchemaVersion
        provider           = $Provider
        model              = $Model
        status             = $Status
        question           = $Question
        selected           = $null
        decision           = $null
        selectedProbability = $null
        confidence         = $null
        probabilities      = [ordered]@{}
        fallbackReason     = $FallbackReason
        # Optional extensions to schemaVersion 1 (only populated when the
        # provider actually returned them). They never replace the required
        # fields above.
        hints              = @()
        reason             = $null
    }

    if ($null -eq $Response) {
        $result.status = 'error'
        if (-not $result.fallbackReason) { $result.fallbackReason = 'no response from decision provider' }
        return $result
    }

    # Refusal detection (OpenAI-family refusal is abstention, not negative evidence)
    $refusal = Get-CdpProp -Object $Response -Name 'refusal'
    if ($refusal) {
        $result.status = 'refused'
        $result.fallbackReason = 'decision provider refused to answer'
        return $result
    }

    $answerEntry = Get-CdpAnswerEntry -Response $Response -Question $Question
    if ($null -eq $answerEntry) {
        $result.status = 'abstained'
        if (-not $result.fallbackReason) { $result.fallbackReason = 'decision provider returned no answer for the question' }
        return $result
    }

    $answerType = Get-CdpValue (Get-CdpProp -Object $answerEntry -Name 'type') ''
    if ($answerType -match 'refusal') {
        $result.status = 'refused'
        $result.fallbackReason = 'decision provider refused to answer'
        return $result
    }
    if ($answerType -and $answerType -notmatch 'choice' -and $answerType -notmatch 'answer') {
        $result.status = 'abstained'
        $result.fallbackReason = "unsupported answer type '$answerType'"
        return $result
    }

    $selected = Get-CdpSelectedOption -AnswerEntry $answerEntry -Options $Options
    if (-not $selected) {
        $result.status = 'abstained'
        if (-not $result.fallbackReason) { $result.fallbackReason = 'decision provider returned an unknown option name' }
        return $result
    }

    $probabilities = Get-CdpProbabilities -AnswerEntry $answerEntry -Response $Response -Options $Options
    $selectedProbability = Get-CdpAsDouble (Get-CdpProp -Object $answerEntry -Name 'probability')
    if ($null -eq $selectedProbability -and $probabilities.Contains($selected)) {
        $selectedProbability = [double]$probabilities[$selected]
    }

    $confidence = Get-CdpAsDouble (Get-CdpProp -Object $answerEntry -Name 'confidence')
    if ($null -eq $confidence) { $confidence = Get-CdpAsDouble (Get-CdpProp -Object $Response -Name 'confidence') }

    $result.selected = $selected
    $result.probabilities = $probabilities
    $result.selectedProbability = $selectedProbability
    $result.confidence = $confidence

    if ($Question -eq $script:ReviewQuestion) {
        if ($selected -eq 'ship') { $result.decision = 'SHIP' }
        elseif ($selected -eq 'revise') { $result.decision = 'REVISE' }
    }

    # Optional extensions: hints and a human readable reason when supplied.
    $hintSource = Get-CdpProp -Object $Response -Name 'hints'
    if ($null -ne $hintSource) {
        $hintList = @()
        foreach ($hint in @($hintSource)) {
            if ($hint -is [string]) {
                if ($hint) { $hintList += $hint }
            }
            else {
                $hintText = Get-CdpValue (Get-CdpProp -Object $hint -Name 'text') ''
                if (-not $hintText) { $hintText = Get-CdpValue (Get-CdpProp -Object $hint -Name 'hint') '' }
                if ($hintText) { $hintList += $hintText }
            }
        }
        $result.hints = $hintList
    }

    $reason = Get-CdpValue (Get-CdpProp -Object $answerEntry -Name 'reason') ''
    if (-not $reason) { $reason = Get-CdpValue (Get-CdpProp -Object $answerEntry -Name 'rationale') '' }
    if (-not $reason) { $reason = Get-CdpValue (Get-CdpProp -Object $Response -Name 'reason') '' }
    if ($reason) { $result.reason = $reason }

    return $result
}

# =============================================================================
# THRESHOLD GATE
# =============================================================================

<#
.SYNOPSIS
    Apply the asymmetric threshold gate to a normalized decision result.
.DESCRIPTION
    SHIP  : probability >= shipMin, confidence (when returned) >= shipMinConfidence,
            margin over the next option >= shipMinMargin
    REVISE: probability >= reviseMin, confidence (when returned) >= reviseMinConfidence,
            margin over the next option >= reviseMinMargin
    insufficient_evidence always abstains, regardless of probability.
#>
function Test-DecisionThresholds {
    param($Normalized, $Settings)

    $verdict = [ordered]@{
        accepted = $false
        decision = $null
        reason   = ''
    }

    if ($null -eq $Normalized) {
        $verdict.reason = 'no normalized decision result'
        return $verdict
    }
    if ($Normalized.status -ne 'answered') {
        $verdict.reason = "decision provider status '$($Normalized.status)'"
        return $verdict
    }

    $selected = $Normalized.selected
    if (-not $selected) {
        $verdict.reason = 'no selected option'
        return $verdict
    }
    if ($selected -eq 'insufficient_evidence') {
        $verdict.reason = 'insufficient_evidence always abstains'
        return $verdict
    }

    $probability = $Normalized.selectedProbability
    if ($null -eq $probability) {
        $verdict.reason = 'no probability for the selected option'
        return $verdict
    }

    # Margin over the next best option.
    $maxOther = 0.0
    foreach ($key in $Normalized.probabilities.Keys) {
        if ("$key" -eq $selected) { continue }
        $value = Get-CdpAsDouble $Normalized.probabilities[$key]
        if ($null -eq $value) { continue }
        if ($value -gt $maxOther) { $maxOther = $value }
    }
    $margin = [double]$probability - $maxOther
    if ($margin -lt 0) { $margin = 0 }

    $confidence = $Normalized.confidence

    if ($selected -eq 'ship') {
        if ($probability -lt $Settings.shipMinProbability) {
            $verdict.reason = "ship probability $probability below threshold $($Settings.shipMinProbability)"
            return $verdict
        }
        if ($null -ne $confidence -and $confidence -lt $Settings.shipMinConfidence) {
            $verdict.reason = "ship confidence $confidence below threshold $($Settings.shipMinConfidence)"
            return $verdict
        }
        if ($margin -lt $Settings.shipMinMargin) {
            $verdict.reason = "ship margin $margin below threshold $($Settings.shipMinMargin)"
            return $verdict
        }
        $verdict.accepted = $true
        $verdict.decision = 'SHIP'
        $verdict.reason = 'ship thresholds satisfied'
        return $verdict
    }

    if ($selected -eq 'revise') {
        if ($probability -lt $Settings.reviseMinProbability) {
            $verdict.reason = "revise probability $probability below threshold $($Settings.reviseMinProbability)"
            return $verdict
        }
        if ($null -ne $confidence -and $confidence -lt $Settings.reviseMinConfidence) {
            $verdict.reason = "revise confidence $confidence below threshold $($Settings.reviseMinConfidence)"
            return $verdict
        }
        if ($margin -lt $Settings.reviseMinMargin) {
            $verdict.reason = "revise margin $margin below threshold $($Settings.reviseMinMargin)"
            return $verdict
        }
        $verdict.accepted = $true
        $verdict.decision = 'REVISE'
        $verdict.reason = 'revise thresholds satisfied'
        return $verdict
    }

    if ($selected -eq 'interrupt') {
        $monitorMin = $Settings.monitorMinProbability
        $monitorConfidence = $Settings.monitorMinConfidence
        $monitorMargin = $Settings.monitorMinMargin
        if ($probability -lt $monitorMin) {
            $verdict.reason = "interrupt probability $probability below threshold $monitorMin"
            return $verdict
        }
        if ($null -ne $confidence -and $confidence -lt $monitorConfidence) {
            $verdict.reason = "interrupt confidence $confidence below threshold $monitorConfidence"
            return $verdict
        }
        if ($margin -lt $monitorMargin) {
            $verdict.reason = "interrupt margin $margin below threshold $monitorMargin"
            return $verdict
        }
        $verdict.accepted = $true
        $verdict.decision = 'INTERRUPT'
        $verdict.reason = 'interrupt thresholds satisfied'
        return $verdict
    }

    if ($selected -eq 'proceed') {
        $verdict.reason = 'decision provider selected proceed'
        return $verdict
    }

    $verdict.reason = "unsupported selected option '$selected'"
    return $verdict
}

# =============================================================================
# TOP LEVEL PROVIDER INVOCATION
# =============================================================================

<#
.SYNOPSIS
    Invoke the configured decision provider and return a normalized result.
.DESCRIPTION
    Never throws for provider failures: failures are reported through the
    normalized result (status error / abstained) with a fallbackReason.
#>
function Invoke-HahaDecisionProvider {
    param(
        [string]$Provider,
        [string]$Model,
        [string]$Question = 'haha_review',
        [string[]]$Options = @(),
        $Evidence = $null,
        $Settings = $null,
        [string]$BaseUrlOverride = ''
    )

    if ($null -eq $Settings) { $Settings = Get-DecisionProviderSettings }
    if (-not $Options -or $Options.Count -eq 0) {
        if ($Question -eq $script:MonitorQuestion) { $Options = $script:MonitorOptions }
        else { $Options = $script:ReviewOptions }
    }

    $failure = [ordered]@{
        schemaVersion      = $script:SchemaVersion
        provider           = $Provider
        model              = $Model
        status             = 'error'
        question           = $Question
        selected           = $null
        decision           = $null
        selectedProbability = $null
        confidence         = $null
        probabilities      = [ordered]@{}
        fallbackReason     = $null
    }

    if (-not $Provider) {
        $failure.status = 'abstained'
        $failure.fallbackReason = 'no decision provider configured'
        return $failure
    }
    if ($script:SupportedProviders -notcontains $Provider) {
        $failure.fallbackReason = "unsupported decision provider '$Provider'"
        return $failure
    }
    if (-not $Model) {
        $failure.status = 'abstained'
        $failure.fallbackReason = 'no decision model configured'
        return $failure
    }

    $baseUrl = $BaseUrlOverride
    if (-not $baseUrl) { $baseUrl = Resolve-DecisionBaseUrl -Provider $Provider }
    if (-not $baseUrl) {
        $failure.status = 'abstained'
        $failure.fallbackReason = "no base URL configured for provider '$Provider'"
        return $failure
    }
    if (-not (Test-DecisionBaseUrl -Url $baseUrl)) {
        $failure.status = 'error'
        $failure.fallbackReason = "base URL '$baseUrl' is not HTTPS (loopback exceptions do not apply)"
        return $failure
    }

    $uri = Get-DecisionRequestUri -Provider $Provider -Question $Question -BaseUrl $baseUrl
    if (-not $uri) {
        $failure.status = 'error'
        $failure.fallbackReason = "could not build request URI for provider '$Provider'"
        return $failure
    }

    $body = New-DecisionRequestBody -Provider $Provider -Model $Model -Question $Question -Options $Options -Evidence $Evidence
    if ($null -eq $body) {
        $failure.status = 'error'
        $failure.fallbackReason = "could not build request body for provider '$Provider'"
        return $failure
    }
    $bodyJson = $body | ConvertTo-Json -Depth 12 -Compress
    $headers = Get-DecisionRequestHeaders -Provider $Provider

    $requestFile = ''
    if ($Provider -eq 'openai' -and $Settings.transport -ne 'rest') {
        try {
            $requestFile = Join-Path ([System.IO.Path]::GetTempPath()) ("haha-decision-$([System.IO.Path]::GetRandomFileName()).json")
            [System.IO.File]::WriteAllText($requestFile, $bodyJson, (New-Object System.Text.UTF8Encoding($false)))
        } catch {
            $requestFile = ''
        }
    }

    try {
        $response = Invoke-DecisionTransport -Provider $Provider -Uri $uri -Headers $headers -Body $bodyJson `
            -TimeoutSeconds $Settings.timeoutSeconds -Transport $Settings.transport -BaseUrl $baseUrl -RequestFile $requestFile
    }
    finally {
        if ($requestFile -and (Test-Path $requestFile)) { Remove-Item $requestFile -Force -ErrorAction SilentlyContinue }
    }

    if (-not $response.ok) {
        $failure.status = 'error'
        $failure.fallbackReason = "decision provider request failed (http $($response.statusCode)): $($response.error)"
        return $failure
    }

    $parsed = $null
    try {
        $parsed = $response.content | ConvertFrom-Json
    }
    catch {
        $failure.status = 'error'
        $failure.fallbackReason = 'decision provider returned a malformed JSON response'
        return $failure
    }

    return ConvertTo-NormalizedDecision -Provider $Provider -Model $Model -Question $Question -Options $Options -Response $parsed
}

Export-ModuleMember -Function @(
    'Get-DecisionProviderSettings',
    'Get-HahaDecisionEnv',
    'Get-HahaDecisionQuestion',
    'ConvertTo-NormalizedDecisionProvider',
    'Get-DecisionProviderDisplayName',
    'Get-DecisionAgentForSettings',
    'Get-DecisionDefaultProviderForAgent',
    'Test-DecisionProviderCompatible',
    'Resolve-DecisionBaseUrl',
    'Test-DecisionBaseUrl',
    'Get-DecisionRequestUri',
    'New-DecisionEvidence',
    'ConvertTo-DecisionEvidenceText',
    'New-DecisionRequestBody',
    'Get-DecisionRequestHeaders',
    'Send-DecisionHttpRequest',
    'Send-DecisionCliRequest',
    'Test-DecisionRetryable',
    'Get-DecisionRetryDelay',
    'Invoke-DecisionTransport',
    'Get-CdpAnswerEntry',
    'Get-CdpSelectedOption',
    'Get-CdpProbabilities',
    'ConvertTo-NormalizedDecision',
    'Test-DecisionThresholds',
    'Invoke-HahaDecisionProvider'
)


