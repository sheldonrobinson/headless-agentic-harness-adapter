#Requires -Version 5.1

<#
.SYNOPSIS
Installs the Headless Agentic Harness Adapter with native PowerShell file operations.

.DESCRIPTION
Copies the plugin to $HOME\.agents\headless-agentic-harness-adapter and a self-contained
canonical Agent Skill to $HOME\.agents\skills\headless-agentic-harness-adapter. Both receive
the bin and hook runtime required by SKILL.md. Managed directories
are mirrored so repeated installs update files and remove stale content.

The source tree is resolved in this order:
1. The -SourceRoot parameter (or HAHA_SOURCE_ROOT) when it is set.
2. This script's own directory, when it is a repository checkout (manifests present).
3. Otherwise the repository archive is downloaded from GitHub and extracted to a
   temporary directory. This is what makes the one-shot install work:

   irm https://raw.githubusercontent.com/sheldonrobinson/headless-agentic-harness-adapter/main/install.ps1 | iex

   Set HAHA_INSTALL_REF to download a branch or v-prefixed tag instead of main.

.PARAMETER SourceRoot
Repository root containing the files to install. Defaults to this script's
directory when it is a checkout, otherwise the repository archive is downloaded.

.PARAMETER AgentsRoot
Base .agents directory. Defaults to $HOME\.agents (or HAHA_AGENTS_ROOT).

.PARAMETER PluginRoot
Optional full plugin destination. Overrides the default below AgentsRoot
(HAHA_PLUGIN_ROOT has the same effect in one-shot mode).

.PARAMETER SkillRoot
Optional full canonical skill destination. Overrides the default below
AgentsRoot (HAHA_SKILL_ROOT has the same effect in one-shot mode).

.EXAMPLE
pwsh -NoProfile -ExecutionPolicy Bypass -File .\install.ps1

.EXAMPLE
irm https://raw.githubusercontent.com/sheldonrobinson/headless-agentic-harness-adapter/main/install.ps1 | iex

One-shot install from main without cloning.

.EXAMPLE
pwsh -NoProfile -File .\install.ps1 -AgentsRoot C:\Temp\adapter-agents

Installs both destinations below a temporary root for validation.
#>

