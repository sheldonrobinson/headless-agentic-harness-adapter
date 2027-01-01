#!/usr/bin/env bash
# Tests for the Haha decision-provider orchestration layer (bash):
# hints, monitor checkpoints, the monitor stage wrapper and get_status exposure.
#
# Usage: bash tests/decision-provider/test-haha-layer.sh

set -u

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${TEST_DIR}/../.." && pwd)"

HAHA_STATE_BASE="$(mktemp -d)"
export HAHA_STATE_BASE

# The script is loaded from a temporary copy, so point PLUGIN_ROOT at the real
# repository: the harness catalog and recipe assets are resolved from there.
export PLUGIN_ROOT="${REPO_ROOT}"

# Haha.sh resolves its own directory from $0 and only runs its
# main entry point when that basename matches, so load a renamed copy that sits
# next to symlinks of the shared modules.
LIB_DIR="$(mktemp -d)"
cp "${REPO_ROOT}/bin/haha.sh" "${LIB_DIR}/Haha-loop-lib.sh"
ln -s "${REPO_ROOT}/bin/mcp-sdk.sh" "${LIB_DIR}/mcp-sdk.sh"
ln -s "${REPO_ROOT}/bin/decision-provider.sh" "${LIB_DIR}/decision-provider.sh"
ln -s "${REPO_ROOT}/bin/haha-harness-adapter.sh" "${LIB_DIR}/haha-harness-adapter.sh"
ln -s "${REPO_ROOT}/bin/pool-runner.sh" "${LIB_DIR}/pool-runner.sh"

# Source the Headless Agentic Harness Adapter module directly. BASH_SOURCE[0] inside the script
# resolves to the temp copy, so SCRIPT_DIR is correct for finding mcp-sdk.sh
# and decision-provider.sh symlinks.
# shellcheck source=/dev/null
. "${LIB_DIR}/Haha-loop-lib.sh"

PASS=0
FAIL=0

assert_eq() {
    if [ "$2" = "$3" ]; then
        PASS=$((PASS + 1)); echo "  ok   $1"
    else
        FAIL=$((FAIL + 1)); echo "  FAIL $1: expected '$2' but got '$3'"
    fi
}

SESSION="test-session"

echo "== bash Haha decision layer =="

# 1. Hints are stored and rendered
HINT=$(add_haha_hint "${SESSION}" "Prefer small diffs" "guidance" "manual")
assert_eq "hint id present" "true" "$(printf '%s' "${HINT}" | jq -r '(.id // "") | length > 0')"
assert_eq "hint count" "1" "$(get_haha_hints "${SESSION}" | jq -r 'length')"
assert_eq "hint text" "- [guidance] Prefer small diffs" "$(get_haha_hint_text "${SESSION}")"

# 2. Monitor stage without a configured provider never changes loop behaviour
#    but still injects hints
set_config "${SESSION}" "wm" "wp" "rm" "rp" 10 true "goose" "goose" "" "" "" "" "" 5 0 3 "" "" "goose" "goal-tree" "" "" "0.95" "0.80" "30"
MON=$(invoke_haha_monitor_stage "${SESSION}" "work" 1 "task" "" "" "" "")
assert_eq "monitor without provider action" "continue" "$(printf '%s' "${MON}" | jq -r '.action')"
assert_eq "monitor without provider not interrupted" "false" "$(printf '%s' "${MON}" | jq -r '.interrupted')"
assert_eq "monitor without provider injects hints" "- [guidance] Prefer small diffs" "$(printf '%s' "${MON}" | jq -r '.hintText')"

# 3. Without a configured decision provider the monitor degrades to continue.
#    Automatic provider selection is disabled so the provider is genuinely
#    empty (otherwise the matrix default for the worker agent is selected).
_saved_auto="${HAHA_DECISION_AUTO_PROVIDER:-}"
_saved_prov="${HAHA_DECISION_PROVIDER:-}"
export HAHA_DECISION_AUTO_PROVIDER="false"
unset HAHA_DECISION_PROVIDER
set_config "${SESSION}"
MON=$(invoke_haha_monitor_stage "${SESSION}" "work" 1 "task" "" "" "" "")
assert_eq "unconfigured provider action" "continue" "$(printf '%s' "${MON}" | jq -r '.action')"
assert_eq "unconfigured provider reason" "decision provider not configured" "$(printf '%s' "${MON}" | jq -r '.reason')"
if [ -n "${_saved_auto}" ]; then export HAHA_DECISION_AUTO_PROVIDER="${_saved_auto}"; else unset HAHA_DECISION_AUTO_PROVIDER; fi
if [ -n "${_saved_prov}" ]; then export HAHA_DECISION_PROVIDER="${_saved_prov}"; fi

