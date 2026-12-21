#!/usr/bin/env bash
# evidence: an author's pushback on a review finding is recorded only with a concrete counter-proof (a file:line citation or a backticked command); a hand-wavy or empty pushback is refused by the ledger writer and the verdict writer and writes nothing
# verify: feature
# mutate: scripts/cr/ledger-append.sh:489
# not-shown: a live panel, a real pull request (https://docs.github.com/en/pull-requests) and the judge's ruling; the clear gate's judge routing is covered by test-clear-cr-marker.sh
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

ROOT="${EVIDENCE_REPO:-$(pwd)}"
LA="$ROOT/scripts/cr/ledger-append.sh"
WV="$ROOT/scripts/cr/write-verdicts.sh"
[ -f "$LA" ] && [ -f "$WV" ] || fail "run this driver from the repository root"
w="$(mktemp -d "${TMPDIR:?}/ev-13125.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
export HOME="$w/home" GIT_CONFIG_NOSYSTEM=1
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
mkdir -p "$HOME" || fail "fixture home"
L="$w/ledger.jsonl"
: > "$L"

push() {
    CR_LEDGER="$L" bash "$LA" finding --branch b --head H1 --model m --id "$1" --severity imp --file f --line 3 --verdict pushback --reason-code wrong "${@:2}" >/dev/null 2>&1
}
rows() { grep -c '"verdict":"pushback"' "$L"; }

bad=""

echo "1. a pushback citing file:line, and one citing a command, are recorded"
push pb-1 --reason "scripts/cr/x.sh:42 already guards the null case"; echo "   rc: $?"
push pb-2 --reason "ran \`bash t.sh\` and it exits 0"; echo "   rc: $?"
[ "$(rows)" = 2 ] || bad="$bad evidenced-pushback-not-recorded"

echo "2. a hand-wavy pushback and one with no reason are refused and write nothing"
push pb-3 --reason "this is simply wrong"; rc3=$?
push pb-4; rc4=$?
echo "   rc: $rc3 $rc4"
[ "$rc3" -ne 0 ] || bad="$bad handwavy-pushback-accepted"
[ "$rc4" -ne 0 ] || bad="$bad empty-pushback-accepted"
[ "$(rows)" = 2 ] || bad="$bad refused-pushback-wrote-a-row"

echo "3. the verdict writer takes an evidenced pushback and refuses a bare one"
git init -q -b feat/x "$w/work" || fail "fixture repo"
git -C "$w/work" config user.email t
git -C "$w/work" config user.name t
git -C "$w/work" commit -q --allow-empty -m init || fail "fixture commit"
(cd "$w/work" && printf 'VERDICT [x-1] = pushback :: evidence=scripts/cr/x.sh:42 guards it\n' | bash "$WV" aggregate --branch feat/x >/dev/null 2>&1)
okrc=$?
(cd "$w/work" && printf 'VERDICT [x-2] = pushback :: evidence=this is wrong\n' | bash "$WV" aggregate --branch feat/y >/dev/null 2>&1)
badrc=$?
echo "   rc: $okrc $badrc"
[ "$okrc" -eq 0 ] || bad="$bad verdict-writer-refused-evidence"
grep -q 'x-1\] = pushback' "$w/work/.git/cr-aggregate-verdicts/feat/x" 2>/dev/null || bad="$bad verdict-writer-did-not-record-evidenced-pushback"
[ "$badrc" -ne 0 ] || bad="$bad verdict-writer-accepted-handwave"
[ ! -e "$w/work/.git/cr-aggregate-verdicts/feat/y" ] || bad="$bad verdict-writer-wrote-refused-pushback"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
