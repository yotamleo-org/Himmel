#!/usr/bin/env bash
# billed-exempt: the API lane launcher, off unless HIMMEL_API_LANE=on; it sources llm-backend.sh for the account list only
# one-shot API-key launcher.
# Runs ONE print-mode call billed to the API credit of HIMMEL_API_ACCOUNT, with
# auth isolation, a roster check, the API bank gate and a reserve/settle ledger entry.
# Deliberately NOT native-auth-pin: this lane is the API-key exception, so it
# removes the other credential sources itself instead of pinning native auth.
#
# Usage: claude-api.sh -p [prompt] --model M --permission-mode default|plan|acceptEdits|dontAsk|auto \
#                      --max-budget-usd N [--output-format json] [--effort E]
#                      [--append-system-prompt-file F]  (no other flags)
# Env:   HIMMEL_API_LANE=on  HIMMEL_API_ACCOUNT=<letter of LLM_API_ACCOUNTS>|auto  [HIMMEL_API_KEY_ID=<roster id>]
#        ANTHROPIC_API_KEY, or else <state_dir>/key-<account>.env (mode 600); never printed, logged,
#        exported or passed on a command line. auto = the earliest-expiring grant with room for the budget,
#        allowed for HIMMEL_API_KIND=graphify, or a kind the role map maps, in the himmel repo.
#        [HIMMEL_API_TOOLS=<comma list>]  opt-in tool grant, a subset of Read,Edit,Write,Glob,Grep,Bash; unset/empty = tool-free (default)
#        [HIMMEL_API_KIND=<label>] run kind for the cache report (eval|judge|bulk|critic|graphify|cull|probe; a caller sets its own, default other)
#        [HIMMEL_API_CACHE_TTL=5m|1h] prompt-cache lifetime of the call (default 5m)
#        [HIMMEL_API_CALL_TIMEOUT_S=<seconds>] the launcher stops a call at this age, and the credit-state sweep releases a reservation older than it plus the five-second kill grace (default 3600)
#        [HIMMEL_API_BRANCH=<branch> HIMMEL_API_HEAD=<sha> HIMMEL_API_PR=<number>] the work the call belongs to; written to
#        the launch record so a cost can be joined to a PR by key (absent = empty / null)
#        [HIMMEL_API_FALLBACK=on] opts this caller into the subscription fallback below; unset or any other value is off (default off).
#        A judge or eval call also needs the station grant, and a critic call needs a chain ending in sub as well.
#        [HIMMEL_API_CHAIN=<letters>[,sub]] the user's own chain: the accounts named, tried in that order (a credit-exhausted or
#        rejected account moves the call to the next one), then the subscription only when the chain ends in sub. It replaces
#        HIMMEL_API_ACCOUNT for the call, so it names no repo gate; a chain of sub alone needs no API lane, account or key. An
#        explicit HIMMEL_API_FALLBACK=off wins over sub. Judge, critic and eval chains require the station grant for sub.
#        Unset = the behaviour above.
#        [HIMMEL_API_ALERT_CMD=<path>] test seam: the alert sender, run with TG_* in its env (default the Telegram
#        notification sender, scripts/telegram/session-status.ts)  [HIMMEL_API_ALERT_DIR=<dir>] rate-limit stamps
#        [HIMMEL_API_ALERT_ENV_ROOT=<dir>] test seam: the directory whose .env the alert reads its chat ids from
# OFF by default. Failure path (docs/internals/api-lane.md): a refusal (exit 2), a rejected account (exit 6)
#        or any other non-zero call exit still happens first, then sends ONE Telegram alert (kind, account, class,
#        exit code, one-line reason, never the key; one per kind and class per hour; never for the decision-525 auto
#        refusal, which only appends one line to <alert dir>/policy-refusals.jsonl and never falls back) as the monitor
#        kind api-lane-alert. A call-failed alert goes to the live T3 chief first, then to an armed
#        chief's inbox if no T3 route exists. An unconfirmed T3 send goes to the operator. An alert with no operator chat is a stderr line and one
#        <alert dir>/undelivered.jsonl row, never a stamp. Only with HIMMEL_API_FALLBACK=on does it then re-run the same prompt
#        once as a subscription `claude -p`: native auth (every API-key variable removed), the same model,
#        permission mode, tool grant and budget cap, --output-format json. The fallback runs only when the native
#        usage preflight says PROCEED, BANK-STALE or BANK-UNKNOWN; SKIPPED-BANK or SKIPPED-FLEET skips it and the
#        alert says so. The api lane itself refuses only on a real block, named in the alert: its own admission
#        limit or a live ledger lock; no credit reading, reset date or spend-cap estimate refuses unless the roster
#        sets enforce_budget (an exhaustion mark orders auto routing, and a success clears it). A prompt on stdin is kept in a mode-600 scratch file (removed on every exit) that the API call
#        reads and the fallback replays byte for byte; it is never printed, logged or put in an argv. A malformed request
#        never falls back. A call granted
#        Edit, Write or Bash falls back only from a refusal before any request (exit 2), never from a run that started
#        (exit 6 included), which may have half-done its edits. The fallback writes its own launch record row (lane sub-fallback).
# Exit: the call's own code; 2 a refusal before any request; 10 a managed fleet launch refused or not committed,
#       before any request; 6 the provider answered "Credit balance is too low" or
#       "Invalid API key" (the account is marked, and a looping caller stops instead of retrying it).
#       When the fallback ran, its own exit code replaces any of these.
set -u
case "${TMPDIR:-}" in ''|/*) ;; *) unset TMPDIR ;; esac

PROBE=0
[ "${HIMMEL_API_KIND:-}" != probe ] || [ -z "${HIMMEL_PROBE_RUN:-}" ] || PROBE=1
[ "$PROBE" = 0 ] || unset NODE_OPTIONS NODE_EXTRA_CA_CERTS NODE_TLS_REJECT_UNAUTHORIZED NODE_USE_ENV_PROXY

REPO="$(CDPATH='' builtin cd -- "$(builtin command -p dirname "${BASH_SOURCE[0]}")/../.." && builtin pwd -P)"
CLAUDE_BIN="${HIMMEL_API_CLAUDE_BIN:-claude}"
case "$CLAUDE_BIN" in /*) ;; */*) CLAUDE_BIN="$PWD/$CLAUDE_BIN" ;; esac
# shellcheck source=scripts/lib/llm-backend.sh
. "$REPO/scripts/lib/llm-backend.sh" || { echo "claude-api: cannot load scripts/lib/llm-backend.sh -- refusing" >&2; exit 2; }

# shellcheck source=scripts/lib/fleet-launch.sh
. "$REPO/scripts/lib/fleet-launch.sh" || exit 10
if ! fleet_launch_prepare "${FLEET_LAUNCH_DOC:-${WORKER_SESSION_DOC:-}}" \
    "${FLEET_LAUNCH_NAME:-${CADENCE_USAGE_WORKER:-api-managed}}" "${FLEET_LAUNCH_MANIFEST:-}" "" "" \
    "${FLEET_LAUNCH_ATTEMPT:-${WORKER_SESSION_ATTEMPT_ID:-}}"; then
  if [ "${FLEET_LAUNCH_MANAGED:-false}" = true ]; then
    fleet_launch_op finish >/dev/null || echo 'claude-api: managed attempt remains protected' >&2
  fi
  exit 10
fi

KEY="" STATE_DIR="" WORKER_SESSION_NAME="" OUT="" FB_OUT="" PROMPT_FILE="" NO_FB="" POLICY_REPO="" FAILING_OVER=0 STOPPED=0
CHAIN_ON=0 CHAIN_ACCTS="" CHAIN_SUB=0 CHAIN_SUB_ONLY=0
SCRATCH_CWD="" CALL_DIR=. STUB_WATCH=()
STATION_CHAIN=0 STATION_STRICT_REJECTION=0 STATION_CHAIN_REJECTED=0
KIND_SAFE="${HIMMEL_API_KIND:-other}"
case "$KIND_SAFE" in ""|*[!A-Za-z0-9._-]*) KIND_SAFE=other ;; esac
JOB_SAFE="${HIMMEL_API_JOB_ID:-}"
case "$JOB_SAFE" in *[!A-Za-z0-9._:-]*) JOB_SAFE="" ;; esac
R_BRANCH="$(printf '%s' "${HIMMEL_API_BRANCH:-}" | tr -d '\000-\037' | sed 's/\\/\\\\/g; s/"/\\"/g')"
R_HEAD=""
[[ "${HIMMEL_API_HEAD:-}" =~ ^[0-9A-Fa-f]{7,64}$ ]] && R_HEAD="$HIMMEL_API_HEAD"
R_PR=""
[[ "${HIMMEL_API_PR:-}" =~ ^[1-9][0-9]*$ ]] && R_PR="$HIMMEL_API_PR"

# shellcheck disable=SC2329 # invoked from the EXIT trap string below and before a fallback
release_slot() {
  [ "${FLEET_LAUNCH_MANAGED:-false}" != true ] || return 0
  [ -n "$WORKER_SESSION_NAME" ] || return 0
  # shellcheck source=scripts/lib/fleet-reservation-key.sh
  . "$REPO/scripts/lib/fleet-reservation-key.sh" 2>/dev/null || return 0
  local slots="${HIMMEL_FLEET_SLOTS:-${XDG_RUNTIME_DIR:-/tmp}/himmel-fleet-$(id -u)}" key dir
  for key in "$(fleet_reservation_key "$WORKER_SESSION_NAME")" "$(fleet_hash_key "$WORKER_SESSION_NAME")"; do
    dir="$slots/$key"
    [ "$(cat "$dir/pid" 2>/dev/null)" = "$$" ] && rm -rf "$dir"
  done
  return 0
}
call_dir_prepare() {
  local top p
  if [ -z "$ALLOWED_TOOLS" ]; then
    [ -n "$SCRATCH_CWD" ] || SCRATCH_CWD="$(if [ -n "${TMPDIR:-}" ]; then mktemp -d "$TMPDIR/claude-api-cwd.XXXXXX"; else unset TMPDIR; mktemp -d -t claude-api-cwd.XXXXXX; fi)" || { SCRATCH_CWD=""; return 1; } # prim-ok: the EXIT trap removes it, one prefix names the owner
    CALL_DIR="$SCRATCH_CWD"
  fi
  top="$(git -C "$CALL_DIR" rev-parse --show-toplevel 2>/dev/null)" || return 0
  for p in "$top/package.json" "$CALL_DIR/package.json"; do
    [ -e "$p" ] || [ -L "$p" ] || STUB_WATCH+=("$p")
  done
}
sweep_scrub_stubs() {
  local p
  for p in ${STUB_WATCH[@]+"${STUB_WATCH[@]}"}; do
    git -C "${p%/*}" ls-files --error-unmatch -- package.json >/dev/null 2>&1
    [ "$?" = 1 ] && [ -f "$p" ] && [ ! -L "$p" ] && [ ! -s "$p" ] && rm -f -- "$p"
  done
}
# shellcheck disable=SC2329  # invoked by EXIT
api_runtime_exit() {
  [ "${BASHPID:-$$}" = "$$" ] || return 0
  sweep_scrub_stubs
  [ -z "$SCRATCH_CWD" ] || rm -rf -- "$SCRATCH_CWD"
  rm -f "$OUT" "$FB_OUT" "$PROMPT_FILE" ${OUT:+"$OUT.timeout" "$OUT.settle"}
  if [ "${FLEET_LAUNCH_MANAGED:-false}" = true ]; then
    if [ "${_API_CALL_REAPED:-0}" = 1 ]; then
      fleet_launch_outcome complete || echo 'claude-api: terminal receipt remains unknown' >&2
    else fleet_launch_op finish >/dev/null || echo 'claude-api: managed attempt remains protected' >&2
    fi
    fleet_launch_release || echo 'claude-api: managed reservation remains protected' >&2
  else release_slot
  fi
}
trap api_runtime_exit EXIT

