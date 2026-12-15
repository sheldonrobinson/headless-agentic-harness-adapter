#!/usr/bin/env bash
# Parity tests for the typed Decisions API provider layer (bash implementation).
# The PowerShell twin lives in tests/decision-provider/test-decision-provider.ps1
# and must produce identical normalized results and threshold verdicts.
#
# Usage: bash tests/decision-provider/test-decision-provider.sh

set -u

TEST_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "${TEST_DIR}/../.." && pwd)"
FIXTURES="${TEST_DIR}/fixtures"

# shellcheck source=/dev/null
. "${REPO_ROOT}/bin/decision-provider.sh"

PASS=0
FAIL=0

assert_eq() {
    # assert_eq <label> <expected> <actual>
    if [ "$2" = "$3" ]; then
        PASS=$((PASS + 1))
        echo "  ok   $1"
    else
        FAIL=$((FAIL + 1))
        echo "  FAIL $1: expected '$2' but got '$3'"
    fi
}

assert_contains() {
    # assert_contains <label> <needle> <haystack>
    case "$3" in
        *"$2"*) PASS=$((PASS + 1)); echo "  ok   $1" ;;
        *) FAIL=$((FAIL + 1)); echo "  FAIL $1: '$2' not found in '$3'" ;;
    esac
}

SETTINGS=$(dp_get_settings '{}')

norm() {
    # norm <provider> <model> <question> <options> <fixture>
    dp_normalize "$1" "$2" "$3" "$4" "$(cat "${FIXTURES}/$5")"
}

echo "== bash decision provider parity =="

# 1. OpenAI style ordered answers array, SHIP
N=$(norm "openai" "gpt-6-luna" "${DP_REVIEW_QUESTION}" "${DP_REVIEW_OPTIONS}" "openai-ship.json")
assert_eq "openai-ship status" "answered" "$(printf '%s' "${N}" | jq -r '.status')"
assert_eq "openai-ship selected" "ship" "$(printf '%s' "${N}" | jq -r '.selected')"
assert_eq "openai-ship decision" "SHIP" "$(printf '%s' "${N}" | jq -r '.decision')"
assert_eq "openai-ship probability" "0.97" "$(printf '%s' "${N}" | jq -r '.selectedProbability')"
assert_eq "openai-ship confidence" "0.93" "$(printf '%s' "${N}" | jq -r '.confidence')"
assert_eq "openai-ship schemaVersion" "1" "$(printf '%s' "${N}" | jq -r '.schemaVersion')"
V=$(dp_thresholds "${N}" "${SETTINGS}")
assert_eq "openai-ship accepted" "true" "$(printf '%s' "${V}" | jq -r '.accepted')"
assert_eq "openai-ship verdict" "SHIP" "$(printf '%s' "${V}" | jq -r '.decision')"

# 2. OpenAI style ordered answers array, REVISE
N=$(norm "openai" "gpt-6-luna" "${DP_REVIEW_QUESTION}" "${DP_REVIEW_OPTIONS}" "openai-revise.json")
assert_eq "openai-revise decision" "REVISE" "$(printf '%s' "${N}" | jq -r '.decision')"
assert_eq "openai-revise probabilities keyed by option id" "0.94" \
    "$(printf '%s' "${N}" | jq -r '.probabilities.revise')"
V=$(dp_thresholds "${N}" "${SETTINGS}")
assert_eq "openai-revise accepted" "true" "$(printf '%s' "${V}" | jq -r '.accepted')"
assert_eq "openai-revise verdict" "REVISE" "$(printf '%s' "${V}" | jq -r '.decision')"

# 3. Gemini style object map, insufficient_evidence always abstains
N=$(norm "gemini" "gemini-decision-1" "${DP_REVIEW_QUESTION}" "${DP_REVIEW_OPTIONS}" "gemini-insufficient-evidence.json")
assert_eq "gemini-insufficient status" "answered" "$(printf '%s' "${N}" | jq -r '.status')"
assert_eq "gemini-insufficient selected" "insufficient_evidence" "$(printf '%s' "${N}" | jq -r '.selected')"
assert_eq "gemini-insufficient decision" "null" "$(printf '%s' "${N}" | jq -r '.decision')"
V=$(dp_thresholds "${N}" "${SETTINGS}")
assert_eq "gemini-insufficient not accepted" "false" "$(printf '%s' "${V}" | jq -r '.accepted')"
assert_contains "gemini-insufficient reason" "insufficient_evidence" "$(printf '%s' "${V}" | jq -r '.reason')"

