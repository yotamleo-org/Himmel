#!/usr/bin/env bash
# billed-opt-in: arming
# semantic-update.sh — incremental semantic layer for one corpus.
# Exit: 0 ok or nothing to do, 1 usage or no graph, 2 refused or failed, 3 usage budget or cap, 4 promote lock held, 5 some chunks failed.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$HERE/../.." && pwd)"

NAME="" CORPUS_ROOT="" CORPUS_CLASS="" BACKEND="claude-api" MAX_FILES=150 SEED=0 DRY=0 RUN_CAP="${GRAPHIFY_API_RUN_BUDGET_USD:-15.00}"
ACCOUNT_ORDER="" ORDER_GIVEN=0 RESULT_FILE="" RESULT_WORD=stopped REJECTED="" WORK=""
_prev=""
for _a in "$@"; do [ "$_prev" != --result-file ] || RESULT_FILE="$_a"; _prev="$_a"; done
on_exit() {
  if [ -n "$WORK" ]; then cleanup; fi
  if [ -n "$RESULT_FILE" ]; then
    { printf '%s\n' "$RESULT_WORD"; if [ -n "$REJECTED" ]; then printf 'rejected %s\n' "$REJECTED"; fi; } > "$RESULT_FILE" || true
  fi
}
trap on_exit EXIT
usage() {
  cat >&2 <<'EOF'
Usage:
  semantic-update.sh --name N --corpus-root R --corpus-class C
      [--backend claude-api|claude-cli|ollama] [--max-files 150] [--max-run-usd 15.00] [--seed-manifest] [--dry-run]
      [--account-order C,A] [--result-file F]

Re-extract only the markdown files whose content changed since the last semantic
pass and merge the result into the live graph.json. claude-api submits a batch and
a later run merges its answers.

  --backend ollama     the local model (OLLAMA_MODEL, default qwen3.6:27b), one call
                       at a time; a non-loopback endpoint and a cloud model are
                       refused
  --max-files N        changed files per run; the rest wait for the next run
  --max-run-usd USD    spend cap of a claude-api run (default
                       $GRAPHIFY_API_RUN_BUDGET_USD, else 15.00)
  --seed-manifest      stamp the current files as the baseline without extracting:
                       run it once on a corpus whose graph already has a semantic
                       pass, or the first run treats every file as changed
  --dry-run            print the plan and stop before the copy and any model call
  --account-order C,A  claude-api batch only: try these accounts in this order
  --result-file F      write one result word to F on every exit; with it a
                       claude-cli run needs a PROCEED from the usage check and
                       refuses while a batch waits

A claude-api run reads these variables. HIMMEL_API_LANE=on and HIMMEL_API_ACCOUNT
are required; GRAPHIFY_API_BATCH=0 makes synchronous calls; GRAPHIFY_API_EFFORT (default high);
GRAPHIFY_API_CALL_BUDGET_USD (default 1.00).

Exit:
  0  ok or nothing to do; also a batch that was submitted or is still pending
  1  usage error, or no graph.json yet
  2  refused before a model call, or the batch, graphify or the merge failed
  3  usage budget reached, over the spend cap, or a claude-cli run with
     --result-file while a batch waits
  4  another graph refresh holds the promote lock
  5  some chunks failed: the good ones merged; fix the cause before a rerun
graph-cadence.sh --semantic takes 3 and 4 as a skip: its next run tries again.
EOF
  exit 1
}
while [ $# -gt 0 ]; do
  case "$1" in
    --account-order) ACCOUNT_ORDER="${2:-}"; ORDER_GIVEN=1; shift 2 ;;
    --result-file) RESULT_FILE="${2:-}"; shift 2 ;;
    --name) NAME="${2:-}"; shift 2 ;;
    --corpus-root) CORPUS_ROOT="${2:-}"; shift 2 ;;
    --corpus-class) CORPUS_CLASS="${2:-}"; shift 2 ;;
    --backend) BACKEND="${2:-}"; shift 2 ;;
    --max-files) MAX_FILES="${2:-}"; shift 2 ;;
    --max-run-usd) RUN_CAP="${2:-}"; shift 2 ;;
    --seed-manifest) SEED=1; shift ;;
    --dry-run) DRY=1; shift ;;
    -h|--help) usage ;;
    *) echo "semantic-update: unknown argument '$1'" >&2; usage ;;
  esac
done
if [ -z "$NAME" ] || [ -z "$CORPUS_ROOT" ] || [ -z "$CORPUS_CLASS" ]; then usage; fi
if [ "$ORDER_GIVEN" -eq 1 ]; then
  _upper=ABCDEFGHIJKLMNOPQRSTUVWXYZ
  case "$ACCOUNT_ORDER" in
    ''|,*|*,|*,,*|*[!$_upper,]*|*[$_upper][$_upper]*)
      echo "semantic-update: --account-order takes one capital letter per entry, comma-separated (got '$ACCOUNT_ORDER')" >&2; exit 1 ;;
  esac
  [ "$BACKEND" = claude-api ] || { echo "semantic-update: --account-order needs --backend claude-api (got '$BACKEND')" >&2; exit 1; }
  [ "${GRAPHIFY_API_BATCH:-1}" != 0 ] \
    || { echo "semantic-update: refusing --account-order with GRAPHIFY_API_BATCH=0: the order runs on the batch path only, so the lane's subscription fallback never runs" >&2; exit 1; }
  export HIMMEL_API_ACCOUNT="${ACCOUNT_ORDER%%,*}"
