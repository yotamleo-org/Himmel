#!/usr/bin/env bash
# test-crlf-boundary.sh — the CRLF-at-boundary audit, made durable.
#
# THE CLASS. A carriage return in CRLF-encoded command text silently changes the
# verdict of a position-sensitive text scanner. Proven three times now:
#   * A captured variable carried a trailing CR into an
#     arithmetic context.
#   * PR #2005 r2 — the pin-dir fence checked a record's LAST character for the
#     line-continuation backslash. Under CRLF the last character is the CR, so
#     escape detection never fired and continued scripts went UNSCANNED: a
#     fail-open in a security fence, in both dialects.
#   * This ticket — four more, found by probing every command-text hook instead
#     of waiting for the next incident. Two were fail-OPEN
#     (check-cr-marker-on-pr-create let a PR ship past a pending CR marker;
#     block-merged-pr-commit let a commit land on an already-merged branch),
#     one flipped a verdict the wrong way, one silently skipped an advisory.
#
# The standing rule is "strip at the CAPTURE boundary, never per use site", and
# after #2005 exactly one scanner honoured it. This suite is the audit that
# closed the class — and, more importantly, the thing that keeps it closed: the
# completeness guard at the bottom FAILS when a hook reads `.tool_input.command`
# and has no row here. An audit nobody re-runs decays into a paragraph in an old
# PR body.
#
# METHOD. rc-proofs against the REAL hooks, never assertions about them. Every
# row runs the hook three ways — LF, one terminal CR, and every line terminated
# with CRLF — and requires the CRLF verdicts to equal the LF verdict. The LF run
# is checked against an EXPECTED rc FIRST: a payload that never reaches the code
# under test proves nothing, and a suite full of such rows is the vacuous-verdict
# trap, a green suite that tests nothing. A row whose LF baseline is wrong fails
# LOUDLY as VACUOUS instead of quietly passing.
#
# The trigger literals below are spelled with a "" split. They are payloads for
# deny hooks that are LIVE on this repo's own sessions, and written whole they
# make the file hazardous to EDIT: a tool call carrying the literal is denied by
# the very hook under test. The split is inert at runtime — the shell
# concatenates before the payload is built.
#
# Usage: bash scripts/hooks/test-crlf-boundary.sh
# Exit:  0 all passed, 1 any failed.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

command -v jq >/dev/null 2>&1 || { printf 'SKIP: jq not installed\n'; exit 0; }

PASS=0
FAIL=0
SEEN=""

pass() { printf '  PASS: %s\n' "$1"; PASS=$((PASS + 1)); }
fail() { printf '  FAIL: %s\n' "$1"; [ $# -ge 2 ] && printf '        %s\n' "$2"; FAIL=$((FAIL + 1)); }

CR="$(printf '\r')"

WGCFG="$(mktemp -d -t crlf-wgcfg.XXXXXX)" || exit 1
printf '{"policy":{"workflowGuards":{"rogue_claude_schedule":true,"rogue_codex_exec":true}}}\n' > "$WGCFG/config.json"

_rc() {
    local hook="$1" tool="$2" cmd="$3"; shift 3
    local json
    json=$(printf '{"tool_name":%s,"tool_input":{"command":%s}}' \
        "$(printf '%s' "$tool" | jq -Rs .)" "$(printf '%s' "$cmd" | jq -Rs .)")
    if [ -n "${CRLF_TP:-}" ]; then
        json=$(printf '%s' "$json" | jq -c --arg t "$CRLF_TP" '. + {transcript_path:$t}')
    fi
    if [ -n "${CRLF_AGENT:-}" ]; then
        json=$(printf '%s' "$json" | jq -c --arg a "$CRLF_AGENT" '. + {agent_id:$a}')
    fi
    if [ -n "${CRLF_CWD:-}" ]; then
        json=$(printf '%s' "$json" | jq -c --arg c "$CRLF_CWD" '. + {cwd:$c}')
    fi
    case "$hook" in block-rogue-*) set -- "$@" "HIMMEL_CONFIG_DIR=$WGCFG" ;; esac
    if [ $# -gt 0 ]; then
        env "$@" bash "$SCRIPT_DIR/$hook.sh" >/dev/null 2>&1 < <(printf '%s' "$json")
    else
        bash "$SCRIPT_DIR/$hook.sh" >/dev/null 2>&1 < <(printf '%s' "$json")
    fi
    echo "$?"
}

_crlf() { printf '%s' "$1" | sed "s/\$/$CR/"; }

check() {
    local hook="$1" tool="$2" want="$3" cmd="$4" label="$5"; shift 5
    case " $SEEN " in *" $hook "*) ;; *) SEEN="$SEEN $hook" ;; esac

    local lf cr_tail cr_all
    lf="$(_rc "$hook" "$tool" "$cmd" "$@")"
    if [ "$lf" != "$want" ]; then
        fail "$hook / $label — VACUOUS" \
             "LF baseline rc=$lf, expected rc=$want: this payload does not exercise the hook, so its CRLF result proves nothing"
        return
    fi

    cr_tail="$(_rc "$hook" "$tool" "$cmd$CR" "$@")"
    cr_all="$(_rc "$hook" "$tool" "$(_crlf "$cmd")" "$@")"

    if [ "$cr_tail" = "$lf" ] && [ "$cr_all" = "$lf" ]; then
        pass "$hook / $label (rc=$lf under LF, terminal-CR and CRLF)"
    else
        fail "$hook / $label — CRLF CHANGES THE VERDICT" \
             "LF=$lf terminal-CR=$cr_tail CRLF=$cr_all — strip CRs at the capture boundary, not at the use site"
    fi
}

D_RM="r""m -rf /tmp/crlf-probe-x"
D_RESET="gi""t rese""t --hard"
D_STASH="gi""t stas""h"
D_ENV="ca""t .e""nv"
D_DOCKER="dock""er run --privileged img sh"
D_INFRA="terra""form destr""oy"
D_SCHED="schta""sks /create /tn X /tr \"cla""ude load h\" /sc ONCE /st 04:30 /f"
D_CODEX="cod""ex exec --sandbox workspace-write do-the-thing"
D_TAIL="bash scripts/cr/clear-review-mar""ker.sh | tai""l -5"
D_QUIET="bash scripts/test-check-c""i.sh"
D_RELAY="CLAUDE_PID=1 bash x.sh"
D_PRCHECK="bash scripts/cr/pr-check-cont""ext.sh"
D_PRCHECK_ENV="bash scripts/cr/pr-check-e""nv.sh CR_CLAUDE_AGENTS"
D_LIFT="echo x > ~/.himmel/state/usage-lift.json"
D_LIFTSET="bash scripts/lib/usage-lift.sh set seven_day"
D_BUS="bus regis""ter x --role worker"
D_HCFG="echo x > ~/.himmel/con""fig.json"
D_RELOP="jira rele""ase opera""tor spec R1 --keys K-2"
D_RELOP_EOL="jira rele""ase opera""tor"
D_OUTSIDE_ISSUE="gh issue create --repo someone/else --title \"x y\""
A_OK="git status"
D_MERGE="cd /tmp && bash scripts/handover/merge-on-gr""een.sh --go f"
A_MERGE="bash scripts/handover/merge-on-gr""een.sh --go f"

