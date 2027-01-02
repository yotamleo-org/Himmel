#!/usr/bin/env bash
# Usage: lint-changed.sh <scratch folder> <base> [<rules commit> [<lint>...]], from the top of a checkout; the rules commit (default: <base>) supplies the lints that a change may not weaken.
# Exit: 0 every lint is clean, 1 at least one is red (all of them are shown), 2 it could not start.
set -uo pipefail
export OXLINT_FAIL_CLOSED=1
lints=(history-comments new-ticket-ids new-comments go-comments env-values platform-dropped no-tmp-literal no-npx-test-tools
    skill-size oxlint-complexity oxlint-hardening test-honesty shell-lint flag-parity exit-parity pip-hashes test-ratchet git-env-scrub swallowed-errors quiet-grep-pipe timed-test-row ruff)

die() { echo "lint-changed: $*" >&2; exit 2; }
from_rules() {
    local p
    for p in "$@"; do
        if ! { mkdir -p "$gate/${p%/*}" && git show "$rules:$p" > "$gate/$p" && [ -s "$gate/$p" ]; }; then
            echo "$p absent at base $rules, cannot evaluate" >&2
            return 2
        fi
    done
}
changed_paths() {
    paths=()
    while IFS= read -r -d '' p; do paths+=("$p"); done < "$tmp/changed"
}
scrub_rows() { git show "$1:scripts/guardrails/git-env-baseline.txt" | awk '!/^#/' | LC_ALL=C sort; }
run_lint() {
    local gate=$tmp/rules/$1 p trigger added changed_only=0
    local -a paths=() source=()
    case "$1" in
        history-comments)
            from_rules scripts/lint/{check-history-comments.sh,ticket-refs.awk,ticket-ref-allow.tsv} && bash "$gate/scripts/lint/check-history-comments.sh" --range "$base" ;;
        new-ticket-ids)
            from_rules scripts/lint/check-new-ticket-ids.sh && bash "$gate/scripts/lint/check-new-ticket-ids.sh" --range "$base" ;;
        new-comments)
            from_rules scripts/lint/{check-new-comments.sh,comment-count.awk,ticket-refs.awk,ticket-ref-allow.tsv} && bash "$gate/scripts/lint/check-new-comments.sh" --range "$base" ;;
        go-comments)
            while IFS= read -r p; do source+=("$p"); done < <(git ls-tree -r --name-only "$rules" -- scripts/lint/gohygiene)
            from_rules scripts/lint/check-go-hygiene.sh scripts/lib/prim.sh ${source[@]+"${source[@]}"} && bash "$gate/scripts/lint/check-go-hygiene.sh" --range "$base" ;;
        env-values)
            from_rules scripts/ci/{check-hardcoded-env-values.sh,hardcoded-env-values-allow.txt} scripts/lib/prim.sh && bash "$gate/scripts/ci/check-hardcoded-env-values.sh" "$base" ;;
        platform-dropped)
            rm -f "$gate/scripts/handover/platform-dropped.re" || return
            from_rules scripts/lint/{check-platform-dropped.sh,platform-dropped-allow.json} scripts/handover/platform-dropped.re && bash "$gate/scripts/lint/check-platform-dropped.sh" --range "$base" ;;
        no-tmp-literal)
            from_rules scripts/lint/{check-no-tmp-literal.sh,no-tmp-literal-allow.tsv} && bash "$gate/scripts/lint/check-no-tmp-literal.sh" --range "$base" ;;
        no-npx-test-tools)
            from_rules scripts/lint/check-no-npx-test-tools.sh && bash "$gate/scripts/lint/check-no-npx-test-tools.sh" --range "$base" ;;
        skill-size)
            if [ "$whole" = 1 ]; then bash scripts/lint/skill-lint.sh; else bash scripts/lint/skill-lint.sh --changed "$base..HEAD"; fi ;;
        oxlint-complexity | oxlint-hardening)
            changed_paths
            if [ "$whole" = 1 ]; then bash "scripts/hooks/check-$1.sh"; else bash "scripts/hooks/check-$1.sh" --files ${paths[@]+"${paths[@]}"}; fi ;;
        test-honesty)
            changed_paths
            if [ "$whole" = 0 ] && trigger=$(node scripts/lint/honesty-surface.mjs --triggers) && [ -n "$trigger" ]; then
                grep -qzxE "$trigger" "$tmp/touched"
                [ "$?" != 1 ] || changed_only=1
            fi
            if [ "$changed_only" = 1 ]; then bash scripts/lint/check-test-honesty.sh --files ${paths[@]+"${paths[@]}"}; else bash scripts/lint/check-test-honesty.sh; fi ;;
        shell-lint | flag-parity | exit-parity)
            [ "$1" != shell-lint ] || source=(--with-sources)
            bash "scripts/lint/$1.sh" --changed "$base..HEAD" --baseline "scripts/lint/$1-baseline.tsv" ${source[@]+"${source[@]}"} ;;
        pip-hashes)
            from_rules scripts/hooks/check-pip-hashes.sh || return
            git diff --name-only --diff-filter=d -z "$base" HEAD -- 'requirements*.txt' '*/requirements*.txt' > "$tmp/requirements" || return
            while IFS= read -r -d '' p; do paths+=("$p"); done < "$tmp/requirements"
            bash "$gate/scripts/hooks/check-pip-hashes.sh" ${paths[@]+"${paths[@]}"} ;;
        test-ratchet)
            from_rules scripts/ci/check-test-ratchet.sh && bash "$gate/scripts/ci/check-test-ratchet.sh" --range "$base" ;;
        git-env-scrub)
            from_rules scripts/guardrails/check-git-env-scrub.sh || return
            if ! scrub_rows "$base" > "$tmp/scrub-base" || ! scrub_rows HEAD > "$tmp/scrub-head" ||
                ! added=$(LC_ALL=C comm -13 "$tmp/scrub-base" "$tmp/scrub-head"); then
                echo "cannot read the git-env baseline of the base or of the change"
                return 2
            fi
            if [ -n "$added" ]; then
                printf 'the baseline only shrinks; scrub the git call instead of adding a row:\n%s\n' "$added"
                return 1
            fi
            if [ "$whole" = 1 ] || grep -qzxE 'scripts/guardrails/(check-git-env-scrub\.sh|git-env-baseline\.txt)|scripts/lib/git-clean\.sh|scripts/lanes/git-clean\.mjs' "$tmp/touched"; then
                bash "$gate/scripts/guardrails/check-git-env-scrub.sh" --tree
                return
            fi
            git diff --name-only --diff-filter=d -z "$base" HEAD > "$tmp/scrub" || return
            while IFS= read -r -d '' p; do paths+=("$p"); done < "$tmp/scrub"
            bash "$gate/scripts/guardrails/check-git-env-scrub.sh" --files ${paths[@]+"${paths[@]}"} ;;
        swallowed-errors)
            from_rules scripts/lint/check-swallowed-errors.sh scripts/lib/prim.sh && bash "$gate/scripts/lint/check-swallowed-errors.sh" --range "$base" ;;
        quiet-grep-pipe)
            from_rules scripts/lint/check-quiet-grep-pipe.py && python3 -I "$gate/scripts/lint/check-quiet-grep-pipe.py" --range "$base" ;;
        timed-test-row)
            from_rules scripts/lint/check-timed-test-row.py && python3 -I "$gate/scripts/lint/check-timed-test-row.py" --range "$base" ;;
        ruff)
            from_rules scripts/lint/{check-ruff.sh,ruff.toml} && bash "$gate/scripts/lint/check-ruff.sh" --base "$base" ;;
        *) echo "no lint has this name" >&2; return 2 ;;
    esac
}

