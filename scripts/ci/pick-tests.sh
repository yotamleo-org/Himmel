#!/usr/bin/env bash
set -uo pipefail

table="${PICK_TABLE:-${BASH_SOURCE[0]%.sh}.tsv}"
[ -r "$table" ] || { echo "pick-tests: cannot read $table" >&2; exit 2; }
if [ -n "${PICK_TREE:-}" ]; then
    tree=$(git -c core.quotePath=false ls-tree -r --full-tree --name-only "$PICK_TREE") || exit 2
else
    tree=$(git -c core.quotePath=false ls-files --full-name -- :/) || exit 2
fi
[ -n "$tree" ] || { echo "pick-tests: the tree listing is empty" >&2; exit 2; }
no_tests="" listed=scripts/ci/non-test-files.txt
case $'\n'"$tree"$'\n' in *$'\n'"$listed"$'\n'*) no_tests=$(git show "${PICK_TREE:-}:$listed") || exit 2 ;; esac
if [ "$#" -gt 0 ]; then changed=$(printf '%s\n' "$@"); else changed=$(cat) || exit 2; fi

NO_TESTS=$no_tests awk '
    BEGIN { many = split(ENVIRON["NO_TESTS"], line, "\n"); for (i = 1; i <= many; i++) { split(line[i], f, "\t"); no_test[f[1]] = 1 } }
    function dir(p) { return (p ~ /\//) ? substr(p, 1, length(p) - length(base(p)) - 1) : "." }
    function base(p) { sub(/.*\//, "", p); return p }
    function is_test(p,    b) {
        b = base(p)
        return b ~ /^test[-_].*\.(sh|ps1|py|mjs|js)$/ || b ~ /\.(test|spec)\.(mjs|js|ts|tsx)$/
    }
    function glob(g) { gsub(/\./, "\\.", g); gsub(/\*/, "[^/]*", g); return "^" g "$" }
    function package_of(p,    d) {
        for (d = dir(p); d != "."; d = dir(d))
            if ((d "/package.json") in in_tree && !commandless(d)) return d
        return ""
    }
    function commandless(d,    r) {
        for (r = 1; r <= rows; r++)
            if (targets[r] == "no-test-command" && d ~ pattern[r]) return 1
        return 0
    }
    function in_picked_folder(t,    p) {
        if (t ~ /\.(test|spec)\.tsx?$/)
            for (p in reason) if (p ~ /^bun:/ && index(t, substr(p, 5) "/") == 1) return 1
        return 0
    }
    function pick(what, why) {
        if (!(what in reason)) { reason[what] = why; order[++n] = what }
        hit = 1
    }
    FILENAME == ARGV[1] {
        if ($0 !~ /^[ \t]*(#|$)/) { rows++; split($0, f, "\t"); pattern[rows] = f[1]; targets[rows] = f[2]; wide[rows] = (f[3] == "wide") }
        next
    }
    FILENAME == ARGV[2] {
        if ($0 in no_test) next
        in_tree[$0] = 1
        if (is_test($0)) { d = dir($0); tests[d] = tests[d] $0 "\n" }
        next
    }
    $0 == "" { next }
    {
        path = $0; hit = 0; name = base(path)
        pkg = (path ~ /(^|\/)fixtures\// || path ~ /\.md$/) ? "" : package_of(path)
        if (path ~ /^(core|controlplane)\//) { split(path, part, "/"); pick("go:" part[1], "go code changed: " path) }
        if (pkg != "") pick("package:" pkg, "in this package: " path)
        if (is_test(path)) {
            if (path in in_tree) { if (pkg == "" || name ~ /\.(sh|ps1|py)$/) pick(path, "changed test") }
        } else if (name ~ /\.(sh|bash|ps1|py|mjs|js|ts)$/) {
            stem = name; sub(/\.[^.]*$/, "", stem)
            gsub(/\./, "\\.", stem)
            word = "(^|[-_.])" stem "([-_.]|$)"
            d = dir(path); prefix = (d == ".") ? "" : d "/"
            found = split(tests[d] tests[prefix "tests"] tests[prefix "test"], list, "\n")
            for (i = 1; i <= found; i++) {
                if (list[i] == "") continue
                t = base(list[i]); sub(/\.(sh|ps1|py|mjs|js|ts|tsx)$/, "", t); sub(/^test[-_]/, "", t); sub(/\.(test|spec)$/, "", t)
                if (t !~ word) continue
                if (pkg != "" && list[i] !~ /\.(sh|ps1|py)$/ && index(list[i], pkg "/") == 1) hit = 1
                else pick(list[i], "named for " path)
            }
        }
        reached = hit
        for (r = 1; r <= rows; r++) {
            if (targets[r] == "no-test-command" || path !~ pattern[r]) continue
            hit = 0
            many = split(targets[r], want, " ")
            for (w = 1; w <= many; w++) {
                if (want[w] ~ /^bun:/ && (is_test(path) || path ~ /\.md$/)) continue
                if (want[w] ~ /^(package|go|bun):/) { pick(want[w], "table: " path); continue }
                re = glob(want[w])
                for (file in in_tree) if (file ~ re) pick(file, "table: " path)
            }
            if (hit && !wide[r]) reached = 1
        }
        if (!reached) print "no test of its own: " path > "/dev/stderr"
    }
    END { for (i = 1; i <= n; i++) if (!in_picked_folder(order[i])) print order[i] "\t" reason[order[i]] }
' "$table" <(printf '%s\n' "$tree") <(printf '%s\n' "$changed")
