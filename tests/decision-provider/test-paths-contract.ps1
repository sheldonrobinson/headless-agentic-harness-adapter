# PowerShell twin of tests/decision-provider/test-paths-contract.sh.
# Verifies that every repository path referenced by the manifests, packaging
# scripts and installers exists with the exact same case (Linux/ext4 safe),
# that no tracked text file carries a UTF-8 BOM, that shell scripts use LF and
# start with a shebang, and that the polyglot runners stay byte-identical.
#
# Usage: pwsh -NoProfile -ExecutionPolicy Bypass -File tests/decision-provider/test-paths-contract.ps1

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

# path_exists_exact <relative-path> -> $true when the path exists with exact case
function Test-PathExactCase {
    param([string]$RelativePath)
    $rel = $RelativePath -replace '^\./', ''
    $rel = $rel -replace '/', [System.IO.Path]::DirectorySeparatorChar
    $full = Join-Path $repoRoot $rel
    if (-not (Test-Path -LiteralPath $full)) { return $false }
    $dir = Split-Path -Parent $full
    $base = Split-Path -Leaf $full
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) { return $false }
    foreach ($entry in (Get-ChildItem -LiteralPath $dir -Force -ErrorAction SilentlyContinue)) {
        if ($entry.Name -ceq $base) { return $true }
    }
    return $false
}

Write-Host '== path and file hygiene contract =='

# --- 1. Canonical paths used by the runtime must exist (exact case) ----------
$canonicalPaths = @(
    'bin/haha.sh', 'bin/haha.ps1',
    'bin/haha-harness-adapter.sh', 'bin/haha-harness-adapter.ps1',
    'bin/decision-provider.sh', 'bin/decision-provider.psm1',
    'bin/mcp-sdk.sh', 'bin/mcp-sdk.psm1',
    'bin/script-runner', 'bin/script-runner.sh', 'bin/script-runner.ps1', 'bin/script-runner.cmd',
    'bin/package-mcpb.sh', 'bin/package-mcpb.ps1',
    'skills/headless-agentic-harness-adapter/SKILL.md',
    'skills/headless-agentic-harness-adapter/scripts/setup-haha.sh', 'skills/headless-agentic-harness-adapter/scripts/setup-haha.ps1',
    'skills/headless-agentic-harness-adapter/scripts/start-http-server.sh', 'skills/headless-agentic-harness-adapter/scripts/start-http-server.ps1',
    'io.github.sheldonrobinson.headless-agentic-harness-adapter/hooks/hooks.json',
    'io.github.sheldonrobinson.headless-agentic-harness-adapter/hooks/stop-hook.sh',
    'io.github.sheldonrobinson.headless-agentic-harness-adapter/hooks/stop-hook.ps1',
    'io.github.sheldonrobinson.headless-agentic-harness-adapter/commands/haha-loop.md',
    'io.github.sheldonrobinson.headless-agentic-harness-adapter/commands/cancel-haha.md',
    'io.github.sheldonrobinson.headless-agentic-harness-adapter/commands/help.md',
    'mcp.json', 'plugin.json', 'server.json', 'bpkg.json', 'package.sh', 'install.ps1', 'install.sh'
)
foreach ($p in $canonicalPaths) {
    if (Test-PathExactCase $p) {
        $script:Pass++
        Write-Host "  ok   canonical path exists: $p"
    }
    else {
        $script:Fail++
        Write-Host "  FAIL canonical path missing (case mismatch?): $p"
    }
}

# --- 2. Paths referenced by the JSON manifests must exist (exact case) ------
$manifestPaths = @()
$manifests = @(
    'mcp.json', 'plugin.json', 'server.json', 'bpkg.json',
    'packaging/mcpb/manifest.sh.json', 'packaging/mcpb/manifest.pwsh.json', 'packaging/mcpb/mcp.template.json'
)
foreach ($manifest in $manifests) {
    $manifestFile = Join-Path $repoRoot $manifest
    if (-not (Test-Path -LiteralPath $manifestFile)) { continue }
    $text = Get-Content -LiteralPath $manifestFile -Raw
    $matches = [regex]::Matches($text, '"(?<p>\./)?(?<path>(?:bin|skills|io\.github\.sheldonrobinson\.[A-Za-z0-9._-]+|commands|docs|references|tests|packaging)/[A-Za-z0-9._/-]+)"')
    foreach ($m in $matches) {
        $manifestPaths += $m.Groups['path'].Value
    }
}
$manifestPaths = @($manifestPaths | Sort-Object -Unique)
foreach ($p in $manifestPaths) {
    if (Test-PathExactCase $p) {
        $script:Pass++
        Write-Host "  ok   manifest path exists: $p"
    }
    else {
        $script:Fail++
        Write-Host "  FAIL manifest path missing (case mismatch?): $p"
    }
}
Assert-True 'manifest path references found' ($manifestPaths.Count -gt 0)

# --- 3. Paths referenced by the packaging scripts must exist (exact case) ---
$scriptPaths = @()
$packagingScripts = @('package.sh', 'bin/package-mcpb.sh', 'bin/package-mcpb.ps1', 'install.ps1', 'install.sh')
foreach ($s in $packagingScripts) {
    $file = Join-Path $repoRoot $s
    if (-not (Test-Path -LiteralPath $file)) { continue }
    $text = Get-Content -LiteralPath $file -Raw
    $matches = [regex]::Matches($text, '(?<![A-Za-z0-9_./-])(?<path>(?:bin|skills|io\.github\.sheldonrobinson\.[A-Za-z0-9._-]+|commands|docs|references)/[A-Za-z0-9._/-]+)')
    foreach ($m in $matches) {
        $scriptPaths += $m.Groups['path'].Value
    }
}
$scriptPaths = @($scriptPaths | Sort-Object -Unique)
foreach ($p in $scriptPaths) {
    if (Test-PathExactCase $p) {
        $script:Pass++
        Write-Host "  ok   script path exists: $p"
    }
    else {
        $script:Fail++
        Write-Host "  FAIL script path missing (case mismatch?): $p"
    }
}
Assert-True 'packaging script path references found' ($scriptPaths.Count -gt 0)