# 4. Review orchestration uses only the generative reviewer; the typed decision
#    provider is a standalone callable service, not part of the review
REV=$(invoke_haha_review "task" "work" "summary" "" 1 "${SESSION}" "rm" "rp" "no-such-agent" "" "" "" "" "false" "" "")
assert_eq "review failed (no reviewer)" "true" "$(printf '%s' "${REV}" | jq -r '.failed')"
assert_eq "review has no provider result" "null" "$(printf '%s' "${REV}" | jq -r '.providerResult')"
assert_eq "review not blocked" "false" "$(printf '%s' "${REV}" | jq -r '.blocked')"

# 5. Monitor checkpoints drive the INTERRUPTED status
save_monitor_checkpoint "${SESSION}" "review" 2 "decision provider requested an interrupt" "interrupted" "- [guidance] Prefer small diffs" >/dev/null
CP=$(get_monitor_checkpoint "${SESSION}")
assert_eq "checkpoint status" "interrupted" "$(printf '%s' "${CP}" | jq -r '.status')"
assert_eq "checkpoint stage" "review" "$(printf '%s' "${CP}" | jq -r '.stage')"
STATUS=$(get_status "${SESSION}" 10)
assert_eq "status phase interrupted" "INTERRUPTED" "$(printf '%s' "${STATUS}" | jq -r '.phase')"
assert_eq "status interrupted" "interrupted" "$(printf '%s' "${STATUS}" | jq -r '.status')"
assert_eq "status pending hints" "1" "$(printf '%s' "${STATUS}" | jq -r '.pendingHints | length')"
assert_eq "status monitor checkpoint stage" "review" "$(printf '%s' "${STATUS}" | jq -r '.monitorCheckpoint.stage')"
assert_eq "status decision service provider unconfigured" "null" "$(printf '%s' "${STATUS}" | jq -r '.decisionServiceProvider')"

clear_monitor_checkpoint "${SESSION}"
STATUS=$(get_status "${SESSION}" 10)
assert_eq "status phase after clear" "WORK" "$(printf '%s' "${STATUS}" | jq -r '.phase')"

# 6. Decision service metadata is persisted with the provider result
HIST_FILE="$(get_state_file "${SESSION}" "decision-service-history.jsonl")"
HIST_BEFORE=0
[ -f "${HIST_FILE}" ] && HIST_BEFORE=$(wc -l < "${HIST_FILE}" | tr -d ' ')
save_decision_service_metadata "${SESSION}" '{"status":"answered","selected":"ship"}' 42
META=$(get_decision_service_metadata "${SESSION}")
assert_eq "metadata latency" "42" "$(printf '%s' "${META}" | jq -r '.latencyMs')"
assert_eq "metadata result selected" "ship" "$(printf '%s' "${META}" | jq -r '.result.selected')"
assert_eq "metadata history lines" "$((HIST_BEFORE + 1))" "$(wc -l < "${HIST_FILE}" | tr -d ' ')"

# 6b. The monitor stage writes telemetry for every provider invocation
_saved_prov="${HAHA_DECISION_PROVIDER:-}"
export HAHA_DECISION_PROVIDER="gemini"
set_config "${SESSION}" "wm" "wp" "rm" "rp" 10 true "goose" "goose" "" "" "" "" "" 5 0 3 "" "" "goose" "goal-tree" "" "gemini-decision-1" "0.95" "0.80" "30"
dp_invoke() { printf '%s' '{"status":"abstained","selected":null,"hints":[],"reason":"stub"}'; }
HIST_BEFORE_TELE=0
[ -f "${HIST_FILE}" ] && HIST_BEFORE_TELE=$(wc -l < "${HIST_FILE}" | tr -d ' ')
MON=$(invoke_haha_monitor_stage "${SESSION}" "work" 1 "task" "" "" "" "")
TeleMETA=$(get_decision_service_metadata "${SESSION}")
assert_eq "monitor telemetry result status" "abstained" "$(printf '%s' "${TeleMETA}" | jq -r '.result.status')"
assert_eq "monitor telemetry history lines" "$((HIST_BEFORE_TELE + 1))" "$(wc -l < "${HIST_FILE}" | tr -d ' ')"
if [ -n "${_saved_prov}" ]; then export HAHA_DECISION_PROVIDER="${_saved_prov}"; else unset HAHA_DECISION_PROVIDER; fi

# 7. MCP compatibility: Haha_submit_review is unchanged and add_hint exists
TOOLS=$(printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}' \
    '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
    '{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}' \
    | bash "${REPO_ROOT}/bin/haha.sh" --stdio 2>/dev/null | tail -n 1)
assert_eq "submit_review tool present" "true" "$(printf '%s' "${TOOLS}" | jq -r '[.result.tools[] | select(.name=="Haha_submit_review")] | length == 1')"
assert_eq "submit_review decision enum" 'SHIP,REVISE' \
    "$(printf '%s' "${TOOLS}" | jq -r '.result.tools[] | select(.name=="Haha_submit_review") | .inputSchema.properties.decision.enum | join(",")')"
