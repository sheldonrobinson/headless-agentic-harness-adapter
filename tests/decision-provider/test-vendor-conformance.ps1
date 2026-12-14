#!/usr/bin/env pwsh
# Vendor conformance test (PowerShell).
#
# Each file under tests/decision-provider/fixtures/vendor-conformance/ declares
# one vendor's expected endpoint, auth header and request-body shape. This test
# builds the real request for each vendor and asserts it against the fixture,
# mirroring the bash suite so the two request builders cannot drift.
#
# Usage: pwsh -File tests/decision-provider/test-vendor-conformance.ps1

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$TestDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RepoRoot = (Resolve-Path (Join-Path $TestDir '..\..')).Path
$FixtureDir = Join-Path $TestDir 'fixtures\vendor-conformance'

Import-Module (Join-Path $RepoRoot 'bin\decision-provider.psm1') -Force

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

Write-Output '== powershell vendor conformance =='

$envNames = @(
    'OPENAI_API_KEY', 'AZURE_OPENAI_API_KEY', 'AZURE_OPENAI_TOKEN', 'GEMINI_API_KEY',
    'MICROSOFT_COPILOT_API_KEY', 'MICROSOFT_COPILOT_TOKEN', 'COPILOT_GITHUB_TOKEN', 'GITHUB_TOKEN', 'GH_TOKEN',
    'MICROSOFT_COPILOT_BASE_URL', 'GITHUB_COPILOT_BASE_URL',
    'OPENROUTER_API_KEY', 'OPENCODE_API_KEY', 'NVIDIA_API_KEY', 'NVIDIA_DECISIONS_BASE_URL',
    'BIFROST_TOKEN', 'TYPESAFE_API_KEY', 'AISENSE_API_KEY', 'BIFROST_HOST', 'BIFROST_PORT',
    'LLAMA_API_KEY', 'LLAMA_HOST', 'LLAMA_PORT', 'LLAMA_BASE_URL'
)

function Get-JqValue {
    param($Body, [string]$Path)
    # Evaluate a jq-style path expression against a JSON body using a small
    # path walker that understands .name, ["key"] and [0] accessors.
    try {
        $node = $Body
        $trimmed = $Path.Trim()
        if ($trimmed -eq '.') { return , $node }
        $tokens = [regex]::Matches($trimmed, '(?<name>[A-Za-z_][A-Za-z0-9_]*)|"(?<key>[^"]+)"|(?<idx>\d+)')
        $current = $node
        foreach ($m in $tokens) {
            if ($null -eq $current) { return $null }
            if ($m.Groups['name'].Success) {
                $name = $m.Groups['name'].Value
                if ($current -is [System.Collections.IDictionary]) {
                    if (-not $current.Contains($name)) { return $null }
                    $current = $current[$name]
                }
                else {
                    $prop = $current.PSObject.Properties[$name]
                    if (-not $prop) { return $null }
                    $current = $prop.Value
                }
            }
            elseif ($m.Groups['key'].Success) {
                $key = $m.Groups['key'].Value
                if ($current -is [System.Collections.IDictionary]) {
                    if (-not $current.Contains($key)) { return $null }
                    $current = $current[$key]
                }
                else {
                    $prop = $current.PSObject.Properties[$key]
                    if (-not $prop) { return $null }
                    $current = $prop.Value
                }
            }
            else {
                $idx = [int]$m.Groups['idx'].Value
                if ($current -is [System.Array]) {
                    if ($idx -ge $current.Count) { return $null }
                    $current = $current[$idx]
                }
                elseif ($current -is [System.Collections.IDictionary]) {
                    $keys = @($current.Keys)
                    if ($idx -ge $keys.Count) { return $null }
                    $current = $current[$keys[$idx]]
                }
                else { return $null }
            }
        }
        # The comma prevents PowerShell from unrolling an array result.
        return , $current
    }
    catch {
        return '<error>'
    }
}

function Get-JqTypeName {
    param($Value)
    if ($null -eq $Value) { return 'null' }
    if ($Value -is [System.Array]) { return 'array' }
    if ($Value -is [string]) { return 'string' }
    if ($Value -is [bool]) { return 'boolean' }
    if ($Value -is [System.Collections.IDictionary]) { return 'object' }
    if ($Value -is [System.Management.Automation.PSCustomObject]) { return 'object' }
    return 'number'
}

