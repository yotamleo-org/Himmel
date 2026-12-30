#!/usr/bin/env bash
set -uo pipefail
if git diff --quiet "${BASE_SHA:?}...HEAD" -- scripts/ .github/workflows/ci.yml; then echo "no change under scripts/ or in ci.yml"; exit 0; fi
cd scripts/jira || exit
npm ci --ignore-scripts || exit
npm test -- src/release/version-writes.test.ts
