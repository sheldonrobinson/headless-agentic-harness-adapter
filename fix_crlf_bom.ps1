$files = @(
    'bin/ha-ha.sh',
    'bin/ha-harness-adapter.sh',
    'bin/decision-provider.psm1',
    'tests/decision-provider/test-decision-provider.sh',
    'tests/decision-provider/test-mcp-tools.sh',
    'tests/decision-provider/test-ha-ha-layer.sh',
    'tests/decision-provider/fixtures/openai-ship.json',
    'tests/decision-provider/fixtures/openai-revise.json',
    'tests/decision-provider/fixtures/gemini-ship-low-confidence.json',
    'tests/decision-provider/fixtures/gemini-insufficient-evidence.json',
    'tests/decision-provider/fixtures/malformed-unknown-option.json'
)

foreach ($file in $files) {
    if (-not (Test-Path $file)) { continue }
    $bytes = [System.IO.File]::ReadAllBytes($file)
    # Remove BOM if present
    if ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
        $bytes = $bytes[3..$bytes.Length]
    }
    # Convert CRLF to LF
    $text = [System.Text.Encoding]::UTF8.GetString($bytes)
    $text = $text -replace "`r`n", "`n"
    [System.IO.File]::WriteAllText($file, $text, [System.Text.Encoding]::UTF8)
    Write-Output "Fixed $file"
}
