#!/usr/bin/env bash
# =============================================================================
# pool-runner.sh - Pool Runner for the Headless Agentic Harness Adapter (Bash)
#
# Extends the multi-harness adapter into a heterogeneous agent POOL:
#   - a task DAG (pool-task manifest) instead of one shared task,
#   - one git worktree per task (workspace isolation),
#   - a coordinator with claim/heartbeat/dead-worker requeue semantics,
#   - a strictly sequential merge queue into the base branch
#     (merge -> optional test gate -> done; conflict/test failure -> REVISE
#      the task back to a worker instance),
#   - an Agent Action Capsule evidence ledger: hash-chained append-only
#     records with declared canonicalization (CPB discipline: anyone holding
#     the content can recompute every digest) and a signed checkpoint
#     (Ed25519 via openssl when available). Native bash only: jq, git,
#     sha256sum, openssl (optional for signatures).
#
# Sourced by bin/haha.sh after haha-harness-adapter.sh. The engine runs with
# set -eu: no function here may leave a nonzero status where callers do not
# guard it.
# =============================================================================

POOL_CAPSULE_CANON="json-sortkeys-compact-ascii"
POOL_GENESIS_HASH="0000000000000000000000000000000000000000000000000000000000000000"

_pool_now() { date -u +%Y-%m-%dT%H:%M:%SZ; }

# --- Worktree Checkpoint Helpers ---
_pool_checkpoint_dir() { printf '%s/pool/%s/checkpoints' "${HAHA_STATE_BASE}" "${1}"; }
_pool_checkpoint_path() { printf '%s/%s.json' "$(_pool_checkpoint_dir "${1}")" "${2}"; }
_pool_worktree_dir() { printf '%s/pool/%s/worktrees/%s' "${HAHA_STATE_BASE}" "${1}" "${2}"; }

_pool_checkpoint_create() {
    local _pc_pool="${1}" _pc_task="${2}" _pc_msg="${3:-}"
    if [ -f "${SCRIPT_DIR}/worktree-checkpoint.sh" ]; then
        . "${SCRIPT_DIR}/worktree-checkpoint.sh"
        _create_checkpoint "${_pc_pool}" "${_pc_task}" "${_pc_msg}"
    fi
}

_pool_checkpoint_restore() {
    local _pc_pool="${1}" _pc_task="${2}"
    if [ -f "${SCRIPT_DIR}/worktree-checkpoint.sh" ]; then
        . "${SCRIPT_DIR}/worktree-checkpoint.sh"
        _restore_checkpoint "${_pc_pool}" "${_pc_task}"
    fi
}

_pool_sha256() { printf '%s' "${1}" | sha256sum | cut -d' ' -f1; }

_pool_capsule_key_path() { printf '%s/capsule-key.pem' "${HAHA_STATE_BASE}"; }

# --- Pool directory layout ----------------------------------------------------
# <HAHA_STATE_BASE>/pool/<poolId>/pool-state.json
# <HAHA_STATE_BASE>/pool/<poolId>/worktrees/<taskId>
# <HAHA_STATE_BASE>/pool/<poolId>/capsules/{ledger.jsonl,checkpoint.json}
_pool_dir() { printf '%s/pool/%s' "${HAHA_STATE_BASE}" "${1}"; }
_pool_state_file() { printf '%s/pool-state.json' "$(_pool_dir "${1}")"; }

# --- Pool lock (mkdir is atomic; stale locks older than a minute are broken) --
_pool_lock_acquire() {
    local _pr_dir="${1}" _pr_lock="${1}/.lock" _pr_waited=0 _pr_stale
    mkdir -p "${_pr_dir}" 2>/dev/null || true
    while ! mkdir "${_pr_lock}" 2>/dev/null; do
        _pr_stale=$(find "${_pr_lock}" -maxdepth 0 -mmin +1 2>/dev/null || true)
        if [ -n "${_pr_stale}" ]; then rm -rf "${_pr_lock}"; continue; fi
        _pr_waited=$((_pr_waited + 1))
        if [ "${_pr_waited}" -ge 240 ]; then rm -rf "${_pr_lock}" 2>/dev/null || true; return 1; fi
        sleep 0.25 2>/dev/null || sleep 1
    done
    return 0
}

_pool_lock_release() { rm -rf "${1}/.lock" 2>/dev/null || true; }

# --- Capsule evidence ledger (native Agent Action Capsule recording) ---------
# One JSON record per line. Chain: record_hash = sha256(prev_hash \n
# payload_digest \n seq). payload_digest binds the canonical (sorted-key,
# compact) capsule body - the CPB discipline: the record declares its
# canonicalization so any verifier can recompute the digest from content.
# Callers hold the pool lock while appending.
_pool_capsule_record() {
    # $1 poolDir  $2 action  $3 verdict  $4 payloadJSON  $5 agentOutputJSON
    # $6 effectJSON  $7 poolId  $8 modelJSON (optional)
    local _pr_dir="${1}" _pr_action="${2}" _pr_verdict="${3}" \
        _pr_payload="${4:-null}" _pr_output="${5:-null}" _pr_effect="${6:-null}" \
        _pr_pool="${7}" _pr_model="${8:-null}"
    local _pr_ledger="${_pr_dir}/capsules/ledger.jsonl"
    mkdir -p "${_pr_dir}/capsules"
    local _pr_seq _pr_prev _pr_ts _pr_capsule _pr_canon _pr_pdigest _pr_record _pr_rh
    if [ -f "${_pr_ledger}" ]; then
        _pr_seq=$(($(wc -l < "${_pr_ledger}") + 1))
    else
        _pr_seq=1
    fi
    _pr_prev=$(tail -n 1 "${_pr_ledger}" 2>/dev/null | jq -r '.record_hash // empty' 2>/dev/null || true)
    if [ -z "${_pr_prev}" ]; then _pr_prev="${POOL_GENESIS_HASH}"; fi
    _pr_ts=$(_pool_now)
    _pr_capsule=$(jq -cn \
        --arg action "${_pr_action}" --arg verdict "${_pr_verdict}" \
        --arg operator "${HAHA_POOL_OPERATOR:-haha-pool}" \
        --arg developer "${HAHA_POOL_DEVELOPER:-haha/pool-runner}" \
        --arg poolId "${_pr_pool}" --arg ts "${_pr_ts}" \
        --argjson payload "${_pr_payload}" --argjson agent_output "${_pr_output}" \
        --argjson effect "${_pr_effect}" --argjson model "${_pr_model}" \
        '{action:$action,operator:$operator,developer:$developer,verdict:$verdict,
          pool_id:$poolId,ts:$ts,payload:$payload,agent_output:$agent_output,
          effect:$effect,model:$model}') || return 0
    _pr_canon=$(printf '%s' "${_pr_capsule}" | jq -Sc .) || return 0
    _pr_pdigest=$(_pool_sha256 "${_pr_canon}")
    _pr_rh=$(printf '%s\n%s\n%s\n' "${_pr_prev}" "${_pr_pdigest}" "${_pr_seq}" \
        | sha256sum | cut -d' ' -f1)
    _pr_record=$(jq -cn \
        --argjson seq "${_pr_seq}" --arg ts "${_pr_ts}" \
        --argjson capsule "${_pr_capsule}" \
        --arg canon "${POOL_CAPSULE_CANON}" --arg pd "${_pr_pdigest}" \
        --arg prev "${_pr_prev}" --arg rh "${_pr_rh}" \
        '{seq:$seq,ts:$ts,capsule:$capsule,canonicalization:$canon,
          payload_digest:$pd,prev_hash:$prev,record_hash:$rh}') || return 0
    printf '%s\n' "${_pr_record}" >> "${_pr_ledger}"
    printf '%s' "${_pr_rh}"
}

