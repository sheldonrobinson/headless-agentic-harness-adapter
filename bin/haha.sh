#!/usr/bin/env bash
# haha.sh - Headless Agentic Harness Adapter (bash compliant: MCP Server + CLI Orchestration)
# Cross-platform implementation of the Headless Agentic Harness Adapter's iterative loop.
# Sources generic mcp-sdk.sh for shared MCP protocol utilities.

set -eu

# =============================================================================
# ENSURE jq AND STANDARD TOOLPATHS ARE IN $PATH (USING POSIX PARAMETER EXPANSION)
# =============================================================================
# Only edit PATH if jq is not already found in PATH; uses ${PATH#*dir} substring
# check (per POSIX shell cheat sheet / TLDP) to avoid duplicate PATH entries.
if ! command -v jq >/dev/null 2>&1; then
    for _haha_dir in /opt/homebrew/bin /usr/local/bin "${HOME:-}/.local/bin"; do
        if [ -n "${_haha_dir}" ] && [ -d "${_haha_dir}" ] && [ "${PATH#*${_haha_dir}}" = "${PATH}" ]; then
            PATH="${_haha_dir}:${PATH}"
        fi
    done
    export PATH
    unset _haha_dir
fi

# =============================================================================
# SOURCE THE GENERIC MCP SDK
# =============================================================================
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MCP_SERVER_NAME="Haha"
MCP_SERVER_VERSION="1.5.0"
# The repository VERSION file is the single source of truth for the package
# version. The literal above is only a fallback for packaged layouts where the
# VERSION file is not shipped alongside the engine.
_haha_version_file="${SCRIPT_DIR}/../VERSION"
if [ ! -f "${_haha_version_file}" ]; then
    _haha_version_file="${SCRIPT_DIR}/VERSION"
fi
if [ -f "${_haha_version_file}" ]; then
    _haha_version_actual="$(tr -d '[:space:]' < "${_haha_version_file}" 2>/dev/null || true)"
    if [ -n "${_haha_version_actual}" ]; then
        MCP_SERVER_VERSION="${_haha_version_actual}"
    fi
    unset _haha_version_actual
fi
unset _haha_version_file
MCP_SDK_SOURCED="true"
. "${SCRIPT_DIR}/mcp-sdk.sh"
. "${SCRIPT_DIR}/decision-provider.sh"

# =============================================================================
# CONFIGURATION (from environment variables with defaults, supporting Agent Plugins PLUGIN_ROOT & PLUGIN_DATA)
# =============================================================================
PLUGIN_ROOT="${PLUGIN_ROOT:-$(cd "${SCRIPT_DIR}/.." && pwd)}"
WORKSPACE="${WORKSPACE:-${PLUGIN_ROOT}}"

# =============================================================================
# ENVIRONMENT NORMALIZATION (canonical HAHA_* prefix)
# =============================================================================
# The canonical environment variable prefix is uppercase HAHA_*. Deprecated
# mixed-case aliases (Haha_*) are still honoured for one compatibility cycle so
# existing configurations keep working; the canonical name always wins.
haha_normalize_env() {
    _hne_name="${1:-}"
    _hne_legacy="Haha_${_hne_name#HAHA_}"
    if [ -z "$(printenv "${_hne_name}" 2>/dev/null || true)" ]; then
        _hne_value="$(printenv "${_hne_legacy}" 2>/dev/null || true)"
        if [ -n "${_hne_value}" ]; then
            export "${_hne_name}=${_hne_value}"
        fi
    fi
}
for _hne_suffix in STATE_BASE RECIPE_DIR WORK_GUIDELINES REVIEW_GUIDELINES MAX_RETRIES INITIAL_BACKOFF \
    THROTTLE_DELAY WORKER_MODEL WORKER_PROVIDER WORKER_AGENT REVIEWER_MODEL REVIEWER_PROVIDER REVIEWER_AGENT \
    MONITOR_MODEL MONITOR_PROVIDER MONITOR_AGENT MAX_ITERATIONS DECISION_PROVIDER DECISION_MODEL \
    DECISION_SHIP_MIN_PROBABILITY DECISION_REVISE_MIN_PROBABILITY DECISION_TIMEOUT_SECONDS \
    GOAL_DECISION_MODEL GOAL_DECISION_PROVIDER GOAL_DECISION_AGENT GOAL_DECISION_STRATEGY PROFILE; do
    haha_normalize_env "HAHA_${_hne_suffix}"
done
unset _hne_suffix
HAHA_STATE_BASE="${HAHA_STATE_BASE:-${PLUGIN_DATA:+${PLUGIN_DATA}/state}}"
HAHA_STATE_BASE="${HAHA_STATE_BASE:-${WORKSPACE}/.haha}"
HAHA_RECIPE_DIR="${HAHA_RECIPE_DIR:-${PLUGIN_ROOT}/recipes}"
SAFE_COMMANDS="ls pwd echo date cat mkdir rm cp mv jq"
CMD_TIMEOUT=30

# Rate limit & retry configuration
HAHA_MAX_RETRIES="${HAHA_MAX_RETRIES:-3}"
HAHA_INITIAL_BACKOFF="${HAHA_INITIAL_BACKOFF:-5}"
HAHA_THROTTLE_DELAY="${HAHA_THROTTLE_DELAY:-0}"

# Environment variable defaults
WORKER_MODEL="${HAHA_WORKER_MODEL:-}"
WORKER_PROVIDER="${HAHA_WORKER_PROVIDER:-}"
WORKER_AGENT="${HAHA_WORKER_AGENT:-goose}"
REVIEWER_MODEL="${HAHA_REVIEWER_MODEL:-}"
REVIEWER_PROVIDER="${HAHA_REVIEWER_PROVIDER:-}"
REVIEWER_AGENT="${HAHA_REVIEWER_AGENT:-goose}"
MAX_ITERATIONS="${HAHA_MAX_ITERATIONS:-10}"
WORK_GUIDELINES="${HAHA_WORK_GUIDELINES:-${HAHA_RECIPE_DIR}/Haha-work.yaml}"
REVIEW_GUIDELINES="${HAHA_REVIEW_GUIDELINES:-${HAHA_RECIPE_DIR}/Haha-review.yaml}"
MONITOR_MODEL="${HAHA_MONITOR_MODEL:-}"
MONITOR_PROVIDER="${HAHA_MONITOR_PROVIDER:-}"
MONITOR_AGENT="${HAHA_MONITOR_AGENT:-goose}"
# The typed Decisions API provider layer (decision-provider.sh) owns
# HAHA_DECISION_PROVIDER / HAHA_DECISION_MODEL and is always invoked directly
# as a callable service on every review. The goal tree decision model is
# configured independently through the dedicated HAHA_GOAL_DECISION_* variables
# and never reads the HAHA_DECISION_* names.
DECISION_SERVICE_PROVIDER="${HAHA_DECISION_PROVIDER:-}"
DECISION_SERVICE_MODEL="${HAHA_DECISION_MODEL:-}"
DECISION_SHIP_MIN_PROBABILITY="${HAHA_DECISION_SHIP_MIN_PROBABILITY:-0.95}"
DECISION_REVISE_MIN_PROBABILITY="${HAHA_DECISION_REVISE_MIN_PROBABILITY:-0.80}"
DECISION_TIMEOUT_SECONDS="${HAHA_DECISION_TIMEOUT_SECONDS:-30}"

DECISION_MODEL="${HAHA_GOAL_DECISION_MODEL:-}"
DECISION_PROVIDER="${HAHA_GOAL_DECISION_PROVIDER:-}"
DECISION_AGENT="${HAHA_GOAL_DECISION_AGENT:-goose}"
DECISION_STRATEGY="${HAHA_GOAL_DECISION_STRATEGY:-goal-tree}"

DECISION_VALID_VALUES="COMPLETE REVISIT INDETERMINATE"


# AI Harness Model Catalog - Dynamic model profiles based on underlying AI harness
# Sourced from references/headless-agent-harness-adapter-list.md
#
# Two kinds of harness keys:
#   provider/agent         - a harness serving a single model family
#   provider/agent/family  - a harness serving one model family out of the
#                            shared families that goose / codewhale / oh-my-pi can use
#
# Each entry: "model|provider|tier" where tier is lite|pro|ultra
declare -A HARNESS_MODEL_CATALOG=(
    [anthropic/claude-code]="fable-5-2|anthropic|ultra sonnet-5-5|anthropic|pro haiku-5-5|anthropic|lite"
    [openai/codex]="gpt-6.2-astra|openai|ultra gpt-6.2-sol|openai|pro gpt-6-luna|openai|lite"
    [google/antigravity]="gemini-4-carbon|google|ultra gemini-4-neon|google|pro gemini-4-hydrogen|google|lite"
    [microsoft/copilot]="mai-code-2|microsoft|ultra mai-code-2-flash|microsoft|pro mai-code-1.1-flash|microsoft|lite"
    [opencode/opencode]="qwen4-max-free|opencode|ultra mimo-v2.6-flash-free|opencode|pro hy4-flash-free|opencode|lite"
)

# Model families that the goose / codewhale / oh-my-pi agents can serve.
# Each entry: "provider1,provider2|ultraModel|proModel|liteModel"
# A family is reachable through every listed provider, so the same models are
# offered under each provider key.
declare -A MODEL_FAMILY_CATALOG=(
    [groq-hosted]="bifrost,groq|openai/gpt-oss-120b|qwen/qwen3.8-27b|openai/gpt-oss-20b"
    [nararouter]="bifrost,nararouter|glm-5.3-flash-free|muse-ember-1.1-free|mistral-medium-free"
    [openrouter]="bifrost,openrouter|meta/muse-ember-1.1:free|recursive/flint-v1.1:free|liquid/lfm-3-1.7b:free"
    [openrouter-nvidia]="bifrost,openrouter|nvidia/nemotron-3-ultra-550b-a55b:free|nvidia/nemotron-3.5-super-vl:free|nvidia/nemotron-3.5-lightning:free"
    [nvidia]="bifrost,nvidia|nvidia/nemotron-3-ultra-550b-a55b|nvidia/nemotron-3.5-super-vl-120b-a12b|nvidia/nemotron-3.5-lightning-30b-a3b"
    [enterprise-closed]="bifrost,nvidia|thinkingmachines/inkling-2-small|nvidia/nemotron-3.5-super-vl-120b-a12b|thinkingmachines/inkling-2-mini"
    [enterprise-open]="bifrost,nvidia|moonshotai/kimi-k3.1-pro|z-ai/glm-5.3-flash|poolside/laguna-xs-2.1"
    [professional-open]="bifrost,nvidia|stepfun-ai/step-5-preview|minimaxai/minimax-m3.1-flash|poolside/laguna-xs-2.1"
    [opencode-zen]="bifrost,opencode-zen|qwen4-max-free|mimo-v2.6-flash-free|hy4-flash-free"
)

# Agents that can serve every model family.
MULTI_FAMILY_AGENTS="goose codewhale oh-my-pi"

# Harness -> agent mapping (the agent id used to dispatch an invocation).
# The CLI binary is resolved in the invocation branch, e.g. oh-my-pi -> omp.
declare -A HARNESS_AGENTS=(
    [anthropic/claude-code]="claude"
    [openai/codex]="codex"
    [google/antigravity]="agy"
    [microsoft/copilot]="copilot"
    [opencode/opencode]="opencode"
)

# EXTERNAL CATALOG OVERRIDE (config.json)
# When a config.json with catalog sections is present (HAHA_CONFIG env path,
# else <plugin-root>/config.json), its entries overlay the built-in catalogs
# per key: missing sections/keys keep the built-in defaults; present entries
# replace individual families/providers (and, after expansion, harness model
# entries); unknown keys are added. Definitions only below — call sites are
# placed (a) before family expansion and (b) after PROVIDER_CATALOG.
# =============================================================================
_haha_catalog_config_file() {
    _hlcc_file="${HAHA_CONFIG:-}"
    if [ -z "${_hlcc_file}" ]; then
        _hlcc_file="${PLUGIN_ROOT}/config.json"
    fi
    if [ -f "${_hlcc_file}" ] && jq -e . "${_hlcc_file}" >/dev/null 2>&1; then
        printf '%s' "${_hlcc_file}"
    fi
    unset _hlcc_file
}

_haha_apply_family_config() {
    _hlcc_file="$(_haha_catalog_config_file)"
    [ -n "${_hlcc_file}" ] || return 0
    if jq -e '.modelFamilies | type == "object"' "${_hlcc_file}" >/dev/null 2>&1; then
        while IFS="$(printf '\t')" read -r _hlcc_family _hlcc_spec; do
            [ -n "${_hlcc_family}" ] || continue
            MODEL_FAMILY_CATALOG["${_hlcc_family}"]="${_hlcc_spec}"
        done < <(jq -r '.modelFamilies | to_entries[] | [.key, ((.value.providers | join(",")) + "|" + .value.tiers.ultra + "|" + .value.tiers.pro + "|" + .value.tiers.lite)] | @tsv' "${_hlcc_file}" 2>/dev/null || true)
    fi
    unset _hlcc_file _hlcc_family _hlcc_spec
}

_haha_apply_provider_config() {
    _hlcc_file="$(_haha_catalog_config_file)"
    [ -n "${_hlcc_file}" ] || return 0
    if jq -e '.providers | type == "object"' "${_hlcc_file}" >/dev/null 2>&1; then
        while IFS="$(printf '\t')" read -r _hlcc_provider _hlcc_spec; do
            [ -n "${_hlcc_provider}" ] || continue
            PROVIDER_CATALOG["${_hlcc_provider}"]="${_hlcc_spec}"
        done < <(jq -r '.providers | to_entries[] | [.key, ([.value.apiKeyEnv // "", .value.baseUrl // "", .value.cli // "", .value.apiFamily // "", .value.decisionsUrl // "", .value.decisionsModel // "", .value.docs // ""] | join("|"))] | @tsv' "${_hlcc_file}" 2>/dev/null || true)
    fi
    unset _hlcc_file _hlcc_provider _hlcc_spec
}

_haha_apply_harness_config() {
    _hlcc_file="$(_haha_catalog_config_file)"
    [ -n "${_hlcc_file}" ] || return 0
    if jq -e '.harnessModels | type == "object"' "${_hlcc_file}" >/dev/null 2>&1; then
        while IFS="$(printf '\t')" read -r _hlcc_key _hlcc_agent _hlcc_spec; do
            [ -n "${_hlcc_key}" ] || continue
            HARNESS_MODEL_CATALOG["${_hlcc_key}"]="${_hlcc_spec}"
            if [ -n "${_hlcc_agent}" ]; then
                HARNESS_AGENTS["${_hlcc_key}"]="${_hlcc_agent}"
            elif [ -z "${HARNESS_AGENTS[${_hlcc_key}]:-}" ]; then
                HARNESS_AGENTS["${_hlcc_key}"]="$(printf '%s' "${_hlcc_key}" | cut -d'/' -f2)"
            fi
        done < <(jq -r '.harnessModels | to_entries[] | [.key, (.value.agent // ""), ((.value.models | map([.model, .provider, .tier] | join("|")) | join(" ")))] | @tsv' "${_hlcc_file}" 2>/dev/null || true)
    fi
    unset _hlcc_file _hlcc_key _hlcc_agent _hlcc_spec
}


# External catalogs: families overlay BEFORE expansion so derived keys follow.
_haha_apply_family_config

# Expand each model family into provider/agent/family harness keys.
# Model IDs depend on the serving provider: on Bifrost a "hyperscaler" hosting
# prefix is prepended (e.g. bifrost/nvidia/model -> nvidia/model on NVIDIA
# direct, openrouter/model via OpenRouter, nararouter/model via NaraRouter).
# Direct providers are reached with the unprefixed model id.
for _mf_family in "${!MODEL_FAMILY_CATALOG[@]}"; do
    _mf_spec="${MODEL_FAMILY_CATALOG[${_mf_family}]}"
    _mf_providers=$(printf '%s' "${_mf_spec}" | cut -d'|' -f1)
    _mf_ultra=$(printf '%s' "${_mf_spec}" | cut -d'|' -f2)
    _mf_pro=$(printf '%s' "${_mf_spec}" | cut -d'|' -f3)
    _mf_lite=$(printf '%s' "${_mf_spec}" | cut -d'|' -f4)
    for _mf_provider in $(printf '%s' "${_mf_providers}" | tr ',' ' '); do
        if [ "${_mf_provider}" = "bifrost" ]; then
            _mf_agents="${MULTI_FAMILY_AGENTS}"
            if [ "${_mf_family}" = "opencode-zen" ]; then _mf_agents="goose codewhale oh-my-pi opencode"; fi
            _mf_hoser=""
            case "${_mf_family}" in
                groq-hosted) _mf_hoser="groq" ;;
                nararouter) _mf_hoser="nararouter" ;;
                openrouter|openrouter-nvidia) _mf_hoser="openrouter" ;;
                nvidia|enterprise-closed|enterprise-open|professional-open) _mf_hoser="nvidia" ;;
                opencode-zen) _mf_hoser="opencode" ;;
            esac
            for _mf_agent in ${_mf_agents}; do
                if [ -n "${_mf_hoser}" ]; then
                    HARNESS_MODEL_CATALOG["bifrost/${_mf_agent}/${_mf_family}"]="${_mf_hoser}/${_mf_ultra}|bifrost|ultra ${_mf_hoser}/${_mf_pro}|bifrost|pro ${_mf_hoser}/${_mf_lite}|bifrost|lite"
                else
                    HARNESS_MODEL_CATALOG["bifrost/${_mf_agent}/${_mf_family}"]="${_mf_ultra}|bifrost|ultra ${_mf_pro}|bifrost|pro ${_mf_lite}|bifrost|lite"
                fi
                HARNESS_AGENTS["bifrost/${_mf_agent}/${_mf_family}"]="${_mf_agent}"
            done
            continue
        fi
        _mf_agents="${MULTI_FAMILY_AGENTS}"
        if [ "${_mf_family}" = "opencode-zen" ] && [ "${_mf_provider}" = "opencode-zen" ]; then
            _mf_agents="goose codewhale oh-my-pi opencode"
        fi
        for _mf_agent in ${_mf_agents}; do
            HARNESS_MODEL_CATALOG["${_mf_provider}/${_mf_agent}/${_mf_family}"]="${_mf_ultra}|${_mf_provider}|ultra ${_mf_pro}|${_mf_provider}|pro ${_mf_lite}|${_mf_provider}|lite"
            HARNESS_AGENTS["${_mf_provider}/${_mf_agent}/${_mf_family}"]="${_mf_agent}"
        done
    done
done

# Harness aliases kept so existing profiles and configs keep working. The bare
# provider/agent keys for the multi-family agents resolve to their primary
# model family; legacy names may chain through more than one alias.
declare -A HARNESS_ALIASES=(
    [anthropic/claude]="anthropic/claude-code"
    [gemini/antigravity]="google/antigravity"
    [copilot/copilot]="microsoft/copilot"
    [goose/goose]="nvidia/goose"
    [openrouter/oh-my-pi]="openrouter/oh-my-pi/openrouter"
    [nvidia/codewhale]="nvidia/codewhale/professional-open"
    [bifrost/codewhale]="bifrost/codewhale/enterprise-open"
    [nvidia/goose]="nvidia/goose/nvidia"
    [bifrost/goose]="bifrost/goose/enterprise-closed"
)

# Agent -> harness mapping (used to pick a harness for adaptive switching)
declare -A AGENT_HARNESSES=(
    [claude]="anthropic/claude-code"
    [claude-code]="anthropic/claude-code"
    [anthropic]="anthropic/claude-code"
    [codex]="openai/codex"
    [openai]="openai/codex"
    [agy]="google/antigravity"
    [antigravity]="google/antigravity"
    [gemini]="google/antigravity"
    [google]="google/antigravity"
    [copilot]="microsoft/copilot"
    [microsoft]="microsoft/copilot"
    [opencode]="opencode/opencode"
    [oh-my-pi]="openrouter/oh-my-pi/openrouter"
    [openrouter]="openrouter/oh-my-pi/openrouter"
    [codewhale]="nvidia/codewhale/professional-open"
    [nvidia]="nvidia/codewhale/professional-open"
    [bifrost]="bifrost/codewhale/enterprise-open"
    [goose]="nvidia/goose/nvidia"
)

# Provider catalog: REST/CLI metadata per provider
# Sourced from references/headless-agent-harness-adapter-list.md
# Fields: apiKeyEnv|baseUrl|cli|apiFamily|decisionsUrl|decisionsModel|docs
# =============================================================================
declare -A PROVIDER_CATALOG=(
    [anthropic]="ANTHROPIC_API_KEY|https://api.anthropic.com|ant|Messages|||https://platform.claude.com/docs"
    [openai]="OPENAI_API_KEY|https://api.openai.com/|openai|Responses|https://api.openai.com/v1/decisions|gpt-6-luna|https://developers.openai.com/"
    [google]="GEMINI_API_KEY|https://generativelanguage.googleapis.com/v1beta|gemini-api|Interactions|https://generativelanguage.googleapis.com/v1beta/decisions|gemini-decision-1|https://aistudio.google.com/docs"
    [microsoft]="COPILOT_GITHUB_TOKEN|http://api.individual.githubcopilot.com|copilot|Response|http://api.individual.githubcopilot.com/v1/decisions|microsoft-decision-1.1|https://learn.microsoft.com/en-us/azure/foundry/foundry-models/concepts/endpoints"
    [opencode]="OPENCODE_API_KEY|https://opencode.ai/inference|opencode|Inference|https://opencode.ai/inference/systemone/v1/systemone|jev-1.13-free|https://opencode.ai/docs/api"
    [opencode-zen]="OPENCODE_API_KEY|https://opencode.ai/zen/v1|opencode|Inference|https://opencode.ai/zen/v1/systemone|jev-1.13-free|https://opencode.ai/docs/api"
    [openrouter]="OPENROUTER_API_KEY|https://openrouter.ai/api/|omp|Response|https://openrouter.ai/api/alpha/decisions|perplexity/pplx-decider-v1.3:free|https://openrouter.ai/docs/"
    [nvidia]="NVIDIA_API_KEY|https://integrate.api.nvidia.com/v1|codewhale|Completions|https://integrate.api.nvidia.com/v1/systemone|perplexity-ai/pplx-decider-v1.3|https://build.nvidia.com/"
    [bifrost]="BIFROST_TOKEN|https://\${BIFROST_HOST}:\${BIFROST_PORT}|codewhale|Completions|https://\${BIFROST_HOST}:\${BIFROST_PORT}/v1/systemone|SystemOne/LiquidAI/d1-Omni-2B-GGUF:Q8_0|https://docs.getbifrost.ai/"
    [llamacpp]="LLAMA_API_KEY|http://\${LLAMA_HOST}:\${LLAMA_PORT}|curl|SystemOne|http://\${LLAMA_HOST}:\${LLAMA_PORT}/v1/systemone|LiquidAI/d1-Omni-2B-GGUF:Q8_0|https://github.com/ggml-org/llama.cpp/tree/master/tools/server"
    [groq]="GROQ_API_KEY|https://api.groq.com/openai/||Responses|||https://console.groq.com/docs/"
    [typesafe]="TYPESAFE_API_KEY|https://api.typesafe.ai/v1|jev-cli|SystemOne|https://api.typesafe.ai/v1/systemone|jev-latest|https://docs.typesafe.ai/api/system-one"
    [aisense]="AISENSE_API_KEY|https://aisenseapi.com/services|curl|Decide|https://aisenseapi.com/services/v1/decide|rules|https://aisense.no/free-public-api-decide-api-endpoint"
    [nararouter]="NARAROUTER_API_KEY|https://router.bynara.id/v1|curl|Responses|||https://router.bynara.id/docs"
)

# External catalogs: providers + direct harness models overlay after defaults.
_haha_apply_provider_config
_haha_apply_harness_config

# Agent <-> decision/AI provider compatibility matrix from
# references/headless-agent-harness-adapter-list.md. Explicit provider
# overrides remain supported; defaults are recommendations only.
declare -A DECISION_COMPATIBILITY_DECISIONS=(
    [claude-code]="typesafe"
    [codex]="openai"
    [copilot]="microsoft-copilot"
    [antigravity]="gemini"
    [oh-my-pi]="openrouter opencode aisense bifrost nvidia llamacpp"
    [opencode]="openrouter opencode aisense bifrost nvidia llamacpp"
    [codewhale]="openrouter opencode aisense bifrost nvidia llamacpp"
    [goose]="openrouter opencode aisense bifrost nvidia llamacpp"
)
declare -A DECISION_COMPATIBILITY_AI=(
    [claude-code]="anthropic"
    [codex]="openai"
    [copilot]="microsoft"
    [antigravity]="google"
    [oh-my-pi]="groq-hosted openrouter openrouter-nvidia nvidia enterprise-closed enterprise-open professional-open opencode-zen"
    [opencode]="groq-hosted openrouter openrouter-nvidia nvidia enterprise-closed enterprise-open professional-open opencode-zen"
    [codewhale]="groq-hosted openrouter openrouter-nvidia nvidia enterprise-closed enterprise-open professional-open opencode-zen"
    [goose]="groq-hosted openrouter openrouter-nvidia nvidia enterprise-closed enterprise-open professional-open opencode-zen"
)
declare -A DECISION_COMPATIBILITY_DEFAULT=(
    [claude-code]="typesafe"
    [codex]="openai"
    [copilot]="microsoft-copilot"
    [antigravity]="gemini"
    [oh-my-pi]="aisense"
    [opencode]="aisense"
    [codewhale]="aisense"
    [goose]="aisense"
)

decision_providers_for_agent() {
    printf '%s\n' "${DECISION_COMPATIBILITY_DECISIONS[${1}]:-}"
}

provider_decision_provider_id() {
    case "${1}" in
        anthropic) printf '' ;;
        openai) printf 'openai' ;;
        google) printf 'gemini' ;;
        microsoft) printf 'microsoft-copilot' ;;
        opencode) printf 'opencode' ;;
        opencode-zen) printf 'opencode' ;;
        openrouter) printf 'openrouter' ;;
        nvidia) printf 'nvidia' ;;
        bifrost) printf 'bifrost' ;;
        typesafe) printf 'typesafe' ;;
        aisense) printf 'aisense' ;;
        llamacpp) printf 'llamacpp' ;;
        *) printf '' ;;
    esac
}

decision_provider_agent_for_config() {
    _dpafc="$1"
    _dpafc_agent=$(printf '%s' "${_dpafc}" | jq -r '.workerAgent // .reviewerAgent // .monitorAgent // .decisionAgent // "goose"')
    case "${_dpafc_agent}" in
        anthropic|claude) echo "claude-code" ;;
        openai) echo "codex" ;;
        google|gemini) echo "antigravity" ;;
        microsoft) echo "copilot" ;;
        *) printf '%s' "${_dpafc_agent}" ;;
    esac
}

default_decision_provider_for_agent() {
    printf '%s\n' "${DECISION_COMPATIBILITY_DEFAULT[${1}]:-}"
}

CLI_TASK=""
CLI_SESSION_ID=""

# Ensure jq is available
if ! command -v jq >/dev/null 2>&1; then
    echo '{"jsonrpc":"2.0","id":null,"error":{"code":-32603,"message":"jq is required but not installed"}}' >&2
    exit 1
fi

# =============================================================================
# SESSION STATE MANAGEMENT
# =============================================================================
get_state_dir() {
    echo "${HAHA_STATE_BASE}/${1:-default}"
}

get_state_file() {
    echo "$(get_state_dir "${1:-default}")/${2}"
}

ensure_state_dir() {
    mkdir -p "$(get_state_dir "${1:-default}")"
}

# Derive a deterministic RFC-4122 v4-shaped (lowercase) UUID from an arbitrary
# session id. Session ids in haha are free-form strings (feature names,
# timestamps), but several CLIs (claude --session-id, omp --session-id) require
# a valid UUID; a stable derivation keeps create/resume calls consistent.
haha_session_uuid() {
    _hsu_id="${1:-}"
    [ -z "${_hsu_id}" ] && return 0
    case "${_hsu_id}" in
        [0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]-[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]-[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]-[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]-[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F])
            printf '%s\n' "$(printf '%s' "${_hsu_id}" | tr 'A-F' 'a-f')"
            return 0
            ;;
    esac
    if command -v md5sum >/dev/null 2>&1; then
        _hsu_hex="$(printf '%s' "${_hsu_id}" | md5sum | cut -c1-32 | tr -d ' ')"
    elif command -v md5 >/dev/null 2>&1; then
        _hsu_hex="$(printf '%s' "${_hsu_id}" | md5 -q | tr -d ' ')"
    else
        _hsu_hex="$(printf '%032s' "$(printf '%s' "${_hsu_id}" | cksum | tr -d ' ')" | tr ' ' '0')"
        _hsu_hex="$(printf '%s' "${_hsu_hex}" | tail -c 32 | tr -d ' ')"
    fi
    # Force version 4 and variant bits so every strict UUID validator accepts it.
    printf '%s-%s-4%s-8%s-%s\n' \
        "${_hsu_hex:0:8}" "${_hsu_hex:8:4}" "${_hsu_hex:13:3}" "${_hsu_hex:17:3}" "${_hsu_hex:20:12}"
}

# opencode requires session ids to start with "ses"; normalize arbitrary haha
# session ids into that shape (opencode --session continues or creates).
haha_opencode_session_id() {
    _hos_id="${1:-}"
    [ -z "${_hos_id}" ] && return 0
    case "${_hos_id}" in
        ses*)
            printf '%s\n' "${_hos_id}"
            ;;
        *)
            _hos_id="$(printf '%s' "${_hos_id}" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9._-' '-')"
            printf '%s\n' "ses_${_hos_id}"
            ;;
    esac
}

# Check if output contains rate limit / quota / resource errors
is_rate_limit_error() {
    if printf '%s\n' "${1:-}" | grep -iqE "(rate_limit|rate limit|429|quota_exceeded|quota exceeded|resource_exhausted|resource exhausted|too many requests|overloaded|throttled)"; then
        return 0
    else
        return 1
    fi
}

# Rate throttling helper
apply_rate_throttling() {
    _throttle_delay="${1:-${HAHA_THROTTLE_DELAY}}"
    if [ "${_throttle_delay}" -gt 0 ]; then
        sleep "${_throttle_delay}"
    fi
}

# Retry helper with exponential backoff and rate throttling for LLM execution
execute_llm_with_retry() {
    _elr_role="$1"
    _elr_session="$2"
    shift 2

    _elr_max_retries="${HAHA_MAX_RETRIES}"
    _elr_initial_backoff="${HAHA_INITIAL_BACKOFF}"
    _elr_throttle_delay="${HAHA_THROTTLE_DELAY}"

    if [ -n "${_elr_session}" ] && [ "${_elr_session}" != "default" ]; then
        _elr_cfg=$(get_config "${_elr_session}")
        if [ -n "${_elr_cfg}" ]; then
            _elr_max_retries=$(printf '%s\n' "${_elr_cfg}" | jq -r '.maxRetries // 3')
            _elr_initial_backoff=$(printf '%s\n' "${_elr_cfg}" | jq -r '.initialBackoff // 5')
            _elr_throttle_delay=$(printf '%s\n' "${_elr_cfg}" | jq -r '.throttleDelay // 0')
        fi
    fi

    apply_rate_throttling "${_elr_throttle_delay}"

    _elr_attempt=1
    _elr_backoff="${_elr_initial_backoff}"
    _elr_max_attempts=$((_elr_max_retries + 1))
    _elr_output=""
    _elr_code=0

    while [ "${_elr_attempt}" -le "${_elr_max_attempts}" ]; do
        set +e
        _elr_output=$("$@" 2>&1)
        _elr_code=$?
        set -e

        if [ "${_elr_code}" -eq 0 ] && [ -n "${_elr_output}" ] && ! is_rate_limit_error "${_elr_output}"; then
            printf '%s\n' "${_elr_output}"
            return 0
        fi

        if is_rate_limit_error "${_elr_output}" || [ "${_elr_code}" -ne 0 ]; then
            if [ "${_elr_attempt}" -lt "${_elr_max_attempts}" ]; then
                echo "[WARN]  [${_elr_role}] Rate limit / resource constraint detected on attempt ${_elr_attempt}/${_elr_max_retries}. Retrying in ${_elr_backoff}s..." >&2
                sleep "${_elr_backoff}"
                _elr_backoff=$((_elr_backoff * 2))
                _elr_attempt=$((_elr_attempt + 1))
                continue
            else
                echo "[WARN] [${_elr_role}] Rate limit / quota error persisted after ${_elr_max_retries} retries." >&2
                if is_rate_limit_error "${_elr_output}"; then
                    echo "RATE_LIMIT_EXCEEDED: ${_elr_output}"
                fi
                return 1
            fi
        fi

        printf '%s\n' "${_elr_output}"
        return 0
    done

    return 1
}

