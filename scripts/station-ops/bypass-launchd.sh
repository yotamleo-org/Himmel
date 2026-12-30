#!/usr/bin/env bash
# bypass-launchd.sh — launch a worker with the hook guard flags the operator approves, on the operator's Telegram go code.
# Route, threat model and why the classifier refuses the flag: docs/internals/bypass-launch-route.md.
#
#   bypass-launchd.sh --bucket <handover bucket> --until <YYYY-MM-DD> [--renew auto|tap]
#   bypass-launchd.sh --code-ids | --check --bucket <handover bucket> [--request <file>]
#
# The operator starts it once from their own shell, never from a Claude session (it refuses CLAUDECODE):
#   nohup bash <repo>/scripts/station-ops/bypass-launchd.sh --bucket <bucket> --until <date> >/dev/null 2>&1 &
# (on Linux, put setsid before nohup.) Or `himmelctl bypass on` installs the service unit (systemd user unit, macOS LaunchAgent)
# that starts it as /bin/bash -p ... --until forever; docs/internals/bypass-launch-route.md, "Run it as a service".
# It stops at --until 00:00Z (at most 7 days ahead) or when <bucket>/bypass-queue/stop exists. `--until forever` is accepted only
# under the unit (docs/internals/bypass-launch-route.md).
#
# A chief requests a launch by writing <bucket>/bypass-queue/<anything>.req holding these lines:
#   brief=<absolute brief path directly in the bucket>   model=<allowlisted model id>   chief=<chief session name>
#   flags=<comma list, at most 5, each in the flag registry>   (optional; default HIMMEL_HOOK_INTEGRITY_BYPASS_OK)
#   effort=<low|medium|high|xhigh>                 (optional)
#   decision=<operator decision number>            (required when a flag is decision tier, HIMMEL_BILLED_OK included)
#   api_account=<A, B, C, D or auto>               (optional, absent by default; launches with WORKER_SESSION_API_LANE=on and
#                                                   WORKER_SESSION_API_ACCOUNT=<name>, named in the ask and the GRANT log line)
#   blocks=<#n tokens, single spaces>              (optional; the pull requests the work blocks, named in the ask)
#   recommend=<go | no | no:<reason, at most 60 characters>>   (required; the chief's word, shown in the ask)
#   brake=off                                      (optional; only the value off; passes --brake-off to that one launch, named in the ask)
# Which flag a go code may grant: the registry scripts/himmelctl/lib/bypass-flags.json is the list of hook flags and
# scripts/station-ops/bypass-flag-tiers.tsv gives each a tier: grant, decision (needs decision=), floor (never granted;
# launch it from your own shell) or none (not a switch). Both are read once at start from HEAD of this checkout with the
# inherited git location variables unset; the daemon refuses to start (exit 2) when a file in WATCHED has uncommitted
# changes, so a new flag needs a commit, an update and a restart. Every git call in it ignores
# refs/replace and a configured fsmonitor, so neither can change what is read or run.
# A launch clears every name the registry or the tier file holds and every inherited *_OK or *_BYPASS* name, then sets only
# the granted flags. The ask names each granted flag and the hook its registry text says it skips.
# The operator id is allowFrom[0] of the bridge access.json (TELEGRAM_ACCESS_PATH); the inbound journal is
# BRIDGE_ROOT/inbound.jsonl. Test seams: BYPASSD_SEND (a program given the message), BYPASSD_LAUNCHER (run in
# place of headed-arm-worker.sh with its arguments), BYPASSD_POLL, BYPASSD_SETTLE, BYPASSD_TTL (seconds a go is valid, default 21600).
# --check runs the start checks (not the Claude-session refusal, the lock, --until or the operator id) and, with
# --request, the request check the loop runs. It prints accepted or refused: <reason>, then daemon: none, daemon: live
# pid=<p> or daemon: live pid=<p>, holding (<cause>). It takes no lock and sends nothing. Exit 0 accepted, 1 refused,
# 2 a start check failed.
# Exit 0 stopped or expired; 3 already running (the only code the unit does not restart); 2 refused; 75 changed code; 1 other failure.
set -uo pipefail
set +x +v
unset BASH_XTRACEFD BASH_ENV

die() { echo "bypass-launchd: $*" >&2; exit 2; }
SERVICE='' MANAGED='' PW_HOME=''
[ "${BYPASSD_SERVICE:-}" = 1 ] && SERVICE=1
if [ -n "$SERVICE" ]; then
    if [ "$(uname -s)" = Darwin ]; then [ "${XPC_SERVICE_NAME:-}" = com.himmel.bypass-launchd ] && MANAGED=1
    else [ -n "${INVOCATION_ID:-}" ] && MANAGED=1; fi
fi
watch_main() {
    local main=$1 f=$2 secs=$3 tick=$4 args mt now
    while :; do
        sleep "$tick"
        kill -0 "$main" 2>/dev/null || return 0
        args=$(ps -p "$main" -o args= 2>/dev/null)
        case $args in *bypass-launchd.sh*) ;; *) return 0 ;; esac
        mt=$(stat -c %Y "$f" 2>/dev/null || stat -f %m "$f" 2>/dev/null) || mt=0
        now=$(date +%s)
        if [ $((now - mt)) -gt "$secs" ]; then kill -9 "$main" 2>/dev/null; return 0; fi
    done
}
if [ "${1:-}" = --watch ]; then
    [ -z "${CLAUDECODE:-}" ] || die "refusing to start from inside a Claude session; the operator starts it from their own shell"
    [ $# -eq 5 ] || die "usage: --watch <pid> <file> <secs> <tick>"
    watch_main "$2" "$3" "$4" "$5"; exit 0
fi
if [ -n "$MANAGED" ]; then
    case $- in *p*) ;; *) die "refusing to start without bash -p (the unit starts it as /bin/bash -p, so BASH_ENV, SHELLOPTS and BASHOPTS from the manager are ignored)" ;; esac
    if [ "$(uname -s)" = Darwin ]; then PATH=/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin; else PATH=/usr/local/bin:/usr/bin:/bin; fi
    export PATH LC_ALL=C TZ=UTC
    unset POSIXLY_CORRECT TMOUT LOCPATH GCONV_PATH BYPASSD_LAUNCHER BYPASSD_SEND BYPASSD_POLL BYPASSD_SETTLE BYPASSD_TTL BYPASSD_CALL_TIMEOUT \
        BYPASSD_WATCHDOG_SECS BYPASSD_WATCHDOG_TICK BYPASSD_RENEW_WINDOW BYPASSD_LEASE BYPASSD_CHILD_PASS TELEGRAM_ACCESS_PATH BRIDGE_ROOT HANDOVER_DIR HIMMEL_CONFIG_DIR \
        HIMMEL_ROUTE_GRANTS HIMMEL_TEST_FIXTURE BYPASSD_T3_BIN BYPASSD_T3_PROJECT BYPASSD_T3_SETTLE BYPASSD_T3_TIMEOUT T3M_DB T3CODE_HOME \
        HIMMEL_PROFILE_SETTINGS_DIR BYPASSD_RESTART_WAIT \
        RESOLVE_NODE_PROBE_DIRS RESOLVE_NODE_NVM_ROOT FNM_DIR
    set +o posix
    if [ "$(uname -s)" = Darwin ]; then unset XDG_RUNTIME_DIR; else XDG_RUNTIME_DIR="/run/user/$(id -u)"; export XDG_RUNTIME_DIR; fi
fi
if [ -n "$SERVICE" ]; then
    if [ "$(uname -s)" = Darwin ]; then PW_HOME=$(dscl . -read "/Users/$(id -un)" NFSHomeDirectory 2>/dev/null | sed -n 's/^NFSHomeDirectory: //p')
    else PW_HOME=$(getent passwd "$(id -u)" 2>/dev/null | cut -d: -f6); fi
    [ -n "$PW_HOME" ] || die "cannot read the passwd home of uid $(id -u)"
    [ -z "$MANAGED" ] || [ "${HOME:-}" = "$PW_HOME" ] || die "HOME (${HOME:-unset}) differs from the passwd home ($PW_HOME); the unit pins HOME, so the manager's environment was changed"
fi
HOMEDIR="${PW_HOME:-$HOME}"
ROUTE_GRANTS="$HOMEDIR/.himmel/state/bypass-service/route-grants.log"
PEERS="$HOMEDIR/.himmel/peer-bridge"
if [ "${HIMMEL_TEST_FIXTURE:-}" = 1 ] && [ -n "${HIMMEL_ROUTE_GRANTS:-}" ]; then
    ROUTE_GRANTS="$HIMMEL_ROUTE_GRANTS"
fi

REPO="$(cd "$(dirname "$0")/../.." && pwd)"
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
[ -z "$SERVICE" ] || unset GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS GIT_CONFIG_GLOBAL GIT_CONFIG_SYSTEM GIT_EXEC_PATH
SELF_REL=scripts/station-ops/bypass-launchd.sh TIER_REL=scripts/station-ops/bypass-flag-tiers.tsv REG_REL=scripts/himmelctl/lib/bypass-flags.json
LIB_REL=scripts/hooks/t3-maintainer-lib.sh
READER_REL=scripts/lib/supported-models.cjs NODE_REL=scripts/lib/resolve-node.sh
SS_RELS=(scripts/lib/load-dotenv.sh scripts/lib/himmel-secrets scripts/lib/test-run-guard scripts/lib/himmel-tmp.sh)
WATCHED=("$SELF_REL" "$TIER_REL" "$REG_REL" "$LIB_REL" "${SS_RELS[@]}" scripts/lib/portable-timeout.sh)
gitd() { git --no-replace-objects -c core.fsmonitor=false -C "$REPO" "$@"; }
SM_JS='const M = require("module"), f = process.argv[1];
const m = new M(f); m._compile(process.env.SM_SRC, f);
if (process.argv[2] === "path") { console.log(m.exports.REPO_RELATIVE_PATH); process.exit(0); }
const r = m.exports.list({ file: "/dev/stdin" });
if (!r.ok) process.exit(1);
for (const e of r.models) if (!e.lanes && ["haiku", "sonnet", "opus"].includes(e.family) && e.id.startsWith("claude-")) console.log(e.id);'
NODE='' SM_SRC='' MODELS_REL=''
NODE_SRC=$(gitd cat-file blob "HEAD:$NODE_REL" 2>/dev/null) && eval "$NODE_SRC" && NODE=$(resolve_node)
sm_reader() { SM_SRC="$SM_SRC" env -u NODE_OPTIONS -u NODE_PATH "$NODE" -e "$SM_JS" "$REPO/$READER_REL" "$@" 2>/dev/null; }
if [ -n "$NODE" ] && SM_SRC=$(gitd cat-file blob "HEAD:$READER_REL" 2>/dev/null); then MODELS_REL=$(sm_reader path </dev/null); fi
for p in "$READER_REL" "$NODE_REL" "$MODELS_REL"; do
    [ -z "$p" ] || ! gitd cat-file -e "HEAD:$p" 2>/dev/null || WATCHED+=("$p")
done
code_ids() {
    local out p ids
    [ -n "$1" ] || return 1
    out=$(for p in "${WATCHED[@]}"; do printf '%s:%s\n' "$1" "$p"; done | gitd cat-file --batch-check='%(objectname)' 2>/dev/null |
        sed 's/^.* missing$/-/' | tr '\n' /)
    out=${out%/}
    [[ "$out" =~ ^([0-9a-f]{40,64}/){3}[0-9a-f/-]+$ ]] || return 1
    IFS=/ read -ra ids <<<"$out"
    [ "${#ids[@]}" -eq "${#WATCHED[@]}" ] || return 1
    printf '%s\n' "$out"
}
if [ "${1:-}" = --code-ids ]; then
    [ $# -eq 1 ] || die "--code-ids takes no argument"
    code_ids "$(gitd rev-parse --verify -q HEAD 2>/dev/null)" || die "cannot read HEAD of $REPO"
    exit 0
fi
KIT="$REPO/scripts/handover/chief-kit"
[ -z "$SERVICE" ] || . "$REPO/scripts/lib/portable-timeout.sh"
LAUNCHER="${BYPASSD_LAUNCHER:-$KIT/headed-arm-worker.sh}"
INBOUND="${BRIDGE_ROOT:-$HOMEDIR/.claude/handover/bridge}/inbound.jsonl"
ACCESS="${TELEGRAM_ACCESS_PATH:-$HOMEDIR/.claude/channels/telegram/access.json}"
POLL="${BYPASSD_POLL:-5}"
TTL="${BYPASSD_TTL:-21600}"
CALLT="${BYPASSD_CALL_TIMEOUT:-60}"
WSECS="${BYPASSD_WATCHDOG_SECS:-300}"
WTICK="${BYPASSD_WATCHDOG_TICK:-30}"
BUCKET='' until='' CHECK='' REQ_FILE='' RENEW='' RENEW_SET=''
while [ $# -gt 0 ]; do
    [ "$1" = --check ] && { CHECK=1; shift; continue; }
    [ $# -ge 2 ] || die "missing value for $1"
    case $1 in --bucket) BUCKET=$2 ;; --until) until=$2 ;; --request) REQ_FILE=$2 ;; --renew) RENEW=$2 RENEW_SET=1 ;; *) die "unknown argument $1" ;; esac
    shift 2
