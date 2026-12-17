#!/usr/bin/env bash
# Path and file-hygiene contract checks:
#   * every repository path referenced by the manifests, packaging scripts and
#     installers must exist with the exact same case (Linux/ext4 safe)
#   * no tracked text file may carry a UTF-8 BOM
#   * shell scripts must use LF line endings and start with a shebang
#   * the polyglot runners must stay byte-identical
#
# Usage: bash tests/decision-provider/test-paths-contract.sh

set -u

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${TEST_DIR}/../.." && pwd)"
cd "${REPO_ROOT}" || exit 1

PASS=0
FAIL=0

assert_eq() {
    if [ "$2" = "$3" ]; then
        PASS=$((PASS + 1)); echo "  ok   $1"
    else
        FAIL=$((FAIL + 1)); echo "  FAIL $1: expected '$2' but got '$3'"
    fi
}

assert_true() {
    # assert_true <label> <condition-result 0/1>
    if [ "$2" -eq 0 ]; then
        PASS=$((PASS + 1)); echo "  ok   $1"
    else
        FAIL=$((FAIL + 1)); echo "  FAIL $1"
    fi
}

# path_exists_exact <relative-path> -> 0 when the path exists with exact case
path_exists_exact() {
    _pce_path="$1"
    _pce_path="${_pce_path#./}"
    _pce_dir="$(dirname "${_pce_path}")"
    _pce_base="$(basename "${_pce_path}")"
    if [ ! -d "${_pce_dir}" ]; then return 1; fi
    for _pce_entry in "${_pce_dir}"/* "${_pce_dir}"/.[!.]*; do
        [ -e "${_pce_entry}" ] || continue
        if [ "$(basename "${_pce_entry}")" = "${_pce_base}" ]; then return 0; fi
    done
    return 1
}

echo "== path and file hygiene contract =="

# --- 1. Canonical paths used by the runtime must exist (exact case) ----------
CANONICAL_PATHS="
bin/haha.sh
bin/haha.ps1
bin/haha-harness-adapter.sh
bin/haha-harness-adapter.ps1
bin/decision-provider.sh
bin/decision-provider.psm1
bin/mcp-sdk.sh
bin/mcp-sdk.psm1
bin/script-runner
bin/script-runner.sh
bin/script-runner.ps1
bin/script-runner.cmd
bin/package-mcpb.sh
bin/package-mcpb.ps1
skills/headless-agentic-harness-adapter/SKILL.md
skills/headless-agentic-harness-adapter/scripts/setup-haha.sh
skills/headless-agentic-harness-adapter/scripts/setup-haha.ps1
skills/headless-agentic-harness-adapter/scripts/start-http-server.sh
skills/headless-agentic-harness-adapter/scripts/start-http-server.ps1
io.github.sheldonrobinson.headless-agentic-harness-adapter/hooks/hooks.json
io.github.sheldonrobinson.headless-agentic-harness-adapter/hooks/stop-hook.sh
io.github.sheldonrobinson.headless-agentic-harness-adapter/hooks/stop-hook.ps1
io.github.sheldonrobinson.headless-agentic-harness-adapter/commands/haha-loop.md
io.github.sheldonrobinson.headless-agentic-harness-adapter/commands/cancel-haha.md
io.github.sheldonrobinson.headless-agentic-harness-adapter/commands/help.md
mcp.json
plugin.json
server.json
bpkg.json
package.sh
install.ps1
install.sh
"
for _pcp in ${CANONICAL_PATHS}; do
    if path_exists_exact "${_pcp}"; then
        PASS=$((PASS + 1)); echo "  ok   canonical path exists: ${_pcp}"
    else
        FAIL=$((FAIL + 1)); echo "  FAIL canonical path missing (case mismatch?): ${_pcp}"
    fi
done

# --- 2. Paths referenced by the JSON manifests must exist (exact case) ------
MANIFEST_PATHS=""
for _manifest in mcp.json plugin.json server.json bpkg.json packaging/mcpb/manifest.sh.json packaging/mcpb/manifest.pwsh.json packaging/mcpb/mcp.template.json; do
    [ -f "${_manifest}" ] || continue
    while IFS= read -r _mp; do
        [ -n "${_mp}" ] || continue
        MANIFEST_PATHS="${MANIFEST_PATHS} ${_mp}"
    done < <(jq -r '.. | strings' "${_manifest}" 2>/dev/null | grep -E '^(\./)?(bin|skills|io\.github\.sheldonrobinson\.[A-Za-z0-9._-]+|commands|docs|references|tests|packaging)/[A-Za-z0-9._/-]+$' || true)
done
_MP_COUNT=0
for _mp in ${MANIFEST_PATHS}; do
    _MP_COUNT=$((_MP_COUNT + 1))
    if path_exists_exact "${_mp}"; then
        PASS=$((PASS + 1)); echo "  ok   manifest path exists: ${_mp}"
    else
        FAIL=$((FAIL + 1)); echo "  FAIL manifest path missing (case mismatch?): ${_mp}"
    fi
done
assert_true "manifest path references found" "$([ "${_MP_COUNT}" -gt 0 ] && echo 0 || echo 1)"

# --- 3. Paths referenced by the packaging scripts must exist (exact case) ---
SCRIPT_PATHS=""
for _script in package.sh bin/package-mcpb.sh bin/package-mcpb.ps1 install.ps1 install.sh; do
    [ -f "${_script}" ] || continue
    while IFS= read -r _sp; do
        [ -n "${_sp}" ] || continue
        SCRIPT_PATHS="${SCRIPT_PATHS} ${_sp}"
    done < <(grep -oP '(?<![A-Za-z0-9_./-])(bin|skills|io\.github\.sheldonrobinson\.[A-Za-z0-9._-]+|commands|docs|references)/[A-Za-z0-9._/-]+' "${_script}" | sort -u)
done
_SP_COUNT=0
for _sp in ${SCRIPT_PATHS}; do
    _SP_COUNT=$((_SP_COUNT + 1))
    if path_exists_exact "${_sp}"; then
        PASS=$((PASS + 1)); echo "  ok   script path exists: ${_sp}"
    else
        FAIL=$((FAIL + 1)); echo "  FAIL script path missing (case mismatch?): ${_sp}"
    fi
done
assert_true "packaging script path references found" "$([ "${_SP_COUNT}" -gt 0 ] && echo 0 || echo 1)"

# --- 4. No tracked text file may start with a UTF-8 BOM --------------------
BOM_FILES=""
while IFS= read -r -d '' _f; do
    case "${_f}" in
        *.png|*.jpg|*.jpeg|*.gif|*.ico|*.pdf|*.zip|*.mcpb) continue ;;
    esac
    [ -f "${_f}" ] || continue
    if head -c 3 "${_f}" 2>/dev/null | od -An -tx1 | tr -d ' \n' | grep -q '^efbbbf'; then
        BOM_FILES="${BOM_FILES} ${_f}"
    fi
done < <(git ls-files -z 2>/dev/null)
assert_eq "no tracked file carries a UTF-8 BOM" "" "${BOM_FILES}"

# --- 5. Shell scripts: LF endings and a shebang ----------------------------
CRLF_FILES=""
NO_SHEBANG=""
# -U forces binary mode. Without it, MSYS/Git Bash text-mode grep translates
# CRLF away and can never observe a CR byte, which turns this check into a
# silent no-op on Windows. Binary mode is correct on both Linux and Git Bash.
while IFS= read -r -d '' _f; do
    case "${_f}" in
        *.sh) ;;
        *) continue ;;
    esac
    # package.sh is a package manifest, not an executable script.
    [ "${_f}" = "package.sh" ] && continue
    [ -f "${_f}" ] || continue
    if LC_ALL=C grep -qU $'\r' "${_f}" 2>/dev/null; then
        CRLF_FILES="${CRLF_FILES} ${_f}"
    fi
    if [ -s "${_f}" ] && [ "$(head -c 2 "${_f}")" != "#!" ]; then
        NO_SHEBANG="${NO_SHEBANG} ${_f}"
    fi
done < <(git ls-files -z 2>/dev/null)
assert_eq "no shell script uses CRLF line endings" "" "${CRLF_FILES}"
assert_eq "every shell script starts with a shebang" "" "${NO_SHEBANG}"

# The CRLF detector itself must be proven to detect CRLF, otherwise the
# assertion above could pass vacuously on any platform.
CRLF_PROBE="${TMPDIR:-/tmp}/haha-crlf-probe-$$.sh"
printf '#!/usr/bin/env bash\r\necho probe\r\n' > "${CRLF_PROBE}"
if LC_ALL=C grep -qU $'\r' "${CRLF_PROBE}" 2>/dev/null; then
    PASS=$((PASS + 1)); echo "  ok   CRLF detector recognises a CRLF file"
else
    FAIL=$((FAIL + 1)); echo "  FAIL CRLF detector does not recognise a CRLF file"
fi
rm -f "${CRLF_PROBE}"

# --- 6. Polyglot runners stay byte-identical -------------------------------
if cmp -s bin/script-runner bin/script-runner.sh; then
    PASS=$((PASS + 1)); echo "  ok   bin/script-runner matches bin/script-runner.sh"
else
    FAIL=$((FAIL + 1)); echo "  FAIL bin/script-runner differs from bin/script-runner.sh"
fi
if cmp -s bin/script-runner.ps1 bin/script-runner.sh; then
    PASS=$((PASS + 1)); echo "  ok   bin/script-runner.ps1 matches bin/script-runner.sh"
else
    FAIL=$((FAIL + 1)); echo "  FAIL bin/script-runner.ps1 differs from bin/script-runner.sh"
fi

# --- 7. No legacy names may survive in the tracked tree --------------------
# The contract test itself necessarily spells out the legacy identifiers it
# scans for, so it is excluded from its own scan.
LEGACY_HITS=""
for _legacy in "ralph-wiggum-loop" "RALPH_STATE_BASE" "RALPH_DECISION" "ra-ha" "HaHa" \
               "Haha Wiggum" "Haha Loop" "ha_ha_" \
               "ha-ha-sh" "ha-ha-pwsh" "ha-ha-powershell" "ha-ha-http" \
               "setup-Haha-loop" \
               "io.github.sheldonrobinson.haha" "skills/haha" "skills\\haha" \
               "Haha.sh.mcpb" "Haha.pwsh.mcpb"; do
    _hits="$(git grep -l -I -- "${_legacy}" -- . 2>/dev/null \
        | grep -v '^references/' \
        | grep -v 'tests/decision-provider/test-paths-contract' \
        | tr '\n' ' ')"
    [ -n "${_hits}" ] && LEGACY_HITS="${LEGACY_HITS} [${_legacy}: ${_hits}]"
done
assert_eq "no legacy identifiers outside historical references" "" "${LEGACY_HITS}"

echo "== passed: ${PASS}, failed: ${FAIL} =="
[ "${FAIL}" -eq 0 ]
