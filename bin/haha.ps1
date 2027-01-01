<#>
.SYNOPSIS
    haha.ps1 - Headless Agentic Harness Adapter (PowerShell: MCP Server + CLI Orchestration)
    Cross-platform implementation of the Headless Agentic Harness Adapter's iterative loop.
    Imports generic mcp-sdk.psm1 for shared MCP protocol utilities.
#>

#Requires -Version 5.1

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# =============================================================================
# HELPER: Null-coalescing for PowerShell 5.1+
# =============================================================================
function Coalesce {
    param($Value, $Default)
    if ($null -ne $Value -and $Value -ne '') { return $Value }
    return $Default
}

# =============================================================================
# IMPORT THE GENERIC MCP SDK MODULE
# =============================================================================
if ([string]::IsNullOrEmpty($env:MCP_TRANSPORT)) {
    # Deprecated mixed-case alias (Haha_TRANSPORT) - honoured for one cycle.
    $legacyTransport = [Environment]::GetEnvironmentVariable('Haha_TRANSPORT')
    if (-not [string]::IsNullOrEmpty($legacyTransport)) { $env:MCP_TRANSPORT = $legacyTransport }
}
# $PSCommandPath is populated for both direct execution and dot-sourcing, so
# engine functions can be loaded into a worker process without path rewriting.
$script:ScriptDir = if ($PSCommandPath) { Split-Path -Parent $PSCommandPath } else { Split-Path -Parent $MyInvocation.MyCommand.Path }

# The repository VERSION file is the single source of truth for the package
# version. The literal below is only a fallback for packaged layouts where the
# VERSION file is not shipped alongside the engine.
$script:McpServerVersion = '1.5.0'
$versionFile = Join-Path (Split-Path -Parent $script:ScriptDir) 'VERSION'
if (-not (Test-Path -LiteralPath $versionFile)) {
    $versionFile = Join-Path $script:ScriptDir 'VERSION'
}
if (Test-Path -LiteralPath $versionFile) {
    try {
        $versionValue = ((Get-Content -LiteralPath $versionFile -Raw -ErrorAction Stop) -replace '\s', '')
        if ($versionValue) { $script:McpServerVersion = $versionValue }
    }
    catch { }
}

# --- Logging -----------------------------------------------------------------
# MCP stdio framing only permits JSON-RPC on stdout. Write-Host bypasses the
# success stream and lands on stdout when the host is redirected, which would
# corrupt the protocol - so every runtime log goes to stderr instead.
function Write-HahaLog {
    param([string]$Message)
    [Console]::Error.WriteLine($Message)
}
Import-Module (Join-Path $script:ScriptDir 'mcp-sdk.psm1') -Force -DisableNameChecking -WarningAction SilentlyContinue
Import-Module (Join-Path $script:ScriptDir 'decision-provider.psm1') -Force -DisableNameChecking -WarningAction SilentlyContinue
Set-McpServerInfo -Name 'Haha' -Version $script:McpServerVersion

function JsonToDict {
    param($Json)
    if ($null -eq $Json) { return @{} }
    if ($Json -is [System.Collections.IDictionary]) {
        return $Json
    }
    if ($Json -is [string]) {
        if ([string]::IsNullOrWhiteSpace($Json)) { return @{} }
        $obj = $Json | ConvertFrom-Json
        return ConvertTo-McpHashtable $obj
    }
    if ($Json -is [System.Management.Automation.PSCustomObject]) {
        return ConvertTo-McpHashtable $Json
    }
    return @{ value = $Json }
}

# =============================================================================
# CONFIGURATION (from environment variables with defaults, supporting Agent Plugins PLUGIN_ROOT & PLUGIN_DATA)
# =============================================================================
$script:PluginRoot = if ($env:PLUGIN_ROOT) { $env:PLUGIN_ROOT } else { Split-Path -Parent $script:ScriptDir }
$script:Workspace = if ($env:WORKSPACE) { $env:WORKSPACE } else { (Get-Location).Path }

# =============================================================================
# ENVIRONMENT NORMALIZATION (canonical HAHA_* prefix)
# =============================================================================
# The canonical environment variable prefix is uppercase HAHA_*. Deprecated
# mixed-case aliases (Haha_*) are still honoured for one compatibility cycle so
# existing configurations keep working; the canonical name always wins.
$script:LegacyEnvSuffixes = @(
    'STATE_BASE', 'RECIPE_DIR', 'WORK_GUIDELINES', 'REVIEW_GUIDELINES', 'MAX_RETRIES',
    'INITIAL_BACKOFF', 'THROTTLE_DELAY', 'WORKER_MODEL', 'WORKER_PROVIDER', 'WORKER_AGENT',
    'REVIEWER_MODEL', 'REVIEWER_PROVIDER', 'REVIEWER_AGENT', 'MONITOR_MODEL', 'MONITOR_PROVIDER',
    'MONITOR_AGENT', 'MAX_ITERATIONS', 'DECISION_PROVIDER', 'DECISION_MODEL',
    'DECISION_SHIP_MIN_PROBABILITY', 'DECISION_REVISE_MIN_PROBABILITY', 'DECISION_TIMEOUT_SECONDS',
    'GOAL_DECISION_MODEL', 'GOAL_DECISION_PROVIDER', 'GOAL_DECISION_AGENT', 'GOAL_DECISION_STRATEGY',
    'PROFILE'
)
foreach ($suffix in $script:LegacyEnvSuffixes) {
    $canonical = "HAHA_$suffix"
    $value = [Environment]::GetEnvironmentVariable($canonical)
    if ([string]::IsNullOrEmpty($value)) {
        $value = [Environment]::GetEnvironmentVariable("Haha_$suffix")
    }
    if (-not [string]::IsNullOrEmpty($value)) {
        [Environment]::SetEnvironmentVariable($canonical, $value)
    }
}
$script:HahaStateBase = if ($env:HAHA_STATE_BASE) {
    $env:HAHA_STATE_BASE
}
elseif ($env:PLUGIN_DATA) {
    Join-Path $env:PLUGIN_DATA 'state'
}
else {
    Join-Path $script:Workspace '.haha'
}
$script:HahaRecipeDir = Coalesce $env:HAHA_RECIPE_DIR (Join-Path $script:PluginRoot 'recipes')
$script:SafeCommands = @('ls', 'pwd', 'echo', 'date', 'cat', 'mkdir', 'rm', 'cp', 'mv', 'jq')
$script:CmdTimeout = 30

# Rate limit & retry configuration
$script:MaxRetries = [int](Coalesce $env:HAHA_MAX_RETRIES 3)
$script:InitialBackoff = [int](Coalesce $env:HAHA_INITIAL_BACKOFF 5)
$script:ThrottleDelay = [int](Coalesce $env:HAHA_THROTTLE_DELAY 0)

# =============================================================================
# DECISION MODEL CONFIGURATION (goal tree node evaluation)
# =============================================================================
# The typed Decisions API provider layer (decision-provider.psm1) owns
# HAHA_DECISION_PROVIDER / HAHA_DECISION_MODEL and is always invoked directly
# as a callable service. The goal tree decision model is configured
# independently through the dedicated HAHA_GOAL_DECISION_* variables and
# never reads the HAHA_DECISION_* names.
$script:DecisionServiceProvider = Coalesce $env:HAHA_DECISION_PROVIDER ''
$script:DecisionServiceModel = Coalesce $env:HAHA_DECISION_MODEL ''
$script:DecisionShipMinProbability = Coalesce $env:HAHA_DECISION_SHIP_MIN_PROBABILITY '0.95'
$script:DecisionReviseMinProbability = Coalesce $env:HAHA_DECISION_REVISE_MIN_PROBABILITY '0.80'
$script:DecisionTimeoutSeconds = Coalesce $env:HAHA_DECISION_TIMEOUT_SECONDS '30'

$script:DecisionModel = Coalesce $env:HAHA_GOAL_DECISION_MODEL ''
$script:DecisionProvider = Coalesce $env:HAHA_GOAL_DECISION_PROVIDER ''
$script:DecisionAgent = Coalesce $env:HAHA_GOAL_DECISION_AGENT 'goose'
$script:DecisionStrategy = Coalesce $env:HAHA_GOAL_DECISION_STRATEGY 'goal-tree'

# Decision model output options:
#   COMPLETE        - the task has completed; loop terminates successfully
#   REVISIT         - update the task; continue running with info from session/history
#   INDETERMINATE   - insufficient info; add child nodes to gather more information
$script:DecisionValidValues = @('COMPLETE', 'REVISIT', 'INDETERMINATE')

# Default harness used by the headless harness adapter MCP handlers.
$script:DefaultHarness = 'anthropic/claude-code'

# Environment variable defaults
$script:WorkerModel = Coalesce $env:HAHA_WORKER_MODEL ''
$script:WorkerProvider = Coalesce $env:HAHA_WORKER_PROVIDER ''
$script:WorkerAgent = Coalesce $env:HAHA_WORKER_AGENT 'goose'
$script:ReviewerModel = Coalesce $env:HAHA_REVIEWER_MODEL ''
$script:ReviewerProvider = Coalesce $env:HAHA_REVIEWER_PROVIDER ''
$script:ReviewerAgent = Coalesce $env:HAHA_REVIEWER_AGENT 'goose'
$script:MaxIterations = [int](Coalesce $env:HAHA_MAX_ITERATIONS 10)
$script:WorkGuidelines = Coalesce $env:HAHA_WORK_GUIDELINES (Join-Path $script:HahaRecipeDir 'Haha-work.yaml')
$script:ReviewGuidelines = Coalesce $env:HAHA_REVIEW_GUIDELINES (Join-Path $script:HahaRecipeDir 'Haha-review.yaml')
$script:MonitorModel = Coalesce $env:HAHA_MONITOR_MODEL ''
$script:MonitorProvider = Coalesce $env:HAHA_MONITOR_PROVIDER ''
$script:MonitorAgent = Coalesce $env:HAHA_MONITOR_AGENT 'goose'

# AI Harness Model Catalog - Dynamic model profiles based on underlying AI harness
# Sourced from references/headless-agent-harness-adapter-list.md
#
# Two kinds of harness keys:
#   provider/agent         - a harness serving a single model family
#   provider/agent/family  - a harness serving one model family out of the
#                            shared families that goose / codewhale / oh-my-pi can use
#
# Each entry: @{ model = 'model-name'; provider = 'provider-name'; tier = 'lite|pro|ultra' }
$script:HarnessModelCatalog = @{
    'anthropic/claude-code' = @(
        @{ model='fable-5-2'; provider='anthropic'; tier='ultra' },
        @{ model='sonnet-5-5'; provider='anthropic'; tier='pro' },
        @{ model='haiku-5-5'; provider='anthropic'; tier='lite' }
    )
    'openai/codex'          = @(
        @{ model='gpt-6.2-astra'; provider='openai'; tier='ultra' },
        @{ model='gpt-6.2-sol'; provider='openai'; tier='pro' },
        @{ model='gpt-6-luna'; provider='openai'; tier='lite' }
    )
    'google/antigravity'    = @(
        @{ model='gemini-4-carbon'; provider='google'; tier='ultra' },
        @{ model='gemini-4-neon'; provider='google'; tier='pro' },
        @{ model='gemini-4-hydrogen'; provider='google'; tier='lite' }
    )
    'microsoft/copilot'     = @(
        @{ model='mai-code-2'; provider='microsoft'; tier='ultra' },
        @{ model='mai-code-2-flash'; provider='microsoft'; tier='pro' },
        @{ model='mai-code-1.1-flash'; provider='microsoft'; tier='lite' }
    )
    'opencode/opencode'     = @(
        @{ model='qwen4-max-free'; provider='opencode'; tier='ultra' },
        @{ model='mimo-v2.6-flash-free'; provider='opencode'; tier='pro' },
        @{ model='hy4-flash-free'; provider='opencode'; tier='lite' }
    )
}

# Model families that the goose / codewhale / oh-my-pi agents can serve.
# Each family lists the providers that can serve it; the same models are then
# offered under every provider/agent/family key.
$script:ModelFamilyCatalog = @{
    'groq-hosted'       = @{ providers=@('bifrost','groq'); ultra='openai/gpt-oss-120b'; pro='qwen/qwen3.8-27b'; lite='openai/gpt-oss-20b' }
    'nararouter'        = @{ providers=@('bifrost','nararouter'); ultra='glm-5.3-flash-free'; pro='muse-ember-1.1-free'; lite='mistral-medium-free' }
    'openrouter'        = @{ providers=@('bifrost','openrouter'); ultra='meta/muse-ember-1.1:free'; pro='recursive/flint-v1.1:free'; lite='liquid/lfm-3-1.7b:free' }
    'openrouter-nvidia' = @{ providers=@('bifrost','openrouter'); ultra='nvidia/nemotron-3-ultra-550b-a55b:free'; pro='nvidia/nemotron-3.5-super-vl:free'; lite='nvidia/nemotron-3.5-lightning:free' }
    'nvidia'            = @{ providers=@('bifrost','nvidia'); ultra='nvidia/nemotron-3-ultra-550b-a55b'; pro='nvidia/nemotron-3.5-super-vl-120b-a12b'; lite='nvidia/nemotron-3.5-lightning-30b-a3b' }
    'enterprise-closed' = @{ providers=@('bifrost','nvidia'); ultra='thinkingmachines/inkling-2-small'; pro='nvidia/nemotron-3.5-super-vl-120b-a12b'; lite='thinkingmachines/inkling-2-mini' }
    'enterprise-open'   = @{ providers=@('bifrost','nvidia'); ultra='moonshotai/kimi-k3.1-pro'; pro='z-ai/glm-5.3-flash'; lite='poolside/laguna-xs-2.1' }
    'professional-open' = @{ providers=@('bifrost','nvidia'); ultra='stepfun-ai/step-5-preview'; pro='minimaxai/minimax-m3.1-flash'; lite='poolside/laguna-xs-2.1' }
    'opencode-zen'      = @{ providers=@('bifrost','opencode-zen'); ultra='qwen4-max-free'; pro='mimo-v2.6-flash-free'; lite='hy4-flash-free' }
}

# Agents that can serve every model family.
$script:MultiFamilyAgents = @('goose','codewhale','oh-my-pi')

# Harness -> agent mapping (the agent id used to dispatch an invocation).
# The CLI binary is resolved in the invocation branch, e.g. oh-my-pi -> omp.
$script:HarnessAgents = @{
    'anthropic/claude-code' = 'claude'
    'openai/codex'          = 'codex'
    'google/antigravity'    = 'agy'
    'microsoft/copilot'     = 'copilot'
    'opencode/opencode'     = 'opencode'
}

# Expand each model family into provider/agent/family harness keys.
# Model IDs depend on the serving provider: on Bifrost a "hyperscaler" hosting
# prefix is prepended (e.g. bifrost/nvidia/model -> nvidia/model on NVIDIA
# direct, openrouter/model via OpenRouter, nararouter/model via NaraRouter).
# Direct providers are reached with the unprefixed model id.
# EXTERNAL CATALOG OVERRIDE (config.json)
# When a config.json with catalog sections is present (HAHA_CONFIG env path,
# else <plugin-root>/config.json), its entries overlay the built-in catalogs
# per key: missing sections/keys keep the built-in defaults; present entries
# replace individual families/providers (and, after expansion, harness model
# entries); unknown keys are added. Definitions only below — call sites are
# placed (a) before family expansion and (b) after ProviderCatalog.
# =============================================================================
function Get-HahaCatalogConfigFile {
    $file = $env:HAHA_CONFIG
    if (-not $file) { $file = Join-Path $script:PluginRoot 'config.json' }
    if (Test-Path -LiteralPath $file) {
        try { $null = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json; return $file } catch { return $null }
    }
    return $null
}

function Invoke-HahaApplyFamilyConfig {
    $file = Get-HahaCatalogConfigFile
    if (-not $file) { return }
    $cfg = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
    if (-not $cfg.modelFamilies) { return }
    foreach ($prop in $cfg.modelFamilies.PSObject.Properties) {
        $v = $prop.Value
        $script:ModelFamilyCatalog[$prop.Name] = @{
            providers = @($v.providers)
            ultra     = [string]$v.tiers.ultra
            pro       = [string]$v.tiers.pro
            lite      = [string]$v.tiers.lite
        }
    }
}

function Invoke-HahaApplyProviderConfig {
    $file = Get-HahaCatalogConfigFile
    if (-not $file) { return }
    $cfg = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
    if (-not $cfg.providers) { return }
    foreach ($prop in $cfg.providers.PSObject.Properties) {
        $v = $prop.Value
        $script:ProviderCatalog[$prop.Name] = @{
            apiKeyEnv      = [string]$v.apiKeyEnv
            baseUrl        = [string]$v.baseUrl
            cli            = [string]$v.cli
            apiFamily      = [string]$v.apiFamily
            decisionsUrl   = [string]$v.decisionsUrl
            decisionsModel = [string]$v.decisionsModel
            docs           = [string]$v.docs
        }
    }
}

function Invoke-HahaApplyHarnessConfig {
    $file = Get-HahaCatalogConfigFile
    if (-not $file) { return }
    $cfg = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
    if (-not $cfg.harnessModels) { return }
    foreach ($prop in $cfg.harnessModels.PSObject.Properties) {
        $v = $prop.Value
        $models = @($v.models | ForEach-Object {
            @{ model = [string]$_.model; provider = [string]$_.provider; tier = [string]$_.tier }
        })
        $script:HarnessModelCatalog[$prop.Name] = $models
        if ($v.agent) {
            $script:HarnessAgents[$prop.Name] = [string]$v.agent
        } elseif (-not $script:HarnessAgents.ContainsKey($prop.Name)) {
            $parts = $prop.Name -split '/'
            if ($parts.Count -ge 2) { $script:HarnessAgents[$prop.Name] = $parts[1] }
        }
    }
}

# External catalogs: providers + direct harness models overlay after defaults.


# External catalogs: families overlay BEFORE expansion so derived keys follow.
Invoke-HahaApplyFamilyConfig

foreach ($family in $script:ModelFamilyCatalog.Keys) {
    $familySpec = $script:ModelFamilyCatalog[$family]
    foreach ($provider in $familySpec.providers) {
        $hoser = $null
        if ($provider -eq 'bifrost') {
            switch ($family) {
                'groq-hosted' { $hoser = 'groq' }
                'nararouter' { $hoser = 'nararouter' }
                'openrouter' { $hoser = 'openrouter' }
                'openrouter-nvidia' { $hoser = 'openrouter' }
                'nvidia' { $hoser = 'nvidia' }
                'enterprise-closed' { $hoser = 'nvidia' }
                'enterprise-open' { $hoser = 'nvidia' }
                'professional-open' { $hoser = 'nvidia' }
                'opencode-zen' { $hoser = 'opencode' }
            }
        }
        $prefix = if ($hoser) { "$hoser/" } else { '' }
        $agents = $script:MultiFamilyAgents
        if ($family -eq 'opencode-zen') { $agents = @('goose','codewhale','oh-my-pi','opencode') }
        foreach ($agent in $agents) {
            $key = "$provider/$agent/$family"
            $script:HarnessModelCatalog[$key] = @(
                @{ model="$prefix$($familySpec.ultra)"; provider=$provider; tier='ultra' },
                @{ model="$prefix$($familySpec.pro)";   provider=$provider; tier='pro' },
                @{ model="$prefix$($familySpec.lite)";  provider=$provider; tier='lite' }
            )
            $script:HarnessAgents[$key] = $agent
        }
    }
}

# Harness aliases kept so existing profiles and configs keep working. The bare
# provider/agent keys for the multi-family agents resolve to their primary
# model family; legacy names may chain through more than one alias.
$script:HarnessAliases = @{
    'anthropic/claude'   = 'anthropic/claude-code'
    'gemini/antigravity' = 'google/antigravity'
    'copilot/copilot'    = 'microsoft/copilot'
    'goose/goose'        = 'nvidia/goose'
    'openrouter/oh-my-pi'      = 'openrouter/oh-my-pi/openrouter'
    'nvidia/codewhale'   = 'nvidia/codewhale/professional-open'
    'bifrost/codewhale'  = 'bifrost/codewhale/enterprise-open'
    'nvidia/goose'       = 'nvidia/goose/nvidia'
    'bifrost/goose'      = 'bifrost/goose/enterprise-closed'
}

# Agent -> harness mapping (used to pick a harness for adaptive switching)
$script:AgentHarnesses = @{
    'claude'      = 'anthropic/claude-code'
    'claude-code' = 'anthropic/claude-code'
    'anthropic'   = 'anthropic/claude-code'
    'codex'       = 'openai/codex'
    'openai'      = 'openai/codex'
    'agy'         = 'google/antigravity'
    'antigravity' = 'google/antigravity'
    'gemini'      = 'google/antigravity'
    'google'      = 'google/antigravity'
    'copilot'     = 'microsoft/copilot'
    'microsoft'   = 'microsoft/copilot'
    'opencode'    = 'opencode/opencode'
    'oh-my-pi'    = 'openrouter/oh-my-pi/openrouter'
    'openrouter'  = 'openrouter/oh-my-pi/openrouter'
    'codewhale'   = 'nvidia/codewhale/professional-open'
    'nvidia'      = 'nvidia/codewhale/professional-open'
    'bifrost'     = 'bifrost/codewhale/enterprise-open'
    'goose'       = 'nvidia/goose/nvidia'
}

# Provider catalog: REST/CLI metadata per provider
# Sourced from references/headless-agent-harness-adapter-list.md
$script:ProviderCatalog = @{
    'anthropic'  = @{ apiKeyEnv='ANTHROPIC_API_KEY'; baseUrl='https://api.anthropic.com'; cli='ant'; apiFamily='Messages'; decisionsUrl=''; decisionsModel=''; docs='https://platform.claude.com/docs' }
    'openai'     = @{ apiKeyEnv='OPENAI_API_KEY'; baseUrl='https://api.openai.com/'; cli='openai'; apiFamily='Responses'; decisionsUrl='https://api.openai.com/v1/decisions'; decisionsModel='gpt-6-luna'; docs='https://developers.openai.com/' }
    'google'     = @{ apiKeyEnv='GEMINI_API_KEY'; baseUrl='https://generativelanguage.googleapis.com/v1beta'; cli='gemini-api'; apiFamily='Interactions'; decisionsUrl='https://generativelanguage.googleapis.com/v1beta/decisions'; decisionsModel='gemini-decision-1'; docs='https://aistudio.google.com/docs' }
    'microsoft'  = @{ apiKeyEnv='COPILOT_GITHUB_TOKEN'; baseUrl='http://api.individual.githubcopilot.com'; cli='copilot'; apiFamily='Response'; decisionsUrl='http://api.individual.githubcopilot.com/v1/decisions'; decisionsModel='microsoft-decision-1.1'; docs='https://learn.microsoft.com/en-us/azure/foundry/foundry-models/concepts/endpoints' }
    'opencode'   = @{ apiKeyEnv='OPENCODE_API_KEY'; baseUrl='https://opencode.ai/inference'; cli='opencode'; apiFamily='Inference'; decisionsUrl='https://opencode.ai/inference/systemone/v1/systemone'; decisionsModel='jev-1.13-free'; docs='https://opencode.ai/docs/api' }
    'opencode-zen' = @{ apiKeyEnv='OPENCODE_API_KEY'; baseUrl='https://opencode.ai/zen/v1'; cli='opencode'; apiFamily='Inference'; decisionsUrl='https://opencode.ai/zen/v1/systemone'; decisionsModel='jev-1.13-free'; docs='https://opencode.ai/docs/api' }
    'openrouter' = @{ apiKeyEnv='OPENROUTER_API_KEY'; baseUrl='https://openrouter.ai/api/'; cli='omp'; apiFamily='Response'; decisionsUrl='https://openrouter.ai/api/alpha/decisions'; decisionsModel='perplexity/pplx-decider-v1.3:free'; docs='https://openrouter.ai/docs/' }
    'nvidia'     = @{ apiKeyEnv='NVIDIA_API_KEY'; baseUrl='https://integrate.api.nvidia.com/v1'; cli='codewhale'; apiFamily='Completions'; decisionsUrl='https://integrate.api.nvidia.com/v1/systemone'; decisionsModel='perplexity-ai/pplx-decider-v1.3'; docs='https://build.nvidia.com/' }
    'bifrost'    = @{ apiKeyEnv='BIFROST_TOKEN'; baseUrl='https://${BIFROST_HOST}:${BIFROST_PORT}'; cli='codewhale'; apiFamily='Completions'; decisionsUrl='https://${BIFROST_HOST}:${BIFROST_PORT}/v1/systemone'; decisionsModel='SystemOne/LiquidAI/d1-Omni-2B-GGUF:Q8_0'; docs='https://docs.getbifrost.ai/' }
    'llamacpp'   = @{ apiKeyEnv='LLAMA_API_KEY'; baseUrl='http://${LLAMA_HOST}:${LLAMA_PORT}'; cli='curl'; apiFamily='SystemOne'; decisionsUrl='http://${LLAMA_HOST}:${LLAMA_PORT}/v1/systemone'; decisionsModel='LiquidAI/d1-Omni-2B-GGUF:Q8_0'; docs='https://github.com/ggml-org/llama.cpp/tree/master/tools/server' }
    'groq'       = @{ apiKeyEnv='GROQ_API_KEY'; baseUrl='https://api.groq.com/openai/'; cli=''; apiFamily='Responses'; decisionsUrl=''; decisionsModel=''; docs='https://console.groq.com/docs/' }
    'typesafe'   = @{ apiKeyEnv='TYPESAFE_API_KEY'; baseUrl='https://api.typesafe.ai/v1'; cli='jev-cli'; apiFamily='SystemOne'; decisionsUrl='https://api.typesafe.ai/v1/systemone'; decisionsModel='jev-latest'; docs='https://docs.typesafe.ai/api/system-one' }
    'aisense'    = @{ apiKeyEnv='AISENSE_API_KEY'; baseUrl='https://aisenseapi.com/services'; cli='curl'; apiFamily='Decide'; decisionsUrl='https://aisenseapi.com/services/v1/decide'; decisionsModel='rules'; docs='https://aisense.no/free-public-api-decide-api-endpoint' }
    'nararouter' = @{ apiKeyEnv='NARAROUTER_API_KEY'; baseUrl='https://router.bynara.id/v1'; cli='curl'; apiFamily='Responses'; decisionsUrl=''; decisionsModel=''; docs='https://router.bynara.id/docs' }
}

# External catalogs: providers + direct harness models overlay after defaults.
Invoke-HahaApplyProviderConfig
Invoke-HahaApplyHarnessConfig

# =============================================================================
# Agent <-> decision/AI provider compatibility matrix. Explicit provider
# overrides remain supported; defaults are recommendations only.
$script:DecisionCompatibility = @{
    'claude-code' = @{ decisionProviders=@('typesafe'); aiProviders=@('anthropic'); defaultDecisionProvider='typesafe' }
    'codex' = @{ decisionProviders=@('openai'); aiProviders=@('openai'); defaultDecisionProvider='openai' }
    'copilot' = @{ decisionProviders=@('microsoft-copilot'); aiProviders=@('microsoft'); defaultDecisionProvider='microsoft-copilot' }
    'antigravity' = @{ decisionProviders=@('gemini'); aiProviders=@('google'); defaultDecisionProvider='gemini' }
    'oh-my-pi' = @{ decisionProviders=@('openrouter','opencode','aisense','bifrost','nvidia','llamacpp'); aiProviders=@('groq-hosted','openrouter','openrouter-nvidia','nvidia','enterprise-closed','enterprise-open','professional-open','opencode-zen'); defaultDecisionProvider='aisense' }
    'opencode' = @{ decisionProviders=@('openrouter','opencode','aisense','bifrost','nvidia','llamacpp'); aiProviders=@('groq-hosted','openrouter','openrouter-nvidia','nvidia','enterprise-closed','enterprise-open','professional-open','opencode-zen'); defaultDecisionProvider='aisense' }
    'codewhale' = @{ decisionProviders=@('openrouter','opencode','aisense','bifrost','nvidia','llamacpp'); aiProviders=@('groq-hosted','openrouter','openrouter-nvidia','nvidia','enterprise-closed','enterprise-open','professional-open','opencode-zen'); defaultDecisionProvider='aisense' }
    'goose' = @{ decisionProviders=@('openrouter','opencode','aisense','bifrost','nvidia','llamacpp'); aiProviders=@('groq-hosted','openrouter','openrouter-nvidia','nvidia','enterprise-closed','enterprise-open','professional-open','opencode-zen'); defaultDecisionProvider='aisense' }
}

function Get-DecisionProvidersForAgent {
    param([string]$Agent)
    if ($script:DecisionCompatibility.ContainsKey($Agent)) { return $script:DecisionCompatibility[$Agent].decisionProviders }
    return @()
}

function Get-DefaultDecisionProviderForAgent {
    param([string]$Agent)
    if ($script:DecisionCompatibility.ContainsKey($Agent)) { return $script:DecisionCompatibility[$Agent].defaultDecisionProvider }
    return ''
}

function Get-DecisionProviderIdForCatalogProvider {
    param([string]$Provider)
    switch ($Provider) {
        'anthropic' { return '' }
        'opencode-zen' { return 'opencode' }
        'google' { return 'gemini' }
        'microsoft' { return 'microsoft-copilot' }
        'nvidia' { return 'nvidia' }
        'groq' { return '' }
        'nararouter' { return '' }
        default { return $Provider }
    }
}

function Get-DecisionAgentForConfig {
    param($ConfigObj)
    $agent = Coalesce (Coalesce $ConfigObj['workerAgent'] $ConfigObj['reviewerAgent']) ''
    if (-not $agent) { $agent = Coalesce (Coalesce $ConfigObj['monitorAgent'] $ConfigObj['decisionAgent']) 'goose' }
    switch ($agent) {
        { $_ -in @('anthropic','claude') } { return 'claude-code' }
        'openai' { return 'codex' }
        { $_ -in @('google','gemini') } { return 'antigravity' }
        'microsoft' { return 'copilot' }
        default { return $agent }
    }
}

# Canonical tier ordering (highest capability/cost first)
$script:TierOrder = @('ultra', 'pro', 'lite')

function Get-HarnessAgent {
    param([string]$Harness)
    $resolved = Resolve-HarnessName -Harness $Harness
    if ($resolved -and $script:HarnessAgents.ContainsKey($resolved)) { return $script:HarnessAgents[$resolved] }
    return ''
}

function Get-HarnessForAgent {
    param([string]$Agent)
    if ($Agent -and $script:AgentHarnesses.ContainsKey($Agent)) { return $script:AgentHarnesses[$Agent] }
    return ''
}

