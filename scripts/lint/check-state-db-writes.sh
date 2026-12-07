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

scope() {
    local f="${1#./}" rel
    case "$f" in /*) ;; *) [ -e "$f" ] || f="$root/$f" ;; esac
    rel="${f#"$root"/}"
    case "$rel" in
        scripts/state/*|scripts/lint/check-state-db-writes.sh|scripts/lint/test-check-state-db-writes.sh) return ;;
        scripts/*|marketplace/*) ;;
        *) return ;;
    esac
    case "$rel" in
        *.sh|*.bash|*.mjs|*.js|*.ts|*.mts|*.py) ;;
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
                -o -name '*.ts' -o -name '*.mts' -o -name '*.py' \) -not -path '*/node_modules/*' -print |
                while IFS= read -r p; do scope "$p"; done
        done
    fi
}

targets="$(list | sort -u)" || exit 2
rc=0

if [ "$names" -eq 1 ]; then
    while IFS= read -r rel; do
        [ -n "$rel" ] || continue
        case "$rel" in scripts/*/test-*|scripts/test-*) continue ;; esac
        [ -r "$root/$rel" ] || { echo "check-state-db-writes: cannot read $rel" >&2; exit 2; }
        grep -qE "$NAME_RE" "$root/$rel" && printf '%s\n' "$rel"
    done <<EOF
$targets
EOF
    exit 0
fi

has_re() { grep -qE -- "$1" <<<"$text"; }

while IFS= read -r rel; do
    [ -n "$rel" ] || continue
    [ -r "$root/$rel" ] || { echo "check-state-db-writes: cannot read $rel" >&2; exit 2; }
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
            echo "STATE-DB-WRITE $rel:$n $form"
            rc=1
        fi
    done <<EOF
$(grep -nE "$NAME_RE" "$root/$rel" 2>/dev/null)
EOF
done <<EOF
$targets
EOF

[ "$rc" -eq 0 ] && echo "state-db-writes: ok"
exit "$rc"
