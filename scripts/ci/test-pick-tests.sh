#!/usr/bin/env bash
# selector: tree-scan
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
repo=$(cd "$here/../.." && pwd)
pick="$here/pick-tests.sh"
fx=$(mktemp -d -t pick-tests.XXXXXX) || exit 1
trap 'rm -rf "$fx"' EXIT
failures=0
unset PICK_TREE PICK_TABLE PICK_BASE
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures + 1)); }
mk() { mkdir -p "$fx/$(dirname "$1")"; : > "$fx/$1"; }

git -C "$fx" init -q
for f in scripts/a/run.sh scripts/a/test-run.sh scripts/a/tests/test-run-extra.sh scripts/a/test-runner.sh \
    scripts/b/test-run.sh scripts/pkg/package.json scripts/pkg/src/x.ts scripts/pkg/src/x.test.ts \
    core/go.mod core/main.go root.sh test-root.sh sync.v2.sh test-sync-v2.sh test-café.sh scripts/lib/shared.sh scripts/h/test-shared-user.sh docs/note.md; do mk "$f"; done
printf '^scripts/lib/shared\\.sh$\tscripts/h/test-shared*.sh\n' > "$fx/table.tsv"
git -C "$fx" add -A

run() { ( cd "$fx" && PICK_TABLE="$fx/table.tsv" bash "$pick" "$@" 2>"$fx/err" | cut -f 1 | LC_ALL=C sort | tr '\n' ' ' ); }
is() {
    local label="$1" want="$2" got
    shift 2
    if got=$(run "$@") && [ "$got" = "$want" ]; then pass "$label"; else fail "$label: want '$want' got '$got'"; fi
}

is "a script picks the tests that hold its name, in its folder and tests/" \
    "scripts/a/test-run.sh scripts/a/tests/test-run-extra.sh " scripts/a/run.sh
is "a script at the root picks the test beside it" "test-root.sh " root.sh
is "a dot in a script name is no wildcard" "" sync.v2.sh
is "a test with a non-ASCII name picks itself" "test-café.sh " test-café.sh
is "a changed test picks itself" "scripts/a/test-runner.sh " scripts/a/test-runner.sh
is "a deleted test picks nothing" "" scripts/a/test-gone.sh
is "a package file picks the package once, its JS test not apart" \
    "package:scripts/pkg " scripts/pkg/src/x.ts scripts/pkg/src/x.test.ts
is "go code picks go test for its module" "go:core " core/main.go
is "the table reaches what a name does not" "scripts/h/test-shared-user.sh " scripts/lib/shared.sh
mk scripts/ui/public/app.js; mk scripts/ui/tests/x.test.ts; mk scripts/ui/tests/node.test.mjs; mk scripts/ui/README.md
echo scripts/ui/public/app.js | tee "$fx/scripts/ui/tests/x.test.ts" > "$fx/scripts/ui/tests/node.test.mjs"
git -C "$fx" add -A
printf '^scripts/ui/\tbun:scripts/ui\n' >> "$fx/table.tsv"
is "a program in a folder of Bun tests picks the folder, and its .mjs reader, which that run may leave out" "bun:scripts/ui scripts/ui/tests/node.test.mjs " scripts/ui/public/app.js
is "a changed test there picks itself alone" "scripts/ui/tests/x.test.ts " scripts/ui/tests/x.test.ts
is "both together pick the folder and the test, which the check before the upload runs alone" "bun:scripts/ui scripts/ui/tests/node.test.mjs scripts/ui/tests/x.test.ts " scripts/ui/tests/x.test.ts scripts/ui/public/app.js
is "a README there starts nothing" "" scripts/ui/README.md
is "a file no rule reaches picks nothing" "" docs/note.md
if grep -qxF 'no test of its own: docs/note.md' "$fx/err"; then pass "and is named"; else fail "unreached file not named"; fi

mk scripts/a/fixtures/test-made-up.mjs; mkdir -p "$fx/scripts/ci"; git -C "$fx" add -A
is "a file named like a test is picked" "scripts/a/fixtures/test-made-up.mjs " scripts/a/fixtures/test-made-up.mjs
printf 'scripts/a/fixtures/test-made-up.mjs\tfixture\nscripts/a/test-run.sh\thelper\n' > "$fx/scripts/ci/non-test-files.txt"
git -C "$fx" add -A
is "a name on the list of non-tests is never picked" "" scripts/a/fixtures/test-made-up.mjs
is "not beside a changed script either" "scripts/a/tests/test-run-extra.sh " scripts/a/run.sh
tree=$(git -C "$fx" write-tree)
if got=$(cd "$fx" && PICK_TREE="$tree" PICK_TABLE="$fx/table.tsv" bash "$pick" scripts/a/fixtures/test-made-up.mjs 2>/dev/null) && [ -z "$got" ]; then pass "nor in a named tree"; else fail "a named tree picked '$got'"; fi
mk scripts/p/data.txt; mk scripts/p/test-long.sh; mk scripts/p/test-other.sh
start() { printf "%s \"\$(dirname \"\$0\")/%s.sh\"%s\n" "$2" "$3" "${4:-}" > "$fx/scripts/$1"; }
start p/test-long-b.sh "exec bash" test-long " --part b"; start p/test-long-c.sh . test-long; start p/test-long-d.sh "exec bash" test-long-c " two"
start a/test-long-b.sh "exec bash" test-long " --part b"; start p/test-other-b.sh "exec bash" test-other " --part b"; start p/test-borrows.sh . test-long
printf '^scripts/p/data\\.txt$\tscripts/p/test-long.sh\n' >> "$fx/table.tsv"
git -C "$fx" add -A
all="scripts/p/test-long-b.sh scripts/p/test-long-c.sh scripts/p/test-long-d.sh scripts/p/test-long.sh "
is "a picked test brings its parts, and nothing else that loads it or has such a name" "$all" scripts/p/data.txt
is "a part that is picked already comes once" "$all" scripts/p/data.txt scripts/p/test-long-b.sh
is "a part alone does not bring the others" "scripts/p/test-long-b.sh " scripts/p/test-long-b.sh
tree=$(git -C "$fx" write-tree)
if got=$(cd "$fx" && PICK_TREE="$tree" PICK_TABLE="$fx/table.tsv" bash "$pick" scripts/p/data.txt 2>/dev/null | cut -f1 | LC_ALL=C sort | tr '\n' ' ') && [ "$got" = "$all" ]; then pass "a named tree brings them too"; else fail "a named tree picked '$got'"; fi

printf '^scripts/.*\\.sh$\tscripts/h/test-shared-user.sh\twide\n^scripts/pkg$\tno-test-command\n' > "$fx/table.tsv"
is "a wide row still adds its suite" "scripts/h/test-shared-user.sh " scripts/lib/shared.sh
if grep -qxF 'no test of its own: scripts/lib/shared.sh' "$fx/err"; then pass "and does not count as a test of the file"; else fail "a wide row hid an unreached file"; fi
is "a package without a test command is no package" "scripts/h/test-shared-user.sh scripts/pkg/src/x.test.ts " scripts/pkg/src/x.sh scripts/pkg/src/x.ts

absent=zz-no-such-program.sh
( cd "$repo/scripts" && bash "$pick" "scripts/lib/$absent" > /dev/null 2> "$fx/err" )
if grep -qxF "no test of its own: scripts/lib/$absent" "$fx/err"; then pass "the shipped table names a script with no test, from a subfolder too"; else fail "shipped table hides an unreached script"; fi
( cd "$repo/scripts" && bash "$pick" scripts/ci/run-shell-tests.sh 2> "$fx/err" ) > "$fx/out"
if grep -q '^scripts/ci/test-run-shell-tests\.sh' "$fx/out"; then pass "picks from a subfolder"; else fail "nothing picked from a subfolder"; fi
if grep -qxF $'scripts/ci/test-pick-tests.sh\tnames scripts/ci/run-shell-tests.sh' "$fx/out"; then pass "finds readers from a subfolder"; else fail "missed a reader from a subfolder"; fi
for f in cr-scores cr-tune standards-cadence install-cr-gate set-impl-family single-family known-findings; do
    for d in handover cr; do
        ( cd "$repo" && bash "$pick" "scripts/$d/$f.sh" 2>/dev/null ) > "$fx/out"
        if grep -q $'^scripts/cr/test-pr-check-run\.sh	' "$fx/out"; then pass "scripts/$d/$f.sh picks the test of the review run"; else fail "scripts/$d/$f.sh misses the test of the review run"; fi
    done
