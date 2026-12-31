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
    function removed(root, at,   cmd, words, i, j, m, k, recursive) {
        if (early && at > registered) return 0
        m = split(trapbody, cmd, /[;&|]/)
        for (i = 1; i <= m; i++) {
            gsub(/["\\]/, "", cmd[i])
            k = split(cmd[i], words, " ")
            if (words[1] != "rm") continue
            recursive = 0
            for (j = 2; j <= k; j++) {
                if (words[j] ~ /^-[fRr]*[rR]/ || words[j] == "--recursive") recursive = 1
                if (recursive && (words[j] == "$" root || words[j] == "${" root "}")) return 1
            }
        }
        return 0
    }
    function finish(   i, clean) {
        for (i = 1; i <= n; i++) {
            if (shell) clean = removed(var[i], line[i])
            else clean = index(teardown[scope[i]], "rmSync(" var[i] ",") || (!shared[i] && index(body, "rmSync(" var[i] ","))
            if (var[i] == "" || !clean) {
                printf "%s:%d: temp dir with no cleanup: %s\n", file, line[i], text[i]; bad = 1
            }
        }
    }
    FNR == 1 {
        finish(); file = FILENAME; n = 0; shell = file ~ /[.]sh$/
        body = trapbody = pending = prev = ""; setup = closing = depth = 0
        group = ++serial; for (key in parent) delete parent[key]
    }
    /^[[:space:]]*(\/\/|#)/ { next }
    shell {
        if (/^[[:space:]]*trap[[:space:]]/ && /[[:space:]](EXIT|0)([[:space:]]+[A-Z0-9]+)*[[:space:]]*$/) {
            trapbody = $0; registered = FNR
            sub(/^[[:space:]]*trap[[:space:]]+/, "", trapbody)
            early = trapbody ~ /^"/
            sub(/^["\047]/, "", trapbody)
            sub(/["\047][[:space:]]+[^"\047]*$/, "", trapbody)
        }
        rest = $0
        while (match(rest, /[$]\(mktemp[[:space:]][^)]*\)/)) {
            call = substr(rest, RSTART, RLENGTH); lhs = substr(rest, 1, RSTART - 1)
            rest = substr(rest, RSTART + RLENGTH)
            if (call !~ /[[:space:]](-[A-Za-z]*d[A-Za-z]*|--directory)([[:space:]]|\))/) continue
            n++; line[n] = FNR; text[n] = $0; var[n] = ""
            if (match(lhs, /[A-Za-z_][A-Za-z0-9_]*="?$/)) {
                v = substr(lhs, RSTART); sub(/=.*/, "", v); var[n] = v
            }
        }
        next
    }
    {
        code = $0
        gsub(/"([^"\\]|\\.)*"|\047([^\047\\]|\\.)*\047/, "", code)
        sub(/\/\/.*/, "", code)
        gsub(/(const|let|var)[[:space:]]+/, ";", code)
        gsub(/[[:space:]]/, "", code)
        rest = code
        while (match(rest, /(describe|beforeEach|afterEach)?\(|\)/)) {
            t = substr(rest, RSTART, RLENGTH); rest = substr(rest, RSTART + RLENGTH)
            if (t == ")") {
                if (depth in parent) { group = parent[depth]; delete parent[depth] }
                depth--
            } else {
                depth++
                if (t == "describe(") { parent[depth] = group; group = ++serial }
                if (t == "beforeEach(") setup = depth
                if (t == "afterEach(") closing = depth
            }
        }
        if (closing) teardown[group] = teardown[group] code
        body = body code
        if (code ~ /mkdtempSync\(/) { pending = prev code; start = FNR }
        else if (pending != "") pending = pending code
        if (pending ~ /mkdtempSync\(join\(tmpdir\(\)/) {
            n++; line[n] = start; text[n] = pending; var[n] = ""; shared[n] = setup; scope[n] = group
            if (match(pending, /[A-Za-z_][A-Za-z0-9_]*=mkdtempSync\(/)) {
                v = substr(pending, RSTART, RLENGTH); sub(/=.*/, "", v); var[n] = v
            }
            pending = ""
        } else if (pending ~ /mkdtempSync\([^;]*;/) pending = ""
        prev = code ~ /=$/ ? code : ""
        if (depth < setup) setup = 0
        if (depth < closing) closing = 0
    }
    END { finish(); exit bad }
' "$@"
rc=$?
[ "$rc" -le 1 ] || { echo "check-test-tmp-cleanup: awk failed, cannot evaluate" >&2; exit 2; }
exit "$rc"
