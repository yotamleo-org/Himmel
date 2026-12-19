#!/usr/bin/env bash
# evidence: seeding a lane config dir succeeds while a live session rewrites skills/.trash and skills/synced/*/.staging mid-copy, and still refuses when a real mirrored file changes mid-copy
# not-shown: a live Claude session and the full claude-openrouter launcher
# mutate: scripts/lane-mirror-seed.sh:27
set -u
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
repo="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-12955.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'chmod -R u+rwX "$w"; rm -rf "$w"' EXIT

mk_home() {
    rm -rf "${w:?}/home" "${w:?}/lane"
    mkdir -p "$w/home/.claude/skills/real" "$w/home/.claude/skills/.trash/old" \
        "$w/home/.claude/skills/synced/b1/.staging/9" "$w/lane"
    echo '{}' > "$w/home/.claude/settings.json"
    echo skill > "$w/home/.claude/skills/real/SKILL.md"
    echo trash > "$w/home/.claude/skills/.trash/old/x.md"
    echo staged > "$w/home/.claude/skills/synced/b1/.staging/9/y.md"
}

seed() {
    ( HOME="$w/home" CONFIG_DIR="$w/lane" CHURN="$1" bash -c '
        . "$0"
        seed_fail() { echo "FAILED to $1" >&2; exit 4; }
        sanitize_settings() { cp "$1" "$2"; }
        seed_after_leaves() { printf "live %s\n" "$RANDOM" > "$HOME/.claude/$CHURN"; }
        seed_config_dir
    ' "$repo/scripts/lane-mirror-seed.sh" 2>&1 )
}

echo "1. live session churns skills/.staging and skills/.trash during the copy"
mk_home
out="$(seed skills/synced/b1/.staging/9/y.md)"; rc=$?
echo "   exit $rc"; printf '%s\n' "$out" | sed 's/^/   | /'
[ "$rc" = 0 ] || fail "seeding failed under skills/.staging churn (exit $rc)"
mk_home
out="$(seed skills/.trash/old/x.md)"; rc=$?
[ "$rc" = 0 ] || fail "seeding failed under skills/.trash churn (exit $rc)"
[ -f "$w/lane/skills/real/SKILL.md" ] || fail "the real skill was not mirrored"
[ ! -e "$w/lane/skills/.trash" ] && [ ! -e "$w/lane/skills/synced/b1/.staging" ] || fail "transient dirs were mirrored"

echo "2. a real mirrored skill changes during the copy"
mk_home
out="$(seed skills/real/SKILL.md)"; rc=$?
echo "   exit $rc"
[ "$rc" = 4 ] || fail "a real skill changing mid-copy was not refused (exit $rc)"
[ ! -e "$w/lane/.seeded" ] || fail "a refused seed published completion"
echo "EVIDENCE-CLAIM holds"
