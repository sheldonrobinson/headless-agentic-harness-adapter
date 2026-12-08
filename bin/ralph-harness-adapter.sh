#!/usr/bin/env bash
# ralph-harness-adapter.sh - Ralph Loop Headless Agentic Harness Adapter (Bash)
#
# A headless agentic harness adapter that wraps the Ralph Loop with harness catalog
# integration. Instead of specifying individual worker/reviewer/monitor model+provider+agent
# parameters, you specify a single harness key (e.g. 'bifrost/goose/nvidia') and the adapter
# resolves everything from the dynamic harness catalog.
#
# Designed for headless / unattended operation: no TTY required, runs fully via CLI or MCP.

set -eu

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_ROOT="${PLUGIN_ROOT:-$(cd "$SCRIPT_DIR/.." && pwd)}"
RALPH_STATE_BASE="${RALPH_STATE_BASE:-${PLUGIN_ROOT}/.ralph}"

DEFAULT_HARNESS="anthropic/claude-code"

# Source dependencies
. "${SCRIPT_DIR}/mcp-sdk.sh"
. "${SCRIPT_DIR}/decision-provider.sh"

# --- CORE: Resolve harness to worker/reviewer/monitor settings ----------------
resolve_harness_settings() {
    local _hs_harness="${1:-$DEFAULT_HARNESS}"
    local _hs_tier="${2:-ultra}"

    local _hs_resolved
    _hs_resolved=$(resolve_harness_name "$_hs_harness" || true)
    if [ -z "$_hs_resolved" ]; then
        echo "[ERROR] Unknown harness: $_hs_harness" >&2
        return 1
    fi

    local _hs_spec
    if ! set_profile_spec "${_hs_resolved}|${_hs_tier}" >/dev/null 2>&1; then
        echo "[ERROR] Cannot resolve harness spec: $_hs_resolved|$_hs_tier" >&2
        return 1
    fi

    # _PS_* globals are set by set_profile_spec
    printf '%s' "${_hs_resolved}|${_PS_TIER}|${_PS_AGENT}|${_PS_WM}|${_PS_WP}|${_PS_RM}|${_PS_RP}|${_PS_MM}|${_PS_MP}"
}

