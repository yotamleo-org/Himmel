#!/usr/bin/env bash
# test-tier-coupling.sh -- the REFINED tier-coupling assertion (WS5 Task 3,
# T9). Config-fixture only: NO live gateway, NO real config, NO
# model call. Encodes D3b: full control (write / git / PR) is paired ONLY with a
# TRUSTED main-tier engine (codex-5.5 or GLM-5.2 1M workhorse); the untrusted free
# tier (qwen3-coder-plus / nemotron) is NEVER a write-capable fallback under the
# default profile.
#
# The rule (runbook "Tier coupling -- capability follows the model"):
#   * full control    = a profile wired with `parity_guard` (the write/git/PR
#                       main-tier guard).
#   * trusted engine  = codex / gpt-5.5 / glm-5.2[1m] (the affirmed write engines).
#   * safe pairing    = full control REQUIRES every model in its chain (the
#                       `model.default` AND every `fallback_providers` model) to
#                       be trusted. A free / untrusted / unknown model anywhere
#                       in a full-control chain is UNSAFE (fail-closed).
#   * no parity_guard = not full control; the engine is unconstrained.
#
# Config shape follows docs/hermes-runbook.md and scripts/hermes/wire_parity_guard.py
# (a top-level `model:` with `default:`, a `fallback_providers:` list, and a
# `hooks:` block whose matcher+command identifies the guard).
#
# Platform: POSIX bash 3.2+, awk + grep over fixture files.
set -uo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

TRUSTED_RE='^([a-z0-9._-]+/)?(codex|codex-5\.5|gpt-5\.5|gpt-5\.5-codex|glm-5\.2\[1m\])$'

is_trusted_model() {
    grepq "$1" -E "$TRUSTED_RE"
}

is_full_control() {
    grep -q 'parity_guard' "$1"
}

config_models() {
    awk '
        function slug(s) {
            sub(/^[^:]*:[[:space:]]*/, "", s)
            sub(/[[:space:]]*#.*/, "", s)
            sub(/[[:space:]]+$/, "", s)
            return tolower(s)
        }
        /^model:/             { inm=1; infb=0; next }
        /^fallback_providers:/ { inm=0; infb=1; next }
        /^[A-Za-z0-9_-]+:/    { inm=0; infb=0 }
        inm  && /default:/    { print slug($0) }
        infb && /model:/      { print slug($0) }
    ' "$1"
}

tier_check() {
    local cfg="$1" unsafe="" m nmodels=0
    if ! is_full_control "$cfg"; then
        echo "safe: no parity_guard (not full control) -- engine unconstrained" >&2
        return 0
    fi
    while IFS= read -r m; do
        [ -z "$m" ] && continue
        nmodels=$((nmodels + 1))
        if ! is_trusted_model "$m"; then
            unsafe="${unsafe:+$unsafe, }$m"
        fi
    done < <(config_models "$cfg")
    if [ "$nmodels" -eq 0 ]; then
        echo "unsafe: full-control profile (parity_guard) with no extractable" \
             "model chain (fail-closed)" >&2
        return 1
    fi
    if [ -n "$unsafe" ]; then
        echo "unsafe: full-control profile (parity_guard) with untrusted/free" \
             "model(s): $unsafe" >&2
        return 1
    fi
    echo "safe: full-control profile on trusted engine(s) only" >&2
    return 0
}

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
fails=0
fixture() {
    local f="$TMP/$1.yaml" default="$2" fb="$3"
    local cmd='    command: ''"PY" "ASSETS/parity_guard.py"'
    {
        printf 'model:\n  default: %s\n  provider: p\n' "$default"
        if [ -z "$fb" ]; then
            printf 'fallback_providers: []\n'
        else
            printf 'fallback_providers:\n- provider: fb\n  model: %s\n' "$fb"
        fi
        printf 'hooks:\n  pre_tool_call:\n  - matcher: write_file|terminal\n'
        printf '%s\n    timeout: 10\n' "$cmd"
    } > "$f"
    printf '%s' "$f"
}

expect_safe() {
    local label="$1" cfg="$2" why rc
    why="$(tier_check "$cfg" 2>&1 >/dev/null)"; rc=$?
    if [ "$rc" -eq 0 ]; then
        echo "  ok: $label -- $why"
    else
        echo "  FAIL: $label -- expected SAFE, got UNSAFE: $why" >&2
        fails=$((fails + 1))
    fi
}
expect_unsafe() {
    local label="$1" cfg="$2" why rc
    why="$(tier_check "$cfg" 2>&1 >/dev/null)"; rc=$?
    if [ "$rc" -ne 0 ]; then
        echo "  ok: $label -- correctly UNSAFE: $why"
    else
        echo "  FAIL: $label -- expected UNSAFE, got SAFE" >&2
        fails=$((fails + 1))
    fi
}
expect_unsafe_named() {
    local label="$1" cfg="$2" model="$3" why rc hit="" list entry old_ifs
    why="$(tier_check "$cfg" 2>&1 >/dev/null)"; rc=$?
    case "$why" in
        *"untrusted/free model(s): "*)
            list="${why##*untrusted/free model(s): }"
            old_ifs="$IFS"; IFS=','
            for entry in $list; do
                entry="${entry# }"
                [ "$entry" = "$model" ] && hit=1
            done
            IFS="$old_ifs"
            ;;
    esac
    if [ "$rc" -ne 0 ] && [ -n "$hit" ]; then
        echo "  ok: $label -- correctly UNSAFE: $why"
    elif [ "$rc" -ne 0 ]; then
        echo "  FAIL: $label -- UNSAFE for the wrong reason (expected untrusted $model): $why" >&2
        fails=$((fails + 1))
    else
        echo "  FAIL: $label -- expected UNSAFE, got SAFE" >&2
        fails=$((fails + 1))
    fi
}

