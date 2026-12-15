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

    Configuration lives in config.json under "decisionProviderConfig" (questions,
    option descriptions, question instructions, thresholds, provider/agent
    aliases, the default-provider map, goose-family lists, and per-provider
    contracts: displayName, defaultModel, contract decisions|systemone|
    systemone-instructions, path, baseUrl env/default/host:port mode, auth
    header/env chain). Identical built-in defaults below keep behaviour unchanged
    when the file/section is absent; a present section overlays per key. The bash
    mirror (bin/decision-provider.sh) implements the same model.
#>

Set-StrictMode -Version Latest

# =============================================================================
# CONSTANTS
# =============================================================================
# Built-in decision-provider contracts. This is the ONLY place per-provider
# strings live in code; config.json "decisionProviderConfig.providers" overlays
# it per key/name (see Invoke-DecisionProviderLoadConfig).
$script:DecisionAuth = @{
    'openai'            = @{ header = 'Authorization'; prefix = 'Bearer '; env = @('OPENAI_API_KEY') }
    'azure-openai'      = @{ mode = 'apiKeyOrToken'; keyHeader = 'api-key'; keyPrefix = ''; keyEnv = @('AZURE_OPENAI_API_KEY'); tokenHeader = 'Authorization'; tokenPrefix = 'Bearer '; tokenEnv = @('AZURE_OPENAI_TOKEN') }
    'gemini'            = @{ header = 'x-goog-api-key'; prefix = ''; env = @('GEMINI_API_KEY') }
    'microsoft-foundry' = @{ mode = 'apiKeyOrToken'; keyHeader = 'Authorization'; keyPrefix = 'Bearer '; keyEnv = @('MICROSOFT_FOUNDRY_API_KEY'); tokenHeader = 'Authorization'; tokenPrefix = 'Bearer '; tokenEnv = @('MICROSOFT_FOUNDRY_TOKEN') }
    'microsoft-copilot' = @{ mode = 'apiKeyOrToken'; keyHeader = 'Authorization'; keyPrefix = 'Bearer '; keyEnv = @('MICROSOFT_COPILOT_API_KEY', 'COPILOT_GITHUB_TOKEN', 'GITHUB_TOKEN', 'GH_TOKEN'); tokenHeader = 'Authorization'; tokenPrefix = 'Bearer '; tokenEnv = @('MICROSOFT_COPILOT_TOKEN') }
    'openrouter'        = @{ header = 'Authorization'; prefix = 'Bearer '; env = @('OPENROUTER_API_KEY') }
    'opencode'          = @{ header = 'Authorization'; prefix = 'Bearer '; env = @('OPENCODE_API_KEY') }
    'nvidia'            = @{ header = 'Authorization'; prefix = 'Bearer '; env = @('NVIDIA_API_KEY') }
    'bifrost'           = @{ header = 'x-bf-vk'; prefix = ''; env = @('BIFROST_TOKEN') }
    'typesafe'          = @{ header = 'Authorization'; prefix = 'Bearer '; env = @('TYPESAFE_API_KEY') }
    'aisense'           = @{ header = 'Authorization'; prefix = 'Bearer '; env = @('AISENSE_API_KEY') }
    'llamacpp'          = @{ header = 'Authorization'; prefix = 'Bearer '; env = @('LLAMA_API_KEY') }
}
$script:DecisionContracts = @{
    'openai'            = @{ displayName = 'OpenAI'; defaultModel = ''; contract = 'decisions'; path = '/decisions'; baseUrl = @{ env = 'OPENAI_BASE_URL'; default = 'https://api.openai.com/v1' }; auth = $script:DecisionAuth['openai'] }
    'azure-openai'      = @{ displayName = 'Azure OpenAI'; defaultModel = ''; contract = 'decisions'; path = '/openai/v1/decisions'; baseUrl = @{ env = 'AZURE_OPENAI_ENDPOINT'; default = '' }; auth = $script:DecisionAuth['azure-openai'] }
    'gemini'            = @{ displayName = 'Google'; defaultModel = ''; contract = 'decisions'; path = '/decisions'; baseUrl = @{ env = 'GEMINI_DECISIONS_BASE_URL'; default = 'https://generativelanguage.googleapis.com/v1beta' }; auth = $script:DecisionAuth['gemini'] }
    'microsoft-foundry' = @{ displayName = 'Microsoft Foundry'; defaultModel = ''; contract = 'systemone'; path = '/providers/microsoft/v1/systemone'; baseUrl = @{ env = 'MICROSOFT_FOUNDRY_BASE_URL'; default = '' }; auth = $script:DecisionAuth['microsoft-foundry'] }
    'microsoft-copilot' = @{ displayName = 'Microsoft'; defaultModel = 'microsoft-decision-1.1'; contract = 'decisions'; path = '/v1/decisions'; baseUrl = @{ env = @('MICROSOFT_COPILOT_BASE_URL', 'GITHUB_COPILOT_BASE_URL'); default = 'http://api.individual.githubcopilot.com' }; auth = $script:DecisionAuth['microsoft-copilot'] }
    'openrouter'        = @{ displayName = 'OpenRouter'; defaultModel = 'perplexity/pplx-decider-v1.3:free'; contract = 'systemone'; path = '/decisions'; baseUrl = @{ env = 'OPENROUTER_DECISIONS_BASE_URL'; default = 'https://openrouter.ai/api/alpha' }; auth = $script:DecisionAuth['openrouter'] }
    'opencode'          = @{ displayName = 'OpenCode'; defaultModel = 'jev-1.13-free'; contract = 'systemone'; path = '/systemone'; baseUrl = @{ env = 'OPENCODE_DECISIONS_BASE_URL'; default = 'https://opencode.ai/inference/systemone/v1' }; auth = $script:DecisionAuth['opencode'] }
    'nvidia'            = @{ displayName = 'NVIDIA'; defaultModel = 'perplexity-ai/pplx-decider-v1.3'; contract = 'systemone'; path = '/systemone'; baseUrl = @{ env = 'NVIDIA_DECISIONS_BASE_URL'; default = 'https://integrate.api.nvidia.com/v1' }; auth = $script:DecisionAuth['nvidia'] }
    'bifrost'           = @{ displayName = 'Bifrost'; defaultModel = 'SystemOne/LiquidAI/d1-Omni-2B-GGUF:Q8_0'; contract = 'systemone-instructions'; path = '/v1/systemone'; baseUrl = @{ env = 'BIFROST_BASE_URL'; mode = 'hostPort'; hostEnv = 'BIFROST_HOST'; hostDefault = 'localhost'; portEnv = 'BIFROST_PORT'; portDefault = '8080'; loopbackScheme = 'http'; remoteScheme = 'https' }; auth = $script:DecisionAuth['bifrost'] }
    'typesafe'          = @{ displayName = 'TypeSafe'; defaultModel = 'jev-latest'; contract = 'systemone'; path = '/systemone'; baseUrl = @{ env = 'TYPESAFE_BASE_URL'; default = 'https://api.typesafe.ai/v1' }; auth = $script:DecisionAuth['typesafe'] }
    'aisense'           = @{ displayName = 'AISense'; defaultModel = 'rules'; contract = 'decisions'; path = '/v1/decide'; baseUrl = @{ env = 'AISENSE_BASE_URL'; default = 'https://aisenseapi.com/services' }; auth = $script:DecisionAuth['aisense'] }
    'llamacpp'          = @{ displayName = 'LlaMaCpp'; defaultModel = 'LiquidAI/d1-Omni-2B-GGUF:Q8_0'; contract = 'systemone-instructions'; path = '/v1/systemone'; baseUrl = @{ env = 'LLAMA_BASE_URL'; mode = 'hostPort'; hostEnv = 'LLAMA_HOST'; hostDefault = 'localhost'; portEnv = 'LLAMA_PORT'; portDefault = '8080'; loopbackScheme = 'http'; remoteScheme = 'http' }; auth = $script:DecisionAuth['llamacpp'] }
}
function Update-DecisionSupportedProviders {
    $script:SupportedProviders = @($script:DecisionContracts.Keys)
}
Update-DecisionSupportedProviders