# --- ADAPTER RUN: Headless Ralph Loop ----------------------------------------
invoke_ralph_harness_adapter_run() {
    local _ra_task="${1}"
    local _ra_harness="${2:-$DEFAULT_HARNESS}"
    local _ra_max_iter="${3:-10}"
    local _ra_max_autonomous_retries="${4:-3}"
    local _ra_wg="${5:-}"
    local _ra_rg="${6:-}"
    local _ra_session="${7:-}"
    local _ra_feedback=""

    if [ -z "$_ra_session" ]; then
        _ra_session="ralph-adapter-$(date +%s)"
    fi

    # Resolve harness settings
    local _ra_settings
    _ra_settings=$(resolve_harness_settings "$_ra_harness" "ultra" || true)
    if [ -z "$_ra_settings" ]; then
        echo '{"success":false,"error":"Unknown harness: '"$_ra_harness"'"}'
        return 1
    fi

    local _ra_harness_resolved=$(printf '%s' "$_ra_settings" | cut -d'|' -f1)
    local _ra_tier=$(printf '%s' "$_ra_settings" | cut -d'|' -f2)
    local _ra_agent=$(printf '%s' "$_ra_settings" | cut -d'|' -f3)
    local _ra_wm=$(printf '%s' "$_ra_settings" | cut -d'|' -f4)
    local _ra_wp=$(printf '%s' "$_ra_settings" | cut -d'|' -f5)
    local _ra_rm=$(printf '%s' "$_ra_settings" | cut -d'|' -f6)
    local _ra_rp=$(printf '%s' "$_ra_settings" | cut -d'|' -f7)
    local _ra_mm=$(printf '%s' "$_ra_settings" | cut -d'|' -f8)
    local _ra_mp=$(printf '%s' "$_ra_settings" | cut -d'|' -f9)

    echo "[ADAPTER] Harness: ${_ra_harness_resolved} | Tier: ${_ra_tier} | Agent: ${_ra_agent}" >&2
    echo "[ADAPTER] Worker: ${_ra_wm} via ${_ra_wp}/${_ra_agent}" >&2
    echo "[ADAPTER] Reviewer: ${_ra_rm} via ${_ra_rp}" >&2
    echo "[ADAPTER] Session: ${_ra_session}" >&2

    # Initialize the Ralph session
    set_task "${_ra_session}" "${_ra_task}" >/dev/null 2>&1 || true
    set_config "${_ra_session}" "${_ra_wm}" "${_ra_wp}" "${_ra_rm}" "${_ra_rp}" "${_ra_max_iter}" "true" \
        "${_ra_agent}" "${_ra_agent}" "${_ra_wg}" "${_ra_rg}" "${_ra_mm}" "${_ra_mp}" "${_ra_agent}" \
        "5" "0" "3" "" "" "" "" "goal-tree" "off" "" "" "0.95" "0.80" "30" >/dev/null 2>&1 || true

    local _ra_i=1
    while [ "${_ra_i}" -le "${_ra_max_iter}" ]; do
        echo "=== Iteration ${_ra_i} / ${_ra_max_iter} ===" >&2

        # Monitor Work stage
        local _ra_monitor_work
        _ra_monitor_work=$(invoke_ralph_monitor_stage "${_ra_session}" "work" "${_ra_i}" "${_ra_task}" "" "" "${_ra_feedback}" "${_ra_wg}")
        local _ra_mw_interrupted
        _ra_mw_interrupted=$(printf '%s' "${_ra_monitor_work}" | jq -r '.interrupted // false')

        if [ "${_ra_mw_interrupted}" = "true" ]; then
            local _ra_mw_reason
            _ra_mw_reason=$(printf '%s' "${_ra_monitor_work}" | jq -r '.reason // ""')
            echo "[ADAPTER] INTERRUPTED at WORK stage: ${_ra_mw_reason}" >&2

            local _ra_resolved="false"
            local _ra_attempt=1
            while [ "${_ra_attempt}" -le "${_ra_max_autonomous_retries}" ]; do
                echo "[ADAPTER] Auto-resolve attempt ${_ra_attempt}/${_ra_max_autonomous_retries}" >&2
                add_hint "${_ra_session}" "Proceed with the work despite the previous interrupt." "guidance" "autonomous-resolver" >/dev/null 2>&1 || true
                _ra_monitor_work=$(invoke_ralph_monitor_stage "${_ra_session}" "work" "${_ra_i}" "${_ra_task}" "" "" "${_ra_feedback}" "${_ra_wg}")
                _ra_mw_interrupted=$(printf '%s' "${_ra_monitor_work}" | jq -r '.interrupted // false')
                if [ "${_ra_mw_interrupted}" != "true" ]; then
                    _ra_resolved="true"
                    break
                fi
                _ra_attempt=$((_ra_attempt + 1))
            done

            if [ "${_ra_resolved}" != "true" ]; then
                echo "[ADAPTER] Failed to resolve WORK-stage interrupt after ${_ra_max_autonomous_retries} attempts." >&2
                printf '{"success":false,"interrupted":true,"stage":"work","reason":"%s","sessionId":"%s","iteration":%d}' \
                    "$_ra_mw_reason" "${_ra_session}" "${_ra_i}"
                return 1
            fi

            _ra_monitor_work=$(invoke_ralph_monitor_stage "${_ra_session}" "work" "${_ra_i}" "${_ra_task}" "" "" "${_ra_feedback}" "${_ra_wg}")
            _ra_mw_interrupted=$(printf '%s' "${_ra_monitor_work}" | jq -r '.interrupted // false')
            if [ "${_ra_mw_interrupted}" = "true" ]; then
                echo "[ADAPTER] Still interrupted at WORK stage." >&2
                printf '{"success":false,"interrupted":true,"stage":"work","reason":"%s","sessionId":"%s","iteration":%d}' \
                    "$(printf '%s' "${_ra_monitor_work}" | jq -r '.reason // ""')" "${_ra_session}" "${_ra_i}"
                return 1
            fi
        fi

        # Worker
        local _ra_existing="false"
        if [ "${_ra_i}" -gt 1 ]; then _ra_existing="true"; fi
        local _ra_mw_hints
        _ra_mw_hints=$(printf '%s' "${_ra_monitor_work}" | jq -r '.hintText // ""')

        local _ra_worker_output
        _ra_worker_output=$(call_llm_worker "${_ra_task}" "${_ra_feedback}" "${_ra_i}" "${_ra_session}" \
            "${_ra_wm}" "${_ra_wp}" "${_ra_agent}" "${_ra_wg}" "${_ra_existing}" "${_ra_mw_hints}" || true)

        case "${_ra_worker_output}" in
            RATE_LIMIT_EXCEEDED*'')
                echo "[ADAPTER] WORK rate limit on iteration ${_ra_i}" >&2
                local _ra_wr_resolved="false"
                local _ra_wr_attempt=1
                while [ "${_ra_wr_attempt}" -le "${_ra_max_autonomous_retries}" ]; do
                    add_hint "${_ra_session}" "Retry the work after a rate limit." "guidance" "autonomous-resolver" >/dev/null 2>&1 || true
                    sleep 5
                    _ra_worker_output=$(call_llm_worker "${_ra_task}" "${_ra_feedback}" "${_ra_i}" "${_ra_session}" \
                        "${_ra_wm}" "${_ra_wp}" "${_ra_agent}" "${_ra_wg}" "${_ra_existing}" "${_ra_mw_hints}" || true)
                    case "${_ra_worker_output}" in
                        RATE_LIMIT_EXCEEDED*'') ;;
                        *) _ra_wr_resolved="true" ;;
                    esac
                    [ "${_ra_wr_resolved}" = "true" ] && break
                    _ra_wr_attempt=$((_ra_wr_attempt + 1))
                done
                if [ "${_ra_wr_resolved}" != "true" ]; then
                    echo "[ADAPTER] WORK phase failed after ${_ra_max_autonomous_retries} attempts." >&2
                    printf '{"success":false,"stage":"work","reason":"rate limit","sessionId":"%s","iteration":%d}' \
                        "${_ra_session}" "${_ra_i}"
                    return 1
                fi
                ;;
        esac

        local _ra_w_file
        _ra_w_file="$(get_state_file "${_ra_session}" "work.iteration_${_ra_i}.out")"
        printf '%s\n' "${_ra_worker_output}" > "${_ra_w_file}"

        local _ra_parsed
        _ra_parsed=$(parse_worker_output "${_ra_worker_output}" "${_ra_session}" "${_ra_mm}" "${_ra_mp}" "${_ra_agent}" "${_ra_w_file}")
        local _ra_work
        _ra_work=$(printf '%s\n' "${_ra_parsed}" | cut -d'|' -f1)
        local _ra_summary
        _ra_summary=$(printf '%s\n' "${_ra_parsed}" | cut -d'|' -f2)

        if [ -z "${_ra_work}" ] || [ -z "${_ra_summary}" ]; then
            echo "[ADAPTER] WORK phase failed: could not parse output." >&2
            printf '{"success":false,"stage":"work","reason":"parse error","sessionId":"%s","iteration":%d}' \
                "${_ra_session}" "${_ra_i}"
            return 1
        fi

        set_work "${_ra_session}" "${_ra_work}" "${_ra_summary}" "${_ra_i}" >/dev/null 2>&1 || true
        echo "Work submitted. Summary: ${_ra_summary}" >&2

        # Monitor Review stage
        local _ra_monitor_review
        _ra_monitor_review=$(invoke_ralph_monitor_stage "${_ra_session}" "review" "${_ra_i}" "${_ra_task}" "${_ra_work}" "${_ra_summary}" "${_ra_feedback}" "${_ra_rg}")
        local _ra_mr_interrupted
        _ra_mr_interrupted=$(printf '%s' "${_ra_monitor_review}" | jq -r '.interrupted // false')

        if [ "${_ra_mr_interrupted}" = "true" ]; then
            local _ra_mr_reason
            _ra_mr_reason=$(printf '%s' "${_ra_monitor_review}" | jq -r '.reason // ""')
            echo "[ADAPTER] INTERRUPTED at REVIEW stage: ${_ra_mr_reason}" >&2

            local _ra_resolved="false"
            local _ra_attempt=1
            while [ "${_ra_attempt}" -le "${_ra_max_autonomous_retries}" ]; do
                add_hint "${_ra_session}" "Proceed with the review despite the previous interrupt." "guidance" "autonomous-resolver" >/dev/null 2>&1 || true
                _ra_monitor_review=$(invoke_ralph_monitor_stage "${_ra_session}" "review" "${_ra_i}" "${_ra_task}" "${_ra_work}" "${_ra_summary}" "${_ra_feedback}" "${_ra_rg}")
                _ra_mr_interrupted=$(printf '%s' "${_ra_monitor_review}" | jq -r '.interrupted // false')
                if [ "${_ra_mr_interrupted}" != "true" ]; then
                    _ra_resolved="true"
                    break
                fi
                _ra_attempt=$((_ra_attempt + 1))
            done

            if [ "${_ra_resolved}" != "true" ]; then
                echo "[ADAPTER] Failed to resolve REVIEW-stage interrupt after ${_ra_max_autonomous_retries} attempts." >&2
                printf '{"success":false,"interrupted":true,"stage":"review","reason":"%s","sessionId":"%s","iteration":%d}' \
                    "$_ra_mr_reason" "${_ra_session}" "${_ra_i}"
                return 1
            fi

            _ra_monitor_review=$(invoke_ralph_monitor_stage "${_ra_session}" "review" "${_ra_i}" "${_ra_task}" "${_ra_work}" "${_ra_summary}" "${_ra_feedback}" "${_ra_rg}")
            _ra_mr_interrupted=$(printf '%s' "${_ra_monitor_review}" | jq -r '.interrupted // false')
            if [ "${_ra_mr_interrupted}" = "true" ]; then
                echo "[ADAPTER] Still interrupted at REVIEW stage." >&2
                printf '{"success":false,"interrupted":true,"stage":"review","reason":"%s","sessionId":"%s","iteration":%d}' \
                    "$(printf '%s' "${_ra_monitor_review}" | jq -r '.reason // ""')" "${_ra_session}" "${_ra_i}"
                return 1
            fi
        fi

        # Reviewer
        local _ra_existing_rev="false"
        if [ "${_ra_i}" -gt 1 ]; then _ra_existing_rev="true"; fi
        local _ra_mr_hints
        _ra_mr_hints=$(printf '%s' "${_ra_monitor_review}" | jq -r '.hintText // ""')

        local _ra_review
        _ra_review=$(invoke_ralph_review "${_ra_task}" "${_ra_work}" "${_ra_summary}" "${_ra_feedback}" "${_ra_i}" "${_ra_session}" \
            "${_ra_rm}" "${_ra_rp}" "${_ra_agent}" "${_ra_rg}" "${_ra_mm}" "${_ra_mp}" "${_ra_agent}" "${_ra_existing_rev}" "${_ra_mr_hints}" "")

        local _ra_failed
        _ra_failed=$(printf '%s' "${_ra_review}" | jq -r '.failed // false')

        if [ "${_ra_failed}" = "true" ]; then
            echo "[ADAPTER] REVIEW phase failed on iteration ${_ra_i}" >&2
            local _ra_rr_resolved="false"
            local _ra_rr_attempt=1
            while [ "${_ra_rr_attempt}" -le "${_ra_max_autonomous_retries}" ]; do
                add_hint "${_ra_session}" "Retry the review after a rate limit." "guidance" "autonomous-resolver" >/dev/null 2>&1 || true
                sleep 5
                _ra_review=$(invoke_ralph_review "${_ra_task}" "${_ra_work}" "${_ra_summary}" "${_ra_feedback}" "${_ra_i}" "${_ra_session}" \
                    "${_ra_rm}" "${_ra_rp}" "${_ra_agent}" "${_ra_rg}" "${_ra_mm}" "${_ra_mp}" "${_ra_agent}" "${_ra_existing_rev}" "${_ra_mr_hints}" "")
                _ra_failed=$(printf '%s' "${_ra_review}" | jq -r '.failed // false')
                if [ "${_ra_failed}" != "true" ]; then
                    _ra_rr_resolved="true"
                    break
                fi
                _ra_rr_attempt=$((_ra_rr_attempt + 1))
            done
            if [ "${_ra_rr_resolved}" != "true" ]; then
                echo "[ADAPTER] REVIEW phase failed after ${_ra_max_autonomous_retries} attempts." >&2
                printf '{"success":false,"stage":"review","reason":"rate limit","sessionId":"%s","iteration":%d}' \
                    "${_ra_session}" "${_ra_i}"
                return 1
            fi
        fi

        local _ra_decision
        _ra_decision=$(printf '%s' "${_ra_review}" | jq -r '.decision // ""')
        _ra_feedback=$(printf '%s' "${_ra_review}" | jq -r '.feedback // ""')

        case "${_ra_decision}" in
            SHIP|REVISE) ;;
            *)
                echo "[ADAPTER] Invalid review decision: ${_ra_decision}" >&2
                printf '{"success":false,"stage":"review","reason":"invalid decision: %s","sessionId":"%s","iteration":%d}' \
                    "${_ra_decision}" "${_ra_session}" "${_ra_i}"
                return 1
                ;;
        esac

        set_review "${_ra_session}" "${_ra_decision}" "${_ra_feedback}" "${_ra_i}" >/dev/null 2>&1 || true

        if [ "${_ra_decision}" = "SHIP" ]; then
            echo "=== TASK SHIPPED after ${_ra_i} iteration(s) ===" >&2
            printf '{"success":true,"decision":"SHIP","sessionId":"%s","iterations":%d,"feedback":"%s"}' \
                "${_ra_session}" "${_ra_i}" "${_ra_feedback}"
            return 0
        fi

        echo "REVISE. Feedback: ${_ra_feedback}" >&2
        _ra_i=$((_ra_i + 1))
    done

    echo "[ADAPTER] Max iterations (${_ra_max_iter}) reached without SHIP." >&2
    printf '{"success":false,"reason":"max iterations reached","sessionId":"%s","iterations":%d}' \
        "${_ra_session}" "${_ra_max_iter}"
    return 1
}
