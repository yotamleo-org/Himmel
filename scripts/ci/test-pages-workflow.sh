#!/usr/bin/env bash
# scripts/ci/test-pages-workflow.sh -- static suite for Pages
# source is build_type=workflow, so pages.yml must deploy once a day plus on
# demand, never on every push (the legacy branch build redeployed the site on
# every push to main, ~30 deployments in 12 h). Properties asserted over the
# workflow text:
#   1. triggers are exactly a daily schedule (cron 17 3 * * *) plus
#      workflow_dispatch (no push, no pull_request, no tags);
#   2. three jobs: build, docs-check (calls docs-check.yml with contents:read
#      and packages:read, no if, no with, no secrets) and deploy (needs: [build,
#      docs-check], no status function in its if). The workflow token is
#      contents:read only and the build job holds no write permission; the
#      deploy job holds pages:write + id-token:write;
#   3. build job: checkout with persist-credentials:false, `npm ci --ignore-scripts`
#      and `npm run build` in one step with working-directory: site, then the
#      upload-pages-artifact step (after the build) whose own with.path is
#      site/dist; deploy job: configure-pages + deploy-pages, no repo code;
#      docs/.nojekyll exists;
#   4. concurrency group pages, never cancelling a running deploy;
#   5. a timeout-minutes on each job; the workflow is not named `CI`
#      (cut-tag.sh keys on a workflow named exactly CI); workflow_dispatch
#      takes no inputs, so a manual run cannot skip a job.
# Mutation controls prove each check can fail; no network.
#
# Usage: bash scripts/ci/test-pages-workflow.sh
# Exit codes: 0 -- all cases passed; 1 -- at least one failed.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck source=scripts/lib/git-clean.sh
. "$ROOT/scripts/lib/git-clean.sh" && git_env_scrub || exit 1
WF="${PAGES_YML:-$ROOT/.github/workflows/pages.yml}"
fails=0
ok()  { echo "ok - $1"; }
bad() { echo "FAIL - $1" >&2; fails=$((fails + 1)); }

strip_comments() { sed -e 's/^[[:space:]]*#.*$//' -e 's/[[:space:]][[:space:]]*#.*$//' "$1"; }

job_of() {
    awk -v j="$1" '
        $0 ~ "^  " j ":[[:space:]]*$" { f = 1; print; next }
        f && /^  [A-Za-z0-9_-]+:/ { f = 0 }
        f && /^[^[:space:]]/ { f = 0 }
        f' # pipefail-ok: small input
}

step_of() {
    awk -v re="$1" '
        /^      - / { if (buf ~ re) { printf "%s", buf; found = 1; exit } buf = "" }
        { buf = buf $0 "\n" }
        END { if (!found && buf ~ re) printf "%s", buf }' # pipefail-ok: small input
}

