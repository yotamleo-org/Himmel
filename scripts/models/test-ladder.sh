#!/usr/bin/env bash
# Promise: the model ladder is data: bands derive the router's classes and rungs, `route.mjs ladder` answers same-tier and unknown ids from the list, and an overlay adds a tier with no code change while a bad one is ignored.
# Layer: flow test over the shipped list and overlay files | Nearest test: scripts/lib/test-supported-models.sh judges the reader's shape checks only, never a ladder answer | Seen failing: at 9ac3683d92 `ladder` is not a command and every case is red | Deterministic: shipped data plus overlay files in the himmel tmp root, no network, no fixed wait
# selector: names route.mjs model-data.mjs supported-models.json supported-models.cjs
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd -P)"
ROOT="$(cd "$HERE/../.." && pwd -P)"
ROUTE="$ROOT/scripts/lanes/route.mjs"
TABLE="$ROOT/scripts/lanes/routing-table.json"

unset HIMMEL_MODELS_OVERLAY SUPPORTED_MODELS_FILE HIMMEL_ROUTE_TABLE

# shellcheck source=scripts/lib/resolve-node.sh
. "$ROOT/scripts/lib/resolve-node.sh" || { echo "FAIL resolve-node.sh"; exit 1; }
NODE_BIN="$(resolve_node)" || { echo "FAIL no node"; exit 1; }
# shellcheck source=scripts/lib/himmel-tmp.sh
. "$ROOT/scripts/lib/himmel-tmp.sh" || { echo "FAIL himmel-tmp.sh"; exit 1; }
tmp="$(himmel_tmp_mkdir ladder-test)" || exit 1
trap 'rm -rf "$tmp"' EXIT
export HOME="${tmp:?}" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH="$tmp/no-lane-policy.json"

fails=0
passes=0
ok() { echo "ok - $1"; passes=$((passes + 1)); }
bad() { echo "FAIL - $1"; fails=$((fails + 1)); }

OVERLAY=""
ladder() {
  out="$(HIMMEL_MODELS_OVERLAY="$OVERLAY" "$NODE_BIN" "$ROUTE" ladder "$@" 2>"$tmp/err")"
  rc=$?
  err="$(cat "$tmp/err")"
}
is() {
  if [ "$rc" -eq 0 ] && printf '%s' "$out" | jq -e "$2" >/dev/null 2>&1; then ok "$1"; else bad "$1: rc=$rc out=[$out] err=[$err]"; fi
}

echo "== derived classes and rungs =="
ladder show
want="$(jq -c '{classes, ladder}' "$TABLE")"
is "derived classes and ladder equal routing-table.json" "{classes, ladder} == $want"

echo "== same tier across families =="
ladder same claude-opus-5-5 --family gemini
is "opus matches gemini-4-carbon" '.model == "gemini-4-carbon" and .band == "same"'
ladder same claude-haiku-5-5 --family gemini
is "haiku matches gemini-helium" '.model == "gemini-helium" and .band == "same"'
ladder same gpt-6-luna --family gemini
is "luna matches gemini-helium" '.model == "gemini-helium" and .band == "same"'
ladder resolve gemini-helium
is "gemini-helium is a registered leaf-band model" '.registered == true and .rank == 20 and .band == "leaf"'
ladder same claude-opus-5-5 --family opus
is "a sub-family name is not a line prefix" '.model == null and (.warnings | index("unknown-family") != null)'
ladder same claude-fable-5-2 --family gemini
is "with no gemini top tier, fable takes the nearest band" '.band == "nearest" and .model == "gemini-4-carbon"'
ladder same claude:sonnet --family gpt
is "a line key is accepted" '.model == "gpt-6.1-terra"'
ladder same claude-opus-5-5
is "with no --family every prefix answers" '.families.gemini.model == "gemini-4-carbon" and .families.gpt.model == "gpt-6.2-sol"'

ladder same gemini-3.8-flash --family gpt
is "an unranked model has no same tier" '.model == null and .warnings == ["unranked"]'
for args in "bogus" "same" "resolve"; do
  ladder "$args"
  if [ "$rc" -eq 2 ]; then ok "ladder $args is a usage error"; else bad "ladder $args: rc=$rc"; fi
done

