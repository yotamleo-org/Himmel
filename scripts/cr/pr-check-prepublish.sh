#!/usr/bin/env bash
# Usage: pr-check-prepublish.sh check --title-file FILE --body-file FILE [--base BRANCH] [--tests github|boat | --trial google|boat-google|boat] [--files-only]
# For this call, --tests boat sends shell, JS, fast and documented jobs due here to Boat alone. GitHub keeps its jobs.
# It and --trial boat require PREPUBLISH_LEFT_OUT=boat in both configs. A trial never certifies a change.

set -uo pipefail
die() { echo "prepublish: $*" >&2; exit 2; }
case "${HIMMEL_REPO:-}" in /*) ;; *) die "use an absolute HIMMEL_REPO" ;; esac
anchor=$HIMMEL_REPO/scripts
# shellcheck disable=SC1091
if ! { [ -r "${BASH_SOURCE[0]%/*}/../hooks/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/../hooks/lib/hook-jq.sh"; } 2>/dev/null; then echo "pr-check-prepublish.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
# shellcheck disable=SC1091
{ . "$anchor/lib/review-default-base.sh" && . "$anchor/lib/tests-github.sh"; } || exit 2
tests_github=0 gh_yes=""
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
locked=0 failed=0 hard=0 deferred=0 suite_deferred=0 evidence_failed=0 checking=0 ev_keys=""
hostkey=()
way="" order="" trial=0 files_only=0 rows_left=0 store=cr-prepublish replay_told=0 away_log="" fast_place="" here_reason="" suites_why="suite run or record failed" suites_fix="fix and rerun the failing suites" here="" without="run check without --tests"
net_timeout=${PREPUBLISH_NET_TIMEOUT:-30}
case "$net_timeout" in ""|*[!0-9]*|0*) net_timeout=30 ;; esac
# shellcheck disable=SC1091
. "$anchor/lib/prim.sh" || exit 2
tmp=$(tmpdir) || die "no scratch directory"
check_from=0 phase_from=0 phase="" timings=()
start_phase() {
    local now=$SECONDS
    if [ -n "$phase" ]; then
        timings+=("$((now - phase_from))s $phase")
    fi
    phase=$1 phase_from=$now
}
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
    if [ "$checking" = 1 ] && [ "$files_only" = 0 ] && [ "$failed" != 0 ] && [ -n "${cert:-}" ]; then rm -f "$cert"; fi
    if [ "$locked" = 1 ]; then bash "$lock" release . "$branch"; fi
    if [ "$checking" = 1 ]; then
        start_phase ""
        printf 'TIMES %s\n' "${timings[@]}" "$((SECONDS - check_from))s total"
    fi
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
base lint/check-go-hygiene.sh range lib/prim.sh lint/gohygiene/go.mod lint/gohygiene/main.go lint/gohygiene/check.go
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
    if [ "$path" = lint/check-go-hygiene.sh ]; then
        git --no-literal-pathspecs grep -qF -e '--range)' "$mb" -- ":/scripts/$path"
        case $? in
            0) ;;
            1) echo "prepublish: check-go-hygiene.sh has no range mode at the merge base, nothing to judge with" >&2; exit 0 ;;
            *) exit 2 ;;
        esac
    fi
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
    local src path form deps bad=0
    local -a dep_arr
    while read -r src path form deps; do
        [ "$src" != exclude ] || continue
        IFS=' ' read -r -a dep_arr <<< "$deps"
        if ! gate "$src" "$path" "$form" ${dep_arr[@]+"${dep_arr[@]}"} </dev/null > "$tmp/out" 2>&1; then
            cat "$tmp/out"
            fail range-gates "${path##*/} $form" "fix the reported violation"
            bad=1
        fi
    done < <(inventory)
    if [ "$bad" = 0 ]; then pass range-gates; fi
}
review() {
    if bash "$anchor/cr/clear-review-marker.sh" --pre-push --tip "$tip" "$branch"; then
        [ "${1:-}" = first ] || pass review
    else
        fail review "review incomplete" "bash \"$anchor/cr/pr-check-collect.sh\" --prepublish, adjudicate the findings, then bash \"$anchor/cr/pr-check-finish.sh\" --prepublish --head $tip --verdicts <file> --suites <file>"
        return 1
    fi
}
join_note() {
    local rc=0
    git merge-tree --write-tree --name-only --no-messages "$base" "$tip" > "$tmp/join" 2>&1 || rc=$?
    case "$rc" in
        0) ;;
        1) note conflict "this version does not join $db cleanly: $(tail -n +2 "$tmp/join" | paste -sd ' ' -)" ;;
        *) note conflict "not checked: git merge-tree ended $rc" ;;
    esac
}
drop_certificate() {
    [ "$files_only" = 0 ] || return 0
    rm -f "$cert" || die "cannot invalidate certificate"
}
pool_room() {
    local at=$order said
    if [ "$tests_github" = 1 ]; then
        at=$(bash "$anchor/cr/pr-check-offbox.sh" left-out) || return 0
        if [ "$at" != boat ]; then
            at=$(bash "$anchor/cr/pr-check-offbox.sh" place) || return 0
            [ "$at" != boat ] || return 0
        fi
    fi
    case "$at" in boat | boat-google) ;; *) return 0 ;; esac
    if ! said=$(bash "$anchor/cr/pr-check-offbox.sh" room 2> /dev/null); then
        note pool "the state of the Boat pool cannot be read"
    elif [ "$at" = boat ] && [[ "$said" == shut* ]]; then
        defer pool "${said#shut }" "take no turn now, rerun when the pool has room"
    else
        note pool "$said"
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
latest_receipts() { awk '{last[$2]=$0; at[$2]=NR} END {for (s in last) print at[s], last[s]}' "$1" | sort -rn | cut -d ' ' -f 2-; }
both_receipts() {
    local old suite rc from red
    : > "$tmp/today" && : > "$tmp/both" || return 1
    if [ -s "$log" ]; then awk 'NF==3' "$log" > "$tmp/today" || return 1; fi
    latest_receipts "$tmp/today" | awk '{print $1, $2, $3, "today"}' >> "$tmp/both" || return 1
    if [ -s "$away_log" ]; then
        awk 'NF!=4 || length($1)!=40 || $1 ~ /[^0-9a-f]/ {split("", last); broken=1; next}
            {last[$2]=$1 " " $2 " " $3; at[$2]=NR}
            END {if (broken) print 0, "- * 125"; for (s in last) print at[s], last[s]}' "$away_log" > "$tmp/away-lines" &&
            sort -rn "$tmp/away-lines" | awk '{print $2, $3, $4, "away"}' >> "$tmp/both" || return 1
    fi
    cp "$tmp/both" "$tmp/rows" || return 1
    while read -r old suite rc from; do
        [ "$rc" = 0 ] || continue
        red=$(awk -v suite="$suite" -v from="$from" '$4==from {next} $2==suite {own=1; if ($3!="0") red=$1} $2=="*" {all=$1} END {if (own) print red; else print all}' "$tmp/both") || return 1
        [ -z "$red" ] || { [ "$red" != "$old" ] && git merge-base --is-ancestor "$red" "$old" 2>/dev/null; } || continue
        printf '%s %s %s\n' "$old" "$suite" "$rc"
    done < "$tmp/rows"
}
reuse() {
    local old suite rc to rewritten=0
    if [ -n "$order" ]; then
        both_receipts > "$tmp/latest" || return 1
    else
        [ -s "$log" ] || return 0
        latest_receipts "$log" > "$tmp/latest" || return 1
    fi
    while read -r old suite rc; do
        [[ "$rc" = 0 && "$old" =~ ^[0-9a-f]{40}$ ]] || continue
        ! grep -Fxq -- "$suite" "$tmp/passed" || continue
        ! grep -Fxq -- "$suite" "$tmp/scans" || continue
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
        printf '%s\n' "$suite" >> "$tmp/passed" && printf '%s\t%s\n' "$suite" "$old" >> "$tmp/before" || return 1
        printf '[REUSED] %s (passed at %s, no input changed since)\n' "$suite" "${old:0:12}"
    done < "$tmp/latest"
}