check_file() {
    local f="$1" s build deploy dcheck bstep ustep jobs top_perms
    [ -f "$f" ] || { echo "workflow-missing"; return; }
    s=$(strip_comments "$f")
    build=$(job_of build <<< "$s")
    deploy=$(job_of deploy <<< "$s")
    dcheck=$(job_of docs-check <<< "$s")
    grep -qE '^name:[[:space:]]*Pages[[:space:]]*$' <<< "$s" || echo "name-not-Pages"
    grep -qE "^[[:space:]]+-[[:space:]]*cron:[[:space:]]*'17 3 \\* \\* \\*'" <<< "$s" || echo "cron-not-daily-0317"
    grep -qE '^[[:space:]]+workflow_dispatch:' <<< "$s" || echo "no-dispatch"
    events=$(awk '/^on:/{f=1;next} /^[^[:space:]]/{f=0} f && /^  [a-z_]+:/{sub(/:.*/,"");gsub(/ /,"");print}' <<< "$s" | sort | tr '\n' ' ') # pipefail-ok: small input
    [ "$events" = "schedule workflow_dispatch " ] || echo "extra-trigger"
    grep -qE '^[[:space:]]+(tags|branches|branches-ignore|paths):' <<< "$s" && echo "extra-trigger"

    jobs=$(awk '/^jobs:/{f=1;next} /^[^[:space:]]/{f=0} f && /^  [A-Za-z0-9_-]+:/{sub(/:.*/,"");gsub(/ /,"");print}' <<< "$s" | sort | tr '\n' ' ') # pipefail-ok: small input
    [ "$jobs" = "build deploy docs-check " ] || echo "jobs-not-build-deploy-docs-check"
    grep -qE '^    needs:[[:space:]]*\[build,[[:space:]]*docs-check\][[:space:]]*$' <<< "$deploy" || echo "deploy-not-needs-docs-check"
    grep -qE '^    uses:[[:space:]]*\./\.github/workflows/docs-check\.yml[[:space:]]*$' <<< "$dcheck" || echo "docs-check-not-called"
    grep -qE '^    if:' <<< "$dcheck" && echo "docs-check-not-called"
    grep -qE '^    (secrets|with):' <<< "$dcheck" && echo "docs-check-not-called"
    dperms=$(awk '/^    permissions:/{f=1;next} /^    [^[:space:]]/{f=0} f && NF' <<< "$dcheck" | sort | tr '\n' ' ') # pipefail-ok: small input
    [ "$dperms" = "      contents: read       packages: read " ] || echo "docs-check-not-called"
    grep -qE '^    if:.*(always\(\)|cancelled\(\)|failure\(\)|success\(\) *\|\|)' <<< "$deploy" && echo "deploy-status-function"
    inputs_n=$(awk '/^on:/{f=1;next} /^[^[:space:]]/{f=0} f' <<< "$s" | grep -cE '^[[:space:]]+inputs:') # pipefail-ok: small input
    [ "$inputs_n" -eq 0 ] || echo "dispatch-inputs"

    top_perms=$(awk '/^permissions:/{f=1;next} /^[^[:space:]]/{f=0} f' <<< "$s") # pipefail-ok: small input
    grep -qE '^[[:space:]]+contents:[[:space:]]*read' <<< "$top_perms" || echo "no-contents-read"
    grep -qE '^[[:space:]]+[a-z-]+:[[:space:]]*write[[:space:]]*$' <<< "$top_perms" && echo "extra-write-permission"
    grep -qE '^[[:space:]]+[a-z-]+:[[:space:]]*write[[:space:]]*$' <<< "$build" && echo "build-job-writes"
    grep -qE '^      pages:[[:space:]]*write' <<< "$deploy" || echo "no-pages-write"
    grep -qE '^      id-token:[[:space:]]*write' <<< "$deploy" || echo "no-id-token"
    grep -vE '^      (pages|id-token):[[:space:]]*write' <<< "$deploy" | grep -qE '^      [a-z-]+:[[:space:]]*write[[:space:]]*$' && echo "extra-write-permission" # pipefail-ok: small input
    grep -qE '^[[:space:]]*permissions:[[:space:]]*write-all' <<< "$s" && echo "extra-write-permission"
    grep -qE '^[[:space:]]*permissions:[[:space:]]*write-all' <<< "$build" && echo "build-job-writes"

    bstep=$(step_of 'uses:[[:space:]]*actions/checkout@' <<< "$build")
    grep -qE '^[[:space:]]+persist-credentials:[[:space:]]*false[[:space:]]*$' <<< "$bstep" || echo "checkout-persists-credentials"
    bstep=$(step_of 'npm run build' <<< "$build")
    grep -qE '^[[:space:]]+npm run build[[:space:]]*$' <<< "$bstep" || echo "no-site-build"
    grep -qE '^[[:space:]]+npm ci --ignore-scripts[[:space:]]*$' <<< "$bstep" || echo "no-npm-ci"
    grep -qE '^[[:space:]]+working-directory:[[:space:]]*site[[:space:]]*$' <<< "$bstep" || echo "no-working-directory-site"
    ustep=$(step_of 'uses:[[:space:]]*actions/upload-pages-artifact@' <<< "$build")
    [ -n "$ustep" ] || echo "no-upload-pages-artifact"
    grep -qE '^[[:space:]]+path:[[:space:]]*site/dist[[:space:]]*$' <<< "$ustep" || echo "upload-path-not-site-dist"
    b_line=$(grep -nE 'npm run build' <<< "$build" | head -1 | cut -d: -f1) # pipefail-ok: small input
    u_line=$(grep -nE 'uses:[[:space:]]*actions/upload-pages-artifact@' <<< "$build" | head -1 | cut -d: -f1) # pipefail-ok: small input
    if [ -n "$b_line" ] && [ -n "$u_line" ] && [ "$u_line" -lt "$b_line" ]; then echo "upload-before-build"; fi

    grep -qE "^    if:[[:space:]]*github\.ref == 'refs/heads/main'[[:space:]]*\$" <<< "$deploy" || echo "deploy-not-main-gated"
    grep -qE 'uses:[[:space:]]*actions/configure-pages@' <<< "$deploy" || echo "no-configure-pages"
    grep -qE 'uses:[[:space:]]*actions/deploy-pages@' <<< "$deploy" || echo "no-deploy-pages"
    grep -qE 'uses:[[:space:]]*actions/(checkout|setup-node)@|^[[:space:]]+(-[[:space:]]+)?(run|working-directory):' <<< "$deploy" && echo "deploy-job-runs-repo-code"

    grep -qE '^[[:space:]]+group:[[:space:]]*pages[[:space:]]*$' <<< "$s" || echo "no-pages-group"
    grep -qE '^[[:space:]]+cancel-in-progress:[[:space:]]*false' <<< "$s" || echo "cancels-running-deploy"
    grep -qE '^    timeout-minutes:[[:space:]]*[0-9]+' <<< "$build" || echo "no-timeout"
    grep -qE '^    timeout-minutes:[[:space:]]*[0-9]+' <<< "$deploy" || echo "no-timeout"
}