# A just-forked subshell still holds our traps, so end it with SIGKILL: https://www.gnu.org/software/bash/manual/bash.html#Signals
drop_timer() {
  [ -z "${1:-}" ] || { kill -KILL "$1" && wait "$1"; } 2>/dev/null
  return 0
}

redact() {
  local s="$1" v
  [ -z "$KEY" ] || s="${s//"$KEY"/[key]}"
  for v in ANTHROPIC_API_KEY $LLM_API_ORG_KEYS LQ_API_KEY; do
    [ -z "${!v:-}" ] || s="${s//"${!v}"/[key]}"
  done
  s="$(printf '%s' "$s" | sed -E 's/sk-ant-[A-Za-z0-9_-]+/[key]/g' | tr '\000-\037' ' ')"
  printf '%s' "${s:0:200}"
}

tell_chief() {
  local line="$1"
  [ -r "$REPO/scripts/lib/merge-block-alert.sh" ] || return 1
  (
    for v in $(compgen -e); do
      case "$v" in ANTHROPIC_*|LQ_API_*|CLAUDE_CODE_OAUTH_TOKEN) unset "$v" ;; esac
    done
    # shellcheck source=scripts/lib/merge-block-alert.sh
    . "$REPO/scripts/lib/merge-block-alert.sh" || exit 1
    local t3_rc=0
    chief_alert_t3 "[api-lane call-failed] $line" || t3_rc=$?
    case "$t3_rc" in 0) exit 0 ;; 1) exit 1 ;; esac
    [ "${HIMMEL_TEST_FIXTURE:-}" != 1 ] || [ -n "${BRIDGE_ROOT:-}" ] || exit 1
    root="${BRIDGE_ROOT:-${HOME:-/tmp}/.claude/handover/bridge}"
    guard_rc=0
    bash "$REPO/scripts/lib/test-run-guard" check --quiet api-lane-alert-route "$root" || guard_rc=$?
    [ "$guard_rc" != 77 ] || exit 1
    file=""
    now="$(date +%s)"; newest=-1
    for w in "$root"/consoles/*.md.wait; do
      [ -e "$w" ] || continue
      name="$(basename "$w" .md.wait)"
      f="$(_mba_chief_inbox_path "$root" "$name")" && [ -f "$f" ] || continue
      wait_line="$(head -n 1 "$w" 2>/dev/null)"
      case "$wait_line" in
        *" state=waiting"*|*" state=sampling"*) ;;
        *" state=exited"*) case "$wait_line" in *" exit=wake-"*) ;; *) continue ;; esac ;;
        *) continue ;;
      esac
      hb="$(printf '%s\n' "$wait_line" | sed -n 's/^hb=\([0-9][0-9]*\) .*/\1/p')"
      case "$hb" in ''|*[!0-9]*) continue ;; esac
      hb=$((10#$hb))
      [ "$hb" -le "$now" ] && [ $((now - hb)) -lt 1800 ] || continue
      if [ "$name" = "${HIMMEL_CONSOLE_NAME:-}" ]; then file="$f"; break; fi
      [ "$hb" -gt "$newest" ] || continue
      newest="$hb"; file="$f"
    done
    [ -n "$file" ] || exit 1
    _mba_append_if_exists "$file" "$(printf -- '- %s [api-lane call-failed] %s' "$(date +%H:%M)" "$line" | tr '\n' ' ')"
  ) </dev/null >/dev/null 2>&1
}

send_alert() {
  local class="$1" call_rc="$2" reason="$3" decision="$4" dir stamp account msg repo_name sent why="" undelivered
  dir="${HIMMEL_API_ALERT_DIR:-${HOME:-/tmp}/.himmel/state/api-lane-alerts}"
  stamp="$dir/$KIND_SAFE.$class"
  undelivered="$dir/undelivered.jsonl"
  mkdir -p "$dir" 2>/dev/null || return 0
  if [ -n "$(find "$stamp" -maxdepth 0 -mmin -60 2>/dev/null)" ]; then # gnu-ok: BSD find has -maxdepth/-mmin too
    echo "claude-api: alert: one already sent for $KIND_SAFE $class within the hour" >&2
    return 0
  fi
  account="?"
  { llm_backend_api_account_ok "${HIMMEL_API_ACCOUNT:-}" || [ "${HIMMEL_API_ACCOUNT:-}" = auto ]; } && account="$HIMMEL_API_ACCOUNT"
  msg="kind $KIND_SAFE, account $account, $class (exit $call_rc): $(redact "$reason"); fallback: $(redact "$decision")"
  repo_name="$(basename "$(git rev-parse --show-toplevel 2>/dev/null || pwd)")"
  case "$(printf '%s' "$repo_name" | tr '[:upper:]' '[:lower:]')" in
    *salus*) msg="An API lane alert ($class) in $repo_name: content redacted (salus)" ;;
  esac
  if [ "$class" = call-failed ] && tell_chief "$msg"; then
    touch "$stamp" 2>/dev/null
    echo "claude-api: alert: $class sent to the chief (kind $KIND_SAFE)" >&2
    return 0
  fi
  (
    for v in $(compgen -e); do
      case "$v" in ANTHROPIC_*|LQ_API_*|CLAUDE_CODE_OAUTH_TOKEN) unset "$v" ;; esac
    done
    export TG_REPO_NAME="$repo_name" TG_NOTIFICATION_TYPE="api-lane $class" TG_KIND=api-lane-alert TG_MESSAGE="$msg"
    [ -z "${HIMMEL_API_ALERT_CMD:-}" ] || exec "$HIMMEL_API_ALERT_CMD" notification
    # shellcheck source=scripts/lib/merge-block-alert.sh
    . "$REPO/scripts/lib/merge-block-alert.sh" || exit 76
    chat="$(_mba_operator_chat)" || chat=""
    [ -n "$chat" ] || exit 74
    # shellcheck source=../lib/resolve-bun.sh
    [ -n "${HOME:-}" ] && . "$REPO/scripts/lib/resolve-bun.sh" 2>/dev/null && prefer_bun_on_path
    command -v bun >/dev/null 2>&1 || exit 75
    _mba_send "$chat" "$msg" api-lane-alert || exit $?
    [ "${_MBA_REFUSED:-0}" != 1 ] || exit 73
  ) </dev/null >/dev/null 2>&1
  sent=$?
  case "$sent" in
    0) touch "$stamp" 2>/dev/null ;;
    73) why="the sender refused the send (a test fixture or a test on the station)" ;;
    74) why="no operator chat in access.json" ;;
    75) why="bun not on PATH" ;;
    76) why="the sender library did not load" ;;
    *) why="the sender exited $sent" ;;
  esac
  [ -n "$why" ] || return 0
  echo "claude-api: alert NOT delivered ($why): kind $KIND_SAFE, $class (exit $call_rc); recorded in $undelivered" >&2
  printf '{"ts":%s,"kind":"%s","class":"%s","rc":%s,"reason":"%s","why":"%s"}\n' "$(date +%s)" "$KIND_SAFE" "$class" "$call_rc" \
    "$(redact "$reason" | sed 's/\\/\\\\/g; s/"/\\"/g')" "$why" >>"$undelivered" 2>/dev/null ||
    echo "claude-api: warning: undelivered alert record not written" >&2
  return 0
}

graph_alert() {
  ( for v in $(compgen -e); do
      case "$v" in ANTHROPIC_*|LQ_API_*|CLAUDE_CODE_OAUTH_TOKEN) unset "$v" ;; esac
    done
    exec bash "$REPO/scripts/luna/cadence-alert.sh" "$@" ) </dev/null >/dev/null 2>&1
  return 0
}

sub_preflight() {
  env -u ANTHROPIC_API_KEY "${LLM_API_ORG_KEY_UNSET[@]}" -u LQ_API_KEY \
    -u CADENCE_USAGE_LAUNCH -u CADENCE_USAGE_CALLER_PID -u WORKER_SESSION_LANE \
    CADENCE_USAGE_LANE=native CADENCE_USAGE_WORKER="sub-fallback:$KIND_SAFE:${JOB_SAFE:-$$}" \
    bash "$REPO/scripts/lib/usage-preflight.sh" </dev/null | tail -n 1
}

launch_dir() {
  [ -z "$STATE_DIR" ] || { printf '%s' "$STATE_DIR"; return; }
  node -e 'const fs=require("fs"),p=require("path");try{const l=JSON.parse(fs.readFileSync(process.argv[1],"utf8")).ledger_path;if(typeof l==="string"&&p.isAbsolute(l))process.stdout.write(p.dirname(l))}catch{}' \
    "${HIMMEL_API_CREDIT_CONFIG:-${HOME:-/tmp}/.himmel/state/api-credit/config.json}" 2>/dev/null | grep . ||
    printf '%s' "${HOME:-/tmp}/.himmel/state/api-credit"
}

record_fallback() {
  local class="$1" api_rc="$2" rc="$3" outcome=sub-fallback sub_cost budget="" account="" dir
  [ "$rc" -eq 0 ] || outcome=sub-fallback-failed
  sub_cost="$(node "$REPO/scripts/api-lane/outcome.mjs" "$FB_OUT" 2>/dev/null)"
  [[ "$BUDGET" =~ ^[0-9]+(\.[0-9]+)?$ ]] && budget="$BUDGET"
  { llm_backend_api_account_ok "${HIMMEL_API_ACCOUNT:-}" || [ "${HIMMEL_API_ACCOUNT:-}" = auto ]; } && account="$HIMMEL_API_ACCOUNT"
  dir="$(launch_dir)"
  mkdir -p "$dir" 2>/dev/null
  printf '{"ts":"%s","job_id":"%s","account":"%s","lane":"sub-fallback","model":"%s","budget_usd":"%s","outcome":"%s","cost_usd":"","sub_cost_usd":"%s","rc":%s,"api_rc":%s,"api_class":"%s","kind":"%s","input_tokens":null,"cache_creation_tokens":null,"cache_read_tokens":null,"branch":"%s","head":"%s","pr":%s}\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$JOB_SAFE" "$account" "$MODEL" "$budget" "$outcome" "$sub_cost" "$rc" "$api_rc" \
    "$class" "$KIND_SAFE" "$R_BRANCH" "$R_HEAD" "${R_PR:-null}" \
    >>"$dir/launches.jsonl" 2>/dev/null || echo "claude-api: warning: fallback launch record not written" >&2
}

