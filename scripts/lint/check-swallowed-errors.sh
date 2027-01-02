#!/usr/bin/env bash
# Platform guard: POSIX bash 3.2+.
# check-swallowed-errors.sh — refuse NEW swallowed errors in gate and hook scripts.
# Exit: 0 clean, 1 findings, 2 usage or cannot evaluate.

set -uo pipefail

case "${1:-}" in
    -h|--help)
        cat <<'EOF'
check-swallowed-errors.sh - refuses a new failed read that looks like "all is
well". Tests, fixtures and the folders evidence, eval and testing are not judged.

Usage: check-swallowed-errors.sh --range BASE [--all]
  --range BASE  the .sh, .js, .mjs, .ts and .tsx files under scripts/ that changed
                between the merge base of BASE and HEAD; only a line that was not in
                the file before is judged
  --all         also show the shapes after which nothing takes the empty answer for
                "nothing there"
Shapes:
  cmdsub-devnull   2>/dev/null inside $(...) on one line, when the line does not look at
                   the result: no "|| return 1" or "|| exit 1", no "rc=$?", no "if x=$(...)"
  true-after-read  "|| true" or "|| :" after any $(...) or a read on the line
  default-zero     "|| echo 0" or "|| echo []", also with printf
  lost-read        a loop fed from a command in <(...): nobody sees that the command failed
  two-reads        two $(...) compared with each other: both fail, both are empty, equal
  cut-pipe         a printed list into "grep -qFx" under pipefail: grep leaves early, the
                   pipe counts as failed, a hit looks like a miss
  catch-value      JavaScript and TypeScript: a catch that is empty, or answers or sets 0,
                   '', [], {}, true, undefined or process.exit(0)
  idle-mark        a "swallow-ok: <reason>" that exempts nothing; at a harmless form below it
                   may stay
Reported when the lines after it take the empty answer for "nothing there":
  [ -n "$x" ] || return 0, if [ -n "$x" ] without else, [ "$x" -gt 0 ], a comparison
  with another read, a loop or a pipe that is fed with it, or a catch that answers []
Harmless, and never reported:
  read -d '' with "|| true"     it always ends with a failure, at the end of its input;
                                not with "< file", which may be missing
  x=$(...) || rc=$?             when one of the next lines reads that code; also || bad=1
  x=$(...) || die "..."         also deny, refuse, usage and fail
  x=$(...) || x=unknown         also '?', UNREAD and FAILED
  x=$(...), an empty x refused  the first line that reads x is [ -n "$x" ] || return 1,
                                [ -z "$x" ] && exit 1 or the same with "if"
"swallow-ok: <reason>" on the line, or on the comment line above, exempts it.
Exit: 0 clean; 1 new findings (path:line: shape: text);
      2 usage error or cannot evaluate.
EOF
        exit 0 ;;
esac

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
ALL=0
case "$#:${1:-}:${3:---all}" in 2:--range:--all) ;; 3:--range:--all) ALL=1 ;; *) echo "usage: check-swallowed-errors.sh --range BASE [--all]" >&2; exit 2 ;; esac
RANGE="$2"
[ -n "$RANGE" ] || { echo "check-swallowed-errors: --range needs a base" >&2; exit 2; }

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
SET_VALUE="[A-Za-z_\$][A-Za-z0-9_.\$]*[ \\t]*=[ \\t]*(undefined|null|0|''|\"\"|\\[\\]|\\{\\}|new (Map|Set)\\(\\))[ \\t]*;?"
export P_CATCH_SETS="${P_CATCH}${SET_VALUE}[ \\t]*\\}"
export P_CATCH_SET="(^|[;{)][ \\t]*)${SET_VALUE}([ \\t]*\\}.*)?\$"
export P_PROMISE="\\.catch\\([ \\t]*(\\([^)]*\\)|[A-Za-z_\$][A-Za-z0-9_\$]*)[ \\t]*=>[ \\t]*(0|''|\"\"|\\[\\]|\\(\\{\\}\\)|true|process\\.exit\\(0\\))[ \\t]*\\)"

