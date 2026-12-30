#!/usr/bin/env bash
# evidence: neither doc-term suite keeps an exception for getting-started.md, both pass, and each fails again when a row for that page is put back.
# verify: fix
# mutate: scripts/docs/test-docs-current-version.sh::setup/install.md
# not-shown: the other pages' exception rows, which this change leaves as they are (https://github.com/yotamleo-org/Himmel)
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
tmp="$(mktemp -d "${TMPDIR:?}/terms-11106.XXXXXX")" || fail "no temp folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/tree" || fail "no copy folder"
git ls-files -z | tar --null -T - -cf - | tar -xf - -C "$tmp/tree" || fail "the checkout was not copied"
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
    local suite="$1" row="$2" opens="$3" want
    shift 3
    cp "$suite" "$tmp/kept" || fail "the suite was not saved"
    ROW="$row" OPENS="$opens" awk '{ print } index($0, ENVIRON["OPENS"]) == 1 { print ENVIRON["ROW"] }' "$tmp/kept" > "$suite" || fail "the row was not put back"
    if bash "$suite" > "$tmp/out" 2>&1; then fail "$suite passes with the old row put back"; fi
    [ "$(grep -c '^not ok' "$tmp/out")" = 1 ] || { grep '^not ok' "$tmp/out"; fail "$suite has not exactly one failed check with the old row put back"; }
    for want in "$@"; do
        grep -q -F -x -- "$want" "$tmp/out" || { grep '^not ok' "$tmp/out"; fail "$suite fails for another reason with the old row put back"; }
    done
    echo "fails with the old row put back: $suite"
    cp "$tmp/kept" "$suite" || fail "the suite was not restored"
}

put_back "$current" 'getting-started.md' "PENDING='" \
    'not ok - docs/getting-started.md is clean now: remove it from PENDING'
row="docs/getting-started.md${tab}a sentence the page does not have"
put_back "$dropped" "$row" "IFS= read -r -d '' ALLOW" \
    "$row" \
    'not ok - ALLOW entries no line carries any more (listed above): drop or update them'

echo "EVIDENCE-CLAIM holds"
