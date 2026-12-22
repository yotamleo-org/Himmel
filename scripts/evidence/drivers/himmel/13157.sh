#!/usr/bin/env bash
# evidence: the judge, judge-ro and auditor agents are recorded as tuned for Opus 5.6, no agent file or judge brief template says 'your reasoning', and the wording inventory holds the twelve new Opus 5.6 claims with every anchor present in its file.
# verify: feature
# mutate: scripts/models/wording-sites.json::"id": "auditor-opus56-other-agents"
# not-shown: a live judge or auditor turn on claude-opus-5-6; the driver reads the prompts and registries, not model behaviour (https://platform.claude.com/docs/en/build-with-claude/prompt-engineering/prompting-claude-opus-5-6)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
INV=scripts/models/wording-sites.json
[ -f "$INV" ] || fail "no wording inventory"
w="$(mktemp -d "${TMPDIR:?}/ev-13157.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

echo "1. the prompt-target reader reports each agent as tuned for and checked against Opus 5.6"
for a in judge judge-ro auditor; do
    got="$(bash scripts/lib/prompt-target.sh read ".claude/agents/$a.md")"
    echo "$a.md -> ${got:-no row}"
    [ "$got" = "opus 5.6 5.6" ] || fail "$a.md is not recorded for Opus 5.6"
done

echo "2. the phrase 'your reasoning' is in no agent file and not in the judge brief template"
grep -n -i 'your reasoning' .claude/agents/*.md docs/handover/judge-brief-template.md; rc=$?
[ "$rc" != 0 ] || fail "a prompt still says 'your reasoning'"
[ "$rc" = 1 ] || fail "the prompts could not all be read (grep rc=$rc)"
echo "no match for 'your reasoning'"

echo "3. the inventory holds the twelve new claims"
for id in lc-opus56-research lc-opus56-more-checks lc-opus56-slow-command-reminder lc-opus56-defers-to-agents \
    lc-opus56-visuals judge-opus56-evidence-not-reasoning judge-opus56-other-agents \
    judgero-opus56-evidence-not-reasoning judgero-opus56-other-agents auditor-opus56-other-agents \
    st-opus56-suite-once audit-opus56-style-rules; do
    file="$(jq -r --arg id "$id" '.sites[] | select(.id == $id) | .file' "$INV")"
    [ -n "$file" ] || fail "the inventory has no row $id"
    echo "$id -> $file"
done

echo "4. the inventory suite passes, and goes red when the auditor anchor no longer matches"
out="$(bash scripts/models/test-wording-sites.sh "$INV" 2>&1)"; rc=$?
printf '%s\n' "$out" | tail -1
[ "$rc" = 0 ] || fail "the wording inventory suite is red"
jq '(.sites[] | select(.id == "auditor-opus56-other-agents") | .anchor) |= sub("own thinking"; "own thinkinG")' "$INV" > "$w/inv.json" || fail "the control fixture was not written"
out="$(bash scripts/models/test-wording-sites.sh "$w/inv.json" 2>&1)"; rc=$?
printf '%s\n' "$out" | grep '^FAIL'
[ "$rc" != 0 ] || fail "the suite passes with a stale anchor"
case "$out" in *"anchor no longer in .claude/agents/auditor.md"*) ;; *) fail "the control failed for another reason" ;; esac

echo "EVIDENCE-CLAIM holds"
