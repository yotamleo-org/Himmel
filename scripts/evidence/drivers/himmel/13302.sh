#!/usr/bin/env bash
# evidence: The Telegram harness saves its report in the caller's folder for a relative --json path, with one result per path, a stored approval and a command delivered to the thread.
# verify: fix
# not-shown: a real chat on the Bot API (https://core.telegram.org/bots/api), a real T3 thread (the --throwaway-thread flag), and the model runs behind the private chat and the front desk
# mutate: scripts/telegram/e2e/harness.ts::args[jsonIdx + 1] = resolve(
# tools: bun
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() {
    local log="${2:-${tmp:-}/err}"
    echo "setup: $1"
    if [ -n "${tmp:-}" ] && [ -s "$log" ]; then
        case "$log" in "$tmp"/*) ;; *) exit 2 ;; esac
        tail -n 5 "$log" | awk -v root="$tmp" '
            tolower($0) ~ /authorization|bearer|password|secret|token|api[-_]?key/ { print "<redacted>"; next }
            {
                while ((p = index($0, root))) $0 = substr($0, 1, p-1) "<scratch>" substr($0, p+length(root))
                for (i = 1; i <= NF; i++) {
                    if (index($i, "<scratch>")) $i = "<scratch>"
                    else if (length($i) > 22 || ($i !~ /^[a-zA-Z.,:()_-]+$/ && $i !~ /^[0-9][0-9]?[0-9]?$/)) $i = "<redacted>"
                }
                print
            }'
    fi
    exit 2
}

[ -n "${TMPDIR:-}" ] || setup 'missing scratch root'
tmp="$(mktemp -d "${TMPDIR:?}/ev-tg-e2e.XXXXXX" 2>/dev/null)" || setup 'cannot make scratch folder' # prim-ok: the recorder supplies a private scratch root
trap 'rm -rf "$tmp"' EXIT
exec 2>"$tmp/err" || setup 'cannot capture diagnostics'
cd "${EVIDENCE_REPO:-.}" || setup 'no checkout'
harness="$PWD/scripts/telegram/e2e/harness.ts"
[ -f "$harness" ] || setup 'missing harness'

echo "1. every row against the real poller with a relative report path"
(cd "$tmp" && TMPDIR="$tmp" bun "$harness" --json rows.json) >"$tmp/table"
rc=$?
[ "$rc" -le 1 ] || setup 'cannot run the harness'
if [ ! -e "$tmp/rows.json" ]; then
    [ "$rc" -eq 0 ] || setup 'harness stopped before writing a report'
    fail "no report in the caller's folder"
fi
why="$(bun run - "$tmp/rows.json" <<'JS'
const rows = await Bun.file(process.argv.at(-1)).json();
if (!Array.isArray(rows)) throw new TypeError("expected an array of rows");
const ids = "1.1 1.2 1.3 1.4a 1.4b 1.4c 1.4d 1.5 1.6 1.7 1.8 1.9 1.10 1.11 1.12 1.13 1.14 1.15 1.16 M1 M2 2.1 2.2 2.3 2.4 2.5 2.6 2.7 2.8 2.9 2.10".split(" ");
function check() {
    for (const id of ids) {
        const matches = rows.filter((r) => r?.id === id);
        if (!matches.length) return "missing row " + id;
        if (matches.length > 1) return "repeated row " + id;
        if (id !== "1.6" && id !== "1.13") continue;
        if (matches[0].status !== "pass") return "row " + id + " did not pass";
        if (id === "1.6" && !Number.isFinite(matches[0].ms?.thread)) return "no delivery time for row 1.6";
    }
    return "";
}
console.log(check());
JS
)" || setup 'cannot read the report'
[ -z "$why" ] || fail "$why"
[ "$rc" -eq 0 ] || setup 'another harness path failed'
echo "   one result per path, command delivered (1.6), approval stored (1.13)"

echo "2. the HTTP front, and sudo refused in the harness"
TMPDIR="$tmp" bun test ./scripts/telegram/e2e/harness.test.ts -t 'HTTP|sudo|row ' >"$tmp/test" 2>&1 || setup 'harness checks failed' "$tmp/test"
echo "EVIDENCE-CLAIM holds"
