#!/usr/bin/env bash
# Promise: policy-parity.sh reports every .policy or project.conf drift between two stations by item and station, never by value, and writes nothing except the generation a successful t3-publish replaces.
# shellcheck disable=SC2016
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/policy-parity.sh"
W="$(mktemp -d "${TMPDIR:?}/policy-parity.XXXXXX")" || { echo "FAIL: mktemp" >&2; exit 1; }
trap 'chmod -R u+rwx "$W" 2>/dev/null; rm -rf "$W"' EXIT
fails=0
check()    { if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: [$2] != [$3]"; fails=$((fails + 1)); fi; }
contains() { case "$2" in *"$3"*) echo "ok - $1" ;; *) echo "FAIL - $1: [$2] lacks [$3]"; fails=$((fails + 1)) ;; esac; }
lacks()    { case "$2" in *"$3"*) echo "FAIL - $1: [$2] has [$3]"; fails=$((fails + 1)) ;; *) echo "ok - $1" ;; esac; }

NODE="$(node -p process.execPath)"
T="$W/tools"; mkdir -p "$T" "$W/to" "$W/gto"
ln -s "$NODE" "$T/node"
for tool in bash sh env git mktemp sleep rm cat dirname basename sed grep tr head tail awk cut uname ls mkdir sort wc id hostname readlink realpath; do
    p="$(command -v "$tool")" && ln -s "$p" "$T/$tool"
done
printf '#!/bin/sh\nexec "$@"\n' > "$W/to/timeout"
printf '#!/bin/sh\nexec "$@"\n' > "$W/gto/gtimeout"
chmod +x "$W/to/timeout" "$W/gto/gtimeout"

UA=11111111-1111-1111-1111-111111111111
UB=22222222-2222-2222-2222-222222222222
UC=33333333-3333-3333-3333-333333333333
NOW=1800000000
utc() { node -e 'process.stdout.write(new Date(process.argv[1]*1000).toISOString().replace(/\.\d+Z$/,"Z"))' "$1"; }
export HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_TEST_FIXTURE=1

stub_body='#!/usr/bin/env bash
[ "$*" = "environment list --json" ] || exit 9
echo STUB-STDERR >&2
cat "$HOME/links.json"'

mkside() {
    local s="$W/$1"
    mkdir -p "$s/.himmel" "$s/.t3/userdata" "$s/bin" "$s/state" "$s/repo"
    git -C "$s/repo" init -q -b main .
    printf '%s\n' "$2" > "$s/.t3/userdata/environment-id"
    printf '{"providerInstances":{"claudeAgent":{},"codex":{}}}\n' > "$s/.t3/userdata/settings.json"
    printf '%s\n' "$stub_body" > "$s/bin/t3"; chmod +x "$s/bin/t3"
}
cfg() {
    jq -n --arg id "$2" --arg env "$3" --arg pid "$4" --arg penv "$5" \
        '{station:{id:$id,t3_environment_id:$env,peer:{id:$pid,t3_environment_id:$penv}},policy:{CR_X:1000,CR_Y:"yes"}}' > "$W/$1/.himmel/config.json"
}
jqi() { jq "$2" "$1" > "$1.new" && mv "$1.new" "$1"; }
links() { printf '%s\n' "$2" > "$W/$1/links.json"; }
link() { printf '[{"environmentId":"%s","status":"%s","expiresAt":%s,"label":"LABEL"}]' "$1" "$2" "$3"; }

run() {
    local s="$W/$1"; shift
    OUT="$(HOME="$s" T3CODE_HOME="$s/.t3" PATH="${XPATH:-$s/bin:$T}" PS_STATE_DIR="$s/state" PARITY_NOW="${PNOW:-$NOW}" bash "$SCRIPT" "$@" 2>"$W/err")"
    RC=$?
    ERR="$(cat "$W/err")"
}
refuses() {
    local name="$1" msg="$2"; shift 2
    run "$@"
    check "$name rc" "$RC" 2
    check "$name stdout empty" "$OUT" ""
    check "$name message" "$ERR" "$msg"
}
one_doc() { printf '%s' "$1" | node -e 'JSON.parse(require("node:fs").readFileSync(0,"utf8"))' 2>/dev/null; }
snap() { ( cd "$W/$1" && find . -type f ! -path './repo/.git/*' -exec cksum {} \; | sort ); }

