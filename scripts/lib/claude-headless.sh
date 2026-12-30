#!/usr/bin/env bash
# billed-exempt: the headless-dispatch wrapper; each caller carries its own opt-in
# claude-headless.sh — the P1 chokepoint wrapper for `claude` `-p` dispatch
# (Chain 2a). ONE headless claude invocation site; every other
# script that needs a headless worker calls this one instead of shelling out
# directly. Bash 3.2 safe.
#
# Load-bearing P0 findings this wrapper encodes (see
# scripts/probes/claude-p/RESULTS.md on feat/claude-p-probes, and the plan at
# handovers/yotamleo/himmel/specs/plan/claude-p-dispatch-substrate.md):
#   - A denied tool call can still exit 0 (rc reflects --max-turns exhaustion,
#     not the denial) -> permission_denials is parsed as a diagnostic, never
#     rc. The verdict on whether the dispatch "worked" comes from the
#     caller-declared ARTIFACT, checked after the session exits, never from
#     the JSON envelope alone.
#   - --json-schema needs --max-turns >= 2 or structured_output silently
#     comes back null.
# Registry: one JSON file per dispatch at $HOME/.himmel/registry/live/<id>.json
# (himmel-architecture-2026-08-28.md §3 — file-per-session, no shared-write
# store), written ONLY by this script.
set -uo pipefail
case "${BASH_SOURCE[0]}" in */*) _csg_dir="${BASH_SOURCE[0]%/*}" ;; *) _csg_dir=. ;; esac
_csg_lib="$_csg_dir/chokepoint-seam-guard.sh"
# shellcheck source=scripts/lib/chokepoint-seam-guard.sh
# shellcheck disable=SC1091
if ! { [ -r "$_csg_lib" ] && . "$_csg_lib"; }; then
  echo "claude-headless.sh: cannot load $_csg_lib - refusing" >&2
  exit 96
fi
chokepoint_seam_guard scripts/lib/claude-headless.sh || exit 96

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# shellcheck source=scripts/lib/kill-tree.sh
. "$SCRIPT_DIR/kill-tree.sh" || { echo "claude-headless.sh: cannot source $SCRIPT_DIR/kill-tree.sh" >&2; exit 1; }
# shellcheck source=scripts/lib/proc-tree.sh
. "$SCRIPT_DIR/proc-tree.sh" || { echo "claude-headless.sh: cannot source $SCRIPT_DIR/proc-tree.sh" >&2; exit 1; }
# shellcheck source=scripts/lib/dedupe-path.sh
. "$SCRIPT_DIR/dedupe-path.sh" || { echo "claude-headless.sh: cannot source $SCRIPT_DIR/dedupe-path.sh" >&2; exit 1; }

usage() {
  cat <<'USAGE'
usage: claude-headless.sh [options] < prompt-on-stdin, or --prompt-file <path>
  --role <name>             required — dispatch role (registry field)
  --ticket <id>              required — ticket ID (registry field)
  --worktree <path>          required — worktree the worker operates in (registry field)
  --artifact <path>          required — file/dir the wrapper checks for after exit
  --permission-mode <mode>   required — never 'bypassPermissions'
  --prompt-file <path>       prompt delivered on stdin (default: read stdin directly)
  --cwd <path>               dispatch cwd (default: --worktree)
  --max-turns <n>            default 2, must be >= 2
  --model <name>             required — model the worker runs on (never the default quota)
  --allowed-tools <spec>     optional --allowedTools value
  --settings <path>          optional --settings overlay path
  --json-schema-file <path>  optional --json-schema payload (file contents passed inline)
  --system-prompt-file <path> optional --system-prompt-file (REPLACES the default system prompt)
  --tools <list>             optional --tools value (the ONLY built-in tools the session gets)
  --isolated                 add --safe-mode --strict-mcp-config --no-session-persistence:
                             no CLAUDE.md, memory, skills, plugins, hooks or MCP reach the
                             session, and it is never saved (context-free floor)
  -h, --help                 show this help

Env:
  HIMMEL_CLAUDE_BIN               claude binary/command (default: claude; tests inject a fake)
  HIMMEL_REGISTRY_DIR             registry root (default: $HOME/.himmel/registry)
  HIMMEL_DISPATCH_MAX_CONCURRENT  concurrency cap (default: 3)
  CADENCE_USAGE_*                 forwarded to scripts/lib/usage-preflight.sh
USAGE
}

die() { echo "claude-headless.sh: $*" >&2; exit 1; }
need_arg() { if [ $# -lt 2 ] || [ -z "$2" ]; then die "$1 requires a value"; fi; }

ROLE=""; TICKET=""; WORKTREE=""; ARTIFACT=""; PERMISSION_MODE=""
PROMPT_FILE=""; CWD=""; MAX_TURNS="2"; MODEL=""; ALLOWED_TOOLS=""; SETTINGS=""
JSON_SCHEMA_FILE=""; SYSTEM_PROMPT_FILE=""; TOOLS=""; ISOLATED=0
while [ $# -gt 0 ]; do
  case "$1" in
    --role) need_arg "$@"; ROLE="$2"; shift 2 ;;
    --ticket) need_arg "$@"; TICKET="$2"; shift 2 ;;
    --worktree) need_arg "$@"; WORKTREE="$2"; shift 2 ;;
    --artifact) need_arg "$@"; ARTIFACT="$2"; shift 2 ;;
    --permission-mode) need_arg "$@"; PERMISSION_MODE="$2"; shift 2 ;;
    --prompt-file) need_arg "$@"; PROMPT_FILE="$2"; shift 2 ;;
    --cwd) need_arg "$@"; CWD="$2"; shift 2 ;;
    --max-turns) need_arg "$@"; MAX_TURNS="$2"; shift 2 ;;
    --model) need_arg "$@"; MODEL="$2"; shift 2 ;;
    --allowed-tools) need_arg "$@"; ALLOWED_TOOLS="$2"; shift 2 ;;
    --settings) need_arg "$@"; SETTINGS="$2"; shift 2 ;;
    --json-schema-file) need_arg "$@"; JSON_SCHEMA_FILE="$2"; shift 2 ;;
    --system-prompt-file) need_arg "$@"; SYSTEM_PROMPT_FILE="$2"; shift 2 ;;
    --tools) need_arg "$@"; TOOLS="$2"; shift 2 ;;
    --isolated) ISOLATED=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown option: $1" ;;
  esac
done

[ -n "$ROLE" ] || die "--role is required"
[ -n "$TICKET" ] || die "--ticket is required"
[ -n "$WORKTREE" ] || die "--worktree is required"
[ -n "$ARTIFACT" ] || die "--artifact is required"
[ -n "$PERMISSION_MODE" ] || die "--permission-mode is required"
[ -n "$MODEL" ] || die "--model is required: every dispatch names an explicit model"
[ "$PERMISSION_MODE" != "bypassPermissions" ] || die "--permission-mode bypassPermissions is refused; pick an explicit mode (default/plan/dontAsk/etc.)"
case "$MAX_TURNS" in *[!0-9]*|0|1) die "--max-turns must be an integer >= 2 (got '$MAX_TURNS')" ;; esac
[ -z "$PROMPT_FILE" ] || [ -r "$PROMPT_FILE" ] || die "--prompt-file not readable: $PROMPT_FILE"
[ -z "$JSON_SCHEMA_FILE" ] || [ -r "$JSON_SCHEMA_FILE" ] || die "--json-schema-file not readable: $JSON_SCHEMA_FILE"
[ -z "$SYSTEM_PROMPT_FILE" ] || [ -r "$SYSTEM_PROMPT_FILE" ] || die "--system-prompt-file not readable: $SYSTEM_PROMPT_FILE"
[ -n "$CWD" ] || CWD="$WORKTREE"
command -v jq >/dev/null 2>&1 || die "jq is required"
command -v node >/dev/null 2>&1 || die "node is required"

PROMPT_FILE_IS_TEMP=0
if [ -z "$PROMPT_FILE" ]; then
  PROMPT_FILE="$(mktemp "${TMPDIR:-${TEMP:-/tmp}}/claude-headless-stdin.XXXXXX")"
  trap 'rm -f "$PROMPT_FILE"' EXIT
  trap 'rm -f "$PROMPT_FILE"; exit 130' INT
  trap 'rm -f "$PROMPT_FILE"; exit 143' TERM
  cat > "$PROMPT_FILE"
  PROMPT_FILE_IS_TEMP=1
fi

now_iso() { date -u +%Y-%m-%dT%H:%M:%SZ; }

ROW_TTL_SECS="${HIMMEL_DISPATCH_ROW_TTL_SECS:-14400}"
case "$ROW_TTL_SECS" in ''|*[!0-9]*) ROW_TTL_SECS=14400 ;; esac

proc_start() { TZ=UTC LC_ALL=C ps -o lstart= -p "$1" 2>/dev/null | tr -s ' ' | sed 's/^ //; s/ $//'; }

pid_gone() {
  local cur alive_rc=0
  cur="$(proc_start "$1")"
  if [ -z "$cur" ]; then
    proc_tree_process_alive "$1" || alive_rc=$?
    [ "$alive_rc" -eq 1 ]
    return
  fi
  proc_zombie "$1" && return 0
  [ -n "$2" ] && [ "$2" != "$cur" ]
}

proc_zombie() {
  case "$(ps -o stat= -p "$1" 2>/dev/null | tr -d ' ')" in *l*) return 1 ;; Z*) return 0 ;; esac
  return 1
}

row_heartbeat_stale() {
  local hb ttl
  hb="$(jq -r '.heartbeat // empty' "$1" 2>/dev/null)"
  case "$hb" in ''|*[!0-9]*) return 1 ;; esac
  ttl="$(jq -r '.ttl_secs // empty' "$1" 2>/dev/null)"
  case "$ttl" in ''|*[!0-9]*) ttl="$ROW_TTL_SECS" ;; esac
  [ $(( $(date +%s) - hb )) -gt "$ttl" ]
}

tree_descendants() {
  local snap found="" frontier="$1" next c pp pass=0
  snap="$(ps -eo pid=,ppid= 2>/dev/null)" || return 0
  while [ -n "$frontier" ] && [ "$pass" -lt 16 ]; do
    next=""
    while read -r c pp; do
      case " $frontier " in
        *" $pp "*)
          case " $found $1 " in
            *" $c "*) ;;
            *) next="$next $c"; found="$found $c" ;;
          esac ;;
      esac
    done <<< "$snap"
    frontier="${next# }"
    pass=$((pass + 1))
  done
  printf '%s\n' "${found# }"
}

kill_expired_worker() {
  local wpid wstart i kids k alive
  wpid="$(jq -r '.worker_pid // empty' "$1" 2>/dev/null)"
  wstart="$(jq -r '.worker_start // empty' "$1" 2>/dev/null)"
  case "$wpid" in
    ''|*[!0-9]*)
      wpid="$(jq -r '.pid // empty' "$1" 2>/dev/null)"
      wstart="$(jq -r '.pid_start // empty' "$1" 2>/dev/null)"
      case "$wpid" in ''|*[!0-9]*) return 0 ;; esac ;;
  esac
  pid_gone "$wpid" "$wstart" && return 0
  [ -n "$wstart" ] && [ -n "$(proc_start "$wpid")" ] || return 1
  kids="$(tree_descendants "$wpid")"
  kill_tree "$wpid" 2>/dev/null || true
  i=0
  while [ "$i" -lt 10 ]; do
    alive=0
    pid_gone "$wpid" "$wstart" || alive=1
    for k in $kids; do
      if kill -0 "$k" 2>/dev/null && ! proc_zombie "$k"; then alive=1; fi
    done
    [ "$alive" = 0 ] && return 0
    sleep 0.2
    i=$((i + 1))
  done
  return 1
}

row_holder_dead() {
  local pid wpid
  command -v ps >/dev/null 2>&1 || return 1
  pid="$(jq -r '.pid // empty' "$1" 2>/dev/null)"
  case "$pid" in ''|*[!0-9]*) return 1 ;; esac
  pid_gone "$pid" "$(jq -r '.pid_start // empty' "$1" 2>/dev/null)" || return 1
  wpid="$(jq -r '.worker_pid // empty' "$1" 2>/dev/null)"
  case "$wpid" in
    ''|*[!0-9]*)
      [ "$(jq -r '.launching // false' "$1" 2>/dev/null)" = "true" ] && return 1
      return 0 ;;
  esac
  pid_gone "$wpid" "$(jq -r '.worker_start // empty' "$1" 2>/dev/null)"
}

count_active() {
  local dir="$1" n=0 f status expired
  for f in "$dir"/*.json; do
    [ -f "$f" ] || continue
    status="$(jq -r '.status // ""' "$f" 2>/dev/null)"
    case "$status" in
      dispatched|running)
        expired=0
        if row_heartbeat_stale "$f"; then
          expired=1
          kill_expired_worker "$f" || expired=2
        fi
        if [ "$expired" = 2 ]; then
          echo "claude-headless.sh: expired row $f worker survived the kill; slot kept" >&2
          n=$((n + 1))
        elif [ "$expired" = 1 ] || row_holder_dead "$f"; then
          if jq --arg terminal_at "$(now_iso)" '.status = "interrupted" | .terminal_at = $terminal_at' "$f" > "$f.tmp" 2>/dev/null \
              && mv "$f.tmp" "$f" 2>/dev/null; then
            echo "claude-headless.sh: reaped dead or expired dispatched row $f" >&2
          else
            rm -f "$f.tmp" 2>/dev/null
            echo "claude-headless.sh: could not reap dead dispatched row $f (write failed); slot kept" >&2
            n=$((n + 1))
          fi
        else
          n=$((n + 1))
        fi
        ;;
    esac
  done
  printf '%s\n' "$n"
}

registry_dir() { printf '%s\n' "${HIMMEL_REGISTRY_DIR:-${HOME:-/tmp}/.himmel/registry}"; }
LIVE_DIR="$(registry_dir)/live"

ADMISSION_LOCK="$LIVE_DIR/.admission.lock"
RECLAIM_LOCK="$ADMISSION_LOCK.reclaim"
LOCK_HELD=0
seam() {
  local n=0
  if [ -n "${HIMMEL_HEADLESS_SEAM_DIR:-}" ]; then
    : > "$HIMMEL_HEADLESS_SEAM_DIR/$1.$$.arrived"
    while [ ! -e "$HIMMEL_HEADLESS_SEAM_DIR/$1.$$.go" ] && [ "$n" -lt 300 ]; do
      n=$((n + 1)); sleep 0.1 2>/dev/null || sleep 1
    done
  fi
}
lock_is_stale() {
  local pid
  pid="$(cat "$ADMISSION_LOCK/pid" 2>/dev/null || true)"
  if [ -z "$pid" ]; then
    sleep 0.2 2>/dev/null || sleep 1
    pid="$(cat "$ADMISSION_LOCK/pid" 2>/dev/null || true)"
  fi
  [ -z "$pid" ] || ! kill -0 "$pid" 2>/dev/null
}
reclaim_use_flock() {
  [ -z "${HIMMEL_HEADLESS_NO_FLOCK:-}" ] && command -v flock >/dev/null 2>&1
}
reclaim_marker_release() {
  if [ "$(cat "$RECLAIM_LOCK/pid" 2>/dev/null || true)" = "$$" ]; then
    rm -rf "$RECLAIM_LOCK" 2>/dev/null || true
  fi
}
reclaim_stale_lock() {
  if reclaim_use_flock; then
    (
      # prim-ok: non-blocking try-lock (-n) on a fd the surrounding subshell owns; with_lock only blocks and closes fd 9 for the command.
      flock -n 9 || { rc=$?; [ "$rc" -eq 1 ] && exit 0; exit "$rc"; }
      if [ -d "$ADMISSION_LOCK" ] && lock_is_stale; then
        seam reclaim-prerm
        echo "claude-headless.sh: admission lock held by dead/unrecorded pid — reclaiming stale lock" >&2
        rm -rf "$ADMISSION_LOCK" 2>/dev/null || true
      fi
    ) 9>"$ADMISSION_LOCK.flock" 2>/dev/null || die "cannot take $ADMISSION_LOCK.flock (lock call exit $?)"
    return 0
  fi
  # prim-ok: fail-open try-lock whose pid marker is displaced by steal_stale_reclaim_lock; with_lock waits and fails closed on a dead owner.
  mkdir "$RECLAIM_LOCK" 2>/dev/null || return 0
  printf '%s' "$$" > "$RECLAIM_LOCK/pid" 2>/dev/null || true
  if [ -d "$ADMISSION_LOCK" ] && lock_is_stale && [ "$(cat "$RECLAIM_LOCK/pid" 2>/dev/null || true)" = "$$" ]; then
    seam reclaim-prerm
    echo "claude-headless.sh: admission lock held by dead/unrecorded pid — reclaiming stale lock" >&2
    rm -rf "$ADMISSION_LOCK" 2>/dev/null || true
  fi
  reclaim_marker_release
}
steal_stale_reclaim_lock() {
  local seen moved="$RECLAIM_LOCK.dead.$$"
  [ -d "$RECLAIM_LOCK" ] || return 0
  seen="$(cat "$RECLAIM_LOCK/pid" 2>/dev/null || true)"
  if [ -z "$seen" ]; then
    sleep 0.2 2>/dev/null || sleep 1
    seen="$(cat "$RECLAIM_LOCK/pid" 2>/dev/null || true)"
  fi
  if [ -n "$seen" ] && kill -0 "$seen" 2>/dev/null; then return 0; fi
  seam steal-seen
  mv "$RECLAIM_LOCK" "$moved" 2>/dev/null || return 0
  if [ "$(cat "$moved/pid" 2>/dev/null || true)" = "$seen" ]; then
    rm -rf "$moved" 2>/dev/null || true
  else
    seam steal-restore
    # prim-ok: atomic create-if-absent that restores a displaced marker; this is the lock protocol itself, not a held critical section.
    if mkdir "$RECLAIM_LOCK" 2>/dev/null; then
      cp "$moved/pid" "$RECLAIM_LOCK/pid" 2>/dev/null || true
    fi
    rm -rf "$moved" 2>/dev/null || true
  fi
}
lock_acquire() {
  local tries=0 stale_checked=0 marker_checked=0
  # prim-ok: admission lock covers the count and dispatch-row write, then lock_release runs before the later claude launch; it records a pid and supports bounded stale reclaim, and with_lock scopes a lock to one command.
  while ! mkdir "$ADMISSION_LOCK" 2>/dev/null; do
    tries=$((tries + 1))
    if [ "$tries" -eq 20 ] && [ "$stale_checked" = "0" ]; then
      stale_checked=1
      if lock_is_stale; then
        seam stale-verdict
        reclaim_stale_lock
        continue
      fi
    fi
    if [ "$tries" -eq 100 ] && [ "$marker_checked" = "0" ]; then
      marker_checked=1
      steal_stale_reclaim_lock
      reclaim_stale_lock
      continue
    fi
    [ "$tries" -lt 200 ] || die "could not acquire dispatch admission lock: $ADMISSION_LOCK"
    sleep 0.1 2>/dev/null || sleep 1
  done
  printf '%s' "$$" > "$ADMISSION_LOCK/pid" 2>/dev/null || true
  LOCK_HELD=1
  seam admitted
}
lock_release() {
  [ "$LOCK_HELD" = "1" ] || return 0
  rm -rf "$ADMISSION_LOCK" 2>/dev/null || true
  LOCK_HELD=0
}

TERMINAL_WRITTEN=0
PROMPT_CLEANED=0
FINAL_RC=""
_LAUNCHED_CLAUDE_PID=""
finalize_on_exit() {
  local rc="${1:-${FINAL_RC:-$?}}" _leaked_pid
  [ -n "$FINAL_RC" ] || FINAL_RC="$rc"
  lock_release
  reclaim_marker_release
  if [ -n "${_LAUNCHED_CLAUDE_PID:-}" ] && kill -0 "$_LAUNCHED_CLAUDE_PID" 2>/dev/null; then
    kill_tree "$_LAUNCHED_CLAUDE_PID"
  else
    for _leaked_pid in $(jobs -p); do
      kill -0 "$_leaked_pid" 2>/dev/null && kill_tree "$_leaked_pid"
    done
  fi
  if [ -n "${ROW:-}" ] && [ "$TERMINAL_WRITTEN" != "1" ] && [ -f "$ROW" ]; then
    jq --arg status "interrupted" --arg terminal_at "$(now_iso)" \
      '.status = $status | .terminal_at = $terminal_at' "$ROW" > "$ROW.tmp" 2>/dev/null \
      && mv "$ROW.tmp" "$ROW" 2>/dev/null
    TERMINAL_WRITTEN=1
  fi
  if [ "${PROMPT_FILE_IS_TEMP:-0}" = "1" ] && [ "$PROMPT_CLEANED" != "1" ]; then
    rm -f "${PROMPT_FILE:-}" 2>/dev/null
    PROMPT_CLEANED=1
  fi
  rm -f "${STDOUT_FILE:-}" "${STDERR_FILE:-}" 2>/dev/null
  exit "$FINAL_RC"
}
trap finalize_on_exit EXIT
trap 'finalize_on_exit 130' INT
trap 'finalize_on_exit 143' TERM

mkdir -p "$LIVE_DIR" || die "could not create registry dir: $LIVE_DIR"

BANK_VERDICT="$(CADENCE_USAGE_WORKER="${CADENCE_USAGE_WORKER:-claude-headless:$ROLE}" bash "$REPO_ROOT/scripts/lib/usage-preflight.sh")"
[ "$BANK_VERDICT" = "PROCEED" ] || die "bank preflight refused dispatch (verdict: $BANK_VERDICT); refusing to spend"

artifact_mtime() {
  local path="$1" newest
  if [ -d "$path" ]; then
    # shellcheck disable=SC2030  # pairs with native-auth-pin.sh's ${!PREFIX*} reads (empty-named var)
    newest="$(find "$path" -type f -print0 2>/dev/null | while IFS= read -r -d '' f; do date -r "$f" '+%s.%N' 2>/dev/null; done | sed 's/\.N$/.000000000/' | sort -rn | head -1)"
    if [ -n "$newest" ]; then printf '%s' "$newest"; else date -r "$path" '+%s.%N' 2>/dev/null | sed 's/\.N$/.000000000/' || true; fi
  else
    date -r "$path" '+%s.%N' 2>/dev/null | sed 's/\.N$/.000000000/' || true
  fi
}
ARTIFACT_PRE_MTIME=""
if [ -e "$ARTIFACT" ]; then ARTIFACT_PRE_MTIME="$(artifact_mtime "$ARTIFACT")"; fi

CAP="${HIMMEL_DISPATCH_MAX_CONCURRENT:-3}"
case "$CAP" in ''|*[!0-9]*) echo "claude-headless.sh: invalid HIMMEL_DISPATCH_MAX_CONCURRENT '$CAP', falling back to 3" >&2; CAP=3 ;; esac
lock_acquire
ACTIVE="$(count_active "$LIVE_DIR")"
if [ "$ACTIVE" -ge "$CAP" ]; then
  lock_release
  die "concurrency cap reached ($ACTIVE/$CAP active dispatches in $LIVE_DIR)"
fi
ID="$(node -e "process.stdout.write(require('crypto').randomUUID())")" || { lock_release; die "could not generate dispatch id"; }
ROW="$LIVE_DIR/$ID.json"
jq -n --arg id "$ID" --arg role "$ROLE" --arg worktree "$WORKTREE" --arg ticket "$TICKET" \
  --arg dispatched_at "$(now_iso)" --arg artifact "$ARTIFACT" \
  --arg pid "$$" --arg pid_start "$(proc_start "$$")" --arg hb "$(date +%s)" --arg ttl "$ROW_TTL_SECS" \
  '{id:$id, role:$role, worktree:$worktree, ticket:$ticket, status:"dispatched",
    pid:($pid|tonumber), pid_start:$pid_start, heartbeat:($hb|tonumber), ttl_secs:($ttl|tonumber),
    dispatched_at:$dispatched_at, terminal_at:null, artifact:$artifact,
    outcome:null, artifact_check:null}' > "$ROW.tmp" || { lock_release; die "could not write registry row: $ROW"; }
mv "$ROW.tmp" "$ROW" || { lock_release; die "could not write registry row: $ROW"; }
lock_release

JSON_SCHEMA=""
if [ -n "$JSON_SCHEMA_FILE" ]; then JSON_SCHEMA="$(cat "$JSON_SCHEMA_FILE")"; fi

if [ -n "${HIMMEL_CLAUDE_BIN:-}" ]; then
  CLAUDE_LANE_CMD=("$HIMMEL_CLAUDE_BIN")
else
  # shellcheck source=scripts/lib/claude-lane.sh
  . "$SCRIPT_DIR/claude-lane.sh" && claude_lane_resolve "$REPO_ROOT" || exit 2
fi
# launch-profile-ok: profile-agnostic chokepoint; its callers own the plugin-profile choice
CMD=("${CLAUDE_LANE_CMD[@]}" -p --output-format json --permission-mode "$PERMISSION_MODE" --max-turns "$MAX_TURNS")
CMD+=(--model "$MODEL")
[ -z "$ALLOWED_TOOLS" ] || CMD+=(--allowedTools "$ALLOWED_TOOLS")
[ -z "$SETTINGS" ] || CMD+=(--settings "$SETTINGS")
[ -z "$JSON_SCHEMA" ] || CMD+=(--json-schema "$JSON_SCHEMA")
[ -z "$SYSTEM_PROMPT_FILE" ] || CMD+=(--system-prompt-file "$SYSTEM_PROMPT_FILE")
[ -z "$TOOLS" ] || CMD+=(--tools "$TOOLS")
[ "$ISOLATED" = "0" ] || CMD+=(--safe-mode --strict-mcp-config --no-session-persistence)

STDERR_FILE="$(mktemp "${TMPDIR:-${TEMP:-/tmp}}/claude-headless-stderr.XXXXXX")"
STDOUT_FILE="$(mktemp "${TMPDIR:-${TEMP:-/tmp}}/claude-headless-stdout.XXXXXX")"

DEDUPED_PATH="$(dedupe_path "$PATH")"
if [ -n "${ROW:-}" ] && [ -f "$ROW" ]; then
  if ! { jq --argjson hb "$(date +%s)" '.launching = true | .heartbeat = $hb' "$ROW" > "$ROW.tmp" 2>/dev/null && mv "$ROW.tmp" "$ROW" 2>/dev/null; }; then
    rm -f "$ROW.tmp" 2>/dev/null
    die "could not mark registry row launching: $ROW"
  fi
fi
# shellcheck disable=SC1091,SC2031  # SC2031: ${!PREFIX*} parses as an empty-named var
( cd "$CWD" && { . "$REPO_ROOT/scripts/lib/native-auth-pin.sh" || exit 1; native_auth_pin_env
  _l="${!ANTHROPIC_*}${!anthropic_*}${!CLAUDE_CODE_USE_*}${!claude_code_use_*}"
  if [[ -n $_l ]] && native_auth_pin_guest_key; then _l=$(native_auth_pin_left) || _l=unreadable; fi
  if [[ -n $_l && ${NATIVE_AUTH_PIN_KEEP_LOOPBACK_MOCK-} = 1 && -r /proc/net/dev && ${ANTHROPIC_BASE_URL-} != *@* ]] &&
     [[ ${ANTHROPIC_BASE_URL-} == http://127.0.0.1 || ${ANTHROPIC_BASE_URL-} == http://127.0.0.1[:/]* ||
        ${ANTHROPIC_BASE_URL-} == http://localhost || ${ANTHROPIC_BASE_URL-} == http://localhost[:/]* ]]; then
    _nd=$(</proc/net/dev); _nd=${_nd#*$'\n'}; _nd=${_nd#*$'\n'}; _re=$'^[[:space:]]*lo:[^\n]*$'
    _v=_v
    [[ $_nd =~ $_re && ${!_v} == _v ]] && { _k=; for _v in "${!ANTHROPIC_@}"; do
        [[ $_v == ANTHROPIC_BASE_URL || $_v == ANTHROPIC_API_KEY ]] || _k+=$_v; done
      _l=$_k${!anthropic_*}${!CLAUDE_CODE_USE_*}${!claude_code_use_*}; }
  fi
  [[ -z $_l ]] && \
  PATH="$DEDUPED_PATH" "${CMD[@]}" < "$PROMPT_FILE" \
  >"$STDOUT_FILE" 2>"$STDERR_FILE"; } ) &
_LAUNCHED_CLAUDE_PID=$!
if [ -n "${ROW:-}" ] && [ -f "$ROW" ]; then
  jq --arg wpid "$_LAUNCHED_CLAUDE_PID" --arg wstart "$(proc_start "$_LAUNCHED_CLAUDE_PID")" --argjson hb "$(date +%s)" \
    '.worker_pid = ($wpid|tonumber) | .worker_start = $wstart | .heartbeat = $hb' "$ROW" > "$ROW.tmp" 2>/dev/null \
    && mv "$ROW.tmp" "$ROW" 2>/dev/null
fi
wait "$_LAUNCHED_CLAUDE_PID"
RC=$?
ENVELOPE="$(cat "$STDOUT_FILE" 2>/dev/null)"
rm -f "$STDOUT_FILE"

if OUTCOME="$(printf '%s' "$ENVELOPE" | jq -c --argjson rc "$RC" \
    '{rc:$rc, is_error:.is_error, permission_denials:(.permission_denials // []), num_turns:(.num_turns // null), session_id:(.session_id // null), structured_output:(.structured_output // null)}' 2>/dev/null)" \
  && [ -n "$OUTCOME" ]; then
  :
else
  OUTCOME="$(jq -n --argjson rc "$RC" --rawfile stderr "$STDERR_FILE" \
    '{rc:$rc, is_error:true, permission_denials:[], num_turns:null, session_id:null, structured_output:null, parse_error:"invalid or empty JSON envelope", stderr_tail:($stderr | .[-500:])}')"
fi
rm -f "$STDERR_FILE"

artifact_present() {
  local path="$1" pre_mtime="$2" post_mtime
  if [ -d "$path" ]; then
    [ -n "$(ls -A "$path" 2>/dev/null)" ] || return 1
  elif [ -f "$path" ]; then
    [ -s "$path" ] || return 1
  else
    return 1
  fi
  [ -n "$pre_mtime" ] || return 0
  post_mtime="$(artifact_mtime "$path")"
  [ -n "$post_mtime" ] || return 1
  awk -v a="$post_mtime" -v b="$pre_mtime" 'BEGIN{exit !(a>b)}'
}
if artifact_present "$ARTIFACT" "$ARTIFACT_PRE_MTIME"; then
  ARTIFACT_VERDICT="pass"; STATUS="completed"
else
  ARTIFACT_VERDICT="fail"; STATUS="artifact-missing"
fi
ARTIFACT_CHECK="$(jq -n --arg path "$ARTIFACT" --arg verdict "$ARTIFACT_VERDICT" --arg checked_at "$(now_iso)" \
  '{path:$path, verdict:$verdict, checked_at:$checked_at}')"

jq --arg status "$STATUS" --arg terminal_at "$(now_iso)" --argjson outcome "$OUTCOME" --argjson artifact_check "$ARTIFACT_CHECK" \
  '.status = $status | .terminal_at = $terminal_at | .outcome = $outcome | .artifact_check = $artifact_check' \
  "$ROW" > "$ROW.tmp" || die "could not write terminal registry row: $ROW"
mv "$ROW.tmp" "$ROW" || die "could not write terminal registry row: $ROW"
TERMINAL_WRITTEN=1

echo "claude-headless.sh: id=$ID status=$STATUS artifact_check=$ARTIFACT_VERDICT registry=$ROW" >&2
[ "$STATUS" = "completed" ]