# 4. Gemini object map, SHIP but low confidence -> abstains on confidence
N=$(norm "gemini" "gemini-decision-1" "${DP_REVIEW_QUESTION}" "${DP_REVIEW_OPTIONS}" "gemini-ship-low-confidence.json")
assert_eq "gemini-low-confidence decision" "SHIP" "$(printf '%s' "${N}" | jq -r '.decision')"
assert_eq "gemini-low-confidence confidence" "0.55" "$(printf '%s' "${N}" | jq -r '.confidence')"
V=$(dp_thresholds "${N}" "${SETTINGS}")
assert_eq "gemini-low-confidence not accepted" "false" "$(printf '%s' "${V}" | jq -r '.accepted')"
assert_contains "gemini-low-confidence reason" "confidence" "$(printf '%s' "${V}" | jq -r '.reason')"

# 5. Refusal is treated as abstention, never as negative review evidence
N=$(norm "microsoft-foundry" "Microsoft-Decision-1.1" "${DP_REVIEW_QUESTION}" "${DP_REVIEW_OPTIONS}" "foundry-refusal.json")
assert_eq "foundry-refusal status" "refused" "$(printf '%s' "${N}" | jq -r '.status')"
assert_eq "foundry-refusal decision" "null" "$(printf '%s' "${N}" | jq -r '.decision')"
V=$(dp_thresholds "${N}" "${SETTINGS}")
assert_eq "foundry-refusal not accepted" "false" "$(printf '%s' "${V}" | jq -r '.accepted')"

# 6. Unknown option names produce no decision
N=$(norm "openai" "gpt-6-luna" "${DP_REVIEW_QUESTION}" "${DP_REVIEW_OPTIONS}" "malformed-unknown-option.json")
assert_eq "unknown-option status" "abstained" "$(printf '%s' "${N}" | jq -r '.status')"
assert_eq "unknown-option selected" "null" "$(printf '%s' "${N}" | jq -r '.selected')"
V=$(dp_thresholds "${N}" "${SETTINGS}")
assert_eq "unknown-option not accepted" "false" "$(printf '%s' "${V}" | jq -r '.accepted')"

# 7. Monitor question maps the interrupt option to the INTERRUPT verdict
N=$(norm "gemini" "gemini-decision-1" "${DP_MONITOR_QUESTION}" "${DP_MONITOR_OPTIONS}" "gemini-monitor-interrupt.json")
assert_eq "monitor selected" "interrupt" "$(printf '%s' "${N}" | jq -r '.selected')"
assert_eq "monitor hints" "Only modify files listed in the acceptance criteria." \
    "$(printf '%s' "${N}" | jq -r '.hints[0]')"
V=$(dp_thresholds "${N}" "${SETTINGS}")
assert_eq "monitor accepted" "true" "$(printf '%s' "${V}" | jq -r '.accepted')"
assert_eq "monitor verdict" "INTERRUPT" "$(printf '%s' "${V}" | jq -r '.decision')"

# 8. Base URL rules: HTTPS required except for loopback
if dp_test_base_url "https://api.openai.com/v1"; then
    PASS=$((PASS + 1)); echo "  ok   https base url accepted"
else
    FAIL=$((FAIL + 1)); echo "  FAIL https base url rejected"
fi
if dp_test_base_url "http://example.com/v1"; then
    FAIL=$((FAIL + 1)); echo "  FAIL remote http base url accepted"
else
    PASS=$((PASS + 1)); echo "  ok   remote http base url rejected"
fi
if dp_test_base_url "http://127.0.0.1:8080/v1"; then
    PASS=$((PASS + 1)); echo "  ok   loopback http base url accepted"
else
    FAIL=$((FAIL + 1)); echo "  FAIL loopback http base url rejected"
fi
# Regression: a host merely starting with "127." is NOT loopback.
if dp_test_base_url "http://127.evil.com"; then
    FAIL=$((FAIL + 1)); echo "  FAIL 127-prefixed hostname accepted"
else
    PASS=$((PASS + 1)); echo "  ok   127-prefixed hostname rejected"
fi
if dp_test_base_url "http://127.0.0.1.evil.com"; then
    FAIL=$((FAIL + 1)); echo "  FAIL 127.0.0.1-prefixed hostname accepted"
