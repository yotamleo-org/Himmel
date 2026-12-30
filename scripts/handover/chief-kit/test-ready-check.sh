#!/usr/bin/env bash
# scripts/handover/chief-kit/test-ready-check.sh: suite for ready-check.sh, item 18's review rows of other stations.
# Promise: ready-check.sh refuses review rows of another station without their verified bundle, and any reading while such an import is not finished.
# `gh` is a PATH stub; `jq`, `git` and `node` are real.
# Platform guard: POSIX bash 3.2+.
# shellcheck disable=SC2015,SC2034,SC2153,SC2154
KP=HIMMEL
kp=$(printf '%s' "$KP" | tr '[:upper:]' '[:lower:]')
set -uo pipefail
# shellcheck source=tests/testlib-ready-check.sh
. "$(cd "$(dirname "$0")" && pwd)/tests/testlib-ready-check.sh"

reset_stubs
rs_home="$tmp/rs-home"; rs_mk="$tmp/rs-mac-keys"; rs_ok="$tmp/rs-ov-keys"; rs_mac="$tmp/rs-mac"
mkdir -p "$rs_home/.himmel" "$rs_mac" || exit 1
FL="$HERE/../../cr/claude-floor.mjs"; LAR="$HERE/../../cr/ledger-append.sh"
export HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_TEST_FIXTURE=1
rs_st() { printf '{"station":{"id":"%s"},"policy":{}}\n' "$1" > "$rs_home/.himmel/config.json"; }
rs_st overlord
HOME="$rs_home" CR_FLOOR_KEY_DIR="$rs_ok" node "$FL" init-key >/dev/null || exit 1
rs_st mac-mini; HOME="$rs_home" CR_FLOOR_KEY_DIR="$rs_mk" node "$FL" init-key >/dev/null || exit 1
rs_st overlord
mkdir -p "$rs_ok/trusted"; cp "$rs_mk/signing.pub" "$rs_ok/trusted/mac-mini.pub"
export CR_FLOOR_KEY_DIR="$rs_ok"
RUN_HOME="$rs_home"
rs_git="$REPO/.git"
rs_clear() { rm -rf "$rs_git/cr-station" "$rs_git/cr-station.readers" "$rs_git/cr-station.import.lock" "$rs_mac"; mkdir -p "$rs_mac"; : > "$LEDGER"; }
rs_row() { printf '{"kind":"avail","branch":"%s","head":"%s","model":"%s","status":"ok"%s}\n' "$1" "$2" "$3" "${4:+,\"station_id\":\"$4\"}"; }
rs_export() {
    rs_st mac-mini
    HOME="$rs_home" CR_FLOOR_KEY_DIR="$rs_mk" node "$FL" bundle-export "$1" "$2" "$rs_mac/cr-critic-scores.jsonl" "$rs_mac/$3" 2>/dev/null || { echo "FAIL - export $3"; fails=$((fails+1)); }
    rs_st overlord
}
rs_import() { (cd "$REPO" && HOME="$rs_home" CR_LEDGER="$LEDGER" bash "$LAR" station-import --bundle "$rs_mac/$1" >"$tmp/rs-imp.out" 2>&1); }
BR=feat/"$kp"-100-thing
OK18='[PASS] 18. no blocking or undecided finding'
look() { rc=0; out="$(run)" || rc=$?; }
refused() {
    look
    check "$1: exit 1" "$rc" "1"
    contains "$1: item 18 says why" "$(grep '^\[FAIL\] 18\.' <<< "$out")" "$2"
    notcontains "$1: item 18 does not pass" "$out" "$OK18"
}
passes() { look; check "$1: exit 0" "$rc" "0"; contains "$1: item 18 passes" "$out" "$OK18"; }
bring() { rs_export "$SHA" "$BR" "$1"; rs_import "$1" || { echo "FAIL - import $1: $(cat "$tmp/rs-imp.out")"; fails=$((fails+1)); }; }

rs_clear; { rs_row "$BR" "$SHA" codex overlord; rs_row "$BR" deadbeefdeadbeefdeadbeefdeadbeefdeadbeef glm mac-mini; } > "$LEDGER"
refused "a row of another station with no bundle" "mac-mini: 1 row(s), no stored bundle"

