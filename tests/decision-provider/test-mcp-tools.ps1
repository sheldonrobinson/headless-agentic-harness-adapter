# End-to-end MCP checks for the decision-provider layer (PowerShell):
# tool inventory, Haha_add_hint, get_status exposure and the unchanged
# Haha_submit_review contract.
#
# Usage: pwsh -NoProfile -ExecutionPolicy Bypass -File tests/decision-provider/test-mcp-tools.ps1

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$testDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$repoRoot = (Resolve-Path (Join-Path $testDir '..\..')).Path
$script = Join-Path $repoRoot 'bin\haha.ps1'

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

function Invoke-Mcp {
    param([string[]]$Requests)
    $input = ($Requests -join "`n") + "`n"
    $out = $input | & pwsh -NoProfile -ExecutionPolicy Bypass -File $script --stdio 2>$null
    return @($out | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json })
}

$stateBase = Join-Path ([System.IO.Path]::GetTempPath()) ("Haha-mcp-" + [System.Guid]::NewGuid().ToString('N').Substring(0, 8))
$env:HAHA_STATE_BASE = $stateBase
$session = 'mcp-test-session'

Write-Host '== powershell mcp decision layer =='

$responses = Invoke-Mcp -Requests @(
    '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}',
    '{"jsonrpc":"2.0","method":"notifications/initialized"}',
    ('{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"Haha_initialize","arguments":{"sessionId":"' + $session + '","task":"demo task","workerModel":"wm","workerProvider":"wp","reviewerModel":"rm","reviewerProvider":"rp","decisionServiceProvider":"gemini","decisionServiceModel":"gemini-decision-1","decisionShipMinProbability":"0.95","decisionReviseMinProbability":"0.80","decisionTimeoutSeconds":"30"}}}'),
    ('{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"Haha_add_hint","arguments":{"sessionId":"' + $session + '","text":"Prefer small diffs","type":"guidance"}}}'),
    ('{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"Haha_get_status","arguments":{"sessionId":"' + $session + '"}}}'),
    ('{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"Haha_get_config","arguments":{"sessionId":"' + $session + '"}}}')
)

$init = $responses | Where-Object { $_.id -eq 2 } | Select-Object -First 1
Assert-Eq 'initialize succeeded' 'true' $init.result.success
Assert-Eq 'initialize decision ship threshold' '0.95' $init.result.status.decisionShipMinProbability
Assert-Eq 'initialize decision service provider' 'gemini' $init.result.status.decisionServiceProvider
Assert-Eq 'initialize decision service model' 'gemini-decision-1' $init.result.status.decisionServiceModel

$hint = $responses | Where-Object { $_.id -eq 3 } | Select-Object -First 1
Assert-Eq 'add_hint succeeded' 'true' $hint.result.success
Assert-Eq 'add_hint text' 'Prefer small diffs' $hint.result.hint.text
Assert-Eq 'add_hint pending count' '1' @($hint.result.pendingHints).Count

$status = $responses | Where-Object { $_.id -eq 4 } | Select-Object -First 1
Assert-Eq 'status pending hints' '1' @($status.result.pendingHints).Count
Assert-Eq 'status monitor checkpoint' $null $status.result.monitorCheckpoint
Assert-Eq 'status decision service provider' 'gemini' $status.result.decisionServiceProvider
Assert-Eq 'status last decision service' $null $status.result.lastDecisionService

$config = $responses | Where-Object { $_.id -eq 5 } | Select-Object -First 1
Assert-Eq 'config decision service model' 'gemini-decision-1' $config.result.config.decisionServiceModel
Assert-Eq 'config decision service provider' 'gemini' $config.result.config.decisionServiceProvider
Assert-Eq 'config ship min probability' '0.95' $config.result.config.decisionShipMinProbability

# Haha_submit_review keeps its original contract: REVISE requires feedback
$reviewResponses = Invoke-Mcp -Requests @(
    '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}',
    '{"jsonrpc":"2.0","method":"notifications/initialized"}',
    ('{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"Haha_submit_review","arguments":{"sessionId":"' + $session + '","decision":"REVISE","feedback":"","iteration":1}}}')
)
$review = $reviewResponses | Where-Object { $_.id -eq 2 } | Select-Object -First 1
Assert-Eq 'submit_review REVISE without feedback is rejected' $true ($null -ne $review.error)

# The harness catalog was refreshed from the adapter list; the MCP tools expose
# the canonical harnesses, the legacy aliases and the provider catalog.
$catalogResponses = Invoke-Mcp -Requests @(
    '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}',
    '{"jsonrpc":"2.0","method":"notifications/initialized"}',
    '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"Haha_list_harnesses","arguments":{}}}',
    '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"Haha_get_models","arguments":{"harness":"anthropic/claude"}}}',
    '{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"Haha_get_models","arguments":{"harness":"nope/nope"}}}',
    '{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"Haha_get_models","arguments":{"harness":"nvidia/goose"}}}',
    '{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"Haha_get_models","arguments":{"harness":"bifrost/codewhale/enterprise-open"}}}'
)
$harnesses = $catalogResponses | Where-Object { $_.id -eq 2 } | Select-Object -First 1
$aliasModels = $catalogResponses | Where-Object { $_.id -eq 3 } | Select-Object -First 1
$unknownHarness = $catalogResponses | Where-Object { $_.id -eq 4 } | Select-Object -First 1
$familyAliasModels = $catalogResponses | Where-Object { $_.id -eq 5 } | Select-Object -First 1
$familyModels = $catalogResponses | Where-Object { $_.id -eq 6 } | Select-Object -First 1