$script:SchemaVersion = 1
$script:ReviewQuestion = 'haha_review'
$script:ReviewOptions = @('ship', 'revise', 'insufficient_evidence')
$script:MonitorQuestion = 'haha_monitor'
$script:MonitorOptions = @('proceed', 'interrupt')

# Bootstrap thresholds (starting values, not calibrated defaults)
$script:ShipMinConfidence = 0.90
$script:ReviseMinConfidence = 0.70
$script:ShipMinMargin = 0.30
$script:ReviseMinMargin = 0.20

# Evidence envelope bounds
$script:MaxFieldChars = 8000

# Human-readable descriptions sent alongside each choice value. Overlaid from
# config.json "decisionProviderConfig.optionDescriptions" by
# Invoke-DecisionProviderLoadConfig; kept in sync with DP_OPTION_DESCRIPTIONS
# in bin/decision-provider.sh.
$script:OptionDescriptions = @{
    'ship'                 = 'All acceptance criteria are supported by the supplied evidence; no revision is needed'
    'revise'               = 'Specific requirements remain incomplete or incorrect'
    'insufficient_evidence' = 'The evidence is incomplete, truncated, contradictory, or unsuitable for a reliable decision'
    'proceed'              = 'The stage may proceed; no interruption is required'
    'interrupt'            = 'Processing should be interrupted so a human or another system can supply guidance'
}

