#!/usr/bin/env bash
# Provider dispatch: run one agent turn with either `codex exec` or
# `claude -p`, behind a single interface. Source-only; sourced by
# _common.sh after models.sh has set TRIP_PROVIDER/TRIP_MODEL_ID.
#
# The two CLIs disagree on four things, all reconciled here:
#
#   1. final message   codex: `-o <file>`      claude: `.result` in JSON
#   2. session id      codex: thread.started   claude: `.session_id`
#                             event in JSONL          in the JSON result
#   3. resume          codex: `codex exec resume <id>`
#                      claude: `claude -p --resume <id>`
#   4. sandbox         codex: OS-enforced `--sandbox <mode>`, and resume
#                             inherits it from the original session
#                      claude: no OS sandbox; nearest equivalent is tool
#                             denial, and it must be re-passed every turn
#
# Because of (3), the thread state file stores "<provider>:<id>" rather
# than a bare id, so a resume always routes back to the CLI that owns the
# session. A bare id (no colon) is read as codex for backwards compat
# with sessions started before this fork.

# Sandbox posture for the current role. Implementation edits the tree;
# both review flows only inspect it.
trip_sandbox() {
    case "${TRIP_ROLE-}" in
        implement) printf 'workspace-write' ;;
        *)         printf 'read-only' ;;
    esac
}

# Claude has no reasoning-effort flag; the closest lever is the thinking
# budget, so map effort onto it.
_trip_thinking_budget() {
    case "$1" in
        low)    printf '4096'  ;;
        medium) printf '10000' ;;
        high)   printf '20000' ;;
        xhigh)  printf '32000' ;;
        *)      printf '20000' ;;
    esac
}

# ---------------------------------------------------------------------------
# codex
# ---------------------------------------------------------------------------

_codex_start() {
    local prompt="$1" out="$2" events="$3"
    codex exec \
        --json \
        --skip-git-repo-check \
        --sandbox "$(trip_sandbox)" \
        --color never \
        -c model="$TRIP_MODEL_ID" \
        -c model_reasoning_effort="$TRIP_EFFORT" \
        -o "$out" \
        "$prompt" \
        </dev/null >"$events" 2>"$events.stderr" || return $?

    local id
    id="$(jq -r 'select(.type == "thread.started") | .thread_id' \
            "$events" 2>/dev/null | head -1)"
    [ -n "$id" ] && [ "$id" != "null" ] || return 3
    printf 'codex:%s' "$id"
}

_codex_resume() {
    local id="$1" prompt="$2" out="$3" events="$4"
    # `codex exec resume` inherits the sandbox from the original session
    # and rejects --sandbox/--color.
    codex exec resume "$id" \
        --skip-git-repo-check \
        --json \
        -c model="$TRIP_MODEL_ID" \
        -c model_reasoning_effort="$TRIP_EFFORT" \
        -o "$out" \
        "$prompt" \
        </dev/null >"$events" 2>"$events.stderr" || return $?
    printf 'codex:%s' "$id"
}

# ---------------------------------------------------------------------------
# claude
# ---------------------------------------------------------------------------

# Tool posture matching the requested sandbox. NOTE: unlike codex's
# read-only sandbox this is *not* OS-enforced — it denies the mutating
# tools, but a review prompt that shells out could still write. Reviews
# are run against a prompt that only inspects, so this is a deliberate,
# documented gap rather than an equivalence claim.
_claude_perm_args() {
    if [ "$(trip_sandbox)" = "workspace-write" ]; then
        printf '%s\n' --permission-mode acceptEdits
    else
        printf '%s\n' --permission-mode dontAsk \
            --disallowedTools Write Edit NotebookEdit
    fi
}

# Shared tail: pull the final message and session id out of the single
# JSON object claude prints under --output-format json.
_claude_finish() {
    local out="$1" events="$2"
    local id
    if ! jq -e . "$events" >/dev/null 2>&1; then
        return 4
    fi
    # claude can exit 0 while reporting a failed turn (auth expired, max turns,
    # API error). Never let that error text land in the review/plan file as if
    # it were real model output.
    if [ "$(jq -r '.is_error // false' "$events")" = "true" ]; then
        jq -r '.result // empty' "$events" >&2
        return 5
    fi
    jq -r '.result // empty' "$events" >"$out"
    id="$(jq -r '.session_id // empty' "$events")"
    [ -n "$id" ] || return 3
    printf 'claude:%s' "$id"
}

_claude_start() {
    local prompt="$1" out="$2" events="$3"
    local -a perm=()
    while IFS= read -r arg; do perm+=("$arg"); done < <(_claude_perm_args)

    MAX_THINKING_TOKENS="$(_trip_thinking_budget "$TRIP_EFFORT")" \
    claude -p "$prompt" \
        --model "$TRIP_MODEL_ID" \
        --output-format json \
        "${perm[@]}" \
        </dev/null >"$events" 2>"$events.stderr" || return $?

    _claude_finish "$out" "$events"
}

_claude_resume() {
    local id="$1" prompt="$2" out="$3" events="$4"
    local -a perm=()
    # Claude does not inherit the sandbox across turns, so re-pass it.
    while IFS= read -r arg; do perm+=("$arg"); done < <(_claude_perm_args)

    MAX_THINKING_TOKENS="$(_trip_thinking_budget "$TRIP_EFFORT")" \
    claude -p "$prompt" \
        --resume "$id" \
        --model "$TRIP_MODEL_ID" \
        --output-format json \
        "${perm[@]}" \
        </dev/null >"$events" 2>"$events.stderr" || return $?

    _claude_finish "$out" "$events"
}

# ---------------------------------------------------------------------------
# public interface
# ---------------------------------------------------------------------------

# agent_start <prompt> <out-file> <events-file>
# Prints "<provider>:<session-id>" on success.
agent_start() {
    case "$TRIP_PROVIDER" in
        codex)  _codex_start  "$@" ;;
        claude) _claude_start "$@" ;;
        *) echo "error: unknown provider: $TRIP_PROVIDER" >&2; return 1 ;;
    esac
}

# agent_resume <provider:id> <prompt> <out-file> <events-file>
agent_resume() {
    local ref="$1"; shift
    local provider id
    case "$ref" in
        codex:*)  provider=codex;  id="${ref#codex:}"  ;;
        claude:*) provider=claude; id="${ref#claude:}" ;;
        *)        provider=codex;  id="$ref"           ;;  # pre-fork state
    esac

    # A session belongs to the CLI that created it; the configured model
    # cannot move it. Warn loudly instead of silently starting over.
    if [ "$provider" != "$TRIP_PROVIDER" ]; then
        echo "warning: session was started with '$provider' but config now" >&2
        echo "         selects '$TRIP_PROVIDER'. Resuming on '$provider' to" >&2
        echo "         keep the thread; run reset.sh to switch providers." >&2
    fi

    case "$provider" in
        codex)  _codex_resume  "$id" "$@" ;;
        claude) _claude_resume "$id" "$@" ;;
    esac
}

# Human-readable failure for the rc values agent_* return.
agent_explain_rc() {
    case "$1" in
        3) echo "could not capture a session id from the agent output" ;;
        4) echo "agent output was not valid JSON" ;;
        5) echo "agent reported a failed turn (see stderr above)" ;;
        *) echo "agent invocation failed (rc=$1)" ;;
    esac
}
