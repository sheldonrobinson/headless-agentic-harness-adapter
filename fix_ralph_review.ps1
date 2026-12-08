$files = @(
    'bin/decision-provider.sh',
    'tests/decision-provider/fixtures/gemini-insufficient-evidence.json',
    'tests/decision-provider/fixtures/gemini-ship-low-confidence.json',
    'tests/decision-provider/fixtures/malformed-unknown-option.json',
    'tests/decision-provider/fixtures/openai-revise.json',
    'tests/decision-provider/fixtures/openai-ship.json'
)

foreach ($file in $files) {
    if (-not (Test-Path $file)) { continue }
    $content = Get-Content $file -Raw
    $original = $content
    $content = $content -replace 'ralph_review', 'ha_ha_review'
    if ($content -ne $original) {
        Set-Content $file -Value $content -Encoding utf8
        Write-Output "Updated $file"
    } else {
        Write-Output "No changes $file"
    }
}
