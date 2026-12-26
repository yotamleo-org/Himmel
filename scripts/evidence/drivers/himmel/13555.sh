#!/usr/bin/env bash
# verify: fix
# mutate: scripts/eval/worker-digest/worker-digest.ts::if ("toolCallId" in e && forkedCalls.has(e.toolCallId)) continue;
# tools: bun
# evidence: A failed call copied into a forked session journal with a forkedFrom mark counts once across worker-digest.ts, worker_ledger.py, and tool-health.mjs, and the Read failure rate is 2 of 3.
# not-shown: Real Claude project directories, host ledgers, a .git index inside the archived sandbox checkout, and copied lines that carry no forkedFrom mark (the driver digests two made-up session journals in scratch storage).
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
for f in scripts/eval/worker-digest/worker-digest.ts scripts/eval/worker-digest/worker_ledger.py scripts/eval/worker-digest/tool-health.mjs; do
  [ -f "$f" ] || fail "missing $f at this ref"
done

w="$(mktemp -d "${TMPDIR:?}/ev-13555.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/st" "$w/home" || fail "cannot prepare scratch directories"

p_sid="13555000-0000-4000-8000-000000000101"
f_sid="13555000-0000-4000-8000-000000000102"

cat >"$w/$p_sid.jsonl" <<EOF
{"type":"user","uuid":"u1","message":{"role":"user","content":"Check files."},"sessionId":"$p_sid","timestamp":"2026-10-07T12:00:01.000Z","isSidechain":false}
{"type":"assistant","uuid":"a1","message":{"model":"claude-opus-5-6","id":"msg_1","role":"assistant","content":[{"type":"tool_use","id":"toolu_shared1","name":"Read","input":{"file_path":"/repo/missing-a.txt"}}]},"sessionId":"$p_sid","timestamp":"2026-10-07T12:00:02.000Z","isSidechain":false}
{"type":"user","uuid":"u2","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_shared1","content":"File does not exist.","is_error":true}]},"sessionId":"$p_sid","timestamp":"2026-10-07T12:00:03.000Z","isSidechain":false}
{"type":"assistant","uuid":"a2","message":{"model":"claude-opus-5-6","id":"msg_2","role":"assistant","content":[{"type":"tool_use","id":"toolu_ok1","name":"Read","input":{"file_path":"/repo/ok.txt"}}]},"sessionId":"$p_sid","timestamp":"2026-10-07T12:00:04.000Z","isSidechain":false}
{"type":"user","uuid":"u3","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_ok1","content":"ok","is_error":false}]},"sessionId":"$p_sid","timestamp":"2026-10-07T12:00:05.000Z","isSidechain":false}
EOF

P_FILE="$w/$p_sid.jsonl" F_FILE="$w/$f_sid.jsonl" P_SID="$p_sid" F_SID="$f_sid" python3 -c '
import json, os
with open(os.environ["P_FILE"], encoding="utf-8") as src, open(os.environ["F_FILE"], "w", encoding="utf-8") as dst:
    for line in src:
        r = json.loads(line)
        r["sessionId"] = os.environ["F_SID"]
        r["forkedFrom"] = {"sessionId": os.environ["P_SID"], "messageUuid": r["uuid"]}
        dst.write(json.dumps(r, separators=(",", ":")) + "\n")
' || fail "cannot write copied fork lines"
{
  printf '%s\n' "{\"type\":\"assistant\",\"uuid\":\"a3\",\"message\":{\"model\":\"claude-opus-5-6\",\"id\":\"msg_3\",\"role\":\"assistant\",\"content\":[{\"type\":\"tool_use\",\"id\":\"toolu_fork2\",\"name\":\"Read\",\"input\":{\"file_path\":\"/repo/missing-b.txt\"}}]},\"sessionId\":\"$f_sid\",\"timestamp\":\"2026-10-07T12:00:06.000Z\",\"isSidechain\":false}" &&
  printf '%s\n' "{\"type\":\"user\",\"uuid\":\"u4\",\"message\":{\"role\":\"user\",\"content\":[{\"type\":\"tool_result\",\"tool_use_id\":\"toolu_fork2\",\"content\":\"File does not exist.\",\"is_error\":true}]},\"sessionId\":\"$f_sid\",\"timestamp\":\"2026-10-07T12:00:07.000Z\",\"isSidechain\":false}"
} >>"$w/$f_sid.jsonl" || fail "cannot append fork call"
: >"$w/no-denials.jsonl"

copied_lines="$(wc -l <"$w/$p_sid.jsonl" | tr -d ' ')"
marked_lines="$(grep -c '"forkedFrom"' "$w/$f_sid.jsonl" || true)"
grep -q '"toolu_shared1"' "$w/$f_sid.jsonl" || fail "forked journal is missing toolu_shared1"
[ "$marked_lines" = "$copied_lines" ] || fail "forked journal has $marked_lines forkedFrom lines, expected $copied_lines"

