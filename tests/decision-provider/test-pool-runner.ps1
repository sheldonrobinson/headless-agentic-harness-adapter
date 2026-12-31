# Tests for the Haha pool runner (PowerShell): heterogeneous agent pool with
# task DAGs, git worktree isolation, sequential merge queue, and the Agent
# Action Capsule evidence ledger. Mirrors tests/decision-provider/test-pool-runner.sh.
#
# Usage: pwsh -NoProfile -ExecutionPolicy Bypass -File tests/decision-provider/test-pool-runner.ps1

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

function Get-TProp {
    # Strict-mode-safe property getter for PSCustomObject (mirror of Get-ObjProp).
    param($Obj, [string]$Name, $Default = $null)
    if ($null -eq $Obj) { return $Default }
    if ($Obj -is [System.Collections.IDictionary]) {
        if ($Obj.Contains($Name) -and $null -ne $Obj[$Name]) { return $Obj[$Name] }
        return $Default
    }
    $p = $Obj.PSObject.Properties[$Name]
    if ($null -ne $p -and $null -ne $p.Value) { return $p.Value }
    return $Default
}

function New-TempRepo {
    $d = Join-Path ([System.IO.Path]::GetTempPath()) ("HahaPoolTest-" + [System.Guid]::NewGuid().ToString('N').Substring(0, 10))
    New-Item -ItemType Directory -Path $d -Force | Out-Null
    $null = & git -C $d init -q -b main 2>&1
    $null = & git -C $d -c user.email=test@haha -c user.name=test commit -q --allow-empty -m base 2>&1
    return $d
}

function Get-TaskState {
    param($Result, [string]$TaskId, [string]$Prop)
    foreach ($t in @($Result.tasks)) {
        if ("$(Get-TProp $t 'id')" -eq $TaskId) {
            return [string](Get-TProp $t $Prop '')
        }
    }
    return ''
}

function Read-RepoFile {
    param([string]$Repo, [string]$Rel)
    $p = Join-Path $Repo $Rel
    if (-not (Test-Path -LiteralPath $p)) { return '' }
    return ((Get-Content -LiteralPath $p -Raw) -replace "`r", '').Trim()
}

# Load the engine (functions only), adapter, and pool runner the same way the
# workers do: HAHA_NO_MAIN=1 + dot-sourcing.
$env:HAHA_STATE_BASE = Join-Path ([System.IO.Path]::GetTempPath()) ("HahaPoolTestState-" + [System.Guid]::NewGuid().ToString('N').Substring(0, 10))
$env:PLUGIN_ROOT = $repoRoot
$env:HAHA_NO_MAIN = '1'
. (Join-Path $repoRoot 'bin\haha.ps1')
. (Join-Path $repoRoot 'bin\haha-harness-adapter.ps1')
. (Join-Path $repoRoot 'bin\pool-runner.ps1')

# Command dialect for workCommand/testCommand: Invoke-PoolCommand prefers sh
# (git-bash/WSL), falls back to cmd.exe on plain Windows.
$script:HasSh = [bool](Get-Command sh -ErrorAction SilentlyContinue)
$script:HasOpenssl = [bool](Get-Command openssl -ErrorAction SilentlyContinue)
if ($script:HasSh) {
    $script:W1 = 'echo one > a.txt'
    $script:W2 = 'cat a.txt > b.txt && echo two >> b.txt'
    $script:C1 = 'sleep 3 && echo one > shared.txt'
    $script:C2 = 'echo two > shared.txt'
    $script:G1 = 'touch gate.txt'
    $script:GT = 'test ! -f gate.txt'
    $script:B1 = 'false'
    $script:B2 = 'echo ok > ok.txt'
    $script:D1 = 'true'
}
else {
    # cmd.exe-compatible equivalents.
    $script:W1 = 'echo one> a.txt'
    $script:W2 = 'type a.txt> b.txt & echo two>> b.txt'
    $script:C1 = 'ping -n 4 127.0.0.1 > NUL & echo one> shared.txt'
    $script:C2 = 'echo two> shared.txt'
    $script:G1 = 'type NUL> gate.txt'
    $script:GT = 'if exist gate.txt (exit /b 1) else (exit /b 0)'
    $script:B1 = 'cmd /c exit 1'
    $script:B2 = 'echo ok> ok.txt'
    $script:D1 = 'exit /b 0'
}

