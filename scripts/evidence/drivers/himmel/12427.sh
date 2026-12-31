#!/usr/bin/env bash
# evidence: a branch whose one file drew an Important finding at three reviewed heads gets exit 10 REPEAT-STOP from the next round start, and a diff that grew from 18 to 208 lines trips the growth breaker, while 682 to 763 lines does not; judge-go on the stopped branch takes a signed GO whose writer-session is a T3 thread.
# not-shown: the promote and defer Suggestion rules, the NO-GO readers and the malformed-session refusals, which the unit suites cover
# not-shown: the live /pr-check panel that writes these rows
set -u
export HIMMEL_SECRETS_KEYRING=off

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-12427-s3.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/fh" "$w/bin"
export HOME="$w/fh" GIT_CONFIG_GLOBAL="$w/fh/.gitconfig" GIT_CONFIG_NOSYSTEM=1
unset DBUS_SESSION_BUS_ADDRESS CR_LEDGER
git config --global user.name t
git config --global user.email t
git config --global init.defaultBranch main

cat > "$w/bin/gh" <<'STUB'
#!/usr/bin/env bash
case "${2:-}" in
    'repos/{owner}/{repo}') echo main ;;
    'repos/{owner}/{repo}/compare/'*) echo ahead ;;
    *) exit 1 ;;
esac
STUB
chmod +x "$w/bin/gh"
export PATH="$w/bin:$PATH"

rr="$src/scripts/cr/review-round.sh"
la="$src/scripts/cr/ledger-append.sh"
[ -f "$rr" ] && [ -f "$la" ] || fail "setup: no review-round.sh or ledger-append.sh"

repo="$w/repo"
git init -q "$repo" || fail "setup: repo"
cd "$repo" || fail "setup: cd"
git commit -q --allow-empty -m seed || fail "setup: seed"
base="$(git rev-parse HEAD)"
grow() {
    awk -v n="$1" 'BEGIN { for (i = 1; i <= n; i++) print "line " i }' >> a.sh
    { git add a.sh && git commit -q -m "grow $1"; } || fail "setup: commit"
    h="$(git rev-parse HEAD)"
}
branch() { b="feat/$1"; git checkout -q -b "$b" "$base" || fail "setup: branch"; }
start() {
    bash "$rr" start --branch "$b" --head "$1" --base-sha "$base" >"$w/out" 2>&1
    rc=$?
    echo "   exit $rc"
    sed -n 's/\(REPEAT-STOP\|SCOPE-GROWTH BREAKER\)/\1/p' "$w/out" | sed 's#(.*)##' | cut -c1-160 | sed 's#^#   #'
}
reviewed() { bash "$la" avail --branch "$b" --head "$1" --model codex --status ok >/dev/null 2>&1 || fail "setup: avail"; }

echo "== 1. one file flagged Important at three reviewed heads, then the next round start"
branch repeat
for i in 1 2 3; do
    grow 2
    reviewed "$h"
    bash "$la" finding --branch "$b" --head "$h" --model codex --id "codex-$i" --severity imp --file a.sh --line 1 >/dev/null 2>&1 || fail "setup: finding"
    third="$h"
done
grow 2
mkdir -p .git/cr-review-rounds/feat
echo 2 > .git/cr-review-rounds/feat/repeat.round
echo "$third" > .git/cr-review-rounds/feat/repeat.head
start "$h"
repeat_rc=$rc

echo
echo "== 1b. judge-go on that stopped branch with a signed T3 GO carrying a repeat-ruling"
# shellcheck disable=SC1091
. "$src/scripts/lib/himmel-tmp.sh" || fail "setup: himmel-tmp.sh"
export HIMMEL_TMP_ROOT="$w/tmp-root"
git -C "$src" rev-parse --git-dir >/dev/null 2>&1 || git -C "$src" init -q || fail "setup: harness repository"
jroot="$(himmel_judge_scratch_root)" || fail "setup: judge scratch root"
{ mkdir -p "$jroot" && chmod 700 "$jroot"; } || fail "setup: judge scratch dir"
# shellcheck disable=SC1091
. "$src/scripts/lib/prim.sh" || fail "setup: prim.sh"
jev="$(TMPDIR="$jroot" tmpdir)" || fail "setup: judge evidence dir"
trap 'rm -rf "$w" "$jev"' EXIT
mkdir -p "$w/handover" "$w/fh/.config/himmel"
printf '%064d\n' 1 > "$w/fh/.config/himmel/go-hmac.key"
chmod 600 "$w/fh/.config/himmel/go-hmac.key"
export HANDOVER_DIR="$w/handover" USER_SLUG=tuser
printf 'ruling\nrepeat-ruling: defer the rest is follow-up work\n' > "$jev/ev.md"
env -u HIMMEL_CONSOLE_LEG -u HIMMEL_CONSOLE_RELAY -u CLAUDE_CODE_SESSION_ID \
    bash "$src/scripts/handover/chief-kit/write-verdict.sh" ev1 GO "$h" --pr 1 --evidence-file "$jev/ev.md" \
    --model claude-opus-5-5 --effort high \
    --thread-id 'thread:mcp%3Aab' >"$w/out" 2>&1 || fail "setup: write-verdict $(tail -n 1 "$w/out")"
stamp="$(grep -h '^writer-session:' "$w"/handover/*/*/verdicts/ev1/*.md)"
echo "   $stamp"
[ "$stamp" = 'writer-session: t3:thread:mcp%3Aab' ] || fail "setup: the GO is not T3-stamped"
cat > "$w/bin/gh" <<'STUB'
#!/usr/bin/env bash
case "${1:-} ${2:-}" in
    'pr list') case "$*" in *number,headRefOid*) echo "1 $(git rev-parse HEAD)" ;; *number*) echo 1 ;; esac ;;
    'api repos/{owner}/{repo}') echo main ;;
    'api repos/{owner}/{repo}/compare/'*) echo ahead ;;
    *) exit 1 ;;
esac
STUB
bash "$rr" judge-go --branch "$b" --head "$h" >"$w/out" 2>&1
jgo_rc=$?
echo "   exit $jgo_rc"

size_case() {
    echo
    echo "== $1: round 1 at $2 lines, round 2 at $3 lines"
    branch "$4"
    grow "$2"
    start "$h"
    [ "$rc" -eq 0 ] || fail "setup: round 1 exited $rc"
    reviewed "$h"
    grow "$(($3 - $2))"
    start "$h"
}
size_case 2 18 208 small
small_rc=$rc
size_case 3 682 763 large
large_rc=$rc

bad=""
[ "$repeat_rc" -eq 10 ] || bad="$bad repeat-start-exit-$repeat_rc-not-10"
[ "$small_rc" -eq 8 ] || bad="$bad 18-to-208-exit-$small_rc-not-8"
[ "$large_rc" -eq 0 ] || bad="$bad 682-to-763-exit-$large_rc-not-0"
[ "$jgo_rc" -eq 0 ] || bad="$bad t3-judge-go-exit-$jgo_rc-not-0"

echo
if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
