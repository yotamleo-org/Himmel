#!/usr/bin/env bash
# evidence: required.sh calls a behaviour path evidence-required and accepts only a trusted-author comment that carries the head marker and the manifest digest line.
# not-shown: the absence-based failure at the base commit, where required.sh does not exist, and the ready-check wiring that reads these decisions
# not-shown: the live GitHub comment read and macOS
set -u

RS=scripts/evidence/required.sh
if [ ! -f "$RS" ]; then
    echo "EVIDENCE-CLAIM fails: scripts/evidence/required.sh is absent at this commit"
    exit 1
fi

w="$(mktemp -d "${TMPDIR:?}/ev-pilot.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

head="$(printf '%040d' 0)"
digest="$(printf '%064d' 0)"
bad=""

tick="$(printf '\140')"
comment() {
    printf '[{"author_association":"%s","html_url":"https://example.invalid/c/1","body":"Before and after\\n[manifest.json](m) sha256 %s%s%s\\n%s"}]\n' \
        "$1" "$tick" "$digest" "$tick" "$2" > "$w/comments.json"
}

printf 'scripts/x/y.sh\n' > "$w/changed"
: > "$w/proof"
echo "1. a behaviour path (scripts/x/y.sh) with no opt-out"
out="$(bash "$RS" decide --proof "$w/proof" --changed "$w/changed")"
echo "   $out"
[ "$out" = "evidence: required" ] || bad="$bad behaviour-path"

echo "2. a comment with no head marker"
comment MEMBER "no marker here"
out="$(bash "$RS" match --comments "$w/comments.json" --head "$head")"
rc=$?
echo "   $out (exit $rc)"
{ [ "$rc" -eq 1 ] && case "$out" in "evidence: FAIL"*) true ;; *) false ;; esac; } || bad="$bad no-marker"

echo "3. a MEMBER comment ending in the head marker"
comment MEMBER "<!-- himmel:evidence-$head -->"
out="$(bash "$RS" match --comments "$w/comments.json" --head "$head")"
rc=$?
echo "   $out (exit $rc)"
{ [ "$rc" -eq 0 ] && [ "$out" = "evidence: ok https://example.invalid/c/1" ]; } || bad="$bad trusted-marker"

echo "4. the same comment from an author with no repository role"
comment NONE "<!-- himmel:evidence-$head -->"
out="$(bash "$RS" match --comments "$w/comments.json" --head "$head")"
rc=$?
echo "   $out (exit $rc)"
{ [ "$rc" -eq 1 ] && case "$out" in "evidence: FAIL"*) true ;; *) false ;; esac; } || bad="$bad untrusted-author"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
