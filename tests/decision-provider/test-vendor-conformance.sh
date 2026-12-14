#!/usr/bin/env bash
# Vendor conformance test (bash).
#
# Each file under tests/decision-provider/fixtures/vendor-conformance/ declares
# one vendor's expected endpoint, auth header and request-body shape. This test
# builds the real request for each vendor and asserts it against the fixture,
# so a change to the request builders cannot silently break a vendor.
#
# Usage: bash tests/decision-provider/test-vendor-conformance.sh

set -u

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${TEST_DIR}/../.." && pwd)"
FIXTURE_DIR="${TEST_DIR}/fixtures/vendor-conformance"

# shellcheck source=/dev/null
. "${REPO_ROOT}/bin/decision-provider.sh"

PASS=0
FAIL=0

assert_eq() {
    if [ "$2" = "$3" ]; then
        PASS=$((PASS + 1)); echo "  ok   $1"
    else
        FAIL=$((FAIL + 1)); echo "  FAIL $1: expected '$2' but got '$3'"
    fi
}

echo "== bash vendor conformance =="

for fixture_file in "${FIXTURE_DIR}"/*.json; do
    [ -e "${fixture_file}" ] || continue
    provider=$(jq -r '.provider' "${fixture_file}")
    model=$(jq -r '.model' "${fixture_file}")
    api_key_env=$(jq -r '.apiKeyEnv // ""' "${fixture_file}" | tr -d '\r')
    expected_endpoint=$(jq -r '.endpoint' "${fixture_file}" | tr -d '\r')
    expected_auth=$(jq -r '.authHeader // ""' "${fixture_file}" | tr -d '\r')

    # Isolate the fixture's environment from the ambient one.
    unset OPENAI_API_KEY AZURE_OPENAI_API_KEY AZURE_OPENAI_TOKEN GEMINI_API_KEY
    unset MICROSOFT_COPILOT_API_KEY MICROSOFT_COPILOT_TOKEN COPILOT_GITHUB_TOKEN GITHUB_TOKEN GH_TOKEN
    unset MICROSOFT_COPILOT_BASE_URL GITHUB_COPILOT_BASE_URL
    unset OPENROUTER_API_KEY OPENCODE_API_KEY NVIDIA_API_KEY BIFROST_TOKEN TYPESAFE_API_KEY AISENSE_API_KEY LLAMA_API_KEY
    unset NVIDIA_DECISIONS_BASE_URL BIFROST_HOST BIFROST_PORT LLAMA_HOST LLAMA_PORT LLAMA_BASE_URL
    if [ -n "${api_key_env}" ]; then
        export "${api_key_env}=conformance-test-key"
    fi
    if [ "$(jq -r 'has("endpointEnv")' "${fixture_file}")" = "true" ]; then
        while IFS=$'\t' read -r _ve_name _ve_value; do
            [ -n "${_ve_name}" ] || continue
            export "${_ve_name}=${_ve_value}"
        done < <(jq -r '.endpointEnv | to_entries[] | "\(.key)\t\(.value)"' "${fixture_file}")
    fi

    endpoint=$(dp_request_uri "${provider}" "${DP_REVIEW_QUESTION}" "$(dp_resolve_base_url "${provider}")" | tr -d '\r')
    assert_eq "${provider} endpoint" "${expected_endpoint}" "${endpoint}"

    headers=$(dp_request_headers "${provider}")
    if [ -n "${expected_auth}" ]; then
        assert_eq "${provider} auth header" "${expected_auth}conformance-test-key" "$(printf '%s\n' "${headers}" | grep -i "^$(printf '%s' "${expected_auth}" | cut -d: -f1):" | head -n 1 | tr -d '\r')"
    else
        assert_eq "${provider} sends no auth header" "" "$(printf '%s\n' "${headers}" | grep -i "^authorization:" | head -n 1 | tr -d '\r')"
    fi

    body=$(dp_request_body "${provider}" "${model}" "${DP_REVIEW_QUESTION}" "${DP_REVIEW_OPTIONS}" '{"task":"conformance"}')
    assert_eq "${provider} body is valid json" "true" "$(printf '%s' "${body}" | jq -e 'type == "object"' >/dev/null 2>&1 && echo true || echo false)"

    while IFS=$'\t' read -r _va_path _va_expected; do
        [ -n "${_va_path}" ] || continue
        _va_expected=$(printf '%s' "${_va_expected}" | tr -d '\r')
        actual=$(printf '%s' "${body}" | jq -r "${_va_path}" 2>/dev/null | tr -d '\r')
        assert_eq "${provider} body ${_va_path}" "${_va_expected}" "${actual}"
    done < <(jq -r '.bodyAssertions[] | "\(.path)\t\(.expected)"' "${fixture_file}" | tr -d '\r')
done

echo "== passed: ${PASS}, failed: ${FAIL} =="
[ "${FAIL}" -eq 0 ]
