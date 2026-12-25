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

cat >"$w/preflight.sh" <<'EOF'
#!/usr/bin/env bash
echo PROCEED
EOF
cat >"$w/claude-err.sh" <<'EOF'
#!/usr/bin/env bash
python3 -I -c 'import json,os,sys
fx = json.load(open(sys.argv[1]))["fixtures"][0]
d = {"to": fx["to"], "message": fx["expected"]}
print(json.dumps({"type": "result", "is_error": True, "total_cost_usd": 0.001, "result": json.dumps(d),
                  "usage": {"input_tokens": 10, "cache_read_input_tokens": 100, "cache_creation_input_tokens": 0, "output_tokens": 5}}))' "$EV_FX"
EOF
chmod +x "$w/preflight.sh" "$w/claude-err.sh"
HIMMEL_BILLED_OK=1 EV_FX="$fx" RELAY_COST_PREFLIGHT="$w/preflight.sh" RELAY_COST_CLAUDE="$w/claude-err.sh" \
    bash scripts/eval/relay-cost/run.sh --out "$w/out-err" --fixtures "$fx" --arms haiku --max-calls 1 >"$w/err.log" 2>&1 || true
err_pass="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["pass"])' "$w/out-err/haiku/succession-1.result.json")" || fail "missing errored result row"
[ "$err_pass" = "False" ] || fail "errored call with matching reply was marked pass=$err_pass"
grep -q '^haiku FAIL' "$w/err.log" || fail "errored call did not log haiku FAIL"
echo "3. errored call with matching reply recorded pass=$err_pass"

mkdir -p "$w/rep/sonnet" "$w/rep/haiku"
python3 -I -c 'import json,sys
json.dump({"id": "go-1", "pass": True, "cost_eq_cold": 400.0, "cost_eq_warm": 200.0, "cost_usd": 0.02}, open(sys.argv[1], "w"))
json.dump({"id": "go-2", "pass": False, "cost_eq_cold": None, "cost_eq_warm": None, "cost_usd": None}, open(sys.argv[2], "w"))
json.dump({"id": "go-1", "pass": True, "cost_eq_cold": 200.0, "cost_eq_warm": 100.0, "cost_usd": 0.01}, open(sys.argv[3], "w"))' \
    "$w/rep/sonnet/go-1.result.json" "$w/rep/sonnet/go-2.result.json" "$w/rep/haiku/go-1.result.json"
rep="$(python3 -I scripts/eval/relay-cost/relay_cost.py report --runs "$w/rep" --fixtures "$fx")" || fail "report failed"
grep -qF '| sonnet | 2 | 50% | 400* | 200* | 0.02000* | 100%* | 100%* |' <<<"$rep" || fail "sonnet row missing unpriced * on percent columns: $rep"
grep -qF '| haiku | 1 | 100% | 200 | 100 | 0.01000 | 50%* | 50%* |' <<<"$rep" || fail "haiku row missing * on percent columns against unpriced sonnet: $rep"
echo "4. report marked percent columns with * for both unpriced sonnet and compared haiku"
echo "EVIDENCE-CLAIM holds"