Write-Host '== powershell pool runner =='

# --- 1. Manifest validation: cycle detection ---------------------------------------
$valid = Test-PoolManifestValidate '{"tasks":[{"id":"a","prompt":"A","dependsOn":["b"]},{"id":"b","prompt":"B","dependsOn":["a"]}]}'
Assert-Eq 'manifest cycle detected' 'False' ([string](Get-TProp $valid 'valid'))
Assert-Eq 'manifest cycle error text' 'True' ([string](([string](Get-TProp $valid 'error' '')) -like '*cycle*'))

# --- 2. Unknown dependency ----------------------------------------------------------
$valid = Test-PoolManifestValidate '{"tasks":[{"id":"a","prompt":"A","dependsOn":["nope"]}]}'
Assert-Eq 'manifest unknown dependency' 'False' ([string](Get-TProp $valid 'valid'))

# --- 3. Duplicate ids ----------------------------------------------------------------
$valid = Test-PoolManifestValidate '{"tasks":[{"id":"a","prompt":"A"},{"id":"a","prompt":"A2"}]}'
Assert-Eq 'manifest duplicate ids rejected' 'False' ([string](Get-TProp $valid 'valid'))

# --- 4. Task without prompt or workCommand -------------------------------------------
$valid = Test-PoolManifestValidate '{"tasks":[{"id":"a"}]}'
Assert-Eq 'manifest task without work rejected' 'False' ([string](Get-TProp $valid 'valid'))

