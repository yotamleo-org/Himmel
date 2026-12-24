#!/usr/bin/env bash
# verify: feature
# evidence: judge-desk-compare.py counts a head where the chief's judge said NO-GO and the desk's judge said GO as MISSED.
# mutate: scripts/handover/chief-kit/judge-desk-compare.py::if chief == 'NO-GO' and mine != 'NO-GO':
# not-shown: a live desk, a live chief judge and a real judge request, which the shadow run needs (https://docs.claude.com/en/docs/claude-code/sub-agents)
# shellcheck disable=SC2016
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

ROOT="$(cd "${EVIDENCE_REPO:-.}" && pwd)" || fail "no checkout"
KIT="$ROOT/scripts/handover/chief-kit"
SUT="judge-desk-compare.py"
[ -f "$KIT/$SUT" ] || fail "no comparator at this ref"
w="$(mktemp -d "${TMPDIR:?}/ev-11268.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT

B="$w/root/user/bucket"
D="$B/judge-desk"
mkdir -p "$D" "$B/verdicts/a1" "$w/projects" "$w/deskwt"
H=0000000000000000000000000000000000000001
printf '# worker\n\n## Results\n\n- 09:55 LIVE — JUDGE-REQUEST 1 %s sent\n' "$H" > "$w/worker.md"
printf '{"schema":1,"workers":[{"doc":"%s","lane":"native"}]}\n' "$w/worker.md" > "$B/chief.fleet.json"
TZ=UTC HIMMEL_TEST_FIXTURE=1 JUDGE_QUEUE_NOW=1795860000 bash "$KIT/judge-queue.sh" scan --bucket "$B" --since 2026-11-28T00:00:00+00:00 > "$w/queue" 2>&1 \
    || fail "the queue did not take the request"
grep -q "QUEUED 1 $H" "$w/queue" || fail "the queue did not take the request"
printf '{"schema":1,"kind":"claim","run":"r1","pr":1,"head":"%s","desk_session":"d1","dispatched_at":"2026-11-28T09:57:00+00:00"}\n{"schema":1,"kind":"end","run":"r1","outcome":"GO","agent":"a","prompt_matches":true}\n' "$H" > "$D/desk-runs.jsonl"
printf 'written-at: 2026-11-28T10:05:00Z\n\n## Verdict\n\n**NO-GO** for head `%s`.\n\npr: 1\n' "$H" > "$B/verdicts/a1/judge.md"

echo "1. compare one request: the chief's judge said NO-GO, the desk's judge said GO"
python3 -I "$KIT/$SUT" --bucket "$B" --since 2026-11-28T00:00:00+00:00 --desk-worktree "$w/deskwt" --projects "$w/projects" > "$w/out" 2>&1 \
    || fail "the comparator did not run"
sed 's/^/   /' "$w/out"

grep -q "missed=1" "$w/out" || fail "the NO-GO was not counted as MISSED"
echo "EVIDENCE-CLAIM holds"