# Write and (when openssl + Ed25519 are available) sign the checkpoint that
# commits to the whole ledger: size + head hash, canonicalized and signed.
_pool_capsule_checkpoint() {
    # $1 poolDir  $2 poolId  -> prints checkpoint JSON
    local _pr_dir="${1}" _pr_pool="${2}"
    local _pr_ledger="${_pr_dir}/capsules/ledger.jsonl"
    local _pr_count _pr_head _pr_cp
    if [ -f "${_pr_ledger}" ]; then _pr_count=$(wc -l < "${_pr_ledger}"); else _pr_count=0; fi
    _pr_head=$(tail -n 1 "${_pr_ledger}" 2>/dev/null | jq -r '.record_hash // empty' 2>/dev/null || true)
    if [ -z "${_pr_head}" ]; then _pr_head="${POOL_GENESIS_HASH}"; fi
    _pr_cp=$(jq -cn --arg poolId "${_pr_pool}" --arg ledger "ledger.jsonl" \
        --argjson size "${_pr_count}" --arg head "${_pr_head}" --arg ts "$(_pool_now)" \
        --arg canon "${POOL_CAPSULE_CANON}" \
        '{pool_id:$poolId,ledger:$ledger,size:$size,head_hash:$head,ts:$ts,
          canonicalization:$canon,signature_alg:"none",key_id:null,signature:null}')
    local _pr_key _pr_pub
    _pr_key="$(_pool_capsule_key_path)"
    _pr_pub="${_pr_key}.pub.pem"
    if command -v openssl >/dev/null 2>&1; then
        if [ ! -f "${_pr_key}" ]; then
            openssl genpkey -algorithm ed25519 -out "${_pr_key}" >/dev/null 2>&1 || true
        fi
        if [ -f "${_pr_key}" ]; then
            openssl pkey -in "${_pr_key}" -pubout -out "${_pr_pub}" >/dev/null 2>&1 || true
            local _pr_body _pr_sig _pr_kid _pr_tmpb _pr_tmps
            _pr_body=$(printf '%s' "${_pr_cp}" | jq -Sc 'del(.signature_alg,.key_id,.signature)')
            _pr_sig=""
            if [ -n "${_pr_body}" ]; then
                # pkeyutl -rawin needs a seekable file (signing a pipe fails
                # with "unable to determine file size"), so go file-to-file.
                _pr_tmpb=$(mktemp)
                _pr_tmps=$(mktemp)
                printf '%s' "${_pr_body}" > "${_pr_tmpb}"
                if openssl pkeyutl -sign -rawin -inkey "${_pr_key}" \
                        -in "${_pr_tmpb}" -out "${_pr_tmps}" >/dev/null 2>&1 \
                   && [ -s "${_pr_tmps}" ]; then
                    _pr_sig=$(base64 < "${_pr_tmps}" | tr -d '\n')
                fi
                rm -f "${_pr_tmpb}" "${_pr_tmps}"
            fi
            _pr_kid=$(_pool_sha256 "$(cat "${_pr_pub}" 2>/dev/null || true)")
            if [ -n "${_pr_sig}" ]; then
                _pr_cp=$(printf '%s' "${_pr_cp}" | jq -cn --arg alg "Ed25519" \
                    --arg kid "${_pr_kid}" --arg sig "${_pr_sig}" --argjson cp "${_pr_cp}" \
                    '$cp + {signature_alg:$alg,key_id:$kid,signature:$sig}')
            fi
        fi
    fi
    printf '%s\n' "${_pr_cp}" > "${_pr_dir}/capsules/checkpoint.json"
    printf '%s' "${_pr_cp}"
}

# Offline verification: recompute the whole chain (content digests included)
# and, when a signature exists, verify the checkpoint against the public key.
_pool_capsule_verify() {
    # $1 poolDir  -> JSON {chain_ok,count,head_hash,signature:{...}}
    local _pr_dir="${1}" _pr_ledger="${1}/capsules/ledger.jsonl"
    local _pr_prev="${POOL_GENESIS_HASH}" _pr_seq=0 _pr_ok=true _pr_line
    if [ -f "${_pr_ledger}" ]; then
        while IFS= read -r _pr_line; do
            [ -z "${_pr_line}" ] && continue
            _pr_seq=$((_pr_seq + 1))
            local _pr_rseq _pr_rprev _pr_pd _pr_pd_exp _pr_rh _pr_rh_exp
            _pr_rseq=$(printf '%s' "${_pr_line}" | jq -r '.seq // -1')
            _pr_rprev=$(printf '%s' "${_pr_line}" | jq -r '.prev_hash // ""')
            _pr_pd=$(printf '%s' "${_pr_line}" | jq -r '.payload_digest // ""')
            _pr_rh=$(printf '%s' "${_pr_line}" | jq -r '.record_hash // ""')
            _pr_pd_exp=$(_pool_sha256 "$(printf '%s' "${_pr_line}" | jq -Sc .capsule)")
            _pr_rh_exp=$(printf '%s\n%s\n%s\n' "${_pr_prev}" "${_pr_pd}" "${_pr_seq}" \
                | sha256sum | cut -d' ' -f1)
            [ "${_pr_rseq}" = "${_pr_seq}" ] || _pr_ok=false
            [ "${_pr_rprev}" = "${_pr_prev}" ] || _pr_ok=false
            [ "${_pr_pd}" = "${_pr_pd_exp}" ] || _pr_ok=false
            [ "${_pr_rh}" = "${_pr_rh_exp}" ] || _pr_ok=false
            _pr_prev="${_pr_rh}"
        done < "${_pr_ledger}"
    fi
    local _pr_cp="${_pr_dir}/capsules/checkpoint.json"
    local _pr_sig_json
    _pr_sig_json=$(jq -cn '{verified:false,alg:"none",key_id:null,note:"no checkpoint"}')
    if [ -f "${_pr_cp}" ]; then
        local _pr_alg _pr_kid _pr_sig
        _pr_alg=$(jq -r '.signature_alg // "none"' "${_pr_cp}")
        _pr_kid=$(jq -r '.key_id // ""' "${_pr_cp}")
        _pr_sig=$(jq -r '.signature // ""' "${_pr_cp}")
        if [ "${_pr_alg}" = "Ed25519" ] && [ -n "${_pr_sig}" ]; then
            # pkeyutl -rawin requires seekable files on both sides (pipe
            # input fails with "unable to determine file size").
            local _pr_pub="$(_pool_capsule_key_path).pub.pem" _pr_body _pr_sigfile _pr_bodyfile
            _pr_body=$(jq -Sc 'del(.signature_alg,.key_id,.signature)' "${_pr_cp}")
            _pr_sigfile=$(mktemp)
            _pr_bodyfile=$(mktemp)
            printf '%s' "${_pr_body}" > "${_pr_bodyfile}"
            if printf '%s' "${_pr_sig}" | base64 -d > "${_pr_sigfile}" 2>/dev/null; then
                if openssl pkeyutl -verify -rawin -pubin -inkey "${_pr_pub}" \
                    -sigfile "${_pr_sigfile}" -in "${_pr_bodyfile}" >/dev/null 2>&1; then
                    _pr_sig_json=$(jq -cn --arg kid "${_pr_kid}" \
                        '{verified:true,alg:"Ed25519",key_id:$kid,note:null}')
                else
                    _pr_sig_json=$(jq -cn --arg kid "${_pr_kid}" \
                        '{verified:false,alg:"Ed25519",key_id:$kid,note:"signature check failed"}')
                fi
            else
                _pr_sig_json=$(jq -cn --arg kid "${_pr_kid}" \
                    '{verified:false,alg:"Ed25519",key_id:$kid,note:"signature not decodable"}')
            fi
            rm -f "${_pr_sigfile}" "${_pr_bodyfile}"
        else
            _pr_sig_json=$(jq -cn '{verified:false,alg:"none",key_id:null,note:"unsigned checkpoint (openssl unavailable at pool time)"}')
        fi
    fi
    jq -cn --argjson chain "${_pr_ok}" --argjson count "${_pr_seq}" \
        --arg head "${_pr_prev}" --argjson sig "${_pr_sig_json}" \
        '{chain_ok:$chain,count:$count,head_hash:$head,signature:$sig}'
}