function Resolve-HarnessName {
    <#
    .SYNOPSIS
        Resolve a harness name (including legacy aliases) to its canonical key.
    .DESCRIPTION
        Aliases may chain (e.g. goose/goose -> nvidia/goose -> nvidia/goose/nvidia),
        so they are followed until a catalog key is reached.
    #>
    param([string]$Harness)
    if (-not $Harness) { return '' }
    $current = $Harness
    for ($depth = 0; $depth -lt 8; $depth++) {
        if ($script:HarnessModelCatalog.ContainsKey($current)) { return $current }
        if (-not $script:HarnessAliases.ContainsKey($current)) { return '' }
        $current = $script:HarnessAliases[$current]
        if (-not $current) { return '' }
    }
    return ''
}

function Get-HarnessTiers {
    <#
    .SYNOPSIS
        Returns the tiers a harness exposes, in catalog order.
    #>
    param([string]$Harness)
    $resolved = Resolve-HarnessName -Harness $Harness
    if (-not $resolved) { return @() }
    return @(Get-HarnessModels -Harness $resolved | ForEach-Object { $_.tier })
}

function Get-HarnessModels {
    param([string]$Harness)
    $resolved = Resolve-HarnessName -Harness $Harness
    if ($resolved) { return @($script:HarnessModelCatalog[$resolved]) }
    return @()
}

function Get-HarnessModelByTier {
    param([string]$Harness, [string]$Tier)
    $models = Get-HarnessModels -Harness $Harness
    foreach ($m in $models) { if ($m.tier -eq $Tier) { return $m } }
    return $null
}

function Resolve-ProfileSpec {
    <#
    .SYNOPSIS
        Resolves a dynamic profile spec into concrete worker/reviewer/monitor settings.
    .DESCRIPTION
        Accepted forms:
          'nvidia/goose'      -> harness with the default tier (ultra)
          'nvidia/goose|pro'  -> harness with an explicit tier
        Returns $null when the value does not name a known harness.
    #>
    param([string]$ProfileValue, [string]$DefaultTier = 'ultra')
    if (-not $ProfileValue) { return $null }
    $harness = $ProfileValue.Trim()
    $tier = $DefaultTier
    if ($harness -match '\|') {
        $parts = $harness -split '\|'
        $harness = $parts[0].Trim()
        if ($parts.Count -gt 1 -and $parts[1].Trim()) { $tier = $parts[1].Trim().ToLower() }
    }
    # Resolve legacy aliases (e.g. 'goose/goose') to the canonical harness key.
    $resolvedHarness = Resolve-HarnessName -Harness $harness
    if (-not $resolvedHarness) { return $null }
    $harness = $resolvedHarness
    # Wrap in @(): an empty result would otherwise unroll to $null and break the
    # .Count lookup under Set-StrictMode.
    $models = @(Get-HarnessModels -Harness $harness)
    if ($models.Count -eq 0) { return $null }

    $workerIndex = -1
    for ($i = 0; $i -lt $models.Count; $i++) {
        if ($models[$i].tier -eq $tier) { $workerIndex = $i; break }
    }
    if ($workerIndex -lt 0) { $workerIndex = 0 }

    $worker   = $models[$workerIndex]
    $reviewer = $models[($workerIndex + 1) % $models.Count]
    $monitor  = $models[($workerIndex + 2) % $models.Count]

    $agent = Get-HarnessAgent -Harness $harness
    if (-not $agent) { $agent = [string]$worker.provider }

    return @{
        Spec             = "$harness|$($worker.tier)"
        Harness          = $harness
        Tier             = $worker.tier
        Agent            = $agent
        WorkerModel      = $worker.model
        WorkerProvider   = $worker.provider
        ReviewerModel    = $reviewer.model
        ReviewerProvider = $reviewer.provider
        MonitorModel     = $monitor.model
        MonitorProvider  = $monitor.provider
    }
}

$script:CurrentProfile = ''
$script:CLITask = ''
$script:CLISessionId = ''

# Profile support via environment variable - dynamic harness profiles only
if ($env:HAHA_PROFILE) {
    $profileName = $env:HAHA_PROFILE

    $harnessSpec = Resolve-ProfileSpec -ProfileValue $profileName
    if ($harnessSpec) {
        $script:WorkerModel = $harnessSpec.WorkerModel
        $script:WorkerProvider = $harnessSpec.WorkerProvider
        $script:WorkerAgent = $harnessSpec.Agent
        $script:ReviewerModel = $harnessSpec.ReviewerModel
        $script:ReviewerProvider = $harnessSpec.ReviewerProvider
        $script:ReviewerAgent = $harnessSpec.Agent
        $script:MonitorModel = $harnessSpec.MonitorModel
        $script:MonitorProvider = $harnessSpec.MonitorProvider
        $script:MonitorAgent = $harnessSpec.Agent
        $script:MaxIterations = 30
        $script:WorkGuidelines = Join-Path $script:HahaRecipeDir 'Haha-work.yaml'
        $script:ReviewGuidelines = Join-Path $script:HahaRecipeDir 'Haha-review.yaml'
        $script:CurrentProfile = $harnessSpec.Spec
        Write-HahaLog "[PROFILE] Loaded dynamic harness profile: $($harnessSpec.Spec) (model: $($script:WorkerModel), provider: $($script:WorkerProvider))"
    }
    else {
        Write-Warning "Profile '$profileName' is not a known harness. Use <harness> or <harness>|<tier>; available: $(($script:HarnessModelCatalog.Keys | Sort-Object) -join ', ')"
    }
}

# =============================================================================
# STATE & PROFILE UTILITIES
# =============================================================================
function Get-StateDir {
    param([string]$SessionId = 'default')
    return Join-Path $script:HahaStateBase $SessionId
}

function Get-StateFile {
    param([string]$SessionId = 'default', [string]$FileName)
    return Join-Path (Get-StateDir -SessionId $SessionId) $FileName
}

function Ensure-StateDir {
    param([string]$SessionId = 'default')
    $dir = Get-StateDir -SessionId $SessionId
    if (-not (Test-Path $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
}

# Derive a deterministic RFC-4122 v4-shaped (lowercase) UUID from an arbitrary
# session id. Session ids in haha are free-form strings (feature names,
# timestamps), but several CLIs (claude --session-id, omp --session-id) require
# a valid UUID; a stable derivation keeps create/resume calls consistent.
# Mirrors haha_session_uuid() in haha.sh (MD5 of the UTF-8 session id).
function Get-HahaSessionUuid {
    param([string]$SessionId = '')
    if (-not $SessionId) { return '' }
    $canonical = $SessionId.ToLowerInvariant()
    if ($canonical -match '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$') {
        return $canonical
    }
    $md5 = [System.Security.Cryptography.MD5]::Create()
    try {
        $bytes = $md5.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($SessionId))
        $hex = ($bytes | ForEach-Object { $_.ToString('x2') }) -join ''
    }
    finally {
        $md5.Dispose()
    }
    # Force version 4 and variant bits so every strict UUID validator accepts it.
    return ($hex.Substring(0, 8) + '-' + $hex.Substring(8, 4) + '-4' + $hex.Substring(13, 3) +
            '-8' + $hex.Substring(17, 3) + '-' + $hex.Substring(20, 12))
}

# opencode requires session ids to start with "ses"; normalize arbitrary haha
# session ids into that shape (opencode --session continues or creates).
function Get-HahaOpencodeSessionId {
    param([string]$SessionId = '')
    if (-not $SessionId) { return '' }
    if ($SessionId.StartsWith('ses')) { return $SessionId }
    $sanitized = ($SessionId.ToLowerInvariant() -replace '[^a-z0-9._-]', '-')
    return "ses_$sanitized"
}

function Test-RateLimitError {
    param([string]$Output)
    if ($Output -match '(?i)(rate_limit|rate limit|429|quota_exceeded|quota exceeded|resource_exhausted|resource exhausted|too many requests|overloaded|throttled)') {
        return $true
    }
    return $false
}

function Apply-RateThrottling {
    param([int]$ThrottleDelay = 0)
    if ($ThrottleDelay -gt 0) {
        Start-Sleep -Seconds $ThrottleDelay
    }
}

function Invoke-LlmWithRetry {
    param(
        [string]$RoleName,
        [string]$SessionId,
        [scriptblock]$ScriptBlock
    )
    $maxRetries = $script:MaxRetries
    $initialBackoff = $script:InitialBackoff
    $throttleDelay = $script:ThrottleDelay
    if ($SessionId -and $SessionId -ne 'default') {
        $configStr = Get-Config -SessionId $SessionId
        if ($configStr) {
            $config = JsonToDict $configStr
            $maxRetries = [int](Coalesce $config['maxRetries'] 3)
            $initialBackoff = [int](Coalesce $config['initialBackoff'] 5)
            $throttleDelay = [int](Coalesce $config['throttleDelay'] 0)
        }
    }
    Apply-RateThrottling -ThrottleDelay $throttleDelay
    $attempt = 1
    $backoff = $initialBackoff
    $maxAttempts = $maxRetries + 1
    $output = ''

    while ($attempt -le $maxAttempts) {
        $output = & $ScriptBlock
        if ($output -and (-not (Test-RateLimitError -Output $output))) {
            return $output
        }

        if ((Test-RateLimitError -Output $output) -or (-not $output)) {
            if ($attempt -lt $maxAttempts) {
                Write-HahaLog "[WARN] [$RoleName] Rate limit / resource constraint detected on attempt $attempt/$maxRetries. Retrying in ${backoff}s..."
                Start-Sleep -Seconds $backoff
                $backoff = $backoff * 2
                $attempt++
                continue
            }
            else {
                Write-HahaLog "[ERROR] [$RoleName] Rate limit / quota error persisted after $maxRetries retries."
                if (Test-RateLimitError -Output $output) {
                    return "RATE_LIMIT_EXCEEDED: $output"
                }
                return $null
            }
        }
        return $output
    }
    return $null
}

# =============================================================================
# CONFIG, TASK, WORK, REVIEW & STATUS MANAGEMENT
# =============================================================================
function Set-Config {
    param(
        [string]$SessionId,
        [string]$WorkerModel,
        [string]$WorkerProvider,
        [string]$ReviewerModel,
        [string]$ReviewerProvider,
        [int]$MaxIterations = 10,
        [bool]$CrossModelEnforced = $true,
        [string]$WorkerAgent = 'goose',
        [string]$ReviewerAgent = 'goose',
        [string]$WorkGuidelines = '',
        [string]$ReviewGuidelines = '',
        [string]$MonitorModel = '',
        [string]$MonitorProvider = '',
        [string]$MonitorAgent = 'goose',
        [string]$DecisionModel = '',
        [string]$DecisionProvider = '',
        [string]$DecisionAgent = 'goose',
        [string]$DecisionStrategy = 'goal-tree',
        [string]$DecisionServiceProvider = '',
        [string]$DecisionServiceModel = '',
        [string]$DecisionShipMinProbability = '0.95',
        [string]$DecisionReviseMinProbability = '0.80',
        [string]$DecisionTimeoutSeconds = '30',

        [int]$InitialBackoff = 5,
        [int]$ThrottleDelay = 0,
        [int]$MaxRetries = 3
    )
    Ensure-StateDir -SessionId $SessionId
    $configFile = Get-StateFile -SessionId $SessionId -FileName 'config.json'
    $configObj = [PSCustomObject]@{
        workerModel              = [string]$WorkerModel
        workerProvider           = [string]$WorkerProvider
        workerAgent              = [string]$WorkerAgent
        reviewerModel            = [string]$ReviewerModel
        reviewerProvider         = [string]$ReviewerProvider
        reviewerAgent            = [string]$ReviewerAgent
        monitorModel             = [string]$MonitorModel
        monitorProvider          = [string]$MonitorProvider
        monitorAgent             = [string]$MonitorAgent
        decisionModel            = [string]$DecisionModel
        decisionProvider         = [string]$DecisionProvider
        decisionAgent            = [string]$DecisionAgent
        decisionStrategy         = [string]$DecisionStrategy
        decisionServiceProvider  = [string]$DecisionServiceProvider
        decisionServiceModel     = [string]$DecisionServiceModel
        decisionShipMinProbability = [string]$DecisionShipMinProbability
        decisionReviseMinProbability = [string]$DecisionReviseMinProbability
        decisionTimeoutSeconds   = [string]$DecisionTimeoutSeconds

        maxIterations            = $MaxIterations
        initialBackoff           = $InitialBackoff
        throttleDelay            = $ThrottleDelay
        maxRetries               = $MaxRetries
        crossModelReviewEnforced = $CrossModelEnforced
        workGuidelines           = [string]$WorkGuidelines
        reviewGuidelines         = [string]$ReviewGuidelines
        configuredAt             = (Get-Date).ToString('o')
    }
    $json = ConvertTo-Json -InputObject $configObj -Depth 10
    $json | Set-Content -Path $configFile -Encoding UTF8
}

function Get-Config {
    param([string]$SessionId = 'default')
    $configFile = Get-StateFile -SessionId $SessionId -FileName 'config.json'
    if (Test-Path $configFile) { return Get-Content $configFile -Raw -Encoding UTF8 }
    return ''
}

function Test-CrossModel {
    param([string]$SessionId = 'default')
    $config = Get-Config -SessionId $SessionId
    if (-not $config) { return '{"valid":true}' }
    $configObj = $config | ConvertFrom-Json
    $enforced = if ($null -ne $configObj.crossModelReviewEnforced) { [bool]$configObj.crossModelReviewEnforced } else { $true }
    if (-not $enforced) { return '{"valid":true}' }
    $workerModel = Coalesce $configObj.workerModel ''
    $workerProvider = Coalesce $configObj.workerProvider ''
    $reviewerModel = Coalesce $configObj.reviewerModel ''
    $reviewerProvider = Coalesce $configObj.reviewerProvider ''
    if ($workerModel -and $reviewerModel -and $workerModel -eq $reviewerModel -and $workerProvider -eq $reviewerProvider) {
        return '{"valid":false,"warning":"Worker and reviewer are the same model/provider. Cross-model review requires different models."}'
    }
    return '{"valid":true}'
}

function Set-Task {
    param([string]$SessionId, [string]$Task)
    Ensure-StateDir -SessionId $SessionId
    $taskFile = Get-StateFile -SessionId $SessionId -FileName 'task.json'
    $taskObj = [PSCustomObject]@{
        task      = [string]$Task
        createdAt = (Get-Date).ToString('o')
    }
    $json = ConvertTo-Json -InputObject $taskObj -Depth 10
    $json | Set-Content -Path $taskFile -Encoding UTF8
    $blockedFile = Get-StateFile -SessionId $SessionId -FileName 'Haha-BLOCKED.md'
    if (Test-Path $blockedFile) { Remove-Item $blockedFile -Force }
}

function Get-Task {
    param([string]$SessionId = 'default')
    $taskFile = Get-StateFile -SessionId $SessionId -FileName 'task.json'
    if (Test-Path $taskFile) { return Get-Content $taskFile -Raw -Encoding UTF8 }
    return ''
}

function Set-Work {
    param([string]$SessionId, [string]$Work, [string]$Summary, [int]$Iteration)
    Ensure-StateDir -SessionId $SessionId
    $workFile = Get-StateFile -SessionId $SessionId -FileName 'work.json'
    $workObj = [PSCustomObject]@{
        work        = [string]$Work
        summary     = [string]$Summary
        submittedAt = (Get-Date).ToString('o')
        iteration   = $Iteration
    }
    $json = ConvertTo-Json -InputObject $workObj -Depth 10
    $json | Set-Content -Path $workFile -Encoding UTF8
    $completeFile = Get-StateFile -SessionId $SessionId -FileName 'work-complete.txt'
    '{"ok":true}' | Set-Content -Path $completeFile -Encoding UTF8

    $histDir = Join-Path (Join-Path (Get-StateDir -SessionId $SessionId) 'history') "iteration_$Iteration"
    if (-not (Test-Path $histDir)) { New-Item -ItemType Directory -Path $histDir -Force | Out-Null }
    Copy-Item -Path $workFile -Destination (Join-Path $histDir 'work.json') -Force
    $workOutFile = Get-StateFile -SessionId $SessionId -FileName 'work.out'
    if (Test-Path $workOutFile) { Copy-Item -Path $workOutFile -Destination (Join-Path $histDir 'work.out') -Force }
}

function Get-Work {
    param([string]$SessionId = 'default')
    $workFile = Get-StateFile -SessionId $SessionId -FileName 'work.json'
    if (Test-Path $workFile) { return Get-Content $workFile -Raw -Encoding UTF8 }
    return ''
}

function Set-Review {
    param([string]$SessionId, [string]$Decision, [string]$Feedback, [int]$Iteration)
    Ensure-StateDir -SessionId $SessionId
    $reviewFile = Get-StateFile -SessionId $SessionId -FileName 'review.json'
    $reviewObj = [PSCustomObject]@{
        decision   = [string]$Decision
        feedback   = [string]$Feedback
        reviewedAt = (Get-Date).ToString('o')
        iteration  = $Iteration
    }
    $json = ConvertTo-Json -InputObject $reviewObj -Depth 10
    $json | Set-Content -Path $reviewFile -Encoding UTF8

    $resultFile = Get-StateFile -SessionId $SessionId -FileName 'review-result.txt'
    $resultObj = [PSCustomObject]@{ decision = [string]$Decision }
    (ConvertTo-Json -InputObject $resultObj -Compress -Depth 10) | Set-Content -Path $resultFile -Encoding UTF8

    $feedbackFile = Get-StateFile -SessionId $SessionId -FileName 'review-feedback.txt'
    $feedbackObj = [PSCustomObject]@{ feedback = [string]$Feedback }
    (ConvertTo-Json -InputObject $feedbackObj -Compress -Depth 10) | Set-Content -Path $feedbackFile -Encoding UTF8

    $histDir = Join-Path (Join-Path (Get-StateDir -SessionId $SessionId) 'history') "iteration_$Iteration"
    if (-not (Test-Path $histDir)) { New-Item -ItemType Directory -Path $histDir -Force | Out-Null }
    Copy-Item -Path $reviewFile -Destination (Join-Path $histDir 'review.json') -Force
    $reviewOutFile = Get-StateFile -SessionId $SessionId -FileName 'review.out'
    if (Test-Path $reviewOutFile) { Copy-Item -Path $reviewOutFile -Destination (Join-Path $histDir 'review.out') -Force }

    if ($Decision -eq 'REVISE') { Cleanup-ForNextIteration -SessionId $SessionId }
}

function Get-Review {
    param([string]$SessionId = 'default')
    $reviewFile = Get-StateFile -SessionId $SessionId -FileName 'review.json'
    if (Test-Path $reviewFile) { return Get-Content $reviewFile -Raw -Encoding UTF8 }
    return ''
}

function Get-ReviewResult {
    param([string]$SessionId = 'default')
    $resultFile = Get-StateFile -SessionId $SessionId -FileName 'review-result.txt'
    if (Test-Path $resultFile) {
        $content = Get-Content $resultFile -Raw -Encoding UTF8
        return ($content | ConvertFrom-Json).decision
    }
    return ''
}

function Get-Feedback {
    param([string]$SessionId = 'default')
    $feedbackFile = Get-StateFile -SessionId $SessionId -FileName 'review-feedback.txt'
    if (Test-Path $feedbackFile) {
        $content = Get-Content $feedbackFile -Raw -Encoding UTF8
        return ($content | ConvertFrom-Json).feedback
    }
    return ''
}

function Get-Status {
    param([string]$SessionId = 'default', [int]$MaxIterations = 10)
    $task = Get-Task -SessionId $SessionId
    $work = Get-Work -SessionId $SessionId
    $reviewResult = Get-ReviewResult -SessionId $SessionId
    $feedback = Get-Feedback -SessionId $SessionId
    $config = Get-Config -SessionId $SessionId
    $blocked = Test-Path (Get-StateFile -SessionId $SessionId -FileName 'Haha-BLOCKED.md')
    $crossModelValidation = JsonToDict (Test-CrossModel -SessionId $SessionId)
    $phase = 'WORK'
    $status = 'running'
    $currentIteration = 1
    if ($blocked) {
        $phase = 'BLOCKED'
        $status = 'blocked'
    }
    elseif ($reviewResult -eq 'SHIP') {
        $phase = 'COMPLETE'
        $status = 'shipped'
        if ($work) {
            $workObj = JsonToDict $work
            $currentIteration = [int](Coalesce $workObj['iteration'] 1)
        }
    }
    elseif ($reviewResult -eq 'REVISE') {
        $phase = 'WORK'
        $status = 'revised'
        if ($work) {
            $workObj = JsonToDict $work
            $currentIteration = [int](Coalesce $workObj['iteration'] 1) + 1
        }
    }
    elseif ($work) {
        $phase = 'REVIEW'
        $status = 'running'
        $workObj = JsonToDict $work
        $currentIteration = [int](Coalesce $workObj['iteration'] 1)
    }
    if ($currentIteration -gt $MaxIterations -and $status -eq 'running') {
        $status = 'max_iterations_reached'
        $phase = 'COMPLETE'
    }
    $taskText = ''
    $createdAt = ''
    if ($task) {
        $taskObj = JsonToDict $task
        $taskText = Coalesce $taskObj['task'] ''
        $createdAt = Coalesce $taskObj['createdAt'] ''
    }
    $workSummary = ''
    if ($work) {
        $workObj = JsonToDict $work
        $workSummary = Coalesce $workObj['summary'] ''
    }
    $workerModel = ''
    $workerProvider = ''
    $workerAgent = ''
    $reviewerModel = ''
    $reviewerProvider = ''
    $reviewerAgent = ''
    $monitorModel = ''
    $monitorProvider = ''
    $monitorAgent = ''
    $decisionModel = ''
    $decisionProvider = ''
    $decisionAgent = ''
    $decisionStrategy = ''
    $decisionServiceProvider = ''
    $decisionServiceModel = ''
    $decisionShipMinProbability = ''
    $decisionReviseMinProbability = ''
    $decisionTimeoutSeconds = ''
    $lastDecision = ''
    $lastDecisionReasoning = ''
    $lastDecisionChildNodes = ''
    $lastDecisionIteration = ''

    # Decision provider layer (typed Decisions API) state
    $decisionServiceMetadata = Get-DecisionServiceMetadata -SessionId $SessionId
    $pendingHints = @(Get-HahaHints -SessionId $SessionId)
    $monitorCheckpoint = Get-MonitorCheckpoint -SessionId $SessionId
    if ($monitorCheckpoint -and (Coalesce $monitorCheckpoint['status'] '') -eq 'interrupted') {
        $phase = 'INTERRUPTED'
        $status = 'interrupted'
    }

    $crossModelEnforced = $true
    $crossModelValid = $true
    $crossModelWarning = ''
    $workGuidelines = ''
    $reviewGuidelines = ''
    if ($config) {
        $configObj = JsonToDict $config
        $workerModel = Coalesce $configObj['workerModel'] ''
        $workerProvider = Coalesce $configObj['workerProvider'] ''
        $workerAgent = Coalesce $configObj['workerAgent'] ''
        $reviewerModel = Coalesce $configObj['reviewerModel'] ''
        $reviewerProvider = Coalesce $configObj['reviewerProvider'] ''
        $reviewerAgent = Coalesce $configObj['reviewerAgent'] ''
        $monitorModel = Coalesce $configObj['monitorModel'] ''
        $monitorProvider = Coalesce $configObj['monitorProvider'] ''
        $monitorAgent = Coalesce $configObj['monitorAgent'] ''
        $decisionModel = Coalesce $configObj['decisionModel'] ''
        $decisionProvider = Coalesce $configObj['decisionProvider'] ''
        $decisionAgent = Coalesce $configObj['decisionAgent'] ''
        $decisionStrategy = Coalesce $configObj['decisionStrategy'] ''
        $decisionServiceProvider = Coalesce $configObj['decisionServiceProvider'] ''
        $decisionServiceModel = Coalesce $configObj['decisionServiceModel'] ''
        $decisionShipMinProbability = Coalesce $configObj['decisionShipMinProbability'] ''
        $decisionReviseMinProbability = Coalesce $configObj['decisionReviseMinProbability'] ''
        $decisionTimeoutSeconds = Coalesce $configObj['decisionTimeoutSeconds'] ''
# Read latest decision from state
        $decisionJson = Get-Decision -SessionId $SessionId
        if ($decisionJson) {
            $decisionObj = $decisionJson | ConvertFrom-Json
            $lastDecision = Coalesce $decisionObj.decision ''
            $lastDecisionReasoning = Coalesce $decisionObj.reasoning ''
            $lastDecisionChildNodes = Coalesce $decisionObj.childNodes ''
            $lastDecisionIteration = Coalesce $decisionObj.iteration ''
        }

        if ($null -ne $configObj['crossModelReviewEnforced']) {
            $crossModelEnforced = [bool]$configObj['crossModelReviewEnforced']
        }
        if ($null -ne $crossModelValidation['valid']) {
            $crossModelValid = [bool]$crossModelValidation['valid']
        }
        $crossModelWarning = Coalesce $crossModelValidation['warning'] ''
        $workGuidelines = Coalesce $configObj['workGuidelines'] ''
        $reviewGuidelines = Coalesce $configObj['reviewGuidelines'] ''
    }
    return [ordered]@{
        sessionId                = $SessionId
        currentIteration         = $currentIteration
        maxIterations            = $MaxIterations
        phase                    = $phase
        status                   = $status
        task                     = if ($taskText) { $taskText } else { $null }
        lastWorkSummary          = if ($workSummary) { $workSummary } else { $null }
        lastFeedback             = if ($feedback) { $feedback } else { $null }
        createdAt                = if ($createdAt) { $createdAt } else { $null }
        updatedAt                = (Get-Date).ToString('o')
        workerModel              = if ($workerModel) { $workerModel } else { $null }
        workerProvider           = if ($workerProvider) { $workerProvider } else { $null }
        workerAgent              = if ($workerAgent) { $workerAgent } else { $null }
        reviewerModel            = if ($reviewerModel) { $reviewerModel } else { $null }
        reviewerProvider         = if ($reviewerProvider) { $reviewerProvider } else { $null }
        reviewerAgent            = if ($reviewerAgent) { $reviewerAgent } else { $null }
        monitorModel             = if ($monitorModel) { $monitorModel } else { $null }
        monitorProvider          = if ($monitorProvider) { $monitorProvider } else { $null }
        monitorAgent             = if ($monitorAgent) { $monitorAgent } else { $null }
        decisionModel            = if ($decisionModel) { $decisionModel } else { $null }
        decisionProvider         = if ($decisionProvider) { $decisionProvider } else { $null }
        decisionAgent            = if ($decisionAgent) { $decisionAgent } else { $null }
        decisionStrategy         = if ($decisionStrategy) { $decisionStrategy } else { $null }
        decisionServiceProvider  = if ($decisionServiceProvider) { $decisionServiceProvider } else { $null }
        decisionServiceModel     = if ($decisionServiceModel) { $decisionServiceModel } else { $null }
        decisionShipMinProbability = if ($decisionShipMinProbability) { $decisionShipMinProbability } else { $null }
        decisionReviseMinProbability = if ($decisionReviseMinProbability) { $decisionReviseMinProbability } else { $null }
        decisionTimeoutSeconds   = if ($decisionTimeoutSeconds) { $decisionTimeoutSeconds } else { $null }
        lastDecisionService      = if ($decisionServiceMetadata) { $decisionServiceMetadata } else { $null }
        pendingHints             = @($pendingHints)
        monitorCheckpoint        = if ($monitorCheckpoint) { $monitorCheckpoint } else { $null }
        lastDecision             = if ($lastDecision) { $lastDecision } else { $null }
        lastDecisionReasoning    = if ($lastDecisionReasoning) { $lastDecisionReasoning } else { $null }
        lastDecisionChildNodes   = if ($lastDecisionChildNodes) { $lastDecisionChildNodes } else { $null }
        lastDecisionIteration    = if ($lastDecisionIteration) { $lastDecisionIteration } else { $null }

        crossModelReviewEnforced = $crossModelEnforced
        crossModelReviewValid    = $crossModelValid
        crossModelReviewWarning  = if ($crossModelWarning) { $crossModelWarning } else { $null }
        workGuidelines           = if ($workGuidelines) { $workGuidelines } else { $null }
        reviewGuidelines         = if ($reviewGuidelines) { $reviewGuidelines } else { $null }
    }
}

function Cleanup-ForNextIteration {
    param([string]$SessionId)
    $files = @('work-complete.txt', 'review-result.txt', 'review-feedback.txt', 'work.json', 'review.json', 'work.out', 'review.out')
    foreach ($file in $files) {
        $path = Get-StateFile -SessionId $SessionId -FileName $file
        if (Test-Path $path -PathType Leaf) { Remove-Item $path -Force }
    }
}

function Reset-Session {
    param([string]$SessionId)
    $stateDir = Get-StateDir -SessionId $SessionId
    if (Test-Path $stateDir) { Remove-Item $stateDir -Recurse -Force }
    # Remove the adapter log artifacts that belong to this session.
    $logDir = Join-Path $script:HahaStateBase 'adapter-logs'
    if (Test-Path -LiteralPath $logDir) {
        Get-ChildItem -LiteralPath $logDir -File -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -eq "$SessionId.log" -or $_.Name -eq "$SessionId.pid" -or $_.Name -like "$SessionId-*.log" } |
            Remove-Item -Force -ErrorAction SilentlyContinue
    }
}

function Block-Iteration {
    param([string]$SessionId, [string]$Reason)
    Ensure-StateDir -SessionId $SessionId
    $blockedFile = Get-StateFile -SessionId $SessionId -FileName 'Haha-BLOCKED.md'
    $Reason | Set-Content -Path $blockedFile -Encoding UTF8
}

