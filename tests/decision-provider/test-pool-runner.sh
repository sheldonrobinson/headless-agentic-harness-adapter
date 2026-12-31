#!/usr/bin/env bash
# Tests for the Haha pool runner (bash): heterogeneous agent pool with task
# DAGs, git worktree isolation, sequential merge queue, and the Agent Action
# Capsule evidence ledger.
#
# Usage: bash tests/decision-provider/test-pool-runner.sh

set -u

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${TEST_DIR}/../.." && pwd)"

HAHA_STATE_BASE="$(mktemp -d)"
export HAHA_STATE_BASE
export PLUGIN_ROOT="${REPO_ROOT}"

# Same loading pattern as test-haha-layer.sh: renamed copy of haha.sh next to
# symlinks of the shared modules (the main entry point only runs when the
# basename matches; sourcing needs the module symlinks).
LIB_DIR="$(mktemp -d)"
cp "${REPO_ROOT}/bin/haha.sh" "${LIB_DIR}/Haha-loop-lib.sh"
ln -s "${REPO_ROOT}/bin/mcp-sdk.sh" "${LIB_DIR}/mcp-sdk.sh"
ln -s "${REPO_ROOT}/bin/decision-provider.sh" "${LIB_DIR}/decision-provider.sh"
ln -s "${REPO_ROOT}/bin/haha-harness-adapter.sh" "${LIB_DIR}/haha-harness-adapter.sh"
ln -s "${REPO_ROOT}/bin/pool-runner.sh" "${LIB_DIR}/pool-runner.sh"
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

new_temp_repo() {
    local _t_repo
    _t_repo="$(mktemp -d)"
    git -C "${_t_repo}" init -q -b main
    git -C "${_t_repo}" -c user.email=test@haha -c user.name=test \
        commit -q --allow-empty -m "base"
    printf '%s' "${_t_repo}"
}

echo "== bash pool runner =="

# 1. Manifest validation: cycle detection
CYCLE=$(_pool_manifest_validate '{"tasks":[{"id":"a","prompt":"A","dependsOn":["b"]},{"id":"b","prompt":"B","dependsOn":["a"]}]}' || true)
assert_eq "manifest cycle detected" "true" "$(printf '%s' "${CYCLE}" | jq -r '(.valid == false) and (.error | contains("cycle"))')"

# 2. Manifest validation: unknown dependency
UNK=$(_pool_manifest_validate '{"tasks":[{"id":"a","prompt":"A","dependsOn":["nope"]}]}' || true)
assert_eq "manifest unknown dependency" "false" "$(printf '%s' "${UNK}" | jq -r '.valid')"

# 3. Manifest validation: duplicate ids
DUP=$(_pool_manifest_validate '{"tasks":[{"id":"a","prompt":"A"},{"id":"a","prompt":"A2"}]}' || true)
assert_eq "manifest duplicate ids rejected" "false" "$(printf '%s' "${DUP}" | jq -r '.valid')"

# 4. Manifest validation: task without prompt or workCommand
NOP=$(_pool_manifest_validate '{"tasks":[{"id":"a"}]}' || true)
assert_eq "manifest task without work rejected" "false" "$(printf '%s' "${NOP}" | jq -r '.valid')"

# 5. Full pool run: DAG of workCommand tasks, merged in dependency order.
REPO=$(new_temp_repo)
MANIFEST=$(jq -cn \
    '{tasks:[
        {id:"t1", workCommand:"echo one > a.txt"},
        {id:"t2", workCommand:"cat a.txt > b.txt && echo two >> b.txt", dependsOn:["t1"]}
     ]}')
OPTS=$(jq -cn --arg manifest "${MANIFEST}" --arg repo "${REPO}" \
    '{manifest: $manifest, instances:[{id:"i0",harness:"anthropic/claude-code"}],
      repoPath: $repo, maxAttemptsPerTask: 2, poolTimeoutSeconds: 60}')
