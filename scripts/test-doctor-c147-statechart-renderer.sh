#!/usr/bin/env bash
# shellcheck disable=SC2015  # pass/fail chains are single commands
# Usage: bash scripts/test-doctor-c147-statechart-renderer.sh
# Promise: doctor C147 WARNs when the pinned Pele statechart renderer is absent or at another version and says OK when it is installed and matches the pin.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO="$(cd "$HERE/.." && pwd -P)"
DOC="$REPO/scripts/himmel-doctor.sh"
failures=0
pass() { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; failures=$((failures + 1)); }
has() { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }

W="$(mktemp -d -t doctor-c147.XXXXXX)" || exit 2
trap 'rm -rf "$W"' EXIT

mksite() {
    mkdir -p "$1"
    printf '{\n  "devDependencies": {\n    "pele": "%s"\n  }\n}\n' "$2" > "$1/package.json"
}
mkpele() {
    mkdir -p "$1/node_modules/pele/dist"
    echo 'export function render() {}' > "$1/node_modules/pele/dist/pele.js"
    printf '{\n  "name": "pele",\n  "version": "%s"\n}\n' "$2" > "$1/node_modules/pele/package.json"
}
doctor() {
    HOME="$W/home" HIMMEL_SITE_DIR="$1" bash "$DOC" --root "$REPO" --only C147 --no-color 2>&1
}

mksite "$W/missing" 1.13.0
out="$(doctor "$W/missing")"
has "$out" "WARN C147-statechart-renderer" && has "$out" "is not installed" && has "$out" "setup-statechart.sh --install" && pass "an absent Pele WARNs with the fix command" || fail "absent: $out"

mksite "$W/old" 1.13.0
mkpele "$W/old" 1.10.0
out="$(doctor "$W/old")"
has "$out" "WARN C147-statechart-renderer" && has "$out" "Pele 1.10.0 is installed but site/package.json pins 1.13.0" && pass "a Pele at another version WARNs" || fail "mismatch: $out"

mksite "$W/good" 1.13.0
mkpele "$W/good" 1.13.0
out="$(doctor "$W/good")"
has "$out" "OK   C147-statechart-renderer" && has "$out" "Summary: 0 FAIL  0 WARN" && pass "the pinned Pele installed is OK" || fail "good: $out"

printf '%s\n' "$failures failure(s)"
[ "$failures" -eq 0 ]
