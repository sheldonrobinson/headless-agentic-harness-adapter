#!/usr/bin/env bash
# haha-harness-adapter.sh - Headless Agentic Harness Adapter (Bash)
#
# A headless agentic harness adapter that runs the iterative Worker/Reviewer loop with harness catalog
# integration. Instead of specifying individual worker/reviewer/monitor model+provider+agent
# parameters, you specify a single harness key (e.g. 'bifrost/goose/nvidia') and the adapter
# resolves everything from the dynamic harness catalog.
#
# Designed for headless / unattended operation: no TTY required, runs fully via CLI or MCP.

set -eu

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_ROOT="${PLUGIN_ROOT:-$(cd "$SCRIPT_DIR/.." && pwd)}"
WORKSPACE="${WORKSPACE:-$(pwd)}"
HAHA_STATE_BASE="${HAHA_STATE_BASE:-${WORKSPACE}/.haha}"

DEFAULT_HARNESS="anthropic/claude-code"

# Source dependencies
. "${SCRIPT_DIR}/mcp-sdk.sh"
. "${SCRIPT_DIR}/decision-provider.sh"

# When sourced standalone, load the engine. When haha.sh sources this file the
# functions already exist, so this is a no-op and cannot recurse.
if ! command -v invoke_haha_monitor_stage >/dev/null 2>&1; then
    . "${SCRIPT_DIR}/haha.sh"
fi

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

# --- JSON result helpers -----------------------------------------------------
adapter_prune_logs_by_size() {
    # adapter_prune_logs_by_size <log_dir>
    # Deletes the oldest *.log files until the directory is below the size cap.
    # The cap defaults to 50 MB and can be overridden with HAHA_ADAPTER_LOG_MAX_MB.
    _apls_dir="${1:-}"
    [ -n "${_apls_dir}" ] || return 0
    [ -d "${_apls_dir}" ] || return 0
    _apls_max_mb="${HAHA_ADAPTER_LOG_MAX_MB:-50}"
    printf '%s' "${_apls_max_mb}" | grep -Eq '^[0-9]+$' || _apls_max_mb=50
    _apls_max_bytes=$((_apls_max_mb * 1024 * 1024))
    _apls_total=0
    while IFS= read -r _apls_file; do
        [ -n "${_apls_file}" ] || continue
        _apls_size=$(wc -c < "${_apls_file}" 2>/dev/null || echo 0)
        _apls_total=$((_apls_total + _apls_size))
    done < <(find "${_apls_dir}" -type f -name '*.log' 2>/dev/null)
    if [ "${_apls_total}" -le "${_apls_max_bytes}" ]; then
        return 0
    fi
    while IFS= read -r _apls_file; do
        [ -n "${_apls_file}" ] || continue
        [ "${_apls_total}" -le "${_apls_max_bytes}" ] && break
        _apls_size=$(wc -c < "${_apls_file}" 2>/dev/null || echo 0)
        rm -f "${_apls_file}" 2>/dev/null || true
        _apls_total=$((_apls_total - _apls_size))
    done < <(find "${_apls_dir}" -type f -name '*.log' -printf '%T@ %p\n' 2>/dev/null | sort -n | cut -d' ' -f2-)
    return 0
}

adapter_json_failure() {
    jq -nc --arg stage "${1}" --arg reason "${2}" --arg sessionId "${3}" \
        --argjson iteration "${4:-1}" --argjson interrupted "${5:-false}" \
        '{success:false,interrupted:$interrupted,stage:$stage,reason:$reason,sessionId:$sessionId,iteration:$iteration}'
}

adapter_json_success() {
    jq -nc --arg decision "${1}" --arg sessionId "${2}" --argjson iterations "${3:-1}" \
        --arg feedback "${4:-}" \
        '{success:true,decision:$decision,sessionId:$sessionId,iterations:$iterations,feedback:$feedback}'
}

