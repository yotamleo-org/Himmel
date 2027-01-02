#!/usr/bin/env bash
# Usage: pr-check-prepublish.sh small|check --title-file FILE --body-file FILE [--recording FOLDER] | verify --branch BRANCH --tip SHA [--title-file FILE --body-file FILE] | active
# small: what needs no other machine, for scripts/ci/before-reviews.sh. It records nothing.
# Exit: 0 green and recorded for this head, 1 something named above is red, 2 it could not run, 3 active only: the default branch has no such check.
# shellcheck disable=SC2015
set -uo pipefail
die() { echo "prepublish: $*" >&2; exit 2; }
case "${HIMMEL_REPO:-}" in /*) ;; *) die "use an absolute HIMMEL_REPO" ;; esac
anchor=$HIMMEL_REPO/scripts
pick=$anchor/ci/pick-tests.sh
# shellcheck disable=SC1091
. "$anchor/lib/review-default-base.sh" && . "$anchor/lib/git-clean.sh" && . "$anchor/lib/prim.sh" && . "$anchor/lib/sha256-bin.sh" && . "$anchor/lib/portable-timeout.sh" || exit 2
git_env_scrub
export GIT_NO_REPLACE_OBJECTS=1
unset SHELL_LINT_SKIP_SHELLCHECK SHELL_LINT_REUSE_SHELLCHECK SHELLCHECK_OPTS
if ! base=$(cr_default_base_ref); then
    if [ "$*" = active ]; then
        git rev-parse --git-dir > /dev/null || exit 2
        # shellcheck disable=SC1091
        . "$anchor/lib/pr-head-reviewed.sh" || exit 2
        rc=0
        pr_default_has_prepublish . || rc=$?
        if [ "$rc" = 3 ]; then echo inactive; exit 3; fi
    fi
    die "cannot resolve origin default branch"
fi
if [ "$*" = active ]; then
    entry=$(git ls-tree --full-tree "$base" -- scripts/cr/pr-check-prepublish.sh) || die "cannot inspect default tree"
    if [ -z "$entry" ]; then echo inactive; exit 3; fi
    echo active
    exit 0
fi

verb=${1:-} title="" body="" branch="" asked="" opening="" recording=""
[ "$#" = 0 ] || shift
while [ "$#" -gt 0 ]; do
    case "$1" in
        --record-only) opening=1; shift; continue ;;
        --title-file | --body-file | --branch | --tip | --base | --tests | --recording) [ "$#" -ge 2 ] || die "$1 needs a value" ;;
        *) die "unknown argument $1" ;;
    esac
    case "$1" in
        --title-file) title=$2 ;;
        --body-file) body=$2 ;;
        --branch) branch=$2 ;;
        --tip) asked=$2 ;;
        --recording) recording=$(cd "$2" && pwd) || die "no folder $2" ;;
        *) echo "NOTE $1 $2: not needed any more, ignored" ;;
    esac
    shift 2
done
db=${base#refs/remotes/origin/}
common=$(git rev-parse --path-format=absolute --git-common-dir) && tip=$(git rev-parse --verify HEAD) &&
    here=$(git symbolic-ref --quiet --short HEAD) || die "need a named branch"
branch=${branch:-$here}
[ "$branch" = "$here" ] || die "$branch is not checked out here"
cert=$common/cr-prepublish/$branch
at=${cert%/*}
while [ "$at" != "$common" ]; do
    [ ! -L "$at" ] || die "unsafe record directory"
    at=${at%/*}
done
[ ! -L "$cert" ] && [ ! -d "$cert" ] || die "unsafe record"

verify() {
    local form="" of="" head="" t="" b="" ran=""
    [ "$asked" = "$tip" ] || die "the tip must be HEAD"
    if [ -f "$cert" ]; then
        { IFS= read -r form; read -r _ of; read -r _ head; read -r _ t b; read -r _ ran _; } < "$cert"
    fi
    if [ "$form" != "short 3" ] || [ "$of" != "$branch" ] || [ "$head" != "$tip" ]; then
        echo "FAIL upload: the check has not passed for this version -> run pr-check-prepublish.sh check --title-file FILE --body-file FILE"
        exit 1
    fi
    if [ "$opening:$ran" = 1:branch ]; then
        echo "FAIL upload: this check allowed the branch alone, its tests have not run -> run the check again now that the branch is pushed"
        exit 1
    fi
    [ -n "$title$body" ] || exit 0
    [ -n "$t" ] && [ -n "$b" ] && [ "$(sha256_hex "$title")" = "$t" ] && [ "$(sha256_hex "$body")" = "$b" ] && exit 0
    echo "FAIL upload: the title or the text changed after its check -> run the check again"
    exit 1
}
if [ "$verb" = verify ]; then verify; fi
[ "$verb" = check ] || [ "$verb" = small ] || die "expected active, small, check or verify"

failed=0 tests_at=none tested=0 linted=0 lint_why="" lint_secs="" small_red=0 cause="" tests_red=0 before_tests=0 recorded=0 machine_pid="" tail_pid="" push_first="" github_why="" spent="" first=""
broke() { printf 'FAIL %s: %s\n' "$1" "$2"; failed=1; first=${first:-"$1: $2"}; }
fail() {
    broke "$1" "$2"
    if [ "$1" = tests ]; then tests_red=1; return; fi
    small_red=1
    case "$cause $1" in
        *" secret-scan" | *" leak-scan" | secret\ *) cause=secret ;;
        *" lint" | lint\ *) cause=lint ;;
        *) cause=text ;;
    esac
}
pass() { printf 'PASS %s\n' "$1"; }
tmp=$(tmpdir) && mkfifo "$tmp/tick" || die "no scratch directory"
rest() { read -r -t "${1:-1}" <> "$tmp/tick" || :; }
# shellcheck disable=SC2329
cleanup() {
    if [ -n "$machine_pid" ]; then kill "$machine_pid" 2> /dev/null; fi
    if [ -n "$tail_pid" ]; then kill "$tail_pid" 2> /dev/null; fi
    if [ -f "$tmp/away/copy" ]; then bash "$anchor/cr/shellcheck-away.sh" close "$tmp/away"; fi
    rm -rf "$tmp"
}
trap cleanup EXIT
trap 'record_answers; exit 130' INT
trap 'record_answers; exit 143' TERM

texts() {
    export TICKET_ID_REQUIRED=1 JIRA_PROJECT_KEY=HIMMEL
    if bash "$anchor/ci/check-pr-body-local.sh" "$tmp/title" "$tmp/body" > "$tmp/said" 2>&1; then pass text
    else fail text "missing or wrong in the pull request:"; sed 's/^/  - /' "$tmp/said"; fi
    if { cat "$tmp/body"; git log --format=%B "$mb..$tip"; } | grep -iE '^Co-Authored-By: *[^ ]' > /dev/null; then pass model-line
    else fail model-line "no commit and no text has a Co-Authored-By: line with the model"; fi
    if bash "$anchor/ci/check-commit-range.sh" "$mb" > "$tmp/said" 2>&1; then pass commits
    else fail commits "a commit message is not type(scope): [TICKET] text:"; sed 's/^/  /' "$tmp/said"; fi
}
test_reasons() {
    local rc=0
    python3 "$anchor/quality/testproof.py" lines --refuse --base "$mb" --head "$tip" > "$tmp/said" 2>&1 || rc=$?
    case "$rc" in
        0) pass test-reasons ;;
        1) fail test-reasons "a new unit test or a weaker test has no reason:"
            sed '/^$/,$d; s/^/  /' "$tmp/said" ;;
        *) broke test-reasons "it did not run: $(tail -n 1 "$tmp/said")" ;;
    esac
}
on_main() { git cat-file -e "$newest:$1" 2> /dev/null; }
before_after() {
    local said rc=0
    on_main scripts/ci/check-before-after.mjs && on_main .github/workflows/before-after.yml || return 0
    git show "$newest:scripts/ci/check-before-after.mjs" > "$tmp/before-after.mjs" && git show "$newest:.github/workflows/before-after.yml" > "$tmp/before-after.yml" &&
        git diff --name-only --no-renames "$mb" "$tip" > "$tmp/touched" || die "cannot read the change"
    said=$(node "$tmp/before-after.mjs" "$tmp/before-after.yml" "$tmp/touched" "$tmp/body" "$tip" "$recording" 2>&1) || rc=$?
    case "$rc" in
        0) pass before-after ;;
        1) fail before-after "$said" ;;
        *) broke before-after "$said" ;;
    esac
}
scan_range() {
    local scan=$tmp/scan main=$tmp/main texts=prepublish-texts-$tip found=0 f p out
    local -a drop=()
    mkdir -p "$scan/$texts" "$main" || die "no scratch directory"
    out=$(git rev-list --min-parents=3 "$mb..$tip") || { broke secret-scan "the commits of the range cannot be read -> check the range"; return; }
    if [ -n "$out" ]; then
        fail secret-scan "the branch has a merge with more than two parents: ${out%%$'\n'*} -> make it again as merges of two branches each"
        return
    fi
    if ! { git archive "$base" scripts/guardrails scripts/lib scripts/handover/chief-kit/bucket-gitleaks.sh .gitleaks.toml .leak-classes-ignore > "$tmp/main.tar" &&
        tar -xf "$tmp/main.tar" -C "$main" && git init -q "$scan"; }; then
        broke secret-scan "the scan cannot be set up -> check that main holds the two scanners"
        return
    fi
    while IFS= read -r -d '' f; do
        out=$(git ls-tree "$tip" -- ":(literal)$f") || { broke secret-scan "cannot read $f -> check the range"; return; }
        case "$out" in 160000*) continue ;; esac
        if ! { mkdir -p "$(dirname "$scan/$f")" && git cat-file blob "$tip:$f" > "$scan/$f"; }; then broke secret-scan "cannot copy $f -> check the range"; return; fi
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
        broke secret-scan "the texts of the range cannot be collected -> check the range"
        return
    fi
    (cd "$scan" && GOMAXPROCS=2 gitleaks detect --no-git --no-banner --redact --config "$main/.gitleaks.toml" --source . > /dev/null 2>&1) || found=1
    while [ "$found" = 1 ] && IFS= read -r -d '' f; do
        out=$(cd "$scan" && bash "$main/scripts/handover/chief-kit/bucket-gitleaks.sh" --config "$main/.gitleaks.toml" "$f") ||
            { fail secret-scan "$f: $out -> remove it from every commit of the branch"; return; }
    done < "$tmp/scanned"
    if [ "$found" = 1 ]; then fail secret-scan "the scan of all files together found something, or did not run -> gitleaks detect --no-git --redact shows it"; return; fi
    pass secret-scan
    if (cd "$scan" && xargs -0 bash "$main/scripts/guardrails/leak-classes.sh" --files < "$tmp/scanned"); then
        pass leak-scan
    else
        fail leak-scan "a finding, or the scan did not run -> remove it from the files and texts of the branch"
    fi
}

choose_tests() {
    git diff --name-only --no-renames "$mb" "$tip" > "$tmp/changed" &&
        env -u PICK_TABLE PICK_BASE="$mb" PICK_TREE="$tip" bash "$pick" < "$tmp/changed" > "$tmp/picked" 2> "$tmp/untested" &&
        git ls-tree -r --full-tree --name-only "$tip" > "$tmp/tree" &&
        git show "$tip:scripts/ci/suite-durations.tsv" > "$tmp/durations" || return 1
    awk -F '\t' -v jobs="$tmp/jobs" -v rest="$tmp/rest" -v long_when_rented=scripts/vm/boat/test-boat-run.sh '
        function stem(p) { sub(/.*\//, "", p); sub(/\.(test|spec)\..*/, "", p); sub(/\.[^.]*$/, "", p); return p }
        function job(name) { if (!done[name]++) print (name ~ /\.sh$/ ? "shell" : "js") "\t" name > jobs }
        FILENAME == ARGV[1] { named[stem($0)]; changed[$0]; next }
        FILENAME == ARGV[2] { if (($2 > 60 || $1 == long_when_rented) && !($1 in changed)) long[$1]; next }
        FILENAME == ARGV[3] {
            if ($1 in long) print $1 " (long)" > rest
            else if ($1 ~ /^package:/) package[substr($1, 9) "/"]
            else if ($1 ~ /\.(sh|mjs|js|ts|tsx)$/) job($1)
            else print $1 > rest
            next
        }
        /\.(test|spec)\.(mjs|js|ts|tsx)$/ && !/(^|\/)fixtures\// {
            for (p in package) if (index($0, p) == 1)
                for (name in named) if (name != "" && index("-" stem($0) "-", "-" name "-")) { job($0); hit[p] }
        }
        END { for (p in package) if (!(p in hit)) print "package:" substr(p, 1, length(p) - 1) > rest }
    ' "$tmp/changed" "$tmp/durations" "$tmp/picked" "$tmp/tree" &&
        awk -F '\t' 'FILENAME == ARGV[1] { changed[$0]; next } FILENAME == ARGV[2] { secs[$1] = $2; next }
            { printf "%d\t%s\n", ($2 in changed) ? -1 : secs[$2], $0 }' "$tmp/changed" "$tmp/durations" "$tmp/jobs" |
        LC_ALL=C sort -s -n -k1,1 | cut -f2- > "$tmp/ordered" && cp "$tmp/ordered" "$tmp/jobs"
}
left_to_github() {
    printf 'NOTE tests: %s; GitHub runs them on the pull request or at night\n' "$1"
    github_why="$github_why${github_why:+; }${2:-$1}"
}
lint_open() { lint_why="$lint_why${lint_why:+; }$1"; }
failed_lints() {
    awk '/^PASS /{show=0} /^FAIL /{show=1} /^OFFBOX-/{show=0} show' "$1" | head -n 200 | sed "s#$tmp/merged/##g; s/^/    /"
}
show_lint() {
    linted=1
    fail lint "GitHub will refuse these lines:"
    failed_lints "$1"
}
join_main() {
    local tree joined
    tree=$(git merge-tree --write-tree "$newest" "$tip" 2>&1) || { broke lint "the change cannot be merged with $db at ${newest:0:12} -> git merge origin/$db"; return 1; }
    joined=$(git -c user.name=himmel -c user.email=himmel@localhost commit-tree "$tree" -p "$newest" -p "$tip" -m joined) &&
        git clone -q --shared --no-checkout . "$tmp/merged" && git -C "$tmp/merged" checkout -q --detach "$joined" && return
    broke lint "the change joined with $db cannot be checked out"
    return 1
}
lint_runs() { (cd "$tmp/merged" && bash "$tmp/lint-changed.sh" "$tmp/lint" HEAD^1 HEAD^1 "$@") < /dev/null > "$tmp/linted" 2>&1; }
light_lints() {
    local rc=3 address
    join_main || return
    git show "$newest:scripts/ci/lint-changed.sh" > "$tmp/lint-changed.sh" || { broke lint "main has no scripts/ci/lint-changed.sh"; return; }
    address=$(git remote get-url origin)
    if [ "$failed" = 0 ]; then
        rc=0
        (cd "$tmp/merged" && bash "$anchor/cr/pr-check-lint-away.sh" "$address") < /dev/null > "$tmp/linted" 2> "$tmp/there.said" || rc=$?
    fi
    case "$rc" in
        0) return ;;
        1) ;;
        *)
            [ "$rc" = 3 ] || echo "NOTE lint: $(tail -n 1 "$tmp/there.said"); they run here"
            if SHELL_LINT_SKIP_SHELLCHECK=1 lint_runs; then return; fi ;;
    esac
    if grep -qE '^FAIL [a-z0-9-]+ \(exit 1\):$' "$tmp/linted"; then show_lint "$tmp/linted"
    elif grep -q '^FAIL ' "$tmp/linted"; then broke lint "a lint could not run:"; failed_lints "$tmp/linted"
    else broke lint "it did not run: $(tail -n 1 "$tmp/linted")"; fi
}
shellcheck_with() {
    if PATH="$1:$PATH" lint_runs shell-lint; then linted=1; pass lint
    elif grep -qxF 'FAIL shell-lint (exit 1):' "$tmp/linted"; then show_lint "$tmp/linted"
    else lint_open "ShellCheck broke off ($2): $(tail -n 1 "$tmp/linted" | cut -c1-200)"; fi
}
shellcheck_here() {
    local bin
    if bin=$(bash "$anchor/cr/pinned-shellcheck.sh" "$tmp/merged/.github/ci-image/requirements-shellcheck.txt" 2> "$tmp/pinned.said"); then shellcheck_with "$bin" here
    else lint_open "$(tail -n 1 "$tmp/pinned.said")"; fi
}
shellcheck_away() {
    local rc=0 host worktree=""
    [ "$(bash "$anchor/cr/pr-check-offbox.sh" left-out)" != boat ] || worktree=$PWD
    host=$(cd "$tmp/merged" && bash "$anchor/cr/shellcheck-away.sh" open "$tmp/away" "$worktree" 2> "$tmp/away.said") || rc=$?
    case "$rc" in
        0) echo "NOTE lint: ShellCheck runs on $host now"
            : > "$tmp/away/waits"
            tail -f "$tmp/away/waits" > >(while IFS= read -r one; do echo "NOTE lint: $one"; done) 2> /dev/null &
            tail_pid=$!
            SHELL_LINT_JOBS=$(cat "$tmp/away/places") shellcheck_with "$tmp/away" "on $host"
            kill "$tail_pid" 2> /dev/null; tail_pid=""
            [ ! -s "$tmp/away/left" ] || echo "NOTE lint: ShellCheck read the files of this change; the files that load them are read on GitHub"
            bash "$anchor/cr/shellcheck-away.sh" close "$tmp/away" ;;
        3) shellcheck_here ;;
        *) lint_open "$(tail -n 1 "$tmp/away.said")" ;;
    esac
}
judge_lint() {
    local log=$tmp/out/logs/changed-lines.log
    case "$1:$2" in
        pass:*) linted=1; pass lint ;;
        red:125) lint_open "${3:-no result there}" ;;
        red:*)
            if grep -qE '^FAIL [a-z0-9-]+ \(exit 1\):$' "$log"; then
                show_lint "$log"
                return
            fi
            case "$1:$2" in
                red:1) lint_open "it broke off there ($(grep -m 1 '^FAIL ' "$log" | cut -c1-200))" ;;
                red:2) lint_open "$(grep . "$log" | tail -n 1 | cut -c1-200)" ;;
                red:124 | red:137) lint_open "it did not end within a minute there" ;;
                *) lint_open "it ended with $2 there" ;;
            esac ;;
        *) lint_open "${3:-no result there}" ;;
    esac
}
show_red() {
    local log=${1//\//_}.log
    if [ -f "$tmp/out/logs/$log" ]; then cat "$tmp/out/logs/$log"
    else awk -v s="$1" 'FNR == 1 { show = 0 } /^(\[|== )/ { show = $1 == "[FAIL]" && $2 == s } /^    \| [^ ]+ \(.*log\)$/ { show = $2 == s } show' "$tmp/out"/logs/*.log; fi |
        awk '{ line[NR] = $0 } END { for (i = 1; i <= NR; i++) if (i > NR - 40 || (line[i] ~ /(^|[| ])(FAIL|not ok)([: ]|$)/ && ++shown <= 10)) print "    " line[i] }'
}
no_git_copy() {
    grep -qF -- "/$1 asks for a writable git copy (suite-sandbox: git-overlay), but bubblewrap cannot mount a writable git copy" "$tmp/out"/logs/*.log
}
github_runs() {
    [ -s "$tmp/github" ] || SUITE_TIER_MODE=impacted SUITE_CHANGED_SINCE="$mb" SUITE_IMPACTED_FROM_BASE="$mb" \
        bash scripts/ci/run-shell-tests.sh --list . < /dev/null > "$tmp/github" 2> /dev/null || : > "$tmp/github"
    grep -qxF -- "[RUN ] $1" "$tmp/github"
}
end_machine() {
    local n=0
    kill "$machine_pid" 2> /dev/null
    while kill -0 "$machine_pid" 2> /dev/null && [ "$n" -lt 10 ]; do rest; n=$((n + 1)); done
    kill -KILL "$machine_pid" 2> /dev/null
    wait "$machine_pid" 2> /dev/null
    machine_pid=""
}
tests_wait() { broke tests "NOT RUN, and the upload waits for them: $1"; }
no_machine() {
    local said kind=""
    said=$(sed -n 's/^OFFBOX none: //p' "$tmp/machine" | tail -n 1)
    said=$(printf '%s\n' "${said:-$(tail -n 1 "$tmp/machine")}" | cut -c1-700)
    case "$1:$said" in
        *"himmel copy in use"* | *"start refused: "*) kind=refuse ;;
        late:*) kind=refuse said="the rented machine gave no answer within ten minutes" ;;
        *"ask again after the push"* | *"unpublished commits off "* | *"(rule: guard)"*) [ -n "$(git for-each-ref --contains "$tip" refs/remotes/origin)" ] || kind=push ;;
    esac
    [ -n "$kind" ] || case "$1:$said" in
        *"ended with exit"* | *"start unclear"* | *"copy failed"*) kind=refuse ;;
        *wallet-empty* | *starts-used-up* | *included-starts-used* | *included-hours* | *next-start-paid* | *local-day-budget* | *-window-day* | *" hours left, and "*) kind=github spent=1 ;;
        76:* | *"only busy"* | *active-cap* | *pool-full* | *-window-*) return 1 ;;
        3:* | *"holds the fenced path"* | *"(rule: "* | *"this change may not go to Boat)"* | *"internal changes off "*) kind=github ;;
        *"ticket can't be told"*) kind=refuse said="$said -> name its ticket in the branch" ;;
        *) kind=refuse ;;
    esac
    [ "$linted" = 1 ] || lint_open "no result from a rented machine ($said)"
    [ "$tests_at" = github ] || return 0
    case "$kind" in
        refuse)
            case "$said" in *" -> "*) said="$said, and" ;; *) said="$said ->" ;; esac
            tests_wait "$said run this check again" ;;
        *) left_to_github "no result from a rented machine ($said)" "$said"; [ "$kind" = github ] || push_first=1 ;;
    esac
}
ask_machine() {
    local waited=0 rc=0
    bash "$anchor/cr/pr-check-offbox.sh" run --mode all --order boat --base "$mb" --head "$tip" --main "$newest" --jobs-file "$tmp/jobs" --at-github "$tmp/at-github" --jobs 8 --js-jobs 4 \
        --boat-secs 520 --out "$tmp/out" < /dev/null > "$tmp/machine" 2>&1 &
    machine_pid=$!
    while kill -0 "$machine_pid" 2> /dev/null; do
        if [ "$waited" -ge 600 ]; then
            end_machine
            answer=late
            return
        fi
        rest
        waited=$((waited + 1))
    done
    wait "$machine_pid" || rc=$?
    machine_pid=""
    answer=$rc
}
no_result() { printf '%s\n' "$1" >> "$tmp/open" && printf '%s\n' "$2" >> "$tmp/open-why"; }
run_tests() {
    local name verdict code why="" answer="" asked=""
    : > "$tmp/jobs" && : > "$tmp/rest" && : > "$tmp/open" && : > "$tmp/lost" && : > "$tmp/nocopy" && choose_tests || { tests_at=github; broke tests "the tests of this change cannot be chosen"; return; }
    [ ! -s "$tmp/untested" ] || printf 'NOTE tests: %s changed files have no test of their own\n' "$(awk 'END { print NR }' "$tmp/untested")"
    [ ! -s "$tmp/rest" ] || left_to_github "not on a rented machine: $(paste -sd ' ' "$tmp/rest")" "$(awk 'END { print NR }' "$tmp/rest") too long or not made for a rented machine"
    if [ -s "$tmp/jobs" ]; then
        tests_at=github
        printf 'NOTE tests: this change starts %s\n' "$(cut -f2 "$tmp/jobs" | paste -sd ' ' -)"
    else pass "tests (none for a rented machine)"
    fi
    sed -n 's/^\([^ ]*[.]sh\) (long)$/\1/p' "$tmp/rest" > "$tmp/at-github" || { broke tests "cannot list what is left to GitHub"; return; }
    if [ "$linted" = 0 ]; then printf 'lint\tchanged-lines\n' >> "$tmp/jobs" || { broke lint "cannot ask for it"; return; }; fi
    [ -s "$tmp/jobs" ] || return 0
    while ask_machine && [ "$answer" != 0 ]; do
        if [ "$answer" = 2 ]; then broke tests "the program that asks for a machine did not run: $(tail -n 1 "$tmp/machine")"; return; fi
        if no_machine "$answer"; then return; fi
        [ -n "$asked" ] || echo "NOTE tests: every rented machine is busy, this check waits for one and asks again every minute"
        asked=1
        rm -rf "$tmp/out"
        rest 60
    done
    [ "$tests_at" != github ] || tests_at=machine
    while IFS=$'\t' read -r name verdict code _ why; do
        if [ "$name" = changed-lines ]; then judge_lint "$verdict" "$code" "$why"; continue; fi
        case "$verdict:$code" in
            pass:*) tested=$((tested + 1)) ;;
            red:125)
                case "$why" in
                    "it was skipped there"*) no_result "$name" "skipped there" ;;
                    "no log" | "not readable" | twice | "another head" | "the runner ended"* | "the log "* | "the skip list"* | "the list of finished"* | "no line of the log"*)
                        printf '%s\n' "$name" >> "$tmp/lost" ;;
                    *) fail tests "$name is red (${why:-exit 125}):"; show_red "$name" ;;
                esac ;;
            red:*)
                if [ "$code" != 124 ] && no_git_copy "$name" && github_runs "$name"; then printf '%s\n' "$name" >> "$tmp/nocopy"; no_result "$name" "without a writable git copy there"
                else fail tests "$name is red (exit $code${why:+, $why}):"; show_red "$name"; fi ;;
            skip:*) no_result "$name" "skipped there" ;;
            *) no_result "$name" "${why:-without a result there}" ;;
        esac
    done < "$tmp/out/verdicts"
    [ ! -s "$tmp/nocopy" ] || printf 'NOTE tests: NOT RUN, the rented machine cannot give a writable git copy: %s\n' "$(paste -sd ' ' "$tmp/nocopy")"
    [ ! -s "$tmp/open" ] || left_to_github "no result there for $(paste -sd ' ' "$tmp/open")" "$(sort "$tmp/open-why" | uniq -c | awk '{ n = $1; $1 = ""; printf "%s%s%s", (NR > 1 ? ", " : ""), n, $0 }')"
    [ ! -s "$tmp/lost" ] || tests_wait "the run broke off for $(paste -sd ' ' "$tmp/lost") -> run this check again"
    [ "$failed" != 0 ] || [ "$tested" = 0 ] || pass "tests ($tested green on a rented machine)"
}

record_answers() {
    local small=yes proof=yes
    [ "$recorded" = 0 ] || return 0
    recorded=1
    if [ "$linted" = 0 ]; then small=none; fi
    if [ "$small_red" = 1 ]; then small=no; fi
    if [ "$tested" = 0 ] || [ -s "$tmp/open" ] || [ -s "$tmp/lost" ]; then proof=none; fi
    if [ "$tests_red" = 1 ]; then proof=no; fi
    set -- "small:$small:${lint_secs:-$SECONDS}${cause:+:$cause}"
    if [ "$tests_at" != none ]; then set -- "$@" "proof:$proof:$((SECONDS - before_tests))"; fi
    timeout 20 node --no-warnings "$anchor/state/gates.mjs" "$branch" "$tip" "$(git remote get-url origin)" "$@" > /dev/null 2>&1
}

if [ ! -f "$title" ] || [ ! -f "$body" ]; then die "supply --title-file and --body-file"; fi
[ "$branch" != "$db" ] || die "need a feature branch"
[ -z "$(git status --porcelain)" ] || die "commit or remove these first: $(git status --porcelain | head -n 5 | paste -sd ' ' -)"
cp -- "$title" "$tmp/title" && cp -- "$body" "$tmp/body" || die "cannot read the title or the text"
title_sum=$(sha256_hex "$tmp/title") && body_sum=$(sha256_hex "$tmp/body") && [ -n "$title_sum" ] && [ -n "$body_sum" ] || die "cannot hash the title and the text"
cd "$(git rev-parse --show-toplevel)" || exit 2
for try in 1 2 3; do
    if timeout 30 git fetch -q origin "+refs/heads/$db:refs/remotes/origin/$db"; then break; fi
    [ "$try" != 3 ] || die "cannot fetch $db"
    sleep "$try"
done
newest=$(git rev-parse --verify "$base^{commit}") && mb=$(git merge-base "$newest" "$tip") || die "no merge base"
git diff -z --name-only --no-renames --diff-filter=d "$mb" "$tip" > "$tmp/heads" || die "cannot read the change"
[ "$verb" = small ] || rm -f "$cert" || die "cannot take back the old record"
texts
test_reasons
before_after
scan_range
light_lints
if [ "$verb" = small ]; then
    recorded=1
    if [ "$failed" = 0 ]; then echo "SMALL CHECKS GREEN: $branch at ${tip:0:12} in ${SECONDS}s. Next: the proof and the reviews of this version"
    else echo "RED $branch at ${tip:0:12} in ${SECONDS}s"; fi
    exit "$failed"
fi
[ "$failed" != 0 ] || shellcheck_away
before_tests=$SECONDS
[ "$linted" = 0 ] || lint_secs=$SECONDS
[ "$failed" != 0 ] || run_tests
[ "$failed$linted" != 00 ] || broke lint "ShellCheck has NOT RUN, and the upload waits for it: $lint_why -> run this check again when one of them answers"
if [ "$failed$github_why" = 0 ] && { [ "$tests_at" = github ] || [ -s "$tmp/open" ] || [ -s "$tmp/rest" ]; }; then
    tests_wait "the check knows no reason for it -> run this check again"
fi
record_answers
if [ "$failed" = 0 ]; then
    [ -z "$push_first" ] || tests_at=branch
    [ "$(git rev-parse HEAD)" = "$tip" ] || die "the branch moved during the check"
    mkdir -p "${cert%/*}" && printf '%s\n' 'short 3' "branch $branch" "head $tip" "inputs $title_sum $body_sum" "tests $tests_at $tested" |
        atomic_write "$cert" || die "cannot save the record"
    word=GREEN
    if [ -n "$github_why" ]; then
        word="UPLOAD ALLOWED, TESTS NOT RUN:"
        [ "$tested" = 0 ] || word="UPLOAD ALLOWED, SOME TESTS NOT RUN:"
    fi
    [ -z "$push_first" ] || word="UPLOAD ALLOWED FOR THE BRANCH ALONE, TESTS NOT RUN: push it, open no pull request, and run this check again, then a rented machine takes the tests:"
    echo "$word $branch at ${tip:0:12} in ${SECONDS}s${github_why:+; GitHub runs these tests: $github_why}${spent:+ -> say so in the pull request in one line, and ask reader and judge when the tests on GitHub are green}"
else
    echo "RED $branch at ${tip:0:12} in ${SECONDS}s; $first"
fi
exit "$failed"