else
    PASS=$((PASS + 1)); echo "  ok   127.0.0.1-prefixed hostname rejected"
fi
# Private-network HTTP is opt-in only.
if dp_test_base_url "http://192.168.88.28:8080/v1/decisions"; then
    FAIL=$((FAIL + 1)); echo "  FAIL private http accepted without opt-in"
else
    PASS=$((PASS + 1)); echo "  ok   private http rejected without opt-in"
fi
_saved_priv="${HAHA_DECISION_ALLOW_PRIVATE_HTTP:-}"
export HAHA_DECISION_ALLOW_PRIVATE_HTTP="true"
if dp_test_base_url "http://192.168.88.28:8080/v1/decisions"; then
    PASS=$((PASS + 1)); echo "  ok   private http accepted with opt-in"
else
    FAIL=$((FAIL + 1)); echo "  FAIL private http rejected with opt-in"
fi
if dp_test_base_url "http://172.31.255.254/v1/decisions"; then
    PASS=$((PASS + 1)); echo "  ok   172.31 boundary accepted with opt-in"
else
    FAIL=$((FAIL + 1)); echo "  FAIL 172.31 boundary rejected with opt-in"
fi
if dp_test_base_url "http://172.32.0.1/v1/decisions"; then
    FAIL=$((FAIL + 1)); echo "  FAIL public http accepted with opt-in"
else
    PASS=$((PASS + 1)); echo "  ok   public http rejected even with opt-in"
fi
if dp_test_base_url "http://010.0.0.1/v1/decisions"; then
    FAIL=$((FAIL + 1)); echo "  FAIL zero-padded private host accepted"
else
    PASS=$((PASS + 1)); echo "  ok   zero-padded private host rejected"
fi
if [ -n "${_saved_priv}" ]; then export HAHA_DECISION_ALLOW_PRIVATE_HTTP="${_saved_priv}"; else unset HAHA_DECISION_ALLOW_PRIVATE_HTTP; fi
if dp_test_base_url "http://192.168.88.28:8080/v1/decisions"; then
    FAIL=$((FAIL + 1)); echo "  FAIL private http accepted after opt-in removed"
else
    PASS=$((PASS + 1)); echo "  ok   private http rejected after opt-in removed"
fi

# 9. Request body shapes per provider
BODY=$(dp_request_body "openai" "gpt-6-luna" "${DP_REVIEW_QUESTION}" "${DP_REVIEW_OPTIONS}" '{"task":"t"}')
assert_eq "openai body has input" "t" "$(printf '%s' "${BODY}" | jq -r '.input | fromjson | .task')"
assert_eq "openai body question type" "choice" "$(printf '%s' "${BODY}" | jq -r '.questions[0].type')"
assert_eq "openai body choices count" "3" "$(printf '%s' "${BODY}" | jq -r '.questions[0].choices | length')"
BODY=$(dp_request_body "gemini" "gemini-decision-1" "${DP_REVIEW_QUESTION}" "${DP_REVIEW_OPTIONS}" '{"task":"t"}')
assert_eq "gemini body uses questions array" "choice" "$(printf '%s' "${BODY}" | jq -r '.questions[0].type')"
assert_eq "gemini body choices count" "3" "$(printf '%s' "${BODY}" | jq -r '.questions[0].choices | length')"
assert_eq "gemini body has input" "t" "$(printf '%s' "${BODY}" | jq -r '.input | fromjson | .task')"
BODY=$(dp_request_body "microsoft-foundry" "Microsoft-Decision-1.1" "${DP_REVIEW_QUESTION}" "${DP_REVIEW_OPTIONS}" '{"task":"t"}')
assert_eq "foundry body uses state" "t" "$(printf '%s' "${BODY}" | jq -r '.state | fromjson | .task')"

# 10. Evidence envelope is bounded and flagged when truncated
EV=$(dp_new_evidence "task" "work" "summary" "feedback" "guidelines" "tests" "review" 1 "[]" "false")
assert_eq "evidence truncated flag" "false" "$(printf '%s' "${EV}" | jq -r '.truncated')"
assert_eq "evidence question" "haha_review" "$(printf '%s' "${EV}" | jq -r '.question')"
LONG=$(printf 'x%.0s' $(seq 1 9000))
EV=$(dp_new_evidence "${LONG}" "work" "summary" "feedback" "guidelines" "tests" "review" 1 "[]" "false")
assert_eq "long evidence truncated" "true" "$(printf '%s' "${EV}" | jq -r '.truncated')"