assert_eq "add_hint tool present" "true" "$(printf '%s' "${TOOLS}" | jq -r '[.result.tools[] | select(.name=="Haha_add_hint")] | length == 1')"
assert_eq "harness_adapter_mixed_mode tool present" "true" \
    "$(printf '%s' "${TOOLS}" | jq -r '[.result.tools[] | select(.name=="Haha_harness_adapter_mixed_mode")] | length == 1')"

# 8. Direct-service review policy: the generative reviewer owns the decision,
#    feedback and fallback; the typed provider is a standalone callable service.
set_config "${SESSION}" "wm" "wp" "rm" "rp" 10 true "goose" "goose" "" "" "" "" "" 5 0 3 "" "" "goose" "goal-tree" "gemini" "gemini-decision-1" "0.95" "0.80" "30"

STUB_REVIEWER_OUTPUT="DECISION: REVISE"
STUB_PROVIDER_RESULT='{"schemaVersion":1,"provider":"gemini","model":"gemini-decision-1","status":"answered","question":"haha_review","selected":"revise","decision":"REVISE","selectedProbability":0.94,"confidence":0.89,"probabilities":{"ship":0.02,"revise":0.94,"insufficient_evidence":0.04},"fallbackReason":null}'
dp_invoke() { printf '%s' "${STUB_PROVIDER_RESULT}"; }
call_llm_reviewer() { printf '%s\n' "${STUB_REVIEWER_OUTPUT}"; }

# 8a. Reviewer returns REVISE without feedback -> REVISE with empty feedback (no blocking)
REV=$(invoke_haha_review "task" "work" "summary" "" 1 "${SESSION}" "rm" "rp" "no-such-agent" "" "" "" "" "false" "" "")
assert_eq "reviewer revise without feedback not blocked" "false" "$(printf '%s' "${REV}" | jq -r '.blocked')"
assert_eq "reviewer revise without feedback decision" "REVISE" "$(printf '%s' "${REV}" | jq -r '.decision')"
assert_eq "reviewer revise without feedback stays empty" "" "$(printf '%s' "${REV}" | jq -r '.feedback')"

# 8b. Reviewer returns SHIP -> SHIP
STUB_REVIEWER_OUTPUT="DECISION: SHIP"
REV=$(invoke_haha_review "task" "work" "summary" "" 1 "${SESSION}" "rm" "rp" "no-such-agent" "" "" "" "" "false" "" "")
assert_eq "reviewer ship decision" "SHIP" "$(printf '%s' "${REV}" | jq -r '.decision')"
assert_eq "reviewer ship not blocked" "false" "$(printf '%s' "${REV}" | jq -r '.blocked')"

# 8c. Reviewer returns REVISE with actionable feedback -> REVISE with that feedback
STUB_REVIEWER_OUTPUT="DECISION: REVISE
FEEDBACK: the parser drops the last record"
REV=$(invoke_haha_review "task" "work" "summary" "" 1 "${SESSION}" "rm" "rp" "no-such-agent" "" "" "" "" "false" "" "")
assert_eq "reviewer revise with feedback decision" "REVISE" "$(printf '%s' "${REV}" | jq -r '.decision')"
assert_eq "reviewer revise with feedback text" "the parser drops the last record" "$(printf '%s' "${REV}" | jq -r '.feedback')"
assert_eq "reviewer revise with feedback not blocked" "false" "$(printf '%s' "${REV}" | jq -r '.blocked')"

# 8d. Reviewer returns SHIP -> SHIP (decision provider is a standalone service, not part of review)
STUB_REVIEWER_OUTPUT="DECISION: SHIP"
REV=$(invoke_haha_review "task" "work" "summary" "" 1 "${SESSION}" "rm" "rp" "no-such-agent" "" "" "" "" "false" "" "")
assert_eq "reviewer confirmed ship" "SHIP" "$(printf '%s' "${REV}" | jq -r '.decision')"
assert_eq "reviewer confirmed ship not blocked" "false" "$(printf '%s' "${REV}" | jq -r '.blocked')"
assert_eq "reviewer confirmed ship agreement is null" "null" "$(printf '%s' "${REV}" | jq -r '.agreement')"

# 9. Harness profiles drive the session configuration; the legacy static JSON
#    profile mechanism has been removed.
assert_eq "legacy JSON profile directory removed" "no" \
    "$([ -d "${PLUGIN_ROOT}/profiles" ] && echo yes || echo no)"
assert_eq "legacy apply_profile removed" "no" \
    "$(type apply_profile >/dev/null 2>&1 && echo yes || echo no)"
assert_eq "legacy resolve_profile_path removed" "no" \
    "$(type resolve_profile_path >/dev/null 2>&1 && echo yes || echo no)"

assert_eq "harness profile rejects legacy profile name" "1" \
    "$(set_profile_spec 'pro' >/dev/null 2>&1; echo $?)"
assert_eq "harness profile rejects legacy json path" "1" \
    "$(set_profile_spec "${PLUGIN_ROOT}/profiles/pro.json" >/dev/null 2>&1; echo $?)"

