#!/usr/bin/env bash
# test-answer-ab.sh -- the tokens-per-file-hit A/B: closed-book screen, arms, token accounting and billing stops; claude, qmd and graphify are stubs.
# Platform guard: Linux/macOS bash; the eval is operator-run on a station.
set -uo pipefail
export HIMMEL_BILLED_OK=1

HERE="$(cd "$(dirname "$0")" && pwd)"
W="$(mktemp -d "${TMPDIR:-/tmp}/answer-ab-test.XXXXXX")" || exit 1
trap 'rm -rf "$W"' EXIT
fails=0
pass() { printf 'ok - %s\n' "$1"; }
fail() { printf 'FAIL - %s\n' "$1"; fails=$((fails + 1)); }
eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (expected '$2', got '$3')"; fi; }
AB="$HERE/answer-ab.py"

R="$W/repo"; mkdir -p "$R/docs" "$R/bin"
printf 'The queue lock keeps one session per handover doc.\n' > "$R/docs/lock.md"
printf '#!/bin/sh\nrelay_batch() { :; }\n' > "$R/bin/run.sh"
printf 'The zeta rule is a settled decision.\n' > "$R/docs/zeta.md"
printf 'unrelated words only\n' > "$R/docs/other.md"
git -C "$R" init -q && git -C "$R" add -A && git -C "$R" -c user.email=t@t -c user.name=t commit -q -m init

Q="$W/q.jsonl"
cat > "$Q" <<'EOF'
{"id":"a1","kind":"where","q":"where is the queue lock described","gold":["docs/lock.md"],"reason":[]}
{"id":"a2","kind":"where","q":"where is relay_batch defined","gold":["bin/run.sh"],"reason":[]}
{"id":"a3","kind":"what","q":"what is the zeta rule","gold":["docs/zeta.md"],"reason":[]}
EOF

cat > "$W/graph" <<'EOF'
#!/usr/bin/env bash
printf 'NODE nothing [src=docs/other.md loc=L1 community=x]\n'
EOF
cat > "$W/qmd" <<'EOF'
#!/usr/bin/env bash
cat >> "$STUB_DIR/qmd.log"
printf '\n' >> "$STUB_DIR/qmd.log"
printf '[]\n'
EOF
cat > "$W/claude" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_DIR/argv.log"
prompt="$(cat)"
n=$((${#prompt} / 4))
case "${STUB_MODE:-}" in
wrongprose)
  printf '%s\n' '{"result":"The lock is released by deleting the .git directory.\nANSWER: [\"docs/lock.md\"]","usage":{},"total_cost_usd":0}'
  exit 0 ;;
longprose)
  python3 -I -c 'import json; print(json.dumps({"result": "X" * 4100 + "\nANSWER: [\"docs/lock.md\"]", "usage": {}, "total_cost_usd": 0}))'
  exit 0 ;;
garbage) echo 'not json'; exit 0 ;;
esac
case "$*" in
*--mcp-config*) printf '%s' "$prompt" | python3 -I "$STUB_DIR/session.py" "$@"; exit $? ;;
esac
if printf '%s' "$prompt" | grep -q 'RETRIEVED CONTEXT'; then
  ctx="$(printf '%s' "$prompt" | sed -n '/RETRIEVED CONTEXT/,$p')"
  f="$(printf '%s' "$ctx" | grep -oE '[A-Za-z0-9_./-]+\.(md|sh|py)' | head -1)"
else
  f="docs/zeta.md"
fi
printf '{"result":"I think so.\\nANSWER: [\\"%s\\"]","usage":{"input_tokens":%d,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":10},"total_cost_usd":%s}\n' "$f" "$n" "${STUB_COST:-0.01}"
EOF
cat > "$W/session.py" <<'EOF'
import json, os, re, subprocess, sys
d = os.environ["STUB_DIR"]
argv = sys.argv[1:]
prompt = sys.stdin.read()
open(os.path.join(d, "sess-all.log"), "a").write(" ".join(argv) + "\n")
hits = 0
for dp, _, fs in os.walk(os.getcwd()):
    for fn in fs:
        try:
            hits += b"BANKSECRET" in open(os.path.join(dp, fn), "rb").read()
        except OSError:
            pass
open(os.path.join(d, "sess-cwd.log"), "a").write("%s %d %d %d\n" % (os.getcwd(), hits, os.path.exists("docs/lock.md"), os.path.exists("renamed-copy.dat")))
sid = argv[argv.index("--session-id") + 1] if "--session-id" in argv else (argv[argv.index("--resume") + 1] if "--resume" in argv else None)
if sid and os.environ.get("CLAUDE_CONFIG_DIR"):  # a persisted session leaves a transcript the run must remove
    os.makedirs(os.path.join(os.environ["CLAUDE_CONFIG_DIR"], "projects", "p"), exist_ok=True)
    open(os.path.join(os.environ["CLAUDE_CONFIG_DIR"], "projects", "p", sid + ".jsonl"), "a").write("x\n")
if os.environ.get("STUB_FAIL_Q") and os.environ["STUB_FAIL_Q"] in prompt:
    print("not json")
    sys.exit(0)
cfg_path = argv[argv.index("--mcp-config") + 1]
cfg = json.load(open(cfg_path))
servers = cfg.get("mcpServers") or {}
kind = "routed" if servers else "vanilla"
norm = []
skip = 0
for i, x in enumerate(argv):
    if skip:
        skip -= 1
    elif x in ("--mcp-config", "--allowedTools", "--max-budget-usd"):
        skip = 1
    else:
        norm.append(x)
open(os.path.join(d, "sess-argv-%s.log" % kind), "a").write(" ".join(norm) + "\n")
open(os.path.join(d, "sess-allowed-%s.log" % kind), "a").write(argv[argv.index("--allowedTools") + 1] + "\n" if "--allowedTools" in argv else "none\n")
open(os.path.join(d, "sess-prompt.log"), "a").write(prompt + "\n=====\n")
text = ""
if servers:
    srv = next(iter(servers.values()))
    env = dict(os.environ, **(srv.get("env") or {}))
    p = subprocess.Popen([srv["command"]] + srv.get("args", []), stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                         stderr=subprocess.DEVNULL, text=True, env=env)
    q = re.search(r"Question about the himmel repository: (.*)", prompt).group(1)
    msgs = [{"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "stub", "version": "1"}}},
            {"jsonrpc": "2.0", "method": "notifications/initialized"},
            {"jsonrpc": "2.0", "id": 2, "method": "tools/list"},
            {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "route", "arguments": {"query": q}}}]
    if os.environ.get("STUB_ROUTE_TWICE"):
        msgs.append({"jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": {"name": "route", "arguments": {"query": "broken backend"}}})
    if os.environ.get("STUB_NOROUTE_Q") and os.environ["STUB_NOROUTE_Q"] in prompt:
        msgs = [m for m in msgs if m.get("method") != "tools/call"]
    open(os.path.join(d, "sess-env.log"), "a").write(json.dumps(srv.get("env") or {}) + "\n")
    out, _ = p.communicate("".join(json.dumps(m) + "\n" for m in msgs), timeout=60)
    by = {}
    for line in out.splitlines():
        if line.strip():
            m = json.loads(line)
            by[m.get("id")] = m
    open(os.path.join(d, "sess-tools.log"), "a").write(json.dumps([t["name"] for t in by[2]["result"]["tools"]]) + "\n")
    text = "".join(c["text"] for c in by.get(3, {"result": {"content": []}})["result"]["content"])
    open(os.path.join(d, "route.log"), "a").write(text + "\n=====\n")
m = re.search(r"[A-Za-z0-9_./-]+\.(md|sh|py)", text)
f = m.group(0) if m else "docs/zeta.md"
u = ({"input_tokens": 120, "output_tokens": 60, "cache_read_input_tokens": 9000, "cache_creation_input_tokens": 2000} if servers
     else {"input_tokens": 100, "output_tokens": 50, "cache_read_input_tokens": 9000, "cache_creation_input_tokens": 1000})
if "--resume" in argv:  # a resumed session reads the cached prefix and earlier turns, writes only the new tail
    u["cache_read_input_tokens"], u["cache_creation_input_tokens"] = 12000, 200
out ={"type": "result", "is_error": False, "num_turns": 4 if servers else 3,
       "result": "Looked around.\nANSWER: " + json.dumps([f]), "usage": u, "total_cost_usd": 9.99}
if os.environ.get("STUB_SESS_MODEL"):  # a model with no price row
    out["modelUsage"] = {os.environ["STUB_SESS_MODEL"]: {"inputTokens": u["input_tokens"], "outputTokens": u["output_tokens"],
                         "cacheReadInputTokens": u["cache_read_input_tokens"], "cacheCreationInputTokens": u["cache_creation_input_tokens"]}}
if os.environ.get("STUB_MULTI"):  # a hook's helper call on a second model; the aggregate carries the 5m / 1h write split
    out["modelUsage"] = {"claude-sonnet-5-5": {"inputTokens": 100, "outputTokens": 50, "cacheReadInputTokens": 9000, "cacheCreationInputTokens": 1000},
                         "claude-haiku-5-5": {"inputTokens": 1000, "outputTokens": 100, "cacheReadInputTokens": 0, "cacheCreationInputTokens": 2000}}
    out["usage"] = {"input_tokens": 1100, "output_tokens": 150, "cache_read_input_tokens": 9000, "cache_creation_input_tokens": 3000,
                    "cache_creation": {"ephemeral_5m_input_tokens": 2000, "ephemeral_1h_input_tokens": 1000}}
