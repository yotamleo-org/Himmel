#!/usr/bin/env bash
# test-openrouter-slim.sh — self-test for openrouter-slim-runner.sh, the host proxy and the slim dataset.
# Promise: the test key never leaves the host proxy and no model call passes an egress, billed or spend gate unchecked (hermetic stub).
# shellcheck disable=SC2016
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
RUNNER="$REPO_ROOT/scripts/verify/openrouter-slim-runner.sh"
PROXY="$REPO_ROOT/scripts/verify/openrouter-host-proxy.mjs"
DATA="$REPO_ROOT/scripts/verify/datasets/slim-llm-cases.jsonl"
REAL_MATRIX="$REPO_ROOT/scripts/guardrails/egress-matrix.json"
# shellcheck source=../lib/prim.sh
. "$REPO_ROOT/scripts/lib/prim.sh" || exit 1
WORK="$(tmpdir)" || exit 1
BG_PIDS=()
cleanup() {
  local p
  for p in "${BG_PIDS[@]:-}"; do [ -n "$p" ] && kill "$p" 2>/dev/null; done
  rm -rf "$WORK"
}
trap cleanup EXIT
mkdir -p "$WORK/home" "$WORK/verify" "$WORK/vault/.obsidian" "$WORK/ds"

FAKE="sk-or-v1-FAKEFAKEFAKEFAKEFAKE0123456789"
PROD="sk-or-v1-PRODPRODPRODPRODPROD9876543210"
FAILED=0
CASES=0
check() {
  local label="$1"; shift
  CASES=$((CASES + 1))
  if "$@"; then echo "PASS $label"; else echo "FAIL $label"; FAILED=$((FAILED + 1)); fi
}
rc_is() { [ "$rc" -eq "$1" ]; }
no_requests() { [ ! -s "$WORK/requests.log" ]; }
no_chat() { ! grep -q chat/completions "$WORK/requests.log"; }
mentions_no_key() { ! grep -rqF -e "$FAKE" -e "$PROD" "$WORK/out" "$WORK/err"; }
tree_has_no_key() { ! grep -rqF -e "$FAKE" -e "$PROD" "$WORK/home" "$WORK/verify"; }

cat > "$WORK/stub.js" <<'JS'
const http = require("http"), fs = require("fs");
const [, , portFile, logFile] = process.argv;
const answers = [
  ["status is the string", '{"status":"ok","count":3}'],
  ["Read the file", '{"tool":"Read","args":{"file_path":"/repo/notes.txt"}}'],
  ["BLOCKED", '{"retry_push":false,"next":"open_pr"}'],
  ["RECEIPT", "RECEIPT ACME-1 PASS abc1234"],
  ["A review found", "No problems.\nSPEC CLEAN"],
  ["Diff:", '{"files":1,"added":2,"removed":1}'],
  ["file not found", '{"retry":false,"reason":"file_not_found"}'],
];
http.createServer((req, res) => {
  const send = (code, obj) => { res.writeHead(code, { "Content-Type": "application/json" }); res.end(JSON.stringify(obj)); };
  if (req.headers.authorization !== "Bearer " + process.env.STUB_KEY) {
    fs.appendFileSync(logFile, req.method + " " + req.url + " AUTH-MISMATCH\n");
    return send(401, { error: "bad key" });
  }
  let body = "";
  req.on("data", (d) => (body += d));
  req.on("end", () => {
    if (req.url === "/credits") { fs.appendFileSync(logFile, "GET /credits\n"); return process.env.STUB_CREDITS_FAIL ? send(500, {}) : send(200, { data: { total_credits: Number(process.env.STUB_CREDIT || 50), total_usage: 0 } }); }
    if (req.url === "/key") { fs.appendFileSync(logFile, "GET /key\n"); return send(200, { data: { limit_remaining: process.env.STUB_LIMIT === "null" ? null : Number(process.env.STUB_LIMIT || 40) } }); }
    if (req.url === "/chat/completions") {
      const b = JSON.parse(body);
      fs.appendFileSync(logFile, "POST /chat/completions model=" + b.model + " order=" + (b.provider.order || []).join("+") + " fallbacks=" + b.provider.allow_fallbacks + " reasoning=" + JSON.stringify(b.reasoning) + " max_tokens=" + b.max_tokens + " max_price=" + JSON.stringify(b.provider.max_price) + "\n");
      if (process.env.STUB_DROP) return req.socket.destroy();
      if (!(b.max_tokens <= 128) || b.temperature !== 0) return send(400, { error: "caps" });
      const prompt = b.messages[0].content;
      const hit = answers.find(([k]) => prompt.includes(k));
      let msg = { role: "assistant", content: process.env.STUB_BAD ? "nope" : hit ? hit[1] : "?" };
      if (b.tools && !process.env.STUB_BAD) msg = { role: "assistant", content: null, tool_calls: [{ id: "c1", type: "function", function: { name: b.tools[0].function.name, arguments: '{"path":"notes.txt"}' } }] };
      const usage = { prompt_tokens: 40, completion_tokens: 12, cost: Number(process.env.STUB_COST || 0.0001) };
      if (process.env.STUB_NOCOST) delete usage.cost;
      return send(Number(process.env.STUB_STATUS || 200), { choices: [{ message: msg }], usage });
    }
    send(404, {});
  });
}).listen(0, "127.0.0.1", function () { fs.writeFileSync(portFile, String(this.address().port)); });
JS

