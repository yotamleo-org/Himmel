#!/usr/bin/env bash
# scripts/handover/chief-kit/current-base-interaction.sh - does a PR that is green alone
# break the main it merges into? A one-hop classifier, a machine floor of suites, and the
# paired-control executor that proves the floor on a scratch combined tree.
#
#   current-base-interaction.sh classify <pr> <head> [--since ci|merge-base|<B0>] [--judge <qid>]
#   current-base-interaction.sh prove    <pr> <head> [--judge <qid>]
#   current-base-interaction.sh status   <pr> <head> [--b0 <sha> --proof <none|disjoint|proof:sha>] [--judge <qid>]
#   current-base-interaction.sh replay   [--b0 ci|merge-base] [--limit <n>] [--witness <h> <b> <inc> <suite>|none] [--recall on|off]
#
# Everything runs in a scratch repo under the himmel temp root whose object store is the
# anchor's (alternates); the anchor's refs and objects are never written. Run it by the
# anchor's literal path. `prove` is chief-only. Exit codes:
#   0 ok / PASS / a classification printed   1 FAIL (a control-confirmed red), a status refusal, a replay miss
#   2 UNKNOWN, BLOCKED-retry, usage error, an incomplete replay    3 caller refused
#   4 BLOCKED-env, -structural or -budget    5 CONFLICT (behind-main path)
# A floor over 10 suites or 120s estimated is BLOCKED-budget: it is not run, and the PR falls back to a merge of main.
#
# Platform guard: POSIX bash 3.2+, git >= 2.38.
set -uo pipefail

SELF="${BASH_SOURCE[0]}"
HERE="$(cd "$(dirname "$SELF")" && pwd -P)"
LIB="$HERE/../../lib"
# shellcheck source=../../lib/git-clean.sh
. "$LIB/git-clean.sh" || exit 2
git_env_scrub
ANCHOR_IN="${HIMMEL_INTERACTION_ANCHOR:-$HERE/../../..}"
ANCHOR="$(cd "$ANCHOR_IN" && git rev-parse --show-toplevel)" || { echo "current-base-interaction: no anchor checkout at $ANCHOR_IN" >&2; exit 2; }
INTERACTION_FLOOR_MAX_SECS=30
SUITE_CAP=60
CLASSIFY_LIMIT="${INTERACTION_CLASSIFY_TIMEOUT:-15}"
case "$CLASSIFY_LIMIT" in ''|*[!0-9]*) CLASSIFY_LIMIT=15 ;; esac
[ "$CLASSIFY_LIMIT" -le 15 ] || CLASSIFY_LIMIT=15
SUITE_RE='(^|/)test-[^/]*\.sh$|\.test\.(mjs|js|ts)$'
X2_SRC_RE='\.(sh|bash|mjs|js|ts|cjs|py)$'
WIRING="scripts/cr/impacted-suites.sh scripts/ci/tree-invariant-suites.txt scripts/ci/interaction-x3-exclusions.txt scripts/ci/impacted-selection.sh scripts/ci/suite-durations.tsv scripts/ci/suite-tiers.tsv scripts/handover/suite-coverage.sh scripts/handover/chief-kit/current-base-interaction.sh scripts/ci/run-shell-tests.sh scripts/ci/home-canary.sh"

# shellcheck source=../../lib/himmel-tmp.sh
. "$LIB/himmel-tmp.sh" || exit 2
# shellcheck source=../../lib/timeout-bin.sh
. "$LIB/timeout-bin.sh" || true  # swallow-ok: no GNU timeout leaves each bound unbounded, as timeout-bin.sh prints
# shellcheck source=../../lib/handover-path.sh
. "$LIB/handover-path.sh" || exit 2
# shellcheck source=../../lib/prim.sh
. "$LIB/prim.sh" || exit 2
if [ -r "$ANCHOR/scripts/lib/go-gate.sh" ]; then
    # shellcheck source=../../lib/go-gate.sh
    . "$ANCHOR/scripts/lib/go-gate.sh" || exit 2
else
    . "$LIB/go-gate.sh" || exit 2
fi

S="" W=""
CLASS="" REASON="" EDGES="" FLOOR="" PROVABLE="" RTOUCH="" CEIL=0
T="" TP="" A="" B="" H="" B0="" DEADLINE=0
B0_SOURCE="" CI_BASE="" CI_RUN="" CI_SECS=0 X1P="" X2P="" X3S="" DISP="" CID="" RB_DEADLINE=0 RB_WHY="" RB_RID="" RB_ATT="" RB_CREATED="" RB_NEED_CACHE=0
if [ "${HIMMEL_TEST:-}" = 1 ]; then INTERACTION_GH="${INTERACTION_GH:-$LIB/gh-read.sh}"; else INTERACTION_GH="$LIB/gh-read.sh"; fi
RB_MAX_SECS=10
RB_CUTOFF=0 RB_NO_CACHE=0 RB_READS=0
ST_ACTIVE=0 ST_PRIMARY=0 CLASSIFIED=0 EV_ON=0 EV_FD="" EV_CLASSED=0 SID="" PF_SHA="-" PF_LIST="-"
TAB=$'\t'

sg() { env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR git -C "$S/repo" -c core.hooksPath=/dev/null "$@"; }
sgt() { GIT_TERMINAL_PROMPT=0 ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" 300} env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR git -C "$S/repo" -c core.hooksPath=/dev/null "$@"; }
ag() { env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR git -C "$ANCHOR" "$@"; }
sha256_stdin() { _go_sha256; }
is_suite() { grep -qE "$SUITE_RE" <<< "$1"; }
is_js_suite() { case "$1" in *.test.mjs|*.test.js|*.test.ts) return 0 ;; esac; return 1; }

tleft() {
    local n
    n=$((DEADLINE - SECONDS))
    [ "$n" -ge 1 ] || n=0
    printf '%s' "$n"
}

scratch_init() {
    local root
    root=$(himmel_tmp_root) || return 1
    S=$(himmel_tmp_mkdir interaction) || return 1
    : "$root"
    chmod 700 "$S" || return 1
    W="$S/w"
    mkdir -p "$W" "$S/repo" || return 1
    trap 'rm -rf "$S"' EXIT
    trap 'exit 143' TERM INT HUP
    env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE git init -q "$S/repo" || return 1
}

uk() { CLASS=UNKNOWN; REASON="$1"; return 1; }

scratch_fetch() {
    local url def alt pr="$1"
    url=$(ag config --local remote.origin.url 2>/dev/null) || url=""  # swallow-ok: no origin url fails the later nwo check
    [ -n "$url" ] || return 1
    def=$(ag symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null) || def=""  # swallow-ok: no origin HEAD falls back to main
    def="${def#origin/}"
    [ -n "$def" ] || def=main
    : "$def"
    alt=$(ag rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 1  # swallow-ok: failure returns and the caller refuses
    mkdir -p "$S/repo/.git/objects/info" || return 1
    printf '%s\n' "$alt/objects" > "$S/repo/.git/objects/info/alternates" || return 1
    GIT_TERMINAL_PROMPT=0 ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" 180} env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE git -C "$S/repo" -c core.hooksPath=/dev/null fetch -q --no-tags "$url" "+refs/heads/$def:refs/b" "+refs/pull/$pr/head:refs/h" > /dev/null 2>&1
}

r_norm() {
    printf '%s\n' "$1" | awk -F/ '{ n = 0; for (i = 1; i <= NF; i++) { if ($i == "" || $i == ".") continue; if ($i == "..") { if (n == 0) exit 1; n--; continue } p[++n] = $i } s = p[1]; for (i = 2; i <= n; i++) s = s "/" p[i]; print s }'
}

r_set() {
    local list="$W/r.list" seen="$W/r.seen" f tok name cand sib
    sg ls-tree -r --name-only refs/b > "$W/b.tree" 2>/dev/null || return 1
    : > "$list"
    printf '%s\n' scripts/ci/run-shell-tests.sh scripts/ci/home-canary.sh > "$seen"
    cp "$seen" "$W/r.todo"
    while [ -s "$W/r.todo" ]; do
        : > "$W/r.next"
        while IFS= read -r f; do
            grep -qxF -- "$f" "$list" && continue
            printf '%s\n' "$f" >> "$list"
            sg cat-file -e "refs/b:$f" 2>/dev/null || continue
            sg show "refs/b:$f" 2>/dev/null | { grep -oE '(^|[^[:alnum:]_])(source|\.)[[:space:]]+(--[[:space:]]+)?"?[^[:space:]";|&)]+|shellcheck[[:space:]]+source=[^[:space:]]+' || true; } | sed -E 's/^.*(source|\.)[[:space:]]+(--[[:space:]]+)?"?//; s/^shellcheck[[:space:]]+source=//' > "$W/r.toks"
            while IFS= read -r tok; do
                tok="${tok#\"}"
                while :; do
                    case "$tok" in \$\{*\}/*) tok="${tok#*\}/}" ;; \$[A-Za-z_]*/*) tok="${tok#*/}" ;; *) break ;; esac
                done
                case "$tok" in ''|\$*) continue ;; esac
                cand=""
                if grep -qxF -- "$tok" "$W/b.tree"; then
                    cand="$tok"
                elif sib=$(r_norm "$(dirname "$f")/$tok") && grep -qxF -- "$sib" "$W/b.tree"; then
                    cand="$sib"
                else
                    name="${tok##*/}"
                    case "$name" in *.sh) ;; *) continue ;; esac
                    cand=$(grep -E "(^|/)${name//./\\.}\$" "$W/b.tree" | head -n 4)
                fi
                while IFS= read -r c; do
                    [ -n "$c" ] || continue
                    grep -qxF -- "$c" "$seen" || { printf '%s\n' "$c" >> "$seen"; printf '%s\n' "$c" >> "$W/r.next"; }
                done <<< "$cand"
            done < "$W/r.toks"
        done < "$W/r.todo"
        mv "$W/r.next" "$W/r.todo"
    done
    LC_ALL=C sort -u "$list" > "$W/r.set"
}

wiring_stale() {
    local p
    {
        tr " " "\n" <<< "$WIRING"
        cat "$W/r.set"
    } | LC_ALL=C sort -u > "$W/wiring.list"
    while IFS= read -r p; do
        [ -n "$p" ] || continue
        if sg cat-file -e "refs/b:$p" 2>/dev/null; then
            [ -f "$ANCHOR/$p" ] || return 0
            sg show "refs/b:$p" 2>/dev/null | cmp -s - "$ANCHOR/$p" || return 0
        elif [ -e "$ANCHOR/$p" ] && ! ag ls-files --error-unmatch -- "$p" > /dev/null 2>&1; then
            continue
        elif [ -f "$ANCHOR/$p" ]; then
            return 0
        fi
    done < "$W/wiring.list"
    return 1
}

parse_delta() {
    : > "$W/$1.gone"
    : > "$W/$1.cur"
    sg diff --name-status -M -z "$2" "$3" > "$W/$1.raw" 2>/dev/null || return 1
    tr '\0' '\n' < "$W/$1.raw" | awk -v pre="$W/$1" '
        pend == 0 { st = $0; need = (st ~ /^[RC]/) ? 2 : 1; got = 0; pend = 1; next }
        {
            got++
            if (need == 2) {
                if (got == 1) { if (st ~ /^R/) print $0 > (pre ".gone"); else next_skip = 1 }
                else print $0 > (pre ".cur")
            } else if (st ~ /^D/) print $0 > (pre ".gone")
            else print $0 > (pre ".cur")
            if (got == need) pend = 0
        }' || return 1
    LC_ALL=C sort -u "$W/$1.gone" -o "$W/$1.gone" || return 1
    LC_ALL=C sort -u "$W/$1.cur" -o "$W/$1.cur" || return 1
    LC_ALL=C sort -u "$W/$1.cur" "$W/$1.gone" > "$W/$1.all" || return 1
}

bounded_dm() {
    local commit="$1" cands="$2" targets="$3" tl rc=0
    [ -s "$cands" ] && [ -s "$targets" ] || return 0
    tl=$(tleft)
    if [ "$tl" -lt 1 ]; then CEIL=1; return 124; fi
    (cd "$S/repo" && HIMMEL_REPO="$ANCHOR" ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" "$tl"} bash "$ANCHOR/scripts/cr/impacted-suites.sh" --direct-match "$commit" --candidates "$cands" --targets "$targets" --strict) || rc=$?
    [ "$rc" -ne 124 ] || CEIL=1
    [ "$rc" -eq 0 ] || [ "$rc" -eq 124 ] || DMERR=1
    return "$rc"
}

dm_bad() {
    [ "$CEIL" -eq 0 ] || { uk ceiling; return 0; }
    [ "$DMERR" -eq 0 ] || { uk scan-failed; return 0; }
    return 1
}

x3_rows() {
    local sd1="$1" sd2="$2" suite rx m1 m2
    : > "$W/x3.hit"
    sg show refs/b:scripts/ci/tree-invariant-suites.txt 2>/dev/null > "$W/x3.rows" || : > "$W/x3.rows"
    if [ "${INTERACTION_REPLAY:-0}" = 1 ] && ! sg cat-file -e refs/b:scripts/ci/interaction-x3-exclusions.txt 2>/dev/null; then
        awk -F'\t' '!/^#/ && NF { print $1 }' "$ANCHOR/scripts/ci/interaction-x3-exclusions.txt" > "$W/x3.excl" || : > "$W/x3.excl"
    else
        sg show refs/b:scripts/ci/interaction-x3-exclusions.txt 2>/dev/null | awk -F'\t' '!/^#/ && NF { print $1 }' > "$W/x3.excl" || : > "$W/x3.excl"
    fi
    while IFS=$'\t' read -r suite rx; do
        case "$suite" in ''|'#'*) continue ;; esac
        [ -n "$rx" ] || continue
        grep -qxF -- "$suite" "$W/x3.excl" && continue
        if grep -qE -e "$rx" "$sd1" && grep -qE -e "$rx" "$sd2"; then printf '%s\n' "$suite" >> "$W/x3.hit"; continue; fi
        for side in "$sd1:$sd2" "$sd2:$sd1"; do
            m1="${side%%:*}" m2="${side##*:}"
            if { grep -qxF -- "$suite" "$m1" || grep -qxF -- scripts/ci/tree-invariant-suites.txt "$m1"; } && grep -qE -e "$rx" "$m2"; then
                printf '%s\n' "$suite" >> "$W/x3.hit"
            fi
        done
    done < "$W/x3.rows"
    LC_ALL=C sort -u "$W/x3.hit" -o "$W/x3.hit"
}

judge_adds() {
    local qid="$1" scope f
    : > "$W/f5"
    [ -n "$qid" ] || return 0
    go_trust_verdict "$(handover_root)" "$qid" "$H" "$ANCHOR" "$PR" > /dev/null 2>&1 || return 0
    scope=$(go_verdict_scope "$ANCHOR" 2>/dev/null) || return 0  # swallow-ok: no verdict scope means no judge additions
    for f in "$(handover_root)/$scope/verdicts/$qid"/*.md; do
        [ -f "$f" ] || continue
        grep -qF "$H" "$f" || continue
        sed -n 's/^interaction-add:[[:space:]]*//p' "$f" | tr -d '\r' >> "$W/f5"
    done
    LC_ALL=C sort -u "$W/f5" -o "$W/f5"
}