run_fallback() {
  local class="$1" api_rc="$2" fb_pid fb_rc
  FB_OUT="$(mktemp "${TMPDIR:-/tmp}/claude-api-fb.XXXXXX")" || { echo "claude-api: fallback: no scratch file" >&2; return 1; }
  fallback_child() {
    # shellcheck source=scripts/lib/native-auth-pin.sh
    { [ -r "$REPO/scripts/lib/native-auth-pin.sh" ] && . "$REPO/scripts/lib/native-auth-pin.sh"; } 2>/dev/null || exit 2
    local v pin_failed=""
    native_auth_pin_env || { pin_failed=1; exit 2; }
    native_auth_scrub_env
    unset HIMMEL_API_PROOF HIMMEL_API_PROOF_CHIEF HIMMEL_API_ALLOWANCE_READER
    if [[ -z "${!ANTHROPIC_*}${!anthropic_*}${!CLAUDE_CODE_USE_*}${!claude_code_use_*}${!LQ_API_*}${pin_failed}" ]]; then
      if [ -n "$KEY" ]; then
        for v in $(compgen -e); do [[ "${!v}" != *"$KEY"* ]] || exit 2; done
      fi
      KEY=""
      export CLAUDE_CODE_SUBPROCESS_ENV_SCRUB=1
      cd "$CALL_DIR" || exit 2
      exec "$CLAUDE_BIN" "${ARGS[@]}" --model "$MODEL" --permission-mode "$MODE" \
        "${TOOL_ARGS[@]}" --max-budget-usd "$BUDGET" --output-format json ${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"} >"$FB_OUT"
    else
      echo "claude-api: fallback refused: an API credential name survived the scrub" >&2
      exit 2
    fi
  }
  call_dir_prepare || { echo "claude-api: fallback: no scratch directory" >&2; return 1; }
  local unread_prompt_copy_fd=6 unread_caller_stdin_fd=0
  if [ -n "$PROMPT_FILE" ]; then fallback_child <&"$unread_prompt_copy_fd" 3<&- 6<&- &
  elif [ "$class" = refused ]; then fallback_child <&"$unread_caller_stdin_fd" 3<&- 6<&- &
  else fallback_child </dev/null 3<&- 6<&- & fi
  fb_pid=$!
  trap 'kill -TERM "$fb_pid" 2>/dev/null; wait "$fb_pid" 2>/dev/null; sweep_scrub_stubs; record_fallback "$class" "$api_rc" 143; exit 143' TERM INT HUP
  wait "$fb_pid"
  fb_rc=$?
  trap '' TERM INT HUP
  sweep_scrub_stubs
  record_fallback "$class" "$api_rc" "$fb_rc"
  cat "$FB_OUT"
  exit "$fb_rc"
}

fail_over() {
  local rc="$1" class="$2" reason="$3" decision token="" run=0
  [ "${FLEET_LAUNCH_MANAGED:-false}" != true ] || return 0
  [ "$PROBE" = 0 ] || return 0
  [ "$FAILING_OVER" = 0 ] || return 0
  FAILING_OVER=1
  if [ "$class" = refused-policy ]; then
    local dir repo_json
    dir="${HIMMEL_API_ALERT_DIR:-${HOME:-/tmp}/.himmel/state/api-lane-alerts}"
    repo_json="$(printf '%s' "${POLICY_REPO:-none}" | tr -d '\000-\037' | sed 's/\\/\\\\/g; s/"/\\"/g')"
    { mkdir -p "$dir" && printf '{"ts":%s,"kind":"%s","repo":"%s","job_id":"%s","branch":"%s","head":"%s"}\n' \
      "$(date +%s)" "$KIND_SAFE" "$repo_json" "$JOB_SAFE" "$R_BRANCH" "$R_HEAD" >>"$dir/policy-refusals.jsonl"; } 2>/dev/null ||
      echo "claude-api: warning: policy refusal record not written" >&2
    echo "claude-api: policy refusal: this call was not sent, and no alert or fallback follows. Name an account ($LLM_API_ACCOUNTS_TEXT) instead of auto" >&2
    return 0
  fi
  [ "$class" != refused-role-map ] || return 0
  if [ -z "${HIMMEL_API_FALLBACK:-}" ]; then
    decision="off (HIMMEL_API_FALLBACK unset: default off)"
  elif [ "$HIMMEL_API_FALLBACK" = off ]; then
    decision="off (HIMMEL_API_FALLBACK=off)"
    [ "$CHAIN_ON" != 1 ] || decision="off (HIMMEL_API_CHAIN allows no subscription step)"
  elif [ "$HIMMEL_API_FALLBACK" != on ]; then
    decision="off (HIMMEL_API_FALLBACK=$HIMMEL_API_FALLBACK is not on)"
  elif [ "$KIND_SAFE" = critic ] && [ "$STATION_CHAIN" = 0 ]; then
    decision="not run: a critic call never runs on the subscription"
  elif [ -n "$NO_FB" ]; then
    decision="not run: $NO_FB"
  elif [ "$STATION_CHAIN" = 1 ] && [ "$CHAIN_SUB_ONLY" = 0 ] && [ "$STATION_CHAIN_REJECTED" = 0 ]; then
    decision="not run: the configured accounts did not all return provider refusals"
  elif [ "$class" != refused ] && [[ ",$ALLOWED_TOOLS," =~ ,(Edit|Write|Bash), ]]; then
    decision="not run: the call could change files ($ALLOWED_TOOLS), so a run that started is never replayed"
  elif [ "$STATION_CHAIN" = 0 ] && { [ "$KIND_SAFE" = judge ] || [ "$KIND_SAFE" = eval ]; } && ! station_granted; then
    decision="not run: kind $KIND_SAFE takes the subscription only with the station grant (api_lane.judge_subscription_fallback_ok)"
  else
    token="$(sub_preflight)"
    case "$token" in
      PROCEED|BANK-STALE|BANK-UNKNOWN) run=1; decision="running on the subscription (preflight $token)" ;;
      *) decision="skipped: the subscription preflight said ${token:-nothing}" ;;
    esac
  fi
  [ "$STOPPED" = 0 ] || { echo "claude-api: stopped by its caller during the failure path; no alert, no fallback" >&2; return 0; }
  if [ "$CHAIN_SUB_ONLY" = 1 ]; then
    echo "claude-api: alert: none sent, a chain of sub alone is the user's own choice" >&2
  elif [ "$class" = refused ] && [ "$KIND_SAFE" != eval ]; then
    echo "claude-api: alert: none sent, a refusal alerts for HIMMEL_API_KIND=eval only (kind $KIND_SAFE)" >&2
  else
    send_alert "$class" "$rc" "$reason" "$decision"
  fi
  echo "claude-api: fallback: $decision" >&2
  [ "$run" = 1 ] || return 0
  [ "$STOPPED" = 0 ] || { echo "claude-api: stopped by its caller; the fallback was not run" >&2; return 0; }
  release_slot
  run_fallback "$class" "$rc"
}

refuse() { echo "claude-api: refused: $*" >&2; fail_over 2 refused "$*"; exit 2; }
refuse_policy() { echo "claude-api: refused: $*" >&2; fail_over 2 refused-policy "$*"; exit 2; }

