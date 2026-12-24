#!/usr/bin/env bash
# shellcheck disable=SC2015
# test-wire-handover-dir.sh -- hermetic tests for wire-handover-dir.sh.
# Verifies the settings.json .env.HANDOVER_DIR merge: create, preserve
# siblings, forward-slash, refuse invalid JSON, idempotent, last-adopt-wins
# overwrite, plus the seam into handover_root() (scripts/lib/handover-path.sh)
# reading HANDOVER_DIR straight from the process env.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
wire="$here/wire-handover-dir.sh"
fails=0
check(){ [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }

td="$(mktemp -d)"
# shellcheck disable=SC1091
{ . "$here/testlib-config-isolation.sh" && isolate_himmel_config "$td"; } || { echo "FAIL - config isolation unavailable" >&2; exit 1; }
export HIMMEL_PROVENANCE_DIR="$td/prov"

s1="$td/s1.json"
bash "$wire" "$s1" "C:/Documents/luna/handovers" >/dev/null
check "create on missing file" "$(jq -r '.env.HANDOVER_DIR' "$s1")" "C:/Documents/luna/handovers"

s2="$td/s2.json"
printf '%s' '{"statusLine":{"type":"command"},"env":{"HIMMEL_REPO":"C:/himmel"}}' > "$s2"
bash "$wire" "$s2" "C:/Documents/luna/handovers" >/dev/null
check "sibling env key preserved" "$(jq -r '.env.HIMMEL_REPO' "$s2")" "C:/himmel"
check "top-level key preserved"   "$(jq -r '.statusLine.type' "$s2")" "command"
check "HANDOVER_DIR added"        "$(jq -r '.env.HANDOVER_DIR' "$s2")" "C:/Documents/luna/handovers"

s3="$td/s3.json"
bash "$wire" "$s3" 'C:\Users\me\Documents\luna\handovers' >/dev/null
check "backslash forward-slashed" "$(jq -r '.env.HANDOVER_DIR' "$s3")" "C:/Users/me/Documents/luna/handovers"

s4="$td/s4.json"
printf '%s' 'not json {' > "$s4"
if bash "$wire" "$s4" "C:/Documents/luna/handovers" >/dev/null 2>&1; then
  echo "FAIL: invalid JSON not refused"; fails=$((fails+1))
else
  echo "ok - refuses invalid JSON"
fi
check "invalid file unchanged" "$(cat "$s4")" "not json {"

s5="$td/s5.json"
bash "$wire" "$s5" "C:/Documents/luna/handovers" >/dev/null
h5a="$(cat "$s5")"
bash "$wire" "$s5" "C:/Documents/luna/handovers" >/dev/null
check "idempotent re-run" "$(cat "$s5")" "$h5a"

s6="$td/s6.json"
printf '%s' '{"env":{"HANDOVER_DIR":"C:/Documents/luna-old/handovers","KEEP":"x"}}' > "$s6"
bash "$wire" "$s6" "C:/Documents/luna-new/handovers" >/dev/null
check "last-adopt-wins overwrite" "$(jq -r '.env.HANDOVER_DIR' "$s6")" "C:/Documents/luna-new/handovers"
check "overwrite keeps sibling"   "$(jq -r '.env.KEEP' "$s6")" "x"

s7="$td/s7.json"
printf '   \n' > "$s7"
bash "$wire" "$s7" "C:/Documents/luna/handovers" >/dev/null
check "whitespace file -> created" "$(jq -r '.env.HANDOVER_DIR' "$s7")" "C:/Documents/luna/handovers"

s8dir="$td/vault8/handovers"
mkdir -p "$s8dir"
s8="$td/s8.json"
bash "$wire" "$s8" "$s8dir" >/dev/null
wired8="$(jq -r '.env.HANDOVER_DIR' "$s8")"
# shellcheck disable=SC1091  # sourced at runtime; linted standalone by pre-commit
. "$here/handover-path.sh"
prev_hd="${HANDOVER_DIR-__UNSET__}"
export HANDOVER_DIR="$wired8"
got8="$(handover_root)"
expected8="$(cd "$s8dir" && pwd)"
check "seam: settings.json env -> handover_root() Mode B" "$got8" "$expected8"

if [ "$prev_hd" = "__UNSET__" ]; then unset HANDOVER_DIR; else export HANDOVER_DIR="$prev_hd"; fi

mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
s8="$td/w8.json"; printf '{"model":"x"}\n' > "$s8"; chmod 640 "$s8"
bash "$wire" "$s8" "C:/v/handovers" >/dev/null
check "the settings file keeps its mode" "$(mode_of "$s8"):$(jq -r '.env.HANDOVER_DIR' "$s8")" "640:C:/v/handovers"
s9="$td/w9.json"; printf '{"model":"y"}\n' > "$s9"; printf 'keep' > "$td/victim9"
ln -s "$td/victim9" "$s9.handoverdir.tmp"
bash "$wire" "$s9" "C:/v/handovers" >/dev/null 2>&1
check "a link at the old temp name is not written through" "$(cat "$td/victim9")" "keep"
check "a link at the old temp name does not stop the write" "$(jq -r '.env.HANDOVER_DIR' "$s9")" "C:/v/handovers"
printf '{"model":"z"}\n' > "$td/real10.json"; ln -s "$td/real10.json" "$td/w10.json"
err10="$(bash "$wire" "$td/w10.json" "C:/v/handovers" 2>&1 >/dev/null)"; rc10=$?
check "a linked settings file is refused" "$([ "$rc10" -ne 0 ] && echo refused || echo written)" "refused"
check "a linked settings file: link and target stay as they were" "$([ -L "$td/w10.json" ] && echo link || echo replaced):$(jq -c . "$td/real10.json")" 'link:{"model":"z"}'
case "$err10" in *"link to $td/real10.json"*) got10=named ;; *) got10="$err10" ;; esac
check "a linked settings file: the message names the target" "$got10" "named"

rm -rf "$td"
[ "$fails" -eq 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
