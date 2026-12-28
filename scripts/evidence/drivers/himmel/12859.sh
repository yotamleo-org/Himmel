#!/usr/bin/env bash
# evidence: the memory truth check reports a note that calls a script with a flag the script does not have, and names a decision number no ledger holds without failing (https://github.com/yotamleo-org/Himmel).
# verify: fix
# mutate: scripts/memory/check-memory-truth.sh::F) printf 'dead-flag
# not-shown: the real memory store and the real rulings ledger, which a made-up store, repo and ledger stand in for
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
check="$PWD/scripts/memory/check-memory-truth.sh"
[ -f "$check" ] || { echo "setup: check-memory-truth.sh absent"; exit 2; }

w=$(mktemp -d "${TMPDIR:?}/ev-12859.XXXXXX") || { echo "setup: no scratch directory"; exit 2; } # prim-ok: private fixture dir
trap 'rm -rf "$w"' EXIT
registry="$(bash "$PWD/scripts/lib/supported-models.sh" path)" || { echo "setup: no model registry path"; exit 2; }
mkdir -p "$w/good" "$w/bad" "$w/mirror" "$w/home" "$w/repo/${registry%/*}" "$w/repo/scripts/lib" || { echo "setup: no fixture dirs"; exit 2; }
cp "$PWD/$registry" "$w/repo/$registry" || { echo "setup: no model registry"; exit 2; }
cat > "$w/repo/scripts/own.sh" <<'E'
#!/usr/bin/env bash
. "$(dirname "$0")/lib/shared.sh"
case "${1:-}" in --dry-run) dry=1 ;; '') ;; *) exit 2 ;; esac
E
cat > "$w/repo/scripts/lib/shared.sh" <<'E'
if [ "${1:-}" = --quiet ]; then q=1; shift; fi
E
git -C "$w/repo" init -q || { echo "setup: git init failed"; exit 2; }
git -C "$w/repo" add -A || { echo "setup: git add failed"; exit 2; }
git -C "$w/repo" -c user.name=fixture -c user.email=fixture -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q -m fixture || { echo "setup: git commit failed"; exit 2; }
printf '{"id": 700, "date": "2026-11-20", "line": "a", "status": "done", "path": "v"}\n{"id": 746, "date": "2026-11-20", "line": "b", "status": "in-force", "path": "v"}\n' > "$w/rulings.jsonl"

cat > "$w/good/a.md" <<'E'
Run `bash scripts/own.sh --dry-run`, or `scripts/own.sh --quiet`.
There is no flag here, never use `scripts/own.sh --force`.
Decisions 700, 746 stand.
E
cat > "$w/bad/a.md" <<'E'
Run `bash scripts/own.sh --force` first.
Decision 901 closed the queue.
E

run() {
    HOME="$w/home" MEMORY_TRUTH_LEDGER="$w/no-ledger" MEMORY_TRUTH_RULINGS="$w/rulings.jsonl" MEMDIR="$w/$1" MEMORY_TRUTH_REPO="$w/repo" \
        MEMORY_TRUTH_REF=HEAD MEMORY_TRUTH_MIRROR="$w/mirror" bash "$check" 2>&1
}

echo "== a note with real flags and numbers"
out="$(run good)"; rc=$?
printf 'exit code %s\n%s\n' "$rc" "$(grep '^memory-truth: [0-9]' <<<"$out")"
[ "$rc" = 0 ] || fail "exit code $rc on a correct note, want 0"

echo "== a note with an invented flag and an unknown decision number"
out="$(run bad)"; rc=$?
grep -E '^(dead|info|memory-truth: [0-9])' <<<"$out"
[ "$rc" = 1 ] || fail "exit code $rc, want 1"
grep -qx 'dead-flag a.md:1 scripts/own.sh --force' <<<"$out" || fail "the invented flag was not reported"
grep -qx 'info dead-decision a.md:2 901' <<<"$out" || fail "the unknown decision number was not named"
grep -q 'closed the queue' <<<"$out" && fail "note text was printed"
echo "EVIDENCE-CLAIM holds"
