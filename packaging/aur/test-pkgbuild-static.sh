#!/usr/bin/env bash
# test-pkgbuild-static.sh -- the CI-runnable half of test-pkgbuild.sh (that suite
# needs an Arch host or container and is skipped in CI).
# Promise: a PKGBUILD whose tag drifts from VERSION, or whose URLs name a stale upstream slug, fails CI.
exec bash "$(dirname "$0")/test-pkgbuild.sh" --static
