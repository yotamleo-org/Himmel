#!/usr/bin/env bash
# evidence: A handoff line that is only the template's hint in angle brackets is not listed as owed by the operator, while a real item and a bracketed https link are still listed.
# verify: fix
# mutate: scripts/handover/chief-kit/tracker.py::r'|<(?!
# not-shown: the status page in a browser and a live handover folder (https://spec.commonmark.org/0.31.2/#autolinks)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $*"; exit 1; }
root="$(pwd -P)"
kit="$root/scripts/handover/chief-kit"
[ -f "$kit/tracker.py" ] || fail "there is no tracker in this tree"
w="$(mktemp -d "${TMPDIR:?}/ev-10823.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/state" "$w/handover"
export HOME="$w/home" TICK_STATE_DIR="$w/state" JIRA_PROJECT_KEY=DEMO

printf '%s\n' '## Open operator items' '' \
    '<What only the operator can do: a merge, a credential, a dashboard flip.>' \
    '- approve the held spend' \
    '- <https://example.invalid/approve>' > "$w/handover/chief-HANDOFF.md"
printf '## Live state\n' > "$w/handover/chief.md"

python3 -B - "$kit" "$w/handover" <<'PY' || fail "the owed list is wrong"
import importlib.util, sys
spec = importlib.util.spec_from_file_location('tracker', sys.argv[1] + '/tracker.py')
t = importlib.util.module_from_spec(spec); spec.loader.exec_module(t)
t.round_status_all = lambda _: {'cap': 3, 'classes': [], 'keys': {}}
items, _, _, chief, _ = t.operator_owed(sys.argv[2], sys.argv[2] + '/chief.md', 'v1', {}, {})
got = [r[2] for r in items + chief if r[0] == 'handoff']
print('listed as owed:', got)
sys.exit(0 if got == ['- approve the held spend', '- <https://example.invalid/approve>'] else 1)
PY
echo "EVIDENCE-CLAIM holds"
