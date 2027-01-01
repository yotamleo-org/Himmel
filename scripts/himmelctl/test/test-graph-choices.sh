#!/usr/bin/env bash
# shellcheck disable=SC2015  # A && pass || fail is the test-assert idiom (pass and fail always return 0)
set -u
repo_root=$(git rev-parse --show-toplevel)
# shellcheck disable=SC1091
. "$repo_root/scripts/himmelctl/test/_hermetic-home.sh"
GC="$repo_root/scripts/himmelctl/lib/graph-choices.js"
command -v node >/dev/null 2>&1 || { echo "FAIL: node required" >&2; exit 1; }
FAILS=0
pass() { echo "  ok: $1"; }
fail() { echo "  FAIL: $1"; FAILS=$((FAILS + 1)); }
[ -f "$GC" ] || { echo "FAIL: $GC not found"; exit 1; }

WS="$(mktemp -d -t graph-choices-test.XXXXXX)" || exit 1; trap 'chmod -R u+rwx "$WS" 2>/dev/null; rm -rf "$WS"' EXIT
WS="$(cd "$WS" && pwd -P)" || exit 1
unset HIMMEL_LUNA_CONFIG_PATH XDG_DATA_HOME

fresh_home() {
    H="$WS/$1"; mkdir -p "$H/.himmel"
    export HOME="$H" USERPROFILE="$H" HIMMEL_CONFIG_DIR="$H/.himmel" HIMMEL_CONFIG_AUDIT_DIR="$H/.himmel/state/config-audit"
    export HIMMEL_API_CREDIT_CONFIG="$WS/no-roster.json"
    export HIMMELCTL_CACHE_DIR="$H/cache"; mkdir -p "$HIMMELCTL_CACHE_DIR"; : > "$HIMMELCTL_CACHE_DIR/.env"
}
cfg() { printf '%s\n' "$1" > "$HOME/.himmel/config.json"; }
gc() { node "$GC" "$@"; }
cause() { node -e 'process.stdout.write(require(process.argv[1]).readStation().cause)' "$GC"; }
expect_eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$3', got '$2')"; fi; }
has() { case "$2" in *"$3"*) pass "$1" ;; *) fail "$1 (missing '$3' in: $2)" ;; esac; }
hasnt() { case "$2" in *"$3"*) fail "$1 (found '$3' in: $2)" ;; *) pass "$1" ;; esac; }
mkrepo() { mkdir -p "$1/.git"; }

echo "C1: role for true, false, no file"
fresh_home c1a; cfg '{"graphify":{"semantic_api_ok":true}}'; expect_eq "C1 semantic_api_ok true reads publisher" "$(gc role)" publisher
fresh_home c1b; cfg '{"graphify":{"semantic_api_ok":false}}'; expect_eq "C1 semantic_api_ok false reads adopter" "$(gc role)" adopter
fresh_home c1c; expect_eq "C1 no file reads adopter" "$(gc role)" adopter
fresh_home c1d; rmdir "$HOME/.himmel"; expect_eq "C1 no ~/.himmel reads adopter" "$(gc role)" adopter

echo "C2: unreadable shapes; a bad vm section leaves publisher"
fresh_home c2a; printf '{"graphify":{"semantic_api_ok":true}}\n' > "$WS/c2a-real.json"; ln -s "$WS/c2a-real.json" "$HOME/.himmel/config.json"
expect_eq "C2 symlinked config.json reads unreadable" "$(gc role)" unreadable
fresh_home c2b; mkdir -p "$WS/c2b-real"; printf '{}\n' > "$WS/c2b-real/config.json"; rm -rf "$HOME/.himmel"; ln -s "$WS/c2b-real" "$HOME/.himmel"
export HIMMEL_CONFIG_DIR="$HOME/.himmel"
expect_eq "C2 symlinked ~/.himmel reads unreadable" "$(gc role)" unreadable
fresh_home c2c; cfg 'not json {'; expect_eq "C2 non-JSON reads unreadable" "$(gc role)" unreadable
fresh_home c2d; : > "$HOME/.himmel/config.json"; expect_eq "C2 empty reads unreadable" "$(gc role)" unreadable
fresh_home c2e; cfg '{"graphify":"on"}'; expect_eq "C2 a graphify string reads unreadable" "$(gc role)" unreadable
fresh_home c2f; cfg '[1,2]'; expect_eq "C2 a JSON array reads unreadable" "$(gc role)" unreadable
fresh_home c2g; cfg '{"vm":"broken","graphify":{"semantic_api_ok":true}}'; expect_eq "C2 a bad vm section with the key true reads publisher" "$(gc role)" publisher
fresh_home c2h; cfg '{}'; chmod 000 "$HOME"
if ls "$HOME/.himmel" >/dev/null 2>&1; then echo "  SKIP: C2 an unsearchable HOME (this user reads mode 000)"
else expect_eq "C2 a station dir that cannot be stat'ed reads unreadable, never adopter" "$(gc role)" unreadable; fi
chmod 700 "$HOME"