RESULT=$(invoke_haha_pool_run "${OPTS}")
assert_eq "pool run succeeds" "true" "$(printf '%s' "${RESULT}" | jq -r '.success')"
assert_eq "pool status completed" "completed" "$(printf '%s' "${RESULT}" | jq -r '.status')"
assert_eq "t1 done" "done" "$(printf '%s' "${RESULT}" | jq -r '.tasks[] | select(.id=="t1") | .state')"
assert_eq "t2 done" "done" "$(printf '%s' "${RESULT}" | jq -r '.tasks[] | select(.id=="t2") | .state')"
assert_eq "t1 merged before t2 (dependency order preserved)" "$(printf 'one\ntwo')" "$(cat "${REPO}/b.txt")"
assert_eq "t1 merge recorded" "true" "$(printf '%s' "${RESULT}" | jq -r '.tasks[] | select(.id=="t1") | .merge != null')"
assert_eq "worktrees cleaned up" "0" "$(git -C "${REPO}" worktree list | tail -n +2 | grep -c worktrees || true)"

# 6. Capsule ledger: chain + checkpoint signature verified natively
POOL_ID=$(printf '%s' "${RESULT}" | jq -r '.poolId')
LEDGER="${HAHA_STATE_BASE}/pool/${POOL_ID}/capsules/ledger.jsonl"
assert_eq "capsule ledger exists" "true" "$([ -f "${LEDGER}" ] && echo true || echo false)"
COUNT=$(wc -l < "${LEDGER}" | tr -d ' ')
assert_eq "capsule ledger non-trivial" "true" "$([ "${COUNT}" -ge 6 ] && echo true || echo false)"
VERIFY=$(invoke_haha_pool_status "${POOL_ID}" true | jq -c '.capsuleVerification')
assert_eq "capsule chain verifies" "true" "$(printf '%s' "${VERIFY}" | jq -r '.chain_ok')"
assert_eq "capsule count matches ledger" "${COUNT}" "$(printf '%s' "${VERIFY}" | jq -r '.count')"
if command -v openssl >/dev/null 2>&1; then
    assert_eq "checkpoint signature verifies" "true" "$(printf '%s' "${VERIFY}" | jq -r '.signature.verified')"
    assert_eq "checkpoint signature algorithm" "Ed25519" "$(printf '%s' "${VERIFY}" | jq -r '.signature.alg')"
fi

# 7. Tamper detection: mutate a ledger line, chain must fail
cp "${LEDGER}" "${LEDGER}.bak"
printf '%s' "$(head -n 1 "${LEDGER}" | sed 's/executed/TAMPERED/')" > "${LEDGER}"
printf '%s\n' "$(tail -n +2 "${LEDGER}.bak")" >> "${LEDGER}"
assert_eq "tampered capsule chain rejected" "false" "$(invoke_haha_pool_status "${POOL_ID}" true | jq -r '.capsuleVerification.chain_ok')"
mv "${LEDGER}.bak" "${LEDGER}"

# 8. Merge-conflict REVISE path: two instances claim concurrently from the
# same base tip and rewrite the same line; the second sequential merge
# conflicts and the task is requeued (and fails at maxAttemptsPerTask).
REPO2=$(new_temp_repo)
echo base > "${REPO2}/shared.txt"
git -C "${REPO2}" -c user.email=test@haha -c user.name=test add shared.txt
git -C "${REPO2}" -c user.email=test@haha -c user.name=test commit -q -m "base file"
MANIFEST2=$(jq -cn \
    '{tasks:[
        {id:"c1", workCommand:"sleep 3 && echo one > shared.txt"},
        {id:"c2", workCommand:"echo two > shared.txt"}
     ]}')
OPTS2=$(jq -cn --arg manifest "${MANIFEST2}" --arg repo "${REPO2}" \
    '{manifest: $manifest, instances:[{id:"i0",harness:"anthropic/claude-code"},{id:"i1",harness:"anthropic/claude-code"}],
      repoPath: $repo, maxAttemptsPerTask: 1, poolTimeoutSeconds: 60}')
