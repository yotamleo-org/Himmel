# comment-count.awk — the classifier behind scripts/lint/check-new-comments.sh.
#
#   awk -f comment-count.awk -v mode=count|list [-v ranges=<a>:<n>,<a>:<n>] -v path=<name> <file>
#   awk -f comment-count.awk -v mode=tree <file>...
#
# count  prints one integer: the comment lines of <file> outside the keep list.
# list   prints `path:line: text` for each such line; with ranges, only lines inside
#        a range (first line a, n lines) are printed.
# tree   prints `path<TAB>count` for every input file whose count is above zero.
# path   names the file when the content arrives on stdin or under another name.
#
# A comment line is a whole-line `#`, `//` or `--` comment, a `/* */` line, or a trailing
# comment. The keep list is in docs/internals/code-comments.md.

function is_js(p) { return p ~ /\.(js|mjs|cjs|ts|tsx|mts|cts)$/ }
function is_yaml(p) { return p ~ /\.(yml|yaml)$/ }
function is_sh(p) { return p ~ /\.(sh|bash|zsh)$/ }
function lang(p, first) {
    if (p !~ /(^|\/)[^.\/]+$/) return p
    if (first !~ /^#!/) return ""
    if (first ~ /python/) return p ".py"
    if (first ~ /[\/ ](node|bun)([ \t]|$)/) return p ".mjs"
    if (first ~ /[\/ ](ba|z|da)?sh([ \t]|$)/) return p ".sh"
    if (first ~ /awk/) return p ".awk"
    return p ".other"
}

function push(c) { stk = stk c }
function pop() { stk = substr(stk, 1, length(stk) - 1) }
function top() { return substr(stk, length(stk), 1) }
function string_open(   t) { t = top(); return t == sq || t == "\"" || t == "$" }

function heredoc_open(s, i,   r, e) {
    r = substr(s, i)
    match(r, /^<<-?[ \t]*/)
    r = substr(r, RLENGTH + 1)
    e = substr(r, 1, 1)
    if (e == sq || e == "\"") {
        e = index(substr(r, 2), e)
        return e > 1 ? substr(r, 2, e - 1) : ""
    }
    sub(/^\\/, "", r)
    if (match(r, /^[A-Za-z_][A-Za-z0-9_-]*/)) return substr(r, 1, RLENGTH)
    return ""
}

function sh_scan(s, heredocs,   i, n, c, nx, t, tag) {
    n = length(s)
    for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        nx = substr(s, i + 1, 1)
        t = top()
        if (t == sq) { if (c == sq) pop(); continue }
        if (c == "\\") { i++; continue }
        if (t == "$") { if (c == sq) pop(); continue }
        if (t == "\"") {
            if (c == "\"") pop()
            else if (c == "$" && nx == "(") { push("("); i++ }
            else if (c == "$" && nx == "{") { push("{"); i++ }
            else if (c == "`") push("`")
            continue
        }
        if (c == sq || c == "\"") push(c)
        else if (c == "$" && nx == sq) { push("$"); i++ }
        else if (c == "$" && nx == "(") { push("("); i++ }
        else if (c == "$" && nx == "{") { push("{"); i++ }
        else if (c == "`") { if (t == "`") pop(); else push("`") }
        else if (t == "(" && c == "(") push("(")
        else if (t == "(" && c == ")") pop()
        else if (t == "{" && c == "}") pop()
        else if (c == "<" && nx == "<" && t != "{") {
            if (substr(s, i + 2, 1) == "<") { i += 2; continue }
            if (heredocs && pending == "") {
                tag = heredoc_open(s, i)
                if (tag != "") pending = tag
            }
            i++
        }
        else if (c == "#" && t != "{" && (i == 1 || substr(s, i - 1, 1) ~ /[ \t;&|]/)) return i
    }
    return 0
}

function ltrim(s) { sub(/^[ \t]+/, "", s); return s }

