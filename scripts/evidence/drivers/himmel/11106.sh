#!/usr/bin/env bash
# evidence: neither doc-term suite keeps an exception for getting-started.md, both pass, and each fails again when its old row is put back.
# verify: fix
# mutate: scripts/docs/test-docs-current-version.sh::setup/install.md
# not-shown: the other pages' exception rows, which this change leaves as they are (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
tmp="$(mktemp -d "${TMPDIR:?}/terms-11106.XXXXXX")" || fail "no temp folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/tree" || fail "no copy folder"
cp -R . "$tmp/tree/" || fail "the checkout was not copied"
rm -rf "$tmp/tree/.git"
cd "$tmp/tree" || fail "no copy"
git init -q || fail "the copy got no repository"
git add -A -f . || fail "the copy was not indexed"

current=scripts/docs/test-docs-current-version.sh
dropped=scripts/docs/test-docs-dropped-terms.sh
tab="$(printf '\t')"

if grep -q -x 'getting-started\.md' "$current"; then fail "$current still lists getting-started.md"; fi
if grep -q "^docs/getting-started\.md$tab" "$dropped"; then fail "$dropped still has a getting-started row"; fi
echo "neither list has a getting-started row"

for suite in "$current" "$dropped"; do
    bash "$suite" > "$tmp/out" 2>&1 || { grep '^ *not ok' "$tmp/out"; fail "$suite fails"; }
    echo "passes: $suite"
done

put_back() {
    local suite="$1" row="$2" want="$3" opens="$4"
    cp "$suite" "$tmp/kept" || fail "the suite was not saved"
    ROW="$row" OPENS="$opens" awk '{ print } index($0, ENVIRON["OPENS"]) == 1 { print ENVIRON["ROW"] }' "$tmp/kept" > "$suite"
    if bash "$suite" > "$tmp/out" 2>&1; then fail "$suite passes with the old row put back"; fi
    grep -q "$want" "$tmp/out" || fail "$suite fails for another reason with the old row put back"
    echo "fails with the old row put back: $suite"
    cp "$tmp/kept" "$suite" || fail "the suite was not restored"
}

put_back "$current" 'getting-started.md' 'getting-started\.md is clean now' "PENDING='"
put_back "$dropped" "docs/getting-started.md${tab}install profile lands, the Windows caveat, and the adaptation checklist for a" 'ALLOW entries no line carries' "IFS= read -r -d '' ALLOW"

echo "EVIDENCE-CLAIM holds"
