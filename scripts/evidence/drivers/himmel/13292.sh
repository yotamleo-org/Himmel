#!/usr/bin/env bash
# evidence: A bun newer than the pin reads up-to-date in an update check and gets no install command, and an older one is a row that needs a move (https://github.com/yotamleo-org/Himmel).
# verify: fix
# mutate: scripts/himmel-update.sh::_probe_tool_row bun "$bun_state" "$bun_note"
# not-shown: https://github.com/yotamleo-org/Himmel
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
repo="$PWD"
. scripts/lib/prim.sh || fail "no prim.sh"
TMP="$(tmpdir)" || fail "no scratch dir"
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home" USERPROFILE=''
mkdir -p "$HOME" "$TMP/bin"

step() {
    printf '#!/bin/sh\necho %s\n' "$1" > "$TMP/bin/bun"
    chmod +x "$TMP/bin/bun"
    PATH="$TMP/bin:$PATH" REPO="$repo" bash -c 'cd "$REPO" && HIMMEL_UPDATE_LIB=1 . scripts/himmel-update.sh; report_toolchain check >/dev/null 2>&1; printf "%s" "$PROBE_TOOL_ROWS"' | grep '^bun|'
}

pin="$(tr -d '[:space:]' < .bun-version)"
echo "1. a newer bun"
out="$(step 999.0.0)"
printf '%s\n' "$out" | sed "s/$pin/PIN/g"
case "$out" in "bun|up-to-date|999.0.0, newer than the .bun-version pin $pin") ;; *) fail "a newer bun did not read up-to-date" ;; esac
echo "2. an older bun"
out="$(step 0.0.1)"
printf '%s\n' "$out" | sed "s/$pin/PIN/g; s/ — run: .*/ — run: (command)/"
case "$out" in "bun|skipped|0.0.1 is older than the .bun-version pin $pin"*) ;; *) fail "an older bun was not a row to move" ;; esac
echo "EVIDENCE-CLAIM holds"