# =============================================================================
# ORCHESTRATION HELPERS
# =============================================================================
function Call-WorkerLlm {
    param([string]$Task, [string]$Feedback, [int]$Iteration, [string]$SessionId, [string]$WorkerModel, [string]$WorkerProvider, [string]$WorkerAgent, [string]$WorkGuidelines, [bool]$IsExisting = $false, [string]$Hints = '')
    $prompt = "You are the WORKER in a Headless Agentic Harness Adapter iteration $Iteration.`n`nTask: $Task`n"
    if ($Hints) { $prompt += "HINTS (from the monitor stage - follow them):`n$Hints`n`n" }
    if ($Feedback) { $prompt += "Previous feedback from reviewer: $Feedback`nPlease revise your work based on this feedback.`n" }
    $prompt += "Provide your complete work output and a brief summary.`nOutput format:`nWORK:`n[your complete work here]`n`nSUMMARY:`n[brief summary of what you did]`n"

    return Invoke-LlmWithRetry -RoleName 'WORKER' -SessionId $SessionId -ScriptBlock {
        # All agents get per-session state directory management (parity with goose).
        Ensure-StateDir -SessionId $SessionId
        $stateDir = Get-StateDir -SessionId $SessionId
        $pushDir = Get-Location
        Push-Location $stateDir
        try {
            $result = switch ($WorkerAgent) {
                'anthropic' {
                    # claude --session-id requires a valid UUID; derive a stable
                    # one from the arbitrary haha session id.
                    $claudeId = Get-HahaSessionUuid -SessionId $SessionId
                    $claudeArgs = @('--model', $WorkerModel, '--print', '--permission-mode', 'bypassPermissions')
                    if (-not $SessionId) { $claudeArgs += '--no-session-persistence' }
                    elseif ($IsExisting) { $claudeArgs += @('--resume', $claudeId) }
                    else { $claudeArgs += @('--session-id', $claudeId) }
                    $prompt | claude @claudeArgs 2>$null
                }
                'claude' {
                    $claudeId = Get-HahaSessionUuid -SessionId $SessionId
                    $claudeArgs = @('--model', $WorkerModel, '--print', '--permission-mode', 'bypassPermissions')
                    if (-not $SessionId) { $claudeArgs += '--no-session-persistence' }
                    elseif ($IsExisting) { $claudeArgs += @('--resume', $claudeId) }
                    else { $claudeArgs += @('--session-id', $claudeId) }
                    $prompt | claude @claudeArgs 2>$null
                }
                'openai' {
                    # codex exec has no --no-stream or --ask-for-approval flags,
                    # and exec options must precede the `resume` subcommand.
                    # `resume <id>` starts a new session when the id is unknown,
                    # so it is safe for both new and existing sessions.
                    if (-not $SessionId) {
                        $prompt | codex exec --model $WorkerModel --ephemeral --sandbox danger-full-access --dangerously-bypass-approvals-and-sandbox --dangerously-bypass-hook-trust 2>$null
                    }
                    else {
                        $prompt | codex exec --model $WorkerModel --sandbox danger-full-access --dangerously-bypass-approvals-and-sandbox --dangerously-bypass-hook-trust resume $SessionId 2>$null
                    }
                }
                'codex' {
                    if (-not $SessionId) {
                        $prompt | codex exec --model $WorkerModel --ephemeral --sandbox danger-full-access --dangerously-bypass-approvals-and-sandbox --dangerously-bypass-hook-trust 2>$null
                    }
                    else {
                        $prompt | codex exec --model $WorkerModel --sandbox danger-full-access --dangerously-bypass-approvals-and-sandbox --dangerously-bypass-hook-trust resume $SessionId 2>$null
                    }
                }
                'google' {
                    # agy reads the prompt from stdin in print mode: bare -p would
                    # swallow the next flag as its value, and there is no --format
                    # flag. --conversation requires an internal agy conversation
                    # id the harness does not track, so sessions are addressed
                    # with --project (selects or creates the project).
                    $agyArgs = @('--model', $WorkerModel, '--dangerously-skip-permissions')
                    if ($SessionId) { $agyArgs += @('--project', $SessionId) }
                    $prompt | agy @agyArgs 2>$null
                }
                'gemini' {
                    $agyArgs = @('--model', $WorkerModel, '--dangerously-skip-permissions')
                    if ($SessionId) { $agyArgs += @('--project', $SessionId) }
                    $prompt | agy @agyArgs 2>$null
                }
                'antigravity' {
                    $agyArgs = @('--model', $WorkerModel, '--dangerously-skip-permissions')
                    if ($SessionId) { $agyArgs += @('--project', $SessionId) }
                    $prompt | agy @agyArgs 2>$null
                }
                'agy' {
                    $agyArgs = @('--model', $WorkerModel, '--dangerously-skip-permissions')
                    if ($SessionId) { $agyArgs += @('--project', $SessionId) }
                    $prompt | agy @agyArgs 2>$null
                }
                'copilot' {
                    # -p/--prompt requires the prompt as its value (piped stdin is
                    # only treated as context).
                    $copilotArgs = @('-p', $prompt, '--yolo', '--silent')
                    if ($SessionId -and $IsExisting) { $copilotArgs += "--resume=$SessionId" }
                    elseif ($SessionId) { $copilotArgs += "--name=$SessionId" }
                    copilot @copilotArgs 2>$null
                }
                'opencode' {
                    # --session continues the session or creates it when absent;
                    # ids must start with "ses".
                    $ocId = Get-HahaOpencodeSessionId -SessionId $SessionId
                    $ocArgs = @('run', '--model', $WorkerModel, '--auto')
                    if ($ocId) { $ocArgs += @('--session', $ocId) }
                    opencode @ocArgs $prompt 2>$null
                }
                'oh-my-pi' {
                    # omp --session-id opens the existing session or starts one
                    # under it; requires a lowercase UUID.
                    $ompArgs = @('--model', $WorkerModel, '--print', '--auto-approve', '--approval-mode=yolo')
                    if ($SessionId) { $ompArgs += "--session-id=$(Get-HahaSessionUuid -SessionId $SessionId)" }
                    else { $ompArgs += '--no-session' }
                    omp @ompArgs $prompt 2>$null
                }
                'codewhale' {
                    # codewhale exec cannot start a session under a caller-supplied
                    # id (--session-id/--resume are resume-only), so exec runs are
                    # stateless; codewhale persists its own session ids.
                    codewhale exec --model $WorkerModel --auto --permission-mode full-access $prompt 2>$null
                }
                'goose' {
                    $gooseParams = @("task=$Task", "sessionId=$SessionId")
                    if ($Feedback) { $gooseParams += "feedback=$Feedback" }
                    $gooseArgs = @('run')
                    if ($WorkGuidelines -and (Test-Path $WorkGuidelines)) {
                        $gooseArgs += '--recipe', $WorkGuidelines
                    }
                    $gooseArgs += '--params', ($gooseParams -join ' ')
                    if ($SessionId) {
                        if ($IsExisting) { $gooseArgs += '--resume' }
                        $gooseArgs += '--name', $SessionId
                    }
                    else {
                        $gooseArgs += '--no-session'
                    }
                    $gooseArgs += '--text', $prompt
                    $env:GOOSE_MODEL = $WorkerModel
                    $env:GOOSE_PROVIDER = $WorkerProvider
                    goose $gooseArgs 1>work.out 2>$null
                    if (Test-Path work.out) { Get-Content work.out -Raw }
                    else { $null }
                }
                default { Write-HahaLog "Error: Unknown agent $WorkerAgent"; $null }
            }
            return $result
        }
        finally {
            Pop-Location
        }
    }
}

function Call-ReviewerLlm {
    param([string]$Task, [string]$Work, [string]$Summary, [int]$Iteration, [string]$SessionId, [string]$ReviewerModel, [string]$ReviewerProvider, [string]$ReviewerAgent, [string]$ReviewGuidelines, [bool]$IsExisting = $false, [string]$Hints = '', [string]$ForcedDecision = '')
    $prompt = "You are the REVIEWER in a Headless Agentic Harness Adapter iteration $Iteration.`n`nOriginal Task: $Task`n`nWorker's Work:`n$Work`n`nWorker's Summary: $Summary`n`n"
    if ($Hints) { $prompt += "HINTS (from the monitor stage - take them into account):`n$Hints`n`n" }
    if ($ForcedDecision -eq 'REVISE') {
        $prompt += "A typed decision provider determined that this work REQUIRES REVISION.`nYour job is to produce the actionable feedback the worker needs.`nYou MUST identify the concrete failed acceptance criteria and produce non-empty FEEDBACK.`n`nOutput format:`nDECISION: REVISE`nFEEDBACK: [specific, actionable feedback]`n"
    }
    elseif ($ForcedDecision -eq 'SHIP') {
        $prompt += "A typed decision provider judged this work SHIP. Independently confirm that result.`nIf any requirement remains incomplete or incorrect, answer REVISE with specific, actionable feedback instead.`n`nOutput format:`nDECISION: SHIP or REVISE`nFEEDBACK: [your feedback, or empty if SHIP]`n"
    }
    else {
        $prompt += "Review this work thoroughly. Decide: SHIP (work is complete and correct) or REVISE (needs changes).`nIf REVISE, provide specific, actionable feedback for the worker.`n`nOutput format:`nDECISION: SHIP or REVISE`nFEEDBACK: [your feedback, or empty if SHIP]`n"
    }

    return Invoke-LlmWithRetry -RoleName 'REVIEWER' -SessionId $SessionId -ScriptBlock {
        # All agents get per-session state directory management (parity with goose).
        Ensure-StateDir -SessionId $SessionId
        $stateDir = Get-StateDir -SessionId $SessionId
        $pushDir = Get-Location
        Push-Location $stateDir
        try {
            $result = switch ($ReviewerAgent) {
                'anthropic' {
                    # claude --session-id requires a valid UUID; derive a stable
                    # one from the arbitrary haha session id.
                    $claudeId = Get-HahaSessionUuid -SessionId $SessionId
                    $claudeArgs = @('--model', $ReviewerModel, '--print', '--permission-mode', 'bypassPermissions')
                    if (-not $SessionId) { $claudeArgs += '--no-session-persistence' }
                    elseif ($IsExisting) { $claudeArgs += @('--resume', $claudeId) }
                    else { $claudeArgs += @('--session-id', $claudeId) }
                    $prompt | claude @claudeArgs 2>$null
                }
                'claude' {
                    $claudeId = Get-HahaSessionUuid -SessionId $SessionId
                    $claudeArgs = @('--model', $ReviewerModel, '--print', '--permission-mode', 'bypassPermissions')
                    if (-not $SessionId) { $claudeArgs += '--no-session-persistence' }
                    elseif ($IsExisting) { $claudeArgs += @('--resume', $claudeId) }
                    else { $claudeArgs += @('--session-id', $claudeId) }
                    $prompt | claude @claudeArgs 2>$null
                }
                'openai' {
                    # See Call-WorkerLlm: no --no-stream/--ask-for-approval on codex
                    # exec; options precede `resume`, which self-heals unknown ids.
                    if (-not $SessionId) {
                        $prompt | codex exec --model $ReviewerModel --ephemeral --sandbox danger-full-access --dangerously-bypass-approvals-and-sandbox --dangerously-bypass-hook-trust 2>$null
                    }
                    else {
                        $prompt | codex exec --model $ReviewerModel --sandbox danger-full-access --dangerously-bypass-approvals-and-sandbox --dangerously-bypass-hook-trust resume $SessionId 2>$null
                    }
                }
                'codex' {
                    if (-not $SessionId) {
                        $prompt | codex exec --model $ReviewerModel --ephemeral --sandbox danger-full-access --dangerously-bypass-approvals-and-sandbox --dangerously-bypass-hook-trust 2>$null
                    }
                    else {
                        $prompt | codex exec --model $ReviewerModel --sandbox danger-full-access --dangerously-bypass-approvals-and-sandbox --dangerously-bypass-hook-trust resume $SessionId 2>$null
                    }
                }
                'google' {
                    # See Call-WorkerLlm: stdin prompt, no -p/--format; --project is
                    # the slug-addressable open-or-select path.
                    $agyArgs = @('--model', $ReviewerModel, '--dangerously-skip-permissions')
                    if ($SessionId) { $agyArgs += @('--project', $SessionId) }
                    $prompt | agy @agyArgs 2>$null
                }
                'gemini' {
                    $agyArgs = @('--model', $ReviewerModel, '--dangerously-skip-permissions')
                    if ($SessionId) { $agyArgs += @('--project', $SessionId) }
                    $prompt | agy @agyArgs 2>$null
                }
                'antigravity' {
                    $agyArgs = @('--model', $ReviewerModel, '--dangerously-skip-permissions')
                    if ($SessionId) { $agyArgs += @('--project', $SessionId) }
                    $prompt | agy @agyArgs 2>$null
                }
                'agy' {
                    $agyArgs = @('--model', $ReviewerModel, '--dangerously-skip-permissions')
                    if ($SessionId) { $agyArgs += @('--project', $SessionId) }
                    $prompt | agy @agyArgs 2>$null
                }
                'copilot' {
                    # -p/--prompt requires the prompt as its value (piped stdin is
                    # only treated as context).
                    $copilotArgs = @('-p', $prompt, '--yolo', '--silent')
                    if ($SessionId -and $IsExisting) { $copilotArgs += "--resume=$SessionId" }
                    elseif ($SessionId) { $copilotArgs += "--name=$SessionId" }
                    copilot @copilotArgs 2>$null
                }
                'opencode' {
                    # --session continues the session or creates it when absent;
                    # ids must start with "ses".
                    $ocId = Get-HahaOpencodeSessionId -SessionId $SessionId
                    $ocArgs = @('run', '--model', $ReviewerModel, '--auto')
                    if ($ocId) { $ocArgs += @('--session', $ocId) }
                    opencode @ocArgs $prompt 2>$null
                }
                'oh-my-pi' {
                    # omp --session-id opens the existing session or starts one
                    # under it; requires a lowercase UUID.
                    $ompArgs = @('--model', $ReviewerModel, '--print', '--auto-approve', '--approval-mode=yolo')
                    if ($SessionId) { $ompArgs += "--session-id=$(Get-HahaSessionUuid -SessionId $SessionId)" }
                    else { $ompArgs += '--no-session' }
                    omp @ompArgs $prompt 2>$null
                }
                'codewhale' {
                    # codewhale exec cannot start a session under a caller-supplied
                    # id (--session-id/--resume are resume-only), so exec runs are
                    # stateless.
                    codewhale exec --model $ReviewerModel --auto --permission-mode full-access $prompt 2>$null
                }
                'goose' {
                    $gooseParams = @("task=$Task", "work=$Work", "summary=$Summary", "sessionId=$SessionId")
                    $gooseArgs = @('run')
                    if ($ReviewGuidelines -and (Test-Path $ReviewGuidelines)) {
                        $gooseArgs += '--recipe', $ReviewGuidelines
                    }
                    $gooseArgs += '--params', ($gooseParams -join ' ')
                    if ($SessionId) {
                        if ($IsExisting) { $gooseArgs += '--resume' }
                        $gooseArgs += '--name', $SessionId
                    }
                    else {
                        $gooseArgs += '--no-session'
                    }
                    $gooseArgs += '--text', $prompt
                    $env:GOOSE_MODEL = $ReviewerModel
                    $env:GOOSE_PROVIDER = $ReviewerProvider
                    goose $gooseArgs 1>review.out 2>$null
                    if (Test-Path review.out) { Get-Content review.out -Raw }
                    else { $null }
                }
                default { Write-HahaLog "Error: Unknown agent $ReviewerAgent"; $null }
            }
            return $result
        }
        finally {
            Pop-Location
        }
    }
}

function Call-MonitorLlm {
    param([string]$Prompt, [string]$MonitorModel, [string]$MonitorProvider, [string]$MonitorAgent, [string]$SessionId = '')
    if (-not $MonitorModel) { $MonitorModel = $script:MonitorModel }
    if (-not $MonitorProvider) { $MonitorProvider = $script:MonitorProvider }
    if (-not $MonitorAgent) { $MonitorAgent = $script:MonitorAgent }
    if (-not $MonitorModel) {
        $config = JsonToDict (Get-Config -SessionId $SessionId)
        if ($config) { $MonitorModel = Coalesce $config['monitorModel'] '' }
        if (-not $MonitorModel) { $MonitorModel = $script:WorkerModel }
    }
    if (-not $MonitorProvider) {
        $config = JsonToDict (Get-Config -SessionId $SessionId)
        if ($config) { $MonitorProvider = Coalesce $config['monitorProvider'] '' }
        if (-not $MonitorProvider) { $MonitorProvider = $script:WorkerProvider }
    }
    if (-not $MonitorAgent) {
        $config = JsonToDict (Get-Config -SessionId $SessionId)
        if ($config) { $MonitorAgent = Coalesce $config['monitorAgent'] '' }
        if (-not $MonitorAgent) { $MonitorAgent = $script:WorkerAgent }
    }

    return Invoke-LlmWithRetry -RoleName 'MONITOR' -SessionId $SessionId -ScriptBlock {
        # All agents get per-session state directory management (parity with goose).
        Ensure-StateDir -SessionId $SessionId
        $stateDir = Get-StateDir -SessionId $SessionId
        $pushDir = Get-Location
        Push-Location $stateDir
        try {
            $result = switch ($MonitorAgent) {
                'anthropic' {
                    # Monitor runs after the worker in each iteration, so the
                    # claude session (under the derived UUID) already exists and
                    # --resume continues it.
                    $claudeId = Get-HahaSessionUuid -SessionId $SessionId
                    $claudeArgs = @('--model', $MonitorModel, '--print', '--permission-mode', 'bypassPermissions')
                    if (-not $SessionId) { $claudeArgs += '--no-session-persistence' }
                    else { $claudeArgs += @('--resume', $claudeId) }
                    $Prompt | claude @claudeArgs 2>$null
                }
                'claude' {
                    $claudeId = Get-HahaSessionUuid -SessionId $SessionId
                    $claudeArgs = @('--model', $MonitorModel, '--print', '--permission-mode', 'bypassPermissions')
                    if (-not $SessionId) { $claudeArgs += '--no-session-persistence' }
                    else { $claudeArgs += @('--resume', $claudeId) }
                    $Prompt | claude @claudeArgs 2>$null
                }
                'openai' {
                    # See Call-WorkerLlm: no --no-stream/--ask-for-approval on codex
                    # exec; options precede `resume`, which self-heals unknown ids.
                    if (-not $SessionId) {
                        $Prompt | codex exec --model $MonitorModel --ephemeral --sandbox danger-full-access --dangerously-bypass-approvals-and-sandbox --dangerously-bypass-hook-trust 2>$null
                    }
                    else {
                        $Prompt | codex exec --model $MonitorModel --sandbox danger-full-access --dangerously-bypass-approvals-and-sandbox --dangerously-bypass-hook-trust resume $SessionId 2>$null
                    }
                }
                'codex' {
                    if (-not $SessionId) {
                        $Prompt | codex exec --model $MonitorModel --ephemeral --sandbox danger-full-access --dangerously-bypass-approvals-and-sandbox --dangerously-bypass-hook-trust 2>$null
                    }
                    else {
                        $Prompt | codex exec --model $MonitorModel --sandbox danger-full-access --dangerously-bypass-approvals-and-sandbox --dangerously-bypass-hook-trust resume $SessionId 2>$null
                    }
                }
                'google' {
                    # See Call-WorkerLlm: stdin prompt, no -p/--format; --project is
                    # the slug-addressable open-or-select path.
                    $agyArgs = @('--model', $MonitorModel, '--dangerously-skip-permissions')
                    if ($SessionId) { $agyArgs += @('--project', $SessionId) }
                    $Prompt | agy @agyArgs 2>$null
                }
                'gemini' {
                    $agyArgs = @('--model', $MonitorModel, '--dangerously-skip-permissions')
                    if ($SessionId) { $agyArgs += @('--project', $SessionId) }
                    $Prompt | agy @agyArgs 2>$null
                }
                'antigravity' {
                    $agyArgs = @('--model', $MonitorModel, '--dangerously-skip-permissions')
                    if ($SessionId) { $agyArgs += @('--project', $SessionId) }
                    $Prompt | agy @agyArgs 2>$null
                }
                'agy' {
                    $agyArgs = @('--model', $MonitorModel, '--dangerously-skip-permissions')
                    if ($SessionId) { $agyArgs += @('--project', $SessionId) }
                    $Prompt | agy @agyArgs 2>$null
                }
                'copilot' {
                    # -p/--prompt requires the prompt as its value (piped stdin is
                    # only treated as context).
                    $copilotArgs = @('-p', $Prompt, '--yolo', '--silent')
                    if ($SessionId) { $copilotArgs += "--name=$SessionId" }
                    copilot @copilotArgs 2>$null
                }
                'opencode' {
                    # --session continues the session or creates it when absent;
                    # ids must start with "ses".
                    $ocId = Get-HahaOpencodeSessionId -SessionId $SessionId
                    $ocArgs = @('run', '--model', $MonitorModel, '--auto')
                    if ($ocId) { $ocArgs += @('--session', $ocId) }
                    opencode @ocArgs $Prompt 2>$null
                }
                'oh-my-pi' {
                    # omp --session-id opens the existing session or starts one
                    # under it; requires a lowercase UUID.
                    $ompArgs = @('--model', $MonitorModel, '--print', '--auto-approve', '--approval-mode=yolo')
                    if ($SessionId) { $ompArgs += "--session-id=$(Get-HahaSessionUuid -SessionId $SessionId)" }
                    else { $ompArgs += '--no-session' }
                    omp @ompArgs $Prompt 2>$null
                }
                'codewhale' {
                    # codewhale exec cannot start a session under a caller-supplied
                    # id (--session-id/--resume are resume-only), so exec runs are
                    # stateless.
                    codewhale exec --model $MonitorModel --auto --permission-mode full-access $Prompt 2>$null
                }
                'goose' {
                    $env:GOOSE_MODEL = $MonitorModel
                    $env:GOOSE_PROVIDER = $MonitorProvider
                    if (-not $SessionId) {
                        goose run --no-session --text $Prompt 1>monitor.out 2>$null
                    }
                    else {
                        goose run --name $SessionId --text $Prompt 1>monitor.out 2>$null
                    }
                    if (Test-Path monitor.out) { Get-Content monitor.out -Raw }
                    else { $null }
                }
                default { $Prompt | codex exec --model $MonitorModel --sandbox danger-full-access --dangerously-bypass-approvals-and-sandbox 2>$null }
            }
            return $result
        }
        finally {
            Pop-Location
        }
    }
}


# =============================================================================
# DECISION MODEL (goal tree node evaluation)
# =============================================================================

function Call-DecisionModel {
    param(
        [string]$Task,
        [string]$Work,
        [string]$Summary,
        [string]$Feedback,
        [int]$Iteration,
        [string]$SessionId,
        [string]$DecisionModel,
        [string]$DecisionProvider,
        [string]$DecisionAgent,
        [string]$DecisionStrategy,
        [bool]$IsExisting = $false
    )
    if (-not $DecisionModel) {
        $config = JsonToDict (Get-Config -SessionId $SessionId)
        if ($config) { $DecisionModel = Coalesce $config['decisionModel'] '' }
        if (-not $DecisionModel) { $DecisionModel = $script:WorkerModel }
    }
    if (-not $DecisionProvider) {
        $config = JsonToDict (Get-Config -SessionId $SessionId)
        if ($config) { $DecisionProvider = Coalesce $config['decisionProvider'] '' }
        if (-not $DecisionProvider) { $DecisionProvider = $script:WorkerProvider }
    }
    if (-not $DecisionAgent) {
        $config = JsonToDict (Get-Config -SessionId $SessionId)
        if ($config) { $DecisionAgent = Coalesce $config['decisionAgent'] '' }
        if (-not $DecisionAgent) { $DecisionAgent = $script:WorkerAgent }
    }

    $prompt = "You are the DECISION MODEL in a Headless Agentic Harness Adapter iteration $Iteration.`n`nTask: $Task`n"
    if ($Work) { $prompt += "Worker's Work:`n$Work`n`n" }
    if ($Summary) { $prompt += "Worker's Summary: $Summary`n`n" }
    if ($Feedback) { $prompt += "Previous Reviewer Feedback: $Feedback`n`n" }
    $prompt += "Evaluate the current goal-tree node for this task and decide one of:`n"
    $prompt += "  COMPLETE     - the task has completed; no further action needed`n"
    $prompt += "  REVISIT      - update the task; continue running with information from session/history`n"
    $prompt += "  INDETERMINATE - insufficient information to decide; add child nodes to gather more information`n"
    $prompt += "`nStrategy: $DecisionStrategy`n"
    $prompt += "`nOutput format:`nDECISION: COMPLETE or REVISIT or INDETERMINATE`nREASONING: [brief explanation]`nCHILD_NODES: [if INDETERMINATE, list sub-tasks to gather info; otherwise empty]`n"

    return Invoke-LlmWithRetry -RoleName 'DECISION' -SessionId $SessionId -ScriptBlock {
        # All agents get per-session state directory management (parity with goose).
        Ensure-StateDir -SessionId $SessionId
        $stateDir = Get-StateDir -SessionId $SessionId
        $pushDir = Get-Location
        Push-Location $stateDir
        try {
            $result = switch ($DecisionAgent) {
                'anthropic' {
                    # claude --session-id requires a valid UUID; derive a stable
                    # one from the arbitrary haha session id.
                    $claudeId = Get-HahaSessionUuid -SessionId $SessionId
                    $claudeArgs = @('--model', $DecisionModel, '--print', '--permission-mode', 'bypassPermissions')
                    if (-not $SessionId) { $claudeArgs += '--no-session-persistence' }
                    elseif ($IsExisting) { $claudeArgs += @('--resume', $claudeId) }
                    else { $claudeArgs += @('--session-id', $claudeId) }
                    $prompt | claude @claudeArgs 2>$null
                }
                'claude' {
                    $claudeId = Get-HahaSessionUuid -SessionId $SessionId
                    $claudeArgs = @('--model', $DecisionModel, '--print', '--permission-mode', 'bypassPermissions')
                    if (-not $SessionId) { $claudeArgs += '--no-session-persistence' }
                    elseif ($IsExisting) { $claudeArgs += @('--resume', $claudeId) }
                    else { $claudeArgs += @('--session-id', $claudeId) }
                    $prompt | claude @claudeArgs 2>$null
                }
                'openai' {
                    # See Call-WorkerLlm: no --no-stream/--ask-for-approval on codex
                    # exec; options precede `resume`, which self-heals unknown ids.
                    if (-not $SessionId) {
                        $prompt | codex exec --model $DecisionModel --ephemeral --sandbox danger-full-access --dangerously-bypass-approvals-and-sandbox --dangerously-bypass-hook-trust 2>$null
                    }
                    else {
                        $prompt | codex exec --model $DecisionModel --sandbox danger-full-access --dangerously-bypass-approvals-and-sandbox --dangerously-bypass-hook-trust resume $SessionId 2>$null
                    }
                }
                'codex' {
                    if (-not $SessionId) {
                        $prompt | codex exec --model $DecisionModel --ephemeral --sandbox danger-full-access --dangerously-bypass-approvals-and-sandbox --dangerously-bypass-hook-trust 2>$null
                    }
                    else {
                        $prompt | codex exec --model $DecisionModel --sandbox danger-full-access --dangerously-bypass-approvals-and-sandbox --dangerously-bypass-hook-trust resume $SessionId 2>$null
                    }
                }
                'google' {
                    # See Call-WorkerLlm: stdin prompt, no -p/--format; --project is
                    # the slug-addressable open-or-select path.
                    $agyArgs = @('--model', $DecisionModel, '--dangerously-skip-permissions')
                    if ($SessionId) { $agyArgs += @('--project', $SessionId) }
                    $prompt | agy @agyArgs 2>$null
                }
                'gemini' {
                    $agyArgs = @('--model', $DecisionModel, '--dangerously-skip-permissions')
                    if ($SessionId) { $agyArgs += @('--project', $SessionId) }
                    $prompt | agy @agyArgs 2>$null
                }
                'antigravity' {
                    $agyArgs = @('--model', $DecisionModel, '--dangerously-skip-permissions')
                    if ($SessionId) { $agyArgs += @('--project', $SessionId) }
                    $prompt | agy @agyArgs 2>$null
                }
                'agy' {
                    $agyArgs = @('--model', $DecisionModel, '--dangerously-skip-permissions')
                    if ($SessionId) { $agyArgs += @('--project', $SessionId) }
                    $prompt | agy @agyArgs 2>$null
                }
                'copilot' {
                    # -p/--prompt requires the prompt as its value (piped stdin is
                    # only treated as context).
                    $copilotArgs = @('-p', $prompt, '--yolo', '--silent')
                    if ($SessionId -and $IsExisting) { $copilotArgs += "--resume=$SessionId" }
                    elseif ($SessionId) { $copilotArgs += "--name=$SessionId" }
                    copilot @copilotArgs 2>$null
                }
                'opencode' {
                    # --session continues the session or creates it when absent;
                    # ids must start with "ses".
                    $ocId = Get-HahaOpencodeSessionId -SessionId $SessionId
                    $ocArgs = @('run', '--model', $DecisionModel, '--auto')
                    if ($ocId) { $ocArgs += @('--session', $ocId) }
                    opencode @ocArgs $prompt 2>$null
                }
                'oh-my-pi' {
                    # omp --session-id opens the existing session or starts one
                    # under it; requires a lowercase UUID.
                    $ompArgs = @('--model', $DecisionModel, '--print', '--auto-approve', '--approval-mode=yolo')
                    if ($SessionId) { $ompArgs += "--session-id=$(Get-HahaSessionUuid -SessionId $SessionId)" }
                    else { $ompArgs += '--no-session' }
                    omp @ompArgs $prompt 2>$null
                }
                'codewhale' {
                    # codewhale exec cannot start a session under a caller-supplied
                    # id (--session-id/--resume are resume-only), so exec runs are
                    # stateless.
                    codewhale exec --model $DecisionModel --auto --permission-mode full-access $prompt 2>$null
                }
                'goose' {
                    $gooseParams = @("task=$Task", "sessionId=$SessionId", "decisionStrategy=$DecisionStrategy")
                    if ($Work) { $gooseParams += "work=$Work" }
                    if ($Summary) { $gooseParams += "summary=$Summary" }
                    if ($Feedback) { $gooseParams += "feedback=$Feedback" }
                    $gooseArgs = @('run')
                    $gooseArgs += '--params', ($gooseParams -join ' ')
                    if ($SessionId) {
                        if ($IsExisting) { $gooseArgs += '--resume' }
                        $gooseArgs += '--name', $SessionId
                    }
                    else {
                        $gooseArgs += '--no-session'
                    }
                    $gooseArgs += '--text', $prompt
                    $env:GOOSE_MODEL = $DecisionModel
                    $env:GOOSE_PROVIDER = $DecisionProvider
                    goose $gooseArgs 1>decision.out 2>$null
                    if (Test-Path decision.out) { Get-Content decision.out -Raw }
                    else { $null }
                }
                default { Write-HahaLog "Error: Unknown agent $DecisionAgent"; $null }
            }
            return $result
        }
        finally {
            Pop-Location
        }
    }
}

