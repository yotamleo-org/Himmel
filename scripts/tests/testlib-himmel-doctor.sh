# shellcheck shell=bash
# sourced-lib: only ever sourced by the test-himmel-doctor parts; the parts run in the environment their caller gives them
# shellcheck disable=SC2034

# grepq <text> [grep-args...] — a `grep -q` test against <text> with NO
# pipeline. printf/echo-into-`grep -q` is a trap under this file's
# `set -o pipefail`: grep -q exits the instant it matches, the producer
# then takes SIGPIPE writing the remainder, and pipefail reports the
# PIPELINE as failed — so a SUCCESSFUL match returns non-zero whenever
# the match lands early in a large input. A here-string is not a pipeline,
# so the status is grep's own verdict alone.
grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

case "${TMPDIR:-}" in ?*/) TMPDIR="${TMPDIR%/}" ;; esac

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DOC="$REPO_ROOT/scripts/himmel-doctor.sh"
[ -f "$DOC" ] || { echo "FAIL: $DOC not found"; exit 1; }
CADENCE_VER="$(sed -n 's/^CADENCE_RUNNER_FORMAT_VERSION=//p' "$REPO_ROOT/scripts/lib/cadence-format.sh" | head -1)"
STALE_CADENCE_VER=$((CADENCE_VER - 1))

export LUNA_VAULT_PATH=""

export SALUS_VAULT_PATH=""

export CLAUDE_GLM_CONFIG_DIR=""

export HIMMELCTL_CACHE_DIR=""

export CODEX_HOME=""

HIMMEL_DOCTOR_NOOP_HANDOVER="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-tests-handover.XXXXXX")" || { echo "FAIL: mktemp -d failed"; exit 1; }
export HANDOVER_DIR="$HIMMEL_DOCTOR_NOOP_HANDOVER"
export USAGE_LIFT_FILE="$HIMMEL_DOCTOR_NOOP_HANDOVER/no-lift.json"

unset OLLAMA_NO_CLOUD

export DOCTOR_OBSERVABILITY_SKIP=1

export NODE_MAJOR_DRIFT_OK=1

export DOCTOR_C65_SKIP=1

DOCTOR_HERMES_HOME_EMPTY="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-nohermes.XXXXXX")/no-hermes" || { echo "FAIL: mktemp -d failed"; exit 1; }
export DOCTOR_HERMES_HOME="$DOCTOR_HERMES_HOME_EMPTY"

export DOCTOR_ORPHAN_SCAN_SKIP=1

HIMMEL_DOCTOR_PROC_BASE="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-noproc.XXXXXX")" || { echo "FAIL: mktemp -d failed"; exit 1; }
export HIMMEL_DOCTOR_PROC="$HIMMEL_DOCTOR_PROC_BASE/no-proc"

HIMMEL_DOCTOR_SYSTEMCTL_BASE="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-nosystemctl.XXXXXX")" || { echo "FAIL: mktemp -d failed"; exit 1; }
export HIMMEL_DOCTOR_SYSTEMCTL="$HIMMEL_DOCTOR_SYSTEMCTL_BASE/no-systemctl"

DOCTOR_CRON_STUB_DIR="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-nocrontab.XXXXXX")" || { echo "FAIL: mktemp -d failed"; exit 1; }
printf '#!/bin/sh\nexit 0\n' > "$DOCTOR_CRON_STUB_DIR/crontab"
chmod +x "$DOCTOR_CRON_STUB_DIR/crontab"
export PATH="$DOCTOR_CRON_STUB_DIR:$PATH"

C8_EMPTY="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-c8.XXXXXX")" || { echo "FAIL: mktemp -d failed"; exit 1; }
export PIPELINE_BAT_DIR="$C8_EMPTY/pipeline" GRAPHMAP_BAT_DIR="$C8_EMPTY/graphmap" QMD_CADENCE_BAT_DIR="$C8_EMPTY/qmd" GRAPH_CHOICES_BAT_DIR="$C8_EMPTY/graph-choices"

failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures+1)); }

tool_dirs() {
    local t d; for t in git jq sort sed cat date mktemp dirname uname wc tr head cp rm mv chmod; do
        d="$(command -v "$t" 2>/dev/null)" && dirname "$d"
    done | sort -u | tr '\n' ':'
}
TOOLS_PATH="$DOCTOR_CRON_STUB_DIR:$(tool_dirs)"

FAKEROOT="$(mktemp -d "${TMPDIR:-/tmp}/himmel-doctor-fakeroot.XXXXXX")" || { echo "FAIL: mktemp -d failed"; exit 1; }; FAKEBIN="$FAKEROOT/bin"; mkdir -p "$FAKEBIN"
printf '#!/bin/sh\necho Linux\n' > "$FAKEBIN/uname"; chmod +x "$FAKEBIN/uname"

