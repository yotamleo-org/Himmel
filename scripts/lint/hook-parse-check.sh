#!/usr/bin/env bash
# hook-parse-check.sh — the two shell-quoting checks that matter for a LIVE hook
# file. It lives in its own file because it has two consumers and
# one implementation is the point:
#
#   * scripts/lint/shell-lint.sh              — folds these findings into its report.
#   * scripts/hooks/check-hook-file-parse.sh  — the PostToolUse guard that runs
#     the instant a scripts/hooks/*.sh is written.
#
# WHY IT EXISTS: the motivating incident put a prose apostrophe inside a
# single-quoted awk program. The apostrophe ended the shell string, the hook
# stopped parsing, and — because a hook file is LIVE the moment it is saved —
# it denied EVERY command fleet-wide. It never reached a commit, so no
# commit-time gate was ever in the path. shellcheck reports the class precisely
# (SC1011) but is OPTIONAL and absent on plenty of hosts; bash is not.
#
# Checks:
#   [parse]        `bash -n` fails — the file does not parse. bash -n parses
#                  without executing, so it is safe to run on any file.
#   [quote-break]  an apostrophe TERMINATED a single-quoted awk/sed/perl program
#                  body: the closing quote is immediately followed by a word
#                  character, AND the word it is glued onto is the tail of a
#                  common English contraction (t/s/re/ll/d/ve/m — "can't",
#                  "it's", "we're", "I'll", "I'd", "I've", "I'm") — the
#                  signature of prose rather than an intended end-of-program
#                  (a bare next-word-char test alone also fires on an
#                  apostrophe-quoted sed program concatenated onto a following
#                  bareword operand, which is ordinary shell concatenation —
#                  the program is complete and the operand is just the next
#                  word glued onto the same shell word, so THAT shape is NOT
#                  flagged; see the discriminator's own comment below for the
#                  alternatives that were ruled out).
#                  Inside a single-quoted shell string ANY apostrophe closes it
#                  (there is no escape), so once the word-char signature is
#                  present the only remaining question is whether the
#                  terminator was intended — the contraction test above
#                  answers that. It holds even when the stray quote happens to
#                  re-balance the file so it still parses and [parse] stays
#                  silent: that shape is the one bash -n genuinely cannot see.
#                  After a program's closing quote is resolved, the scan
#                  continues over the REST of the physical line rather than
#                  stopping, so a truncated program past an earlier, complete
#                  awk/sed/perl invocation on the same line is still scanned.
#
# Usage:  bash scripts/lint/hook-parse-check.sh FILE [FILE...]
# Output: one "  [tag] ..." line per finding (shell-lint report format).
# Exit:   0 = clean, 1 = findings, 2 = usage error.
# bash 3.2-safe; shellcheck-clean; needs nothing beyond bash + awk.

set -uo pipefail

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
