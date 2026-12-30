#!/usr/bin/env bash
# evidence: with undated notes for the next version the changelog generator builds the open range from the release note lines instead of ending with an error.
# verify: fix
# mutate: scripts/gen-changelog.sh::notes_section "$ver"
# not-shown: the planted fault sits on the dated branch of the new condition, because the undated branch has no line that can be blanked alone
# not-shown: notes that fail the shape check, a repository without a version tag, and macOS
set -u

gen="$PWD/scripts/gen-changelog.sh"
w="$(mktemp -d "${TMPDIR:?}/ev.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

notes() {
    printf '%s\n' "# v9.9.9 release notes" "" "$1" "" \
        "## What you can now do" "" "- A brand new thing." "" \
        "## What changed that you will notice" "" "Nothing." "" \
        "## What you must do on update" "" "Nothing." "" \
        "## Known issues" "" "Nothing." "" \
        "## Internal" "" "Internal: 1 further change (tests) is not listed here; \`git log\` has the per-commit record." \
        > "$w/r/docs/release/v9.9.9-notes.md"
}

{ git init -q "$w/r" &&
    cd "$w/r" &&
    git config user.email t@t &&
    git config user.name t &&
    git commit -q --allow-empty -m "chore: base" &&
    git tag v9.9.8 &&
    mkdir -p docs/release &&
    printf '9.9.9\n' > VERSION &&
    notes "Release date: to be set at tagging." &&
    git add VERSION docs &&
    git commit -q -m "chore: cut notes" &&
    git commit -q --allow-empty -m "feat: next" -m "## Release note" -m "- new: You can see this line."; } ||
    { echo "EVIDENCE-CLAIM fails: the fixture repository cannot be built"; exit 1; }

bad=""
echo "1. notes for 9.9.9 with no release date"
bash "$gen" > "$w/out" 2>&1
rc=$?
echo "   generator exit $rc"
if [ "$rc" -eq 0 ] && grep -qxF -- "- You can see this line." CHANGELOG.md; then
    echo "   the changelog lists: You can see this line."
else
    grep -m1 ERROR "$w/out" | cut -c1-120
    bad="$bad undated"
fi

echo "2. the same notes with a release date"
notes "**Release date:** 2030-01-02."
bash "$gen" > "$w/out" 2>&1
rc=$?
echo "   generator exit $rc"
if [ "$rc" -eq 0 ] && grep -qF "A brand new thing" CHANGELOG.md; then
    echo "   the changelog lists: A brand new thing."
else
    bad="$bad dated"
fi

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