# --- ADAPTER RUN: Headless Agentic Harness Adapter ---------------------------
invoke_haha_harness_adapter_run() {
    local _ra_task="${1}"
    local _ra_harness="${2:-$DEFAULT_HARNESS}"
    local _ra_max_iter="${3:-10}"
    local _ra_max_autonomous_retries="${4:-3}"
    local _ra_wg="${5:-}"
    local _ra_rg="${6:-}"
    local _ra_session="${7:-}"
    local _ra_tier_req="${8:-ultra}"
    local _ra_feedback=""

    if [ -z "$_ra_session" ]; then
        _ra_session="haha-adapter-$(date +%s)-$$"
    fi

    # Resolve harness settings
    local _ra_settings
    _ra_settings=$(resolve_harness_settings "$_ra_harness" "${_ra_tier_req}" || true)
    if [ -z "$_ra_settings" ]; then
        jq -nc --arg error "Unknown harness: ${_ra_harness}" '{success:false,error:$error}'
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

    # Decision model (goal tree) + decision service configuration, mirroring the
    # main loop defaults. The goal-tree decision model reads the dedicated
    # HAHA_GOAL_DECISION_* variables and never the HAHA_DECISION_* names.
    local _ra_backoff="${HAHA_INITIAL_BACKOFF:-5}"
    local _ra_throttle="${HAHA_THROTTLE_DELAY:-0}"
    local _ra_retries="${HAHA_MAX_RETRIES:-3}"
    local _ra_dm="${HAHA_GOAL_DECISION_MODEL:-}"
    local _ra_dp="${HAHA_GOAL_DECISION_PROVIDER:-}"
    local _ra_da="${HAHA_GOAL_DECISION_AGENT:-goose}"
    local _ra_ds="${HAHA_GOAL_DECISION_STRATEGY:-goal-tree}"
    local _ra_ds_mode="${HAHA_DECISION_MODE:-off}"
    local _ra_ds_provider="${HAHA_DECISION_PROVIDER:-}"
    local _ra_ds_model="${HAHA_DECISION_MODEL:-}"
    local _ra_ds_ship="${HAHA_DECISION_SHIP_MIN_PROBABILITY:-0.95}"
    local _ra_ds_revise="${HAHA_DECISION_REVISE_MIN_PROBABILITY:-0.80}"
    local _ra_ds_timeout="${HAHA_DECISION_TIMEOUT_SECONDS:-30}"

    # Initialize the haha session
    set_task "${_ra_session}" "${_ra_task}" >/dev/null 2>&1 || true
    set_config "${_ra_session}" "${_ra_wm}" "${_ra_wp}" "${_ra_rm}" "${_ra_rp}" "${_ra_max_iter}" "true" \
        "${_ra_agent}" "${_ra_agent}" "${_ra_wg}" "${_ra_rg}" "${_ra_mm}" "${_ra_mp}" "${_ra_agent}" \
        "${_ra_backoff}" "${_ra_throttle}" "${_ra_retries}" "${_ra_dm}" "${_ra_dp}" "${_ra_da}" "${_ra_ds}" \
        "${_ra_ds_mode}" "${_ra_ds_provider}" "${_ra_ds_model}" "${_ra_ds_ship}" "${_ra_ds_revise}" \
        "${_ra_ds_timeout}" >/dev/null 2>&1 || true

    if [ -z "$(get_config "${_ra_session}")" ]; then
        adapter_json_failure "init" "failed to write session configuration" "${_ra_session}" 0
        return 1
    fi
    # This is a fresh adapter run, not a resume: remove stale completion state.
    for _ra_state_file in work-complete.txt review-result.txt review-feedback.txt work.json review.json decision.json decision-result.txt decision-reasoning.txt decision-child-nodes.txt; do
        rm -f "$(get_state_file "${_ra_session}" "${_ra_state_file}")" 2>/dev/null || true
    done

    local _ra_i=1

    while [ "${_ra_i}" -le "${_ra_max_iter}" ]; do
        echo "=== Iteration ${_ra_i} / ${_ra_max_iter} ===" >&2

        # Monitor Work stage
        local _ra_monitor_work
        _ra_monitor_work=$(invoke_haha_monitor_stage "${_ra_session}" "work" "${_ra_i}" "${_ra_task}" "" "" "${_ra_feedback}" "${_ra_wg}")
        local _ra_mw_interrupted
        _ra_mw_interrupted=$(printf '%s' "${_ra_monitor_work}" | jq -r '.interrupted // false')

        if [ "${_ra_mw_interrupted}" = "true" ]; then
            local _ra_mw_resolved="false"
            local _ra_mw_attempt=1
            while [ "${_ra_mw_attempt}" -le "${_ra_max_autonomous_retries}" ]; do
                if [ "${_ra_mw_attempt}" -eq 1 ]; then add_hint "${_ra_session}" "Proceed with the work despite the previous interrupt." "guidance" "autonomous-resolver" >/dev/null 2>&1 || true; fi
                _ra_monitor_work=$(invoke_haha_monitor_stage "${_ra_session}" "work" "${_ra_i}" "${_ra_task}" "" "" "${_ra_feedback}" "${_ra_wg}")
                _ra_mw_interrupted=$(printf '%s' "${_ra_monitor_work}" | jq -r '.interrupted // false')
                if [ "${_ra_mw_interrupted}" != "true" ]; then
                    _ra_mw_resolved="true"
                    break
                fi
                _ra_mw_attempt=$((_ra_mw_attempt + 1))
            done

            if [ "${_ra_mw_resolved}" != "true" ]; then
                echo "[ADAPTER] Failed to resolve WORK-stage interrupt after ${_ra_max_autonomous_retries} attempts." >&2
                adapter_json_failure "work" "$(printf '%s' "${_ra_monitor_work}" | jq -r '.reason // ""')" "${_ra_session}" "${_ra_i}" true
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

        local _ra_work_retry_reason=""
        if [ "${_ra_worker_output}" = "RATE_LIMIT_EXCEEDED" ]; then
            _ra_work_retry_reason="rate limit"
        elif [ -z "${_ra_worker_output}" ]; then
            _ra_work_retry_reason="empty output (model/CLI error)"
        fi
        if [ -n "${_ra_work_retry_reason}" ]; then
            echo "[ADAPTER] WORK ${_ra_work_retry_reason} on iteration ${_ra_i}" >&2
            local _ra_wr_resolved="false"
            local _ra_wr_attempt=1
            while [ "${_ra_wr_attempt}" -le "${_ra_max_autonomous_retries}" ]; do
                if [ "${_ra_wr_attempt}" -eq 1 ]; then add_hint "${_ra_session}" "Retry the work after ${_ra_work_retry_reason}." "guidance" "autonomous-resolver" >/dev/null 2>&1 || true; fi
                sleep $(( _ra_backoff * _ra_wr_attempt > 60 ? 60 : _ra_backoff * _ra_wr_attempt ))
                _ra_worker_output=$(call_llm_worker "${_ra_task}" "${_ra_feedback}" "${_ra_i}" "${_ra_session}" \
                    "${_ra_wm}" "${_ra_wp}" "${_ra_agent}" "${_ra_wg}" "${_ra_existing}" "${_ra_mw_hints}" || true)
                if [ "${_ra_worker_output}" != "RATE_LIMIT_EXCEEDED" ] && [ -n "${_ra_worker_output}" ]; then
                    _ra_wr_resolved="true"
                    break
                fi
                _ra_wr_attempt=$((_ra_wr_attempt + 1))
            done
            if [ "${_ra_wr_resolved}" != "true" ]; then
                echo "[ADAPTER] WORK phase failed after ${_ra_max_autonomous_retries} attempts." >&2
                adapter_json_failure "work" "${_ra_work_retry_reason}" "${_ra_session}" "${_ra_i}"
                return 1
            fi
        fi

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
            adapter_json_failure "work" "parse error" "${_ra_session}" "${_ra_i}"
            return 1
        fi

        set_work "${_ra_session}" "${_ra_work}" "${_ra_summary}" "${_ra_i}" >/dev/null 2>&1 || true
        echo "Work submitted. Summary: ${_ra_summary}" >&2

        # Monitor Review stage
        local _ra_monitor_review
        _ra_monitor_review=$(invoke_haha_monitor_stage "${_ra_session}" "review" "${_ra_i}" "${_ra_task}" "${_ra_work}" "${_ra_summary}" "${_ra_feedback}" "${_ra_rg}")
        local _ra_mr_interrupted
        _ra_mr_interrupted=$(printf '%s' "${_ra_monitor_review}" | jq -r '.interrupted // false')

        if [ "${_ra_mr_interrupted}" = "true" ]; then
            local _ra_mr_resolved="false"
            local _ra_mr_attempt=1
            while [ "${_ra_mr_attempt}" -le "${_ra_max_autonomous_retries}" ]; do
                if [ "${_ra_mr_attempt}" -eq 1 ]; then add_hint "${_ra_session}" "Proceed with the review despite the previous interrupt." "guidance" "autonomous-resolver" >/dev/null 2>&1 || true; fi
                _ra_monitor_review=$(invoke_haha_monitor_stage "${_ra_session}" "review" "${_ra_i}" "${_ra_task}" "${_ra_work}" "${_ra_summary}" "${_ra_feedback}" "${_ra_rg}")
                _ra_mr_interrupted=$(printf '%s' "${_ra_monitor_review}" | jq -r '.interrupted // false')
                if [ "${_ra_mr_interrupted}" != "true" ]; then
                    _ra_mr_resolved="true"
                    break
                fi
                _ra_mr_attempt=$((_ra_mr_attempt + 1))
            done

            if [ "${_ra_mr_resolved}" != "true" ]; then
                echo "[ADAPTER] Failed to resolve REVIEW-stage interrupt after ${_ra_max_autonomous_retries} attempts." >&2
                adapter_json_failure "review" "$(printf '%s' "${_ra_monitor_review}" | jq -r '.reason // ""')" "${_ra_session}" "${_ra_i}" true
                return 1
            fi
        fi

        # Reviewer
        local _ra_existing_rev="false"
        if [ "${_ra_i}" -gt 1 ]; then _ra_existing_rev="true"; fi
        local _ra_mr_hints
        _ra_mr_hints=$(printf '%s' "${_ra_monitor_review}" | jq -r '.hintText // ""')

        local _ra_review
        _ra_review=$(invoke_haha_review "${_ra_task}" "${_ra_work}" "${_ra_summary}" "${_ra_feedback}" "${_ra_i}" "${_ra_session}" \
            "${_ra_rm}" "${_ra_rp}" "${_ra_agent}" "${_ra_rg}" "${_ra_mm}" "${_ra_mp}" "${_ra_agent}" "${_ra_existing_rev}" "${_ra_mr_hints}" "")

        local _ra_failed
        _ra_failed=$(printf '%s' "${_ra_review}" | jq -r '.failed // false')

        if [ "${_ra_failed}" = "true" ]; then
            echo "[ADAPTER] REVIEW phase failed on iteration ${_ra_i}" >&2
            local _ra_rr_resolved="false"
            local _ra_rr_attempt=1
            while [ "${_ra_rr_attempt}" -le "${_ra_max_autonomous_retries}" ]; do
                if [ "${_ra_rr_attempt}" -eq 1 ]; then add_hint "${_ra_session}" "Retry the review after a rate limit." "guidance" "autonomous-resolver" >/dev/null 2>&1 || true; fi
                sleep $(( _ra_backoff * _ra_rr_attempt > 60 ? 60 : _ra_backoff * _ra_rr_attempt ))
                _ra_review=$(invoke_haha_review "${_ra_task}" "${_ra_work}" "${_ra_summary}" "${_ra_feedback}" "${_ra_i}" "${_ra_session}" \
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
                adapter_json_failure "review" "review failed after retries" "${_ra_session}" "${_ra_i}"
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
                adapter_json_failure "review" "invalid decision: ${_ra_decision}" "${_ra_session}" "${_ra_i}"
                return 1
                ;;
        esac

        set_review "${_ra_session}" "${_ra_decision}" "${_ra_feedback}" "${_ra_i}" >/dev/null 2>&1 || true

        # --- Decision Model Phase (goal tree node evaluation) ---
        local _ra_dm_out
        _ra_dm_out=$(call_llm_decision "${_ra_task}" "${_ra_work}" "${_ra_summary}" "${_ra_feedback}" "${_ra_i}" \
            "${_ra_session}" "${_ra_dm}" "${_ra_dp}" "${_ra_da}" "${_ra_ds}" "${_ra_existing}" 2>/dev/null || true)
        local _ra_dm_result
        _ra_dm_result=$(printf '%s\n' "${_ra_dm_out}" | cut -d'|' -f1)
        local _ra_dm_reasoning
        _ra_dm_reasoning=$(printf '%s\n' "${_ra_dm_out}" | cut -d'|' -f2)
        local _ra_dm_child_nodes
        _ra_dm_child_nodes=$(printf '%s\n' "${_ra_dm_out}" | cut -d'|' -f3 | tr '\n' ' ')
        set_decision "${_ra_session}" "${_ra_dm_result}" "${_ra_dm_reasoning}" "${_ra_dm_child_nodes}" "${_ra_i}" >/dev/null 2>&1 || true
        echo "Decision Model: ${_ra_dm_result}" >&2
        [ -n "${_ra_dm_reasoning}" ] && echo "Reasoning: ${_ra_dm_reasoning}" >&2
        [ -n "${_ra_dm_child_nodes}" ] && echo "Child Nodes: ${_ra_dm_child_nodes}" >&2

        if [ "${_ra_dm_result}" = "COMPLETE" ]; then
            echo "=== COMPLETE after ${_ra_i} iteration(s) (goal tree decision: COMPLETE) ===" >&2
            adapter_json_success "COMPLETE" "${_ra_session}" "${_ra_i}" "${_ra_feedback}"
            return 0
        fi

        if [ "${_ra_dm_result}" = "REVISIT" ] || [ "${_ra_dm_result}" = "INDETERMINATE" ]; then
            # Update the task with decision info from session/history, continue running
            local _ra_updated_task
            _ra_updated_task=$(update_task_for_revisit "${_ra_session}" "${_ra_task}" "${_ra_dm_reasoning}" "${_ra_dm_child_nodes}" "${_ra_i}")
            _ra_task="${_ra_updated_task}"
            set_task "${_ra_session}" "${_ra_task}" >/dev/null 2>&1 || true
            if [ -n "${_ra_dm_reasoning}" ]; then _ra_feedback="${_ra_dm_reasoning}"; fi
            if [ "${_ra_dm_result}" = "REVISIT" ]; then
                echo ">> REVISIT - Task updated. Continue running task updated with information from session/history." >&2
            else
                echo ">> INDETERMINATE - Insufficient information to decide. Child nodes added to gather more information." >&2
            fi
            [ -n "${_ra_dm_child_nodes}" ] && echo "${_ra_dm_child_nodes}" >&2
            _ra_i=$((_ra_i + 1))
            continue
        fi

        # No goal-tree decision available (empty parse): fall back to the reviewer result.
        if [ "${_ra_decision}" = "SHIP" ]; then
            echo "=== TASK SHIPPED after ${_ra_i} iteration(s) ===" >&2
            adapter_json_success "SHIP" "${_ra_session}" "${_ra_i}" "${_ra_feedback}"
            return 0
        fi

        echo "REVISE. Feedback: ${_ra_feedback}" >&2
        _ra_i=$((_ra_i + 1))
    done

    echo "[ADAPTER] Max iterations (${_ra_max_iter}) reached without SHIP." >&2
    jq -nc --arg reason "max iterations reached" --arg sessionId "${_ra_session}" \
        --argjson iterations "${_ra_max_iter}" '{success:false,reason:$reason,sessionId:$sessionId,iterations:$iterations}'
    return 1
}

# --- MULTI-HARNESS ADAPTER: Run multiple harnesses concurrently ---------------
# Args: harnesses task [max_iterations] [max_retries] [wg] [rg] [session_prefix]
#       [tier] [max_parallel] [timeout_seconds]
invoke_haha_harness_adapter_run_multi() {
    local _mha_task="${2}"
    local _mha_max_iter="${3:-10}"
    local _mha_max_autonomous_retries="${4:-3}"
    local _mha_wg="${5:-}"
    local _mha_rg="${6:-}"
    local _mha_session_prefix="${7:-}"
    local _mha_tier="${8:-ultra}"
    local _mha_max_parallel="${9:-0}"
    local _mha_timeout="${10:-0}"

    local _mha_harness_list="${1:-$DEFAULT_HARNESS}"
    local _mha_harnesses=()
    local _mha_tok
    for _mha_tok in ${_mha_harness_list//,/ }; do
        if [ -n "${_mha_tok}" ]; then _mha_harnesses+=("${_mha_tok}"); fi
    done
    if [ "${#_mha_harnesses[@]}" -eq 0 ]; then _mha_harnesses=("${DEFAULT_HARNESS}"); fi

    local _mha_h
    for _mha_h in "${_mha_harnesses[@]}"; do
        local _mha_settings
        _mha_settings=$(resolve_harness_settings "${_mha_h}" "${_mha_tier}" || true)
        if [ -z "${_mha_settings}" ]; then
            jq -nc --arg error "Unknown harness: ${_mha_h}" '{success:false,error:$error}'
            return 1
        fi
    done

    if [ -z "${_mha_session_prefix}" ]; then
        _mha_session_prefix="haha-adapter-multi-$(date +%s)-$$"
    fi
    local _mha_tmpdir
    _mha_tmpdir="$(mktemp -d 2>/dev/null || mktemp -d -t haha-multi)"
    # Capture the caller's job-control mode before the trap is installed, so
    # the trap can always restore the exact prior state. Job control is
    # toggled below to give each worker its own process group.
    _HAHA_ADAPTER_MONITOR_PREV="off"
    case "$-" in *m*) _HAHA_ADAPTER_MONITOR_PREV="on";; esac
    trap 'case "${_HAHA_ADAPTER_MONITOR_PREV:-off}" in on) set -m ;; *) set +m ;; esac; rm -rf "${_mha_tmpdir}"' RETURN
    local _mha_log_dir="${HAHA_STATE_BASE}/adapter-logs"
    mkdir -p "${_mha_log_dir}"
    # Log lifecycle: drop logs older than 7 days, then enforce a total size cap
    # so a long-running workspace cannot fill the disk with adapter logs.
    find "${_mha_log_dir}" -type f -name '*.log' -mtime +7 -delete 2>/dev/null || true
    adapter_prune_logs_by_size "${_mha_log_dir}"

    # Worker process-group isolation.
    #
    # `setsid` can only exec a real executable, never a shell function, and the
    # per-harness worker is a shell function that depends on the engine state
    # loaded into this shell (worker/reviewer/monitor helpers live in
    # haha.sh). Invoking it through `setsid` therefore failed on every host
    # that provides setsid - i.e. all Linux hosts: the worker never started,
    # the result file stayed empty and every harness reported "no result".
    #
    # Bash job control solves this instead: with monitor mode enabled a
    # background job is placed in its own process group, so a timeout can kill
    # the whole tree with `kill -- -<pid>`, while the worker still runs as a
    # subshell of this shell and sees every function and variable.
    set -m 2>/dev/null || true

    local _mha_pids=()
    local _mha_started=()
    local _mha_i=0
    for _mha_h in "${_mha_harnesses[@]}"; do
        if [ "${_mha_max_parallel}" -gt 0 ]; then
            while [ "$(jobs -pr | wc -l | tr -d ' ')" -ge "${_mha_max_parallel}" ]; do sleep 1; done
        fi
        local _mha_session_id="${_mha_session_prefix}-${_mha_i}"
        local _mha_result_file="${_mha_tmpdir}/result_${_mha_i}.json"
        local _mha_log_file="${_mha_log_dir}/${_mha_session_id}.log"
        invoke_haha_harness_adapter_run \
            "${_mha_task}" "${_mha_h}" "${_mha_max_iter}" "${_mha_max_autonomous_retries}" \
            "${_mha_wg}" "${_mha_rg}" "${_mha_session_id}" "${_mha_tier}" \
            > "${_mha_result_file}" 2> "${_mha_log_file}" &
        _mha_pids+=("$!")
        _mha_started+=("${SECONDS}")
        _mha_i=$((_mha_i + 1))
    done

    # Restore the caller's job-control mode before waiting, so completed jobs
    # do not emit job-status notifications on stderr.
    case "${_HAHA_ADAPTER_MONITOR_PREV}" in
        on) set -m ;;
        *) set +m ;;
    esac

    local _mha_results=()
    local _mha_durations=()
    local _mha_timeouts=()
    local _mha_idx=0
    local _mha_pid
    for _mha_pid in "${_mha_pids[@]}"; do
        local _mha_timed_out="false"
        while kill -0 "${_mha_pid}" 2>/dev/null; do
            if [ "${_mha_timeout}" -gt 0 ] && [ $((SECONDS - ${_mha_started[${_mha_idx}]})) -ge "${_mha_timeout}" ]; then
                kill -- -"${_mha_pid}" 2>/dev/null || kill "${_mha_pid}" 2>/dev/null || true
                _mha_timed_out="true"
                break
            fi
            sleep 1
        done
        wait "${_mha_pid}" 2>/dev/null || true
        _mha_durations+=("$((SECONDS - ${_mha_started[${_mha_idx}]}))")
        local _mha_result_file="${_mha_tmpdir}/result_${_mha_idx}.json"
        local _mha_result=""
        if [ "${_mha_timed_out}" = "true" ]; then
            _mha_result=$(jq -nc --arg error "timeout after ${_mha_timeout} seconds" '{success:false,error:$error}')
        elif [ -s "${_mha_result_file}" ]; then
            _mha_result="$(cat "${_mha_result_file}")"
        fi
        if [ -z "${_mha_result}" ]; then _mha_result='{"success":false,"error":"no result"}'; fi
        _mha_results+=("${_mha_result}")
        _mha_timeouts+=("${_mha_timed_out}")
        _mha_idx=$((_mha_idx + 1))
    done
    rm -rf "${_mha_tmpdir}" 2>/dev/null || true
    trap - RETURN

    local _mha_all_ok="true"
    local _mha_ok_count=0
    local _mha_any_timeout="false"
    local _mha_idx=0
    local _mha_json="["
    local _mha_first="true"
    local _mha_result
    for _mha_result in "${_mha_results[@]}"; do
        local _mha_ok
        _mha_ok="$(printf '%s' "${_mha_result}" | jq -r '.success // false' 2>/dev/null || echo false)"
        if [ "${_mha_ok}" = "true" ]; then
            _mha_ok_count=$((_mha_ok_count + 1))
        else
            _mha_all_ok="false"
        fi
        if [ "${_mha_timeouts[${_mha_idx}]}" = "true" ]; then
            _mha_any_timeout="true"
        fi
        if [ "${_mha_first}" = "true" ]; then _mha_first="false"; else _mha_json="${_mha_json},"; fi
        _mha_json="${_mha_json}$(jq -cn \
            --arg h "${_mha_harnesses[${_mha_idx}]}" \
            --arg s "${_mha_session_prefix}-${_mha_idx}" \
            --arg log "${_mha_log_dir}/${_mha_session_prefix}-${_mha_idx}.log" \
            --argjson duration "${_mha_durations[${_mha_idx}]}" \
            --argjson timedOut "${_mha_timeouts[${_mha_idx}]}" \
            --argjson r "$(printf '%s' "${_mha_result}" | jq -c . 2>/dev/null || echo '{}')" \
            '{harness:$h,sessionId:$s,result:$r,logFile:$log,durationSeconds:$duration,timedOut:$timedOut}')"
        _mha_idx=$((_mha_idx + 1))
    done
    _mha_json="${_mha_json}]"
    jq -nc --argjson success "${_mha_all_ok}" --argjson total "${#_mha_pids[@]}" \
        --argjson succeeded "${_mha_ok_count}" --argjson timedOut "${_mha_any_timeout}" \
        --argjson results "${_mha_json}" \
        '{success:$success,totalHarnesses:$total,succeededHarnesses:$succeeded,timedOut:$timedOut,results:$results}'
    return 0
}