done
RENEW_WIN="${BYPASSD_RENEW_WINDOW:-86400}"
LEASE="${BYPASSD_LEASE:-604800}"
if [ -n "$RENEW_SET" ] && [ -z "$CHECK" ]; then
    case "$RENEW" in auto|tap) ;; *) die "--renew wants auto or tap" ;; esac
    [ "$until" != forever ] || die "--renew needs a dated --until: the service's --until forever never ends, so it has nothing to renew"
    [[ "$RENEW_WIN" =~ ^[0-9]{1,9}$ ]] && [[ "$LEASE" =~ ^[0-9]{1,9}$ ]] && [ "$LEASE" -gt 0 ] || die "BYPASSD_RENEW_WINDOW and BYPASSD_LEASE want whole seconds"
    LEASE=$((10#$LEASE))
    [ "$LEASE" -le 604800 ] || LEASE=604800
    [ "$RENEW_WIN" -lt "$LEASE" ] || die "BYPASSD_RENEW_WINDOW must be shorter than the lease ($LEASE s), or every pass would renew"
fi
[ -n "$CHECK" ] || [ -z "$REQ_FILE" ] || die "--request needs --check"
[ -n "$CHECK" ] || [ -z "${CLAUDECODE:-}" ] || die "refusing to start from inside a Claude session; the operator starts it from their own shell"
[ -n "$BUCKET" ] && [ -d "$BUCKET" ] && [ -d "$BUCKET/bypass-queue" ] || die "usage: bypass-launchd.sh --bucket <dir holding bypass-queue/> --until <YYYY-MM-DD>"
BUCKET="$(cd "$BUCKET" && pwd -P)"
Q="$BUCKET/bypass-queue"
service_bound() {
    local unit_pid
    if [ "$(uname -s)" = Darwin ]; then
        unit_pid=$(launchctl print "gui/$(id -u)/com.himmel.bypass-launchd" 2>/dev/null | sed -n 's/^[[:space:]]*pid = //p' | head -n 1)
    else
        unit_pid=$(systemctl --user show -p MainPID --value himmel-bypass-launchd.service 2>/dev/null)
    fi
    [ -n "$unit_pid" ] && [ "$unit_pid" = "$$" ]
}
read_op() { OP="$(jq -r '.allowFrom[0] // empty' "$ACCESS" 2>/dev/null)" && [[ "$OP" =~ ^[1-9][0-9]*$ ]]; }
if [ -z "$CHECK" ] && [ "$until" = forever ]; then
    if [ -z "$SERVICE" ] || ! service_bound; then die "--until forever is only for the service unit (BYPASSD_SERVICE=1, and this process is the service manager's own main process)"; fi
    EXPIRES=9999999999
    read_op || die "no operator id (allowFrom[0]) in $ACCESS"
elif [ -z "$CHECK" ]; then
[[ "$until" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || die "--until wants YYYY-MM-DD"
if date -j -f %Y-%m-%d 2000-01-01 +%s >/dev/null 2>&1; then
    EXPIRES="$(date -u -j -f '%Y-%m-%d %H:%M:%S' "$until 00:00:00" +%s 2>/dev/null)" || die "--until $until is not a date"
else
    EXPIRES="$(date -u -d "$until" +%s 2>/dev/null)" || die "--until $until is not a date"
fi
now="$(date +%s)"
[ "$EXPIRES" -gt "$now" ] && [ "$EXPIRES" -le $((now + 7 * 86400)) ] || die "--until must be after now and at most 7 days ahead"
read_op || die "no operator id (allowFrom[0]) in $ACCESS"
fi
LOG="$Q/daemon.log" # t13b-ok: the queue log file name the bucket and chief docs already read; operator-started, bounded by --until
GG=$(jq -r '.telegram.chats["go-grants"] // empty | select(.state == "reply") | .id | tostring' "${HIMMEL_CONFIG_DIR:-$HOMEDIR/.himmel}/config.json" 2>/dev/null)
[[ "$GG" =~ ^-[1-9][0-9]{0,15}$ ]] && [ "$(jq -r --arg g "$GG" '.groups[$g].mode // empty' "$ACCESS" 2>/dev/null)" = reply ] || GG=''

dirty_watched() {
    local p
    for p in "${WATCHED[@]}"; do
        [ "$p" != "$MODELS_REL" ] || continue
        gitd diff --quiet --no-ext-diff --no-textconv HEAD -- "$p" || { echo "$p has uncommitted changes in $REPO: commit or restore it, then start again"; return 0; }
    done
    return 1
}
! dirty=$(dirty_watched) || die "$dirty"
HEAD_SHA=$(gitd rev-parse HEAD 2>/dev/null) || die "cannot read HEAD of $REPO"
LOADED=$(code_ids "$HEAD_SHA") || die "cannot read $SELF_REL, $TIER_REL and $REG_REL at HEAD"
IFS=/ read -ra L_IDS <<<"$LOADED"
L_SELF=${L_IDS[0]} L_TIERS=${L_IDS[1]} L_REG=${L_IDS[2]} L_LIB=${L_IDS[3]#-}
L_SS=()
for p in "${L_IDS[@]:4:${#SS_RELS[@]}}"; do L_SS+=("${p#-}"); done
MODEL_IDS=''
if [ -n "$MODELS_REL" ] && SM_SRC=$(gitd cat-file blob "$HEAD_SHA:$READER_REL" 2>/dev/null); then
    MODEL_IDS=$(gitd cat-file blob "$HEAD_SHA:$MODELS_REL" 2>/dev/null | sm_reader ids) || MODEL_IDS=''
fi
[ -n "$MODEL_IDS" ] || [ -n "$CHECK" ] || echo "bypass-launchd: no model list (node, or $READER_REL or the model list at HEAD, unusable): every model will be refused" >&2
model_ok() { [[ "$model" =~ ^claude-(haiku|sonnet|opus)-[0-9][a-z0-9.-]*$ ]] && grep -qxF -- "$model" <<<"$MODEL_IDS"; }
REG_JSON=$(gitd cat-file blob "$L_REG" 2>/dev/null) || die "cannot read $REG_REL at HEAD"
REG_NAMES=$(jq -r '.flags[].name' <<<"$REG_JSON" 2>/dev/null)
[ -n "$REG_NAMES" ] || die "cannot read $REG_REL at HEAD: no flags"
TIER_ROWS=$(gitd cat-file blob "$L_TIERS" 2>/dev/null | grep -v -e '^#' -e '^$')
[ -n "$TIER_ROWS" ] || die "cannot read $TIER_REL at HEAD: no rows"
while IFS=$'\t' read -r n t s _; do
    [[ "$n" =~ ^[A-Z][A-Z0-9_]*$ && "$t" =~ ^(grant|decision|floor|none)$ && -n "$s" ]] || die "cannot read $TIER_REL at HEAD: bad row for '$n'"
done <<<"$TIER_ROWS"
GRANTABLE=$(awk -F'\t' 'NR == FNR { r[$1] = 1; next } ($2 == "grant" || $2 == "decision") && (r[$1] || $3 == "eval") { print $1 }' <(printf '%s\n' "$REG_NAMES") <(printf '%s\n' "$TIER_ROWS"))
grantable=$(printf '%s\n' "$GRANTABLE" | grep -c .)
strip=()
while IFS= read -r n; do strip+=(-u "$n"); done < <({ printf '%s\n' "$REG_NAMES"; printf '%s\n' "$TIER_ROWS" | cut -f1; compgen -e | grep -E '_OK$|_BYPASS'; } | sort -u)
if [ "$(uname -s)" = Darwin ]; then
    if [ -n "$MANAGED" ]; then run_dir_default="$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null)"; else run_dir_default="${TMPDIR:-/tmp}"; fi
    run_dir_default="${run_dir_default%/}"
else run_dir_default="/run/user/$(id -u)"; fi
W="${XDG_RUNTIME_DIR:-$run_dir_default}/himmel-chief/gen-briefs"
SS_LIB=''
cleanup_ss() { [ -z "$SS_LIB" ] || rm -rf -- "$SS_LIB"; }
ss_private() {
    python3 -I - "$1" 2>/dev/null <<'PY'
import os, pathlib, stat, sys
leaf, uid = pathlib.Path(sys.argv[1]), os.getuid()
roots = (0,)
def unmapped_root():
    try:
        rows = pathlib.Path("/proc/self/uid_map").read_text().splitlines()
        if any(row.split()[0] == "0" for row in rows):
            return None
        return int(pathlib.Path("/proc/sys/kernel/overflowuid").read_text())
    except (OSError, ValueError, IndexError):
        return None
for path in [leaf, *leaf.parents]:
    st = os.lstat(path)
    mode = st.st_mode
    if not stat.S_ISDIR(mode):
        sys.exit(1)
    if path == leaf:
        if st.st_uid != uid or mode & 0o777 != 0o700:
            sys.exit(1)
    elif path == path.parent and st.st_uid == unmapped_root() and not mode & 0o022:
        continue
    elif st.st_uid not in (*roots, uid) or (mode & 0o022 and not (st.st_uid in roots and mode & 0o1000)):
        sys.exit(1)
PY
}
ss_extract() {
    local d i=0 p
    for p in "${SS_RELS[@]}"; do [ -n "${L_SS[$i]}" ] || return 1; i=$((i + 1)); done
    (umask 077; mkdir -p "$W") 2>/dev/null || return 1
    d=$(mktemp -d "$W/ss-lib.XXXXXX") || return 1 # prim-ok: prim.sh would be one more unpinned file to source
    SS_LIB=$d; i=0
    d=$(CDPATH='' cd -- "$d" && pwd -P) && ss_private "$d" || return 1
    SS_LIB=$d
    for p in "${SS_RELS[@]}"; do
        (umask 077; gitd cat-file blob "${L_SS[$i]}" >"$d/${p##*/}") 2>/dev/null && chmod 400 "$d/${p##*/}" || return 1
        i=$((i + 1))
    done
    chmod 500 "$d/himmel-secrets"
}
trap cleanup_ss EXIT
ss_extract || { cleanup_ss; SS_LIB=''; }
sha256_of() { { sha256sum "$1" 2>/dev/null || shasum -a 256 "$1" 2>/dev/null; } | cut -d" " -f1; }
if command -v setsid >/dev/null 2>&1; then DETACH=(setsid nohup)
elif command -v perl >/dev/null 2>&1; then DETACH=(perl -MPOSIX -e 'POSIX::setsid(); exec @ARGV' nohup)
else DETACH=(nohup); fi

log() { printf '%s %s\n' "$(date -u +%FT%TZ)" "$*" >>"$LOG"; }
heartbeat() {
    [ -n "$SERVICE" ] || return 0
    : >"$Q/.heartbeat" 2>/dev/null
    [ -z "${NOTIFY_SOCKET:-}" ] || systemd-notify WATCHDOG=1 >/dev/null 2>&1 || true
}
CHILD_BASE=() SESS=()
if [ -n "$SERVICE" ]; then
    child_path=""
    IFS=: read -ra path_parts <<<"$PATH"
    for path_part in "${path_parts[@]}"; do
        [ "$path_part" = "$REPO/scripts/lib/shims" ] || child_path+="${child_path:+:}$path_part"
    done
    CHILD_BASE=(HOME="$HOMEDIR" USER="$(id -un)" LOGNAME="$(id -un)" PATH="$child_path:$HOMEDIR/.local/bin:$HOMEDIR/.bun/bin")
    [[ "${LANG:-}" =~ ^[A-Za-z]{2,3}(_[A-Za-z]{2})?(\.[A-Za-z0-9-]+)?$ ]] && CHILD_BASE+=(LANG="$LANG")
    if [ "$(uname -s)" = Darwin ]; then
        mac_tmp="$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null)"; [ -z "$mac_tmp" ] || CHILD_BASE+=(TMPDIR="${mac_tmp%/}")
    elif [ -n "${XDG_RUNTIME_DIR:-}" ]; then CHILD_BASE+=(XDG_RUNTIME_DIR="$XDG_RUNTIME_DIR"); fi
    pinned_handover=$(sed -n 's/^handover_dir=//p' "$HOMEDIR/.himmel/state/bypass-service/config" 2>/dev/null | head -n 1)
    [[ "$pinned_handover" =~ ^/[A-Za-z0-9._/@+-]+$ ]] && CHILD_BASE+=(HANDOVER_DIR="$pinned_handover")
    if [ "$(sed -n 's/^worker_tabs=//p' "$HOMEDIR/.himmel/state/bypass-service/config" 2>/dev/null | head -n 1)" = 1 ]; then
        CHILD_BASE+=(HIMMEL_WORKER_SESSION_TABS=1)
    else
        CHILD_BASE+=(HIMMEL_WORKER_SESSION_TABS=0)
    fi
    CHILD_BASE+=(TELEGRAM_ACCESS_PATH="$ACCESS" BRIDGE_ROOT="${INBOUND%/inbound.jsonl}")
    if [ -z "$MANAGED" ]; then
        for pass_n in ${BYPASSD_CHILD_PASS:-}; do
            [[ "$pass_n" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] && CHILD_BASE+=("$pass_n=${!pass_n:-}")
        done
    fi
fi
BUN="bun"; [ -z "$SERVICE" ] || BUN="$HOMEDIR/.bun/bin/bun"
child() {
    local t=$1; shift
    if [ -n "$SERVICE" ]; then timeout -k 2 "$t" env -i "${CHILD_BASE[@]}" ${SESS[@]+"${SESS[@]}"} "$@"; else "$@"; fi
}
send() {
    heartbeat
    if [ -n "${BYPASSD_SEND:-}" ]; then
        child "$CALLT" "$BYPASSD_SEND" "$2" "$1" || log "send failed"
    else
        [ -z "$SERVICE" ] || [ -x "$BUN" ] || { log "send failed"; return 0; }
        child "$CALLT" "$BUN" "$REPO/scripts/telegram/chief-route.ts" reply --kind "$1" operator "$2" >/dev/null 2>&1 || log "send failed"
    fi
    heartbeat
    return 0
}
sha256_text() {
    local h
    if command -v sha256sum >/dev/null 2>&1; then h=$(printf '%s' "$1" | sha256sum 2>/dev/null) || return 1
    else h=$(printf '%s' "$1" | shasum -a 256 2>/dev/null) || return 1; fi
    h=${h%% *}
    [[ "$h" =~ ^[0-9a-f]{64}$ ]] || return 1
    printf '%s' "$h"
}
req_unchanged() { local h; h=$(sha256_text "$REQ_TEXT") && [ "$h" = "$1" ]; }
field() { printf '%s\n' "$REQ_TEXT" | sed -n "s/^$1=//p" | head -n 1; }
req_load() {
    [ -f "$1" ] && [ ! -L "$1" ] || return 1
    REQ_TEXT=$(cat "$1" 2>/dev/null && printf x) || return 1 # read-sink-ok: the queue loop names queue files; --check --request names the operator's own file and prints only accepted or a refusal reason
    REQ_TEXT=${REQ_TEXT%x}
}
refuse() { mv "$1" "$1.refused"; log "REFUSED $2 $1"; send bypass-refusal "bypass-launchd refused $(basename "$1"): $2"; }
live() { [ ! -e "$Q/stop" ] && [ "$(date +%s)" -lt "$EXPIRES" ]; }
deadline() { if [ "$until" = forever ]; then echo $(( $(date +%s) + TTL )); else echo "$EXPIRES"; fi; }
launch_env() {
    local tmo=() kid_env=() tabs_join=() b
    if [ -n "$SERVICE" ]; then
        [ -z "${LE_TIMEOUT:-}" ] || tmo=(timeout -k 2 "$LE_TIMEOUT")
        for b in "${CHILD_BASE[@]}"; do
            [ "$b" != HIMMEL_WORKER_SESSION_TABS=1 ] || [ -z "${names:-}" ] || b=HIMMEL_WORKER_SESSION_TABS=join
            kid_env+=("$b")
        done
        ${tmo[@]+"${tmo[@]}"} env -i "${kid_env[@]}" ${SESS[@]+"${SESS[@]}"} "${envs[@]}" "$@"
        return
    fi
    if [ -n "${names:-}" ]; then
        case "${HIMMEL_WORKER_SESSION_TABS:-}" in 0|join) ;; *) tabs_join=(HIMMEL_WORKER_SESSION_TABS=join) ;; esac
    fi
    env "${strip[@]}" -u WORKER_SESSION_EFFORT -u CLAUDE_CODE_EFFORT_LEVEL -u WORKER_SESSION_API_LANE -u WORKER_SESSION_API_ACCOUNT \
        -u HEADED_ARM_LAUNCHER_ENV -u HEADED_ARM_LAUNCHER_ENV_LINES ${tabs_join[@]+"${tabs_join[@]}"} "${envs[@]}" "$@"
}
session_env() {
    local raw="" d w x t c id ld xrd="${XDG_RUNTIME_DIR:-}"
    SESS=(); SESS_WHY=""
    if [ "$(uname -s)" = Darwin ]; then return 0; fi
    raw=$(systemctl --user show-environment 2>/dev/null)
    sess_get() { printf '%s\n' "$raw" | sed -n "s/^$1=//p" | head -n 1; }
    d=$(sess_get DISPLAY); w=$(sess_get WAYLAND_DISPLAY); x=$(sess_get XAUTHORITY); t=$(sess_get XDG_SESSION_TYPE); c=$(sess_get XDG_CURRENT_DESKTOP)
    if [ -z "$d" ] && [ -z "$w" ]; then SESS_WHY="no graphical session"; return 1; fi
    if [ -n "$d" ]; then
        [[ "$d" =~ ^:[0-9]+(\.[0-9]+)?$ ]] || { SESS_WHY="session env: DISPLAY failed its check"; return 1; }
        if [ "$(uname -s)" != Darwin ]; then
            id=$(loginctl show-user "$(id -u)" -p Display --value 2>/dev/null)
            ld=$(loginctl show-session "$id" -p Display --value 2>/dev/null)
            if [ -n "$ld" ]; then [ "$d" = "$ld" ] || { SESS_WHY="session env: DISPLAY failed its check"; return 1; }
            else [[ "$w" =~ ^wayland-[0-9]+$ ]] && [ -S "$xrd/$w" ] || { SESS_WHY="session env: DISPLAY failed its check"; return 1; }; fi
        fi
        SESS+=(DISPLAY="$d")
    fi
    if [ -n "$w" ]; then
        [[ "$w" =~ ^wayland-[0-9]+$ ]] && [ -S "$xrd/$w" ] || { SESS_WHY="session env: WAYLAND_DISPLAY failed its check"; return 1; }
        SESS+=(WAYLAND_DISPLAY="$w")
    fi
    if [ -n "$x" ]; then
        [[ "$x" =~ ^/[A-Za-z0-9._/@+-]+$ ]] && [ -f "$x" ] && [ -O "$x" ] || { SESS_WHY="session env: XAUTHORITY failed its check"; return 1; }
        SESS+=(XAUTHORITY="$x")
    fi
    if [ -n "$t" ]; then
        [[ "$t" =~ ^(x11|wayland|tty|mir)$ ]] || { SESS_WHY="session env: XDG_SESSION_TYPE failed its check"; return 1; }
        SESS+=(XDG_SESSION_TYPE="$t")
    fi
    if [ -n "$c" ]; then
        [[ "$c" =~ ^[A-Za-z0-9:_-]{1,40}$ ]] || { SESS_WHY="session env: XDG_CURRENT_DESKTOP failed its check"; return 1; }
        SESS+=(XDG_CURRENT_DESKTOP="$c")
    fi
    [ -z "$xrd" ] || [ "$(uname -s)" = Darwin ] || [ ! -S "$xrd/bus" ] || SESS+=(DBUS_SESSION_BUS_ADDRESS="unix:path=$xrd/bus")
    return 0
}
tell_chief() {
    local f="${INBOUND%/*}/consoles/$1.md"
    [ -f "$f" ] || return 0
    printf -- '- %s %s\n' "$(date +%H:%M)" "$2" >>"$f" 2>/dev/null
    return 0
}
preflight() {
    local out rc line fl=()
    mkdir -p "$W"
    heartbeat
    if [ -n "$SERVICE" ] && ! session_env; then PF_REASON="$SESS_WHY"; return 1; fi
    [ -f "$BUCKET/$chief.fleet.json" ] && fl=(--fleet "$BUCKET/$chief.fleet.json")
    out=$(LE_TIMEOUT=$((CALLT * 2)) launch_env bash "$LAUNCHER" --dry-run ${brake_flag[@]+"${brake_flag[@]}"} --profile worker-impl ${fl[@]+"${fl[@]}"} --chief "$chief" "$base" "$brief" "$W/sig-$base" "$(deadline)" "$W/$base.log" "$model" 2>&1)
    rc=$?
    heartbeat
    [ "$rc" -ne 0 ] || return 0
    if [ "$rc" -eq 124 ] && [ -n "$SERVICE" ]; then PF_REASON="preflight timed out"; return 1; fi
    line=$(printf '%s\n' "$out" | grep -v '^[[:space:]]*$' | tail -n 1 | LC_ALL=C tr -d '\000-\037' | cut -c1-200)
    PF_REASON="rc=$rc ${line:-refused}"
    return 1
}

route_grant_status() {
    GRANT_ERROR=$(python3 -I -c '
import errno
import os
import re
import stat
import sys

try:
    with open(sys.argv[1], "rb", opener=lambda path, flags: os.open(path, flags | os.O_NONBLOCK)) as grants:
        if not stat.S_ISREG(os.fstat(grants.fileno()).st_mode):
            raise OSError(errno.EINVAL, "grant log must be a regular file")
        lines = grants.read().replace(b"\r\n", b"\n").split(b"\n")
except FileNotFoundError:
    sys.exit(3)
except OSError as error:
    print(errno.errorcode.get(error.errno, type(error).__name__))
    sys.exit(2)

record = re.compile(rb"STEP-GRANT (\S+) ticket=\S+ (?:leg|session)=\S+ rule=\S+ rung=\S+ go=[A-Z2-9]{6}"
                    rb" v=1 ts=\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z host=[A-Za-z0-9._-]+ source=bypass-service kind=step-grant")
grant_id = os.fsencode(sys.argv[2])
for line in lines:
    match = record.fullmatch(line)
    if match is not None and match.group(1) == grant_id:
        sys.exit(0)
sys.exit(3)
' "$ROUTE_GRANTS" "$1" 2>&1)
    local status=$?
    case $status in
        0) return 0 ;;
        3) return 1 ;;
    esac
    GRANT_ERROR="route-step grant file cannot be read: ${GRANT_ERROR:-status $status}"
    return 2
}

require_unused_route_grant() {
    local status=0
    route_grant_status "$1" || status=$?
    case $status in
        0) REASON="route-step grant ID already issued"; return 1 ;;
        1) return 0 ;;
        *) REASON="$GRANT_ERROR"; return 1 ;;
    esac
}