function regex_end(s, i, n,   before, j, c, cls) {
    before = substr(s, 1, i - 1)
    sub(/[ \t]+$/, "", before)
    if (before != "" && before !~ /[(,=:\[!&|?{};+*%<>~^-]$/ && before !~ /(^|[^A-Za-z0-9_$.])(return|typeof|void|delete|throw|case|in|of|yield|await|do|else|new)$/) return 0
    for (j = i + 1; j <= n; j++) {
        c = substr(s, j, 1)
        if (c == "\\") { j++; continue }
        if (c == "[") cls = 1
        else if (c == "]") cls = 0
        else if (c == "/" && !cls) return j
    }
    return 0
}

function comment_start(s, kind,   i, c, q, n, prev, js, j, n2) {
    js = (kind == "js")
    n = length(s)
    for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (c == "\\" && kind != "sql" && (q != sq || (kind != "sh" && kind != "yaml"))) { i++; continue }
        if (q != "") {
            if (c == q && q == sq && kind == "yaml" && substr(s, i + 1, 1) == sq) i++
            else if (c == q) q = ""
            continue
        }
        if (kind == "yaml" && c == sq && i > 1 && substr(s, i - 1, 1) !~ /[ \t:,\[{-]/) continue
        if ((c == sq && kind != "awk") || c == "\"" || (c == "`" && js)) { q = c; continue }
        prev = substr(s, i - 1, 1)
        if (kind == "sql" && c == "$" && match(substr(s, i), /^\$([A-Za-z_][A-Za-z0-9_]*)?\$/)) {
            n2 = RLENGTH
            j = index(substr(s, i + n2), substr(s, i, n2))
            if (j) { i += 2 * n2 + j - 2; continue }
        }
        if (kind == "sql" || kind == "css") {
            if (substr(s, i, 2) == "/*" || (kind == "sql" && substr(s, i, 2) == "--")) return i
            if (kind == "css" && tolower(substr(s, i, 4)) == "url(") { j = index(substr(s, i + 4), ")"); if (j && substr(s, i + 4) !~ /^[ \t]*["']/) i += 3 + j }
            continue
        }
        if (kind == "awk") {
            if (c == "#") return i
            if (c == "/") { j = regex_end(s, i, n); if (j) i = j }
            continue
        }
        if (js) {
            if (c != "/") continue
            if (substr(s, i + 1, 1) == "/" || substr(s, i + 1, 1) == "*") return i
            j = regex_end(s, i, n)
            if (j) i = j
            continue
        }
        if (kind == "yaml") { if (c == "#" && (i == 1 || prev ~ /[ \t]/)) return i; continue }
        if (c == "#" && (kind == "py" || i == 1 || prev ~ /[ \t;&|]/)) return i
    }
    return 0
}

function kept(c,   l) {
    sub(/^(#+|\/\/+|\/\*+!?|\*+|--+)[ \t]*/, "", c)
    l = tolower(c)
    if (l ~ /^((see|ref|per|from|source):? +)?<?https?:\/\//) return 1
    if (l ~ /^(copyright|spdx-license-identifier|licensed under|license:)/) return 1
    if (l ~ /^(shellcheck (disable|source|shell|enable)=|eslint-(disable|enable)|stylelint-(disable|enable)|oxlint-(disable|enable)|leak-allow|leak-pattern-allow|gitleaks:allow|old-term-ok|billed-(exempt|opt-in|daemon)|promoted-ok|prettier-ignore|biome-ignore|@ts-(ignore|expect-error|nocheck)|noqa|type: ignore|pylint: (disable|enable)|pragma: no cover)/) return 1 # t13b-ok: marker names in a regex, not a background service
    if (l ~ /^(swallow|prim|gnu|fail-open|read-sink|git-env|tail-pipe|old-term|env-literal|install-scripts|launch-guard|launch-profile|headless-gemini|t13b|vacuous-path|mktemp-unchecked|cr-best-effort|gh-main|pipefail|jq-alt|non-ascii|octal|kill-after|hf)-ok:/) return 1
    return 0
}

function triple_open(s,   i, c, n, d, e) {
    n = length(s)
    for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (c != sq && c != "\"") continue
        d = substr(s, i, 3)
        if (d == c c c) {
            e = index(substr(s, i + 3), d)
            if (!e) return d
            i += e + 4
            continue
        }
        for (i++; i <= n; i++) {
            if (substr(s, i, 1) == "\\") i++
            else if (substr(s, i, 1) == c) break
        }
    }
    return ""
}

function yaml_open(code, ind,   d) {
    if (code !~ /[:-][ \t]+[|>][1-9+-]*[ \t]*$/) return
    match(code, /^[ \t]*(-[ \t]+)?/)
    yrun = (code ~ /^[ \t]*(-[ \t]+)?["']?run["']?[ \t]*:/)
    yblk = (code ~ /^[ \t]*-[ \t]+[|>]/) ? ind : RLENGTH
    ycont = -1
    match(code, /[|>][1-9+-]*[ \t]*$/)
    d = substr(code, RSTART)
    if (match(d, /[1-9]/)) ycont = yblk + substr(d, RSTART, 1)
}

function yaml_pin(pre, c,   h) {
    if (pre !~ /^[ \t]*(-[ \t]+)?["']?uses["']?[ \t]*:/) return 0
    if (c !~ /^#[ \t]*v[0-9][0-9A-Za-z._-]*[ \t]*$/) return 0
    if (!match(pre, /@[0-9a-f]+["']?[ \t]+$/)) return 0
    h = substr(pre, RSTART + 1)
    sub(/[^0-9a-f].*$/, "", h)
    return length(h) == 40
}

function driver_field(p) {
    return header && p ~ /^(\.\/)?scripts\/evidence\/drivers\/.*\.sh$/
}

function counted(p, t,   s, i, j, js, kind, c, code, e, rest, instr, shell) {
    s = ltrim(t)
    js = is_js(p)
    kind = js ? "js" : p ~ /\.sql$/ ? "sql" : p ~ /\.css$/ ? "css" : ""
    if (lineno == 1 && s ~ /^#!/) return ""
    if (kind != "") {
        if (blk) {
            e = index(t, "*/")
            if (e) { blk = 0; if (ltrim(substr(t, e + 2)) != "") header = 0 }
            c = s
            if (blkdoc) return ""
        } else if ((js && s ~ /^\/\//) || (kind == "sql" && s ~ /^--/)) {
            c = s
        } else {
            i = comment_start(t, kind)
            if (i == 0) { if (s != "") header = 0; return "" }
            c = substr(t, i)
            if (substr(c, 1, 2) == "/*") {
                blkdoc = (js && substr(c, 1, 3) == "/**")
                e = index(substr(c, 3), "*/")
                rest = e ? substr(c, e + 4) : ""
                if (!e) blk = 1
                else if (ltrim(rest) != "") header = 0
                if (blkdoc) {
                    if (i > 1 && ltrim(substr(t, 1, i - 1)) != "") header = 0
                    j = comment_start(rest, kind)
                    if (!j) return ""
                    c = substr(rest, j)
                    i = 0
                }
            }
            if (ltrim(substr(t, 1, i - 1)) != "") header = 0
        }
    } else {
        if (is_yaml(p) && yblk >= 0) {
            if (s == "") return ""
            ind = length(t) - length(s)
            if (ycont < 0 && ind > yblk) ycont = ind
            if (ycont >= 0 && ind >= ycont) {
                if (!yrun) return ""
                shell = 1
            } else {
                if (stk != "") unbalanced = 1
                yblk = -1; yrun = 0; heredoc = ""; stk = ""
            }
        }
        if (heredoc != "") {
            if (s == heredoc || t == heredoc) heredoc = ""
            return ""
        }
        if (p ~ /\.py$/) {
            if (pydoc != "") {
                e = index(t, pydoc)
                if (!e) return ""
                t = substr(t, e + 3)
                s = ltrim(t)
                pydoc = ""
            }
            i = comment_start(t, "py")
            code = i ? substr(t, 1, i - 1) : t
            pydoc = triple_open(code)
            if (pydoc != "") { header = 0; return "" }
        }
        if (is_sh(p) || shell) {
            if (shell && s ~ /^#!/) return ""
            if (!trk) stk = ""
            instr = string_open()
            pending = ""
            if (!instr && s ~ /^#/) {
                c = s
            } else {
                if (s != "") header = 0
                i = sh_scan(t, !index(t, "(("))
                if (pending != "") heredoc = pending
                if (i == 0) return ""
                c = substr(t, i)
            }
        } else if (s ~ /^#/) {
            c = s
        } else {
            if (s != "") header = 0
            i = comment_start(t, is_yaml(p) ? "yaml" : (p ~ /\.py$/) ? "py" : (p ~ /\.awk$/) ? "awk" : "sh")
            if (is_yaml(p)) yaml_open(i ? substr(t, 1, i - 1) : t, length(t) - length(s))
            if (i == 0) return ""
            c = substr(t, i)
            if (is_yaml(p) && yaml_pin(substr(t, 1, i - 1), c)) return ""
        }
    }
    if (kept(c)) return ""
    if (driver_field(p) && s ~ /^# (evidence|verify|mutate|not-shown|size|tools|capture):/) return ""
    if (header && ++lead <= 3) return ""
    return c
}

function in_ranges(n,   i) {
    if (nr == 0) return 1
    for (i = 1; i <= nr; i++) if (n >= ra[i] && n < ra[i] + rn[i]) return 1
    return 0
}

function run_file(track,   k, c, p) {
    header = 1; lead = 0; blk = 0; blkdoc = 0; heredoc = ""; pydoc = ""; stk = ""; yblk = -1; ycont = -1; yrun = 0
    trk = track
    nres = 0
    p = lang(cur, buf[1])
    if (p == "") return
    for (k = 1; k <= nbuf; k++) {
        lineno = k
        c = counted(p, buf[k])
        if (c == "") continue
        nres++
        resn[nres] = k; rest_[nres] = c
    }
}

function finish_file(   k) {
    if (cur == "") return
    unbalanced = 0
    run_file(1)
    if (stk != "" || unbalanced) run_file(0)
    cnt = nres
    if (mode == "tree" && cnt > 0) printf "%s\t%d\n", cur, cnt
    if (mode == "list")
        for (k = 1; k <= nres; k++)
            if (in_ranges(resn[k])) printf "%s:%d: %s\n", cur, resn[k], rest_[k]
}

BEGIN {
    sq = sprintf("%c", 39)
    if (mode != "count" && mode != "list" && mode != "tree") {
        print "comment-count.awk: mode must be count, list or tree" > "/dev/stderr"
        failed = 2
        exit 2
    }
    nr = 0
    if (ranges != "") {
        m = split(ranges, parts, ",")
        for (k = 1; k <= m; k++) {
            split(parts[k], ab, ":")
            nr++; ra[nr] = ab[1] + 0; rn[nr] = ab[2] + 0
        }
    }
}

FNR == 1 {
    finish_file()
    cur = (mode == "tree" || path == "") ? FILENAME : path
    cnt = 0; nbuf = 0
}

{ buf[++nbuf] = $0 }

END {
    if (failed) exit failed
    finish_file()
    if (mode == "count") print cnt + 0
}