station_runner() {
    SUITE_TIER_MODE=all SUITE_REPORT_PR="" SUITE_CHANGED_SINCE="" SUITE_MANIFEST="" SUITE_IMPACTED_FROM_BASE="" SUITE_FINAL_CHECK=1 SUITE_LOCK_WAIT="${SUITE_LOCK_WAIT:-600}" \
        env -u GIT_NO_REPLACE_OBJECTS bash scripts/ci/run-shell-tests.sh "$@"
}
offbox_batch() {
    local client=$anchor/cr/pr-check-offbox.sh jobs suite verdict code rc=0 out=$tmp/offbox${2:-}
    local -a caps=(--cap SUITE_RUN_BUDGET=3000)
    bash "$client" enabled || return 0
    : >> "$log" || return 1
    awk -v tip="$tip" 'FILENAME==ARGV[1] {seen[$0];next} FILENAME==ARGV[2] {if ($1==tip) last[$2]=$3;next} /\.sh$/ && !($0 in seen) && !last[$0]' \
        "$tmp/passed" "$log" "$1" > "$tmp/offbox-list" || return 1
    [ -s "$tmp/offbox-list" ] || return 0
    if [ -n "${SUITE_PARALLEL_DENY:-}" ]; then echo "OFFBOX none: SUITE_PARALLEL_DENY is set" >&2; return 0; fi
    if ! jobs=$(station_runner --print-jobs .); then echo "OFFBOX none: the runner gave no number of jobs" >&2; return 0; fi
    [ -z "${SUITE_TIMEOUT:-}" ] || caps+=(--cap "SUITE_TIMEOUT=$SUITE_TIMEOUT")
    bash "$client" run --mode batch --base "$mb" --head "$tip" --list "$tmp/offbox-list" --jobs "$jobs" --out "$out" "${caps[@]}" || return 0
    while IFS=$'\t' read -r suite verdict code _; do
        printf '%s %s %s\n' "$tip" "$suite" "$code" >> "$log" || return 1
        if [ "$verdict" = pass ]; then
            printf '%s\n' "$suite" >> "$tmp/passed" || return 1
            printf '[OFFBOX] %s\n' "$suite"
        else
            printf '%s\n' "$suite" >> "$tmp/failed" || return 1
            awk -v s="$suite" '/^(\[|== )/ {show = $1=="[FAIL]" && $2==s} show' "$out/canary.log"
            rc=1
        fi
    done < "$out/verdicts" || return 1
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

documented_commands() {
    DOCCMD_SRC_ROOT="$PWD" DOCCMD_MANIFEST="$PWD/scripts/testing/documented-commands.tsv" DOCCMD_ONLY="" \
        bash "$HIMMEL_REPO/scripts/testing/test-documented-commands.sh"
}
documented_result() {
    if [ "$1" = 0 ]; then docs_status=0; pass documented-commands; else fail documented-commands "broken command" "update the documentation"; fi
}
github_runs() {
    local rc=0
    case "${1##*/}" in
        test-*.sh) bash "$HIMMEL_REPO/scripts/handover/suite-coverage.sh" --root "$PWD" "$1" > "$tmp/asked" < /dev/null && grep -Fq -- "$1: runs in PR CI" "$tmp/asked" ;;
        *)
            echo "SUITE $1 = SKIP left to github" > "$tmp/ask" || return 1
            bash "$impact" --check "$mb..$tip" --from-file "$tmp/ask" > "$tmp/asked" 2>&1 < /dev/null || rc=$?
            [ "$rc" -le 1 ] && ! grep -Fq -- "SKIP NOT ACCEPTED $1 (" "$tmp/asked" ;;
    esac
}
away_jobs() {
    local suite reason
    awk -F '\t' 'FILENAME==ARGV[1] {if ($1=="station") why[$2]=$3; next} $1 in why {print $1 "\t" why[$1]}' "$HIMMEL_REPO/scripts/ci/suite-reasons.tsv" "$tmp/impacted" > "$tmp/station" || return 1
    while IFS=$'\t' read -r suite reason; do
        if grep -Fxq -- "$suite" "$tmp/local" && ! grep -Fxq -- "$suite" "$tmp/passed" && github_runs "$suite"; then
            printf '%s\t%s\n' "$suite" "$reason" >> "$tmp/left" || return 1
        fi
    done < "$tmp/station"
    : > "$tmp/listed" || return 1
    [ "$tests_github" != 1 ] || awk -F '\t' '$1=="skip" && $3 !~ /^skipped off-Linux only/ {print $2}' "$tmp/reasons" > "$tmp/listed" || return 1
    awk -F '\t' 'FILENAME==ARGV[1] {listed[$0]; next} FILENAME==ARGV[2] {seen[$1]; next} FILENAME==ARGV[3] {seen[$0]; next}
        !($0 in seen) {print (/\.sh$/ && !($0 in listed) ? "shell" : "js") "\t" $0; seen[$0]}' \
        "$tmp/listed" "$tmp/left" "$tmp/passed" "$tmp/local" > "$tmp/jobs" || return 1
    if [ "$fast_place" = wanted ]; then
        if [ "$trial" = 0 ] && bash "$impact" --fast-local-gate "$mb..$tip" --gate-source anchor > "$tmp/fast-gate" 2>&1 &&
            awk -F '\t' 'NF==6 && ($2=="unrun" || $2=="timeout") {open=1} END {exit open}' "$record"; then
            fast_place=before
        else
            printf 'fast\tfast-local\n' >> "$tmp/jobs" || return 1
        fi
    fi
    [ "$docs_status" != sent ] || printf 'commands\tdocumented-commands\n' >> "$tmp/jobs" || return 1
    replay_job
}
replay_job() {
    local models gaps
    [ "$tests_github" = 1 ] && [ "$order" = boat ] || return 0
    models=$(replay_models) || return 1
    [ -n "$models" ] || return 0
    gaps=$(replay_gaps "$models") || return 1
    [ -z "$gaps" ] || printf 'replay\tmodel-replay\n' >> "$tmp/jobs"
}
replay_take() {
    local from=$1 dir=$common/qa-replay kept=$common/qa-replay/$tip.$$.$RANDOM key
    key=$(jq -er '.anchor | strings | select(test("^[0-9a-f]{40}$"))' "$from/replay.json") &&
        key=$(git -C "$HIMMEL_REPO" rev-parse --verify --quiet "$key:scripts/qa/model-registry.json") &&
        [ ! -L "$dir" ] && mkdir -p "$dir" && mkdir "$kept" && { [ ! -d "$from/replay" ] || cp -R "$from/replay/." "$kept/"; } &&
        jq --arg d "$kept" --arg k "$key" --arg h "$tip" '.tree_commit = .head | .head = $h | .key = $k | .out = $d | .models |= map(.bundle = "\($d)/\(.id)/bundle.json")' \
            "$from/replay.json" > "$tmp/replay-kept.json" && atomic_write "$dir/$tip.json" < "$tmp/replay-kept.json"
}
replay_came() {
    local from=$1 verdict=$2 why=$3 models gaps
    replay_told=1
    if ! models=$(replay_models); then
        fail model-replay "the model registry of main cannot be read" "read the error above and rerun check"
    elif [ "$verdict" != pass ] || ! replay_take "$from"; then
        replay_owed_said "$models" "${why:-the answer of Boat cannot be kept}"
    elif ! gaps=$(replay_gaps "$models"); then
        replay_owed_said "$models" "the kept result cannot be read"
    elif [ -z "$gaps" ] || grep -q $'\tconfirmed\t' <<< "$gaps"; then
        replay_report "$common/qa-replay/$tip.json"
    else
        replay_owed_said "$models" "$(cut -f 3 <<< "$gaps" | awk 'NR == 1')"
    fi
}
replay_ask() {
    local models=$1 rc=0 verdict="" reason="" why
    if [ "$(bash "$anchor/cr/pr-check-offbox.sh" left-out)" != boat ]; then
        replay_owed_said "$models" "PREPUBLISH_LEFT_OUT is not on boat"
        return
    fi
    if ! printf 'replay\tmodel-replay\n' > "$tmp/replay-jobs"; then
        replay_owed_said "$models" "the job cannot be written"
        return
    fi
    bash "$anchor/cr/pr-check-offbox.sh" run --mode all --base "$mb" --head "$tip" --order boat --jobs-file "$tmp/replay-jobs" --jobs 1 --js-jobs 1 --out "$tmp/replay-away" 2> "$tmp/replay-away.err" || rc=$?
    cat "$tmp/replay-away.err" >&2
    if [ "$rc" != 0 ]; then
        why=$(sed -n 's/^OFFBOX none: //p' "$tmp/replay-away.err" | tail -n 1)
        replay_owed_said "$models" "${why:-Boat gave no result, exit $rc}"
        return
    fi
    if ! IFS=$'\t' read -r _ verdict _ _ reason < "$tmp/replay-away/verdicts"; then
        replay_owed_said "$models" "the answer of Boat cannot be read"
        return
    fi
    replay_came "$tmp/replay-away" "$verdict" "$reason"
}
away_red() {
    local suite=$1 reason=$2 log
    echo "suite failed at $place: $suite${reason:+ ($reason)}"
    case "$suite" in
        *.sh) for log in "$tmp/${away_dir:-away}"/logs/batch.log "$tmp/${away_dir:-away}"/logs/daily.log "$tmp/${away_dir:-away}/logs/$(printf '%s' "$suite" | tr '/' '_').log"; do [ ! -f "$log" ] || awk -v s="$suite" -v own="${log##*/}" 'own != "batch.log" && own != "daily.log" {print; next} /^(\[|== )/ {show = $1=="[FAIL]" && $2==s} show' "$log"; done ;;
        *) cat "$tmp/${away_dir:-away}/logs/$(printf '%s' "$suite" | tr '/' '_').log" ;;
    esac
}
away() {
    local client=$anchor/cr/pr-check-offbox.sh kept=$common/cr-prepublish-logs/$tip rc=0 jobs place suite verdict code reason bad=0
    local -a caps=()
    away_jobs || return 1
    [ -s "$tmp/jobs" ] || return 0
    jobs=$(station_runner --print-jobs .) || { suites_why="the runner gave no number of jobs"; order=none; return 1; }
    [ -z "${SUITE_TIMEOUT:-}" ] || caps=(--cap "SUITE_TIMEOUT=$SUITE_TIMEOUT")
    bash "$client" run --mode all --order "$order" --base "$mb" --head "$tip" --jobs-file "$tmp/jobs" --jobs "$jobs" --js-jobs "$(nonshell_jobs)" --out "$tmp/${away_dir:-away}" ${caps[@]+"${caps[@]}"} ${hostkey[@]+"${hostkey[@]}"} || rc=$?
    case "$rc" in
        0) ;;
        4)
            if [ "$way" = boat ]; then
                suites_why="a fenced path may not go to Boat" suites_fix="nothing was run here instead"
                order=none
                return 1
            fi
            [ "$trial" = 0 ] || { suites_why="a fenced path, so there is nothing to try"; order=none; return 1; }
            order="" here_reason="fenced path"
            : > "$tmp/station" && : > "$tmp/left" || return 1
            [ "$fast_place" = "" ] || fast_place=here
            if [ "$docs_status" = sent ]; then
                rc=0
                documented_commands || rc=$?
                documented_result "$rc"
            fi
            return 0 ;;
        76)
            suites_why="no free machine" suites_fix="rerun check later; not a pass, CI item 19 still requires the suite proof"
            suite_deferred=1
            return 1 ;;
        *)
            suites_why="no result from a test machine" suites_fix="rerun check; nothing was run here instead"
            order=none
            return 1 ;;
    esac
    place=$(cat "$tmp/${away_dir:-away}/place") && [ -n "$place" ] || return 1
    if [ "$(cut -f 1 "$tmp/${away_dir:-away}/verdicts" | sort)" != "$(cut -f 2 "$tmp/jobs" | sort)" ]; then
        suites_why="a sent job has no single answer" suites_fix="rerun check; nothing was run here instead"
        order=none
        return 1
    fi
    [ "$trial" = 0 ] || kept=$common/$store/.logs/$tip
    if ! { [ ! -L "${kept%/*}" ] && mkdir -p "$kept" && kept="$kept/$(date -u +%Y%m%dT%H%M%SZ).$$" && { [ ! -e "$kept" ] || kept=$kept.2; } && mkdir "$kept" && rm -f "$tmp/${away_dir:-away}/answer" && cp -R "$tmp/${away_dir:-away}/." "$kept/"; }; then
        suites_why="the logs cannot be saved" suites_fix="make room for them and rerun check; nothing was run here instead"
        order=none
        return 1
    fi
    find "${kept%/*/*}" -mindepth 1 -maxdepth 1 -mtime +30 -exec rm -rf {} +
    echo "LOGS $place $kept"
    mkdir -p "${away_log%/*}" || return 1
    while IFS=$'\t' read -r suite verdict code _ reason; do
        case "$suite:$verdict" in
            model-replay:*)
                replay_came "$tmp/${away_dir:-away}" "$verdict" "$reason"
                continue ;;
            fast-local:*)
                fast_place=$place
                if [ "$verdict" != pass ] || ! away_fast; then
                    bad=1 fast_place=""
                    away_red "$suite" "$reason"
                fi
                continue ;;
            documented-commands:cut)
                echo "not finished at $place: $suite"
                documented_result 1
                continue ;;
            documented-commands:*)
                [ "$verdict" = pass ] || away_red "$suite" "$reason"
                documented_result "$code"
                continue ;;
            *:cut)
                echo "not finished at $place: $suite"
                printf '%s\n' "$suite" >> "$tmp/failed" || return 1
                bad=1
                continue ;;
        esac
        printf '%s\t%s\n' "$suite" "$place" >> "$tmp/where" || return 1
        [ "$verdict" = skip ] || printf '%s %s %s %s\n' "$tip" "$suite" "$code" "$place" >> "$away_log" || return 1
        [ "$code" = 0 ] || [ "$away_log" = "$log" ] || printf '%s %s %s %s\n' "$tip" "$suite" "$code" "$place" >> "$log" || return 1
        case "$verdict" in
            pass)
                printf '%s\n' "$suite" >> "$tmp/passed" || return 1
                printf '[OFFBOX] %s\n' "$suite"
                [ "$reason" != "skipped cases" ] || printf '[SKIPPED CASES] %s\n' "$suite" ;;
            skip)
                echo "SUITE $suite = SKIP $reason"
                printf '%s\t%s\n' "$suite" "$reason" >> "$tmp/skipped" || return 1 ;;
            *)
                printf '%s\n' "$suite" >> "$tmp/failed" || return 1
                away_red "$suite" "$reason"
                bad=1 ;;
        esac
    done < "$tmp/${away_dir:-away}/verdicts" || return 1
    return "$bad"
}
away_fast() {
    local -a into=()
    if [ "$trial" = 1 ]; then into=(--into "$common/$store/.fast"); fi
    bash "$impact" --fast-local "$mb..$tip" --from-run "$tmp/${away_dir:-away}/fast" ${into[@]+"${into[@]}"}
}
ran_rows() {
    awk -F '\t' -v fast="$fast_place" -v tip="$tip" -v why="$here_reason" '
        FILENAME==ARGV[1] {before[$1]=$2; next}
        FILENAME==ARGV[2] {where[$1]=$2; next}
        FILENAME==ARGV[3] {passed[$0]; next}
        FILENAME==ARGV[4] {quick[$1]=$2; next}
        FILENAME==ARGV[5] {skipped[$1]=$2; next}
        FILENAME==ARGV[6] {ci[$0]; next}
        FILENAME==ARGV[7] {station[$1]=$2; next}
        FILENAME==ARGV[8] {left[$1]; next}
        function ran(place, reason) {print "ran " place " " $0 (reason=="" ? "" : " " reason)}
        $0 in before {ran("before", before[$0]); next}
        $0 in passed {if ($0 in where) ran(where[$0], station[$0]); else ran("here", why); next}
        $0 in quick {
            if (quick[$0]!="pass") ran("github", quick[$0])
            else if (fast=="before") ran("before", tip)
            else if (fast=="here") ran("here", why)
            else ran(fast, station[$0])
            next
        }
        $0 in skipped {ran("skip", skipped[$0]); next}
        $0 in ci || $0 in left {ran("github", station[$0])}' \
        "$tmp/before" "$tmp/where" "$tmp/passed" "$tmp/fl" "$tmp/skipped" "$tmp/ci" "$tmp/station" "$tmp/left" "$tmp/impacted" || return 1
    if [ "$docs_status" = skip ]; then echo "ran skip documented-commands no-docs-skills-hooks"
    elif [ -n "$here_reason" ]; then echo "ran here documented-commands $here_reason"
    else echo "ran $(cat "$tmp/${away_dir:-away}/place") documented-commands"; fi
    ran_last
}
replay_models() {
    tests_github_replayed "$base" "$mb" "$tip" > "$tmp/replayed" || return 1
    cut -f 1 "$tmp/replayed" | sort -u | paste -sd , -
}
replay_gaps() {
    local key
    key=$(git rev-parse --verify --quiet "$base:scripts/qa/model-registry.json") || return 1
    tests_github_replay_gaps "$common/qa-replay/$tip.json" "$key" "$mb" "$tip" "$1"
}
replay_line() {
    local models gaps place
    models=$(replay_models) || return 1
    [ -n "$models" ] || return 0
    gaps=$(replay_gaps "$models") || return 1
    if [ -z "$gaps" ]; then
        place=$(jq -r 'if has("tree_commit") then "boat" else "here" end' "$common/qa-replay/$tip.json") || return 1
        echo "ran $place model-replay $models"
    else echo "ran owed model-replay $models: the merge waits for the run on Boat"; fi
}
replay_owed_said() {
    skip model-replay "owed: $1: $2; the merge waits for it"
    echo "run check again, with PREPUBLISH_LEFT_OUT on boat"
}
replay_step() {
    local models gaps=""
    [ "$replay_told" = 0 ] || return 0
    if ! models=$(replay_models) || ! { [ -z "$models" ] || gaps=$(replay_gaps "$models"); }; then
        fail model-replay "the model registry of main cannot be read" "read the error above and rerun check"
    elif [ -z "$models" ]; then
        skip model-replay no-registered-model
    elif [ -z "$gaps" ]; then
        echo "[REUSED] model replay for ${tip:0:12}"
        replay_report "$common/qa-replay/$tip.json"
    elif [ "$failed" != 0 ]; then
        skip model-replay earlier-failure
    else
        replay_ask "$models"
    fi
}
ran_last() {
    if [ "$trial" = 0 ]; then replay_line || return 1; fi
    echo "ran here shellcheck it never leaves this computer"
    if [ "$evidence_status" = owed ]; then echo "ran owed evidence a recording is asked for before the merge"; else echo "ran here evidence none was run"; fi
}