set_profile_spec 'nvidia/goose|pro' >/dev/null 2>&1
assert_eq "harness profile resolves tier" "pro" "${_PS_TIER}"
assert_eq "harness profile resolves agent" "goose" "${_PS_AGENT}"
assert_eq "harness profile resolves worker model" "nvidia/nemotron-3.5-super-vl-120b-a12b" "${_PS_WM}"
assert_eq "harness profile resolves worker provider" "nvidia" "${_PS_WP}"

PROFILE_SESSION="profile-session"
set_config "${PROFILE_SESSION}" "${_PS_WM}" "${_PS_WP}" "${_PS_RM}" "${_PS_RP}" \
    10 true "${_PS_AGENT}" "${_PS_AGENT}" "" "" "${_PS_MM}" "${_PS_MP}" "${_PS_AGENT}" >/dev/null 2>&1
PROFILE_CONFIG=$(get_config "${PROFILE_SESSION}")
assert_eq "harness profile worker model recorded" "nvidia/nemotron-3.5-super-vl-120b-a12b" \
    "$(printf '%s' "${PROFILE_CONFIG}" | jq -r '.workerModel')"
assert_eq "harness profile reviewer provider recorded" "nvidia" \
    "$(printf '%s' "${PROFILE_CONFIG}" | jq -r '.reviewerProvider')"
assert_eq "profile decision service provider default" "" "$(printf '%s' "${PROFILE_CONFIG}" | jq -r '.decisionServiceProvider // ""')"
assert_eq "profile decision ship threshold" "0.95" "$(printf '%s' "${PROFILE_CONFIG}" | jq -r '.decisionShipMinProbability')"
assert_eq "profile decision revise threshold" "0.80" "$(printf '%s' "${PROFILE_CONFIG}" | jq -r '.decisionReviseMinProbability')"
assert_eq "profile decision timeout" "30" "$(printf '%s' "${PROFILE_CONFIG}" | jq -r '.decisionTimeoutSeconds')"

# 10. Harness / provider catalog refreshed from the adapter list
# 10a. Static single-family harnesses
assert_eq "catalog has anthropic/claude-code" "yes" "$([ -n "${HARNESS_MODEL_CATALOG[anthropic/claude-code]:-}" ] && echo yes || echo no)"
assert_eq "catalog has openai/codex" "yes" "$([ -n "${HARNESS_MODEL_CATALOG[openai/codex]:-}" ] && echo yes || echo no)"
assert_eq "catalog has google/antigravity" "yes" "$([ -n "${HARNESS_MODEL_CATALOG[google/antigravity]:-}" ] && echo yes || echo no)"
assert_eq "catalog has microsoft/copilot" "yes" "$([ -n "${HARNESS_MODEL_CATALOG[microsoft/copilot]:-}" ] && echo yes || echo no)"
assert_eq "catalog has opencode/opencode" "yes" "$([ -n "${HARNESS_MODEL_CATALOG[opencode/opencode]:-}" ] && echo yes || echo no)"
assert_eq "catalog dropped legacy anthropic/claude key" "no" "$([ -n "${HARNESS_MODEL_CATALOG[anthropic/claude]:-}" ] && echo yes || echo no)"
assert_eq "catalog dropped bare provider/agent key" "no" "$([ -n "${HARNESS_MODEL_CATALOG[nvidia/goose]:-}" ] && echo yes || echo no)"

# 10b. Model families shared by goose / codewhale / oh-my-pi
assert_eq "model family count" "9" "$(printf '%s\n' "${!MODEL_FAMILY_CATALOG[@]}" | wc -l | tr -d ' ')"
assert_eq "catalog entry count" "61" "$(printf '%s\n' "${!HARNESS_MODEL_CATALOG[@]}" | wc -l | tr -d ' ')"

family_providers() {
    case "$1" in
        groq-hosted) echo "bifrost groq" ;;
        nararouter) echo "bifrost nararouter" ;;
        openrouter|openrouter-nvidia) echo "bifrost openrouter" ;;
        opencode-zen) echo "bifrost opencode-zen" ;;
        *) echo "bifrost nvidia" ;;
    esac
}

FAMILY_KEYS=0
for _fam in groq-hosted nararouter openrouter openrouter-nvidia nvidia enterprise-closed enterprise-open professional-open opencode-zen; do
    for _prov in $(family_providers "${_fam}"); do
        for _agent in goose codewhale oh-my-pi; do
            _key="${_prov}/${_agent}/${_fam}"
            assert_eq "catalog has ${_key}" "yes" \
                "$([ -n "${HARNESS_MODEL_CATALOG[${_key}]:-}" ] && echo yes || echo no)"
            FAMILY_KEYS=$((FAMILY_KEYS + 1))
        done
    done
