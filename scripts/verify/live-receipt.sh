#!/usr/bin/env bash
# standalone-cli: chief — write and verify signed live verification receipts (wired by the prove and prepublish gates in a later slice)
# Usage: live-receipt.sh write --file <json> | verify --key <KEY> --target <target> --base <sha> --tip <sha> [--repo <dir>] | own --key <KEY> --base <sha> --tip <sha> [--repo <dir>] | Exit: 0 ok; 1 refused or failed; 2 usage.
# Platform guard (posix-bash): POSIX bash 3.2+; needs git, jq, node and openssl.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$HERE/../.." && pwd)"
MAC_DOMAIN=himmel-live-receipt-v1
MAX_COMMITS=500

say() { printf 'live-receipt: %s\n' "$*" >&2; }
usage() {
    say "usage: write --file <json> | verify --key <KEY> --target <target> --base <sha> --tip <sha> [--repo <dir>] | own --key <KEY> --base <sha> --tip <sha> [--repo <dir>]"
    exit 2
}
refuse() { printf 'live-receipt: FAIL %s\n' "$1"; exit 1; }

go_gate_load() {
    declare -F go_msg_mac >/dev/null 2>&1 && return 0
    # shellcheck source=../lib/go-gate.sh
    . "$REPO_ROOT/scripts/lib/go-gate.sh"
}

receipt_mac() { go_gate_load && go_msg_mac "$MAC_DOMAIN" "$1"; }

valid_key() { [[ "$1" =~ ^[A-Z][A-Z0-9]*-[0-9]+$ ]]; }
valid_target() { [[ "$1" =~ ^[a-z][a-z0-9_]*$ ]]; }
valid_sha() { [[ "$1" =~ ^[0-9a-f]{40}$ ]]; }
valid_rel_path() {
    case "$1" in '' | /* | .. | ../* | */../* | */.. | *$'\n'*) return 1 ;; esac
    return 0
}

receipt_dir() { printf '%s/.himmel/verify/%s/live' "$HOME" "$1"; }
receipt_file() { printf '%s/%s-%s.json' "$(receipt_dir "$1")" "$2" "$3"; }

SHAPE='type == "object"
  and .schema == 1
  and (.key | type == "string") and (.target | type == "string") and (.backend | type == "string")
  and (.head | type == "string") and (.base | type == "string") and (.own_sha256 | type == "string")
  and (.check_path | type == "string") and (.check_blob | type == "string") and (.runs_on | type == "string")
  and (.image | type == "string") and (.teardown | type == "string")
  and (.rc_before == 1 or .rc_before == "skipped") and (.rc_after | type == "number")
  and (.started | type == "string") and (.ended | type == "string") and (.cost_usd | type == "number")'

cmd_write() {
    local file="" json key target head dir out mac
    while [ $# -gt 0 ]; do
        case "$1" in --file) [ $# -ge 2 ] || usage; file="$2"; shift 2 ;; *) usage ;; esac
    done
    [ -n "$file" ] || usage
    [ -n "${HOME:-}" ] || { say "HOME is unset"; exit 1; }
    json="$(jq -cS 'del(.mac)' "$file" 2>/dev/null)" && [ -n "$json" ] || { say "cannot read a JSON receipt from $file"; exit 1; }
    jq -e "$SHAPE" <<<"$json" >/dev/null 2>&1 || { say "the receipt lacks a field or has a field of the wrong type"; exit 1; }
    key="$(jq -r .key <<<"$json")"
    target="$(jq -r .target <<<"$json")"
    head="$(jq -r .head <<<"$json")"
    if ! valid_key "$key" || ! valid_target "$target" || ! valid_sha "$head"; then say "the receipt names a bad key, target or head"; exit 1; fi
    valid_sha "$(jq -r .base <<<"$json")" || { say "the receipt names a bad base"; exit 1; }
    valid_rel_path "$(jq -r .check_path <<<"$json")" || { say "the receipt names a bad check path"; exit 1; }
    mac="$(receipt_mac "$json")" && [ -n "$mac" ] || { say "no signing key is available; nothing was written"; exit 1; }
    json="$(jq -cS --arg mac "$mac" '. + {mac: $mac}' <<<"$json")" || exit 1
    dir="$(receipt_dir "$head")"
    mkdir -p "$dir" || exit 1
    out="$(receipt_file "$head" "$key" "$target")"
    # shellcheck source=../lib/prim.sh
    . "$REPO_ROOT/scripts/lib/prim.sh"
    if ! printf '%s\n' "$json" | atomic_write "$out"; then
        say "cannot write $out"
        exit 1
    fi
    printf '%s\n' "$out"
}

KEPT=""
compute_kept() {
    local repo="$1" key="$2" base="$3" tip="$4" c names routed rc
    local -a args=()
    local p
    KEPT=""
    names="$(
        for c in $(git -C "$repo" rev-list --first-parent --no-merges "$base..$tip" 2>/dev/null); do
            git -C "$repo" -c core.quotepath=off diff-tree -r --no-commit-id --name-only "$c" || exit 1
        done | LC_ALL=C sort -u
    )" || return 1
    [ -n "$names" ] || return 0
    while IFS= read -r p; do
        case "$p" in '"'*) say "a changed path needs quoting: $p"; return 1 ;; esac
        args+=(--changed-file "$p")
    done <<<"$names"
    [ -f "$REPO_ROOT/scripts/verify/live-target.mjs" ] || { say "the router is missing: scripts/verify/live-target.mjs"; return 1; }
    command -v node >/dev/null 2>&1 || { say "node is missing"; return 1; }
    routed="$(node "$REPO_ROOT/scripts/verify/live-target.mjs" route --key "$key" --recorded sandbox --json "${args[@]}")"
    rc=$?
    [ "$rc" -eq 0 ] || { say "the router exited $rc"; return 1; }
    KEPT="$(jq -r '.kept | if type == "array" then .[] else error("kept is not a list") end' <<<"$routed" 2>/dev/null | LC_ALL=C sort -u)" \
        || { say "the router printed no usable list"; return 1; }
    return 0
}