check_route_step() {
    local leg session field_name
    ticket=$(field ticket); leg=$(field leg); session=$(field session)
    rule=$(field rule); rung=$(field rung); reason=$(field reason); chief=$(field chief)
    base=${1##*/}; base=${base%.req}
    if ! [[ "$base" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,119}$ ]]; then field_name=request-id
    elif ! require_unused_route_grant "$base"; then return 1
    elif ! [[ "$ticket" =~ ^[A-Z][A-Z0-9]+-[0-9]+$ ]]; then field_name=ticket
    elif ! [[ "$rule" =~ ^[A-Z][0-9]+$ ]]; then field_name=rule
    elif ! gitd cat-file blob "$HEAD_SHA:scripts/lanes/routing-table.json" |
        jq -e --arg rung "$rung" '.ladder | index($rung) != null' >/dev/null; then field_name=rung
    elif ! [[ "$reason" =~ [^[:space:]] && ! "$reason" =~ [[:cntrl:]] ]]; then field_name=reason
    elif ! [[ "$chief" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{2,119}$ ]]; then field_name=chief
    elif [[ "$leg" =~ ^[A-Za-z0-9._-]{1,120}$ && -z "$session" ]]; then scope="leg=$leg"; return 0
    elif [[ "$session" =~ ^[A-Za-z0-9._-]{1,120}$ && -z "$leg" ]]; then scope="session=$session"; return 0
    else field_name='leg-or-session'
    fi
    REASON="malformed route-step: $field_name"
    return 1
}

ss_pinned() {
    local i=0 p f
    [ -n "$SS_LIB" ] || return 1
    for p in "${SS_RELS[@]}"; do
        for f in "$REPO/$p" "$SS_LIB/${p##*/}"; do [ -n "${L_SS[$i]}" ] && [ -f "$f" ] && [ ! -L "$f" ] && [ "$(gitd hash-object --no-filters -- "$f" 2>/dev/null)" = "${L_SS[$i]}" ] || return 1; done
        i=$((i + 1))
    done
}
ss_read() {
    python3 -I - "$1" <<'PY'
import os, stat, subprocess, sys
path = sys.argv[1]
try:
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    held = os.fstat(fd)
    if not stat.S_ISREG(held.st_mode):
        sys.exit(3)
    git = ["git", "-C", os.path.dirname(path), "ls-files", "--error-unmatch", "--", ":(icase)" + os.path.basename(path)]
    env = {k: v for k, v in os.environ.items() if k != "GIT_LITERAL_PATHSPECS"}
    if subprocess.run(git, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode != 1:
        sys.exit(4)
    now = os.lstat(path)
    if (now.st_dev, now.st_ino) != (held.st_dev, held.st_ino):
        sys.exit(3)
    with os.fdopen(fd, "rb") as handle:
        sys.stdout.buffer.write(handle.read())
except OSError:
    sys.exit(3)
PY
}
ss_sync() {
    (
        set +x +v
        ss_pinned || exit 7
        # shellcheck source=scripts/lib/load-dotenv.sh
        . "$SS_LIB/load-dotenv.sh" >/dev/null 2>&1 || exit 3
        ss_root=$(_load_dotenv_primary_for "$REPO" 2>/dev/null) || exit 3
        ss_body=$(ss_read "$ss_root/.env" 2>/dev/null) || exit $?
        ss_line=$(printf '%s\n' "$ss_body" | _load_dotenv_extract - "$2" 2>/dev/null)
        ss_val=$(_load_dotenv_trim "${ss_line#*=}")
        [ -n "$ss_line" ] && [ -n "$ss_val" ] || exit 3
        [ "$1" = run ] || exit 0
        printf '%s' "$ss_val" | child "$CALLT" "$SS_LIB/himmel-secrets" put --stdin "$2" >/dev/null 2>&1 || exit 5
        printf '%s\n' "$ss_val" | child "$CALLT" "$SS_LIB/himmel-secrets" same-value "$2" >/dev/null 2>&1 || exit 6
        exit 0
    )
}
check_secret_sync() {
    local rc
    ss_name=$(field name); chief=$(field chief); recommend=$(field recommend)
    base=${1##*/}; base=${base%.req}
    if ! [[ "$base" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,119}$ ]]; then REASON="malformed secret-sync: request-id"; return 1; fi
    if ! [[ "$ss_name" =~ ^[A-Za-z_][A-Za-z0-9_]{0,63}$ ]]; then REASON="malformed secret-sync: name"; return 1; fi
    if ! [[ "$chief" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{2,119}$ ]]; then REASON="malformed secret-sync: chief"; return 1; fi
    if ! { [[ "$recommend" =~ ^(go|no)$ || "$recommend" =~ ^no:[[:print:]]{1,60}$ ]]; }; then REASON="malformed secret-sync: recommend"; return 1; fi
    ss_sync check "$ss_name"; rc=$?
    case $rc in
        0) ;;
        4) REASON="secret-sync: the .env is tracked by git, or git cannot say"; return 1 ;;
        7) REASON="secret-sync: a script it runs differs from the commit the queue started on"; return 1 ;;
        *) REASON="secret-sync: $ss_name has no value in the .env"; return 1 ;;
    esac
    case $recommend in go) word="Chief: GO" ;; no) word="Chief: NO" ;; *) word="Chief: NO — ${recommend#no:}" ;; esac
    return 0
}

check_peer_untaint() {
    local line key field_name="" seen=" "
    ut_sid=$(field session); ut_class=$(field class); ticket=$(field ticket); chief=$(field chief)
    reason=$(field reason); recommend=$(field recommend)
    base=${1##*/}; base=${base%.req}
    while IFS= read -r line || [ -n "$line" ]; do
        key=${line%%=*}
        case $line in *=*) ;; *) key="" ;; esac
        case $key in
            kind|session|class|ticket|chief|reason|recommend) ;;
            *) field_name=${key:-line}; break ;;
        esac
        case $seen in *" $key "*) field_name=$key; break ;; esac
        seen+="$key "
    done < <(printf '%s' "$REQ_TEXT")
    if [ -n "$field_name" ]; then :
    elif ! [[ "$base" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,119}$ ]]; then field_name=request-id
    elif ! [[ "$ut_sid" =~ ^[A-Za-z0-9-]{1,64}$ ]]; then field_name=session
    elif ! [[ "$ut_class" =~ ^(provisional|hard)$ ]]; then field_name=class
    elif ! [[ "$ticket" =~ ^[A-Z][A-Z0-9]+-[0-9]+$ ]]; then field_name=ticket
    elif ! [[ "$chief" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{2,119}$ ]]; then field_name=chief
    elif ! [[ "$reason" =~ ^[[:print:]]{1,120}$ ]]; then field_name=reason
    elif ! [[ "$recommend" =~ ^(go|no)$ || "$recommend" =~ ^no:[[:print:]]{1,60}$ ]]; then field_name=recommend
    else
        case $recommend in go) word="Chief: GO" ;; no) word="Chief: NO" ;; *) word="Chief: NO — ${recommend#no:}" ;; esac
        return 0
    fi
    REASON="malformed peer-untaint: $field_name"
    return 1
}

