#!/usr/bin/env bash
# evidence: the native Claude lanes of the model registry refuse Sonnet 5.5 and Opus 5.5 for build, planning and chief work, and a verdict either one wrote still has its judge class.
# verify: fix
# mutate: scripts/lanes/lanes.json::          "chains": ["helper", "api"],
# not-shown: a paid run that names one of the two models (https://platform.claude.com/docs/en/about-claude/models/overview; the script asks the registry, which needs no key and no network)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"

node --input-type=module -e '
import { readFileSync } from "node:fs";
import { resolveModel } from "./scripts/lanes/route.mjs";
import { effectiveJudgeClass } from "./scripts/lib/judge-calibration.mjs";
const registry = JSON.parse(readFileSync("scripts/lanes/lanes.json", "utf8"));
let bad = 0;
for (const [lane, id, modelClass] of [["sonnet", "claude-sonnet-5-5", "standard"], ["opus", "claude-opus-5-5", "deep"]]) {
    for (const [chain, kind] of [["impl", "build"], ["think", "spec"], ["chief", "chief"]]) {
        const r = resolveModel(registry, { lane, model: id, modelClass, chain, kind, effort: "medium", named: true });
        console.log(id + " for " + kind + " work: " + (r.refusal ? "refused" : "offered"));
        if (!r.refusal) bad = 1;
    }
    for (const chain of ["helper", "api"]) {
        const r = resolveModel(registry, { lane, model: id, modelClass, chain, kind: chain, effort: "medium", named: true });
        console.log(id + " for " + chain + " use: " + (r.refusal ? "refused" : "offered"));
        if (r.refusal) bad = 1;
    }
    const got = effectiveJudgeClass("anthropic", id, "high", registry);
    console.log("a verdict of " + id + " has the class " + got);
    if (got !== modelClass) bad = 1;
}
process.exit(bad);
' || fail "an older model is offered for work, or its verdicts lost their class"

echo "EVIDENCE-CLAIM holds"
