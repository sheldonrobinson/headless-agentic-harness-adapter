#!/usr/bin/env sh
# Headless Agentic Harness Adapter Stop Hook (Agent-Harness Agnostic & POSIX sh compliant)
# Prevents session exit when a Headless Agentic Harness Adapter is active and completion criteria are not yet met.
# Supports:
#   1. In-session state file (.agents/haha-loop.local.md) with <promise>...</promise>
#   2. Multi-model MCP session state (.haha/<session>/state.json or ${PLUGIN_DATA}/state/<session>/state.json)
#   3. Any agent harness hook payload (inline message/output/response/content fields, transcript_path JSON/JSONL, or plain text stdin)

set -eu

# Ensure jq is in PATH using POSIX parameter expansion (${PATH#*dir})
if ! command -v jq >/dev/null 2>&1; then
  for _d in /opt/homebrew/bin /usr/local/bin "${HOME:-}/.local/bin"; do
    if [ -n "${_d}" ] && [ -d "${_d}" ] && [ "${PATH#*${_d}}" = "${PATH}" ]; then
      PATH="${_d}:${PATH}"
    fi
  done
  export PATH
fi

HOOK_INPUT="$(cat || true)"

HAHA_STATE_FILE="${HAHA_LOCAL_STATE_FILE:-.agents/haha-loop.local.md}"

# Resolve the MCP session state base. The engine persists session state under
# HAHA_STATE_BASE (default: ${PLUGIN_DATA}/state, otherwise <workspace>/.haha),
# so every plausible location is probed and the first existing one wins.
HAHA_STATE_BASES=""
for _hsb_base in \
    "${HAHA_STATE_BASE:-}" \
    "${PLUGIN_DATA:+${PLUGIN_DATA}/state}" \
    "${WORKSPACE:+${WORKSPACE}/.haha}" \
    "$(pwd)/.haha"
do
    [ -n "${_hsb_base}" ] || continue
    [ -d "${_hsb_base}" ] || continue
    case " ${HAHA_STATE_BASES} " in
        *" ${_hsb_base} "*) continue ;;
    esac
    HAHA_STATE_BASES="${HAHA_STATE_BASES} ${_hsb_base}"
done
unset _hsb_base

is_non_neg_int() {
  case "${1:-}" in
    ''|*[!0-9]*) return 1 ;;
    *) return 0 ;;
  esac
}

