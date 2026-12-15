#!/usr/bin/env bash
# =============================================================================
# decision-provider.sh - Optional typed Decisions API provider layer for the
# Headless Agentic Harness Adapter. Bash mirror of bin/decision-provider.psm1.
#
# The Decisions APIs return typed judgments and probabilities, never the
# actionable written feedback Haha requires on REVISE. The generative reviewer
# therefore remains responsible for feedback, confirmation and fallback.
#
# Contents:
#   * Normalized internal result schema (schemaVersion 1)
#   * One common semantic question "haha_review" with options
#     ship / revise / insufficient_evidence
#   * A monitor question "haha_monitor" with options proceed / interrupt used by
#     the monitor stage that wraps the Work and Review stages (interrupt + hints)
#   * Adapters: openai, azure-openai, gemini, microsoft-foundry,
#     microsoft-copilot, openrouter, opencode, nvidia, bifrost, typesafe, aisense, llamacpp
#   * Asymmetric thresholds and the retry / failure policy
#   * OPENAI_BASE_URL handling rules (native OpenAI adapter only)
#
# Credentials are read from the environment only and are never persisted.
#
# Configuration lives in config.json under "decisionProviderConfig" (questions,
# option descriptions, question instructions, thresholds, provider/agent
# aliases, the default-provider map, goose-family lists, and per-provider
# contracts: displayName, defaultModel, contract decisions|systemone|
# systemone-instructions, path, baseUrl env/default/host:port mode, auth
# header/env chain). Identical built-in defaults below keep behaviour unchanged
# when the file/section is absent; a present section overlays per key. The
# PowerShell mirror (bin/decision-provider.psm1) implements the same model.
# =============================================================================

# Built-in decision-provider contracts. This is the ONLY place per-provider
# strings live in code; config.json "decisionProviderConfig.providers" overlays
# it per key (see dp_load_config).
DP_PROVIDER_CONTRACTS='{
  "openai": {"displayName":"OpenAI","defaultModel":"","contract":"decisions","path":"/decisions","baseUrl":{"env":"OPENAI_BASE_URL","default":"https://api.openai.com/v1"},"auth":{"header":"Authorization","prefix":"Bearer ","env":["OPENAI_API_KEY"]}},
  "azure-openai": {"displayName":"Azure OpenAI","defaultModel":"","contract":"decisions","path":"/openai/v1/decisions","baseUrl":{"env":"AZURE_OPENAI_ENDPOINT","default":""},"auth":{"mode":"apiKeyOrToken","keyHeader":"api-key","keyPrefix":"","keyEnv":["AZURE_OPENAI_API_KEY"],"tokenHeader":"Authorization","tokenPrefix":"Bearer ","tokenEnv":["AZURE_OPENAI_TOKEN"]}},
  "gemini": {"displayName":"Google","defaultModel":"","contract":"decisions","path":"/decisions","baseUrl":{"env":"GEMINI_DECISIONS_BASE_URL","default":"https://generativelanguage.googleapis.com/v1beta"},"auth":{"header":"x-goog-api-key","prefix":"","env":["GEMINI_API_KEY"]}},
  "microsoft-foundry": {"displayName":"Microsoft Foundry","defaultModel":"","contract":"systemone","path":"/providers/microsoft/v1/systemone","baseUrl":{"env":"MICROSOFT_FOUNDRY_BASE_URL","default":""},"auth":{"mode":"apiKeyOrToken","keyHeader":"Authorization","keyPrefix":"Bearer ","keyEnv":["MICROSOFT_FOUNDRY_API_KEY"],"tokenHeader":"Authorization","tokenPrefix":"Bearer ","tokenEnv":["MICROSOFT_FOUNDRY_TOKEN"]}},
  "microsoft-copilot": {"displayName":"Microsoft","defaultModel":"microsoft-decision-1.1","contract":"decisions","path":"/v1/decisions","baseUrl":{"env":["MICROSOFT_COPILOT_BASE_URL","GITHUB_COPILOT_BASE_URL"],"default":"http://api.individual.githubcopilot.com"},"auth":{"mode":"apiKeyOrToken","keyHeader":"Authorization","keyPrefix":"Bearer ","keyEnv":["MICROSOFT_COPILOT_API_KEY","COPILOT_GITHUB_TOKEN","GITHUB_TOKEN","GH_TOKEN"],"tokenHeader":"Authorization","tokenPrefix":"Bearer ","tokenEnv":["MICROSOFT_COPILOT_TOKEN"]}},
  "openrouter": {"displayName":"OpenRouter","defaultModel":"perplexity/pplx-decider-v1.3:free","contract":"systemone","path":"/decisions","baseUrl":{"env":"OPENROUTER_DECISIONS_BASE_URL","default":"https://openrouter.ai/api/alpha"},"auth":{"header":"Authorization","prefix":"Bearer ","env":["OPENROUTER_API_KEY"]}},
  "opencode": {"displayName":"OpenCode","defaultModel":"jev-1.13-free","contract":"systemone","path":"/systemone","baseUrl":{"env":"OPENCODE_DECISIONS_BASE_URL","default":"https://opencode.ai/inference/systemone/v1"},"auth":{"header":"Authorization","prefix":"Bearer ","env":["OPENCODE_API_KEY"]}},
  "nvidia": {"displayName":"NVIDIA","defaultModel":"perplexity-ai/pplx-decider-v1.3","contract":"systemone","path":"/systemone","baseUrl":{"env":"NVIDIA_DECISIONS_BASE_URL","default":"https://integrate.api.nvidia.com/v1"},"auth":{"header":"Authorization","prefix":"Bearer ","env":["NVIDIA_API_KEY"]}},
  "bifrost": {"displayName":"Bifrost","defaultModel":"SystemOne/LiquidAI/d1-Omni-2B-GGUF:Q8_0","contract":"systemone-instructions","path":"/v1/systemone","baseUrl":{"env":"BIFROST_BASE_URL","mode":"hostPort","hostEnv":"BIFROST_HOST","hostDefault":"localhost","portEnv":"BIFROST_PORT","portDefault":"8080","loopbackScheme":"http","remoteScheme":"https"},"auth":{"header":"x-bf-vk","prefix":"","env":["BIFROST_TOKEN"]}},
  "typesafe": {"displayName":"TypeSafe","defaultModel":"jev-latest","contract":"systemone","path":"/systemone","baseUrl":{"env":"TYPESAFE_BASE_URL","default":"https://api.typesafe.ai/v1"},"auth":{"header":"Authorization","prefix":"Bearer ","env":["TYPESAFE_API_KEY"]}},
  "aisense": {"displayName":"AISense","defaultModel":"rules","contract":"decisions","path":"/v1/decide","baseUrl":{"env":"AISENSE_BASE_URL","default":"https://aisenseapi.com/services"},"auth":{"header":"Authorization","prefix":"Bearer ","env":["AISENSE_API_KEY"]}},
  "llamacpp": {"displayName":"LlaMaCpp","defaultModel":"LiquidAI/d1-Omni-2B-GGUF:Q8_0","contract":"systemone-instructions","path":"/v1/systemone","baseUrl":{"env":"LLAMA_BASE_URL","mode":"hostPort","hostEnv":"LLAMA_HOST","hostDefault":"localhost","portEnv":"LLAMA_PORT","portDefault":"8080","loopbackScheme":"http","remoteScheme":"http"},"auth":{"header":"Authorization","prefix":"Bearer ","env":["LLAMA_API_KEY"]}}
}'

DP_SCHEMA_VERSION=1
DP_REVIEW_QUESTION="haha_review"
DP_REVIEW_OPTIONS='["ship","revise","insufficient_evidence"]'
DP_MONITOR_QUESTION="haha_monitor"
DP_MONITOR_OPTIONS='["proceed","interrupt"]'

# Human-readable descriptions sent alongside each choice value. Overlaid from
# config.json "decisionProviderConfig.optionDescriptions" by dp_load_config;
# kept in sync with $script:OptionDescriptions in bin/decision-provider.psm1.
DP_OPTION_DESCRIPTIONS='{
  "ship":"All acceptance criteria are supported by the supplied evidence; no revision is needed",
  "revise":"Specific requirements remain incomplete or incorrect",
  "insufficient_evidence":"The evidence is incomplete, truncated, contradictory, or unsuitable for a reliable decision",
  "proceed":"The stage may proceed; no interruption is required",
  "interrupt":"Processing should be interrupted so a human or another system can supply guidance"
}'

# Human-readable question instructions required by SystemOne decision
# servers that validate them (llamacpp + bifrost; per-question
# "instructions" field). Overlaid from config.json
# "decisionProviderConfig.questionInstructions" by dp_load_config; kept in
# sync with $script:QuestionInstructions in bin/decision-provider.psm1.
declare -A DP_QUESTION_INSTRUCTIONS=(
    ["haha_review"]="Based on the supplied evidence, are all acceptance criteria met (ship), do specific requirements remain incomplete or incorrect (revise), or is the evidence insufficient for a reliable decision (insufficient_evidence)? Choose exactly one option."
    ["haha_monitor"]="Based on the supplied evidence, should processing proceed without interruption (proceed), or must it be interrupted so a human or another system can supply guidance (interrupt)? Choose exactly one option."
)
# Derived from DP_PROVIDER_CONTRACTS (recomputed after any config overlay).
dp_refresh_supported_providers() {
    DP_SUPPORTED_PROVIDERS=$(printf '%s' "${DP_PROVIDER_CONTRACTS}" | jq -c 'keys_unsorted' 2>/dev/null || printf '%s' '[]')
}
dp_refresh_supported_providers