PRINT=0 MODE="" MODEL="" BUDGET="" FORMAT="" PARSE_ERR="" HAS_PROMPT=0 HAS_EFFORT=0 HAS_APPEND_SYS_FILE=0
ARGS=()
ORIG_ARGS=("$@")
while [ "$#" -gt 0 ] && [ -z "$PARSE_ERR" ]; do
  a="$1"; shift
  case "$a" in @*) PARSE_ERR="an @argsfile argument is not allowed on the api lane"; continue ;; esac
  case "$a" in
    -p|--print) PRINT=1; ARGS+=("$a"); continue ;;
    --) PARSE_ERR="the -- argument terminator would turn the enforced options into positionals"; continue ;;
    --permission-mode|--model|--max-budget-usd|--output-format|--effort|--append-system-prompt-file)
      [ "$#" -gt 0 ] || { PARSE_ERR="$a needs a value"; continue; }
      val="$1"; shift ;;
    --permission-mode=*|--model=*|--max-budget-usd=*|--output-format=*|--effort=*|--append-system-prompt-file=*)
      val="${a#*=}"; a="${a%%=*}" ;;
    -*) PARSE_ERR="flag ${a%%=*} is not allowed on the api lane"; continue ;;
    *) ARGS+=("$a"); HAS_PROMPT=1; continue ;;
  esac
  case "$a" in
    --permission-mode) case "$val" in
                         default|plan|acceptEdits|dontAsk|auto) MODE="$val" ;;
                         *) PARSE_ERR="permission mode is not on the api lane allowlist (default, plan, acceptEdits, dontAsk, auto; bypassPermissions is never allowed)" ;;
                       esac ;;
    --model) case "$val" in ""|-*) PARSE_ERR="--model needs a value not starting with a dash"; continue ;; esac
             MODEL="$val" ;;
    --max-budget-usd) BUDGET="$val" ;;
    --output-format) FORMAT="$val" ;;
    --effort) case "$val" in ""|-*|*[!A-Za-z0-9._-]*) PARSE_ERR="--effort needs a value of [A-Za-z0-9._-] not starting with a dash"; continue ;; esac
              ARGS+=(--effort "$val"); HAS_EFFORT=1 ;;
    --append-system-prompt-file)
              { [[ "$val" != -* ]] && [ -f "$val" ] && [ -r "$val" ]; } || { PARSE_ERR="--append-system-prompt-file needs a readable regular file not starting with a dash"; continue; }
              [[ "$val" == /* ]] || val="$PWD/$val"
              ARGS+=(--append-system-prompt-file "$val"); HAS_APPEND_SYS_FILE=1 ;;
  esac
done
if [ -z "$PARSE_ERR" ]; then
  if [ "$PRINT" != 1 ]; then PARSE_ERR="only -p/--print runs are allowed"
  elif [ -z "$MODE" ]; then PARSE_ERR="--permission-mode is required"
  elif [ -z "$MODEL" ]; then PARSE_ERR="--model is required"
  elif [[ "$MODEL" == *[!A-Za-z0-9._:/@-]* ]]; then PARSE_ERR="--model has characters outside [A-Za-z0-9._:/@-]"
  elif [ -z "$BUDGET" ]; then PARSE_ERR="--max-budget-usd is required"
  else case "$FORMAT" in ""|json) ;; *) PARSE_ERR="--output-format must be json" ;; esac
  fi
  [ -n "$PARSE_ERR" ] || GATE_MSG="$(bash "$REPO/scripts/api-lane/model-gate.sh" "$MODEL" 2>&1)" || PARSE_ERR="${GATE_MSG:-cannot verify --model $MODEL: model-gate.sh failed}"
fi

GRANT_CEILING="Read,Edit,Write,Glob,Grep,Bash"
ALLOWED_TOOLS="" GRANT_ERR=""
if [ -n "${HIMMEL_API_TOOLS:-}" ]; then
  case "$HIMMEL_API_TOOLS" in ,*|*,|*,,*) GRANT_ERR="HIMMEL_API_TOOLS has an empty entry" ;; esac
  IFS=, read -ra WANT <<< "$HIMMEL_API_TOOLS"
  for t in "${WANT[@]}"; do
    [ -z "$GRANT_ERR" ] || break
    case ",$GRANT_CEILING," in *",$t,"*) ;; *) GRANT_ERR="HIMMEL_API_TOOLS may only name tools from the grant ceiling ($GRANT_CEILING)"; break ;; esac
    ALLOWED_TOOLS="${ALLOWED_TOOLS:+$ALLOWED_TOOLS,}$t"
  done
fi
TOOL_ARGS=(--tools "$ALLOWED_TOOLS")
EXTRA_ARGS=(--exclude-dynamic-system-prompt-sections --strict-mcp-config)
[ -z "$ALLOWED_TOOLS" ] || TOOL_ARGS+=(--allowedTools "$ALLOWED_TOOLS")

unset HIMMEL_API_SNAPSHOT_OPTIONAL

BAD_REQ="$PARSE_ERR$GRANT_ERR"
case "${HIMMEL_API_KIND:-other}" in *[!A-Za-z0-9._-]*) BAD_REQ=1 ;; esac
case "${HIMMEL_API_CACHE_TTL:-5m}" in 5m|1h) ;; *) BAD_REQ=1 ;; esac
case "${HIMMEL_API_JOB_ID:-x}" in *[!A-Za-z0-9._:-]*) BAD_REQ=1 ;; esac
[ -z "$BAD_REQ" ] || NO_FB="the request itself was refused"

refuse_allowance() { echo "claude-api: refused-allowance: $*" >&2; exit 2; }
default_roster() {
  local home
  [ -n "${HIMMEL_API_CREDIT_CONFIG:-}" ] || return 0
  home="$(node -e 'process.stdout.write(require("os").userInfo().homedir)')" || return 0
  [ "$HIMMEL_API_CREDIT_CONFIG" -ef "$home/.himmel/state/api-credit/config.json" ] && return 0
  node -e '
    const fs = require("fs"), path = require("path");
    const real = (p) => { try { return fs.realpathSync(p); } catch { return path.resolve(p); } };
    try {
      const ledger = JSON.parse(fs.readFileSync(process.argv[1], "utf8")).ledger_path;
      if (typeof ledger !== "string" || ledger === "") process.exit(0);
      process.exit(real(path.dirname(path.resolve(ledger))) === real(process.argv[2]) ? 0 : 1);
    } catch { process.exit(0); }
  ' "$HIMMEL_API_CREDIT_CONFIG" "$home/.himmel/state/api-credit"
}
read_allowance() {
  local out="$1" pid i=0 common reader
  common="$(env -u GIT_DIR -u GIT_COMMON_DIR -u GIT_WORK_TREE -u GIT_CEILING_DIRECTORIES git -C "$REPO" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || common="$REPO/.git"
  reader=(node "$(dirname "$common")/scripts/jira/dist/index.js")
  [ -z "${HIMMEL_API_ALLOWANCE_READER:-}" ] || default_roster || reader=("$HIMMEL_API_ALLOWANCE_READER")
  env -u ANTHROPIC_API_KEY -u HIMMEL_API_PROOF "${reader[@]}" release allowance-status --version "$PROOF_VERSION" --json >"$out" 2>/dev/null </dev/null &
  pid=$!
  while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 150 ]; do sleep 0.1; i=$((i + 1)); done
  if kill -0 "$pid" 2>/dev/null; then kill -KILL "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; return 124; fi
  wait "$pid"
}

PROOF="${HIMMEL_API_PROOF:-}" PROOF_VERSION="" PROOF_KEY="" PROOF_USD="" PROOF_PROOFS="" PROOF_ANCHOR="" PROOF_CHAIN="" PROOF_JOB=""
if [ -n "$PROOF" ]; then
  [[ "$PROOF" =~ ^([A-Za-z0-9][A-Za-z0-9_.-]{0,63}):([A-Z][A-Z0-9]+-[1-9][0-9]*)$ ]] ||
    refuse_allowance "allowance-bad-tag: HIMMEL_API_PROOF must be <version>:<TICKET-KEY>"
  PROOF_VERSION="${BASH_REMATCH[1]}" PROOF_KEY="${BASH_REMATCH[2]}"
  _allow_out="$(mktemp -t claude-api-allow.XXXXXX)" || refuse_allowance "allowance-reader-failed: no scratch file"
  _allow_rc=0
  read_allowance "$_allow_out" || _allow_rc=$?
  _allow_info="$(node -e '
    const r = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
    const line = (k, v) => console.log(k + "=" + String(v).replace(/[\r\n]/g, " "));
    line("state", r.state);
    line("seam", r.seam_moved === true ? 1 : 0);
    if (r.state === "unreadable") line("why", r.why);
    if (r.state === "valid") {
      line("usd", r.usd); line("proofs", r.proofs.join(","));
      line("rows", r.anchor.rows); line("last", r.anchor.last);
      line("chain", Array.isArray(r.anchor.chain) ? r.anchor.chain.join(",") : "");
    }
  ' "$_allow_out" 2>/dev/null)" || _allow_info=""
  rm -f "$_allow_out"
  [ "$_allow_rc" = 0 ] && [ -n "$_allow_info" ] || refuse_allowance "allowance-reader-failed: allowance-status ${_allow_rc:+exit $_allow_rc}, or its answer was not readable"
  _allow_state="" _allow_why="" _allow_seam=0 _allow_rows="" _allow_last="" _allow_chain=""
  while IFS='=' read -r k v; do
    case "$k" in
      state) _allow_state="$v" ;; why) _allow_why="$v" ;; seam) _allow_seam="$v" ;;
      usd) PROOF_USD="$v" ;; proofs) PROOF_PROOFS="$v" ;; rows) _allow_rows="$v" ;; last) _allow_last="$v" ;; chain) _allow_chain="$v" ;;
    esac
  done <<EOF
$_allow_info
EOF
  case "$_allow_state" in
    valid) ;;
    absent) refuse_allowance "no-allowance: no signed allowance row for $PROOF_VERSION is readable on this host" ;;
    *) refuse_allowance "allowance-unreadable: ${_allow_why:-the signed chain did not verify}" ;;
  esac
  [ -n "$PROOF_USD" ] && [ -n "$PROOF_PROOFS" ] && [[ "$_allow_rows" =~ ^[1-9][0-9]*$ ]] && [ -n "$_allow_last" ] ||
    refuse_allowance "allowance-reader-failed: the allowance answer is incomplete"
  _allow_commas="${_allow_chain//[^,]/}"
  [[ "$_allow_chain" =~ ^[0-9a-f]{64}(,[0-9a-f]{64})*$ ]] && [ "$_allow_rows" -le 2000 ] && [ "${#_allow_commas}" = "$((_allow_rows - 1))" ] ||
    refuse_allowance "allowance-reader-failed: the allowance answer carries no chain digest for each of its $_allow_rows rows"
  PROOF_ANCHOR="$_allow_rows:$_allow_last" PROOF_CHAIN="$_allow_chain"
  [ -z "${ANTHROPIC_API_KEY:-}" ] || refuse_allowance "allowance-caller-key: a proof call draws the roster key of the account the ledger books; a caller ANTHROPIC_API_KEY is refused"
  if [ "$_allow_seam" = 1 ] && default_roster; then
    refuse_allowance "allowance-seam-moved: the release state or key seam moved while the credit roster is the default one"
  fi
  _job_base="${HIMMEL_API_JOB_ID:-api-$(date +%s)-$$}"
  case "$_job_base" in ""|*[!A-Za-z0-9._:-]*) refuse_allowance "allowance-job-id: the job id has characters outside [A-Za-z0-9._:-]" ;; esac
  case "$_job_base" in "proof:$PROOF_VERSION:$PROOF_KEY:"*) PROOF_JOB="$_job_base" ;; *) PROOF_JOB="proof:$PROOF_VERSION:$PROOF_KEY:$_job_base" ;; esac
  [ "${#PROOF_JOB}" -le 128 ] || refuse_allowance "allowance-job-id: the proof job id is over 128 characters"
fi

CHAIN_ERR=""
station_node() {
  local node_bin
  for node_bin in /usr/local/bin/node /usr/bin/node /opt/homebrew/bin/node; do
    [ -f "$node_bin" ] && [ -x "$node_bin" ] || continue
    /usr/bin/env -i "$node_bin" "$@"
    return $?
  done
  return 127
}
station_granted() {
  station_node --input-type=module -e '
    import { pathToFileURL } from "node:url";
    const { stationOwnerGranted } = await import(pathToFileURL(process.argv[1]));
    process.exitCode = stationOwnerGranted() === true ? 0 : 1;
  ' "$REPO/scripts/api-lane/station-fallback.mjs" </dev/null >/dev/null 2>&1
}

if [ -n "${HIMMEL_API_CHAIN:-}" ]; then
  case "$HIMMEL_API_CHAIN" in *[!A-Za-z,]*) CHAIN_ERR="may hold only letters and commas" ;; ,*|*,|*,,*) CHAIN_ERR="has an empty entry" ;; esac
  IFS=, read -ra _chain_parts <<< "$HIMMEL_API_CHAIN"
  for _t in ${_chain_parts[@]+"${_chain_parts[@]}"}; do
    [ -z "$CHAIN_ERR" ] || break
    if [ "$CHAIN_SUB" = 1 ]; then CHAIN_ERR="has an entry after sub, which must be last"
    elif [ "$_t" = sub ]; then CHAIN_SUB=1
    elif llm_backend_api_account_ok "$_t" && [[ ",$CHAIN_ACCTS," != *",$_t,"* ]]; then CHAIN_ACCTS="${CHAIN_ACCTS:+$CHAIN_ACCTS,}$_t"
    else CHAIN_ERR="must list each of $LLM_API_ACCOUNTS_TEXT at most once, then optionally sub"
    fi
  done
  if [ -n "$CHAIN_ERR" ]; then NO_FB="the request itself was refused"; refuse "HIMMEL_API_CHAIN $CHAIN_ERR"; fi
  if [ "$CHAIN_SUB" = 1 ]; then
    case "$KIND_SAFE" in judge|critic|eval)
      if station_granted; then
        STATION_CHAIN=1 STATION_STRICT_REJECTION=1
      else
        NO_FB="the request itself was refused"
        refuse "HIMMEL_API_CHAIN names sub, which a $KIND_SAFE call never takes"
      fi ;;
    esac
  fi
  CHAIN_ON=1
  if [ "${HIMMEL_API_FALLBACK:-}" = off ]; then
    [ -n "$CHAIN_ACCTS" ] || { NO_FB="the request itself was refused"; refuse "HIMMEL_API_FALLBACK=off forbids the subscription, which HIMMEL_API_CHAIN names alone"; }
    CHAIN_SUB=0 STATION_CHAIN=0
  fi
  if [ "$CHAIN_SUB" = 1 ]; then HIMMEL_API_FALLBACK=on; else HIMMEL_API_FALLBACK=off; fi
  [ -n "$CHAIN_ACCTS" ] || CHAIN_SUB_ONLY=1
  HIMMEL_API_ACCOUNT=auto
  export HIMMEL_API_ACCOUNT
fi

if [ "$CHAIN_SUB_ONLY" = 1 ]; then
  [ -z "$BAD_REQ" ] || refuse "${PARSE_ERR:-${GRANT_ERR:-HIMMEL_API_KIND, HIMMEL_API_CACHE_TTL or HIMMEL_API_JOB_ID is malformed}}"
  echo "claude-api: HIMMEL_API_CHAIN is sub alone: no API account is tried" >&2
  fail_over 2 refused "HIMMEL_API_CHAIN is sub alone"
  refuse "HIMMEL_API_CHAIN is sub alone and the subscription did not run"
fi

account_local_refusal() {
  local a="$1" r k v key_id="" sdir="" kf
  r="$(HIMMEL_API_ACCOUNT="$a" node "$REPO/scripts/api-lane/roster.mjs")" || { echo "roster: ${r#reason=}"; return 0; }
  while IFS='=' read -r k v; do
    case "$k" in key_id) key_id="$v" ;; state_dir) sdir="$v" ;; esac
  done <<EOF
$r
EOF
  [ -n "$key_id" ] || { echo "roster has no key_id for account $a"; return 0; }
  kf="$sdir/key-$a.env"
  [ -f "$kf" ] || { echo "no key file for account $a"; return 0; }
  [ -n "$(find "$kf" -maxdepth 0 -perm 600 -user "$(id -u)")" ] || { echo "key file for account $a must be mode 600 and owned by you"; return 0; } # gnu-ok: BSD find has -maxdepth/-perm/-user too
  [ -n "$(sed -n 's/^ANTHROPIC_API_KEY=//p' "$kf" | head -n 1)" ] || { echo "key file for account $a has no ANTHROPIC_API_KEY line"; return 0; }
  [ -z "${HIMMEL_API_KEY_ID:-}" ] || [ "$HIMMEL_API_KEY_ID" = "$key_id" ] || { echo "key id does not match account $a"; return 0; }
  return 1
}

chain_all_local_refused() {
  local l
  for l in ${1//,/ }; do account_local_refusal "$l" >/dev/null || return 1; done
  return 0
}

chain_pick() {
  local list="$1" strict="${2:-}" l p marked="" why
  for l in ${list//,/ }; do
    if why="$(account_local_refusal "$l")"; then echo "claude-api: chain account $l skipped: $why" >&2; continue; fi
    p="$(node "$REPO/scripts/lib/api-credit-state.mjs" pick --usd "$BUDGET" --only "$l" 2>/dev/null)"
    case "$p" in *'"verdict":"PROCEED"'*) ;; *) continue ;; esac
    if [ "$STATION_CHAIN" = 1 ]; then printf '%s' "$p"; return 0; fi
    case "$p" in *'"exhausted_at"'*) [ -n "$marked" ] || marked="$p"; continue ;; esac
    printf '%s' "$p"; return 0
  done
  [ "$strict" != strict ] && [ -n "$marked" ] || return 1
  printf '%s' "$marked"
}

[ "${HIMMEL_API_LANE:-}" = "on" ] || { NO_FB="${NO_FB:-api lane is off}"; refuse "api lane is OFF (set HIMMEL_API_LANE=on)"; }
llm_backend_api_account_ok "${HIMMEL_API_ACCOUNT:-}" || [ "${HIMMEL_API_ACCOUNT:-}" = auto ] ||
  refuse "HIMMEL_API_ACCOUNT must be $LLM_API_ACCOUNTS_TEXT (or auto)"
[ "$HIMMEL_API_ACCOUNT" != auto ] || [ -z "${ANTHROPIC_API_KEY:-}" ] ||
  { [ "$CHAIN_ON" != 1 ] || NO_FB="a caller key cannot follow a chain"; refuse "auto routing reads the per-account key files; a caller ANTHROPIC_API_KEY cannot follow the pick"; }

for v in CLAUDE_CODE_USE_BEDROCK CLAUDE_CODE_USE_VERTEX CLAUDE_CODE_USE_FOUNDRY; do
  [ -z "${!v:-}" ] || refuse "conflicting provider flag $v"
done
[ -z "${ANTHROPIC_AUTH_TOKEN:-}" ] || refuse "conflicting provider ANTHROPIC_AUTH_TOKEN"
case "${HIMMEL_CLAUDE_LANE:-}" in ""|native) ;; *) refuse "conflicting lane HIMMEL_CLAUDE_LANE=$HIMMEL_CLAUDE_LANE" ;; esac

[ -z "$PARSE_ERR" ] || refuse "$PARSE_ERR"

if [ "$PROBE" = 1 ]; then
  NO_FB="a probe never falls back or rotates"
  { [ "$HIMMEL_API_ACCOUNT" != auto ] && [ "$CHAIN_ON" = 0 ] && [ "${HIMMEL_API_FALLBACK:-off}" = off ]; } ||
    refuse "a probe names one account: no auto, chain or fallback"
  [ -z "${HIMMEL_API_TOOLS:-}" ] || refuse "a probe is tool-free"
  [ "$HAS_EFFORT$HAS_APPEND_SYS_FILE" = 00 ] || refuse "a probe takes no --effort or --append-system-prompt-file"
  case "$MODEL" in haiku|claude-haiku-5-5) ;; *) refuse "a probe runs haiku only" ;; esac
  [ "$FORMAT" = json ] || refuse "a probe needs --output-format json"
  awk -v b="$BUDGET" 'BEGIN { exit !(b ~ /^[0-9]+([.][0-9]+)?$/ && b + 0 > 0 && b + 0 <= 0.02) }' ||
    refuse "a probe budget is at most 0.020"
fi

KIND="${HIMMEL_API_KIND:-other}"
case "$KIND" in ""|*[!A-Za-z0-9._-]*) refuse "HIMMEL_API_KIND has characters outside [A-Za-z0-9._-]" ;; esac
ROLE_ACCTS=""
if [ "$CHAIN_ON" = 1 ]; then
  ROLE_ACCTS="$CHAIN_ACCTS"
elif [ "$HIMMEL_API_ACCOUNT" = auto ]; then
  _walk_rc=0
  ROLE_ACCTS="$(node "$REPO/scripts/lib/api-roles.mjs" walk "$KIND")" || _walk_rc=$?
  _walk_what="$KIND"; [ "$KIND" != graphify ] || _walk_what="graph"
  if [ "$_walk_rc" -eq 3 ]; then
    echo "claude-api: refused: $_walk_what role map broken (${ROLE_ACCTS#refuse }); fix or remove roles.json" >&2
    fail_over 2 refused-role-map "$_walk_what role map broken"; exit 2
  fi
  if [ "$_walk_rc" -ne 0 ] || ! llm_backend_api_account_list_ok "$ROLE_ACCTS"; then
    echo "claude-api: refused: the $_walk_what walk cannot be read (api-roles.mjs walk $KIND exit $_walk_rc)" >&2
    fail_over 2 refused-role-map "$_walk_what walk unreadable"; exit 2
  fi
fi
if [ "$HIMMEL_API_ACCOUNT" = auto ] && [ "$CHAIN_ON" != 1 ]; then
  _auto_here="${HIMMEL_API_AUTO_REPO_DIR:-$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)}"
  _auto_own="$(git -C "$REPO" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)"
  [ -n "$_auto_own" ] && [ "$_auto_here" = "$_auto_own" ] ||
    { POLICY_REPO="${_auto_here:-none}"; refuse_policy "auto routing is for the himmel repo only (kind $KIND, repo ${_auto_here:-none}); name HIMMEL_API_ACCOUNT=$LLM_API_ACCOUNTS_TEXT"; }
fi
CACHE_TTL="${HIMMEL_API_CACHE_TTL:-5m}"
case "$CACHE_TTL" in 5m|1h) ;; *) refuse "HIMMEL_API_CACHE_TTL must be 5m or 1h" ;; esac

AUTO_ROUTED=0 ROTATED="" PICK=""
if [ "$STATION_CHAIN" = 0 ] && [ "$HIMMEL_API_ACCOUNT" = auto ] && llm_backend_api_account_list_ok "${HIMMEL_API_ROTATE_TRIED:-}"; then
  ROTATED="$HIMMEL_API_ROTATE_TRIED"
  ROLE_ACCTS="$(printf '%s' "${ROLE_ACCTS:-${LLM_API_ACCOUNTS// /,}}" | tr ',' '\n' | grep -vxF -e "${ROTATED//,/$'\n'}" | paste -sd, -)"
  [ -n "$ROLE_ACCTS" ] || refuse "auto routing: every account was already tried for this call ($ROTATED)"
fi
if [ "$HIMMEL_API_ACCOUNT" = auto ]; then
  AUTO_ROUTED=1 REQ_ACCOUNT="$HIMMEL_API_ACCOUNT"
  if [ "$CHAIN_ON" = 1 ]; then
    PICK="$(chain_pick "$ROLE_ACCTS")" || PICK="the chain has no account with room"
    case "$PICK" in *'"verdict":"PROCEED"'*) ;; *) ! chain_all_local_refused "$ROLE_ACCTS" || STATION_CHAIN_REJECTED=1 ;; esac
  else PICK="$(node "$REPO/scripts/lib/api-credit-state.mjs" pick --usd "$BUDGET" ${ROLE_ACCTS:+--only "$ROLE_ACCTS"})"
  fi
  case "$PICK" in *'"verdict":"PROCEED"'*) ;; *) refuse "auto routing: no account has room for the budget ($PICK)" ;; esac
  export HIMMEL_API_SNAPSHOT_OPTIONAL=1
  case "$PICK" in *'"over_estimate":true'*)
    echo "claude-api: WARN: our own spend estimate has no room left on either account; the call goes on and the API's credit answer decides" >&2 ;;
  esac
  HIMMEL_API_ACCOUNT="$(printf '%s' "$PICK" | llm_backend_pick_account)"
  [ -n "$HIMMEL_API_ACCOUNT" ] || refuse "auto routing returned no account"
fi

ROSTER="$(node "$REPO/scripts/api-lane/roster.mjs")" || refuse "roster: ${ROSTER#reason=}"
ROSTER_KEY="" ROSTER_ORG="" ROSTER_CYCLE="" ENFORCED=""
while IFS='=' read -r k v; do
  case "$k" in
    key_id) ROSTER_KEY="$v" ;; organization_id) ROSTER_ORG="$v" ;;
    cycle_id) ROSTER_CYCLE="$v" ;; state_dir) STATE_DIR="$v" ;; enforce_budget) ENFORCED="$v" ;;
  esac
done <<EOF
$ROSTER
EOF
[ -n "$ROSTER_KEY" ] || refuse "roster has no key_id for account $HIMMEL_API_ACCOUNT"
case "$AUTO_ROUTED:$PICK" in 1:*'"snapshot_stale":true'*)
  if [ "$ENFORCED" = true ]; then
    echo "claude-api: WARN: no fresh credit reading; the local limit is the hard stop: a call past it is refused before it reaches the API" >&2
  else
    echo "claude-api: WARN: no fresh credit reading; our own estimate blocks no call, the per-call budget bounds this one and the credit answer from the API is the hard stop" >&2
  fi ;;
esac

KEY="${ANTHROPIC_API_KEY:-}"
if [ -n "$KEY" ]; then
  [ -n "${HIMMEL_API_KEY_ID:-}" ] || refuse "HIMMEL_API_KEY_ID is absent"
else
  KEY_FILE="$STATE_DIR/key-$HIMMEL_API_ACCOUNT.env"
  [ -f "$KEY_FILE" ] || refuse "no ANTHROPIC_API_KEY and no key file for account $HIMMEL_API_ACCOUNT"
  [ -n "$(find "$KEY_FILE" -maxdepth 0 -perm 600 -user "$(id -u)")" ] || # gnu-ok: BSD find has -maxdepth/-perm/-user too
    refuse "key file for account $HIMMEL_API_ACCOUNT must be mode 600 and owned by you"
  KEY="$(sed -n 's/^ANTHROPIC_API_KEY=//p' "$KEY_FILE" | head -n 1)"
  [ -n "$KEY" ] || refuse "key file for account $HIMMEL_API_ACCOUNT has no ANTHROPIC_API_KEY line"
fi
[ -z "${HIMMEL_API_KEY_ID:-}" ] || [ "$HIMMEL_API_KEY_ID" = "$ROSTER_KEY" ] ||
  refuse "key id does not match account $HIMMEL_API_ACCOUNT ($(llm_backend_key_tail "$KEY"))"

JOB_ID="${PROOF_JOB:-${HIMMEL_API_JOB_ID:-api-$(date +%s)-$$}}"
case "$JOB_ID" in ""|*[!A-Za-z0-9._:-]*) refuse "job id has characters outside [A-Za-z0-9._:-]" ;; esac
JOB_SAFE="$JOB_ID"
WORKER_SESSION_NAME="claude-api:$JOB_ID"
if [ "${FLEET_LAUNCH_MANAGED:-false}" = true ]; then
  WORKER_SESSION_NAME="$FLEET_LAUNCH_NAME"
fi
BANK_VERDICT="$(env -u CLAUDE_CODE_OAUTH_TOKEN -u ANTHROPIC_API_KEY "${LLM_API_ORG_KEY_UNSET[@]}" \
  CADENCE_USAGE_LANE=api CADENCE_USAGE_LAUNCH=1 WORKER_SESSION_LANE=api \
  CADENCE_USAGE_WORKER="$WORKER_SESSION_NAME" CADENCE_USAGE_CALLER_PID="$$" \
  bash "$REPO/scripts/lib/usage-preflight.sh")" || {
  echo "claude-api: the api bank gate exited $? before a verdict" >&2
  refuse "api bank gate said BANK-UNKNOWN"
}
case "$BANK_VERDICT" in
  PROCEED) ;;
  SKIPPED-FLEET) refuse "api bank gate said SKIPPED-FLEET: the api lane is at its own admission limit" ;;
  BANK-UNKNOWN|BANK-STALE|SKIPPED-BANK)
    if [ "$ENFORCED" = true ]; then echo "claude-api: note: the api bank gate said $BANK_VERDICT; the local limit decides before the call reaches the API" >&2
    else echo "claude-api: note: the api bank gate said $BANK_VERDICT; an unknown, stale or estimated balance is not a block" >&2; fi ;;
  *) echo "claude-api: the api bank gate printed no known verdict" >&2; refuse "api bank gate said BANK-UNKNOWN" ;;
esac

[ -z "$GRANT_ERR" ] || refuse "$GRANT_ERR"

SESSION_UNSET=()
for v in $(compgen -e); do
  case "$v" in CLAUDECODE|AI_AGENT|CLAUDE_PID|CLAUDE_EFFORT|CLAUDE_JOB_DIR|CLAUDE_CODE_*) SESSION_UNSET+=(-u "$v") ;; esac
done

OUT="$(mktemp "${TMPDIR:-/tmp}/claude-api-out.XXXXXX")" || refuse "no scratch file"
call_dir_prepare || refuse "no scratch directory"

CALL_TIMEOUT_S="${HIMMEL_API_CALL_TIMEOUT_S:-3600}"
[[ "$CALL_TIMEOUT_S" =~ ^[1-9][0-9]{0,8}$ ]] || CALL_TIMEOUT_S=3600
if [ "$HAS_PROMPT" != 1 ]; then
  [ ! -t 0 ] || { NO_FB="there is no prompt to keep"; refuse "the prompt must be an argument or piped on stdin; stdin is a terminal"; }
  trap 'kill "${READ_PID:-}" 2>/dev/null; drop_timer "${READ_WD:-}"; exit 143' TERM INT HUP
  PROMPT_FILE="$(mktemp "${TMPDIR:-/tmp}/claude-api-prompt.XXXXXX")" || { PROMPT_FILE=""; refuse "no scratch file"; }
  chmod 600 "$PROMPT_FILE"
  # shellcheck disable=SC2094 # the write and read handles on one file are the point
  exec 4>"$PROMPT_FILE" 5<"$PROMPT_FILE" 3<"$PROMPT_FILE" 6<"$PROMPT_FILE" || { NO_FB="the prompt could not be kept"; refuse "could not open the stdin prompt scratch file"; }
  head -c 8388609 <&0 >&4 3<&- 4<&- 5<&- 6<&- &
  READ_PID=$!
  ( end=$((SECONDS + CALL_TIMEOUT_S + 1))
    while kill -0 "$READ_PID" 2>/dev/null && [ "$SECONDS" -lt "$end" ]; do sleep 1 >/dev/null 2>&1; done
    [ "$SECONDS" -lt "$end" ] || kill "$READ_PID" 2>/dev/null ) 3<&- 4<&- 5<&- 6<&- &
  READ_WD=$!
  wait "$READ_PID" || { drop_timer "$READ_WD"; NO_FB="the prompt could not be kept"
    refuse "could not buffer the stdin prompt (read failed or stdin stayed open for ${CALL_TIMEOUT_S}s)"; }
  drop_timer "$READ_WD"
  trap - TERM INT HUP
  exec 4>&-
  [ "$(wc -c <&5)" -le 8388608 ] || { NO_FB="the prompt could not be kept"; refuse "the stdin prompt is over 8 MiB"; }
  exec 5<&-
else
  { exec 3<&0; } 2>/dev/null || exec 3</dev/null
fi

immune() { ( trap '' TERM INT HUP; exec "$@" ); }
ended_by_signal() { case "$1" in 129|130|143) return 0 ;; esac; return 1; }
ask() {
  local _var="$1" _try _text _rc
  shift
  for _try in 1 2 3 4 5; do
    _text="$(trap '' TERM INT HUP; "$@")"; _rc=$?
    ended_by_signal "$_rc" || break
    [ -z "$_text" ] || { _rc=0; break; }
  done
  printf -v "$_var" '%s' "$_text"
  return "$_rc"
}

state() { immune node "$REPO/scripts/lib/api-credit-state.mjs" "$@"; }
if [ "$PROBE" = 1 ]; then
  ANTHROPIC_API_KEY="$KEY" node "$REPO/scripts/verify/llm-health-budget.mjs" preflight --provider anthropic </dev/null 3<&- 6<&- ||
    refuse "the probe preflight failed; nothing was sent"
fi
RESERVE_ARGS=(--id "$JOB_ID" --usd "$BUDGET")
[ -z "$PROOF" ] || RESERVE_ARGS+=(--proof "$PROOF" --allowance-usd "$PROOF_USD" --allowance-proofs "$PROOF_PROOFS" --allowance-anchor "$PROOF_ANCHOR" --allowance-chain "$PROOF_CHAIN")
RESERVED="$(state reserve "${RESERVE_ARGS[@]}")"
case "$RESERVED" in *'"verdict":"PROCEED"'*) ;; *)
  [ -z "$PROOF" ] || refuse_allowance "reservation refused: $(printf '%s' "$RESERVED" | sed -n 's/.*"reason":"\([^"]*\)".*/\1/p'): $RESERVED"
  refuse "reservation refused: $(printf '%s' "$RESERVED" | sed -n 's/.*"reason":"\([^"]*\)".*/\1/p'): $RESERVED" ;;
esac

CALL_PID=""
WATCHDOG_PID=""
DEAD_SETTLED=0
settle_job() {
  local _try rc
  for _try in 1 2 3 4 5; do
    state settle --id "$JOB_ID" --usd "$1" --completion verified >"$OUT.settle"; rc=$?
    SETTLED=""
    read -r SETTLED <"$OUT.settle" || true
    ended_by_signal "$rc" || break
    [ -z "$SETTLED" ] || { rc=0; break; }
  done
  return "$rc"
}
# shellcheck disable=SC2329 # invoked from the signal trap below and from the failed-call branch
settle_dead() {
  [ "$DEAD_SETTLED" = 0 ] || return 0
  DEAD_SETTLED=1
  if [ "$PROBE" = 1 ]; then state unknown --id "$JOB_ID" >/dev/null 2>&1; return; fi
  settle_job "${1:-0.000000}" 2>/dev/null || state unknown --id "$JOB_ID" >/dev/null 2>&1
  case "$SETTLED" in
    *'"reason":"settled"'* | *'"reason":"reservation-overrun"'*) ;;
    *) LEDGER_SETTLE=refused
       echo "claude-api: warning: the ledger refused the settle ($SETTLED); only the launch row has the cost" >&2 ;;
  esac
}
# shellcheck disable=SC2329 # invoked from settle_failure
mark_capped() {
  case "$SETTLED" in *'"reason":"settled"'*) mark_over "$COST"; [ -z "$OVER" ] || LEDGER_SETTLE=capped ;; esac
}
# shellcheck disable=SC2329 # invoked from stop_call
descendants() {
  local c
  for c in $(pgrep -P "$1" 2>/dev/null); do descendants "$c"; echo "$c"; done
}
# shellcheck disable=SC2329 # invoked from the signal trap and the watchdog below
stop_call() {
  local i=0 all p
  [ -n "$CALL_PID" ] || return 1
  all="$(descendants "$CALL_PID") $CALL_PID"
  # shellcheck disable=SC2086 # a list of pids
  kill -TERM $all 2>/dev/null
  while [ "$i" -lt 50 ]; do
    for p in $all; do kill -0 "$p" 2>/dev/null && break; p=""; done
    [ -n "$p" ] || break
    sleep 0.1; i=$((i + 1))
  done
  # shellcheck disable=SC2086
  kill -KILL $all 2>/dev/null
  wait "$CALL_PID" 2>/dev/null
  i=0
  while [ "$i" -lt 20 ]; do
    for p in $all; do kill -0 "$p" 2>/dev/null && break; p=""; done
    [ -n "$p" ] || return 0
    sleep 0.1; i=$((i + 1))
  done
  return 1
}
SESSION_ID="" CALL_START="" SID_ARGS=() SIGNALLED=0 COST_SOURCE=none LEDGER_SETTLE="" SETTLED="" RESULT_LOST=0
TR_USD="" OVER="" TR_UNPRICED=0 TR_SERVER=0 TR_MALFORMED=0 TR_UNREADABLE=0 RES_SUBTYPE="-" RES_COST="" REJECTED="" REPORTED_USD="" OUTCOME="" RC=0 SOURCE="" U_IN="" U_CREATE="" U_READ=""
positive_usd() { case "${1:-}" in *[1-9]*) return 0 ;; esac; return 1; }
usd_to_micro() {
  local part=""
  case "$2" in *.*) part="${2#*.}" ;; esac
  part="${part}000000"
  printf -v "$1" '%d' "$((10#${2%%.*} * 1000000 + 10#${part:0:6}))"
}
micro_to_usd() { printf -v "$1" '%d.%06d' "$(($2 / 1000000))" "$(($2 % 1000000))"; }
mark_over() {
  local cost max
  usd_to_micro cost "$1"; usd_to_micro max "$BUDGET"; OVER=""
  [ "$cost" -le "$max" ] || micro_to_usd OVER "$((cost - max))"
}
cap_cost() {
  local figure
  mark_over "$1"
  if [ -n "$OVER" ]; then usd_to_micro figure "$BUDGET"; else usd_to_micro figure "$1"; fi
  micro_to_usd COST "$figure"
}
json_str() { if [ -n "$2" ]; then printf -v "$1" '"%s"' "$2"; else printf -v "$1" null; fi; }
price_transcript() {
  local json parsed
  TR_USD="" TR_UNPRICED=0 TR_SERVER=0 TR_MALFORMED=0 TR_UNREADABLE=0 COST_SOURCE=none
  [ "$PROBE" = 0 ] && [ -n "$SESSION_ID" ] && [ -n "$CALL_START" ] || return 0
  ask json node "$REPO/scripts/lanes/model-price.mjs" transcripts "${CLAUDE_CONFIG_DIR:-${HOME:-}/.claude}/projects" \
    --session "$SESSION_ID" --since "$CALL_START" --format json 2>/dev/null || { COST_SOURCE=pricer-error; return 0; }
  ask parsed node -e '
    try {
      const o = JSON.parse(process.argv[1]);
      if (!/^\d+\.\d{6}$/.test(o.usd) || ![o.calls, o.unpriced_calls, o.server_tool_calls, o.malformed_calls, o.unreadable_lines].every(Number.isSafeInteger)) process.exit(1);
      console.log([o.usd, o.calls, o.unpriced_calls, o.server_tool_calls, o.malformed_calls, o.unreadable_lines].join(" "));
    } catch { process.exit(1); }' "$json" 2>/dev/null || { COST_SOURCE=pricer-error; return 0; }
  local usd calls left_out
  read -r usd calls TR_UNPRICED TR_SERVER TR_MALFORMED TR_UNREADABLE <<EOF
$parsed
EOF
  left_out=$((TR_UNPRICED + TR_MALFORMED + TR_UNREADABLE))
  if [ "${calls:-0}" -gt 0 ]; then
    COST_SOURCE=transcript TR_USD="$usd"
    [ "$left_out" -eq 0 ] || COST_SOURCE=partial
  elif [ "$left_out" -gt 0 ]; then COST_SOURCE=unpriced
  fi
}
settle_failure() {
  price_transcript
  local verified=""
  if positive_usd "$COST"; then verified=1 REPORTED_USD="$COST" COST_SOURCE=reported
  elif positive_usd "$RES_COST"; then REPORTED_USD="$RES_COST" COST_SOURCE=reported
  fi
  case "$JOB_ID" in proof:*) LEDGER_SETTLE=base; COST="${COST:-0.000000}"; settle_dead "$COST"; return ;; esac
  if [ -n "$verified" ]; then :
  elif [ -n "$REPORTED_USD" ]; then cap_cost "$REPORTED_USD"
  elif [ -n "$TR_USD" ]; then cap_cost "$TR_USD"
  else COST="${COST:-0.000000}"
  fi
  settle_dead "$COST"
  [ -z "$verified" ] || mark_capped
}
read_result() {
  local line verified
  ask line node -e '
    try {
      const r = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
      const s = typeof r?.subtype === "string" && /^[a-z_]{1,64}$/.test(r.subtype) ? r.subtype : "-";
      const c = Number.isFinite(r?.total_cost_usd) && r.total_cost_usd >= 0 ? r.total_cost_usd.toFixed(6) : "-";
      console.log(s, c, r?.type === "result" && r.is_error === false);
    } catch { console.log("- - false"); }' "$OUT" 2>/dev/null ||
    { line="- - false"; [ -n "$COST" ] || RESULT_LOST=1; }
  read -r RES_SUBTYPE RES_COST verified <<<"$line"
  [ "$RES_COST" != - ] || RES_COST=""
  if [ "$RESULT_LOST" = 1 ] && [ -n "$RES_COST" ] && [ "$verified" = true ]; then
    COST="$RES_COST" RESULT_LOST=0
  fi
}
write_record() {
  local reason row ts j_session j_reported j_transcript j_over j_settle re='.*"source":"([^"]*)"'
  [ "$RESULT_LOST" = 0 ] || COST_SOURCE=unread
  json_str j_session "$SESSION_ID"; json_str j_reported "$REPORTED_USD"; json_str j_transcript "$TR_USD"
  json_str j_over "$OVER"; json_str j_settle "$LEDGER_SETTLE"
  [[ "$RESERVED" =~ $re ]] && SOURCE="${BASH_REMATCH[1]}"
  ask ts date -u +%Y-%m-%dT%H:%M:%SZ
  read -r U_IN U_CREATE U_READ < <(immune node "$REPO/scripts/api-lane/usage.mjs" "$OUT" 2>/dev/null) || true
  if [ "$SIGNALLED" = 1 ]; then reason=signal
  elif [ "$REJECTED" = exhausted ] || [ "$REJECTED" = key_invalid ]; then reason="$REJECTED"
  elif [ -e "$OUT.timeout" ]; then reason="timeout"
  elif [ "$RES_SUBTYPE" = error_max_budget_usd ]; then reason=budget
  elif [ "$RC" -eq 0 ] && [ "$COST_SOURCE" != reported ]; then reason=no-cost
  elif [ "$RC" -eq 0 ]; then reason=ok
  else reason=error
  fi
  printf -v row '{"ts":"%s","job_id":"%s","account":"%s","organization_id":"%s","key_id":"%s","cycle_id":"%s","model":"%s","budget_usd":"%s","source":"%s","outcome":"%s","cost_usd":"%s","rc":%s,"kind":"%s","cache_ttl":"%s","input_tokens":%s,"cache_creation_tokens":%s,"cache_read_tokens":%s,"branch":"%s","head":"%s","pr":%s,"stop_reason":"%s","cost_source":"%s","session_id":%s,"reported_usd":%s,"transcript_usd":%s,"over_reservation_usd":%s,"unpriced_calls":%s,"malformed_calls":%s,"unreadable_lines":%s,"server_tool_calls":%s,"ledger_settle":%s}' \
    "$ts" "$JOB_ID" "$HIMMEL_API_ACCOUNT" "$ROSTER_ORG" "$ROSTER_KEY" \
    "$ROSTER_CYCLE" "$MODEL" "$BUDGET" "$SOURCE" "$OUTCOME" "$COST" "$RC" "$KIND" "$CACHE_TTL" \
    "${U_IN:-null}" "${U_CREATE:-null}" "${U_READ:-null}" "$R_BRANCH" "$R_HEAD" "${R_PR:-null}" \
    "$reason" "$COST_SOURCE" "$j_session" "$j_reported" "$j_transcript" \
    "$j_over" "$TR_UNPRICED" "$TR_MALFORMED" "$TR_UNREADABLE" "$TR_SERVER" "$j_settle"
  { printf '%s\n' "$row" >>"$STATE_DIR/launches.jsonl"; } 2>/dev/null || echo "claude-api: warning: launch record not written" >&2
}
# shellcheck disable=SC2329 # invoked from the signal trap below
on_signal() {
  trap '' TERM INT HUP
  drop_timer "$WATCHDOG_PID"
  if stop_call; then _API_CALL_REAPED=1; fi
  sweep_scrub_stubs
  if [ "$PROBE" = 0 ] && [ "$DEAD_SETTLED" = 0 ] && [ -n "$CALL_PID" ]; then
    SIGNALLED=1 RC=143 OUTCOME=failed COST=""
    read_result
    settle_failure
    write_record
  else settle_dead
  fi
  exit 143
}
trap on_signal TERM INT HUP

