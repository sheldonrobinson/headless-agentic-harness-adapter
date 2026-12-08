$files = @(
    'bin/ha-ha.ps1',
    'bin/ha-ha.sh',
    'bin/ha-harness-adapter.ps1',
    'bin/ha-harness-adapter.sh',
    'bin/package-mcpb.ps1',
    'bin/package-mcpb.sh',
    'tests/decision-provider/test-decision-provider.ps1',
    'tests/decision-provider/test-decision-provider.sh',
    'tests/decision-provider/test-ha-ha-layer.ps1',
    'tests/decision-provider/test-ha-ha-layer.sh',
    'tests/decision-provider/test-mcp-tools.ps1',
    'tests/decision-provider/test-mcp-tools.sh',
    'tests/decision-provider/fixtures/gemini-insufficient-evidence.json',
    'tests/decision-provider/fixtures/gemini-ship-low-confidence.json',
    'tests/decision-provider/fixtures/malformed-unknown-option.json',
    'tests/decision-provider/fixtures/openai-revise.json',
    'tests/decision-provider/fixtures/openai-ship.json',
    'skills/ha-ha/SKILL.md',
    'skills/ha-ha/references/checklist.md',
    'skills/ha-ha/references/spec-template.md',
    'skills/ha-ha/scripts/setup-ha-ha.ps1',
    'skills/ha-ha/scripts/setup-ha-ha.sh',
    'skills/ha-ha/scripts/start-http-server.ps1',
    'skills/ha-ha/scripts/start-http-server.sh',
    'docs/deploy.md',
    'docs/index.md',
    'docs/README.md',
    'README.md',
    'HA_HA_EXECUTION_PATH.md',
    'bpkg.json',
    'mcp.json',
    'plugin.json',
    'server.json',
    'install.ps1'
)

foreach ($file in $files) {
    if (-not (Test-Path $file)) { continue }
    $content = Get-Content $file -Raw
    $original = $content
    # Most specific first
    $content = $content -replace 'HA_HA_', 'HAHA_'
    $content = $content -replace 'ha_ha_', 'haha_'
    $content = $content -replace 'ha-ha', 'haha'
    $content = $content -replace 'HaHa', 'Haha'
    if ($content -ne $original) {
        Set-Content $file -Value $content -Encoding utf8
        Write-Output "Updated $file"
    } else {
        Write-Output "No changes $file"
    }
}
