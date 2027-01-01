#!/usr/bin/env bash
# Platform guard: POSIX bash 3.2+.
# check-swallowed-errors.sh — refuse NEW swallowed errors in gate and hook scripts.
# Exit: 0 clean, 1 findings, 2 usage or cannot evaluate.

set -uo pipefail

case "${1:-}" in
    -h|--help)
        cat <<'EOF'
check-swallowed-errors.sh - refuses a new failed read that becomes a plausible
value. Tests and fixtures are not judged.

Usage: check-swallowed-errors.sh [--root DIR] [--baseline FILE] [--write-baseline]
       check-swallowed-errors.sh --range BASE
  --range BASE      the .sh and .mjs files under scripts/ that changed between the
                    merge base of BASE and HEAD; a finding whose line was not in the
                    file before is refused, and so is a count in the baseline that grew
  without --range   the .sh files of the whole tree under scripts/hooks, scripts/cr,
                    scripts/handover and scripts/ci, against the baseline
  --root DIR        the tree to scan (default: this checkout)
  --baseline FILE   the accepted counts (default: scripts/lint/swallowed-errors-baseline.txt)
  --write-baseline  write the counts of the tree to the baseline
Shapes:
  cmdsub-devnull   2>/dev/null inside $(...) on one line, when the line does not look at
                   the result: no "|| return 1" or "|| exit 1", no "rc=$?", no "if x=$(...)"
  true-after-read  "|| true" or "|| :" after any $(...) or a read on the line
  default-zero     "|| echo 0" or "|| echo []", also with printf
  catch-value      .mjs: a catch that answers 0, '', [], {}, true or process.exit(0)
  idle-mark        a "swallow-ok: <reason>" that exempts nothing; at a harmless form below it
                   may stay
Harmless, and never reported:
  read -d '' with "|| true"     it always ends with a failure, at the end of its input;
                                not with "< file", which may be missing
  x=$(...) || rc=$?             when one of the next lines reads that code
  x=$(...) || die "..."         also deny, refuse, usage and fail
  x=$(...) || x=unknown         also '?', UNREAD and FAILED
  x=$(...), an empty x refused  the first line that reads x is [ -n "$x" ] || return 1,
                                [ -z "$x" ] && exit 1 or the same with "if"
"swallow-ok: <reason>" on the line, or on the comment line above, exempts it.
Exit: 0 clean, or the baseline was written; 1 new findings (path:line: shape: text);
      2 usage error or cannot evaluate.
EOF
        exit 0 ;;
esac

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
ROOT="$(cd "$SELF_DIR/../.." && pwd)"
BASELINE=""
WRITE=0
RANGE=""
while [ $# -gt 0 ]; do
    case "$1" in
        --root)           [ $# -ge 2 ] || { echo "check-swallowed-errors: --root needs a dir" >&2; exit 2; }
                          ROOT="$2"; shift 2 ;;
        --baseline)       [ $# -ge 2 ] || { echo "check-swallowed-errors: --baseline needs a file" >&2; exit 2; }
                          BASELINE="$2"; shift 2 ;;
        --write-baseline) WRITE=1; shift ;;
        --range)          [ $# -eq 2 ] && [ -n "$2" ] && [ -z "$BASELINE" ] && [ "$WRITE" -eq 0 ] || { echo "check-swallowed-errors: --range needs a base and stands alone" >&2; exit 2; }
                          RANGE="$2"; shift 2 ;;
        *) echo "usage: check-swallowed-errors.sh [--root DIR] [--baseline FILE] [--write-baseline]" >&2; exit 2 ;;
    esac
done
[ -d "$ROOT" ] || { echo "check-swallowed-errors: root '$ROOT' is not a directory" >&2; exit 2; }
[ -n "$BASELINE" ] || BASELINE="$SELF_DIR/swallowed-errors-baseline.txt"

# shellcheck source=../lib/prim.sh
. "$SELF_DIR/../lib/prim.sh" || { echo "check-swallowed-errors: cannot load scripts/lib/prim.sh" >&2; exit 2; }
WORK="$(tmpdir)" || { echo "check-swallowed-errors: mktemp failed" >&2; exit 2; }
trap 'rm -rf "$WORK"' EXIT

