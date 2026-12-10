#!/usr/bin/env bash
# scripts/ci/test-docs-check-workflow.sh -- static suite for Docs check
# (.github/workflows/docs-check.yml), the workflow Pages calls before it
# deploys and that also runs on its own schedule. Properties asserted over the
# workflow text, comments stripped:
#   1. name `Docs check`; triggers are exactly workflow_call, a daily schedule
#      (cron 47 2 * * *) and workflow_dispatch; no inputs, branches, paths or
#      tags, and never pull_request, pull_request_target or push;
#   2. exactly one job with fail-fast false, whose name carries the matrix page,
#      so the red-issue report names the page of a failed suite;
#   3. the matrix is 25 rows of exactly name, path, page: unique, existing
#      scripts/**/test-*.sh paths that the shell-unit sweep runs
#      (SUITE_TIER_MODE=all run-shell-tests.sh --list, selection variables
#      cleared), each name the path's basename, each page an existing docs file
#      or "<n> pages";
#   4. nothing can turn a red into a pass: no continue-on-error, no `if:` key,
#      exactly one run line, `bash "$SUITE"`, no secrets word, no write
#      permission, checkout with persist-credentials false and no ref;
#   5. the sweep's environment: the container image default equals ci.yml's one
#      default digest, with the sweep's options, locale and shell, and
#      ci-image.yml's digest-bump instruction names this file as well as ci.yml.
# Mutation controls prove each check can fail; no network. The nested suite
# list is read once and, as a control, again with selection variables set.
#
# Usage: bash scripts/ci/test-docs-check-workflow.sh
# Exit codes: 0 -- all cases passed; 1 -- at least one failed.
# shellcheck disable=SC2016,SC2030,SC2031
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck source=scripts/lib/git-clean.sh
. "$ROOT/scripts/lib/git-clean.sh" && git_env_scrub || exit 1
WF="${DOCS_CHECK_YML:-$ROOT/.github/workflows/docs-check.yml}"
CI_WF="${CI_YML:-$ROOT/.github/workflows/ci.yml}"
IMG_WF="${CI_IMAGE_YML:-$ROOT/.github/workflows/ci-image.yml}"
fails=0
ok()  { echo "ok - $1"; }
bad() { echo "FAIL - $1" >&2; fails=$((fails + 1)); }

strip_comments() { sed -e 's/^[[:space:]]*#.*$//' -e 's/[[:space:]][[:space:]]*#.*$//' "$1"; }

step_of() {
    awk -v re="$1" '
        /^      - / { if (buf ~ re) { printf "%s", buf; found = 1; exit } buf = "" }
        { buf = buf $0 "\n" }
        END { if (!found && buf ~ re) printf "%s", buf }' # pipefail-ok: small input
}

swept_list() {
    (cd "$ROOT" && env -u SUITE_CHANGED_SINCE -u SUITE_IMPACTED_FROM_BASE -u SUITE_MANIFEST -u SUITE_REPORT_PR SUITE_TIER_MODE=all bash scripts/ci/run-shell-tests.sh --list . 2>&1)
}

LIST_OUT="$(swept_list)"

ci_ref() { grep -oE 'ghcr\.io/yotamleo-org/himmel-ci@sha256:[0-9a-f]{64}' "$CI_WF" | sort -u; } # env-literal-ok: the CI image's own GHCR path, pinned by digest

