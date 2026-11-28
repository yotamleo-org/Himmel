#!/usr/bin/env bash
# Invariant tests for the obsidian-triage:luna-ingest skill.
#
# Scope: validates the structural invariants the skill file must hold
# AFTER the slash-cmd → skill conversion. Does NOT exercise the runbook
# end-to-end (that requires gh api + a real github URL — covered later
# in harvest-clips calibration). What this test gives us:
#
#   1. SKILL.md exists at the canonical path the skill plan expects.
#   2. SKILL.md frontmatter parses as YAML and contains `name` +
#      `description` (the only two REQUIRED fields per writing-skills).
#   3. `name` matches the skill directory name (skill loader convention).
#   4. `description` starts with "Use when" (CSO best practice — Claude's
#      skill picker reads this to decide relevance).
#   5. Slash-command wrapper still exists at the original path AND now
#      delegates to the skill (no full-runbook duplication).
#   6. The skill body preserves the same Phase-numbered structure as the
#      original (Phases 1-4 + Dry-run + Exit codes) so /harvest-clips
#      can rely on the documented contract.

set -u -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_DIR="$(cd "$PLUGIN_DIR/../../.." && pwd)"

SKILL="$PLUGIN_DIR/skills/luna-ingest/SKILL.md"
WRAPPER="$REPO_DIR/.claude/commands/luna-ingest.md"

pass=0
fail=0

assert() {
    local desc="$1"
    local expected="$2"
    local actual="$3"
    if [ "$expected" = "$actual" ]; then
        echo "  PASS  $desc"
        pass=$((pass+1))
    else
        echo "  FAIL  $desc"
        echo "         expected: $expected"
        echo "         actual:   $actual"
        fail=$((fail+1))
    fi
}

echo "Test 1: SKILL.md exists at canonical path"
[ -r "$SKILL" ] && exists=yes || exists=no
assert "$SKILL exists" "yes" "$exists"
if [ "$exists" = "no" ]; then
    echo "Results: $pass passed, $fail failed"
    exit 1
fi

echo "Test 2: SKILL.md frontmatter has required fields"
fm_lines=$(awk '/^---$/{c++; next} c==1' "$SKILL")

if grep -qE "^name:[[:space:]]+luna-ingest[[:space:]]*$" <<<"$fm_lines"; then
    name_ok=yes
else
    name_ok=no
fi
assert "frontmatter name: luna-ingest" "yes" "$name_ok"

if grep -qE "^description:[[:space:]]+\S" <<<"$fm_lines"; then
    desc_ok=yes
else
    desc_ok=no
fi
assert "frontmatter description: present + non-empty" "yes" "$desc_ok"

echo "Test 3: name matches skill directory (loader convention)"
skill_dir_name="$(basename "$(dirname "$SKILL")")"
assert "skill dir = luna-ingest" "luna-ingest" "$skill_dir_name"

echo "Test 4: description starts with 'Use when' (CSO best practice)"
if grep -qE "^description:[[:space:]]+Use when" <<<"$fm_lines"; then
    cso_ok=yes
else
    cso_ok=no
fi
assert "description starts with 'Use when'" "yes" "$cso_ok"

echo "Test 5: slash-command wrapper still exists"
[ -r "$WRAPPER" ] && wrap_exists=yes || wrap_exists=no
assert "$WRAPPER exists" "yes" "$wrap_exists"

echo "Test 6: wrapper delegates via actual Skill-tool invocation (does NOT duplicate runbook body)"
if [ "$wrap_exists" = "yes" ]; then
    # shellcheck disable=SC2016
    if grep -qE 'Skill[[:space:]]*\{[[:space:]]*skill:[[:space:]]*"obsidian-triage:luna-ingest"' "$WRAPPER" \
       && grep -qE 'args:[[:space:]]*"\$ARGUMENTS"' "$WRAPPER"; then
        invokes=yes
    else
        invokes=no
    fi
    assert "wrapper issues Skill { skill: \"obsidian-triage:luna-ingest\", args: \"\$ARGUMENTS\" }" "yes" "$invokes"

    if awk '/^---$/{c++; next} c==1' "$WRAPPER" | grep -qE "^allowed-tools:.*\bSkill\b"; then
        allowed=yes
    else
        allowed=no
    fi
    assert "wrapper frontmatter allowed-tools: includes Skill" "yes" "$allowed"

    skill_lines=$(wc -l < "$SKILL" | tr -d ' ')
    wrap_lines=$(wc -l < "$WRAPPER" | tr -d ' ')
    if [ "$wrap_lines" -lt $((skill_lines / 5)) ]; then
        is_thin=yes
    else
        is_thin=no
    fi
    assert "wrapper is ≥5x shorter than the skill (no body duplication)" "yes" "$is_thin"
fi