fi
case "$NAME" in *[!A-Za-z0-9._-]*) echo "semantic-update: --name must match [A-Za-z0-9._-]+" >&2; exit 1 ;; esac
case "$MAX_FILES" in ''|*[!0-9]*) MAX_FILES=0 ;; *) MAX_FILES=$((10#$MAX_FILES)) ;; esac
[ "$MAX_FILES" -gt 0 ] || { echo "semantic-update: --max-files must be a positive integer" >&2; exit 1; }
[ -d "$CORPUS_ROOT" ] || { echo "semantic-update: --corpus-root '$CORPUS_ROOT' is not a directory" >&2; exit 1; }
CORPUS_ROOT="$(cd "$CORPUS_ROOT" && pwd -P)"
_out_name="${GRAPHIFY_OUT:-graphify-out}"
case "$_out_name" in
  /*) OUT_DIR="$_out_name" ;;
  *)
    case "$_out_name" in
      [!A-Za-z0-9]*|*[!A-Za-z0-9._-]*)
        echo "semantic-update: a relative GRAPHIFY_OUT must be a single directory name (got '$_out_name')" >&2; exit 1 ;;
    esac
    OUT_DIR="$CORPUS_ROOT/$_out_name" ;;
esac
if [ "$OUT_DIR" != "$CORPUS_ROOT/graphify-out" ] && [ -L "$OUT_DIR" ]; then
  echo "semantic-update: GRAPHIFY_OUT is overridden to '$_out_name' and $OUT_DIR is a SYMLINK, which would place the graph write outside the directory named. Point it at a real directory" >&2
  RESULT_WORD=corpus-failed; exit 3
fi
API_CALL_BUDGET="${GRAPHIFY_API_CALL_BUDGET_USD:-1.00}"
BATCH_MAX_TOKENS=32000
API_EFFORT="${GRAPHIFY_API_EFFORT:-high}"
if [ "$BACKEND" = "claude-api" ] && [ "$SEED" -eq 0 ] && [ "$DRY" -eq 0 ] && [ "$(node "$REPO_ROOT/scripts/himmelctl/lib/graph-choices.js" role 2>/dev/null)" = unreadable ]; then
  echo "semantic-update: refusing claude-api: the station's graph config reads unreadable, so no paid call is made (node scripts/himmelctl/lib/graph-choices.js check names the repair) -- nothing copied" >&2; exit 2
fi
BATCH_MODE=0 RESUME=0 PENDING="$OUT_DIR/semantic-batch"
if [ "$BACKEND" = "claude-api" ] && [ "${GRAPHIFY_API_BATCH:-1}" != 0 ]; then BATCH_MODE=1; fi
if [ "$BATCH_MODE" -eq 1 ] && [ -f "$PENDING/batch.json" ]; then RESUME=1; fi
if [ "$BACKEND" = "claude-api" ] && [ "$BATCH_MODE" -eq 0 ] && [ -f "$PENDING/batch.json" ]; then
  echo "semantic-update: refusing a synchronous claude-api run: a batch is pending in $PENDING; finish it (run without GRAPHIFY_API_BATCH=0) or remove that directory -- nothing extracted" >&2; exit 2
fi
if [ "$BACKEND" = "claude-api" ]; then
  case "$API_CALL_BUDGET" in ''|*[!0-9.]*|.|*.*.*) echo "semantic-update: GRAPHIFY_API_CALL_BUDGET_USD must be a positive decimal" >&2; exit 1 ;; esac
  case "$API_CALL_BUDGET" in *[1-9]*) ;; *) echo "semantic-update: GRAPHIFY_API_CALL_BUDGET_USD must be a positive decimal" >&2; exit 1 ;; esac
  case "$RUN_CAP" in ''|*[!0-9.]*|.|*.*.*) echo "semantic-update: --max-run-usd must be a positive decimal" >&2; exit 1 ;; esac
  case "$RUN_CAP" in *[1-9]*) ;; *) echo "semantic-update: --max-run-usd must be a positive decimal" >&2; exit 1 ;; esac
  case "$API_EFFORT" in low|medium|high|xhigh|max) ;; *) echo "semantic-update: GRAPHIFY_API_EFFORT must be one of low, medium, high, xhigh, max (got '$API_EFFORT')" >&2; exit 1 ;; esac
fi
CHUNK_TOKENS=""
if [ "$BACKEND" = "claude-api" ]; then
  CHUNK_TOKENS="$(awk -v b="$API_CALL_BUDGET" 'BEGIN { t = int(b * 30000); if (t > 60000) t = 60000; print t }')"
  if [ "$BATCH_MODE" -eq 1 ] && [ "$CHUNK_TOKENS" -gt 15000 ]; then CHUNK_TOKENS=15000; fi
  if [ "$CHUNK_TOKENS" -lt 1000 ]; then
    echo "semantic-update: GRAPHIFY_API_CALL_BUDGET_USD=$API_CALL_BUDGET is too small for any chunk (needs at least 0.04)" >&2
    exit 1
  fi
fi
CLI_CHUNK_TOKENS=""
T3_PROJECT=""
if [ "$BACKEND" = "claude-cli" ]; then
  case "${GRAPHIFY_CLAUDE_CLI_TRANSPORT:-direct}" in
    direct) ;;
    t3)
      common="$(git -C "$REPO_ROOT" rev-parse --path-format=absolute --git-common-dir)" || exit 2
      if [ "$CORPUS_CLASS" != himmel-code ] || [ "$common" != "$(git -C "$CORPUS_ROOT" rev-parse --path-format=absolute --git-common-dir)" ]; then
        echo "semantic-update: T3 threads are for the Himmel code graph only" >&2; exit 2
      fi
      IFS= read -r -d '' primary < <(git -C "$REPO_ROOT" worktree list --porcelain -z) || exit 2
      T3_PROJECT="${primary#worktree }"
      if [ -z "$T3_PROJECT" ] || [ "$(git -C "$T3_PROJECT" rev-parse --show-toplevel)" != "$T3_PROJECT" ]; then
        echo "semantic-update: cannot identify the primary T3 checkout" >&2; exit 2
      fi
      ;;
    *) echo "semantic-update: GRAPHIFY_CLAUDE_CLI_TRANSPORT must be direct or t3" >&2; exit 2 ;;
  esac
  CLI_CHUNK_TOKENS="${GRAPHIFY_TOKEN_BUDGET-8000}"
  case "$CLI_CHUNK_TOKENS" in
    *[!0-9]*|0*) echo "semantic-update: GRAPHIFY_TOKEN_BUDGET must be a positive integer (got '$CLI_CHUNK_TOKENS')" >&2; exit 1 ;;
  esac
fi
MERGE=(python3 "$HERE/semantic-merge.py")

ollama_endpoint_is_loopback() {
  local v re
  if [ "${OLLAMA_BASE_URL+set}" = set ]; then
    v="$(printf '%s' "$OLLAMA_BASE_URL" | tr '[:upper:]' '[:lower:]')"
    re='^https?://(localhost|127\.0\.0\.1|\[::1\])(:[0-9]{1,5})?(/[a-z0-9._/-]*)?$'
  elif [ -n "${OLLAMA_HOST:-}" ]; then
    v="$(printf '%s' "$OLLAMA_HOST" | tr '[:upper:]' '[:lower:]')"
    re='^((https?://)?(localhost|127\.0\.0\.1|\[::1\])(:[0-9]{1,5})?|:?[0-9]{1,5})/?$'
  else
    return 0
  fi
  [[ "$v" =~ $re ]]
}
if [ "$BACKEND" = "ollama" ]; then
  export OLLAMA_MODEL="${OLLAMA_MODEL:-qwen3.6:27b}"
  ollama_endpoint_is_loopback \
    || { echo "semantic-update: refusing ollama: the endpoint (OLLAMA_BASE_URL, else OLLAMA_HOST) is not loopback or does not parse -- nothing copied" >&2; exit 2; }
  _model="$(printf '%s' "$OLLAMA_MODEL" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')"
  case "${_model%:latest}" in
    *-cloud|*:cloud) echo "semantic-update: refusing ollama: OLLAMA_MODEL '$OLLAMA_MODEL' is an Ollama cloud model -- nothing copied" >&2; exit 2 ;;
  esac
  : "${OLLAMA_API_KEY:=ollama}"; export OLLAMA_API_KEY
  : "${GRAPHIFY_OLLAMA_NUM_CTX:=16384}"; export GRAPHIFY_OLLAMA_NUM_CTX
  : "${GRAPHIFY_API_TIMEOUT:=1800}"; export GRAPHIFY_API_TIMEOUT
fi

unset CLAUDE_CODE_USE_BEDROCK CLAUDE_CODE_USE_VERTEX CLAUDE_CODE_USE_FOUNDRY
unset CLAUDE_CODE_USE_GATEWAY CLAUDE_CODE_USE_MANTLE CLAUDE_CODE_USE_ANTHROPIC_AWS
if [ "$SEED" -eq 0 ]; then
  bash "$REPO_ROOT/scripts/guardrails/graphify-fence.sh" --eval "$CORPUS_CLASS" "$BACKEND" "$CORPUS_ROOT" semantic-update \
    || { echo "semantic-update: egress fence refused corpus '$NAME' -- nothing copied" >&2; RESULT_WORD=fence-denied; exit 2; }
fi

[ -f "$OUT_DIR/graph.json" ] || { echo "semantic-update: no $OUT_DIR/graph.json -- run the AST pass (ast-update.sh) first" >&2; RESULT_WORD=corpus-failed; exit 1; }
if [ -n "$RESULT_FILE" ] && { [ "$BACKEND" = claude-cli ] || [ "$BACKEND" = claude ]; } && [ -f "$PENDING/batch.json" ]; then
  echo "semantic-update: refusing claude-cli: a batch is pending in $PENDING; a claude-api run polls it, or remove that directory -- nothing touched" >&2
  RESULT_WORD=batch-pending; exit 3
fi

# prim-ok: the corpus-named workdir identifies the isolated Claude shim and cleanup evidence; tmpdir cannot retain this prefix.
WORK="$(mktemp -d "${TMPDIR:-/tmp}/graphify-semantic-$NAME-XXXXXX")"
PROMOTE_LOCK="$OUT_DIR/.promote.lock" PROMOTE_LOCK_HELD=0 PROMOTE_LOCK_TOKEN="$$-$RANDOM"
cleanup() {
  if [ "$PROMOTE_LOCK_HELD" -eq 1 ] && [ "$(cat "$PROMOTE_LOCK/owner" 2>/dev/null)" = "$PROMOTE_LOCK_TOKEN" ]; then
    rm -rf "$PROMOTE_LOCK"
  fi
  rm -rf "$WORK"
}

acquire_promote_lock() {
  local waited=0
  # prim-ok: interoperate with ast-update's owner-token directory and preserve bounded-wait exit 4; with_lock uses a different protocol.
  until mkdir "$PROMOTE_LOCK" 2>/dev/null; do
    if [ "$waited" -ge "${GRAPHIFY_SEMANTIC_LOCK_WAIT:-120}" ]; then
      echo "semantic-update: SKIPPED -- promote lock $PROMOTE_LOCK held by another graph refresh" >&2
      RESULT_WORD=locked; exit 4
    fi
    sleep 1; waited=$((waited + 1))
  done
  PROMOTE_LOCK_HELD=1
  printf '%s\n' "$PROMOTE_LOCK_TOKEN" > "$PROMOTE_LOCK/owner"
  date -u +%s > "$PROMOTE_LOCK/acquired"
}

pre_ast_leftover() {
  [ -e "$OUT_DIR/.graph.pre-ast.json" ] || return 1
  local env_part=""
  if [ -n "${GRAPHIFY_OUT:-}" ]; then env_part="GRAPHIFY_OUT='$GRAPHIFY_OUT' "; fi
  echo "semantic-update: REFUSING to merge: $OUT_DIR/.graph.pre-ast.json is left by a code-graph rebuild that did not finish, so graph.json may lack facts -- graph.json untouched. Recover: ${env_part}bash '$HERE/ast-update.sh' '$CORPUS_ROOT' (the next AST run restores it), then rerun" >&2
  return 0
}

if [ "$SEED" -eq 1 ]; then
  [ "$DRY" -eq 0 ] || { echo "semantic-update: --dry-run, not stamping the manifest"; RESULT_WORD=no-op; exit 0; }
  acquire_promote_lock
  "${MERGE[@]}" seed --root "$CORPUS_ROOT" --out "$OUT_DIR"
  RESULT_WORD=no-op; exit 0
fi

PLAN="$WORK/plan.json"
plan_or_noop() {
  if [ "$RESUME" -eq 1 ]; then cp "$PENDING/plan.json" "$PLAN"
  else "${MERGE[@]}" plan --root "$CORPUS_ROOT" --out "$OUT_DIR" --max-files "$MAX_FILES" --plan "$PLAN" --backend "$BACKEND" || { RESULT_WORD=corpus-failed; exit 2; }; fi
  read -r N_BATCH N_DELETED < <(python3 -c 'import json,sys;p=json.load(open(sys.argv[1]));print(len(p["batch"]),len(p["deleted"]))' "$PLAN")
  if [ "$N_BATCH" -eq 0 ] && [ "$N_DELETED" -eq 0 ]; then
    echo "semantic-update: corpus '$NAME' unchanged since the last semantic pass -- no-op"
    RESULT_WORD=no-op; exit 0
  fi
}
plan_or_noop
if [ "$BACKEND" = "claude-api" ] && [ "$RESUME" -eq 0 ]; then
  PROMPT_OVERHEAD_TOKENS=2000 BYTES_PER_TOKEN=4 FIT_USD=""
  if [ "$BATCH_MODE" -eq 1 ]; then
    FIT_USD="$(node "$HERE/semantic-batch.mjs" bound --bytes "$(( (CHUNK_TOKENS + PROMPT_OVERHEAD_TOKENS) * BYTES_PER_TOKEN ))" --model "${GRAPHIFY_CLAUDE_CLI_MODEL-sonnet}" --max-tokens "$BATCH_MAX_TOKENS")" \
      || { echo "semantic-update: the batch client cannot bound a chunk request; nothing submitted" >&2; exit 2; }
  fi
  while :; do
  FIT_OUT="$(python3 - "$PLAN" "$CORPUS_ROOT" "${GRAPHIFY_CLAUDE_CLI_MODEL-sonnet}" "$API_CALL_BUDGET" "$CHUNK_TOKENS" "$RUN_CAP" "$FIT_USD" <<'PY'
import json, os, sys
plan, root, model, budget, chunk, cap, fit_usd = sys.argv[1:8]
files = json.load(open(plan))["batch"]
size = sum(os.path.getsize(os.path.join(root, f)) for f in files)
tin = size // 4 + 2000 * len(files)
tout = tin // 4
usd = (tin * 3 + tout * 15) / 1e6
log = lambda m: print(m, file=sys.stderr)
log("semantic-update: estimate: files=%d bytes=%d ~tokens_in=%d ~tokens_out=%d ~usd=%.2f model=%s per-call-budget-usd=%s"
    % (len(files), size, tin, tout, usd, model, budget))
ct = int(chunk)
chunk_usd = (ct * 3 + ct // 4 * 15) / 1e6
chunks = -(-tin // ct)
log("semantic-update: chunk: call-cap=%s chunk-tokens=%d chunk-cost-est=~%.2f chunks~%d run-cap-usd=%s"
    % (budget, ct, chunk_usd, chunks, cap))
# the run cap sizes the batch: keep the share of files whose chunks fit it; the rest stay unstamped for the next run
fit_chunks = int(float(cap) / (float(fit_usd) if fit_usd else chunk_usd))
print(len(files) if chunks <= fit_chunks else max(1, len(files) * fit_chunks // chunks), int(chunks > fit_chunks))
PY
)"
  FIT_FILES="${FIT_OUT%% *}" OVER_CAP="${FIT_OUT##* }"
  [ "$FIT_FILES" -lt "$N_BATCH" ] || break
  echo "semantic-update: sized: batch of $N_BATCH files cut to $FIT_FILES to fit the run cap of $RUN_CAP USD; the rest stay unstamped for the next run" >&2
  MAX_FILES="$FIT_FILES"
  plan_or_noop
  done
  if [ "$ORDER_GIVEN" -eq 1 ] && [ "$OVER_CAP" = 1 ]; then
    _first="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["batch"][0])' "$PLAN")"
    echo "semantic-update: over-cap: the estimate for $_first alone is over the run cap of $RUN_CAP USD; list it in .graphify-corpus-ignore or raise --max-run-usd -- nothing submitted" >&2
    RESULT_WORD=over-cap; exit 3
  fi
fi
[ "$DRY" -eq 0 ] || { echo "semantic-update: --dry-run, stopping before the bank and the copy"; RESULT_WORD=no-op; exit 0; }
if [ "$BACKEND" = "claude-api" ]; then
  # shellcheck source=../lib/llm-backend.sh
  . "$REPO_ROOT/scripts/lib/llm-backend.sh" \
    || { echo "semantic-update: refusing claude-api: scripts/lib/llm-backend.sh is missing -- nothing copied" >&2; exit 2; }
  { [ "${HIMMEL_API_LANE:-}" = "on" ] && [ -n "${HIMMEL_API_ACCOUNT:-}" ]; } \
    || { echo "semantic-update: refusing claude-api: the API lane is off (HIMMEL_API_LANE=on and HIMMEL_API_ACCOUNT=$LLM_API_ACCOUNTS_TEXT or auto are required) -- nothing copied, no claude-cli fallback; no API semantic call is made; the claude-cli backend (the subscription) is the other choice" >&2; exit 2; }
  [ -z "${ANTHROPIC_API_KEY:-}" ] \
    || { echo "semantic-update: refusing claude-api: a caller ANTHROPIC_API_KEY is set; the lane reads its own per-account key file -- nothing copied" >&2; exit 2; }
  [ "$BATCH_MODE" -eq 1 ] || [ -f "$REPO_ROOT/scripts/api-lane/claude-api.sh" ] \
    || { echo "semantic-update: refusing claude-api: scripts/api-lane/claude-api.sh is missing -- nothing copied" >&2; exit 2; }
  if [ "$HIMMEL_API_ACCOUNT" = auto ]; then
    AUTO_REPO_DIR="$(git -C "$CORPUS_ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || AUTO_REPO_DIR=""
    OWN_REPO_DIR="$(git -C "$REPO_ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || OWN_REPO_DIR=""
    { [ -n "$OWN_REPO_DIR" ] && [ "$AUTO_REPO_DIR" = "$OWN_REPO_DIR" ]; } \
      || { echo "semantic-update: refusing claude-api: auto routing is for the himmel graph pass only (corpus repo ${AUTO_REPO_DIR:-none}); name HIMMEL_API_ACCOUNT=$LLM_API_ACCOUNTS_TEXT -- nothing copied" >&2; exit 2; }
    export HIMMEL_API_AUTO_REPO_DIR="$AUTO_REPO_DIR"
  fi
fi
acquire_promote_lock
RESUME=0
if [ "$BATCH_MODE" -eq 1 ] && [ -f "$PENDING/batch.json" ]; then RESUME=1; fi
plan_or_noop
if pre_ast_leftover; then RESULT_WORD=corpus-failed; exit 2; fi

TOKENS_IN=0 TOKENS_OUT=0 FAILED_CHUNKS="" START="$(date +%s)"
spent_usd() { if [ -f "$WORK/spend.log" ]; then awk '{ s += $1 } END { printf "%.6f", s + 0 }' "$WORK/spend.log"; else echo 0; fi; }
SCRATCH="$WORK/corpus"
[ "$BATCH_MODE" -eq 0 ] || SCRATCH="$PENDING/corpus"
BATCH_CLIENT="$HERE/semantic-batch.mjs"
batch_field() { python3 -c 'import json,sys; v = json.load(open(sys.argv[1])).get(sys.argv[2]); print("" if v is None else v)' "$PENDING/batch.json" "$1"; }
batch_line() { echo "semantic-update: BATCH id=$(batch_field batch_id) state=$1 requests=$(batch_field request_count) cost_usd=${2:--}"; }
configured_accounts() {
  node "$REPO_ROOT/scripts/lib/api-credit-state.mjs" accounts 2>/dev/null | tr '{' '\n' \
    | sed -n "s/^\"account\":\"\\(${LLM_API_ACCOUNT_CLASS}\\)\",\"configured\":true.*/\\1/p" | paste -sd, - || true
}
auto_accounts() {
  local r rc=0
  r="$(node "$REPO_ROOT/scripts/lib/api-roles.mjs" walk graphify)" || rc=$?
  if [ "$rc" -eq 3 ]; then
    echo "semantic-update: refusing the batch: graph role map broken (${r#refuse }); fix or remove roles.json" >&2; return 3
  fi
  llm_backend_api_account_list_ok "$r" || { echo "semantic-update: refusing the batch: the graph walk gave no account list (rc $rc)" >&2; return 3; }
  printf '%s' "$r"
}
shim_account_count() {
  local a n=0 conf walk
  walk="$(auto_accounts)" || return 3
  conf="$(configured_accounts)"
  for a in $(printf '%s' "$walk" | tr ',' ' '); do
    if [ -z "$conf" ]; then n=$((n + 1)); else case ",$conf," in *",$a,"*) n=$((n + 1)) ;; esac; fi
  done
  echo $(( n > 0 ? n : 1 ))
}
order_accounts() {
  local roster a out=""
  roster="$(node "$REPO_ROOT/scripts/lib/api-credit-state.mjs" accounts 2>/dev/null)" || roster=""
  for a in $(printf '%s' "$ACCOUNT_ORDER" | tr ',' ' '); do
    case "$roster" in
      '['*) case "$roster" in
              *"\"account\":\"$a\",\"configured\":true"*) ;;
              *) echo "semantic-update: account $a in the order has no configured roster row; skipped" >&2; continue ;;
            esac ;;
    esac
    out="${out:+$out,}$a"
  done
  printf '%s' "$out"
}
key_rejected() {
  HIMMEL_API_ACCOUNT="$1" node "$REPO_ROOT/scripts/lib/api-credit-state.mjs" key-rejected >/dev/null 2>&1 || true
  bash "$REPO_ROOT/scripts/luna/cadence-alert.sh" fail "graph-key-$1" "account $1 API key rejected" "stderr of semantic-update.sh --name $NAME" \
    "HTTP 401 or 403 from the provider" "rotate ~/.himmel/state/api-credit/key-$1.env, or remove $1 from the route or the graphify role" </dev/null >/dev/null 2>&1 || true
}
key_ok() {
  [ "$(HIMMEL_API_ACCOUNT="$1" node "$REPO_ROOT/scripts/lib/api-credit-state.mjs" key-ok 2>/dev/null)" = cleared ] || return 0
  bash "$REPO_ROOT/scripts/luna/cadence-alert.sh" clear "graph-key-$1" </dev/null >/dev/null 2>&1 || true
}
pick_has_no_room() {
  case "$1" in *'"rows":[{'*) ;; *) return 1 ;; esac
  case "${1//\"verdict\":\"SKIPPED-BANK\"/}" in *'"verdict":'*) return 1 ;; esac
}
batch_submit() {
  local acct pick rc tried="" why="" remaining a base="" what skipped=""
  [ "$HIMMEL_API_ACCOUNT" != auto ] || base="$(auto_accounts)" || return 2
  [ "$ORDER_GIVEN" -eq 0 ] || base="$(order_accounts)"
  while :; do
    acct="$HIMMEL_API_ACCOUNT"
    if [ "$ORDER_GIVEN" -eq 1 ]; then
      acct=""
      for a in $(printf '%s' "$base" | tr ',' ' '); do
        case " $tried $skipped " in *" $a "*) ;; *) acct="$a"; break ;; esac
      done
      if [ -z "$acct" ]; then
        RESULT_WORD=no-route; [ -z "$REJECTED" ] || RESULT_WORD=key-rejected
        echo "semantic-update: every account in the order is out of credit, has no room or rejected its key (${why:-no configured account in the order}); nothing submitted" >&2; return 5
      fi
      pick="$(node "$REPO_ROOT/scripts/lib/api-credit-state.mjs" pick --usd "$API_CALL_BUDGET" --only "$acct" --rows)"
      case "$pick" in
        '{"verdict":"PROCEED",'*) ;;
        *) if pick_has_no_room "$pick"; then
             echo "semantic-update: account $acct has no room ($pick); skipped" >&2
             skipped="${skipped:+$skipped }$acct"; why="${why:+$why, }$acct no room"; continue
           fi
           echo "semantic-update: refusing the batch: the credit state of account $acct cannot be read (${pick:-no answer}); the walk stops" >&2; return 2 ;;
      esac
      [ -z "$tried" ] || echo "semantic-update: retrying the batch on account $acct (tried: $tried)" >&2
    elif [ "$acct" = auto ]; then
      remaining=""
      for a in $(printf '%s' "$base" | tr ',' ' '); do
        case " $tried " in *" $a "*) ;; *) remaining="${remaining:+$remaining,}$a" ;; esac
      done
      if [ -z "$remaining" ]; then
        echo "semantic-update: every account tried is out of credit or rejected its key ($why); nothing submitted" >&2; return 5
      fi
      pick="$(node "$REPO_ROOT/scripts/lib/api-credit-state.mjs" pick --usd "$API_CALL_BUDGET" --only "$remaining")"
      case "$pick" in
        *'"verdict":"PROCEED"'*) ;;
        *) if [ -n "$tried" ]; then
             echo "semantic-update: every account tried is out of credit or rejected its key ($why), and no other account has room ($pick); nothing submitted" >&2; return 5
           fi
           echo "semantic-update: refusing the batch: auto routing: no account has room ($pick)" >&2; return 2 ;;
      esac
      acct="$(printf '%s' "$pick" | llm_backend_pick_account)"
      [ -n "$acct" ] || { echo "semantic-update: refusing the batch: auto routing returned no account" >&2; return 2; }
      [ -z "$tried" ] || echo "semantic-update: retrying the batch on account $acct (tried: $tried)" >&2
    fi
    rc=0
    node "$BATCH_CLIENT" submit --dir "$PENDING" --prompts "$WORK/prompts" --account "$acct" \
      --model "${GRAPHIFY_CLAUDE_CLI_MODEL-sonnet}" --effort "$API_EFFORT" --max-tokens "$BATCH_MAX_TOKENS" --max-usd "$RUN_CAP" >&2 || rc=$?
    case "$rc" in
      5) what="credit exhausted" ;;
      6) what="API key rejected"
         key_rejected "$acct" ;;
      7) return 7 ;;
      *) [ "$rc" -eq 0 ] || { [ "$HIMMEL_API_ACCOUNT" != auto ] && [ "$ORDER_GIVEN" -eq 0 ]; } \
           || echo "semantic-update: account $acct failed (rc $rc), not on credit or its key; only a credit-exhausted or rejected-key answer tries the next account, so no other account is tried" >&2
         [ "$rc" -ne 0 ] || key_ok "$acct"
         return "$rc" ;;
    esac
    HIMMEL_API_ACCOUNT="$acct" node "$REPO_ROOT/scripts/lib/api-credit-state.mjs" exhausted >/dev/null 2>&1 \
      || echo "semantic-update: account $acct $what, but the marker was not saved" >&2
    tried="${tried:+$tried }$acct"
    why="${why:+$why, }$acct $what"
    [ "$rc" -ne 6 ] || REJECTED="${REJECTED:+$REJECTED }$acct"
    echo "semantic-update: account $acct $what (tried: $tried)" >&2
    if [ "$HIMMEL_API_ACCOUNT" = auto ] || [ "$ORDER_GIVEN" -eq 1 ]; then continue; fi
    echo "semantic-update: every account tried is out of credit or rejected its key ($why); nothing submitted" >&2
    return 5
  done
}
if [ "$RESUME" -eq 1 ]; then
  rc=0; node "$BATCH_CLIENT" poll --dir "$PENDING" >&2 || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "semantic-update: polling batch $(batch_field batch_id) failed (rc $rc) -- graph untouched; if the batch is gone for good, remove $PENDING to resubmit" >&2; RESULT_WORD=corpus-failed; exit 2
  fi
  if [ "$(batch_field status)" != ended ]; then
    echo "semantic-update: batch $(batch_field batch_id) is still in progress -- graph untouched, the next run resumes it" >&2
    batch_line pending; RESULT_WORD=pending; exit 0
  fi
  node "$BATCH_CLIENT" results --dir "$PENDING" --out "$PENDING/results" >&2 \
    || { echo "semantic-update: reading the results of batch $(batch_field batch_id) failed -- graph untouched, the next run retries" >&2; RESULT_WORD=corpus-failed; exit 2; }
  rm -f "$PENDING/results/replay-matches.log"
  export GRAPHIFY_BATCH_MODE=replay GRAPHIFY_BATCH_DIR="$PENDING/results"
