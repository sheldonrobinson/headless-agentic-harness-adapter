#!/usr/bin/env bash
# HAHA Multi-Stage Gates
# Extends pool-runner with sequential validation gates (lint → test → review → merge).
# Part of Headless Agentic Harness Adapter (HAHA) v1.5.1+
# MIT License

set -euo pipefail

# --- Constants ---
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/pool-runner.sh" 2>/dev/null || true  # Load pool-runner functions

# --- Gate Types ---
GATE_TYPE_COMMAND="command"  # Run a shell command (e.g., `npm test`)
GATE_TYPE_AGENT="agent"      # Run an agent-based review (e.g., code review)
GATE_TYPE_MANUAL="manual"    # Require manual approval

# --- Gate Status ---
GATE_STATUS_PENDING="pending"
GATE_STATUS_RUNNING="running"
GATE_STATUS_PASSED="passed"
GATE_STATUS_FAILED="failed"
GATE_STATUS_SKIPPED="skipped"

# --- Helpers ---
_gate_log() {
    local poolId="$1"
    local taskId="$2"
    local gateName="$3"
    local message="$4"
    local timestamp
    timestamp=$(_pool_now)
    echo "[$timestamp] [Pool:$poolId] [Task:$taskId] [Gate:$gateName] $message"
}

# --- Gate Execution ---
# Execute a single gate for a task.
# Args: $1=poolDir, $2=poolId, $3=taskId, $4=gate (JSON object)
# Returns: 0 if passed, 1 if failed
_pool_execute_gate() {
    local poolDir="$1"
    local poolId="$2"
    local taskId="$3"
    local gateJson="$4"
    local worktreeDir="${poolDir}/worktrees/${taskId}"

    local gateName gateType gateCommand gateHarness gateFailOnError gateTimeout
    gateName=$(echo "$gateJson" | jq -r '.name // "unnamed"')
    gateType=$(echo "$gateJson" | jq -r '.type // "command"')
    gateCommand=$(echo "$gateJson" | jq -r '.command // ""')
    gateHarness=$(echo "$gateJson" | jq -r '.harness // ""')
    gateFailOnError=$(echo "$gateJson" | jq -r '.failOnError // "true"')
    gateTimeout=$(echo "$gateJson" | jq -r '.timeoutSeconds // 300')

    _gate_log "$poolId" "$taskId" "$gateName" "Starting gate (type=$gateType)"

    case "$gateType" in
        "$GATE_TYPE_COMMAND")
            if [ -z "$gateCommand" ]; then
                _gate_log "$poolId" "$taskId" "$gateName" "ERROR: No command specified"
                return 1
            fi
            # Execute command in worktree
            (cd "$worktreeDir" && timeout "$gateTimeout" sh -c "$gateCommand")
            local exitCode=$?
            if [ $exitCode -ne 0 ]; then
                _gate_log "$poolId" "$taskId" "$gateName" "FAILED (exit code: $exitCode)"
                if [ "$gateFailOnError" = "true" ]; then
                    return 1
                else
                    _gate_log "$poolId" "$taskId" "$gateName" "Warning: Command failed but failOnError=false"
                    return 0
                fi
            else
                _gate_log "$poolId" "$taskId" "$gateName" "PASSED"
                return 0
            fi
            ;;
        "$GATE_TYPE_AGENT")
            if [ -z "$gateHarness" ]; then
                _gate_log "$poolId" "$taskId" "$gateName" "ERROR: No harness specified"
                return 1
            fi
            # Run agent-based gate (e.g., code review)
            # Use the existing harness adapter for this
            local gatePrompt="Review the changes in this worktree for task $taskId. Focus on: $gateCommand"
            if ! invoke_haha_harness_adapter_run "$gateHarness" "$gatePrompt" 1 1 "" "" "gate-$poolId-$taskId-$gateName" "ultra" 0 1; then
                _gate_log "$poolId" "$taskId" "$gateName" "FAILED (agent review)"
                return 1
            fi
            _gate_log "$poolId" "$taskId" "$gateName" "PASSED"
            return 0
            ;;
        "$GATE_TYPE_MANUAL")
            _gate_log "$poolId" "$taskId" "$gateName" "PENDING manual approval"
            # TODO: Integrate with a notification system (e.g., Slack, email)
            return 2  # Special exit code for manual gates
            ;;
        *)
            _gate_log "$poolId" "$taskId" "$gateName" "ERROR: Unknown gate type: $gateType"
            return 1
            ;;
    esac
}