# =============================================================================
# CONFIG MANAGEMENT
# =============================================================================
set_config() {
    _sc_session="${1}"
    _sc_w_model="${2:-}"
    _sc_w_prov="${3:-}"
    _sc_r_model="${4:-}"
    _sc_r_prov="${5:-}"
    _sc_max_iter="${6:-10}"
    _sc_enforced="${7:-true}"
    _sc_w_agent="${8:-goose}"
    _sc_r_agent="${9:-goose}"
    _sc_w_guide="${10:-}"
    _sc_r_guide="${11:-}"
    _sc_m_model="${12:-}"
    _sc_m_prov="${13:-}"
    _sc_m_agent="${14:-goose}"
    _sc_d_model="${18:-}"
    _sc_d_prov="${19:-}"
    _sc_d_agent="${20:-goose}"
    _sc_d_strat="${21:-goal-tree}"
    _sc_ds_provider="${22:-}"
    _sc_ds_model="${23:-}"
    _sc_ds_ship="${24:-0.95}"
    _sc_ds_revise="${25:-0.80}"
    _sc_ds_timeout="${26:-30}"

    _sc_backoff="${15:-5}"
    _sc_throttle="${16:-0}"
    _sc_retries="${17:-3}"

    ensure_state_dir "${_sc_session}"
    _sc_file="$(get_state_file "${_sc_session}" "config.json")"

    jq -n \
        --arg workerModel "${_sc_w_model}" \
        --arg workerProvider "${_sc_w_prov}" \
        --arg workerAgent "${_sc_w_agent}" \
        --arg reviewerModel "${_sc_r_model}" \
        --arg reviewerProvider "${_sc_r_prov}" \
        --arg reviewerAgent "${_sc_r_agent}" \
        --arg monitorModel "${_sc_m_model}" \
        --arg monitorProvider "${_sc_m_prov}" \
        --arg monitorAgent "${_sc_m_agent}" \
        --arg decisionModel "${_sc_d_model}" \
        --arg decisionProvider "${_sc_d_prov}" \
        --arg decisionAgent "${_sc_d_agent}" \
        --arg decisionStrategy "${_sc_d_strat}" \
        --arg decisionServiceProvider "${_sc_ds_provider}" \
        --arg decisionServiceModel "${_sc_ds_model}" \
        --arg decisionShipMinProbability "${_sc_ds_ship}" \
        --arg decisionReviseMinProbability "${_sc_ds_revise}" \
        --arg decisionTimeoutSeconds "${_sc_ds_timeout}" \
        --argjson maxIterations "${_sc_max_iter}" \
        --argjson initialBackoff "${_sc_backoff}" \
        --argjson throttleDelay "${_sc_throttle}" \
        --argjson maxRetries "${_sc_retries}" \
        --argjson crossModelReviewEnforced "${_sc_enforced}" \
        --arg workGuidelines "${_sc_w_guide}" \
        --arg reviewGuidelines "${_sc_r_guide}" \
        --arg configuredAt "$(date -Iseconds 2>/dev/null || date -u +"%Y-%m-%dT%H:%M:%SZ")" \
        '{
            workerModel: $workerModel,
            workerProvider: $workerProvider,
            workerAgent: $workerAgent,
            reviewerModel: $reviewerModel,
            reviewerProvider: $reviewerProvider,
            reviewerAgent: $reviewerAgent,
            monitorModel: $monitorModel,
            monitorProvider: $monitorProvider,
            monitorAgent: $monitorAgent,
            decisionModel: $decisionModel,
            decisionProvider: $decisionProvider,
            decisionAgent: $decisionAgent,
            decisionStrategy: $decisionStrategy,
            decisionServiceProvider: $decisionServiceProvider,
            decisionServiceModel: $decisionServiceModel,
            decisionShipMinProbability: $decisionShipMinProbability,
            decisionReviseMinProbability: $decisionReviseMinProbability,
            decisionTimeoutSeconds: $decisionTimeoutSeconds,

            maxIterations: $maxIterations,
            initialBackoff: $initialBackoff,
            throttleDelay: $throttleDelay,
            maxRetries: $maxRetries,
            crossModelReviewEnforced: $crossModelReviewEnforced,
            workGuidelines: $workGuidelines,
            reviewGuidelines: $reviewGuidelines,
            configuredAt: $configuredAt
        }' > "${_sc_file}"
}

get_config() {
    _gc_file="$(get_state_file "${1:-default}" "config.json")"
    if [ -f "${_gc_file}" ]; then
        cat "${_gc_file}"
    else
        echo ""
    fi
}

validate_cross_model() {
    _vcm_cfg=$(get_config "${1:-default}")
    if [ -z "${_vcm_cfg}" ]; then
        echo '{"valid":true}'
        return
    fi
    _vcm_enforced=$(printf '%s\n' "${_vcm_cfg}" | jq -r '.crossModelReviewEnforced // true')
    if [ "${_vcm_enforced}" != "true" ]; then
        echo '{"valid":true}'
        return
    fi
    _vcm_wm=$(printf '%s\n' "${_vcm_cfg}" | jq -r '.workerModel // empty')
    _vcm_wp=$(printf '%s\n' "${_vcm_cfg}" | jq -r '.workerProvider // empty')
    _vcm_rm=$(printf '%s\n' "${_vcm_cfg}" | jq -r '.reviewerModel // empty')
    _vcm_rp=$(printf '%s\n' "${_vcm_cfg}" | jq -r '.reviewerProvider // empty')

    if [ -n "${_vcm_wm}" ] && [ -n "${_vcm_rm}" ] && \
       [ "${_vcm_wm}" = "${_vcm_rm}" ] && \
       [ "${_vcm_wp}" = "${_vcm_rp}" ]; then
        echo '{"valid":false,"warning":"Worker and reviewer are the same model/provider. Cross-model review requires different models."}'
    else
        echo '{"valid":true}'
    fi
}

# =============================================================================
# ADAPTIVE PROFILE SWITCHING
# =============================================================================

# Resolves a harness name (including legacy aliases) to its canonical key.
# Prints the canonical harness key, or nothing when the harness is unknown.
resolve_harness_name() {
    _rhn_harness="${1:-}"
    if [ -z "${_rhn_harness}" ]; then
        return 1
    fi
    # Aliases may chain (e.g. goose/goose -> nvidia/goose -> nvidia/goose/nvidia),
    # so follow them until a catalog key is reached.
    _rhn_depth=0
    while [ "${_rhn_depth}" -lt 8 ]; do
        if [ -n "${HARNESS_MODEL_CATALOG[${_rhn_harness}]:-}" ]; then
            printf '%s' "${_rhn_harness}"
            return 0
        fi
        _rhn_alias="${HARNESS_ALIASES[${_rhn_harness}]:-}"
        if [ -z "${_rhn_alias}" ]; then
            return 1
        fi
        _rhn_harness="${_rhn_alias}"
        _rhn_depth=$((_rhn_depth + 1))
    done
    return 1
}

# Returns the tiers a harness exposes, one per line, in catalog order.
harness_tiers() {
    _ht_harness=$(resolve_harness_name "${1:-}" || printf '')
    if [ -z "${_ht_harness}" ]; then
        return 1
    fi
    _ht_models="${HARNESS_MODEL_CATALOG[${_ht_harness}]:-}"
    if [ -z "${_ht_models}" ]; then
        return 1
    fi
    for _ht_entry in ${_ht_models}; do
        printf '%s\n' "$(printf '%s' "${_ht_entry}" | cut -d'|' -f3)"
    done
}

# Returns the "model|provider|tier" catalog entry for a harness/tier pair
harness_entry_by_tier() {
    _het_harness="${1:-}"
    _het_tier="${2:-}"
    if [ -z "${_het_harness}" ] || [ -z "${_het_tier}" ]; then
        return 1
    fi
    _het_harness=$(resolve_harness_name "${_het_harness}" || printf '')
    if [ -z "${_het_harness}" ]; then
        return 1
    fi
    _het_models="${HARNESS_MODEL_CATALOG[${_het_harness}]:-}"
    if [ -z "${_het_models}" ]; then
        return 1
    fi
    for _het_entry in ${_het_models}; do
        _het_t=$(printf '%s' "${_het_entry}" | cut -d'|' -f3)
        if [ "${_het_t}" = "${_het_tier}" ]; then
            printf '%s' "${_het_entry}"
            return 0
        fi
    done
    return 1
}

# Agent id that drives a harness (claude, codex, antigravity, copilot, goose,
# oh-my-pi). The CLI binary is resolved when the agent is invoked.
get_harness_agent() {
    if [ -z "${1:-}" ]; then
        printf ''
        return 0
    fi
    _gha_harness=$(resolve_harness_name "${1}" || printf '')
    if [ -z "${_gha_harness}" ]; then
        _gha_harness="${1}"
    fi
    printf '%s' "${HARNESS_AGENTS[${_gha_harness}]:-}"
}

# Harness that drives an agent CLI (used by adaptive switching)
get_harness_for_agent() {
    if [ -z "${1:-}" ]; then
        printf ''
        return 0
    fi
    printf '%s' "${AGENT_HARNESSES[${1}]:-}"
}

# Resolves a dynamic profile spec into a pipe separated configuration string:
#   harness|tier|agent|workerModel|workerProvider|reviewerModel|reviewerProvider|monitorModel|monitorProvider
# Accepted inputs: 'nvidia/goose' (default tier ultra) or 'nvidia/goose|pro'
# Resolves a dynamic profile spec into the _PS_* variables.
#   _PS_HARNESS _PS_TIER _PS_AGENT _PS_WM _PS_WP _PS_RM _PS_RP _PS_MM _PS_MP
# Accepted inputs: 'nvidia/goose' (default tier ultra) or 'nvidia/goose|pro'
# Returns 1 when the value does not name a known harness.
set_profile_spec() {
    _sps_value="${1:-}"
    _sps_default_tier="${2:-ultra}"

    _PS_HARNESS=""
    _PS_TIER=""
    _PS_AGENT=""
    _PS_WM=""
    _PS_WP=""
    _PS_RM=""
    _PS_RP=""
    _PS_MM=""
    _PS_MP=""

    if [ -z "${_sps_value}" ]; then
        return 1
    fi

    _sps_harness="${_sps_value}"
    _sps_tier="${_sps_default_tier}"
    case "${_sps_value}" in
        *\|*)
            _sps_harness="${_sps_value%%|*}"
            _sps_tier="${_sps_value#*|}"
            ;;
    esac
    if [ -z "${_sps_tier}" ]; then
        _sps_tier="${_sps_default_tier}"
    fi
    if [ -z "${_sps_harness}" ]; then
        return 1
    fi

    # Resolve legacy aliases (e.g. 'goose/goose') to the canonical harness key.
    _sps_resolved=$(resolve_harness_name "${_sps_harness}" || printf '')
    if [ -z "${_sps_resolved}" ]; then
        return 1
    fi
    _sps_harness="${_sps_resolved}"
    _sps_models="${HARNESS_MODEL_CATALOG[${_sps_harness}]:-}"
    if [ -z "${_sps_models}" ]; then
        return 1
    fi
    _sps_entries=(${_sps_models})
    _sps_count=${#_sps_entries[@]}
    if [ "${_sps_count}" -eq 0 ]; then
        return 1
    fi

    _sps_widx=0
    _sps_i=0
    for _sps_e in "${_sps_entries[@]}"; do
        _sps_t=$(printf '%s' "${_sps_e}" | cut -d'|' -f3)
        if [ "${_sps_t}" = "${_sps_tier}" ]; then
            _sps_widx=${_sps_i}
            break
        fi
        _sps_i=$((_sps_i + 1))
    done
    _sps_ridx=$(( (_sps_widx + 1) % _sps_count ))
    _sps_midx=$(( (_sps_widx + 2) % _sps_count ))

    _sps_w="${_sps_entries[${_sps_widx}]}"
    _sps_r="${_sps_entries[${_sps_ridx}]}"
    _sps_m="${_sps_entries[${_sps_midx}]}"

    _PS_HARNESS="${_sps_harness}"
    _PS_TIER=$(printf '%s' "${_sps_w}" | cut -d'|' -f3)
    _PS_AGENT="$(get_harness_agent "${_sps_harness}")"
    if [ -z "${_PS_AGENT}" ]; then
        _PS_AGENT=$(printf '%s' "${_sps_w}" | cut -d'|' -f2)
    fi
    _PS_WM=$(printf '%s' "${_sps_w}" | cut -d'|' -f1)
    _PS_WP=$(printf '%s' "${_sps_w}" | cut -d'|' -f2)
    _PS_RM=$(printf '%s' "${_sps_r}" | cut -d'|' -f1)
    _PS_RP=$(printf '%s' "${_sps_r}" | cut -d'|' -f2)
    _PS_MM=$(printf '%s' "${_sps_m}" | cut -d'|' -f1)
    _PS_MP=$(printf '%s' "${_sps_m}" | cut -d'|' -f2)
    return 0
}

# Pipe separated view of the resolved spec (kept for compatibility/debugging)
resolve_profile_spec() {
    if ! set_profile_spec "${1:-}" "${2:-ultra}"; then
        return 1
    fi
    printf '%s|%s|%s|%s|%s|%s|%s|%s|%s' \
        "${_PS_HARNESS}" "${_PS_TIER}" "${_PS_AGENT}" \
        "${_PS_WM}" "${_PS_WP}" "${_PS_RM}" "${_PS_RP}" "${_PS_MM}" "${_PS_MP}"
    return 0
}

test_resource_trigger() {
    _trt_wo="${1:-}"
    _trt_ro="${2:-}"
    _trt_fb="${3:-}"

    if [ -n "${_trt_wo}" ] && is_rate_limit_error "${_trt_wo}"; then
        return 0
    fi
    if [ -n "${_trt_ro}" ] && is_rate_limit_error "${_trt_ro}"; then
        return 0
    fi
    if [ -n "${_trt_fb}" ] && printf '%s\n' "${_trt_fb}" | grep -iqE "(resource|memory|cpu|quota|limit|out of memory)"; then
        return 0
    fi
    return 1
}

test_quality_trigger() {
    for _tqt_text in "${1:-}" "${2:-}" "${3:-}"; do
        if [ -z "${_tqt_text}" ]; then
            continue
        fi
        if printf '%s\n' "${_tqt_text}" | grep -iqE "(low quality|poor quality|nonsensical|incoherent|garbled|repetitive|repeating itself|lorem ipsum|placeholder)"; then
            return 0
        fi
        if printf '%s\n' "${_tqt_text}" | grep -oE '\b\w{8,}\b' | tr '[:upper:]' '[:lower:]' | sort | uniq -c | awk '$1 >= 6 {found=1} END {exit !found}'; then
            return 0
        fi
    done
    return 1
}

get_adaptive_profile_switch() {
    _gaps_strategy="${1}"
    _gaps_trigger="${2}"
    _gaps_current="${3:-}"

    case "${_gaps_strategy}:${_gaps_trigger}" in
        quality:resource)    _gaps_order="ultra pro lite" ;;
        quality:quality)     _gaps_order="lite pro ultra" ;;
        price:resource)      _gaps_order="ultra pro lite" ;;
        price:quality)       _gaps_order="lite pro ultra" ;;
        balanced:resource)   _gaps_order="pro lite" ;;
        balanced:quality)    _gaps_order="lite pro ultra" ;;
        *) echo ""; return ;;
    esac

    # Dynamic path: the current profile is a harness spec ("harness|tier")
    case "${_gaps_current}" in
        *\|*)
            _gaps_harness="${_gaps_current%%|*}"
            _gaps_tier="${_gaps_current#*|}"
            if [ -z "${_gaps_harness}" ]; then
                echo ""
                return
            fi
            _gaps_resolved=$(resolve_harness_name "${_gaps_harness}" || printf '')
            if [ -z "${_gaps_resolved}" ]; then
                echo ""
                return
            fi
            _gaps_harness="${_gaps_resolved}"
            # Restrict the strategy ladder to the tiers this harness actually
            # exposes so a 3-tier family can still step down (or up) instead of
            # stalling on a tier it does not have.
            _gaps_available=" $(harness_tiers "${_gaps_harness}" | tr '\n' ' ')"
            _gaps_effective=""
            for _gaps_item in ${_gaps_order}; do
                case "${_gaps_available}" in
                    *" ${_gaps_item} "*) _gaps_effective="${_gaps_effective} ${_gaps_item}" ;;
                esac
            done
            _gaps_next=""
            _gaps_found="false"
            for _gaps_item in ${_gaps_effective}; do
                if [ "${_gaps_found}" = "true" ]; then
                    _gaps_next="${_gaps_item}"
                    break
                fi
                if [ "${_gaps_item}" = "${_gaps_tier}" ]; then
                    _gaps_found="true"
                fi
            done
            if [ "${_gaps_found}" != "true" ]; then
                # The current tier is not part of this family: start at the top
                # of the ladder the family does expose.
                _gaps_next=$(printf '%s' "${_gaps_effective}" | awk '{print $1}')
            elif [ -z "${_gaps_next}" ]; then
                # Already at the end of the ladder: stay where we are.
                echo ""
                return
            fi
            _gaps_entry="$(harness_entry_by_tier "${_gaps_harness}" "${_gaps_next}" || true)"
            if [ -z "${_gaps_entry}" ]; then
                echo ""
                return
            fi
            echo "${_gaps_harness}|${_gaps_next}"
            return
            ;;
    esac
}

switch_adaptive_profile() {
    _sap_session="${1}"
    _sap_new="${2}"
    _sap_old="${3:-}"

    echo "[ADAPTIVE] Switching profile from '${_sap_old}' to '${_sap_new}'" >&2

    case "${_sap_new}" in
        *\|*)
            # Dynamic harness profile: resolve models straight from the catalog
            if ! set_profile_spec "${_sap_new}"; then
                echo "[ERROR] Unknown harness profile: ${_sap_new}" >&2
                return 1
            fi
            ensure_state_dir "${_sap_session}"
            # keep the session's current budget/limits when switching models
            _sap_cur_cfg=$(get_config "${_sap_session}")
            _sap_cur_mi=$(printf '%s\n' "${_sap_cur_cfg}" | jq -r '.maxIterations // empty' 2>/dev/null || echo "")
            _sap_cur_ib=$(printf '%s\n' "${_sap_cur_cfg}" | jq -r '.initialBackoff // empty' 2>/dev/null || echo "")
            _sap_cur_td=$(printf '%s\n' "${_sap_cur_cfg}" | jq -r '.throttleDelay // empty' 2>/dev/null || echo "")
            _sap_cur_mr=$(printf '%s\n' "${_sap_cur_cfg}" | jq -r '.maxRetries // empty' 2>/dev/null || echo "")
            set_config "${_sap_session}" "${_PS_WM}" "${_PS_WP}" "${_PS_RM}" "${_PS_RP}" "${_sap_cur_mi:-${MAX_ITERATIONS:-10}}" "true" "${_PS_AGENT}" "${_PS_AGENT}" "${WORK_GUIDELINES:-}" "${REVIEW_GUIDELINES:-}" "${_PS_MM}" "${_PS_MP}" "${_PS_AGENT}" "${_sap_cur_ib:-${HAHA_INITIAL_BACKOFF:-5}}" "${_sap_cur_td:-${HAHA_THROTTLE_DELAY:-0}}" "${_sap_cur_mr:-${HAHA_MAX_RETRIES:-3}}" "${DECISION_MODEL:-}" "${DECISION_PROVIDER:-}" "${DECISION_AGENT:-goose}" "${DECISION_STRATEGY:-goal-tree}" "${DECISION_SERVICE_PROVIDER:-}" "${DECISION_SERVICE_MODEL:-}" "${DECISION_SHIP_MIN_PROBABILITY:-0.95}" "${DECISION_REVISE_MIN_PROBABILITY:-0.80}" "${DECISION_TIMEOUT_SECONDS:-30}"
            ;;
        *)
            echo "[ERROR] Unknown harness profile: ${_sap_new} (expected <harness>|<tier>)" >&2
            return 1
            ;;
    esac

    _sap_cfg=$(get_config "${_sap_session}")

    _SAP_WM=$(printf '%s\n' "${_sap_cfg}" | jq -r '.workerModel // empty')
    _SAP_WP=$(printf '%s\n' "${_sap_cfg}" | jq -r '.workerProvider // empty')
    _SAP_WA=$(printf '%s\n' "${_sap_cfg}" | jq -r '.workerAgent // "goose"')
    _SAP_RM=$(printf '%s\n' "${_sap_cfg}" | jq -r '.reviewerModel // empty')
    _SAP_RP=$(printf '%s\n' "${_sap_cfg}" | jq -r '.reviewerProvider // empty')
    _SAP_RA=$(printf '%s\n' "${_sap_cfg}" | jq -r '.reviewerAgent // "goose"')
    _SAP_MM=$(printf '%s\n' "${_sap_cfg}" | jq -r '.monitorModel // empty')
    _SAP_MP=$(printf '%s\n' "${_sap_cfg}" | jq -r '.monitorProvider // empty')
    _SAP_MA=$(printf '%s\n' "${_sap_cfg}" | jq -r '.monitorAgent // "goose"')
    _SAP_MI=$(printf '%s\n' "${_sap_cfg}" | jq -r '.maxIterations // 10')
    _SAP_IB=$(printf '%s\n' "${_sap_cfg}" | jq -r '.initialBackoff // 5')
    _SAP_TD=$(printf '%s\n' "${_sap_cfg}" | jq -r '.throttleDelay // 0')
    _SAP_MR=$(printf '%s\n' "${_sap_cfg}" | jq -r '.maxRetries // 3')

    return 0
}

# =============================================================================
# TASK, WORK, REVIEW & STATUS MANAGEMENT
# =============================================================================
set_task() {
    _st_session="${1}"
    _st_task="${2}"
    ensure_state_dir "${_st_session}"
    _st_file="$(get_state_file "${_st_session}" "task.json")"
    jq -n --arg task "${_st_task}" --arg createdAt "$(date -Iseconds 2>/dev/null || date -u +"%Y-%m-%dT%H:%M:%SZ")" \
        '{task: $task, createdAt: $createdAt}' > "${_st_file}"
    rm -f "$(get_state_file "${_st_session}" "Haha-BLOCKED.md")"
}

get_task() {
    _gt_file="$(get_state_file "${1:-default}" "task.json")"
    if [ -f "${_gt_file}" ]; then
        cat "${_gt_file}"
    else
        echo ""
    fi
}

set_work() {
    _sw_session="${1}"
    _sw_work="${2}"
    _sw_summary="${3}"
    _sw_iter="${4}"
    ensure_state_dir "${_sw_session}"
    _sw_file="$(get_state_file "${_sw_session}" "work.json")"
    jq -n \
        --arg work "${_sw_work}" \
        --arg summary "${_sw_summary}" \
        --arg submittedAt "$(date -Iseconds 2>/dev/null || date -u +"%Y-%m-%dT%H:%M:%SZ")" \
        --argjson iteration "${_sw_iter}" \
        '{work: $work, summary: $summary, submittedAt: $submittedAt, iteration: $iteration}' > "${_sw_file}"
    echo '{"ok":true}' > "$(get_state_file "${_sw_session}" "work-complete.txt")"

    _sw_hist="$(get_state_dir "${_sw_session}")/history/iteration_${_sw_iter}"
    mkdir -p "${_sw_hist}"
    cp "${_sw_file}" "${_sw_hist}/work.json"
    _sw_out="$(get_state_file "${_sw_session}" "work.out")"
    if [ -f "${_sw_out}" ]; then
        cp "${_sw_out}" "${_sw_hist}/work.out"
    fi
}

get_work() {
    _gw_file="$(get_state_file "${1:-default}" "work.json")"
    if [ -f "${_gw_file}" ]; then
        cat "${_gw_file}"
    else
        echo ""
    fi
}

set_review() {
    _sr_session="${1}"
    _sr_decision="${2}"
    _sr_feedback="${3}"
    _sr_iter="${4}"
    ensure_state_dir "${_sr_session}"
    _sr_file="$(get_state_file "${_sr_session}" "review.json")"
    jq -n \
        --arg decision "${_sr_decision}" \
        --arg feedback "${_sr_feedback}" \
        --arg reviewedAt "$(date -Iseconds 2>/dev/null || date -u +"%Y-%m-%dT%H:%M:%SZ")" \
        --argjson iteration "${_sr_iter}" \
        '{decision: $decision, feedback: $feedback, reviewedAt: $reviewedAt, iteration: $iteration}' > "${_sr_file}"
    jq -n --arg decision "${_sr_decision}" '{decision: $decision}' > "$(get_state_file "${_sr_session}" "review-result.txt")"
    jq -n --arg feedback "${_sr_feedback}" '{feedback: $feedback}' > "$(get_state_file "${_sr_session}" "review-feedback.txt")"

    _sr_hist="$(get_state_dir "${_sr_session}")/history/iteration_${_sr_iter}"
    mkdir -p "${_sr_hist}"
    cp "${_sr_file}" "${_sr_hist}/review.json"
    _sr_out="$(get_state_file "${_sr_session}" "review.out")"
    if [ -f "${_sr_out}" ]; then
        cp "${_sr_out}" "${_sr_hist}/review.out"
    fi

    if [ "${_sr_decision}" = "REVISE" ]; then
        cleanup_for_next_iteration "${_sr_session}"
    fi
}

get_review() {
    _gr_file="$(get_state_file "${1:-default}" "review.json")"
    if [ -f "${_gr_file}" ]; then
        cat "${_gr_file}"
    else
        echo ""
    fi
}

get_review_result() {
    _grr_file="$(get_state_file "${1:-default}" "review-result.txt")"
    if [ -f "${_grr_file}" ]; then
        jq -r '.decision // empty' "${_grr_file}"
    else
        echo ""
    fi
}

get_feedback() {
    _gf_file="$(get_state_file "${1:-default}" "review-feedback.txt")"
    if [ -f "${_gf_file}" ]; then
        jq -r '.feedback // empty' "${_gf_file}"
    else
        echo ""
    fi
}

handle_decide() {
    _hd_id="${1}"
    _hd_params="${2:-"{}"}"
    _hd_session=$(printf '%s\n' "${_hd_params}" | jq -r '.sessionId // .session_id // "default"')
    _hd_task=$(printf '%s\n' "${_hd_params}" | jq -r '.task // empty')
    _hd_work=$(printf '%s\n' "${_hd_params}" | jq -r '.work // empty')
    _hd_summary=$(printf '%s\n' "${_hd_params}" | jq -r '.summary // empty')
    _hd_feedback=$(printf '%s\n' "${_hd_params}" | jq -r '.feedback // empty')
    _hd_iter=$(printf '%s\n' "${_hd_params}" | jq -r '.iteration // empty')
    if [ -z "${_hd_iter}" ]; then
        json_response "${_hd_id}" "" "$(mcp_error -32602 "iteration is required")"
        return
    fi

    _hd_cfg=$(get_config "${_hd_session}")
    _hd_dm=$(printf '%s\n' "${_hd_cfg}" | jq -r '.decisionModel // empty')
    _hd_dp=$(printf '%s\n' "${_hd_cfg}" | jq -r '.decisionProvider // empty')
    _hd_da=$(printf '%s\n' "${_hd_cfg}" | jq -r '.decisionAgent // "goose"')
    _hd_ds=$(printf '%s\n' "${_hd_cfg}" | jq -r '.decisionStrategy // "goal-tree"')

    _hd_out=$(call_llm_decision "${_hd_task}" "${_hd_work}" "${_hd_summary}" "${_hd_feedback}" "${_hd_iter}" "${_hd_session}" "${_hd_dm}" "${_hd_dp}" "${_hd_da}" "${_hd_ds}" "true")
    _hd_result=$(printf '%s\n' "${_hd_out}" | cut -d'|' -f1)
    _hd_reasoning=$(printf '%s\n' "${_hd_out}" | cut -d'|' -f2)
    _hd_child_nodes=$(printf '%s\n' "${_hd_out}" | cut -d'|' -f3)
    set_decision "${_hd_session}" "${_hd_result}" "${_hd_reasoning}" "${_hd_child_nodes}" "${_hd_iter}"

    _hd_status=$(get_status "${_hd_session}")
    _hd_res=$(jq -n \
        --arg decision "${_hd_result}" \
        --arg reasoning "${_hd_reasoning}" \
        --arg childNodes "${_hd_child_nodes}" \
        --argjson iteration "${_hd_iter}" \
        --argjson status "${_hd_status}" \
        '{success: true, decision: $decision, reasoning: $reasoning, childNodes: $childNodes, iteration: $iteration, status: $status}')
    json_response "${_hd_id}" "${_hd_res}"
}

# =============================================================================
# DECISION MODEL (goal tree node evaluation) - Bash
# =============================================================================

call_llm_decision() {
    _cd_task="${1}"
    _cd_work="${2}"
    _cd_summary="${3}"
    _cd_feedback="${4}"
    _cd_iter="${5}"
    _cd_session="${6}"
    _cd_model="${7:-}"
    _cd_prov="${8:-}"
    _cd_agent="${9:-goose}"
    _cd_strat="${10:-goal-tree}"
    _cd_existing="${11:-false}"

    if [ -z "${_cd_model}" ]; then
        _cd_cfg=$(get_config "${_cd_session}")
        if [ -n "${_cd_cfg}" ]; then
            _cd_model=$(printf '%s\n' "${_cd_cfg}" | jq -r '.decisionModel // empty')
        fi
        [ -z "${_cd_model}" ] && _cd_model="${WORKER_MODEL}"
    fi
    if [ -z "${_cd_prov}" ]; then
        _cd_cfg=$(get_config "${_cd_session}")
        if [ -n "${_cd_cfg}" ]; then
            _cd_prov=$(printf '%s\n' "${_cd_cfg}" | jq -r '.decisionProvider // empty')
        fi
        [ -z "${_cd_prov}" ] && _cd_prov="${WORKER_PROVIDER}"
    fi
    if [ -z "${_cd_agent}" ] || [ "${_cd_agent}" = "goose" ]; then
        _cd_agent="${DECISION_AGENT:-goose}"
    fi

    _cd_prompt="You are the DECISION MODEL in a Headless Agentic Harness Adapter iteration ${_cd_iter}.
Task: ${_cd_task}
"
    if [ -n "${_cd_work}" ]; then
        _cd_prompt="${_cd_prompt}
Worker's Work:
${_cd_work}
"
    fi
    if [ -n "${_cd_summary}" ]; then
        _cd_prompt="${_cd_prompt}
Worker's Summary: ${_cd_summary}
"
    fi
    if [ -n "${_cd_feedback}" ]; then
        _cd_prompt="${_cd_prompt}
Previous Reviewer Feedback: ${_cd_feedback}
"
    fi
    _cd_prompt="${_cd_prompt}
Evaluate the current goal-tree node for this task and decide one of:
  COMPLETE        - the task has completed; no further action needed
  REVISIT         - update the task; continue running with information from session/history
  INDETERMINATE   - insufficient information to decide; add child nodes to gather more information

Strategy: ${_cd_strat}

Output format:
DECISION: COMPLETE or REVISIT or INDETERMINATE
REASONING: [brief explanation]
CHILD_NODES: [if INDETERMINATE, list sub-tasks to gather info; otherwise empty]
"

    # All agents get per-session state directory management (parity with goose).
    _cd_state_dir="$(get_state_dir "${_cd_session}")"
    ensure_state_dir "${_cd_session}"
    _cd_push_dir="$(pwd)"
    cd "${_cd_state_dir}" || return 1

    _cd_out=""
    case "${_cd_agent}" in
        anthropic|claude)
            # claude --session-id requires a valid UUID; derive a stable one from
            # the arbitrary haha session id so create/resume stay consistent.
            _cd_claude_id="$(haha_session_uuid "${_cd_session}")"
            _cd_claude_flags="--model ${_cd_model} --print --permission-mode bypassPermissions"
            if [ -z "${_cd_session}" ]; then
                _cd_claude_flags="${_cd_claude_flags} --no-session-persistence"
            elif [ "${_cd_existing}" = "true" ]; then
                _cd_claude_flags="${_cd_claude_flags} --resume ${_cd_claude_id}"
            else
                _cd_claude_flags="${_cd_claude_flags} --session-id ${_cd_claude_id}"
            fi
            _cd_out=$(printf '%s' "${_cd_prompt}" | claude ${_cd_claude_flags} 2>/dev/null || true)
            ;;
        openai|codex)
            # See call_llm_worker: no --no-stream/--ask-for-approval on codex exec;
            # options precede `resume`, which self-heals unknown ids.
            if [ -z "${_cd_session}" ]; then
                _cd_out=$(printf '%s' "${_cd_prompt}" | codex exec --model ${_cd_model} --ephemeral --sandbox danger-full-access --dangerously-bypass-approvals-and-sandbox --dangerously-bypass-hook-trust 2>/dev/null || true)
            else
                _cd_out=$(printf '%s' "${_cd_prompt}" | codex exec --model ${_cd_model} --sandbox danger-full-access --dangerously-bypass-approvals-and-sandbox --dangerously-bypass-hook-trust resume ${_cd_session} 2>/dev/null || true)
            fi
            ;;
        google|gemini|antigravity|agy)
            # See call_llm_worker: stdin prompt, no -p/--format; --project is the
            # slug-addressable open-or-select path (agy conversation ids are internal).
            if [ -n "${_cd_session}" ]; then
                _cd_out=$(printf '%s' "${_cd_prompt}" | agy --model "${_cd_model}" --dangerously-skip-permissions --project "${_cd_session}" 2>/dev/null || true)
            else
                _cd_out=$(printf '%s' "${_cd_prompt}" | agy --model "${_cd_model}" --dangerously-skip-permissions 2>/dev/null || true)
            fi
            ;;
        copilot)
            # -p/--prompt requires the prompt as its value (piped stdin is only
            # treated as context), so the prompt is passed as the -p argument.
            if [ -n "${_cd_session}" ] && [ "${_cd_existing}" = "true" ]; then
                _cd_out=$(copilot -p "${_cd_prompt}" --yolo --silent "--resume=${_cd_session}" 2>/dev/null || true)
            elif [ -n "${_cd_session}" ]; then
                _cd_out=$(copilot -p "${_cd_prompt}" --yolo --silent "--name=${_cd_session}" 2>/dev/null || true)
            else
                _cd_out=$(copilot -p "${_cd_prompt}" --yolo --silent 2>/dev/null || true)
            fi
            ;;
        opencode)
            # --session continues the session or creates it when absent; ids
            # must start with "ses" (haha_opencode_session_id normalizes).
            _cd_oc_id="$(haha_opencode_session_id "${_cd_session}")"
            if [ -n "${_cd_oc_id}" ]; then
                _cd_out=$(opencode run --model ${_cd_model} --auto --session "${_cd_oc_id}" "${_cd_prompt}" 2>/dev/null || true)
            else
                _cd_out=$(opencode run --model ${_cd_model} --auto "${_cd_prompt}" 2>/dev/null || true)
            fi
            ;;
        oh-my-pi)
            # omp --session-id opens the existing session or starts one under it,
            # and requires a lowercase UUID.
            if [ -n "${_cd_session}" ]; then
                _cd_out=$(omp --model ${_cd_model} --print --auto-approve --approval-mode=yolo "--session-id=$(haha_session_uuid "${_cd_session}")" "${_cd_prompt}" 2>/dev/null || true)
            else
                _cd_out=$(omp --model ${_cd_model} --print --auto-approve --approval-mode=yolo --no-session "${_cd_prompt}" 2>/dev/null || true)
            fi
            ;;
        codewhale)
            # codewhale exec cannot start a session under a caller-supplied id
            # (--session-id/--resume are resume-only), so exec runs are stateless.
            _cd_out=$(codewhale exec --model ${_cd_model} --auto --permission-mode full-access "${_cd_prompt}" 2>/dev/null || true)
            ;;
        goose)
            _cd_params="task=${_cd_task} sessionId=${_cd_session} decisionStrategy=${_cd_strat}"
            [ -n "${_cd_work}" ] && _cd_params="${_cd_params} work=${_cd_work}"
            [ -n "${_cd_summary}" ] && _cd_params="${_cd_params} summary=${_cd_summary}"
            [ -n "${_cd_feedback}" ] && _cd_params="${_cd_params} feedback=${_cd_feedback}"
            _cd_args=(run --params "${_cd_params}")
            if [ "${_cd_session}" != "" ]; then
                if [ "${_cd_existing}" = "true" ]; then _cd_args+=(--resume); fi
                _cd_args+=(--name "${_cd_session}")
            else
                _cd_args+=(--no-session)
            fi
            _cd_args+=(--text "${_cd_prompt}")
            GOOSE_MODEL="${_cd_model}" GOOSE_PROVIDER="${_cd_prov}" goose "${_cd_args[@]}" 1>decision.out 2>/dev/null || true
            if [ -f decision.out ]; then _cd_out=$(cat decision.out); fi
            ;;
        *)
            cd "${_cd_push_dir}" || return 1
            echo "Error: Unknown agent ${_cd_agent}" >&2; return 1
            ;;
    esac

    cd "${_cd_push_dir}" || return 1
    printf '%s\n' "${_cd_out}"
}

