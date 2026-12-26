#!/usr/bin/env bash
# evidence: the brief generator no longer withholds a key on the retired phase:waiting label (a wait is a ticket-hold.sh hold, the held label) and its ship step makes the worker run pr-check-prepublish.sh check, and get the prepublish certificate, before the push and PR.
# verify: fix
# mutate: scripts/handover/chief-kit/gen-briefs.py::> 4. Ship: commit `{commit}`; FIRST-commit trailers
# not-shown: the full chief-kit brief suite test-gen-briefs.sh, which covers every brief the generator writes (https://www.gnu.org/software/bash/manual/bash.html)
# shellcheck disable=SC2016,SC2034,SC2154,SC2329
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
gen="$PWD/scripts/handover/chief-kit/gen-briefs.py"
[ -f "$gen" ] || fail "no brief generator"
w="$(mktemp -d "${TMPDIR:?}/ev-13093.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

cat > "$w/probe.py" <<'PYEOF'
import importlib.util
import sys

spec = importlib.util.spec_from_file_location('gen_briefs', sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
got = mod.classify(['phase:waiting'], None, None, [], False, False, [], False, False, None, None, ['x'], key='K-1')
print('classify phase:waiting ->', got[0])
held = mod.classify(['held'], None, None, [], False, False, [], False, False, None, None, ['x'], key='K-1')
print('classify held ->', held[0])
sys.exit(0 if got[0] == 'build' and held[0] == 'held' else 1)
PYEOF

python3 -I "$w/probe.py" "$gen" || fail "a phase:waiting key is not briefed as build, or a held key is not withheld"

ship="$(grep -F '4. Ship: commit' "$gen")"
[ -n "$ship" ] || fail "no ship step in the brief template"
case "$ship" in
*'pr-check-prepublish.sh" check --title-file <title> --body-file <body>'*'prepublish certificate'*) echo "ship step: runs the prepublish check and names the certificate" ;;
*) fail "the ship step does not make the worker run pr-check-prepublish.sh check" ;;
esac
echo "EVIDENCE-CLAIM holds"