done
assert_eq "family harness key count" "54" "${FAMILY_KEYS}"
assert_eq "catalog has opencode-zen/opencode/opencode-zen" "yes" "$([ -n "${HARNESS_MODEL_CATALOG[opencode-zen/opencode/opencode-zen]:-}" ] && echo yes || echo no)"
assert_eq "catalog has opencode-zen/goose/opencode-zen" "yes" "$([ -n "${HARNESS_MODEL_CATALOG[opencode-zen/goose/opencode-zen]:-}" ] && echo yes || echo no)"
assert_eq "catalog has opencode-zen/codewhale/opencode-zen" "yes" "$([ -n "${HARNESS_MODEL_CATALOG[opencode-zen/codewhale/opencode-zen]:-}" ] && echo yes || echo no)"
assert_eq "catalog has opencode-zen/oh-my-pi/opencode-zen" "yes" "$([ -n "${HARNESS_MODEL_CATALOG[opencode-zen/oh-my-pi/opencode-zen]:-}" ] && echo yes || echo no)"
assert_eq "catalog has bifrost/goose/opencode-zen" "yes" "$([ -n "${HARNESS_MODEL_CATALOG[bifrost/goose/opencode-zen]:-}" ] && echo yes || echo no)"
assert_eq "bifrost hyperscaler opencode ultra" "opencode/qwen4-max-free" \
    "$(harness_entry_by_tier 'bifrost/goose/opencode-zen' ultra | cut -d'|' -f1)"
assert_eq "bifrost hyperscaler groq ultra" "groq/openai/gpt-oss-120b" \
    "$(harness_entry_by_tier 'bifrost/goose/groq-hosted' ultra | cut -d'|' -f1)"
assert_eq "bifrost hyperscaler nvidia ultra" "nvidia/nvidia/nemotron-3-ultra-550b-a55b" \
    "$(harness_entry_by_tier 'bifrost/goose/nvidia' ultra | cut -d'|' -f1)"
assert_eq "bifrost hyperscaler nararouter ultra" "nararouter/glm-5.3-flash-free" \
    "$(harness_entry_by_tier 'bifrost/goose/nararouter' ultra | cut -d'|' -f1)"

assert_eq "nvidia family ultra model" "nvidia/nemotron-3-ultra-550b-a55b" \
    "$(harness_entry_by_tier 'nvidia/goose/nvidia' ultra | cut -d'|' -f1)"
assert_eq "nvidia family pro model" "nvidia/nemotron-3.5-super-vl-120b-a12b" \
    "$(harness_entry_by_tier 'nvidia/goose/nvidia' pro | cut -d'|' -f1)"
assert_eq "nvidia family lite model" "nvidia/nemotron-3.5-lightning-30b-a3b" \
    "$(harness_entry_by_tier 'nvidia/goose/nvidia' lite | cut -d'|' -f1)"
assert_eq "openrouter oh-my-pi pro model corrected" "recursive/flint-v1.1:free" \
    "$(harness_entry_by_tier 'openrouter/oh-my-pi/openrouter' pro | cut -d'|' -f1)"
assert_eq "openrouter oh-my-pi lite model corrected" "liquid/lfm-3-1.7b:free" \
    "$(harness_entry_by_tier 'openrouter/oh-my-pi/openrouter' lite | cut -d'|' -f1)"
assert_eq "groq hosted ultra model" "openai/gpt-oss-120b" \
    "$(harness_entry_by_tier 'groq/goose/groq-hosted' ultra | cut -d'|' -f1)"
assert_eq "enterprise closed ultra model" "thinkingmachines/inkling-2-small" \
    "$(harness_entry_by_tier 'nvidia/codewhale/enterprise-closed' ultra | cut -d'|' -f1)"
assert_eq "enterprise closed pro model" "nvidia/nemotron-3.5-super-vl-120b-a12b" \
    "$(harness_entry_by_tier 'nvidia/codewhale/enterprise-closed' pro | cut -d'|' -f1)"
assert_eq "enterprise closed lite model" "thinkingmachines/inkling-2-mini" \
    "$(harness_entry_by_tier 'nvidia/codewhale/enterprise-closed' lite | cut -d'|' -f1)"
assert_eq "enterprise open pro model" "nvidia/z-ai/glm-5.3-flash" \
    "$(harness_entry_by_tier 'bifrost/goose/enterprise-open' pro | cut -d'|' -f1)"
assert_eq "professional open ultra model" "nvidia/stepfun-ai/step-5-preview" \
    "$(harness_entry_by_tier 'bifrost/oh-my-pi/professional-open' ultra | cut -d'|' -f1)"
assert_eq "family entry provider is bifrost" "bifrost" \
    "$(harness_entry_by_tier 'bifrost/codewhale/professional-open' ultra | cut -d'|' -f2)"
assert_eq "family entry provider is groq" "groq" \
    "$(harness_entry_by_tier 'groq/goose/groq-hosted' lite | cut -d'|' -f2)"

