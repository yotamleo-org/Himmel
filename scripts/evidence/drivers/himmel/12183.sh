#!/usr/bin/env bash
# evidence: the memory truth check reports a note that sends work to a lane whose row is gone from the lane registry, and the doctor counts it in the vault's memory folder too (https://github.com/yotamleo-org/Himmel).
# verify: fix
# mutate: scripts/memory/check-memory-truth.sh::L) printf 'stale-lane
# not-shown: the two real memory folders and the real lane registry, which made-up stores and a made-up repo with a registry of two versions stand in for
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
tree="$PWD"
check="$tree/scripts/memory/check-memory-truth.sh"
[ -f "$check" ] || { echo "setup: check-memory-truth.sh absent"; exit 2; }

w=$(mktemp -d "${TMPDIR:?}/ev-12183.XXXXXX") || { echo "setup: no scratch directory"; exit 2; } # prim-ok: private fixture dir
trap 'rm -rf "$w"' EXIT
models="$(bash "$PWD/scripts/lib/supported-models.sh" path)" || { echo "setup: no model registry path"; exit 2; }
mkdir -p "$w/good" "$w/mirror" "$w/user" "$w/vault" "$w/repo/${models%/*}" "$w/repo/scripts/lanes" || { echo "setup: no fixture dirs"; exit 2; }
cp "$PWD/$models" "$w/repo/$models" || { echo "setup: no model registry"; exit 2; }
save() {
    git -C "$w/repo" add -A || { echo "setup: git add failed"; exit 2; }
    git -C "$w/repo" -c user.name=fixture -c user.email=fixture -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q -m "$1" || { echo "setup: git commit failed"; exit 2; }
}
for d in repo vault; do git -C "$w/$d" init -q || { echo "setup: git init failed"; exit 2; }; done
printf '{"lanes": [{"id": "sonnet"}, {"id": "quarry"}]}\n' > "$w/repo/scripts/lanes/lanes.json"
save 'two lanes'
printf '{"lanes": [{"id": "sonnet"}]}\n' > "$w/repo/scripts/lanes/lanes.json"
save 'the quarry lane is dropped'

cat > "$w/good/a.md" <<'E'
Route bulk edits to the `sonnet` lane.
The quarry lane was dropped in October.
Never route work to quarry.
E
unset CLAUDE_CONFIG_DIR
export HOME="$w/user"
store="$(cd "$w/vault" && . "$tree/scripts/lib/memory-slug.sh" && memory_resolve_memdir)"
case "$store" in "$w/user/"*) ;; *) echo "setup: the vault store is not in the scratch folder"; exit 2 ;; esac
mkdir -p "$store" || { echo "setup: no vault store"; exit 2; }
cat > "$store/b.md" <<'E'
Route bulk edits to the `quarry` lane.
E

scratch_env() {
    env LUNA_VAULT_PATH="$w/vault" CLAUDE_DIR="$w/claude" MEMORY_TRUTH_LEDGER="$w/no-ledger" \
        MEMORY_TRUTH_REPO="$w/repo" MEMORY_TRUTH_REF=HEAD MEMORY_TRUTH_MIRROR="$w/mirror" "$@" 2>&1
}

echo "== a store with correct lines about lanes"
out="$(scratch_env MEMDIR="$w/good" bash "$check")"; rc=$?
printf 'exit code %s\n%s\n' "$rc" "$(grep '^memory-truth: [0-9]' <<<"$out")"
[ "$rc" = 0 ] || fail "exit code $rc on correct notes, want 0"

echo "== a note that sends work to the dropped lane"
out="$(scratch_env MEMDIR="$store" bash "$check")"; rc=$?
grep -E '^(stale|memory-truth: [0-9])' <<<"$out"
[ "$rc" = 1 ] || fail "exit code $rc, want 1"
grep -qx 'stale-lane b.md:1 quarry' <<<"$out" || fail "the dropped lane was not reported"
grep -q 'bulk edits' <<<"$out" && fail "note text was printed"

echo "== the doctor, with the note in the vault's memory folder only"
out="$(scratch_env MEMDIR="$w/good" bash "$PWD/scripts/himmel-doctor.sh" --only C105 --no-color)"
grep -oE '(OK  |WARN|INFO) C105-memory-truth: [0-9]* ?[a-z() ]*' <<<"$out"
grep -qF 'WARN C105-memory-truth: 1 memory note finding(s)' <<<"$out" || fail "the doctor did not count the vault's note"
echo "EVIDENCE-CLAIM holds"
