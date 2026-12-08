. bin/decision-provider.psm1

function Get-Fixture {
    param([string]$Name)
    return (Get-Content (Join-Path 'tests/decision-provider/fixtures' $Name) -Raw | ConvertFrom-Json)
}

$n = ConvertTo-NormalizedDecision -Provider 'openai' -Model 'gpt-6-luna' -Question 'HA_HA_review' -Options @('ship','revise','insufficient_evidence') -Response (Get-Fixture 'openai-ship.json')
Write-Output "status: $($n.status)"
Write-Output "decision: '$($n.decision)'"
Write-Output "selected: '$($n.selected)'"
Write-Output "fallbackReason: '$($n.fallbackReason)'"

$fixture = Get-Fixture 'openai-ship.json'
$entry = Get-CdpAnswerEntry -Response $fixture -Question 'HA_HA_review'
Write-Output "answerEntry found: $($null -ne $entry)"
if ($entry) { Write-Output "entry selected: '$($entry.selected)'" }