function Parse-DecisionOutput {
    param([string]$Output, [string]$SessionId = '')
    $decision = ''; $reasoning = ''; $childNodes = ''
    $mDecision = [regex]::Match($Output, '(?i)DECISION:\s*(COMPLETE|REVISIT|INDETERMINATE)')
    if ($mDecision.Success) { $decision = $mDecision.Groups[1].Value.ToUpper() }
    $mReasoning = [regex]::Match($Output, '(?s)REASONING:\s*(.*?)(?:CHILD_NODES:|$)')
    if ($mReasoning.Success) { $reasoning = $mReasoning.Groups[1].Value.Trim() }
    $mChildNodes = [regex]::Match($Output, '(?s)CHILD_NODES:\s*(.*)')
    if ($mChildNodes.Success) { $childNodes = $mChildNodes.Groups[1].Value.Trim() }

    if ($decision -ne 'COMPLETE' -and $decision -ne 'REVISE' -and $decision -ne 'REVISIT' -and $decision -ne 'INDETERMINATE') {
        Write-HahaLog "  Regex parsing failed for decision output, consulting Monitor LLM..."
        $monitorPrompt = "Extract the DECISION (COMPLETE, REVISIT, or INDETERMINATE), REASONING, and CHILD_NODES from the following raw agent output.`n`nOutput format:`nDECISION: COMPLETE or REVISIT or INDETERMINATE`nREASONING: [brief explanation]`nCHILD_NODES: [sub-tasks if INDETERMINATE, otherwise empty]`n`n---`n$Output"
        $monitorResponse = Call-MonitorLlm -Prompt $monitorPrompt -SessionId $SessionId
        if ($monitorResponse) {
            $mDecision2 = [regex]::Match($monitorResponse, '(?i)DECISION:\s*(COMPLETE|REVISIT|INDETERMINATE)')
            if ($mDecision2.Success) { $decision = $mDecision2.Groups[1].Value.ToUpper() }
            $mReasoning2 = [regex]::Match($monitorResponse, '(?s)REASONING:\s*(.*?)(?:CHILD_NODES:|$)')
            if ($mReasoning2.Success) { $reasoning = $mReasoning2.Groups[1].Value.Trim() }
            $mChildNodes2 = [regex]::Match($monitorResponse, '(?s)CHILD_NODES:\s*(.*)')
            if ($mChildNodes2.Success) { $childNodes = $mChildNodes2.Groups[1].Value.Trim() }
        }
    }

    # Normalize REVISE to REVISIT (alias)
    if ($decision -eq 'REVISE') { $decision = 'REVISIT' }

    return @{ decision = $decision; reasoning = $reasoning; childNodes = $childNodes }
}

function Set-Decision {
    param([string]$SessionId, [string]$Decision, [string]$Reasoning, [string]$ChildNodes, [int]$Iteration)
    Ensure-StateDir -SessionId $SessionId
    $decisionFile = Get-StateFile -SessionId $SessionId -FileName 'decision.json'
    $decisionObj = [PSCustomObject]@{
        decision   = [string]$Decision
        reasoning  = [string]$Reasoning
        childNodes = [string]$ChildNodes
        decidedAt  = (Get-Date).ToString('o')
        iteration  = $Iteration
    }
    $json = ConvertTo-Json -InputObject $decisionObj -Depth 10
    $json | Set-Content -Path $decisionFile -Encoding UTF8

    $resultFile = Get-StateFile -SessionId $SessionId -FileName 'decision-result.txt'
    $resultObj = [PSCustomObject]@{ decision = [string]$Decision }
    (ConvertTo-Json -InputObject $resultObj -Compress -Depth 10) | Set-Content -Path $resultFile -Encoding UTF8

    $reasoningFile = Get-StateFile -SessionId $SessionId -FileName 'decision-reasoning.txt'
    $reasoningObj = [PSCustomObject]@{ reasoning = [string]$Reasoning }
    (ConvertTo-Json -InputObject $reasoningObj -Compress -Depth 10) | Set-Content -Path $reasoningFile -Encoding UTF8

    $childNodesFile = Get-StateFile -SessionId $SessionId -FileName 'decision-child-nodes.txt'
    $childNodesObj = [PSCustomObject]@{ childNodes = [string]$ChildNodes }
    (ConvertTo-Json -InputObject $childNodesObj -Compress -Depth 10) | Set-Content -Path $childNodesFile -Encoding UTF8

    $histDir = Join-Path (Join-Path (Get-StateDir -SessionId $SessionId) 'history') "iteration_$Iteration"
    if (-not (Test-Path $histDir)) { New-Item -ItemType Directory -Path $histDir -Force | Out-Null }
    Copy-Item -Path $decisionFile -Destination (Join-Path $histDir 'decision.json') -Force
    $decisionOutFile = Get-StateFile -SessionId $SessionId -FileName 'decision.out'
    if (Test-Path $decisionOutFile) { Copy-Item -Path $decisionOutFile -Destination (Join-Path $histDir 'decision.out') -Force }
}

function Get-Decision {
    param([string]$SessionId = 'default')
    $decisionFile = Get-StateFile -SessionId $SessionId -FileName 'decision.json'
    if (Test-Path $decisionFile) { return Get-Content $decisionFile -Raw -Encoding UTF8 }
    return ''
}

function Get-DecisionResult {
    param([string]$SessionId = 'default')
    $resultFile = Get-StateFile -SessionId $SessionId -FileName 'decision-result.txt'
    if (Test-Path $resultFile) {
        $content = Get-Content $resultFile -Raw -Encoding UTF8
        return ($content | ConvertFrom-Json).decision
    }
    return ''
}

function Get-DecisionReasoning {
    param([string]$SessionId = 'default')
    $file = Get-StateFile -SessionId $SessionId -FileName 'decision-reasoning.txt'
    if (Test-Path $file) {
        $content = Get-Content $file -Raw -Encoding UTF8
        return ($content | ConvertFrom-Json).reasoning
    }
    return ''
}

function Get-DecisionChildNodes {
    param([string]$SessionId = 'default')
    $file = Get-StateFile -SessionId $SessionId -FileName 'decision-child-nodes.txt'
    if (Test-Path $file) {
        $content = Get-Content $file -Raw -Encoding UTF8
        return ($content | ConvertFrom-Json).childNodes
    }
    return ''
}

function Update-TaskForRevisit {
    param([string]$SessionId, [string]$Task, [string]$Reasoning, [string]$ChildNodes, [int]$Iteration)
    Ensure-StateDir -SessionId $SessionId
    $taskFile = Get-StateFile -SessionId $SessionId -FileName 'task.json'
    $existingTask = ''
    if (Test-Path $taskFile) {
        $existingTask = (Get-Content $taskFile -Raw -Encoding UTF8 | ConvertFrom-Json).task
    }

    $updatedTask = $Task
    $updates = @()
    if ($Reasoning) { $updates += "Reasoning: $Reasoning" }
    if ($ChildNodes) { $updates += "Child Nodes (gather more info): $ChildNodes" }
    if ($updates.Count -gt 0) {
        $updatedTask = $Task + "`n`n--- Decision Model Updates (Iteration $Iteration) ---`n" + ($updates -join "`n")
    }

    $taskObj = [PSCustomObject]@{
        task      = [string]$updatedTask
        createdAt = (Get-Date).ToString('o')
        updatedAt = (Get-Date).ToString('o')
        originalTask = [string]$existingTask
    }
    $json = ConvertTo-Json -InputObject $taskObj -Depth 10
    $json | Set-Content -Path $taskFile -Encoding UTF8
    return $updatedTask
}

function Parse-WorkerOutput {
    param([string]$Output, [string]$MonitorModel = '', [string]$MonitorProvider = '', [string]$MonitorAgent = '', [string]$OutputFile = '', [string]$SessionId = '')
    $work = ''; $summary = ''
    $mWork = [regex]::Match($Output, '(?s)WORK:(.*?)SUMMARY:')
    if ($mWork.Success) { $work = $mWork.Groups[1].Value.Trim() }
    $mSummary = [regex]::Match($Output, '(?s)SUMMARY:(.*)')
    if ($mSummary.Success) { $summary = $mSummary.Groups[1].Value.Trim() }
    if (-not $work -or -not $summary) {
        Write-HahaLog "  Regex parsing failed for worker output, consulting Monitor LLM..."
        if ($MonitorAgent -eq 'goose' -and $OutputFile -and (Test-Path $OutputFile)) {
            $monitorPrompt = "Read the file at '$OutputFile' then extract the WORK and SUMMARY sections from its content.`n`nIf the agent created or modified files, include the file paths and key content in WORK.`nSummarize what was accomplished in SUMMARY.`n`nOutput format:`nWORK:`n[extracted work content]`n`nSUMMARY:`n[one-line summary]"
        }
        else {
            $monitorPrompt = "Extract the WORK and SUMMARY sections from the following raw agent output.`n`nIf the agent created or modified files, include the file paths and key content in WORK.`nSummarize what was accomplished in SUMMARY.`n`nOutput format:`nWORK:`n[extracted work content]`n`nSUMMARY:`n[one-line summary]`n`n---`n$Output"
        }
        $monitorResponse = Call-MonitorLlm -Prompt $monitorPrompt -MonitorModel $MonitorModel -MonitorProvider $MonitorProvider -MonitorAgent $MonitorAgent -SessionId $SessionId
        if ($monitorResponse) {
            $mWork2 = [regex]::Match($monitorResponse, '(?s)WORK:(.*?)SUMMARY:')
            if ($mWork2.Success) { $work = $mWork2.Groups[1].Value.Trim() }
            $mSummary2 = [regex]::Match($monitorResponse, '(?s)SUMMARY:(.*)')
            if ($mSummary2.Success) { $summary = $mSummary2.Groups[1].Value.Trim() }
        }
        if ($work -or $summary) { Write-HahaLog "  Monitor LLM parsed successfully." }
        else { Write-HahaLog "  Monitor LLM also could not parse the output." }
    }
    return @{ work = $work; summary = $summary }
}

function Parse-ReviewerOutput {
    param([string]$Output, [string]$MonitorModel = '', [string]$MonitorProvider = '', [string]$MonitorAgent = '', [string]$OutputFile = '', [string]$SessionId = '')
    $decision = ''; $feedback = ''
    $mDecision = [regex]::Match($Output, '(?i)DECISION:\s*(SHIP|REVISE)')
    if ($mDecision.Success) { $decision = $mDecision.Groups[1].Value.ToUpper() }
    $mFeedback = [regex]::Match($Output, '(?s)FEEDBACK:\s*(.*)')
    if ($mFeedback.Success) { $feedback = $mFeedback.Groups[1].Value.Trim() }
    if ($decision -ne 'SHIP' -and $decision -ne 'REVISE') {
        Write-HahaLog "  Regex parsing failed for reviewer output, consulting Monitor LLM..."
        if ($MonitorAgent -eq 'goose' -and $OutputFile -and (Test-Path $OutputFile)) {
            $monitorPrompt = "Read the file at '$OutputFile' then extract the DECISION (SHIP or REVISE) and FEEDBACK from its content.`n`nOutput format:`nDECISION: SHIP or REVISE`nFEEDBACK: [the review feedback]"
        }
        else {
            $monitorPrompt = "Extract the DECISION (SHIP or REVISE) and FEEDBACK from the following raw agent output.`n`nOutput format:`nDECISION: SHIP or REVISE`nFEEDBACK: [the review feedback]`n`n---`n$Output"
        }
        $monitorResponse = Call-MonitorLlm -Prompt $monitorPrompt -MonitorModel $MonitorModel -MonitorProvider $MonitorProvider -MonitorAgent $MonitorAgent -SessionId $SessionId
        if ($monitorResponse) {
            $mDecision2 = [regex]::Match($monitorResponse, '(?i)DECISION:\s*(SHIP|REVISE)')
            if ($mDecision2.Success) { $decision = $mDecision2.Groups[1].Value.ToUpper() }
            $mFeedback2 = [regex]::Match($monitorResponse, '(?s)FEEDBACK:\s*(.*)')
            if ($mFeedback2.Success) { $feedback = $mFeedback2.Groups[1].Value.Trim() }
        }
        if ($decision -eq 'SHIP' -or $decision -eq 'REVISE') { Write-HahaLog "  Monitor LLM parsed successfully." }
        else { Write-HahaLog "  Monitor LLM also could not parse the output." }
    }
    return @{ decision = $decision; feedback = $feedback }
}

# =============================================================================
# =============================================================================
# DECISION PROVIDER LAYER (typed Decisions API around the generative reviewer)
# =============================================================================
# The Decisions APIs return typed judgments and probabilities, never the
# actionable written feedback Haha requires on REVISE. The generative reviewer
# therefore remains responsible for feedback, confirmation and fallback.
# The provider is invoked directly as a callable service on every review.

function Get-SessionConfigDict {
    param([string]$SessionId = 'default')
    $config = Get-Config -SessionId $SessionId
    if (-not $config) { return @{} }
    return JsonToDict $config
}

function Get-HahaDecisionSettings {
    param([string]$SessionId = 'default')
    $cfg = Get-SessionConfigDict -SessionId $SessionId
    if (-not $cfg -or $cfg.Count -eq 0) { $cfg = @{} }
    return Get-DecisionProviderSettings -Config $cfg
}

# --- HINTS -------------------------------------------------------------------

function Get-HahaHints {
    param([string]$SessionId = 'default')
    $file = Get-StateFile -SessionId $SessionId -FileName 'hints.json'
    if (-not (Test-Path $file)) { return @() }
    try {
        $obj = JsonToDict (Get-Content $file -Raw)
        $hints = $obj['hints']
        if ($null -eq $hints) { return @() }
        return @($hints)
    } catch { return @() }
}

function Add-HahaHint {
    param([string]$SessionId = 'default', [string]$Text = '', [string]$Type = 'guidance', [string]$Source = 'manual')
    if (-not $Text) { return $null }
    Ensure-StateDir -SessionId $SessionId
    $hints = @(Get-HahaHints -SessionId $SessionId)
    $hint = [ordered]@{
        id        = ('hint-' + [System.Guid]::NewGuid().ToString('N').Substring(0, 8))
        text      = $Text
        type      = (Coalesce $Type 'guidance')
        source    = (Coalesce $Source 'manual')
        createdAt = (Get-Date).ToString('o')
    }
    $hints += [PSCustomObject]$hint
    $payload = [ordered]@{ hints = @($hints) }
    $file = Get-StateFile -SessionId $SessionId -FileName 'hints.json'
    ($payload | ConvertTo-Json -Depth 10) | Set-Content -Path $file -Encoding UTF8
    return [PSCustomObject]$hint
}

function Get-HahaHintText {
    param([string]$SessionId = 'default')
    $hints = @(Get-HahaHints -SessionId $SessionId)
    if ($hints.Count -eq 0) { return '' }
    $lines = @()
    foreach ($hint in $hints) {
        $text = ''
        $type = 'guidance'
        if ($hint -is [System.Collections.IDictionary]) {
            $text = Coalesce $hint['text'] ''
            $type = Coalesce $hint['type'] 'guidance'
        }
        else {
            $text = Coalesce $hint.text ''
            $type = Coalesce $hint.type 'guidance'
        }
        if ($text) { $lines += "- [$type] $text" }
    }
    if ($lines.Count -eq 0) { return '' }
    return ($lines -join "`n")
}

# --- MONITOR CHECKPOINT ------------------------------------------------------

function Save-MonitorCheckpoint {
    param([string]$SessionId = 'default', [string]$Stage = 'work', [int]$Iteration = 1, [string]$Reason = '', [string]$Status = 'interrupted', [string]$HintText = '')
    Ensure-StateDir -SessionId $SessionId
    $obj = [ordered]@{
        stage     = $Stage
        iteration = $Iteration
        reason    = $Reason
        status    = $Status
        hintText  = $HintText
        createdAt = (Get-Date).ToString('o')
    }
    $file = Get-StateFile -SessionId $SessionId -FileName 'monitor-checkpoint.json'
    ($obj | ConvertTo-Json -Depth 10) | Set-Content -Path $file -Encoding UTF8
    return $obj
}

function Get-MonitorCheckpoint {
    param([string]$SessionId = 'default')
    $file = Get-StateFile -SessionId $SessionId -FileName 'monitor-checkpoint.json'
    if (-not (Test-Path $file)) { return $null }
    try { return JsonToDict (Get-Content $file -Raw) } catch { return $null }
}

function Clear-MonitorCheckpoint {
    param([string]$SessionId = 'default')
    $file = Get-StateFile -SessionId $SessionId -FileName 'monitor-checkpoint.json'
    if (Test-Path $file) { Remove-Item $file -Force }
}

# --- DECISION SERVICE METADATA ----------------------------------------------

function Save-DecisionServiceMetadata {
    param([string]$SessionId = 'default', $ProviderResult = $null, [int]$LatencyMs = 0)
    if ($null -eq $ProviderResult) { return }
    Ensure-StateDir -SessionId $SessionId
    $obj = [ordered]@{
        schemaVersion = 1
        latencyMs     = $LatencyMs
        result        = $ProviderResult
        recordedAt    = (Get-Date).ToString('o')
    }
    $file = Get-StateFile -SessionId $SessionId -FileName 'decision-service.json'
    ($obj | ConvertTo-Json -Depth 12) | Set-Content -Path $file -Encoding UTF8
    $historyFile = Get-StateFile -SessionId $SessionId -FileName 'decision-service-history.jsonl'
    Add-Content -Path $historyFile -Value ($obj | ConvertTo-Json -Depth 12 -Compress) -Encoding UTF8
}

function Get-DecisionServiceMetadata {
    param([string]$SessionId = 'default')
    $file = Get-StateFile -SessionId $SessionId -FileName 'decision-service.json'
    if (-not (Test-Path $file)) { return $null }
    try { return JsonToDict (Get-Content $file -Raw) } catch { return $null }
}

# --- MONITOR STAGE (wraps Work and Review; interrupt + hints) ----------------

function Invoke-HahaMonitorStage {
    param(
        [string]$SessionId = 'default',
        [string]$Stage = 'work',
        [int]$Iteration = 1,
        [string]$Task = '',
        [string]$Work = '',
        [string]$Summary = '',
        [string]$Feedback = '',
        [string]$Guidelines = '',
        [string[]]$PendingHints = @()
    )

    $result = [ordered]@{
        action      = 'continue'
        interrupted = $false
        reason      = ''
        hints       = @($PendingHints)
        hintText    = ''
        decision    = $null
    }

    # Hints are always injected when present.
    $sessionHintText = Get-HahaHintText -SessionId $SessionId
    if ($sessionHintText) { $result.hintText = $sessionHintText }

    $settings = Get-HahaDecisionSettings -SessionId $SessionId

    # The decision provider is a callable service - the monitor can invoke it
    # directly to check whether it should interrupt the current stage.
    if (-not $settings.supported -or -not $settings.provider -or -not $settings.model) {
        $result.reason = 'decision provider not configured'
        return $result
    }

    $evidence = New-DecisionEvidence -Task $Task -Work $Work -Summary $Summary -Feedback $Feedback -Guidelines $Guidelines -Stage 'monitor' -Iteration $Iteration -Hints $PendingHints
    $monitorStopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $normalized = Invoke-HahaDecisionProvider -Provider $settings.provider -Model $settings.model -Question (Get-HahaDecisionQuestion -Name 'monitor') -Options @(Get-HahaDecisionOptions -Name 'monitor') -Evidence $evidence -Settings $settings
    $monitorStopwatch.Stop()
    try { Save-DecisionServiceMetadata -SessionId $SessionId -ProviderResult $normalized -LatencyMs ([int]$monitorStopwatch.ElapsedMilliseconds) } catch { }
    $result.decision = $normalized

    $providerHints = @()
    if ($normalized['hints']) { $providerHints = @($normalized['hints']) }
    foreach ($hint in $providerHints) {
        Add-HahaHint -SessionId $SessionId -Text $hint -Type 'guidance' -Source 'decision-provider' | Out-Null
    }
    if ($providerHints.Count -gt 0) { $result.hintText = Get-HahaHintText -SessionId $SessionId }

    $verdict = Test-DecisionThresholds -Normalized $normalized -Settings $settings
    if ($verdict.accepted -and $verdict.decision -eq 'INTERRUPT') {
        $result.action = 'interrupt'
        $result.interrupted = $true
        if ($normalized['reason']) { $result.reason = $normalized['reason'] }
        else { $result.reason = 'decision provider requested an interrupt' }
        Save-MonitorCheckpoint -SessionId $SessionId -Stage $Stage -Iteration $Iteration -Reason $result.reason -Status 'interrupted' -HintText $result.hintText | Out-Null
    }
    else {
        $result.reason = $verdict.reason
        if ($result.hintText) {
            Save-MonitorCheckpoint -SessionId $SessionId -Stage $Stage -Iteration $Iteration -Reason $result.reason -Status 'active' -HintText $result.hintText | Out-Null
        }
    }
    return $result
}

# --- GENERATIVE REVIEW (unchanged reviewer behaviour) ---

function Invoke-GenerativeHahaReview {
    param(
        [string]$Task, [string]$Work, [string]$Summary, [int]$Iteration, [string]$SessionId,
        [string]$ReviewerModel, [string]$ReviewerProvider, [string]$ReviewerAgent,
        [string]$ReviewGuidelines, [string]$MonitorModel = '', [string]$MonitorProvider = '', [string]$MonitorAgent = '',
        [bool]$IsExisting = $false, [string]$Hints = '', [string]$ForcedDecision = ''
    )

    $reviewerOutput = Call-ReviewerLlm -Task $Task -Work $Work -Summary $Summary -Iteration $Iteration -SessionId $SessionId -ReviewerModel $ReviewerModel -ReviewerProvider $ReviewerProvider -ReviewerAgent $ReviewerAgent -ReviewGuidelines $ReviewGuidelines -IsExisting $IsExisting -Hints $Hints -ForcedDecision $ForcedDecision

    $failed = ($reviewerOutput -like 'RATE_LIMIT_EXCEEDED*' -or (-not $reviewerOutput))
    $reviewOutFile = Get-StateFile -SessionId $SessionId -FileName 'review.out'
    if (-not $failed) { $reviewerOutput | Out-File -FilePath $reviewOutFile -Encoding UTF8 }

    $decision = ''
    $feedback = ''
    if (-not $failed) {
        $parsed = Parse-ReviewerOutput -Output $reviewerOutput -OutputFile $reviewOutFile -MonitorModel $MonitorModel -MonitorProvider $MonitorProvider -MonitorAgent $MonitorAgent -SessionId $SessionId
        $decision = $parsed.decision
        $feedback = $parsed.feedback
    }

    return [ordered]@{
        decision = $decision
        feedback = $feedback
        raw      = $reviewerOutput
        failed   = $failed
    }
}

# --- REVIEW ORCHESTRATION (decision provider AROUND the reviewer) ------------

function Invoke-HahaReview {
    param(
        [string]$Task, [string]$Work, [string]$Summary, [string]$Feedback,
        [int]$Iteration, [string]$SessionId,
        [string]$ReviewerModel, [string]$ReviewerProvider, [string]$ReviewerAgent,
        [string]$ReviewGuidelines, [string]$MonitorModel = '', [string]$MonitorProvider = '', [string]$MonitorAgent = '',
        [bool]$IsExisting = $false, [string]$Hints = '', [string]$ReportedTests = ''
    )

    $reviewParams = @{
        Task            = $Task
        Work            = $Work
        Summary         = $Summary
        Iteration       = $Iteration
        SessionId       = $SessionId
        ReviewerModel   = $ReviewerModel
        ReviewerProvider = $ReviewerProvider
        ReviewerAgent   = $ReviewerAgent
        ReviewGuidelines = $ReviewGuidelines
        MonitorModel    = $MonitorModel
        MonitorProvider = $MonitorProvider
        MonitorAgent    = $MonitorAgent
        IsExisting      = $IsExisting
        Hints           = $Hints
    }

    $gen = Invoke-GenerativeHahaReview @reviewParams
    return [ordered]@{
        decision       = $gen.decision
        feedback       = $gen.feedback
        raw            = $gen.raw
        failed         = $gen.failed
        providerResult = $null
        agreement      = $null
        blocked        = $false
        fallbackReason = $null
    }
}

# ADAPTIVE PROFILE SWITCHING
# =============================================================================
# Adaptive switching now operates on the dynamic harness catalog.
# Orders are expressed as tier sequences (tier = capability/cost class of a model).
$script:AdaptiveOrders = @{
    'quality'  = @{ resource = @('ultra','pro','lite'); quality = @('lite','pro','ultra'); start = 'ultra' }
    'price'    = @{ resource = @('ultra','pro','lite'); quality = @('lite','pro','ultra'); start = 'lite' }
    'balanced' = @{ resource = @('pro','lite'); quality = @('lite','pro','ultra'); start = 'pro' }
}

function Test-ResourceTrigger {
    param([string]$WorkerOutput, [string]$ReviewerOutput, [string]$Feedback)
    $regex = '(?i)(rate_limit|rate limit|429|quota_exceeded|quota exceeded|resource_exhausted|resource exhausted|too many requests|overloaded|throttled|out of memory|insufficient (quota|resources))'
    return ($WorkerOutput -and $WorkerOutput -match $regex) -or
           ($ReviewerOutput -and $ReviewerOutput -match $regex) -or
           ($Feedback -and $Feedback -match '(?i)(resource|memory|cpu|quota|limit)')
}

function Test-QualityTrigger {
    param([string]$WorkerOutput, [string]$ReviewerOutput, [string]$Feedback)
    foreach ($text in @($WorkerOutput, $ReviewerOutput, $Feedback)) {
        if (-not $text) { continue }
        if ($text -match '(?i)(low quality|poor quality|nonsensical|incoherent|garbled|repetitive|repeating itself|lorem ipsum|placeholder)') {
            return $true
        }
        $words = [regex]::Matches($text, '\b\w{8,}\b') | ForEach-Object { $_.Value.ToLower() }
        $counts = @{}
        foreach ($w in $words) { $counts[$w] = [int]$counts[$w] + 1 }
        foreach ($k in $counts.Keys) { if ($counts[$k] -ge 6) { return $true } }
    }
    return $false
}

function Get-AdaptiveProfileSwitch {
    param([string]$Strategy, [string]$Trigger, [string]$CurrentProfile)
    if (-not $script:AdaptiveOrders.ContainsKey($Strategy)) { return $null }
    $order = $script:AdaptiveOrders[$Strategy][$Trigger]
    if (-not $order) { return $null }

    # The current profile is a harness spec ("harness|tier")
    if (-not ($CurrentProfile -and $CurrentProfile -match '\|')) { return $null }
    $parts = $CurrentProfile -split '\|'
    $harness = $parts[0].Trim()
    $tier = if ($parts.Count -gt 1 -and $parts[1].Trim()) { $parts[1].Trim().ToLower() } else { 'ultra' }
    $resolvedHarness = Resolve-HarnessName -Harness $harness
    if (-not $resolvedHarness) { return $null }
    $harness = $resolvedHarness

    # Restrict the strategy ladder to the tiers this harness actually exposes
    # so a 3-tier family can still step down (or up) instead of stalling on a
    # tier it does not have.
    $available = @(Get-HarnessTiers -Harness $harness)
    $effective = @($order | Where-Object { $available -contains $_ })
    if ($effective.Count -eq 0) { return $null }

    $idx = [Array]::IndexOf($effective, $tier)
    if ($idx -eq -1) {
        # The current tier is not part of this family: start at the top of the
        # ladder the family does expose.
        $nextTier = $effective[0]
    }
    elseif ($idx -eq ($effective.Count - 1)) {
        # Already at the end of the ladder: stay where we are.
        return $null
    }
    else {
        $nextTier = $effective[$idx + 1]
    }
    if (-not (Get-HarnessModelByTier -Harness $harness -Tier $nextTier)) { return $null }
    return "$harness|$nextTier"
}

function Get-ProfileState {
    <#
    .SYNOPSIS
        Builds the worker/reviewer/monitor state hashtable for a session from its
        persisted config. Used by Switch-AdaptiveProfile to report the active
        models back to the caller.
    #>
    param([string]$SessionId)
    $config = JsonToDict (Get-Config -SessionId $SessionId)
    return @{
        workerModel      = Coalesce $config['workerModel'] ''
        workerProvider   = Coalesce $config['workerProvider'] ''
        workerAgent      = Coalesce $config['workerAgent'] 'goose'
        reviewerModel    = Coalesce $config['reviewerModel'] ''
        reviewerProvider = Coalesce $config['reviewerProvider'] ''
        reviewerAgent    = Coalesce $config['reviewerAgent'] 'goose'
        monitorModel     = Coalesce $config['monitorModel'] ''
        monitorProvider  = Coalesce $config['monitorProvider'] ''
        monitorAgent     = Coalesce $config['monitorAgent'] 'goose'
        maxIterations    = [int](Coalesce $config['maxIterations'] 10)
        initialBackoff   = [int](Coalesce $config['initialBackoff'] 5)
        throttleDelay    = [int](Coalesce $config['throttleDelay'] 0)
        maxRetries       = [int](Coalesce $config['maxRetries'] 3)
    }
}

