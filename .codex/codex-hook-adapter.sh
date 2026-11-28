#!/usr/bin/env bash
# Codex hook adapter. Bridges himmel's exit-code block convention to
# Codex's JSON decision convention.
#
# himmel guardrails signal a BLOCK by exiting 2 (Claude Code's convention: exit 2
# = deny, stderr shown to the model). Codex's hook engine does NOT act on exit 2
# — it blocks a tool call ONLY when a hook prints a JSON
#   {"hookSpecificOutput":{"hookEventName":"<ev>","permissionDecision":"deny",...}}
# on stdout. A guardrail (or this adapter) that merely exits 2/non-zero is
# reported by Codex as a failed (non-blocking) hook and the tool call PROCEEDS.
# (Verified against codex-cli 0.141.0: `exit 2` -> "PreToolUse Failed", command
# runs; deny-JSON -> "PreToolUse Blocked".)
#
# CONSEQUENCE: every path that must block has to speak the deny JSON, not an exit
# code. So the adapter translates a guardrail's exit-2 block into the JSON deny,
# AND fails CLOSED (same JSON deny) on its OWN precondition errors (missing script
# name, unset CLAUDE_PROJECT_DIR, missing guardrail file) — a bare `exit 2` there
# would fail OPEN under Codex. Exception: a hook the wrapper marked --lifecycle
# (SessionStart/Stop) has no permission gate to fail closed ON, so those
# preconditions report honestly instead — see fail_precondition.
# Every other guardrail outcome passes through
# unchanged, so the guardrails stay single-sourced and keep working verbatim under
# Claude Code (which never invokes this adapter — only .codex/hooks.json does).
set -u

emit_deny() {
  local r="$1" ev="${2:-PreToolUse}"
  case "$ev" in PreToolUse|PermissionRequest) ;; *) ev="PreToolUse" ;; esac
  if command -v jq >/dev/null 2>&1; then
    jq -cn --arg ev "$ev" --arg r "$r" \
      '{hookSpecificOutput:{hookEventName:$ev,permissionDecision:"deny",permissionDecisionReason:$r}}'
  else
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"blocked fail-closed (jq unavailable to format reason)"}}\n'
  fi
  exit 0
}

emit_context() {
  local r="$1" ev="$2"
  case "$ev" in PostToolUse|SessionStart|UserPromptSubmit) ;; *) ev="PostToolUse" ;; esac
  jq -cn --arg ev "$ev" --arg r "$r" \
    '{hookSpecificOutput:{hookEventName:$ev,additionalContext:$r}}'
  exit 0
}

fail_precondition() {
  if [ "${HIMMEL_CODEX_HOOK_LIFECYCLE:-}" = "1" ]; then
    printf '%s; advisory hook did not run\n' "$1" >&2
    exit 1
  fi
  emit_deny "$1"
}

name="${1:-}"
[ -n "$name" ] || fail_precondition "codex-hook-adapter: missing script name — fail closed"
[ -n "${CLAUDE_PROJECT_DIR:-}" ] || fail_precondition "codex-hook-adapter: CLAUDE_PROJECT_DIR unset — fail closed"
proj="${CLAUDE_PROJECT_DIR//\\//}"

case "$name" in
  +*|*+|*++*|*[!A-Za-z0-9._+-]*)
    fail_precondition "codex-hook-adapter: malformed guardrail chain '$name' — fail closed" ;;
esac
scripts=()
oldifs="$IFS"; IFS='+'
for n in $name; do
  IFS="$oldifs"
  [ -f "$proj/scripts/hooks/$n" ] || fail_precondition "codex-hook-adapter: guardrail '$n' not found at $proj/scripts/hooks/$n — fail closed"
  scripts+=("$proj/scripts/hooks/$n")
  IFS='+'
done
IFS="$oldifs"
[ "${#scripts[@]}" -gt 0 ] || fail_precondition "codex-hook-adapter: guardrail chain '$name' resolved to no members — fail closed"

input="$(cat)"
nl='
'
if named="$(printf '%s' "$input" | jq -c '. + {himmel_lane: "codex"}' 2>/dev/null)" && [ -n "$named" ]; then
  input="$named"
fi

ev="$(printf '%s' "$input" | jq -r '.hook_event_name // "PreToolUse"' 2>/dev/null || echo PreToolUse)"
case "$ev" in
  SessionStart|UserPromptSubmit)
    cbody=""
    for script in "${scripts[@]}"; do
      one="$( printf '%s' "$input" | bash "$script" 2>&1 )"
      one="${one%$'\r'}"
      [ -n "$one" ] && cbody="${cbody:+$cbody$nl}$one"
    done
    [ -n "$cbody" ] && emit_context "$cbody" "$ev"
    exit 0
    ;;
  Stop|SessionEnd)
    cbody=""
    for script in "${scripts[@]}"; do
      one="$( printf '%s' "$input" | bash "$script" 2>&1 )"
      one="${one%$'\r'}"
      [ -n "$one" ] && cbody="${cbody:+$cbody$nl}$one"
    done
    [ -n "$cbody" ] && printf '%s\n' "$cbody" >&2
    exit 0
    ;;
esac

advisory=""
for script in "${scripts[@]}"; do
  captured="$( { printf '%s' "$input" | bash "$script" 2>&1; printf 'EXIT:%s' "${PIPESTATUS[1]}"; } )"
  code="${captured##*EXIT:}"
  out="${captured%EXIT:*}"
  out="${out%$'\n'}"; out="${out%$'\r'}"

  is_deny=0
  [ "$code" = "2" ] && is_deny=1
  if printf '%s' "$out" | grep -Eq '"permissionDecision"[[:space:]]*:[[:space:]]*"deny"'; then
    is_deny=1
  fi

  if [ "$is_deny" = "1" ]; then
    case "$ev" in
      PreToolUse|PermissionRequest)
        emit_deny "$out" "$ev"
        ;;
      *)
        emit_context "$out" "$ev"
        ;;
    esac
  fi

  [ -n "$out" ] && advisory="${advisory:+$advisory$nl}$out"
done

[ -n "$advisory" ] && printf '%s' "$advisory" >&2
exit 0
