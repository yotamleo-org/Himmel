#!/usr/bin/env bash
# evidence: proof_staging.description_of keeps DoD and Proof after an inner ## heading in a ticket description while still stopping at ## Comments
# verify: fix
# mutate: scripts/handover/chief-kit/proof_staging.py::m = re.search(r'^## Description\r?\n(.*?)(?=^## Comments[ \t]*\r?$|\Z)', mirror_text, re.M | re.S)
# not-shown: live Jira mirror sync (https://developer.atlassian.com/cloud/jira/platform/rest/v3/); fixture passes synthetic mirror markdown directly to proof_staging.description_of
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
src="$PWD/scripts/handover/chief-kit/proof_staging.py"
[ -f "$src" ] || fail "proof_staging.py missing"

out=$(python3 -I - "$src" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location('proof_staging', sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)

with_inner = (
    "---\nkey: DEMO-1\n---\n# DEMO-1: t\n\n## Description\n\nIntro\n\n## Notes\n\nDetails\n\n"
    "DoD\n- row is green\n\nProof\n- red before, green after\n\n## Comments\n\ncomment-only\n"
)
got = mod.description_of(with_inner)
print("with_inner:", repr(got))
if "DoD" not in got or "Proof" not in got or "comment-only" in got:
    sys.exit(1)

comments_only = (
    "---\nkey: DEMO-2\n---\n# DEMO-2: t\n\n## Description\n\nIntro only\n\n## Comments\n\n"
    "DoD\n- row is green\n\nProof\n- red before\n"
)
got2 = mod.description_of(comments_only)
print("comments_only:", repr(got2))
if "DoD" in got2 or "Proof" in got2:
    sys.exit(2)
PY
) || { printf '%s\n' "$out"; fail "description_of truncated at inner heading or leaked comments"; }

printf '%s\n' "$out"
echo "EVIDENCE-CLAIM holds"