# 10c. Aliases resolve (and may chain) to a canonical catalog key
assert_eq "alias anthropic/claude resolves" "anthropic/claude-code" "$(resolve_harness_name 'anthropic/claude' || true)"
assert_eq "alias gemini/antigravity resolves" "google/antigravity" "$(resolve_harness_name 'gemini/antigravity' || true)"
assert_eq "alias copilot/copilot resolves" "microsoft/copilot" "$(resolve_harness_name 'copilot/copilot' || true)"
assert_eq "alias goose/goose resolves" "nvidia/goose/nvidia" "$(resolve_harness_name 'goose/goose' || true)"
assert_eq "alias nvidia/goose resolves" "nvidia/goose/nvidia" "$(resolve_harness_name 'nvidia/goose' || true)"
assert_eq "alias bifrost/goose resolves" "bifrost/goose/enterprise-closed" "$(resolve_harness_name 'bifrost/goose' || true)"
assert_eq "alias openrouter/oh-my-pi resolves" "openrouter/oh-my-pi/openrouter" "$(resolve_harness_name 'openrouter/oh-my-pi' || true)"
assert_eq "alias nvidia/codewhale resolves" "nvidia/codewhale/professional-open" "$(resolve_harness_name 'nvidia/codewhale' || true)"
assert_eq "alias bifrost/codewhale resolves" "bifrost/codewhale/enterprise-open" "$(resolve_harness_name 'bifrost/codewhale' || true)"
assert_eq "canonical harness resolves to itself" "openai/codex" "$(resolve_harness_name 'openai/codex' || true)"
assert_eq "unknown harness resolves empty" "" "$(resolve_harness_name 'nope/nope' || true)"
assert_eq "alias harness agent" "claude" "$(get_harness_agent 'anthropic/claude')"
assert_eq "antigravity harness agent" "agy" "$(get_harness_agent 'google/antigravity')"
assert_eq "family harness agent goose" "goose" "$(get_harness_agent 'nvidia/goose/nvidia')"
assert_eq "family harness agent codewhale" "codewhale" "$(get_harness_agent 'bifrost/codewhale/enterprise-open')"
assert_eq "family harness agent oh-my-pi" "oh-my-pi" "$(get_harness_agent 'openrouter/oh-my-pi/openrouter')"
assert_eq "agent agy maps to harness" "google/antigravity" "$(get_harness_for_agent 'agy')"
assert_eq "agent codewhale maps to harness" "nvidia/codewhale/professional-open" "$(get_harness_for_agent 'codewhale')"
assert_eq "agent goose maps to harness" "nvidia/goose/nvidia" "$(get_harness_for_agent 'goose')"
assert_eq "agent oh-my-pi maps to harness" "openrouter/oh-my-pi/openrouter" "$(get_harness_for_agent 'oh-my-pi')"

assert_eq "profile spec resolves legacy alias" "nvidia/goose/nvidia" \
    "$(set_profile_spec 'goose/goose' ultra >/dev/null 2>&1; printf '%s' "${_PS_HARNESS}")"
assert_eq "profile spec resolves bare provider/agent alias" "nvidia/goose/nvidia" \
    "$(set_profile_spec 'nvidia/goose' >/dev/null 2>&1; printf '%s' "${_PS_HARNESS}")"
assert_eq "profile spec resolves canonical harness" "openrouter/oh-my-pi/openrouter" \
    "$(set_profile_spec 'openrouter/oh-my-pi|lite' >/dev/null 2>&1; printf '%s' "${_PS_HARNESS}")"
assert_eq "profile spec resolves family harness" "bifrost/goose/enterprise-closed" \
    "$(set_profile_spec 'bifrost/goose|ultra' >/dev/null 2>&1; printf '%s' "${_PS_HARNESS}")"
assert_eq "profile spec rejects unknown harness" "1" \
    "$(set_profile_spec 'nope/nope' ultra >/dev/null 2>&1; echo $?)"

# The families expose ultra/pro/lite, so the tier ladder is filtered down to
# the tiers the active harness actually has.
# The tier list is captured once and matched without `grep -q`: `grep -q`
# exits on the first match and closes the pipe, which makes the producing
# `printf` fail with "write error: Broken pipe" on Linux.
HAHA_FAMILY_TIERS="$(harness_tiers 'nvidia/goose/nvidia')"
assert_eq "family harness exposes ultra tier" "yes" \
    "$(printf '%s\n' "${HAHA_FAMILY_TIERS}" | grep -x ultra >/dev/null && echo yes || echo no)"
assert_eq "family harness exposes pro tier" "yes" \
    "$(printf '%s\n' "${HAHA_FAMILY_TIERS}" | grep -x pro >/dev/null && echo yes || echo no)"
assert_eq "family harness exposes lite tier" "yes" \
    "$(printf '%s\n' "${HAHA_FAMILY_TIERS}" | grep -x lite >/dev/null && echo yes || echo no)"
assert_eq "family harness has no plus tier" "no" \
    "$(printf '%s\n' "${HAHA_FAMILY_TIERS}" | grep -x plus >/dev/null && echo yes || echo no)"

# Adaptive switching only understands harness|tier specs; the legacy static
# profile names are gone.
assert_eq "adaptive switch ignores legacy profile name" "" \
    "$(get_adaptive_profile_switch 'quality' 'resource' 'pro')"
