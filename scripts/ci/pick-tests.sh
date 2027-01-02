#!/usr/bin/env bash
set -uo pipefail

table="${PICK_TABLE:-${BASH_SOURCE[0]%.sh}.tsv}"
rules=$(cat "$table") || { echo "pick-tests: cannot read $table" >&2; exit 2; }
here=$(CDPATH='' cd "$(dirname "${BASH_SOURCE[0]}")" && pwd) || exit 2
moved=""
if [ -n "${PICK_BASE:-}" ]; then
    moved=$(git -c core.quotePath=false diff --name-only --diff-filter=ADT --no-renames "$PICK_BASE" "${PICK_TREE:-HEAD}") || exit 2
fi
tree_suites=$(awk -F'\t' '
    FILENAME == ARGV[1] {
        if (/TREE_SUITE_SKIP: >-$/) on = 1
        else if (on && /^ *run:/) on = 0
        else if (on) { gsub(/ /, ""); slow[$0] = 1; left++ }
        next
    }
    FILENAME == ARGV[2] { if ($0 != "") moved[$0]; next }
    /^[ \t]*(#|$)/ || $1 in slow { next }
    $3 == "added" {
        for (path in moved) if (path ~ $2) {
            exact = path; gsub(/[][\\.^$*+?(){}|]/, "\\\\&", exact)
            print "^" exact "$\t" $1 "\twide"
        }
        next
    }
    { print $2 "\t" $1 "\twide"; rows++ }
    END { if (!left || !rows) exit 1 }
' "$here/../../.github/workflows/main-tree-checks.yml" <(printf '%s\n' "$moved") "$here/tree-invariant-suites.txt") ||
    { echo "pick-tests: cannot read the quick suites of tree-invariant-suites.txt" >&2; exit 2; }
if [ -n "${PICK_TREE:-}" ]; then
    tree=$(git -c core.quotePath=false ls-tree -r --full-tree --name-only "$PICK_TREE") || exit 2
else
    tree=$(git -c core.quotePath=false ls-files --full-name -- :/) || exit 2
fi
[ -n "$tree" ] || { echo "pick-tests: the tree listing is empty" >&2; exit 2; }
no_tests="" listed=scripts/ci/non-test-files.txt
case $'\n'"$tree"$'\n' in *$'\n'"$listed"$'\n'*) no_tests=$(git show "${PICK_TREE:-}:$listed") || exit 2 ;; esac
if [ "$#" -gt 0 ]; then changed=$(printf '%s\n' "$@"); else changed=$(cat) || exit 2; fi
matches=$(printf '%s\n' "$changed" | awk -F/ 'NF && !seen[$NF]++ { print $NF }' |
    { git -c core.quotePath=false grep --full-name --no-color -F -f - ${PICK_TREE:+"$PICK_TREE"} -- \
        ':/*test[-_]*' ':/*.test.*' ':/*.spec.*' || [ "$?" -eq 1 ]; }) || exit 2

picked=$(NO_TESTS=$no_tests awk -v tree="${PICK_TREE:-}" '
    BEGIN { many = split(ENVIRON["NO_TESTS"], line, "\n"); for (i = 1; i <= many; i++) { split(line[i], f, "\t"); no_test[f[1]] = 1 } }
    function dir(p) { return (p ~ /\//) ? substr(p, 1, length(p) - length(base(p)) - 1) : "." }
    function base(p) { sub(/.*\//, "", p); return p }
    function is_test(p,    b) {
        b = base(p)
        return b ~ /^test[-_].*\.(sh|py|mjs|js)$/ || b ~ /\.(test|spec)\.(mjs|js|ts|tsx)$/
    }
    function reader(p) { return is_test(p) && !(p in no_test) && p !~ /(^|\/)fixtures\// }
    function glob(g) { gsub(/\./, "\\.", g); gsub(/\*/, "[^/]*", g); return "^" g "$" }
    function holds(text, p) {
        if (!index(text, p)) return 0
        gsub(/[][\\.^$*+?(){}|]/, "\\\\&", p)
        return text ~ ("(^|[^[:alnum:]_.-])" p "([^[:alnum:]_.-]|$)")
    }
    function covered(test,    d) {
        if (test !~ /\.(mjs|js|ts|tsx)$/) return 0
        for (d = dir(test); d != "."; d = dir(d))
            if (("package:" d) in reason || (test ~ /\.tsx?$/ && ("bun:" d) in reason)) return 1
        return 0
    }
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
    FILENAME == ARGV[4] {
        if (tree != "") $0 = substr($0, length(tree) + 2)
        at = index($0, ":"); test = substr($0, 1, at - 1)
        if (!reader(test)) next
        text = substr($0, at + 1); d = dir(test)
        for (i = 1; i <= count; i++) {
            path = paths[i]
            if (!index(text, names[i])) continue
            nearby = d == dirs[i] || (d ~ /(^|\/)tests?$/ && dir(d) == dirs[i])
            if (!nearby && dirs[i] == ".") continue
            if (!holds(text, nearby ? names[i] : path)) continue
            named[path] = 1
            if (covered(test)) continue
            pkg = (test ~ /\.(mjs|js|ts|tsx)$/) ? package_of(test) : ""
            pick(pkg == "" ? test : "package:" pkg, "names " path)
        }
        next
    }
    {
        path = $0; hit = 0; name = base(path)
        if (!reader(path)) { paths[++count] = path; names[count] = name; dirs[count] = dir(path) }
        pkg = (path ~ /(^|\/)fixtures\// || path ~ /\.md$/) ? "" : package_of(path)
        if (path ~ /^(core|controlplane)\//) { split(path, part, "/"); pick("go:" part[1], "go code changed: " path) }
        if (pkg != "") pick("package:" pkg, "in this package: " path)
        if (is_test(path)) {
            if (path in in_tree) { if (pkg == "" || name ~ /\.(sh|py)$/) pick(path, "changed test") }
        } else if (name ~ /\.(sh|bash|py|mjs|js|ts)$/) {
            stem = name; sub(/\.[^.]*$/, "", stem)
            gsub(/\./, "\\.", stem)
            word = "(^|[-_.])" stem "([-_.]|$)"
            d = dir(path); prefix = (d == ".") ? "" : d "/"
            found = split(tests[d] tests[prefix "tests"] tests[prefix "test"], list, "\n")
            for (i = 1; i <= found; i++) {
                if (list[i] == "") continue
                t = base(list[i]); sub(/\.(sh|py|mjs|js|ts|tsx)$/, "", t); sub(/^test[-_]/, "", t); sub(/\.(test|spec)$/, "", t)
                if (t !~ word) continue
                if (pkg != "" && list[i] !~ /\.(sh|py)$/ && index(list[i], pkg "/") == 1) hit = 1
                else pick(list[i], "named for " path)
            }
        }
        reached = hit
        for (r = 1; r <= rows; r++) {
            if (targets[r] == "no-test-command" || path !~ pattern[r]) continue
            hit = 0
            many = split(targets[r], want, " ")
            for (w = 1; w <= many; w++) {
                if (want[w] ~ /^bun:/ && (is_test(path) || name == "README.md")) continue
                if (want[w] ~ /^(package|go|bun):/) { pick(want[w], "table: " path); continue }
                re = glob(want[w])
                for (file in in_tree) if (file ~ re) pick(file, "table: " path)
            }
            if (hit && !wide[r]) reached = 1
        }
        if (!reached) missing[++unreached] = path
    }
    END {
        for (i = 1; i <= unreached; i++) if (!(missing[i] in named)) print "no test of its own: " missing[i] > "/dev/stderr"
        for (i = 1; i <= n; i++) print order[i] "\t" reason[order[i]]
    }
' <(printf '%s\n' "$rules" "$tree_suites") <(printf '%s\n' "$tree") <(printf '%s\n' "$changed") <(printf '%s\n' "$matches")) || exit 2
starts=$(env LC_ALL=C git -c core.quotePath=false grep --full-name --no-color -E '(bash|exec|source|\.) .*/test-[^"/ ]+\.sh' ${PICK_TREE:+"$PICK_TREE"} -- ':/*test-*.sh' || [ "$?" -eq 1 ]) || exit 2
parts=$(PICKED=$picked awk -v tree="${PICK_TREE:-}" '
    BEGIN { many = split(ENVIRON["PICKED"], line, "\n"); for (i = 1; i <= many; i++) { split(line[i], f, "\t"); there[f[1]] } }
    $0 == "" { next }
    {
        if (tree != "") $0 = substr($0, length(tree) + 2)
        part = whole = substr($0, 1, index($0, ":") - 1); $0 = substr($0, length(part) + 2)
        if ($0 !~ /^[^#]*(bash|exec|source|\.) .*\/test-/) next
        match($0, /\/test-[^"\/ ]+\.sh/)
        sub(/[^\/]*$/, "", whole); whole = whole substr($0, RSTART + 1, RLENGTH - 4)
        if (index(part, whole "-") == 1 || (whole ~ /-[a-z]$/ && index(part, substr(whole, 1, length(whole) - 1)) == 1 && part ~ /-[a-z]\.sh$/)) { file[++n] = part; of[n] = whole ".sh" }
    }
    END {
        do {
            more = 0
            for (i = 1; i <= n; i++) if (of[i] in there && !(file[i] in there)) { there[file[i]]; more = 1; print file[i] "\ta part of " of[i] }
        } while (more)
    }
' <<< "$starts") || exit 2
picked=$picked${parts:+$'\n'}$parts
if [ -n "${PICK_WIDE:-}" ]; then
    linked=$(python3 -I "$here/linked-tests.py" "${PICK_BASE:-}" "${PICK_TREE:-}" <<< "$changed") || { echo "pick-tests: cannot follow the links of the tests" >&2; exit 2; }
    linked=$(PICKED=$picked awk -F'\t' '
        BEGIN { many = split(ENVIRON["PICKED"], line, "\n"); for (i = 1; i <= many; i++) { split(line[i], f, "\t"); there[f[1]] } }
        function in_folder(test,    d) {
            if (test !~ /\.(mjs|js|ts|tsx)$/) return 0
            for (d = test; sub(/\/[^\/]*$/, "", d); )
                if (("package:" d) in there || (test ~ /\.tsx?$/ && ("bun:" d) in there)) return 1
            return 0
        }
        $1 == "" || $1 in there || in_folder($1) { next }
        $3 != "" { print "runs only in the full run, " $3 " s: " $1 " (" $2 ")" > "/dev/stderr"; next }
        { print $1 "\t" $2 }
    ' <<< "$linked") || exit 2
    picked=$picked${picked:+${linked:+$'\n'}}$linked
    scans=$(git show "${PICK_TREE:-}:scripts/ci/final-check-scans.txt" | PICKED=$picked awk -F'\t' -v most="$PICK_WIDE" '
        BEGIN { many = split(ENVIRON["PICKED"], line, "\n"); for (i = 1; i <= many; i++) { split(line[i], f, "\t"); there[f[1]] } }
        $2 == "long" && $3 !~ /^([0-9]+|-)$/ { print "pick-tests: no seconds for the scan " $1 > "/dev/stderr"; bad = 1 }
        $2 == "long" && $3 ~ /^[0-9]+$/ { rows++; if ($3 + 0 <= most + 0 && !($1 in there)) print $1 "\tscan of the whole tree, " $3 " s" }
        END { if (!rows || bad) exit 1 }
    ') || { echo "pick-tests: cannot read the scans of final-check-scans.txt" >&2; exit 2; }
    picked=$picked${picked:+${scans:+$'\n'}}$scans
fi
[ -n "$picked" ] || exit 0
printf '%s\n' "$picked"
floor=scripts/lanes/test-keep-floor.sh
case $'\n'"$picked" in
    *$'\n'"$floor"$'\t'*)
        suites=$(git show "${PICK_TREE:-}:$floor" | sed -n '/^KF_G2_SUITES=($/,/^)$/s/^ *\(.*\.sh\)$/\1/p') && [ -n "$suites" ] ||
            { echo "pick-tests: cannot read the suites $floor names" >&2; exit 2; }
        while IFS= read -r suite; do
            case $'\n'"$picked" in *$'\n'"$suite"$'\t'*) ;; *) printf '%s\tnamed by %s\n' "$suite" "$floor" ;; esac
        done <<< "$suites" ;;
esac