done

printf '^docs/note\\.md$\tscripts/h/test-gone.sh\n' > "$fx/table.tsv"
is "a row whose suite is gone picks nothing" "" docs/note.md
if grep -qxF 'no test of its own: docs/note.md' "$fx/err"; then pass "and the file is named"; else fail "a row with no suite hid an unreached file"; fi

for f in docs/page.md docs/test-local.py docs/test/a.spec.ts docs/tests/test_reader.js scripts/b/test-ref.sh scripts/b/test-prefix.sh scripts/b/test-part.sh scripts/pkg/other.test.mjs README.md; do mk "$f"; done
echo 'docs/page.md old/gone.sh README.md scripts/a/test-runner.sh scripts/a/test-run.sh' > "$fx/scripts/b/test-ref.sh"
echo "\"\$ROOT/docs/page.md\" ../old/gone.sh \"\$repo\"/data/set.json" > "$fx/scripts/b/test-prefix.sh"
echo 'docs/page.md.bak xdocs/page.md docs/page.mdx docs/pageXmd page.md' > "$fx/scripts/b/test-part.sh"
for f in docs/test-local.py docs/test/a.spec.ts docs/tests/test_reader.js; do echo page.md > "$fx/$f"; done
echo docs/page.md > "$fx/scripts/a/fixtures/test-reader.mjs"
echo docs/page.md > "$fx/scripts/a/test-run.sh"
echo README.md > "$fx/test-root.sh"
echo data/set.json > "$fx/scripts/pkg/other.test.mjs"
git -C "$fx" add -A
is "a page picks whole paths anywhere and bare names only nearby, skipping fixtures and helpers" \
    "docs/test-local.py docs/test/a.spec.ts docs/tests/test_reader.js scripts/b/test-prefix.sh scripts/b/test-ref.sh " docs/page.md
if [ ! -s "$fx/err" ]; then pass "a named page has a test of its own"; else fail "the named page was missed: $(cat "$fx/err")"; fi
is "a deleted file still picks its readers" "scripts/b/test-prefix.sh scripts/b/test-ref.sh " old/gone.sh
is "a root file picks only nearby readers" "test-root.sh " README.md
is "a changed test does not start its readers" "scripts/a/test-runner.sh " scripts/a/test-runner.sh
is "a helper named like a test still starts its readers" "scripts/b/test-ref.sh " scripts/a/test-run.sh
is "a package picked later already runs its reader" "package:scripts/pkg scripts/b/test-prefix.sh " data/set.json scripts/pkg/src/x.ts
tree=$(git -C "$fx" write-tree)
: > "$fx/scripts/pkg/other.test.mjs"
is "the checkout supplies the text by default" "scripts/b/test-prefix.sh " data/set.json
if got=$(cd "$fx" && PICK_TREE="$tree" PICK_TABLE="$fx/table.tsv" bash "$pick" data/set.json) &&
    [ "$got" = $'scripts/b/test-prefix.sh\tnames data/set.json\npackage:scripts/pkg\tnames data/set.json' ]; then pass "the named tree supplies the text and the reason, and a reader inside a package picks the package"; else fail "named tree gave '$got'"; fi
{ cat "$fx/table.tsv"; printf '^data/last\.txt$\tscripts/b/test-ref.sh'; } > "$fx/open-end.tsv"
if [ "$(cd "$fx" && PICK_TABLE="$fx/open-end.tsv" bash "$pick" data/last.txt 2> /dev/null | cut -f1)" = scripts/b/test-ref.sh ]; then
    pass "a last table row without a line end still counts"
else
    fail "a last table row without a line end is lost"
fi
if (cd "$fx" && PICK_TABLE="$fx" bash "$pick" data/set.json) > /dev/null 2>&1; then fail "a table that cannot be read went green"; else pass "a table that cannot be read stops the pick"; fi
cat > "$fx/no-grep" <<'STUB'
git() { case " $* " in *" grep "*) return 2 ;; *) command git "$@" ;; esac; }
STUB
if BASH_ENV="$fx/no-grep" run docs/page.md > /dev/null; then fail "a failed search went green"; else pass "a failed search stops the pick"; fi

mkdir -p "$fx/copy/scripts/ci" "$fx/copy/.github/workflows"
cp "$pick" "$here/pick-tests.tsv" "$here/tree-invariant-suites.txt" "$fx/copy/scripts/ci/"
if (cd "$fx" && bash copy/scripts/ci/pick-tests.sh docs/page.md) > /dev/null 2>&1; then fail "a missing list of slow tree suites went green"; else pass "a missing list of slow tree suites stops the pick"; fi
grep -v '^ *scripts/' "$repo/.github/workflows/main-tree-checks.yml" > "$fx/copy/.github/workflows/main-tree-checks.yml"
if (cd "$fx" && bash copy/scripts/ci/pick-tests.sh docs/page.md) > /dev/null 2>&1; then fail "an empty list of slow tree suites went green"; else pass "an empty list of slow tree suites stops the pick"; fi

missing=""
tree=$'\n'$(git -C "$repo" ls-files)$'\n'
while IFS=$'\t' read -r pattern targets _; do
    case "$pattern" in '' | '#'*) continue ;; esac
    read -r -a want <<< "$targets"
    for t in "${want[@]}"; do
        case "$t" in
            no-test-command | package:* | go:* | *'*'*) continue ;;
            bun:*)
                grep -qF -- "run-bun-tests.sh ${t#bun:} ${t#bun:} " "$repo/.github/workflows/ci.yml" || missing="$missing $t(the full run does not start it so)"
                case "$tree" in *$'\n'"${t#bun:}/"*.test.ts$'\n'* | *$'\n'"${t#bun:}/"*.test.mjs$'\n'*) ;; *) missing="$missing $t" ;; esac
                continue ;;
        esac
        case "$tree" in *$'\n'"$t"$'\n'*) ;; *) missing="$missing $t" ;; esac
    done
done < "$here/pick-tests.tsv"
while read -r program folder; do
    if (cd "$repo" && bash "$pick" "$program" 2> /dev/null) | cut -f1 | grep -xF "bun:$folder" > /dev/null; then pass "$program starts the Bun tests of its folder"; else fail "$program starts no Bun test"; fi
done << 'ROWS'
scripts/config-ui/public/app.js scripts/config-ui
scripts/config-ui/agui-web/src/poll.ts scripts/config-ui
scripts/telegram/run.ts scripts/telegram
scripts/telegram/run-prompt.md scripts/telegram
ROWS
while read -r path wants; do
    got=$(cd "$repo" && bash "$pick" "$path" 2> /dev/null | cut -f1)
    for want in $wants; do
        if grep -qxF "$want" <<< "$got"; then pass "$path starts $want"; else fail "$path does not start $want"; fi
    done
