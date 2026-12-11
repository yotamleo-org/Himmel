#!/usr/bin/env bash
# Platform guard (posix-bash): POSIX bash 3.2+.

set -uo pipefail
export LC_ALL=C

usage() { echo "usage: check-state-db-writes.sh [--root <dir>] [--names] [<file>...]" >&2; exit 2; }

root="" names=0 files=()
while [ $# -gt 0 ]; do
    case "$1" in
        --root)  [ $# -ge 2 ] && [ -z "$root" ] || usage; root="$2"; shift 2 ;;
        --names) names=1; shift ;;
        -*)      usage ;;
        *)       files+=("$1"); shift ;;
    esac
done

if [ -z "$root" ]; then
    root="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/../.." && pwd)" || usage
fi
root="$(cd "$root" 2>/dev/null && pwd)" || { echo "check-state-db-writes: no such root" >&2; exit 2; }

NAME_RE='himmel-state\.db|HIMMEL_STATE_DB_DIR'
TELEMETRY_RE='himmel-telemetry\.db|HIMMEL_TELEMETRY_DB_DIR'
TELEMETRY_API_RE='openTelemetryWriter|backupTelemetryHistory'
GATE_RE="$TELEMETRY_RE|scripts/telemetry/|[.][.]/telemetry/"

scope() {
    local f="${1#./}" rel
    case "$f" in /*) ;; *) [ -e "$f" ] || f="$root/$f" ;; esac
    rel="${f#"$root"/}"
    case "$rel" in
        scripts/lint/check-state-db-writes.sh|scripts/lint/test-check-state-db-writes.sh) return ;;
        scripts/*|marketplace/*) ;;
        *) return ;;
    esac
    case "$rel" in
        *.sh|*.bash|*.mjs|*.js|*.cjs|*.ts|*.tsx|*.mts|*.py) ;;
        *) return ;;
    esac
    [ -f "$root/$rel" ] && printf '%s\n' "$rel"
}

list() {
    if [ "${#files[@]}" -gt 0 ]; then
        local f
        for f in "${files[@]}"; do scope "$f"; done
    else
        local d
        for d in scripts marketplace; do
            [ -d "$root/$d" ] || continue
            find "$root/$d" -type f \( -name '*.sh' -o -name '*.bash' -o -name '*.mjs' -o -name '*.js' \
                -o -name '*.cjs' -o -name '*.ts' -o -name '*.tsx' -o -name '*.mts' -o -name '*.py' \) -not -path '*/node_modules/*' -print |
                while IFS= read -r p; do scope "$p"; done
        done
    fi
}

targets="$(list | sort -u)" || exit 2
rc=0

if [ "$names" -eq 1 ]; then
    while IFS= read -r rel; do
        [ -n "$rel" ] || continue
        case "$rel" in scripts/state/*|scripts/*/test-*|scripts/test-*) continue ;; esac
        [ -r "$root/$rel" ] || { echo "check-state-db-writes: cannot read $rel" >&2; exit 2; }
        grep -qE "$NAME_RE" "$root/$rel" && printf '%s\n' "$rel"
    done <<EOF
$targets
EOF
    exit 0
fi