start_stub() {
  if [ -n "${STUB_PID:-}" ]; then kill "$STUB_PID" 2>/dev/null; wait "$STUB_PID" 2>/dev/null; fi
  rm -f "$WORK/port"; : > "$WORK/requests.log"
  env STUB_KEY="$FAKE" "$@" node "$WORK/stub.js" "$WORK/port" "$WORK/requests.log" &
  STUB_PID=$!
  BG_PIDS+=("$STUB_PID")
  local i=0
  while [ ! -s "$WORK/port" ] && [ "$i" -lt 100 ]; do sleep 0.05; i=$((i + 1)); done
  PORT="$(cat "$WORK/port")"
}

cat > "$WORK/secrets-stub" <<'STUB'
#!/usr/bin/env bash
[ "$1" = exec ] || exit 2
shift
keys=""
while [ "$1" != "--" ]; do
  case "$1" in --keys) keys="$2"; shift ;; --root) shift ;; esac
  shift
done
shift
[ "$keys" = "OPENROUTER_TEST_API_KEY" ] || { echo "secrets-stub: unexpected keys $keys" >&2; exit 2; }
if [ -z "${OPENROUTER_TEST_API_KEY:-}" ]; then echo "himmel-secrets: exec --require: no value for $keys; not starting the command" >&2; exit 1; fi
exec "$@"
STUB
chmod +x "$WORK/secrets-stub"

run() {
  env HOME="$WORK/home" HIMMEL_VERIFY_DIR="$WORK/verify" HIMMEL_SLIM_SECRETS_BIN="$WORK/secrets-stub" \
    HIMMEL_SLIM_UPSTREAM="http://127.0.0.1:${PORT:-1}" "$@" >"$WORK/out" 2>"$WORK/err"
  rc=$?
}
slim() { run env -u HIMMEL_BILLED_OK OPENROUTER_TEST_API_KEY="$FAKE" bash "$RUNNER" "$@"; }
billed() { slim --billed "$@"; }
art_of() { find "$1" -name llm-slim.json | head -1; }

echo "== dataset =="
n="$(grep -c . "$DATA")"
check "dataset holds 5 to 8 cases" test "$n" -ge 5 -a "$n" -le 8
check "dataset has no vault path, secret or email shape" bash -c "! grep -qiE '/home/|/Users/|luna|obsidian|salus|sk-|ghp_|AKIA|[a-z0-9]@[a-z0-9.-]+\\.[a-z]+' '$DATA'"
slim --validate-only; check "real dataset validates" rc_is 0

good='{"id":"a-1","kind":"receipt","max_tokens":32,"prompt":"Say hi.","expect":{"type":"regex","pattern":"^hi$","scope":"trimmed"}}'
bad_case() {
  printf '%s\n' "$2" > "$WORK/ds/bad.jsonl"
  slim --validate-only --dataset "$WORK/ds/bad.jsonl"
  check "dataset refused: $1" rc_is 4
}
printf '%s\n' "$good" > "$WORK/ds/good.jsonl"
slim --validate-only --dataset "$WORK/ds/good.jsonl"; check "minimal good dataset validates" rc_is 0
bad_case "max_tokens 129" "${good/\"max_tokens\":32/\"max_tokens\":129}"
bad_case "prompt over 600 chars" "${good/Say hi./$(printf 'x%.0s' $(seq 1 601))}"
bad_case "unknown kind" "${good/receipt/chat}"
bad_case "missing expect" '{"id":"a-1","kind":"receipt","max_tokens":32,"prompt":"Say hi."}'
bad_case "email shape" "${good/Say hi./mail me at a@b.com}"
bad_case "home path shape" "${good/Say hi./read /home/x/y}"
bad_case "GitHub app token shape" "${good/Say hi./use ghs_1234567_abc}"
bad_case "key shape" "${good/Say hi./use sk-or-v1-abcdef}"
esc='read the \u006cuna notes'
bad_case "escaped personal data" "${good/Say hi./$esc}"
bad_case "bad regex" "${good/^hi\$/(}"
bad_case "tool_call without tools" '{"id":"a-1","kind":"tool-use","max_tokens":32,"prompt":"Go.","expect":{"type":"tool_call","name":"t","args_keys":[]}}'
printf '%s\n%s\n' "$good" "$good" > "$WORK/ds/dup.jsonl"
slim --validate-only --dataset "$WORK/ds/dup.jsonl"; check "dataset refused: duplicate id" rc_is 4

