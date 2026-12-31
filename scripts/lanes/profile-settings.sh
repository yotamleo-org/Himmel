#!/usr/bin/env bash
# scripts/lanes/profile-settings.sh - resolve a named plugin profile to a stable
# settings file and print its absolute path.
# Platform: POSIX bash 3.2+, node.
set -u

case "${1:-}" in
    -h|--help)
        cat <<'HELP'
profile-settings.sh - write the settings file of a plugin profile and print its path.

usage: profile-settings.sh <profile> [--mcp-config] [--allow-maintainer]

The path holds a hash of the content, so another checkout cannot change a file in use.
  --mcp-config        print the profile's MCP file instead, to pass with --strict-mcp-config;
                      nothing when it has none
  --allow-maintainer  write a profile that carries a maintainer grant; only outside a Claude session

env:  HIMMEL_PROFILE_SETTINGS_DIR  where the files go (default ~/.himmel/launch-profiles)
      HIMMEL_PROFILE_REPO          the folder the profile is resolved in (default: this checkout)
      PLUGIN_PROFILES_REGISTRY     the profiles (default: plugin-profiles.json beside this script)
exit: 0 the path is printed; 2 refused, start nothing (this help too: it prints no path);
      4 the profile carries a maintainer grant and --allow-maintainer is missing, or
        --allow-maintainer was given inside a Claude session
HELP
        exit 2 ;;
esac
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
PROFILE="${1:-}"
MODE=settings
case "$PROFILE" in
    ''|*[!A-Za-z0-9._-]*) echo "profile-settings: usage: profile-settings.sh <profile> [--mcp-config] (got '${PROFILE}')" >&2; exit 2 ;;
esac
ALLOW_MAINTAINER=0
[ $# -eq 0 ] || shift
case "${1:-}" in --mcp-config) MODE=mcp-config; shift ;; esac
case "${1:-}" in --allow-maintainer) ALLOW_MAINTAINER=1; shift ;; esac
[ $# -eq 0 ] || { echo "profile-settings: unknown argument '$1'" >&2; exit 2; }
if [ "$ALLOW_MAINTAINER" = 1 ] && [ -n "${CLAUDECODE:-}" ]; then
    echo "profile-settings: --allow-maintainer refused inside a Claude session" >&2
    exit 4
fi
DIR="${HIMMEL_PROFILE_SETTINGS_DIR:-${HOME:-/tmp}/.himmel/launch-profiles}"
CWD="${HIMMEL_PROFILE_REPO:-$HERE/../..}"
mkdir -p "$DIR" 2>/dev/null || { echo "profile-settings: cannot create $DIR" >&2; exit 2; }
if ! JSON="$(cd "$CWD" && node "$HERE/plugin-profiles.mjs" "$PROFILE" 2>&1)" || [ -z "$JSON" ]; then
    echo "profile-settings: profile '$PROFILE' did not resolve: $JSON" >&2
    exit 2
fi
case "$JSON" in '{'*) ;; *) echo "profile-settings: profile '$PROFILE' resolver output is not JSON: $JSON" >&2; exit 2 ;; esac
printf '%s' "$JSON" | node -e 'process.exit(Object.hasOwn(JSON.parse(require("fs").readFileSync(0, "utf8")), "env") ? 10 : 11)' 2>/dev/null
case $? in
    10) [ "$ALLOW_MAINTAINER" = 1 ] || { echo "profile-settings: profile '$PROFILE' carries a maintainer grant; only headed-arm-worker.sh or an operator's --allow-maintainer run outside a Claude session writes it, so this path refuses it" >&2; exit 4; } ;;
    11) ;;
    *) echo "profile-settings: profile '$PROFILE' settings could not be checked for a maintainer grant" >&2; exit 2 ;;
esac
if command -v sha256sum >/dev/null 2>&1; then HASH="$(printf '%s\n' "$JSON" | sha256sum | cut -c1-12)"
elif command -v shasum >/dev/null 2>&1; then HASH="$(printf '%s\n' "$JSON" | shasum -a 256 | cut -c1-12)"
else HASH=""; fi
case "$HASH" in
    [0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]) ;;
    *) echo "profile-settings: no sha256 tool to content-address the settings file" >&2; exit 2 ;;
esac
DIR="$DIR/$HASH"
mkdir -p "$DIR" 2>/dev/null || { echo "profile-settings: cannot create $DIR" >&2; exit 2; }
OUT="$DIR/$PROFILE.json"
if [ "$MODE" = mcp-config ]; then
    if ! NAMES="$(cd "$CWD" && node "$HERE/plugin-profiles.mjs" "$PROFILE" --mcp-servers 2>&1)"; then
        echo "profile-settings: profile '$PROFILE' mcp-servers did not resolve: $NAMES" >&2
        exit 2
    fi
    [ "$NAMES" = null ] && exit 0
    if ! MCP="$(cd "$CWD" && node "$HERE/plugin-profiles.mjs" "$PROFILE" --mcp-config 2>&1)" || [ -z "$MCP" ]; then
        echo "profile-settings: profile '$PROFILE' mcp-config did not resolve: $MCP" >&2
        exit 2
    fi
    case "$MCP" in '{'*) ;; *) echo "profile-settings: profile '$PROFILE' mcp-config output is not JSON: $MCP" >&2; exit 2 ;; esac
    if command -v sha256sum >/dev/null 2>&1; then HASH="$(printf '%s\n' "$MCP" | sha256sum | cut -c1-12)"
    else HASH="$(printf '%s\n' "$MCP" | shasum -a 256 | cut -c1-12)"; fi
    DIR="${DIR%/*}/mcp-$HASH"
    mkdir -p "$DIR" 2>/dev/null || { echo "profile-settings: cannot create $DIR" >&2; exit 2; }
    chmod 700 "$DIR" 2>/dev/null || { echo "profile-settings: cannot restrict $DIR to 0700" >&2; exit 2; }
    OUT="$DIR/$PROFILE.mcp.json"
    JSON="$MCP"
fi
TMP="$OUT.tmp.$$"
# prim-ok: the temp is named by PID and takes the umask mode; atomic_write would reset it to 0600
if ! printf '%s\n' "$JSON" > "$TMP" || ! mv -f "$TMP" "$OUT"; then
    rm -f "$TMP"
    echo "profile-settings: cannot write $OUT" >&2
    exit 2
fi
if [ "$MODE" = mcp-config ] && ! chmod 600 "$OUT" 2>/dev/null; then
    rm -f "$OUT"
    echo "profile-settings: cannot restrict $OUT to 0600" >&2
    exit 2
fi
[ "${HIMMEL_TEST_FIXTURE:-}" = 1 ] || bash "$HERE/gc-launch-profiles.sh" --auto >/dev/null 2>&1 </dev/null || true
printf '%s\n' "$(cd "$DIR" && pwd)/${OUT##*/}"
