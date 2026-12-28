#!/usr/bin/env bash

tests_github_refusal() {
    local base=$1 mb=$2 tip=$3 branch=${4:-} pr=${5:-} dir rc=0
    dir=$(tmpdir) || { echo "no scratch directory"; return 1; }
    tests_github_match "$base" "$mb" "$tip" "$dir" "$branch" "$pr" || rc=$?
    rm -rf "$dir"
    return "$rc"
}

tests_github_match() {
    local base=$1 mb=$2 tip=$3 dir=$4 branch=${5:-} pr=${6:-} list rc hit yes=""
    git diff -z --name-only --no-renames "$mb" "$tip" > "$dir/changed" || { echo "the changed files cannot be listed"; return 1; }
    for list in ci-trust-paths.txt ci-trust-paths-core.txt core-paths.txt; do
        git show "$base:scripts/ci/$list" > "$dir/raw" || { echo "$list of main is unreadable"; return 1; }
        grep -v -e '^[[:space:]]*#' -e '^[[:space:]]*$' "$dir/raw" > "$dir/ere" || { echo "$list of main is empty"; return 1; }
        rc=0
        grep --null-data -E -f "$dir/ere" "$dir/changed" > "$dir/hit" || rc=$?
        case "$rc" in
            0)
                [ -z "$yes" ] || continue
                hit="$(tr '\0' '\n' < "$dir/hit" | head -n 1) is on main's $list"
                [ -n "$branch" ] || { echo "$hit"; return 1; }
                yes=$(tests_github_yes "$branch" "$tip" "$pr") || { echo "$hit; $yes"; return 1; } ;;
            1) ;;
            *) echo "a line of main's $list is rejected by grep"; return 1 ;;
        esac
    done
    tests_github_replayed "$base" "$mb" "$tip" > "$dir/replayed" || { echo "scripts/qa/model-registry.json of main is unreadable"; return 1; }
    [ -z "$yes" ] || echo "$yes"
}

tests_github_replayed() {
    local base=$1 mb=$2 tip=$3 changed registry
    changed=$(git diff --name-only --no-renames "$mb" "$tip") && registry=$(git show "$base:scripts/qa/model-registry.json") || return 1
    { jq -Rs 'split("\n")' <<< "$changed" && printf '%s\n' "$registry"; } | jq -rs '
        .[0] as $changed | .[1].models | if length > 0 then .[] else error("no models") end
        | any(.synced.blobs[].path; IN($changed[])) as $source
        | select($source or any(.sha256[]?.path; startswith("scripts/") and IN($changed[])))
        | (if $source then "source" else "file" end) as $kind
        | .id as $id | [.replay[]? | (if .cwd then .cwd + "/" else "" end) as $dir | .cmd[] | select(test("\\.(sh|mjs|ts)$")) | $dir + .]
        | if . == [] then ["-"] else . end | .[] | "\($id)\t\(.)\t\($kind)"'
}

tests_github_replay_gaps() {
    local file=$1 key=$2 mb=$3 head=$4 models=$5
    if [ ! -f "$file" ] || [ -L "$file" ]; then printf '%s\tmissing\tno result is kept for this version\n' "$models"; return 0; fi
    jq -es 'length == 1 and (.[0] | .v == 1 and (.models | type) == "array" and all(.models[]; type == "object"))' "$file" > /dev/null 2>&1 &&
        jq -r --arg k "$key" --arg b "$mb" --arg h "$head" --arg models "$models" '
            def ran: .started == true and (.verdict | IN("PREEXISTING", "CLEAR-BOUNDED", "MODEL-ONLY", "INCONCLUSIVE")) and (.infra | IN("java-absent", "jar-absent", "jar-mismatch", "tlc-error", "tlc-incomplete", "model-absent", "model-mismatch") | not);
            def said: tostring | gsub("[[:cntrl:]]"; " ") | .[0:200];
            if .head != $h then "\($models)\tmissing\tthe kept result is for another version"
            elif .base != $b then "\($models)\tmissing\tthe kept result is for another merge base"
            elif .key != $k then "\($models)\tmissing\tthe kept result is for another model registry"
            else .models as $got | ($models | split(",")[]) as $id
                | [$got[] | select(.id == $id)] as $a
                | if $a == [] then "\($id)\tmissing\tthe kept result has no answer for it"
                  elif any($a[]; .verdict == "CONFIRMED") then "\($id)\tconfirmed\t\([$a[] | select(.verdict == "CONFIRMED") | .reason][0] | said)"
                  elif all($a[]; ran) then empty
                  else [$a[] | select(ran | not)][0] as $n
                      | "\($id)\tmissing\tit did not run: \($n.infra // (if $n.started == true then "the answer has no known verdict" else "TLC was not started" end))\(if $n.file then " " + ($n.file | said) else "" end), \($n.reason // "" | said)"
                  end
            end' "$file" 2> /dev/null || printf '%s\tmissing\tthe kept result cannot be read\n' "$models"
}