# 11. Retry policy: retry exactly once for 408/429/5xx, honour Retry-After,
#     never retry auth/validation errors. The HTTP layer is stubbed so the
#     retry loop can be exercised without a network.
dp_stub_codes=""
dp_stub_retry_after=""
dp_http_request() {
    DP_SDR_CODE="${dp_stub_codes%% *}"
    DP_SDR_BODY='{"answers":[]}'
    DP_SDR_RETRY_AFTER="${dp_stub_retry_after}"
    DP_SDR_ERROR=""
    if [ "${dp_stub_codes}" != "${dp_stub_codes%% *}" ]; then
        dp_stub_codes="${dp_stub_codes#* }"
    else
        dp_stub_codes=""
    fi
    return 0
}

dp_stub_codes="429 200"
dp_stub_retry_after="0"
TR=$(dp_transport "gemini" "https://example.invalid/decisions" "headers.txt" "body.json" "out.json" 5 "rest" "https://example.invalid" "")
assert_eq "retry on 429 attempts" "2" "$(printf '%s' "${TR}" | jq -r '.attempts')"
assert_eq "retry on 429 final code" "200" "$(printf '%s' "${TR}" | jq -r '.statusCode')"

dp_stub_codes="503 503"
dp_stub_retry_after="0"
TR=$(dp_transport "gemini" "https://example.invalid/decisions" "headers.txt" "body.json" "out.json" 5 "rest" "https://example.invalid" "")
assert_eq "retry on 5xx happens only once" "2" "$(printf '%s' "${TR}" | jq -r '.attempts')"
assert_eq "retry on 5xx final code" "503" "$(printf '%s' "${TR}" | jq -r '.statusCode')"

dp_stub_codes="401 200"
dp_stub_retry_after="0"
TR=$(dp_transport "gemini" "https://example.invalid/decisions" "headers.txt" "body.json" "out.json" 5 "rest" "https://example.invalid" "")
assert_eq "auth error is not retried" "1" "$(printf '%s' "${TR}" | jq -r '.attempts')"
assert_eq "auth error code preserved" "401" "$(printf '%s' "${TR}" | jq -r '.statusCode')"

dp_stub_codes="429 200"
dp_stub_retry_after="1"
TR_START=$(date +%s)
TR=$(dp_transport "gemini" "https://example.invalid/decisions" "headers.txt" "body.json" "out.json" 5 "rest" "https://example.invalid" "")
TR_END=$(date +%s)
assert_eq "retry-after is reported" "1" "$(printf '%s' "${TR}" | jq -r '.retryAfter')"
if [ $((TR_END - TR_START)) -ge 1 ]; then
    PASS=$((PASS + 1)); echo "  ok   retry-after delay honoured"
else
    FAIL=$((FAIL + 1)); echo "  FAIL retry-after delay honoured: waited $((TR_END - TR_START))s"
fi

# 12. Retry classification helpers (parity with Test-DecisionRetryable /
#     Get-DecisionRetryDelay in the PowerShell module)
if dp_retryable_code 408 ""; then PASS=$((PASS + 1)); echo "  ok   408 is retryable"; else FAIL=$((FAIL + 1)); echo "  FAIL 408 is retryable"; fi
if dp_retryable_code 429 ""; then PASS=$((PASS + 1)); echo "  ok   429 is retryable"; else FAIL=$((FAIL + 1)); echo "  FAIL 429 is retryable"; fi
if dp_retryable_code 503 ""; then PASS=$((PASS + 1)); echo "  ok   503 is retryable"; else FAIL=$((FAIL + 1)); echo "  FAIL 503 is retryable"; fi
if dp_retryable_code 0 "network request failed"; then PASS=$((PASS + 1)); echo "  ok   network error is retryable"; else FAIL=$((FAIL + 1)); echo "  FAIL network error is retryable"; fi
if dp_retryable_code 401 ""; then FAIL=$((FAIL + 1)); echo "  FAIL 401 is not retryable"; else PASS=$((PASS + 1)); echo "  ok   401 is not retryable"; fi
if dp_retryable_code 400 ""; then FAIL=$((FAIL + 1)); echo "  FAIL 400 is not retryable"; else PASS=$((PASS + 1)); echo "  ok   400 is not retryable"; fi
if dp_retryable_code 200 ""; then FAIL=$((FAIL + 1)); echo "  FAIL 200 is not retryable"; else PASS=$((PASS + 1)); echo "  ok   200 is not retryable"; fi
assert_eq "retry delay default" "1" "$(dp_retry_delay "")"
assert_eq "retry delay honours retry-after" "3" "$(dp_retry_delay "3")"
assert_eq "retry delay ignores garbage retry-after" "1" "$(dp_retry_delay "soon")"