fi
if [ "$N_BATCH" -gt 0 ]; then
  case "$BACKEND" in
    claude|claude-cli)
      _bound=()
      if command -v timeout >/dev/null 2>&1; then _bound=(timeout -k 10 120); fi
      verdict="$(CADENCE_USAGE_WORKER="graphmap-semantic-$NAME" ${_bound[@]+"${_bound[@]}"} bash "$REPO_ROOT/scripts/lib/usage-preflight.sh" || true)"
      if { [ -n "$RESULT_FILE" ] || [ -n "$T3_PROJECT" ]; } && [ "$verdict" != PROCEED ]; then
        echo "semantic-update: bank-preflight answered '${verdict:-nothing}', not PROCEED -- extraction SKIPPED for '$NAME', nothing touched" >&2
        RESULT_WORD=bank-refused; exit 3
      fi
      if [ -z "$verdict" ]; then
        echo "semantic-update: WARN bank-preflight gave no verdict (timed out or failed) -- proceeding UNGUARDED" >&2
      fi
      if [ "$verdict" = "SKIPPED-BANK" ]; then
        echo "semantic-update: bank at/over threshold -- extraction SKIPPED for '$NAME', nothing touched" >&2
        RESULT_WORD=bank-refused; exit 3
      fi ;;
  esac
  GRAPHIFY_BACKEND="$BACKEND"
  if [ "$BACKEND" = "claude-cli" ] || [ "$BACKEND" = "claude-api" ]; then
    export GRAPHIFY_CLAUDE_CLI_MODEL="${GRAPHIFY_CLAUDE_CLI_MODEL-sonnet}"
    export CLAUDE_CODE_EFFORT_LEVEL="${CLAUDE_CODE_EFFORT_LEVEL:-high}"
    export GRAPHIFY_API_TIMEOUT="${GRAPHIFY_API_TIMEOUT-900}"
  fi
  if [ -n "$T3_PROJECT" ]; then
    BACKEND=claude-t3
    if [ ! -x "$HERE/semantic-t3-shim.mjs" ] || ! command -v t3 >/dev/null; then
      echo "semantic-update: T3 or its graph adapter is missing" >&2; exit 2
    fi
    mkdir -p "$WORK/bin"
    ln -s "$HERE/semantic-t3-shim.mjs" "$WORK/bin/claude"
    [ -x "$WORK/bin/claude" ] || { echo "semantic-update: T3 adapter is not executable" >&2; exit 2; }
    export GRAPHIFY_T3_PROJECT="$T3_PROJECT" GRAPHIFY_MAX_RETRY_DEPTH=0 PATH="$WORK/bin:$PATH"
  elif [ "$BACKEND" = "claude-cli" ] || [ "$BACKEND" = "claude-api" ]; then
    export GRAPHIFY_CLAUDE_CONFIG_DIR="${GRAPHIFY_CLAUDE_CONFIG_DIR:-$HOME/.claude-graphify}"
    bash "$HERE/seed-claude-config.sh" \
      || { echo "semantic-update: failed to seed the hook-free Claude config dir; refusing claude-cli extraction" >&2; exit 2; }
    export CLAUDE_CONFIG_DIR="$GRAPHIFY_CLAUDE_CONFIG_DIR"
  fi
  if [ "$BACKEND" = "claude-api" ]; then
    GRAPHIFY_BACKEND="claude-cli"
    mkdir -p "$WORK/bin"
    if [ "$BATCH_MODE" -eq 1 ]; then
      ln -s "$HERE/semantic-batch-shim.mjs" "$WORK/bin/claude"
    else
    if [ "$HIMMEL_API_ACCOUNT" = auto ]; then GRAPHIFY_SHIM_ACCOUNTS="$(shim_account_count)" || exit 2; export GRAPHIFY_SHIM_ACCOUNTS; fi
    cat > "$WORK/bin/claude" <<'SHIM'