matrix_problem() {
    local s="$1" rows line body item k v keys name path page count=0 seen=" " problem=0
    rows=$(awk '
        /^        include:[[:space:]]*$/ { f = 1; next }
        f && /^          - \{.*\}[[:space:]]*$/ { print; next }
        f && NF { f = 0 }' <<< "$s") # pipefail-ok: small input
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        count=$((count + 1))
        body="${line#*\{}"; body="${body%\}*}"
        keys=""; name=""; path=""; page=""
        IFS=',' read -ra items <<< "$body"
        for item in "${items[@]}"; do
            k="${item%%:*}"; v="${item#*:}"
            k="${k#"${k%%[![:space:]]*}"}"; k="${k%"${k##*[![:space:]]}"}"
            v="${v#"${v%%[![:space:]]*}"}"; v="${v%"${v##*[![:space:]]}"}"
            keys="$keys $k"
            case "$k" in name) name="$v" ;; path) path="$v" ;; page) page="$v" ;; esac
        done
        [ "$(tr ' ' '\n' <<< "$keys" | sort | tr '\n' ' ')" = " name page path " ] || problem=1
        [[ "$path" =~ ^scripts/([^/]+/)*test-[^/]+\.sh$ ]] || problem=1
        [ -f "$ROOT/$path" ] || problem=1
        case "$seen" in *" $path "*) problem=1 ;; esac
        seen="$seen$path "
        [ "$name" = "$(basename "$path")" ] || problem=1
        if [[ "$page" =~ ^[0-9]+\ pages$ ]]; then :; else
            case "$page" in docs/*) [ -f "$ROOT/$page" ] || problem=1 ;; *) problem=1 ;; esac
        fi
    done <<< "$rows"
    [ "$count" -eq 25 ] || problem=1
    [ "$problem" -eq 0 ] || echo "matrix-rows"
    local p
    for p in $seen; do
        if ! grep -qE "^\[RUN \] (.*/)?${p//./\\.}\$" <<< "$LIST_OUT"; then echo "suite-not-swept"; break; fi
        if grep -qE "^\[SKIP\] (.*/)?${p//./\\.} — " <<< "$LIST_OUT"; then echo "suite-not-swept"; break; fi
    done
}

check_file() {
    local f="$1" s on_block events jobs top_perms cont cstep rstep runs image ref
    [ -f "$f" ] || { echo "workflow-missing"; return; }
    s=$(strip_comments "$f")
    grep -qE '^name:[[:space:]]*Docs check[[:space:]]*$' <<< "$s" || echo "name-not-docs-check"
    on_block=$(awk '/^on:/{f=1;next} /^[^[:space:]]/{f=0} f' <<< "$s") # pipefail-ok: small input
    events=$(awk '/^  [a-z_]+:/{sub(/:.*/,"");gsub(/ /,"");print}' <<< "$on_block" | sort | tr '\n' ' ') # pipefail-ok: small input
    [ "$events" = "schedule workflow_call workflow_dispatch " ] || echo "bad-trigger"
    grep -qE '^[[:space:]]+(inputs|tags|branches|branches-ignore|paths):' <<< "$on_block" && echo "bad-trigger"
    grep -qE '^  (pull_request|pull_request_target|push):' <<< "$on_block" && echo "pr-trigger"
    grep -qE "^[[:space:]]+-[[:space:]]*cron:[[:space:]]*'47 2 \\* \\* \\*'" <<< "$s" || echo "cron-not-0247"

    top_perms=$(awk '/^permissions:/{f=1;next} /^[^[:space:]]/{f=0} f && NF' <<< "$s" | tr -s ' ' | sort | tr '\n' ';') # pipefail-ok: small input
    [ "$top_perms" = " contents: read; packages: read;" ] || echo "bad-permissions"
    grep -qE ':[[:space:]]*write(-all)?[[:space:]]*$' <<< "$s" && echo "bad-permissions"
    grep -qE '\bsecrets\b' <<< "$s" && echo "bad-permissions"

    jobs=$(awk '/^jobs:/{f=1;next} /^[^[:space:]]/{f=0} f && /^  [A-Za-z0-9_-]+:/{sub(/:.*/,"");gsub(/ /,"");print}' <<< "$s" | tr '\n' ' ') # pipefail-ok: small input
    [ "$(wc -w <<< "$jobs")" -eq 1 ] || echo "not-one-job"
    grep -qE '^      fail-fast:[[:space:]]*false[[:space:]]*$' <<< "$s" || echo "fail-fast"
    grep -qE 'continue-on-error' <<< "$s" && echo "soft-step"
    grep -qE '^[[:space:]]*(-[[:space:]]+)?if:' <<< "$s" && echo "no-if"
    grep -qE '^    name:.*\$\{\{ matrix\.page \}\}' <<< "$s" || echo "job-name-no-page"
    matrix_problem "$s"

    cont=$(awk '/^    container:/{f=1;next} f && /^    [a-z]/{f=0} f' <<< "$s") # pipefail-ok: small input
    image=$(grep -E '^      image:' <<< "$cont")
    ref=$(sed -nE "s#^      image: \\$\\{\\{ vars\\.CI_IMAGE \\|\\| '([^']+)' \\}\\}[[:space:]]*\$#\\1#p" <<< "$image")
    if [ -z "$ref" ] || [ "$ref" != "$(ci_ref)" ]; then echo "image-drift"; fi
    grep -qE '^        username:[[:space:]]*\$\{\{ github\.actor \}\}[[:space:]]*$' <<< "$cont" || echo "container-shape"
    grep -qE '^        password:[[:space:]]*\$\{\{ github\.token \}\}[[:space:]]*$' <<< "$cont" || echo "container-shape"
    grep -qE '^      options:[[:space:]]*--init --user 1001 --privileged[[:space:]]*$' <<< "$cont" || echo "container-shape"
    grep -qE '^      LANG:[[:space:]]*C\.UTF-8[[:space:]]*$' <<< "$s" || echo "container-shape"
    grep -qE '^      LC_ALL:[[:space:]]*C\.UTF-8[[:space:]]*$' <<< "$s" || echo "container-shape"
    grep -qE '^        shell:[[:space:]]*bash -e \{0\}[[:space:]]*$' <<< "$s" || echo "container-shape"
    grep -qE '^    timeout-minutes:[[:space:]]*[0-9]+' <<< "$s" || echo "container-shape"

    cstep=$(step_of 'uses:[[:space:]]*actions/checkout@' <<< "$s")
    grep -qE '^[[:space:]]+persist-credentials:[[:space:]]*false[[:space:]]*$' <<< "$cstep" || echo "checkout-ref"
    grep -qE '^[[:space:]]+(ref|repository):|head_sha' <<< "$cstep" && echo "checkout-ref"

    runs=$(grep -cE '^(        |      - )run:' <<< "$s")
    [ "$runs" -eq 1 ] || echo "run-line"
    grep -qE '^        run: bash "\$SUITE"[[:space:]]*$' <<< "$s" || echo "run-line"
    rstep=$(step_of '(^|\n)        run:' <<< "$s")
    grep -qE '^          SUITE:[[:space:]]*\$\{\{ matrix\.path \}\}[[:space:]]*$' <<< "$rstep" || echo "run-line"
}

