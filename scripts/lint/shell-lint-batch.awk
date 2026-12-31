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

function scan_prim_ok(s, start_q, require_code,   n, i, c, q, p, endp, saw_code) {
    n = length(s)
    q = start_q
    saw_code = (require_code ? 0 : 1)
    for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (q == "'") {
            if (c == "'") q = ""
        } else if (q == "$'") {
            if (c == "\\") { i++; continue }
            if (c == "'") q = ""
        } else if (q == "\"") {
            if (c == "\\") { i++; continue }
            if (c == "$" && substr(s, i + 1, 1) == "(") {
                endp = scan_cmdsub(s, i, n)
                if (substr(s, endp, 1) == ")") { i = endp; continue }
            }
            if (c == "`") {
                endp = scan_backtick(s, i, n)
                if (substr(s, endp, 1) == "`") { i = endp; continue }
            }
            if (c == "\"") q = ""
        } else {
            if (c == "\\") { saw_code = 1; i++; continue }
            if (c == "$" && substr(s, i + 1, 1) == "'") { saw_code = 1; q = "$'"; i++; continue }
            if (c == "'" || c == "\"") { saw_code = 1; q = c; continue }
            if (c == "#") {
                p = (i == 1) ? "" : substr(s, i - 1, 1)
                if (i == 1 || p ~ /[[:space:];&|()]/) {
                    if (saw_code && substr(s, i) ~ /(^|[[:space:]])# prim-ok:[[:space:]]*[^[:space:]]/) return "OK"
                    return ""
                }
            }
            if (c !~ /[[:space:]]/) saw_code = 1
        }
    }
    return q
}

function has_prim_ok(s,   r) {
    r = scan_prim_ok(s, "", 0)
    if (r == "OK") return 1
    if (r == "'" || r == "\"") return (scan_prim_ok(s, r, 1) == "OK")
    if (r == "" && match(s, /^[[:space:]]*['"]/)) return (scan_prim_ok(s, substr(s, RLENGTH, 1), 1) == "OK")
    return 0
}

function scan_cmdsub(s, start, n,   i, c, depth, q, bq, case_d, word, wstart, in_pat, base_d) {
    depth = 1
    q = ""
    bq = 0
    case_d = 0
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
            if (c == "\\") { i++; continue }
            if (c == "$" && substr(s, i + 1, 1) == "'") { q = "$'"; i++; continue }
            if (c == "'" || c == "\"") { q = c; continue }
            if (c == "`") { bq = 1; continue }
            if (c == ";" && substr(s, i + 1, 1) == ";") {
                if (case_d > 0 && depth == base_d[case_d]) in_pat[case_d] = 1
                i++
                continue
            }
            if (c == ";" && substr(s, i + 1, 1) == "&") {
                if (case_d > 0 && depth == base_d[case_d]) in_pat[case_d] = 1
                i++
                continue
            }
            if (c ~ /[A-Za-z_]/ && (i == start + 2 || substr(s, i - 1, 1) ~ /[ \t;|&(){}]/)) {
                wstart = i
                while (i <= n && substr(s, i, 1) ~ /[A-Za-z0-9_]/) i++
                word = substr(s, wstart, i - wstart)
                if (i > n || substr(s, i, 1) ~ /[ \t;|&(){}<>]/) {
                    if (word == "case") {
                        case_d++
                        base_d[case_d] = depth
                        in_pat[case_d] = 0
                    } else if (word == "in" && case_d > 0 && depth == base_d[case_d] && !in_pat[case_d]) {
                        in_pat[case_d] = 1
                    } else if (word == "esac" && case_d > 0 && depth == base_d[case_d]) {
                        case_d--
                    }
                }
                i--
                continue
            }
            if (c == "(") {
                if (case_d > 0 && depth == base_d[case_d] && in_pat[case_d] && (i == start + 2 || substr(s, i - 1, 1) != "$")) {
                    continue
                }
                depth++
            } else if (c == ")") {
                if (case_d > 0 && depth == base_d[case_d] && in_pat[case_d]) {
                    in_pat[case_d] = 0
                    continue
                }
                depth--
                if (depth == 0) return i
            }
        }
    }
    scan_open = 1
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
    return n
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

function collect_heredocs(s,   n, i, c, j, op_start, rop, rtok, endp, nxt, ws, ad) {
    n = length(s)
    i = 1
    ws = 1
    while (i <= n) {
        c = substr(s, i, 1)
        if (c == " " || c == "\t") { ws = 1; i++; continue }
        if (c == "#" && ws) break
        if (c == "\\") { ws = 0; i += 2; continue }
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
        if (c == "$" && substr(s, i + 1, 1) == "'") {
            ws = 0; i += 2
            while (i <= n) {
                nxt = substr(s, i, 1)
                if (nxt == "\\") { i += 2; continue }
                i++
                if (nxt == "'") break
            }
            continue
        }
        if (c == "'") {
            ws = 0; i++
            while (i <= n && substr(s, i, 1) != "'") i++
            if (i <= n) i++
            continue
        }
        if (c == "\"") {
            ws = 0; i++
            while (i <= n && substr(s, i, 1) != "\"") {
                if (substr(s, i, 1) == "\\") { i += 2; continue }
                i++
            }
            if (i <= n) i++
            continue
        }
        if (c == "$" && substr(s, i + 1, 1) == "(") { ws = 0; i = scan_cmdsub(s, i, n) + 1; continue }
        if (c == "$" && substr(s, i + 1, 1) == "{") { ws = 0; i = scan_param_exp(s, i, n) + 1; continue }
        if (c == "`") { ws = 0; i = scan_backtick(s, i, n) + 1; continue }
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
            }
            ws = 1
            i = j
            continue
        }
        ws = (c ~ /[[:space:];&|()]/)
        i++
    }
}

