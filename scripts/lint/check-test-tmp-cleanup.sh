#!/usr/bin/env bash
# Platform guard (posix-bash): POSIX bash 3.2+.

set -uo pipefail
export LC_ALL=C

[ $# -gt 0 ] || { echo "usage: check-test-tmp-cleanup.sh <test-file>..." >&2; exit 2; }
for f in "$@"; do
    [ -f "$f" ] && [ -r "$f" ] || { echo "check-test-tmp-cleanup: cannot read $f, cannot evaluate" >&2; exit 2; }
done

awk '
    function flag(n, t) { printf "%s:%d: temp dir with no cleanup: %s\n", file, n, t; bad = 1 }
    function finish(   i, v) {
        if (file == "") return
        for (i = 1; i <= n; i++) {
            v = var[i]
            if (sh ? !trapped : (v == "" || index(body, "rmSync(" v ",") == 0)) flag(line[i], text[i])
        }
    }
    FNR == 1 { finish(); file = FILENAME; sh = (file ~ /\.sh$/); n = 0; body = ""; trapped = 0 }
    /^[[:space:]]*(#|\/\/)/ { next }
    { body = body $0 "\n" }
    sh && /(^|[;&|[:space:]])trap[[:space:]].*[[:space:]]EXIT([[:space:];]|$)/ { trapped = 1 }
    (sh && /mktemp[[:space:]]+-d/) || (!sh && /mkdtempSync\(join\(tmpdir\(\)/) {
        n++; line[n] = FNR; text[n] = $0; var[n] = ""
        if (!sh && match($0, /[A-Za-z_][A-Za-z0-9_]*[[:space:]]*=[[:space:]]*mkdtempSync\(/)) {
            v = substr($0, RSTART, RLENGTH); sub(/[[:space:]]*=.*/, "", v); var[n] = v
        }
    }
    END { finish(); exit bad }
' "$@"
rc=$?
[ "$rc" -le 1 ] || { echo "check-test-tmp-cleanup: awk failed, cannot evaluate" >&2; exit 2; }
exit "$rc"
