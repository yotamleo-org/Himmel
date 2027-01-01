#!/usr/bin/env bash
set -uo pipefail
LC_ALL=C
export LC_ALL

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=scripts/lib/prim.sh
. "$SCRIPT_DIR/../lib/prim.sh" || exit 2
# shellcheck source=scripts/lib/git-clean.sh
. "$SCRIPT_DIR/../lib/git-clean.sh" || exit 2
git_env_scrub

usage() {
    cat <<'EOF'
Usage: critic-context-pack.sh [--repo <dir>] (--base <ref> --head <ref> | --diff-files <file>)
         [--intent-file <f>] [--jira-cmd <cmd> --ticket <KEY>] [--pr-body-file <f>]
         [--max-callers <N>] [--max-bytes <N>] [--format markdown|context]

The caller-and-ticket-intent context pack a PR critic reads beside the diff.

  --base/--head     the diff range (git diff -U0); callers are searched in the --head tree
  --diff-files <f>  a file holding a unified diff instead; callers are searched in the working tree
  --max-callers     caller citations per symbol (default 5)
  --max-bytes       cap on the whole output (default 20000)
  --format context  the critic-first-pass.sh --context-file layout: one {"range":[path,line,line]}
                    line per caller, a blank line, then the markdown pack

Symbols are the shell, JS/TS and Python definitions on the diff's added lines and in its hunk
headers. Each is searched with git grep -F -e <sym> -- (a fixed string, so a name that starts
with a dash is never a flag) outside the files the diff touches. A secret-like line is replaced.

Ticket intent, the first tier that yields text wins:
  1. --intent-file (Jira is never called)
  2. --jira-cmd run as <cmd> <KEY> (rc 0 and stdout)
  3. the What / DoD / Done / Scope sections of --pr-body-file
  4. the line "no ticket intent available"

Exit: 0 pack printed, 2 usage. Read-only.
EOF
}

die() { echo "critic-context-pack: $1" >&2; exit 2; }
isnum() { case "$1" in ''|*[!0-9]*) return 1 ;; esac; return 0; }

repo="."; base=""; head=""; diff_files=""; intent_file=""; jira_cmd=""; pr_body=""; ticket=""
max_callers=5; max_bytes=20000; format="markdown"
while [ $# -gt 0 ]; do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --repo|--base|--head|--diff-files|--intent-file|--jira-cmd|--pr-body-file|--ticket|--max-callers|--max-bytes|--format)
            [ $# -ge 2 ] || die "$1 needs a value" ;;
    esac
    case "$1" in
        --repo) repo="$2"; shift 2 ;;
        --base) base="$2"; shift 2 ;;
        --head) head="$2"; shift 2 ;;
        --diff-files) diff_files="$2"; shift 2 ;;
        --intent-file) intent_file="$2"; shift 2 ;;
        --jira-cmd) jira_cmd="$2"; shift 2 ;;
        --pr-body-file) pr_body="$2"; shift 2 ;;
        --ticket) ticket="$2"; shift 2 ;;
        --max-callers) max_callers="$2"; shift 2 ;;
        --max-bytes) max_bytes="$2"; shift 2 ;;
        --format) format="$2"; shift 2 ;;
        *) die "unknown arg: $1" ;;
    esac
done
isnum "$max_callers" || die "--max-callers needs a number"
isnum "$max_bytes" || die "--max-bytes needs a number"
case "$format" in markdown|context) ;; *) die "--format is markdown or context" ;; esac
[ -d "$repo" ] || die "--repo '$repo' is not a directory"
case "$base" in -*) die "--base and --head are refs, not flags" ;; esac
case "$head" in -*) die "--base and --head are refs, not flags" ;; esac
if [ -n "$diff_files" ]; then
    [ -r "$diff_files" ] && [ -f "$diff_files" ] || die "--diff-files '$diff_files' is not a readable file"
else
    [ -n "$base" ] && [ -n "$head" ] || die "give --base and --head, or --diff-files"
fi

tmp="$(tmpdir)" || die "cannot create a scratch dir"
trap 'rm -rf "$tmp"' EXIT