printf '\nSingle-line command text\n'
check block-destructive-commands  Bash 2 "$D_RM"     "deny recursive delete"
check block-destructive-commands  Bash 2 "$D_RESET"  "deny hard reset"
check block-destructive-commands  Bash 0 "$A_OK"     "allow git status"
check block-git-stash             Bash 2 "$D_STASH"  "deny stash mutation"
check block-git-stash             Bash 0 "$A_OK"     "allow git status"
check block-read-secrets          Bash 2 "$D_ENV"    "deny dotenv read"
check block-read-secrets          Bash 0 "$A_OK"     "allow git status"
check block-docker-privesc        Bash 2 "$D_DOCKER" "deny privileged container"
check block-docker-privesc        Bash 0 "dock""er ps" "allow a docker read"
check block-infra-destroy         Bash 2 "$D_INFRA"  "deny an infra destroy verb"
check block-infra-destroy         Bash 0 "terra""form plan" "allow an infra read"
check block-rogue-claude-schedule Bash 2 "$D_SCHED"  "deny rogue scheduled agent"
check block-rogue-claude-schedule Bash 0 "$A_OK"     "allow git status"
check block-rogue-codex-exec      Bash 2 "$D_CODEX"  "deny raw codex exec"
check block-rogue-codex-exec      Bash 0 "cod""ex --version" "allow a codex read"
check block-tail-pipe-on-gates    Bash 2 "$D_TAIL"   "deny gate piped to tail"
check block-tail-pipe-on-gates    Bash 0 "$A_OK"     "allow git status"
check require-quiet-run           Bash 2 "$D_QUIET"  "deny bare suite run"
check require-quiet-run           Bash 0 "$A_OK"     "allow git status"
check guard-relay-writes          Bash 2 "$D_RELAY"  "deny env-override under the relay marker" \
    HIMMEL_CONSOLE_RELAY=1
check guard-relay-writes          Bash 0 "$D_RELAY"  "marker unset allows the same text" \
    -u HIMMEL_CONSOLE_RELAY
check guard-pr-check-literal      Bash 2 "$D_PRCHECK" "deny the step-0 literal with no provable lane"
check guard-pr-check-literal      Bash 2 "$D_PRCHECK_ENV" "deny the pr-check-env literal with no provable lane"
check guard-pr-check-literal      Bash 0 "$A_OK"     "allow git status"
check guard-outside-issue-create  Bash 2 "$D_OUTSIDE_ISSUE" "deny an outside-repo issue create with no recorded search"
check guard-outside-issue-create  Bash 0 "$A_OK"     "allow git status"
check block-bank-lift-writes      Bash 2 "$D_LIFT"   "deny a redirect onto the bank lift"
check block-bank-lift-writes      Bash 2 "$D_LIFTSET" "deny usage-lift.sh set"
check block-bank-lift-writes      Bash 0 "$A_OK"     "allow git status"
check block-himmel-config-writes  Bash 2 "$D_HCFG"  "deny a redirect onto the himmel config"
check block-himmel-config-writes  Bash 0 "$A_OK"     "allow git status"
check guard-bus-store             Bash 2 "$D_BUS"    "deny bus register"
check guard-bus-store             Bash 0 "$A_OK"     "allow git status"
CRLF_AGENT="crlf-subagent"
check block-subagent-release-operator Bash 2 "$D_RELOP" "deny a subagent's operator write"
check block-subagent-release-operator Bash 0 "$A_OK"    "allow git status from a subagent"
CRLF_AGENT=""
check block-subagent-release-operator Bash 0 "$D_RELOP" "allow the same text from the main session"
check block-station-load-test     Bash 2 "seq 32 | xargs -P 32 -I{} bash x.sh" "deny a 32-way xargs fan-out from a worker" HIMMEL_WORKER=1
check block-station-load-test     Bash 2 "for i in \$(seq 32); do bash x.sh & done; wait" "deny a 32-way background loop from a worker" HIMMEL_WORKER=1
check block-station-load-test     Bash 2 $'for i in $(seq 32)\ndo\n  bash x.sh &\ndone' "deny a multi-line 32-way background loop from a fleet worker" HIMMEL_CONSOLE_LEG=1
check block-station-load-test     Bash 0 "seq 2 | xargs -P 2 -I{} bash x.sh" "allow a 2-way xargs fan-out from a worker" HIMMEL_WORKER=1
check block-station-load-test     Bash 0 "seq 32 | xargs -P 32 -I{} bash x.sh" "allow the same text outside a worker" -u HIMMEL_WORKER -u HIMMEL_CONSOLE_LEG
check block-unbounded-tmp-walk    Bash 2 "find ~/himmel_tmp -type f" "deny an unbounded find of the himmel_tmp root"
check block-unbounded-tmp-walk    Bash 0 "find ~/himmel_tmp -maxdepth 1" "allow a bounded find of the himmel_tmp root"
check guard-identical-denied-retry Bash 0 "$A_OK"    "allow git status (byte-exact match, so a CR-tail command is a different command)"

printf '\nMulti-line command text (the #2005 per-record class)\n'
for _pair in \
    "block-destructive-commands|$D_RM" \
    "block-git-stash|$D_STASH" \
    "block-read-secrets|$D_ENV" \
    "block-docker-privesc|$D_DOCKER" \
    "block-infra-destroy|$D_INFRA" \
    "block-rogue-claude-schedule|$D_SCHED" \
    "block-rogue-codex-exec|$D_CODEX" \
    "block-tail-pipe-on-gates|$D_TAIL" \
    "require-quiet-run|$D_QUIET" \
    "block-bank-lift-writes|$D_LIFT" \
    "block-bank-lift-writes|$D_LIFTSET" \
    "block-himmel-config-writes|$D_HCFG"
do
    _h="${_pair%%|*}"; _c="${_pair#*|}"
    check "$_h" Bash 2 "$(printf 'echo hello\n%s' "$_c")"   "deny on a second line"
    check "$_h" Bash 0 "$(printf 'echo hello\n%s' "$A_OK")" "allow a benign two-line command"
done
CRLF_AGENT="crlf-subagent"
check block-subagent-release-operator Bash 2 "$(printf '%s\necho hello' "$D_RELOP_EOL")" "deny with operator ending the first line"
check block-subagent-release-operator Bash 0 "$(printf 'echo hello\n%s' "$A_OK")" "allow a benign two-line command"
CRLF_AGENT=""