print(json.dumps(out))
EOF
printf '#!/usr/bin/env bash\necho PROCEED\n' > "$W/pf-ok"
printf '#!/usr/bin/env bash\necho REFUSE\n' > "$W/pf-no"
chmod +x "$W/graph" "$W/qmd" "$W/claude" "$W/pf-ok" "$W/pf-no"
export RETRIEVAL_EVAL_GRAPH_CMD="$W/graph" RETRIEVAL_EVAL_QMD_CMD="$W/qmd" CLAUDE_BIN="$W/claude" STUB_DIR="$W"
unset USAGE_PREFLIGHT
export BANK_PREFLIGHT="$W/pf-ok"
export HIMMEL_EVAL_RUNS_LEDGER="$W/ledger.jsonl"
mkdir -p "$W/bin"
cat > "$W/bin/rtk" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$RTK_LOG"
case "$1" in
rewrite) printf 'rtk %s' "$2" ;;
grep) shift; exec grep "$@" ;;
esac
STUB
chmod +x "$W/bin/rtk"
export RTK_LOG="$W/rtk.log" PATH="$W/bin:$PATH"

python3 -I "$AB" run --repo "$R" --questions "$Q" --out "$W/out" > "$W/run.txt" 2>&1
eq "run exits 0" "0" "$?"
eq "screen keeps the closed-book failures, drops the one it answers" "a1 a2" "$(tr '\n' ' ' < "$W/out/screened.txt" | sed 's/ $//')"

t() { awk -F'\t' -v a="$1" -v c="$2" 'NR==1{for(i=1;i<=NF;i++)h[$i]=i;next} $1==a{print $h[c]}' "$W/out/table.tsv"; }

eq "baseline arm n" "2" "$(t none n)"
eq "baseline arm scores below n/n" "0" "$(t none file_hit)"
eq "grep arm answers both" "2" "$(t grep file_hit)"
eq "graphify (wrong file) arm answers none" "0" "$(t graphify file_hit)"
eq "an arm with no file hit has no tokens_per_file_hit" "-" "$(t graphify tokens_per_file_hit)"

tot="$(t grep tokens_total)"
eq "grep tokens_per_file_hit is tokens_total over file_hit" "$((tot / 2))" "$(t grep tokens_per_file_hit | cut -d. -f1)"
if [ "$(t grep tokens_total)" -gt "$(t none tokens_total)" ]; then pass "retrieval context adds session tokens over the baseline"; else fail "retrieval context adds session tokens over the baseline"; fi

eq "table lists every arm" "fused graphify grep grep-rtk none pathident" "$(awk -F'\t' 'NR>1{print $1}' "$W/out/table.tsv" | sort | tr '\n' ' ' | sed 's/ $//')"
eq "grep-rtk arm answers both" "2" "$(t grep-rtk file_hit)"
eq "grep-rtk retrieval went through rtk" "yes" "$(grep -q '^rewrite grep ' "$RTK_LOG" && grep -q '^grep -n -I -H -i -F' "$RTK_LOG" && echo yes || echo no)"
mkdir -p "$W/nortk"
for tool in git bash sh grep python3 env; do ln -sf "$(command -v "$tool")" "$W/nortk/$tool"; done
PATH="$W/nortk" python3 -I "$AB" run --repo "$R" --questions "$Q" --out "$W/out-nortk" --arms grep,grep-rtk > "$W/nortk.txt" 2>&1
eq "without rtk the grep-rtk arm is skipped with its reason" "1 grep" "$(grep -c 'skipping grep-rtk: rtk is not on PATH' "$W/nortk.txt") $(awk -F'\t' 'NR>1{print $1}' "$W/out-nortk/table.tsv" | tr '\n' ' ' | sed 's/ $//')"

if grep -q -- '--permission-mode dontAsk' "$W/argv.log" && grep -q -- '--output-format json' "$W/argv.log"; then pass "claude runs with dontAsk and json output"; else fail "claude runs with dontAsk and json output"; fi
if grep -q bypassPermissions "$W/argv.log"; then fail "no bypassPermissions"; else pass "no bypassPermissions"; fi
if grep -q -- '--model claude-haiku' "$W/argv.log"; then pass "the answerer is haiku"; else fail "the answerer is haiku"; fi

USAGE_PREFLIGHT="$W/pf-no" python3 -I "$AB" run --repo "$R" --questions "$Q" --out "$W/out-bank" > "$W/bank.txt" 2>&1
rc=$?
if [ "$rc" -ne 0 ] && [ -f "$W/out-bank/STOPPED" ]; then pass "bank refusal stops the run (rc $rc)"; else fail "bank refusal stops the run (rc $rc)"; fi

STUB_COST=0.5 python3 -I "$AB" run --repo "$R" --questions "$Q" --out "$W/out-cap" --max-usd 0.6 > "$W/cap.txt" 2>&1
rc=$?
if [ "$rc" -ne 0 ] && grep -q 'max-usd' "$W/out-cap/STOPPED" 2>/dev/null; then pass "max-usd stops the run (rc $rc)"; else fail "max-usd stops the run (rc $rc)"; fi

STUB_MODE=garbage python3 -I "$AB" run --repo "$R" --questions "$Q" --out "$W/out-garbage" > "$W/garbage.txt" 2>&1
rc=$?
if grep -q 'Traceback' "$W/garbage.txt"; then fail "garbage reply does not crash"; else pass "garbage reply does not crash"; fi
if [ "$rc" -ne 0 ]; then pass "garbage reply exits nonzero (rc $rc)"; else fail "garbage reply exits nonzero (rc $rc)"; fi
eq "garbage replies are errored, missed rows" "0" "$(python3 -I -c 'import json,sys; print(sum(1 for l in open(sys.argv[1]) if not json.loads(l)["error"] or json.loads(l)["file_hit"]))' "$W/out-garbage/results.jsonl")"

python3 -I "$AB" run --repo "$R" --questions "$Q" --out "$W/out-empty" --arms "" > "$W/empty.txt" 2>&1
eq "empty --arms is a usage error (rc 64)" "64" "$?"
python3 -I "$AB" run --repo "$R" --questions "$Q" --out "$W/out-bank" > "$W/rerun.txt" 2>&1
if [ ! -f "$W/out-bank/STOPPED" ]; then pass "a clean rerun clears the stale STOPPED marker"; else fail "a clean rerun clears the stale STOPPED marker"; fi

Q2="$W/q2.jsonl"
cat > "$Q2" <<'EOF'
{"id":"a1","kind":"where","q":"where is the queue lock described","gold":["docs/lock.md"],"reason":[],"split":"insample"}
{"id":"a2","kind":"where","q":"where is relay_batch defined","gold":["bin/run.sh"],"reason":[],"split":"insample"}
{"id":"a3","kind":"what","q":"what is the zeta rule","gold":["docs/zeta.md"],"reason":[],"split":"heldout"}
EOF
HOMEX="$W/home"; mkdir -p "$HOMEX"
REAL="vanilla,fused-cached,bm25-rerank,vec-rerank"
rm -f "$W"/sess-*.log "$W/route.log" "$W/qmd.log" "$W/ledger.jsonl"
HOME="$HOMEX" python3 -I "$AB" run --repo "$R" --questions "$Q2" --out "$W/out-real" --arms "$REAL" --model claude-sonnet-5-5 --pool 3 --n 3 > "$W/real.txt" 2>&1
rc_real=$?
HOME="$HOMEX" env -u RETRIEVAL_EVAL_QMD_CMD -u HIMMEL_OPENROUTER_OK python3 -I "$AB" run --repo "$R" --questions "$Q2" --out "$W/out-noor" --arms vec-rerank --model claude-sonnet-5-5 --pool 3 --n 3 > "$W/noor.txt" 2>&1
eq "a paid qmd arm without HIMMEL_OPENROUTER_OK is refused before any call" "2 1 0" "$? $(grep -c 'HIMMEL_OPENROUTER_OK' "$W/noor.txt") $([ -e "$W/out-noor/results.jsonl" ] && echo 1 || echo 0)"
printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"route","arguments":{"query":"queue lock"}}}' \
    | env -u RETRIEVAL_EVAL_QMD_CMD -u HIMMEL_OPENROUTER_OK QMD_URL=http://127.0.0.1:9 HOME="$HOMEX" python3 -I "$AB" route-server --kind vec-rerank --repo "$R" > "$W/noor-route.txt" 2>&1
eq "the route tool sends no paid qmd query on one of the two confirmations" "1 True" "$(grep -c 'HIMMEL_OPENROUTER_OK' "$W/noor-route.txt") $(python3 -I -c 'import json,sys; m = json.loads(open(sys.argv[1]).read().splitlines()[-1]); print(m["id"] == 1 and m["result"]["isError"])' "$W/noor-route.txt")"
eq "the four realistic arms are accepted and the run completes" "0" "$rc_real"
rt() { awk -F'\t' -v a="$1" -v c="$2" 'NR==1{for(i=1;i<=NF;i++)h[$i]=i;next} $1==a{print $h[c]}' "$W/out-real/table.tsv"; }
eq "table lists the four realistic arms" "bm25-rerank fused-cached vanilla vec-rerank" "$(awk -F'\t' 'NR>1{print $1}' "$W/out-real/table.tsv" | sort | tr '\n' ' ' | sed 's/ $//')"
eq "results.jsonl holds one row per paid call (written as each call lands)" "12" "$(wc -l < "$W/out-real/results.jsonl" | tr -d ' ')"
eq "each realistic arm answers every question once, with no closed-book screen" "3 3 3 3" "$(rt vanilla n) $(rt fused-cached n) $(rt bm25-rerank n) $(rt vec-rerank n)"

