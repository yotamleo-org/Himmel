#!/usr/bin/env bash

set -uo pipefail
die() { echo "prepublish: $*" >&2; exit 2; }
case "${HIMMEL_REPO:-}" in /*) ;; *) die "use an absolute HIMMEL_REPO" ;; esac
anchor=$HIMMEL_REPO/scripts
# shellcheck disable=SC1091
if ! { [ -r "${BASH_SOURCE[0]%/*}/../hooks/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/../hooks/lib/hook-jq.sh"; } 2>/dev/null; then echo "pr-check-prepublish.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
# shellcheck disable=SC1091
{ . "$anchor/lib/review-default-base.sh" && . "$anchor/lib/tests-github.sh"; } || exit 2
tests_github=0
# shellcheck disable=SC1091
. "$anchor/lib/git-clean.sh" || exit 2
git_env_scrub
export GIT_NO_REPLACE_OBJECTS=1
if ! base=$(cr_default_base_ref); then
    if [ "$#" = 1 ] && [ "$1" = active ]; then
        git rev-parse --git-dir >/dev/null || exit 2
        # shellcheck disable=SC1091
        . "$anchor/lib/pr-head-reviewed.sh" || exit 2
        rc=0
        pr_default_has_prepublish . || rc=$?
        if [ "$rc" = 3 ]; then echo inactive; exit 3; fi
    fi
    die "cannot resolve origin default branch"
fi
db=${base#refs/remotes/origin/}
if [ "${1:-}" = active ]; then
    [ "$#" = 1 ] || die "active takes no arguments"
    entry=$(git ls-tree --full-tree "$base" -- scripts/cr/pr-check-prepublish.sh) || die "cannot inspect default tree"
    if [ -z "$entry" ]; then echo inactive; exit 3; fi
    echo active
    exit 0
fi
common=$(git rev-parse --path-format=absolute --git-common-dir) || exit 2
tip=$(git rev-parse --verify HEAD) || exit 2
branch=$(git symbolic-ref --quiet --short HEAD) || die "need a named branch"
export SHARED_BRANCH_LOCK_NS=himmel-prepublish
lock="$anchor/lib/shared-branch-lock.sh"
locked=0 failed=0 hard=0 deferred=0 suite_deferred=0 evidence_failed=0 range_bad=0 checking=0 ev_keys=""
net_timeout=${PREPUBLISH_NET_TIMEOUT:-30}
case "$net_timeout" in ""|*[!0-9]*|0*) net_timeout=30 ;; esac
# shellcheck disable=SC1091
. "$anchor/lib/prim.sh" || exit 2
tmp=$(tmpdir) || die "no scratch directory"
ns_pids=()
# shellcheck disable=SC2329
stop_workers() {
    local pid n=0 alive
    for pid in ${ns_pids[@]+"${ns_pids[@]}"}; do kill -TERM -- "-$pid" 2>/dev/null; done
    while [ "$n" -lt 30 ]; do
        alive=0
        for pid in ${ns_pids[@]+"${ns_pids[@]}"}; do if kill -0 -- "-$pid" 2>/dev/null; then alive=1; fi; done
        [ "$alive" = 1 ] || break
        sleep 0.1
        n=$((n + 1))
    done
    for pid in ${ns_pids[@]+"${ns_pids[@]}"}; do kill -KILL -- "-$pid" 2>/dev/null; done
    ns_pids=()
}
# shellcheck disable=SC2329
cleanup() {
    stop_workers
    rm -rf "$tmp"
    if [ "$checking" = 1 ] && [ "$failed" != 0 ] && [ -n "${cert:-}" ]; then rm -f "$cert"; fi
    if [ "$locked" = 1 ]; then bash "$lock" release . "$branch"; fi
}
trap cleanup EXIT
fail() { if [ "$1" = evidence ]; then evidence_failed=1; fi; printf 'FAIL %s: %s -> %s\n' "$1" "$2" "$3"; failed=1; hard=1; }
pass() { printf 'PASS %s\n' "$1"; }
skip() { printf 'SKIP %s %s\n' "$1" "$2"; }
defer() { printf 'DEFER %s: %s -> %s\n' "$1" "$2" "$3"; failed=1; deferred=1; }

inventory() {
    cat <<'GATES'
tree ci/check-test-ratchet.sh range
tree ci/check-host-file-read-sinks.sh range
tree hooks/check-unchecked-mktemp.sh range
tree ci/check-commit-range.sh base
tree ci/check-hooks-on-pr-range.sh platforms
tree ci/check-hooks-on-pr-range.sh security
tree docs/check-version-timing-words.sh added
base ci/shellcheck-pr-range.sh base
base ci/check-hardcoded-env-values.sh base ci/hardcoded-env-values-allow.txt
base lint/check-history-comments.sh range lint/ticket-refs.awk lint/ticket-ref-allow.tsv
base lint/check-new-ticket-ids.sh range lint/ticket-refs.awk lint/ticket-ref-allow.tsv
base lint/check-new-comments.sh range lint/comment-count.awk lint/ticket-refs.awk lint/ticket-ref-allow.tsv
base lint/check-platform-dropped.sh range lint/platform-dropped-allow.json handover/chief-kit/platform-dropped.re
base lint/check-no-tmp-literal.sh range lint/no-tmp-literal-allow.tsv
base lint/check-no-npx-test-tools.sh range
exclude ci/pr-plan.sh CI job selection needs the event payload
exclude lint/skill-lint.sh CI selects full or incremental lint from the event and workflow changes
GATES
}

shellcheck_scope() {
    local v=${PREPUBLISH_SHELLCHECK_SCOPE:-} cfg=${HIMMEL_CONFIG_DIR:-$HOME/.himmel}/config.json
    if [ -z "$v" ] && [ -f "$cfg" ] && [ ! -L "$cfg" ] && command -v jq > /dev/null 2>&1; then
        v=$(jq -r '.policy.PREPUBLISH_SHELLCHECK_SCOPE // empty | strings' "$cfg" 2> /dev/null) || v=""
    fi
    case "$v" in
        touched|closure) printf '%s\n' "$v" ;;
        "") echo closure ;;
        *) echo "prepublish: unknown PREPUBLISH_SHELLCHECK_SCOPE, using closure" >&2; echo closure ;;
    esac
}
shellcheck_cache_dir() {
    local d=${SHELLCHECK_RESULT_CACHE:-$HOME/.himmel/state/shellcheck-cache}
    [ -L "$d" ] && return 1
    mkdir -p "$d" 2> /dev/null && [ -w "$d" ] && printf '%s\n' "$d"
}

gate() (
    local src=$1 path=$2 form=$3 dir=scripts file
    shift 3
    if [ "$src" = base ]; then
        dir=$tmp/scripts
        for file in "$path" "$@"; do
            mkdir -p "$dir/${file%/*}" && git show "$mb:scripts/$file" > "$dir/$file" && [ -s "$dir/$file" ] || exit 2
        done
    fi
    case "$form" in
        platforms|security|base)
            export TICKET_ID_REQUIRED=1 JIRA_PROJECT_KEY=HIMMEL
            unset TICKET_ID_TRUSTED_AUTHOR ;;
    esac
    case "$form" in
        platforms|security) set -- --attest "$form" --base "$mb" ;;
        range|added) set -- "--$form" "$mb" ;;
        base) set -- "$mb" ;;
        *) exit 2 ;;
    esac
    local -a wrap=()
    if [ "$path" = ci/shellcheck-pr-range.sh ]; then
        wrap=(bash "$anchor/lib/cgroup-run.sh" --kind suite --)
        if cdir=$(shellcheck_cache_dir); then export SHELLCHECK_RESULT_CACHE=$cdir; else unset SHELLCHECK_RESULT_CACHE; fi
        if [ "$(shellcheck_scope)" = touched ]; then
            if grep -q -e '--touched' "$dir/$path"; then
                set -- --touched "$@"
            else
                echo "prepublish: base shellcheck-pr-range.sh has no touched scope yet, running the closure" >&2
            fi
        fi
    fi
    ${wrap[@]+"${wrap[@]}"} bash "$dir/$path" "$@"
)
ranges() {
    local phase=${1:-all} src path form deps bad=0
    local -a dep_arr
    while read -r src path form deps; do
        [ "$src" != exclude ] || continue
        [ "$phase" != cheap ] || [ "$path" != ci/shellcheck-pr-range.sh ] || continue
        [ "$phase" != slow ] || [ "$path" = ci/shellcheck-pr-range.sh ] || continue
        IFS=' ' read -r -a dep_arr <<< "$deps"
        if ! gate "$src" "$path" "$form" ${dep_arr[@]+"${dep_arr[@]}"} </dev/null > "$tmp/out" 2>&1; then
            cat "$tmp/out"
            fail range-gates "${path##*/} $form" "fix the reported violation"
            bad=1 range_bad=1
        fi
    done < <(inventory)
    if [ "$phase" != cheap ] && [ "$bad" = 0 ] && [ "$range_bad" = 0 ]; then pass range-gates; fi
}
review() {
    if bash "$anchor/cr/clear-review-marker.sh" --pre-push --tip "$tip" "$branch"; then
        pass review
    else
        fail review "review incomplete" "bash \"$anchor/cr/pr-check-collect.sh\" --prepublish, adjudicate the findings, then bash \"$anchor/cr/pr-check-finish.sh\" --prepublish --head $tip --verdicts <file> --suites <file>"
        return 1
    fi
}
clean() {
    local state
    state=$(git status --porcelain) && [ -z "$state" ] &&
        [ "$(git symbolic-ref HEAD)" = "refs/heads/$branch" ] && [ "$(git rev-parse "refs/heads/$branch")" = "$tip" ]
}

