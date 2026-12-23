function refuse(w) { print w > "/dev/stderr"; bad = 1; exit 1 }
function allin(s, set,   i) {
    if (s == "") return 0
    for (i = 1; i <= length(s); i++) if (index(set, substr(s, i, 1)) == 0) return 0
    return 1
}
BEGIN {
    v = ENVIRON["MUT_VALUE"]
    k = 0
    tail = ""
    for (i = length(v) - 2; i >= 1; i--) {
        if (substr(v, i, 3) == "::+") { tail = substr(v, i + 3); break }
    }
    if (tail != "" && allin(tail, "0123456789")) {
        if (substr(tail, 1, 1) == "0" || length(tail) > 2 || tail + 0 > 30) refuse("syntax")
        k = tail + 0
        v = substr(v, 1, i - 1)
        off = 1
    }
    n = length(v)
    for (p = 1; p <= n; p++) if (index("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_./-", substr(v, p, 1)) == 0) break
    path = substr(v, 1, p - 1)
    rest = substr(v, p)
    if (path == "" || substr(path, 1, 1) == "/") refuse("syntax")
    segs = "/" path "/"
    if (index(segs, "/../") > 0) refuse("syntax")
    if (substr(rest, 1, 2) == "::") {
        text = substr(rest, 3)
        if (text == "" || index(text, "\t") > 0) refuse("syntax")
        form = "text"
    } else if (substr(rest, 1, 1) == ":" && !off && allin(substr(rest, 2), "0123456789") && substr(rest, 2, 1) != "0") {
        print substr(rest, 2)
        done = 1
        exit 0
    } else refuse("syntax")
}
!done && form == "text" { if (index($0, text) > 0) { hits++; if (hits == 1) at = NR } }
END {
    if (bad) exit 1
    if (done) exit 0
    if (hits == 0) refuse("no-match")
    if (hits > 1) refuse("ambiguous " hits)
    if (at + k > NR) refuse("past-end")
    print at + k
}