export HOME="$w/home"
export RUN_HOOK_CHAIN_SKIP_LOG="$w/no-skips.jsonl"
export RUN_HOOK_CHAIN_RUN_LOG="$w/no-runs.jsonl"
export HIMMEL_CGROUP_EVENTS_LEDGER="$w/no-cgroup.jsonl"
if [ ! -e .git ]; then
  real_git="$(command -v git)" || fail "git missing"
  mkdir -p "$w/bin" || fail "cannot prepare bin directory"
  cat >"$w/bin/git" <<'SH'
#!/usr/bin/env bash
case " $* " in
  *" ls-files -z "*) exit 0 ;;
esac
exec "${REAL_GIT:?}" "$@"
SH
  chmod +x "$w/bin/git" || fail "cannot chmod git helper"
  export REAL_GIT="$real_git"
  export PATH="$w/bin:$PATH"
fi

echo "1. Digest parent and forked session journals with worker-digest.ts."
bun scripts/eval/worker-digest/worker-digest.ts --transcript "$w/$p_sid.jsonl" --denials-ledger "$w/no-denials.jsonl" >"$w/p.json" 2>"$w/p.err" || fail "parent digest failed"
bun scripts/eval/worker-digest/worker-digest.ts --transcript "$w/$f_sid.jsonl" --denials-ledger "$w/no-denials.jsonl" >"$w/f.json" 2>"$w/f.err" || fail "fork digest failed"
echo "   Parent journal has 1 failed Read and 1 good Read. Fork copies all 5 lines with forkedFrom and adds 1 failed Read."

echo "2. Record both digests with worker_ledger.py."
python3 scripts/eval/worker-digest/worker_ledger.py record --digest "$w/p.json" --failures-ledger "$w/fail.jsonl" --eval-ledger "$w/eval.jsonl" --state-dir "$w/st" >/dev/null 2>"$w/rp.err" || fail "parent ledger record failed"
python3 scripts/eval/worker-digest/worker_ledger.py record --digest "$w/f.json" --failures-ledger "$w/fail.jsonl" --eval-ledger "$w/eval.jsonl" --state-dir "$w/st" >/dev/null 2>"$w/rf.err" || fail "fork ledger record failed"

ledger_counts="$(FAIL_FILE="$w/fail.jsonl" FSID="$f_sid" python3 -c '
import json, os
total, fork_ids = 0, []
with open(os.environ["FAIL_FILE"], encoding="utf-8") as fh:
    for line in fh:
        r = json.loads(line)
        if r.get("class") == "error/Read":
            total += int(r.get("count", 0))
            if r.get("session") == os.environ["FSID"]:
                fork_ids.extend(r.get("tool_call_ids") or [])
print(total, ",".join(fork_ids))
')" || fail "cannot inspect failures ledger"
ledger_total="${ledger_counts%% *}"
fork_ids="${ledger_counts#* }"
echo "   The failures ledger recorded $ledger_total Read errors across both sessions, with fork ids ${fork_ids//,/, }."

echo "3. Roll up the ledgers with tool-health.mjs."
HIMMEL_EVAL_RUNS_LEDGER="$w/eval.jsonl" HIMMEL_WORKER_SESSION_FAILURES_LEDGER="$w/fail.jsonl" \
  bun -e '
const { readToolHealth } = await import("./scripts/eval/worker-digest/tool-health.mjs");
const r = readToolHealth(process.env, new URLSearchParams("days=30"), Date.parse("2026-10-10T00:00:00Z"));
const readTool = r.tools.find((t) => t.tool === "Read");
const cls = readTool?.classes?.find((c) => c.class === "error/Read")?.count ?? 0;
console.log(JSON.stringify({ failures: readTool?.failures ?? 0, errors: readTool?.errors ?? 0, cls, outErr: readTool?.outcomes?.error ?? -1, calls: readTool?.calls ?? -1 }));
' >"$w/report.json" 2>"$w/report.err" || fail "tool health rollup failed"

report_line="$(REPORT_FILE="$w/report.json" python3 -c '
import json, os
d = json.load(open(os.environ["REPORT_FILE"], encoding="utf-8"))
print(d["failures"], d["errors"], d["cls"], d["outErr"], d["calls"])
')" || fail "cannot inspect tool health report"
read -r rep_fail rep_err rep_cls rep_out rep_calls <<<"$report_line"
echo "   The tool health report counted $rep_fail Read failures of $rep_calls Read calls, $rep_err errors, $rep_cls class rows, and $rep_out error outcomes."

[ "$ledger_total" = "2" ] && [ "$fork_ids" = "toolu_fork2" ] || fail "expected 2 Read errors in ledger with only toolu_fork2 on the fork, got $ledger_total and ${fork_ids//,/, }."
[ "$rep_fail" = "2" ] && [ "$rep_err" = "2" ] && [ "$rep_cls" = "2" ] && [ "$rep_out" = "2" ] && [ "$rep_calls" = "3" ] || fail "expected 2 Read failures of 3 calls in tool health report, got $rep_fail of $rep_calls."

echo "EVIDENCE-CLAIM holds"