provable_reason() {
    local p="$1" row tier cov
    is_js_suite "$p" && { printf 'js-suite'; return; }
    cov=$(bash "$ANCHOR/scripts/handover/suite-coverage.sh" --runner "$ANCHOR/scripts/ci/run-shell-tests.sh" --root "$ANCHOR" "$p" 2>/dev/null) || cov=""  # swallow-ok: no coverage line is not-in-pr-ci, the structural side
    case "$cov" in *"runs in PR CI (cap "[0-9]*"s)") ;; *) printf 'not-in-pr-ci'; return ;; esac
    row=$(sg show refs/b:scripts/ci/suite-durations.tsv 2>/dev/null | awk -F'\t' -v s="$p" '$1 == s { print $2; exit }')  # swallow-ok: a missing row means no row
    [ -n "$row" ] || row=$(sg show refs/h:scripts/ci/suite-durations.tsv 2>/dev/null | awk -F'\t' -v s="$p" '$1 == s { print $2; exit }')  # swallow-ok: a missing row means no row
    case "$row" in ''|*[!0-9]*) ;; *) [ "$row" -le "$INTERACTION_FLOOR_MAX_SECS" ] || { printf 'duration'; return; } ;; esac
    tier=$(sg show refs/b:scripts/ci/suite-tiers.tsv 2>/dev/null | awk -F'\t' -v s="$p" '$1 == s { print $2; exit }')  # swallow-ok: a missing row means no tier
    [ "$tier" != quarantine ] || { printf 'quarantine'; return; }
    return 0
}

RB_ISO='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$'
RB_ST='"queued","in_progress","completed","waiting","requested","pending"'
RB_CONC='"success","failure","cancelled","skipped","timed_out","action_required","neutral","stale","startup_failure"'
RB_POS='(type == "number" and . == floor and . >= 1)'
RB_STATE='((.status | type == "string" and IN('"$RB_ST"')) and ((.conclusion == null and .status != "completed") or (.conclusion | type == "string" and IN('"$RB_CONC"'))))'
RB_RUN_OK='((.id | '"$RB_POS"') and (.run_attempt | '"$RB_POS"') and (.path | type == "string" and length > 0) and (.head_sha | type == "string" and test("^[0-9a-f]{40}$")) and (.event | type == "string" and length > 0) and '"$RB_STATE"' and (.created_at | type == "string" and test("'"$RB_ISO"'")) and (.updated_at | type == "string" and test("'"$RB_ISO"'")) and (.repository | type == "object" and (.full_name | type == "string" and test("^[^/]+/[^/]+$"))))'
RB_JOB_OK='((.id | '"$RB_POS"') and (.name | type == "string" and length > 0) and '"$RB_STATE"')'

rb_nwo() {
    local url
    if [ "${HIMMEL_TEST:-}" = 1 ] && [ -n "${INTERACTION_NWO:-}" ]; then printf '%s' "$INTERACTION_NWO"; return 0; fi
    url=$(ag config --local remote.origin.url 2>/dev/null) || return 1  # swallow-ok: no origin url means no nwo
    case "$url" in
        https://github.com/*|http://github.com/*|git@github.com:*|ssh://git@github.com/*) ;;
        *) return 1 ;;
    esac
    url="${url%.git}"; url="${url#*github.com[:/]}"
    grep -qE '^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$' <<< "$url" || return 1
    printf '%s' "$url"
}

rb_fail() { RB_WHY="$1"; return 1; }

rb_gh() {
    local out="$1" pid left lim n=0
    shift
    left=$((RB_DEADLINE - SECONDS))
    if [ "$left" -lt 1 ]; then RB_WHY="timeout"; return 1; fi
    RB_READS=$((RB_READS + 1))
    lim=$((left * 10))
    "$INTERACTION_GH" "$@" > "$out" 2> /dev/null < /dev/null &
    pid=$!
    while kill -0 "$pid" 2> /dev/null; do
        if [ "$n" -ge "$lim" ]; then
            pkill -TERM -P "$pid" 2> /dev/null || true  # swallow-ok: no child left to end
            kill -TERM "$pid" 2> /dev/null || true  # swallow-ok: the job may have just exited
            n=0
            while kill -0 "$pid" 2> /dev/null && [ "$n" -lt 10 ]; do sleep 0.1; n=$((n + 1)); done
            kill -KILL "$pid" 2> /dev/null || true  # swallow-ok: the job may have just exited
            { wait "$pid"; } 2> /dev/null || true  # swallow-ok: reaping the killed job
            RB_WHY="timeout"
            return 1
        fi
        sleep 0.1
        n=$((n + 1))
    done
    { wait "$pid"; } 2> /dev/null || { RB_WHY=gh-failed; return 1; }
    return 0
}

rb_tick() {
    [ "$SECONDS" -lt "$RB_DEADLINE" ] && return 0
    RB_WHY="timeout"
    return 1
}

rb_read() {
    rb_gh "$@" && return 0
    [ "$RB_WHY" = timeout ] || RB_WHY=gh-failed
    return 1
}

rb_cache_valid() {
    local f="$1" k
    rec_mac_ok "$f" || return 1
    [ "$(rec_field "$f" schema)" = himmel-interaction-ci-base-v1 ] || return 1
    [ "$(rec_field "$f" pr)" = "$PR" ] && [ "$(rec_field "$f" head_sha)" = "$H" ] || return 1
    [ "$(rec_field "$f" run_id)" = "$RB_RID" ] && [ "$(rec_field "$f" run_attempt)" = "$RB_ATT" ] || return 1
    for k in merge_sha ci_base tree_sha; do grep -qE '^[0-9a-f]{40}$' < <(rec_field "$f" "$k") || return 1; done
    grep -qE '^[1-9][0-9]*$' < <(rec_field "$f" plan_job_id) || return 1
    [ "$(rec_field "$f" run_created_at)" = "$RB_CREATED" ]
}

rb_checkout_record() {
    LC_ALL=C sed -e $'1s/^\xef\xbb\xbf//' -e $'s/\r$//' -e $'s/\x1b\\[[0-9;]*[A-Za-z]//g' "$1" | awk '
        !/^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9:.]+Z / { next }
        { sub(/^[^ ]+ /, "") }
        /^##\[group\]Run actions\/checkout@/ { inco = 1; next }
        /^##\[group\]Run / || $0 == "Post job cleanup." { inco = 0; next }
        !inco { next }
        { gsub(/[ \t]+/, " "); sub(/^ /, ""); sub(/ $/, "") }
        /^\* \[new ref\] [0-9a-f]+ -> pull\/[0-9]+\/merge$/ { print "NEW " $0; next }
        /^HEAD is now at [0-9a-f]+ Merge [0-9a-f]+ into [0-9a-f]+$/ { print "HEAD " $0 }'
}

rb_resolve() {
    local d="$W/rb" nwo p total got n newest second conc line pjid="" M="" BC="" TREE="" LTREE cache cts ct nref hnow npr hh pfx
    local t tq
    tq=$(printf '\t')
    command -v jq > /dev/null 2>&1 || { rb_fail jq-missing; return 1; }
    nwo=$(rb_nwo) || { rb_fail no-nwo; return 1; }
    rb_read "$d/p1" api "repos/$nwo/actions/runs?head_sha=$H&event=pull_request&per_page=100&page=1" || return 1
    total=$(jq -r 'if (.total_count | type == "number" and . == floor and . >= 0) then .total_count else empty end' "$d/p1" 2> /dev/null)
    [ -n "$total" ] || { rb_fail inconsistent-enumeration; return 1; }
    [ "$total" -le 300 ] || { rb_fail too-many-runs; return 1; }
    got=$(jq -r '.workflow_runs | length' "$d/p1" 2> /dev/null) || got=""
    case "$got" in ''|*[!0-9]*) rb_fail inconsistent-enumeration; return 1 ;; esac
    p=1 n=$got
    while [ "$n" -ge 100 ] && [ "$got" -lt "$total" ] && [ "$p" -lt 3 ]; do
        p=$((p + 1))
        rb_read "$d/p$p" api "repos/$nwo/actions/runs?head_sha=$H&event=pull_request&per_page=100&page=$p" || return 1
        n=$(jq -r '.workflow_runs | length' "$d/p$p" 2> /dev/null) || n=""
        case "$n" in ''|*[!0-9]*) rb_fail inconsistent-enumeration; return 1 ;; esac
        got=$((got + n))
    done
    jq -s -e --argjson total "$total" '
        all(.[]; (.total_count == $total) and (.workflow_runs | type == "array") and all(.workflow_runs[]; '"$RB_RUN_OK"'))
        and ([.[].workflow_runs[].id] | length == $total and (unique | length) == $total)' "$d"/p[0-9] > /dev/null 2>&1 || { rb_fail inconsistent-enumeration; return 1; }
    if [ "$RB_NO_CACHE" = 1 ]; then
        case "$RB_CUTOFF" in ''|*[!0-9]*|0) rb_fail no-cutoff; return 1 ;; esac
    fi
    jq -s -r --arg h "$H" --arg nwo "$nwo" --argjson cut "$RB_CUTOFF" '.[].workflow_runs[]
        | select((.path | test("/(ci|pr)[.]yml$")) and .head_sha == $h and .event == "pull_request" and (.repository.full_name | ascii_downcase) == ($nwo | ascii_downcase) and ($cut == 0 or (.created_at | fromdateiso8601) < $cut))
        | [.id, .run_attempt, .updated_at, .created_at, (if $cut > 0 and (.updated_at | fromdateiso8601) > $cut then "in_progress" else .status end), (.conclusion // "-")] | @tsv' "$d"/p[0-9] > "$d/eligible.tsv" 2> /dev/null || { rb_fail inconsistent-enumeration; return 1; }
    [ -s "$d/eligible.tsv" ] || { rb_fail no-completed-run; return 1; }
    if awk -F'\t' '$5 != "completed" { f = 1 } END { exit !f }' "$d/eligible.tsv"; then rb_fail run-in-progress; return 1; fi
    LC_ALL=C sort -t "$tq" -k3,3r "$d/eligible.tsv" > "$d/sorted.tsv"
    newest=$(sed -n 1p "$d/sorted.tsv"); second=$(sed -n 2p "$d/sorted.tsv")
    if [ -n "$second" ] && [ "$(printf '%s' "$newest" | cut -f3)" = "$(printf '%s' "$second" | cut -f3)" ]; then rb_fail ambiguous-newest-run; return 1; fi
    conc=$(printf '%s' "$newest" | cut -f6)
    [ "$conc" = success ] || { rb_fail newest-run-not-green; return 1; }
    RB_RID=$(printf '%s' "$newest" | cut -f1); RB_ATT=$(printf '%s' "$newest" | cut -f2); RB_CREATED=$(printf '%s' "$newest" | cut -f4)
    cache="$(rec_dir)/ci-base/$PR.$H.$RB_RID.$RB_ATT"
    RB_NEED_CACHE=0
    if [ "$RB_NO_CACHE" != 1 ] && [ -f "$cache" ] && [ ! -L "$cache" ] && rb_cache_valid "$cache"; then
        pjid=$(rec_field "$cache" plan_job_id); M=$(rec_field "$cache" merge_sha); BC=$(rec_field "$cache" ci_base); TREE=$(rec_field "$cache" tree_sha)
    else
        rb_read "$d/jobs" api "repos/$nwo/actions/runs/$RB_RID/attempts/$RB_ATT/jobs?per_page=100" || return 1
        jq -e '(.total_count | type == "number" and . == floor and . >= 0) and (.jobs | type == "array") and all(.jobs[]; '"$RB_JOB_OK"')
            and ((.jobs | length) == .total_count) and (([.jobs[].id] | unique | length) == (.jobs | length))' "$d/jobs" > /dev/null 2>&1 || { rb_fail inconsistent-jobs; return 1; }
        n=$(jq -r '[.jobs[] | select(.name == "plan")] | length' "$d/jobs")
        [ "$n" -ne 0 ] || { rb_fail no-plan-job; return 1; }
        [ "$n" -eq 1 ] || { rb_fail ambiguous-plan-job; return 1; }
        line=$(jq -r '.jobs[] | select(.name == "plan") | [.id, .status, (.conclusion // "-")] | @tsv' "$d/jobs")
        pjid=$(printf '%s' "$line" | cut -f1)
        [ "$(printf '%s' "$line" | cut -f2)" = completed ] && [ "$(printf '%s' "$line" | cut -f3)" = success ] || { rb_fail plan-not-success; return 1; }
        if ! rb_gh "$d/log" api "repos/$nwo/actions/jobs/$pjid/logs" --allow-escape-sequences; then
            [ "$RB_WHY" = timeout ] || RB_WHY=log-unavailable
            return 1
        fi
        [ -s "$d/log" ] || { rb_fail log-unavailable; return 1; }
        rb_checkout_record "$d/log" > "$d/checkout.rec" || { rb_fail no-checkout-record; return 1; }
        nref=$(grep -c '^NEW ' "$d/checkout.rec") || nref=0
        hnow=$(grep -c '^HEAD ' "$d/checkout.rec") || hnow=0
        if [ "$nref" -gt 1 ] || [ "$hnow" -gt 1 ]; then rb_fail ambiguous-checkout-record; return 1; fi
        if [ "$nref" -eq 0 ] || [ "$hnow" -eq 0 ]; then rb_fail no-checkout-record; return 1; fi
        M=$(sed -n 's/^NEW \* \[new ref\] \([0-9a-f]*\) -> pull\/[0-9]*\/merge$/\1/p' "$d/checkout.rec")
        npr=$(sed -n 's/^NEW .* -> pull\/\([0-9]*\)\/merge$/\1/p' "$d/checkout.rec")
        pfx=$(sed -n 's/^HEAD HEAD is now at \([0-9a-f]*\) Merge .*/\1/p' "$d/checkout.rec")
        hh=$(sed -n 's/^HEAD HEAD is now at [0-9a-f]* Merge \([0-9a-f]*\) into .*/\1/p' "$d/checkout.rec")
        BC=$(sed -n 's/^HEAD HEAD is now at [0-9a-f]* Merge [0-9a-f]* into \([0-9a-f]*\)$/\1/p' "$d/checkout.rec")
        [ "$npr" = "$PR" ] || { rb_fail pr-mismatch; return 1; }
        [ "${#M}" -eq 40 ] && [ "${#hh}" -eq 40 ] && [ "${#BC}" -eq 40 ] && [ "$hh" = "$H" ] || { rb_fail head-mismatch; return 1; }
        case "$M" in "$pfx"*) ;; *) rb_fail merge-object-mismatch; return 1 ;; esac
        if ! rb_gh "$d/commit" api "repos/$nwo/git/commits/$M"; then
            [ "$RB_WHY" = timeout ] || RB_WHY=merge-object-unavailable
            return 1
        fi
        jq -e --arg m "$M" '(.sha == $m) and (.tree.sha | type == "string" and test("^[0-9a-f]{40}$")) and (.parents | type == "array")' "$d/commit" > /dev/null 2>&1 || { rb_fail merge-object-unavailable; return 1; }
        jq -e --arg b "$BC" --arg h "$H" '[.parents[].sha] == [$b, $h]' "$d/commit" > /dev/null 2>&1 || { rb_fail merge-object-mismatch; return 1; }
        TREE=$(jq -r '.tree.sha' "$d/commit")
        [ "$RB_NO_CACHE" = 1 ] || RB_NEED_CACHE=1
    fi
    rb_tick || return 1
    sg cat-file -e "$BC^{commit}" 2> /dev/null || { rb_fail not-ancestor; return 1; }
    LTREE=$(sg merge-tree --write-tree --no-messages "$BC" "$H" 2> /dev/null) || { rb_fail tree-mismatch; return 1; }
    [ "$LTREE" = "$TREE" ] || { rb_fail tree-mismatch; return 1; }
    if [ "$RB_NEED_CACHE" = 1 ]; then
        t=$(printf 'schema=himmel-interaction-ci-base-v1\npr=%s\nhead_sha=%s\nrun_id=%s\nrun_attempt=%s\nrun_created_at=%s\nplan_job_id=%s\nmerge_sha=%s\nci_base=%s\ntree_sha=%s' "$PR" "$H" "$RB_RID" "$RB_ATT" "$RB_CREATED" "$pjid" "$M" "$BC" "$TREE")
        record_write "$cache" "$t" || true  # swallow-ok: an unwritable cache only costs the next resolution its API reads
    fi
    rb_tick || return 1
    sg merge-base --is-ancestor "$BC" "$B" 2> /dev/null || { rb_fail not-ancestor; return 1; }
    LTREE=$(sg rev-list --first-parent "$B" 2> /dev/null | grep -xF -- "$BC")
    [ -n "$LTREE" ] || { rb_fail not-first-parent; return 1; }
    sg merge-base --is-ancestor "$A" "$BC" 2> /dev/null || { rb_fail not-ancestor; return 1; }
    cts=$(printf '"%s"' "$RB_CREATED" | jq -r 'fromdateiso8601' 2> /dev/null) || cts=""
    ct=$(sg log -1 --format=%ct "$BC" 2> /dev/null) || ct=""
    case "$cts$ct" in ''|*[!0-9]*) rb_fail claim-after-run; return 1 ;; esac
    [ "$ct" -le "$cts" ] || { rb_fail claim-after-run; return 1; }
    rb_tick || return 1
    RB_BC="$BC"
    return 0
}

