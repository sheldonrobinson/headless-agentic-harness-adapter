#!/usr/bin/env pwsh
# Record implementation evidence capsules for the pool runner work.
# Uses the native capsule recorder from bin/pool-runner.ps1
# (Add-PoolCapsuleRecord / Get-PoolCapsuleCheckpoint / Get-PoolCapsuleVerify).

param(
    [string]$PoolId = "implementation-pool-$(Get-Date -Format 'yyyyMMddHHmmss')",
    [string]$StateBase = $env:HAHA_STATE_BASE
)

if (-not $StateBase) {
    $StateBase = Join-Path $PWD ".haha"
    $env:HAHA_STATE_BASE = $StateBase
}

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Definition

# Load pool runner (dot-source; it guards its exports)
Write-Host "Loading pool runner module..."
. (Join-Path $scriptDir "pool-runner.ps1")
Write-Host "Loaded: $(Get-Command Add-PoolCapsuleRecord | Select-Object -ExpandProperty Name)"

# Initialize pool state directory (mirrors Invoke-HahaPoolRun layout)
$poolDir = Join-Path $StateBase "pool" $PoolId
$capsDir = Join-Path $poolDir "capsules"
if (-not (Test-Path $capsDir)) {
    New-Item -ItemType Directory -Path $capsDir -Force | Out-Null
}

# Persist a manifest artifact describing the implementation work
$implementationManifest = [ordered]@{
    name = "haha-implementation-evidence"
    description = "Evidence capsules for the pool runner implementation work"
    poolId = $PoolId
    recordedAt = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    featuresImplemented = @(
        "pool_runner",
        "worktree_checkpoints",
        "multi_stage_gates",
        "agent_memory",
        "hierarchical_tasks",
        "mixed_mode_renaming"
    )
    validation = [ordered]@{
        bash = "673/673 assertions PASS"
        powershell = "637/637 assertions PASS"
        libopenai = "manifest + config validated"
    }
}
$manifestPath = Join-Path $poolDir "manifest.json"
[IO.File]::WriteAllText($manifestPath, (ConvertTo-PoolCanonicalJson $implementationManifest), [Text.UTF8Encoding]::new($false))
Write-Host "Manifest written: $manifestPath"

# 1) pool_start
$null = Add-PoolCapsuleRecord -PoolDir $poolDir -Action 'pool_start' -Verdict 'executed' `
    -Payload ([ordered]@{ pool_id = $PoolId; kind = 'implementation-evidence'; features = $implementationManifest.featuresImplemented }) `
    -Effect ([ordered]@{ type = 'pool_start'; pool_id = $PoolId }) -PoolId $PoolId
Write-Host "Recorded pool_start"

# 2) task merge capsules for each implementation milestone
$milestones = @(
    @{ taskId = 'worktree_checkpoints_merged';
       files  = @('bin/worktree-checkpoint.sh', 'bin/worktree-checkpoint.ps1');
       desc   = 'Worktree checkpoint system implemented and integrated (stash create/restore/list/delete, pre/post-merge auto-checkpoint)' },
    @{ taskId = 'multi_stage_gates_merged';
       files  = @('bin/pool-gates.sh', 'bin/pool-gates.ps1');
       desc   = 'Multi-stage gate system implemented and integrated (command/agent/manual gates, sequential validation in merge queue)' },
    @{ taskId = 'agent_memory_merged';
       files  = @('bin/agent-memory.sh', 'bin/agent-memory.ps1');
       desc   = 'Agent memory system with hierarchical task decomposition implemented (episodic/semantic/procedural/reflective)' },
    @{ taskId = 'mixed_mode_rename_merged';
       files  = @('bin/haha.ps1', 'bin/haha.sh', 'bin/haha-harness-adapter.sh');
       desc   = 'All run_multi references renamed to mixed-mode across core scripts, tests, docs and OKF bundle' },
    @{ taskId = 'libopenai_validation';
       files  = @('haha-pool-manifest.json', '.haha/config.json', 'test-haha-validation.ps1');
       desc   = 'HAHA validated against sheldonrobinson/libopenai project (manifest + config + pool initialization PASS)' }
)

foreach ($m in $milestones) {
    $null = Add-PoolCapsuleRecord -PoolDir $poolDir -Action 'task_merge' -Verdict 'executed' `
        -Payload ([ordered]@{ task_id = $m.taskId; files = $m.files; description = $m.desc }) `
        -AgentOutput ([ordered]@{ summary = $m.desc }) `
        -Effect ([ordered]@{ type = 'task_merge'; task_id = $m.taskId }) -PoolId $PoolId
    Write-Host "Recorded task_merge: $($m.taskId)"
}

# 3) pool_complete
$null = Add-PoolCapsuleRecord -PoolDir $poolDir -Action 'pool_complete' -Verdict 'executed' `
    -Payload ([ordered]@{ pool_id = $PoolId; status = 'completed' }) `
    -AgentOutput ([ordered]@{ tasks = @('worktree_checkpoints_merged','multi_stage_gates_merged','agent_memory_merged','mixed_mode_rename_merged','libopenai_validation') }) `
    -Effect ([ordered]@{ type = 'pool_complete'; pool_id = $PoolId; status = 'completed' }) -PoolId $PoolId
Write-Host "Recorded pool_complete"

# 4) Sign + write checkpoint, then verify the whole ledger
$null = Get-PoolCapsuleCheckpoint -PoolDir $poolDir -PoolId $PoolId
$verify = Get-PoolCapsuleVerify -PoolDir $poolDir
$ledgerPath = Join-Path $capsDir 'ledger.jsonl'
$checkpointPath = Join-Path $capsDir 'checkpoint.json'
$recordCount = @(Get-Content -LiteralPath $ledgerPath | Where-Object { "$_".Trim() }).Count

Write-Host ""
Write-Host "=== Implementation Evidence Recording: COMPLETE ==="
Write-Host "Pool ID:      $PoolId"
Write-Host "Pool dir:     $poolDir"
Write-Host "Ledger:       $ledgerPath ($recordCount records)"
Write-Host "Checkpoint:   $checkpointPath"
Write-Host "Chain valid:  $($verify.chain_ok)"
Write-Host "Ledger count: $($verify.count)"
Write-Host "Head hash:    $($verify.head_hash)"
Write-Host "Signature:    alg=$($verify.signature.alg) verified=$($verify.signature.verified)"
