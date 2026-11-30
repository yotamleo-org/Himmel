#!/usr/bin/env bash
# Tests for scripts/cr/impacted-suites.sh --runner / --runner-check
# the CI-equivalent runner command for a JS/TS suite path, read
# off .github/workflows/ci.yml rather than guessed. Lives here rather than
# alongside scripts/cr/test-impacted-suites.sh because scripts/cr is off
# limits to this change beyond impacted-suites.sh itself (a concurrent worker is
# wiring an anchor hand-off into the other gate writers there) — impacted-suites.sh's
# own basename-matching still finds this suite (it references the changed
# file's basename).
#
# Usage: bash scripts/lib/test-impacted-suites-runner.sh
# Exit codes: 0 — all cases passed; 1 — at least one failed.
set -uo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel)"
IS="$REPO_ROOT/scripts/cr/impacted-suites.sh"

failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures + 1)); }

retired="fleet""-control"
# retired_ref matches the retired Mission Control page's name when it stands on its own: a path, an import, a command line,
# an entry in a gate alternation, a sentence that ends with it. It lets pass the name when it continues with a dot and a
# letter or with a hyphen: the fleet anchor's <name>.json and <name>.sh files and a <name>-test mktemp prefix.
retired_ref="$retired([^.a-z-]|\$|[.]([^a-z]|\$))"
references=$(git -C "$REPO_ROOT" grep -l -E "$retired_ref" -- .github scripts); rc=$?
if [ "$rc" -eq 1 ] && [ ! -e "$REPO_ROOT/scripts/$retired" ]; then
    pass "the retired fleet page has no source directory or source/CI references"
else
    fail "the retired fleet page still exists or has source/CI references (grep rc=$rc): $references"
fi
retired_match() { printf '%s\n' "$1" | grep -qE "$retired_ref"; }
for shape in "scripts/$retired/server.ts" "import { scrub } from \"../$retired/server\";" \
    "run: bun test scripts/$retired --coverage" "benign ^scripts/(luna-vitals|$retired|observability)/" "never parses it in $retired."; do
    if retired_match "$shape"; then pass "the retired-page pattern matches the old shape: $shape"; else fail "the retired-page pattern misses the old shape: $shape"; fi
done
for name in "$retired.json" "$retired.sh" "lib/$retired.sh" "$retired-test.XXXXXX"; do
    if retired_match "$name"; then fail "the retired-page pattern matches the fleet anchor's name: $name"; else pass "the retired-page pattern lets the fleet anchor's name pass: $name"; fi
done

assert_runner() {
    local label="$1" path="$2" expect="$3" out rc
    out=$(bash "$IS" --runner "$path" 2>/dev/null); rc=$?
    if [ "$rc" -eq 0 ] && [ "$out" = "$expect" ]; then
        pass "$label"
    else
        fail "$label (rc=$rc out='$out' want='$expect')"
    fi
}

assert_runner "scripts/hooks .test.mjs -> node --test" \
    "scripts/hooks/run-hook-with-bash.test.mjs" \
    "node --test scripts/hooks/run-hook-with-bash.test.mjs"

assert_runner "scripts/lib .test.mjs -> node --test" \
    "scripts/lib/foo.test.mjs" \
    "node --test scripts/lib/foo.test.mjs"

assert_runner "scripts/lanes/tests .test.mjs -> node --test" \
    "scripts/lanes/tests/foo.test.mjs" \
    "node --test scripts/lanes/tests/foo.test.mjs"

assert_runner "scripts/lanes/tests nested .test.mjs -> node --test" \
    "scripts/lanes/tests/sub/foo.test.mjs" \
    "node --test scripts/lanes/tests/sub/foo.test.mjs"

assert_runner "scripts/trust/tests .test.mjs -> node --test" \
    "scripts/trust/tests/foo.test.mjs" \
    "node --test scripts/trust/tests/foo.test.mjs"

assert_runner "scripts/jira .test.ts -> vitest, cwd scripts/jira" \
    "scripts/jira/src/commands/foo.test.ts" \
    "cd scripts/jira && node_modules/.bin/vitest run src/commands/foo.test.ts"

assert_runner "R1 scripts/jira .test.mjs -> vitest, cwd scripts/jira" \
    "scripts/jira/reconcile-lib.test.mjs" \
    "cd scripts/jira && node_modules/.bin/vitest run reconcile-lib.test.mjs"
assert_runner "R1 plugins/himmel-gh/tests .test.mjs -> vitest, cwd plugins/himmel-gh" \
    "plugins/himmel-gh/tests/forge-detect.test.mjs" \
    "cd plugins/himmel-gh && node_modules/.bin/vitest run tests/forge-detect.test.mjs"
assert_runner "R1 plugins/himmel-jira/tests .test.mjs -> vitest, cwd plugins/himmel-jira" \
    "plugins/himmel-jira/tests/metadata.test.mjs" \
    "cd plugins/himmel-jira && node_modules/.bin/vitest run tests/metadata.test.mjs"

