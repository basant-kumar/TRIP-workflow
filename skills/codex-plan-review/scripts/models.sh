#!/usr/bin/env bash
# Predefined model registry for the TRIP skills. Source-only; sourced by
# _common.sh. Maps a short alias to the CLI that runs it, the full model
# id, and a sensible default reasoning effort.
#
# `provider` is the load-bearing column: it decides whether a turn is run
# by `codex exec` or by `claude -p`. That is what lets you swap Codex for
# Claude when the Codex limit hits without touching any other script.

# alias|provider|model-id|default-effort
TRIP_MODELS="\
sol|codex|gpt-5.6-sol|xhigh
terra|codex|gpt-5.6-terra|xhigh
luna|codex|gpt-5.6-luna|xhigh
opus-5|claude|claude-opus-5|high
opus-4.8|claude|claude-opus-4-8|high
fable-5|claude|claude-fable-5|high
sonnet-5|claude|claude-sonnet-5|medium"

# Print the registry as an aligned table (used by error messages and
# `list-models.sh`).
trip_models_list() {
    printf '%s\n' "$TRIP_MODELS" |
        awk -F'|' 'NF{printf "  %-10s  %-7s  %-18s  %s\n", $1, $2, $3, $4}'
}

# resolve_model <alias-or-model-id>
# On success sets TRIP_PROVIDER, TRIP_MODEL_ID, TRIP_DEFAULT_EFFORT.
resolve_model() {
    local want="$1" row
    row="$(printf '%s\n' "$TRIP_MODELS" | awk -F'|' -v w="$want" '$1==w{print;exit}')"

    if [ -n "$row" ]; then
        local _alias
        IFS='|' read -r _alias TRIP_PROVIDER TRIP_MODEL_ID TRIP_DEFAULT_EFFORT \
            <<<"$row"
        return 0
    fi

    # Escape hatch: an unlisted raw model id. Infer the provider from the
    # id shape so a newly released model works immediately, without
    # waiting for a registry update here.
    case "$want" in
        claude-*)
            TRIP_PROVIDER=claude; TRIP_MODEL_ID="$want"; TRIP_DEFAULT_EFFORT=high ;;
        gpt-*|o[0-9]*)
            TRIP_PROVIDER=codex;  TRIP_MODEL_ID="$want"; TRIP_DEFAULT_EFFORT=xhigh ;;
        *)
            echo "error: unknown model '$want'" >&2
            echo "" >&2
            echo "known aliases:" >&2
            trip_models_list >&2
            echo "" >&2
            echo "or pass a full model id starting with 'claude-' or 'gpt-'." >&2
            return 1 ;;
    esac
}