Assert-Eq 'list_harnesses succeeded' 'true' $harnesses.result.success
Assert-Eq 'list_harnesses count' '61' $harnesses.result.count
Assert-True 'list_harnesses has google/antigravity' ($harnesses.result.harnesses -contains 'google/antigravity')
Assert-True 'list_harnesses has openrouter/oh-my-pi/openrouter' ($harnesses.result.harnesses -contains 'openrouter/oh-my-pi/openrouter')
Assert-True 'list_harnesses has nvidia/goose/nvidia' ($harnesses.result.harnesses -contains 'nvidia/goose/nvidia')
Assert-True 'list_harnesses has bifrost/oh-my-pi/professional-open' ($harnesses.result.harnesses -contains 'bifrost/oh-my-pi/professional-open')
Assert-True 'list_harnesses exposes aliases' (@($harnesses.result.aliases).Count -gt 0)
$aliasEntry = @($harnesses.result.aliases | Where-Object { $_.alias -eq 'anthropic/claude' }) | Select-Object -First 1
Assert-Eq 'list_harnesses alias maps to canonical' 'anthropic/claude-code' $aliasEntry.harness
$gooseAliasEntry = @($harnesses.result.aliases | Where-Object { $_.alias -eq 'goose/goose' }) | Select-Object -First 1
Assert-Eq 'list_harnesses alias maps goose/goose' 'nvidia/goose' $gooseAliasEntry.harness
Assert-True 'list_harnesses exposes providers' (@($harnesses.result.providers).Count -gt 0)
$openaiProvider = @($harnesses.result.providers | Where-Object { $_.provider -eq 'openai' }) | Select-Object -First 1
Assert-Eq 'list_harnesses provider openai decisions url' 'https://api.openai.com/v1/decisions' $openaiProvider.decisionsUrl
Assert-Eq 'get_models resolves legacy alias' 'anthropic/claude-code' $aliasModels.result.harness
Assert-True 'get_models returns models for alias' (@($aliasModels.result.models).Count -gt 0)
Assert-Eq 'get_models resolves bare provider/agent alias' 'nvidia/goose/nvidia' $familyAliasModels.result.harness
Assert-Eq 'get_models returns family models' 3 @($familyAliasModels.result.models).Count
Assert-Eq 'get_models family harness' 'bifrost/codewhale/enterprise-open' $familyModels.result.harness
$familyPro = @($familyModels.result.models | Where-Object { $_.tier -eq 'pro' }) | Select-Object -First 1
Assert-Eq 'get_models family pro model' 'nvidia/z-ai/glm-5.3-flash' $familyPro.model
Assert-Eq 'get_models rejects unknown harness' $true ($null -ne $unknownHarness.error)

# Adapter failures must return JSON-RPC and leave the server alive.
$adapterResponses = Invoke-Mcp -Requests @(
    '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}',
    '{"jsonrpc":"2.0","method":"notifications/initialized"}',
    '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"Haha_harness_adapter_run","arguments":{"task":"t","harness":"nope/nope"}}}',
    '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"Haha_harness_adapter_mixed_mode","arguments":{"task":"t","harnesses":["nope/nope"]}}}',
    ('{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"Haha_get_status","arguments":{"sessionId":"' + $session + '"}}}')
)
$singleAdapterFail = $adapterResponses | Where-Object { $_.id -eq 2 } | Select-Object -First 1
$multiAdapterFail = $adapterResponses | Where-Object { $_.id -eq 3 } | Select-Object -First 1
$afterAdapterFail = $adapterResponses | Where-Object { $_.id -eq 4 } | Select-Object -First 1
Assert-Eq 'single adapter unknown harness result' 'False' "$($singleAdapterFail.result.success)"
Assert-Eq 'single adapter unknown harness error' 'Unknown harness: nope/nope' $singleAdapterFail.result.error
Assert-Eq 'multi adapter unknown harness result' 'False' "$($multiAdapterFail.result.success)"
Assert-Eq 'server survives adapter failures' 'True' "$($afterAdapterFail.result.success)"

$gooseCompatibility = @($harnesses.result.decisionCompatibility | Where-Object { $_.agent -eq 'goose' }) | Select-Object -First 1
Assert-Eq 'compatibility goose default decision provider' 'aisense' $gooseCompatibility.defaultDecisionProvider
$claudeCompatibility = @($harnesses.result.decisionCompatibility | Where-Object { $_.agent -eq 'claude-code' }) | Select-Object -First 1
Assert-Eq 'compatibility claude-code decision provider' 'typesafe' $claudeCompatibility.decisionProviders[0]
$copilotCompatibility = @($harnesses.result.decisionCompatibility | Where-Object { $_.agent -eq 'copilot' }) | Select-Object -First 1
Assert-Eq 'compatibility copilot maps copilot adapter' 'microsoft-copilot' $copilotCompatibility.defaultDecisionProvider

$microsoftCatalog = @($harnesses.result.providers | Where-Object { $_.provider -eq 'microsoft' }) | Select-Object -First 1
Assert-Eq 'catalog microsoft decision provider' 'microsoft-copilot' $microsoftCatalog.decisionProvider
$googleCatalog = @($harnesses.result.providers | Where-Object { $_.provider -eq 'google' }) | Select-Object -First 1
Assert-Eq 'catalog google decision provider' 'gemini' $googleCatalog.decisionProvider

if (Test-Path $stateBase) { Remove-Item $stateBase -Recurse -Force }

Write-Host "== passed: $($script:Pass), failed: $($script:Fail) =="
if ($script:Fail -gt 0) { exit 1 }
exit 0