assert_runner "scripts/bitbucket .test.ts -> vitest, cwd scripts/bitbucket" \
    "scripts/bitbucket/src/foo.test.ts" \
    "cd scripts/bitbucket && node_modules/.bin/vitest run src/foo.test.ts"

assert_runner "scripts/himmel-run .test.ts -> vitest, cwd scripts/himmel-run" \
    "scripts/himmel-run/tests/foo.test.ts" \
    "cd scripts/himmel-run && node_modules/.bin/vitest run tests/foo.test.ts"

assert_runner "scripts/ci-orchestrator .test.ts -> vitest, cwd scripts/ci-orchestrator" \
    "scripts/ci-orchestrator/tests/foo.test.ts" \
    "cd scripts/ci-orchestrator && node_modules/.bin/vitest run tests/foo.test.ts"

assert_runner "scripts/luna-vitals .test.mjs -> bun test, cwd scripts/luna-vitals" \
    "scripts/luna-vitals/tests/foo.test.mjs" \
    "cd scripts/luna-vitals && bun test tests/foo.test.mjs"

assert_runner "scripts/telegram .test.ts -> bun test --dots, repo root" \
    "scripts/telegram/foo.test.ts" \
    "bun test scripts/telegram/foo.test.ts --dots"

assert_runner "scripts/vault/tests .test.ts -> bun test --dots, repo root" \
    "scripts/vault/tests/foo.test.ts" \
    "bun test scripts/vault/tests/foo.test.ts --dots"

assert_runner "marketplace/plugins/luna-correlate .test.ts -> bun test, own cwd" \
    "marketplace/plugins/luna-correlate/tests/foo.test.ts" \
    "cd marketplace/plugins/luna-correlate && bun test tests/foo.test.ts"
assert_runner "marketplace/plugins/telegram-himmel .test.ts -> bun test, own cwd" \
    "marketplace/plugins/telegram-himmel/tests/foo.test.ts" \
    "cd marketplace/plugins/telegram-himmel && bun test tests/foo.test.ts"

# --- unmapped path: refuse, never guess -----------------------------------
out=$(bash "$IS" --runner scripts/unmapped-runner/tests/foo.test.mjs 2>&1 >/dev/null); rc=$?
if [ "$rc" -ne 0 ] && [ -n "$out" ]; then
    pass "unmapped path refuses (rc=$rc) with a message"
else
    fail "unmapped path should refuse non-zero with a message (rc=$rc out='$out')"
fi

# --- --runner requires a path ----------------------------------------------
out=$(bash "$IS" --runner 2>&1 >/dev/null); rc=$?
if [ "$rc" -ne 0 ]; then
    pass "--runner with no path refuses"
else
    fail "--runner with no path should refuse (rc=$rc)"
fi

# --- drift check: every JS/TS test invocation ci.yml runs today has a mapping
if (cd "$REPO_ROOT" && bash "$IS" --runner-check >/dev/null 2>&1); then
    pass "--runner-check: current ci.yml is fully mapped"
else
    fail "--runner-check: ci.yml has a JS/TS test invocation --runner cannot map"
fi

# --- drift check: an unmapped invocation must be CAUGHT, not waved through
# (a --runner-check that always exits 0 would also pass the case above)
if fixture_dir=$(mktemp -d "${TMPDIR:-/tmp}/impacted-suites-fixture.XXXXXX"); then
    # --runner-check does `git rev-parse --show-toplevel` before reading
    # ci.yml, so the fixture must itself be a git work tree or that call
    # fails first — passing the assertion below for the wrong reason
    # (a git error, not the drift check) rather than exercising it.
    git -C "$fixture_dir" init -q
    mkdir -p "$fixture_dir/.github/workflows"
    cat >"$fixture_dir/.github/workflows/ci.yml" <<'EOF'
jobs:
  test:
    steps:
      - run: node --test scripts/unmapped-runner/tests/foo.test.mjs
EOF
    out=$(cd "$fixture_dir" && bash "$IS" --runner-check 2>&1 >/dev/null); rc=$?
    rm -rf "$fixture_dir"
    case "$out" in
        *unmapped-runner*) matched=1 ;;
        *) matched=0 ;;
    esac
    if [ "$rc" -ne 0 ] && [ "$matched" -eq 1 ]; then
        pass "--runner-check: an unmapped invocation is caught, not waved through"
    else
        fail "--runner-check: unmapped invocation should name it and refuse non-zero (rc=$rc out='$out')"
    fi
else
    fail "--runner-check: an unmapped invocation is caught, not waved through (mktemp failed)"
fi

echo ""
if [ "$failures" -eq 0 ]; then
    echo "PASS: all cases passed"
    exit 0
else
    echo "FAIL: $failures case(s) failed"
    exit 1
fi
