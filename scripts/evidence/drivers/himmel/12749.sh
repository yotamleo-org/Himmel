#!/usr/bin/env bash
# evidence: secret-scan.mjs passes a quoted repo-relative path and a redacted scratch comparison in a driver, and reports a split key on its own start line only.
# not-shown: the other scanner views, the publish gate and macOS
set -u

dir=scripts/evidence
SCAN="$dir/secret-scan.mjs"
w="$(mktemp -d "${TMPDIR:?}/ev.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

d='$'
h=home
bad=""

{
    echo '# evidence: the claim'
    echo '# not-shown: a path'
    printf 'lib="%sPWD/%s"\n' "$d" 'marketplace/plugins/obsidian-triage/tools/lib'
    printf 'cat > "%sw/probe.py" <<%s\n' "$d" "'PY'"
    echo 'path = str(p).replace(str(w), "<scratch>")'
    printf 'if path != "<scratch>/%s/.cache/luna/gpu.lock":\n' "$h"
    echo 'PY'
} > "$w/benign.sh"

echo "1. a driver with a quoted repo path and a redacted scratch comparison"
out="$(node "$SCAN" --driver "$w/benign.sh" 2>&1)"
rc=$?
printf '%s\n' "$out" | sed "s|$w/||; /^$/d; s/^/   /"
echo "   exit $rc"
[ "$rc" -eq 0 ] || bad="$bad false-positive"

pre='sk-'
body='abcdefghij0123456789'
{
    for _ in 1 2 3; do echo 'echo "ok";'; done
    printf '%san\n  t-%s\n' "$pre" "$body"
} > "$w/split.txt"

echo "2. a key split across lines 4 and 5, view 4a"
out="$(node "$SCAN" --only-view 4a "$w/split.txt" 2>&1)"
rc=$?
out="$(printf '%s\n' "$out" | sed "s|$w/||")"
printf '%s\n' "$out" | sed 's/^/   /'
echo "   exit $rc"
{ printf '%s\n' "$out" | grep -qx 'provider-key split.txt:4' && ! printf '%s\n' "$out" | grep -qv ':4$'; } || bad="$bad start-line"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
