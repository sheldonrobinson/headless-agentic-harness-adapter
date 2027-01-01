#!/usr/bin/env bash
#
# Headless Agentic Harness Adapter installer (Linux / macOS / WSL / Git Bash).
#
# One-shot install without cloning:
#   curl -fsSL https://raw.githubusercontent.com/sheldonrobinson/headless-agentic-harness-adapter/main/install.sh | bash
#
# From a repository checkout:
#   ./install.sh
#
# Installs the complete plugin to $AGENTS_ROOT/headless-agentic-harness-adapter and a
# self-contained canonical Agent Skill to $AGENTS_ROOT/skills/headless-agentic-harness-adapter.
# Both receive the bin and hook runtime required by SKILL.md. Managed directories are
# mirrored, so re-running the installer updates files and removes stale content.
#
# Environment overrides:
#   HAHA_AGENTS_ROOT   base .agents directory (default: $HOME/.agents)
#   HAHA_PLUGIN_ROOT   full plugin destination (overrides the default below AGENTS_ROOT)
#   HAHA_SKILL_ROOT    full canonical skill destination (overrides the default below AGENTS_ROOT)
#   HAHA_SOURCE_ROOT   local repository to install from (skips the download)
#   HAHA_INSTALL_REF   branch or v-prefixed tag to download (default: main, e.g. v1.4.0)

set -euo pipefail

REPO_OWNER="sheldonrobinson"
REPO_NAME="headless-agentic-harness-adapter"
REF="${HAHA_INSTALL_REF:-main}"
MANIFESTS="plugin.json mcp.json server.json config.json"
ROOT_FILES="$MANIFESTS README.md LICENSE"

info() { printf '  %s\n' "$*"; }
warn() { printf '  WARNING: %s\n' "$*" >&2; }
die()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

has_manifests() {
    for _f in $MANIFESTS; do
        [ -f "$1/$_f" ] || return 1
    done
}

# --- Path safety -------------------------------------------------------------
# Destination filesystems are case-insensitive on Windows and often on macOS,
# so prefix checks compare lowercased strings.
lc() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

assert_not_fs_root() {
    _p="${1%/}"
    case "$(lc "$_p")" in
        ''|/|//|[a-z]:|[a-z]:/|[a-z]:\\)
            die "Refusing to use filesystem root as a managed destination: $1" ;;
    esac
}

