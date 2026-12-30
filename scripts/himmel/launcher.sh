#!/usr/bin/env bash
# scripts/himmel/launcher.sh - run the installed himmel runtime for one hook event; verify it on disk first and never fetch.
# standalone-cli: operator — copied to the station as the hook entry point; run by hand to probe the installed runtime.
# Usage: launcher.sh <event> [runtime args...], payload on stdin. Platform guard: POSIX bash 3.2+, no sourced files; jq or node checks a decision.
set -u

[ $# -ge 1 ] && [ -n "$1" ] || { echo "usage: launcher.sh <event> [runtime args...]" >&2; exit 2; }
event=$1; shift
case "$event" in
    SessionStart|SessionEnd|PostToolUse|PostToolUseFailure|Notification|PreCompact|PostCompact) blocking=0 ;;
    *) blocking=1 ;;
esac

fault() {
    printf 'himmel launcher: %s\n' "$1" >&2
    if [ "$blocking" = 1 ]; then
        printf '{"decision":"deny","reason":"himmel runtime fault: %s"}\n' "$1"
        exit 42
    fi
    exit 0
}

sha256_of() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{ print $1 }'
    else shasum -a 256 "$1" | awk '{ print $1 }'; fi
}
host_triple() {
    local os arch
    case "$(uname -s)" in Linux) os=linux ;; Darwin) os=darwin ;; *) return 1 ;; esac
    case "$(uname -m)" in x86_64|amd64) arch=amd64 ;; aarch64|arm64) arch=arm64 ;; *) return 1 ;; esac
    echo "$os-$arch"
}
json_object_complete() {
    if command -v jq >/dev/null 2>&1; then jq -es 'length == 1 and (.[0] | type == "object")' < "$1" >/dev/null 2>&1 # read-sink-ok: $1 is the launcher's own scratch file, never operator input
    elif command -v node >/dev/null 2>&1; then node -e 'const o = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")); process.exit(o && typeof o === "object" && !Array.isArray(o) ? 0 : 1)' "$1" >/dev/null 2>&1
    else
        return 1
    fi
}

home=${HIMMEL_RUNTIME_HOME:-${HOME:-}/.himmel/runtime}
home=$(cd -P "$home" 2>/dev/null && pwd) || fault "no runtime home"
[ -L "$home/active" ] || fault "no active runtime"
target=$(readlink "$home/active") || fault "no active runtime"
key=${target%/himmel}; key=${key##*/}
case "$key" in ''|*[!0-9a-f]*) fault "active link names no digest" ;; esac
[ "${#key}" -eq 64 ] && [ "$target" = "$home/store/$key/himmel" ] || fault "active link leaves the store"
{ [ -f "$target" ] && [ -x "$target" ] && [ ! -L "$target" ] && [ ! -L "$home/store/$key" ] && [ ! -L "$home/store" ]; } || fault "runtime file is missing"
triple=$(host_triple) || fault "unsupported platform"
prov="$home/provenance/$key"
{ [ -f "$prov" ] && grep -qxF "triple=$triple" "$prov"; } || fault "no provenance for this runtime"
manifest="$home/store/$key/manifest.json"
sha=$(sha256_of "$target")
if [ "$key" != "$sha" ] || grep -q '^manifest=' "$prov" || [ -e "$manifest" ] || [ -L "$manifest" ]; then
    { [ -f "$manifest" ] && [ ! -L "$manifest" ] && [ "$(sha256_of "$manifest")" = "$key" ]; } || fault "manifest digest mismatch"
    if command -v jq >/dev/null 2>&1; then
        pinned=$(jq -er '.files.himmel' "$manifest") || fault "missing binary digest"
    else
        pinned=$(node -e 'console.log(JSON.parse(require("fs").readFileSync(process.argv[1])).files.himmel)' "$manifest") || fault "missing binary digest"
    fi
    [ "$sha" = "$pinned" ] || fault "runtime file does not match the manifest digest"
fi
{ [ "${#sha}" -eq 64 ] && grep -qxF "sha256=$sha" "$prov"; } || fault "runtime file does not match its digest"

work=$(mktemp -d "$home/.launch.XXXXXX") || fault "no scratch directory" # prim-ok: scratch must sit under the runtime home, on its filesystem
trap 'rm -rf "$work"' EXIT
cat > "$work/in" || fault "cannot read the payload"
"$target" "$@" < "$work/in" > "$work/out"
rc=$?
case "$rc" in
    0) cat "$work/out"; exit 0 ;;
    42)
        json_object_complete "$work/out" || fault "decision was cut off or is not a JSON object"
        cat "$work/out"; exit 42 ;;
    *) fault "runtime crashed with status $rc" ;;
esac
