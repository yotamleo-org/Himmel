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

NAME_RE='himmel-(state|telemetry)\.db|HIMMEL_(STATE|TELEMETRY)_DB_DIR'
TELEMETRY_RE='himmel-telemetry\.db|HIMMEL_TELEMETRY_DB_DIR'

scope() {
    local f="${1#./}" rel
    case "$f" in /*) ;; *) [ -e "$f" ] || f="$root/$f" ;; esac
    rel="${f#"$root"/}"
    case "$rel" in
        scripts/lint/check-state-db-writes.sh|scripts/lint/test-check-state-db-writes.sh) return ;;
        scripts/*|marketplace/*) ;;
        *) return ;;
    esac
    [ -f "$root/$rel" ] || return 0
    case "${rel##*/}" in
        *.sh|*.bash|*.mjs|*.js|*.cjs|*.ts|*.tsx|*.mts|*.py) ;;
        *.*) return ;;
        *) [ ! -r "$root/$rel" ] || [ "$(head -c 2 -- "$root/$rel" | tr -d '\0')" = '#!' ] || return 0 ;;
    esac
    printf '%s\n' "$rel"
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
                -o -name '*.cjs' -o -name '*.ts' -o -name '*.tsx' -o -name '*.mts' -o -name '*.py' -o ! -name '*.*' \) -not -path '*/node_modules/*' -print |
                while IFS= read -r p; do scope "$p"; done
        done
    fi
}

search() {
    local said
    { said="$(cd "$root" && printf '%s\n' "$1" | tr '\n' '\0' |
        xargs -0 sh -c "grep -lE -e \"\$0\" -- \"\$@\"; [ \$? -le 1 ]" "$NAME_RE" 2>&1 >&3)"; } 3>&1 && return 0
    [ -n "$said" ] && ! grep -v ': No such file or directory$' <<<"$said" >&2
}

targets="$(list | sort -u)" || exit 2
rc=0

if [ "$names" -eq 1 ]; then
    name_targets=()
    unreadable=""
    while IFS= read -r rel; do
        [ -n "$rel" ] || continue
        case "$rel" in scripts/state/*|scripts/*/test-*|scripts/test-*|scripts/evidence/drivers/*) continue ;; esac
        [ -e "$root/$rel" ] || continue
        [ -r "$root/$rel" ] || { unreadable="$rel"; break; }
        name_targets+=("$rel")
    done <<EOF
$targets
EOF
    if [ "${#name_targets[@]}" -gt 0 ]; then
        search "$(printf '%s\n' "${name_targets[@]}")" ||
            { echo "check-state-db-writes: cannot search the targets" >&2; exit 2; }
    fi
    [ -z "$unreadable" ] || { echo "check-state-db-writes: cannot read $unreadable" >&2; exit 2; }
    exit 0
fi

db_opens() {
    python3 -I - "$root/$1" "$1" "$2" "$3" <<'PYTHON'
import re
import sys

file, rel, label, pattern = sys.argv[1:]
source = open(file, encoding="utf-8").read()
name = re.compile(pattern)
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

for line in re.finditer(r"(?m)^(?:[^\n]*\\\n)*[^\n]*", source):
    expr = line[0].replace("\\\n", " ")
    if re.search(r"\bsqlite3\s+", expr) and mentions(expr) and not re.search(r"(?<!\S)-readonly(?!\S)", expr):
        report(line.start(), "sqlite3")
PYTHON
}

has_re() { grep -qE -- "$1" <<<"$text"; }

while IFS= read -r rel; do
    [ -z "$rel" ] || [ ! -e "$root/$rel" ] || [ -r "$root/$rel" ] || { echo "check-state-db-writes: cannot read $rel" >&2; exit 2; }
done <<EOF
$targets
EOF
matching=""
if [ -n "$targets" ]; then
    matching="$(search "$targets")" ||
        { echo "check-state-db-writes: cannot search the targets" >&2; exit 2; }
fi

while IFS= read -r rel; do
    [ -n "$rel" ] || continue
    case "$rel" in
        scripts/*/test-*|scripts/test-*|scripts/evidence/drivers/*) ;;
        *) if hit="$(grep -nE "$TELEMETRY_RE" "$root/$rel")"; then
               echo "USAGE-DB-NAMED $rel:${hit%%:*} the usage store is gone, so no script reads or writes its database"; rc=1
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
        if ! hits="$(db_opens "$rel" STATE-DB-WRITE "$NAME_RE")"; then
            echo "STATE-DB-WRITE scan failed: $rel" >&2; rc=1
        else state_hits="$state_hits
$hits"; fi
    fi
    case "$state_hits" in *STATE-DB-WRITE*) rc=1; printf '%s\n' "$state_hits" | grep . | sort -u ;; esac
done <<EOF
$matching
EOF

[ "$rc" -eq 0 ] && echo "state-db-writes: ok"
exit "$rc"
