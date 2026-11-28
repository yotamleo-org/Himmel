# shellcheck shell=bash
# scripts/lib/go-head-nogo.sh - the one rule for a judge NO-GO at the head a GO is for. Sourced
# after scripts/lib/go-gate.sh, whose go_pr_qids, go_real_go_time and go_nogo_after it calls.
# go.sh reads it before it signs a GO; merge-on-green.sh reads it before it merges on one.

# go_head_nogo <verdicts-dir> <pr> <anchor> <head> <scope> - rc 0 when no judge NO-GO for <pr>
# holds <head>: go_nogo_after (a NO-GO at <head> or a descendant of it), with the cutoff the
# newest signed real GO at <head> of any qid of go_pr_qids (go_real_go_time under <scope>), so a
# same-head NO-GO written before that GO no longer holds it. rc 1 with the reason on stdout;
# rc 2 on a read failure.
go_head_nogo() {
    local LC_ALL=C qids q t cut=""
    qids=$(go_pr_qids "$1" "$2" "$4") || { printf '%s\n' "$qids"; return 2; }
    while IFS= read -r q; do
        [ -n "$q" ] || continue
        t=$(go_real_go_time "$1/$q" "$4" "$5") || { printf '%s\n' "$t"; return 2; }
        if [ -n "$t" ] && { [ -z "$cut" ] || [[ $t > $cut ]]; }; then cut=$t; fi
    done <<< "$qids"
    go_nogo_after "$1" "$2" "$3" "$4" "$cut"
}
