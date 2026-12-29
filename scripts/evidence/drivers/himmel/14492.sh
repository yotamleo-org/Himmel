#!/usr/bin/env bash
# evidence: of two session ends one after the other the first starts a where-are-we collection and the second, within 30 minutes, starts none
# verify: feature
# mutate: scripts/hooks/refresh-where-are-we-on-end.sh::touch "$_wa_attempt" 2>/dev/null || true
# not-shown: the real collector and its GitHub and Jira reads (a stand-in counts the starts), the stop queue (the hook runs its job at once here), the 30 minute edge itself, and macOS
set -u

ROOT="${EVIDENCE_REPO:-$PWD}"
no() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup: $1"; exit 2; }
work="$(mktemp -d "${TMPDIR:?}/ev-14492.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/repo" "$work/state" "$work/scratch-user" || setup "no folders"
export HOME="$work/scratch-user" HIMMEL_REPO="$work/repo" WHERE_ARE_WE_STATE_DIR="$work/state"
export HIMMEL_WHERE_ARE_WE=1 HIMMEL_DETACH_INLINE=1
export HIMMEL_WHERE_ARE_WE_COLLECT_CMD="echo start >> '$work/starts'"

count() { if [ -f "$work/starts" ]; then wc -l < "$work/starts" | tr -d ' '; else echo 0; fi; }
for end in 1 2; do
    printf '{"reason":"other"}' | bash "$ROOT/scripts/hooks/refresh-where-are-we-on-end.sh" || setup "the hook did not exit 0"
    echo "collections started after session end $end: $(count)"
    [ "$end" != 1 ] || [ "$(count)" = 1 ] || no "the first session end started no collection"
done
[ "$(count)" = 1 ] || no "the second session end started another collection"
echo "EVIDENCE-CLAIM holds"
