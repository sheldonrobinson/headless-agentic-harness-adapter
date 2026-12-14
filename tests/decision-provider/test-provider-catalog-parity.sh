#!/usr/bin/env bash
# Provider-catalog parity test (bash).
#
# Asserts that the bash engine's Haha_list_harnesses provider catalog and
# agent/decision-provider compatibility matrix exactly match the canonical
# fixture shared with the PowerShell engine
# (tests/decision-provider/fixtures/provider-catalog.json).
#
# This guards against field-shift bugs in the pipe-delimited bash catalog and
# against bash/PowerShell drift.
#
# Usage: bash tests/decision-provider/test-provider-catalog-parity.sh

set -u

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${TEST_DIR}/../.." && pwd)"
FIXTURE="${TEST_DIR}/fixtures/provider-catalog.json"

HAHA_STATE_BASE="$(mktemp -d)"
export HAHA_STATE_BASE

PASS=0
FAIL=0

assert_eq() {
    if [ "$2" = "$3" ]; then
        PASS=$((PASS + 1)); echo "  ok   $1"
    else
        FAIL=$((FAIL + 1)); echo "  FAIL $1: expected '$2' but got '$3'"
    fi
}

echo "== bash provider catalog parity =="

OUT=$(printf '%s\n' \
    '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}' \
    '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"Haha_list_harnesses","arguments":{}}}' \
    | bash "${REPO_ROOT}/bin/haha.sh" --stdio 2>/dev/null)

RESULT=$(printf '%s\n' "${OUT}" | jq -c 'select(.id == 2) | .result' | head -n 1)
if [ -z "${RESULT}" ]; then
    echo "  FAIL list_harnesses returned no result"
    exit 1
fi

# Normalize: sort providers by name, sort compatibility by agent.
ACTUAL_PROVIDERS=$(printf '%s' "${RESULT}" | jq -cS '[.providers[] | {provider,decisionProvider,apiKeyEnv,baseUrl,cli,apiFamily,decisionsUrl,decisionsModel,docs}] | sort_by(.provider)')
ACTUAL_COMPAT=$(printf '%s' "${RESULT}" | jq -cS '[.decisionCompatibility[] | {agent,decisionProviders,aiProviders,defaultDecisionProvider}] | sort_by(.agent)')

EXPECTED_PROVIDERS=$(jq -cS '[.providers[] | {provider,decisionProvider,apiKeyEnv,baseUrl,cli,apiFamily,decisionsUrl,decisionsModel,docs}] | sort_by(.provider)' "${FIXTURE}")
EXPECTED_COMPAT=$(jq -cS '[.decisionCompatibility[] | {agent,decisionProviders,aiProviders,defaultDecisionProvider}] | sort_by(.agent)' "${FIXTURE}")

assert_eq "provider catalog matches the canonical fixture" "${EXPECTED_PROVIDERS}" "${ACTUAL_PROVIDERS}"
assert_eq "compatibility matrix matches the canonical fixture" "${EXPECTED_COMPAT}" "${ACTUAL_COMPAT}"

# Field-level assertions for the providers most likely to drift.
assert_eq "provider count" "14" "$(printf '%s' "${ACTUAL_PROVIDERS}" | jq 'length')"
assert_eq "aisense decision model" "rules" "$(printf '%s' "${ACTUAL_PROVIDERS}" | jq -r '.[] | select(.provider=="aisense") | .decisionsModel')"
assert_eq "bifrost decision model" "SystemOne/LiquidAI/d1-Omni-2B-GGUF:Q8_0" "$(printf '%s' "${ACTUAL_PROVIDERS}" | jq -r '.[] | select(.provider=="bifrost") | .decisionsModel')"
assert_eq "llamacpp decision model" "LiquidAI/d1-Omni-2B-GGUF:Q8_0" "$(printf '%s' "${ACTUAL_PROVIDERS}" | jq -r '.[] | select(.provider=="llamacpp") | .decisionsModel')"
assert_eq "anthropic has no decision provider" "null" "$(printf '%s' "${ACTUAL_PROVIDERS}" | jq -r '.[] | select(.provider=="anthropic") | .decisionProvider')"
assert_eq "anthropic decisionsModel is empty" "" "$(printf '%s' "${ACTUAL_PROVIDERS}" | jq -r '.[] | select(.provider=="anthropic") | .decisionsModel')"
assert_eq "anthropic docs url is intact" "https://platform.claude.com/docs" "$(printf '%s' "${ACTUAL_PROVIDERS}" | jq -r '.[] | select(.provider=="anthropic") | .docs')"
assert_eq "groq has no decision provider" "null" "$(printf '%s' "${ACTUAL_PROVIDERS}" | jq -r '.[] | select(.provider=="groq") | .decisionProvider')"
assert_eq "groq docs url is intact" "https://console.groq.com/docs/" "$(printf '%s' "${ACTUAL_PROVIDERS}" | jq -r '.[] | select(.provider=="groq") | .docs')"
assert_eq "nvidia maps to nvidia" "nvidia" "$(printf '%s' "${ACTUAL_PROVIDERS}" | jq -r '.[] | select(.provider=="nvidia") | .decisionProvider')"
assert_eq "microsoft maps to microsoft-copilot" "microsoft-copilot" "$(printf '%s' "${ACTUAL_PROVIDERS}" | jq -r '.[] | select(.provider=="microsoft") | .decisionProvider')"
assert_eq "google maps to gemini" "gemini" "$(printf '%s' "${ACTUAL_PROVIDERS}" | jq -r '.[] | select(.provider=="google") | .decisionProvider')"

# Every default decision provider must appear in that agent's provider list.
assert_eq "default decision providers are listed for their agent" "true" "$(printf '%s' "${ACTUAL_COMPAT}" | jq -r 'all(.[]; (.defaultDecisionProvider as $d | (.decisionProviders | index($d))) != null)')"

# Every decision provider named in the matrix must exist in the catalog.
DECISION_IDS=$(printf '%s' "${ACTUAL_PROVIDERS}" | jq -r '[.[] | .decisionProvider | select(. != null)] | sort | join(" ")')
assert_eq "matrix decision providers exist in the catalog" "true" "$(printf '%s' "${ACTUAL_COMPAT}" | jq -r --arg ids "${DECISION_IDS}" '
    ($ids | split(" ")) as $known |
    all(.[]; all(.decisionProviders[]; . as $p | ($known | index($p)) != null))')"

echo "== passed: ${PASS}, failed: ${FAIL} =="
[ "${FAIL}" -eq 0 ]
