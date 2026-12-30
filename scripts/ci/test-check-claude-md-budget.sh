#!/usr/bin/env bash
# Smoke test for scripts/ci/check-claude-md-budget.sh.
#
# The gate budgets ONLY himmel's own bytes: the `## graphify` section is
# upstream-owned (written verbatim by `graphify install --platform claude`) and
# excluded from the count with the installer's own boundary rule. Exercises the
# guard's direct-file mode against hermetic fixtures (mktemp -d), the real repo
# CLAUDE.md, and — when the uv-managed graphifyy venv is present — the REAL
# installer (`graphify.install.claude_install`) for the idempotence contract:
# a reinstall over the committed file changes nothing.
#
# Usage: bash scripts/ci/test-check-claude-md-budget.sh
#
# Exit codes:
#   0 — all cases passed
#   1 — at least one case failed
set -uo pipefail

GUARD="$(cd "$(dirname "$0")" && pwd)/check-claude-md-budget.sh"
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"

failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures+1)); }

tmp=$(mktemp -d "${TMPDIR:-/tmp}/h2038.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

section=$'## graphify\n\nupstream text, not ours.\n'

echo "== Case A: under budget =="
printf '# tiny\n\n%s' "$section" > "$tmp/under.md"
bash "$GUARD" "$tmp/under.md"; rc=$?
if [ "$rc" -eq 0 ]; then pass "under.md -> exit 0"; else fail "under.md -> expected 0 got $rc"; fi

echo "== Case B: over budget (ours) is refused =="
{ awk 'BEGIN { for (i = 0; i < 20000; i++) printf "x"; printf "\n\n" }'; printf '%s' "$section"; } > "$tmp/over.md"
out_b=$(bash "$GUARD" "$tmp/over.md" 2>&1); rc=$?
if [ "$rc" -eq 1 ]; then pass "over.md -> exit 1"; else fail "over.md -> expected 1 got $rc"; fi
row_limit=$(awk -F'\t' '$1 == "claude-md.himmel-bytes" { print $2 }' "$REPO_ROOT/limits/soft.tsv" 2>/dev/null)
if [ -n "$row_limit" ] && grep -q "over the ${row_limit} B always-on budget" <<< "$out_b" && grep -q 'claude-md.himmel-bytes' <<< "$out_b" && grep -q 'graphify.*section is excluded' <<< "$out_b"; then
    pass "over.md -> message names the budget and the exclusion"
else
    fail "over.md -> message wrong: $out_b"
fi

echo "== Case B2: upstream section bytes are free =="
{ printf '# tiny\n\n## graphify\n\n'; awk 'BEGIN { for (i = 0; i < 20000; i++) printf "x"; printf "\n" }'; } > "$tmp/bigsection.md"
bash "$GUARD" "$tmp/bigsection.md"; rc=$?
if [ "$rc" -eq 0 ]; then pass "20 KB inside the section -> exit 0"; else fail "bigsection.md -> expected 0 got $rc"; fi

echo "== Case C: env override =="
CLAUDE_MD_MAX_BYTES=3 bash "$GUARD" "$tmp/under.md" >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 1 ]; then pass "limit 3 -> under.md now refused"; else fail "limit 3 -> expected 1 got $rc"; fi
CLAUDE_MD_MAX_BYTES=99999 bash "$GUARD" "$tmp/over.md"; rc=$?
if [ "$rc" -eq 0 ]; then pass "limit 99999 -> over.md now accepted"; else fail "limit 99999 -> expected 0 got $rc"; fi

echo "== Case D: bad limit fails closed =="
CLAUDE_MD_MAX_BYTES=lots bash "$GUARD" "$tmp/under.md" >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 2 ]; then pass "CLAUDE_MD_MAX_BYTES=lots -> exit 2"; else fail "bad limit -> expected 2 got $rc"; fi