tests_github_rulings() {
    printf '%s\t2595\n' scripts/test-himmel-update-hermes.sh scripts/handover/test-hop.sh scripts/luna/test-pipeline-cadence.sh \
        scripts/hooks/test-block-write-into-main-checkout-forms.sh scripts/test-install-symmetry-vm.sh scripts/test-luna-upgrade-vm.sh packaging/aur/test-pkgbuild.sh
    printf '%s\t2745\n' scripts/handover/test-arm-resume.sh
}

tests_github_daily_all='^\.github/|^scripts/ci/((suite-tiers|daily-tested)\.tsv|timing-daily\.sh|run-shell-tests\.sh)$'

tests_github_daily_touched() {
    local base=$1 mb=$2 tip=$3 dir=$4 suite=$5 ere
    git diff --name-only --no-renames "$mb" "$tip" > "$dir/daily-named" || return 1
    ! grep -xF -m 1 -e "$suite" "$dir/daily-named" || return 0
    ere=$(git show "$base:scripts/ci/daily-tested.tsv" 2> /dev/null | awk -F '\t' -v s="$suite" '$1==s {print $2; exit}')
    grep -E -m 1 -e "$tests_github_daily_all" ${ere:+-e "$ere"} "$dir/daily-named"
}

tests_github_daily() {
    local base=$1 mb=$2 tip=$3 dir=$4 suite ere rc
    git show "$base:scripts/ci/suite-tiers.tsv" > "$dir/tiers" || return 1
    git show "$base:scripts/ci/daily-tested.tsv" > "$dir/tested" 2> /dev/null || return 0
    git diff -z --name-only --no-renames "$mb" "$tip" > "$dir/daily-changed" || return 1
    rc=0
    grep -zqE -e "$tests_github_daily_all" "$dir/daily-changed" || rc=$?
    case "$rc" in 1) ;; 0) return 0 ;; *) return 1 ;; esac
    awk -F '\t' '$2 == "daily" {print $1}' "$dir/tiers" > "$dir/daily-tier" || return 1
    awk -F '\t' 'FILENAME==ARGV[1] {daily[$0]; next} $1 in daily && $2 != "" {print $1 "\t" $2}' "$dir/daily-tier" "$dir/tested" > "$dir/daily-rows" || return 1
    while IFS=$'\t' read -r suite ere; do
        rc=0
        grep -zqxF -e "$suite" "$dir/daily-changed" || rc=$?
        [ "$rc" = 1 ] || continue
        rc=0
        grep -zqE -e "$ere" "$dir/daily-changed" || rc=$?
        [ "$rc" != 1 ] || printf '%s\n' "$suite"
    done < "$dir/daily-rows"
}

tests_github_skips() {
    local base=$1 mb=$2 tip=$3 branch=$4 asked=$5 red=$6 dir=$7 lines entry
    : > "$dir/ruled" && git show "$base:scripts/ci/suite-reasons.tsv" > "$dir/reasons" && git diff -z --name-only --no-renames "$mb" "$tip" > "$dir/paths" &&
        tr '\0' '\n' < "$dir/paths" > "$dir/touched" && tests_github_rulings > "$dir/rulings" || return 1
    awk -F '\t' -v OFS='\t' '
        FILENAME==ARGV[1] {if ($1=="skip" && $3 !~ /^skipped off-Linux only/) skipped[$2]; next}
        FILENAME==ARGV[2] {number[$1]=$2; next}
        FILENAME==ARGV[3] {touched[$0]; next}
        FILENAME==ARGV[4] {red[$0]; next}
        {
            why=""
            if (!($0 in skipped)) why="it is not on main\047s skip list"
            else if (!($0 in number)) why="no decision rules its skip"
            else if ($0 in touched) why="the change touches " $0
            else if ("scripts/ci/suite-reasons.tsv" in touched) why="the change touches scripts/ci/suite-reasons.tsv"
            else if ("scripts/ci/run-shell-tests.sh" in touched) why="the change touches scripts/ci/run-shell-tests.sh"
            else if ($0 in red) why="it failed at this version"
            print $0, number[$0], why
        }' "$dir/reasons" "$dir/rulings" "$dir/touched" "$red" "$asked" > "$dir/asked" || return 1
    awk -F '\t' -v OFS='\t' '$3!="" {print $1, $3}' "$dir/asked" > "$dir/open" && lines=$(awk -F '\t' '$3=="" {print "suite-skip: " $1}' "$dir/asked") || return 1
    [ -n "$lines" ] || return 0
    if entry=$(tests_github_yes "$branch" "$tip" "" "$lines"); then
        awk -F '\t' -v OFS='\t' -v entry="$entry" '$3=="" {print $1, $2, entry}' "$dir/asked" > "$dir/ruled"
    else
        why=$entry awk -F '\t' -v OFS='\t' '$3=="" {print $1, ENVIRON["why"]}' "$dir/asked" >> "$dir/open"
    fi
}

tests_github_lacks() {
    local line
    while IFS= read -r line; do
        [ -z "$line" ] || grep -Fxq -- "$line" <<< "$1" || { echo "$line"; return 0; }
    done <<< "$2"
    return 1
}

