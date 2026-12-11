#Requires -Version 5.1
# Headless Agentic Harness Adapter - In-Session Setup Script (PowerShell)
# Creates state file (.agents/haha-loop.local.md) for in-session Stop hook loops

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$PromptParts = New-Object System.Collections.Generic.List[string]
$MaxIterations = 0
$CompletionPromise = 'DONE'
$StateFile = if ($env:HAHA_LOCAL_STATE_FILE) { $env:HAHA_LOCAL_STATE_FILE } else { '.agents/haha-loop.local.md' }

$idx = 0
while ($idx -lt $args.Count) {
    $arg = [string]$args[$idx]
    switch ($arg) {
        { $_ -in @('-h', '--help') } {
            Write-Output @"
Headless Agentic Harness Adapter - Interactive self-referential development loop

USAGE:
  scripts/setup-haha.ps1 [PROMPT...] [OPTIONS]

OPTIONS:
  --max-iterations <n>           Maximum iterations before auto-stop (default: 0 = unlimited)
  --completion-promise '<text>'  Promise phrase inside <promise>...</promise> (default: DONE)
  -h, --help                     Show this help message
"@
            exit 0
        }
        '--max-iterations' {
            if (($idx + 1) -ge $args.Count -or ([string]$args[$idx + 1] -notmatch '^\d+$')) {
                [Console]::Error.WriteLine('Error: --max-iterations requires a non-negative integer')
                exit 1
            }
            $MaxIterations = [int]$args[$idx + 1]
            $idx += 2
        }
        '--completion-promise' {
            if (($idx + 1) -ge $args.Count -or [string]::IsNullOrWhiteSpace([string]$args[$idx + 1])) {
                [Console]::Error.WriteLine('Error: --completion-promise requires a text argument')
                exit 1
            }
            $CompletionPromise = [string]$args[$idx + 1]
            $idx += 2
        }
        default {
            $PromptParts.Add($arg)
            $idx++
        }
    }
}

$Prompt = ($PromptParts -join ' ').Trim()
if ([string]::IsNullOrWhiteSpace($Prompt)) {
    [Console]::Error.WriteLine('Error: No prompt provided. Usage: setup-haha.ps1 <PROMPT> [--max-iterations N] [--completion-promise TEXT]')
    exit 1
}

$StateDir = Split-Path -Parent $StateFile
if ($StateDir -and -not (Test-Path -LiteralPath $StateDir)) {
    New-Item -ItemType Directory -Path $StateDir -Force | Out-Null
}

$PromiseYaml = if ($CompletionPromise -and $CompletionPromise -ne 'null') {
    '"' + ($CompletionPromise -replace '"', '\"') + '"'
} else {
    'null'
}

$StartedAt = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
$Content = @"
---
active: true
iteration: 1
max_iterations: $MaxIterations
completion_promise: $PromiseYaml
started_at: "$StartedAt"
---

$Prompt
"@

$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$FullStatePath = if ([System.IO.Path]::IsPathRooted($StateFile)) { $StateFile } else { Join-Path (Get-Location).Path $StateFile }
[System.IO.File]::WriteAllText($FullStatePath, $Content, $Utf8NoBom)

$MaxIterDisplay = if ($MaxIterations -gt 0) { $MaxIterations } else { 'unlimited' }
Write-Output @"
Headless Agentic Harness Adapter activated in this session!
- State file: $StateFile
- Iteration: 1
- Max iterations: $MaxIterDisplay
- Completion promise: <promise>$CompletionPromise</promise>
"@


