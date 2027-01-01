#!/usr/bin/env bash
# HAHA Agent Memory System
# Persistent memory for agents across tasks and sessions.
# Part of Headless Agentic Harness Adapter (HAHA) v1.5.1+
# MIT License

set -euo pipefail

# --- Constants ---
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEFAULT_MEMORY_BASE="${HAHA_STATE_BASE:-${HOME}/.haha}/memory"

# --- Memory Types ---
MEMORY_TYPE_EPISODIC="episodic"      # Task-specific memories
MEMORY_TYPE_SEMANTIC="semantic"      # Facts and knowledge
MEMORY_TYPE_PROCEDURAL="procedural"  # Workflows and procedures
MEMORY_TYPE_REFLECTIVE="reflective"  # Lessons learned and insights

# --- Memory File Structure ---
# <memory_base>/<pool_id>/<task_id>/<memory_type>.jsonl
# Each line is a JSON object: {timestamp, content, metadata: {source, confidence, tags}}

# --- Helpers ---
_memory_dir() {
    local pool_id="${1:-}"
    local task_id="${2:-}"
    local memory_base="${HAHA_MEMORY_BASE:-$DEFAULT_MEMORY_BASE}"
    
    if [ -n "$pool_id" ] && [ -n "$task_id" ]; then
        echo "${memory_base}/${pool_id}/${task_id}"
    elif [ -n "$pool_id" ]; then
        echo "${memory_base}/${pool_id}"
    else
        echo "$memory_base"
    fi
}

_memory_file() {
    local pool_id="$1"
    local task_id="$2"
    local memory_type="$3"
    local memory_dir
    memory_dir=$(_memory_dir "$pool_id" "$task_id")
    echo "${memory_dir}/${memory_type}.jsonl"
}

_memory_timestamp() {
    date -u +"%Y-%m-%dT%H:%M:%SZ"
}

# --- Memory Operations ---

# Add a memory entry
# Args: $1=pool_id, $2=task_id, $3=memory_type, $4=content, $5=source (optional), $6=confidence (0-1, optional), $7=tags (comma-separated, optional)
add_memory() {
    local pool_id="$1"
    local task_id="$2"
    local memory_type="$3"
    local content="$4"
    local source="${5:-agent}"
    local confidence="${6:-0.8}"
    local tags="${7:-}"
    local memory_file
    memory_file=$(_memory_file "$pool_id" "$task_id" "$memory_type")
    
    # Ensure directory exists
    mkdir -p "$(dirname "$memory_file")"
    
    # Create memory entry
    local timestamp
    timestamp=$(_memory_timestamp)
    
    local tags_json
    if [ -n "$tags" ]; then
        tags_json=$(echo "$tags" | tr ',' '\n' | jq -R . | jq -s .)
    else
        tags_json="[]"
    fi
    
    local entry
    entry=$(jq -n \
        --arg ts "$timestamp" \
        --arg content "$content" \
        --arg source "$source" \
        --argjson confidence "$confidence" \
        --argjson tags "$tags_json" \
        '{
            timestamp: $ts,
            content: $content,
            metadata: {
                source: $source,
                confidence: $confidence,
                tags: $tags
            }
        }')
    
    # Append to memory file
    echo "$entry" >> "$memory_file"
    
    # Log
    echo "[$timestamp] Added $memory_type memory for pool=$pool_id, task=$task_id"
}

# Get all memories for a task
# Args: $1=pool_id, $2=task_id, $3=memory_type (optional, defaults to all)
get_memories() {
    local pool_id="$1"
    local task_id="$2"
    local memory_type="${3:-}"
    local memory_dir
    memory_dir=$(_memory_dir "$pool_id" "$task_id")
    
    if [ -n "$memory_type" ]; then
        local memory_file
        memory_file=$(_memory_file "$pool_id" "$task_id" "$memory_type")
        if [ -f "$memory_file" ]; then
            cat "$memory_file"
        fi
    else
        # Get all memory types
        for mt in "$MEMORY_TYPE_EPISODIC" "$MEMORY_TYPE_SEMANTIC" "$MEMORY_TYPE_PROCEDURAL" "$MEMORY_TYPE_REFLECTIVE"; do
            local memory_file
            memory_file=$(_memory_file "$pool_id" "$task_id" "$mt")
            if [ -f "$memory_file" ]; then
                echo "=== $mt ==="
                cat "$memory_file"
                echo ""
            fi
        done
    fi
}