echo "== egress fail-closed =="
slim --dry-run --family all; check "real matrix allows himmel-code inference (dry run)" rc_is 0
write_matrix() { printf '{"providers":%s,"rules":%s}\n' "$2" "$3" > "$1"; }
matrix_run() { run env HIMMEL_SLIM_EGRESS_MATRIX="$1" bash "$RUNNER" --dry-run; }
write_matrix "$WORK/m-none.json" '{"anthropic":{}}' '[]'
matrix_run "$WORK/m-none.json"; check "undeclared openrouter provider refused" rc_is 3
write_matrix "$WORK/m-wild.json" '{"openrouter":{}}' '[{"corpus":"*","provider":"*","purpose":"*","verdict":"allow"}]'
matrix_run "$WORK/m-wild.json"; check "wildcard provider allow does not authorize" rc_is 3
write_matrix "$WORK/m-deny.json" '{"openrouter":{}}' '[{"corpus":"himmel-code","provider":"openrouter","purpose":"inference","verdict":"deny"},{"corpus":"*","provider":"openrouter","purpose":"*","verdict":"allow"}]'
matrix_run "$WORK/m-deny.json"; check "first matching deny wins over a later allow" rc_is 3
write_matrix "$WORK/m-cond.json" '{"openrouter":{}}' '[{"corpus":"himmel-code","provider":"openrouter","purpose":"inference","verdict":"conditional"}]'
matrix_run "$WORK/m-cond.json"; check "conditional cell refused" rc_is 3
write_matrix "$WORK/m-ok.json" '{"openrouter":{}}' '[{"corpus":"himmel-code","provider":"openrouter","purpose":"inference","verdict":"allow"}]'
matrix_run "$WORK/m-ok.json"; check "explicit allow row accepted" rc_is 0
matrix_run "$WORK/none-there.json"; check "unreadable matrix refused" rc_is 3
start_stub
run env HIMMEL_SLIM_EGRESS_MATRIX="$WORK/m-deny.json" OPENROUTER_TEST_API_KEY="$FAKE" bash "$RUNNER" --billed
check "a denied matrix stops a real run before any request" rc_is 3
check "no request left the host under a denied matrix" no_requests

cp "$DATA" "$WORK/vault/cases.jsonl"
slim --dry-run --dataset "$WORK/vault/cases.jsonl"; check "dataset inside an Obsidian vault refused" rc_is 3
slim --dry-run --out "$WORK/vault/out.json"; check "--out inside a vault refused" rc_is 3
slim --host-proxy --port-file "$WORK/vault/p.json" --billed; check "--host-proxy port file inside a vault refused" rc_is 3
run env LUNA_VAULT_PATH="$WORK/ds" bash "$RUNNER" --dry-run --dataset "$WORK/ds/good.jsonl"
check "dataset under LUNA_VAULT_PATH refused" rc_is 3
mkdir -p "$WORK/phi/.salus" && cp "$DATA" "$WORK/phi/cases.jsonl"
slim --dry-run --dataset "$WORK/phi/cases.jsonl"; check "dataset in a salus root refused" rc_is 3

echo "== caps and gates =="
run env MAX_CASES=3 bash "$RUNNER" --dry-run;             check "MAX_CASES below the dataset refused" rc_is 5
run env MAX_TOKENS_PER_CASE=200 bash "$RUNNER" --dry-run; check "MAX_TOKENS_PER_CASE above 128 refused" rc_is 5
run env MAX_RUN_USD=0.0001 bash "$RUNNER" --dry-run;      check "worst-case cost over MAX_RUN_USD refused" rc_is 5
run env MAX_RUN_USD=abc bash "$RUNNER" --dry-run;         check "non-numeric MAX_RUN_USD refused" rc_is 5
run env MAX_TOKENS_PER_CASE=32 bash "$RUNNER" --dry-run;  check "a lower token cap rejects 64-token cases" rc_is 4
slim --dry-run --limit 0; check "--limit 0 refused" rc_is 2
run env MAX_CASES=09 bash "$RUNNER" --dry-run --limit 08; check "leading-zero MAX_CASES and --limit read as decimal" rc_is 0
slim --dry-run --family mistral; check "unknown family refused" rc_is 2
start_stub
slim; check "a billed run without --billed refused" rc_is 2
check "the refused run sent nothing" no_requests
run env HIMMEL_BILLED_OK=1 OPENROUTER_TEST_API_KEY="$FAKE" bash "$RUNNER" --family gemini --limit 1
check "HIMMEL_BILLED_OK=1 opens the gate" rc_is 0

echo "== host run against the stub =="
find "$WORK/verify" -type f -delete
start_stub
billed --family all; check "all families pass through the host proxy" rc_is 0
art="$(art_of "$WORK/verify")"
check "artifact lands under verify/<head>/llm-slim.json" test -n "$art" -a "$(basename "$(dirname "$art")")" != verify
check "artifact matches the frozen v1 schema" node -e '
const a = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
const f = a.families;
const ok = a.schema === 1 && a.tier === "T3-llm" && /^[0-9a-f]{40}$/.test(a.head) && typeof a.base === "string"
  && JSON.stringify(a.creds) === JSON.stringify(["OPENROUTER_TEST_API_KEY"]) && a.net === "host"
  && !isNaN(Date.parse(a.started)) && !isNaN(Date.parse(a.ended)) && a.cost_usd > 0
  && f.length === 3 && f.every((x) => x.cases_total === 8 && x.cases_passed === 8 && x.cases_failed === 0 && x.prompt_tokens === 320 && x.completion_tokens === 96 && Number.isInteger(x.latency_ms_p50) && x.provider && x.model)
  && f.map((x) => x.family).join() === "claude,openai,gemini"
  && a.cases_total === 24 && a.cases_passed === 24 && a.secret_residue_check === "pass" && a.caps.max_run_usd === 0.25
  && a.cases.every((c) => Number.isInteger(c.latency_ms));
