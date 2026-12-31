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
    function finish(   i, clean, g) {
        for (i = 1; i <= n; i++) {
            if (shell) clean = removed(var[i], line[i])
            else {
                clean = !shared[i] && index(body, "rmSync(" var[i] ",")
                for (g = scope[i]; g && !clean; g = outer[g]) clean = index(teardown[g], "rmSync(" var[i] ",")
            }
            if (var[i] == "" || !clean) {
                printf "%s:%d: temp dir with no cleanup: %s\n", file, line[i], text[i]; bad = 1
            }
        }
    }
    FNR == 1 {
        finish(); file = FILENAME; n = 0; shell = file ~ /[.]sh$/
        body = trapbody = pending = prev = delimiter = ""; setup = closing = depth = eachCall = 0
        group = ++serial; for (key in parent) delete parent[key]
        for (key in table) delete table[key]
    }
    shell && delimiter != "" {
        lineText = $0
        if (stripTabs) sub(/^\t+/, "", lineText)
        if (lineText == delimiter) { delimiter = ""; next }
        if (!expand) next
    }
    /^[[:space:]]*(\/\/|#)/ { next }
    shell {
        inDoc = delimiter != ""
        code = $0
        if (!inDoc) sub(/[[:space:]]+#.*/, "", code)
        if (!inDoc && match(code, /(^|[^<])<<-?[[:space:]]*[\047"\\]?[[:alnum:]_]+[\047"]?([[:space:]]|$)/)) {
            delimiter = substr(code, RSTART, RLENGTH)
            stripTabs = delimiter ~ /<<-/
            sub(/^.?<<-?[[:space:]]*/, "", delimiter)
            sub(/[[:space:]]+$/, "", delimiter)
            expand = !gsub(/[\047"\\]/, "", delimiter)
        }
        rest = inDoc ? "" : code
        while (match(rest, /(^|[;&|])[[:space:]]*((then|else|do)[[:space:]]+)?trap[[:space:]]+(--[[:space:]]+)?((\047[^\047]*\047|"([^"\\]|\\.)*"|[^;&|"\047[:space:]]+)[[:space:]]+)?[[:alnum:]_[:space:]]+/)) {
            action = substr(rest, RSTART, RLENGTH); rest = substr(rest, RSTART + RLENGTH)
            sub(/^[;&|]?[[:space:]]*((then|else|do)[[:space:]]+)?trap[[:space:]]+/, "", action)
            if (action ~ /^-[pPl]+([[:space:]]|$)/) continue
            sub(/^--[[:space:]]+/, "", action)
            sub(/[[:space:]]+$/, "", action)
            signals = action; bodyword = ""
            if (match(action, /^["\047].*["\047]/)) {
                bodyword = substr(action, 2, RLENGTH - 2)
                signals = substr(action, RLENGTH + 1)
            } else if (action !~ /^[0-9]+[[:space:]]/) sub(/^[^[:space:]]+[[:space:]]+/, "", signals)
            if (signals !~ /(^|[[:space:]])(EXIT|exit|0)([[:space:]]|$)/) continue
            early = action ~ /^"/; registered = FNR; trapbody = bodyword
        }
        rest = code
        while (match(rest, /(^|[;&|]|[$]\(|\140)[[:space:]]*((command|env|--|[[:alpha:]_][[:alnum:]_]*=("[^"(\140]*"|\047[^\047]*\047|[^"(\047\140[:space:]]*))[[:space:]]+)*mktemp[[:space:]]+[^);&|\140]*/)) {
            call = substr(rest, RSTART, RLENGTH); lhs = substr(rest, 1, RSTART - 1)
            rest = substr(rest, RSTART + RLENGTH)
            substitution = call ~ /^([$]\(|\140)/
            if (inDoc && (!substitution || lhs ~ /\\$/)) continue
            if (call !~ /[[:space:]](-[A-Za-z]*d[A-Za-z]*|--directory)([[:space:]]|$)/) continue
            n++; line[n] = FNR; text[n] = $0; var[n] = ""
            if (substitution && !inDoc && rest ~ /^[)\140]"?([[:space:];&|]|$)/ && match(lhs, /(^|[[:space:];&])[A-Za-z_][A-Za-z0-9_]*="?$/)) {
                v = substr(lhs, RSTART); sub(/^[[:space:];&]/, "", v); sub(/=.*/, "", v); var[n] = v
            }
        }
        next
    }
    {
        code = $0
        gsub(/"([^"\\]|\\.)*"|\047([^\047\\]|\\.)*\047|\140([^\140\\]|\\.)*\140/, "", code)
        gsub(/\\\//, "_", code)
        sub(/\/\/.*/, "", code)
        gsub(/(^|[;{}[:space:]])(const|let|var)[[:space:]]+/, ";", code)
        gsub(/[[:space:]]/, "", code)
        rest = code
        while (match(rest, /(describe([.](skip|only|each))*|beforeEach|afterEach)?\(|\)/)) {
            t = substr(rest, RSTART, RLENGTH); rest = substr(rest, RSTART + RLENGTH)
            if (t == ")") {
                if (depth in table) { eachCall = 1; delete table[depth] }
                if (depth in parent) { group = parent[depth]; delete parent[depth] }
                depth--
            } else {
                depth++
                if (t ~ /[.]each\($/) table[depth] = 1
                else if (eachCall || t ~ /^describe/) { parent[depth] = group; outer[++serial] = group; group = serial }
                eachCall = 0
                if (t == "beforeEach(") { setup = depth; source = group }
                if (t == "afterEach(") { closing = depth; target = group }
            }
        }
        if (closing) teardown[target] = teardown[target] code
        body = body code
        if (code ~ /mkdtempSync\(/) { pending = prev code; start = FNR }
        else if (pending != "") pending = pending code
        if (pending ~ /mkdtempSync\(join\(tmpdir\(\)/) {
            n++; line[n] = start; text[n] = pending; var[n] = ""; shared[n] = setup; scope[n] = setup ? source : group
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