# Bootstrap thresholds (starting values, not calibrated defaults)
DP_SHIP_MIN_CONFIDENCE=0.90
DP_REVISE_MIN_CONFIDENCE=0.70
DP_SHIP_MIN_MARGIN=0.30
DP_REVISE_MIN_MARGIN=0.20

# Evidence envelope bounds
DP_MAX_FIELD_CHARS=8000

# Provider aliases (input name -> canonical provider). Overlaid from
# config.json "decisionProviderConfig.providerAliases" by dp_load_config.
DP_PROVIDER_ALIASES='{
  "microsoft":"microsoft-copilot", "msft":"microsoft-copilot",
  "copilot":"microsoft-copilot", "github-copilot":"microsoft-copilot",
  "foundry":"microsoft-foundry", "azure-foundry":"microsoft-foundry",
  "google":"gemini",
  "azure":"azure-openai", "azureopenai":"azure-openai"
}'

# Agent aliases (input name -> canonical agent). Overlaid from config.json
# "decisionProviderConfig.agentAliases" by dp_load_config.
DP_AGENT_ALIASES='{
  "anthropic":"claude-code", "claude":"claude-code",
  "openai":"codex",
  "google":"antigravity", "gemini":"antigravity",
  "microsoft":"copilot"
}'

# Default decision provider per canonical agent. Overlaid from config.json
# "decisionProviderConfig.defaultProviders" by dp_load_config.
DP_DEFAULT_PROVIDERS='{
  "claude-code":"typesafe", "codex":"openai",
  "copilot":"microsoft-copilot", "antigravity":"gemini",
  "oh-my-pi":"aisense", "opencode":"aisense",
  "codewhale":"aisense", "goose":"aisense"
}'

# Multi-family agents: any supported provider is compatible (the provider is
# checked against DP_GOOSE_FAMILY_PROVIDERS instead of a single default).
# Overlaid from config.json "decisionProviderConfig.multiFamilyAgents".
DP_MULTI_FAMILY_AGENTS='["oh-my-pi","opencode","codewhale","goose"]'

# Providers compatible with the multi-family (goose-family) agents. Overlaid
# from config.json "decisionProviderConfig.gooseFamilyProviders".
DP_GOOSE_FAMILY_PROVIDERS='["openrouter","opencode","aisense","bifrost","nvidia","llamacpp"]'

# =============================================================================
# CONFIGURATION (config.json "decisionProviderConfig" overlay)
# =============================================================================
# Discovery mirrors the haha.sh catalog loaders: HAHA_CONFIG env path, else
# <plugin-root>/config.json (PLUGIN_ROOT when set, else script-relative
# ../config.json - this file is also sourced standalone by the test suites,
# where PLUGIN_ROOT is not yet defined). A present section overlays the
# built-in defaults above; per key, so a partial section keeps the remaining
# defaults. Secrets are referenced by env-var NAME only, never values.
dp_config_file() {
    _dpc_file="${HAHA_CONFIG:-}"
    if [ -z "${_dpc_file}" ]; then
        if [ -n "${PLUGIN_ROOT:-}" ]; then
            _dpc_file="${PLUGIN_ROOT}/config.json"
        else
            _dpc_file="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." 2>/dev/null && pwd)/config.json"
        fi
    fi
    if [ -f "${_dpc_file}" ] && jq -e '.decisionProviderConfig' "${_dpc_file}" >/dev/null 2>&1; then
        printf '%s' "${_dpc_file}"
    fi
    unset _dpc_file
}

dp_load_config() {
    _dpl_file="$(dp_config_file)"
    [ -n "${_dpl_file}" ] || return 0
    _dpl_cfg=$(cat "${_dpl_file}" 2>/dev/null)
    [ -n "${_dpl_cfg}" ] || return 0

    _dpl_val=$(printf '%s' "${_dpl_cfg}" | jq -r '.decisionProviderConfig.schemaVersion // empty' 2>/dev/null)
    case "${_dpl_val}" in ''|*[!0-9]*) : ;; *) DP_SCHEMA_VERSION="${_dpl_val}" ;; esac

    _dpl_val=$(printf '%s' "${_dpl_cfg}" | jq -r '.decisionProviderConfig.questions.review.name // empty' 2>/dev/null)
    [ -n "${_dpl_val}" ] && DP_REVIEW_QUESTION="${_dpl_val}"
    _dpl_val=$(printf '%s' "${_dpl_cfg}" | jq -c '.decisionProviderConfig.questions.review.options // empty' 2>/dev/null)
    [ -n "${_dpl_val}" ] && DP_REVIEW_OPTIONS="${_dpl_val}"
    _dpl_val=$(printf '%s' "${_dpl_cfg}" | jq -r '.decisionProviderConfig.questions.monitor.name // empty' 2>/dev/null)
    [ -n "${_dpl_val}" ] && DP_MONITOR_QUESTION="${_dpl_val}"
    _dpl_val=$(printf '%s' "${_dpl_cfg}" | jq -c '.decisionProviderConfig.questions.monitor.options // empty' 2>/dev/null)
    [ -n "${_dpl_val}" ] && DP_MONITOR_OPTIONS="${_dpl_val}"

    _dpl_val=$(printf '%s' "${_dpl_cfg}" | jq -c '.decisionProviderConfig.optionDescriptions // empty' 2>/dev/null)
    [ -n "${_dpl_val}" ] && DP_OPTION_DESCRIPTIONS="${_dpl_val}"

    _dpl_merged=$(printf '%s' "${_dpl_cfg}" | jq -c --argjson cur "${DP_QUESTION_INSTRUCTIONS:-{}}" \
        '($cur) * (.decisionProviderConfig.questionInstructions // {}) | to_entries | map(select(.value | type == "string")) | from_entries' 2>/dev/null)
    if [ -n "${_dpl_merged}" ]; then
        DP_QUESTION_INSTRUCTIONS=()
        while IFS="$(printf '\t')" read -r _dpl_key _dpl_text; do
            [ -n "${_dpl_key}" ] || continue
            DP_QUESTION_INSTRUCTIONS["${_dpl_key}"]="${_dpl_text}"
        done < <(printf '%s' "${_dpl_merged}" | jq -r 'to_entries[] | [.key, .value] | @tsv' 2>/dev/null | tr -d '\r' || true)
    fi

    _dpl_val=$(printf '%s' "${_dpl_cfg}" | jq -r '.decisionProviderConfig.thresholds.shipMinConfidence // empty' 2>/dev/null)
    printf '%s' "${_dpl_val}" | grep -Eq '^[0-9]+(\.[0-9]+)?$' && DP_SHIP_MIN_CONFIDENCE="${_dpl_val}"
    _dpl_val=$(printf '%s' "${_dpl_cfg}" | jq -r '.decisionProviderConfig.thresholds.reviseMinConfidence // empty' 2>/dev/null)
    printf '%s' "${_dpl_val}" | grep -Eq '^[0-9]+(\.[0-9]+)?$' && DP_REVISE_MIN_CONFIDENCE="${_dpl_val}"
    _dpl_val=$(printf '%s' "${_dpl_cfg}" | jq -r '.decisionProviderConfig.thresholds.shipMinMargin // empty' 2>/dev/null)
    printf '%s' "${_dpl_val}" | grep -Eq '^[0-9]+(\.[0-9]+)?$' && DP_SHIP_MIN_MARGIN="${_dpl_val}"
    _dpl_val=$(printf '%s' "${_dpl_cfg}" | jq -r '.decisionProviderConfig.thresholds.reviseMinMargin // empty' 2>/dev/null)
    printf '%s' "${_dpl_val}" | grep -Eq '^[0-9]+(\.[0-9]+)?$' && DP_REVISE_MIN_MARGIN="${_dpl_val}"
    _dpl_val=$(printf '%s' "${_dpl_cfg}" | jq -r '.decisionProviderConfig.thresholds.maxFieldChars // empty' 2>/dev/null)
    case "${_dpl_val}" in ''|*[!0-9]*) : ;; *) DP_MAX_FIELD_CHARS="${_dpl_val}" ;; esac

    _dpl_val=$(printf '%s' "${_dpl_cfg}" | jq -c '.decisionProviderConfig.providerAliases // empty' 2>/dev/null)
    [ -n "${_dpl_val}" ] && DP_PROVIDER_ALIASES="${_dpl_val}"
    _dpl_val=$(printf '%s' "${_dpl_cfg}" | jq -c '.decisionProviderConfig.agentAliases // empty' 2>/dev/null)
    [ -n "${_dpl_val}" ] && DP_AGENT_ALIASES="${_dpl_val}"
    _dpl_val=$(printf '%s' "${_dpl_cfg}" | jq -c '.decisionProviderConfig.defaultProviders // empty' 2>/dev/null)
    [ -n "${_dpl_val}" ] && DP_DEFAULT_PROVIDERS="${_dpl_val}"
    _dpl_val=$(printf '%s' "${_dpl_cfg}" | jq -c '.decisionProviderConfig.multiFamilyAgents // empty' 2>/dev/null)
    [ -n "${_dpl_val}" ] && DP_MULTI_FAMILY_AGENTS="${_dpl_val}"
    _dpl_val=$(printf '%s' "${_dpl_cfg}" | jq -c '.decisionProviderConfig.gooseFamilyProviders // empty' 2>/dev/null)
    [ -n "${_dpl_val}" ] && DP_GOOSE_FAMILY_PROVIDERS="${_dpl_val}"

    _dpl_val=$(printf '%s' "${_dpl_cfg}" | jq -c --argjson cur "${DP_PROVIDER_CONTRACTS}" \
        '($cur) * (.decisionProviderConfig.providers // {})' 2>/dev/null)
    [ -n "${_dpl_val}" ] && DP_PROVIDER_CONTRACTS="${_dpl_val}"
    dp_refresh_supported_providers

    unset _dpl_file _dpl_cfg _dpl_val _dpl_merged _dpl_key _dpl_text
}