function has_gnu_cmd_construct(s, depth,   n, i, c, j, k, ch, tok, u, base, rhs, rtok, ru, op_start, rop, is_heredoc, cmd_pos, in_sed, sed_saw_ef, sed_expect_expr, sed_saw_script, sed_opts_done, sed_after_i, in_touch, touch_opts_done, cur_touch_d, cur_touch_t, pending_touch_d, in_seq, seq_opts_done, in_realpath, realpath_opts_done, skip_next, in_sh_c, in_eval, in_decl, in_timeout, in_wrap, in_find, endp, inner, nxt, sub_s, is_or) {
    if (depth > 4) return 0
    if (s ~ /^[[:space:]]*[0-9]+\|[0-9]+\|/) return 0
    n = length(s)
    i = 1
    cmd_pos = 1
    in_sed = 0; sed_saw_ef = 0; sed_expect_expr = 0; sed_saw_script = 0; sed_opts_done = 0; sed_after_i = 0
    in_touch = 0; touch_opts_done = 0; cur_touch_d = 0; cur_touch_t = 0; pending_touch_d = 0
    in_seq = 0; seq_opts_done = 0
    in_realpath = 0; realpath_opts_done = 0
    skip_next = 0
    in_sh_c = 0
    in_eval = 0
    in_decl = 0
    in_timeout = 0
    in_wrap = 0
    in_find = 0
    while (i <= n) {
        c = substr(s, i, 1)
        if (c == " " || c == "\t") { i++; continue }
        if (c == "#") break
        if (c == ";" || c == "|" || c == "&" || c == "(" || c == ")" || c == "{" || c == "}") {
            is_or = (c == "|" && substr(s, i + 1, 1) == "|")
            if (is_or) {
                if (pending_touch_d && !cur_touch_t) return 1
                if (pending_touch_d && cur_touch_t) pending_touch_d = 0
                if (cur_touch_d) pending_touch_d = 1
                i += 2
            } else if (c == "&" && substr(s, i + 1, 1) == "&") {
                if (pending_touch_d && cur_touch_t) pending_touch_d = 0
                else if (pending_touch_d || cur_touch_d) return 1
                i += 2
            } else if (c == "{" || c == "(") {
                if (cur_touch_d) return 1
                i++
            } else {
                if (pending_touch_d && cur_touch_t) pending_touch_d = 0
                else if (pending_touch_d || cur_touch_d) return 1
                i++
            }
            if (c == ";" || c == "|" || c == "&" || c == "(" || c == ")" || c == "{") cmd_pos = 1
            else cmd_pos = 0
            in_sed = 0; sed_saw_ef = 0; sed_expect_expr = 0; sed_saw_script = 0; sed_opts_done = 0; sed_after_i = 0
            in_touch = 0; touch_opts_done = 0; cur_touch_d = 0; cur_touch_t = 0
            in_seq = 0; seq_opts_done = 0
            in_realpath = 0; realpath_opts_done = 0
            skip_next = 0; in_sh_c = 0; in_eval = 0
            in_decl = 0; in_timeout = 0; in_wrap = 0; in_find = 0
            continue
        }
        if (c == ">" || c == "<" || (c ~ /[0-9]/ && substr(s, i) ~ /^[0-9]+[><]/)) {
            j = i
            while (j <= n && substr(s, j, 1) ~ /[0-9]/) j++
            op_start = j
            if (substr(s, j, 3) == "<<<" || substr(s, j, 3) == "<<-") j += 3
            else if (substr(s, j, 2) == "<<" || substr(s, j, 2) == ">>" || substr(s, j, 2) == "<&" || substr(s, j, 2) == ">&" || substr(s, j, 2) == "<>" || substr(s, j, 2) == ">|") j += 2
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
        tok = ""
        j = i
        while (j <= n) {
            c = substr(s, j, 1)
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
        if (is_proc_token(tok, u)) return 1
        if (skip_next) { skip_next = 0; continue }
        if (in_timeout) {
            if (in_timeout == 1) {
                if (u == "--") { in_timeout = 2; continue }
                if (u == "-s" || u == "-k" || u == "--signal" || u == "--kill-after") { skip_next = 1; continue }
                if (u ~ /^-/) continue
            }
            in_timeout = 0; cmd_pos = 1; continue
        }
        if (in_wrap) {
            if (u == "--") { in_wrap = 0; cmd_pos = 1; continue }
            if (in_wrap == 1 && (u == "-u" || u == "-C" || u == "-a" || u == "-g" || u == "--unset" || u == "--chdir")) { skip_next = 1; continue }
            if (in_wrap == 2 && (u == "-n" || u == "-P" || u == "-I" || u == "-d" || u == "-L" || u == "-E" || u == "-s")) { skip_next = 1; continue }
            if (u ~ /^-/) continue
            if (in_wrap == 1 && u ~ /^[A-Za-z_][A-Za-z0-9_]*=/) {
                rhs = substr(u, index(u, "=") + 1)
                if (is_hardcoded_bash_rhs(tok, rhs)) return 1
                continue
            }
            in_wrap = 0
            cmd_pos = 1
        }
        if (cmd_pos) {
            if (u ~ /^[A-Za-z_][A-Za-z0-9_]*=/) {
                rhs = substr(u, index(u, "=") + 1)
                if (is_hardcoded_bash_rhs(tok, rhs)) return 1
                continue
            }
            if (u == "/usr/bin/bash" || u ~ /^\/usr\/bin\/bash[[:space:]]/) return 1
            base = u
            sub(/^.*\//, "", base)
            if (base == "if" || base == "then" || base == "elif" || base == "else" || base == "while" || base == "until" || base == "do" || base == "!" || base == "time") {
                cmd_pos = 1
            } else if (base == "env" || base == "command" || base == "exec" || base == "nohup" || base == "setsid" || base == "sudo") {
                cmd_pos = 0; in_wrap = 1
            } else if (base == "xargs") {
                cmd_pos = 0; in_wrap = 2
            } else if (base == "timeout") {
                cmd_pos = 0; in_timeout = 1
            } else if (base == "local" || base == "export" || base == "readonly" || base == "declare" || base == "typeset") {
                cmd_pos = 0; in_decl = 1
            } else if (base == "sed") {
                cmd_pos = 0; in_sed = 1
            } else if (base == "touch") {
                cmd_pos = 0; in_touch = 1
            } else if (base == "seq") {
                cmd_pos = 0; in_seq = 1
            } else if (base == "realpath") {
                cmd_pos = 0; in_realpath = 1
            } else if (base == "sh" || base == "bash" || base == "dash" || base == "zsh" || base == "ksh") {
                cmd_pos = 0; in_sh_c = 1
            } else if (base == "eval") {
                cmd_pos = 0; in_eval = 1
            } else if (base == "find") {
                cmd_pos = 0; in_find = 1
            } else {
                cmd_pos = 0
            }
        } else if (in_decl) {
            if (u ~ /^[A-Za-z_][A-Za-z0-9_]*=/) {
                rhs = substr(u, index(u, "=") + 1)
                if (is_hardcoded_bash_rhs(tok, rhs)) return 1
            }
        } else if (in_find) {
            if (u == "-exec" || u == "-execdir" || u == "-ok") {
                in_find = 0; cmd_pos = 1
            }
        } else if (in_eval) {
            if (has_gnu_cmd_construct(u, depth + 1)) return 1
        } else if (in_sh_c == 1) {
            if (u == "-o" || u == "+o") skip_next = 1
            else if (u ~ /^-[A-Za-z]*c[A-Za-z]*$/) in_sh_c = 2
            else if (u !~ /^[-+]/) in_sh_c = 0
        } else if (in_sh_c == 2) {
            if (has_gnu_cmd_construct(u, depth + 1)) return 1
            in_sh_c = 0
        } else if (in_touch) {
            if (!touch_opts_done) {
                if (u == "--") { touch_opts_done = 1; continue }
                if (u == "--reference") { skip_next = 1; continue }
                if (u == "--date" || u ~ /^--date=/) { cur_touch_d = 1; if (u == "--date") skip_next = 1; continue }
                if (u ~ /^-[A-Za-z]/) {
                    for (k = 2; k <= length(u); k++) {
                        ch = substr(u, k, 1)
                        if (ch == "r" || ch == "A") { if (k == length(u)) skip_next = 1; break }
                        if (ch == "d") { cur_touch_d = 1; if (k == length(u)) skip_next = 1; break }
                        if (ch == "t") { cur_touch_t = 1; if (k == length(u)) skip_next = 1; break }
                    }
                    continue
                }
            }
        } else if (in_seq) {
            if (!seq_opts_done) {
                if (u == "--") { seq_opts_done = 1; continue }
                if (u == "--format") { skip_next = 1; continue }
                if (u == "--separator" || u ~ /^--separator=/) return 1
                if (u ~ /^-[A-Za-z]/) {
                    for (k = 2; k <= length(u); k++) {
                        ch = substr(u, k, 1)
                        if (ch == "f") { if (k == length(u)) skip_next = 1; break }
                        if (ch == "s") return 1
                    }
                    continue
                }
            }
        } else if (in_realpath) {
            if (!realpath_opts_done) {
                if (u == "--") { realpath_opts_done = 1; continue }
                if (u == "--canonicalize-missing" || u ~ /^-[A-Za-z]*m/) return 1
                if (u == "--relative-to" || u == "--relative-base") { skip_next = 1; continue }
            }
        } else if (in_sed) {
            if (sed_expect_expr) {
                if (has_unescaped_bs_b(u)) return 1
                sed_expect_expr = 0
                continue
            }
            if (!sed_opts_done) {
                if (u == "--") { sed_opts_done = 1; continue }
                if (u == "--file") { sed_saw_ef = 1; skip_next = 1; continue }
                if (u ~ /^--file=/) { sed_saw_ef = 1; continue }
                if (u == "--expression") { sed_saw_ef = 1; sed_expect_expr = 1; continue }
                if (u ~ /^--expression=/) {
                    sed_saw_ef = 1
                    if (has_unescaped_bs_b(substr(u, 14))) return 1
                    continue
                }
                if (u ~ /^-[A-Za-z]/) {
                    for (k = 2; k <= length(u); k++) {
                        ch = substr(u, k, 1)
                        if (ch == "f") { sed_saw_ef = 1; if (k == length(u)) skip_next = 1; break }
                        if (ch == "e") {
                            sed_saw_ef = 1
                            if (k < length(u)) { if (has_unescaped_bs_b(substr(u, k + 1))) return 1 }
                            else sed_expect_expr = 1
                            break
                        }
                        if (ch == "i") { if (k == length(u)) sed_after_i = 1; break }
                    }
                    continue
                }
                if (u ~ /^-/) continue
            }
            if (sed_after_i && u == "") { sed_after_i = 0; continue }
            sed_after_i = 0
            if (!sed_saw_ef && !sed_saw_script) {
                sed_saw_script = 1
                if (has_unescaped_bs_b(u)) return 1
            }
        }
    }
    if (pending_touch_d && cur_touch_t) pending_touch_d = 0
    if (pending_touch_d || cur_touch_d) return 1
    return 0
}

FNR == 1 {
    for (v in tracked) delete tracked[v]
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
    delete hd_q
    delete hd_strip_q
    delete hd_quoted_q
    primitives = FILENAME !~ /\/(prim\.sh|canon-path\.sh|test-[^\/]*|tests\/.*|fixtures\/.*)$/
    advisory = FILENAME !~ /scripts\/lint\/(test-)?shell-lint\.sh$/
    testfile = FILENAME ~ /(^|\/)(test(lib)?-[^\/]*|tests\/.*)$/ && FILENAME !~ /(^|\/)fixtures\//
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
    if (hd_head <= hd_tail) {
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
                    next
                }
            }
        } else {
            hd_cmp = $0
            if (hd_strip_q[hd_head]) sub(/^\t+/, "", hd_cmp)
            if (hd_cmp == hd_q[hd_head]) {
                hd_head++
                gnu_buf = ""
                next
            }
        }
    }
    if (gnu_buf == "" && /^[[:space:]]*#/) next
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
        gnu_code = strip_prim_messages(gnu_raw, 1)
        if (hd_head > hd_tail && index(gnu_code, "<<")) collect_heredocs(gnu_code)
        if (!gnu_prev_ok && !gnu_has_ok) {
            gnu_hit = 0
            if (gnu_code ~ ENVIRON["GNU_FLAG_PAT"] && gnu_code !~ /stat[[:space:]]+-f|date[[:space:]]+-[vrj]/) gnu_hit = 1
            if (!gnu_hit && (index(gnu_code, "touch") || index(gnu_code, "seq") || index(gnu_code, "realpath") || index(gnu_code, "/proc/") || index(gnu_code, "/usr/bin/bash") || (index(gnu_code, "sed") && index(gnu_code, "\\b"))) && has_gnu_cmd_construct(gnu_code, 0)) gnu_hit = 1
            if (gnu_hit) finding("gnu-flag", gnu_start_ln, gnu_raw)
        }
    }
    if (/^[[:space:]]*#/) next
    if ($0 ~ ENVIRON["REGEX_CLASS_CMD"] && $0 ~ ENVIRON["PCRE_CLASS"]) finding("regex-class", FNR, $0)
    if ($0 ~ ENVIRON["BASH32"] || quoted_slash_subst($0)) finding("bash32", FNR, $0)
    if ($0 ~ ENVIRON["ECHO_FLAG"]) finding("echo-e", FNR, $0)
    code = strip_prim_messages($0)
    if (ENVIRON["PRIM_PROBE"] != "") while (sub(ENVIRON["PRIM_PROBE"], " ", code)) {}
    if (code ~ ENVIRON["MKTEMP_NOARG"]) finding("mktemp", FNR, $0)
    if (testfile && $0 ~ ENVIRON["COPIED_PROGRAM"]) finding("copied-program", FNR, $0)
    if (primitives && !has_prim_ok($0) && !has_prim_ok(previous)) {
        if (code ~ ENVIRON["PRIM_TMPDIR"]) finding("prim-tmpdir", FNR, $0)
        if (code ~ ENVIRON["PRIM_LOCK"]) finding("prim-lock", FNR, $0)
        if (code ~ ENVIRON["PRIM_ATOMIC"]) finding("prim-atomic", FNR, $0)
        if (code ~ ENVIRON["PRIM_CANON"]) finding("prim-canon", FNR, $0)
    }
    octal_arith()
    kill_after()
}
