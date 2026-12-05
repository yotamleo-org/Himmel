#!/usr/bin/env bash
# scripts/handover/chief-kit/current-base-interaction.sh - does a PR that is green alone
# break the main it merges into? A one-hop classifier, a machine floor of suites, and the
# paired-control executor that proves the floor on a scratch combined tree.
#
#   current-base-interaction.sh classify <pr> <head> [--since <B0>] [--judge <qid>]
#   current-base-interaction.sh prove    <pr> <head> [--judge <qid>]
#   current-base-interaction.sh status   <pr> <head> [--b0 <sha> --proof <none|disjoint|proof:sha>] [--judge <qid>]
#   current-base-interaction.sh replay   [--limit <n>] [--witness <h> <b> <inc> <suite>|none] [--recall on|off]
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

sg() { env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR git -C "$S/repo" -c core.hooksPath=/dev/null "$@"; }
sgt() { GIT_TERMINAL_PROMPT=0 ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" 300} env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR git -C "$S/repo" -c core.hooksPath=/dev/null "$@"; }
ag() { env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR git -C "$ANCHOR" "$@"; }
sha256_stdin() { _go_sha256; }
is_suite() { printf '%s\n' "$1" | grep -qE "$SUITE_RE"; }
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

classify_core() {
    local since="$1" judge="$2" n1 n2 n3 f
    CLASS="" REASON="" EDGES="" FLOOR="" PROVABLE="" RTOUCH="" CEIL=0 T="" TP=""
    H=$(sg rev-parse --verify -q refs/h) || { uk fetch; return 1; }
    B=$(sg rev-parse --verify -q refs/b) || { uk fetch; return 1; }
    [ "$H" = "$HEAD_ARG" ] || { uk fetch; return 1; }
    r_set || { uk missing-object; return 1; }
    if [ "${INTERACTION_REPLAY:-0}" != 1 ] && wiring_stale; then uk anchor-stale; return 1; fi
    DEADLINE=$((SECONDS + CLASSIFY_LIMIT))
    A=$(sg merge-base "$B" "$H" 2>/dev/null) || { uk missing-object; return 1; }  # swallow-ok: failure is UNKNOWN missing-object
    B0="${since:-$A}"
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

classify_print() {
    printf 'class=%s\n' "$CLASS"
    printf 'head=%s\nbase=%s\nmerge_base=%s\nb0=%s\n' "$H" "$B" "$A" "$B0"
    [ -z "$REASON" ] || printf 'reason=%s\n' "$REASON"
    case "$CLASS" in
        INTERACTION)
            printf 'edges=%s\nfloor=%s\nfloor_provable=%s\ncombined_tree=%s\ncombined_commit=%s\n' "$EDGES" "$FLOOR" "$PROVABLE" "$T" "$TP" ;;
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
    if [ -n "$since" ] && ! sg cat-file -e "$since^{commit}" 2>/dev/null; then
        GIT_TERMINAL_PROMPT=0 ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" 120} env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE git -C "$S/repo" -c core.hooksPath=/dev/null fetch -q --no-tags "$(ag config --local remote.origin.url)" "$since" > /dev/null 2>&1 || true  # swallow-ok: a failed top-up fetch surfaces as a missing object later
    fi
    classify_core "$since" "$judge" || true
    CSECS=$((SECONDS - t0))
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

rec_matches() {
    local f="$1" base="$2" judge="${3:--}" cid
    rec_mac_ok "$f" || return 1
    [ "$(rec_field "$f" schema)" = himmel-interaction-proof-v2 ] || return 1
    [ "$(rec_field "$f" head_sha)" = "$H" ] && [ "$(rec_field "$f" pr)" = "$PR" ] || return 1
    [ "$(rec_field "$f" base_sha)" = "$base" ] || return 1
    [ "$(rec_field "$f" judge_qid)" = "$judge" ] || return 1
    cid=$(classifier_id) || return 1
    [ "$(rec_field "$f" classifier_id)" = "$cid" ] || return 1
    if [ "$base" = "$B" ] && [ -n "$T" ]; then
        [ "$(rec_field "$f" combined_tree_sha)" = "$T" ] || return 1
        [ "$(rec_field "$f" floor_sha256)" = "$(floor_sha)" ] || return 1
    fi
    return 0
}

caller_refused() {
    local relay
    chief_worker && return 0
    relay=$(printf '%s' "${HIMMEL_CONSOLE_RELAY:-}" | LC_ALL=C tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')
    case "$relay" in ''|0|false|off|no) return 1 ;; esac
    return 0
}

suite_in_side() { sg ls-tree "$1" -- "$2" 2>/dev/null | grep -q .; }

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
        || grep -qE "^\[NO-RETRY\] (\./)?${esc} .*exceeded its [0-9]+s cap" "$dir/log" || grep -qE "^CAP-FAIL (\./)?${esc}( |\$)" "$dir/log" || [ "$mrc" = 124 ]; then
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
            if [ "$st_final" = flaky ] && prior_flaky "$rec" "$s"; then st_final=timeout; fi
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
    caller_refused && { echo "current-base-interaction: prove is chief-only - a console leg or relay never produces combined proof" >&2; exit 3; }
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
    body=$(printf 'schema=himmel-interaction-proof-v2\npr=%s\nhead_sha=%s\nbase_sha=%s\nmerge_base=%s\ncombined_tree_sha=%s\ncombined_commit_sha=%s\nclass=INTERACTION\nedges=%s\nfloor=%s\nfloor_sha256=%s\njudge_qid=%s\n%s\nsuites_run=%s\nexit_codes=%s\nresult=%s\nkind=%s\nreason=%s\nclassifier_id=%s\nrunner=current-base-interaction.sh@%s\nsigner=chief\nfamily=%s\nat=%s' \
        "$PR" "$H" "$B" "$A" "$T" "$TP" "$EDGES" "$FLOOR" "$fsha" "${judge:--}" "$lines" "$n" "$rcs" "$res" "$kind" "$reason" "$cid" "$(ag rev-parse HEAD 2>/dev/null)" "${HIMMEL_VERDICT_MODEL:-unknown}" "$(date -u +%Y-%m-%dT%H:%M:%SZ)")  # swallow-ok: the record head is advisory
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

status_refuse() { printf 'INTERACTION-REFUSED reason=%s\n' "$1"; [ -z "${2:-}" ] || printf 'NEXT: %s\n' "$2"; exit "${3:-1}"; }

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
    prove_cmd="bash $ANCHOR/scripts/handover/chief-kit/current-base-interaction.sh prove $PR $HEAD_ARG${judge:+ --judge $judge}"
    run_classify "$b0" "$judge" || true
    case "$CLASS" in
        UNKNOWN) status_refuse "blocked-retry:$REASON" "re-run status (anchor-stale: update the anchor checkout to origin main first)" 2 ;;
        CONFLICT) status_refuse conflict "the PR is behind main with a conflict: merge main in" 5 ;;
        NONE|DISJOINT)
            case "$proof" in
                proof:*)
                    f="$(rec_dir)/$PR.$H.$b0"
                    psha=$(sha256_stdin < "$f" 2>/dev/null) || psha=""  # swallow-ok: an unreadable file is an unmatched proof
                    if [ "$psha" != "${proof#proof:}" ] || ! rec_matches "$f" "$b0" "${judge:--}" || [ "$(rec_field "$f" result)" != PASS ]; then status_refuse "proof" "$prove_cmd" 1; fi
                    printf 'INTERACTION base=%s class=%s proof=%s\n' "$B" "$CLASS" "${proof#proof:}"; exit 0 ;;
            esac
            printf 'INTERACTION base=%s class=%s proof=-\n' "$B" "$CLASS"; exit 0 ;;
    esac
    f="$(rec_dir)/$PR.$H.$B"
    if [ -f "$f" ] && rec_matches "$f" "$B" "${judge:--}"; then
        res=$(rec_field "$f" result); kind=$(rec_field "$f" kind)
        case "$res" in
            PASS) printf 'INTERACTION base=%s class=INTERACTION proof=%s\n' "$B" "$(sha256_stdin < "$f")"; exit 0 ;;
            FAIL) status_refuse fail "the PR fails with main merged in: merge main in and fix" 1 ;;
            BLOCKED)
                [ "$kind" != budget ] || status_refuse blocked-budget "the floor is over budget: merge main into the branch, then re-run its checks" 1
                status_refuse "blocked-$kind" "$prove_cmd" 1 ;;
            *) status_refuse "blocked-$kind" "$prove_cmd" 1 ;;
        esac
    fi
    for f in "$(rec_dir)/$PR.$H".*; do
        [ -f "$f" ] || continue
        b1=$(rec_field "$f" base_sha)
        [ -n "$b1" ] && [ "$b1" != "$B" ] || continue
        rec_matches "$f" "$b1" "${judge:--}" && [ "$(rec_field "$f" result)" = PASS ] || continue
        sg merge-base --is-ancestor "$b1" "$B" 2>/dev/null || continue
        sg cat-file -e "$b1^{commit}" 2>/dev/null || continue
        if carry_disjoint "$b1"; then
            printf 'INTERACTION base=%s class=INTERACTION proof=%s\n' "$B" "$(sha256_stdin < "$f")"; exit 0  # read-sink-ok: $f is a record under the handover lock dir, matched by rec_matches before this read
        fi
    done
    status_refuse interaction "$prove_cmd" 1
}

