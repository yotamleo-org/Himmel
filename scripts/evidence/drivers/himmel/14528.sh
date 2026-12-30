#!/usr/bin/env bash
# evidence: A branch with a broken PR text and an unfinished review: one upload check names both failures, starts no test and writes no certificate.
# verify: fix
# mutate: scripts/cr/pr-check-prepublish.sh::start_phase review-first::+1
# not-shown: the ruled-skip rows and the secret scan of the --tests github route, which scripts/cr/test-pr-check-prepublish.sh covers
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

repo="$(cd "${EVIDENCE_REPO:-.}" && pwd)" || fail "no checkout"
. "$repo/scripts/lib/prim.sh" || fail "no scratch helper"
w=$(tmpdir) || fail "no scratch directory"
trap 'rm -rf "$w"' EXIT
export HOME="$w/h"
unset HIMMEL_CONFIG_DIR
a="$w/anchor/scripts"
mkdir -p "$HOME" "$w/bin" "$a/cr" || fail "no fixture directories"
cp -R "$repo/scripts/lib" "$a/" || fail "no libraries"
cp "$repo/scripts/cr/pr-check-prepublish.sh" "$repo/scripts/cr/pr-check-offbox.sh" "$a/cr/" || fail "no upload check"
printf 'echo "review: no reader has answered at this version"; exit 14\n' > "$a/cr/clear-review-marker.sh"
printf 'shift 3\nexec "$@"\n' > "$a/lib/cgroup-run.sh"
printf 'echo suites >> "%s/started"\n' "$w" > "$a/cr/impacted-suites.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$w/bin/gh"
chmod +x "$w/bin/gh" || fail "no gh stand-in"

git init -q --bare -b main "$w/origin" || fail "no fixture origin"
git clone -q "$w/origin" "$w/pr" 2> /dev/null || fail "no fixture repository"
cd "$w/pr" || fail "no fixture repository"
git config user.name fixture
git config user.email fixture
awk '/<<.GATES.$/ {g = 1; next} /^GATES$/ {g = 0} g && $1 != "exclude" {print $2; for (i = 4; i <= NF; i++) print $i}' "$a/cr/pr-check-prepublish.sh" > "$w/gates" || fail "no gate list"
[ -s "$w/gates" ] || fail "the gate list is empty"
while IFS= read -r g; do
    { mkdir -p "scripts/${g%/*}" && echo 'exit 0' > "scripts/$g"; } || fail "no stand-in gate $g"
done < "$w/gates"
echo 'exit 1' > scripts/ci/check-pr-body-local.sh
{ git add . && git commit -qm base && git push -q origin main 2> /dev/null; } || fail "no fixture base"
git checkout -q -b topic || fail "no fixture branch"
{ echo work > work && git add work && git commit -qm work; } || fail "no fixture change"
echo 'fix: fixture change' > "$w/title"
echo broken > "$w/body"

echo "1. pr-check-prepublish.sh check, PR text broken and review unfinished"
out="$(PATH="$w/bin:$PATH" HIMMEL_REPO="$w/anchor" bash "$a/cr/pr-check-prepublish.sh" check --title-file "$w/title" --body-file "$w/body" 2>&1)"
rc=$?
for n in body review; do
    case "$out" in *"FAIL $n:"*) echo "   $n: named as failed" ;; *) echo "   $n: not named" ;; esac
done
echo "   exit $rc"

[ "$rc" != 0 ] || fail "the check passed"
case "$out" in *"FAIL body:"*) ;; *) fail "the broken text is not named" ;; esac
case "$out" in *"FAIL review:"*) ;; *) fail "the unfinished review is not named by the same run" ;; esac
[ ! -e "$w/started" ] || fail "a test was started"
[ ! -e .git/cr-prepublish/topic ] || fail "a certificate was written"
echo "EVIDENCE-CLAIM holds"