eq "routed rows keep one route call and its query/files; vanilla keeps none" "True" "$(python3 -I -c 'import json,sys
rows = list(map(json.loads, open(sys.argv[1])))
print(all(r.get("route_calls") == (0 if r["arm"] == "vanilla" else 1)
          and isinstance(r.get("tool_trace"), list)
          and len(r["tool_trace"]) == r["route_calls"]
          and all(t.get("query") and isinstance(t.get("files"), list) and t.get("failure", "missing") is None
                  for t in r["tool_trace"]) for r in rows))' "$W/out-real/results.jsonl")"
eq "one-turn rows keep no route calls" "True" "$(python3 -I -c 'import json,sys
print(all(r.get("route_calls") == 0 and r.get("tool_trace") == [] for r in map(json.loads, open(sys.argv[1]))))' "$W/out/results.jsonl")"

read -r p_in p_out p_cr p_cw <<< "$(awk -F'\t' '$1=="claude-sonnet-5-5"{print $2, $3, $4, $5}' "$HERE/../../lanes/lib/model-prices.tsv")"
want_v="$(python3 -I -c 'import sys; i,o,r,w=map(float,sys.argv[1:5]); print("%.4f" % (3*(100*i+50*o+9000*r+1000*w)/1e6))' "$p_in" "$p_out" "$p_cr" "$p_cw")"
want_f="$(python3 -I -c 'import sys; i,o,r,w=map(float,sys.argv[1:5]); print("%.4f" % (3*(120*i+60*o+9000*r+2000*w)/1e6))' "$p_in" "$p_out" "$p_cr" "$p_cw")"
eq "vanilla priced_usd is the price-table figure for its usage" "$want_v" "$(rt vanilla priced_usd)"
eq "fused-cached priced_usd is the price-table figure for its usage" "$want_f" "$(rt fused-cached priced_usd)"
eq "the cost is not the flat total_cost_usd (9.99 a call)" "$want_v" "$(rt vanilla cost_usd)"

eq "vanilla token mix" "300 150 27000 3000" "$(rt vanilla input) $(rt vanilla output) $(rt vanilla cache_read) $(rt vanilla cache_creation)"
eq "fused-cached token mix" "360 180 27000 6000" "$(rt fused-cached input) $(rt fused-cached output) $(rt fused-cached cache_read) $(rt fused-cached cache_creation)"
eq "vanilla cached_share is cache_read over input + cache_read + cache_creation" "0.891" "$(rt vanilla cached_share)"
eq "fused-cached cached_share" "0.809" "$(rt fused-cached cached_share)"
eq "turns_mean from num_turns" "3.0 4.0" "$(rt vanilla turns_mean) $(rt fused-cached turns_mean)"

if grep -q 'RETRIEVED CONTEXT' "$W/sess-prompt.log"; then fail "no route output pasted into the prompt"; else pass "no route output pasted into the prompt"; fi
if grep -q 'docs/lock.md' "$W/route.log" && ! grep -q 'docs/lock.md' "$W/sess-prompt.log"; then pass "the fused route text reaches the session as a tool result, not in the prompt"; else fail "the fused route text reaches the session as a tool result, not in the prompt"; fi
eq "each routed arm is offered exactly one route tool" "1" "$(sort -u "$W/sess-tools.log" | wc -l | tr -d ' ')"
eq "vanilla has tools Read, Grep, Glob only" "Read,Grep,Glob" "$(sort -u "$W/sess-allowed-vanilla.log")"
eq "routed arms add the one route tool to the same three" "Read,Grep,Glob,mcp__route__route" "$(sort -u "$W/sess-allowed-routed.log")"
eq "vanilla argv is the same on every call" "1" "$(sort -u "$W/sess-argv-vanilla.log" | wc -l | tr -d ' ')"
va="$(sort -u "$W/sess-argv-vanilla.log")"; ra="$(sort -u "$W/sess-argv-routed.log" | head -1)"
eq "the session flags (system prompt, tools, model, permission mode) are byte-identical in vanilla and routed arms" "$va" "$ra"
if grep -q -- '--permission-mode dontAsk' "$W/sess-argv-vanilla.log" && grep -q -- '--output-format json' "$W/sess-argv-vanilla.log" && ! grep -q bypassPermissions "$W/sess-argv-vanilla.log"; then pass "sessions run with dontAsk and json output, never bypassPermissions"; else fail "sessions run with dontAsk and json output, never bypassPermissions"; fi
if grep -q -- '--append-system-prompt-file .*worker-preface.md' "$W/sess-argv-vanilla.log"; then pass "the session carries the himmel worker preface"; else fail "the session carries the himmel worker preface"; fi
lexonly="$(grep -E '"type": "lex"' "$W/qmd.log" | grep -v '"type": "vec"' | grep -c '"rerank": true')"
veconly="$(grep -E '"type": "vec"' "$W/qmd.log" | grep -v '"type": "lex"' | grep -c '"rerank": true')"
if [ "$lexonly" -gt 0 ]; then pass "bm25-rerank sends a lex-only search with rerank true"; else fail "bm25-rerank sends a lex-only search with rerank true"; fi
if [ "$veconly" -gt 0 ]; then pass "vec-rerank sends a vec-only search with rerank true"; else fail "vec-rerank sends a vec-only search with rerank true"; fi

eq "exactly one ledger row was written" "1" "$(wc -l < "$W/ledger.jsonl" | tr -d ' ')"
lg() { python3 -I -c 'import json,sys; r=json.loads(open(sys.argv[1]).readline()); print(eval(sys.argv[2]))' "$W/ledger.jsonl" "$1"; }
eq "the row is the answer-ab eval" "answer-ab" "$(lg 'r["eval"]')"
eq "row n is the question count" "3" "$(lg 'r["n"]')"
eq "row carries per-arm file_hit" "1" "$(lg 'r["metrics"]["vanilla.file_hit"]')"
eq "the row forwards a complete identity hash into its hashed config" "True" "$(lg 'bool(r["config"].get("identity_hash")) and all((r["meta"].get("identity") or {}).get(k) for k in ("bank_sha256", "evaluator_sha256", "shaper_sha256", "harness_commit", "dirty_digest"))')"
eq "the run's artifacts are retained before the row is written" "True" "$(python3 -I -c 'import json,os,sys
r = json.loads(open(sys.argv[1]).readline())
m = json.load(open(os.path.join(sys.argv[2], "runs", r["run_id"] + ".json")))
print(m["manifest_sha256"] == r["meta"]["retained_manifest_sha256"] and "table" in m["artifacts"])' "$W/ledger.jsonl" "$W/eval-retained")"
eq "row carries cost_usd, cost_per_file_hit, cached_share, ms_median, turns_mean per arm" "yes" "$(lg '"yes" if all(("%s.%s" % (a, m)) in r["metrics"] for a in ("vanilla","fused-cached","bm25-rerank","vec-rerank") for m in ("cost_usd","cost_per_file_hit","tokens_per_file_hit","cached_share","ms_median","turns_mean","input","output","cache_read","cache_creation")) else "no"')"
eq "row cost_usd is the priced figure" "$want_v" "$(lg '"%.4f" % r["metrics"]["vanilla.cost_usd"]')"
eq "row carries the insample and heldout split" "2 1 1" "$(lg 'r["metrics"]["vanilla.insample.n"]') $(lg 'r["metrics"]["vanilla.heldout.n"]') $(lg 'r["metrics"]["vanilla.heldout.file_hit"]')"
eq "row carries the code-only and doc strata beside the split" "1 2 0 1" "$(lg 'r["metrics"]["vanilla.code.n"]') $(lg 'r["metrics"]["vanilla.doc.n"]') $(lg 'r["metrics"]["vanilla.code.file_hit"]') $(lg 'r["metrics"]["vanilla.doc.file_hit"]')"
eq "row carries split x stratum n and file_hit" "1 1 0 0 1 0 1 None" "$(lg 'r["metrics"]["vanilla.insample.code.n"]') $(lg 'r["metrics"]["vanilla.insample.doc.n"]') $(lg 'r["metrics"]["vanilla.insample.code.file_hit"]') $(lg 'r["metrics"]["vanilla.insample.doc.file_hit"]') $(lg 'r["metrics"]["vanilla.heldout.doc.n"]') $(lg 'r["metrics"]["vanilla.heldout.code.n"]') $(lg 'r["metrics"]["vanilla.heldout.doc.file_hit"]') $(lg 'r["metrics"]["vanilla.heldout.code.file_hit"]')"
eq "row cases are per question and mark the heldout one" "True" "$(lg 'r["cases"]["a3"]["heldout"]')"
if [ ! -e "$HOMEX/.himmel/eval-runs.jsonl" ]; then pass "the HOME ledger is not written when HIMMEL_EVAL_RUNS_LEDGER names one"; else fail "the HOME ledger is not written when HIMMEL_EVAL_RUNS_LEDGER names one"; fi
HOME="$HOMEX" python3 -I "$AB" run --repo "$R" --questions "$Q2" --out "$W/out-nol" --arms vanilla --model claude-sonnet-5-5 --pool 3 --n 3 --no-ledger > "$W/nol.txt" 2>&1
eq "--no-ledger writes no further row" "1" "$(wc -l < "$W/ledger.jsonl" | tr -d ' ')"
(unset HIMMEL_EVAL_RUNS_LEDGER; HOME="$HOMEX" python3 -I "$AB" run --repo "$R" --questions "$Q2" --out "$W/out-home" --arms vanilla --model claude-sonnet-5-5 --pool 3 --n 3 > "$W/home.txt" 2>&1)
eq "without the override the row lands under HOME, not the real home" "1" "$(wc -l < "$HOMEX/.himmel/eval-runs.jsonl" 2>/dev/null | tr -d ' ')"

