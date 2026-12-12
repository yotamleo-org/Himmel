#!/usr/bin/env bash
# evidence: check-doc-terms.sh rejects a user-facing page that carries a ticket key, a doctor check code or verification history, and accepts a clean page.
# not-shown: the page list in scripts/docs/plain-language-pages.txt and the CI step that runs the check
# not-shown: the rewritten pages themselves and macOS
set -u

CK="$PWD/scripts/docs/check-doc-terms.sh"
w="$(mktemp -d "${TMPDIR:?}/ev-plain.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
git init -q "$w" || { echo "EVIDENCE-CLAIM fails: no scratch repository"; exit 1; }

t=HIM
t="${t}MEL"
bad=""

check() {
    printf '%s\n' "$2" > "$w/page.md" || { echo "EVIDENCE-CLAIM fails: cannot write the fixture page"; exit 1; }
    out="$(cd "$w" && CLAUDE_PROJECT_DIR="$w" bash "$CK" --plain page.md 2>&1)"
    rc=$?
    printf '%s\n' "$out" | sed 's/^/   /'
    echo "   exit $rc"
}

echo "1. a clean page"
check clean 'Run himmelctl status. You should see ok on every line.'
{ [ "$rc" -eq 0 ] && case "$out" in *"plain language in: page.md"*) true ;; *) false ;; esac; } || bad="$bad clean-page"

echo "2. a page that names a ticket key"
check key "The history is in ${t}-12."
{ [ "$rc" -eq 1 ] && case "$out" in *"internal wording on a user-facing page"*) true ;; *) false ;; esac; } || bad="$bad ticket-key"

echo "3. a page that ends a line with a doctor check code"
check code 'If this warns, see doctor check C65'
{ [ "$rc" -eq 1 ] && case "$out" in *"internal wording on a user-facing page"*) true ;; *) false ;; esac; } || bad="$bad check-code"

echo "4. a page with verification history"
check history 'This was run on a clean VM.'
{ [ "$rc" -eq 1 ] && case "$out" in *"internal wording on a user-facing page"*) true ;; *) false ;; esac; } || bad="$bad verification-history"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
