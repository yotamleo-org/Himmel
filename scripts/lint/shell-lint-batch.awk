BEGIN {
    OFS = "\t"
    for (i = 1; i < ARGC; i++) file[ARGV[i]] = i - 1
}
function finding(tag, number, value) { print file[FILENAME], tag, number, value }

function isname(c) { return c ~ /[A-Za-z0-9_]/ }
function uses(s, v,   off, p, pos, pre, post, skip) {
    off = 0
    while ((p = index(substr(s, off + 1), v)) > 0) {
        pos = off + p
        pre = (pos > 1) ? substr(s, pos - 1, 1) : ""
        post = substr(s, pos + length(v), 1)
        if (!isname(pre) && !isname(post)) {
            skip = substr(s, 1, pos - 1)
            if (skip !~ /10#[$]?[{]?$/) return 1
        }
        off = pos
    }
    return 0
}
function octal_arith() {
    line = $0
    hit = 0
    segs = ""
    rest = line
    while (match(rest, /\(\([^)]*\)\)/)) {
        segs = segs " " substr(rest, RSTART, RLENGTH)
        rest = substr(rest, RSTART + RLENGTH)
    }
    if (match(line, /(^|[;&|[:space:]])let[[:space:]]+/)) segs = segs " " substr(line, RSTART)
    if (segs != "") for (v in tracked) if (uses(segs, v)) { hit = 1; break }
    if (match(line, /^[[:space:]]*(local[[:space:]]+|export[[:space:]]+|declare[[:space:]]+(-[A-Za-z]+[[:space:]]+)?)?[A-Za-z_][A-Za-z0-9_]*=/)) {
        lhs = substr(line, RSTART, RLENGTH - 1)
        sub(/^[[:space:]]*(local[[:space:]]+|export[[:space:]]+|declare[[:space:]]+(-[A-Za-z]+[[:space:]]+)?)?/, "", lhs)
        code = line
        sub(/[[:space:]]#.*$/, "", code)
        isdate = (line ~ /date[^#]*[+][^[:alnum:]%]?%[mdHMSjUVW][^[:alnum:]%]?([)`;[:space:]]|$)/ && code !~ /10#/)
        if (isdate && segs != "") {
            pa = index(line, "((")
            if (pa == 0) pa = index(line, "let")
            if (index(line, "date") < pa && uses(segs, lhs)) hit = 1
        }
        if (!isdate && code !~ /10#/) {
            derived = 0
            for (v in tracked) {
                if (line ~ ("(^|[[:space:]\"])[$][{]?" v "[}\"]*[[:space:]]*[|][[:space:]]*cut[[:space:]]")) derived = 1
                if (line ~ ("cut[[:space:]][^|;]*<<<[[:space:]]*\"?[$][{]?" v "([^[:alnum:]_]|$)")) derived = 1
            }
            isdate = derived
        }
        if (isdate) tracked[lhs] = 1; else delete tracked[lhs]
    }
    if (hit && line !~ /octal-ok/) finding("octal-arith", FNR, line)
}

function hard(l) { return l ~ /(^|[;&|[:space:]])kill[[:space:]]+-(9|KILL|s[[:space:]]+KILL)([^A-Za-z0-9]|$)/ }
function soft(l) { return l ~ /(^|[;&|[:space:]])kill[[:space:]]+(-?["$]|[0-9])/ || l ~ /(^|[;&|[:space:]])kill[[:space:]]+-(TERM|15|INT|HUP|s[[:space:]]+(TERM|INT|HUP))[[:space:]]+["$0-9-]/ }
function fixed(l) { return l ~ /(^|[;&|[:space:]])sleep[[:space:]]+[0-9.]+[[:space:]]*(;|$|#)/ }
function kill_after() {
    if ($0 ~ /^[[:space:]]*$/) return
    l = $0
    if (soft(l) && fixed(l) && hard(l)) { if (l !~ /kill-after-ok/) finding("kill-after", FNR, l); st = 0; return }
    if (st == 2 && hard(l)) { if (l !~ /kill-after-ok/ && sl !~ /kill-after-ok/) finding("kill-after", sn, sl); st = 0; return }
    if (st == 1 && fixed(l) && hard(l)) { if (l !~ /kill-after-ok/) finding("kill-after", FNR, l); st = 0; return }
    if (st == 1 && l ~ /^[[:space:]]*sleep[[:space:]]+[0-9.]+[[:space:]]*(;|$|#)/) { st = 2; sn = FNR; sl = l; return }
    if (soft(l) && fixed(l) && !hard(l)) { st = 2; sn = FNR; sl = l; return }
    st = (soft(l) && !hard(l)) ? 1 : 0
}

function quoted_slash_subst(s,   n, i, c, dq, sq, d, outer, open) {
    if (!index(s, "${")) return 0
    n = length(s)
    for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (sq) { if (c == "\047") sq = 0; continue }
        if (c == "\\") { i++; continue }
        if (c == "\"") dq = !dq
        else if (c == "\047" && !dq) sq = 1
        else if (c == "#" && !dq && (i == 1 || substr(s, i - 1, 1) ~ /[[:space:]]/)) return 0
        else if (c == "$" && substr(s, i + 1, 1) == "(") { outer[++d] = dq; open[d] = 0; dq = 0; i++ }
        else if (c == "(" && !dq && d) open[d]++
        else if (c == ")" && !dq && d) { if (open[d]) open[d]--; else dq = outer[d--] }
        else if (c == "$" && dq && match(substr(s, i, 200), /^\$\{[A-Za-z_0-9]+(\[[^]]*\])?\//)) {
            if (slash_breaks(s, i + RLENGTH, n)) return 1
        }
    }
    return 0
}

function slash_breaks(s, i, n,   c, q, depth, rep) {
    if (substr(s, i, 1) ~ /[\/#%]/) i++
    for (; i <= n; i++) {
        c = substr(s, i, 1)
        if (c == "\\" && q != "\047") { if (rep && substr(s, i + 1, 1) == "/") return 1; i++; continue }
        if (q != "") { if (c == q) q = ""; else if (c == "/" && !rep) return 1; continue }
        if (!rep && (c == "\"" || c == "\047")) q = c
        else if (c == "$" && substr(s, i + 1, 1) == "{") { depth++; i++ }
        else if (c == "}") { if (!depth) return 0; depth-- }
        else if (c == "/" && !depth) rep = 1
    }
    return 0
}

function broken_tmpdir(s,   found, word) {
    while (match(s, ENVIRON["PLAIN_TMPDIR"])) {
        found = substr(s, RSTART, RLENGTH)
        s = substr(s, 1, RSTART - 1) " " substr(s, RSTART + RLENGTH)
        word = found
        sub(/^.?mktemp/, "", word)
        while (sub(/^[[:space:]]+-[dqt]+[[:space:]]+/, " ", word)) {}
        sub(/[[:space:]]*[0-9]*[<>].*/, "", word)
        if ((word ~ /^ ["']?-/ || (found ~ /[[:space:]]-[dq]*t/ && word ~ /\//)) && found ~ ENVIRON["PRIM_TMPDIR"]) return 1
    }
    return s ~ ENVIRON["PRIM_TMPDIR"]
}

function hold_finding(tag, line, raw) {
    held[++held_n] = file[FILENAME] OFS tag OFS line OFS raw
}

function release_held(   i) {
    for (i = 1; i <= held_n; i++) if (!linux_known) print held[i]
    held_n = 0
}

function note_temps(s,   name, value, flags) {
    while (match(s, /(^|[[:space:];&|({])[A-Za-z_][A-Za-z0-9_]*=/)) {
        name = substr(s, RSTART, RLENGTH - 1)
        sub(/^[^A-Za-z_]/, "", name)
        s = value = substr(s, RSTART + RLENGTH)
        sub(/^"/, "", value)
        delete temp[name]
        if (value ~ /^[$]\([[:space:]]*(tmpdir|mktemp)([[:space:]]|\))/) {
            value = substr(value, 1, scan_cmdsub(value, 1, length(value)) - 1)
            sub(/^[$]\([[:space:]]*(tmpdir|mktemp)/, "", value)
            flags = ""
            while (match(value, /^[[:space:]]+-[A-Za-z]+/)) { flags = flags substr(value, RSTART, RLENGTH); value = substr(value, RLENGTH + 1) }
            sub(/^[[:space:]]+/, "", value)
            if (flags ~ /t/ || value ~ /^--tmpdir([[:space:])]|$)/ || value !~ /^["']?[^[:space:]"'0-9<>|&;)]/) temp[name] = "far"
            sub(/^["']/, "", value)
            if (value ~ /^\// || temp[leading_var(value)] == "far") temp[name] = "far"
        } else if (value ~ /^["']?\/[[:alnum:]]/) temp[name] = "far"
        else if (temp[leading_var(value)] ~ /far|own/) temp[name] = temp[leading_var(value)]
        else {
            sub(/[[:space:];"'|&)].*/, "", value)
            if (value ~ /[$][$]|[$][(]|PID|RANDOM|NONCE/ || names_own(value)) temp[name] = "own"
            else if (value ~ /[$].*[\/.]|^[[:alnum:]._]/) temp[name] = "fixed"
        }
    }
}

function names_own(s,   name) {
    while (match(s, /[$][{]?[A-Za-z_][A-Za-z0-9_]*/)) {
        name = substr(s, RSTART, RLENGTH)
        sub(/^[$][{]?/, "", name)
        if (temp[name] == "own") return 1
        s = substr(s, RSTART + RLENGTH)
    }
    return 0
}

function leading_var(s) {
    if (!match(s, /^["']?[$][{]?[A-Za-z_][A-Za-z0-9_]*/)) return ""
    s = substr(s, 1, RLENGTH)
    sub(/^["']?[$][{]?/, "", s)
    return s
}

function torn_replace(s,   name, to) {
    while (match(s, /(^|[^[:alnum:]_-])mv[[:space:]]+(-[A-Za-z-]*[[:space:]]+)*["']?[$][{]?[A-Za-z_]*([Tt][Mm][Pp]|[Tt][Ee][Mm][Pp])[A-Za-z0-9_]*/)) {
        name = substr(s, RSTART, RLENGTH)
        sub(/.*[$][{]?/, "", name)
        s = to = substr(s, RSTART + RLENGTH)
        sub(/^[^[:space:]]*[[:space:]]+/, "", to)
        if (temp[name] == "fixed") return 1
        if (temp[name] == "far" && temp[leading_var(to)] != "far") return 1
    }
    return 0
}

function handled(before, after) {
    sub(/;.*/, "", after)
    if (after ~ /[|][|][[:space:]]*(true|:)([[:space:];)"]|$)/) return 0
    return before ~ /(^|[^[:alnum:]_-])(if|elif|while|until)[[:space:]][^;]*$/ || after ~ /[|][|]|&&/
}

function lone_path(s,   before) {
    while (match(s, /(^|[^[:alnum:]_.\/-])(readlink[[:space:]]+-f|realpath)[[:space:]]/)) {
        before = substr(s, 1, RSTART)
        s = substr(s, RSTART + RLENGTH)
        if (s ~ /^(-[A-Za-z]+[[:space:]]+)*\/nonexist/) path_known = 1
        if (!path_known && !handled(before, s)) return 1
    }
    return 0
}

function scan_cmdsub(s, start, n,   i, c, depth, q, bq, case_d, word, wstart, in_pat, base_d, k_cs, cpos) {
    depth = 1
    q = ""
    bq = 0
    case_d = 0
    cpos = 1
    for (i = start + 2; i <= n; i++) {
        c = substr(s, i, 1)
        if (q == "'") {
            if (c == "'") q = ""
        } else if (q == "$'") {
            if (c == "\\") { i++; continue }
            if (c == "'") q = ""
        } else if (q == "\"") {
            if (c == "\\") { i++; continue }
            if (c == "$" && substr(s, i + 1, 1) == "(") { i = scan_cmdsub(s, i, n); continue }
            if (c == "\"") q = ""
        } else if (bq) {
            if (c == "\\") { i++; continue }
            if (c == "`") bq = 0
        } else {
            if (c == " " || c == "\t") continue
            if (c == "#" && (i == start + 2 || substr(s, i - 1, 1) ~ /[ \t;|&(){}]/)) break
            if (c == "\\") { cpos = 0; i++; continue }
            if (c == "$" && substr(s, i + 1, 1) == "{") { i = scan_param_exp(s, i, n); cpos = 0; continue }
            if (c == "$" && substr(s, i + 1, 1) == "'") { q = "$'"; cpos = 0; i++; continue }
            if (c == "'" || c == "\"") { q = c; cpos = 0; continue }
            if (c == "`") { bq = 1; cpos = 0; continue }
            if (c == ";" && (substr(s, i + 1, 1) == ";" || substr(s, i + 1, 1) == "&")) {
                if (case_d > 0 && depth == base_d[case_d]) in_pat[case_d] = 1
                cpos = 1; i++; continue
            }
            if (c == ";" || c == "|" || c == "&" || c == "{") { cpos = 1; continue }
            if (c == "}") { cpos = 0; continue }
            if (c ~ /[A-Za-z_]/ && (i == start + 2 || substr(s, i - 1, 1) ~ /[ \t;|&(){}]/)) {
                wstart = i
                while (i <= n && substr(s, i, 1) ~ /[A-Za-z0-9_]/) i++
                word = substr(s, wstart, i - wstart)
                if (i > n || substr(s, i, 1) ~ /[ \t;|&(){}<>]/) {
                    if (word == "case" && cpos) {
                        case_d++
                        base_d[case_d] = depth
                        in_pat[case_d] = 0
                        cpos = 0
                    } else if (word == "in" && case_d > 0 && depth == base_d[case_d] && !in_pat[case_d]) {
                        in_pat[case_d] = 1
                        cpos = 1
                    } else if (word == "esac" && cpos && case_d > 0 && depth == base_d[case_d]) {
                        case_d--
                        cpos = 0
                    } else if (cpos && (word == "if" || word == "then" || word == "elif" || word == "else" || word == "while" || word == "until" || word == "do" || word == "time")) {
                        cpos = 1
                    } else {
                        cpos = 0
                    }
                } else {
                    cpos = 0
                }
                i--
                continue
            }
            if (c == "(") {
                if (case_d > 0 && depth == base_d[case_d] && in_pat[case_d] && (i == start + 2 || substr(s, i - 1, 1) != "$")) {
                    continue
                }
                depth++
                cpos = 1
            } else if (c == ")") {
                if (case_d > 0 && depth == base_d[case_d] && in_pat[case_d]) {
                    in_pat[case_d] = 0
                    cpos = 1
                    continue
                }
                depth--
                if (depth == 0) return i
                cpos = 0
            } else if (c == "!" && cpos) {
                cpos = 1
            } else {
                cpos = 0
            }
        }
    }
    scan_open = 1
    scan_open_q = q
    scan_open_depth = depth
    scan_open_case_d = case_d
    for (k_cs = 1; k_cs <= case_d; k_cs++) {
        scan_open_base_d[k_cs] = base_d[k_cs]
        scan_open_in_pat[k_cs] = in_pat[k_cs]
    }
    return n
}

function scan_param_exp(s, start, n,   i, c, depth, q) {
    depth = 1
    q = ""
    for (i = start + 2; i <= n; i++) {
        c = substr(s, i, 1)
        if (q == "'") {
            if (c == "'") q = ""
        } else if (q == "$'") {
            if (c == "\\") { i++; continue }
            if (c == "'") q = ""
        } else if (q == "\"") {
            if (c == "\\") { i++; continue }
            if (c == "$" && substr(s, i + 1, 1) == "(") { i = scan_cmdsub(s, i, n); continue }
            if (c == "\"") q = ""
        } else {
            if (c == "\\") { i++; continue }
            if (c == "$" && substr(s, i + 1, 1) == "'") { q = "$'"; i++; continue }
            if (c == "'" || c == "\"") { q = c; continue }
            if (c == "$" && substr(s, i + 1, 1) == "(") { i = scan_cmdsub(s, i, n); continue }
            if (c == "`") { i = scan_backtick(s, i, n); continue }
            if (c == "$" && substr(s, i + 1, 1) == "{") { depth++; i++; continue }
            if (c == "}") {
                depth--
                if (depth == 0) return i
            }
        }
    }
    scan_open = 1
    scan_open_q = q
    return n
}

function extract_param_subs(s, start, endp, drop_c,   i, c, q, sub_end, inner, res, cleaned) {
    q = ""
    res = ""
    for (i = start + 2; i < endp; i++) {
        c = substr(s, i, 1)
        if (q == "'") {
            if (c == "'") q = ""
        } else if (q == "$'") {
            if (c == "\\") { i++; continue }
            if (c == "'") q = ""
        } else if (q == "\"") {
            if (c == "\\") { i++; continue }
            if (c == "$" && substr(s, i + 1, 1) == "(") {
                sub_end = scan_cmdsub(s, i, endp - 1)
                inner = (substr(s, sub_end, 1) == ")") ? substr(s, i + 2, sub_end - i - 2) : substr(s, i + 2, sub_end - i - 1)
                cleaned = "$(" strip_prim_messages(inner, drop_c) (substr(s, sub_end, 1) == ")" ? ")" : "")
                res = res " " cleaned
                i = sub_end
                continue
            }
            if (c == "`") {
                sub_end = scan_backtick(s, i, endp - 1)
                inner = (substr(s, sub_end, 1) == "`") ? substr(s, i + 1, sub_end - i - 1) : substr(s, i + 1, sub_end - i)
                cleaned = "`" strip_prim_messages(unescape_backtick(inner), drop_c) (substr(s, sub_end, 1) == "`" ? "`" : "")
                res = res " " cleaned
                i = sub_end
                continue
            }
            if (c == "\"") q = ""
        } else {
            if (c == "\\") { i++; continue }
            if (c == "$" && substr(s, i + 1, 1) == "'") { q = "$'"; i++; continue }
            if (c == "'" || c == "\"") { q = c; continue }
            if (c == "$" && substr(s, i + 1, 1) == "(") {
                sub_end = scan_cmdsub(s, i, endp - 1)
                inner = (substr(s, sub_end, 1) == ")") ? substr(s, i + 2, sub_end - i - 2) : substr(s, i + 2, sub_end - i - 1)
                cleaned = "$(" strip_prim_messages(inner, drop_c) (substr(s, sub_end, 1) == ")" ? ")" : "")
                res = res " " cleaned
                i = sub_end
                continue
            }
            if (c == "`") {
                sub_end = scan_backtick(s, i, endp - 1)
                inner = (substr(s, sub_end, 1) == "`") ? substr(s, i + 1, sub_end - i - 1) : substr(s, i + 1, sub_end - i)
                cleaned = "`" strip_prim_messages(unescape_backtick(inner), drop_c) (substr(s, sub_end, 1) == "`" ? "`" : "")
                res = res " " cleaned
                i = sub_end
                continue
            }
        }
    }
    return res
}

function unescape_backtick(s) {
    gsub(/\\`/, "`", s)
    return s
}

function scan_backtick(s, start, n,   i, c) {
    for (i = start + 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (c == "\\") { i++; continue }
        if (c == "`") return i
    }
    scan_open = 1
    scan_open_q = q
    return n
}

function scratch_vars(s,   name, value, source) {
    while (match(s, /(^|[[:space:];&|({])[A-Za-z_][A-Za-z0-9_]*=/)) {
        name = substr(s, RSTART, RLENGTH - 1)
        sub(/^[^A-Za-z_]/, "", name)
        s = substr(s, RSTART + RLENGTH)
        value = s
        sub(/^"/, "", value)
        source = ""
        if (substr(value, 1, 2) == "$(") {
            value = substr(value, 1, scan_cmdsub(value, 1, length(value)))
            if (value ~ /[^[:alnum:]_](mktemp|tmpdir|himmel_tmp_mkdir)([^[:alnum:]_]|$)/) { scratch[name] = 1; continue }
            sub(/^[$]\((CDPATH=[^[:space:]]*[[:space:]]+)?cd[[:space:]]+(-P[[:space:]]+)?(--[[:space:]]+)?"?/, "", value)
        }
        if (match(value, /^[$][{]?[A-Za-z_][A-Za-z0-9_]*/)) {
            source = substr(value, 1, RLENGTH)
            sub(/^[$][{]?/, "", source)
        }
        if (source != "" && (source in scratch)) scratch[name] = 1
        else if (s !~ /^(""|'')?([[:space:];]|$)/) delete scratch[name]
    }
}

function mkdir_claim(s,   target, hit, before, rest, silent) {
    target = "mkdir[[:space:]]+((-v?m[[:space:]]*[\"']?[0-7]+[\"']?|--mode=[0-7]+|-v|--verbose|--)[[:space:]]+)*[\"']?[^-\"'[:space:]]"
    if (s ~ (target "([^;|&]|>&|&>)*&&[[:space:]]*claim_file[[:space:]]")) return 0
    if (s ~ (target "([^;|&]|>&|&>)*[|][|][[:space:]]*((true|:)([[:space:];)}&]|$)|\\[[[:space:]]+-d[[:space:]])")) return 0
    if (!match(s, "(^|[^[:alnum:]_-])" target)) return 0
    hit = substr(s, RSTART, RLENGTH)
    before = substr(s, 1, RSTART - 1) (hit ~ /^mkdir/ ? "" : substr(hit, 1, 1))
    rest = substr(s, RSTART + RLENGTH - 1)
    if (before ~ /\[[[:space:]]+-d[[:space:]][^;|&]*\][[:space:]]*[|][|][[:space:]]*$/) return 0
    if (hit ~ /[[:space:]][A-Za-z0-9_]$/ && before !~ /(^|[;&|({!]|(^|[^[:alnum:]_-])(if|elif|while|until|then|do|else|command|env))[[:space:]]*$/) return 0
    silent = rest ~ /^[^;|&]*2>[[:space:]]*(\/dev\/null|&1)/
    if (before !~ /(^|[^[:alnum:]_-])(if|elif|while|until)[[:space:]][^;]*$/ &&
        before !~ /![[:space:]]+[{(]?[[:space:]]*$/ &&
        rest !~ /^[^;|]*([|][|][[:space:]]*[{(A-Za-z_]|&&[[:space:]]*[^[:space:]])/ &&
        !(silent && rest ~ /^[^;|]*([|][|]|&&)/)) return 0
    if (silent || !match(rest, /^[$][{]?[A-Za-z_][A-Za-z0-9_]*/)) return 1
    hit = substr(rest, 1, RLENGTH)
    sub(/^[$][{]?/, "", hit)
    return !(hit in scratch)
}

function mkdir_claim_list(s,   start, stop, n, clause) {
    n = length(s)
    start = 1
    for (stop = scan_simple_cmd_end(s, 1, n); stop <= n; stop = scan_simple_cmd_end(s, stop + 1, n)) {
        if (substr(s, stop, 1) != ";") continue
        clause = substr(s, start, stop - start)
        if (mkdir_claim(clause) &&
            !(clause ~ /^[[:space:]]*if[[:space:]]+((command|env)[[:space:]]+)?mkdir[[:space:]]([^;&|]|>&|&>)*$/ &&
              guarded_claim(substr(s, stop + 1)))) return 1
        start = stop + 1
    }
    return mkdir_claim(substr(s, start))
}

function guarded_claim(s) {
    sub(/^[[:space:]]*then[[:space:]]+/, "", s)
    return s ~ /^[[:space:]]*if[[:space:]]+claim_file[[:space:]]/ ||
        s ~ /^[[:space:]]*if[[:space:]]+![[:space:]]+claim_file[[:space:]].*[[:space:];](exit|return|break|continue|else)([[:space:];]|$)/ ||
        s ~ /^[[:space:]]*claim_file[[:space:]][^;]*[|][|][[:space:]]*(exit|return|break|continue)([[:space:];]|$)/ ||
        s ~ /^[[:space:]]*claim_file[[:space:]][^;]*&&[[:space:]]*(break|continue|(exit|return)([[:space:]]+0)?)[[:space:]]*(;[[:space:]]*fi([[:space:];]|$)|$)/ ||
        s ~ /^[[:space:]]*claim_file[[:space:]][^;]*[|][|][[:space:]]*\{.*[[:space:];](exit|return|break|continue)([[:space:];]|$)/
}

function open_claim_block(s) {
    return (s ~ /^[[:space:]]*claim_file[[:space:]][^;]*[|][|][[:space:]]*\{/ && s !~ /[;[:space:]]\}/) ||
        (s ~ /^[[:space:]]*if[[:space:]]+![[:space:]]+claim_file[[:space:]]/ && s !~ /[;[:space:]]fi([[:space:];]|$)/)
}

function finish_mkdir_claim(following) {
    if (mkdir_line && !guarded_claim(following))
        print file[mkdir_file], "mkdir-claim", mkdir_line, mkdir_raw
    mkdir_line = 0
}

function lint_mkdir(raw, line,   code, continues) {
    code = strip_unquoted_comment(raw)
    continues = has_trailing_bs(code)
    if (continues) code = raw = substr(raw, 1, length(raw) - 1)
    if (code ~ /([|][|]|&&)[[:space:]]*$/) continues = 1
    code = strip_prim_messages(code)
    if (code !~ /[^[:space:]]/) return
    if (mkdir_chain != "") {
        code = mkdir_chain " " code
        raw = mkdir_chain_raw " " raw
        line = mkdir_chain_line
    }
    if (mkdir_line && open_claim_block(code)) continues = 1
    if (continues) {
        mkdir_chain = code
        mkdir_chain_raw = raw
        mkdir_chain_line = line
        return
    }
    mkdir_chain = ""
    finish_mkdir_claim(code)
    if (index(code, "=")) scratch_vars(code)
    if (!index(code, "mkdir") || !mkdir_claim_list(code)) return
    if (code ~ /^[[:space:]]*if[[:space:]]+((command|env)[[:space:]]+)?mkdir[[:space:]]([^;&|]|>&|&>)*;[[:space:]]*then[[:space:]]*$/ ||
        code ~ /^[[:space:]]*if[[:space:]]+![[:space:]]+((command|env)[[:space:]]+)?mkdir[[:space:]]([^;&|]|>&|&>)*;[[:space:]]*then[[:space:]]+(exit|return|break|continue)([[:space:]]+[0-9]+)?[[:space:]]*;[[:space:]]*fi[[:space:]]*$/ ||
        code ~ /^[[:space:]]*((command|env)[[:space:]]+)?mkdir[[:space:]]([^;&|]|>&|&>)*[|][|][[:space:]]*(exit|return)([[:space:]]+[0-9]+)?[[:space:]]*$/) {
        mkdir_file = FILENAME
        mkdir_line = line
        mkdir_raw = raw
    } else finding("mkdir-claim", line, raw)
}

function strip_prim_messages(s, drop_c,   n, i, out, cmd_pos, in_msg, c, nxt, j, tok, keep, raw, endp, inner, cleaned) {
    n = length(s)
    out = ""
    cmd_pos = 1
    in_msg = 0
    i = 1
    while (i <= n) {
        c = substr(s, i, 1)
        if (c == " " || c == "\t") {
            out = out c
            i++
            continue
        }
        if (c == "#") {
            if (!drop_c) out = out substr(s, i)
            break
        }
        if (c == ";" || c == "|" || c == "&" || c == "(" || c == ")" || c == "{" || c == "}") {
            out = out c
            if (c == ";" || c == "|" || c == "&" || c == "(" || c == ")" || c == "{") cmd_pos = 1
            else cmd_pos = 0
            in_msg = 0
            i++
            continue
        }
        if (c == ">" || c == "<" || (c ~ /[0-9]/ && substr(s, i) ~ /^[0-9]+[><]/)) {
            j = i
            while (j <= n && substr(s, j, 1) ~ /[0-9]/) j++
            while (j <= n && substr(s, j, 1) ~ /[><&-]/) j++
            if (j - i >= 2 && (substr(s, j - 2, 2) == ">&" || substr(s, j - 2, 2) == "<&")) {
                while (j <= n && substr(s, j, 1) ~ /[0-9]/) j++
            }
            out = out substr(s, i, j - i)
            if (substr(s, j - 1, 1) ~ /[><]/) {
                while (j <= n && substr(s, j, 1) ~ /[ \t]/) { out = out substr(s, j, 1); j++ }
                while (j <= n) {
                    c = substr(s, j, 1)
                    if (c ~ /[ \t;|&(){}<>]/) break
                    if (c == "\\") { out = out substr(s, j, 2); j += 2; continue }
                    if (c == "$" && substr(s, j + 1, 1) == "'") {
                        out = out "$'"; j += 2
                        while (j <= n) {
                            nxt = substr(s, j, 1)
                            if (nxt == "\\") { out = out substr(s, j, 2); j += 2; continue }
                            out = out nxt; j++
                            if (nxt == "'") break
                        }
                        continue
                    }
                    if (c == "$" && substr(s, j + 1, 1) == "{") {
                        endp = scan_param_exp(s, j, n)
                        out = out substr(s, j, endp - j + 1)
                        j = endp + 1
                        continue
                    }
                    if (c == "'") {
                        out = out c; j++
                        while (j <= n && substr(s, j, 1) != "'") { out = out substr(s, j, 1); j++ }
                        if (j <= n) { out = out "'"; j++ }
                        continue
                    }
                    if (c == "\"") {
                        out = out c; j++
                        while (j <= n && substr(s, j, 1) != "\"") {
                            if (substr(s, j, 1) == "\\") { out = out substr(s, j, 2); j += 2; continue }
                            out = out substr(s, j, 1); j++
                        }
                        if (j <= n) { out = out "\""; j++ }
                        continue
                    }
                    out = out c; j++
                }
            }
            i = j
            continue
        }
        tok = ""
        keep = ""
        raw = 0
        j = i
        while (j <= n) {
            c = substr(s, j, 1)
            if (c ~ /[ \t;|&(){}<>]/) break
            if (c == "\\") {
                tok = tok substr(s, j, 2)
                j += 2
                continue
            }
            if (c == "$" && substr(s, j + 1, 1) == "'") {
                tok = tok "$'"
                j += 2
                nxt = ""
                while (j <= n) {
                    nxt = substr(s, j, 1)
                    if (nxt == "\\") {
                        tok = tok substr(s, j, 2)
                        j += 2
                        continue
                    }
                    tok = tok nxt
                    j++
                    if (nxt == "'") break
                }
                if (nxt != "'") raw = 1
                continue
            }
            if (c == "$" && substr(s, j + 1, 1) == "{") {
                scan_open = 0
                endp = scan_param_exp(s, j, n)
                if (scan_open) raw = 1
                tok = tok substr(s, j, endp - j + 1)
                keep = keep extract_param_subs(s, j, endp, drop_c)
                j = endp + 1
                continue
            }
            if (c == "'") {
                tok = tok c
                j++
                while (j <= n && substr(s, j, 1) != "'") {
                    tok = tok substr(s, j, 1)
                    j++
                }
                if (j <= n) { tok = tok "'"; j++ }
                else raw = 1
                continue
            }
            if (c == "\"") {
                tok = tok c
                j++
                while (j <= n && substr(s, j, 1) != "\"") {
                    nxt = substr(s, j, 1)
                    if (nxt == "\\") {
                        tok = tok substr(s, j, 2)
                        j += 2
                        continue
                    }
                    if (nxt == "$" && substr(s, j + 1, 1) == "(") {
                        scan_open = 0
                        endp = scan_cmdsub(s, j, n)
                        if (scan_open) raw = 1
                        inner = (substr(s, endp, 1) == ")") ? substr(s, j + 2, endp - j - 2) : substr(s, j + 2, endp - j - 1)
                        cleaned = "$(" strip_prim_messages(inner, drop_c) (substr(s, endp, 1) == ")" ? ")" : "")
                        tok = tok cleaned
                        keep = keep " " cleaned
                        j = endp + 1
                        continue
                    }
                    if (nxt == "`") {
                        scan_open = 0
                        endp = scan_backtick(s, j, n)
                        if (scan_open) raw = 1
                        inner = (substr(s, endp, 1) == "`") ? substr(s, j + 1, endp - j - 1) : substr(s, j + 1, endp - j)
                        cleaned = "`" strip_prim_messages(unescape_backtick(inner), drop_c) (substr(s, endp, 1) == "`" ? "`" : "")
                        tok = tok cleaned
                        keep = keep " " cleaned
                        j = endp + 1
                        continue
                    }
                    tok = tok nxt
                    j++
                }
                if (j <= n) { tok = tok "\""; j++ }
                else raw = 1
                continue
            }
            if (c == "$" && substr(s, j + 1, 1) == "(") {
                scan_open = 0
                endp = scan_cmdsub(s, j, n)
                if (scan_open) raw = 1
                inner = (substr(s, endp, 1) == ")") ? substr(s, j + 2, endp - j - 2) : substr(s, j + 2, endp - j - 1)
                cleaned = "$(" strip_prim_messages(inner, drop_c) (substr(s, endp, 1) == ")" ? ")" : "")
                tok = tok cleaned
                keep = keep " " cleaned
                j = endp + 1
                continue
            }
            if (c == "`") {
                scan_open = 0
                endp = scan_backtick(s, j, n)
                if (scan_open) raw = 1
                inner = (substr(s, endp, 1) == "`") ? substr(s, j + 1, endp - j - 1) : substr(s, j + 1, endp - j)
                cleaned = "`" strip_prim_messages(unescape_backtick(inner), drop_c) (substr(s, endp, 1) == "`" ? "`" : "")
                tok = tok cleaned
                keep = keep " " cleaned
                j = endp + 1
                continue
            }
            tok = tok c
            j++
        }
        if (in_msg) {
            out = out (raw ? substr(s, i, j - i) : (keep != "" ? keep : " "))
            i = j
            continue
        }
        i = j
        if (cmd_pos) {
            if (tok == "echo" || tok == "printf") {
                in_msg = 1
                cmd_pos = 0
                out = out " "
            } else if (tok == "if" || tok == "then" || tok == "elif" || tok == "else" || tok == "while" || tok == "until" || tok == "do" || tok == "!" || tok ~ /^[A-Za-z_][A-Za-z0-9_]*=/) {
                out = out tok
                cmd_pos = 1
            } else {
                out = out tok
                cmd_pos = 0
            }
        } else {
            out = out tok
        }
    }
    return out
}

function has_unescaped_bs_b(s,   n, i, bs, c) {
    n = length(s)
    bs = 0
    for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (c == "\\") bs++
        else {
            if (c == "b" && (bs % 2) == 1) return 1
            bs = 0
        }
    }
    return 0
}

function unquote_shell_word(s,   n, i, out, c, q, nxt) {
    n = length(s)
    out = ""
    q = ""
    i = 1
    while (i <= n) {
        c = substr(s, i, 1)
        if (q == "'") {
            if (c == "'") q = ""
            else out = out c
            i++
        } else if (q == "$'") {
            if (c == "\\") {
                nxt = substr(s, i + 1, 1)
                if (nxt == "\\") out = out "\\"
                else if (nxt == "'") out = out "'"
                else if (nxt == "b") out = out "\b"
                else out = out "\\" nxt
                i += 2
            } else if (c == "'") {
                q = ""
                i++
            } else {
                out = out c
                i++
            }
        } else if (q == "\"") {
            if (c == "\\") {
                nxt = substr(s, i + 1, 1)
                if (nxt == "\\" || nxt == "\"" || nxt == "$" || nxt == "`") out = out nxt
                else out = out "\\" nxt
                i += 2
            } else if (c == "\"") {
                q = ""
                i++
            } else {
                out = out c
                i++
            }
        } else {
            if (c == "\\") {
                out = out substr(s, i + 1, 1)
                i += 2
            } else if (c == "$" && substr(s, i + 1, 1) == "'") {
                q = "$'"
                i += 2
            } else if (c == "'" || c == "\"") {
                q = c
                i++
            } else {
                out = out c
                i++
            }
        }
    }
    return out
}

function has_param_default_path(tok, pat,   n, i, c, q, endp, expr) {
    n = length(tok)
    q = ""
    i = 1
    while (i <= n) {
        c = substr(tok, i, 1)
        if (q == "'") {
            if (c == "'") q = ""
            i++
        } else if (q == "$'") {
            if (c == "\\") { i += 2; continue }
            if (c == "'") q = ""
            i++
        } else if (q == "\"") {
            if (c == "\\") { i += 2; continue }
            if (c == "$" && substr(tok, i + 1, 1) == "{") {
                endp = scan_param_exp(tok, i, n)
                expr = substr(tok, i, endp - i + 1)
                if (expr ~ pat) return 1
                if (endp - i > 2 && has_param_default_path(substr(tok, i + 2, endp - i - 2), pat)) return 1
                i = endp + 1
                continue
            }
            if (c == "\"") q = ""
            i++
        } else {
            if (c == "\\") { i += 2; continue }
            if (c == "$" && substr(tok, i + 1, 1) == "'") { q = "$'"; i += 2; continue }
            if (c == "'" || c == "\"") { q = c; i++; continue }
            if (c == "$" && substr(tok, i + 1, 1) == "{") {
                endp = scan_param_exp(tok, i, n)
                expr = substr(tok, i, endp - i + 1)
                if (expr ~ pat) return 1
                if (endp - i > 2 && has_param_default_path(substr(tok, i + 2, endp - i - 2), pat)) return 1
                i = endp + 1
                continue
            }
            i++
        }
    }
    return 0
}

function is_hardcoded_bash_token(tok, u) {
    if (u == "/usr/bin/bash" || u ~ /^\/usr\/bin\/bash[[:space:]]/) return 1
    if (u ~ /^[A-Za-z_][A-Za-z0-9_]*=\/usr\/bin\/bash([[:space:]]|$)/) return 1
    if (u ~ /^--[A-Za-z0-9_-]+=\/usr\/bin\/bash([[:space:]]|$)/) return 1
    return has_param_default_path(tok, "^\\$\\{[A-Za-z_][A-Za-z0-9_]*:?[-=+?]((\"/usr/bin/bash\"|\047/usr/bin/bash\047|/usr/bin/bash)([[:space:]}]|$)|\"/usr/bin/bash[[:space:]]|\047/usr/bin/bash[[:space:]])")
}

function is_bash_var_lhs(lhs,   l) {
    l = tolower(lhs)
    return (l ~ /(bash|shell|cmd|interp|execstart|^sh$|^sh_)/)
}

function is_tracked_bash_var_cmd(tok, u, st,   v) {
    if (tok ~ /^\047/) return 0
    if (u !~ /^\$\{?[A-Za-z_][A-Za-z0-9_]*\}?$/) return 0
    v = u
    sub(/^\$\{?/, "", v)
    sub(/\}$/, "", v)
    if (("lv_" v) in st) return st["lv_" v]
    return (v in bash_var)
}

function commit_bash_assigns(st, depth,   p, nm, val) {
    for (p = 1; p <= st["pa_n"]; p++) {
        nm = st["pa_k_" p]; val = st["pa_v_" p]
        if (depth == 0 && st["sub_d"] == 0) {
            if (val) { bash_var[nm] = 1; has_bash_var = 1 }
            else delete bash_var[nm]
        } else {
            st["lv_" nm] = val
        }
    }
    st["pa_n"] = 0
}

function is_hardcoded_bash_rhs(tok, rhs) {
    if (rhs == "/usr/bin/bash" || rhs ~ /^\/usr\/bin\/bash[[:space:]]/) return 1
    return has_param_default_path(tok, "^\\$\\{[A-Za-z_][A-Za-z0-9_]*:?[-=+?]((\"/usr/bin/bash\"|\047/usr/bin/bash\047|/usr/bin/bash)([[:space:]}]|$)|\"/usr/bin/bash[[:space:]]|\047/usr/bin/bash[[:space:]])")
}

function is_proc_token(tok, u) {
    if (u ~ /^\/proc\//) return 1
    if (u ~ /^[A-Za-z_][A-Za-z0-9_]*=\/proc\//) return 1
    if (u ~ /^--[A-Za-z0-9_-]+=\/proc\//) return 1
    if (u ~ /^[A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*:\/proc\//) return 1
    return has_param_default_path(tok, "^\\$\\{[A-Za-z_][A-Za-z0-9_]*:?[-=+?][\"\047]?/proc/")
}

function strip_unquoted_comment(s,   n, i, c, q, ws) {
    n = length(s)
    q = ""
    ws = 1
    i = 1
    while (i <= n) {
        c = substr(s, i, 1)
        if (q == "'") {
            if (c == "'") q = ""
            ws = 0
            i++
        } else if (q == "$'") {
            if (c == "\\") { ws = 0; i += 2; continue }
            if (c == "'") q = ""
            ws = 0
            i++
        } else if (q == "\"") {
            if (c == "\\") { ws = 0; i += 2; continue }
            if (c == "\"") q = ""
            ws = 0
            i++
        } else {
            if (c == "\\") { ws = 0; i += 2; continue }
            if (c == "$" && substr(s, i + 1, 1) == "'") { q = "$'"; ws = 0; i += 2; continue }
            if (c == "'" || c == "\"") { q = c; ws = 0; i++; continue }
            if (c == "#" && ws) return substr(s, 1, i - 1)
            ws = (c ~ /[[:space:];&|()]/)
            i++
        }
    }
    return s
}

function has_trailing_bs(s,   n, i, bs) {
    n = length(s)
    bs = 0
    for (i = n; i >= 1 && substr(s, i, 1) == "\\"; i--) bs++
    return (bs % 2) == 1
}

function collect_substitution_heredocs(s, start, endp,   inner, saved_tail, index_in_queue) {
    if (substr(s, start + 2, 1) == "(") return
    inner = substr(s, start + 2, endp - start - 1 - (substr(s, endp, 1) == ")"))
    if (!index(inner, "<<")) return
    saved_tail = hd_tail
    collect_heredocs(inner)
    for (index_in_queue = saved_tail + 1; index_in_queue <= hd_tail; index_in_queue++) {
        if (!hd_skip_q[index_in_queue]) {
            hd_tail = saved_tail
            return
        }
    }
}

function collect_heredocs(s,   n, i, c, j, op_start, rop, rtok, rtgt, ru, endp, nxt, ws, ad, cur_cmd, has_file_redir, cmd_hd_start, idx, tok, u, base, cmd_pos, is_display_cat, is_fd_dup, is_doc_tgt) {
    n = length(s)
    i = 1
    ws = 1
    cmd_pos = 1
    cur_cmd = ""
    has_file_redir = 0
    cmd_hd_start = hd_tail + 1
    while (i <= n) {
        c = substr(s, i, 1)
        if (c == " " || c == "\t") { ws = 1; i++; continue }
        if (c == "#" && ws) break
        if (c == "(" && substr(s, i + 1, 1) == "(") {
            ad = 2; i += 2
            while (i <= n && ad > 0) {
                if (substr(s, i, 1) == "(") ad++
                else if (substr(s, i, 1) == ")") ad--
                i++
            }
            ws = 1
            continue
        }
        if (c == "&" && substr(s, i + 1, 1) == ">") {
            j = i + 2
            if (substr(s, j, 1) == ">") j++
            while (j <= n && substr(s, j, 1) ~ /[ \t]/) j++
            rtgt = ""
            while (j <= n) {
                c = substr(s, j, 1)
                if (c ~ /[ \t;|&(){}<>]/) break
                if (c == "\\") { rtgt = rtgt substr(s, j, 2); j += 2; continue }
                if (c == "'") { rtgt = rtgt c; j++; while (j <= n && substr(s, j, 1) != "'") { rtgt = rtgt substr(s, j, 1); j++ }; if (j <= n) { rtgt = rtgt "'"; j++ }; continue }
                if (c == "\"") { rtgt = rtgt c; j++; while (j <= n && substr(s, j, 1) != "\"") { if (substr(s, j, 1) == "\\") { rtgt = rtgt substr(s, j, 2); j += 2; continue }; rtgt = rtgt substr(s, j, 1); j++ }; if (j <= n) { rtgt = rtgt "\""; j++ }; continue }
                rtgt = rtgt c; j++
            }
            ru = unquote_shell_word(rtgt)
            is_doc_tgt = (rtgt !~ /[$`]/ && ru ~ /\.(txt|md|rst|json|ya?ml|toml|csv|tsv|log|html?|xml)$/)
            if (!is_doc_tgt) {
                has_file_redir = 1
                for (idx = cmd_hd_start; idx <= hd_tail; idx++) hd_skip_q[idx] = 0
            }
            ws = 1; i = j; continue
        }
        if (c == ";" || c == "|" || c == "&" || c == "(" || c == ")" || c == "{" || c == "}") {
            if (c == "|" && substr(s, i + 1, 1) != "|") {
                for (idx = cmd_hd_start; idx <= hd_tail; idx++) hd_skip_q[idx] = 0
            }
            if (c == ";" || c == "|" || c == "&" || c == "(" || c == ")" || c == "{") {
                cmd_pos = 1; cur_cmd = ""; has_file_redir = 0; cmd_hd_start = hd_tail + 1
            } else cmd_pos = 0
            ws = 1; i++; continue
        }
        if (c == "\\") { ws = 0; i += 2; continue }
        if (c == ">" || (c ~ /[0-9]/ && substr(s, i) ~ /^[0-9]+>/)) {
            j = i
            while (j <= n && substr(s, j, 1) ~ /[0-9]/) j++
            is_fd_dup = (substr(s, j, 2) == ">&")
            if (substr(s, j, 2) == ">>" || substr(s, j, 2) == ">|" || substr(s, j, 2) == ">&") j += 2
            else j++
            while (j <= n && substr(s, j, 1) ~ /[ \t]/) j++
            rtgt = ""
            while (j <= n) {
                c = substr(s, j, 1)
                if (c ~ /[ \t;|&(){}<>]/) break
                if (c == "\\") { rtgt = rtgt substr(s, j, 2); j += 2; continue }
                if (c == "'") { rtgt = rtgt c; j++; while (j <= n && substr(s, j, 1) != "'") { rtgt = rtgt substr(s, j, 1); j++ }; if (j <= n) { rtgt = rtgt "'"; j++ }; continue }
                if (c == "\"") { rtgt = rtgt c; j++; while (j <= n && substr(s, j, 1) != "\"") { if (substr(s, j, 1) == "\\") { rtgt = rtgt substr(s, j, 2); j += 2; continue }; rtgt = rtgt substr(s, j, 1); j++ }; if (j <= n) { rtgt = rtgt "\""; j++ }; continue }
                rtgt = rtgt c; j++
            }
            ru = unquote_shell_word(rtgt)
            if (!(is_fd_dup && (ru == "-" || ru ~ /^[0-9]+-?$/))) {
                is_doc_tgt = (rtgt !~ /[$`]/ && ru ~ /\.(txt|md|rst|json|ya?ml|toml|csv|tsv|log|html?|xml)$/)
                if (!is_doc_tgt) {
                    has_file_redir = 1
                    for (idx = cmd_hd_start; idx <= hd_tail; idx++) hd_skip_q[idx] = 0
                }
            }
            ws = 1; i = j; continue
        }
        if (c == "<" && substr(s, i + 1, 1) != "<") {
            j = i + 1
            if (substr(s, j, 1) == "&" || substr(s, j, 1) == ">") j++
            while (j <= n && substr(s, j, 1) ~ /[ \t]/) j++
            while (j <= n && substr(s, j, 1) !~ /[ \t;|&(){}<>]/) j++
            ws = 1; i = j; continue
        }
        if (c == "<" && substr(s, i + 1, 1) == "<") {
            op_start = i
            if (substr(s, i, 3) == "<<<") { ws = 1; i += 3; continue }
            if (substr(s, i, 3) == "<<-") j = i + 3
            else j = i + 2
            rop = substr(s, op_start, j - op_start)
            while (j <= n && substr(s, j, 1) ~ /[ \t]/) j++
            rtok = ""
            while (j <= n) {
                c = substr(s, j, 1)
                if (c ~ /[ \t;|&(){}<>]/ || (c == "#" && rtok == "")) break
                if (c == "\\") { rtok = rtok substr(s, j, 2); j += 2; continue }
                if (c == "$" && substr(s, j + 1, 1) == "'") {
                    rtok = rtok "$'"
                    j += 2
                    while (j <= n) {
                        nxt = substr(s, j, 1)
                        if (nxt == "\\") { rtok = rtok substr(s, j, 2); j += 2; continue }
                        rtok = rtok nxt
                        j++
                        if (nxt == "'") break
                    }
                    continue
                }
                if (c == "$" && substr(s, j + 1, 1) == "{") {
                    endp = scan_param_exp(s, j, n)
                    rtok = rtok substr(s, j, endp - j + 1)
                    j = endp + 1
                    continue
                }
                if (c == "'") {
                    rtok = rtok c
                    j++
                    while (j <= n && substr(s, j, 1) != "'") { rtok = rtok substr(s, j, 1); j++ }
                    if (j <= n) { rtok = rtok "'"; j++ }
                    continue
                }
                if (c == "\"") {
                    rtok = rtok c
                    j++
                    while (j <= n && substr(s, j, 1) != "\"") {
                        if (substr(s, j, 1) == "\\") { rtok = rtok substr(s, j, 2); j += 2; continue }
                        rtok = rtok substr(s, j, 1)
                        j++
                    }
                    if (j <= n) { rtok = rtok "\""; j++ }
                    continue
                }
                if (c == "$" && substr(s, j + 1, 1) == "(") {
                    endp = scan_cmdsub(s, j, n)
                    rtok = rtok substr(s, j, endp - j + 1)
                    j = endp + 1
                    continue
                }
                if (c == "`") {
                    endp = scan_backtick(s, j, n)
                    rtok = rtok substr(s, j, endp - j + 1)
                    j = endp + 1
                    continue
                }
                rtok = rtok c
                j++
            }
            if (rtok != "") {
                hd_tail++
                hd_q[hd_tail] = unquote_shell_word(rtok)
                hd_strip_q[hd_tail] = (rop == "<<-")
                hd_quoted_q[hd_tail] = (rtok ~ /[\047"\\]/)
                is_display_cat = (cur_cmd == "cat" && !has_file_redir && hd_quoted_q[hd_tail])
                hd_skip_q[hd_tail] = is_display_cat
            }
            ws = 1
            i = j
            continue
        }
        tok = ""
        j = i
        while (j <= n) {
            c = substr(s, j, 1)
            if (c ~ /[ \t;|&(){}<>]/) break
            if (c == "\\") { tok = tok substr(s, j, 2); j += 2; continue }
            if (c == "$" && substr(s, j + 1, 1) == "'") {
                tok = tok "$'"; j += 2
                while (j <= n) {
                    nxt = substr(s, j, 1)
                    if (nxt == "\\") { tok = tok substr(s, j, 2); j += 2; continue }
                    tok = tok nxt; j++
                    if (nxt == "'") break
                }
                continue
            }
            if (c == "'") {
                tok = tok c; j++
                while (j <= n && substr(s, j, 1) != "'") { tok = tok substr(s, j, 1); j++ }
                if (j <= n) { tok = tok "'"; j++ }
                continue
            }
            if (c == "\"") {
                tok = tok c; j++
                while (j <= n && substr(s, j, 1) != "\"") {
                    nxt = substr(s, j, 1)
                    if (nxt == "\\") { tok = tok substr(s, j, 2); j += 2; continue }
                    if (nxt == "$" && substr(s, j + 1, 1) == "(") {
                        endp = scan_cmdsub(s, j, n)
                        if (cmd_pos && tok ~ /^[A-Za-z_][A-Za-z0-9_]*="$/) collect_substitution_heredocs(s, j, endp)
                        tok = tok substr(s, j, endp - j + 1)
                        j = endp + 1
                        continue
                    }
                    if (nxt == "`") { endp = scan_backtick(s, j, n); tok = tok substr(s, j, endp - j + 1); j = endp + 1; continue }
                    tok = tok nxt; j++
                }
                if (j <= n) { tok = tok "\""; j++ }
                continue
            }
            if (c == "$" && substr(s, j + 1, 1) == "(") {
                endp = scan_cmdsub(s, j, n)
                if (cmd_pos && tok ~ /^[A-Za-z_][A-Za-z0-9_]*=$/) collect_substitution_heredocs(s, j, endp)
                tok = tok substr(s, j, endp - j + 1)
                j = endp + 1
                continue
            }
            if (c == "$" && substr(s, j + 1, 1) == "{") { endp = scan_param_exp(s, j, n); tok = tok substr(s, j, endp - j + 1); j = endp + 1; continue }
            if (c == "`") { endp = scan_backtick(s, j, n); tok = tok substr(s, j, endp - j + 1); j = endp + 1; continue }
            tok = tok c; j++
        }
        if (cmd_pos && tok != "") {
            u = unquote_shell_word(tok)
            base = u; sub(/^.*\//, "", base)
            if (u ~ /^[A-Za-z_][A-Za-z0-9_]*=/ || base == "if" || base == "then" || base == "elif" || base == "else" || base == "while" || base == "until" || base == "do" || base == "!" || base == "command") {
                cmd_pos = 1
            } else {
                cur_cmd = base
                cmd_pos = 0
            }
        }
        ws = 0
        i = j
    }
}

function scan_multiline_quote(s,   n, i, c, j, tok, cmd_pos, in_msg, in_decl, is_str_ctx, ws, nxt, endp, k_cs) {
    n = length(s)
    i = 1
    ws = 1
    cmd_pos = 1
    in_msg = 0
    in_decl = 0
    while (i <= n) {
        c = substr(s, i, 1)
        if (c == " " || c == "\t") { ws = 1; i++; continue }
        if (c == "#" && ws) break
        if (c == ";" || c == "|" || c == "&" || c == "(" || c == ")" || c == "{" || c == "}") {
            if (c == ";" || c == "|" || c == "&" || c == "(" || c == ")" || c == "{") cmd_pos = 1
            else cmd_pos = 0
            in_msg = 0; in_decl = 0; ws = 1; i++; continue
        }
        if (c == ">" || c == "<" || (c ~ /[0-9]/ && substr(s, i) ~ /^[0-9]+[><]/)) {
            j = i
            while (j <= n && substr(s, j, 1) ~ /[0-9]/) j++
            if (substr(s, j, 3) == "<<<" || substr(s, j, 3) == "<<-") j += 3
            else if (substr(s, j, 2) ~ /^(<<|>>|<&|>&|<>|>\|)$/) j += 2
            else j++
            while (j <= n && substr(s, j, 1) ~ /[ \t]/) j++
            while (j <= n) {
                c = substr(s, j, 1)
                if (c ~ /[ \t;|&(){}<>]/) break
                if (c == "\\") { j += 2; continue }
                if (c == "$" && substr(s, j + 1, 1) == "'") {
                    j += 2
                    while (j <= n) { nxt = substr(s, j, 1); if (nxt == "\\") { j += 2; continue }; j++; if (nxt == "'") break }
                    continue
                }
                if (c == "'") { j++; while (j <= n && substr(s, j, 1) != "'") j++; if (j <= n) j++; continue }
                if (c == "\"") {
                    j++
                    while (j <= n && substr(s, j, 1) != "\"") {
                        nxt = substr(s, j, 1)
                        if (nxt == "\\") { j += 2; continue }
                        if (nxt == "$" && substr(s, j + 1, 1) == "(") { j = scan_cmdsub(s, j, n) + 1; continue }
                        if (nxt == "`") { j = scan_backtick(s, j, n) + 1; continue }
                        j++
                    }
                    if (j <= n) j++
                    continue
                }
                if (c == "$" && substr(s, j + 1, 1) == "(") { j = scan_cmdsub(s, j, n) + 1; continue }
                if (c == "$" && substr(s, j + 1, 1) == "{") { j = scan_param_exp(s, j, n) + 1; continue }
                if (c == "`") { j = scan_backtick(s, j, n) + 1; continue }
                j++
            }
            ws = 1; i = (j > i ? j : i + 1); continue
        }
        tok = ""
        j = i
        while (j <= n) {
            c = substr(s, j, 1)
            if (c ~ /[ \t;|&(){}<>]/) break
            if (c == "\\") { tok = tok substr(s, j, 2); j += 2; continue }
            if (c == "$" && substr(s, j + 1, 1) == "'") {
                is_str_ctx = (in_msg || ((cmd_pos || in_decl) && tok ~ /^[A-Za-z_][A-Za-z0-9_]*=$/))
                j += 2
                nxt = ""
                while (j <= n) {
                    nxt = substr(s, j, 1)
                    if (nxt == "\\") { j += 2; continue }
                    j++
                    if (nxt == "'") break
                }
                if (nxt != "'") { ml_q = "$'"; ml_skip = is_str_ctx; ml_in_cs = 0; ml_cs_q = ""; ml_resume_skip = 0; return }
                continue
            }
            if (c == "'") {
                is_str_ctx = (in_msg || ((cmd_pos || in_decl) && tok ~ /^[A-Za-z_][A-Za-z0-9_]*=$/))
                j++
                while (j <= n && substr(s, j, 1) != "'") j++
                if (j > n) { ml_q = "'"; ml_skip = is_str_ctx; ml_in_cs = 0; ml_cs_q = ""; ml_resume_skip = 0; return }
                j++; continue
            }
            if (c == "\"") {
                is_str_ctx = (in_msg || ((cmd_pos || in_decl) && tok ~ /^[A-Za-z_][A-Za-z0-9_]*=$/))
                j++
                while (j <= n && substr(s, j, 1) != "\"") {
                    nxt = substr(s, j, 1)
                    if (nxt == "\\") { j += 2; continue }
                    if (nxt == "$" && substr(s, j + 1, 1) == "(") {
                        scan_open = 0
                        scan_open_q = ""
                        scan_open_depth = 1
                        scan_open_case_d = 0
                        endp = scan_cmdsub(s, j, n)
                        if (scan_open) {
                            ml_q = "\""; ml_skip = 0; ml_in_cs = 1; ml_in_bq = 0
                            ml_cs_q = scan_open_q; ml_cs_depth = scan_open_depth; ml_cs_case_d = scan_open_case_d
                            for (k_cs = 1; k_cs <= scan_open_case_d; k_cs++) { ml_cs_base_d[k_cs] = scan_open_base_d[k_cs]; ml_cs_in_pat[k_cs] = scan_open_in_pat[k_cs] }
                            ml_resume_skip = is_str_ctx; return
                        }
                        j = endp + 1; continue
                    }
                    if (nxt == "`") {
                        scan_open = 0
                        endp = scan_backtick(s, j, n)
                        if (scan_open) { ml_q = "\""; ml_skip = 0; ml_in_cs = 0; ml_in_bq = 1; ml_cs_q = ""; ml_cs_depth = 0; ml_resume_skip = is_str_ctx; return }
                        j = endp + 1; continue
                    }
                    j++
                }
                if (j > n) { ml_q = "\""; ml_skip = is_str_ctx; ml_in_cs = 0; ml_cs_q = ""; ml_resume_skip = 0; return }
                j++; continue
            }
            if (c == "$" && substr(s, j + 1, 1) == "(") {
                scan_open = 0; scan_open_q = ""
                endp = scan_cmdsub(s, j, n)
                if (scan_open) { if (scan_open_q != "") { ml_q = scan_open_q; ml_skip = 0; ml_in_cs = 0; ml_resume_skip = 0 }; return }
                j = endp + 1; continue
            }
            if (c == "$" && substr(s, j + 1, 1) == "{") {
                scan_open = 0; scan_open_q = ""
                endp = scan_param_exp(s, j, n)
                if (scan_open) { if (scan_open_q != "") { ml_q = scan_open_q; ml_skip = 0; ml_in_cs = 0; ml_resume_skip = 0 }; return }
                j = endp + 1; continue
            }
            if (c == "`") { j = scan_backtick(s, j, n) + 1; continue }
            tok = tok c; j++
        }
        ws = 0
        i = (j > i ? j : i + 1)
        if (cmd_pos) {
            if (tok == "echo" || tok == "printf") { in_msg = 1; cmd_pos = 0 }
            else if (tok == "local" || tok == "export" || tok == "readonly" || tok == "declare" || tok == "typeset") { in_decl = 1; cmd_pos = 0 }
            else if (tok == "if" || tok == "then" || tok == "elif" || tok == "else" || tok == "while" || tok == "until" || tok == "do" || tok == "!" || tok ~ /^[A-Za-z_][A-Za-z0-9_]*=/) cmd_pos = 1
            else cmd_pos = 0
        }
    }
    ml_q = ""
    ml_skip = 0
    ml_in_cs = 0
    ml_cs_q = ""
    ml_resume_skip = 0
}

function advance_ml_quote(s,   n, i, c, endp, subs, rem, iq, start_i, ws, pre_code, wstart, word, k_cs, cpos) {
    n = length(s)
    subs = ""
    pre_code = ""
    start_i = 1
    if (ml_in_bq) {
        for (i = 1; i <= n; i++) {
            c = substr(s, i, 1)
            if (c == "\\") { i++; continue }
            if (c == "`") {
                pre_code = substr(s, 1, i - 1)
                ml_in_bq = 0
                ml_skip = ml_resume_skip; ml_resume_skip = 0
                start_i = i + 1
                break
            }
        }
        if (ml_in_bq) return s
    } else if (ml_in_cs) {
        iq = ml_cs_q
        ws = 1
        cpos = 1
        for (i = 1; i <= n; i++) {
            c = substr(s, i, 1)
            if (iq == "\"") {
                if (c == "\\") { i++; continue }
                if (c == "\"") iq = ""
                ws = 0
            } else if (iq == "'") {
                if (c == "'") iq = ""
                ws = 0
            } else {
                if (c == " " || c == "\t") { ws = 1; continue }
                if (c == "#" && ws) break
                if (c == "\\") { ws = 0; cpos = 0; i++; continue }
                if (c == "$" && substr(s, i + 1, 1) == "{") { i = scan_param_exp(s, i, n); ws = 0; cpos = 0; continue }
                if (c == "'" || c == "\"") { iq = c; ws = 0; cpos = 0; continue }
                if (c == ";" && (substr(s, i + 1, 1) == ";" || substr(s, i + 1, 1) == "&")) {
                    if (ml_cs_case_d > 0 && ml_cs_depth == ml_cs_base_d[ml_cs_case_d]) ml_cs_in_pat[ml_cs_case_d] = 1
                    ws = 1; cpos = 1; i++; continue
                }
                if (c == ";" || c == "|" || c == "&" || c == "{") { ws = 1; cpos = 1; continue }
                if (c == "}") { ws = 1; cpos = 0; continue }
                if (c ~ /[A-Za-z_]/ && ws) {
                    wstart = i
                    while (i <= n && substr(s, i, 1) ~ /[A-Za-z0-9_]/) i++
                    word = substr(s, wstart, i - wstart)
                    if (i > n || substr(s, i, 1) ~ /[ \t;|&(){}<>]/) {
                        if (word == "case" && cpos) {
                            ml_cs_case_d++
                            ml_cs_base_d[ml_cs_case_d] = ml_cs_depth
                            ml_cs_in_pat[ml_cs_case_d] = 0
                            cpos = 0
                        } else if (word == "in" && ml_cs_case_d > 0 && ml_cs_depth == ml_cs_base_d[ml_cs_case_d] && !ml_cs_in_pat[ml_cs_case_d]) {
                            ml_cs_in_pat[ml_cs_case_d] = 1
                            cpos = 1
                        } else if (word == "esac" && cpos && ml_cs_case_d > 0 && ml_cs_depth == ml_cs_base_d[ml_cs_case_d]) {
                            ml_cs_case_d--
                            cpos = 0
                        } else if (cpos && (word == "if" || word == "then" || word == "elif" || word == "else" || word == "while" || word == "until" || word == "do" || word == "time")) {
                            cpos = 1
                        } else {
                            cpos = 0
                        }
                    } else {
                        cpos = 0
                    }
                    ws = 0; i--; continue
                }
                if (c == "(") {
                    if (ml_cs_case_d > 0 && ml_cs_depth == ml_cs_base_d[ml_cs_case_d] && ml_cs_in_pat[ml_cs_case_d] && (i == 1 || substr(s, i - 1, 1) != "$")) {
                        ws = 1; continue
                    }
                    ml_cs_depth++; ws = 1; cpos = 1; continue
                }
                if (c == ")") {
                    if (ml_cs_case_d > 0 && ml_cs_depth == ml_cs_base_d[ml_cs_case_d] && ml_cs_in_pat[ml_cs_case_d]) {
                        ml_cs_in_pat[ml_cs_case_d] = 0
                        ws = 1; cpos = 1; continue
                    }
                    ml_cs_depth--
                    if (ml_cs_depth <= 0) {
                        pre_code = substr(s, 1, i - 1)
                        ml_in_cs = 0; ml_cs_q = ""; ml_cs_depth = 0; ml_cs_case_d = 0
                        if (substr(s, i + 1, 1) == "\"") {
                            ml_q = ""; ml_skip = 0; ml_resume_skip = 0
                            rem = substr(s, i + 2)
                            if (rem != "") scan_multiline_quote(rem)
                            return pre_code " " rem
                        }
                        ml_skip = ml_resume_skip; ml_resume_skip = 0
                        start_i = i + 1
                        break
                    }
                    ws = 1; cpos = 0; continue
                }
                if (c == "!" && cpos) cpos = 1
                else cpos = 0
                ws = 0
            }
        }
        if (ml_in_cs) {
            ml_cs_q = iq
            return s
        }
    }
    for (i = start_i; i <= n; i++) {
        c = substr(s, i, 1)
        if (ml_q == "$'") {
            if (c == "\\") { i++; continue }
            if (c == "'") {
                ml_q = ""; ml_skip = 0; ml_resume_skip = 0
                rem = substr(s, i + 1)
                if (rem != "") scan_multiline_quote(rem)
                return pre_code " " rem
            }
        } else if (ml_q == "'") {
            if (c == "'") {
                ml_q = ""; ml_skip = 0; ml_resume_skip = 0
                rem = substr(s, i + 1)
                if (rem != "") scan_multiline_quote(rem)
                return pre_code " " rem
            }
        } else {
            if (c == "\\") { i++; continue }
            if (c == "$" && substr(s, i + 1, 1) == "(") {
                scan_open = 0; scan_open_q = ""; scan_open_depth = 1; scan_open_case_d = 0
                endp = scan_cmdsub(s, i, n)
                subs = subs " " substr(s, i, endp - i + 1)
                if (scan_open) {
                    ml_resume_skip = ml_skip
                    ml_skip = 0; ml_in_cs = 1; ml_in_bq = 0
                    ml_cs_q = scan_open_q; ml_cs_depth = scan_open_depth; ml_cs_case_d = scan_open_case_d
                    for (k_cs = 1; k_cs <= scan_open_case_d; k_cs++) { ml_cs_base_d[k_cs] = scan_open_base_d[k_cs]; ml_cs_in_pat[k_cs] = scan_open_in_pat[k_cs] }
                    return pre_code " " subs
                }
                i = endp
                continue
            }
            if (c == "`") {
                scan_open = 0
                endp = scan_backtick(s, i, n)
                subs = subs " " substr(s, i, endp - i + 1)
                if (scan_open) {
                    ml_resume_skip = ml_skip
                    ml_skip = 0; ml_in_bq = 1
                    return pre_code " " subs
                }
                i = endp
                continue
            }
            if (c == "\"") {
                ml_q = ""; ml_skip = 0; ml_resume_skip = 0
                rem = substr(s, i + 1)
                if (rem != "") scan_multiline_quote(rem)
                return pre_code " " subs " " rem
            }
        }
    }
    return pre_code " " subs
}

function scan_simple_cmd_end(s, start, n,   i, c, q, ws) {
    q = ""
    ws = 1
    for (i = start; i <= n; i++) {
        c = substr(s, i, 1)
        if (q == "'") {
            if (c == "'") q = ""
            ws = 0
        } else if (q == "$'") {
            if (c == "\\") { i++; continue }
            if (c == "'") q = ""
            ws = 0
        } else if (q == "\"") {
            if (c == "\\") { i++; continue }
            if (c == "$" && substr(s, i + 1, 1) == "(") { i = scan_cmdsub(s, i, n); continue }
            if (c == "`") { i = scan_backtick(s, i, n); continue }
            if (c == "\"") q = ""
            ws = 0
        } else {
            if (c == " " || c == "\t") { ws = 1; continue }
            if (c == "#" && ws) return i
            if ((c == ">" || c == "<") && substr(s, i + 1, 1) ~ /[&>|]/) { i++; ws = 1; continue }
            if (c == "&" && substr(s, i + 1, 1) == ">") { i++; if (substr(s, i + 1, 1) == ">") i++; ws = 1; continue }
            if (c == ";" || c == "|" || c == "&" || c == ")" || c == "}") return i
            if (c == "\\") { ws = 0; i++; continue }
            if (c == "$" && substr(s, i + 1, 1) == "'") { q = "$'"; ws = 0; i++; continue }
            if (c == "'" || c == "\"") { q = c; ws = 0; continue }
            if (c == "$" && substr(s, i + 1, 1) == "(") { i = scan_cmdsub(s, i, n); ws = 0; continue }
            if (c == "$" && substr(s, i + 1, 1) == "{") { i = scan_param_exp(s, i, n); ws = 0; continue }
            if (c == "`") { i = scan_backtick(s, i, n); ws = 0; continue }
            ws = 0
        }
    }
    return n + 1
}

function touch_arg_key(tok, u,   n, i, c, q, has_glob) {
    n = length(tok)
    q = ""
    has_glob = 0
    for (i = 1; i <= n; i++) {
        c = substr(tok, i, 1)
        if (q == "'") {
            if (c == "'") q = ""
        } else if (q == "$'") {
            if (c == "\\") { i++; continue }
            if (c == "'") q = ""
        } else if (q == "\"") {
            if (c == "\\") { i++; continue }
            if (c == "$" || c == "`") return "D:" tok
            if (c == "\"") q = ""
        } else {
            if (c == "\\") { i++; continue }
            if (c == "$" && substr(tok, i + 1, 1) == "'") { q = "$'"; i++; continue }
            if (c == "'" || c == "\"") { q = c; continue }
            if (c == "$" || c == "`") return "D:" tok
            if (c == "*" || c == "?" || c == "[" || (i == 1 && c == "~")) has_glob = 1
        }
    }
    if (has_glob) return "G:" tok
    return "L:" u
}

function same_touch_args(a, b,   na, nb, ka, kb, sa, sb, idx) {
    na = split(a, ka, "\034")
    nb = split(b, kb, "\034")
    if (na == 0 || nb == 0) return 0
    for (idx = 1; idx <= na; idx++) sa[ka[idx]] = 1
    for (idx = 1; idx <= nb; idx++) sb[kb[idx]] = 1
    for (idx in sa) if (!(idx in sb)) return 0
    for (idx in sb) if (!(idx in sa)) return 0
    return 1
}

function has_gnu_cmd_construct(s, depth,   n, i, c, j, k, ch, tok, u, base, rhs, rtok, ru, op_start, rop, is_heredoc, endp, inner, nxt, sub_s, is_or, st) {
    if (depth > 4) return 0
    if (s ~ /^[[:space:]]*[0-9]+\|[0-9]+\|/) return 0
    n = length(s)
    i = 1
    st["cmd_pos"] = 1
    st["sed"] = 0; st["sed_ef"] = 0; st["sed_ex"] = 0; st["sed_sc"] = 0; st["sed_od"] = 0; st["sed_ai"] = 0
    st["touch"] = 0; st["touch_od"] = 0; st["td"] = 0; st["tt"] = 0; st["targs"] = ""; st["ptd"] = 0; st["ptargs"] = ""
    st["seq"] = 0; st["seq_od"] = 0
    st["rp"] = 0; st["rp_od"] = 0
    st["for"] = 0; st["for_u"] = 0; st["for_b"] = 0
    st["probe"] = 0; st["skip"] = 0; st["sh_c"] = 0; st["eval"] = 0; st["arg_bash"] = 0
    st["decl"] = 0; st["to"] = 0; st["wrap"] = 0; st["envs"] = 0; st["find"] = 0
    st["ssh"] = 0; st["ssh_cmd"] = ""; st["docker"] = 0; st["dk_ep"] = 0; st["msg"] = 0
    st["sub_d"] = 0; st["pa_n"] = 0
    st["grep"] = 0; st["grep_od"] = 0; st["grep_e"] = 0; st["grep_ep"] = 0; st["grep_pat"] = 0
    while (i <= n) {
        c = substr(s, i, 1)
        if (c == " " || c == "\t") { i++; continue }
        if (c == "#") break
        if (c == ">" || c == "<" || (c == "&" && substr(s, i + 1, 1) == ">") || (c ~ /[0-9]/ && substr(s, i) ~ /^[0-9]+[><]/)) {
            j = i
            while (j <= n && substr(s, j, 1) ~ /[0-9]/) j++
            op_start = j
            if (substr(s, j, 3) == "<<<" || substr(s, j, 3) == "<<-" || substr(s, j, 3) == "&>>") j += 3
            else if (substr(s, j, 2) == "<<" || substr(s, j, 2) == ">>" || substr(s, j, 2) == "<&" || substr(s, j, 2) == ">&" || substr(s, j, 2) == "&>" || substr(s, j, 2) == "<>" || substr(s, j, 2) == ">|") j += 2
            else j++
            rop = substr(s, op_start, j - op_start)
            is_heredoc = (rop == "<<" || rop == "<<-")
            if (rop == ">&" || rop == "<&") {
                if (substr(s, j, 1) == "-") j++
                else while (j <= n && substr(s, j, 1) ~ /[0-9]/) j++
            }
            if (rop != ">&" && rop != "<&") {
                while (j <= n && substr(s, j, 1) ~ /[ \t]/) j++
                rtok = ""
                while (j <= n) {
                    c = substr(s, j, 1)
                    if (c ~ /[ \t;|&(){}<>]/ || (c == "#" && rtok == "")) break
                    if (c == "\\") { rtok = rtok substr(s, j, 2); j += 2; continue }
                    if (c == "$" && substr(s, j + 1, 1) == "'") {
                        rtok = rtok "$'"
                        j += 2
                        while (j <= n) {
                            nxt = substr(s, j, 1)
                            if (nxt == "\\") { rtok = rtok substr(s, j, 2); j += 2; continue }
                            rtok = rtok nxt
                            j++
                            if (nxt == "'") break
                        }
                        continue
                    }
                    if (c == "$" && substr(s, j + 1, 1) == "{") {
                        endp = scan_param_exp(s, j, n)
                        if (!is_heredoc) {
                            sub_s = extract_param_subs(s, j, endp, 1)
                            if (sub_s != "" && has_gnu_cmd_construct(sub_s, depth + 1)) return 1
                        }
                        rtok = rtok substr(s, j, endp - j + 1)
                        j = endp + 1
                        continue
                    }
                    if (c == "'") {
                        rtok = rtok c
                        j++
                        while (j <= n && substr(s, j, 1) != "'") { rtok = rtok substr(s, j, 1); j++ }
                        if (j <= n) { rtok = rtok "'"; j++ }
                        continue
                    }
                    if (c == "\"") {
                        rtok = rtok c
                        j++
                        while (j <= n && substr(s, j, 1) != "\"") {
                            nxt = substr(s, j, 1)
                            if (nxt == "\\") { rtok = rtok substr(s, j, 2); j += 2; continue }
                            if (!is_heredoc && nxt == "$" && substr(s, j + 1, 1) == "{") {
                                endp = scan_param_exp(s, j, n)
                                sub_s = extract_param_subs(s, j, endp, 1)
                                if (sub_s != "" && has_gnu_cmd_construct(sub_s, depth + 1)) return 1
                                rtok = rtok substr(s, j, endp - j + 1)
                                j = endp + 1
                                continue
                            }
                            if (!is_heredoc && nxt == "$" && substr(s, j + 1, 1) == "(") {
                                endp = scan_cmdsub(s, j, n)
                                inner = (substr(s, endp, 1) == ")") ? substr(s, j + 2, endp - j - 2) : substr(s, j + 2, endp - j - 1)
                                if (has_gnu_cmd_construct(inner, depth + 1)) return 1
                                rtok = rtok substr(s, j, endp - j + 1)
                                j = endp + 1
                                continue
                            }
                            if (!is_heredoc && nxt == "`") {
                                endp = scan_backtick(s, j, n)
                                inner = (substr(s, endp, 1) == "`") ? substr(s, j + 1, endp - j - 1) : substr(s, j + 1, endp - j)
                                if (has_gnu_cmd_construct(unescape_backtick(inner), depth + 1)) return 1
                                rtok = rtok substr(s, j, endp - j + 1)
                                j = endp + 1
                                continue
                            }
                            rtok = rtok nxt
                            j++
                        }
                        if (j <= n) { rtok = rtok "\""; j++ }
                        continue
                    }
                    if (c == "$" && substr(s, j + 1, 1) == "(") {
                        endp = scan_cmdsub(s, j, n)
                        if (!is_heredoc) {
                            inner = (substr(s, endp, 1) == ")") ? substr(s, j + 2, endp - j - 2) : substr(s, j + 2, endp - j - 1)
                            if (has_gnu_cmd_construct(inner, depth + 1)) return 1
                        }
                        rtok = rtok substr(s, j, endp - j + 1)
                        j = endp + 1
                        continue
                    }
                    if (c == "`") {
                        endp = scan_backtick(s, j, n)
                        if (!is_heredoc) {
                            inner = (substr(s, endp, 1) == "`") ? substr(s, j + 1, endp - j - 1) : substr(s, j + 1, endp - j)
                            if (has_gnu_cmd_construct(unescape_backtick(inner), depth + 1)) return 1
                        }
                        rtok = rtok substr(s, j, endp - j + 1)
                        j = endp + 1
                        continue
                    }
                    rtok = rtok c
                    j++
                }
                if (!is_heredoc && rtok != "") {
                    ru = unquote_shell_word(rtok)
                    if (is_proc_token(rtok, ru)) return 1
                }
            }
            i = j
            continue
        }
        if (st["wrap"] == 2 && st["skip"] && substr(s, i, 2) == "{}") {
            st["skip"] = 0
            i += 2
            continue
        }
        if (c == ";" || c == "|" || c == "&" || c == "(" || c == ")" || c == "{" || c == "}") {
            if (st["cmd_pos"] && st["pa_n"] > 0) commit_bash_assigns(st, depth)
            else st["pa_n"] = 0
            if (st["for_u"] && !st["for_b"]) return 1
            if (st["ssh"] == 3 && st["ssh_cmd"] != "" && has_gnu_cmd_construct(strip_prim_messages(st["ssh_cmd"], 1), depth + 1)) return 1
            is_or = (c == "|" && substr(s, i + 1, 1) == "|")
            if (is_or) {
                if (st["ptd"] && !(st["tt"] && same_touch_args(st["targs"], st["ptargs"]))) return 1
                if (st["ptd"] && st["tt"] && same_touch_args(st["targs"], st["ptargs"])) { st["ptd"] = 0; st["ptargs"] = "" }
                if (st["td"]) { st["ptd"] = 1; st["ptargs"] = st["targs"] }
                i += 2
            } else if (c == "&" && substr(s, i + 1, 1) == "&") {
                if (st["ptd"] && st["tt"] && same_touch_args(st["targs"], st["ptargs"])) { st["ptd"] = 0; st["ptargs"] = "" }
                else if (st["ptd"] || st["td"]) return 1
                i += 2
            } else if (c == "{" || c == "(") {
                if (st["td"]) return 1
                if (c == "(") st["sub_d"]++
                i++
            } else {
                if (st["ptd"] && st["tt"] && same_touch_args(st["targs"], st["ptargs"])) { st["ptd"] = 0; st["ptargs"] = "" }
                else if (st["ptd"] || st["td"]) return 1
                if (c == ")" && st["sub_d"] > 0) {
                    st["sub_d"]--
                    if (st["sub_d"] == 0) {
                        for (k in st) if (substr(k, 1, 3) == "lv_") delete st[k]
                    }
                }
                i++
            }
            if (c == ";" || c == "|" || c == "&" || c == "(" || c == ")" || c == "{") st["cmd_pos"] = 1
            else st["cmd_pos"] = 0
            st["sed"] = 0; st["sed_ef"] = 0; st["sed_ex"] = 0; st["sed_sc"] = 0; st["sed_od"] = 0; st["sed_ai"] = 0
            st["touch"] = 0; st["touch_od"] = 0; st["td"] = 0; st["tt"] = 0; st["targs"] = ""
            st["seq"] = 0; st["seq_od"] = 0
            st["rp"] = 0; st["rp_od"] = 0
            st["for"] = 0; st["for_u"] = 0; st["for_b"] = 0
            st["probe"] = 0; st["skip"] = 0; st["sh_c"] = 0; st["eval"] = 0; st["arg_bash"] = 0
            st["decl"] = 0; st["to"] = 0; st["wrap"] = 0; st["envs"] = 0; st["find"] = 0
            st["ssh"] = 0; st["ssh_cmd"] = ""; st["docker"] = 0; st["dk_ep"] = 0; st["msg"] = 0
            st["grep"] = 0; st["grep_od"] = 0; st["grep_e"] = 0; st["grep_ep"] = 0; st["grep_pat"] = 0
            continue
        }
        tok = ""
        j = i
        while (j <= n) {
            c = substr(s, j, 1)
            if (st["wrap"] == 2 && tok ~ /^-[0rxtpo]*I$/ && substr(s, j, 2) == "{}") {
                tok = tok "{}"
                j += 2
                continue
            }
            if (c ~ /[ \t;|&(){}<>]/) break
            if (c == "\\") { tok = tok substr(s, j, 2); j += 2; continue }
            if (c == "$" && substr(s, j + 1, 1) == "'") {
                tok = tok "$'"
                j += 2
                while (j <= n) {
                    nxt = substr(s, j, 1)
                    if (nxt == "\\") { tok = tok substr(s, j, 2); j += 2; continue }
                    tok = tok nxt
                    j++
                    if (nxt == "'") break
                }
                continue
            }
            if (c == "$" && substr(s, j + 1, 1) == "{") {
                endp = scan_param_exp(s, j, n)
                sub_s = extract_param_subs(s, j, endp, 1)
                if (sub_s != "" && has_gnu_cmd_construct(sub_s, depth + 1)) return 1
                tok = tok substr(s, j, endp - j + 1)
                j = endp + 1
                continue
            }
            if (c == "'") {
                tok = tok c
                j++
                while (j <= n && substr(s, j, 1) != "'") { tok = tok substr(s, j, 1); j++ }
                if (j <= n) { tok = tok "'"; j++ }
                continue
            }
            if (c == "\"") {
                tok = tok c
                j++
                while (j <= n && substr(s, j, 1) != "\"") {
                    nxt = substr(s, j, 1)
                    if (nxt == "\\") { tok = tok substr(s, j, 2); j += 2; continue }
                    if (nxt == "$" && substr(s, j + 1, 1) == "{") {
                        endp = scan_param_exp(s, j, n)
                        sub_s = extract_param_subs(s, j, endp, 1)
                        if (sub_s != "" && has_gnu_cmd_construct(sub_s, depth + 1)) return 1
                        tok = tok substr(s, j, endp - j + 1)
                        j = endp + 1
                        continue
                    }
                    if (nxt == "$" && substr(s, j + 1, 1) == "(") {
                        endp = scan_cmdsub(s, j, n)
                        inner = (substr(s, endp, 1) == ")") ? substr(s, j + 2, endp - j - 2) : substr(s, j + 2, endp - j - 1)
                        if (has_gnu_cmd_construct(inner, depth + 1)) return 1
                        tok = tok substr(s, j, endp - j + 1)
                        j = endp + 1
                        continue
                    }
                    if (nxt == "`") {
                        endp = scan_backtick(s, j, n)
                        inner = (substr(s, endp, 1) == "`") ? substr(s, j + 1, endp - j - 1) : substr(s, j + 1, endp - j)
                        if (has_gnu_cmd_construct(unescape_backtick(inner), depth + 1)) return 1
                        tok = tok substr(s, j, endp - j + 1)
                        j = endp + 1
                        continue
                    }
                    tok = tok nxt
                    j++
                }
                if (j <= n) { tok = tok "\""; j++ }
                continue
            }
            if (c == "$" && substr(s, j + 1, 1) == "(") {
                endp = scan_cmdsub(s, j, n)
                inner = (substr(s, endp, 1) == ")") ? substr(s, j + 2, endp - j - 2) : substr(s, j + 2, endp - j - 1)
                if (has_gnu_cmd_construct(inner, depth + 1)) return 1
                tok = tok substr(s, j, endp - j + 1)
                j = endp + 1
                continue
            }
            if (c == "`") {
                endp = scan_backtick(s, j, n)
                inner = (substr(s, endp, 1) == "`") ? substr(s, j + 1, endp - j - 1) : substr(s, j + 1, endp - j)
                if (has_gnu_cmd_construct(unescape_backtick(inner), depth + 1)) return 1
                tok = tok substr(s, j, endp - j + 1)
                j = endp + 1
                continue
            }
            tok = tok c
            j++
        }
        i = j
        u = unquote_shell_word(tok)
        if (st["msg"]) continue
        if (st["ssh"] == 3) {
            st["ssh_cmd"] = (st["ssh_cmd"] == "" ? u : st["ssh_cmd"] " " u)
            continue
        }
        if (st["grep"]) {
            if (st["grep_ep"]) { st["grep_ep"] = 0; continue }
            if (st["skip"]) { st["skip"] = 0; if (is_proc_token(tok, u)) return 1; continue }
            if (!st["grep_od"]) {
                if (u == "--") { st["grep_od"] = 1; continue }
                if (st["grep"] == 2 && u == "--files") { st["grep_e"] = 1; continue }
                if (u ~ /^--reg(e(x(p)?)?)?$/) { st["grep_e"] = 1; st["grep_ep"] = 1; continue }
                if (u ~ /^--reg(e(x(p)?)?)?=/) { st["grep_e"] = 1; continue }
                if (u ~ /^--fi(l(e)?)?$/) { st["grep_e"] = 1; st["skip"] = 1; continue }
                if (u ~ /^--fi(l(e)?)?=/) { st["grep_e"] = 1; if (is_proc_token(tok, substr(u, index(u, "=") + 1))) return 1; continue }
                if (u ~ /^--(exclude-f(r(o(m)?)?)?|ignore-file|pre)$/) { st["skip"] = 1; continue }
                if (u ~ /^--(inc(l(u(d(e)?)?)?)?|exc(l(u(d(e)?)?)?)?|exclude-d(i(r)?)?|gl(o(b)?)?|ig(l(o(b)?)?)?|lab(e(l)?)?|rep(l(a(c(e)?)?)?)?|pre-g(l(o(b)?)?)?|type|type-not|type-add|type-clear)$/) { st["grep_ep"] = 1; continue }
                if (u ~ /^--(inc(l(u(d(e)?)?)?)?|exc(l(u(d(e)?)?)?)?|exclude-d(i(r)?)?|gl(o(b)?)?|ig(l(o(b)?)?)?|lab(e(l)?)?|rep(l(a(c(e)?)?)?)?|pre-g(l(o(b)?)?)?|type|type-not|type-add|type-clear|max-count|after-context|before-context|context|binary-files|directories|devices|max-depth|max-filesize|max-columns|threads|encoding|field-context-separator|field-match-separator|path-separator|sort|sortr|engine|colors|context-separator|group-separator|hyperlink-format|hostname-bin|color|colour)=/) { continue }
                if (st["grep"] == 2 && (u == "--color" || u == "--colour")) { st["grep_ep"] = 1; continue }
                if (u ~ /^--(max-count|after-context|before-context|context|binary-files|directories|devices|max-depth|max-filesize|max-columns|threads|encoding|field-context-separator|field-match-separator|path-separator|sort|sortr|engine|colors|context-separator|group-separator|hyperlink-format|hostname-bin)$/) { st["grep_ep"] = 1; continue }
                if (u ~ /^--/) { if (is_proc_token(tok, u)) return 1; continue }
                if (u ~ /^-[A-Za-z]/) {
                    for (k = 2; k <= length(u); k++) {
                        ch = substr(u, k, 1)
                        if (ch == "e") { st["grep_e"] = 1; if (k == length(u)) st["grep_ep"] = 1; break }
                        if (ch == "f") { st["grep_e"] = 1; if (k == length(u)) st["skip"] = 1; else if (is_proc_token(tok, substr(u, k + 1))) return 1; break }
                        if (st["grep"] == 2 && (ch == "g" || ch == "t" || ch == "T" || ch == "r")) { if (k == length(u)) st["grep_ep"] = 1; break }
                        if (ch == "m" || ch == "A" || ch == "B" || ch == "C" || ch == "d" || ch == "D" || (st["grep"] == 2 && (ch == "j" || ch == "M" || ch == "E"))) { if (k == length(u)) st["grep_ep"] = 1; break }
                    }
                    continue
                }
            }
            if (!st["grep_e"] && !st["grep_pat"]) { st["grep_pat"] = 1; continue }
            if (is_proc_token(tok, u)) return 1
            continue
        }
        if (is_proc_token(tok, u)) return 1
        if (st["for"]) {
            if (u == "/usr/bin/bash") st["for_u"] = 1
            else if (u == "/bin/bash") st["for_b"] = 1
            continue
        }
        if (st["envs"]) {
            endp = scan_simple_cmd_end(s, i, n)
            if (substr(s, endp, 2) == "||") endp = scan_simple_cmd_end(s, endp + 2, n)
            if (has_gnu_cmd_construct(strip_unquoted_comment(u) " " substr(s, i, endp - i), depth + 1)) return 1
            st["envs"] = 0; i = endp; continue
        }
        if (st["skip"]) { st["skip"] = 0; continue }
        if (st["to"]) {
            if (st["to"] == 1) {
                if (u == "--") { st["to"] = 2; continue }
                if (u == "-s" || u == "-k" || u == "--signal" || u == "--kill-after") { st["skip"] = 1; continue }
                if (u ~ /^-/) continue
            }
            st["to"] = 0; st["cmd_pos"] = 1; continue
        }
        if (st["wrap"]) {
            if (u == "--") { st["wrap"] = 0; st["cmd_pos"] = 1; continue }
            if (st["wrap"] == 3) {
                if (u ~ /^--s(p(l(i(t(-(s(t(r(i(n(g)?)?)?)?)?)?)?)?)?)?)?$/) { st["envs"] = 1; st["wrap"] = 0; continue }
                if (u ~ /^--s(p(l(i(t(-(s(t(r(i(n(g)?)?)?)?)?)?)?)?)?)?)?=/) {
                    endp = scan_simple_cmd_end(s, i, n)
                    if (substr(s, endp, 2) == "||") endp = scan_simple_cmd_end(s, endp + 2, n)
                    if (has_gnu_cmd_construct(strip_unquoted_comment(substr(u, index(u, "=") + 1)) " " substr(s, i, endp - i), depth + 1)) return 1
                    st["wrap"] = 0; i = endp; continue
                }
                if (u ~ /^-[A-Za-z]/) {
                    sub_s = ""
                    for (k = 2; k <= length(u); k++) {
                        ch = substr(u, k, 1)
                        if (ch == "u" || ch == "C" || ch == "a") { if (k == length(u)) st["skip"] = 1; break }
                        if (ch == "S") {
                            if (k < length(u)) {
                                endp = scan_simple_cmd_end(s, i, n)
                                if (substr(s, endp, 2) == "||") endp = scan_simple_cmd_end(s, endp + 2, n)
                                if (has_gnu_cmd_construct(strip_unquoted_comment(substr(u, k + 1)) " " substr(s, i, endp - i), depth + 1)) return 1
                                st["wrap"] = 0; i = endp; sub_s = "1"; break
                            }
                            st["envs"] = 1; st["wrap"] = 0; break
                        }
                    }
                    continue
                }
            }
            if ((st["wrap"] == 1 || st["wrap"] == 3) && (u == "-u" || u == "-C" || u == "-a" || u == "-g" || u == "--unset" || u == "--chdir")) { st["skip"] = 1; continue }
            if (st["wrap"] == 2 && (u ~ /^-[0rxtpo]*I$/ || u == "-n" || u == "-P" || u == "-d" || u == "-L" || u == "-E" || u == "-s")) { st["skip"] = 1; continue }
            if (u ~ /^-/) continue
            if ((st["wrap"] == 1 || st["wrap"] == 3) && u ~ /^[A-Za-z_][A-Za-z0-9_]*=/) {
                rhs = substr(u, index(u, "=") + 1)
                if (is_bash_var_lhs(substr(u, 1, index(u, "=") - 1)) && is_hardcoded_bash_rhs(tok, rhs)) return 1
                continue
            }
            st["wrap"] = 0
            st["cmd_pos"] = 1
        }
        if (st["cmd_pos"]) {
            if (u ~ /^[A-Za-z_][A-Za-z0-9_]*=/) {
                rhs = substr(u, index(u, "=") + 1)
                st["pa_n"]++
                st["pa_k_" st["pa_n"]] = substr(u, 1, index(u, "=") - 1)
                if (is_hardcoded_bash_rhs(tok, rhs)) {
                    if (is_bash_var_lhs(substr(u, 1, index(u, "=") - 1))) return 1
                    st["pa_v_" st["pa_n"]] = 1
                } else {
                    st["pa_v_" st["pa_n"]] = 0
                }
                continue
            }
            st["pa_n"] = 0
            if (is_hardcoded_bash_token(tok, u) || is_tracked_bash_var_cmd(tok, u, st)) return 1
            base = u
            sub(/^.*\//, "", base)
            if (base == "if" || base == "then" || base == "elif" || base == "else" || base == "while" || base == "until" || base == "do" || base == "!" || base == "time") {
                st["cmd_pos"] = 1
            } else if (base == "echo" || base == "printf") {
                st["cmd_pos"] = 0; st["msg"] = 1
            } else if (base == "for") {
                st["cmd_pos"] = 0; st["for"] = 1
            } else if (base == "[" || base == "[[" || base == "test") {
                st["cmd_pos"] = 0; st["probe"] = 1
            } else if (base == "env") {
                st["cmd_pos"] = 0; st["wrap"] = 3
            } else if (base == "command" || base == "exec" || base == "nohup" || base == "setsid" || base == "sudo") {
                st["cmd_pos"] = 0; st["wrap"] = 1
            } else if (base == "xargs") {
                st["cmd_pos"] = 0; st["wrap"] = 2
            } else if (base == "timeout") {
                st["cmd_pos"] = 0; st["to"] = 1
            } else if (base == "local" || base == "export" || base == "readonly" || base == "declare" || base == "typeset") {
                st["cmd_pos"] = 0; st["decl"] = 1
            } else if (base == "sed") {
                st["cmd_pos"] = 0; st["sed"] = 1
            } else if (base == "touch") {
                st["cmd_pos"] = 0; st["touch"] = 1
            } else if (base == "seq") {
                st["cmd_pos"] = 0; st["seq"] = 1
            } else if (base == "realpath") {
                st["cmd_pos"] = 0; st["rp"] = 1
            } else if (base == "grep" || base == "egrep" || base == "fgrep") {
                st["cmd_pos"] = 0; st["grep"] = 1
            } else if (base == "rg") {
                st["cmd_pos"] = 0; st["grep"] = 2
            } else if (base == "sh" || base == "bash" || base == "dash" || base == "zsh" || base == "ksh") {
                st["cmd_pos"] = 0; st["sh_c"] = 1
            } else if (base == "eval") {
                st["cmd_pos"] = 0; st["eval"] = 1
            } else if (base == "find") {
                st["cmd_pos"] = 0; st["find"] = 1
            } else if (base == "ssh") {
                st["cmd_pos"] = 0; st["ssh"] = 1
            } else if (base == "docker" || base == "podman") {
                st["cmd_pos"] = 0; st["docker"] = 1
            } else if (base ~ /^(bwrap|unshare|chroot|nsenter|systemd-run|screen|tmux|script|nice|ionice|stdbuf|flock|watch|su|runuser|useradd|usermod|chsh|strace|ltrace|parallel)$/) {
                st["cmd_pos"] = 0; st["arg_bash"] = 1
            } else {
                st["cmd_pos"] = 0
            }
        } else if (st["decl"]) {
            if (u ~ /^[A-Za-z_][A-Za-z0-9_]*=/) {
                rhs = substr(u, index(u, "=") + 1)
                if (is_hardcoded_bash_rhs(tok, rhs)) {
                    if (is_bash_var_lhs(substr(u, 1, index(u, "=") - 1))) return 1
                    if (depth == 0 && st["sub_d"] == 0) { bash_var[substr(u, 1, index(u, "=") - 1)] = 1; has_bash_var = 1 }
                    else st["lv_" substr(u, 1, index(u, "=") - 1)] = 1
                } else {
                    if (depth == 0 && st["sub_d"] == 0) delete bash_var[substr(u, 1, index(u, "=") - 1)]
                    else st["lv_" substr(u, 1, index(u, "=") - 1)] = 0
                }
            }
        } else if (st["find"]) {
            if (u == "-exec" || u == "-execdir" || u == "-ok") {
                st["find"] = 0; st["cmd_pos"] = 1
            }
        } else if (st["ssh"] == 1) {
            if (u == "--") st["ssh"] = 2
            else if (u ~ /^-[bcDEeFIiJLlmOopQRSWw]$/) st["skip"] = 1
            else if (u !~ /^-/) st["ssh"] = 3
        } else if (st["ssh"] == 2) {
            st["ssh"] = 3
        } else if (st["docker"] == 1) {
            if (u == "-H" || u == "--host" || u == "--config" || u == "--context" || u == "-l" || u == "--log-level" || u == "--tlscacert" || u == "--tlscert" || u == "--tlskey") st["skip"] = 1
            else if (u ~ /^-/ || u == "container") continue
            else if (u == "run" || u == "exec" || u == "create") st["docker"] = 2
            else st["docker"] = 0
        } else if (st["docker"] == 2) {
            if (st["dk_ep"]) { st["dk_ep"] = 0; if (is_hardcoded_bash_token(tok, u)) return 1; continue }
            if (u == "--entrypoint") { st["dk_ep"] = 1; continue }
            if (u ~ /^--entrypoint=/) { if (is_hardcoded_bash_rhs(tok, substr(u, 14))) return 1; continue }
            if (u ~ /^-[A-Za-z]*[elvwupmh]$/ || u ~ /^--(env|env-file|label|label-file|build-arg|volume|volume-driver|volumes-from|mount|workdir|name|user|publish|network|network-alias|net|hostname|domainname|platform|dns|dns-opt|dns-search|expose|group-add|ip|ip6|link|link-local-ip|mac-address|pids-limit|cidfile|shm-size|cpus|cpu-[a-z-]+|cpuset-[a-z-]+|blkio-[a-z-]+|memory|memory-[a-z-]+|kernel-memory|oom-score-adj|restart|pull|add-host|device|device-[a-z-]+|cap-add|cap-drop|security-opt|log-driver|log-opt|ulimit|tmpfs|userns|pid|ipc|uts|cgroupns|cgroup-parent|stop-signal|stop-timeout|health-[a-z-]+|runtime|gpus|sysctl|storage-opt|detach-keys|isolation|annotation|attach)$/) { st["skip"] = 1; continue }
            if (u ~ /^-/) continue
            st["docker"] = 0; st["cmd_pos"] = 1
        } else if (st["eval"]) {
            if (has_gnu_cmd_construct(u, depth + 1)) return 1
        } else if (st["sh_c"] == 1) {
            if (u == "-o" || u == "+o") st["skip"] = 1
            else if (u ~ /^-[A-Za-z]*c[A-Za-z]*$/) st["sh_c"] = 2
            else if (u !~ /^[-+]/) {
                if (is_hardcoded_bash_token(tok, u)) return 1
                st["sh_c"] = 0
            }
        } else if (st["sh_c"] == 2) {
            if (has_gnu_cmd_construct(u, depth + 1)) return 1
            st["sh_c"] = 0
        } else if (st["touch"]) {
            if (!st["touch_od"]) {
                if (u == "--") { st["touch_od"] = 1; continue }
                if (u == "--reference") { st["skip"] = 1; continue }
                if (u ~ /^--d(a(t(e)?)?)?(=|$)/) { st["td"] = 1; if (u !~ /=/) st["skip"] = 1; continue }
                if (u ~ /^-[A-Za-z]/) {
                    for (k = 2; k <= length(u); k++) {
                        ch = substr(u, k, 1)
                        if (ch == "r" || ch == "A") { if (k == length(u)) st["skip"] = 1; break }
                        if (ch == "d") { st["td"] = 1; if (k == length(u)) st["skip"] = 1; break }
                        if (ch == "t") { st["tt"] = 1; if (k == length(u)) st["skip"] = 1; break }
                    }
                    continue
                }
                if (u ~ /^--/) continue
            }
            st["targs"] = (st["targs"] == "" ? touch_arg_key(tok, u) : st["targs"] "\034" touch_arg_key(tok, u))
        } else if (st["seq"]) {
            if (!st["seq_od"]) {
                if (u == "--") { st["seq_od"] = 1; continue }
                if (u == "--format") { st["skip"] = 1; continue }
                if (u ~ /^--s(e(p(a(r(a(t(o(r)?)?)?)?)?)?)?)?(=|$)/) return 1
                if (u ~ /^-[A-Za-z]/) {
                    for (k = 2; k <= length(u); k++) {
                        ch = substr(u, k, 1)
                        if (ch == "f") { if (k == length(u)) st["skip"] = 1; break }
                        if (ch == "s") return 1
                    }
                    continue
                }
            }
        } else if (st["rp"]) {
            if (!st["rp_od"]) {
                if (u == "--") { st["rp_od"] = 1; continue }
                if (u ~ /^--canonicalize-m(i(s(s(i(n(g)?)?)?)?)?)?$/ || u ~ /^-[A-Za-z]*m/) return 1
                if (u == "--relative-to" || u == "--relative-base") { st["skip"] = 1; continue }
            }
        } else if (st["sed"]) {
            if (st["sed_ex"]) {
                if (has_unescaped_bs_b(u)) return 1
                st["sed_ex"] = 0
                continue
            }
            if (!st["sed_od"]) {
                if (u == "--") { st["sed_od"] = 1; continue }
                if (u ~ /^--fi(l(e)?)?$/) { st["sed_ef"] = 1; st["skip"] = 1; continue }
                if (u ~ /^--fi(l(e)?)?=/) { st["sed_ef"] = 1; continue }
                if (u ~ /^--exp(r(e(s(s(i(o(n)?)?)?)?)?)?)?$/) { st["sed_ef"] = 1; st["sed_ex"] = 1; continue }
                if (u ~ /^--exp(r(e(s(s(i(o(n)?)?)?)?)?)?)?=/) {
                    st["sed_ef"] = 1
                    if (has_unescaped_bs_b(substr(u, index(u, "=") + 1))) return 1
                    continue
                }
                if (u ~ /^-[A-Za-z]/) {
                    for (k = 2; k <= length(u); k++) {
                        ch = substr(u, k, 1)
                        if (ch == "f") { st["sed_ef"] = 1; if (k == length(u)) st["skip"] = 1; break }
                        if (ch == "e") {
                            st["sed_ef"] = 1
                            if (k < length(u)) { if (has_unescaped_bs_b(substr(u, k + 1))) return 1 }
                            else st["sed_ex"] = 1
                            break
                        }
                        if (ch == "i") { if (k == length(u)) st["sed_ai"] = 1; break }
                    }
                    continue
                }
                if (u ~ /^-/) continue
            }
            if (st["sed_ai"] && u == "") { st["sed_ai"] = 0; continue }
            st["sed_ai"] = 0
            if (!st["sed_ef"] && !st["sed_sc"]) {
                st["sed_sc"] = 1
                if (has_unescaped_bs_b(u)) return 1
            }
        } else if (st["arg_bash"] && is_hardcoded_bash_token(tok, u)) {
            return 1
        }
    }
    if (st["cmd_pos"] && st["pa_n"] > 0) commit_bash_assigns(st, depth)
    if (st["for_u"] && !st["for_b"]) return 1
    if (st["ssh"] == 3 && st["ssh_cmd"] != "" && has_gnu_cmd_construct(strip_prim_messages(st["ssh_cmd"], 1), depth + 1)) return 1
    if (st["ptd"] && st["tt"] && same_touch_args(st["targs"], st["ptargs"])) st["ptd"] = 0
    if (st["ptd"] || st["td"]) return 1
    return 0
}

function has_lang_fork(s,   i, c, d, buf, dq, esc) {
    d = 0
    esc = 0
    buf[0] = ""
    dq[0] = 0
    for (i = 1; i <= length(s); i++) {
        c = substr(s, i, 1)
        if (c == "#" && !dq[d] && i - 1 != esc && (i == 1 || substr(s, i - 1, 1) ~ /[[:space:];&|(]/)) break
        if (c == "\\") {
            esc = ++i
            c = "Q"
        } else if (c == "\"") {
            dq[d] = !dq[d]
            if (dq[d]) buf[d] = buf[d] "Q"
            continue
        } else if (c == "\047" && !dq[d]) {
            while (++i <= length(s) && substr(s, i, 1) != "\047") {}
            c = "Q"
        } else if (c == "$" && substr(s, i + 1, 1) == "(") {
            i++
            buf[++d] = "$("
            dq[d] = 0
            continue
        } else if (c ~ /[<>]/ && !dq[d] && substr(s, i + 1, 1) == "(") {
            continue
        } else if (c == ">" && !dq[d] && substr(s, i + 1, 1) == "|") {
            i++
        } else if (c == "(" && !dq[d]) {
            buf[++d] = "("
            dq[d] = 0
            continue
        } else if (c == "$" && !dq[d] && substr(s, i + 1, 1) == "{") {
            i++
            buf[++d] = "${"
            dq[d] = 0
            continue
        } else if (c == "}" && !dq[d] && substr(buf[d], 1, 2) == "${") {
            d--
            c = "Q"
        } else if (c == ")" && !dq[d] && d > 0 && substr(buf[d], 1, 2) != "${") {
            if ((buf[d] ")") ~ ENVIRON["LANG_FORK"]) return 1
            d--
            c = "Q"
        }
        if (!dq[d]) buf[d] = buf[d] c
    }
    for (; d > 0; d--) if (buf[d] ~ ENVIRON["LANG_FORK"]) return 1
    return 0
}

FNR == 1 {
    lang_at_start = 0
    lang_first = 1
    finish_mkdir_claim("")
    mkdir_chain = ""
    for (v in tracked) delete tracked[v]
    for (v in scratch) delete scratch[v]
    for (v in temp) delete temp[v]
    release_held()
    linux_known = (FILENAME ~ /\/evidence\/drivers\//)
    flock_known = path_known = 0
    temp["TMPDIR"] = "far"
    for (v in bash_var) delete bash_var[v]
    has_bash_var = 0
    st = 0
    prologue = 1
    prev = ""
    gnu_buf = ""
    gnu_start_ln = 0
    gnu_prev_ok = 0
    gnu_has_ok = 0
    hd_head = 1
    hd_tail = 0
    hd_line_buf = ""
    ml_q = ""
    ml_skip = 0
    ml_in_cs = 0
    ml_in_bq = 0
    ml_cs_q = ""
    ml_cs_depth = 0
    ml_cs_case_d = 0
    ml_resume_skip = 0
    delete hd_q
    delete hd_strip_q
    delete hd_quoted_q
    delete hd_skip_q
    primitives = FILENAME !~ /\/(prim\.sh|canon-path\.sh|test-[^\/]*|tests\/.*|fixtures\/.*|testdata\/.*)$/
    advisory = FILENAME !~ /scripts\/lint\/(test-)?shell-lint\.sh$/
    testfile = FILENAME ~ /(^|\/)(test(lib)?-[^\/]*|tests\/.*)$/ && FILENAME !~ /(^|\/)fixtures\//
    mkdir_advisory = primitives && !testfile && FILENAME !~ /\/evidence\/drivers\//
}
{
    previous = prev
    prev = $0
    if (index($0, "<<")) prologue = 0
    if (prologue && /^[[:space:]]*set[[:space:]]+(-[a-zA-Z]*e[a-zA-Z]*|-o[[:space:]]+errexit)/) finding("errexit", FNR, $0)
    if (!advisory) next
    if (FNR == 1 && ENVIRON["GNU_SHEBANG_BASH_PAT"] != "" && $0 ~ ENVIRON["GNU_SHEBANG_BASH_PAT"] && $0 !~ /gnu-ok/) {
        finding("gnu-flag", FNR, $0)
        next
    }
    hd_skip_cur = 0
    mkdir_seen = 0
    if (hd_head <= hd_tail) {
        hd_skip_cur = hd_skip_q[hd_head]
        if (!hd_quoted_q[hd_head]) {
            hd_seg = $0
            if (hd_strip_q[hd_head] && hd_line_buf == "") sub(/^\t+/, "", hd_seg)
            if (has_trailing_bs(hd_seg)) {
                hd_line_buf = hd_line_buf substr(hd_seg, 1, length(hd_seg) - 1)
            } else {
                hd_cmp = hd_line_buf hd_seg
                hd_line_buf = ""
                if (hd_cmp == hd_q[hd_head]) {
                    hd_head++
                    gnu_buf = ""
                    finish_mkdir_claim("")
                    next
                }
            }
        } else {
            hd_cmp = $0
            if (hd_strip_q[hd_head]) sub(/^\t+/, "", hd_cmp)
            if (hd_cmp == hd_q[hd_head]) {
                hd_head++
                gnu_buf = ""
                finish_mkdir_claim("")
                next
            }
        }
    }
    if (gnu_buf == "" && ml_q == "" && /^[[:space:]]*#/) next
    if (!hd_skip_cur) {
        if (ml_q != "") {
            was_ml_skip = ml_skip
            was_ml_sub = (ml_in_cs || ml_in_bq)
            gnu_raw = advance_ml_quote($0)
            if (was_ml_skip || was_ml_sub) {
                if (gnu_raw ~ /[^[:space:]]/ && $0 !~ /gnu-ok/ && previous !~ /gnu-ok/) {
                    gnu_code = strip_prim_messages(gnu_raw, 1)
                    gnu_hit = 0
                    if (gnu_code ~ ENVIRON["GNU_FLAG_PAT"] && gnu_code !~ /stat[[:space:]]+-f|date[[:space:]]+-[vrj]/) gnu_hit = 1
                    if (!gnu_hit && (index(gnu_code, "touch") || index(gnu_code, "seq") || index(gnu_code, "realpath") || index(gnu_code, "/proc/") || index(gnu_code, "/usr/bin/bash") || (index(gnu_code, "sed") && index(gnu_code, "\\b")) || (has_bash_var && (index(gnu_code, "$") || index(gnu_code, "=")))) && has_gnu_cmd_construct(gnu_code, 0)) gnu_hit = 1
                    if (gnu_hit) finding("gnu-flag", FNR, $0)
                }
            } else if ($0 !~ /gnu-ok/ && previous !~ /gnu-ok/) {
                gnu_code = strip_prim_messages($0, 1)
                gnu_hit = 0
                if (gnu_code ~ ENVIRON["GNU_FLAG_PAT"] && gnu_code !~ /stat[[:space:]]+-f|date[[:space:]]+-[vrj]/) gnu_hit = 1
                if (!gnu_hit && (index(gnu_code, "touch") || index(gnu_code, "seq") || index(gnu_code, "realpath") || index(gnu_code, "/proc/") || index(gnu_code, "/usr/bin/bash") || (index(gnu_code, "sed") && index(gnu_code, "\\b")) || (has_bash_var && (index(gnu_code, "$") || index(gnu_code, "=")))) && has_gnu_cmd_construct(gnu_code, 0)) gnu_hit = 1
                if (gnu_hit) finding("gnu-flag", FNR, $0)
            }
        } else {
            if (gnu_buf == "") {
                gnu_start_ln = FNR
                gnu_prev_ok = (previous ~ /gnu-ok/)
                gnu_has_ok = ($0 ~ /gnu-ok/)
            } else if ($0 ~ /gnu-ok/) {
                gnu_has_ok = 1
            }
            if (has_trailing_bs(strip_unquoted_comment($0))) {
                gnu_buf = gnu_buf substr($0, 1, length($0) - 1)
            } else {
                gnu_raw = gnu_buf $0
                gnu_buf = ""
                if (mkdir_advisory) {
                    lint_mkdir(gnu_raw, gnu_start_ln)
                    mkdir_seen = 1
                }
                gnu_code = strip_prim_messages(gnu_raw, 1)
                if (hd_head > hd_tail && index(gnu_code, "<<")) collect_heredocs(gnu_code)
                if (hd_head > hd_tail || hd_skip_q[hd_head]) scan_multiline_quote(gnu_raw)
                if (!gnu_prev_ok && !gnu_has_ok) {
                    gnu_hit = 0
                    if (gnu_code ~ ENVIRON["GNU_FLAG_PAT"] && gnu_code !~ /stat[[:space:]]+-f|date[[:space:]]+-[vrj]/) gnu_hit = 1
                    if (!gnu_hit && (index(gnu_code, "touch") || index(gnu_code, "seq") || index(gnu_code, "realpath") || index(gnu_code, "/proc/") || index(gnu_code, "/usr/bin/bash") || (index(gnu_code, "sed") && index(gnu_code, "\\b")) || (has_bash_var && (index(gnu_code, "$") || index(gnu_code, "=")))) && has_gnu_cmd_construct(gnu_code, 0)) gnu_hit = 1
                    if (gnu_hit) finding("gnu-flag", gnu_start_ln, gnu_raw)
                }
            }
        }
    }
    if (/^[[:space:]]*#/) next
    if (mkdir_advisory && !mkdir_seen && gnu_buf == "") lint_mkdir($0, FNR)
    if ($0 ~ ENVIRON["REGEX_CLASS_CMD"] && $0 ~ ENVIRON["PCRE_CLASS"]) finding("regex-class", FNR, $0)
    if ($0 ~ ENVIRON["BASH32"] || quoted_slash_subst($0)) finding("bash32", FNR, $0)
    if ($0 ~ ENVIRON["ECHO_FLAG"]) finding("echo-e", FNR, $0)
    if (!hd_skip_cur && $0 ~ /(^|[^[:alnum:]_.\/-])cd[[:space:]]+(-[LPe]+[[:space:]]+|--[[:space:]]+)*"?([$][(]|`)[[:space:]]*([A-Za-z_]+=[^[:space:]]*[[:space:]]+)*([^[:space:]()`"]*\/)?(mktemp|tmpdir|himmel_tmp_root)([^[:alnum:]_-]|$)/)
        finding("cd-temp", FNR, $0 " <- when no folder can be made, cd \"\" stays in the current one before bash 5.3, and the cleanup then removes that: take the folder first, t=$(mktemp -d ...) && t=$(cd \"$t\" && pwd -P) || exit 1")
    if (lang_first && /^\[ -n "[$][{]LC_ALL:-[}][$][{]LANG:-[}]" \] [|][|] export LANG=C[[:space:]]*(#.*)?$/) lang_at_start = 1
    if (/[^[:space:]]/) lang_first = 0
    if (!lang_at_start && !hd_skip_cur && index($0, "$(") && /(LC_[A-Z]+|LANG)=/) {
        if (has_lang_fork($0)) finding("lang-fork", FNR, $0)
    }
    code = strip_prim_messages($0)
    if (ENVIRON["PRIM_PROBE"] != "") while (sub(ENVIRON["PRIM_PROBE"], " ", code)) {}
    if (code ~ ENVIRON["MKTEMP_NOARG"]) finding("mktemp", FNR, $0)
    if (testfile && $0 ~ ENVIRON["COPIED_PROGRAM"]) finding("copied-program", FNR, $0)
    if (primitives) {
        code = strip_unquoted_comment(code)
        note_temps(code)
        if (code ~ /(uname|OSTYPE).*([^!]=[[:space:]]*["']?[Ll]inux[*"']*[[:space:]]*\]+[[:space:]]*[|][|]|!=[[:space:]]*["']?[Ll]inux).*(exit|die)([^[:alnum:]_]|$)|(uname|OSTYPE)[^|]*[[:space:](][Ll]inux[*]?\)[[:space:]]*;;[[:space:]]*[*]\).*(exit|die)([^[:alnum:]_]|$)/) linux_known = 1
        if (strip_unquoted_comment($0) ~ /(command[[:space:]]+-v|type[[:space:]]+(-[pPt][[:space:]]+)?|which)[[:space:]]*flock/) flock_known = 1
        if (FILENAME !~ /\/evidence\/drivers\// && broken_tmpdir(code)) finding("prim-tmpdir", FNR, $0)
        if (!flock_known && code ~ /(^|[^[:alnum:]_.\/-])flock[[:space:]]+(-|[0-9]|["']?[$\/])/) hold_finding("prim-lock", FNR, $0)
        if (torn_replace(code) || code ~ /(^|[^[:alnum:]_-])sed[[:space:]]+-i[[:space:]]*(''|"")/) finding("prim-atomic", FNR, $0)
        if (lone_path(code)) hold_finding("prim-canon", FNR, $0)
    }
    octal_arith()
    kill_after()
}

END { finish_mkdir_claim(""); release_held() }