foreach ($fixtureFile in (Get-ChildItem -LiteralPath $FixtureDir -Filter '*.json' | Sort-Object Name)) {
    $fixture = Get-Content -LiteralPath $fixtureFile.FullName -Raw | ConvertFrom-Json
    $provider = [string]$fixture.provider
    $model = [string]$fixture.model
    $apiKeyEnv = [string]$fixture.apiKeyEnv
    $expectedEndpoint = [string]$fixture.endpoint
    $expectedAuth = if ($null -ne $fixture.authHeader) { [string]$fixture.authHeader } else { '' }

    foreach ($n in $envNames) { [Environment]::SetEnvironmentVariable($n, $null) }
    if ($apiKeyEnv) { [Environment]::SetEnvironmentVariable($apiKeyEnv, 'conformance-test-key') }
    if ($fixture.PSObject.Properties['endpointEnv']) {
        foreach ($e in $fixture.endpointEnv.PSObject.Properties) {
            [Environment]::SetEnvironmentVariable($e.Name, [string]$e.Value)
        }
    }

    $baseUrl = Resolve-DecisionBaseUrl -Provider $provider
    $endpoint = Get-DecisionRequestUri -Provider $provider -Question 'haha_review' -BaseUrl $baseUrl
    Assert-Eq "$provider endpoint" $expectedEndpoint $endpoint

    $headers = Get-DecisionRequestHeaders -Provider $provider
    if ($expectedAuth) {
        $parts = $expectedAuth -split ':', 2
        $headerName = $parts[0].Trim()
        $valuePrefix = $parts[1].Trim()
        $actualValue = ''
        foreach ($k in $headers.Keys) {
            if ($k -eq $headerName) { $actualValue = [string]$headers[$k] }
        }
        $expectedValue = if ($valuePrefix) { "$valuePrefix conformance-test-key" } else { 'conformance-test-key' }
        Assert-Eq "$provider auth header" $expectedValue $actualValue
    }
    else {
        $hasAuth = $false
        foreach ($k in $headers.Keys) { if ($k -match '^authorization$') { $hasAuth = $true } }
        Assert-Eq "$provider sends no auth header" 'False' $hasAuth
    }

    $evidence = New-DecisionEvidence -Task 'conformance' -Work 'work' -Summary 'summary'
    $body = New-DecisionRequestBody -Provider $provider -Model $model -Question 'haha_review' -Options @('ship', 'revise', 'insufficient_evidence') -Evidence $evidence
    $bodyJson = $body | ConvertTo-Json -Depth 10

    foreach ($a in $fixture.bodyAssertions) {
        $path = [string]$a.path
        $expected = $a.expected
        $actual = Get-JqValue -Body $body -Path $path
        if ($null -eq $expected -or ($expected -is [string] -and $expected -eq 'null')) {
            $actualText = if ($null -eq $actual) { 'null' } else { [string]$actual }
            Assert-Eq "$provider body $path" 'null' $actualText
            continue
        }
        if ($path -match '\|\s*type$') {
            $typePath = ($path -replace '\s*\|\s*type$', '')
            $actualType = Get-JqTypeName (Get-JqValue -Body $body -Path $typePath)
            Assert-Eq "$provider body $path" ([string]$expected) $actualType
            continue
        }
        if ($path -match '\|\s*length$') {
            $lenPath = ($path -replace '\s*\|\s*length$', '')
            $lenValue = Get-JqValue -Body $body -Path $lenPath
            $len = if ($lenValue -is [System.Array]) { $lenValue.Count } elseif ($lenValue -is [System.Collections.IDictionary]) { $lenValue.Count } else { 0 }
            Assert-Eq "$provider body $path" ([string]$expected) ([string]$len)
            continue
        }
        if ($path -match '\|\s*has\("(?<k>[^"]+)"\)$') {
            $hasPath = ($path -replace '\s*\|\s*has\("[^"]+"\)$', '')
            $keyName = $Matches['k']
            $holder = Get-JqValue -Body $body -Path $hasPath
            $has = $false
            if ($holder -is [System.Collections.IDictionary]) { $has = $holder.Contains($keyName) }
            elseif ($holder) { $has = ($holder.PSObject.Properties[$keyName] -ne $null) }
            Assert-Eq "$provider body $path" ([string]$expected) ([string]$has)
            continue
        }
        $actualText = if ($null -eq $actual) { 'null' } else { [string]$actual }
        Assert-Eq "$provider body $path" ([string]$expected) $actualText
    }
}

Write-Output "== passed: $script:Pass, failed: $script:Fail =="
exit $script:Fail