echo "C3: invalid stores, all or nothing, no value echoed"
for doc in \
  '{"version":1,"corpora":[],"primary":"auto"}' \
  '{"version":1,"corpora":[],"primary":"sk-ant-planted-c3"}' \
  '{"version":1,"corpora":[],"primary":"A","fallbacks":["A"],"max_usd_per_pass":5}' \
  '{"version":1,"corpora":[],"primary":"none","fallbacks":["subscription"]}'; do
    fresh_home c3; cfg "{\"graphify\":{\"choices\":$doc}}"
    out="$(gc route)"; st="$(gc route --state)"
    expect_eq "C3 $(printf '%s' "$doc" | cut -c1-60) reads invalid" "$st" invalid
    hasnt "C3 no planted value in route output" "$out" "sk-ant"
done

echo "C4: a partly valid document never applies"
fresh_home c4; mkrepo "$WS/c4-repo"
cfg "{\"graphify\":{\"choices\":{\"version\":1,\"corpora\":[{\"name\":\"good\",\"root\":\"$WS/c4-repo\"},{\"name\":\".bad\",\"root\":\"$WS/c4-repo\"}],\"primary\":\"subscription\"}}}"
expect_eq "C4 one bad corpus makes the whole store invalid" "$(gc route --state)" invalid
expect_eq "C4 the good corpus is not listed" "$(gc listed "$WS/c4-repo"; echo $?)" 1

echo "C6: route on no file reads default"
fresh_home c6; out="$(gc route)"
expect_eq "C6 state default, order subscription, no corpora" "$out" '{"state":"default","corpora":[],"order":["subscription"],"max_usd_per_pass":null,"errors":[]}'

echo "C6b: corpora and no primary is default; fallbacks and no primary is invalid"
fresh_home c6b; mkrepo "$WS/c6b-repo"
cfg "{\"graphify\":{\"choices\":{\"version\":1,\"corpora\":[{\"name\":\"r\",\"root\":\"$WS/c6b-repo\"}]}}}"
expect_eq "C6b corpora, no primary reads default" "$(gc route --state)" default
has "C6b its order is the subscription" "$(gc route)" '"order":["subscription"]'
cfg '{"graphify":{"choices":{"version":1,"corpora":[],"fallbacks":["subscription"]}}}'
expect_eq "C6b fallbacks, no primary reads invalid" "$(gc route --state)" invalid

echo "C6c: primary none reads none with an empty order"
fresh_home c6c; cfg '{"graphify":{"choices":{"version":1,"corpora":[],"primary":"none"}}}'
expect_eq "C6c state none" "$(gc route --state)" none
has "C6c empty order" "$(gc route)" '"order":[]'

echo "C6d: route --state prints the one word for each state"
fresh_home c6d1; expect_eq "C6d default" "$(gc route --state)" default
fresh_home c6d2; cfg '{"graphify":{"choices":{"version":1,"primary":"none"}}}'; expect_eq "C6d none" "$(gc route --state)" none
fresh_home c6d3; cfg '{"graphify":{"choices":{"version":1,"primary":"subscription"}}}'; expect_eq "C6d set" "$(gc route --state)" set
fresh_home c6d4; cfg '{"graphify":{"choices":{"version":1,"primary":"auto"}}}'; expect_eq "C6d invalid" "$(gc route --state)" invalid
fresh_home c6d5; cfg 'nope'; expect_eq "C6d unreadable" "$(gc route --state)" unreadable

echo "C7: listed matches a root reached through a symlinked parent"
fresh_home c7; mkrepo "$WS/c7-real/repo"; ln -s "$WS/c7-real" "$WS/c7-link"
cfg "{\"graphify\":{\"choices\":{\"version\":1,\"corpora\":[{\"name\":\"repo\",\"root\":\"$WS/c7-real/repo\"}],\"primary\":\"none\"}}}"
gc listed "$WS/c7-link/repo" && pass "C7 listed through the symlinked parent" || fail "C7 listed missed the symlinked path"
mkrepo "$WS/c7-other"
gc listed "$WS/c7-other" && fail "C7 an unlisted root reads listed" || pass "C7 an unlisted root is not listed"