got=$(check_file "$WF")
if [ -z "$got" ]; then ok "pages.yml satisfies every property"; else bad "pages.yml violates: ${got//$'\n'/ }"; fi

if node "$ROOT/scripts/ci/testlib-coverage-page.mjs"; then
    ok "nightly coverage reports partial, full and untouched files without publishing traces"
else
    bad "nightly coverage report"
fi

if [ -f "$ROOT/docs/.nojekyll" ]; then
    ok "docs/.nojekyll present (Jekyll off, plain static == legacy output)"
else
    bad "docs/.nojekyll missing -- legacy Pages ran Jekyll on docs/"
fi

if [ -f "$WF" ]; then
    tmp=$(mktemp -d "${TMPDIR:-/tmp}/pages-wf.XXXXXX") || exit 1; trap 'rm -rf "$tmp"' EXIT
    mutate() {
        sed -e "$2" "$WF" > "$tmp/m.yml"
        out=$(check_file "$tmp/m.yml")
        if grep -qx "$1" <<< "$out"; then ok "control: $1 detected"; else bad "control: $1 NOT detected"; fi
    }
    mutate cron-not-daily-0317 "s#'17 3 \* \* \*'#'0 * * * *'#"
    mutate extra-trigger "s#^  schedule:#  push:\n    branches: [main]\n  schedule:#"
    mutate extra-trigger "s#^  schedule:#  pull_request:\n  schedule:#"
    mutate no-dispatch "s#workflow_dispatch:#workflow_x:#"
    mutate no-timeout "s#timeout-minutes:#timeout:#"
    mutate cancels-running-deploy "s#cancel-in-progress: false#cancel-in-progress: true#"
    mutate no-deploy-pages "s#actions/deploy-pages@#actions/other@#"
    mutate name-not-Pages "s#^name: Pages#name: CI#"
    mutate extra-trigger "s#^  workflow_dispatch:#  workflow_run:\n  workflow_dispatch:#"
    mutate extra-trigger "s#^  workflow_dispatch:#  create:\n  workflow_dispatch:#"
    mutate upload-path-not-site-dist "s#path: site/dist#path: docs#"
    mutate upload-path-not-site-dist "s#path: site/dist#path: docs#;s#^      - id: deployment#      - uses: actions/other@v1\n        with:\n          path: site/dist\n      - id: deployment#"
    mutate no-site-build "s#npm run build#npm run lint#"
    mutate extra-write-permission "s#^  contents: read#  contents: read\n  issues: write#"
    mutate extra-write-permission "s#^  contents: read#  contents: read\n  pages: write#"
    mutate extra-write-permission "s#^      id-token: write#      id-token: write\n      issues: write#"
    mutate build-job-writes "s#^  build:#  build:\n    permissions:\n      id-token: write#"
    mutate deploy-not-main-gated "/^    if: github.ref == 'refs\/heads\/main'\$/d"
    mutate deploy-not-main-gated "s#^    if: github.ref == 'refs/heads/main'#    if: github.ref == 'refs/heads/dev'#"
    mutate extra-write-permission "s#^permissions:#permissions: write-all#"
    mutate build-job-writes "s#^  build:#  build:\n    permissions: write-all#"
    mutate no-id-token "s#id-token: write#id-token: read#"
    mutate no-pages-write "s#pages: write#pages: read#"
    mutate jobs-not-build-deploy-docs-check "/^  deploy:/,\$d"
    mutate jobs-not-build-deploy-docs-check "s#^  deploy:#  publish:#"
    mutate jobs-not-build-deploy-docs-check "s#^  docs-check:#  docs:#"
    mutate deploy-not-needs-docs-check "s#needs: \[build, docs-check\]#needs: build#"
    mutate deploy-not-needs-docs-check "s#needs: \[build, docs-check\]#needs: [build, other]#"
    mutate docs-check-not-called "/^  docs-check:/,/^  deploy:/s#\./\.github/workflows/docs-check\.yml#./.github/workflows/other.yml#"
    mutate docs-check-not-called "/^  docs-check:/,/^  deploy:/s#^    uses:#    if: false\n    uses:#"
    mutate docs-check-not-called "/^  docs-check:/,/^  deploy:/s#^    uses:#    secrets: inherit\n    uses:#"
    mutate docs-check-not-called "/^  docs-check:/,/^  deploy:/s#^    uses:#    with:\n      x: y\n    uses:#"
    mutate docs-check-not-called "/^  docs-check:/,/^  deploy:/s#^      packages: read#      packages: read\n      issues: write#"
    mutate deploy-status-function "s#^    if: github.ref == 'refs/heads/main'\$#    if: \${{ always() \&\& github.ref == 'refs/heads/main' }}#"
    mutate deploy-not-main-gated "s#^    if: github.ref == 'refs/heads/main'\$#    if: \${{ always() \&\& github.ref == 'refs/heads/main' }}#"
    mutate dispatch-inputs "s#^  workflow_dispatch:#  workflow_dispatch:\n    inputs:\n      skip:\n        type: boolean#"
    mutate checkout-persists-credentials "s#persist-credentials: false#persist-credentials: true#"
    mutate checkout-persists-credentials "/persist-credentials: false/d"
    mutate no-npm-ci "s#npm ci#npm install#"
    mutate no-working-directory-site "s#working-directory: site#working-directory: .#"
    mutate no-working-directory-site "/working-directory: site/d"
    mutate upload-before-build "s#^    steps:#    steps:\n      - uses: actions/upload-pages-artifact@v5\n        with:\n          path: site/dist#"
    mutate deploy-job-runs-repo-code "s#^      - id: deployment#      - uses: actions/checkout@v7\n      - id: deployment#"
    mutate deploy-job-runs-repo-code "s#^      - id: deployment#      - run: npm ci\n      - id: deployment#"