echo "== Case E: duplicate sections refused =="
printf '# tiny\n\n%s\n%s' "$section" "$section" > "$tmp/dup.md"
out_e=$(bash "$GUARD" "$tmp/dup.md" 2>&1); rc=$?
if [ "$rc" -eq 1 ]; then pass "dup.md -> exit 1"; else fail "dup.md -> expected 1 got $rc"; fi
if grep -q "2 '## graphify' headings" <<< "$out_e"; then
    pass "dup.md -> message counts the duplicates"
else
    fail "dup.md -> message wrong: $out_e"
fi

echo "== Case E2: missing section refused =="
printf '# rules\n' > "$tmp/none.md"
out_e2=$(bash "$GUARD" "$tmp/none.md" 2>&1); rc=$?
if [ "$rc" -eq 1 ]; then pass "none.md -> exit 1"; else fail "none.md -> expected 1 got $rc"; fi
if grep -q 'graphify install --platform claude' <<< "$out_e2"; then
    pass "none.md -> reinstall hint present"
else
    fail "none.md -> no reinstall hint: $out_e2"
fi
if grep -q -- ' -- then ' <<< "$out_e2"; then
    fail "none.md -> reinstall hint has the unrunnable ' -- then ' copy-paste trap"
else
    pass "none.md -> reinstall hint has no ' -- then ' copy-paste trap"
fi
if grep -q 're-price the hooks: bash scripts/lib/graphify-bin.sh price-hooks' <<< "$out_e2"; then
    pass "none.md -> re-price hint present"
else
    fail "none.md -> no re-price hint: $out_e2"
fi

echo "== Case F: missing file fails closed =="
bash "$GUARD" "$tmp/nope.md" >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 2 ]; then pass "missing file -> exit 2"; else fail "missing file -> expected 2 got $rc"; fi

echo "== Case G: repo CLAUDE.md is within budget =="
bash "$GUARD" "$REPO_ROOT/CLAUDE.md"; rc=$?
if [ "$rc" -eq 0 ]; then
    pass "repo CLAUDE.md -> exit 0 (total $(wc -c < "$REPO_ROOT/CLAUDE.md" | tr -d ' ') B)"
else
    fail "repo CLAUDE.md -> expected 0 got $rc"
fi

echo "== Case G2: subagent rule keeps the independent-review exception =="
subagent_rule=$(awk '/^## (Dispatching|Claude Code sessions)$/ { on = 1; next } /^## / { on = 0 } on' "$REPO_ROOT/CLAUDE.md")
if grep -q "reviewing another's diff is independent" <<< "$(tr '\n' ' ' <<< "$subagent_rule")"; then
    pass "subagent policy keeps the independent-review exception"
else
    fail "subagent policy lost the independent-review exception"
fi

echo "== Case G3: subagent rule splits fork from fresh child =="
if grep -q 'fork' <<< "$subagent_rule" && grep -q 'fresh child' <<< "$subagent_rule"; then
    pass "subagent policy names the fork and the fresh child"
else
    fail "subagent policy has no fork-versus-fresh routing"
fi
if grep -q 'REASON: <why>' <<< "$subagent_rule" && grep -q '\[enforced: guard-subagent-model\]' <<< "$subagent_rule" && grep -q '\[enforced: guard-t3-route\]' <<< "$subagent_rule"; then
    pass "subagent policy names the REASON: line and both guard tags"
else
    fail "subagent policy does not name the REASON: line and both guard tags"
fi
tier_rc=0
grep -q 'TIER:' <<< "$subagent_rule" || tier_rc=$?
if [ "$tier_rc" -eq 0 ]; then
    fail "subagent policy still names the retired TIER: marker"
elif [ "$tier_rc" -eq 1 ]; then
    pass "subagent policy no longer names the retired TIER: marker"
else
    fail "the TIER: marker check could not run (grep exit $tier_rc)"
fi
if grep -q 'Every dispatch carries a RETASK block with a fresh nonce' <<< "$subagent_rule"; then
    pass "subagent policy keeps the RETASK nonce rule on every dispatch"
else
    fail "subagent policy lost the RETASK nonce rule"
fi
if grep -q 'it inherits nothing' <<< "$subagent_rule"; then
    fail "subagent policy still says every child inherits nothing"
else
    pass "subagent policy no longer says every child inherits nothing"
