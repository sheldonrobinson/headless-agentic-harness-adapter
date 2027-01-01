#!/usr/bin/env bash
# End-to-end MCP checks for the decision-provider layer (bash):
# tool inventory, Haha_add_hint, get_status exposure and the unchanged
# Haha_submit_review contract.
#
# Usage: bash tests/decision-provider/test-mcp-tools.sh

set -u

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${TEST_DIR}/../.." && pwd)"

HAHA_STATE_BASE="$(mktemp -d)"
export HAHA_STATE_BASE

SESSION="mcp-test-session"

PASS=0
FAIL=0

assert_eq() {
    if [ "$2" = "$3" ]; then
        PASS=$((PASS + 1)); echo "  ok   $1"
    else
        FAIL=$((FAIL + 1)); echo "  FAIL $1: expected '$2' but got '$3'"
    fi
}

call_mcp() {
    # call_mcp <json lines...>
    printf '%s\n' "$@" | bash "${REPO_ROOT}/bin/haha.sh" --stdio 2>/dev/null
}

echo "== bash mcp decision layer =="

OUT=$(call_mcp \
    '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}' \
    '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"Haha_initialize\",\"arguments\":{\"sessionId\":\"${SESSION}\",\"task\":\"demo task\",\"workerModel\":\"wm\",\"workerProvider\":\"wp\",\"reviewerModel\":\"rm\",\"reviewerProvider\":\"rp\",\"decisionServiceProvider\":\"gemini\",\"decisionServiceModel\":\"gemini-decision-1\",\"decisionShipMinProbability\":\"0.95\",\"decisionReviseMinProbability\":\"0.80\",\"decisionTimeoutSeconds\":\"30\"}}}" \
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{\"name\":\"Haha_add_hint\",\"arguments\":{\"sessionId\":\"${SESSION}\",\"text\":\"Prefer small diffs\",\"type\":\"guidance\"}}}" \
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"tools/call\",\"params\":{\"name\":\"Haha_get_status\",\"arguments\":{\"sessionId\":\"${SESSION}\"}}}" \
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"tools/call\",\"params\":{\"name\":\"Haha_get_config\",\"arguments\":{\"sessionId\":\"${SESSION}\"}}}" \
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"tools/call\",\"params\":{\"name\":\"Haha_submit_review\",\"arguments\":{\"sessionId\":\"${SESSION}\",\"decision\":\"REVISE\",\"feedback\":\"\",\"iteration\":1}}}")

INIT=$(printf '%s\n' "${OUT}" | jq -c 'select(.id == 2)' | head -n 1)
HINT=$(printf '%s\n' "${OUT}" | jq -c 'select(.id == 3)' | head -n 1)
STATUS=$(printf '%s\n' "${OUT}" | jq -c 'select(.id == 4)' | head -n 1)
CONFIG=$(printf '%s\n' "${OUT}" | jq -c 'select(.id == 5)' | head -n 1)
REVIEW=$(printf '%s\n' "${OUT}" | jq -c 'select(.id == 6)' | head -n 1)

assert_eq "initialize succeeded" "true" "$(printf '%s' "${INIT}" | jq -r '.result.success')"
assert_eq "initialize decision ship threshold" "0.95" "$(printf '%s' "${INIT}" | jq -r '.result.status.decisionShipMinProbability')"
assert_eq "initialize decision service provider" "gemini" "$(printf '%s' "${INIT}" | jq -r '.result.status.decisionServiceProvider')"
assert_eq "initialize decision service model" "gemini-decision-1" "$(printf '%s' "${INIT}" | jq -r '.result.status.decisionServiceModel')"

assert_eq "add_hint succeeded" "true" "$(printf '%s' "${HINT}" | jq -r '.result.success')"
assert_eq "add_hint text" "Prefer small diffs" "$(printf '%s' "${HINT}" | jq -r '.result.hint.text')"
assert_eq "add_hint pending count" "1" "$(printf '%s' "${HINT}" | jq -r '.result.pendingHints | length')"

assert_eq "status pending hints" "1" "$(printf '%s' "${STATUS}" | jq -r '.result.pendingHints | length')"
assert_eq "status monitor checkpoint" "null" "$(printf '%s' "${STATUS}" | jq -r '.result.monitorCheckpoint')"
assert_eq "status decision service provider" "gemini" "$(printf '%s' "${STATUS}" | jq -r '.result.decisionServiceProvider')"
assert_eq "status last decision service" "null" "$(printf '%s' "${STATUS}" | jq -r '.result.lastDecisionService')"

assert_eq "config decision service model" "gemini-decision-1" "$(printf '%s' "${CONFIG}" | jq -r '.result.config.decisionServiceModel')"
assert_eq "config decision service provider" "gemini" "$(printf '%s' "${CONFIG}" | jq -r '.result.config.decisionServiceProvider')"
assert_eq "config ship min probability" "0.95" "$(printf '%s' "${CONFIG}" | jq -r '.result.config.decisionShipMinProbability')"

# Haha_submit_review keeps its original contract: REVISE requires feedback
assert_eq "submit_review REVISE without feedback is rejected" "true" "$(printf '%s' "${REVIEW}" | jq -r '(.error != null)')"

# The harness catalog was refreshed from the adapter list; the MCP tools expose
# the canonical harnesses, the legacy aliases and the provider catalog.
HARNESS_OUT=$(call_mcp \
    '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}' \
    '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
    '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"Haha_list_harnesses","arguments":{}}}' \
    '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"Haha_get_models","arguments":{"harness":"anthropic/claude"}}}' \
    '{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"Haha_get_models","arguments":{"harness":"nope/nope"}}}' \
    '{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"Haha_get_models","arguments":{"harness":"nvidia/goose"}}}' \
    '{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"Haha_get_models","arguments":{"harness":"bifrost/codewhale/enterprise-open"}}}')

HARNESSES=$(printf '%s\n' "${HARNESS_OUT}" | jq -c 'select(.id == 2)' | head -n 1)
ALIAS_MODELS=$(printf '%s\n' "${HARNESS_OUT}" | jq -c 'select(.id == 3)' | head -n 1)
UNKNOWN=$(printf '%s\n' "${HARNESS_OUT}" | jq -c 'select(.id == 4)' | head -n 1)
FAMILY_ALIAS_MODELS=$(printf '%s\n' "${HARNESS_OUT}" | jq -c 'select(.id == 5)' | head -n 1)
FAMILY_MODELS=$(printf '%s\n' "${HARNESS_OUT}" | jq -c 'select(.id == 6)' | head -n 1)

assert_eq "list_harnesses succeeded" "true" "$(printf '%s' "${HARNESSES}" | jq -r '.result.success')"
assert_eq "list_harnesses count" "61" "$(printf '%s' "${HARNESSES}" | jq -r '.result.count')"
assert_eq "list_harnesses has google/antigravity" "true" \
    "$(printf '%s' "${HARNESSES}" | jq -r '.result.harnesses | index("google/antigravity") != null')"
assert_eq "list_harnesses has openrouter/oh-my-pi/openrouter" "true" \
    "$(printf '%s' "${HARNESSES}" | jq -r '.result.harnesses | index("openrouter/oh-my-pi/openrouter") != null')"
assert_eq "list_harnesses has nvidia/goose/nvidia" "true" \
    "$(printf '%s' "${HARNESSES}" | jq -r '.result.harnesses | index("nvidia/goose/nvidia") != null')"
assert_eq "list_harnesses has bifrost/oh-my-pi/professional-open" "true" \
    "$(printf '%s' "${HARNESSES}" | jq -r '.result.harnesses | index("bifrost/oh-my-pi/professional-open") != null')"
assert_eq "list_harnesses exposes aliases" "true" \
    "$(printf '%s' "${HARNESSES}" | jq -r '.result.aliases | length > 0')"
assert_eq "list_harnesses alias maps to canonical" "anthropic/claude-code" \
    "$(printf '%s' "${HARNESSES}" | jq -r '.result.aliases[] | select(.alias == "anthropic/claude") | .harness')"
assert_eq "list_harnesses alias maps goose/goose" "nvidia/goose" \
    "$(printf '%s' "${HARNESSES}" | jq -r '.result.aliases[] | select(.alias == "goose/goose") | .harness')"
assert_eq "list_harnesses exposes providers" "true" \
    "$(printf '%s' "${HARNESSES}" | jq -r '.result.providers | length > 0')"
assert_eq "list_harnesses provider openai decisions url" "https://api.openai.com/v1/decisions" \
    "$(printf '%s' "${HARNESSES}" | jq -r '.result.providers[] | select(.provider == "openai") | .decisionsUrl')"
assert_eq "get_models resolves legacy alias" "anthropic/claude-code" \
    "$(printf '%s' "${ALIAS_MODELS}" | jq -r '.result.harness')"
assert_eq "get_models returns models for alias" "true" \
    "$(printf '%s' "${ALIAS_MODELS}" | jq -r '.result.models | length > 0')"
assert_eq "get_models resolves bare provider/agent alias" "nvidia/goose/nvidia" \
    "$(printf '%s' "${FAMILY_ALIAS_MODELS}" | jq -r '.result.harness')"
assert_eq "get_models returns family models" "3" \
    "$(printf '%s' "${FAMILY_ALIAS_MODELS}" | jq -r '.result.models | length')"
assert_eq "get_models family harness" "bifrost/codewhale/enterprise-open" \
    "$(printf '%s' "${FAMILY_MODELS}" | jq -r '.result.harness')"
assert_eq "get_models family pro model" "nvidia/z-ai/glm-5.3-flash" \
    "$(printf '%s' "${FAMILY_MODELS}" | jq -r '.result.models[] | select(.tier == "pro") | .model')"
assert_eq "get_models rejects unknown harness" "true" \
    "$(printf '%s' "${UNKNOWN}" | jq -r '(.error != null)')"

# Adapter failures must return a JSON-RPC result and leave the server alive.
ADAPTER_OUT=$(call_mcp \
    '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}' \
    '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
    '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"Haha_harness_adapter_run","arguments":{"task":"t","harness":"nope/nope"}}}' \
    '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"Haha_harness_adapter_mixed_mode","arguments":{"task":"t","harnesses":["nope/nope"]}}}' \
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"tools/call\",\"params\":{\"name\":\"Haha_get_status\",\"arguments\":{\"sessionId\":\"${SESSION}\"}}}")
SINGLE_ADAPTER_FAIL=$(printf '%s\n' "${ADAPTER_OUT}" | jq -c 'select(.id == 2)' | head -n 1)
MULTI_ADAPTER_FAIL=$(printf '%s\n' "${ADAPTER_OUT}" | jq -c 'select(.id == 3)' | head -n 1)
AFTER_ADAPTER_FAIL=$(printf '%s\n' "${ADAPTER_OUT}" | jq -c 'select(.id == 4)' | head -n 1)
assert_eq "single adapter unknown harness result" "false" "$(printf '%s' "${SINGLE_ADAPTER_FAIL}" | jq -r '.result.success')"
assert_eq "single adapter unknown harness error" "Unknown harness: nope/nope" "$(printf '%s' "${SINGLE_ADAPTER_FAIL}" | jq -r '.result.error')"
assert_eq "multi adapter unknown harness result" "false" "$(printf '%s' "${MULTI_ADAPTER_FAIL}" | jq -r '.result.success')"
assert_eq "server survives adapter failures" "true" "$(printf '%s' "${AFTER_ADAPTER_FAIL}" | jq -r '.result.success')"
assert_eq "adapter output is clean JSON-RPC" "0" "$(printf '%s\n' "${ADAPTER_OUT}" | jq -e . >/dev/null 2>&1; echo $?)"

assert_eq "compatibility goose default decision provider" "aisense" \
    "$(printf '%s' "${HARNESSES}" | jq -r '.result.decisionCompatibility[] | select(.agent == "goose") | .defaultDecisionProvider')"
assert_eq "compatibility claude-code decision provider" "typesafe" \
    "$(printf '%s' "${HARNESSES}" | jq -r '.result.decisionCompatibility[] | select(.agent == "claude-code") | .decisionProviders[0]')"
assert_eq "compatibility copilot maps copilot adapter" "microsoft-copilot" \
    "$(printf '%s' "${HARNESSES}" | jq -r '.result.decisionCompatibility[] | select(.agent == "copilot") | .defaultDecisionProvider')"

assert_eq "catalog microsoft decision provider" "microsoft-copilot" \
    "$(printf '%s' "${HARNESSES}" | jq -r '.result.providers[] | select(.provider == "microsoft") | .decisionProvider')"
assert_eq "catalog google decision provider" "gemini" \
    "$(printf '%s' "${HARNESSES}" | jq -r '.result.providers[] | select(.provider == "google") | .decisionProvider')"

rm -rf "${HAHA_STATE_BASE}"

echo "== passed: ${PASS}, failed: ${FAIL} =="
[ "${FAIL}" -eq 0 ]


