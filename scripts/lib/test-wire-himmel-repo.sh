#!/usr/bin/env bash
# shellcheck disable=SC2015
# test-wire-himmel-repo.sh -- hermetic tests for wire-himmel-repo.sh.
# Verifies the settings.json .env.HIMMEL_REPO merge: create, preserve siblings,
# forward-slash, refuse invalid JSON, idempotent.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
wire="$here/wire-himmel-repo.sh"
fails=0
check(){ [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }

td="$(mktemp -d)"
export HIMMEL_PROVENANCE_DIR="$td/prov"

s1="$td/s1.json"
bash "$wire" "$s1" "C:/himmel" >/dev/null
check "create on missing file" "$(jq -r '.env.HIMMEL_REPO' "$s1")" "C:/himmel"

s2="$td/s2.json"
printf '%s' '{"statusLine":{"type":"command"},"env":{"HIMMEL_INITIATIVE":"all"}}' > "$s2"
bash "$wire" "$s2" "C:/himmel" >/dev/null
check "sibling env key preserved" "$(jq -r '.env.HIMMEL_INITIATIVE' "$s2")" "all"
check "top-level key preserved"   "$(jq -r '.statusLine.type' "$s2")" "command"
check "HIMMEL_REPO added"         "$(jq -r '.env.HIMMEL_REPO' "$s2")" "C:/himmel"

s3="$td/s3.json"
bash "$wire" "$s3" 'C:\Users\me\himmel' >/dev/null
check "backslash forward-slashed" "$(jq -r '.env.HIMMEL_REPO' "$s3")" "C:/Users/me/himmel"

s4="$td/s4.json"
printf '%s' 'not json {' > "$s4"
if bash "$wire" "$s4" "C:/himmel" >/dev/null 2>&1; then
  echo "FAIL: invalid JSON not refused"; fails=$((fails+1))
else
  echo "ok - refuses invalid JSON"
fi
check "invalid file unchanged" "$(cat "$s4")" "not json {"

s5="$td/s5.json"
bash "$wire" "$s5" "C:/himmel" >/dev/null
h5a="$(cat "$s5")"
bash "$wire" "$s5" "C:/himmel" >/dev/null
check "idempotent re-run" "$(cat "$s5")" "$h5a"

s6="$td/s6.json"
printf '%s' '{"env":{"HIMMEL_REPO":"C:/old","KEEP":"x"}}' > "$s6"
bash "$wire" "$s6" "C:/new" >/dev/null
check "replaces existing value" "$(jq -r '.env.HIMMEL_REPO' "$s6")" "C:/new"
check "replace keeps sibling"   "$(jq -r '.env.KEEP' "$s6")" "x"

s7="$td/s7.json"
printf '   \n' > "$s7"
bash "$wire" "$s7" "C:/himmel" >/dev/null
check "whitespace file -> created" "$(jq -r '.env.HIMMEL_REPO' "$s7")" "C:/himmel"

mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
s8="$td/w8.json"; printf '{"model":"x"}\n' > "$s8"; chmod 640 "$s8"
bash "$wire" "$s8" "C:/himmel" >/dev/null
check "the settings file keeps its mode" "$(mode_of "$s8"):$(jq -r '.env.HIMMEL_REPO' "$s8")" "640:C:/himmel"
s9="$td/w9.json"; printf '{"model":"y"}\n' > "$s9"; printf 'keep' > "$td/victim9"
ln -s "$td/victim9" "$s9.himmelrepo.tmp"
bash "$wire" "$s9" "C:/himmel" >/dev/null 2>&1
check "a link at the old temp name is not written through" "$(cat "$td/victim9")" "keep"
check "a link at the old temp name does not stop the write" "$(jq -r '.env.HIMMEL_REPO' "$s9")" "C:/himmel"
printf '{"model":"z"}\n' > "$td/real10.json"; ln -s "$td/real10.json" "$td/w10.json"
err10="$(bash "$wire" "$td/w10.json" "C:/himmel" 2>&1 >/dev/null)"; rc10=$?
check "a linked settings file is refused" "$([ "$rc10" -ne 0 ] && echo refused || echo written)" "refused"
check "a linked settings file: link and target stay as they were" "$([ -L "$td/w10.json" ] && echo link || echo replaced):$(jq -c . "$td/real10.json")" 'link:{"model":"z"}'
case "$err10" in *"link to $td/real10.json"*) got10=named ;; *) got10="$err10" ;; esac
check "a linked settings file: the message names the target" "$got10" "named"

rm -rf "$td"
[ "$fails" -eq 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