mkside a "$UA"; mkside b "$UB"
cfg a overlord "$UA" mac-mini "$UB"
cfg b mac-mini "$UB" overlord "$UA"
links a "$(link "$UB" reachable null)"
links b '[]'
emit_a() { run a emit --repo "$W/a/repo"; printf '%s\n' "$OUT" > "$W/a.json"; }
emit_b() { run b emit --repo "$W/b/repo"; printf '%s\n' "$OUT" > "$W/b.json"; }
cmp_ab() { run a compare --repo "$W/a/repo" "$W/b.json"; }

emit_a; check "emit rc" "$RC" 0; one_doc "$OUT"; check "emit is one document" "$?" 0
check "emit exact shape" "$(jq -c . "$W/a.json")" \
    "{\"v\":2,\"station_id\":\"overlord\",\"read_at\":\"$(utc $NOW)\",\"policy\":{\"CR_X\":\"1000\",\"CR_Y\":\"yes\"},\"project_conf\":\"absent\",\"t3\":{\"environment_id\":\"$UA\",\"binding\":\"bound\",\"configured_id8\":null,\"links\":[{\"environment_id\":\"$UB\",\"status\":\"reachable\",\"expires_at\":null}],\"provider_instances\":[\"claudeAgent\",\"codex\"]}}"
emit_b
jqi "$W/b/.himmel/config.json" '.policy.CR_X="1000"'; emit_b
before="$(snap a)"
cmp_ab
check "clean compare rc" "$RC" 0
check "clean compare output" "$OUT" "policy parity: OK, 6 items match on overlord and mac-mini"
run a compare --local "$W/a.json" - < "$W/b.json"
check "stdin input, saved local" "$OUT" "policy parity: OK, 6 items match on overlord and mac-mini"
check "compare writes nothing" "$(snap a)" "$before"
chmod -R a-w "$W/a"; cmp_ab; check "read-only home" "$RC" 0; chmod -R u+w "$W/a"

jqi "$W/b/.himmel/config.json" '.policy={CR_X:"SECRET-VALUE",CR_Z:"other"}'; emit_b
mkdir -p "$W/a/repo/.himmel"; echo "K=1" > "$W/a/repo/.himmel/project.conf"
cmp_ab
check "drift rc" "$RC" 1
check "drift report" "$OUT" "DIFFERS      CR_X  overlord and mac-mini hold different values
MISSING      CR_Y  absent on mac-mini
MISSING      CR_Z  absent on overlord
MISSING      project.conf  absent on mac-mini
see a value with: jq .policy.CR_X ~/.himmel/config.json on each station
see a value with: jq .policy.CR_Y ~/.himmel/config.json on each station
see a value with: jq .policy.CR_Z ~/.himmel/config.json on each station
compare the file with: sha256sum $(cd "$W/a/repo" && pwd -P)/.himmel/project.conf on each station
policy parity: 4 of 7 items differ between overlord and mac-mini"
lacks "no value printed" "$OUT$ERR" "SECRET-VALUE"
run a compare --local "$W/a.json" "$W/b.json"
contains "saved emit predates project.conf" "$OUT" "3 of 7 items"
mkdir -p "$W/b/repo/.himmel"; echo "K=2" > "$W/b/repo/.himmel/project.conf"; emit_b; cmp_ab
contains "two digests" "$OUT" "DIFFERS      project.conf  overlord and mac-mini hold different values"
rm -rf "$W/a/repo/.himmel" "$W/b/repo/.himmel"
cfg b mac-mini "$UB" overlord "$UA"; emit_b

cp "$W/b.json" "$W/peer.json"
for v in 1 3; do
    jq -c ".v=$v" "$W/peer.json" > "$W/v.json"
    refuses "peer v$v" "peer format v$v not supported" a compare --local "$W/a.json" "$W/v.json"