parse_decision_output() {
    _pd_out="${1}"
    _pd_session="${2:-}"
    _pd_decision=""
    _pd_reasoning=""
    _pd_child_nodes=""

    _pd_decision=$(printf '%s\n' "${_pd_out}" | grep -iE '^DECISION:\s*' | sed -E 's/^DECISION:\s*//i' | tr '[:lower:]' '[:upper:]' | head -n1)
    case "${_pd_decision}" in
        COMPLETE|REVISIT|INDETERMINATE) ;;
        REVISE) _pd_decision="REVISIT" ;;
        *) _pd_decision="" ;;
    esac

    _pd_reasoning=$(printf '%s\n' "${_pd_out}" | sed -n '/^REASONING:/,/^CHILD_NODES:/p' | sed 's/^REASONING://' | sed '$d' | sed '/^$/d' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' | head -n1)
    _pd_child_nodes=$(printf '%s\n' "${_pd_out}" | sed -n '/^CHILD_NODES:/,$p' | sed 's/^CHILD_NODES://' | sed '/^$/d' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' | tr '\n' ';' | sed 's/;$//')

    printf '%s|%s|%s\n' "${_pd_decision}" "${_pd_reasoning}" "${_pd_child_nodes}"
}

set_decision() {
    _sd_session="${1}"
    _sd_decision="${2}"
    _sd_reasoning="${3}"
    _sd_child_nodes="${4}"
    _sd_iter="${5}"
    ensure_state_dir "${_sd_session}"
    _sd_file="$(get_state_file "${_sd_session}" "decision.json")"
    _sd_now="$(date -Iseconds 2>/dev/null || date -u +"%Y-%m-%dT%H:%M:%SZ")"
    jq -n \
        --arg decision "${_sd_decision}" \
        --arg reasoning "${_sd_reasoning}" \
        --arg childNodes "${_sd_child_nodes}" \
        --arg decidedAt "${_sd_now}" \
        --argjson iteration "${_sd_iter}" \
        '{decision: $decision, reasoning: $reasoning, childNodes: $childNodes, decidedAt: $decidedAt, iteration: $iteration}' > "${_sd_file}"
    printf '%s\n' "${_sd_decision}" > "$(get_state_file "${_sd_session}" "decision-result.txt")"
    printf '%s\n' "${_sd_reasoning}" > "$(get_state_file "${_sd_session}" "decision-reasoning.txt")"
    printf '%s\n' "${_sd_child_nodes}" > "$(get_state_file "${_sd_session}" "decision-child-nodes.txt")"
    _sd_hist="$(get_state_dir "${_sd_session}")/history/iteration_${_sd_iter}"
    mkdir -p "${_sd_hist}"
    cp "${_sd_file}" "${_sd_hist}/decision.json" 2>/dev/null || true
    _sd_out="$(get_state_file "${_sd_session}" "decision.out")"
    [ -f "${_sd_out}" ] && cp "${_sd_out}" "${_sd_hist}/decision.out" 2>/dev/null || true
}

get_decision() {
    _gd_session="${1:-default}"
    _gd_file="$(get_state_file "${_gd_session}" "decision.json")"
    [ -f "${_gd_file}" ] && cat "${_gd_file}" || printf ''
}

get_decision_result() {
    _gr_session="${1:-default}"
    _gr_file="$(get_state_file "${_gr_session}" "decision-result.txt")"
    [ -f "${_gr_file}" ] && cat "${_gr_file}" || printf ''
}

get_decision_reasoning() {
    _gr_session="${1:-default}"
    _gr_file="$(get_state_file "${_gr_session}" "decision-reasoning.txt")"
    [ -f "${_gr_file}" ] && cat "${_gr_file}" || printf ''
}

get_decision_child_nodes() {
    _gc_session="${1:-default}"
    _gc_file="$(get_state_file "${_gc_session}" "decision-child-nodes.txt")"
    [ -f "${_gc_file}" ] && cat "${_gc_file}" || printf ''
}

update_task_for_revisit() {
    _ut_session="${1}"
    _ut_task="${2}"
    _ut_reasoning="${3}"
    _ut_child_nodes="${4}"
    _ut_iter="${5}"
    ensure_state_dir "${_ut_session}"
    _ut_file="$(get_state_file "${_ut_session}" "task.json")"
    _ut_orig=""
    if [ -f "${_ut_file}" ]; then
        _ut_orig=$(jq -r '.task // empty' "${_ut_file}" 2>/dev/null || printf '')
    fi
    _ut_updated="${_ut_task}"
    _ut_updates=""
    [ -n "${_ut_reasoning}" ] && _ut_updates="${_ut_updates}Reasoning: ${_ut_reasoning}
"
    [ -n "${_ut_child_nodes}" ] && _ut_updates="${_ut_updates}Child Nodes (gather more info): ${_ut_child_nodes}
"
    if [ -n "${_ut_updates}" ]; then
        _ut_updated="${_ut_task}

--- Decision Model Updates (Iteration ${_ut_iter}) ---
${_ut_updates}"
    fi
    _ut_now="$(date -Iseconds 2>/dev/null || date -u +"%Y-%m-%dT%H:%M:%SZ")"
    jq -n \
        --arg task "${_ut_updated}" \
        --arg createdAt "${_ut_now}" \
        --arg updatedAt "${_ut_now}" \
        --arg originalTask "${_ut_orig}" \
        '{task: $task, createdAt: $createdAt, updatedAt: $updatedAt, originalTask: $originalTask}' > "${_ut_file}"
    printf '%s\n' "${_ut_updated}"
}

get_status() {
    _gs_session="${1:-default}"
    _gs_max_iter="${2:-10}"

    _gs_task=$(get_task "${_gs_session}")
    _gs_work=$(get_work "${_gs_session}")
    _gs_review=$(get_review "${_gs_session}")
    _gs_rev_res=$(get_review_result "${_gs_session}")
    _gs_feedback=$(get_feedback "${_gs_session}")
    _gs_cfg=$(get_config "${_gs_session}")

    _gs_blocked="false"
    if [ -f "$(get_state_file "${_gs_session}" "Haha-BLOCKED.md")" ]; then
        _gs_blocked="true"
    fi

    _gs_cm_val=$(validate_cross_model "${_gs_session}")

    _gs_phase="WORK"
    _gs_status="running"
    _gs_cur_iter=1

    if [ "${_gs_blocked}" = "true" ]; then
        _gs_phase="BLOCKED"
        _gs_status="blocked"
    elif [ "${_gs_rev_res}" = "SHIP" ]; then
        _gs_phase="COMPLETE"
        _gs_status="shipped"
        if [ -n "${_gs_work}" ]; then
            _gs_cur_iter=$(printf '%s\n' "${_gs_work}" | jq -r '.iteration // 1')
        fi
    elif [ "${_gs_rev_res}" = "REVISE" ]; then
        _gs_phase="WORK"
        _gs_status="revised"
        if [ -n "${_gs_work}" ]; then
            _gs_cur_iter=$(($(printf '%s\n' "${_gs_work}" | jq -r '.iteration // 1') + 1))
        fi
    elif [ -n "${_gs_work}" ]; then
        _gs_phase="REVIEW"
        _gs_status="running"
        _gs_cur_iter=$(printf '%s\n' "${_gs_work}" | jq -r '.iteration // 1')
    fi

    if [ "${_gs_cur_iter}" -gt "${_gs_max_iter}" ] && [ "${_gs_status}" = "running" ]; then
        _gs_status="max_iterations_reached"
        _gs_phase="COMPLETE"
    fi

    _gs_task_text=""
    _gs_created_at=""
    if [ -n "${_gs_task}" ]; then
        _gs_task_text=$(printf '%s\n' "${_gs_task}" | jq -r '.task // empty')
        _gs_created_at=$(printf '%s\n' "${_gs_task}" | jq -r '.createdAt // empty')
    fi

    _gs_work_sum=""
    if [ -n "${_gs_work}" ]; then
        _gs_work_sum=$(printf '%s\n' "${_gs_work}" | jq -r '.summary // empty')
    fi

    _gs_wm=""
    _gs_wp=""
    _gs_wa=""
    _gs_rm=""
    _gs_rp=""
    _gs_ra=""
    _gs_mm=""
    _gs_mp=""
    _gs_ma=""
    _gs_dm=""
    _gs_dp=""
    _gs_da=""
    _gs_ds=""
    _gs_last_decision=""
    _gs_last_decision_reasoning=""
    _gs_last_decision_child_nodes=""
    _gs_last_decision_iteration=""
    _gs_decision_service_provider=""
    _gs_decision_service_model=""
    _gs_decision_ship_min_probability=""
    _gs_decision_revise_min_probability=""
    _gs_decision_timeout_seconds=""

    # Decision provider layer (typed Decisions API) state
    _gs_decision_service_metadata="null"
    _gs_ds_meta=$(get_decision_service_metadata "${_gs_session}")
    if [ -n "${_gs_ds_meta}" ]; then
        _gs_decision_service_metadata="${_gs_ds_meta}"
    fi
    _gs_pending_hints="[]"
    _gs_hints=$(get_haha_hints "${_gs_session}")
    if [ -n "${_gs_hints}" ]; then
        _gs_pending_hints="${_gs_hints}"
    fi
    _gs_monitor_checkpoint="null"
    _gs_checkpoint=$(get_monitor_checkpoint "${_gs_session}")
    if [ -n "${_gs_checkpoint}" ]; then
        _gs_monitor_checkpoint="${_gs_checkpoint}"
        if [ "$(printf '%s' "${_gs_checkpoint}" | jq -r '.status // ""')" = "interrupted" ]; then
            _gs_phase="INTERRUPTED"
            _gs_status="interrupted"
        fi
    fi

    _gs_cm_enforced="true"
    _gs_cm_valid="true"
    _gs_cm_warn=""
    _gs_wg=""
    _gs_rg=""
    if [ -n "${_gs_cfg}" ]; then
        _gs_wm=$(printf '%s\n' "${_gs_cfg}" | jq -r '.workerModel // empty')
        _gs_wp=$(printf '%s\n' "${_gs_cfg}" | jq -r '.workerProvider // empty')
        _gs_wa=$(printf '%s\n' "${_gs_cfg}" | jq -r '.workerAgent // empty')
        _gs_rm=$(printf '%s\n' "${_gs_cfg}" | jq -r '.reviewerModel // empty')
        _gs_rp=$(printf '%s\n' "${_gs_cfg}" | jq -r '.reviewerProvider // empty')
        _gs_ra=$(printf '%s\n' "${_gs_cfg}" | jq -r '.reviewerAgent // empty')
        _gs_mm=$(printf '%s\n' "${_gs_cfg}" | jq -r '.monitorModel // empty')
        _gs_mp=$(printf '%s\n' "${_gs_cfg}" | jq -r '.monitorProvider // empty')
        _gs_ma=$(printf '%s\n' "${_gs_cfg}" | jq -r '.monitorAgent // empty')
    _gs_dm=$(printf '%s\n' "${_gs_cfg}" | jq -r '.decisionModel // empty')
    _gs_dp=$(printf '%s\n' "${_gs_cfg}" | jq -r '.decisionProvider // empty')
    _gs_da=$(printf '%s\n' "${_gs_cfg}" | jq -r '.decisionAgent // empty')
    _gs_ds=$(printf '%s\n' "${_gs_cfg}" | jq -r '.decisionStrategy // empty')
    _gs_decision_service_provider=$(printf '%s\n' "${_gs_cfg}" | jq -r '.decisionServiceProvider // empty')
    _gs_decision_service_model=$(printf '%s\n' "${_gs_cfg}" | jq -r '.decisionServiceModel // empty')
    _gs_decision_ship_min_probability=$(printf '%s\n' "${_gs_cfg}" | jq -r '.decisionShipMinProbability // empty')
    _gs_decision_revise_min_probability=$(printf '%s\n' "${_gs_cfg}" | jq -r '.decisionReviseMinProbability // empty')
    _gs_decision_timeout_seconds=$(printf '%s\n' "${_gs_cfg}" | jq -r '.decisionTimeoutSeconds // empty')
    _gs_decision_json=$(get_decision "${_gs_session}")
    if [ -n "${_gs_decision_json}" ]; then
        _gs_last_decision=$(printf '%s\n' "${_gs_decision_json}" | jq -r '.decision // empty')
        _gs_last_decision_reasoning=$(printf '%s\n' "${_gs_decision_json}" | jq -r '.reasoning // empty')
        _gs_last_decision_child_nodes=$(printf '%s\n' "${_gs_decision_json}" | jq -r '.childNodes // empty')
        _gs_last_decision_iteration=$(printf '%s\n' "${_gs_decision_json}" | jq -r '.iteration // empty')
    fi

        _gs_cm_enforced=$(printf '%s\n' "${_gs_cfg}" | jq -r '.crossModelReviewEnforced // true')
        _gs_cm_valid=$(printf '%s\n' "${_gs_cm_val}" | jq -r '.valid // true')
        _gs_cm_warn=$(printf '%s\n' "${_gs_cm_val}" | jq -r '.warning // empty')
        _gs_wg=$(printf '%s\n' "${_gs_cfg}" | jq -r '.workGuidelines // empty')
        _gs_rg=$(printf '%s\n' "${_gs_cfg}" | jq -r '.reviewGuidelines // empty')
    fi

    jq -n \
        --arg sessionId "${_gs_session}" \
        --argjson currentIteration "${_gs_cur_iter}" \
        --argjson maxIterations "${_gs_max_iter}" \
        --arg phase "${_gs_phase}" \
        --arg status "${_gs_status}" \
        --arg task "${_gs_task_text}" \
        --arg lastWorkSummary "${_gs_work_sum}" \
        --arg lastFeedback "${_gs_feedback}" \
        --arg createdAt "${_gs_created_at}" \
        --arg updatedAt "$(date -Iseconds 2>/dev/null || date -u +"%Y-%m-%dT%H:%M:%SZ")" \
        --arg workerModel "${_gs_wm}" \
        --arg workerProvider "${_gs_wp}" \
        --arg workerAgent "${_gs_wa}" \
        --arg reviewerModel "${_gs_rm}" \
        --arg reviewerProvider "${_gs_rp}" \
        --arg reviewerAgent "${_gs_ra}" \
        --arg monitorModel "${_gs_mm}" \
        --arg monitorProvider "${_gs_mp}" \
        --arg monitorAgent "${_gs_ma}" \
        --argjson crossModelEnforced "${_gs_cm_enforced}" \
        --argjson crossModelValid "${_gs_cm_valid}" \
        --arg crossModelWarning "${_gs_cm_warn}" \
        --arg workGuidelines "${_gs_wg}" \
        --arg reviewGuidelines "${_gs_rg}" \
        --arg decisionModel "${_gs_dm}" \
        --arg decisionProvider "${_gs_dp}" \
        --arg decisionAgent "${_gs_da}" \
        --arg decisionStrategy "${_gs_ds}" \
        --arg lastDecision "${_gs_last_decision}" \
        --arg lastDecisionReasoning "${_gs_last_decision_reasoning}" \
        --arg lastDecisionChildNodes "${_gs_last_decision_child_nodes}" \
        --arg lastDecisionIteration "${_gs_last_decision_iteration}" \
        --arg decisionServiceProvider "${_gs_decision_service_provider}" \
        --arg decisionServiceModel "${_gs_decision_service_model}" \
        --arg decisionShipMinProbability "${_gs_decision_ship_min_probability}" \
        --arg decisionReviseMinProbability "${_gs_decision_revise_min_probability}" \
        --arg decisionTimeoutSeconds "${_gs_decision_timeout_seconds}" \
        --argjson lastDecisionService "${_gs_decision_service_metadata}" \
        --argjson pendingHints "${_gs_pending_hints}" \
        --argjson monitorCheckpoint "${_gs_monitor_checkpoint}" \
        '{
            sessionId: $sessionId,
            currentIteration: $currentIteration,
            maxIterations: $maxIterations,
            phase: $phase,
            status: $status,
            task: (if $task == "" then null else $task end),
            lastWorkSummary: (if $lastWorkSummary == "" then null else $lastWorkSummary end),
            lastFeedback: (if $lastFeedback == "" then null else $lastFeedback end),
            createdAt: (if $createdAt == "" then null else $createdAt end),
            updatedAt: $updatedAt,
            workerModel: (if $workerModel == "" then null else $workerModel end),
            workerProvider: (if $workerProvider == "" then null else $workerProvider end),
            workerAgent: (if $workerAgent == "" then null else $workerAgent end),
            reviewerModel: (if $reviewerModel == "" then null else $reviewerModel end),
            reviewerProvider: (if $reviewerProvider == "" then null else $reviewerProvider end),
            reviewerAgent: (if $reviewerAgent == "" then null else $reviewerAgent end),
            monitorModel: (if $monitorModel == "" then null else $monitorModel end),
            monitorProvider: (if $monitorProvider == "" then null else $monitorProvider end),
            monitorAgent: (if $monitorAgent == "" then null else $monitorAgent end),
            decisionModel: (if $decisionModel == "" then null else $decisionModel end),
            decisionProvider: (if $decisionProvider == "" then null else $decisionProvider end),
            decisionAgent: (if $decisionAgent == "" then null else $decisionAgent end),
            decisionStrategy: (if $decisionStrategy == "" then null else $decisionStrategy end),
            decisionServiceProvider: (if $decisionServiceProvider == "" then null else $decisionServiceProvider end),
            decisionServiceModel: (if $decisionServiceModel == "" then null else $decisionServiceModel end),
            decisionShipMinProbability: (if $decisionShipMinProbability == "" then null else $decisionShipMinProbability end),
            decisionReviseMinProbability: (if $decisionReviseMinProbability == "" then null else $decisionReviseMinProbability end),
            decisionTimeoutSeconds: (if $decisionTimeoutSeconds == "" then null else $decisionTimeoutSeconds end),
            lastDecisionService: $lastDecisionService,
            pendingHints: $pendingHints,
            monitorCheckpoint: $monitorCheckpoint,
            lastDecision: (if $lastDecision == "" then null else $lastDecision end),
            lastDecisionReasoning: (if $lastDecisionReasoning == "" then null else $lastDecisionReasoning end),
            lastDecisionChildNodes: (if $lastDecisionChildNodes == "" then null else $lastDecisionChildNodes end),
            lastDecisionIteration: (if $lastDecisionIteration == "" then null else $lastDecisionIteration end),
            crossModelReviewEnforced: $crossModelEnforced,
            crossModelReviewValid: $crossModelValid,
            crossModelReviewWarning: (if $crossModelWarning == "" then null else $crossModelWarning end),
            workGuidelines: (if $workGuidelines == "" then null else $workGuidelines end),
            reviewGuidelines: (if $reviewGuidelines == "" then null else $reviewGuidelines end)
        }'
}

cleanup_for_next_iteration() {
    _cfni_session="${1}"
    rm -f "$(get_state_file "${_cfni_session}" "work-complete.txt")"
    rm -f "$(get_state_file "${_cfni_session}" "review-result.txt")"
    rm -f "$(get_state_file "${_cfni_session}" "review-feedback.txt")"
    rm -f "$(get_state_file "${_cfni_session}" "work.json")"
    rm -f "$(get_state_file "${_cfni_session}" "review.json")"
    rm -f "$(get_state_file "${_cfni_session}" "work.out")"
    rm -f "$(get_state_file "${_cfni_session}" "review.out")"
}

reset_session() {
    _rs_dir=$(get_state_dir "${1}")
    if [ -d "${_rs_dir}" ]; then
        rm -rf "${_rs_dir}"
    fi
    # Remove the adapter log artifacts that belong to this session.
    _rs_log_dir="${HAHA_STATE_BASE}/adapter-logs"
    if [ -d "${_rs_log_dir}" ]; then
        rm -f "${_rs_log_dir}/${1}.log" "${_rs_log_dir}/${1}.pid" 2>/dev/null || true
        find "${_rs_log_dir}" -maxdepth 1 -type f -name "${1}-*.log" -delete 2>/dev/null || true
    fi
    unset _rs_log_dir
}

block_iteration() {
    ensure_state_dir "${1}"
    echo "${2}" > "$(get_state_file "${1}" "Haha-BLOCKED.md")"
}

# =============================================================================
# ORCHESTRATION FUNCTIONS (CLI mode & Monitoring Agent)
# =============================================================================
call_llm_worker() {
    _clw_task="$1"
    _clw_feedback="$2"
    _clw_iter="$3"
    _clw_session="$4"
    _clw_wm="$5"
    _clw_wp="$6"
    _clw_wa="$7"
    _clw_wg="$8"
    _clw_existing="${9:-false}"
    _clw_hints="${10:-}"

    _clw_prompt="You are the WORKER in a Headless Agentic Harness Adapter iteration ${_clw_iter}.

Task: ${_clw_task}"

    if [ -n "${_clw_hints}" ]; then
        _clw_prompt="${_clw_prompt}

HINTS (from the monitor stage - follow them):
${_clw_hints}"
    fi

    if [ -n "${_clw_feedback}" ]; then
        _clw_prompt="${_clw_prompt}

Previous feedback from reviewer: ${_clw_feedback}

Please revise your work based on this feedback."
    fi

    _clw_prompt="${_clw_prompt}

Provide your complete work output and a brief summary.
Output format:
WORK:
[your complete work here]

SUMMARY:
[brief summary of what you did]"

    # All agents get per-session state directory management (parity with goose).
    ensure_state_dir "${_clw_session}"
    _clw_state_dir="$(get_state_dir "${_clw_session}")"
    _clw_push_dir="$(pwd)"
    cd "${_clw_state_dir}" || return 1

    case "${_clw_wa}" in
        anthropic|claude)
            # claude --session-id requires a valid UUID; derive a stable one from
            # the arbitrary haha session id so create/resume stay consistent.
            _clw_claude_id="$(haha_session_uuid "${_clw_session}")"
            _clw_claude_flags="--model ${_clw_wm} --print --permission-mode bypassPermissions"
            if [ -z "${_clw_session}" ]; then
                _clw_claude_flags="${_clw_claude_flags} --no-session-persistence"
            elif [ "${_clw_existing}" = "true" ]; then
                _clw_claude_flags="${_clw_claude_flags} --resume ${_clw_claude_id}"
            else
                _clw_claude_flags="${_clw_claude_flags} --session-id ${_clw_claude_id}"
            fi
            execute_llm_with_retry "WORKER" "${_clw_session}" sh -c "echo $(json_escape "${_clw_prompt}") | claude ${_clw_claude_flags} 2>/dev/null"
            ;;
        openai|codex)
            # codex exec has no --no-stream or --ask-for-approval flags, and exec
            # options must precede the `resume` subcommand. `resume <id>` starts a
            # new session when the id is unknown, so it is safe for both new and
            # existing sessions.
            if [ -z "${_clw_session}" ]; then
                execute_llm_with_retry "WORKER" "${_clw_session}" sh -c "echo $(json_escape "${_clw_prompt}") | codex exec --model ${_clw_wm} --ephemeral --sandbox danger-full-access --dangerously-bypass-approvals-and-sandbox --dangerously-bypass-hook-trust 2>/dev/null"
            else
                execute_llm_with_retry "WORKER" "${_clw_session}" sh -c "echo $(json_escape "${_clw_prompt}") | codex exec --model ${_clw_wm} --sandbox danger-full-access --dangerously-bypass-approvals-and-sandbox --dangerously-bypass-hook-trust resume ${_clw_session} 2>/dev/null"
            fi
            ;;
        google|gemini|antigravity|agy)
            # agy reads the prompt from stdin in print mode: bare -p would swallow
            # the next flag as its value, and there is no --format flag (text is
            # the default output). --conversation requires an internal agy
            # conversation id the harness does not track, so sessions are
            # addressed with --project (selects or creates the project).
            _clw_agy_flags="--model \"${_clw_wm}\" --dangerously-skip-permissions"
            if [ -n "${_clw_session}" ]; then
                _clw_agy_flags="${_clw_agy_flags} --project \"${_clw_session}\""
            fi
            execute_llm_with_retry "WORKER" "${_clw_session}" sh -c "echo $(json_escape "${_clw_prompt}") | agy ${_clw_agy_flags} 2>/dev/null"
            ;;
        copilot)
            # -p/--prompt requires the prompt as its value (piped stdin is only
            # treated as context), so the prompt is passed as the -p argument.
            if [ -n "${_clw_session}" ] && [ "${_clw_existing}" = "true" ]; then
                execute_llm_with_retry "WORKER" "${_clw_session}" copilot -p "${_clw_prompt}" --yolo --silent "--resume=${_clw_session}"
            elif [ -n "${_clw_session}" ]; then
                execute_llm_with_retry "WORKER" "${_clw_session}" copilot -p "${_clw_prompt}" --yolo --silent "--name=${_clw_session}"
            else
                execute_llm_with_retry "WORKER" "${_clw_session}" copilot -p "${_clw_prompt}" --yolo --silent
            fi
            ;;
        opencode)
            # --session continues the session or creates it when absent; ids
            # must start with "ses" (haha_opencode_session_id normalizes).
            _clw_oc_id="$(haha_opencode_session_id "${_clw_session}")"
            if [ -n "${_clw_oc_id}" ]; then
                execute_llm_with_retry "WORKER" "${_clw_session}" opencode run --model ${_clw_wm} --auto --session "${_clw_oc_id}" "${_clw_prompt}"
            else
                execute_llm_with_retry "WORKER" "${_clw_session}" opencode run --model ${_clw_wm} --auto "${_clw_prompt}"
            fi
            ;;
        oh-my-pi)
            # omp --session-id opens the existing session or starts one under it,
            # and requires a lowercase UUID.
            if [ -n "${_clw_session}" ]; then
                execute_llm_with_retry "WORKER" "${_clw_session}" omp --model ${_clw_wm} --print --auto-approve --approval-mode=yolo "--session-id=$(haha_session_uuid "${_clw_session}")" "${_clw_prompt}"
            else
                execute_llm_with_retry "WORKER" "${_clw_session}" omp --model ${_clw_wm} --print --auto-approve --approval-mode=yolo --no-session "${_clw_prompt}"
            fi
            ;;
        codewhale)
            # codewhale exec cannot start a session under a caller-supplied id
            # (--session-id/--resume are resume-only), so exec runs are
            # stateless; codewhale persists its own session ids for
            # `codewhale resume` / `codewhale receipts`.
            execute_llm_with_retry "WORKER" "${_clw_session}" codewhale exec --model ${_clw_wm} --auto --permission-mode full-access "${_clw_prompt}" 2>/dev/null
            ;;
        goose)
            _clw_params="task=${_clw_task} sessionId=${_clw_session}"
            if [ -n "${_clw_feedback}" ]; then
                _clw_params="${_clw_params} feedback=${_clw_feedback}"
            fi
            set -- run
            if [ -n "${_clw_wg}" ] && [ -f "${_clw_wg}" ]; then
                set -- "$@" --recipe "${_clw_wg}"
            fi
            set -- "$@" --params "${_clw_params}"
            if [ -n "${_clw_session}" ]; then
                if [ "${_clw_existing}" = "true" ]; then
                    set -- "$@" --resume
                fi
                set -- "$@" --name "${_clw_session}"
            else
                set -- "$@" --no-session
            fi
            set -- "$@" --text "${_clw_prompt}"

            execute_llm_with_retry "WORKER" "${_clw_session}" env GOOSE_MODEL="${_clw_wm}" GOOSE_PROVIDER="${_clw_wp}" goose "$@"
            ;;
        *)
            cd "${_clw_push_dir}" || return 1
            echo "Error: Unknown agent ${_clw_wa}" >&2
            return 1
            ;;
    esac

    cd "${_clw_push_dir}" || return 1
}

call_llm_reviewer() {
    _clr_task="$1"
    _clr_work="$2"
    _clr_summary="$3"
    _clr_iter="$4"
    _clr_session="$5"
    _clr_rm="$6"
    _clr_rp="$7"
    _clr_ra="$8"
    _clr_rg="$9"
    _clr_existing="${10:-false}"
    _clr_hints="${11:-}"
    _clr_forced="${12:-}"

    _clr_prompt="You are the REVIEWER in a Headless Agentic Harness Adapter iteration ${_clr_iter}.

Original Task: ${_clr_task}

Worker's Work:
${_clr_work}

Worker's Summary: ${_clr_summary}"

    if [ -n "${_clr_hints}" ]; then
        _clr_prompt="${_clr_prompt}

HINTS (from the monitor stage - take them into account):
${_clr_hints}"
    fi

    if [ "${_clr_forced}" = "REVISE" ]; then
        _clr_prompt="${_clr_prompt}

A typed decision provider determined that this work REQUIRES REVISION.
Your job is to produce the actionable feedback the worker needs.
You MUST identify the concrete failed acceptance criteria and produce non-empty FEEDBACK.

Output format:
DECISION: REVISE
FEEDBACK: [specific, actionable feedback]"
    elif [ "${_clr_forced}" = "SHIP" ]; then
        _clr_prompt="${_clr_prompt}

A typed decision provider judged this work SHIP. Independently confirm that result.
If any requirement remains incomplete or incorrect, answer REVISE with specific, actionable feedback instead.

Output format:
DECISION: SHIP or REVISE
FEEDBACK: [your feedback, or empty if SHIP]"
    else
        _clr_prompt="${_clr_prompt}

Review this work thoroughly. Decide: SHIP (work is complete and correct) or REVISE (needs changes).
If REVISE, provide specific, actionable feedback for the worker.

Output format:
DECISION: SHIP or REVISE
FEEDBACK: [your feedback, or empty if SHIP]"
    fi

    # All agents get per-session state directory management (parity with goose).
    ensure_state_dir "${_clr_session}"
    _clr_state_dir="$(get_state_dir "${_clr_session}")"
    _clr_push_dir="$(pwd)"
    cd "${_clr_state_dir}" || return 1

    case "${_clr_ra}" in
        anthropic|claude)
            # claude --session-id requires a valid UUID; derive a stable one from
            # the arbitrary haha session id so create/resume stay consistent.
            _clr_claude_id="$(haha_session_uuid "${_clr_session}")"
            _clr_claude_flags="--model ${_clr_rm} --print --permission-mode bypassPermissions"
            if [ -z "${_clr_session}" ]; then
                _clr_claude_flags="${_clr_claude_flags} --no-session-persistence"
            elif [ "${_clr_existing}" = "true" ]; then
                _clr_claude_flags="${_clr_claude_flags} --resume ${_clr_claude_id}"
            else
                _clr_claude_flags="${_clr_claude_flags} --session-id ${_clr_claude_id}"
            fi
            execute_llm_with_retry "REVIEWER" "${_clr_session}" sh -c "echo $(json_escape "${_clr_prompt}") | claude ${_clr_claude_flags} 2>/dev/null"
            ;;
        openai|codex)
            # See call_llm_worker: no --no-stream/--ask-for-approval on codex exec;
            # options precede `resume`, which self-heals unknown ids.
            if [ -z "${_clr_session}" ]; then
                execute_llm_with_retry "REVIEWER" "${_clr_session}" sh -c "echo $(json_escape "${_clr_prompt}") | codex exec --model ${_clr_rm} --ephemeral --sandbox danger-full-access --dangerously-bypass-approvals-and-sandbox --dangerously-bypass-hook-trust 2>/dev/null"
            else
                execute_llm_with_retry "REVIEWER" "${_clr_session}" sh -c "echo $(json_escape "${_clr_prompt}") | codex exec --model ${_clr_rm} --sandbox danger-full-access --dangerously-bypass-approvals-and-sandbox --dangerously-bypass-hook-trust resume ${_clr_session} 2>/dev/null"
            fi
            ;;
        google|gemini|antigravity|agy)
            # See call_llm_worker: stdin prompt, no -p/--format; --project is the
            # slug-addressable open-or-select path (agy conversation ids are internal).
            _clr_agy_flags="--model \"${_clr_rm}\" --dangerously-skip-permissions"
            if [ -n "${_clr_session}" ]; then
                _clr_agy_flags="${_clr_agy_flags} --project \"${_clr_session}\""
            fi
            execute_llm_with_retry "REVIEWER" "${_clr_session}" sh -c "echo $(json_escape "${_clr_prompt}") | agy ${_clr_agy_flags} 2>/dev/null"
            ;;
        copilot)
            # -p/--prompt requires the prompt as its value (piped stdin is only
            # treated as context), so the prompt is passed as the -p argument.
            if [ -n "${_clr_session}" ] && [ "${_clr_existing}" = "true" ]; then
                execute_llm_with_retry "REVIEWER" "${_clr_session}" copilot -p "${_clr_prompt}" --yolo --silent "--resume=${_clr_session}"
            elif [ -n "${_clr_session}" ]; then
                execute_llm_with_retry "REVIEWER" "${_clr_session}" copilot -p "${_clr_prompt}" --yolo --silent "--name=${_clr_session}"
            else
                execute_llm_with_retry "REVIEWER" "${_clr_session}" copilot -p "${_clr_prompt}" --yolo --silent
            fi
            ;;
        opencode)
            # --session continues the session or creates it when absent; ids
            # must start with "ses" (haha_opencode_session_id normalizes).
            _clr_oc_id="$(haha_opencode_session_id "${_clr_session}")"
            if [ -n "${_clr_oc_id}" ]; then
                execute_llm_with_retry "REVIEWER" "${_clr_session}" opencode run --model ${_clr_rm} --auto --session "${_clr_oc_id}" "${_clr_prompt}"
            else
                execute_llm_with_retry "REVIEWER" "${_clr_session}" opencode run --model ${_clr_rm} --auto "${_clr_prompt}"
            fi
            ;;
        oh-my-pi)
            # omp --session-id opens the existing session or starts one under it,
            # and requires a lowercase UUID.
            if [ -n "${_clr_session}" ]; then
                execute_llm_with_retry "REVIEWER" "${_clr_session}" omp --model ${_clr_rm} --print --auto-approve --approval-mode=yolo "--session-id=$(haha_session_uuid "${_clr_session}")" "${_clr_prompt}"
            else
                execute_llm_with_retry "REVIEWER" "${_clr_session}" omp --model ${_clr_rm} --print --auto-approve --approval-mode=yolo --no-session "${_clr_prompt}"
            fi
            ;;
        codewhale)
            # codewhale exec cannot start a session under a caller-supplied id
            # (--session-id/--resume are resume-only), so exec runs are stateless.
            execute_llm_with_retry "REVIEWER" "${_clr_session}" codewhale exec --model ${_clr_rm} --auto --permission-mode full-access "${_clr_prompt}" 2>/dev/null
            ;;
        goose)
            set -- run
            if [ -n "${_clr_rg}" ] && [ -f "${_clr_rg}" ]; then
                set -- "$@" --recipe "${_clr_rg}"
            fi
            set -- "$@" --params "task=${_clr_task} work=${_clr_work} summary=${_clr_summary} sessionId=${_clr_session}"
            if [ -n "${_clr_session}" ]; then
                if [ "${_clr_existing}" = "true" ]; then
                    set -- "$@" --resume
                fi
                set -- "$@" --name "${_clr_session}"
            else
                set -- "$@" --no-session
            fi
            set -- "$@" --text "${_clr_prompt}"

            execute_llm_with_retry "REVIEWER" "${_clr_session}" env GOOSE_MODEL="${_clr_rm}" GOOSE_PROVIDER="${_clr_rp}" goose "$@"
            ;;
        *)
            cd "${_clr_push_dir}" || return 1
            echo "Error: Unknown agent ${_clr_ra}" >&2
            return 1
            ;;
    esac

    cd "${_clr_push_dir}" || return 1
}