#!/usr/bin/env bash
# graphify claude-cli -> API lane shim (written by semantic-update.sh)
case "${1:-}" in
  --help|-h) echo "claude (himmel API-lane shim): -p [--model M] [--output-format json]; the prompt is read from stdin"; exit 0 ;;
esac
model=""
while [ $# -gt 0 ]; do
  case "$1" in
    -p|--no-session-persistence) shift ;;
    --output-format|--json-schema) [ $# -ge 2 ] || exit 2; shift 2 ;;
    --model) [ $# -ge 2 ] || exit 2; model="$2"; shift 2 ;;
    *) echo "claude-api shim: refusing unexpected argument '$1'" >&2; exit 2 ;;
  esac
done
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
newpath=""
IFS=: read -ra parts <<< "$PATH"
for d in "${parts[@]}"; do [ "$d" = "$here" ] || newpath="${newpath:+$newpath:}$d"; done
export PATH="$newpath"
cd "$here" || exit 2
# The lane exits 6 when the provider rejects the account's credit or key and the subscription fallback does not
# replay the chunk (HIMMEL_API_FALLBACK not on, the default, or the fallback's usage preflight skipped it). That account would answer
# every remaining chunk the same way, so dispatch stops: one rejection on a pinned account, N on auto (N = the accounts in play, one per
# account). When the fallback does run, the lane exits with its own code, not 6, so this breaker never trips and the
# remaining chunks go on on the subscription.
limit=1; [ "${HIMMEL_API_ACCOUNT:-}" != auto ] || limit="${GRAPHIFY_SHIM_ACCOUNTS:-3}"
if [ "$(cat "$here/rejected" 2>/dev/null | wc -l)" -ge "$limit" ]; then
  echo "claude-api shim: the lane has rejected the account's credit or key $limit time(s) this run; not dispatching this chunk" >&2
  exit 6