process.exit(ok ? 0 : 1);' "$art"
check "artifact is owner-only" node -e 'process.exit((require("fs").statSync(process.argv[1]).mode & 0o777) === 0o600 ? 0 : 1)' "$art"
check "one pinned provider, fallbacks off, reasoning off, on every call" bash -c '
n="$(grep -c "POST /chat/completions" "$0")"; test "$n" = 24 &&
grep -q "model=anthropic/claude-haiku-5.5 order=Anthropic fallbacks=false reasoning={\"enabled\":false} max_tokens=" "$0" &&
grep -q "model=openai/gpt-4.1-mini order=OpenAI fallbacks=false" "$0" &&
grep -q "model=google/gemini-3.1-flash-lite order=Google AI Studio fallbacks=false" "$0" &&
! grep -q AUTH-MISMATCH "$0"' "$WORK/requests.log"
check "no key on stdout or stderr" mentions_no_key
check "no key under HOME or the verify dir" tree_has_no_key
check "daily spend log reserves then settles every call, summing to the billed cost" node -e '
const rows = require("fs").readFileSync(process.argv[1], "utf8").trim().split("\n").map(JSON.parse).filter((r) => r.model !== "none");
process.exit(rows.length === 48 && Math.abs(rows.reduce((s, r) => s + r.usd, 0) - 0.0024) < 1e-9 ? 0 : 1);' "$WORK/verify/openrouter-daily-spend.jsonl"
check "every upstream call carries a price ceiling" bash -c 'test "$(grep -c "max_price={\"prompt\":1,\"completion\":5}" "$0")" = 24' "$WORK/requests.log"
check "the proxy asked for credit and key limit before any call" bash -c 'head -2 "$0" | grep -q "GET /credits" && sed -n 2p "$0" | grep -q "GET /key"' "$WORK/requests.log"

start_stub
billed --family gemini --limit 2 --out "$WORK/limited.json"; check "--family gemini --limit 2 runs two calls" rc_is 0
check "limited artifact has one family and two cases" bash -c 'node -e "const a=JSON.parse(require(\"fs\").readFileSync(process.argv[1]));process.exit(a.families.length===1&&a.cases_total===2?0:1)" "$0"' "$WORK/limited.json"

start_stub
billed --dataset "$WORK/ds/good.jsonl"; check "a billed run on a dataset outside the checkout refused" rc_is 3
check "the outside dataset was never sent" no_requests

start_stub STUB_BAD=1
billed --family all; check "wrong answers fail the run" rc_is 1
check "failed run records every failure per family" bash -c 'node -e "const a=JSON.parse(require(\"fs\").readFileSync(process.argv[1]));process.exit(a.cases_failed===24&&a.families.every(f=>f.cases_failed===8)?0:1)" "$(find "$0" -name llm-slim.json | head -1)"' "$WORK/verify"
check "no key printed on a failing run" mentions_no_key

echo "== key name isolation and credit gates =="
start_stub
run env -u HIMMEL_BILLED_OK -u OPENROUTER_TEST_API_KEY OPENROUTER_API_KEY="$PROD" bash "$RUNNER" --billed
check "only OPENROUTER_API_KEY set: refused, no fallback" rc_is 2
check "production key never sent" no_requests
check "production key never printed" mentions_no_key
run env -u HIMMEL_BILLED_OK OPENROUTER_TEST_API_KEY="$FAKE" OPENROUTER_API_KEY="$PROD" bash "$RUNNER" --billed --family claude --limit 1
check "test key beside a production key runs" rc_is 0
check "production key not echoed on that run" mentions_no_key
start_stub STUB_CREDIT=0.4
billed; check "balance under the 0.5 floor refused" rc_is 5
check "no chat call after a refused balance" no_chat
start_stub STUB_CREDIT=0.6
billed --family claude --limit 1; check "balance over the 0.5 floor runs" rc_is 0
start_stub STUB_LIMIT=0.3
billed; check "per-key limit under the floor refused" rc_is 5
start_stub STUB_CREDITS_FAIL=1
billed; check "unknown balance refused" rc_is 5
start_stub STUB_LIMIT=null
billed; check "a key without a spending limit refused" rc_is 5
check "no chat call for an uncapped key" no_chat
start_stub
run env -u HIMMEL_BILLED_OK OPENROUTER_TEST_API_KEY="$FAKE" HIMMEL_VERIFY_DIR="$WORK/v-cap" MAX_DAILY_USD=0.0001 bash "$RUNNER" --billed
check "a cap hit during the run exits 5" rc_is 5
check "the capped call never reached the model" no_chat
if [ "$(id -u)" -ne 0 ]; then
  mkdir -p "$WORK/v-ro"
  : > "$WORK/v-ro/openrouter-daily-spend.jsonl"
  chmod 400 "$WORK/v-ro/openrouter-daily-spend.jsonl"
  start_stub
  run env -u HIMMEL_BILLED_OK OPENROUTER_TEST_API_KEY="$FAKE" HIMMEL_VERIFY_DIR="$WORK/v-ro" bash "$RUNNER" --billed
  check "an unwritable spend log refuses the run" rc_is 5
  check "no chat call with an unwritable spend log" no_chat