[CmdletBinding()]
param(
    [string]$SourceRoot,
    [string]$AgentsRoot,
    [string]$PluginRoot,
    [string]$SkillRoot
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:RepoOwner = 'sheldonrobinson'
$script:RepoName = 'headless-agentic-harness-adapter'
$script:ManifestNames = @('plugin.json', 'mcp.json', 'server.json', 'config.json')
$script:RootFileNames = @('plugin.json', 'mcp.json', 'server.json', 'config.json', 'README.md', 'LICENSE')
$script:BootstrapTempPath = ''

function ConvertTo-FullPath {
    param([Parameter(Mandatory = $true)][string]$Path)

    return $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
}

function Remove-TrailingSeparator {
    param([Parameter(Mandatory = $true)][string]$Path)

    return $Path.TrimEnd([char[]]@('\', '/'))
}

function Test-PathWithin {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Parent
    )

    $child = Remove-TrailingSeparator -Path ([IO.Path]::GetFullPath($Path))
    $base = Remove-TrailingSeparator -Path ([IO.Path]::GetFullPath($Parent))
    $comparison = [StringComparison]::OrdinalIgnoreCase

    if ($child.Equals($base, $comparison)) {
        return $true
    }

    return $child.StartsWith($base + [IO.Path]::DirectorySeparatorChar, $comparison)
}

function Assert-NotFileSystemRoot {
    param([Parameter(Mandatory = $true)][string]$Path)

    $root = [IO.Path]::GetPathRoot($Path)
    if ((Remove-TrailingSeparator -Path $Path).Equals(
            (Remove-TrailingSeparator -Path $root),
            [StringComparison]::OrdinalIgnoreCase)) {
        throw "Refusing to use filesystem root as a managed destination: $Path"
    }
}

function Assert-SafeDestination {
    param(
        [Parameter(Mandatory = $true)][string]$Source,
        [Parameter(Mandatory = $true)][string]$Destination
    )

    Assert-NotFileSystemRoot -Path $Destination

    if ((Test-PathWithin -Path $Destination -Parent $Source) -or
        (Test-PathWithin -Path $Source -Parent $Destination)) {
        throw "Source and managed destination must not overlap: $Source <-> $Destination"
    }
}

function Get-RelativePath {
    param(
        [Parameter(Mandatory = $true)][string]$BasePath,
        [Parameter(Mandatory = $true)][string]$Path
    )

    $base = Remove-TrailingSeparator -Path ([IO.Path]::GetFullPath($BasePath))
    $full = [IO.Path]::GetFullPath($Path)
    $prefix = $base + [IO.Path]::DirectorySeparatorChar

    if (-not $full.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Path is outside its expected base directory: $full"
    }

    return $full.Substring($prefix.Length)
}

function Test-ManifestsPresent {
    param([Parameter(Mandatory = $true)][string]$Path)

    foreach ($name in $script:ManifestNames) {
        if (-not (Test-Path -LiteralPath (Join-Path -Path $Path -ChildPath $name) -PathType Leaf)) {
            return $false
        }
    }

    return $true
}

function Get-BootstrapSource {
    # Download and extract the repository archive; return the extracted root.
    $ref = if ($env:HAHA_INSTALL_REF) { $env:HAHA_INSTALL_REF } else { 'main' }
    $archiveRef = if ($ref -like 'v[0-9]*') { "refs/tags/$ref" } else { "refs/heads/$ref" }
    $url = "https://github.com/$($script:RepoOwner)/$($script:RepoName)/archive/$archiveRef.tar.gz"

    $tempPath = Join-Path -Path ([IO.Path]::GetTempPath()) -ChildPath ("haha-install-{0}" -f [guid]::NewGuid().ToString('N'))
    $null = New-Item -ItemType Directory -Path $tempPath -Force
    $script:BootstrapTempPath = $tempPath

    Write-Host "Downloading $url"

    try {
        try {
            [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072
        }
        catch {
            # Older TLS defaults are acceptable when the hardening is unavailable.
        }

        $archivePath = Join-Path -Path $tempPath -ChildPath 'source.tar.gz'
        Invoke-WebRequest -Uri $url -OutFile $archivePath -UseBasicParsing

        $tar = Get-Command tar -ErrorAction SilentlyContinue
        if (-not $tar) {
            throw 'tar.exe is required to extract the source archive (built into Windows 10 1803+).'
        }
        & $tar.Source -xzf $archivePath -C $tempPath
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to extract the source archive: $archivePath"
        }

        $extracted = @(Get-ChildItem -LiteralPath $tempPath -Directory -Filter "$($script:RepoName)-*")
        if ($extracted.Count -eq 0) {
            throw "Unexpected archive layout: no $($script:RepoName)-* directory under $tempPath"
        }

        $candidate = $extracted[0].FullName
        if (-not (Test-ManifestsPresent -Path $candidate)) {
            throw "Required source manifests not found under: $candidate"
        }

        return $candidate
    }
    catch {
        Remove-Item -LiteralPath $tempPath -Recurse -Force -ErrorAction SilentlyContinue
        $script:BootstrapTempPath = ''
        throw
    }
}

function Copy-DirectoryMirror {
    param(
        [Parameter(Mandatory = $true)][string]$Source,
        [Parameter(Mandatory = $true)][string]$Destination
    )

    $sourcePath = ConvertTo-FullPath -Path $Source
    $destinationPath = ConvertTo-FullPath -Path $Destination

    if (-not (Test-Path -LiteralPath $sourcePath -PathType Container)) {
        throw "Required source directory not found: $sourcePath"
    }

    Assert-SafeDestination -Source $sourcePath -Destination $destinationPath
    $null = New-Item -ItemType Directory -Path $destinationPath -Force

    $sourceDirectories = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $sourceFiles = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)

    foreach ($directory in @(Get-ChildItem -LiteralPath $sourcePath -Force -Recurse -Directory)) {
        $relativePath = Get-RelativePath -BasePath $sourcePath -Path $directory.FullName
        $null = $sourceDirectories.Add($relativePath)
        $targetDirectory = Join-Path -Path $destinationPath -ChildPath $relativePath
        $null = New-Item -ItemType Directory -Path $targetDirectory -Force
    }

    foreach ($file in @(Get-ChildItem -LiteralPath $sourcePath -Force -Recurse -File)) {
        $relativePath = Get-RelativePath -BasePath $sourcePath -Path $file.FullName
        $null = $sourceFiles.Add($relativePath)
        $targetPath = Join-Path -Path $destinationPath -ChildPath $relativePath
        $targetDirectory = Split-Path -Path $targetPath -Parent
        $null = New-Item -ItemType Directory -Path $targetDirectory -Force
        Copy-Item -LiteralPath $file.FullName -Destination $targetPath -Force
    }

    foreach ($file in @(Get-ChildItem -LiteralPath $destinationPath -Force -Recurse -File)) {
        $relativePath = Get-RelativePath -BasePath $destinationPath -Path $file.FullName
        if (-not $sourceFiles.Contains($relativePath)) {
            Remove-Item -LiteralPath $file.FullName -Force
        }
    }

    $extraDirectories = @(
        Get-ChildItem -LiteralPath $destinationPath -Force -Recurse -Directory |
            Sort-Object -Property { $_.FullName.Length } -Descending
    )
    foreach ($directory in $extraDirectories) {
        $relativePath = Get-RelativePath -BasePath $destinationPath -Path $directory.FullName
        if (-not $sourceDirectories.Contains($relativePath)) {
            Remove-Item -LiteralPath $directory.FullName -Recurse -Force
        }
    }

    Write-Verbose "Mirrored $sourcePath to $destinationPath"
}

# --- Resolve the source tree -------------------------------------------------
$resolvedSource = $SourceRoot
if (-not $resolvedSource -and $env:HAHA_SOURCE_ROOT) {
    $resolvedSource = $env:HAHA_SOURCE_ROOT
}

$sourcePath = ''
if ($resolvedSource) {
    $sourcePath = ConvertTo-FullPath -Path $resolvedSource
    if (-not (Test-Path -LiteralPath $sourcePath -PathType Container)) {
        throw "Source root not found: $sourcePath"
    }
    if (-not (Test-ManifestsPresent -Path $sourcePath)) {
        throw "Required source manifests not found under: $sourcePath"
    }
}
elseif ($PSScriptRoot -and (Test-ManifestsPresent -Path $PSScriptRoot)) {
    $sourcePath = ConvertTo-FullPath -Path $PSScriptRoot
}
else {
    $sourcePath = Get-BootstrapSource
}

try {
    # --- Destinations --------------------------------------------------------
    if (-not $AgentsRoot -and $env:HAHA_AGENTS_ROOT) {
        $AgentsRoot = $env:HAHA_AGENTS_ROOT
    }
    if (-not $AgentsRoot) {
        $AgentsRoot = Join-Path -Path $HOME -ChildPath '.agents'
    }
    if (-not $PluginRoot -and $env:HAHA_PLUGIN_ROOT) {
        $PluginRoot = $env:HAHA_PLUGIN_ROOT
    }
    if (-not $SkillRoot -and $env:HAHA_SKILL_ROOT) {
        $SkillRoot = $env:HAHA_SKILL_ROOT
    }

    $agentsPath = ConvertTo-FullPath -Path $AgentsRoot

    if ([string]::IsNullOrWhiteSpace($PluginRoot)) {
        $PluginRoot = Join-Path -Path $agentsPath -ChildPath 'headless-agentic-harness-adapter'
    }
    if ([string]::IsNullOrWhiteSpace($SkillRoot)) {
        $SkillRoot = Join-Path -Path $agentsPath -ChildPath 'skills\headless-agentic-harness-adapter'
    }

    $pluginPath = ConvertTo-FullPath -Path $PluginRoot
    $skillPath = ConvertTo-FullPath -Path $SkillRoot
    Assert-NotFileSystemRoot -Path $pluginPath
    Assert-NotFileSystemRoot -Path $skillPath

    if ((Test-PathWithin -Path $pluginPath -Parent $skillPath) -or
        (Test-PathWithin -Path $skillPath -Parent $pluginPath)) {
        throw 'PluginRoot and SkillRoot must be separate, non-nested destinations.'
    }

    foreach ($manifestName in $script:ManifestNames) {
        $manifestPath = Join-Path -Path $sourcePath -ChildPath $manifestName
        if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
            throw "Required source manifest not found: $manifestPath"
        }
        $null = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
    }

    $null = New-Item -ItemType Directory -Path $pluginPath -Force
    foreach ($fileName in $script:RootFileNames) {
        $filePath = Join-Path -Path $sourcePath -ChildPath $fileName
        if (-not (Test-Path -LiteralPath $filePath -PathType Leaf)) {
            throw "Required source file not found: $filePath"
        }
        Copy-Item -LiteralPath $filePath -Destination (Join-Path -Path $pluginPath -ChildPath $fileName) -Force
    }

    $directoryMappings = @(
        @{
            Source = Join-Path -Path $sourcePath -ChildPath 'bin'
            Destination = Join-Path -Path $pluginPath -ChildPath 'bin'
        },
        @{
            Source = Join-Path -Path $sourcePath -ChildPath 'skills\headless-agentic-harness-adapter'
            Destination = Join-Path -Path $pluginPath -ChildPath 'skills\headless-agentic-harness-adapter'
        },
        @{
            Source = Join-Path -Path $sourcePath -ChildPath 'skills\headless-agentic-harness-adapter'
            Destination = $skillPath
        },
        @{
            Source = Join-Path -Path $sourcePath -ChildPath 'io.github.sheldonrobinson.headless-agentic-harness-adapter'
            Destination = Join-Path -Path $pluginPath -ChildPath 'io.github.sheldonrobinson.headless-agentic-harness-adapter'
        },
        @{
            Source = Join-Path -Path $sourcePath -ChildPath 'bin'
            Destination = Join-Path -Path $skillPath -ChildPath 'bin'
        },
        @{
            Source = Join-Path -Path $sourcePath -ChildPath 'io.github.sheldonrobinson.headless-agentic-harness-adapter'
            Destination = Join-Path -Path $skillPath -ChildPath 'io.github.sheldonrobinson.headless-agentic-harness-adapter'
        }
    )

    foreach ($mapping in $directoryMappings) {
        Copy-DirectoryMirror -Source $mapping.Source -Destination $mapping.Destination
    }

    # --- Summary -------------------------------------------------------------
    $jqAvailable = [bool](Get-Command jq -ErrorAction SilentlyContinue)

    Write-Host ''
    Write-Host 'Headless Agentic Harness Adapter installed.' -ForegroundColor Green
    Write-Host "  Plugin: $pluginPath"
    Write-Host "  Skill : $skillPath"
    if (-not $jqAvailable) {
        Write-Warning 'jq was not found on PATH. Install it (winget install jqlang.jq) before running loops or MCP servers.'
    }

    # --- Optional: worktrunk (wt) -------------------------------------------------
    # The pool runner uses plain `git worktree`; wt is recommended for worktree-centric
    # workflows (worktree management, LLM-assisted commits, project hooks in .config/wt.toml).
    if (-not [bool](Get-Command wt -ErrorAction SilentlyContinue)) {
        Write-Warning 'worktrunk (wt) was not found on PATH. Optional, but recommended for worktree-centric workflows. Install it with:'
        Write-Warning '  Windows PowerShell: irm https://github.com/max-sixty/worktrunk/releases/latest/download/worktrunk-installer.ps1 | iex'
        Write-Warning '  Linux/macOS: curl -fsSL https://github.com/max-sixty/worktrunk/releases/latest/download/worktrunk-installer.sh | sh'
    }
    Write-Host 'Next steps: register the plugin root per mcp.json with your MCP client, or run:'
    Write-Host "  $pluginPath\bin\haha.ps1 `"Task`" --profile <provider/agent/family>"

    [pscustomobject]@{
        PluginRoot = $pluginPath
        SkillRoot = $skillPath
    }
}
finally {
    if ($script:BootstrapTempPath -and (Test-Path -LiteralPath $script:BootstrapTempPath)) {
        Remove-Item -LiteralPath $script:BootstrapTempPath -Recurse -Force -ErrorAction SilentlyContinue
    }
}