path_within() {  # path_within CHILD PARENT: true when CHILD equals PARENT or is under it
    _c="${1%/}"
    _b="${2%/}"
    [ "$(lc "$_c")" = "$(lc "$_b")" ] && return 0
    case "$(lc "$_c")/" in
        "$(lc "$_b")"/*) return 0 ;;
    esac
    return 1
}

assert_no_overlap() {  # assert_no_overlap A B
    if path_within "$1" "$2" || path_within "$2" "$1"; then
        die "Source and managed destination must not overlap: $1 <-> $2"
    fi
}

# --- Resolve the source tree -------------------------------------------------
# 1) HAHA_SOURCE_ROOT, 2) the directory holding this script when it is a
# checkout, 3) a downloaded repository archive (curl | bash mode).
SCRIPT_FILE="${BASH_SOURCE[0]:-}"
SOURCE_ROOT=""
TMP_SOURCE=""

if [ -n "${HAHA_SOURCE_ROOT:-}" ]; then
    SOURCE_ROOT="${HAHA_SOURCE_ROOT%/}"
    has_manifests "$SOURCE_ROOT" || die "Required source manifests not found under: $SOURCE_ROOT"
elif [ -f "$SCRIPT_FILE" ]; then
    _script_dir="$(cd -- "$(dirname -- "$SCRIPT_FILE")" && pwd)"
    if has_manifests "$_script_dir"; then
        SOURCE_ROOT="$_script_dir"
    fi
fi

if [ -z "$SOURCE_ROOT" ]; then
    if [ -z "${HOME:-}" ] && { [ -z "${HAHA_AGENTS_ROOT:-}" ] || [ -z "${HAHA_PLUGIN_ROOT:-}" ]; }; then
        die "HOME is not set; set HAHA_AGENTS_ROOT (or HAHA_PLUGIN_ROOT and HAHA_SKILL_ROOT)"
    fi
    command -v curl >/dev/null 2>&1 || command -v wget >/dev/null 2>&1 \
        || die "curl or wget is required to download the source archive"
    command -v tar >/dev/null 2>&1 || die "tar is required to extract the source archive"

    case "$REF" in
        v[0-9]*) _archive_ref="refs/tags/$REF" ;;
        *)       _archive_ref="refs/heads/$REF" ;;
    esac
    _url="https://github.com/${REPO_OWNER}/${REPO_NAME}/archive/${_archive_ref}.tar.gz"

    TMP_SOURCE="$(mktemp -d)" || die "mktemp failed"
    trap '_rc=$?; [ -n "${TMP_SOURCE:-}" ] && rm -rf "$TMP_SOURCE"; exit $_rc' EXIT

    printf 'Downloading %s\n' "$_url"
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL "$_url" -o "$TMP_SOURCE/source.tar.gz" || die "Download failed: $_url"
    else
        wget -qO "$TMP_SOURCE/source.tar.gz" "$_url" || die "Download failed: $_url"
    fi
    tar -xzf "$TMP_SOURCE/source.tar.gz" -C "$TMP_SOURCE" || die "Extraction failed"

    SOURCE_ROOT="$(find "$TMP_SOURCE" -mindepth 1 -maxdepth 1 -type d -name "${REPO_NAME}-*" | head -n 1)"
    [ -n "$SOURCE_ROOT" ] || die "Unexpected archive layout: no ${REPO_NAME}-* directory under $TMP_SOURCE"
    has_manifests "$SOURCE_ROOT" || die "Required source manifests not found under: $SOURCE_ROOT"
fi

# --- Validate JSON manifests when jq is available ----------------------------
if command -v jq >/dev/null 2>&1; then
    for _f in $MANIFESTS; do
        jq -e . "$SOURCE_ROOT/$_f" >/dev/null 2>&1 || die "Invalid JSON in $SOURCE_ROOT/$_f"
    done
fi

# --- Destinations ------------------------------------------------------------
AGENTS_ROOT="${HAHA_AGENTS_ROOT:-${HOME:-}/.agents}"
PLUGIN_ROOT="${HAHA_PLUGIN_ROOT:-$AGENTS_ROOT/$REPO_NAME}"
SKILL_ROOT="${HAHA_SKILL_ROOT:-$AGENTS_ROOT/skills/$REPO_NAME}"

assert_not_fs_root "$PLUGIN_ROOT"
assert_not_fs_root "$SKILL_ROOT"

if path_within "$PLUGIN_ROOT" "$SKILL_ROOT" || path_within "$SKILL_ROOT" "$PLUGIN_ROOT"; then
    die "Plugin and skill destinations must be separate, non-nested directories."
fi

assert_no_overlap "$SOURCE_ROOT" "$PLUGIN_ROOT"
assert_no_overlap "$SOURCE_ROOT" "$SKILL_ROOT"

mkdir -p "$PLUGIN_ROOT"
mkdir -p "$SKILL_ROOT"

# --- Root files --------------------------------------------------------------
for _f in $ROOT_FILES; do
    [ -f "$SOURCE_ROOT/$_f" ] || die "Required source file not found: $SOURCE_ROOT/$_f"
    cp -f "$SOURCE_ROOT/$_f" "$PLUGIN_ROOT/$_f"
done

# --- Mirrored directories ----------------------------------------------------
# rm + copy mirrors the source exactly: repeated installs update files and
# remove stale content from the managed directories.
mirror_dir() {  # mirror_dir SOURCE DEST
    [ -d "$1" ] || die "Required source directory not found: $1"
    rm -rf "$2"
    mkdir -p "$2"
    cp -R "$1/." "$2/"
}

EMBEDDED_SKILL="skills/$REPO_NAME"
EXTENSION="io.github.sheldonrobinson.$REPO_NAME"

mirror_dir "$SOURCE_ROOT/bin" "$PLUGIN_ROOT/bin"
mirror_dir "$SOURCE_ROOT/$EMBEDDED_SKILL" "$PLUGIN_ROOT/$EMBEDDED_SKILL"
mirror_dir "$SOURCE_ROOT/$EMBEDDED_SKILL" "$SKILL_ROOT"
mirror_dir "$SOURCE_ROOT/$EXTENSION" "$PLUGIN_ROOT/$EXTENSION"
mirror_dir "$SOURCE_ROOT/bin" "$SKILL_ROOT/bin"
mirror_dir "$SOURCE_ROOT/$EXTENSION" "$SKILL_ROOT/$EXTENSION"

# --- Restore executable bits (git archives and FAT filesystems drop them) ----
find "$PLUGIN_ROOT" "$SKILL_ROOT" -type f \( -name '*.sh' -o -name 'script-runner' \) -exec chmod +x {} +

# --- Summary -----------------------------------------------------------------
printf '\nHeadless Agentic Harness Adapter installed.\n'
info "Plugin: $PLUGIN_ROOT"
info "Skill : $SKILL_ROOT"

if ! command -v jq >/dev/null 2>&1; then
    warn "jq was not found on PATH. Install it before running loops or MCP servers:"
    warn "  Ubuntu/Debian/WSL: sudo apt install -y jq   macOS: brew install jq"
fi

# --- Optional: worktrunk (wt) -------------------------------------------------
# The pool runner uses plain `git worktree`; wt is recommended for worktree-centric
# workflows (worktree management, LLM-assisted commits, project hooks in .config/wt.toml).
if ! command -v wt >/dev/null 2>&1; then
    warn "worktrunk (wt) was not found on PATH. Optional, but recommended for worktree-centric workflows. Install it with:"
    warn "  Linux/macOS: curl -fsSL https://github.com/max-sixty/worktrunk/releases/latest/download/worktrunk-installer.sh | sh"
    warn "  Windows PowerShell: irm https://github.com/max-sixty/worktrunk/releases/latest/download/worktrunk-installer.ps1 | iex"
fi

cat <<EOF

Next steps:
  CLI : $PLUGIN_ROOT/bin/haha.sh "Task" --profile <provider/agent/family>
  MCP : register \$PLUGIN_ROOT/bin/script-runner.sh per mcp.json in the plugin root
EOF
