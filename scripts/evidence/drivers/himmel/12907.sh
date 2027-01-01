#!/usr/bin/env bash
# evidence: agy-history-clean.sh dry-runs by default and lists old Antigravity items with their size, and a real run needs two flags and removes only old items, keeping the newest ones and a live one.
# verify: feature
# mutate: scripts/t3/agy-history-clean.sh::[[ $sub != run || $DRY != 1 ]] || APPLY=0
# not-shown: a real provider home, real conversation sizes, the systemd timer (https://www.freedesktop.org/software/systemd/man/latest/systemd.timer.html), and macOS
set -u

repo="${EVIDENCE_REPO:-$(git rev-parse --show-toplevel)}"
# shellcheck source=../../../lib/portable-time.sh
. "$repo/scripts/lib/portable-time.sh" || exit 1
w="$(mktemp -d "${TMPDIR:?}/ev-12907.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

tool="$repo/scripts/t3/agy-history-clean.sh"
if [ ! -f "$tool" ]; then
    echo "scripts/t3/agy-history-clean.sh does not exist at this commit"
    echo "EVIDENCE-CLAIM fails: there is no Antigravity history clean script"
    exit 1
fi

homes="$w/homes"
acp="$homes/h1/antigravity-acp"
mkdir -p "$acp/conversations" "$acp/brain"
for spec in old-a:270 old-b:240 old-live:250 recent-a:3 recent-b:1; do
    id="${spec%%:*}"
    days="${spec##*:}"
    mkdir -p "$acp/brain/$id/.system_generated"
    awk -v n="$id" 'BEGIN { for (i = 0; i < 200; i++) printf "row %d of %s\n", i, n }' > "$acp/conversations/$id.db"
    printf 'wal of %s\n' "$id" > "$acp/conversations/$id.db-wal"
    printf 'step of %s\n' "$id" > "$acp/brain/$id/.system_generated/step.json"
    printf 'artifact of %s\n' "$id" > "$acp/brain/$id/task.md"
    portable_touch_ago "$((days * 1440))" "$acp/conversations/$id.db" "$acp/conversations/$id.db-wal" "$acp/brain/$id/.system_generated/step.json" "$acp/brain/$id/task.md" "$acp/brain/$id/.system_generated" "$acp/brain/$id"
done
printf '#!/usr/bin/env bash\nprintf "agy --conversation old-live\\n"\n' > "$w/ps"
chmod +x "$w/ps"
export AGYCLEAN_PROVIDERS_DIR="$homes" AGYCLEAN_PS="$w/ps"

listing() { (cd "$homes" && find . -printf '%p %y %s %T@\n' | sort) | sha256sum | cut -c1-16; }
shown() { sed "s#$w#<scratch>#g; s/^/   /"; }
before="$(listing)"
echo "1. a synthetic provider home: 5 conversations (270, 250, 240, 3 and 1 days old), one in use by a live process"

echo "2. the default run is a dry run: it lists the old items and their size, deletes nothing"
dry_out="$(bash "$tool" run --older-than 30 --keep-recent 2 2>&1)" || { echo "EVIDENCE-CLAIM fails: preview failed"; exit 1; }
for id in old-a old-b; do
    grep -Eq "^ +remove +conv +$id +[0-9]+ KiB" <<< "$dry_out" || { echo "EVIDENCE-CLAIM fails: missing $id size"; exit 1; }
done
bash "$tool" run --keep-recent 2 --apply --copy-confirmed --dry-run >/dev/null || { echo "EVIDENCE-CLAIM fails: explicit preview failed"; exit 1; }
[ "$(listing)" = "$before" ] || { echo "EVIDENCE-CLAIM fails: the dry run changed the provider home"; exit 1; }
printf '%s\n' "$dry_out" | shown
echo "   file listing before and after the dry run: identical (paths, sizes and modification times)"

echo "3. --apply alone is refused, deletes nothing"
bash "$tool" run --apply 2>&1 | shown
[ "${PIPESTATUS[0]}" -eq 2 ] && [ "$(listing)" = "$before" ] || { echo "EVIDENCE-CLAIM fails: --apply alone was not refused cleanly"; exit 1; }

echo "4. the real run: both flags"
bash "$tool" run --apply --copy-confirmed --older-than 180 --keep-recent 2 2>&1 | shown
for gone in conversations/old-a.db conversations/old-a.db-wal conversations/old-b.db brain/old-a/.system_generated brain/old-b/.system_generated; do
    [ ! -e "$acp/$gone" ] || { echo "EVIDENCE-CLAIM fails: $gone is still there"; exit 1; }
done
for kept in conversations/old-live.db brain/old-live/.system_generated/step.json conversations/recent-a.db conversations/recent-b.db brain/recent-b/.system_generated/step.json brain/old-a/task.md; do
    [ -e "$acp/$kept" ] || { echo "EVIDENCE-CLAIM fails: $kept was removed"; exit 1; }
done
echo "   removed: the old conversations and their logs; kept: the two newest, the live one, and the artifact files"
echo "EVIDENCE-CLAIM holds"
exit 0
