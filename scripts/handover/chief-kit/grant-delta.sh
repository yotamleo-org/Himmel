#!/usr/bin/env bash
# shellcheck disable=SC2015  # `[ test ] && [ test ] || { echo >&2; exit N; }` is the file's fail-closed guard shape
# grant-delta.sh - the chief grants one more review round past the cap with a signed round-grants record, never a verdict.
# Usage: grant-delta.sh <pr> <from-head> <to-head> --reason <text> [--repo <owner/repo>]
# Platform guard: POSIX bash 3.2+.
set -uo pipefail
case "${BASH_SOURCE[0]}" in */*) _csg_dir="${BASH_SOURCE[0]%/*}" ;; *) _csg_dir=. ;; esac
_csg_lib="$_csg_dir/../../lib/chokepoint-seam-guard.sh"
# shellcheck source=scripts/lib/chokepoint-seam-guard.sh
# shellcheck disable=SC1091
if ! { [ -r "$_csg_lib" ] && . "$_csg_lib"; }; then
    echo "grant-delta: cannot load $_csg_lib - refusing" >&2
    exit 96
fi
chokepoint_seam_guard scripts/handover/chief-kit/grant-delta.sh || exit 96

usage() {
    echo "usage: grant-delta.sh <pr> <from-head> <to-head> --reason <text> [--repo <owner/repo>]" >&2
    exit 1
}
[ "$#" -ge 5 ] || usage
PR=$1 FROM=$2 TO=$3
shift 3
REASON="" VREPO=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --reason) [ "$#" -ge 2 ] || usage; REASON=$2; shift 2 ;;
        --repo) [ "$#" -ge 2 ] && [ -n "$2" ] || usage; VREPO=$2; shift 2 ;;
        *) usage ;;
    esac
done
case "$PR" in ''|0*|*[!0-9]*) echo "grant-delta: <pr> must be a PR number without a leading zero (got '$PR')" >&2; exit 1 ;; esac
for h in "$FROM" "$TO"; do
    case "$h" in *[!0123456789abcdef]*) echo "grant-delta: heads must be full 40-char lowercase hex shas" >&2; exit 1 ;; esac
    [ "${#h}" -eq 40 ] || { echo "grant-delta: heads must be full 40-char lowercase hex shas" >&2; exit 1; }
done
[ "$FROM" != "$TO" ] || { echo "grant-delta: <from-head> and <to-head> are the same commit; there is no round to grant" >&2; exit 1; }
[ -n "$REASON" ] && [ "${#REASON}" -le 300 ] && [ -z "$(printf '%s' "$REASON" | LC_ALL=C tr -d '[:print:]')" ] \
    && case "$REASON" in [[:space:]]*|*$'\n'*) false ;; *) true ;; esac \
    || { echo "grant-delta: --reason must be one printable line of 1-300 characters that starts with a non-space" >&2; exit 1; }

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB="$HERE/../../lib"
# shellcheck source=scripts/lib/go-gate.sh
# shellcheck disable=SC1091
if ! . "$LIB/go-gate.sh" 2>/dev/null || ! declare -F chief_worker >/dev/null 2>&1 \
        || ! declare -F go_msg_mac >/dev/null 2>&1 || ! declare -F _go_sha256 >/dev/null 2>&1; then
    echo "grant-delta: cannot load scripts/lib/go-gate.sh - refusing (the worker check must fail closed)" >&2
    exit 3
fi
if chief_worker; then
    echo "grant-delta: refusing - this is a worker, judge or signer session (HIMMEL_CONSOLE_LEG and its kin); a worker never buys its own review round. Ask the chief." >&2
    exit 3
fi
case "$(printf '%s' "${HIMMEL_CONSOLE_RELAY:-}" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')" in
    ''|0|false|off|no) ;;
    *) echo "grant-delta: refusing - this is a chief relay (HIMMEL_CONSOLE_RELAY is set); a relay never grants a round." >&2; exit 3 ;;
esac
# shellcheck source=scripts/lib/git-clean.sh
. "$LIB/git-clean.sh" 2>/dev/null && git_env_scrub
# shellcheck source=scripts/lib/handover-path.sh
# shellcheck disable=SC1091
. "$LIB/handover-path.sh" 2>/dev/null || { echo "grant-delta: cannot load scripts/lib/handover-path.sh" >&2; exit 3; }

ANCHOR="$(cd "$HERE/../../.." && pwd)"
PRIMARY="${GRANT_DELTA_PRIMARY:-$ANCHOR}"
GH_READ_BIN="$LIB/gh-read.sh"
[ -f "$GH_READ_BIN" ] || GH_READ_BIN=gh
GH="${GRANT_DELTA_GH:-$GH_READ_BIN}"

view="$(cd "$PRIMARY" && "$GH" pr view "$PR" ${VREPO:+--repo "$VREPO"} --json headRefName,headRefOid,isCrossRepository,state)" \
    || { echo "grant-delta: gh pr view $PR failed" >&2; exit 13; }
branch="$(printf '%s' "$view" | jq -r '.headRefName // empty')"
live_head="$(printf '%s' "$view" | jq -r '.headRefOid // empty')"
[ "$(printf '%s' "$view" | jq -r '.isCrossRepository')" = "false" ] || { echo "grant-delta: PR $PR is from a fork; refusing" >&2; exit 12; }
[ "$(printf '%s' "$view" | jq -r '.state // empty')" = "OPEN" ] || { echo "grant-delta: PR $PR is not OPEN" >&2; exit 12; }
if ! [[ "$branch" =~ ^[a-z]+/[A-Za-z0-9._+-]+$ ]] || ! git check-ref-format --branch "$branch" >/dev/null 2>&1; then
    echo "grant-delta: PR $PR head branch '$branch' is not a type/slug branch" >&2
    exit 12
fi
if [ "$live_head" = "$FROM" ]; then
    [ "$(git -C "$PRIMARY" rev-parse --verify --quiet "${TO}^{commit}")" = "$TO" ] || { echo "grant-delta: PR $PR's live head is $FROM and $TO is not a local commit; a grant for another head buys nothing" >&2; exit 15; }
    git -C "$PRIMARY" merge-base --is-ancestor "$FROM" "$TO" 2>/dev/null || { echo "grant-delta: PR $PR's live head is $FROM and $TO does not descend from it; a grant for another head buys nothing" >&2; exit 15; }
elif [ "$live_head" != "$TO" ]; then
    echo "grant-delta: PR $PR's live head ($live_head) is neither $FROM nor $TO; a grant for another head buys nothing" >&2
    exit 15
fi

ROOT="$(go_resolve_root "$ANCHOR")" && [ -n "$ROOT" ] || { echo "grant-delta: cannot resolve the handover root" >&2; exit 3; }
SCOPE="$(go_verdict_scope "$ANCHOR" "$VREPO")" && [ -n "$SCOPE" ] || { echo "grant-delta: cannot resolve this repo's verdict scope" >&2; exit 3; }
dir="$ROOT"
[ -d "$dir" ] && [ ! -L "$dir" ] || { echo "grant-delta: handover root '$dir' is not a plain directory" >&2; exit 5; }
for seg in "${SCOPE%%/*}" "${SCOPE#*/}"; do
    dir="$dir/$seg"
