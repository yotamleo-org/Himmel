#!/usr/bin/env bash
# evidence: an author's pushback on a review finding is recorded only with a concrete counter-proof (a file:line citation or a cmd: command); a hand-wavy or empty pushback is refused by the ledger writer and the verdict writer and writes nothing, and promote refuses a Critical or Important the author disputed on an earlier head unless a judge's signed GO at exactly the promoted head upholds the dispute, which then passes; and when a judge's GO at that head is not counted, the disposition check says so with the reason
# verify: fix
# mutate: scripts/handover/chief-kit/cr-disposition.sh::$VC_VETO}${VC_REFUSED
# not-shown: a live panel, a real pull request (https://docs.github.com/en/pull-requests) and a real judge's paper; the clear gate's judge routing is covered by test-clear-cr-marker.sh and the merge gate's pushback ruling by test-cr-disposition.sh
set -u
export HIMMEL_SECRETS_KEYRING=off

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
push pb-2 --reason "ran cmd: bash t.sh and it exits 0"; echo "   rc: $?"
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

echo "4. promote does not pass over a Critical the author disputed on an earlier head"
RR="$ROOT/scripts/cr/review-round.sh"
[ -f "$RR" ] || fail "no review-round.sh"
git init -q -b main "$w/rr" || fail "fixture repo"
git -C "$w/rr" config user.email t
git -C "$w/rr" config user.name t
printf 'a\n' > "$w/rr/f"
git -C "$w/rr" add f
git -C "$w/rr" commit -q -m a || fail "fixture commit"
printf 'b\n' >> "$w/rr/f"
git -C "$w/rr" commit -q -a -m b || fail "fixture commit"
ha=$(git -C "$w/rr" rev-parse HEAD~1)
hb=$(git -C "$w/rr" rev-parse HEAD)
git -C "$w/rr" checkout -q -b feat/p
L2="$w/rr/.git/cr-critic-scores.jsonl"
: > "$L2"
CR_LEDGER="$L2" bash "$LA" avail --branch feat/p --head "$hb" --model stub --status ok >/dev/null 2>&1 || fail "fixture avail row"
CR_LEDGER="$L2" bash "$LA" finding --branch feat/p --head "$ha" --model stub --id pb-9 --severity crit --file f --line 1 --verdict pushback --reason-code wrong --reason "scripts/cr/x.sh:42 guards it" >/dev/null 2>&1 || fail "fixture pushback row"
out4=$(cd "$w/rr" && bash "$RR" promote --branch feat/p --head "$hb" 2>&1)
rc4=$?
echo "   rc: $rc4"
[ "$rc4" -eq 3 ] || bad="$bad promote-passed-a-disputed-critical"
case "$out4" in *"still-open pb-9@"*) ;; *) bad="$bad disputed-critical-not-named-still-open" ;; esac

echo "5. a judge's signed GO at the promoted head upholds the dispute; the same paper at the earlier head does not"
git init -q "$w/anchor" || fail "fixture repo"
cp -R "$ROOT/scripts" "$w/anchor/scripts" || fail "fixture scripts copy"
export USER_SLUG=u HANDOVER_DIR="$w/handover" GH_READ_QUIET=1 GH_READ_ENV_ROOT="$HOME" HIMMEL_POLICY_FOLLOWS_HOME=1
unset HIMMEL_REPO GH_CMD GH_REPO CR_LEDGER
mkdir -p "$HOME/.config/himmel" "$w/bin" "$w/handover/u/anchor/verdicts/J1" || fail "fixture folders"
printf '%s\n' 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef > "$HOME/.config/himmel/go-hmac.key"
printf '#!/usr/bin/env bash\ncase "$*" in "pr list --head feat/p --state open --json number"*) exit 0 ;; esac\nexit 1\n' > "$w/bin/gh"
chmod +x "$w/bin/gh"
export PATH="$w/bin:$PATH"
paper="$w/handover/u/anchor/verdicts/J1/judge.md"
ruled_at() {
    local mac
    # shellcheck disable=SC2016
    printf '# VERDICT J1 - judge\n\nwriter-session: native-fixture\nwritten-at: 2026-12-24T01:00:00Z\n\n## Verdict\n\n**GO** for head `%s`.\n\nbranch: feat/p\nmodel: claude-opus-5-5\neffort: high\n\npb-9@%s pushback-upheld\n\n## Evidence checked\n\ne\n' "$1" "$ha" > "$paper"
    # shellcheck disable=SC2016,SC2094
    mac=$(bash -c '. "$1"; go_verdict_mac u/anchor J1 judge' _ "$w/anchor/scripts/lib/go-gate.sh" < "$paper") || fail "fixture signature" # read-sink-ok: this script's own verdict fixture
    printf 'mac: %s\n' "$mac" >> "$paper"
    out5=$(cd "$w/rr" && bash "$w/anchor/scripts/cr/review-round.sh" promote --branch feat/p --head "$hb" 2>&1)
    rc5=$?
}
ruled_at "$ha"
echo "   rc at the earlier head: $rc5"
[ "$rc5" -eq 3 ] || bad="$bad paper-at-the-earlier-head-accepted"
ruled_at "$hb"
echo "   rc at the promoted head: $rc5"
[ "$rc5" -eq 0 ] || bad="$bad upheld-dispute-still-refused"
case "$out5" in *"upheld by judge J1"*) ;; *) bad="$bad upholding-judge-not-named" ;; esac

echo "6. a GO paper the gate does not count: the disposition check says so, with the gate's reason"
sed '/^mac: /d' "$paper" > "$w/unsigned" || fail "fixture unsigned paper"
cp "$w/unsigned" "$paper" || fail "fixture unsigned paper"
out6=$(cd "$w/rr" && bash "$w/anchor/scripts/handover/chief-kit/cr-disposition.sh" ruled branch:feat/p "$hb" "pb-9@$ha" 2>&1)
rc6=$?
echo "   rc: $rc6"
[ "$rc6" -eq 1 ] || bad="$bad unsigned-go-counted"
case "$out6" in *"GO at this head was not counted: "*"carries no valid mac"*) ;; *) bad="$bad refusal-reason-not-said" ;; esac

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
