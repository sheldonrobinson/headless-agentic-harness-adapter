<#>
.SYNOPSIS
    pool-runner.ps1 - Pool Runner for the Headless Agentic Harness Adapter (PowerShell)
.DESCRIPTION
    PowerShell twin of pool-runner.sh. Extends the multi-harness adapter into a
    heterogeneous agent POOL:
      - a task DAG (pool-task manifest) instead of one shared task,
      - one git worktree per task (workspace isolation),
      - a coordinator with claim/dead-worker requeue semantics,
      - a strictly sequential merge queue into the base branch
        (merge -> optional test gate -> done; conflict/test failure -> REVISE
         the task back to a worker instance),
      - an Agent Action Capsule evidence ledger: hash-chained append-only
        records with declared canonicalization (CPB discipline) and a signed
        checkpoint (Ed25519 via openssl when available).
    Native PowerShell only: ConvertFrom-Json, git, .NET SHA-256, openssl
    (optional for signatures). Sourced by bin/haha.ps1 after
    haha-harness-adapter.ps1.
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:ScriptDir = $PSScriptRoot
$script:PoolGatesLoaded = $false
$script:WorktreeCheckpointLoaded = $false

# Load gate and checkpoint modules if available
if (Test-Path (Join-Path $script:ScriptDir "pool-gates.ps1")) { 
    . (Join-Path $script:ScriptDir "pool-gates.ps1") 
    $script:PoolGatesLoaded = $true 
}
if (Test-Path (Join-Path $script:ScriptDir "worktree-checkpoint.ps1")) { 
    . (Join-Path $script:ScriptDir "worktree-checkpoint.ps1") 
    $script:WorktreeCheckpointLoaded = $true 
}

$script:PoolCapsuleCanon = 'json-sortkeys-compact-ascii'
$script:PoolGenesisHash = ('0' * 64)

# --- Property access helpers (strict-mode safe for PSCustomObject) -------------
function Get-ObjProp {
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

# --- Environment discovery (host script scope first, then process env) ---------
function Get-PoolVar {
    param([string]$Name, $Default)
    $v = Get-Variable -Name $Name -Scope Script -ErrorAction SilentlyContinue
    if ($null -ne $v -and $null -ne $v.Value -and "$($v.Value)" -ne '') { return $v.Value }
    return $Default
}

function Get-PoolStateBase {
    $sb = Get-PoolVar 'HahaStateBase' $env:HAHA_STATE_BASE
    if (-not $sb) { $sb = Join-Path (Get-PoolVar 'Workspace' (Get-Location).Path) '.haha' }
    return $sb
}

# --- Basic helpers ---------------------------------------------------------------
function Get-PoolNow { return (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ') }

function Get-PoolSha256 {
    param([string]$Text)
    $bytes = [Text.Encoding]::UTF8.GetBytes($Text)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha.ComputeHash($bytes)) -replace '-', '').ToLowerInvariant() }
    finally { $sha.Dispose() }
}

function Get-PoolCapsuleKeyPath { return (Join-Path (Get-PoolStateBase) 'capsule-key.pem') }

function Get-PoolDir { param([string]$PoolId) return (Join-Path (Get-PoolStateBase) "pool\$PoolId") }
function Get-PoolStateFile { param([string]$PoolId) return (Join-Path (Get-PoolDir $PoolId) 'pool-state.json') }

function ConvertTo-CanonicalPoolJsonInner {
    # Canonical form: sorted keys, compact. Mirrors jq -Sc (json-sortkeys-compact).
    # NOTE branch order matters: [ordered] dictionaries are also IEnumerable,
    # so the IDictionary test must come first.
    param($Obj)
    if ($null -eq $Obj) { return 'null' }
    if ($Obj -is [bool]) { if ($Obj) { return 'true' } else { return 'false' } }
    if ($Obj -is [sbyte] -or $Obj -is [byte] -or $Obj -is [int] -or $Obj -is [long] -or
        $Obj -is [double] -or $Obj -is [decimal] -or $Obj -is [single]) { return "$Obj" }
    # ConvertFrom-Json (Newtonsoft) auto-parses ISO 8601 timestamp strings into
    # [datetime]; canonical output must reproduce the original 'Z' form or the
    # re-read ledger digests would never match the ones written.
    if ($Obj -is [datetime] -or $Obj -is [datetimeoffset]) {
        $dt = $Obj
        if ($dt -is [datetimeoffset]) { $dt = $dt.UtcDateTime }
        elseif ($dt.Kind -eq [DateTimeKind]::Local) { $dt = $dt.ToUniversalTime() }
        # Kind=Unspecified is assumed to already be UTC ('Z' was in the source).
        $ci = [Globalization.CultureInfo]::InvariantCulture
        if ($dt.Millisecond -ne 0) {
            return '"' + $dt.ToString('yyyy-MM-ddTHH:mm:ss.fffZ', $ci) + '"'
        }
        return '"' + $dt.ToString('yyyy-MM-ddTHH:mm:ssZ', $ci) + '"'
    }
    if ($Obj -is [string]) {
        # jq-compatible string escaping: \" \\ \b \f \n \r \t and \u00XX for
        # the remaining control characters; other characters stay literal.
        $sb = [Text.StringBuilder]::new()
        $null = $sb.Append('"')
        foreach ($ch in $Obj.ToCharArray()) {
            $code = [int]$ch
            if ($code -eq 34) { $null = $sb.Append('\"') }
            elseif ($code -eq 92) { $null = $sb.Append('\\') }
            elseif ($code -eq 8) { $null = $sb.Append('\b') }
            elseif ($code -eq 12) { $null = $sb.Append('\f') }
            elseif ($code -eq 10) { $null = $sb.Append('\n') }
            elseif ($code -eq 13) { $null = $sb.Append('\r') }
            elseif ($code -eq 9) { $null = $sb.Append('\t') }
            elseif ($code -lt 0x20) { $null = $sb.Append('\u{0:x4}' -f $code) }
            else { $null = $sb.Append($ch) }
        }
        $null = $sb.Append('"')
        return $sb.ToString()
    }
    if ($Obj -is [System.Collections.IDictionary]) {
        $pairs = @()
        foreach ($k in ($Obj.Keys | Sort-Object)) {
            $pairs += '"' + "$k" + '":' + (ConvertTo-CanonicalPoolJsonInner $Obj[$k])
        }
        return '{' + ($pairs -join ',') + '}'
    }
    if ($Obj -is [System.Collections.IEnumerable]) {
        $parts = @()
        foreach ($item in $Obj) { $parts += ConvertTo-CanonicalPoolJsonInner $item }
        return '[' + ($parts -join ',') + ']'
    }
    if ($Obj -is [System.Management.Automation.PSCustomObject]) {
        $pairs = @()
        foreach ($p in ($Obj.PSObject.Properties | Sort-Object Name)) {
            $pairs += '"' + $p.Name + '":' + (ConvertTo-CanonicalPoolJsonInner $p.Value)
        }
        return '{' + ($pairs -join ',') + '}'
    }
    return '"' + "$Obj" + '"'
}

function ConvertTo-PoolCanonicalJson {
    param($Obj)
    return ConvertTo-CanonicalPoolJsonInner $Obj
}

# --- Git / shell invocation (native, stderr captured, no Stop-action) -------------
function Invoke-PoolGit {
    # Returns @{ code; out } - never throws on nonzero git exit.
    param([string]$RepoPath, [string[]]$GitArgs)
    $out = ''
    $code = 1
    $oldEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $out = & git -C $RepoPath @GitArgs 2>&1 | Out-String
        $code = $LASTEXITCODE
    }
    catch { $out = "$($_.Exception.Message)"; $code = 1 }
    finally { $ErrorActionPreference = $oldEap }
    return @{ code = $code; out = $out.Trim() }
}

