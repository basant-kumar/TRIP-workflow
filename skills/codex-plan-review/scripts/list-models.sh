#!/usr/bin/env bash
# Print the selectable models and the currently-resolved choice per role.
# Usage: bash .claude/skills/codex-plan-review/scripts/list-models.sh

set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=models.sh
source "$SCRIPT_DIR/models.sh"

echo "Predefined models (alias / provider / model-id / default effort):"
trip_models_list
echo ""

CFG=""
dir="$PWD"
while [ "$dir" != "/" ]; do
    if [ -f "$dir/trip.config.json" ]; then CFG="$dir/trip.config.json"; break; fi
    dir="$(dirname "$dir")"
done

if [ -n "$CFG" ]; then
    echo "Config: $CFG"
else
    echo "Config: (none found — built-in defaults in use)"
fi

printf '\n%-14s %-10s %-8s %s\n' ROLE ALIAS PROVIDER MODEL
for role in implement plan-review code-review; do
    sel=""
    [ -n "$CFG" ] && sel="$(jq -r ".models.\"$role\" // empty" "$CFG" 2>/dev/null)"
    if [ -z "$sel" ]; then
        case "$role" in
            implement) sel="luna" ;;
            *)         sel="sol"  ;;
        esac
    fi
    if resolve_model "$sel" 2>/dev/null; then
        printf '%-14s %-10s %-8s %s\n' "$role" "$sel" "$TRIP_PROVIDER" "$TRIP_MODEL_ID"
    else
        printf '%-14s %-10s %-8s %s\n' "$role" "$sel" "?" "UNKNOWN — fix your config"
    fi
done
