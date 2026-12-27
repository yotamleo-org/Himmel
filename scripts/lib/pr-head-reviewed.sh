# shellcheck shell=bash
# In a phase copy, sourcing exits 2 if the project helper or HIMMEL_CHECK_PROJECT is missing.
# A review call exits the caller with 44 before starting prepublish or judge-go from HIMMEL_REPO in a copy.

# shellcheck disable=SC1091
if ! { [ -r "${BASH_SOURCE[0]%/*}/../hooks/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/../hooks/lib/hook-jq.sh"; } 2>/dev/null; then echo "pr-head-reviewed.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi

CHECK_PROJECT=""
_pr_lib_dir=${BASH_SOURCE[0]%/*}
[[ ${BASH_SOURCE[0]} == */* ]] || _pr_lib_dir=.
if [ -r "$_pr_lib_dir/check-project.sh" ]; then
    # shellcheck disable=SC1091
    . "$_pr_lib_dir/check-project.sh"
elif [[ $(CDPATH='' builtin cd -P -- "$_pr_lib_dir" && builtin pwd -P) == */.himmel/phase/copies/* ]]; then
    echo "pr-head-reviewed.sh: check-project.sh is missing in this copy - refusing" >&2
    exit 2
fi
_pr_check_project=$CHECK_PROJECT

_pr_stop_start_in_copy() {
    [ -n "$_pr_check_project" ] || return 0
    echo "pr-head-reviewed.sh: nothing is started from HIMMEL_REPO in a copy" >&2
    exit 44
}

pr_prepublish_active() {
    local script=""
    case "${HIMMEL_REPO:-}" in
        /*) if [ -f "$HIMMEL_REPO/scripts/cr/pr-check-prepublish.sh" ]; then
                _pr_stop_start_in_copy
                script="$HIMMEL_REPO/scripts/cr/pr-check-prepublish.sh"
            fi ;;
    esac
    (
    cd "$1" || exit 2
    [ -z "$script" ] || exec bash "$script" active
    pr_default_has_prepublish . || exit $?
    echo "Update HIMMEL_REPO before publishing" >&2
    exit 2
    )
}

pr_default_has_prepublish() (
    local ref entry
    cd "$1" || exit 2
    ref=$(git symbolic-ref -q --no-recurse refs/remotes/origin/HEAD) || ref=refs/remotes/origin/main
    if ! git show-ref --verify --quiet "$ref"; then
        [ ! -e "$(git rev-parse --git-path "$ref")" ] || exit 2
        exit 3
    fi
    entry=$(git ls-tree --full-tree "$ref" -- scripts/cr/pr-check-prepublish.sh) || exit 2
    [ -n "$entry" ] || exit 3
)

pr_head_certified() {
    case "${HIMMEL_REPO:-}" in /*) _pr_stop_start_in_copy ;; esac
    (
    case "${HIMMEL_REPO:-}" in /*) ;; *) exit 2 ;; esac
    cd "$1" || exit 2
    exec bash "$HIMMEL_REPO/scripts/cr/pr-check-prepublish.sh" verify --branch "$2" --tip "$3" "${@:4}"
    )
}

pr_verify_accepts_inputs() {
    [ -r "${HIMMEL_REPO:-}/scripts/cr/pr-check-prepublish.sh" ] &&
        awk '/^verify\(\)/ {v=1; next} v && /^\}/ {exit !ok} v && /--title-file\)/ {ok=1; exit 0} END {exit !ok}' \
            "$HIMMEL_REPO/scripts/cr/pr-check-prepublish.sh"
}

pr_head_reviewed() {
    local rc=0 branch
    local -a inputs=()
    if [ -n "${4:-}" ] && [ -n "${5:-}" ] && pr_verify_accepts_inputs; then
        case "$4" in /*) inputs=(--title-file "$4") ;; *) inputs=(--title-file "$PWD/$4") ;; esac
        case "$5" in /*) inputs+=(--body-file "$5") ;; *) inputs+=(--body-file "$PWD/$5") ;; esac
    fi
    if pr_prepublish_active "$1" >/dev/null; then
        if branch=$(git -C "$1" symbolic-ref --quiet --short HEAD) &&
            pr_head_certified "$1" "$branch" "$3" --record-only ${inputs[@]+"${inputs[@]}"} &&
            { pr_has_review "$2" "$3" || pr_has_judge_go "$1" "$branch" "$3"; }; then
            return 0
        fi
    else
        rc=$?
        if [ "$rc" = 3 ] && pr_has_review "$2" "$3"; then return 0; fi
    fi
    pr_registered_adapter "$1"
}

pr_has_review() {
    local common_dir=$1 head_sha=$2

    [ -f "$common_dir/cr-critic-scores.jsonl" ] && HOME=/dev/null jq -ne --arg h "$head_sha" \
        'any(inputs; .kind == "avail" and .status == "ok" and .head == $h)' "$common_dir/cr-critic-scores.jsonl" >/dev/null
}

pr_has_judge_go() {
    _pr_stop_start_in_copy
    (
    cd "$1" || exit 1
    exec bash "$HIMMEL_REPO/scripts/cr/review-round.sh" judge-go --branch "$2" --head "$3" </dev/null >/dev/null
    )
}

pr_registered_adapter() {
    local cwd=$1 harness_common origin_url
    harness_common=$(git -C "${BASH_SOURCE[0]%/*}" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 1
    [ -r "$harness_common/../scripts/guardrails/himmel-adapters.json" ] || return 1
    origin_url=$(git -C "$cwd" remote get-url origin 2>/dev/null) || return 1
    WT_URL="$origin_url" WT_REG="$harness_common/../scripts/guardrails/himmel-adapters.json" node -e '
            const m = /^(?:https:\/\/(?:[^\/@]+@)?|ssh:\/\/git@|git@)github\.com[:\/]([^\/]+\/[^\/]+?)(?:\.git)?\/?$/.exec(process.env.WT_URL || "");
            if (!m) process.exit(1);
            const want = m[1].toLowerCase();
            const reg = JSON.parse(require("fs").readFileSync(process.env.WT_REG, "utf8"));
            process.exit(Array.isArray(reg) && reg.some((e) => String(e.nwo).toLowerCase() === want) ? 0 : 1);' 2>/dev/null
}

pr_origin_at_reviewed_head() (
    local cwd="$1" branch="$2" head_sha="$3" ref="refs/heads/$2" advertised
    # shellcheck disable=SC1091
    . "${BASH_SOURCE[0]%/*}/portable-timeout.sh" || return 1
    if ! advertised=$(GIT_TERMINAL_PROMPT=0 timeout -k 5 20 git -C "$cwd" ls-remote --exit-code --refs -- origin "$ref") \
        || [ "$advertised" != "$head_sha"$'\t'"$ref" ]; then
        echo "Cannot confirm origin branch '$branch' at reviewed head $head_sha. Check the published tip and retry." >&2
        return 1
    fi
)