CADENCE_USAGE_LANE=api fleet_launch_commit || { NO_FB=1; exit 10; }
if [ "$PROBE" = 0 ]; then
  SESSION_ID="$(cat /proc/sys/kernel/random/uuid 2>/dev/null || uuidgen 2>/dev/null || node -p 'require("node:crypto").randomUUID()')"
  SESSION_ID="$(printf '%s' "$SESSION_ID" | tr 'A-F' 'a-f')"
  [[ "$SESSION_ID" =~ ^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$ ]] || SESSION_ID=""
  [ -z "$SESSION_ID" ] || SID_ARGS=(--session-id "$SESSION_ID")
fi
CALL_START="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
LAUNCH_CMD=("$CLAUDE_BIN")
WATCHDOG_S="$CALL_TIMEOUT_S"
if [ "$PROBE" = 1 ]; then
  LAUNCH_CMD=(node "$REPO/scripts/verify/llm-health-budget.mjs" claude-probe --job "$JOB_ID" -- "$CLAUDE_BIN")
  [ "$WATCHDOG_S" -le 30 ] || WATCHDOG_S=30
  WATCHDOG_S=$((WATCHDOG_S + 10))
fi
( cd "$CALL_DIR" && ANTHROPIC_API_KEY="$KEY" exec env -u CLAUDE_CODE_OAUTH_TOKEN -u ANTHROPIC_PROFILE -u ANTHROPIC_FEDERATION_RULE_ID \
  -u FLEET_LAUNCH_ATTEMPT -u FLEET_LAUNCH_DOC -u FLEET_LAUNCH_NAME -u FLEET_LAUNCH_MANIFEST -u FLEET_LAUNCH_WORKER_INTENT -u FLEET_LAUNCH_LANE \
  -u ANTHROPIC_ORGANIZATION_ID -u ANTHROPIC_AUTH_TOKEN -u HIMMEL_API_LANE -u HIMMEL_API_KEY_ID \
  "${LLM_API_ORG_KEY_UNSET[@]}" -u HIMMEL_DOTENV_FILE -u HIMMEL_API_SNAPSHOT_OPTIONAL \
  -u LQ_API_KEY -u LQ_API_ACCOUNT -u LQ_API_KEY_ID -u LQ_API_LANE -u HIMMEL_API_KIND -u HIMMEL_API_CACHE_TTL \
  -u HIMMEL_API_BRANCH -u HIMMEL_API_HEAD -u HIMMEL_API_PR -u HIMMEL_API_PROOF -u HIMMEL_API_PROOF_CHIEF -u HIMMEL_API_ALLOWANCE_READER \
  -u HIMMEL_API_FALLBACK -u HIMMEL_API_CHAIN -u HIMMEL_API_ALERT_CMD -u HIMMEL_API_ALERT_DIR -u HIMMEL_API_ALERT_ENV_ROOT \
  ${SESSION_UNSET[@]+"${SESSION_UNSET[@]}"} \
  ANTHROPIC_BASE_URL=https://api.anthropic.com CLAUDE_CODE_SUBPROCESS_ENV_SCRUB=1 CLAUDE_CODE_PROMPT_CACHE_TTL="$CACHE_TTL" \
  "${LAUNCH_CMD[@]}" "${ARGS[@]}" --model "$MODEL" --permission-mode "$MODE" \
  "${TOOL_ARGS[@]}" --max-budget-usd "$BUDGET" --output-format json ${SID_ARGS[@]+"${SID_ARGS[@]}"} ${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"} ) >"$OUT" <&3 3<&- 6<&- &
CALL_PID=$!
( end=$((SECONDS + WATCHDOG_S + 1))
  while [ "$SECONDS" -lt "$end" ]; do sleep 1 >/dev/null 2>&1; done
  : >"$OUT.timeout"; stop_call ) 3<&- 6<&- &
WATCHDOG_PID=$!
wait "$CALL_PID"
RC=$?
_API_CALL_REAPED=1
drop_timer "$WATCHDOG_PID"
trap 'STOPPED=1' TERM INT HUP
sweep_scrub_stubs

ask COST node "$REPO/scripts/api-lane/outcome.mjs" "$OUT" || RESULT_LOST=1
read_result
if [ "$RC" -eq 0 ] && [ -n "$COST" ]; then
  DEAD_SETTLED=1
  settle_job "$COST" || true
  case "$SETTLED" in
    *'"reason":"settled"'*) OUTCOME=settled; mark_capped ;;
    *'"reason":"reservation-overrun"'*) OUTCOME=overrun; echo "claude-api: warning: cost exceeded the reservation; ledger flagged" >&2 ;;
    *) echo "claude-api: warning: settle failed ($SETTLED); keeping the reservation as unknown" >&2
       state unknown --id "$JOB_ID" >/dev/null; OUTCOME=unknown LEDGER_SETTLE=refused ;;
  esac
  [ "$PROBE" = 0 ] || [ "$OUTCOME" = settled ] || { : >"$OUT"; RC=1; }
  REPORTED_USD="$COST" COST_SOURCE=reported