T3BASE="$HOMEDIR/.t3"
T3BIN="${BYPASSD_T3_BIN:-$HOMEDIR/.t3/bin/t3}"
T3PROJ="${BYPASSD_T3_PROJECT:-}"
if [ -z "$T3PROJ" ]; then
    T3PROJ=$(gitd rev-parse --path-format=absolute --git-common-dir 2>/dev/null) && T3PROJ=${T3PROJ%/.git}
    [ -n "$T3PROJ" ] || T3PROJ=$REPO
fi
T3SETTLE="${BYPASSD_T3_SETTLE:-30}"; [[ "$T3SETTLE" =~ ^[0-9]+(\.[0-9]+)?$ ]] || T3SETTLE=30
T3TIMEOUT="${BYPASSD_T3_TIMEOUT:-120}"; [[ "$T3TIMEOUT" =~ ^[0-9]+$ ]] || T3TIMEOUT=120
T3INST=claudeAgent_maintainer-hooks
RETASK_MARK='> RETASK (maintainer): himmel-bus carries halt or narrow only; anything wider arrives as a message in this T3 thread'
LIBCOPY="$W/t3m-lib.${L_LIB:0:12}.sh"
if [ -n "$SERVICE" ]; then T3PFX=(env -i "${CHILD_BASE[@]}"); else T3PFX=(env ${strip[@]+"${strip[@]}"}); fi
if [ "$(uname -s)" != Darwin ] && command -v setsid >/dev/null 2>&1; then
    # shellcheck disable=SC2016 # the script text expands in the child bash, by design
    GRP_LEAD=(setsid -w bash -c 'echo $$ >"$1" || exit 126; shift; exec "$@"' _)
else
    GRP_LEAD=(perl -e 'setpgrp(0,0); open(F, ">", shift) or exit 126; print F $$; close F; exec @ARGV')
fi

GRP_OUT='' GRP_TIMEOUT='' GRP_ALIVE='' GRP_PGID=''
grp_run() {
    local step=$1 bound=$2 grace=$3 in=${4:-/dev/null} pf pid t0 g0 rc
    shift 4
    pf="$W/t3m-$base.$step.pgid"; rm -f "$pf"
    GRP_OUT='' GRP_TIMEOUT='' GRP_ALIVE='' GRP_PGID=''
    "${GRP_LEAD[@]}" "$pf" "$@" <"$in" >"$pf.out" 2>"$pf.err" &
    pid=$!; t0=$(date +%s)
    while kill -0 "$pid" 2>/dev/null; do
        [ $(( $(date +%s) - t0 )) -lt "$bound" ] || { GRP_TIMEOUT=1; break; }
        heartbeat; sleep 0.1
    done
    GRP_PGID=$(cat "$pf" 2>/dev/null); [[ "$GRP_PGID" =~ ^[0-9]+$ ]] || GRP_PGID=''
    if [ -n "$GRP_TIMEOUT" ]; then
        if [ -n "$GRP_PGID" ]; then kill -TERM -- "-$GRP_PGID" 2>/dev/null; else kill -TERM "$pid" 2>/dev/null; fi
        g0=$(date +%s)
        while [ $(( $(date +%s) - g0 )) -lt "$grace" ]; do
            if [ -n "$GRP_PGID" ]; then kill -0 -- "-$GRP_PGID" 2>/dev/null || break; else kill -0 "$pid" 2>/dev/null || break; fi
            heartbeat; sleep 0.1
        done
        if [ -n "$GRP_PGID" ] && kill -0 -- "-$GRP_PGID" 2>/dev/null; then
            kill -KILL -- "-$GRP_PGID" 2>/dev/null
            log "KILLED-GROUP pgid=$GRP_PGID: t3 AppImage mount may be left behind"
        fi
        kill -KILL "$pid" 2>/dev/null
    fi
    wait "$pid" 2>/dev/null; rc=$?
    GRP_OUT=$(cat "$pf.out" 2>/dev/null)
    if [ -n "$GRP_PGID" ] && kill -0 -- "-$GRP_PGID" 2>/dev/null; then GRP_ALIVE=1; fi
    [ -n "$GRP_ALIVE" ] || rm -f "$pf"
    [ -z "$GRP_TIMEOUT" ] || rc=124
    return "$rc"
}
t3call() { local step=$1 bound=$2 grace=$3 in=$4; shift 4; grp_run "$step" "$bound" "$grace" "$in" "${T3PFX[@]}" "$T3BIN" "$@"; }
# shellcheck disable=SC2016 # the script text expands in the child bash, by design
t3m_lib() { local step=$1; shift; grp_run "$step" 10 2 "" bash -c '. "$1"; shift; "$@"' _ "$LIBCOPY" "$@"; }
t3_prep() {
    [ -n "$L_LIB" ] || { REASON="t3-maintainer-lib missing at HEAD"; return 1; }
    (umask 077; mkdir -p "$W" && gitd cat-file blob "$L_LIB" >"$W/.t3m-lib.$$" && mv -f "$W/.t3m-lib.$$" "$LIBCOPY") 2>/dev/null ||
        { REASON="cannot stage the maintainer lib"; return 1; }
}
t3_cleanup() { rm -f "$W/t3m-$1".* 2>/dev/null; }
t3_bad_key() {
    local line key seen=" "
    while IFS= read -r line || [ -n "$line" ]; do
        [ -n "$line" ] || continue
        key=${line%%=*}
        case $line in *=*) ;; *) key=line ;; esac
        case $1 in *" $key "*) ;; *) printf '%s' "$key"; return 0 ;; esac
        case $seen in *" $key "*) printf '%s' "$key"; return 0 ;; esac
        seen+="$key "
    done < <(printf '%s' "$REQ_TEXT")
    return 1
}
t3_probe() {
    if t3call "$1" 10 2 "" thread list --base-dir "$T3BASE" --project "$T3PROJ" --json && [ -z "$GRP_TIMEOUT" ]; then return 0; fi
    REASON="t3 server not reachable: open T3 Code"; return 1
}
t3_in_bucket() {
    local n=${1##*/}
    [ -n "$1" ] && [ "$1" = "$BUCKET/$n" ] && [ ! -L "$1" ] && [ -f "$1" ]
}
t3_ticket_ok() { [[ "$ticket" =~ ^[A-Z][A-Z0-9]+-[0-9]+$ ]]; }
t3_recommend_word() {
    [[ "$recommend" =~ ^(go|no)$ || "$recommend" =~ ^no:[[:print:]]{1,60}$ ]] || return 1
    case $recommend in go) word="Chief: GO" ;; no) word="Chief: NO" ;; *) word="Chief: NO — ${recommend#no:}" ;; esac
}

check_t3_maintainer_launch() {
    local bad why="" line mre act sz bn kt dflt
    REASON=""
    ticket=$(field ticket); brief=$(field brief); model=$(field model); effort=$(field effort); branch=$(field branch)
    chief=$(field chief); recommend=$(field recommend); blocks=$(field blocks); decision=$(field decision)
    base=${1##*/}; base=${base%.req}
    if bad=$(t3_bad_key " kind ticket brief model effort branch chief recommend blocks decision "); then REASON="malformed: $bad"; return 1; fi
    [[ "$base" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,119}$ ]] || why+="${why:+, }request-id"
    t3_ticket_ok || why+="${why:+, }ticket"
    model_ok || why+="${why:+, }model"
    [[ "$effort" =~ ^(low|medium|high|xhigh)$ ]] || why+="${why:+, }effort"
    [[ "$branch" =~ ^[a-z0-9][a-z0-9._/-]{0,80}$ ]] && gitd check-ref-format "refs/heads/$branch" 2>/dev/null || why+="${why:+, }branch"
    [[ "$chief" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{2,119}$ ]] || why+="${why:+, }chief"
    t3_recommend_word || why+="${why:+, }recommend"
    [[ -z "$blocks" || "$blocks" =~ ^#[0-9]+([ ]#[0-9]+)*$ ]] || why+="${why:+, }blocks"
    [[ -z "$decision" || "$decision" =~ ^[0-9]+$ ]] || why+="${why:+, }decision"
    t3_in_bucket "$brief" || why+="${why:+, }brief-path"
    if [ -n "$why" ]; then REASON="malformed: $why"; return 1; fi
    sz=$(wc -c <"$brief" 2>/dev/null | tr -d '[:space:]')
    [[ "$sz" =~ ^[0-9]+$ ]] && [ "$sz" -le 100000 ] || { REASON="brief is missing or over 100000 bytes"; return 1; }
    line=$(head -n 1 "$brief")
    [[ "$line" =~ ^ROUTE:\ [A-Za-z0-9][A-Za-z0-9\ :._-]*$ ]] || { REASON="brief has no ROUTE: first line"; return 1; }
    line=$(head -n 60 "$brief" | grep -E '^[>* -]*\*\*Maintainer:\*\*' | head -n 1)
    mre='^[>* -]*\*\*Maintainer:\*\*[[:space:]]+([A-Za-z0-9][A-Za-z0-9-]*)[[:space:]]+—[[:space:]]+(.*[^[:space:]])[[:space:]]*$'
    act=''; [[ $line =~ $mre ]] && act=${BASH_REMATCH[1]}
    [ "$act" = hook-edit ] || { REASON="brief has no Maintainer: hook-edit line"; return 1; }
    bn=${brief##*/}; kt=$(printf '%s' "$bn" | sed -n 's/^\([A-Z][A-Z0-9]*-[0-9][0-9]*\).*/\1/p')
    [ "$kt" = "$ticket" ] || { REASON="brief ticket does not match ticket="; return 1; }
    grep -Fxq -- "$RETASK_MARK" "$brief" || { REASON="brief has no RETASK (maintainer) marker line"; return 1; }
    t3_prep || return 1
    dflt=$(gitd for-each-ref "refs/heads/$branch" 2>/dev/null) || { REASON="cannot read local branches"; return 1; }
    [ -z "$dflt" ] || { REASON="branch exists locally"; return 1; }
    grp_run lsremote 60 5 "" "${T3PFX[@]}" git --no-replace-objects -C "$REPO" ls-remote --heads origin "refs/heads/$branch" && [ -z "$GRP_TIMEOUT" ] ||
        { REASON="cannot read origin"; return 1; }
    [ -z "$GRP_OUT" ] || { REASON="branch exists on origin"; return 1; }
    t3m_lib instok t3m_instance_ok "$T3INST" || { REASON="instance not provisioned: run S0/S1"; return 1; }
    if [ "${2:-}" != after ]; then
        if ! grp_run preflight 120 5 "" "${T3PFX[@]}" bash "$REPO/scripts/t3/launch-preflight.sh" check "$brief" --model "$model" --effort "$effort" --instance "$T3INST" --profile maintainer-hooks; then
            line=$(tail -n 1 "$W/t3m-$base.preflight.pgid.err" 2>/dev/null | LC_ALL=C tr -d '\000-\037' | cut -c1-200)
            REASON="REFUSED-PREFLIGHT ${line:-refused}"; return 1
        fi
        title="$ticket hook-edit $branch"
        dflt=$(gitd symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null); dflt=${dflt#origin/}; dflt=${dflt:-main}
        grp_run fetch 60 5 "" "${T3PFX[@]}" git --no-replace-objects -C "$REPO" fetch -q origin "$dflt" && [ -z "$GRP_TIMEOUT" ] ||
            { REASON="cannot fetch origin/$dflt"; return 1; }
        bsha=$(gitd rev-parse --verify -q "refs/remotes/origin/$dflt^{commit}" 2>/dev/null) && [ -n "$bsha" ] || { REASON="cannot read origin/$dflt"; return 1; }
        bdflt=$dflt
    fi
    t3_probe check7 || return 1
    return 0
}

check_t3_maintainer_send() {
    local bad why="" sz
    REASON=""
    ticket=$(field ticket); thread=$(field thread); message=$(field message); chief=$(field chief)
    recommend=$(field recommend); decision=$(field decision)
    base=${1##*/}; base=${base%.req}
    if bad=$(t3_bad_key " kind ticket thread message chief recommend decision "); then REASON="malformed: $bad"; return 1; fi
    [[ "$base" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,119}$ ]] || why+="${why:+, }request-id"
    t3_ticket_ok || why+="${why:+, }ticket"
    [[ "$thread" =~ ^[A-Za-z0-9:%-]{1,512}$ ]] || why+="${why:+, }thread"
    [[ "$chief" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{2,119}$ ]] || why+="${why:+, }chief"
    t3_recommend_word || why+="${why:+, }recommend"
    [[ -z "$decision" || "$decision" =~ ^[0-9]+$ ]] || why+="${why:+, }decision"
    t3_in_bucket "$message" || why+="${why:+, }message-path"
    if [ -n "$why" ]; then REASON="malformed: $why"; return 1; fi
    sz=$(wc -c <"$message" 2>/dev/null | tr -d '[:space:]')
    [[ "$sz" =~ ^[0-9]+$ ]] && [ "$sz" -gt 0 ] && [ "$sz" -le 100000 ] || { REASON="message is empty or over 100000 bytes"; return 1; }
    msize=$sz
    t3_prep || return 1
    t3m_lib tinst t3m_thread_instance "$thread"; case $? in
        0) [ "$GRP_OUT" = "$T3INST" ] || { REASON="not a maintainer-hooks thread"; return 1; } ;;
        3) REASON="thread unknown"; return 1 ;;
        *) REASON="not a maintainer-hooks thread"; return 1 ;;
    esac
    t3m_lib instok t3m_instance_ok "$T3INST" || { REASON="instance not provisioned: run S0/S1"; return 1; }
    t3m_lib fwt t3m_thread_field "$thread" '$.worktreePath' || { REASON="thread is not on a linked worktree"; return 1; }
    s_wt=$GRP_OUT
    t3m_lib fbr t3m_thread_field "$thread" '$.branch' || { REASON="thread has no branch"; return 1; }
    s_branch=$GRP_OUT
    if [ "${2:-}" = after ]; then
        [ "$s_wt" = "$ask_wt" ] && [ "$s_branch" = "$ask_branch" ] || { REASON="the thread moved since the ask"; return 1; }
    else
        t3m_lib ftitle t3m_thread_field "$thread" '$.title' || GRP_OUT='?'
        s_title=$(printf '%s' "$GRP_OUT" | LC_ALL=C tr -d '\000-\037')
        [ "${#s_title}" -le 120 ] || { REASON="thread title is over 120 characters"; return 1; }
    fi
    t3_probe check7 || return 1
    return 0
}

file_id() { stat -c '%i %s' "$1" 2>/dev/null || stat -f '%i %z' "$1" 2>/dev/null; }
file_mtime() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null; }
real_dir_or_absent() { { [ ! -e "$1" ] && [ ! -L "$1" ]; } || { [ -d "$1" ] && [ ! -L "$1" ]; }; }