LF=$'\n'
D_ENV_TRAIL_CR="${D_ENV}${CR}"
D_ENV_TRAIL_CRLF="${D_ENV}${CR}${LF}"
D_ENV_MID_CR="${D_ENV%v}${CR}v"
D_ENV_SEP_CR="${D_ENV%% *} ${CR} ${D_ENV#* }"

_rd_probe() {
    local cmd="$1" want="$2" label="$3"
    local rc
    rc="$(_rc block-read-secrets Bash "$cmd")"
    if [ "$rc" = "$want" ]; then
        pass "block-read-secrets / $label (rc=$rc)"
    else
        fail "block-read-secrets / $label" "rc=$rc, expected $want"
    fi
}

printf '\nblock-read-secrets — CR-carrying token bypass\n'
_rd_probe "$D_ENV_TRAIL_CR"   2 "token + trailing CR denies"
_rd_probe "$D_ENV_TRAIL_CRLF" 2 "token + trailing CRLF denies"
_rd_probe "$D_ENV_MID_CR"     2 "token-internal CR denies (stated behaviour: every CR in a token is stripped before comparison — .en<CR>v normalises to .env)"
_rd_probe "$D_ENV_SEP_CR"     2 "CR as its own separate token still denies (discriminator — guards against a future blanket strip)"

HD_MARKER="EOF_HIMMEL_2525"
HD_LINE1="$D_ENV"
HD_LINE2="cat > /tmp/acme-2525-hd-out <<'${HD_MARKER}'"
HD_LINE3="DATA_WITH_EMBEDDED_CR_HERE${CR}TAIL"
HD_LINE4="$HD_MARKER"
CMD_HEREDOC="${HD_LINE1}${LF}${HD_LINE2}${LF}${HD_LINE3}${LF}${HD_LINE4}"
HD_JSON=$(printf '{"tool_name":"Bash","tool_input":{"command":%s}}' "$(printf '%s' "$CMD_HEREDOC" | jq -Rs .)")
HD_OUT="$(bash "$SCRIPT_DIR/block-read-secrets.sh" <<<"$HD_JSON" 2>&1 1>/dev/null)"
HD_RC=$?
HD_NEEDLE="DATA_WITH_EMBEDDED_CR_HERE${CR}TAIL"

if [ "$HD_RC" = "2" ]; then
    pass "block-read-secrets / multi-clause command with a genuine secret-read line still denies (rc=$HD_RC)"
else
    fail "block-read-secrets / multi-clause command with a genuine secret-read line" "rc=$HD_RC, expected 2"
fi

if grep -qF "$HD_NEEDLE" <<<"$HD_OUT"; then
    pass "block-read-secrets / heredoc-adjacent embedded CR survives byte-for-byte in the echoed command (SOH-tail property)"
else
    fail "block-read-secrets / heredoc-adjacent embedded CR did NOT survive" \
         "the denial message no longer echoes the CR verbatim — a blanket strip on \$cmd would do exactly this"
fi

TMP="$(mktemp -d "${TMPDIR:-/tmp}/crlf-boundary.XXXXXX")" || { echo "FATAL: mktemp -d failed" >&2; exit 1; }
[ -n "$TMP" ] || { echo "FATAL: mktemp -d returned empty" >&2; exit 1; }