elif [ "$RC" -ne 0 ]; then
  if [ "$PROBE" = 1 ]; then COST="${COST:-0.000000}"; settle_dead "$COST"
  else settle_failure
  fi
  OUTCOME=failed
else
  state unknown --id "$JOB_ID" >/dev/null; OUTCOME=unknown
  [ "$PROBE" = 0 ] || { : >"$OUT"; RC=1; echo "claude-api: the probe result carried no cost; refusing it" >&2; }
  price_transcript
  LEDGER_SETTLE=base
  [ -z "$TR_USD" ] || cap_cost "$TR_USD"
fi

if [ -n "$PROOF" ]; then
  echo "claude-api: proof spend: $(immune node "$REPO/scripts/lib/api-credit-state.mjs" proof-status --version "$PROOF_VERSION" --allowance-usd "$PROOF_USD" 2>&1)" >&2
fi

EXIT_RC="$RC"
# shellcheck disable=SC2329 # invoked through ask below
provider_rejection() {
  immune node -e 'try{const r=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));const t=r&&r.is_error===true&&typeof r.result==="string"?r.result.toLowerCase():"";if(t.includes("credit balance is too low"))console.log("exhausted");else if(t.includes("invalid api key"))console.log("key_invalid")}catch{}' "$OUT" 2>/dev/null
}
station_provider_rejection() {
  station_node -e '
    try {
      const r = JSON.parse(require("node:fs").readFileSync(process.argv[1], "utf8"));
      if (r?.type !== "result" || r.is_error !== true || typeof r.result !== "string") process.exit(1);
      const apiError = r.result.match(/^api error: (400|401)(?:\s*[-:])?\s+([\s\S]+)$/i);
      const status = apiError?.[1];
      let message = apiError?.[2] ?? r.result;
      if (apiError && message.startsWith("{")) message = JSON.parse(message)?.error?.message;
      if (typeof message !== "string") process.exit(1);
      if ((!status || status === "400") && /^(?:your )?credit balance is too low\b/i.test(message)) {
        console.log("exhausted");
        process.exit(0);
      }
      if ((!status || status === "401") && /^invalid (?:api key|x-api-key)(?:[.!]?$| · fix external api key$)/i.test(message)) {
        console.log("key_invalid");
        process.exit(0);
      }
    } catch {}
    process.exit(1);
  ' "$OUT" </dev/null 2>/dev/null
}
REJECTED=""
if [ "$RC" -ne 0 ]; then
  if [ "$STATION_STRICT_REJECTION" = 1 ]; then ask REJECTED station_provider_rejection || REJECTED=""
  else ask REJECTED provider_rejection || REJECTED=""; fi