# Human-readable question instructions required by SystemOne decision
# servers that validate them (llamacpp + bifrost; per-question
# "instructions" field). Overlaid from config.json
# "decisionProviderConfig.questionInstructions" by Invoke-DecisionProviderLoadConfig;
# kept in sync with DP_QUESTION_INSTRUCTIONS in bin/decision-provider.sh.
$script:QuestionInstructions = @{
    'haha_review'  = 'Based on the supplied evidence, are all acceptance criteria met (ship), do specific requirements remain incomplete or incorrect (revise), or is the evidence insufficient for a reliable decision (insufficient_evidence)? Choose exactly one option.'
    'haha_monitor' = 'Based on the supplied evidence, should processing proceed without interruption (proceed), or must it be interrupted so a human or another system can supply guidance (interrupt)? Choose exactly one option.'
}

# Provider aliases (input name -> canonical provider). Overlaid from config.json
# "decisionProviderConfig.providerAliases" by Invoke-DecisionProviderLoadConfig.
$script:ProviderAliases = @{
    'microsoft'        = 'microsoft-copilot'
    'msft'             = 'microsoft-copilot'
    'copilot'          = 'microsoft-copilot'
    'github-copilot'   = 'microsoft-copilot'
    'foundry'          = 'microsoft-foundry'
    'azure-foundry'    = 'microsoft-foundry'
    'google'           = 'gemini'
    'azure'            = 'azure-openai'
    'azureopenai'      = 'azure-openai'
}

# Agent aliases (input name -> canonical agent). Overlaid from config.json
# "decisionProviderConfig.agentAliases".
$script:AgentAliases = @{
    'anthropic'  = 'claude-code'
    'claude'     = 'claude-code'
    'openai'     = 'codex'
    'google'     = 'antigravity'
    'gemini'     = 'antigravity'
    'microsoft'  = 'copilot'
}

# Default decision provider per canonical agent. Overlaid from config.json
# "decisionProviderConfig.defaultProviders".
$script:DefaultProviders = @{
    'claude-code'  = 'typesafe'
    'codex'        = 'openai'
    'copilot'      = 'microsoft-copilot'
    'antigravity'  = 'gemini'
    'oh-my-pi'     = 'aisense'
    'opencode'     = 'aisense'
    'codewhale'    = 'aisense'
    'goose'        = 'aisense'
}

# Multi-family agents: any supported provider is compatible (checked against
# GooseFamilyProviders instead of a single default). Overlaid from config.json
# "decisionProviderConfig.multiFamilyAgents".
$script:MultiFamilyAgents = @('oh-my-pi', 'opencode', 'codewhale', 'goose')

# Providers compatible with the multi-family (goose-family) agents. Overlaid
# from config.json "decisionProviderConfig.gooseFamilyProviders".
$script:GooseFamilyProviders = @('openrouter', 'opencode', 'aisense', 'bifrost', 'nvidia', 'llamacpp')

