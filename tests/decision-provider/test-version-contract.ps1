#!/usr/bin/env pwsh
# Version contract test (PowerShell).
#
# The repository VERSION file is the single source of truth for the package
# version. Every manifest and both engines must agree with it, otherwise the
# published artifacts drift from the source tree.
#
# Usage: pwsh -File tests/decision-provider/test-version-contract.ps1

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$TestDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RepoRoot = (Resolve-Path (Join-Path $TestDir '..\..')).Path

$script:Pass = 0
$script:Fail = 0

function Assert-Eq {
    param([string]$Name, $Expected, $Actual)
    $e = if ($null -eq $Expected) { '<null>' } else { [string]$Expected }
    $a = if ($null -eq $Actual) { '<null>' } else { [string]$Actual }
    if ($e -eq $a) {
        $script:Pass++
        Write-Output "  ok   $Name"
    }
    else {
        $script:Fail++
        Write-Output "  FAIL $Name : expected '$e' but got '$a'"
    }
}

Write-Output '== powershell version contract =='

$versionFile = Join-Path $RepoRoot 'VERSION'
Assert-Eq 'VERSION file exists' 'True' (Test-Path -LiteralPath $versionFile)

$version = ((Get-Content -LiteralPath $versionFile -Raw) -replace '\s', '')
Assert-Eq 'VERSION is a semantic version' 'True' ([bool]($version -match '^\d+\.\d+\.\d+([-.+][0-9A-Za-z.-]+)?$'))

function Get-JsonVersion {
    param([string]$RelativePath)
    $obj = Get-Content -LiteralPath (Join-Path $RepoRoot $RelativePath) -Raw | ConvertFrom-Json
    return [string]$obj.version
}

function Get-JsonObject {
    param([string]$RelativePath)
    $obj = Get-Content -LiteralPath (Join-Path $RepoRoot $RelativePath) -Raw | ConvertFrom-Json
    return $obj
}

Assert-Eq 'plugin.json version' $version (Get-JsonVersion 'plugin.json')
Assert-Eq 'server.json version' $version (Get-JsonVersion 'server.json')
Assert-Eq 'bpkg.json version' $version (Get-JsonVersion 'bpkg.json')
Assert-Eq 'packaging manifest (sh) version' $version (Get-JsonVersion 'packaging\mcpb\manifest.sh.json')
Assert-Eq 'packaging manifest (pwsh) version' $version (Get-JsonVersion 'packaging\mcpb\manifest.pwsh.json')

$serverObj = Get-Content -LiteralPath (Join-Path $RepoRoot 'server.json') -Raw | ConvertFrom-Json
$pkgVersions = @($serverObj.packages | ForEach-Object { [string]$_.version } | Sort-Object -Unique)
Assert-Eq 'server.json package versions' $version ($pkgVersions -join ',')

$identifiersOk = $true
foreach ($pkg in $serverObj.packages) {
    if (-not ([string]$pkg.identifier).Contains("/v$version/")) { $identifiersOk = $false }
}
Assert-Eq 'server.json release identifiers use the version' 'True' $identifiersOk

# --- Display name / title contract -------------------------------------------
# The packaging scripts regenerate server.json from scratch, so the title they
# emit must match the checked-in manifest. Otherwise the next release build
# silently reverts the title to whatever the script hardcodes.
$registryTitle = 'Headless Agentic Harness Adapter'
Assert-Eq 'server.json title' $registryTitle ([string]$serverObj.title)
Assert-Eq 'mcpb display name (sh)' "$registryTitle (Bash)" `
    ([string](Get-Content -LiteralPath (Join-Path $RepoRoot 'packaging\mcpb\manifest.sh.json') -Raw | ConvertFrom-Json).display_name)
Assert-Eq 'mcpb display name (pwsh)' "$registryTitle (PowerShell)" `
    ([string](Get-Content -LiteralPath (Join-Path $RepoRoot 'packaging\mcpb\manifest.pwsh.json') -Raw | ConvertFrom-Json).display_name)