call_llm_monitor() {
    _clm_prompt="$1"
    _clm_session="${2:-}"
    _clm_mm="${3:-${MONITOR_MODEL}}"
    _clm_mp="${4:-${MONITOR_PROVIDER}}"
    _clm_ma="${5:-${MONITOR_AGENT}}"

    if [ -z "${_clm_mm}" ]; then _clm_mm="${WORKER_MODEL}"; fi
    if [ -z "${_clm_mp}" ]; then _clm_mp="${WORKER_PROVIDER}"; fi
    if [ -z "${_clm_ma}" ]; then _clm_ma="${WORKER_AGENT}"; fi

    # All agents get per-session state directory management (parity with goose).
    ensure_state_dir "${_clm_session}"
    _clm_state_dir="$(get_state_dir "${_clm_session}")"
    _clm_push_dir="$(pwd)"
    cd "${_clm_state_dir}" || return 1

    case "${_clm_ma}" in
        anthropic|claude)
            # Monitor runs after the worker in each iteration, so the claude
            # session (under the derived UUID) already exists and --resume
            # continues it.
            _clm_claude_id="$(haha_session_uuid "${_clm_session}")"
            _clm_claude_flags="--model ${_clm_mm} --print --permission-mode bypassPermissions"
            if [ -z "${_clm_session}" ]; then
                _clm_claude_flags="${_clm_claude_flags} --no-session-persistence"
            else
                _clm_claude_flags="${_clm_claude_flags} --resume ${_clm_claude_id}"
            fi
            execute_llm_with_retry "MONITOR" "${_clm_session}" sh -c "echo $(json_escape "${_clm_prompt}") | claude ${_clm_claude_flags} 2>/dev/null"
            ;;
        openai|codex)
            # See call_llm_worker: no --no-stream/--ask-for-approval on codex exec;
            # options precede `resume`, which self-heals unknown ids.
            if [ -z "${_clm_session}" ]; then
                execute_llm_with_retry "MONITOR" "${_clm_session}" sh -c "echo $(json_escape "${_clm_prompt}") | codex exec --model ${_clm_mm} --ephemeral --sandbox danger-full-access --dangerously-bypass-approvals-and-sandbox --dangerously-bypass-hook-trust 2>/dev/null"
            else
                execute_llm_with_retry "MONITOR" "${_clm_session}" sh -c "echo $(json_escape "${_clm_prompt}") | codex exec --model ${_clm_mm} --sandbox danger-full-access --dangerously-bypass-approvals-and-sandbox --dangerously-bypass-hook-trust resume ${_clm_session} 2>/dev/null"
            fi
            ;;
        google|gemini|antigravity|agy)
            # See call_llm_worker: stdin prompt, no -p/--format; --project is the
            # slug-addressable open-or-select path (agy conversation ids are internal).
            _clm_agy_flags="--model \"${_clm_mm}\" --dangerously-skip-permissions"
            if [ -n "${_clm_session}" ]; then
                _clm_agy_flags="${_clm_agy_flags} --project \"${_clm_session}\""
            fi
            execute_llm_with_retry "MONITOR" "${_clm_session}" sh -c "echo $(json_escape "${_clm_prompt}") | agy ${_clm_agy_flags} 2>/dev/null"
            ;;
        copilot)
            # -p/--prompt requires the prompt as its value (piped stdin is only
            # treated as context), so the prompt is passed as the -p argument.
            if [ -n "${_clm_session}" ]; then
                execute_llm_with_retry "MONITOR" "${_clm_session}" copilot -p "${_clm_prompt}" --yolo --silent "--name=${_clm_session}"
            else
                execute_llm_with_retry "MONITOR" "${_clm_session}" copilot -p "${_clm_prompt}" --yolo --silent
            fi
            ;;
        opencode)
            # --session continues the session or creates it when absent; ids
            # must start with "ses" (haha_opencode_session_id normalizes).
            _clm_oc_id="$(haha_opencode_session_id "${_clm_session}")"
            if [ -n "${_clm_oc_id}" ]; then
                execute_llm_with_retry "MONITOR" "${_clm_session}" opencode run --model ${_clm_mm} --auto --session "${_clm_oc_id}" "${_clm_prompt}"
            else
                execute_llm_with_retry "MONITOR" "${_clm_session}" opencode run --model ${_clm_mm} --auto "${_clm_prompt}"
            fi
            ;;
        oh-my-pi)
            # omp --session-id opens the existing session or starts one under it,
            # and requires a lowercase UUID.
            if [ -n "${_clm_session}" ]; then
                execute_llm_with_retry "MONITOR" "${_clm_session}" omp --model ${_clm_mm} --print --auto-approve --approval-mode=yolo "--session-id=$(haha_session_uuid "${_clm_session}")" "${_clm_prompt}"
            else
                execute_llm_with_retry "MONITOR" "${_clm_session}" omp --model ${_clm_mm} --print --auto-approve --approval-mode=yolo --no-session "${_clm_prompt}"
            fi
            ;;
        codewhale)
            # codewhale exec cannot start a session under a caller-supplied id
            # (--session-id/--resume are resume-only), so exec runs are stateless.
            execute_llm_with_retry "MONITOR" "${_clm_session}" codewhale exec --model ${_clm_mm} --auto --permission-mode full-access "${_clm_prompt}" 2>/dev/null
            ;;
        goose)
            if [ -z "${_clm_session}" ]; then
                execute_llm_with_retry "MONITOR" "${_clm_session}" env GOOSE_MODEL="${_clm_mm}" GOOSE_PROVIDER="${_clm_mp}" goose run --no-session --text "${_clm_prompt}"
            else
                execute_llm_with_retry "MONITOR" "${_clm_session}" env GOOSE_MODEL="${_clm_mm}" GOOSE_PROVIDER="${_clm_mp}" goose run --name "${_clm_session}" --text "${_clm_prompt}"
            fi
            ;;
        *)
            cd "${_clm_push_dir}" || return 1
            execute_llm_with_retry "MONITOR" "${_clm_session}" sh -c "echo $(json_escape "${_clm_prompt}") | codex exec --model ${_clm_mm} --sandbox danger-full-access --dangerously-bypass-approvals-and-sandbox"
            ;;
    esac

    cd "${_clm_push_dir}" || return 1
}

parse_worker_output() {
    _pwo_output="$1"
    _pwo_session="${2:-}"
    _pwo_mm="${3:-}"
    _pwo_mp="${4:-}"
    _pwo_ma="${5:-}"
    _pwo_file="${6:-}"

    _pwo_work=""
    _pwo_summary=""

    if [ "${_pwo_output#*WORK:}" != "${_pwo_output}" ]; then
        _pwo_work=$(printf '%s\n' "${_pwo_output}" | awk '/^WORK:/{flag=1; next} /^SUMMARY:/{flag=0} flag')
    fi
    if [ "${_pwo_output#*SUMMARY:}" != "${_pwo_output}" ]; then
        _pwo_summary=$(printf '%s\n' "${_pwo_output}" | awk '/^SUMMARY:/{flag=1; next} flag')
    fi

    if [ -z "${_pwo_work}" ] || [ -z "${_pwo_summary}" ]; then
        echo "  Regex parsing failed for worker output, consulting Monitor LLM..." >&2
        if [ "${_pwo_ma}" = "goose" ] && [ -n "${_pwo_file}" ] && [ -f "${_pwo_file}" ]; then
            _pwo_mprompt="Read the file at '${_pwo_file}' then extract the WORK and SUMMARY sections from its content.

If the agent created or modified files, include the file paths and key content in WORK.
Summarize what was accomplished in SUMMARY.

Output format:
WORK:
[extracted work content]

SUMMARY:
[one-line summary]"
        else
            _pwo_mprompt="Extract the WORK and SUMMARY sections from the following raw agent output.

If the agent created or modified files, include the file paths and key content in WORK.
Summarize what was accomplished in SUMMARY.

Output format:
WORK:
[extracted work content]

SUMMARY:
[one-line summary]

---
${_pwo_output}"
        fi

        _pwo_mresp=$(call_llm_monitor "${_pwo_mprompt}" "${_pwo_session}" "${_pwo_mm}" "${_pwo_mp}" "${_pwo_ma}" || true)
        if [ -n "${_pwo_mresp}" ]; then
            if [ "${_pwo_mresp#*WORK:}" != "${_pwo_mresp}" ]; then
                _pwo_work=$(printf '%s\n' "${_pwo_mresp}" | awk '/^WORK:/{flag=1; next} /^SUMMARY:/{flag=0} flag')
            fi
            if [ "${_pwo_mresp#*SUMMARY:}" != "${_pwo_mresp}" ]; then
                _pwo_summary=$(printf '%s\n' "${_pwo_mresp}" | awk '/^SUMMARY:/{flag=1; next} flag')
            fi
        fi

        if [ -n "${_pwo_work}" ] || [ -n "${_pwo_summary}" ]; then
            echo "  Monitor LLM parsed successfully." >&2
        else
            echo "  Monitor LLM also could not parse the output." >&2
        fi
    fi

    echo "${_pwo_work}|${_pwo_summary}"
}

extract_reviewer_feedback() {
    # extract_reviewer_feedback <output>
    # Mirrors the PowerShell regex 'FEEDBACK:\s*(.*)' semantics: feedback may be
    # written inline after the FEEDBACK: marker or on the following lines.
    printf '%s\n' "${1:-}" | awk '
        /^FEEDBACK:/ {
            flag = 1
            sub(/^FEEDBACK:[[:space:]]*/, "")
            gsub(/[[:space:]]+$/, "")
            if (length($0) > 0) print
            next
        }
        flag { print }
    ' | awk 'BEGIN { ORS = "" } NR > 1 { print "\n" } { print }' \
      | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//'
}

parse_reviewer_output() {
    _pro_output="$1"
    _pro_session="${2:-}"
    _pro_mm="${3:-}"
    _pro_mp="${4:-}"
    _pro_ma="${5:-}"
    _pro_file="${6:-}"

    _pro_decision=""
    _pro_feedback=""

    if [ "${_pro_output#*DECISION:}" != "${_pro_output}" ]; then
        _pro_decision=$(printf '%s\n' "${_pro_output}" | awk '/^DECISION:/{print toupper($2); exit}')
    fi
    if [ "${_pro_output#*FEEDBACK:}" != "${_pro_output}" ]; then
        _pro_feedback=$(extract_reviewer_feedback "${_pro_output}")
    fi

    if [ "${_pro_decision}" != "SHIP" ] && [ "${_pro_decision}" != "REVISE" ]; then
        echo "  Regex parsing failed for reviewer output, consulting Monitor LLM..." >&2
        if [ "${_pro_ma}" = "goose" ] && [ -n "${_pro_file}" ] && [ -f "${_pro_file}" ]; then
            _pro_mprompt="Read the file at '${_pro_file}' then extract the DECISION (SHIP or REVISE) and FEEDBACK from its content.

Output format:
DECISION: SHIP or REVISE
FEEDBACK: [the review feedback]"
        else
            _pro_mprompt="Extract the DECISION (SHIP or REVISE) and FEEDBACK from the following raw agent output.

Output format:
DECISION: SHIP or REVISE
FEEDBACK: [the review feedback]

---
${_pro_output}"
        fi

        _pro_mresp=$(call_llm_monitor "${_pro_mprompt}" "${_pro_session}" "${_pro_mm}" "${_pro_mp}" "${_pro_ma}" || true)
        if [ -n "${_pro_mresp}" ]; then
            if [ "${_pro_mresp#*DECISION:}" != "${_pro_mresp}" ]; then
                _pro_decision=$(printf '%s\n' "${_pro_mresp}" | awk '/^DECISION:/{print toupper($2); exit}')
            fi
            if [ "${_pro_mresp#*FEEDBACK:}" != "${_pro_mresp}" ]; then
                _pro_feedback=$(extract_reviewer_feedback "${_pro_mresp}")
            fi
        fi

        if [ "${_pro_decision}" = "SHIP" ] || [ "${_pro_decision}" = "REVISE" ]; then
            echo "  Monitor LLM parsed successfully." >&2
        else
            echo "  Monitor LLM also could not parse the output." >&2
        fi
    fi

    echo "${_pro_decision}|${_pro_feedback}"
}

# =============================================================================
# DECISION PROVIDER LAYER (typed Decisions API around the generative reviewer)
# =============================================================================
# Mirrors the PowerShell implementation in Haha.ps1. The Decisions
# APIs return typed judgments and probabilities, never the actionable written
# feedback Haha requires on REVISE, so the generative reviewer remains
# responsible for feedback, confirmation and fallback.
# The provider is invoked directly as a callable service on every review.

get_haha_hints() {
    _grh_file="$(get_state_file "${1:-default}" "hints.json")"
    if [ ! -f "${_grh_file}" ]; then
        echo "[]"
        return 0
    fi
    _grh_json=$(cat "${_grh_file}" 2>/dev/null || echo "{}")
    _grh_out=$(printf '%s' "${_grh_json}" | jq -c '.hints // []' 2>/dev/null || echo "[]")
    echo "${_grh_out}"
}

add_haha_hint() {
    _arh_session="${1:-default}"
    _arh_text="${2:-}"
    _arh_type="${3:-guidance}"
    _arh_source="${4:-manual}"
    if [ -z "${_arh_text}" ]; then
        echo ""
        return 1
    fi
    ensure_state_dir "${_arh_session}"
    _arh_file="$(get_state_file "${_arh_session}" "hints.json")"
    _arh_existing="[]"
    if [ -f "${_arh_file}" ]; then
        _arh_existing=$(jq -c '.hints // []' "${_arh_file}" 2>/dev/null || echo "[]")
    fi
    if [ -z "${_arh_existing}" ]; then _arh_existing="[]"; fi
    if [ -z "${_arh_type}" ]; then _arh_type="guidance"; fi
    if [ -z "${_arh_source}" ]; then _arh_source="manual"; fi
    _arh_id="hint-$(date +%s)-$$"
    _arh_created="$(date -Iseconds 2>/dev/null || date -u +%Y-%m-%dT%H:%M:%SZ)"
    _arh_hint=$(jq -nc --arg id "${_arh_id}" --arg text "${_arh_text}" --arg type "${_arh_type}" \
        --arg source "${_arh_source}" --arg createdAt "${_arh_created}" \
        '{id:$id,text:$text,type:$type,source:$source,createdAt:$createdAt}')
    jq -n --argjson hints "${_arh_existing}" --argjson hint "${_arh_hint}" \
        '{hints: ($hints + [$hint])}' > "${_arh_file}"
    echo "${_arh_hint}"
}

get_haha_hint_text() {
    _grht_hints=$(get_haha_hints "${1:-default}")
    _grht_text=$(printf '%s' "${_grht_hints}" | jq -r 'map("- [" + (.type // "guidance") + "] " + (.text // "")) | join("\n")' 2>/dev/null || echo "")
    echo "${_grht_text}"
}

save_monitor_checkpoint() {
    _smc_session="${1:-default}"
    _smc_stage="${2:-work}"
    _smc_iteration="${3:-1}"
    _smc_reason="${4:-}"
    _smc_status="${5:-interrupted}"
    _smc_hint_text="${6:-}"
    ensure_state_dir "${_smc_session}"
    _smc_file="$(get_state_file "${_smc_session}" "monitor-checkpoint.json")"
    _smc_created="$(date -Iseconds 2>/dev/null || date -u +%Y-%m-%dT%H:%M:%SZ)"
    jq -nc --arg stage "${_smc_stage}" --argjson iteration "${_smc_iteration}" \
        --arg reason "${_smc_reason}" --arg status "${_smc_status}" \
        --arg hintText "${_smc_hint_text}" --arg createdAt "${_smc_created}" \
        '{stage:$stage,iteration:$iteration,reason:$reason,status:$status,hintText:$hintText,createdAt:$createdAt}' > "${_smc_file}"
    cat "${_smc_file}"
}

get_monitor_checkpoint() {
    _gmc_file="$(get_state_file "${1:-default}" "monitor-checkpoint.json")"
    if [ ! -f "${_gmc_file}" ]; then
        echo ""
        return 0
    fi
    cat "${_gmc_file}"
}

clear_monitor_checkpoint() {
    _cmc_file="$(get_state_file "${1:-default}" "monitor-checkpoint.json")"
    if [ -f "${_cmc_file}" ]; then
        rm -f "${_cmc_file}"
    fi
}

save_decision_service_metadata() {
    _sdsm_session="${1:-default}"
    _sdsm_result="${2:-}"
    _sdsm_latency="${3:-0}"
    if [ -z "${_sdsm_result}" ] || [ "${_sdsm_result}" = "null" ]; then
        return
    fi
    case "${_sdsm_latency}" in
        ''|*[!0-9]*) _sdsm_latency="0" ;;
    esac
    if printf '%s' "${_sdsm_result}" | jq -e . >/dev/null 2>&1; then
        _sdsm_result_json="${_sdsm_result}"
    else
        _sdsm_result_json=$(printf '%s' "${_sdsm_result}" | jq -Rs .)
    fi
    ensure_state_dir "${_sdsm_session}"
    _sdsm_file="$(get_state_file "${_sdsm_session}" "decision-service.json")"
    _sdsm_hist="$(get_state_file "${_sdsm_session}" "decision-service-history.jsonl")"
    _sdsm_recorded="$(date -Iseconds 2>/dev/null || date -u +%Y-%m-%dT%H:%M:%SZ)"
    _sdsm_obj=$(jq -nc --argjson sv 1 --argjson latencyMs "${_sdsm_latency}" \
        --argjson result "${_sdsm_result_json}" --arg recordedAt "${_sdsm_recorded}" \
        '{schemaVersion:$sv,latencyMs:$latencyMs,result:$result,recordedAt:$recordedAt}')
    printf '%s\n' "${_sdsm_obj}" > "${_sdsm_file}"
    printf '%s\n' "${_sdsm_obj}" >> "${_sdsm_hist}"
}

get_decision_service_metadata() {
    _gdsm_file="$(get_state_file "${1:-default}" "decision-service.json")"
    if [ ! -f "${_gdsm_file}" ]; then
        echo ""
        return 0
    fi
    cat "${_gdsm_file}"
}

invoke_haha_monitor_stage() {
    # invoke_haha_monitor_stage <session> <stage> <iteration> <task> <work> <summary> <feedback> <guidelines> [hints_json]
    _irms_session="${1:-default}"
    _irms_stage="${2:-work}"
    _irms_iteration="${3:-1}"
    _irms_task="${4:-}"
    _irms_work="${5:-}"
    _irms_summary="${6:-}"
    _irms_feedback="${7:-}"
    _irms_guidelines="${8:-}"
    _irms_hints="${9:-[]}"

    if [ -z "${_irms_hints}" ]; then _irms_hints="[]"; fi
    if ! printf '%s' "${_irms_hints}" | jq -e . >/dev/null 2>&1; then _irms_hints="[]"; fi

    _irms_cfg=$(get_config "${_irms_session}")
    if [ -z "${_irms_cfg}" ]; then _irms_cfg="null"; fi
    _irms_settings=$(dp_get_settings "${_irms_cfg}")
    _irms_provider=$(printf '%s' "${_irms_settings}" | jq -r '.provider // ""')
    _irms_model=$(printf '%s' "${_irms_settings}" | jq -r '.model // ""')
    _irms_supported=$(printf '%s' "${_irms_settings}" | jq -r '.supported // false')

    _irms_hint_text=$(get_haha_hint_text "${_irms_session}")

    # The decision provider is a callable service - the monitor can invoke it
    # directly to check whether it should interrupt the current stage.
    if [ "${_irms_supported}" != "true" ] || [ -z "${_irms_provider}" ] || [ -z "${_irms_model}" ]; then
        jq -nc --argjson hints "${_irms_hints}" --arg hintText "${_irms_hint_text}" \
            --arg reason "decision provider not configured" \
            '{action:"continue",interrupted:false,reason:$reason,hints:$hints,hintText:$hintText,decision:null}'
        return 0
    fi

    _irms_evidence=$(dp_new_evidence "${_irms_task}" "${_irms_work}" "${_irms_summary}" "${_irms_feedback}" "${_irms_guidelines}" "" "monitor" "${_irms_iteration}" "${_irms_hints}")
    _irms_latency_start="$(date +%s%3N 2>/dev/null || printf '0')"
    _irms_normalized=$(dp_invoke "${_irms_provider}" "${_irms_model}" "${DP_MONITOR_QUESTION}" "${DP_MONITOR_OPTIONS}" "${_irms_evidence}" "${_irms_settings}" || echo '{"status":"error","fallbackReason":"decision provider invocation failed"}')
    _irms_latency_end="$(date +%s%3N 2>/dev/null || printf '0')"
    _irms_latency_ms=0
    case "${_irms_latency_start}${_irms_latency_end}" in
        ''|*[!0-9]*) : ;;
        *) _irms_latency_ms=$(( _irms_latency_end - _irms_latency_start )); [ "${_irms_latency_ms}" -lt 0 ] && _irms_latency_ms=0 ;;
    esac
    save_decision_service_metadata "${_irms_session}" "${_irms_normalized}" "${_irms_latency_ms}" >/dev/null 2>&1 || true

    # Provider supplied hints are persisted and injected into later stages.
    _irms_provider_hints=$(printf '%s' "${_irms_normalized}" | jq -c '.hints // []' 2>/dev/null || echo "[]")
    _irms_hint_count=$(printf '%s' "${_irms_provider_hints}" | jq -r 'length' 2>/dev/null || echo 0)
    _irms_n=0
    while [ "${_irms_n}" -lt "${_irms_hint_count}" ]; do
        _irms_hint=$(printf '%s' "${_irms_provider_hints}" | jq -r --argjson i "${_irms_n}" '.[$i] // empty' 2>/dev/null || echo "")
        if [ -n "${_irms_hint}" ]; then
            add_haha_hint "${_irms_session}" "${_irms_hint}" "guidance" "decision-provider" >/dev/null || true
        fi
        _irms_n=$((_irms_n + 1))
    done
    if [ "${_irms_hint_count}" -gt 0 ]; then
        _irms_hint_text=$(get_haha_hint_text "${_irms_session}")
    fi

    _irms_verdict=$(dp_thresholds "${_irms_normalized}" "${_irms_settings}")
    _irms_accepted=$(printf '%s' "${_irms_verdict}" | jq -r '.accepted // false')
    _irms_decision=$(printf '%s' "${_irms_verdict}" | jq -r '.decision // ""')
    _irms_reason=$(printf '%s' "${_irms_verdict}" | jq -r '.reason // ""')

    if [ "${_irms_accepted}" = "true" ] && [ "${_irms_decision}" = "INTERRUPT" ]; then
        _irms_norm_reason=$(printf '%s' "${_irms_normalized}" | jq -r '.reason // ""')
        if [ -z "${_irms_norm_reason}" ]; then
            _irms_reason="decision provider requested an interrupt"
        else
            _irms_reason="${_irms_norm_reason}"
        fi
        save_monitor_checkpoint "${_irms_session}" "${_irms_stage}" "${_irms_iteration}" "${_irms_reason}" "interrupted" "${_irms_hint_text}" >/dev/null || true
        jq -nc --argjson hints "${_irms_hints}" --arg hintText "${_irms_hint_text}" \
            --arg reason "${_irms_reason}" --argjson decision "${_irms_normalized}" \
            '{action:"interrupt",interrupted:true,reason:$reason,hints:$hints,hintText:$hintText,decision:$decision}'
        return 0
    fi

    if [ -n "${_irms_hint_text}" ]; then
        save_monitor_checkpoint "${_irms_session}" "${_irms_stage}" "${_irms_iteration}" "${_irms_reason}" "active" "${_irms_hint_text}" >/dev/null || true
    fi

    jq -nc --argjson hints "${_irms_hints}" --arg hintText "${_irms_hint_text}" \
        --arg reason "${_irms_reason}" --argjson decision "${_irms_normalized}" \
        '{action:"continue",interrupted:false,reason:$reason,hints:$hints,hintText:$hintText,decision:$decision}'
}

invoke_generative_haha_review() {
    # invoke_generative_haha_review <task> <work> <summary> <iteration> <session> \
    #   <reviewerModel> <reviewerProvider> <reviewerAgent> <reviewGuidelines> \
    #   [monitorModel] [monitorProvider] [monitorAgent] [existing] [hints] [forcedDecision]
    _igrr_task="$1"
    _igrr_work="$2"
    _igrr_summary="$3"
    _igrr_iteration="$4"
    _igrr_session="$5"
    _igrr_rm="$6"
    _igrr_rp="$7"
    _igrr_ra="$8"
    _igrr_rg="${9:-}"
    _igrr_mm="${10:-}"
    _igrr_mp="${11:-}"
    _igrr_ma="${12:-}"
    _igrr_existing="${13:-false}"
    _igrr_hints="${14:-}"
    _igrr_forced="${15:-}"

    _igrr_output=$(call_llm_reviewer "${_igrr_task}" "${_igrr_work}" "${_igrr_summary}" "${_igrr_iteration}" "${_igrr_session}" "${_igrr_rm}" "${_igrr_rp}" "${_igrr_ra}" "${_igrr_rg}" "${_igrr_existing}" "${_igrr_hints}" "${_igrr_forced}" || true)

    _igrr_failed="false"
    case "${_igrr_output}" in
        RATE_LIMIT_EXCEEDED*|'') _igrr_failed="true" ;;
    esac

    _igrr_file="$(get_state_file "${_igrr_session}" "review.out")"
    if [ "${_igrr_failed}" != "true" ]; then
        printf '%s\n' "${_igrr_output}" > "${_igrr_file}"
    fi

    _igrr_decision=""
    _igrr_feedback=""
    if [ "${_igrr_failed}" != "true" ]; then
        _igrr_parsed=$(parse_reviewer_output "${_igrr_output}" "${_igrr_session}" "${_igrr_mm}" "${_igrr_mp}" "${_igrr_ma}" "${_igrr_file}")
        if [ "${_igrr_parsed}" = "${_igrr_parsed%%|*}" ]; then
            _igrr_decision="${_igrr_parsed}"
        else
            _igrr_decision="${_igrr_parsed%%|*}"
            _igrr_feedback="${_igrr_parsed#*|}"
        fi
    fi

    jq -nc --arg decision "${_igrr_decision}" --arg feedback "${_igrr_feedback}" \
        --arg raw "${_igrr_output}" --argjson failed "${_igrr_failed}" \
        '{decision:$decision,feedback:$feedback,raw:$raw,failed:$failed}'
}

invoke_haha_review() {
    # invoke_haha_review <task> <work> <summary> <feedback> <iteration> <session> \
    #   <reviewerModel> <reviewerProvider> <reviewerAgent> <reviewGuidelines> \
    #   [monitorModel] [monitorProvider] [monitorAgent] [existing] [hints] [reportedTests]
    _irr_task="$1"
    _irr_work="$2"
    _irr_summary="$3"
    _irr_feedback="$4"
    _irr_iteration="$5"
    _irr_session="$6"
    _irr_rm="$7"
    _irr_rp="$8"
    _irr_ra="$9"
    _irr_rg="${10:-}"
    _irr_mm="${11:-}"
    _irr_mp="${12:-}"
    _irr_ma="${13:-}"
    _irr_existing="${14:-false}"
    _irr_hints="${15:-}"
    _irr_tests="${16:-}"

    # The decision provider is now a standalone callable service - it is NOT
    # invoked here. The generative reviewer handles the actual review.
    _irr_gen=$(invoke_generative_haha_review "${_irr_task}" "${_irr_work}" "${_irr_summary}" "${_irr_iteration}" "${_irr_session}" "${_irr_rm}" "${_irr_rp}" "${_irr_ra}" "${_irr_rg}" "${_irr_mm}" "${_irr_mp}" "${_irr_ma}" "${_irr_existing}" "${_irr_hints}" "")
    jq -nc --argjson gen "${_irr_gen}" \
        '{decision:$gen.decision,feedback:$gen.feedback,raw:$gen.raw,failed:$gen.failed,providerResult:null,agreement:null,blocked:false,fallbackReason:null}'
}

