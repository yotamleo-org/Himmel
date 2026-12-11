#!/usr/bin/env bash
# openrouter-slim-runner.sh — run the slim framework dataset through pinned cheap OpenRouter models.
# standalone-cli: operator — nightly, pre-release or on demand; --help prints the usage
# billed-opt-in: --billed|HIMMEL_BILLED_OK
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$HERE/../.." && pwd)"
SECRETS_BIN="${HIMMEL_SLIM_SECRETS_BIN:-$REPO_ROOT/scripts/lib/himmel-secrets}"
MATRIX="${HIMMEL_SLIM_EGRESS_MATRIX:-$REPO_ROOT/scripts/guardrails/egress-matrix.json}"
PROXY_JS="$HERE/openrouter-host-proxy.mjs"
KEY_NAME="OPENROUTER_TEST_API_KEY"

die() { printf 'openrouter-slim-runner: %s\n' "$2" >&2; exit "$1"; }

usage() {
  cat <<'USAGE'
openrouter-slim-runner.sh [--family claude|openai|gemini|all] [--limit N] [--dataset F] [--out F] [--billed] [--dry-run] [--validate-only]
openrouter-slim-runner.sh --host-proxy --port-file F --billed
openrouter-slim-runner.sh --proxy http://127.0.0.1:PORT --billed [--family ...]

Every call that can bill needs --billed or HIMMEL_BILLED_OK=1; --dry-run and --validate-only never bill.

Host run (default): starts the loopback proxy as a child under himmel-secrets, runs the cases
through it, writes the artifact and stops the proxy. The runner process never holds the key.

OPENROUTER_TEST_API_KEY lives ONLY in the host proxy process. It is never passed to a VM,
guest env, file, .env or snapshot. OPENROUTER_API_KEY is never read or used as a fallback.

VM runs: on the host, start `--host-proxy --port-file F` (writes {port, token}), then in the
guest run `--proxy http://127.0.0.1:PORT` with HIMMEL_SLIM_PROXY_TOKEN set, the guest port
reaching the host through `ssh -R PORT:127.0.0.1:PORT`. The guest holds a run token, not a key.

Pinned models, one provider each, fallbacks off: claude anthropic/claude-haiku-5.5 (Anthropic),
openai openai/gpt-4.1-mini (OpenAI), gemini google/gemini-3.1-flash-lite (Google AI Studio).
Override with HIMMEL_SLIM_MODEL_<FAMILY> and HIMMEL_SLIM_PROVIDER_<FAMILY>
(HIMMEL_SLIM_LLM_MODEL still sets the claude model).

Caps, all fail closed: MAX_RUN_USD (0.25), MAX_DAILY_USD (1) against
~/.himmel/verify/openrouter-daily-spend.jsonl, MAX_CASES (8), MAX_TOKENS_PER_CASE (128 hard
ceiling), OPENROUTER_MIN_CREDIT_USD (0.5) against the key balance and per-key limit, and an
explicit openrouter allow row for himmel-code inference in scripts/guardrails/egress-matrix.json.
Artifact: ~/.himmel/verify/<head-sha>/llm-slim.json (override --out).
Exit: 0 all pass, 1 case failed or residue, 2 usage or no key, 3 egress refusal,
4 bad dataset, 5 budget or credit refusal.
USAGE
}

DATASET="$HERE/datasets/slim-llm-cases.jsonl"
FAMILY="claude"
LIMIT=""
OUT=""
PROXY_URL=""
PORT_FILE=""
DRY=0
VALIDATE_ONLY=0
HOST_PROXY=0
BILLED=0
MAX_RUN_USD="${MAX_RUN_USD:-0.25}"
MAX_DAILY_USD="${MAX_DAILY_USD:-1}"
MAX_CASES="${MAX_CASES:-8}"
MAX_TOKENS_PER_CASE="${MAX_TOKENS_PER_CASE:-128}"
MIN_CREDIT="${OPENROUTER_MIN_CREDIT_USD:-0.5}"
VERIFY_DIR="${HIMMEL_VERIFY_DIR:-$HOME/.himmel/verify}"
UPSTREAM="${HIMMEL_SLIM_UPSTREAM:-https://openrouter.ai/api/v1}"

