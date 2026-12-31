#!/usr/bin/env bash
# Platform guard: any POSIX bash 3.2+.
# Flags an emptiness assertion that follows a bare PATH override in a shell test.
# Exit: 0 clean, 1 findings, 2 cannot evaluate.
set -uo pipefail
case "${1:-}" in
-h|--help)
  cat <<'EOF'
check-vacuous-path-assert.sh: flag an emptiness assertion in a shell test that follows a bare PATH
override in the same file, so it can pass for the wrong reason.
Usage: check-vacuous-path-assert.sh [<file>...]    (default: every tracked scripts/**/test-*.sh)
A heuristic over lines, not shell scope. A line marked `# vacuous-path-ok: <reason>` passes.
Exit: 0 clean (also outside a himmel checkout), 1 findings, 2 cannot evaluate.
EOF
  exit 2 ;;
esac

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# shellcheck source=scripts/guardrails/lib.sh
# shellcheck disable=SC1091
. "$REPO_ROOT/scripts/guardrails/lib.sh"
rc=0
# shellcheck disable=SC2119  # deliberately called with no args to use its DIR default (.)
is_himmel_dev_repo || rc=$?
if [ "$rc" -eq 1 ]; then exit 0; fi
if [ "$rc" -eq 2 ]; then echo "→ vacuous-path-assert: cannot resolve repo root — fail-closed" >&2; exit 2; fi

if [ "$#" -gt 0 ]; then
    files=("$@")
else
    tmp_list="$(mktemp "${TMPDIR:-/tmp}/vacuous-path-assert-list.XXXXXX")" || {
        echo "→ vacuous-path-assert: mktemp failed — fail-closed" >&2; exit 2
    }
    trap 'rm -f "$tmp_list"' EXIT
    if ! find -H "$REPO_ROOT/scripts" -name 'test-*.sh' -print > "$tmp_list" 2>/dev/null; then
        echo "→ vacuous-path-assert: tree walk failed — fail-closed" >&2; exit 2
    fi
    files=()
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        if git -C "$REPO_ROOT" ls-files --error-unmatch "$f" >/dev/null 2>&1; then
            files+=("$f")
        fi
    done < "$tmp_list"
fi

fail=0
for f in "${files[@]}"; do
    [ -f "$f" ] || { echo "→ vacuous-path-assert: no such file: $f" >&2; exit 2; }
    out="$(LC_ALL=C awk '
        function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }

        function take_value(rest) {
            tv_val = ""; tv_rem = ""; tv_pres = 0
            if (match(rest, /^"\$\(.*\)"/)) {
                tv_val = substr(rest, RSTART, RLENGTH)
                tv_rem = substr(rest, RSTART + RLENGTH)
                tv_pres = 0
            } else if (match(rest, /^"[^"]*"/)) {
                tv_val = substr(rest, RSTART, RLENGTH)
                tv_rem = substr(rest, RSTART + RLENGTH)
                tv_pres = (tv_val ~ /(^|[:"])\$\{?PATH\}?([:"]|$)/)
            } else if (match(rest, /^\$\(.*\)/)) {
                tv_val = substr(rest, RSTART, RLENGTH)
                tv_rem = substr(rest, RSTART + RLENGTH)
                tv_pres = 0
            } else if (match(rest, /^[^ \t;]+/)) {
                tv_val = substr(rest, RSTART, RLENGTH)
                tv_rem = substr(rest, RSTART + RLENGTH)
                tv_pres = (tv_val ~ /(^|[:"])\$\{?PATH\}?([:"]|$)/)
            }
        }

        function export_scrubs(s,   name, hit) {
            sub(/^[ \t]*export[ \t]+/, "", s)
            hit = 0
            while (match(s, /^[A-Za-z_][A-Za-z0-9_]*/)) {
                name = substr(s, RSTART, RLENGTH)
                s = substr(s, RSTART + RLENGTH)
                if (substr(s, 1, 1) == "=") {
                    take_value(substr(s, 2))
                    if (name == "PATH" && !tv_pres) { hit = 1 }
                    s = tv_rem
                }
                s = trim(s)
                if (s == "" || s ~ /^#/ || s ~ /^;/ || s ~ /^(&&|\|\|)/) { return hit }
            }
            return 0
        }
        {
            line = $0

            if (in_heredoc) {
                term_check = line
                if (heredoc_dash) { sub(/^\t+/, "", term_check) }
                if (term_check == heredoc_term) { in_heredoc = 0 }
                next
            }

            isA = 0
            if (line ~ /^[ \t]*\(.*PATH=.*\)[ \t]*(#.*)?$/) {
                isA = 0
            } else if (line ~ /^[ \t]*env[ \t]/) {
                isA = 0
            } else if (line ~ /^[ \t]*export[ \t]/) {
                isA = export_scrubs(line)
            } else if (match(line, /^[ \t]*PATH=/)) {
                take_value(substr(line, RSTART + RLENGTH))
                remainder = trim(tv_rem)
                if (remainder == "" || remainder ~ /^#/ || remainder ~ /^;/ || remainder ~ /^(&&|\|\|)/) {
                    if (!tv_pres) { isA = 1 }
                }
            }
            if (isA) { lastA = NR }

            if (lastA > 0 && line ~ /\[\[?[ \t]+-[zn][ \t]+"?\$\(/) {
                if (line !~ /#[ \t]*vacuous-path-ok:/) {
                    printf "%s:%d: vacuous-path-assert: emptiness assertion after ambient PATH scrub at line %d\n", FILENAME, NR, lastA
                    found = 1
                }
            }

            hd_line = line
            sub(/(^[ \t]*|[ \t])#.*$/, "", hd_line)
            gsub(/<<</, "", hd_line)
            if (match(hd_line, /<<-?[ \t]*["'"'"'][A-Za-z_][A-Za-z0-9_]*["'"'"'][ \t]*$/) || match(hd_line, /<<-?[ \t]*[A-Za-z_][A-Za-z0-9_]*[ \t]*$/)) {
                seg = substr(hd_line, RSTART, RLENGTH)
                heredoc_dash = (seg ~ /^<<-/)
                term = seg
                sub(/^<<-?[ \t]*/, "", term)
                gsub(/["'"'"']/, "", term)
                sub(/[ \t]+$/, "", term)
                heredoc_term = term
                in_heredoc = 1
            }
        }
        END { exit (found ? 1 : 0) }
    ' "$f")"
    awk_rc=$?
    if [ "$awk_rc" -eq 1 ]; then
        printf '%s\n' "$out"
        fail=1
    elif [ "$awk_rc" -ne 0 ]; then
        echo "→ vacuous-path-assert: cannot scan $f — fail-closed" >&2
        exit 2
    fi
done

exit "$fail"