function Switch-AdaptiveProfile {
    param([string]$SessionId, [string]$NewProfile, [string]$OldProfile = '')
    Write-HahaLog "[ADAPTIVE] Switching profile from '$OldProfile' to '$NewProfile'"
    if ($NewProfile -and $NewProfile -match '\|') {
        # Dynamic harness profile: resolve models straight from the catalog
        $spec = Resolve-ProfileSpec -ProfileValue $NewProfile
        if (-not $spec) {
            Write-HahaLog "[ERROR] Unknown harness profile: $NewProfile"
            # Report the unchanged state so callers never dereference a null result.
            return (Get-ProfileState -SessionId $SessionId)
        }
        $existing = JsonToDict (Get-Config -SessionId $SessionId)
        $maxIterations = if ($existing -and $existing['maxIterations']) { [int]$existing['maxIterations'] }
                         elseif ($script:MaxIterations) { [int]$script:MaxIterations } else { 30 }
        $initialBackoff = if ($existing -and $existing['initialBackoff']) { [int]$existing['initialBackoff'] }
                          elseif ($script:InitialBackoff) { [int]$script:InitialBackoff } else { 5 }
        $throttleDelay = if ($existing -and $null -ne $existing['throttleDelay']) { [int]$existing['throttleDelay'] }
                         elseif ($null -ne $script:ThrottleDelay) { [int]$script:ThrottleDelay } else { 0 }
        $maxRetries = if ($existing -and $existing['maxRetries']) { [int]$existing['maxRetries'] }
                      elseif ($script:MaxRetries) { [int]$script:MaxRetries } else { 3 }
        Set-Config -SessionId $SessionId `
            -WorkerModel $spec.WorkerModel -WorkerProvider $spec.WorkerProvider `
            -ReviewerModel $spec.ReviewerModel -ReviewerProvider $spec.ReviewerProvider `
            -MonitorModel $spec.MonitorModel -MonitorProvider $spec.MonitorProvider `
            -MaxIterations $maxIterations -CrossModelEnforced $true `
            -WorkerAgent $spec.Agent -ReviewerAgent $spec.Agent -MonitorAgent $spec.Agent `
            -WorkGuidelines $script:WorkGuidelines -ReviewGuidelines $script:ReviewGuidelines `
            -InitialBackoff $initialBackoff -ThrottleDelay $throttleDelay -MaxRetries $maxRetries
    }
    else {
        Write-HahaLog "[ERROR] Unknown harness profile: $NewProfile (expected <harness>|<tier>)"
        return (Get-ProfileState -SessionId $SessionId)
    }

    return (Get-ProfileState -SessionId $SessionId)
}

# =============================================================================
# CLI ORCHESTRATION MODE
# =============================================================================
function Run-Cli {
    $cliArgs = $script:ScriptArgs
    if ($cliArgs -contains '-h' -or $cliArgs -contains '--help') {
        Write-Host "Haha.ps1 - PowerShell Implementation"
        Write-Host "Usage: .\Haha.ps1 [options] `"task description`" or .\Haha.ps1 [options] path/to/task.md"
        Write-Host ""
        Write-Host "Modes:"
        Write-Host "  MCP Server  : .\Haha.ps1 [--stdio | --http | --streamable-http] [--port PORT]"
        Write-Host "  CLI Mode    : .\Haha.ps1 [options] `"task description`" [--profile nvidia/goose|pro]"
        Write-Host ""
        Write-Host "Options:"
        Write-Host "  --profile PROFILE            Profile: harness (anthropic/claude-code, openai/codex, google/antigravity, microsoft/copilot, opencode/opencode) or provider/agent/family (e.g. bifrost/goose/enterprise-open, nvidia/codewhale/professional-open), optionally |tier (ultra, pro, lite)"
        Write-Host "  --worker-model MODEL         Worker model (default: `$env:HAHA_WORKER_MODEL)"
        Write-Host "  --worker-provider PROVIDER   Worker provider (default: `$env:HAHA_WORKER_PROVIDER)"
        Write-Host "  --worker-agent AGENT         Worker agent (default: `$env:HAHA_WORKER_AGENT)"
        Write-Host "  --reviewer-model MODEL       Reviewer model (default: `$env:HAHA_REVIEWER_MODEL)"
        Write-Host "  --reviewer-provider PROVIDER Reviewer provider (default: `$env:HAHA_REVIEWER_PROVIDER)"
        Write-Host "  --reviewer-agent AGENT       Reviewer agent (default: `$env:HAHA_REVIEWER_AGENT)"
        Write-Host "  --monitor-model MODEL        Monitor model (default: `$env:HAHA_MONITOR_MODEL)"
        Write-Host "  --monitor-provider PROVIDER  Monitor provider (default: `$env:HAHA_MONITOR_PROVIDER)"
        Write-Host "  --monitor-agent AGENT        Monitor agent (default: `$env:HAHA_MONITOR_AGENT)"
        Write-Host "  --decision-provider NAME     Decision provider: openai, azure-openai, gemini, microsoft-copilot, nvidia or microsoft-foundry"
        Write-Host "  --decision-model MODEL       Decision model or deployment name"
        Write-Host "  --decision-ship-min-probability N     SHIP probability threshold (default: 0.95)"
        Write-Host "  --decision-revise-min-probability N   REVISE probability threshold (default: 0.80)"
        Write-Host "  --decision-timeout SECONDS   Decision provider timeout (default: 30)"
        Write-Host "  --max-iterations N           Max iterations, -1 for infinite (default: `$env:HAHA_MAX_ITERATIONS)"
        Write-Host "  -i                           Interactive mode (default: autonomous). When absent, the loop auto-resolves blockers."
        Write-Host "  --max-autonomous-retries N   Max auto-resolution attempts in autonomous mode (default: 3)"
        Write-Host "  --work-guidelines FILE       Work guidelines/recipe file"
        Write-Host "  --review-guidelines FILE     Review guidelines/recipe file"
        Write-Host "  --session-id ID              Session ID (default: auto-generated)"
        Write-Host "  --max-retries N              Max retry attempts for rate limits"
        Write-Host "  --initial-backoff N          Initial backoff seconds for retries"
        Write-Host "  --throttle-delay N           Delay between requests in seconds"
        Write-Host "  --enable-adaptive            Enable adaptive profile switching"
        Write-Host "  --adaptive-strategy STRATEGY Adaptive strategy: quality, price, or balanced (default: balanced)"
        Write-Host "  --workspace DIR              Workspace directory (default: current working directory)"
        Write-Host "  -h, --help                   Show this help message"
        exit 0
    }

    $workerModel = $script:WorkerModel
    $workerProvider = $script:WorkerProvider
    $workerAgent = $script:WorkerAgent
    $reviewerModel = $script:ReviewerModel
    $reviewerProvider = $script:ReviewerProvider
    $reviewerAgent = $script:ReviewerAgent
    $maxIterations = $script:MaxIterations
    $workGuidelines = $script:WorkGuidelines
    $reviewGuidelines = $script:ReviewGuidelines
    $monitorModel = $script:MonitorModel
    $monitorProvider = $script:MonitorProvider
    $monitorAgent = $script:MonitorAgent
    $decisionServiceProvider = $script:DecisionServiceProvider
    $decisionServiceModel = $script:DecisionServiceModel
    $decisionShipMinProbability = $script:DecisionShipMinProbability
    $decisionReviseMinProbability = $script:DecisionReviseMinProbability
    $decisionTimeoutSeconds = $script:DecisionTimeoutSeconds
    $maxRetries = $script:MaxRetries
    $initialBackoff = $script:InitialBackoff
    $throttleDelay = $script:ThrottleDelay
    $executionMode = 'autonomous'
    $maxAutonomousRetries = 3
    $interactiveMode = $false
    $enableAdaptive = $false
    $adaptiveStrategy = 'balanced'
    $cliMaxIterationsSet = $false
    $cliAgentSet = $false
    $currentProfile = Coalesce $script:CurrentProfile ''
    $cliProfile = ''
    $workspace = $script:Workspace

    $positionalArgs = @()
    for ($i = 0; $i -lt $cliArgs.Count; $i++) {
        switch ($cliArgs[$i]) {
            '--worker-model'      { $workerModel = $cliArgs[$i+1]; $i++ }
            '--worker-provider'   { $workerProvider = $cliArgs[$i+1]; $i++ }
            '--worker-agent'      { $workerAgent = $cliArgs[$i+1]; $cliAgentSet = $true; $i++ }
            '--reviewer-model'    { $reviewerModel = $cliArgs[$i+1]; $i++ }
            '--reviewer-provider' { $reviewerProvider = $cliArgs[$i+1]; $i++ }
            '--reviewer-agent'    { $reviewerAgent = $cliArgs[$i+1]; $cliAgentSet = $true; $i++ }
            '--decision-provider' { $decisionServiceProvider = $cliArgs[$i+1]; $i++ }
            '--decision-model'    { $decisionServiceModel = $cliArgs[$i+1]; $i++ }
            '--decision-ship-min-probability' { $decisionShipMinProbability = $cliArgs[$i+1]; $i++ }
            '--decision-revise-min-probability' { $decisionReviseMinProbability = $cliArgs[$i+1]; $i++ }
            '--decision-timeout'  { $decisionTimeoutSeconds = $cliArgs[$i+1]; $i++ }
            '--max-iterations'    { $maxIterations = [int]$cliArgs[$i+1]; $cliMaxIterationsSet = $true; $i++ }
            '--work-guidelines'   { $workGuidelines = $cliArgs[$i+1]; $i++ }
            '--review-guidelines' { $reviewGuidelines = $cliArgs[$i+1]; $i++ }
            '--session-id'        { $script:CLISessionId = $cliArgs[$i+1]; $i++ }
            '--monitor-model'     { $monitorModel = $cliArgs[$i+1]; $i++ }
            '--monitor-provider'  { $monitorProvider = $cliArgs[$i+1]; $i++ }
            '--monitor-agent'     { $monitorAgent = $cliArgs[$i+1]; $cliAgentSet = $true; $i++ }
            '--max-retries'       { $maxRetries = [int]$cliArgs[$i+1]; $i++ }
            '--initial-backoff'   { $initialBackoff = [int]$cliArgs[$i+1]; $i++ }
            '--throttle-delay'    { $throttleDelay = [int]$cliArgs[$i+1]; $i++ }
            '--enable-adaptive'   { $enableAdaptive = $true }
            '--adaptive-strategy' { $adaptiveStrategy = $cliArgs[$i+1]; $i++ }
            '-i'                  { $interactiveMode = $true; $executionMode = 'interactive' }
            '--max-autonomous-retries' { $maxAutonomousRetries = [int]$cliArgs[$i+1]; $i++ }
            '--profile'           { $cliProfile = $cliArgs[$i+1]; $i++ }
            '--workspace'         { $workspace = $cliArgs[$i+1]; $i++ }
            default               { $positionalArgs += $cliArgs[$i] }
        }
    }

    if ($workspace) {
        $resolvedWs = Resolve-Path -Path $workspace -ErrorAction SilentlyContinue
        $script:Workspace = if ($resolvedWs) { $resolvedWs.Path } else { $workspace }
        $script:HahaStateBase = Join-Path $script:Workspace '.haha'
    }

    $taskInput = if ($positionalArgs.Count -gt 0) { $positionalArgs[-1] } else { '' }
    $taskFilePath = $null
    if ($taskInput) {
        if (Test-Path $taskInput -PathType Leaf) { $taskFilePath = $taskInput }
        elseif (Test-Path (Join-Path $script:Workspace $taskInput) -PathType Leaf) { $taskFilePath = (Join-Path $script:Workspace $taskInput) }
    }
    $task = if ($taskFilePath) { Get-Content $taskFilePath -Raw } else { $taskInput }
    if (-not $task) {
        Write-Host "Error: No task provided" -ForegroundColor Red
        exit 1
    }

    $script:MaxRetries = $maxRetries
    $script:InitialBackoff = $initialBackoff
    $script:ThrottleDelay = $throttleDelay

    if ($enableAdaptive) {
        if (-not $script:AdaptiveOrders.ContainsKey($adaptiveStrategy)) {
            $adaptiveStrategy = 'balanced'
        }
        if (-not $currentProfile) {
            # Start from the dynamic harness catalog using the strategy's start tier
            $startHarness = Get-HarnessForAgent -Agent $workerAgent
            if (-not $startHarness) { $startHarness = 'nvidia/goose' }
            $startTier = $script:AdaptiveOrders[$adaptiveStrategy]['start']
            $currentProfile = "$startHarness|$startTier"
        }
        $adaptiveSpec = Resolve-ProfileSpec -ProfileValue $currentProfile
        if ($adaptiveSpec) {
            if (-not $workerModel)       { $workerModel = $adaptiveSpec.WorkerModel }
            if (-not $workerProvider)    { $workerProvider = $adaptiveSpec.WorkerProvider }
            if (-not $cliAgentSet)       { $workerAgent = $adaptiveSpec.Agent }
            if (-not $reviewerModel)     { $reviewerModel = $adaptiveSpec.ReviewerModel }
            if (-not $reviewerProvider)  { $reviewerProvider = $adaptiveSpec.ReviewerProvider }
            if (-not $cliAgentSet)       { $reviewerAgent = $adaptiveSpec.Agent }
            if (-not $monitorModel)      { $monitorModel = $adaptiveSpec.MonitorModel }
            if (-not $monitorProvider)   { $monitorProvider = $adaptiveSpec.MonitorProvider }
            if (-not $cliAgentSet)       { $monitorAgent = $adaptiveSpec.Agent }
        }
        else {
            Write-Host "[ERROR] Unknown harness profile: $currentProfile (expected <harness>|<tier>)" -ForegroundColor Red
            exit 1
        }
    }
    if ($cliProfile) {
        # Dynamic harness profile (harness or harness|tier)
        $cliSpec = Resolve-ProfileSpec -ProfileValue $cliProfile
        if ($cliSpec) {
            if (-not $workerModel)       { $workerModel = $cliSpec.WorkerModel }
            if (-not $workerProvider)    { $workerProvider = $cliSpec.WorkerProvider }
            if (-not $cliAgentSet)       { $workerAgent = $cliSpec.Agent }
            if (-not $reviewerModel)     { $reviewerModel = $cliSpec.ReviewerModel }
            if (-not $reviewerProvider)  { $reviewerProvider = $cliSpec.ReviewerProvider }
            if (-not $cliAgentSet)       { $reviewerAgent = $cliSpec.Agent }
            if (-not $monitorModel)      { $monitorModel = $cliSpec.MonitorModel }
            if (-not $monitorProvider)   { $monitorProvider = $cliSpec.MonitorProvider }
            if (-not $cliAgentSet)       { $monitorAgent = $cliSpec.Agent }
            if (-not $cliMaxIterationsSet) { $maxIterations = 30 }
            $currentProfile = $cliSpec.Spec
            Write-Host "[PROFILE] Loaded dynamic harness profile: $($cliSpec.Spec) (model: $($cliSpec.WorkerModel), provider: $($cliSpec.WorkerProvider))" -ForegroundColor Cyan
        }
        else {
            Write-Host "[ERROR] Unknown harness profile: $cliProfile (expected <harness>|<tier>; available: $(($script:HarnessModelCatalog.Keys | Sort-Object) -join ', '))" -ForegroundColor Red
            exit 1
        }
    }
    if (-not $workerModel -or -not $workerProvider -or -not $reviewerModel -or -not $reviewerProvider) {
        if ([Console]::IsInputRedirected -or (-not [Environment]::UserInteractive)) {
            [Console]::Error.WriteLine("[ERROR] Missing required worker/reviewer model or provider in non-interactive mode. Use --profile <harness|harness|tier> or pass --worker-model, --worker-provider, --reviewer-model, --reviewer-provider.")
            exit 1
        }
    }
    if (-not $workerModel)      { Write-Host -NoNewline "Worker model: "; $workerModel = Read-Host; if (-not $workerModel) { exit 1 } }
    if (-not $workerProvider)   { Write-Host -NoNewline "Worker provider (anthropic, openai, google, microsoft, opencode, openrouter, nvidia, bifrost, groq): "; $workerProvider = Read-Host; if (-not $workerProvider) { exit 1 } }
    if (-not $workerAgent)      { Write-Host -NoNewline "Worker agent (goose/claude/openai/gemini/copilot): "; $workerAgent = Read-Host; if (-not $workerAgent) { exit 1 } }
    if (-not $reviewerModel)    { Write-Host -NoNewline "Reviewer model (different from worker): "; $reviewerModel = Read-Host; if (-not $reviewerModel) { exit 1 } }
    if (-not $reviewerProvider) { Write-Host -NoNewline "Reviewer provider (anthropic, openai, google, microsoft, opencode, openrouter, nvidia, bifrost, groq): "; $reviewerProvider = Read-Host; if (-not $reviewerProvider) { exit 1 } }
    if (-not $reviewerAgent)    { Write-Host -NoNewline "Reviewer agent (goose/claude/openai/gemini/copilot): "; $reviewerAgent = Read-Host; if (-not $reviewerAgent) { exit 1 } }

    if ($workerModel -eq $reviewerModel -and $workerProvider -eq $reviewerProvider) {
        if ([Console]::IsInputRedirected -or (-not [Environment]::UserInteractive)) {
            [Console]::Error.WriteLine("[ERROR] Worker and reviewer cannot be the same model/provider in non-interactive mode.")
            exit 1
        }
        Write-Host "Warning: Worker and reviewer are the same model/provider." -ForegroundColor Yellow
        Write-Host -NoNewline "Continue? [y/N]: "
        $confirm = Read-Host
        if ($confirm -ne 'y' -and $confirm -ne 'Y') { exit 1 }
    }

    $sessionId = Coalesce $script:CLISessionId "Haha-$(Get-Date -Format 'yyyyMMddHHmmss')"
    Write-Host "Session: $sessionId"
    Write-Host "Task: $task"
    Write-Host "Worker: $workerModel ($workerProvider) via $workerAgent"
    Write-Host "Reviewer: $reviewerModel ($reviewerProvider) via $reviewerAgent"
    if ($monitorModel) {
        Write-Host "Monitor: $monitorModel ($monitorProvider) via $monitorAgent"
    }
    if ($maxIterations -eq -1) { Write-Host "Max Iterations: unlimited" } else { Write-Host "Max Iterations: $maxIterations" }
    Write-Host ""

    Set-Task -SessionId $sessionId -Task $task
    Set-Config -SessionId $sessionId -WorkerModel $workerModel -WorkerProvider $workerProvider -ReviewerModel $reviewerModel -ReviewerProvider $reviewerProvider -MaxIterations $maxIterations -CrossModelEnforced $true -WorkerAgent $workerAgent -ReviewerAgent $reviewerAgent -WorkGuidelines $workGuidelines -ReviewGuidelines $reviewGuidelines -MonitorModel $monitorModel -MonitorProvider $monitorProvider -MonitorAgent $monitorAgent -InitialBackoff $initialBackoff -ThrottleDelay $throttleDelay -MaxRetries $maxRetries -DecisionServiceProvider $decisionServiceProvider -DecisionServiceModel $decisionServiceModel -DecisionShipMinProbability $decisionShipMinProbability -DecisionReviseMinProbability $decisionReviseMinProbability -DecisionTimeoutSeconds $decisionTimeoutSeconds

    $feedback = ''
    $maxIter = if ($maxIterations -eq -1) { [int]::MaxValue } else { $maxIterations }

    # --- Resume support: detect an interrupted checkpoint and continue from it ---
    $resumeFromStage = ''
    $resumeFromIteration = 1
    $checkpoint = Get-MonitorCheckpoint -SessionId $sessionId
    if ($checkpoint -and $checkpoint['status'] -eq 'interrupted') {
        $resumeFromStage = $checkpoint['stage']
        $resumeFromIteration = [int]$checkpoint['iteration']
        Write-Host "[RESUME] Resuming session $sessionId at stage $resumeFromStage, iteration $resumeFromIteration" -ForegroundColor Cyan
        Write-Host "[RESUME] Reason: $($checkpoint['reason'])" -ForegroundColor Cyan
        if ($checkpoint['hintText']) { Write-Host "[RESUME] Pending hints: $($checkpoint['hintText'])" -ForegroundColor Cyan }
        # Clear the interrupted status so we start fresh
        Clear-MonitorCheckpoint -SessionId $sessionId
    }

    for ($i = 1; $i -le $maxIter; $i++) {
        # Skip iterations before the resume point
        if ($i -lt $resumeFromIteration) { continue }
        $iteration = $i
        Write-Host "======================================================================"
        Write-Host "  Iteration $iteration / $maxIterations"
        Write-Host "======================================================================"

        Write-Host ">> WORK PHASE"
        Write-Host "Worker: $workerModel ($workerProvider) via $workerAgent"

        # --- MONITOR STAGE (wraps Work and Review; can interrupt and inject hints) ---
        $monitorWork = Invoke-HahaMonitorStage -SessionId $sessionId -Stage 'work' -Iteration $iteration -Task $task -Feedback $feedback -Guidelines $workGuidelines
        if ($monitorWork.interrupted) {
            if (-not $interactiveMode) {
                $resolved = $false
                for ($attempt = 1; $attempt -le $maxAutonomousRetries; $attempt++) {
                    Write-Host "[AUTONOMOUS] Attempt $attempt/$maxAutonomousRetries to resolve WORK-stage interrupt: $($monitorWork.reason)" -ForegroundColor Cyan
                    # Try adaptive tier switch first
                    if ($enableAdaptive) {
                        $newProfile = Get-AdaptiveProfileSwitch -Strategy $adaptiveStrategy -Trigger 'resource' -CurrentProfile $currentProfile
                        if ($newProfile -and $newProfile -ne $currentProfile) {
                            $sw = Switch-AdaptiveProfile -SessionId $sessionId -NewProfile $newProfile -OldProfile $currentProfile
                            $currentProfile = $newProfile
                            $workerModel = $sw.workerModel; $workerProvider = $sw.workerProvider; $workerAgent = $sw.workerAgent
                            $reviewerModel = $sw.reviewerModel; $reviewerProvider = $sw.reviewerProvider; $reviewerAgent = $sw.reviewerAgent
                            $monitorModel = $sw.monitorModel; $monitorProvider = $sw.monitorProvider; $monitorAgent = $sw.monitorAgent
                            $maxIterations = $sw.maxIterations; $initialBackoff = $sw.initialBackoff; $throttleDelay = $sw.throttleDelay; $maxRetries = $sw.maxRetries
                            $maxIter = if ($maxIterations -eq -1) { [int]::MaxValue } else { $maxIterations }
                            Write-Host "[AUTONOMOUS] Switched to profile $currentProfile" -ForegroundColor Cyan
                            $resolved = $true
                            break
                        }
                    }
                    # Inject a hint to proceed
                    Add-HahaHint -SessionId $sessionId -Text "Proceed with the work despite the previous interrupt. Use the hints and context from the session to continue." -Type 'guidance' -Source 'autonomous-resolver' | Out-Null
                    $monitorWork = Invoke-HahaMonitorStage -SessionId $sessionId -Stage 'work' -Iteration $iteration -Task $task -Feedback $feedback -Guidelines $workGuidelines
                    if (-not $monitorWork.interrupted) { $resolved = $true; break }
                }
                if (-not $resolved) {
                    Write-Host "[AUTONOMOUS] Failed to resolve WORK-stage interrupt after $maxAutonomousRetries attempts. Blocking." -ForegroundColor Red
                    Block-Iteration -SessionId $sessionId -Reason "AUTONOMOUS: Unresolved WORK-stage interrupt after $maxAutonomousRetries attempts"
                    exit 1
                }
                # Re-check monitor after resolution attempt
                $monitorWork = Invoke-HahaMonitorStage -SessionId $sessionId -Stage 'work' -Iteration $iteration -Task $task -Feedback $feedback -Guidelines $workGuidelines
                if ($monitorWork.interrupted) {
                    Write-Host ">> INTERRUPTED at the WORK stage - the decision provider requested an interrupt." -ForegroundColor Yellow
                    Write-Host "Reason: $($monitorWork.reason)"
                    if ($monitorWork.hintText) { Write-Host "Hints:"; Write-Host $monitorWork.hintText }
                    Write-Host "Session: $sessionId (re-run with the same session id to resume from where you stopped)"
                    exit 2
                }
            } else {
                Write-Host ""
                Write-Host ">> INTERRUPTED at the WORK stage - the decision provider requested an interrupt." -ForegroundColor Yellow
                Write-Host "Reason: $($monitorWork.reason)"
                if ($monitorWork.hintText) { Write-Host "Hints:"; Write-Host $monitorWork.hintText }
                Write-Host "Session: $sessionId (re-run with the same session id to resume from where you stopped)"
                exit 2
            }
        }

        $workerOutput = Call-WorkerLlm -Task $task -Feedback $feedback -Iteration $iteration -SessionId $sessionId -WorkerModel $workerModel -WorkerProvider $workerProvider -WorkerAgent $workerAgent -WorkGuidelines $workGuidelines -IsExisting (($script:CLISessionId -ne '') -or ($iteration -gt 1)) -Hints $monitorWork.hintText

        if ($workerOutput -like 'RATE_LIMIT_EXCEEDED*' -or (-not $workerOutput)) {
            $rateLimitResolved = $false
            if (-not $interactiveMode) {
                for ($attempt = 1; $attempt -le $maxAutonomousRetries; $attempt++) {
                    Write-Host "[AUTONOMOUS] Attempt $attempt/$maxAutonomousRetries to resolve WORK rate limit" -ForegroundColor Cyan
                    if ($enableAdaptive) {
                        $newProfile = Get-AdaptiveProfileSwitch -Strategy $adaptiveStrategy -Trigger 'resource' -CurrentProfile $currentProfile
                        if ($newProfile -and $newProfile -ne $currentProfile) {
                            $sw = Switch-AdaptiveProfile -SessionId $sessionId -NewProfile $newProfile -OldProfile $currentProfile
                            $currentProfile = $newProfile
                            $workerModel = $sw.workerModel; $workerProvider = $sw.workerProvider; $workerAgent = $sw.workerAgent
                            $reviewerModel = $sw.reviewerModel; $reviewerProvider = $sw.reviewerProvider; $reviewerAgent = $sw.reviewerAgent
                            $monitorModel = $sw.monitorModel; $monitorProvider = $sw.monitorProvider; $monitorAgent = $sw.monitorAgent
                            $maxIterations = $sw.maxIterations; $initialBackoff = $sw.initialBackoff; $throttleDelay = $sw.throttleDelay; $maxRetries = $sw.maxRetries
                            $maxIter = if ($maxIterations -eq -1) { [int]::MaxValue } else { $maxIterations }
                            Write-Host "[AUTONOMOUS] Switched to profile $currentProfile" -ForegroundColor Cyan
                        }
                    }
                    # Inject a hint to retry
                    Add-HahaHint -SessionId $sessionId -Text "Retry the work after a rate limit. Use a different model or tier if available." -Type 'guidance' -Source 'autonomous-resolver' | Out-Null
                    Start-Sleep -Seconds $initialBackoff
                    $workerOutput = Call-WorkerLlm -Task $task -Feedback $feedback -Iteration $iteration -SessionId $sessionId -WorkerModel $workerModel -WorkerProvider $workerProvider -WorkerAgent $workerAgent -WorkGuidelines $workGuidelines -IsExisting (($script:CLISessionId -ne '') -or ($iteration -gt 1))
                    if (-not ($workerOutput -like 'RATE_LIMIT_EXCEEDED*') -and $workerOutput) { $rateLimitResolved = $true; break }
                }
            } elseif ($enableAdaptive) {
                $newProfile = Get-AdaptiveProfileSwitch -Strategy $adaptiveStrategy -Trigger 'resource' -CurrentProfile $currentProfile
                if ($newProfile -and $newProfile -ne $currentProfile) {
                    $sw = Switch-AdaptiveProfile -SessionId $sessionId -NewProfile $newProfile -OldProfile $currentProfile
                    $currentProfile = $newProfile
                    $workerModel = $sw.workerModel; $workerProvider = $sw.workerProvider; $workerAgent = $sw.workerAgent
                    $reviewerModel = $sw.reviewerModel; $reviewerProvider = $sw.reviewerProvider; $reviewerAgent = $sw.reviewerAgent
                    $monitorModel = $sw.monitorModel; $monitorProvider = $sw.monitorProvider; $monitorAgent = $sw.monitorAgent
                    $maxIterations = $sw.maxIterations; $initialBackoff = $sw.initialBackoff; $throttleDelay = $sw.throttleDelay; $maxRetries = $sw.maxRetries
                    $maxIter = if ($maxIterations -eq -1) { [int]::MaxValue } else { $maxIterations }
                    $workerOutput = Call-WorkerLlm -Task $task -Feedback $feedback -Iteration $iteration -SessionId $sessionId -WorkerModel $workerModel -WorkerProvider $workerProvider -WorkerAgent $workerAgent -WorkGuidelines $workGuidelines -IsExisting (($script:CLISessionId -ne '') -or ($iteration -gt 1))
                }
            }
            if (-not $rateLimitResolved -and ($workerOutput -like 'RATE_LIMIT_EXCEEDED*' -or (-not $workerOutput))) {
                Write-Host "[ERROR] WORK PHASE FAILED - Rate limit, quota error, or no output from worker" -ForegroundColor Red
                Block-Iteration -SessionId $sessionId -Reason 'WORK PHASE FAILED - Rate limit or quota error from worker LLM'
                exit 1
            }
        }

        $workOutFile = Get-StateFile -SessionId $sessionId -FileName 'work.out'
        $workerOutput | Out-File -FilePath $workOutFile -Encoding UTF8

        $parsed = Parse-WorkerOutput -Output $workerOutput -OutputFile $workOutFile -MonitorModel $monitorModel -MonitorProvider $monitorProvider -MonitorAgent $monitorAgent -SessionId $sessionId
        $work = $parsed.work; $summary = $parsed.summary
        if (-not $work -or -not $summary) { Write-Host "[ERROR] WORK PHASE FAILED - Could not parse output" -ForegroundColor Red; exit 1 }

        Set-Work -SessionId $sessionId -Work $work -Summary $summary -Iteration $iteration
        Write-Host "Work submitted. Summary: $summary"
        Write-Host ""

        Write-Host ">> REVIEW PHASE"
        Write-Host "Reviewer: $reviewerModel ($reviewerProvider) via $reviewerAgent"

        # --- MONITOR STAGE (wraps the Review stage) ---
        $monitorReview = Invoke-HahaMonitorStage -SessionId $sessionId -Stage 'review' -Iteration $iteration -Task $task -Work $work -Summary $summary -Feedback $feedback -Guidelines $reviewGuidelines
        if ($monitorReview.interrupted) {
            if (-not $interactiveMode) {
                $resolved = $false
                for ($attempt = 1; $attempt -le $maxAutonomousRetries; $attempt++) {
                    Write-Host "[AUTONOMOUS] Attempt $attempt/$maxAutonomousRetries to resolve REVIEW-stage interrupt: $($monitorReview.reason)" -ForegroundColor Cyan
                    # Try adaptive tier switch first
                    if ($enableAdaptive) {
                        $newProfile = Get-AdaptiveProfileSwitch -Strategy $adaptiveStrategy -Trigger 'resource' -CurrentProfile $currentProfile
                        if ($newProfile -and $newProfile -ne $currentProfile) {
                            $sw = Switch-AdaptiveProfile -SessionId $sessionId -NewProfile $newProfile -OldProfile $currentProfile
                            $currentProfile = $newProfile
                            $workerModel = $sw.workerModel; $workerProvider = $sw.workerProvider; $workerAgent = $sw.workerAgent
                            $reviewerModel = $sw.reviewerModel; $reviewerProvider = $sw.reviewerProvider; $reviewerAgent = $sw.reviewerAgent
                            $monitorModel = $sw.monitorModel; $monitorProvider = $sw.monitorProvider; $monitorAgent = $sw.monitorAgent
                            $maxIterations = $sw.maxIterations; $initialBackoff = $sw.initialBackoff; $throttleDelay = $sw.throttleDelay; $maxRetries = $sw.maxRetries
                            $maxIter = if ($maxIterations -eq -1) { [int]::MaxValue } else { $maxIterations }
                            Write-Host "[AUTONOMOUS] Switched to profile $currentProfile" -ForegroundColor Cyan
                            $resolved = $true
                            break
                        }
                    }
                    # Inject a hint to proceed
                    Add-HahaHint -SessionId $sessionId -Text "Proceed with the review despite the previous interrupt. Use the hints and context from the session to continue." -Type 'guidance' -Source 'autonomous-resolver' | Out-Null
                    $monitorReview = Invoke-HahaMonitorStage -SessionId $sessionId -Stage 'review' -Iteration $iteration -Task $task -Work $work -Summary $summary -Feedback $feedback -Guidelines $reviewGuidelines
                    if (-not $monitorReview.interrupted) { $resolved = $true; break }
                }
                if (-not $resolved) {
                    Write-Host "[AUTONOMOUS] Failed to resolve REVIEW-stage interrupt after $maxAutonomousRetries attempts. Blocking." -ForegroundColor Red
                    Block-Iteration -SessionId $sessionId -Reason "AUTONOMOUS: Unresolved REVIEW-stage interrupt after $maxAutonomousRetries attempts"
                    exit 1
                }
                # Re-check monitor after resolution attempt
                $monitorReview = Invoke-HahaMonitorStage -SessionId $sessionId -Stage 'review' -Iteration $iteration -Task $task -Work $work -Summary $summary -Feedback $feedback -Guidelines $reviewGuidelines
                if ($monitorReview.interrupted) {
                    Write-Host ">> INTERRUPTED at the REVIEW stage - the decision provider requested an interrupt." -ForegroundColor Yellow
                    Write-Host "Reason: $($monitorReview.reason)"
                    if ($monitorReview.hintText) { Write-Host "Hints:"; Write-Host $monitorReview.hintText }
                    Write-Host "Session: $sessionId (re-run with the same session id to resume from where you stopped)"
                    exit 2
                }
            } else {
                Write-Host ""
                Write-Host ">> INTERRUPTED at the REVIEW stage - the decision provider requested an interrupt." -ForegroundColor Yellow
                Write-Host "Reason: $($monitorReview.reason)"
                if ($monitorReview.hintText) { Write-Host "Hints:"; Write-Host $monitorReview.hintText }
                Write-Host "Session: $sessionId (re-run with the same session id to resume from where you stopped)"
                exit 2
            }
        }

        $reviewResult = Invoke-HahaReview -Task $task -Work $work -Summary $summary -Feedback $feedback -Iteration $iteration -SessionId $sessionId -ReviewerModel $reviewerModel -ReviewerProvider $reviewerProvider -ReviewerAgent $reviewerAgent -ReviewGuidelines $reviewGuidelines -MonitorModel $monitorModel -MonitorProvider $monitorProvider -MonitorAgent $monitorAgent -IsExisting (($script:CLISessionId -ne '') -or ($iteration -gt 1)) -Hints $monitorReview.hintText

        if ($reviewResult.failed) {
            $reviewRateLimitResolved = $false
            if (-not $interactiveMode) {
                for ($attempt = 1; $attempt -le $maxAutonomousRetries; $attempt++) {
                    Write-Host "[AUTONOMOUS] Attempt $attempt/$maxAutonomousRetries to resolve REVIEW rate limit" -ForegroundColor Cyan
                    if ($enableAdaptive) {
                        $newProfile = Get-AdaptiveProfileSwitch -Strategy $adaptiveStrategy -Trigger 'resource' -CurrentProfile $currentProfile
                        if ($newProfile -and $newProfile -ne $currentProfile) {
                            $sw = Switch-AdaptiveProfile -SessionId $sessionId -NewProfile $newProfile -OldProfile $currentProfile
                            $currentProfile = $newProfile
                            $workerModel = $sw.workerModel; $workerProvider = $sw.workerProvider; $workerAgent = $sw.workerAgent
                            $reviewerModel = $sw.reviewerModel; $reviewerProvider = $sw.reviewerProvider; $reviewerAgent = $sw.reviewerAgent
                            $monitorModel = $sw.monitorModel; $monitorProvider = $sw.monitorProvider; $monitorAgent = $sw.monitorAgent
                            $maxIterations = $sw.maxIterations; $initialBackoff = $sw.initialBackoff; $throttleDelay = $sw.throttleDelay; $maxRetries = $sw.maxRetries
                            $maxIter = if ($maxIterations -eq -1) { [int]::MaxValue } else { $maxIterations }
                            Write-Host "[AUTONOMOUS] Switched to profile $currentProfile" -ForegroundColor Cyan
                        }
                    }
                    Add-HahaHint -SessionId $sessionId -Text "Retry the review after a rate limit. Use a different model or tier if available." -Type 'guidance' -Source 'autonomous-resolver' | Out-Null
                    Start-Sleep -Seconds $initialBackoff
                    $reviewResult = Invoke-HahaReview -Task $task -Work $work -Summary $summary -Feedback $feedback -Iteration $iteration -SessionId $sessionId -ReviewerModel $reviewerModel -ReviewerProvider $reviewerProvider -ReviewerAgent $reviewerAgent -ReviewGuidelines $reviewGuidelines -MonitorModel $monitorModel -MonitorProvider $monitorProvider -MonitorAgent $monitorAgent -IsExisting (($script:CLISessionId -ne '') -or ($iteration -gt 1)) -Hints $monitorReview.hintText
                    if (-not $reviewResult.failed) { $reviewRateLimitResolved = $true; break }
                }
            } elseif ($enableAdaptive) {
                $newProfile = Get-AdaptiveProfileSwitch -Strategy $adaptiveStrategy -Trigger 'resource' -CurrentProfile $currentProfile
                if ($newProfile -and $newProfile -ne $currentProfile) {
                    $sw = Switch-AdaptiveProfile -SessionId $sessionId -NewProfile $newProfile -OldProfile $currentProfile
                    $currentProfile = $newProfile
                    $workerModel = $sw.workerModel; $workerProvider = $sw.workerProvider; $workerAgent = $sw.workerAgent
                    $reviewerModel = $sw.reviewerModel; $reviewerProvider = $sw.reviewerProvider; $reviewerAgent = $sw.reviewerAgent
                    $monitorModel = $sw.monitorModel; $monitorProvider = $sw.monitorProvider; $monitorAgent = $sw.monitorAgent
                    $maxIterations = $sw.maxIterations; $initialBackoff = $sw.initialBackoff; $throttleDelay = $sw.throttleDelay; $maxRetries = $sw.maxRetries
                    $maxIter = if ($maxIterations -eq -1) { [int]::MaxValue } else { $maxIterations }
                    $reviewResult = Invoke-HahaReview -Task $task -Work $work -Summary $summary -Feedback $feedback -Iteration $iteration -SessionId $sessionId -ReviewerModel $reviewerModel -ReviewerProvider $reviewerProvider -ReviewerAgent $reviewerAgent -ReviewGuidelines $reviewGuidelines -MonitorModel $monitorModel -MonitorProvider $monitorProvider -MonitorAgent $monitorAgent -IsExisting (($script:CLISessionId -ne '') -or ($iteration -gt 1)) -Hints $monitorReview.hintText
                }
            }
            if (-not $reviewRateLimitResolved -and $reviewResult.failed) {
                Write-Host "[ERROR] REVIEW PHASE FAILED - Rate limit, quota error, or no output from reviewer" -ForegroundColor Red
                Block-Iteration -SessionId $sessionId -Reason 'REVIEW PHASE FAILED - Rate limit or quota error from reviewer LLM'
                exit 1
            }
        }

        $reviewerOutput = $reviewResult.raw
        $decision = $reviewResult.decision; $feedback = $reviewResult.feedback
        if ($decision -ne 'SHIP' -and $decision -ne 'REVISE') { Write-Host "[ERROR] REVIEW PHASE FAILED - Invalid decision: $decision" -ForegroundColor Red; exit 1 }
        if ($reviewResult.blocked) {
            Write-Host "[ERROR] REVIEW PHASE FAILED - $decision" -ForegroundColor Red
            Write-Host "Reason: $($reviewResult.fallbackReason)" -ForegroundColor Red
            exit 1
        }

        Set-Review -SessionId $sessionId -Decision $decision -Feedback $feedback -Iteration $iteration

        # --- Decision Model Phase (goal tree node evaluation) ---
        $decisionParsed = Call-DecisionModel -Task $task -Work $work -Summary $summary -Feedback $feedback -Iteration $iteration -SessionId $sessionId -DecisionModel $decisionModel -DecisionProvider $decisionProvider -DecisionAgent $decisionAgent -DecisionStrategy $decisionStrategy -IsExisting (($script:CLISessionId -ne '') -or ($iteration -gt 1))
        $decisionModelResult = $decisionParsed.decision
        $decisionReasoning = $decisionParsed.reasoning
        $decisionChildNodes = $decisionParsed.childNodes
        Set-Decision -SessionId $sessionId -Decision $decisionModelResult -Reasoning $decisionReasoning -ChildNodes $decisionChildNodes -Iteration $iteration
        Write-Host "Decision Model: $decisionModelResult" -ForegroundColor Cyan
        if ($decisionReasoning) { Write-Host "Reasoning: $decisionReasoning" }
        if ($decisionChildNodes) { Write-Host "Child Nodes: $decisionChildNodes" }

        if ($decisionModelResult -eq 'COMPLETE') {
            Write-Host ""
            Write-Host "======================================================================"
            Write-Host "  ** COMPLETE after $iteration iteration(s)" -ForegroundColor Green
            Write-Host "======================================================================"
            Write-Host "Session: $sessionId"
            Write-Host "Complete: $(Get-Date)"
            exit 0
        }
        elseif ($decisionModelResult -eq 'REVISIT') {
            # Update task with decision info, continue running
            $updatedTask = Update-TaskForRevisit -SessionId $sessionId -Task $task -Reasoning $decisionReasoning -ChildNodes $decisionChildNodes -Iteration $iteration
            $task = $updatedTask
            Set-Task -SessionId $sessionId -Task $task
            $feedback = $decisionReasoning
            Write-Host ""
            Write-Host ">> REVISIT - Task updated. Continue running task updated with information from session/history." -ForegroundColor Yellow
            if ($decisionReasoning) { Write-Host $decisionReasoning }
            Write-Host ""

            if ($enableAdaptive) {
                $trigger = ''
                if (Test-QualityTrigger -WorkerOutput $workerOutput -ReviewerOutput $reviewerOutput -Feedback $feedback) { $trigger = 'quality' }
                elseif (Test-ResourceTrigger -WorkerOutput $workerOutput -ReviewerOutput $reviewerOutput -Feedback $feedback) { $trigger = 'resource' }
                $newProfile = if ($trigger) { Get-AdaptiveProfileSwitch -Strategy $adaptiveStrategy -Trigger $trigger -CurrentProfile $currentProfile } else { $null }
                if ($newProfile -and $newProfile -ne $currentProfile) {
                    $sw = Switch-AdaptiveProfile -SessionId $sessionId -NewProfile $newProfile -OldProfile $currentProfile
                    $currentProfile = $newProfile
                    $workerModel = $sw.workerModel; $workerProvider = $sw.workerProvider; $workerAgent = $sw.workerAgent
                    $reviewerModel = $sw.reviewerModel; $reviewerProvider = $sw.reviewerProvider; $reviewerAgent = $sw.reviewerAgent
                    $monitorModel = $sw.monitorModel; $monitorProvider = $sw.monitorProvider; $monitorAgent = $sw.monitorAgent
                    $maxIterations = $sw.maxIterations; $initialBackoff = $sw.initialBackoff; $throttleDelay = $sw.throttleDelay; $maxRetries = $sw.maxRetries
                    $maxIter = if ($maxIterations -eq -1) { [int]::MaxValue } else { $maxIterations }
                }
            }
        }
        elseif ($decisionModelResult -eq 'INDETERMINATE') {
            # Insufficient information - add child nodes to gather more information
            $updatedTask = Update-TaskForRevisit -SessionId $sessionId -Task $task -Reasoning $decisionReasoning -ChildNodes $decisionChildNodes -Iteration $iteration
            $task = $updatedTask
            Set-Task -SessionId $sessionId -Task $task
            $feedback = $decisionReasoning
            Write-Host ""
            Write-Host ">> INDETERMINATE - Insufficient information to decide. Child nodes added to gather more information." -ForegroundColor Yellow
            if ($decisionChildNodes) { Write-Host $decisionChildNodes }
            Write-Host ""

            if ($enableAdaptive) {
                $trigger = ''
                if (Test-QualityTrigger -WorkerOutput $workerOutput -ReviewerOutput $reviewerOutput -Feedback $feedback) { $trigger = 'quality' }
                elseif (Test-ResourceTrigger -WorkerOutput $workerOutput -ReviewerOutput $reviewerOutput -Feedback $feedback) { $trigger = 'resource' }
                $newProfile = if ($trigger) { Get-AdaptiveProfileSwitch -Strategy $adaptiveStrategy -Trigger $trigger -CurrentProfile $currentProfile } else { $null }
                if ($newProfile -and $newProfile -ne $currentProfile) {
                    $sw = Switch-AdaptiveProfile -SessionId $sessionId -NewProfile $newProfile -OldProfile $currentProfile
                    $currentProfile = $newProfile
                    $workerModel = $sw.workerModel; $workerProvider = $sw.workerProvider; $workerAgent = $sw.workerAgent
                    $reviewerModel = $sw.reviewerModel; $reviewerProvider = $sw.reviewerProvider; $reviewerAgent = $sw.reviewerAgent
                    $monitorModel = $sw.monitorModel; $monitorProvider = $sw.monitorProvider; $monitorAgent = $sw.monitorAgent
                    $maxIterations = $sw.maxIterations; $initialBackoff = $sw.initialBackoff; $throttleDelay = $sw.throttleDelay; $maxRetries = $sw.maxRetries
                    $maxIter = if ($maxIterations -eq -1) { [int]::MaxValue } else { $maxIterations }
                }
            }
        }

    }

    Write-Host "[ERROR] Max iterations ($maxIterations) reached" -ForegroundColor Red
    exit 1
}

