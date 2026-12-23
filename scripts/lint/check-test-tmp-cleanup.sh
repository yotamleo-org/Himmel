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
    function finish(   i, v, f, cover) {
        if (file == "") return
        cover = traps
        for (f in func_body)
            if (traps ~ ("(^|[^A-Za-z0-9_])" f "([^A-Za-z0-9_]|$)")) cover = cover func_body[f]
        for (i = 1; i <= n; i++) {
            v = var[i]
            if (v == "") flag(line[i], text[i])
            else if (sh ? cover !~ ("[$][{]?" v "([^A-Za-z0-9_]|$)") : index(body, "rmSync(" v ",") == 0) flag(line[i], text[i])
        }
    }
    FNR == 1 { finish(); file = FILENAME; sh = (file ~ /\.sh$/); n = 0; body = ""; traps = ""; fn = ""; split("", func_body) }
    /^[[:space:]]*(#|\/\/)/ { next }
    { body = body $0 "\n" }
    sh && match($0, /^[[:space:]]*[A-Za-z_][A-Za-z0-9_]*[[:space:]]*\(\)/) {
        fn = substr($0, RSTART, RLENGTH); gsub(/[[:space:]()]/, "", fn)
    }
    sh && fn != "" { func_body[fn] = func_body[fn] $0 "\n"; if ($0 ~ /^[[:space:]]*}|[;[:space:]]}[[:space:]]*$/) fn = "" }
    sh && /(^|[;&|[:space:]])trap[[:space:]].*[[:space:]]EXIT([[:space:];]|$)/ { traps = traps $0 "\n" }
    (sh && /mktemp[[:space:]]+-d/) || (!sh && /mkdtempSync\(join\(tmpdir\(\)/) {
        n++; line[n] = FNR; text[n] = $0; var[n] = ""
        if (match($0, sh ? "[A-Za-z_][A-Za-z0-9_]*=\"?[$][(][[:space:]]*mktemp" : "[A-Za-z_][A-Za-z0-9_]*[[:space:]]*=[[:space:]]*mkdtempSync[(]")) {
            v = substr($0, RSTART, RLENGTH); sub(/[[:space:]]*=.*/, "", v); var[n] = v
        }
    }
    END { finish(); exit bad }
' "$@"
rc=$?
[ "$rc" -le 1 ] || { echo "check-test-tmp-cleanup: awk failed, cannot evaluate" >&2; exit 2; }
exit "$rc"