# OpenRouter / OpenCode / NVIDIA / Bifrost / TypeSafe / AISense adapters.
unset NVIDIA_DECISIONS_BASE_URL NVIDIA_API_KEY
assert_eq "openrouter base url" "https://openrouter.ai/api/alpha" "$(dp_resolve_base_url openrouter)"
assert_eq "openrouter decisions uri" "https://openrouter.ai/api/alpha/decisions" "$(dp_request_uri openrouter "${DP_REVIEW_QUESTION}" "$(dp_resolve_base_url openrouter)")"
assert_eq "opencode systemone uri" "https://opencode.ai/inference/systemone/v1/systemone" "$(dp_request_uri opencode "${DP_REVIEW_QUESTION}" "$(dp_resolve_base_url opencode)")"
assert_eq "nvidia base url" "https://integrate.api.nvidia.com/v1" "$(dp_resolve_base_url nvidia)"
assert_eq "nvidia systemone uri" "https://integrate.api.nvidia.com/v1/systemone" "$(dp_request_uri nvidia "${DP_REVIEW_QUESTION}" "$(dp_resolve_base_url nvidia)")"
assert_eq "typesafe systemone uri" "https://api.typesafe.ai/v1/systemone" "$(dp_request_uri typesafe "${DP_REVIEW_QUESTION}" "$(dp_resolve_base_url typesafe)")"
assert_eq "aisense decide uri" "https://aisenseapi.com/services/v1/decide" "$(dp_request_uri aisense "${DP_REVIEW_QUESTION}" "$(dp_resolve_base_url aisense)")"
BIFROST_BASE_URL=https://bifrost.local:8080
export BIFROST_BASE_URL
assert_eq "bifrost systemone uri" "https://bifrost.local:8080/v1/systemone" "$(dp_request_uri bifrost "${DP_REVIEW_QUESTION}" "$(dp_resolve_base_url bifrost)")"
unset BIFROST_BASE_URL
BODY=$(dp_request_body "bifrost" "SystemOne/LiquidAI/d1-Omni-2B-GGUF:Q8_0" "${DP_REVIEW_QUESTION}" "${DP_REVIEW_OPTIONS}" '{"task":"t"}')
assert_eq "bifrost body uses state" "t" "$(printf '%s' "${BODY}" | jq -r '.state | fromjson | .task')"
assert_eq "bifrost body has instructions" "true" "$(printf '%s' "${BODY}" | jq -r --arg q "${DP_REVIEW_QUESTION}" '(.questions[$q].instructions // "") | length > 0')"
BODY=$(dp_request_body "llamacpp" "LiquidAI/d1-Omni-2B-GGUF:Q8_0" "${DP_REVIEW_QUESTION}" "${DP_REVIEW_OPTIONS}" '{"task":"t"}')
assert_eq "llamacpp body uses state" "t" "$(printf '%s' "${BODY}" | jq -r '.state | fromjson | .task')"
assert_eq "llamacpp body has instructions" "true" "$(printf '%s' "${BODY}" | jq -r --arg q "${DP_REVIEW_QUESTION}" '(.questions[$q].instructions // "") | length > 0')"
OC_BODY=$(dp_request_body "opencode" "jev-1.13-free" "${DP_REVIEW_QUESTION}" "${DP_REVIEW_OPTIONS}" '{"task":"t"}')
assert_eq "opencode body omits instructions" "null" "$(printf '%s' "${OC_BODY}" | jq -r --arg q "${DP_REVIEW_QUESTION}" '.questions[$q].instructions')"
assert_eq "llamacpp systemone uri" "http://localhost:8080/v1/systemone" "$(dp_request_uri llamacpp "${DP_REVIEW_QUESTION}" "$(dp_resolve_base_url llamacpp)")"
SETTINGS=$(HAHA_DECISION_PROVIDER=llamacpp dp_get_settings null)
assert_eq "llamacpp default model" "LiquidAI/d1-Omni-2B-GGUF:Q8_0" "$(printf '%s' "${SETTINGS}" | jq -r '.model')"
assert_eq "llamacpp compatible with goose default" "true" "$(printf '%s' "${SETTINGS}" | jq -r '.compatible')"
unset BIFROST_BASE_URL
BODY=$(dp_request_body "openrouter" "perplexity/pplx-decider-v1.3:free" "${DP_REVIEW_QUESTION}" "${DP_REVIEW_OPTIONS}" '{"task":"t"}')
assert_eq "openrouter body uses state" "t" "$(printf '%s' "${BODY}" | jq -r '.state | fromjson | .task')"
assert_eq "openrouter body criteria keys" "3" "$(printf '%s' "${BODY}" | jq -r --arg q "${DP_REVIEW_QUESTION}" '.questions[$q].criteria | keys | length')"
assert_eq "openrouter body omits decisions input" "null" "$(printf '%s' "${BODY}" | jq -r '.input')"
BODY=$(dp_request_body "opencode" "jev-1.13-free" "${DP_REVIEW_QUESTION}" "${DP_REVIEW_OPTIONS}" '{"task":"t"}')
assert_eq "opencode body uses state" "t" "$(printf '%s' "${BODY}" | jq -r '.state | fromjson | .task')"
assert_eq "opencode body criteria keys" "3" "$(printf '%s' "${BODY}" | jq -r --arg q "${DP_REVIEW_QUESTION}" '.questions[$q].criteria | keys | length')"
BODY=$(dp_request_body "nvidia" "perplexity-ai/pplx-decider-v1.3" "${DP_REVIEW_QUESTION}" "${DP_REVIEW_OPTIONS}" '{"task":"t"}')
assert_eq "nvidia body uses state" "t" "$(printf '%s' "${BODY}" | jq -r '.state | fromjson | .task')"
assert_eq "nvidia body criteria keys" "3" "$(printf '%s' "${BODY}" | jq -r --arg q "${DP_REVIEW_QUESTION}" '.questions[$q].criteria | keys | length')"
assert_eq "nvidia body omits decisions input" "null" "$(printf '%s' "${BODY}" | jq -r '.input')"
SETTINGS=$(HAHA_DECISION_PROVIDER=openrouter dp_get_settings null)
assert_eq "openrouter default model" "perplexity/pplx-decider-v1.3:free" "$(printf '%s' "${SETTINGS}" | jq -r '.model')"
assert_eq "openrouter supported" "true" "$(printf '%s' "${SETTINGS}" | jq -r '.supported')"
SETTINGS=$(HAHA_DECISION_PROVIDER=nvidia dp_get_settings null)
assert_eq "nvidia default model" "perplexity-ai/pplx-decider-v1.3" "$(printf '%s' "${SETTINGS}" | jq -r '.model')"
assert_eq "nvidia display name" "NVIDIA" "$(printf '%s' "${SETTINGS}" | jq -r '.displayName')"
assert_eq "nvidia supported" "true" "$(printf '%s' "${SETTINGS}" | jq -r '.supported')"
# Regression: nvidia is compatible with the goose-family agents.
assert_eq "nvidia compatible with goose default" "true" "$(printf '%s' "${SETTINGS}" | jq -r '.compatible')"
# Invalid thresholds fall back to defaults (incl. exponent/range/negative forms).
SETTINGS=$(HAHA_DECISION_PROVIDER=openrouter HAHA_DECISION_SHIP_MIN_PROBABILITY="1e3" HAHA_DECISION_REVISE_MIN_PROBABILITY="-0.5" HAHA_DECISION_TIMEOUT_SECONDS="abc" dp_get_settings null)
assert_eq "exponent ship threshold falls back" "0.95" "$(printf '%s' "${SETTINGS}" | jq -r '.shipMinProbability')"
assert_eq "negative revise threshold falls back" "0.80" "$(printf '%s' "${SETTINGS}" | jq -r '.reviseMinProbability')"
assert_eq "non-numeric timeout falls back" "30" "$(printf '%s' "${SETTINGS}" | jq -r '.timeoutSeconds')"
SETTINGS=$(HAHA_DECISION_PROVIDER=openrouter HAHA_DECISION_SHIP_MIN_PROBABILITY="1.5" dp_get_settings null)
assert_eq "out-of-range ship threshold falls back" "0.95" "$(printf '%s' "${SETTINGS}" | jq -r '.shipMinProbability')"
assert_eq "nvidia no credential sends no auth header" "" "$(dp_request_headers nvidia | grep -i '^authorization:' | head -n 1 || true)"
NVIDIA_API_KEY=nvidia-test-key
export NVIDIA_API_KEY
assert_eq "nvidia bearer auth" "Bearer nvidia-test-key" "$(dp_request_headers nvidia | grep -i '^authorization:' | head -n 1 | sed 's/^[Aa]uthorization:[[:space:]]*//')"
unset NVIDIA_API_KEY
SETTINGS=$(HAHA_DECISION_PROVIDER=aisense dp_get_settings null)
assert_eq "aisense supported" "true" "$(printf '%s' "${SETTINGS}" | jq -r '.supported')"