check_bump() {
    local f="$1" s line
    [ -f "$f" ] || { echo "bump-covers-docs-check"; return; }
    s=$(strip_comments "$f")
    line=$(grep -E 'sed -i' <<< "$s")
    grep -qE '^ *files="[$][(]grep -lE .*himmel-ci@sha256.* [.]github/workflows/[*][.]yml' <<< "$s" && grep -qF '${files% }' <<< "$line" || echo "bump-covers-docs-check"
}

got=$(check_file "$WF" | sort -u)
if [ -z "$got" ]; then ok "docs-check.yml satisfies every property"; else bad "docs-check.yml violates: ${got//$'\n'/ }"; fi
got=$(check_bump "$IMG_WF")
if [ -z "$got" ]; then ok "ci-image.yml's bump instruction lists every pinning workflow, grep-derived"; else bad "ci-image.yml violates: $got"; fi

for mode in pr impacted; do
    if [ "$mode" = pr ]; then pinned=$(export SUITE_TIER_MODE=pr; swept_list); else pinned=$(export SUITE_TIER_MODE=impacted SUITE_CHANGED_SINCE=HEAD; swept_list); fi
    if [ "$pinned" = "$LIST_OUT" ]; then ok "control: the suite list ignores SUITE_TIER_MODE=$mode"; else bad "control: the suite list changed under SUITE_TIER_MODE=$mode"; fi
done

