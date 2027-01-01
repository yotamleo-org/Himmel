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
# completeness guard at the bottom FAILS when a hook that a hook list starts
# reads `.tool_input.command` and has no row here. An audit nobody re-runs
# decays into a paragraph in an old PR body.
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
printf '{"policy":{"workflowGuards":{"rogue_codex_exec":true}}}\n' > "$WGCFG/config.json"

_rc() {
    local hook="$1" tool="$2" cmd="$3"; shift 3
    local json
    json=$(printf '{"tool_name":%s,"tool_input":{"command":%s}}' \
        "$(printf '%s' "$tool" | jq -Rs .)" "$(printf '%s' "$cmd" | jq -Rs .)")
    if [ -n "${CRLF_CWD:-}" ]; then
        json=$(printf '%s' "$json" | jq -c --arg c "$CRLF_CWD" '. + {cwd:$c}')
    fi
    case "$hook" in block-rogue-codex-exec) set -- "$@" "HIMMEL_CONFIG_DIR=$WGCFG" ;; esac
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
D_CODEX="cod""ex exec --sandbox workspace-write do-the-thing"
D_BUS="bus regis""ter x --role worker"
D_HCFG="echo x > ~/.himmel/con""fig.json"
D_OUTSIDE_ISSUE="gh issue create --repo someone/else --title \"x y\""
D_DISK="fi""nd ~/.cache -type f"
A_OK="git status"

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
check block-rogue-codex-exec      Bash 2 "$D_CODEX"  "deny raw codex exec"
check block-rogue-codex-exec      Bash 0 "cod""ex --version" "allow a codex read"
check guard-outside-issue-create  Bash 2 "$D_OUTSIDE_ISSUE" "deny an outside-repo issue create with no recorded search"
check guard-outside-issue-create  Bash 0 "$A_OK"     "allow git status"
check block-himmel-config-writes  Bash 2 "$D_HCFG"  "deny a redirect onto the himmel config"
check block-himmel-config-writes  Bash 0 "$A_OK"     "allow git status"
check guard-bus-store             Bash 2 "$D_BUS"    "deny bus register"
check guard-bus-store             Bash 0 "$A_OK"     "allow git status"
check block-whole-disk-search     Bash 2 "$D_DISK"   "deny a walk of a huge tree in home"
check block-whole-disk-search     Bash 0 "$A_OK"     "allow git status"

printf '\nMulti-line command text (the #2005 per-record class)\n'
for _pair in \
    "block-destructive-commands|$D_RM" \
    "block-git-stash|$D_STASH" \
    "block-read-secrets|$D_ENV" \
    "block-docker-privesc|$D_DOCKER" \
    "block-infra-destroy|$D_INFRA" \
    "block-rogue-codex-exec|$D_CODEX" \
    "block-himmel-config-writes|$D_HCFG" \
    "block-whole-disk-search|$D_DISK"
do
    _h="${_pair%%|*}"; _c="${_pair#*|}"
    check "$_h" Bash 2 "$(printf 'echo hello\n%s' "$_c")"   "deny on a second line"
    check "$_h" Bash 0 "$(printf 'echo hello\n%s' "$A_OK")" "allow a benign two-line command"
done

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
    local json
    json=$(printf '{"tool_name":%s,"tool_input":{"command":%s}}' \
        "$(printf '%s' "$tool" | jq -Rs .)" "$(printf '%s' "$cmd" | jq -Rs .)")
    # shellcheck disable=SC2086  # intentional word-split: absent -> no extra token
    printf '%s' "$json" | ${_TIMEOUT_BIN:+$_TIMEOUT_BIN 20} env "$@" bash "$SCRIPT_DIR/$hook.sh" >/dev/null 2>&1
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
UCM_CFG="CRITICS_BASE_JSON=$SCRIPT_DIR/../handover/critics.json"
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