# =============================================================================
# CLI ORCHESTRATION MODE
# =============================================================================
run_cli() {
    _rc_adaptive="false"
    _rc_strategy="balanced"
    _rc_mode="autonomous"
    _rc_interactive="false"
    _rc_max_autonomous_retries=3
    _rc_max_iter_set="false"
    _rc_agent_set="false"
    _rc_cur_prof="${HAHA_PROFILE:-}"
    _rc_cli_prof=""
    _rc_wm="${WORKER_MODEL}"
    _rc_wp="${WORKER_PROVIDER}"
    _rc_wa="${WORKER_AGENT}"
    _rc_rm="${REVIEWER_MODEL}"
    _rc_rp="${REVIEWER_PROVIDER}"
    _rc_ra="${REVIEWER_AGENT}"
    _rc_max_iter="${MAX_ITERATIONS}"
    _rc_wg="${WORK_GUIDELINES}"
    _rc_rg="${REVIEW_GUIDELINES}"
    _rc_mm="${MONITOR_MODEL}"
    _rc_mp="${MONITOR_PROVIDER}"
    _rc_ma="${MONITOR_AGENT}"
    _rc_retries="${HAHA_MAX_RETRIES}"
    _rc_backoff="${HAHA_INITIAL_BACKOFF}"
    _rc_throttle="${HAHA_THROTTLE_DELAY}"
    _rc_task_in=""
    _rc_workspace="${WORKSPACE}"

    while [ $# -gt 0 ]; do
        case "${1}" in
            -h|--help)
                echo "Usage: $0 [options] \"task description\" or $0 [options] /path/to/task.md"
                echo ""
                echo "Modes:"
                echo "  MCP Server  : $0 [--stdio | --http | --streamable-http] [--port PORT]"
                echo "  CLI Mode    : $0 [options] \"task description\" [--profile nvidia/goose|pro]"
                echo ""
                echo "Options:"
                echo "  --profile PROFILE            Profile: harness (anthropic/claude-code, openai/codex, google/antigravity, microsoft/copilot, opencode/opencode) or provider/agent/family (e.g. bifrost/goose/enterprise-open, nvidia/codewhale/professional-open), optionally |tier (ultra, pro, lite)"
                echo "  --worker-model MODEL         Worker model (default: \$HAHA_WORKER_MODEL)"
                echo "  --worker-provider PROVIDER   Worker provider (default: \$HAHA_WORKER_PROVIDER)"
                echo "  --worker-agent AGENT         Worker agent (default: \$HAHA_WORKER_AGENT)"
                echo "  --reviewer-model MODEL       Reviewer model (default: \$HAHA_REVIEWER_MODEL)"
                echo "  --reviewer-provider PROVIDER Reviewer provider (default: \$HAHA_REVIEWER_PROVIDER)"
                echo "  --reviewer-agent AGENT       Reviewer agent (default: \$HAHA_REVIEWER_AGENT)"
                echo "  --monitor-model MODEL        Monitor model (default: \$HAHA_MONITOR_MODEL)"
                echo "  --monitor-provider PROVIDER  Monitor provider (default: \$HAHA_MONITOR_PROVIDER)"
                echo "  --monitor-agent AGENT        Monitor agent (default: \$HAHA_MONITOR_AGENT)"
                echo "  --max-iterations N           Max iterations, -1 for infinite (default: \$HAHA_MAX_ITERATIONS)"
                echo "  -i                           Interactive mode (default: autonomous). When absent, the loop auto-resolves blockers."
                echo "  --max-autonomous-retries N   Max auto-resolution attempts in autonomous mode (default: 3)"
                echo "  --work-guidelines FILE       Work guidelines/recipe file (default: \$HAHA_WORK_GUIDELINES)"
                echo "  --review-guidelines FILE     Review guidelines/recipe file (default: \$HAHA_REVIEW_GUIDELINES)"
                echo "  --session-id ID              Session ID (default: auto-generated)"
                echo "  --max-retries N              Max retry attempts for rate limits (default: \$HAHA_MAX_RETRIES)"
                echo "  --initial-backoff N          Initial backoff seconds for retries (default: \$HAHA_INITIAL_BACKOFF)"
                echo "  --throttle-delay N           Delay between requests in seconds (default: \$HAHA_THROTTLE_DELAY)"
                echo "  --enable-adaptive            Enable adaptive profile switching"
                echo "  --adaptive-strategy STRATEGY Adaptive strategy: quality, price, or balanced (default: balanced)"
                echo "  --workspace DIR              Workspace directory (default: current working directory)"
                exit 0
                ;;
            --profile)
                _rc_cli_prof="${2:-}"
                shift 2
                ;;
            --worker-model)
                _rc_wm="${2:-}"
                shift 2
                ;;
            --worker-provider)
                _rc_wp="${2:-}"
                shift 2
                ;;
            --worker-agent)
                _rc_wa="${2:-}"
                _rc_agent_set="true"
                shift 2
                ;;
            --reviewer-model)
                _rc_rm="${2:-}"
                shift 2
                ;;
            --reviewer-provider)
                _rc_rp="${2:-}"
                shift 2
                ;;
            --reviewer-agent)
                _rc_ra="${2:-}"
                _rc_agent_set="true"
                shift 2
                ;;
            --monitor-model)
                _rc_mm="${2:-}"
                shift 2
                ;;
            --monitor-provider)
                _rc_mp="${2:-}"
                shift 2
                ;;
            --monitor-agent)
                _rc_ma="${2:-}"
                _rc_agent_set="true"
                shift 2
                ;;
            --max-iterations)
                _rc_max_iter="${2:-${MAX_ITERATIONS}}"
                _rc_max_iter_set="true"
                shift 2
                ;;
            --work-guidelines)
                _rc_wg="${2:-}"
                shift 2
                ;;
            --review-guidelines)
                _rc_rg="${2:-}"
                shift 2
                ;;
            --max-retries)
                _rc_retries="${2:-${HAHA_MAX_RETRIES}}"
                shift 2
                ;;
            --initial-backoff)
                _rc_backoff="${2:-${HAHA_INITIAL_BACKOFF}}"
                shift 2
                ;;
            --throttle-delay)
                _rc_throttle="${2:-${HAHA_THROTTLE_DELAY}}"
                shift 2
                ;;
            --enable-adaptive)
                _rc_adaptive="true"
                shift
                ;;
            --adaptive-strategy)
                _rc_strategy="${2:-balanced}"
                shift 2
                ;;
            -i)
                _rc_interactive="true"
                _rc_mode="interactive"
                shift
                ;;
            --max-autonomous-retries)
                _rc_max_autonomous_retries="${2:-3}"
                shift 2
                ;;
            --workspace)
                _rc_workspace="${2:-}"
                shift 2
                ;;
            --session-id)
                CLI_SESSION_ID="${2:-}"
                shift 2
                ;;
            -*)
                echo "Error: Unknown option: ${1}" >&2
                exit 1
                ;;
            *)
                _rc_task_in="${1}"
                shift
                ;;
        esac
    done

    HAHA_MAX_RETRIES="${_rc_retries}"
    HAHA_INITIAL_BACKOFF="${_rc_backoff}"
    HAHA_THROTTLE_DELAY="${_rc_throttle}"

    if [ -n "${_rc_workspace}" ]; then
        WORKSPACE="$(cd "${_rc_workspace}" 2>/dev/null && pwd || echo "${_rc_workspace}")"
        HAHA_STATE_BASE="${WORKSPACE}/.haha"
    fi

    if [ -n "${_rc_cli_prof}" ] || [ -n "${HAHA_PROFILE:-}" ]; then
        if [ -n "${_rc_cli_prof}" ]; then
            _rc_prof_name="${_rc_cli_prof}"
            _rc_prof_fatal="true"
        else
            _rc_prof_name="${HAHA_PROFILE:-}"
            _rc_prof_fatal="false"
        fi

        # Dynamic harness profile (harness name or harness|tier)
        if set_profile_spec "${_rc_prof_name}"; then
            [ -z "${_rc_wm}" ] && _rc_wm="${_PS_WM}"
            [ -z "${_rc_wp}" ] && _rc_wp="${_PS_WP}"
            if [ "${_rc_agent_set}" != "true" ]; then
                _rc_wa="${_PS_AGENT}"
                _rc_ra="${_PS_AGENT}"
                _rc_ma="${_PS_AGENT}"
            fi
            [ -z "${_rc_rm}" ] && _rc_rm="${_PS_RM}"
            [ -z "${_rc_rp}" ] && _rc_rp="${_PS_RP}"
            [ -z "${_rc_mm}" ] && _rc_mm="${_PS_MM}"
            [ -z "${_rc_mp}" ] && _rc_mp="${_PS_MP}"
            if [ "${_rc_max_iter_set}" != "true" ]; then
                _rc_max_iter=30
            fi
            _rc_cur_prof="${_PS_HARNESS}|${_PS_TIER}"
            echo "[PROFILE] Loaded dynamic harness profile: ${_rc_cur_prof} (model: ${_PS_WM}, provider: ${_PS_WP})" >&2
        else
            if [ "${_rc_prof_fatal}" = "true" ]; then
                echo "[ERROR] Unknown harness profile: ${_rc_prof_name} (expected <harness>|<tier>; available: $(printf '%s\n' "${!HARNESS_MODEL_CATALOG[@]}" | sort | tr '\n' ' '))" >&2
                exit 1
            fi
            echo "[WARNING] HAHA_PROFILE '${_rc_prof_name}' is not a known harness" >&2
        fi
    fi

    _rc_task=""
    _rc_task_file=""
    if [ -n "${_rc_task_in}" ]; then
        if [ -f "${_rc_task_in}" ]; then
            _rc_task_file="${_rc_task_in}"
        elif [ -f "${WORKSPACE}/${_rc_task_in}" ]; then
            _rc_task_file="${WORKSPACE}/${_rc_task_in}"
        fi
    fi
    if [ -n "${_rc_task_file}" ]; then
        _rc_task=$(cat "${_rc_task_file}")
    else
        _rc_task="${_rc_task_in}"
    fi

    if [ -z "${_rc_task}" ]; then
        echo "Error: No task provided" >&2
        exit 1
    fi

    if [ -z "${_rc_wm}" ] || [ -z "${_rc_wp}" ] || [ -z "${_rc_rm}" ] || [ -z "${_rc_rp}" ]; then
        if [ ! -t 0 ]; then
            echo "[ERROR] Missing required worker/reviewer model or provider in non-interactive mode. Use --profile <harness|harness|tier> or pass --worker-model, --worker-provider, --reviewer-model, --reviewer-provider." >&2
            exit 1
        fi
    fi

    if [ -z "${_rc_wm}" ]; then
        printf 'Worker model: '
        read -r _rc_wm || exit 1
        [ -z "${_rc_wm}" ] && exit 1
    fi
    if [ -z "${_rc_wp}" ]; then
        printf 'Worker provider (anthropic/openai/google/goose/copilot): '
        read -r _rc_wp || exit 1
        [ -z "${_rc_wp}" ] && exit 1
    fi
    if [ -z "${_rc_wa}" ]; then
        printf 'Worker agent (goose/claude/openai/gemini/copilot): '
        read -r _rc_wa || exit 1
        [ -z "${_rc_wa}" ] && exit 1
    fi
    if [ -z "${_rc_rm}" ]; then
        printf 'Reviewer model (should be different from worker): '
        read -r _rc_rm || exit 1
        [ -z "${_rc_rm}" ] && exit 1
    fi
    if [ -z "${_rc_rp}" ]; then
        printf 'Reviewer provider (anthropic/openai/google/goose/copilot): '
        read -r _rc_rp || exit 1
        [ -z "${_rc_rp}" ] && exit 1
    fi
    if [ -z "${_rc_ra}" ]; then
        printf 'Reviewer agent (goose/claude/openai/gemini/copilot): '
        read -r _rc_ra || exit 1
        [ -z "${_rc_ra}" ] && exit 1
    fi

    if [ "${_rc_wm}" = "${_rc_rm}" ] && [ "${_rc_wp}" = "${_rc_rp}" ]; then
        if [ ! -t 0 ]; then
            echo "[ERROR] Worker and reviewer cannot be the same model/provider in non-interactive mode." >&2
            exit 1
        fi
        echo "Warning: Worker and reviewer are the same model/provider."
        printf 'Continue? [y/N]: '
        read -r _rc_confirm || exit 1
        if [ "${_rc_confirm}" != "y" ] && [ "${_rc_confirm}" != "Y" ]; then exit 1; fi
    fi

    _rc_session="${CLI_SESSION_ID:-Haha-$(date +%s)}"
    echo "Session: ${_rc_session}"
    echo "Task: ${_rc_task}"
    echo "Worker: ${_rc_wm} (${_rc_wp}) via ${_rc_wa}"
    echo "Reviewer: ${_rc_rm} (${_rc_rp}) via ${_rc_ra}"
    if [ -n "${_rc_mm}" ]; then
        echo "Monitor: ${_rc_mm} (${_rc_mp}) via ${_rc_ma}"
    fi
    if [ "${_rc_max_iter}" -eq -1 ]; then
        echo "Max Iterations: unlimited"
    else
        echo "Max Iterations: ${_rc_max_iter}"
    fi
    echo ""

    set_task "${_rc_session}" "${_rc_task}"
    set_config "${_rc_session}" "${_rc_wm}" "${_rc_wp}" "${_rc_rm}" "${_rc_rp}" "${_rc_max_iter}" "true" "${_rc_wa}" "${_rc_ra}" "${_rc_wg}" "${_rc_rg}" "${_rc_mm}" "${_rc_mp}" "${_rc_ma}" "${_rc_backoff}" "${_rc_throttle}" "${_rc_retries}" "${_rc_dm:-${DECISION_MODEL:-}}" "${_rc_dp:-${DECISION_PROVIDER:-}}" "${_rc_da:-${DECISION_AGENT:-goose}}" "${_rc_ds:-${DECISION_STRATEGY:-goal-tree}}" "${_rc_ds_provider:-${DECISION_SERVICE_PROVIDER:-}}" "${_rc_ds_model:-${DECISION_SERVICE_MODEL:-}}" "${_rc_ds_ship:-${DECISION_SHIP_MIN_PROBABILITY:-0.95}}" "${_rc_ds_revise:-${DECISION_REVISE_MIN_PROBABILITY:-0.80}}" "${_rc_ds_timeout:-${DECISION_TIMEOUT_SECONDS:-30}}"

    if [ "${_rc_adaptive}" = "true" ]; then
        case "${_rc_strategy}" in
            quality|price|balanced) ;;
            *) echo "[WARNING] Unknown adaptive strategy '${_rc_strategy}'; falling back to 'balanced'." >&2; _rc_strategy="balanced" ;;
        esac
        if [ -z "${_rc_cur_prof}" ]; then
            # Start from the dynamic harness catalog using the strategy's start tier
            _rc_start_harness="$(get_harness_for_agent "${_rc_wa}")"
            if [ -z "${_rc_start_harness}" ]; then
                _rc_start_harness="nvidia/goose"
            fi
            case "${_rc_strategy}" in
                quality) _rc_start_tier="ultra" ;;
                price)   _rc_start_tier="lite" ;;
                *)       _rc_start_tier="pro" ;;
            esac
            _rc_cur_prof="${_rc_start_harness}|${_rc_start_tier}"
            if set_profile_spec "${_rc_cur_prof}"; then
                [ -z "${_rc_wm}" ] && _rc_wm="${_PS_WM}"
                [ -z "${_rc_wp}" ] && _rc_wp="${_PS_WP}"
                if [ "${_rc_agent_set}" != "true" ]; then
                    _rc_wa="${_PS_AGENT}"
                    _rc_ra="${_PS_AGENT}"
                    _rc_ma="${_PS_AGENT}"
                fi
                [ -z "${_rc_rm}" ] && _rc_rm="${_PS_RM}"
                [ -z "${_rc_rp}" ] && _rc_rp="${_PS_RP}"
                [ -z "${_rc_mm}" ] && _rc_mm="${_PS_MM}"
                [ -z "${_rc_mp}" ] && _rc_mp="${_PS_MP}"
            fi
            echo "[ADAPTIVE] Strategy '${_rc_strategy}' (start profile '${_rc_cur_prof}')" >&2
        else
            echo "[ADAPTIVE] Strategy '${_rc_strategy}' (starting from '${_rc_cur_prof}')" >&2
        fi
    fi

    _rc_feedback=""
    _rc_iter=1
    _rc_resume_from_stage=""
    _rc_resume_from_iter=1

    # --- Resume support: detect an interrupted checkpoint ---
    _rc_checkpoint_file="${_rc_state_dir}/monitor-checkpoint.json"
    if [ -f "${_rc_checkpoint_file}" ]; then
        _rc_ckpt_status=$(printf '%s' "$(cat "${_rc_checkpoint_file}")" | jq -r '.status // empty' 2>/dev/null || echo "")
        if [ "${_rc_ckpt_status}" = "interrupted" ]; then
            _rc_resume_from_stage=$(printf '%s' "$(cat "${_rc_checkpoint_file}")" | jq -r '.stage // ""' 2>/dev/null || echo "")
            _rc_resume_from_iter=$(printf '%s' "$(cat "${_rc_checkpoint_file}")" | jq -r '.iteration // 1' 2>/dev/null || echo "1")
            _rc_ckpt_reason=$(printf '%s' "$(cat "${_rc_checkpoint_file}")" | jq -r '.reason // ""' 2>/dev/null || echo "")
            echo "[RESUME] Resuming session ${_rc_session} at stage ${_rc_resume_from_stage}, iteration ${_rc_resume_from_iter}" >&2
            echo "[RESUME] Reason: ${_rc_ckpt_reason}" >&2
            rm -f "${_rc_checkpoint_file}"
        fi
    fi

    if [ "${_rc_max_iter}" -eq -1 ]; then
        _rc_limit=999999999
    else
        _rc_limit="${_rc_max_iter}"
    fi

    while [ "${_rc_iter}" -le "${_rc_limit}" ]; do
        if [ "${_rc_iter}" -lt "${_rc_resume_from_iter}" ]; then
            _rc_iter=$((_rc_iter + 1))
            continue
        fi
        echo "======================================================================"
        echo "  Iteration ${_rc_iter} / ${_rc_max_iter}"
        echo "======================================================================"

        echo "[WORK] WORK PHASE"
        echo "Worker: ${_rc_wm} (${_rc_wp}) via ${_rc_wa}"

        _rc_existing="false"
        if [ -n "${CLI_SESSION_ID}" ] || [ "${_rc_iter}" -gt 1 ]; then
            _rc_existing="true"
        fi

        # --- MONITOR STAGE (wraps Work and Review; can interrupt and inject hints) ---
        _rc_monitor_work=$(invoke_haha_monitor_stage "${_rc_session}" "work" "${_rc_iter}" "${_rc_task}" "" "" "${_rc_feedback}" "${_rc_wg}")
        _rc_mw_interrupted=$(printf '%s' "${_rc_monitor_work}" | jq -r '.interrupted // false')
        _rc_mw_reason=$(printf '%s' "${_rc_monitor_work}" | jq -r '.reason // ""')
        _rc_mw_hints=$(printf '%s' "${_rc_monitor_work}" | jq -r '.hintText // ""')
        if [ "${_rc_mw_interrupted}" = "true" ]; then
            if [ "${_rc_interactive}" != "true" ]; then
                _rc_autonomous_resolved="false"
                _rc_autonomous_attempt=1
                while [ "${_rc_autonomous_attempt}" -le "${_rc_max_autonomous_retries}" ]; do
                    echo "[AUTONOMOUS] Attempt ${_rc_autonomous_attempt}/${_rc_max_autonomous_retries} to resolve WORK-stage interrupt: ${_rc_mw_reason}" >&2
                    if [ "${_rc_adaptive}" = "true" ]; then
                        _rc_new_prof=$(get_adaptive_profile_switch "${_rc_strategy}" "resource" "${_rc_cur_prof}")
                        if [ -n "${_rc_new_prof}" ] && [ "${_rc_new_prof}" != "${_rc_cur_prof}" ]; then
                            if switch_adaptive_profile "${_rc_session}" "${_rc_new_prof}" "${_rc_cur_prof}"; then
                                _rc_cur_prof="${_rc_new_prof}"
                                _rc_wm="${_SAP_WM}"; _rc_wp="${_SAP_WP}"; _rc_wa="${_SAP_WA}"
                                _rc_rm="${_SAP_RM}"; _rc_rp="${_SAP_RP}"; _rc_ra="${_SAP_RA}"
                                _rc_mm="${_SAP_MM}"; _rc_mp="${_SAP_MP}"; _rc_ma="${_SAP_MA}"
                                _rc_max_iter="${_SAP_MI}"; _rc_backoff="${_SAP_IB}"
                                _rc_throttle="${_SAP_TD}"; _rc_retries="${_SAP_MR}"
                                _rc_autonomous_resolved="true"
                                echo "[AUTONOMOUS] Switched to profile ${_rc_cur_prof}" >&2
                                break
                            fi
                        fi
                    fi
                    add_hint "${_rc_session}" "Proceed with the work despite the previous interrupt." "guidance" "autonomous-resolver" >/dev/null 2>&1 || true
                    _rc_monitor_work=$(invoke_haha_monitor_stage "${_rc_session}" "work" "${_rc_iter}" "${_rc_task}" "" "" "${_rc_feedback}" "${_rc_wg}")
                    _rc_mw_interrupted=$(printf '%s' "${_rc_monitor_work}" | jq -r '.interrupted // false')
                    if [ "${_rc_mw_interrupted}" != "true" ]; then
                        _rc_autonomous_resolved="true"
                        break
                    fi
                    _rc_autonomous_attempt=$((_rc_autonomous_attempt + 1))
                done
                if [ "${_rc_autonomous_resolved}" != "true" ]; then
                    echo "[AUTONOMOUS] Failed to resolve WORK-stage interrupt after ${_rc_max_autonomous_retries} attempts. Blocking." >&2
                    block_iteration "${_rc_session}" "AUTONOMOUS: Unresolved WORK-stage interrupt after ${_rc_max_autonomous_retries} attempts"
                    exit 1
                fi
                # Re-check monitor after resolution
                _rc_monitor_work=$(invoke_haha_monitor_stage "${_rc_session}" "work" "${_rc_iter}" "${_rc_task}" "" "" "${_rc_feedback}" "${_rc_wg}")
                _rc_mw_interrupted=$(printf '%s' "${_rc_monitor_work}" | jq -r '.interrupted // false')
                _rc_mw_reason=$(printf '%s' "${_rc_monitor_work}" | jq -r '.reason // ""')
                _rc_mw_hints=$(printf '%s' "${_rc_monitor_work}" | jq -r '.hintText // ""')
                if [ "${_rc_mw_interrupted}" = "true" ]; then
                    echo ""
                    echo ">> INTERRUPTED at the WORK stage - the decision provider requested an interrupt." >&2
                    echo "Reason: ${_rc_mw_reason}" >&2
                    if [ -n "${_rc_mw_hints}" ]; then
                        echo "Hints:" >&2
                        printf '%s\n' "${_rc_mw_hints}" >&2
                    fi
                    echo "Session: ${_rc_session} (re-run with the same session id to resume from where you stopped)" >&2
                    exit 2
                fi
            else
                echo ""
                echo ">> INTERRUPTED at the WORK stage - the decision provider requested an interrupt." >&2
                echo "Reason: ${_rc_mw_reason}" >&2
                if [ -n "${_rc_mw_hints}" ]; then
                    echo "Hints:" >&2
                    printf '%s\n' "${_rc_mw_hints}" >&2
                fi
                echo "Session: ${_rc_session} (re-run with the same session id to resume from where you stopped)" >&2
                exit 2
            fi
        fi

        _rc_w_out=$(call_llm_worker "${_rc_task}" "${_rc_feedback}" "${_rc_iter}" "${_rc_session}" "${_rc_wm}" "${_rc_wp}" "${_rc_wa}" "${_rc_wg}" "${_rc_existing}" "${_rc_mw_hints}" || true)

        case "${_rc_w_out}" in
            RATE_LIMIT_EXCEEDED*|'')
                _rc_wrl_resolved="false"
                if [ "${_rc_interactive}" != "true" ]; then
                    _rc_wrl_attempt=1
                    while [ "${_rc_wrl_attempt}" -le "${_rc_max_autonomous_retries}" ]; do
                        echo "[AUTONOMOUS] Attempt ${_rc_wrl_attempt}/${_rc_max_autonomous_retries} to resolve WORK rate limit" >&2
                        if [ "${_rc_adaptive}" = "true" ]; then
                            _rc_new_prof=$(get_adaptive_profile_switch "${_rc_strategy}" "resource" "${_rc_cur_prof}")
                            if [ -n "${_rc_new_prof}" ] && [ "${_rc_new_prof}" != "${_rc_cur_prof}" ]; then
                                if switch_adaptive_profile "${_rc_session}" "${_rc_new_prof}" "${_rc_cur_prof}"; then
                                    _rc_cur_prof="${_rc_new_prof}"
                                    _rc_wm="${_SAP_WM}"; _rc_wp="${_SAP_WP}"; _rc_wa="${_SAP_WA}"
                                    _rc_rm="${_SAP_RM}"; _rc_rp="${_SAP_RP}"; _rc_ra="${_SAP_RA}"
                                    _rc_mm="${_SAP_MM}"; _rc_mp="${_SAP_MP}"; _rc_ma="${_SAP_MA}"
                                    _rc_max_iter="${_SAP_MI}"; _rc_backoff="${_SAP_IB}"
                                    _rc_throttle="${_SAP_TD}"; _rc_retries="${_SAP_MR}"
                                fi
                            fi
                        fi
                        add_hint "${_rc_session}" "Retry the work after a rate limit." "guidance" "autonomous-resolver" >/dev/null 2>&1 || true
                        sleep "${_rc_backoff}"
                        _rc_w_out=$(call_llm_worker "${_rc_task}" "${_rc_feedback}" "${_rc_iter}" "${_rc_session}" "${_rc_wm}" "${_rc_wp}" "${_rc_wa}" "${_rc_wg}" "${_rc_existing}" "${_rc_mw_hints}" || true)
                        case "${_rc_w_out}" in
                            RATE_LIMIT_EXCEEDED*|'') _rc_wrl_resolved="false" ;;
                            *) _rc_wrl_resolved="true" ;;
                        esac
                        [ "${_rc_wrl_resolved}" = "true" ] && break
                        _rc_wrl_attempt=$((_rc_wrl_attempt + 1))
                    done
                elif [ "${_rc_adaptive}" = "true" ]; then
                    _rc_new_prof=$(get_adaptive_profile_switch "${_rc_strategy}" "resource" "${_rc_cur_prof}")
                    if [ -n "${_rc_new_prof}" ] && [ "${_rc_new_prof}" != "${_rc_cur_prof}" ]; then
                        if switch_adaptive_profile "${_rc_session}" "${_rc_new_prof}" "${_rc_cur_prof}"; then
                            _rc_cur_prof="${_rc_new_prof}"
                            _rc_wm="${_SAP_WM}"; _rc_wp="${_SAP_WP}"; _rc_wa="${_SAP_WA}"
                            _rc_rm="${_SAP_RM}"; _rc_rp="${_SAP_RP}"; _rc_ra="${_SAP_RA}"
                            _rc_mm="${_SAP_MM}"; _rc_mp="${_SAP_MP}"; _rc_ma="${_SAP_MA}"
                            _rc_max_iter="${_SAP_MI}"; _rc_backoff="${_SAP_IB}"
                            _rc_throttle="${_SAP_TD}"; _rc_retries="${_SAP_MR}"
                        fi
                        echo "[ADAPTIVE] Retrying work phase with upgraded profile '${_rc_cur_prof}'" >&2
                        _rc_w_out=$(call_llm_worker "${_rc_task}" "${_rc_feedback}" "${_rc_iter}" "${_rc_session}" "${_rc_wm}" "${_rc_wp}" "${_rc_wa}" "${_rc_wg}" "${_rc_existing}" "${_rc_mw_hints}" || true)
                    fi
                fi
                ;;
        esac

        case "${_rc_w_out}" in
            RATE_LIMIT_EXCEEDED*|'')
                echo "[WARN] WORK PHASE FAILED - Rate limit, quota error, or no output from worker" >&2
                block_iteration "${_rc_session}" "WORK PHASE FAILED - Rate limit or quota error from worker LLM"
                exit 1
                ;;
        esac

        _rc_w_file="$(get_state_file "${_rc_session}" "work.out")"
        printf '%s\n' "${_rc_w_out}" > "${_rc_w_file}"

        _rc_parsed=$(parse_worker_output "${_rc_w_out}" "${_rc_session}" "${_rc_mm}" "${_rc_mp}" "${_rc_ma}" "${_rc_w_file}")
        _rc_work=$(printf '%s\n' "${_rc_parsed}" | cut -d'|' -f1)
        _rc_summary=$(printf '%s\n' "${_rc_parsed}" | cut -d'|' -f2)

        if [ -z "${_rc_work}" ] || [ -z "${_rc_summary}" ]; then
            echo "[WARN] WORK PHASE FAILED - Could not parse output" >&2
            exit 1
        fi

        set_work "${_rc_session}" "${_rc_work}" "${_rc_summary}" "${_rc_iter}"
        echo "Work submitted. Summary: ${_rc_summary}"
        echo ""

        echo "[REVIEW] REVIEW PHASE"
        echo "Reviewer: ${_rc_rm} (${_rc_rp}) via ${_rc_ra}"

        # --- MONITOR STAGE (wraps the Review stage) ---
        _rc_monitor_review=$(invoke_haha_monitor_stage "${_rc_session}" "review" "${_rc_iter}" "${_rc_task}" "${_rc_work}" "${_rc_summary}" "${_rc_feedback}" "${_rc_rg}")
        _rc_mr_interrupted=$(printf '%s' "${_rc_monitor_review}" | jq -r '.interrupted // false')
        _rc_mr_reason=$(printf '%s' "${_rc_monitor_review}" | jq -r '.reason // ""')
        _rc_mr_hints=$(printf '%s' "${_rc_monitor_review}" | jq -r '.hintText // ""')
        if [ "${_rc_mr_interrupted}" = "true" ]; then
            if [ "${_rc_interactive}" != "true" ]; then
                _rc_autonomous_resolved="false"
                _rc_autonomous_attempt=1
                while [ "${_rc_autonomous_attempt}" -le "${_rc_max_autonomous_retries}" ]; do
                    echo "[AUTONOMOUS] Attempt ${_rc_autonomous_attempt}/${_rc_max_autonomous_retries} to resolve REVIEW-stage interrupt: ${_rc_mr_reason}" >&2
                    if [ "${_rc_adaptive}" = "true" ]; then
                        _rc_new_prof=$(get_adaptive_profile_switch "${_rc_strategy}" "resource" "${_rc_cur_prof}")
                        if [ -n "${_rc_new_prof}" ] && [ "${_rc_new_prof}" != "${_rc_cur_prof}" ]; then
                            if switch_adaptive_profile "${_rc_session}" "${_rc_new_prof}" "${_rc_cur_prof}"; then
                                _rc_cur_prof="${_rc_new_prof}"
                                _rc_wm="${_SAP_WM}"; _rc_wp="${_SAP_WP}"; _rc_wa="${_SAP_WA}"
                                _rc_rm="${_SAP_RM}"; _rc_rp="${_SAP_RP}"; _rc_ra="${_SAP_RA}"
                                _rc_mm="${_SAP_MM}"; _rc_mp="${_SAP_MP}"; _rc_ma="${_SAP_MA}"
                                _rc_max_iter="${_SAP_MI}"; _rc_backoff="${_SAP_IB}"
                                _rc_throttle="${_SAP_TD}"; _rc_retries="${_SAP_MR}"
                                _rc_autonomous_resolved="true"
                                echo "[AUTONOMOUS] Switched to profile ${_rc_cur_prof}" >&2
                                break
                            fi
                        fi
                    fi
                    add_hint "${_rc_session}" "Proceed with the review despite the previous interrupt." "guidance" "autonomous-resolver" >/dev/null 2>&1 || true
                    _rc_monitor_review=$(invoke_haha_monitor_stage "${_rc_session}" "review" "${_rc_iter}" "${_rc_task}" "${_rc_work}" "${_rc_summary}" "${_rc_feedback}" "${_rc_rg}")
                    _rc_mr_interrupted=$(printf '%s' "${_rc_monitor_review}" | jq -r '.interrupted // false')
                    if [ "${_rc_mr_interrupted}" != "true" ]; then
                        _rc_autonomous_resolved="true"
                        break
                    fi
                    _rc_autonomous_attempt=$((_rc_autonomous_attempt + 1))
                done
                if [ "${_rc_autonomous_resolved}" != "true" ]; then
                    echo "[AUTONOMOUS] Failed to resolve REVIEW-stage interrupt after ${_rc_max_autonomous_retries} attempts. Blocking." >&2
                    block_iteration "${_rc_session}" "AUTONOMOUS: Unresolved REVIEW-stage interrupt after ${_rc_max_autonomous_retries} attempts"
                    exit 1
                fi
                # Re-check monitor after resolution
                _rc_monitor_review=$(invoke_haha_monitor_stage "${_rc_session}" "review" "${_rc_iter}" "${_rc_task}" "${_rc_work}" "${_rc_summary}" "${_rc_feedback}" "${_rc_rg}")
                _rc_mr_interrupted=$(printf '%s' "${_rc_monitor_review}" | jq -r '.interrupted // false')
                _rc_mr_reason=$(printf '%s' "${_rc_monitor_review}" | jq -r '.reason // ""')
                _rc_mr_hints=$(printf '%s' "${_rc_monitor_review}" | jq -r '.hintText // ""')
                if [ "${_rc_mr_interrupted}" = "true" ]; then
                    echo ""
                    echo ">> INTERRUPTED at the REVIEW stage - the decision provider requested an interrupt." >&2
                    echo "Reason: ${_rc_mr_reason}" >&2
                    if [ -n "${_rc_mr_hints}" ]; then
                        echo "Hints:" >&2
                        printf '%s\n' "${_rc_mr_hints}" >&2
                    fi
                    echo "Session: ${_rc_session} (re-run with the same session id to resume from where you stopped)" >&2
                    exit 2
                fi
            else
                echo ""
                echo ">> INTERRUPTED at the REVIEW stage - the decision provider requested an interrupt." >&2
                echo "Reason: ${_rc_mr_reason}" >&2
                if [ -n "${_rc_mr_hints}" ]; then
                    echo "Hints:" >&2
                    printf '%s\n' "${_rc_mr_hints}" >&2
                fi
                echo "Session: ${_rc_session} (re-run with the same session id to resume from where you stopped)" >&2
                exit 2
            fi
        fi

        _rc_review=$(invoke_haha_review "${_rc_task}" "${_rc_work}" "${_rc_summary}" "${_rc_feedback}" "${_rc_iter}" "${_rc_session}" "${_rc_rm}" "${_rc_rp}" "${_rc_ra}" "${_rc_rg}" "${_rc_mm}" "${_rc_mp}" "${_rc_ma}" "${_rc_existing}" "${_rc_mr_hints}" "")

        _rc_failed=$(printf '%s' "${_rc_review}" | jq -r '.failed // false')
        if [ "${_rc_failed}" = "true" ]; then
            _rc_rrl_resolved="false"
            if [ "${_rc_interactive}" != "true" ]; then
                _rc_rrl_attempt=1
                while [ "${_rc_rrl_attempt}" -le "${_rc_max_autonomous_retries}" ]; do
                    echo "[AUTONOMOUS] Attempt ${_rc_rrl_attempt}/${_rc_max_autonomous_retries} to resolve REVIEW rate limit" >&2
                    if [ "${_rc_adaptive}" = "true" ]; then
                        _rc_new_prof=$(get_adaptive_profile_switch "${_rc_strategy}" "resource" "${_rc_cur_prof}")
                        if [ -n "${_rc_new_prof}" ] && [ "${_rc_new_prof}" != "${_rc_cur_prof}" ]; then
                            if switch_adaptive_profile "${_rc_session}" "${_rc_new_prof}" "${_rc_cur_prof}"; then
                                _rc_cur_prof="${_rc_new_prof}"
                                _rc_wm="${_SAP_WM}"; _rc_wp="${_SAP_WP}"; _rc_wa="${_SAP_WA}"
                                _rc_rm="${_SAP_RM}"; _rc_rp="${_SAP_RP}"; _rc_ra="${_SAP_RA}"
                                _rc_mm="${_SAP_MM}"; _rc_mp="${_SAP_MP}"; _rc_ma="${_SAP_MA}"
                                _rc_max_iter="${_SAP_MI}"; _rc_backoff="${_SAP_IB}"
                                _rc_throttle="${_SAP_TD}"; _rc_retries="${_SAP_MR}"
                            fi
                        fi
                    fi
                    add_hint "${_rc_session}" "Retry the review after a rate limit." "guidance" "autonomous-resolver" >/dev/null 2>&1 || true
                    sleep "${_rc_backoff}"
                    _rc_review=$(invoke_haha_review "${_rc_task}" "${_rc_work}" "${_rc_summary}" "${_rc_feedback}" "${_rc_iter}" "${_rc_session}" "${_rc_rm}" "${_rc_rp}" "${_rc_ra}" "${_rc_rg}" "${_rc_mm}" "${_rc_mp}" "${_rc_ma}" "${_rc_existing}" "${_rc_mr_hints}" "")
                    _rc_failed=$(printf '%s' "${_rc_review}" | jq -r '.failed // false')
                    if [ "${_rc_failed}" != "true" ]; then
                        _rc_rrl_resolved="true"
                        break
                    fi
                    _rc_rrl_attempt=$((_rc_rrl_attempt + 1))
                done
            elif [ "${_rc_adaptive}" = "true" ]; then
                _rc_new_prof=$(get_adaptive_profile_switch "${_rc_strategy}" "resource" "${_rc_cur_prof}")
                if [ -n "${_rc_new_prof}" ] && [ "${_rc_new_prof}" != "${_rc_cur_prof}" ]; then
                    if switch_adaptive_profile "${_rc_session}" "${_rc_new_prof}" "${_rc_cur_prof}"; then
                        _rc_cur_prof="${_rc_new_prof}"
                        _rc_wm="${_SAP_WM}"; _rc_wp="${_SAP_WP}"; _rc_wa="${_SAP_WA}"
                        _rc_rm="${_SAP_RM}"; _rc_rp="${_SAP_RP}"; _rc_ra="${_SAP_RA}"
                        _rc_mm="${_SAP_MM}"; _rc_mp="${_SAP_MP}"; _rc_ma="${_SAP_MA}"
                        _rc_max_iter="${_SAP_MI}"; _rc_backoff="${_SAP_IB}"
                        _rc_throttle="${_SAP_TD}"; _rc_retries="${_SAP_MR}"
                    fi
                    echo "[ADAPTIVE] Retrying review phase with upgraded profile '${_rc_cur_prof}'" >&2
                    _rc_review=$(invoke_haha_review "${_rc_task}" "${_rc_work}" "${_rc_summary}" "${_rc_feedback}" "${_rc_iter}" "${_rc_session}" "${_rc_rm}" "${_rc_rp}" "${_rc_ra}" "${_rc_rg}" "${_rc_mm}" "${_rc_mp}" "${_rc_ma}" "${_rc_existing}" "${_rc_mr_hints}" "")
                    _rc_failed=$(printf '%s' "${_rc_review}" | jq -r '.failed // false')
                fi
            fi
        fi

        if [ "${_rc_failed}" = "true" ] && [ "${_rc_rrl_resolved}" != "true" ]; then
            echo "[WARN] REVIEW PHASE FAILED - Rate limit, quota error, or no output from reviewer" >&2
            block_iteration "${_rc_session}" "REVIEW PHASE FAILED - Rate limit or quota error from reviewer LLM"
            exit 1
        fi

        _rc_r_out=$(printf '%s' "${_rc_review}" | jq -r '.raw // ""')
        _rc_decision=$(printf '%s' "${_rc_review}" | jq -r '.decision // ""')
        _rc_feedback=$(printf '%s' "${_rc_review}" | jq -r '.feedback // ""')
        _rc_blocked=$(printf '%s' "${_rc_review}" | jq -r '.blocked // false')
        _rc_fallback_reason=$(printf '%s' "${_rc_review}" | jq -r '.fallbackReason // ""')

        if [ "${_rc_decision}" != "SHIP" ] && [ "${_rc_decision}" != "REVISE" ]; then
            echo "[WARN] REVIEW PHASE FAILED - Invalid decision: ${_rc_decision}" >&2
            exit 1
        fi

        if [ "${_rc_blocked}" = "true" ]; then
            echo "[WARN] REVIEW PHASE FAILED - ${_rc_decision}" >&2
            echo "Reason: ${_rc_fallback_reason}" >&2
            exit 1
        fi

        set_review "${_rc_session}" "${_rc_decision}" "${_rc_feedback}" "${_rc_iter}"

        # --- Decision Model Phase (goal tree node evaluation) ---
        _rc_dm_out=$(call_llm_decision "${_rc_task}" "${_rc_work}" "${_rc_summary}" "${_rc_feedback}" "${_rc_iter}" "${_rc_session}" "${_rc_dm}" "${_rc_dp}" "${_rc_da}" "${_rc_ds}" "${_rc_existing}")
        _rc_dm_result=$(printf '%s\n' "${_rc_dm_out}" | cut -d'|' -f1)
        _rc_dm_reasoning=$(printf '%s\n' "${_rc_dm_out}" | cut -d'|' -f2)
        _rc_dm_child_nodes=$(printf '%s\n' "${_rc_dm_out}" | cut -d'|' -f3)
        set_decision "${_rc_session}" "${_rc_dm_result}" "${_rc_dm_reasoning}" "${_rc_dm_child_nodes}" "${_rc_iter}"
        echo "Decision Model: ${_rc_dm_result}"
        [ -n "${_rc_dm_reasoning}" ] && echo "Reasoning: ${_rc_dm_reasoning}"
        [ -n "${_rc_dm_child_nodes}" ] && echo "Child Nodes: ${_rc_dm_child_nodes}"

        if [ "${_rc_dm_result}" = "COMPLETE" ]; then
            echo ""
            echo "======================================================================"
            echo "  COMPLETE after ${_rc_iter} iteration(s)"
            echo "======================================================================"
            echo "Session: ${_rc_session}"
            echo "Complete: $(date)"
            exit 0
        elif [ "${_rc_dm_result}" = "REVISIT" ]; then
            # Update task with decision info, continue running
            _rc_updated_task=$(update_task_for_revisit "${_rc_session}" "${_rc_task}" "${_rc_dm_reasoning}" "${_rc_dm_child_nodes}" "${_rc_iter}")
            _rc_task="${_rc_updated_task}"
            set_task "${_rc_session}" "${_rc_task}"
            _rc_feedback="${_rc_dm_reasoning}"
            echo ""
            echo ">> REVISIT - Task updated. Continue running task updated with information from session/history."
            [ -n "${_rc_dm_reasoning}" ] && echo "${_rc_dm_reasoning}"
            echo ""

            if [ "${_rc_adaptive}" = "true" ]; then
                _rc_new_prof=""
                _rc_trigger=""
                if test_quality_trigger "${_rc_w_out}" "${_rc_r_out}" "${_rc_feedback}"; then
                    _rc_trigger="quality"
                elif test_resource_trigger "${_rc_w_out}" "${_rc_r_out}" "${_rc_feedback}"; then
                    _rc_trigger="resource"
                fi
                if [ -n "${_rc_trigger}" ]; then
                    _rc_new_prof=$(get_adaptive_profile_switch "${_rc_strategy}" "${_rc_trigger}" "${_rc_cur_prof}")
                fi
                if [ -n "${_rc_new_prof}" ] && [ "${_rc_new_prof}" != "${_rc_cur_prof}" ]; then
                    if switch_adaptive_profile "${_rc_session}" "${_rc_new_prof}" "${_rc_cur_prof}"; then
                        _rc_cur_prof="${_rc_new_prof}"
                        _rc_wm="${_SAP_WM}"; _rc_wp="${_SAP_WP}"; _rc_wa="${_SAP_WA}"
                        _rc_rm="${_SAP_RM}"; _rc_rp="${_SAP_RP}"; _rc_ra="${_SAP_RA}"
                        _rc_mm="${_SAP_MM}"; _rc_mp="${_SAP_MP}"; _rc_ma="${_SAP_MA}"
                        _rc_max_iter="${_SAP_MI}"; _rc_backoff="${_SAP_IB}"
                        _rc_throttle="${_SAP_TD}"; _rc_retries="${_SAP_MR}"
                    fi
                fi
            fi
        elif [ "${_rc_dm_result}" = "INDETERMINATE" ]; then
            # Insufficient information - add child nodes to gather more information
            _rc_updated_task=$(update_task_for_revisit "${_rc_session}" "${_rc_task}" "${_rc_dm_reasoning}" "${_rc_dm_child_nodes}" "${_rc_iter}")
            _rc_task="${_rc_updated_task}"
            set_task "${_rc_session}" "${_rc_task}"
            _rc_feedback="${_rc_dm_reasoning}"
            echo ""
            echo ">> INDETERMINATE - Insufficient information to decide. Child nodes added to gather more information."
            [ -n "${_rc_dm_child_nodes}" ] && echo "${_rc_dm_child_nodes}"
            echo ""

            if [ "${_rc_adaptive}" = "true" ]; then
                _rc_new_prof=""
                _rc_trigger=""
                if test_quality_trigger "${_rc_w_out}" "${_rc_r_out}" "${_rc_feedback}"; then
                    _rc_trigger="quality"
                elif test_resource_trigger "${_rc_w_out}" "${_rc_r_out}" "${_rc_feedback}"; then
                    _rc_trigger="resource"
                fi
                if [ -n "${_rc_trigger}" ]; then
                    _rc_new_prof=$(get_adaptive_profile_switch "${_rc_strategy}" "${_rc_trigger}" "${_rc_cur_prof}")
                fi
                if [ -n "${_rc_new_prof}" ] && [ "${_rc_new_prof}" != "${_rc_cur_prof}" ]; then
                    if switch_adaptive_profile "${_rc_session}" "${_rc_new_prof}" "${_rc_cur_prof}"; then
                        _rc_cur_prof="${_rc_new_prof}"
                        _rc_wm="${_SAP_WM}"; _rc_wp="${_SAP_WP}"; _rc_wa="${_SAP_WA}"
                        _rc_rm="${_SAP_RM}"; _rc_rp="${_SAP_RP}"; _rc_ra="${_SAP_RA}"
                        _rc_mm="${_SAP_MM}"; _rc_mp="${_SAP_MP}"; _rc_ma="${_SAP_MA}"
                        _rc_max_iter="${_SAP_MI}"; _rc_backoff="${_SAP_IB}"
                        _rc_throttle="${_SAP_TD}"; _rc_retries="${_SAP_MR}"
                    fi
                fi
            fi
        fi

        if [ "${_rc_decision}" = "SHIP" ]; then
            echo ""
            echo "======================================================================"
            echo "  SHIPPED after ${_rc_iter} iteration(s)"
            echo "======================================================================"
            echo "Session: ${_rc_session}"
            echo "Complete: $(date)"
            exit 0
        else
            echo ""
            echo "REVISE - Feedback for next iteration:"
            echo "${_rc_feedback}"
            echo ""

            if [ "${_rc_adaptive}" = "true" ]; then
                _rc_new_prof=""
                _rc_trigger=""
                if test_quality_trigger "${_rc_w_out}" "${_rc_r_out}" "${_rc_feedback}"; then
                    _rc_trigger="quality"
                elif test_resource_trigger "${_rc_w_out}" "${_rc_r_out}" "${_rc_feedback}"; then
                    _rc_trigger="resource"
                fi
                if [ -n "${_rc_trigger}" ]; then
                    _rc_new_prof=$(get_adaptive_profile_switch "${_rc_strategy}" "${_rc_trigger}" "${_rc_cur_prof}")
                fi
                if [ -n "${_rc_new_prof}" ] && [ "${_rc_new_prof}" != "${_rc_cur_prof}" ]; then
                    if switch_adaptive_profile "${_rc_session}" "${_rc_new_prof}" "${_rc_cur_prof}"; then
                        _rc_cur_prof="${_rc_new_prof}"
                        _rc_wm="${_SAP_WM}"; _rc_wp="${_SAP_WP}"; _rc_wa="${_SAP_WA}"
                        _rc_rm="${_SAP_RM}"; _rc_rp="${_SAP_RP}"; _rc_ra="${_SAP_RA}"
                        _rc_mm="${_SAP_MM}"; _rc_mp="${_SAP_MP}"; _rc_ma="${_SAP_MA}"
                        _rc_max_iter="${_SAP_MI}"; _rc_backoff="${_SAP_IB}"
                        _rc_throttle="${_SAP_TD}"; _rc_retries="${_SAP_MR}"
                    fi
                fi
            fi
        fi

        _rc_iter=$((_rc_iter + 1))
    done

    echo "[WARN] Max iterations (${_rc_max_iter}) reached" >&2
    exit 1
}