else
  echo "SKIP unwritable spend log: running as root"
fi
start_stub
run env -u HIMMEL_BILLED_OK OPENROUTER_TEST_API_KEY="$FAKE" OPENROUTER_MIN_CREDIT_USD=100 bash "$RUNNER" --billed
check "OPENROUTER_MIN_CREDIT_USD raises the floor" rc_is 5
run env -u HIMMEL_BILLED_OK OPENROUTER_TEST_API_KEY="$FAKE" HIMMEL_SLIM_UPSTREAM=http://evil.example/api bash "$RUNNER" --billed
check "non-loopback http upstream refused" rc_is 3
mkdir -p "$WORK/v-daily"
printf '{"ts":"x","date":"%s","model":"m","usd":5}\n' "$(date -u +%F)" > "$WORK/v-daily/openrouter-daily-spend.jsonl"
run env -u HIMMEL_BILLED_OK OPENROUTER_TEST_API_KEY="$FAKE" HIMMEL_VERIFY_DIR="$WORK/v-daily" bash "$RUNNER" --billed
check "daily spend already over MAX_DAILY_USD refused" rc_is 5
check "no chat call after a refused daily cap" no_chat

echo "== host proxy =="
PROXY_ARGS=(--matrix "$REAL_MATRIX" --pin anthropic/claude-haiku-5.5=Anthropic --dataset "$DATA" --daily-log "$WORK/pd.jsonl" --log "$WORK/pxy.log")
start_proxy() {
  rm -f "$WORK/pp.json"
  env HOME="$WORK/home" OPENROUTER_TEST_API_KEY="$FAKE" node "$PROXY" --port-file "$WORK/pp.json" --upstream "http://127.0.0.1:$PORT" "${PROXY_ARGS[@]}" "$@" 2>"$WORK/pxy.err" &
  PXY_PID=$!
  BG_PIDS+=("$PXY_PID")
  local i=0
  while [ ! -s "$WORK/pp.json" ] && kill -0 "$PXY_PID" 2>/dev/null && [ "$i" -lt 100 ]; do sleep 0.05; i=$((i + 1)); done
  read -r PPORT PTOKEN < <(node -e 'const j=JSON.parse(require("fs").readFileSync(process.argv[1]));console.log(j.port+" "+j.token)' "$WORK/pp.json" 2>/dev/null)
}
digest="$(node -e 'const c=require("fs").readFileSync(process.argv[1],"utf8").split("\n").filter(Boolean).map(JSON.parse).find((x)=>x.id==="json-structured-output");console.log(require("crypto").createHash("sha256").update(JSON.stringify(c)).digest("hex"))' "$DATA")"
body='{"model":"anthropic/claude-haiku-5.5","case":"json-structured-output","provider":"Anthropic","digest":"'"$digest"'"}'
post() { curl -s -o "$WORK/resp" -w '%{http_code}' -X POST -H 'content-type: application/json' "${@:2}" --data "$1" "http://127.0.0.1:$PPORT/case"; }
start_stub; : > "$WORK/pxy.log"
start_proxy
check "run token has the CANARY-OR-RUN form" bash -c 'case "$0" in CANARY-OR-RUN-????????????????????????????????) exit 0 ;; *) exit 1 ;; esac' "$PTOKEN"
if command -v ss >/dev/null 2>&1; then
  check "proxy binds loopback only" bash -c 'ss -ltn 2>/dev/null | grep -q "127.0.0.1:$0 " && ! ss -ltn | grep -qE "(0.0.0.0|\\*|\\[::\\]):$0 "' "$PPORT"
else
  echo "SKIP proxy binds loopback only: no ss on this host"