tests_github_yes() (
    branch=$1 head=$2 pr=${3:-} lines=${4:-} why="no judge's signed GO names this version"
    LC_ALL=C
    no() { echo "$1"; exit 1; }
    here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd) || no "the merge gate's rules cannot be found"
    anchor=$(cd "$here/../.." && pwd) || no "the merge gate's rules cannot be found"
    # shellcheck disable=SC1091
    if ! { . "$here/handover-path.sh" && . "$here/git-clean.sh" && . "$here/gh-read.sh" && . "$here/go-gate.sh"; }; then no "the merge gate's rules cannot be loaded"; fi
    if ! { root=$(go_resolve_root "$anchor") && scope=$(go_verdict_scope "$anchor" "") && checkout=$(git rev-parse --show-toplevel); }; then
        no "the judges' folder cannot be found"
    fi
    dir=$root/$scope/verdicts
    if [ -z "$pr" ]; then
        origin=$(go_origin_slug "$checkout" --qualified) || no "origin names no repository, so its open pull request cannot be asked for"
        pr=$(gh_read pr list --repo "$origin" --head "$branch" --state open --json number --jq '.[].number' < /dev/null) ||
            no "GitHub does not say which pull request is open for $branch"
        [[ $pr =~ ^([1-9][0-9]*)?$ ]] || no "GitHub does not name one open pull request for $branch"
    fi
    if [ -n "$pr" ]; then
        said=$(go_nogo_pair "$root" "$scope" "$pr" "$checkout" "$head" "$anchor" "") || no "a judge's NO is not ruled out: $said"
    else
        for part in "$dir" "$root/lane/$scope/verdicts"; do
            [ -e "$part" ] || continue
            rc=0
            files=$(grep -rlF --include='*.md' -e "$head" "$part") || rc=$?
            [ "$rc" -le 1 ] || no "the judges' records cannot be read"
            while IFS= read -r file; do
                entry=${file#"$part"/}
                case "$entry" in */*/*) continue ;; */*) ;; *) continue ;; esac
                go_verdict_snapshot "$file" && line=$(printf '%s' "$GO_VERDICT_SNAP" | go_verdict_line /dev/stdin) &&
                    [[ $line =~ ^\*\*(GO|NO-GO)\*\*\ for\ head\ \`([0-9a-f]{40})\`\.?$ ]] || no "the judge's record $entry cannot be read"
                [ "${BASH_REMATCH[1]}" = GO ] || [ "${BASH_REMATCH[2]}" != "$head" ] || no "the judge's record $entry says NO to this version"
            done <<< "$files"
        done
    fi
    qids=$(go_pr_qids "$dir" "${pr:-0}" "$head") || no "$qids"
    while IFS= read -r qid; do
        case "$qid" in '' | lane-pr*) continue ;; esac
        for file in "$dir/$qid"/*.md; do
            go_verdict_snapshot "$file" || no "the judge's record ${file#"$dir"/} cannot be read"
            snap=$GO_VERDICT_SNAP name=${file##*/}
            name=${name%.md}
            entry=$qid/$name
            [ "$(printf '%s' "$snap" | go_verdict_line /dev/stdin)" = "**GO** for head \`$head\`." ] || continue
            header=$(printf '%s' "$snap" | go_header_lines /dev/stdin) || no "the judge's record $entry cannot be read"
            if ! go_verdict_mac_ok_text "$snap" "$scope" "$qid" "$name"; then why="$entry carries no valid signature"
            elif [ "$(grep '^tests-by-github:' <<< "$header")" != 'tests-by-github: yes' ]; then why="$entry does not say in its header that GitHub may test this version"
            elif said=$(tests_github_lacks "$header" "$lines"); then why="$entry does not say in its header: $said"
            elif grep -Eq '^(lane-rubric|repo):|^delta: no-op' <<< "$header"; then why="$entry is no judge's own GO for this repository"
            elif awk '/^base:/ && $0 != "base: main" {hit = 1} END {exit !hit}' <<< "$header"; then why="$entry judges only a part, it was read against another base than main"
            elif ! route=$(go_verdict_route_id "$snap") || [ "$route" = none ]; then why="$entry carries no route number"
            elif [ -n "$pr" ]; then
                if ! grep -Fxq "pr: $pr" <<< "$header"; then why="$entry does not name pull request $pr"
                elif said=$(go_trust_verdict "$root" "$qid" "$head" "$anchor" "$pr" "" "$checkout"); then echo "$entry"; exit 0
                else why=$said; fi
            elif grep -q '^pr:' <<< "$header" || ! grep -Fxq "branch: $branch" <<< "$header"; then why="$entry is not for branch $branch before its pull request"
            elif grep -q '^origin:' <<< "$header" && ! grep -Fxq "origin: $origin" <<< "$header"; then why="$entry is for another repository"
            elif grep -Eiq '^[[:blank:]]*(delta-scope|delta-from|delta-judged|bound-from|reviewed-head)[[:blank:]]*:|^delta:' <<< "${snap//$'\r'/}"; then why="$entry judges only a part"
            elif said=$(go_check_verdict_route "$snap" "$anchor" "$head" "$qid" "" "$checkout"); then echo "$entry"; exit 0
            else why=$said; fi
        done
    done <<< "$qids"
    no "$why"
)
