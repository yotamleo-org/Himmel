#!/usr/bin/env bash
# evidence: an empty package.json in the project root no longer disables the .js hooks — scripts/hooks/package.json stops Node's module-type lookup, and a scratch repo with an empty root file still denies `git stash` and allows `git status`.
# verify: fix
# mutate: scripts/hooks/test-hooks-empty-root-package.sh::check "empty root package.json: git stash denied" 2 'git stash'
# not-shown: the marketplace himmel-ops hook copy, which runs from the plugin cache outside the project root (https://nodejs.org/api/packages.html#determining-module-system)
set -u

pkg="scripts/hooks/package.json"
tst="scripts/hooks/test-hooks-empty-root-package.sh"
for f in "$pkg" "$tst"; do
    [ -f "$f" ] || { echo "EVIDENCE-CLAIM fails: $f is absent at this commit"; exit 1; }
done

bad=""
if [ "$(tr -d '[:space:]' < "$pkg")" = '{"type":"commonjs"}' ]; then
    echo "package-json: commonjs"
else
    echo "package-json: unexpected content"
    bad="$bad package-json"
fi

out=$(bash "$tst" 2>&1) || bad="$bad suite"
echo "$out"
for row in "empty root package.json: git stash denied" "empty root package.json: git status allowed"; do
    printf '%s\n' "$out" | grep -qF "PASS $row" || bad="$bad row"
done

if [ -n "$bad" ]; then echo "EVIDENCE-CLAIM fails:$bad"; exit 1; fi
echo "EVIDENCE-CLAIM holds"