done << 'ROWS'
.gitleaks.toml scripts/ci/test-check-packed-files.sh
.claude/settings.json scripts/guardrails/test-hook-probe.sh
.claude/settings.json go:core
scripts/hooks/run-hook-with-bash.js go:core
scripts/lint/staticcheck/go.mod go:controlplane
scripts/lint/gohygiene/main.go go:core
.claude/agents/auditor.md scripts/test-agent-web-tools.sh
scripts/himmel/phase/live scripts/himmel/test-phase-twice.sh
scripts/handover/platform-dropped.re scripts/himmel/test-runtime-release-pack.sh
VERSION scripts/himmel/test-runtime-release-pack.sh
marketplace/plugins/himmel-ops/hooks/peer-marker.mjs scripts/himmel/test-runtime-release-pack.sh
scripts/hooks/initiative-runbook.md scripts/hooks/test-inject-initiative.sh
scripts/lib/provenance-read.sh scripts/test-uninstall-provenance.sh
scripts/cr/test-impacted-suites.sh scripts/cr/test-impacted-suites-b.sh
scripts/evidence/drivers/himmel/14349.sh scripts/evidence/test-driver-key-store.sh
scripts/config-ui/public/app.js scripts/evidence/test-driver-key-store.sh
scripts/config-ui/tests/fixtures/agui/happy-path.jsonl scripts/evidence/test-driver-key-store.sh
scripts/docs/check-llms-links.sh scripts/ci/test-protected-limits.sh
scripts/jira/src/release/chief-thread.ts scripts/cr/test-cr-guarded-closure.sh
scripts/luna/qmd-reindex.sh scripts/cr/test-cr-guarded-closure.sh
scripts/jira/src/client.ts scripts/handover/chief-kit/test-proof-transition.py
scripts/jira/src/commands/transition.ts scripts/ci/test-pr-plan.sh
scripts/jira/src/commands/release.test.ts scripts/ci/test-pr-plan.sh
scripts/himmel-run/src/gc.ts scripts/ci/test-pr-plan.sh
plugins/himmel-gh/lib/repo-context-cli.mjs scripts/ci/test-pr-plan.sh
plugins/himmel-jira/lib/check-env.mjs scripts/ci/test-pr-plan.sh
marketplace/plugins/luna-mcp/scripts/land-merge.sh scripts/ci/test-pr-plan.sh
scripts/himmel-run/bin/himmel-run scripts/ci/test-pr-plan.sh
scripts/jira/src/jira-destination.d.mts scripts/ci/test-pr-plan.sh
marketplace/plugins/luna-mcp/.claude-plugin/plugin.json scripts/ci/test-pr-plan.sh
scripts/jira/reconcile-config.json scripts/ci/test-pr-plan.sh
scripts/ci/pick-tests.tsv scripts/cr/test-pr-check-prepublish.sh
scripts/ci/test-bun-subfolder-home.sh scripts/ci/test-impacted-selection.sh
scripts/handover/chief-kit/vm-runner.sh scripts/lib/test-chokepoint-seam-guard.sh
scripts/codex/codex-profiles.sh scripts/lib/test-chokepoint-seam-guard.sh
.claude/commands/cr-learnings-refresh.md scripts/agents-md/test-skills.sh
.agents/skills/cr-learnings-refresh/SKILL.md scripts/agents-md/test-skills.sh
.claude/commands/morning-report.md scripts/eval/routing/test-score.sh
.claude/skills/zz-gone/SKILL.md scripts/eval/routing/test-score.sh
.claude/agents/judge.md scripts/eval/routing/test-score.sh
marketplace/plugins/himmel-ops/commands/zz-gone.md scripts/eval/routing/test-score.sh
marketplace/plugins/himmel-ops/skills/vm/SKILL.md scripts/eval/routing/test-score.sh
scripts/eval/routing/cases/open.jsonl scripts/eval/routing/test-score.sh
marketplace/plugins/himmel-ops/.claude-plugin/plugin.json scripts/eval/routing/test-score.sh
scripts/t3/test-antigravity-design-manifest.sh scripts/agents-md/test-skills.sh
scripts/ci/test-pick-tests.sh scripts/ci/test-check-double-start.sh
scripts/hooks/run-hook-with-bash.test.mjs scripts/ci/test-check-double-start.sh
scripts/lint/shell-lint-baseline.tsv scripts/luna/test-post-merge-refresh.sh
scripts/hooks/test-block-destructive-commands-c.sh scripts/ci/test-corpus-sandbox.sh
scripts/hooks/zz-new-hook.sh scripts/hooks/test-crlf-boundary.sh scripts/hooks/test-hook-jq-no-user-library.sh
scripts/hooks/lib/zz-new-lib.sh scripts/hooks/test-crlf-boundary.sh scripts/hooks/test-hook-jq-no-user-library.sh
scripts/hooks/block-read-secrets.sh scripts/hooks/bench-hook-stack.test.mjs
scripts/hooks/stop-queue.mjs scripts/hooks/bench-hook-stack.test.mjs scripts/hooks/test-hook-jq-no-user-library.sh
scripts/hooks/lib/harness-tool-translate.js scripts/hooks/test-hook-jq-no-user-library.sh
scripts/himmel/phase-entry.sh scripts/hooks/bench-hook-stack.test.mjs scripts/hooks/test-hook-jq-no-user-library.sh
scripts/observability/session-run-hook.ts scripts/hooks/bench-hook-stack.test.mjs
scripts/lib/detach.sh scripts/hooks/bench-hook-stack.test.mjs scripts/hooks/test-hook-jq-no-user-library.sh
marketplace/plugins/himmel-ops/hooks/zz-new-hook.sh scripts/hooks/test-hook-jq-no-user-library.sh
marketplace/plugins/himmel-ops/hooks/peer-taint-gate.sh scripts/hooks/bench-hook-stack.test.mjs
marketplace/plugins/himmel-ops/hooks/lib/himmel-scope.sh scripts/hooks/bench-hook-stack.test.mjs
marketplace/plugins/himmel-ops/hooks/peer-marker.mjs scripts/hooks/test-hook-jq-no-user-library.sh
scripts/cr/pr-check-prepublish.sh scripts/hooks/test-hook-jq-no-user-library.sh
scripts/guardrails/mcp-policy.json scripts/hooks/test-hook-jq-no-user-library.sh
scripts/guardrails/egress-matrix.json scripts/hooks/test-hook-jq-no-user-library.sh
marketplace/plugins/obsidian-triage/tools/requirements-scrapling.txt marketplace/plugins/obsidian-triage/tests/test-requirements-resolve.sh
marketplace/plugins/obsidian-triage/tools/requirements-whisper-cuda.txt marketplace/plugins/obsidian-triage/tests/test-requirements-resolve.sh
scripts/eval/qmd-quality/golden/himmel.jsonl scripts/eval/qmd-quality/test-qmd-quality.sh
docs/internals/zz-removed-page.md scripts/eval/qmd-quality/test-qmd-quality.sh
scripts/state/alerts.mjs scripts/cleanup/test-retire-map-jobs.sh
docs/internals/lane-calibration.md scripts/models/test-wording-sites.sh scripts/models/test-check-wording-sites.sh
docs/launchers.md scripts/models/test-wording-sites.sh
scripts/models/wording-sites.json scripts/models/test-wording-sites.sh
LICENSE scripts/handover/test-workflow-chain-e2e.sh scripts/testing/test-flow-commit-push.sh
.github/workflows/test-record.yml scripts/ci/test-ci-container-jobs.sh scripts/config-ui/tests/status-flow-list.test.ts
.github/workflows/zz-new-workflow.yml scripts/ci/test-ci-container-jobs.sh scripts/ci/test-ci-gate.sh scripts/ci/test-ci-main-cron.sh scripts/ci/test-workflow-red-workflow.sh scripts/ci/test-jira-live-workflow.sh scripts/ci/test-model-nightly-workflow.sh scripts/ci/test-check-run-timelines.sh scripts/ci/test-ship-gate-Judge-and-settle.sh scripts/upstreams/test-ci-tool-pins.sh scripts/handover/chief-kit/test-tick-fields-late-holds.sh
.github/workflows/zz-new-workflow.yaml scripts/upstreams/test-ci-tool-pins.sh
ROWS
while read -r path avoids; do
    got=$(cd "$repo" && bash "$pick" "$path" 2> /dev/null | cut -f1)
    for avoid in $avoids; do
        if grep -qxF "$avoid" <<< "$got"; then fail "$path should not start $avoid"; else pass "$path does not start $avoid"; fi
    done
