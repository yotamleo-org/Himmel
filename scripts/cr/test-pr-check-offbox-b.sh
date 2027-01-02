#!/usr/bin/env bash
# Promise: on the test machine a result counts only for the exact git tree and the exact run (the guest cases of test-pr-check-offbox.sh, part 1 of 3).
# selector: names test-pr-check-offbox.sh pr-check-offbox.sh pr-check-offbox-checkout.sh pr-check-offbox-keeper.sh pr-check-offbox.guest.sh pr-check-offbox-nonshell.sh boat-pool.sh boat-run.sh fake-boat-cli.sh google-pool.sh gcp-worker.sh installer-pins.sh requirements-shellcheck.txt requirements-ruff.txt Dockerfile ci.yml run-shell-tests.sh suite-reasons.tsv suite-tiers.tsv suite-bwrap.sh impacted-suites.sh test-documented-commands.sh himmel-tmp.sh policy-home.cjs go-gate.sh hook-jq.sh remote-setup.sh test-remote-setup.sh test-go-gates.sh testlib-go.sh test-ready-check.sh testlib-ready-check.sh test-tick-fields.sh .gitattributes
set -uo pipefail
exec bash "$(dirname "$0")/test-pr-check-offbox.sh" guest-cases 1