fi
# Corpus text is untrusted prompt input, so the extraction runs tool-free (the lane's narrow-only override).
export HIMMEL_API_TOOLS=""
# The lane's result goes to stdout, where graphify never shows it on a failed call; echo its tail to stderr
# so the chunk-failed line carries the real reason (a budget stop, a refusal) and the exit code.
out="$here/lane-out.$$"
err="$here/lane-err.$$"
in="$here/lane-in.$$"
cat > "$in" || { rm -f "$in"; echo "claude-api shim: could not capture the prompt; not dispatching this chunk" >&2; exit 1; }
# The addendum is fixed text, so it goes ahead of the chunk, right after graphify's instructions, where every call
# shares it; when graphify's "Now extract" line is not found it is appended at the end as before.
mark="$(grep -n -m1 '^Now extract the knowledge graph from the following source file' "$in" | cut -d: -f1)"
# Opt-in: the fixed text becomes a system prompt, its own cached block. Calls run in parallel, so the first publishes
# the run's one file atomically; a call whose fixed text differs stays inline, so the file never changes.
system_args=()
if [ "${GRAPHIFY_API_SYSTEM_PROMPT:-}" = 1 ] && [ -n "$mark" ] && [ "$mark" -gt 1 ]; then
  system="$here/lane-system.txt"
  candidate="$here/lane-system.$$"
  { head -n $((mark - 1)) "$in"; cat "$GRAPHIFY_SEMANTIC_ADDENDUM"; } > "$candidate" && { ln "$candidate" "$system" 2>/dev/null; cmp -s "$candidate" "$system"; } \
    && system_args=(--append-system-prompt-file "$system")
  rm -f "$candidate"