fi

CI_WF="${CI_YML:-$ROOT/.github/workflows/ci.yml}"
GATE=doc-invariants__docs-links

check_ci() {
    local f="$1" s quick gstep on_block g_line st_line
    [ -f "$f" ] || { echo "ci-workflow-missing"; return; }
    s=$(strip_comments "$f")
    on_block=$(awk '/^on:/{f=1;next} /^[^[:space:]]/{f=0} f' <<< "$s")
    grep -qE '^  pull_request:' <<< "$on_block" || echo "ci-no-pull-request"
    grep -qE '^[[:space:]]+paths(-ignore)?:' <<< "$on_block" && echo "ci-trigger-path-filter"
    quick=$(job_of ci-quick <<< "$s")
    grep -qE '^    if: \$\{\{ !cancelled\(\) \}\}$' <<< "$quick" || echo "ci-quick-job-gated"
    gstep=$(step_of "id: $GATE\\n" <<< "$quick")
    [ -n "$gstep" ] || { echo "no-docs-links-step"; return; }
    grep -qE '^        if: \$\{\{ !cancelled\(\) \}\}$' <<< "$gstep" || echo "docs-links-step-gated"
    grep -qE 'continue-on-error' <<< "$gstep" && echo "docs-links-step-soft"
    grep -qE '^          PR_BASE_SHA: \$\{\{ github\.event\.pull_request\.base\.sha \}\}$' <<< "$gstep" || echo "docs-links-no-base"
    grep -qE "contains\\(fromJSON\\('\\[\"success\",\"skipped\"\\]'\\), steps\\.$GATE\\.outcome\\)" <<< "$(grep -E '^      doc-invariants: ' <<< "$quick")" || echo "docs-links-not-in-group-output"
    g_line=$(grep -nE "id: $GATE\$" <<< "$quick" | head -1 | cut -d: -f1)
    st_line=$(grep -nE 'id: doc-invariants__stage$' <<< "$quick" | head -1 | cut -d: -f1)
    if [ -z "$st_line" ] || [ "$g_line" -gt "$st_line" ]; then echo "docs-links-after-orphan-checkout"; fi
}

