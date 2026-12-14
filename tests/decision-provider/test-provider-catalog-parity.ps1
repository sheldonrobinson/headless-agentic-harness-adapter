#!/usr/bin/env pwsh
# Provider-catalog parity test (PowerShell).
#
# Asserts that the PowerShell engine's Haha_list_harnesses provider catalog
# and agent/decision-provider compatibility matrix exactly match the canonical
# fixture shared with the bash engine
# (tests/decision-provider/fixtures/provider-catalog.json).
#
# Usage: pwsh -File tests/decision-provider/test-provider-catalog-parity.ps1

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$TestDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RepoRoot = (Resolve-Path (Join-Path $TestDir '..\..')).Path
$FixturePath = Join-Path $TestDir 'fixtures\provider-catalog.json'

$stateBase = Join-Path ([System.IO.Path]::GetTempPath()) ("haha-parity-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $stateBase -Force | Out-Null
$env:HAHA_STATE_BASE = $stateBase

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

Write-Output '== powershell provider catalog parity =='

$requests = @(
    '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}',
    '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"Haha_list_harnesses","arguments":{}}}'
) -join "`n"

$raw = $requests | & pwsh -NoProfile -ExecutionPolicy Bypass -File (Join-Path $RepoRoot 'bin\haha.ps1') --stdio 2>$null

$result = $null
foreach ($line in $raw) {
    if (-not $line) { continue }
    $obj = $null
    try { $obj = $line | ConvertFrom-Json } catch { continue }
    if ($obj.PSObject.Properties['id'] -and $obj.id -eq 2) { $result = $obj.result }
}
if (-not $result) {
    Write-Output '  FAIL list_harnesses returned no result'
    Write-Output "== passed: $script:Pass, failed: $($script:Fail + 1) =="
    exit 1
}

$fixture = Get-Content -LiteralPath $FixturePath -Raw | ConvertFrom-Json

function ConvertTo-NormalizedProvider {
    param($P)
    [ordered]@{
        provider        = $P.provider
        decisionProvider = if ($null -eq $P.decisionProvider) { $null } else { [string]$P.decisionProvider }
        apiKeyEnv       = [string]$P.apiKeyEnv
        baseUrl         = [string]$P.baseUrl
        cli             = [string]$P.cli
        apiFamily       = [string]$P.apiFamily
        decisionsUrl    = [string]$P.decisionsUrl
        decisionsModel  = [string]$P.decisionsModel
        docs            = [string]$P.docs
    }
}

$actualProviders = @($result.providers | ForEach-Object { ConvertTo-NormalizedProvider $_ } | Sort-Object provider)
$expectedProviders = @($fixture.providers | ForEach-Object { ConvertTo-NormalizedProvider $_ } | Sort-Object provider)

$actualProvidersJson = $actualProviders | ConvertTo-Json -Depth 6 -Compress
$expectedProvidersJson = $expectedProviders | ConvertTo-Json -Depth 6 -Compress
Assert-Eq 'provider catalog matches the canonical fixture' $expectedProvidersJson $actualProvidersJson

$actualCompat = @($result.decisionCompatibility | Sort-Object agent)
$expectedCompat = @($fixture.decisionCompatibility | Sort-Object agent)
Assert-Eq 'compatibility matrix matches the canonical fixture' `
    ($expectedCompat | ConvertTo-Json -Depth 6 -Compress) `
    ($actualCompat | ConvertTo-Json -Depth 6 -Compress)

function Get-ProviderField {
    param($Providers, [string]$Name, [string]$Field)
    $p = $Providers | Where-Object { $_.provider -eq $Name }
    if (-not $p) { return '<missing>' }
    $v = $p.$Field
    if ($null -eq $v) { return '<null>' }
    return [string]$v
}

Assert-Eq 'provider count' 14 $actualProviders.Count
Assert-Eq 'aisense decision model' 'rules' (Get-ProviderField $actualProviders 'aisense' 'decisionsModel')
Assert-Eq 'bifrost decision model' 'SystemOne/LiquidAI/d1-Omni-2B-GGUF:Q8_0' (Get-ProviderField $actualProviders 'bifrost' 'decisionsModel')
Assert-Eq 'llamacpp decision model' 'LiquidAI/d1-Omni-2B-GGUF:Q8_0' (Get-ProviderField $actualProviders 'llamacpp' 'decisionsModel')
Assert-Eq 'anthropic has no decision provider' '<null>' (Get-ProviderField $actualProviders 'anthropic' 'decisionProvider')
Assert-Eq 'anthropic decisionsModel is empty' '' (Get-ProviderField $actualProviders 'anthropic' 'decisionsModel')
Assert-Eq 'anthropic docs url is intact' 'https://platform.claude.com/docs' (Get-ProviderField $actualProviders 'anthropic' 'docs')
Assert-Eq 'groq has no decision provider' '<null>' (Get-ProviderField $actualProviders 'groq' 'decisionProvider')
Assert-Eq 'groq docs url is intact' 'https://console.groq.com/docs/' (Get-ProviderField $actualProviders 'groq' 'docs')
Assert-Eq 'nvidia maps to nvidia' 'nvidia' (Get-ProviderField $actualProviders 'nvidia' 'decisionProvider')
Assert-Eq 'microsoft maps to microsoft-copilot' 'microsoft-copilot' (Get-ProviderField $actualProviders 'microsoft' 'decisionProvider')
Assert-Eq 'google maps to gemini' 'gemini' (Get-ProviderField $actualProviders 'google' 'decisionProvider')

# Every default decision provider must appear in that agent's provider list.
$defaultsListed = $true
foreach ($entry in $actualCompat) {
    if ($entry.decisionProviders -notcontains $entry.defaultDecisionProvider) { $defaultsListed = $false }
}
Assert-Eq 'default decision providers are listed for their agent' 'True' $defaultsListed

# Every decision provider named in the matrix must exist in the catalog.
$knownIds = @($actualProviders | ForEach-Object { $_.decisionProvider } | Where-Object { $_ } | Sort-Object -Unique)
$allKnown = $true
foreach ($entry in $actualCompat) {
    foreach ($dp in $entry.decisionProviders) {
        if ($knownIds -notcontains $dp) { $allKnown = $false }
    }
}
Assert-Eq 'matrix decision providers exist in the catalog' 'True' $allKnown

Remove-Item -LiteralPath $stateBase -Recurse -Force -ErrorAction SilentlyContinue

Write-Output "== passed: $script:Pass, failed: $script:Fail =="
exit $script:Fail