# =============================================================================
# CONFIGURATION (config.json "decisionProviderConfig" overlay)
# =============================================================================
# Discovery mirrors Get-HahaCatalogConfigFile in haha.ps1: $env:HAHA_CONFIG,
# else <plugin-root>/config.json ($script:PluginRoot when set - haha.ps1 sets
# it AFTER importing this module - else script-relative ../config.json via
# $PSScriptRoot, which is empty when dot-sourced/imported standalone from a
# foreign cwd, hence the cwd-relative fallback). A present section overlays the
# built-in defaults above; per key, so a partial section keeps the remaining
# defaults. Secrets are referenced by env-var NAME only, never values.
function Get-DecisionThresholdFromConfig {
    # Read one numeric threshold from thresholds.<Name>; returns $null when the
    # key is absent or not a plain decimal literal in [0,1]. ConvertFrom-Json
    # numbers arrive as long/double, so stringify first (invariant) to reuse
    # the strict literal grammar. Defined before the loader runs at import.
    param($Thresholds, [string]$Name)
    if ($null -eq $Thresholds) { return $null }
    $prop = $null
    if ($Thresholds -is [System.Collections.IDictionary]) {
        foreach ($k in $Thresholds.Keys) { if ("$k" -eq $Name) { $prop = $Thresholds[$k]; break } }
    } elseif ($Thresholds -is [System.Management.Automation.PSCustomObject]) {
        $p = $Thresholds.PSObject.Properties[$Name]
        if ($null -ne $p) { $prop = $p.Value }
    }
    if ($null -eq $prop) { return $null }
    $text = ("$prop").Trim()
    if ($text -notmatch '^[0-9]+(\.[0-9]+)?$') { return $null }
    $parsed = 0.0
    if (-not [double]::TryParse($text, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$parsed)) { return $null }
    if ($parsed -lt 0 -or $parsed -gt 1) { return $null }
    return $parsed
}

function Get-DecisionProviderConfigFile {
    $file = $env:HAHA_CONFIG
    # haha.ps1 imports this module BEFORE setting $script:PluginRoot; under
    # strict mode reading an unset script variable throws, so probe safely.
    $pluginRoot = $null
    try { $pluginRoot = $script:PluginRoot } catch { $pluginRoot = $null }
    if (-not $file -and $pluginRoot) { $file = Join-Path $pluginRoot 'config.json' }
    if ((-not $file -or -not (Test-Path -LiteralPath $file)) -and $PSScriptRoot) {
        $candidate = Join-Path $PSScriptRoot '..\config.json'
        if (Test-Path -LiteralPath $candidate) { $file = $candidate }
    }
    if ((-not $file -or -not (Test-Path -LiteralPath $file)) -and -not $PSScriptRoot) {
        $candidate = Join-Path (Get-Location).Path 'config.json'
        if (Test-Path -LiteralPath $candidate) { $file = $candidate }
    }
    if ($file -and (Test-Path -LiteralPath $file)) {
        try {
            $cfg = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
            if ($cfg.decisionProviderConfig) { return $file }
        } catch { return $null }
    }
    return $null
}

function ConvertTo-DecisionHashTable {
    param($Value)
    if ($null -eq $Value) { return @{} }
    if ($Value -is [System.Collections.IDictionary]) {
        $h = @{}
        foreach ($k in $Value.Keys) { $h["$k"] = $Value[$k] }
        return $h
    }
    $h = @{}
    if ($Value -is [System.Management.Automation.PSCustomObject]) {
        foreach ($prop in $Value.PSObject.Properties) { $h[$prop.Name] = $prop.Value }
        return $h
    }
    return $h
}

function Merge-DecisionHashTable {
    # Deep merge: nested hashtables merge recursively; any other value
    # (incl. arrays) replaces. Mirrors the bash loader's jq "*" overlay.
    param([hashtable]$Target, $Source)
    if ($null -eq $Source) { return $Target }
    $src = ConvertTo-DecisionHashTable $Source
    foreach ($key in $src.Keys) {
        $existing = $Target[$key]
        $incoming = $src[$key]
        if (($existing -is [hashtable]) -and
            (($incoming -is [System.Collections.IDictionary]) -or ($incoming -is [System.Management.Automation.PSCustomObject]))) {
            $Target[$key] = Merge-DecisionHashTable -Target $existing -Source $incoming
        } elseif ($incoming -is [System.Collections.IEnumerable] -and $incoming -isnot [string] -and $incoming -isnot [System.Collections.IDictionary]) {
            $Target[$key] = @($incoming)
        } else {
            $Target[$key] = $incoming
        }
    }
    return $Target
}