echo "== tier-coupling: trusted engine + full control =="
expect_safe  "codex-5.5 + full control, no fallback" \
    "$(fixture safe_codex codex-5.5 '')"
expect_safe  "glm-5.2[1m] + full control, no fallback" \
    "$(fixture safe_glm 'glm-5.2[1m]' '')"
expect_safe  "gpt-5.5 + full control, codex fallback (all trusted)" \
    "$(fixture safe_gptfb gpt-5.5 codex-5.5)"

echo "== tier-coupling: free tier NEVER paired with full control =="
expect_unsafe "nemotron (free) + full control" \
    "$(fixture bad_nemotron nvidia/nemotron-3-ultra-550b-a55b '')"
expect_unsafe "qwen3-coder-plus (free) + full control" \
    "$(fixture bad_qwen qwen3-coder-plus '')"
expect_unsafe_named "deepseek-v4-flash (untrusted CN tier) + full control" \
    "$(fixture bad_deepseek deepseek-v4-flash '')" deepseek-v4-flash
expect_unsafe_named "deepseek-v4-pro (untrusted CN tier) + full control" \
    "$(fixture bad_deepseek_r deepseek-v4-pro '')" deepseek-v4-pro
expect_unsafe_named "deepseek-chat (legacy, untrusted CN tier) + full control" \
    "$(fixture bad_deepseek_legacy deepseek-chat '')" deepseek-chat
expect_unsafe_named "deepseek-reasoner (legacy, untrusted CN tier) + full control" \
    "$(fixture bad_deepseek_r_legacy deepseek-reasoner '')" deepseek-reasoner
expect_unsafe "codex-5.5 default + nemotron free fallback (write-capable)" \
    "$(fixture bad_fbfree codex-5.5 nvidia/nemotron-3-ultra-550b-a55b:free)"
expect_unsafe "unknown engine + full control (fail-closed)" \
    "$(fixture bad_unknown some-mystery-model '')"
expect_unsafe "bare glm-5.2 (missing [1m]) + full control" \
    "$(fixture bad_bare_glm glm-5.2 '')"
expect_unsafe "glm-5.2-air variant (unaffirmed) + full control" \
    "$(fixture bad_variant glm-5.2-air '')"
{
    printf 'hooks:\n  pre_tool_call:\n  - matcher: write_file|terminal\n'
    printf '    command: "PY" "ASSETS/parity_guard.py"\n    timeout: 10\n'
} > "$TMP/bad_nochain.yaml"
expect_unsafe "no extractable model chain + full control (fail-closed)" \
    "$TMP/bad_nochain.yaml"

echo ""
if [ "$fails" -eq 0 ]; then
    echo "ALL PASS -- refined tier-coupling holds: full control only on a trusted engine"
    exit 0
fi
echo "$fails FAILED" >&2
exit 1
