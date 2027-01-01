# Tool-coverage end-to-end check (PowerShell):
#   * the advertised tool inventory is exactly the expected list
#   * every registered tool answers with a JSON-RPC response (result or error)
#   * the server survives every tool call, including Haha_run / Haha_resume
#
# Usage: pwsh -NoProfile -ExecutionPolicy Bypass -File tests/decision-provider/test-tool-coverage.ps1

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$testDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$repoRoot = (Resolve-Path (Join-Path $testDir '..\..')).Path
$engine = Join-Path $repoRoot 'bin\haha.ps1'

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
    $out = $input | & pwsh -NoProfile -ExecutionPolicy Bypass -File $engine --stdio 2>$null
    return @($out | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json })
}

function Get-NonJsonLineCount {
    param([string[]]$Requests)
    $input = ($Requests -join "`n") + "`n"
    $out = $input | & pwsh -NoProfile -ExecutionPolicy Bypass -File $engine --stdio 2>$null
    $bad = 0
    foreach ($line in @($out)) {
        if (-not $line -or -not $line.Trim()) { continue }
        try { $null = $line | ConvertFrom-Json -ErrorAction Stop }
        catch { $bad++ }
    }
    return $bad
}

$stateBase = Join-Path ([System.IO.Path]::GetTempPath()) ("Haha-toolcov-" + [System.Guid]::NewGuid().ToString('N').Substring(0, 8))
$env:HAHA_STATE_BASE = $stateBase
# Keep the sweep hermetic: the goal-tree decision call must not reach out to a
# live agent CLI (no credentials / no network in CI).
$env:HAHA_GOAL_DECISION_AGENT = 'no-such-agent'
$session = 'tool-coverage-session'

Write-Host '== powershell tool coverage =='

$expectedTools = @(
    'Haha_initialize', 'Haha_get_task', 'Haha_submit_work', 'Haha_get_work',
    'Haha_submit_review', 'Haha_get_feedback', 'Haha_decide', 'Haha_add_hint',
    'Haha_resume', 'Haha_harness_adapter_run', 'Haha_harness_adapter_mixed_mode',
    'Haha_pool_run', 'Haha_pool_status',
    'Haha_get_status', 'Haha_get_config', 'Haha_reset', 'Haha_block',
    'Haha_run', 'Haha_list_harnesses', 'Haha_get_models'
) | Sort-Object

$listResponses = Invoke-Mcp -Requests @(
    '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}',
    '{"jsonrpc":"2.0","method":"notifications/initialized"}',
    '{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}'
)
$listResponse = $listResponses | Where-Object { $_.id -eq 2 } | Select-Object -First 1
$actualTools = @($listResponse.result.tools | ForEach-Object { $_.name } | Sort-Object)
Assert-Eq 'tool inventory matches the expected set' ($expectedTools -join ' ') ($actualTools -join ' ')

