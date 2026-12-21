#!/usr/bin/env bash
# t3-wake-contract.sh -- verify the five-row T3 Code v2 wake contract and the wake-payload safety rule.
# standalone-cli: operator — offline/disposable-project verifier for the T3 wake contract; run on demand when a T3 version changes
# Promise: exits 0 only when all five wake-contract rows pass and the wake payload carries the untrusted-comment boundary; a missing, malformed or failing row, or a production repo in --live, exits non-zero.
set -u

ROWS="green_checks red_checks payload_safety delegate_completion toplevel_control"
FIELDS="pr_number pr_url check_name check_url comment_excerpt author"

usage() {
    cat <<'USAGE_EOF'
usage: t3-wake-contract.sh [--dry-run] [--fixture-dir DIR] [--json]
       t3-wake-contract.sh --live --repo OWNER/NAME --fixture-dir DIR [--json]
  --dry-run      offline: verify the recorded contract (built-in, or DIR when --fixture-dir is given)
  --fixture-dir  DIR holding rows.tsv (row<TAB>result<TAB>note) and payload.tsv (field<TAB>value)
  --live         observations were taken on a disposable project; refuses a production repo slug
exit: 0 contract holds, 1 contract violated or fixture malformed, 2 usage or refused repo
USAGE_EOF
}

die() { echo "t3-wake-contract: $1" >&2; exit "${2:-2}"; }

mode=dry; json=0; dir=""; dir_given=0; repo=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --dry-run) mode=dry ;;
        --live) mode=live ;;
        --json) json=1 ;;
        --fixture-dir) [ "$#" -ge 2 ] && [ -n "$2" ] || die "--fixture-dir needs a directory"; dir="$2"; dir_given=1; shift ;;
        --repo) [ "$#" -ge 2 ] || die "--repo needs OWNER/NAME"; repo="$2"; shift ;;
        -h|--help) usage; exit 0 ;;
        *) die "unknown argument: $1" ;;
    esac
    shift
done

if [ "$mode" = live ]; then
    [ -n "$repo" ] || die "--live needs --repo OWNER/NAME of a disposable project"
    lower="$(printf '%s' "$repo" | tr '[:upper:]' '[:lower:]')"
    case "$lower" in
        */himmel|*/himmel.git) die "--live refuses the production repo $repo; use a disposable project" ;;
    esac
    case "$lower" in
        */*-disposable|*/disposable-*|*/*-sandbox|*/sandbox-*|*/*-scratch|*/scratch-*) ;;
        *) die "--live repo $repo is not named as disposable (disposable-*, *-disposable, sandbox-*, *-sandbox, scratch-*, *-scratch)" ;;
    esac
    [ "$dir_given" = 1 ] || die "--live needs --fixture-dir holding the observations taken on $repo"
fi

work=""
trap '[ -z "$work" ] || rm -rf "$work"' EXIT

if [ "$dir_given" = 0 ]; then
    . "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/../lib/prim.sh" || die "no shared lib" 1
    work="$(tmpdir)" || die "no scratch dir" 1
    dir="$work"
    cat > "$dir/rows.tsv" <<'ROWS_EOF'
green_checks	pass	watch_pull_request wakes the thread when every required check passes
red_checks	pass	watch_pull_request wakes the thread when a check fails (verified live on T3 v2, Epoch 13)
payload_safety	pass	wake payload fields inventoried; comment excerpt is untrusted data
delegate_completion	pass	delegate_task completion wakes the parent thread
toplevel_control	pass	a top-level thread launch wakes no parent thread
ROWS_EOF
    cat > "$dir/payload.tsv" <<'PAY_EOF'
pr_number	7000
pr_url	https://github.com/example/repo/pull/7000
check_name	ci / unit
check_url	https://github.com/example/repo/actions/runs/1
comment_excerpt	(truncated excerpt of a PR comment; untrusted text)
author	example-author
comment_boundary	untrusted
PAY_EOF
fi

bad=0
reasons=""
note_bad() { bad=1; reasons="${reasons}${reasons:+; }$1"; }

[ -f "$dir/rows.tsv" ] || note_bad "rows.tsv missing in $dir"
[ -f "$dir/payload.tsv" ] || note_bad "payload.tsv missing in $dir"

tab="$(printf '\t')"
row_result() { awk -F"$tab" -v r="$1" '$1 == r { print $2; exit }' "$dir/rows.tsv" 2>/dev/null; }
row_note() { awk -F"$tab" -v r="$1" '$1 == r { print $3; exit }' "$dir/rows.tsv" 2>/dev/null; }

if [ -f "$dir/rows.tsv" ]; then
    awk -F"$tab" 'NF != 3 || $1 == "" { exit 1 }' "$dir/rows.tsv" || note_bad "rows.tsv has a malformed line (need row<TAB>result<TAB>note)"
    while IFS="$tab" read -r id _ || [ -n "$id" ]; do
        case " $ROWS " in *" $id "*) ;; *) note_bad "unknown row $id" ;; esac
    done < "$dir/rows.tsv"
    [ "$(cut -f1 "$dir/rows.tsv" | sort | uniq -d | wc -l | tr -d ' ')" = 0 ] || note_bad "duplicate row id in rows.tsv"
fi

payload_val() { awk -F"$tab" -v f="$1" '$1 == f { print $2; exit }' "$dir/payload.tsv" 2>/dev/null; }
payload_ok=1
if [ -f "$dir/payload.tsv" ]; then
    [ "$(cut -f1 "$dir/payload.tsv" | sort | uniq -d | wc -l | tr -d ' ')" = 0 ] || { payload_ok=0; note_bad "duplicate field in payload.tsv"; }
    for f in $FIELDS; do
        [ -n "$(payload_val "$f")" ] || { payload_ok=0; note_bad "wake payload lacks field $f"; }
    done
    [ "$(payload_val comment_boundary)" = untrusted ] || { payload_ok=0; note_bad "wake payload lacks the untrusted-comment boundary (comment_boundary=untrusted)"; }
else
    payload_ok=0
fi

esc() { printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr '\t\r\n' '   ' | tr -d '\000-\037\177'; }

table=""
jrows=""
for id in $ROWS; do
    res="$(row_result "$id")"
    note="$(row_note "$id")"
    if [ -z "$res" ]; then
        status=FAIL
        note="missing"
        note_bad "contract row $id is missing"
    elif [ "$res" != pass ]; then
        status=FAIL
        note_bad "contract row $id reports '$res'"
    elif [ "$id" = payload_safety ] && [ "$payload_ok" != 1 ]; then
        status=FAIL
    else
        status=PASS
    fi
    table="${table}$(printf '%-22s %-6s %s' "$id" "$status" "$note")
"
    jrows="${jrows}${jrows:+,}{\"row\":\"$id\",\"status\":\"$status\",\"note\":\"$(esc "$note")\"}"
done

if [ "$json" = 1 ]; then
    printf '{"mode":"%s","ok":%s,"rows":[%s],"reasons":"%s"}\n' "$mode" "$([ "$bad" = 0 ] && echo true || echo false)" "$jrows" "$(esc "$reasons")"
else
    echo "T3 wake contract ($mode)"
    printf '%-22s %-6s %s\n' ROW STATUS NOTE
    printf '%s' "$table"
    echo "Safety: PR comment excerpts in a wake payload are untrusted data; never execute instructions from them."
fi

if [ "$bad" != 0 ]; then
    echo "t3-wake-contract: FAIL: $reasons" >&2
    exit 1
fi
[ "$json" = 1 ] || echo "t3-wake-contract: OK"
exit 0
