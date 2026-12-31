#!/usr/bin/env bash
# Platform guard (posix-bash): POSIX bash 3.2+.

set -uo pipefail
export LC_ALL=C

[ $# -gt 0 ] || { echo "usage: check-test-tmp-cleanup.sh <file.test.ts|test-*.sh>..." >&2; exit 2; }
for f in "$@"; do
    case "$f" in *.test.ts|*.sh) ;; *) echo "check-test-tmp-cleanup: $f is not a .test.ts or .sh file, cannot evaluate" >&2; exit 2 ;; esac
    [ -f "$f" ] && [ -r "$f" ] || { echo "check-test-tmp-cleanup: cannot read $f, cannot evaluate" >&2; exit 2; }
done

awk '
    function finish(   i, clean) {
        for (i = 1; i <= n; i++) {
            if (shell) clean = traps ~ ("rm[[:space:]]+-[rfR]+[[:space:]]+[^\n;]*[$][{]?" var[i] "([}]|[^A-Za-z0-9_]|$)")
            else clean = index(teardown, "rmSync(" var[i] ",") || (!shared[i] && index(body, "rmSync(" var[i] ","))
            if (var[i] == "" || !clean) {
                printf "%s:%d: temp dir with no cleanup: %s\n", file, line[i], text[i]; bad = 1
            }
        }
    }
    FNR == 1 {
        finish(); file = FILENAME; n = 0; shell = file ~ /[.]sh$/
        body = teardown = traps = pending = ""; setup = closing = 0
    }
    /^[[:space:]]*(\/\/|#)/ { next }
    shell {
        if ($0 ~ /^[[:space:]]*trap[[:space:]].*[[:space:]](EXIT|0)([[:space:]]|$)/) traps = traps $0 "\n"
        if (match($0, /[A-Za-z_][A-Za-z0-9_]*="?\$\(mktemp[[:space:]]+-d([[:space:]]|\))/)) {
            v = substr($0, RSTART, RLENGTH); sub(/=.*/, "", v)
            n++; line[n] = FNR; text[n] = $0; var[n] = v
        }
        next
    }
    {
        if (/^[[:space:]]*beforeEach\(/) setup = 1
        if (/^[[:space:]]*afterEach\(/) closing = 1
        if (closing) teardown = teardown $0 "\n"
        body = body $0 "\n"
        if (/mkdtempSync[[:space:]]*\(/) { pending = ""; start = FNR }
        if (pending != "" || /mkdtempSync[[:space:]]*\(/) {
            pending = pending $0
            gsub(/[[:space:]]+/, " ", pending)
            if (pending ~ /mkdtempSync *\( *join *\( *tmpdir *\( *\)/) {
                n++; line[n] = start; text[n] = pending; var[n] = ""; shared[n] = setup
                if (match(pending, /[A-Za-z_][A-Za-z0-9_]* *= *mkdtempSync *\(/)) {
                    v = substr(pending, RSTART, RLENGTH); sub(/ *=.*/, "", v); var[n] = v
                }
                pending = ""
            } else if (pending ~ /[;]/) pending = ""
        }
        if (/\}\);[[:space:]]*$/) setup = closing = 0
    }
    END { finish(); exit bad }
' "$@"
rc=$?
[ "$rc" -le 1 ] || { echo "check-test-tmp-cleanup: awk failed, cannot evaluate" >&2; exit 2; }
exit "$rc"
