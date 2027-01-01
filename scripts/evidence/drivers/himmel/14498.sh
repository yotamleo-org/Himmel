#!/usr/bin/env bash
# evidence: a signed reader record hashed with short ids of length 10 is accepted in a repository whose default length is 11, and a record whose diff differs is still refused
# verify: fix
# mutate: scripts/cr/floor-provenance.sh::got=$(git -c core.abbrev=10 diff
# not-shown: a live headless floor review (https://docs.claude.com/en/docs/claude-code/headless), whose record is signed here by the reader's own signer from a fixture dispatch row
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

tree="$PWD"
[ -f "$tree/scripts/cr/floor-provenance.sh" ] || fail "run this driver from the repository root"
w="$(mktemp -d "${TMPDIR:?}/ev-14498.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
r="$w/repo"; o="$w/origin.git"; h="$w/h"
mkdir -p "$r" "$h" || fail "fixture dirs"
export HOME="$h" CR_FLOOR_KEY_DIR="$w/keys"
export GIT_CONFIG_GLOBAL="$w/gitconfig" GIT_CONFIG_NOSYSTEM="1"

git init -q --bare -b main "$o" || fail "fixture origin"
git init -q -b main "$r" || fail "fixture repo"
cd "$r" || fail "enter fixture"
step() { "$@" || fail "fixture step: $*"; }
step git config user.email t
step git config user.name t
step git config commit.gpgsign false
step git config core.abbrev 11
printf 'a\n' > a.txt
step git add -A
step git commit -qm base
step git remote add origin "$o"
step git push -q origin main
step git fetch -q origin
step git checkout -qb feat/x
printf 'b\n' >> a.txt
step git commit -qam work
head="$(git rev-parse HEAD)"
base="$(git rev-parse main)"

mkdir -p .git/cr-floor || fail "record dir"
node "$tree/scripts/handover/claude-floor.mjs" init-key > "$w/init.out" 2>&1 || fail "floor key init"
hash="$(git -c core.abbrev=10 diff --no-color --no-ext-diff "$base...$head" | git hash-object --stdin)"
printf '{"id":"d-1","status":"completed","outcome":{"is_error":false,"session_id":"s-1"}}\n' > "$w/row.json"
record() {
    printf '{"schema":2,"head":"%s","base":"%s","diff_hash":"%s","session_id":"s-1","dispatch_id":"d-1","model":"claude-floor","family":"claude","same_model":true,"context_free":true,"findings":[]}\n' "$head" "$base" "$1" > "$w/art.json"
    node "$tree/scripts/handover/claude-floor.mjs" sign "$w/art.json" "$w/row.json" > ".git/cr-floor/$head.json" || fail "signing the reader record"
}
check() {
    out="$(bash "$tree/scripts/cr/floor-provenance.sh" --git-dir "$r/.git" --head "$head" 2>&1)"; rc=$?
    echo "   check exit $rc"
    case "$out" in *"does not match the diff"*) echo "   check says: does not match the diff" ;; esac
}

echo "the repository's default short id length is 11"
echo "1. a record hashed with length 10"
record "$hash"
check
[ "$rc" -eq 0 ] || fail "the length-10 record was refused (rc $rc)"

echo "2. a record whose diff differs"
record 0000000000000000000000000000000000000000
check
[ "$rc" -eq 1 ] || fail "a differing record was not refused (rc $rc)"

echo "EVIDENCE-CLAIM holds"
exit 0