resolve_b0() {
    local t0=$SECONDS
    RB_WHY="" RB_RID="" RB_ATT="" RB_CREATED="" RB_BC=""
    RB_DEADLINE=$((SECONDS + RB_MAX_SECS))
    if mkdir -p "$W/rb" && rb_resolve; then
        B0="$RB_BC" B0_SOURCE=ci CI_BASE="$RB_BC" CI_RUN="$RB_RID.$RB_ATT"
    else
        [ -n "$RB_WHY" ] || RB_WHY=scratch
        B0="$A" B0_SOURCE="merge-base:$RB_WHY" CI_BASE="unresolved:$RB_WHY" CI_RUN=-
    fi
    CI_SECS=$((SECONDS - t0))
}

edge_list() {
    local n out
    n=$(grep -c . "$1") || n=0
    out=$(head -n 10 "$1" | paste -sd, -)  # read-sink-ok: callers pass only the helper's own scratch lists
    [ "$n" -le 10 ] || out="$out,+$((n - 10))"
    printf '%s' "$out"
}

classify_core() {
    local since="$1" judge="$2" n1 n2 n3 f
    CLASS="" REASON="" EDGES="" FLOOR="" PROVABLE="" RTOUCH="" CEIL=0 T="" TP="" X1P="" X2P="" X3S=""
    B0_SOURCE="" CI_BASE="-" CI_RUN="-" CI_SECS=0 A="" B="" B0=""
    H=$(sg rev-parse --verify -q refs/h) || { uk fetch; return 1; }
    [ "$H" = "$HEAD_ARG" ] || { uk fetch; return 1; }
    B=$(sg rev-parse --verify -q refs/b) || { uk fetch; return 1; }
    [ "$ST_PRIMARY" -ne 1 ] || st_stall in-classify
    r_set || { uk missing-object; return 1; }
    if [ "${INTERACTION_REPLAY:-0}" != 1 ] && wiring_stale; then uk anchor-stale; return 1; fi
    DEADLINE=$((SECONDS + CLASSIFY_LIMIT))
    A=$(sg merge-base "$B" "$H" 2>/dev/null) || { uk missing-object; return 1; }  # swallow-ok: failure is UNKNOWN missing-object
    case "$since" in
        ""|ci) resolve_b0 ;;
        merge-base) B0="$A" B0_SOURCE="merge-base:requested" ;;
        *) B0="$since" B0_SOURCE=explicit ;;
    esac
    DEADLINE=$((SECONDS + CLASSIFY_LIMIT))
    sg cat-file -e "$B0^{commit}" 2>/dev/null || { uk missing-object; return 1; }
    if [ "$B" = "$B0" ] || sg diff --quiet "$B0" "$B" 2>/dev/null; then CLASS=NONE; return 0; fi
    T=$(sg merge-tree --write-tree --no-messages refs/b refs/h 2>/dev/null)  # swallow-ok: the exit code is branched on below
    case $? in
        0) ;;
        1) CLASS=CONFLICT; return 0 ;;
        *) uk missing-object; return 1 ;;
    esac
    TP=$(sg -c user.name=interaction -c user.email=interaction@localhost commit-tree "$T" -p refs/b -p refs/h -m combined 2>/dev/null) || { uk missing-object; return 1; }  # swallow-ok: failure is UNKNOWN missing-object
    parse_delta dh "$A" "$H" || { uk missing-object; return 1; }
    parse_delta db "$B0" "$B" || { uk missing-object; return 1; }
    DMERR=0
    LC_ALL=C comm -12 "$W/dh.all" "$W/db.all" > "$W/x1"
    n1=$(wc -l < "$W/x1" | tr -d ' ')
    : > "$W/x2.pairs"
    {
        grep -vxF -f "$W/dh.gone" "$W/dh.cur" 2>/dev/null || cat "$W/dh.cur"
    } > "$W/dh.live"
    {
        grep -vxF -f "$W/db.gone" "$W/db.cur" 2>/dev/null || cat "$W/db.cur"
    } > "$W/db.live"
    bounded_dm "$TP" "$W/dh.cur" "$W/db.all" >> "$W/x2.pairs" 2>/dev/null; ! dm_bad || return 1
    bounded_dm "$TP" "$W/db.cur" "$W/dh.all" >> "$W/x2.pairs" 2>/dev/null; ! dm_bad || return 1
    bounded_dm "$A" "$W/dh.gone" "$W/db.all" >> "$W/x2.pairs" 2>/dev/null; ! dm_bad || return 1
    bounded_dm "$B0" "$W/db.gone" "$W/dh.all" >> "$W/x2.pairs" 2>/dev/null; ! dm_bad || return 1
    X2_SRC_RE="$X2_SRC_RE" awk -F'\t' '$1 ~ ENVIRON["X2_SRC_RE"]' "$W/x2.pairs" | LC_ALL=C sort -u > "$W/x2.code"
    mv "$W/x2.code" "$W/x2.pairs"
    n2=$(wc -l < "$W/x2.pairs" | tr -d ' ')
    x3_rows "$W/dh.all" "$W/db.all"
    n3=$(wc -l < "$W/x3.hit" | tr -d ' ')
    EDGES="X1:$n1,X2:$n2,X3:$n3"
    if [ "$((n1 + n2 + n3))" -eq 0 ]; then CLASS=DISJOINT; return 0; fi
    CLASS=INTERACTION
    X1P=$(edge_list "$W/x1")
    tr '\t' '>' < "$W/x2.pairs" > "$W/x2.fmt"
    X2P=$(edge_list "$W/x2.fmt")
    X3S=$(edge_list "$W/x3.hit")
    sg ls-tree -r --name-only "$TP" > "$W/tp.tree"
    grep -E "$SUITE_RE" "$W/tp.tree" > "$W/tp.suites" || : > "$W/tp.suites"
    : > "$W/floor.raw"
    grep -E "$SUITE_RE" "$W/x1" >> "$W/floor.raw" || true
    awk -F'\t' '{ print $1 }' "$W/x2.pairs" | grep -E "$SUITE_RE" >> "$W/floor.raw" || true
    cat "$W/x3.hit" >> "$W/floor.raw"
    { cat "$W/x1"; awk -F'\t' '{ print $1 }' "$W/x2.pairs" | { grep -vE "$SUITE_RE" || true; }; } | LC_ALL=C sort -u > "$W/f2.targets"
    if [ -s "$W/f2.targets" ]; then
        : > "$W/f2.out" || { uk scan-failed; return 1; }
        bounded_dm "$TP" "$W/tp.suites" "$W/f2.targets" > "$W/f2.out" 2>/dev/null
        ! dm_bad || return 1
        awk -F'\t' '{ print $1 }' "$W/f2.out" >> "$W/floor.raw"
    fi
    judge_adds "$judge"
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        case "$f" in *[!A-Za-z0-9_./+@-]*) continue ;; esac
        is_suite "$f" && printf '%s\n' "$f" >> "$W/floor.raw"
    done < "$W/f5"
    LC_ALL=C sort -u "$W/floor.raw" | while IFS= read -r f; do
        [ -n "$f" ] && grep -qxF -- "$f" "$W/tp.tree" && printf '%s\n' "$f"
    done > "$W/floor"
    FLOOR=$(paste -sd, "$W/floor")
    RTOUCH=$(LC_ALL=C comm -12 "$W/r.set" "$W/dh.all" | head -n 1)
    PROVABLE=yes
    if [ -n "$RTOUCH" ]; then
        PROVABLE="no:runner-set-changed:$RTOUCH"
    else
        while IFS= read -r f; do
            [ -n "$f" ] || continue
            REASON_P=$(provable_reason "$f")
            if [ -n "$REASON_P" ]; then PROVABLE="no:floor-not-provable:$f:$REASON_P"; break; fi
        done < "$W/floor"
    fi
    return 0
}

classify_disposition() {
    case "$CLASS" in
        NONE|DISJOINT) printf 'unrelated' ;;
        INTERACTION) printf 'needs-proof' ;;
        CONFLICT) printf 'conflict' ;;
        *) printf 'unproven:%s' "$REASON" ;;
    esac
}

classify_print() {
    printf 'class=%s\n' "$CLASS"
    printf 'head=%s\nbase=%s\nmerge_base=%s\nb0=%s\n' "$H" "$B" "$A" "$B0"
    printf 'b0_source=%s\nci_base=%s\nci_run=%s\nci_base_secs=%s\n' "${B0_SOURCE:--}" "${CI_BASE:--}" "${CI_RUN:--}" "$CI_SECS"
    printf 'disposition=%s\n' "$(classify_disposition)"
    [ -z "$REASON" ] || printf 'reason=%s\n' "$REASON"
    case "$CLASS" in
        INTERACTION)
            printf 'edges=%s\nx1_paths=%s\nx2_pairs=%s\nx3_suites=%s\nfloor=%s\nfloor_provable=%s\ncombined_tree=%s\ncombined_commit=%s\n' "$EDGES" "$X1P" "$X2P" "$X3S" "$FLOOR" "$PROVABLE" "$T" "$TP" ;;
        DISJOINT)
            printf 'edges=%s\nfloor=\n' "$EDGES" ;;
    esac
    printf 'classify_secs=%s\n' "$CSECS"
}

classify_exit() {
    case "$CLASS" in
        UNKNOWN) return 2 ;;
        CONFLICT) return 5 ;;
        *) return 0 ;;
    esac
}

prepare() {
    PR="$1" HEAD_ARG="$2"
    case "$PR" in ''|*[!0-9]*) echo "current-base-interaction: <pr> must be a number" >&2; exit 2 ;; esac
    case "$HEAD_ARG" in *[!0-9a-f]*|'') echo "current-base-interaction: <head> must be a 40-hex sha" >&2; exit 2 ;; esac
    [ "${#HEAD_ARG}" -eq 40 ] || { echo "current-base-interaction: <head> must be a 40-hex sha" >&2; exit 2; }
}

run_classify() {
    local since="$1" judge="$2" t0=$SECONDS
    CSECS=0
    scratch_init || { CLASS=UNKNOWN; REASON=fetch; return 1; }
    if ! scratch_fetch "$PR"; then CLASS=UNKNOWN REASON=fetch; return 1; fi
    if [ -n "$since" ] && [ "$since" != ci ] && [ "$since" != merge-base ] && ! sg cat-file -e "$since^{commit}" 2>/dev/null; then
        GIT_TERMINAL_PROMPT=0 ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" 120} env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE git -C "$S/repo" -c core.hooksPath=/dev/null fetch -q --no-tags "$(ag config --local remote.origin.url)" "$since" > /dev/null 2>&1 || true  # swallow-ok: a failed top-up fetch surfaces as a missing object later
    fi
    [ "$ST_ACTIVE" -ne 1 ] || st_pre_classify
    CLASSIFIED=1 ST_PRIMARY=1
    classify_core "$since" "$judge" || true
    ST_PRIMARY=0
    CSECS=$((SECONDS - t0))
    [ "$ST_ACTIVE" -ne 1 ] || st_post_classify
    return 0
}

hroot() { handover_root 2>/dev/null; }
rec_dir() { printf '%s/.locks/interaction' "$(hroot)"; }

classifier_id() {
    { cat "$SELF"; (cd "$ANCHOR" && HIMMEL_REPO="$ANCHOR" bash "$ANCHOR/scripts/cr/impacted-suites.sh" --lister-id 2>/dev/null) || printf 'lister-unavailable'; } | sha256_stdin
}

rec_mac_ok() {
    local f="$1" body got want
    [ -f "$f" ] && [ ! -L "$f" ] || return 1
    got=$(sed -n 's/^mac=//p' "$f" | tail -n 1)
    body=$(sed '/^mac=/d' "$f")
    want=$(go_msg_mac himmel-interaction-v1 "$body") || return 1
    [ -n "$got" ] && [ "$got" = "$want" ]
}
rec_field() { sed -n "s/^$2=//p" "$1" | head -n 1; }

floor_sha() { LC_ALL=C sort "$W/floor" | sha256_stdin; }

rec_core() {
    local f="$1" base="$2" judge="${3:--}" want="$4" sch
    rec_mac_ok "$f" || return 1
    sch=$(rec_field "$f" schema)
    case "$want:$sch" in
        v3:himmel-interaction-proof-v3|any:himmel-interaction-proof-v3|any:himmel-interaction-proof-v2) ;;
        *) return 1 ;;
    esac
    [ "$(rec_field "$f" head_sha)" = "$H" ] && [ "$(rec_field "$f" pr)" = "$PR" ] || return 1
    [ "$(rec_field "$f" base_sha)" = "$base" ] || return 1
    [ "$(rec_field "$f" judge_qid)" = "$judge" ] || return 1
    [ -n "$CID" ] || CID=$(classifier_id) || return 1
    [ "$(rec_field "$f" classifier_id)" = "$CID" ]
}

rec_explicit() { rec_core "$1" "$2" "${3:--}" any && [ "$(rec_field "$1" result)" = PASS ]; }

rec_fresh() {
    local f="$1" judge="${2:--}"
    rec_core "$f" "$B" "$judge" v3 || return 1
    [ "$(rec_field "$f" b0)" = "$B0" ] || return 1
    [ "$(rec_field "$f" combined_tree_sha)" = "$T" ] || return 1
    [ "$(rec_field "$f" floor_sha256)" = "$(floor_sha)" ]
}

rec_carried() {
    local f="$1" judge="${2:--}" b1 rb0 s rfl
    b1=$(rec_field "$f" base_sha)
    [ -n "$b1" ] && [ "$b1" != "$B" ] || return 1
    rec_core "$f" "$b1" "$judge" v3 && [ "$(rec_field "$f" result)" = PASS ] || return 1
    sg cat-file -e "$b1^{commit}" 2>/dev/null && sg merge-base --is-ancestor "$b1" "$B" 2>/dev/null || return 1
    rb0=$(rec_field "$f" b0)
    grep -qE '^[0-9a-f]{40}$' <<< "$rb0" || return 1
    if [ "$rb0" != "$B0" ]; then
        sg cat-file -e "$rb0^{commit}" 2>/dev/null && sg merge-base --is-ancestor "$rb0" "$B0" 2>/dev/null || return 1
    fi
    rfl=",$(rec_field "$f" floor),"
    while IFS= read -r s; do
        [ -n "$s" ] || continue
        case "$rfl" in *",$s,"*) ;; *) return 1 ;; esac
    done < "$W/floor"
    carry_disjoint "$b1"
}

caller_refused() {
    local relay
    chief_worker && return 0
    relay=$(printf '%s' "${HIMMEL_CONSOLE_RELAY:-}" | LC_ALL=C tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')
    case "$relay" in ''|0|false|off|no) return 1 ;; esac
    return 0
}

suite_in_side() { grep -q . < <(sg ls-tree "$1" -- "$2" 2>/dev/null); }

