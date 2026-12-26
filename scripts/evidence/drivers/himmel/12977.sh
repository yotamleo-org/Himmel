#!/usr/bin/env bash
# evidence: the history-comment gate refuses an added history comment and an added Himmel release number, and still passes an action pin tag and an issue number inside data.
# verify: fix
# mutate: scripts/lint/check-history-comments.sh::release=$(git show "$spec")
# not-shown: CI's base-copy run of the gate and the whole-tree one-shot check (https://github.com/yotamleo-org/Himmel)
set -uo pipefail

cd "${EVIDENCE_REPO:-.}" || exit 2
repo=$PWD
[ -n "${TMPDIR:-}" ] || exit 2
work=$(mktemp -d "$TMPDIR/driver.XXXXXX") || exit 2  # prim-ok: a driver runs against the base tree too, without scripts/lib
trap 'rm -rf "$work"' EXIT
fails=""

cd "$work" || exit 2
git init -q . && git config user.email none && git config user.name t || exit 2
printf '1.1.2\n' > VERSION

check() {
    local label="$1" want="$2" line="$3" rc
    printf 'echo base\n' > a.sh
    git add -A && git commit -q --allow-empty -m base || exit 2
    printf '%s\n' "$line" >> a.sh
    git add a.sh || exit 2
    bash "$repo/scripts/lint/check-history-comments.sh" --staged > /dev/null 2>&1
    rc=$?
    echo "$label: exit $rc, expected $want: $line"
    [ "$rc" = "$want" ] || fails="$fails $label;"
}

check "history comment" 1 '# this used to run twice'
check "release number" 1 'tag="v1.1.2"'
check "action pin tag" 0 '- uses: a/b@0123456789abcdef0123456789abcdef01234567 # v7.2.0'
check "issue number in data" 0 'last PR #5155, owed: a row'

if [ -n "$fails" ]; then
    echo "EVIDENCE-CLAIM fails:$fails"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"