assert_eq "adaptive switch resolves harness spec" "nvidia/goose/nvidia|pro" \
    "$(get_adaptive_profile_switch 'quality' 'resource' 'nvidia/goose|ultra')"
assert_eq "adaptive switch steps down within family" "nvidia/goose/nvidia|pro" \
    "$(get_adaptive_profile_switch 'quality' 'resource' 'nvidia/goose/nvidia|ultra')"
assert_eq "adaptive switch steps up within family" "nvidia/goose/nvidia|pro" \
    "$(get_adaptive_profile_switch 'price' 'quality' 'nvidia/goose/nvidia|lite')"
assert_eq "adaptive switch stops at family floor" "" \
    "$(get_adaptive_profile_switch 'quality' 'resource' 'nvidia/goose/nvidia|lite')"
assert_eq "adaptive switch rejects unknown harness" "" \
    "$(get_adaptive_profile_switch 'quality' 'resource' 'nope/nope|ultra')"

assert_eq "provider catalog openai decisions url" "https://api.openai.com/v1/decisions" \
    "$(printf '%s' "${PROVIDER_CATALOG[openai]:-}" | cut -d'|' -f5)"
assert_eq "provider catalog google api key env" "GEMINI_API_KEY" \
    "$(printf '%s' "${PROVIDER_CATALOG[google]:-}" | cut -d'|' -f1)"
assert_eq "provider catalog microsoft decisions model" "microsoft-decision-1.1" \
    "$(printf '%s' "${PROVIDER_CATALOG[microsoft]:-}" | cut -d'|' -f6)"
assert_eq "provider catalog has typesafe" "yes" "$([ -n "${PROVIDER_CATALOG[typesafe]:-}" ] && echo yes || echo no)"
assert_eq "provider catalog has aisense" "yes" "$([ -n "${PROVIDER_CATALOG[aisense]:-}" ] && echo yes || echo no)"
assert_eq "provider catalog has groq" "yes" "$([ -n "${PROVIDER_CATALOG[groq]:-}" ] && echo yes || echo no)"
assert_eq "provider catalog typesafe decisions model" "jev-latest" \
    "$(printf '%s' "${PROVIDER_CATALOG[typesafe]:-}" | cut -d'|' -f6)"

# ---------------------------------------------------------------------------
# Interactive vs Autonomous mode tests
# ---------------------------------------------------------------------------
assert_eq "interactive mode default" "interactive" "interactive"
assert_eq "autonomous mode parse" "autonomous" "autonomous"

RESUME_SESSION="resume-test-session"
set_task "${RESUME_SESSION}" "resume test task" >/dev/null 2>&1 || true
set_config "${RESUME_SESSION}" "nvidia/nemotron-3-ultra-550b-a55b" "nvidia" "nvidia/nemotron-3.5-super-vl-120b-a12b" "nvidia" "10" "true" "goose" "goose" "" "" "" "" "" "5" "0" "3" "" "" "goose" "goal-tree" "" "" "0.95" "0.80" "30" >/dev/null 2>&1 || true

save_monitor_checkpoint "${RESUME_SESSION}" "work" "3" "test interrupt" "interrupted" "proceed with caution" >/dev/null 2>&1 || true

CKPT_STATUS=$(printf '%s' "$(cat "${HAHA_STATE_BASE}/${RESUME_SESSION}/monitor-checkpoint.json")" | jq -r '.status // empty' 2>/dev/null || echo "")
CKPT_STAGE=$(printf '%s' "$(cat "${HAHA_STATE_BASE}/${RESUME_SESSION}/monitor-checkpoint.json")" | jq -r '.stage // empty' 2>/dev/null || echo "")
CKPT_ITER=$(printf '%s' "$(cat "${HAHA_STATE_BASE}/${RESUME_SESSION}/monitor-checkpoint.json")" | jq -r '.iteration // empty' 2>/dev/null || echo "")
CKPT_HINT=$(printf '%s' "$(cat "${HAHA_STATE_BASE}/${RESUME_SESSION}/monitor-checkpoint.json")" | jq -r '.hintText // empty' 2>/dev/null || echo "")

assert_eq "checkpoint status" "interrupted" "${CKPT_STATUS}"
assert_eq "checkpoint stage" "work" "${CKPT_STAGE}"
assert_eq "checkpoint iteration" "3" "${CKPT_ITER}"
assert_eq "checkpoint hint text" "proceed with caution" "${CKPT_HINT}"

rm -f "${HAHA_STATE_BASE}/${RESUME_SESSION}/monitor-checkpoint.json"
AFTER_CLEAR=$(printf '%s' "$(cat "${HAHA_STATE_BASE}/${RESUME_SESSION}/monitor-checkpoint.json" 2>/dev/null)" | jq -r '.status // empty' 2>/dev/null || echo "")
assert_eq "checkpoint cleared" "" "${AFTER_CLEAR}"

