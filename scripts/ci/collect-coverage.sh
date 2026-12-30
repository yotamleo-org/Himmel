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

deadline_tests=scripts/where-are-we/tests/collect.review.test.mjs
node --test "$deadline_tests" || exit 1
covered=()
for file in scripts/lessons/tests/*.test.mjs scripts/where-are-we/tests/*.test.mjs; do
  [ "$file" = "$deadline_tests" ] || covered+=("$file")
done
node --test --experimental-test-coverage --test-reporter=lcov \
  --test-reporter-destination="$out/node.info" \
  --test-reporter=spec --test-reporter-destination=stdout \
  "${covered[@]}" || exit 1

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
