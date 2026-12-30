#!/usr/bin/env bash
# evidence: Frozen A.5 cases detect changes to scores, intents, suggestions and the git command trigger. Scope resolution prefers Profile over Repo over Global.
# not-shown: Live folder discovery, UI, prompt generation, tickets and enforcement.
# mutate: controlplane/internal/memory/classify/commands.json::"git",
set -uo pipefail

cd "${EVIDENCE_REPO:-.}" || exit 2
if [ ! -f controlplane/internal/memory/classify/classify.go ]; then
    echo 'EVIDENCE-CLAIM fails: classifier absent'
    exit 1
fi
export GOFLAGS="-gcflags=all=-dwarf=false '-ldflags=-s -w'"
if ! output=$(bash scripts/himmel/test-memory-classify.sh 2>&1); then
    printf '%s\n' "$output"
    case $output in *'[build failed]'*) exit 2 ;; esac
    echo 'EVIDENCE-CLAIM fails: memory tests failed'
    exit 1
fi
printf '%s\n' "$output"
case $output in SKIP:*) exit 2 ;; esac
echo 'EVIDENCE-CLAIM holds'
