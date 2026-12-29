#!/usr/bin/env bash
# scripts/ci/test-model-nightly-workflow.sh -- the nightly model checks, run against a stand-in server.
# Promise: the model key reaches only main's nightly job, and that job is never green without a run.
# shellcheck disable=SC2016  # the needles are literal workflow text
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck source=scripts/lib/git-clean.sh
. "$ROOT/scripts/lib/git-clean.sh" && git_env_scrub || exit 1
WFDIR="$ROOT/.github/workflows"
WF="$WFDIR/model-nightly.yml"
JOB="$ROOT/scripts/ci/model-nightly.sh"
fails=0
ok()  { echo "ok - $1"; }
bad() { echo "FAIL - $1" >&2; fails=$((fails + 1)); }

# shellcheck source=../lib/prim.sh
. "$ROOT/scripts/lib/prim.sh" || exit 1
WORK="$(tmpdir)" || exit 1
STUB_PID=""
cleanup() {
  [ -z "$STUB_PID" ] || kill "$STUB_PID" 2>/dev/null
  rm -rf "$WORK"
}
trap cleanup EXIT

violations() {
  local s keys
  s="$(sed -e '/^[[:space:]]*#/d' -e 's/[[:space:]][[:space:]]*#.*$//' "$1")"
  block() { awk -v k="$1" '$0 ~ "^" k ":" { f = 1; print; next } f && /^[^[:space:]]/ { f = 0 } f' <<< "$s"; }

  keys="$(block on | sed -n -e 's/^on:[[:space:]]*\(..*\)$/inline:\1/p' -e 's/^  \([^[:space:]-][^:]*\):.*$/\1/p' | sort | tr '\n' ' ')"
  [ "$keys" = "schedule workflow_dispatch " ] || echo "triggers"
  keys="$(block jobs | sed -n 's/^  \([A-Za-z0-9_-]*\):[[:space:]]*$/\1/p' | tr '\n' ' ')"
  [ "$keys" = "models " ] || echo "one-job"
  grep -qx '    environment: model-tests' <<< "$s" || echo "environment"
  grep -q 'continue-on-error' <<< "$s" && echo "continue-on-error"
  grep -qx "    if: github.ref == 'refs/heads/main'" <<< "$s" || echo "main-only"
  [ "$(block permissions | tr -d ' ' | grep . | tr '\n' ' ')" = "permissions: contents:read " ] \
    && [ "$(grep -c 'permissions:' <<< "$s")" -eq 1 ] || echo "permissions"
  grep -qE '^    timeout-minutes: [0-9]+$' <<< "$s" || echo "timeout"
  [ "$(grep -c 'uses:' <<< "$s")" -eq 1 ] && grep -qE 'uses: actions/checkout@[0-9a-f]{40}$' <<< "$s" \
    && grep -qx '          persist-credentials: false' <<< "$s" && ! grep -qE '^[[:space:]]+(ref|repository):' <<< "$s" || echo "checkout"
  [ "$(grep -c 'secrets' <<< "$s")" -eq 1 ] \
    && grep -qxF '          OPENROUTER_TEST_API_KEY: ${{ secrets.OPENROUTER_TEST_API_KEY }}' <<< "$s" || echo "secret"
  [ "$(grep -E '^[[:space:]]+(- )?run:' <<< "$s")" = "        run: bash scripts/ci/model-nightly.sh" ] || echo "run"
}

others() { grep -rliE 'model-tests|OPENROUTER_TEST_API_KEY' "$1" | grep -v '/model-nightly\.yml$'; }

got="$(violations "$WF")"
if [ -z "$got" ]; then ok "the workflow holds every rule"; else bad "workflow breaks: $got"; fi
got="$(others "$WFDIR")"
if [ -z "$got" ]; then ok "no other workflow names the environment or the key"; else bad "also named by: $got"; fi

