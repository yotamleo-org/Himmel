#!/usr/bin/env bash
# Run from the checkout root. Any failed step ends the collection.
set -uo pipefail
out=${RUNNER_TEMP:?}/coverage
mkdir -p "$out" || exit 1
rm -f "$out/shell.paths"

for module in core controlplane; do
  (cd "$module" && go test -coverprofile="$out/$module.out" ./...) || exit 1
done
cat "$out/core.out" "$out/controlplane.out" > "$out/go.out" || exit 1

node --test --experimental-test-coverage --test-reporter=lcov \
  --test-reporter-destination="$out/node.info" \
  scripts/lessons/tests/*.test.mjs scripts/where-are-we/tests/*.test.mjs || exit 1

npm ci --prefix marketplace/plugins/claude-hud --ignore-scripts || exit 1
c8="$PWD/marketplace/plugins/claude-hud/node_modules/.bin/c8"
(
  cd scripts/himmel-run || exit 1
  npm ci --ignore-scripts || exit 1
  npm run build || exit 1
  "$c8" --reporter=lcovonly --reports-dir="$out/vitest" --include='src/**/*.ts' \
    node node_modules/vitest/vitest.mjs run
) || exit 1
mv "$out/vitest/lcov.info" "$out/vitest.info" || exit 1

bun test --coverage --coverage-reporter=lcov --coverage-dir="$out/bun" \
  ./scripts/config-ui/tests/*model.test.ts || exit 1
mv "$out/bun/lcov.info" "$out/bun.info" || exit 1

python3 -I scripts/ci/python-coverage.py > "$out/python.info" || exit 1

cat > "$out/record.sh" <<'BASH'
case "$0" in
  /*) printf '%s\0' "$0" ;;
  *)  printf '%s\0' "$PWD/$0" ;;
esac >> "$COVERAGE_PATHS"
BASH
for suite in scripts/ci/test-nightly-catch.sh scripts/ci/test-workflow-red-issue.sh; do
  BASH_ENV="$out/record.sh" COVERAGE_PATHS="$out/shell.paths" bash "$suite" || exit 1
done

node scripts/ci/coverage.mjs "$out" || exit 1
printf 'PAGES_COVERAGE=%s/report.json\n' "$out" >> "$GITHUB_ENV"