fi
inline_sentence="As a top-tier parent, don't implement inline."
inline_tag="a chief's own code edits [enforced: orchestrator-inline-guard]"
if [[ "$subagent_rule" == *"$inline_sentence"* && "$subagent_rule" == *"$inline_tag"* ]]; then
    pass "subagent policy keeps the inline-implementation sentence byte for byte"
else
    fail "subagent policy changed the inline-implementation sentence"
fi

echo "== Case G4: one graphify routing =="
if grep -q 'this line wins over the section below' "$REPO_ROOT/CLAUDE.md"; then
    fail "CLAUDE.md still carries the 'this line wins' override"
else
    pass "CLAUDE.md carries no 'this line wins' override"
fi
if grep -E -q '(graphify|worker-graph\.sh) query "<question>"' "$REPO_ROOT/CLAUDE.md"; then
    fail "CLAUDE.md still sends a sentence to graph query"
else
    pass "CLAUDE.md sends no sentence to graph query"
fi

echo "== Case H: real claude_install is idempotent over the repo file =="
py=""
tool_dir="$(uv tool dir 2>/dev/null | tr -d '\r')"
[ -n "$tool_dir" ] && [ -x "$tool_dir/graphifyy/bin/python" ] && py="$tool_dir/graphifyy/bin/python"
install_into() {
    mkdir -p "$2"
    cp "$1" "$2/CLAUDE.md"
    if ! "$py" - "$2" <<'PY' >/dev/null
import sys, pathlib
from graphify import install
install.claude_install(project_dir=pathlib.Path(sys.argv[1]))
PY
    then
        return 1
    fi
}
outside_section() {
    awk '/^## graphify$/ { skip = 1; next } /^## / { skip = 0 } !skip' "$1"
}
if [ -n "$py" ] && "$py" -c 'import graphify.install' 2>/dev/null; then
    if ! install_into "$REPO_ROOT/CLAUDE.md" "$tmp/proj"; then
        fail "Case H: the real installer failed — idempotence unproven"
    elif cmp -s <(outside_section "$REPO_ROOT/CLAUDE.md") <(outside_section "$tmp/proj/CLAUDE.md"); then
        pass "claude_install leaves every himmel-owned byte outside the graphify section untouched"
    else
        fail "claude_install CHANGED himmel-owned text outside the graphify section"
    fi
    if install_into "$tmp/proj/CLAUDE.md" "$tmp/proj3" && cmp -s "$tmp/proj/CLAUDE.md" "$tmp/proj3/CLAUDE.md"; then
        pass "claude_install is idempotent (second install -> byte-identical)"
    else
        fail "claude_install is not idempotent over its own output"
    fi
    n=$(grep -c '^## graphify$' "$tmp/proj/CLAUDE.md")
    if [ "$n" -eq 1 ]; then pass "still exactly one section"; else fail "$n sections after install"; fi
    bash "$GUARD" "$tmp/proj/CLAUDE.md" >/dev/null 2>&1; rc=$?
    if [ "$rc" -eq 0 ]; then pass "gate green after install"; else fail "gate -> expected 0 got $rc"; fi

    echo "== Case H2: stock variants pass, himmel-text drift still fails =="
    sed '/^## graphify$/,$ s/^- .*$/- ALT STOCK WORDING./' "$REPO_ROOT/CLAUDE.md" > "$tmp/variant.md"
    if cmp -s "$REPO_ROOT/CLAUDE.md" "$tmp/variant.md"; then
        fail "H2a fixture did not mutate the section (no bullets under the heading?)"
    elif install_into "$tmp/variant.md" "$tmp/proj2" \
        && cmp -s <(outside_section "$tmp/variant.md") <(outside_section "$tmp/proj2/CLAUDE.md"); then
        pass "H2a: a stock-text variant of the section passes"
    else
        fail "H2a: a stock-text variant of the section was rejected"
    fi
    sed 's/^## WORKFLOWS$/## WORKFLOWS-DRIFT/' "$REPO_ROOT/CLAUDE.md" > "$tmp/drifted.md"
    cmp -s <(outside_section "$REPO_ROOT/CLAUDE.md") <(outside_section "$tmp/drifted.md"); cmp_rc=$?
    if [ "$cmp_rc" -eq 0 ]; then
        fail "H2b: drift outside the section compared equal — the compare has no teeth"
    elif [ "$cmp_rc" -eq 1 ]; then
        pass "H2b: drift outside the section is detected"
    else
        fail "H2b: cmp could not compare (rc=$cmp_rc) — drift detection unproven"
    fi