function Get-DecisionProviderContract {
    param([string]$Provider)
    if ($script:DecisionContracts.ContainsKey($Provider)) { return $script:DecisionContracts[$Provider] }
    return $null
}

function Get-DecisionContractField {
    param([string]$Provider, [string]$Name, [string]$Default = '')
    $contract = Get-DecisionProviderContract $Provider
    if ($contract -and $contract.ContainsKey($Name) -and $contract[$Name]) { return [string]$contract[$Name] }
    return $Default
}

function Get-DecisionConfigSectionValue {
    # Strict-mode-safe property read over PSCustomObject/hashtable config
    # fragments: returns $null when the key is absent (direct property access
    # on a missing PSCustomObject property THROWS under Set-StrictMode, which
    # would break partial-section overlays).
    param($Object, [string]$Name)
    if ($null -eq $Object) { return $null }
    if ($Object -is [System.Collections.IDictionary]) {
        foreach ($k in $Object.Keys) { if ("$k" -eq $Name) { return , $Object[$k] } }
        return $null
    }
    if ($Object -is [System.Management.Automation.PSCustomObject]) {
        $p = $Object.PSObject.Properties[$Name]
        if ($null -ne $p) { return , $p.Value }
        return $null
    }
    return $null
}

function Invoke-DecisionProviderLoadConfig {
    $file = Get-DecisionProviderConfigFile
    if (-not $file) { return }
    try { $cfg = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json } catch { return }
    $section = Get-DecisionConfigSectionValue $cfg 'decisionProviderConfig'
    if (-not $section) { return }

    $schemaVersion = Get-DecisionConfigSectionValue $section 'schemaVersion'
    if ($null -ne $schemaVersion -and ("$schemaVersion" -match '^[0-9]+$')) {
        $script:SchemaVersion = [int]$schemaVersion
    }
    $questions = Get-DecisionConfigSectionValue $section 'questions'
    if ($null -ne $questions) {
        $review = Get-DecisionConfigSectionValue $questions 'review'
        if ($null -ne $review) {
            $rvName = Get-DecisionConfigSectionValue $review 'name'
            if ($null -ne $rvName -and "$rvName" -ne '') { $script:ReviewQuestion = [string]$rvName }
            $rvOptions = Get-DecisionConfigSectionValue $review 'options'
            if ($null -ne $rvOptions) { $script:ReviewOptions = @($rvOptions | ForEach-Object { [string]$_ }) }
        }
        $monitor = Get-DecisionConfigSectionValue $questions 'monitor'
        if ($null -ne $monitor) {
            $mnName = Get-DecisionConfigSectionValue $monitor 'name'
            if ($null -ne $mnName -and "$mnName" -ne '') { $script:MonitorQuestion = [string]$mnName }
            $mnOptions = Get-DecisionConfigSectionValue $monitor 'options'
            if ($null -ne $mnOptions) { $script:MonitorOptions = @($mnOptions | ForEach-Object { [string]$_ }) }
        }
    }
    $optionDescriptions = Get-DecisionConfigSectionValue $section 'optionDescriptions'
    if ($null -ne $optionDescriptions) {
        foreach ($prop in $optionDescriptions.PSObject.Properties) {
            $script:OptionDescriptions[$prop.Name] = [string]$prop.Value
        }
    }
    $questionInstructions = Get-DecisionConfigSectionValue $section 'questionInstructions'
    if ($null -ne $questionInstructions) {
        foreach ($prop in $questionInstructions.PSObject.Properties) {
            $script:QuestionInstructions[$prop.Name] = [string]$prop.Value
        }
    }
    $thresholds = Get-DecisionConfigSectionValue $section 'thresholds'
    if ($null -ne $thresholds) {
        $v = Get-DecisionThresholdFromConfig $thresholds 'shipMinConfidence'
        if ($null -ne $v) { $script:ShipMinConfidence = $v }
        $v = Get-DecisionThresholdFromConfig $thresholds 'reviseMinConfidence'
        if ($null -ne $v) { $script:ReviseMinConfidence = $v }
        $v = Get-DecisionThresholdFromConfig $thresholds 'shipMinMargin'
        if ($null -ne $v) { $script:ShipMinMargin = $v }
        $v = Get-DecisionThresholdFromConfig $thresholds 'reviseMinMargin'
        if ($null -ne $v) { $script:ReviseMinMargin = $v }
        $mfcProp = Get-DecisionConfigSectionValue $thresholds 'maxFieldChars'
        if ($null -ne $mfcProp -and ("$mfcProp" -match '^[0-9]+$')) { $script:MaxFieldChars = [int]$mfcProp }
    }
    $providerAliases = Get-DecisionConfigSectionValue $section 'providerAliases'
    if ($null -ne $providerAliases) {
        $script:ProviderAliases = ConvertTo-DecisionHashTable $providerAliases
    }
    $agentAliases = Get-DecisionConfigSectionValue $section 'agentAliases'
    if ($null -ne $agentAliases) {
        $script:AgentAliases = ConvertTo-DecisionHashTable $agentAliases
    }
    $defaultProviders = Get-DecisionConfigSectionValue $section 'defaultProviders'
    if ($null -ne $defaultProviders) {
        $script:DefaultProviders = ConvertTo-DecisionHashTable $defaultProviders
    }
    $multiFamilyAgents = Get-DecisionConfigSectionValue $section 'multiFamilyAgents'
    if ($null -ne $multiFamilyAgents) {
        $script:MultiFamilyAgents = @($multiFamilyAgents | ForEach-Object { [string]$_ })
    }
    $gooseFamilyProviders = Get-DecisionConfigSectionValue $section 'gooseFamilyProviders'
    if ($null -ne $gooseFamilyProviders) {
        $script:GooseFamilyProviders = @($gooseFamilyProviders | ForEach-Object { [string]$_ })
    }
    $providers = Get-DecisionConfigSectionValue $section 'providers'
    if ($null -ne $providers) {
        $existing = @{}
        foreach ($name in $script:DecisionContracts.Keys) { $existing[$name] = $script:DecisionContracts[$name] }
        $merged = Merge-DecisionHashTable -Target $existing -Source $providers
        $script:DecisionContracts = $merged
        # Refresh shared auth specs so contract.auth and DecisionAuth agree.
        foreach ($name in $script:DecisionContracts.Keys) {
            $c = $script:DecisionContracts[$name]
            if ($c -is [hashtable] -and $c.ContainsKey('auth') -and $c['auth']) {
                $script:DecisionAuth[$name] = $c['auth']
                if ($c['auth'] -is [System.Management.Automation.PSCustomObject]) {
                    $script:DecisionAuth[$name] = ConvertTo-DecisionHashTable $c['auth']
                    $c['auth'] = $script:DecisionAuth[$name]
                }
            }
        }
        Update-DecisionSupportedProviders
    }
}

