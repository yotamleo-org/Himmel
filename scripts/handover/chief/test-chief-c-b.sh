#!/usr/bin/env bash
# Promise: chief next carries the Must rows, the worker list and the dead worker rows over as in test-chief-c.sh (rows 11333, 10877, 11266, 10728).
# selector: names test-chief-c.sh chief.sh testlib-chief.sh owe.sh go-deliver.sh merge-fork-pr.sh handoff-facts.sh next-dispatchable.sh open-resume-notes.sh open-notes-trailers.tsv fleet-manifest.sh chief-wait.sh queue-lock.sh worker-token.sh orphan-pr-check.sh branch-owners.py chief-load-row.sh permission-test.sh host-caps.sh timeout-bin.sh himmel-tmp.sh
set -uo pipefail
exec bash "$(dirname "$0")/test-chief-c.sh" --part b