delta_head() {
    if git merge-base --is-ancestor "$1" "$tip" 2>/dev/null; then echo "$tip"; return; fi
    git cat-file -e "$1^{commit}" 2>/dev/null || return 1
    GIT_AUTHOR_DATE='@0 +0000' GIT_COMMITTER_DATE='@0 +0000' git -c user.name=prepublish -c user.email=prepublish@localhost \
        commit-tree "$tip^{tree}" -p "$1" -m 'prepublish delta' </dev/null
}
reuse() {
    local old suite rc to rewritten=0
    [ -s "$log" ] || return 0
    awk '{last[$2]=$0; at[$2]=NR} END {for (s in last) print at[s], last[s]}' "$log" | sort -rn | cut -d ' ' -f 2- > "$tmp/latest" || return 1
    while read -r old suite rc; do
        [[ "$rc" = 0 && "$old" =~ ^[0-9a-f]{40}$ ]] || continue
        grep -Fxq -- "$suite" "$tmp/impacted" || continue
        if [ "$old" != "$tip" ]; then
            [ ! -e "$tmp/$old.no" ] || continue
            if [ ! -f "$tmp/$old" ]; then
                to=$(delta_head "$old") || { : > "$tmp/$old.no"; continue; }
                if [ "$to" = "$tip" ]; then
                    bash "$impact" "$old..$to" > "$tmp/$old" || return 1
                else
                    rewritten=$((rewritten + 1))
                    if [ "$rewritten" -gt 1 ] || ! bash "$impact" "$old..$to" > "$tmp/$old"; then : > "$tmp/$old.no"; continue; fi
                fi
                git diff --name-only --no-renames "$old" "$tip" >> "$tmp/$old" || return 1
            fi
            grep -Fxq -- "$suite" "$tmp/$old" && continue
        fi
        printf '%s\n' "$suite" >> "$tmp/passed" || return 1
        printf '[REUSED] %s (passed at %s, no input changed since)\n' "$suite" "${old:0:12}"
    done < "$tmp/latest"
}