rm -f "$W"/sess-argv-*.log
python3 -I "$AB" run --repo "$R" --questions "$Q2" --out "$W/out-rcap" --arms "$REAL" --model claude-sonnet-5-5 --pool 3 --n 3 --max-usd 0.001 > "$W/rcap.txt" 2>&1
rc=$?
if [ "$rc" -ne 0 ] && grep -q 'max-usd' "$W/out-rcap/STOPPED" 2>/dev/null; then pass "max-usd stops a realistic run (rc $rc)"; else fail "max-usd stops a realistic run (rc $rc)"; fi
eq "only the first session was billed" "1" "$(cat "$W"/sess-argv-*.log | wc -l | tr -d ' ')"
rm -f "$W"/sess-argv-*.log
BANK_PREFLIGHT="$W/pf-no" python3 -I "$AB" run --repo "$R" --questions "$Q2" --out "$W/out-rbank" --arms "$REAL" --model claude-sonnet-5-5 --pool 3 --n 3 > "$W/rbank.txt" 2>&1
rc=$?
if [ "$rc" -ne 0 ] && [ -f "$W/out-rbank/STOPPED" ] && ! ls "$W"/sess-argv-*.log > /dev/null 2>&1; then pass "a bank refusal bills no realistic session (rc $rc)"; else fail "a bank refusal bills no realistic session (rc $rc)"; fi

rm -f "$W"/sess-argv-*.log
python3 -I "$AB" run --repo "$R" --questions "$Q2" --out "$W/out-old-model" --arms "$REAL" --model claude-opus-5 --pool 3 --n 3 --no-ledger > "$W/old-model.txt" 2>&1
eq "a session arm on claude-opus-5 stops" "2" "$?"
if ls "$W"/sess-argv-*.log > /dev/null 2>&1; then fail "a session arm on claude-opus-5 stops before the first call"; else pass "a session arm on claude-opus-5 stops before the first call"; fi
eq "the refusal names both versions" "1" "$(grep -c 'docs/handover/worker-preface.md is written for Opus 5.5 and this launch runs claude-opus-5 (Opus 5)' "$W/old-model.txt")"
PROMPT_TARGET_OK=1 python3 -I "$AB" run --repo "$R" --questions "$Q2" --out "$W/out-old-ok" --arms vanilla --model claude-opus-5 --pool 3 --n 3 --no-ledger > "$W/old-ok.txt" 2>&1
eq "PROMPT_TARGET_OK=1 runs the refused arm" "3" "$(wc -l < "$W/sess-argv-vanilla.log" | tr -d ' ')"
eq "PROMPT_TARGET_OK=1 says off" "1" "$(grep -c 'prompt-target: off (PROMPT_TARGET_OK=1):' "$W/old-ok.txt")"
python3 -I "$AB" run --repo "$R" --questions "$Q2" --out "$W/out-haiku" --arms vanilla --pool 3 --n 3 --no-ledger > "$W/haiku.txt" 2>&1
eq "a haiku session arm runs" "0 0" "$? $(grep -c 'prompt-target:' "$W/haiku.txt")"
PROMPT_TARGETS_FILE="$W/absent.json" python3 -I "$AB" run --repo "$R" --questions "$Q" --out "$W/out-old-only" --arms none --model claude-opus-5 --no-ledger > "$W/old-only.txt" 2>&1
eq "an old-arm-only run compares nothing" "0 0" "$? $(grep -c 'prompt-target:' "$W/old-only.txt")"
PROMPT_TARGETS_FILE="$W/absent.json" python3 -I "$AB" run --repo "$R" --questions "$Q2" --out "$W/out-norecord" --arms vanilla --model claude-sonnet-5-5 --no-ledger > "$W/norecord.txt" 2>&1
eq "a record that cannot be read stops a session arm" "2" "$?"

rm -f "$W/ledger.jsonl"
STUB_FAIL_Q="relay_batch" python3 -I "$AB" run --repo "$R" --questions "$Q2" --out "$W/out-err" --arms vanilla --model claude-sonnet-5-5 --pool 3 --n 3 > "$W/err.txt" 2>&1
rc=$?
if [ "$rc" -ne 0 ]; then pass "an errored session makes the run exit nonzero (rc $rc)"; else fail "an errored session makes the run exit nonzero (rc $rc)"; fi
eq "the errored call is counted, not priced" "1" "$(lg 'r["metrics"]["vanilla.errors"]')"
want_two="$(python3 -I -c 'import sys; i,o,r,w=map(float,sys.argv[1:5]); print("%.4f" % (2*(100*i+50*o+9000*r+1000*w)/1e6))' "$p_in" "$p_out" "$p_cr" "$p_cw")"
eq "the arm cost is the two good calls (the errored call books no cost)" "$want_two" "$(lg '"%.4f" % r["metrics"]["vanilla.cost_usd"]')"
eq "the arm cost per file hit follows" "$want_two" "$(lg '"%.4f" % r["metrics"]["vanilla.cost_per_file_hit"]')"
eq "the errored question has no cost in the cases" "None" "$(lg 'r["cases"]["a2"]["vanilla.cost_usd"]')"

rm -f "$W/ledger.jsonl"
STUB_SESS_MODEL="unpriced-model-x" python3 -I "$AB" run --repo "$R" --questions "$Q2" --out "$W/out-unp" --arms vanilla --model claude-sonnet-5-5 --pool 3 --n 3 > "$W/unp.txt" 2>&1
eq "an unpriced model leaves the arm cost empty" "None" "$(lg 'r["metrics"]["vanilla.cost_usd"]')"
eq "the unpriced calls are counted" "3" "$(lg 'r["metrics"]["vanilla.unpriced"]')"
eq "the table says unpriced" "unpriced" "$(awk -F'\t' 'NR>1{print $10}' "$W/out-unp/table.tsv")"

rm -f "$W/ledger.jsonl"
STUB_MULTI=1 python3 -I "$AB" run --repo "$R" --questions "$Q2" --out "$W/out-multi" --arms vanilla --model claude-sonnet-5-5 --pool 3 --n 3 > "$W/multi.txt" 2>&1
want_multi="$(python3 -I - "$HERE/../../lanes/lib/model-prices.tsv" <<'PYEOF'
import sys
rows = {}
for l in open(sys.argv[1]):
    if l.strip() and not l.startswith("#"):
        rows.setdefault(l.split("\t")[0], [float(x) for x in l.rstrip("\n").split("\t")[1:6]])
def cost(m, i, o, r, cc, s1h):
    p = rows[m]
    return (i * p[0] + o * p[1] + r * p[2] + cc * (1 - s1h) * p[3] + cc * s1h * p[4]) / 1e6
s = 1000 / 3000
print("%.4f" % (3 * (cost("claude-sonnet-5-5", 100, 50, 9000, 1000, s) + cost("claude-haiku-5-5", 1000, 100, 0, 2000, s))))
PYEOF
)"
eq "a two-model call is priced per model with the cache-write split kept" "$want_multi" "$(lg '"%.4f" % r["metrics"]["vanilla.cost_usd"]')"

cat > "$W/qmdbig" <<'EOF'
#!/usr/bin/env bash
cat > /dev/null
python3 -I -c 'import json; print(json.dumps([{"file": "qmd://himmel/docs/f%d.md" % i, "title": "T%d" % i, "snippet": "Z" * 2000} for i in range(8)]))'
EOF
chmod +x "$W/qmdbig"
rm -f "$W/route.log"
RETRIEVAL_EVAL_QMD_CMD="$W/qmdbig" python3 -I "$AB" run --repo "$R" --questions "$Q2" --out "$W/out-trim" --arms bm25-rerank,fused-cached --model claude-sonnet-5-5 --pool 1 --n 1 --no-ledger > "$W/trim.txt" 2>&1
eq "a trimmed-route run completes" "0" "$?"
eq "no excerpt runs past 400 characters" "0" "$(grep -cE 'Z{200}Z{200}Z' "$W/route.log")"
files_listed="$(grep -c '^- ' "$W/route.log")"
if [ "$files_listed" -gt 0 ] && [ "$files_listed" -le 10 ]; then pass "each route call lists at most 5 files ($files_listed over two calls)"; else fail "each route call lists at most 5 files ($files_listed over two calls)"; fi
eq "each route call is a few KB at most, not the raw dumps" "yes" "$(python3 -I -c 'import sys; print("yes" if all(len(b) < 3500 for b in open(sys.argv[1]).read().split("=====\n")) else "no")' "$W/route.log")"