function Invoke-PoolCommand {
    # Run a shell command string in a directory; returns @{ code; out }.
    # Uses sh -c when available (WSL/git-bash), else cmd /c on Windows.
    param([string]$WorkingDir, [string]$Command)
    $sh = Get-Command sh -ErrorAction SilentlyContinue
    $oldEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        Push-Location $WorkingDir
        try {
            if ($sh) {
                $out = & sh -c $Command 2>&1 | Out-String
            }
            else {
                $out = & cmd.exe /c $Command 2>&1 | Out-String
            }
            return @{ code = $LASTEXITCODE; out = $out.Trim() }
        }
        finally { Pop-Location }
    }
    catch { return @{ code = 1; out = "$($_.Exception.Message)" } }
    finally { $ErrorActionPreference = $oldEap }
}

# --- Pool lock (directory creation is atomic; stale locks are broken) ------------
function Test-PoolLockAcquire {
    param([string]$Dir)
    $lock = Join-Path $Dir '.lock'
    try { New-Item -ItemType Directory -Path $Dir -Force -ErrorAction SilentlyContinue | Out-Null } catch { }
    $waited = 0
    while ($true) {
        try {
            New-Item -ItemType Directory -Path $lock -ErrorAction Stop | Out-Null
            return $true
        }
        catch {
            $stale = $false
            try {
                $info = Get-Item -LiteralPath $lock -ErrorAction SilentlyContinue
                if ($info -and ((Get-Date) - $info.CreationTime).TotalMinutes -gt 1) { $stale = $true }
            } catch { }
            if ($stale) {
                try { Remove-Item -LiteralPath $lock -Recurse -Force -ErrorAction SilentlyContinue } catch { }
                continue
            }
            $waited++
            if ($waited -ge 240) {
                try { Remove-Item -LiteralPath $lock -Recurse -Force -ErrorAction SilentlyContinue } catch { }
                return $false
            }
            Start-Sleep -Milliseconds 250
        }
    }
}

function Remove-PoolLock {
    param([string]$Dir)
    try { Remove-Item -LiteralPath (Join-Path $Dir '.lock') -Recurse -Force -ErrorAction SilentlyContinue } catch { }
}

# --- Capsule evidence ledger (native Agent Action Capsule recording) -------------
function Add-PoolCapsuleRecord {
    # Returns the record hash; callers may ignore it.
    param(
        [string]$PoolDir,
        [string]$Action,
        [string]$Verdict,
        $Payload = $null,
        $AgentOutput = $null,
        $Effect = $null,
        [string]$PoolId
    )
    $capsDir = Join-Path $PoolDir 'capsules'
    try { New-Item -ItemType Directory -Path $capsDir -Force | Out-Null } catch { }
    $ledger = Join-Path $capsDir 'ledger.jsonl'
    $seq = 1
    $prev = $script:PoolGenesisHash
    $lines = @()
    if (Test-Path -LiteralPath $ledger) {
        $lines = @(Get-Content -LiteralPath $ledger -ErrorAction SilentlyContinue | Where-Object { "$_".Trim() })
    }
    if ($lines.Count -gt 0) {
        $seq = $lines.Count + 1
        try {
            $lastRec = $lines[-1] | ConvertFrom-Json
            $h = Get-ObjProp $lastRec 'record_hash'
            if ($h) { $prev = "$h" }
        } catch { }
    }
    $ts = Get-PoolNow
    $capsule = [ordered]@{
        action       = $Action
        operator     = $(if ($env:HAHA_POOL_OPERATOR) { $env:HAHA_POOL_OPERATOR } else { 'haha-pool' })
        developer    = $(if ($env:HAHA_POOL_DEVELOPER) { $env:HAHA_POOL_DEVELOPER } else { 'haha/pool-runner' })
        verdict      = $Verdict
        pool_id      = $PoolId
        ts           = $ts
        payload      = $Payload
        agent_output = $AgentOutput
        effect       = $Effect
        model        = $null
    }
    $canon = ConvertTo-PoolCanonicalJson $capsule
    $pdigest = Get-PoolSha256 $canon
    $rh = Get-PoolSha256 "$prev`n$pdigest`n$seq`n"
    $record = [ordered]@{
        seq              = $seq
        ts               = $ts
        capsule          = $capsule
        canonicalization = $script:PoolCapsuleCanon
        payload_digest   = $pdigest
        prev_hash        = $prev
        record_hash      = $rh
    }
    # Append without a BOM so byte-digest verification stays portable.
    $sw = [IO.StreamWriter]::new($ledger, $true, [Text.UTF8Encoding]::new($false))
    try { $null = $sw.WriteLine((ConvertTo-PoolCanonicalJson $record)) } finally { $sw.Dispose() }
    return $rh
}

function Get-PoolCapsuleCheckpoint {
    param([string]$PoolDir, [string]$PoolId)
    $capsDir = Join-Path $PoolDir 'capsules'
    $ledger = Join-Path $capsDir 'ledger.jsonl'
    $count = 0
    $head = $script:PoolGenesisHash
    if (Test-Path -LiteralPath $ledger) {
        $lines = @(Get-Content -LiteralPath $ledger -ErrorAction SilentlyContinue | Where-Object { "$_".Trim() })
        $count = $lines.Count
        if ($count -gt 0) {
            try {
                $h = Get-ObjProp ($lines[-1] | ConvertFrom-Json) 'record_hash'
                if ($h) { $head = "$h" }
            } catch { }
        }
    }
    $cp = [ordered]@{
        pool_id          = $PoolId
        ledger           = 'ledger.jsonl'
        size             = $count
        head_hash        = $head
        ts               = (Get-PoolNow)
        canonicalization = $script:PoolCapsuleCanon
        signature_alg    = 'none'
        key_id           = $null
        signature        = $null
    }
    $openssl = Get-Command openssl -ErrorAction SilentlyContinue
    if ($openssl) {
        $key = Get-PoolCapsuleKeyPath
        $pub = "$key.pub.pem"
        try {
            if (-not (Test-Path -LiteralPath $key)) {
                # cmd.exe does not treat single quotes as quoting characters;
                # use double quotes so openssl sees the bare Windows path.
                $null = Invoke-PoolCommand (Get-PoolStateBase) "openssl genpkey -algorithm ed25519 -out `"$key`""
            }
            if (Test-Path -LiteralPath $key) {
                $null = Invoke-PoolCommand (Get-PoolStateBase) "openssl pkey -in `"$key`" -pubout -out `"$pub`""
                if (Test-Path -LiteralPath $pub) {
                    $body = [ordered]@{ }
                    foreach ($k in @('pool_id', 'ledger', 'size', 'head_hash', 'ts', 'canonicalization')) {
                        $body[$k] = $cp[$k]
                    }
                    $bodyJson = ConvertTo-PoolCanonicalJson $body
                    $tmpBody = [IO.Path]::GetTempFileName()
                    $tmpSig = [IO.Path]::GetTempFileName()
                    try {
                        [IO.File]::WriteAllText($tmpBody, $bodyJson, [Text.UTF8Encoding]::new($false))
                        $null = Invoke-PoolCommand (Get-PoolStateBase) "openssl pkeyutl -sign -rawin -inkey `"$key`" -in `"$tmpBody`" -out `"$tmpSig`""
                        if ((Test-Path -LiteralPath $tmpSig) -and ((Get-Item -LiteralPath $tmpSig).Length -gt 0)) {
                            $sig = [Convert]::ToBase64String([IO.File]::ReadAllBytes($tmpSig))
                            $kid = Get-PoolSha256 ([IO.File]::ReadAllText($pub))
                            $cp['signature_alg'] = 'Ed25519'
                            $cp['key_id'] = $kid
                            $cp['signature'] = $sig
                        }
                    }
                    finally { Remove-Item -LiteralPath $tmpBody, $tmpSig -Force -ErrorAction SilentlyContinue }
                }
            }
        } catch { }
    }
    Set-ContentNoBom -LiteralPath (Join-Path $capsDir 'checkpoint.json') -Value (ConvertTo-PoolCanonicalJson $cp)
    return $cp
}