fi
# shellcheck source=/dev/null
. "$GRAPHIFY_SEMANTIC_PRIM" || { rm -f "$in"; echo "claude-api shim: cannot load the lock primitive; not dispatching this chunk" >&2; exit 2; }
held="$here/inflight.$$"
cap_reserve() {
  local f held_files=()
  for f in "$here"/inflight.*; do [ ! -f "$f" ] || held_files+=("$f"); done
  awk -v b="$GRAPHIFY_SEMANTIC_LANE_BUDGET" -v c="$GRAPHIFY_SEMANTIC_RUN_CAP" -v sf="$GRAPHIFY_SEMANTIC_SPEND_FILE" '
    function u(x) { return int(x * 1000000 + 0.5) }
    FILENAME == sf { s += u($1); next }
    { r += u($1) }
    END {
      if (s + r + u(b) <= u(c)) exit 0
      printf "claude-api shim: run spend cap reached (spent %.2f of %s USD); call refused: spend %.2f + reserved %.2f + this call'\''s budget %s would pass the cap; not dispatching this chunk\n", s / 1e6, c, s / 1e6, r / 1e6, b
      exit 7
    }' "$GRAPHIFY_SEMANTIC_SPEND_FILE" "$GRAPHIFY_SEMANTIC_RESERVE_FILE" ${held_files[@]+"${held_files[@]}"} >&2 || return
  echo "$GRAPHIFY_SEMANTIC_LANE_BUDGET" > "$held"
}
with_lock "$here/cap.lock" cap_reserve; crc=$?
if [ "$crc" -eq 7 ]; then rm -f "$in"; echo capped >> "$here/capped"; exit 7; fi
[ "$crc" -eq 0 ] || { rm -f "$in"; echo "claude-api shim: the run cap check failed (rc $crc); not dispatching this chunk" >&2; exit 2; }
if [ "${#system_args[@]}" -gt 0 ]; then
  tail -n +"$mark" "$in"
elif [ -n "$mark" ] && [ "$mark" -gt 1 ]; then
  { head -n $((mark - 1)) "$in"; cat "$GRAPHIFY_SEMANTIC_ADDENDUM"; printf '\n\n---\n'; tail -n +"$mark" "$in"; }