RESULT2=$(invoke_haha_pool_run "${OPTS2}")
assert_eq "conflict pool does not report success" "false" "$(printf '%s' "${RESULT2}" | jq -r '.success')"
assert_eq "exactly one conflicting task merged" "1" "$(printf '%s' "${RESULT2}" | jq '[.tasks[] | select(.state == "done")] | length')"
assert_eq "conflicting task failed with feedback" "true" "$(printf '%s' "${RESULT2}" | jq -r '[.tasks[] | select(.state == "failed")][0].feedback | contains("merge conflict")')"
assert_eq "base untouched by failed merge" "true" "$(git -C "${REPO2}" status --porcelain | grep -q . && echo false || echo true)"

# 9. Test gate: failing command reverts the merge and fails the task
REPO3=$(new_temp_repo)
MANIFEST3=$(jq -cn '{tasks:[{id:"g1", workCommand:"touch gate.txt"}], testCommand:"test ! -f gate.txt"}')
OPTS3=$(jq -cn --arg manifest "${MANIFEST3}" --arg repo "${REPO3}" \
    '{manifest: $manifest, instances:[{id:"i0",harness:"anthropic/claude-code"}],
      repoPath: $repo, maxAttemptsPerTask: 1, poolTimeoutSeconds: 60}')
RESULT3=$(invoke_haha_pool_run "${OPTS3}")
assert_eq "test gate fails the task" "failed" "$(printf '%s' "${RESULT3}" | jq -r '.tasks[] | select(.id=="g1") | .state')"
assert_eq "test gate feedback recorded" "true" "$(printf '%s' "${RESULT3}" | jq -r '.tasks[] | select(.id=="g1") | .feedback | contains("test gate failed")')"
assert_eq "test gate merge reverted" "false" "$(git -C "${REPO3}" cat-file -e HEAD:gate.txt 2>/dev/null && echo true || echo false)"

# 10. Blocked propagation: dependent of a failed task is blocked
REPO4=$(new_temp_repo)
MANIFEST4=$(jq -cn '{tasks:[
    {id:"b1", workCommand:"false"},
    {id:"b2", workCommand:"echo ok > ok.txt", dependsOn:["b1"]}
]}')
OPTS4=$(jq -cn --arg manifest "${MANIFEST4}" --arg repo "${REPO4}" \
    '{manifest: $manifest, instances:[{id:"i0",harness:"anthropic/claude-code"}],
      repoPath: $repo, maxAttemptsPerTask: 1, poolTimeoutSeconds: 60}')
RESULT4=$(invoke_haha_pool_run "${OPTS4}")
assert_eq "failing task marked failed" "failed" "$(printf '%s' "${RESULT4}" | jq -r '.tasks[] | select(.id=="b1") | .state')"
assert_eq "dependent task blocked" "blocked" "$(printf '%s' "${RESULT4}" | jq -r '.tasks[] | select(.id=="b2") | .state')"

# 11. Dirty repo guard
REPO5=$(new_temp_repo)
echo dirty > "${REPO5}/dirty.txt"
OPTS5=$(jq -cn --arg repo "${REPO5}" \
    '{manifest: {tasks:[{id:"d1", workCommand:"true"}]},
      instances:[{id:"i0",harness:"anthropic/claude-code"}], repoPath: $repo}')
RESULT5=$(invoke_haha_pool_run "${OPTS5}" || true)
assert_eq "dirty repository rejected" "true" "$(printf '%s' "${RESULT5}" | jq -r '.error | contains("dirty")')"

# 12. MCP compatibility: both pool tools are registered
TOOLS=$(printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}' \
    '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
    '{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}' \
    | bash "${REPO_ROOT}/bin/haha.sh" --stdio 2>/dev/null | tail -n 1)
assert_eq "Haha_pool_run tool registered" "true" \
    "$(printf '%s' "${TOOLS}" | jq -r '[.result.tools[] | select(.name=="Haha_pool_run")] | length == 1')"
assert_eq "Haha_pool_status tool registered" "true" \
    "$(printf '%s' "${TOOLS}" | jq -r '[.result.tools[] | select(.name=="Haha_pool_status")] | length == 1')"

echo
if [ "${FAIL}" -eq 0 ]; then
    echo "PASS: ${PASS} assertions passed (pool runner, bash)"
    exit 0
else
    echo "FAIL: ${FAIL} assertions failed, ${PASS} passed (pool runner, bash)"
    exit 1
fi