rm -f "$W"/sess-*.log "$W/route.log" "$W/ledger.jsonl"
HOME="$HOMEX" python3 -I "$AB" run --repo "$R" --questions "$Q2" --out "$W/out-prime" --arms "$REAL" --model claude-sonnet-5-5 --pool 3 --n 3 --prime > "$W/prime.txt" 2>&1
eq "a primed run completes" "0" "$?"
eq "results.jsonl holds 4 prime calls, first, and 12 measured calls" "4 4 16" "$(python3 -I -c 'import json,sys; r=[json.loads(l) for l in open(sys.argv[1])]; print(sum(1 for x in r[:4] if x["prime"]), sum(1 for x in r if x["prime"]), len(r))' "$W/out-prime/results.jsonl")"
eq "every prime call asks the same fixed question" "4" "$(grep -c 'handover queue lock is held' "$W/sess-prompt.log")"
pt() { awk -F'\t' -v a="$1" -v c="$2" 'NR==1{for(i=1;i<=NF;i++)h[$i]=i;next} $1==a{print $h[c]}' "$W/out-prime/table.tsv"; }
eq "the prime call is not a measured question" "3 3 3 3" "$(pt vanilla n) $(pt fused-cached n) $(pt bm25-rerank n) $(pt vec-rerank n)"
eq "the measured cost leaves the prime call out" "$want_v" "$(lg '"%.4f" % r["metrics"]["vanilla.cost_usd"]')"
eq "the prime call is priced on its own" "yes" "$(lg "\"yes\" if abs(r['metrics']['vanilla.prime_cost_usd'] * 3 - $want_v) < 1e-3 else \"no\"")"
eq "the cost with the cold call is the measured cost plus the prime cost" "yes" "$(lg "\"yes\" if abs(r['metrics']['vanilla.cost_usd_with_prime'] * 3 - 4 * $want_v) < 1e-3 else \"no\"")"
eq "cost per file hit with the cold call is reported" "yes" "$(lg "\"yes\" if abs(r['metrics']['vanilla.cost_per_file_hit_with_prime'] - r['metrics']['vanilla.cost_usd_with_prime'] / r['metrics']['vanilla.file_hit']) < 1e-9 else \"no\"")"
eq "the prime calls add no question to the row" "3" "$(lg 'r["n"]')"
eq "the spend guard counts the prime calls" "True" "$(lg 'r["meta"]["spent_usd"] > 4 * r["metrics"]["vanilla.prime_cost_usd"]')"

rm -rf "$W/cc"; rm -f "$W"/sess-*.log "$W/route.log" "$W/ledger.jsonl"
CLAUDE_CONFIG_DIR="$W/cc" HOME="$HOMEX" python3 -I "$AB" run --repo "$R" --questions "$Q2" --out "$W/out-warm" --arms vanilla,fused-cached --model claude-sonnet-5-5 --pool 3 --n 3 --warm-session 2 > "$W/warm.txt" 2>&1
eq "a warm-session run completes" "0" "$?"
wsess() { awk -v a="mcp-$1" 'index($0, a) {for (i = 1; i <= NF; i++) if ($i == "--session-id" || $i == "--resume") print $i, $(i + 1)}' "$W/sess-all.log"; }
eq "vanilla: the first question opens a session, the second resumes it, the next group opens a new one" "--session-id --resume --session-id" "$(wsess vanilla | awk '{print $1}' | tr '\n' ' ' | sed 's/ $//')"
eq "the resumed call names the session the first call opened" "yes" "$(wsess vanilla | awk 'NR==1{a=$2} NR==2{b=$2} NR==3{c=$2} END{print (a==b && a!=c) ? "yes" : "no"}')"
eq "each arm has its own session" "yes" "$([ "$(wsess vanilla | sed -n 1p | cut -d' ' -f2)" != "$(wsess fused-cached | sed -n 1p | cut -d' ' -f2)" ] && echo yes || echo no)"
eq "a warm session persists (no --no-session-persistence on any call)" "0" "$(grep -c -- '--no-session-persistence' "$W/sess-all.log")"
eq "the question position is on each row" "1 2 1" "$(python3 -I -c 'import json,sys; print(" ".join(str(r["pos"]) for r in map(json.loads, open(sys.argv[1])) if r["arm"] == "vanilla"))' "$W/out-warm/results.jsonl")"
eq "question 1 against questions 2..k: n per group" "2 1" "$(lg 'r["metrics"]["vanilla.pos1.n"]') $(lg 'r["metrics"]["vanilla.pos2k.n"]')"
eq "question 1 against questions 2..k: mean cache_creation" "1000.0000 200.0000" "$(lg '"%.4f %.4f" % (r["metrics"]["vanilla.pos1.cache_creation_mean"], r["metrics"]["vanilla.pos2k.cache_creation_mean"])')"
eq "question 1 against questions 2..k: mean cache_read" "9000.0000 12000.0000" "$(lg '"%.4f %.4f" % (r["metrics"]["vanilla.pos1.cache_read_mean"], r["metrics"]["vanilla.pos2k.cache_read_mean"])')"
eq "question 1 against questions 2..k: cached_share" "0.8911 0.9756" "$(lg '"%.4f %.4f" % (r["metrics"]["vanilla.pos1.cached_share"], r["metrics"]["vanilla.pos2k.cached_share"])')"
eq "a later question in a session costs less than the first" "yes" "$(lg '"yes" if r["metrics"]["vanilla.pos2k.cost_mean"] < r["metrics"]["vanilla.pos1.cost_mean"] else "no"')"
eq "warm.tsv has a row per arm and position group" "fused-cached 1|fused-cached 2-k|vanilla 1|vanilla 2-k" "$(awk -F'\t' 'NR>1{print $1" "$2}' "$W/out-warm/warm.tsv" | sort | tr '\n' '|' | sed 's/|$//')"
eq "the row config records the warm-session size" "2" "$(lg 'r["config"]["warm_session"]')"
eq "the persisted session transcripts are removed after the run" "0" "$(find "$W/cc/projects/p" -type f 2>/dev/null | wc -l | tr -d ' ')"

rm -f "$W"/sess-*.log "$W/ledger.jsonl"
if STUB_FAIL_Q="queue lock" CLAUDE_CONFIG_DIR="$W/cc" python3 -I "$AB" run --repo "$R" --questions "$Q2" --out "$W/out-warmerr" --arms vanilla --model claude-sonnet-5-5 --pool 3 --n 3 --warm-session 2 --no-ledger > "$W/warmerr.txt" 2>&1; then fail "an errored warm call makes the run exit nonzero"; else pass "an errored warm call makes the run exit nonzero"; fi
eq "after a failed first call the next question opens a new session, not --resume" "--session-id --session-id --session-id" "$(wsess vanilla | awk '{print $1}' | tr '\n' ' ' | sed 's/ $//')"
eq "the three sessions have three different ids" "3" "$(wsess vanilla | cut -d' ' -f2 | sort -u | wc -l | tr -d ' ')"
eq "a question that opened a fresh session after a failed call is question 1 of it, not a warm one" "1 1 1" "$(python3 -I -c 'import json,sys; print(" ".join(str(r["pos"]) for r in map(json.loads, open(sys.argv[1]))))' "$W/out-warmerr/results.jsonl")"

STUB_MODE=wrongprose HIMMEL_EVAL_RUNS_LEDGER="$W/wrong-ledger.jsonl" python3 -I "$AB" run --repo "$R" --questions "$Q2" --out "$W/out-wrong" --arms vanilla --pool 1 --n 1 > "$W/wrong.txt" 2>&1
eq "wrong-answer/right-file control runs" "0" "$?"
eq "wrong-answer/right-file control keeps the file hit and the wrong prose" "True" "$(python3 -I -c 'import json,sys
r = json.loads(open(sys.argv[1]).readline())
print(r.get("file_hit") is True and "correct" not in r and "deleting the .git directory" in r.get("result", ""))' "$W/out-wrong/results.jsonl")"
eq "ledger cases and metrics call the scorer file-hit, never correct" "True" "$(python3 -I -c 'import json,sys
r = json.loads(open(sys.argv[1]).readline())
print(r["config"].get("scorer") == "file-hit" and r["metrics"].get("vanilla.file_hit") == 1
      and r["cases"]["a1"].get("vanilla.file_hit") is True
      and not any("correct" in k for d in [r["metrics"]] + list(r["cases"].values()) for k in d))' "$W/wrong-ledger.jsonl")"
eq "errored rows keep an empty reply" "True" "$(python3 -I -c 'import json,sys
print(all(r.get("result") == "" and "correct" not in r for r in map(json.loads, open(sys.argv[1]))))' "$W/out-garbage/results.jsonl")"
eq "warm sessions reset their per-answer route trace" "True" "$(python3 -I -c 'import json,sys
print(all(r.get("route_calls") == 1 and len(r.get("tool_trace", [])) == 1
          for r in map(json.loads, open(sys.argv[1])) if r["arm"] == "fused-cached"))' "$W/out-warm/results.jsonl")"

STUB_MODE=longprose python3 -I "$AB" run --repo "$R" --questions "$Q2" --out "$W/out-long" --arms vanilla --pool 1 --n 1 --no-ledger > "$W/long.txt" 2>&1
eq "a long reply runs" "0" "$?"
eq "reply evidence is capped at 4000 characters but the full named answer is scored" "True" "$(python3 -I -c 'import json,sys
r = json.loads(open(sys.argv[1]).readline())
print(r.get("result") == "X" * 4000 and r.get("file_hit") is True and r["named"] == ["docs/lock.md"])' "$W/out-long/results.jsonl")"