scan_list() {
    local rows=scripts/ci/final-check-scans.txt at
    at=$(git ls-tree --full-tree "$tip" -- "$rows") || return 1
    if [ -z "$at" ]; then
        at=$(git ls-tree --full-tree "$mb" -- "$rows") || { echo "prepublish: cannot read the merge base" >&2; return 1; }
        if [ -z "$at" ]; then echo "prepublish: no scan list before this change; the short scans are left to CI"; return 0; fi
    fi
    git show "$tip:$rows" > "$tmp/scanlist" || { echo "prepublish: no whole-tree scan list at the branch's tip" >&2; return 1; }
    awk -F '\t' '!/^#/ && $2 == "run" {print $1}' "$tmp/scanlist" > "$tmp/scans" || return 1
    [ -s "$tmp/scans" ] || { echo "prepublish: no run row in the scan list" >&2; return 1; }
}
scans_passed() {
    local suite rc=0
    while IFS= read -r suite; do
        grep -Fxq -- "$suite" "$tmp/passed" || { echo "prepublish: whole-tree scan without a pass: $suite" >&2; rc=1; }
    done < "$tmp/scans"
    return "$rc"
}
final_scans() {
    local rc=0
    [ -s "$tmp/scans" ] || return 0
    if [ -n "$way" ] || offbox_batch "$tmp/scans" -scans; then shell_batch "$tmp/scans" . || rc=1; else rc=1; fi
    [ "$suite_deferred" = 0 ] || return 1
    scans_passed || rc=1
    return "$rc"
}