# HAHA env configures the provider; aliases normalize.
SETTINGS=$(HAHA_DECISION_PROVIDER=google dp_get_settings '{}')
assert_eq "haha env wins and google normalizes" "gemini" "$(printf '%s' "${SETTINGS}" | jq -r '.provider')"
SETTINGS=$(HAHA_DECISION_PROVIDER=microsoft dp_get_settings '{}')
assert_eq "microsoft alias maps to copilot" "microsoft-copilot" "$(printf '%s' "${SETTINGS}" | jq -r '.provider')"
assert_eq "alias is preserved for diagnostics" "microsoft" "$(printf '%s' "${SETTINGS}" | jq -r '.alias')"
assert_eq "normalizedProvider mirrors provider" "microsoft-copilot" "$(printf '%s' "${SETTINGS}" | jq -r '.normalizedProvider')"
assert_eq "copilot default model" "microsoft-decision-1.1" "$(printf '%s' "${SETTINGS}" | jq -r '.model')"
assert_eq "copilot endpoint" "http://api.individual.githubcopilot.com/v1/decisions" "$(dp_request_uri microsoft-copilot "${DP_REVIEW_QUESTION}" "$(dp_resolve_base_url microsoft-copilot)")"
BODY=$(dp_request_body "microsoft-copilot" "microsoft-decision-1.1" "${DP_REVIEW_QUESTION}" "${DP_REVIEW_OPTIONS}" '{"task":"t"}')
assert_eq "copilot body uses questions array" "choice" "$(printf '%s' "${BODY}" | jq -r '.questions[0].type')"
assert_eq "copilot body has three choices" "3" "$(printf '%s' "${BODY}" | jq -r '.questions[0].choices | length')"
assert_eq "copilot body embeds input" "t" "$(printf '%s' "${BODY}" | jq -r '.input | fromjson | .task')"

