# End-to-end MCP checks for the decision-provider layer (PowerShell):
# tool inventory, ralph_loop_add_hint, get_status exposure and the unchanged
# ralph_loop_submit_review contract.
#
# Usage: pwsh -NoProfile -ExecutionPolicy Bypass -File tests/decision-provider/test-mcp-tools.ps1

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$testDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$repoRoot = (Resolve-Path (Join-Path $testDir '..\..')).Path
$script = Join-Path $repoRoot 'bin\ralph-wiggum-loop.ps1'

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

function Invoke-Mcp {
    param([string[]]$Requests)
    $input = ($Requests -join "`n") + "`n"
    $out = $input | & pwsh -NoProfile -ExecutionPolicy Bypass -File $script --stdio 2>$null
    return @($out | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json })
}

$stateBase = Join-Path ([System.IO.Path]::GetTempPath()) ("ralph-mcp-" + [System.Guid]::NewGuid().ToString('N').Substring(0, 8))
$env:RALPH_STATE_BASE = $stateBase
$session = 'mcp-test-session'

Write-Host '== powershell mcp decision layer =='

$responses = Invoke-Mcp -Requests @(
    '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}',
    '{"jsonrpc":"2.0","method":"notifications/initialized"}',
    ('{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"ralph_loop_initialize","arguments":{"sessionId":"' + $session + '","task":"demo task","workerModel":"wm","workerProvider":"wp","reviewerModel":"rm","reviewerProvider":"rp","decisionMode":"shadow","decisionServiceProvider":"gemini","decisionServiceModel":"gemini-decision-1","decisionShipMinProbability":"0.95","decisionReviseMinProbability":"0.80","decisionTimeoutSeconds":"30"}}}'),
    ('{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"ralph_loop_add_hint","arguments":{"sessionId":"' + $session + '","text":"Prefer small diffs","type":"guidance"}}}'),
    ('{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"ralph_loop_get_status","arguments":{"sessionId":"' + $session + '"}}}'),
    ('{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"ralph_loop_get_config","arguments":{"sessionId":"' + $session + '"}}}')
)

$init = $responses | Where-Object { $_.id -eq 2 } | Select-Object -First 1
Assert-Eq 'initialize succeeded' 'true' $init.result.success
Assert-Eq 'initialize decision mode' 'shadow' $init.result.status.decisionMode
Assert-Eq 'initialize decision service provider' 'gemini' $init.result.status.decisionServiceProvider
Assert-Eq 'initialize decision service model' 'gemini-decision-1' $init.result.status.decisionServiceModel

$hint = $responses | Where-Object { $_.id -eq 3 } | Select-Object -First 1
Assert-Eq 'add_hint succeeded' 'true' $hint.result.success
Assert-Eq 'add_hint text' 'Prefer small diffs' $hint.result.hint.text
Assert-Eq 'add_hint pending count' '1' @($hint.result.pendingHints).Count

$status = $responses | Where-Object { $_.id -eq 4 } | Select-Object -First 1
Assert-Eq 'status pending hints' '1' @($status.result.pendingHints).Count
Assert-Eq 'status monitor checkpoint' $null $status.result.monitorCheckpoint
Assert-Eq 'status decision mode' 'shadow' $status.result.decisionMode
Assert-Eq 'status last decision service' $null $status.result.lastDecisionService

$config = $responses | Where-Object { $_.id -eq 5 } | Select-Object -First 1
Assert-Eq 'config decision mode' 'shadow' $config.result.config.decisionMode
Assert-Eq 'config decision service provider' 'gemini' $config.result.config.decisionServiceProvider
Assert-Eq 'config ship min probability' '0.95' $config.result.config.decisionShipMinProbability

# ralph_loop_submit_review keeps its original contract: REVISE requires feedback
$reviewResponses = Invoke-Mcp -Requests @(
    '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}',
    '{"jsonrpc":"2.0","method":"notifications/initialized"}',
    ('{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"ralph_loop_submit_review","arguments":{"sessionId":"' + $session + '","decision":"REVISE","feedback":"","iteration":1}}}')
)
$review = $reviewResponses | Where-Object { $_.id -eq 2 } | Select-Object -First 1
Assert-Eq 'submit_review REVISE without feedback is rejected' $true ($null -ne $review.error)

if (Test-Path $stateBase) { Remove-Item $stateBase -Recurse -Force }

Write-Host "== passed: $($script:Pass), failed: $($script:Fail) =="
if ($script:Fail -gt 0) { exit 1 }
exit 0
