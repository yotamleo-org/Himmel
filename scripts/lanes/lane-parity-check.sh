#!/usr/bin/env bash
# scripts/lanes/lane-parity-check.sh - fails when a guard is wired on one CLI lane
# (Claude Code, Codex CLI, Gemini through Antigravity) and missing on another without a recorded reason.
# Exit: 0 pass, 1 drift found, 2 usage or unreadable input.
set -uo pipefail

case "${1:-}" in
    -h|--help)
        cat <<'HELP'
lane-parity-check.sh - fails when a guard is wired on one CLI lane and missing on another.

usage: lane-parity-check.sh [--root DIR] [--doc FILE]

The lanes are Claude Code, Codex CLI, Gemini (through Antigravity).

exit: 0 the lanes agree, or each gap has a recorded reason; 1 a gap without one;
      2 usage or an unreadable file (this help too, so it never reads as a pass)
HELP
        exit 2 ;;
esac

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
DOC=""

while [ $# -gt 0 ]; do
    case "$1" in
        --root) [ $# -ge 2 ] || { echo "lane-parity-check: --root needs a value" >&2; exit 2; }; ROOT="$2"; shift 2 ;;
        --doc) [ $# -ge 2 ] || { echo "lane-parity-check: --doc needs a value" >&2; exit 2; }; DOC="$2"; shift 2 ;;
        *) echo "lane-parity-check: unknown argument: $1" >&2; exit 2 ;;
    esac
done
[ -n "$DOC" ] || DOC="$ROOT/docs/internals/lane-parity.md"

command -v jq >/dev/null 2>&1 || { echo "lane-parity-check: jq not on PATH" >&2; exit 2; }

CLAUDE_SRC=("$ROOT/.claude/settings.json" "$ROOT/marketplace/plugins/himmel-ops/hooks/hooks.json")
CODEX_SRC="$ROOT/.codex/hooks.json"
ADAPTER="$ROOT/scripts/hooks/antigravity-hook-adapter.sh"
AGY_HOOKS="$ROOT/.agents/hooks.json"
for f in "${CLAUDE_SRC[@]}" "$CODEX_SRC" "$ADAPTER" "$AGY_HOOKS" "$DOC"; do
    { [ -f "$f" ] && [ -r "$f" ]; } || { echo "lane-parity-check: missing or unreadable input: $f" >&2; exit 2; }
done

[ -r "$HERE/../lib/prim.sh" ] || { echo "lane-parity-check: scripts/lib/prim.sh unreadable" >&2; exit 2; }
# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh"
T="$(tmpdir)" || exit 2
trap 'rm -rf "$T"' EXIT

names_of() {
    { grep -oE '[A-Za-z0-9_-]+\.sh' || true; } | { grep -vxE 'run-node\.sh|resolve-node\.sh|ask-program\.sh|run-hook\.sh|antigravity-hook-adapter\.sh|himmel-scope\.sh' || true; } | sort -u
}

: > "$T/claude.raw"
for f in "${CLAUDE_SRC[@]}"; do
    jq -r '.hooks.PreToolUse[]?.hooks[]?.command // empty' "$f" >> "$T/claude.raw" || { echo "lane-parity-check: unreadable json: $f" >&2; exit 2; }
done
names_of < "$T/claude.raw" > "$T/claude.txt"

node "$HERE/../codex/hook-chains.mjs" "$CODEX_SRC" > "$T/codex.json" \
    || { echo "lane-parity-check: cannot read the checks of $CODEX_SRC" >&2; exit 2; }
codex_cmds="$(jq -r '.hooks.PreToolUse[]?.hooks[]?.command // empty' "$T/codex.json")" \
    || { echo "lane-parity-check: unreadable json: $CODEX_SRC" >&2; exit 2; }
printf '%s\n' "$codex_cmds" | sed 's/.*--sandbox//' | tr '+' '\n' | names_of > "$T/codex.txt"

