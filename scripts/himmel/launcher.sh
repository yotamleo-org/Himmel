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
    if command -v jq >/dev/null 2>&1; then jq -e 'type == "object"' < "$1" >/dev/null 2>&1 # read-sink-ok: $1 is the launcher's own scratch file, never operator input
    elif command -v node >/dev/null 2>&1; then node -e 'const o = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")); process.exit(o && typeof o === "object" && !Array.isArray(o) ? 0 : 1)' "$1" >/dev/null 2>&1
    else
        local first last
        first=$(head -c 1 "$1"); last=$(tail -c 2 "$1" | tr -d '\n') # read-sink-ok: $1 is the launcher's own scratch file, never operator input
        [ "$first" = "{" ] && [ "$last" = "}" ]
    fi
}

home=${HIMMEL_RUNTIME_HOME:-${HOME:-}/.himmel/runtime}
home=$(cd -P "$home" 2>/dev/null && pwd) || fault "no runtime home"
[ -L "$home/active" ] || fault "no active runtime"
target=$(readlink "$home/active") || fault "no active runtime"
sha=${target%/himmel}; sha=${sha##*/}
case "$sha" in ''|*[!0-9a-f]*) fault "active link names no digest" ;; esac
[ "${#sha}" -eq 64 ] && [ "$target" = "$home/store/$sha/himmel" ] || fault "active link leaves the store"
{ [ -f "$target" ] && [ -x "$target" ]; } || fault "runtime file is missing"
[ "$(sha256_of "$target")" = "$sha" ] || fault "runtime file does not match its digest"
triple=$(host_triple) || fault "unsupported platform"
prov="$home/provenance/$sha"
{ [ -f "$prov" ] && grep -qxF "sha256=$sha" "$prov" && grep -qxF "triple=$triple" "$prov"; } || fault "no provenance for this runtime"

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