while [ $# -gt 0 ]; do
  case "$1" in
    --dataset) [ $# -ge 2 ] || die 2 "--dataset needs a file"; DATASET="$2"; shift 2 ;;
    --family) [ $# -ge 2 ] || die 2 "--family needs a value"; FAMILY="$2"; shift 2 ;;
    --limit) [ $# -ge 2 ] || die 2 "--limit needs a number"; LIMIT="$2"; shift 2 ;;
    --out) [ $# -ge 2 ] || die 2 "--out needs a file"; OUT="$2"; shift 2 ;;
    --proxy) [ $# -ge 2 ] || die 2 "--proxy needs a URL"; PROXY_URL="$2"; shift 2 ;;
    --port-file) [ $# -ge 2 ] || die 2 "--port-file needs a file"; PORT_FILE="$2"; shift 2 ;;
    --host-proxy) HOST_PROXY=1; shift ;;
    --billed) BILLED=1; shift ;;
    --dry-run) DRY=1; shift ;;
    --validate-only) VALIDATE_ONLY=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die 2 "unknown argument: $1" ;;
  esac
done

num_ok() { case "$1" in ''|.|*[!0-9.]*|*.*.*) return 1 ;; esac; return 0; }
int_ok() { case "$1" in ''|*[!0-9]*) return 1 ;; esac; return 0; }
num_ok "$MAX_RUN_USD" || die 5 "MAX_RUN_USD must be a positive number"
num_ok "$MAX_DAILY_USD" || die 5 "MAX_DAILY_USD must be a positive number"
num_ok "$MIN_CREDIT" || die 5 "OPENROUTER_MIN_CREDIT_USD must be a number"
int_ok "$MAX_CASES" || die 5 "MAX_CASES must be an integer"
int_ok "$MAX_TOKENS_PER_CASE" || die 5 "MAX_TOKENS_PER_CASE must be an integer"
[ "$MAX_TOKENS_PER_CASE" -le 128 ] || die 5 "MAX_TOKENS_PER_CASE $MAX_TOKENS_PER_CASE exceeds the hard ceiling 128"
MAX_CASES=$((10#$MAX_CASES))
[ "$MAX_CASES" -ge 1 ] || die 5 "MAX_CASES must be at least 1"
if [ -n "$LIMIT" ]; then
  int_ok "$LIMIT" && [ "$LIMIT" -ge 1 ] || die 2 "--limit must be a positive integer"
  LIMIT=$((10#$LIMIT))
fi
case "$FAMILY" in claude|openai|gemini|all) ;; *) die 2 "--family must be claude, openai, gemini or all" ;; esac
command -v node >/dev/null 2>&1 || die 3 "node is required to consult the egress matrix; refusing without it"
[ -f "$PROXY_JS" ] || die 2 "missing $PROXY_JS"

# shellcheck disable=SC2034
MODEL_claude="${HIMMEL_SLIM_MODEL_CLAUDE:-${HIMMEL_SLIM_LLM_MODEL:-anthropic/claude-haiku-5.5}}"
# shellcheck disable=SC2034
MODEL_openai="${HIMMEL_SLIM_MODEL_OPENAI:-openai/gpt-4.1-mini}"
# shellcheck disable=SC2034
MODEL_gemini="${HIMMEL_SLIM_MODEL_GEMINI:-google/gemini-3.1-flash-lite}"
# shellcheck disable=SC2034
PROVIDER_claude="${HIMMEL_SLIM_PROVIDER_CLAUDE:-Anthropic}"
# shellcheck disable=SC2034
PROVIDER_openai="${HIMMEL_SLIM_PROVIDER_OPENAI:-OpenAI}"
# shellcheck disable=SC2034
PROVIDER_gemini="${HIMMEL_SLIM_PROVIDER_GEMINI:-Google AI Studio}"

if [ "$FAMILY" = all ]; then FAMILIES="claude openai gemini"; else FAMILIES="$FAMILY"; fi
ALLOW_ARGS=()
FAMILIES_JSON=""
NFAM=0
for f in $FAMILIES; do
  mvar="MODEL_$f"; pvar="PROVIDER_$f"
  m="${!mvar}"; p="${!pvar}"
  case "$m" in
    */*) case "$m" in *[!A-Za-z0-9._:/-]*) die 2 "model slug for $f has unexpected characters" ;; esac ;;
    *) die 2 "model slug for $f must look like vendor/name" ;;
  esac
  case "$p" in *[!A-Za-z0-9\ ._-]*|'') die 2 "provider name for $f has unexpected characters" ;; esac
  ALLOW_ARGS+=(--allow-model "$m")
  FAMILIES_JSON="${FAMILIES_JSON:+$FAMILIES_JSON,}{\"family\":\"$f\",\"model\":\"$m\",\"provider\":\"$p\"}"
  NFAM=$((NFAM + 1))
done

JS=""
read -r -d '' JS <<'JSEOF' || true
"use strict";
const fs = require("fs"), path = require("path");
const [mode, ...A] = process.argv.slice(1);
const redact = (s) => String(s).replace(/sk-or-[A-Za-z0-9_-]{8,}/g, "[redacted]");
const say = (m) => process.stderr.write(redact(m) + "\n");
const die = (code, m) => { say("openrouter-slim-runner: " + m); process.exit(code); };

const KINDS = ["json-output", "tool-use", "hook-refusal", "receipt", "verdict", "diff-summary", "error-recovery"];
const PERSONAL = /\/home\/|\/Users\/|luna|obsidian|salus|sk-|ghp_|AKIA|xox[bp]-|BEGIN [A-Z ]*PRIVATE|[A-Za-z0-9._-]+@[A-Za-z0-9.-]+\.[a-z]{2,}/i;
function loadDataset(file, maxCases, maxTok) {
  let lines;
  try { lines = fs.readFileSync(file, "utf8").split("\n").filter((l) => l.trim() !== ""); }
  catch (e) { die(4, "dataset unreadable: " + file); }
  if (lines.length < 1) die(4, "dataset is empty");
  if (lines.length > maxCases) die(5, "dataset has " + lines.length + " cases, over MAX_CASES=" + maxCases);
  const ids = new Set(), cases = [];
  lines.forEach((l, i) => {
    const at = "case " + (i + 1) + ": ";
    let c;
    try { c = JSON.parse(l); } catch (_) { die(4, at + "not valid JSON"); }
    if (!c || typeof c !== "object" || Array.isArray(c)) die(4, at + "not an object");
    if (typeof c.id !== "string" || !/^[a-z0-9-]+$/.test(c.id)) die(4, at + "id must match [a-z0-9-]+");
    if (ids.has(c.id)) die(4, at + "duplicate id " + c.id);
    ids.add(c.id);
    if (!KINDS.includes(c.kind)) die(4, at + "kind must be one of " + KINDS.join(","));
    if (typeof c.prompt !== "string" || c.prompt.length < 1 || c.prompt.length > 600) die(4, at + "prompt must be 1..600 chars (about 150 tokens)");
    if (PERSONAL.test(l)) die(4, at + "personal-data or secret shape in the case");
    if (!Number.isInteger(c.max_tokens) || c.max_tokens < 1 || c.max_tokens > Math.min(128, maxTok)) die(4, at + "max_tokens must be an integer in 1.." + Math.min(128, maxTok));
    if (c.tools !== undefined && (!Array.isArray(c.tools) || c.tools.length < 1 || c.tools.length > 2)) die(4, at + "tools must be an array of 1..2");
    const e = c.expect;
    if (!e || typeof e !== "object") die(4, at + "expect missing");
    if (e.type === "json_subset") {
      if (!e.value || typeof e.value !== "object" || Array.isArray(e.value)) die(4, at + "json_subset.value must be an object");
    } else if (e.type === "regex") {
      if (typeof e.pattern !== "string") die(4, at + "regex.pattern must be a string");
      if (!["trimmed", "last_line"].includes(e.scope)) die(4, at + "regex.scope must be trimmed or last_line");
      try { new RegExp(e.pattern); } catch (_) { die(4, at + "regex.pattern does not compile"); }
    } else if (e.type === "tool_call") {
      if (!c.tools) die(4, at + "tool_call needs tools");
      if (typeof e.name !== "string" || !Array.isArray(e.args_keys)) die(4, at + "tool_call needs name and args_keys");
    } else die(4, at + "expect.type must be json_subset, regex or tool_call");
    cases.push(c);
  });
  return cases;
}

function extractJson(t) {
  t = String(t).trim().replace(/^```(?:json)?\s*/i, "").replace(/\s*```$/, "");
  try { return JSON.parse(t); } catch (_) {}
  const a = t.indexOf("{"), b = t.lastIndexOf("}");
  if (a >= 0 && b > a) { try { return JSON.parse(t.slice(a, b + 1)); } catch (_) {} }
  return undefined;
}
const subset = (exp, act) => (exp && typeof exp === "object")
  ? !!act && typeof act === "object" && Object.keys(exp).every((k) => subset(exp[k], act[k]))
  : exp === act;
function judge(c, msg) {
  const e = c.expect;
  if (e.type === "tool_call") {
    const call = msg && Array.isArray(msg.tool_calls) ? msg.tool_calls[0] : null;
    if (!call || !call.function) return "no tool call in the reply";
    if (call.function.name !== e.name) return "wrong tool name";
    let args;
    try { args = JSON.parse(call.function.arguments); } catch (_) { return "tool arguments are not JSON"; }
    return e.args_keys.every((k) => args && Object.prototype.hasOwnProperty.call(args, k)) ? null : "tool arguments miss a required key";
  }
  const text = msg && typeof msg.content === "string" ? msg.content : "";
  if (e.type === "json_subset") {
    const j = extractJson(text);
    if (j === undefined) return "reply is not JSON";
    return subset(e.value, j) ? null : "JSON does not match the expected fields";
  }
  const t = text.trim();
  const s = e.scope === "last_line" ? (t.split(/\r?\n/).filter((x) => x.trim() !== "").pop() || "").trim() : t;
  return new RegExp(e.pattern).test(s) ? null : "reply does not match the expected line";
}

const num = (v, d) => (typeof v === "number" && Number.isFinite(v) ? v : d);
const pct = (xs, p) => { if (!xs.length) return 0; const s = [...xs].sort((a, b) => a - b); return s[Math.min(s.length - 1, Math.floor(p * s.length))]; };
async function run() {
  const cfg = JSON.parse(A[0]);
  let cases = loadDataset(cfg.dataset, cfg.maxCases, cfg.maxTok);
  if (cfg.limit) cases = cases.slice(0, cfg.limit);
  const est = (c) => (Math.ceil((c.prompt.length + JSON.stringify(c.tools || []).length) / 3) * cfg.priceIn + c.max_tokens * cfg.priceOut) / 1e6;
  const worst = cfg.families.length * cases.reduce((s, c) => s + est(c), 0);
  if (worst > cfg.maxRunUsd) die(5, "worst-case cost $" + worst.toFixed(4) + " exceeds MAX_RUN_USD=" + cfg.maxRunUsd);
  say("openrouter-slim-runner: " + cfg.families.length + " family(ies) x " + cases.length + " cases, worst-case $" + worst.toFixed(4) + " (cap $" + cfg.maxRunUsd + ")");
  if (cfg.dry) { say("openrouter-slim-runner: dry run, no network"); return 0; }
  const tok = process.env.HIMMEL_SLIM_PROXY_TOKEN || "";
  if (!tok) die(2, "HIMMEL_SLIM_PROXY_TOKEN is not set; nothing sent");

  const started = new Date().toISOString();
  const results = [], fams = [];
  let aborted = false;
  for (const f of cfg.families) {
    const fr = { family: f.family, model: f.model, provider: f.provider, cases_total: 0, cases_passed: 0, cases_failed: 0, prompt_tokens: 0, completion_tokens: 0, cost_usd: 0, latency_ms_p50: 0, latency_ms_max: 0 };
    const lat = [];
    for (const c of cases) {
      const r = { family: f.family, id: c.id, kind: c.kind, pass: false, latency_ms: 0, prompt_tokens: 0, completion_tokens: 0, cost_usd: 0, detail: "" };
      results.push(r); fr.cases_total += 1;
      if (aborted) { r.detail = "skipped: run aborted"; fr.cases_failed += 1; continue; }
      const body = { model: f.model, messages: [{ role: "user", content: c.prompt }], max_tokens: c.max_tokens, temperature: 0, reasoning: { enabled: false }, provider: { order: [f.provider] } };
      if (c.tools) { body.tools = c.tools; body.tool_choice = { type: "function", function: { name: c.tools[0].function.name } }; }
      const t0 = performance.now();
      try {
        const res = await fetch(cfg.url + "/chat/completions", { method: "POST", headers: { "Content-Type": "application/json", "x-slim-token": tok }, body: JSON.stringify(body), signal: AbortSignal.timeout(90000) });
        r.latency_ms = Math.round(performance.now() - t0);
        if (!res.ok) {
          r.detail = "http " + res.status;
          if ([401, 402, 403, 429].includes(res.status)) aborted = true;
        } else {
          const j = await res.json();
          const u = j.usage || {};
          r.prompt_tokens = num(u.prompt_tokens, 0); r.completion_tokens = num(u.completion_tokens, 0);
          r.cost_usd = num(u.cost, (r.prompt_tokens * cfg.priceIn + r.completion_tokens * cfg.priceOut) / 1e6);
          const why = judge(c, j.choices && j.choices[0] ? j.choices[0].message : null);
          r.pass = why === null; r.detail = why === null ? "ok" : why;
        }
      } catch (e) {
        r.latency_ms = Math.round(performance.now() - t0);
        r.detail = "request failed: " + (e && e.name ? e.name : "error");
      }
      lat.push(r.latency_ms);
      fr.prompt_tokens += r.prompt_tokens; fr.completion_tokens += r.completion_tokens; fr.cost_usd += r.cost_usd;
      if (r.pass) fr.cases_passed += 1; else fr.cases_failed += 1;
    }
    fr.cost_usd = Number(fr.cost_usd.toFixed(6)); fr.latency_ms_p50 = pct(lat, 0.5); fr.latency_ms_max = lat.length ? Math.max(...lat) : 0;
    fams.push(fr);
  }
  const sum = (k) => fams.reduce((s, f) => s + f[k], 0);
  const art = {
    schema: 1, tier: "T3-llm", head: cfg.head, base: cfg.base, creds: ["OPENROUTER_TEST_API_KEY"], net: "host",
    started, ended: new Date().toISOString(), cost_usd: Number(sum("cost_usd").toFixed(6)),
    families: fams,
    cases_total: sum("cases_total"), cases_passed: sum("cases_passed"), cases_failed: sum("cases_failed"),
    prompt_tokens: sum("prompt_tokens"), completion_tokens: sum("completion_tokens"),
    caps: { max_run_usd: cfg.maxRunUsd, max_daily_usd: cfg.maxDailyUsd, max_cases: cfg.maxCases, max_tokens_per_case: cfg.maxTok, min_credit_usd: cfg.minCredit },
    not_covered: ["anthropic-subscription-oauth", "five-hour-bank"], cases: results, secret_residue_check: "pass",
  };
  const shape = /sk-or-[A-Za-z0-9_-]{8,}/;
  let proxyLog = "";
  try { proxyLog = cfg.proxyLog ? fs.readFileSync(cfg.proxyLog, "utf8") : ""; } catch (_) {}
  if (shape.test(JSON.stringify(art)) || shape.test(proxyLog)) { say("openrouter-slim-runner: secret residue found; artifact not written"); return 1; }
  fs.mkdirSync(path.dirname(cfg.out), { recursive: true, mode: 0o700 });
  fs.writeFileSync(cfg.out, JSON.stringify(art, null, 2) + "\n", { mode: 0o600 });
  if (shape.test(fs.readFileSync(cfg.out, "utf8"))) { fs.rmSync(cfg.out, { force: true }); say("openrouter-slim-runner: secret residue on disk; artifact removed"); return 1; }
  for (const f of fams) say("openrouter-slim-runner: " + f.family + " " + f.model + " " + f.cases_passed + "/" + f.cases_total + " pass, p50 " + f.latency_ms_p50 + "ms, max " + f.latency_ms_max + "ms, $" + f.cost_usd);
  say("openrouter-slim-runner: total " + art.cases_passed + "/" + art.cases_total + " pass, $" + art.cost_usd + ", artifact " + cfg.out + ", secret_residue_check pass");
  return art.cases_failed === 0 ? 0 : 1;
}

if (mode === "validate") loadDataset(A[0], Number(A[1]), Number(A[2]));
else if (mode === "run") run().then((c) => process.exit(c), (e) => { say("openrouter-slim-runner: " + (e && e.message)); process.exit(1); });
else die(2, "bad mode");
JSEOF

node "$PROXY_JS" --check-egress "$MATRIX" "$DATASET" ${OUT:+"$OUT"} ${PORT_FILE:+"$PORT_FILE"} || exit $?
node -e "$JS" -- validate "$DATASET" "$MAX_CASES" "$MAX_TOKENS_PER_CASE" || exit $?
if [ "$VALIDATE_ONLY" -eq 1 ]; then echo "openrouter-slim-runner: dataset ok" >&2; exit 0; fi

if [ "$DRY" -eq 0 ] && [ "$BILLED" -ne 1 ] && [ "${HIMMEL_BILLED_OK:-}" != 1 ]; then
  die 2 "this run can bill OpenRouter: pass --billed or set HIMMEL_BILLED_OK=1 (--dry-run never bills)"
fi

NCASES="$(grep -c . "$DATASET")"
[ -z "$LIMIT" ] || [ "$LIMIT" -ge "$NCASES" ] || NCASES="$LIMIT"
MAX_REQUESTS=$((NFAM * NCASES))
PRICE_IN="${HIMMEL_SLIM_PRICE_IN_PER_M:-1}"
PRICE_OUT="${HIMMEL_SLIM_PRICE_OUT_PER_M:-5}"
DAILY_LOG="$VERIFY_DIR/openrouter-daily-spend.jsonl"
umask 077

proxy_args() {
  PROXY_ARGS=(--matrix "$MATRIX" --port-file "$1" --max-requests "$MAX_REQUESTS" --max-run-usd "$MAX_RUN_USD"
    --max-tokens "$MAX_TOKENS_PER_CASE" --min-credit "$MIN_CREDIT" --daily-max "$MAX_DAILY_USD" --daily-log "$DAILY_LOG"
    --price-in "$PRICE_IN" --price-out "$PRICE_OUT" --upstream "$UPSTREAM" "${ALLOW_ARGS[@]}")
}

if [ "$HOST_PROXY" -eq 1 ]; then
  [ -n "$PORT_FILE" ] || die 2 "--host-proxy needs --port-file"
  [ "$DRY" -eq 0 ] || die 2 "--host-proxy and --dry-run do not combine"
  MAX_REQUESTS=$((NFAM * MAX_CASES))
  proxy_args "$PORT_FILE"
  exec "$SECRETS_BIN" exec --require --keys "$KEY_NAME" --root "$REPO_ROOT" -- env -u OPENROUTER_API_KEY node "$PROXY_JS" "${PROXY_ARGS[@]}" --parent-pid "$PPID"
fi

node -e 'const fs = require("fs"), path = require("path"); const [f, root] = process.argv.slice(1); process.exit(fs.realpathSync(f).startsWith(fs.realpathSync(root) + path.sep) ? 0 : 1);' -- "$DATASET" "$REPO_ROOT" \
  || [ "$DRY" -eq 1 ] || die 3 "REFUSED - a billed run only sends a dataset from this checkout (the egress cell covers himmel-code)"

HEAD_SHA="$(git -C "$REPO_ROOT" rev-parse HEAD 2>/dev/null || echo nogit)"
BASE_SHA="$(git -C "$REPO_ROOT" merge-base origin/main HEAD 2>/dev/null || echo unknown)"
[ -n "$OUT" ] || OUT="$VERIFY_DIR/$HEAD_SHA/llm-slim.json"

# shellcheck source=../lib/prim.sh
. "$REPO_ROOT/scripts/lib/prim.sh" || die 2 "cannot load scripts/lib/prim.sh"
WORK="$(tmpdir)" || die 2 "cannot create a work dir"
PROXY_PID=""
# shellcheck disable=SC2329
cleanup() {
  if [ -n "$PROXY_PID" ]; then kill "$PROXY_PID" 2>/dev/null; wait "$PROXY_PID" 2>/dev/null; fi
  rm -rf "$WORK"
}
trap cleanup EXIT

run_cases() {
  CFG="$(node -e '
const [dataset, fam, maxRunUsd, maxDailyUsd, maxCases, maxTok, minCredit, out, head, base, url, limit, dry, pin, pout, plog] = process.argv.slice(1);
process.stdout.write(JSON.stringify({ dataset, families: JSON.parse("[" + fam + "]"), maxRunUsd: Number(maxRunUsd), maxDailyUsd: Number(maxDailyUsd), maxCases: Number(maxCases), maxTok: Number(maxTok), minCredit: Number(minCredit), out, head, base, url, limit: limit ? Number(limit) : 0, dry: dry === "1", priceIn: Number(pin), priceOut: Number(pout), proxyLog: plog }));
' -- "$DATASET" "$FAMILIES_JSON" "$MAX_RUN_USD" "$MAX_DAILY_USD" "$MAX_CASES" "$MAX_TOKENS_PER_CASE" "$MIN_CREDIT" "$OUT" "$HEAD_SHA" "$BASE_SHA" "$1" "$LIMIT" "$DRY" "$PRICE_IN" "$PRICE_OUT" "$WORK/proxy.log")"
  node -e "$JS" -- run "$CFG"
}

if [ "$DRY" -eq 1 ]; then
  run_cases "none"
  exit $?
fi

if [ -n "$PROXY_URL" ]; then
  case "$PROXY_URL" in
    http://127.0.0.1:*|http://localhost:*) ;;
    *) die 3 "REFUSED - --proxy must be a loopback URL (reach the host through ssh -R)" ;;
  esac
  run_cases "${PROXY_URL%/}"
  exit $?
fi

proxy_args "$WORK/proxy.json"
"$SECRETS_BIN" exec --require --keys "$KEY_NAME" --root "$REPO_ROOT" -- env -u OPENROUTER_API_KEY \
  node "$PROXY_JS" "${PROXY_ARGS[@]}" --parent-pid "$$" --log "$WORK/proxy.log" 2>"$WORK/proxy.err" &
PROXY_PID=$!
i=0
while [ ! -s "$WORK/proxy.json" ]; do
  if ! kill -0 "$PROXY_PID" 2>/dev/null; then
    wait "$PROXY_PID"; prc=$?
    PROXY_PID=""
    cat "$WORK/proxy.err" >&2
    [ "$prc" -ne 1 ] || prc=2
    exit "$prc"
  fi
  i=$((i + 1))
  [ "$i" -lt 600 ] || die 2 "the host proxy did not start within 30s"
  sleep 0.05
done
eval "$(node -e 'const j = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")); console.log("PROXY_PORT=" + Number(j.port) + "; HIMMEL_SLIM_PROXY_TOKEN=" + String(j.token).replace(/[^A-Za-z0-9-]/g, ""));' "$WORK/proxy.json")"
export HIMMEL_SLIM_PROXY_TOKEN
run_cases "http://127.0.0.1:$PROXY_PORT"
exit $?