OWN_SHA=""
compute_own() {
    local repo="$1" key="$2" base="$3" tip="$4" p ent mode rest blob type rows=""
    compute_kept "$repo" "$key" "$base" "$tip" || return 1
    [ -n "$KEPT" ] || { OWN_SHA=""; return 0; }
    while IFS= read -r p; do
        ent="$(git -C "$repo" ls-tree "$tip" -- "$p")" || return 1
        if [ -z "$ent" ]; then
            rows="${rows}gone - ${p}"$'\n'
            continue
        fi
        mode="${ent%% *}"
        rest="${ent#* }"
        type="${rest%% *}"
        rest="${rest#* }"
        blob="${rest%%$'\t'*}"
        case "$type" in
            blob | commit) rows="${rows}${mode} ${blob} ${p}"$'\n' ;;
            *) rows="${rows}gone - ${p}"$'\n' ;;
        esac
    done <<<"$KEPT"
    go_gate_load || return 1
    OWN_SHA="$(printf '%s' "$rows" | _go_sha256)" || return 1
    return 0
}

resolve_repo() {
    local repo="$1" top
    top="$(git -C "$repo" rev-parse --show-toplevel 2>/dev/null)" || return 1
    printf '%s\n' "$top"
}

parse_range_args() {
    A_KEY="" A_TARGET="" A_BASE="" A_TIP="" A_REPO="."
    while [ $# -gt 0 ]; do
        case "$1" in
            --key) [ $# -ge 2 ] || usage; A_KEY="$2"; shift 2 ;;
            --target) [ $# -ge 2 ] || usage; A_TARGET="$2"; shift 2 ;;
            --base) [ $# -ge 2 ] || usage; A_BASE="$2"; shift 2 ;;
            --tip) [ $# -ge 2 ] || usage; A_TIP="$2"; shift 2 ;;
            --repo) [ $# -ge 2 ] || usage; A_REPO="$2"; shift 2 ;;
            *) usage ;;
        esac
    done
}

cmd_own() {
    local repo
    parse_range_args "$@"
    [ -n "$A_KEY" ] && [ -n "$A_BASE" ] && [ -n "$A_TIP" ] && [ -z "$A_TARGET" ] || usage
    valid_key "$A_KEY" || usage
    repo="$(resolve_repo "$A_REPO")" || { say "not a git repository: $A_REPO"; exit 1; }
    A_BASE="$(git -C "$repo" rev-parse --verify -q "$A_BASE^{commit}")" || { say "unknown base"; exit 1; }
    A_TIP="$(git -C "$repo" rev-parse --verify -q "$A_TIP^{commit}")" || { say "unknown tip"; exit 1; }
    compute_own "$repo" "$A_KEY" "$A_BASE" "$A_TIP" || exit 1
    [ -n "$OWN_SHA" ] || { say "the change has no runtime file that needs a machine"; exit 1; }
    printf '%s\n' "$OWN_SHA"
}