suites() {
    local impact=$anchor/cr/impacted-suites.sh log=$cert.suites record=$common/fast-local/$tip.tsv bad=0 fast_bad
    [ ! -L "$log" ] || return 1
    start_phase impact-list
    bash "$impact" "$mb..$tip" > "$tmp/impacted" || return 1
    bash "$impact" --plan "$mb..$tip" > "$tmp/plan" || return 1
    awk '$1=="LOCAL" {print $2}' "$tmp/plan" > "$tmp/local" || return 1
    awk '$1=="CI" {print $2}' "$tmp/plan" > "$tmp/ci" || return 1
    suite_count=$(awk 'END {print NR}' "$tmp/impacted") || return 1
    : > "$tmp/passed" && : > "$tmp/failed" && : > "$tmp/skipped" && : > "$tmp/fl" && : > "$tmp/before" && : > "$tmp/where" && : > "$tmp/station" && : > "$tmp/left" && : > "$tmp/scans" || return 1
    scan_list || return 1
    start_phase reuse
    [ "$trial" = 1 ] || reuse || return 1
    if grep -Eq '^impacted-suites: plan .* [1-9][0-9]* fast-local$' "$tmp/plan"; then fast_place=wanted; fi
    if [ -n "$order" ]; then
        start_phase test-machines
        cat "$tmp/scans" >> "$tmp/local" || return 1
        away || bad=1
        [ "$fast_place" != wanted ] || order=none
        [ "$order" != none ] && [ "$suite_deferred" = 0 ] || return 1
        [ -z "$order" ] || scans_passed || bad=1
        [ -z "$order" ] || : > "$tmp/local" || return 1
    fi
    if [ -z "$order" ]; then
        start_phase scans
        final_scans || return 1
    fi
    [ "$trial" = 0 ] || record=$common/$store/.fast/$tip.tsv
    start_phase fast-local
    case "$fast_place" in
        wanted | here) if ! bash "$impact" --fast-local "$mb..$tip"; then bad=1 fast_place=""; fi ;;
    esac
    if [ -n "$fast_place" ]; then
        awk -F '\t' 'NF==6 && $1 ~ /(^|\/)test-[^\/]+\.sh$/ {print $1 "\t" $2}' "$record" > "$tmp/fl" || return 1
    fi
    fast_bad=$bad
    start_phase offbox
    if [ -n "$way" ] || offbox_batch "$tmp/local"; then
        start_phase shell-suites
        shell_batch "$tmp/local" --impacted "$mb..$tip" . || bad=1
    else
        bad=1
    fi
    if [ "$fast_bad" = 1 ]; then suite_deferred=0; fi
    [ "$suite_deferred" = 0 ] || return 1
    start_phase nonshell-suites
    nonshell_batch "$tmp/local" || bad=1
    start_phase suite-results
    awk -F '\t' 'FILENAME==ARGV[1] {fl[$1]=$2;next}
        FILENAME==ARGV[2] {failed[$0];next}
        FILENAME==ARGV[3] {passed[$0];next}
        FILENAME==ARGV[4] {skipped[$1]=$2;next}
        FILENAME==ARGV[5] {ci[$0];next}
        FILENAME==ARGV[6] {left[$1]=$2;next}
        $0 in failed {next}
        $0 in passed {print "SUITE " $0 " = PASS"; next}
        $0 in fl {print "SUITE " $0 " = " (fl[$0]=="pass" ? "PASS" : "CI"); next}
        $0 in skipped {print "SUITE " $0 " = SKIP " skipped[$0]; next}
        $0 in left {print "SUITE " $0 " = SKIP left to github, a ruled skip with its run and sum is owed: " left[$0]; next}
        $0 in ci {print "SUITE " $0 " = CI"}' \
        "$tmp/fl" "$tmp/failed" "$tmp/passed" "$tmp/skipped" "$tmp/ci" "$tmp/left" "$tmp/impacted" > "$tmp/verdicts" || return 1
    if [ "$trial" = 1 ]; then
        bash "$impact" --check "$mb..$tip" --from-file "$tmp/verdicts" --into "$common/$store/.fast" || bad=1
    else
        bash "$impact" --check "$mb..$tip" --from-file "$tmp/verdicts" --record --branch "$branch" --head "$tip" || bad=1
    fi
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
    if [ "$tests_github" = 1 ] || [ -n "$way" ]; then return; fi
    evidence_sandbox "$key"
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
    if [ "$failed" = 0 ]; then exit "$((trial * 9))"; fi
    if [ "$hard" = 0 ] && [ "$deferred" = 1 ]; then exit 75; fi
    exit 1
}

