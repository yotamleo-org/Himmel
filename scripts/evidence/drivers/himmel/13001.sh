#!/usr/bin/env bash
# evidence: the doctor no longer knows the seven retired checks (C2, C21, C22, C31, C60, C66, C67 are each refused as unknown ids), and with jq off PATH the codex quota cache check says so as INFO instead of warning about the cache data.
# not-shown: the other four fixes (C29 environment filter, C6 spaced path, C50 without qmd, the jq guards of C118 and C125)
# mutate: scripts/himmel-doctor.sh::emit INFO C59-codex-quota-cache "jq not on PATH
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
doc="$PWD/scripts/himmel-doctor.sh"
[ -f "$doc" ] || fail "no himmel-doctor.sh"
w="$(mktemp -d "${TMPDIR:?}/ev-13001.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w/u" CLAUDE_DIR="$w/u/.claude" CODEX_USAGE_CACHE="$w/bank.json"
mkdir -p "$CLAUDE_DIR" "$w/bin"
printf '{"capturedAt":"2020-01-01T00:00:00Z"}\n' > "$CODEX_USAGE_CACHE"

echo "1. the retired check ids"
for id in C2 C21 C22 C31 C60 C66 C67; do
    bash "$doc" --only "$id" --no-color >/dev/null 2>&1; rc=$?
    echo "--only $id -> exit $rc"
    [ "$rc" -eq 2 ] || fail "$id is still a known check"
done

ln -s /usr/bin/* "$w/bin/" 2>/dev/null
rm -f "$w/bin/jq"
PATH="$w/bin" command -v jq >/dev/null 2>&1 && fail "setup: jq is still on PATH"
out="$(PATH="$w/bin" bash "$doc" --only C59 --no-color 2>&1)"
line="$(grep -F 'C59-codex-quota-cache:' <<<"$out" | sed "s|$w/||g")"
echo "2. C59 with a stale cache and no jq -> $line"
case "$line" in
    *"INFO C59-codex-quota-cache: jq not on PATH"*) ;;
    *) fail "C59 did not report the missing jq as INFO" ;;
esac

echo "EVIDENCE-CLAIM holds"