# =============================================================================
# MCP SERVER TOOL HANDLERS
# =============================================================================
handle_haha_initialize() {
    _hri_id="${1}"
    _hri_params="${2:-"{}"}"

    _hri_session=$(printf '%s\n' "${_hri_params}" | jq -r '.sessionId // .session_id // "default"')
    _hri_task=$(printf '%s\n' "${_hri_params}" | jq -r '.task // empty')
    _hri_max_iter=$(printf '%s\n' "${_hri_params}" | jq -r '.maxIterations // .max_iterations // 10')
    _hri_backoff=$(printf '%s\n' "${_hri_params}" | jq -r '.initialBackoff // .initial_backoff // 5')
    _hri_throttle=$(printf '%s\n' "${_hri_params}" | jq -r '.throttleDelay // .throttle_delay // 0')
    _hri_retries=$(printf '%s\n' "${_hri_params}" | jq -r '.maxRetries // .max_retries // 3')
    _hri_wm=$(printf '%s\n' "${_hri_params}" | jq -r '.workerModel // .worker_model // empty')
    _hri_wp=$(printf '%s\n' "${_hri_params}" | jq -r '.workerProvider // .worker_provider // empty')
    _hri_wa=$(printf '%s\n' "${_hri_params}" | jq -r '.workerAgent // .worker_agent // "goose"')
    _hri_rm=$(printf '%s\n' "${_hri_params}" | jq -r '.reviewerModel // .reviewer_model // empty')
    _hri_rp=$(printf '%s\n' "${_hri_params}" | jq -r '.reviewerProvider // .reviewer_provider // empty')
    _hri_ra=$(printf '%s\n' "${_hri_params}" | jq -r '.reviewerAgent // .reviewer_agent // "goose"')
    _hri_mm=$(printf '%s\n' "${_hri_params}" | jq -r --arg m "${MONITOR_MODEL:-}" '.monitorModel // .monitor_model // $m // empty')
    _hri_mp=$(printf '%s\n' "${_hri_params}" | jq -r --arg p "${MONITOR_PROVIDER:-}" '.monitorProvider // .monitor_provider // $p // empty')
    _hri_ma=$(printf '%s\n' "${_hri_params}" | jq -r --arg a "${MONITOR_AGENT:-goose}" '.monitorAgent // .monitor_agent // $a // "goose"')
    _hri_dm=$(printf '%s\n' "${_hri_params}" | jq -r '.decisionModel // empty')
    _hri_dp=$(printf '%s\n' "${_hri_params}" | jq -r '.decisionProvider // empty')
    _hri_da=$(printf '%s\n' "${_hri_params}" | jq -r '.decisionAgent // "goose"')
    _hri_ds=$(printf '%s\n' "${_hri_params}" | jq -r '.decisionStrategy // "goal-tree"')
    _hri_ds_provider=$(printf '%s\n' "${_hri_params}" | jq -r --arg d "${DECISION_SERVICE_PROVIDER:-}" '.decisionServiceProvider // .decisionApiProvider // .decision_api_provider // $d')
    _hri_ds_model=$(printf '%s\n' "${_hri_params}" | jq -r --arg d "${DECISION_SERVICE_MODEL:-}" '.decisionServiceModel // .decisionApiModel // .decision_api_model // $d')
    _hri_ds_ship=$(printf '%s\n' "${_hri_params}" | jq -r --arg d "${DECISION_SHIP_MIN_PROBABILITY:-0.95}" '.decisionShipMinProbability // .decision_ship_min_probability // $d')
    _hri_ds_revise=$(printf '%s\n' "${_hri_params}" | jq -r --arg d "${DECISION_REVISE_MIN_PROBABILITY:-0.80}" '.decisionReviseMinProbability // .decision_revise_min_probability // $d')
    _hri_ds_timeout=$(printf '%s\n' "${_hri_params}" | jq -r --arg d "${DECISION_TIMEOUT_SECONDS:-30}" '.decisionTimeoutSeconds // .decision_timeout_seconds // $d')

    _hri_enforced=$(printf '%s\n' "${_hri_params}" | jq -r 'if (.crossModelReviewEnforced == false or .cross_model_review_enforced == false) then "false" else "true" end')
    _hri_wg=$(printf '%s\n' "${_hri_params}" | jq -r '.workGuidelines // .work_guidelines // empty')
    _hri_rg=$(printf '%s\n' "${_hri_params}" | jq -r '.reviewGuidelines // .review_guidelines // empty')

    if [ -z "${_hri_task}" ]; then
        json_response "${_hri_id}" "" "$(mcp_error -32602 "Task is required")"
        return
    fi

    set_task "${_hri_session}" "${_hri_task}"
    set_config "${_hri_session}" "${_hri_wm}" "${_hri_wp}" "${_hri_rm}" "${_hri_rp}" "${_hri_max_iter}" "${_hri_enforced}" "${_hri_wa}" "${_hri_ra}" "${_hri_wg}" "${_hri_rg}" "${_hri_mm}" "${_hri_mp}" "${_hri_ma}" "${_hri_backoff}" "${_hri_throttle}" "${_hri_retries}" "${_hri_dm}" "${_hri_dp}" "${_hri_da}" "${_hri_ds}" "${_hri_ds_provider}" "${_hri_ds_model}" "${_hri_ds_ship}" "${_hri_ds_revise}" "${_hri_ds_timeout}"

    _hri_val=$(validate_cross_model "${_hri_session}")
    _hri_status=$(get_status "${_hri_session}" "${_hri_max_iter}")

    _hri_res=$(jq -n \
        --arg msg "Headless Agentic Harness Adapter initialized for session \"${_hri_session}\"" \
        --argjson status "${_hri_status}" \
        --argjson validation "${_hri_val}" \
        --argjson enforced "${_hri_enforced}" \
        '{success: true, message: $msg, status: $status, crossModelReview: {enforced: $enforced, valid: $validation.valid, warning: $validation.warning}}')

    json_response "${_hri_id}" "${_hri_res}"
}

handle_get_task() {
    _hgt_id="${1}"
    _hgt_params="${2:-"{}"}"
    _hgt_session=$(printf '%s\n' "${_hgt_params}" | jq -r '.sessionId // .session_id // "default"')

    _hgt_task=$(get_task "${_hgt_session}")

    if [ -z "${_hgt_task}" ]; then
        json_response "${_hgt_id}" "" "$(mcp_error -32602 "No task found. Initialize the session first with Haha_initialize.")"
        return
    fi

    _hgt_res=$(printf '%s\n' "${_hgt_task}" | jq '{success: true, task: .task, createdAt: .createdAt}')
    json_response "${_hgt_id}" "${_hgt_res}"
}

handle_submit_work() {
    _hsw_id="${1}"
    _hsw_params="${2:-"{}"}"

    _hsw_session=$(printf '%s\n' "${_hsw_params}" | jq -r '.sessionId // .session_id // "default"')
    _hsw_work=$(printf '%s\n' "${_hsw_params}" | jq -r '.work // empty')
    _hsw_summary=$(printf '%s\n' "${_hsw_params}" | jq -r '.summary // empty')
    _hsw_iter=$(printf '%s\n' "${_hsw_params}" | jq -r '.iteration // empty')

    if [ -z "${_hsw_work}" ] || [ -z "${_hsw_summary}" ] || [ -z "${_hsw_iter}" ]; then
        json_response "${_hsw_id}" "" "$(mcp_error -32602 "work, summary, and iteration are required")"
        return
    fi

    set_work "${_hsw_session}" "${_hsw_work}" "${_hsw_summary}" "${_hsw_iter}"
    _hsw_status=$(get_status "${_hsw_session}")

    _hsw_res=$(jq -n \
        --arg msg "Work submitted for iteration ${_hsw_iter}" \
        --argjson status "${_hsw_status}" \
        '{success: true, message: $msg, status: $status}')

    json_response "${_hsw_id}" "${_hsw_res}"
}

handle_get_work() {
    _hgw_id="${1}"
    _hgw_params="${2:-"{}"}"
    _hgw_session=$(printf '%s\n' "${_hgw_params}" | jq -r '.sessionId // .session_id // "default"')

    _hgw_work=$(get_work "${_hgw_session}")

    if [ -z "${_hgw_work}" ]; then
        json_response "${_hgw_id}" "" "$(mcp_error -32602 "No work submitted yet. Worker must submit work first.")"
        return
    fi

    _hgw_res=$(printf '%s\n' "${_hgw_work}" | jq '{success: true, work: .work, summary: .summary, iteration: .iteration, submittedAt: .submittedAt}')
    json_response "${_hgw_id}" "${_hgw_res}"
}

handle_submit_review() {
    _hsr_id="${1}"
    _hsr_params="${2:-"{}"}"

    _hsr_session=$(printf '%s\n' "${_hsr_params}" | jq -r '.sessionId // .session_id // "default"')
    _hsr_decision=$(printf '%s\n' "${_hsr_params}" | jq -r '.decision // empty')
    _hsr_feedback=$(printf '%s\n' "${_hsr_params}" | jq -r '.feedback // empty')
    _hsr_iter=$(printf '%s\n' "${_hsr_params}" | jq -r '.iteration // empty')

    if [ -z "${_hsr_decision}" ] || [ -z "${_hsr_iter}" ]; then
        json_response "${_hsr_id}" "" "$(mcp_error -32602 "decision and iteration are required")"
        return
    fi

    if [ "${_hsr_decision}" = "REVISE" ] && [ -z "${_hsr_feedback}" ]; then
        json_response "${_hsr_id}" "" "$(mcp_error -32602 "Feedback is required when decision is REVISE")"
        return
    fi

    set_review "${_hsr_session}" "${_hsr_decision}" "${_hsr_feedback}" "${_hsr_iter}"
    _hsr_status=$(get_status "${_hsr_session}")

    _hsr_res=$(jq -n \
        --arg msg "Review submitted: ${_hsr_decision}" \
        --arg decision "${_hsr_decision}" \
        --arg feedback "${_hsr_feedback}" \
        --argjson status "${_hsr_status}" \
        '{success: true, message: $msg, decision: $decision, feedback: $feedback, status: $status}')

    json_response "${_hsr_id}" "${_hsr_res}"
}

handle_get_feedback() {
    _hgf_id="${1}"
    _hgf_params="${2:-"{}"}"
    _hgf_session=$(printf '%s\n' "${_hgf_params}" | jq -r '.sessionId // .session_id // "default"')

    _hgf_rev_res=$(get_review_result "${_hgf_session}")
    _hgf_feedback=$(get_feedback "${_hgf_session}")
    _hgf_status=$(get_status "${_hgf_session}")

    if [ -z "${_hgf_rev_res}" ]; then
        json_response "${_hgf_id}" "" "$(mcp_error -32602 "No review completed yet. Reviewer must submit review first.")"
        return
    fi

    if [ "${_hgf_rev_res}" = "SHIP" ]; then
        _hgf_res=$(jq -n \
            --argjson status "${_hgf_status}" \
            '{success: true, shipped: true, message: "Work approved! SHIPPED.", status: $status}')
        json_response "${_hgf_id}" "${_hgf_res}"
        return
    fi

    _hgf_res=$(jq -n \
        --arg feedback "${_hgf_feedback}" \
        --argjson iteration "$(printf '%s\n' "${_hgf_status}" | jq -r '.currentIteration')" \
        --argjson status "${_hgf_status}" \
        '{success: true, shipped: false, feedback: $feedback, iteration: $iteration, status: $status}')
    json_response "${_hgf_id}" "${_hgf_res}"
}

handle_get_status() {
    _hgs_id="${1}"
    _hgs_params="${2:-"{}"}"
    _hgs_session=$(printf '%s\n' "${_hgs_params}" | jq -r '.sessionId // .session_id // "default"')

    _hgs_cfg=$(get_config "${_hgs_session}")
    if [ -n "${_hgs_cfg}" ]; then
        _hgs_max_iter=$(printf '%s\n' "${_hgs_cfg}" | jq -r '.maxIterations // 10')
    else
        _hgs_max_iter=10
    fi

    _hgs_status=$(get_status "${_hgs_session}" "${_hgs_max_iter}")
    _hgs_res=$(printf '%s\n' "${_hgs_status}" | jq '{success: true} + .')
    json_response "${_hgs_id}" "${_hgs_res}"
}

handle_add_hint() {
    _hah_id="${1}"
    _hah_params="${2:-"{}"}"
    _hah_session=$(printf '%s\n' "${_hah_params}" | jq -r '.sessionId // .session_id // "default"')
    _hah_text=$(printf '%s\n' "${_hah_params}" | jq -r '.text // .hint // empty')
    _hah_type=$(printf '%s\n' "${_hah_params}" | jq -r '.type // .hintType // "guidance"')
    _hah_source=$(printf '%s\n' "${_hah_params}" | jq -r '.source // .hintSource // "manual"')
    if [ -z "${_hah_text}" ]; then
        json_response "${_hah_id}" "" "$(mcp_error -32602 "text is required")"
        return
    fi
    _hah_hint=$(add_haha_hint "${_hah_session}" "${_hah_text}" "${_hah_type}" "${_hah_source}")
    _hah_status=$(get_status "${_hah_session}")
    _hah_res=$(jq -n --arg msg "Hint added. It will be injected into the next Work and Review stages." \
        --argjson hint "${_hah_hint}" --argjson status "${_hah_status}" \
        '{success:true,message:$msg,hint:$hint,pendingHints:($status.pendingHints // [])}')
    json_response "${_hah_id}" "${_hah_res}"
}

handle_resume() {
    _hr_id="${1}"
    _hr_params="${2:-"{}"}"
    _hr_session=$(printf '%s\n' "${_hr_params}" | jq -r '.sessionId // .session_id // "default"')
    _hr_interactive=$(printf '%s\n' "${_hr_params}" | jq -r '.i // false')
    _hr_mode="autonomous"
    if [ "${_hr_interactive}" = "true" ]; then _hr_mode="interactive"; fi
    _hr_max_retries=$(printf '%s\n' "${_hr_params}" | jq -r '.maxAutonomousRetries // 3')

    _hr_checkpoint_file=$(get_state_file "${_hr_session}" "monitor-checkpoint.json")
    if [ ! -f "${_hr_checkpoint_file}" ]; then
        json_response "${_hr_id}" "" "$(mcp_error -32602 "No checkpoint found for session. Nothing to resume.")"
        return
    fi
    _hr_ckpt_status=$(printf '%s' "$(cat "${_hr_checkpoint_file}")" | jq -r '.status // empty' 2>/dev/null || echo "")
    if [ "${_hr_ckpt_status}" != "interrupted" ]; then
        json_response "${_hr_id}" "" "$(mcp_error -32602 "Session is not interrupted (status: ${_hr_ckpt_status}). Nothing to resume.")"
        return
    fi
    _hr_stage=$(printf '%s' "$(cat "${_hr_checkpoint_file}")" | jq -r '.stage // ""' 2>/dev/null || echo "")
    _hr_iteration=$(printf '%s' "$(cat "${_hr_checkpoint_file}")" | jq -r '.iteration // 1' 2>/dev/null || echo "1")
    _hr_reason=$(printf '%s' "$(cat "${_hr_checkpoint_file}")" | jq -r '.reason // ""' 2>/dev/null || echo "")
    _hr_hint_text=$(printf '%s' "$(cat "${_hr_checkpoint_file}")" | jq -r '.hintText // ""' 2>/dev/null || echo "")

    rm -f "${_hr_checkpoint_file}"

    _hr_status=$(get_status "${_hr_session}")
    _hr_res=$(jq -n \
        --arg msg "Resumed session ${_hr_session} at stage ${_hr_stage}, iteration ${_hr_iteration}" \
        --arg session "${_hr_session}" \
        --arg stage "${_hr_stage}" \
        --arg iteration "${_hr_iteration}" \
        --arg reason "${_hr_reason}" \
        --arg mode "${_hr_mode}" \
        --arg hints "${_hr_hint_text}" \
        --argjson status "${_hr_status}" \
        '{success:true,message:$msg,sessionId:$session,resumedFrom:{stage:$stage,iteration:($iteration|tonumber),reason:$reason},mode:$mode,hintsInjected:$hints,status:$status,iterations:($iteration|tonumber)}')
    json_response "${_hr_id}" "${_hr_res}"
}

# Source the headless harness adapter module
. "${SCRIPT_DIR}/haha-harness-adapter.sh"

# Source the pool runner module (heterogeneous agent pool: task DAG, git
# worktrees, coordinator, sequential merge queue, capsule evidence ledger)
. "${SCRIPT_DIR}/pool-runner.sh"

handle_harness_adapter_run() {
    _hdr_id="${1}"
    _hdr_params="${2:-"{}"}"
    _hdr_session=$(printf '%s\n' "${_hdr_params}" | jq -r '.sessionId // .session_id // ""')
    _hdr_task=$(printf '%s\n' "${_hdr_params}" | jq -r '.task // empty')
    _hdr_harness=$(printf '%s\n' "${_hdr_params}" | jq -r '.harness // "anthropic/claude-code"')
    _hdr_max_iter=$(printf '%s\n' "${_hdr_params}" | jq -r '.maxIterations // 10')
    _hdr_max_retries=$(printf '%s\n' "${_hdr_params}" | jq -r '.maxAutonomousRetries // 3')
    _hdr_wg=$(printf '%s\n' "${_hdr_params}" | jq -r '.workGuidelines // ""')
    _hdr_rg=$(printf '%s\n' "${_hdr_params}" | jq -r '.reviewGuidelines // ""')
    _hdr_tier=$(printf '%s\n' "${_hdr_params}" | jq -r '.tier // "ultra"')

    if [ -z "${_hdr_task}" ]; then
        json_response "${_hdr_id}" "" "$(mcp_error -32602 "task is required")"
        return
    fi

    if ! _hdr_result=$(invoke_haha_harness_adapter_run "${_hdr_task}" "${_hdr_harness}" "${_hdr_max_iter}" "${_hdr_max_retries}" "${_hdr_wg}" "${_hdr_rg}" "${_hdr_session}" "${_hdr_tier}"); then
        : # The adapter emits its failure result on stdout.
    fi
    if [ -z "${_hdr_result}" ]; then
        _hdr_result='{"success":false,"error":"adapter run failed"}'
    fi
    json_response "${_hdr_id}" "${_hdr_result}"
}

handle_harness_adapter_mixed_mode() {
    _hmrm_id="${1}"
    _hmrm_params="${2:-"{}"}"
    _hmrm_prefix=$(printf '%s\n' "${_hmrm_params}" | jq -r '.sessionIdPrefix // .session_id_prefix // ""')
    _hmrm_task=$(printf '%s\n' "${_hmrm_params}" | jq -r '.task // empty')
    _hmrm_harnesses=$(printf '%s\n' "${_hmrm_params}" | jq -r 'if (.harnesses | type) == "array" then (.harnesses | join(" ")) else (.harnesses // "anthropic/claude-code") end')
    _hmrm_max_iter=$(printf '%s\n' "${_hmrm_params}" | jq -r '.maxIterations // 10')
    _hmrm_max_retries=$(printf '%s\n' "${_hmrm_params}" | jq -r '.maxAutonomousRetries // 3')
    _hmrm_wg=$(printf '%s\n' "${_hmrm_params}" | jq -r '.workGuidelines // ""')
    _hmrm_rg=$(printf '%s\n' "${_hmrm_params}" | jq -r '.reviewGuidelines // ""')
    _hmrm_tier=$(printf '%s\n' "${_hmrm_params}" | jq -r '.tier // "ultra"')
    _hmrm_max_parallel=$(printf '%s\n' "${_hmrm_params}" | jq -r '.maxParallel // 0')
    _hmrm_timeout=$(printf '%s\n' "${_hmrm_params}" | jq -r '.timeoutSeconds // 0')

    if [ -z "${_hmrm_task}" ]; then
        json_response "${_hmrm_id}" "" "$(mcp_error -32602 "task is required")"
        return
    fi

    if ! _hmrm_result=$(invoke_haha_harness_adapter_mixed_mode "${_hmrm_harnesses}" "${_hmrm_task}" "${_hmrm_max_iter}" "${_hmrm_max_retries}" "${_hmrm_wg}" "${_hmrm_rg}" "${_hmrm_prefix}" "${_hmrm_tier}" "${_hmrm_max_parallel}" "${_hmrm_timeout}"); then
        : # The adapter emits its failure result on stdout.
    fi
    if [ -z "${_hmrm_result}" ]; then
        _hmrm_result='{"success":false,"error":"multi-harness adapter run failed"}'
    fi
    json_response "${_hmrm_id}" "${_hmrm_result}"
}

handle_get_config() {
    _hgc_id="${1}"
    _hgc_params="${2:-"{}"}"
    _hgc_session=$(printf '%s\n' "${_hgc_params}" | jq -r '.sessionId // .session_id // "default"')

    _hgc_cfg=$(get_config "${_hgc_session}")

    if [ -z "${_hgc_cfg}" ]; then
        json_response "${_hgc_id}" "" "$(mcp_error -32602 "No configuration found. Initialize the session first with Haha_initialize.")"
        return
    fi

    _hgc_val=$(validate_cross_model "${_hgc_session}")
    _hgc_diag=$(dp_get_settings "${_hgc_cfg}")

    _hgc_res=$(jq -n \
        --argjson config "${_hgc_cfg}" \
        --argjson validation "${_hgc_val}" \
        --argjson decisionDiagnostics "${_hgc_diag}" \
        '{success: true, config: {workerModel: $config.workerModel, workerProvider: $config.workerProvider, workerAgent: $config.workerAgent, reviewerModel: $config.reviewerModel, reviewerProvider: $config.reviewerProvider, reviewerAgent: $config.reviewerAgent, monitorModel: $config.monitorModel, monitorProvider: $config.monitorProvider, monitorAgent: $config.monitorAgent, decisionModel: ($config.decisionModel // null), decisionProvider: ($config.decisionProvider // null), decisionAgent: ($config.decisionAgent // null), decisionStrategy: ($config.decisionStrategy // null), decisionServiceProvider: ($config.decisionServiceProvider // null), decisionServiceModel: ($config.decisionServiceModel // null), decisionShipMinProbability: ($config.decisionShipMinProbability // null), decisionReviseMinProbability: ($config.decisionReviseMinProbability // null), decisionTimeoutSeconds: ($config.decisionTimeoutSeconds // null), maxIterations: $config.maxIterations, crossModelReviewEnforced: $config.crossModelReviewEnforced, workGuidelines: $config.workGuidelines, reviewGuidelines: $config.reviewGuidelines, configuredAt: $config.configuredAt}, crossModelReview: {enforced: $config.crossModelReviewEnforced, valid: $validation.valid, warning: $validation.warning}, decisionDiagnostics: $decisionDiagnostics}')

    json_response "${_hgc_id}" "${_hgc_res}"
}

handle_reset() {
    _hr_id="${1}"
    _hr_params="${2:-"{}"}"
    _hr_session=$(printf '%s\n' "${_hr_params}" | jq -r '.sessionId // .session_id // "default"')

    reset_session "${_hr_session}"

    _hr_res=$(jq -n --arg msg "Session \"${_hr_session}\" has been reset" '{success: true, message: $msg}')
    json_response "${_hr_id}" "${_hr_res}"
}

handle_block() {
    _hb_id="${1}"
    _hb_params="${2:-"{}"}"

    _hb_session=$(printf '%s\n' "${_hb_params}" | jq -r '.sessionId // .session_id // "default"')
    _hb_reason=$(printf '%s\n' "${_hb_params}" | jq -r '.reason // empty')

    if [ -z "${_hb_reason}" ]; then
        json_response "${_hb_id}" "" "$(mcp_error -32602 "Reason is required for blocking")"
        return
    fi

    block_iteration "${_hb_session}" "${_hb_reason}"

    _hb_res=$(jq -n --arg msg "Iteration blocked" --arg reason "${_hb_reason}" '{success: true, message: $msg, reason: $reason}')
    json_response "${_hb_id}" "${_hb_res}"
}

