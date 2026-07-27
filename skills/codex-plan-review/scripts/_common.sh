#!/usr/bin/env bash
# Shared paths, key derivation, and prompt-loading helpers for the
# codex-plan-review and codex-code-review skills. Source-only.

set -euo pipefail

SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# STATE_DIR can be overridden by the caller (e.g., codex-code-review
# exports its own state path before invoking the shared scripts).
# Default falls back to the script's own skill directory.
: "${STATE_DIR:=$SKILL_DIR/state}"
export STATE_DIR
mkdir -p "$STATE_DIR"

# The role this run is playing. Derived from the state dir, which each
# skill sets to its own directory before sourcing this file.
case "$STATE_DIR" in
    *codex-implement*)   TRIP_ROLE="implement"   ;;
    *codex-code-review*) TRIP_ROLE="code-review" ;;
    *)                   TRIP_ROLE="plan-review" ;;
esac
export TRIP_ROLE

# shellcheck source=models.sh
source "$(dirname "${BASH_SOURCE[0]}")/models.sh"

# ---------------------------------------------------------------------------
# Config: which model plays which role.
#
# trip.config.json lives at the PROJECT root, deliberately outside
# skills/ — `TRIP-upgrade` replaces skills/ wholesale, so a config kept
# in here would be silently reverted on every upgrade.
# ---------------------------------------------------------------------------
find_trip_config() {
    if [ -n "${TRIP_CONFIG-}" ]; then
        if [ ! -f "$TRIP_CONFIG" ]; then
            echo "error: TRIP_CONFIG set but not found: $TRIP_CONFIG" >&2
            return 1
        fi
        printf '%s' "$TRIP_CONFIG"
        return 0
    fi
    local dir="$PWD"
    while [ "$dir" != "/" ]; do
        if [ -f "$dir/trip.config.json" ]; then
            printf '%s' "$dir/trip.config.json"
            return 0
        fi
        dir="$(dirname "$dir")"
    done
    return 0  # no config anywhere: built-in defaults apply
}

TRIP_CONFIG_FILE="$(find_trip_config)"
if [ -n "$TRIP_CONFIG_FILE" ] && ! jq -e . "$TRIP_CONFIG_FILE" >/dev/null 2>&1; then
    echo "error: $TRIP_CONFIG_FILE is not valid JSON" >&2
    exit 1
fi
export TRIP_CONFIG_FILE

# cfg_get <jq-path> -> value, or empty when unset/absent
cfg_get() {
    [ -n "$TRIP_CONFIG_FILE" ] || return 0
    jq -r "$1 // empty" "$TRIP_CONFIG_FILE" 2>/dev/null
}

# Precedence, highest first:
#   TRIP_MODEL / CODEX_MODEL env  (per-run override)
#   trip.config.json .models.<role>
#   built-in default
_trip_selection="${TRIP_MODEL:-${CODEX_MODEL:-}}"
[ -n "$_trip_selection" ] || _trip_selection="$(cfg_get ".models.\"$TRIP_ROLE\"")"
if [ -z "$_trip_selection" ]; then
    case "$TRIP_ROLE" in
        implement) _trip_selection="luna" ;;
        *)         _trip_selection="sol"  ;;
    esac
fi

resolve_model "$_trip_selection" || exit 1

TRIP_EFFORT="${TRIP_EFFORT:-${CODEX_EFFORT:-}}"
[ -n "$TRIP_EFFORT" ] || TRIP_EFFORT="$(cfg_get ".effort.\"$TRIP_ROLE\"")"
[ -n "$TRIP_EFFORT" ] || TRIP_EFFORT="$TRIP_DEFAULT_EFFORT"

# Catch typos here. Unvalidated, a misspelt level falls through to the
# 20000-token default in agent.sh, which is invisible in the output —
# you would think you were running xhigh and quietly not be.
case "$TRIP_EFFORT" in
    low|medium|high|xhigh) ;;
    *)
        echo "error: unknown effort '$TRIP_EFFORT' for role '$TRIP_ROLE'" >&2
        echo "valid levels: low, medium, high, xhigh" >&2
        exit 1 ;;
esac

export TRIP_PROVIDER TRIP_MODEL_ID TRIP_EFFORT
# Kept for backwards compatibility with any external caller that reads
# these; the scripts themselves now use TRIP_MODEL_ID / TRIP_EFFORT.
CODEX_MODEL="$TRIP_MODEL_ID"
CODEX_EFFORT="$TRIP_EFFORT"
export CODEX_MODEL CODEX_EFFORT

# shellcheck source=agent.sh
source "$(dirname "${BASH_SOURCE[0]}")/agent.sh"

# Derive a per-target key from a path-like string. For real paths we
# resolve to absolute; for non-path targets (branch names, commit
# ranges) we sanitize in place. Replace '/' with '__'; force any other
# non-portable characters to '_'.
target_key() {
    local target="$1"
    if [ -e "$target" ]; then
        local abs
        abs="$(realpath -- "$target" 2>/dev/null || readlink -f -- "$target")"
        if [ -z "$abs" ]; then
            echo "error: cannot resolve target path: $target" >&2
            return 1
        fi
        printf '%s' "$abs" | sed 's|^/||; s|/|__|g'
    else
        printf '%s' "$target" | sed 's|^/||; s|/|__|g; s|[^A-Za-z0-9._-]|_|g'
    fi
}

# Backwards-compatible alias used by older script call sites.
plan_key() { target_key "$@"; }

thread_file() {
    printf '%s/%s.thread' "$STATE_DIR" "$(target_key "$1")"
}

review_file() {
    printf '%s/%s.review.txt' "$STATE_DIR" "$(target_key "$1")"
}

events_file() {
    printf '%s/%s.events.ndjson' "$STATE_DIR" "$(target_key "$1")"
}

# Load a prompt template from $1 and substitute {{TARGET}} and
# {{EXTRA_PROMPT}} placeholders with the values of the $TARGET and
# $EXTRA_PROMPT environment variables. Other text passes through
# verbatim — no surprise expansion of unrelated $VAR sequences.
# Writes the substituted prompt to stdout.
load_prompt() {
    local tpl="$1"
    if [ ! -f "$tpl" ]; then
        echo "error: prompt template not found: $tpl" >&2
        return 1
    fi
    awk -v target="${TARGET-}" -v extra="${EXTRA_PROMPT-}" -v notes="${IMPLEMENTER_NOTES-}" '
        {
            gsub(/\{\{TARGET\}\}/, target)
            gsub(/\{\{EXTRA_PROMPT\}\}/, extra)
            gsub(/\{\{IMPLEMENTER_NOTES\}\}/, notes)
            print
        }
    ' "$tpl"
}