done
refuses "peer missing" "peer file missing: $W/none" a compare --local "$W/a.json" "$W/none"
refuses "empty stdin" "peer input empty (did the ssh or emit step fail?)" a compare --local "$W/a.json" - < /dev/null
echo '{"v":2' > "$W/v.json"
refuses "malformed peer" "peer JSON malformed" a compare --local "$W/a.json" "$W/v.json"
refuses "same station" "peer station_id equals the local one (overlord)" a compare --local "$W/a.json" "$W/a.json"
cp "$W/a/.himmel/config.json" "$W/cfg.bak"; echo '{' > "$W/a/.himmel/config.json"
refuses "config unreadable" "local config unreadable: $W/a/.himmel/config.json" a emit --repo "$W/a/repo"
cp "$W/cfg.bak" "$W/a/.himmel/config.json"
mkdir -p "$W/a/repo/.himmel/project.conf"
refuses "project.conf unreadable" "project.conf unreadable: $(cd "$W/a/repo" && pwd -P)/.himmel/project.conf" a emit --repo "$W/a/repo"
rm -rf "$W/a/repo/.himmel"

links b '[]'; links a "$(link "$UB" reachable null)"
jqi "$W/b/.himmel/config.json" ".station.t3_environment_id=\"$UC\""; emit_b; cmp_ab
check "peer mismatch rc" "$RC" 1
contains "peer mismatch line" "$OUT" "MISMATCH     t3.binding  mac-mini: config 33333333, T3 22222222"
contains "peer mismatch count" "$OUT" "1 of 6 items differ"
contains "bind hint" "$OUT" "bind with: set .station.t3_environment_id in ~/.himmel/config.json on mac-mini"
jqi "$W/b/.himmel/config.json" 'del(.station.t3_environment_id)'; emit_b; cmp_ab
check "unbound rc" "$RC" 0
contains "unbound info" "$OUT" "INFO         t3.binding  mac-mini unbound (t3 22222222)"
cfg b mac-mini "$UB" overlord "$UA"

links a "$(link "$UB" expired null)"; emit_a; emit_b; cmp_ab
check "expired link rc" "$RC" 1
contains "expired link line" "$OUT" "MISSING      t3.link  overlord and mac-mini have no live T3 link"
lacks "expired link no info" "$OUT" "INFO"
links a '[]'; links b "$(link "$UA" reachable null)"; emit_a; emit_b; cmp_ab
check "reverse-only link passes" "$RC" 0
links b "$(link "$UA" unreachable null)"; emit_b; cmp_ab
check "unreachable passes" "$RC" 0
contains "unreachable info" "$OUT" "INFO         t3.link  mac-mini lists overlord as unreachable"
exp="\"$(utc $((NOW + 100)))\""
links b "$(link "$UA" reachable "$exp")"; emit_b
PNOW=$((NOW + 99)) run a compare --local "$W/a.json" "$W/b.json"; check "expiry T-1 passes" "$RC" 0
PNOW=$((NOW + 100)) run a compare --local "$W/a.json" "$W/b.json"; check "expiry T fails" "$RC" 1
PNOW=$((NOW + 101)) run a compare --local "$W/a.json" "$W/b.json"; check "expiry T+1 fails" "$RC" 1
links b "$(link "$UA" reachable "${exp%Z\"}.900Z\"")"; emit_b
PNOW=$((NOW + 100)) run a compare --local "$W/a.json" "$W/b.json"; check "fraction rounds earlier" "$RC" 1
links b "$(link "$UA" reachable '"soon"')"
refuses "bad expiresAt" "t3 environment list failed: unexpected expiresAt on 11111111" b emit --repo "$W/b/repo"
links b '[]'; links a "$(link "$UB" reachable null)"; emit_a; emit_b