gate_script() {
    job_of ci-quick < "$CI_WF" | step_of "id: $GATE\\n" |
        awk '/^        run: \|$/ { r = 1; next } r && /^          / { print substr($0, 11); next } r && /^[[:space:]]*$/ { print ""; next } { r = 0 }'
}

got=$(check_ci "$CI_WF")
if [ -z "$got" ]; then ok "ci.yml runs the docs link check on a pull request"; else bad "ci.yml violates: ${got//$'\n'/ }"; fi

ctmp=$(mktemp -d -t pages-ci.XXXXXX) || exit 1
trap 'rm -rf "$ctmp" "${tmp:-}"' EXIT
ci_mutate() {
    sed -e "$2" "$CI_WF" > "$ctmp/ci.yml"
    out=$(check_ci "$ctmp/ci.yml")
    if grep -qx "$1" <<< "$out"; then ok "control: $1 detected"; else bad "control: $1 NOT detected"; fi
}
ci_mutate ci-no-pull-request "s#^  pull_request:#  pull_request_x:#"
ci_mutate ci-trigger-path-filter "s#^  pull_request:#  pull_request:\n    paths-ignore: ['docs/**']#"
ci_mutate ci-quick-job-gated "/^  ci-quick:/,/^    steps:/s#^    if: .*#    if: \${{ github.event_name != 'pull_request' }}#"
ci_mutate no-docs-links-step "s#id: $GATE\$#id: doc-invariants__other#"
ci_mutate docs-links-step-gated "/id: $GATE\$/,/run:/s#if: .*#if: \${{ !cancelled() \&\& github.event_name != 'pull_request' }}#"
ci_mutate docs-links-step-soft "s#id: $GATE\$#id: $GATE\n        continue-on-error: true#"
ci_mutate docs-links-no-base "/id: $GATE\$/,/run:/s#PR_BASE_SHA:#OTHER_SHA:#"
ci_mutate docs-links-not-in-group-output "s#steps\.$GATE\.outcome#steps.x.outcome#"
ci_mutate docs-links-after-orphan-checkout "s#id: doc-invariants__stage\$#id: doc-invariants__x#"

script=$(gate_script)
fx="$ctmp/repo"
mkdir -p "$fx/docs" "$fx/site" "$fx/scripts/docs-site" "$ctmp/bin" || exit 1
cp "$ROOT/scripts/docs-site/check-built-links.mjs" "$fx/scripts/docs-site/" || exit 1
cat > "$ctmp/bin/npm" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$NPM_LOG"
if [ "$*" = "run build" ]; then
    mkdir -p dist && cp ../docs/page.html dist/index.html
    [ -z "${NPM_BUILD_FAILS:-}" ] || exit 7
fi
STUB
chmod +x "$ctmp/bin/npm"
fxgit() { git -C "$fx" -c user.name=ctl -c user.email=ctl@example.invalid -c core.hooksPath=/dev/null -c commit.gpgsign=false "$@"; }
git init -q "$fx" || exit 1
echo '<a href="/Himmel/">home</a>' > "$fx/docs/page.html"
printf 'site/dist/\n' > "$fx/.gitignore"
{ fxgit add -A && fxgit commit -qm base; } || exit 1
base_sha=$(fxgit rev-parse HEAD) || exit 1