# Per-provider contract accessors (keys_unsorted preserves canonical order).
dp_provider_contract() {
    # dp_provider_contract <provider> -> contract JSON object ({} when unknown)
    printf '%s' "${DP_PROVIDER_CONTRACTS}" | jq -c --arg p "${1:-}" '.[$p] // {}' 2>/dev/null || printf '{}'
}

dp_provider_has() {
    # dp_provider_has <provider> -> 0 when the provider is in the contract map
    printf '%s' "${DP_PROVIDER_CONTRACTS}" | jq -e --arg p "${1:-}" 'has($p)' >/dev/null 2>&1
}

dp_provider_field() {
    # dp_provider_field <provider> <field> [default]
    printf '%s' "${DP_PROVIDER_CONTRACTS}" | jq -r --arg p "${1:-}" --arg f "${2:-}" --arg d "${3:-}" '(.[$p][$f] // $d) | tostring' 2>/dev/null || printf '%s' "${3:-}"
}

dp_load_config

dp_option_description() {
    # dp_option_description <option> -> description ("" when unknown)
    printf '%s' "${DP_OPTION_DESCRIPTIONS}" | jq -r --arg k "${1:-}" '.[$k] // ""' 2>/dev/null || printf ''
}

dp_env() {
    _dp_name="$1"
    _dp_default="${2:-}"
    _dp_value="$(printenv "${_dp_name}" 2>/dev/null || true)"
    if [ -z "${_dp_value}" ] && [ "${_dp_name#HAHA_DECISION_}" != "${_dp_name}" ]; then
        # Deprecated mixed-case alias (Haha_DECISION_*) - honoured for one cycle.
        _dp_value="$(printenv "Haha_DECISION_${_dp_name#HAHA_DECISION_}" 2>/dev/null || true)"
    fi
    if [ -n "${_dp_value}" ]; then
        echo "${_dp_value}"
    else
        echo "${_dp_default}"
    fi
}

dp_env_any() {
    # dp_env_any <default> <NAME...> : first non-empty env value wins.
    _dpea_default="${1:-}"; shift
    local _dpea_name
    for _dpea_name in "$@"; do
        _dpea_value=$(dp_env "${_dpea_name}" "")
        if [ -n "${_dpea_value}" ]; then printf '%s' "${_dpea_value}"; return; fi
    done
    printf '%s' "${_dpea_default}"
}

dp_normalize_provider() {
    _dpnp_lower=$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]')
    _dpnp_mapped=$(printf '%s' "${DP_PROVIDER_ALIASES}" | jq -r --arg k "${_dpnp_lower}" '.[$k] // empty' 2>/dev/null)
    if [ -n "${_dpnp_mapped}" ]; then
        printf '%s' "${_dpnp_mapped}"
    else
        printf '%s' "${_dpnp_lower}"
    fi
}

dp_agent_for_config() {
    _dpafc_agent=$(printf '%s' "${1:-null}" | jq -r '.workerAgent // .reviewerAgent // .monitorAgent // .decisionAgent // "goose"')
    _dpafc_mapped=$(printf '%s' "${DP_AGENT_ALIASES}" | jq -r --arg k "${_dpafc_agent}" '.[$k] // empty' 2>/dev/null)
    if [ -n "${_dpafc_mapped}" ]; then
        printf '%s' "${_dpafc_mapped}"
    else
        printf '%s' "${_dpafc_agent}"
    fi
}

dp_default_provider_for_agent() {
    printf '%s' "${DP_DEFAULT_PROVIDERS}" | jq -r --arg k "${1:-}" '.[$k] // empty' 2>/dev/null || printf ''
}

dp_provider_compatible() {
    _dppc_provider=$(dp_normalize_provider "${1}")
    _dppc_agent="${2}"
    _dppc_default=$(dp_default_provider_for_agent "${_dppc_agent}")
    [ -z "${_dppc_default}" ] && return 0
    if printf '%s' "${DP_MULTI_FAMILY_AGENTS}" | jq -e --arg a "${_dppc_agent}" 'index($a) != null' >/dev/null 2>&1; then
        printf '%s' "${DP_GOOSE_FAMILY_PROVIDERS}" | jq -e --arg p "${_dppc_provider}" 'index($p) != null' >/dev/null 2>&1
        return $?
    fi
    [ "${_dppc_provider}" = "${_dppc_default}" ]
}

dp_provider_display_name() {
    _dppdn_name=$(dp_provider_field "$(dp_normalize_provider "${1}")" "displayName" "")
    if [ -n "${_dppdn_name}" ]; then
        printf '%s' "${_dppdn_name}"
    else
        printf '%s' "${1:-}"
    fi
}

dp_sanitize_env_name() {
    printf '%s' "${1:-}" | sed 's/[^A-Za-z0-9_]/_/g'
}

dp_is_true() {
    case "$1" in
        true|TRUE|True|1|yes|YES) return 0 ;;
        *) return 1 ;;
    esac
}

dp_json_get() {
    # dp_json_get <json> <key> [default]
    _dpjg_json="${1:-null}"
    _dpjg_key="$2"
    _dpjg_default="${3:-}"
    _dpjg_val=$(printf '%s' "${_dpjg_json}" | jq -r --arg k "${_dpjg_key}" '.[$k] // empty' 2>/dev/null || true)
    if [ -z "${_dpjg_val}" ]; then
        echo "${_dpjg_default}"
    else
        echo "${_dpjg_val}"
    fi
}