run_inv() {
    local label="$1" commit="$2" list="$3" wait="$4" budget="$5" ct="$6" dir="$LOGDIR/$1" locks
    mkdir -p "$dir/fail" || return 1
    [ -z "${INTERACTION_TEST_CANARY_TIMEOUT:-}" ] || ct="$INTERACTION_TEST_CANARY_TIMEOUT"
    locks="$HOME/.himmel/locks/fast-local"
    sg checkout -q -f --detach "$commit" > /dev/null 2>&1 && sg clean -fdxq > /dev/null 2>&1 || return 1
    (
        cd "$S/repo" || exit 2
        unset SUITE_STOP_ON_FAIL SUITE_IMPACTED_FROM_BASE
        INTERACTION_INVOCATION="$label" HOME_CANARY_REQUIRE_WITNESS=1 HOME_CANARY_STATUS_FILE="$dir/status" HOME_CANARY_TIMEOUT="$ct" \
            SUITE_JOBS=2 SUITE_TIMEOUT="$SUITE_CAP" SUITE_MANIFEST="$dir/manifest" FAIL_LOG_DIR="$dir/fail" SUITE_LOCK_DIR="$locks" \
            SUITE_LOCK_WAIT="$wait" SUITE_RUN_BUDGET="$budget" \
            bash "$ANCHOR/scripts/ci/home-canary.sh" --runner "$S/repo/scripts/ci/run-shell-tests.sh" --only-list "$list" . > "$dir/log" 2>&1
    )
    return 0
}

inv_overall() {
    local dir="$1" rc to v
    [ -f "$dir/status" ] || { printf 'unrun:canary-setup'; return; }
    rc=$(sed -n 's/^runner_rc=//p' "$dir/status")
    to=$(sed -n 's/^runner_timeout=//p' "$dir/status")
    v=$(sed -n 's/^verdict=//p' "$dir/status")
    if [ "$to" = 1 ] && ! grep -qx '== Summary ==' "$dir/log"; then printf 'unrun:canary-timeout'; return; fi
    case "$rc" in
        0|1) ;;
        *) printf 'refused:runner-rc-%s' "$rc"; return ;;
    esac
    if [ "$rc" = 0 ] && [ "$v" = fail ]; then
        if [ "$(sed -n 's/^env_read=//p' "$dir/status")" = 1 ]; then printf 'canary:env-read'
        elif [ "$(sed -n 's/^token_in_output=//p' "$dir/status")" = 1 ]; then printf 'canary:honeytoken'
        elif [ "$(sed -n 's/^env_read=//p' "$dir/status")" = gone ]; then printf 'canary:env-gone'
        elif [ "$(sed -n 's/^witness=//p' "$dir/status")" = missing ]; then printf 'canary:witness-missing'
        else printf 'canary:account-home'; fi
        return
    fi
    printf 'ok'
}

suite_state() {
    local dir="$1" s="$2" esc mline mrc skipped
    esc=$(printf '%s' "$s" | sed 's/[.[\*^$+?(){}|]/\\&/g')
    mline=$(grep -E "^(ran [0-9]+|skip|unrun|notfound) ${esc}\$" "$dir/manifest" 2>/dev/null | head -n 1)  # swallow-ok: no manifest line is the unrun branch
    mrc=$(printf '%s\n' "$mline" | sed -n 's/^ran \([0-9]*\) .*/\1/p')
    if grep -qE "^CAP-ALERT (\./)?${esc}( |\$)" "$dir/log" || grep -qE "(^|[^A-Za-z0-9_/.-])(\./)?${esc}( |\$)" "$dir/fail/cap-alerts.txt" 2>/dev/null \
        || grep -qE "^\[NO-RETRY\] (\./)?${esc} .*exceeded its [0-9]+s cap" "$dir/log" || grep -qE "^CAP-FAIL (\./)?${esc}( |\$)" "$dir/log" \
        || { [ "$mrc" = 124 ] && ! grep -qE "^\[FLAKE\] (\./)?${esc}( |\$)" "$dir/log"; }; then
        printf 'timeout'; return
    fi
    if grep -qE "^\[FLAKE\] (\./)?${esc}( |\$)" "$dir/log" || grep -qF -- "$s" "$dir/fail/flake-ledger.jsonl" 2>/dev/null; then printf 'flaky'; return; fi
    case "$mline" in
        skip\ *) printf 'env'; return ;;
        'ran 0 '*)
            if [ -f "$dir/fail/skip-passes.txt" ]; then
                grep -qxF -- "$s" "$dir/fail/skip-passes.txt" && { printf 'env'; return; }
            else
                skipped=$(sed -n 's/.*skipped=\([0-9][0-9]*\).*/\1/p' "$dir/log" | tail -n 1)
                case "$skipped" in ''|0) ;; *) printf 'env'; return ;; esac
            fi
            printf 'pass'; return ;;
        'ran '*) printf 'fail:%s' "$mrc"; return ;;
    esac
    printf 'unrun'
}

suite_secs() {
    local s="$2" esc
    esc=$(printf '%s' "$s" | sed 's/[.[\*^$+?(){}|]/\\&/g')
    sed -n "s/^\\[[A-Z]*\\] ${esc} .*(\\([0-9]*\\)s.*/\\1/p" "$1/log" 2>/dev/null | head -n 1
}

record_write() {
    local rec="$1" body="$2" mac
    [ ! -L "$rec" ] || return 1
    mac=$(go_msg_mac himmel-interaction-v1 "$body") || return 1
    mkdir -p "$(dirname "$rec")" || return 1
    ( umask 077; printf '%s\nmac=%s\n' "$body" "$mac" | atomic_write "$rec" ) || return 1
    chmod 600 "$rec" 2>/dev/null || true
}

prior_flaky() {
    local rec="$1" s="$2"
    rec_mac_ok "$rec" || return 1
    grep -q "^suite=$s .* status=flaky " "$rec"
}

FLOOR_CAP_SUITES=10
FLOOR_CAP_SECS=120

floor_over_budget() {
    local s
    FLOOR_N=$(grep -c . "$W/floor" 2>/dev/null) || FLOOR_N=0  # swallow-ok: an unreadable floor counts zero and is judged empty above
    FLOOR_EST=0
    while IFS= read -r s; do
        [ -n "$s" ] || continue
        FLOOR_EST=$((FLOOR_EST + $(dur_secs "$s")))
    done < "$W/floor"
    [ "$FLOOR_N" -gt "$FLOOR_CAP_SUITES" ] || [ "$FLOOR_EST" -gt "$FLOOR_CAP_SECS" ]
}

exec_floor() {
    local s dir ov hov bov st_final ctlh ctlb rcv secs any_fail any_retry any_env any_struct
    : > "$W/suites.out"
    res="" kind="-" reason="-"
    if [ ! -s "$W/floor" ] && [ "$PROVABLE" = yes ]; then
        res=PASS
    elif floor_over_budget; then
        res=BLOCKED kind=budget reason="floor-over-budget:${FLOOR_N}-suites-${FLOOR_EST}s"
        while IFS= read -r s; do
            printf 'suite=%s rc=- secs=0 status=unrun ctl_head=- ctl_base=- log=-\n' "$s" >> "$W/suites.out"
        done < "$W/floor"
    elif [ "$PROVABLE" != yes ]; then
        res=BLOCKED kind=structural reason="${PROVABLE#no:}"
        while IFS= read -r s; do
            printf 'suite=%s rc=- secs=0 status=unrun ctl_head=- ctl_base=- log=-\n' "$s" >> "$W/suites.out"
        done < "$W/floor"
    else
        run_inv tprime "$TP" "$W/floor" 300 300 660
        dir="$LOGDIR/tprime"
        ov=$(inv_overall "$dir")
        : > "$W/t.status"
        while IFS= read -r s; do
            case "$ov" in
                ok) st_final=$(suite_state "$dir" "$s") ;;
                refused:*) st_final=refused ;;
                *) st_final=unrun ;;
            esac
            printf '%s\t%s\n' "$s" "$st_final" >> "$W/t.status"
        done < "$W/floor"
        : > "$W/h.list"; : > "$W/hc.status"
        while IFS=$'\t' read -r s st_final; do
            case "$st_final" in fail:*) ;; *) continue ;; esac
            suite_in_side "$H" "$s" && printf '%s\n' "$s" >> "$W/h.list"
        done < "$W/t.status"
        if [ -s "$W/h.list" ]; then
            run_inv head "$H" "$W/h.list" 120 120 300
            hov=$(inv_overall "$LOGDIR/head")
            while IFS= read -r s; do
                case "$hov" in
                    ok) st_final=$(suite_state "$LOGDIR/head" "$s") ;;
                    refused:*) st_final=refused ;;
                    *) st_final=unrun ;;
                esac
                printf '%s\t%s\n' "$s" "${st_final%%:*}" >> "$W/hc.status"
            done < "$W/h.list"
        fi
        : > "$W/b.list"; : > "$W/bc.status"
        while IFS=$'\t' read -r s st_final; do
            case "$st_final" in fail:*) ;; *) continue ;; esac
            ctlh=$(awk -F'\t' -v s="$s" '$1 == s { print $2 }' "$W/hc.status")
            case "$ctlh" in ''|pass) ;; *) continue ;; esac
            suite_in_side "$B" "$s" && printf '%s\n' "$s" >> "$W/b.list"
        done < "$W/t.status"
        if [ -s "$W/b.list" ]; then
            run_inv base "$B" "$W/b.list" 120 120 300
            bov=$(inv_overall "$LOGDIR/base")
            while IFS= read -r s; do
                case "$bov" in
                    ok) st_final=$(suite_state "$LOGDIR/base" "$s") ;;
                    refused:*) st_final=refused ;;
                    *) st_final=unrun ;;
                esac
                printf '%s\t%s\n' "$s" "${st_final%%:*}" >> "$W/bc.status"
            done < "$W/b.list"
        fi
        any_fail=0 any_retry=0 any_env=0 any_struct=0
        case "$ov" in canary:*) any_struct=1; reason="$ov" ;; refused:*) any_retry=1; reason="${ov#refused:}" ;; unrun:*) any_retry=1; reason="${ov#unrun:}" ;; esac
        while IFS=$'\t' read -r s st_final; do
            ctlh=$(awk -F'\t' -v s="$s" '$1 == s { print $2 }' "$W/hc.status"); [ -n "$ctlh" ] || ctlh=-
            ctlb=$(awk -F'\t' -v s="$s" '$1 == s { print $2 }' "$W/bc.status"); [ -n "$ctlb" ] || ctlb=-
            rcv=-; case "$st_final" in fail:*) rcv="${st_final#fail:}" ;; pass) rcv=0 ;; esac
            case "$ov" in canary:*) st_final=pass ;; esac
            case "$st_final" in
                fail:*)
                    case "$ctlh" in
                        unrun|refused) st_final=$ctlh ;;
                        timeout|flaky) st_final=$ctlh ;;
                        fail|env) st_final="env" ;;
                        *)
                            case "$ctlb" in
                                unrun|refused|timeout|flaky) st_final=$ctlb ;;
                                fail|env) st_final="env" ;;
                                *) st_final=fail ;;
                            esac ;;
                    esac ;;
            esac
            if [ "$st_final" = flaky ] && prior_flaky "$rec" "$s"; then st_final="timeout"; fi
            case "$st_final" in
                fail) any_fail=1 ;;
                unrun|refused|flaky) any_retry=1; [ -n "$reason" ] && [ "$reason" != "-" ] || reason="$st_final:$s" ;;
                env) any_env=1; [ -n "$reason" ] && [ "$reason" != "-" ] || reason="env:$s" ;;
                timeout) any_struct=1; [ -n "$reason" ] && [ "$reason" != "-" ] || reason="timeout:$s" ;;
            esac
            secs=$(suite_secs "$dir" "$s"); : "${secs:=0}"
            printf 'suite=%s rc=%s secs=%s status=%s ctl_head=%s ctl_base=%s log=%s\n' "$s" "$rcv" "$secs" "$st_final" "$ctlh" "$ctlb" "$dir/log" >> "$W/suites.out"
        done < "$W/t.status"
        if [ "$any_fail" -eq 1 ]; then res=FAIL kind=- reason=-
        elif [ "$any_retry" -eq 1 ]; then res=BLOCKED kind=retry
        elif [ "$any_env" -eq 1 ]; then res=BLOCKED kind=env
        elif [ "$any_struct" -eq 1 ]; then res=BLOCKED kind=structural
        else res=PASS kind=- reason=-; fi
    fi
}

cmd_prove() {
    local judge="" pr="$1" head="$2" rec runid cid fsha n=0 res kind reason lines rcs body
    shift 2
    while [ "$#" -gt 0 ]; do
        case "$1" in --judge) judge="${2:-}"; shift 2 || exit 2 ;; *) echo "current-base-interaction: unknown argument $1" >&2; exit 2 ;; esac
    done
    caller_refused && { echo "current-base-interaction: prove is chief-only - a chief-spawned worker or relay never produces combined proof" >&2; exit 3; }
    prepare "$pr" "$head"
    run_classify "" "$judge" || true
    case "$CLASS" in
        INTERACTION) ;;
        *) classify_print; classify_exit; exit $? ;;
    esac
    cid=$(classifier_id) || exit 2
    fsha=$(floor_sha) || exit 2
    rec="$(rec_dir)/$PR.$H.$B"
    runid="$(date -u +%Y%m%dT%H%M%SZ).$$"
    LOGDIR="$(rec_dir)/logs/$PR.$H.$B/$runid"
    mkdir -p "$LOGDIR" || exit 2
    exec_floor
    [ -n "$reason" ] || reason=-
    lines=$(cat "$W/suites.out")
    rcs=$(awk '{ for (i = 1; i <= NF; i++) if (index($i, "rc=") == 1) printf "%s%s", (n++ ? "," : ""), substr($i, 4) }' "$W/suites.out")
    n=$(wc -l < "$W/suites.out" | tr -d ' ')
    body=$(printf 'schema=himmel-interaction-proof-v3\nb0=%s\nb0_source=%s\nci_run=%s\npr=%s\nhead_sha=%s\nbase_sha=%s\nmerge_base=%s\ncombined_tree_sha=%s\ncombined_commit_sha=%s\nclass=INTERACTION\nedges=%s\nfloor=%s\nfloor_sha256=%s\njudge_qid=%s\n%s\nsuites_run=%s\nexit_codes=%s\nresult=%s\nkind=%s\nreason=%s\nclassifier_id=%s\nrunner=current-base-interaction.sh@%s\nsigner=chief\nfamily=%s\nat=%s' \
        "$B0" "$B0_SOURCE" "$CI_RUN" "$PR" "$H" "$B" "$A" "$T" "$TP" "$EDGES" "$FLOOR" "$fsha" "${judge:--}" "$lines" "$n" "$rcs" "$res" "$kind" "$reason" "$cid" "$(ag rev-parse HEAD 2>/dev/null)" "${HIMMEL_VERDICT_MODEL:-unknown}" "$(date -u +%Y-%m-%dT%H:%M:%SZ)")  # swallow-ok: the record head is advisory
    record_write "$rec" "$body" || { echo "current-base-interaction: cannot write the proof record $rec" >&2; exit 2; }
    printf 'result=%s\nkind=%s\nreason=%s\nrecord=%s\nbase=%s\n' "$res" "$kind" "$reason" "$rec" "$B"
    printf '%s\n' "$lines"
    find "$(rec_dir)/logs" -mindepth 2 -maxdepth 2 -type d -mtime +14 -exec rm -rf {} + 2>/dev/null || true  # swallow-ok: log pruning is best effort
    case "$res:$kind" in
        PASS:*) exit 0 ;;
        FAIL:*) exit 1 ;;
        BLOCKED:retry) exit 2 ;;
        *) exit 4 ;;
    esac
}

st_stall() {
    [ "${HIMMEL_TEST:-}" = 1 ] && [ "${INTERACTION_TEST_STALL:-}" = "$1" ] && sleep 60
    return 0
}

st_dash() { if [ -n "$1" ]; then printf '%s' "$1"; else printf -- '-'; fi; }