cat > "$W/qmdown" <<'EOF'
#!/usr/bin/env python3
import json, os, sys
a = json.load(sys.stdin)
log = os.path.join(os.environ["STUB_DIR"], "qmd-own-%s.log" % os.environ["QMD_URL"])
open(log, "a").write(json.dumps(a) + "\n")
own = ["scripts/eval/retrieval-eval/n%d.md" % i for i in range(a["limit"])]
mode = os.environ["QMD_URL"]
files = ["docs/f%d.md" % i for i in range(a["limit"])]
if mode.startswith("limit"):
    files = own
elif not mode.startswith("clean"):
    files = files[:1] + own[:1] + files[1:-1]
print(json.dumps([{"file": "qmd://himmel/" + f, "snippet": "bank excerpt" if f in own else "x"} for f in files]))
EOF
chmod +x "$W/qmdown"
repeat_run() {
    : > "$W/route.log"
    QMD_URL="$1" RETRIEVAL_EVAL_QMD_CMD="$W/qmdown" python3 -I "$AB" run --repo "$R" --questions "$Q2" --out "$W/out-$1" --arms "${2:-fused-cached}" --model claude-sonnet-5-5 --pool 1 --n 1 --retrieval-timeout 5 --no-ledger > "$W/$1.txt" 2>&1
}
row() { python3 -I -c 'import json,sys; r=json.loads(open(sys.argv[1]).readline()); print(eval(sys.argv[2]))' "$W/out-$1/results.jsonl" "$2"; }
sent() { wc -l < "$W/qmd-own-$1.log" | tr -d ' '; }
repeat_run repeat
eq "the fused route counts every qmd request it sent, the repeat too" "2 2 0" "$(sent repeat) $(row repeat 'r["qmd_calls"]') $(row repeat 'r["route_failed"]')"
repeat_run limit
eq "one question sends at most 3 qmd requests and the route call fails once" "3 3 1" "$(sent limit) $(row limit 'r["qmd_calls"]') $(row limit 'r["route_failed"]')"
eq "the refusal names the answer run's own limit" "not sent: answer-ab limit of 3 qmd requests per question reached" "$(row limit 'r["tool_trace"][0]["failure"]')"

for arm in bm25-rerank vec-rerank hybrid-rerank; do
    repeat_run "clean-$arm" "$arm" || fail "$arm clean run"
    eq "$arm keeps a clean reply" "1 1 docs/f0.md docs/f1.md docs/f2.md docs/f3.md docs/f4.md" "$(sent "clean-$arm") $(row "clean-$arm" 'r["qmd_calls"]') $(row "clean-$arm" '" ".join(r["tool_trace"][0]["files"])')"
    cp "$W/route.log" "$W/clean-$arm.log"
    repeat_run "$arm" "$arm" || fail "$arm refill run"
    eq "$arm counts the refill" "2 2 0" "$(sent "$arm") $(row "$arm" 'r["qmd_calls"]') $(row "$arm" 'r["route_failed"]')"
    eq "$arm refills without the bank file" "docs/f0.md docs/f1.md docs/f2.md docs/f3.md docs/f4.md" "$(row "$arm" '" ".join(r["tool_trace"][0]["files"])')"
    if [ -s "$W/route.log" ] && cmp -s "$W/clean-$arm.log" "$W/route.log"; then pass "$arm returns exactly the clean excerpts"; else fail "$arm returned different excerpts"; fi
    repeat_run "limit-$arm" "$arm" || fail "$arm limit run"
    eq "$arm stops at the question limit" "3 3 1" "$(sent "limit-$arm") $(row "limit-$arm" 'r["qmd_calls"]') $(row "limit-$arm" 'r["route_failed"]')"
done

cat > "$W/qmd-trace" <<'EOF'
#!/usr/bin/env bash
in="$(cat)"
case "$in" in
*broken*) exit 3 ;;
*) printf '[{"file":"qmd://himmel/docs/lock.md","snippet":"queue lock"}]\n' ;;
esac
EOF
chmod +x "$W/qmd-trace"
STUB_ROUTE_TWICE=1 RETRIEVAL_EVAL_QMD_CMD="$W/qmd-trace" python3 -I "$AB" run --repo "$R" --questions "$Q2" --out "$W/out-trace" --arms bm25-rerank,fused-cached --pool 1 --n 1 --no-ledger > "$W/trace.txt" 2>&1
eq "a session with a failed route still answers" "0" "$?"
eq "route evidence keeps both calls, ordered files and failure detail" "True" "$(python3 -I -c 'import json,sys
rows = list(map(json.loads, open(sys.argv[1])))
print(len(rows) == 2 and all(r.get("route_calls") == 2 and len(r.get("tool_trace", [])) == 2
      and r["tool_trace"][0] == {"query": "where is the queue lock described", "files": ["docs/lock.md"] + (["docs/other.md"] if r["arm"] == "fused-cached" else []), "failure": None}
      and r["tool_trace"][1]["query"] == "broken backend"
      and r["tool_trace"][1]["failure"] == "qmd failed (rc 3)"
      for r in rows))' "$W/out-trace/results.jsonl")"

rm -f "$W"/sess-*.log
RR="$(cd "$R" && pwd -P)"
bankrow='{"id":"a1","kind":"where","q":"where is the queue lock described","gold":["docs/lock.md"],"reason":[],"note":"BANKSECRET"}'
mkdir -p "$R/scripts/eval/retrieval-eval" "$R/.claude/worktrees/x/scripts/eval/retrieval-eval"
for f in scripts/eval/retrieval-eval/questions.jsonl scripts/eval/retrieval-eval/questions-v2.jsonl inrepo-bank.jsonl; do
  printf '%s\n' "$bankrow" > "$R/$f"
done
printf '/.claude/worktrees\n' > "$R/.gitignore"
printf '%s\n' "${bankrow%\}},\"wt\":\"BANKSECRET-wt\"}" > "$R/.claude/worktrees/x/scripts/eval/retrieval-eval/questions.jsonl"
git -C "$R" add -A && git -C "$R" -c user.email=t@t -c user.name=t commit -q -m banks
printf 'BANKSECRET-untracked\n' > "$R/untracked-bank.txt"
inrepo="$R/inrepo-bank.jsonl"
python3 -I "$AB" run --repo "$R" --questions "$inrepo" --out "$W/out-deny" --arms "$REAL" --model claude-sonnet-5-5 --pool 1 --n 1 --no-ledger > "$W/deny.txt" 2>&1
eq "a deny-rule run completes" "0" "$?"
eq "four sessions ran" "4" "$(wc -l < "$W/sess-cwd.log" | tr -d ' ')"
eq "no session runs inside the repo, or in a tree under it" "0" "$(awk '{print $1}' "$W/sess-cwd.log" | grep -c "^$RR")"
eq "no bank bytes are in any session's cwd tree (an ignored worktree copy and an untracked file included, neither byte-identical to a bank)" "0" "$(awk '{s += $2} END {print s + 0}' "$W/sess-cwd.log")"
eq "the rest of the repo is still in the session's cwd tree" "4" "$(awk '{s += $3} END {print s + 0}' "$W/sess-cwd.log")"
eq "the session's scratch export is gone after the run" "no" "$([ -e "$(awk 'NR==1 {print $1}' "$W/sess-cwd.log")" ] && echo yes || echo no)"
eq "the repo's own bank is untouched" "1" "$(grep -c BANKSECRET "$R/scripts/eval/retrieval-eval/questions.jsonl")"
for arm in vanilla routed; do
  if [ "$arm" = vanilla ]; then sel="$(grep 'mcp-vanilla' "$W/sess-all.log")"; else sel="$(grep -v 'mcp-vanilla' "$W/sess-all.log")"; fi
  calls="$(printf '%s\n' "$sel" | grep -c .)"
  eq "$arm session: every call carries --disallowedTools" "$calls" "$(printf '%s\n' "$sel" | grep -cF -- '--disallowedTools')"
  for bank in scripts/eval/retrieval-eval/questions.jsonl scripts/eval/retrieval-eval/questions-v2.jsonl inrepo-bank.jsonl; do
    eq "$arm session: every call denies Read of $bank" "$calls" "$(printf '%s\n' "$sel" | grep -cF -- "Read(/$RR/$bank)")"
  done
  eq "$arm session: every call denies Read of a bank copy anywhere" "$calls" "$(printf '%s\n' "$sel" | grep -cF -- 'Read(//**/scripts/eval/retrieval-eval/questions*.jsonl)')"
done
eq "vanilla still has tools Read, Grep, Glob only" "Read,Grep,Glob" "$(sort -u "$W/sess-allowed-vanilla.log")"

rm -f "$W"/sess-*.log
extrow='{"id":"a1","kind":"where","q":"where is the queue lock described","gold":["docs/lock.md"],"reason":[],"note":"BANKSECRET-ext"}'
printf '%s\n' "$extrow" > "$W/ext-bank.jsonl"
printf '%s\n' "$extrow" > "$R/renamed-copy.dat"
git -C "$R" add renamed-copy.dat && git -C "$R" -c user.email=t@t -c user.name=t commit -q -m renamed
python3 -I "$AB" run --repo "$R" --questions "$W/ext-bank.jsonl" --out "$W/out-ext" --arms vanilla --model claude-sonnet-5-5 --pool 1 --n 1 --no-ledger > "$W/ext.txt" 2>&1
eq "an external-bank run completes" "0" "$?"
eq "a tracked copy of an external --questions file is not in the session's cwd tree" "0" "$(awk '{s += $2} END {print s + 0}' "$W/sess-cwd.log")"

