#!/usr/bin/env bash
# evidence: A Bug draft that only speculates in Proof is refused and names both Repro forms, a draft that states it was reproduced or is unverified passes, and a Task draft needs no such line.
# verify: feature
# mutate: marketplace/plugins/himmel-ops/scripts/ticket-policy.mjs:272
# not-shown: the create command's needs-repro label and the edit exemption, which the vitest suite covers without a live Jira (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
cli=marketplace/plugins/himmel-ops/scripts/ticket-policy-cli.mjs
[ -f "$cli" ] || fail "no ticket policy CLI at this ref"
w="$(mktemp -d "${TMPDIR:?}/ev-13218.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

check() {
  printf '## Impact\na\n\n## What\nb\n\n## Why\nc\n\n## Plan\n1. d\n\n## DoD\n- e\n\n## Proof\n%s\n\n## Agent detail\nf\n' "$2" > "$w/draft.md"
  node "$cli" --type "$1" --draft "$w/draft.md"
}

echo "1. a speculative Bug is refused"
out="$(check Bug 'It looks broken in the logs.')" || fail "the policy did not run"
echo "$out"
case "$out" in *"Repro: reproduced"*"Repro: unverified"*) ;; *) fail "a speculative Bug passed" ;; esac

echo "2. a stated verdict passes, and a Task needs none"
out="$(check Bug 'Repro: reproduced - run a.sh, it exits 1')" || fail "the policy did not run"
[ -z "$out" ] || fail "a reproduced Bug was refused: $out"
out="$(check Bug 'Repro: unverified - no rig')" || fail "the policy did not run"
[ -z "$out" ] || fail "an unverified Bug was refused: $out"
out="$(check Task 'It looks broken in the logs.')" || fail "the policy did not run"
[ -z "$out" ] || fail "a Task was asked for a Repro line: $out"
echo "EVIDENCE-CLAIM holds"