done << 'ROWS'
scripts/hooks/test-crlf-boundary.sh scripts/hooks/bench-hook-stack.test.mjs scripts/hooks/test-hook-jq-no-user-library.sh
scripts/hooks/lib/test-path-forms.sh scripts/hooks/test-crlf-boundary.sh scripts/hooks/test-hook-jq-no-user-library.sh
scripts/hooks/run-hook-with-bash.test.mjs scripts/hooks/test-crlf-boundary.sh scripts/hooks/bench-hook-stack.test.mjs scripts/hooks/test-hook-jq-no-user-library.sh
scripts/hooks/lib-test-block-destructive.sh scripts/hooks/bench-hook-stack.test.mjs
LICENSE scripts/models/test-wording-sites.sh
docs/handover/zz-new-page.md scripts/handover/chief-kit/test-gen-briefs.sh
scripts/hooks/wire-plugin-hook-bash.mjs scripts/hooks/bench-hook-stack.test.mjs
scripts/hooks/zz-new-hook.sh scripts/hooks/bench-hook-stack.test.mjs
marketplace/plugins/himmel-ops/hooks/zz-new-hook.sh scripts/hooks/test-crlf-boundary.sh scripts/hooks/bench-hook-stack.test.mjs
marketplace/plugins/himmel-ops/hooks/peer-marker.mjs scripts/hooks/bench-hook-stack.test.mjs
marketplace/plugins/himmel-ops/hooks/test-block-agent-native-egress.sh scripts/hooks/test-crlf-boundary.sh scripts/hooks/bench-hook-stack.test.mjs scripts/hooks/test-hook-jq-no-user-library.sh
marketplace/plugins/himmel-guard/hooks/block-destructive-commands.sh scripts/hooks/test-crlf-boundary.sh scripts/hooks/bench-hook-stack.test.mjs scripts/hooks/test-hook-jq-no-user-library.sh
marketplace/plugins/obsidian-triage/tools/ensure-deps.sh scripts/hooks/test-hook-jq-no-user-library.sh
.codex/hooks.json scripts/hooks/bench-hook-stack.test.mjs
docs/setup/settings-template.json scripts/hooks/bench-hook-stack.test.mjs
scripts/lib/wire-pretooluse-hooks.sh scripts/hooks/bench-hook-stack.test.mjs
scripts/luna/pipeline-cadence.sh scripts/hooks/bench-hook-stack.test.mjs
scripts/jira/README.md scripts/ci/test-pr-plan.sh
site/src/styles/starlight-map.css scripts/docs/test-adoption-trail.sh
ROWS
sources=$(sed -n "s/.*read('\([^']*\)').*/\1/p" "$repo/site/src/trail/render.mjs"; git -C "$repo" ls-files site/src/trail)
if grep -qxF site/src/styles/tokens.css <<< "$sources"; then pass "the sources of the trail pages are read from their builder"; else fail "no sources of the trail pages found: $sources"; fi
while read -r path; do
    if (cd "$repo" && bash "$pick" "$path" 2> /dev/null) | cut -f1 | grep -xF scripts/docs/test-adoption-trail.sh > /dev/null; then pass "$path starts the test of the trail pages"; else fail "$path does not start the test of the trail pages"; fi
done <<< "$sources"
new_hook=scripts/hooks/picker-new-hook.sh
mkdir "$fx/objects" && cp "$(git -C "$repo" rev-parse --path-format=absolute --git-path index)" "$fx/index" || exit 2
in_copy() {
    (cd "$repo" && export GIT_INDEX_FILE="$fx/index" GIT_ALTERNATE_OBJECT_DIRECTORIES="$objects" GIT_OBJECT_DIRECTORY="$fx/objects" && "$@")
}
objects=$(git -C "$repo" rev-parse --path-format=absolute --git-path objects)
before=$(in_copy git write-tree) && blob=$(echo 'echo new' | in_copy git hash-object -w --stdin) &&
    in_copy git update-index --add --cacheinfo "100755,$blob,$new_hook" && after=$(in_copy git write-tree) || exit 2
in_copy git update-index --cacheinfo "120000,$blob,$new_hook" && linked=$(in_copy git write-tree) || exit 2
in_copy git update-index --force-remove "$new_hook" && in_copy git update-index --add --cacheinfo "100755,$blob,scripts/lib/picker-moved-hook.sh" &&
    renamed=$(in_copy git write-tree) || exit 2
starts_hook_suites() {
    local what=$1 base=$2 to=$3 want; shift 3
    got=$(in_copy env PICK_BASE="$base" PICK_TREE="$to" bash "$pick" "$@" 2> /dev/null | cut -f1)
    for want in scripts/hooks/bench-hook-stack.test.mjs scripts/hooks/test-hook-jq-no-user-library.sh; do
        if grep -qxF "$want" <<< "$got"; then pass "$what starts $want"; else fail "$what does not start $want"; fi
    done
}
starts_hook_suites "a new hook" "$before" "$after" "$new_hook"
starts_hook_suites "a deleted hook" "$after" "$before" "$new_hook"
starts_hook_suites "a hook turned into a link" "$after" "$linked" "$new_hook"
starts_hook_suites "a hook renamed out of the folder" "$after" "$renamed" "$new_hook" scripts/lib/picker-moved-hook.sh
got=$(in_copy env PICK_BASE="$after" PICK_TREE="$after" bash "$pick" "$new_hook" 2> /dev/null | cut -f1)
if [ -n "$got" ] && ! grep -qxF scripts/hooks/bench-hook-stack.test.mjs <<< "$got"; then pass "a changed hook is not taken for a new one"; else fail "a changed hook is taken for a new one: $got"; fi
if in_copy env PICK_BASE=no-such-base PICK_TREE="$after" bash "$pick" "$new_hook" > /dev/null 2>&1; then fail "an unknown base went green"; else pass "an unknown base stops the pick"; fi
reviewers=scripts/handover/critics.json by_move=", which reads the moved scripts/handover/critics.json"
blob=$(in_copy git rev-parse "$before:$reviewers") && in_copy git read-tree "$before" && in_copy git update-index --force-remove "$reviewers" &&
    in_copy git update-index --add --cacheinfo "100644,$blob,scripts/cr/critics.json" && moved_list=$(in_copy git write-tree) || exit 2
got=$(in_copy env PICK_WIDE=0 PICK_BASE="$before" PICK_TREE="$moved_list" bash "$pick" "$reviewers" scripts/cr/critics.json 2> /dev/null)
if grep -qF "$by_move" <<< "$got"; then pass "a moved file starts the tests around the programs that read it"; else fail "a moved $reviewers starts no test of a program that reads it"; fi
if grep -q '^scripts/handover/test-pr-merge\.sh	' <<< "$got"; then pass "and the one that turned main red"; else fail "a moved $reviewers does not start scripts/handover/test-pr-merge.sh"; fi
if [ -z "$(cut -f1 <<< "$got" | sort | uniq -d)" ]; then pass "and none twice"; else fail "picked twice: $(cut -f1 <<< "$got" | sort | uniq -d)"; fi
got=$(in_copy env PICK_WIDE=0 PICK_BASE="$moved_list" PICK_TREE="$moved_list" bash "$pick" scripts/cr/critics.json 2> /dev/null)
if [ -n "$got" ] && ! grep -qF ", which reads the moved " <<< "$got"; then pass "a changed file that stays in its place does not"; else fail "a file that stays in its place counts as moved: $got"; fi
long_test=scripts/cr/test-pr-check-offbox-b.sh times=scripts/ci/suite-durations.tsv scans_list=scripts/ci/final-check-scans.txt
in_copy git read-tree "$moved_list" && blob=$(in_copy git show "$before:$times" | awk -F'\t' -v OFS='\t' -v slow="$long_test" '$1 == slow { $2 = 490 } { print }' | in_copy git hash-object -w --stdin) &&
    in_copy git update-index --add --cacheinfo "100644,$blob,$times" && slower=$(in_copy git write-tree) || exit 2
