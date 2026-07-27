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
echo "Effort levels: low (4096) medium (10000) high (20000) xhigh (32000)"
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

printf '\n%-14s %-10s %-8s %-18s %s\n' ROLE ALIAS PROVIDER MODEL EFFORT
for role in implement plan-review code-review; do
    sel=""
    eff=""
    if [ -n "$CFG" ]; then
        sel="$(jq -r ".models.\"$role\" // empty" "$CFG" 2>/dev/null)"
        eff="$(jq -r ".effort.\"$role\" // empty" "$CFG" 2>/dev/null)"
    fi
    if [ -z "$sel" ]; then
        case "$role" in
            implement) sel="luna" ;;
            *)         sel="sol"  ;;
        esac
    fi
    if resolve_model "$sel" 2>/dev/null; then
        # Empty .effort means the model's default applies; flag it as such
        # so the table never implies a level the config does not set.
        if [ -n "$eff" ]; then
            case "$eff" in
                low|medium|high|xhigh) ;;
                *) eff="$eff (INVALID)" ;;
            esac
        else
            eff="$TRIP_DEFAULT_EFFORT (default)"
        fi
        printf '%-14s %-10s %-8s %-18s %s\n' \
            "$role" "$sel" "$TRIP_PROVIDER" "$TRIP_MODEL_ID" "$eff"
    else
        printf '%-14s %-10s %-8s %-18s %s\n' \
            "$role" "$sel" "?" "UNKNOWN — fix your config" "-"
    fi
done