# --- 4. No tracked text file may start with a UTF-8 BOM --------------------
$tracked = @()
try {
    $tracked = @(git -C $repoRoot ls-files)
}
catch { $tracked = @() }
$bomFiles = @()
$crlfFiles = @()
$noShebang = @()
foreach ($f in $tracked) {
    if (-not $f) { continue }
    if ($f -match '\.(png|jpg|jpeg|gif|ico|pdf|zip|mcpb)$') { continue }
    $full = Join-Path $repoRoot $f
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { continue }
    $bytes = [System.IO.File]::ReadAllBytes($full)
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
        $bomFiles += $f
    }
    if ($f -like '*.sh' -and $f -ne 'package.sh') {
        $text = [System.Text.Encoding]::UTF8.GetString($bytes)
        if ($text.Contains("`r")) { $crlfFiles += $f }
        if ($bytes.Length -ge 2 -and -not ($bytes[0] -eq 0x23 -and $bytes[1] -eq 0x21)) { $noShebang += $f }
    }
}
Assert-Eq 'no tracked file carries a UTF-8 BOM' '' ($bomFiles -join ' ')
Assert-Eq 'no shell script uses CRLF line endings' '' ($crlfFiles -join ' ')
Assert-Eq 'every shell script starts with a shebang' '' ($noShebang -join ' ')

# The CRLF detector itself must be proven to detect CRLF, otherwise the
# assertion above could pass vacuously on any platform.
$crlfProbe = Join-Path ([System.IO.Path]::GetTempPath()) ("haha-crlf-probe-{0}.sh" -f [guid]::NewGuid().ToString('N'))
try {
    [System.IO.File]::WriteAllBytes($crlfProbe, [byte[]]@(0x23, 0x21, 0x2F, 0x75, 0x73, 0x72, 0x2F, 0x62, 0x69, 0x6E, 0x2F, 0x65, 0x6E, 0x76, 0x20, 0x62, 0x61, 0x73, 0x68, 0x0D, 0x0A, 0x65, 0x63, 0x68, 0x6F, 0x20, 0x70, 0x72, 0x6F, 0x62, 0x65, 0x0D, 0x0A))
    $probeBytes = [System.IO.File]::ReadAllBytes($crlfProbe)
    $probeText = [System.Text.Encoding]::UTF8.GetString($probeBytes)
    Assert-True 'CRLF detector recognises a CRLF file' ($probeText.Contains("`r"))
}
finally {
    Remove-Item -LiteralPath $crlfProbe -Force -ErrorAction SilentlyContinue
}

# --- 5. Polyglot runners stay byte-identical -------------------------------
$runnerSh = [System.IO.File]::ReadAllBytes((Join-Path $repoRoot 'bin\script-runner.sh'))
$runner = [System.IO.File]::ReadAllBytes((Join-Path $repoRoot 'bin\script-runner'))
$runnerPs1 = [System.IO.File]::ReadAllBytes((Join-Path $repoRoot 'bin\script-runner.ps1'))
$sameSh = ($runner.Length -eq $runnerSh.Length) -and (-not (Compare-Object $runner $runnerSh -SyncWindow 0))
$samePs1 = ($runnerPs1.Length -eq $runnerSh.Length) -and (-not (Compare-Object $runnerPs1 $runnerSh -SyncWindow 0))
Assert-True 'bin/script-runner matches bin/script-runner.sh' $sameSh
Assert-True 'bin/script-runner.ps1 matches bin/script-runner.sh' $samePs1

# --- 6. No legacy names may survive in the tracked tree --------------------
$legacyHits = @()
foreach ($legacy in @('ralph-wiggum-loop', 'RALPH_STATE_BASE', 'RALPH_DECISION', 'ra-ha', 'HaHa',
                    'Haha Wiggum', 'Haha Loop', 'ha_ha_',
                    'ha-ha-sh', 'ha-ha-pwsh', 'ha-ha-powershell', 'ha-ha-http',
                    'setup-Haha-loop',
                    'io.github.sheldonrobinson.haha', 'skills/haha', 'skills\haha',
                    'Haha.sh.mcpb', 'Haha.pwsh.mcpb')) {
    $hits = @()
    foreach ($f in $tracked) {
        if (-not $f) { continue }
        if ($f -like 'references/*') { continue }
        # The contract test itself necessarily spells out the legacy identifiers
        # it scans for, so it is excluded from its own scan.
        if ($f -like 'tests/decision-provider/test-paths-contract*') { continue }
        $full = Join-Path $repoRoot $f
        if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { continue }
        try { $text = Get-Content -LiteralPath $full -Raw -ErrorAction Stop } catch { continue }
        if ($text -and $text.Contains($legacy)) { $hits += $f }
    }
    if ($hits.Count -gt 0) { $legacyHits += "[${legacy}: $($hits -join ' ')]" }
}
Assert-Eq 'no legacy identifiers outside historical references' '' ($legacyHits -join ' ')

Write-Host "== passed: $script:Pass, failed: $script:Fail =="
if ($script:Fail -eq 0) { exit 0 } else { exit 1 }