mutant() {
  sed -e "$2" "$WF" > "$WORK/mutant.yml"
  if grep -qx "$1" <<< "$(violations "$WORK/mutant.yml")"; then ok "caught: $3"; else bad "not caught: $3"; fi
}
for t in pull_request pull_request_target push workflow_run; do
  mutant triggers "s/^  workflow_dispatch:\$/&\\
  $t:/" "a $t trigger"
done
mutant triggers 's/^on:$/on: [schedule, workflow_dispatch, pull_request]/' "an inline trigger list"
mutant environment '/^    environment: model-tests$/d' "the environment dropped"
mutant environment 's/^    environment: model-tests$/    environment: other/' "another environment"
mutant continue-on-error 's/^        run: .*$/&\
        continue-on-error: true/' "a failed step that stays green"
mutant main-only '/^    if: /d' "the main-only condition dropped"
mutant permissions 's/^  contents: read$/  contents: write/' "a write token"
mutant timeout '/timeout-minutes:/d' "the time limit dropped"
mutant checkout 's/@[0-9a-f]\{40\}.*$/@v7/' "an unpinned action"
mutant checkout 's/^          persist-credentials: false$/          ref: ${{ github.head_ref }}/' "a checkout of another ref"
mutant checkout 's|^          persist-credentials: false$|&\
          repository: someone/else|' "a checkout of another repository"
mutant run 's|run: bash scripts/ci/model-nightly.sh|run: bash scripts/ci/model-nightly.sh "$OPENROUTER_TEST_API_KEY"|' "the key as an argument"
mutant one-job 's/^jobs:$/&\
  extra:/' "a second job"

mkdir -p "$WORK/wf" && cp "$WF" "$WORK/wf/"
printf 'jobs:\n  j:\n    environment: Model-Tests\n' > "$WORK/wf/other.yml"
if [ -n "$(others "$WORK/wf")" ]; then ok "caught: a second workflow using the environment"; else bad "not caught: a second workflow using the environment"; fi

if grep -qxF 'model-nightly' "$ROOT/scripts/ci/workflow-red-list.txt" \
    && grep -qE '^    workflows: \[.*\bmodel-nightly\b' "$WFDIR/workflow-red.yml" \
    && grep -qx 'name: model-nightly' "$WF"; then
  ok "a red run is reported by workflow-red"
else
  bad "model-nightly is missing from workflow-red-list.txt or workflow-red.yml"
fi

echo "== trial against a stand-in model server =="
FAKE="sk-or-v1-FAKEFAKEFAKEFAKEFAKE0123456789"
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
  if (req.headers.authorization !== "Bearer " + process.env.STUB_KEY) return send(401, {});
  let body = "";
  req.on("data", (d) => (body += d));
  req.on("end", () => {
    fs.appendFileSync(logFile, req.url + "\n");
    if (req.url === "/credits") return send(200, { data: { total_credits: Number(process.env.STUB_CREDIT || 50), total_usage: 0 } });
    if (req.url === "/key") return send(200, { data: { limit_remaining: 40 } });
    const b = JSON.parse(body);
    const hit = answers.find(([k]) => b.messages[0].content.includes(k));
    let msg = { role: "assistant", content: process.env.STUB_BAD ? "nope" : hit ? hit[1] : "?" };
    if (b.tools && !process.env.STUB_BAD) msg = { role: "assistant", content: null, tool_calls: [{ id: "c1", type: "function", function: { name: b.tools[0].function.name, arguments: '{"path":"notes.txt"}' } }] };
    send(200, { choices: [{ message: msg }], usage: { prompt_tokens: 40, completion_tokens: 12, cost: 0.0001 } });
  });
}).listen(0, "127.0.0.1", function () { fs.writeFileSync(portFile, String(this.address().port)); });
JS