# Copilot credential precedence:
#   MICROSOFT_COPILOT_API_KEY -> COPILOT_GITHUB_TOKEN -> GITHUB_TOKEN -> GH_TOKEN
_copilot_auth() {
    dp_request_headers microsoft-copilot | grep -i '^authorization:' | head -n 1 | sed 's/^[Aa]uthorization:[[:space:]]*//'
}
unset MICROSOFT_COPILOT_API_KEY MICROSOFT_COPILOT_TOKEN COPILOT_GITHUB_TOKEN GITHUB_TOKEN GH_TOKEN
assert_eq "copilot no credential sends no auth header" "" "$(_copilot_auth)"
MICROSOFT_COPILOT_API_KEY=api-key-value COPILOT_GITHUB_TOKEN=copilot-token-value \
    GITHUB_TOKEN=github-token-value GH_TOKEN=gh-token-value
export MICROSOFT_COPILOT_API_KEY COPILOT_GITHUB_TOKEN GITHUB_TOKEN GH_TOKEN
assert_eq "copilot prefers MICROSOFT_COPILOT_API_KEY" "Bearer api-key-value" "$(_copilot_auth)"
unset MICROSOFT_COPILOT_API_KEY
assert_eq "copilot falls back to COPILOT_GITHUB_TOKEN" "Bearer copilot-token-value" "$(_copilot_auth)"
unset COPILOT_GITHUB_TOKEN
assert_eq "copilot falls back to GITHUB_TOKEN" "Bearer github-token-value" "$(_copilot_auth)"
unset GITHUB_TOKEN
assert_eq "copilot falls back to GH_TOKEN" "Bearer gh-token-value" "$(_copilot_auth)"
unset GH_TOKEN
export MICROSOFT_COPILOT_API_KEY=api-key-value
assert_eq "copilot MICROSOFT_COPILOT_API_KEY outranks GITHUB_TOKEN" "Bearer api-key-value" \
    "$(GITHUB_TOKEN=github-token-value dp_request_headers microsoft-copilot | grep -i '^authorization:' | head -n 1 | sed 's/^[Aa]uthorization:[[:space:]]*//')"