tmp=${1:-} base=${2:-} rules=${3:-${2:-}}
for ref in "$base" "$rules"; do
    if [ -z "$ref" ] || ! git cat-file -e "$ref^{commit}" 2> /dev/null; then die "the base or the rules commit is missing or unreachable: '$ref'"; fi
done
[ "$#" -le 3 ] || lints=("${@:4}")
[ -z "$(git rev-parse --show-prefix)" ] || die "run it from the top of the checkout"
case "$tmp" in /*) mkdir -p "$tmp/rules" || die "no scratch folder" ;; *) die "hand in a scratch folder by its absolute path" ;; esac
git diff --name-only -z "$base" HEAD > "$tmp/changed" || die "cannot read the change"
git diff --no-renames --name-only -z "$base" HEAD > "$tmp/touched" || die "cannot read the change"
whole=0
if grep -qzxE '\.github/workflows/pr\.yml|\.pre-commit-config\.yaml|scripts/ci/lint-changed\.sh|scripts/lint/skill-lint\.sh|scripts/lint/skill-size-allowlist\.txt|scripts/hooks/check-oxlint-(complexity|hardening)\.sh' "$tmp/touched"; then whole=1; fi

pids=()
for name in "${lints[@]}"; do
    run_lint "$name" > "$tmp/$name.said" 2>&1 < /dev/null &
    pids+=("$!")
done
red=0 i=0
for name in "${lints[@]}"; do
    rc=0
    wait "${pids[i]}" || rc=$?
    i=$((i + 1))
    if [ "$rc" = 0 ]; then
        echo "PASS $name"
        grep -i 'warn' "$tmp/$name.said" | sed 's/^/    /'
    else
        echo "FAIL $name (exit $rc):"
        sed 's/^/    /' "$tmp/$name.said"
        red=1
    fi
done
exit "$red"