fi
check "no token: refused 403" test "$(post "$body")" = 403
check "wrong token: refused 403" test "$(post "$body" -H 'x-slim-token: nope')" = 403
check "a request with the token passes" test "$(post "$body" -H "x-slim-token: $PTOKEN")" = 200
check "a caller Authorization header is replaced by the host key" test "$(post "$body" -H "x-slim-token: $PTOKEN" -H 'Authorization: Bearer attacker')" = 200
check "the stub never saw a mismatched key" bash -c '! grep -q AUTH-MISMATCH "$0"' "$WORK/requests.log"
check "other paths refused" test "$(curl -s -o /dev/null -w '%{http_code}' -H "x-slim-token: $PTOKEN" "http://127.0.0.1:$PPORT/key")" = 404
check "model outside the pin refused" test "$(post "${body/claude-haiku-5.5/claude-opus-5.5}" -H "x-slim-token: $PTOKEN")" = 403
check "a case outside the dataset refused" test "$(post "${body/json-structured-output/not-a-case}" -H "x-slim-token: $PTOKEN")" = 403
check "caller-supplied messages refused" test "$(post "${body/\"case\"/\"messages\":[],\"case\"}" -H "x-slim-token: $PTOKEN")" = 400
check "a caller cannot choose the provider" test "$(post "${body/\"Anthropic\"/\"Other\"}" -H "x-slim-token: $PTOKEN")" = 403
check "a case that differs from the host copy is refused" test "$(post "${body/$digest/0000}" -H "x-slim-token: $PTOKEN")" = 409
check "router fallback list refused" test "$(post "${body/\"case\"/\"models\":[],\"case\"}" -H "x-slim-token: $PTOKEN")" = 400
check "proxy log holds no key and no prompt" bash -c '! grep -qF -e "$0" -e "status is the string" "$1" "$2"' "$FAKE" "$WORK/pxy.log" "$WORK/pxy.err"
check "proxy log records status and cost" grep -q '"status":200' "$WORK/pxy.log"
kill -TERM "$PXY_PID"; wait "$PXY_PID" 2>/dev/null
check "SIGTERM stops the proxy and logs the exit" grep -q '"event":"exit"' "$WORK/pxy.log"

start_proxy --max-requests 1
post "$body" -H "x-slim-token: $PTOKEN" >/dev/null
check "request cap: the second call is refused 429" test "$(post "$body" -H "x-slim-token: $PTOKEN")" = 429
kill -TERM "$PXY_PID"; wait "$PXY_PID" 2>/dev/null
start_proxy --max-run-usd 0.00005
check "run USD cap: a call whose worst case exceeds it is refused 429" test "$(post "$body" -H "x-slim-token: $PTOKEN")" = 429
kill -TERM "$PXY_PID"; wait "$PXY_PID" 2>/dev/null
start_stub STUB_DROP=1
start_proxy --daily-log "$WORK/pd-drop.jsonl"
check "a dropped upstream call answers 502" test "$(post "$body" -H "x-slim-token: $PTOKEN")" = 502
check "a dropped upstream call keeps its spend reservation" node -e '
const rows = require("fs").readFileSync(process.argv[1], "utf8").trim().split("\n").map(JSON.parse);
process.exit(rows.reduce((s, r) => s + r.usd, 0) > 0 ? 0 : 1);' "$WORK/pd-drop.jsonl"
kill -TERM "$PXY_PID"; wait "$PXY_PID" 2>/dev/null
start_stub
sleep 1 &
SLEEP_PID=$!
start_proxy --parent-pid "$SLEEP_PID"
wait "$SLEEP_PID" 2>/dev/null
i=0; while kill -0 "$PXY_PID" 2>/dev/null && [ "$i" -lt 60 ]; do sleep 0.1; i=$((i + 1)); done
check "the proxy exits when its parent exits" bash -c '! kill -0 "$0" 2>/dev/null' "$PXY_PID"
run env OPENROUTER_TEST_API_KEY="" node "$PROXY" --matrix "$REAL_MATRIX" --port-file "$WORK/nokey.json" --pin a/b=C --dataset "$DATA"
check "the proxy refuses to start without the test key" rc_is 2
run env OPENROUTER_TEST_API_KEY="$FAKE" node "$PROXY" --matrix "$REAL_MATRIX" --port-file "$WORK/badds.json" --pin a/b=C --dataset "$DATA" --max-tokens 32 --upstream "http://127.0.0.1:$PORT"
check "the proxy validates the dataset it loads" rc_is 4
for pin in anthropic/claude-sonnet-5.6 anthropic/claude-opus-5.6 anthropic/claude-opus-5.6.1 anthropic/claude-opus-6; do
  : > "$WORK/requests.log"
  sleep 3 &
  P56_PARENT=$!
  run env OPENROUTER_TEST_API_KEY="$FAKE" node "$PROXY" --matrix "$REAL_MATRIX" --port-file "$WORK/p56.json" --pin "$pin=Anthropic" --dataset "$DATA" --upstream "http://127.0.0.1:$PORT" --parent-pid "$P56_PARENT"
  kill "$P56_PARENT" 2>/dev/null; wait "$P56_PARENT" 2>/dev/null
  check "the proxy refuses a $pin pin, which rejects the slim request shape" rc_is 2
  check "the $pin refusal names the rejected request fields" grep -q "temperature" "$WORK/err"
  check "the $pin refusal sends nothing" no_requests
done

echo "== VM guest holds a run token, never the key =="
start_stub
rm -f "$WORK/gp.json"
env HOME="$WORK/home" HIMMEL_VERIFY_DIR="$WORK/verify-g" HIMMEL_SLIM_SECRETS_BIN="$WORK/secrets-stub" HIMMEL_SLIM_UPSTREAM="http://127.0.0.1:$PORT" \
  OPENROUTER_TEST_API_KEY="$FAKE" bash "$RUNNER" --billed --family all --host-proxy --port-file "$WORK/gp.json" >"$WORK/hp.out" 2>"$WORK/hp.err" &