scan_range() {
    local scan=$tmp/scan main=$tmp/main texts=prepublish-texts-$tip f p out
    local -a drop=()
    mkdir -p "$scan/$texts" "$main" || die "no scratch directory"
    out=$(git rev-list --min-parents=3 "$mb..$tip") || { fail secret-scan "the commits of the range cannot be read" "check the range"; return; }
    if [ -n "$out" ]; then
        fail secret-scan "the branch has a merge with more than two parents: ${out%%$'\n'*}" "make it again as merges of two branches each"
        return
    fi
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
    if ! { cp "$main/.leak-classes-ignore" "$scan/.leak-classes-ignore" &&
        { echo "title of the change" && cat "$tmp/title"; } > "$scan/$texts/title" &&
        { echo "text of the change" && cat "$tmp/body"; } > "$scan/$texts/body" &&
        { echo "messages in the range" && git log --format=%B "$mb..$tip"; } > "$scan/$texts/messages" &&
        git -c core.quotePath=false log --no-color --full-history -p --text --no-textconv --no-ext-diff --no-renames --diff-merges=remerge --format= "$mb..$tip" \
            -- . ${drop[@]+"${drop[@]}"} > "$tmp/patches" &&
        { echo "lines added in the range" && LC_ALL=C tr -d '\000' < "$tmp/patches" |
            awk '/^diff /{h=0} /^@@/{h=1; next} h && /^[+]/{print substr($0, 2)}'; } > "$scan/$texts/added" &&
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
suites_rows() {
    local impact=$anchor/cr/impacted-suites.sh
    local log=$cert.suites rc=0
    suites_why="the suite row was not recorded" suites_fix="read the refusal above"
    : > "$tmp/where" && : > "$tmp/ruled" && : > "$tmp/impacted" || return 1
    suites_github_row > "$tmp/row" 2>&1 || rc=$?
    cat "$tmp/row"
    [ "$rc" != 0 ] || return 0
    awk '/^impacted-suites: CI NOT ACCEPTED [^ ]+ \(/ {print $5}' "$tmp/row" > "$tmp/left-out" && [ -s "$tmp/left-out" ] || return 1
    suites_why="what counts for the suites GitHub leaves out cannot be read" suites_fix="read the error above and rerun check"
    bash "$impact" --plan "$mb..$tip" > "$tmp/plan" || return 1
    : > "$tmp/passed" && : > "$tmp/failed" && : > "$tmp/skipped" && : > "$tmp/left" || return 1
    left_out_answers && ruled_in_text || return 1
    if [ -s "$tmp/open" ]; then rows_left=1; return 0; fi
    suites_github_row
}
suites_github() {
    local impact=$anchor/cr/impacted-suites.sh
    local log=$cert.suites rc=0
    if [ "$rows_left" = 1 ]; then
        { suites_left_out && suites_github_row; } || rc=$?
    fi
    suite_count=$(awk 'END {print NR}' "$tmp/impacted") || return 1
    return "$rc"
}
suites_github_row() {
    local -a keep=()
    [ "$files_only" = 1 ] || [ "$failed" = 1 ] || keep=(--record --branch "$branch" --head "$tip")
    awk -F '\t' 'FILENAME==ARGV[1] {print "SUITE " $1 " = PASS"; next} {print "SUITE " $1 " = SKIP ruled chief decision " $2 ", " $3}' "$tmp/where" "$tmp/ruled" > "$tmp/verdicts" || return 1
    bash "$impact" --check "$mb..$tip" --from-file "$tmp/verdicts" ${keep[@]+"${keep[@]}"} --tests-github --ci-rest-into "$tmp/impacted"
}
left_out_answers() {
    local log=$cert.suites cert=$cert file
    local -a logs=()
    record_file cr-prepublish-google
    away_log=$cert
    for file in "$log" "$away_log"; do [ ! -e "$file" ] || logs+=("$file"); done
    : > "$tmp/red" && : > "$tmp/red-here" || return 1
    awk -v tip="$tip" -v away="$away_log" -v red="$tmp/red" -v red_here="$tmp/red-here" '
        FILENAME==ARGV[1] {left[$0]; next}
        FILENAME==away && (NF!=4 || length($1)!=40 || $1 ~ /[^0-9a-f]/) {split("", code)}
        $1!=tip || !($2 in left) {next}
        $3!="0" {failed[$2]}
        FILENAME==away && NF==4 {code[$2]=$3; at[$2]=$4}
        FILENAME!=away && NF==3 {here[$2]=$3}
        END {
            for (s in failed) print s > red
            for (s in here) if (here[s]!="0") {print s > red_here; delete code[s]}
            for (s in code) if (code[s]=="0") print s "\t" at[s]
        }' "$tmp/left-out" ${logs[@]+"${logs[@]}"} > "$tmp/where" &&
        awk -F '\t' 'FILENAME==ARGV[1] {passed[$1]; next} !($0 in passed)' "$tmp/where" "$tmp/left-out" > "$tmp/unpassed" &&
        tests_github_skips "$base" "$mb" "$tip" "$branch" "$tmp/unpassed" "$tmp/red" "$tmp"
}
ruled_in_text() {
    local suite bad=0
    while IFS=$'\t' read -r suite _; do
        grep -Fxq -- "Ruled skip: $suite" "$tmp/body" || { echo "the text of the pull request lacks this line: Ruled skip: $suite"; bad=1; }
    done < "$tmp/ruled"
    [ "$bad" = 1 ] || return 0
    suites_why="the text of the pull request does not name a ruled skip" suites_fix="add the lines named above and rerun check"
    return 1
}
left_out_way() {
    local rc=0
    awk 'FILENAME==ARGV[1] {left[$0]; next} $1=="LOCAL-FAST" && $2 in left {hit=1} END {exit !hit}' "$tmp/local" "$tmp/plan" || rc=$?
    case "$rc" in 0 | 1) ;; *) suites_why="the fast class cannot be read"; return 2 ;; esac
    order=$(bash "$anchor/cr/pr-check-offbox.sh" left-out)
    if [ "$order" != boat ]; then
        order=$(bash "$anchor/cr/pr-check-offbox.sh" place)
        case "$order" in google | boat-google) ;; *) order="" ;; esac
    fi
    if [ "$rc" = 0 ]; then
        suites_why="GitHub leaves out a suite of the fast class" suites_fix=$without
    elif [ -z "$order" ]; then
        suites_why="GitHub leaves out a suite, and no test machine is set" suites_fix="$without${here:+; the operator can also set PREPUBLISH_LEFT_OUT}"
    else
        return 0
    fi
    return 1
}
files_left_out() {
    local order
    note suites "a suite GitHub leaves out still needs a test machine: $(cut -f 1 "$tmp/open" | paste -sd ' ' -)"
    cut -f 1 "$tmp/open" > "$tmp/local" || die "cannot list the suites GitHub leaves out"
    left_out_way || fail suites "$suites_why" "$suites_fix"
}
suites_left_out() {
    local order suite why bad=0 found=0
    cut -f 1 "$tmp/open" > "$tmp/local" || return 1
    left_out_way || found=$?
    [ "$found" != 2 ] || return 1
    if [ "$found" = 0 ]; then
        suites_why="GitHub leaves out a suite that has no pass from a test machine" suites_fix="fix the suites named above and rerun check"
        awk -F '\t' 'FILENAME==ARGV[1] {ruled[$1]; next} FILENAME==ARGV[2] {if ($1=="skip" && $3 !~ /^skipped off-Linux only/ && $2 in ruled) skipped[$2]; next} !($1 in skipped) {print $1}' \
            "$tmp/rulings" "$tmp/reasons" "$tmp/open" | awk 'FILENAME==ARGV[1] {red[$0]; next} !($0 in red)' "$tmp/red-here" - > "$tmp/local" || return 1
        away || bad=1
        [ -n "$order" ] || suites_why="a path of this change may not leave this computer" suites_fix=$without
        if ! left_out_answers || ! ruled_in_text; then suite_deferred=0; return 1; fi
    fi
    while IFS=$'\t' read -r suite why; do
        echo "left out by GitHub, no pass from a test machine: $suite (no ruled skip: $why)"
        ! grep -Fxq -- "$suite" "$tmp/red-here" || echo "it failed on this computer at this version; a new version starts afresh: $suite"
        bad=1
        grep -Fxq -- "$suite" "$tmp/local" || { suite_deferred=0 suites_why="GitHub leaves out a suite that has no pass from a test machine" suites_fix="fix the suites named above and rerun check"; }
    done < "$tmp/open"
    return "$bad"
}
ran_rows_github() {
    awk -F '\t' '
        FILENAME==ARGV[1] {at[$1]=$2; next}
        FILENAME==ARGV[2] {ruled[$1]="ruled skip, decision " $2 ", " $3; next}
        $0 in ruled {print "ran skip " $0 " " ruled[$0]; next}
        {print "ran " ($0 in at ? at[$0] : "github") " " $0}' "$tmp/where" "$tmp/ruled" "$tmp/impacted" || return 1
    echo "ran skip documented-commands left to github"
    ran_last
}
scan_github() {
    local order left log=$cert.suites cert=$cert tests_github=0 bad=0 away_dir=away-scans
    : > "$tmp/passed" && : > "$tmp/failed" && : > "$tmp/skipped" && : > "$tmp/left" && : > "$tmp/station" && : > "$tmp/scans" || return 1
    scan_list || return 1
    [ -s "$tmp/scans" ] || return 0
    order=$(bash "$anchor/cr/pr-check-offbox.sh" place) || return 1
    case "$order" in google | boat-google) ;; *) order="" ;; esac
    left=$(bash "$anchor/cr/pr-check-offbox.sh" left-out) || return 1
    [ "$left" != boat ] || order=boat
    if [ -z "$order" ]; then
        note scans "not run before the push, no rented machine is set; GitHub runs them"
        return 0
    fi
    cp "$tmp/scans" "$tmp/local" || return 1
    record_file cr-prepublish-google
    away_log=$cert
    away || bad=1
    [ "$order" != none ] && [ "$suite_deferred" = 0 ] || return 1
    if [ -z "$order" ]; then
        note scans "not run before the push, a path of this change may not be sent; GitHub runs them"
        return 0
    fi
    scans_passed || bad=1
    return "$bad"
}
check_github() {
    local step
    if [ -s "$tmp/ev-required" ]; then evidence_status=owed; fi
    docs_status=skip
    for step in evidence documented-commands suites fast-local; do skip "$step" "left to github"; done
    start_phase github-suites
    if suites_github; then
        start_phase scans
        suites_why="a whole-tree scan has no pass" suites_fix="fix the scans named above and rerun check"
        if scan_github; then return; fi
    fi
    if [ "$suite_deferred" = 1 ] && [ ! -s "$tmp/failed" ] && [ "$hard" = 0 ]; then
        defer suites "$suites_why" "$suites_fix"
    else
        fail suites "$suites_why" "$suites_fix"
    fi
}
check() {
    check_from=$SECONDS
    start_phase setup
    local title="" body="" pr_base="" core_default="" default_commit="" base_commit=""
    local docs_status=0 evidence_status=skip suite_count=0 tests="" consent gh_refused=0
    while [ $# -gt 0 ]; do
        if [ "$1" = --files-only ]; then
            files_only=1
            shift
            continue
        fi
        [ $# -ge 2 ] || die "missing argument"
        case "$1" in
            --title-file) title=$2 ;;
            --body-file) body=$2 ;; --base) pr_base=$2 ;;
            --tests)
                [ -z "$tests" ] || [ "$tests" = "$2" ] || die "conflicting --tests options"
                case "$2" in github|boat) tests=$2 ;; *) die "--tests takes github or boat" ;; esac ;;
            --trial)
                [ "$trial" = 0 ] || die "supply --trial only once"
                case "$2" in google|boat-google|boat) order=$2 trial=1 store=cr-prepublish-trial ;; *) die "--trial takes google, boat-google or boat" ;; esac ;;
            --google-hostkey) hostkey=(--google-hostkey "$2") ;;
            --mutate) die "--mutate is retired: put '# mutate: <path>::<text>' (or '# mutate: <path>:<line>') in the driver header" ;;
            *) die "unknown argument $1" ;;
        esac
        shift 2
    done
    [ -f "$title" ] && [ -f "$body" ] || die "supply --title-file and --body-file"
    [ "$trial" = 1 ] || [ "${#hostkey[@]}" = 0 ] || die "--google-hostkey goes only with --trial"
    [ "$trial" = 0 ] || [ -z "$tests" ] || die "--trial and --tests do not go together"
    [ "$trial" = 0 ] || [ "$files_only" = 0 ] || die "--trial and --files-only do not go together"
    case "$tests" in github) tests_github=1 ;; boat) order=boat ;; esac
    if [ "$order" = boat ]; then
        [ "${#hostkey[@]}" = 0 ] || die "--google-hostkey does not go with Boat"
        consent=$(bash "$anchor/cr/pr-check-offbox.sh" left-out) || die "cannot read Boat consent"
        [ "$consent" = boat ] || die "Boat needs PREPUBLISH_LEFT_OUT=boat in both the active config and the account config"
    fi
    if [ "$trial" = 0 ] && [ "$tests" != boat ]; then
        here=$(bash "$anchor/cr/pr-check-offbox.sh" tests-here) || here=unknown
        case "$tests_github:$here" in
            *:) ;;
            1:*) without="remove the reason named here; if that is not possible, the operator decides how this change goes on, because no test may start on this computer" ;;
            0:off) die "no test may start on this computer (PREPUBLISH_TESTS_HERE is off): run check --tests github, or check --tests boat" ;;
            *) die "cannot tell whether a test may start on this computer: repair the settings named above, or run check --tests github" ;;
        esac
    fi
    if [ "$trial" = 1 ]; then
        echo "TRIAL $order: this check counts for nothing"
    elif [ -z "$tests" ]; then
        order=$(bash "$anchor/cr/pr-check-offbox.sh" place)
        case "$order" in google|boat-google) ;; *) order="" ;; esac
    fi
    way=$order
    if [ "$branch" = "$db" ] || ! clean; then die "need a clean feature branch"; fi
    SHARED_BRANCH_LOCK_HOLDER_PID=$$ bash "$lock" acquire . "$branch" check || die "branch locked"
    locked=1
    record_path
    checking=1
    start_phase fetch
    # shellcheck disable=SC1091
    . "$anchor/lib/portable-timeout.sh" || die "missing timeout helper"
    local -a fetch_args=(origin "$db")
    # shellcheck disable=SC1091
    if [ -r "$anchor/lib/core-spec-gate.sh" ] && . "$anchor/lib/core-spec-gate.sh"; then
        core_default=$(core_spec_default "$net_timeout")
        case "$core_default" in
            "FAIL "*) die "$core_default"$'\n'"$(core_spec_remedy "$core_default")" ;;
            "DEFAULT "*)
                fetch_args=(--refmap= origin "+refs/heads/$db:refs/remotes/origin/$db")
                if [ -n "$pr_base" ] && [ "$pr_base" != "$db" ]; then
                    git check-ref-format --branch "$pr_base" >/dev/null || die "bad --base $pr_base"
                    fetch_args+=("+refs/heads/$pr_base:refs/remotes/origin/$pr_base")
                fi ;;
        esac
    fi
    timeout "$net_timeout" git fetch "${fetch_args[@]}" || die "fetch failed or timed out after ${net_timeout}s"
    drop_certificate
    case "$core_default" in
        "DEFAULT "*)
            git merge-base --is-ancestor "${core_default##* }" "$base" || die "the fetched $db does not contain origin's default commit, rerun check"
            default_commit=$(git rev-parse --verify "$base^{commit}") || die "cannot read $db"
            base_commit=$(git rev-parse --verify "refs/remotes/origin/${pr_base:-$db}^{commit}") || die "cannot read origin/${pr_base:-$db}" ;;
    esac
    mb=$(git merge-base "$base" "$tip") || die "no merge base"
    git diff --name-only --no-renames "$mb" "$tip" > "$tmp/changed" || die "cannot list paths"
    git diff --name-status -M -z "$mb" "$tip" > "$tmp/names" || die "cannot list paths"
    mkdir -p "${cert%/*}" || die "no record directory"
    cp -- "$title" "$tmp/title" || die "unreadable title"
    cp -- "$body" "$tmp/body" || die "unreadable body"
    start_phase core
    core_step
    start_phase body
    if bash scripts/ci/check-pr-body-local.sh "$tmp/title" "$tmp/body"; then
        pass body
    else
        fail body "invalid PR" "correct the title and body"
    fi
    release_note_gate
    if [ "$tests_github" = 1 ]; then
        gh_yes=$(tests_github_refusal "$base" "$mb" "$tip" "$branch") || { gh_refused=1; fail tests-github "$gh_yes" "$without"; }
    fi
    start_phase evidence-decision
    evidence_decide
    start_phase range-gates
    ranges
    join_note
    if [ "$tests_github" = 1 ]; then
        start_phase secret-scan
        scan_range
    fi
    start_phase review-first
    [ "$trial" = 1 ] || review first
    if [ "$tests_github" = 1 ] && [ "$gh_refused" = 0 ]; then
        start_phase suite-rows
        suites_rows || fail suites "$suites_why" "$suites_fix"
    fi
    [ "$rows_left" = 0 ] || { [ "$files_only" = 0 ] && [ "$failed" = 0 ]; } || files_left_out
    [ "$files_only" = 0 ] || pool_room
    [ "$failed" = 0 ] || finish
    if [ "$files_only" = 1 ]; then
        echo "FILES-ONLY: no gate that reads files failed; this is not the upload check and writes no certificate"
        finish
    fi
    if [ "$tests_github" = 1 ]; then
        check_github
        start_phase review
        review
        start_phase model-replay
        replay_step
        if [ "$failed" = 0 ]; then
            start_phase certificate
            clean && [ "$(git merge-base "$base" "$tip")" = "$mb" ] || die "review inputs moved"
            write_certificate
        fi
        finish
    fi
    start_phase evidence
    if [ "$trial" = 1 ]; then skip evidence trial
    elif [ -z "$way" ]; then evidence_steps
    elif [ -s "$tmp/ev-required" ]; then
        evidence_status=owed
        skip evidence "owed: the recording is asked for before the merge"
    fi
    [ "$failed" = 0 ] || finish
    start_phase documented-commands
    if ! grep -Eq '^(docs/|[.]claude/commands/|scripts/hooks/|scripts/cr/README[.]md$)|(^|/)SKILL[.]md$' "$tmp/changed"; then
        docs_status=skip
        skip documented-commands no-docs-skills-hooks
    elif [ -n "$order" ]; then docs_status=sent
    elif documented_commands; then
        pass documented-commands
    else
        fail documented-commands "broken command" "update the documentation"
    fi
    if suites; then
        pass suites
    elif [ "$suite_deferred" = 1 ] && [ ! -s "$tmp/failed" ] && [ "$hard" = 0 ]; then
        if [ "$suites_why" = "no free machine" ]; then
            defer suites "$suites_why" "$suites_fix"
        else
            defer suites "suite slots busy after ${SUITE_LOCK_WAIT:-600}s" "rerun check when a slot frees or raise SUITE_LOCK_WAIT; not a pass, CI item 19 still requires the suite proof"
        fi
        finish
    else
        fail suites "$suites_why" "$suites_fix"
    fi
    start_phase model-replay
    if [ "$trial" = 1 ]; then skip model-replay trial
    elif [ -n "$way" ]; then :
    elif [ "$failed" = 0 ]; then model_replay; else skip model-replay earlier-failure; fi
    skip coderabbit github-app
    start_phase review
    if [ "$trial" = 1 ]; then skip review trial; else review; fi
    start_phase install-check
    install_recipe
    if [ "$trial" = 0 ] && [ -n "$way" ]; then start_phase model-replay; replay_step; fi
    if [ "$failed" = 0 ]; then
        start_phase certificate
        clean && [ "$(git merge-base "$base" "$tip")" = "$mb" ] || die "review inputs moved"
        write_certificate
    fi
    finish
}