jq -c '.t3.provider_instances=([range(49)|"p\(.+100)"])' "$W/b.json" > "$W/v.json"
jq -c '.t3.provider_instances=[]' "$W/a.json" > "$W/v2.json"
run a compare --local "$W/v2.json" "$W/v.json"
contains "provider ids" "$OUT" "MISSING      t3.provider_instances  49 ids absent on overlord: p100, p101, p102 and 46 more"
contains "provider count" "$OUT" "1 of 6 items differ"
jq -c '.t3=null' "$W/b.json" > "$W/v.json"
run a compare --local "$W/a.json" "$W/v.json"
contains "one-sided t3" "$OUT" "MISSING      t3  T3 Code absent on mac-mini"
jq -c '.t3=null' "$W/a.json" > "$W/v2.json"
run a compare --local "$W/v2.json" "$W/v.json"
check "no t3 rc" "$RC" 0
check "no t3 output" "$OUT" "INFO         t3  T3 Code absent on both stations
policy parity: OK, 3 items match on overlord and mac-mini"

stub() { printf '#!/usr/bin/env bash\n%s\n' "$1" > "$W/a/bin/t3"; chmod +x "$W/a/bin/t3"; }
probe_case() {
    local variant="$1" name="$2" msg="$3" verb started took
    case "$variant" in
        timeout) XPATH="$W/a/bin:$W/to:$T" ;;
        gtimeout) XPATH="$W/a/bin:$W/gto:$T" ;;
        *) XPATH="$W/a/bin:$T" ;;
    esac
    [ "$name" = "no t3" ] && XPATH="${XPATH#*:}"
    for verb in emit t3-links; do
        started=$SECONDS
        refuses "$variant $name $verb" "t3 environment list failed: $msg" a "$verb"
        took=$((SECONDS - started))
        [ "$took" -le 12 ]; check "$variant $name $verb within 12s" "$?" 0
    done
    XPATH=""
}
for variant in timeout gtimeout neither; do
    stub 'exit 1'; probe_case "$variant" "exit" "exit 1"
    stub 'echo "{}"'; probe_case "$variant" "non-array" "output is not a JSON array"
    probe_case "$variant" "no t3" "t3 not on PATH"
    stub 'sleep 30'; probe_case "$variant" "hang" "timed out after 10s"
    stub 'trap "" TERM; sleep 30'; probe_case "$variant" "ignores TERM" "timed out after 10s"
    stub '( trap "" TERM; echo $BASHPID > "$HOME/pid"; while :; do sleep 1; printf " "; done ) & echo "[]"; exit 0'
    probe_case "$variant" "lingering descendant" "timed out after 10s"
    kill -0 "$(cat "$W/a/pid")" 2>/dev/null; check "$variant descendant gone" "$?" 1
    stub 'printf "[{\"environmentId\":\"x\","; ( sleep 0.3; printf "\"status\":\"reachable\"}]" ) & exit 0'
    case "$variant" in
        timeout) XPATH="$W/a/bin:$W/to:$T" ;;
        gtimeout) XPATH="$W/a/bin:$W/gto:$T" ;;
        *) XPATH="$W/a/bin:$T" ;;
    esac
    run a t3-links; check "$variant late output rc" "$RC" 0
    check "$variant late output" "$OUT" '[{"environment_id":"x","status":"reachable","expires_at":null}]'
    run a emit --repo "$W/a/repo"
    check "$variant late output emit" "$(printf '%s' "$OUT" | jq -c .t3.links)" '[{"environment_id":"x","status":"reachable","expires_at":null}]'
    XPATH=""
done
stub 'cat "$HOME/links.json"'
printf 'junk\n' > "$W/a/.t3/userdata/environment-id"
refuses "bad environment-id" "T3 environment-id malformed: $W/a/.t3/userdata/environment-id" a emit --repo "$W/a/repo"
printf '%s\n' "$UA" > "$W/a/.t3/userdata/environment-id"