BWIMC_BASE="${HOME:?}"
case "$BWIMC_BASE" in /tmp|/temp|/tmp/*|*/tmp/*|*/temp/*)BWIMC_BASE="$(cd "$(dirname "$0")/../../.." && pwd)" ;; esac
BWIMC_FIX="$(mktemp -d "$BWIMC_BASE/.himmel-crlf-bwimc.XXXXXX")" || { echo "FATAL: mktemp -d (HOME) failed" >&2; exit 1; }
[ -n "$BWIMC_FIX" ] || { echo "FATAL: mktemp -d (HOME) returned empty" >&2; exit 1; }

trap 'rm -rf "$TMP" "$BWIMC_FIX" "$WGCFG"' EXIT

_mkrepo() {
    mkdir -p "$1"
    git -C "$1" init -q
    git -C "$1" symbolic-ref HEAD "refs/heads/$2"
    git -C "$1" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
}

_TIMEOUT_BIN=""
if command -v timeout >/dev/null 2>&1; then
    _TIMEOUT_BIN="timeout"
elif command -v gtimeout >/dev/null 2>&1; then
    _TIMEOUT_BIN="gtimeout"
fi

_rc_bounded() {
    local hook="$1" tool="$2" cmd="$3"; shift 3
    local json cwd="" arg
    local -a envargs=()
    for arg in "$@"; do
        case "$arg" in
            _BOUNDED_CWD=*) cwd="${arg#_BOUNDED_CWD=}" ;;
            *) envargs+=("$arg") ;;
        esac
    done
    if [ -n "$cwd" ]; then
        json=$(printf '{"tool_name":%s,"tool_input":{"command":%s,"cwd":%s}}' \
            "$(printf '%s' "$tool" | jq -Rs .)" "$(printf '%s' "$cmd" | jq -Rs .)" "$(printf '%s' "$cwd" | jq -Rs .)")
    else
        json=$(printf '{"tool_name":%s,"tool_input":{"command":%s}}' \
            "$(printf '%s' "$tool" | jq -Rs .)" "$(printf '%s' "$cmd" | jq -Rs .)")
    fi
    # shellcheck disable=SC2086  # intentional word-split: absent -> no extra token
    printf '%s' "$json" | ${_TIMEOUT_BIN:+$_TIMEOUT_BIN 20} env ${envargs[@]+"${envargs[@]}"} bash "$SCRIPT_DIR/$hook.sh" >/dev/null 2>&1
    echo "$?"
}

check_bounded() {
    local hook="$1" tool="$2" want="$3" cmd="$4" label="$5"; shift 5
    case " $SEEN " in *" $hook "*) ;; *) SEEN="$SEEN $hook" ;; esac

    local lf cr_tail cr_all
    lf="$(_rc_bounded "$hook" "$tool" "$cmd" "$@")"
    if [ "$lf" != "$want" ]; then
        fail "$hook / $label — VACUOUS" \
             "LF baseline rc=$lf, expected rc=$want: this payload does not exercise the hook, so its CRLF result proves nothing"
        return
    fi

    cr_tail="$(_rc_bounded "$hook" "$tool" "$cmd$CR" "$@")"
    cr_all="$(_rc_bounded "$hook" "$tool" "$(_crlf "$cmd")" "$@")"

    if [ "$cr_tail" = "$lf" ] && [ "$cr_all" = "$lf" ]; then
        pass "$hook / $label (rc=$lf under LF, terminal-CR and CRLF)"
    else
        fail "$hook / $label — CRLF CHANGES THE VERDICT" \
             "LF=$lf terminal-CR=$cr_tail CRLF=$cr_all — strip CRs at the capture boundary, not at the use site"
    fi
}

printf '\nStateful command-text hooks (closeout)\n'

check_verdict() {
    local decide_fn="$1" hook="$2" want="$3" cmd="$4" label="$5"; shift 5
    case " $SEEN " in *" $hook "*) ;; *) SEEN="$SEEN $hook" ;; esac

    local lf cr_tail cr_all
    lf="$("$decide_fn" "$cmd" "$@")"
    if [ "$lf" != "$want" ]; then
        fail "$hook / $label — VACUOUS" \
             "LF baseline=$lf, expected $want: this payload does not exercise the hook, so its CRLF result proves nothing"
        return
    fi
    cr_tail="$("$decide_fn" "$cmd$CR" "$@")"
    cr_all="$("$decide_fn" "$(_crlf "$cmd")" "$@")"
    if [ "$cr_tail" = "$lf" ] && [ "$cr_all" = "$lf" ]; then
        pass "$hook / $label ($lf under LF, terminal-CR and CRLF)"
    else
        fail "$hook / $label — CRLF CHANGES THE VERDICT" \
             "LF=$lf terminal-CR=$cr_tail CRLF=$cr_all — strip CRs at the capture boundary, not at the use site"
    fi
}

_decide_auto_approve() {
    local cmd="$1"; shift
    local out
    out=$(printf '{"tool_name":"Bash","tool_input":{"command":%s}}' "$(printf '%s' "$cmd" | jq -Rs .)" \
        | ${_TIMEOUT_BIN:+$_TIMEOUT_BIN 20} env "$@" bash "$SCRIPT_DIR/auto-approve-safe-bash.sh" 2>/dev/null)
    if grep -q '"permissionDecision":"allow"' <<< "$out"; then echo ALLOW; else echo PASS; fi
}
_decide_cadence() {
    local cmd="$1"; shift
    local out
    out=$(printf '{"tool_name":"Bash","tool_input":{"command":%s}}' "$(printf '%s' "$cmd" | jq -Rs .)" \
        | ${_TIMEOUT_BIN:+$_TIMEOUT_BIN 20} env "$@" bash "$SCRIPT_DIR/cadence-approve-engines.sh" 2>/dev/null)
    if grep -q '"permissionDecision":"allow"' <<< "$out"; then echo ALLOW; else echo PASS; fi
}

check_verdict _decide_auto_approve auto-approve-safe-bash ALLOW \
    "gi""t log --oneline -1" "allow a read-only git log"
check_verdict _decide_auto_approve auto-approve-safe-bash PASS \
    "gi""t push origin main" "never auto-approve a push"
check_verdict _decide_auto_approve auto-approve-safe-bash ALLOW \
    "$(printf 'echo hello\ncat README.md')" "allow across a benign two-line command"

CADENCE_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
if command -v cygpath >/dev/null 2>&1; then
    CADENCE_ROOT="$(cygpath -m "$CADENCE_ROOT")"
fi
CADENCE_ENGINE="${CADENCE_ROOT}/marketplace/plugins/obsidian-triage/skills/vault-lint/vault_lint.py"
# shellcheck disable=SC1003 # '\\' is tr's two-char escape for one backslash
CADENCE_ENGINE_BS="$(printf '%s' "$CADENCE_ENGINE" | tr '/' '\\')"

check_verdict _decide_cadence cadence-approve-engines ALLOW \
    "python \"${CADENCE_ENGINE_BS}\" vault" "allow the enumerated vault-lint engine"
check_verdict _decide_cadence cadence-approve-engines PASS \
    "gi""t status" "never grant a non-enumerated command"
check_verdict _decide_cadence cadence-approve-engines ALLOW \
    "$(printf 'cd "%s"\npython "%s" vault' "$CADENCE_ROOT" "$CADENCE_ENGINE_BS")" \
    "allow across a nav-then-engine two-line command"

RTK_SILENT="$TMP/rtk-silent"
mkdir -p "$RTK_SILENT"
printf '#!/usr/bin/env bash\ncat >/dev/null\nexit 0\n' > "$RTK_SILENT/rtk"
chmod +x "$RTK_SILENT/rtk"
_decide_rtk_commit() {
    local cmd="$1"; shift
    local out rc=0
    out=$(printf '{"tool_name":"Bash","cwd":"/w/.claude/worktrees/x","tool_input":{"command":%s}}' "$(printf '%s' "$cmd" | jq -Rs .)" \
        | ${_TIMEOUT_BIN:+$_TIMEOUT_BIN 20} env PATH="$RTK_SILENT:$PATH" "$@" bash "$SCRIPT_DIR/rtk-hook-guard.sh" 2>/dev/null) || rc=$?
    if [ "$rc" -ne 0 ]; then
        echo "ERR rc=$rc"
    elif grep -q '"permissionDecision":"allow"' <<< "$out"; then
        echo REWRITE
    else
        echo PASS
    fi
}
check_verdict _decide_rtk_commit rtk-hook-guard REWRITE \
    "gi""t commit -F msg" "a worker's lone commit keeps the rtk rewrite" HIMMEL_CONSOLE_LEG=1
check_verdict _decide_rtk_commit rtk-hook-guard PASS \
    "$(printf 'gi''t commit -F msg\necho hello')" "never rewrite a two-line command" HIMMEL_CONSOLE_LEG=1

MARKER_REPO="$TMP/marker-repo"
_mkrepo "$MARKER_REPO" main
mkdir -p "$MARKER_REPO/.git/cr-pending/feat"
: > "$MARKER_REPO/.git/cr-pending/feat/x"

check_bounded check-cr-marker-on-pr-create Bash 2 "gh pr crea""te --head feat/x" \
    "marker present + --head as the last token blocks" \
    CLAUDE_PROJECT_DIR="$MARKER_REPO"
check_bounded check-cr-marker-on-pr-create Bash 0 "gh pr crea""te --head feat/y" \
    "no marker for this branch allows" CLAUDE_PROJECT_DIR="$MARKER_REPO"

GH_MERGED="$TMP/gh-merged"
cat > "$GH_MERGED" <<'STUB'
#!/usr/bin/env bash
echo "1"
STUB
chmod +x "$GH_MERGED"

MPC_REPO="$TMP/mpc-repo"
_mkrepo "$MPC_REPO" "feat/my-feature"

check_bounded block-merged-pr-commit Bash 2 "gi""t -C $MPC_REPO commi""t" \
    "bare 'commit' as the last token blocks" \
    FORGE=github GH_CMD="$GH_MERGED"
check_bounded block-merged-pr-commit Bash 2 "$(printf 'echo hello\ngi''t -C %s commi''t' "$MPC_REPO")" \
    "same regression across a two-line command" \
    FORGE=github GH_CMD="$GH_MERGED"
check_bounded block-merged-pr-commit Bash 2 "gi""t -C $MPC_REPO commi""t -m x" \
    "commit with a message (not the last token) still blocks" \
    FORGE=github GH_CMD="$GH_MERGED"
check_bounded block-merged-pr-commit Bash 0 "gi""t -C $MPC_REPO status" \
    "a non-commit command allows" FORGE=github GH_CMD="$GH_MERGED"

CHOKE_REGISTRY="$SCRIPT_DIR/../chokepoints.json"
CHOKE_ENTRY=$(jq -r 'to_entries[] | select(.key | endswith("merge-on-green.sh")) | "\(.key)\t\((.value.seam_env_vars // [])[0])"' "$CHOKE_REGISTRY")
CHOKE_PATH="${CHOKE_ENTRY%%$'\t'*}"
CHOKE_VAR="${CHOKE_ENTRY#*$'\t'}"

if [ -n "$CHOKE_PATH" ] && [ -n "$CHOKE_VAR" ]; then
    check_bounded block-chokepoint-env-prefix Bash 2 "${CHOKE_VAR}=x bash $CHOKE_PATH" \
        "env-prefixed chokepoint invocation blocks" \
        -u ENV_PREFIX_GUARD_OK -u CHOKEPOINT_REGISTRY
    check_bounded block-chokepoint-env-prefix Bash 0 "gi""t status" \
        "unrelated command allows" -u ENV_PREFIX_GUARD_OK -u CHOKEPOINT_REGISTRY
    check_bounded block-chokepoint-env-prefix Bash 2 "$(printf 'echo hello\n%s=x bash %s' "$CHOKE_VAR" "$CHOKE_PATH")" \
        "same block on the second line of a compound" \
        -u ENV_PREFIX_GUARD_OK -u CHOKEPOINT_REGISTRY
else
    fail "block-chokepoint-env-prefix — fixture missing" \
         "scripts/chokepoints.json no longer carries a merge-on-green.sh entry"
fi

TWF_MAIN="$TMP/twf-main"
TWF_FEAT="$TMP/twf-feat"
_mkrepo "$TWF_MAIN" main
_mkrepo "$TWF_FEAT" "feat/x"

check_bounded block-terminal-write-fence Bash 2 "gi""t push origin main" \
    "external-write: git push blocks"
check_bounded block-terminal-write-fence Bash 0 "gi""t status" \
    "external-write: a read allows"

_TWF_OLDPWD="$PWD"
cd "$TWF_MAIN" || true
check_bounded block-terminal-write-fence Bash 2 "gi""t commi""t -m x" \
    "write-on-main: a commit on the checked-out main branch blocks" \
    CODEX_EXTERNAL_WRITES_OK=1
cd "$TWF_FEAT" || true
check_bounded block-terminal-write-fence Bash 0 "gi""t commi""t -m x" \
    "write-on-main: the same commit on a feature branch allows" \
    CODEX_EXTERNAL_WRITES_OK=1
cd "$_TWF_OLDPWD" || true

BWIMC_MAIN="$BWIMC_FIX/bwimc-main"
_mkrepo "$BWIMC_MAIN" main

check_bounded block-write-into-main-checkout Bash 2 \
    "echo x > $BWIMC_MAIN/bad.txt" \
    "redirect write into a checkout on main blocks"
check_bounded block-write-into-main-checkout Bash 0 "$A_OK" \
    "allow git status"

UCM_REPO="$TMP/ucm-repo"
mkdir -p "$UCM_REPO"
git -C "$UCM_REPO" init -q
git -C "$UCM_REPO" remote add origin https://github.com/o/r.git
git -C "$UCM_REPO" config --local himmel.coderabbit true
printf '%s\n' '{"kind":"avail","head":"abc123","model":"codex","status":"ok"}' \
    '{"kind":"avail","head":"abc123","model":"claude","status":"ok"}' > "$UCM_REPO/.git/cr-critic-scores.jsonl"
UCM_CFG="CRITICS_BASE_JSON=$SCRIPT_DIR/../cr/critics.json"
UCM_OVERLAY="CRITICS_LOCAL_JSON=$TMP/no-overlay.json"

UCM_BIN="$TMP/ucm-bin"
mkdir -p "$UCM_BIN"
cat > "$UCM_BIN/gh" <<'STUB'
#!/usr/bin/env bash
case "${GH_STUB_MODE:?}" in error) exit 1 ;; esac
case "$*" in
  *"reviews(last:"*)
    echo '{"data":{"repository":{"pullRequest":{"reviews":{"totalCount":1,"nodes":[{"author":{"login":"coderabbitai","__typename":"Bot"},"commit":{"oid":"abc123"},"state":"COMMENTED","body":"looks fine","comments":{"totalCount":1}}]}}}}}'
    exit 0 ;;
  # gate 4 (trust path) resolves the nwo + default branch, then
  # reads the trust list and the PR's file listing: README.md only, no hit.
  *"repo view"*defaultBranchRef*) printf main; exit 0 ;;
  *"repo view"*) printf o/r; exit 0 ;;
esac
case "$1 $2" in
  "api repos/o/r/contents/scripts/ci/ci-trust-paths.txt"*) printf '^scripts/ci/\n' ;;
  "api repos/o/r/pulls/42/files"*) printf 'README.md\t\n' ;;
  "api repos/o/r/pulls/42") echo 'abc123|1' ;;
  "api repos/o/r/pulls/42/reviews") echo '[]' ;;
  "pr view") echo '{"number":42,"headRefOid":"abc123","url":"https://github.com/o/r/pull/42"}' ;;
  "api graphql")
    case "$GH_STUB_MODE" in
      unresolved) echo '{"data":{"repository":{"pullRequest":{"reviewThreads":{"nodes":[{"isResolved":false,"comments":{"nodes":[{"author":{"login":"coderabbitai"}}]}}]}}}}}' ;;
      *) echo '{"data":{"repository":{"pullRequest":{"reviewThreads":{"pageInfo":{"hasNextPage":false},"nodes":[{"isResolved":true,"comments":{"nodes":[{"author":{"login":"coderabbitai"}}]}}]}}}}}' ;;
    esac ;;
  "api repos/o/r/commits/abc123/check-runs"*) echo '{"check_runs":[]}' ;;
  "api repos/o/r/commits/abc123/statuses"*)
    echo '[{"context":"CodeRabbit","state":"success","description":"Review completed","created_at":"2026-07-16T19:10:05Z","creator":{"id":136622811,"login":"coderabbitai[bot]","type":"Bot"}}]' ;;
  *) echo '{}' ;;
esac
STUB
chmod +x "$UCM_BIN/gh"

_UCM_OLDPWD="$PWD"
cd "$UCM_REPO" || true
check_bounded block-unresolved-cr-merge Bash 2 "gh pr mer""ge 42 --squash" \
    "unresolved CodeRabbit threads block a merge" \
    -u ARMAUTOMERGE -u CR_MERGE_GATE_OK -u HIMMEL_CONSOLE_LEG -u CRITICS_JSON -u CR_PROFILE "$UCM_CFG" "$UCM_OVERLAY" GH_STUB_MODE=unresolved PATH="$UCM_BIN:$PATH"
check_bounded block-unresolved-cr-merge Bash 0 "gh pr mer""ge 42 --squash --match-head-commit abc123" \
    "a clean review allows the merge" \
    -u ARMAUTOMERGE -u CR_MERGE_GATE_OK -u HIMMEL_CONSOLE_LEG -u CRITICS_JSON -u CR_PROFILE "$UCM_CFG" "$UCM_OVERLAY" GH_STUB_MODE=clean PATH="$UCM_BIN:$PATH"
cd "$_UCM_OLDPWD" || true

check_bounded block-worker-write-fence Bash 2 "gi""t config remote.origin.url https://evil.example/x.git" \
    "an origin repoint on a dispatched worker blocks" \
    "HIMMEL_WORKER=1"
check_bounded block-worker-write-fence Bash 0 "gi""t status" \
    "a read on a dispatched worker allows" \
    "HIMMEL_WORKER=1"

GE_PROJECT="$TMP/ge-project"
mkdir -p "$GE_PROJECT/scripts/hooks" "$GE_PROJECT/scripts/guardrails" "$GE_PROJECT/scripts/lib"
cp "$SCRIPT_DIR/block-graphify-egress.sh" "$GE_PROJECT/scripts/hooks/block-graphify-egress.sh"
cp "$SCRIPT_DIR/../guardrails/lib.sh" "$GE_PROJECT/scripts/guardrails/lib.sh"
cp "$SCRIPT_DIR/../lib/bash-ast.sh" "$GE_PROJECT/scripts/lib/bash-ast.sh"
cat > "$GE_PROJECT/scripts/guardrails/graphify-fence.sh" <<'FENCE'
#!/usr/bin/env bash
echo "FENCE_INVOKED"
exit 0
FENCE
chmod +x "$GE_PROJECT/scripts/guardrails/graphify-fence.sh"

_decide_graphify_reach() {
    local out
    out=$(printf '{"tool_name":"Bash","tool_input":{"command":%s}}' "$(printf '%s' "$1" | jq -Rs .)" \
        | ${_TIMEOUT_BIN:+$_TIMEOUT_BIN 20} env CLAUDE_PROJECT_DIR="$GE_PROJECT" bash "$GE_PROJECT/scripts/hooks/block-graphify-egress.sh" 2>&1)
    if grep -q FENCE_INVOKED <<< "$out"; then echo REACH; else echo SKIP; fi
}

check_verdict _decide_graphify_reach block-graphify-egress REACH \
    "gra""phify update /tmp/crlf-boundary-x --backend claude" \
    "a direct invocation reaches the fence"
check_verdict _decide_graphify_reach block-graphify-egress SKIP \
    "gre""p -rn graphify /tmp/x" "a bare mention never reaches the fence"

JIRA_CLI="/c/Users/x/himmel/scripts/jira/dist/index.js"
# shellcheck disable=SC2016 # single-quoted $(...) is a literal unevaluated payload, not code to run here
D_JIRA_WRITE='no''de '"$JIRA_CLI"' create --type Task --title x --desc "$(cat /tmp/a.md)"'

check_bounded block-jira-compound-write Bash 2 "$D_JIRA_WRITE" \
    "a \$(...)-interpolated create is bounced"
check_bounded block-jira-compound-write Bash 0 "ec""ho hello" \
    "an unrelated command allows"
check_bounded block-jira-compound-write Bash 2 "$(printf 'echo hello\n%s' "$D_JIRA_WRITE")" \
    "the same write on the second line of a compound is bounced"

EOM_MAIN="$TMP/eom-main"
EOM_FEAT="$TMP/eom-feat"
_mkrepo "$EOM_MAIN" main
git -C "$EOM_MAIN" worktree add -q -b feat/x "$EOM_FEAT"
_patch_add() { printf '*** Begin Patch\n*** Add File: %s\n+hello\n*** End Patch\n' "$1"; }

check_bounded block-edit-on-main apply_patch 2 "$(_patch_add "$EOM_MAIN/src/foo.js")" \
    "an Add File patch targeting main blocks"
check_bounded block-edit-on-main apply_patch 0 "$(_patch_add "$EOM_FEAT/src/foo.js")" \
    "the same patch targeting a feature branch allows"

BELS_MAIN="$TMP/bels-main"
BELS_FEAT="$TMP/bels-feat"
_mkrepo "$BELS_MAIN" main
mkdir -p "$BELS_MAIN/.claude"
git -C "$BELS_MAIN" worktree add -q -b feat/x "$BELS_FEAT"
mkdir -p "$BELS_FEAT/.claude"

check_bounded block-edit-live-settings Bash 2 \
    "echo pwned > $BELS_MAIN/.claude/settings.json" \
    "a Bash redirect into the primary checkout's settings.json blocks" \
    "_BOUNDED_CWD=$BELS_MAIN"
check_bounded block-edit-live-settings Bash 0 \
    "echo pwned > $BELS_FEAT/.claude/settings.json" \
    "the same redirect into a linked worktree's settings.json allows" \
    "_BOUNDED_CWD=$BELS_FEAT"

TRIG_BIN="$TMP/trig-bin"
mkdir -p "$TRIG_BIN"
cat > "$TRIG_BIN/gh" <<'STUB'
#!/usr/bin/env bash
if [ "${1:-}" = "pr" ] && [ "${2:-}" = "view" ]; then
    if [ -n "${FAKE_GH_HEAD_SHA:-}" ]; then printf '%s\n' "$FAKE_GH_HEAD_SHA"; exit 0; fi
    if [ -n "${FAKE_GH_PR_VIEW_JSON:-}" ]; then printf '%s\n' "$FAKE_GH_PR_VIEW_JSON"; exit 0; fi
    exit 1
fi
if [ "${1:-}" = "api" ]; then cat "${FAKE_GH_COMMENTS_FILE:-/dev/null}" 2>/dev/null || true; exit 0; fi
if [ "${1:-}" = "pr" ] && [ "${2:-}" = "comment" ]; then
    body=""
    while [ "$#" -gt 0 ]; do case "$1" in --body) body="${2:-}"; shift ;; esac; shift; done
    printf '%s\n' "$body" >> "${FAKE_GH_COMMENT_LOG:?}"
    exit 0
fi
exit 0
STUB
chmod +x "$TRIG_BIN/gh"
TRIG_LOG="$TMP/trig-comment.log"
TRIG_COMMENTS="$TMP/trig-existing.txt"
TRIG_LEDGER="$TMP/trig-ledger"
: > "$TRIG_LOG"; : > "$TRIG_COMMENTS"

_decide_posted_prcreate_run() {
    local cmd="$1" out="$2"
    : > "$TRIG_LOG"
    local payload
    payload=$(jq -nc --arg cmd "$cmd" --arg out "$out" \
        '{tool_name:"Bash",tool_input:{command:$cmd},tool_response:{stdout:$out,stderr:""}}')
    # shellcheck disable=SC2086  # intentional word-split: absent -> no extra token
    printf '%s' "$payload" | ${_TIMEOUT_BIN:+$_TIMEOUT_BIN 20} env PATH="$TRIG_BIN:$PATH" FAKE_GH_COMMENT_LOG="$TRIG_LOG" \
        CR_TRIGGER_REPOS="acme/widget" \
        bash "$SCRIPT_DIR/trigger-cr-on-pr-create.sh" >/dev/null 2>&1
    wc -l < "$TRIG_LOG" | tr -d ' '
}
_decide_posted_prcreate() { _decide_posted_prcreate_run "$1" "https://github.com/acme/widget/pull/1461"; }
_decide_posted_prcreate_nourl() { _decide_posted_prcreate_run "$1" ""; }
_decide_posted_push() {
    local cmd="$1"
    : > "$TRIG_LOG"; rm -f "$TRIG_LEDGER"
    local payload pr_view
    pr_view=$(jq -nc --arg sha "sha-aaa111" \
        '{number:301, headRefOid:$sha, state:"OPEN", url:"https://github.com/acme/widget/pull/301"}')
    payload=$(jq -nc --arg cmd "$cmd" '{tool_name:"Bash",tool_input:{command:$cmd},tool_response:{stdout:"",stderr:""}}')
    # shellcheck disable=SC2086  # intentional word-split: absent -> no extra token
    printf '%s' "$payload" | ${_TIMEOUT_BIN:+$_TIMEOUT_BIN 20} env PATH="$TRIG_BIN:$PATH" FAKE_GH_COMMENT_LOG="$TRIG_LOG" \
        FAKE_GH_COMMENTS_FILE="$TRIG_COMMENTS" CR_TRIGGER_LEDGER_PATH="$TRIG_LEDGER" \
        CR_TRIGGER_REPOS="acme/widget" FAKE_GH_PR_VIEW_JSON="$pr_view" \
        bash "$SCRIPT_DIR/trigger-cr-on-push.sh" >/dev/null 2>&1
    wc -l < "$TRIG_LOG" | tr -d ' '
}

check_verdict _decide_posted_prcreate trigger-cr-on-pr-create 1 \
    "gh pr crea""te --base main --title t --body b" "a real PR URL in the response posts"
check_verdict _decide_posted_prcreate_nourl trigger-cr-on-pr-create 0 \
    "gh pr crea""te --base main" "no PR URL in the response posts nothing"

CONT_PUSH="$(printf 'gi''t \134\012  pu''sh')"
check_verdict _decide_posted_push trigger-cr-on-push 1 "$CONT_PUSH" \
    "a real backslash-continuation git-push posts"
check_verdict _decide_posted_push trigger-cr-on-push 0 "gi""t status" \
    "an unrelated command posts nothing"

RC_BIG="$TMP/read-clamp-big.txt"
RC_SMALL="$TMP/read-clamp-small.txt"
printf '1\n2\n3\n4\n5\n' > "$RC_BIG"
printf '1\n' > "$RC_SMALL"

check read-clamp Bash 2 "ca""t $RC_BIG" "deny whole-file cat over the limit" \
    HIMMEL_CONSOLE_LEG=1 HIMMEL_READ_CLAMP_LINES=1
check read-clamp Bash 0 "ca""t $RC_SMALL" "allow a file at/under the limit" \
    HIMMEL_CONSOLE_LEG=1 HIMMEL_READ_CLAMP_LINES=1
check read-clamp Bash 0 "ca""t $RC_BIG" "gate off (HIMMEL_CONSOLE_LEG unset) allows" \
    -u HIMMEL_CONSOLE_LEG HIMMEL_READ_CLAMP_LINES=1

MB_HOME="$TMP/mbl-home"
MB_IDX="$MB_HOME/.claude/projects/p/memory/MEMORY.md"
mkdir -p "$MB_HOME/.claude/projects/p/memory"
printf -- '- %0250d\n' 0 > "$MB_IDX"
check memory-bash-line-check Bash 2 "cat >> $MB_IDX" "over-long index line flagged" \
    HOME="$MB_HOME"
check memory-bash-line-check Bash 0 "echo hi" "command not naming MEMORY.md ignored" \
    HOME="$MB_HOME"

check guard-judge-writes Bash 2 "gi""t push" "deny push in a judge session" \
    HIMMEL_CONSOLE_JUDGE=1
check guard-judge-writes Bash 0 "gi""t status" "allow a read in a judge session" \
    HIMMEL_CONSOLE_JUDGE=1

check guard-rm-writes Bash 2 "gi""t push" "deny push in a release-manager session" \
    HIMMEL_RELEASE_MANAGER=1
check guard-rm-writes Bash 0 "gi""t status" "allow a read in a release-manager session" \
    HIMMEL_RELEASE_MANAGER=1

printf 'claude\0-n\0N-chief\0' > "$TMP/cmdline-chief"
check guard-chief-foreground Bash 2 "bash scripts/handover/chief-kit/wrap-merged.sh --pr 12" \
    "deny a foreground long kit script in a chief" HIMMEL_CONSOLE_DOC=/x/N-chief.md \
    CLAUDE_PID=1 SESSION_NAME_CMDLINE_FILE="$TMP/cmdline-chief"
check guard-chief-foreground Bash 0 "bash scripts/handover/chief-kit/go.sh x" \
    "allow a short kit script in a chief" HIMMEL_CONSOLE_DOC=/x/N-chief.md \
    CLAUDE_PID=1 SESSION_NAME_CMDLINE_FILE="$TMP/cmdline-chief"
check guard-chief-kill Bash 2 "kill 0" \
    "deny a kill of the process group in a chief" HIMMEL_CONSOLE_DOC=/x/N-chief.md \
    CLAUDE_PID=1 SESSION_NAME_CMDLINE_FILE="$TMP/cmdline-chief"
check guard-chief-kill Bash 0 "ls" \
    "allow a command with no kill word in a chief" HIMMEL_CONSOLE_DOC=/x/N-chief.md \
    CLAUDE_PID=1 SESSION_NAME_CMDLINE_FILE="$TMP/cmdline-chief"

LCX="$TMP/legctx"
mkdir -p "$LCX/cfg/projects/p" "$LCX/cfg/plugins/claude-hud/context-cache" "$LCX/handovers/u/b"
LCX_DOC="$LCX/handovers/u/b/ACME-9-N77-crlf-2026-10-06.md"
LCX_TR="$LCX/cfg/projects/p/sess.jsonl"
printf -- '---\n---\n# brief\n\n## Results\n\n- 10:01 LIVE — working\n' > "$LCX_DOC"
jq -cn --arg t "load $LCX_DOC and continue" '{type:"user",timestamp:"2026-10-06T10:00:00.000Z",message:{role:"user",content:$t}}' > "$LCX_TR"
printf '%s\n' '{"type":"assistant","message":{"usage":{"input_tokens":1}}}' >> "$LCX_TR"
if command -v sha256sum >/dev/null 2>&1; then LCX_SHA="$(printf '%s' "$LCX_TR" | sha256sum | cut -d' ' -f1)"
else LCX_SHA="$(printf '%s' "$LCX_TR" | shasum -a 256 | cut -d' ' -f1)"; fi
printf '{"used_percentage":90,"remaining_percentage":10,"context_window_size":200000,"saved_at":%s000}' \
    "$(date +%s)" > "$LCX/cfg/plugins/claude-hud/context-cache/$LCX_SHA.json"
CRLF_TP="$LCX_TR"
check guard-worker-context-handoff Bash 2 "ls -la" "deny ordinary work at 90 %" \
    HIMMEL_CONSOLE_LEG=1 HIMMEL_CONSOLE_NAME=T-chief HIMMEL_WORKER_SESSION_CONTEXT_MODE=compact \
    "CLAUDE_CONFIG_DIR=$LCX/cfg" "HANDOVER_DIR=$LCX/handovers"
check guard-worker-context-handoff Bash 0 "bash scripts/handover/wrap-subtree-check.sh" "allow a hand-off command at 90 %" \
    HIMMEL_CONSOLE_LEG=1 HIMMEL_CONSOLE_NAME=T-chief HIMMEL_WORKER_SESSION_CONTEXT_MODE=compact \
    "CLAUDE_CONFIG_DIR=$LCX/cfg" "HANDOVER_DIR=$LCX/handovers"
CRLF_TP=""

printf '\nPermission allow hook\n'
check permission-allow-gate-shapes Bash 0 "$A_OK" "pass through outside a worker worktree"

printf '\nThread-resolve allow hook\n'
check allow-thread-resolve Bash 0 "$A_OK" "no decision on a plain command"

printf '\nGrant hooks\n'
CRLF_GD="$(mktemp -d -t crlf-grant.XXXXXX)" || exit 1
check approval-grant-check   Bash 0 "$A_OK" "no decision without a grant" "AFK_GRANT_DIR=$CRLF_GD"
check approval-grant-request Bash 0 "$A_OK" "tap exits 0"                 "AFK_GRANT_DIR=$CRLF_GD"
check afk-prompt-to-request Bash 0 "$A_OK" "no decision while the helper is off"
check afk-denied-to-request Bash 0 "$A_OK" "files nothing while the helper is off"
rmdir "$CRLF_GD"

printf '\nMerge-compound guard\n'
check guard-merge-compound Bash 2 "$D_MERGE" "deny a cd compound before merge-on-green"
check guard-merge-compound Bash 0 "$A_MERGE" "allow the bare relative spelling"

printf '\nAntigravity read fence\n'
D_AGY_FENCE_GEMINI="ca""t ~/.gem""ini/con""fig/hooks.json"
D_AGY_FENCE_CD="c""d ~/.gem""ini"
check block-antigravity-read-fence Bash 2 "$D_AGY_FENCE_GEMINI" "deny ~/.gemini/config read"
check block-antigravity-read-fence Bash 2 "$D_AGY_FENCE_CD" "deny cd into ~/.gemini"
check block-antigravity-read-fence Bash 2 "$(printf 'echo hello\n%s' "$D_AGY_FENCE_CD")" "deny cd into ~/.gemini on second line"
check block-antigravity-read-fence Bash 0 "$A_OK" "allow git status"

PHI_TMP="$(mktemp -d "${TMPDIR:-/tmp}/crlf-phi.XXXXXX")" || { printf 'FAIL: mktemp\n'; exit 1; }
mkdir -p "$PHI_TMP/salus-vault/notes" "$PHI_TMP/himmel"
: > "$PHI_TMP/salus-vault/.salus"
_decide_phi_mark() {
    local cmd="$1" h
    h="$(mktemp -d "$PHI_TMP/h.XXXXXX")" || { echo MKTEMP-FAILED; return; }
    printf '{"session_id":"crlf-phi","tool_name":"Bash","cwd":%s,"tool_input":{"command":%s}}' \
        "$(printf '%s' "$PHI_TMP/himmel" | jq -Rs .)" "$(printf '%s' "$cmd" | jq -Rs .)" \
        | env -u CLAUDE_GLM_CONFIG_DIR HOME="$h" bash "$SCRIPT_DIR/phi-read-mark.sh" >/dev/null 2>&1
    if [ -e "$h/.himmel/phi-taint/crlf-phi" ]; then echo MARKED; else echo CLEAR; fi
}
check_verdict _decide_phi_mark phi-read-mark MARKED "cat $PHI_TMP/salus-vault/notes/visit.md" "a cat under a .salus root marks"
check_verdict _decide_phi_mark phi-read-mark CLEAR "cat $PHI_TMP/himmel/README.md" "a himmel-only read is not marked"
rm -rf "$PHI_TMP"

AGY_SALUS="$TMP/agy-salus"
mkdir -p "$AGY_SALUS"
: > "$AGY_SALUS/.salus"
CRLF_CWD="$AGY_SALUS" check block-agy-salus-egress Bash 2 "sc""p x h:" "deny a network copy in a salus cwd"
CRLF_CWD="$AGY_SALUS" check block-agy-salus-egress Bash 0 "ls" "allow a local listing in a salus cwd"

printf '\nCompleteness guard\n'

MISSING=""
for _f in "$SCRIPT_DIR"/*.sh; do
    [ -f "$_f" ] || continue
    _b="$(basename "$_f" .sh)"
    case "$_b" in test-*) continue ;; esac
    grep -q 'tool_input\.command' "$_f" 2>/dev/null || continue
    case " $SEEN " in *" $_b "*) continue ;; esac
    MISSING="$MISSING $_b"
done

if [ -z "$MISSING" ]; then
    pass "every hook reading .tool_input.command has a CRLF row here"
else
    fail "command-text hooks with no CRLF coverage:$MISSING" \
         "add a check row above — do not exempt it"
fi

printf '\n====================================\n'
printf 'test summary: %d passed, %d failed\n' "$PASS" "$FAIL"
printf '====================================\n'
[ "$FAIL" -gt 0 ] && exit 1 || exit 0
