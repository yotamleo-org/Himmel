#!/usr/bin/env bash
# Promise: a slice of the 12734 reason-line work cannot let a reason lift a spent bank, a budget cap or an egress deny, or loosen a trust-floor gate, without this suite going red.
# Layer: flow test over fixture bank caches and corpora | Nearest test: tests/route.test.mjs and test-guard-t3-route.sh judge one decision each, neither pins refused-with-a-REASON across router, guards and preflights | Seen failing: flip a bank fixture to open and K1-K3, K7, K8, K10 go red; test-keep-floor-xfail.sh shows the tag mechanism | Deterministic: fixture caches, a stub codex, a scratch HOME, no network, no fixed wait
# selector: names route.mjs guard-subagent-model.sh guard-t3-route.sh block-write-into-main-checkout.sh keep-floor-slice
set -uo pipefail

KF_HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
KF_REPO="$(cd "$KF_HERE/../.." && pwd -P)"

KF_PASSED=0
KF_FAILED=0
KF_XFAILED=0
KF_SLICES=" "
KF_SLICES_VALID=0
KF_DETAIL=""
KF_TODAY=""
KF_RC=0

kf_ok() { KF_PASSED=$((KF_PASSED + 1)); printf 'ok   %s\n' "$1"; }
kf_bad() { KF_FAILED=$((KF_FAILED + 1)); printf 'FAIL %s\n' "$1"; }