# =============================================================================
# SETTINGS
# =============================================================================
dp_get_settings() {
    # dp_get_settings [config_json]
    _dpgs_cfg="${1:-null}"

    _dpgs_provider=$(dp_json_get "${_dpgs_cfg}" "decisionServiceProvider" "")
    [ -z "${_dpgs_provider}" ] && _dpgs_provider=$(dp_env "HAHA_DECISION_PROVIDER" "")
    _dpgs_provider_alias="${_dpgs_provider}"
    _dpgs_provider=$(dp_normalize_provider "${_dpgs_provider}")
    _dpgs_agent=$(dp_agent_for_config "${_dpgs_cfg}")
    _dpgs_auto=$(dp_env "HAHA_DECISION_AUTO_PROVIDER" "true")
    if [ -z "${_dpgs_provider}" ] && [ "${_dpgs_auto}" != "false" ] && [ "${_dpgs_auto}" != "0" ]; then
        _dpgs_provider=$(dp_default_provider_for_agent "${_dpgs_agent}")
    fi
    _dpgs_compatible="true"
    if [ -n "${_dpgs_provider}" ] && ! dp_provider_compatible "${_dpgs_provider}" "${_dpgs_agent}"; then
        _dpgs_compatible="false"
    fi

    _dpgs_model=$(dp_json_get "${_dpgs_cfg}" "decisionServiceModel" "")
    [ -z "${_dpgs_model}" ] && _dpgs_model=$(dp_env "HAHA_DECISION_MODEL" "")
    if [ -z "${_dpgs_model}" ]; then
        _dpgs_model=$(dp_provider_field "${_dpgs_provider}" "defaultModel" "")
    fi

    _dpgs_ship=$(dp_json_get "${_dpgs_cfg}" "decisionShipMinProbability" "")
    [ -z "${_dpgs_ship}" ] && _dpgs_ship=$(dp_env "HAHA_DECISION_SHIP_MIN_PROBABILITY" "0.95")
    printf '%s' "${_dpgs_ship}" | grep -Eq '^[0-9]+(\.[0-9]+)?$' || _dpgs_ship="0.95"
    printf '%s' "${_dpgs_ship}" | jq -e '. >= 0 and . <= 1' >/dev/null 2>&1 || _dpgs_ship="0.95"

    _dpgs_revise=$(dp_json_get "${_dpgs_cfg}" "decisionReviseMinProbability" "")
    [ -z "${_dpgs_revise}" ] && _dpgs_revise=$(dp_env "HAHA_DECISION_REVISE_MIN_PROBABILITY" "0.80")
    printf '%s' "${_dpgs_revise}" | grep -Eq '^[0-9]+(\.[0-9]+)?$' || _dpgs_revise="0.80"
    printf '%s' "${_dpgs_revise}" | jq -e '. >= 0 and . <= 1' >/dev/null 2>&1 || _dpgs_revise="0.80"

    _dpgs_timeout=$(dp_json_get "${_dpgs_cfg}" "decisionTimeoutSeconds" "")
    [ -z "${_dpgs_timeout}" ] && _dpgs_timeout=$(dp_env "HAHA_DECISION_TIMEOUT_SECONDS" "30")
    printf '%s' "${_dpgs_timeout}" | grep -Eq '^[0-9]+$' || _dpgs_timeout="30"
    [ "${_dpgs_timeout}" -gt 0 ] 2>/dev/null || _dpgs_timeout="30"

    _dpgs_ship_conf=$(dp_env "HAHA_DECISION_SHIP_MIN_CONFIDENCE" "")
    printf '%s' "${_dpgs_ship_conf}" | grep -Eq '^[0-9]+(\.[0-9]+)?$' || _dpgs_ship_conf="${DP_SHIP_MIN_CONFIDENCE}"
    printf '%s' "${_dpgs_ship_conf}" | jq -e '. >= 0 and . <= 1' >/dev/null 2>&1 || _dpgs_ship_conf="${DP_SHIP_MIN_CONFIDENCE}"

    _dpgs_revise_conf=$(dp_env "HAHA_DECISION_REVISE_MIN_CONFIDENCE" "")
    printf '%s' "${_dpgs_revise_conf}" | grep -Eq '^[0-9]+(\.[0-9]+)?$' || _dpgs_revise_conf="${DP_REVISE_MIN_CONFIDENCE}"
    printf '%s' "${_dpgs_revise_conf}" | jq -e '. >= 0 and . <= 1' >/dev/null 2>&1 || _dpgs_revise_conf="${DP_REVISE_MIN_CONFIDENCE}"

    _dpgs_ship_margin=$(dp_env "HAHA_DECISION_SHIP_MIN_MARGIN" "")
    printf '%s' "${_dpgs_ship_margin}" | grep -Eq '^[0-9]+(\.[0-9]+)?$' || _dpgs_ship_margin="${DP_SHIP_MIN_MARGIN}"
    printf '%s' "${_dpgs_ship_margin}" | jq -e '. >= 0 and . <= 1' >/dev/null 2>&1 || _dpgs_ship_margin="${DP_SHIP_MIN_MARGIN}"

    _dpgs_revise_margin=$(dp_env "HAHA_DECISION_REVISE_MIN_MARGIN" "")
    printf '%s' "${_dpgs_revise_margin}" | grep -Eq '^[0-9]+(\.[0-9]+)?$' || _dpgs_revise_margin="${DP_REVISE_MIN_MARGIN}"
    printf '%s' "${_dpgs_revise_margin}" | jq -e '. >= 0 and . <= 1' >/dev/null 2>&1 || _dpgs_revise_margin="${DP_REVISE_MIN_MARGIN}"

    _dpgs_monitor_min=$(dp_env "HAHA_DECISION_MONITOR_MIN_PROBABILITY" "")
    printf '%s' "${_dpgs_monitor_min}" | grep -Eq '^[0-9]+(\.[0-9]+)?$' || _dpgs_monitor_min="${_dpgs_revise}"

    _dpgs_monitor_conf=$(dp_env "HAHA_DECISION_MONITOR_MIN_CONFIDENCE" "")
    printf '%s' "${_dpgs_monitor_conf}" | grep -Eq '^[0-9]+(\.[0-9]+)?$' || _dpgs_monitor_conf="${_dpgs_revise_conf}"

    _dpgs_monitor_margin=$(dp_env "HAHA_DECISION_MONITOR_MIN_MARGIN" "")
    printf '%s' "${_dpgs_monitor_margin}" | grep -Eq '^[0-9]+(\.[0-9]+)?$' || _dpgs_monitor_margin="${_dpgs_revise_margin}"

    _dpgs_transport=$(dp_env "HAHA_DECISION_TRANSPORT" "auto")
    _dpgs_transport=$(printf '%s' "${_dpgs_transport}" | tr '[:upper:]' '[:lower:]')
    case "${_dpgs_transport}" in
        auto|rest|cli) ;;
        *) _dpgs_transport="auto" ;;
    esac

    _dpgs_supported="false"
    jq -ne --argjson p "${DP_SUPPORTED_PROVIDERS}" --arg v "${_dpgs_provider}" '$p | index($v) != null' >/dev/null 2>&1 && _dpgs_supported="true"
    _dpgs_fallback_reason=""
    if [ "${_dpgs_supported}" != "true" ] && [ -n "${_dpgs_provider}" ]; then
        _dpgs_fallback_reason="unsupported decision provider: ${_dpgs_provider}"
    elif [ "${_dpgs_compatible}" != "true" ]; then
        _dpgs_fallback_reason="decision provider ${_dpgs_provider} is not the matrix default for agent ${_dpgs_agent}"
    fi

    jq -nc \
        --arg provider "${_dpgs_provider}" \
        --arg model "${_dpgs_model}" \
        --argjson shipMinProbability "${_dpgs_ship}" \
        --argjson reviseMinProbability "${_dpgs_revise}" \
        --argjson shipMinConfidence "${_dpgs_ship_conf}" \
        --argjson reviseMinConfidence "${_dpgs_revise_conf}" \
        --argjson shipMinMargin "${_dpgs_ship_margin}" \
        --argjson reviseMinMargin "${_dpgs_revise_margin}" \
        --argjson monitorMinProbability "${_dpgs_monitor_min}" \
        --argjson monitorMinConfidence "${_dpgs_monitor_conf}" \
        --argjson monitorMinMargin "${_dpgs_monitor_margin}" \
        --argjson timeoutSeconds "${_dpgs_timeout}" \
        --arg transport "${_dpgs_transport}" \
        --arg displayName "$(dp_provider_display_name "${_dpgs_provider}")" \
        --arg fallbackReason "${_dpgs_fallback_reason}" \
        --arg agent "${_dpgs_agent}" \
        --arg alias "${_dpgs_provider_alias}" \
        --argjson compatible "${_dpgs_compatible}" \
        --argjson supported "${_dpgs_supported}" \
        '{
            provider: $provider,
            normalizedProvider: $provider,
            alias: $alias,
            model: $model,
            shipMinProbability: $shipMinProbability,
            reviseMinProbability: $reviseMinProbability,
            shipMinConfidence: $shipMinConfidence,
            reviseMinConfidence: $reviseMinConfidence,
            shipMinMargin: $shipMinMargin,
            reviseMinMargin: $reviseMinMargin,
            monitorMinProbability: $monitorMinProbability,
            monitorMinConfidence: $monitorMinConfidence,
            monitorMinMargin: $monitorMinMargin,
            timeoutSeconds: $timeoutSeconds,
            transport: $transport,
            displayName: $displayName,
            fallbackReason: $fallbackReason,
            agent: $agent,
            compatible: $compatible,
            supported: $supported
        }'
}

# =============================================================================
# BASE URL HANDLING (OPENAI_BASE_URL rules)
# =============================================================================
dp_resolve_base_url() {
    # dp_resolve_base_url <provider>
    # Driven by the provider contract "baseUrl":
    #   plain env (+default) / env chain / hostPort mode (explicit URL env,
    #   else host:port with loopback/remote schemes).
    _dpbu_contract=$(dp_provider_contract "${1:-}")
    _dpbu_spec=$(printf '%s' "${_dpbu_contract}" | jq -c '.baseUrl // {}' 2>/dev/null)
    _dpbu_mode=$(printf '%s' "${_dpbu_spec}" | jq -r '.mode // ""' 2>/dev/null)
    if [ "${_dpbu_mode}" = "hostPort" ]; then
        _dpbu_url=""
        _dpbu_env_name=$(printf '%s' "${_dpbu_spec}" | jq -r '.env // "" | if type == "array" then .[0] // "" else . end' 2>/dev/null)
        [ -n "${_dpbu_env_name}" ] && _dpbu_url=$(dp_env "${_dpbu_env_name}" "")
        if [ -z "${_dpbu_url}" ]; then
            _dpbu_host_env=$(printf '%s' "${_dpbu_spec}" | jq -r '.hostEnv // ""' 2>/dev/null)
            _dpbu_host_default=$(printf '%s' "${_dpbu_spec}" | jq -r '.hostDefault // "localhost"' 2>/dev/null)
            _dpbu_port_env=$(printf '%s' "${_dpbu_spec}" | jq -r '.portEnv // ""' 2>/dev/null)
            _dpbu_port_default=$(printf '%s' "${_dpbu_spec}" | jq -r '.portDefault // "8080"' 2>/dev/null)
            _dpbu_local_scheme=$(printf '%s' "${_dpbu_spec}" | jq -r '.loopbackScheme // "http"' 2>/dev/null)
            _dpbu_remote_scheme=$(printf '%s' "${_dpbu_spec}" | jq -r '.remoteScheme // "https"' 2>/dev/null)
            _dpbu_host=$(dp_env "${_dpbu_host_env}" "${_dpbu_host_default}")
            _dpbu_port=$(dp_env "${_dpbu_port_env}" "${_dpbu_port_default}")
            case "${_dpbu_host}" in
                http://*|https://*) _dpbu_url="${_dpbu_host}:${_dpbu_port}" ;;
                localhost|127.*|\[::1\]) _dpbu_url="${_dpbu_local_scheme}://${_dpbu_host}:${_dpbu_port}" ;;
                *) _dpbu_url="${_dpbu_remote_scheme}://${_dpbu_host}:${_dpbu_port}" ;;
            esac
        fi
    else
        _dpbu_env_json=$(printf '%s' "${_dpbu_spec}" | jq -c '.env // ""' 2>/dev/null)
        _dpbu_default=$(printf '%s' "${_dpbu_spec}" | jq -r '.default // ""' 2>/dev/null)
        case "${_dpbu_env_json}" in
            '['*) _dpbu_url=$(printf '%s' "${_dpbu_env_json}" | jq -r '[.[] | (env[tostring] // "") | select(. != "")] | first // ""' 2>/dev/null); [ -n "${_dpbu_url}" ] || _dpbu_url="${_dpbu_default}" ;;
            '""') _dpbu_url="${_dpbu_default}" ;;
            *) _dpbu_env_name=$(printf '%s' "${_dpbu_env_json}" | jq -r '.' 2>/dev/null); _dpbu_url=$(dp_env "${_dpbu_env_name}" "${_dpbu_default}") ;;
        esac
    fi
    printf '%s' "${_dpbu_url}" | sed 's:/*$::'
}