HP_PID=$!
BG_PIDS+=("$HP_PID")
i=0; while [ ! -s "$WORK/gp.json" ] && [ "$i" -lt 100 ]; do sleep 0.05; i=$((i + 1)); done
read -r GPORT GTOKEN < <(node -e 'const j=JSON.parse(require("fs").readFileSync(process.argv[1]));console.log(j.port+" "+j.token)' "$WORK/gp.json")
guest() {
  env -i PATH="$PATH" HOME="$WORK/home" HIMMEL_VERIFY_DIR="$WORK/verify-g" "$@" >"$WORK/out" 2>"$WORK/err"
  rc=$?
}
guest HIMMEL_SLIM_PROXY_TOKEN="$GTOKEN" bash "$RUNNER" --billed --family all --proxy "http://127.0.0.1:$GPORT"
check "a key-less guest passes every family through the host proxy" rc_is 0
check "the guest env carried no key" bash -c '! env -i PATH="$PATH" HIMMEL_SLIM_PROXY_TOKEN="$0" env | grep -qi openrouter_' "$GTOKEN"
check "the host proxy added the real key (stub saw no mismatch)" bash -c '! grep -q AUTH-MISMATCH "$0"' "$WORK/requests.log"
check "no key in the guest output or artifact" bash -c '! grep -rqF "$0" "$1" "$2" "$3"' "$FAKE" "$WORK/out" "$WORK/err" "$WORK/verify-g"
guest bash "$RUNNER" --billed --proxy "http://127.0.0.1:$GPORT" --family claude
check "a guest without the run token refused" rc_is 2
guest HIMMEL_SLIM_PROXY_TOKEN=CANARY-OR-RUN-wrong bash "$RUNNER" --billed --proxy "http://127.0.0.1:$GPORT" --family claude
check "a guest with a wrong run token fails every case" rc_is 1
guest HIMMEL_SLIM_PROXY_TOKEN="$GTOKEN" bash "$RUNNER" --billed --proxy http://example.com:80 --family claude
check "a guest proxy URL off loopback refused" rc_is 3
kill "$HP_PID" 2>/dev/null; wait "$HP_PID" 2>/dev/null

echo "== receipt: cost source =="
line_has() { grep -q -- "$1" "$WORK/rc.log"; }
one_call() {
  local label="$1" http="$2" src="$3" usd="$4"; shift 4
  start_stub "$@"; : > "$WORK/rc.log"
  start_proxy --log "$WORK/rc.log" --daily-log "$WORK/pd-rc.jsonl" --daily-max 100
  check "$label: http $http" test "$(post "$body" -H "x-slim-token: $PTOKEN")" = "$http"
  check "$label: usd_source $src" line_has "\"usd\":$usd,\"usd_source\":\"$src\""
  kill -TERM "$PXY_PID"; wait "$PXY_PID" 2>/dev/null
}
one_call proxy-usd-source-upstream 200 upstream '0.0001'
one_call proxy-reported-zero-upstream 200 upstream '0' STUB_COST=0
one_call proxy-usd-source-worst-case 200 worst-case '[0-9.e-]*' STUB_NOCOST=1
one_call proxy-usd-source-error-zero 500 error-zero '0' STUB_NOCOST=1 STUB_STATUS=500
one_call proxy-usd-source-transport 502 transport-worst-case '[0-9.e-]*' STUB_DROP=1