export P_DEVNULL='\$\(.*2>/dev/null.*\)'
export P_TRUE='(\$\(|(^|[ \t;|&])read[ \t]).*\|\|[ \t]*(true|:)([ \t;)]|$)'
export P_ZERO="\\|\\|[ \\t]*(echo|printf)[ \\t]+(0|\"0\"|'0'|\\[\\]|\"\\[\\]\"|'\\[\\]')([ \\t;)\"'|&]|\$)"

export P_HANDLED='\)"?[ \t]*\|\|.*(return|exit)[ \t]+([1-9]|"?\$)|\)"?[ \t]*\|\|[ \t]*(return|exit)[ \t]*($|[;}])|^(if|elif|while|until)[ \t]+(![ \t]+)?[A-Za-z_][A-Za-z0-9_]*="?\$\('
export P_ASSIGN='(^|[;&|{!()][ \t]*|(if|elif|then|else|do|while|until)[ \t]+)[A-Za-z_][A-Za-z0-9_]*\+?="?[^ \t]*\$\('
export P_WORD='(^|[ \t;&|{!(])[A-Za-z_][A-Za-z0-9_]*\+?=[^ \t]*$'
export P_COMMAND='^[ \t]+[^ \t;|&)}#<>\\]'
export P_REDIRECT='^[ \t]+([0-9]*[<>]+[&|]?|&>+)[ \t]*("[^"]*"|[^ \t;|&)"])+'
export P_MASKED='(^|[;&|{][ \t]*)(local|declare|typeset|export|readonly)[ \t][^;]*="?\$\('
LEAVE='((return|exit)[ \t]+([1-9]|"?\$)|(die|deny|refuse|usage|fail)([ \t;}]|$))'
export P_LEAVE="^$LEAVE"
export P_OR_LEAVE="^[ \\t]*\\|\\|[ \\t]*(\\{[ \\t]*((echo|printf)[ \\t][^|;]*;[ \\t]*)?)?$LEAVE"
export P_AND_LEAVE="^[ \\t]*&&[ \\t]*(\\{[ \\t]*((echo|printf)[ \\t][^|;]*;[ \\t]*)?)?$LEAVE"
export P_NAMED="\\)\"?[ \\t]*\\|\\|[ \\t]*(\\{[ \\t]*)?(die|deny|refuse|usage|fail)([ \\t;}]|\$)"
export P_KEPT='\)"?[ \t]*\|\|[ \t]*(\{[ \t]*)?[A-Za-z_]*(rc|RC)=(\$\?|[1-9])'
export P_UNKNOWN="\\|\\|[ \\t]*[A-Za-z_][A-Za-z0-9_]*=[\"']?(\\?|unknown|UNKNOWN|UNREAD|FAILED)[\"']?([ \\t;})]|\$)"
export P_LITERAL="\\[\\[?[ \\t]+\"?\\$\\(.*2>/dev/null[^)]*\\)\"?[ \\t]+==?[ \\t]+[\"']?[^\"'\$ \\t]"
export P_FLAG="\\|\\|[ \\t]*(\\{[ \\t]*)?[A-Za-z_][A-Za-z0-9_]*=[\"']?[A-Za-z0-9?]"
export P_CUT="(^|[;&|({!]|then|if|elif|do|else)[ \\t]*(!)?[ \\t]*(printf|echo)[ \\t][^|]*\\|[ \\t]*(LC_ALL=C[ \\t]+)?grep[ \\t]+(-[A-Za-z]*q|--quiet|-[A-Za-z]+[ \\t]+-[A-Za-z]*q)"
export P_FEED="<[ \\t]+<\\([ \\t]*(find|git|gh|jq|curl|ls|ssh|python3|node|bash|[a-z_]+_(ssh|read|list|files))[ \\t]"
export P_TWO="(\\[\\[?|test)[ \\t]+\"?\\$\\(.*\\)\"?[ \\t]+(!=|==?)[ \\t]+\"?\\$\\("
export P_TO_END="(^|[ \\t;])read[ \\t]([^|;&<]|<<)*-d[ \\t]*(''|\"\")([^|;&<]|<<)*\\|\\|[ \\t]*(true|:)[ \\t]*(#.*)?\$"
OK_VALUE="(return[ \\t]+(0|''|\"\"|\\[\\]|\\{\\}|true)|process\\.exit\\(0\\))[ \\t]*;?"
export P_RETURN="(^|[;{)][ \\t]*)$OK_VALUE([ \\t]*\\}.*)?\$"
export P_CATCH='(^|[^.A-Za-z0-9_$])catch[ \t]*(\([^)]*\))?[ \t]*\{[ \t]*'
export P_CATCH_VALUE="${P_CATCH}${OK_VALUE}[ \\t]*\\}"
export P_CATCH_EMPTY="${P_CATCH}\\}"
export P_CATCH_SET="(^|[;{)][ \\t]*)[A-Za-z_\$][A-Za-z0-9_.\$]*[ \\t]*=[ \\t]*(undefined|null|0|''|\"\"|\\[\\]|\\{\\}|new (Map|Set)\\(\\))[ \\t]*;?([ \\t]*\\}.*)?\$"
export P_PROMISE="\\.catch\\([ \\t]*(\\([^)]*\\)|[A-Za-z_\$][A-Za-z0-9_\$]*)[ \\t]*=>[ \\t]*(0|''|\"\"|\\[\\]|\\(\\{\\}\\)|true|process\\.exit\\(0\\))[ \\t]*\\)"