# =============================================================================
# TOOL HANDLERS (MCP Server mode via mcp-sdk.psm1)
# =============================================================================
function Handle-Initialize {
    param($Id, $Params)
    $paramsObj = JsonToDict $Params
    $sessionId = Coalesce (Coalesce $paramsObj['sessionId'] $paramsObj['session_id']) 'default'
    $task = Coalesce $paramsObj['task'] ''
    $maxIterations = [int](Coalesce (Coalesce $paramsObj['maxIterations'] $paramsObj['max_iterations']) 10)
    $initialBackoff = [int](Coalesce (Coalesce $paramsObj['initialBackoff'] $paramsObj['initial_backoff']) 5)
    $throttleDelay = [int](Coalesce (Coalesce $paramsObj['throttleDelay'] $paramsObj['throttle_delay']) 0)
    $maxRetries = [int](Coalesce (Coalesce $paramsObj['maxRetries'] $paramsObj['max_retries']) 3)
    $workerModel = Coalesce (Coalesce $paramsObj['workerModel'] $paramsObj['worker_model']) ''
    $workerProvider = Coalesce (Coalesce $paramsObj['workerProvider'] $paramsObj['worker_provider']) ''
    $workerAgent = Coalesce (Coalesce $paramsObj['workerAgent'] $paramsObj['worker_agent']) 'goose'
    $reviewerModel = Coalesce (Coalesce $paramsObj['reviewerModel'] $paramsObj['reviewer_model']) ''
    $reviewerProvider = Coalesce (Coalesce $paramsObj['reviewerProvider'] $paramsObj['reviewer_provider']) ''
    $reviewerAgent = Coalesce (Coalesce $paramsObj['reviewerAgent'] $paramsObj['reviewer_agent']) 'goose'
    $monitorModel = Coalesce (Coalesce $paramsObj['monitorModel'] $paramsObj['monitor_model']) $script:MonitorModel
    $monitorProvider = Coalesce (Coalesce $paramsObj['monitorProvider'] $paramsObj['monitor_provider']) $script:MonitorProvider
    $monitorAgent = Coalesce (Coalesce $paramsObj['monitorAgent'] $paramsObj['monitor_agent']) $script:MonitorAgent
    $decisionModel = Coalesce (Coalesce $paramsObj['decisionModel'] $paramsObj['decision_model']) $script:DecisionModel
    $decisionProvider = Coalesce (Coalesce $paramsObj['decisionProvider'] $paramsObj['decision_provider']) $script:DecisionProvider
    $decisionAgent = Coalesce (Coalesce $paramsObj['decisionAgent'] $paramsObj['decision_agent']) $script:DecisionAgent
    $decisionStrategy = Coalesce (Coalesce $paramsObj['decisionStrategy'] $paramsObj['decision_strategy']) $script:DecisionStrategy
    $decisionServiceProvider = Coalesce (Coalesce $paramsObj['decisionServiceProvider'] (Coalesce $paramsObj['decisionApiProvider'] $paramsObj['decision_api_provider'])) $script:DecisionServiceProvider
    $decisionServiceModel = Coalesce (Coalesce $paramsObj['decisionServiceModel'] (Coalesce $paramsObj['decisionApiModel'] $paramsObj['decision_api_model'])) $script:DecisionServiceModel
    $decisionShipMinProbability = Coalesce (Coalesce $paramsObj['decisionShipMinProbability'] $paramsObj['decision_ship_min_probability']) $script:DecisionShipMinProbability
    $decisionReviseMinProbability = Coalesce (Coalesce $paramsObj['decisionReviseMinProbability'] $paramsObj['decision_revise_min_probability']) $script:DecisionReviseMinProbability
    $decisionTimeoutSeconds = Coalesce (Coalesce $paramsObj['decisionTimeoutSeconds'] $paramsObj['decision_timeout_seconds']) $script:DecisionTimeoutSeconds

    $crossModelRaw = Coalesce $paramsObj['crossModelReviewEnforced'] $paramsObj['cross_model_review_enforced']
    $crossModelEnforced = if ($null -ne $crossModelRaw -and $crossModelRaw -ne '') { [bool]$crossModelRaw } else { $true }
    $workGuidelines = Coalesce (Coalesce $paramsObj['workGuidelines'] $paramsObj['work_guidelines']) ''
    $reviewGuidelines = Coalesce (Coalesce $paramsObj['reviewGuidelines'] $paramsObj['review_guidelines']) ''

    if (-not $task) {
        return json-response -Id $Id -Error (mcp-error -Code -32602 -Message 'Task is required')
    }

    Set-Task -SessionId $sessionId -Task $task
    Set-Config -SessionId $sessionId -WorkerModel $workerModel -WorkerProvider $workerProvider -ReviewerModel $reviewerModel -ReviewerProvider $reviewerProvider -MaxIterations $maxIterations -CrossModelEnforced $crossModelEnforced -WorkerAgent $workerAgent -ReviewerAgent $reviewerAgent -WorkGuidelines $workGuidelines -ReviewGuidelines $reviewGuidelines -MonitorModel $monitorModel -MonitorProvider $monitorProvider -MonitorAgent $monitorAgent -InitialBackoff $initialBackoff -ThrottleDelay $throttleDelay -MaxRetries $maxRetries -DecisionModel $decisionModel -DecisionProvider $decisionProvider -DecisionAgent $decisionAgent -DecisionStrategy $decisionStrategy -DecisionServiceProvider $decisionServiceProvider -DecisionServiceModel $decisionServiceModel -DecisionShipMinProbability $decisionShipMinProbability -DecisionReviseMinProbability $decisionReviseMinProbability -DecisionTimeoutSeconds $decisionTimeoutSeconds
    $validation = JsonToDict (Test-CrossModel -SessionId $sessionId)
    $status = Get-Status -SessionId $sessionId -MaxIterations $maxIterations
    $result = [ordered]@{
        success          = $true
        message          = "Headless Agentic Harness Adapter initialized for session `"$sessionId`""
        status           = $status
        crossModelReview = [ordered]@{
            enforced = $crossModelEnforced
            valid    = if ($null -ne $validation['valid']) { [bool]$validation['valid'] } else { $true }
            warning  = Coalesce $validation['warning'] ''
        }
    }
    return json-response -Id $Id -Result ([PSCustomObject]$result)
}

function Handle-GetTask {
    param($Id, $Params)
    $paramsObj = JsonToDict $Params
    $sessionId = Coalesce (Coalesce $paramsObj['sessionId'] $paramsObj['session_id']) 'default'
    $task = Get-Task -SessionId $sessionId
    if (-not $task) {
        return json-response -Id $Id -Error (mcp-error -Code -32602 -Message 'No task found. Initialize the session first with Haha_initialize.')
    }
    $taskObj = JsonToDict $task
    $result = [ordered]@{
        success   = $true
        task      = Coalesce $taskObj['task'] ''
        createdAt = Coalesce $taskObj['createdAt'] ''
    }
    return json-response -Id $Id -Result ([PSCustomObject]$result)
}

function Handle-SubmitWork {
    param($Id, $Params)
    $paramsObj = JsonToDict $Params
    $sessionId = Coalesce (Coalesce $paramsObj['sessionId'] $paramsObj['session_id']) 'default'
    $work = Coalesce $paramsObj['work'] ''
    $summary = Coalesce $paramsObj['summary'] ''
    $iteration = $paramsObj['iteration']
    if (-not $work -or -not $summary -or -not $iteration) {
        return json-response -Id $Id -Error (mcp-error -Code -32602 -Message 'work, summary, and iteration are required')
    }
    Set-Work -SessionId $sessionId -Work $work -Summary $summary -Iteration ([int]$iteration)
    $status = Get-Status -SessionId $sessionId
    $result = [ordered]@{
        success = $true
        message = "Work submitted for iteration $iteration"
        status  = $status
    }
    return json-response -Id $Id -Result ([PSCustomObject]$result)
}

function Handle-GetWork {
    param($Id, $Params)
    $paramsObj = JsonToDict $Params
    $sessionId = Coalesce (Coalesce $paramsObj['sessionId'] $paramsObj['session_id']) 'default'
    $work = Get-Work -SessionId $sessionId
    if (-not $work) {
        return json-response -Id $Id -Error (mcp-error -Code -32602 -Message 'No work submitted yet. Worker must submit work first.')
    }
    $workObj = JsonToDict $work
    $result = [ordered]@{
        success     = $true
        work        = Coalesce $workObj['work'] ''
        summary     = Coalesce $workObj['summary'] ''
        iteration   = [int](Coalesce $workObj['iteration'] 0)
        submittedAt = Coalesce $workObj['submittedAt'] ''
    }
    return json-response -Id $Id -Result ([PSCustomObject]$result)
}

function Handle-SubmitReview {
    param($Id, $Params)
    $paramsObj = JsonToDict $Params
    $sessionId = Coalesce (Coalesce $paramsObj['sessionId'] $paramsObj['session_id']) 'default'
    $decision = Coalesce $paramsObj['decision'] ''
    $feedback = Coalesce $paramsObj['feedback'] ''
    $iteration = $paramsObj['iteration']
    if (-not $decision -or -not $iteration) {
        return json-response -Id $Id -Error (mcp-error -Code -32602 -Message 'decision and iteration are required')
    }
    if ($decision -eq 'REVISE' -and -not $feedback) {
        return json-response -Id $Id -Error (mcp-error -Code -32602 -Message 'Feedback is required when decision is REVISE')
    }
    Set-Review -SessionId $sessionId -Decision $decision -Feedback $feedback -Iteration ([int]$iteration)
    $status = Get-Status -SessionId $sessionId
    $result = [ordered]@{
        success  = $true
        message  = "Review submitted: $decision"
        decision = $decision
        feedback = $feedback
        status   = $status
    }
    return json-response -Id $Id -Result ([PSCustomObject]$result)
}

function Handle-GetFeedback {
    param($Id, $Params)
    $paramsObj = JsonToDict $Params
    $sessionId = Coalesce (Coalesce $paramsObj['sessionId'] $paramsObj['session_id']) 'default'
    $reviewResult = Get-ReviewResult -SessionId $sessionId
    $feedback = Get-Feedback -SessionId $sessionId
    $status = Get-Status -SessionId $sessionId
    if (-not $reviewResult) {
        return json-response -Id $Id -Error (mcp-error -Code -32602 -Message 'No review completed yet. Reviewer must submit review first.')
    }
    if ($reviewResult -eq 'SHIP') {
        $result = [ordered]@{
            success = $true
            shipped = $true
            message = 'Work approved! SHIPPED.'
            status  = $status
        }
        return json-response -Id $Id -Result ([PSCustomObject]$result)
    }
    $result = [ordered]@{
        success   = $true
        shipped   = $false
        feedback  = $feedback
        iteration = $status['currentIteration']
        status    = $status
    }
    return json-response -Id $Id -Result ([PSCustomObject]$result)
}


function Handle-Decide {
    param($Id, $Params)
    $paramsObj = JsonToDict $Params
    $sessionId = Coalesce (Coalesce $paramsObj['sessionId'] $paramsObj['session_id']) 'default'
    $task = Coalesce $paramsObj['task'] ''
    $work = Coalesce $paramsObj['work'] ''
    $summary = Coalesce $paramsObj['summary'] ''
    $feedback = Coalesce $paramsObj['feedback'] ''
    $iteration = $paramsObj['iteration']
    if (-not $iteration) {
        return json-response -Id $Id -Error (mcp-error -Code -32602 -Message 'iteration is required')
    }

    # Read config for decision model settings
    $config = JsonToDict (Get-Config -SessionId $sessionId)
    $decisionModel = if ($config -and $config['decisionModel']) { $config['decisionModel'] } else { $script:DecisionModel }
    $decisionProvider = if ($config -and $config['decisionProvider']) { $config['decisionProvider'] } else { $script:DecisionProvider }
    $decisionAgent = if ($config -and $config['decisionAgent']) { $config['decisionAgent'] } else { $script:DecisionAgent }
    $decisionStrategy = if ($config -and $config['decisionStrategy']) { $config['decisionStrategy'] } else { $script:DecisionStrategy }

    $decisionParsed = Call-DecisionModel -Task $task -Work $work -Summary $summary -Feedback $feedback -Iteration ([int]$iteration) -SessionId $sessionId -DecisionModel $decisionModel -DecisionProvider $decisionProvider -DecisionAgent $decisionAgent -DecisionStrategy $decisionStrategy -IsExisting $true
    $decisionResult = $decisionParsed.decision
    $decisionReasoning = $decisionParsed.reasoning
    $decisionChildNodes = $decisionParsed.childNodes
    Set-Decision -SessionId $sessionId -Decision $decisionResult -Reasoning $decisionReasoning -ChildNodes $decisionChildNodes -Iteration ([int]$iteration)

    $status = Get-Status -SessionId $sessionId
    $result = [ordered]@{
        success      = $true
        decision     = $decisionResult
        reasoning    = $decisionReasoning
        childNodes   = $decisionChildNodes
        iteration    = [int]$iteration
        status       = $status
    }
    return json-response -Id $Id -Result ([PSCustomObject]$result)
}

function Handle-GetStatus {
    param($Id, $Params)
    $paramsObj = JsonToDict $Params
    $sessionId = Coalesce (Coalesce $paramsObj['sessionId'] $paramsObj['session_id']) 'default'
    $config = Get-Config -SessionId $sessionId
    $maxIterations = 10
    if ($config) {
        $configObj = JsonToDict $config
        $maxIterations = [int](Coalesce $configObj['maxIterations'] 10)
    }
    $status = Get-Status -SessionId $sessionId -MaxIterations $maxIterations
    $result = [ordered]@{ success = $true }
    foreach ($k in $status.Keys) { $result[$k] = $status[$k] }
    return json-response -Id $Id -Result ([PSCustomObject]$result)
}

function Handle-AddHint {
    param($Id, $Params)
    $paramsObj = JsonToDict $Params
    $sessionId = Coalesce (Coalesce $paramsObj['sessionId'] $paramsObj['session_id']) 'default'
    $text = Coalesce (Coalesce $paramsObj['text'] $paramsObj['hint']) ''
    $type = Coalesce (Coalesce $paramsObj['type'] $paramsObj['hintType']) 'guidance'
    $source = Coalesce (Coalesce $paramsObj['source'] $paramsObj['hintSource']) 'manual'
    if (-not $text) {
        return json-response -Id $Id -Error (mcp-error -Code -32602 -Message 'text is required')
    }
    $hint = Add-HahaHint -SessionId $sessionId -Text $text -Type $type -Source $source
    $status = Get-Status -SessionId $sessionId
    $result = [ordered]@{
        success    = $true
        message    = 'Hint added. It will be injected into the next Work and Review stages.'
        hint       = $hint
        pendingHints = @($status['pendingHints'])
    }
    return json-response -Id $Id -Result ([PSCustomObject]$result)
}

function Handle-Resume {
    param($Id, $Params)
    $paramsObj = JsonToDict $Params
    $sessionId = Coalesce (Coalesce $paramsObj['sessionId'] $paramsObj['session_id']) 'default'
    $interactiveMode = [bool](Coalesce $paramsObj['i'] $false)
    $executionMode = if ($interactiveMode) { 'interactive' } else { 'autonomous' }
    $maxRetries = [int](Coalesce $paramsObj['maxAutonomousRetries'] 3)

    $checkpoint = Get-MonitorCheckpoint -SessionId $sessionId
    if (-not $checkpoint) {
        return json-response -Id $Id -Error (mcp-error -Code -32602 -Message 'No checkpoint found for session. Nothing to resume.')
    }
    if ($checkpoint['status'] -ne 'interrupted') {
        return json-response -Id $Id -Error (mcp-error -Code -32602 -Message "Session is not interrupted (status: $($checkpoint['status'])). Nothing to resume.")
    }

    $stage = $checkpoint['stage']
    $iteration = [int]$checkpoint['iteration']
    $reason = $checkpoint['reason']
    $hintText = $checkpoint['hintText']

    # Clear the interrupted status so the loop starts fresh
    Clear-MonitorCheckpoint -SessionId $sessionId

    $config = Get-Config -SessionId $sessionId
    if (-not $config) {
        return json-response -Id $Id -Error (mcp-error -Code -32602 -Message 'No session configuration found. Re-initialize the session first.')
    }

    $status = Get-Status -SessionId $sessionId -MaxIterations 0
    $result = [ordered]@{
        success       = $true
        message       = "Resumed session $sessionId at stage $stage, iteration $iteration"
        sessionId     = $sessionId
        resumedFrom   = [ordered]@{ stage = $stage; iteration = $iteration; reason = $reason }
        mode          = $mode
        hintsInjected = $hintText
        status        = $status
        iterations    = $iteration
    }
    return json-response -Id $Id -Result ([PSCustomObject]$result)
}

function Handle-HarnessAdapterRun {
    param($Id, $Params)
    $paramsObj = JsonToDict $Params
    $sessionId = Coalesce (Coalesce $paramsObj['sessionId'] $paramsObj['session_id']) ''
    $task = Coalesce $paramsObj['task'] ''
    $harness = Coalesce $paramsObj['harness'] $script:DefaultHarness
    $maxIterations = [int](Coalesce $paramsObj['maxIterations'] 10)
    $maxAutonomousRetries = [int](Coalesce $paramsObj['maxAutonomousRetries'] 3)
    $workGuidelines = Coalesce $paramsObj['workGuidelines'] ''
    $reviewGuidelines = Coalesce $paramsObj['reviewGuidelines'] ''
    $tier = Coalesce $paramsObj['tier'] 'ultra'

    if (-not $task) {
        return json-response -Id $Id -Error (mcp-error -Code -32602 -Message 'task is required')
    }

    # Import the adapter functions if not already loaded
    if (-not (Get-Command 'Invoke-HahaHarnessAdapterRun' -ErrorAction SilentlyContinue)) {
        $adapterPath = Join-Path $script:ScriptDir 'haha-harness-adapter.ps1'
        if (Test-Path $adapterPath) {
            . $adapterPath
        }
    }

    $result = Invoke-HahaHarnessAdapterRun -Task $task -Harness $harness -MaxIterations $maxIterations `
        -MaxAutonomousRetries $maxAutonomousRetries -WorkGuidelines $workGuidelines -ReviewGuidelines $reviewGuidelines `
        -SessionId $sessionId -Tier $tier

    return json-response -Id $Id -Result ([PSCustomObject]$result)
}

function Handle-HarnessAdapterMixedMode {
    param($Id, $Params)
    $paramsObj = JsonToDict $Params
    $sessionIdPrefix = Coalesce (Coalesce $paramsObj['sessionIdPrefix'] $paramsObj['session_id_prefix']) ''
    $task = Coalesce $paramsObj['task'] ''
    $maxIterations = [int](Coalesce $paramsObj['maxIterations'] 10)
    $maxAutonomousRetries = [int](Coalesce $paramsObj['maxAutonomousRetries'] 3)
    $workGuidelines = Coalesce $paramsObj['workGuidelines'] ''
    $reviewGuidelines = Coalesce $paramsObj['reviewGuidelines'] ''
    $tier = Coalesce $paramsObj['tier'] 'ultra'
    $harnesses = @()
    $rawHarnesses = $paramsObj['harnesses']
    if ($rawHarnesses) {
        foreach ($h in $rawHarnesses) { $harnesses += "$h" }
    }
    if ($harnesses.Count -eq 0) { $harnesses += $script:DefaultHarness }
    $maxParallel = [int](Coalesce $paramsObj['maxParallel'] 0)
    $timeoutSeconds = [int](Coalesce $paramsObj['timeoutSeconds'] 0)

    if (-not $task) {
        return json-response -Id $Id -Error (mcp-error -Code -32602 -Message 'task is required')
    }

    if (-not (Get-Command 'Invoke-HahaHarnessAdapterMixedMode' -ErrorAction SilentlyContinue)) {
        $adapterPath = Join-Path $script:ScriptDir 'haha-harness-adapter.ps1'
        if (Test-Path $adapterPath) {
            . $adapterPath
        }
    }

    $result = Invoke-HahaHarnessAdapterMixedMode -Task $task -Harnesses $harnesses -MaxIterations $maxIterations `
        -MaxAutonomousRetries $maxAutonomousRetries -WorkGuidelines $workGuidelines -ReviewGuidelines $reviewGuidelines `
        -SessionIdPrefix $sessionIdPrefix -Tier $tier -MaxParallel $maxParallel -TimeoutSeconds $timeoutSeconds

    return json-response -Id $Id -Result ([PSCustomObject]$result)
}

function Handle-GetConfig {
    param($Id, $Params)
    $paramsObj = JsonToDict $Params
    $sessionId = Coalesce (Coalesce $paramsObj['sessionId'] $paramsObj['session_id']) 'default'
    $config = Get-Config -SessionId $sessionId
    if (-not $config) {
        return json-response -Id $Id -Error (mcp-error -Code -32602 -Message 'No configuration found. Initialize the session first with Haha_initialize.')
    }
    $configObj = JsonToDict $config
    $validation = JsonToDict (Test-CrossModel -SessionId $sessionId)
    $decisionDiagnostics = Get-DecisionProviderSettings -Config $configObj
    $enforced = if ($null -ne $configObj['crossModelReviewEnforced']) { [bool]$configObj['crossModelReviewEnforced'] } else { $true }
    $result = [ordered]@{
        success = $true
        config  = [ordered]@{
            workerModel              = Coalesce $configObj['workerModel'] ''
            workerProvider           = Coalesce $configObj['workerProvider'] ''
            workerAgent              = Coalesce $configObj['workerAgent'] ''
            reviewerModel            = Coalesce $configObj['reviewerModel'] ''
            reviewerProvider         = Coalesce $configObj['reviewerProvider'] ''
            reviewerAgent            = Coalesce $configObj['reviewerAgent'] ''
            monitorModel             = Coalesce $configObj['monitorModel'] ''
            monitorProvider          = Coalesce $configObj['monitorProvider'] ''
            monitorAgent             = Coalesce $configObj['monitorAgent'] ''
            decisionModel            = Coalesce $configObj['decisionModel'] ''
            decisionProvider         = Coalesce $configObj['decisionProvider'] ''
            decisionAgent            = Coalesce $configObj['decisionAgent'] ''
            decisionStrategy         = Coalesce $configObj['decisionStrategy'] ''
            decisionServiceProvider  = Coalesce $configObj['decisionServiceProvider'] ''
            decisionServiceModel     = Coalesce $configObj['decisionServiceModel'] ''
            decisionShipMinProbability = Coalesce $configObj['decisionShipMinProbability'] ''
            decisionReviseMinProbability = Coalesce $configObj['decisionReviseMinProbability'] ''
            decisionTimeoutSeconds   = Coalesce $configObj['decisionTimeoutSeconds'] ''
            maxIterations            = [int](Coalesce $configObj['maxIterations'] 10)
            crossModelReviewEnforced = $enforced
            workGuidelines           = Coalesce $configObj['workGuidelines'] ''
            reviewGuidelines         = Coalesce $configObj['reviewGuidelines'] ''
            configuredAt             = Coalesce $configObj['configuredAt'] ''
        }
        decisionDiagnostics = $decisionDiagnostics
        crossModelReview = [ordered]@{
            enforced = $enforced
            valid    = if ($null -ne $validation['valid']) { [bool]$validation['valid'] } else { $true }
            warning  = Coalesce $validation['warning'] ''
        }
    }
    return json-response -Id $Id -Result ([PSCustomObject]$result)
}

function Handle-Reset {
    param($Id, $Params)
    $paramsObj = JsonToDict $Params
    $sessionId = Coalesce (Coalesce $paramsObj['sessionId'] $paramsObj['session_id']) 'default'
    Reset-Session -SessionId $sessionId
    $result = [ordered]@{
        success = $true
        message = "Session `"$sessionId`" has been reset"
    }
    return json-response -Id $Id -Result ([PSCustomObject]$result)
}