station_runner() {
    SUITE_TIER_MODE=all SUITE_REPORT_PR="" SUITE_CHANGED_SINCE="" SUITE_MANIFEST="" SUITE_IMPACTED_FROM_BASE="" SUITE_LOCK_WAIT="${SUITE_LOCK_WAIT:-600}" \
        env -u GIT_NO_REPLACE_OBJECTS bash scripts/ci/run-shell-tests.sh "$@"
}
offbox_batch() {
    local client=$anchor/cr/pr-check-offbox.sh jobs suite verdict code rc=0
    local -a caps=(--cap SUITE_RUN_BUDGET=3000)
    bash "$client" enabled || return 0
    : >> "$log" || return 1
    awk -v tip="$tip" 'FILENAME==ARGV[1] {seen[$0];next} FILENAME==ARGV[2] {if ($1==tip) last[$2]=$3;next} /\.sh$/ && !($0 in seen) && !last[$0]' \
        "$tmp/passed" "$log" "$1" > "$tmp/offbox-list" || return 1
    [ -s "$tmp/offbox-list" ] || return 0
    if [ -n "${SUITE_PARALLEL_DENY:-}" ]; then echo "OFFBOX none: SUITE_PARALLEL_DENY is set" >&2; return 0; fi
    if ! jobs=$(station_runner --print-jobs .); then echo "OFFBOX none: the runner gave no number of jobs" >&2; return 0; fi
    [ -z "${SUITE_TIMEOUT:-}" ] || caps+=(--cap "SUITE_TIMEOUT=$SUITE_TIMEOUT")
    bash "$client" run --mode batch --base "$mb" --head "$tip" --list "$tmp/offbox-list" --jobs "$jobs" --out "$tmp/offbox" "${caps[@]}" || return 0
    while IFS=$'\t' read -r suite verdict code _; do
        printf '%s %s %s\n' "$tip" "$suite" "$code" >> "$log" || return 1
        if [ "$verdict" = pass ]; then
            printf '%s\n' "$suite" >> "$tmp/passed" || return 1
            printf '[OFFBOX] %s\n' "$suite"
        else
            printf '%s\n' "$suite" >> "$tmp/failed" || return 1
            awk -v s="$suite" '/^(\[|== )/ {show = $1=="[FAIL]" && $2==s} show' "$tmp/offbox/canary.log"
            rc=1
        fi
    done < "$tmp/offbox/verdicts" || return 1
    return "$rc"
}
shell_batch() {
    local list=$1 suite reason rc=0
    shift
    awk 'FILENAME==ARGV[1] {seen[$0];next} /\.sh$/ && !($0 in seen)' "$tmp/passed" "$list" > "$tmp/run" || return 1
    [ -s "$tmp/run" ] || return 0
    while IFS= read -r suite; do
        case "$suite" in *.sh) set -- "$@" --skip-extra "$suite" ;; esac
    done < "$tmp/passed"
    station_runner "$@" --only-list "$tmp/run" > "$tmp/results" 2>&1 || rc=$?
    if [ "$rc" = 5 ] || [ "$rc" = 75 ]; then
        cat "$tmp/results"
        suite_deferred=1
        return 1
    fi
    if [ "$rc" != 0 ]; then
        cat "$tmp/results"
        if grep -q '^ERROR: no suites ran under scan root .*(all discovered suites were skipped)' "$tmp/results"; then rc=0; fi
    fi
    awk '/^\[PASS\] / {print $2}' "$tmp/results" > "$tmp/ok" || return 1
    awk '/^\[FAIL\] / {print $2}' "$tmp/results" > "$tmp/red" || return 1
    awk '/^\[SKIP\] / {s=$2; sub(/^\[SKIP\] [^ ]+ +(— +)?/, ""); print s "\t" $0}' "$tmp/results" > "$tmp/skip" || return 1
    while IFS= read -r suite; do
        reason=$(awk -F '\t' -v s="$suite" '$1==s {print $2; exit}' "$tmp/skip") || return 1
        case "$reason" in 'not in --only-list'*|'impacted:'*|'skipped via --skip-extra'*|'docs-only '*) reason="" ;; esac
        if grep -Fxq -- "$suite" "$tmp/red"; then reason=""
        elif grep -Fxq -- "$suite" "$tmp/ok"; then
            printf '%s\n' "$suite" >> "$tmp/passed" && printf '%s %s 0\n' "$tip" "$suite" >> "$log" || return 1
            continue
        fi
        if [ -n "$reason" ]; then
            echo "SUITE $suite = SKIP $reason"
            printf '%s\t%s\n' "$suite" "$reason" >> "$tmp/skipped" || return 1
        else
            echo "no pass for $suite" >&2
            printf '%s\n' "$suite" >> "$tmp/failed" && printf '%s %s 1\n' "$tip" "$suite" >> "$log" || return 1
            rc=1
        fi
    done < "$tmp/run"
    return "$rc"
}