export P_MARK='(#|//|/\*).*swallow-ok[:][ \t]*([^ \t<"]|$)'

scan() {
    awk -v F="$1" -v UNREAD="${2:-0}" '
    BEGIN {
        pd = ENVIRON["P_DEVNULL"]; pt = ENVIRON["P_TRUE"]; pz = ENVIRON["P_ZERO"]; prev_ok = 0
        ph = ENVIRON["P_HANDLED"]; pm = ENVIRON["P_MASKED"]; pa = ENVIRON["P_ASSIGN"]; pw = ENVIRON["P_WORD"]; px = ENVIRON["P_COMMAND"]; pe = ENVIRON["P_REDIRECT"]; pr = ENVIRON["P_RETURN"]; pc = ENVIRON["P_CATCH"] "$"; pv = ENVIRON["P_CATCH_VALUE"]; pp = ENVIRON["P_PROMISE"]
        pl = ENVIRON["P_LEAVE"]; po = ENVIRON["P_OR_LEAVE"]; pn = ENVIRON["P_AND_LEAVE"]; pd_named = ENVIRON["P_NAMED"]; pk_rc = ENVIRON["P_KEPT"]; pu = ENVIRON["P_UNKNOWN"]; pf = ENVIRON["P_TO_END"]
        pce = ENVIRON["P_CATCH_EMPTY"]; pcs = ENVIRON["P_CATCH_SET"]; plit = ENVIRON["P_LITERAL"]; pflag = ENVIRON["P_FLAG"]; pcut = ENVIRON["P_CUT"]; pfeed = ENVIRON["P_FEED"]; ptwo = ENVIRON["P_TWO"]
        js = (F ~ /\.(mjs|js|ts|tsx)$/); pk = ENVIRON["P_MARK"]
    }
    function idle(line, text) { if (line) printf "%s\tidle-mark\t%d\t%s\n", F, line, text }
    function leave_catch() { if (!used) idle(muted, muted_text); muted = 0; used = 0 }
    function mention(text, v) { return match(text, "\\$(" v "|[{]" v ")([^A-Za-z0-9_]|$)") }
    function looked_at(v, rest,   k) {
        if (mention(rest, v)) return 1
        for (k = at + 1; k <= NR && k <= at + 12; k++) if (L[k] !~ /^[ \t]*#/ && mention(L[k], v)) return 1
        return 0
    }
    function empty_refused(v, rest,   k, left, kind, text, seen, said) {
        text = rest; seen = 0; said = 0
        for (k = at; k <= NR && seen < 8; ) {
            if (text ~ /^[ \t]*(echo|printf)[ \t]+"[^"]*"[ \t]*$/ && mention(text, v)) said = 1
            else if (text !~ /^[ \t]*#/ && mention(text, v)) {
                left = substr(text, 1, RSTART - 1); text = substr(text, RSTART + 1)
                if (left ~ /(\[\[?|test)[ \t]+"?$/ && text ~ ("^([{]" v "[}]|" v ")\"?[ \t]+==?[ \t]+[\"\047]?[^\"\047$ \t]")) return 1
                if (said) return 0
                if (left !~ /(^|[ \t;])(\[\[?|test)[ \t]+-[nz][ \t]+"?$/) return 0
                kind = (left ~ /-n[ \t]+"?$/) ? "n" : "z"
                if (!sub("^([{]" v "(:?-)?[}]|" v ")\"?[ \t]*(\\]\\]?)?", "", text)) return 0
                sub(/(\[\[?|test)[ \t]+-[nz][ \t]+"?$/, "", left)
                if (kind == "n") return left ~ /(^|;)[ \t]*$/ && text ~ po
                if (left ~ /(^|;)[ \t]*$/) return text ~ pn
                if (left !~ /(^|;)[ \t]*if[ \t]+$/ || !sub(/^[ \t]*;[ \t]*then[ \t]*/, "", text)) return 0
                for (; k <= NR; text = L[k]) { sub(/^[ \t]+/, "", text); if (text != "" && text !~ /^#/) return text ~ pl; if (++k > NR) break }
                return 0
            }
            if (k > at && text ~ "(^|[;&|({]|then|else|do)[ \t]*" v "[+]?=") return 0
            if (++k > NR) break
            text = L[k]; if (text !~ /^[ \t]*(#|$)/) seen++
        }
        return 0
    }
    function told(p, line,   v, w, rest) {
        if (p ~ pd_named || line ~ pu) return 1
        if (match(p, pk_rc)) {
            w = substr(p, RSTART, RLENGTH); sub(/^.*[|{ \t]/, "", w); sub(/=.*$/, "", w)
            rest = line; sub("^.*[|{ \t]" w "=", "", rest)
            return looked_at(w, rest)
        }
        v = p; if (!match(v, /[A-Za-z_][A-Za-z0-9_]*=/)) return 0
        v = substr(v, RSTART, RLENGTH - 1)
        if (match(p, pflag)) {
            w = substr(p, RSTART, RLENGTH); sub(/=.*$/, "", w); sub(/^.*[|{ \t]/, "", w)
            if (w != v) return 1
        }
        if (gsub("(^|[^A-Za-z0-9_$])" v "=", "&", line) > 2) return 0
        rest = line; sub("^.*[^A-Za-z0-9_$]" v "=", "", rest); if (rest == line) sub("^" v "=", "", rest)
        return empty_refused(v, rest)
    }
    function unread(line,   i, c, n, part, parts, stack, top, two, from, lost, rest, word) {
        n = 1; from = 0; split("", lost); parts = ""; stack = ""
        for (i = 1; i <= length(line); i++) {
            c = substr(line, i, 1); two = substr(line, i, 2); top = substr(stack, length(stack))
            if (c == "\\") { if (two != "\\$") i++; continue }
            if (two == "$(" || two == "${") { if (stack !~ /s/) from = (parts ~ pw) ? length(parts) + 1 : 0; stack = stack "s"; parts = parts two; i++; continue }
            if (c == "\"") { stack = (top == "d") ? substr(stack, 1, length(stack) - 1) : stack "d"; parts = parts c; continue }
            if (top == "d") {
                if (c == "$") parts = parts c
                if (substr(line, i, 11) == "2>/dev/null") { parts = parts "2>/dev/null"; i += 10 }
                continue
            }
            if (c == "\047") {
                two = substr(line, i + 1); if (index(two, c)) two = substr(two, 1, index(two, c) - 1)
                i += length(two) + 1; if (index(two, "2>/dev/null") || index(two, "$(")) parts = parts two
                continue
            }
            if (c == "(" || (c == "{" && (top ~ /[ps]/ || parts ~ /(\|\||&&)[ \t]*$/))) stack = stack "p"
            else if ((c == ")" || c == "}") && top ~ /[ps]/) {
                stack = substr(stack, 1, length(stack) - 1)
                if (top == "s" && stack !~ /s/ && from && index(substr(parts, from), "2>/dev/null")) {
                    rest = substr(line, i + 1); word = ""
                    if (stack ~ /d$/ && match(rest, /^([^"\\]|\\.)*"/)) { word = substr(rest, 1, RLENGTH); rest = substr(rest, RLENGTH + 1) }
                    if (match(rest, /^[^ \t;|&)]+/)) { word = word substr(rest, 1, RLENGTH); rest = substr(rest, RLENGTH + 1) }
                    while (sub(pe, "", rest)) continue
                    if (word ~ /\$\([^(]/ || rest ~ px) lost[n] = 1
                }
            }
            if (c == ";" && stack == "") { part[n++] = parts; parts = "" } else parts = parts c
        }
        part[n] = parts (stack ~ /[ps]/ ? ")" : "")
        for (i = 1; i <= n; i++) {
            sub(/^[ \t]+/, "", part[i])
            if (part[i] !~ pd) continue
            if (lost[i] || part[i] ~ pm || part[i] !~ pa || (part[i] !~ ph && !(told(part[i], line) && (known = 1)) && (i == n || part[i + 1] !~ /^[ \t]*[a-z_]*rc=\$\?/))) return 1
        }
        return 0
    }
    function judge() {
        s = $0; sub(/^[ \t]+/, "", s); sub(/\r$/, "", s)
        shown = s; gsub(/\t/, "␉", shown)
        is_comment = js ? (s ~ /^(\/\/|\/\*|\*)/) : (s ~ /^#/)
        ok = (index($0, "swallow-ok:") > 0); mark = ($0 ~ pk && (!is_comment || s ~ /^[#\/* \t]*swallow-ok[:]/)) ? at : 0
        if (UNREAD) { idle(mark, shown); return }
        if (is_comment) { idle(above, above_text); above = mark; above_text = shown }
        found = 0; opens = 0; known = 0; quiet = (ok || prev_ok); raw = $0
        if (ok && !is_comment) { if (!sub(/\/\*[^*]*swallow-ok[:][^*]*\*\//, "", s)) sub(/swallow-ok[:].*$/, "", s); raw = s }
        if (js) {
            if (!is_comment) {
                t = s; gsub(/"([^"\\]|\\.)+"/, "\"s\"", t); gsub(/\047([^\047\\]|\\.)+\047/, "\"s\"", t); gsub(/`([^`\\]|\\.)+`/, "\"s\"", t)
                sub(/[ \t]+\/\/.*$/, "", t); sub(/[ \t]*\/\*.*\*\/$/, "", t)
                gsub(/(=>|function[^{]*\))[ \t]*\{[^{}]*\}/, "f", t)
                if (inner && depth - 1 <= inner && sub(/^\}/, "", t)) { depth--; inner = 0 }
                code = t
                if (s ~ pv || s ~ pp || s ~ pce) found = 1
                else if (depth > 0 && !inner && (code ~ pr || code ~ pcs)) { if (silent) used = 1; else found = 1 }
                if (found && !quiet) printf "%s\tcatch-value\t%d\t%s\n", F, at, shown
                if (depth > 0 && !inner && code ~ /(=>|function[^{]*\))[ \t]*\{$/) inner = depth
                if (depth > 0) { depth += gsub(/\{/, "", t); depth -= gsub(/\}/, "", t); if (depth < 0) depth = 0 }
                if (depth <= inner) inner = 0
                opens = (code ~ pc)
                if (silent && (opens || depth == 0)) { leave_catch(); silent = 0; inner = 0 }
                if (opens) {
                    depth = 1; silent = quiet
                    if (ok) { muted = mark; muted_text = shown } else { muted = above; muted_text = above_text; above = 0 }
                }
            }
        } else if (!is_comment) {
            if (raw ~ pd && !(raw ~ plit && gsub(/2>\/dev\/null/, "&", raw) == 1 && (known = 1)) && unread(s)) { found = 1; if (!quiet) printf "%s\tcmdsub-devnull\t%d\t%s\n", F, at, shown }
            t = raw; if (sub(pf, "", t)) known = 1
            if (t ~ pt) { found = 1; if (!quiet) printf "%s\ttrue-after-read\t%d\t%s\n", F, at, shown }
            if (pipefail && raw ~ pcut) { found = 1; if (!quiet) printf "%s\tcut-pipe\t%d\t%s\n", F, at, shown }
            if (raw ~ pfeed) { found = 1; if (!quiet) printf "%s\tlost-read\t%d\t%s\n", F, at, shown }
            if (raw ~ ptwo) { found = 1; if (!quiet) printf "%s\ttwo-reads\t%d\t%s\n", F, at, shown }
            if (raw ~ pz) { found = 1; if (!quiet) printf "%s\tdefault-zero\t%d\t%s\n", F, at, shown }
        }
        if (!is_comment) {
            if (!found && !opens && !known) idle(mark, shown)
            if ((!found && !known) || ok) idle(above, above_text)
            above = 0
        }
        prev_ok = (is_comment && ok)
    }
    { L[NR] = $0; if ($0 ~ /^[ \t]*set[ \t].*pipefail/) pipefail = 1 }
    END {
        for (at = 1; at <= NR; at++) { $0 = L[at]; judge() }
        if (silent) leave_catch()
        idle(above, above_text)
    }'
}

die() { echo "check-swallowed-errors: $1, cannot evaluate" >&2; exit 2; }
at() {
    local entry
    : > "$3"
    [ -n "$2" ] || return 0
    entry=$(git ls-tree --full-tree --name-only "$1" -- "$2") || return 1
    [ -z "$entry" ] || git show "$1:$2" > "$3"
}
judge_range() {
    local top before status path old unread rows=scripts/lint/swallowed-errors-baseline.txt red=0
    { top=$(git rev-parse --show-toplevel) && cd "$top"; } || die "not in a git work tree"
    before=$(git merge-base "$RANGE" HEAD) || die "no common commit with the base $RANGE"
    git -c diff.renameLimit=0 diff -M -C --name-status -z --diff-filter=ACMRT "$before" HEAD -- scripts > "$WORK/changed" || die "git diff failed"
    : > "$WORK/moved"
    : > "$WORK/spent"
    : > "$WORK/out"
    while IFS= read -r -d '' status; do
        IFS= read -r -d '' path || die "cannot read the changed paths"
        old=$path
        case "$status" in
            [RC]*) IFS= read -r -d '' path || die "cannot read the changed paths"
                printf '%s\t%s\n' "$old" "$path" >> "$WORK/moved" ;;
            A) old="" ;;
        esac
        case "$old$path" in *[$'\t\n\\']*) die "a changed path holds a tab, a line break or a backslash" ;; esac
        unread=0
        case "$path" in */test-*.sh | */test-*.mjs | */testlib-*.sh | */testlib-*.mjs | *.test.mjs | *.test.js | *.test.ts | *.test.tsx | *.spec.ts | */fixtures/* | */testdata/* | *.md) continue ;; *.sh | *.mjs | *.js | *.ts | *.tsx) ;; *) unread=1 ;; esac
        : > "$WORK/left"
        { [ -z "$old" ] || [ "$old" = "$path" ] || at HEAD "$old" "$WORK/left"; } || die "cannot read $old"
        { at "$before" "$old" "$WORK/was" && at HEAD "$path" "$WORK/is"; } || die "cannot read $path"
        { scan "$path" "$unread" < "$WORK/was" > "$WORK/was.hits" && scan "$path" "$unread" < "$WORK/left" > "$WORK/left.hits" && scan "$path" "$unread" < "$WORK/is" > "$WORK/is.hits"; } || die "scan of $path failed"
        awk -F'\t' -v old="$old" -v spent="$WORK/spent.new" '
        BEGIN { printf "" > spent }
        FILENAME == ARGV[1] { was[$2 "\t" $4]++; next }
        FILENAME == ARGV[2] { was[$2 "\t" $4]--; next }
        FILENAME == ARGV[3] { if ($1 == old) was[$2 "\t" $4]--; next }
        was[$2 "\t" $4]-- <= 0 { printf "%s:%s: %s: %s\n", $1, $3, $2, $4; next }
        $1 != old { printf "%s\t%s\t-\t%s\n", old, $2, $4 > spent }
        ' "$WORK/was.hits" "$WORK/left.hits" "$WORK/spent" "$WORK/is.hits" >> "$WORK/out" || die "awk failed on $path"
        cat "$WORK/spent.new" >> "$WORK/spent" || die "cannot keep the moved findings"
    done < "$WORK/changed"
    { at "$before" "$rows" "$WORK/rows.was" && at HEAD "$rows" "$WORK/rows.is"; } || die "cannot read $rows"
    awk -F'\t' '
    FILENAME == ARGV[1] { from[$2] = $1; next }
    FILENAME == ARGV[2] { was[$1 "\t" $2] = $3 + 0; next }
    ($1 "\t" $2) in is { printf "%s\t%s\t%s (a second row)\n", $1, $2, $3 }
    { is[$1 "\t" $2] += $3; path[$1 "\t" $2] = $1; kind[$1 "\t" $2] = $2 }
    END {
        for (k in is) {
            allowed = was[k] + 0
            if (is[k] > allowed && path[k] in from) {
                o = from[path[k]] "\t" kind[k]
                free = was[o] - is[o] - used[o]
                take = is[k] - allowed; if (take > free) take = free
                if (take > 0) { used[o] += take; allowed += take }
            }
            if (is[k] > allowed) printf "%s\t%d\n", k, is[k]
        }
    }
    ' "$WORK/moved" "$WORK/rows.was" "$WORK/rows.is" > "$WORK/grown" || die "awk failed on $rows"
    if [ -s "$WORK/out" ]; then
        LC_ALL=C sort "$WORK/out"
        advice
        red=1
    fi
    if [ -s "$WORK/grown" ]; then
        cat "$WORK/grown"
        echo "check-swallowed-errors: the baseline grew (rows above). It only goes down: handle the error, or mark the line '# swallow-ok: <reason>'." >&2
        red=1
    fi
    exit "$red"
}
advice() {
    echo "check-swallowed-errors: a failed read became a plausible value (listed above). Use run_or_unknown/require_ok from scripts/lib/result.sh," >&2
    echo "  or mark the line 'swallow-ok: <reason>' in a comment. An idle-mark exempts nothing: take the mark out. Existing findings are the baseline: scripts/lint/swallowed-errors-baseline.txt." >&2
}
[ -z "$RANGE" ] || judge_range

FILES="$WORK/files"
( cd "$ROOT" && find scripts/hooks scripts/cr scripts/handover scripts/ci -type f -name '*.sh' \
    ! -name 'test-*.sh' ! -path '*/fixtures/*' ! -path '*/testdata/*' ) > "$FILES.raw" \
    || { echo "check-swallowed-errors: file listing failed under $ROOT (fail-closed)" >&2; exit 2; }
LC_ALL=C sort "$FILES.raw" > "$FILES" || { echo "check-swallowed-errors: sort failed" >&2; exit 2; }
[ -s "$FILES" ] || { echo "check-swallowed-errors: no scripts found under $ROOT/scripts/{hooks,cr,handover,ci}" >&2; exit 2; }

HITS="$WORK/hits"
( cd "$ROOT" && while IFS= read -r f; do scan "$f" < "./$f" || exit 2; done < "$FILES" ) > "$HITS" || { echo "check-swallowed-errors: scan failed" >&2; exit 2; }

if [ "$WRITE" -eq 1 ]; then
    awk -F'\t' '{ c[$1 "\t" $2]++ } END { for (k in c) printf "%s\t%d\n", k, c[k] }' "$HITS" | LC_ALL=C sort > "$BASELINE" \
        || { echo "check-swallowed-errors: cannot write $BASELINE" >&2; exit 2; }
    echo "check-swallowed-errors: baseline written to $BASELINE ($(wc -l < "$BASELINE" | tr -d ' ') rows)"
    exit 0
fi

[ -r "$BASELINE" ] || { echo "check-swallowed-errors: baseline '$BASELINE' not readable (fail-closed)" >&2; exit 2; }

awk -F'\t' '
FILENAME == ARGV[1] { base[$1 "\t" $2] = $3 + 0; next }
{ key = $1 "\t" $2; n[key]++; rows[key] = rows[key] sprintf("%s:%s: %s: %s\n", $1, $3, $2, $4) }
END {
    for (k in n) if (n[k] > (k in base ? base[k] : 0)) { printf "%s", rows[k]; bad = 1 }
    exit bad ? 1 : 0
}' "$BASELINE" "$HITS" > "$WORK/out"
rc=$?
if [ "$rc" -eq 1 ]; then
    LC_ALL=C sort "$WORK/out"
    advice
elif [ "$rc" -ne 0 ]; then
    echo "check-swallowed-errors: awk failed (rc=$rc)" >&2
    rc=2
fi
exit "$rc"