telemetry_opens() {
    python3 - "$root/$1" "$1" "$2" "$3" <<'PYTHON'
import re
import sys

file, rel, label, pattern = sys.argv[1:]
source = open(file, encoding="utf-8").read()
name = re.compile(pattern)
# Direct bindings and alias chains cover the usual split path / open pattern.
bindings = set()
assignments = re.findall(r"(?m)(?:^|[;\n])\s*(?:export\s+)?(?:const\s+|let\s+|var\s+)?(\w+)\s*(?::[^=\n]+)?=([^;\n]*(?:\n[ \t]+[^;\n]*)*)", source)
def mentions(value):
    return name.search(value) or any(re.search(r"(?<![\w])" + re.escape(b) + r"(?![\w]|\s*[.\[])", value) for b in bindings)

for _ in range(len(assignments)):
    added = {key for key, value in assignments if mentions(value)} - bindings
    if not added:
        break
    bindings.update(added)

forms = {"DatabaseSync": "DatabaseSync", "Database": "Database", "Database.open": "Database", "sqlite3.connect": "sqlite3.connect"}
for original, alias in re.findall(r"\b(DatabaseSync|Database)\s*(?:as|:)\s*(\w+)", source):
    forms[alias] = original
    if original == "Database":
        forms[alias + ".open"] = original
for alias in re.findall(r"(?m)^\s*import\s+sqlite3\s+as\s+(\w+)", source):
    forms[alias + ".connect"] = "sqlite3.connect"

def expression(start):
    # Parentheses inside string literals do not terminate the call.
    depth = 1
    quote = None
    escape = False
    for end in range(start, len(source)):
        c = source[end]
        if quote:
            if escape:
                escape = False
            elif c == "\\":
                escape = True
            elif c == quote:
                quote = None
        elif c in ("'", '"', "`"):
            quote = c
        elif c == "(":
            depth += 1
        elif c == ")":
            depth -= 1
            if depth == 0:
                return source[start:end]
    return source[start:]

def report(offset, form):
    print(f"{label} {rel}:{source.count(chr(10), 0, offset)+1} {form}")

for call in re.finditer(r"\b(?:openTelemetryWriter|backupTelemetryHistory)\b", source) if label == "TELEMETRY-DB-WRITE" else ():
    if re.search(r"telemetry/(?:db|ingest-t3)(?:\.mjs)?", source):
        report(call.start(), "telemetry writer API")

for spelling, driver in forms.items():
    for call in re.finditer(r"(?<![\w.])" + re.escape(spelling) + r"\s*\(", source):
        expr = expression(call.end())
        if not mentions(expr):
            continue
        masked = re.sub(r"""(?s)"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|`(?:\\.|[^`\\])*`|/\*.*?\*/|//[^\n]*""", " ", expr)
        options = re.search(r",\s*\{([^{}]*)\}\s*$", masked)
        property_name = "readOnly" if driver == "DatabaseSync" else "readonly"
        readonly = (options and re.findall(r"\b" + property_name + r"\s*:\s*(\w+)", options[1]) == ["true"]
                    if driver != "sqlite3.connect"
                    else re.search(r"mode=ro(?:[&'\" ]|$)", expr) and re.search(r",\s*uri\s*=\s*True\b", masked))
        if not readonly:
            report(call.start(), driver)

# Shell/CLI continuation lines belong to one invocation.
for line in re.finditer(r"(?m)^(?:[^\n]*\\\n)*[^\n]*", source):
    expr = line[0].replace("\\\n", " ")
    if re.search(r"\bsqlite3\s+", expr) and mentions(expr) and not re.search(r"(?<!\S)-readonly(?!\S)", expr):
        report(line.start(), "sqlite3")
PYTHON
}

has_re() { grep -qE -- "$1" <<<"$text"; }

while IFS= read -r rel; do
    [ -n "$rel" ] || continue
    [ -r "$root/$rel" ] || { echo "check-state-db-writes: cannot read $rel" >&2; exit 2; }
    case "${rel##*/}" in
        ready-check.sh|go.sh|go-gate.sh|merge-on-green.sh)
            if grep -nE "$GATE_RE" "$root/$rel" >/dev/null; then
                echo "TELEMETRY-GATE-ISOLATION $rel:$(grep -nE "$GATE_RE" "$root/$rel" | head -1 | cut -d: -f1)"
                rc=1
            fi ;;
    esac
    case "$rel" in
        scripts/telemetry/*) ;;
        *)
            if grep -qE "$TELEMETRY_RE|$TELEMETRY_API_RE" "$root/$rel"; then
                if ! hits="$(telemetry_opens "$rel" TELEMETRY-DB-WRITE "$TELEMETRY_RE")"; then
                    echo "TELEMETRY-DB-WRITE scan failed: $rel" >&2; rc=1
                elif [ -n "$hits" ]; then printf '%s\n' "$hits"; rc=1; fi
            fi ;;
    esac
    case "$rel" in scripts/state/*) continue ;; esac
    state_hits=""
    while IFS= read -r hit; do
        n="${hit%%:*}"; text="${hit#*:}"
        form=""
        if has_re 'sqlite3[[:space:]]' && ! has_re '-readonly'; then
            form="sqlite3"
        elif has_re 'DatabaseSync[[:space:]]*\(' && ! has_re 'readOnly:[[:space:]]*true'; then
            form="DatabaseSync"
        elif has_re '(^|[^A-Za-z0-9_])Database[[:space:]]*\(' && ! has_re 'readonly:[[:space:]]*true'; then
            form="Database"
        elif has_re 'sqlite3\.connect[[:space:]]*\(' && ! has_re 'mode=ro'; then
            form="sqlite3.connect"
        fi
        if [ -n "$form" ]; then
            state_hits="$state_hits
STATE-DB-WRITE $rel:$n $form"
        fi
    done <<EOF
$(grep -nE "$NAME_RE" "$root/$rel" 2>/dev/null)
EOF
    if grep -qE "$NAME_RE" "$root/$rel" && case "$rel" in scripts/*/test-*|scripts/test-*) false ;; esac; then
        if ! hits="$(telemetry_opens "$rel" STATE-DB-WRITE "$NAME_RE")"; then
            echo "STATE-DB-WRITE scan failed: $rel" >&2; rc=1
        else state_hits="$state_hits
$hits"; fi
    fi
    state_hits="$(printf '%s\n' "$state_hits" | grep . | sort -u)"
    if [ -n "$state_hits" ]; then printf '%s\n' "$state_hits"; rc=1; fi
done <<EOF
$targets
EOF

[ "$rc" -eq 0 ] && echo "state-db-writes: ok"
exit "$rc"