ev_init() {
    EV_ON=0
    case "${INTERACTION_EVIDENCE_FD:-}" in ''|*[!0-9]*) return 0 ;; esac
    [ "$INTERACTION_EVIDENCE_FD" -ge 3 ] || return 0
    { : >&"$INTERACTION_EVIDENCE_FD"; } 2> /dev/null || return 0
    EV_FD="$INTERACTION_EVIDENCE_FD" EV_ON=1
}

ev_write() {
    [ "$EV_ON" -eq 1 ] || return 0
    { printf '%s\n' "$1"; } 1>&"$EV_FD" 2> /dev/null
}

ev_abort() {
    DISP="unproven:blocked-retry:evidence"
    printf 'INTERACTION-DISPOSITION %s\nINTERACTION-REFUSED reason=blocked-retry:evidence\nNEXT: re-run status with a writable evidence descriptor\n' "$DISP"
    exit 2
}

st_pre_classify() {
    st_stall before-class
    ev_write "evidence-classify=$SID" || ev_abort
}

st_post_classify() {
    PF_SHA=- PF_LIST=-
    if [ "$CLASS" = INTERACTION ] && [ -s "$W/floor" ]; then
        if ! { LC_ALL=C sort "$W/floor" > "$W/floor.primary" && PF_SHA=$(sha256_stdin < "$W/floor.primary") && PF_LIST=$(paste -sd, "$W/floor.primary") && [ -n "$PF_SHA" ] && [ -n "$PF_LIST" ]; }; then ev_abort; fi
    fi
    EV_CLASSED=1
    if [ "$EV_ON" -eq 1 ] && [ "${HIMMEL_TEST:-}" = 1 ] && [ "${INTERACTION_TEST_FAIL_WRITE:-}" = class ]; then ev_abort; fi
    ev_write "evidence-class=${SID}${TAB}${CLASS}${TAB}${PF_SHA}${TAB}${PF_LIST}" || ev_abort
    st_stall after-class
}

st_ev_end() {
    local disp="$1" proof="$2" rc="$3" reason="$4" c=- d=- f=- lb=-
    if [ "$EV_CLASSED" -eq 1 ]; then c="$CLASS" d="$disp" f="$PF_SHA" lb=$(st_dash "$B"); fi
    ev_write "evidence=${SID}${TAB}${c}${TAB}${d}${TAB}${f}${TAB}${lb}${TAB}$(st_dash "$proof")${TAB}${rc}${TAB}$(st_dash "$reason")" || ev_abort
}

st_lock_stale() {
    local now mt
    now=$(date +%s)
    if [ "${HIMMEL_TEST:-}" = 1 ] && [ -n "${INTERACTION_TEST_NOW:-}" ]; then now="$INTERACTION_TEST_NOW"; fi
    mt=$(stat -c %Y "$1" 2> /dev/null) || mt=$(stat -f %m "$1" 2> /dev/null) || return 1
    case "$mt$now" in ''|*[!0-9]*) return 1 ;; esac
    [ $((now - mt)) -gt 330 ]
}

st_log_step() {
    local line="$1" dir logf lk nx why="$S/log.why" have=0 cut=0 stale=0 sz stamp gen lines sha rc=0
    dir="$(rec_dir)"
    logf="$dir/status.log" lk="$dir/status.log.lock" nx="$dir/status.log.next"
    if ! mkdir -p "$dir" || [ ! -w "$dir" ]; then printf 'log directory not writable' > "$why"; return 1; fi
    if [ "$PF_SHA" != - ] && [ ! -f "$dir/floors/$PF_SHA" ]; then
        if ! { mkdir -p "$dir/floors" && atomic_write "$dir/floors/$PF_SHA" < "$W/floor.primary"; }; then printf 'floor file not written' > "$why"; rc=1; fi
    fi
    trap 'cut=1' TERM
    while ! mkdir "$lk" 2> /dev/null; do
        if [ "$cut" -eq 1 ]; then printf 'log lock busy' > "$why"; return 1; fi
        if [ "$stale" -eq 0 ]; then
            stale=1
            if st_lock_stale "$lk"; then rmdir "$lk" 2> /dev/null; continue; fi
        fi
        sleep 0.02
    done
    have=1
    trap 'if [ "$have" = 1 ]; then rmdir "$lk"; fi; exit 143' TERM
    if [ "$cut" -eq 1 ]; then rmdir "$lk"; printf 'log lock busy' > "$why"; return 1; fi
    if [ "${HIMMEL_TEST:-}" = 1 ] && [ "${INTERACTION_TEST_STALL:-}" = status-log-hold ]; then trap '' TERM; sleep 60; fi
    if [ ! -e "$logf" ] && [ -e "$nx" ]; then
        if ! mv "$nx" "$logf"; then
            printf 'log rotation incomplete' > "$why"
            rmdir "$lk"
            return 1
        fi
    elif [ -e "$logf" ] && [ -e "$nx" ]; then
        rm -f "$nx"
    fi
    if [ -f "$logf" ] && [ ! -L "$logf" ]; then
        sz=$(wc -c < "$logf")
        if [ "$sz" -gt 5242880 ] && stamp=$(date -u +%Y%m%dT%H%M%SZ) && gen="$logf.$stamp" && [ ! -e "$gen" ]; then
            lines=$(wc -l < "$logf" | tr -d ' ')
            sha=$(sha256_stdin < "$logf")
            if ! { printf '# prev=%s lines=%s sha256=%s\n' "status.log.$stamp" "$lines" "$sha" > "$nx" && mv "$logf" "$gen" && mv "$nx" "$logf"; }; then
                printf 'log rotation incomplete' > "$why"
                rmdir "$lk"
                return 1
            fi
        fi
    fi
    if ! printf '%s\n' "$line" >> "$logf"; then printf 'log append failed' > "$why"; rc=1; fi
    rmdir "$lk"
    have=0
    return "$rc"
}

st_inline() {
    local budget="$1" line="$2" pid n=0 term_at kill_at termed=0 rc=0
    kill_at=$((budget * 10))
    term_at=$(((budget > 1 ? budget - 1 : budget) * 10))
    ( st_log_step "$line" ) > /dev/null 2>&1 < /dev/null &
    pid=$!
    if [ "${HIMMEL_TEST:-}" = 1 ] && [ -n "${INTERACTION_TEST_PGID_FILE:-}" ]; then
        printf 'inline %s %s\n' "$pid" "$(ps -o pgid= -p "$pid" 2> /dev/null | tr -d ' ')" >> "$INTERACTION_TEST_PGID_FILE"
    fi
    while kill -0 "$pid" 2> /dev/null; do
        if [ "$n" -ge "$kill_at" ]; then
            kill -KILL "$pid" 2> /dev/null
            { wait "$pid"; } 2> /dev/null
            printf 'timeout' > "$S/log.why"
            return 1
        fi
        if [ "$termed" -eq 0 ] && [ "$n" -ge "$term_at" ]; then kill -TERM "$pid" 2> /dev/null; termed=1; fi
        sleep 0.1
        n=$((n + 1))
    done
    { wait "$pid"; } 2> /dev/null
    rc=$?
    [ "$rc" -eq 0 ] || [ -s "$S/log.why" ] || printf 'timeout' > "$S/log.why"
    return "$rc"
}

st_log_line() {
    local disp="$1" proof="$2" carried="$3" floor="$4" role via ev tree b0=- b0s=-
    if chief_worker; then role=worker; else role=chief; fi
    case "${INTERACTION_VIA:-}" in ready-check|merge-on-green|sweep|pr-merge) via="$INTERACTION_VIA" ;; *) via=direct ;; esac
    ev=-
    grep -qE '^[0-9]+\.[0-9]+\.[0-9]+$' <<< "${INTERACTION_EVAL:-}" && ev="$INTERACTION_EVAL"
    tree=-
    case "$CLASS" in INTERACTION|DISJOINT) tree=$(st_dash "$T") ;; esac
    if [ -n "$B0_SOURCE" ]; then b0=$(st_dash "$B0") b0s="$B0_SOURCE"; fi
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s' \
        "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$PR" "$HEAD_ARG" "$(st_dash "$B")" "$b0" "$b0s" "$(st_dash "$CI_RUN")" "$CLASS" "$disp" "$tree" "$PF_SHA" "$floor" "$(st_dash "$proof")" "$(st_dash "$carried")" "$role" "$via" "$ev" "$SID"
}

st_log_record() {
    local disp="$1" proof="$2" carried="$3" line why budget
    [ "$CLASSIFIED" -eq 1 ] || return 0
    line=$(st_log_line "$disp" "$proof" "$carried" "$PF_LIST")
    if [ "$(printf '%s\n' "$line" | wc -c | tr -d ' ')" -ge 4096 ] && [ "$PF_SHA" != - ]; then line=$(st_log_line "$disp" "$proof" "$carried" "@$PF_SHA"); fi
    budget=2
    if [ "${HIMMEL_TEST:-}" = 1 ]; then
        case "${INTERACTION_TEST_LOG_BUDGET:-}" in ''|*[!0-9]*|0) ;; *) budget="$INTERACTION_TEST_LOG_BUDGET" ;; esac
    fi
    : > "$S/log.why"
    if ! st_inline "$budget" "$line"; then
        why=$(cat "$S/log.why" 2> /dev/null)
        printf 'current-base-interaction: warning: status log not written (%s)\n' "${why:-unknown}" >&2
    fi
}

st_done() {
    st_log_record "$2" "$3" "$4"
    st_stall after-log
    st_ev_end "$2" "$3" "$1" "$5"
}

status_refuse() { st_done "${3:-1}" "$DISP" - - "$1"; printf 'INTERACTION-DISPOSITION %s\n' "$DISP"; printf 'INTERACTION-REFUSED reason=%s\n' "$1"; [ -z "${2:-}" ] || printf 'NEXT: %s\n' "$2"; exit "${3:-1}"; }

cmd_status() {
    local pr="$1" head="$2" b0="" proof="" judge="" f b1 res kind psha prove_cmd
    shift 2
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --b0) b0="${2:-}"; shift 2 || exit 2 ;;
            --proof) proof="${2:-}"; shift 2 || exit 2 ;;
            --judge) judge="${2:-}"; shift 2 || exit 2 ;;
            *) echo "current-base-interaction: unknown argument $1" >&2; exit 2 ;;
        esac
    done
    prepare "$pr" "$head"
    SID="$(date +%s).$$.$(printf '%04x%04x' "$RANDOM" "$RANDOM")"
    ST_ACTIVE=1
    ev_init
    ev_write "evidence-start=$SID" || ev_abort
    prove_cmd="bash $ANCHOR/scripts/handover/chief-kit/current-base-interaction.sh prove $PR $HEAD_ARG${judge:+ --judge $judge}"
    run_classify "$b0" "$judge" || true
    case "$CLASS" in
        UNKNOWN) DISP="unproven:blocked-retry:$REASON"; status_refuse "blocked-retry:$REASON" "re-run status (anchor-stale: update the anchor checkout to origin main first)" 2 ;;
        CONFLICT) DISP=conflict; status_refuse conflict "the PR is behind main with a conflict: merge main in" 5 ;;
        NONE|DISJOINT)
            case "$proof" in
                proof:*)
                    f="$(rec_dir)/$PR.$H.$b0"
                    psha=$(sha256_stdin < "$f" 2>/dev/null) || psha=""  # swallow-ok: an unreadable file is an unmatched proof
                    if [ "$psha" != "${proof#proof:}" ] || ! rec_explicit "$f" "$b0" "${judge:--}"; then DISP="unproven:proof-mismatch"; status_refuse "proof" "$prove_cmd" 1; fi
                    st_done 0 compatible "$psha" - -
                    printf 'INTERACTION-DISPOSITION compatible\n'
                    printf 'INTERACTION base=%s class=%s proof=%s\n' "$B" "$CLASS" "${proof#proof:}"; exit 0 ;;
            esac
            st_done 0 unrelated - - -
            printf 'INTERACTION-DISPOSITION unrelated\n'
            printf 'INTERACTION base=%s class=%s proof=-\n' "$B" "$CLASS"; exit 0 ;;
    esac
    f="$(rec_dir)/$PR.$H.$B"
    if [ -f "$f" ] && rec_fresh "$f" "${judge:--}"; then
        res=$(rec_field "$f" result); kind=$(rec_field "$f" kind)
        case "$res" in
            PASS) psha=$(sha256_stdin < "$f"); st_done 0 compatible "$psha" - -; printf 'INTERACTION-DISPOSITION compatible\nINTERACTION base=%s class=INTERACTION proof=%s\n' "$B" "$psha"; exit 0 ;;
            FAIL) DISP=material; status_refuse fail "advice only: a green PR merges as it is (decision 2531); the proof fails with main merged in, so repair main after the merge" 1 ;;
            BLOCKED)
                DISP="unproven:blocked-$kind"
                [ "$kind" != budget ] || status_refuse blocked-budget "advice only: a green PR merges as it is (decision 2531); the floor is over budget, so nothing was proven" 1
                status_refuse "blocked-$kind" "$prove_cmd" 1 ;;
            *) DISP="unproven:blocked-$kind"; status_refuse "blocked-$kind" "$prove_cmd" 1 ;;
        esac
    fi
    for f in "$(rec_dir)/$PR.$H".*; do
        [ -f "$f" ] || continue
        if rec_carried "$f" "${judge:--}"; then
            psha=$(sha256_stdin < "$f")  # read-sink-ok: $f is a record under the handover lock dir, verified by rec_carried before this read
            st_done 0 compatible "$psha" "$(rec_field "$f" base_sha)" -
            printf 'INTERACTION-DISPOSITION compatible\nINTERACTION base=%s class=INTERACTION proof=%s\n' "$B" "$psha"; exit 0
        fi
    done
    DISP=needs-proof
    status_refuse interaction "$prove_cmd" 1
}

carry_disjoint() {
    local b1="$1" sW="$W" sC="$CLASS" sR="$REASON" sE="$EDGES" sF="$FLOOR" sP="$PROVABLE" sRT="$RTOUCH" sCE="$CEIL"
    local sT="$T" sTP="$TP" sB0="$B0" sS="$B0_SOURCE" sCB="$CI_BASE" sCR="$CI_RUN" sCS="$CI_SECS" sX1="$X1P" sX2="$X2P" sX3="$X3S" sDL="$DEADLINE" cls
    W="$sW/carry"
    mkdir -p "$W" || { W="$sW"; return 1; }
    classify_core "$b1" "$judge" || true
    cls="$CLASS"
    W="$sW" CLASS="$sC" REASON="$sR" EDGES="$sE" FLOOR="$sF" PROVABLE="$sP" RTOUCH="$sRT" CEIL="$sCE"
    T="$sT" TP="$sTP" B0="$sB0" B0_SOURCE="$sS" CI_BASE="$sCB" CI_RUN="$sCR" CI_SECS="$sCS" X1P="$sX1" X2P="$sX2" X3S="$sX3" DEADLINE="$sDL"
    [ "$cls" = NONE ] || [ "$cls" = DISJOINT ]
}

cmd_classify() {
    local since="" judge="" pr="$1" head="$2"
    shift 2
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --since) since="${2:-}"; shift 2 || exit 2 ;;
            --judge) judge="${2:-}"; shift 2 || exit 2 ;;
            *) echo "current-base-interaction: unknown argument $1" >&2; exit 2 ;;
        esac
    done
    prepare "$pr" "$head"
    run_classify "$since" "$judge" || true
    classify_print
    classify_exit
    exit $?
}

dur_secs() {
    local p="$1" row
    row=$(sg show refs/b:scripts/ci/suite-durations.tsv 2>/dev/null | awk -F'\t' -v s="$p" '$1 == s { print $2; exit }')  # swallow-ok: a missing row means no row
    [ -n "$row" ] || row=$(sg show refs/h:scripts/ci/suite-durations.tsv 2>/dev/null | awk -F'\t' -v s="$p" '$1 == s { print $2; exit }')  # swallow-ok: a missing row means no row
    case "$row" in ''|*[!0-9]*) row=$(suite_secs "$LOGDIR/tprime" "$p") ;; esac
    case "$row" in ''|*[!0-9]*) row=0 ;; esac
    printf '%s' "$row"
}