gate_run() {
    fxgit checkout -q -B "$1" "$base_sha" || exit 1
    mkdir -p "$fx/$(dirname "$2")" || exit 1
    echo "$3" >> "$fx/$2"
    { fxgit add -A && fxgit commit -qm "$1"; } || exit 1
    rm -rf "$fx/site/dist"
    : > "$ctmp/npm.log"
    gate_out=$(cd "$fx" && PATH="$ctmp/bin:$PATH" NPM_LOG="$ctmp/npm.log" NPM_BUILD_FAILS="${5:-}" PR_BASE_SHA="$4" bash -e -c "$script" 2>&1)
    gate_rc=$?
}
if [ -z "$script" ]; then
    bad "the $GATE step has no run block to exercise"
else
    dead_link='<a href="/Himmel/no-such/">x</a>'
    gate_run dead docs/page.html "$dead_link" "$base_sha"
    if [ "$gate_rc" -ne 0 ] && grep -qF 'index.html: dead route /Himmel/no-such/' <<< "$gate_out"; then ok "a docs PR with a dead local link fails and names page and target"; else bad "a docs PR with a dead link: rc=$gate_rc out: $gate_out"; fi
    if [ "$(tr '\n' ';' < "$ctmp/npm.log")" = "ci --ignore-scripts;run build;" ]; then ok "the gate installs without lifecycle scripts, then builds"; else bad "npm calls: $(tr '\n' ';' < "$ctmp/npm.log")"; fi
    gate_run live docs/page.html '<a href="/Himmel/">again</a>' "$base_sha"
    if [ "$gate_rc" -eq 0 ] && [ -s "$ctmp/npm.log" ]; then ok "a docs PR with live links builds and passes"; else bad "a clean docs PR: rc=$gate_rc out: $gate_out"; fi
    for p in site/x.mjs scripts/docs-site/x.mjs $'docs/caf\xc3\xa9.md'; do
        gate_run in-scope "$p" x "$base_sha"
        if [ "$gate_rc" -eq 0 ] && [ -s "$ctmp/npm.log" ]; then ok "a diff of $p builds"; else bad "a diff of $p: rc=$gate_rc out: $gate_out"; fi
    done
    gate_run other scripts/other.sh x "$base_sha"
    if [ "$gate_rc" -eq 0 ] && [ ! -s "$ctmp/npm.log" ]; then ok "a diff with no docs, site or docs-site path skips the build"; else bad "an unrelated diff: rc=$gate_rc npm: $(cat "$ctmp/npm.log") out: $gate_out"; fi
    gate_run unreadable docs/page.html "$dead_link" 0000000000000000000000000000000000000000
    if [ "$gate_rc" -ne 0 ] && grep -qF 'dead route /Himmel/no-such/' <<< "$gate_out"; then ok "an unreadable base still builds and checks links (fail closed)"; else bad "an unreadable base: rc=$gate_rc out: $gate_out"; fi
    gate_run nobase docs/page.html "$dead_link" ""
    if [ "$gate_rc" -ne 0 ] && grep -qF 'dead route /Himmel/no-such/' <<< "$gate_out"; then ok "a run with no PR base (cron, dispatch) builds and checks links"; else bad "a no-base run: rc=$gate_rc out: $gate_out"; fi
    for b in 0000000000000000000000000000000000000000 ""; do
        gate_run fallback scripts/other.sh x "$b"
        if [ "$gate_rc" -eq 0 ] && grep -qx 'run build' "$ctmp/npm.log"; then ok "an unrelated diff with base '$b' still builds"; else bad "an unrelated diff with base '$b': rc=$gate_rc out: $gate_out"; fi
    done
    gate_run buildfail docs/page.html x "$base_sha" 1
    if [ "$gate_rc" -eq 7 ]; then ok "a failing site build fails the gate with npm's status"; else bad "a failing build: rc=$gate_rc out: $gate_out"; fi
fi

[ "$fails" -eq 0 ] && { echo "all passed"; exit 0; }
echo "$fails failed" >&2; exit 1
