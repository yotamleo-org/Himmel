#!/usr/bin/env bash
# evidence: with true copies of the three Codex hook scripts in the plugin test-vendor-copies.sh passes, and one changed byte in any of them makes it fail and name that file (https://developers.openai.com/codex/hooks).
# verify: fix
# mutate: scripts/lint/ticket-ref-allow.tsv::byte-identical copy of scripts/hooks/hook-integrity-lock.sh
# not-shown: the copies themselves, which arrive in a later pull request (https://github.com/yotamleo-org/Himmel)
set -uo pipefail

repo="$(cd "${EVIDENCE_REPO:-.}" && pwd)" || exit 2
[ -n "${TMPDIR:-}" ] || exit 2
work=$(mktemp -d "$TMPDIR/driver.XXXXXX") || exit 2  # prim-ok: a driver runs against the base tree too, without scripts/lib
trap 'rm -rf "$work"' EXIT
fails=""

plugin=marketplace/plugins/himmel-ops/hooks
sources=".codex/codex-hook-adapter.sh scripts/hooks/record-hook-integrity.sh scripts/hooks/hook-integrity-lock.sh"
mkdir -p "$work/scripts/hooks" "$work/.codex" "$work/$plugin" || exit 2
cp -R "$repo/scripts/lint" "$repo/scripts/lib" "$work/scripts/" || exit 2
for source in $sources; do
    cp "$repo/$source" "$work/$source" && cp "$repo/$source" "$work/$plugin/" || exit 2
done

check() {
    local want="$1" verdict="$2" line="$3" label="$4" out rc
    out="$(bash "$work/scripts/lint/test-vendor-copies.sh" 2>&1)"
    rc=$?
    echo "$label: exit $rc, expected $want"
    case "$rc:$out" in
        "$want:"*"$verdict"*"$line"*) ;;
        *) fails="$fails $label;" ;;
    esac
}

check 0 "PASS: every exempt copy in the repository equals its source" "" "three true copies"
for source in $sources; do
    name="${source##*/}"
    printf 'X' | dd of="$work/$plugin/$name" bs=1 seek=2 conv=notrunc 2>/dev/null || exit 2
    check 1 "FAIL: an exempt copy in the repository is not a true copy" "$plugin/$name: differs from $source" "one changed byte in $name"
    cp "$repo/$source" "$work/$plugin/$name" || exit 2
done

if [ -n "$fails" ]; then
    echo "EVIDENCE-CLAIM fails:$fails"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"