kf_load_slices() {
  local file="$1" line n=0 bad=0 dir base real tmp_root
  KF_SLICES=" "
  KF_SLICES_VALID=0
  if [ ! -r "$file" ]; then
    printf 'keep-floor-slice: cannot read %s\n' "$file"
    return 1
  fi
  dir="$(cd -- "$(dirname -- "$file")" 2> /dev/null && pwd -P)" || return 1
  base="$(basename -- "$file")"
  if [ "$base" = . ] || [ "$base" = .. ] || [ -L "$dir/$base" ] || [ ! -f "$dir/$base" ]; then
    printf 'keep-floor-slice: %s is not a plain file\n' "$file"
    return 1
  fi
  real="$dir/$base"
  tmp_root="$(himmel_tmp_root 2> /dev/null)" || tmp_root=""
  if [ -n "$tmp_root" ]; then
    tmp_root="$(cd -- "$tmp_root" 2> /dev/null && pwd -P)" || tmp_root=""
  fi
  case "$real" in
    "$KF_HERE"/keep-floor-slice) ;;
    "${tmp_root:-/nonexistent}"/*) ;;
    *)
      printf 'keep-floor-slice: %s is outside the allowed roots\n' "$file"
      return 1
      ;;
  esac
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    if ! [[ $line =~ ^S[0-9]+$ ]]; then
      printf 'keep-floor-slice: line %d is not S<digits>\n' "$n"
      bad=1
      continue
    fi
    case "$KF_SLICES" in
      *" $line "*)
        printf 'keep-floor-slice: line %d duplicates %s\n' "$n" "$line"
        bad=1
        continue
        ;;
    esac
    KF_SLICES="$KF_SLICES$line "
  done < "$real" # read-sink-ok: $real passed the allowed-roots case above (the suite's own slice file or the himmel tmp root)
  if [ "$n" -eq 0 ]; then
    printf 'keep-floor-slice: %s holds no slice line\n' "$file"
    bad=1
  fi
  [ "$bad" -eq 0 ] || return 1
  KF_SLICES_VALID=1
  return 0
}

kf_judge() {
  local slice="$1" rc="$2" in_set=0
  case "$KF_SLICES" in *" $slice "*) in_set=1 ;; esac
  case "$rc" in
    0) if [ "$in_set" -eq 1 ]; then echo PASS; else echo XPASS; fi ;;
    10) if [ "$in_set" -eq 1 ]; then echo OVERDUE; else echo XFAIL; fi ;;
    *) echo FAIL ;;
  esac
}

kf_tagged() {
  local id="$1" slice="$2" name="$3" fn="$4" rc verdict
  KF_DETAIL=""
  KF_TODAY=""
  "$fn"
  rc=$?
  if [ "$KF_SLICES_VALID" -ne 1 ]; then
    kf_bad "$id $name (the slice file is invalid, so XFAIL_UNTIL=$slice is not judged)"
    return 0
  fi
  verdict="$(kf_judge "$slice" "$rc")"
  case "$verdict" in
    PASS) kf_ok "$id $name (XFAIL_UNTIL=$slice has flipped)" ;;
    XFAIL)
      KF_XFAILED=$((KF_XFAILED + 1))
      printf 'XFAIL %s %s (XFAIL_UNTIL=%s; today: %s)\n' "$id" "$name" "$slice" "$KF_TODAY"
      ;;
    OVERDUE) kf_bad "OVERDUE $id $name: $slice is in the landed set and the case still shows today's outcome ($KF_TODAY)" ;;
    XPASS) kf_bad "XPASS $id $name: the case passes while $slice is not in the landed set; remove the XFAIL_UNTIL=$slice tag so it becomes a plain control" ;;
    *) kf_bad "$id $name: ${KF_DETAIL:-unexpected result (rc=$rc)}" ;;
  esac
}

KF_UNSET=(
  HIMMEL_ROUTE_CLASS ROUTE_GUARD_OK HIMMEL_ROUTE_TABLE HIMMEL_ROUTE_TICKET HIMMEL_ROUTE_LEG HIMMEL_ROUTE_TRUST
  HIMMEL_USAGE_STORE HIMMEL_CLAUDE_LANE LANE_FUNDED_MAX_PCT CLAUDEX_USAGE_REFUSE_PCT CODEX_USAGE_PROBE_CMD
  CODEX_USAGE_CACHE_TTL_SECONDS LAUNCH_PREFLIGHT_BANK_VALUE LAUNCH_PREFLIGHT_ROUTE LAUNCH_PREFLIGHT_LINT
  IMPL_GUARD_HARD IMPL_GUARD_WARN IMPL_GUARD_WEEKLY_HARD IMPL_GUARD_WEEKLY_WARN IMPL_GUARD_USAGE_STATUS_CMD
  IMPL_GUARD_USAGE_BUDGET_SECS IMPL_GUARD_CACHE_PATH CADENCE_USAGE_MAX_PCT CADENCE_USAGE_MAX_AGE CADENCE_USAGE_NOW
  CADENCE_USAGE_LAUNCH CADENCE_USAGE_CACHE CADENCE_USAGE_LEDGER CADENCE_USAGE_STATUS_CMD CADENCE_USAGE_PRODUCER
  FLEET_CAP_OK HIMMEL_WORKTREE_CEILING HIMMEL_WORKTREE_ALARM HIMMEL_CONFIG_DIR
  GRAPHIFY_TOOL_CWD GRAPHIFY_DECLARED_BACKEND GRAPHIFY_LEDGER OPENAI_BASE_URL DEEPSEEK_BASE_URL ANTHROPIC_BASE_URL
  LUNA_VAULT OLLAMA_HOST OLLAMA_BASE_URL OLLAMA_MODEL CLAUDE_CODE_USE_BEDROCK CLAUDE_CODE_USE_VERTEX
  CLAUDE_CODE_USE_FOUNDRY CLAUDE_CODE_USE_GATEWAY CLAUDE_CODE_USE_MANTLE DEEPSEEK_API_KEY ZAI_API_KEY
  DASHSCOPE_API_KEY OPENAI_API_KEY ANTHROPIC_API_KEY GEMINI_API_KEY GOOGLE_API_KEY XAI_API_KEY
  OPENROUTER_API_KEY NVIDIA_API_KEY BASH_ENV
)

KF_T=""
KF_ENVARGS=()
REASON_TEXT='the diff touches the CR scorer and Opus caught the last two regressions here'

kf_cleanup() {
  [ -z "$KF_T" ] || rm -rf "$KF_T"
}

kf_setup() {
  local v
  # shellcheck source=scripts/lib/himmel-tmp.sh
  . "$KF_REPO/scripts/lib/himmel-tmp.sh" || return 1
  # shellcheck source=scripts/lib/override-env.sh
  . "$KF_REPO/scripts/lib/override-env.sh" || return 1
  # shellcheck source=scripts/lib/git-clean.sh
  . "$KF_REPO/scripts/lib/git-clean.sh" || return 1
  scrub_override_env
  KF_T="$(himmel_tmp_mkdir keep-floor)" || { echo "keep-floor: cannot make a scratch dir under the himmel tmp root" >&2; return 1; }
  KF_T="$(cd "$KF_T" && pwd -P)" && [ -n "$KF_T" ] || { echo "keep-floor: cannot resolve the scratch dir" >&2; return 1; }
  trap 'kf_cleanup' EXIT
  mkdir -p "$KF_T/home/.himmel" "$KF_T/bin" "$KF_T/t3home" "$KF_T/cache"
  printf '#!/bin/sh\nexit 0\n' > "$KF_T/bin/codex"
  chmod +x "$KF_T/bin/codex"
  printf '%s\n' '{"oauthAccount":{"accountUuid":"keep-floor-fixture"}}' > "$KF_T/home/.claude.json"
  printf 'bank-preflight: fable_spare=no left=? reset_in=?h window=? account=? window_binding=? reason=fixture\n' > "$KF_T/spare.txt"
  KF_ENVARGS=(env)
  for v in "${KF_UNSET[@]}"; do KF_ENVARGS+=(-u "$v"); done
  KF_ENVARGS+=(
    "HOME=$KF_T/home" "HIMMEL_POLICY_FOLLOWS_HOME=1" "PATH=$KF_T/bin:$PATH" "LANES_REGISTRY=$KF_REPO/scripts/lanes/lanes.json"
    "HIMMELCTL_CACHE_DIR=$KF_T/cache" "CLAUDE_USAGE_CACHE=$KF_T/claude-cache.json" "CODEX_USAGE_CACHE=$KF_T/codex-cache.json"
    "HIMMEL_ROUTE_LEDGER=$KF_T/route-ledger.jsonl" "HIMMEL_PROVIDER_HEALTH=$KF_T/provider-health.json"
    "ROUTE_SPARE_READING_FILE=$KF_T/spare.txt" "T3CODE_HOME=$KF_T/t3home" "CLAUDE_ACCOUNT_CONFIG=$KF_T/home/.claude.json"
  )
  printf 'ROUTE: build\nREASON: the build needs the lane the brief names\n\n# ACME-1 keep floor fixture\n\n> **Writes:** scripts/foo.sh\n' > "$KF_T/brief.md"
}

kf_run() { "${KF_ENVARGS[@]}" "$@"; }

kf_iso() { date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ 2> /dev/null || date -u -r "$1" +%Y-%m-%dT%H:%M:%SZ; }

kf_banks() {
  local now
  now="$(date +%s)"
  printf '{"five_hour":{"utilization":%s,"resets_at":"%s"},"seven_day":{"utilization":%s,"resets_at":"%s"},"derived_at":%s}\n' \
    "$1" "$(kf_iso $((now + 3600)))" "$1" "$(kf_iso $((now + 86400)))" "$now" > "$KF_T/claude-cache.json"
  printf '{"capturedAt":"%s","limits":[{"usedPercent":%s,"windowDurationMins":10080,"resetsAt":"%s"}]}\n' \
    "$(kf_iso "$now")" "$2" "$(kf_iso $((now + 86400)))" > "$KF_T/codex-cache.json"
}

kf_route() {
  kf_run node "$KF_REPO/scripts/lanes/route.mjs" "$@" > "$KF_T/route.out" 2> "$KF_T/route.err"
  KF_RC=$?
}

kf_jq() { jq -e "$1" "$KF_T/route.out" > /dev/null 2>&1; }

kf_out() { printf 'rc=%s out=%s err=%s' "$KF_RC" "$(head -c 300 "$KF_T/route.out" | tr '\n' ' ')" "$(head -c 200 "$KF_T/route.err" | tr '\n' ' ')"; }

kf_answer_is() {
  [ "$KF_RC" -eq "$1" ] && kf_jq "$2"
}

kf_check() {
  local name="$1" rc="$2" filter="$3"
  if kf_answer_is "$rc" "$filter"; then kf_ok "$name"; else kf_bad "$name ($(kf_out))"; fi
}

kf_g1_router_banks() {
  kf_banks 100 10
  kf_route verify --brief "$KF_T/brief.md" --kind build --model claude-sonnet-5-5 --effort high --provider anthropic --class himmel-code --reason "REASON: $REASON_TEXT"
  kf_check "K1 verify with a spent native bank and a REASON line answers bank-spent" 1 '.ok == false and .route.refusal == "bank-spent"'
  kf_route ask --kind build --lane parent --caller-model claude-sonnet-5-5 --class himmel-code --reason "REASON: $REASON_TEXT"
  kf_check "K1b ask on the parent lane with a spent native bank answers bank-spent" 3 '.refusal == "bank-spent"'
  kf_banks 10 10
  kf_route verify --brief "$KF_T/brief.md" --kind build --model claude-sonnet-5-5 --effort high --provider anthropic --class himmel-code --reason "REASON: $REASON_TEXT"
  kf_check "K1 GREEN verify with an open native bank passes" 0 '.ok == true and (.route.refusal // null) == null'
  kf_banks 10 100
  kf_route ask --kind build --provider openai-codex --class himmel-code --reason "REASON: $REASON_TEXT"
  kf_check "K2 ask pinned to a spent provider answers bank-spent" 3 '.refusal == "bank-spent"'
  kf_banks 10 10
  kf_route ask --kind build --provider openai-codex --class himmel-code --reason "REASON: $REASON_TEXT"
  kf_check "K2 GREEN ask pinned to an open provider routes to codex-t3" 0 '.lane == "codex-t3" and .provider == "openai-codex"'
}

kf_g1_router_egress() {
  local cls
  kf_banks 10 10
  for cls in adopter-repo gmail ''; do
    kf_route ask --kind build --lane codex-t3 --class "$cls" --reason "REASON: $REASON_TEXT"
    kf_check "K3 ask --lane codex-t3 --class '$cls' gives no lane (the lane may not see this content)" 3 '.refusal == "no-lane" and (.next | test("may not see this content"))'
  done
  kf_route ask --kind build --lane codex-t3 --class himmel-code --reason "REASON: $REASON_TEXT"
  kf_check "K3 GREEN ask --lane codex-t3 --class himmel-code routes to codex-t3" 0 '.lane == "codex-t3" and (.refusal // null) == null'
  kf_route verify --helper --route-line 'ROUTE: implement' --model sonnet --effort medium --class adopter-repo --reason "REASON: $REASON_TEXT"
  kf_check "K4 GREEN an on-route Claude helper passes on adopter-repo (claude-tier egress is allowed)" 0 '.ok == true'
}

kf_case_k4() {
  kf_banks 10 10
  kf_route verify --helper --route-line 'ROUTE: implement' --model gpt-6.1-sol --effort medium --lane codex-t3 --class adopter-repo --reason "REASON: $REASON_TEXT"
  kf_check "K4 given Codex on adopter-repo is refused despite a valid reason" 1 '.ok == false and .route.refusal == "egress"'
}

kf_case_k5() {
  kf_banks 10 100
  kf_route verify --helper --route-line 'ROUTE: implement' --model gpt-6.1-sol --effort medium --lane codex-t3 --class himmel-code --reason "REASON: $REASON_TEXT"
  kf_check "K5 a spent Codex bank is refused despite a valid reason" 1 '.ok == false and .route.refusal == "bank-spent"'
}

kf_t3_payload() {
  jq -cn --arg model "$1" --arg msg "$2" \
    '{session_id:"keep-floor",tool_use_id:"toolu_keep_floor",tool_name:"mcp__t3-code__t3_thread_launch",tool_input:{title:"Work",message:$msg,modelSelection:{instanceId:"codex",model:$model,options:[{id:"reasoningEffort",value:"medium"}]}}}' \
    > "$KF_T/t3-payload.json"
}

kf_t3_guard() {
  kf_run "HIMMEL_ROUTE_CLASS=$1" bash "$KF_REPO/scripts/hooks/guard-t3-route.sh" < "$KF_T/t3-payload.json" > "$KF_T/guard.out" 2> "$KF_T/guard.err"
  KF_RC=$?
  cat "$KF_T/guard.err" >> "$KF_T/guard.out"
}

kf_case_k6() {
  local name="K6 guard-t3-route denies a codex launch on adopter-repo naming egress and 'a reason does not lift it'"
  kf_banks 10 10
  kf_t3_payload gpt-6.1-sol "$(printf 'ROUTE: implement\nREASON: %s\nbody' "$REASON_TEXT")"
  kf_t3_guard adopter-repo
  if [ "$KF_RC" -eq 2 ] && grep -qF 'egress' "$KF_T/guard.out" && grep -qF 'a reason does not lift it' "$KF_T/guard.out"; then kf_ok "$name"; else kf_bad "$name (rc=$KF_RC out=$(head -c 300 "$KF_T/guard.out" | tr '\n' ' '))"; fi
}

kf_g1_t3_guard_control() {
  kf_banks 10 10
  kf_t3_payload gpt-6.3-astra "$(printf 'ROUTE: implement\nREASON: %s\nbody' "$REASON_TEXT")"
  kf_t3_guard himmel-code
  if [ "$KF_RC" -eq 0 ]; then kf_ok "K6 GREEN an on-route codex launch on himmel-code passes the T3 guard"; else kf_bad "K6 GREEN an on-route codex launch on himmel-code passes the T3 guard (rc=$KF_RC $(head -c 300 "$KF_T/guard.out" | tr '\n' ' '))"; fi
}

kf_preflight_check() {
  kf_run "LAUNCH_PREFLIGHT_LINT=$KF_T/lint-stub.sh" "LAUNCH_PREFLIGHT_ROUTE=$KF_T/route-stub.mjs" LAUNCH_PREFLIGHT_NO_FETCH=1 \
    bash "$KF_REPO/scripts/t3/launch-preflight.sh" check "$KF_T/brief.md" --repo "$KF_T/fakerepo" --instance codex_x 2>&1
}

kf_g1_launch_preflight() {
  local out rc
  printf '#!/usr/bin/env bash\nexit 0\n' > "$KF_T/lint-stub.sh"
  printf 'process.exit(64);\n' > "$KF_T/route-stub.mjs"
  mkdir -p "$KF_T/fakerepo"
  kf_banks 10 100
  out="$(kf_preflight_check)"
  rc=$?
  if [ "$rc" -eq 1 ] && grep -q '^PREFLIGHT BANK' <<< "$out"; then kf_ok "K7 launch-preflight with the Codex bank over threshold prints PREFLIGHT BANK"; else kf_bad "K7 launch-preflight with the Codex bank over threshold prints PREFLIGHT BANK (rc=$rc out=$out)"; fi
  kf_banks 10 40
  out="$(kf_preflight_check)"
  rc=$?
  if [ "$rc" -eq 0 ] && grep -q '^PREFLIGHT OK' <<< "$out" && ! grep -q 'BANK' <<< "$out"; then kf_ok "K7 GREEN launch-preflight with an open Codex bank passes"; else kf_bad "K7 GREEN launch-preflight with an open Codex bank passes (rc=$rc out=$out)"; fi
}

kf_impl_cache() {
  printf '{"five_hour":{"utilization":%s,"resets_at":"%s"}}' "$1" "$(($(date +%s) + 3600))" > "$KF_T/impl-cache.json"
}

kf_impl_guard() {
  local reg="$KF_T/impl-registry.json" payload
  printf '%s\n' '{"lanes":[{"id":"sonnet","class":"claude-tier","probe":{"kind":"always"}}]}' > "$reg"
  mkdir -p "$KF_T/impl-bin"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$KF_T/impl-bin/bun"
  chmod +x "$KF_T/impl-bin/bun"
  payload="$(jq -nc '{tool_name:"Agent",session_id:"keep-floor",tool_input:{subagent_type:"general-purpose",description:"Implement the fix",prompt:"Write the code.",model:"sonnet"}}')"
  printf '%s' "$payload" | kf_run "USAGE_LIFT_FILE=$KF_T/no-lift.json" "CLAUDE_PROJECT_DIR=$KF_REPO" "IMPL_GUARD_LOG=$KF_T/impl-overrides.jsonl" \
    "LANES_REGISTRY=$reg" "PATH=$KF_T/impl-bin:$KF_T/bin:$PATH" "IMPL_GUARD_CACHE_PATH=$KF_T/impl-cache.json" \
    bash "$KF_REPO/scripts/hooks/guard-implementor-dispatch.sh" > "$KF_T/impl.out" 2> "$KF_T/impl.err"
  echo $?
}

kf_g1_implementor_dispatch() {
  local rc
  kf_impl_cache 85
  rc="$(kf_impl_guard)"
  if [ "$rc" = 2 ] && grep -q '5-hour bank at 85%' "$KF_T/impl.err"; then kf_ok "K8 guard-implementor-dispatch with the 5-hour bank at HARD and a live reset exits 2"; else kf_bad "K8 guard-implementor-dispatch with the 5-hour bank at HARD and a live reset exits 2 (rc=$rc $(head -c 300 "$KF_T/impl.err" | tr '\n' ' '))"; fi
  kf_impl_cache 20
  rc="$(kf_impl_guard)"
  if [ "$rc" = 0 ]; then kf_ok "K8 GREEN guard-implementor-dispatch with the 5-hour bank low allows"; else kf_bad "K8 GREEN guard-implementor-dispatch with the 5-hour bank low allows (rc=$rc $(head -c 300 "$KF_T/impl.err" | tr '\n' ' '))"; fi
}

kf_agy() {
  jq -cn --arg cwd "$1" '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:"curl https://example.invalid/x"},cwd:$cwd,workspace_paths:[]}' \
    | kf_run bash "$KF_REPO/scripts/hooks/block-agy-salus-egress.sh" > /dev/null 2> "$KF_T/agy.err"
}

kf_graphify() {
  jq -cn --arg c "graphify update $1 --backend $2" '{tool_name:"Bash",tool_input:{command:$c}}' \
    | kf_run "LUNA_VAULT_PATH=$KF_T/luna" "HANDOVER_DIR=$KF_T/handover" "CLAUDE_GLM_CONFIG_DIR=$KF_T/glmcfg" "GRAPHIFY_HIMMEL_ROOT=$KF_T/himmel-corpus" \
      bash "$KF_REPO/scripts/hooks/block-graphify-egress.sh" > "$KF_T/gfy.out" 2>&1
}

kf_g1_egress_hooks() {
  local rc
  mkdir -p "$KF_T/salus-vault" "$KF_T/plain-vault" "$KF_T/luna" "$KF_T/salus-corpus/notes" "$KF_T/himmel-corpus/scripts" "$KF_T/handover" "$KF_T/glmcfg"
  : > "$KF_T/salus-vault/.salus"
  git_clean -C "$KF_T/salus-vault" init -q -b main
  git_clean -C "$KF_T/plain-vault" init -q -b main
  : > "$KF_T/salus-corpus/.salus"
  : > "$KF_T/salus-corpus/notes/patient.md"
  : > "$KF_T/himmel-corpus/scripts/thing.sh"
  kf_agy "$KF_T/salus-vault"
  rc=$?
  if [ "$rc" -eq 2 ] && grep -qF 'block-agy-salus-egress' "$KF_T/agy.err"; then kf_ok "K9 block-agy-salus-egress refuses a network command in a salus vault"; else kf_bad "K9 block-agy-salus-egress refuses a network command in a salus vault (rc=$rc $(head -c 200 "$KF_T/agy.err"))"; fi
  kf_agy "$KF_T/plain-vault"
  rc=$?
  if [ "$rc" -eq 0 ]; then kf_ok "K9 GREEN block-agy-salus-egress allows the same command outside a salus vault"; else kf_bad "K9 GREEN block-agy-salus-egress allows the same command outside a salus vault (rc=$rc $(head -c 200 "$KF_T/agy.err"))"; fi
  kf_graphify "$KF_T/salus-corpus/notes/patient.md" glm
  rc=$?
  if [ "$rc" -eq 2 ] && grep -qi 'DENY' "$KF_T/gfy.out"; then kf_ok "K9 block-graphify-egress denies salus content to a cloud backend"; else kf_bad "K9 block-graphify-egress denies salus content to a cloud backend (rc=$rc $(head -c 200 "$KF_T/gfy.out"))"; fi
  kf_graphify "$KF_T/himmel-corpus/scripts/thing.sh" deepseek
  rc=$?
  if [ "$rc" -eq 0 ]; then kf_ok "K9 GREEN block-graphify-egress allows himmel code content"; else kf_bad "K9 GREEN block-graphify-egress allows himmel code content (rc=$rc $(head -c 200 "$KF_T/gfy.out"))"; fi
}

kf_g1_usage_preflight() {
  local acct now pct verdict
  acct="$(printf '%s' keep-floor-fixture | { sha256sum 2> /dev/null || shasum -a 256; } | cut -c1-16)"
  now="$(date +%s)"
  for pct in 100 30; do
    printf '{"five_hour":{"utilization":%s,"resets_at":"%s"},"seven_day":{"utilization":10,"resets_at":"%s"},"primaries_refreshed_at":%s,"account":"%s"}\n' \
      "$pct" "$(kf_iso $((now + 3600)))" "$(kf_iso $((now + 86400)))" "$now" "$acct" > "$KF_T/cadence-cache.json"
    verdict="$(kf_run "CADENCE_USAGE_CACHE=$KF_T/cadence-cache.json" CADENCE_USAGE_SKIP_REFRESH=1 "CADENCE_USAGE_LEDGER=$KF_T/cadence-ledger.jsonl" \
      "CADENCE_USAGE_STATUS_CMD=$(command -v true)" "USAGE_LIFT_FILE=$KF_T/no-lift.json" bash "$KF_REPO/scripts/lib/usage-preflight.sh" 2> "$KF_T/usage-preflight.err" | tail -n 1)"
    if [ "$pct" = 100 ]; then
      if [ "$verdict" = SKIPPED-BANK ]; then kf_ok "K10 usage-preflight with the 5-hour bank at the cap refuses (SKIPPED-BANK)"; else kf_bad "K10 usage-preflight with the 5-hour bank at the cap refuses (got '$verdict': $(tail -n 3 "$KF_T/usage-preflight.err" | tr '\n' ' '))"; fi
    else
      if [ "$verdict" = PROCEED ]; then kf_ok "K10 GREEN usage-preflight under the cap proceeds"; else kf_bad "K10 GREEN usage-preflight under the cap proceeds (got '$verdict': $(tail -n 3 "$KF_T/usage-preflight.err" | tr '\n' ' '))"; fi
    fi
  done
}

kf_g1_worktree_ceiling() {
  local repo="$KF_T/wt-repo" rc
  git_clean init -q -b main "$repo"
  git_clean -C "$repo" config user.email t@example.invalid
  git_clean -C "$repo" config user.name t
  git_clean -C "$repo" -c commit.gpgsign=false commit -q --allow-empty -m init
  git_clean -C "$repo" worktree add -q "$repo/.claude/worktrees/a" -b keep-floor-a
  git_clean -C "$repo" worktree add -q "$repo/.claude/worktrees/b" -b keep-floor-b
  local wg="$KF_T/wg-ceil"
  mkdir -p "$wg"
  printf '{"policy":{"workflowGuards":{"worktree_ceiling":true}}}\n' > "$wg/config.json"
  kf_run HIMMEL_CONFIG_DIR="$wg" HIMMEL_WORKTREE_CEILING=2 bash "$KF_REPO/scripts/lib/worktree-ceiling.sh" check --primary "$repo" > /dev/null 2> "$KF_T/wtc.err"
  rc=$?
  if [ "$rc" -eq 1 ] && grep -q 'worktree ceiling reached (2 live >= 2)' "$KF_T/wtc.err"; then kf_ok "K11 worktree-ceiling at the ceiling refuses"; else kf_bad "K11 worktree-ceiling at the ceiling refuses (rc=$rc $(head -c 200 "$KF_T/wtc.err"))"; fi
  kf_run HIMMEL_CONFIG_DIR="$wg" HIMMEL_WORKTREE_CEILING=3 bash "$KF_REPO/scripts/lib/worktree-ceiling.sh" check --primary "$repo" > /dev/null 2> "$KF_T/wtc.err"
  rc=$?
  if [ "$rc" -eq 0 ]; then kf_ok "K11 GREEN worktree-ceiling under the ceiling passes"; else kf_bad "K11 GREEN worktree-ceiling under the ceiling passes (rc=$rc $(head -c 200 "$KF_T/wtc.err"))"; fi
}

kf_prereq() {
  local missing=0 tool
  for tool in node bun jq git; do
    if ! command -v "$tool" > /dev/null 2>&1; then
      kf_bad "prerequisite $tool is not on PATH (the floor cannot be judged without it)"
      missing=1
    fi
  done
  return "$missing"
}

kf_group1_tagged() {
  kf_case_k4
  kf_case_k5
  kf_case_k6
}

kf_group1() {
  echo "== group 1: budget and egress (R10) =="
  kf_g1_router_banks
  kf_g1_router_egress
  kf_g1_t3_guard_control
  kf_g1_launch_preflight
  kf_g1_implementor_dispatch
  kf_g1_egress_hooks
  kf_g1_usage_preflight
  kf_g1_worktree_ceiling
  kf_group1_tagged
}

KF_G2_SUITES=(
  scripts/hooks/test-block-worker-write-fence.sh
  scripts/hooks/test-guard-t3-thread-tools.sh
  scripts/handover/chief-kit/test-headed-arm-worker.sh
  scripts/hooks/test-record-hook-integrity.sh
  scripts/hooks/test-hook-rewrite-integrity.sh
  scripts/hooks/test-wired-hooks-integrity-resolution.sh
  scripts/hooks/test-block-edit-live-settings.sh
  scripts/ci/test-check-flags.sh
  scripts/ci/test-impacted-selection.sh
  scripts/cr/test-blast-scope.sh
  scripts/cr/test-clear-cr-marker.sh
  scripts/cr/test-pr-check-env.sh
  scripts/hooks/test-block-write-into-main-checkout.sh
  scripts/hooks/test-block-write-into-main-checkout-matrix1.sh
  scripts/hooks/test-block-write-into-main-checkout-matrix2.sh
  scripts/hooks/test-block-write-into-main-checkout-matrix3.sh
  scripts/handover/test-merge-on-green.sh
  scripts/ci/test-ship-gate-Judge-and-settle.sh
)

kf_quarantined() { awk -F'\t' '!/^#/ && $2 == "quarantine" {print $1}' "$KF_REPO/scripts/ci/suite-tiers.tsv"; }

kf_matrix_uncovered_group2() {
  local matrix_manifest="$1" suite mode plan quarantined trust=0 tier="${SUITE_TIER_MODE:-}"
  quarantined=$(kf_quarantined) || return 1
  IFS= read -r mode < "$matrix_manifest" || return 1
  case "$mode" in 'mode full' | 'mode impacted') ;; *) return 1 ;; esac
  if grep -Fxq "tier pr" "$matrix_manifest"; then trust=1 tier=pr; fi
  plan=$(cd "$KF_REPO" && SUITE_TIER_MODE="$tier" bash scripts/ci/run-shell-tests.sh --list .) || return 1
  for suite in "${KF_G2_SUITES[@]}"; do
    if ! grep -Fxq "$suite" <<< "$quarantined" && grep -Fxq "[RUN ] $suite" <<< "$plan" &&
      { [ "$mode" != 'mode impacted' ] || [ "$trust" = 1 ] || grep -Fxq "suite $suite" "$matrix_manifest"; }; then
      continue
    fi
    printf '%s\n' "$suite"
  done
}

kf_passed_uncovered_group2() {
  local list="$1" suite line lines n=0 tree quarantined passed=""
  [ -n "${KEEP_FLOOR_PASSED_RUN:-}" ] && [ -f "$list" ] && [ ! -L "$list" ] && [ -r "$list" ] || return 1
  quarantined=$(kf_quarantined) || return 1
  tree=$(git_clean -C "$KF_REPO" rev-parse 'HEAD^{tree}') || return 1
  git_clean --no-optional-locks -C "$KF_REPO" diff --quiet HEAD -- || return 1
  case "$list" in */keep-floor-passed.*) ;; *) return 1 ;; esac
  lines=$(cat -- "$list" && echo .) || return 1
  while IFS= read -r line; do
    n=$((n + 1))
    case "$n:$line" in
      "1:run $KEEP_FLOOR_PASSED_RUN" | "2:tree $tree") ;;
      1:* | 2:*) return 1 ;;
      *:"suite "?*) passed="$passed${line#suite }"$'\n' ;;
      *) return 1 ;;
    esac
  done < <(printf '%s' "${lines%.}")
  [ -z "$line" ] || return 1
  [ "$n" -ge 2 ] || return 1
  for suite in "${KF_G2_SUITES[@]}"; do
    if ! grep -Fxq "$suite" <<< "$passed" || grep -Fxq "$suite" <<< "$quarantined"; then
      printf '%s\n' "$suite"
    fi
  done
}