replay_one() {
    local pr="$1" h="$2" b="$3" p="${4:-}" t0 s res kind reason rec="" since=merge-base
    R_CLASS="" R_EDGES="" R_FLOOR="" R_FSECS=0 R_FRES=- R_FKIND=- R_CSECS=0 R_A=""
    R_B0=- R_B0S=merge-base R_CISECS=0 R_CIRUN=-
    PR="$pr" HEAD_ARG="$h"
    sg update-ref refs/h "$h" && sg update-ref refs/b "$b" || return 1
    rm -rf "$W"; mkdir -p "$W"
    if [ "$REPLAY_MODE" = ci ] && [ "$pr" != witness ]; then
        since=ci RB_NO_CACHE=1 RB_READS=0
        RB_CUTOFF=$(sg log -1 --format=%ct "$p" 2> /dev/null)
    fi
    t0=$SECONDS
    classify_core "$since" "" || true
    R_CSECS=$((SECONDS - t0))
    R_CLASS="$CLASS" R_EDGES="${EDGES:--}" R_A="${A:--}" R_B0="${A:--}"
    if [ "$since" = ci ]; then
        R_B0="${B0:--}" R_B0S="${B0_SOURCE:--}" R_CISECS="$CI_SECS" R_CIRUN="${CI_RUN:--}"
        REPLAY_READS=$((REPLAY_READS + RB_READS))
        [ "$RB_READS" -le "$REPLAY_READS_MAX" ] || REPLAY_READS_MAX="$RB_READS"
    fi
    RB_NO_CACHE=0 RB_CUTOFF=0
    if [ "$pr" = witness ]; then cp "$W/x2.pairs" "$S/x2.wit" 2>/dev/null || true; fi  # swallow-ok: a missing pair list only thins the diagnostic
    if [ "$pr" != witness ] && [ -s "$W/x2.pairs" ]; then sed "s/^/$pr	/" "$W/x2.pairs" >> "$S/x2.all"; fi
    [ "$CLASS" != UNKNOWN ] || R_FKIND="$REASON"
    [ "$CLASS" = INTERACTION ] || return 0
    R_FLOOR="${FLOOR:--}"
    LOGDIR="$S/replay-logs/$pr"; mkdir -p "$LOGDIR" || return 1
    if floor_over_budget; then R_FRES=BLOCKED R_FKIND=budget R_FSECS="$FLOOR_EST"; return 0; fi
    if [ "$REPLAY_PROVED" -ge "$REPLAY_CAP" ]; then R_FRES=skipped_cap; return 0; fi
    REPLAY_PROVED=$((REPLAY_PROVED + 1))
    exec_floor
    R_FRES="$res" R_FKIND="$kind"
    while IFS= read -r s; do
        [ -n "$s" ] || continue
        R_FSECS=$((R_FSECS + $(dur_secs "$s")))
    done < "$W/floor"
    return 0
}

replay_row() { printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$R_A" "$2" "$R_CLASS" "$R_EDGES" "${R_FLOOR:--}" "$R_FSECS" "$R_FRES" "$R_FKIND" "$R_CSECS" "$R_B0" "$R_B0S" "$R_CISECS" "$R_CIRUN"; }

REPLAY_HEADER=$'pr\tA\tB\tclass\tedges\tfloor\tfloor_fast_secs\tfloor_result\tblocked_kind\tclassify_secs\tb0\tb0_source\tci_base_secs\tci_run'

replay_witness() {
    local wh="$1" wb="$2" winc="$3" wsuite="$4" h b inc ok=1 why="" budgeted=0
    h=$(sg rev-parse --verify -q "$wh^{commit}") || h=""
    b=$(sg rev-parse --verify -q "$wb^{commit}") || b=""
    inc=$(sg rev-parse --verify -q "$winc^{commit}") || inc=""
    if [ -z "$h" ] || [ -z "$b" ] || [ -z "$inc" ]; then printf 'T1 witness MISS (commits not in the object store)\n'; return 1; fi
    replay_one witness "$h" "$b" || { printf 'T1 witness MISS (replay failed)\n'; return 1; }
    R_B0S=witness
    WIT_ROW=$(replay_row witness "$b")
    [ "$R_CLASS" = INTERACTION ] || { ok=0; why="class=$R_CLASS"; }
    case ",$R_FLOOR," in *",$wsuite,"*) ;; *) ok=0; why="$why floor-lacks-suite" ;; esac
    [ "$PROVABLE" = yes ] || [ "$R_FKIND" = budget ] || { ok=0; why="$why not-eligible:$PROVABLE floor=$R_FLOOR x2=$(head -n 8 "$S/x2.wit" 2>/dev/null | tr "\t\n" ">;")"; }  # swallow-ok: the diagnostic only decorates a miss line
    if [ "$R_FKIND" = budget ]; then budgeted=1; else [ "$R_FRES" = FAIL ] || { ok=0; why="$why result=$R_FRES"; }; fi
    classify_core "$inc" "" || true
    case "$CLASS" in NONE|DISJOINT) ;; *) ok=0; why="$why increment=$CLASS($EDGES) $(head -n 6 "$W/x2.pairs" 2>/dev/null | tr "\t\n" ">;")" ;; esac  # swallow-ok: the diagnostic only decorates a miss line
    if [ "$ok" -eq 1 ] && [ "$budgeted" -eq 1 ]; then printf 'T1 witness PASS (INTERACTION, %s in the floor, floor %s suites %ss is over budget so it falls back to a merge of main that runs it, increment DISJOINT)\n' "$wsuite" "$(printf '%s' "$R_FLOOR" | tr ',' '\n' | grep -c .)" "$R_FSECS"; return 0; fi
    if [ "$ok" -eq 1 ]; then printf 'T1 witness PASS (INTERACTION, %s in the floor, eligible, FAIL control-confirmed, increment DISJOINT, floor %s suites %ss within budget)\n' "$wsuite" "$(printf '%s' "$R_FLOOR" | tr ',' '\n' | grep -c .)" "$R_FSECS"; return 0; fi
    printf 'T1 witness MISS (%s)\n' "$why"
    return 1
}

replay_recall() {
    local nwo="$1" def="$2" runs="$S/runs.tsv" n p b h cls rid green hits=0 miss=0 cand=0 jobs
    gh -R "$nwo" run list --branch "$def" --event push --workflow CI --limit 1000 --json headSha,conclusion,attempt,databaseId --jq '.[] | [.headSha, .conclusion, (.attempt | tostring), (.databaseId | tostring)] | @tsv' > "$runs" 2> /dev/null || { printf 'T7 recall NOT-EVALUATED (gh run list failed)\n'; return 2; }
    while IFS=$'\t' read -r n p b h; do
        rid=$(awk -F'\t' -v p="$p" '$1 == p && $2 == "failure" && $3 + 0 >= 2 { print $4; exit }' "$runs")
        [ -n "$rid" ] || continue
        awk -F'\t' -v b="$b" '$1 == b && $2 == "success" { f = 1 } END { exit f ? 0 : 1 }' "$runs" || continue
        green=$(gh -R "$nwo" pr checks "$n" --json bucket --jq '[.[] | select(.bucket != "pass" and .bucket != "skipping")] | length' 2> /dev/null)  # swallow-ok: an unreadable check list is not counted as green
        [ "$green" = 0 ] || continue
        cand=$((cand + 1))
        cls=$(awk -F'\t' -v n="$n" '$1 == n { print $4; exit }' "$S/rows.tsv")
        if [ "$cls" = INTERACTION ]; then hits=$((hits + 1)); continue; fi
        miss=$((miss + 1))
        jobs=$(gh -R "$nwo" run view "$rid" --json jobs --jq '[.jobs[] | select(.conclusion == "failure") | .name] | join(",")' 2> /dev/null)  # swallow-ok: the job names only decorate the miss line
        printf 'T7 miss pr=%s class=%s failed-jobs=%s\n' "$n" "${cls:-unreplayed}" "${jobs:--}"
    done < "$S/pairmeta.tsv"
    if [ "$cand" -eq 0 ]; then printf 'T7 recall PASS (0 interaction reds in the window: 0/0)\n'; return 0; fi
    if [ "$miss" -eq 0 ]; then printf 'T7 recall PASS (%s/%s interaction reds classified INTERACTION)\n' "$hits" "$cand"; return 0; fi
    printf 'T7 recall MISS (%s/%s interaction reds classified INTERACTION)\n' "$hits" "$cand"
    return 1
}

replay_stats() {
    awk -F'\t' '
    function pct(a, b) { return b > 0 ? 100 * a / b : 0 }
    function srt(arr, n,   i, j, t) { for (i = 2; i <= n; i++) { t = arr[i]; for (j = i - 1; j >= 1 && arr[j] > t; j--) arr[j + 1] = arr[j]; arr[j + 1] = t } }
    function p95(arr, n) { srt(arr, n); return n ? arr[int((95 * n + 99) / 100)] : 0 }
    function med(arr, n) { srt(arr, n); return n ? arr[int((n + 1) / 2)] : 0 }
    {
        n++; cs[n] = $10 + 0; if ($10 + 0 > cmax) cmax = $10 + 0
        cis[n] = $13 + 0; if ($12 == "ci") cires++
        retry = ($4 == "UNKNOWN") || ($8 == "BLOCKED" && $9 == "retry")
        envb = ($8 == "BLOCKED" && $9 == "env")
        capped = ($8 == "skipped_cap")
        budget = ($8 == "BLOCKED" && $9 == "budget")
        if (budget) bud++
        if ($4 == "NONE" || $4 == "DISJOINT") clean++
        if ($4 == "INTERACTION" && ($8 == "PASS" || $8 == "FAIL")) prv++
        if ($4 == "INTERACTION" && $8 == "BLOCKED" && $9 == "structural") unprov++
        if (retry) unk++
        if (envb) env++
        if (capped) cap++
        if (!retry && !envb && !capped && !budget) ndef++
        if ($4 == "INTERACTION") {
            inter++
            if (!budget) { ni++; fs[ni] = $7 + 0; sz[ni] = split($6, parts, ",") }
            if ($8 == "PASS") fp++
        }
    }
    END {
        ok = 1
        printf "pairs N=%d N_def=%d interaction=%d budget_fallback=%d unknown_or_retry=%d env=%d skipped_cap=%d\n", n, ndef, inter, bud, unk, env, cap
        if (n == 0) { print "REPLAY-EMPTY"; exit 2 }
        printf "ci_base_resolved=%d/%d ci_base_secs_p95=%ss\n", cires, n, p95(cis, n)
        nr = clean + prv; r = pct(nr, n); printf "T2 no-rebase share %d/%d = %.1f%% (none+disjoint %d, proved bounded interaction %d; falls back to a merge of main: over budget %d, not provable %d, unknown %d, env %d, skipped %d) (floor 80%%) %s\n", nr, n, r, clean, prv, bud, unprov, unk, env, cap, (r >= 80 ? "PASS" : "MISS"); if (r < 80) ok = 0
        r = pct(fp, ndef); printf "T3 false positives %d/%d (N_def) = %.1f%% (limit 8%%) %s\n", fp, ndef, r, (r <= 8 ? "PASS" : "MISS"); if (r > 8) ok = 0
        r = pct(unk, n); r2 = pct(env, n); printf "T4 unknown+retry %d/%d = %.1f%%, env %d/%d = %.1f%% (limit 2%% each) %s\n", unk, n, r, env, n, r2, (r <= 2 && r2 <= 2 ? "PASS" : "MISS"); if (r > 2 || r2 > 2) ok = 0
        m = med(sz, ni); q = p95(fs, ni); printf "T5 bounded floor median %s suites (limit 5), p95 runtime %ss (limit 120) over %d bounded interaction pairs %s\n", m, q, ni, (m <= 5 && q <= 120 ? "PASS" : "MISS"); if (m > 5 || q > 120) ok = 0
        q = p95(cs, n); printf "T6 classifier p95 %ss (limit 10), max %ss (limit under 15) over N=%d %s\n", q, cmax, n, (q <= 10 && cmax < 15 ? "PASS" : "MISS"); if (q > 10 || cmax >= 15) ok = 0
        exit ok ? 0 : 1
    }' "$1"
}