trial() {
  local key="$1" i=0
  shift
  [ -z "$STUB_PID" ] || { kill "$STUB_PID" 2>/dev/null; wait "$STUB_PID" 2>/dev/null; }
  rm -rf "${WORK:?}/port" "${WORK:?}/home"
  mkdir -p "$WORK/home"
  : > "$WORK/requests.log"
  env -u STUB_BAD -u STUB_CREDIT STUB_KEY="$FAKE" "$@" node "$WORK/stub.js" "$WORK/port" "$WORK/requests.log" &
  STUB_PID=$!
  while [ ! -s "$WORK/port" ] && [ "$i" -lt 200 ]; do sleep 0.05; i=$((i + 1)); done
  [ -s "$WORK/port" ] || { bad "the stand-in server did not start"; exit 1; }
  env -u HIMMEL_BILLED_OK -u OPENROUTER_MIN_CREDIT_USD HOME="$WORK/home" HIMMEL_VERIFY_DIR="$WORK/home/verify" \
    HIMMEL_SLIM_UPSTREAM="http://127.0.0.1:$(cat "$WORK/port")" OPENROUTER_TEST_API_KEY="$key" \
    bash "$JOB" > "$WORK/out" 2>&1
  rc=$?
}
row() { if eval "$2"; then ok "$1"; else bad "$1 (rc $rc)"; cat "$WORK/out" >&2; fi; }
no_amounts() { ! grep -qE '\$-?[0-9]|(MAX_[A-Z_]+|MIN_CREDIT_USD)=[0-9]' "$WORK/out"; }

trial "$FAKE"
row "24 checks pass" '[ "$rc" -eq 0 ] && grep -q "total 24/24 pass" "$WORK/out" && [ "$(grep -c /chat/completions "$WORK/requests.log")" -eq 24 ]'
row "the key is not printed" '! grep -qF "$FAKE" "$WORK/out"'
row "no amount is printed" no_amounts

trial ""
row "no key: red, says so, nothing called" '[ "$rc" -eq 1 ] && grep -q "no key set" "$WORK/out" && [ ! -s "$WORK/requests.log" ]'

trial "$FAKE" STUB_BAD=1
row "wrong replies: red, each failed case named" '[ "$rc" -eq 1 ] && [ "$(grep -c "^failed: " "$WORK/out")" -eq 24 ]'
row "no amount is printed on a red run" no_amounts

trial "$FAKE" STUB_CREDIT=0.1234
row "a refused run is red and prints no amount" '[ "$rc" -ne 0 ] && grep -qx /credits "$WORK/requests.log" && no_amounts && ! grep -q 0.1234 "$WORK/out"'

mkdir -p "$WORK/tree/scripts/ci" "$WORK/tree/scripts/lib" "$WORK/tree/scripts/verify"
cp "$JOB" "$WORK/tree/scripts/ci/" && cp "$ROOT/scripts/lib/prim.sh" "$WORK/tree/scripts/lib/"
printf '%s\n' 'echo '\''{"cases":[{"family":"f","id":"c","pass":false,"detail":"cost $1,234.56\n::warning::x ##[add-mask]y"}]}'\'' > "$5"; exit 1' > "$WORK/tree/scripts/verify/openrouter-slim-runner.sh"
OPENROUTER_TEST_API_KEY="$FAKE" bash "$WORK/tree/scripts/ci/model-nightly.sh" > "$WORK/out" 2>&1
rc=$?
row "no amount is printed from a failed case's detail" '[ "$rc" -eq 1 ] && grep -q "^failed: f c: " "$WORK/out" && no_amounts && ! grep -q ",234" "$WORK/out"'
row "a failed case's detail starts no line of its own" '! grep -q "^::" "$WORK/out"'
row "a failed case's detail carries no bracket command" 'grep -q "add-mask" "$WORK/out" && ! grep -qF "##[" "$WORK/out"'

echo
if [ "$fails" -ne 0 ]; then echo "$fails check(s) failed." >&2; exit 1; fi
echo "all passed."
