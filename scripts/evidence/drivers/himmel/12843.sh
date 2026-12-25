#!/usr/bin/env bash
# evidence: the memory truth check reports a note line that again holds a line the correction ledger records as wrong, by names and numbers only, and stays quiet on the corrected line.
# not-shown: the real memory store and the real correction ledger, which a synthetic store and ledger stand in for
# mutate: scripts/memory/check-memory-truth.sh::K) printf 'known-wrong %s:%s %s\n' "$name" "$lno" "$what"; found=$((found + 1)) ;;
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
check="$PWD/scripts/memory/check-memory-truth.sh"
[ -f "$check" ] || { echo "setup: check-memory-truth.sh absent"; exit 2; }

w=$(mktemp -d "${TMPDIR:?}/ev-12843.XXXXXX") || { echo "setup: no scratch directory"; exit 2; } # prim-ok: private fixture dir
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/mem" "$w/ledger" "$w/mirror" || { echo "setup: no fixture dirs"; exit 2; }
wrong='The merge queue runs on the Mac mini only'
right='The merge queue runs on the station'
printf 'note\tline\tverdict\taction\told text\tevidence\tnew text\nnotes.md\t3\twrong\tapplied\t%s\tmoved\t%s\n' "$wrong" "$right" >"$w/ledger/c1.tsv"
printf -- '---\nname: a\n---\n\n- %s.\n' "$wrong" >"$w/mem/a.md"
printf -- '---\nname: b\n---\n\n- %s.\n' "$right" >"$w/mem/b.md"

registry="$(bash "$PWD/scripts/lib/supported-models.sh" path)" || { echo "setup: no model registry path"; exit 2; }
mkdir -p "$w/repo/${registry%/*}" || { echo "setup: no fixture dirs"; exit 2; }
cp "$PWD/$registry" "$w/repo/$registry" || { echo "setup: no model registry"; exit 2; }
git -C "$w/repo" init -q || { echo "setup: git init failed"; exit 2; }
git -C "$w/repo" add -A || { echo "setup: git add failed"; exit 2; }
git -C "$w/repo" -c user.name=ev -c user.email=t -c commit.gpgsign=false commit -q -m fixture || { echo "setup: git commit failed"; exit 2; }

run() {
    MEMORY_TRUTH_LEDGER="$1" MEMDIR="$w/mem" MEMORY_TRUTH_REPO="$w/repo" MEMORY_TRUTH_REF=HEAD \
        MEMORY_TRUTH_MIRROR="$w/mirror" bash "$check" 2>&1
}

echo "== a returned corrected line"
out="$(run "$w/ledger")"; rc=$?
printf '%s\n' "$out"
[ "$rc" = 1 ] || fail "exit code $rc, want 1"
grep -qx 'known-wrong a.md:5 c1.tsv:2' <<<"$out" || fail "the returned line was not reported"
grep -q 'b.md' <<<"$out" && fail "the corrected line was reported"
grep -qF 'merge queue' <<<"$out" && fail "note text was printed"

echo "== no ledger"
out="$(run "$w/no-ledger")"; rc=$?
printf 'exit code %s\n' "$rc"
grep '^memory-truth: [0-9]' <<<"$out"
[ "$rc" = 0 ] || fail "exit code $rc with no ledger, want 0"
grep -q 'known-wrong is not configured' <<<"$out" || fail "no not-configured line"
echo "EVIDENCE-CLAIM holds"