function Set-ContentNoBom {
    param([string]$LiteralPath, [string]$Value)
    $sw = [IO.StreamWriter]::new($LiteralPath, $false, [Text.UTF8Encoding]::new($false))
    try { $sw.Write($Value); $sw.Write("`n") } finally { $sw.Dispose() }
}

function Get-PoolCapsuleVerify {
    param([string]$PoolDir)
    $capsDir = Join-Path $PoolDir 'capsules'
    $ledger = Join-Path $capsDir 'ledger.jsonl'
    $prev = $script:PoolGenesisHash
    $seq = 0
    $chainOk = $true
    if (Test-Path -LiteralPath $ledger) {
        $lines = @(Get-Content -LiteralPath $ledger -ErrorAction SilentlyContinue | Where-Object { "$_".Trim() })
        foreach ($line in $lines) {
            $seq++
            try {
                $rec = $line | ConvertFrom-Json
                $rseq = [string](Get-ObjProp $rec 'seq' '-1')
                $rprev = [string](Get-ObjProp $rec 'prev_hash' '')
                $pd = [string](Get-ObjProp $rec 'payload_digest' '')
                $rh = [string](Get-ObjProp $rec 'record_hash' '')
                $pdExp = Get-PoolSha256 (ConvertTo-PoolCanonicalJson (Get-ObjProp $rec 'capsule'))
                $rhExp = Get-PoolSha256 "$prev`n$pd`n$seq`n"
                if ($rseq -ne "$seq") { $chainOk = $false }
                if ($rprev -ne $prev) { $chainOk = $false }
                if ($pd -ne $pdExp) { $chainOk = $false }
                if ($rh -ne $rhExp) { $chainOk = $false }
                $prev = $rh
            } catch { $chainOk = $false }
        }
    }
    $sigInfo = [ordered]@{ verified = $false; alg = 'none'; key_id = $null; note = 'no checkpoint' }
    $cpFile = Join-Path $capsDir 'checkpoint.json'
    if (Test-Path -LiteralPath $cpFile) {
        try {
            $cp = Get-Content -LiteralPath $cpFile -Raw | ConvertFrom-Json
            $alg = [string](Get-ObjProp $cp 'signature_alg' 'none')
            $kid = [string](Get-ObjProp $cp 'key_id' '')
            $sig = [string](Get-ObjProp $cp 'signature' '')
            if ($alg -eq 'Ed25519' -and $sig) {
                $pub = "$(Get-PoolCapsuleKeyPath).pub.pem"
                $body = [ordered]@{ }
                foreach ($k in @('pool_id', 'ledger', 'size', 'head_hash', 'ts', 'canonicalization')) {
                    $v = Get-ObjProp $cp $k
                    $body[$k] = $v
                }
                $bodyJson = ConvertTo-PoolCanonicalJson $body
                $tmpBody = [IO.Path]::GetTempFileName()
                $tmpSig = [IO.Path]::GetTempFileName()
                try {
                    [IO.File]::WriteAllText($tmpBody, $bodyJson, [Text.UTF8Encoding]::new($false))
                    [IO.File]::WriteAllBytes($tmpSig, [Convert]::FromBase64String($sig))
                    $openssl = Get-Command openssl -ErrorAction SilentlyContinue
                    $null = Invoke-PoolCommand (Get-PoolStateBase) "openssl pkeyutl -verify -rawin -pubin -inkey `"$pub`" -sigfile `"$tmpSig`" -in `"$tmpBody`""
                    if ($LASTEXITCODE -eq 0) {
                        $sigInfo = [ordered]@{ verified = $true; alg = 'Ed25519'; key_id = $kid; note = $null }
                    }
                    else {
                        $sigInfo = [ordered]@{ verified = $false; alg = 'Ed25519'; key_id = $kid; note = 'signature check failed' }
                    }
                }
                catch {
                    $sigInfo = [ordered]@{ verified = $false; alg = 'Ed25519'; key_id = $kid; note = 'signature not decodable' }
                }
                finally { Remove-Item -LiteralPath $tmpBody, $tmpSig -Force -ErrorAction SilentlyContinue }
            }
            else {
                $sigInfo = [ordered]@{ verified = $false; alg = 'none'; key_id = $null; note = 'unsigned checkpoint (openssl unavailable at pool time)' }
            }
        } catch {
            $sigInfo = [ordered]@{ verified = $false; alg = 'none'; key_id = $null; note = 'unreadable checkpoint' }
        }
    }
    return [ordered]@{ chain_ok = $chainOk; count = $seq; head_hash = $prev; signature = $sigInfo }
}

# --- Manifest validation -----------------------------------------------------------
function Test-PoolManifestValidate {
    # Returns @{ valid = $true; tasks = [...]; testCommand = ... }
    # or       @{ valid = $false; error = ... }.
    param([string]$ManifestJson)
    
    # --- VALIDATE GATES ---
    if ($script:PoolGatesLoaded) {
        $m = $null
        try { $m = $ManifestJson | ConvertFrom-Json } catch { }
        if ($m -and -not (Test-ManifestGates -Manifest $m)) {
            return @{ valid = $false; error = "Invalid gates in manifest" }
        }
    }
    
    $m = $null
    try { $m = $ManifestJson | ConvertFrom-Json } catch {
        return @{ valid = $false; error = "manifest is not valid JSON: $($_.Exception.Message)" }
    }
    $tasksRaw = Get-ObjProp $m 'tasks'
    if ($null -eq $tasksRaw) { return @{ valid = $false; error = 'manifest must contain a non-empty tasks array' } }
    $taskList = @($tasksRaw)
    if ($taskList.Count -eq 0) { return @{ valid = $false; error = 'manifest must contain a non-empty tasks array' } }
    foreach ($t in $taskList) {
        $tid = Get-ObjProp $t 'id'
        if (-not $tid) { return @{ valid = $false; error = 'every task requires a non-empty id' } }
        $prompt = Get-ObjProp $t 'prompt'
        $wc = Get-ObjProp $t 'workCommand'
        if (-not $prompt -and -not $wc) {
            return @{ valid = $false; error = 'every task requires prompt (or workCommand)' }
        }
    }
    $ids = @($taskList | ForEach-Object { "$(Get-ObjProp $_ 'id')" })
    if (@($ids | Select-Object -Unique).Count -ne @($ids).Count) {
        return @{ valid = $false; error = 'duplicate task ids' }
    }
    foreach ($t in $taskList) {
        foreach ($dep in @($(Get-ObjProp $t 'dependsOn' @()) | Where-Object { $_ })) {
            if ($ids -notcontains "$dep") {
                return @{ valid = $false; error = "unknown dependency: $dep" }
            }
        }
    }
    # Kahn topological sort: detect cycles.
    $doneIds = @()
    $todo = $taskList
    $cycle = $false
    while (@($todo).Count -gt 0) {
        $ready = @($todo | Where-Object {
            $tk = $_
            $deps = @($(Get-ObjProp $tk 'dependsOn' @()) | Where-Object { $_ })
            @($deps | Where-Object { $doneIds -notcontains "$_" }).Count -eq 0
        })
        if ($ready.Count -eq 0) { $cycle = $true; break }
        $doneIds += @($ready | ForEach-Object { "$(Get-ObjProp $_ 'id')" })
        $todo = @($todo | Where-Object { $doneIds -notcontains "$(Get-ObjProp $_ 'id')" })
    }
    if ($cycle) { return @{ valid = $false; error = 'dependency cycle detected' } }
    # Normalize: defaults + stable manifest order.
    $normalized = @()
    for ($i = 0; $i -lt $taskList.Count; $i++) {
        $t = $taskList[$i]
        $normalized += [ordered]@{
            id          = "$(Get-ObjProp $t 'id')"
            order       = $i
            title       = "$(Get-ObjProp $t 'title' (Get-ObjProp $t 'id'))"
            prompt      = Get-ObjProp $t 'prompt'
            dependsOn   = @($(Get-ObjProp $t 'dependsOn' @()) | Where-Object { $_ } | ForEach-Object { "$_" })
            files       = @($(Get-ObjProp $t 'files' @()) | Where-Object { $_ } | ForEach-Object { "$_" })
            harness     = Get-ObjProp $t 'harness'
            workCommand = Get-ObjProp $t 'workCommand'
            testCommand = Get-ObjProp $t 'testCommand'
        }
    }
    return @{
        valid       = $true
        tasks       = $normalized
        testCommand = (Get-ObjProp $m 'testCommand')
    }
}

