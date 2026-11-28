#!/usr/bin/env bash
# Pre-commit hook: require --hash= on every package line in requirements*.txt.
# pre-commit passes staged matching filenames as positional args.
# A package line is anything that is not blank, not a comment, and not a
# directive (-r / -c / --index-url / --extra-index-url / --find-links / etc.).
set -euo pipefail

if [ $# -eq 0 ]; then
    echo "→ pip-hashes: no requirements files staged — nothing to check"
    exit 0
fi

fail=0
unhashed=0
for file in "$@"; do
    [ -f "$file" ] || { echo "ERROR: $file does not exist (or is not a regular file)" >&2; fail=1; continue; }
    [ -r "$file" ] || { echo "ERROR: $file is unreadable" >&2; fail=1; continue; }

    bad=$(awk '
        function check(joined,   l) {
            l = joined
            sub(/(^|[[:space:]])#.*$/, "", l)
            if (l ~ /^[[:space:]]*$/) return
            if (l ~ /^[[:space:]]*-/) return
            if (l !~ /--hash=sha256:/) print NR ": " l
        }
        {
            if ($0 ~ /^[[:space:]]*#/) { if (buf != "") check(buf); buf = ""; next }
            buf = buf $0
            if ($0 ~ /\\$/) { sub(/\\[[:space:]]*$/, " ", buf); next }
            check(buf); buf = ""
        }
        END {
            if (buf != "") check(buf)
        }
    ' <"$file")  # stdin, not an operand: awk reads `requirements=x.txt` as an assignment

    if [ -n "$bad" ]; then
        echo "ERROR: $file has package lines without --hash=sha256: pins:" >&2
        printf '  %s\n' "${bad//$'\n'/$'\n'  }" >&2
        fail=1
        unhashed=1
    fi
done

if [ $unhashed -ne 0 ]; then
    echo "" >&2
    echo "Regenerate the file with hashes:" >&2
    echo "  uv pip compile pyproject.toml -o requirements.txt --generate-hashes" >&2
    echo "  # or" >&2
    echo "  pip-compile --generate-hashes pyproject.toml -o requirements.txt" >&2
fi

exit $fail