# Search memories by content or tags
# Args: $1=pool_id, $2=task_id (optional), $3=search_query, $4=memory_type (optional)
search_memories() {
    local pool_id="$1"
    local task_id="${2:-}"
    local query="$3"
    local memory_type="${4:-}"
    local results="[]"
    
    if [ -n "$task_id" ]; then
        # Search in specific task
        local memory_dir
        memory_dir=$(_memory_dir "$pool_id" "$task_id")
        if [ -n "$memory_type" ]; then
            local memory_file
            memory_file="${memory_dir}/${memory_type}.jsonl"
            if [ -f "$memory_file" ]; then
                results=$(grep -i "$query" "$memory_file" || true)
            fi
        else
            for mt in "$MEMORY_TYPE_EPISODIC" "$MEMORY_TYPE_SEMANTIC" "$MEMORY_TYPE_PROCEDURAL" "$MEMORY_TYPE_REFLECTIVE"; do
                local memory_file
                memory_file="${memory_dir}/${mt}.jsonl"
                if [ -f "$memory_file" ]; then
                    local matches
                    matches=$(grep -i "$query" "$memory_file" || true)
                    if [ -n "$matches" ]; then
                        if [ -n "$results" ] && [ "$results" != "[]" ]; then
                            results="${results},${matches}"
                        else
                            results="$matches"
                        fi
                    fi
                fi
            done
        fi
    else
        # Search across all tasks in pool
        local pool_dir
        pool_dir=$(_memory_dir "$pool_id")
        if [ -d "$pool_dir" ]; then
            for task_dir in "$pool_dir"/*/; do
                local task_id_from_dir
                task_id_from_dir=$(basename "$task_dir")
                results="${results}$(search_memories "$pool_id" "$task_id_from_dir" "$query" "$memory_type" 2>/dev/null || echo "")"
            done
        fi
    fi
    
    echo "$results"
}

# Get memory summary for a pool
# Args: $1=pool_id
get_memory_summary() {
    local pool_id="$1"
    local pool_dir
    pool_dir=$(_memory_dir "$pool_id")
    
    if [ ! -d "$pool_dir" ]; then
        echo "No memory found for pool: $pool_id"
        return
    fi
    
    echo "Memory Summary for Pool: $pool_id"
    echo "===================================="
    
    for task_dir in "$pool_dir"/*/; do
        local task_id
        task_id=$(basename "$task_dir")
        echo ""
        echo "Task: $task_id"
        echo "----------------"
        
        for mt in "$MEMORY_TYPE_EPISODIC" "$MEMORY_TYPE_SEMANTIC" "$MEMORY_TYPE_PROCEDURAL" "$MEMORY_TYPE_REFLECTIVE"; do
            local memory_file
            memory_file="${task_dir}/${mt}.jsonl"
            if [ -f "$memory_file" ]; then
                local count
                count=$(wc -l < "$memory_file" 2>/dev/null || echo 0)
                echo "  $mt: $count entries"
            fi
        done
    done
}