REASON=""
check_receipt() {
    local f="$1" c="$2" repo="$3" key="$4" target="$5" tip="$6" own="$7" json want got cpath blob rb backend
    REASON=""
    json="$(jq -cS 'if type == "object" then . else error("not an object") end' "$f" 2>/dev/null)" && [ -n "$json" ] \
        || { REASON="the receipt $f is not a JSON object"; return 1; }
    jq -e '.schema == 1' <<<"$json" >/dev/null || { REASON="schema is not 1"; return 1; }
    jq -e "$SHAPE" <<<"$json" >/dev/null 2>&1 || { REASON="the receipt lacks a field or has a field of the wrong type"; return 1; }
    jq -e --arg v "$key" '.key == $v' <<<"$json" >/dev/null || { REASON="key is not $key"; return 1; }
    jq -e --arg v "$target" '.target == $v' <<<"$json" >/dev/null || { REASON="target is not $target"; return 1; }
    jq -e --arg v "$c" '.head == $v' <<<"$json" >/dev/null || { REASON="head is not $c"; return 1; }
    want="$(receipt_mac "$(jq -cS 'del(.mac)' <<<"$json")")" || { REASON="no signing key is available to check the mac"; return 1; }
    got="$(jq -r '.mac // empty' <<<"$json")"
    [ -n "$got" ] && [ "$got" = "$want" ] || { REASON="mac does not match: the receipt was edited or comes from another station"; return 1; }
    jq -e '.rc_after == 0' <<<"$json" >/dev/null || { REASON="rc_after is not 0"; return 1; }
    jq -e '.teardown == "ok" or .teardown == "clean"' <<<"$json" >/dev/null || { REASON="teardown is not ok"; return 1; }
    rb="$(jq -r '.rc_before' <<<"$json")"
    if [ "$rb" = skipped ]; then
        backend="$(jq -r '.backend' <<<"$json")"
        jq -e --arg t "$target" --arg b "$backend" '.targets[$t].billed == true and .targets[$t].backend == $b' \
            "$REPO_ROOT/scripts/verify/live-targets.json" >/dev/null 2>&1 \
            || { REASON="rc_before is skipped on a backend that is not billed ($backend)"; return 1; }
    elif [ "$rb" != 1 ]; then
        REASON="rc_before is not 1"
        return 1
    fi
    [ "$(jq -r '.own_sha256' <<<"$json")" = "$own" ] || { REASON="own_sha256 differs: the change's own runtime files changed after the receipt"; return 1; }
    cpath="$(jq -r '.check_path' <<<"$json")"
    valid_rel_path "$cpath" || { REASON="check_path is not a path inside the repository"; return 1; }
    blob="$(git -C "$repo" rev-parse --verify -q "$tip:$cpath")" || { REASON="check_blob differs: $cpath is not in the tip"; return 1; }
    [ "$(jq -r '.check_blob' <<<"$json")" = "$blob" ] || { REASON="check_blob differs: $cpath changed after the receipt"; return 1; }
    return 0
}

cmd_verify() {
    local repo c f first="" n=0 commits
    parse_range_args "$@"
    [ -n "$A_KEY" ] && [ -n "$A_TARGET" ] && [ -n "$A_BASE" ] && [ -n "$A_TIP" ] || usage
    if ! valid_key "$A_KEY" || ! valid_target "$A_TARGET"; then usage; fi
    [ -n "${HOME:-}" ] || refuse "HOME is unset"
    receipt_mac probe >/dev/null 2>&1 || refuse "no signing key is available, so no receipt can be checked"
    repo="$(resolve_repo "$A_REPO")" || refuse "not a git repository: $A_REPO"
    A_BASE="$(git -C "$repo" rev-parse --verify -q "$A_BASE^{commit}")" || refuse "unknown base"
    A_TIP="$(git -C "$repo" rev-parse --verify -q "$A_TIP^{commit}")" || refuse "unknown tip"
    compute_own "$repo" "$A_KEY" "$A_BASE" "$A_TIP" || refuse "cannot name the change's own runtime files"
    [ -n "$OWN_SHA" ] || refuse "the change has no runtime file that needs a machine"
    commits="$(git -C "$repo" rev-list "$A_BASE..$A_TIP")" || refuse "cannot list the commits"
    while IFS= read -r c; do
        [ -n "$c" ] || continue
        n=$((n + 1))
        [ "$n" -le "$MAX_COMMITS" ] || break
        f="$(receipt_file "$c" "$A_KEY" "$A_TARGET")"
        [ -f "$f" ] || continue
        if check_receipt "$f" "$c" "$repo" "$A_KEY" "$A_TARGET" "$A_TIP" "$OWN_SHA"; then
            printf 'live-receipt: ok %s\n' "$f"
            exit 0
        fi
        [ -n "$first" ] || first="$REASON"
    done <<<"$commits"
    refuse "${first:-no receipt for $A_KEY on $A_TARGET between the base and the tip}"
}

verb="${1:-}"
[ $# -gt 0 ] && shift
case "$verb" in
    write) cmd_write "$@" ;;
    verify) cmd_verify "$@" ;;
    own) cmd_own "$@" ;;
    *) usage ;;
esac