$shPackaging = Get-Content -LiteralPath (Join-Path $RepoRoot 'bin\package-mcpb.sh') -Raw
$pwshPackaging = Get-Content -LiteralPath (Join-Path $RepoRoot 'bin\package-mcpb.ps1') -Raw
Assert-Eq 'bash packaging script emits the same title' '1' `
    ([regex]::Matches($shPackaging, '"title":\s*"' + [regex]::Escape($registryTitle) + '"').Count)
Assert-Eq 'powershell packaging script emits the same title' '1' `
    ([regex]::Matches($pwshPackaging, 'title\s*=\s*"' + [regex]::Escape($registryTitle) + '"').Count)

# The engine must report the VERSION file value as its MCP server version.
$requests = @(
    '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}'
) -join "`n"
$raw = $requests | & pwsh -NoProfile -ExecutionPolicy Bypass -File (Join-Path $RepoRoot 'bin\haha.ps1') --stdio 2>$null
$engineVersion = ''
foreach ($line in $raw) {
    if (-not $line) { continue }
    $obj = $null
    try { $obj = $line | ConvertFrom-Json } catch { continue }
    if ($obj.PSObject.Properties['id'] -and $obj.id -eq 1) { $engineVersion = [string]$obj.result.serverInfo.version }
}
Assert-Eq 'powershell engine serverInfo.version' $version $engineVersion

# --- Identity / canonical slug contract -------------------------------------
# The repository, plugin, Agent Skill and MCPB artifact identities must all use
# the same canonical slug. These assertions keep a rename from drifting across
# the manifests, the packaging scripts and the published server.json.
$slug = 'headless-agentic-harness-adapter'
Assert-Eq 'plugin.json name' $slug ([string](Get-JsonObject 'plugin.json').name)
Assert-Eq 'bpkg.json name' $slug ([string](Get-JsonObject 'bpkg.json').name)
Assert-Eq 'agent skill directory' $slug (Split-Path -Leaf (Split-Path -Parent (Join-Path $RepoRoot 'skills\headless-agentic-harness-adapter\SKILL.md')))
$skillText = Get-Content -LiteralPath (Join-Path $RepoRoot 'skills\headless-agentic-harness-adapter\SKILL.md') -Raw
$skillName = ([regex]::Match($skillText, '(?m)^name:\s*(.+)$')).Groups[1].Value.Trim()
Assert-Eq 'agent skill frontmatter name' $slug $skillName
$pluginObj = Get-JsonObject 'plugin.json'
$extNames = @($pluginObj.extensions.PSObject.Properties.Name)
Assert-Eq 'agent plugin extension namespace' "io.github.sheldonrobinson.$slug" $extNames[0]
Assert-Eq 'mcpb package name (sh)' "$slug.sh" ([string](Get-JsonObject 'packaging\mcpb\manifest.sh.json').name)
Assert-Eq 'mcpb package name (pwsh)' "$slug.pwsh" ([string](Get-JsonObject 'packaging\mcpb\manifest.pwsh.json').name)
$serverObj = Get-JsonObject 'server.json'
$allSlug = @($serverObj.packages | Where-Object { $_.identifier -notmatch "/$([regex]::Escape($slug))\.(sh|pwsh)\.mcpb$" }).Count -eq 0
Assert-Eq 'server.json package identifiers use the slug' 'True' ([string]$allSlug)
$shPackaging = Get-Content -LiteralPath (Join-Path $RepoRoot 'bin\package-mcpb.sh') -Raw
$pwshPackaging = Get-Content -LiteralPath (Join-Path $RepoRoot 'bin\package-mcpb.ps1') -Raw
Assert-Eq 'bash packaging script emits the slug artifact names' '2' `
    (([regex]::Matches($shPackaging, [regex]::Escape('${OUT_DIR}/' + $slug + '.sh.mcpb')).Count) +
     ([regex]::Matches($shPackaging, [regex]::Escape('${OUT_DIR}/' + $slug + '.pwsh.mcpb')).Count))
Assert-Eq 'powershell packaging script emits the slug artifact names' '2' `
    (([regex]::Matches($pwshPackaging, [regex]::Escape('Join-Path $OutDir "' + $slug + '.sh.mcpb"')).Count) +
     ([regex]::Matches($pwshPackaging, [regex]::Escape('Join-Path $OutDir "' + $slug + '.pwsh.mcpb"')).Count))

Write-Output "== passed: $script:Pass, failed: $script:Fail =="
exit $script:Fail