ghs_body="$(printf '[a-z0-9_.-]%.0s' {1..100})"
SECRET_RE='(passw|secret|token|api[_-]?key|authoriz|bearer|private[_-]?key|akia[0-9a-z]{8}|ghp_|ghs_'"$ghs_body"'|sk-[a-z0-9])'
redact_stream() {
    awk -v re="$SECRET_RE" '{ if (tolower($0) ~ re) print "[redacted: secret-like line]"; else print }'
}

if [ -n "$diff_files" ]; then
    cp "$diff_files" "$tmp/diff" || die "cannot read the diff"
else
    git -C "$repo" -c core.quotepath=false diff -U0 --no-color --no-ext-diff --no-textconv "$base...$head" -- > "$tmp/diff" 2>/dev/null \
        || die "cannot diff $base $head in $repo"
fi

awk '
function unq(s,   out, c, d) {
    s = substr(s, 2, length(s) - 2); out = ""
    while (s != "") {
        c = substr(s, 1, 1)
        if (c == "\\" && match(s, /^\\[0-7][0-7][0-7]/)) {
            d = substr(s, 2, 3)
            out = out sprintf("%c", substr(d, 1, 1) * 64 + substr(d, 2, 1) * 8 + substr(d, 3, 1)); s = substr(s, 5)
        } else if (c == "\\") {
            d = substr(s, 2, 1); out = out (d == "t" ? "\t" : d == "n" ? "\n" : d); s = substr(s, 3)
        } else { out = out c; s = substr(s, 2) }
    }
    return out
}
/^\+\+\+ / {
    p = substr($0, 5)
    if (p == "/dev/null") next
    if (substr(p, 1, 1) == "\"" && substr(p, length(p), 1) == "\"") p = unq(p)
    else sub(/\t.*$/, "", p)
    if (substr(p, 1, 2) == "b/") p = substr(p, 3)
    print p
}' "$tmp/diff" | sort -u > "$tmp/touched"
awk '
function sym(s,   t, n) {
    n = ""
    if (match(s, /^[[:space:]]*(export[[:space:]]+)?(default[[:space:]]+)?(async[[:space:]]+)?function[[:space:]*]+[-A-Za-z_$][-A-Za-z0-9_$.:]*/)) {
        t = substr(s, RSTART, RLENGTH); sub(/^.*function[[:space:]*]+/, "", t); n = t
    } else if (match(s, /^[[:space:]]*export[[:space:]]+(const|let|var)[[:space:]]+[A-Za-z_$][A-Za-z0-9_$]*/)) {
        t = substr(s, RSTART, RLENGTH); sub(/^.*(const|let|var)[[:space:]]+/, "", t); n = t
    } else if (match(s, /^[[:space:]]*(async[[:space:]]+)?def[[:space:]]+[A-Za-z_][A-Za-z0-9_]*/)) {
        t = substr(s, RSTART, RLENGTH); sub(/^.*def[[:space:]]+/, "", t); n = t
    } else if (match(s, /^[[:space:]]*[-A-Za-z_][-A-Za-z0-9_.:]*[[:space:]]*\(\)[[:space:]]*(\{.*)?$/)) {
        t = substr(s, RSTART, RLENGTH); sub(/[[:space:]]*\(\).*$/, "", t); sub(/^[[:space:]]+/, "", t); n = t
    }
    if (length(n) >= 3) print n
}
/^@@ / { h = $0; sub(/^@@[^@]*@@[[:space:]]?/, "", h); sym(h); next }
/^\+\+\+ / { next }
/^\+/ { sym(substr($0, 2)) }
' "$tmp/diff" | sort -u | head -n 20 > "$tmp/symbols"

: > "$tmp/callers.md"
: > "$tmp/ranges"
while IFS= read -r sym; do
    [ -n "$sym" ] || continue
    wflag="-F"
    case "$sym" in *[!A-Za-z0-9_]*) ;; *) wflag="-Fw" ;; esac
    if [ -n "$head" ] && [ -z "$diff_files" ]; then
        git -C "$repo" -c core.quotepath=false grep -n -I "$wflag" -e "$sym" "$head" -- 2>/dev/null \
            | awk -v pre="$head:" 'index($0, pre) == 1 { print substr($0, length(pre) + 1) }' > "$tmp/raw"
    else
        git -C "$repo" -c core.quotepath=false grep -n -I "$wflag" -e "$sym" -- 2>/dev/null > "$tmp/raw"
    fi
    awk -v max="$max_callers" -v re="$SECRET_RE" -v rfile="$tmp/ranges" '
        NR == FNR { ex[$0] = 1; next }
        {
            i = index($0, ":"); p = substr($0, 1, i - 1); r = substr($0, i + 1)
            if (p in ex) next
            j = index(r, ":"); ln = substr(r, 1, j - 1); tx = substr(r, j + 1)
            sub(/^[[:space:]]+/, "", tx)
            if (tolower(tx) ~ re) tx = "[redacted: secret-like line]"
            else if (length(tx) > 160) tx = substr(tx, 1, 160)
            if (n >= max) exit
            n++
            print "- " p ":" ln ": " tx
            if (p !~ /["\\[:cntrl:]]/) printf "{\"range\":[\"%s\",%d,%d]}\n", p, ln, ln >> rfile
        }' "$tmp/touched" "$tmp/raw" > "$tmp/hits"
    if [ -s "$tmp/hits" ]; then
        { printf '### \140%s\140\n\n' "$sym"; cat "$tmp/hits"; printf '\n'; } >> "$tmp/callers.md"
    fi
done < "$tmp/symbols"

intent_src="none"
intent_cap=$((max_bytes / 2))
: > "$tmp/intent"
if [ -n "$intent_file" ] && [ -f "$intent_file" ] && [ -r "$intent_file" ] && [ -s "$intent_file" ]; then
    intent_src="intent-file"
    redact_stream < "$intent_file" | head -c "$intent_cap" > "$tmp/intent"
fi
if [ "$intent_src" = none ] && [ -n "$jira_cmd" ] && [ -n "$ticket" ]; then
    if "$jira_cmd" "$ticket" > "$tmp/jira" 2>/dev/null && [ -s "$tmp/jira" ]; then
        intent_src="jira"
        redact_stream < "$tmp/jira" | head -c "$intent_cap" > "$tmp/intent"
    fi
fi
if [ "$intent_src" = none ] && [ -n "$pr_body" ] && [ -f "$pr_body" ] && [ -r "$pr_body" ]; then
    awk '
        /^#+[[:space:]]/ {
            match($0, /^#+/); lvl = RLENGTH
            if (tolower($0) ~ /^#+[[:space:]]*(what|dod|definition of done|done|scope)/) { if (!(keep && lvl > klvl)) { keep = 1; klvl = lvl } }
            else if (!(keep && lvl > klvl)) keep = 0
        }
        keep { print }
    ' "$pr_body" | redact_stream | head -c "$intent_cap" > "$tmp/pr-intent"
    if [ -s "$tmp/pr-intent" ]; then
        intent_src="pr-body"
        cp "$tmp/pr-intent" "$tmp/intent"
    fi
fi
[ "$intent_src" != none ] || printf 'no ticket intent available\n' > "$tmp/intent"

{
    printf '# Critic Context Pack\n\n## Ticket Intent\n\nSource: %s\n\n' "$intent_src"
    cat "$tmp/intent"
    printf '\n## External Callers\n\n'
    if [ -s "$tmp/callers.md" ]; then cat "$tmp/callers.md"; else printf '(no callers found outside the diff)\n'; fi
} > "$tmp/body"

prefix_bytes=0
if [ "$format" = context ]; then
    head -c "$((max_bytes / 4))" "$tmp/ranges" | awk '/\}$/' > "$tmp/ranges.cut"
    { cat "$tmp/ranges.cut"; printf '\n'; } > "$tmp/prefix"
    prefix_bytes=$(wc -c < "$tmp/prefix" | tr -d ' ')
    cat "$tmp/prefix"
fi
budget=$((max_bytes - prefix_bytes))
size=$(wc -c < "$tmp/body" | tr -d ' ')
if [ "$size" -le "$budget" ]; then
    cat "$tmp/body"
else
    note='[truncated at --max-bytes]'
    keep=$((budget - ${#note} - 1))
    [ "$keep" -ge 0 ] || keep=0
    head -c "$keep" "$tmp/body"
    [ "$budget" -lt "${#note}" ] || printf '\n%s' "$note"
fi
exit 0
