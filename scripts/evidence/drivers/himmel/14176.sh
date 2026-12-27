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
  python3 -I - "$1" "$2" <<'PY'
import os, re, sys

root, missing_ok = sys.argv[1], sys.argv[2] == "missing-ok"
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
        if missing_ok:
            continue
        print(f"{rel} is missing, so it was not searched.")
        sys.exit(2)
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

out="$(search_leftovers "$tree" all-present)"
case $? in
  0) ;;
  1) printf '%s\n' "$out" | cut -d: -f1 | sort | uniq -c | awk '{ print "Old names in " $2 " on " $1 " lines." }'
     fail "$(printf '%s\n' "$out" | wc -l | tr -d ' ') old names are left in files that should be repaired." ;;
  *) fail "the search for old names did not finish. $out" ;;
esac

for gone in \
  scripts/docs/check-old-terms.sh \
  scripts/docs/test-check-old-terms.sh \
  scripts/docs/old-terms-baseline.tsv; do
  [ ! -e "$tree/$gone" ] || fail "removed file still exists: $gone"
done

named="$(python3 -I - "$tree" <<'PY'
import os, sys

root = sys.argv[1]
allowed = {
    "scripts/ci/suite-durations.tsv",
    "scripts/docs/test-docs-dropped-terms.sh",
    "scripts/evidence/drivers/himmel/14176.sh",
}
searched, found = 0, []
for folder, dirs, files in os.walk(root):
    dirs[:] = [d for d in dirs if d not in (".git", "node_modules")]
    for name in files:
        path = os.path.join(folder, name)
        rel = os.path.relpath(path, root)
        if rel in allowed or not os.path.isfile(path):
            continue
        with open(path, "rb") as f:
            data = f.read()
        searched += 1
        if b"check-old-terms" in data or b"old-terms-baseline" in data:
            found.append(rel)
for rel in ("docs/internals/rename-procedure.md", "scripts/eval/prose-ablation/marks/D2-internals.tsv"):
    if not os.path.isfile(os.path.join(root, rel)):
        sys.exit(f"{rel} is missing.")
if searched < 1000:
    sys.exit("fewer than 1000 files were searched.")
print("\n".join(sorted(found)))
PY
)" || fail "the search of the whole tree did not finish"
[ -z "$named" ] || { printf '%s\n' "$named"; fail "the files above still name the removed check"; }

for kept in check-rename-diff.sh check-doc-literals.sh; do
  grep -Fq "scripts/ci/$kept" "$tree/docs/internals/rename-procedure.md" || fail "docs/internals/rename-procedure.md lost $kept"
done

grep -Fq 'prove is chief-only - a chief-spawned worker or relay' "$tree/scripts/handover/chief-kit/current-base-interaction.sh" \
  || fail "current-base-interaction.sh missing repaired chief-only refusal"

mkdir -p "$w/plant/docs/guide/dev-graph"
printf '{"condition":"marker cleared via %s"}\n' "clear-cr-marker.sh" > "$w/plant/docs/guide/dev-graph/graph.json" # old-term-ok: planted old name control
planted="$(search_leftovers "$w/plant" missing-ok)"
[ $? -eq 1 ] || fail "control failed: hygiene search missed planted old name"
grep -Fq 'clear-cr-marker.sh' <<<"$planted" || fail "control failed: planted output did not name clear-cr-marker.sh" # old-term-ok: planted old name control

repo="$w/repo"
g() { git -C "$repo" -c user.name=proof -c user.email=proof -c commit.gpgsign=false "$@"; }
page() { printf '%s\n' "$1" > "$repo/docs/page.md" && g add docs/page.md && g commit -q -m page; }
rename_diff() { (cd "$repo" && env -u PRE_COMMIT_TO_REF bash "$tree/scripts/ci/check-rename-diff.sh" start) > "$w/out" 2>&1; }
doc_literals() { bash "$tree/scripts/ci/check-doc-literals.sh" --root "$repo" > "$w/out" 2>&1; }

unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
{ mkdir -p "$repo/docs" && git init -q "$repo" && page "Start." && g branch start; } || fail "no scratch repository"

# shellcheck disable=SC2016  # the backticks are page text
page 'A worker starts. Run `tick.sh --verbose` now.' || fail "no good page"
rename_diff || fail "check-rename-diff.sh refuses a page without old names"
doc_literals || fail "check-doc-literals.sh refuses an option that tick.sh has"

# shellcheck disable=SC2016  # the backticks are page text
page 'A wave starts. Run `tick.sh --no-such-option` now.' || fail "no bad page" # old-term-ok: planted old name control
rename_diff; rc=$?
{ [ "$rc" -eq 1 ] && grep -Fq 'docs/page.md:1' "$w/out"; } || fail "check-rename-diff.sh does not refuse a planted old name"
doc_literals; rc=$?
{ [ "$rc" -eq 1 ] && grep -Fq 'no-such-option' "$w/out"; } || fail "check-doc-literals.sh does not refuse an option that tick.sh lacks"

echo "1. The three files of the removed check are gone, and no other file in the tree names it, apart from the protected duration list and the test of the removal."
echo "2. All 12 repaired files were found and searched, with 0 old names left."
echo "3. The same search finds a planted old name: $planted"
echo "4. check-rename-diff.sh passes a clean page and refuses a planted old name."
echo "5. check-doc-literals.sh passes a real option and refuses an invented one."
echo "EVIDENCE-CLAIM holds"
exit 0