rs_clear; rs_row "$BR" "$SHA" codex overlord > "$LEDGER"
rs_row "$BR" "$SHA" glm mac-mini > "$rs_mac/cr-critic-scores.jsonl"
bring a.bundle
passes "rows of another station with their bundle"
rs_store=$(find "$rs_git/cr-station" -name '*.json' ! -name '.*' | head -n 1)
cp "$rs_store" "$tmp/rs-store.keep"; sed 's/"glm/"glx/; s/\\"glm/\\"glx/' "$tmp/rs-store.keep" > "$rs_store"
refused "an edited stored bundle" "stored bundle refused"
cp "$tmp/rs-store.keep" "$rs_store"
cp "$LEDGER" "$tmp/rs-led"; sed 's/glm/glx/' "$tmp/rs-led" > "$LEDGER"
refused "a row edited after the import" "not in any verified bundle"
cp "$tmp/rs-led" "$LEDGER"
echo '{"kind":"avail","branch":"x","head":"'"$SHA"'","model":"q","status":"ok","station_id":"mac-mini"}' >> "$LEDGER"
refused "a row written by hand" "not in any verified bundle"

rs_clear; { rs_row "$BR" "$SHA" codex overlord; rs_row "$BR" "$SHA" glm mac-mini; } > "$LEDGER"
mv "$rs_ok/trusted/mac-mini.pub" "$tmp/rs-pub"
refused "a station without a trust file" "mac-mini: 1 row(s), no trust file"
mv "$tmp/rs-pub" "$rs_ok/trusted/mac-mini.pub"
rs_row "$BR" "$SHA" glm Bad_ID > "$LEDGER"
refused "a station name that is not one" "1 row(s) with an invalid station_id"
if [ "$(id -u)" != 0 ]; then
    rs_clear; rs_row "$BR" "$SHA" codex overlord > "$LEDGER"; rs_row "$BR" "$SHA" glm mac-mini >> "$LEDGER"
    mkdir -p "$rs_git/cr-station"; chmod 000 "$rs_git/cr-station"
    look; chmod 700 "$rs_git/cr-station"
    check "a bundle store that cannot be read: exit 1" "$rc" "1"
    notcontains "a bundle store that cannot be read: item 18 does not pass" "$out" "$OK18"
fi

rs_clear; rs_row "$BR" "$SHA" codex overlord > "$LEDGER"
mkdir -p "$rs_git/cr-station.import.lock"
refused "an import that is running" "is not finished"
contains "...and the way out is named" "$out" "rmdir it"
rmdir "$rs_git/cr-station.import.lock"; mkdir -p "$rs_git/cr-station"; echo '{"digest":"abcdef0123456789","phase":"publish"}' > "$rs_git/cr-station/.pending.json"
refused "an import that was cut" "run bundle-import again"
rm "$rs_git/cr-station/.pending.json"
passes "the import is finished"
check "no reader mark is left" "$(find "$rs_git/cr-station.readers" -type f | wc -l | tr -d ' ')" "0"

rs_clear; rs_row "$BR" "$SHA" codex overlord > "$LEDGER"
printf '{"kind":"avail","branch":"zz","head":"%s","model":"glm","status":"ok","station_id":"mac-mini"}\n' "${SHA:0:6}" >> "$LEDGER"
passes "a row of another station for another head and branch"

rs_clear; : > "$LEDGER"
printf '{"kind":"finding","ts":"2026-01-01T00:00:01Z","branch":"%s","head":"%s","model":"codex","finding_id":"mv-9","severity":"imp","verdict":"","artifact":"diff","perspective":"off","station_id":"mac-mini"}\n' "$BR" "$SHA" > "$rs_mac/cr-critic-scores.jsonl"
bring f.bundle
refused "an open finding of another station with its bundle" "mv-9"

rs_clear; rs_row "$BR" "$SHA" codex overlord > "$LEDGER"
( run > "$tmp/rs-one" 2>&1 ) & rs_one=$!
( run > "$tmp/rs-two" 2>&1 ) & rs_two=$!
wait "$rs_one"; wait "$rs_two"
contains "the first of two runs side by side is judged" "$(cat "$tmp/rs-one")" "$OK18"
contains "the second of two runs side by side is judged" "$(cat "$tmp/rs-two")" "$OK18"

echo "---"
if [ "$fails" -eq 0 ]; then
    echo "ALL PASS"
    exit 0
else
    echo "$fails FAILED"
    exit 1
fi