echo "C8: the cap"
fresh_home c8; cfg '{"graphify":{"choices":{"version":1,"primary":"subscription","fallbacks":["A"]}}}'
expect_eq "C8 cap missing with a letter in fallbacks is invalid" "$(gc route --state)" invalid
cfg '{"graphify":{"choices":{"version":1,"primary":"A","max_usd_per_pass":0.1}}}'
expect_eq "C8 cap under 0.25 is invalid" "$(gc route --state)" invalid

echo "C11: a name of . or .. is refused"
fresh_home c11
for n in . ..; do
    cfg "{\"graphify\":{\"choices\":{\"version\":1,\"corpora\":[{\"name\":\"$n\",\"root\":\"$WS/c7-other\"}],\"primary\":\"none\"}}}"
    expect_eq "C11 name '$n' is invalid" "$(gc route --state)" invalid
done

echo "C12: a missing root leaves route valid"
fresh_home c12; cfg "{\"graphify\":{\"choices\":{\"version\":1,\"corpora\":[{\"name\":\"gone\",\"root\":\"$WS/c12-gone\"}],\"primary\":\"none\"}}}"
expect_eq "C12 route stays none" "$(gc route --state)" none

echo "C19: every unreadable shape reads its own cause word"
fresh_home c19a; printf '{}\n' > "$WS/c19a.json"; ln -s "$WS/c19a.json" "$HOME/.himmel/config.json"
expect_eq "C19 a symlinked config.json" "$(cause)" symlink
fresh_home c19b; mkdir -p "$WS/c19b"; printf '{}\n' > "$WS/c19b/config.json"; rm -rf "$HOME/.himmel"; ln -s "$WS/c19b" "$HOME/.himmel"
expect_eq "C19 a symlinked ~/.himmel" "$(cause)" symlink
fresh_home c19c; cfg '{}'; chmod 000 "$HOME/.himmel/config.json"
if [ -r "$HOME/.himmel/config.json" ]; then echo "  SKIP: C19 mode 000 (this user reads mode 000)"
else expect_eq "C19 a file at mode 000" "$(cause)" mode; fi
chmod 600 "$HOME/.himmel/config.json"
fresh_home c19d; cfg 'not json'; expect_eq "C19 no JSON" "$(cause)" not-json
fresh_home c19e; : > "$HOME/.himmel/config.json"; expect_eq "C19 an empty file" "$(cause)" empty
fresh_home c19f; cfg '{"graphify":"on"}'; expect_eq "C19 a graphify string" "$(cause)" graphify-shape
fresh_home c19g; mkdir -p "$HOME/.himmel/config.json"; expect_eq "C19 a directory" "$(cause)" not-a-file

echo "C21: decision 780 routes over any subset of letters"
fresh_home c21; cfg '{"graphify":{"choices":{"version":1,"primary":"A","max_usd_per_pass":5}}}'
expect_eq "C21 primary A alone reads set" "$(gc route --state)" set
cfg '{"graphify":{"choices":{"version":1,"primary":"C","fallbacks":["A"],"max_usd_per_pass":5}}}'
has "C21 C then A keeps that order" "$(gc route)" '"order":["C","A"]'
cfg '{"graphify":{"choices":{"version":1,"primary":"AB","max_usd_per_pass":5}}}'
expect_eq "C21 a value that is not one capital letter is invalid" "$(gc route --state)" invalid

echo "S1b setup: a fixture .env with a planted key, and the real config-audit under its test seams"
SB="$WS/s1b"; mkdir -p "$SB"
PLANT='sk-ant-api03-planted-by-c19b'
printf 'ANTHROPIC_API_KEY=%s\n' "$PLANT" > "$SB/fixture.env"
# shellcheck disable=SC2016  # the stub body expands at its own run time
printf '#!/bin/sh\necho "$1" >> "%s/alerts.log"\n' "$SB" > "$SB/alert-stub.sh"; chmod +x "$SB/alert-stub.sh"
CA="$repo_root/scripts/lib/config-audit.sh"
sfresh() {
    fresh_home "$1"
    export HIMMEL_CONFIG_AUDIT_ENV_FILE="$SB/fixture-$1.env" HIMMEL_CONFIG_ALERT_CMD="$SB/alert-stub.sh" HIMMEL_TEST_FIXTURE=1
    export GRAPHMAP_BAT_DIR="$HOME/bat" HIMMEL_OBSERVABILITY_CONFIG="$HOME/obs.json"
    cp "$SB/fixture.env" "$HIMMEL_CONFIG_AUDIT_ENV_FILE"
    mkdir -p "$GRAPHMAP_BAT_DIR"
}
runner() { printf '#!/bin/sh\n%s bash refresh.sh\n' "$2" > "$GRAPHMAP_BAT_DIR/$1"; }
publish_runner() { runner graphmap-publish-himmel.sh 'HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=auto'; }
publisher_cfg() { cfg '{"graphify":{"semantic_api_ok":true}}'; }
watch() { bash "$CA" watch >/dev/null 2>&1; }