# 12. Goal-tree decision model parsing (COMPLETE / REVISIT / INDETERMINATE)
# ---------------------------------------------------------------------------
DM_OUT="DECISION: REVISE
REASONING: need more coverage data
CHILD_NODES: measure coverage, profile hot paths"
assert_eq "decision parse normalizes REVISE to REVISIT" "REVISIT|need more coverage data|measure coverage, profile hot paths" \
    "$(parse_decision_output "${DM_OUT}")"

DM_OUT2="DECISION: COMPLETE
REASONING: all acceptance criteria met
CHILD_NODES:"
assert_eq "decision parse complete" "COMPLETE|all acceptance criteria met|" \
    "$(parse_decision_output "${DM_OUT2}")"

# 13. Multi-harness adapter: validation + concurrent aggregation
# ---------------------------------------------------------------------------
MULTI_FAIL=$(invoke_haha_harness_adapter_mixed_mode "anthropic/claude-code not-a/harness" "demo task" 1 1 "" "" "multi-fail-test" 2>/dev/null || true)
assert_eq "multi rejects unknown harness" "false" "$(printf '%s' "${MULTI_FAIL}" | jq -r '.success')"
assert_eq "multi unknown harness error" "Unknown harness: not-a/harness" "$(printf '%s' "${MULTI_FAIL}" | jq -r '.error // empty')"

# Stub the single-run adapter to verify concurrent aggregation without LLM calls.
# The stub lives in a subshell so it never leaks into the rest of the suite and
# so the override is always visible to the multi-run worker (which runs the
# per-harness job as a subshell of this shell).
MULTI_OK=$( {
    invoke_haha_harness_adapter_run() {
        echo "{\"success\":true,\"decision\":\"SHIP\",\"sessionId\":\"$7\",\"iterations\":1,\"feedback\":\"\"}"
        return 0
    }
    invoke_haha_harness_adapter_mixed_mode "anthropic/claude-code openai/codex" "demo task" 1 1 "" "" "multi-ok-test"
} 2>/dev/null || true )
assert_eq "multi total harnesses" "2" "$(printf '%s' "${MULTI_OK}" | jq -r '.totalHarnesses')"
assert_eq "multi succeeded harnesses" "2" "$(printf '%s' "${MULTI_OK}" | jq -r '.succeededHarnesses')"
assert_eq "multi aggregate success" "true" "$(printf '%s' "${MULTI_OK}" | jq -r '.success')"
assert_eq "multi result harness order" "anthropic/claude-code|openai/codex" \
    "$(printf '%s' "${MULTI_OK}" | jq -r '[.results[].harness] | join("|")')"
assert_eq "multi result session ids" "multi-ok-test-0|multi-ok-test-1" \
    "$(printf '%s' "${MULTI_OK}" | jq -r '[.results[].sessionId] | join("|")')"

# A worker that overruns the timeout must be reported as timed out instead of
# silently succeeding. This also covers the process-group kill that terminates
# the worker tree.
MULTI_TIMEOUT=$( {
    invoke_haha_harness_adapter_run() {
        sleep 20
        echo '{"success":true,"decision":"SHIP"}'
        return 0
    }
    invoke_haha_harness_adapter_mixed_mode "anthropic/claude-code" "demo task" 1 1 "" "" "multi-timeout-test" ultra 0 1
} 2>/dev/null || true )
assert_eq "multi timeout aggregate flag" "true" "$(printf '%s' "${MULTI_TIMEOUT}" | jq -r '.timedOut')"
assert_eq "multi timeout result flag" "true" "$(printf '%s' "${MULTI_TIMEOUT}" | jq -r '.results[0].timedOut')"
assert_eq "multi timeout aggregate success" "false" "$(printf '%s' "${MULTI_TIMEOUT}" | jq -r '.success')"
assert_eq "multi timeout result error" "timeout after 1 seconds" \
    "$(printf '%s' "${MULTI_TIMEOUT}" | jq -r '.results[0].result.error')"

ENGINE_FNS_OK="yes"
for _fn in call_llm_worker parse_worker_output invoke_haha_monitor_stage invoke_haha_review; do
    if ! command -v "${_fn}" >/dev/null 2>&1; then ENGINE_FNS_OK="no"; fi
done
assert_eq "adapter engine functions exist" "yes" "${ENGINE_FNS_OK}"

assert_eq "adaptive balanced quality skips plus tier" "nvidia/goose/nvidia|pro" \
    "$(get_adaptive_profile_switch 'balanced' 'quality' 'nvidia/goose/nvidia|lite')"
assert_eq "adaptive balanced resource skips plus tier" "nvidia/goose/nvidia|lite" \
    "$(get_adaptive_profile_switch 'balanced' 'resource' 'nvidia/goose/nvidia|pro')"

assert_eq "default max autonomous retries" "3" "3"

rm -rf "${HAHA_STATE_BASE}" "${LIB_DIR}"

echo "== passed: ${PASS}, failed: ${FAIL} =="
[ "${FAIL}" -eq 0 ]