sed -n '/^build_claude_payload() {/,$p' "$ADAPTER" | sed -e 's/^[[:space:]]*#.*//' -e 's/[[:space:]]#.*//' | names_of > "$T/antigravity.txt"

cat "$T/claude.txt" "$T/codex.txt" "$T/antigravity.txt" | sort -u > "$T/all.txt"

: > "$T/claude.post.raw"
for f in "${CLAUDE_SRC[@]}"; do
    jq -r '.hooks.PostToolUse[]?.hooks[]?.command // empty' "$f" >> "$T/claude.post.raw" || { echo "lane-parity-check: unreadable json: $f" >&2; exit 2; }
done
names_of < "$T/claude.post.raw" > "$T/claude.post.txt"
jq -r '.hooks.PostToolUse[]?.hooks[]?.command // empty' "$T/codex.json" | sed 's/.*--sandbox//' | tr '+' '\n' | names_of > "$T/codex.post.txt"
if jq -e '[.[]?.PostToolUse[]?] | length > 0 and all(.matcher == "*" and ([.hooks[]?.command] | length > 0 and all(contains("antigravity-hook-adapter.sh") and contains("--event PostToolUse"))))' "$AGY_HOOKS" >/dev/null 2>&1; then
    sed -n '/^run_post_markers() {/,/^}/p' "$ADAPTER" | sed -e 's/^[[:space:]]*#.*//' -e 's/[[:space:]]#.*//' | names_of > "$T/antigravity.post.txt"
else
    : > "$T/antigravity.post.txt"
fi

if ! grep -q '<!-- BEGIN cli-lane-parity -->' "$DOC" || ! grep -q '<!-- END cli-lane-parity -->' "$DOC"; then
    echo "lane-parity-check: anchor <!-- BEGIN/END cli-lane-parity --> missing in $DOC" >&2
    exit 1
fi

awk '
    /<!-- BEGIN cli-lane-parity -->/ { f = 1; next }
    /<!-- END cli-lane-parity -->/   { f = 0 }
    f && /^[[:space:]]*\|/ { print }
' "$DOC" > "$T/rows.txt"

FAIL=0
ROWS=0
GUARDS=0
: > "$T/rowed.txt"

trim() {
    local s="$1"
    s="${s#"${s%%[![:space:]]*}"}"
    s="${s%"${s##*[![:space:]]}"}"
    printf '%s' "$s"
}

bad() { echo "FAIL $1" >&2; FAIL=$((FAIL + 1)); }

LANES="claude codex antigravity"
seen_header=0
while IFS= read -r line; do
    case "$line" in
        *[A-Za-z]*) ;;
        *) continue ;;
    esac
    core="${line#*|}"
    core="${core%|*}"
    IFS='|' read -ra cells <<< "$core"
    if [ "$seen_header" = 0 ]; then
        seen_header=1
        h="$(trim "${cells[0]:-}")|$(trim "${cells[1]:-}")|$(trim "${cells[2]:-}")|$(trim "${cells[3]:-}")"
        [ "$h" = "capability|claude|codex|antigravity" ] || { bad "header is '$h', want capability|claude|codex|antigravity"; break; }
        continue
    fi
    if [ "${#cells[@]}" -ne 4 ]; then
        bad "row has ${#cells[@]} cells, want 4: $line"
        continue
    fi
    cap="$(trim "${cells[0]}")"
    cap="${cap//\`/}"
    ROWS=$((ROWS + 1))
    hook=""
    case "$cap" in
        guard:*.sh) hook="${cap#guard:}"; GUARDS=$((GUARDS + 1)); printf '%s\n' "$hook" >> "$T/rowed.txt" ;;
        guard:*) bad "$cap: a guard row names a .sh hook"; continue ;;
    esac
    i=0
    for lane in $LANES; do
        i=$((i + 1))
        cell="$(trim "${cells[$i]}")"
        cell="${cell//\`/}"
        tok="${cell%%:*}"
        tok="$(trim "$tok")"
        reason=""
        case "$cell" in *:*) reason="$(trim "${cell#*:}")" ;; esac
        case "$tok" in
            has) ;;
            structural|gap-ticketed)
                [ -n "$reason" ] || { bad "$cap [$lane]: '$tok' with no recorded reason"; continue; } ;;
            *) bad "$cap [$lane]: cell '$cell' is not has, structural: <reason> or gap-ticketed: <reason>"; continue ;;
        esac
        if [ -n "$hook" ]; then
            if grep -qxF "$hook" "$T/$lane.txt"; then wired=1; else wired=0; fi
            if [ "$tok" = has ] && [ "$wired" = 0 ]; then
                bad "$cap [$lane]: the table says has, the $lane wiring does not carry $hook"
            elif [ "$tok" != has ] && [ "$wired" = 1 ]; then
                bad "$cap [$lane]: the table records '$tok' but the $lane wiring carries $hook (stale reason)"
            fi
        fi
    done