got=$(in_copy env PICK_WIDE=0 PICK_TREE="$slower" bash "$pick" scripts/ci/run-shell-tests.sh 2> /dev/null | cut -f1)
if grep -qxF "$long_test" <<< "$got"; then pass "a test of 490 seconds that names the changed file starts"; else fail "a test of 490 seconds that names the changed file does not start"; fi
in_copy env PICK_WIDE=0 PICK_BASE="$before" PICK_TREE="$slower" bash "$pick" "$reviewers" scripts/cr/critics.json > "$fx/got" 2> "$fx/err"
left=$(sed -n "s|^runs only in the full run, [0-9]* s: \([^ ]*\) .*$by_move)\$|\1|p" "$fx/err")
if [ -n "$left" ] && ! cut -f1 "$fx/got" | grep -xF -f <(printf '%s\n' "$left") > /dev/null; then pass "a long test that only names a reader of a moved file is logged as left to the full run"; else fail "a long test around a moved file is not left out with a line: $left"; fi
blob=$(in_copy git show "$before:$scans_list" | awk -F'\t' -v OFS='\t' '!done && $2 == "long" && $3 ~ /^[0-9]+$/ { $3 = $3 "s"; done = 1 } { print }' | in_copy git hash-object -w --stdin) &&
    in_copy git update-index --add --cacheinfo "100644,$blob,$scans_list" && unreadable=$(in_copy git write-tree) || exit 2
if in_copy env PICK_WIDE=45 PICK_TREE="$unreadable" bash "$pick" LICENSE > /dev/null 2>&1; then fail "a scan with unreadable seconds is dropped without a word"; else pass "a scan with unreadable seconds stops the pick"; fi
while read -r path wants; do
    got=$(cd "$repo" && PICK_WIDE=0 bash "$pick" "$path" 2> "$fx/err" | cut -f1)
    for want in $wants; do
        if grep -qxF "$want" <<< "$got"; then pass "$path starts $want by its links"; else fail "$path does not start $want by its links"; fi
    done
done << 'ROWS'
scripts/ci/run-shell-tests.sh scripts/cr/test-pr-check-offbox.sh scripts/cr/test-pr-check-offbox-b.sh scripts/cr/test-pr-check-offbox-d.sh
scripts/lib/critics-config.sh scripts/handover/test-pr-merge.sh
scripts/lib/himmel-tmp.sh scripts/audits/test-dropped-work.sh scripts/audits/test-own-limits.sh
docs/setup/settings-template.json scripts/test-adopt.sh scripts/test-adopt-qmd-jira.sh scripts/test-adopt-user-luna.sh
docs/handover/worker-sections/succession.md scripts/handover/test-succession-docs.sh
scripts/himmelctl/lib/secret-store.js scripts/himmelctl/test/test-secret-store.sh
scripts/qa/model-registry.json scripts/qa/scorecard.test.mjs
ROWS

