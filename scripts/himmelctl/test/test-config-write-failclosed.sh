#!/usr/bin/env bash
# Promise: a config.json write fails closed. It is refused, and the file is left byte-identical, when another writer holds the lock.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BIN="$HERE/../bin.js"
AUDIT="$HERE/../../lib/config-audit.sh"
# shellcheck source=_hermetic-home.sh
. "$HERE/_hermetic-home.sh"
command -v node >/dev/null 2>&1 || { echo "SKIP - node not installed"; exit 0; }
tmp=$(mktemp -d "${_HPROV_BASE%/}/config-failclosed.XXXXXX") || exit 1
holder=""
cleanup() { [ -n "$holder" ] && kill "$holder" 2>/dev/null; rm -rf "$tmp"; }
trap cleanup EXIT
PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); echo "PASS $1"; }
fail() { FAIL=$((FAIL + 1)); echo "FAIL $1"; }
eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (got [$2] want [$3])"; fi; }
has() { case "$3" in *"$2"*) pass "$1" ;; *) fail "$1 (missing '$2' in: $3)" ;; esac; }
sha() { shasum -a 256 "$1" | cut -d' ' -f1; }

mkdir -p "$tmp/home" "$tmp/station" "$tmp/state"
cfg="$tmp/station/config.json"
printf '{"version":1}\n' > "$cfg"
export HOME="$tmp/home" HIMMEL_CONFIG_DIR="$tmp/station" HIMMEL_CONFIG_AUDIT_DIR="$tmp/state" \
    HIMMEL_CONFIG_AUDIT_ENV_FILE="$tmp/no.env" HIMMEL_LUNA_CONFIG_PATH="$cfg"
set_day() { node "$BIN" config set reports.report_day utc 2>"$tmp/err"; }

sleep 120 &
holder=$!
bash "$AUDIT" lock "$cfg" --pid "$holder" >/dev/null 2>&1
before=$(sha "$cfg")
set_day >/dev/null; rc=$?
eq "a held lock refuses the write: nonzero" "$([ "$rc" -ne 0 ] && echo yes)" "yes"
has "the refusal names the lock" "lock" "$(cat "$tmp/err")"
eq "a held lock leaves config.json byte-identical" "$(sha "$cfg")" "$before"
bash "$AUDIT" unlock "$cfg" --pid "$holder" >/dev/null 2>&1

set_day >/dev/null; rc=$?
eq "after the lock is released the write succeeds" "$rc" "0"
eq "and lands" "$(node -e 'process.stdout.write(String(JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")).reports.report_day))' "$cfg")" "utc"

[ "$FAIL" -eq 0 ] || cat "$tmp/err"
echo "pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
