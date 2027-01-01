#!/usr/bin/env bash
# scripts/lib/unchecked-mktemp.sh -- shared predicate for the unchecked-mktemp
# gate, used by scripts/hooks/check-unchecked-mktemp.sh and its
# suite so the gate and its tests cannot drift.
# Platform guard: POSIX bash 3.2+.

unchecked_mktemp_scan() {
    local path="$1"
    [ -f "$path" ] || return 1
    awk '
    BEGIN {
        sq = sprintf("%c", 39)
    }
    {
        l = $0
        sub(/\r$/, "", l)
        line[NR] = l
    }
    function heredoc_word(s,    p, rest, c, word, hashpos) {
        p = index(s, "<<")
        if (p == 0) return ""
        if (substr(s, p + 2, 1) == "<") return ""
        hashpos = index(s, "#")
        if (hashpos > 0 && hashpos < p) return ""
        rest = substr(s, p + 2)
        HEREDOC_DASH = 0
        if (substr(rest, 1, 1) == "-") { HEREDOC_DASH = 1; rest = substr(rest, 2) }
        while (substr(rest, 1, 1) == " " || substr(rest, 1, 1) == "\t")
            rest = substr(rest, 2)
        HEREDOC_QUOTED = 0
        if (substr(rest, 1, 1) == sq || substr(rest, 1, 1) == "\"") {
            HEREDOC_QUOTED = 1
            rest = substr(rest, 2)
        }
        word = ""
        while (1) {
            c = substr(rest, 1, 1)
            if (c ~ /^[A-Za-z0-9_]$/) { word = word c; rest = substr(rest, 2) }
            else break
        }
        return word
    }
    function remainder_after_capture(s,    p, depth, i, n, c) {
        p = index(s, "$(")
        if (p == 0) return ""
        depth = 1
        i = p + 2
        n = length(s)
        while (i <= n && depth > 0) {
            c = substr(s, i, 1)
            if (c == "(") depth++
            else if (c == ")") depth--
            i++
        }
        if (depth != 0) return ""
        return substr(s, i)
    }
    function strip_comment(s,    i, n, c, prev, prev2, insq, indq, stk, cmdsub_close) {
        n = length(s)
        stk = ""
        cmdsub_close = 0
        for (i = 1; i <= n; i++) {
            c = substr(s, i, 1)
            if (insq) {
                if (c == sq) insq = 0
                continue
            }
            if (indq) {
                if (c == "\\" && i < n) { i++; continue }
                if (c == "\"") indq = 0
                continue
            }
            if (c == "\\" && i < n) { i++; continue }
            if (c == sq) { insq = 1; continue }
            if (c == "\"") { indq = 1; continue }
            if (c == "(") {
                stk = stk ((i > 1 && substr(s, i - 1, 1) == "$") ? "1" : "0")
                continue
            }
            if (c == ")") {
                cmdsub_close = (substr(stk, length(stk), 1) == "1")
                if (stk != "") stk = substr(stk, 1, length(stk) - 1)
                continue
            }
            if (c == "#") {
                prev = (i > 1) ? substr(s, i - 1, 1) : ""
                prev2 = (i > 2) ? substr(s, i - 2, 1) : ""
                if (prev == "$") continue
                if (prev == "{" && prev2 == "$") continue
                if (prev != "" && prev !~ /[ \t;&|()]/) continue
                if (prev == ")" && cmdsub_close) continue
                return substr(s, 1, i - 1)
            }
        }
        return s
    }
    function mask_quoted(s, ref,    i, j, k, n, c, ck, out, body, closed) {
        n = length(s)
        out = ""
        for (i = 1; i <= n; i++) {
            c = substr(s, i, 1)
            if (c == "\\" && i < n) {
                out = out c substr(s, i + 1, 1)
                i++
                continue
            }
            if (c == sq) {
                j = index(substr(s, i + 1), c)
                if (j == 0) return out substr(s, i)
                out = out c c
                i += j
                continue
            }
            if (c == "\"") {
                k = i + 1
                closed = 0
                while (k <= n) {
                    ck = substr(s, k, 1)
                    if (ck == "\\" && k < n) { k += 2; continue }
                    if (ck == "\"") { closed = 1; break }
                    k++
                }
                if (!closed) return out substr(s, i)
                body = substr(s, i + 1, k - i - 1)
                if (body ~ ("^" ref "$")) out = out c body c
                else out = out c c
                i = k
                continue
            }
            out = out c
        }
        return out
    }
    END {
        for (i = 1; i <= NR; i++) skip[i] = 0
        i = 1
        while (i <= NR) {
            w = heredoc_word(line[i])
            if (w != "" && HEREDOC_QUOTED) {
                term_dash = HEREDOC_DASH
                term_idx = 0
                for (j = i + 1; j <= NR; j++) {
                    chk = line[j]
                    if (term_dash) sub(/^\t+/, "", chk)
                    if (chk == w) { term_idx = j; break }
                }
                if (term_idx > 0) {
                    for (k = i + 1; k <= term_idx; k++) skip[k] = 1
                    i = term_idx + 1
                    continue
                }
            }
            i++
        }

        for (i = 1; i <= NR; i++) {
            if (skip[i]) continue
            s = line[i]

            strip_re = "^[ \t]*(local|export|typeset|readonly|declare)([ \t]+(-[a-zA-Z]+|--))*[ \t]+[A-Za-z_][A-Za-z0-9_]*([ \t]+[A-Za-z_][A-Za-z0-9_]*)*[ \t]*(;|&&)[ \t;]*"
            scan_s = s
            while (scan_s ~ strip_re) {
                tmp = scan_s
                sub(strip_re, "", tmp)
                if (tmp == scan_s) break
                scan_s = tmp
            }

            if (scan_s !~ /^[ \t]*((local|export|typeset|readonly|declare)[ \t]+((-[a-zA-Z]+|--)[ \t]+)*)?[A-Za-z_][A-Za-z0-9_]*="?\$\([ \t]*mktemp(""|'\'''\'')*([^A-Za-z0-9_.\/'\''"\\-]|\\$|$)/)
                continue

            is_decl = (scan_s ~ /^[ \t]*(local|export|typeset|declare|readonly)([ \t]+(-[a-zA-Z]+|--))*[ \t]+/)

            code_line = strip_comment(scan_s)

            if (!is_decl && code_line ~ /\|\|/) continue

            if (index(scan_s, "mktemp-unchecked-ok:") > 0) continue

            head = scan_s
            sub(/="?\$\([ \t]*mktemp.*$/, "", head)
            var = head
            sub(/^.*[^A-Za-z0-9_]/, "", var)
            if (var == "") continue

            guarded = 0

            ref_re = "(\\$\\{" var "(\\}|[^A-Za-z0-9_][^{}]*\\})|\\$" var ")"
            test_re = "(\\[\\[?|test)[ \t](.*[ \t(])?(\"" ref_re "\"|" ref_re ")([ \t;&|)]|$)"

            rem = remainder_after_capture(code_line)
            if (rem != "") {
                if (mask_quoted(rem, ref_re) ~ test_re) guarded = 1
                if (!guarded && rem ~ ("\\$\\{" var ":\\?")) guarded = 1
            }

            if (!guarded) {
                seen = 0
                for (j = i + 1; j <= NR && seen < 3; j++) {
                    if (skip[j]) continue
                    t = line[j]
                    if (t ~ /^[ \t]*$/) continue
                    if (t ~ /^[ \t]*#/) continue
                    seen++
                    t_code = strip_comment(t)
                    if (mask_quoted(t_code, ref_re) ~ test_re) { guarded = 1; break }
                    if (t_code ~ ("\\$\\{" var ":\\?")) { guarded = 1; break }
                }
            }
            if (guarded) continue

            trimmed = s
            sub(/^[ \t]+/, "", trimmed)
            printf "%d\t%s\n", i, trimmed
        }
    }
    ' "$path"
}