reads="$fx/reads"
mkdir -p "$reads/docs/pages" "$reads/docs/groups" "$reads/docs/outer" "$reads/docs/many" "$reads/scripts/lib" "$reads/scripts/t"
for f in docs/one.md docs/two.md docs/three.md docs/pages/a.txt docs/pages/b.txt docs/groups/c.txt docs/outer/d.txt top.cfg docs/rooted.md docs/handed.md docs/Plainfile scripts/lib/tool.py scripts/lib/other.py scripts/lib/inside.py; do : > "$reads/$f"; done
for i in $(seq 31); do : > "$reads/docs/many/$i.txt"; done
cat > "$reads/scripts/lib/where.sh" << 'TEXT'
LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TEXT
cat > "$reads/scripts/t/test-default.sh" << 'TEXT'
HERE="$(cd "$(dirname "$0")" && pwd)"
DOCS="${DOCS:-$HERE/../../docs}"
cat "$DOCS/one.md" "$DOCS/gone.md"
TEXT
cat > "$reads/scripts/t/test-list.sh" << 'TEXT'
root=$(git rev-parse --show-toplevel)
for page in two.md; do cat "$root/docs/$page"; done
cat "$root/docs/pages"/*.txt "$root/docs/groups/"*.txt $root/docs/outer/*.txt "$root/docs/many/"*.txt "$root"/*.cfg
TEXT
cat > "$reads/scripts/t/test-loaded.sh" << 'TEXT'
. "$(dirname "$0")/../lib/where.sh"
python3 "$LIB_DIR/tool.py"
TEXT
cat > "$reads/scripts/lib/pages.sh" << 'TEXT'
PAGES="$START/../../docs"
copy=$(sed 's,a,a,' <<< "$START")
TEXT
cat > "$reads/scripts/t/test-handed-over.sh" << 'TEXT'
START="$(cd "$(dirname "$0")" && pwd)"
. "$START/../lib/pages.sh"
cat "$PAGES/handed.md"
copy=$(mktemp -d -t copy.XXXXXX) || exit 1
echo > "$copy/c.txt"
TEXT
cat > "$reads/scripts/t/test-beside.sh" << 'TEXT'
TOOL="$(cd "$(dirname "$0")/.." && pwd)/lib/where.sh"
LIBS="$(dirname "$TOOL")"
python3 "$LIBS/other.py"
TEXT
cat > "$reads/scripts/t/test-rooted.sh" << 'TEXT'
ROOT="$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
DOCS="$ROOT/docs"
cat "$DOCS/rooted.md"
TEXT
cat > "$reads/scripts/t/test-inside.sh" << 'TEXT'
python3 - << 'CODE'
open(root + 'scripts/lib' + '/' + 'inside.py')
CODE
TEXT
cat > "$reads/scripts/t/test-thrown-away.sh" << 'TEXT'
copy=$(mktemp -d -t copy.XXXXXX) || exit 1
echo > "$copy/three.md"; echo > "$copy/pages/a.txt"
TEXT
git -C "$reads" init -q && git -C "$reads" add -A || exit 2
readers_of() { (cd "$reads" && python3 -I "$here/linked-tests.py" "" "" <<< "$1" | cut -f1 | tr '\n' ' '); }
while read -r path want; do
    got=$(readers_of "$path")
    if [ "$got" = "${want:+scripts/t/$want }" ]; then pass "a change to $path starts ${want:-nothing}"; else fail "a change to $path starts '$got' and not '$want'"; fi
done << 'ROWS'
docs/one.md test-default.sh
docs/gone.md test-default.sh
docs/two.md test-list.sh
docs/three.md
docs/pages/b.txt test-list.sh
docs/groups/c.txt test-list.sh
docs/outer/d.txt test-list.sh
top.cfg test-list.sh
docs/rooted.md test-rooted.sh
docs/handed.md test-handed-over.sh
docs/many/7.txt
scripts/lib/tool.py test-loaded.sh
scripts/lib/other.py test-beside.sh
scripts/lib/inside.py test-inside.sh
ROWS
mkdir -p "$reads/js/lib" "$reads/pack" "$reads/quiet" "$reads/scripts/ci"
printf '^quiet$\tno-test-command\n' > "$reads/scripts/ci/pick-tests.tsv"
echo "readFileSync('./data.json');" > "$reads/quiet/in.test.mjs"
echo "import { shared } from './rows.test.mjs';" > "$reads/js/second.test.mjs"
echo "import { rows } from './lib/rows.mjs';" > "$reads/js/rows.test.mjs"
printf "import './deeper';\nconst at = join(HERE, 'rows.json');\n" > "$reads/js/lib/rows.mjs"
echo "const common = new URL('../common.json', import.meta.url);" > "$reads/js/lib/deeper.ts"
echo "const other = join(HERE, 'alone.json');" > "$reads/js/lib/alone.mjs"
for f in js/common.json js/lib/rows.json js/lib/alone.json pack/package.json pack/data.json quiet/package.json quiet/data.json; do echo '{}' > "$reads/$f"; done
echo "readFileSync('data.json');" > "$reads/pack/in.test.mjs"
for i in $(seq 21); do echo "import './hub.mjs';" > "$reads/js/h$i.test.mjs"; done
echo > "$reads/js/hub.mjs"
git -C "$reads" add -A
while read -r path want; do
    got=$(readers_of "$path")
    if [ "$got" = "${want:+$want }" ]; then pass "a change to $path starts ${want:-no test by its imports}"; else fail "a change to $path starts '$got' and not '$want'"; fi
done << 'ROWS'
js/lib/rows.mjs js/rows.test.mjs js/second.test.mjs
js/lib/rows.json js/rows.test.mjs js/second.test.mjs
js/lib/deeper.ts js/rows.test.mjs js/second.test.mjs
js/common.json js/rows.test.mjs js/second.test.mjs
js/rows.test.mjs js/second.test.mjs
quiet/data.json quiet/in.test.mjs
js/lib/alone.json
js/hub.mjs
pack/data.json
ROWS
unclear() { (cd "$1" && python3 -I "$here/linked-tests.py" --unclear ""); }
if got=$(unclear "$reads") && [ -z "$got" ]; then pass "a test whose paths can be followed is not reported"; else fail "reported without a reason: $got"; fi
cat > "$reads/scripts/t/test-odd.sh" << 'TEXT'
HERE="$(cd "$(dirname "$0")" && pwd)"
odd=$(sed 's,/t$,,' <<< "$HERE")
further="$odd/lib"
cat "$odd/pages/a.txt" "$further/pages/b.txt" "$odd/two.md" "$odd/Plainfile" "$odd/top.cfg"
TEXT
git -C "$reads" add -A
want=$(printf 'scripts/t/test-odd.sh\t%s\t%s\n' "\$further/pages/b.txt" docs/pages/b.txt "\$odd/Plainfile" docs/Plainfile "\$odd/pages/a.txt" docs/pages/a.txt "\$odd/top.cfg" top.cfg "\$odd/two.md" docs/two.md)
if got=$(unclear "$reads") && [ "$got" = "$want" ]; then pass "a new test that reads a file in a way the picker cannot follow is reported"; else fail "a path that cannot be followed gave '$got'"; fi
if got=$(unclear "$repo") && [ -z "$got" ]; then
    pass "no test reads a file in a way the picker cannot follow"
else
    fail "a change to these files would not start the test that reads them; set the variable with \$(dirname ...) or from another folder variable, or write the path from the root: $got"
fi
got=$(cd "$repo" && PICK_WIDE=0 bash "$pick" scripts/config-ui/public/app.js 2> /dev/null | cut -f1)
if grep -qxF bun:scripts/config-ui <<< "$got" && ! grep '^scripts/config-ui/.*\.ts$' <<< "$got"; then pass "a folder of Bun tests that is picked starts none of them a second time"; else fail "a folder of Bun tests is picked together with single tests of it"; fi
got=$(cd "$repo" && PICK_WIDE=0 bash "$pick" scripts/lib/provenance-read.sh scripts/luna-vitals/package.json 2> /dev/null | cut -f1)
if grep -qxF package:scripts/luna-vitals <<< "$got" && grep '^scripts/luna-vitals/.*test-pull-cadence-arm\.sh$' <<< "$got" > /dev/null; then pass "a shell test in a picked package still starts"; else fail "a picked package hides its shell test"; fi
# shellcheck disable=SC2016
if grep -qF 'PICK_BASE=HEAD^1 bash scripts/ci/pick-tests.sh <' "$repo/.github/workflows/pr.yml" && grep -qF 'PICK_BASE="$mb" PICK_TREE="$tip" bash "$pick"' "$repo/scripts/cr/pr-check-prepublish.sh"; then
    pass "the pull request and the upload check name the base"
else
    fail "a caller of the picker does not name the base"
fi

if [ -z "$missing" ]; then pass "every suite the table names exists"; else fail "table names missing suites:$missing"; fi

wrong=""
while IFS= read -r manifest; do
    case "$(cd "$repo" && bash "$pick" "$manifest" 2> /dev/null)" in *package:*) ;; *) continue ;; esac
    folder=${manifest%/package.json}
    command=$(jq -r '.scripts.test // ""' "$repo/$manifest")
    if [ -f "$repo/$folder/bun.lock" ]; then
        case "$command" in '' | 'bun test'*) ;; *) wrong="$wrong $folder($command)" ;; esac
        case "$tree" in *$'\n'"$folder/"*.test.ts$'\n'*) ;; *) wrong="$wrong $folder(no tests)" ;; esac
    elif [ -z "$command" ]; then
        wrong="$wrong $folder(no test command)"
    fi
done < <(git -C "$repo" ls-files -- '*package.json' ':!*/fixtures/*')
if [ -z "$wrong" ]; then pass "every package the pick names has tests that bun test or npm test runs"; else fail "the pick names packages it cannot test:$wrong"; fi

mkdir -p "$fx/bin" "$fx/marketplace/plugins/obsidian-triage/tools"
awk '/^      - name: Run them$/ { on = 1; next } on && /^(      - |  [a-z])/ { exit } on && body { print } on && /^        run: \|$/ { body = 1 }' "$repo/.github/workflows/pr.yml" | sed 's/^          //' > "$fx/step"
cat > "$fx/bin/bun" << 'STUB'
#!/usr/bin/env bash
echo "${0##*/} $*" >> "$CALLS"
STUB
cp "$fx/bin/bun" "$fx/bin/node"; cp "$fx/bin/bun" "$fx/bin/npm"
chmod +x "$fx/bin/"*
cat > "$fx/marketplace/plugins/obsidian-triage/tools/ensure-deps.sh" << 'STUB'
echo deps >> "$CALLS"
STUB
mkdir -p "$fx/scripts/lib"
cat > "$fx/scripts/lib/js-tests-end.sh" << 'STUB'
echo "ends <$1> ${*:2}" >> "$CALLS"
STUB
echo 'import { test } from "bun:test";' > "$fx/b.test.mjs"; echo "import { test } from 'bun:test';" > "$fx/c.test.mjs"; echo 'import test from "node:test";' > "$fx/n.test.mjs"
cp "$here"/{pick-parts.sh,other-durations.tsv} "$fx/scripts/ci/"
cat > "$fx/scripts/ci/home-canary.sh" << 'STUB'
bash scripts/ci/run-shell-tests.sh "$@"
STUB
cat > "$fx/scripts/ci/live-witness.sh" << 'STUB'
[ "$1 $2 $4" = 'run --label --' ] || exit 2
echo "home $3" >> "$CALLS"
shift 4; "$@"
STUB
run_part() { ( cd "$fx" && PART="${part:-others 1/1}" CALLS="$fx/calls" RUNNER_TEMP="$fx" GITHUB_WORKSPACE="$fx" PATH="$fx/bin:$PATH" bash -eo pipefail "$fx/step" ) > "$fx/log" 2>&1; }
starts() {
    local label="$1" expected="$2" got
    shift 2
    printf '%s\n' "$@" > "$fx/picked"; : > "$fx/calls"
    if run_part && got=$(tr '\n' '|' < "$fx/calls") && [ "$got" = "$expected" ]; then pass "$label"; else fail "$label: started '$(cat "$fx/calls")', $(tail -n 1 "$fx/log")"; fi
}
starts "a .mjs test written for bun starts with bun, the others with node" 'home b.test.mjs|ends <--> bun test ./b.test.mjs|home c.test.mjs|ends <--> bun test ./c.test.mjs|home n.test.mjs|ends <--> node --test n.test.mjs|' b.test.mjs c.test.mjs n.test.mjs
cat > "$fx/scripts/ci/run-bun-tests.sh" << 'STUB'
echo "folder $1 $2" >> "$CALLS"
STUB
starts "a folder of Bun tests starts with the program of the full run" 'folder scripts/ui scripts/ui|' bun:scripts/ui
mkdir -p "$fx/scripts/pack"
starts "a package that npm tests is asked for the end of its test files" 'npm ci --ignore-scripts|home package:scripts/pack|ends <--> npm test|' package:scripts/pack
starts "the notes plugin gets its packages before a .mjs test too" 'deps|home marketplace/plugins/obsidian-triage/tests/test-x.mjs|node --test marketplace/plugins/obsidian-triage/tests/test-x.mjs|' marketplace/plugins/obsidian-triage/tests/test-x.mjs
mkdir -p "$fx/scripts/jira"
starts "the Jira program is built before a test that starts it" 'npm ci --ignore-scripts|npm run build|home scripts/k/readiness-tools.test.mjs|node --test scripts/k/readiness-tools.test.mjs|' scripts/k/readiness-tools.test.mjs
mkdir -p "$fx/scripts/k"
printf 'import os\nopen(os.environ["CALLS"], "a").write("python\\n")\n' > "$fx/scripts/k/test-proof-transition.py"
starts "and before the Python test that starts it" 'npm ci --ignore-scripts|npm run build|home scripts/k/test-proof-transition.py|python|' scripts/k/test-proof-transition.py
mixed=(bun:scripts/config-ui marketplace/plugins/obsidian-triage/tests/test-x.mjs scripts/k/readiness-tools.test.mjs scripts/a/test-run.sh)
part='others 1/2' starts "a part without notes or Jira skips both preparations" 'folder scripts/config-ui scripts/config-ui|' "${mixed[@]}"
part='others 2/2' starts "only the part with both readers prepares them" 'deps|npm ci --ignore-scripts|npm run build|home marketplace/plugins/obsidian-triage/tests/test-x.mjs|node --test marketplace/plugins/obsidian-triage/tests/test-x.mjs|home scripts/k/readiness-tools.test.mjs|node --test scripts/k/readiness-tools.test.mjs|' "${mixed[@]}"
cat > "$fx/scripts/ci/run-shell-tests.sh" << 'STUB'
case "$*" in
    --list*'--shard 1/2 '*) echo '[RUN ] scripts/a/test-run.sh' ;;
    --list*'--shard 2/2 '*) echo '[RUN ] marketplace/plugins/obsidian-triage/tests/test-x.sh' ;;
    --list*) sed 's/^/[RUN ] /' "$RUNNER_TEMP/shell" ;;
    *) echo shell >> "$CALLS" ;;