# --- State helpers (all callers hold the pool lock) ---------------------------------
function Get-PoolState {
    param([string]$StateFile)
    if (Test-Path -LiteralPath $StateFile) {
        try { return (Get-Content -LiteralPath $StateFile -Raw -ErrorAction Stop | ConvertFrom-Json) } catch { return $null }
    }
    return $null
}

function Save-PoolState {
    param([string]$StateFile, $State)
    Set-ContentNoBom -LiteralPath $StateFile -Value (ConvertTo-PoolCanonicalJson $State)
}

function Get-PoolTaskById {
    param($State, [string]$TaskId)
    foreach ($t in @($State.tasks)) { if ("$(Get-ObjProp $t 'id')" -eq $TaskId) { return $t } }
    return $null
}

# Requeue a claimed/working/readyToMerge task (dead worker, merge conflict,
# failed test gate). Bumps attempts; terminal failure beyond maxAttempts.
function Invoke-PoolRequeueTask {
    param([string]$StateFile, [string]$TaskId, [string]$Feedback, [string]$PoolDir, [string]$PoolId)
    if (-not (Test-PoolLockAcquire $PoolDir)) { return 'queued' }
    try {
        $state = Get-PoolState $StateFile
        if ($null -eq $state) { return 'queued' }
        $max = 3
        if ($null -ne (Get-ObjProp $state 'options')) {
            $max = [int](Get-ObjProp (Get-ObjProp $state 'options') 'maxAttemptsPerTask' 3)
        }
        $newState = 'queued'
        foreach ($t in @($state.tasks)) {
            if ("$(Get-ObjProp $t 'id')" -eq $TaskId) {
                $t.attempts = [int](Get-ObjProp $t 'attempts' 0) + 1
                $t.feedback = $Feedback
                if ([int]$t.attempts -ge $max) { $t.state = 'failed' } else { $t.state = 'queued' }
                $newState = "$($t.state)"
                $t.claimedBy = $null
                $t.claimAt = $null
            }
        }
        foreach ($i in @($state.instances)) {
            if ("$(Get-ObjProp $i 'currentTask')" -eq $TaskId) {
                $i.state = 'idle'
                $i.currentTask = $null
            }
        }
        $state.updatedAt = Get-PoolNow
        Save-PoolState $StateFile $state
        $verdict = if ($newState -eq 'failed') { 'blocked' } else { 'executed' }
        Add-PoolCapsuleRecord -PoolDir $PoolDir -Action 'task_requeue' -Verdict $verdict `
            -Payload ([ordered]@{ task_id = $TaskId; feedback = $Feedback }) `
            -Effect ([ordered]@{ type = 'task_requeue'; task_id = $TaskId }) -PoolId $PoolId | Out-Null
        return $newState
    }
    finally { Remove-PoolLock $PoolDir }
}

# --- Worker claim (holds the pool lock for the whole claim) -------------------------
function Invoke-PoolWorkerClaim {
    param([string]$StateFile, [string]$InstanceId, [string]$Harness, [int]$MaxParallel)
    $poolDir = Split-Path -Parent $StateFile
    if (-not (Test-PoolLockAcquire $poolDir)) { return $null }
    try {
        $state = Get-PoolState $StateFile
        if ($null -eq $state) { return $null }
        $working = @(@($state.instances) | Where-Object { "$(Get-ObjProp $_ 'state')" -eq 'working' }).Count
        if ($MaxParallel -gt 0 -and $working -ge $MaxParallel) { return $null }
        $candidates = @(@($state.tasks) | Where-Object {
            $t = $_
            if ("$(Get-ObjProp $t 'state')" -ne 'queued') { return $false }
            $h = [string](Get-ObjProp $t 'harness' '')
            if ($h -and $h -ne $Harness) { return $false }
            if (-not (Get-ObjProp $t 'prompt') -and -not (Get-ObjProp $t 'workCommand')) { return $false }
            foreach ($d in @($(Get-ObjProp $t 'dependsOn' @()) | Where-Object { $_ })) {
                $dep = Get-PoolTaskById $state "$d"
                if ($null -eq $dep -or "$(Get-ObjProp $dep 'state')" -ne 'done') { return $false }
            }
            return $true
        } | Sort-Object { [int](Get-ObjProp $_ 'order' 0) })
        if ($candidates.Count -eq 0) { return $null }
        $cand = "$(Get-ObjProp $candidates[0] 'id')"
        $poolId = "$(Get-ObjProp $state 'poolId')"
        $attempts = 0
        foreach ($t in @($state.tasks)) { if ("$(Get-ObjProp $t 'id')" -eq $cand) { $attempts = [int](Get-ObjProp $t 'attempts' 0) } }
        $sessionId = "$poolId-$cand-a$($attempts + 1)"
        foreach ($t in @($state.tasks)) {
            if ("$(Get-ObjProp $t 'id')" -eq $cand) {
                $t.state = 'working'
                $t.claimedBy = $InstanceId
                $t.claimAt = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
                $t.claimTs = (Get-PoolNow)
                $t.sessionId = $sessionId
            }
        }
        foreach ($i in @($state.instances)) {
            if ("$(Get-ObjProp $i 'id')" -eq $InstanceId) {
                $i.state = 'working'
                $i.currentTask = $cand
            }
        }
        $state.updatedAt = Get-PoolNow
        Save-PoolState $StateFile $state
        Add-PoolCapsuleRecord -PoolDir $poolDir -Action 'task_claim' -Verdict 'executed' `
            -Payload ([ordered]@{ task_id = $cand; instance = $InstanceId; harness = $Harness }) `
            -Effect ([ordered]@{ type = 'task_claim'; task_id = $cand; instance = $InstanceId }) -PoolId $poolId | Out-Null
        return $cand
    }
    finally { Remove-PoolLock $poolDir }
}