echo "Test 7: skill preserves the documented Phase structure"
for phase in "## Phase 1" "## Phase 2" "## Phase 3" "## Phase 4" "## Dry-run mode" "## Exit codes"; do
    if grep -qF "$phase" "$SKILL"; then
        present=yes
    else
        present=no
    fi
    assert "skill body has section: $phase" "yes" "$present"
done

echo "Test 8: bitbucket.org routing branch is documented"
for marker in \
    "## Bitbucket branch" \
    "### B-repo" \
    "### B-PR" \
    "### B-issue" \
    "bitbucket.org" \
    "source_type: bitbucket"; do
    if grep -qF "$marker" "$SKILL" "$PLUGIN_DIR/references/luna-ingest/bitbucket-branch.md"; then
        present=yes
    else
        present=no
    fi
    assert "skill body documents bitbucket marker: $marker" "yes" "$present"
done

if grep -qF "bitbucket.org" <<<"$fm_lines"; then
    desc_bb=yes
else
    desc_bb=no
fi
assert "description advertises bitbucket.org" "yes" "$desc_bb"

echo "Test 9: a vendor-candidate ingest calls the skill-scan wrapper with a full-scan provider"
full_scan_terms() {
    local term got=""
    for term in "vendor candidate" "SKILLSPECTOR_PROVIDER=nv_build" "NVIDIA_INFERENCE_KEY" "SKILLSPECTOR_PROVIDER=anthropic" "ANTHROPIC_API_KEY" "rc 4" ".ack"; do
        grep -qF -- "$term" <<<"$1" && got="$got y" || got="$got n:$term"
    done
    printf '%s' "$got"
}
# shellcheck disable=SC2016
flag_line=$(grep -E '^- `--skill-scan`' "$SKILL")
DISPATCH="$PLUGIN_DIR/references/harvest-clips/phase-4-dispatch.md"
REFS_37="$PLUGIN_DIR/references/luna-ingest/phase-3-7-skill-scan.md"
dispatch_line=$(grep -F -- '--skill-scan' "$DISPATCH")
assert "--skill-scan flag text names the full scan, its providers and keys, and the rc 4 stop" " y y y y y y y" "$(full_scan_terms "$flag_line")"
assert "harvest-clips dispatch names the full scan, its providers and keys, and the rc 4 stop" " y y y y y y y" "$(full_scan_terms "$dispatch_line")"
grep -qF "Advisory only, never gates" <<<"$flag_line" && stale=yes || stale=no
assert "--skill-scan flag text no longer calls every scan advisory" "no" "$stale"
grep -qF 'a vendor candidate exports nv_build or anthropic here instead' "$REFS_37" && call=yes || call=no
assert "phase 3.7 wrapper call takes a full-scan provider for a vendor candidate" "yes" "$call"

echo "Test: reference-file wording"
REFS="$PLUGIN_DIR/references/luna-ingest"
QMD_GATE="$PLUGIN_DIR/../himmel-ops/skills/memory-compound/references/qmd-gate.md"

if grep -F -- "stays unless \`--force\`" "$REFS/exit-codes.md" >/dev/null; then
    force_ok=no
else
    force_ok=yes
fi
assert "exit-codes rc=4 does not imply --force works" "yes" "$force_ok"
grep -qiF "delete the existing synthesis" "$REFS/exit-codes.md" && del=yes || del=no
assert "exit-codes rc=4 says delete the existing synthesis and rerun" "yes" "$del"

stale_line=$(grep -n 'more than 24 months old' "$REFS/phase-3-classification.md" | head -1 | cut -d: -f1)
# shellcheck disable=SC2016
integ_line=$(grep -n '^   - `integrate`' "$REFS/phase-3-classification.md" | head -1 | cut -d: -f1)
[ -n "$stale_line" ] && [ -n "$integ_line" ] && [ "$stale_line" -lt "$integ_line" ] && order=yes || order=no
assert "phase-3 stale-repo skip precedes the integrate rule" "yes" "$order"

P3="$REFS/phase-3-classification.md"
grep -qF "high (≥0.8)" "$P3" && hi=yes || hi=no
grep -qF "medium (0.6 to below 0.8)" "$P3" && med=yes || med=no
grep -qF "low (<0.6)" "$P3" && lo=yes || lo=no
grep -qF "medium (0.6–0.8)" "$P3" && ovl=yes || ovl=no
assert "phase-3 confidence bands are exclusive" "yes yes yes no" "$hi $med $lo $ovl"

grep -qF -- "--min-score" "$QMD_GATE" && f1=yes || f1=no
grep -qF -- "--intent" "$QMD_GATE" && f2=yes || f2=no
grep -qF '"minScore"' "$QMD_GATE" && f3=yes || f3=no
grep -qF '"intent"' "$QMD_GATE" && f4=yes || f4=no
assert "qmd-gate names --min-score, --intent, minScore and intent fields" "yes yes yes yes" "$f1 $f2 $f3 $f4"

echo ""
echo "Results: $pass passed, $fail failed"
if [ "$fail" -gt 0 ]; then
    exit 1
fi