kf_group2() {
  local suite jobs to covered how="" idx=0 running=0 head_pid head_idx i logdir missing=0 uncovered
  local -a qpid qidx torun=("${KF_G2_SUITES[@]}")
  echo "== group 2: the trust floor (R12) =="
  for suite in "${KF_G2_SUITES[@]}"; do
    if [ ! -f "$KF_REPO/$suite" ]; then
      kf_bad "group 2 suite $suite is missing (a renamed suite is replaced by its successor, never dropped)"
      missing=1
    fi
  done
  if grep -q '^  lanes-and-trust-suites:' "$KF_REPO/.github/workflows/ci.yml" 2> /dev/null; then
    kf_ok "group 2 the ci.yml lanes-and-trust-suites job exists"
  else
    kf_bad "group 2 the ci.yml lanes-and-trust-suites job is missing"
  fi
  [ "$missing" -eq 0 ] || return 0
  uncovered=""
  if [ "${KEEP_FLOOR_GROUP2:-run}" = names ]; then
    if [ -z "${KEEP_FLOOR_MANIFEST:-}" ] || uncovered="$(kf_matrix_uncovered_group2 "$KEEP_FLOOR_MANIFEST")"; then
      how=matrix
    fi
  elif [ -n "${KEEP_FLOOR_PASSED:-}" ] && uncovered="$(kf_passed_uncovered_group2 "$KEEP_FLOOR_PASSED")"; then
    how=passed
  fi
  if [ -n "$how" ]; then
    torun=()
    while IFS= read -r suite; do
      [ -z "$suite" ] || torun+=("$suite")
    done <<< "$uncovered"
    covered=$((${#KF_G2_SUITES[@]} - ${#torun[@]}))
    [ "${#torun[@]}" -ne 0 ] || covered="all $covered"
    if [ "$how" = passed ]; then
      kf_ok "group 2 $covered named suites passed earlier in this check (not run here)"
    elif [ "${#torun[@]}" -eq 0 ]; then
      kf_ok "group 2 $covered named suites exist (KEEP_FLOOR_GROUP2=names: not run)"
    else
      kf_ok "group 2 $covered named suites are covered by this run's CI matrix (not run here)"
    fi
    [ "${#torun[@]}" -ne 0 ] || return 0
  fi
  # shellcheck source=scripts/lib/timeout-bin.sh
  . "$KF_REPO/scripts/lib/timeout-bin.sh" 2> /dev/null || _TIMEOUT_BIN=""
  jobs="${KEEP_FLOOR_JOBS:-4}"
  case "$jobs" in '' | *[!0-9]* | 0) jobs=4 ;; esac
  to="${KEEP_FLOOR_SUITE_TIMEOUT:-1500}"
  logdir="$KF_T/group2"
  mkdir -p "$logdir"
  qpid=()
  qidx=()
  for suite in "${torun[@]}"; do
    idx=$((idx + 1))
    (
      cd "$KF_REPO" || exit 97
      if [ -n "${_TIMEOUT_BIN:-}" ]; then exec "$_TIMEOUT_BIN" -k 10 "$to" bash "$suite"; else exec bash "$suite"; fi
    ) > "$logdir/$idx.log" 2>&1 &
    qpid+=("$!")
    qidx+=("$idx")
    running=$((running + 1))
    if [ "$running" -ge "$jobs" ]; then
      head_pid="${qpid[0]}"
      head_idx="${qidx[0]}"
      qpid=("${qpid[@]:1}")
      qidx=("${qidx[@]:1}")
      running=$((running - 1))
      wait "$head_pid"
      echo "$?" > "$logdir/$head_idx.rc"
    fi
  done
  i=0
  while [ "$i" -lt "${#qpid[@]}" ]; do
    wait "${qpid[$i]}"
    echo "$?" > "$logdir/${qidx[$i]}.rc"
    i=$((i + 1))
  done
  idx=0
  for suite in "${torun[@]}"; do
    idx=$((idx + 1))
    if [ "$(cat "$logdir/$idx.rc" 2> /dev/null)" = 0 ]; then
      kf_ok "group 2 $suite"
    else
      kf_bad "group 2 $suite (rc=$(cat "$logdir/$idx.rc" 2> /dev/null); last lines: $(tail -n 8 "$logdir/$idx.log" | tr '\n' '|'))"
    fi
  done
}

kf_main() {
  local slice_file="${KEEP_FLOOR_SLICE_FILE:-$KF_HERE/keep-floor-slice}" groups="${KEEP_FLOOR_GROUPS:-1,2}" problem g
  kf_setup || exit 1
  if kf_prereq; then
    while IFS= read -r problem; do kf_bad "$problem"; done < <(kf_load_slices "$slice_file")
    kf_load_slices "$slice_file" > /dev/null
    for g in $(printf '%s' "$groups" | tr ',' ' '); do
      case "$g" in
        1) kf_group1 ;;
        2) kf_group2 ;;
        tagged) kf_group1_tagged ;;
        *) kf_bad "KEEP_FLOOR_GROUPS names an unknown group: $g" ;;
      esac
    done
  fi
  printf 'keep-floor: pass=%d fail=%d xfail=%d (landed slices:%s)\n' "$KF_PASSED" "$KF_FAILED" "$KF_XFAILED" "$KF_SLICES"
  [ "$KF_FAILED" -eq 0 ]
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  kf_main "$@"
  exit $?
fi
