#!/usr/bin/env bash
# Version contract test (bash).
#
# The repository VERSION file is the single source of truth for the package
# version. Every manifest and both engines must agree with it, otherwise the
# published artifacts drift from the source tree.
#
# Usage: bash tests/decision-provider/test-version-contract.sh

set -u

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${TEST_DIR}/../.." && pwd)"

PASS=0
FAIL=0

assert_eq() {
    if [ "$2" = "$3" ]; then
        PASS=$((PASS + 1)); echo "  ok   $1"
    else
        FAIL=$((FAIL + 1)); echo "  FAIL $1: expected '$2' but got '$3'"
    fi
}

echo "== bash version contract =="

VERSION_FILE="${REPO_ROOT}/VERSION"
assert_eq "VERSION file exists" "true" "$([ -f "${VERSION_FILE}" ] && echo true || echo false)"

VERSION="$(tr -d '[:space:]' < "${VERSION_FILE}" 2>/dev/null || true)"
assert_eq "VERSION is a semantic version" "true" "$(printf '%s' "${VERSION}" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+([-.+][0-9A-Za-z.-]+)?$' && echo true || echo false)"

assert_eq "plugin.json version" "${VERSION}" "$(jq -r '.version' "${REPO_ROOT}/plugin.json")"
assert_eq "server.json version" "${VERSION}" "$(jq -r '.version' "${REPO_ROOT}/server.json")"
assert_eq "bpkg.json version" "${VERSION}" "$(jq -r '.version' "${REPO_ROOT}/bpkg.json")"
assert_eq "packaging manifest (sh) version" "${VERSION}" "$(jq -r '.version' "${REPO_ROOT}/packaging/mcpb/manifest.sh.json")"
assert_eq "packaging manifest (pwsh) version" "${VERSION}" "$(jq -r '.version' "${REPO_ROOT}/packaging/mcpb/manifest.pwsh.json")"

assert_eq "server.json package versions" "${VERSION}" "$(jq -r '[.packages[].version] | unique | join(",")' "${REPO_ROOT}/server.json")"
assert_eq "server.json release identifiers use the version" "true" "$(jq -r --arg v "${VERSION}" 'all(.packages[].identifier; contains("/v" + $v + "/"))' "${REPO_ROOT}/server.json")"

# --- Display name / title contract -------------------------------------------
# The packaging scripts regenerate server.json from scratch, so the title they
# emit must match the checked-in manifest. Otherwise the next release build
# silently reverts the title to whatever the script hardcodes.
REGISTRY_TITLE="Headless Agentic Harness Adapter"
assert_eq "server.json title" "${REGISTRY_TITLE}" "$(jq -r '.title' "${REPO_ROOT}/server.json")"
assert_eq "mcpb display name (sh)" "${REGISTRY_TITLE} (Bash)" "$(jq -r '.display_name' "${REPO_ROOT}/packaging/mcpb/manifest.sh.json")"
assert_eq "mcpb display name (pwsh)" "${REGISTRY_TITLE} (PowerShell)" "$(jq -r '.display_name' "${REPO_ROOT}/packaging/mcpb/manifest.pwsh.json")"
assert_eq "bash packaging script emits the same title" "1" \
    "$(grep -cE "\"title\":[[:space:]]*\"${REGISTRY_TITLE}\"" "${REPO_ROOT}/bin/package-mcpb.sh")"
assert_eq "powershell packaging script emits the same title" "1" \
    "$(grep -cE "title[[:space:]]*=[[:space:]]*\"${REGISTRY_TITLE}\"" "${REPO_ROOT}/bin/package-mcpb.ps1")"

# The engines must report the VERSION file value as their MCP server version.
ENGINE_VERSION=$(printf '%s\n' \
    '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}' \
    | bash "${REPO_ROOT}/bin/haha.sh" --stdio 2>/dev/null \
    | jq -r 'select(.id == 1) | .result.serverInfo.version' | head -n 1)
assert_eq "bash engine serverInfo.version" "${VERSION}" "${ENGINE_VERSION}"

echo "== passed: ${PASS}, failed: ${FAIL} =="
[ "${FAIL}" -eq 0 ]
