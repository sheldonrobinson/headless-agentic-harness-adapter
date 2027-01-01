#!/usr/bin/env bash
# Tool-coverage end-to-end check (bash):
#   * the advertised tool inventory is exactly the expected list
#   * every registered tool answers with a JSON-RPC response (result or error)
#   * the server survives every tool call, including Haha_run / Haha_resume
#
# Usage: bash tests/decision-provider/test-tool-coverage.sh

set -u

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${TEST_DIR}/../.." && pwd)"
cd "${REPO_ROOT}" || exit 1

HAHA_STATE_BASE="$(mktemp -d)"
export HAHA_STATE_BASE
# Keep the sweep hermetic: the goal-tree decision call must not reach out to a
# live agent CLI (no credentials / no network in CI).
export HAHA_GOAL_DECISION_AGENT="no-such-agent"
SESSION="tool-coverage-session"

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
    printf '%s\n' "$@" | bash "${REPO_ROOT}/bin/haha.sh" --stdio 2>/dev/null
}

echo "== bash tool coverage =="

EXPECTED_TOOLS="Haha_initialize Haha_get_task Haha_submit_work Haha_get_work Haha_submit_review Haha_get_feedback Haha_decide Haha_add_hint Haha_resume Haha_harness_adapter_run Haha_harness_adapter_mixed_mode Haha_pool_run Haha_pool_status Haha_get_status Haha_get_config Haha_reset Haha_block Haha_run Haha_list_harnesses Haha_get_models"

LIST_OUT=$(call_mcp \
    '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}' \
    '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
    '{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}')
TOOL_LIST=$(printf '%s\n' "${LIST_OUT}" | jq -r 'select(.id == 2) | [.result.tools[].name] | sort | join(" ")')
EXPECTED_SORTED=$(printf '%s\n' ${EXPECTED_TOOLS} | jq -R -s 'split("\n") | map(select(length > 0)) | sort | join(" ")' | jq -r '.')
assert_eq "tool inventory matches the expected set" "${EXPECTED_SORTED}" "${TOOL_LIST}"

# --- Every tool must answer, and the server must survive -------------------
COVERAGE_OUT=$(call_mcp \
    '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}' \
    '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
    "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"tools/call\",\"params\":{\"name\":\"Haha_initialize\",\"arguments\":{\"sessionId\":\"${SESSION}\",\"task\":\"coverage task\"}}}" \
    "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"tools/call\",\"params\":{\"name\":\"Haha_get_task\",\"arguments\":{\"sessionId\":\"${SESSION}\"}}}" \
    "{\"jsonrpc\":\"2.0\",\"id\":12,\"method\":\"tools/call\",\"params\":{\"name\":\"Haha_submit_work\",\"arguments\":{\"sessionId\":\"${SESSION}\",\"work\":\"work body\",\"summary\":\"summary\",\"iteration\":1}}}" \
    "{\"jsonrpc\":\"2.0\",\"id\":13,\"method\":\"tools/call\",\"params\":{\"name\":\"Haha_get_work\",\"arguments\":{\"sessionId\":\"${SESSION}\"}}}" \
    "{\"jsonrpc\":\"2.0\",\"id\":14,\"method\":\"tools/call\",\"params\":{\"name\":\"Haha_submit_review\",\"arguments\":{\"sessionId\":\"${SESSION}\",\"decision\":\"REVISE\",\"feedback\":\"please fix\",\"iteration\":1}}}" \
    "{\"jsonrpc\":\"2.0\",\"id\":15,\"method\":\"tools/call\",\"params\":{\"name\":\"Haha_get_feedback\",\"arguments\":{\"sessionId\":\"${SESSION}\"}}}" \
    "{\"jsonrpc\":\"2.0\",\"id\":16,\"method\":\"tools/call\",\"params\":{\"name\":\"Haha_decide\",\"arguments\":{\"sessionId\":\"${SESSION}\",\"iteration\":1}}}" \
    "{\"jsonrpc\":\"2.0\",\"id\":17,\"method\":\"tools/call\",\"params\":{\"name\":\"Haha_add_hint\",\"arguments\":{\"sessionId\":\"${SESSION}\",\"text\":\"hint text\",\"type\":\"guidance\"}}}" \
    "{\"jsonrpc\":\"2.0\",\"id\":18,\"method\":\"tools/call\",\"params\":{\"name\":\"Haha_harness_adapter_run\",\"arguments\":{\"task\":\"t\",\"harness\":\"nope/nope\"}}}" \
    "{\"jsonrpc\":\"2.0\",\"id\":19,\"method\":\"tools/call\",\"params\":{\"name\":\"Haha_harness_adapter_mixed_mode\",\"arguments\":{\"task\":\"t\",\"harnesses\":[\"nope/nope\"]}}}" \
    "{\"jsonrpc\":\"2.0\",\"id\":20,\"method\":\"tools/call\",\"params\":{\"name\":\"Haha_get_status\",\"arguments\":{\"sessionId\":\"${SESSION}\"}}}" \
    "{\"jsonrpc\":\"2.0\",\"id\":21,\"method\":\"tools/call\",\"params\":{\"name\":\"Haha_get_config\",\"arguments\":{\"sessionId\":\"${SESSION}\"}}}" \
    "{\"jsonrpc\":\"2.0\",\"id\":22,\"method\":\"tools/call\",\"params\":{\"name\":\"Haha_list_harnesses\",\"arguments\":{}}}" \
    "{\"jsonrpc\":\"2.0\",\"id\":23,\"method\":\"tools/call\",\"params\":{\"name\":\"Haha_get_models\",\"arguments\":{\"harness\":\"anthropic/claude-code\"}}}" \
    "{\"jsonrpc\":\"2.0\",\"id\":24,\"method\":\"tools/call\",\"params\":{\"name\":\"Haha_block\",\"arguments\":{\"sessionId\":\"${SESSION}\",\"reason\":\"coverage\"}}}" \
    "{\"jsonrpc\":\"2.0\",\"id\":25,\"method\":\"tools/call\",\"params\":{\"name\":\"Haha_reset\",\"arguments\":{\"sessionId\":\"${SESSION}\"}}}" \
    "{\"jsonrpc\":\"2.0\",\"id\":26,\"method\":\"tools/call\",\"params\":{\"name\":\"Haha_resume\",\"arguments\":{\"sessionId\":\"${SESSION}\"}}}" \
    "{\"jsonrpc\":\"2.0\",\"id\":27,\"method\":\"tools/call\",\"params\":{\"name\":\"Haha_get_status\",\"arguments\":{\"sessionId\":\"${SESSION}\"}}}")