SRV='{"type":"stdio","command":"run","args":["MCP-ARG","b"],"env":{"K":"MCP-ENV"},"headers":{"H":"MCP-HDR"},"url":"MCP-URL","oauth":{"c":"MCP-OAUTH"}}'
pair() {
    jq -nc --arg id "$1" --arg at "$(utc "${2:-$NOW}")" --argjson srv "$SRV" '
      {environment:{requested:$id,captured_at:$at,result:{environmentId:$id,serverVersion:"1.0",label:"x",preferences:{
          newWorktreesStartFromOrigin:true,enableProviderUpdateChecks:false,defaultThreadEnvMode:"worktree",
          backgroundActivity:{profile:"balanced"},
          sourceControlWritingStyle:{mode:"custom",followChangeRequestTemplates:null,customInstructions:"M1-MARKER write plainly",truncated:false}}}},
       mcp_servers:{requested:$id,captured_at:$at,result:{servers:{one:$srv}}}}'
}
reduce() { printf '%s' "$2" | { run a t3-reduce --station "$1"; printf '%s' "$OUT" > "$W/out"; printf '%s' "$RC" > "$W/rc"; }; OUT="$(cat "$W/out")"; RC="$(cat "$W/rc")"; ERR="$(cat "$W/err")"; }
before="$(snap a)"
reduce overlord "$(pair "$UA")"
check "reduce rc" "$RC" 0; one_doc "$OUT"; check "reduce one document" "$?" 0
lacks "reduce hides markers" "$OUT$ERR" "M1-MARKER"
lacks "reduce hides mcp" "$OUT$ERR" "MCP-"
check "reduce keys" "$(printf '%s' "$OUT" | jq -c 'keys_unsorted')" '["v","station_id","environment_id","read_at","server_version","preferences","machine_local","unclassified","mcp"]'
check "instruction digest" "$(printf '%s' "$OUT" | jq -r .preferences.sourceControlWritingStyle.customInstructions_sha256)" 65d562a533bc921e700d2b234ce54fc53de5c12f75218600b07381a018404674
check "server digest" "$(printf '%s' "$OUT" | jq -r .mcp.one)" 8f08be3fbde6bf8fb08ab34fe4e1d9a938c7cf36b3519e8d53a5b0d7adfce9b3
check "no unclassified" "$(printf '%s' "$OUT" | jq -c .unclassified)" '[]'
check "reduce writes nothing" "$(snap a)" "$before"
printf '%s\n' "$OUT" > "$W/L.json"
reduce mac-mini "$(pair "$UB")"; printf '%s\n' "$OUT" > "$W/R.json"

for path in preferences.extra preferences.sourceControlWritingStyle.extra preferences.backgroundActivity.extra; do
    reduce mac-mini "$(pair "$UB" | jq -c ".environment.result.$path=1")"
    check "unclassified $path" "$(printf '%s' "$OUT" | jq -c .unclassified)" "[\"$path\"]"
done
reduce mac-mini "$(pair "$UB" | jq -c '.environment.result.preferences.newWorktreesStartFromOrigin=null')"
check "null kept" "$(printf '%s' "$OUT" | jq -c '.preferences|.newWorktreesStartFromOrigin')" null
reduce mac-mini "$(pair "$UB" | jq -c 'del(.environment.result.preferences.newWorktreesStartFromOrigin)')"
check "absent omitted" "$(printf '%s' "$OUT" | jq -c '.preferences|has("newWorktreesStartFromOrigin")')" false

bad_pair() {
    reduce mac-mini "$(pair "$UB" | jq -c "$2")"
    check "refuse $1 rc" "$RC" 2
    check "refuse $1 stdout" "$OUT" ""
    contains "refuse $1 message" "$ERR" "$3"
}
P=.environment.result.preferences
bad_pair truncated "$P.sourceControlWritingStyle.truncated=true" "customInstructions truncated on mac-mini; compare in T3 settings"
bad_pair "truncated absent" "del($P.sourceControlWritingStyle.truncated)" "truncated is absent or not a boolean"
bad_pair "truncated string" "$P.sourceControlWritingStyle.truncated=\"no\"" "truncated is absent or not a boolean"
bad_pair "wrong type" "$P.newWorktreesStartFromOrigin=\"yes\"" "newWorktreesStartFromOrigin has the wrong type"
bad_pair "no environmentId" 'del(.environment.result.environmentId)' "missing environmentId"
bad_pair "no servers" 'del(.mcp_servers.result.servers)' "servers is missing or not an object"
bad_pair "servers array" '.mcp_servers.result.servers=[]' "servers is missing or not an object"
bad_pair "missing part" 'del(.mcp_servers)' "a part is missing"
bad_pair "copied reply" ".mcp_servers.requested=\"$UA\"" "different environments"
bad_pair "swapped result" ".environment.result.environmentId=\"$UA\"" "not the requested one"
bad_pair "future" ".environment.captured_at=\"$(utc $((NOW + 600)))\"" "malformed or in the future"
reduce mac-mini "$(pair "$UB" | jq -c '.mcp_servers.result.servers={}')"; check "empty servers ok" "$RC" 0

