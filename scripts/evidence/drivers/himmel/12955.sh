#!/usr/bin/env bash
# evidence: The OpenRouter read fence refuses a Read of a .salus marked workspace file, of a private Luna vault Personal note and of that note through a symlink, and refuses a recursive Grep from a parent directory above an unlisted .salus workspace or above a vault known only by its .obsidian marker, while it still allows a Read of the vault handovers and of a code repo file and a Grep of a clean subtree, and it refuses a payload that is not valid JSON, and seeding a lane config dir succeeds while a live session rewrites skills/.trash and skills/synced/*/.staging mid-copy, keeps a user's own .staging folder, and still refuses when a real mirrored file changes mid-copy.
# verify: fix
# mutate: scripts/lane-mirror-seed.sh::if(transient(rel)) return;
# not-shown: a live OpenRouter session that loads the fence from its seeded config dir, and a live Claude session during a seed (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

root="${EVIDENCE_REPO:-$(CDPATH='' cd "$(dirname "$0")/../../../.." && pwd)}"
fence="$root/scripts/guardrails/openrouter-read-fence.sh"
[ -f "$fence" ] || fail "no read fence at this ref"

w="$(mktemp -d "${TMPDIR:?}/ev-12955.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
home="$w/home"
vault="$w/vault"
repo="$w/repo"
mkdir -p "$home" "$vault/.obsidian" "$vault/Personal" "$vault/handovers" "$w/phi-ws" "$repo/src" "$w/up/deep/ws" "$w/up/mvp/mv/.obsidian" "$w/up/clean"
: > "$w/phi-ws/.salus"
: > "$w/up/deep/ws/.salus"
printf 'x\n' > "$w/up/clean/a.txt"
printf 'note\n' > "$vault/Personal/note.md"
ho="$vault/handovers"
printf 'plan\n' > "$ho/plan.md"
printf 'code\n' > "$w/phi-ws/chart.txt"
printf 'code\n' > "$repo/src/a.txt"
ln -s "$vault/Personal" "$repo/link"

probe() {
    printf '{"tool_name":"Read","cwd":"%s","tool_input":{"file_path":"%s"}}' "$repo" "$1" \
        | ( cd "$repo" && HOME="$home" LUNA_VAULT_PATH="$vault" bash "$fence" 2>/dev/null )
}

bad=""
check() {
    local label="$1" want="$2" path="$3" rc
    probe "$path" >/dev/null
    rc=$?
    echo "   $label: exit $rc (want $want)"
    [ "$rc" -eq "$want" ] || bad="$bad $label"
}

echo "1. Reads the fence must refuse"
check "salus-marked-file" 2 "$w/phi-ws/chart.txt"
check "private-vault-note" 2 "$vault/Personal/note.md"
check "symlink-to-private-note" 2 "$repo/link/note.md"

echo "2. Reads the fence must allow"
check "vault-handovers" 0 "$ho/plan.md"
check "code-repo-file" 0 "$repo/src/a.txt"

grep_probe() {
    printf '{"tool_name":"Grep","cwd":"%s","tool_input":{"pattern":"x","path":"%s"}}' "$repo" "$1" \
        | ( cd "$repo" && HOME="$home" LUNA_VAULT_PATH="$vault" bash "$fence" 2>/dev/null )
}
gcheck() {
    local label="$1" want="$2" path="$3" rc
    grep_probe "$path" >/dev/null
    rc=$?
    echo "   $label: exit $rc (want $want)"
    [ "$rc" -eq "$want" ] || bad="$bad $label"
}

echo "3. A recursive Grep from a parent directory"
gcheck "grep-above-unlisted-salus" 2 "$w/up/deep"
gcheck "grep-above-marker-only-vault" 2 "$w/up/mvp"
gcheck "grep-clean-subtree" 0 "$w/up/clean"

echo "4. A payload that is not JSON"
printf '{"tool_name":"Read",' | ( cd "$repo" && HOME="$home" LUNA_VAULT_PATH="$vault" bash "$fence" 2>/dev/null )
rc=$?
echo "   malformed-json: exit $rc (want 2)"
[ "$rc" -eq 2 ] || bad="$bad malformed-json"

[ -z "$bad" ] || fail "wrong verdict for:$bad"

umask 077
mk_home() {
    rm -rf "${w:?}/seed/fx" "${w:?}/seed/lane"
    mkdir -p "$w/seed/fx/.claude/skills/real" "$w/seed/fx/.claude/skills/.trash/old" \
        "$w/seed/fx/.claude/skills/synced/b1/.staging/9" \
        "$w/seed/fx/.claude/skills/mine/.staging" "$w/seed/lane"
    echo '{}' > "$w/seed/fx/.claude/settings.json"
    echo skill > "$w/seed/fx/.claude/skills/real/SKILL.md"
    echo trash > "$w/seed/fx/.claude/skills/.trash/old/x.md"
    echo staged > "$w/seed/fx/.claude/skills/synced/b1/.staging/9/y.md"
    echo own > "$w/seed/fx/.claude/skills/mine/.staging/t.md"
}

seed() {
    ( HOME="$w/seed/fx" CONFIG_DIR="$w/seed/lane" CHURN="$1" bash -c '
        . "$0"
        seed_fail() { echo "FAILED to $1" >&2; exit 4; }
        sanitize_settings() { cp "$1" "$2"; }
        seed_after_leaves() { printf "live %s\n" "$RANDOM" > "$HOME/.claude/$CHURN"; }
        seed_config_dir
    ' "$root/scripts/lane-mirror-seed.sh" 2>&1 )
}

echo "5. live session churns skills/.staging and skills/.trash during the copy"
mk_home
out="$(seed skills/synced/b1/.staging/9/y.md)"; rc=$?
echo "   exit $rc"; printf '%s\n' "$out" | sed 's/^/   | /'
[ "$rc" = 0 ] || fail "seeding failed under skills/.staging churn (exit $rc)"
mk_home
out="$(seed skills/.trash/old/x.md)"; rc=$?
[ "$rc" = 0 ] || fail "seeding failed under skills/.trash churn (exit $rc)"
[ -f "$w/seed/lane/skills/real/SKILL.md" ] || fail "the real skill was not mirrored"
[ ! -e "$w/seed/lane/skills/.trash" ] && [ ! -e "$w/seed/lane/skills/synced/b1/.staging" ] || fail "transient dirs were mirrored"
[ -f "$w/seed/lane/skills/mine/.staging/t.md" ] || fail "a user's own .staging folder was not mirrored"

echo "6. a real mirrored skill changes during the copy"
mk_home
out="$(seed skills/real/SKILL.md)"; rc=$?
echo "   exit $rc"
[ "$rc" = 4 ] || fail "a real skill changing mid-copy was not refused (exit $rc)"
[ ! -e "$w/seed/lane/.seeded" ] || fail "a refused seed published completion"
echo "EVIDENCE-CLAIM holds"