echo "C19b: a rename-shaped edit keeps footprint (a)"
sfresh c19b-h; publisher_cfg; publish_runner; watch
cfg '{"graphify":{"salus_ollama_cloud_ok":true}}'; : > "$SB/alerts.log"; watch
expect_eq "C19b the rename-shaped edit raises no alert" "$(wc -c < "$SB/alerts.log" | tr -d ' ')" 0
expect_eq "C19b role reads unreadable through footprint (a)" "$(gc role)" unreadable
expect_eq "C19b its cause is publisher-key-lost" "$(cause)" publisher-key-lost
sfresh c19b-i; publisher_cfg; watch; cfg '{"graphify":{"salus_ollama_cloud_ok":true}}'; watch
expect_eq "C19b the same edit with no runner reads adopter (the stated ceiling)" "$(gc role)" adopter

echo "C19c: a key-shaped file never reaches role or route"
sfresh c19c-a; printf 'sk-ant-api03-zzzz-c19c-planted-key\n' > "$HOME/.himmel/config.json"
out="$(gc role; gc route)"; hasnt "C19c a non-JSON file starting with the key prefix" "$out" "sk-ant"
sfresh c19c-b; printf 'sk-ant-api03-short' > "$HOME/.himmel/config.json"
out="$(gc role; gc route)"; hasnt "C19c a short file holding a key alone" "$out" "sk-ant"
has "C19c the file still reads unreadable" "$out" "unreadable"

echo "C22: role with no file or no key, by publisher footprint"
sfresh c22-a; publisher_cfg; publish_runner; rm -f "$HOME/.himmel/config.json"
expect_eq "C22 no file with a publish runner: unreadable" "$(gc role)" unreadable
expect_eq "C22 its cause is missing" "$(cause)" missing
printf '{}\n' > "$HOME/.himmel/config.json"
expect_eq "C22 a file lacking the key with footprint (a): publisher-key-lost" "$(cause)" publisher-key-lost
cfg '{"graphify":{"semantic_api_ok":false}}'; expect_eq "C22 a present false with footprint (a): publisher-key-lost" "$(cause)" publisher-key-lost
cfg '{"graphify":{"semantic_api_ok":"true"}}'; expect_eq "C22 a present \"true\" string with footprint (a): graphify-shape" "$(cause)" graphify-shape
sfresh c22-c; cfg '{}'; runner graphmap-publish-himmel.sh 'HIMMEL_GRAPHIFY_SEMANTIC=skip'; rm -f "$HOME/.himmel/config.json"
expect_eq "C22 a publish runner with no API lane is no footprint" "$(gc role)" adopter
sfresh c22-d; publisher_cfg; watch; rm -f "$HOME/.himmel/config.json"
expect_eq "C22 only a real watch.json whose baseline held true: unreadable" "$(gc role)" unreadable
sfresh c22-e; cfg '{"graphify":{"semantic_api_ok":false}}'; watch; cfg '{}'
expect_eq "C22 a baseline that held false, then the key removed: adopter, no footprint" "$(gc role)" adopter
sfresh c22-f; expect_eq "C22 no file and no footprint: adopter" "$(gc role)" adopter

echo "C22: the runner directory"
sfresh c22-g; publisher_cfg; publish_runner; mkdir -p "$HOME/.claude/graphmap-cadence"; mv "$GRAPHMAP_BAT_DIR/graphmap-publish-himmel.sh" "$HOME/.claude/graphmap-cadence/"
rm -f "$HOME/.himmel/config.json"
expect_eq "C22 a runner under the default dir is not footprint while GRAPHMAP_BAT_DIR is set" "$(gc role)" adopter
unset GRAPHMAP_BAT_DIR
expect_eq "C22 with GRAPHMAP_BAT_DIR unset the default dir counts" "$(gc role)" unreadable

echo
if [ "$FAILS" -eq 0 ]; then echo "test-graph-choices: all passed"; exit 0; fi
echo "test-graph-choices: $FAILS FAILURES"; exit 1
