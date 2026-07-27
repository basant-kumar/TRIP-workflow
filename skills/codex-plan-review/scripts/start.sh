#!/usr/bin/env bash
# Turn 1: start a fresh Codex review session for <target>, capture
# the thread_id from the JSON event stream, and write the final review
# to the per-target review file.
#
# Usage: start.sh --prompt-file <tpl> <target> [extra prompt text...]
# Exits 0 on success, 1 on Codex / thread_id capture failure,
# 2 on an existing thread (use reset.sh first).

set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=_common.sh
source "$SCRIPT_DIR/_common.sh"

PROMPT_FILE=""
while [ $# -gt 0 ]; do
    case "$1" in
        --prompt-file)
            PROMPT_FILE="$2"; shift 2 ;;
        --prompt-file=*)
            PROMPT_FILE="${1#*=}"; shift ;;
        --) shift; break ;;
        -*)
            echo "error: unknown flag: $1" >&2; exit 64 ;;
        *) break ;;
    esac
done

if [ -z "$PROMPT_FILE" ] || [ $# -lt 1 ]; then
    echo "usage: start.sh --prompt-file <tpl> <target> [extra prompt text...]" >&2
    exit 64
fi

TARGET="$1"; shift
EXTRA_PROMPT="${*:-}"
export TARGET EXTRA_PROMPT

THREAD_FILE="$(thread_file "$TARGET")"
REVIEW_FILE="$(review_file "$TARGET")"
EVENTS_FILE="$(events_file "$TARGET")"

if [ -f "$THREAD_FILE" ]; then
    echo "error: review session already exists for $TARGET" >&2
    echo "       thread id: $(cat "$THREAD_FILE")" >&2
    echo "       run resume.sh to continue, or reset.sh to start fresh." >&2
    exit 2
fi

PROMPT="$(load_prompt "$PROMPT_FILE")"

# Run the configured agent non-interactively under a read-only sandbox:
# the reviewer only inspects files, never modifies them.
SESSION_REF="$(agent_start "$PROMPT" "$REVIEW_FILE" "$EVENTS_FILE")" || {
    rc=$?
    echo "error: $(agent_explain_rc "$rc") [provider=$TRIP_PROVIDER]" >&2
    echo "stderr tail:" >&2
    tail -20 "$EVENTS_FILE.stderr" >&2 2>/dev/null || true
    echo "first 20 events:" >&2
    head -20 "$EVENTS_FILE" >&2 2>/dev/null || true
    exit 1
}

printf '%s\n' "$SESSION_REF" > "$THREAD_FILE"
echo "started review session for $TARGET"
echo "  session:      $SESSION_REF"
echo "  model/effort: $TRIP_MODEL_ID / $TRIP_EFFORT ($TRIP_PROVIDER)"
echo "  review file: $REVIEW_FILE"
echo "---"
cat "$REVIEW_FILE"