local_suite() (
    unset GIT_NO_REPLACE_OBJECTS
    case "$1" in
        marketplace/plugins/claude-hud/tests/*)
            cd marketplace/plugins/claude-hud && npm run build && node --test "${1#marketplace/plugins/claude-hud/}" ;;
        marketplace/plugins/pstack/skills/statechart/scripts/test/*)
            cd marketplace/plugins/pstack/skills/statechart/scripts &&
                node --disable-warning=ExperimentalWarning --test "${1#marketplace/plugins/pstack/skills/statechart/scripts/}" ;;
        *)
            if grep -q "[\"']bun:test[\"']" "$1"; then bun test "./$1"
            elif grep -q "[\"']node:test[\"']" "$1"; then node --test "$1"
            else exit 2
            fi ;;
    esac
)

nonshell_jobs() {
    local v=${PREPUBLISH_NONSHELL_JOBS:-} cpus
    case "$v" in ""|*[!0-9]*|0*) ;; *) echo "$v"; return ;; esac
    cpus=$(nproc 2>/dev/null) || cpus=$(sysctl -n hw.ncpu 2>/dev/null) || cpus=1  # swallow-ok: an unknown CPU count runs serially
    case "$cpus" in ""|*[!0-9]*) cpus=1 ;; esac
    if [ "$cpus" -ge 8 ]; then echo 4; else echo 1; fi
}
nonshell_one() {
    local suite=$1 rc=0
    env -u GIT_NO_REPLACE_OBJECTS bash "$impact" --run "$suite" || rc=$?
    if [ "$rc" = 2 ] && ! bash "$impact" --runner "$suite" >/dev/null 2>&1; then
        rc=0
        local_suite "$suite" </dev/null || rc=$?
    fi
    printf '%s %s %s\n' "$tip" "$suite" "$rc" >> "$log" || return 1
    printf '%s\n' "$rc" > "$2"
}
nonshell_worker() {
    local unit i
    for unit in "$tmp/ns/$1"-*; do
        if [ ! -f "$unit" ] || ! mkdir "$tmp/ns/claim-${unit##*/}" 2>/dev/null; then continue; fi
        while read -r i; do
            nonshell_one "$(sed -n "${i}p" "$tmp/ns/list")" "$tmp/ns/$i.rc" </dev/null > "$tmp/ns/$i.out" 2>&1
        done < "$unit"
    done
}
ns_barrier() {
    local spec=${PREPUBLISH_NS_SPAWN_BARRIER:-} dir t
    [ "${HIMMEL_TEST_FIXTURE:-}" = 1 ] || return 0
    case "$spec" in "$1:$2:$3:"/*) dir=${spec#"$1:$2:$3:"} ;; *) return 0 ;; esac
    : > "$dir/paused"
    for ((t = 0; t < 300; t++)); do
        [ ! -e "$dir/go" ] || return 0
        sleep 0.1
    done
}
# shellcheck disable=SC2329  # invoked from the recording trap strings
ns_note() {
    ns_sig=$1
    if [ "${HIMMEL_TEST_FIXTURE:-}" = 1 ] && [ -n "${PREPUBLISH_NS_SPAWN_BARRIER:-}" ]; then
        : > "${PREPUBLISH_NS_SPAWN_BARRIER#*:*:*:}/sig"
    fi
}
ns_traps() {
    trap 'exit 130' INT
    trap 'exit 143' TERM
    trap 'exit 129' HUP
}
ns_wave() {
    local wave=$1 jobs=$2 w
    if [ "${HIMMEL_TEST_FIXTURE:-}" = 1 ]; then echo "wave $wave start" >&2; fi
    if compgen -G "$tmp/ns/$wave-*" >/dev/null; then
        set -m
        for ((w = 1; w <= jobs; w++)); do
            ns_sig=""
            trap 'ns_note 130' INT
            trap 'ns_note 143' TERM
            trap 'ns_note 129' HUP
            nonshell_worker "$wave" &
            ns_barrier before "$wave" "$w"
            ns_pids+=("$!")
            ns_barrier after "$wave" "$w"
            ns_traps
            [ -z "$ns_sig" ] || exit "$ns_sig"
        done
        set +m
        wait
        ns_pids=()
    fi
    if [ "${HIMMEL_TEST_FIXTURE:-}" = 1 ]; then echo "wave $wave end" >&2; fi
}
nonshell_batch() {
    local suite jobs dir key n i=0 ready bad=0
    rm -rf "$tmp/ns" && mkdir "$tmp/ns" && : > "$tmp/ns/installing" && : > "$tmp/ns/pending" || return 1
    awk 'FILENAME==ARGV[1] {seen[$0];next} !/\.sh$/ && !($0 in seen) {print; seen[$0]}' "$tmp/passed" "$1" > "$tmp/ns/list" || return 1
    jobs=$(nonshell_jobs)
    while IFS= read -r suite; do
        i=$((i + 1)) key=$i
        dir=$(bash "$impact" --pkg-dir "$suite") || dir=""
        case "$suite" in
            marketplace/plugins/claude-hud/*) key=claude-hud ;;
            marketplace/plugins/luna-mcp/*) key=luna-mcp ;;
        esac
        if [ -f "$tmp/ns/a-$key" ]; then
            printf '%s\n' "$i" >> "$tmp/ns/a-$key" || return 1
        elif [ -n "$dir" ] && [ ! -d "$dir/node_modules" ] && ! cut -f1 "$tmp/ns/installing" | grep -Fxq -- "$dir"; then
            printf '%s\t%s\n' "$dir" "$key" >> "$tmp/ns/installing" || return 1
            printf '%s\n' "$i" >> "$tmp/ns/a-$key" || return 1
        else
            printf '%s\t%s\t%s\n' "$i" "$key" "$dir" >> "$tmp/ns/pending" || return 1
        fi
    done < "$tmp/ns/list"
    ns_traps
    ns_wave a "$jobs"
    : > "$tmp/ns/cold"
    n=0
    while IFS=$'\t' read -r dir key; do
        n=$((n + 1)) ready=1
        [ -d "$dir/node_modules" ] || ready=0
        while read -r i; do
            [ "$(cat "$tmp/ns/$i.rc" 2>/dev/null)" = 0 ] || ready=0  # swallow-ok: a missing rc file is not ready
        done < "$tmp/ns/a-$key"
        [ "$ready" = 1 ] || printf '%s\t%s\n' "$dir" "$n" >> "$tmp/ns/cold" || return 1
    done < "$tmp/ns/installing"
    while IFS=$'\t' read -r i key dir; do
        n=$(awk -F '\t' -v d="$dir" 'd != "" && $1 == d {print $2}' "$tmp/ns/cold") || return 1
        [ -z "$n" ] || key=cold-$n
        printf '%s\n' "$i" >> "$tmp/ns/b-$key" || return 1
    done < "$tmp/ns/pending"
    ns_wave b "$jobs"
    trap - INT TERM HUP
    i=0
    while IFS= read -r suite; do
        i=$((i + 1))
        cat "$tmp/ns/$i.out" || bad=1
        rc=""
        [ ! -f "$tmp/ns/$i.rc" ] || rc=$(cat "$tmp/ns/$i.rc")
        if [ "$rc" = 0 ]; then
            printf '%s\n' "$suite" >> "$tmp/passed" || return 1
        else
            echo "suite failed: $suite (rc=${rc:-none recorded})"
            printf '%s\n' "$suite" >> "$tmp/failed" || return 1
            bad=1
        fi
    done < "$tmp/ns/list"
    return "$bad"
}

suites() {
    local impact=$anchor/cr/impacted-suites.sh log=$cert.suites record=$common/fast-local/$tip.tsv bad=0 fast_bad
    [ ! -L "$log" ] || return 1
    bash "$impact" "$mb..$tip" > "$tmp/impacted" || return 1
    bash "$impact" --plan "$mb..$tip" > "$tmp/plan" || return 1
    awk '$1=="LOCAL" {print $2}' "$tmp/plan" > "$tmp/local" || return 1
    awk '$1=="CI" {print $2}' "$tmp/plan" > "$tmp/ci" || return 1
    suite_count=$(awk 'END {print NR}' "$tmp/impacted") || return 1
    : > "$tmp/passed" && : > "$tmp/failed" && : > "$tmp/skipped" && : > "$tmp/fl" || return 1
    reuse || return 1
    if grep -Eq '^impacted-suites: plan .* [1-9][0-9]* fast-local$' "$tmp/plan"; then
        if bash "$impact" --fast-local "$mb..$tip"; then
            awk -F '\t' 'NF==6 && $1 ~ /(^|\/)test-[^\/]+\.sh$/ {print $1 "\t" $2}' "$record" > "$tmp/fl" || return 1
        else
            bad=1
        fi
    fi
    fast_bad=$bad
    if offbox_batch "$tmp/local"; then
        shell_batch "$tmp/local" --impacted "$mb..$tip" . || bad=1
    else
        bad=1
    fi
    if [ "$fast_bad" = 1 ]; then suite_deferred=0; fi
    [ "$suite_deferred" = 0 ] || return 1
    nonshell_batch "$tmp/local" || bad=1
    awk -F '\t' 'FILENAME==ARGV[1] {fl[$1]=$2;next}
        FILENAME==ARGV[2] {failed[$0];next}
        FILENAME==ARGV[3] {passed[$0];next}
        FILENAME==ARGV[4] {skipped[$1]=$2;next}
        FILENAME==ARGV[5] {ci[$0];next}
        $0 in failed {next}
        $0 in passed {print "SUITE " $0 " = PASS"; next}
        $0 in fl {print "SUITE " $0 " = " (fl[$0]=="pass" ? "PASS" : "CI"); next}
        $0 in skipped {print "SUITE " $0 " = SKIP " skipped[$0]; next}
        $0 in ci {print "SUITE " $0 " = CI"}' \
        "$tmp/fl" "$tmp/failed" "$tmp/passed" "$tmp/skipped" "$tmp/ci" "$tmp/impacted" > "$tmp/verdicts" || return 1
    bash "$impact" --check "$mb..$tip" --from-file "$tmp/verdicts" --record --branch "$branch" --head "$tip" || bad=1
    return "$bad"
}

evidence_key() {
    local key=$1 mirror out rc=0 d
    mirror="$HOME/.himmel/state/jira-mirror/${key%%-*}/$key.md"
    if [ ! -r "$mirror" ] || ! node "$HIMMEL_REPO/marketplace/plugins/himmel-ops/scripts/ticket-policy-cli.mjs" \
        --draft "$mirror" --sections Proof | jq -er .Proof > "$tmp/proof"; then
        fail evidence "mirror unreadable" "sync the jira mirror"; return
    fi
    cat "$tmp/proof" >> "$tmp/proofs" || die "cannot save Proof"
    out=$(python3 -I "$HIMMEL_REPO/scripts/evidence/verify.py" --decide --head "$tip" --base "$mb" --keys "$key" --proof-dir "${mirror%/*}") || rc=$?
    d=$(printf '%s\n' "$out" | awk -v k="$key" '$1=="decision" && $2==k {print $3; exit}')
    if [ "$rc" != 0 ] || { [ "$d" != required ] && [ "$d" != not-required ] && [ "$d" != opt-out ]; }; then
        fail evidence "unreadable input" "check $key Proof"; return
    fi
    if [ "$d" != required ]; then
        skip evidence "$(printf '%s\n' "$out" | awk -v k="$key" '$1=="decision" && $2==k {$1=$2=$3=""; sub(/^ +/, ""); print; exit}')"; return
    fi
    printf '%s\n' "$key" >> "$tmp/ev-required" || die "cannot save evidence decision"
    [ "$tests_github" = 1 ] || evidence_sandbox "$key"
}
evidence_sandbox() {
    if [ "$(uname -s)" != Linux ] || ! command -v bwrap >/dev/null; then
        fail evidence "no sandbox" "run check for $1 on a Linux host with bwrap"
    fi
}
evidence_run() {
    local key=$1 out rc=0 verdict reason mirror
    mirror="$HOME/.himmel/state/jira-mirror/${key%%-*}/$key.md"
    out=$(python3 -I "$HIMMEL_REPO/scripts/evidence/verify.py" --head "$tip" --base "$mb" --keys "$key" --title-file "$tmp/title" \
        --names "$tmp/names" --profile prepublish --anchor "$HIMMEL_REPO" --proof-dir "${mirror%/*}") || rc=$?
    read -r _ _ verdict _ reason <<< "$out"
    case "$verdict" in
        pass) evidence_status=0 ;;
        not-required) skip evidence "$reason" ;;
        skip) fail evidence "no sandbox" "run check for $key on a Linux host with bwrap" ;;
        fail)
            case "$reason" in
                missing-evidence) fail evidence "no driver" "add a driver for $key" ;;
                *) fail evidence "$reason" "fix the driver; verify.py named the failing rule" ;;
            esac ;;
        unread)
            case "$reason" in
                decision-unreadable) fail evidence "unreadable input" "check $key Proof" ;;
                mirror-unreadable) fail evidence "mirror unreadable" "sync the jira mirror" ;;
                *) fail evidence "unread $reason" "rerun, or report to the chief when it repeats" ;;
            esac ;;
        *) fail evidence "no verdict (verify.py exit $rc)" "run verify.py by hand" ;;
    esac
}
evidence_decide() {
    local keys key
    : > "$tmp/ev-required" || die "cannot save evidence decision"
    # shellcheck disable=SC1091
    . "$anchor/lib/ticket-status.sh" || die "missing ticket helper"
    if keys=$(ticket_keys_from_title "$(head -n 1 "$tmp/title")"); then
        ev_keys=$keys
        for key in $keys; do evidence_key "$key"; done
    else
        fail evidence "no ticket key" "include a bracketed ticket in the title"
    fi
}
evidence_steps() {
    local key
    for key in $ev_keys; do
        if grep -Fxq -- "$key" "$tmp/ev-required"; then evidence_run "$key"; fi
    done
    if [ "$evidence_status" = 0 ] && [ "$evidence_failed" = 0 ]; then pass evidence; fi
}
finish() {
    if [ "$failed" = 0 ]; then exit 0; fi
    if [ "$hard" = 0 ] && [ "$deferred" = 1 ]; then exit 75; fi
    exit 1
}

scan_range() {
    local scan=$tmp/scan main=$tmp/main texts=prepublish-texts f p out
    local -a drop=()
    mkdir -p "$scan/$texts" "$main" || die "no scratch directory"
    if ! { git archive "$base" scripts/guardrails scripts/lib scripts/handover/chief-kit/bucket-gitleaks.sh .gitleaks.toml .leak-classes-ignore |
        tar -xf - -C "$main" && git init -q "$scan" && git diff -z --name-only --no-renames --diff-filter=d "$mb" "$tip" > "$tmp/heads"; }; then
        fail secret-scan "the scan cannot be set up" "check that main holds the two scanners"
        return
    fi
    while IFS= read -r -d '' f; do
        out=$(git ls-tree "$tip" -- ":(literal)$f") || { fail secret-scan "cannot read $f" "check the range"; return; }
        case "$out" in 160000*) continue ;; esac
        if ! { mkdir -p "$(dirname "$scan/$f")" && git cat-file blob "$tip:$f" > "$scan/$f"; }; then fail secret-scan "cannot copy $f" "check the range"; return; fi
    done < "$tmp/heads"
    while IFS= read -r p; do
        case "$p" in "" | \#*) ;; *) drop+=(":(exclude,literal)$p") ;; esac
    done < "$main/.leak-classes-ignore"
    if ! { cp "$main/.leak-classes-ignore" "$scan/.leak-classes-ignore" && cp "$tmp/title" "$scan/$texts/title" && cp "$tmp/body" "$scan/$texts/body" &&
        git log --format=%B "$mb..$tip" > "$scan/$texts/messages" &&
        git -c core.quotePath=false log --full-history -p --text --no-textconv --no-ext-diff --no-renames --diff-merges=remerge --format= "$mb..$tip" \
            -- . ${drop[@]+"${drop[@]}"} > "$tmp/patches" &&
        awk '/^diff /{h=0} /^@@/{h=1; next} h && /^[+]/{print substr($0, 2)}' "$tmp/patches" > "$scan/$texts/added" &&
        git -C "$scan" add -f -A && git -C "$scan" ls-files -z > "$tmp/scanned"; }; then
        fail secret-scan "the texts of the range cannot be collected" "check the range"
        return
    fi
    while IFS= read -r -d '' f; do
        out=$(cd "$scan" && bash "$main/scripts/handover/chief-kit/bucket-gitleaks.sh" --config "$main/.gitleaks.toml" "$f") ||
            { fail secret-scan "$f: $out" "remove it from every commit of the branch"; return; }
    done < "$tmp/scanned"
    pass secret-scan
    if (cd "$scan" && xargs -0 bash "$main/scripts/guardrails/leak-classes.sh" --files < "$tmp/scanned"); then
        pass leak-scan
    else
        fail leak-scan "a finding, or the scan did not run" "remove it from the files and texts of the branch"
    fi
}
suites_github() {
    local impact=$anchor/cr/impacted-suites.sh
    bash "$impact" "$mb..$tip" > "$tmp/impacted" || return 1
    suite_count=$(awk 'END {print NR}' "$tmp/impacted") || return 1
    awk '{print "SUITE " $0 " = CI"}' "$tmp/impacted" > "$tmp/verdicts" || return 1
    bash "$impact" --check "$mb..$tip" --from-file "$tmp/verdicts" --record --branch "$branch" --head "$tip" --tests-github
}
check_github() {
    local step
    if [ -s "$tmp/ev-required" ]; then evidence_status=owed; fi
    docs_status=skip
    scan_range
    [ "$failed" = 0 ] || finish
    for step in evidence documented-commands suites fast-local model-replay; do skip "$step" "left to github"; done
    suites_github || fail suites "the suite row was not recorded" "read the refusal above"
}
check() {
    local title="" body="" why
    local docs_status=0 evidence_status=skip suite_count=0
    while [ $# -gt 0 ]; do
        [ $# -ge 2 ] || die "missing argument"
        case "$1" in
            --title-file) title=$2 ;;
            --body-file) body=$2 ;;
            --tests) [ "$2" = github ] || die "--tests takes github"; tests_github=1 ;;
            --mutate) die "--mutate is retired: put '# mutate: <path>::<text>' (or '# mutate: <path>:<line>') in the driver header" ;;
            *) die "unknown argument $1" ;;
        esac
        shift 2
    done
    [ -f "$title" ] && [ -f "$body" ] || die "supply --title-file and --body-file"
    if [ "$branch" = "$db" ] || ! clean; then die "need a clean feature branch"; fi
    SHARED_BRANCH_LOCK_HOLDER_PID=$$ bash "$lock" acquire . "$branch" check || die "branch locked"
    locked=1
    record_path
    checking=1
    # shellcheck disable=SC1091
    . "$anchor/lib/portable-timeout.sh" || die "missing timeout helper"
    timeout "$net_timeout" git fetch origin "$db" || die "fetch failed or timed out after ${net_timeout}s"
    if [ -e "$cert" ] && [ "$(sed -n '3s/^head //p' "$cert")" != "$tip" ]; then rm -f "$cert" || die "cannot invalidate certificate"; fi
    mb=$(git merge-base "$base" "$tip") || die "no merge base"
    git diff --name-only --no-renames "$mb" "$tip" > "$tmp/changed" || die "cannot list paths"
    git diff --name-status -M -z "$mb" "$tip" > "$tmp/names" || die "cannot list paths"
    mkdir -p "${cert%/*}" || die "no record directory"
    cp -- "$title" "$tmp/title" || die "unreadable title"
    cp -- "$body" "$tmp/body" || die "unreadable body"
    if bash scripts/ci/check-pr-body-local.sh "$tmp/title" "$tmp/body"; then
        pass body
    else
        fail body "invalid PR" "correct the title and body"
    fi
    if [ "$tests_github" = 1 ]; then
        why=$(tests_github_refusal "$base" "$mb" "$tip") || fail tests-github "$why" "run check without --tests"
        [ "$failed" = 0 ] || finish
    fi
    evidence_decide
    ranges cheap
    [ "$failed" = 0 ] || finish
    if [ "$tests_github" = 1 ]; then
        check_github
        ranges slow
        review
        if [ "$failed" = 0 ]; then
            clean && [ "$(git merge-base "$base" "$tip")" = "$mb" ] || die "review inputs moved"
            write_certificate
        fi
        finish
    fi
    evidence_steps
    [ "$failed" = 0 ] || finish
    if ! grep -Eq '^(docs/|[.]claude/commands/|scripts/hooks/|scripts/cr/README[.]md$)|(^|/)SKILL[.]md$' "$tmp/changed"; then
        docs_status=skip
        skip documented-commands no-docs-skills-hooks
    elif DOCCMD_SRC_ROOT="$PWD" DOCCMD_MANIFEST="$PWD/scripts/testing/documented-commands.tsv" DOCCMD_ONLY="" \
        bash "$HIMMEL_REPO/scripts/testing/test-documented-commands.sh"; then
        pass documented-commands
    else
        fail documented-commands "broken command" "update the documentation"
    fi
    if suites; then
        pass suites
    elif [ "$suite_deferred" = 1 ] && [ ! -s "$tmp/failed" ] && [ "$hard" = 0 ]; then
        defer suites "suite slots busy after ${SUITE_LOCK_WAIT:-600}s" "rerun check when a slot frees or raise SUITE_LOCK_WAIT; not a pass, CI item 19 still requires the suite proof"
        finish
    else
        fail suites "suite run or record failed" "fix and rerun the failing suites"
    fi
    if [ "$failed" = 0 ]; then model_replay; else skip model-replay earlier-failure; fi
    skip coderabbit github-app
    ranges slow
    review
    if [ "$failed" = 0 ]; then
        clean && [ "$(git merge-base "$base" "$tip")" = "$mb" ] || die "review inputs moved"
        write_certificate
    fi
    finish
}

note() { printf 'NOTE %s: %s\n' "$1" "$2"; }
replay_run() {
    local rc=0
    ns_sig=""
    trap 'ns_note 130' INT
    trap 'ns_note 143' TERM
    trap 'ns_note 129' HUP
    set -m
    timeout -k 10 1020 node "$anchor/qa/qa-model-replay.mjs" --base "$mb" --head "$tip" --out "$tmp/replay" --budget-s 900 --json \
        < /dev/null > "$tmp/replay.raw" 2> "$tmp/replay.err" &
    ns_pids=("$!")
    set +m
    ns_traps
    [ -z "$ns_sig" ] || exit "$ns_sig"
    wait "${ns_pids[0]}" || rc=$?
    ns_pids=()
    trap - INT TERM HUP
    return "$rc"
}
model_replay() {
    local dir=$common/qa-replay res=$tmp/replay.json rc=0 kept=$common/qa-replay/$tip.$$.$RANDOM key why verdict id reason bundle
    if ! key=$(git hash-object "$anchor/qa/model-registry.json"); then
        note model-replay "not a pass: the model registry of the primary checkout cannot be read"
        return
    fi
    if [ ! -L "$dir" ] && [ ! -L "$dir/$tip.json" ] && cp -- "$dir/$tip.json" "$res" 2> "$tmp/usable" && jq -e --arg k "$key" --arg b "$mb" --arg h "$tip" \
        '.key == $k and .base == $b and .head == $h and .verdict != "CONFIRMED" and all(.models[]; .infra == null)' "$res" > "$tmp/usable" 2>&1; then
        echo "[REUSED] model replay for ${tip:0:12}"
    else
        replay_run || rc=$?
        if ! jq -e --arg k "$key" --arg h "$tip" 'select(.v == 1 and .head == $h and (.models | type) == "array"
            and all(.models[]; all(.verdict, .id, .reason, .bundle; type == "string" and . != ""))) | .key = $k' "$tmp/replay.raw" > "$res" 2> "$tmp/usable"; then
            why=$({ grep -m 1 -i error "$tmp/replay.err" || tail -n 1 "$tmp/replay.err"; } | tr -d '[:cntrl:]' | cut -c 1-300)
            note model-replay "not a pass: the runner gave no result: ${why:-exit $rc}"
            return
        fi
    fi
    if jq -e '.models == []' "$res" > "$tmp/usable"; then skip model-replay no-registered-model; return; fi
    if [ -d "$tmp/replay" ]; then
        if [ ! -L "$dir" ] && mkdir -p "$dir" && mkdir "$kept" && cp -R "$tmp/replay/." "$kept/" &&
            jq --arg d "$kept" '.out = $d | .models |= map(.bundle = "\($d)/\(.id)/bundle.json")' "$res" > "$tmp/kept.json" && atomic_write "$dir/$tip.json" < "$tmp/kept.json"; then
            res=$tmp/kept.json
        else
            note model-replay "the result was not kept, so the judge brief cannot show it"
        fi
        find "$dir" -mindepth 1 -maxdepth 1 -mtime +30 -exec rm -rf {} + 2> "$tmp/usable" || :
    fi
    while IFS=$'\x1f' read -r verdict id reason bundle; do
        case "$verdict" in
            CONFIRMED) fail model-replay "$id: $reason" "fix the code; evidence in $bundle" ;;
            CLEAR-BOUNDED) ;;
            PREEXISTING) note model-replay "not a pass: PREEXISTING $id: $reason; the base has this fault too, report it" ;;
            *) note model-replay "not a pass, not a product failure: $verdict $id: $reason" ;;
        esac
    done < <(jq -r '.models[] | [.verdict, .id, .reason, .bundle] | map(gsub("[[:cntrl:]]"; " ")) | join("\u001f")' "$res")
    if jq -e 'all(.models[]; .verdict == "CLEAR-BOUNDED")' "$res" > "$tmp/usable"; then pass model-replay; fi
}

record_path() {
    local dir=$common/cr-prepublish part rest=$branch
    case "$branch/" in *.[Ss][Uu][Ii][Tt][Ee][Ss]/*) die "reserved suite log path" ;; esac
    while :; do
        [ ! -L "$dir" ] || die "unsafe record directory"
        case "$rest" in
            */*) part=${rest%%/*}; dir=$dir/$part; rest=${rest#*/} ;;
            *) break ;;
        esac
    done
    cert=$dir/$rest
    [ ! -L "$cert" ] && [ ! -d "$cert" ] || die "unsafe certificate"
}
write_certificate() {
    local t b p
    # shellcheck disable=SC1091
    . "$anchor/lib/sha256-bin.sh" || exit 2
    t=$(sha256_hex "$tmp/title") || die "cannot hash title"
    b=$(sha256_hex "$tmp/body") || die "cannot hash body"
    p=$(sha256_hex "$tmp/proofs") || die "cannot hash inputs"
    umask 077
    local version='v 2' ran="step suites 0 $suite_count"
    if [ "$tests_github" = 1 ]; then version='v 3' ran="step suites github $suite_count"; fi
    if ! printf '%s\n' "$version" "branch $branch" "head $tip" "base $mb" "inputs $t $b $p" \
        'step range-gates 0' "step documented-commands $docs_status" "$ran" \
        'step coderabbit app' "step evidence $evidence_status" 'step body 0' 'step review 0' | atomic_write "$cert"; then
        die "cannot save certificate"
    fi
}