else
    echo "  SKIP  no uv-managed graphifyy venv — real-installer idempotence not exercised here"
fi

cm_file() { { awk -v n="$2" 'BEGIN { for (i = 0; i < n - 1; i++) printf "x"; printf "\n" }'; printf '%s' "$section"; } > "$1"; }
soft_tree() {
    mkdir -p "$1/scripts/ci" "$1/limits"
    cp "$GUARD" "$1/scripts/ci/check-claude-md-budget.sh"
    printf '# id\tlimit\tunit\tmeasure\treason\nclaude-md.himmel-bytes\t%s\tbytes\tclaude-md:himmel\tTest row.\n' "$2" > "$1/limits/soft.tsv"
}
tree_guard() { local t="$1"; shift; env -u CLAUDE_MD_MAX_BYTES bash "$t/scripts/ci/check-claude-md-budget.sh" "$@" 2>&1; }
gate_tree() {
    soft_tree "$1" "$2"
    mkdir -p "$1/scripts/guardrails"
    cp "$REPO_ROOT/scripts/guardrails/lib.sh" "$1/scripts/guardrails/lib.sh"
    git init -q "$1"
    : > "$1/.himmel-dev"
}

echo "== Case J: the limit comes from limits/soft.tsv =="
cm_file "$tmp/two-hundred.md" 200
soft_tree "$tmp/j100" 100; out_j=$(tree_guard "$tmp/j100" "$tmp/two-hundred.md"); rc=$?
if [ "$rc" -eq 1 ] && grep -q 'over the 100 B always-on budget' <<< "$out_j"; then pass "row at 100 refuses a 200-byte file"; else fail "row at 100 -> rc=$rc $out_j"; fi
soft_tree "$tmp/j300" 300; tree_guard "$tmp/j300" "$tmp/two-hundred.md" >/dev/null; rc=$?
if [ "$rc" -eq 0 ]; then pass "row at 300 passes it, CLAUDE_MD_MAX_BYTES unset"; else fail "row at 300 -> rc=$rc"; fi

echo "== Case J2: CLAUDE_MD_MAX_BYTES still wins =="
CLAUDE_MD_MAX_BYTES=50 bash "$tmp/j300/scripts/ci/check-claude-md-budget.sh" "$tmp/two-hundred.md" >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 1 ]; then pass "env 50 over a row at 300 -> refused"; else fail "env-wins -> rc=$rc"; fi

echo "== Case J3: a missing file or row fails closed =="
mkdir -p "$tmp/nosoft/scripts/ci"; cp "$GUARD" "$tmp/nosoft/scripts/ci/check-claude-md-budget.sh"
tree_guard "$tmp/nosoft" "$tmp/under.md" >/dev/null; rc=$?
if [ "$rc" -eq 2 ]; then pass "no limits/soft.tsv -> exit 2"; else fail "missing-soft-file -> rc=$rc"; fi
soft_tree "$tmp/norow" 300; printf '# id\tlimit\tunit\tmeasure\treason\nother.row\t5\tbytes\tclaude-md:himmel\tTest row.\n' > "$tmp/norow/limits/soft.tsv"
tree_guard "$tmp/norow" "$tmp/under.md" >/dev/null; rc=$?
if [ "$rc" -eq 2 ]; then pass "no claude-md.himmel-bytes row -> exit 2"; else fail "missing-row -> rc=$rc"; fi

