#!/usr/bin/env bash
# evidence: a certified repeat-stopped branch tip with a signed judge GO and no critic row passes the PR-open review check, and a GO with no repeat-ruling is refused!
# not-shown: the worker-pr-open and terminal-fence callers, which run this same check
# not-shown: the wrong-head, wrong-branch, tampered and uncertified refusals, which the unit suite covers
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
# shellcheck disable=SC1091
. "$src/scripts/lib/prim.sh" || fail "setup: prim.sh"
w="$(tmpdir)" || fail "no scratch directory"
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/fh/.config/himmel" "$w/bin" "$w/handover" "$w/anchor/scripts/cr"
export HOME="$w/fh" GIT_CONFIG_GLOBAL="$w/fh/.gitconfig" GIT_CONFIG_NOSYSTEM=1
unset DBUS_SESSION_BUS_ADDRESS CR_LEDGER HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_RELAY
git config --global user.name t
git config --global user.email t
git config --global init.defaultBranch main
printf '%064d\n' 1 > "$w/fh/.config/himmel/go-hmac.key"
chmod 600 "$w/fh/.config/himmel/go-hmac.key"
export HANDOVER_DIR="$w/handover" USER_SLUG=tuser

printf '#!/usr/bin/env bash\nexit 0\n' > "$w/bin/gh"
chmod +x "$w/bin/gh"
export PATH="$w/bin:$PATH"

[ -f "$src/scripts/lib/pr-head-reviewed.sh" ] || fail "setup: no pr-head-reviewed.sh"
git -C "$src" rev-parse --git-dir >/dev/null 2>&1 || git -C "$src" init -q || fail "setup: harness repository"
cp -R "$src/scripts/." "$w/anchor/scripts/" || fail "setup: anchor copy"
cat > "$w/anchor/scripts/cr/pr-check-prepublish.sh" <<'STUB'
[ "$1" = active ] && exit 0
[ -f .git/certificate ]
STUB
git init -q "$w/anchor" || fail "setup: anchor repository"

git init -q "$w/repo" || fail "setup: repo"
cd "$w/repo" || fail "setup: cd"
git commit -q --allow-empty -m seed || fail "setup: seed"
git checkout -q -b topic || fail "setup: branch"
export HIMMEL_REPO="$w/anchor"
la="$w/anchor/scripts/cr/ledger-append.sh"
for i in 1 2 3 4; do
    printf '%s\n' "$i" > a.sh
    { git add a.sh && git commit -q -m "change $i"; } || fail "setup: commit"
    h="$(git rev-parse HEAD)"
    [ "$i" -eq 4 ] && break
    third="$h"
    bash "$la" avail --branch topic --head "$h" --model codex --status ok >/dev/null 2>&1 || fail "setup: avail"
    bash "$la" finding --branch topic --head "$h" --model codex --id "codex-$i" --severity imp --file a.sh --line 1 >/dev/null 2>&1 || fail "setup: finding"
done
mkdir -p .git/cr-review-rounds
echo 3 > .git/cr-review-rounds/topic.round
echo "$third" > .git/cr-review-rounds/topic.head
touch .git/certificate

# shellcheck disable=SC1091
. "$src/scripts/lib/himmel-tmp.sh" || fail "setup: himmel-tmp.sh"
export HIMMEL_TMP_ROOT="$w/tmp-root"
jroot="$(himmel_judge_scratch_root)" || fail "setup: judge scratch root"
{ mkdir -p "$jroot" && chmod 700 "$jroot"; } || fail "setup: judge scratch dir"
jev="$(TMPDIR="$jroot" tmpdir)" || fail "setup: judge evidence dir"
trap 'rm -rf "$w" "$jev"' EXIT

verdict() {
    printf 'ruling\n%s\n' "$2" > "$jev/$1.md"
    env -u CLAUDE_CODE_SESSION_ID CLAUDE_CODE_SESSION_ID=judge-sess \
        bash "$w/anchor/scripts/handover/chief-kit/write-verdict.sh" "$1" GO "$h" --branch topic --base main \
        --evidence-file "$jev/$1.md" --model claude-opus-5-5 --effort high >"$w/out" 2>&1 ||
        fail "setup: write-verdict $(tail -n 1 "$w/out")"
}
check() {
    bash -c '. "$1/scripts/lib/pr-head-reviewed.sh" && pr_head_reviewed "$PWD" "$PWD/.git" "$2"' _ "$src" "$h" >"$w/check-$1.out" 2>&1
    rc=$?
    echo "   exit $rc"
}

echo "== signed judge GO without a repeat-ruling"
verdict unruled "no ruling line"
check unruled
unruled_rc=$rc

echo
echo "== signed judge GO with a repeat-ruling, no critic row at this head"
verdict ruled "repeat-ruling: cut drop the retry layer"
check ruled
ruled_rc=$rc

bad=""
[ "$unruled_rc" -ne 0 ] || bad="$bad unruled-go-accepted"
[ "$ruled_rc" -eq 0 ] || bad="$bad ruled-go-exit-$ruled_rc-not-0"

echo
if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
for f in "$w"/check-*.out; do
    name=${f##*/}
    echo "output of the ${name%.out} check:"
    head -n 5 "$f" | sed -E 's/[0-9A-Za-z_.\/-]{16,}/<long>/g' | cut -c1-160
done
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