done
dir="$dir/round-grants"
d="$ROOT"
for seg in "${SCOPE%%/*}" "${SCOPE#*/}" round-grants; do
    d="$d/$seg"
    if [ -L "$d" ] || { [ -e "$d" ] && [ ! -d "$d" ]; }; then echo "grant-delta: $d is not a plain directory" >&2; exit 5; fi
    [ -d "$d" ] || mkdir "$d" || { echo "grant-delta: cannot create $d" >&2; exit 5; }
done

name="pr$PR-${FROM:0:12}-${TO:0:12}"
dest="$dir/$name.md"
if [ -e "$dest" ] || [ -L "$dest" ]; then
    echo "grant-delta: a grant for PR $PR $FROM..$TO already exists ($dest); one grant buys one round" >&2
    exit 17
fi
session="$(printf '%s' "${CLAUDE_CODE_SESSION_ID:-}" | tr -c 'A-Za-z0-9-' '_')"
case "$session" in ''|*_*) session=unknown ;; esac
tmp="$dest.tmp.$$"
trap 'rm -f "$tmp"' EXIT
{
    printf '# ROUND-GRANT %s\n' "$name"
    printf 'writer-session: %s\n' "$session"
    printf 'written-at: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    printf 'pr: %s\n' "$PR"
    printf 'branch: %s\n' "$branch"
    printf 'from: %s\n' "$FROM"
    printf 'to: %s\n' "$TO"
    printf 'reason: %s\n' "$REASON"
} > "$tmp" || { echo "grant-delta: cannot write $tmp" >&2; exit 5; }
hash="$(_go_sha256 < "$tmp")" && [ -n "$hash" ] || { echo "grant-delta: cannot hash the grant body" >&2; exit 5; }
mac="$(go_msg_mac himmel-round-grant-v1 "$SCOPE|$name|$hash")" && [ -n "$mac" ] \
    || { echo "grant-delta: cannot sign the grant (no GO key?); nothing was granted" >&2; exit 5; }
printf 'mac: %s\n' "$mac" >> "$tmp" || { echo "grant-delta: cannot write $tmp" >&2; exit 5; }
if ! ln "$tmp" "$dest" 2>/dev/null; then
    echo "grant-delta: cannot publish $dest (a grant for this pair appeared, or the directory is read-only)" >&2
    exit 17
fi
printf '%s\n' "$dest"
exit 0
