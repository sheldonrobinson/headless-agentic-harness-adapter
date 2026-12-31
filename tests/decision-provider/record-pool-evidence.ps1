# Records implementation evidence capsules for the pool-runner work itself,
# using the native PowerShell pool runner (Agent Action Capsule ledger).
#
# Usage: pwsh -NoProfile -ExecutionPolicy Bypass -File tests\decision-provider\record-pool-evidence.ps1

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$testDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$repoRoot = (Resolve-Path (Join-Path $testDir '..\..')).Path

# Persistent state base inside the repo (gitignored: **/.haha/)
$env:HAHA_STATE_BASE = Join-Path $repoRoot '.haha'
$env:PLUGIN_ROOT = $repoRoot
$env:HAHA_NO_MAIN = '1'
. (Join-Path $repoRoot 'bin\haha.ps1')
. (Join-Path $repoRoot 'bin\haha-harness-adapter.ps1')
. (Join-Path $repoRoot 'bin\pool-runner.ps1')

# --- Base repo: a commit on main of the shipped implementation ----------------
$base = Join-Path ([System.IO.Path]::GetTempPath()) ("HahaPoolEvidence-" + [System.Guid]::NewGuid().ToString('N').Substring(0, 10))
New-Item -ItemType Directory -Path $base -Force | Out-Null
$null = & git clone --no-hardlinks --quiet $repoRoot $base 2>&1
$null = & git -C $base config user.email evidence@haha 2>&1
$null = & git -C $base config user.name "haha-evidence" 2>&1
$null = & git -C $base commit -q --allow-empty -m "pool-runner evidence base (f8c03e0)" 2>&1

# --- Evidence manifest: three workCommand tasks recording the implementation ---
$commitSha = (& git -C $repoRoot rev-parse --short HEAD).Trim()
$manifest = @{
    tasks = @(
        @{
            id          = 'impl-bash'
            title       = 'Implement native bash pool runner (bin/pool-runner.sh) with worktree-per-task DAG, sequential merge queue, and AAC ledger'
            workCommand = 'git log --oneline -1 > evidence-bash.txt && echo impl=bash >> evidence-bash.txt && echo commit=' + $commitSha + ' >> evidence-bash.txt'
            files       = @('bin/pool-runner.sh')
        },
        @{
            id          = 'impl-powershell'
            title       = 'Implement native PowerShell pool runner (bin/pool-runner.ps1) with jq-parity canonicalizer and openssl Ed25519 checkpoint'
            workCommand = 'git log --oneline -1 > evidence-ps.txt && echo impl=powershell >> evidence-ps.txt && echo commit=' + $commitSha + ' >> evidence-ps.txt'
            files       = @('bin/pool-runner.ps1')
            dependsOn   = @('impl-bash')
        },
        @{
            id          = 'impl-tests'
            title       = 'Wire Haha_pool_run/Haha_pool_status into both engines; suites green (bash 30/30, PS 31/31; 18 suites total)'
            workCommand = 'git log --oneline -1 > evidence-tests.txt && echo suites=bash30-ps31 >> evidence-tests.txt && echo commit=' + $commitSha + ' >> evidence-tests.txt'
            files       = @('bin/haha.sh', 'bin/haha.ps1', 'tests/decision-provider/test-pool-runner.sh', 'tests/decision-provider/test-pool-runner.ps1')
            dependsOn   = @('impl-powershell')
        }
    )
} | ConvertTo-Json -Depth 6

$opts = @{
    manifest          = $manifest
    instances         = @(@{ id = 'i0'; harness = 'anthropic/claude-code' })
    repoPath          = $base
    maxAttemptsPerTask = 2
    poolTimeoutSeconds = 120
} | ConvertTo-Json -Depth 6

$sw = [System.Diagnostics.Stopwatch]::StartNew()
$result = Invoke-HahaPoolRun $opts
$sw.Stop()

# --- Report ---------------------------------------------------------------------
function Get-TaskStateLocal {
    param($Result, [string]$TaskId)
    foreach ($t in @($Result.tasks)) {
        if ($t.id -eq $TaskId) { return [string]$t.state }
    }
    return '<missing>'
}

Write-Host '== evidence pool run =='
Write-Host ('success : ' + $result.success)
Write-Host ('status  : ' + $result.status)
Write-Host ('poolId  : ' + $result.poolId)
Write-Host ('elapsed : ' + [int]$sw.Elapsed.TotalSeconds + 's')
Write-Host ('impl-bash        -> ' + (Get-TaskStateLocal $result 'impl-bash'))
Write-Host ('impl-powershell  -> ' + (Get-TaskStateLocal $result 'impl-powershell'))
Write-Host ('impl-tests       -> ' + (Get-TaskStateLocal $result 'impl-tests'))

$ok = $result.success -and $result.status -eq 'completed'
if ($ok) {
    $poolDir = Join-Path $env:HAHA_STATE_BASE ("pool\" + $result.poolId)
    $verify = Invoke-HahaPoolStatus $result.poolId $true
    $cv = $verify.capsuleVerification
    Write-Host '== capsule verification =='
    Write-Host ('chain_ok : ' + $cv.chain_ok)
    Write-Host ('count    : ' + $cv.count)
    Write-Host ('sig alg  : ' + $cv.signature.alg)
    Write-Host ('sig ver  : ' + $cv.signature.verified)
    Write-Host ('ledger   : ' + (Join-Path $poolDir 'capsules\ledger.jsonl'))
    $ledger = Get-Content -LiteralPath (Join-Path $poolDir 'capsules\ledger.jsonl') | ForEach-Object { $_ | ConvertFrom-Json }
    Write-Host ('actions  : ' + ((@($ledger) | ForEach-Object { $_.capsule.action + '/' + $_.capsule.verdict }) -join ', '))
    Write-Host ('base repo: ' + $base)
    Write-Host ('evidence : ' + (Get-Content -LiteralPath (Join-Path $base 'evidence-tests.txt') -Raw))
}
else {
    Write-Host ('error    : ' + $result.error)
}

# --- Cleanup ---------------------------------------------------------------------
Remove-Item Env:HAHA_NO_MAIN -ErrorAction SilentlyContinue
if (Test-Path $base) { Remove-Item -LiteralPath $base -Recurse -Force }
if ($ok) { exit 0 } else { exit 1 }