extract_last_assistant_text() {
  hook_payload="${1:-}"
  if [ -z "${hook_payload}" ]; then
    if [ -n "${HAHA_LAST_OUTPUT:-}" ]; then
      printf '%s' "${HAHA_LAST_OUTPUT}"
    fi
    return 0
  fi

  # 1. Try direct JSON fields common across agent harnesses
  direct_text=$(printf '%s' "${hook_payload}" | jq -r '
    if type == "object" then
      (.last_assistant_message // .assistant_message // .output // .response // .text // .content // .message.content // .message // empty)
      | if type == "array" then
          map(if type == "object" then (.text // .content // empty) elif type == "string" then . else empty end) | join("\n")
        elif type == "object" then
          (.text // .content // empty)
        elif type == "string" then
          .
        else
          empty
        end
    elif type == "string" then
      .
    else
      empty
    end
  ' 2>/dev/null || true)

  if [ -n "${direct_text}" ]; then
    printf '%s' "${direct_text}"
    return 0
  fi

  # 2. Check transcript file path if provided by the harness
  transcript_path=$(printf '%s' "${hook_payload}" | jq -r '
    if type == "object" then
      (.transcript_path // .transcriptPath // .session_log // .log_path // empty)
    else
      empty
    end
  ' 2>/dev/null || true)

  if [ -n "${transcript_path}" ] && [ -f "${transcript_path}" ]; then
    last_line=$(grep -E '"role"[[:space:]]*:[[:space:]]*"assistant"' "${transcript_path}" 2>/dev/null | tail -n 1 || true)
    if [ -n "${last_line}" ]; then
      printf '%s' "${last_line}" | jq -r '
        (.message.content // .content // .text // empty)
        | if type == "array" then
            map(select(.type == "text" or .text != null) | (.text // .content // empty)) | join("\n")
          elif type == "string" then
            .
          else
            ""
          end
      ' 2>/dev/null || true
      return 0
    fi
    cat "${transcript_path}" 2>/dev/null || true
    return 0
  fi

  # 3. Fallback: treat raw stdin as plain text assistant output
  printf '%s' "${hook_payload}"
}

# 1. Check in-session markdown state file (.agents/haha-loop.local.md)
if [ -f "$HAHA_STATE_FILE" ]; then
  FRONTMATTER=$(sed -n '/^---$/,/^---$/{ /^---$/d; p; }' "$HAHA_STATE_FILE")
  ITERATION=$(printf '%s\n' "$FRONTMATTER" | grep '^iteration:' | sed 's/iteration: *//' | tr -d '\r')
  MAX_ITERATIONS=$(printf '%s\n' "$FRONTMATTER" | grep '^max_iterations:' | sed 's/max_iterations: *//' | tr -d '\r')
  COMPLETION_PROMISE=$(printf '%s\n' "$FRONTMATTER" | grep '^completion_promise:' | sed 's/completion_promise: *//' | sed 's/^"\(.*\)"$/\1/' | tr -d '\r')

  if ! is_non_neg_int "$ITERATION" || ! is_non_neg_int "$MAX_ITERATIONS"; then
    echo "Headless Agentic Harness Adapter: corrupted state file ($HAHA_STATE_FILE); stopping loop." >&2
    rm -f "$HAHA_STATE_FILE"
    exit 0
  fi

  if [ "$MAX_ITERATIONS" -gt 0 ] && [ "$ITERATION" -ge "$MAX_ITERATIONS" ]; then
    rm -f "$HAHA_STATE_FILE"
    exit 0
  fi

  LAST_OUTPUT="$(extract_last_assistant_text "$HOOK_INPUT")"

  if [ -n "$COMPLETION_PROMISE" ] && [ "$COMPLETION_PROMISE" != "null" ] && [ -n "$LAST_OUTPUT" ]; then
    PROMISE_TAG="<promise>${COMPLETION_PROMISE}</promise>"
    if [ "${LAST_OUTPUT#*${PROMISE_TAG}}" != "${LAST_OUTPUT}" ]; then
      rm -f "$HAHA_STATE_FILE"
      exit 0
    fi
  fi

  NEXT_ITERATION=$((ITERATION + 1))
  PROMPT_TEXT=$(awk '/^---$/{i++; next} i>=2' "$HAHA_STATE_FILE" | sed '/./,$!d')
  if [ -z "$PROMPT_TEXT" ]; then
    rm -f "$HAHA_STATE_FILE"
    exit 0
  fi

  TEMP_FILE="${HAHA_STATE_FILE}.tmp.$$"
  sed "s/^iteration: .*/iteration: $NEXT_ITERATION/" "$HAHA_STATE_FILE" > "$TEMP_FILE"
  mv "$TEMP_FILE" "$HAHA_STATE_FILE"

  if [ -n "$COMPLETION_PROMISE" ] && [ "$COMPLETION_PROMISE" != "null" ]; then
    SYSTEM_MSG="Haha iteration $NEXT_ITERATION | To complete: output <promise>$COMPLETION_PROMISE</promise> (ONLY when all acceptance criteria and tests pass)"
  else
    SYSTEM_MSG="Haha iteration $NEXT_ITERATION | No completion promise set"
  fi

  jq -n \
    --arg prompt "$PROMPT_TEXT" \
    --arg msg "$SYSTEM_MSG" \
    '{
      "decision": "block",
      "reason": $prompt,
      "systemMessage": $msg
    }'
  exit 0
fi

# 2. Check active MCP Worker/Reviewer loop state if present
for HAHA_MCP_STATE_BASE in ${HAHA_STATE_BASES}; do
  [ -d "$HAHA_MCP_STATE_BASE" ] || continue
  for state_json in "$HAHA_MCP_STATE_BASE"/*/state.json; do
    [ -f "$state_json" ] || continue
    STATUS=$(jq -r '.status // "idle"' "$state_json" 2>/dev/null || echo "idle")
    PHASE=$(jq -r '.current_phase // "idle"' "$state_json" 2>/dev/null || echo "idle")
    ITER=$(jq -r '.iteration // 0' "$state_json" 2>/dev/null || echo "0")
    MAX_ITER=$(jq -r '.max_iterations // 5' "$state_json" 2>/dev/null || echo "5")
    SESSION_ID=$(jq -r '.session_id // "default"' "$state_json" 2>/dev/null || echo "default")

    if [ "$STATUS" = "in_progress" ] || [ "$STATUS" = "revising" ]; then
      if [ "$ITER" -lt "$MAX_ITER" ]; then
        TASK_DESC=$(jq -r '.task_description // ""' "$state_json" 2>/dev/null || echo "")
        FEEDBACK=$(jq -r '.review_feedback // ""' "$state_json" 2>/dev/null || echo "")
        REASON="Headless Agentic Harness Adapter MCP session '$SESSION_ID' is still active (phase: $PHASE, status: $STATUS, iteration: $ITER/$MAX_ITER). Task: $TASK_DESC"
        if [ -n "$FEEDBACK" ]; then
          REASON="${REASON} | Latest Reviewer Feedback: ${FEEDBACK}"
        fi
        SYSTEM_MSG="Haha MCP Loop ($SESSION_ID) iteration $ITER/$MAX_ITER [$PHASE] - Complete review with SHIP to finish."
        jq -n \
          --arg prompt "$REASON" \
          --arg msg "$SYSTEM_MSG" \
          '{
            "decision": "block",
            "reason": $prompt,
            "systemMessage": $msg
          }'
        exit 0
      fi
    fi
  done
done

exit 0

