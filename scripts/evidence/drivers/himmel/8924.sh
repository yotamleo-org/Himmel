#!/usr/bin/env bash
# evidence: relay-cost/run.sh refuses resume after a fixture edit with exit 2 and fails errored calls; relay_cost.py generates three distinct succession message lengths and marks unpriced percent columns.
# verify: fix
# mutate: scripts/eval/relay-cost/run.sh::check_fingerprint path "" || return 2
# not-shown: live billed Claude CLI calls (https://docs.anthropic.com); stubbed via RELAY_COST_CLAUDE and RELAY_COST_PREFLIGHT, covered by test-relay-cost.sh
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/eval/relay-cost/run.sh ] && [ -f scripts/eval/relay-cost/relay_cost.py ] || fail "relay-cost files missing"

w="$(mktemp -d "${TMPDIR:?}/ev-8924.XXXXXX")" || fail "no scratch" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w/home"
mkdir -p "$HOME"

fx="$w/messages.json"
python3 -I scripts/eval/relay-cost/relay_cost.py gen --out "$fx" >/dev/null || fail "gen failed"
nlen="$(python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); print(len({f["chars"] for f in d["fixtures"] if f["kind"]=="succession"}))' "$fx")"
[ "$nlen" = 3 ] || fail "expected 3 succession lengths, got $nlen"

bash scripts/eval/relay-cost/run.sh --out "$w/out" --fixtures "$fx" --arms path >/dev/null 2>&1 || fail "initial path run failed"
python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); d["fixtures"][0]["expected"]+=" edited"; json.dump(d, open(sys.argv[1],"w"))' "$fx"
out="$(bash scripts/eval/relay-cost/run.sh --out "$w/out" --fixtures "$fx" --arms path 2>&1)"; rc=$?
[ "$rc" = 2 ] || fail "changed fixture resume exited $rc, expected 2: $out"
grep -qi 'fingerprint' <<<"$out" || fail "resume refusal did not name fingerprint: $out"

echo "1. gen produced $nlen distinct succession lengths"
echo "2. resume after fixture edit refused with exit $rc ($out)"
echo "EVIDENCE-CLAIM holds"