else
  { cat "$in"; printf '\n\n---\n'; cat "$GRAPHIFY_SEMANTIC_ADDENDUM"; }
fi | HIMMEL_API_KIND=graphify "$GRAPHIFY_SEMANTIC_LANE_BIN" -p --model "${model:-sonnet}" --permission-mode default \
  --max-budget-usd "$GRAPHIFY_SEMANTIC_LANE_BUDGET" --effort "$GRAPHIFY_SEMANTIC_LANE_EFFORT" ${system_args[@]+"${system_args[@]}"} > "$out" 2> "$err"
rc=${PIPESTATUS[1]}
cat "$err" >&2
# A call without a verified cost (a failure) may still have been billed: reserve its per-call budget against the
# cap, but keep it out of the spend file so the run row reports only verified cost. A call the lane refused
# before any API request (exit 2, nothing on stdout, its own refusal line) was never billed: it counts for nothing,
# and neither does a credit or key rejection (exit 6), which is also what stops the next dispatch.
# A call the lane replayed on the subscription (it says so on stderr) is not API spend: the replay's cost, and the
# cost of a failed replay, go in neither file, so the run row's cost_usd stays what the API was charged. The API
# attempt before the replay may still have been billed (a timeout, a budget stop), so its per-call budget is
# reserved unless it was refused or rejected before any billable work.
cost="$(node "$GRAPHIFY_SEMANTIC_OUTCOME_BIN" "$out" 2>/dev/null)"
settle() {
  if grep -q '^claude-api: fallback: running on the subscription' "$err"; then
    grep -Eq '^claude-api: (refused: |account .* (credit exhausted|API key rejected))' "$err" || echo "$GRAPHIFY_SEMANTIC_LANE_BUDGET" >> "$GRAPHIFY_SEMANTIC_RESERVE_FILE"
  elif [ "$rc" -eq 6 ]; then echo rejected >> "$here/rejected"
  elif [ "$rc" -eq 2 ] && [ ! -s "$out" ] && grep -q '^claude-api: refused: ' "$err"; then :
  elif [ -n "$cost" ]; then echo "$cost" >> "$GRAPHIFY_SEMANTIC_SPEND_FILE"; else echo "$GRAPHIFY_SEMANTIC_LANE_BUDGET" >> "$GRAPHIFY_SEMANTIC_RESERVE_FILE"; fi || return
  rm -f "$held"
}
with_lock "$here/cap.lock" settle
[ "$rc" -eq 0 ] || echo "claude-api shim: lane exited $rc; result: $(tail -c 400 "$out" | tr '\n' ' ')" >&2
cat "$out"; rm -f "$out" "$err" "$in"
exit "$rc"
SHIM
    chmod +x "$WORK/bin/claude"
    fi
    cat > "$WORK/addendum.txt" <<'ADD'
ADDITIONAL REQUIREMENTS (these override the optional-rationale rule above for every node that is not a code symbol):
- Every document, concept or rationale node MUST carry a non-empty `rationale`: one sentence of WHY, the reason, trade-off, constraint or intent behind what the node says. If the source never states a reason, give the reason it implies and prefix it with "implied: ". Never null, never a restatement of the label.
- Doc-to-code edges: whenever a document names a code file, script, function, command, hook or gate, add an edge from the document or concept node to that code node, source = the document or concept node, target = the code node (a path scripts/x/y.sh gives the id scripts_x_y, a symbol adds _name). Relation `documents` when the text describes that code, `explains` when it explains how or why that code works, `rationale_for` when it gives the reason that code exists or has its shape. Confidence EXTRACTED when the code is named in the text, otherwise INFERRED.
- `documents`, `explains` and `rationale_for` are allowed relation values in addition to the schema's list.
ADD
    : > "$WORK/spend.log"; : > "$WORK/reserve.log"
    export GRAPHIFY_SEMANTIC_ADDENDUM="$WORK/addendum.txt" GRAPHIFY_SEMANTIC_SPEND_FILE="$WORK/spend.log" GRAPHIFY_SEMANTIC_RUN_CAP="$RUN_CAP"
    export GRAPHIFY_SEMANTIC_RESERVE_FILE="$WORK/reserve.log"
    export GRAPHIFY_SEMANTIC_OUTCOME_BIN="$REPO_ROOT/scripts/api-lane/outcome.mjs" GRAPHIFY_SEMANTIC_PRIM="$REPO_ROOT/scripts/lib/prim.sh"
    export GRAPHIFY_SEMANTIC_LANE_BIN="$REPO_ROOT/scripts/api-lane/claude-api.sh" GRAPHIFY_SEMANTIC_LANE_BUDGET="$API_CALL_BUDGET" GRAPHIFY_SEMANTIC_LANE_EFFORT="$API_EFFORT"
    export PATH="$WORK/bin:$PATH"
  fi
  CACHE_SUB="semantic"
  if [ -n "$T3_PROJECT" ]; then CACHE_SUB="semantic-t3"; fi
  if [ "$BACKEND" = "claude-api" ]; then CACHE_SUB="semantic-r1"; fi
  if [ "$BACKEND" = "claude-api" ] && [ "$BATCH_MODE" -eq 0 ] && [ "${GRAPHIFY_API_SYSTEM_PROMPT:-}" = 1 ]; then CACHE_SUB="semantic-r1-system"; fi
  while :; do
  if [ "$RESUME" -eq 0 ]; then
    [ "$BATCH_MODE" -eq 0 ] || rm -rf "$PENDING" "$WORK/prompts"
    mkdir -p "$SCRATCH/graphify-out/cache"
    python3 - "$PLAN" "$CORPUS_ROOT" "$SCRATCH" <<'PY'
import json, os, shutil, sys
plan, src, dst = sys.argv[1:4]
for rel in json.load(open(plan))["batch"]:
    os.makedirs(os.path.dirname(os.path.join(dst, rel)), exist_ok=True)
    shutil.copy2(os.path.join(src, rel), os.path.join(dst, rel))