dp_test_base_url() {
    # dp_test_base_url <url>
    _dptbu_url="$1"
    [ -z "${_dptbu_url}" ] && return 1
    case "${_dptbu_url}" in
        https://*) return 0 ;;
        http://api.individual.githubcopilot.com|http://api.individual.githubcopilot.com:*) return 0 ;;
        http://localhost:*|http://localhost) return 0 ;;
        http://127.*)
            _dptbu_host="${_dptbu_url#http://}"
            _dptbu_host="${_dptbu_host%%:*}"
            _dptbu_host="${_dptbu_host%%/*}"
            printf '%s' "${_dptbu_host}" | grep -Eq '^127\.[0-9]+\.[0-9]+\.[0-9]+$' && return 0
            return 1
            ;;
        http://[::1]:*|http://[::1]) return 0 ;;
        http://*)
            # Private-network HTTP is an explicit opt-in:
            # HAHA_DECISION_ALLOW_PRIVATE_HTTP=true plus an RFC1918/link-local
            # IPv4 host. Public plaintext stays blocked.
            dp_is_true "$(dp_env "HAHA_DECISION_ALLOW_PRIVATE_HTTP" "")" || return 1
            _dptbu_host="${_dptbu_url#http://}"
            _dptbu_host="${_dptbu_host%%:*}"
            _dptbu_host="${_dptbu_host%%/*}"
            printf '%s' "${_dptbu_host}" | grep -Eq '^(10\.|192\.168\.|169\.254\.|172\.(1[6-9]|2[0-9]|3[01])\.)' || return 1
            _dptbu_rest="${_dptbu_host#*.}"
            [ "${_dptbu_host}" = "${_dptbu_rest}" ] && return 1
            case "${_dptbu_rest}" in *[!0-9.]*) return 1 ;; esac
            dot_count=$(printf '%s' "${_dptbu_host}" | tr -cd '.' | wc -c)
            [ "${dot_count}" -eq 3 ] || return 1
            printf '%s' "${_dptbu_host}" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' && return 0
            return 1
            ;;
        *) return 1 ;;
    esac
}

dp_request_uri() {
    # dp_request_uri <provider> <question> <base_url>
    _dpru_path=$(dp_provider_field "${1:-}" "path" "")
    if [ -n "${_dpru_path}" ]; then
        printf '%s%s' "${3:-}" "${_dpru_path}"
    fi
}

# =============================================================================
# EVIDENCE ENVELOPE
# =============================================================================
dp_new_evidence() {
    # dp_new_evidence <task> <work> <summary> <feedback> <guidelines> <tests> <stage> <iteration> <hints_json> [truncated]
    _dpne_task="${1:-}"
    _dpne_work="${2:-}"
    _dpne_summary="${3:-}"
    _dpne_feedback="${4:-}"
    _dpne_guidelines="${5:-}"
    _dpne_tests="${6:-}"
    _dpne_stage="${7:-review}"
    _dpne_iteration="${8:-1}"
    _dpne_hints="${9:-[]}"
    _dpne_truncated="${10:-false}"

    _dpne_question="${DP_REVIEW_QUESTION}"
    [ "${_dpne_stage}" = "monitor" ] && _dpne_question="${DP_MONITOR_QUESTION}"

    _dpne_truncated="false"
    for _dpne_field in "${_dpne_task}" "${_dpne_work}" "${_dpne_summary}" "${_dpne_feedback}" "${_dpne_guidelines}" "${_dpne_tests}"; do
        if [ "${#_dpne_field}" -gt "${DP_MAX_FIELD_CHARS}" ]; then
            _dpne_truncated="true"
        fi
    done
    [ "${_dpne_truncated}" = "true" ] || _dpne_truncated="${10:-false}"

    jq -nc \
        --arg question "${_dpne_question}" \
        --arg stage "${_dpne_stage}" \
        --argjson iteration "${_dpne_iteration}" \
        --arg task "${_dpne_task:0:${DP_MAX_FIELD_CHARS}}" \
        --arg work "${_dpne_work:0:${DP_MAX_FIELD_CHARS}}" \
        --arg summary "${_dpne_summary:0:${DP_MAX_FIELD_CHARS}}" \
        --arg feedback "${_dpne_feedback:0:${DP_MAX_FIELD_CHARS}}" \
        --arg guidelines "${_dpne_guidelines:0:${DP_MAX_FIELD_CHARS}}" \
        --arg tests "${_dpne_tests:0:${DP_MAX_FIELD_CHARS}}" \
        --argjson hints "${_dpne_hints}" \
        --argjson truncated "${_dpne_truncated}" \
        '{
            question: $question,
            stage: $stage,
            iteration: $iteration,
            task: $task,
            acceptanceCriteria: $task,
            guidelines: $guidelines,
            work: $work,
            summary: $summary,
            previousUnresolvedFeedback: $feedback,
            reportedTests: {
                note: "REPORTED by the worker; NOT independently verified",
                content: $tests
            },
            hints: $hints,
            truncated: $truncated
        }'
}

dp_evidence_text() {
    printf '%s' "${1:-null}" | jq -c '.' 2>/dev/null || echo '{}'
}

