#!/usr/bin/env bash
# evidence: the new-comment gate lets the three byte-identical plugin copies of the Codex hook scripts be added (https://developers.openai.com/codex/hooks), and still refuses any other new commented file beside them.
# verify: fix
# mutate: scripts/lint/ticket-ref-allow.tsv::byte-identical copy of scripts/hooks/record-hook-integrity.sh
# not-shown: the copies themselves, which arrive in a later pull request, and CI's base-copy run of the gate (https://github.com/yotamleo-org/Himmel)
set -uo pipefail

cd "${EVIDENCE_REPO:-.}" || exit 2
repo=$PWD
[ -n "${TMPDIR:-}" ] || exit 2
work=$(mktemp -d "$TMPDIR/driver.XXXXXX") || exit 2  # prim-ok: a driver runs against the base tree too, without scripts/lib
trap 'rm -rf "$work"' EXIT
fails=""

cd "$work" || exit 2
git init -q . && git config user.email none && git config user.name t || exit 2
mkdir -p scripts/lint && : > scripts/lint/comment-baseline.tsv && git add scripts && git commit -q -m base || exit 2
mkdir -p marketplace/plugins/himmel-ops/hooks && cd marketplace/plugins/himmel-ops/hooks || exit 2

check() {
    local want="$1" source="$2" name="$3" rc
    cp "$repo/$source" "$name" && git add "$name" || exit 2
    bash "$repo/scripts/lint/check-new-comments.sh" --staged > /dev/null 2>&1
    rc=$?
    echo "add $name: exit $rc, expected $want"
    [ "$rc" = "$want" ] || fails="$fails $name;"
    git rm -q --cached "$name" || exit 2
}

check 0 .codex/codex-hook-adapter.sh codex-hook-adapter.sh
check 0 scripts/hooks/record-hook-integrity.sh record-hook-integrity.sh
check 0 scripts/hooks/hook-integrity-lock.sh hook-integrity-lock.sh
check 1 scripts/hooks/record-hook-integrity.sh another-copy.sh

if [ -n "$fails" ]; then
    echo "EVIDENCE-CLAIM fails:$fails"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"