# Load the external decision-provider configuration (no-op when absent).
Invoke-DecisionProviderLoadConfig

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

function Get-HahaDecisionOptions {
    <#
    .SYNOPSIS
    Canonical decision options for a question, shared by the engine and provider layer.
    #>
    param([ValidateSet('review', 'monitor')][string]$Name = 'review')
    if ($Name -eq 'monitor') { return $script:MonitorOptions }
    return $script:ReviewOptions
}

function ConvertTo-NormalizedDecisionProvider {
    param([string]$Provider)
    $lower = "$Provider".ToLowerInvariant()
    # Contract-driven (decisionProviderConfig.providerAliases), mirroring
    # dp_normalize_provider in bin/decision-provider.sh.
    if ($script:ProviderAliases.ContainsKey($lower)) { return [string]$script:ProviderAliases[$lower] }
    return $lower
}

function Get-DecisionAgentForSettings {
    param([string]$Agent)
    # Contract-driven (decisionProviderConfig.agentAliases).
    if ($script:AgentAliases.ContainsKey($Agent)) { return [string]$script:AgentAliases[$Agent] }
    return $Agent
}

function Get-DecisionDefaultProviderForAgent {
    param([string]$Agent)
    # Contract-driven (decisionProviderConfig.defaultProviders).
    if ($script:DefaultProviders.ContainsKey($Agent)) { return [string]$script:DefaultProviders[$Agent] }
    return ''
}