note() { printf 'NOTE %s: %s\n' "$1" "$2"; }
release_note_gate() {
    local rule=$anchor/lib/release_note.py audience=$anchor/release/audience.json
    git diff -z --no-renames --name-only "${base_commit:-$base}...$tip" | tr '\0' '\n' > "$tmp/noted" || die "cannot list paths"
    if [ ! -f "$rule" ] || [ ! -f "$audience" ]; then
        note release-note "not checked: this himmel copy has no release-note rule"
    elif python3 -I -B "$rule" check "$tmp/body" "$tmp/noted" "$audience"; then
        pass release-note
    else
        fail release-note "GitHub's policy gate would refuse this PR text" "correct the '## Release note' block of the body"
    fi
}
install_recipe() {
    local line
    line=$(bash "$anchor/vm/try-install.sh" --check "$mb" "$tip") || line="cannot tell whether this head was tried"
    [ -z "$line" ] || note install-recipe "$line"
}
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
    local dir=$common/qa-replay res=$tmp/replay.json rc=0 kept=$common/qa-replay/$tip.$$.$RANDOM key why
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
    replay_report "$res"
}
replay_report() {
    local res=$1 verdict id reason bundle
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
    if [ "$trial" = 0 ] && [ -n "$way" ]; then
        record_file cr-prepublish-google
        away_log=$cert
    fi
    record_file "$store"
    away_log=${away_log:-$cert.suites}
}
record_file() {
    local dir=$common/$1 part rest=$branch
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
    local t b p form='v 2' ran=0
    : > "$tmp/ran"
    if [ -n "$way" ]; then form='v 3'; ran_rows > "$tmp/ran" || die "cannot name where the tests ran"; fi
    if [ "$tests_github" = 1 ]; then form='v 3' ran=github; ran_rows_github > "$tmp/ran" || die "cannot name where the tests run"; fi
    if [ "$trial" = 1 ]; then form="TRIAL $way"; fi
    # shellcheck disable=SC1091
    . "$anchor/lib/sha256-bin.sh" || exit 2
    t=$(sha256_hex "$tmp/title") || die "cannot hash title"
    b=$(sha256_hex "$tmp/body") || die "cannot hash body"
    p=$(sha256_hex "$tmp/proofs") || die "cannot hash inputs"
    umask 077
    if ! { printf '%s\n' "$form" "branch $branch" "head $tip" "base $mb" "inputs $t $b $p" \
        'step range-gates 0' "step documented-commands $docs_status" "step suites $ran $suite_count" \
        'step coderabbit app' "step evidence $evidence_status" 'step body 0' 'step review 0' && cat "$tmp/ran"; } | atomic_write "$cert"; then
        die "cannot save certificate"
    fi
}