# --- 5. Full pool run: DAG of workCommand tasks --------------------------------------
$repo = New-TempRepo
$manifest = "{`"tasks`":[{`"id`":`"t1`",`"workCommand`":`"$($script:W1 -replace '"', '\"')`"},{`"id`":`"t2`",`"workCommand`":`"$($script:W2 -replace '"', '\"')`",`"dependsOn`":[`"t1`"]}]}"
$opts = "{`"manifest`":$manifest,`"instances`":[{`"id`":`"i0`",`"harness`":`"anthropic/claude-code`"}],`"repoPath`":`"$($repo -replace '\\', '/')`",`"maxAttemptsPerTask`":2,`"poolTimeoutSeconds`":90}"
$result = Invoke-HahaPoolRun -OptsJson $opts
Assert-Eq 'pool run succeeds' 'True' ([string](Get-TProp $result 'success'))
Assert-Eq 'pool status completed' 'completed' ([string](Get-TProp $result 'status'))
Assert-Eq 't1 done' 'done' (Get-TaskState $result 't1' 'state')
Assert-Eq 't2 done' 'done' (Get-TaskState $result 't2' 'state')
Assert-Eq 't1 merged before t2 (dependency order preserved)' "one`ntwo" (Read-RepoFile $repo 'b.txt')
Assert-Eq 't1 merge recorded' 'True' ([string]($null -ne (Get-TaskState $result 't1' 'merge') -and (Get-TaskState $result 't1' 'merge') -ne ''))
$wtCount = 0
foreach ($line in @(& git -C $repo worktree list 2>$null)) { if ("$line" -match 'worktrees') { $wtCount++ } }
Assert-Eq 'worktrees cleaned up' '0' ([string]$wtCount)

# --- 6. Capsule ledger: chain + checkpoint signature ---------------------------------
$poolId = [string](Get-TProp $result 'poolId')
$ledger = Join-Path (Join-Path (Join-Path $env:HAHA_STATE_BASE 'pool') $poolId) 'capsules\ledger.jsonl'
Assert-Eq 'capsule ledger exists' 'True' ([string](Test-Path -LiteralPath $ledger))
$ledgerLines = @()
if (Test-Path -LiteralPath $ledger) { $ledgerLines = @(Get-Content -LiteralPath $ledger | Where-Object { "$_".Trim() }) }
Assert-Eq 'capsule ledger non-trivial' 'True' ([string]($ledgerLines.Count -ge 6))
$status = Invoke-HahaPoolStatus -PoolId $poolId -VerifyCapsules 'true'
$verify = Get-TProp $status 'capsuleVerification'
Assert-Eq 'capsule chain verifies' 'True' ([string](Get-TProp $verify 'chain_ok'))
Assert-Eq 'capsule count matches ledger' ([string]$ledgerLines.Count) ([string](Get-TProp $verify 'count'))
if ($script:HasOpenssl) {
    $sig = Get-TProp $verify 'signature'
    Assert-Eq 'checkpoint signature verifies' 'True' ([string](Get-TProp $sig 'verified'))
    Assert-Eq 'checkpoint signature algorithm' 'Ed25519' ([string](Get-TProp $sig 'alg'))
}

# --- 7. Tamper detection ---------------------------------------------------------------
$ledgerBak = "$ledger.bak"
Copy-Item -LiteralPath $ledger -Destination $ledgerBak -Force
$first = $ledgerLines[0] -replace 'executed', 'TAMPERED'
$rest = @($ledgerLines | Select-Object -Skip 1)
[IO.File]::WriteAllText($ledger, (@($first) + $rest -join "`n") + "`n", [Text.UTF8Encoding]::new($false))
$status = Invoke-HahaPoolStatus -PoolId $poolId -VerifyCapsules 'true'
$verify = Get-TProp $status 'capsuleVerification'
Assert-Eq 'tampered capsule chain rejected' 'False' ([string](Get-TProp $verify 'chain_ok'))
Move-Item -LiteralPath $ledgerBak -Destination $ledger -Force

# --- 8. Merge-conflict REVISE path ------------------------------------------------------
$repo2 = New-TempRepo
Set-Content -LiteralPath (Join-Path $repo2 'shared.txt') -Value 'base' -NoNewline
$null = & git -C $repo2 -c user.email=test@haha -c user.name=test add shared.txt 2>&1
$null = & git -C $repo2 -c user.email=test@haha -c user.name=test commit -q -m 'base file' 2>&1
$manifest2 = "{`"tasks`":[{`"id`":`"c1`",`"workCommand`":`"$($script:C1 -replace '"', '\"')`"},{`"id`":`"c2`",`"workCommand`":`"$($script:C2 -replace '"', '\"')`"}]}"
$opts2 = "{`"manifest`":$manifest2,`"instances`":[{`"id`":`"i0`",`"harness`":`"anthropic/claude-code`"},{`"id`":`"i1`",`"harness`":`"anthropic/claude-code`"}],`"repoPath`":`"$($repo2 -replace '\\', '/')`",`"maxAttemptsPerTask`":1,`"poolTimeoutSeconds`":120}"
$result2 = Invoke-HahaPoolRun -OptsJson $opts2
Assert-Eq 'conflict pool does not report success' 'False' ([string](Get-TProp $result2 'success'))
$doneCount = 0
foreach ($t in @($result2.tasks)) { if ((Get-TProp $t 'state') -eq 'done') { $doneCount++ } }
Assert-Eq 'exactly one conflicting task merged' '1' ([string]$doneCount)
$failedFeedback = ''
foreach ($t in @($result2.tasks)) { if ((Get-TProp $t 'state') -eq 'failed') { $failedFeedback = [string](Get-TProp $t 'feedback' ''); break } }
Assert-Eq 'conflicting task failed with feedback' 'True' ([string]($failedFeedback -like '*merge conflict*'))
$dirty = @(& git -C $repo2 status --porcelain 2>$null | Where-Object { "$_".Trim() })
Assert-Eq 'base untouched by failed merge' 'True' ([string]($dirty.Count -eq 0))

# --- 9. Test gate: failing command reverts the merge ------------------------------------
$repo3 = New-TempRepo
$manifest3 = "{`"tasks`":[{`"id`":`"g1`",`"workCommand`":`"$($script:G1 -replace '"', '\"')`"}],`"testCommand`":`"$($script:GT -replace '"', '\"')`"}"
$opts3 = "{`"manifest`":$manifest3,`"instances`":[{`"id`":`"i0`",`"harness`":`"anthropic/claude-code`"}],`"repoPath`":`"$($repo3 -replace '\\', '/')`",`"maxAttemptsPerTask`":1,`"poolTimeoutSeconds`":90}"
$result3 = Invoke-HahaPoolRun -OptsJson $opts3
Assert-Eq 'test gate fails the task' 'failed' (Get-TaskState $result3 'g1' 'state')
Assert-Eq 'test gate feedback recorded' 'True' ([string](([string](Get-TaskState $result3 'g1' 'feedback')) -like '*test gate failed*'))
$gateSha = & git -C $repo3 cat-file -e "HEAD:gate.txt" 2>$null; $gateRc = $LASTEXITCODE
Assert-Eq 'test gate merge reverted' 'False' ([string]($gateRc -eq 0))

