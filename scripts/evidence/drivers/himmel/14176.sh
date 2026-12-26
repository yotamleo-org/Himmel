#!/usr/bin/env bash
# evidence: scripts/docs/check-old-terms.sh, its test, its baseline and all unprotected references to them are gone, the 12 unprotected files with real old-term leftovers are repaired (none remain), the hygiene search catches a planted old name, and check-rename-diff.sh and check-doc-literals.sh still work
# verify: fix
# mutate: scripts/handover/chief-kit/current-base-interaction.sh::prove is chief-only - a chief-spawned worker or relay
# not-shown: scripts/config-ui/agui/fleet.ts (left for a page change), protected files (scripts/ci/suite-durations.tsv and trust/core files listed in the PR packet), and live GitHub Actions runs (https://docs.github.com/en/actions)
set -uo pipefail
export LC_ALL=C

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

tree="${EVIDENCE_REPO:-$PWD}"
[ -f "$tree/scripts/lib/rename-aliases.tsv" ] || fail "run from the repository root"

w="$(mktemp -d "${TMPDIR:?}/ev-14176.XXXXXX")" || fail "no scratch directory" # prim-ok: standalone evidence driver
trap 'rm -rf "$w"' EXIT

search_leftovers() {
  local root="$1"
  python3 -I - "$root" <<'PY'
import os, re, sys

root = sys.argv[1]
checks = [
    (".claude/agents/brief-drafter.md", r"(?i)\bwave\b", r"(?i)parallel waves?"), # old-term-ok: hygiene search target
    ("docs/guide/dev-graph/graph.json", r"clear-cr-marker\.sh|worker session|\bwaves, chains\b", None), # old-term-ok: hygiene search target
    ("docs/internals/provider-resilience-playbook.md", r"(?i)\bwaves?\b", r"(?i)parallel waves?"), # old-term-ok: hygiene search target
    ("scripts/eval/chief-wake-classes.py", r"headed-arm-leg\.sh", r"headed-arm-\(\?:leg\|worker\)"), # old-term-ok: hygiene search target
    ("scripts/handover/chief-kit/chief-duty-sweep.sh", r"relaunch the leg", None), # old-term-ok: hygiene search target
    ("scripts/handover/chief-kit/current-base-interaction.sh", r"console leg or relay", None), # old-term-ok: hygiene search target
    ("scripts/handover/chief-kit/test-headed-arm-worker.sh", r"/bank-preflight\.sh", None), # old-term-ok: hygiene search target
    ("scripts/handover/chief-kit/tests/testlib-headed-arm-worker.sh", r"skipped-bank-preflight\.sh", None), # old-term-ok: hygiene search target
    ("scripts/handover/chief-kit/worker-event.sh", r"`## Live state` legs: line", None), # old-term-ok: hygiene search target
    ("scripts/handover/konsole-macos.sh", r"TABTITLE:-leg", None), # old-term-ok: hygiene search target
    ("templates/luna-second-brain/.gitignore", r"(?i)\blegs?\b", None), # old-term-ok: hygiene search target
    ("templates/luna-second-brain/.pre-commit-config.yaml", r"roadmap console", None), # old-term-ok: hygiene search target
]

hits = []
for rel, pat, mask in checks:
    p = os.path.join(root, rel)
    if not os.path.isfile(p):
        continue
    rx = re.compile(pat)
    mrx = re.compile(mask) if mask else None
    with open(p, encoding="utf-8", errors="replace") as f:
        for i, line in enumerate(f, 1):
            hay = mrx.sub(" ", line) if mrx else line
            if rx.search(hay):
                hits.append(f"{rel}:{i}: {line.strip()[:120]}")
for h in hits:
    print(h)
sys.exit(1 if hits else 0)
PY
}

out="$(search_leftovers "$tree")" || fail "$(printf '%s\n' "$out" | wc -l | tr -d ' ') old names are left in files that should be repaired."

for gone in \
  scripts/docs/check-old-terms.sh \
  scripts/docs/test-check-old-terms.sh \
  scripts/docs/old-terms-baseline.tsv; do
  [ ! -e "$tree/$gone" ] || fail "removed file still exists: $gone"
done

grep -Fq 'check-old-terms' "$tree/docs/internals/rename-procedure.md" && fail "docs/internals/rename-procedure.md still mentions check-old-terms"
grep -Fq 'old-terms-baseline' "$tree/docs/internals/rename-procedure.md" && fail "docs/internals/rename-procedure.md still mentions old-terms-baseline"
grep -Fq 'scripts/ci/check-rename-diff.sh' "$tree/docs/internals/rename-procedure.md" || fail "docs/internals/rename-procedure.md lost check-rename-diff.sh"
grep -Fq 'scripts/ci/check-doc-literals.sh' "$tree/docs/internals/rename-procedure.md" || fail "docs/internals/rename-procedure.md lost check-doc-literals.sh"
grep -Fq 'check-old-terms' "$tree/scripts/eval/prose-ablation/marks/D2-internals.tsv" && fail "D2-internals.tsv still references check-old-terms"
grep -Fq 'old-terms-baseline' "$tree/scripts/eval/prose-ablation/marks/D2-internals.tsv" && fail "D2-internals.tsv still references old-terms-baseline"

grep -Fq 'prove is chief-only - a chief-spawned worker or relay' "$tree/scripts/handover/chief-kit/current-base-interaction.sh" \
  || fail "current-base-interaction.sh missing repaired chief-only refusal"

mkdir -p "$w/plant/docs/guide/dev-graph"
printf '{"condition":"marker cleared via %s"}\n' "clear-cr-marker.sh" > "$w/plant/docs/guide/dev-graph/graph.json" # old-term-ok: planted old name control
planted="$(search_leftovers "$w/plant")" && fail "control failed: hygiene search missed planted old name"
printf '%s\n' "$planted" | grep -Fq 'clear-cr-marker.sh' || fail "control failed: planted output did not name clear-cr-marker.sh" # old-term-ok: planted old name control

[ -r "$tree/scripts/ci/check-rename-diff.sh" ] || fail "scripts/ci/check-rename-diff.sh missing"
[ -r "$tree/scripts/ci/check-doc-literals.sh" ] || fail "scripts/ci/check-doc-literals.sh missing"

bash "$tree/scripts/ci/check-doc-literals.sh" --list-accept >/dev/null || fail "check-doc-literals.sh --list-accept failed"

echo "1. check-old-terms removed (3 files gone, rename-procedure.md and D2-internals.tsv clean)"
echo "2. 12 unprotected files scanned: 0 unrepaired old-term leftovers"
echo "3. planted old name caught: $planted"
echo "4. check-rename-diff.sh and check-doc-literals.sh --list-accept intact"
echo "EVIDENCE-CLAIM holds"
exit 0