esac
STUB
mixed+=(marketplace/plugins/obsidian-triage/tests/test-x.sh)
part=1/2 starts "a shell part without notes skips their packages" 'shell|' "${mixed[@]}"
part=2/2 starts "the shell part with notes gets their packages" 'deps|shell|' "${mixed[@]}"
uv_step=$(awk '/^      - name: Put pinned uv on PATH \(requirements-resolve suite\)$/ { on = 1; next } on && /^(      - |  [a-z])/ { exit } on' "$repo/.github/workflows/pr.yml")
if grep -q "!startsWith(matrix.part, 'others ')" <<< "$uv_step" && grep -q "contains(needs.pick.outputs.picked, 'test-requirements-resolve.sh')" <<< "$uv_step"; then
    pass "the uv step skips non-shell parts and runs only when test-requirements-resolve.sh is picked"
else
    fail "the uv step condition is too wide or missing"
fi
sed '1,/^        run: |$/d; s/^          //' <<< "$uv_step" > "$fx/uv-step"
cat > "$fx/bin/curl" << 'STUB'
#!/usr/bin/env bash
echo curl >> "$CALLS"
exit 99
STUB
chmod +x "$fx/bin/curl"
cat > "$fx/scripts/ci/run-shell-tests.sh" << 'STUB'
case "$*" in
    --list*'--shard 1/2 '*) echo '[RUN ] scripts/a/test-run.sh' ;;
    --list*'--shard 2/2 '*) echo '[RUN ] marketplace/plugins/obsidian-triage/tests/test-requirements-resolve.sh' ;;
esac
STUB
printf '%s\n' scripts/a/test-run.sh marketplace/plugins/obsidian-triage/tests/test-requirements-resolve.sh > "$fx/picked"
: > "$fx/calls"
if ( cd "$fx" && PART=1/2 CALLS="$fx/calls" RUNNER_TEMP="$fx" PATH="$fx/bin:$PATH" bash -eo pipefail "$fx/uv-step" ) > "$fx/log" 2>&1 && [ ! -s "$fx/calls" ]; then
    pass "a shell part without test-requirements-resolve.sh skips fetching uv"
else
    fail "a shell part without test-requirements-resolve.sh tried to fetch uv: $(cat "$fx/calls") $(tail -n 1 "$fx/log")"
fi
: > "$fx/calls"
uv_rc=0
( cd "$fx" && PART=2/2 CALLS="$fx/calls" RUNNER_TEMP="$fx" PATH="$fx/bin:$PATH" bash -eo pipefail "$fx/uv-step" ) > "$fx/log" 2>&1 || uv_rc=$?
if [ "$uv_rc" = 99 ] && [ "$(cat "$fx/calls")" = curl ]; then
    pass "the shell part with test-requirements-resolve.sh fetches uv"
else
    fail "the shell part with test-requirements-resolve.sh did not fetch uv: rc=$uv_rc calls=$(cat "$fx/calls") $(tail -n 1 "$fx/log")"
fi
scan_step=$(awk '/^      - name: Put pinned gitleaks on PATH \(packed-files suite\)$/ { on = 1; next } on && /^(      - |  [a-z])/ { exit } on' "$repo/.github/workflows/pr.yml")
if grep -qF "if: \${{ !job.container.id && !startsWith(matrix.part, 'others ') && contains(needs.pick.outputs.picked, 'test-check-packed-files.sh') }}" <<< "$scan_step"; then
    pass "a change from a fork gets gitleaks when test-check-packed-files.sh is picked"
else
    fail "a change from a fork starts test-check-packed-files.sh without gitleaks"
fi
sed '1,/^        run: |$/d; s/^          //' <<< "$scan_step" > "$fx/scan-step"
mkdir -p "$fx/scan-src" && printf '#!/usr/bin/env bash\necho scanner\n' > "$fx/scan-src/gitleaks" && chmod +x "$fx/scan-src/gitleaks" && tar -czf "$fx/scan.tgz" -C "$fx/scan-src" gitleaks || exit 2
cat > "$fx/bin/curl" << 'STUB'
#!/usr/bin/env bash
while [ "$#" -gt 1 ]; do [ "$1" = -o ] && cp "$SCAN_TGZ" "$2"; shift; done
STUB
cat > "$fx/bin/sha256sum" << 'STUB'
#!/usr/bin/env bash
read -r sum file
echo "$* $file" >> "$CALLS"
[ "$sum" = "$GOOD_SUM" ]
STUB
chmod +x "$fx/bin/sha256sum"
run_scan_step() {
    rm -rf "$fx/gitleaks-bin"; : > "$fx/github-path"; : > "$fx/calls"
    ( cd "$fx" && GOOD_SUM=$1 CALLS="$fx/calls" SCAN_TGZ="$fx/scan.tgz" GITHUB_PATH="$fx/github-path" RUNNER_TEMP="$fx" PATH="$fx/bin:$PATH" bash -eo pipefail "$fx/scan-step" ) > "$fx/log" 2>&1
}
if run_scan_step another-sum || [ -e "$fx/gitleaks-bin/gitleaks" ] || [ "$(cat "$fx/calls")" != "-c - $fx/gitleaks.tgz" ]; then
    fail "that step unpacks a download with a wrong checksum"
else
    pass "that step stops at a wrong checksum"
fi
if run_scan_step "$(sed -n 's/^sha=\([0-9a-f]\{64\}\)$/\1/p' "$fx/scan-step")" && [ "$(cat "$fx/calls")" = "-c - $fx/gitleaks.tgz" ] &&
    [ -s "$fx/github-path" ] && [ "$(PATH="$(cat "$fx/github-path"):$PATH" gitleaks)" = scanner ]; then
    pass "that step puts gitleaks on PATH"
else
    fail "that step does not put gitleaks on PATH: $(tail -n 1 "$fx/log")"
fi
rm -f "$fx/bin/sha256sum"
: > "$fx/scripts/ci/pick-parts.sh"
if run_part; then fail "an empty part passed"; else pass "an empty part is red"; fi
printf 'echo n.test.mjs\nexit 1\n' > "$fx/scripts/ci/pick-parts.sh"
if run_part; then fail "a partial list passed"; else pass "a failed split is red even after printing an entry"; fi