# --- Manifest validation ------------------------------------------------------
# Validates the pool-task manifest DAG. Prints normalized manifest JSON on
# success; prints {"valid":false,"error":...} and returns 1 on failure.
_pool_manifest_validate() {
    local _pr_manifest="${1}"

    # --- VALIDATE GATES ---
    if [ -f "${SCRIPT_DIR}/pool-gates.sh" ]; then
        . "${SCRIPT_DIR}/pool-gates.sh"
        if ! validate_manifest_gates "${_pr_manifest}"; then
            return 1
        fi
    fi

    local _pr_err
    _pr_err=$(printf '%s' "${_pr_manifest}" | jq -r '
        (.tasks // null) as $t |
        if ($t | type) != "array" or ($t | length) == 0 then
            "manifest must contain a non-empty tasks array"
        elif ([$t[] | select((.id // "") == "")] | length) > 0 then
            "every task requires a non-empty id"
        elif ($t | map(.id) | (length - (unique | length))) > 0 then
            "duplicate task ids"
        elif ([$t[] | select((.prompt // "") == "" and (.workCommand // "") == "")] | length) > 0 then
            "every task requires prompt (or workCommand)"
        else
            empty
        end' 2>/dev/null || true)
    if [ -n "${_pr_err}" ]; then
        jq -cn --arg e "${_pr_err}" '{valid:false,error:$e}'
        return 1
    fi
    # Unknown dependency ids and cycle detection (Kahn topological sort).
    _pr_err=$(printf '%s' "${_pr_manifest}" | jq -r '
        .tasks as $t |
        [$t[].id] as $ids |
        [$t[] | (.dependsOn // [])[] | . as $dep
            | select([($ids | index($dep))] | any(. == null))] as $unknown |
        (if ($unknown | length) > 0
         then "unknown dependency: \($unknown[0])"
         else
           ($t | map({id: .id,
                      deps: [(.dependsOn // [])[] | . as $dep
                          | select([($ids | index($dep))] | any(. != null))]})) as $nodes |
           ($nodes | length) as $n |
           (reduce range(0; ($n + 1)) as $i
              ({todo: $nodes, doneIds: []};
               . as $acc |
               if ($acc.todo | length) == 0 then $acc
               else
                 [$acc.todo[] | . as $task |
                    select(($task.deps // []) |
                           all(($acc.doneIds | index(.)) != null))] as $ready |
                 if ($ready | length) == 0 then ($acc + {cycle: true})
                 else ($acc + {todo: [$acc.todo[] | select((.id as $x
                            | ($ready | map(.id) | index($x)) == null))],
                              doneIds: ($acc.doneIds + [$ready[].id])})
                 end
               end)) as $sort |
           if ($sort.cycle // false) then "dependency cycle detected" else empty end
         end)' 2>/dev/null || true)
    if [ -n "${_pr_err}" ]; then
        jq -cn --arg e "${_pr_err}" '{valid:false,error:$e}'
        return 1
    fi
    # Normalize: defaults + stable manifest order.
    printf '%s' "${_pr_manifest}" | jq -c '
        (.testCommand // null) as $tc |
        [.tasks | to_entries[] | .value + {
            order: .key,
            title: (.value.title // .value.id),
            dependsOn: (.value.dependsOn // []),
            files: (.value.files // []),
            harness: (.value.harness // null),
            workCommand: (.value.workCommand // null),
            testCommand: (.value.testCommand // null)}] |
        {tasks: ., testCommand: $tc}'
}

# --- State helpers (all callers hold the pool lock) ---------------------------
_pool_state_load() { cat "${1}" 2>/dev/null || printf '{}'; }
_pool_state_save() { printf '%s\n' "${2}" > "${1}"; }

_pool_task_by_id() { # $1 stateJSON $2 taskId -> task JSON
    printf '%s' "${1}" | jq -c --arg id "${2}" '[.tasks[] | select(.id == $id)] | .[0] // empty'
}

# Requeue a claimed/working/readyToMerge task (dead worker, merge conflict,
# failed test gate). Bumps attempts; terminal failure beyond maxAttempts.
_pool_requeue_task() {
    # $1 stateFile $2 taskId $3 feedback $4 poolDir $5 poolId
    local _pr_sf="${1}" _pr_id="${2}" _pr_fb="${3}" _pr_dir="${4}" _pr_pool="${5}"
    local _pr_state _pr_max _pr_att
    _pool_lock_acquire "${_pr_dir}" || return 0
    _pr_state=$(_pool_state_load "${_pr_sf}")
    _pr_max=$(printf '%s' "${_pr_state}" | jq -r '.options.maxAttemptsPerTask // 3')
    _pr_state=$(printf '%s' "${_pr_state}" | jq --arg id "${_pr_id}" --arg fb "${_pr_fb}" \
        --arg ts "$(_pool_now)" --argjson max "${_pr_max}" '
        .tasks |= map(if .id == $id then
            .attempts += 1 | .feedback = $fb |
            (if .attempts >= $max then .state = "failed" else .state = "queued" end) |
            .claimedBy = null | .claimAt = null
          else . end) |
        .instances |= map(if .currentTask == $id then
            .state = "idle" | .currentTask = null else . end) |
        .updatedAt = $ts')
    _pool_state_save "${_pr_sf}" "${_pr_state}"
    local _pr_new_state _pr_verdict
    _pr_new_state=$(printf '%s' "${_pr_state}" | jq -r --arg id "${_pr_id}" \
        '[.tasks[] | select(.id == $id)][0].state // "queued"')
    if [ "${_pr_new_state}" = "failed" ]; then _pr_verdict="blocked"; else _pr_verdict="executed"; fi
    _pool_capsule_record "${_pr_dir}" "task_requeue" "${_pr_verdict}" \
        "$(jq -cn --arg id "${_pr_id}" --arg fb "${_pr_fb}" \
            '{task_id:$id,feedback:$fb}')" \
        null "$(jq -cn --arg id "${_pr_id}" '{type:"task_requeue",task_id:$id}')" \
        "${_pr_pool}" >/dev/null || true
    _pool_lock_release "${_pr_dir}"
    printf '%s' "${_pr_new_state}"
}

# --- Worker claim (holds the pool lock for the whole claim) --------------------
_pool_worker_claim() {
    # $1 stateFile $2 instanceId $3 harness $4 maxParallel
    # Prints claimed taskId, or empty. Never returns nonzero.
    local _pr_sf="${1}" _pr_iid="${2}" _pr_h="${3}" _pr_maxpar="${4}"
    local _pr_dir _pr_state _pr_cand
    _pr_dir=$(dirname "${_pr_sf}")
    _pool_lock_acquire "${_pr_dir}" || return 0
    _pr_state=$(_pool_state_load "${_pr_sf}")
    _pr_cand=$(printf '%s' "${_pr_state}" | jq -r --arg h "${_pr_h}" --argjson maxpar "${_pr_maxpar}" '
        . as $s |
        ([$s.instances[] | select(.state == "working")] | length) as $working |
        (if ($maxpar > 0 and $working >= $maxpar) then empty
         else
           [$s.tasks[]
             | select(.state == "queued")
             | select((.harness // "") == "" or .harness == $h)
             | select([(.dependsOn // [])[] as $d
                 | [$s.tasks[] | select(.id == $d) | .state][0]] | all(. == "done"))
             | select((.prompt // "") != "" or (.workCommand // "") != "")]
           | sort_by(.order)
           | .[0].id // empty
         end)' 2>/dev/null || true)
    if [ -z "${_pr_cand}" ]; then
        _pool_lock_release "${_pr_dir}"
        return 0
    fi
    local _pr_session _pr_ts
    _pr_ts=$(date +%s)
    _pr_session=$(printf '%s' "${_pr_state}" | jq -r --arg id "${_pr_cand}" \
        --arg pool "$(printf '%s' "${_pr_state}" | jq -r '.poolId')" \
        '([$pool, $id, ([.tasks[] | select(.id == $id)][0].attempts + 1 | tostring)] | join("-"))')
    _pr_state=$(printf '%s' "${_pr_state}" | jq \
        --arg id "${_pr_cand}" --arg iid "${_pr_iid}" --arg sess "${_pr_session}" \
        --argjson now "${_pr_ts}" --arg ts "$(_pool_now)" '
        .tasks |= map(if .id == $id then
            .state = "working" | .claimedBy = $iid | .claimAt = $now |
            .claimTs = $ts | .sessionId = $sess
          else . end) |
        .instances |= map(if .id == $iid then
            .state = "working" | .currentTask = $id else . end) |
        .updatedAt = $ts')
    _pool_state_save "${_pr_sf}" "${_pr_state}"
    _pool_capsule_record "${_pr_dir}" "task_claim" "executed" \
        "$(jq -cn --arg id "${_pr_cand}" --arg iid "${_pr_iid}" --arg h "${_pr_h}" \
            '{task_id:$id,instance:$iid,harness:$h}')" \
        null "$(jq -cn --arg id "${_pr_cand}" --arg iid "${_pr_iid}" \
            '{type:"task_claim",task_id:$id,instance:$iid}')" \
        "$(printf '%s' "${_pr_state}" | jq -r '.poolId')" >/dev/null || true
    _pool_lock_release "${_pr_dir}"
    printf '%s' "${_pr_cand}"
}

# --- Worker main loop (runs as a background subshell) --------------------------
_pool_worker_main() {
    # $1 stateFile $2 instanceId $3 harness $4 tier $5 maxParallel
    local _pr_sf="${1}" _pr_iid="${2}" _pr_h="${3}" _pr_tier="${4}" _pr_maxpar="${5}"
    local _pr_dir _pr_pool _pr_id _pr_task _pr_state
    _pr_dir=$(dirname "${_pr_sf}")
    _pr_pool=$(_pool_state_load "${_pr_sf}" | jq -r '.poolId // empty')
    while :; do
        _pr_id=$(_pool_worker_claim "${_pr_sf}" "${_pr_iid}" "${_pr_h}" "${_pr_maxpar}")
        if [ -z "${_pr_id}" ]; then
            _pr_state=$(_pool_state_load "${_pr_sf}")
            if [ "$(printf '%s' "${_pr_state}" | jq '[.tasks[] | select(.state == "queued" or .state == "working" or .state == "readyToMerge")] | length')" = "0" ]; then
                exit 0
            fi
            sleep 1
            continue
        fi
        _pr_state=$(_pool_state_load "${_pr_sf}")
        _pr_task=$(_pool_task_by_id "${_pr_state}" "${_pr_id}")
        local _pr_prompt _pr_wt _pr_branch _pr_session _pr_wc
        _pr_prompt=$(printf '%s' "${_pr_task}" | jq -r '.prompt // empty')
        _pr_wt=$(printf '%s' "${_pr_task}" | jq -r '.worktree // empty')
        _pr_branch=$(printf '%s' "${_pr_task}" | jq -r '.branch // empty')
        _pr_session=$(printf '%s' "${_pr_task}" | jq -r '.sessionId // empty')
        _pr_wc=$(printf '%s' "${_pr_task}" | jq -r '.workCommand // empty')
        local _pr_repo _pr_base _pr_opts
        _pr_repo=$(printf '%s' "${_pr_state}" | jq -r '.repo.path // empty')
        _pr_base=$(printf '%s' "${_pr_state}" | jq -r '.repo.baseSha // empty')
        _pr_opts=$(printf '%s' "${_pr_task}" | jq -c '.opts // {}')
        # Ensure the worktree exists (first claim: branch from the CURRENT base
        # tip so dependent tasks see their predecessors' merged work; a later
        # attempt reuses the branch that already carries the prior work).
        local _pr_basebranch
        _pr_basebranch=$(printf '%s' "${_pr_state}" | jq -r '.repo.baseBranch // empty')
        if [ -n "${_pr_wt}" ] && [ ! -d "${_pr_wt}" ]; then
            if git -C "${_pr_repo}" show-ref --verify --quiet "refs/heads/${_pr_branch}" 2>/dev/null; then
                git -C "${_pr_repo}" worktree add "${_pr_wt}" "${_pr_branch}" >/dev/null 2>&1 || true
            else
                git -C "${_pr_repo}" worktree add -b "${_pr_branch}" "${_pr_wt}" \
                    "refs/heads/${_pr_basebranch}" >/dev/null 2>&1 || true
            fi
        fi
        local _pr_result
        if [ -n "${_pr_wc}" ]; then
            # Non-LLM task: run the declared command inside the worktree.
            local _pr_out _pr_ok
            _pr_out=$( (cd "${_pr_wt}" 2>/dev/null && sh -c "${_pr_wc}") 2>&1; printf 'rc=%s\n' "$?")
            case "${_pr_out}" in
                *rc=0) _pr_ok=true ;;
                *) _pr_ok=false ;;
            esac
            _pr_result=$(jq -cn --argjson ok "${_pr_ok}" \
                --arg out "$(printf '%s\n' "${_pr_out}" | sed '$d' | tail -c 4000)" \
                '{success:$ok,decision:(if $ok then "WORKCOMMAND" else "WORKCOMMAND_FAILED" end),output:$out}')
        else
            # LLM task: full Worker/Reviewer loop inside the worktree.
            _pr_result=$( (cd "${_pr_wt}" 2>/dev/null && \
                invoke_haha_harness_adapter_run "${_pr_prompt}" "${_pr_h}" \
                "$(printf '%s' "${_pr_opts}" | jq -r '.maxIterations // 10')" \
                "$(printf '%s' "${_pr_opts}" | jq -r '.maxAutonomousRetries // 3')" \
                "$(printf '%s' "${_pr_opts}" | jq -r '.workGuidelines // ""')" \
                "$(printf '%s' "${_pr_opts}" | jq -r '.reviewGuidelines // ""')" \
                "${_pr_session}" "${_pr_tier}") || true)
        fi
        if [ -z "${_pr_result}" ]; then
            _pr_result='{"success":false,"reason":"worker produced no result"}'
        fi
        # Record the outcome under the lock.
        _pool_lock_acquire "${_pr_dir}" || exit 1
        _pr_state=$(_pool_state_load "${_pr_sf}")
        local _pr_okv
        _pr_okv=$(printf '%s' "${_pr_result}" | jq -r '.success // false')
        if [ "${_pr_okv}" = "true" ]; then
            _pr_state=$(printf '%s' "${_pr_state}" | jq \
                --arg id "${_pr_id}" --argjson res "${_pr_result}" --arg ts "$(_pool_now)" \
                --arg iid "${_pr_iid}" '
                .tasks |= map(if .id == $id then
                    .state = "readyToMerge" | .result = $res else . end) |
                .mergeQueue += [$id] |
                .instances |= map(if .id == $iid then
                    .state = "idle" | .currentTask = null | .tasksDone += 1 else . end) |
                .updatedAt = $ts')
            _pool_state_save "${_pr_sf}" "${_pr_state}"
            _pool_capsule_record "${_pr_dir}" "task_review_shipped" "executed" \
                "$(jq -cn --arg id "${_pr_id}" --arg iid "${_pr_iid}" --arg h "${_pr_h}" \
                    '{task_id:$id,instance:$iid,harness:$h}')" \
                "${_pr_result}" \
                "$(jq -cn --arg id "${_pr_id}" '{type:"task_ready_to_merge",task_id:$id}')" \
                "${_pr_pool}" >/dev/null || true
            _pool_lock_release "${_pr_dir}"
        else
            _pool_lock_release "${_pr_dir}"
            local _pr_reason
            _pr_reason=$(printf '%s' "${_pr_result}" | jq -r '.reason // .error // .stage // "task attempt failed"')
            _pool_requeue_task "${_pr_sf}" "${_pr_id}" "${_pr_reason}" "${_pr_dir}" "${_pr_pool}" >/dev/null || true
        fi
    done
}

# --- Coordinator: strictly sequential merge queue --------------------------------
_pool_merge_next() {
    # $1 stateFile -> prints {"empty":true} | {"merged":..,"commit":..} |
    #                  {"conflict":..} | {"test_failed":..}. Never returns nonzero.
    local _pr_sf="${1}"
    local _pr_dir _pr_state _pr_id
    _pr_dir=$(dirname "${_pr_sf}")
    _pool_lock_acquire "${_pr_dir}" || printf '{"empty":true}'
    _pr_state=$(_pool_state_load "${_pr_sf}")
    _pr_id=$(printf '%s' "${_pr_state}" | jq -r '.mergeQueue[0] // empty')
    if [ -z "${_pr_id}" ]; then
        _pool_lock_release "${_pr_dir}"
        printf '{"empty":true}'
        return 0
    fi
    _pr_state=$(printf '%s' "${_pr_state}" | jq --arg ts "$(_pool_now)" \
        '.mergeQueue |= .[1:] | .updatedAt = $ts')
    _pool_state_save "${_pr_sf}" "${_pr_state}"
    _pool_lock_release "${_pr_dir}"

    local _pr_repo _pr_branch _pr_wt _pr_task _pr_pool
    _pr_task=$(_pool_task_by_id "${_pr_state}" "${_pr_id}")
    _pr_repo=$(printf '%s' "${_pr_state}" | jq -r '.repo.path')
    _pr_pool=$(printf '%s' "${_pr_state}" | jq -r '.poolId')
    _pr_branch=$(printf '%s' "${_pr_task}" | jq -r '.branch')
    _pr_wt=$(printf '%s' "${_pr_task}" | jq -r '.worktree')
    # Git identity for commits created by the pool (merge commits, worktree
    # commits); repositories without user identity configured still work.
    local _pr_guser _pr_gemail
    _pr_guser="${HAHA_POOL_GIT_USER:-haha-pool}"
    _pr_gemail="${HAHA_POOL_GIT_EMAIL:-haha-pool@localhost}"
    # Commit any outstanding worktree state (workCommand output, or an LLM
    # task that finished without committing) onto the task branch.
    if [ -d "${_pr_wt}" ]; then
        git -C "${_pr_wt}" add -A >/dev/null 2>&1 || true
        git -C "${_pr_wt}" -c user.name="${_pr_guser}" -c user.email="${_pr_gemail}" \
            commit -m "haha-pool: task ${_pr_id} work" >/dev/null 2>&1 || true
    fi
    # --- CHECKPOINT: Before merge ---
    _pool_checkpoint_create "${_pr_pool}" "${_pr_id}" "Pre-merge checkpoint"

    # --- MULTI-STAGE GATES: Run gates before merge ---
    if [ -f "${SCRIPT_DIR}/pool-gates.sh" ]; then
        . "${SCRIPT_DIR}/pool-gates.sh"
        local _pr_manifest="${_pr_dir}/manifest.json"
        if [ -f "${_pr_manifest}" ]; then
            if ! run_task_gates "$(_pool_dir "${_pr_pool}")" "${_pr_pool}" "${_pr_id}" "$(cat "${_pr_manifest}")"; then
                local _gate_exit=$?
                if [ $_gate_exit -eq 2 ]; then
                    _pool_update_task_state "${_pr_sf}" "${_pr_id}" "manualReview"
                    _pool_lock_release "${_pr_dir}"
                    jq -cn --arg id "${_pr_id}" '{manual_review:$id}'
                    return 0
                else
                    _pool_update_task_state "${_pr_sf}" "${_pr_id}" "gateFailed"
                    _pool_lock_release "${_pr_dir}"
                    jq -cn --arg id "${_pr_id}" '{gate_failed:$id}'
                    return 0
                fi
            fi
        fi
    fi

    local _pr_pre _pr_merge_out _pr_merge_rc=0
    _pr_pre=$(git -C "${_pr_repo}" rev-parse HEAD 2>/dev/null || true)
    _pr_merge_out=$(git -C "${_pr_repo}" -c user.name="${_pr_guser}" \
        -c user.email="${_pr_gemail}" merge --no-ff "${_pr_branch}" \
        -m "haha-pool: merge task ${_pr_id} (pool ${_pr_pool})" 2>&1) || _pr_merge_rc=$?
    if [ "${_pr_merge_rc}" -ne 0 ]; then
        git -C "${_pr_repo}" merge --abort >/dev/null 2>&1 || true
        _pool_requeue_task "${_pr_sf}" "${_pr_id}" \
            "merge conflict with latest base: ${_pr_merge_out}" \
            "${_pr_dir}" "${_pr_pool}" >/dev/null || true
        jq -cn --arg id "${_pr_id}" '{conflict:$id}'
        return 0
    fi
    # Test gate (manifest root testCommand, overridable per task).
    local _pr_test _pr_test_out
    _pr_test=$(printf '%s' "${_pr_task}" | jq -r '.testCommand // empty')
    if [ -z "${_pr_test}" ]; then
        _pr_test=$(printf '%s' "${_pr_state}" | jq -r '.options.testCommand // empty')
    fi
    if [ -n "${_pr_test}" ]; then
        _pr_test_out=$( (cd "${_pr_repo}" && sh -c "${_pr_test}") 2>&1 || true)
        if [ "${?}" != "0" ]; then :; fi
        if ! (cd "${_pr_repo}" 2>/dev/null && sh -c "${_pr_test}" >/dev/null 2>&1); then
            git -C "${_pr_repo}" reset --hard "${_pr_pre}" >/dev/null 2>&1 || true
            _pool_requeue_task "${_pr_sf}" "${_pr_id}" \
                "test gate failed: ${_pr_test_out}" \
                "${_pr_dir}" "${_pr_pool}" >/dev/null || true
            jq -cn --arg id "${_pr_id}" '{test_failed:$id}'
            return 0
        fi
    fi
    # Merged: mark done, seal the capsule, clean the worktree and branch.
    local _pr_head
    _pr_head=$(git -C "${_pr_repo}" rev-parse HEAD)
    _pool_lock_acquire "${_pr_dir}" || return 0
    _pr_state=$(_pool_state_load "${_pr_sf}")
    _pr_state=$(printf '%s' "${_pr_state}" | jq --arg id "${_pr_id}" \
        --arg commit "${_pr_head}" --arg ts "$(_pool_now)" '
        .tasks |= map(if .id == $id then
            .state = "done" | .merge = {commit: $commit, at: $ts} else . end) |
        .repo.headSha = $commit | .updatedAt = $ts')
    _pool_state_save "${_pr_sf}" "${_pr_state}"
    _pool_capsule_record "${_pr_dir}" "task_merge" "executed" \
        "$(jq -cn --arg id "${_pr_id}" --arg commit "${_pr_head}" \
            '{task_id:$id,commit:$commit}')" \
        "$(jq -cn --arg commit "${_pr_head}" '{commit:$commit}')" \
        "$(jq -cn --arg id "${_pr_id}" --arg commit "${_pr_head}" \
            '{type:"task_merge",task_id:$id,commit:$commit}')" \
        "${_pr_pool}" >/dev/null || true

    # --- CHECKPOINT: After successful merge ---
    _pool_checkpoint_create "${_pr_pool}" "${_pr_id}" "Post-merge checkpoint"

    _pool_lock_release "${_pr_dir}"
    if [ "$(printf '%s' "${_pr_state}" | jq -r '.options.keepWorktrees // false')" != "true" ]; then
        git -C "${_pr_repo}" worktree remove --force "${_pr_wt}" >/dev/null 2>&1 || true
        git -C "${_pr_repo}" branch -d "${_pr_branch}" >/dev/null 2>&1 || true
    fi
    jq -cn --arg id "${_pr_id}" --arg commit "${_pr_head}" '{merged:$id,commit:$commit}'
}

# Propagate failure: dependents of failed/blocked tasks become blocked.
_pool_propagate_blocked() {
    # $1 stateFile. Never returns nonzero.
    local _pr_sf="${1}" _pr_dir _pr_state _pr_changed
    _pr_dir=$(dirname "${_pr_sf}")
    _pool_lock_acquire "${_pr_dir}" || return 0
    _pr_state=$(_pool_state_load "${_pr_sf}")
    _pr_changed=$(printf '%s' "${_pr_state}" | jq -r '
        . as $s |
        [$s.tasks[]
          | select(.state == "queued" or .state == "working" or .state == "readyToMerge")
          | select([(.dependsOn // [])[] as $d
              | [$s.tasks[] | select(.id == $d) | .state][0]
              | select(. == "failed" or . == "blocked")] | length > 0)
          | .id] | join(",")' 2>/dev/null || true)
    if [ -n "${_pr_changed}" ]; then
        local _pr_ids
        _pr_ids=$(printf '%s' "${_pr_changed}" | jq -Rc 'split(",")')
        _pr_state=$(printf '%s' "${_pr_state}" | jq --argjson ids "${_pr_ids}" \
            '.tasks |= map(if (.id as $i | $ids | index($i)) != null then .state = "blocked" else . end)')
        _pool_state_save "${_pr_sf}" "${_pr_state}"
        local _pr_tid
        for _pr_tid in $(printf '%s' "${_pr_changed}" | tr ',' ' '); do
            _pool_capsule_record "${_pr_dir}" "task_blocked" "blocked" \
                "$(jq -cn --arg id "${_pr_tid}" '{task_id:$id}')" null \
                "$(jq -cn --arg id "${_pr_tid}" '{type:"task_blocked",task_id:$id}')" \
                "$(printf '%s' "${_pr_state}" | jq -r '.poolId')" >/dev/null || true
        done
    fi
    _pool_lock_release "${_pr_dir}"
}

# --- Pool entry point ------------------------------------------------------------
# $1 optsJSON: {manifest, instances:[{id?,harness,tier?} | string], repoPath,
#   baseBranch, maxAttemptsPerTask, maxParallel, poolTimeoutSeconds,
#   maxIterations, maxAutonomousRetries, tier, workGuidelines,
#   reviewGuidelines, allowDirty, keepWorktrees}
invoke_haha_pool_run() {
    local _pr_opts="${1}"
    local _pr_manifest _pr_instances _pr_repo _pr_base _pr_pool _pr_dir _pr_sf
    local _pr_state _pr_i

    # --- Validate manifest --------------------------------------------------------
    _pr_manifest=$(printf '%s' "${_pr_opts}" | jq -r '.manifest // empty')
    if [ -z "${_pr_manifest}" ]; then
        local _pr_mp
        _pr_mp=$(printf '%s' "${_pr_opts}" | jq -r '.manifestPath // empty')
        if [ -n "${_pr_mp}" ] && [ -f "${_pr_mp}" ]; then
            _pr_manifest=$(cat "${_pr_mp}" 2>/dev/null || true)
        fi
    fi
    if [ -z "${_pr_manifest}" ]; then
        jq -cn '{success:false,error:"manifest or manifestPath is required"}'
        return 1
    fi
    local _pr_validated=""
    _pr_validated=$(_pool_manifest_validate "${_pr_manifest}" 2>/dev/null || true)
    if [ -z "${_pr_validated}" ] \
       || [ "$(printf '%s' "${_pr_validated}" | jq -r '.valid // true')" = "false" ]; then
        if [ -n "${_pr_validated}" ]; then
            printf '%s\n' "${_pr_validated}"
        else
            jq -cn '{success:false,error:"manifest failed to validate"}'
        fi
        return 1
    fi
    _pr_manifest="${_pr_validated}"

    # --- Validate instances ---------------------------------------------------------
    _pr_instances=$(printf '%s' "${_pr_opts}" | jq -c '[.instances[]?]')
    if [ "$(printf '%s' "${_pr_instances}" | jq 'length')" -eq 0 ]; then
        jq -cn '{success:false,error:"at least one pool instance is required"}'
        return 1
    fi
    _pr_instances=$(printf '%s' "${_pr_instances}" \
        | jq -c --arg tier "$(printf '%s' "${_pr_opts}" | jq -r '.tier // "ultra"')" '
        to_entries | map(
            (if (.value | type) == "string" then {harness: .value} else .value end)
            + {id: (.value.id // ("i" + (.key | tostring))),
               tier: (.value.tier // $tier)})')
    local _pr_h _pr_t
    for _pr_h in $(printf '%s' "${_pr_instances}" | jq -r '.[].harness'); do
        _pr_t=$(printf '%s' "${_pr_instances}" | jq -r --arg h "${_pr_h}" \
            '[.[] | select(.harness == $h)][0].tier')
        if [ -z "$(resolve_harness_settings "${_pr_h}" "${_pr_t}" 2>/dev/null || true)" ]; then
            jq -cn --arg h "${_pr_h}" '{success:false,error:("unknown harness: " + $h)}'
            return 1
        fi
    done

    # --- Validate repository ----------------------------------------------------------
    _pr_repo=$(printf '%s' "${_pr_opts}" | jq -r '.repoPath // "."')
    if ! git -C "${_pr_repo}" rev-parse --git-dir >/dev/null 2>&1; then
        jq -cn --arg p "${_pr_repo}" '{success:false,error:("not a git repository: " + $p)}'
        return 1
    fi
    _pr_base=$(printf '%s' "${_pr_opts}" | jq -r '.baseBranch // empty')
    if [ -z "${_pr_base}" ]; then
        _pr_base=$(git -C "${_pr_repo}" symbolic-ref --short HEAD 2>/dev/null || true)
    fi
    if [ -z "${_pr_base}" ]; then
        jq -cn '{success:false,error:"could not determine base branch (detached HEAD?)"}'
        return 1
    fi
    if [ "$(printf '%s' "${_pr_opts}" | jq -r '.allowDirty // false')" != "true" ] \
       && [ -n "$(git -C "${_pr_repo}" status --porcelain 2>/dev/null)" ]; then
        jq -cn '{success:false,error:"repository is dirty; commit or stash first, or pass allowDirty:true"}'
        return 1
    fi

    # --- Initialize pool state -----------------------------------------------------------
    local _pr_base_sha
    _pr_base_sha=$(git -C "${_pr_repo}" rev-parse HEAD)
    _pr_pool="haha-pool-$(date +%s)-$$"
    _pr_dir=$(_pool_dir "${_pr_pool}")
    _pr_sf=$(_pool_state_file "${_pr_pool}")
    mkdir -p "${_pr_dir}/worktrees" "${_pr_dir}/capsules"
    local _pr_opts_norm
    _pr_opts_norm=$(printf '%s' "${_pr_opts}" | jq -c '
        {maxAttemptsPerTask: (.maxAttemptsPerTask // 3),
         maxParallel: (.maxParallel // 0),
         poolTimeoutSeconds: (.poolTimeoutSeconds // 0),
         maxIterations: (.maxIterations // 10),
         maxAutonomousRetries: (.maxAutonomousRetries // 3),
         tier: (.tier // "ultra"),
         workGuidelines: (.workGuidelines // ""),
         reviewGuidelines: (.reviewGuidelines // ""),
         testCommand: (.testCommand // null),
         allowDirty: (.allowDirty // false),
         keepWorktrees: (.keepWorktrees // false)}')
    # Manifest-level testCommand is the pool-wide gate when the caller did
    # not pass one in options (per-task testCommand still takes precedence).
    _pr_opts_norm=$(printf '%s' "${_pr_opts_norm}" | jq -c \
        --argjson mtc "$(printf '%s' "${_pr_manifest}" | jq -c '.testCommand // null')" \
        'if .testCommand == null then . + {testCommand: $mtc} else . end')
    local _pr_task_list
    _pr_task_list=$(printf '%s' "${_pr_manifest}" | jq -c \
        --arg pool "${_pr_pool}" --arg dir "${_pr_dir}" --argjson opts "${_pr_opts_norm}" '
        [.tasks[] | . + {
            state: "queued", attempts: 0, claimedBy: null, claimAt: null,
            sessionId: null, result: null, feedback: "", merge: null,
            branch: ("haha/pool/" + $pool + "/" + .id),
            worktree: ($dir + "/worktrees/" + .id),
            opts: $opts}]')
    _pr_state=$(jq -cn \
        --arg pool "${_pr_pool}" --arg ts "$(_pool_now)" \
        --arg repo "${_pr_repo}" --arg base "${_pr_base}" --arg sha "${_pr_base_sha}" \
        --argjson instances "${_pr_instances}" --argjson tasks "${_pr_task_list}" \
        --argjson options "${_pr_opts_norm}" '
        {poolId:$pool,createdAt:$ts,updatedAt:$ts,status:"running",
         repo:{path:$repo,baseBranch:$base,baseSha:$sha,headSha:$sha},
         instances:($instances | map(. + {state:"idle",currentTask:null,tasksDone:0})),
         tasks:$tasks,mergeQueue:[],
         options:$options}')
    _pool_state_save "${_pr_sf}" "${_pr_state}"
    _pool_capsule_record "${_pr_dir}" "pool_start" "executed" \
        "$(jq -cn --arg pool "${_pr_pool}" --arg base "${_pr_base}" \
            --argjson tasks "$(printf '%s' "${_pr_manifest}" | jq -c '[.tasks[].id]')" \
            '{pool_id:$pool,base:$base,tasks:$tasks}')" \
        null "$(jq -cn --arg pool "${_pr_pool}" '{type:"pool_start",pool_id:$pool}')" \
        "${_pr_pool}" >/dev/null || true

    # --- Spawn workers (job control: own process groups, like mixed-mode) -----------------
    local _HAHA_POOL_MONITOR_PREV="off"
    case "$-" in *m*) _HAHA_POOL_MONITOR_PREV="on";; esac
    set -m 2>/dev/null || true
    local _pr_pids=() _pr_iid _pr_iharness _pr_itier _pr_pid
    for _pr_i in $(printf '%s' "${_pr_instances}" | jq -r '.[].id'); do
        _pr_iharness=$(printf '%s' "${_pr_instances}" | jq -r --arg id "${_pr_i}" \
            '[.[] | select(.id == $id)][0].harness')
        _pr_itier=$(printf '%s' "${_pr_instances}" | jq -r --arg id "${_pr_i}" \
            '[.[] | select(.id == $id)][0].tier')
        _pool_worker_main "${_pr_sf}" "${_pr_i}" "${_pr_iharness}" "${_pr_itier}" \
            "$(printf '%s' "${_pr_opts_norm}" | jq -r '.maxParallel')" &
        _pr_pids+=("$!")
    done
    case "${_HAHA_POOL_MONITOR_PREV}" in on) set -m ;; *) set +m ;; esac

    # --- Coordinator loop ------------------------------------------------------------------
    local _pr_start=${SECONDS} _pr_timeout _pr_alive=true
    _pr_timeout=$(printf '%s' "${_pr_opts_norm}" | jq -r '.poolTimeoutSeconds')
    while [ "${_pr_alive}" = "true" ]; do
        while [ "$(jq -r '.mergeQueue | length' "${_pr_sf}" 2>/dev/null || echo 0)" -gt 0 ]; do
            _pool_merge_next "${_pr_sf}" >/dev/null || true
        done
        _pool_propagate_blocked "${_pr_sf}" || true
        # Dead-worker requeue: a claim whose owning worker process is gone.
        _pr_state=$(_pool_state_load "${_pr_sf}")
        local _pr_tid _pr_owner _pr_wp _pr_n
        for _pr_tid in $(printf '%s' "${_pr_state}" | jq -r \
            '[.tasks[] | select(.state == "working") | .id] | join(" ")' 2>/dev/null || true); do
            _pr_owner=$(printf '%s' "${_pr_state}" | jq -r --arg id "${_pr_tid}" \
                '[.tasks[] | select(.id == $id)][0].claimedBy // empty')
            _pr_wp=""
            for _pr_n in "${!_pr_pids[@]}"; do
                if [ "$(printf '%s' "${_pr_instances}" | jq -r --argjson n "${_pr_n}" '.[$n].id')" = "${_pr_owner}" ]; then
                    _pr_wp="${_pr_pids[${_pr_n}]}"
                fi
            done
            if [ -n "${_pr_wp}" ] && ! kill -0 "${_pr_wp}" 2>/dev/null; then
                _pool_requeue_task "${_pr_sf}" "${_pr_tid}" "worker process died" \
                    "${_pr_dir}" "${_pr_pool}" >/dev/null || true
            fi
        done
        _pr_state=$(_pool_state_load "${_pr_sf}")
        if [ "$(printf '%s' "${_pr_state}" | jq '[.tasks[] | select(.state == "queued" or .state == "working" or .state == "readyToMerge")] | length')" = "0" ] \
           && [ "$(printf '%s' "${_pr_state}" | jq '.mergeQueue | length')" -eq 0 ]; then
            _pr_alive=false
            break
        fi
        if [ "${_pr_timeout}" -gt 0 ] && [ $((SECONDS - _pr_start)) -ge "${_pr_timeout}" ]; then
            for _pr_pid in "${_pr_pids[@]}"; do
                kill -- -"${_pr_pid}" 2>/dev/null || kill "${_pr_pid}" 2>/dev/null || true
            done
            _pr_alive=false
            _pool_lock_acquire "${_pr_dir}" || true
            _pr_state=$(_pool_state_load "${_pr_sf}")
            _pr_state=$(printf '%s' "${_pr_state}" | jq --arg ts "$(_pool_now)" \
                '.status = "timeout" | .tasks |= map(if .state == "queued" or .state == "working"
                    then .state = "failed" | .feedback = "pool timeout" else . end) | .updatedAt = $ts')
            _pool_state_save "${_pr_sf}" "${_pr_state}"
            _pool_lock_release "${_pr_dir}"
            break
        fi
        sleep 1
    done
    for _pr_pid in "${_pr_pids[@]}"; do wait "${_pr_pid}" 2>/dev/null || true; done
    # Drain any last-second completions.
    while [ "$(jq -r '.mergeQueue | length' "${_pr_sf}" 2>/dev/null || echo 0)" -gt 0 ]; do
        _pool_merge_next "${_pr_sf}" >/dev/null || true
    done

    # --- Finalize: status, checkpoint, verification, summary -----------------------------
    _pr_state=$(_pool_state_load "${_pr_sf}")
    local _pr_failed _pr_blocked _pr_status
    _pr_failed=$(printf '%s' "${_pr_state}" | jq '[.tasks[] | select(.state == "failed")] | length')
    _pr_blocked=$(printf '%s' "${_pr_state}" | jq '[.tasks[] | select(.state == "blocked")] | length')
    if [ "$(printf '%s' "${_pr_state}" | jq -r '.status')" = "timeout" ]; then
        _pr_status="timeout"
    elif [ "$((_pr_failed + _pr_blocked))" -gt 0 ]; then
        _pr_status="failed"
    else
        _pr_status="completed"
    fi
    _pool_lock_acquire "${_pr_dir}" || true
    _pr_state=$(_pool_state_load "${_pr_sf}")
    _pr_state=$(printf '%s' "${_pr_state}" | jq --arg st "${_pr_status}" --arg ts "$(_pool_now)" \
        '.status = $st | .updatedAt = $ts')
    _pool_state_save "${_pr_sf}" "${_pr_state}"
    _pool_lock_release "${_pr_dir}"
    local _pr_cverdict="blocked"
    [ "${_pr_status}" = "completed" ] && _pr_cverdict="executed"
    _pool_capsule_record "${_pr_dir}" "pool_${_pr_status}" "${_pr_cverdict}" \
        "$(jq -cn --arg pool "${_pr_pool}" --arg st "${_pr_status}" \
            '{pool_id:$pool,status:$st}')" \
        "$(printf '%s' "${_pr_state}" | jq -c '{tasks:[.tasks[] | {id,state,attempts,merge}]}')" \
        "$(jq -cn --arg pool "${_pr_pool}" --arg st "${_pr_status}" \
            '{type:"pool_complete",pool_id:$pool,status:$st}')" \
        "${_pr_pool}" >/dev/null || true
    local _pr_cp _pr_verify
    _pr_cp=$(_pool_capsule_checkpoint "${_pr_dir}" "${_pr_pool}")
    _pr_verify=$(_pool_capsule_verify "${_pr_dir}")
    local _pr_ok=false
    [ "${_pr_status}" = "completed" ] && _pr_ok=true
    jq -cn --arg pool "${_pr_pool}" --arg status "${_pr_status}" \
        --arg base "${_pr_base}" --arg dir "${_pr_dir}" \
        --argjson ok "${_pr_ok}" --argjson state "${_pr_state}" \
        --argjson verify "${_pr_verify}" \
        '{success:$ok,poolId:$pool,status:$status,base:$base,stateDir:$dir,
          tasks:[$state.tasks[] | {id,state,attempts,merge,feedback}],
          repo:$state.repo,
          capsules:{ledger:($dir + "/capsules/ledger.jsonl"),
                    checkpoint:($dir + "/capsules/checkpoint.json"),
                    count:$verify.count,chain_ok:$verify.chain_ok,
                    signature:$verify.signature}}'
    return 0
}

invoke_haha_pool_status() {
    # $1 poolId (optional: most recent pool when empty)  $2 verifyCapsules
    local _pr_pool="${1:-}" _pr_verify="${2:-true}" _pr_sf _pr_dir
    if [ -z "${_pr_pool}" ]; then
        _pr_pool=$(ls -1t "${HAHA_STATE_BASE}/pool" 2>/dev/null | head -n 1 || true)
    fi
    if [ -z "${_pr_pool}" ] || [ ! -f "$(_pool_state_file "${_pr_pool}")" ]; then
        jq -cn '{success:false,error:"no pool found"}'
        return 1
    fi
    _pr_sf=$(_pool_state_file "${_pr_pool}")
    _pr_dir=$(_pool_dir "${_pr_pool}")
    local _pr_state _pr_capsverify="null"
    _pr_state=$(_pool_state_load "${_pr_sf}")
    if [ "${_pr_verify}" = "true" ]; then
        _pr_capsverify=$(_pool_capsule_verify "${_pr_dir}")
    fi
    jq -cn --argjson state "${_pr_state}" --argjson verify "${_pr_capsverify}" \
        '{success:true,
          pool:($state | {poolId,status,createdAt,updatedAt,repo,
                          tasks:[.tasks[] | {id,state,attempts,claimedBy,merge,feedback}],
                          mergeQueue,instances}),
          capsuleVerification:$verify}'
    return 0
}

# --- MCP handlers ---------------------------------------------------------------------
handle_pool_run() {
    local _pr_id="${1}" _pr_params="${2:-"{}"}"
    local _pr_manifest _pr_mp
    _pr_manifest=$(printf '%s' "${_pr_params}" | jq -c '.manifest // empty')
    _pr_mp=$(printf '%s' "${_pr_params}" | jq -r '.manifestPath // empty')
    if [ -z "${_pr_manifest}" ] && [ -n "${_pr_mp}" ]; then
        if [ ! -f "${_pr_mp}" ]; then
            json_response "${_pr_id}" "" "$(mcp_error -32602 "manifestPath not found: ${_pr_mp}")"
            return 0
        fi
        _pr_manifest=$(jq -c '.' "${_pr_mp}" 2>/dev/null || true)
    fi
    if [ -z "${_pr_manifest}" ]; then
        json_response "${_pr_id}" "" "$(mcp_error -32602 "manifest or manifestPath is required")"
        return 0
    fi
    local _pr_opts _pr_result=""
    _pr_opts=$(printf '%s' "${_pr_params}" | jq --argjson manifest "${_pr_manifest}" \
        '. + {manifest: $manifest} | del(.manifestPath)')
    if ! _pr_result=$(invoke_haha_pool_run "${_pr_opts}"); then
        : # invoke_haha_pool_run reports its failure as JSON on stdout.
    fi
    if [ -z "${_pr_result}" ]; then
        _pr_result='{"success":false,"error":"pool run failed"}'
    fi
    json_response "${_pr_id}" "${_pr_result}"
    return 0
}

handle_pool_status() {
    local _pr_id="${1}" _pr_params="${2:-"{}"}"
    local _pr_pool _pr_verify _pr_result=""
    _pr_pool=$(printf '%s' "${_pr_params}" | jq -r '.poolId // empty')
    _pr_verify=$(printf '%s' "${_pr_params}" | jq -r '.verifyCapsules // true')
    if ! _pr_result=$(invoke_haha_pool_status "${_pr_pool}" "${_pr_verify}"); then
        : # errors are reported as JSON on stdout
    fi
    json_response "${_pr_id}" "${_pr_result}"
    return 0
}