emit_b; cp "$W/b.json" "$W/pol.json"
GEN="$W/a/state/peer-generation.json"
publish() { run a t3-publish "$W/pol.json" "$W/L.json" "$W/R.json"; }
publish
check "publish rc" "$RC" 0
check "publish line" "$OUT" "published $GEN (overlord and mac-mini, oldest read 0h ago)"
check "publish labels" "$(jq -r '"\(.local_station) \(.peer_station)"' "$GEN")" "overlord mac-mini"
run a t3-compare
check "clean t3 compare rc" "$RC" 0
check "clean t3 compare output" "$OUT" "t3 parity: OK, 8 items match on overlord and mac-mini"
cp "$GEN" "$W/good.json"

kept() { cmp -s "$GEN" "$W/good.json"; check "$1 keeps generation" "$?" 0; }
both() {
    local name="$1" msg="$2"
    refuses "publish $name" "$msg" a t3-publish "$W/pol.json" "$W/L.json" "$W/R.json"
    refuses "compare $name" "$msg" a t3-compare
    kept "$name"
}
refuses "mislabeled copy" "both envelopes describe 11111111" a t3-publish "$W/pol.json" "$W/L.json" <(jq -c '.station_id="mac-mini"' "$W/L.json")
printf '%s\n' "$UC" > "$W/a/.t3/userdata/environment-id"
both "local id moved" "the local envelope environment_id is not this station's T3 id"
printf '%s\n' "$UA" > "$W/a/.t3/userdata/environment-id"
cp "$W/a/.himmel/config.json" "$W/cfg.bak"
jqi "$W/a/.himmel/config.json" ".station.peer.t3_environment_id=\"$UC\""
both "peer id moved" "the peer envelope environment_id is not the configured peer T3 id"
jqi "$W/a/.himmel/config.json" 'del(.station.peer)'
both "no peer" "no peer configured (.station.peer)"
cp "$W/cfg.bak" "$W/a/.himmel/config.json"
printf 'junk\n' > "$W/a/.t3/userdata/environment-id"
both "bad binding" "T3 environment-id malformed: $W/a/.t3/userdata/environment-id"
printf '%s\n' "$UA" > "$W/a/.t3/userdata/environment-id"