cmd_replay() {
    local limit=200 wit="117945d76 a84cacda2 34f23b995 scripts/hooks/test-hook-jq-no-user-library.sh" recall=on url def nwo scan main12 out n p b h a stats_rc=0 t1_rc=0 t7_rc=0 chunk rows=0
    REPLAY_MODE=merge-base REPLAY_READS=0 REPLAY_READS_MAX=0 WIT_ROW=""
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --b0) REPLAY_MODE="${2:-}"; shift 2 || exit 2 ;;
            --limit) limit="${2:-}"; shift 2 || exit 2 ;;
            --recall) recall="${2:-}"; shift 2 || exit 2 ;;
            --witness)
                if [ "${2:-}" = none ]; then wit=none; shift 2
                else [ "$#" -ge 5 ] || { echo "current-base-interaction: --witness needs <h> <b> <inc> <suite> or none" >&2; exit 2; }; wit="$2 $3 $4 $5"; shift 5; fi ;;
            *) echo "current-base-interaction: unknown argument $1" >&2; exit 2 ;;
        esac
    done
    case "$limit" in ''|*[!0-9]*|0) echo "current-base-interaction: --limit must be a positive number" >&2; exit 2 ;; esac
    case "$REPLAY_MODE" in ci|merge-base) ;; *) echo "current-base-interaction: --b0 must be ci or merge-base" >&2; exit 2 ;; esac
    caller_refused && { echo "current-base-interaction: replay executes suites and is chief-only" >&2; exit 3; }
    REPLAY_PROVED=0 REPLAY_CAP=40 INTERACTION_REPLAY=1
    scratch_init || { echo "current-base-interaction: no scratch" >&2; exit 2; }
    url=$(ag config --local remote.origin.url 2>/dev/null) || url=""  # swallow-ok: no origin url stops the replay below
    [ -n "$url" ] || { echo "current-base-interaction: no origin url" >&2; exit 2; }
    def=$(ag symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null) || def=""  # swallow-ok: no origin HEAD falls back to main
    def="${def#origin/}"; [ -n "$def" ] || def=main
    nwo="${url%.git}"; nwo="${nwo#*github.com[:/]}"
    mkdir -p "$S/repo/.git/objects/info" || exit 2
    printf '%s\n' "$(ag rev-parse --path-format=absolute --git-common-dir)/objects" > "$S/repo/.git/objects/info/alternates" || exit 2
    sgt fetch -q --no-tags "$url" "+refs/heads/$def:refs/main" > /dev/null 2>&1 || { echo "current-base-interaction: cannot fetch $def" >&2; exit 2; }
    main12=$(sg rev-parse --short=12 refs/main)
    scan=$((limit * 8))
    sg log --first-parent -n "$scan" --format='%H%x09%P%x09%s' refs/main | awk -F'\t' '{ if (match($3, /\(#[0-9]+\)$/)) { n = substr($3, RSTART + 2, RLENGTH - 3); split($2, par, " "); print n "\t" $1 "\t" par[1] } }' > "$S/cand.tsv"
    awk -F'\t' '{ printf "refs/pull/%s/head\n", $1 }' "$S/cand.tsv" > "$S/cand.refs"
    # shellcheck disable=SC2046
    sgt ls-remote "$url" $(cat "$S/cand.refs") 2> /dev/null | awk '{ n = $2; sub(/^refs\/pull\//, "", n); sub(/\/head$/, "", n); printf "+%s:refs/replay/%s\n", $2, n }' > "$S/fetch.specs"  # swallow-ok: an empty listing leaves no pairs and the replay reports N=0
    split -l 50 "$S/fetch.specs" "$S/fetch.chunk."
    for chunk in "$S"/fetch.chunk.*; do
        [ -f "$chunk" ] || continue
        # shellcheck disable=SC2046
        sgt fetch -q --no-tags "$url" $(cat "$chunk") > /dev/null 2>&1 || true  # swallow-ok: a head that cannot be fetched is skipped as unreplayable
    done
    : > "$S/rows.tsv"; : > "$S/pairmeta.tsv"
    while IFS=$'\t' read -r n p b; do
        [ "$rows" -lt "$limit" ] || break
        [ -n "$b" ] || continue
        h=$(sg rev-parse --verify -q "refs/replay/$n") || continue
        a=$(sg merge-base "$b" "$h" 2>/dev/null) || continue  # swallow-ok: no merge base is an unreplayable pair
        [ "$a" != "$b" ] || continue
        replay_one "$n" "$h" "$b" "$p" || continue
        replay_row "$n" "$b" >> "$S/rows.tsv"
        printf '%s\t%s\t%s\t%s\n' "$n" "$p" "$b" "$h" >> "$S/pairmeta.tsv"
        rows=$((rows + 1))
    done < "$S/cand.tsv"
    out="$(rec_dir)/replay-$main12.tsv"
    [ "$REPLAY_MODE" != ci ] || out="$(rec_dir)/replay-$main12.ci.tsv"
    mkdir -p "$(rec_dir)" || exit 2
    { printf '%s\n' "$REPLAY_HEADER"; cat "$S/rows.tsv"; } | atomic_write "$out" || exit 2
    printf 'replay main=%s limit=%s b0=%s out=%s\n' "$main12" "$limit" "$REPLAY_MODE" "$out"
    [ "$REPLAY_MODE" != ci ] || printf 'ci mode GitHub reads: up to 7 per pair, used %s in total, at most %s on one pair\n' "$REPLAY_READS" "$REPLAY_READS_MAX"
    if [ -s "$S/x2.all" ]; then
        atomic_write "${out%.tsv}.x2.tsv" < "$S/x2.all" || exit 2
        printf 'X2 edges remaining (pr, source, target) in %s:\n' "${out%.tsv}.x2.tsv"
        head -n 60 "$S/x2.all"
    fi
    if [ "$wit" = none ]; then printf 'T1 witness NOT-EVALUATED (disabled)\n'; t1_rc=2
    else
        # shellcheck disable=SC2086
        replay_witness $wit || t1_rc=$?
        if [ "$REPLAY_MODE" = ci ] && [ -n "$WIT_ROW" ]; then
            { printf '%s\n' "$REPLAY_HEADER"; printf '%s\n' "$WIT_ROW"; } | atomic_write "${out%.tsv}.witness.tsv" || exit 2
            printf 'T1 witness row (%s): %s\n' "${out%.tsv}.witness.tsv" "$WIT_ROW"
        fi
    fi
    replay_stats "$S/rows.tsv" || stats_rc=$?
    if [ "$recall" = on ]; then replay_recall "$nwo" "$def" || t7_rc=$?; else printf 'T7 recall NOT-EVALUATED (disabled)\n'; t7_rc=2; fi
    if [ "$t1_rc" -eq 1 ] || [ "$stats_rc" -eq 1 ] || [ "$t7_rc" -eq 1 ]; then echo "REPLAY MISS"; exit 1; fi
    if [ "$t1_rc" -ne 0 ] || [ "$stats_rc" -ne 0 ] || [ "$t7_rc" -ne 0 ]; then echo "REPLAY INCOMPLETE"; exit 2; fi
    echo "REPLAY PASS"
    exit 0
}

sr_prog() {
    cat <<'AWK'
function bad(m) { if (!(m in seenbad)) { seenbad[m] = 1; nbad++; badl[nbad] = m } }
function epoch(s,   y, mo, d, h, mi, se, era, yoe, doy, doe) {
    if (s !~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z$/) return -1
    y = substr(s, 1, 4) + 0; mo = substr(s, 6, 2) + 0; d = substr(s, 9, 2) + 0
    h = substr(s, 12, 2) + 0; mi = substr(s, 15, 2) + 0; se = substr(s, 18, 2) + 0
    if (mo <= 2) y--
    era = int(y / 400); yoe = y - era * 400
    doy = int((153 * (mo + (mo > 2 ? -3 : 9)) + 2) / 5) + d - 1
    doe = yoe * 365 + int(yoe / 4) - int(yoe / 100) + doy
    return (era * 146097 + doe - 719468) * 86400 + h * 3600 + mi * 60 + se
}
function sidok(s,   p, n) {
    n = split(s, p, ".")
    return (n == 3 && p[1] ~ /^[0-9]+$/ && p[2] ~ /^[0-9]+$/ && length(p[3]) == 8 && p[3] ~ /^[0-9a-f]+$/)
}
function hash64(s) { return (length(s) == 64 && s ~ /^[0-9a-f]+$/) }
function pct(a, b) { return sprintf("%.1f", b > 0 ? 100 * a / b : 0) }
function grp_of(res, rsn) {
    if (res == "pass") return "S"
    if (rsn == "gate-unavailable") return "UG"
    if (rsn == "blocked-retry:target-unknown" || rsn == "blocked-retry:timeout-tool-missing" || rsn == "blocked-retry:gate-abnormal:capture") return "U0"
    if (rsn == "blocked-retry:helper-missing") return "G"
    if (rsn == "blocked-retry:gate-timeout" || index(rsn, "blocked-retry:gate-abnormal:") == 1) return "U1"
    return "S"
}
function parse_sids(str,   a, n, i, e, c0, p, np) {
    ent_n = 0; ent_bad = 0
    if (str == "-") return
    n = split(str, a, ",")
    for (i = 1; i <= n; i++) {
        e = a[i]; c0 = substr(e, 1, 1); ent_n++
        ent_class[ent_n] = "-"; ent_fsha[ent_n] = "-"
        if (c0 == "=") { ent_kind[ent_n] = "E"; ent_sid[ent_n] = substr(e, 2) }
        else if (c0 == "?") { ent_kind[ent_n] = "X"; ent_sid[ent_n] = substr(e, 2) }
        else if (c0 == "!") { ent_kind[ent_n] = "S"; ent_sid[ent_n] = substr(e, 2) }
        else {
            ent_kind[ent_n] = "C"
            if (c0 == "~") { ent_kind[ent_n] = "Q"; e = substr(e, 2) }
            np = split(e, p, "/")
            if (np != 3) { ent_bad = 1; ent_sid[ent_n] = e; continue }
            ent_sid[ent_n] = p[1]; ent_class[ent_n] = p[2]; ent_fsha[ent_n] = p[3]
            if (p[2] != "NONE" && p[2] != "DISJOINT" && p[2] != "INTERACTION" && p[2] != "CONFLICT" && p[2] != "UNKNOWN") ent_bad = 1
            if (p[3] != "-" && !hash64(p[3])) ent_bad = 1
        }
        if (!sidok(ent_sid[ent_n])) ent_bad = 1
    }
}
function seqok(via, seq) {
    if (via == "merge-on-green") return (seq ~ /^early (late-tip late|late-tip|late) final( (retry-late-tip retry-late|retry-late-tip|retry-late) retry-final)? outcome$/)
    if (via == "sweep") return (seq == "call outcome")
    if (via == "pr-merge") return (seq ~ /^call( retry-late-tip retry-late| retry-late-tip| retry-late)? outcome$/)
    return 0
}
function permits(via, ck, res) {
    if (res != "pass" && res != "would-refuse") return 0
    if (via == "merge-on-green") return (ck == "final" || ck == "retry-final")
    if (via == "sweep") return (ck == "call")
    if (via == "pr-merge") return (ck == "call" || ck == "retry-late" || (ck == "retry-late-tip" && res == "pass"))
    return 0
}
function scan_run(rk,   k, i, ck, res) {
    rs_seq = ""; rs_np = 0; rs_nu = 0; rs_nm = 0; rs_nr = ""; rs_via = ""
    for (k = 1; k <= rkn[rk]; k++) {
        i = rkl[rk, k]
        if (k == 1) rs_via = gl[i, 2]
        ck = gl[i, 5]; res = gl[i, 10]
        rs_seq = rs_seq (k > 1 ? " " : "") ck
        if (ck == "outcome") {
            if (res == "unconfirmed") rs_nu++
            else if (res == "merged" || res == "not-merged") rs_nm++
            if (res == "not-merged") rs_nr = rs_nr (rs_nr == "" ? "" : ",") gl[i, 11]
        } else if (permits(rs_via, ck, res)) { rs_np++; rs_pat[rs_np] = epoch(gl[i, 1]) }
    }
}
function merged_check(m,   n, h, mat, key, li, rk, nv, vs, j, v, e, s, ntied, nbefore, lastb, tied, cred, why, ver, st, sl) {
    n = m_n[m]; h = m_h[m]; mat = m_at[m]; key = n SUBSEP h
    li = ocl[key]; rk = gl[li, 3] SUBSEP n SUBSEP h
    scan_run(rk)
    why = ""; nv = 0; sl = ""
    if (!seqok(rs_via, rs_seq)) why = "illegal label sequence [" rs_seq "] for " rs_via
    else if (gl[li, 13] != h) why = "outcome head " gl[li, 13] " differs from the GitHub head"
    else if (epoch(gl[li, 1]) < mat) why = "outcome precedes mergedAt"
    else {
        if (gl[li, 18] != "-") nv = split(gl[li, 18], vs, ",")
        if (nv != rs_np) why = nv " verdicts for " rs_np " permitting validations"
        for (j = 1; j <= nv && why == ""; j++) {
            e = index(vs[j], "@")
            v = substr(vs[j], 1, e - 1); s = substr(vs[j], e + 1)
            if (e == 0 || (v != "rejected" && v != "uncertain") || s !~ /^[0-9]+$/) why = "malformed verdict " vs[j]
            else {
                ver[j] = v; st[j] = s + 0; sl = sl (j > 1 ? "," : "") s
                if (j > 1 && st[j] < st[j - 1]) why = "start times out of order"
                else if (st[j] < rs_pat[j]) why = "command " j " started before its permitting validation"
            }
        }
        if (why == "") {
            ntied = 0; nbefore = 0; lastb = 0; tied = 0
            for (j = 1; j <= nv; j++) { if (st[j] < mat) { nbefore++; lastb = j } else if (st[j] == mat) { ntied++; tied = j } }
            if (ntied == 0 && nbefore > 0) cred = lastb
            else if (ntied == 1 && nbefore == 0) cred = tied
            else cred = 0
            if (cred == 0) why = (nv == 0 ? "no merge command" : (ntied == 0 ? "every command started after mergedAt" : "a tied command makes the order ambiguous"))
            else if (ver[cred] != "uncertain") why = "the credited command was explicitly rejected"
        }
    }
    if (why != "") { bad("PR " n " head " h ": outcome merged fails (" why "); run " gl[li, 3] " starts " sl " mergedAt " mat); return }
    shadow++
}
function unattributed(n, h, mat,   k, rk, j, any, rsn) {
    any = 0; rsn = ""
    for (k = 1; k <= nrk; k++) {
        rk = rks[k]
        if (rk_pr[rk] != n || rk_head[rk] != h) continue
        scan_run(rk)
        if (rs_nr != "") rsn = rsn (rsn == "" ? "" : ",") rs_nr
        if (rs_nu > 0) any = 1
        else if (rs_nm == 0) for (j = 1; j <= rs_np; j++) if (rs_pat[j] <= mat) any = 1
    }
    un_reasons = rsn
    return any
}
function eval_line(i,   ev, res, rsn, evd, sd, grp, j, k, sid, hasQ, hasX, hasS, has, c, fs, rec) {
    ev = gl[i, 4]; res = gl[i, 10]; rsn = gl[i, 11]; evd = gl[i, 19]; sd = gl[i, 18]
    if (ev == "-") { bad("evaluation line without an eval id (run " gl[i, 3] ")"); return }
    evline[ev] = 1
    if (evd == "ok") nok++
    else if (evd == "none") nnone++
    else if (evd == "partial") npart++
    else { bad("evaluation " ev ": evidence " evd); return }
    parse_sids(sd)
    if (ent_bad) { bad("evaluation " ev ": malformed sid list " sd); return }
    grp = grp_of(res, rsn)
    hasQ = 0; hasX = 0; hasS = 0
    for (j = 1; j <= ent_n; j++) {
        evsid[ev SUBSEP ent_sid[j]] = 1
        if (ent_kind[j] == "Q") hasQ = 1
        else if (ent_kind[j] == "X") hasX = 1
        else if (ent_kind[j] == "S") hasS = 1
    }
    if (hasX) bad("evaluation " ev ": a classifying sid has no class line")
    if (evd == "none") {
        if (ent_n != 0 || grp == "S") bad("evaluation " ev ": evidence none does not fit result " res " reason " rsn " sids " sd)
    } else if (evd == "partial") {
        if ((grp != "U1" && grp != "UG") || ent_n < 1 || hasX) bad("evaluation " ev ": evidence partial does not fit reason " rsn " sids " sd)
    } else {
        if (grp != "S" || ent_n < 1 || hasQ || hasX || hasS) bad("evaluation " ev ": evidence ok does not fit result " res " reason " rsn " sids " sd)
    }
    if (evd != "ok" && (gl[i, 15] != "-" || gl[i, 16] != "-" || gl[i, 17] != "-")) bad("evaluation " ev ": fields 15-17 must be - for evidence " evd)
    for (j = 1; j <= ent_n; j++) {
        sid = ent_sid[j]; k = ent_kind[j]; has = (sid in s_eval)
        if (k == "C" || k == "Q") {
            if (!has) { if (k == "C") bad("evaluation " ev ": completed sid " sid " has no status-log line") }
            else if (s_eval[sid] != ev || s_class[sid] != ent_class[j] || s_f11[sid] != ent_fsha[j]) bad("evaluation " ev ": status-log line of sid " sid " disagrees with the gate line")
            if (ent_class[j] == "INTERACTION") {
                fs = ent_fsha[j]
                if (fs == "-") rec = !(has && (s_f11[sid] != "-" || s_f12[sid] != "-"))
                else rec = ((has && s_f12[sid] != "-" && substr(s_f12[sid], 1, 1) != "@") || (fs in floor))
                if (!rec) { nb++; bl[nb] = "evaluation " ev " sid " sid " floor " fs }
            }
        } else if (k == "E" || k == "S") {
            if (has) bad("evaluation " ev ": sid " sid " never classified but has a status-log line")
        }
    }
    if (evd == "ok" && ent_n >= 1 && !hasQ && !hasX && !hasS) {
        j = ent_n; sid = ent_sid[j]
        if (ent_kind[j] == "C") {
            if (gl[i, 15] != ent_class[j] || gl[i, 17] != ent_fsha[j]) bad("evaluation " ev ": fields 15 and 17 differ from the deciding sid " sid)
            if ((sid in s_eval) && s_disp[sid] != gl[i, 16]) bad("evaluation " ev ": the deciding status-log disposition differs from field 16")
        } else if (gl[i, 15] != "-" || gl[i, 16] != "-" || gl[i, 17] != "-") bad("evaluation " ev ": fields 15-17 must be - for an ended pre-classification sid")
    }
}
kind == "reasons" { bad($0); next }
kind == "cat" { cat[$1 SUBSEP $2] = $3; next }
kind == "floors" { floor[$1] = 1; next }
kind == "merges" {
    if (NF != 5 || $2 !~ /^[0-9]+$/ || $1 !~ /^[0-9]+$/ || !($3 ~ /^[0-9a-f]+$/ && length($3) == 40)) { bad("malformed GitHub merge row " NR); next }
    mn++; m_n[mn] = $1; m_at[mn] = $2 + 0; m_h[mn] = $3; m_by[mn] = $5; mset[$1 SUBSEP $3] = mn
    next
}
kind == "status" {
    sn++
    if (NF != 18) { bad("malformed status-log line " sn ": " NF " fields"); next }
    for (k = 1; k <= 18; k++) if ($k == "") { bad("malformed status-log line " sn ": empty field " k); next }
    if (epoch($1) < 0 || !sidok($18)) { bad("malformed status-log line " sn ": bad time or sid"); next }
    sid = $18
    scnt[sid]++
    if (scnt[sid] > 1) { bad("status-log sid " sid " occurs more than once"); next }
    s_at[sid] = epoch($1); s_eval[sid] = $17; s_class[sid] = $8; s_disp[sid] = $9; s_f11[sid] = $11; s_f12[sid] = $12
    nsid++; sidl[nsid] = sid
    next
}
kind == "gate" {
    gn0++
    if (NF != 21) { bad("malformed gate-log line " gn0 ": " NF " fields"); next }
    for (k = 1; k <= 21; k++) if ($k == "") { bad("malformed gate-log line " gn0 ": empty field " k); next }
    e = epoch($1)
    if (e < 0 || $20 !~ /^[01]$/ || ($8 != "shadow" && $8 != "enforce" && $8 != "unknown" && $8 != "-")) { bad("malformed gate-log line " gn0 ": bad time, phase or dry flag"); next }
    if ($5 !~ /^(call|early|late|retry-late|late-tip|retry-late-tip|final|retry-final|outcome)$/ || $10 !~ /^(pass|would-refuse|refuse|skip|moved|merged|not-merged|unconfirmed)$/) { bad("malformed gate-log line " gn0 ": bad check or result"); next }
    if ($4 != "-") ge[$4] = 1
    if ($20 == "1") next
    g++
    for (k = 1; k <= 21; k++) gl[g, k] = $k
    gl[g, 0] = e
    inw[g] = (e >= w0)
    next
}
END {
    for (i = 1; i <= g; i++) {
        ck = gl[i, 5]; res = gl[i, 10]; rsn = gl[i, 11]; ph = gl[i, 8]
        rk = gl[i, 3] SUBSEP gl[i, 6] SUBSEP gl[i, 7]
        if (!(rk in rkn)) { nrk++; rks[nrk] = rk; rk_pr[rk] = gl[i, 6]; rk_head[rk] = gl[i, 7] }
        rkn[rk]++; rkl[rk, rkn[rk]] = i
        if (ck == "outcome" && res == "merged") { oc[gl[i, 6] SUBSEP gl[i, 7]]++; ocl[gl[i, 6] SUBSEP gl[i, 7]] = i }
        if (!inw[i]) continue
        c = ((res SUBSEP rsn) in cat) ? cat[res SUBSEP rsn] : "unrecognized"
        if (c != gl[i, 12]) bad("gate line " i " (" ck "): category " gl[i, 12] " differs from " c " for result " res " reason " rsn)
        if (ck == "outcome") { noutcome++; continue }
        if (res == "skip") { nskip++; continue }
        isE = (ck == "call" || ck == "early" || ck == "late" || ck == "retry-late")
        isF = (ck == "final" || ck == "retry-final")
        isT = (ck == "late-tip" || ck == "retry-late-tip")
        isD = isE || isF || (isT && res == "refuse")
        if (ph == "-") bad("gate line " i " (" ck ", run " gl[i, 3] "): phase - outside skip and outcome")
        if (isD && ph == "enforce") bad("decision with phase enforce (" ck ", run " gl[i, 3] ")")
        if (gl[i, 14] != "-" && gl[i, 13] != "-" && gl[i, 14] != gl[i, 13]) nsb++
        if (!isD) { if (res == "moved") nmoved++; else ntp++; continue }
        nD++; dcat[c]++
        if (c == "unrecognized") bad("category unrecognized for result " res " reason " rsn " (" ck ", run " gl[i, 3] ")")
        if (isF) { if (rsn == "main-moved-at-merge") tmm++; else if (rsn == "blocked-retry:tip-unreadable") ttu++; else if (rsn == "no-validated-tip") tnv++ }
        if (isT) tlt++
        if (isE) {
            nE++; ecat[c]++
            eval_line(i)
            if (gl[i, 19] == "ok" && gl[i, 16] == "unrelated" && c == "merge-or-proof") { na++; al[na] = "evaluation " gl[i, 4] }
        }
    }
    for (j = 1; j <= nsid; j++) {
        sid = sidl[j]; ev = s_eval[sid]
        if (s_at[sid] < w0 || ev == "-") continue
        if (!(ev in ge)) bad("status-log line of sid " sid " has eval " ev " with no gate-log line")
        else if ((ev in evline) && !((ev SUBSEP sid) in evsid)) bad("status-log sid " sid " is not listed by evaluation " ev)
    }
    for (i = 1; i <= g; i++) if (inw[i] && gl[i, 5] == "outcome" && gl[i, 10] == "merged" && !((gl[i, 6] SUBSEP gl[i, 7]) in mset)) bad("outcome merged for PR " gl[i, 6] " head " gl[i, 7] " matches no GitHub merge in the window")
    for (m = 1; m <= mn; m++) {
        n = m_n[m]; h = m_h[m]; key = n SUBSEP h
        if (oc[key] > 1) { bad("PR " n " head " h ": " oc[key] " outcome merged lines"); continue }
        if (oc[key] == 1) { merged_check(m); continue }
        if (unattributed(n, h, m_at[m])) { bad("PR " n " head " h " merged by " m_by[m] " is unattributed: a station run left an unresolved merge command"); continue }
        nug++; ugl[nug] = "PR " n " head " h " mergedBy " m_by[m] (un_reasons != "" ? " not-merged: " un_reasons : "")
    }
    split("pass merge-or-proof re-run unavailable unrecognized", cn, " ")
    printf "SHADOW-REPORT since=%s window-merges=%d\n", since, mn
    printf "E=%d D=%d\n", nE, nD
    line = "category over E:"; for (j = 1; j <= 5; j++) line = line " " cn[j] " " ecat[cn[j]] + 0 "/" nE; print line
    line = "category over D:"; for (j = 1; j <= 5; j++) line = line " " cn[j] " " dcat[cn[j]] + 0 "/" nD; print line
    printf "evidence over E: ok=%d none=%d partial=%d\n", nok, nnone, npart
    printf "deciding tip checks: main-moved-at-merge=%d tip-unreadable=%d no-validated-tip=%d terminal-late-tip=%d\n", tmm, ttu, tnv, tlt
    printf "non-deciding: moved=%d tip-pass=%d skip=%d outcome=%d\n", nmoved, ntp, nskip, noutcome
    printf "shadow merges: %d\n", shadow
    printf "ungated merges: %d\n", nug
    for (j = 1; j <= nug; j++) print "  ungated " ugl[j]
    printf "static-base differences: %d\n", nsb
    unrec = (dcat["unavailable"] + dcat["re-run"])
    printf "criterion (a) merge-or-proof on unrelated: %d/%d\n", na, nE
    printf "criterion (b) INTERACTION floors not recoverable: %d\n", nb
    for (j = 1; j <= nb && j <= 20; j++) print "  " bl[j]
    printf "criterion (c) unavailable+re-run over D: %d/%d (%s %%)\n", unrec, nD, pct(unrec, nD)
    printf "criterion (d) shadow merges: %d (need 30)\n", shadow
    for (j = 1; j <= nbad && j <= 60; j++) print "INCOMPLETE: " badl[j]
    if (nbad > 60) printf "INCOMPLETE: +%d more\n", nbad - 60
    if (nbad > 0) { print "SHADOW INCOMPLETE"; exit 2 }
    if (na > 0 || nb > 0 || unrec * 100 > 2 * nD || shadow < 30) {
        if (na > 0) print "MISS: (a) " na " evaluation(s) would demand an update-branch or proof round on an unrelated pair"
        if (nb > 0) print "MISS: (b) " nb " INTERACTION record(s) with an unrecoverable floor"
        if (unrec * 100 > 2 * nD) print "MISS: (c) unavailable and re-run decisions exceed 2 %"
        if (shadow < 30) print "MISS: (d) fewer than 30 shadow merges"
        print "SHADOW MISS"; exit 1
    }
    print "SHADOW PASS"; exit 0
}
AWK
}