# --- 10. Blocked propagation --------------------------------------------------------------
$repo4 = New-TempRepo
$manifest4 = "{`"tasks`":[{`"id`":`"b1`",`"workCommand`":`"$($script:B1 -replace '"', '\"')`"},{`"id`":`"b2`",`"workCommand`":`"$($script:B2 -replace '"', '\"')`",`"dependsOn`":[`"b1`"]}]}"
$opts4 = "{`"manifest`":$manifest4,`"instances`":[{`"id`":`"i0`",`"harness`":`"anthropic/claude-code`"}],`"repoPath`":`"$($repo4 -replace '\\', '/')`",`"maxAttemptsPerTask`":1,`"poolTimeoutSeconds`":90}"
$result4 = Invoke-HahaPoolRun -OptsJson $opts4
Assert-Eq 'failing task marked failed' 'failed' (Get-TaskState $result4 'b1' 'state')
Assert-Eq 'dependent task blocked' 'blocked' (Get-TaskState $result4 'b2' 'state')

# --- 11. Dirty repo guard ------------------------------------------------------------------
$repo5 = New-TempRepo
Set-Content -LiteralPath (Join-Path $repo5 'dirty.txt') -Value 'dirty' -NoNewline
$opts5 = "{`"manifest`":{`"tasks`":[{`"id`":`"d1`",`"workCommand`":`"$($script:D1 -replace '"', '\"')`"}]},`"instances`":[{`"id`":`"i0`",`"harness`":`"anthropic/claude-code`"}],`"repoPath`":`"$($repo5 -replace '\\', '/')`"}"
$result5 = Invoke-HahaPoolRun -OptsJson $opts5
Assert-Eq 'dirty repository rejected' 'True' ([string](([string](Get-TProp $result5 'error' '')) -like '*dirty*'))

# --- 12. MCP compatibility: both pool tools are registered ----------------------------------
# Clear HAHA_NO_MAIN: it must not leak into the stdio child or the engine will
# return before starting the MCP server.
Remove-Item Env:HAHA_NO_MAIN -ErrorAction SilentlyContinue
$engine = Join-Path $repoRoot 'bin\haha.ps1'
$requests = @(
    '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}',
    '{"jsonrpc":"2.0","method":"notifications/initialized"}',
    '{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}'
)
$stdinText = ($requests -join "`n") + "`n"
$stdioOut = $stdinText | & pwsh -NoProfile -ExecutionPolicy Bypass -File $engine --stdio 2>$null
$toolsResp = $null
foreach ($line in @($stdioOut)) {
    if (-not $line -or -not "$line".Trim()) { continue }
    try {
        $j = $line | ConvertFrom-Json -ErrorAction Stop
        if ((Get-TProp $j 'id') -eq 2) { $toolsResp = $j }
    } catch { }
}
$toolNames = @()
if ($toolsResp) {
    foreach ($tl in @((Get-TProp (Get-TProp $toolsResp 'result') 'tools' @()))) {
        $toolNames += [string](Get-TProp $tl 'name')
    }
}
Assert-Eq 'Haha_pool_run tool registered' 'True' ([string]($toolNames -contains 'Haha_pool_run'))
Assert-Eq 'Haha_pool_status tool registered' 'True' ([string]($toolNames -contains 'Haha_pool_status'))

Write-Host ''
if ($script:Fail -eq 0) {
    Write-Host "PASS: $($script:Pass) assertions passed (pool runner, powershell)"
    exit 0
}
else {
    Write-Host "FAIL: $($script:Fail) assertions failed, $($script:Pass) passed (pool runner, powershell)"
    exit 1
}