refuse() { echo "REFUSED $1"; failed=1; }
verify() {
    local requested="" record_only=0 cert_head title="" body="" want_t want_b why
    branch=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --branch) branch=${2:-}; shift 2 || die "missing branch" ;;
            --tip) requested=${2:-}; shift 2 || die "missing tip" ;;
            --record-only) record_only=1; shift ;;
            --title-file) title=${2:-}; shift 2 || die "missing title file" ;;
            --body-file) body=${2:-}; shift 2 || die "missing body file" ;;
            *) die "unknown argument $1" ;;
        esac
    done
    git check-ref-format "refs/heads/$branch" && [ "$requested" = "$tip" ] &&
        [ "$(git rev-parse --verify "refs/heads/$branch")" = "$tip" ] || die "branch and tip must match HEAD"
    mb=$(git merge-base "$base" "$tip") || die "no merge base"
    record_path
    if [ ! -f "$cert" ]; then refuse missing-certificate; exit 1; fi
    [ "$(git symbolic-ref HEAD)" = "refs/heads/$branch" ] || die "branch is not checked out"
    if ! awk '
        NR==1 && $0=="v 1" {v=1; next}
        NR==1 && $0=="v 2" {v=2; next}
        NR==1 && $0=="v 3" {v=3; next}
        NR==2 && /^branch [^ ]+$/ {next}
        NR==3 && /^head [0-9a-f]+$/ && length==45 {next}
        NR==4 && /^base [0-9a-f]+$/ && length==45 {next}
        NR==5 && /^inputs [0-9a-f]+ [0-9a-f]+ ([0-9a-f]+|-)$/ && length($2)==64 && length($3)==64 && (length($4)==64 || $4=="-") {next}
        NR==6 && $0=="step range-gates 0" {next}
        NR==7 && /^step documented-commands (0|skip)$/ {next}
        NR==8 && v!=3 && /^step suites 0 [0-9]+$/ {next}
        NR==8 && v==3 && /^step suites github [0-9]+$/ {next}
        NR==9 && v==1 && /^step coderabbit (0|skip)$/ {next}
        NR==9 && v>=2 && $0=="step coderabbit app" {next}
        NR==10 && v!=3 && /^step evidence (0|skip)$/ {next}
        NR==10 && v==3 && /^step evidence (owed|skip)$/ {next}
        NR==10 && v==2 && $0=="step evidence ci" {next}
        NR==11 && $0=="step body 0" {next}
        NR==12 && $0=="step review 0" {next}
        {bad=1}
        END {exit (bad || NR!=12)}
    ' "$cert"; then refuse invalid-format; fi
    if [ "$(sed -n '10p' "$cert")" = "step evidence ci" ] &&
        ! git show "$base:.github/workflows/ci.yml" 2>/dev/null | grep -Eq '^  evidence-verify:[[:space:]]*$'; then
        refuse evidence-ci-unavailable
    fi
    if [ "$(sed -n '1p' "$cert")" = "v 3" ]; then
        why=$(tests_github_refusal "$base" "$mb" "$tip") || refuse "tests-github: $why"
    fi
    if [ -n "$title$body" ]; then
        [ -f "$title" ] && [ -f "$body" ] || die "supply both --title-file and --body-file"
        # shellcheck disable=SC1091
        . "$anchor/lib/sha256-bin.sh" || exit 2
        want_t=$(sed -n '5p' "$cert" | cut -d ' ' -f 2)
        want_b=$(sed -n '5p' "$cert" | cut -d ' ' -f 3)
        [ "$(sha256_hex "$title")" = "$want_t" ] || refuse title-changed
        [ "$(sha256_hex "$body")" = "$want_b" ] || refuse body-changed
    fi
    [ "$(sed -n '2p' "$cert")" = "branch $branch" ] || refuse wrong-branch
    cert_head=$(sed -n '3s/^head //p' "$cert")
    [ "$cert_head" = "$tip" ] || refuse stale-head
    [ "$(sed -n '4p' "$cert")" = "base $mb" ] || refuse stale-base
    if ! HOME=/dev/null jq -ne --arg h "$tip" --arg b "$branch" '
        reduce (inputs | select(.kind=="impacted" and .head==$h and .branch==$b)) as $r (null; $r)
        | .status=="ok" and (.rc // 0)==0 and (.unverdicted_n // 0)==0' "$common/cr-critic-scores.jsonl" >/dev/null; then
        refuse impacted
    fi
    if [ "$failed" = 0 ] && [ "$record_only" = 0 ]; then
        clean || { refuse dirty; exit 1; }
        review || refuse review
    fi
    exit "$failed"
}

case "${1:-}" in
    verify) shift; verify "$@" ;;
    check) shift; check "$@" ;;
    *) die "expected active, check or verify" ;;
esac