fault() {
    local name="$1" file="$2" edit="$3" path="$4" msg="$5"
    cp "$W/$file" "$W/keep"; jqi "$W/$file" "$edit"
    refuses "publish $name" "$msg" a t3-publish "$W/pol.json" "$W/L.json" "$W/R.json"
    cp "$W/keep" "$W/$file"
    jq -c "$path" "$W/good.json" > "$W/copy.json"
    refuses "copy $name" "$msg" a t3-compare "$W/copy.json"
    kept "$name"
}
fault "peer t3 id" pol.json ".t3.environment_id=\"$UC\"" ".peer_policy.t3.environment_id=\"$UC\"" "the peer envelope environment_id is not the peer policy's T3 id"
fault "local station" L.json '.station_id="other"' '.envelopes.local.station_id="other"' "the local envelope station_id is not the local station"
fault "peer station" R.json '.station_id="other"' '.envelopes.peer.station_id="other"' "the peer envelope station_id is not the configured peer"
fault "foreign policy" pol.json '.station_id="other"' '.peer_policy.station_id="other"' "the peer policy is not from the configured peer"
fault "policy v1" pol.json '.v=1' '.peer_policy.v=1' "peer policy format v1 not supported"
fault "bad read_at" R.json '.read_at="yesterday"' '.envelopes.peer.read_at="yesterday"' "the peer envelope read_at is malformed"
fault "future read_at" R.json ".read_at=\"$(utc $((NOW + 600)))\"" ".envelopes.peer.read_at=\"$(utc $((NOW + 600)))\"" "the peer envelope read_at is in the future"
fault "raw truncated" L.json '.truncated=false' '.envelopes.local.truncated=false' "generation malformed: the local envelope has the wrong shape"
refuses "swapped envelopes" "the local envelope station_id is not the local station" a t3-publish "$W/pol.json" "$W/R.json" "$W/L.json"
for label in local_station peer_station; do
    jq -c ".$label=\"other\"" "$W/good.json" > "$W/copy.json"
    run a t3-compare "$W/copy.json"; check "$label rc" "$RC" 2; contains "$label named" "$ERR" "$label does not name"
done
refuses "generation missing" "generation missing: $W/none" a t3-compare "$W/none"
echo '{' > "$W/copy.json"; refuses "generation junk" "generation malformed: not JSON" a t3-compare "$W/copy.json"
jq -c '.v=2' "$W/good.json" > "$W/copy.json"; refuses "generation v2" "generation format v2 not supported" a t3-compare "$W/copy.json"

for part in ".peer_policy|policy|mac-mini|pol.json" ".envelopes.local|preferences|overlord|L.json" ".envelopes.peer|preferences|mac-mini|R.json"; do
    IFS='|' read -r at kind who file <<< "$part"
    old="$(utc $((NOW - 86401)))"; edge="$(utc $((NOW - 86400)))"
    cp "$W/$file" "$W/keep"; jqi "$W/$file" ".read_at=\"$old\""
    publish; check "stale $kind $who publish rc" "$RC" 2; contains "stale $kind $who publish" "$ERR" "stale input: $kind on $who"; kept "stale $kind $who"
    jqi "$W/$file" ".read_at=\"$edge\""; publish; check "edge $kind $who publishes" "$RC" 0
    cp "$W/keep" "$W/$file"; cp "$W/good.json" "$GEN"
    jq -c "$at.read_at=\"$old\" | .envelopes.peer.preferences.enableProviderUpdateChecks=true" "$W/good.json" > "$W/copy.json"
    run a t3-compare --apply-plan --reference overlord "$W/copy.json"
    check "stale $kind $who compare" "$OUT" "STALE        t3.envelope  $kind on $who read 24h ago
refresh with: the chief runs the peer fetch (docs/internals/enforcement.md)
t3 parity: stale, overlord and mac-mini not compared"
    check "stale $kind $who rc" "$RC" 3
done

field() {
    jq -c "$2" "$W/good.json" > "$W/copy.json"
    run a t3-compare "$W/copy.json"
    check "field $1 rc" "$RC" 1
    contains "field $1 line" "$OUT" "$3"
    contains "field $1 count" "$OUT" "t3 parity: 1 of ${4:-8} items differ"
}
E=.envelopes.peer; EP=.envelopes.peer.preferences
field serverVersion "$E.server_version=\"2.0\"" "DIFFERS      serverVersion"
field worktrees "$EP.newWorktreesStartFromOrigin=false" "DIFFERS      newWorktreesStartFromOrigin"
field updates "$EP.enableProviderUpdateChecks=true" "DIFFERS      enableProviderUpdateChecks"
field envmode "$EP.defaultThreadEnvMode=\"local\"" "DIFFERS      defaultThreadEnvMode"
field "envmode absent" "del($EP.defaultThreadEnvMode)" "MISSING      defaultThreadEnvMode  absent on mac-mini"
field mode "$EP.sourceControlWritingStyle.mode=\"repo_conventions\"" "DIFFERS      sourceControlWritingStyle.mode"
field templates "$EP.sourceControlWritingStyle.followChangeRequestTemplates=false" "DIFFERS      sourceControlWritingStyle.followChangeRequestTemplates"
field instructions "$EP.sourceControlWritingStyle.customInstructions_sha256=\"abcdef0123\"" "(sha 65d562a5, abcdef01)"
field "mcp extra" "$E.mcp.two=\"abc\"" "MISSING      mcp.two  absent on overlord" 9
field "mcp changed" "$E.mcp.one=\"abc\"" "DIFFERS      mcp.one"
field unclassified "$E.unclassified=[\"preferences.extra\"]" "UNCLASSIFIED preferences.extra  on mac-mini" 9
jq -c "$E.machine_local={\"backgroundActivity.profile\":\"eco\"}" "$W/good.json" > "$W/copy.json"
run a t3-compare "$W/copy.json"
check "profile only" "$OUT" "INFO         backgroundActivity.profile  machine-local: overlord balanced, mac-mini eco
t3 parity: OK, 8 items match on overlord and mac-mini"