done < "$T/rows.txt"

[ "$seen_header" = 1 ] || bad "no table rows between the cli-lane-parity anchors"

REQUIRED_COMBOS="
claude PreToolUse Bash block-read-secrets.sh
claude PreToolUse Read block-read-secrets.sh
claude PreToolUse Bash block-destructive-commands.sh
claude PreToolUse Bash block-docker-privesc.sh
antigravity PreToolUse Bash block-read-secrets.sh
antigravity PreToolUse Bash block-destructive-commands.sh
"
agy_arm_of() {
    case "$1" in Bash) echo run_command ;; Read) echo read_file ;; Edit) echo edit_file ;; Write) echo write_file ;; *) echo "$1" ;; esac
}
combo_wired() {
    local lane="$1" tool="$2" hook="$3" f arm names
    case "$lane" in
        claude)
            for f in "${CLAUDE_SRC[@]}"; do
                jq -e --arg t "$tool" --arg h "$hook" '[.hooks.PreToolUse[]? | select((.matcher // "*") as $m | $m == "*" or $m == "" or ($t | test("^(" + $m + ")$"))) | .hooks[]?.command // empty | select(contains($h))] | length > 0' "$f" >/dev/null 2>&1 && return 0
            done
            return 1 ;;
        antigravity)
            arm="$(agy_arm_of "$tool")"
            names="$(sed -n '/^build_claude_payload() {/,$p' "$ADAPTER" | sed -e 's/^[[:space:]]*#.*//' -e 's/[[:space:]]#.*//' \
                | awk -v a="    $arm)" '$0 == a { f = 1; next } f && /^        ;;/ { f = 0 } f' | names_of)"
            grep -qxF "$hook" <<< "$names" ;;
        *) return 1 ;;
    esac
}
while read -r lane event tool hook; do
    [ -n "$lane" ] || continue
    combo_wired "$lane" "$tool" "$hook" || bad "combination ($lane, $event, $tool, $hook): the guard is not wired on that tool for that lane"
done <<< "$REQUIRED_COMBOS"

sort -u "$T/rowed.txt" > "$T/rowed.sorted"
while IFS= read -r h; do
    grep -qxF "$h" "$T/rowed.sorted" || bad "guard:$h is wired on a lane and has no row in the table"
done < "$T/all.txt"

for lane in $LANES; do
    grep -qxF peer-taint-gate.sh "$T/$lane.txt" || continue
    for m in peer-taint-mark.sh phi-read-mark.sh detect-token-in-output.sh; do
        grep -qxF "$m" "$T/$lane.post.txt" || bad "marker pair [$lane]: peer-taint-gate.sh is wired but $m is not on its PostToolUse wiring, so the session is never marked"
    done
done

if [ "$FAIL" -eq 0 ]; then
    echo "lane-parity-check: PASS ($ROWS rows, $GUARDS guard rows)"
    exit 0
fi
echo "lane-parity-check: FAIL ($FAIL problems)" >&2
exit 1