core_step() {
    local verdict first
    case "$core_default" in
        "") fail core "unread (cannot load core-spec-gate.sh at $anchor/lib)" "update the primary checkout"; return ;;
        "SKIP "*) skip core "${core_default#SKIP }"; return ;;
    esac
    verdict=$(core_spec_rules "$default_commit")
    case "$verdict" in
        RULES) if verdict=$(core_spec_gate_range "$(head -n 1 "$tmp/title")" "$default_commit" "$base_commit"); then pass core; return; fi ;;
        "SKIP "*) skip core "${verdict#SKIP }"; return ;;
    esac
    first=$(printf '%s\n' "$verdict" | awk '/^FAIL / { sub(/^FAIL /, ""); print; exit }')
    fail core "${first:-unread (the core gate gave no result)}" "$(core_spec_remedy "$verdict")"
}

refuse() { echo "REFUSED $1"; failed=1; }
left_out_refused() {
    local dir=$tmp/main-ci top suite place words why rc=0 absent
    local -a names=()
    if ! { mkdir "$dir" && git archive "$base" scripts/ci scripts/handover/suite-coverage.sh | tar -xf - -C "$dir" && [ -r "$dir/scripts/ci/suite-tiers.tsv" ] &&
        top=$(git rev-parse --show-toplevel) && awk 'NR>12 && $1=="ran" && $3!="shellcheck" && $3!="evidence" && $3!="documented-commands" && $3!="model-replay"' "$cert" > "$tmp/rows"; }; then
        refuse "tests-github: main's suite coverage or suite tiers are unreadable"
        return
    fi
    while read -r _ _ suite _; do case "${suite##*/}" in test-*.sh) names+=("$suite") ;; esac; done < "$tmp/rows"
    if ! { : > "$tmp/coverage" && awk '$2!="github" {print $3}' "$tmp/rows" > "$tmp/left-out"; }; then refuse "tests-github: the certificate cannot be read"; return; fi
    if [ "${#names[@]}" -gt 0 ]; then
        bash "$dir/scripts/handover/suite-coverage.sh" --root "$top" "${names[@]}" > "$tmp/coverage" < /dev/null || rc=$?
        case "$rc" in 0 | 3) ;; *) refuse "tests-github: main's suite coverage gave no answer"; return ;; esac
    fi
    if ! { awk -F '\t' '$2=="daily" || $2=="quarantine" {print $1}' "$dir/scripts/ci/suite-tiers.tsv" > "$tmp/nightly" && sed -n 's/: runs in PR CI.*$//p' "$tmp/coverage" > "$tmp/covered" &&
        awk 'FILENAME==ARGV[1] {nightly[$0]; next} !($0 in nightly)' "$tmp/nightly" "$tmp/covered" > "$tmp/at-github"; }; then
        refuse "tests-github: main's suite tiers or its suite coverage cannot be read"
        return
    fi
    if [ -s "$tmp/left-out" ] && ! left_out_answers; then refuse "tests-github: what counts for the suites GitHub leaves out cannot be read"; return; fi
    if ! absent=$(awk 'FILENAME==ARGV[1] {have[$0]; next} $2=="github" && !($3 in have) {print $3}' "$tmp/at-github" "$tmp/rows"); then
        refuse "tests-github: main's suite tiers or its suite coverage cannot be read"
        return
    fi
    absent=$'\n'$absent$'\n'
    while read -r _ place suite words; do
        case "$place" in
            github)
                case "${suite##*/}" in test-*.sh) ;; *) continue ;; esac
                [[ $absent != *$'\n'"$suite"$'\n'* ]] || refuse "tests-github: GitHub leaves out $suite" ;;
            skip)
                if ! awk -F '\t' -v s="$suite" -v w="$words" '$1==s && index(w, "ruled skip, decision " $2 ", ")==1 {hit=1} END {exit !hit}' "$tmp/ruled"; then
                    why=$(awk -F '\t' -v s="$suite" '$1==s {print $2}' "$tmp/open")
                    refuse "tests-github: $suite has no ruled skip${why:+: $why}"
                fi ;;
            *) grep -Fxq -- "$suite"$'\t'"$place" "$tmp/where" || refuse "tests-github: $suite has no pass from $place at this version in the record of the last check" ;;
        esac
    done < "$tmp/rows"
}
verify() {
    local requested="" record_only=0 cert_head title="" body="" want_t want_b by_github=0 models said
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
    if [[ "$(sed -n '8p' "$cert")" == "step suites github "* ]]; then
        by_github=1
        tests_github_remember "$tmp/routed"
        gh_yes=$(tests_github_refusal "$base" "$mb" "$tip" "$branch") || refuse "tests-github: $gh_yes"
    fi
    if ! awk '
        NR==1 && $0=="v 1" {v=1; next}
        NR==1 && $0=="v 2" {v=2; next}
        NR==1 && $0=="v 3" {v=3; next}
        NR==2 && /^branch [^ ]+$/ {next}
        NR==3 && /^head [0-9a-f]+$/ && length==45 {next}
        NR==4 && /^base [0-9a-f]+$/ && length==45 {next}
        NR==5 && /^inputs [0-9a-f]+ [0-9a-f]+ ([0-9a-f]+|-)$/ && length($2)==64 && length($3)==64 && (length($4)==64 || $4=="-") {next}
        NR==6 && $0=="step range-gates 0" {next}
        NR==7 && /^step documented-commands (0|skip)$/ {docs=$3; next}
        NR==8 && /^step suites 0 [0-9]+$/ {suites=$4; next}
        NR==8 && v==3 && /^step suites github [0-9]+$/ {github=1; suites=$4; next}
        NR==9 && v==1 && /^step coderabbit (0|skip)$/ {next}
        NR==9 && v>=2 && $0=="step coderabbit app" {next}
        NR==10 && v<3 && /^step evidence (0|skip)$/ {next}
        NR==10 && v==3 && /^step evidence (owed|skip)$/ {owed=($3=="owed"); next}
        NR==10 && v==2 && $0=="step evidence ci" {next}
        NR==11 && $0=="step body 0" {next}
        NR==12 && $0=="step review 0" {next}
        NR>12 && v==3 && /^ran (google|boat|here|github|skip|before|owed) [^ ]+( .+)?$/ && !($3 in ran) {
            ran[$3]=$2
            if (($2=="here" || $2=="skip" || $2=="owed") && NF<4) bad=1
            if ($2=="owed" && $3!="evidence" && $3!="model-replay") bad=1
            if ($3=="model-replay" && $2!="owed" && $2!="boat" && $2!="here") bad=1
            if (github && $3=="documented-commands" && $2!="skip") bad=1
            if (github && $3!="shellcheck" && $3!="evidence" && $3!="documented-commands" && $3!="model-replay" && $2!="github" && $2!="boat" && $2!="google" &&
                !($2=="skip" && $0 ~ /^ran skip [^ ]+ ruled skip, decision [0-9]+, [^ ]+$/)) bad=1
            if ($2=="before" && $4 !~ /^[0-9a-f]+$/) bad=1
            next
        }
        {bad=1}
        END {
            if (v==3 && (ran["shellcheck"]!="here" || ran["evidence"]!=(owed ? "owed" : "here") || !("documented-commands" in ran))) bad=1
            if (github && docs!="skip") bad=1
            exit (bad || NR!=(v==3 ? 15+suites+("model-replay" in ran) : 12))
        }
    ' "$cert"; then refuse invalid-format; fi
    if [ "$(sed -n '10p' "$cert")" = "step evidence ci" ] &&
        ! git show "$base:.github/workflows/ci.yml" 2>/dev/null | grep -Eq '^  evidence-verify:[[:space:]]*$'; then
        refuse evidence-ci-unavailable
    fi
    if [ "$(sed -n '1p' "$cert")" = 'v 3' ]; then
        if ! models=$(replay_models); then refuse "model-replay: the model registry of main cannot be read"
        else
            said=$(grep '^ran [^ ]* model-replay ' "$cert")
            case "$said" in
                "") [ -z "$models" ] || refuse "model-replay: the certificate and main's model registry differ on what is owed" ;;
                "ran boat model-replay $models" | "ran here model-replay $models" | "ran owed model-replay $models: the merge waits for the run on Boat") ;;
                *) refuse "model-replay: the certificate and main's model registry differ on what is owed" ;;
            esac
        fi
    fi
    [ "$by_github" = 0 ] || left_out_refused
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
