#!/usr/bin/env bash
# evidence: the brief generator no longer withholds a key on the retired phase:waiting label (a wait is a ticket-hold.sh hold, the held label) and its ship step makes the worker run pr-check-prepublish.sh check, and get the prepublish certificate, before the push and PR.
# verify: fix
# mutate: scripts/handover/chief-kit/gen-briefs.py::> 4. Ship: commit `{commit}`; FIRST-commit trailers `Platforms tested: linux` (shell/script diffs), `Security reviewed: manual — <what you checked>` (non-docs code); `## Ticket coverage` in the PR body (`ready-check.sh --only 7 <pr>`); {shipct}. /pr-check (≤3 rounds; the moment you mark a finding agreed or fixed, write its `SWEEP [<id>@<head>] class=… :: sites=…` line (a one-site finding: `:: single-site search=git grep …`) with `bash scripts/cr/write-verdicts.sh sweep --branch <b> --from-file <f>`, else `clear-review-marker.sh` refuses with exit 14), before the push run `bash "$HIMMEL_REPO/scripts/cr/pr-check-prepublish.sh" check --title-file <title> --body-file <body>` (title and body saved outside the worktree) until it passes: its prepublish certificate is what lets you push and open the PR, and a later commit needs a fresh check; then push, open the PR, CI green, `ready-check.sh <pr> <full-head>`, then write the `READY <pr> <full-40-hex-head> GREEN` bullet with `append-results.sh` (a bullet only, never a message, as the preface says: the chief's waiter wakes the chief on it and shows it the bullet's text). {judge} {shipmerge} `bash scripts/handover/wrap-subtree-check.sh --queue-doc {doc}`.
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