function Test-DecisionProviderCompatible {
    param([string]$Provider, [string]$Agent)
    $normalizedAgent = Get-DecisionAgentForSettings $Agent
    $default = Get-DecisionDefaultProviderForAgent $normalizedAgent
    if (-not $default) { return $true }
    # Contract-driven (decisionProviderConfig.multiFamilyAgents /
    # gooseFamilyProviders), mirroring dp_provider_compatible. The caller
    # passes an already-normalized provider; normalizing again is idempotent
    # for canonical names and keeps direct calls consistent with bash.
    $normalizedProvider = ConvertTo-NormalizedDecisionProvider $Provider
    if ($normalizedAgent -in $script:MultiFamilyAgents) {
        return $normalizedProvider -in $script:GooseFamilyProviders
    }
    return $Provider -eq $default
}

function Get-DecisionProviderDisplayName {
    param([string]$Provider)
    $name = Get-DecisionContractField (ConvertTo-NormalizedDecisionProvider $Provider) 'displayName' ''
    if ($name) { return $name }
    return $Provider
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
        # Contract-driven (decisionProviderConfig.providers.<id>.defaultModel).
        $model = Get-DecisionContractField $provider 'defaultModel' ''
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

    # Contract-driven (decisionProviderConfig.providers.<id>.baseUrl),
    # mirroring dp_resolve_base_url: plain env (+default) / env chain /
    # hostPort mode (explicit URL env, else host:port with loopback/remote
    # schemes). Env names are read from the contract, never hardcoded.
    $contract = Get-DecisionProviderContract $Provider
    if (-not $contract) { return '' }
    $spec = $contract.baseUrl
    if ($null -eq $spec) { return '' }
    if ($spec -isnot [System.Collections.IDictionary]) { $spec = ConvertTo-DecisionHashTable $spec }
    $mode = ''
    if ($spec.ContainsKey('mode') -and $spec['mode']) { $mode = [string]$spec['mode'] }

    if ($mode -eq 'hostPort') {
        $url = ''
        $envNames = @()
        if ($spec.ContainsKey('env') -and $null -ne $spec['env']) { $envNames = @($spec['env']) }
        foreach ($n in $envNames) {
            $v = Get-CdpEnv ([string]$n) ''
            if ($v) { $url = $v; break }
        }
        if (-not $url) {
            $hostDefault = 'localhost'
            if ($spec.ContainsKey('hostDefault') -and $spec['hostDefault']) { $hostDefault = [string]$spec['hostDefault'] }
            $portDefault = '8080'
            if ($spec.ContainsKey('portDefault') -and $spec['portDefault']) { $portDefault = [string]$spec['portDefault'] }
            $loopbackScheme = 'http'
            if ($spec.ContainsKey('loopbackScheme') -and $spec['loopbackScheme']) { $loopbackScheme = [string]$spec['loopbackScheme'] }
            $remoteScheme = 'https'
            if ($spec.ContainsKey('remoteScheme') -and $spec['remoteScheme']) { $remoteScheme = [string]$spec['remoteScheme'] }
            $hostName = $hostDefault
            if ($spec.ContainsKey('hostEnv') -and $spec['hostEnv']) { $hostName = Get-CdpEnv ([string]$spec['hostEnv']) $hostDefault }
            $port = $portDefault
            if ($spec.ContainsKey('portEnv') -and $spec['portEnv']) { $port = Get-CdpEnv ([string]$spec['portEnv']) $portDefault }
            if ($hostName -match '^https?://') { $url = "${hostName}:${port}" }
            elseif ($hostName -eq 'localhost' -or $hostName -match '^127\.' -or $hostName -eq '[::1]') { $url = "${loopbackScheme}://${hostName}:${port}" }
            else { $url = "${remoteScheme}://${hostName}:${port}" }
        }
        return $url.TrimEnd('/')
    }

    $default = ''
    if ($spec.ContainsKey('default') -and $null -ne $spec['default']) { $default = [string]$spec['default'] }
    if ($spec.ContainsKey('env') -and $null -ne $spec['env']) {
        foreach ($n in @($spec['env'])) {
            $v = Get-CdpEnv ([string]$n) ''
            if ($v) { return $v.TrimEnd('/') }
        }
    }
    return $default.TrimEnd('/')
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

    # Contract-driven (decisionProviderConfig.providers.<id>.path),
    # mirroring dp_request_uri.
    $path = Get-DecisionContractField $Provider 'path' ''
    if ($path) { return "$BaseUrl$path" }
    return ''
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
    # Contract-driven (decisionProviderConfig.providers.<id>.contract),
    # mirroring dp_request_body.
    switch (Get-DecisionContractField $Provider 'contract' '') {
        'decisions' {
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
        'systemone' {
            $criteria = [ordered]@{}
            foreach ($option in $Options) { $criteria[$option] = $script:OptionDescriptions[$option] }
            return [ordered]@{
                model = $Model
                state = $evidenceText
                questions = [ordered]@{ $Question = [ordered]@{ type = 'choice'; criteria = $criteria } }
            }
        }
        'systemone-instructions' {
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
    # Contract-driven (decisionProviderConfig.providers.<id>.auth), mirroring
    # dp_request_headers: single {header, prefix, env:[...]} first non-empty
    # wins, or apiKeyOrToken {keyHeader/keyEnv else tokenHeader/tokenEnv}.
    $contract = Get-DecisionProviderContract $Provider
    if (-not $contract) { return $headers }
    $auth = $contract.auth
    if ($null -eq $auth) { return $headers }
    if ($auth -isnot [System.Collections.IDictionary]) { $auth = ConvertTo-DecisionHashTable $auth }
    $mode = ''
    if ($auth.ContainsKey('mode') -and $auth['mode']) { $mode = [string]$auth['mode'] }
    if ($mode -eq 'apiKeyOrToken') {
        $keyHeader = ''
        if ($auth.ContainsKey('keyHeader')) { $keyHeader = [string]$auth['keyHeader'] }
        $keyPrefix = ''
        if ($auth.ContainsKey('keyPrefix')) { $keyPrefix = [string]$auth['keyPrefix'] }
        $tokenHeader = ''
        if ($auth.ContainsKey('tokenHeader')) { $tokenHeader = [string]$auth['tokenHeader'] }
        $tokenPrefix = ''
        if ($auth.ContainsKey('tokenPrefix')) { $tokenPrefix = [string]$auth['tokenPrefix'] }
        $key = ''
        if ($auth.ContainsKey('keyEnv') -and $null -ne $auth['keyEnv']) {
            foreach ($n in @($auth['keyEnv'])) {
                $key = Get-CdpEnv ([string]$n) ''
                if ($key) { break }
            }
        }
        $token = ''
        if ($auth.ContainsKey('tokenEnv') -and $null -ne $auth['tokenEnv']) {
            foreach ($n in @($auth['tokenEnv'])) {
                $token = Get-CdpEnv ([string]$n) ''
                if ($token) { break }
            }
        }
        if ($key -and $keyHeader) { $headers[$keyHeader] = "$keyPrefix$key" }
        elseif ($token -and $tokenHeader) { $headers[$tokenHeader] = "$tokenPrefix$token" }
    } else {
        $header = ''
        if ($auth.ContainsKey('header')) { $header = [string]$auth['header'] }
        $prefix = ''
        if ($auth.ContainsKey('prefix')) { $prefix = [string]$auth['prefix'] }
        $key = ''
        if ($auth.ContainsKey('env') -and $null -ne $auth['env']) {
            foreach ($n in @($auth['env'])) {
                $key = Get-CdpEnv ([string]$n) ''
                if ($key) { break }
            }
        }
        if ($key -and $header) { $headers[$header] = "$prefix$key" }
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
        # Default to the configured review question (mirrors dp_invoke);
        # $script:ReviewQuestion reflects any config.json overlay.
        [string]$Question = $script:ReviewQuestion,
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
    'Get-HahaDecisionOptions',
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


