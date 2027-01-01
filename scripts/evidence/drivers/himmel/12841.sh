#!/usr/bin/env bash
# evidence: transcript-archive.sh copies old session transcripts in resumable steps, checks each copy, and leaves the source folder byte-for-byte unchanged.
# not-shown: a real transcript store, real transcript sizes and the real compression ratio, the guide page, and a fresh agent session reading the guide's prompt
# not-shown: macOS and the BSD stat path
set -u

repo="${EVIDENCE_REPO:-$(git rev-parse --show-toplevel)}"
# shellcheck source=../../../lib/portable-time.sh
. "$repo/scripts/lib/portable-time.sh" || exit 1
w="$(mktemp -d "${TMPDIR:?}/ev-12841.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

tool="$repo/scripts/history/transcript-archive.sh"
if [ ! -f "$tool" ]; then
    echo "scripts/history/transcript-archive.sh does not exist at this commit"
    echo "EVIDENCE-CLAIM fails: there is no transcript copy script"
    exit 1
fi
if ! command -v zstd >/dev/null 2>&1; then
    echo "EVIDENCE-CLAIM fails: zstd is missing"
    exit 1
fi

src="$w/store"
dest="$w/archive"
mkdir -p "$w/shim" "$src"
real_zstd="$(command -v zstd)"
printf '%s\n' '#!/usr/bin/env bash' \
    "case \" \$* \" in *\" -c \"*) sleep 1 ;; esac" \
    "exec $real_zstd \"\$@\"" > "$w/shim/zstd"
chmod +x "$w/shim/zstd"

n=0
for spec in proj-a:60 proj-a:45 proj-a:100 proj-b:35 proj-b:200 proj-b:90 proj-a:2 proj-b:10; do
    proj="${spec%%:*}"
    days="${spec##*:}"
    n=$((n + 1))
    mkdir -p "$src/$proj"
    awk -v n="$n" 'BEGIN { for (i = 0; i < 400; i++) printf "{\"turn\":%d,\"session\":%d,\"text\":\"synthetic line %d\"}\n", i, n, i }' > "$src/$proj/session-$n.jsonl"
    portable_touch_ago "$((days * 1440))" "$src/$proj/session-$n.jsonl"
done
mkdir -p "$src/proj-a/memory"
echo "a memory note" > "$src/proj-a/memory/note.md"
portable_touch_ago 129600 "$src/proj-a/memory/note.md"

tree_sum() { (cd "$src" && find . -printf '%p %y %s %T@\n' | sort && find . -type f -exec sha256sum {} + | sort) | sha256sum | cut -c1-16; }
before="$(tree_sum)"
echo "1. a synthetic store: 8 transcripts of mixed ages, one memory note; its names, sizes, times and contents are fingerprinted"

echo "2. dry run, nothing written"
bash "$tool" --source "$src" --dest "$dest" --older-than 30 --dry-run 2>&1 | sed "s#$w#<scratch>#g; s/^/   /"
[ ! -e "$dest" ] || { echo "EVIDENCE-CLAIM fails: the dry run created the destination"; exit 1; }

echo "3. first copy with a 2 second budget (each compression made to take 1 second)"
PATH="$w/shim:$PATH" bash "$tool" --source "$src" --dest "$dest" --older-than 30 --budget-seconds 2 2>&1 | sed "s#$w#<scratch>#g; s/^/   /"
rc1="${PIPESTATUS[0]}"
count_rows() { if [ -f "$dest/ledger.tsv" ]; then wc -l < "$dest/ledger.tsv" | tr -d ' '; else echo 0; fi; }
rows1="$(count_rows)"
echo "   exit code $rc1, ledger rows $rows1"
if [ "$rc1" -ne 3 ] || [ "${rows1:-0}" -lt 1 ] || [ "${rows1:-0}" -ge 6 ]; then
    echo "EVIDENCE-CLAIM fails: the budget did not stop the first run part way (exit $rc1, $rows1 rows)"
    exit 1
fi

echo "4. second copy resumes"
bash "$tool" --source "$src" --dest "$dest" --older-than 30 2>&1 | sed "s#$w#<scratch>#g; s/^/   /"
rc2="${PIPESTATUS[0]}"
rows2="$(count_rows)"
echo "   exit code $rc2, ledger rows $rows2"
if [ "$rc2" -ne 0 ] || [ "$rows2" -ne 6 ]; then
    echo "EVIDENCE-CLAIM fails: the resumed run did not finish the 6 old transcripts (exit $rc2, $rows2 rows)"
    exit 1
fi
dup="$(cut -f1 "$dest/ledger.tsv" | sort | uniq -d | wc -l | tr -d ' ')"
if [ "$dup" -ne 0 ]; then
    echo "EVIDENCE-CLAIM fails: a transcript was copied twice"
    exit 1
fi
echo "   no transcript copied twice"

echo "5. every copy passes zstd -t and decompresses to the source bytes"
bad=0
while IFS=$'\t' read -r rel _; do
    if ! zstd -t -q "$dest/$rel.zst" || ! zstd -dc "$dest/$rel.zst" | cmp -s - "$src/$rel"; then
        echo "   BAD $rel"
        bad=$((bad + 1))
    fi
done < "$dest/ledger.tsv"
echo "   $rows2 checked, $bad bad"
[ "$bad" -eq 0 ] || { echo "EVIDENCE-CLAIM fails: $bad copy did not match its source"; exit 1; }

after="$(tree_sum)"
[ "$after" = "$before" ] || { echo "6. source tree fingerprint changed"; echo "EVIDENCE-CLAIM fails: the source tree changed"; exit 1; }
echo "6. source tree fingerprint is the same as before the first run"
echo "EVIDENCE-CLAIM holds"
exit 0