function Handle-Block {
    param($Id, $Params)
    $paramsObj = JsonToDict $Params
    $sessionId = Coalesce (Coalesce $paramsObj['sessionId'] $paramsObj['session_id']) 'default'
    $reason = Coalesce $paramsObj['reason'] ''
    if (-not $reason) {
        return json-response -Id $Id -Error (mcp-error -Code -32602 -Message 'Reason is required for blocking')
    }
    Block-Iteration -SessionId $sessionId -Reason $reason
    $result = [ordered]@{
        success = $true
        message = 'Iteration blocked'
        reason  = $reason
    }
    return json-response -Id $Id -Result ([PSCustomObject]$result)
}

function Handle-Run {
    param($Id, $Params)
    $paramsObj = JsonToDict $Params
    $sessionId = Coalesce (Coalesce $paramsObj['sessionId'] $paramsObj['session_id']) 'default'
    $task = Coalesce $paramsObj['task'] ''
    $maxIterations = [int](Coalesce (Coalesce $paramsObj['maxIterations'] $paramsObj['max_iterations']) 10)
    $initialBackoff = [int](Coalesce (Coalesce $paramsObj['initialBackoff'] $paramsObj['initial_backoff']) 5)
    $throttleDelay = [int](Coalesce (Coalesce $paramsObj['throttleDelay'] $paramsObj['throttle_delay']) 0)
    $maxRetries = [int](Coalesce (Coalesce $paramsObj['maxRetries'] $paramsObj['max_retries']) 3)
    $workerModel = Coalesce (Coalesce $paramsObj['workerModel'] $paramsObj['worker_model']) ''
    $workerProvider = Coalesce (Coalesce $paramsObj['workerProvider'] $paramsObj['worker_provider']) ''
    $workerAgent = Coalesce (Coalesce $paramsObj['workerAgent'] $paramsObj['worker_agent']) 'goose'
    $reviewerModel = Coalesce (Coalesce $paramsObj['reviewerModel'] $paramsObj['reviewer_model']) ''
    $reviewerProvider = Coalesce (Coalesce $paramsObj['reviewerProvider'] $paramsObj['reviewer_provider']) ''
    $reviewerAgent = Coalesce (Coalesce $paramsObj['reviewerAgent'] $paramsObj['reviewer_agent']) 'goose'
    $crossModelRaw = Coalesce $paramsObj['crossModelReviewEnforced'] $paramsObj['cross_model_review_enforced']
    $crossModelEnforced = if ($null -ne $crossModelRaw -and $crossModelRaw -ne '') { [bool]$crossModelRaw } else { $true }
    $workGuidelines = Coalesce (Coalesce $paramsObj['workGuidelines'] $paramsObj['work_guidelines']) ''
    $reviewGuidelines = Coalesce (Coalesce $paramsObj['reviewGuidelines'] $paramsObj['review_guidelines']) ''
    $monitorModel = Coalesce (Coalesce $paramsObj['monitorModel'] $paramsObj['monitor_model']) $script:MonitorModel
    $monitorProvider = Coalesce (Coalesce $paramsObj['monitorProvider'] $paramsObj['monitor_provider']) $script:MonitorProvider
    $monitorAgent = Coalesce (Coalesce $paramsObj['monitorAgent'] $paramsObj['monitor_agent']) $script:MonitorAgent
    $decisionModel = Coalesce (Coalesce $paramsObj['decisionModel'] $paramsObj['decision_model']) $script:DecisionModel
    $decisionProvider = Coalesce (Coalesce $paramsObj['decisionProvider'] $paramsObj['decision_provider']) $script:DecisionProvider
    $decisionAgent = Coalesce (Coalesce $paramsObj['decisionAgent'] $paramsObj['decision_agent']) $script:DecisionAgent
    $decisionStrategy = Coalesce (Coalesce $paramsObj['decisionStrategy'] $paramsObj['decision_strategy']) $script:DecisionStrategy
    $decisionServiceProvider = Coalesce (Coalesce $paramsObj['decisionServiceProvider'] (Coalesce $paramsObj['decisionApiProvider'] $paramsObj['decision_api_provider'])) $script:DecisionServiceProvider
    $decisionServiceModel = Coalesce (Coalesce $paramsObj['decisionServiceModel'] (Coalesce $paramsObj['decisionApiModel'] $paramsObj['decision_api_model'])) $script:DecisionServiceModel
    $decisionShipMinProbability = Coalesce (Coalesce $paramsObj['decisionShipMinProbability'] $paramsObj['decision_ship_min_probability']) $script:DecisionShipMinProbability
    $decisionReviseMinProbability = Coalesce (Coalesce $paramsObj['decisionReviseMinProbability'] $paramsObj['decision_revise_min_probability']) $script:DecisionReviseMinProbability
    $decisionTimeoutSeconds = Coalesce (Coalesce $paramsObj['decisionTimeoutSeconds'] $paramsObj['decision_timeout_seconds']) $script:DecisionTimeoutSeconds

    $adaptiveRaw = Coalesce $paramsObj['enableAdaptive'] $paramsObj['enable_adaptive']
    $enableAdaptive = if ($null -ne $adaptiveRaw -and $adaptiveRaw -ne '') { [bool]$adaptiveRaw } else { $false }
    $adaptiveStrategy = Coalesce (Coalesce $paramsObj['adaptiveStrategy'] $paramsObj['adaptive_strategy']) 'balanced'
    $currentProfile = Coalesce $paramsObj['profile'] ''
    $interactiveModeRun = [bool](Coalesce $paramsObj['i'] $false)
    $runMode = if ($interactiveModeRun) { 'interactive' } else { 'autonomous' }
    $maxAutonomousRetriesParam = [int](Coalesce $paramsObj['maxAutonomousRetries'] 3)

    if (-not $task) { return json-response -Id $Id -Error (mcp-error -Code -32602 -Message 'Task is required') }

    # --- Resume support for Handle-Run ---
    $resumeFromStageRun = ''
    $resumeFromIterationRun = 1
    $checkpointRun = Get-MonitorCheckpoint -SessionId $sessionId
    if ($checkpointRun -and $checkpointRun['status'] -eq 'interrupted') {
        $resumeFromStageRun = $checkpointRun['stage']
        $resumeFromIterationRun = [int]$checkpointRun['iteration']
        Clear-MonitorCheckpoint -SessionId $sessionId
    }
    if (-not $workerModel -or -not $workerProvider -or -not $reviewerModel -or -not $reviewerProvider) {
        return json-response -Id $Id -Error (mcp-error -Code -32602 -Message 'workerModel, workerProvider, reviewerModel, and reviewerProvider are required')
    }

    Set-Task -SessionId $sessionId -Task $task
    Set-Config -SessionId $sessionId -WorkerModel $workerModel -WorkerProvider $workerProvider -ReviewerModel $reviewerModel -ReviewerProvider $reviewerProvider -MaxIterations $maxIterations -CrossModelEnforced $crossModelEnforced -WorkerAgent $workerAgent -ReviewerAgent $reviewerAgent -WorkGuidelines $workGuidelines -ReviewGuidelines $reviewGuidelines -MonitorModel $monitorModel -MonitorProvider $monitorProvider -MonitorAgent $monitorAgent -InitialBackoff $initialBackoff -ThrottleDelay $throttleDelay -MaxRetries $maxRetries -DecisionModel $decisionModel -DecisionProvider $decisionProvider -DecisionAgent $decisionAgent -DecisionStrategy $decisionStrategy -DecisionServiceProvider $decisionServiceProvider -DecisionServiceModel $decisionServiceModel -DecisionShipMinProbability $decisionShipMinProbability -DecisionReviseMinProbability $decisionReviseMinProbability -DecisionTimeoutSeconds $decisionTimeoutSeconds

    if ($enableAdaptive) {
        if (-not $script:AdaptiveOrders.ContainsKey($adaptiveStrategy)) {
            $adaptiveStrategy = 'balanced'
        }
        if (-not $currentProfile) {
            $startHarness = Get-HarnessForAgent -Agent $workerAgent
            if (-not $startHarness) { $startHarness = 'nvidia/goose' }
            $currentProfile = "$startHarness|$($script:AdaptiveOrders[$adaptiveStrategy]['start'])"
        }
    }
    $feedback = ''

    for ($i = 1; $i -le $maxIterations; $i++) {
        if ($i -lt $resumeFromIterationRun) { continue }
        # --- MONITOR STAGE (wraps Work and Review; can interrupt and inject hints) ---
        $monitorWork = Invoke-HahaMonitorStage -SessionId $sessionId -Stage 'work' -Iteration $i -Task $task -Feedback $feedback -Guidelines $workGuidelines
        if ($monitorWork.interrupted) {
            if (-not $interactiveModeRun) {
                $resolved = $false
                for ($attempt = 1; $attempt -le $maxAutonomousRetriesParam; $attempt++) {
                    if ($enableAdaptive) {
                        $newProfile = Get-AdaptiveProfileSwitch -Strategy $adaptiveStrategy -Trigger 'resource' -CurrentProfile $currentProfile
                        if ($newProfile -and $newProfile -ne $currentProfile) {
                            $sw = Switch-AdaptiveProfile -SessionId $sessionId -NewProfile $newProfile -OldProfile $currentProfile
                            $currentProfile = $newProfile
                            $workerModel = $sw.workerModel; $workerProvider = $sw.workerProvider; $workerAgent = $sw.workerAgent
                            $reviewerModel = $sw.reviewerModel; $reviewerProvider = $sw.reviewerProvider; $reviewerAgent = $sw.reviewerAgent
                            $monitorModel = $sw.monitorModel; $monitorProvider = $sw.monitorProvider; $monitorAgent = $sw.monitorAgent
                            $maxIterations = $sw.maxIterations; $initialBackoff = $sw.initialBackoff; $throttleDelay = $sw.throttleDelay; $maxRetries = $sw.maxRetries
                            $resolved = $true
                            break
                        }
                    }
                    Add-HahaHint -SessionId $sessionId -Text "Proceed with the work despite the previous interrupt." -Type 'guidance' -Source 'autonomous-resolver' | Out-Null
                    $monitorWork = Invoke-HahaMonitorStage -SessionId $sessionId -Stage 'work' -Iteration $i -Task $task -Feedback $feedback -Guidelines $workGuidelines
                    if (-not $monitorWork.interrupted) { $resolved = $true; break }
                }
                if (-not $resolved) {
                    $status = Get-Status -SessionId $sessionId -MaxIterations $maxIterations
                    $result = [ordered]@{
                        success    = $false
                        interrupted = $true
                        message    = "AUTONOMOUS: Unresolved WORK-stage interrupt after $maxAutonomousRetriesParam attempts: $($monitorWork.reason)"
                        stage      = 'work'
                        reason     = $monitorWork.reason
                        hints      = $monitorWork.hintText
                        status     = $status
                        iterations = $i
                        blocked    = $true
                    }
                    return json-response -Id $Id -Result ([PSCustomObject]$result)
                }
                $monitorWork = Invoke-HahaMonitorStage -SessionId $sessionId -Stage 'work' -Iteration $i -Task $task -Feedback $feedback -Guidelines $workGuidelines
                if ($monitorWork.interrupted) {
                    $status = Get-Status -SessionId $sessionId -MaxIterations $maxIterations
                    $result = [ordered]@{
                        success    = $false
                        interrupted = $true
                        message    = "INTERRUPTED at the WORK stage: $($monitorWork.reason)"
                        stage      = 'work'
                        reason     = $monitorWork.reason
                        hints      = $monitorWork.hintText
                        status     = $status
                        iterations = $i
                    }
                    return json-response -Id $Id -Result ([PSCustomObject]$result)
                }
            } else {
                $status = Get-Status -SessionId $sessionId -MaxIterations $maxIterations
                $result = [ordered]@{
                    success    = $false
                    interrupted = $true
                    message    = "INTERRUPTED at the WORK stage: $($monitorWork.reason)"
                    stage      = 'work'
                    reason     = $monitorWork.reason
                    hints      = $monitorWork.hintText
                    status     = $status
                    iterations = $i
                }
                return json-response -Id $Id -Result ([PSCustomObject]$result)
            }
        }

        $workerOutput = Call-WorkerLlm -Task $task -Feedback $feedback -Iteration $i -SessionId $sessionId -WorkerModel $workerModel -WorkerProvider $workerProvider -WorkerAgent $workerAgent -WorkGuidelines $workGuidelines -IsExisting ($i -gt 1) -Hints $monitorWork.hintText

        if ($workerOutput -like 'RATE_LIMIT_EXCEEDED*' -or (-not $workerOutput)) {
            $workRateLimitResolvedRun = $false
            if (-not $interactiveModeRun) {
                for ($attempt = 1; $attempt -le $maxAutonomousRetriesParam; $attempt++) {
                    if ($enableAdaptive) {
                        $newProfile = Get-AdaptiveProfileSwitch -Strategy $adaptiveStrategy -Trigger 'resource' -CurrentProfile $currentProfile
                        if ($newProfile -and $newProfile -ne $currentProfile) {
                            $sw = Switch-AdaptiveProfile -SessionId $sessionId -NewProfile $newProfile -OldProfile $currentProfile
                            $currentProfile = $newProfile
                            $workerModel = $sw.workerModel; $workerProvider = $sw.workerProvider; $workerAgent = $sw.workerAgent
                            $reviewerModel = $sw.reviewerModel; $reviewerProvider = $sw.reviewerProvider; $reviewerAgent = $sw.reviewerAgent
                            $monitorModel = $sw.monitorModel; $monitorProvider = $sw.monitorProvider; $monitorAgent = $sw.monitorAgent
                            $maxIterations = $sw.maxIterations; $initialBackoff = $sw.initialBackoff; $throttleDelay = $sw.throttleDelay; $maxRetries = $sw.maxRetries
                        }
                    }
                    Add-HahaHint -SessionId $sessionId -Text "Retry the work after a rate limit." -Type 'guidance' -Source 'autonomous-resolver' | Out-Null
                    Start-Sleep -Seconds $initialBackoff
                    $workerOutput = Call-WorkerLlm -Task $task -Feedback $feedback -Iteration $i -SessionId $sessionId -WorkerModel $workerModel -WorkerProvider $workerProvider -WorkerAgent $workerAgent -WorkGuidelines $workGuidelines -IsExisting ($i -gt 1)
                    if (-not ($workerOutput -like 'RATE_LIMIT_EXCEEDED*') -and $workerOutput) { $workRateLimitResolvedRun = $true; break }
                }
            } elseif ($enableAdaptive) {
                $newProfile = Get-AdaptiveProfileSwitch -Strategy $adaptiveStrategy -Trigger 'resource' -CurrentProfile $currentProfile
                if ($newProfile -and $newProfile -ne $currentProfile) {
                    $sw = Switch-AdaptiveProfile -SessionId $sessionId -NewProfile $newProfile -OldProfile $currentProfile
                    $currentProfile = $newProfile
                    $workerModel = $sw.workerModel; $workerProvider = $sw.workerProvider; $workerAgent = $sw.workerAgent
                    $reviewerModel = $sw.reviewerModel; $reviewerProvider = $sw.reviewerProvider; $reviewerAgent = $sw.reviewerAgent
                    $monitorModel = $sw.monitorModel; $monitorProvider = $sw.monitorProvider; $monitorAgent = $sw.monitorAgent
                    $maxIterations = $sw.maxIterations; $initialBackoff = $sw.initialBackoff; $throttleDelay = $sw.throttleDelay; $maxRetries = $sw.maxRetries
                    $workerOutput = Call-WorkerLlm -Task $task -Feedback $feedback -Iteration $i -SessionId $sessionId -WorkerModel $workerModel -WorkerProvider $workerProvider -WorkerAgent $workerAgent -WorkGuidelines $workGuidelines -IsExisting ($i -gt 1)
                }
            }
            if (-not $workRateLimitResolvedRun -and ($workerOutput -like 'RATE_LIMIT_EXCEEDED*' -or (-not $workerOutput))) {
                Block-Iteration -SessionId $sessionId -Reason 'WORK PHASE FAILED - Rate limit or quota error from worker LLM'
                return json-response -Id $Id -Error (mcp-error -Code -32603 -Message 'WORK PHASE FAILED - Rate limit, quota error, or no output from worker')
            }
        }

        $workOutFile = Get-StateFile -SessionId $sessionId -FileName 'work.out'
        $workerOutput | Out-File -FilePath $workOutFile -Encoding UTF8

        $parsed = Parse-WorkerOutput -Output $workerOutput -OutputFile $workOutFile -MonitorModel $monitorModel -MonitorProvider $monitorProvider -MonitorAgent $monitorAgent -SessionId $sessionId
        $work = $parsed.work; $summary = $parsed.summary
        if (-not $work -or -not $summary) {
            return json-response -Id $Id -Error (mcp-error -Code -32603 -Message 'WORK PHASE FAILED - Could not parse output')
        }

        Set-Work -SessionId $sessionId -Work $work -Summary $summary -Iteration $i

        # --- MONITOR STAGE (wraps the Review stage) ---
        $monitorReview = Invoke-HahaMonitorStage -SessionId $sessionId -Stage 'review' -Iteration $i -Task $task -Work $work -Summary $summary -Feedback $feedback -Guidelines $reviewGuidelines
        if ($monitorReview.interrupted) {
            if (-not $interactiveModeRun) {
                $resolved = $false
                for ($attempt = 1; $attempt -le $maxAutonomousRetriesParam; $attempt++) {
                    if ($enableAdaptive) {
                        $newProfile = Get-AdaptiveProfileSwitch -Strategy $adaptiveStrategy -Trigger 'resource' -CurrentProfile $currentProfile
                        if ($newProfile -and $newProfile -ne $currentProfile) {
                            $sw = Switch-AdaptiveProfile -SessionId $sessionId -NewProfile $newProfile -OldProfile $currentProfile
                            $currentProfile = $newProfile
                            $workerModel = $sw.workerModel; $workerProvider = $sw.workerProvider; $workerAgent = $sw.workerAgent
                            $reviewerModel = $sw.reviewerModel; $reviewerProvider = $sw.reviewerProvider; $reviewerAgent = $sw.reviewerAgent
                            $monitorModel = $sw.monitorModel; $monitorProvider = $sw.monitorProvider; $monitorAgent = $sw.monitorAgent
                            $maxIterations = $sw.maxIterations; $initialBackoff = $sw.initialBackoff; $throttleDelay = $sw.throttleDelay; $maxRetries = $sw.maxRetries
                            $resolved = $true
                            break
                        }
                    }
                    Add-HahaHint -SessionId $sessionId -Text "Proceed with the review despite the previous interrupt." -Type 'guidance' -Source 'autonomous-resolver' | Out-Null
                    $monitorReview = Invoke-HahaMonitorStage -SessionId $sessionId -Stage 'review' -Iteration $i -Task $task -Work $work -Summary $summary -Feedback $feedback -Guidelines $reviewGuidelines
                    if (-not $monitorReview.interrupted) { $resolved = $true; break }
                }
                if (-not $resolved) {
                    $status = Get-Status -SessionId $sessionId -MaxIterations $maxIterations
                    $result = [ordered]@{
                        success    = $false
                        interrupted = $true
                        message    = "AUTONOMOUS: Unresolved REVIEW-stage interrupt after $maxAutonomousRetriesParam attempts: $($monitorReview.reason)"
                        stage      = 'review'
                        reason     = $monitorReview.reason
                        hints      = $monitorReview.hintText
                        status     = $status
                        iterations = $i
                        blocked    = $true
                    }
                    return json-response -Id $Id -Result ([PSCustomObject]$result)
                }
                $monitorReview = Invoke-HahaMonitorStage -SessionId $sessionId -Stage 'review' -Iteration $i -Task $task -Work $work -Summary $summary -Feedback $feedback -Guidelines $reviewGuidelines
                if ($monitorReview.interrupted) {
                    $status = Get-Status -SessionId $sessionId -MaxIterations $maxIterations
                    $result = [ordered]@{
                        success    = $false
                        interrupted = $true
                        message    = "INTERRUPTED at the REVIEW stage: $($monitorReview.reason)"
                        stage      = 'review'
                        reason     = $monitorReview.reason
                        hints      = $monitorReview.hintText
                        status     = $status
                        iterations = $i
                    }
                    return json-response -Id $Id -Result ([PSCustomObject]$result)
                }
            } else {
                $status = Get-Status -SessionId $sessionId -MaxIterations $maxIterations
                $result = [ordered]@{
                    success    = $false
                    interrupted = $true
                    message    = "INTERRUPTED at the REVIEW stage: $($monitorReview.reason)"
                    stage      = 'review'
                    reason     = $monitorReview.reason
                    hints      = $monitorReview.hintText
                    status     = $status
                    iterations = $i
                }
                return json-response -Id $Id -Result ([PSCustomObject]$result)
            }
        }

        $reviewResult = Invoke-HahaReview -Task $task -Work $work -Summary $summary -Feedback $feedback -Iteration $i -SessionId $sessionId -ReviewerModel $reviewerModel -ReviewerProvider $reviewerProvider -ReviewerAgent $reviewerAgent -ReviewGuidelines $reviewGuidelines -MonitorModel $monitorModel -MonitorProvider $monitorProvider -MonitorAgent $monitorAgent -IsExisting ($i -gt 1) -Hints $monitorReview.hintText

        if ($reviewResult.failed) {
            $reviewRateLimitResolvedRun = $false
            if (-not $interactiveModeRun) {
                for ($attempt = 1; $attempt -le $maxAutonomousRetriesParam; $attempt++) {
                    if ($enableAdaptive) {
                        $newProfile = Get-AdaptiveProfileSwitch -Strategy $adaptiveStrategy -Trigger 'resource' -CurrentProfile $currentProfile
                        if ($newProfile -and $newProfile -ne $currentProfile) {
                            $sw = Switch-AdaptiveProfile -SessionId $sessionId -NewProfile $newProfile -OldProfile $currentProfile
                            $currentProfile = $newProfile
                            $workerModel = $sw.workerModel; $workerProvider = $sw.workerProvider; $workerAgent = $sw.workerAgent
                            $reviewerModel = $sw.reviewerModel; $reviewerProvider = $sw.reviewerProvider; $reviewerAgent = $sw.reviewerAgent
                            $monitorModel = $sw.monitorModel; $monitorProvider = $sw.monitorProvider; $monitorAgent = $sw.monitorAgent
                            $maxIterations = $sw.maxIterations; $initialBackoff = $sw.initialBackoff; $throttleDelay = $sw.throttleDelay; $maxRetries = $sw.maxRetries
                        }
                    }
                    Add-HahaHint -SessionId $sessionId -Text "Retry the review after a rate limit." -Type 'guidance' -Source 'autonomous-resolver' | Out-Null
                    Start-Sleep -Seconds $initialBackoff
                    $reviewResult = Invoke-HahaReview -Task $task -Work $work -Summary $summary -Feedback $feedback -Iteration $i -SessionId $sessionId -ReviewerModel $reviewerModel -ReviewerProvider $reviewerProvider -ReviewerAgent $reviewerAgent -ReviewGuidelines $reviewGuidelines -MonitorModel $monitorModel -MonitorProvider $monitorProvider -MonitorAgent $monitorAgent -IsExisting ($i -gt 1) -Hints $monitorReview.hintText
                    if (-not $reviewResult.failed) { $reviewRateLimitResolvedRun = $true; break }
                }
            } elseif ($enableAdaptive) {
                $newProfile = Get-AdaptiveProfileSwitch -Strategy $adaptiveStrategy -Trigger 'resource' -CurrentProfile $currentProfile
                if ($newProfile -and $newProfile -ne $currentProfile) {
                    $sw = Switch-AdaptiveProfile -SessionId $sessionId -NewProfile $newProfile -OldProfile $currentProfile
                    $currentProfile = $newProfile
                    $workerModel = $sw.workerModel; $workerProvider = $sw.workerProvider; $workerAgent = $sw.workerAgent
                    $reviewerModel = $sw.reviewerModel; $reviewerProvider = $sw.reviewerProvider; $reviewerAgent = $sw.reviewerAgent
                    $monitorModel = $sw.monitorModel; $monitorProvider = $sw.monitorProvider; $monitorAgent = $sw.monitorAgent
                    $maxIterations = $sw.maxIterations; $initialBackoff = $sw.initialBackoff; $throttleDelay = $sw.throttleDelay; $maxRetries = $sw.maxRetries
                    $reviewResult = Invoke-HahaReview -Task $task -Work $work -Summary $summary -Feedback $feedback -Iteration $i -SessionId $sessionId -ReviewerModel $reviewerModel -ReviewerProvider $reviewerProvider -ReviewerAgent $reviewerAgent -ReviewGuidelines $reviewGuidelines -MonitorModel $monitorModel -MonitorProvider $monitorProvider -MonitorAgent $monitorAgent -IsExisting ($i -gt 1) -Hints $monitorReview.hintText
                }
            }
            if (-not $reviewRateLimitResolvedRun -and $reviewResult.failed) {
                Block-Iteration -SessionId $sessionId -Reason 'REVIEW PHASE FAILED - Rate limit or quota error from reviewer LLM'
                return json-response -Id $Id -Error (mcp-error -Code -32603 -Message 'REVIEW PHASE FAILED - Rate limit, quota error, or no output from reviewer')
            }
        }

        $reviewerOutput = $reviewResult.raw
        $decision = $reviewResult.decision; $feedback = $reviewResult.feedback
        if ($decision -ne 'SHIP' -and $decision -ne 'REVISE') {
            return json-response -Id $Id -Error (mcp-error -Code -32603 -Message ('REVIEW PHASE FAILED - Invalid decision: ' + $decision))
        }
        if ($reviewResult.blocked) {
            return json-response -Id $Id -Error (mcp-error -Code -32603 -Message ('REVIEW PHASE FAILED - ' + $reviewResult.fallbackReason))
        }

        Set-Review -SessionId $sessionId -Decision $decision -Feedback $feedback -Iteration $i

        # --- Decision Model Phase (goal tree node evaluation) ---
        $decisionParsed = Call-DecisionModel -Task $task -Work $work -Summary $summary -Feedback $feedback -Iteration $i -SessionId $sessionId -DecisionModel $decisionModel -DecisionProvider $decisionProvider -DecisionAgent $decisionAgent -DecisionStrategy $decisionStrategy -IsExisting $true
        $decisionModelResult = $decisionParsed.decision
        $decisionReasoning = $decisionParsed.reasoning
        $decisionChildNodes = $decisionParsed.childNodes
        Set-Decision -SessionId $sessionId -Decision $decisionModelResult -Reasoning $decisionReasoning -ChildNodes $decisionChildNodes -Iteration $i

        if ($decisionModelResult -eq 'COMPLETE') {
            $status = Get-Status -SessionId $sessionId -MaxIterations $maxIterations
            $result = [ordered]@{
                success    = $true
                message    = "COMPLETE after $i iteration(s)"
                status     = $status
                completed  = $true
                iterations = $i
            }
            return json-response -Id $Id -Result ([PSCustomObject]$result)
        }
        elseif ($decisionModelResult -eq 'REVISIT') {
            # Update task with decision info, continue
            $updatedTask = Update-TaskForRevisit -SessionId $sessionId -Task $task -Reasoning $decisionReasoning -ChildNodes $decisionChildNodes -Iteration $i
            $task = $updatedTask
            Set-Task -SessionId $sessionId -Task $task
            $feedback = $decisionReasoning

            if ($enableAdaptive) {
                $trigger = ''
                if (Test-QualityTrigger -WorkerOutput $workerOutput -ReviewerOutput $reviewerOutput -Feedback $feedback) { $trigger = 'quality' }
                elseif (Test-ResourceTrigger -WorkerOutput $workerOutput -ReviewerOutput $reviewerOutput -Feedback $feedback) { $trigger = 'resource' }
                $newProfile = if ($trigger) { Get-AdaptiveProfileSwitch -Strategy $adaptiveStrategy -Trigger $trigger -CurrentProfile $currentProfile } else { $null }
                if ($newProfile -and $newProfile -ne $currentProfile) {
                    $sw = Switch-AdaptiveProfile -SessionId $sessionId -NewProfile $newProfile -OldProfile $currentProfile
                    $currentProfile = $newProfile
                    $workerModel = $sw.workerModel; $workerProvider = $sw.workerProvider; $workerAgent = $sw.workerAgent
                    $reviewerModel = $sw.reviewerModel; $reviewerProvider = $sw.reviewerProvider; $reviewerAgent = $sw.reviewerAgent
                    $monitorModel = $sw.monitorModel; $monitorProvider = $sw.monitorProvider; $monitorAgent = $sw.monitorAgent
                    $maxIterations = $sw.maxIterations; $initialBackoff = $sw.initialBackoff; $throttleDelay = $sw.throttleDelay; $maxRetries = $sw.maxRetries
                }
            }
        }
        elseif ($decisionModelResult -eq 'INDETERMINATE') {
            # Insufficient information - add child nodes to gather more information
            $updatedTask = Update-TaskForRevisit -SessionId $sessionId -Task $task -Reasoning $decisionReasoning -ChildNodes $decisionChildNodes -Iteration $i
            $task = $updatedTask
            Set-Task -SessionId $sessionId -Task $task
            $feedback = $decisionReasoning

            if ($enableAdaptive) {
                $trigger = ''
                if (Test-QualityTrigger -WorkerOutput $workerOutput -ReviewerOutput $reviewerOutput -Feedback $feedback) { $trigger = 'quality' }
                elseif (Test-ResourceTrigger -WorkerOutput $workerOutput -ReviewerOutput $reviewerOutput -Feedback $feedback) { $trigger = 'resource' }
                $newProfile = if ($trigger) { Get-AdaptiveProfileSwitch -Strategy $adaptiveStrategy -Trigger $trigger -CurrentProfile $currentProfile } else { $null }
                if ($newProfile -and $newProfile -ne $currentProfile) {
                    $sw = Switch-AdaptiveProfile -SessionId $sessionId -NewProfile $newProfile -OldProfile $currentProfile
                    $currentProfile = $newProfile
                    $workerModel = $sw.workerModel; $workerProvider = $sw.workerProvider; $workerAgent = $sw.workerAgent
                    $reviewerModel = $sw.reviewerModel; $reviewerProvider = $sw.reviewerProvider; $reviewerAgent = $sw.reviewerAgent
                    $monitorModel = $sw.monitorModel; $monitorProvider = $sw.monitorProvider; $monitorAgent = $sw.monitorAgent
                    $maxIterations = $sw.maxIterations; $initialBackoff = $sw.initialBackoff; $throttleDelay = $sw.throttleDelay; $maxRetries = $sw.maxRetries
                }
            }
        }

    }

    $status = Get-Status -SessionId $sessionId -MaxIterations $maxIterations
    $result = [ordered]@{
        success = $false
        message = "Max iterations ($maxIterations) reached"
        status  = $status
        shipped = $false
    }
    return json-response -Id $Id -Result ([PSCustomObject]$result)
}

