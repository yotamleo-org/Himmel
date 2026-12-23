#!/usr/bin/env bash
# scripts/lib/interaction-gate.sh - the one gate every himmel default-branch merge path calls
# before it merges, so a PR that is green alone cannot land on a main it breaks.
#
#   interaction_target <nwo> <pr> <base-ref>
#       rc 0 only for a numeric PR on the repo the anchor's origin names whose base is that repo's
#       default branch. Never a br-* local change, an adapter repo or a non-default base.
#   interaction_gate <nwo> <pr> <head> <base-ref> [<go-base> <go-interaction> | --go-no-base]
#       rc 0 pass (or a shadow-phase would-refuse), rc 30 refuse. Sets INTERACTION_AUDIT (one audit
#       line, empty on a no-op) and INTERACTION_REASON (the refusal cause, empty on a pass).
#
# INTERACTION_GATE is a committed constant, not an environment knob: shadow audits and never
# refuses, enforce refuses. The flip is a one-line commit after the shadow window.
#
# Sourced, never run; return-only, no set -e toggling. Platform guard: POSIX bash 3.2+.

# shellcheck disable=SC2034  # the sourcing merge paths read these
INTERACTION_GATE=shadow
INTERACTION_AUDIT=""
INTERACTION_REASON=""
INTERACTION_NEXT=""

_ig_anchor() {
    if [ -n "${HIMMEL_INTERACTION_ANCHOR:-}" ]; then printf '%s' "$HIMMEL_INTERACTION_ANCHOR"; return; fi
    (cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)
}

_ig_git() { env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE git -C "$(_ig_anchor)" "$@"; }

_ig_origin_nwo() {
    local url
    url=$(_ig_git config --local --get remote.origin.url 2>/dev/null) || return 1
    url=${url%/}; url=${url%.git}
    case "$url" in
        https://github.com/*) url=${url#https://github.com/} ;;
        ssh://git@github.com/*) url=${url#ssh://git@github.com/} ;;
        git@github.com:*) url=${url#git@github.com:} ;;
        *) return 1 ;;
    esac
    case "$url" in ''|*/*/*|*[!A-Za-z0-9._/-]*) return 1 ;; */*) ;; *) return 1 ;; esac
    printf '%s' "$url" | LC_ALL=C tr '[:upper:]' '[:lower:]'
}

_ig_default_branch() {
    local def
    def=$(_ig_git symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null) || def=""
    def=${def#origin/}
    [ -n "$def" ] || def=main
    printf '%s' "$def"
}

interaction_target() {
    local nwo="${1:-}" pr="${2:-}" base="${3:-}" origin
    case "$pr" in ''|0*|*[!0-9]*) return 1 ;; esac
    case "$nwo" in ''|*/*/*|*[!A-Za-z0-9._/-]*) return 1 ;; */*) ;; *) return 1 ;; esac
    origin=$(_ig_origin_nwo) || return 1
    [ "$(printf '%s' "$nwo" | LC_ALL=C tr '[:upper:]' '[:lower:]')" = "$origin" ] || return 1
    [ "$base" = "$(_ig_default_branch)" ]
}

_ig_tip() {
    local out
    # shellcheck source=timeout-bin.sh
    . "${BASH_SOURCE[0]%/*}/timeout-bin.sh" 2>/dev/null || true  # swallow-ok: no GNU timeout leaves the tip read unbounded, as timeout-bin.sh prints
    out=$(GIT_TERMINAL_PROMPT=0 ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" 60} env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE git -C "$(_ig_anchor)" ls-remote origin "refs/heads/$1" 2>/dev/null) || return 1
    printf '%s' "${out%%[[:space:]]*}" | grep -E '^[0-9a-f]{40}$'
}

_ig_refuse() {
    INTERACTION_REASON="$1"
    INTERACTION_NEXT="${2:-}"
    if [ "$INTERACTION_GATE" = enforce ]; then
        INTERACTION_AUDIT="INTERACTION refused reason=$1"
        return 30
    fi
    INTERACTION_AUDIT="INTERACTION shadow reason=$1"
    return 0
}

interaction_gate() {
    local nwo="${1:-}" pr="${2:-}" head="${3:-}" base_ref="${4:-}" go_base="${5:-}" go_inter="${6:-}"
    local helper out rc live class proof moves=0 tip line reason next
    INTERACTION_AUDIT="" INTERACTION_REASON="" INTERACTION_NEXT=""
    interaction_target "$nwo" "$pr" "$base_ref" || return 0
    helper="$(_ig_anchor)/scripts/handover/chief-kit/current-base-interaction.sh"
    [ -r "$helper" ] || { _ig_refuse "blocked-retry:helper-missing"; return $?; }
    if [ "$go_base" = --go-no-base ]; then
        if [ "$INTERACTION_GATE" = enforce ]; then _ig_refuse no-base "re-mint the GO with go.sh so it carries base= and interaction="; return $?; fi
        go_base="" go_inter=""
    fi
    while :; do
        rc=0
        if [ -n "$go_base" ]; then
            out=$(bash "$helper" status "$pr" "$head" --b0 "$go_base" --proof "$go_inter" 2>/dev/null) || rc=$?
        else
            out=$(bash "$helper" status "$pr" "$head" 2>/dev/null) || rc=$?
        fi
        if [ "$rc" -ne 0 ]; then
            line=$(printf '%s\n' "$out" | sed -n 's/^INTERACTION-REFUSED reason=//p' | head -n 1)
            next=$(printf '%s\n' "$out" | sed -n 's/^NEXT: //p' | head -n 1)
            reason="${line:-blocked-retry:status-$rc}"
            _ig_refuse "$reason" "$next"
            return $?
        fi
        line=$(printf '%s\n' "$out" | sed -n 's/^INTERACTION base=/base=/p' | head -n 1)
        live=$(printf '%s\n' "$line" | sed -n 's/^base=\([0-9a-f]*\) .*/\1/p')
        class=$(printf '%s\n' "$line" | sed -n 's/.* class=\([A-Z]*\) .*/\1/p')
        proof=$(printf '%s\n' "$line" | sed -n 's/.* proof=\(.*\)$/\1/p')
        tip=$(_ig_tip "$(_ig_default_branch)") || { _ig_refuse "blocked-retry:fetch"; return $?; }
        [ "$tip" = "$live" ] && break
        moves=$((moves + 1))
        if [ "$moves" -ge 2 ]; then _ig_refuse main-moving "retry once main stops moving"; return $?; fi
    done
    if [ -n "$go_base" ]; then
        INTERACTION_AUDIT="INTERACTION carry base=$go_base live=$live class=${class:-?} proof=${proof:--}"
    else
        INTERACTION_AUDIT="INTERACTION ok class=${class:-?} live=$live proof=${proof:--}"
    fi
    return 0
}