# --- Worker main loop (runs inside a PS job) ----------------------------------------
function Invoke-PoolWorkerMain {
    param([string]$StateFile, [string]$InstanceId, [string]$Harness, [string]$Tier, [int]$MaxParallel)
    $poolDir = Split-Path -Parent $StateFile
    $poolId = ''
    $state0 = Get-PoolState $StateFile
    if ($state0) { $poolId = "$(Get-ObjProp $state0 'poolId')" }
    while ($true) {
        $taskId = Invoke-PoolWorkerClaim -StateFile $StateFile -InstanceId $InstanceId -Harness $Harness -MaxParallel $MaxParallel
        if (-not $taskId) {
            $state = Get-PoolState $StateFile
            if ($null -eq $state) { return }
            $active = @(@($state.tasks) | Where-Object { "$(Get-ObjProp $_ 'state')" -in @('queued', 'working', 'readyToMerge') }).Count
            if ($active -eq 0) { return }
            Start-Sleep -Seconds 1
            continue
        }
        $state = Get-PoolState $StateFile
        $task = Get-PoolTaskById $state $taskId
        if (-not $task) { continue }
        $prompt = [string](Get-ObjProp $task 'prompt' '')
        $wt = [string](Get-ObjProp $task 'worktree' '')
        $branch = [string](Get-ObjProp $task 'branch' '')
        $session = [string](Get-ObjProp $task 'sessionId' '')
        $wc = [string](Get-ObjProp $task 'workCommand' '')
        $repo = [string](Get-ObjProp (Get-ObjProp $state 'repo') 'path' '')
        $baseBranch = [string](Get-ObjProp (Get-ObjProp $state 'repo') 'baseBranch' '')
        # Ensure the worktree exists (first claim: branch from the CURRENT base
        # tip so dependent tasks see their predecessors' merged work; a later
        # attempt reuses the branch that already carries the prior work).
        if ($wt -and -not (Test-Path -LiteralPath $wt)) {
            $branchCheck = Invoke-PoolGit $repo @('show-ref', '--verify', '--quiet', "refs/heads/$branch")
            if ($branchCheck.code -eq 0) {
                $null = Invoke-PoolGit $repo @('worktree', 'add', $wt, $branch)
            }
            else {
                $null = Invoke-PoolGit $repo @('worktree', 'add', '-b', $branch, $wt, "refs/heads/$baseBranch")
            }
        }
        $result = $null
        if ($wc) {
            # Non-LLM task: run the declared command inside the worktree.
            $runOut = @{ code = 1; out = 'worktree missing' }
            if (Test-Path -LiteralPath $wt) { $runOut = Invoke-PoolCommand $wt $wc }
            $ok = ($runOut.code -eq 0)
            $result = [ordered]@{
                success  = $ok
                decision = $(if ($ok) { 'WORKCOMMAND' } else { 'WORKCOMMAND_FAILED' })
                output   = $runOut.out
            }
        }
        else {
            # LLM task: full Worker/Reviewer loop inside the worktree.
            $opts = Get-ObjProp $task 'opts'
            $maxIter = [int](Get-ObjProp $opts 'maxIterations' 10)
            $maxAuto = [int](Get-ObjProp $opts 'maxAutonomousRetries' 3)
            $wg = [string](Get-ObjProp $opts 'workGuidelines' '')
            $rg = [string](Get-ObjProp $opts 'reviewGuidelines' '')
            try {
                $pushed = Test-Path -LiteralPath $wt
                if ($pushed) { Push-Location $wt }
                try {
                    $adapterPath = Join-Path (Get-PoolVar 'ScriptDir' (Split-Path -Parent $PSCommandPath)) 'haha-harness-adapter.ps1'
                    if (-not (Get-Command 'Invoke-HahaHarnessAdapterRun' -ErrorAction SilentlyContinue)) {
                        if (Test-Path -LiteralPath $adapterPath) { . $adapterPath }
                    }
                    $result = Invoke-HahaHarnessAdapterRun -Task $prompt -Harness $Harness -MaxIterations $maxIter `
                        -MaxAutonomousRetries $maxAuto -WorkGuidelines $wg -ReviewGuidelines $rg `
                        -SessionId $session -Tier $Tier
                }
                finally { if ($pushed) { Pop-Location } }
            }
            catch {
                $result = @{ success = $false; reason = "worker loop failed: $($_.Exception.Message)" }
            }
        }
        if (-not $result) { $result = @{ success = $false; reason = 'worker produced no result' } }
        # Extract success + reason from either hashtable or PSCustomObject.
        $okv = [bool](Get-ObjProp $result 'success' $false)
        $reason = 'task attempt failed'
        foreach ($k in @('reason', 'error', 'stage')) {
            $v = Get-ObjProp $result $k
            if ($v) { $reason = "$v"; break }
        }
        # Record the outcome under the lock.
        if (-not (Test-PoolLockAcquire $poolDir)) { return }
        try {
            $state = Get-PoolState $StateFile
            if ($null -eq $state) { return }
            if ($okv) {
                foreach ($t in @($state.tasks)) {
                    if ("$(Get-ObjProp $t 'id')" -eq $taskId) {
                        $t.state = 'readyToMerge'
                        $t.result = $result
                    }
                }
                $state.mergeQueue = @(@($state.mergeQueue)) + $taskId
                foreach ($i in @($state.instances)) {
                    if ("$(Get-ObjProp $i 'id')" -eq $InstanceId) {
                        $i.state = 'idle'
                        $i.currentTask = $null
                        $i.tasksDone = [int](Get-ObjProp $i 'tasksDone' 0) + 1
                    }
                }
                $state.updatedAt = Get-PoolNow
                Save-PoolState $StateFile $state
                Add-PoolCapsuleRecord -PoolDir $poolDir -Action 'task_review_shipped' -Verdict 'executed' `
                    -Payload ([ordered]@{ task_id = $taskId; instance = $InstanceId; harness = $Harness }) `
                    -AgentOutput $result `
                    -Effect ([ordered]@{ type = 'task_ready_to_merge'; task_id = $taskId }) -PoolId $poolId | Out-Null
            }
        }
        finally { Remove-PoolLock $poolDir }
        if (-not $okv) {
            Invoke-PoolRequeueTask -StateFile $StateFile -TaskId $taskId -Feedback $reason -PoolDir $poolDir -PoolId $poolId | Out-Null
        }
    }
}

# --- Coordinator: strictly sequential merge queue ------------------------------------
function Invoke-PoolMergeNext {
    # Returns a hashtable describing the outcome; never throws on git errors.
    param([string]$StateFile)
    $poolDir = Split-Path -Parent $StateFile
    if (-not (Test-PoolLockAcquire $poolDir)) { return @{ empty = $true } }
    $state = Get-PoolState $StateFile
    $taskId = $null
    $mq = Get-ObjProp $state 'mergeQueue' @()
    if (@($mq).Count -gt 0) { $taskId = "$(@($mq)[0])" }
    if (-not $taskId) {
        Remove-PoolLock $poolDir
        return @{ empty = $true }
    }
    $state.mergeQueue = @(@($mq) | Select-Object -Skip 1)
    $state.updatedAt = Get-PoolNow
    Save-PoolState $StateFile $state
    Remove-PoolLock $poolDir

    $state = Get-PoolState $StateFile
    $task = Get-PoolTaskById $state $taskId
    $repo = [string](Get-ObjProp (Get-ObjProp $state 'repo') 'path')
    $poolId = "$(Get-ObjProp $state 'poolId')"
    $branch = [string](Get-ObjProp $task 'branch')
    $wt = [string](Get-ObjProp $task 'worktree')
    # Git identity for commits created by the pool (merge commits, worktree
    # commits); repositories without user identity configured still work.
    $guser = if ($env:HAHA_POOL_GIT_USER) { $env:HAHA_POOL_GIT_USER } else { 'haha-pool' }
    $gemail = if ($env:HAHA_POOL_GIT_EMAIL) { $env:HAHA_POOL_GIT_EMAIL } else { 'haha-pool@localhost' }
    # Commit any outstanding worktree state (workCommand output, or an LLM
    # task that finished without committing) onto the task branch.
    if ($wt -and (Test-Path -LiteralPath $wt)) {
        $null = Invoke-PoolGit $wt @('-c', "user.name=$guser", '-c', "user.email=$gemail", 'add', '-A')
        $null = Invoke-PoolGit $wt @('-c', "user.name=$guser", '-c', "user.email=$gemail", 'commit', '-m', "haha-pool: task $taskId work")
    }
    # --- CHECKPOINT: Before merge ---
    if ($script:WorktreeCheckpointLoaded) {
        Invoke-WorktreeCheckpoint -PoolId $poolId -TaskId $taskId -Message "Pre-merge checkpoint"
    }

    # --- MULTI-STAGE GATES: Run gates before merge ---
    if ($script:PoolGatesLoaded) {
        $manifestPath = Join-Path $poolDir "manifest.json"
        if (Test-Path $manifestPath) {
            $manifest = Get-Content $manifestPath | ConvertFrom-Json
            $result = Invoke-TaskGates -PoolDir $poolDir -PoolId $poolId -TaskId $taskId -Manifest $manifest
            if ($result -eq 2) {
                Update-PoolTaskState -StateFile $StateFile -TaskId $taskId -State "manualReview"
                return @{ manual_review = $taskId }
            } elseif ($result -ne 0) {
                Update-PoolTaskState -StateFile $StateFile -TaskId $taskId -State "gateFailed"
                return @{ gate_failed = $taskId }
            }
        }
    }

    $pre = [string](Invoke-PoolGit $repo @('rev-parse', 'HEAD')).out
    $mergeRes = Invoke-PoolGit $repo @('-c', "user.name=$guser", '-c', "user.email=$gemail", 'merge', '--no-ff', $branch, '-m', "haha-pool: merge task $taskId (pool $poolId)")
    if ($mergeRes.code -ne 0) {
        $null = Invoke-PoolGit $repo @('merge', '--abort')
        Invoke-PoolRequeueTask -StateFile $StateFile -TaskId $taskId `
            -Feedback "merge conflict with latest base: $($mergeRes.out)" -PoolDir $poolDir -PoolId $poolId | Out-Null
        return @{ conflict = $taskId }
    }
    # Test gate (per-task testCommand, falling back to the pool-wide one).
    $test = [string](Get-ObjProp $task 'testCommand' '')
    if (-not $test) {
        $test = [string](Get-ObjProp (Get-ObjProp $state 'options') 'testCommand' '')
    }
    if ($test) {
        $testRes = Invoke-PoolCommand $repo $test
        if ($testRes.code -ne 0) {
            $null = Invoke-PoolGit $repo @('reset', '--hard', $pre)
            Invoke-PoolRequeueTask -StateFile $StateFile -TaskId $taskId `
                -Feedback "test gate failed: $($testRes.out)" -PoolDir $poolDir -PoolId $poolId | Out-Null
            return @{ test_failed = $taskId }
        }
    }
    # Merged: mark done, seal the capsule, clean the worktree and branch.
    $head = [string](Invoke-PoolGit $repo @('rev-parse', 'HEAD')).out
    if (-not (Test-PoolLockAcquire $poolDir)) { return @{ merged = $taskId; commit = $head } }
    try {
        $state = Get-PoolState $StateFile
        foreach ($t in @($state.tasks)) {
            if ("$(Get-ObjProp $t 'id')" -eq $taskId) {
                $t.state = 'done'
                $t.merge = [ordered]@{ commit = $head; at = (Get-PoolNow) }
            }
        }
        $state.repo.headSha = $head
        $state.updatedAt = Get-PoolNow
        Save-PoolState $StateFile $state
        Add-PoolCapsuleRecord -PoolDir $poolDir -Action 'task_merge' -Verdict 'executed' `
            -Payload ([ordered]@{ task_id = $taskId; commit = $head }) `
            -AgentOutput ([ordered]@{ commit = $head }) `
            -Effect ([ordered]@{ type = 'task_merge'; task_id = $taskId; commit = $head }) -PoolId $poolId | Out-Null

        # --- CHECKPOINT: After successful merge ---
        if ($script:WorktreeCheckpointLoaded) {
            Invoke-WorktreeCheckpoint -PoolId $poolId -TaskId $taskId -Message "Post-merge checkpoint"
        }
    }
    finally { Remove-PoolLock $poolDir }
    $keep = "$((Get-ObjProp (Get-ObjProp $state 'options') 'keepWorktrees' 'false'))"
    if ($keep -ne 'true' -and $keep -ne 'True') {
        $null = Invoke-PoolGit $repo @('worktree', 'remove', '--force', $wt)
        $null = Invoke-PoolGit $repo @('branch', '-d', $branch)
    }
    return @{ merged = $taskId; commit = $head }
}

# Propagate failure: dependents of failed/blocked tasks become blocked.
function Invoke-PoolPropagateBlocked {
    param([string]$StateFile)
    $poolDir = Split-Path -Parent $StateFile
    if (-not (Test-PoolLockAcquire $poolDir)) { return }
    try {
        $state = Get-PoolState $StateFile
        if ($null -eq $state) { return }
        $poolId = "$(Get-ObjProp $state 'poolId')"
        $changed = @()
        foreach ($t in @($state.tasks)) {
            $st = "$(Get-ObjProp $t 'state')"
            if ($st -notin @('queued', 'working', 'readyToMerge')) { continue }
            foreach ($d in @($(Get-ObjProp $t 'dependsOn' @()) | Where-Object { $_ })) {
                $dep = Get-PoolTaskById $state "$d"
                if ($dep -and "$(Get-ObjProp $dep 'state')" -in @('failed', 'blocked')) {
                    $changed += "$(Get-ObjProp $t 'id')"
                    break
                }
            }
        }
        if ($changed.Count -gt 0) {
            foreach ($t in @($state.tasks)) {
                if ("$(Get-ObjProp $t 'id')" -in $changed) { $t.state = 'blocked' }
            }
            $state.updatedAt = Get-PoolNow
            Save-PoolState $StateFile $state
            foreach ($tid in $changed) {
                Add-PoolCapsuleRecord -PoolDir $poolDir -Action 'task_blocked' -Verdict 'blocked' `
                    -Payload ([ordered]@{ task_id = $tid }) `
                    -Effect ([ordered]@{ type = 'task_blocked'; task_id = $tid }) -PoolId $poolId | Out-Null
            }
        }
    }
    finally { Remove-PoolLock $poolDir }
}

# --- Pool entry point -----------------------------------------------------------------
function Invoke-HahaPoolRun {
    # $OptsJson: {manifest|manifestPath, instances, repoPath, baseBranch,
    #   maxAttemptsPerTask, maxParallel, poolTimeoutSeconds, maxIterations,
    #   maxAutonomousRetries, tier, workGuidelines, reviewGuidelines,
    #   allowDirty, keepWorktrees}
    param([string]$OptsJson)
    $opts = $null
    try { $opts = $OptsJson | ConvertFrom-Json } catch {
        return @{ success = $false; error = 'options are not valid JSON' }
    }
    # --- Validate manifest -----------------------------------------------------------
    $manifest = Get-ObjProp $opts 'manifest'
    if (-not $manifest) {
        $mp = [string](Get-ObjProp $opts 'manifestPath' '')
        if ($mp -and (Test-Path -LiteralPath $mp)) {
            try { $manifest = Get-Content -LiteralPath $mp -Raw -ErrorAction Stop | ConvertFrom-Json } catch { $manifest = $null }
        }
    }
    if (-not $manifest) {
        return @{ success = $false; error = 'manifest or manifestPath is required' }
    }
    $manifestJson = if ($manifest -is [string]) { $manifest } else { ConvertTo-PoolCanonicalJson $manifest }
    $validated = Test-PoolManifestValidate $manifestJson
    if (-not $validated.valid) {
        return @{ success = $false; error = $validated.error }
    }
    # --- Validate instances -------------------------------------------------------------
    $rawInstances = @(Get-ObjProp $opts 'instances' @() | Where-Object { $_ })
    if ($rawInstances.Count -eq 0) {
        return @{ success = $false; error = 'at least one pool instance is required' }
    }
    $defaultTier = if ((Get-ObjProp $opts 'tier')) { "$(Get-ObjProp $opts 'tier')" } else { 'ultra' }
    $instances = @()
    for ($i = 0; $i -lt $rawInstances.Count; $i++) {
        $raw = $rawInstances[$i]
        $harness = ''; $tier = $defaultTier; $iid = "i$i"
        if ($raw -is [string]) { $harness = $raw }
        else {
            $harness = [string](Get-ObjProp $raw 'harness' '')
            $tier = [string](Get-ObjProp $raw 'tier' $defaultTier)
            $iid = [string](Get-ObjProp $raw 'id' "i$i")
        }
        $instances += [ordered]@{ id = $iid; harness = $harness; tier = $tier }
    }
    $scriptDir = Get-PoolVar 'ScriptDir' (Split-Path -Parent $PSCommandPath)
    $adapterPath = Join-Path $scriptDir 'haha-harness-adapter.ps1'
    if (-not (Get-Command 'Resolve-HarnessSettings' -ErrorAction SilentlyContinue)) {
        if (Test-Path -LiteralPath $adapterPath) { . $adapterPath }
    }
    foreach ($inst in $instances) {
        if (-not (Resolve-HarnessSettings -Harness $inst['harness'] -DefaultTier $inst['tier'])) {
            return @{ success = $false; error = "unknown harness: $($inst['harness'])" }
        }
    }
    # --- Validate repository ---------------------------------------------------------------
    $repo = [string](Get-ObjProp $opts 'repoPath' (Get-Location).Path)
    if ((Invoke-PoolGit $repo @('rev-parse', '--git-dir')).code -ne 0) {
        return @{ success = $false; error = "not a git repository: $repo" }
    }
    $base = [string](Get-ObjProp $opts 'baseBranch' '')
    if (-not $base) {
        $base = (Invoke-PoolGit $repo @('symbolic-ref', '--short', 'HEAD')).out
    }
    if (-not $base) {
        return @{ success = $false; error = 'could not determine base branch (detached HEAD?)' }
    }
    $allowDirty = ("$(Get-ObjProp $opts 'allowDirty' 'false')" -in @('true', 'True'))
    if (-not $allowDirty) {
        $statusRes = Invoke-PoolGit $repo @('status', '--porcelain')
        if ("$($statusRes.out)".Trim()) {
            return @{ success = $false; error = 'repository is dirty; commit or stash first, or pass allowDirty:true' }
        }
    }
    # --- Initialize pool state ---------------------------------------------------------------
    $baseSha = (Invoke-PoolGit $repo @('rev-parse', 'HEAD')).out
    $poolId = "haha-pool-$([DateTimeOffset]::UtcNow.ToUnixTimeSeconds())-$PID"
    $poolDir = Get-PoolDir $poolId
    $stateFile = Get-PoolStateFile $poolId
    New-Item -ItemType Directory -Path (Join-Path $poolDir 'worktrees') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $poolDir 'capsules') -Force | Out-Null
    # Normalize options.
    $optsNorm = [ordered]@{
        maxAttemptsPerTask   = [int](Get-ObjProp $opts 'maxAttemptsPerTask' 3)
        maxParallel          = [int](Get-ObjProp $opts 'maxParallel' 0)
        poolTimeoutSeconds   = [int](Get-ObjProp $opts 'poolTimeoutSeconds' 0)
        maxIterations        = [int](Get-ObjProp $opts 'maxIterations' 10)
        maxAutonomousRetries = [int](Get-ObjProp $opts 'maxAutonomousRetries' 3)
        tier                 = $defaultTier
        workGuidelines       = [string](Get-ObjProp $opts 'workGuidelines' '')
        reviewGuidelines     = [string](Get-ObjProp $opts 'reviewGuidelines' '')
        testCommand          = Get-ObjProp $opts 'testCommand' $null
        allowDirty           = $allowDirty
        keepWorktrees        = ("$(Get-ObjProp $opts 'keepWorktrees' 'false')" -in @('true', 'True'))
    }
    # Manifest-level testCommand is the pool-wide gate when the caller did
    # not pass one in options (per-task testCommand still takes precedence).
    if ($null -eq $optsNorm['testCommand'] -and $validated.testCommand) {
        $optsNorm['testCommand'] = $validated.testCommand
    }
    $wtDir = Join-Path $poolDir 'worktrees'
    $taskList = @()
    foreach ($t in $validated.tasks) {
        $taskList += [ordered]@{
            id          = $t['id']
            order       = $t['order']
            title       = $t['title']
            prompt      = $t['prompt']
            dependsOn   = $t['dependsOn']
            files       = $t['files']
            harness     = $t['harness']
            workCommand = $t['workCommand']
            testCommand = $t['testCommand']
            state       = 'queued'
            attempts    = 0
            claimedBy   = $null
            claimAt     = $null
            claimTs     = $null
            sessionId   = $null
            result      = $null
            feedback    = ''
            merge       = $null
            branch      = "haha/pool/$poolId/$($t['id'])"
            worktree    = (Join-Path $wtDir $t['id'])
            opts        = $optsNorm
        }
    }
    $state = [ordered]@{
        poolId     = $poolId
        createdAt  = (Get-PoolNow)
        updatedAt  = (Get-PoolNow)
        status     = 'running'
        repo       = [ordered]@{ path = $repo; baseBranch = $base; baseSha = $baseSha; headSha = $baseSha }
        instances  = @($instances | ForEach-Object {
            [ordered]@{ id = $_['id']; harness = $_['harness']; tier = $_['tier']; state = 'idle'; currentTask = $null; tasksDone = 0 }
        })
        tasks      = $taskList
        mergeQueue = @()
        options    = $optsNorm
    }
    Save-PoolState $stateFile $state
    Add-PoolCapsuleRecord -PoolDir $poolDir -Action 'pool_start' -Verdict 'executed' `
        -Payload ([ordered]@{ pool_id = $poolId; base = $base; tasks = @($validated.tasks | ForEach-Object { $_['id'] }) }) `
        -Effect ([ordered]@{ type = 'pool_start'; pool_id = $poolId }) -PoolId $poolId | Out-Null

    # --- Spawn workers (PS jobs; each dot-sources engine + adapter + pool runner) -----------
    $hahaPath = Join-Path $scriptDir 'haha.ps1'
    $stateBase = Get-PoolStateBase
    $jobs = @()
    foreach ($inst in $instances) {
        $job = Start-Job -ScriptBlock {
            param($Sf, $Iid, $H, $T, $Mp, $EnginePath, $AdapterP, $PoolP, $Sb)
            $env:HAHA_STATE_BASE = $Sb
            $env:HAHA_NO_MAIN = '1'
            . $EnginePath
            . $AdapterP
            . $PoolP
            Invoke-PoolWorkerMain -StateFile $Sf -InstanceId $Iid -Harness $H -Tier $T -MaxParallel $Mp
        } -ArgumentList $stateFile, $inst['id'], $inst['harness'], $inst['tier'], $optsNorm['maxParallel'], `
            $hahaPath, $adapterPath, (Join-Path $scriptDir 'pool-runner.ps1'), $stateBase
        $jobs += @{ Job = $job; Id = $inst['id'] }
    }

    # --- Coordinator loop -----------------------------------------------------------------
    $startUtc = [DateTime]::UtcNow
    $timeout = [int]$optsNorm['poolTimeoutSeconds']
    $alive = $true
    $timedOut = $false
    while ($alive) {
        # Drain the merge queue (strictly sequential).
        while ($true) {
            $s = Get-PoolState $StateFile
            $mq = Get-ObjProp $s 'mergeQueue' @()
            if (@($mq).Count -eq 0) { break }
            Invoke-PoolMergeNext -StateFile $StateFile | Out-Null
        }
        Invoke-PoolPropagateBlocked -StateFile $StateFile
        # Dead-worker requeue: a claim whose owning job is gone.
        $state = Get-PoolState $StateFile
        foreach ($t in @($state.tasks)) {
            if ("$(Get-ObjProp $t 'state')" -ne 'working') { continue }
            $owner = "$(Get-ObjProp $t 'claimedBy')"
            $jobObj = $null
            foreach ($j in $jobs) { if ("$($j.Id)" -eq $owner) { $jobObj = $j.Job; break } }
            if ($jobObj -and $jobObj.State -ne 'Running') {
                Invoke-PoolRequeueTask -StateFile $StateFile -TaskId "$(Get-ObjProp $t 'id')" `
                    -Feedback 'worker job died' -PoolDir $poolDir -PoolId $poolId | Out-Null
            }
        }
        $state = Get-PoolState $StateFile
        $active = @(@($state.tasks) | Where-Object { "$(Get-ObjProp $_ 'state')" -in @('queued', 'working', 'readyToMerge') }).Count
        $mq = Get-ObjProp $state 'mergeQueue' @()
        if ($active -eq 0 -and @($mq).Count -eq 0) { $alive = $false; break }
        if ($timeout -gt 0 -and ([DateTime]::UtcNow - $startUtc).TotalSeconds -ge $timeout) {
            $timedOut = $true
            foreach ($j in $jobs) { Stop-Job -Job $j.Job -ErrorAction SilentlyContinue }
            $alive = $false
            if (Test-PoolLockAcquire $poolDir) {
                try {
                    $state = Get-PoolState $StateFile
                    foreach ($t in @($state.tasks)) {
                        if ("$(Get-ObjProp $t 'state')" -in @('queued', 'working')) {
                            $t.state = 'failed'
                            $t.feedback = 'pool timeout'
                        }
                    }
                    $state.status = 'timeout'
                    $state.updatedAt = Get-PoolNow
                    Save-PoolState $StateFile $state
                }
                finally { Remove-PoolLock $poolDir }
            }
            break
        }
        Start-Sleep -Seconds 1
    }
    foreach ($j in $jobs) { Wait-Job -Job $j.Job -Timeout 60 -ErrorAction SilentlyContinue | Out-Null }
    foreach ($j in $jobs) { Remove-Job -Job $j.Job -Force -ErrorAction SilentlyContinue }
    # Drain any last-second completions.
    while ($true) {
        $s = Get-PoolState $StateFile
        $mq = Get-ObjProp $s 'mergeQueue' @()
        if (@($mq).Count -eq 0) { break }
        Invoke-PoolMergeNext -StateFile $StateFile | Out-Null
    }

    # --- Finalize: status, checkpoint, verification, summary ---------------------------------
    $state = Get-PoolState $StateFile
    $failed = @(@($state.tasks) | Where-Object { "$(Get-ObjProp $_ 'state')" -eq 'failed' }).Count
    $blocked = @(@($state.tasks) | Where-Object { "$(Get-ObjProp $_ 'state')" -eq 'blocked' }).Count
    if ($timedOut) { $status = 'timeout' }
    elseif (($failed + $blocked) -gt 0) { $status = 'failed' }
    else { $status = 'completed' }
    if (Test-PoolLockAcquire $poolDir) {
        try {
            $state = Get-PoolState $StateFile
            $state.status = $status
            $state.updatedAt = Get-PoolNow
            Save-PoolState $StateFile $state
        }
        finally { Remove-PoolLock $poolDir }
    }
    $cverdict = if ($status -eq 'completed') { 'executed' } else { 'blocked' }
    Add-PoolCapsuleRecord -PoolDir $poolDir -Action "pool_$status" -Verdict $cverdict `
        -Payload ([ordered]@{ pool_id = $poolId; status = $status }) `
        -AgentOutput ([ordered]@{ tasks = @(@($state.tasks) | ForEach-Object {
            [ordered]@{ id = Get-ObjProp $_ 'id'; state = Get-ObjProp $_ 'state'; attempts = Get-ObjProp $_ 'attempts'; merge = Get-ObjProp $_ 'merge' }
        }) }) `
        -Effect ([ordered]@{ type = 'pool_complete'; pool_id = $poolId; status = $status }) -PoolId $poolId | Out-Null
    $null = Get-PoolCapsuleCheckpoint -PoolDir $poolDir -PoolId $poolId
    $verify = Get-PoolCapsuleVerify -PoolDir $poolDir
    $ok = ($status -eq 'completed')
    return [ordered]@{
        success  = $ok
        poolId   = $poolId
        status   = $status
        base     = $base
        stateDir = $poolDir
        tasks    = @(@($state.tasks) | ForEach-Object {
            [ordered]@{
                id       = Get-ObjProp $_ 'id'
                state    = Get-ObjProp $_ 'state'
                attempts = Get-ObjProp $_ 'attempts'
                merge    = Get-ObjProp $_ 'merge'
                feedback = Get-ObjProp $_ 'feedback'
            }
        })
        repo     = [ordered]@{ path = $repo; baseBranch = $base; baseSha = $baseSha; headSha = "$(Get-ObjProp (Get-ObjProp $state 'repo') 'headSha')" }
        capsules = [ordered]@{
            ledger     = (Join-Path $poolDir 'capsules\ledger.jsonl')
            checkpoint = (Join-Path $poolDir 'capsules\checkpoint.json')
            count      = $verify['count']
            chain_ok   = $verify['chain_ok']
            signature  = $verify['signature']
        }
    }
}

function Invoke-HahaPoolStatus {
    # $PoolId empty = most recent pool; $VerifyCapsules default 'true'.
    param([string]$PoolId = '', [string]$VerifyCapsules = 'true')
    $stateBase = Get-PoolStateBase
    if (-not $PoolId) {
        $latest = Get-ChildItem -LiteralPath (Join-Path $stateBase 'pool') -Directory -ErrorAction SilentlyContinue |
            Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if ($latest) { $PoolId = $latest.Name }
    }
    $stateFile = Get-PoolStateFile $PoolId
    if (-not $PoolId -or -not (Test-Path -LiteralPath $stateFile)) {
        return @{ success = $false; error = 'no pool found' }
    }
    $poolDir = Get-PoolDir $PoolId
    $state = Get-PoolState $stateFile
    $capsVerify = $null
    if ($VerifyCapsules -eq 'true') { $capsVerify = Get-PoolCapsuleVerify -PoolDir $poolDir }
    return [ordered]@{
        success = $true
        pool    = [ordered]@{
            poolId     = Get-ObjProp $state 'poolId'
            status     = Get-ObjProp $state 'status'
            createdAt  = Get-ObjProp $state 'createdAt'
            updatedAt  = Get-ObjProp $state 'updatedAt'
            repo       = Get-ObjProp $state 'repo'
            tasks      = @(@($state.tasks) | ForEach-Object {
                [ordered]@{
                    id        = Get-ObjProp $_ 'id'
                    state     = Get-ObjProp $_ 'state'
                    attempts  = Get-ObjProp $_ 'attempts'
                    claimedBy = Get-ObjProp $_ 'claimedBy'
                    merge     = Get-ObjProp $_ 'merge'
                    feedback  = Get-ObjProp $_ 'feedback'
                }
            })
            mergeQueue = @($(Get-ObjProp $state 'mergeQueue' @()))
            instances  = @(@($state.instances))
        }
        capsuleVerification = $capsVerify
    }
}

# --- MCP handlers ----------------------------------------------------------------------
function Handle-PoolRun {
    param($Id, $Params)
    $paramsObj = JsonToDict $Params
    $manifest = Get-ObjProp $paramsObj 'manifest'
    $manifestPath = [string](Get-ObjProp $paramsObj 'manifestPath' '')
    if (-not $manifest -and $manifestPath) {
        if (-not (Test-Path -LiteralPath $manifestPath)) {
            return json-response -Id $Id -Error (mcp-error -Code -32602 -Message "manifestPath not found: $manifestPath")
        }
        try { $manifest = Get-Content -LiteralPath $manifestPath -Raw -ErrorAction Stop | ConvertFrom-Json } catch { $manifest = $null }
    }
    if (-not $manifest) {
        return json-response -Id $Id -Error (mcp-error -Code -32602 -Message 'manifest or manifestPath is required')
    }
    $opts = @{ }
    foreach ($p in $paramsObj.Keys) {
        if ($p -in @('manifestPath', 'manifest')) { continue }
        $opts[$p] = $paramsObj[$p]
    }
    $opts['manifest'] = $manifest
    $result = Invoke-HahaPoolRun -OptsJson (ConvertTo-PoolCanonicalJson $opts)
    return json-response -Id $Id -Result ([PSCustomObject]$result)
}

function Handle-PoolStatus {
    param($Id, $Params)
    $paramsObj = JsonToDict $Params
    $poolId = [string](Get-ObjProp $paramsObj 'poolId' '')
    $verify = 'true'
    $vRaw = Get-ObjProp $paramsObj 'verifyCapsules'
    if ($null -ne $vRaw) { $verify = "$vRaw".ToLowerInvariant() }
    $result = Invoke-HahaPoolStatus -PoolId $poolId -VerifyCapsules $verify
    return json-response -Id $Id -Result ([PSCustomObject]$result)
}

# Re-export when loaded as a real module; dot-sourced contexts keep the
# functions in the caller's scope instead.
if ($MyInvocation.MyCommand.ScriptBlock.Module) {
    Export-ModuleMember -Function Invoke-HahaPoolRun, Invoke-HahaPoolStatus, Test-PoolManifestValidate, Get-PoolCapsuleVerify
}
