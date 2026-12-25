#!/usr/bin/env bash
# evidence: the review pair and floor critics and the eval runner defaults name the 5.6 models, and the judge accuracy tool reads a verdict's "opus" as Opus 5.5 before 21 December 2026 and as Opus 5.6 from that day on.
# verify: feature
# mutate: scripts/eval/judge-accuracy/judge_accuracy.py::"claude-opus-5-6" if at and at >= OPUS_56_SINCE
# not-shown: a paid review or eval run on the 5.6 models (https://platform.claude.com/docs/en/models/sonnet-5-6/overview; the changed values are defaults handed to paid calls, which need a key and a network)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"

echo "1. the two review critics that run on Claude name claude-opus-5-6"
pair="$(jq -r '.standby[] | select(.slug == "claude-pair") | .model' scripts/cr/critics.json)"
floor="$(jq -r '.claude_floor.model' scripts/cr/critics.json)"
echo "claude-pair=$pair claude_floor=$floor"
[ "$pair $floor" = "claude-opus-5-6 claude-opus-5-6" ] || fail "critics name $pair and $floor"

echo "2. no eval runner or smoke test default names a 5.5 model"
left="$(grep -nE 'claude-(opus|sonnet)-5-5' \
    scripts/eval/docs-review/run.sh scripts/eval/graphify-ab/run.sh scripts/eval/lib/disjoint-graders.sh \
    scripts/eval/prose-ablation/measure/judge.py scripts/eval/prose-ablation/measure/run_one.py \
    scripts/eval/prose-ablation/measure/run_rep.sh scripts/eval/relay-cost/run.sh \
    scripts/eval/retrieval-eval/pilot/arms.json scripts/eval/retrieval-eval/pilot/judge.py \
    scripts/handover/chief-kit/smoke-consult-sandbox.sh)"; rc=$?
[ "$rc" = 1 ] || fail "grep rc=$rc: $left"
echo "none left"

echo "3. the alias opus is read by the verdict's date"
tmp="$(mktemp -d "${TMPDIR:?}/ev-13891.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$tmp"' EXIT
for row in "2026-12-20T23:00:00Z claude-opus-5-5" "2026-12-21T00:00:00Z claude-opus-5-6"; do
    read -r at want <<< "$row"
    printf "**GO** for head \`abc1\`.\nwritten-at: %s\nmodel: opus\n" "$at" > "$tmp/v.md"
    got="$(PYTHONDONTWRITEBYTECODE=1 HANDOVER_DIR="$tmp" HIMMEL_CONFIG_DIR="$tmp" python3 -c 'import sys; sys.path.insert(0, "scripts/eval/judge-accuracy"); import judge_accuracy as j; print(j.parse_verdict(sys.argv[1])["model"])' "$tmp/v.md" 2>&1)"
    echo "written $at: $got"
    [ "$got" = "$want" ] || fail "opus at $at read as $got, not $want"
done

echo "EVIDENCE-CLAIM holds"
