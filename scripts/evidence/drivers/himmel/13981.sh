#!/usr/bin/env bash
# evidence: stored clips are cleaned of page rendering data only where the fetched text has a certain end, the default run writes nothing, and restore gives every changed note back byte for byte.
# verify: fix
# mutate: marketplace/plugins/obsidian-triage/tools/harvest-clip-body-batch.py::                _atomic_write(backup, text)
# not-shown: the operator's vault and macOS: made-up notes stand in (https://help.obsidian.md/data-storage)
set -uo pipefail
export HARVEST_PAGE_LOOK=off

tool="$PWD/marketplace/plugins/obsidian-triage/tools/harvest-clip-body-batch.py"
w="$(mktemp -d "${TMPDIR:?}/ev-13981.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
export HOME="$w/home" LUNA_STATE_DIR="$w/state" PYTHONDONTWRITEBYTECODE=1
clips="$w/vault/Clippings"
mkdir -p "$HOME" "$clips" || exit 2
note() {
    printf -- '---\nsource: https://example.com/a\nharvest_status: ok\n---\n## Harvested content\n<!-- harvest-clips 2026-01-01 via local-headless (https://example.com/a) -->\n\nThe article text.\n\n<script>\nvar page = 1;\n</script>\n\n'
}
{ note; printf '## Source\n[https://example.com/a](https://example.com/a)\n\nmy own note\n'; } >"$clips/certain.md"
{ note; printf 'my own note\n'; } >"$clips/open.md"
cp "$clips/certain.md" "$w/certain.before"
cp "$clips/open.md" "$w/open.before"
bad=""

echo "1. the default run"
listed="$(python3 "$tool" "$w/vault" --strip-render-data 2>&1 | awk '/^DATA /{d++} /^SKIP /{s++} END{printf "notes to cut: %d, left alone: %d\n", d, s}')" || bad="$bad default-failed"
echo "$listed"
[ "$listed" = "notes to cut: 1, left alone: 1" ] || bad="$bad default-listed"
cmp -s "$clips/certain.md" "$w/certain.before" && [ ! -e "$w/state" ] || bad="$bad default-wrote"
echo "2. with --apply"
python3 "$tool" "$w/vault" --strip-render-data --apply 2>&1 | awk '/^DATA /{d++} /^SKIP /{s++} END{printf "notes to cut: %d, left alone: %d\n", d, s}'
grep -q '<script>' "$clips/certain.md" && bad="$bad not-cut"
grep -q '^my own note$' "$clips/certain.md" || bad="$bad own-note-lost"
cmp -s "$clips/open.md" "$w/open.before" || bad="$bad uncertain-changed"
echo "3. restore"
run="$(find "$w/state/clip-backups" -mindepth 1 -maxdepth 1 -type d 2>/dev/null)"
python3 "$tool" "$w/vault" --restore "${run:-$w/none}" 2>&1 | awk '/^BACK /{b++} /^(SKIP|FAIL) /{s++} END{printf "notes put back: %d, not put back: %d\n", b, s}' || bad="$bad restore-failed"
cmp -s "$clips/certain.md" "$w/certain.before" || bad="$bad not-restored"
if [ -z "$bad" ]; then echo "EVIDENCE-CLAIM holds"; exit 0; fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