fi
WHAT=""
if [ -n "$REJECTED" ]; then
  OUTCOME="$REJECTED"; EXIT_RC=6
  case "$REJECTED" in exhausted) WHAT="credit exhausted" ;; *) WHAT="API key rejected ($(llm_backend_key_tail "$KEY"))" ;; esac
  if state exhausted >/dev/null 2>&1; then
    echo "claude-api: account $HIMMEL_API_ACCOUNT $WHAT; auto routing rotates to another account" >&2
  else
    echo "claude-api: account $HIMMEL_API_ACCOUNT $WHAT, but the marker was not saved; the next auto call may pick it again" >&2
  fi
fi
if [ "$REJECTED" = key_invalid ]; then
  state key-rejected >/dev/null 2>&1 || echo "claude-api: account $HIMMEL_API_ACCOUNT API key rejected, but the key-rejected mark was not saved" >&2
  [ "$KIND" != graphify ] || graph_alert fail "graph-key-$HIMMEL_API_ACCOUNT" "account $HIMMEL_API_ACCOUNT API key rejected" \
    "$STATE_DIR/launches.jsonl" "the provider answered invalid api key" \
    "rotate ~/.himmel/state/api-credit/key-$HIMMEL_API_ACCOUNT.env, or remove $HIMMEL_API_ACCOUNT from the route or the graphify role"
