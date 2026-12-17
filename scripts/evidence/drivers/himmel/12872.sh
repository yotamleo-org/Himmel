#!/usr/bin/env bash
# evidence: prune-history-copy.sh dry-runs by default, removes only copies older than the age cut after writing a manifest row, and resumes after a --max-files stop.
# not-shown: a real archive, real transcript sizes, and a fresh agent session reading the guide page
set -u

repo="${EVIDENCE_REPO:-$(git rev-parse --show-toplevel)}"
w="$(mktemp -d "${TMPDIR:?}/ev-12872.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

tool="$repo/scripts/history/prune-history-copy.sh"
if [ ! -f "$tool" ]; then
    echo "scripts/history/prune-history-copy.sh does not exist at this commit"
    echo "EVIDENCE-CLAIM fails: there is no prune script"
    exit 1
fi

arc="$w/archive"
mkdir -p "$arc/proj-a" "$arc/proj-b"
: > "$arc/ledger.tsv"
now="$(date +%s)"
n=0
for spec in proj-a:300 proj-a:250 proj-a:200 proj-b:190 proj-b:60 proj-b:5; do
    n=$((n + 1))
    rel="${spec%%:*}/session-$n.jsonl"
    days="${spec##*:}"
    printf 'synthetic compressed bytes %s\n' "$n" > "$arc/$rel.zst"
    printf '%s\t100\t%s\t40\n' "$rel" "$((now - days * 86400))" >> "$arc/ledger.tsv"
done
count() { find "$arc" -name '*.zst' | wc -l | tr -d ' '; }
echo "1. a synthetic archive: $(count) copies, 4 of them older than 180 days"

echo "2. dry run (the default) lists age and size and removes nothing"
bash "$tool" --dest "$arc" 2>&1 | sed "s#$w#<scratch>#g; s/^/   /"
[ "$(count)" -eq 6 ] && [ ! -e "$arc/prune-manifest.tsv" ] || { echo "EVIDENCE-CLAIM fails: the dry run changed the archive"; exit 1; }

echo "3. --apply --max-files 3 stops with exit 3 and writes one manifest row per removal"
bash "$tool" --dest "$arc" --apply --max-files 3 2>&1 | sed "s#$w#<scratch>#g; s/^/   /"
rc1="${PIPESTATUS[0]}"
rows="$(wc -l < "$arc/prune-manifest.tsv" | tr -d ' ')"
echo "   exit code $rc1, copies left $(count), manifest rows $rows"
[ "$rc1" -eq 3 ] && [ "$(count)" -eq 3 ] && [ "$rows" -eq 3 ] || { echo "EVIDENCE-CLAIM fails: the cap did not stop the run at 3 removals"; exit 1; }

echo "4. the rerun finishes, exit 0, and the young copies stay"
bash "$tool" --dest "$arc" --apply --max-files 3 2>&1 | sed "s#$w#<scratch>#g; s/^/   /"
rc2="${PIPESTATUS[0]}"
echo "   exit code $rc2, copies left $(count)"
[ "$rc2" -eq 0 ] && [ "$(count)" -eq 2 ] && [ -f "$arc/proj-b/session-5.jsonl.zst" ] && [ -f "$arc/proj-b/session-6.jsonl.zst" ] || { echo "EVIDENCE-CLAIM fails: the resume did not leave exactly the 2 young copies"; exit 1; }
[ "$(wc -l < "$arc/prune-manifest.tsv" | tr -d ' ')" -eq 4 ] || { echo "EVIDENCE-CLAIM fails: manifest rows do not match removals"; exit 1; }
echo "EVIDENCE-CLAIM holds"
exit 0