handle_run() {
    _hrun_id="${1}"
    _hrun_params="${2:-"{}"}"

    _hrun_session=$(printf '%s\n' "${_hrun_params}" | jq -r '.sessionId // .session_id // "default"')
    _hrun_task=$(printf '%s\n' "${_hrun_params}" | jq -r '.task // empty')
    _hrun_max_iter=$(printf '%s\n' "${_hrun_params}" | jq -r '.maxIterations // .max_iterations // 10')
    _hrun_backoff=$(printf '%s\n' "${_hrun_params}" | jq -r '.initialBackoff // .initial_backoff // 5')
    _hrun_throttle=$(printf '%s\n' "${_hrun_params}" | jq -r '.throttleDelay // .throttle_delay // 0')
    _hrun_retries=$(printf '%s\n' "${_hrun_params}" | jq -r '.maxRetries // .max_retries // 3')
    _hrun_adaptive=$(printf '%s\n' "${_hrun_params}" | jq -r '.enableAdaptive // .enable_adaptive // false')
    _hrun_strategy=$(printf '%s\n' "${_hrun_params}" | jq -r '.adaptiveStrategy // .adaptive_strategy // "balanced"')
    _hrun_cur_prof=$(printf '%s\n' "${_hrun_params}" | jq -r '.profile // empty')
    _hrun_wm=$(printf '%s\n' "${_hrun_params}" | jq -r '.workerModel // .worker_model // empty')
    _hrun_wp=$(printf '%s\n' "${_hrun_params}" | jq -r '.workerProvider // .worker_provider // empty')
    _hrun_wa=$(printf '%s\n' "${_hrun_params}" | jq -r '.workerAgent // .worker_agent // "goose"')
    _hrun_rm=$(printf '%s\n' "${_hrun_params}" | jq -r '.reviewerModel // empty')
    _hrun_rp=$(printf '%s\n' "${_hrun_params}" | jq -r '.reviewerProvider // empty')
    _hrun_ra=$(printf '%s\n' "${_hrun_params}" | jq -r '.reviewerAgent // "goose"')
    _hrun_enforced=$(printf '%s\n' "${_hrun_params}" | jq -r 'if .crossModelReviewEnforced == false then "false" else "true" end')
    _hrun_wg=$(printf '%s\n' "${_hrun_params}" | jq -r '.workGuidelines // empty')
    _hrun_rg=$(printf '%s\n' "${_hrun_params}" | jq -r '.reviewGuidelines // empty')
    _hrun_mm=$(printf '%s\n' "${_hrun_params}" | jq -r --arg m "${MONITOR_MODEL:-}" '.monitorModel // $m // empty')
    _hrun_mp=$(printf '%s\n' "${_hrun_params}" | jq -r --arg p "${MONITOR_PROVIDER:-}" '.monitorProvider // $p // empty')
    _hrun_ma=$(printf '%s\n' "${_hrun_params}" | jq -r --arg a "${MONITOR_AGENT:-goose}" '.monitorAgent // $a // "goose"')
    _hrun_dm=$(printf '%s\n' "${_hrun_params}" | jq -r '.decisionModel // empty')
    _hrun_dp=$(printf '%s\n' "${_hrun_params}" | jq -r '.decisionProvider // empty')
    _hrun_da=$(printf '%s\n' "${_hrun_params}" | jq -r '.decisionAgent // "goose"')
    _hrun_ds=$(printf '%s\n' "${_hrun_params}" | jq -r '.decisionStrategy // "goal-tree"')
    _hrun_ds_provider=$(printf '%s\n' "${_hrun_params}" | jq -r --arg d "${DECISION_SERVICE_PROVIDER:-}" '.decisionServiceProvider // .decisionApiProvider // .decision_api_provider // $d')
    _hrun_ds_model=$(printf '%s\n' "${_hrun_params}" | jq -r --arg d "${DECISION_SERVICE_MODEL:-}" '.decisionServiceModel // .decisionApiModel // .decision_api_model // $d')
    _hrun_ds_ship=$(printf '%s\n' "${_hrun_params}" | jq -r --arg d "${DECISION_SHIP_MIN_PROBABILITY:-0.95}" '.decisionShipMinProbability // .decision_ship_min_probability // $d')
    _hrun_ds_revise=$(printf '%s\n' "${_hrun_params}" | jq -r --arg d "${DECISION_REVISE_MIN_PROBABILITY:-0.80}" '.decisionReviseMinProbability // .decision_revise_min_probability // $d')
    _hrun_ds_timeout=$(printf '%s\n' "${_hrun_params}" | jq -r --arg d "${DECISION_TIMEOUT_SECONDS:-30}" '.decisionTimeoutSeconds // .decision_timeout_seconds // $d')
    _hrun_interactive=$(printf '%s\n' "${_hrun_params}" | jq -r '.i // false')
    _hrun_mode="autonomous"
    if [ "${_hrun_interactive}" = "true" ]; then _hrun_mode="interactive"; fi
    _hrun_max_autonomous_retries=$(printf '%s\n' "${_hrun_params}" | jq -r '.maxAutonomousRetries // 3')


    # --- Resume support for handle_run ---
    _hrun_resume_from_iter=1
    _hrun_checkpoint_file=$(get_state_file "${_hrun_session}" "monitor-checkpoint.json")
    if [ -f "${_hrun_checkpoint_file}" ]; then
        _hrun_ckpt_status=$(printf '%s' "$(cat "${_hrun_checkpoint_file}")" | jq -r '.status // empty' 2>/dev/null || echo "")
        if [ "${_hrun_ckpt_status}" = "interrupted" ]; then
            _hrun_resume_from_iter=$(printf '%s' "$(cat "${_hrun_checkpoint_file}")" | jq -r '.iteration // 1' 2>/dev/null || echo "1")
            rm -f "${_hrun_checkpoint_file}"
        fi
    fi

    if [ -z "${_hrun_task}" ]; then
        json_response "${_hrun_id}" "" "$(mcp_error -32602 "Task is required")"
        return
    fi

    if [ -z "${_hrun_wm}" ] || [ -z "${_hrun_wp}" ] || [ -z "${_hrun_rm}" ] || [ -z "${_hrun_rp}" ]; then
        json_response "${_hrun_id}" "" "$(mcp_error -32602 "workerModel, workerProvider, reviewerModel, and reviewerProvider are required")"
        return
    fi

    set_task "${_hrun_session}" "${_hrun_task}"
    set_config "${_hrun_session}" "${_hrun_wm}" "${_hrun_wp}" "${_hrun_rm}" "${_hrun_rp}" "${_hrun_max_iter}" "${_hrun_enforced}" "${_hrun_wa}" "${_hrun_ra}" "${_hrun_wg}" "${_hrun_rg}" "${_hrun_mm}" "${_hrun_mp}" "${_hrun_ma}" "${_hrun_backoff}" "${_hrun_throttle}" "${_hrun_retries}" "${_hrun_dm}" "${_hrun_dp}" "${_hrun_da}" "${_hrun_ds}" "${_hrun_ds_provider}" "${_hrun_ds_model}" "${_hrun_ds_ship}" "${_hrun_ds_revise}" "${_hrun_ds_timeout}"

    if [ "${_hrun_adaptive}" = "true" ]; then
        case "${_hrun_strategy}" in
            quality|price|balanced) ;;
            *) _hrun_strategy="balanced" ;;
        esac
        if [ -z "${_hrun_cur_prof}" ]; then
            # Start from the dynamic harness catalog using the strategy's start tier
            _hrun_start_harness="$(get_harness_for_agent "${_hrun_wa}")"
            if [ -z "${_hrun_start_harness}" ]; then
                _hrun_start_harness="nvidia/goose"
            fi
            case "${_hrun_strategy}" in
                quality) _hrun_start_tier="ultra" ;;
                price)   _hrun_start_tier="lite" ;;
                *)       _hrun_start_tier="pro" ;;
            esac
            _hrun_cur_prof="${_hrun_start_harness}|${_hrun_start_tier}"
        fi
    fi

    _hrun_feedback=""
    _hrun_i=1

    if [ "${_hrun_i}" -lt "${_hrun_resume_from_iter}" ]; then
        _hrun_i="${_hrun_resume_from_iter}"
    fi

    while [ "${_hrun_i}" -le "${_hrun_max_iter}" ]; do
        _hrun_existing="false"
        if [ "${_hrun_i}" -gt 1 ]; then
            _hrun_existing="true"
        fi

        # --- MONITOR STAGE (wraps Work and Review; can interrupt and inject hints) ---
        _hrun_monitor_work=$(invoke_haha_monitor_stage "${_hrun_session}" "work" "${_hrun_i}" "${_hrun_task}" "" "" "${_hrun_feedback}" "${_hrun_wg}")
        _hrun_mw_interrupted=$(printf '%s' "${_hrun_monitor_work}" | jq -r '.interrupted // false')
        _hrun_mw_reason=$(printf '%s' "${_hrun_monitor_work}" | jq -r '.reason // ""')
        _hrun_mw_hints=$(printf '%s' "${_hrun_monitor_work}" | jq -r '.hintText // ""')
        if [ "${_hrun_mw_interrupted}" = "true" ]; then
            if [ "${_hrun_interactive}" != "true" ]; then
                _hrun_autonomous_resolved="false"
                _hrun_autonomous_attempt=1
                while [ "${_hrun_autonomous_attempt}" -le "${_hrun_max_autonomous_retries}" ]; do
                    if [ "${_hrun_adaptive}" = "true" ]; then
                        _hrun_new_prof=$(get_adaptive_profile_switch "${_hrun_strategy}" "resource" "${_hrun_cur_prof}")
                        if [ -n "${_hrun_new_prof}" ] && [ "${_hrun_new_prof}" != "${_hrun_cur_prof}" ]; then
                            if switch_adaptive_profile "${_hrun_session}" "${_hrun_new_prof}" "${_hrun_cur_prof}"; then
                                _hrun_cur_prof="${_hrun_new_prof}"
                                _hrun_wm="${_SAP_WM}"; _hrun_wp="${_SAP_WP}"; _hrun_wa="${_SAP_WA}"
                                _hrun_rm="${_SAP_RM}"; _hrun_rp="${_SAP_RP}"; _hrun_ra="${_SAP_RA}"
                                _hrun_mm="${_SAP_MM}"; _hrun_mp="${_SAP_MP}"; _hrun_ma="${_SAP_MA}"
                                _hrun_max_iter="${_SAP_MI}"; _hrun_backoff="${_SAP_IB}"
                                _hrun_throttle="${_SAP_TD}"; _hrun_retries="${_SAP_MR}"
                                _hrun_autonomous_resolved="true"
                                break
                            fi
                        fi
                    fi
                    add_hint "${_hrun_session}" "Proceed with the work despite the previous interrupt." "guidance" "autonomous-resolver" >/dev/null 2>&1 || true
                    _hrun_monitor_work=$(invoke_haha_monitor_stage "${_hrun_session}" "work" "${_hrun_i}" "${_hrun_task}" "" "" "${_hrun_feedback}" "${_hrun_wg}")
                    _hrun_mw_interrupted=$(printf '%s' "${_hrun_monitor_work}" | jq -r '.interrupted // false')
                    if [ "${_hrun_mw_interrupted}" != "true" ]; then
                        _hrun_autonomous_resolved="true"
                        break
                    fi
                    _hrun_autonomous_attempt=$((_hrun_autonomous_attempt + 1))
                done
                if [ "${_hrun_autonomous_resolved}" != "true" ]; then
                    _hrun_status=$(get_status "${_hrun_session}" "${_hrun_max_iter}")
                    _hrun_res=$(jq -n --arg msg "AUTONOMOUS: Unresolved WORK-stage interrupt after ${_hrun_max_autonomous_retries} attempts: ${_hrun_mw_reason}" --arg stage "work" \
                        --arg reason "${_hrun_mw_reason}" --arg hints "${_hrun_mw_hints}" \
                        --argjson status "${_hrun_status}" --argjson iter "${_hrun_i}" \
                        '{success:false,interrupted:true,message:$msg,stage:$stage,reason:$reason,hints:$hints,status:$status,iterations:$iter,blocked:true}')
                    json_response "${_hrun_id}" "${_hrun_res}"
                    return
                fi
                # Re-check monitor after resolution
                _hrun_monitor_work=$(invoke_haha_monitor_stage "${_hrun_session}" "work" "${_hrun_i}" "${_hrun_task}" "" "" "${_hrun_feedback}" "${_hrun_wg}")
                _hrun_mw_interrupted=$(printf '%s' "${_hrun_monitor_work}" | jq -r '.interrupted // false')
                _hrun_mw_reason=$(printf '%s' "${_hrun_monitor_work}" | jq -r '.reason // ""')
                _hrun_mw_hints=$(printf '%s' "${_hrun_monitor_work}" | jq -r '.hintText // ""')
                if [ "${_hrun_mw_interrupted}" = "true" ]; then
                    _hrun_status=$(get_status "${_hrun_session}" "${_hrun_max_iter}")
                    _hrun_res=$(jq -n --arg msg "INTERRUPTED at the WORK stage: ${_hrun_mw_reason}" --arg stage "work" \
                        --arg reason "${_hrun_mw_reason}" --arg hints "${_hrun_mw_hints}" \
                        --argjson status "${_hrun_status}" --argjson iter "${_hrun_i}" \
                        '{success:false,interrupted:true,message:$msg,stage:$stage,reason:$reason,hints:$hints,status:$status,iterations:$iter}')
                    json_response "${_hrun_id}" "${_hrun_res}"
                    return
                fi
            else
                _hrun_status=$(get_status "${_hrun_session}" "${_hrun_max_iter}")
                _hrun_res=$(jq -n --arg msg "INTERRUPTED at the WORK stage: ${_hrun_mw_reason}" --arg stage "work" \
                    --arg reason "${_hrun_mw_reason}" --arg hints "${_hrun_mw_hints}" \
                    --argjson status "${_hrun_status}" --argjson iter "${_hrun_i}" \
                    '{success:false,interrupted:true,message:$msg,stage:$stage,reason:$reason,hints:$hints,status:$status,iterations:$iter}')
                json_response "${_hrun_id}" "${_hrun_res}"
                return
            fi
        fi

        _hrun_w_out=$(call_llm_worker "${_hrun_task}" "${_hrun_feedback}" "${_hrun_i}" "${_hrun_session}" "${_hrun_wm}" "${_hrun_wp}" "${_hrun_wa}" "${_hrun_wg}" "${_hrun_existing}" "${_hrun_mw_hints}" || true)

        case "${_hrun_w_out}" in
            RATE_LIMIT_EXCEEDED*|'')
                _hrun_wrl_resolved="false"
                if [ "${_hrun_interactive}" != "true" ]; then
                    _hrun_wrl_attempt=1
                    while [ "${_hrun_wrl_attempt}" -le "${_hrun_max_autonomous_retries}" ]; do
                        if [ "${_hrun_adaptive}" = "true" ]; then
                            _hrun_new_prof=$(get_adaptive_profile_switch "${_hrun_strategy}" "resource" "${_hrun_cur_prof}")
                            if [ -n "${_hrun_new_prof}" ] && [ "${_hrun_new_prof}" != "${_hrun_cur_prof}" ]; then
                                if switch_adaptive_profile "${_hrun_session}" "${_hrun_new_prof}" "${_hrun_cur_prof}"; then
                                    _hrun_cur_prof="${_hrun_new_prof}"
                                    _hrun_wm="${_SAP_WM}"; _hrun_wp="${_SAP_WP}"; _hrun_wa="${_SAP_WA}"
                                    _hrun_rm="${_SAP_RM}"; _hrun_rp="${_SAP_RP}"; _hrun_ra="${_SAP_RA}"
                                    _hrun_mm="${_SAP_MM}"; _hrun_mp="${_SAP_MP}"; _hrun_ma="${_SAP_MA}"
                                    _hrun_max_iter="${_SAP_MI}"; _hrun_backoff="${_SAP_IB}"
                                    _hrun_throttle="${_SAP_TD}"; _hrun_retries="${_SAP_MR}"
                                fi
                            fi
                        fi
                        add_hint "${_hrun_session}" "Retry the work after a rate limit." "guidance" "autonomous-resolver" >/dev/null 2>&1 || true
                        sleep "${_hrun_backoff}"
                        _hrun_w_out=$(call_llm_worker "${_hrun_task}" "${_hrun_feedback}" "${_hrun_i}" "${_hrun_session}" "${_hrun_wm}" "${_hrun_wp}" "${_hrun_wa}" "${_hrun_wg}" "${_hrun_existing}" "${_hrun_mw_hints}" || true)
                        case "${_hrun_w_out}" in
                            RATE_LIMIT_EXCEEDED*|'') _hrun_wrl_resolved="false" ;;
                            *) _hrun_wrl_resolved="true" ;;
                        esac
                        [ "${_hrun_wrl_resolved}" = "true" ] && break
                        _hrun_wrl_attempt=$((_hrun_wrl_attempt + 1))
                    done
                elif [ "${_hrun_adaptive}" = "true" ]; then
                    _hrun_new_prof=$(get_adaptive_profile_switch "${_hrun_strategy}" "resource" "${_hrun_cur_prof}")
                    if [ -n "${_hrun_new_prof}" ] && [ "${_hrun_new_prof}" != "${_hrun_cur_prof}" ]; then
                        if switch_adaptive_profile "${_hrun_session}" "${_hrun_new_prof}" "${_hrun_cur_prof}"; then
                            _hrun_cur_prof="${_hrun_new_prof}"
                            _hrun_wm="${_SAP_WM}"; _hrun_wp="${_SAP_WP}"; _hrun_wa="${_SAP_WA}"
                            _hrun_rm="${_SAP_RM}"; _hrun_rp="${_SAP_RP}"; _hrun_ra="${_SAP_RA}"
                            _hrun_mm="${_SAP_MM}"; _hrun_mp="${_SAP_MP}"; _hrun_ma="${_SAP_MA}"
                            _hrun_max_iter="${_SAP_MI}"; _hrun_backoff="${_SAP_IB}"
                            _hrun_throttle="${_SAP_TD}"; _hrun_retries="${_SAP_MR}"
                        fi
                        _hrun_w_out=$(call_llm_worker "${_hrun_task}" "${_hrun_feedback}" "${_hrun_i}" "${_hrun_session}" "${_hrun_wm}" "${_hrun_wp}" "${_hrun_wa}" "${_hrun_wg}" "${_hrun_existing}" "${_hrun_mw_hints}" || true)
                    fi
                fi
                ;;
        esac

        case "${_hrun_w_out}" in
            RATE_LIMIT_EXCEEDED*|'')
                block_iteration "${_hrun_session}" "WORK PHASE FAILED - Rate limit or quota error from worker LLM"
                json_response "${_hrun_id}" "" "$(mcp_error -32603 "WORK PHASE FAILED - Rate limit, quota error, or no output from worker")"
                return
                ;;
        esac

        _hrun_w_file="$(get_state_file "${_hrun_session}" "work.out")"
        printf '%s\n' "${_hrun_w_out}" > "${_hrun_w_file}"

        _hrun_parsed=$(parse_worker_output "${_hrun_w_out}" "${_hrun_session}" "${_hrun_mm}" "${_hrun_mp}" "${_hrun_ma}" "${_hrun_w_file}")
        _hrun_work=$(printf '%s\n' "${_hrun_parsed}" | cut -d'|' -f1)
        _hrun_summary=$(printf '%s\n' "${_hrun_parsed}" | cut -d'|' -f2)

        if [ -z "${_hrun_work}" ] || [ -z "${_hrun_summary}" ]; then
            json_response "${_hrun_id}" "" "$(mcp_error -32603 "WORK PHASE FAILED - Could not parse output")"
            return
        fi

        set_work "${_hrun_session}" "${_hrun_work}" "${_hrun_summary}" "${_hrun_i}"

        # --- MONITOR STAGE (wraps the Review stage) ---
        _hrun_monitor_review=$(invoke_haha_monitor_stage "${_hrun_session}" "review" "${_hrun_i}" "${_hrun_task}" "${_hrun_work}" "${_hrun_summary}" "${_hrun_feedback}" "${_hrun_rg}")
        _hrun_mr_interrupted=$(printf '%s' "${_hrun_monitor_review}" | jq -r '.interrupted // false')
        _hrun_mr_reason=$(printf '%s' "${_hrun_monitor_review}" | jq -r '.reason // ""')
        _hrun_mr_hints=$(printf '%s' "${_hrun_monitor_review}" | jq -r '.hintText // ""')
        if [ "${_hrun_mr_interrupted}" = "true" ]; then
            if [ "${_hrun_interactive}" != "true" ]; then
                _hrun_autonomous_resolved="false"
                _hrun_autonomous_attempt=1
                while [ "${_hrun_autonomous_attempt}" -le "${_hrun_max_autonomous_retries}" ]; do
                    if [ "${_hrun_adaptive}" = "true" ]; then
                        _hrun_new_prof=$(get_adaptive_profile_switch "${_hrun_strategy}" "resource" "${_hrun_cur_prof}")
                        if [ -n "${_hrun_new_prof}" ] && [ "${_hrun_new_prof}" != "${_hrun_cur_prof}" ]; then
                            if switch_adaptive_profile "${_hrun_session}" "${_hrun_new_prof}" "${_hrun_cur_prof}"; then
                                _hrun_cur_prof="${_hrun_new_prof}"
                                _hrun_wm="${_SAP_WM}"; _hrun_wp="${_SAP_WP}"; _hrun_wa="${_SAP_WA}"
                                _hrun_rm="${_SAP_RM}"; _hrun_rp="${_SAP_RP}"; _hrun_ra="${_SAP_RA}"
                                _hrun_mm="${_SAP_MM}"; _hrun_mp="${_SAP_MP}"; _hrun_ma="${_SAP_MA}"
                                _hrun_max_iter="${_SAP_MI}"; _hrun_backoff="${_SAP_IB}"
                                _hrun_throttle="${_SAP_TD}"; _hrun_retries="${_SAP_MR}"
                                _hrun_autonomous_resolved="true"
                                break
                            fi
                        fi
                    fi
                    add_hint "${_hrun_session}" "Proceed with the review despite the previous interrupt." "guidance" "autonomous-resolver" >/dev/null 2>&1 || true
                    _hrun_monitor_review=$(invoke_haha_monitor_stage "${_hrun_session}" "review" "${_hrun_i}" "${_hrun_task}" "${_hrun_work}" "${_hrun_summary}" "${_hrun_feedback}" "${_hrun_rg}")
                    _hrun_mr_interrupted=$(printf '%s' "${_hrun_monitor_review}" | jq -r '.interrupted // false')
                    if [ "${_hrun_mr_interrupted}" != "true" ]; then
                        _hrun_autonomous_resolved="true"
                        break
                    fi
                    _hrun_autonomous_attempt=$((_hrun_autonomous_attempt + 1))
                done
                if [ "${_hrun_autonomous_resolved}" != "true" ]; then
                    _hrun_status=$(get_status "${_hrun_session}" "${_hrun_max_iter}")
                    _hrun_res=$(jq -n --arg msg "AUTONOMOUS: Unresolved REVIEW-stage interrupt after ${_hrun_max_autonomous_retries} attempts: ${_hrun_mr_reason}" --arg stage "review" \
                        --arg reason "${_hrun_mr_reason}" --arg hints "${_hrun_mr_hints}" \
                        --argjson status "${_hrun_status}" --argjson iter "${_hrun_i}" \
                        '{success:false,interrupted:true,message:$msg,stage:$stage,reason:$reason,hints:$hints,status:$status,iterations:$iter,blocked:true}')
                    json_response "${_hrun_id}" "${_hrun_res}"
                    return
                fi
                # Re-check monitor after resolution
                _hrun_monitor_review=$(invoke_haha_monitor_stage "${_hrun_session}" "review" "${_hrun_i}" "${_hrun_task}" "${_hrun_work}" "${_hrun_summary}" "${_hrun_feedback}" "${_hrun_rg}")
                _hrun_mr_interrupted=$(printf '%s' "${_hrun_monitor_review}" | jq -r '.interrupted // false')
                _hrun_mr_reason=$(printf '%s' "${_hrun_monitor_review}" | jq -r '.reason // ""')
                _hrun_mr_hints=$(printf '%s' "${_hrun_monitor_review}" | jq -r '.hintText // ""')
                if [ "${_hrun_mr_interrupted}" = "true" ]; then
                    _hrun_status=$(get_status "${_hrun_session}" "${_hrun_max_iter}")
                    _hrun_res=$(jq -n --arg msg "INTERRUPTED at the REVIEW stage: ${_hrun_mr_reason}" --arg stage "review" \
                        --arg reason "${_hrun_mr_reason}" --arg hints "${_hrun_mr_hints}" \
                        --argjson status "${_hrun_status}" --argjson iter "${_hrun_i}" \
                        '{success:false,interrupted:true,message:$msg,stage:$stage,reason:$reason,hints:$hints,status:$status,iterations:$iter}')
                    json_response "${_hrun_id}" "${_hrun_res}"
                    return
                fi
            else
                _hrun_status=$(get_status "${_hrun_session}" "${_hrun_max_iter}")
                _hrun_res=$(jq -n --arg msg "INTERRUPTED at the REVIEW stage: ${_hrun_mr_reason}" --arg stage "review" \
                    --arg reason "${_hrun_mr_reason}" --arg hints "${_hrun_mr_hints}" \
                    --argjson status "${_hrun_status}" --argjson iter "${_hrun_i}" \
                    '{success:false,interrupted:true,message:$msg,stage:$stage,reason:$reason,hints:$hints,status:$status,iterations:$iter}')
                json_response "${_hrun_id}" "${_hrun_res}"
                return
            fi
        fi

        _hrun_review=$(invoke_haha_review "${_hrun_task}" "${_hrun_work}" "${_hrun_summary}" "${_hrun_feedback}" "${_hrun_i}" "${_hrun_session}" "${_hrun_rm}" "${_hrun_rp}" "${_hrun_ra}" "${_hrun_rg}" "${_hrun_mm}" "${_hrun_mp}" "${_hrun_ma}" "${_hrun_existing}" "${_hrun_mr_hints}" "")

        _hrun_failed=$(printf '%s' "${_hrun_review}" | jq -r '.failed // false')
        _hrun_rrl_resolved="false"
        if [ "${_hrun_failed}" = "true" ]; then
            if [ "${_hrun_interactive}" != "true" ]; then
                _hrun_rrl_attempt=1
                while [ "${_hrun_rrl_attempt}" -le "${_hrun_max_autonomous_retries}" ]; do
                    if [ "${_hrun_adaptive}" = "true" ]; then
                        _hrun_new_prof=$(get_adaptive_profile_switch "${_hrun_strategy}" "resource" "${_hrun_cur_prof}")
                        if [ -n "${_hrun_new_prof}" ] && [ "${_hrun_new_prof}" != "${_hrun_cur_prof}" ]; then
                            if switch_adaptive_profile "${_hrun_session}" "${_hrun_new_prof}" "${_hrun_cur_prof}"; then
                                _hrun_cur_prof="${_hrun_new_prof}"
                                _hrun_wm="${_SAP_WM}"; _hrun_wp="${_SAP_WP}"; _hrun_wa="${_SAP_WA}"
                                _hrun_rm="${_SAP_RM}"; _hrun_rp="${_SAP_RP}"; _hrun_ra="${_SAP_RA}"
                                _hrun_mm="${_SAP_MM}"; _hrun_mp="${_SAP_MP}"; _hrun_ma="${_SAP_MA}"
                                _hrun_max_iter="${_SAP_MI}"; _hrun_backoff="${_SAP_IB}"
                                _hrun_throttle="${_SAP_TD}"; _hrun_retries="${_SAP_MR}"
                            fi
                        fi
                    fi
                    add_hint "${_hrun_session}" "Retry the review after a rate limit." "guidance" "autonomous-resolver" >/dev/null 2>&1 || true
                    sleep "${_hrun_backoff}"
                    _hrun_review=$(invoke_haha_review "${_hrun_task}" "${_hrun_work}" "${_hrun_summary}" "${_hrun_feedback}" "${_hrun_i}" "${_hrun_session}" "${_hrun_rm}" "${_hrun_rp}" "${_hrun_ra}" "${_hrun_rg}" "${_hrun_mm}" "${_hrun_mp}" "${_hrun_ma}" "${_hrun_existing}" "${_hrun_mr_hints}" "")
                    _hrun_failed=$(printf '%s' "${_hrun_review}" | jq -r '.failed // false')
                    if [ "${_hrun_failed}" != "true" ]; then
                        _hrun_rrl_resolved="true"
                        break
                    fi
                    _hrun_rrl_attempt=$((_hrun_rrl_attempt + 1))
                done
            elif [ "${_hrun_adaptive}" = "true" ]; then
                _hrun_new_prof=$(get_adaptive_profile_switch "${_hrun_strategy}" "resource" "${_hrun_cur_prof}")
                if [ -n "${_hrun_new_prof}" ] && [ "${_hrun_new_prof}" != "${_hrun_cur_prof}" ]; then
                    if switch_adaptive_profile "${_hrun_session}" "${_hrun_new_prof}" "${_hrun_cur_prof}"; then
                        _hrun_cur_prof="${_hrun_new_prof}"
                        _hrun_wm="${_SAP_WM}"; _hrun_wp="${_SAP_WP}"; _hrun_wa="${_SAP_WA}"
                        _hrun_rm="${_SAP_RM}"; _hrun_rp="${_SAP_RP}"; _hrun_ra="${_SAP_RA}"
                        _hrun_mm="${_SAP_MM}"; _hrun_mp="${_SAP_MP}"; _hrun_ma="${_SAP_MA}"
                        _hrun_max_iter="${_SAP_MI}"; _hrun_backoff="${_SAP_IB}"
                        _hrun_throttle="${_SAP_TD}"; _hrun_retries="${_SAP_MR}"
                    fi
                    _hrun_review=$(invoke_haha_review "${_hrun_task}" "${_hrun_work}" "${_hrun_summary}" "${_hrun_feedback}" "${_hrun_i}" "${_hrun_session}" "${_hrun_rm}" "${_hrun_rp}" "${_hrun_ra}" "${_hrun_rg}" "${_hrun_mm}" "${_hrun_mp}" "${_hrun_ma}" "${_hrun_existing}" "${_hrun_mr_hints}" "")
                    _hrun_failed=$(printf '%s' "${_hrun_review}" | jq -r '.failed // false')
                fi
            fi
        fi

        if [ "${_hrun_failed}" = "true" ] && [ "${_hrun_rrl_resolved}" != "true" ]; then
            block_iteration "${_hrun_session}" "REVIEW PHASE FAILED - Rate limit or quota error from reviewer LLM"
            json_response "${_hrun_id}" "" "$(mcp_error -32603 "REVIEW PHASE FAILED - Rate limit, quota error, or no output from reviewer")"
            return
        fi

        _hrun_r_out=$(printf '%s' "${_hrun_review}" | jq -r '.raw // ""')
        _hrun_decision=$(printf '%s' "${_hrun_review}" | jq -r '.decision // ""')
        _hrun_feedback=$(printf '%s' "${_hrun_review}" | jq -r '.feedback // ""')
        _hrun_blocked=$(printf '%s' "${_hrun_review}" | jq -r '.blocked // false')
        _hrun_fallback_reason=$(printf '%s' "${_hrun_review}" | jq -r '.fallbackReason // ""')

        if [ "${_hrun_decision}" != "SHIP" ] && [ "${_hrun_decision}" != "REVISE" ]; then
            json_response "${_hrun_id}" "" "$(mcp_error -32603 "REVIEW PHASE FAILED - Invalid decision: ${_hrun_decision}")"
            return
        fi

        if [ "${_hrun_blocked}" = "true" ]; then
            json_response "${_hrun_id}" "" "$(mcp_error -32603 "REVIEW PHASE FAILED - ${_hrun_fallback_reason}")"
            return
        fi

        set_review "${_hrun_session}" "${_hrun_decision}" "${_hrun_feedback}" "${_hrun_i}"

        # --- Decision Model Phase (goal tree node evaluation) ---
        _hrun_existing="false"
        [ "${_hrun_i}" -gt 1 ] && _hrun_existing="true"
        _hrun_dm_out=$(call_llm_decision "${_hrun_task}" "${_hrun_work}" "${_hrun_summary}" "${_hrun_feedback}" "${_hrun_i}" "${_hrun_session}" "${_hrun_dm}" "${_hrun_dp}" "${_hrun_da}" "${_hrun_ds}" "${_hrun_existing}")
        _hrun_dm_result=$(printf '%s\n' "${_hrun_dm_out}" | cut -d'|' -f1)
        _hrun_dm_reasoning=$(printf '%s\n' "${_hrun_dm_out}" | cut -d'|' -f2)
        _hrun_dm_child_nodes=$(printf '%s\n' "${_hrun_dm_out}" | cut -d'|' -f3)
        set_decision "${_hrun_session}" "${_hrun_dm_result}" "${_hrun_dm_reasoning}" "${_hrun_dm_child_nodes}" "${_hrun_i}"

        if [ "${_hrun_dm_result}" = "COMPLETE" ]; then
            _hrun_status=$(get_status "${_hrun_session}" "${_hrun_max_iter}")
            _hrun_res=$(jq -n --arg msg "COMPLETE after ${_hrun_i} iteration(s)" --argjson status "${_hrun_status}" --argjson iter "${_hrun_i}" '{success: true, message: $msg, status: $status, completed: true, iterations: $iter}')
            json_response "${_hrun_id}" "${_hrun_res}"
            return
        elif [ "${_hrun_dm_result}" = "REVISIT" ]; then
            # Update task with decision info, continue
            _hrun_updated_task=$(update_task_for_revisit "${_hrun_session}" "${_hrun_task}" "${_hrun_dm_reasoning}" "${_hrun_dm_child_nodes}" "${_hrun_i}")
            _hrun_task="${_hrun_updated_task}"
            set_task "${_hrun_session}" "${_hrun_task}"
            _hrun_feedback="${_hrun_dm_reasoning}"

            if [ "${_hrun_adaptive}" = "true" ]; then
                _hrun_new_prof=""
                _hrun_trigger=""
                if test_quality_trigger "${_hrun_w_out}" "${_hrun_r_out}" "${_hrun_feedback}"; then
                    _hrun_trigger="quality"
                elif test_resource_trigger "${_hrun_w_out}" "${_hrun_r_out}" "${_hrun_feedback}"; then
                    _hrun_trigger="resource"
                fi
                if [ -n "${_hrun_trigger}" ]; then
                    _hrun_new_prof=$(get_adaptive_profile_switch "${_hrun_strategy}" "${_hrun_trigger}" "${_hrun_cur_prof}")
                fi
                if [ -n "${_hrun_new_prof}" ] && [ "${_hrun_new_prof}" != "${_hrun_cur_prof}" ]; then
                    if switch_adaptive_profile "${_hrun_session}" "${_hrun_new_prof}" "${_hrun_cur_prof}"; then
                        _hrun_cur_prof="${_hrun_new_prof}"
                        _hrun_wm="${_SAP_WM}"; _hrun_wp="${_SAP_WP}"; _hrun_wa="${_SAP_WA}"
                        _hrun_rm="${_SAP_RM}"; _hrun_rp="${_SAP_RP}"; _hrun_ra="${_SAP_RA}"
                        _hrun_mm="${_SAP_MM}"; _hrun_mp="${_SAP_MP}"; _hrun_ma="${_SAP_MA}"
                        _hrun_max_iter="${_SAP_MI}"; _hrun_backoff="${_SAP_IB}"
                        _hrun_throttle="${_SAP_TD}"; _hrun_retries="${_SAP_MR}"
                    fi
                fi
            fi
        elif [ "${_hrun_dm_result}" = "INDETERMINATE" ]; then
            # Insufficient information - add child nodes to gather more information
            _hrun_updated_task=$(update_task_for_revisit "${_hrun_session}" "${_hrun_task}" "${_hrun_dm_reasoning}" "${_hrun_dm_child_nodes}" "${_hrun_i}")
            _hrun_task="${_hrun_updated_task}"
            set_task "${_hrun_session}" "${_hrun_task}"
            _hrun_feedback="${_hrun_dm_reasoning}"

            if [ "${_hrun_adaptive}" = "true" ]; then
                _hrun_new_prof=""
                _hrun_trigger=""
                if test_quality_trigger "${_hrun_w_out}" "${_hrun_r_out}" "${_hrun_feedback}"; then
                    _hrun_trigger="quality"
                elif test_resource_trigger "${_hrun_w_out}" "${_hrun_r_out}" "${_hrun_feedback}"; then
                    _hrun_trigger="resource"
                fi
                if [ -n "${_hrun_trigger}" ]; then
                    _hrun_new_prof=$(get_adaptive_profile_switch "${_hrun_strategy}" "${_hrun_trigger}" "${_hrun_cur_prof}")
                fi
                if [ -n "${_hrun_new_prof}" ] && [ "${_hrun_new_prof}" != "${_hrun_cur_prof}" ]; then
                    if switch_adaptive_profile "${_hrun_session}" "${_hrun_new_prof}" "${_hrun_cur_prof}"; then
                        _hrun_cur_prof="${_hrun_new_prof}"
                        _hrun_wm="${_SAP_WM}"; _hrun_wp="${_SAP_WP}"; _hrun_wa="${_SAP_WA}"
                        _hrun_rm="${_SAP_RM}"; _hrun_rp="${_SAP_RP}"; _hrun_ra="${_SAP_RA}"
                        _hrun_mm="${_SAP_MM}"; _hrun_mp="${_SAP_MP}"; _hrun_ma="${_SAP_MA}"
                        _hrun_max_iter="${_SAP_MI}"; _hrun_backoff="${_SAP_IB}"
                        _hrun_throttle="${_SAP_TD}"; _hrun_retries="${_SAP_MR}"
                    fi
                fi
            fi
        fi

        if [ "${_hrun_decision}" = "SHIP" ]; then
            _hrun_status=$(get_status "${_hrun_session}" "${_hrun_max_iter}")
            _hrun_res=$(jq -n --arg msg "SHIPPED after ${_hrun_i} iteration(s)" --argjson status "${_hrun_status}" --argjson iter "${_hrun_i}" '{success: true, message: $msg, status: $status, shipped: true, iterations: $iter}')
            json_response "${_hrun_id}" "${_hrun_res}"
            return
        fi

        if [ "${_hrun_adaptive}" = "true" ]; then
            _hrun_new_prof=""
            _hrun_trigger=""
            if test_quality_trigger "${_hrun_w_out}" "${_hrun_r_out}" "${_hrun_feedback}"; then
                _hrun_trigger="quality"
            elif test_resource_trigger "${_hrun_w_out}" "${_hrun_r_out}" "${_hrun_feedback}"; then
                _hrun_trigger="resource"
            fi
            if [ -n "${_hrun_trigger}" ]; then
                _hrun_new_prof=$(get_adaptive_profile_switch "${_hrun_strategy}" "${_hrun_trigger}" "${_hrun_cur_prof}")
            fi
            if [ -n "${_hrun_new_prof}" ] && [ "${_hrun_new_prof}" != "${_hrun_cur_prof}" ]; then
                if switch_adaptive_profile "${_hrun_session}" "${_hrun_new_prof}" "${_hrun_cur_prof}"; then
                    _hrun_cur_prof="${_hrun_new_prof}"
                    _hrun_wm="${_SAP_WM}"; _hrun_wp="${_SAP_WP}"; _hrun_wa="${_SAP_WA}"
                    _hrun_rm="${_SAP_RM}"; _hrun_rp="${_SAP_RP}"; _hrun_ra="${_SAP_RA}"
                    _hrun_mm="${_SAP_MM}"; _hrun_mp="${_SAP_MP}"; _hrun_ma="${_SAP_MA}"
                    _hrun_max_iter="${_SAP_MI}"; _hrun_backoff="${_SAP_IB}"
                    _hrun_throttle="${_SAP_TD}"; _hrun_retries="${_SAP_MR}"
                fi
            fi
        fi

        _hrun_i=$((_hrun_i + 1))
    done

    _hrun_status=$(get_status "${_hrun_session}" "${_hrun_max_iter}")
    _hrun_res=$(jq -n --arg msg "Max iterations (${_hrun_max_iter}) reached" --argjson status "${_hrun_status}" '{success: false, message: $msg, status: $status, shipped: false}')
    json_response "${_hrun_id}" "${_hrun_res}"
}

