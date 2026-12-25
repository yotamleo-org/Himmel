#!/usr/bin/env bash
# Invariant tests for the obsidian-triage:luna-ingest skill: the structural
# invariants the skill file must hold.

set -u -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_DIR="$(cd "$PLUGIN_DIR/../../.." && pwd)"

SKILL="$PLUGIN_DIR/skills/luna-ingest/SKILL.md"
COMMANDS_DIR="$REPO_DIR/.claude/commands"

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

echo "Test 5: no project command wraps the skill (it answers to /luna-ingest itself)"
grep -lE 'skill:[[:space:]]*"obsidian-triage:luna-ingest"' "$COMMANDS_DIR"/*.md >/dev/null
case $? in 0) wrapped=yes ;; 1) wrapped=no ;; *) wrapped=scan-error ;; esac
assert "no .claude/commands file dispatches obsidian-triage:luna-ingest" "no" "$wrapped"

echo "Test 8: the description advertises bitbucket.org"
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
QMD_GATE="$PLUGIN_DIR/../himmel-ops/skills/memory-compound/references/qmd-gate.md"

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