if [ -f "$WF" ]; then
    tmp=$(mktemp -d -t docs-check-wf.XXXXXX) || exit 1; trap 'rm -rf "$tmp"' EXIT
    mutate() {
        sed -e "$2" "$WF" > "$tmp/m.yml"
        if cmp -s "$WF" "$tmp/m.yml"; then bad "control: $1 mutation changed nothing ($2)"; return; fi
        out=$(check_file "$tmp/m.yml")
        if grep -qx "$1" <<< "$out"; then ok "control: $1 detected"; else bad "control: $1 NOT detected ($2)"; fi
    }
    row='          - { name: test-team-page.sh, path: scripts/docs/test-team-page.sh, page: docs/team.md }'
    skip_path=$(awk '/^SKIP_LIST="/{f=1;next} f && /^"/{exit} f && NF{print}' "$ROOT/scripts/ci/run-shell-tests.sh" | while IFS= read -r p; do [ -f "$ROOT/$p" ] && { echo "$p"; break; }; done) # pipefail-ok: small input

    mutate bad-trigger "/^  workflow_call:/d"
    mutate pr-trigger "s#^  schedule:#  pull_request:\n  schedule:#"
    mutate pr-trigger "s#^  schedule:#  push:\n    branches: [main]\n  schedule:#"
    mutate bad-trigger "s#^  workflow_call:#  workflow_call:\n    inputs:\n      x:\n        type: string#"
    mutate cron-not-0247 "s#'47 2 \* \* \*'#'0 * * * *'#"
    mutate name-not-docs-check "s#^name: Docs check#name: Docs#"

    mutate not-one-job "s#^jobs:#jobs:\n  other:\n    runs-on: ubuntu-24.04\n    steps:\n      - uses: actions/checkout@0#"
    mutate no-if "s#^    timeout-minutes:#    if: false\n    timeout-minutes:#"
    mutate no-if "s#^      - name: Run the suite#      - name: Run the suite\n        if: false#"
    mutate run-line 's#^        run: bash "\$SUITE"#        run: bash "$SUITE" || true#'
    mutate run-line 's#^        run: bash "\$SUITE"#        run: bash "$SUITE"\n      - run: true#'
    mutate checkout-ref "/persist-credentials: false/d"
    mutate checkout-ref 's#^          persist-credentials: false#          persist-credentials: false\n          ref: ${{ github.head_ref }}#'
    mutate soft-step "s#^    timeout-minutes:#    continue-on-error: true\n    timeout-minutes:#"
    mutate fail-fast "s#fail-fast: false#fail-fast: true#"

    mutate matrix-rows "s#^\\(${row//\#/\\#}\\)\$#\\1\n\\1#"
    mutate matrix-rows "s#path: scripts/docs/test-team-page.sh#path: scripts/docs/no-such-dir/test-team-page.sh#"
    mutate matrix-rows "s#page: docs/team.md#page: docs/no-such.md#"
    mutate matrix-rows "/test-team-page.sh/d"
    mutate matrix-rows "s#name: test-team-page.sh#name: other.sh#"
    mutate matrix-rows "s#^\\(          - { name: test-team-page.sh.*\\) }\$#\\1, uses: x }#"
    if [ -n "$skip_path" ]; then
        mutate suite-not-swept "s#name: test-team-page.sh, path: scripts/docs/test-team-page.sh#name: $(basename "$skip_path"), path: $skip_path#"
    else
        bad "control: no SKIP_LIST suite found to plant"
    fi

    mutate bad-permissions "s#^  contents: read#  contents: read\n  issues: write#"
    mutate bad-permissions 's#^        run: bash "\$SUITE"#        run: echo ${{ toJSON(secrets) }}#'
    mutate bad-permissions 's#^          SUITE: \${{ matrix.path }}#          SUITE: ${{ matrix.path }}\n          SECRET_X: ${{ secrets.X }}#'

    mutate image-drift "s#\\(himmel-ci@sha256:\\)[0-9a-f]\\{64\\}#\\1aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa#"
    mutate container-shape "s# --privileged##"
    mutate container-shape "/^      LC_ALL:/d"
    mutate job-name-no-page 's#suite (${{ matrix.page }}, #suite (#'
fi

if [ -f "$IMG_WF" ]; then
    tmp2=$(mktemp -d -t docs-check-img.XXXXXX) || exit 1
    trap 'rm -rf "${tmp:-}" "$tmp2"' EXIT
    sed -e '/sed -i/s#[$]{files% }#.github/workflows/ci.yml#' "$IMG_WF" > "$tmp2/ci-image.yml"
    if [ -n "$(check_bump "$tmp2/ci-image.yml")" ]; then ok "control: bump-covers-docs-check detected"; else bad "control: bump-covers-docs-check NOT detected"; fi
fi

echo
if [ "$fails" -ne 0 ]; then echo "$fails check(s) failed." >&2; exit 1; fi
echo "all passed."
