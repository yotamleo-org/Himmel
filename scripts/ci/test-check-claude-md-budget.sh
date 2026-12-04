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
if grep -q 'over the 6144 B always-on budget' <<< "$out_b" && grep -q 'graphify.*section is excluded' <<< "$out_b"; then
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
subagent_rule=$(awk '/^### Subagent policy/ { on = 1; next } /^### / { on = 0 } on' "$REPO_ROOT/CLAUDE.md")
if grep -q 'did not author' <<< "$subagent_rule"; then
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
if grep -q 'ROUTE:. line is denied. \[enforced: guard-subagent-model\]' <<< "$subagent_rule" && grep -q 'ESCALATION: <reason>' <<< "$subagent_rule"; then
    pass "subagent policy names the ROUTE: line check and the ESCALATION: marker"
else
    fail "subagent policy does not name the ROUTE: line check and the ESCALATION: marker"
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
inline_sentence=$'Inline\nimplementation on a top-tier parent is the anti-pattern. [enforced: orchestrator-inline-guard]'
if [[ "$subagent_rule" == *"$inline_sentence"* ]]; then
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
for cand in "$tool_dir/graphifyy/Scripts/python.exe" "$tool_dir/graphifyy/bin/python"; do
  [ -n "$tool_dir" ] && [ -x "$cand" ] && { py="$cand"; break; }
done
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

echo
if [ "$failures" -eq 0 ]; then echo "ALL PASS"; else echo "$failures FAILURE(S)"; fi
exit $(( failures > 0 ? 1 : 0 ))
