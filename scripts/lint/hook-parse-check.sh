#!/usr/bin/env bash
# hook-parse-check.sh — the two shell-quoting checks that matter for a live hook file.
# Exit: 0 clean, 1 findings, 2 no file was given.

set -uo pipefail

case "${1:-}" in
    -h|--help)
        cat <<'EOF'
hook-parse-check.sh - finds shell files that do not parse, or whose quoted
awk, sed or perl program is ended early by an apostrophe.

Usage: hook-parse-check.sh FILE [FILE...]
A missing file, and a file that is not a shell script, is skipped.
Findings:
  [parse]        bash -n fails on the file; nothing in it is executed
  [quote-break]  an apostrophe in a word such as "it's" ended a single-quoted
                 program; the file may still parse
Exit: 0 clean; 1 findings; 2 no file was given.
EOF
        exit 0 ;;
esac

[ $# -gt 0 ] || { printf 'hook-parse-check: usage: hook-parse-check.sh FILE [FILE...]\n' >&2; exit 2; }

FINDINGS=0

for f in "$@"; do
    [ -f "$f" ] || continue

    case "$f" in
        *.sh) ;;
        *) case "$(head -n1 "$f" 2>/dev/null)" in
               '#!'*sh*) ;;
               *) continue ;;
           esac ;;
    esac

    if ! parse_err="$(bash -n "$f" 2>&1)"; then
        printf '  [parse] %s: %s — the file does not parse; a hook that does not parse DENIES EVERY COMMAND. Commonest cause: a prose apostrophe inside a single-quoted awk/sed/perl program\n' \
            "$f" "$(printf '%s' "$parse_err" | head -n 3 | tr '\n' ' ')"
        FINDINGS=$((FINDINGS + 1))
    fi

    qb="$(awk '
        BEGIN { q = sprintf("%c", 39); inprog = 0 }
        {
            line = $0

            while (length(line) > 0 || inprog == 1) {
                if (inprog == 0) {
                    trimmed = line
                    sub(/^[[:space:]]*/, "", trimmed)
                    if (substr(trimmed, 1, 1) == "#") break

                    if (!match(line, /(^|[^[:alnum:]_-])(awk|sed|perl)([[:space:]]|$)/)) break
                    rest = substr(line, RSTART + RLENGTH)

                    found = 0
                    while (1) {
                        if (!match(rest, /^[[:space:]]*[^[:space:]]+/)) break
                        tok = substr(rest, RSTART, RLENGTH)
                        stripped = tok
                        sub(/^[[:space:]]*/, "", stripped)
                        if (substr(stripped, 1, 1) == q) {
                            inprog = 1
                            line = substr(rest, RSTART + (length(tok) - length(stripped)) + 1)
                            found = 1
                            break
                        }
                        if (index(stripped, q) > 0) break
                        remainder = substr(rest, RSTART + RLENGTH)
                        if (stripped == "\\" && remainder ~ /^[[:space:]]*$/) {
                            if (getline > 0) { rest = $0; continue }
                            break
                        }
                        rest = remainder
                    }
                    if (!found) break
                }
                pos = index(line, q)
                if (pos == 0) break
                nxt = substr(line, pos + 1, 1)
                if (nxt ~ /[A-Za-z0-9_]/) {
                    frag = substr(line, pos + 1)
                    sub(/[^A-Za-z0-9_].*$/, "", frag)
                    if (tolower(frag) ~ /^(t|s|re|ll|d|ve|m)$/) { print NR ": " $0 }
                }
                inprog = 0
                line = substr(line, pos + 1)
            }
        }
    ' "$f")"
    if [ -n "$qb" ]; then
        while IFS=: read -r _ln _rest; do
            [ -n "$_ln" ] || continue
            printf '  [quote-break] %s line %s:%s — an apostrophe ended the single-quoted awk/sed/perl program here; the program is truncated. Reword, or double-quote the program\n' \
                "$f" "$_ln" "$_rest"
        done <<EOF
$qb
EOF
        FINDINGS=$((FINDINGS + 1))
    fi
done

[ "$FINDINGS" -eq 0 ] || exit 1
exit 0