# =============================================================================
# REQUEST BUILDING
# =============================================================================
dp_request_body() {
    # dp_request_body <provider> <model> <question> <options_json> <evidence_json>
    _dprb_provider="$1"
    _dprb_model="$2"
    _dprb_question="$3"
    _dprb_options="$4"
    _dprb_evidence_text=$(dp_evidence_text "${5:-null}")

    case "$(dp_provider_field "${_dprb_provider}" "contract" "")" in
        decisions)
            jq -nc \
                --arg model "${_dprb_model}" \
                --arg input "${_dprb_evidence_text}" \
                --arg question "${_dprb_question}" \
                --argjson options "${_dprb_options}" \
                --argjson descriptions "${DP_OPTION_DESCRIPTIONS}" \
                '{
                    model: $model,
                    input: $input,
                    questions: [
                        {
                            name: $question,
                            type: "choice",
                            choices: [ $options[] | { value: ., description: ($descriptions[.] // "") } ]
                        }
                    ]
                }'
            ;;
        systemone)
            jq -nc \
                --arg model "${_dprb_model}" \
                --arg input "${_dprb_evidence_text}" \
                --arg question "${_dprb_question}" \
                --argjson options "${_dprb_options}" \
                --argjson descriptions "${DP_OPTION_DESCRIPTIONS}" \
                '{
                    model: $model,
                    state: $input,
                    questions: {
                        ($question): {
                            type: "choice",
                            criteria: ( $options | map({ key: ., value: ($descriptions[.] // "") }) | from_entries )
                        }
                    }
                }'
            ;;
        systemone-instructions)
            # Live contract: these decision servers additionally require a
            # per-question "instructions" string (the question text).
            _dprb_instructions="${DP_QUESTION_INSTRUCTIONS[${_dprb_question}]:-}"
            if [ -z "${_dprb_instructions}" ]; then
                _dprb_instructions="Answer the question \"$(printf '%s' "${_dprb_question}" | tr '_' ' ')\" by choosing exactly one of: $(printf '%s' "${_dprb_options}" | jq -r 'join(", ")')."
            fi
            jq -nc \
                --arg model "${_dprb_model}" \
                --arg input "${_dprb_evidence_text}" \
                --arg question "${_dprb_question}" \
                --arg instructions "${_dprb_instructions}" \
                --argjson options "${_dprb_options}" \
                --argjson descriptions "${DP_OPTION_DESCRIPTIONS}" \
                '{
                    model: $model,
                    state: $input,
                    questions: {
                        ($question): {
                            type: "choice",
                            instructions: $instructions,
                            criteria: ( $options | map({ key: ., value: ($descriptions[.] // "") }) | from_entries )
                        }
                    }
                }'
            ;;
        *) echo "" ;;
    esac
}

dp_request_headers() {
    # dp_request_headers <provider> -> prints "Name: Value" lines
    # Driven by the provider contract "auth" spec:
    #   single: {header, prefix, env:[...]}             first non-empty env wins
    #   apiKeyOrToken: {keyHeader, keyPrefix, keyEnv, tokenHeader, tokenPrefix, tokenEnv}
    _dprh_auth=$(dp_provider_contract "${1:-}" | jq -c '.auth // {}' 2>/dev/null)
    _dprh_mode=$(printf '%s' "${_dprh_auth}" | jq -r '.mode // ""' 2>/dev/null)
    if [ "${_dprh_mode}" = "apiKeyOrToken" ]; then
        _dprh_key_header=$(printf '%s' "${_dprh_auth}" | jq -r '.keyHeader // ""' 2>/dev/null)
        _dprh_key_prefix=$(printf '%s' "${_dprh_auth}" | jq -r '.keyPrefix // ""' 2>/dev/null)
        _dprh_token_header=$(printf '%s' "${_dprh_auth}" | jq -r '.tokenHeader // ""' 2>/dev/null)
        _dprh_token_prefix=$(printf '%s' "${_dprh_auth}" | jq -r '.tokenPrefix // ""' 2>/dev/null)
        _dprh_key=$(printf '%s' "${_dprh_auth}" | jq -r '[.keyEnv[]? | (env[tostring] // "") | select(. != "")] | first // ""' 2>/dev/null)
        _dprh_token=$(printf '%s' "${_dprh_auth}" | jq -r '[.tokenEnv[]? | (env[tostring] // "") | select(. != "")] | first // ""' 2>/dev/null)
        if [ -n "${_dprh_key}" ] && [ -n "${_dprh_key_header}" ]; then
            echo "${_dprh_key_header}: ${_dprh_key_prefix}${_dprh_key}"
        elif [ -n "${_dprh_token}" ] && [ -n "${_dprh_token_header}" ]; then
            echo "${_dprh_token_header}: ${_dprh_token_prefix}${_dprh_token}"
        fi
    else
        _dprh_header=$(printf '%s' "${_dprh_auth}" | jq -r '.header // ""' 2>/dev/null)
        _dprh_prefix=$(printf '%s' "${_dprh_auth}" | jq -r '.prefix // ""' 2>/dev/null)
        _dprh_key=$(printf '%s' "${_dprh_auth}" | jq -r '[.env[]? | (env[tostring] // "") | select(. != "")] | first // ""' 2>/dev/null)
        if [ -n "${_dprh_key}" ] && [ -n "${_dprh_header}" ]; then
            echo "${_dprh_header}: ${_dprh_prefix}${_dprh_key}"
        fi
    fi
    return 0
}

# =============================================================================
# TRANSPORT
# =============================================================================
DP_SDR_CODE=0
DP_SDR_BODY=""
DP_SDR_RETRY_AFTER=""
DP_SDR_ERROR=""

dp_http_request() {
    # dp_http_request <url> <headers_file> <body_file> <out_file> <timeout>
    _dphttp_url="$1"
    _dphttp_headers_file="$2"
    _dphttp_body_file="$3"
    _dphttp_out_file="$4"
    _dphttp_timeout="${5:-30}"

    : > "${_dphttp_headers_file}"
    DP_SDR_CODE=0
    DP_SDR_BODY=""
    DP_SDR_RETRY_AFTER=""
    DP_SDR_ERROR=""

    _dphttp_args=()
    while IFS= read -r _dphttp_header; do
        [ -z "${_dphttp_header}" ] && continue
        _dphttp_args+=(-H "${_dphttp_header}")
    done < "${_dphttp_headers_file}"

    # No -L: redirects are never followed, so authorization is never forwarded
    # across a cross-origin redirect.
    _dphttp_code=$(curl -sS -o "${_dphttp_out_file}" -D "${_dphttp_headers_file}.resp" -w '%{http_code}' \
        --max-time "${_dphttp_timeout}" -X POST "${_dphttp_url}" \
        "${_dphttp_args[@]+"${_dphttp_args[@]}"}" \
        -H 'Content-Type: application/json' \
        --data-binary "@${_dphttp_body_file}" 2>/dev/null) || {
        _dphttp_code="0"
        DP_SDR_ERROR="network request failed"
    }

    DP_SDR_CODE="${_dphttp_code:-0}"
    if [ -f "${_dphttp_out_file}" ]; then
        DP_SDR_BODY=$(cat "${_dphttp_out_file}")
    fi
    if [ -f "${_dphttp_headers_file}.resp" ]; then
        DP_SDR_RETRY_AFTER=$(grep -i '^retry-after:' "${_dphttp_headers_file}.resp" 2>/dev/null | head -1 | sed 's/^[Rr]etry-[Aa]fter:[[:space:]]*//' | tr -d '\r' || true)
    fi
    return 0
}

dp_cli_request() {
    # dp_cli_request <request_file> <base_url>
    _dpcli_file="$1"
    _dpcli_base="$2"
    DP_SDR_CODE=0
    DP_SDR_BODY=""
    DP_SDR_RETRY_AFTER=""
    DP_SDR_ERROR=""
    if ! command -v openai >/dev/null 2>&1; then
        DP_SDR_ERROR="openai CLI not found"
        return 1
    fi
    _dpcli_out=$(OPENAI_UNTRUSTED_STDIN=true OPENAI_BASE_URL="${_dpcli_base}" \
        openai --format json decisions create < "${_dpcli_file}" 2>&1) || {
        DP_SDR_ERROR="openai CLI request failed"
        return 1
    }
    DP_SDR_CODE=200
    DP_SDR_BODY="${_dpcli_out}"
    return 0
}

dp_retryable_code() {
    # dp_retryable_code <status_code> <error_message>
    # Network errors (status 0 with an error message), HTTP 408, HTTP 429 and
    # retryable 5xx are retried once. Authentication, authorization, validation
    # and schema errors are never retried.
    case "${1:-0}" in
        408|429) return 0 ;;
        5??) return 0 ;;
        0) [ -n "${2:-}" ] && return 0 ;;
    esac
    return 1
}

dp_retry_delay() {
    # dp_retry_delay <retry_after>
    if [ -n "${1:-}" ] && printf '%s' "${1}" | grep -Eq '^[0-9]+$'; then
        printf '%s' "${1}"
    else
        printf '1'
    fi
}

dp_transport() {
    # dp_transport <provider> <uri> <headers_file> <body_file> <out_file> <timeout> <transport> <base_url> <request_file>
    # Echoes a JSON summary: {"attempts":N,"statusCode":C,"body":"...","retryAfter":"..."}.
    # The summary is returned on stdout because callers capture it with a command
    # substitution, which runs in a subshell: the DP_SDR_* globals set here could
    # never travel back to the caller otherwise.
    _dpt_provider="$1"
    _dpt_uri="$2"
    _dpt_headers_file="$3"
    _dpt_body_file="$4"
    _dpt_out_file="$5"
    _dpt_timeout="${6:-30}"
    _dpt_transport="${7:-auto}"
    _dpt_base_url="${8:-}"
    _dpt_request_file="${9:-}"

    _dpt_used_cli="false"
    if [ "${_dpt_provider}" = "openai" ] && [ "${_dpt_transport}" != "rest" ] && [ -n "${_dpt_request_file}" ]; then
        if [ "${_dpt_transport}" = "cli" ] || command -v openai >/dev/null 2>&1; then
            if dp_cli_request "${_dpt_request_file}" "${_dpt_base_url}"; then
                _dpt_used_cli="true"
            fi
        fi
    fi

    if [ "${_dpt_used_cli}" != "true" ]; then
        dp_http_request "${_dpt_uri}" "${_dpt_headers_file}" "${_dpt_body_file}" "${_dpt_out_file}" "${_dpt_timeout}"
    fi

    _dpt_attempts=1
    while true; do
        _dpt_retryable="false"
        if dp_retryable_code "${DP_SDR_CODE:-0}" "${DP_SDR_ERROR:-}"; then
            _dpt_retryable="true"
        fi
        [ "${_dpt_retryable}" != "true" ] && break
        [ "${_dpt_attempts}" -gt 1 ] && break

        _dpt_delay=$(dp_retry_delay "${DP_SDR_RETRY_AFTER:-}")
        sleep "${_dpt_delay}"
        _dpt_attempts=2

        if [ "${_dpt_used_cli}" = "true" ]; then
            dp_cli_request "${_dpt_request_file}" "${_dpt_base_url}" || true
        else
            dp_http_request "${_dpt_uri}" "${_dpt_headers_file}" "${_dpt_body_file}" "${_dpt_out_file}" "${_dpt_timeout}"
        fi
    done

    jq -nc --argjson attempts "${_dpt_attempts}" --arg code "${DP_SDR_CODE:-0}" \
        --arg body "${DP_SDR_BODY:-}" --arg retryAfter "${DP_SDR_RETRY_AFTER:-}" \
        --arg error "${DP_SDR_ERROR:-}" \
        '{attempts:$attempts,
          statusCode:(($code | tonumber?) // 0),
          body:$body,
          error:(if $error == "" then null else $error end),
          retryAfter:(if $retryAfter == "" then null else $retryAfter end)}'
}

# =============================================================================
# NORMALIZATION
# =============================================================================
dp_answer_entry() {
    # dp_answer_entry <response_json> <question>
    _dpae_response="${1:-null}"
    _dpae_question="$2"
    [ -z "${_dpae_response}" ] && { echo ""; return; }
    printf '%s' "${_dpae_response}" | jq -c --arg q "${_dpae_question}" '
        if (type != "object") then empty
        elif (.answers | type) == "object" then (.answers[$q] // (if (.answers | length) == 1 then (.answers | to_entries | .[0].value) else empty end))
        elif (.answers | type) == "array" then
            (([.answers[] | select((.name // "") == $q)] | .[0]) // (if (.answers | length) == 1 then .answers[0] else empty end))
        else empty end' 2>/dev/null || echo ""
}

dp_selected_option() {
    # dp_selected_option <answer_json> <options_json>
    _dpso_answer="${1:-null}"
    _dpso_options="${2:-[]}"
    [ -z "${_dpso_answer}" ] && { echo ""; return; }
    for _dpso_field in value selected answer choice option id name label; do
        _dpso_candidate=$(printf '%s' "${_dpso_answer}" | jq -r --arg f "${_dpso_field}" \
            '.[$f] // empty | if type == "string" then . else empty end' 2>/dev/null || true)
        [ -z "${_dpso_candidate}" ] && continue
        if printf '%s' "${_dpso_options}" | jq -e --arg c "${_dpso_candidate}" 'index($c) != null' >/dev/null 2>&1; then
            echo "${_dpso_candidate}"
            return
        fi
    done
    echo ""
}

dp_probabilities() {
    # dp_probabilities <answer_json> <response_json> <options_json>
    # Probabilities are always keyed BY OPTION ID, never by request position.
    _dpp_answer="${1:-null}"
    _dpp_response="${2:-null}"
    _dpp_options="${3:-[]}"
    jq -nc --argjson opts "${_dpp_options}" --argjson ans "${_dpp_answer}" --argjson resp "${_dpp_response}" '
        (
            [ (if ($ans | type) == "object" then ($ans.probabilities // empty) else empty end),
              (if ($resp | type) == "object" then ($resp.probabilities // empty) else empty end) ]
            | map(if type == "object" then . else {} end)
            | add // {}
        ) as $dicts
        | (
            [ (if ($ans | type) == "object" then ($ans.choices // empty) else empty end),
              (if ($ans | type) == "object" then ($ans.options // empty) else empty end) ]
            | map(if type == "array" then . else [] end)
            | add // []
            | map(
                ( .value // .id // .name ) as $k
                | ( .probability // .confidence // .score ) as $p
                | if ($k | type) == "string" and ($p | type) == "number"
                  then { ($k): $p } else {} end
              )
            | add // {}
        ) as $list
        | ($dicts + $list) as $all
        | reduce $opts[] as $o ({}; .[$o] = ($all[$o] | if type == "number" then . else null end))
    ' 2>/dev/null || echo '{}'
}

dp_normalize() {
    # dp_normalize <provider> <model> <question> <options_json> <response_json> [fallback_reason] [status]
    _dpn_provider="$1"
    _dpn_model="$2"
    _dpn_question="$3"
    _dpn_options="$4"
    _dpn_response="${5:-null}"
    _dpn_fallback="${6:-}"
    _dpn_status="${7:-answered}"

    _dpn_refusal=$(printf '%s' "${_dpn_response}" | jq -r 'if type=="object" then (.refusal // "") else "" end' 2>/dev/null || echo "")
    if [ -n "${_dpn_refusal}" ]; then
        jq -nc --argjson sv "${DP_SCHEMA_VERSION}" --arg p "${_dpn_provider}" --arg m "${_dpn_model}" \
            --arg q "${_dpn_question}" --arg reason "decision provider refused to answer" \
            '{schemaVersion:$sv,provider:$p,model:$m,status:"refused",question:$q,selected:null,decision:null,
              selectedProbability:null,confidence:null,probabilities:{},fallbackReason:$reason}'
        return
    fi

    _dpn_entry=$(dp_answer_entry "${_dpn_response}" "${_dpn_question}")
    if [ -z "${_dpn_entry}" ]; then
        [ -z "${_dpn_fallback}" ] && _dpn_fallback="decision provider returned no answer for the question"
        jq -nc --argjson sv "${DP_SCHEMA_VERSION}" --arg p "${_dpn_provider}" --arg m "${_dpn_model}" \
            --arg q "${_dpn_question}" --arg status "abstained" --arg reason "${_dpn_fallback}" \
            '{schemaVersion:$sv,provider:$p,model:$m,status:$status,question:$q,selected:null,decision:null,
              selectedProbability:null,confidence:null,probabilities:{},fallbackReason:$reason}'
        return
    fi

    _dpn_type=$(printf '%s' "${_dpn_entry}" | jq -r '.type // ""' 2>/dev/null || echo "")
    if printf '%s' "${_dpn_type}" | grep -qi 'refusal'; then
        jq -nc --argjson sv "${DP_SCHEMA_VERSION}" --arg p "${_dpn_provider}" --arg m "${_dpn_model}" \
            --arg q "${_dpn_question}" \
            '{schemaVersion:$sv,provider:$p,model:$m,status:"refused",question:$q,selected:null,decision:null,
              selectedProbability:null,confidence:null,probabilities:{},fallbackReason:"decision provider refused to answer"}'
        return
    fi
    if [ -n "${_dpn_type}" ] && ! printf '%s' "${_dpn_type}" | grep -Eqi 'choice|answer'; then
        [ -z "${_dpn_fallback}" ] && _dpn_fallback="unsupported answer type '${_dpn_type}'"
        jq -nc --argjson sv "${DP_SCHEMA_VERSION}" --arg p "${_dpn_provider}" --arg m "${_dpn_model}" \
            --arg q "${_dpn_question}" --arg reason "${_dpn_fallback}" \
            '{schemaVersion:$sv,provider:$p,model:$m,status:"abstained",question:$q,selected:null,decision:null,
              selectedProbability:null,confidence:null,probabilities:{},fallbackReason:$reason}'
        return
    fi

    _dpn_selected=$(dp_selected_option "${_dpn_entry}" "${_dpn_options}")
    if [ -z "${_dpn_selected}" ]; then
        [ -z "${_dpn_fallback}" ] && _dpn_fallback="decision provider returned an unknown option name"
        jq -nc --argjson sv "${DP_SCHEMA_VERSION}" --arg p "${_dpn_provider}" --arg m "${_dpn_model}" \
            --arg q "${_dpn_question}" --arg reason "${_dpn_fallback}" \
            '{schemaVersion:$sv,provider:$p,model:$m,status:"abstained",question:$q,selected:null,decision:null,
              selectedProbability:null,confidence:null,probabilities:{},fallbackReason:$reason}'
        return
    fi

    _dpn_probs=$(dp_probabilities "${_dpn_entry}" "${_dpn_response}" "${_dpn_options}")
    _dpn_selected_prob=$(printf '%s' "${_dpn_entry}" | jq -r '.probability // empty' 2>/dev/null || echo "")
    if ! printf '%s' "${_dpn_selected_prob}" | grep -Eq '^[0-9]+(\.[0-9]+)?$'; then
        _dpn_selected_prob=$(printf '%s' "${_dpn_probs}" | jq -r --arg s "${_dpn_selected}" '.[$s] // empty' 2>/dev/null || echo "")
    fi
    if ! printf '%s' "${_dpn_selected_prob}" | grep -Eq '^[0-9]+(\.[0-9]+)?$'; then
        _dpn_selected_prob="null"
    fi

    _dpn_conf=$(printf '%s' "${_dpn_entry}" | jq -r '.confidence // empty' 2>/dev/null || echo "")
    if ! printf '%s' "${_dpn_conf}" | grep -Eq '^[0-9]+(\.[0-9]+)?$'; then
        _dpn_conf=$(printf '%s' "${_dpn_response}" | jq -r 'if type=="object" then (.confidence // empty) else empty end' 2>/dev/null || echo "")
    fi
    if ! printf '%s' "${_dpn_conf}" | grep -Eq '^[0-9]+(\.[0-9]+)?$'; then
        _dpn_conf="null"
    fi

    _dpn_decision="null"
    if [ "${_dpn_question}" = "${DP_REVIEW_QUESTION}" ]; then
        if [ "${_dpn_selected}" = "ship" ]; then _dpn_decision="SHIP"; fi
        if [ "${_dpn_selected}" = "revise" ]; then _dpn_decision="REVISE"; fi
    fi

    # Optional extensions to schemaVersion 1 (only populated when supplied).
    _dpn_hints=$(printf '%s' "${_dpn_response}" | jq -c '
        [ (.hints // empty)
          | if type == "array" then .
            elif type == "string" then [.]
            else [] end
          | .[]
          | if type == "string" then .
            elif type == "object" then (.text // .hint // empty)
            else empty end
        ]' 2>/dev/null || echo '[]')
    [ -z "${_dpn_hints}" ] && _dpn_hints="[]"

    _dpn_reason=$(printf '%s' "${_dpn_entry}" | jq -r '.reason // .rationale // empty' 2>/dev/null || echo "")
    if [ -z "${_dpn_reason}" ]; then
        _dpn_reason=$(printf '%s' "${_dpn_response}" | jq -r 'if type=="object" then (.reason // "") else "" end' 2>/dev/null || echo "")
    fi

    jq -nc \
        --argjson sv "${DP_SCHEMA_VERSION}" \
        --arg p "${_dpn_provider}" \
        --arg m "${_dpn_model}" \
        --arg q "${_dpn_question}" \
        --arg selected "${_dpn_selected}" \
        --arg decision "${_dpn_decision}" \
        --argjson selectedProbability "${_dpn_selected_prob}" \
        --argjson confidence "${_dpn_conf}" \
        --argjson probs "${_dpn_probs}" \
        --arg reason "${_dpn_fallback}" \
        --argjson hints "${_dpn_hints}" \
        --arg providerReason "${_dpn_reason}" \
        '{
            schemaVersion: $sv,
            provider: $p,
            model: $m,
            status: "answered",
            question: $q,
            selected: $selected,
            decision: (if $decision == "" or $decision == "null" then null else $decision end),
            selectedProbability: $selectedProbability,
            confidence: $confidence,
            probabilities: $probs,
            fallbackReason: (if $reason == "" then null else $reason end),
            hints: $hints,
            reason: (if $providerReason == "" then null else $providerReason end)
        }'
}

# =============================================================================
# THRESHOLD GATE
# =============================================================================
dp_thresholds() {
    # dp_thresholds <normalized_json> <settings_json>
    _dpt_norm="${1:-null}"
    _dpt_settings="${2:-null}"

    jq -nc --argjson n "${_dpt_norm}" --argjson s "${_dpt_settings}" '
        def reason($r): {accepted: false, decision: null, reason: $r};
        if ($n | type) != "object" then reason("no normalized decision result")
        elif $n.status != "answered" then reason("decision provider status \($n.status)")
        elif (($n.selected // "") == "") then reason("no selected option")
        elif $n.selected == "insufficient_evidence" then reason("insufficient_evidence always abstains")
        elif (($n.selectedProbability | type) != "number") then reason("no probability for the selected option")
        else
            ($n.selectedProbability) as $p
            | ([ (($n.probabilities // {}) | to_entries[]) | select(.key != $n.selected) | .value | select(type == "number") ] | max // 0) as $next
            | ($p - $next) as $margin
            | (if $margin < 0 then 0 else $margin end) as $m
            | (if (($n.confidence | type) == "number") then $n.confidence else null end) as $c
            | if $n.selected == "ship" then
                if $p < $s.shipMinProbability then reason("ship probability \($p) below threshold \($s.shipMinProbability)")
                elif ($c != null and $c < $s.shipMinConfidence) then reason("ship confidence \($c) below threshold \($s.shipMinConfidence)")
                elif $m < $s.shipMinMargin then reason("ship margin \($m) below threshold \($s.shipMinMargin)")
                else {accepted: true, decision: "SHIP", reason: "ship thresholds satisfied"} end
              elif $n.selected == "revise" then
                if $p < $s.reviseMinProbability then reason("revise probability \($p) below threshold \($s.reviseMinProbability)")
                elif ($c != null and $c < $s.reviseMinConfidence) then reason("revise confidence \($c) below threshold \($s.reviseMinConfidence)")
                elif $m < $s.reviseMinMargin then reason("revise margin \($m) below threshold \($s.reviseMinMargin)")
                else {accepted: true, decision: "REVISE", reason: "revise thresholds satisfied"} end
              elif $n.selected == "interrupt" then
                if $p < $s.monitorMinProbability then reason("interrupt probability \($p) below threshold \($s.monitorMinProbability)")
                elif ($c != null and $c < $s.monitorMinConfidence) then reason("interrupt confidence \($c) below threshold \($s.monitorMinConfidence)")
                elif $m < $s.monitorMinMargin then reason("interrupt margin \($m) below threshold \($s.monitorMinMargin)")
                else {accepted: true, decision: "INTERRUPT", reason: "interrupt thresholds satisfied"} end
              elif $n.selected == "proceed" then reason("decision provider selected proceed")
              else reason("unsupported selected option \($n.selected)") end
        end'
}

# =============================================================================
# TOP LEVEL PROVIDER INVOCATION
# =============================================================================
dp_invoke() {
    # dp_invoke <provider> <model> <question> <options_json> <evidence_json> <settings_json> [base_url_override]
    _dpi_provider="$1"
    _dpi_model="$2"
    _dpi_question="${3:-${DP_REVIEW_QUESTION}}"
    _dpi_options="${4:-[]}"
    _dpi_evidence="${5:-null}"
    _dpi_settings="${6:-null}"
    _dpi_base_override="${7:-}"

    if [ -z "${_dpi_options}" ] || [ "${_dpi_options}" = "[]" ]; then
        if [ "${_dpi_question}" = "${DP_MONITOR_QUESTION}" ]; then
            _dpi_options="${DP_MONITOR_OPTIONS}"
        else
            _dpi_options="${DP_REVIEW_OPTIONS}"
        fi
    fi

    _dpi_fail() {
        jq -nc --argjson sv "${DP_SCHEMA_VERSION}" --arg p "${_dpi_provider}" --arg m "${_dpi_model}" \
            --arg q "${_dpi_question}" --arg status "$1" --arg reason "$2" \
            '{schemaVersion:$sv,provider:$p,model:$m,status:$status,question:$q,selected:null,decision:null,
              selectedProbability:null,confidence:null,probabilities:{},fallbackReason:$reason}'
    }

    if [ -z "${_dpi_provider}" ]; then
        _dpi_fail "abstained" "no decision provider configured"
        return
    fi
    if ! jq -ne --argjson p "${DP_SUPPORTED_PROVIDERS}" --arg v "${_dpi_provider}" '$p | index($v) != null' >/dev/null 2>&1; then
        _dpi_fail "error" "unsupported decision provider '${_dpi_provider}'"
        return
    fi
    if [ -z "${_dpi_model}" ]; then
        _dpi_fail "abstained" "no decision model configured"
        return
    fi

    _dpi_base="${_dpi_base_override}"
    [ -z "${_dpi_base}" ] && _dpi_base=$(dp_resolve_base_url "${_dpi_provider}")
    if [ -z "${_dpi_base}" ]; then
        _dpi_fail "abstained" "no base URL configured for provider '${_dpi_provider}'"
        return
    fi
    if ! dp_test_base_url "${_dpi_base}"; then
        _dpi_fail "error" "base URL '${_dpi_base}' is not HTTPS (loopback exceptions do not apply)"
        return
    fi

    _dpi_uri=$(dp_request_uri "${_dpi_provider}" "${_dpi_question}" "${_dpi_base}")
    if [ -z "${_dpi_uri}" ]; then
        _dpi_fail "error" "could not build request URI for provider '${_dpi_provider}'"
        return
    fi

    _dpi_body=$(dp_request_body "${_dpi_provider}" "${_dpi_model}" "${_dpi_question}" "${_dpi_options}" "${_dpi_evidence}")
    if [ -z "${_dpi_body}" ]; then
        _dpi_fail "error" "could not build request body for provider '${_dpi_provider}'"
        return
    fi

    _dpi_timeout=$(printf '%s' "${_dpi_settings}" | jq -r '.timeoutSeconds // 30')
    _dpi_transport=$(printf '%s' "${_dpi_settings}" | jq -r '.transport // "auto"')

    _dpi_tmp=$(mktemp -d 2>/dev/null || echo "/tmp/haha-decision-$$")
    mkdir -p "${_dpi_tmp}" 2>/dev/null || true
    printf '%s' "${_dpi_body}" > "${_dpi_tmp}/request.json"
    printf 'Content-Type: application/json\n' > "${_dpi_tmp}/headers.txt"
    dp_request_headers "${_dpi_provider}" >> "${_dpi_tmp}/headers.txt"

    _dpi_request_file=""
    if [ "${_dpi_provider}" = "openai" ] && [ "${_dpi_transport}" != "rest" ]; then
        _dpi_request_file="${_dpi_tmp}/request.json"
    fi

    _dpi_transport_result=$(dp_transport "${_dpi_provider}" "${_dpi_uri}" "${_dpi_tmp}/headers.txt" "${_dpi_tmp}/request.json" \
        "${_dpi_tmp}/response.json" "${_dpi_timeout}" "${_dpi_transport}" "${_dpi_base}" "${_dpi_request_file}")
    if ! printf '%s' "${_dpi_transport_result}" | jq -e '.' >/dev/null 2>&1; then
        _dpi_fail "error" "decision provider transport returned an unreadable result"
        rm -rf "${_dpi_tmp}" 2>/dev/null || true
        return
    fi
    _dpi_attempts=$(printf '%s' "${_dpi_transport_result}" | jq -r '.attempts // 1')
    _dpi_code=$(printf '%s' "${_dpi_transport_result}" | jq -r '.statusCode // 0')
    _dpi_body=$(printf '%s' "${_dpi_transport_result}" | jq -r '.body // ""')
    DP_SDR_CODE="${_dpi_code}"
    DP_SDR_BODY="${_dpi_body}"

    if [ "${_dpi_code}" != "200" ] && [ "${_dpi_code}" != "201" ]; then
        _dpi_fail "error" "decision provider request failed (http ${_dpi_code})"
        rm -rf "${_dpi_tmp}" 2>/dev/null || true
        return
    fi

    if ! printf '%s' "${_dpi_body}" | jq -e '.' >/dev/null 2>&1; then
        _dpi_fail "error" "decision provider returned a malformed JSON response"
        rm -rf "${_dpi_tmp}" 2>/dev/null || true
        return
    fi

    _dpi_normalized=$(dp_normalize "${_dpi_provider}" "${_dpi_model}" "${_dpi_question}" "${_dpi_options}" "${_dpi_body}")
    rm -rf "${_dpi_tmp}" 2>/dev/null || true
    printf '%s' "${_dpi_normalized}"
}