# Every requested id must have produced a response.
for id in 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27; do
    RESP=$(printf '%s\n' "${COVERAGE_OUT}" | jq -c "select(.id == ${id})" | head -n 1)
    if [ -z "${RESP}" ]; then
        FAIL=$((FAIL + 1)); echo "  FAIL tool call ${id} produced no response"
        continue
    fi
    HAS_PAYLOAD=$(printf '%s' "${RESP}" | jq -r 'if (.result != null) or (.error != null) then "yes" else "no" end')
    assert_eq "tool call ${id} answered with a result or error" "yes" "${HAS_PAYLOAD}"
done

assert_eq "server survived the full tool sweep" "true" \
    "$(printf '%s\n' "${COVERAGE_OUT}" | jq -c 'select(.id == 27)' | head -n 1 | jq -r '.result.success')"

# Stdout must carry JSON-RPC only: a stray log line would corrupt the framing.
NON_JSON=0
while IFS= read -r _line; do
    [ -n "${_line}" ] || continue
    if ! printf '%s' "${_line}" | jq -e . >/dev/null 2>&1; then
        NON_JSON=$((NON_JSON + 1))
    fi
done <<< "${COVERAGE_OUT}"
assert_eq "stdout carries JSON-RPC only" "0" "${NON_JSON}"

# --- Haha_run must not crash the server (regression: unbound _PLUGIN_ROOT) --
RUN_OUT=$(call_mcp \
    '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}' \
    '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
    "{\"jsonrpc\":\"2.0\",\"id\":30,\"method\":\"tools/call\",\"params\":{\"name\":\"Haha_run\",\"arguments\":{\"sessionId\":\"${SESSION}-run\",\"task\":\"t\",\"workerModel\":\"wm\",\"workerProvider\":\"wp\",\"workerAgent\":\"no-such-agent\",\"reviewerModel\":\"rm\",\"reviewerProvider\":\"rp\",\"reviewerAgent\":\"no-such-agent\",\"maxIterations\":1}}}" \
    "{\"jsonrpc\":\"2.0\",\"id\":31,\"method\":\"tools/call\",\"params\":{\"name\":\"Haha_get_status\",\"arguments\":{\"sessionId\":\"${SESSION}-run\"}}}")
RUN_RESP=$(printf '%s\n' "${RUN_OUT}" | jq -c 'select(.id == 30)' | head -n 1)
AFTER_RUN=$(printf '%s\n' "${RUN_OUT}" | jq -c 'select(.id == 31)' | head -n 1)
assert_eq "Haha_run answered" "yes" \
    "$(printf '%s' "${RUN_RESP}" | jq -r 'if (.result != null) or (.error != null) then "yes" else "no" end')"
assert_eq "server survived Haha_run" "true" "$(printf '%s' "${AFTER_RUN}" | jq -r '.result.success')"

rm -rf "${HAHA_STATE_BASE}"

echo "== passed: ${PASS}, failed: ${FAIL} =="
[ "${FAIL}" -eq 0 ]