# Clear memories for a task or pool
# Args: $1=pool_id, $2=task_id (optional, if empty clears all for pool)
clear_memories() {
    local pool_id="$1"
    local task_id="${2:-}"
    
    if [ -n "$task_id" ]; then
        local memory_dir
        memory_dir=$(_memory_dir "$pool_id" "$task_id")
        if [ -d "$memory_dir" ]; then
            rm -f "$memory_dir"/*.jsonl
            echo "Cleared memories for pool=$pool_id, task=$task_id"
        fi
    else
        local pool_dir
        pool_dir=$(_memory_dir "$pool_id")
        if [ -d "$pool_dir" ]; then
            rm -rf "$pool_dir"/*
            echo "Cleared all memories for pool: $pool_id"
        fi
    fi
}

# --- Hierarchical Task Decomposition ---

# Create a hierarchical task structure
# Args: $1=pool_id, $2=parent_task_id (optional), $3=task_id, $4=description, $5=dependencies (comma-separated)
add_hierarchical_task() {
    local pool_id="$1"
    local parent_task_id="${2:-}"
    local task_id="$3"
    local description="$4"
    local dependencies="${5:-}"
    local hierarchy_file
    hierarchy_file="${HAHA_STATE_BASE:-${HOME}/.haha}/pool/${pool_id}/hierarchy.json"
    
    # Ensure directory exists
    mkdir -p "$(dirname "$hierarchy_file")"
    
    # Create or update hierarchy
    local hierarchy="{}"
    if [ -f "$hierarchy_file" ]; then
        hierarchy=$(cat "$hierarchy_file")
    fi
    
    # Add task to hierarchy
    local deps_json
    if [ -n "$dependencies" ]; then
        deps_json=$(echo "$dependencies" | tr ',' '\n' | jq -R . | jq -s .)
    else
        deps_json="[]"
    fi
    
    local task_entry
    task_entry=$(jq -n \
        --arg id "$task_id" \
        --arg desc "$description" \
        --arg parent "$parent_task_id" \
        --argjson deps "$deps_json" \
        '{
            id: $id,
            description: $desc,
            parent: $parent,
            dependencies: $deps,
            children: [],
            status: "pending",
            createdAt: (now | strftime("%Y-%m-%dT%H:%M:%SZ"))
        }')
    
    # Update hierarchy
    if [ -n "$parent_task_id" ]; then
        # Add as child of parent
        hierarchy=$(echo "$hierarchy" | jq \
            --arg parent "$parent_task_id" \
            --argjson task "$task_entry" \
            '.tasks |= map(if .id == $parent then .children += [$task] else . end) | .tasks += [select(.id == $parent) | .children[0]]')
    else
        # Add as root task
        hierarchy=$(echo "$hierarchy" | jq \
            --argjson task "$task_entry" \
            '.tasks += [$task]')
    fi
    
    echo "$hierarchy" > "$hierarchy_file"
    echo "Added hierarchical task: $task_id (parent: $parent_task_id)"
}

# Get hierarchical task structure
# Args: $1=pool_id
get_hierarchy() {
    local pool_id="$1"
    local hierarchy_file
    hierarchy_file="${HAHA_STATE_BASE:-${HOME}/.haha}/pool/${pool_id}/hierarchy.json"
    
    if [ -f "$hierarchy_file" ]; then
        cat "$hierarchy_file"
    else
        echo "{\"tasks\": []}"
    fi
}

# Update task status in hierarchy
# Args: $1=pool_id, $2=task_id, $3=status
update_task_status() {
    local pool_id="$1"
    local task_id="$2"
    local status="$3"
    local hierarchy_file
    hierarchy_file="${HAHA_STATE_BASE:-${HOME}/.haha}/pool/${pool_id}/hierarchy.json"
    
    if [ ! -f "$hierarchy_file" ]; then
        echo "Hierarchy not found for pool: $pool_id"
        return 1
    fi
    
    local hierarchy
    hierarchy=$(cat "$hierarchy_file")
    
    # Update status recursively
    hierarchy=$(echo "$hierarchy" | jq \
        --arg id "$task_id" \
        --arg status "$status" \
        'walk(if type == "object" and has("id") and .id == $id then .status = $status else . end)')
    
    echo "$hierarchy" > "$hierarchy_file"
    echo "Updated status for task $task_id to: $status"
}

# Get subtasks for a parent task
# Args: $1=pool_id, $2=parent_task_id
get_subtasks() {
    local pool_id="$1"
    local parent_task_id="$2"
    local hierarchy
    hierarchy=$(get_hierarchy "$pool_id")
    
    echo "$hierarchy" | jq --arg parent "$parent_task_id" \
        '.tasks[] | select(.id == $parent) | .children // []'
}

# --- Main ---
case "${1:-}" in
    add)
        shift
        if [ $# -lt 4 ]; then
            echo "Usage: $0 add <pool_id> <task_id> <content> [source] [confidence] [tags]"
            exit 1
        fi
        add_memory "$1" "$2" "$3" "$4" "${5:-agent}" "${6:-0.8}" "${7:-}"
        ;;
    get)
        shift
        if [ $# -lt 2 ]; then
            echo "Usage: $0 get <pool_id> <task_id> [memory_type]"
            exit 1
        fi
        get_memories "$1" "$2" "${3:-}"
        ;;
    search)
        shift
        if [ $# -lt 2 ]; then
            echo "Usage: $0 search <pool_id> [task_id] <query> [memory_type]"
            exit 1
        fi
        search_memories "$1" "${2:-}" "$3" "${4:-}"
        ;;
    summary)
        shift
        if [ $# -lt 1 ]; then
            echo "Usage: $0 summary <pool_id>"
            exit 1
        fi
        get_memory_summary "$1"
        ;;
    clear)
        shift
        if [ $# -lt 1 ]; then
            echo "Usage: $0 clear <pool_id> [task_id]"
            exit 1
        fi
        clear_memories "$1" "${2:-}"
        ;;
    add-task)
        shift
        if [ $# -lt 3 ]; then
            echo "Usage: $0 add-task <pool_id> [parent_task_id] <task_id> <description> [dependencies]"
            exit 1
        fi
        add_hierarchical_task "$1" "${2:-}" "$3" "$4" "${5:-}"
        ;;
    get-hierarchy)
        shift
        if [ $# -lt 1 ]; then
            echo "Usage: $0 get-hierarchy <pool_id>"
            exit 1
        fi
        get_hierarchy "$1"
        ;;
    update-status)
        shift
        if [ $# -lt 3 ]; then
            echo "Usage: $0 update-status <pool_id> <task_id> <status>"
            exit 1
        fi
        update_task_status "$1" "$2" "$3"
        ;;
    get-subtasks)
        shift
        if [ $# -lt 2 ]; then
            echo "Usage: $0 get-subtasks <pool_id> <parent_task_id>"
            exit 1
        fi
        get_subtasks "$1" "$2"
        ;;
    *)
        echo "Usage: $0 {add|get|search|summary|clear|add-task|get-hierarchy|update-status|get-subtasks}"
        exit 1
        ;;
esac