echo "== resolving ids =="
ladder resolve gpt-6.4-astra-mini
is "a variant does not inherit its parent's rank" '.rank == null and .registered == false and .warnings == ["unregistered-model"]'
ladder resolve gpt-6.4-astra
is "an unregistered version of a known line takes its rank" '.rank == 90 and .registered == false and .line == "gpt:astra"'
ladder resolve gemini-9-zircon
is "an unknown line in a known family is unranked" '.registered == false and .rank == null and .family == "gemini" and .warnings == ["unregistered-model"]'
ladder resolve foo-1
is "an unknown family warns unknown-family" '.family == "unknown" and (.warnings | index("unknown-family") != null) and (.warnings | index("unregistered-model") != null)'
ladder resolve gemini-3.8-flash
is "a registered unranked line reads unranked" '.registered == true and .rank == null and .band == "unranked"'
ladder resolve claude-opus-5-5
is "a registered id resolves to its line" '.registered == true and .rank == 65 and .band == "deep" and .warnings == []'

echo "== overlay: a new band and new tiers are data only =="
printf '%s\n' '{"version":1,"bands":[{"name":"frontier","from":95,"efforts":["high","xhigh"]}]}' > "$tmp/frontier.json"
OVERLAY="$tmp/frontier.json"
ladder show
is "an overlay band adds a fifth class and two rungs" '.classes == ["leaf","standard","deep","top","frontier"] and (.ladder | length) == 11 and .ladder[-2:] == ["frontier:high","frontier:xhigh"]'
printf '%s\n' '{"version":1,"lines":{"gemini:krypton":{"rank":90},"gemini:argon2":{"rank":72}},"models":[{"id":"gemini-5-krypton","family":"gemini","line":"gemini:krypton","version":"5","status":"current","priced":false}]}' > "$tmp/krypton.json"
OVERLAY="$tmp/krypton.json"
ladder same claude-fable-5-2 --family gemini
is "fable now matches krypton" '.model == "gemini-5-krypton" and .band == "same"'
ladder same claude-opus-5-5 --family gemini
is "opus still matches carbon over argon2" '.model == "gemini-4-carbon"'
ladder resolve gemini-9-krypton
is "an unregistered version of an overlay line takes its rank" '.rank == 90 and .registered == false'

OVERLAY="$tmp/frontier.json"
classes="$(HIMMEL_MODELS_OVERLAY="$OVERLAY" LADDER_ROUTE="$ROUTE" "$NODE_BIN" --input-type=module -e 'const { pathToFileURL } = await import("node:url"); const r = await import(pathToFileURL(process.env.LADDER_ROUTE).href); console.log(r.loadTable().classes.join(","))' 2>&1)"
if [ "$classes" = "leaf,standard,deep,top,frontier" ]; then ok "the router table takes the overlay band"; else bad "router table classes: [$classes]"; fi

echo "== a bad overlay is ignored =="
printf '%s\n' '{"version":1,"lines":{"gemini:carbon":{"rank":140}}}' > "$tmp/bad.json"
for f in bad.json missing.json; do
  OVERLAY="$tmp/$f"
  ladder same claude-opus-5-5 --family gemini
  is "$f: shipped data answers" '.model == "gemini-4-carbon"'
  case "$err" in *"overlay ignored"*) ok "$f: a warning on stderr" ;; *) bad "$f: no warning: [$err]" ;; esac
done
printf '%s\n' '{"version":1,"surprise":{}}' > "$tmp/unknown.json"
OVERLAY="$tmp/unknown.json"
ladder show
is "an unknown overlay key is ignored" '.classes == ["leaf","standard","deep","top"]'
case "$err" in *"overlay ignored"*) ok "an unknown overlay key warns" ;; *) bad "no warning for an unknown key: [$err]" ;; esac
printf '%s\n' '{"version":1,"models":[{"id":"gemini-9-typo","family":"gemini","line":"gemini:carbn","version":"9","status":"selectable"}],"lines":{"gemini:krypton":{"rank":90}}}' > "$tmp/typo.json"
OVERLAY="$tmp/typo.json"
ladder resolve gemini-9-typo
is "a model naming an undeclared line rejects the overlay" '.registered == false'
case "$err" in *"overlay ignored"*) ok "the undeclared line warns" ;; *) bad "no warning for an undeclared line: [$err]" ;; esac
ladder resolve gemini-9-krypton
is "the whole overlay is rolled back with it" '.rank == null'
ladder same constructor --family gemini
is "an inherited property is not a line" '.model == null'
OVERLAY=""

echo "== lint: the known class differences are reported, not failed =="
lint="$("$NODE_BIN" "$ROUTE" table --lint 2>&1)"; rc=$?
if [ "$rc" -eq 0 ]; then ok "table --lint exits 0"; else bad "table --lint exit $rc [$lint]"; fi
for note in "gpt-6.2-sol" "gemini-4-neon" "gemini-helium" "deepseek:flash is provisional"; do
  case "$lint" in *"$note"*) ok "lint names $note" ;; *) bad "lint does not name $note: [$lint]" ;; esac
done

echo "== summary: $passes passed, $fails failed =="
[ "$fails" -eq 0 ]
