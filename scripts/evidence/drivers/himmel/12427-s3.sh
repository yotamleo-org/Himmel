#!/usr/bin/env bash
# evidence: a branch whose one file drew an Important finding at three reviewed heads gets exit 10 REPEAT-STOP from the next round start, and a diff that grew from 18 to 208 lines trips the growth breaker, while 682 to 763 lines does not.
# not-shown: the judge-go lift with a signed repeat-ruling line, and the promote and defer Suggestion rules, which the unit suites cover
# not-shown: the live /pr-check panel that writes these rows
set -u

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

echo
if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