# --- Run All Gates for a Task ---
# Args: $1=poolDir, $2=poolId, $3=taskId, $4=gates (JSON array)
# Returns: 0 if all gates passed, 1 if any failed, 2 if manual approval required
_pool_run_gates() {
    local poolDir="$1"
    local poolId="$2"
    local taskId="$3"
    local gatesJson="$4"

    local gateCount
    gateCount=$(echo "$gatesJson" | jq 'length')
    if [ "$gateCount" -eq 0 ]; then
        _gate_log "$poolId" "$taskId" "gates" "No gates configured, skipping"
        return 0
    fi

    local passed=0
    local failed=0
    local manual=0

    # Iterate over gates
    for ((i=0; i<gateCount; i++)); do
        local gateJson
        gateJson=$(echo "$gatesJson" | jq -c ".[$i]")
        local gateName
        gateName=$(echo "$gateJson" | jq -r '.name // "unnamed"')

        _gate_log "$poolId" "$taskId" "$gateName" "Running gate $((i+1))/$gateCount"

        if _pool_execute_gate "$poolDir" "$poolId" "$taskId" "$gateJson"; then
            passed=$((passed + 1))
        else
            local exitCode=$?
            if [ $exitCode -eq 2 ]; then
                manual=$((manual + 1))
                break  # Stop at first manual gate
            else
                failed=$((failed + 1))
                break  # Stop at first failure
            fi
        fi
    done

    if [ $manual -gt 0 ]; then
        _gate_log "$poolId" "$taskId" "gates" "Manual approval required"
        return 2
    elif [ $failed -gt 0 ]; then
        _gate_log "$poolId" "$taskId" "gates" "FAILED ($failed/$gateCount gates failed)"
        return 1
    else
        _gate_log "$poolId" "$taskId" "gates" "PASSED ($passed/$gateCount gates passed)"
        return 0
    fi
}

# --- Validate Gates in Manifest ---
# Args: $1=manifest (JSON)
# Returns: 0 if valid, 1 if invalid
_pool_validate_gates() {
    local manifest="$1"
    local tasks
    tasks=$(echo "$manifest" | jq -c '.tasks // []')

    for task in $(echo "$tasks" | jq -r '.[] | @base64'); do
        _jq() {
            echo "${task}" | base64 --decode | jq -r "${1}"
        }
        local taskId
        taskId=$(_jq '.id // ""')
        local gates
        gates=$(_jq '.gates // [] | @base64')

        for gate in $(echo "$gates" | jq -r '.[] | @base64'); do
            _jq_gate() {
                echo "${gate}" | base64 --decode | jq -r "${1}"
            }
            local gateType
            gateType=$(_jq_gate '.type // ""')
            local gateName
            gateName=$(_jq_gate '.name // ""')

            if [ -z "$gateName" ]; then
                echo "Error: Gate in task $taskId has no name"
                return 1
            fi

            case "$gateType" in
                "$GATE_TYPE_COMMAND")
                    local gateCommand
                    gateCommand=$(_jq_gate '.command // ""')
                    if [ -z "$gateCommand" ]; then
                        echo "Error: Command gate '$gateName' in task $taskId has no command"
                        return 1
                    fi
                    ;;
                "$GATE_TYPE_AGENT")
                    local gateHarness
                    gateHarness=$(_jq_gate '.harness // ""')
                    if [ -z "$gateHarness" ]; then
                        echo "Error: Agent gate '$gateName' in task $taskId has no harness"
                        return 1
                    fi
                    ;;
                "$GATE_TYPE_MANUAL")
                    ;;
                *)
                    echo "Error: Unknown gate type '$gateType' in gate '$gateName' (task $taskId)"
                    return 1
                    ;;
            esac
        done
    done

    return 0
}

# --- Public API ---
# These functions can be called from pool-runner.sh

# Run gates for a task (called during merge queue)
# Args: $1=poolDir, $2=poolId, $3=taskId, $4=manifest (JSON)
run_task_gates() {
    local poolDir="$1"
    local poolId="$2"
    local taskId="$3"
    local manifest="$4"

    # Extract gates for this task
    local gatesJson
    gatesJson=$(echo "$manifest" | jq -c ".tasks[] | select(.id==\"${taskId}\") | .gates // []")

    if [ "$(echo "$gatesJson" | jq 'length')" -eq 0 ]; then
        # Fall back to testCommand if no gates are defined
        local testCommand
        testCommand=$(echo "$manifest" | jq -r ".tasks[] | select(.id==\"${taskId}\") | .testCommand // \"\"")
        if [ -n "$testCommand" ]; then
            gatesJson=$(jq -nc --arg cmd "$testCommand" '[{name:"testCommand", type:"command", command:$cmd, failOnError:true}]')
        fi
    fi

    _pool_run_gates "$poolDir" "$poolId" "$taskId" "$gatesJson"
    return $?
}

# Validate gates in manifest (called during pool initialization)
validate_manifest_gates() {
    local manifest="$1"
    _pool_validate_gates "$manifest"
    return $?
}