$coverage = Invoke-Mcp -Requests @(
    '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}',
    '{"jsonrpc":"2.0","method":"notifications/initialized"}',
    ('{"jsonrpc":"2.0","id":10,"method":"tools/call","params":{"name":"Haha_initialize","arguments":{"sessionId":"' + $session + '","task":"coverage task"}}}'),
    ('{"jsonrpc":"2.0","id":11,"method":"tools/call","params":{"name":"Haha_get_task","arguments":{"sessionId":"' + $session + '"}}}'),
    ('{"jsonrpc":"2.0","id":12,"method":"tools/call","params":{"name":"Haha_submit_work","arguments":{"sessionId":"' + $session + '","work":"work body","summary":"summary","iteration":1}}}'),
    ('{"jsonrpc":"2.0","id":13,"method":"tools/call","params":{"name":"Haha_get_work","arguments":{"sessionId":"' + $session + '"}}}'),
    ('{"jsonrpc":"2.0","id":14,"method":"tools/call","params":{"name":"Haha_submit_review","arguments":{"sessionId":"' + $session + '","decision":"REVISE","feedback":"please fix","iteration":1}}}'),
    ('{"jsonrpc":"2.0","id":15,"method":"tools/call","params":{"name":"Haha_get_feedback","arguments":{"sessionId":"' + $session + '"}}}'),
    ('{"jsonrpc":"2.0","id":16,"method":"tools/call","params":{"name":"Haha_decide","arguments":{"sessionId":"' + $session + '","iteration":1}}}'),
    ('{"jsonrpc":"2.0","id":17,"method":"tools/call","params":{"name":"Haha_add_hint","arguments":{"sessionId":"' + $session + '","text":"hint text","type":"guidance"}}}'),
    '{"jsonrpc":"2.0","id":18,"method":"tools/call","params":{"name":"Haha_harness_adapter_run","arguments":{"task":"t","harness":"nope/nope"}}}',
    '{"jsonrpc":"2.0","id":19,"method":"tools/call","params":{"name":"Haha_harness_adapter_mixed_mode","arguments":{"task":"t","harnesses":["nope/nope"]}}}',
    ('{"jsonrpc":"2.0","id":20,"method":"tools/call","params":{"name":"Haha_get_status","arguments":{"sessionId":"' + $session + '"}}}'),
    ('{"jsonrpc":"2.0","id":21,"method":"tools/call","params":{"name":"Haha_get_config","arguments":{"sessionId":"' + $session + '"}}}'),
    '{"jsonrpc":"2.0","id":22,"method":"tools/call","params":{"name":"Haha_list_harnesses","arguments":{}}}',
    '{"jsonrpc":"2.0","id":23,"method":"tools/call","params":{"name":"Haha_get_models","arguments":{"harness":"anthropic/claude-code"}}}',
    ('{"jsonrpc":"2.0","id":24,"method":"tools/call","params":{"name":"Haha_block","arguments":{"sessionId":"' + $session + '","reason":"coverage"}}}'),
    ('{"jsonrpc":"2.0","id":25,"method":"tools/call","params":{"name":"Haha_reset","arguments":{"sessionId":"' + $session + '"}}}'),
    ('{"jsonrpc":"2.0","id":26,"method":"tools/call","params":{"name":"Haha_resume","arguments":{"sessionId":"' + $session + '"}}}'),
    ('{"jsonrpc":"2.0","id":27,"method":"tools/call","params":{"name":"Haha_get_status","arguments":{"sessionId":"' + $session + '"}}}')
)

foreach ($id in 10..27) {
    $resp = $coverage | Where-Object { $_.id -eq $id } | Select-Object -First 1
    if (-not $resp) {
        $script:Fail++
        Write-Host "  FAIL tool call $id produced no response"
        continue
    }
    $hasPayload = ($null -ne $resp.PSObject.Properties['result']) -or ($null -ne $resp.PSObject.Properties['error'])
    Assert-Eq "tool call $id answered with a result or error" 'True' "$hasPayload"
}

$afterSweep = $coverage | Where-Object { $_.id -eq 27 } | Select-Object -First 1
Assert-Eq 'server survived the full tool sweep' 'true' "$($afterSweep.result.success)"

# Stdout must carry JSON-RPC only: a stray log line would corrupt the framing.
$nonJson = Get-NonJsonLineCount -Requests @(
    '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}',
    '{"jsonrpc":"2.0","method":"notifications/initialized"}',
    ('{"jsonrpc":"2.0","id":40,"method":"tools/call","params":{"name":"Haha_decide","arguments":{"sessionId":"' + $session + '","iteration":1}}}')
)
Assert-Eq 'stdout carries JSON-RPC only' '0' "$nonJson"

# Haha_run must not crash the server (regression: unbound _PLUGIN_ROOT)
$runResponses = Invoke-Mcp -Requests @(
    '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}',
    '{"jsonrpc":"2.0","method":"notifications/initialized"}',
    ('{"jsonrpc":"2.0","id":30,"method":"tools/call","params":{"name":"Haha_run","arguments":{"sessionId":"' + $session + '-run","task":"t","workerModel":"wm","workerProvider":"wp","workerAgent":"no-such-agent","reviewerModel":"rm","reviewerProvider":"rp","reviewerAgent":"no-such-agent","maxIterations":1}}}'),
    ('{"jsonrpc":"2.0","id":31,"method":"tools/call","params":{"name":"Haha_get_status","arguments":{"sessionId":"' + $session + '-run"}}}')
)
$runResponse = $runResponses | Where-Object { $_.id -eq 30 } | Select-Object -First 1
$afterRun = $runResponses | Where-Object { $_.id -eq 31 } | Select-Object -First 1
$runHasPayload = ($null -ne $runResponse.PSObject.Properties['result']) -or ($null -ne $runResponse.PSObject.Properties['error'])
Assert-Eq 'Haha_run answered' 'True' "$runHasPayload"
Assert-Eq 'server survived Haha_run' 'true' "$($afterRun.result.success)"

Remove-Item -LiteralPath $stateBase -Recurse -Force -ErrorAction SilentlyContinue

Write-Host "== passed: $script:Pass, failed: $script:Fail =="
if ($script:Fail -eq 0) { exit 0 } else { exit 1 }