carry_disjoint() {
    local b1="$1" saved_b0="$B0" cls
    classify_core "$b1" "$judge" || true
    cls="$CLASS"
    B0="$saved_b0"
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
    local pr="$1" h="$2" b="$3" t0 s res kind reason rec=""
    R_CLASS="" R_EDGES="" R_FLOOR="" R_FSECS=0 R_FRES=- R_FKIND=- R_CSECS=0 R_A=""
    PR="$pr" HEAD_ARG="$h"
    sg update-ref refs/h "$h" && sg update-ref refs/b "$b" || return 1
    rm -rf "$W"; mkdir -p "$W"
    t0=$SECONDS
    classify_core "" "" || true
    R_CSECS=$((SECONDS - t0))
    R_CLASS="$CLASS" R_EDGES="${EDGES:--}" R_A="${A:--}"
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

replay_row() { printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$R_A" "$2" "$R_CLASS" "$R_EDGES" "${R_FLOOR:--}" "$R_FSECS" "$R_FRES" "$R_FKIND" "$R_CSECS"; }

replay_witness() {
    local wh="$1" wb="$2" winc="$3" wsuite="$4" h b inc ok=1 why="" budgeted=0
    h=$(sg rev-parse --verify -q "$wh^{commit}") || h=""
    b=$(sg rev-parse --verify -q "$wb^{commit}") || b=""
    inc=$(sg rev-parse --verify -q "$winc^{commit}") || inc=""
    if [ -z "$h" ] || [ -z "$b" ] || [ -z "$inc" ]; then printf 'T1 witness MISS (commits not in the object store)\n'; return 1; fi
    replay_one witness "$h" "$b" || { printf 'T1 witness MISS (replay failed)\n'; return 1; }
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
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --limit) limit="${2:-}"; shift 2 || exit 2 ;;
            --recall) recall="${2:-}"; shift 2 || exit 2 ;;
            --witness)
                if [ "${2:-}" = none ]; then wit=none; shift 2
                else [ "$#" -ge 5 ] || { echo "current-base-interaction: --witness needs <h> <b> <inc> <suite> or none" >&2; exit 2; }; wit="$2 $3 $4 $5"; shift 5; fi ;;
            *) echo "current-base-interaction: unknown argument $1" >&2; exit 2 ;;
        esac
    done
    case "$limit" in ''|*[!0-9]*|0) echo "current-base-interaction: --limit must be a positive number" >&2; exit 2 ;; esac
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
        replay_one "$n" "$h" "$b" || continue
        replay_row "$n" "$b" >> "$S/rows.tsv"
        printf '%s\t%s\t%s\t%s\n' "$n" "$p" "$b" "$h" >> "$S/pairmeta.tsv"
        rows=$((rows + 1))
    done < "$S/cand.tsv"
    out="$(rec_dir)/replay-$main12.tsv"
    mkdir -p "$(rec_dir)" || exit 2
    { printf 'pr\tA\tB\tclass\tedges\tfloor\tfloor_fast_secs\tfloor_result\tblocked_kind\tclassify_secs\n'; cat "$S/rows.tsv"; } | atomic_write "$out" || exit 2
    printf 'replay main=%s limit=%s out=%s\n' "$main12" "$limit" "$out"
    if [ -s "$S/x2.all" ]; then
        atomic_write "${out%.tsv}.x2.tsv" < "$S/x2.all" || exit 2
        printf 'X2 edges remaining (pr, source, target) in %s:\n' "${out%.tsv}.x2.tsv"
        head -n 60 "$S/x2.all"
    fi
    if [ "$wit" = none ]; then printf 'T1 witness NOT-EVALUATED (disabled)\n'; t1_rc=2
    else
        # shellcheck disable=SC2086
        replay_witness $wit || t1_rc=$?
    fi
    replay_stats "$S/rows.tsv" || stats_rc=$?
    if [ "$recall" = on ]; then replay_recall "$nwo" "$def" || t7_rc=$?; else printf 'T7 recall NOT-EVALUATED (disabled)\n'; t7_rc=2; fi
    if [ "$t1_rc" -eq 1 ] || [ "$stats_rc" -eq 1 ] || [ "$t7_rc" -eq 1 ]; then echo "REPLAY MISS"; exit 1; fi
    if [ "$t1_rc" -ne 0 ] || [ "$stats_rc" -ne 0 ] || [ "$t7_rc" -ne 0 ]; then echo "REPLAY INCOMPLETE"; exit 2; fi
    echo "REPLAY PASS"
    exit 0
}

case "${1:-}" in
    classify) [ "$#" -ge 3 ] || { sed -n '2,15p' "$SELF" >&2; exit 2; }; shift; cmd_classify "$@" ;;
    prove) [ "$#" -ge 3 ] || { sed -n '2,15p' "$SELF" >&2; exit 2; }; shift; cmd_prove "$@" ;;
    status) [ "$#" -ge 3 ] || { sed -n '2,15p' "$SELF" >&2; exit 2; }; shift; cmd_status "$@" ;;
    replay) shift; cmd_replay "$@" ;;
    *) sed -n '2,15p' "$SELF" >&2; exit 2 ;;
esac
