#!/usr/bin/env bash
# scripts/lanes/profile-settings.sh - resolve a named plugin profile to a stable
# settings file and print its absolute path.
#
# For launch paths that are NOT headed-arm-worker.sh (chief arm, arm-resume,
# hop, schedule-resume, the CR critic, the morning-briefing --llm call): they
# need `claude --settings <file>` and cannot run the per-worker resolution
# headed-arm-worker.sh does. The file is written atomically to a per-user dir that
# outlives the arming process (an `at`/cron relaunch fires hours later), so it
# is NOT under /tmp.
#
# The file is content-addressed: <dir>/<sha256-12 of the resolved
# JSON>/<profile>.json. Two checkouts whose plugin-profiles.json differ resolve
# to different paths, so neither can rewrite the settings an armed relaunch
# already points at; identical content reuses one path. Old files are left alone.
#
# Usage: profile-settings.sh <profile> [--mcp-config]
#   stdout: absolute path of <hash>/<profile>.json; rc 0
#   --mcp-config: the path of mcp-<hash>/<profile>.mcp.json holding
#           the profile's mcpServers, for `--mcp-config <file> --strict-mcp-config`;
#           empty output (rc 0) when the profile declares no mcpServers.
#   rc 2:   FAIL CLOSED - unknown profile / resolver failure / unwritable dir.
#           A launch that silently runs with the full plugin set is exactly the
#           gap this exists to close, so callers must refuse on rc != 0.
#   rc 4:   the profile's settings carry a maintainer grant (a settings env), so no
#           file is written: a profile line in a doc must not relaunch it.
# Env: HIMMEL_PROFILE_SETTINGS_DIR (default $HOME/.himmel/launch-profiles),
#      HIMMEL_PROFILE_REPO (resolve cwd; default this checkout).
# Platform: POSIX bash 3.2+, node.
set -u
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