untaint_snapshot() {
    local sid=$1 tdir="$PEERS/taint" nf="$PEERS/nonces/$1" f b rec line id h now m din="" recs="" oldest=0
    UT_CLASS="" UT_ENTRIES=() UT_PAIRS="" UT_NPAIRS=0 UT_RECORDS="" UT_OLDEST=0 UT_DIGEST=""
    if [ ! -e "$tdir" ] && [ ! -L "$tdir" ]; then REASON="nothing to clear"; return 1; fi
    if [ ! -d "$tdir" ] || [ -L "$tdir" ]; then REASON="taint state unexpected"; return 1; fi
    for f in "$tdir/$sid" "$tdir/$sid".pending.*; do
        [ -e "$f" ] || [ -L "$f" ] || continue
        b=${f##*/}
        if ! [[ "$b" =~ ^${sid}(\.pending\.[A-Za-z0-9._-]{1,64})?$ ]] || [ -L "$f" ] || [ ! -f "$f" ]; then
            REASON="taint state unexpected"; return 1
        fi
        UT_ENTRIES+=("$f")
    done
    if [ "${#UT_ENTRIES[@]}" -eq 0 ]; then REASON="nothing to clear"; return 1; fi
    UT_CLASS=provisional
    [ ! -e "$tdir/$sid" ] || UT_CLASS=hard
    if ! real_dir_or_absent "$PEERS/nonces" || ! real_dir_or_absent "$PEERS/approved"; then REASON="taint state unexpected"; return 1; fi
    if [ -e "$nf" ] || [ -L "$nf" ]; then
        if [ -L "$nf" ] || [ ! -f "$nf" ]; then REASON="taint state unexpected"; return 1; fi
        while IFS= read -r line || [ -n "$line" ]; do
            [[ "$line" =~ ^[0-9a-f]{16}\ [0-9a-f]{16}$ ]] || { REASON="taint state unexpected"; return 1; }
        done <"$nf" || { REASON="taint state unexpected"; return 1; }
        UT_PAIRS=$(LC_ALL=C sort -u "$nf") || { REASON="taint state unexpected"; return 1; }
        UT_NPAIRS=$(printf '%s\n' "$UT_PAIRS" | grep -c .)
    fi
    now=$(date +%s)
    for f in "${UT_ENTRIES[@]}"; do
        b=${f##*/}
        rec=$(head -c 64 "$f" 2>/dev/null | head -n 1)
        if [ "$b" = "$sid" ]; then
            if [ -z "$rec" ]; then rec="verified read"
            elif [[ "$rec" =~ ^[a-z_]{1,40}$ ]]; then rec="Antigravity assumed taint ($rec)"
            else rec="unrecognised"; fi
        elif [[ "${b#"$sid".pending.}" =~ ^agy-([0-9]+)$ ]]; then rec="Antigravity step ${BASH_REMATCH[1]}"
        elif [ -z "$rec" ]; then rec="no record"
        elif ! [[ "$rec" =~ ^(runner-missing|rc=[0-9]{1,3}|taint-write-failed|uninspectable)$ ]]; then rec="unrecognised"; fi
        case "; $recs;" in *"; $rec;"*) ;; *) recs+="${recs:+; }$rec" ;; esac
        id=$(file_id "$f") && h=$(sha256_of "$f") && [ ${#h} -eq 64 ] || { REASON="taint state unexpected"; return 1; }
        din+="$b $id $h"$'\n'
        m=$(file_mtime "$f") || m=$now
        [ $((now - m)) -le "$oldest" ] || oldest=$((now - m))
    done
    UT_RECORDS=$recs UT_OLDEST=$oldest
    UT_DIGEST=$(sha256_text "$din$UT_CLASS"$'\n'"$UT_PAIRS")
    [ ${#UT_DIGEST} -eq 64 ] || { REASON="taint state unexpected"; return 1; }
    return 0
}

untaint_ask_text() {
    local head="clear peer taint" what="provisional mark" pairs="$UT_NPAIRS envelopes recorded"
    [ "$UT_CLASS" != hard ] || { head="clear HARD peer taint"; what="HARD taint"; }
    if [ "$UT_NPAIRS" -gt 0 ]; then pairs+=": this clear approves them, so a resume will not re-taint"
    elif [ "$UT_CLASS" = hard ]; then pairs="no envelopes recorded: a later resume may re-taint"; fi
    printf 'go %s → %s · no %s → keep it\n%s session %s · chief %s\n%s: %s files, oldest %s h (%s) · %s\nReason: %s\n%s\nExpires 6 h' \
        "$code" "$head" "$code" "$ticket" "$ut_sid" "$chief" "$what" "${#UT_ENTRIES[@]}" "$((UT_OLDEST / 3600))" "$UT_RECORDS" "$pairs" "$reason" "$word"
}

check_request() {
    local f row in_reg text tier src why="" fl=()
    REASON=""
    request_kind=$(field kind)
    if [ "$request_kind" = route-step ]; then check_route_step "$1"; return; fi
    if [ "$request_kind" = peer-untaint ]; then check_peer_untaint "$1"; return; fi
    if [ "$request_kind" = secret-sync ]; then check_secret_sync "$1"; return; fi
    if [ "$request_kind" = t3-maintainer-launch ]; then check_t3_maintainer_launch "$1" "${2:-}"; return; fi
    if [ "$request_kind" = t3-maintainer-send ]; then check_t3_maintainer_send "$1" "${2:-}"; return; fi
    if [ -n "$request_kind" ]; then REASON="unknown kind"; return 1; fi
    brief=$(field brief); model=$(field model); chief=$(field chief)
    flags=$(field flags); effort=$(field effort); decision=$(field decision)
    api_account=$(field api_account); blocks=$(field blocks); recommend=$(field recommend); brake=$(field brake)
    [ -n "$flags" ] || flags=HIMMEL_HOOK_INTEGRITY_BYPASS_OK
    base=$(basename "$brief" .md)
    [[ "$brief" == "$BUCKET/$base.md" && ! -L "$brief" && -f "$brief" ]] || why+="${why:+, }brief-path"
    [[ "$base" =~ ^[A-Z][A-Z0-9]+-[0-9]+-[A-Z]{1,2}[0-9]+[a-z]?-[A-Za-z0-9.-]+$ ]] || why+="${why:+, }brief-name"
    model_ok || why+="${why:+, }model"
    [[ "$chief" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{2,119}$ ]] || why+="${why:+, }chief"
    [[ -z "$effort" || "$effort" =~ ^(low|medium|high|xhigh)$ ]] || why+="${why:+, }effort"
    [[ -z "$api_account" || "$api_account" =~ ^([ABCD]|auto)$ ]] || why+="${why:+, }api_account"
    [[ -z "$blocks" || "$blocks" =~ ^#[0-9]+([ ]#[0-9]+)*$ ]] || why+="${why:+, }blocks"
    [[ "$recommend" =~ ^(go|no)$ || "$recommend" =~ ^no:[[:print:]]{1,60}$ ]] || why+="${why:+, }recommend"
    [[ -z "$brake" || "$brake" == off ]] || why+="${why:+, }brake"
    if [ -n "$why" ]; then REASON="malformed: $why"; return 1; fi
    envs=(); bad=""; names=""; skips=""; paid=""; undecided=""
    IFS=, read -ra fl <<<"$flags"
    [ "${#fl[@]}" -le 5 ] || bad="more than 5 flags"
    for f in "${fl[@]}"; do
        [ -z "$bad" ] || break
        row=""; in_reg=0; text=""
        if [[ "$f" =~ ^[A-Z][A-Z0-9_]*$ ]]; then
            row=$(printf '%s\n' "$TIER_ROWS" | awk -F'\t' -v n="$f" '$1 == n { print; exit }')
            grep -qxF -- "$f" <<<"$REG_NAMES" && in_reg=1
            text=$(jq -r --arg n "$f" '[.flags[] | select(.name == $n) | .bypasses][0] // empty' <<<"$REG_JSON")
        fi
        tier=$(printf '%s' "$row" | cut -f2); src=$(printf '%s' "$row" | cut -f3)
        if [ "$in_reg" = 0 ] && [ "$src" != eval ]; then bad="flag $f is not in bypass-flags.json"
        elif [ -z "$tier" ]; then bad="flag $f has no tier row"
        elif [ "$tier" = none ]; then bad="flag $f is not a switch"
        elif [ "$tier" = floor ]; then bad="flag $f is floor: launch it from your own shell"
        else
            envs+=("$f=1"); names+="${names:+, }$f"; skips+="${skips:+, }$f"
            [[ "$text" =~ hooks/([A-Za-z0-9_-]+)\.sh ]] && skips+=" (skips ${BASH_REMATCH[1]})"
            if [ "$tier" = decision ]; then
                [ -n "$undecided" ] || undecided=$f
                [ "$f" != HIMMEL_BILLED_OK ] || paid=1
            fi
        fi
    done
    [ -z "$bad" ] || { REASON=$bad; return 1; }
    tags=""
    if [ -n "$undecided" ]; then
        [[ "$decision" =~ ^[0-9]+$ ]] || { REASON="$undecided needs decision=<operator decision number>"; return 1; }
        tags="DECISION $decision"
        [ -z "$paid" ] || tags+=" · PAID RUN"
    fi
    [ -z "$effort" ] || envs+=("WORKER_SESSION_EFFORT=$effort")
    [ -z "$api_account" ] || { envs+=("WORKER_SESSION_API_LANE=on" "WORKER_SESSION_API_ACCOUNT=$api_account"); tags+="${tags:+ · }API account $api_account"; }
    [ -z "$blocks" ] || tags+="${tags:+ · }Blocks PRs: $blocks"
    brake_flag=()
    [ -z "$brake" ] || { brake_flag=(--brake-off); tags+="${tags:+ · }HOURLY BRAKE OFF (this launch only)"; }
    flag_line="flag"; [ "${#fl[@]}" -eq 1 ] || flag_line="flags"
    if [ "${#skips}" -le $(( 199 - ${#flag_line} )) ]; then flag_line+=" $skips"; else flag_line+=" $names"; fi
    case $recommend in go) word="Chief: GO" ;; no) word="Chief: NO" ;; *) word="Chief: NO — ${recommend#no:}" ;; esac
    return 0
}

stale_now() {
    local i=0 p c="" now=()
    STALE_CAUSE=""
    CURRENT=$(code_ids "$(gitd rev-parse --verify -q HEAD 2>/dev/null)") || { CURRENT=unreadable STALE_CAUSE="cannot read HEAD"; return 0; }
    [ "$CURRENT" != "$LOADED" ] || return 1
    IFS=/ read -ra now <<<"$CURRENT"
    for p in "${WATCHED[@]}"; do
        [ "${now[$i]}" = "${L_IDS[$i]}" ] || c+="${c:+, }${p##*/}"
        i=$((i + 1))
    done
    STALE_CAUSE="$c changed"
}
# systemd gives up after StartLimitBurst starts: https://www.freedesktop.org/software/systemd/man/latest/systemd.unit.html#StartLimitIntervalSec=interval
RESTART_WAIT="${BYPASSD_RESTART_WAIT:-150}"
RESTART_AT=$(( $(date +%s) + RESTART_WAIT )) RESTART_TOLD=''
self_restart() {
    local out="no operator id in $ACCESS" wp=()
    [ "$until" = forever ] || return 1
    [ "$(date +%s)" -ge "$RESTART_AT" ] || { [ -z "$RESTART_TOLD" ]; return; }
    case $- in *p*) wp=(-p) ;; esac
    heartbeat
    if (read_op) && ! out=$(dirty_watched) && out=$(timeout -k 2 "$CALLT" "$BASH" ${wp[@]+"${wp[@]}"} "$REPO/$SELF_REL" --check --bucket "$BUCKET" 2>&1); then # gnu-ok: every service start sources portable-timeout.sh
        log "SELF-RESTART between requests, exit 75 ($STALE_CAUSE)"
        : >"$Q/.restarting"
        exit 75
    fi
    heartbeat
    RESTART_AT=$(( $(date +%s) + RESTART_WAIT ))
    [ -z "$RESTART_TOLD" ] || return 1
    RESTART_TOLD=1
    out=$(printf '%s\n' "${out:-the start check timed out}" | tail -n 1 | LC_ALL=C tr -d '\000-\037' | cut -c1-200)
    log "SELF-RESTART blocked: $out"
    send bypass-failed "bypass-launchd runs older code than its checkout ($STALE_CAUSE), and the new code fails its start check: $out. It reads no request until that is fixed; it tries again every $RESTART_WAIT s." # t13b-ok: operator-facing text naming the existing bypass daemon, no process is started
    return 1
}
HOLDING='' TOLD=''
short_ids() { sed -E 's/([0-9a-f]{12})[0-9a-f]+/\1/g' <<<"$1"; }
hold() {
    HOLDING=1
    printf 'cause=%s\nsince=%s\nloaded=%s\ncheckout=%s\n' "$STALE_CAUSE" "$(date -u +%FT%TZ)" "$(short_ids "$LOADED")" "$(short_ids "$CURRENT")" >"$Q/.hold"
    log "STALE hold loaded=$(short_ids "$LOADED") checkout=$(short_ids "$CURRENT") ($STALE_CAUSE)"
    [ "$until" != forever ] || return 0
    if [ -n "$SERVICE" ]; then
        send bypass-failed "bypass-launchd runs older code than its checkout ($STALE_CAUSE). It reads no request until it restarts: run \`himmelctl bypass restart\` (himmel-update restarts it too)." # t13b-ok: operator-facing text naming the existing bypass daemon, no process is started
    else
    send bypass-failed "bypass-launchd runs older code than its checkout ($STALE_CAUSE). It reads no request until you restart it: touch $Q/stop, wait for \`stop file\` in daemon.log, remove stop, start it again." # t13b-ok: operator-facing text naming the existing bypass daemon, no process is started
    fi
}
tell_held() {
    local req n
    for req in "$Q"/*.req; do
        [ -e "$req" ] || continue
        n=$(basename "$req")
        ! grep -qxF -- "$n" <<<"$TOLD" || continue
        TOLD+="$n"$'\n'
        send bypass-failed "bypass request $n waits: the daemon needs a restart" # t13b-ok: operator-facing text naming the existing bypass daemon, no process is started
    done
}

LOCK="$Q/.lock.pid"
lock_owner_alive() {
    local args re='(^|[ /])bypass-launchd\.sh'
    [ -n "$1" ] && kill -0 "$1" 2>/dev/null && args=$(ps -p "$1" -o args= 2>/dev/null) && [[ $args =~ $re ]]
}
refuse_dead_reclaim_link() {
    echo "bypass-launchd: $1 was left by a starter that died; remove it and start again" >&2
    return 2
}
reclaim_stale_lock() {
    local seen=$1 cur rc=1 rl="$LOCK.reclaim"
    if ! ln -s "$$" "$rl" 2>/dev/null; then
        lock_owner_alive "$(readlink "$rl" 2>/dev/null)" && return 1
        refuse_dead_reclaim_link "$rl"
        return
    fi
    cur=$(readlink "$LOCK" 2>/dev/null)
    if [ "$cur" = "$seen" ] || [ -z "$cur" ]; then
        [ -z "$cur" ] || rm -f "$LOCK"
        ln -s "$$" "$LOCK" 2>/dev/null && rc=0
    fi
    rm -f "$rl"
    return $rc
}
take_lock() {
    local seen
    ln -s "$$" "$LOCK" 2>/dev/null && return 0
    seen=$(readlink "$LOCK" 2>/dev/null)
    ! lock_owner_alive "$seen" || return 1
    reclaim_stale_lock "$seen"
}
release_lock() { [ "$(readlink "$LOCK" 2>/dev/null)" = "$$" ] && rm -f "$LOCK"; }

if [ -n "$CHECK" ]; then
    rc=0
    if [ -n "$REQ_FILE" ]; then
        [ -f "$REQ_FILE" ] || die "--request $REQ_FILE is not a file"
        if req_load "$REQ_FILE" && check_request "$REQ_FILE"; then echo accepted; else echo "refused: ${REASON:-request unreadable}"; rc=1; fi
    fi
    owner=$(readlink "$LOCK" 2>/dev/null)
    if lock_owner_alive "$owner"; then
        cause=""; [ -f "$Q/.hold" ] && cause=$(sed -n 's/^cause=//p' "$Q/.hold" | head -n 1)
        echo "daemon: live pid=$owner${cause:+, holding ($cause)}" # t13b-ok: operator-facing text naming the existing bypass daemon, no process is started
    else
        echo "daemon: none" # t13b-ok: operator-facing text naming the existing bypass daemon, no process is started
    fi
    exit "$rc"
fi

EXPIRY_FILE="$Q/.expiry"
RENEW_CODE='' RENEW_POS=0 RENEW_ASKED=0 RENEW_DECLINED=''
iso_of() { date -u -d "@$1" '+%Y-%m-%d %H:%M UTC' 2>/dev/null || date -u -r "$1" '+%Y-%m-%d %H:%M UTC'; }
write_expiry() {
    local tmp="$Q/.expiry.$$" shown=$EXPIRES
    [ "$until" != forever ] || shown=forever
    rm -f "$tmp" 2>/dev/null
    if ! { ( set -C; umask 077; printf 'expires=%s\nuntil=%s\nrenew=%s\npid=%s\n' "$shown" "$until" "${RENEW:-none}" "$$" >"$tmp" ) 2>/dev/null \
        && mv -f "$tmp" "$EXPIRY_FILE" 2>/dev/null; }; then # prim-ok: prim.sh would be one more unpinned file to source
        rm -f "$tmp"; log "expiry file not written"
    fi
}
renew_lease() {
    EXPIRES=$(( $(date +%s) + LEASE ))
    RENEW_CODE='' RENEW_DECLINED=''
    write_expiry
    log "RENEWED $1 until=$(iso_of "$EXPIRES")"
}
renew_ask() {
    RENEW_CODE=$(head -c 1024 /dev/urandom | LC_ALL=C tr -dc 'A-Z2-9' | head -c 6)
    RENEW_POS=$(wc -c 2>/dev/null <"$INBOUND") || RENEW_POS=0; RENEW_POS=${RENEW_POS//[[:space:]]/}
    RENEW_ASKED=$(date +%s)
    log "ASK renew until=$(iso_of "$EXPIRES")"
    send bypass-ask "go $RENEW_CODE → renew away launches for $((LEASE / 86400)) days · no $RENEW_CODE → let them end
Away launches end $(iso_of "$EXPIRES").
After that they stop and cannot be restarted from Telegram: start them again from your own terminal.
Expires 6 h"
}
renew_tick() {
    [ -n "$RENEW" ] || return 0
    local now left hit
    now=$(date +%s); left=$(( EXPIRES - now ))
    [ "$left" -gt 0 ] && [ "$left" -le "$RENEW_WIN" ] || return 0
    if [ "$RENEW" = auto ]; then
        renew_lease auto
        send bypass-result "Away launches renewed automatically until $(iso_of "$EXPIRES")."
        return 0
    fi
    [ -z "$RENEW_DECLINED" ] || return 0
    if [ -z "$RENEW_CODE" ]; then renew_ask; return 0; fi
    hit=$(tail -c +"$((RENEW_POS + 1))" "$INBOUND" 2>/dev/null | jq -r --argjson op "$OP" --arg c "$RENEW_CODE" --arg gg "$GG" \
        'select(.from == $op and (.chat_id == $op or ($gg != "" and (.chat_id | tostring) == $gg)) and .forwarded != true and .sender_chat == null) | (.text // "") | ascii_downcase | gsub("^\\s+|\\s+$"; "") | gsub("\\s+"; " ") |
         select(. == ("go " + ($c|ascii_downcase)) or . == ("no " + ($c|ascii_downcase)))' 2>/dev/null | tail -n 1)
    case "$hit" in
        go\ *) [ "$(date +%s)" -lt "$EXPIRES" ] || return 0; renew_lease tap;send bypass-result "Away launches renewed until $(iso_of "$EXPIRES")." ;;
        no\ *) RENEW_DECLINED=1 RENEW_CODE=''; log "RENEW-DECLINED until=$(iso_of "$EXPIRES")"; send bypass-result "Away launches will end $(iso_of "$EXPIRES"); not renewed." ;;
        *) [ $(( now - RENEW_ASKED )) -lt "$TTL" ] || renew_ask ;;
    esac
    return 0
}

take_lock; lock_rc=$?
[ "$lock_rc" -ne 2 ] || exit 2
[ "$lock_rc" -eq 0 ] || { echo "bypass-launchd: already running"; exit 3; }
trap 'release_lock; cleanup_ss' EXIT
rm -f "$Q/.hold"
if [ -n "$SERVICE" ]; then
    printf '%s\n' "$LOADED" >"$Q/.loaded"
    [ -z "${NOTIFY_SOCKET:-}" ] || systemd-notify --ready >/dev/null 2>&1 || true
    heartbeat
fi
rm -f "$Q/.restarting"
write_expiry
log "start pid=$$ until=$until${RENEW:+ renew=$RENEW} head=${HEAD_SHA:0:12} self=${L_SELF:0:12} registry=${L_REG:0:12} tiers=${L_TIERS:0:12} grantable=$grantable lib=${L_LIB:0:12}${SERVICE:+ access=$ACCESS bridge=${INBOUND%/inbound.jsonl} home=$HOMEDIR}"
if [ -n "$SERVICE" ] && { [ -z "${NOTIFY_SOCKET:-}" ] || [ "$(uname -s)" = Darwin ]; }; then
    wp=(); case $- in *p*) wp=(-p) ;; esac
    "$BASH" ${wp[@]+"${wp[@]}"} "$0" --watch "$$" "$Q/.heartbeat" "$WSECS" "$WTICK" >/dev/null 2>&1 &
    log "watchdog pid=$!"
fi
for held in "$Q"/*.req.held; do
    [ -e "$held" ] || continue
    req=${held%.held}; rm -f "$held"
    [ ! -f "$req.pending" ] || mv "$req.pending" "$req"
    log "REQUEUE ${req##*/} (a held go does not survive a restart)"
done

for pend in "$Q"/*.req.pending; do
    [ -e "$pend" ] || continue
    req=${pend%.pending}
    if [ -L "$pend" ] || [ ! -f "$pend" ]; then
        mv "$pend" "$req.refused"; log "REFUSED ${req##*/} (the pending entry is not a regular file)"
        continue
    fi
    pkind=''
    ! req_load "$pend" || pkind=$(field kind)
    if [ "$pkind" = route-step ]; then
        route_id=${req##*/}; route_id=${route_id%.req}
        grant_status=0
        route_grant_status "$route_id" || grant_status=$?
        case $grant_status in
            0) mv "$pend" "$req.done"; log "RECOVERED ${req##*/} (route-step grant already recorded)" ;;
            1) mv "$pend" "$req.failed"; log "INTERRUPTED ${req##*/} (route-step request in flight at restart; file a new request)" ;;
            *) log "REFUSED recovery ${req##*/} ($GRANT_ERROR)" ;;
        esac
    elif grep -q '^granted_at=' "$pend" 2>/dev/null; then
        rb=${req##*/}; rb=${rb%.req}
        if [ "$pkind" = t3-maintainer-launch ] || [ "$pkind" = t3-maintainer-send ]; then
            for pgf in "$W/t3m-$rb".*.pgid; do
                [ -f "$pgf" ] || continue
                opg=$(cat "$pgf" 2>/dev/null)
                [[ "$opg" =~ ^[1-9][0-9]*$ ]] && kill -KILL -- "-$opg" 2>/dev/null
            done
        fi
        mv "$pend" "$req.failed"
        if [ "$pkind" = t3-maintainer-launch ] || [ "$pkind" = t3-maintainer-send ]; then
            rm -f "$W/t3m-$rb".* 2>/dev/null
            what="T3 UI"; [ "$pkind" = t3-maintainer-send ] && what="T3 thread"
            log "INTERRUPTED ${req##*/} (a go was granted before the restart and the $pkind call may have run; file a new request)"
            send bypass-failed "bypass request ${req##*/}: the daemon restarted after your go; check the $what before filing again. It was not re-run." # t13b-ok: operator-facing text naming the existing bypass daemon, no process is started
        elif [ "$pkind" = secret-sync ]; then
            log "INTERRUPTED ${req##*/} (a go was granted before the restart and the keyring write may have run; file a new request)"
            send bypass-failed "bypass secret-sync ${req##*/}: the daemon restarted after your go; the key may or may not be stored. It was not re-run; file a new request." # t13b-ok: operator-facing text naming the existing bypass daemon, no process is started
        elif [ "$pkind" = peer-untaint ]; then
            log "INTERRUPTED ${req##*/} (a go was granted before the restart and the taint may be partly cleared; file a new request)"
            send bypass-failed "Peer taint request ${req##*/}: the daemon restarted after your go; the taint may be partly cleared; file a new request if the session is still restricted." # t13b-ok: operator-facing text naming the existing bypass daemon, no process is started
        else
            log "INTERRUPTED ${req##*/} (a go was granted before the restart and the launch may have run; file a new request)"
            send bypass-failed "bypass request ${req##*/}: the daemon restarted after your go, the launch may have run. It was not re-run; check the fleet and file a new request if needed." # t13b-ok: the long-running bypass daemon is this ticket's deliverable; this line names or manages it
        fi
    else
        rb=${req##*/}; rm -f "$W/t3m-${rb%.req}".* 2>/dev/null
        mv "$pend" "$req"; log "REQUEUE ${req##*/} (an ask in flight does not survive a restart)"
    fi
done

US=$'\037' HELD=()
after_route_go() {
    local req=$1 code=$2 stamp grant_host
    if ! live; then
        mv "$req.pending" "$req.refused"; log "REFUSED after go $base (stop or expiry)"
        send bypass-refusal "Route step $base: refused after your go because the queue stopped."; return 0
    fi
    if stale_now; then
        mv "$req.pending" "$req"; log "STALE after go $base: go not used, re-queued"
        send bypass-refusal "Route step $base: your go was not used. The request waits for a restart."
        hold; return 3
    fi
    if ! require_unused_route_grant "$base"; then
        mv "$req.pending" "$req.refused"; log "REFUSED after go $base ($REASON)"
        send bypass-refusal "Route step $base: $REASON."; return 0
    fi
    if ! stamp=$(date -u +%FT%TZ) || ! grant_host=$(hostname) || ! [[ "$grant_host" =~ ^[A-Za-z0-9._-]+$ ]] ||
        ! (umask 077; mkdir -p "$(dirname "$ROUTE_GRANTS")" &&
        printf 'STEP-GRANT %s ticket=%s %s rule=%s rung=%s go=%s v=1 ts=%s host=%s source=bypass-service kind=step-grant\n' \
            "$base" "$ticket" "$scope" "$rule" "$rung" "$code" "$stamp" "$grant_host" >>"$ROUTE_GRANTS"); then
        mv "$req.pending" "$req.failed"; log "GRANT-NOT-RECORDED $base"
        send bypass-failed "Route step $base: your go could not be recorded. File a new request."; return 0
    fi
    mv "$req.pending" "$req.done"
    log "GRANT $base ticket=$ticket $scope rule=$rule rung=$rung go=$code"
    send bypass-result "Route step $base: grant recorded."
    return 0
}

ut_fail() {
    mv "$1.pending" "$1.failed"; log "UNTAINT-FAILED $base session=$ut_sid $2"
    send bypass-failed "Peer taint of $ut_sid: $2"
}

ut_record_grant() {
    printf 'granted_at=%s\ngo=%s\nsnap=%s\n' "$(date -u +%FT%TZ)" "$2" "${AK_DIGEST:0:12}" >>"$1.pending" ||
        { ut_fail "$1" "your go was not recorded (the request file cannot be written), so nothing was cleared. File a new request."; return 1; }
}

ut_write_union() {
    local old=""
    case $1 in "$PEERS"/approved/*) ;; *) return 1 ;; esac
    [ ! -f "$1" ] || old=$(cat "$1") || return 1
    { printf '%s\n' "$old" | grep -E '^[0-9a-f]{16} [0-9a-f]{16}$'; printf '%s\n' "$AK_PAIRS"; } | LC_ALL=C sort -u >"$2" && mv -f -- "$2" "$1"
}

ut_approve() {
    local adir="$PEERS/approved" af why=""
    af="$adir/$ut_sid"
    if [ ! -e "$adir" ] && [ ! -L "$adir" ]; then mkdir -m 700 "$adir" 2>/dev/null || why="the approved directory could not be created"; fi
    if [ -n "$why" ]; then :
    elif [ ! -d "$adir" ] || [ -L "$adir" ]; then why="approved is not a real directory"
    elif { [ -e "$af" ] || [ -L "$af" ]; } && { [ ! -f "$af" ] || [ -L "$af" ]; }; then why="approved/$ut_sid is not a regular file"
    elif [ -n "$AK_PAIRS" ] && ! ut_write_union "$af" "$adir/.$ut_sid.tmp.$$"; then rm -f "$adir/.$ut_sid.tmp.$$"; why="approved/$ut_sid could not be written"
    fi
    [ -z "$why" ] || { ut_fail "$1" "$why; nothing was removed. File a new request."; return 1; }
}

ut_remove() {
    local f left=0
    if [ ! -d "$PEERS/taint" ] || [ -L "$PEERS/taint" ]; then
        ut_fail "$1" "the taint directory is no longer a real directory; nothing was removed. The envelopes were approved. File a new request."; return 1
    fi
    for f in "${AK_ENTRIES[@]}"; do rm -f -- "$f" 2>/dev/null; done
    for f in "${AK_ENTRIES[@]}"; do
        if [ -e "$f" ] || [ -L "$f" ]; then left=$((left + 1)); fi
    done
    [ "$left" -eq 0 ] || { ut_fail "$1" "$left of ${#AK_ENTRIES[@]} taint files could not be removed and are still there. The envelopes were approved; the session is still restricted. File a new request."; return 1; }
}

ut_log_clear() {
    local lf="$PEERS/taint/cleared.log"
    if [ -L "$lf" ] || ! printf '{"sid":"%s","by":"telegram","at":"%s","go":"%s","class":"%s","files":%s,"pairs":%s,"chief":"%s"}\n' \
        "$ut_sid" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$2" "$AK_CLASS" "${#AK_ENTRIES[@]}" "$AK_NPAIRS" "$chief" >>"$lf" 2>/dev/null; then
        ut_fail "$1" "the taint files were removed and the envelopes approved, but the cleared.log line could not be written."; return 1
    fi
}

after_untaint_go() {
    local req=$1 code=$2
    if ! live; then
        mv "$req.pending" "$req.refused"; log "REFUSED after go $base (stop or expiry)"
        send bypass-refusal "Peer taint of $ut_sid: refused after your go because the queue stopped. Nothing was cleared."; return 0
    fi
    if stale_now; then
        mv "$req.pending" "$req"; log "STALE after go $base: go not used, re-queued"
        send bypass-refusal "Peer taint of $ut_sid: your go was not used. The request waits for a restart."
        hold; return 3
    fi
    if ! untaint_snapshot "$ut_sid" || [ "$UT_DIGEST" != "$AK_DIGEST" ]; then
        mv "$req.pending" "$req.refused"; log "REFUSED after go $base (the taint changed since the ask)"
        send bypass-refusal "Peer taint of $ut_sid: REFUSED after go: the taint changed since the ask. Nothing was cleared; file a new request if it is still needed."
        return 0
    fi
    ut_record_grant "$req" "$code" || return 0
    ut_approve "$req" || return 0
    ut_remove "$req" || return 0
    ut_log_clear "$req" "$code" || return 0
    mv "$req.pending" "$req.done"
    log "UNTAINT $base session=$ut_sid class=$AK_CLASS files=${#AK_ENTRIES[@]} pairs=$AK_NPAIRS go=$code"
    send bypass-result "Peer taint of $ut_sid cleared (${#AK_ENTRIES[@]} files, $AK_NPAIRS envelopes approved). A check that was still running at the clear can mark the session again; if it is still restricted, file a new request."
    return 0
}

t3_after_refuse() {
    mv "$1.pending" "$1.refused"; log "REFUSED after go $base ($2)"
    send bypass-refusal "bypass $request_kind $base: REFUSED after go ($2). Nothing ran."
    t3_cleanup "$base"
}
t3_go_prologue() {
    local req=$1 sha=$2 rsha=$3 orig=$4 copy=$5
    if ! live || [ -L "$orig" ] || [ "$(sha256_of "$orig")" != "$sha" ] || [ "$(sha256_of "$copy")" != "$sha" ]; then
        t3_after_refuse "$req" "stop, expiry, or the file changed since the ask"; return 1
    fi
    if stale_now; then
        mv "$req.pending" "$req"; log "STALE after go $base: go not used, re-queued"
        send bypass-refusal "bypass $request_kind $base: your go was not used, bypass-launchd runs older code than its checkout ($STALE_CAUSE). Nothing ran; the request waits for a restart and will be asked again."
        t3_cleanup "$base"; hold; return 3
    fi
    if ! req_load "$req.pending" || ! req_unchanged "$rsha"; then
        t3_after_refuse "$req" "the request changed since the ask"; return 1
    fi
    return 0
}
t3_record_grant() {
    GRANTED_AT=$(date -u +%FT%TZ)
    printf 'granted_at=%s\ngo=%s\nsha=%s\n' "$GRANTED_AT" "$2" "$3" >>"$1.pending" || {
        mv "$1.pending" "$1.failed"; log "GRANT-NOT-RECORDED $base"
        send bypass-failed "bypass $request_kind $base: your go was not recorded (the request file cannot be written), so nothing ran. File a new request."
        t3_cleanup "$base"; return 1
    }
}

after_t3_launch_go() {
    local req=$1 code=$2 sha=$3 rsha=$4 prc rc tid="" n rows out_timeout alive
    t3_go_prologue "$req" "$sha" "$rsha" "$brief" "$W/t3m-$base.brief"; prc=$?
    [ "$prc" -eq 0 ] || { [ "$prc" -eq 3 ] && return 3; return 0; }
    check_t3_maintainer_launch "$req" after || { t3_after_refuse "$req" "$REASON"; return 0; }
    bsha=$ask_bsha
    t3_record_grant "$req" "$code" "$sha" || return 0
    log "GRANT-START $base kind=t3-maintainer-launch go=$code"
    t3call start "$T3TIMEOUT" 5 "$W/t3m-$base.brief" thread start --base-dir "$T3BASE" --provider "$T3INST" --model "$model" \
        --option "effort=$effort" --worktree "$bsha" --branch "$branch" --title "$title" --json "$T3PROJ" -
    rc=$? out_timeout=$GRP_TIMEOUT alive=$GRP_ALIVE
    tid=$(jq -r '.threadId // empty' <<<"$GRP_OUT" 2>/dev/null)
    [[ "$tid" =~ ^[A-Za-z0-9:%-]{1,512}$ ]] || tid=""
    if [ "$rc" -eq 0 ] && [ -n "$tid" ]; then
        mv "$req.pending" "$req.done"
        log "GRANT $base kind=t3-maintainer-launch instance=$T3INST thread=$tid branch=$branch base=$bsha go=$code"
        send bypass-result "bypass T3 maintainer launch $base: launched thread $tid on $branch (approved by your go code)."
        t3_cleanup "$base"; return 0
    fi
    sleep "$T3SETTLE"; heartbeat
    if t3call list 10 2 "" thread list --base-dir "$T3BASE" --project "$T3PROJ" --json && [ -z "$GRP_TIMEOUT" ] &&
        rows=$(jq -r --arg t "$title" --arg p "$T3INST" --arg g "$GRANTED_AT" '[.[] | select(.title == $t and .providerInstanceId == $p and ((.createdAt // "") | sub("\\.[0-9]+Z$"; "Z")) >= $g)] | .[].threadId' <<<"$GRP_OUT" 2>/dev/null); then
        n=$(printf '%s' "$rows" | grep -c .)
        if [ "$n" -eq 1 ]; then
            if t3m_lib field t3m_thread_field "$rows" '$.branch' && [ "$GRP_OUT" = "$branch" ]; then
                mv "$req.pending" "$req.done"; log "LAUNCHED (read back) thread=$rows $base"
                send bypass-result "bypass T3 maintainer launch $base: launched thread $rows on $branch (read back after a slow call)."
                t3_cleanup "$base"; return 0
            fi
        elif [ "$n" -eq 0 ] && [ "$rc" -ne 0 ] && [ -z "$out_timeout" ] && [ -z "$alive" ]; then
            mv "$req.pending" "$req.failed"; log "LAUNCH-FAILED $base rc=$rc"
            send bypass-failed "bypass T3 maintainer launch $base: the launch failed (rc $rc) and no thread appeared; check the T3 UI before filing again."
            t3_cleanup "$base"; return 0
        fi
    fi
    mv "$req.pending" "$req.failed"; log "LAUNCH-UNKNOWN $base rc=$rc${out_timeout:+ timeout}"
    send bypass-failed "bypass T3 maintainer launch $base: the outcome is unknown; check the T3 UI before filing again."
    t3_cleanup "$base"
    return 0
}

after_t3_send_go() {
    local req=$1 code=$2 sha=$3 rsha=$4 prc rc out_timeout alive
    t3_go_prologue "$req" "$sha" "$rsha" "$message" "$W/t3m-$base.msg"; prc=$?
    [ "$prc" -eq 0 ] || { [ "$prc" -eq 3 ] && return 3; return 0; }
    check_t3_maintainer_send "$req" after || { t3_after_refuse "$req" "$REASON"; return 0; }
    t3_record_grant "$req" "$code" "$sha" || return 0
    t3call send "$T3TIMEOUT" 5 "$W/t3m-$base.msg" thread send --base-dir "$T3BASE" "$thread" -
    rc=$? out_timeout=$GRP_TIMEOUT alive=$GRP_ALIVE
    if [ "$rc" -eq 0 ]; then
        mv "$req.pending" "$req.done"; log "SENT $base kind=t3-maintainer-send thread=$thread go=$code"
        send bypass-result "bypass T3 maintainer send $base: message sent to thread $thread (approved by your go code)."
    elif [ -n "$out_timeout" ] || [ -n "$alive" ]; then
        mv "$req.pending" "$req.failed"; log "SEND-UNKNOWN $base rc=$rc${out_timeout:+ timeout}"
        send bypass-failed "bypass T3 maintainer send $base: the outcome is unknown; check the T3 thread before filing again."
    else
        mv "$req.pending" "$req.failed"; log "SEND-FAILED $base rc=$rc"
        send bypass-failed "bypass T3 maintainer send $base: the send failed (rc $rc); check the T3 thread before filing again."
    fi
    t3_cleanup "$base"
    return 0
}

req_grant() {
    python3 -I - "$1" "$2" "$3" 2>/dev/null <<'PY'
import hashlib, os, stat, sys
path, want, grant = sys.argv[1:]
fd = os.open(path, os.O_RDWR | os.O_APPEND | os.O_NOFOLLOW | os.O_NONBLOCK)
st = os.fstat(fd)
if not stat.S_ISREG(st.st_mode) or st.st_nlink != 1:
    sys.exit(1)
orig = b"".join(iter(lambda: os.read(fd, 65536), b""))
if hashlib.sha256(orig).hexdigest() != want:
    sys.exit(1)
add = (b"" if orig.endswith(b"\n") else b"\n") + grant.encode()
out = add
while out:
    out = out[os.write(fd, out):]
os.fsync(fd)
lst = os.lstat(path)
if not stat.S_ISREG(lst.st_mode) or (lst.st_dev, lst.st_ino, lst.st_nlink) != (st.st_dev, st.st_ino, 1):
    sys.exit(1)
os.lseek(fd, 0, os.SEEK_SET)
if b"".join(iter(lambda: os.read(fd, 65536), b"")) != orig + add:
    sys.exit(1)
PY
}

after_secret_sync_go() {
    local req=$1 code=$2 rsha=$3 rc
    if ! live; then
        mv "$req.pending" "$req.refused"; log "REFUSED after go $base (stop or expiry)"
        send bypass-refusal "bypass secret-sync $base: held $ss_name, refused after your go because the queue stopped."; return 0
    fi
    if stale_now; then
        mv "$req.pending" "$req"; log "STALE after go $base: go not used, re-queued"
        send bypass-refusal "bypass secret-sync $base: your go was not used, the daemon runs older code than its checkout ($STALE_CAUSE). Nothing ran; the request waits for a restart and will be asked again." # t13b-ok: operator-facing text naming the existing bypass daemon, no process is started
        hold; return 3
    fi
    if ! req_load "$req.pending" || ! req_unchanged "$rsha"; then
        mv "$req.pending" "$req.refused"; log "REFUSED after go $base (the request changed since the ask)"
        send bypass-refusal "bypass secret-sync $base: held $ss_name, the request changed since the ask. Nothing ran."; return 0
    fi
    if ! check_secret_sync "$req"; then
        mv "$req.pending" "$req.refused"; log "REFUSED after go $base ($REASON)"
        send bypass-refusal "bypass secret-sync $base: held $ss_name, $REASON. Nothing ran."; return 0
    fi
    req_grant "$req.pending" "$rsha" "granted_at=$(date -u +%FT%TZ)"$'\n'"go=$code"$'\n' || {
        mv "$req.pending" "$req.failed"; log "GRANT-NOT-RECORDED $base"
        send bypass-failed "bypass secret-sync $base: held $ss_name, your go was not recorded (the request file cannot be written). Nothing ran."
        return 0
    }
    log "GRANT $base kind=secret-sync name=$ss_name go=$code"
    ss_sync run "$ss_name"; rc=$?
    if [ "$rc" -eq 0 ]; then
        mv "$req.pending" "$req.done"; log "SYNCED $base name=$ss_name"
        send bypass-result "bypass secret-sync $base: stored $ss_name"
    else
        mv "$req.pending" "$req.failed"; log "SYNC-FAILED $base name=$ss_name rc=$rc"
        local why="not stored"; [ "$rc" -ne 6 ] || why="storage not confirmed"
        send bypass-failed "bypass secret-sync $base: held $ss_name ($why, rc $rc); check himmel-secrets status $ss_name from your shell."
    fi
    return 0
}

after_go() {
    local req=$1 code=$2 sha=$3 rsha=$4 asked=$5 fleet=() lp lrc
    if ! live || [ -L "$brief" ] || [ "$(sha256_of "$brief")" != "$sha" ]; then
        mv "$req.pending" "$req.refused"; log "REFUSED after go $base (stop, expiry, or brief changed since the ask)"
        send bypass-refusal "bypass launch $base: refused after your go, the brief changed or the queue stopped. Nothing ran."; return 0
    fi
    if stale_now; then
        mv "$req.pending" "$req"; log "STALE after go $base: go not used, re-queued"
        send bypass-refusal "bypass launch $base: your go was not used, the daemon runs older code than its checkout ($STALE_CAUSE). Nothing ran; the request waits for a restart and will be asked again." # t13b-ok: operator-facing text naming the existing bypass daemon, no process is started
        hold; return 3
    fi
    if ! preflight; then
        HELD+=("$req$US$code$US$sha$US$rsha$US$base$US$asked"); : >"$req.held"
        log "REFUSED-PREFLIGHT after go $base $PF_REASON (go kept, touch $req.pending to retry)"
        tell_chief "$chief" "REFUSED-PREFLIGHT after go $base $PF_REASON — the operator's go is kept, nothing ran; fix the cause, then touch $req.pending to retry"
        return 0
    fi
    printf 'granted_at=%s\ngo=%s\nsha=%s\n' "$(date -u +%FT%TZ)" "$code" "$sha" >>"$req.pending" || {
        mv "$req.pending" "$req.failed"; log "GRANT-NOT-RECORDED $base"
        send bypass-failed "bypass launch $base: your go was not recorded (the request file cannot be written), so nothing ran. File a new request."
        return 0
    }
    log "GRANT $base env=${envs[*]} decision=${decision:-none} go=$code${brake:+ brake=off}"
    mkdir -p "$W"
    heartbeat
    [ -f "$BUCKET/$chief.fleet.json" ] && child "$CALLT" bash "$KIT/fleet-manifest.sh" add "$BUCKET/$chief.fleet.json" "$brief" --lane native --pending >>"$LOG" 2>&1 \
        && fleet=(--fleet "$BUCKET/$chief.fleet.json")
    heartbeat
    local armed armed0 ticks
    armed0=$(grep -c ' armed: ' "$W/$base.log" 2>/dev/null)
    ticks=$(awk -v s="${BYPASSD_SETTLE:-12}" 'BEGIN{printf "%d", s*5}')
    launch_env "${DETACH[@]}" bash "$LAUNCHER" ${brake_flag[@]+"${brake_flag[@]}"} \
        --profile worker-impl ${fleet[@]+"${fleet[@]}"} --chief "$chief" "$base" "$brief" "$W/sig-$base" "$(deadline)" "$W/$base.log" "$model" \
        >"$W/$base.launch.out" 2>&1 &
    lp=$!
    while [ "$ticks" -gt 0 ] && kill -0 "$lp" 2>/dev/null; do
        armed=$(grep -c ' armed: ' "$W/$base.log" 2>/dev/null)
        [ "${armed:-0}" = "${armed0:-0}" ] || break
        sleep 0.2; ticks=$((ticks - 1))
    done
    heartbeat; touch "$W/sig-$base"
    if ! kill -0 "$lp" 2>/dev/null; then
        wait "$lp"; lrc=$?
        if [ "$lrc" -ne 0 ]; then
            mv "$req.pending" "$req.failed"; log "LAUNCH-FAILED $base rc=$lrc"
            send bypass-failed "bypass launch $base: FAILED (rc $lrc), see $W/$base.launch.out"; return 0
        fi
    fi
    mv "$req.pending" "$req.done"; log "LAUNCHED $base${brake:+ (hourly brake off for this launch)}"
    send bypass-result "bypass launch $base: launched with ${envs[*]}${brake:+ · hourly brake off for this launch} (approved by your go code). Launch log $W/$base.launch.out"
    return 0
}

while :; do
    heartbeat
    [ -e "$Q/stop" ] && { log "stop file"; exit 0; }
    [ "$(date +%s)" -ge "$EXPIRES" ] && { log "expired $until"; exit 0; }
    renew_tick
    [ -n "$HOLDING" ] || ! stale_now || hold
    if [ -n "$HOLDING" ]; then self_restart || tell_held; sleep "$POLL"; continue; fi
    for held in "$Q"/*.req.held; do
        [ -e "$held" ] || continue
        req=${held%.held}
        hi=-1 hn=${#HELD[@]} hj=0
        while [ "$hj" -lt "$hn" ]; do
            [ "${HELD[$hj]%%"$US"*}" != "$req" ] || { hi=$hj; break; }
            hj=$((hj + 1))
        done
        if [ "$hi" -lt 0 ]; then
            rm -f "$held"; [ ! -f "$req.pending" ] || mv "$req.pending" "$req.refused"
            log "REFUSED held go not recorded in memory ${req##*/}"; continue
        fi
        [ -e "$req.pending" ] || [ -L "$req.pending" ] || { rm -f "$held"; HELD[hi]=''; continue; }
        if [ -L "$req.pending" ] || [ ! -f "$req.pending" ]; then
            IFS=$US read -r _ _ _ _ name _ <<<"${HELD[$hi]}"; HELD[hi]=''; rm -f "$held"
            mv "$req.pending" "$req.refused"; log "REFUSED after go $name (the request changed since the ask)"
            send bypass-refusal "bypass launch $name: refused after your go, the request changed since you were asked. Nothing ran."; continue
        fi
        [ "$req.pending" -nt "$held" ] || continue
        IFS=$US read -r _ code sha rsha name asked <<<"${HELD[$hi]}"; HELD[hi]=''; rm -f "$held"
        age=$(( $(date +%s) - asked ))
        if [ "$age" -lt 0 ] || [ "$age" -ge "$TTL" ]; then
            mv "$req.pending" "$req.expired"; log "REFUSED after go $name (the go expired)"
            send bypass-refusal "bypass launch $name: your go expired after 6 h. Nothing ran."; continue
        fi
        if ! req_load "$req.pending" || ! req_unchanged "$rsha"; then
            mv "$req.pending" "$req.refused"; log "REFUSED after go $name (the request changed since the ask)"
            send bypass-refusal "bypass launch $name: refused after your go, the request changed since you were asked. Nothing ran."; continue
        fi
        check_request "$req" || { mv "$req.pending" "$req.refused"; log "REFUSED $REASON $req"; continue; }
        log "RETRY $base: the request was touched since its go was held"
        after_go "$req" "$code" "$sha" "$rsha" "$asked" || [ $? -ne 3 ] || break
    done
    [ -z "$HOLDING" ] || continue
    for req in "$Q"/*.req; do
        [ -e "$req" ] || continue
        if stale_now; then hold; break; fi
        case ${req##*/} in *[[:cntrl:]]*) mv "$req" "$req.refused"; log "REFUSED request name has a control character"; continue ;; esac
        req_load "$req" || { refuse "$req" "request unreadable"; continue; }
        check_request "$req" || { refuse "$req" "$REASON"; continue; }
        if [ -z "$request_kind" ] && ! preflight; then
            mv "$req" "$req.refused"; log "REFUSED-PREFLIGHT $base $PF_REASON"
            tell_chief "$chief" "REFUSED-PREFLIGHT $base $PF_REASON — the operator was not asked; fix the cause and file a new request"
            continue
        fi
        code=$(head -c 1024 /dev/urandom | LC_ALL=C tr -dc 'A-Z2-9' | head -c 6)
        off=$(wc -c 2>/dev/null <"$INBOUND") || off=0; off=${off//[[:space:]]/}
        if [ "$request_kind" = route-step ]; then
            mv "$req" "$req.pending" || continue
            log "ASK $base route-step ticket=$ticket $scope rule=$rule rung=$rung chief=$chief"
            send bypass-ask "go $code → grant route step · no $code → refuse
$ticket $scope $rule $rung
Reason: $reason
Chief: $chief
Expires 6 h"
        elif [ "$request_kind" = peer-untaint ]; then
            if ! untaint_snapshot "$ut_sid"; then refuse "$req" "$REASON"; continue; fi
            if [ "$UT_CLASS" != "$ut_class" ]; then refuse "$req" "class mismatch: the session holds $UT_CLASS"; continue; fi
            AK_ENTRIES=("${UT_ENTRIES[@]}") AK_PAIRS=$UT_PAIRS AK_NPAIRS=$UT_NPAIRS AK_CLASS=$UT_CLASS AK_DIGEST=$UT_DIGEST
            mv "$req" "$req.pending" || continue
            log "ASK $base peer-untaint session=$ut_sid class=$UT_CLASS files=${#UT_ENTRIES[@]} pairs=$UT_NPAIRS ticket=$ticket chief=$chief"
            send bypass-ask "$(untaint_ask_text)"
        elif [ "$request_kind" = secret-sync ]; then
            rsha=$(sha256_text "$REQ_TEXT") || { refuse "$req" "cannot hash the request"; continue; }
            mv "$req" "$req.pending" || continue
            log "ASK $base kind=secret-sync name=$ss_name chief=$chief"
            send bypass-ask "go $code → sync $ss_name from .env into the keyring · no $code → refuse
$word
Expires 6 h"
        elif [ "$request_kind" = t3-maintainer-launch ] || [ "$request_kind" = t3-maintainer-send ]; then
            rsha=$(sha256_text "$REQ_TEXT") || { refuse "$req" "cannot hash the request"; continue; }
            if [ "$request_kind" = t3-maintainer-launch ]; then src=$brief tcopy="$W/t3m-$base.brief"; ask_bsha=$bsha
            else src=$message tcopy="$W/t3m-$base.msg"; ask_wt=$s_wt ask_branch=$s_branch; fi
            (umask 077; mkdir -p "$W" && cp -- "$src" "$tcopy") 2>/dev/null || { refuse "$req" "cannot copy the file"; continue; }
            sha=$(sha256_of "$tcopy")
            { [ ${#sha} -eq 64 ] && [ "$(sha256_of "$src")" = "$sha" ]; } || { t3_cleanup "$base"; refuse "$req" "file unreadable"; continue; }
            tags=""
            [ -z "$decision" ] || tags+=" · DECISION $decision"
            [ -z "${blocks:-}" ] || [ "$request_kind" != t3-maintainer-launch ] || tags+=" · Blocks PRs: $blocks"
            mv "$req" "$req.pending" || { t3_cleanup "$base"; continue; }
            if [ "$request_kind" = t3-maintainer-launch ]; then
                log "ASK $base kind=t3-maintainer-launch model=$model effort=$effort branch=$branch base=${bsha:0:12} chief=$chief sha=${sha:0:12}"
                send bypass-ask "go $code → launch in T3 · no $code → refuse
$ticket hook-edit worker on ${model#claude-} $effort (T3 Code, own worktree)
instance $T3INST (skips the hook-integrity pin and write-fence pin/anchor for its own worktree)
branch $branch from origin/$bdflt ${bsha:0:12} · brief sha ${sha:0:12}
$word$tags
Expires 6 h"
            else
                log "ASK $base kind=t3-maintainer-send thread=${thread:0:40} chief=$chief sha=${sha:0:12}"
                send bypass-ask "go $code → send in T3 · no $code → refuse
$ticket message to hook-edit worker thread ${thread:0:24} \"$s_title\"
instance $T3INST · branch $s_branch · worktree ${s_wt##*/}
message sha ${sha:0:12} · $msize bytes
$word$tags
Expires 6 h"
            fi
        else
            rsha=$(sha256_text "$REQ_TEXT") || { refuse "$req" "cannot hash the request"; continue; }
            sha=$(sha256_of "$brief"); [ ${#sha} -eq 64 ] || { refuse "$req" "brief unreadable"; continue; }
            mv "$req" "$req.pending"
            log "ASK $base model=$model chief=$chief flags=$flags effort=${effort:-default} decision=${decision:-none} sha=${sha:0:12}${brake:+ brake=off}"
            IFS=- read -r k1 k2 worker _ <<<"$base"
            send bypass-ask "go $code → launch · no $code → refuse
$k1-$k2 $worker on ${model#claude-}${effort:+ $effort}
$flag_line
${tags:+$tags
}$word
Expires 6 h · brief sha ${sha:0:12}"
        fi
        t0=$(date +%s); verdict=expired
        while [ $(( $(date +%s) - t0 )) -lt "$TTL" ] && live; do
            heartbeat
            renew_tick
            hit=$(tail -c +"$((off + 1))" "$INBOUND" 2>/dev/null | jq -r --argjson op "$OP" --arg c "$code" --arg gg "$GG" \
                'select(.from == $op and (.chat_id == $op or ($gg != "" and (.chat_id | tostring) == $gg)) and .forwarded != true and .sender_chat == null) | (.text // "") | ascii_downcase | gsub("^\\s+|\\s+$"; "") | gsub("\\s+"; " ") |
                 select(. == ("go " + ($c|ascii_downcase)) or . == ("no " + ($c|ascii_downcase)))' 2>/dev/null | tail -n 1)
            case "$hit" in go\ *) verdict=go; break ;; no\ *) verdict=no; break ;; esac
            sleep "$POLL"
        done
        if [ "$verdict" != go ]; then
            mv "$req.pending" "$req.$verdict"; log "$verdict $base"
            if [ "$request_kind" = route-step ]; then
                send bypass-result "Route step $base: $verdict, no grant recorded."
            elif [ "$request_kind" = peer-untaint ]; then
                send bypass-result "Peer taint of $ut_sid: $verdict, nothing cleared."
            elif [ "$request_kind" = secret-sync ]; then
                send bypass-result "bypass secret-sync $base: held $ss_name, $verdict, nothing ran."
            elif [ "$request_kind" = t3-maintainer-launch ] || [ "$request_kind" = t3-maintainer-send ]; then
                t3_cleanup "$base"; send bypass-result "bypass $request_kind $base: $verdict, nothing ran."
            else
                send bypass-result "bypass launch $base: $verdict, nothing ran."
            fi
            continue
        fi
        if [ "$request_kind" = route-step ]; then
            after_route_go "$req" "$code" || [ $? -ne 3 ] || break
        elif [ "$request_kind" = peer-untaint ]; then
            after_untaint_go "$req" "$code" || [ $? -ne 3 ] || break
        elif [ "$request_kind" = secret-sync ]; then
            after_secret_sync_go "$req" "$code" "$rsha" || [ $? -ne 3 ] || break
        elif [ "$request_kind" = t3-maintainer-launch ]; then
            after_t3_launch_go "$req" "$code" "$sha" "$rsha" || [ $? -ne 3 ] || break
        elif [ "$request_kind" = t3-maintainer-send ]; then
            after_t3_send_go "$req" "$code" "$sha" "$rsha" || [ $? -ne 3 ] || break
        else
            after_go "$req" "$code" "$sha" "$rsha" "$t0" || [ $? -ne 3 ] || break
        fi
    done
    sleep "$POLL"
done
