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

FNR == 1 {
    for (v in tracked) delete tracked[v]
    st = 0
    prologue = 1
    prev = ""
    primitives = FILENAME !~ /\/(prim\.sh|canon-path\.sh|test-[^\/]*|tests\/.*|fixtures\/.*)$/
    advisory = FILENAME !~ /scripts\/lint\/(test-)?shell-lint\.sh$/
}
{
    previous = prev
    prev = $0
    if (index($0, "<<")) prologue = 0
    if (prologue && /^[[:space:]]*set[[:space:]]+(-[a-zA-Z]*e[a-zA-Z]*|-o[[:space:]]+errexit)/) finding("errexit", FNR, $0)
    if (!advisory || /^[[:space:]]*#/) next
    if ($0 ~ ENVIRON["REGEX_CLASS_CMD"] && $0 ~ ENVIRON["PCRE_CLASS"]) finding("regex-class", FNR, $0)
    if ($0 ~ ENVIRON["BASH32"]) finding("bash32", FNR, $0)
    if ($0 ~ ENVIRON["ECHO_FLAG"]) finding("echo-e", FNR, $0)
    if ($0 ~ ENVIRON["GNU_FLAG_PAT"] && $0 !~ /stat[[:space:]]+-f|date[[:space:]]+-[vrj]/ && $0 !~ /gnu-ok/ && previous !~ /gnu-ok/) finding("gnu-flag", FNR, $0)
    code = $0
    gsub(ENVIRON["PRIM_MESSAGE"], " ", code)
    while (sub(ENVIRON["PRIM_PROBE"], " ", code)) {}
    if (code ~ ENVIRON["MKTEMP_NOARG"]) finding("mktemp", FNR, $0)
    if (primitives && $0 !~ /# prim-ok:[[:space:]]*[^[:space:]]/ && previous !~ /# prim-ok:[[:space:]]*[^[:space:]]/) {
        if (code ~ ENVIRON["PRIM_TMPDIR"]) finding("prim-tmpdir", FNR, $0)
        if (code ~ ENVIRON["PRIM_LOCK"]) finding("prim-lock", FNR, $0)
        if (code ~ ENVIRON["PRIM_ATOMIC"]) finding("prim-atomic", FNR, $0)
        if (code ~ ENVIRON["PRIM_CANON"]) finding("prim-canon", FNR, $0)
    }
    octal_arith()
    kill_after()
}
