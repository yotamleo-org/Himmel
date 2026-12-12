#!/usr/bin/env bash
# evidence: the CodeRabbit review-body reader accepts the flat actionable-findings-layout:v1 review body that PR 7350 received, with no outside-diff finding, instead of refusing it as layout drift.
# not-shown: the live GitHub reviews API (a stub serves the body) and the merge hook that calls the reader
# not-shown: the legacy details/ol layout, which the unit suite covers
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
command -v jq >/dev/null 2>&1 || fail "jq is not on PATH"

w="$(mktemp -d "${TMPDIR:?}/ev-12679.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

badge() { printf '<sub><picture><img width="72" height="16" alt="%s" src="https://example.invalid/%s.svg" /></picture></sub>' "$1" "$2"; }
tick="$(printf '\140')"
fence="$tick$tick$tick"

{
    printf '%s\n\n%s\n\n' '<!-- coderabbit-ai-generated:v1 -->' '<!-- actionable-findings-layout:v1 -->'
    printf '**4 actionable comments inline** · %s 1 · %s 3\n\n' "$(badge Major major)" "$(badge Minor minor)"
    for h in 70cea042 2bdb3893 7a443519 c1e47e42; do printf '<!-- actionable-inline:%s%s -->\n' "$h" "0000000000000000000000000000000000000000000000000000000"; done
    printf '\n### Architecture review (3)\n\n'
    for sev in Minor Trivial Trivial; do
        printf '<!-- actionable-architecture-row:start -->\n\n%s A finding about the tracer and recorder.\n\n<!-- actionable-architecture-row:end -->\n\n' "$(badge "$sev" "$sev")"
    done
    printf -- '---\n\n<details>\n<summary>Prompt to fix all issues</summary>\n<dl>\n<dd>\n\n%s\nInline comments:\n- Line 129: update the mapping.\n%s\n\n</dd>\n</dl>\n</details>\n' "$fence" "$fence"
} >"$w/body.txt"

jq -n --rawfile body "$w/body.txt" \
    '[{user:{id:136622811,login:"coderabbitai[bot]"}, commit_id:"abc123", body:$body}]' >"$w/reviews.json" || fail "fixture reviews"

mkdir -p "$w/bin"
printf '#!/usr/bin/env bash\ncat "%s/reviews.json"\n' "$w" >"$w/bin/gh"
chmod +x "$w/bin/gh"

# shellcheck source=/dev/null
. scripts/lib/coderabbit-body-findings.sh || fail "reader does not source"

echo "1. cr_body_findings on a flat actionable-findings-layout:v1 review body (4 inline comments, 3 architecture rows)"
rc=0
out="$(GH_CMD="$w/bin/gh" cr_body_findings o r 42 abc123 2>"$w/err")" || rc=$?
echo "   rc=$rc"
echo "   $out"

bad=""
[ "$rc" -eq 0 ] || bad="$bad reader-exit-$rc"
case "$out" in "outside=0 nitpick=0 "*"head_reviews=1 substantive=1") ;; *) bad="$bad outside-not-zero-or-body-skipped" ;; esac

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