jq -c "$EP.newWorktreesStartFromOrigin=false | $EP.sourceControlWritingStyle.customInstructions_sha256=\"abcdef0123456789\" | $E.server_version=\"2.0\" | $E.mcp.one=\"abc\" | del(.envelopes.local.preferences.defaultThreadEnvMode)" "$W/good.json" > "$W/copy.json"
before="$(snap a)"
run a t3-compare --apply-plan --reference overlord "$W/copy.json"
check "apply rc" "$RC" 1
check "apply overlord lines" "$(printf '%s\n' "$OUT" | grep -E '^(apply|MANUAL)')" "apply        newWorktreesStartFromOrigin  on mac-mini (t3 22222222): t3_environment_preferences_update {\"environmentId\":\"$UB\",\"newWorktreesStartFromOrigin\":true}
MANUAL       defaultThreadEnvMode  on mac-mini: overlord has no value to send; change it in T3 settings
apply        sourceControlWritingStyle.customInstructions  on mac-mini (t3 22222222): t3_environment_preferences_update {\"environmentId\":\"$UB\",\"sourceControlWritingStyle\":{\"customInstructions\":\"<text of a fresh t3_environment_read on overlord, sha256 65d562a5…>\"}}"
contains "apply summary last" "$(printf '%s\n' "$OUT" | tail -1)" "t3 parity: 5 of 8 items differ"
check "apply writes nothing" "$(snap a)" "$before"
run a t3-compare --apply-plan --reference mac-mini "$W/copy.json"
check "apply mac-mini count" "$(printf '%s\n' "$OUT" | grep -c '^apply ')" 3
lacks "apply mac-mini no manual" "$OUT" "MANUAL"
contains "apply mac-mini enum" "$OUT" "{\"environmentId\":\"$UA\",\"defaultThreadEnvMode\":\"worktree\"}"
contains "apply mac-mini bool" "$OUT" "{\"environmentId\":\"$UA\",\"newWorktreesStartFromOrigin\":false}"
lacks "apply hides markers" "$OUT$ERR" "M1-MARKER"
jq -c "$E.server_version=\"2.0\"" "$W/good.json" > "$W/copy.json"
run a t3-compare --apply-plan --reference overlord "$W/copy.json"; lacks "version only, no apply" "$OUT" "apply "
jq -c "$E.unclassified=[\"preferences.extra\"] | $EP.newWorktreesStartFromOrigin=false" "$W/good.json" > "$W/copy.json"
run a t3-compare --apply-plan --reference overlord "$W/copy.json"
lacks "withheld, no apply" "$OUT" "apply        "
contains "withheld hint" "$OUT" "apply plan withheld: classify the UNCLASSIFIED items first"
refuses "no reference" "--apply-plan needs --reference" a t3-compare --apply-plan
refuses "bad reference" "--reference nobody names neither station" a t3-compare --apply-plan --reference nobody

if [ "$fails" -eq 0 ]; then echo "PASS: policy-parity"; else echo "FAIL: $fails check(s)"; exit 1; fi
