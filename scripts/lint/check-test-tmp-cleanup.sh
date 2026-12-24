#!/usr/bin/env bash
# Platform guard (posix-bash): POSIX bash 3.2+.

set -uo pipefail
export LC_ALL=C

[ $# -gt 0 ] || { echo "usage: check-test-tmp-cleanup.sh <file.test.ts>..." >&2; exit 2; }
for f in "$@"; do
    case "$f" in *.test.ts) ;; *) echo "check-test-tmp-cleanup: $f is not a .test.ts file, cannot evaluate" >&2; exit 2 ;; esac
    [ -f "$f" ] && [ -r "$f" ] || { echo "check-test-tmp-cleanup: cannot read $f, cannot evaluate" >&2; exit 2; }
done

awk '
    function finish(   i) {
        for (i = 1; i <= n; i++)
            if (var[i] == "" || index(body, "rmSync(" var[i] ",") == 0) {
                printf "%s:%d: temp dir with no cleanup: %s\n", file, line[i], text[i]; bad = 1
            }
    }
    FNR == 1 { finish(); file = FILENAME; n = 0; body = "" }
    /^[[:space:]]*\/\// { next }
    { body = body $0 "\n" }
    /mkdtempSync\(join\(tmpdir\(\)/ {
        n++; line[n] = FNR; text[n] = $0; var[n] = ""
        if (match($0, /[A-Za-z_][A-Za-z0-9_]*[[:space:]]*=[[:space:]]*mkdtempSync\(/)) {
            v = substr($0, RSTART, RLENGTH); sub(/[[:space:]]*=.*/, "", v); var[n] = v
        }
    }
    END { finish(); exit bad }
' "$@"
rc=$?
[ "$rc" -le 1 ] || { echo "check-test-tmp-cleanup: awk failed, cannot evaluate" >&2; exit 2; }
exit "$rc"