export P_MARK='(#|//|/\*).*swallow-ok[:][ \t]*([^ \t<"]|$)'

scan() {
    awk -v F="$1" -v UNREAD="$2" -v BEFORE="$3" '
    BEGIN {
        pd = ENVIRON["P_DEVNULL"]; pt = ENVIRON["P_TRUE"]; pz = ENVIRON["P_ZERO"]; prev_ok = 0
        ph = ENVIRON["P_HANDLED"]; pm = ENVIRON["P_MASKED"]; pa = ENVIRON["P_ASSIGN"]; pw = ENVIRON["P_WORD"]; px = ENVIRON["P_COMMAND"]; pe = ENVIRON["P_REDIRECT"]; pr = ENVIRON["P_RETURN"]; pc = ENVIRON["P_CATCH"] "$"; pv = ENVIRON["P_CATCH_VALUE"]; pp = ENVIRON["P_PROMISE"]
        pl = ENVIRON["P_LEAVE"]; po = ENVIRON["P_OR_LEAVE"]; pn = ENVIRON["P_AND_LEAVE"]; pd_named = ENVIRON["P_NAMED"]; pk_rc = ENVIRON["P_KEPT"]; pu = ENVIRON["P_UNKNOWN"]; pf = ENVIRON["P_TO_END"]
        pce = ENVIRON["P_CATCH_EMPTY"]; pcs = ENVIRON["P_CATCH_SET"]; pcl = ENVIRON["P_CATCH_SETS"]; plit = ENVIRON["P_LITERAL"]; pflag = ENVIRON["P_FLAG"]; pcut = ENVIRON["P_CUT"]; pfeed = ENVIRON["P_FEED"]; ptwo = ENVIRON["P_TWO"]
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
            if (w != v) { rest = line; sub("^.*[|{ \t]" w "=", "", rest); return looked_at(w, rest) }
        }
        if (gsub("(^|[^A-Za-z0-9_$])" v "=", "&", line) > 2) return 0
        rest = line; sub("^.*[^A-Za-z0-9_$]" v "=", "", rest); if (rest == line) sub("^" v "=", "", rest)
        return empty_refused(v, rest)
    }
    function outside_text(t) { gsub(/"([^"\\]|\\.)*"|\047([^\047\\]|\\.)*\047|`([^`\\]|\\.)*`/, "", t); return t !~ /["\047`]/ }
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
        if (ok && !is_comment) {
            if (js && match(s, /\/\*[^*]*swallow-ok[:][^*]*\*\//) && outside_text(substr(s, 1, RSTART - 1))) s = substr(s, 1, RSTART - 1) substr(s, RSTART + RLENGTH)
            else if (js && match(s, /\/\/[^"\047`]*swallow-ok[:].*$/) && outside_text(substr(s, 1, RSTART - 1))) s = substr(s, 1, RSTART - 1)
            else if (!js) sub(/swallow-ok[:].*$/, "", s)
            raw = s
        }
        plain = s
        if (ok && !is_comment) { sub(/[ \t]*(#|\/\/|\/\*)?[ \t]*$/, "", plain); gsub(/\t/, "␉", plain); if (BEFORE) quiet = 0 } else plain = shown
        if (BEFORE && prev_ok) quiet = 0
        if (js) {
            if (!is_comment) {
                t = s; gsub(/"([^"\\]|\\.)+"/, "\"s\"", t); gsub(/\047([^\047\\]|\\.)+\047/, "\"s\"", t); gsub(/`([^`\\]|\\.)+`/, "\"s\"", t)
                sub(/[ \t]+\/\/.*$/, "", t); sub(/[ \t]*\/\*.*\*\/$/, "", t)
                gsub(/(=>|function[^{]*\))[ \t]*\{[^{}]*\}/, "f", t)
                if (inner && depth - 1 <= inner && sub(/^\}/, "", t)) { depth--; inner = 0 }
                code = t
                if (s ~ pv || s ~ pp || s ~ pce || s ~ pcl) found = 1
                else if (depth > 0 && !inner && (code ~ pr || code ~ pcs)) { if (silent) { used = 1; if (BEFORE) printf "%s\tcatch-value\t%d\t%s\n", F, at, plain } else found = 1 }
                if (found && !quiet) printf "%s\tcatch-value\t%d\t%s\n", F, at, plain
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
            if (raw ~ pd && !(raw ~ plit && gsub(/2>\/dev\/null/, "&", raw) == 1 && (known = 1)) && unread(s)) { found = 1; if (!quiet) printf "%s\tcmdsub-devnull\t%d\t%s\n", F, at, plain }
            t = raw; if (sub(pf, "", t)) known = 1
            if (t ~ pt) { found = 1; if (!quiet) printf "%s\ttrue-after-read\t%d\t%s\n", F, at, plain }
            if (pipefail && raw ~ pcut) { found = 1; if (!quiet) printf "%s\tcut-pipe\t%d\t%s\n", F, at, plain }
            if (raw ~ pfeed) { found = 1; if (!quiet) printf "%s\tlost-read\t%d\t%s\n", F, at, plain }
            if (raw ~ ptwo) { found = 1; if (!quiet) printf "%s\ttwo-reads\t%d\t%s\n", F, at, plain }
            if (raw ~ pz) { found = 1; if (!quiet) printf "%s\tdefault-zero\t%d\t%s\n", F, at, plain }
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

taken_for_fine() {
    python3 -I - "$@" <<'PY'
import re
import sys

LEAVES_FINE = r'(?:return(?:\s+0)?|exit(?:\s+0)?|continue|break|true|:)\s*(?:;|\}|$|#)'
LOUD = r'unknown|cannot|unavailable|unreadable|WARN|warn|error|ERROR|\bdie\b|\bfail|refuse|held|HOLD|return [1-9]|exit [1-9]'
SAYS_FINE = r'(?:\{\s*)?(?:echo(?! *"?un)[^;]*;\s*)?' + LEAVES_FINE
REFUSES = r'(?:(?:return|exit)\s+[1-9]|(?:die|deny|fail|refuse)(?!\w))'
CLEANS_UP = r'unlink|release|[cC]lose|kill|rmSync|\brm\(|dispose|abort|cancel|stop\(|chmod|utimes|destroy|removeEventListener|unref|write\(|JSON\.parse\((?:line|l|row|s|raw)\)|statSync|mkdir'
READS = r'readFile|readdir|fetch|query|\.all\(|\.get\(|exec|spawn|parse|await|read[A-Z(]'


def indent(line):
    return len(line) - len(line.lstrip())


def near(lines, at, count):
    return ' '.join(lines[at + 1:at + 1 + count])


def read_cannot_matter(lines, at):
    line = lines[at]
    return (re.search(r'\$\(\s*(?:printf|echo)\s.*\|\s*(?:grep|sed|tr|head|tail)\b[^|]*(?:\|\|\s*(?:true|:))?\s*\)', line)
            or re.search(r'\|\s*grep\b[^|]*\|\|\s*(?:true|:)\s*\)', line)
            or re.search(r'2>&1[^)]*\)"?\s*\|\|\s*(?:true|:)', line)
            or re.search(r'\$\(\s*(?:git (?:-C \S+ )?config\b|command -v |dirname |basename |cat 2>)', line))


def code_is_read(lines, at):
    kept = re.search(r'\)"?\s*(?:&& \w+=0 )?\|\|\s*(\w+)=\$\?(.*)', lines[at])
    after = [kept[2]] + [l for l in lines[at + 1:at + 13] if not re.match(r'\s*#', l)] if kept else []
    return any(re.search(r'\$\{?' + kept[1] + r'(?!\w)', l) for l in after)


def looked_at_here(lines, at):
    line = lines[at]
    return (re.search(r'^\s*(?:if\s+)?\[\s+-[nz]\s+"?\$\{?(\w+)\}?"?\s+\].*\b\1="?\$\(', line)
            or re.search(r'!=\s+"?\$[^|]*\]\s*\|\|\s*(?:break|return 0|continue)', line)
            or re.search(r'\)"?\s*(?:&& \w+=0 )?\|\|\s*(?:(?:held|die|deny|fail|refuse|usage|unknown)(?!\w)|\{[^}]*(?:' + LOUD + '))', line)
            or code_is_read(lines, at)
            or re.search(r'\)"?\s*\|\|\s*\{\s*$', line) and re.search(LOUD, near(lines, at, 1))
            or re.match(r'\s*(?:case|if) .*"?\$\?', near(lines, at, 1))
            or re.search(r'\)"?\s*&&\s*$', line))


def two_reads(line):
    both = r'"\$\([^"]*(?:"[^"]*"[^"]*)*\)"'
    if re.search(r'\$\((?:printf|echo|id|<|date)\b|\$\(< ', line) or re.search(r'\]\s*\|\|\s*(?:\{.*)?(?:' + LOUD + ')', line):
        return False
    more_text = re.search(r'\)[^)"=]*[^)"=\s][^)"=]*"\s*(?:\]|==?|!=)', line.split('[', 1)[-1])
    return not more_text or bool(re.search(both + r'\s*(?:==?|!=)\s*' + both + r'\s*\]', line))


def lost_read(lines, at):
    counted = r'(?:-gt 0\s*\]\]?\s*\|\||-eq 0\s*\]\]?\s*&&).*(?:' + LOUD + ')'
    return not re.search(r'\)\s*\|\|', lines[at]) and not re.search(counted, near(lines, at, 2))


def skipped_in_silence(lines, at, name, value):
    line, set_again = lines[at], r'\b' + name + r'="?\$\('
    if re.search(r'then\s+(?:printf|echo)\b[^;]*' + value, line):
        return False
    if re.search(r';\s*fi\s*$', line):
        end = at
        if re.search(r';\s*else\b', line):
            return False
    else:
        end = next((i for i in range(at + 1, min(len(lines), at + 40)) if lines[i].strip() and indent(lines[i]) <= indent(line)), None)
        if end is None or re.match(r'\s*(?:else|elif)', lines[end]):
            return False
    after = near(lines, end, 1)
    return not re.search(LOUD, after) and not re.search(set_again, after)


def fed_on(lines, at, value):
    line = lines[at]
    if re.match(r'\s*(?:el)?if\b', line):
        if re.match(r'\s*(?:el)?if\s+!', line):
            return False
        end = next((i for i in range(at + 1, min(len(lines), at + 40)) if lines[i].strip() and indent(lines[i]) <= indent(line) and re.match(r'\s*(?:else|fi)\b', lines[i])), None)
        if end is not None and lines[end].strip().startswith('else'):
            return False
    return bool(re.search(r'<<<\s*' + value, line) or re.search(r"printf '%s\\?n?' " + value, line))


def first_use(lines, at, name, value, rest):
    seen = 0
    for i in range(at, min(len(lines), at + 14)):
        line = rest if i == at else lines[i]
        if i > at:
            if re.match(r'\s*(#|$)', line):
                continue
            seen += 1
            if seen > 8 or re.search(r'(?:^|[;&|({\s])' + name + r'\+?=', line) and not re.search(value, line):
                return False
        if not re.search(value, line) or i > at and re.search(r'^(?!\s*case\b).*(?:^|[;&|({\s])' + name + r'\+?="?\$\(', line):
            continue
        if re.search(r'(?:-z\s+' + value + r'\s*\]\]?\s*&&|-n\s+' + value + r'\s*\]\]?\s*\|\|)\s*' + SAYS_FINE, line):
            return True
        if re.search(r'(?:-n\s+' + value + r'\s*\]\]?\s*&&|-z\s+' + value + r'\s*\]\]?\s*\|\|)\s*(?:\{.*)?' + REFUSES, line):
            return True
        if re.search(value + r'\s+-(?:gt|ge|eq|ne)\s+[01]\b', line):
            return not re.search(r'\|\|.*(?:' + LOUD + ')', line)
        if re.match(r'\s*case\s+' + value + r'\s+in', line):
            return bool(re.search(r'(?:^|[\s;])\*\)\s*' + LEAVES_FINE, ' '.join(lines[i:i + 7]).split('esac')[0]))
        if re.search(r'if\s+\[\[?\s+-n\s+' + value + r'\s*\]\]?\s*;\s*then', line):
            return skipped_in_silence(lines, i, name, value)
        if re.search(r'^\s*(?:el)?if\b.*\[\[?\s+' + value + r'\s+==?\s+"?\$', line):
            return True
        if i > at:
            return fed_on(lines, i, value)
    return False


def shell(lines, at, kind):
    line = lines[at]
    if read_cannot_matter(lines, at) or looked_at_here(lines, at):
        return False
    if kind == 'cut-pipe':
        return bool(re.search(r'grep\s+-(?=\w*F)(?=\w*x)\w+', line))
    if kind == 'two-reads':
        return two_reads(line)
    if kind == 'lost-read':
        return lost_read(lines, at)
    if kind == 'cmdsub-devnull' and (re.search(r'\[\[?\s+"?\$\(.*2>/dev/null.*\)"?\s+!=\s+"?\$', line)
                                     or re.search(r'\$\(.*2>/dev/null\)\s*\|\s*jq', line) or re.match(r'\s*"?\$\(\w+ 2>/dev/null \|', line)):
        return True
    if re.search(r'&&\s*\w+="?\$\(.*\)"?\s*;\s*then', line):
        return False
    found = (re.search(r'(?:^|[\s;&|({!])([A-Za-z_]\w*)\+?="?[^\s]*?\$\(', line)
             or re.search(r'(?:^|[\s;&|({!])read\s(?:[^|;&<]*?\s)?([A-Za-z_]\w*)\s*(?:[0-9]*[<>][^|;&]*)?\|\|', line))
    if not found:
        return False
    name, rest = found[1], line[found.end():]
    value = r'"?\$(?:\{' + name + r'(?::?-[^}]*)?\}|' + name + r'(?![A-Za-z0-9_]))"?'
    return bool(re.search(r'\)"?\s*&&\s*(?:break|return(?: 0)?)\b', rest) or re.search(r'\)"?\s*&&\s*\[\s+-z\s+' + value + r'\s+\]', rest)) or first_use(lines, at, name, value, rest)


def script(lines, at):
    start = at
    while start and at - start < 40 and not re.search(r'\btry\b', lines[start]):
        start -= 1
    tried = '\n'.join(lines[start:at + 1]).split('catch')[0]
    after = near(lines, at, 3)
    answer = lines[at].split('catch')[-1] + ' ' + near(lines, at, 1)
    return bool(re.search(READS, tried)) and not (
        re.search(CLEANS_UP, tried) or re.search(r'if \(!|=== undefined|== null|\?\?|return null|throw|error|unknown|unread', after)
        or re.search(r'return (?:true|false|\{|""|\'\'|0)|= null', answer))


path, text, findings, everything = sys.argv[1:]
with open(text, encoding='utf-8', errors='replace', newline='\n') as f:
    lines = f.read().split('\n')
with open(findings, encoding='utf-8', errors='replace', newline='\n') as f:
    for row in filter(None, f.read().split('\n')):
        _, kind, number, shown = row.split('\t', 3)
        at = int(number) - 1
        if everything == '1' or kind == 'idle-mark' or (script(lines, at) if kind == 'catch-value' else shell(lines, at, kind)):
            sys.stdout.buffer.write(f'{path}:{number}: {kind}: {shown}\n'.encode('utf-8', 'replace'))
PY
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
    local top before status path old unread
    { top=$(git rev-parse --show-toplevel) && cd "$top"; } || die "not in a git work tree"
    before=$(git merge-base "$RANGE" HEAD) || die "no common commit with the base $RANGE"
    git -c diff.renameLimit=0 diff -M -C --name-status -z --diff-filter=ACMRT "$before" HEAD -- scripts > "$WORK/changed" || die "git diff failed"
    : > "$WORK/spent"
    : > "$WORK/out"
    while IFS= read -r -d '' status; do
        IFS= read -r -d '' path || die "cannot read the changed paths"
        old=$path
        case "$status" in
            [RC]*) IFS= read -r -d '' path || die "cannot read the changed paths" ;;
            A) old="" ;;
        esac
        case "$old$path" in *[$'\t\n\\']*) die "a changed path holds a tab, a line break or a backslash" ;; esac
        unread=0
        case "$path" in */test-*.sh | */test-*.mjs | */testlib-*.sh | */testlib-*.mjs | *.test.mjs | *.test.js | *.test.ts | *.test.tsx | *.spec.ts | */fixtures/* | */testdata/* | scripts/evidence/* | scripts/eval/* | scripts/testing/* | *.md) continue ;; *.sh | *.mjs | *.js | *.ts | *.tsx) ;; *) unread=1 ;; esac
        { git show "HEAD:$path" > "$WORK/is" && scan "$path" "$unread" 0 < "$WORK/is" > "$WORK/is.hits"; } || die "cannot read $path"
        [ -s "$WORK/is.hits" ] || continue
        : > "$WORK/left"
        { [ -z "$old" ] || [ "$old" = "$path" ] || at HEAD "$old" "$WORK/left"; } || die "cannot read $old"
        at "$before" "$old" "$WORK/was" || die "cannot read $path"
        { scan "$path" "$unread" 1 < "$WORK/was" > "$WORK/was.hits" && scan "$path" "$unread" 1 < "$WORK/left" > "$WORK/left.hits"; } || die "scan of $path failed"
        awk -F'\t' -v old="$old" -v spent="$WORK/spent.new" '
        BEGIN { printf "" > spent }
        FILENAME == ARGV[1] { was[$2 "\t" $4]++; next }
        FILENAME == ARGV[2] { was[$2 "\t" $4]--; next }
        FILENAME == ARGV[3] { if ($1 == old) was[$2 "\t" $4]--; next }
        was[$2 "\t" $4]-- <= 0 { print; next }
        $1 != old { printf "%s\t%s\t-\t%s\n", old, $2, $4 > spent }
        ' "$WORK/was.hits" "$WORK/left.hits" "$WORK/spent" "$WORK/is.hits" > "$WORK/new" || die "awk failed on $path"
        [ ! -s "$WORK/new" ] || taken_for_fine "$path" "$WORK/is" "$WORK/new" "$ALL" >> "$WORK/out" || die "cannot read the lines after the findings in $path"
        cat "$WORK/spent.new" >> "$WORK/spent" || die "cannot keep the moved findings"
    done < "$WORK/changed"
    [ -s "$WORK/out" ] || exit 0
    LC_ALL=C sort "$WORK/out"
    echo "check-swallowed-errors: a failed read looks like an empty answer, and the lines after it take that for fine (listed above)." >&2
    echo "  Look at the result: '|| return 1', '|| die', a value that says unknown, or run_or_unknown/require_ok from scripts/lib/result.sh." >&2
    echo "  Or mark the line 'swallow-ok: <reason>' in a comment. An idle-mark exempts nothing: take the mark out." >&2
    exit 1
}
judge_range