echo "== Case K: gate mode reads the index, and only for a staged CLAUDE.md =="
gate_tree "$tmp/kidx" 300
cm_file "$tmp/kidx/CLAUDE.md" 200
git -C "$tmp/kidx" add limits/soft.tsv CLAUDE.md
printf '# id\tlimit\tunit\tmeasure\treason\nclaude-md.himmel-bytes\t100\tbytes\tclaude-md:himmel\tEdited later.\n' > "$tmp/kidx/limits/soft.tsv"
(cd "$tmp/kidx" && env -u CLAUDE_MD_MAX_BYTES bash scripts/ci/check-claude-md-budget.sh >/dev/null 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then pass "staged row 300 wins over a working copy at 100"; else fail "gate-reads-index -> rc=$rc"; fi
gate_tree "$tmp/kidx2" 150
cm_file "$tmp/kidx2/CLAUDE.md" 200
git -C "$tmp/kidx2" add limits/soft.tsv CLAUDE.md
printf '# id\tlimit\tunit\tmeasure\treason\nclaude-md.himmel-bytes\t300\tbytes\tclaude-md:himmel\tEdited later.\n' > "$tmp/kidx2/limits/soft.tsv"
(cd "$tmp/kidx2" && env -u CLAUDE_MD_MAX_BYTES bash scripts/ci/check-claude-md-budget.sh >/dev/null 2>&1); rc=$?
if [ "$rc" -eq 1 ]; then pass "staged row 150 refuses a 200-byte CLAUDE.md though the working copy says 300"; else fail "gate-reads-index (refusal) -> rc=$rc"; fi
gate_tree "$tmp/kunrel" 300
rm -rf "$tmp/kunrel/limits"
printf 'hello\n' > "$tmp/kunrel/README.md"; git -C "$tmp/kunrel" add README.md
(cd "$tmp/kunrel" && env -u CLAUDE_MD_MAX_BYTES bash scripts/ci/check-claude-md-budget.sh >/dev/null 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then pass "CLAUDE.md not staged, no limits/ -> exit 0, nothing read"; else fail "unrelated-no-read -> rc=$rc"; fi

echo "== Case L: --count prints the himmel bytes and reads no limit =="
printf 'abc\n## graphify\nzzz\n## Next\nq\n' > "$tmp/count.md"
out_l=$(tree_guard "$tmp/nosoft" --count "$tmp/count.md"); rc=$?
if [ "$rc" -eq 0 ] && [ "$out_l" = "14" ]; then pass "--count -> 14, exit 0, no soft file needed"; else fail "count-mode -> rc=$rc out=$out_l"; fi

echo "== Case M: the over message names the row on its own line =="
if grep -qE '^.*limits/soft\.tsv.*claude-md\.himmel-bytes|^.*claude-md\.himmel-bytes.*limits/soft\.tsv' <<< "$out_j" \
    && grep -q 'is 200 B of himmel content' <<< "$out_j" && grep -q 'over the 100 B always-on budget' <<< "$out_j"; then
    pass "recipe line plus the two parsed phrases"
else
    fail "recipe-line -> $out_j"
fi

echo "== Case N: a retired row skips the byte count only =="
soft_tree "$tmp/nret" 300; printf '# id\tlimit\tunit\tmeasure\treason\nclaude-md.himmel-bytes\t-\tbytes\tclaude-md:himmel\tRetired.\n' > "$tmp/nret/limits/soft.tsv"
tree_guard "$tmp/nret" "$tmp/over.md" >/dev/null; rc=$?
if [ "$rc" -eq 0 ]; then pass "retired row, oversized file with one graphify section -> exit 0"; else fail "retired-row-skips-bytes -> rc=$rc"; fi
{ awk 'BEGIN { for (i = 0; i < 20000; i++) printf "x"; printf "\n" }'; } > "$tmp/nograph.md"
tree_guard "$tmp/nret" "$tmp/nograph.md" >/dev/null; rc=$?
if [ "$rc" -eq 1 ]; then pass "retired row, no graphify section -> exit 1"; else fail "retired row, no section -> rc=$rc"; fi

echo
if [ "$failures" -eq 0 ]; then echo "ALL PASS"; else echo "$failures FAILURE(S)"; fi
exit $(( failures > 0 ? 1 : 0 ))