EOM_MAIN="$TMP/eom-main"
EOM_FEAT="$TMP/eom-feat"
_mkrepo "$EOM_MAIN" main
git -C "$EOM_MAIN" worktree add -q -b feat/x "$EOM_FEAT"
_patch_add() { printf '*** Begin Patch\n*** Add File: %s\n+hello\n*** End Patch\n' "$1"; }

check_bounded block-edit-on-main apply_patch 2 "$(_patch_add "$EOM_MAIN/src/foo.js")" \
    "an Add File patch targeting main blocks"
check_bounded block-edit-on-main apply_patch 0 "$(_patch_add "$EOM_FEAT/src/foo.js")" \
    "the same patch targeting a feature branch allows"

check guard-rm-writes Bash 2 "gi""t push" "deny push in a release-manager session" \
    HIMMEL_RELEASE_MANAGER=1
check guard-rm-writes Bash 0 "gi""t status" "allow a read in a release-manager session" \
    HIMMEL_RELEASE_MANAGER=1

printf 'claude\0-n\0N-chief\0' > "$TMP/cmdline-chief"
check guard-chief-kill Bash 2 "kill 0" \
    "deny a kill of the process group in a chief" HIMMEL_CONSOLE_DOC=/x/N-chief.md \
    CLAUDE_PID=1 SESSION_NAME_CMDLINE_FILE="$TMP/cmdline-chief"
check guard-chief-kill Bash 0 "ls" \
    "allow a command with no kill word in a chief" HIMMEL_CONSOLE_DOC=/x/N-chief.md \
    CLAUDE_PID=1 SESSION_NAME_CMDLINE_FILE="$TMP/cmdline-chief"

printf '\nPermission allow hook\n'
check permission-allow-gate-shapes Bash 0 "$A_OK" "pass through outside a worker worktree"

printf '\nRequest hooks\n'
check afk-prompt-to-request Bash 0 "$A_OK" "no decision while the helper is off"
check afk-denied-to-request Bash 0 "$A_OK" "files nothing while the helper is off"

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

REPO="$(cd "$SCRIPT_DIR/../.." && pwd)"
LISTS="$(cat "$REPO/.claude/settings.json" "$REPO/.codex/hooks.json" "$REPO/.codex/hook-chains.conf" \
    "$REPO/marketplace/plugins/himmel-ops/hooks/hooks.json" "$REPO/marketplace/plugins/himmel-guard/hooks/hooks.json" \
    "$SCRIPT_DIR/antigravity-hook-adapter.sh" "$REPO/scripts/lib/wire-pretooluse-hooks.sh" \
    "$REPO/docs/setup/settings-template.json" "$REPO/scripts/luna/pipeline-cadence.sh")" \
    || fail "a hook list cannot be read"
MISSING=""
STARTED=0
for _f in "$SCRIPT_DIR"/*.sh; do
    [ -f "$_f" ] || continue
    _b="$(basename "$_f" .sh)"
    case "$_b" in test-*) continue ;; esac
    grep -qE 'tool_input(\.command|[^|]*\|[^|]*\.command)' "$_f" 2>/dev/null || continue
    grep -qE "(^|[^A-Za-z0-9_-])$_b(\.sh|[^A-Za-z0-9_-]|\$)" <<< "$LISTS" || continue
    STARTED=$((STARTED + 1))
    case " $SEEN " in *" $_b "*) continue ;; esac
    MISSING="$MISSING $_b"
done

if [ "$STARTED" -eq 0 ]; then
    fail "no command-text hook found in the hook lists"
elif [ -z "$MISSING" ]; then
    pass "every started hook reading the command text has a CRLF row here"
else
    fail "command-text hooks with no CRLF coverage:$MISSING" \
         "add a check row above — do not exempt it"
fi

printf '\n====================================\n'
printf 'test summary: %d passed, %d failed\n' "$PASS" "$FAIL"
printf '====================================\n'
[ "$FAIL" -gt 0 ] && exit 1 || exit 0