function global:Handle-ListTools {
    param($Id)
    $tools = @(
        @{
            name        = 'Haha_initialize'
            description = 'Initialize a new Headless Agentic Harness Adapter session with a task, model configuration, and guidelines'
            inputSchema = @{
                type       = 'object'
                properties = @{
                    sessionId                = @{ type = 'string'; description = "Unique session identifier (default: 'default')" }
                    task                     = @{ type = 'string'; description = 'The task or feature description for the worker to implement' }
                    maxIterations            = @{ type = 'integer'; description = 'Maximum number of iterations (-1 for unlimited, default: 10)' }
                    workerModel              = @{ type = 'string'; description = "Worker LLM model name (e.g., 'claude-3-5-sonnet')" }
                    workerProvider           = @{ type = 'string'; description = 'Worker provider (anthropic, openai, google, microsoft, opencode, openrouter, nvidia, bifrost, groq)' }
                    workerAgent              = @{ type = 'string'; description = "Worker agent CLI (goose, claude, codex, agy, copilot, opencode, oh-my-pi, codewhale, default: 'goose')" }
                    reviewerModel            = @{ type = 'string'; description = "Reviewer LLM model name (e.g., 'gpt-4o')" }
                    reviewerProvider         = @{ type = 'string'; description = 'Reviewer provider (anthropic, openai, google, microsoft, opencode, openrouter, nvidia, bifrost, groq)' }
                    reviewerAgent            = @{ type = 'string'; description = "Reviewer agent CLI (goose, claude, codex, agy, copilot, opencode, oh-my-pi, codewhale, default: 'goose')" }
                    monitorModel             = @{ type = 'string'; description = 'Monitoring agent model name (fallback supervisor)' }
                    monitorProvider          = @{ type = 'string'; description = 'Monitoring agent provider (anthropic, openai, google, microsoft, opencode, openrouter, nvidia, bifrost, groq)' }
                    monitorAgent             = @{ type = 'string'; description = "Monitoring agent CLI (goose, claude, codex, agy, copilot, opencode, oh-my-pi, codewhale, default: 'goose')" }
                    crossModelReviewEnforced = @{ type = 'boolean'; description = 'Enforce cross-model review validation between worker and reviewer (default: true)' }
                    workGuidelines           = @{ type = 'string'; description = 'Path to work recipe or guidelines file' }
                    reviewGuidelines         = @{ type = 'string'; description = 'Path to review recipe or guidelines file' }
                    i                           = @{ type = 'boolean'; description = 'Interactive mode (default: autonomous). When absent, the loop auto-resolves blockers.' }
                    maxAutonomousRetries       = @{ type = 'integer'; description = 'Max auto-resolution attempts in autonomous mode (default: 3)' }
                }
                required   = @('task')
            }
        },
        @{
            name        = 'Haha_get_task'
            description = 'Get the current task for the worker phase'
            inputSchema = @{
                type       = 'object'
                properties = @{
                    sessionId = @{ type = 'string'; description = "Session ID (default: 'default')" }
                }
            }
        },
        @{
            name        = 'Haha_submit_work'
            description = 'Submit work results and summary from worker phase'
            inputSchema = @{
                type       = 'object'
                properties = @{
                    sessionId = @{ type = 'string'; description = "Session ID (default: 'default')" }
                    work      = @{ type = 'string'; description = 'Complete work output / implementation' }
                    summary   = @{ type = 'string'; description = 'Summary of changes made' }
                    iteration = @{ type = 'integer'; description = 'Current iteration number' }
                }
                required   = @('work', 'summary', 'iteration')
            }
        },
        @{
            name        = 'Haha_get_work'
            description = "Get worker's submitted work for reviewer phase"
            inputSchema = @{
                type       = 'object'
                properties = @{
                    sessionId = @{ type = 'string'; description = "Session ID (default: 'default')" }
                }
            }
        },
        @{
            name        = 'Haha_submit_review'
            description = 'Submit review decision (SHIP or REVISE) with feedback'
            inputSchema = @{
                type       = 'object'
                properties = @{
                    sessionId = @{ type = 'string'; description = "Session ID (default: 'default')" }
                    decision  = @{ type = 'string'; enum = @('SHIP', 'REVISE'); description = 'Review decision: SHIP to approve, REVISE to request changes' }
                    feedback  = @{ type = 'string'; description = 'Actionable feedback for revision (required if decision is REVISE)' }
                    iteration = @{ type = 'integer'; description = 'Current iteration number' }
                }
                required   = @('decision', 'iteration')
            }
        },
        @{
            name        = 'Haha_get_feedback'
            description = 'Get reviewer feedback for next iteration'
            inputSchema = @{
                type       = 'object'
                properties = @{
                    sessionId = @{ type = 'string'; description = "Session ID (default: 'default')" }
                }
            }
        },
        @{
            name        = 'Haha_decide'
            description = 'Evaluate the goal-tree node using the decision model: COMPLETE, REVISIT, or INDETERMINATE'
            inputSchema = @{
                type       = 'object'
                properties = @{
                    sessionId = @{ type = 'string'; description = "Session ID (default: 'default')" }
                    task      = @{ type = 'string'; description = 'Current task description (goal-tree node)' }
                    work      = @{ type = 'string'; description = "Worker's submitted work (optional)" }
                    summary   = @{ type = 'string'; description = 'Worker''s summary (optional)' }
                    feedback  = @{ type = 'string'; description = 'Reviewer feedback (optional)' }
                    iteration = @{ type = 'integer'; description = 'Current iteration number' }
                }
                required   = @('iteration')
            }
        },
        @{
            name        = 'Haha_add_hint'
            description = 'Add a hint to the session. Hints are injected into the next Work and Review stages (agentic workflows with interrupts and hints)'
            inputSchema = @{
                type       = 'object'
                properties = @{
                    sessionId = @{ type = 'string'; description = "Session ID (default: 'default')" }
                    text      = @{ type = 'string'; description = 'The hint text to inject as contextual guidance' }
                    type      = @{ type = 'string'; enum = @('constraint', 'preference', 'guidance'); description = 'Hint kind (default: guidance)' }
                    source    = @{ type = 'string'; description = "Where the hint came from (default: 'manual')" }
                }
                required   = @('text')
            }
        },
        @{
            name        = 'Haha_harness_adapter_run'
            description = 'Run the Headless Agentic Harness Adapter using a harness catalog key. Resolves worker/reviewer/monitor models+providers+agents from the dynamic harness catalog and executes the full Worker/Reviewer loop autonomously.'
            inputSchema = @{
                type       = 'object'
                properties = @{
                    sessionId = @{ type = 'string'; description = "Session ID (default: auto-generated)" }
                    task      = @{ type = 'string'; description = 'Task description to accomplish' }
                    harness   = @{ type = 'string'; description = "Harness key from the catalog (e.g. 'bifrost/goose/nvidia', 'anthropic/claude-code'). Defaults to 'anthropic/claude-code'" }
                    maxIterations = @{ type = 'integer'; description = 'Maximum number of iterations (default: 10)' }
                    maxAutonomousRetries = @{ type = 'integer'; description = 'Max auto-resolution attempts in autonomous mode (default: 3)' }
                    tier = @{ type = 'string'; description = 'Model tier: lite, pro, or ultra (default: ultra)' }
                    workGuidelines = @{ type = 'string'; description = 'Path to work recipe or guidelines file' }
                    reviewGuidelines = @{ type = 'string'; description = 'Path to review recipe or guidelines file' }
                }
                required   = @('task')
            }
        },
        @{
            name        = 'Haha_harness_adapter_mixed_mode'
            description = 'Run the Headless Agentic Harness Adapter using multiple harness catalog keys concurrently. Resolves worker/reviewer/monitor models+providers+agents for each harness and executes multiple Worker/Reviewer loops in parallel.'
            inputSchema = @{
                type       = 'object'
                properties = @{
                    sessionIdPrefix = @{ type = 'string'; description = 'Session ID prefix (default: auto-generated)' }
                    task      = @{ type = 'string'; description = 'Task description to accomplish' }
                    harnesses   = @{ type = 'array'; items = @{ type = 'string' }; description = 'Array of harness keys (e.g. ["bifrost/goose/enterprise-closed", "bifrost/codewhale/openrouter", "google/antigravity"])' }
                    maxIterations = @{ type = 'integer'; description = 'Maximum number of iterations per harness (default: 10)' }
                    maxAutonomousRetries = @{ type = 'integer'; description = 'Max auto-resolution attempts per harness (default: 3)' }
                    tier = @{ type = 'string'; description = 'Model tier for every harness: lite, pro, or ultra (default: ultra)' }
                    maxParallel = @{ type = 'integer'; description = 'Maximum concurrent harness runs; 0 means unlimited (default: 0)' }
                    timeoutSeconds = @{ type = 'integer'; description = 'Per-harness timeout in seconds; 0 means no timeout (default: 0)' }
                    workGuidelines = @{ type = 'string'; description = 'Path to work recipe or guidelines file' }
                    reviewGuidelines = @{ type = 'string'; description = 'Path to review recipe or guidelines file' }
                }
                required   = @('task')
            }
        },
        @{
            name        = 'Haha_pool_run'
            description = 'Run a pool of heterogeneous agent harnesses over a task DAG manifest. Creates one git worktree per task, runs Worker/Reviewer loops or workCommand tasks concurrently, merges completed work strictly sequentially into the base branch with an optional test gate, requeues conflicts and failed tests back to worker instances, propagates blocked dependents, and records an Agent Action Capsule evidence ledger with a signed checkpoint.'
            inputSchema = @{
                type       = 'object'
                properties = @{
                    manifest     = @{ type = 'object'; description = 'Pool task manifest: {tasks: [{id, prompt, dependsOn, harness, workCommand, files, testCommand}], testCommand}' }
                    manifestPath = @{ type = 'string'; description = 'Path to a pool task manifest JSON file (alternative to inline manifest)' }
                    instances    = @{ type = 'array'; items = @{ }; description = 'Array of pool instances: harness keys or {id, harness, tier} objects' }
                    repoPath     = @{ type = 'string'; description = 'Path to the target git repository (default: current directory)' }
                    baseBranch   = @{ type = 'string'; description = 'Base branch to merge into (default: current branch)' }
                    maxAttemptsPerTask = @{ type = 'integer'; description = 'Max requeue attempts per task before it is marked failed (default: 3)' }
                    maxParallel  = @{ type = 'integer'; description = 'Maximum concurrent worker instances; 0 means unlimited (default: 0)' }
                    poolTimeoutSeconds = @{ type = 'integer'; description = 'Whole-pool timeout in seconds; 0 means no timeout (default: 0)' }
                    maxIterations = @{ type = 'integer'; description = 'Maximum iterations per Worker/Reviewer loop (default: 10)' }
                    maxAutonomousRetries = @{ type = 'integer'; description = 'Max auto-resolution attempts per task (default: 3)' }
                    tier         = @{ type = 'string'; description = 'Default model tier for instances without an explicit tier: lite, pro, or ultra (default: ultra)' }
                    workGuidelines = @{ type = 'string'; description = 'Path to work recipe or guidelines file for LLM tasks' }
                    reviewGuidelines = @{ type = 'string'; description = 'Path to review recipe or guidelines file for LLM tasks' }
                    testCommand  = @{ type = 'string'; description = 'Pool-wide merge gate command; per-task testCommand takes precedence' }
                    allowDirty   = @{ type = 'boolean'; description = 'Allow running in a dirty repository (default: false)' }
                    keepWorktrees = @{ type = 'boolean'; description = 'Keep task worktrees after successful merges (default: false)' }
                }
            }
        },
        @{
            name        = 'Haha_pool_status'
            description = 'Get the status of a task pool run including per-task states, instance states, merge queue, and Agent Action Capsule verification (hash chain integrity plus the Ed25519 checkpoint signature when openssl is available).'
            inputSchema = @{
                type       = 'object'
                properties = @{
                    poolId        = @{ type = 'string'; description = 'Pool ID to inspect (default: most recent pool)' }
                    verifyCapsules = @{ type = 'boolean'; description = 'Verify the capsule ledger chain and checkpoint signature (default: true)' }
                }
            }
        },
        @{
            name        = 'Haha_resume'
            description = 'Resume an interrupted Headless Agentic Harness Adapter session. Reads the monitor checkpoint and continues the loop from the interrupted stage/iteration (agentic workflows with interrupts and hints)'
            inputSchema = @{
                type       = 'object'
                properties = @{
                    sessionId = @{ type = 'string'; description = "Session ID (default: 'default')" }
                    i         = @{ type = 'boolean'; description = 'Interactive mode (default: autonomous). When absent, the loop auto-resolves blockers.' }
                    maxAutonomousRetries = @{ type = 'integer'; description = 'Max auto-resolution attempts in autonomous mode (default: 3)' }
                }
            }
        },

        @{
            name        = 'Haha_get_status'
            description = 'Get current session status, phase, iteration, and configuration'
            inputSchema = @{
                type       = 'object'
                properties = @{
                    sessionId = @{ type = 'string'; description = "Session ID (default: 'default')" }
                }
            }
        },
        @{
            name        = 'Haha_get_config'
            description = 'Get worker, reviewer, and monitor configuration for a session'
            inputSchema = @{
                type       = 'object'
                properties = @{
                    sessionId = @{ type = 'string'; description = "Session ID (default: 'default')" }
                }
            }
        },
        @{
            name        = 'Haha_reset'
            description = 'Reset and clear all state and history for a session'
            inputSchema = @{
                type       = 'object'
                properties = @{
                    sessionId = @{ type = 'string'; description = "Session ID (default: 'default')" }
                }
            }
        },
        @{
            name        = 'Haha_block'
            description = 'Block the current iteration with a reason'
            inputSchema = @{
                type       = 'object'
                properties = @{
                    sessionId = @{ type = 'string'; description = "Session ID (default: 'default')" }
                    reason    = @{ type = 'string'; description = 'Reason why the loop cannot proceed' }
                }
                required   = @('reason')
            }
        },
        @{
            name        = 'Haha_run'
            description = 'Run complete automated Headless Agentic Harness Adapter (initialization -> orchestration -> execution -> state management)'
            inputSchema = @{
                type       = 'object'
                properties = @{
                    sessionId                = @{ type = 'string'; description = "Session ID (default: 'default')" }
                    task                     = @{ type = 'string'; description = 'Task description to accomplish' }
                    maxIterations            = @{ type = 'integer'; description = 'Maximum number of iterations (-1 for unlimited, default: 10)' }
                    workerModel              = @{ type = 'string'; description = 'Worker model name' }
                    workerProvider           = @{ type = 'string'; description = 'Worker provider (anthropic, openai, google, microsoft, opencode, openrouter, nvidia, bifrost, groq)' }
                    workerAgent              = @{ type = 'string'; description = "Worker agent CLI (goose, claude, codex, agy, copilot, opencode, oh-my-pi, codewhale, default: 'goose')" }
                    reviewerModel            = @{ type = 'string'; description = 'Reviewer model name' }
                    reviewerProvider         = @{ type = 'string'; description = 'Reviewer provider (anthropic, openai, google, microsoft, opencode, openrouter, nvidia, bifrost, groq)' }
                    reviewerAgent            = @{ type = 'string'; description = "Reviewer agent CLI (goose, claude, codex, agy, copilot, opencode, oh-my-pi, codewhale, default: 'goose')" }
                    monitorModel             = @{ type = 'string'; description = 'Monitor model name' }
                    monitorProvider          = @{ type = 'string'; description = 'Monitor provider' }
                    monitorAgent             = @{ type = 'string'; description = "Monitor agent CLI (goose, claude, codex, agy, copilot, opencode, oh-my-pi, codewhale, default: 'goose')" }
                    crossModelReviewEnforced = @{ type = 'boolean'; description = 'Enforce cross-model review validation (default: true)' }
                    workGuidelines           = @{ type = 'string'; description = 'Path to work recipe or guidelines file' }
                    reviewGuidelines         = @{ type = 'string'; description = 'Path to review recipe or guidelines file' }
                    enableAdaptive           = @{ type = 'boolean'; description = 'Enable adaptive profile switching (default: false)' }
                    adaptiveStrategy         = @{ type = 'string'; enum = @('quality', 'price', 'balanced'); description = 'Adaptive switching strategy (default: balanced)' }
                    profile                  = @{ type = 'string'; description = "Profile spec for adaptive switching: harness name or harness|tier (e.g. 'nvidia/goose|pro')" }
                    i                           = @{ type = 'boolean'; description = 'Interactive mode (default: autonomous). When absent, the loop auto-resolves blockers.' }
                    maxAutonomousRetries       = @{ type = 'integer'; description = 'Max auto-resolution attempts in autonomous mode (default: 3)' }
                }
                required   = @('task', 'workerModel', 'workerProvider', 'reviewerModel', 'reviewerProvider')
            }
        }
        @{
            name        = 'Haha_list_harnesses'
            description = 'List all AI harnesses available in the dynamic model catalog'
            inputSchema = @{
                type       = 'object'
                properties = @{}
            }
        }
        @{
            name        = 'Haha_get_models'
            description = 'Get the available models for a given AI harness (model, provider and tier)'
            inputSchema = @{
                type       = 'object'
                properties = @{
                    harness = @{ type = 'string'; description = "Harness name (anthropic/claude-code, openai/codex, google/antigravity, microsoft/copilot, opencode/opencode, openrouter/oh-my-pi, nvidia/codewhale, bifrost/codewhale, nvidia/goose, bifrost/goose)" }
                }
                required   = @('harness')
            }
        }
    )
    $result = [ordered]@{ tools = $tools }
    return json-response -Id $Id -Result ([PSCustomObject]$result)
}

function Handle-ListHarnesses {
    param($Id, $Params)
    $harnesses = @($script:HarnessModelCatalog.Keys | Sort-Object)
    $aliases = @($script:HarnessAliases.Keys | Sort-Object | ForEach-Object {
        [ordered]@{ alias = $_; harness = $script:HarnessAliases[$_] }
    })
    $providers = @($script:ProviderCatalog.Keys | Sort-Object | ForEach-Object {
        $p = $script:ProviderCatalog[$_]
        $dpId = Get-DecisionProviderIdForCatalogProvider $_
        [ordered]@{
            provider       = $_
            decisionProvider = if ($dpId) { $dpId } else { $null }
            apiKeyEnv      = $p.apiKeyEnv
            baseUrl        = $p.baseUrl
            cli            = $p.cli
            apiFamily      = $p.apiFamily
            decisionsUrl   = $p.decisionsUrl
            decisionsModel = $p.decisionsModel
            docs           = $p.docs
        }
    })
    $compatibility = @($script:DecisionCompatibility.Keys | Sort-Object | ForEach-Object {
        $entry = $script:DecisionCompatibility[$_]
        [ordered]@{
            agent = $_
            decisionProviders = $entry.decisionProviders
            aiProviders = $entry.aiProviders
            defaultDecisionProvider = $entry.defaultDecisionProvider
        }
    })
    $result = [ordered]@{
        success   = $true
        harnesses = $harnesses
        count     = $harnesses.Count
        aliases   = $aliases
        providers = $providers
        decisionCompatibility = $compatibility
    }
    return json-response -Id $Id -Result ([PSCustomObject]$result)
}

function Handle-GetModels {
    param($Id, $Params)
    $paramsObj = JsonToDict $Params
    $harness = Coalesce (Coalesce $paramsObj['harness'] $paramsObj['agent']) ''
    if (-not $harness) {
        return json-response -Id $Id -Error (mcp-error -Code -32602 -Message 'Harness parameter is required')
    }
    $resolvedHarness = Resolve-HarnessName -Harness $harness
    if (-not $resolvedHarness) {
        $available = ($script:HarnessModelCatalog.Keys | Sort-Object) -join ', '
        return json-response -Id $Id -Error (mcp-error -Code -32602 -Message "Unknown harness: $harness. Available: $available")
    }
    $models = @($script:HarnessModelCatalog[$resolvedHarness] | ForEach-Object {
        [ordered]@{ model = $_.model; provider = $_.provider; tier = $_.tier }
    })
    $result = [ordered]@{
        success = $true
        harness = $resolvedHarness
        models  = $models
        count   = $models.Count
    }
    return json-response -Id $Id -Result ([PSCustomObject]$result)
}

function Invoke-HahaToolDispatch {
    param($Id, [string]$ToolName, $ToolArgs)
    switch -Regex ($ToolName) {
        '^Haha_initialize$'    { return Handle-Initialize   -Id $Id -Params $ToolArgs }
        '^Haha_get_task$'      { return Handle-GetTask      -Id $Id -Params $ToolArgs }
        '^Haha_submit_work$'   { return Handle-SubmitWork   -Id $Id -Params $ToolArgs }
        '^Haha_get_work$'      { return Handle-GetWork      -Id $Id -Params $ToolArgs }
        '^Haha_submit_review$' { return Handle-SubmitReview -Id $Id -Params $ToolArgs }
        '^Haha_get_feedback$'  { return Handle-GetFeedback  -Id $Id -Params $ToolArgs }
        '^Haha_decide$'    { return Handle-Decide    -Id $Id -Params $ToolArgs }
        '^Haha_add_hint$'  { return Handle-AddHint   -Id $Id -Params $ToolArgs }
'^Haha_resume$'    { return Handle-Resume    -Id $Id -Params $ToolArgs }
'^Haha_harness_adapter_run$' { return Handle-HarnessAdapterRun -Id $Id -Params $ToolArgs }
'^Haha_harness_adapter_mixed_mode$' { return Handle-HarnessAdapterMixedMode -Id $Id -Params $ToolArgs }
        '^Haha_pool_run$' {
            if (-not (Get-Command 'Handle-PoolRun' -ErrorAction SilentlyContinue)) {
                $poolRunnerPath = Join-Path $script:ScriptDir 'pool-runner.ps1'
                if (Test-Path $poolRunnerPath) { . $poolRunnerPath }
            }
            return Handle-PoolRun -Id $Id -Params $ToolArgs
        }
        '^Haha_pool_status$' {
            if (-not (Get-Command 'Handle-PoolStatus' -ErrorAction SilentlyContinue)) {
                $poolRunnerPath = Join-Path $script:ScriptDir 'pool-runner.ps1'
                if (Test-Path $poolRunnerPath) { . $poolRunnerPath }
            }
            return Handle-PoolStatus -Id $Id -Params $ToolArgs
        }
        '^Haha_get_status$'    { return Handle-GetStatus    -Id $Id -Params $ToolArgs }
        '^Haha_get_config$'    { return Handle-GetConfig    -Id $Id -Params $ToolArgs }
        '^Haha_reset$'         { return Handle-Reset        -Id $Id -Params $ToolArgs }
        '^Haha_block$'         { return Handle-Block        -Id $Id -Params $ToolArgs }
        '^Haha_run$'           { return Handle-Run          -Id $Id -Params $ToolArgs }
        '^Haha_list_harnesses$' { return Handle-ListHarnesses -Id $Id -Params $ToolArgs }
        '^Haha_get_models$'     { return Handle-GetModels     -Id $Id -Params $ToolArgs }
        default {
            return json-response -Id $Id -Error (mcp-error -Code -32601 -Message "Unknown tool: $ToolName")
        }
    }
}

function global:Handle-ToolsCall {
    param($Id, [System.Collections.IDictionary]$Params = @{})
    $toolName = if ($null -ne $Params -and $Params.Contains('name')) { [string]$Params['name'] } else { '' }
    $toolArgs = if ($null -ne $Params -and $Params.Contains('arguments') -and $null -ne $Params['arguments']) {
        JsonToDict $Params['arguments']
    }
    else {
        @{}
    }
    return Invoke-HahaToolDispatch -Id $Id -ToolName $toolName -ToolArgs $toolArgs
}

function global:Invoke-McpCustomMethod {
    param($Id, [string]$Method, [System.Collections.IDictionary]$Params = @{}, [bool]$IsNotification = $false)
    if ($Method -match '^Haha_') {
        return Invoke-HahaToolDispatch -Id $Id -ToolName $Method -ToolArgs $Params
    }
    if (-not $IsNotification -and $null -ne $Id -and $Id -ne 'null' -and [string]$Id -ne '') {
        return json-response -Id $Id -Error (mcp-error -Code -32601 -Message "Method not found: $Method")
    }
    return $null
}

# =============================================================================
# MAIN ENTRY POINT
# =============================================================================
# MCP stdio must stream from an open stdin rather than wait for EOF.
# When HAHA_NO_MAIN=1 is set the file can be dot-sourced for its functions only
# (used by the headless adapter workers and the test suites).
if ($env:HAHA_NO_MAIN -eq '1') {
    return
}
if ($args.Count -eq 0) {
    Start-McpServer
    exit 0
}
elseif ($args[0] -eq '--stdio') {
    Start-McpServer -Transport 'stdio'
    exit 0
}
elseif ($args[0] -eq '--http' -or $args[0] -eq '--streamable-http') {
    $port = 8080
    $hostName = '127.0.0.1'
    for ($i = 1; $i -lt $args.Count; $i++) {
        if ($args[$i] -eq '--port' -and ($i + 1) -lt $args.Count) { $port = [int]$args[++$i] }
        elseif ($args[$i] -eq '--host' -and ($i + 1) -lt $args.Count) { $hostName = [string]$args[++$i] }
    }
    Start-McpServer -Transport 'streamable-http' -HostName $hostName -Port $port
    exit 0
}
else {
    $script:ScriptArgs = $args
    Run-Cli
    exit 0
}