unset MICROSOFT_COPILOT_API_KEY GITHUB_TOKEN

SETTINGS=$(dp_get_settings '{"workerAgent":"codex"}')
assert_eq "matrix auto provider for codex" "openai" "$(printf '%s' "${SETTINGS}" | jq -r '.provider')"
SETTINGS=$(HAHA_DECISION_AUTO_PROVIDER=false dp_get_settings '{"workerAgent":"codex"}')
assert_eq "auto provider can be disabled" "" "$(printf '%s' "${SETTINGS}" | jq -r '.provider')"
SETTINGS=$(dp_get_settings '{"decisionServiceProvider":"aisense"}')
assert_eq "aisense defaults to rules model" "rules" "$(printf '%s' "${SETTINGS}" | jq -r '.model')"
assert_eq "aisense supported by default" "true" "$(printf '%s' "${SETTINGS}" | jq -r '.supported')"
assert_eq "aisense fallback reason empty" "" "$(printf '%s' "${SETTINGS}" | jq -r '.fallbackReason')"

SETTINGS=$(dp_get_settings '{"decisionServiceProvider":"bifrost"}')
assert_eq "bifrost default model" "SystemOne/LiquidAI/d1-Omni-2B-GGUF:Q8_0" "$(printf '%s' "${SETTINGS}" | jq -r '.model')"

# --- config.json extraction: partial HAHA_CONFIG overlay (fresh source) ---
# A partial section must overlay per key without disturbing the remaining
# built-in defaults (and must never fail loading).
_OVR_TMP="$(mktemp)"
cat > "${_OVR_TMP}" <<'JSON'
{ "decisionProviderConfig": {
    "thresholds": { "shipMinConfidence": 0.99, "maxFieldChars": 1234 },
    "providers": { "openai": { "displayName": "OVERRIDDEN OpenAI", "defaultModel": "ovr-model-1" } }
} }
JSON
_OVR_OUT=$(HAHA_CONFIG="${_OVR_TMP}" bash -c '
  . "$1"
  S=$(dp_get_settings "{\"decisionServiceProvider\":\"openai\"}")
  echo "display=$(printf "%s" "${S}" | jq -r .displayName)"
  echo "model=$(printf "%s" "${S}" | jq -r .model)"
  echo "bifrost=$(dp_provider_field bifrost defaultModel "")"
  echo "supported=$(printf "%s" "${DP_SUPPORTED_PROVIDERS}" | jq length)"
  S2=$(HAHA_DECISION_SHIP_MIN_CONFIDENCE=2 dp_get_settings "{}")
  echo "conf=$(printf "%s" "${S2}" | jq -r .shipMinConfidence)"
  echo "maxchars=${DP_MAX_FIELD_CHARS}"
' _ "${REPO_ROOT}/bin/decision-provider.sh" 2>/dev/null)
assert_eq "overlay displayName applied" "OVERRIDDEN OpenAI" "$(printf '%s\n' "${_OVR_OUT}" | sed -n 's/^display=//p')"
assert_eq "overlay defaultModel applied" "ovr-model-1" "$(printf '%s\n' "${_OVR_OUT}" | sed -n 's/^model=//p')"
assert_eq "overlay keeps other providers" "SystemOne/LiquidAI/d1-Omni-2B-GGUF:Q8_0" "$(printf '%s\n' "${_OVR_OUT}" | sed -n 's/^bifrost=//p')"
assert_eq "overlay supported count unchanged" "12" "$(printf '%s\n' "${_OVR_OUT}" | sed -n 's/^supported=//p')"
assert_eq "overlay threshold applied" "0.99" "$(printf '%s\n' "${_OVR_OUT}" | sed -n 's/^conf=//p')"
assert_eq "overlay maxFieldChars applied" "1234" "$(printf '%s\n' "${_OVR_OUT}" | sed -n 's/^maxchars=//p')"
rm -f "${_OVR_TMP}"

echo "== passed: ${PASS}, failed: ${FAIL} =="
[ "${FAIL}" -eq 0 ]