sr_sha() { sha256_stdin; }

sr_reason() { printf '%s\n' "$1" >> "$SR/reasons.txt"; }

sr_walk() {
    local name="$1" strict="$2" dir="$3" cur first hdr prev lines sha plines psha list="" n=0 f w0i g gens gr
    w0i=$(jq -rn --argjson e "$SR_W0" '$e | todate' 2> /dev/null) || w0i=""
    cur="$dir/$name"
    : > "$SR/$name.tsv"
    if [ ! -f "$cur" ]; then
        gens=0; for g in "$dir/$name".2*; do [ -e "$g" ] && gens=1; done
        if [ -e "$cur.next" ] || [ "$gens" = 1 ]; then sr_reason "$name: current file missing (rotation interrupted)"; return 0; fi
        [ "$strict" = 1 ] && sr_reason "$name: no log at all, nothing at or before $SR_SINCE"
        return 0
    fi
    while :; do
        n=$((n + 1))
        [ "$n" -le 1000 ] || { sr_reason "$name: generation chain too long"; break; }
        list="$cur"$'\n'"$list"
        first=$(awk -F'\t' '!/^#/ { print $1; exit }' "$cur")
        if [ -n "$first" ] && [ "$first" != "${first#[0-9][0-9][0-9][0-9]-}" ] && { [ "$first" = "$w0i" ] || [ "$(printf '%s\n%s\n' "$first" "$w0i" | LC_ALL=C sort | head -n 1)" = "$first" ]; }; then break; fi
        hdr=$(sed -n 1p "$cur")
        case "$hdr" in
            "# prev="*" lines="*" sha256="*)
                prev=${hdr#\# prev=}; prev=${prev%% *}
                lines=${hdr#* lines=}; lines=${lines%% *}
                sha=${hdr##* sha256=}
                case "$prev" in "$name".[0-9]*Z) ;; *) sr_reason "$name: bad generation name in $(basename "$cur")"; break ;; esac
                if [ ! -f "$dir/$prev" ]; then sr_reason "$name: generation $prev is missing (broken chain)"; break; fi
                plines=$(wc -l < "$dir/$prev" | tr -d ' ')
                psha=$(sr_sha < "$dir/$prev")
                if [ "$plines" != "$lines" ] || [ "$psha" != "$sha" ]; then sr_reason "$name: generation $prev does not match its recorded lines and hash (broken chain)"; break; fi
                cur="$dir/$prev" ;;
            *)
                [ "$strict" != 1 ] || sr_reason "$name: the earliest retained line is later than $SR_SINCE"
                break ;;
        esac
    done
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        gr=0; grep -v '^#' "$f" >> "$SR/$name.tsv" || gr=$?
        [ "$gr" -le 1 ] || sr_reason "$name: $(basename "$f") could not be read"
    done <<EOF
$list
EOF
}

cmd_shadow_report() {
    local since="" dir nwo def rc=0 n
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --since) since="${2:-}"; shift 2 || exit 2 ;;
            *) echo "current-base-interaction: unknown argument $1" >&2; exit 2 ;;
        esac
    done
    command -v jq > /dev/null 2>&1 || { echo "current-base-interaction: shadow-report needs jq" >&2; exit 2; }
    case "$since" in
        ''|*[!0-9]*) SR_W0=$(jq -rn --arg s "$since" '$s | fromdateiso8601' 2> /dev/null) || SR_W0="" ;;
        *) SR_W0="$since" ;;
    esac
    case "$SR_W0" in ''|*[!0-9]*) echo "current-base-interaction: --since needs an ISO-8601 UTC time (2026-12-08T10:00:00Z) or epoch seconds" >&2; exit 2 ;; esac
    SR_SINCE="$since"
    # shellcheck source=../../lib/interaction-call.sh
    . "$LIB/interaction-call.sh" || { echo "current-base-interaction: interaction-call.sh unloadable" >&2; exit 2; }
    SR=$(himmel_tmp_mkdir shadow-report) || { echo "current-base-interaction: no scratch" >&2; exit 2; }
    : > "$SR/reasons.txt"
    dir=$(rec_dir)
    sr_walk gate.log 1 "$dir"
    sr_walk status.log 0 "$dir"
    awk -F'\t' '{ print $10 "\t" $11 }' "$SR/gate.log.tsv" | LC_ALL=C sort -u | while IFS=$'\t' read -r res rsn; do
        [ -n "$res" ] && [ -n "$rsn" ] || continue
        printf '%s\t%s\t%s\n' "$res" "$rsn" "$(interaction_reason_category "$res" "$rsn")"
    done > "$SR/cat.tsv"
    : > "$SR/floors.txt"
    if [ -d "$dir/floors" ]; then
        if [ -r "$dir/floors" ] && [ -x "$dir/floors" ]; then
            for g in "$dir/floors"/*; do [ -f "$g" ] && [ -r "$g" ] && [ -s "$g" ] && basename "$g" >> "$SR/floors.txt"; done
        else
            sr_reason "floors: unreadable"
        fi
    fi
    : > "$SR/merges.tsv"
    nwo=$(rb_nwo) || { sr_reason "GitHub: no origin repository to read merges from"; nwo=""; }
    def=$(ag symbolic-ref -q --short refs/remotes/origin/HEAD 2> /dev/null) || def=""  # swallow-ok: no origin HEAD falls back to main
    def="${def#origin/}"; [ -n "$def" ] || def=main
    if [ -n "$nwo" ]; then
        RB_DEADLINE=$((SECONDS + 90)) RB_WHY=""
        if rb_gh "$SR/prs.json" pr list --repo "$nwo" --state merged --base "$def" --search "merged:>=$(jq -nr --argjson w "$SR_W0" '($w - 86400) | todate[0:10]')" --limit 1000 --json number,mergedAt,headRefOid,baseRefName,mergedBy; then
            n=$(jq -r 'length' "$SR/prs.json" 2> /dev/null) || n=""
            case "$n" in ''|*[!0-9]*) sr_reason "GitHub: the merge list is not JSON" ;; *)
                [ "$n" -lt 1000 ] || sr_reason "GitHub: 1000 merges returned, the list may be truncated"
                jq -r --arg d "$def" --argjson w "$SR_W0" '.[] | select(.baseRefName == $d) | [.number, (.mergedAt | fromdateiso8601), .headRefOid, .baseRefName, (.mergedBy.login // "-")] | select(.[1] >= $w) | @tsv' "$SR/prs.json" > "$SR/merges.tsv" 2> /dev/null || sr_reason "GitHub: the merge list is malformed" ;;
            esac
        else
            sr_reason "GitHub: reading the merged PRs failed (${RB_WHY:-gh-failed})"
        fi
    fi
    sr_prog > "$SR/prog.awk"
    awk -F'\t' -v w0="$SR_W0" -v since="$SR_SINCE" -f "$SR/prog.awk" \
        kind=reasons "$SR/reasons.txt" kind=cat "$SR/cat.tsv" kind=floors "$SR/floors.txt" kind=merges "$SR/merges.tsv" \
        kind=status "$SR/status.log.tsv" kind=gate "$SR/gate.log.tsv" || rc=$?
    rm -rf "$SR"
    exit "$rc"
}

case "${1:-}" in
    shadow-report) shift; cmd_shadow_report "$@" ;;
    classify) [ "$#" -ge 3 ] || { sed -n '2,15p' "$SELF" >&2; exit 2; }; shift; cmd_classify "$@" ;;
    prove) [ "$#" -ge 3 ] || { sed -n '2,15p' "$SELF" >&2; exit 2; }; shift; cmd_prove "$@" ;;
    status) [ "$#" -ge 3 ] || { sed -n '2,15p' "$SELF" >&2; exit 2; }; shift; cmd_status "$@" ;;
    replay) shift; cmd_replay "$@" ;;
    *) sed -n '2,15p' "$SELF" >&2; exit 2 ;;
esac