export HIMMEL_DOCTOR_QMD_CURL="$FAKEROOT/no-such-curl"
export HIMMEL_DOCTOR_QMD_PIDFILE="$FAKEROOT/no-such-pidfile"
export HIMMEL_DOCTOR_RUNAWAY_PS="$FAKEROOT/no-such-ps"
export HIMMEL_DOCTOR_HOOK_REAPER="$FAKEROOT/no-such-reaper"
export HIMMEL_DOCTOR_TMP_DF="$FAKEROOT/no-such-df"
export HIMMEL_DOCTOR_VERDICT_CACHE="$FAKEROOT/no-such-verdict-cache"
export HIMMEL_DOCTOR_BUN_SCAN_DIRS="$FAKEROOT/no-such-bin"
export HIMMEL_DOCTOR_ENV_FILE="$FAKEROOT/no-such-env"
export HIMMEL_SECRETS_KEYRING=off
export HIMMEL_DOCTOR_QMD_INDEX="$FAKEROOT/no-such-index.sqlite"
export QMD_FORK_DIR="$FAKEROOT/no-such-qmd-fork"
unset QMD_FORK_REF
export HIMMEL_FIRECRAWL_PARKED="$FAKEROOT/no-such-parked.jsonl"
export HIMMEL_DOCTOR_GRAPHIFY_VENV="$FAKEROOT/no-such-graphify-venv"
export HIMMEL_DOCTOR_VM_PROBE="$FAKEROOT/no-such-vm-probe"
export CODEX_USAGE_CACHE="$FAKEROOT/no-such-codex-bank.json"
export HIMMEL_DOCTOR_LIVE_TEST_PROBE="$FAKEROOT/no-such-live-test-probe"

export DOCTOR_HERMES_CHECKOUT="$FAKEROOT/no-such-hermes-checkout"
export DOCTOR_CODEX_BIN="$FAKEROOT/no-such-codex"
unset DOCTOR_CODEX_LATEST
export DOCTOR_VM_RUNNER="$FAKEROOT/no-such-vm-runner.sh"
export DOCTOR_CLAUDE_BIN="$FAKEROOT/no-such-claude"

export HIMMEL_DOCTOR_SKILL_INDEX_QMD="$FAKEROOT/no-such-skill-qmd"

export HIMMEL_DOCTOR_CLAUDE_BIN="$FAKEROOT/no-such-claude"

mkdir -p "$FAKEROOT/no-mcp-root"
export HIMMEL_DOCTOR_MCP_ROOT="$FAKEROOT/no-mcp-root"

DOCTOR_WT_EMPTY="$FAKEROOT/doctor-wt-empty"; mkdir -p "$DOCTOR_WT_EMPTY"
export DOCTOR_WORKTREE_ROOT="$DOCTOR_WT_EMPTY"

DOCTOR_UNLANDED_EMPTY="$FAKEROOT/doctor-unlanded-empty"; mkdir -p "$DOCTOR_UNLANDED_EMPTY"
export DOCTOR_UNLANDED_DIR="$DOCTOR_UNLANDED_EMPTY"

DOCTOR_SWEEP_HEALTH_STUB="$FAKEROOT/sweep-health-clean.sh"
printf '#!/bin/sh\nexit 0\n' > "$DOCTOR_SWEEP_HEALTH_STUB"
export DOCTOR_SWEEP_HEALTH_SCRIPT="$DOCTOR_SWEEP_HEALTH_STUB"

FAKENODE="$FAKEROOT/nodebin"; mkdir -p "$FAKENODE"
printf '#!/bin/sh\necho v20\n' > "$FAKENODE/node"; chmod +x "$FAKENODE/node"

NOGH="$FAKEROOT/nogh"; mkdir -p "$NOGH"
for _tool in bash sh git jq sort tail sed cat date mktemp mkdir dirname uname wc tr head cp rm mv chmod grep basename; do
    _p="$(command -v "$_tool" 2>/dev/null)" && ln -sf "$_p" "$NOGH/$_tool" 2>/dev/null
done

write_settings() {
    mkdir -p "$1"
    cat > "$1/settings.json" <<EOF
{ "hooks": {
  "SessionStart": [ { "hooks": [ { "type": "command", "command": $2 } ] } ],
  "UserPromptSubmit": [] } }
EOF
}
WRAPPER='"bash \"/x/scripts/lib/run-node.sh\" \"/y/hooks/session-start.js\""'