rm -f "$W/ledger-route.jsonl"
STUB_ROUTE_TWICE=1 RETRIEVAL_EVAL_QMD_CMD="$W/qmd-trace" HIMMEL_EVAL_RUNS_LEDGER="$W/ledger-route.jsonl" python3 -I "$AB" run --repo "$R" --questions "$Q2" --out "$W/out-route" --arms vanilla,bm25-rerank,hybrid-rerank,fused-cached --model claude-sonnet-5-5 --pool 3 --n 3 > "$W/route-run.txt" 2>&1
eq "a run with the hybrid-rerank arm completes" "0" "$?"
rrow() { python3 -I -c 'import json,sys
rows = [r for r in map(json.loads, open(sys.argv[1])) if r["arm"] == sys.argv[2]]
print(" ".join(sorted({"%d/%d/%d/%d" % (r["route_calls"], r["qmd_calls"], r["graph_calls"], r["route_failed"]) for r in rows})), len(rows))' "$W/out-route/results.jsonl" "$1"; }
eq "route_calls_counted: two route calls give route_calls 2 and qmd_calls 2 on a qmd-only arm" "2/2/0/1 3" "$(rrow hybrid-rerank)"
eq "route_calls_counted: the bm25 arm counts the same" "2/2/0/1 3" "$(rrow bm25-rerank)"
eq "route_calls_counted: the fused route counts its graph call beside the qmd call" "2/2/2/1 3" "$(rrow fused-cached)"
eq "no_route_shows_zero: a session with no route tool shows 0 calls, 0 qmd, 0 graph, 0 failed" "0/0/0/0 3" "$(rrow vanilla)"
eq "no_route_shows_zero: one-turn rows show zero too" "True" "$(python3 -I -c 'import json,sys
print(all(r["qmd_calls"] == 0 and r["graph_calls"] == 0 and r["route_failed"] == 0 for r in map(json.loads, open(sys.argv[1]))))' "$W/out/results.jsonl")"
eq "failed_route_counted: the failed qmd call is one failure on each routed row, and the ok call is not" "1 1 1" "$(rrow bm25-rerank | cut -d/ -f4 | cut -d' ' -f1) $(rrow hybrid-rerank | cut -d/ -f4 | cut -d' ' -f1) $(rrow fused-cached | cut -d/ -f4 | cut -d' ' -f1)"
eq "the route record counts the arm in the ledger row" "6 6 3 6" "$(python3 -I -c 'import json,sys
m = json.loads(open(sys.argv[1]).readline())["metrics"]
print(m["hybrid-rerank.qmd_calls"], m["fused-cached.qmd_calls"], m["hybrid-rerank.route_failed"], m["fused-cached.graph_calls"])' "$W/ledger-route.jsonl")"
rtt() { awk -F'\t' -v a="$1" -v c="$2" 'NR==1{for(i=1;i<=NF;i++)h[$i]=i;next} $1==a{print $h[c]}' "$W/out-route/table.tsv"; }
eq "table carries per-arm route_failed: 0 for clean vanilla, 3 for each failing routed arm" "0 3 3 3" "$(rtt vanilla route_failed) $(rtt bm25-rerank route_failed) $(rtt hybrid-rerank route_failed) $(rtt fused-cached route_failed)"
eq "an arm whose every session called the route is tested" "1.0 0 None" "$(python3 -I -c 'import json,sys
m = json.loads(open(sys.argv[1]).readline())["metrics"]
print(m["hybrid-rerank.route_use"], m["hybrid-rerank.not_tested"], m.get("vanilla.route_use"))' "$W/ledger-route.jsonl")"
rm -f "$W/ledger-low.jsonl"
STUB_NOROUTE_Q="zeta" HIMMEL_EVAL_RUNS_LEDGER="$W/ledger-low.jsonl" python3 -I "$AB" run --repo "$R" --questions "$Q2" --out "$W/out-low" --arms hybrid-rerank --model claude-sonnet-5-5 --pool 3 --n 3 > "$W/low.txt" 2>&1
eq "below_80_marked_not_tested: 2 of 3 sessions using the route is not tested" "0.67 1" "$(python3 -I -c 'import json,sys
m = json.loads(open(sys.argv[1]).readline())["metrics"]
print("%.2f" % m["hybrid-rerank.route_use"], m["hybrid-rerank.not_tested"])' "$W/ledger-low.jsonl")"
eq "below_80_marked_not_tested: the run says so on stdout" "1" "$(grep -c '^NOT TESTED: hybrid-rerank' "$W/low.txt")"

rm -f "$W/qmd.log"
python3 -I "$AB" run --repo "$R" --questions "$Q2" --out "$W/out-hy" --arms hybrid-rerank --model claude-sonnet-5-5 --pool 1 --n 1 --no-ledger > "$W/hy.txt" 2>&1
eq "hybrid_rerank_sends_both_types: one request carries lex and vec with rerank true" "1" "$(grep '"type": "lex"' "$W/qmd.log" | grep '"type": "vec"' | grep -c '"rerank": true')"

SU="http://127.0.0.1:47999/mcp"
PD="$W/pair"; mkdir -p "$PD/graph-s/graphify-out" "$PD/graph-l/graphify-out"
printf '{"nodes": []}\n' > "$PD/graph-s/graphify-out/graph.json"
printf '{"nodes": []}\n' > "$PD/graph-l/graphify-out/graph.json"
SECOND="$(git -C "$R" rev-parse HEAD~1)"; FIRST="$(git -C "$R" rev-parse HEAD~2)"
printf '{"first": "%s", "second": "%s", "state": "l", "doc_count": 5, "index": "%s/index.sqlite", "served_url": "%s", "graph_built_at": {"%s": "%s/graph-s", "%s": "%s/graph-l"}}\n' "$FIRST" "$SECOND" "$PD" "$SU" "$FIRST" "$PD" "$SECOND" "$PD" > "$PD/pair.json"
# shellcheck disable=SC2016  # the stub's own $-expansion must stay literal
printf '#!/usr/bin/env bash\nprintf "{\\"totalDocuments\\": %%s}\\n" "${STUB_DOCS:-5}"\n' > "$W/status"
chmod +x "$W/status"
pa() {
    local tag="$1"; shift
    local e=(); while [ "$1" != -- ]; do e+=("$1"); shift; done; shift
    env "${e[@]}" HIMMEL_EVAL_RUNS_LEDGER="$W/ledger-$tag.jsonl" RETRIEVAL_EVAL_QMD_STATUS_CMD="$W/status" \
        python3 -I "$AB" run --repo "$R" --questions "$Q2" --out "$W/out-$tag" --pair "$PD/pair.json" --model claude-sonnet-5-5 --pool 3 --n 3 "$@" > "$W/pa-$tag.txt" 2>&1
}
rm -f "$W"/sess-*.log
for u in unset "http://127.0.0.1:8181/mcp" "http://[::1]:8181/mcp" "http://127.0.0.1:47998/mcp"; do
    if [ "$u" = unset ]; then pa alias -u QMD_URL -- --index-state l --arms hybrid-rerank; rc=$?
    else pa alias "QMD_URL=$u" -- --index-state l --arms hybrid-rerank; rc=$?; fi
    eq "refuses_live_url_alias: $u is refused with exit 2, no row, no session" "2 absent absent" "$rc $([ -s "$W/ledger-alias.jsonl" ] && echo present || echo absent) $([ -e "$W/sess-all.log" ] && echo present || echo absent)"
done
pa count "QMD_URL=$SU" STUB_DOCS=7 -- --index-state l --arms hybrid-rerank
eq "refuses_count_mismatch: a served count that is not pair.json's is refused with exit 2, no row, no session" "2 absent absent" "$? $([ -s "$W/ledger-count.jsonl" ] && echo present || echo absent) $([ -e "$W/sess-all.log" ] && echo present || echo absent)"
pa label "QMD_URL=$SU" -- --index-state s --arms hybrid-rerank
eq "a state label that is not the served index's state is refused with exit 2" "2 absent" "$? $([ -s "$W/ledger-label.jsonl" ] && echo present || echo absent)"
pa half "QMD_URL=$SU" -- --arms hybrid-rerank
eq "--pair without --index-state is a usage error" "64" "$?"
pa old "QMD_URL=$SU" -- --index-state l --arms grep
eq "a one-turn arm under a pair is a usage error" "64" "$?"
rm -f "$W"/sess-*.log
pa good "QMD_URL=$SU" -- --index-state l --arms hybrid-rerank
eq "the pair's own URL runs" "0" "$?"
eq "row_records_served_index: config names state, both commits, the served path and its count" "l $FIRST $SECOND $PD/index.sqlite 5" "$(python3 -I -c 'import json,sys
c = json.loads(open(sys.argv[1]).readline())["config"]
p = c["pair"]
print(p["index_state"], p["first"], p["second"], p["index"], p["doc_count"])' "$W/ledger-good.jsonl")"
eq "every session row carries the index state" "l" "$(python3 -I -c 'import json,sys
print(sorted({r["index_state"] for r in map(json.loads, open(sys.argv[1]))})[0])' "$W/out-good/results.jsonl")"
rm -f "$W"/sess-*.log
pa env "QMD_URL=$SU" "WORKER_GRAPH_OUT=$R/graphify-out" -- --index-state l --arms fused-cached
eq "a fused-cached pair run completes" "0" "$?"
eq "route_env_carries_graph_out: the route server gets the pair graph, never the caller's WORKER_GRAPH_OUT, and the sink path" "$PD/graph-l/graphify-out yes" "$(python3 -I -c 'import json,sys
envs = [json.loads(l) for l in open(sys.argv[1])]
print(sorted({e.get("WORKER_GRAPH_OUT") for e in envs})[0], "yes" if all(e.get("ANSWER_AB_ROUTE_SINK") for e in envs) else "no")' "$W/sess-env.log")"
rm -rf "$PD/graph-l/graphify-out"; ln -s "$R/graphify-out" "$PD/graph-l/graphify-out"
rm -f "$W/ledger-sym.jsonl" "$W"/sess-*.log
pa sym "QMD_URL=$SU" -- --index-state l --arms fused-cached
eq "refuses_primary_graph_by_symlink: a pair graph that links to the checkout's graphify-out is refused, no row, no session" "2 absent absent" "$? $([ -s "$W/ledger-sym.jsonl" ] && echo present || echo absent) $([ -e "$W/sess-all.log" ] && echo present || echo absent)"

rm -f "$W"/sess-*.log
python3 -I "$AB" run --repo "$R" --questions "$Q2" --out "$W/out-rev" --arms vanilla --model claude-sonnet-5-5 --pool 1 --n 1 --no-ledger --rev "$SECOND" > "$W/rev.txt" 2>&1
python3 -I "$AB" run --repo "$R" --questions "$Q2" --out "$W/out-norev" --arms vanilla --model claude-sonnet-5-5 --pool 1 --n 1 --no-ledger > "$W/norev.txt" 2>&1
eq "rev_exports_that_commit: --rev gives the tree of that commit, no --rev gives HEAD's" "0 1" "$(awk '{print $4}' "$W/sess-cwd.log" | tr '\n' ' ' | sed 's/ $//')"
python3 -I "$AB" run --repo "$R" --questions "$Q2" --out "$W/out-badrev" --arms vanilla --pool 1 --n 1 --no-ledger --rev no-such-rev > "$W/badrev.txt" 2>&1
eq "an unknown --rev is a usage error" "64" "$?"

SS="$HERE/stale-sessions.py"
cat > "$W/ab-stub.py" <<'EOF'
import json, os, sys
a = sys.argv[1:]
d = os.environ["STUB_DIR"]
open(os.path.join(d, "driver.log"), "a").write(json.dumps({"argv": a, "qmd_url": os.environ.get("QMD_URL")}) + "\n")
out = a[a.index("--out") + 1]
os.makedirs(out, exist_ok=True)
open(os.path.join(out, "results.jsonl"), "w").write(json.dumps({"cost_usd": float(os.environ.get("STUB_SPEND", "0"))}) + "\n" + ("not json\n" if os.environ.get("STUB_BAD_ROW") else ""))
EOF
python3 -I -c 'import json,sys
rows = [{"id": "d%d" % i, "q": "where is the queue lock described %d" % i, "gold": ["docs/lock.md"], "reason": []} for i in range(16)]
rows.append({"id": "nogold", "q": "no gold here", "gold": [], "reason": []})
open(sys.argv[1], "w").write("".join(json.dumps(r) + "\n" for r in rows))
plan = {"pairs": [{"pair": sys.argv[2], "questions": sys.argv[1], "repo": sys.argv[3], "out": "%s/drv/o%d" % (sys.argv[4], i)} for i in range(4)]}
open(sys.argv[5], "w").write(json.dumps(plan))' "$W/q16.jsonl" "$PD/pair.json" "$R" "$W" "$W/plan4.json"
rm -rf "$W/drv"; rm -f "$W/driver.log"
STALE_SESSIONS_AB="$W/ab-stub.py" STUB_SPEND=6 python3 -I "$SS" --plan "$W/plan4.json" --max-usd 18 > "$W/drv.txt" 2>&1
rc=$?
dm() { python3 -I -c 'import json,sys
print(" ".join(a["argv"][a["argv"].index(sys.argv[2]) + 1] for a in map(json.loads, open(sys.argv[1]))))' "$W/driver.log" "$1"; }
eq "driver_shares_budget: each process gets what is still unspent, and the run stops at zero" "18.0000 12.0000 6.0000" "$(dm --max-usd)"
if [ "$rc" -ne 0 ] && grep -q 'STOPPED' "$W/drv.txt"; then pass "driver_shares_budget: stopping at zero is a nonzero STOPPED exit (rc $rc)"; else fail "driver_shares_budget: stopping at zero is a nonzero STOPPED exit (rc $rc)"; fi
eq "driver_sets_pool_and_n: --pool and --n are the pair's gold question count, not the defaults" "16 16 16" "$(dm --pool)"
eq "driver_sets_pool_and_n: --n too" "16 16 16" "$(dm --n)"
eq "driver_sets_repo_to_second_commit: each process is given the pair's second commit" "$SECOND" "$(dm --rev | cut -d' ' -f1)"
eq "the driver names the pair, its state and its served URL to each process" "l $PD/pair.json $SU" "$(python3 -I -c 'import json,sys
a = json.loads(open(sys.argv[1]).readline())
g = lambda f: a["argv"][a["argv"].index(f) + 1]
print(g("--index-state"), g("--pair"), a["qmd_url"])' "$W/driver.log")"
STALE_SESSIONS_AB="$W/ab-stub.py" STUB_SPEND=0 python3 -I "$SS" --plan "$W/plan4.json" --max-usd 18 > "$W/drvre.txt" 2>&1
rc=$?
eq "driver_refuses_existing_rows: an out dir that already holds results is refused before any process runs" "1 1" "$([ "$rc" -ne 0 ] && echo 1 || echo 0) $(grep -c 'already holds results.jsonl' "$W/drvre.txt")"
rm -rf "$W/drv"; rm -f "$W/driver.log"
STALE_SESSIONS_AB="$W/ab-stub.py" STUB_SPEND=0 python3 -I "$SS" --plan "$W/plan4.json" --max-usd 18 > "$W/drv0.txt" 2>&1
eq "a plan that never spends runs every pair" "0 4" "$? $(wc -l < "$W/driver.log" | tr -d ' ')"
rm -rf "$W/drv"; rm -f "$W/driver.log"
STALE_SESSIONS_AB="$W/ab-stub.py" STUB_SPEND=1 STUB_BAD_ROW=1 python3 -I "$SS" --plan "$W/plan4.json" --max-usd 18 > "$W/drvbad.txt" 2>&1
eq "driver_fails_closed_on_unreadable_row: a spend row that cannot be read stops the plan, naming the file and line" "1 1" "$(wc -l < "$W/driver.log" | tr -d ' ') $(grep -c 'cannot read the spend of .*results.jsonl line 2' "$W/drvbad.txt")"
rm -rf "$W/drv"; rm -f "$W/driver.log"
python3 -I -c 'import json,sys
e = lambda out: {"pair": sys.argv[1], "questions": sys.argv[2], "repo": sys.argv[3], "out": out}
open(sys.argv[5], "w").write(json.dumps({"pairs": [e(sys.argv[4] + "/drv/dup"), e(sys.argv[4] + "/drv/../drv/dup")]}))' "$PD/pair.json" "$Q2" "$R" "$W" "$W/plandup.json"
STALE_SESSIONS_AB="$W/ab-stub.py" STUB_SPEND=1 python3 -I "$SS" --plan "$W/plandup.json" --max-usd 18 > "$W/drvdup.txt" 2>&1
rc=$?
eq "driver_refuses_duplicate_out: two pairs on one out dir, however spelled, are refused before any process runs" "1 0 1" "$([ "$rc" -ne 0 ] && echo 1 || echo 0) $([ -e "$W/driver.log" ] && echo 1 || echo 0) $(grep -c 'share one out dir' "$W/drvdup.txt")"
rm -rf "$W/drv"
python3 -I -c 'import json,sys
plan = {"pairs": [{"pair": sys.argv[1], "questions": sys.argv[2], "repo": sys.argv[3], "out": sys.argv[4] + "/drv/real"}]}
open(sys.argv[5], "w").write(json.dumps(plan))' "$PD/pair.json" "$Q2" "$R" "$W" "$W/plan1.json"
rm -f "$W"/sess-*.log; rm -rf "$PD/graph-l/graphify-out"; mkdir -p "$PD/graph-l/graphify-out"; printf '{"nodes": []}\n' > "$PD/graph-l/graphify-out/graph.json"
RETRIEVAL_EVAL_QMD_STATUS_CMD="$W/status" HIMMEL_EVAL_RUNS_LEDGER="$W/ledger-drv.jsonl" python3 -I "$SS" --plan "$W/plan1.json" --max-usd 18 --arms hybrid-rerank --model claude-sonnet-5-5 > "$W/drvreal.txt" 2>&1
eq "the driver runs the real answer-ab on the pair's second-commit tree: 3 sessions, none holding the later file" "0 3 0" "$? $(wc -l < "$W/drv/real/results.jsonl" | tr -d ' ') $(awk '{s += $4} END {print s + 0}' "$W/sess-cwd.log")"

printf '\n%d failure(s)\n' "$fails"
[ "$fails" -eq 0 ]