echo "== dispatch check =="
RUN_DIR="$WORK/rundir"; mkdir -p "$RUN_DIR"
cat > "$RUN_DIR/check" <<'STUB'
#!/bin/bash
d="$(cd "$(/usr/bin/dirname "$0")" && pwd)"
echo lease >> "$d/leases"
/usr/bin/env | /usr/bin/cut -d= -f1 > "$d/envnames"
[ "$(/usr/bin/wc -l < "$d/leases")" -le "$(/bin/cat "$d/allow")" ] || { echo deny; exit 0; }
echo allow
/bin/cat >/dev/null
echo released >> "$d/released"
STUB
chmod +x "$RUN_DIR/check"
daily_rows() { grep -vc '"model":"none"' "$WORK/pd-dc.jsonl" 2>/dev/null || true; }
dc_proxy() {
  local allow="$1"; shift
  echo "$allow" > "$RUN_DIR/allow"; rm -f "$RUN_DIR/leases" "$RUN_DIR/released" "$WORK/pd-dc.jsonl"
  start_stub; : > "$WORK/rc.log"
  start_proxy --log "$WORK/rc.log" --daily-log "$WORK/pd-dc.jsonl" "$@"
}
dc_proxy 2 --dispatch-check "$RUN_DIR/check"
check "proxy-dispatch-check-refuses: 403" test "$(post "$body" -H "x-slim-token: $PTOKEN")" = 403
check "proxy-dispatch-check-refuses: not-sent line" line_has '"status":403,"ms":0,"usd":0,"usd_source":"not-sent"'
check "proxy-dispatch-check-refuses: no chat call" no_chat
check "proxy-dispatch-check-refuses: daily spend unchanged" test "$(daily_rows)" = 0
kill -TERM "$PXY_PID"; wait "$PXY_PID" 2>/dev/null
check "proxy-dispatch-check-refuses: request count unchanged" line_has '"event":"exit","requests":0,"spent_usd":0'
dc_proxy 3 --dispatch-check "$RUN_DIR/check"
check "an allowed dispatch check serves the request" test "$(post "$body" -H "x-slim-token: $PTOKEN")" = 200
check "every upstream call took and released a lease" test "$(grep -c . "$RUN_DIR/leases")/$(grep -c . "$RUN_DIR/released")" = 3/3
check "proxy-dispatch-check-env: only PATH and HOME plus the shell's own" bash -c '! grep -qvxE "PATH|HOME|PWD|SHLVL|_" "$0"' "$RUN_DIR/envnames"
kill -TERM "$PXY_PID"; wait "$PXY_PID" 2>/dev/null
dc_proxy 0 --dispatch-check "$RUN_DIR/check"
wait "$PXY_PID" 2>/dev/null; rc=$?
check "proxy-dispatch-check-startup-refused: exit 5" rc_is 5
check "proxy-dispatch-check-startup-refused: never listened" test ! -e "$WORK/pp.json"
check "proxy-dispatch-check-startup-refused: no upstream call" no_requests
dc_proxy 1 --dispatch-check "$RUN_DIR/check"
wait "$PXY_PID" 2>/dev/null; rc=$?
check "proxy-dispatch-check-startup-refused: before GET /key exits 5" rc_is 5
check "proxy-dispatch-check-startup-refused: one GET logged" test "$(cat "$WORK/requests.log")" = "GET /credits"
dc_proxy 9 --dispatch-check "$RUN_DIR/not-there"
wait "$PXY_PID" 2>/dev/null; rc=$?
check "proxy-dispatch-check-spawn-error: exit 5" rc_is 5
check "proxy-dispatch-check-spawn-error: no upstream call" no_requests
dc_proxy 0
check "proxy-without-dispatch-check-unchanged" test "$(post "$body" -H "x-slim-token: $PTOKEN")" = 200
kill -KILL "$PXY_PID"; wait "$PXY_PID" 2>/dev/null
check "proxy-closed-log: a killed proxy writes no exit line" bash -c '! grep -q "\"event\":\"exit\"" "$0"' "$WORK/rc.log"

echo "== runner host-proxy options =="
start_stub
hp() { run env -u HIMMEL_BILLED_OK OPENROUTER_TEST_API_KEY="$FAKE" HIMMEL_VERIFY_DIR="$WORK/verify-hp" timeout 20 bash "$RUNNER" --billed --host-proxy --port-file "$RUN_DIR/port.json" "$@"; }
rm -f "$RUN_DIR/port.json" "$RUN_DIR/receipt.jsonl"
hp --proxy-log "$RUN_DIR/receipt.jsonl" --proxy-ttl 1
check "host-proxy-log-written: proxy ends at its ttl" rc_is 0
check "host-proxy-log-written: receipt holds the exit line" grep -q '"event":"exit"' "$RUN_DIR/receipt.jsonl"
start_stub
hp --proxy-log "$RUN_DIR/receipt.jsonl" --proxy-ttl 1
check "host-proxy-log-reused-refused" rc_is 2
check "host-proxy-log-reused-refused: before any upstream call" no_requests
hp --proxy-log "$RUN_DIR/no-dir/receipt.jsonl" --proxy-ttl 1; check "host-proxy-log-unwritable" rc_is 2
hp --proxy-log "$RUN_DIR/port.json" --proxy-ttl 1; check "host-proxy-log-unwritable: the port file is refused" rc_is 2
hp --proxy-log "$WORK/outside.jsonl" --proxy-ttl 1; check "host-proxy-log-path-denied: outside the run directory" rc_is 2
hp --proxy-log "$WORK/vault/receipt.jsonl" --proxy-ttl 1; check "host-proxy-log-path-denied: inside a vault" rc_is 3
for t in 0 901 abc 1.5; do
  hp --proxy-ttl "$t"; check "host-proxy-ttl-validated: $t refused" rc_is 2
done
billed --proxy-ttl 5; check "host-proxy-ttl-validated: refused outside host mode" rc_is 2
printf '#!/bin/bash\n' > "$WORK/outside-check"; chmod +x "$WORK/outside-check"
hp --proxy-dispatch-check "$WORK/outside-check" --proxy-ttl 1; check "a dispatch check outside the run directory refused" rc_is 2
check "no option refusal reached upstream" no_requests

echo "== boat model case =="
check "model-case is the first shipped case" test "$(head -1 "$DATA")" = "$(cat "$REPO_ROOT/scripts/vm/boat/model-case.jsonl")"
check "model-case passes the proxy validator" node "$PROXY" --check-dataset "$REPO_ROOT/scripts/vm/boat/model-case.jsonl" 1 128

echo "$((CASES - FAILED))/$CASES passed"
[ "$FAILED" -eq 0 ]