# Override SDK handle_tools_list to expose the Haha MCP tools
handle_tools_list() {
    _htl_id="${1}"
    _htl_tools='[
  {
    "name": "Haha_initialize",
    "description": "Initialize a new Headless Agentic Harness Adapter session with a task, model configuration, and guidelines",
    "inputSchema": {
      "type": "object",
      "properties": {
        "sessionId": { "type": "string", "description": "Unique session identifier (default: '\''default'\'')" },
        "task": { "type": "string", "description": "The task or feature description for the worker to implement" },
        "maxIterations": { "type": "integer", "description": "Maximum number of iterations (-1 for unlimited, default: 10)" },
        "workerModel": { "type": "string", "description": "Worker LLM model name (e.g., '\''claude-3-5-sonnet'\'')" },
        "workerProvider": { "type": "string", "description": "Worker provider (anthropic, openai, google, microsoft, opencode, openrouter, nvidia, bifrost, groq)" },
        "workerAgent": { "type": "string", "description": "Worker agent CLI (goose, claude, codex, agy, copilot, opencode, oh-my-pi, codewhale, default: '\''goose'\'')" },
        "reviewerModel": { "type": "string", "description": "Reviewer LLM model name (e.g., '\''gpt-4o'\'')" },
        "reviewerProvider": { "type": "string", "description": "Reviewer provider (anthropic, openai, google, microsoft, opencode, openrouter, nvidia, bifrost, groq)" },
        "reviewerAgent": { "type": "string", "description": "Reviewer agent CLI (goose, claude, codex, agy, copilot, opencode, oh-my-pi, codewhale, default: '\''goose'\'')" },
        "monitorModel": { "type": "string", "description": "Monitoring agent model name (fallback supervisor)" },
        "monitorProvider": { "type": "string", "description": "Monitoring agent provider (anthropic, openai, google, microsoft, opencode, openrouter, nvidia, bifrost, groq)" },
        "monitorAgent": { "type": "string", "description": "Monitoring agent CLI (goose, claude, codex, agy, copilot, opencode, oh-my-pi, codewhale, default: '\''goose'\'')" },
        "crossModelReviewEnforced": { "type": "boolean", "description": "Enforce cross-model review validation between worker and reviewer (default: true)" },
        "workGuidelines": { "type": "string", "description": "Path to work recipe or guidelines file" },
        "reviewGuidelines": { "type": "string", "description": "Path to review recipe or guidelines file" }
      },
      "required": ["task"]
    }
  },
  {
    "name": "Haha_get_task",
    "description": "Get the current task for the worker phase",
    "inputSchema": {
      "type": "object",
      "properties": {
        "sessionId": { "type": "string", "description": "Session ID (default: '\''default'\'')" }
      }
    }
  },
  {
    "name": "Haha_submit_work",
    "description": "Submit work results and summary from worker phase",
    "inputSchema": {
      "type": "object",
      "properties": {
        "sessionId": { "type": "string", "description": "Session ID (default: '\''default'\'')" },
        "work": { "type": "string", "description": "Complete work output / implementation" },
        "summary": { "type": "string", "description": "Summary of changes made" },
        "iteration": { "type": "integer", "description": "Current iteration number" }
      },
      "required": ["work", "summary", "iteration"]
    }
  },
  {
    "name": "Haha_get_work",
    "description": "Get worker'\''s submitted work for reviewer phase",
    "inputSchema": {
      "type": "object",
      "properties": {
        "sessionId": { "type": "string", "description": "Session ID (default: '\''default'\'')" }
      }
    }
  },
  {
    "name": "Haha_submit_review",
    "description": "Submit review decision (SHIP or REVISE) with feedback",
    "inputSchema": {
      "type": "object",
      "properties": {
        "sessionId": { "type": "string", "description": "Session ID (default: '\''default'\'')" },
        "decision": { "type": "string", "enum": ["SHIP", "REVISE"], "description": "Review decision: SHIP to approve, REVISE to request changes" },
        "feedback": { "type": "string", "description": "Actionable feedback for revision (required if decision is REVISE)" },
        "iteration": { "type": "integer", "description": "Current iteration number" }
      },
      "required": ["decision", "iteration"]
    }
  },
  {
    "name": "Haha_get_feedback",
    "description": "Get reviewer feedback for next iteration",
    "inputSchema": {
      "type": "object",
      "properties": {
        "sessionId": { "type": "string", "description": "Session ID (default: '\''default'\'')" }
      }
    }
  },
  {
    "name": "Haha_decide",
    "description": "Evaluate the goal-tree node using the decision model: COMPLETE, REVISIT, or INDETERMINATE",
    "inputSchema": {
      "type": "object",
      "properties": {
        "sessionId": { "type": "string", "description": "Session ID (default: '\''default'\'')" },
        "task": { "type": "string", "description": "Current task description (goal-tree node)" },
        "work": { "type": "string", "description": "Worker'\''s submitted work (optional)" },
        "summary": { "type": "string", "description": "Worker'\''s summary (optional)" },
        "feedback": { "type": "string", "description": "Reviewer feedback (optional)" },
        "iteration": { "type": "integer", "description": "Current iteration number" }
      },
      "required": ["iteration"]
    }
  },
  {
    "name": "Haha_add_hint",
    "description": "Add a hint to the session. Hints are injected into the next Work and Review stages (agentic workflows with interrupts and hints)",
    "inputSchema": {
      "type": "object",
      "properties": {
        "sessionId": { "type": "string", "description": "Session ID (default: '\''default'\'')" },
        "text": { "type": "string", "description": "The hint text to inject as contextual guidance" },
        "type": { "type": "string", "enum": ["constraint", "preference", "guidance"], "description": "Hint kind (default: guidance)" },
        "source": { "type": "string", "description": "Where the hint came from (default: '\''manual'\'')" }
      },
      "required": ["text"]
    }
  },
  {
    "name": "Haha_resume",
    "description": "Resume an interrupted Headless Agentic Harness Adapter session. Reads the monitor checkpoint and continues the loop from the interrupted stage/iteration (agentic workflows with interrupts and hints)",
    "inputSchema": {
      "type": "object",
      "properties": {
        "sessionId": { "type": "string", "description": "Session ID (default: 'default')" },
        "i": { "type": "boolean", "description": "Interactive mode (default: autonomous). When absent, the loop auto-resolves blockers." },
        "maxAutonomousRetries": { "type": "integer", "description": "Max auto-resolution attempts in autonomous mode (default: 3)" }
      }
    }
  },
  {
    "name": "Haha_harness_adapter_run",
    "description": "Run the Headless Agentic Harness Adapter using a harness catalog key. Resolves worker/reviewer/monitor models+providers+agents from the dynamic harness catalog and executes the full Worker/Reviewer loop autonomously.",
    "inputSchema": {
      "type": "object",
      "properties": {
        "sessionId": { "type": "string", "description": "Session ID (default: auto-generated)" },
        "task": { "type": "string", "description": "Task description to accomplish" },
        "harness": { "type": "string", "description": "Harness key from the catalog (e.g. 'bifrost/goose/nvidia', 'anthropic/claude-code'). Defaults to 'anthropic/claude-code'" },
        "maxIterations": { "type": "integer", "description": "Maximum number of iterations (default: 10)" },
        "maxAutonomousRetries": { "type": "integer", "description": "Max auto-resolution attempts in autonomous mode (default: 3)" },
        "tier": { "type": "string", "description": "Model tier: lite, pro, or ultra (default: ultra)" },
        "workGuidelines": { "type": "string", "description": "Path to work recipe or guidelines file" },
        "reviewGuidelines": { "type": "string", "description": "Path to review recipe or guidelines file" }
      },
      "required": ["task"]
    }
  },
  {
    "name": "Haha_harness_adapter_mixed_mode",
    "description": "Run the Headless Agentic Harness Adapter using multiple harness catalog keys concurrently. Resolves worker/reviewer/monitor models+providers+agents for each harness and executes multiple Worker/Reviewer loops in parallel.",
    "inputSchema": {
      "type": "object",
      "properties": {
        "sessionIdPrefix": { "type": "string", "description": "Session ID prefix (default: auto-generated)" },
        "task": { "type": "string", "description": "Task description to accomplish" },
        "harnesses": { "type": "array", "items": { "type": "string" }, "description": "Array of harness keys (e.g. [\"bifrost/goose/enterprise-closed\", \"bifrost/codewhale/openrouter\", \"google/antigravity\"])" },
        "maxIterations": { "type": "integer", "description": "Maximum number of iterations per harness (default: 10)" },
        "maxAutonomousRetries": { "type": "integer", "description": "Max auto-resolution attempts per harness (default: 3)" },
        "tier": { "type": "string", "description": "Model tier for every harness: lite, pro, or ultra (default: ultra)" },
        "maxParallel": { "type": "integer", "description": "Maximum concurrent harness runs; 0 means unlimited (default: 0)" },
        "timeoutSeconds": { "type": "integer", "description": "Per-harness timeout in seconds; 0 means no timeout (default: 0)" },
        "workGuidelines": { "type": "string", "description": "Path to work recipe or guidelines file" },
        "reviewGuidelines": { "type": "string", "description": "Path to review recipe or guidelines file" }
      },
      "required": ["task"]
    }
  },
  {
    "name": "Haha_pool_run",
    "description": "Run a heterogeneous agent pool: a task DAG (pool-task manifest) executed by a pool of harness instances in isolated git worktrees, merged into the base branch through a strictly sequential merge queue. Each task runs a full Worker/Reviewer loop inside its own worktree (cross-model review enforced); merge conflicts or test-gate failures REVISE the task back to a worker instance. Every coordinator and worker action is recorded as an Agent Action Capsule in a hash-chained evidence ledger with a signed checkpoint.",
    "inputSchema": {
      "type": "object",
      "properties": {
        "manifest": { "type": "object", "description": "Pool-task manifest: {tasks: [{id, prompt, dependsOn: [], harness?, workCommand?, files: [], testCommand?}], testCommand?}. A task needs a prompt (LLM work) or workCommand (non-LLM shell command run in the worktree)" },
        "manifestPath": { "type": "string", "description": "Path to a pool-task manifest JSON file (alternative to manifest)" },
        "instances": { "type": "array", "description": "Pool instances, e.g. [{id: omp1, harness: nvidia/goose/nvidia, tier: lite}]. At least one; entries may also be bare harness-key strings" },
        "repoPath": { "type": "string", "description": "Git repository to run the pool against (default: current working directory)" },
        "baseBranch": { "type": "string", "description": "Base branch to merge into (default: the current branch of the repository)" },
        "maxAttemptsPerTask": { "type": "integer", "description": "Max attempts per task before terminal failure (default: 3)" },
        "maxParallel": { "type": "integer", "description": "Max simultaneously working instances; 0 = all (default: 0)" },
        "poolTimeoutSeconds": { "type": "integer", "description": "Overall pool watchdog in seconds; 0 = none (default: 0)" },
        "maxIterations": { "type": "integer", "description": "Max Worker/Reviewer iterations per task (default: 10)" },
        "maxAutonomousRetries": { "type": "integer", "description": "Max auto-resolution attempts per task attempt (default: 3)" },
        "tier": { "type": "string", "description": "Default model tier for instances without one: lite, pro, or ultra (default: ultra)" },
        "workGuidelines": { "type": "string", "description": "Path to work recipe or guidelines file" },
        "reviewGuidelines": { "type": "string", "description": "Path to review recipe or guidelines file" },
        "allowDirty": { "type": "boolean", "description": "Allow a dirty repository at pool start (default: false)" },
        "keepWorktrees": { "type": "boolean", "description": "Keep task worktrees and branches after merge (default: false)" }
      },
      "required": ["instances"]
    }
  },
  {
    "name": "Haha_pool_status",
    "description": "Get pool runner status: task states, merge queue, instances, and Agent Action Capsule ledger verification (chain and checkpoint signature).",
    "inputSchema": {
      "type": "object",
      "properties": {
        "poolId": { "type": "string", "description": "Pool ID (default: most recent pool)" },
        "verifyCapsules": { "type": "boolean", "description": "Recompute the capsule ledger chain and verify the checkpoint signature (default: true)" }
      }
    }
  },
  {
    "name": "Haha_get_status",
    "description": "Get current session status, phase, iteration, and configuration",
    "inputSchema": {
      "type": "object",
      "properties": {
        "sessionId": { "type": "string", "description": "Session ID (default: '\''default'\'')" }
      }
    }
  },
  {
    "name": "Haha_get_config",
    "description": "Get worker, reviewer, and monitor configuration for a session",
    "inputSchema": {
      "type": "object",
      "properties": {
        "sessionId": { "type": "string", "description": "Session ID (default: '\''default'\'')" }
      }
    }
  },
  {
    "name": "Haha_reset",
    "description": "Reset and clear all state and history for a session",
    "inputSchema": {
      "type": "object",
      "properties": {
        "sessionId": { "type": "string", "description": "Session ID (default: '\''default'\'')" }
      }
    }
  },
  {
    "name": "Haha_block",
    "description": "Block the current iteration with a reason",
    "inputSchema": {
      "type": "object",
      "properties": {
        "sessionId": { "type": "string", "description": "Session ID (default: '\''default'\'')" },
        "reason": { "type": "string", "description": "Reason why the loop cannot proceed" }
      },
      "required": ["reason"]
    }
  },
  {
    "name": "Haha_run",
    "description": "Run complete automated Headless Agentic Harness Adapter (initialization -> orchestration -> execution -> state management)",
    "inputSchema": {
      "type": "object",
      "properties": {
        "sessionId": { "type": "string", "description": "Session ID (default: '\''default'\'')" },
        "task": { "type": "string", "description": "Task description to accomplish" },
        "maxIterations": { "type": "integer", "description": "Maximum number of iterations (-1 for unlimited, default: 10)" },
        "workerModel": { "type": "string", "description": "Worker model name" },
        "workerProvider": { "type": "string", "description": "Worker provider (anthropic, openai, google, microsoft, opencode, openrouter, nvidia, bifrost, groq)" },
        "workerAgent": { "type": "string", "description": "Worker agent CLI (goose, claude, codex, agy, copilot, opencode, oh-my-pi, codewhale, default: '\''goose'\'')" },
        "reviewerModel": { "type": "string", "description": "Reviewer model name" },
        "reviewerProvider": { "type": "string", "description": "Reviewer provider (anthropic, openai, google, microsoft, opencode, openrouter, nvidia, bifrost, groq)" },
        "reviewerAgent": { "type": "string", "description": "Reviewer agent CLI (goose, claude, codex, agy, copilot, opencode, oh-my-pi, codewhale, default: '\''goose'\'')" },
        "monitorModel": { "type": "string", "description": "Monitor model name" },
        "monitorProvider": { "type": "string", "description": "Monitor provider" },
        "monitorAgent": { "type": "string", "description": "Monitor agent CLI (goose, claude, codex, agy, copilot, opencode, oh-my-pi, codewhale, default: '\''goose'\'')" },
        "crossModelReviewEnforced": { "type": "boolean", "description": "Enforce cross-model review validation (default: true)" },
        "workGuidelines": { "type": "string", "description": "Path to work recipe or guidelines file" },
        "reviewGuidelines": { "type": "string", "description": "Path to review recipe or guidelines file" },
        "enableAdaptive": { "type": "boolean", "description": "Enable adaptive profile switching (default: false)" },
        "adaptiveStrategy": { "type": "string", "enum": ["quality", "price", "balanced"], "description": "Adaptive switching strategy (default: balanced)" }
      },
      "required": ["task", "workerModel", "workerProvider", "reviewerModel", "reviewerProvider"]
    }
    },
    {
      "name": "Haha_list_harnesses",
      "description": "List all available AI harnesses with their model catalogs",
      "inputSchema": {
        "type": "object",
        "properties": {}
      }
    },
    {
      "name": "Haha_get_models",
      "description": "Get available models for a specific AI harness",
      "inputSchema": {
        "type": "object",
        "properties": {
          "harness": { "type": "string", "description": "Harness identifier (e.g., anthropic/claude-code, openai/codex, google/antigravity, microsoft/copilot, opencode/opencode, openrouter/oh-my-pi, nvidia/codewhale, bifrost/codewhale, nvidia/goose, bifrost/goose)" }
        },
        "required": ["harness"]
      }
    }
]'
    _htl_res=$(jq -cn --argjson tools "${_htl_tools}" '{tools: $tools}')
    json_response "${_htl_id}" "${_htl_res}"
}

# Dispatch a named tool invocation
dispatch_haha_tool() {
    _drt_id="${1}"
    _drt_name="${2}"
    _drt_args="${3:-"{}"}"

    case "${_drt_name}" in
        Haha_initialize)
            handle_haha_initialize "${_drt_id}" "${_drt_args}"
            ;;
        Haha_get_task)
            handle_get_task "${_drt_id}" "${_drt_args}"
            ;;
        Haha_submit_work)
            handle_submit_work "${_drt_id}" "${_drt_args}"
            ;;
        Haha_get_work)
            handle_get_work "${_drt_id}" "${_drt_args}"
            ;;
        Haha_submit_review)
            handle_submit_review "${_drt_id}" "${_drt_args}"
            ;;
        Haha_get_feedback)
            handle_get_feedback "${_drt_id}" "${_drt_args}"
            ;;
        Haha_decide)
            handle_decide "${_drt_id}" "${_drt_args}"
            ;;
        Haha_add_hint)
            handle_add_hint "${_drt_id}" "${_drt_args}"
            ;;
        Haha_resume)
            handle_resume "${_drt_id}" "${_drt_args}"
            ;;
        Haha_harness_adapter_run)
            handle_harness_adapter_run "${_drt_id}" "${_drt_args}"
            ;;
        Haha_harness_adapter_mixed_mode)
            handle_harness_adapter_mixed_mode "${_drt_id}" "${_drt_args}"
            ;;
        Haha_pool_run)
            handle_pool_run "${_drt_id}" "${_drt_args}"
            ;;
        Haha_pool_status)
            handle_pool_status "${_drt_id}" "${_drt_args}"
            ;;
        Haha_get_status)
            handle_get_status "${_drt_id}" "${_drt_args}"
            ;;
        Haha_get_config)
            handle_get_config "${_drt_id}" "${_drt_args}"
            ;;
        Haha_reset)
            handle_reset "${_drt_id}" "${_drt_args}"
            ;;
        Haha_block)
            handle_block "${_drt_id}" "${_drt_args}"
            ;;
        Haha_run)
            handle_run "${_drt_id}" "${_drt_args}"
            ;;
          Haha_list_harnesses)
              handle_list_harnesses "${_drt_id}" "${_drt_args}"
              ;;
          Haha_get_models)
              handle_get_models "${_drt_id}" "${_drt_args}"
              ;;
        *)
            json_response "${_drt_id}" "" "$(mcp_error -32601 "Unknown tool: ${_drt_name}")"
            ;;
    esac
}

# Override SDK handle_tools_call

# Handle Haha_list_harnesses - List all available AI harnesses
handle_list_harnesses() {
    _hlh_id="${1}"
    _hlh_harnesses=""
    for _hlh_key in "${!HARNESS_MODEL_CATALOG[@]}"; do
        if [ -z "${_hlh_harnesses}" ]; then
            _hlh_harnesses="\"${_hlh_key}\""
        else
            _hlh_harnesses="${_hlh_harnesses}, \"${_hlh_key}\""
        fi
    done
    _hlh_count=${#HARNESS_MODEL_CATALOG[@]}
    _hlh_aliases="[]"
    for _hlh_key in "${!HARNESS_ALIASES[@]}"; do
        _hlh_aliases=$(printf '%s' "${_hlh_aliases}" | jq -c --arg alias "${_hlh_key}" --arg harness "${HARNESS_ALIASES[${_hlh_key}]:-}" '. + [{alias: $alias, harness: $harness}]')
    done
    _hlh_providers="[]"
    for _hlh_key in "${!PROVIDER_CATALOG[@]}"; do
        _hlh_entry="${PROVIDER_CATALOG[${_hlh_key}]:-}"
        _hlh_api_key_env=$(printf '%s' "${_hlh_entry}" | cut -d'|' -f1)
        _hlh_base_url=$(printf '%s' "${_hlh_entry}" | cut -d'|' -f2)
        _hlh_cli=$(printf '%s' "${_hlh_entry}" | cut -d'|' -f3)
        _hlh_api_family=$(printf '%s' "${_hlh_entry}" | cut -d'|' -f4)
        _hlh_decisions_url=$(printf '%s' "${_hlh_entry}" | cut -d'|' -f5)
        _hlh_decisions_model=$(printf '%s' "${_hlh_entry}" | cut -d'|' -f6)
        _hlh_docs=$(printf '%s' "${_hlh_entry}" | cut -d'|' -f7)
        _hlh_providers=$(printf '%s' "${_hlh_providers}" | jq -c \
            --arg provider "${_hlh_key}" \
            --arg decisionProvider "$(provider_decision_provider_id "${_hlh_key}")" \
            --arg apiKeyEnv "${_hlh_api_key_env}" \
            --arg baseUrl "${_hlh_base_url}" \
            --arg cli "${_hlh_cli}" \
            --arg apiFamily "${_hlh_api_family}" \
            --arg decisionsUrl "${_hlh_decisions_url}" \
            --arg decisionsModel "${_hlh_decisions_model}" \
            --arg docs "${_hlh_docs}" \
            '. + [{provider: $provider, decisionProvider: (if $decisionProvider == "" then null else $decisionProvider end), apiKeyEnv: $apiKeyEnv, baseUrl: $baseUrl, cli: $cli, apiFamily: $apiFamily, decisionsUrl: $decisionsUrl, decisionsModel: $decisionsModel, docs: $docs}]')
    done
    _hlh_compatibility="[]"
    for _hlh_key in claude-code codex copilot antigravity oh-my-pi opencode codewhale goose; do
        _hlh_compatibility=$(printf '%s' "${_hlh_compatibility}" | jq -c             --arg agent "${_hlh_key}"             --arg decisions "${DECISION_COMPATIBILITY_DECISIONS[${_hlh_key}]}"             --arg ai "${DECISION_COMPATIBILITY_AI[${_hlh_key}]}"             --arg default "${DECISION_COMPATIBILITY_DEFAULT[${_hlh_key}]}"             '. + [{agent:$agent,decisionProviders:($decisions|split(" ")),aiProviders:($ai|split(" ")),defaultDecisionProvider:$default}]')
    done
    _hlh_res=$(jq -cn --argjson harnesses "[${_hlh_harnesses}]" --argjson count "${_hlh_count}" --argjson aliases "${_hlh_aliases}" --argjson providers "${_hlh_providers}" --argjson compatibility "${_hlh_compatibility}" '{success: true, harnesses: $harnesses, count: $count, aliases: $aliases, providers: $providers, decisionCompatibility: $compatibility}')
    json_response "${_hlh_id}" "${_hlh_res}"
}

# Handle Haha_get_models - Get models for a specific harness
handle_get_models() {
    _hgm_id="${1}"
    _hgm_args="${2}"
    _hgm_harness=$(printf '%s' "${_hgm_args}" | jq -r '.harness // empty' 2>/dev/null || echo "")

    if [ -z "${_hgm_harness}" ]; then
        _hgm_res=$(jq -cn '{success: false, error: {code: -32602, message: "Harness parameter is required"}}')
        json_response "${_hgm_id}" "" "${_hgm_res}"
        return
    fi

    _hgm_resolved=$(resolve_harness_name "${_hgm_harness}" || printf '')
    if [ -z "${_hgm_resolved}" ]; then
        _hgm_available=""
        for _hgm_key in "${!HARNESS_MODEL_CATALOG[@]}"; do
            if [ -z "${_hgm_available}" ]; then
                _hgm_available="${_hgm_key}"
            else
                _hgm_available="${_hgm_available}, ${_hgm_key}"
            fi
        done
        _hgm_res=$(jq -cn --arg harness "${_hgm_harness}" --arg available "${_hgm_available}" '{success: false, error: {code: -32602, message: "Unknown harness: \($harness). Available: \($available)"}}')
        json_response "${_hgm_id}" "" "${_hgm_res}"
        return
    fi
    _hgm_harness="${_hgm_resolved}"

    _hgm_models_str="${HARNESS_MODEL_CATALOG[${_hgm_harness}]:-}"
    _hgm_models_json=""
    _hgm_count=0
    for _hgm_model in ${_hgm_models_str}; do
        _hgm_model_name=$(printf '%s' "${_hgm_model}" | cut -d'|' -f1)
        _hgm_model_provider=$(printf '%s' "${_hgm_model}" | cut -d'|' -f2)
        _hgm_model_tier=$(printf '%s' "${_hgm_model}" | cut -d'|' -f3)
        if [ -z "${_hgm_models_json}" ]; then
            _hgm_models_json="{\"model\": \"${_hgm_model_name}\", \"provider\": \"${_hgm_model_provider}\", \"tier\": \"${_hgm_model_tier}\"}"
        else
            _hgm_models_json="${_hgm_models_json}, {\"model\": \"${_hgm_model_name}\", \"provider\": \"${_hgm_model_provider}\", \"tier\": \"${_hgm_model_tier}\"}"
        fi
        _hgm_count=$((_hgm_count + 1))
    done
    _hgm_res=$(jq -cn --arg harness "${_hgm_harness}" --argjson models "[${_hgm_models_json}]" --argjson count "${_hgm_count}" '{success: true, harness: $harness, models: $models, count: $count}')
    json_response "${_hgm_id}" "${_hgm_res}"
}

handle_tools_call() {
    _htc_id="${1}"
    _htc_params="${2:-"{}"}"
    _htc_name=$(printf '%s' "${_htc_params}" | jq -r '.name // empty' 2>/dev/null || echo "")
    _htc_args=$(printf '%s' "${_htc_params}" | jq -c '.arguments // {}' 2>/dev/null || echo "{}")
    # A failing tool must never take the MCP server down: capture the failure,
    # report it as a JSON-RPC error and keep serving.
    if ! _htc_result=$(dispatch_haha_tool "${_htc_id}" "${_htc_name}" "${_htc_args}"); then
        _htc_result=""
    fi
    if [ -z "${_htc_result}" ]; then
        json_response "${_htc_id}" "" "$(mcp_error -32603 "Tool execution failed: ${_htc_name}")"
    else
        printf '%s\n' "${_htc_result}"
    fi
}

# Support direct JSON-RPC method calls for tool names as well
mcp_custom_method_handler() {
    _mcmh_id="${1}"
    _mcmh_method="${2}"
    _mcmh_params="${3:-"{}"}"
    _mcmh_notif="${4:-false}"

    case "${_mcmh_method}" in
        Haha_*)
            if ! _mcmh_result=$(dispatch_haha_tool "${_mcmh_id}" "${_mcmh_method}" "${_mcmh_params}"); then
                _mcmh_result=""
            fi
            if [ -z "${_mcmh_result}" ]; then
                json_response "${_mcmh_id}" "" "$(mcp_error -32603 "Tool execution failed: ${_mcmh_method}")"
            else
                printf '%s\n' "${_mcmh_result}"
            fi
            ;;
        *)
            if [ "${_mcmh_notif}" != "true" ] && [ "${_mcmh_id}" != "null" ] && [ -n "${_mcmh_id}" ]; then
                json_response "${_mcmh_id}" "" "$(mcp_error -32601 "Method not found: ${_mcmh_method}")"
            fi
            ;;
    esac
}

# =============================================================================
# MAIN ENTRY POINT
# =============================================================================
case "${0##*/}" in
    haha.sh|haha|Haha.sh|Haha)
        if [ $# -eq 0 ]; then
            mcp_main
            exit 0
        elif [ "${1}" = "--stdio" ]; then
            export MCP_TRANSPORT="stdio"
            mcp_main
            exit 0
        elif [ "${1}" = "--http-worker" ]; then
            handle_http_request_stream
            exit 0
        elif [ "${1}" = "--http" ] || [ "${1}" = "--streamable-http" ]; then
            export MCP_TRANSPORT="streamable-http"
            shift
            while [ $# -gt 0 ]; do
                case "$1" in
                    --port) shift; export MCP_HTTP_PORT="${1:-8080}"; export MCP_HTTP_LISTEN="true" ;;
                    --host) shift; export MCP_HTTP_HOST="${1:-127.0.0.1}"; export MCP_HTTP_LISTEN="true" ;;
                    --listen) export MCP_HTTP_LISTEN="true" ;;
                esac
                shift
            done
            mcp_main
            exit 0
        else
            run_cli "$@"
            exit $?
        fi
        ;;
esac