PY
    [ ! -d "$OUT_DIR/cache/$CACHE_SUB" ] || cp -R "$OUT_DIR/cache/$CACHE_SUB" "$SCRATCH/graphify-out/cache/semantic"
    printf '%s\n' "$CORPUS_CLASS" > "$SCRATCH/.graphify-corpus"
    if [ "$BATCH_MODE" -eq 1 ]; then
      cp -R "$SCRATCH" "$PENDING/corpus.orig"
      export GRAPHIFY_BATCH_MODE=record GRAPHIFY_BATCH_DIR="$WORK/prompts"
    fi
  fi
  EXTRA=()
  if [ "$BACKEND" = "ollama" ]; then EXTRA=(--max-concurrency 1); fi
  if [ "$BACKEND" = "claude-api" ]; then EXTRA=(--token-budget "$CHUNK_TOKENS"); fi
  if [ -n "$CLI_CHUNK_TOKENS" ]; then EXTRA=(--token-budget "$CLI_CHUNK_TOKENS"); fi
  export GRAPHIFY_NO_AUTO_REFRESH=1
  set +e
  env -u GRAPHIFY_OUT graphify extract "$SCRATCH" --backend "$GRAPHIFY_BACKEND" ${EXTRA[@]+"${EXTRA[@]}"} --no-cluster > "$WORK/extract.log" 2>&1
  rc=$?
  set -e
  cat "$WORK/extract.log" >&2
  if [ "$RESUME" -eq 1 ]; then
    _m="$PENDING/results/replay-matches.log"; [ -f "$_m" ] || _m=/dev/null
    echo "semantic-update: replay answered $(awk '$0 == "full" { n++ } END { print n + 0 }' "$_m") chunk(s) by full prompt hash and $(awk '$0 == "body" { n++ } END { print n + 0 }' "$_m") by chunk-body key (an answer made under an older template or addendum)" >&2
  fi
  FAILED_CHUNKS="$(sed -n 's|.*WARNING: \([0-9]*/[0-9]*\) semantic chunk(s) failed.*|\1|p' "$WORK/extract.log" | tail -1)"
  if [ -n "$T3_PROJECT" ] && [ -f "$WORK/bin/threads" ]; then
    cat "$WORK/bin/threads" >&2
  fi
  REFUSED="$(sed -n 's/.*claude-api: refused: //p' "$WORK/extract.log" | head -n 1)"
  case "$REFUSED" in *'"reason":"'*) REFUSED="$(printf '%s' "$REFUSED" | sed 's/.*"reason":"\([^"]*\)".*/\1/')" ;; esac
  if [ "$rc" -ne 0 ]; then
    "${MERGE[@]}" failrow --name "$NAME" --out "$OUT_DIR" --backend "$BACKEND" --cost-usd "$(spent_usd)" --rc "$rc" || true
    echo "semantic-update: graphify extract exited $rc${REFUSED:+ (refused: ${REFUSED:0:80})} -- graph and manifest untouched" >&2; RESULT_WORD=corpus-failed; exit 2
  fi
  if [ "$BATCH_MODE" -eq 1 ] && [ "$RESUME" -eq 0 ] && compgen -G "$WORK/prompts/*.txt" >/dev/null; then
    rm -rf "$SCRATCH"; mv "$PENDING/corpus.orig" "$SCRATCH"; cp "$PLAN" "$PENDING/plan.json"
    rc=0; batch_submit || rc=$?
    if [ "$rc" -eq 7 ]; then
      rm -rf "$PENDING" "$WORK/prompts"
      if [ "$N_BATCH" -le 1 ]; then
        echo "semantic-update: over-cap: the batch estimate is over the run cap of $RUN_CAP USD (line above) -- nothing submitted, graph and manifest untouched; list large files in .graphify-corpus-ignore or raise --max-run-usd" >&2
        RESULT_WORD=over-cap; exit 3
      fi
      MAX_FILES=$(( N_BATCH / 2 ))
      echo "semantic-update: the recorded batch of $N_BATCH files is over the run cap of $RUN_CAP USD (line above); planning $MAX_FILES files and trying again" >&2
      plan_or_noop
      continue
    fi
    if [ "$rc" -ne 0 ]; then
      rm -rf "$PENDING"
      echo "semantic-update: submitting the batch failed (rc $rc) -- nothing submitted, graph and manifest untouched" >&2; exit 2
    fi
    echo "semantic-update: batch $(batch_field batch_id) submitted ($(batch_field request_count) requests) -- graph untouched, the next run polls it" >&2
    batch_line submitted; RESULT_WORD=submitted; exit 0
  fi
  break
  done
  read -r TOKENS_IN TOKENS_OUT < <(sed -n 's/.*tokens: \([0-9,]*\) in \/ \([0-9,]*\) out.*/\1 \2/p' "$WORK/extract.log" | tr -d , | tail -1; echo)
  : "${TOKENS_IN:=0}" "${TOKENS_OUT:=0}"
fi

if pre_ast_leftover; then
  "${MERGE[@]}" failrow --name "$NAME" --out "$OUT_DIR" --backend "$BACKEND" --cost-usd "$(spent_usd)" --rc 2 || true
  RESULT_WORD=corpus-failed; exit 2
fi

EVICT=() BATCH_ARGS=()
if [ "$RESUME" -eq 1 ]; then
  BATCH_ARGS=(--batch-id "$(batch_field batch_id)" --batch-requests "$(batch_field request_count)" --account "$(batch_field account)")
  batch_field cost_usd >> "$WORK/spend.log"
fi
[ -z "${CACHE_SUB:-}" ] || EVICT=(--evict-cache "$SCRATCH/graphify-out/cache/semantic" --evict-cache "$OUT_DIR/cache/$CACHE_SUB")
"${MERGE[@]}" merge --name "$NAME" --out "$OUT_DIR" --scratch "$SCRATCH" --plan "$PLAN" ${EVICT[@]+"${EVICT[@]}"} ${BATCH_ARGS[@]+"${BATCH_ARGS[@]}"} \
  --runtime-s "$(( $(date +%s) - START ))" --tokens-in "$TOKENS_IN" --tokens-out "$TOKENS_OUT" \
  --backend "$BACKEND" --cost-usd "$(spent_usd)" --cap-usd "$([ "$BACKEND" = "claude-api" ] && echo "$RUN_CAP" || echo 0)" \
  || {
    "${MERGE[@]}" failrow --name "$NAME" --out "$OUT_DIR" --backend "$BACKEND" --cost-usd "$(spent_usd)" --rc 2 || true
    echo "semantic-update: merge failed -- the batch stays unstamped and re-extracts next run" >&2; RESULT_WORD=corpus-failed; exit 2
  }
if [ -d "$SCRATCH/graphify-out/cache/semantic" ]; then
  mkdir -p "$OUT_DIR/cache/$CACHE_SUB"
  cp -R "$SCRATCH/graphify-out/cache/semantic/." "$OUT_DIR/cache/$CACHE_SUB/"
fi
python3 "$HERE/harden-graph.py" --out "$OUT_DIR" --root "$CORPUS_ROOT" >&2 \
  || echo "semantic-update: WARN harden-graph.py failed; the merged graph stands, the next refresh re-hardens it" >&2
if [ "$RESUME" -eq 1 ]; then batch_line merged "$(batch_field cost_usd)"; fi
[ "$BATCH_MODE" -eq 0 ] || rm -rf "$PENDING"
RESULT_WORD=extracted
if [ "$RESUME" -eq 1 ] || [ "$N_BATCH" -eq 0 ] || [ "$BATCH_MODE" -eq 1 ]; then RESULT_WORD=merged; fi
CAPPED=0; [ ! -f "$WORK/bin/capped" ] || CAPPED="$(wc -l < "$WORK/bin/capped" | tr -d ' ')"
_failed_n="${FAILED_CHUNKS%%/*}"
if [ "$CAPPED" -gt 0 ] && [ "${_failed_n:-0}" -le "$CAPPED" ]; then
  echo "semantic-update: over-cap: $CAPPED chunk(s) not sent at the run cap of $RUN_CAP USD (spent $(spent_usd)) -- the finished chunks merged, the refused files stay unstamped for the next run; raise --max-run-usd (GRAPHIFY_API_RUN_BUDGET_USD) to send them" >&2
  RESULT_WORD=over-cap; exit 3
fi
if [ -n "$FAILED_CHUNKS" ]; then
  echo "semantic-update: FAILED: $FAILED_CHUNKS semantic chunks failed${REFUSED:+ (refused: ${REFUSED:0:80})} -- the good chunks merged, the failed files stay unstamped; do not rerun until the cause is fixed" >&2
  RESULT_WORD=partial; exit 5
fi