write_guardrail_settings() {
    local claude_dir="$1" node_path="$2" bash_path wrapper
    mkdir -p "$claude_dir"
    bash_path="$(command -v bash)"
    if command -v cygpath >/dev/null 2>&1; then bash_path="$(cygpath -m "$bash_path")"; fi
    wrapper="$REPO_ROOT/scripts/hooks/guardrail-skip-in-himmel.js"
    MSYS_NO_PATHCONV=1 jq -n \
        --arg c1 "GUARDRAIL_BASH=\"$bash_path\" \"$node_path\" \"$wrapper\" \"$REPO_ROOT/scripts/hooks/auto-approve-safe-bash.sh\"" \
        --arg c2 "GUARDRAIL_BASH=\"$bash_path\" \"$node_path\" \"$wrapper\" \"$REPO_ROOT/scripts/hooks/block-edit-on-main.sh\"" \
        --arg c3 "GUARDRAIL_BASH=\"$bash_path\" \"$node_path\" \"$wrapper\" \"$REPO_ROOT/scripts/hooks/block-read-secrets.sh\"" \
        '{ hooks: {
            SessionStart: [],
            UserPromptSubmit: [],
            PreToolUse: [
                { matcher: "Bash", hooks: [ { type: "command", command: $c1 } ] },
                { matcher: "Edit|Write|MultiEdit|NotebookEdit", hooks: [ { type: "command", command: $c2 } ] },
                { matcher: "Bash|PowerShell|Read|Grep", hooks: [ { type: "command", command: $c3 } ] }
            ]
        } }' > "$claude_dir/settings.json"
}

make_gh() {
    mkdir -p "$1"
    if [ "$2" = exists ]; then LIST='echo "[{\"title\":\"[himmel-doctor] old\",\"url\":\"http://x/1\"}]"'; else LIST='echo "[]"'; fi
    cat > "$1/gh" <<EOF
#!/bin/sh
case "\$1 \$2" in
  "issue list") $LIST ;;
  "issue create") echo "CREATE \$4" ;;
esac
EOF
    chmod +x "$1/gh"
}

# shellcheck disable=SC2016  # $state/$mainpid/$nrestarts are meant to reach the fake binary's own /bin/sh unexpanded
fake_systemctl() {
    local dir="$1" state="$2" mainpid="${3:-0}" nrestarts="${4:-0}" enter_ts="${5:-}"
    mkdir -p "$dir"
    {
        printf '#!/bin/sh\n'
        printf 'enter_ts=%s\n' "'$enter_ts'"
        printf 'state=%s\n' "$state"
        printf 'mainpid=%s\n' "$mainpid"
        printf 'nrestarts=%s\n' "$nrestarts"
        cat <<'SCRIPT'
if [ "$1" = "--user" ] && [ "$2" = "is-enabled" ]; then
    case "$state" in
        enabled) echo enabled; exit 0 ;;
        enabledruntime) echo enabled-runtime; exit 0 ;;
        disabled) echo disabled; exit 1 ;;
        notfound) echo not-found; exit 4 ;;
        busfail) echo "Failed to connect to user scope bus via local transport: No such file or directory" >&2; exit 1 ;;
        busfailold) echo "Failed to connect to bus: No such file or directory" >&2; exit 1 ;;
        permdenied) echo "Failed to get unit file state for telegram-bridge.service: Permission denied" >&2; exit 1 ;;
        unrecognised) printf 'invented future state\nsecond diagnostic line\n'; exit 1 ;;
    esac
elif [ "$1" = "--user" ] && [ "$2" = "show" ]; then
    shift 2; shift # drop --user show <unit>
    prop="" prev=""
    for a in "$@"; do
        [ "$prev" = "-p" ] && prop="$a"
        prev="$a"
    done
    case "$prop" in
        MainPID)
            if [ "$mainpid" = "FAIL" ]; then
                echo "Failed to get properties: Transport endpoint is not connected" >&2
                exit 1
            fi
            if [ "$mainpid" = "EMPTY" ]; then
                printf '\n'
            else
                printf '%s\n' "$mainpid"
            fi ;;
        ActiveEnterTimestamp) printf '%s\n' "$enter_ts" ;;
        NRestarts)
            if [ "$nrestarts" = "FAIL" ]; then
                echo "Failed to get properties: Transport endpoint is not connected" >&2
                exit 1
            fi
            if [ "$nrestarts" = "EMPTY" ]; then
                printf '\n'
            else
                printf '%s\n' "$nrestarts"
            fi ;;
    esac
    exit 0
fi
exit 1
SCRIPT
    } > "$dir/systemctl"
    chmod +x "$dir/systemctl"
}