elif [ "$RC" -eq 0 ] && [ "$(state key-ok 2>/dev/null)" = cleared ]; then
  graph_alert clear "graph-key-$HIMMEL_API_ACCOUNT"
fi
[ "$RC" -ne 0 ] || state clear-exhausted >/dev/null 2>&1 || true

write_record

first_request_refused() {
  immune node -e 'try{const r=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));const u=r.usage||{};process.exit(r.is_error===true&&r.num_turns===1&&r.total_cost_usd===0&&u.input_tokens===0&&u.output_tokens===0?0:1)}catch{process.exit(1)}' "$OUT" 2>/dev/null
}
rotation_allowed() {
  { [ "$REJECTED" = exhausted ] || { [ "$CHAIN_ON" = 1 ] && [ -n "$REJECTED" ]; }; } && [ "$AUTO_ROUTED" = 1 ] && [ "$STOPPED" = 0 ] && [ -z "$NO_FB" ] &&
    { ! [[ ",$ALLOWED_TOOLS," =~ ,(Edit|Write|Bash), ]] || first_request_refused; } && { [ "$HAS_PROMPT" = 1 ] || [ -n "$PROMPT_FILE" ]; }
}
run_rotated_child() {
  local chain="$1" tried="$2" job_suffix="$3" fallback="${4:-${HIMMEL_API_FALLBACK:-}}" rot_pid rc
  release_slot
  rotate_child() {
    exec env -u ANTHROPIC_API_KEY HIMMEL_API_ACCOUNT="$REQ_ACCOUNT" HIMMEL_API_CHAIN="$chain" \
      HIMMEL_API_FALLBACK="$fallback" HIMMEL_API_ROTATE_TRIED="$tried" HIMMEL_API_JOB_ID="$JOB_ID.r$job_suffix" \
      bash "$REPO/scripts/api-lane/claude-api.sh" "${ORIG_ARGS[@]}"
  }
  if [ -n "$PROMPT_FILE" ]; then rotate_child <"$PROMPT_FILE" 3<&- 6<&- &
  else rotate_child </dev/null 3<&- 6<&- & fi
  rot_pid=$!
  trap 'kill -TERM "$rot_pid" 2>/dev/null; wait "$rot_pid" 2>/dev/null; exit 143' TERM INT HUP
  wait "$rot_pid"
  rc=$?
  trap 'STOPPED=1' TERM INT HUP
  return "$rc"
}

station_chain_after_rejection() {
  local account rc tried="$HIMMEL_API_ACCOUNT" all_rejected=1
  local rest="${ROLE_ACCTS#*"$HIMMEL_API_ACCOUNT"}"
  local -a accounts
  local before="${ROLE_ACCTS%%"$HIMMEL_API_ACCOUNT"*}"
  for account in ${before//,/ }; do account_local_refusal "$account" >/dev/null || all_rejected=0; done
  IFS=, read -ra accounts <<< "${rest#,}"
  for account in ${accounts[@]+"${accounts[@]}"}; do
    [ "$STOPPED" = 0 ] || exit 143
    if ! chain_pick "$account" >/dev/null; then
      account_local_refusal "$account" >/dev/null || all_rejected=0
      continue
    fi
    run_rotated_child "$account,sub" "" "${#tried}" off >"$OUT"
    rc=$?
    if [ "$rc" -ne 6 ] || ! station_provider_rejection >/dev/null; then
      cat "$OUT"
      exit "$rc"
    fi
    [[ ! ",$ALLOWED_TOOLS," =~ ,(Edit|Write|Bash), ]] || first_request_refused || { cat "$OUT"; exit "$rc"; }
    tried="$tried,$account"
  done
  STATION_CHAIN_REJECTED="$all_rejected"
}

rotate_to_next_account() {
  TRIED="${ROTATED:+$ROTATED,}$HIMMEL_API_ACCOUNT"
  REST="$(printf '%s' "${ROLE_ACCTS:-${LLM_API_ACCOUNTS// /,}}" | tr ',' '\n' | grep -vxF "$HIMMEL_API_ACCOUNT" | paste -sd, -)"
  NEXT=""
  if [ "$CHAIN_ON" = 1 ]; then [ -z "$REST" ] || NEXT="$(chain_pick "$REST" strict)" || NEXT=""
  else [ -z "$REST" ] || NEXT="$(node "$REPO/scripts/lib/api-credit-state.mjs" pick --usd "$BUDGET" --only "$REST" 2>/dev/null)"
  fi
  case "$NEXT" in *'"exhausted_at"'*|'') NEXT="" ;; *'"verdict":"PROCEED"'*) ;; *) NEXT="" ;; esac
  if [ -n "$NEXT" ]; then
    echo "claude-api: rotating this call to account $(printf '%s' "$NEXT" | llm_backend_pick_account) (tried $TRIED)" >&2
    run_rotated_child "${HIMMEL_API_CHAIN:-}" "$TRIED" "${#TRIED}"
    exit $?
  fi
}
if rotation_allowed; then
  if [ "$STATION_CHAIN" = 1 ]; then station_chain_after_rejection; else rotate_to_next_account; fi
fi

if [ "$EXIT_RC" -ne 0 ] && [ -z "$REJECTED" ] && [ "$STOPPED" = 1 ]; then
  echo "claude-api: stopped by its caller (exit $RC); no alert, no fallback" >&2
elif [ "$EXIT_RC" -ne 0 ]; then
  if [ -n "$REJECTED" ]; then
    fail_over "$EXIT_RC" rejected "account $HIMMEL_API_ACCOUNT $WHAT"
  elif [ -e "$OUT.timeout" ]; then
    echo "claude-api: the call hit the call timeout (${CALL_TIMEOUT_S}s)" >&2
    fail_over "$EXIT_RC" call-failed "the call hit the call timeout (${CALL_TIMEOUT_S}s)"
  else
    SUBTYPE="$(immune node -e 'try{const r=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));if(r&&typeof r.subtype==="string"&&/^[a-z_]{1,64}$/.test(r.subtype))console.log(r.subtype)}catch{}' "$OUT" 2>/dev/null)"
    fail_over "$EXIT_RC" call-failed "the call exited $RC${SUBTYPE:+ ($SUBTYPE)}"
  fi
fi

cat "$OUT"
exit "$EXIT_RC"