if awk '/^  [a-z-]+:$/ { job = $1 } job != "go:" && /go test/ { found = 1 } END { exit !found }' "$repo/.github/workflows/pr.yml"; then
    fail "pr.yml runs Go tests in the CI image, which has no en_US.UTF-8"
else
    pass "pr.yml keeps the Go tests out of the CI image"
fi
cheap=$(awk '/^      - name: cheap checks of the whole tree$/ { on = 1; next } on && /^(      - |  [a-z])/ { exit } on' "$repo/.github/workflows/pr.yml")
cat > "$fx/condition" << 'TEXT'
${{ !cancelled() }}
TEXT
if [ "$(sed -n 's/^        if: //p' <<< "$cheap")" = "$(cat "$fx/condition")" ]; then pass "the short checks of the whole tree run on every pull request"; else fail "the short checks have another condition, or are gone"; fi
sed '1,/^        run: |$/d; s/^          //' <<< "$cheap" > "$fx/cheap"
mkdir -p "$fx/stubs" "$fx/temp"
cat > "$fx/stubs/bash" << 'STUB'
#!/bin/sh
case "${0##*/} $*" in
    *"$BREAK"*) echo broken; exit 1 ;;
    "node --test"*) echo "nobody asks for the end of this test file"; exit 1 ;;
    *test-tick-state-db.sh*) [ "${TK_ROWS:-}" = TK5 ] ;;
    *version-write-lists*) echo '[]' ;;
esac
STUB
for program in node bun python3; do cp "$fx/stubs/bash" "$fx/stubs/$program"; done; chmod +x "$fx/stubs/"*
for suite in scripts/hooks/run-hook-with-bash.test.mjs scripts/state/tests/rows.test.mjs; do
    name=$(sed -n "s|.*--test-name-pattern '\([^']*\)' $suite\$|\1|p" "$fx/cheap")
    if [ -n "$name" ] && grep -F "test('$name" "$repo/$suite" > /dev/null; then pass "the case picked by its name exists in $suite"; else fail "no test case is named '$name' in $suite"; fi
done
row=$(sed -n 's|.* TK_ROWS=\([A-Z0-9]*\) bash scripts/handover/chief-kit/test-tick-state-db\.sh$|\1|p' "$fx/cheap")
if [ -n "$row" ] && grep -qxF "if want_row $row; then" "$repo/scripts/handover/chief-kit/test-tick-state-db.sh"; then pass "the tick suite has the row that is asked for"; else fail "the tick suite has no row '$row'"; fi
printf 'scripts/a/test-run.sh\trun\t1\n' > "$fx/scripts/ci/final-check-scans.txt"
shell=$(command -v bash)
cheap_run() { ( cd "$fx" && BREAK="$1" RUNNER_TEMP="$fx/temp" PATH="$fx/stubs:$PATH" "$shell" -e "$fx/cheap" ) > "$fx/log" 2>&1; }
if cheap_run nothing-breaks && [ "$(cat "$fx/temp/scans")" = scripts/a/test-run.sh ]; then pass "they are green when each of them is, and take the scans of the list"; else fail "the short checks are red without a reason: $(tail -n 3 "$fx/log")"; fi
for broken in run-shell-tests.sh gen-commands-catalog.mjs gen-secrets-doc.mjs gen-tooling-catalog.sh gen-profiles-catalog.sh skill-listing.test.mjs run-hook-with-bash.test.mjs rows.test.mjs test-tick-state-db.sh retrieval-eval.py check-test-honesty.sh rows-are-sound test-minerva-brainstorming-anchors.sh version-write-lists.ts; do
    named=$broken; [ "$broken" != version-write-lists.ts ] || named=writers_are_listed
    if cheap_run "$broken"; then fail "the short checks are green although $broken is red"
    elif [ "$(grep -c '^FAIL ' "$fx/log")" = 1 ] && grep '^FAIL ' "$fx/log" | grep -F "$named" > /dev/null; then pass "red when $broken is, and only for it"
    else fail "red, but not for $broken alone: $(grep '^FAIL ' "$fx/log")"; fi
done
for module in core controlplane; do
    if awk '/^[a-z]/ { on = 0 } /^on:/ { on = 1 } on && /^  [a-z_]+:/ { pr = ($1 == "pull_request:") } on && pr && $0 == "      - \047" m "/**\047" { found = 1 } END { exit !found }' m="$module" "$repo/.github/workflows/$module.yml" \
        && grep -q 'go test' "$repo/.github/workflows/$module.yml"; then
        pass "$module.yml runs go test for a pull request that changes $module/"
    else
        fail "nothing runs go test for a pull request that changes $module/"
    fi
done

floor=scripts/lanes/test-keep-floor.sh
got=$(cd "$repo" && bash "$pick" scripts/lib/override-env.sh 2> /dev/null | cut -f1)
named=$(bash -c '. "$1" && printf "%s\n" "${KF_G2_SUITES[@]}"' _ "$repo/$floor")
absent=$(grep -vxF -f <(printf '%s\n' "$got") <<< "$named")
if grep -qxF "$floor" <<< "$got" && [ "$(grep -c . <<< "$named")" -ge 11 ] && [ -z "$absent" ]; then pass "with keep-floor every suite it names is picked"; else fail "keep-floor is picked without: $absent"; fi
if [ -z "$(sort <<< "$got" | uniq -d)" ]; then pass "and none twice"; else fail "picked twice: $(sort <<< "$got" | uniq -d)"; fi
printf '%s\n' "$named" > "$fx/named"
run=$(cd "$repo" && bash scripts/ci/run-shell-tests.sh --list --only-list "$fx/named" . 2> /dev/null | sed -n 's/^\[RUN \] //p')
if [ "$(sort <<< "$run")" = "$(sort <<< "$named")" ]; then pass "and the runner runs each of them"; else fail "the runner leaves out: $(grep -vxF -f <(printf '%s\n' "$run") <<< "$named")"; fi

limit=$(sed -n 's/.*PICK_WIDE=\([0-9]*\) PICK_BASE=.*pick-tests\.sh.*/\1/p' "$repo/.github/workflows/pr.yml")
short=$(awk -F'\t' -v most="${limit:-0}" '$2 == "long" && $3 ~ /^[0-9]+$/ && $3 + 0 <= most + 0 { print $1 }' "$repo/scripts/ci/final-check-scans.txt")
for changed in scripts/hooks/test-guard-unwrap-blanks.sh scripts/eval/routing/run.sh scripts/api-lane/claude-api.sh LICENSE; do
    got=$(cd "$repo" && PICK_WIDE=$limit bash "$pick" "$changed" 2> /dev/null | cut -f1)
    absent=$(grep -vxF -f <(printf '%s\n' "$got") <<< "$short")
    if [ -n "$short" ] && [ -z "$absent" ]; then pass "a pull request that changes $changed starts every scan of the whole tree up to ${limit}s"; else fail "$changed (limit '$limit') does not start: $absent"; fi
    if [ -z "$(sort <<< "$got" | uniq -d)" ]; then pass "and none twice"; else fail "picked twice: $(sort <<< "$got" | uniq -d)"; fi
done
for suite in scripts/docs/test-docs-dropped-terms.sh scripts/ci/test-billed-optin.sh; do
    if grep -qxF "$suite" <<< "$short"; then pass "$suite, which turned main red unseen, is one of them"; else fail "$suite is not one of them"; fi
done
lint_runs=$(awk -F'\t' '$2 == "run" { print $1 }' "$repo/scripts/ci/final-check-scans.txt")
for suite in scripts/hooks/test-wired-hooks-integrity-resolution.sh scripts/cr/test-pr-check-run.sh scripts/himmelctl/test/test-given-scopes-single-reader.sh scripts/docs/test-troubleshooting-page.sh; do
    if grep -qxF "$suite" <<< "$lint_runs"; then pass "$suite, which turned main red unseen, runs in the lint job"; else fail "$suite does not run in the lint job"; fi
done

[ "$failures" -eq 0 ] || { echo "FAIL: $failures case(s) failed"; exit 1; }
