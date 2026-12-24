#!/usr/bin/env bash
# evidence: The OpenRouter read fence refuses a Read of a .salus marked workspace file, of a private Luna vault Personal note and of that note through a symlink, and refuses a recursive Grep from a parent directory above an unlisted .salus workspace or above a vault known only by its .obsidian marker, while it still allows a Read of the vault handovers and of a code repo file and a Grep of a clean subtree, and it refuses a payload that is not valid JSON.
# verify: feature
# mutate: scripts/guardrails/openrouter-read-fence.sh::hit("a vault known by its .obsidian marker
# not-shown: a live OpenRouter session that loads the fence from its seeded config dir (https://github.com/yotamleo-org/Himmel)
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
echo "EVIDENCE-CLAIM holds"
