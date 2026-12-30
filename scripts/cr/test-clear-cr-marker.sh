#!/usr/bin/env bash
# shellcheck shell=bash extended-analysis=false
# Tests for cr/clear-review-marker.sh — the CR-marker clearing
# chokepoint. The script has NO env seams for the ledger / check-ci / gh (gate
# integrity: a caller-pointed ledger would forge the evidence the clear reads).
set -uo pipefail
_TK='ACME-'

unset ARMAUTOMERGE CR_MERGE_GATE_OK CR_REQUIRE_CROSS_MODEL HIMMEL_REPO

export FORCE_COLOR=3
export HIMMEL_POLICY_FOLLOWS_HOME=1

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
CLEAR="$SCRIPT_DIR/clear-review-marker.sh"
LEDGER_APPEND="$SCRIPT_DIR/ledger-append.sh"
REVIEW_ROUND="$SCRIPT_DIR/review-round.sh"
LOCK_LIB="$SCRIPT_DIR/../lib/shared-branch-lock.sh"
DEFAULT_BASE_LIB="$SCRIPT_DIR/../lib/review-default-base.sh"
TIMEOUT_BIN_LIB="$SCRIPT_DIR/../lib/timeout-bin.sh"
# shellcheck source=scripts/lib/timeout-bin.sh
# shellcheck disable=SC1091
. "$TIMEOUT_BIN_LIB"
FLOOR_MJS="$SCRIPT_DIR/claude-floor.mjs"
CODEX_SKILL="$ROOT/.agents/skills/pr-check/SKILL.md"
# shellcheck source=scripts/lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/fixture-tempdir.sh"
# shellcheck source=scripts/lib/red-control.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/red-control.sh"

PASS=0
FAIL=0
LAST_CLEAR_OUT=""
pass() { PASS=$((PASS + 1)); }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1" >&2; }

REPO_TEMPLATE=""
build_repo_template() {
    REPO_TEMPLATE=$(fixture_mktemp_dir) || return 1
    (
        fixture_enter_git_init_dir "$REPO_TEMPLATE" || exit 1
        git init -q -b main .
        git config user.email t@t.t; git config user.name t
        echo hi > f.txt
        git add f.txt
        git commit -qm "base"
        git checkout -qb feat/x
        echo more >> f.txt
        echo ':' > g.sh
        git add g.sh
        git commit -qam "work"
        git init -q --bare .git/test-origin.git
        git remote add origin .git/test-origin.git
        git push -q -u origin feat/x
    ) >/dev/null 2>&1 || { rm -rf "$REPO_TEMPLATE"; return 1; }
    TEMPLATE_SHA=$(git -C "$REPO_TEMPLATE" rev-parse --verify refs/heads/feat/x) \
        || { echo "FAIL: rev-parse refs/heads/feat/x failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    mkdir -p "$REPO_TEMPLATE/scripts/cr" "$REPO_TEMPLATE/scripts/lib" "$REPO_TEMPLATE/bin" \
        || { echo "FAIL: mkdir of template scaffold dirs failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    cp "$CLEAR" "$REPO_TEMPLATE/scripts/cr/clear-review-marker.sh" \
        || { echo "FAIL: cp clear-review-marker.sh into template failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    cp "$(dirname "$CLEAR")/../lib/chokepoint-seam-guard.sh" "$REPO_TEMPLATE/scripts/lib/chokepoint-seam-guard.sh" \
        || { echo "FAIL: cp chokepoint-seam-guard.sh into template failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    cp "$SCRIPT_DIR/../lib/station-id.cjs" "$SCRIPT_DIR/../lib/policy-home.cjs" "$SCRIPT_DIR/../lib/config-seam-gate.sh" "$REPO_TEMPLATE/scripts/lib/" \
        || { echo "FAIL: cp station resolver into template failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    cp "$LEDGER_APPEND" "$REPO_TEMPLATE/scripts/cr/ledger-append.sh" \
        || { echo "FAIL: cp ledger-append.sh into template failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    cp "$(dirname "$CLEAR")/blast-scope.cjs" "$REPO_TEMPLATE/scripts/cr/blast-scope.cjs" \
        || { echo "FAIL: cp blast-scope.cjs into template failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    cp "$(dirname "$CLEAR")/anchor-handoff.sh" "$REPO_TEMPLATE/scripts/cr/anchor-handoff.sh" \
        || { echo "FAIL: cp anchor-handoff.sh into template failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    cp "$(dirname "$CLEAR")/set-impl-family.sh" "$REPO_TEMPLATE/scripts/cr/set-impl-family.sh" \
        || { echo "FAIL: cp set-impl-family.sh into template failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    cp "$REVIEW_ROUND" "$REPO_TEMPLATE/scripts/cr/review-round.sh" \
        || { echo "FAIL: cp review-round.sh into template failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    cp "$(dirname "$CLEAR")/ledger-amend-auth.js" "$REPO_TEMPLATE/scripts/cr/ledger-amend-auth.js" \
        || { echo "FAIL: cp ledger-amend-auth.js into template failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    cp "$SCRIPT_DIR/../lib/model-family.cjs" "$REPO_TEMPLATE/scripts/lib/model-family.cjs" \
        || { echo "FAIL: cp model-family.cjs into template failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    cp "$LOCK_LIB" "$REPO_TEMPLATE/scripts/lib/shared-branch-lock.sh" \
        || { echo "FAIL: cp shared-branch-lock.sh into template failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    cp "$DEFAULT_BASE_LIB" "$REPO_TEMPLATE/scripts/lib/review-default-base.sh" \
        || { echo "FAIL: cp review-default-base.sh into template failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    cp "$TIMEOUT_BIN_LIB" "$REPO_TEMPLATE/scripts/lib/timeout-bin.sh" \
        || { echo "FAIL: cp timeout-bin.sh into template failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    cp "$(dirname "$CLEAR")/../lib/merge-block-alert.sh" "$REPO_TEMPLATE/scripts/lib/merge-block-alert.sh" \
        || { echo "FAIL: cp merge-block-alert.sh into template failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    cp "$(dirname "$CLEAR")/single-family.sh" "$REPO_TEMPLATE/scripts/cr/single-family.sh" \
        || { echo "FAIL: cp single-family.sh into template failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    cp "$(dirname "$CLEAR")/../lib/git-clean.sh" "$REPO_TEMPLATE/scripts/lib/git-clean.sh" \
        || { echo "FAIL: cp git-clean.sh into template failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    cp "$(dirname "$CLEAR")/floor-provenance.sh" "$REPO_TEMPLATE/scripts/cr/floor-provenance.sh" \
        || { echo "FAIL: cp floor-provenance.sh into template failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    cp "$FLOOR_MJS" "$REPO_TEMPLATE/scripts/cr/claude-floor.mjs" \
        || { echo "FAIL: cp claude-floor.mjs into template failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    mkdir -p "$REPO_TEMPLATE/scripts/lint" \
        || { echo "FAIL: mkdir of template scripts/lint failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    cp "$(dirname "$CLEAR")/../lint/check-history-comments.sh" "$(dirname "$CLEAR")/../lint/ticket-refs.awk" "$(dirname "$CLEAR")/../lint/ticket-ref-allow.tsv" "$REPO_TEMPLATE/scripts/lint/" \
        || { echo "FAIL: cp history-comments gate files into template failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    git -C "$REPO_TEMPLATE" add -A scripts/cr scripts/lib scripts/lint bin \
        || { echo "FAIL: git add of template scaffold scripts failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
}
FLOOR_KEYS=$(fixture_mktemp_dir) || { echo "FAIL: mktemp for the floor key dir failed" >&2; exit 1; }
export CR_FLOOR_KEY_DIR="$FLOOR_KEYS/keys"
export HOME="$FLOOR_KEYS/home"
mkdir -p "$HOME"
trap '[ -n "$REPO_TEMPLATE" ] && rm -rf "$REPO_TEMPLATE"; rm -rf "$FLOOR_KEYS"' EXIT
node "$FLOOR_MJS" init-key >/dev/null || { echo "FAIL: floor key init failed" >&2; exit 1; }
printf '{"allowFrom":["12345"]}\n' > "$FLOOR_KEYS/access.json"
export TELEGRAM_ACCESS_PATH="$FLOOR_KEYS/access.json"
export MERGE_BLOCK_ALERT_CMD=true
stub_alert_sink() {
    # shellcheck disable=SC2016  # the sink script's $1/$2 expand when it runs, not here
    printf '#!/usr/bin/env bash\nprintf "%%s|%%s\\n" "$1" "$2" >> %q\nprintf "%%s\\n" "${3:-}" >> %q\nexit %s\n' "$1/alert.log" "$1/alert.kind" "$2" > "$1/bin/alert-sink"
    chmod +x "$1/bin/alert-sink"
    export MERGE_BLOCK_ALERT_CMD="$1/bin/alert-sink"
}
alert_count() { if [ -f "$1/alert.log" ]; then wc -l < "$1/alert.log" | tr -d ' '; else echo 0; fi; }
build_repo_template || { echo "FAIL: could not build repo template fixture" >&2; exit 1; }

make_repo() {
    tmp=$(fixture_mktemp_dir) || return 1
    cp -R "$REPO_TEMPLATE"/. "$tmp"/ || { rm -rf "$tmp"; return 1; }
    sha="$TEMPLATE_SHA"
}

write_marker() {
    local tmp="$1" sha="$2" lane="${3:-full}" endpoint="${4:-.git/test-origin.git}" base="${5:-}" ts="${6:-2026-07-16T10:00:00+02:00}"
    if [ -z "$base" ]; then
        base=$(git -C "$tmp" rev-parse --verify refs/heads/main 2>/dev/null || echo deadbeef)
    fi
    mkdir -p "$tmp/.git/cr-pending/feat"
    printf '%s | %s | %s | origin | refs/heads/feat/x | %s | %s\n' "$ts" "$sha" "$lane" "$endpoint" "$base" > "$tmp/.git/cr-pending/feat/x"
}

write_ledger() {
    local tmp="$1"; shift
    : > "$tmp/.git/cr-critic-scores.jsonl"
    local l
    for l in "$@"; do printf '%s\n' "$l" >> "$tmp/.git/cr-critic-scores.jsonl"; done
}

avail_ok()   { printf '{"kind":"avail","head":"%s","model":"codex","status":"ok"}' "$1"; }
avail_bad()  { printf '{"kind":"avail","head":"%s","model":"coderabbit","status":"unavailable"}' "$1"; }
avail_ok_claude() { printf '{"kind":"avail","head":"%s","model":"claude","status":"ok"}' "$1"; }
avail_ok_floor() { printf '{"kind":"avail","head":"%s","model":"claude-floor","status":"ok"}' "$1"; }
write_floor_artifact() {
    local tmp="$1" head="$2" hash="${3:-}" unsigned="${4:-}" base art
    git -C "$tmp" push -q origin main >/dev/null 2>&1
    base=$(git -C "$tmp" rev-parse --verify refs/heads/main)
    [ -n "$hash" ] || hash=$(git -C "$tmp" -c core.abbrev=10 diff --no-color --no-ext-diff "$base...$head" | git -C "$tmp" hash-object --stdin)
    mkdir -p "$tmp/.git/cr-floor"
    art="$tmp/.git/cr-floor/$head.json"
    printf '{"schema":2,"head":"%s","base":"%s","diff_hash":"%s","session_id":"00000000-0000-4000-8000-000000000001","dispatch_id":"00000000-0000-4000-8000-0000000000d1","model":"claude-floor","family":"claude","same_model":true,"context_free":true,"findings":[]}\n' \
        "$head" "$base" "$hash" > "$art"
    [ "$unsigned" = unsigned ] && return 0
    printf '{"id":"00000000-0000-4000-8000-0000000000d1","status":"completed","outcome":{"is_error":false,"session_id":"00000000-0000-4000-8000-000000000001"}}\n' > "$tmp/floor-row.json"
    node "$FLOOR_MJS" sign "$art" "$tmp/floor-row.json" > "$art.signed" && mv "$art.signed" "$art"
}
avail_reason() {
    local head="$1" model="$2" status="$3" reason="${4:-}"
    if [ -n "$reason" ]; then
        printf '{"kind":"avail","head":"%s","model":"%s","status":"%s","reason":"%s"}' "$head" "$model" "$status" "$reason"
    else
        printf '{"kind":"avail","head":"%s","model":"%s","status":"%s"}' "$head" "$model" "$status"
    fi
}
finding()    { printf '{"kind":"finding","head":"%s","model":"codex","finding_id":"codex-1","severity":"%s","file":"a.sh","line":1,"verdict":"%s"}' "$1" "$2" "$3"; }

stub_gh() {
    local tmp="$1" pr="${2:-}" head="${3:-${sha:-}}"
    if [ -z "$pr" ]; then
        cat > "$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
# Fail closed unless the lookup is an explicit --head query — a positional
# `gh pr view <branch>` must never satisfy these tests (coderabbit).
for a in "$@"; do [ "$a" = "--head" ] && exit 0; done
echo "positional PR lookup used" >&2
exit 1
STUB
    else
        cat > "$tmp/bin/gh" <<STUB
#!/usr/bin/env bash
for a in "\$@"; do [ "\$a" = "--head" ] && { echo "$pr $head"; exit 0; }; done
echo "positional PR lookup used" >&2
exit 1
STUB
    fi
    chmod +x "$tmp/bin/gh"
}

stub_gh_broken() {
    cat > "$1/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "HTTP 401: Bad credentials" >&2
exit 1
STUB
    chmod +x "$1/bin/gh"
}

stub_check_ci() {
    printf '#!/usr/bin/env bash\n' > "$1/scripts/check-ci.sh"
    if [ -n "${3:-}" ]; then printf "printf '%%s\\n' %q\n" "$3" >> "$1/scripts/check-ci.sh"; fi
    printf 'exit %s\n' "$2" >> "$1/scripts/check-ci.sh"
    chmod +x "$1/scripts/check-ci.sh"
}

run_clear() {
    local tmp="$1" expected="$2" name="$3"; shift 3
    local rc=0 out _env=()
    [ -n "${CM_ANCHOR_SELF:-}" ] && _env=(HIMMEL_REPO="$tmp")
    out=$(cd "$tmp" && env ${_env[@]+"${_env[@]}"} PATH="$tmp/bin:$PATH" bash "$tmp/scripts/cr/clear-review-marker.sh" "$@" 2>&1) || rc=$?
    LAST_CLEAR_OUT="$out"
    if [ "$rc" -eq "$expected" ]; then pass; else
        fail "$name (expected rc=$expected, got $rc)"; echo "    out: $out" >&2
    fi
}

append_ledger() {
    local tmp="$1" name="$2"; shift 2
    local rc=0 out
    out=$(cd "$tmp" && bash "$tmp/scripts/cr/ledger-append.sh" "$@" 2>&1) || rc=$?
    if [ "$rc" -eq 0 ]; then pass; else
        fail "$name (ledger append rc=$rc)"; echo "    out: $out" >&2
    fi
}

marker_exists() { [ -f "$1/.git/cr-pending/feat/x" ]; }

write_sweeps() {
    local tmp="$1" l; shift
    mkdir -p "$tmp/.git/cr-class-sweeps/feat"
    : > "$tmp/.git/cr-class-sweeps/feat/x"
    for l in "$@"; do printf '%s\n' "$l" >> "$tmp/.git/cr-class-sweeps/feat/x"; done
}

site_files() {
    printf 'echo a\n' > a.sh; printf 'echo b\n' > b.sh; printf 'echo c\n' > c.sh
    git add a.sh b.sh c.sh
}

echo "== clear-review-marker.sh tests =="

# shellcheck disable=SC2016  # ERE fragment; $ is an anchor, do not expand
skill_invocation_re() {
    printf 'bash [^[:space:]]*%s\\.sh"?[[:space:]]+%s([[:space:]]|$)' "$1" "$2"
}
if grep -Eq "$(skill_invocation_re ledger-append amend)" "$CODEX_SKILL"; then pass; else
    fail "Codex skill records blocking findings in the CR ledger"
fi
if grep -Eq "$(skill_invocation_re ledger-append avail)" "$CODEX_SKILL"; then pass; else
    fail "Codex skill records critic availability in the CR ledger"
fi
# shellcheck disable=SC2016  # literal markdown backticks in the quoted prose; not command substitution
if grep -Eq 'bash [^[:space:]]*pr-check-context\.sh"?' "$CODEX_SKILL" \
    && grep -Fq -- 'substituted literal `<branch>` / `<head>` / `<marker>`' "$CODEX_SKILL" \
    && grep -Fq -- '--head <head>' "$CODEX_SKILL"; then pass; else
    fail "Codex skill records ledger evidence with the full HEAD SHA"
fi
if grep -Eq "$(skill_invocation_re clear-review-marker "'<branch>'")" "$CODEX_SKILL"; then pass; else
    fail "Codex skill routes marker clearing through clear-review-marker.sh"
fi
# shellcheck disable=SC2016  # literal forbidden contract; do not expand $marker
if grep -Eq '(^|[;&|])[[:space:]]*(if[[:space:]]+)?!?[[:space:]]*rm([[:space:]]|$)[^;&|]*(\$marker|\$\{marker\})' "$CODEX_SKILL"; then
    fail "Codex skill must not clear its CR marker with direct rm"
else
    pass
fi

contract_order_ok() {
    awk '
        /`/ { next }
        !head  && /bash [^[:space:]]*pr-check-context\.sh"?/                { head = NR }
        !find_ && /bash [^[:space:]]*ledger-append\.sh"?[[:space:]]+amend/   { find_ = NR }
        !avail && /bash [^[:space:]]*ledger-append\.sh"?[[:space:]]+avail/   { avail = NR }
        !clear && /bash [^[:space:]]*clear-review-marker\.sh"?[[:space:]]+.?<branch>/ { clear = NR }
        END { exit !(head && find_ && avail && clear &&
                     head < find_ && head < avail &&
                     find_ < clear && avail < clear) }
    ' "$CODEX_SKILL"
}
if contract_order_ok; then pass; else
    fail "Codex skill records ledger evidence before marker clearing"
fi
# shellcheck disable=SC2016  # awk field refs ($0) below; do not expand
ledger_command_has_head() {
    awk -v kind="$1" '
        $0 ~ "bash [^[:space:]]*ledger-append\\.sh\"?[[:space:]]+" kind {
            if (command) invalid = 1
            command = 1
            bound = 0
            seen = 1
        }
        command {
            if (index($0, "--head <head>")) bound = 1
            if ($0 !~ /\\[[:space:]]*$/) {
                if (!bound) invalid = 1
                command = 0
            }
        }
        END { exit !(seen && !command && !invalid) }
    ' "$CODEX_SKILL"
}
if ledger_command_has_head amend && ledger_command_has_head avail; then
    pass
else
    fail "Codex skill binds each ledger evidence command to the full HEAD SHA"
fi

make_repo || exit 1
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "no marker → exit 0"
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "pre-PR clean → exit 0"
if marker_exists "$tmp"; then fail "pre-PR clean: marker should be GONE"; else pass; fi
if grepq "$LAST_CLEAR_OUT" 'stale-marker-superseded-by-ledger-at-tip'; then
    fail "fresh marker clear must use the ordinary audit path"
else
    pass
fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:7}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "short-sha ledger head matches full tip → exit 0"
rm -rf "$tmp"

stub_git_log_lsremote_argv() {
    local tmp="$1" real
    real=$(command -v git)
    cat > "$tmp/bin/git" <<STUB
#!/usr/bin/env bash
if [ "\$1" = "ls-remote" ]; then
    printf '%s\n' "\$*" >> "$tmp/.lsremote-argv"
fi
exec "$real" "\$@"
STUB
    chmod +x "$tmp/bin/git"
}

make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
stub_git_log_lsremote_argv "$tmp"
run_clear "$tmp" 0 "fixture: ordinary clear still succeeds with the argv-logging git shim"
lsremote_argv="$(cat "$tmp/.lsremote-argv" 2>/dev/null || true)"
if [ -n "$lsremote_argv" ] && grepq "$lsremote_argv" -F -- '--heads -- '; then
    pass "ls-remote invoked with -- before the positionals"
else
    fail "ls-remote missing the -- separator before positionals: ${lsremote_argv:-<no argv log>}"
fi
rm -rf "$tmp"

stub_git_lsremote_sleep() {
    local tmp="$1" secs="$2" real
    real=$(command -v git)
    cat > "$tmp/bin/git" <<STUB
#!/usr/bin/env bash
if [ "\$1" = "ls-remote" ]; then
    sleep $secs
    exit 1
fi
exec "$real" "\$@"
STUB
    chmod +x "$tmp/bin/git"
}

stub_timeout_capture() {
    local tmp="$1"
    cat > "$tmp/bin/timeout" <<STUB
#!/usr/bin/env bash
if [ "\$1" = "--version" ]; then
    echo "timeout (stub) 1.0"
    exit 0
fi
shift 2
secs="\$1"
echo "\$secs" > "$tmp/timeout_secs.log"
exit 124
STUB
    chmod +x "$tmp/bin/timeout"
}

if [ -z "$_TIMEOUT_BIN" ]; then
    echo "  SKIP: ls-remote timeout case -- no GNU timeout/gtimeout on PATH"
else
    make_repo || exit 1
    write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
    stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
    stub_git_lsremote_sleep "$tmp" 5
    export CR_CLEAR_LSREMOTE_TIMEOUT_SECONDS=1
    run_clear "$tmp" 16 "ls-remote past its timeout bound -> exit 16 (fail closed)"
    unset CR_CLEAR_LSREMOTE_TIMEOUT_SECONDS
    case "$LAST_CLEAR_OUT" in
        *"reason=remote-head-timeout"*|*"timed out"*)
            pass "ls-remote timeout: refusal names the DISTINCT timeout reason, not just the exit code" ;;
        *)
            fail "ls-remote timeout: refusal must name a distinct timeout reason, not the generic unreadable one" "out: $LAST_CLEAR_OUT" ;;
    esac
    rm -rf "$tmp"
fi

if [ -z "$_TIMEOUT_BIN" ]; then
    echo "  SKIP: ls-remote timeout=0 case -- no GNU timeout/gtimeout on PATH"
else
    make_repo || exit 1
    write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
    stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
    stub_timeout_capture "$tmp"
    export CR_CLEAR_LSREMOTE_TIMEOUT_SECONDS=0
    run_clear "$tmp" 16 "CR_CLEAR_LSREMOTE_TIMEOUT_SECONDS=0 -> the 20s default bound still applies, not unbounded"
    unset CR_CLEAR_LSREMOTE_TIMEOUT_SECONDS
    captured_secs=$(cat "$tmp/timeout_secs.log" 2>/dev/null || true)
    case "$LAST_CLEAR_OUT" in
        *"reason=remote-head-timeout"*|*"timed out"*)
            if [ "$captured_secs" = "20" ]; then
                pass "ls-remote timeout=0: falls back to the 20s default (captured duration=$captured_secs), still reports the DISTINCT timeout reason"
            else
                fail "ls-remote timeout=0: expected the timeout binary to be invoked with duration=20, got '$captured_secs'" "out: $LAST_CLEAR_OUT"
            fi ;;
        *)
            fail "ls-remote timeout=0: expected the default-bound timeout reason" "out: $LAST_CLEAR_OUT" ;;
    esac
    rm -rf "$tmp"
fi

make_repo || exit 1
_short=$(git -C "$tmp" rev-parse --short "$sha")
write_marker "$tmp" "$sha"
append_ledger "$tmp" "panel raw finding at full head" finding \
    --branch feat/x --head "$sha" --model codex --id codex-1 \
    --severity imp --file scripts/example.sh --line 7 --verdict ""
append_ledger "$tmp" "adjudicated verdict append at short head" finding \
    --branch feat/x --head "$_short" --model codex --id codex-1 \
    --severity imp --file scripts/example.sh --line 7 --verdict disproved --reason-code wrong
append_ledger "$tmp" "responder at short head normalizes" avail \
    --branch feat/x --head "$_short" --model codex --status ok
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "full panel row plus short disproved verdict clears → exit 0"
if marker_exists "$tmp"; then fail "full+short verdict normalization: marker should be GONE"; else pass; fi
rm -rf "$tmp"

make_repo || exit 1
_tip7="${sha:0:7}"
_other=$(git -C "$tmp" rev-parse --verify "refs/heads/feat/x^")
cp "$tmp/.git/objects/${_other:0:2}/${_other:2}" \
   "$tmp/.git/objects/${sha:0:2}/${sha:2:5}aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
_amb_err=$(LC_ALL=C git -C "$tmp" rev-parse --verify "${_tip7}^{commit}" 2>&1 >/dev/null)
_amb_rc=$?
if [ "$_amb_rc" -eq 0 ]; then
    fail "2d setup: '${_tip7}' still resolves — the ambiguity was not created"
elif ! grepq "$_amb_err" 'is ambiguous'; then
    fail "2d setup: '${_tip7}' failed to resolve but NOT from ambiguity — the collision shape was not reproduced (git said: ${_amb_err})"
else
    write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "$_tip7")"
    stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
    run_clear "$tmp" 14 "ambiguous ledger abbreviation does not certify the tip → exit 14"
    if marker_exists "$tmp"; then pass; else fail "ambiguous ledger head: marker must REMAIN"; fi
fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" '{"kind":"avail","head":"x","model":"codex","status":"ok"}'
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "garbage 1-char ledger head does not match → exit 14"
if marker_exists "$tmp"; then pass; else fail "garbage head: marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
_other=$(git -C "$tmp" rev-parse --verify "refs/heads/feat/x^")
_other8="${_other:0:8}"
if [ "${sha:0:8}" = "$_other8" ]; then
    fail "2e setup: '$_other8' collides with the tip prefix — non-prefix shape not reproduced"
elif ! git -C "$tmp" rev-parse --verify --quiet "${_other8}^{commit}" >/dev/null 2>&1; then
    fail "2e setup: '$_other8' does not resolve — the resolvable-other-commit shape was not reproduced"
else
    write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "$_other8")"
    stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
    run_clear "$tmp" 14 "short ledger head at a DIFFERENT commit does not certify the tip → exit 14"
    if marker_exists "$tmp"; then pass; else fail "short head at other commit: marker must REMAIN"; fi
fi
rm -rf "$tmp"

_audit_reason() {
    printf '%s\n' "$1" \
        | sed -n 's/.*clear-cr-marker REFUSED reason=\([^ ]*\).*/\1/p' \
        | sed -n '1p'
}

make_repo || exit 1
_other=$(git -C "$tmp" rev-parse --verify "refs/heads/feat/x^")
_other8="${_other:0:8}"
if [ "${sha:0:8}" = "$_other8" ]; then
    fail "2f setup: '$_other8' collides with the tip prefix — non-prefix shape not reproduced"
elif ! git -C "$tmp" rev-parse --verify --quiet "${_other8}^{commit}" >/dev/null 2>&1; then
    fail "2f setup: '$_other8' does not resolve — the resolvable-other-commit shape was not reproduced"
else
    write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "$_other8")"
    stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
    _resolve_needle="rev-parse --verify --quiet '${_other8}^{commit}'"

    rm -f "$tmp/.git-trace.log"
    _rc=0
    _errfile="$tmp/.2f-unmutated.err"
    _out=$(cd "$tmp" && GIT_TRACE="$tmp/.git-trace.log" bash "$tmp/scripts/cr/clear-review-marker.sh" 2>"$_errfile") || _rc=$?
    _err=$(cat "$_errfile" 2>/dev/null)
    if [ "$_rc" -eq 14 ]; then pass; else fail "2f unmutated: expected refusal rc=14, got $_rc ($_out — stderr: $_err)"; fi
    if marker_exists "$tmp"; then pass; else fail "2f unmutated: marker must REMAIN (stderr: $_err)"; fi
    _trace_unmutated=""
    [ -s "$tmp/.git-trace.log" ] && _trace_unmutated=$(cat "$tmp/.git-trace.log")
    if [ -z "$_trace_unmutated" ]; then
        _resolve_unmutated="no-trace"
        fail "2f unmutated: GIT_TRACE wrote no trace to $tmp/.git-trace.log — the 'the pre-filter skipped the resolve() spawn' conclusion would rest on an ABSENT trace, which proves nothing either way"
    elif grepq "$_trace_unmutated" -F -- "$_resolve_needle"; then
        _resolve_unmutated="yes"
        fail "2f unmutated: the prefix pre-filter did not skip the resolve() spawn for the non-prefix head — it is not actually filtering"
    else
        _resolve_unmutated="no"
        pass
    fi
    _reason_unmutated=$(_audit_reason "$_out")

    _prefilter_line='      if (!e.FULL_SHA.startsWith(h)) return false;'
    awk -v line="$_prefilter_line" '$0 != line' "$tmp/scripts/cr/clear-review-marker.sh" > "$tmp/scripts/cr/clear-cr-marker.mutant.sh"
    _pre_count=$(grep -Fc -- "$_prefilter_line" "$tmp/scripts/cr/clear-review-marker.sh")
    _post_count=$(grep -Fc -- "$_prefilter_line" "$tmp/scripts/cr/clear-cr-marker.mutant.sh")
    _diff_lines=$(diff "$tmp/scripts/cr/clear-review-marker.sh" "$tmp/scripts/cr/clear-cr-marker.mutant.sh" | grep -c '^[<>]')
    if [ -z "$_reason_unmutated" ]; then
        fail "2f setup: the unmutated arm audited no REFUSED reason (stdout: $_out) — an empty reason would silently weaken BOTH predicted values of the RED control below"
    elif [ "$_pre_count" -ge 1 ] && [ "$_post_count" -eq 0 ] && [ "$_diff_lines" -eq 1 ]; then
        rm -f "$tmp/.git-trace.log"
        # shellcheck disable=SC2034  # read by the sourced red-control.sh
        RED_CONTROL_TMPDIR="$tmp"
        red_control_run --cwd "$tmp" --env GIT_TRACE="$tmp/.git-trace.log" \
            -- bash "$tmp/scripts/cr/clear-cr-marker.mutant.sh"
        _trace_mutant=""
        [ -s "$tmp/.git-trace.log" ] && _trace_mutant=$(cat "$tmp/.git-trace.log")
        if [ -z "$_trace_mutant" ]; then
            _resolve_mutant="no-trace"
        elif grepq "$_trace_mutant" -F -- "$_resolve_needle"; then
            _resolve_mutant="yes"
        else
            _resolve_mutant="no"
        fi
        _marker_mutant=absent
        marker_exists "$tmp" && _marker_mutant=present
        if red_control_assert --label "2f" --expect-rc 14 \
            --observed     "reason=$(_audit_reason "$RED_CONTROL_OUT") marker=$_marker_mutant resolve_spawned=$_resolve_mutant" \
            --expect-wrong "reason=$_reason_unmutated marker=present resolve_spawned=yes" \
            --correct      "reason=$_reason_unmutated marker=present resolve_spawned=$_resolve_unmutated" \
            --note "removing the prefix pre-filter forces the resolve() git spawn the filter used to skip, while the verdict is unchanged (same audited refusal reason, marker still present, same rc=14) — GitHub #2010"
        then
            pass
        else
            fail "2f mutant: RED control did not hold (see the RED-control diagnostic above)"
        fi
    else
        fail "2f setup: mutation of the prefix pre-filter line was not reproduced cleanly (pre=$_pre_count post=$_post_count diff_lines=$_diff_lines)"
    fi
    rm -f "$tmp/scripts/cr/clear-cr-marker.mutant.sh" "$tmp/.git-trace.log"
fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
(cd "$tmp" && echo x >> f.txt && git commit -qam "later reviewed work") >/dev/null 2>&1
_tip=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
write_ledger "$tmp" "$(avail_ok "${_tip:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 16 "remote at A + local reviewed B → exit 16"
if marker_exists "$tmp"; then pass; else fail "remote/local mismatch: marker must REMAIN"; fi
if grepq "$LAST_CLEAR_OUT" 'REFUSED reason=remote-head-mismatch'; then
    pass
else
    fail "remote/local mismatch refusal must identify the remote head binding"
fi
rm -rf "$tmp"

make_repo || exit 1
mkdir -p "$tmp/.git/cr-pending/feat"
printf '2026-07-16T10:00:00+02:00 | %s | full\n' "$sha" > "$tmp/.git/cr-pending/feat/x"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 16 "3-field marker without remote binding → exit 16"
if marker_exists "$tmp"; then pass; else fail "unbound-remote marker must REMAIN"; fi
if grepq "$LAST_CLEAR_OUT" 'REFUSED reason=unbound-marker-remote'; then
    pass
else
    fail "3-field marker refusal must carry reason=unbound-marker-remote, not a generic failure"
fi
if grepq "$LAST_CLEAR_OUT" 'KNOWN TRAP:'; then
    pass
else
    fail "unbound-marker-remote remedy must name the up-to-date trap + empty-commit recovery"
fi
if grepq "$LAST_CLEAR_OUT" 'a clean merge of main keeps the review' && grepq "$LAST_CLEAR_OUT" "its own review round and a judge's GO"; then
    pass
else
    fail "13392 unbound-marker-remote remedy must say what a new head costs"
fi
rm -rf "$tmp"

make_repo || exit 1
mkdir -p "$tmp/.git/cr-pending/feat"
printf '2026-07-16T10:00:00+02:00 | %s | full | origin | refs/heads/feat/x\n' "$sha" > "$tmp/.git/cr-pending/feat/x"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 16 "5-field marker without endpoint+base → exit 16"
if marker_exists "$tmp"; then pass; else fail "unbound-endpoint marker must REMAIN"; fi
if grepq "$LAST_CLEAR_OUT" 'REFUSED reason=unbound-marker-endpoint'; then
    pass
else
    fail "5-field marker refusal must carry reason=unbound-marker-endpoint, not a generic failure"
fi
if grepq "$LAST_CLEAR_OUT" 'KNOWN TRAP:'; then
    pass
else
    fail "unbound-marker-endpoint remedy must name the up-to-date trap + empty-commit recovery"
fi
if grepq "$LAST_CLEAR_OUT" 'a clean merge of main keeps the review' && grepq "$LAST_CLEAR_OUT" "its own review round and a judge's GO"; then
    pass
else
    fail "13392 unbound-marker-endpoint remedy must say what a new head costs"
fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
git -C "$tmp" remote set-url origin "$tmp/nonexistent.git"
run_clear "$tmp" 0 "mutated alias + intact endpoint → exit 0 (endpoint consulted, not alias)"
if marker_exists "$tmp"; then fail "endpoint-verified clear: marker should be GONE despite dead alias"; else pass; fi
rm -rf "$tmp"

make_repo || exit 1
_old=$(git -C "$tmp" rev-parse --verify "refs/heads/feat/x^")
(cd "$tmp" && git init -q --bare .git/test-pushdest.git && git push -q .git/test-pushdest.git "$_old:refs/heads/feat/x") >/dev/null 2>&1
write_marker "$tmp" "$sha" full .git/test-pushdest.git
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 16 "endpoint head differs though alias head matches → exit 16"
if marker_exists "$tmp"; then pass; else fail "endpoint-mismatch marker must REMAIN"; fi
if grepq "$LAST_CLEAR_OUT" 'reason=remote-head-mismatch' &&
   grepq "$LAST_CLEAR_OUT" 'test-pushdest'; then
    pass
else
    fail "endpoint-mismatch refusal must name the ENDPOINT it checked (not the alias)"
fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
(cd "$tmp" && echo x >> f.txt && git commit -qam "later reviewed work" && git push -q origin feat/x) >/dev/null 2>&1
_tip=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
write_ledger "$tmp" "$(avail_ok "${_tip:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "stale marker + pushed clean ledger tip → exit 0"
if marker_exists "$tmp"; then fail "stale marker + pushed clean tip: marker should be GONE"; else pass; fi
if grepq "$LAST_CLEAR_OUT" 'WARNING: marker certifies' &&
   grepq "$LAST_CLEAR_OUT" 'CLEARED reason=stale-marker-superseded-by-ledger-at-tip'; then
    pass
else
    fail "stale-marker clearance must warn and audit the ledger-backed fallback" "$LAST_CLEAR_OUT"
fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha" docs-audit
(cd "$tmp" && printf 'code\n' > code.sh && git add code.sh && git commit -qm "later code work" && git push -q origin feat/x) >/dev/null 2>&1
_tip=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
write_ledger "$tmp" "$(avail_ok "${_tip:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "stale docs-audit marker + code at tip cannot clear through docs lane → exit 14"
if marker_exists "$tmp"; then pass; else fail "stale docs lane: marker must REMAIN"; fi
if grepq "$LAST_CLEAR_OUT" 'REFUSED reason=stale-docs-lane-untrusted'; then
    pass
else
    fail "stale docs lane refusal must identify the untrusted lane"
fi
run_clear "$tmp" 14 "repeating clear without a remint still refuses stale docs lane → exit 14"
if marker_exists "$tmp"; then pass; else fail "repeated stale docs clear: marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
(cd "$tmp" && echo x >> f.txt && git commit -qam "later unreviewed work" && git push -q origin feat/x) >/dev/null 2>&1
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "stale marker + no responders at tip → exit 14"
if marker_exists "$tmp"; then pass; else fail "stale marker without tip evidence: marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
(cd "$tmp" && echo x >> f.txt && git commit -qam "later blocked work" && git push -q origin feat/x) >/dev/null 2>&1
_tip=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
write_ledger "$tmp" "$(avail_ok "${_tip:0:8}")" "$(finding "${_tip:0:8}" imp agreed)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "stale marker + blocking finding at tip → exit 15"
if marker_exists "$tmp"; then pass; else fail "stale marker with tip blocker: marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_bad "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "only 'unavailable' critics → exit 14 (missing != clean)"
if marker_exists "$tmp"; then pass; else fail "no responders: marker must REMAIN"; fi
rm -rf "$tmp"

_score_row() { printf '{"kind":"score","head":"%s","model":"codex","critical":0,"important":0,"suggestions":0,"raw_path":"/x/y.raw"}' "$1"; }
make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(_score_row "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "a score row alone is not a responder → exit 14"
if marker_exists "$tmp"; then pass; else fail "score row alone: marker must REMAIN"; fi
rm -rf "$tmp"
make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(_score_row "${sha:0:8}")" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "score row + real responder clears exactly as before → exit 0"
rm -rf "$tmp"

_pf_score() { printf '{"kind":"score","ts":"%s","branch":"feat/x","head":"%s","model":"codex","critical":0,"important":0,"suggestions":0,"raw_path":"/x/y.raw"}' "$1" "$2"; }
_pf_row()   { printf '{"kind":"preflight","ts":"%s","branch":"feat/x","head":"%s","hits":[],"hit_n":0,"fixed":0,"waived":0,"checked":0}' "$1" "$2"; }
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(_pf_score 2026-11-01T10:00:00Z "$sha")" "$(_pf_score 2026-11-01T10:05:00Z deadbeef0)" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "score rows and no preflight row on a full lane → exit 14"
if marker_exists "$tmp"; then pass; else fail "no preflight row: marker must REMAIN"; fi
if grepq "$LAST_CLEAR_OUT" -F 'step 2.8' && grepq "$LAST_CLEAR_OUT" -F 'ledger-append.sh preflight --head'; then pass; else fail "refusal must name step 2.8 and the exact preflight command: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(_pf_row 2026-11-01T09:00:00Z "$sha")" "$(_pf_score 2026-11-01T10:00:00Z "$sha")" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "preflight row before the first score row → exit 0"
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(_pf_score 2026-11-01T10:00:00Z "$sha")" "$(_pf_row 2026-11-01T11:00:00Z "$sha")" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "preflight row only after the first score row → exit 14"
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(_pf_row 2026-11-01T09:00:00Z "$sha" | sed 's|feat/x|feat/other|')" "$(_pf_score 2026-11-01T10:00:00Z "$sha")" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "another branch's preflight row does not count → exit 14"
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(_pf_score 2026-10-01T10:00:00Z "$sha")" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "first score row predates the gate → exit 0"
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
_pf_main=$(git -C "$tmp" rev-parse --verify refs/heads/main)
_pf_side=$(git -C "$tmp" commit-tree "$_pf_main^{tree}" -p "$_pf_main" -m side)
write_ledger "$tmp" "$(_pf_score 2026-11-01T03:39:00Z acme-8519-spec)" "$(_pf_score 2026-11-01T04:21:00Z "${_pf_main:0:8}")" \
    "$(_pf_score 2026-11-01T05:00:00Z "${_pf_side:0:8}")" "$(_pf_row 2026-11-01T07:17:54Z "$sha")" \
    "$(_pf_score 2026-11-01T07:19:00Z "$sha")" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "4e-a score rows off the branch before the preflight do not count → exit 0"
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(_pf_score 2026-10-01T10:00:00Z acme-8519-spec)" "$(_pf_score 2026-11-01T10:00:00Z "$sha")" \
    "$(_pf_row 2026-11-01T11:00:00Z "$sha")" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "4e-b a branch commit scored before the preflight → exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=missing-preflight'; then pass; else
    fail "4e-b must refuse with reason=missing-preflight: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
_pf_base=$(git -C "$tmp" rev-parse --verify refs/heads/main)
write_ledger "$tmp" "$(_pf_score 2026-11-01T03:39:00Z "$_pf_base")" "$(_pf_row 2026-11-01T07:17:54Z "$sha")" \
    "$(_pf_score 2026-11-01T07:19:00Z "$sha")" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "4e-e a design panel score at the base commit before the preflight does not count → exit 0"
rm -rf "$tmp"

_pf_docs_then_code() {
    { git -C "$tmp" reset -q --soft main && mkdir -p "$tmp/docs" && echo d > "$tmp/docs/a.md" \
        && git -C "$tmp" add docs/a.md && git -C "$tmp" commit -qm docs -- docs/a.md && _pf_docs=$(git -C "$tmp" rev-parse --verify HEAD) \
        && git -C "$tmp" commit -qam code && sha=$(git -C "$tmp" rev-parse --verify HEAD) \
        && git -C "$tmp" push -q -f origin feat/x; } >/dev/null 2>&1
}
make_repo || exit 1
if _pf_docs_then_code; then
    write_marker "$tmp" "$sha"
    write_ledger "$tmp" "$(_pf_score 2026-11-10T03:38:35Z "${_pf_docs:0:8}")" "$(_pf_row 2026-11-10T03:48:01Z "$sha")" \
        "$(_pf_score 2026-11-10T03:48:13Z "$sha")" "$(avail_ok "${sha:0:8}")"
    stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
    run_clear "$tmp" 0 "4e-f a docs-audit round then a full-lane round with its own preflight → exit 0"
else fail "4e-f fixture: docs then code history"; fi
rm -rf "$tmp"

make_repo || exit 1
if _pf_docs_then_code; then
    write_marker "$tmp" "$sha"
    write_ledger "$tmp" "$(_pf_score 2026-11-10T03:38:35Z "${_pf_docs:0:8}")" "$(_pf_score 2026-11-10T03:48:13Z "$sha")" "$(avail_ok "${sha:0:8}")"
    stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
    run_clear "$tmp" 14 "4e-g a docs-audit round then a full-lane round with no preflight → exit 14"
    if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=missing-preflight'; then pass; else
        fail "4e-g must refuse with reason=missing-preflight: $LAST_CLEAR_OUT"; fi
else fail "4e-g fixture: docs then code history"; fi
rm -rf "$tmp"

make_repo || exit 1
if _pf_docs_then_code && { git -C "$tmp" checkout -q main && echo m > "$tmp/m.sh" && git -C "$tmp" add m.sh \
    && git -C "$tmp" commit -qm base-moved && git -C "$tmp" checkout -q feat/x && git -C "$tmp" merge -q --no-edit main \
    && sha=$(git -C "$tmp" rev-parse --verify HEAD) && git -C "$tmp" push -q origin main feat/x; } >/dev/null 2>&1; then
    write_marker "$tmp" "$sha"
    write_ledger "$tmp" "$(_pf_score 2026-11-10T03:38:35Z "${_pf_docs:0:8}")" "$(_pf_row 2026-11-10T03:48:01Z "$sha")" \
        "$(_pf_score 2026-11-10T03:48:13Z "$sha")" "$(avail_ok "${sha:0:8}")"
    stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
    run_clear "$tmp" 0 "4e-h a docs round, then the base merged into the branch, then a full-lane round → exit 0"
else fail "4e-h fixture: docs then code history with a merged-forward base"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha" full .git/test-origin.git deadbeefdeadbeefdeadbeefdeadbeefdeadbeef
write_ledger "$tmp" "$(_pf_row 2026-11-01T09:00:00Z "$sha")" "$(_pf_score 2026-11-01T10:00:00Z "$sha")" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "4e-c an unreadable merge-base fails closed → exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=preflight-unreadable'; then pass; else
    fail "4e-c must refuse with reason=preflight-unreadable: $LAST_CLEAR_OUT"; fi
if marker_exists "$tmp"; then pass; else fail "4e-c: marker must REMAIN"; fi
rm -rf "$tmp"

for _pf_bad in deadbeef0 ""; do
    make_repo || exit 1
    write_marker "$tmp" "$sha"
    write_ledger "$tmp" "$(_pf_row 2026-11-01T09:00:00Z "$sha")" "$(_pf_score 2026-11-01T09:30:00Z "$_pf_bad")" \
        "$(_pf_score 2026-11-01T10:00:00Z "$sha")" "$(avail_ok "${sha:0:8}")"
    stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
    run_clear "$tmp" 14 "4e-d an unreadable score head [$_pf_bad] fails closed → exit 14"
    if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=preflight-unreadable'; then pass; else
        fail "4e-d [$_pf_bad] must refuse with reason=preflight-unreadable: $LAST_CLEAR_OUT"; fi
    rm -rf "$tmp"
done

make_repo || exit 1
write_marker "$tmp" "$sha" docs-audit
write_ledger "$tmp" "$(_pf_score 2026-11-01T10:00:00Z "$sha")" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "docs-audit lane with score rows and no preflight → exit 0"
rm -rf "$tmp"

_bl_row() { printf '{"kind":"blast","ts":"2026-11-01T10:30:00Z","branch":"%s","head":"%s","status":"%s"%s}' "$1" "$2" "$3" "${4:+,\"reason\":\"$4\"}"; }
guard_tip() {
    mkdir -p "$1/$(dirname "$2")" && echo 'exit 0' > "$1/$2" \
        && git -C "$1" add -- "$2" && git -C "$1" commit -q -m guard -- "$2" \
        && git -C "$1" push -q origin feat/x >/dev/null 2>&1 \
        && sha=$(git -C "$1" rev-parse --verify HEAD)
}
_bl_ts=2026-11-01T10:00:00+00:00
blast_case() {
    local path="$1" lane="$2" score_ts="$3"; shift 3
    make_repo || exit 1
    guard_tip "$tmp" "$path" || { fail "guard_tip $path"; return 1; }
    write_marker "$tmp" "$sha" "$lane" "" "" "$_bl_ts"
    write_ledger "$tmp" "$(_pf_row 2026-09-01T09:00:00Z "$sha")" "$(_pf_score "$score_ts" "$sha")" "$(avail_ok "${sha:0:8}")" "$@"
    stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
}
blast_case scripts/hooks/guard-x.sh full 2026-11-01T10:00:00Z
run_clear "$tmp" 14 "guard diff, full lane, no blast row → exit 14"
if marker_exists "$tmp"; then pass; else fail "no blast row: marker must REMAIN"; fi
if grepq "$LAST_CLEAR_OUT" -F 'ledger-append.sh blast --head' && grepq "$LAST_CLEAR_OUT" -F 'reason=missing-blast-radius'; then pass; else fail "refusal must name the exact blast row command and reason=missing-blast-radius: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

blast_case scripts/ci/check-x.sh full 2026-11-01T10:00:00Z
run_clear "$tmp" 14 "gate-script diff (scripts/ci/check-*), no blast row → exit 14"
rm -rf "$tmp"

blast_case scripts/hooks/guard-x.sh full 2026-11-01T10:00:00Z "$(_bl_row feat/x deadbeef0 ran)"
run_clear "$tmp" 0 "guard diff with a blast row at an earlier head → exit 0"
rm -rf "$tmp"

blast_case scripts/hooks/guard-x.sh full 2026-11-01T10:00:00Z "$(_bl_row feat/x deadbeef0 off 'rename only')"
run_clear "$tmp" 0 "guard diff with an off row and a reason → exit 0"
if grepq "$(cat "$tmp/.git/clear-cr-marker.log" 2>/dev/null)" -F 'blast=off reason=rename only'; then pass; else fail "an off-row clear must audit blast=off and its reason"; fi
rm -rf "$tmp"

blast_case scripts/hooks/guard-x.sh full 2026-11-01T10:00:00Z "$(_bl_row feat/x deadbeef0 off)"
run_clear "$tmp" 14 "an off row with no reason does not count → exit 14"
rm -rf "$tmp"

blast_case scripts/hooks/guard-x.sh full 2026-11-01T10:00:00Z "$(_bl_row feat/other deadbeef0 ran)"
run_clear "$tmp" 14 "only another branch's blast row → exit 14"
rm -rf "$tmp"

blast_case scripts/hooks/test-x.sh full 2026-11-01T10:00:00Z
run_clear "$tmp" 0 "diff changes only a hook test file → exit 0"
rm -rf "$tmp"

blast_case scripts/hooks/fixtures/guard-x.sh full 2026-11-01T10:00:00Z
run_clear "$tmp" 0 "diff changes only a hook fixture file → exit 0"
rm -rf "$tmp"

blast_case scripts/hooks/guard-x.sh full 2026-11-01T10:00:00Z "$(_bl_row feat/x deadbeef0 ran)"
rm -f "$tmp/scripts/cr/blast-scope.cjs"
run_clear "$tmp" 14 "blast-scope.cjs missing → exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'reason=blast-radius-unreadable'; then pass; else fail "a missing blast-scope.cjs must refuse as unreadable: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

_bs_cli() { printf '%b' "$1" | node "$(dirname "$CLEAR")/blast-scope.cjs"; }
if [ "$(_bs_cli 'docs/a.md\0scripts/hooks/guard-x.sh\0')" = touched ]; then pass; else fail "blast-scope CLI: a guard path must print touched"; fi
if [ "$(_bs_cli 'scripts/hooks/test-x.sh\0scripts/hooks/fixtures/a.sh\0docs/a.md')" = untouched ]; then pass; else fail "blast-scope CLI: test-* and fixture paths must print untouched"; fi
node "$(dirname "$CLEAR")/blast-scope.cjs" < "$(dirname "$CLEAR")" >/dev/null 2>&1; _bs_rc=$?
if [ "$_bs_rc" -eq 2 ]; then pass; else fail "blast-scope CLI: an unreadable stdin must exit 2 (got $_bs_rc)"; fi

make_repo || exit 1
guard_tip "$tmp" scripts/hooks/guard-x.sh || fail "guard_tip scripts/hooks/guard-x.sh"
_bl_base="$sha"
if ! { mkdir -p "$tmp/docs" && git -C "$tmp" mv scripts/hooks/guard-x.sh docs/guard-x.sh \
    && git -C "$tmp" commit -q -m move -- scripts/hooks/guard-x.sh docs/guard-x.sh && git -C "$tmp" push -q origin feat/x >/dev/null 2>&1; }; then
    fail "rename fixture"
fi
sha=$(git -C "$tmp" rev-parse --verify HEAD)
write_marker "$tmp" "$sha" full "" "$_bl_base" "$_bl_ts"
write_ledger "$tmp" "$(_pf_row 2026-09-01T09:00:00Z "$sha")" "$(_pf_score 2026-11-01T10:00:00Z "$sha")" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "guard file renamed out of scope, no blast row → exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'reason=missing-blast-radius'; then pass; else fail "a rename out of scope must refuse for the blast row: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

blast_case scripts/hooks/guard-x.sh docs-audit 2026-11-01T10:00:00Z
run_clear "$tmp" 0 "docs-audit lane owes no blast row → exit 0"
rm -rf "$tmp"

blast_case scripts/hooks/guard-x.sh full 2026-10-01T10:00:00Z
run_clear "$tmp" 0 "first score row predates the blast gate → exit 0"
rm -rf "$tmp"

blast_case scripts/hooks/guard-x.sh full 2026-11-01T10:00:00Z
write_marker "$tmp" "$sha" full "" "" 2026-10-01T10:00:00+00:00
run_clear "$tmp" 0 "marker minted before the blast gate → exit 0"
rm -rf "$tmp"

make_repo || exit 1
guard_tip "$tmp" scripts/hooks/guard-x.sh || fail "guard_tip scripts/hooks/guard-x.sh"
write_marker "$tmp" "$sha" full "" "" "$_bl_ts"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "guard diff on a branch with no score row (Claude floor only) → exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'reason=missing-blast-radius'; then pass; else fail "a floor-only guard diff must refuse for the blast row: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

blast_case scripts/hooks/guard-x.sh full 2026-11-01T10:00:00Z
write_marker "$tmp" "$sha" full "" "--output=$tmp/owned" "$_bl_ts"
run_clear "$tmp" 14 "marker base shaped like a git option → exit 14"
if [ -z "$(find "$tmp" -maxdepth 1 -name 'owned*' -print -quit)" ]; then pass; else fail "a marker base must never be read as a git diff option"; fi
rm -rf "$tmp"

blast_case scripts/hooks/guard-x.sh full 2026-11-01T10:00:00Z "$(_bl_row feat/x deadbeef0 off 'rename only via=forged')"
run_clear "$tmp" 0 "off row whose reason carries a key=value → exit 0"
if grepq "$(cat "$tmp/.git/clear-cr-marker.log" 2>/dev/null)" -F 'via=forged'; then fail "an off reason must not add a field to the CLEARED audit line"; else pass; fi
rm -rf "$tmp"

_cm_ts=2026-12-01T10:00:00+00:00
_CM_CODE='# keep the lock order stable\necho hi\n'
_CM_GONE=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
_cm_row() { printf '{"kind":"comments","ts":"2026-12-01T10:30:00Z","branch":"%s","head":"%s","status":"%s"%s%s}' "$1" "$2" "$3" "${4:+,\"count\":$4}" "${5:+,\"reason\":\"$5\"}"; }
cm_commit() {
    mkdir -p "$1/$(dirname "$2")" && printf '%b' "$3" > "$1/$2" \
        && git -C "$1" add -- "$2" && git -C "$1" commit -q -m "add $2" -- "$2" \
        && git -C "$1" push -q origin feat/x >/dev/null 2>&1 \
        && sha=$(git -C "$1" rev-parse --verify HEAD)
}
cm_start() {
    make_repo || exit 1
    cm_commit "$tmp" src/a.sh "$_CM_CODE" || fail "cm_commit src/a.sh"
    _cm_c1="$sha"
}
cm_finish() {
    local ts="$1"; shift
    write_marker "$tmp" "$sha" full "" "" "$ts"
    write_ledger "$tmp" "$(_pf_row 2026-09-01T09:00:00Z "$sha")" "$(_pf_score 2026-11-01T10:00:00Z "$sha")" "$(avail_ok "${sha:0:8}")" "$@"
    stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
}
CM_ANCHOR_SELF=1

cm_noaudit() {
    local log; log=$(cat "$tmp/.git/clear-cr-marker.log" 2>/dev/null)
    if grepq "$log" -F 'comments=retired' && ! grepq "$log" -E 'comments=(ok|off)'; then pass; else fail "$1: the audit line must carry comments=retired and no row basis"; fi
}

cm_start; cm_finish "$_cm_ts"
run_clear "$tmp" 0 "diff adds a code comment, no comments row → exit 0 (the comment-review gate is retired)"
cm_noaudit "no comments row"
rm -rf "$tmp"

cm_start; cm_finish "$_cm_ts" "$(_cm_row feat/x "$sha" ok 2)"
run_clear "$tmp" 0 "a legacy comments row at the clearing head still parses → exit 0"
cm_noaudit "legacy ok row"
rm -rf "$tmp"

cm_start; cm_commit "$tmp" src/b.sh '# a second reason\necho 2\n' || fail "cm_commit src/b.sh"
cm_finish "$_cm_ts" "$(_cm_row feat/x "$_cm_c1" ok 1)"
run_clear "$tmp" 0 "a later commit adds a comment, row at an earlier head → exit 0"
rm -rf "$tmp"

cm_start; cm_finish "$_cm_ts" "$(_cm_row feat/x "$sha" off '' codex-lane)"
run_clear "$tmp" 0 "legacy off row with reason codex-lane → exit 0"
cm_noaudit "legacy off row"
rm -rf "$tmp"

make_repo || exit 1
cm_commit "$tmp" src/j.js '/**\n * Does the thing.\n */\nmodule.exports = 1;\n' || fail "cm_commit src/j.js"
cm_finish "$_cm_ts"
run_clear "$tmp" 0 "diff adds only a JSDoc block, no row → exit 0"
rm -rf "$tmp"

cm_start; rm -f "$tmp/scripts/lint/check-history-comments.sh" "$tmp/scripts/lint/ticket-refs.awk"; cm_finish "$_cm_ts"
run_clear "$tmp" 0 "the comment counter is absent, no row → exit 0 (the gate no longer reads it)"
rm -rf "$tmp"

cm_start; cm_commit "$tmp" src/b.sh '# a second reason\necho 2\n' || fail "cm_commit src/b.sh"
cm_finish "$_cm_ts" "$(_cm_row feat/x "$_CM_GONE" ok 1)"
run_clear "$tmp" 0 "an unresolvable legacy row is ignored → exit 0"
rm -rf "$tmp"

cm_run_abs() {
    local rc=0 out _e=(HIMMEL_REPO="$2")
    [ "$2" = UNSET ] && _e=(-u HIMMEL_REPO)
    out=$(cd "$1" && env -u CR_ANCHOR_HANDED_OFF "${_e[@]}" PATH="$1/bin:$PATH" bash "$1/scripts/cr/clear-review-marker.sh" 2>&1) || rc=$?
    LAST_CLEAR_OUT="$out"
    if [ "$rc" -eq "$3" ]; then pass; else fail "$4 (expected rc=$3, got $rc)"; echo "    out: $out" >&2; fi
}
cm_start; cm_finish "$_cm_ts"
cm_run_abs "$tmp" UNSET 0 "absolute-path clear with HIMMEL_REPO unset, code comment, no row → exit 0"
rm -rf "$tmp"
CM_ANCHOR_SELF=

make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "empty ledger → exit 14"
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "deadbeef")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "ledger evidence for another sha → exit 14"
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
append_ledger "$tmp" "Codex clean panel appends avail-ok" avail \
    --branch feat/x --head "$sha" --model codex --status ok
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "Codex clean ledger evidence → exit 0"
if marker_exists "$tmp"; then fail "Codex clean path: marker should be GONE"; else pass; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
append_ledger "$tmp" "Codex blocker appends finding" finding \
    --branch feat/x --head "$sha" --model codex --id codex-1 \
    --severity imp --file scripts/example.sh --line 7 --verdict agreed
append_ledger "$tmp" "Codex blocker appends avail-ok" avail \
    --branch feat/x --head "$sha" --model codex --status ok
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "Codex blocking ledger finding → exit 15"
if marker_exists "$tmp"; then pass; else fail "Codex blocker path: marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
append_ledger "$tmp" "Codex unavailable panel appends row" avail \
    --branch feat/x --head "$sha" --model codex --status unavailable
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "Codex no avail-ok evidence → exit 14"
if marker_exists "$tmp"; then pass; else fail "Codex no-responder path: marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
append_ledger "$tmp" "glm times out on run 1" avail \
    --branch feat/x --head "$sha" --model glm --status unavailable
append_ledger "$tmp" "glm succeeds on run 2 at the SAME head" avail \
    --branch feat/x --head "$sha" --model glm --status ok
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "avail unavailable-then-ok at the same head clears"
if marker_exists "$tmp"; then fail "avail unavailable-then-ok fixture: marker should be GONE"; else pass; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
append_ledger "$tmp" "glm unavailable probing the diff arm" avail \
    --branch feat/x --head "$sha" --model glm --status unavailable --artifact diff
append_ledger "$tmp" "glm ok probing the spec arm at the SAME head" avail \
    --branch feat/x --head "$sha" --model glm --status ok --artifact spec
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "avail unavailable-then-ok across artifacts clears"
if marker_exists "$tmp"; then fail "avail unavailable-then-ok across artifacts fixture: marker should be GONE"; else pass; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
append_ledger "$tmp" "glm succeeds first" avail \
    --branch feat/x --head "$sha" --model glm --status ok
append_ledger "$tmp" "glm later attempt times out (must not downgrade)" avail \
    --branch feat/x --head "$sha" --model glm --status unavailable
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "a later ok->unavailable attempt does not un-clear"
if marker_exists "$tmp"; then fail "later ok->unavailable negative: marker should be GONE"; else pass; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
append_ledger "$tmp" "Claude floor appends avail-ok" avail \
    --branch feat/x --head "$sha" --model claude --status ok
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "Claude-only floor (avail claude ok, no findings) → exit 0"
if marker_exists "$tmp"; then fail "Claude floor clear path: marker should be GONE"; else pass; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_claude "${sha:0:8}")" "$(avail_bad "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "Claude floor + failed external lane (unavailable) → exit 0"
if marker_exists "$tmp"; then fail "Claude floor + failed lane: marker should be GONE"; else pass; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
append_ledger "$tmp" "Claude floor blocker appends finding" finding \
    --branch feat/x --head "$sha" --model claude --id claude-1 \
    --severity crit --file scripts/example.sh --line 7 --verdict agreed
append_ledger "$tmp" "Claude floor blocker appends avail-ok" avail \
    --branch feat/x --head "$sha" --model claude --status ok
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "Claude floor with a blocking finding → exit 15"
if marker_exists "$tmp"; then pass; else fail "Claude floor blocker: marker must REMAIN"; fi
rm -rf "$tmp"

export CR_REQUIRE_CROSS_MODEL=1

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_claude "${sha:0:8}")"
run_clear "$tmp" 14 "cross-model required + claude-only floor → exit 14"
if marker_exists "$tmp"; then pass; else fail "cross-model required, claude-only: marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_claude "${sha:0:8}")"
pin_dir=$(fixture_mktemp_dir) || exit 1
printf '{"version":1,"ledger_path":"%s","accounts":{"A":{"organization_id":"org-a","cycle_id":"cycle-a","cap_usd":"1.00"}}}\n' \
    "$pin_dir/ledger.json" > "$pin_dir/config.json"
export HIMMEL_API_CREDIT_CONFIG="$pin_dir/config.json" HIMMEL_API_CREDIT_SNAPSHOT="$pin_dir/snapshot.json"
node "$SCRIPT_DIR/../lib/api-affinity.mjs" set --kind critic --model claude-opus-5-6 --account A --ttl 3600
if [ "$(node "$SCRIPT_DIR/../lib/api-affinity.mjs" get --kind critic --model claude-opus-5-6)" = A ]; then pass; else fail "N3c: the critic pin must be live"; fi
run_clear "$tmp" 14 "N3c: a live critic pin + claude-only floor → exit 14"
if marker_exists "$tmp"; then pass; else fail "N3c: a live critic pin must not clear the marker"; fi
unset HIMMEL_API_CREDIT_CONFIG HIMMEL_API_CREDIT_SNAPSHOT
rm -rf "$tmp" "$pin_dir"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_claude "${sha:0:8}")" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "cross-model required + claude + codex ok → exit 0"
if marker_exists "$tmp"; then fail "cross-model met: marker should be GONE"; else pass; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_claude "${sha:0:8}")" \
    "$(printf '{"kind":"avail","head":"%s","model":"codex-adv","status":"ok"}' "${sha:0:8}")"
run_clear "$tmp" 14 "cross-model required + claude + ONLY a retired codex-adv row → exit 14"
if marker_exists "$tmp"; then pass; else fail "codex-adv-only row must not satisfy 3b: marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_claude "${sha:0:8}")" \
    "$(printf '{"kind":"avail","head":"%s","model":"codex-adv","status":"ok"}' "${sha:0:8}")" \
    "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "cross-model required + claude + codex-adv + panel codex ok → exit 0 (panel row still satisfies 3b)"
if marker_exists "$tmp"; then fail "panel codex row present: marker should be GONE"; else pass; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha" docs-audit
append_ledger "$tmp" "docs-audit appends claude avail-ok at full sha" avail \
    --branch feat/x --head "$sha" --model claude --status ok
append_ledger "$tmp" "docs-audit appends codex avail-ok at full sha" avail \
    --branch feat/x --head "$sha" --model codex --status ok
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "docs-audit + CR_REQUIRE_CROSS_MODEL + claude+codex ok at full sha → exit 0"
if marker_exists "$tmp"; then fail "docs-audit cross-model met: marker should be GONE"; else pass; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha" docs-audit
append_ledger "$tmp" "docs-audit appends claude-only avail-ok at full sha" avail \
    --branch feat/x --head "$sha" --model claude --status ok
run_clear "$tmp" 14 "docs-audit + CR_REQUIRE_CROSS_MODEL + claude-only at full sha → exit 14"
if marker_exists "$tmp"; then pass; else fail "docs-audit claude-only: marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_claude "${sha:0:8}")" "$(avail_bad "${sha:0:8}")"
run_clear "$tmp" 14 "cross-model required + claude + failed external → exit 14"
if marker_exists "$tmp"; then pass; else fail "cross-model required, failed external: marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "cross-model required + external-only responder → exit 0"
if marker_exists "$tmp"; then fail "external-only responder: marker should be GONE"; else pass; fi
rm -rf "$tmp"

unset CR_REQUIRE_CROSS_MODEL

export CR_REQUIRE_CROSS_MODEL=0
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_claude "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "CR_REQUIRE_CROSS_MODEL=0 is OFF → claude-only floor clears"
if marker_exists "$tmp"; then fail "flag=0 (off): marker should be GONE"; else pass; fi
rm -rf "$tmp"
unset CR_REQUIRE_CROSS_MODEL

write_impl_family() { mkdir -p "$1/.git/cr-impl-family/feat"; printf '%s\n' "$2" > "$1/.git/cr-impl-family/feat/x"; }

make_repo || exit 1
write_marker "$tmp" "$sha"; write_impl_family "$tmp" claude
write_ledger "$tmp" "$(avail_ok_claude "${sha:0:8}")" "$(avail_ok_floor "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "impl family claude + claude/claude-floor only → exit 14"
if marker_exists "$tmp"; then pass; else fail "same-family only: marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"; write_impl_family "$tmp" codex
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "impl family codex + codex only → exit 14"
if marker_exists "$tmp"; then pass; else fail "codex-on-codex: marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"; write_impl_family "$tmp" claude
write_ledger "$tmp" "$(avail_ok_claude "${sha:0:8}")" "$(printf '{"kind":"avail","head":"%s","model":"codex-adv","status":"ok"}' "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "impl family claude + retired codex-adv row → exit 14"
if marker_exists "$tmp"; then pass; else fail "codex-adv must not count as another family: marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"; write_impl_family "$tmp" codex
write_ledger "$tmp" "$(avail_ok_claude "${sha:0:8}")" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "impl family codex + claude ok → exit 0"
if marker_exists "$tmp"; then fail "cross-family met: marker should be GONE"; else pass; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"; write_impl_family "$tmp" ""
write_ledger "$tmp" "$(avail_ok_claude "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "empty impl-family record → exit 14 (fail closed)"
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
mkdir -p "$tmp/.git/cr-impl-family/feat" && ln -s "$tmp/nowhere" "$tmp/.git/cr-impl-family/feat/x"
write_ledger "$tmp" "$(avail_ok_claude "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "dangling impl-family record → exit 14 (fail closed)"
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_claude "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
if (cd "$tmp" && git checkout -q feat/x 2>/dev/null && bash scripts/cr/set-impl-family.sh Claude >/dev/null 2>&1) \
    && [ "$(cat "$tmp/.git/cr-impl-family/feat/x" 2>/dev/null)" = "claude" ]; then pass; else fail "set-impl-family.sh must write the lowercased record"; fi
run_clear "$tmp" 14 "record written by set-impl-family.sh gates a claude-only review"
if (cd "$tmp" && bash scripts/cr/set-impl-family.sh 'bad family' >/dev/null 2>&1); then fail "set-impl-family.sh must refuse a bad family"; else pass; fi
rm -rf "$tmp"

_real_home="$HOME"
make_repo || exit 1
mkdir -p "$tmp/scripts/lib" "$tmp/home"
cp "$SCRIPT_DIR/../lib/load-dotenv.sh" "$tmp/scripts/lib/load-dotenv.sh"
printf 'CR_REQUIRE_CROSS_MODEL=1\n' > "$tmp/.env"
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_claude "${sha:0:8}")"
export HOME="$tmp/home"
run_clear "$tmp" 14 ".env bridge (no process-env): flag read from .env + claude-only floor → exit 14"
export HOME="$_real_home"
if marker_exists "$tmp"; then pass; else fail ".env bridge: marker must REMAIN"; fi
case "$LAST_CLEAR_OUT" in *DEPRECATED*) pass ;; *) fail ".env bridge: legacy read must print the deprecation notice" ;; esac
rm -rf "$tmp"

make_repo || exit 1
mkdir -p "$tmp/scripts/lib" "$tmp/home/.himmel"
cp "$SCRIPT_DIR/../lib/load-dotenv.sh" "$tmp/scripts/lib/load-dotenv.sh"
printf '{"policy":{"CR_REQUIRE_CROSS_MODEL":"1"}}\n' > "$tmp/home/.himmel/config.json"
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_claude "${sha:0:8}")"
export HOME="$tmp/home"
run_clear "$tmp" 14 "policy file flag + claude-only floor → exit 14"
export HOME="$_real_home"
if marker_exists "$tmp"; then pass; else fail "policy file flag: marker must REMAIN"; fi
rm -rf "$tmp"

export CR_REQUIRE_CROSS_MODEL=1
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_claude "${sha:0:8}")" "$(printf '{"kind":"avail","head":"%s","status":"ok"}' "${sha:0:8}")"
run_clear "$tmp" 14 "model-less avail ok does not satisfy cross-model → exit 14"
if marker_exists "$tmp"; then pass; else fail "model-less avail: marker must REMAIN"; fi
rm -rf "$tmp"
unset CR_REQUIRE_CROSS_MODEL

export CR_REQUIRE_CROSS_MODEL=1
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_claude "${sha:0:8}")" "$(printf '{"kind":"avail","head":"%s","model":" Claude ","status":"ok"}' "${sha:0:8}")"
run_clear "$tmp" 14 "whitespace/mis-cased Claude is not cross-model → exit 14"
if marker_exists "$tmp"; then pass; else fail "whitespace/mis-cased Claude: marker must REMAIN"; fi
rm -rf "$tmp"
unset CR_REQUIRE_CROSS_MODEL

make_repo || exit 1
mkdir -p "$tmp/scripts/lib" "$tmp/home/.himmel"
cp "$SCRIPT_DIR/../lib/load-dotenv.sh" "$tmp/scripts/lib/load-dotenv.sh"
printf '{"policy":{"CR_REQUIRE_CROSS_MODEL":"1"}}\n' > "$tmp/home/.himmel/config.json"
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_claude "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
export CR_REQUIRE_CROSS_MODEL=0
export HOME="$tmp/home"
run_clear "$tmp" 14 "process-env 0 does not override policy-file 1 → exit 14"
export HOME="$_real_home"
if marker_exists "$tmp"; then pass; else fail "env-ignoring policy: marker must REMAIN"; fi
case "$LAST_CLEAR_OUT" in *"ignoring process-env CR_REQUIRE_CROSS_MODEL"*) pass ;; *) fail "env-ignoring policy: notice missing" ;; esac
unset CR_REQUIRE_CROSS_MODEL
rm -rf "$tmp"

export CR_REQUIRE_CROSS_MODEL=' true '
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_claude "${sha:0:8}")"
run_clear "$tmp" 14 "padded ' true ' flag still enables the gate → exit 14"
if marker_exists "$tmp"; then pass; else fail "padded truthy flag: marker must REMAIN"; fi
rm -rf "$tmp"
unset CR_REQUIRE_CROSS_MODEL

make_repo || exit 1
mkdir -p "$tmp/scripts/lib"
printf '#!/usr/bin/env bash\nload_dotenv() { return 1; }\nload_policy() { return 1; }\n' > "$tmp/scripts/lib/load-dotenv.sh"
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
run_clear "$tmp" 14 "load_dotenv failure → fail-closed refuse → exit 14"
if marker_exists "$tmp"; then pass; else fail "load failure: marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
mkdir -p "$tmp/scripts/lib"
printf '#!/usr/bin/env bash\nload_dotenv() { return 0; }\n_load_dotenv_primary_for() { printf .; }\n' > "$tmp/scripts/lib/load-dotenv.sh"
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
run_clear "$tmp" 14 "lib without load_policy → fail-closed refuse → exit 14"
if marker_exists "$tmp"; then pass; else fail "no load_policy: marker must REMAIN"; fi
rm -rf "$tmp"

for _sev in crit imp; do
    for _v in agreed conflict unaddressed; do
        make_repo || exit 1
        write_marker "$tmp" "$sha"
        write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(finding "${sha:0:8}" "$_sev" "$_v")"
        stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
        run_clear "$tmp" 15 "$_sev finding verdict=$_v → exit 15"
        if marker_exists "$tmp"; then pass; else fail "$_sev/$_v: marker must REMAIN"; fi
        rm -rf "$tmp"
    done
done

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(finding "${sha:0:8}" crit disproved)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "disproved crit is not blocking → exit 0"
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(finding "${sha:0:8}" imp agreed)" \
  "$(printf '{"kind":"amend","target_head":"%s","finding_id":"codex-1","artifact":"diff","perspective":"off","set":{"severity":"sug"},"reason":"out of diff"}' "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "amend severity imp->sug unblocks gate 4 → exit 0"
rm -rf "$tmp"

make_repo || exit 1
mkdir -p "$tmp/home/.config/himmel"
printf '%s\n' 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef > "$tmp/home/.config/himmel/go-hmac.key"
_real_home="$HOME"
export HOME="$tmp/home"
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" \
  "$(printf '{"kind":"finding","branch":"feat/x","head":"%s","model":"codex","finding_id":"codex-1","severity":"imp","file":"a.sh","line":1,"verdict":"unaddressed"}' "${sha:0:8}")"
append_ledger "$tmp" "6a-1s signed cutover amend" amend --head "${sha:0:8}" --id codex-1 --set "reason=cutover row" --reason "first signed amend"
printf '{"kind":"amend","branch":"feat/x","target_head":"%s","finding_id":"codex-1","artifact":"diff","perspective":"off","set":{"severity":"sug"},"reason":"hand-written"}\n' "${sha:0:8}" >> "$tmp/.git/cr-critic-scores.jsonl"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "unsigned amend imp->sug after the cutover still blocks gate 4 → exit 15"
if marker_exists "$tmp"; then pass; else fail "6a-1s: marker must REMAIN"; fi
append_ledger "$tmp" "6a-1s signed lowering" amend --head "${sha:0:8}" --id codex-1 --set severity=sug --reason "out of diff"
run_clear "$tmp" 0 "signed amend imp->sug unblocks gate 4 → exit 0"
export HOME="$_real_home"
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(finding "${sha:0:8}" imp agreed)" \
  "$(printf '{"kind":"amend","target_head":"%s","finding_id":"codex-1","artifact":"diff","perspective":"off","set":{"severity":"sug"},"reason":"out of diff"}' "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "amend-merge message case → exit 0"
if grepq "$LAST_CLEAR_OUT" -F "merged amend(s) while evaluating ${sha:0:8}:"; then pass; else
    fail "merge message must say MERGED WHILE EVALUATING this head: $LAST_CLEAR_OUT"
fi
if grepq "$LAST_CLEAR_OUT" -F "applied amend"; then
    fail "merge message must NOT claim the amend was APPLIED: $LAST_CLEAR_OUT"
else
    pass
fi
if grepq "$LAST_CLEAR_OUT" -F "AMENDS-MERGED branch=feat/x sha=$sha"; then pass; else
    fail "audit line must carry AMENDS-MERGED with branch= and sha= intact: $LAST_CLEAR_OUT"
fi
if grepq "$LAST_CLEAR_OUT" -F "merged=codex-1"; then pass; else
    fail "audit line must carry a merged= key naming the amend: $LAST_CLEAR_OUT"
fi
if grepq "$LAST_CLEAR_OUT" -F "applied="; then
    fail "audit line must NOT carry the old applied= key: $LAST_CLEAR_OUT"
else
    pass
fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" \
  "$(printf '{"kind":"finding","branch":"feat/x","head":"%s","model":"codex","finding_id":"codex-xbr","severity":"imp","file":"a.sh","line":1,"verdict":"agreed"}' "${sha:0:8}")" \
  "$(printf '{"kind":"amend","branch":"other-branch","target_head":"%s","finding_id":"codex-xbr","artifact":"diff","perspective":"off","set":{"severity":"sug"},"reason":"other branch own call"}' "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "an amend recorded for a different branch does not unblock THIS branch → exit 15"
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" \
  "$(printf '{"kind":"finding","branch":"feat/x","head":"%s","model":"codex","finding_id":"codex-xbr2","severity":"imp","file":"a.sh","line":1,"verdict":"agreed"}' "${sha:0:8}")" \
  "$(printf '{"kind":"amend","branch":"feat/x","target_head":"%s","finding_id":"codex-xbr2","artifact":"diff","perspective":"off","set":{"severity":"sug","verdict":"deferred","deferred_to":"HIMMEL-TEST"},"reason":"this branch own call"}' "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "an amend recorded for THIS branch still unblocks it → exit 0"
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" \
  "$(printf '{"kind":"finding","head":"%s","model":"codex","finding_id":"codex-xbr3","severity":"imp","file":"a.sh","line":1,"verdict":"agreed"}' "${sha:0:8}")" \
  "$(printf '{"kind":"amend","target_head":"%s","finding_id":"codex-xbr3","artifact":"diff","perspective":"off","set":{"severity":"sug"},"reason":"legacy amend, no branch field"}' "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "a legacy branchless amend still applies to any branch (back-compat) → exit 0"
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" \
  "$(printf '{"kind":"finding","head":"deadbeef","model":"codex","finding_id":"codex-foreign","severity":"imp","file":"a.sh","line":1,"verdict":"agreed"}')" \
  "$(printf '{"kind":"amend","target_head":"deadbeef","finding_id":"codex-foreign","artifact":"diff","perspective":"off","set":{"severity":"sug"},"reason":"unrelated finding at an unrelated head"}')" \
  "$(printf '{"kind":"finding","head":"%s","model":"codex","finding_id":"codex-judged","severity":"imp","file":"a.sh","line":1,"verdict":"agreed"}' "${sha:0:8}")" \
  "$(printf '{"kind":"amend","target_head":"%s","finding_id":"codex-judged","artifact":"diff","perspective":"off","set":{"severity":"sug"},"reason":"the one this run actually acts on"}' "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "audit-scoped amend run clears → exit 0"
if grepq "$LAST_CLEAR_OUT" -F "merged=codex-judged"; then pass; else
    fail "AMENDS audit line must name the head-scoped amend: $LAST_CLEAR_OUT"
fi
if grepq "$LAST_CLEAR_OUT" -F "codex-foreign"; then
    fail "AMENDS audit line must NOT name an amend whose finding is not at the judged head: $LAST_CLEAR_OUT"
else
    pass
fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" \
  "$(printf '{"kind":"finding","branch":"feat/y","head":"%s","model":"codex","finding_id":"codex-r1","severity":"imp","file":"a.sh","line":1,"verdict":"agreed"}' "${sha:0:8}")" \
  "$(printf '{"kind":"amend","branch":"feat/y","target_head":"%s","finding_id":"codex-r1","artifact":"diff","perspective":"off","set":{"severity":"sug","verdict":"deferred","deferred_to":"HIMMEL-TEST"},"reason":"feat/y own adjudication, this run judges feat/x"}' "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "amend keyed on the finding row's own branch (feat/y) applies even though this run judges feat/x (an amend's identity includes its branch)"
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(finding "${sha:0:8}" imp agreed)" \
  "$(printf '{"kind":"amend","target_head":"%s","finding_id":"codex-1","artifact":"diff","perspective":"off","set":{"head":"deadbeef"},"reason":"raised against deadbeef, mis-keyed"}' "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "amend re-keying head moves the finding off this SHA → exit 0"
if grepq "$LAST_CLEAR_OUT" -F "merged=codex-1"; then pass; else
    fail "AMENDS audit line must name a move-off-head amend by its ORIGINAL target_head: $LAST_CLEAR_OUT"
fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(finding "${sha:0:8}" imp agreed)" \
  "$(printf '{"kind":"amend","target_head":"%s","finding_id":"codex-1","artifact":"diff","perspective":"off","set":{"file":"b.sh"},"reason":"wrong file"}' "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "an amend that does not clear the finding still blocks → exit 15"
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(printf '{"kind":"amend","target_head":"%s","finding_id":"codex-1","artifact":"diff","perspective":"off","set":{"severity":"sug"},"reason":"x"}' "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "an amend alone is not a responder → exit 14"
rm -rf "$tmp"

deferred_finding() { printf '{"kind":"finding","head":"%s","model":"codex","finding_id":"codex-1","severity":"imp","file":"a.sh","line":1,"verdict":"deferred","deferred_to":"%s","reason":"%s"}' "$1" "$2" "$3"; }
make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(deferred_finding "${sha:0:8}" "${_TK}1293" "pre-existing, already public")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "tracked deferral (ticket + reason) is not blocking → exit 0"
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(finding "${sha:0:8}" imp deferred)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "bare deferred with no ticket still blocks → exit 15"
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(deferred_finding "${sha:0:8}" "${_TK}1293" "")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "deferral with a ticket but no reason still blocks → exit 15"
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(deferred_finding "${sha:0:8}" "not-a-ticket" "why")" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "deferral with a malformed ticket key still blocks → exit 15"
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(finding "${sha:0:8}" imp agreed)" \
  "$(printf '{"kind":"amend","target_head":"%s","finding_id":"codex-1","artifact":"diff","perspective":"off","set":{"verdict":"deferred","deferred_to":"%s","reason":"pre-existing, already public"},"reason":"deferred after review"}' "${sha:0:8}" "${_TK}1293")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "amend to a TRACKED deferral clears gate 4 → exit 0"
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(finding "${sha:0:8}" imp agreed)" \
  "$(printf '{"kind":"amend","target_head":"%s","finding_id":"codex-1","artifact":"diff","perspective":"off","set":{"verdict":"deferred","deferred_to":"%s"},"reason":"deferred after review"}' "${sha:0:8}" "${_TK}1293")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "amend deferral without a finding-level reason still blocks → exit 15"
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(deferred_finding "${sha:0:8}" "HI-1x" "why")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "ticket key with a trailing non-digit still blocks → exit 15"
rm -rf "$tmp"

make_repo || exit 1
_short=$(git -C "$tmp" rev-parse --short "$sha")
write_marker "$tmp" "$sha"
append_ledger "$tmp" "blocker at short head" finding \
    --branch feat/x --head "$_short" --model codex --id codex-1 \
    --severity imp --file scripts/example.sh --line 7 --verdict agreed
append_ledger "$tmp" "responder at short head" avail \
    --branch feat/x --head "$_short" --model codex --status ok
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
_rc=0
out=$(cd "$tmp" && PATH="$tmp/bin:$PATH" bash "$tmp/scripts/cr/clear-review-marker.sh" 2>&1) || _rc=$?
if [ "$_rc" -eq 15 ]; then pass; else fail "blocking finding → exit 15 (got $_rc): $out"; fi
hint=$(printf '%s\n' "$out" | grep 'ledger-append.sh amend' | sed 's/^[[:space:]]*//')
if [ -n "$hint" ]; then pass; else fail "no amend hint printed"; fi
hint_head=$(printf '%s' "$hint" | sed -n 's/.*--head \([^ ]*\).*/\1/p')
if [ "$hint_head" = "$_short" ]; then pass; else fail "hint --head is an unambiguous short form (got '$hint_head', expected '$_short')"; fi
if [ -n "$hint_head" ] && [ "$hint_head" != "$sha" ]; then pass; else fail "hint --head should stay abbreviated for readability"; fi
cmd="$hint"
cmd=${cmd//<finding-id>/codex-1}
cmd=${cmd//<TICKET>/ACME-1327}
cmd=${cmd//<escape|hardening|polish>/hardening}
cmd=${cmd//\[--set fu_why=<unseen-failure|no-check|vacuous-check|no-recovery|silent-rot> when hardening\]/--set fu_why=no-check}
cmd=${cmd//<scope-creep|pre-existing|duplicate|polish|post-cap>/polish}
cmd=${cmd//<why it is out of scope here>/pre-existing}
cmd="$cmd --set class=new:hint-fixture"
_amend_rc=0
_amend_out=$(cd "$tmp" && HIMMEL_REPO="$tmp" bash -c "$cmd" 2>&1) || _amend_rc=$?
if [ "$_amend_rc" -eq 0 ]; then pass; else fail "printed amend hint runs end-to-end (rc=$_amend_rc): $_amend_out"; fi
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
_clear_rc=0
(cd "$tmp" && PATH="$tmp/bin:$PATH" bash "$tmp/scripts/cr/clear-review-marker.sh" >/dev/null 2>&1) || _clear_rc=$?
if [ "$_clear_rc" -eq 0 ]; then pass; else fail "after running the printed hint, the finding is deferred and the gate clears (got $_clear_rc)"; fi
if marker_exists "$tmp"; then fail "after the printed amend, the marker should be GONE"; else pass; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(finding "${sha:0:8}" sug agreed)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "sug finding does not block → exit 0"
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" 42; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "post-PR + check-ci green → exit 0"
if marker_exists "$tmp"; then fail "post-PR green: marker should be GONE"; else pass; fi
_green_audit=$(cat "$tmp/.git/clear-cr-marker.log")
if grepq "$_green_audit" 'carry=freshness-panel'; then
    fail "ordinary green clear must not gain a freshness carry annotation"
else
    pass
fi
rm -rf "$tmp"

make_repo
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" 42
stub_check_ci "$tmp" 0 "check-ci: FRESHNESS panel carry stale_anchor=shaOLD head=$sha PR #42; threads resolved; carried responders=1 models=codex (ACME-1718)."
run_clear "$tmp" 0 "post-PR + freshness panel carry → exit 0"
if marker_exists "$tmp"; then fail "freshness carry: marker should be GONE"; else pass; fi
if grepq "$LAST_CLEAR_OUT" 'FRESHNESS panel carry stale_anchor=shaOLD'; then pass; else
    fail "freshness carry stdout remains visible through tee"
fi
_carry_audit=$(cat "$tmp/.git/clear-cr-marker.log")
if grepq "$_carry_audit" 'CLEARED.*carry=freshness-panel stale_anchor=shaOLD responders=1 models=codex'; then
    pass
else
    fail "freshness carry provenance is recorded on the CLEARED audit line"
fi
rm -rf "$tmp"

for _rc in 1 2 3; do
    make_repo || exit 1
    write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
    stub_gh "$tmp" 42; stub_check_ci "$tmp" "$_rc"
    run_clear "$tmp" 16 "post-PR + check-ci rc=$_rc → exit 16"
    if marker_exists "$tmp"; then pass; else fail "post-PR rc=$_rc: marker must REMAIN"; fi
    rm -rf "$tmp"
done

make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" 42
run_clear "$tmp" 16 "post-PR + check-ci.sh absent → exit 16"
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh_broken "$tmp"; stub_check_ci "$tmp" 0
run_clear "$tmp" 16 "gh auth/network failure → exit 16 (not treated as no-PR)"
if marker_exists "$tmp"; then pass; else fail "gh failure: marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_check_ci "$tmp" 0
_min_path="$(dirname "$(command -v git)"):$(dirname "$(command -v node)")"
for _t in awk date rm sed grep; do
    _min_path="$_min_path:$(dirname "$(command -v "$_t")")"
done
if PATH="$_min_path" command -v gh >/dev/null 2>&1; then
    echo "SKIP gh shares a dir with git/node — cannot simulate an absent gh here"
else
    _bash=$(command -v bash)
    _rc=0
    (cd "$tmp" && PATH="$_min_path" "$_bash" "$tmp/scripts/cr/clear-review-marker.sh" 2>&1) >/dev/null || _rc=$?
    if [ "$_rc" -eq 11 ]; then pass; else fail "gh not on PATH → exit 11 (got $_rc)"; fi
    if marker_exists "$tmp"; then pass; else fail "gh absent: marker must REMAIN"; fi

    rm -f "$tmp/.git/cr-pending/feat/x"
    _rc2=0
    (cd "$tmp" && PATH="$_min_path" "$_bash" "$tmp/scripts/cr/clear-review-marker.sh" 2>&1) >/dev/null || _rc2=$?
    if [ "$_rc2" -eq 0 ]; then pass; else fail "no marker + no gh → exit 0 no-op (got $_rc2)"; fi
fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" '{"kind":"finding","head":"trunc'
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "malformed ledger record → exit 14"
if marker_exists "$tmp"; then pass; else fail "malformed ledger: marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
(cd "$tmp" && git branch -m feat/x 42 && git push -q origin refs/heads/42:refs/heads/42) >/dev/null 2>&1
_numsha=$(git -C "$tmp" rev-parse --verify refs/heads/42)
mkdir -p "$tmp/.git/cr-pending"
_numbase=$(git -C "$tmp" rev-parse --verify refs/heads/main)
printf '2026-07-16T10:00:00+02:00 | %s | full | origin | refs/heads/42 | .git/test-origin.git | %s\n' "$_numsha" "$_numbase" > "$tmp/.git/cr-pending/42"
write_ledger "$tmp" "$(avail_ok "${_numsha:0:8}")"
cat > "$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
# Fail closed unless invoked with an explicit --head query (never positional).
for a in "$@"; do [ "$a" = "--head" ] && { echo ""; exit 0; }; done
echo "positional PR lookup used — a numeric branch would hit the wrong PR" >&2
exit 1
STUB
chmod +x "$tmp/bin/gh"
stub_check_ci "$tmp" 0
_rc=0
out=$(cd "$tmp" && PATH="$tmp/bin:$PATH" bash "$tmp/scripts/cr/clear-review-marker.sh" 42 2>&1) || _rc=$?
if [ "$_rc" -eq 0 ]; then pass; else fail "numeric branch uses --head lookup (rc=$_rc: $out)"; fi
if [ -f "$tmp/.git/cr-pending/42" ]; then fail "numeric branch: marker should be GONE"; else pass; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
cat > "$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "Warning: something unexpected"
exit 0
STUB
chmod +x "$tmp/bin/gh"
stub_check_ci "$tmp" 0
run_clear "$tmp" 16 "gh returns unexpected text (rc 0) → exit 16, not no-PR"
if marker_exists "$tmp"; then pass; else fail "garbage PR lookup: marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" 42 "deadbeefdeadbeefdeadbeefdeadbeefdeadbeef"; stub_check_ci "$tmp" 0
run_clear "$tmp" 16 "PR head != certified SHA (CI green) → exit 16"
if marker_exists "$tmp"; then pass; else fail "PR head mismatch: marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
cat > "$tmp/bin/gh" <<STUB
#!/usr/bin/env bash
printf '41 %s\n42 %s\n' "$sha" "$sha"
exit 0
STUB
chmod +x "$tmp/bin/gh"
stub_check_ci "$tmp" 0
run_clear "$tmp" 16 "two open PRs for the head → exit 16 (ambiguous)"
if marker_exists "$tmp"; then pass; else fail "ambiguous PRs: marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
cat > "$tmp/bin/gh" <<STUB
#!/usr/bin/env bash
# Simulate a push landing during the gate: marker now certifies a NEWER sha.
printf '2026-07-16T10:05:00+02:00 | %s | full | origin | refs/heads/feat/x\n' "deadbeefdeadbeefdeadbeefdeadbeefdeadbeef" > "$tmp/.git/cr-pending/feat/x"
echo ""
exit 0
STUB
chmod +x "$tmp/bin/gh"
stub_check_ci "$tmp" 0
run_clear "$tmp" 13 "marker rewritten mid-gate (concurrent push) → exit 13"
if marker_exists "$tmp"; then pass; else fail "raced marker: the NEW marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "--dry-run passing gates → exit 0" --dry-run
if marker_exists "$tmp"; then pass; else fail "--dry-run must NOT clear the marker"; fi
rm -rf "$tmp"

make_repo || exit 1
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 10 "unknown option → exit 10" --bogus
run_clear "$tmp" 10 "two branches → exit 10" feat/x feat/y
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
(cd "$tmp" && git checkout -q main) >/dev/null 2>&1
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 12 "explicit branch arg from another branch → exit 12" feat/x
if grepq "$LAST_CLEAR_OUT" "not the branch checked out"; then pass; else fail "foreign-branch refusal names the reason (got: $LAST_CLEAR_OUT)"; fi
if marker_exists "$tmp"; then pass; else fail "foreign branch: marker must STAY"; fi
(cd "$tmp" && git checkout -q --detach feat/x) >/dev/null 2>&1
run_clear "$tmp" 12 "explicit branch arg on a detached HEAD → exit 12" feat/x
if marker_exists "$tmp"; then pass; else fail "detached HEAD: marker must STAY"; fi
(cd "$tmp" && git checkout -q feat/x) >/dev/null 2>&1
run_clear "$tmp" 0 "explicit arg naming the checked-out branch → exit 0" feat/x
if marker_exists "$tmp"; then fail "explicit branch: marker should be GONE"; else pass; fi
rm -rf "$tmp"

help_out=$(bash "$CLEAR" --help 2>&1)
help_rc=$?
if [ "$help_rc" -eq 0 ]; then pass; else fail "--help exits 0 (got $help_rc)"; fi
for _code in 0 10 11 12 13 14 15 16; do
    if grepq "$help_out" -E "^ *${_code} +[a-z]"; then
        pass
    else
        fail "--help documents exit code ${_code}"
    fi
done
if grepq "$help_out" 'set -uo pipefail'; then
    fail "--help leaks the 'set -uo pipefail' code line"
else
    pass
fi

export ARMAUTOMERGE=1 CR_MERGE_GATE_OK=1
make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
(cd "$tmp" && echo x >> f.txt && git commit -qam "later work" && git push -q origin feat/x) >/dev/null 2>&1
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "armed bypass env does not clear stale marker without tip evidence"
if marker_exists "$tmp"; then pass; else fail "armed-env stale marker: marker must REMAIN"; fi
rm -rf "$tmp"
unset ARMAUTOMERGE CR_MERGE_GATE_OK

make_repo || exit 1
write_marker "$tmp" "$sha"
append_ledger "$tmp" "out-of-diff blocker appends finding" finding \
    --branch feat/x --head "$sha" --model codex --id codex-1 \
    --severity imp --file scripts/handover/merge-on-green.sh --line 478
append_ledger "$tmp" "out-of-diff blocker appends avail-ok" avail \
    --branch feat/x --head "$sha" --model codex --status ok
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "out-of-diff blocking finding still refuses → exit 15"
if grepq "$LAST_CLEAR_OUT" -F 'PROVENANCE:'; then pass; else
    fail "out-of-diff blocker: refusal must carry the PROVENANCE note: $LAST_CLEAR_OUT"; fi
if grepq "$LAST_CLEAR_OUT" -F 'codex-1[scripts/handover/merge-on-green.sh]'; then pass; else
    fail "out-of-diff blocker: PROVENANCE note must name the finding and its file: $LAST_CLEAR_OUT"; fi
if marker_exists "$tmp"; then pass; else fail "out-of-diff blocker: marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
append_ledger "$tmp" "in-diff blocker appends finding" finding \
    --branch feat/x --head "$sha" --model codex --id codex-1 \
    --severity imp --file f.txt --line 1
append_ledger "$tmp" "in-diff blocker appends avail-ok" avail \
    --branch feat/x --head "$sha" --model codex --status ok
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "in-diff blocking finding still refuses → exit 15"
if grepq "$LAST_CLEAR_OUT" -F 'PROVENANCE'; then
    fail "in-diff blocker: must NOT be flagged as out-of-diff: $LAST_CLEAR_OUT"
else pass; fi
rm -rf "$tmp"

make_repo || exit 1
_weird=$(printf 'caf\303\251.sh')
(cd "$tmp" && printf 'x\n' > "$_weird" && git add -A && git commit -qm weird \
    && git push -q origin feat/x) >/dev/null 2>&1
sha=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
write_marker "$tmp" "$sha"
append_ledger "$tmp" "quoted-path blocker appends finding" finding \
    --branch feat/x --head "$sha" --model codex --id codex-1 \
    --severity imp --file "$_weird" --line 1
append_ledger "$tmp" "quoted-path blocker appends avail-ok" avail \
    --branch feat/x --head "$sha" --model codex --status ok
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "quoted-path blocking finding still refuses → exit 15"
if grepq "$LAST_CLEAR_OUT" -F 'PROVENANCE'; then
    fail "quoted-path blocker: an IN-diff path git must quote was falsely flagged out-of-diff: $LAST_CLEAR_OUT"
else pass; fi
rm -rf "$tmp"

marker_lock_dir() {
    local d
    for d in "$1/.git/himmel-cr-marker"/*.lock; do
        if [ -d "$d" ]; then printf '%s' "$d"; return 0; fi
    done
    return 0
}

stub_gh_repush() {
    local tmp="$1" lane="$2" newsha="$3" base
    base=$(git -C "$tmp" rev-parse --verify refs/heads/main 2>/dev/null || echo deadbeef)
    cat > "$tmp/bin/gh" <<STUB
#!/usr/bin/env bash
printf '2026-07-16T10:30:00+02:00 | %s | %s | origin | refs/heads/feat/x | %s | %s\n' \
    "$newsha" "$lane" ".git/test-origin.git" "$base" > "$tmp/.git/cr-pending/feat/x"
for a in "\$@"; do [ "\$a" = "--head" ] && exit 0; done
echo "positional PR lookup used" >&2
exit 1
STUB
    chmod +x "$tmp/bin/gh"
}

make_repo || exit 1
write_marker "$tmp" "$sha" full
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_check_ci "$tmp" 0
stub_gh_repush "$tmp" docs-audit "$sha"
run_clear "$tmp" 13 "lane reminted docs-audit mid-gate → exit 13"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=raced-lane-changed'; then pass; else
    fail "mid-gate lane change must refuse with reason=raced-lane-changed: $LAST_CLEAR_OUT"; fi
if grepq "$LAST_CLEAR_OUT" -F "'full' -> 'docs-audit'"; then pass; else
    fail "mid-gate lane refusal must NAME both lanes: $LAST_CLEAR_OUT"; fi
if marker_exists "$tmp"; then pass; else fail "lane-raced marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
_prev=$(git -C "$tmp" rev-parse --verify "refs/heads/feat/x^")
write_marker "$tmp" "$sha" full
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_check_ci "$tmp" 0
stub_gh_repush "$tmp" full "$_prev"
run_clear "$tmp" 13 "marker SHA rewritten mid-gate → exit 13"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=raced-during-gate'; then pass; else
    fail "mid-gate SHA remint must refuse with reason=raced-during-gate: $LAST_CLEAR_OUT"; fi
if grepq "$LAST_CLEAR_OUT" -F "${_prev:0:8}"; then pass; else
    fail "mid-gate SHA refusal must NAME the SHA that replaced the certified one: $LAST_CLEAR_OUT"; fi
if marker_exists "$tmp"; then pass; else fail "sha-raced marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
SHARED_BRANCH_LOCK_NS=himmel-cr-marker bash "$tmp/scripts/lib/shared-branch-lock.sh" \
    acquire "$tmp" feat/x pre-push-writer >/dev/null 2>&1 || fail "L3: the fixture did not acquire the marker lock"
export REVIEW_MARKER_LOCK_WAIT_SECONDS=1
run_clear "$tmp" 13 "held marker lock → waits its bound, then exit 13"
unset REVIEW_MARKER_LOCK_WAIT_SECONDS
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=marker-lock-busy'; then pass; else
    fail "a held marker lock must refuse with reason=marker-lock-busy: $LAST_CLEAR_OUT"; fi
if grepq "$LAST_CLEAR_OUT" -F 'pre-push-writer'; then pass; else
    fail "the busy refusal must NAME the holder (owner.json), not just time out: $LAST_CLEAR_OUT"; fi
if grepq "$LAST_CLEAR_OUT" -F '(waited 1s,'; then pass; else
    fail "REVIEW_MARKER_LOCK_WAIT_SECONDS=1 must set the wait: $LAST_CLEAR_OUT"; fi
if marker_exists "$tmp"; then pass; else fail "lock-busy: marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
SHARED_BRANCH_LOCK_NS=himmel-cr-marker bash "$tmp/scripts/lib/shared-branch-lock.sh" \
    acquire "$tmp" feat/x pre-push-writer >/dev/null 2>&1 || fail "L3b: the fixture did not acquire the marker lock"
export CR_MARKER_LOCK_WAIT_SECONDS=1
run_clear "$tmp" 13 "L3b held marker lock, old wait name → exit 13"
unset CR_MARKER_LOCK_WAIT_SECONDS
if grepq "$LAST_CLEAR_OUT" -F '(waited 10s,'; then pass; else
    fail "L3b: CR_MARKER_LOCK_WAIT_SECONDS must be ignored (want the 10s default): $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
SHARED_BRANCH_LOCK_NS=himmel-cr-marker bash "$tmp/scripts/lib/shared-branch-lock.sh" \
    acquire "$tmp" feat/x dead-writer >/dev/null 2>&1 || fail "L4: the fixture did not acquire the marker lock"
printf '{"pid":1,"lane":"dead-writer","branch":"feat/x","acquired_at":"2026-01-01T00:00:00Z","acquired_epoch":%s}\n' \
    "$(( $(date +%s) - 4000 ))" > "$(marker_lock_dir "$tmp")/owner.json"
run_clear "$tmp" 0 "stale marker lock is reclaimed → exit 0"
if grepq "$LAST_CLEAR_OUT" -F 'RECLAIMING a stale lock'; then pass; else
    fail "reclaiming a stale lock must leave a loud trail: $LAST_CLEAR_OUT"; fi
if marker_exists "$tmp"; then fail "stale-lock reclaim: marker should be CLEARED"; else pass; fi
if [ -d "$(marker_lock_dir "$tmp")" ]; then
    fail "the marker lock must be released after a successful clear"
else pass; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
rm -f "$tmp/scripts/lib/shared-branch-lock.sh"
run_clear "$tmp" 11 "missing branch-lock lib → exit 11"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=no-marker-lock-lib'; then pass; else
    fail "a missing lock lib must refuse with reason=no-marker-lock-lib: $LAST_CLEAR_OUT"; fi
if marker_exists "$tmp"; then pass; else fail "no-lock-lib: marker must REMAIN"; fi
rm -rf "$tmp"

stub_git_steal_lock() {
    local tmp="$1" real
    real=$(command -v git)
    cat > "$tmp/bin/git" <<STUB
#!/usr/bin/env bash
if [ "\$1" = "ls-remote" ]; then
    n=0
    [ -f "$tmp/.lsremote-n" ] && n=\$(cat "$tmp/.lsremote-n")
    n=\$((n + 1))
    echo "\$n" > "$tmp/.lsremote-n"
    if [ "\$n" -ge 2 ]; then
        for d in "$tmp/.git/himmel-cr-marker"/*.lock; do
            [ -d "\$d" ] || continue
            printf '{"pid":424242,"lane":"other-writer","branch":"feat/x","acquired_at":"2026-01-01T00:00:00Z","acquired_epoch":1}\n' > "\$d/owner.json"
        done
    fi
fi
exec "$real" "\$@"
STUB
    chmod +x "$tmp/bin/git"
}

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
stub_git_steal_lock "$tmp"
run_clear "$tmp" 13 "marker lock reclaimed mid-section → exit 13"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=marker-lock-lost'; then pass; else
    fail "losing the lock mid-section must refuse with reason=marker-lock-lost: $LAST_CLEAR_OUT"; fi
if marker_exists "$tmp"; then pass; else fail "lock-lost: marker must REMAIN"; fi
if [ -d "$(marker_lock_dir "$tmp")" ]; then pass; else
    fail "the run that LOST the lock must not release the new holder's lock"; fi
rm -rf "$tmp"

stub_git_repush_marker() {
    local tmp="$1" newsha="$2" real base
    real=$(command -v git)
    base=$(git -C "$tmp" rev-parse --verify refs/heads/main 2>/dev/null || echo deadbeef)
    cat > "$tmp/bin/git" <<STUB
#!/usr/bin/env bash
if [ "\$1" = "ls-remote" ]; then
    n=0
    [ -f "$tmp/.lsremote-n" ] && n=\$(cat "$tmp/.lsremote-n")
    n=\$((n + 1))
    echo "\$n" > "$tmp/.lsremote-n"
    if [ "\$n" -ge 2 ]; then
        printf '2026-07-16T11:45:00+02:00 | %s | full | origin | refs/heads/feat/x | %s | %s\n' \
            "$newsha" ".git/test-origin.git" "$base" > "$tmp/.git/cr-pending/feat/x"
    fi
fi
exec "$real" "\$@"
STUB
    chmod +x "$tmp/bin/git"
}

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
stub_git_repush_marker "$tmp" "$sha"
run_clear "$tmp" 13 "marker rewritten after the final check → exit 13"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=marker-content-changed'; then pass; else
    fail "a marker rewritten in the last gap must refuse with reason=marker-content-changed: $LAST_CLEAR_OUT"; fi
if marker_exists "$tmp"; then pass; else
    fail "the re-pushed marker must SURVIVE — deleting it is the bug this ticket exists to close"; fi
if grepq "$(cat "$tmp/.git/cr-pending/feat/x")" -F '11:45:00'; then pass; else
    fail "the surviving marker must be the RE-PUSHED one, not the stale certificate restored over it"; fi
rm -rf "$tmp"

stub_lock_lib_empty_owner() {
    local tmp="$1"
    cp "$LOCK_LIB" "$tmp/scripts/lib/shared-branch-lock-real.sh"
    cat > "$tmp/scripts/lib/shared-branch-lock.sh" <<STUB
#!/usr/bin/env bash
rc=0
bash "$tmp/scripts/lib/shared-branch-lock-real.sh" "\$@" || rc=\$?
if [ "\$rc" -eq 0 ] && { [ "\$1" = "acquire" ] || [ "\$1" = "acquire-wait" ]; }; then
    for d in "$tmp/.git/himmel-cr-marker"/*.lock; do
        [ -d "\$d" ] && : > "\$d/owner.json"
    done
fi
exit \$rc
STUB
}

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
stub_lock_lib_empty_owner "$tmp"
run_clear "$tmp" 13 "empty holder record after acquire → exit 13"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=marker-lock-owner-unreadable'; then pass; else
    fail "an unreadable holder record must refuse with reason=marker-lock-owner-unreadable: $LAST_CLEAR_OUT"; fi
if marker_exists "$tmp"; then pass; else
    fail "empty holder record: the marker must REMAIN (nothing may be unlinked without proven exclusion)"; fi
if [ -d "$(marker_lock_dir "$tmp")" ]; then pass; else
    fail "empty holder record: the lock must be LEFT ALONE — with no record it cannot be told from a replacement holder's"; fi
if grepq "$LAST_CLEAR_OUT" -F 'SHARED_BRANCH_LOCK_NS=himmel-cr-marker bash scripts/lib/shared-branch-lock.sh release'; then pass; else
    fail "the refusal must name a copy-pasteable namespaced release: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

HIMMEL_GITDIR="$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir)"

list_pending() {
    if [ -d "$HIMMEL_GITDIR/cr-pending" ]; then
        ( cd "$HIMMEL_GITDIR/cr-pending" && find . -type f | sort )
    fi
}
BEFORE_PENDING_LIST="$(list_pending)"
BEFORE_LOG_LINES=0
[ -f "$HIMMEL_GITDIR/clear-cr-marker.log" ] && \
    BEFORE_LOG_LINES=$(wc -l < "$HIMMEL_GITDIR/clear-cr-marker.log")

make_repo || exit 1
FIXTURE_PATHS="$tmp"
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "foreign-repo clean clear at own tip → exit 0"
if marker_exists "$tmp"; then fail "foreign-repo clean clear: marker should be GONE"; else pass; fi
FIXTURE_LOG_SEEN=""
[ -f "$tmp/.git/clear-cr-marker.log" ] && FIXTURE_LOG_SEEN=1
rm -rf "$tmp"

make_repo || exit 1
FIXTURE_PATHS="$FIXTURE_PATHS
$tmp"
write_marker "$tmp" "$sha"
(cd "$tmp" && echo x >> f.txt && git commit -qam "later unreviewed work" && git push -q origin feat/x) >/dev/null 2>&1
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "foreign-repo refuse at stale head → exit 14"
if marker_exists "$tmp"; then pass; else fail "foreign-repo stale head: marker must REMAIN"; fi
rm -rf "$tmp"

added_pending=$(printf '%s\n' "$(list_pending)" | grep -Fxv -f <(printf '%s\n' "$BEFORE_PENDING_LIST") 2>/dev/null || true)
leaked=$(printf '%s\n' "$added_pending" | grep -E '(^|/)feat/x$' || true)
if [ -z "$leaked" ]; then pass; else
    fail "the foreign-repo run leaked a marker into himmel's own cr-pending/: $leaked"; fi

if [ -f "$HIMMEL_GITDIR/clear-cr-marker.log" ]; then
    appended=$(tail -n "+$((BEFORE_LOG_LINES + 1))" "$HIMMEL_GITDIR/clear-cr-marker.log" 2>/dev/null || true)
else
    appended=""
fi
log_leak=""
while IFS= read -r fx; do
    [ -n "$fx" ] || continue
    case "$appended" in *"$fx"*) log_leak="$fx" ;; esac
done <<EOF
$FIXTURE_PATHS
EOF
if [ -z "$log_leak" ]; then pass; else
    fail "the foreign-repo run appended a line naming the fixture ($log_leak) to himmel's own clear-cr-marker.log"; fi

if [ -n "$FIXTURE_LOG_SEEN" ]; then pass; else
    fail "the foreign-repo clear wrote no clear-cr-marker.log inside the fixture"; fi

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(finding "${sha:0:8}" sug "")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "code-located sug with no verdict does not hold the clear (suggestion-alone) -> exit 0"
if marker_exists "$tmp"; then fail "suggestion-alone: marker should be GONE"; else pass; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(finding "${sha:0:8}" sug "" | sed 's|"file":"a.sh"|"file":"(general)"|')"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "negative control: a sug with no code location and no verdict still refuses -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=unadjudicated-findings'; then pass; else
    fail "unlocated sug must refuse with reason=unadjudicated-findings: $LAST_CLEAR_OUT"; fi
if grepq "$LAST_CLEAR_OUT" -F 'codex-1'; then pass; else
    fail "the refusal must name the unadjudicated finding id: $LAST_CLEAR_OUT"; fi
if marker_exists "$tmp"; then pass; else fail "unlocated sug: marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(finding "${sha:0:8}" imp "")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "negative control: an open Important still blocks gate 4 -> exit 15"
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(finding "${sha:0:8}" sug "")" "$(finding "${sha:0:8}" imp agreed | sed 's|codex-1|codex-2|')"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "an open Suggestion beside an agreed Important does not unblock it -> exit 15"
if marker_exists "$tmp"; then pass; else fail "mixed sug+imp: marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(finding "${sha:0:8}" sug disproved)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "sug finding with verdict=disproved clears -> exit 0"
if marker_exists "$tmp"; then fail "adjudicated sug: marker should be GONE"; else pass; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(finding "${sha:0:8}" sug "")" \
  "$(printf '{"kind":"amend","target_head":"%s","finding_id":"codex-1","artifact":"diff","perspective":"off","set":{"verdict":"agreed"},"reason":"adjudicated after CR"}' "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "amend supplies the missing verdict -> exit 0"
if marker_exists "$tmp"; then fail "amend-adjudicated sug: marker should be GONE"; else pass; fi
rm -rf "$tmp"

make_repo || exit 1
(cd "$tmp" && echo x >> f.txt && git commit -qam "later reviewed work" && git push -q origin feat/x) >/dev/null 2>&1
_tip=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
write_marker "$tmp" "$_tip"
write_ledger "$tmp" "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"codex-1","severity":"sug","file":"a.sh","line":1,"verdict":""}' "${sha:0:8}")" "$(avail_ok "${_tip:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "unadjudicated finding on a superseded head blocks branch-wide -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=unadjudicated-earlier-round'; then pass; else
    fail "superseded-head unadjudicated must refuse with reason=unadjudicated-earlier-round: $LAST_CLEAR_OUT"; fi
if grepq "$LAST_CLEAR_OUT" -F 'codex-1'; then pass; else
    fail "the refusal must name the still-open finding id: $LAST_CLEAR_OUT"; fi
if marker_exists "$tmp"; then pass; else fail "superseded-head unadjudicated: marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
_r1="${sha:0:8}"
(cd "$tmp" && echo x >> f.txt && site_files && git commit -qam "round 2" && git push -q origin feat/x) >/dev/null 2>&1
_tip=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
write_marker "$tmp" "$_tip"
write_ledger "$tmp" \
    "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"r1-imp","severity":"imp","file":"a.sh","line":1,"verdict":""}' "$_r1")" \
    "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"r1-sug","severity":"sug","file":"a.sh","line":2,"verdict":""}' "$_r1")" \
    "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"r1-crit","severity":"crit","verdict":""}' "$_r1")" \
    "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"r1-escape","severity":"sug","fu_class":"escape","verdict":""}' "$_r1")" \
    "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"r2-fixed","severity":"sug","file":"a.sh","line":3,"verdict":"fixed"}' "${_tip:0:8}")" \
    "$(avail_ok "${_tip:0:8}")"
write_sweeps "$tmp" "SWEEP [r2-fixed@${_tip:0:8}] class=typo :: single-site search=git grep -n teh -- a.sh b.sh c.sh"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "earlier-round unadjudicated findings block even though tip is fully adjudicated -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=unadjudicated-earlier-round'; then pass; else
    fail "earlier-round unadjudicated must refuse with reason=unadjudicated-earlier-round: $LAST_CLEAR_OUT"; fi
if grepq "$LAST_CLEAR_OUT" -F 'r1-imp'; then pass; else
    fail "the refusal must name round-1 finding r1-imp: $LAST_CLEAR_OUT"; fi
if grepq "$LAST_CLEAR_OUT" -F 'r1-sug'; then pass; else
    fail "the refusal must name round-1 finding r1-sug: $LAST_CLEAR_OUT"; fi
if grepq "$LAST_CLEAR_OUT" -F "scripts/cr/review-round.sh defer --head $_tip --branch feat/x"; then pass; else
    fail "earlier-round suggestion refusal must give the tip defer command"; fi
if [ "$(grep -cF 'scripts/cr/review-round.sh defer --head' <<< "$LAST_CLEAR_OUT")" -eq 1 ]; then pass; else
    fail "Important, Critical and escape rows must get no defer command"; fi
if grepq "$LAST_CLEAR_OUT" -F 'ledger-append.sh amend --head' && ! grepq "$LAST_CLEAR_OUT" -F '<agreed-or-disproved>'; then pass; else
    fail "excluded rows must get guidance to record the actual verdict"; fi
if marker_exists "$tmp"; then pass; else fail "earlier-round unadjudicated: marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
_r1="$sha"
(cd "$tmp" && echo x >> f.txt && git commit -qam "round 2" && git push -q origin feat/x) >/dev/null 2>&1 || exit 1
_tip=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
write_marker "$tmp" "$_tip"
write_ledger "$tmp" \
    "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"codex-1","severity":"sug"}' "$_r1")" \
    "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"codex-2","severity":"sug"}' "$_r1")" \
    "$(avail_ok "${_tip:0:8}")"
mkdir -p "$tmp/.git/cr-review-rounds/feat"
printf '2\n' > "$tmp/.git/cr-review-rounds/feat/x.round"
cp "$SCRIPT_DIR/../lib/"{go-gate,load-dotenv,project-mode}.sh "$tmp/scripts/lib/" || exit 1
cp "$SCRIPT_DIR/"{known-findings.json,write-verdicts.sh} "$tmp/scripts/cr/" || exit 1
cat > "$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$1 $2" in
    'pr list') case "$*" in *'number,headRefOid'*) printf '6158 %s\n' "$(git rev-parse HEAD)";; *) echo 6158;; esac ;;
    'repo view') echo 'example/replay main' ;;
    'api repos/example/replay/contents/scripts/ci/ci-trust-paths.txt?ref=main') echo '^scripts/' ;;
    'api repos/example/replay/pulls/6158') printf '%s|1\n' "$(git rev-parse HEAD)" ;;
    'api repos/example/replay/pulls/6158/files') printf 'f.txt\t\n' ;;
    *) exit 1 ;;
esac
STUB
chmod +x "$tmp/bin/gh"
stub_check_ci "$tmp" 0
_defer_rc=0
_defer_out=$(cd "$tmp" && PATH="$tmp/bin:$PATH" GH="$tmp/bin/gh" TRACKER=local CR_DEFER_TO='' \
    bash "$tmp/scripts/cr/review-round.sh" defer --branch feat/x --head "$_tip" 2>&1) || _defer_rc=$?
if [ "$_defer_rc" -eq 0 ] && ! marker_exists "$tmp"; then pass; else
    fail "replay must defer at the tip and clear the marker (rc=$_defer_rc): $_defer_out"; fi
write_marker "$tmp" "$_tip"
run_clear "$tmp" 0 "replay clears again without a manual amend"
rm -rf "$tmp"

make_repo || exit 1
_r1="${sha:0:8}"
(cd "$tmp" && echo x >> f.txt && site_files && git commit -qam "round 2" && git push -q origin feat/x) >/dev/null 2>&1
_tip=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
write_marker "$tmp" "$_tip"
write_ledger "$tmp" \
    "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"r1-agreed","severity":"imp","file":"a.sh","line":1,"verdict":"agreed","fingerprint":"fp-r1"}' "$_r1")" \
    "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"r2-fixed","severity":"sug","file":"a.sh","line":3,"verdict":"fixed"}' "${_tip:0:8}")" \
    "$(avail_ok "${_tip:0:8}")"
write_sweeps "$tmp" "SWEEP [r1-agreed@$_r1] class=unquoted path :: sites=a.sh:1, b.sh:4" \
    "SWEEP [r2-fixed@${_tip:0:8}] class=typo :: single-site search=git grep -n typo -- a.sh b.sh c.sh"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
_ledger_before="$(cat "$tmp/.git/cr-critic-scores.jsonl")"
run_clear "$tmp" 0 "--dry-run with a promotable earlier-round row -> exit 0, gate 4c read only" --dry-run
if marker_exists "$tmp"; then pass; else fail "8f dry-run: marker must REMAIN"; fi
_ledger_after="$(cat "$tmp/.git/cr-critic-scores.jsonl")"
if [ "$_ledger_before" = "$_ledger_after" ]; then pass; else
    fail "8f dry-run must NEVER write to the shared ledger -- content changed: before=[$_ledger_before] after=[$_ledger_after]"; fi
rm -rf "$tmp"

sweep_fixture() {
    make_repo || exit 1
    _r1="${sha:0:8}"
    (cd "$tmp" && echo x >> f.txt && site_files && git commit -qam "round 2" && git push -q origin feat/x) >/dev/null 2>&1
    _tip=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
    write_marker "$tmp" "$_tip"
    write_ledger "$tmp" \
        "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"r1","severity":"imp","file":"a.sh","line":1,"verdict":"agreed","fingerprint":"fp-r1"}' "$_r1")" \
        "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"r2","severity":"sug","file":"a.sh","line":3,"verdict":"fixed"}' "${_tip:0:8}")" \
        "$(avail_ok "${_tip:0:8}")"
    stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
}

sweep_fixture
run_clear "$tmp" 14 "8g agreed-and-fixed findings with no variant-sweep record -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=missing-variant-sweep'; then pass; else
    fail "8g must refuse with reason=missing-variant-sweep: $LAST_CLEAR_OUT"; fi
if grepq "$LAST_CLEAR_OUT" -F "r1@$_r1" && grepq "$LAST_CLEAR_OUT" -F "r2@${_tip:0:8}"; then pass; else
    fail "8g must name every finding missing a sweep as <id>@<head>: $LAST_CLEAR_OUT"; fi
if marker_exists "$tmp"; then pass; else fail "8g: marker must REMAIN"; fi
if grepq "$LAST_CLEAR_OUT" -F 'names why that record failed' && grepq "$LAST_CLEAR_OUT" -F 'sites= form'; then pass; else
    fail "8g must teach the reason tag and the sites= fallback: $LAST_CLEAR_OUT"; fi
run_clear "$tmp" 14 "8h --dry-run also refuses a missing variant-sweep record" --dry-run
rm -rf "$tmp"

sweep_fixture
write_sweeps "$tmp" "SWEEP [r1@${sha:0:12}] class=unquoted path :: sites=a.sh:1, b.sh:4, c.sh:9" \
    "SWEEP [r2@$_tip] class=typo :: single-site search=git grep -n teh -- a.sh b.sh c.sh"
run_clear "$tmp" 0 "8i every agreed-and-fixed finding has a variant-sweep record -> exit 0"
if marker_exists "$tmp"; then fail "8i: marker should be GONE"; else pass; fi
rm -rf "$tmp"

sweep_fixture
write_sweeps "$tmp" "SWEEP [r1@${_tip:0:8}] class=unquoted path :: sites=a.sh:1, b.sh:4" \
    "SWEEP [r2@$_tip] class=typo :: single-site search=git grep -n teh -- a.sh b.sh c.sh"
run_clear "$tmp" 14 "8j variant-sweep record at a sha that is not the finding head -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F "r1@$_r1" && ! grepq "$LAST_CLEAR_OUT" -F "r2@${_tip:0:8}"; then pass; else
    fail "8j must name r1 only: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

sweep_fixture
write_sweeps "$tmp" "SWEEP [r1@$_r1] class=unquoted path :: sites=a.sh:1" \
    "SWEEP [r2@$_tip] class=typo :: single-site search=git grep -n teh -- a.sh b.sh c.sh"
run_clear "$tmp" 14 "8k a one-site sweep with no backing search is not a record -> exit 14"
rm -rf "$tmp"

sweep_fixture
append_ledger "$tmp" "8l defer r1" amend --head "$_r1" --id r1 --set verdict=deferred \
    --set deferred_to=ACME-9 --set fu_class=hardening --set fu_why=no-check --set class=new:sweep-fixture --set reason_code=polish --set reason="out of scope" --reason "deferred after review"
printf '{"kind":"finding","head":"%s","model":"codex","finding_id":"legacy","severity":"imp","file":"a.sh","line":5,"verdict":"agreed"}\n' "$_r1" >> "$tmp/.git/cr-critic-scores.jsonl"
write_sweeps "$tmp" "SWEEP [r2@$_tip] class=typo :: single-site search=git grep -n teh -- a.sh b.sh c.sh"
run_clear "$tmp" 0 "8l deferred-after-agreed and legacy unstamped rows need no sweep -> exit 0"
rm -rf "$tmp"

_r2_ok="SWEEP [r2@\$_tip] class=typo :: single-site search=git grep -n teh -- a.sh b.sh c.sh"
sweep_fixture
write_sweeps "$tmp" "SWEEP [r1@$_r1] class=unquoted path :: sites=a.sh:1, nope.sh:2" "${_r2_ok/\$_tip/$_tip}"
run_clear "$tmp" 14 "8m a sweep naming a site absent at the tip is not a record -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F "r1@$_r1" && grepq "$LAST_CLEAR_OUT" -F 'nope.sh'; then pass; else
    fail "8m must name r1 and the missing site: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"
sweep_fixture
write_sweeps "$tmp" "SWEEP [r1@$_r1] class=unquoted path :: sites=b.sh:4, c.sh:9" "${_r2_ok/\$_tip/$_tip}"
run_clear "$tmp" 14 "8n a sweep whose sites omit the finding's own file is not a record -> exit 14"
rm -rf "$tmp"
sweep_fixture
write_sweeps "$tmp" "SWEEP [r1@$_r1] class=unquoted path :: sites=a.sh:1, a.sh:1" "${_r2_ok/\$_tip/$_tip}"
run_clear "$tmp" 14 "8n-dup a sweep listing one path twice is not a multi-site record -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'sites-not-distinct'; then pass; else
    fail "8n-dup must name sites-not-distinct: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"
sweep_fixture
write_sweeps "$tmp" "SWEEP [r1@$_r1] class=unquoted path :: single-site search=looked everywhere, nothing else" "${_r2_ok/\$_tip/$_tip}"
run_clear "$tmp" 14 "8o a single-site search that is not a git grep is not a record -> exit 14"
rm -rf "$tmp"
sweep_fixture
write_sweeps "$tmp" "SWEEP [r1@$_r1] class=unquoted path :: single-site search=git grep -n -F \"echo b\" -- b.sh c.sh" "${_r2_ok/\$_tip/$_tip}"
run_clear "$tmp" 14 "8p a single-site search that hits another file at the tip -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'b.sh'; then pass; else fail "8p must name the other site the search hit: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"
sweep_fixture
write_sweeps "$tmp" "SWEEP [r1@$_r1] class=unquoted path :: single-site search=git grep -n -F 'echo a' -- a.sh b.sh c.sh" "${_r2_ok/\$_tip/$_tip}"
run_clear "$tmp" 0 "8p a single-site search whose only hit is the finding's own file clears -> exit 0"
rm -rf "$tmp"
sweep_fixture
write_sweeps "$tmp" "SWEEP [r1@$_r1] class=unquoted path :: single-site search=git grep -n -F echo -- a.sh" "${_r2_ok/\$_tip/$_tip}"
run_clear "$tmp" 14 "8p-scope a search scoped to the finding's file alone is not a sweep -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'search-scope-single-file'; then pass; else
    fail "8p-scope must name search-scope-single-file: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"
sweep_fixture
printf '#!/bin/sh\ntouch "%s/pager.ran"\n' "$tmp" > "$tmp/pager.sh"; chmod +x "$tmp/pager.sh"
(cd "$tmp" && git grep -q --open-files-in-pager=./pager.sh -e echo -- a.sh) >/dev/null 2>&1
if [ -e "$tmp/pager.ran" ]; then pass; else fail "8q control: the pager canary must fire when git runs the option directly"; fi
rm -f "$tmp/pager.ran"
write_sweeps "$tmp" "SWEEP [r1@$_r1] class=unquoted path :: single-site search=git grep --open-files-in-pager=./pager.sh -e echo -- a.sh" "${_r2_ok/\$_tip/$_tip}"
run_clear "$tmp" 14 "8q a search carrying a program-running option is not a record -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'search-option-refused:--open-files-in-pager=./pager.sh'; then pass; else
    fail "8q must name search-option-refused for the long option: $LAST_CLEAR_OUT"; fi
if [ -e "$tmp/pager.ran" ] || [ -e "$tmp/a.sh.ran" ] || [ -e "$tmp/echo" ]; then fail "8q the refused search must never run"; else pass; fi
rm -rf "$tmp"
sweep_fixture
printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"r3","severity":"sug","file":"a.sh","line":7,"verdict":"Agreed"}\n' "${_tip:0:8}" >> "$tmp/.git/cr-critic-scores.jsonl"
write_sweeps "$tmp" "SWEEP [r1@$_r1] class=unquoted path :: sites=a.sh:1, b.sh:4" "${_r2_ok/\$_tip/$_tip}"
run_clear "$tmp" 14 "8r a raw verdict spelled Agreed still needs a variant-sweep record -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F "r3@${_tip:0:8}"; then pass; else fail "8r must name r3: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"
sweep_fixture
mkdir -p "$tmp/.git/cr-class-sweeps/feat/x"
run_clear "$tmp" 14 "8s an unreadable variant-sweep record refuses -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'reason=variant-sweep-unreadable' && grepq "$LAST_CLEAR_OUT" -F 'cr-class-sweeps/feat/x' \
    && ! grepq "$LAST_CLEAR_OUT" -F 'reason=ledger-unreadable'; then pass; else
    fail "8s must audit variant-sweep-unreadable naming the sweep path: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"
sweep_fixture
printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"r1","severity":"imp","file":"a.sh","line":1,"verdict":"disproved"}\n' "$sha" >> "$tmp/.git/cr-critic-scores.jsonl"
write_sweeps "$tmp" "${_r2_ok/\$_tip/$_tip}"
run_clear "$tmp" 0 "8t a later full-head row supersedes the abbreviated-head agreed row -> exit 0"
rm -rf "$tmp"
sweep_fixture
_uf=$(printf '\303\274.sh')
(cd "$tmp" && printf 'echo u\n' > "$_uf" && git add "$_uf" && git commit -qm "round 3" && git push -q origin feat/x) >/dev/null 2>&1
_tip=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
write_marker "$tmp" "$_tip"
write_ledger "$tmp" \
    "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"r1","severity":"sug","file":"%s","line":1,"verdict":"fixed"}' "${_tip:0:8}" "$_uf")" \
    "$(avail_ok "${_tip:0:8}")"
write_sweeps "$tmp" "SWEEP [r1@${_tip:0:8}] class=quoted path :: single-site search=git grep -n -F 'echo u' -- $_uf b.sh c.sh"
run_clear "$tmp" 0 "8u a search whose only hit is a non-ASCII finding file clears -> exit 0"
if grepq "$LAST_CLEAR_OUT" -F 'search-hits-other-site'; then fail "8u must not report the quoted finding path as another site: $LAST_CLEAR_OUT"; else pass; fi
rm -rf "$tmp"
sweep_fixture
write_sweeps "$tmp" "SWEEP [r1@$_r1] class=unquoted path :: sites=a.sh:1, scripts/cr" "${_r2_ok/\$_tip/$_tip}"
run_clear "$tmp" 14 "8v a sweep naming a directory as a site is not a record -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'site-not-a-file:scripts/cr'; then pass; else
    fail "8v must name site-not-a-file:scripts/cr: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"
sweep_fixture
printf '{"kind":"finding","head":"%sffffff","branch":"feat/x","model":"codex","finding_id":"r1","severity":"imp","file":"a.sh","line":1,"verdict":"disproved"}\n' "$_r1" >> "$tmp/.git/cr-critic-scores.jsonl"
write_sweeps "$tmp" "${_r2_ok/\$_tip/$_tip}"
run_clear "$tmp" 14 "8w a disproved row at a fabricated extension of the head does not supersede r1 -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F "r1@$_r1"; then pass; else fail "8w must name r1: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"
sweep_fixture
printf 'SWEEP [r1@%s] class=unquoted path :: sites=a.sh:1, nope.sh:2\n' "$_r1" > "$tmp/cand.txt"
run_clear "$tmp" 14 "8x --check-sweeps refuses a record the gate would refuse" --check-sweeps "$tmp/cand.txt"
if grepq "$LAST_CLEAR_OUT" -F 'site-not-at-tip:nope.sh'; then pass; else fail "8x must name the fault: $LAST_CLEAR_OUT"; fi
printf 'SWEEP [r1@%s] class=unquoted path :: sites=a.sh:1, b.sh:4\n' "$_r1" > "$tmp/cand.txt"
run_clear "$tmp" 0 "8x --check-sweeps accepts a record the gate would accept" --check-sweeps "$tmp/cand.txt"
if marker_exists "$tmp"; then pass; else fail "8x --check-sweeps must leave the marker alone"; fi
rm -rf "$tmp"

sweep_fixture
printf '{"kind":"finding","head":"deadbeef0","branch":"feat/x","model":"codex","finding_id":"r9","severity":"imp","file":"a.sh","line":1,"verdict":"agreed"}\n' >> "$tmp/.git/cr-critic-scores.jsonl"
printf '{"kind":"finding","head":"deadbeef0ff","branch":"feat/x","model":"codex","finding_id":"r9","severity":"imp","file":"a.sh","line":1,"verdict":"disproved"}\n' >> "$tmp/.git/cr-critic-scores.jsonl"
write_sweeps "$tmp" "SWEEP [r1@$_r1] class=unquoted path :: sites=a.sh:1, b.sh:4" "${_r2_ok/\$_tip/$_tip}"
run_clear "$tmp" 14 "8y a disproved row at one unresolvable head does not supersede an agreed row at another -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F "r9@deadbeef0(agreed)"; then pass; else fail "8y must name r9@deadbeef0: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"
sweep_fixture
printf '{"kind":"finding","head":"deadbeef0","branch":"feat/x","model":"codex","finding_id":"r9","severity":"imp","file":"a.sh","line":1,"verdict":"fixed"}\n' >> "$tmp/.git/cr-critic-scores.jsonl"
write_sweeps "$tmp" "SWEEP [r1@$_r1] class=unquoted path :: sites=a.sh:1, b.sh:4" "${_r2_ok/\$_tip/$_tip}" \
    "SWEEP [r9@deadbeef0] class=gone :: sites=a.sh:1, c.sh:9"
run_clear "$tmp" 0 "8y-gc a fixed row at a garbage-collected head is cleared by a record naming it -> exit 0"
rm -rf "$tmp"
sweep_fixture
(cd "$tmp" && ln -s a.sh link.sh && printf 'echo run\n' > run.sh && chmod +x run.sh && git add link.sh run.sh \
    && git commit -qm "round 3" && git push -q origin feat/x) >/dev/null 2>&1
_tip=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
write_marker "$tmp" "$_tip"
write_ledger "$tmp" \
    "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"r1","severity":"sug","file":"a.sh","line":1,"verdict":"fixed"}' "${_tip:0:8}")" \
    "$(avail_ok "${_tip:0:8}")"
write_sweeps "$tmp" "SWEEP [r1@${_tip:0:8}] class=linked :: sites=a.sh:1, link.sh"
run_clear "$tmp" 14 "8z a sweep naming a symlink as a site is not a record -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'site-not-a-file:link.sh'; then pass; else
    fail "8z must name site-not-a-file:link.sh: $LAST_CLEAR_OUT"; fi
write_sweeps "$tmp" "SWEEP [r1@${_tip:0:8}] class=linked :: sites=a.sh:1, run.sh:1"
run_clear "$tmp" 0 "8z a sweep naming an executable regular file as a site clears -> exit 0"
rm -rf "$tmp"
sweep_fixture
(cd "$tmp" && git checkout -q --detach && git branch -q -D feat/x) >/dev/null 2>&1
if git -C "$tmp" show-ref --verify --quiet refs/heads/feat/x; then
    fail "8z-head setup: refs/heads/feat/x still exists, the HEAD fallback is not exercised"; else pass; fi
printf 'SWEEP [r1@%s] class=unquoted path :: sites=a.sh:1, nope.sh:2\n' "$_r1" > "$tmp/cand.txt"
run_clear "$tmp" 14 "8z-head --check-sweeps with no branch ref judges against HEAD: absent site refused" --check-sweeps "$tmp/cand.txt" feat/x
printf 'SWEEP [r1@%s] class=unquoted path :: sites=a.sh:1, b.sh:4\n' "$_r1" > "$tmp/cand.txt"
run_clear "$tmp" 0 "8z-head --check-sweeps with no branch ref judges against HEAD: present sites accepted" --check-sweeps "$tmp/cand.txt" feat/x
rm -rf "$tmp"
sweep_fixture
(cd "$tmp" && mkdir -p sub && ln -s a.sh l.sh && printf "echo n\n" > sub/l.sh && cp a.sh sub/a.sh && git add l.sh sub/l.sh sub/a.sh \
    && git commit -qm "round 3" && git push -q origin feat/x) >/dev/null 2>&1
printf 'SWEEP [r1@%s] class=unquoted path :: sites=a.sh:1, sub/l.sh:1\n' "$_r1" > "$tmp/cand.txt"
rc=0; out=$(cd "$tmp/sub" && PATH="$tmp/bin:$PATH" bash "$tmp/scripts/cr/clear-review-marker.sh" --check-sweeps "$tmp/cand.txt" feat/x 2>&1) || rc=$?
if [ "$rc" -eq 0 ]; then pass; else fail "8z-sub nested regular site from a subdir must be accepted (rc=$rc): $out"; fi
printf 'SWEEP [r1@%s] class=unquoted path :: sites=a.sh:1, l.sh:1\n' "$_r1" > "$tmp/cand.txt"
rc=0; out=$(cd "$tmp/sub" && PATH="$tmp/bin:$PATH" bash "$tmp/scripts/cr/clear-review-marker.sh" --check-sweeps "$tmp/cand.txt" feat/x 2>&1) || rc=$?
if [ "$rc" -eq 14 ] && grep -qF 'site-not-a-file:l.sh' <<<"$out"; then pass; else
    fail "8z-sub a root symlink shadowed by sub/l.sh must be refused from a subdir (rc=$rc): $out"; fi
rm -rf "$tmp"
sweep_fixture
(cd "$tmp" && mkdir -p sub && cp a.sh sub/a.sh && git add sub/a.sh \
    && git commit -qm "round 3" && git push -q origin feat/x) >/dev/null 2>&1
printf "SWEEP [r1@%s] class=typo :: single-site search=git grep -n -F 'echo a' -- a.sh b.sh c.sh\n" "$_r1" > "$tmp/cand.txt"
rc=0; out=$(cd "$tmp/sub" && PATH="$tmp/bin:$PATH" bash "$tmp/scripts/cr/clear-review-marker.sh" --check-sweeps "$tmp/cand.txt" feat/x 2>&1) || rc=$?
if [ "$rc" -eq 0 ]; then pass; else fail "8z-grep a root-scoped search must clear from a subdir (rc=$rc): $out"; fi
rm -rf "$tmp"
sweep_fixture
_long=$(printf 'a%.0s' $(seq 1 300))
printf "SWEEP [r1@%s] class=typo :: single-site search=git grep -n -P -e 'echo a|%s' -- a.sh b.sh c.sh\n" "$_r1" "$_long" > "$tmp/cand.txt"
run_clear "$tmp" 14 "8z-cost an over-long -P pattern is refused -> exit 14" --check-sweeps "$tmp/cand.txt" feat/x
if grepq "$LAST_CLEAR_OUT" -F 'search-pattern-too-costly'; then pass; else
    fail "8z-cost must name search-pattern-too-costly: $LAST_CLEAR_OUT"; fi
printf "SWEEP [r1@%s] class=typo :: single-site search=git grep -n -P -e 'echo a' -- a.sh b.sh c.sh\n" "$_r1" > "$tmp/cand.txt"
run_clear "$tmp" 0 "8z-cost a short -P pattern still clears -> exit 0" --check-sweeps "$tmp/cand.txt" feat/x
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" \
    "$(printf '{"kind":"finding","head":"acme-8519-spec","branch":"feat/x","model":"codex","finding_id":"codex-1","severity":"imp","file":"","line":0,"artifact":"spec","verdict":"fixed"}')" \
    "$(printf '{"kind":"finding","head":"acme-8519-plan","branch":"feat/x","model":"claude","finding_id":"claude-18","severity":"imp","file":"","line":0,"artifact":"plan","verdict":"fixed"}')" \
    "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "8aa fixed spec and plan rows at non-commit heads need no variant-sweep record -> exit 0"
if marker_exists "$tmp"; then fail "8aa: marker should be GONE"; else pass; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" \
    "$(printf '{"kind":"finding","head":"acme-8519-spec","branch":"feat/x","model":"codex","finding_id":"codex-1","severity":"imp","file":"","line":0,"artifact":"spec","verdict":"agreed"}')" \
    "$(printf '{"kind":"finding","head":"acme-8519-plan","branch":"feat/x","model":"claude","finding_id":"claude-18","severity":"imp","file":"","line":0,"artifact":"plan","verdict":"agreed"}')" \
    "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "8aa-agreed agreed spec and plan rows at non-commit heads clear the sweep gate and gate 4c -> exit 0"
if marker_exists "$tmp"; then fail "8aa-agreed: marker should be GONE"; else pass; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" \
    "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"coderabbit-outside","finding_id":"cr-drift-0123456789ab","severity":"sug","file":"(review body)","line":0,"verdict":"fixed"}' "$sha")" \
    "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "8ae a cr-drift row on (review body) needs no variant-sweep record -> exit 0"
if marker_exists "$tmp"; then fail "8ae: marker should be GONE"; else pass; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" \
    "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"d9","severity":"sug","file":"(review body)","line":0,"verdict":"fixed"}' "$sha")" \
    "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "8ae-control a non-drift (review body) row with no sweep is still refused -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=missing-variant-sweep'; then pass; else
    fail "8ae-control must refuse missing-variant-sweep: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" \
    "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"coderabbit-outside","finding_id":"cr-drift-0123456789ab","severity":"sug","file":"a.sh","line":1,"verdict":"fixed"}' "$sha")" \
    "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "8ae-control-id a cr-drift id on a real file with no sweep is still refused -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=missing-variant-sweep'; then pass; else
    fail "8ae-control-id must refuse missing-variant-sweep: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

sweep_fixture
write_ledger "$tmp" \
    "$(printf '{"kind":"finding","head":"acme-8519-spec","branch":"feat/x","model":"codex","finding_id":"codex-1","severity":"imp","file":"","line":0,"artifact":"spec","verdict":"agreed"}')" \
    "$(printf '{"kind":"finding","head":"acme-8519-plan","branch":"feat/x","model":"claude","finding_id":"claude-18","severity":"imp","file":"","line":0,"artifact":"plan","verdict":"agreed"}')" \
    "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"d1","severity":"imp","file":"a.sh","line":1,"verdict":"agreed"}' "$_r1")" \
    "$(avail_ok "${_tip:0:8}")"
write_sweeps "$tmp" "SWEEP [d1@$_r1] class=unquoted path :: sites=a.sh:1, b.sh:4"
run_clear "$tmp" 14 "8aa-diff an agreed diff finding at a superseded head is still held -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=unadjudicated-earlier-round' && grepq "$LAST_CLEAR_OUT" -F "still-open d1@$_r1"; then pass; else
    fail "8aa-diff must refuse with reason=unadjudicated-earlier-round naming d1@$_r1: $LAST_CLEAR_OUT"; fi
if grepq "$LAST_CLEAR_OUT" -F 'still-open codex-1' || grepq "$LAST_CLEAR_OUT" -F 'still-open claude-18'; then
    fail "8aa-diff must not hold the spec or plan rows: $LAST_CLEAR_OUT"; else pass; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" \
    "$(printf '{"kind":"finding","head":"acme-8519-spec","branch":"feat/x","model":"codex","finding_id":"d2","severity":"imp","file":"a.sh","line":1,"verdict":"agreed"}')" \
    "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "8aa-diff-nonhex an agreed diff row at a non-commit head is refused -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=missing-variant-sweep'; then pass; else
    fail "8aa-diff-nonhex must stop at the sweep gate: $LAST_CLEAR_OUT"; fi
_nh_rc=0
_nh_out=$(cd "$tmp" && bash "$tmp/scripts/cr/review-round.sh" promote --branch feat/x --head "$sha" 2>&1) || _nh_rc=$?
if [ "$_nh_rc" -eq 3 ] && grepq "$_nh_out" -F 'still-open d2@acme-851'; then pass; else
    fail "8aa-diff-nonhex promote must hold d2@acme-8519-spec (rc=$_nh_rc): $_nh_out"; fi
rm -rf "$tmp"

sweep_fixture
write_ledger "$tmp" \
    "$(printf '{"kind":"finding","head":"%s-spec","branch":"feat/x","model":"codex","finding_id":"d3","severity":"imp","file":"a.sh","line":1,"verdict":"agreed"}' "$_r1")" \
    "$(avail_ok "${_tip:0:8}")"
write_sweeps "$tmp" "SWEEP [d3@$_r1] class=unquoted path :: sites=a.sh:1, b.sh:4"
run_clear "$tmp" 14 "8aa-diff-prefix an agreed diff row past the sweep gate at a non-commit head stays open -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=unadjudicated-earlier-round' && grepq "$LAST_CLEAR_OUT" -F "still-open d3@$_r1"; then pass; else
    fail "8aa-diff-prefix must refuse with reason=unadjudicated-earlier-round naming d3: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

sweep_fixture
write_ledger "$tmp" \
    "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"s1","severity":"imp","file":"a.sh","line":1,"artifact":"spec","verdict":"agreed"}' "$_r1")" \
    "$(avail_ok "${_tip:0:8}")"
write_sweeps "$tmp" "SWEEP [s1@$_r1] class=unquoted path :: sites=a.sh:1, b.sh:4"
run_clear "$tmp" 14 "8aa-commit an agreed spec row at a commit head stays open -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=unadjudicated-earlier-round' && grepq "$LAST_CLEAR_OUT" -F "still-open s1@$_r1"; then pass; else
    fail "8aa-commit must refuse with reason=unadjudicated-earlier-round naming s1@$_r1: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

sweep_fixture
write_ledger "$tmp" \
    "$(printf '{"kind":"finding","head":"acme-8519-spec","branch":"feat/x","model":"codex","finding_id":"s2","severity":"sug","file":"a.sh","line":1,"artifact":"spec","verdict":"agreed"}')" \
    "$(avail_ok "${_tip:0:8}")"
append_ledger "$tmp" "8aa-rekey re-key the spec row" amend --head acme-8519-spec --id s2 --artifact spec --set "head=$_r1" --reason "the finding is about this commit"
write_sweeps "$tmp" "SWEEP [s2@$_r1] class=unquoted path :: sites=a.sh:1, b.sh:4"
run_clear "$tmp" 14 "8aa-rekey a spec row re-keyed onto a commit stays open -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=unadjudicated-earlier-round' && grepq "$LAST_CLEAR_OUT" -F 'still-open s2@acme-851'; then pass; else
    fail "8aa-rekey must refuse with reason=unadjudicated-earlier-round naming s2: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" \
    "$(printf '{"kind":"finding","head":"acme-8519-spec","branch":"feat/x","model":"codex","finding_id":"codex-1","severity":"imp","file":"","line":0,"artifact":"spec","verdict":""}')" \
    "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "8aa-empty an undecided spec row at a non-commit head stays open -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=unadjudicated-earlier-round'; then pass; else
    fail "8aa-empty must refuse with reason=unadjudicated-earlier-round: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" \
    "$(printf '{"kind":"finding","head":"","branch":"feat/x","model":"codex","finding_id":"codex-1","severity":"imp","file":"","line":0,"artifact":"spec","verdict":"agreed"}')" \
    "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "8aa-nohead an agreed spec row with no head stays refused -> exit 14"
if marker_exists "$tmp"; then pass; else fail "8aa-nohead: marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" \
    "$(printf '{"kind":"finding","head":"acme-8519-spec","branch":"feat/x","model":"codex","finding_id":"codex-1","severity":"imp","file":"","line":0,"artifact":"spec","verdict":"agreed"}')" \
    "$(printf '{"kind":"finding","head":"acme-8519-plan","branch":"feat/x","model":"claude","finding_id":"claude-18","severity":"imp","file":"","line":0,"artifact":"plan","verdict":"agreed"}')" \
    "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"d1","severity":"sug","file":"a.sh","line":1,"verdict":"agreed"}' "${sha:0:8}")" \
    "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "8ab an agreed diff finding with no sweep record is still refused beside spec and plan rows -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=missing-variant-sweep' && grepq "$LAST_CLEAR_OUT" -F "d1@${sha:0:8}"; then pass; else
    fail "8ab must refuse missing-variant-sweep naming d1@${sha:0:8}: $LAST_CLEAR_OUT"; fi
if grepq "$LAST_CLEAR_OUT" -F 'acme-8519-spec' || grepq "$LAST_CLEAR_OUT" -F 'acme-8519-plan'; then
    fail "8ab must not name the spec or plan rows: $LAST_CLEAR_OUT"; else pass; fi
if marker_exists "$tmp"; then pass; else fail "8ab: marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" \
    "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"d2","severity":"sug","file":"a.sh","line":1,"artifact":"Diff","verdict":"fixed"}' "${sha:0:8}")" \
    "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "8ac a fixed row with artifact Diff and no sweep record is refused -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=missing-variant-sweep' && grepq "$LAST_CLEAR_OUT" -F "d2@${sha:0:8}"; then pass; else
    fail "8ac must refuse missing-variant-sweep naming d2@${sha:0:8}: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" \
    "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"s1","severity":"sug","file":"a.sh","line":1,"artifact":"spec","verdict":"fixed"}' "${sha:0:8}")" \
    "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "8ad a fixed spec row at a commit head and no sweep record is refused -> exit 14"
if grepq "$LAST_CLEAR_OUT" -F 'REFUSED reason=missing-variant-sweep' && grepq "$LAST_CLEAR_OUT" -F "s1@${sha:0:8}"; then pass; else
    fail "8ad must refuse missing-variant-sweep naming s1@${sha:0:8}: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

export CR_REQUIRE_CROSS_MODEL=1

export CR_FLOOR_FALLBACK=claude-only
make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "${sha:0:8}")" "$(avail_reason "${sha:0:8}" codex unavailable quota)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "5a CR_FLOOR_FALLBACK=claude-only + codex quota-exhausted + claude ok -> exit 0"
if marker_exists "$tmp"; then fail "5a floor-fallback accepted: marker should be GONE"; else pass; fi
if grepq "$LAST_CLEAR_OUT" 'FLOOR-FALLBACK\|claude-only'; then pass; else
    fail "5a floor-fallback acceptance must be named in the output"
fi
rm -rf "$tmp"
unset CR_FLOOR_FALLBACK

make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "${sha:0:8}")" "$(avail_reason "${sha:0:8}" codex unavailable quota)"
run_clear "$tmp" 14 "5b same ledger, CR_FLOOR_FALLBACK unset -> exit 14"
if marker_exists "$tmp"; then pass; else fail "5b fallback unset: marker must REMAIN"; fi
rm -rf "$tmp"

export CR_FLOOR_FALLBACK=claude-only
make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "${sha:0:8}")" "$(avail_reason "${sha:0:8}" codex unavailable)"
run_clear "$tmp" 14 "5c codex unavailable with no reason + knob set -> exit 14"
if marker_exists "$tmp"; then pass; else fail "5c no-reason unavailable: marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "${sha:0:8}")" "$(avail_reason "${sha:0:8}" codex unavailable timeout)"
run_clear "$tmp" 14 "5d codex unavailable reason=timeout + knob set -> exit 14"
if marker_exists "$tmp"; then pass; else fail "5d reason=timeout: marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "${sha:0:8}")" \
    "$(avail_reason "${sha:0:8}" codex unavailable quota)" \
    "$(avail_reason "${sha:0:8}" glm unavailable config)"
run_clear "$tmp" 14 "5e one exhausted + one config-broken non-Claude lane + knob set -> exit 14"
if marker_exists "$tmp"; then pass; else fail "5e mixed exhaustion: marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "${sha:0:8}")"
run_clear "$tmp" 14 "5f claude-only, zero non-Claude avail rows + knob set -> exit 14 (silence != exhaustion)"
if marker_exists "$tmp"; then pass; else fail "5f silence: marker must REMAIN"; fi
if grepq "$LAST_CLEAR_OUT" 'FLOOR-FALLBACK'; then
    fail "5f must NOT report a floor-fallback acceptance — no lane ever ran"
else
    pass
fi
if grepq "$LAST_CLEAR_OUT" 'no non-Claude'; then pass; else
    fail "5f must print the ordinary no-cross-model refusal message"
fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "${sha:0:8}")" \
    "$(avail_reason "${sha:0:8}" codex unavailable quota)" \
    "$(avail_reason "${sha:0:8}" codex unavailable config)"
run_clear "$tmp" 14 "5g last-write-wins: unavailable(quota) then unavailable(config) -> exit 14"
if marker_exists "$tmp"; then pass; else fail "5g last-write-wins: marker must REMAIN"; fi
rm -rf "$tmp"

export CR_FLOOR_FALLBACK=claude-only
make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "${sha:0:8}")" \
    "$(avail_reason "${sha:0:8}" codex unavailable quota)" \
    "$(avail_reason "${sha:0:8}" glm unavailable tier-excluded)"
run_clear "$tmp" 14 "5h one exhausted + one deselected (reason=tier-excluded) non-Claude lane + knob set -> exit 14"
if marker_exists "$tmp"; then pass; else fail "5h deselected-but-available lane: marker must REMAIN"; fi
rm -rf "$tmp"
unset CR_FLOOR_FALLBACK

export CR_FLOOR_FALLBACK=claude-only
make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "${sha:0:8}")" \
    "$(avail_reason "${sha:0:8}" codex unavailable quota)" \
    "$(avail_reason "${sha:0:8}" glm unavailable keep-one-skipped)"
run_clear "$tmp" 14 "5i one exhausted + one deselected (reason=keep-one-skipped) non-Claude lane + knob set -> exit 14"
if marker_exists "$tmp"; then pass; else fail "5i deselected-but-available lane: marker must REMAIN"; fi
rm -rf "$tmp"
unset CR_FLOOR_FALLBACK

export CR_FLOOR_FALLBACK=claude-only
make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "${sha:0:8}")" "$(avail_reason "${sha:0:8}" codex unavailable quota-long)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "5j reason=quota-long (codex usage-limit bucket) + claude ok -> exit 0"
if marker_exists "$tmp"; then fail "5j floor-fallback accepted: marker should be GONE"; else pass; fi
rm -rf "$tmp"
unset CR_FLOOR_FALLBACK

export CR_FLOOR_FALLBACK=claude-only

for _r in auth http-4xx http-5xx malformed-output empty-response config generic-rc-1; do
    make_repo || exit 1
    write_marker "$tmp" "$sha"
    write_floor_artifact "$tmp" "$sha"
    write_ledger "$tmp" "$(avail_ok_floor "$sha")" "$(avail_reason "$sha" codex unavailable "$_r")"
    run_clear "$tmp" 14 "5k codex unavailable reason=$_r + claude ok + floor on + knob set -> exit 14"
    if marker_exists "$tmp"; then pass; else fail "5k reason=$_r: marker must REMAIN"; fi
    if grepq "$LAST_CLEAR_OUT" 'FLOOR-FALLBACK'; then
        fail "5k reason=$_r must NOT report a floor-fallback acceptance"
    else
        pass
    fi
    rm -rf "$tmp"
done
unset _r

make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "$sha")" \
    "$(printf '{"kind":"avail","ts":"2026-09-19T00:50:19Z","branch":"feat/x","head":"%s","model":"codex","status":"unavailable","artifact":"diff","perspective":"off","reason":"quota-5h","detail":"ChatGPT or Codex Subscription rate-limited every one of 3 attempts: HTTP 429: The usage limit has been reached"}' "$sha")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "5l real codex quota-5h row (full head + detail) + claude ok + floor on + knob set -> exit 0"
if marker_exists "$tmp"; then fail "5l real-shape floor-fallback accepted: marker should be GONE"; else pass; fi
if grepq "$LAST_CLEAR_OUT" -F "FLOOR-FALLBACK branch=feat/x sha=$sha reason=claude-only-floor-accepted exhausted=codex(reason=quota-5h)"; then pass; else
    fail "5l audit line must name the full head and the exhausted lane: $LAST_CLEAR_OUT"
fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "$sha")" \
    "$(avail_reason "0000000000000000000000000000000000000000" codex unavailable quota-5h)"
run_clear "$tmp" 14 "5m quota-5h row at a DIFFERENT head + claude ok at tip + knob set -> exit 14"
if marker_exists "$tmp"; then pass; else fail "5m other-head exhaustion: marker must REMAIN"; fi
if grepq "$LAST_CLEAR_OUT" 'FLOOR-FALLBACK'; then
    fail "5m must NOT accept another head's exhaustion row"
else
    pass
fi
rm -rf "$tmp"
unset CR_FLOOR_FALLBACK

export CR_FLOOR_FALLBACK=claude-only

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_claude "$sha")" "$(avail_reason "$sha" codex unavailable quota-5h)"
run_clear "$tmp" 14 "5n plain claude self-review row + codex quota-5h + knob set -> exit 14 (not the context-free floor)"
if marker_exists "$tmp"; then pass; else fail "5n session-written claude row: marker must REMAIN"; fi
if grepq "$LAST_CLEAR_OUT" 'claude-floor-review.sh'; then pass; else
    fail "5n refusal must point at the floor reviewer script: $LAST_CLEAR_OUT"
fi
rm -rf "$tmp"

unset CR_FLOOR_FALLBACK
make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "$sha")"
run_clear "$tmp" 14 "5o claude-floor ok row alone + cross-model required + knob unset -> exit 14"
if marker_exists "$tmp"; then pass; else fail "5o claude-floor counted as cross-model: marker must REMAIN"; fi
rm -rf "$tmp"
export CR_FLOOR_FALLBACK=claude-only

make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "$sha")" \
    "$(avail_reason "$sha" coderabbit unavailable rate-limit)" \
    "$(avail_reason "$sha" codex unavailable quota-5h)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "5p coderabbit rate-limit + codex quota-5h + claude-floor -> exit 0"
if marker_exists "$tmp"; then fail "5p floor accepted: marker should be GONE"; else pass; fi
if grepq "$LAST_CLEAR_OUT" -F 'exhausted=coderabbit(reason=rate-limit) codex(reason=quota-5h)'; then pass; else
    fail "5p audit must name both unlocking lanes: $LAST_CLEAR_OUT"
fi
if grepq "$LAST_CLEAR_OUT" -F 'same_model=1 context_free=1'; then pass; else
    fail "5p audit must record same-model + context-free: $LAST_CLEAR_OUT"
fi
if grepq "$LAST_CLEAR_OUT" 'NOT cross-model'; then pass; else
    fail "5p operator message must say the floor is not cross-model coverage: $LAST_CLEAR_OUT"
fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "$sha")" \
    "$(avail_reason "$sha" coderabbit unavailable rate-limit)" \
    "$(avail_reason "$sha" codex unavailable quota-5h)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
stub_alert_sink "$tmp" 0
run_clear "$tmp" 0 "5p-alert floor clear -> exit 0"
if [ "$(alert_count "$tmp")" = 1 ]; then pass; else fail "5p-alert floor clear must send exactly one alert (got $(alert_count "$tmp"))"; fi
alert_line=$(cat "$tmp/alert.log" 2>/dev/null || true)
if grepq "$alert_line" -F '12345|' && grepq "$alert_line" -F 'feat/x' && grepq "$alert_line" -F "${sha:0:12}" \
        && grepq "$alert_line" -F 'coderabbit(reason=rate-limit)' && grepq "$alert_line" -F 'codex(reason=quota-5h)'; then pass; else
    fail "5p-alert alert must go to the operator and name branch, head and exhausted lanes: $alert_line"
fi
if [ "$(cat "$tmp/alert.kind" 2>/dev/null)" = claude-only-clear ]; then pass; else
    fail "5p-alert alert must pass its kind claude-only-clear to the sender: $(cat "$tmp/alert.kind" 2>/dev/null)"
fi
write_marker "$tmp" "$sha"
run_clear "$tmp" 0 "5p-alert second floor clear at the same head -> exit 0"
if [ "$(alert_count "$tmp")" = 1 ]; then pass; else fail "5p-alert second clear at the same head must not re-alert (got $(alert_count "$tmp"))"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_claude "${sha:0:8}")" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
stub_alert_sink "$tmp" 0
run_clear "$tmp" 0 "5p-alert-cross cross-model clear -> exit 0"
if [ "$(alert_count "$tmp")" = 0 ]; then pass; else fail "5p-alert-cross a cross-model clear must send no alert (got $(alert_count "$tmp"))"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "$sha")" \
    "$(avail_reason "$sha" coderabbit unavailable rate-limit)" \
    "$(avail_reason "$sha" codex unavailable quota-5h)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
stub_alert_sink "$tmp" 1
run_clear "$tmp" 0 "5p-alert-fail failed send -> exit 0 unchanged"
if marker_exists "$tmp"; then fail "5p-alert-fail the clear must still happen"; else pass; fi
if grepq "$LAST_CLEAR_OUT" -F 'FLOOR-ALERT-FAILED'; then pass; else fail "5p-alert-fail the failure must be logged: $LAST_CLEAR_OUT"; fi
if grepq "$(cat "$tmp/.git/clear-cr-marker.log")" -F 'FLOOR-ALERT-FAILED'; then pass; else fail "5p-alert-fail the failure must reach the clear log"; fi
write_marker "$tmp" "$sha"
stub_alert_sink "$tmp" 0
run_clear "$tmp" 0 "5p-alert-fail retry with a working sender -> exit 0"
if [ "$(alert_count "$tmp")" = 2 ]; then pass; else fail "5p-alert-fail a failed send must not consume the once-per-head slot (got $(alert_count "$tmp") lines)"; fi
rm -rf "$tmp"
export MERGE_BLOCK_ALERT_CMD=true

make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "$sha")" \
    "$(avail_reason "$sha" coderabbit unavailable vacuous)" \
    "$(avail_reason "$sha" codex unavailable quota-long)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "5q coderabbit vacuous + codex quota-long + claude-floor -> exit 0"
if grepq "$LAST_CLEAR_OUT" -F 'coderabbit(reason=vacuous)'; then pass; else
    fail "5q audit must name the vacuous coderabbit lane: $LAST_CLEAR_OUT"
fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "$sha")" "$(avail_reason "$sha" codex unavailable vacuous)"
run_clear "$tmp" 14 "5r codex reason=vacuous + claude-floor -> exit 14 (vacuous is coderabbit-only)"
if marker_exists "$tmp"; then pass; else fail "5r codex vacuous: marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "$sha")" \
    "$(avail_reason "$sha" coderabbit unavailable rate-limit)" \
    "$(avail_reason "$sha" codex unavailable auth)"
run_clear "$tmp" 14 "5s coderabbit rate-limit + codex auth(401) + claude-floor -> exit 14"
if marker_exists "$tmp"; then pass; else fail "5s auth fault: marker must REMAIN"; fi
if grepq "$LAST_CLEAR_OUT" 'FLOOR-FALLBACK'; then fail "5s must NOT report a floor-fallback acceptance"; else pass; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "$sha")" "$(avail_reason "$sha" codex unavailable quota-5h)"
run_clear "$tmp" 14 "5t claude-floor row without its provenance artifact -> exit 14"
if marker_exists "$tmp"; then pass; else fail "5t no artifact: marker must REMAIN"; fi
if grepq "$LAST_CLEAR_OUT" 'provenance'; then pass; else fail "5t must name the missing provenance: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha" "0000000000000000000000000000000000000000"
write_ledger "$tmp" "$(avail_ok_floor "$sha")" "$(avail_reason "$sha" codex unavailable quota-5h)"
run_clear "$tmp" 14 "5u floor artifact with a stale diff hash -> exit 14"
if marker_exists "$tmp"; then pass; else fail "5u stale diff hash: marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
printf '{"panel":[]}\n' > "$tmp/scripts/cr/critics.json"
write_ledger "$tmp" "$(avail_ok_floor "$sha")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "5v empty panel (critics.json panel=[]) + claude-floor -> exit 0"
if grepq "$LAST_CLEAR_OUT" -F 'exhausted=empty-panel'; then pass; else
    fail "5v audit must label the empty-panel unlock: $LAST_CLEAR_OUT"
fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
printf '{"panel":[{"slug":"codex"}]}\n' > "$tmp/scripts/cr/critics.json"
write_ledger "$tmp" "$(avail_ok_floor "$sha")"
run_clear "$tmp" 14 "5w non-empty panel, zero non-Claude rows + claude-floor -> exit 14"
if marker_exists "$tmp"; then pass; else fail "5w silence: marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
( cd "$tmp" && echo a > mid.txt && git add mid.txt && git commit -qm mid &&
  echo b > tip.txt && git add tip.txt && git commit -qm tip && git push -q origin feat/x ) >/dev/null 2>&1
sha=$(git -C "$tmp" rev-parse HEAD); mid=$(git -C "$tmp" rev-parse HEAD~1)
write_marker "$tmp" "$sha"
mkdir -p "$tmp/.git/cr-floor"
printf '{"schema":1,"head":"%s","base":"%s","diff_hash":"%s","session_id":"00000000-0000-4000-8000-000000000001","findings":[]}\n' \
    "$sha" "$mid" "$(git -C "$tmp" -c core.abbrev=10 diff --no-color --no-ext-diff "$mid...$sha" | git -C "$tmp" hash-object --stdin)" > "$tmp/.git/cr-floor/$sha.json"
write_ledger "$tmp" "$(avail_ok_floor "$sha")" "$(avail_reason "$sha" codex unavailable quota-5h)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "5x floor artifact based on a mid-branch commit -> exit 14"
if marker_exists "$tmp"; then pass; else fail "5x partial-range review: marker must REMAIN"; fi
if grepq "$LAST_CLEAR_OUT" 'default branch'; then pass; else fail "5x must name the base problem: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

make_repo || exit 1
( cd "$tmp" && git push -q origin main && echo a > mid.txt && git add mid.txt && git commit -qm mid &&
  echo b > tip.txt && git add tip.txt && git commit -qm tip && git push -q origin feat/x &&
  git branch -f main HEAD~1 ) >/dev/null 2>&1
sha=$(git -C "$tmp" rev-parse HEAD); mid=$(git -C "$tmp" rev-parse HEAD~1)
write_marker "$tmp" "$sha"
mkdir -p "$tmp/.git/cr-floor"
printf '{"schema":1,"head":"%s","base":"%s","diff_hash":"%s","session_id":"00000000-0000-4000-8000-000000000001","findings":[]}\n' \
    "$sha" "$mid" "$(git -C "$tmp" -c core.abbrev=10 diff --no-color --no-ext-diff "$mid...$sha" | git -C "$tmp" hash-object --stdin)" > "$tmp/.git/cr-floor/$sha.json"
write_ledger "$tmp" "$(avail_ok_floor "$sha")" "$(avail_reason "$sha" codex unavailable quota-5h)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "5y base on a local main holding a mid-branch commit -> exit 14"
if marker_exists "$tmp"; then pass; else fail "5y local-main base: marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
git -C "$tmp" update-ref -d refs/remotes/origin/main >/dev/null 2>&1
write_ledger "$tmp" "$(avail_ok_floor "$sha")" "$(avail_reason "$sha" codex unavailable quota-5h)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "5z no origin/HEAD or origin/main -> exit 14"
if marker_exists "$tmp"; then pass; else fail "5z no remote default: marker must REMAIN"; fi
if grepq "$LAST_CLEAR_OUT" 'default branch'; then pass; else fail "5z must name the missing default branch: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha" "" unsigned
write_ledger "$tmp" "$(avail_ok_floor "$sha")" "$(avail_reason "$sha" codex unavailable quota-5h)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "5za hand-written (unstamped) floor artifact -> exit 14"
if marker_exists "$tmp"; then pass; else fail "5za forged artifact: marker must REMAIN"; fi
if grepq "$LAST_CLEAR_OUT" 'no ed25519 stamp'; then pass; else fail "5za must name the missing stamp: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
jq -c '.session_id = "forged-session"' "$tmp/.git/cr-floor/$sha.json" > "$tmp/art.tmp" && mv "$tmp/art.tmp" "$tmp/.git/cr-floor/$sha.json"
write_ledger "$tmp" "$(avail_ok_floor "$sha")" "$(avail_reason "$sha" codex unavailable quota-5h)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "5zb stamped artifact edited after signing -> exit 14"
if marker_exists "$tmp"; then pass; else fail "5zb tampered artifact: marker must REMAIN"; fi
if grepq "$LAST_CLEAR_OUT" 'does not verify'; then pass; else fail "5zb must name the bad signature: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "$sha")" "$(avail_reason "$sha" codex unavailable quota-5h)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
CR_FLOOR_KEY_DIR="$FLOOR_KEYS/absent" run_clear "$tmp" 14 "5zc no floor signing key provisioned -> exit 14"
if marker_exists "$tmp"; then pass; else fail "5zc no key: marker must REMAIN"; fi
if grepq "$LAST_CLEAR_OUT" -F 'claude-floor.mjs init-key'; then pass; else fail "5zc must name the init command: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"
unset CR_FLOOR_FALLBACK

unset CR_REQUIRE_CROSS_MODEL
export CR_REQUIRE_CROSS_MODEL=1

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "$sha")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "6a genuine codex responder + cross-model required -> exit 0"
if grepq "$LAST_CLEAR_OUT" -F 'CLEARED branch=feat/x'; then pass; else fail "6a expected a CLEARED audit line: $LAST_CLEAR_OUT"; fi
if grepq "$LAST_CLEAR_OUT" -F 'via=cross-model non_claude=1'; then pass; else
    fail "6a CLEARED line must name the cross-model basis: $LAST_CLEAR_OUT"
fi
if grepq "$LAST_CLEAR_OUT" -F 'via=claude-floor'; then fail "6a must not claim a floor clear"; else pass; fi
if grepq "$LAST_CLEAR_OUT" -F 'ON THE SAME-MODEL FLOOR'; then fail "6a must not claim a same-model floor"; else pass; fi
rm -rf "$tmp"

export CR_FLOOR_FALLBACK=claude-only
make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "$sha")" "$(avail_reason "$sha" codex unavailable quota-5h)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "6b claude-floor + codex quota-5h -> exit 0"
if marker_exists "$tmp"; then fail "6b floor accepted: marker should be GONE"; else pass; fi
if grepq "$LAST_CLEAR_OUT" -F 'CLEARED branch=feat/x'; then pass; else fail "6b expected a CLEARED audit line: $LAST_CLEAR_OUT"; fi
if grepq "$LAST_CLEAR_OUT" -F 'via=claude-floor same_model=1 context_free=1 exhausted=codex(reason=quota-5h)'; then pass; else
    fail "6b CLEARED line must name the floor basis and the unlocking lane: $LAST_CLEAR_OUT"
fi
if grepq "$LAST_CLEAR_OUT" -F 'via=cross-model'; then fail "6b must not claim cross-model coverage"; else pass; fi
if grepq "$LAST_CLEAR_OUT" -F 'CR clean — marker cleared for feat/x'; then pass; else
    fail "6b the CR-clean line must keep its reported prefix: $LAST_CLEAR_OUT"
fi
if grepq "$LAST_CLEAR_OUT" -F 'ON THE SAME-MODEL FLOOR'; then pass; else
    fail "6b the CR-clean line must say a same-model floor cleared it: $LAST_CLEAR_OUT"
fi
if grep -qF 'via=claude-floor same_model=1 context_free=1' "$tmp/.git/clear-cr-marker.log" 2>/dev/null; then pass; else
    fail "6b clear-cr-marker.log must carry the floor basis: $(cat "$tmp/.git/clear-cr-marker.log" 2>/dev/null)"
fi
rm -rf "$tmp"

unset CR_FLOOR_FALLBACK
make_repo || exit 1
write_marker "$tmp" "$sha"
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "$sha")" "$(avail_reason "$sha" codex unavailable quota-5h)"
run_clear "$tmp" 14 "6c claude-floor + knob unset -> exit 14 (unchanged)"
if marker_exists "$tmp"; then pass; else fail "6c knob unset: marker must REMAIN"; fi
if grepq "$LAST_CLEAR_OUT" -F 'via='; then fail "6c a refusal records no clearing basis: $LAST_CLEAR_OUT"; else pass; fi
rm -rf "$tmp"

export CR_FLOOR_FALLBACK=claude-only
make_repo || exit 1
write_marker "$tmp" "$sha"
(cd "$tmp" && echo x >> f.txt && git commit -qam "later reviewed work" && git push -q origin feat/x) >/dev/null 2>&1
_tip=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
write_floor_artifact "$tmp" "$_tip"
write_ledger "$tmp" "$(avail_ok_floor "$_tip")" "$(avail_reason "$_tip" codex unavailable quota-5h)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "6d stale marker superseded by the floor at tip -> exit 0"
if grepq "$LAST_CLEAR_OUT" -F 'CLEARED reason=stale-marker-superseded-by-ledger-at-tip'; then pass; else
    fail "6d expected the stale-marker CLEARED line: $LAST_CLEAR_OUT"
fi
if grepq "$LAST_CLEAR_OUT" -F 'via=claude-floor same_model=1 context_free=1'; then pass; else
    fail "6d the stale-marker clear must carry the floor basis too: $LAST_CLEAR_OUT"
fi
rm -rf "$tmp"
unset CR_FLOOR_FALLBACK
unset CR_REQUIRE_CROSS_MODEL

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_claude "$sha")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "6e CR_REQUIRE_CROSS_MODEL unset + claude-only floor -> exit 0"
if grepq "$LAST_CLEAR_OUT" -F "CLEARED branch=feat/x sha=$sha responders=1"; then pass; else
    fail "6e default CLEARED line changed shape: $LAST_CLEAR_OUT"
fi
if grepq "$LAST_CLEAR_OUT" -F 'via='; then fail "6e default path must carry no basis tag: $LAST_CLEAR_OUT"; else pass; fi
rm -rf "$tmp"

GHB_LIB_SRC="$SCRIPT_DIR/../lib/gh-graphql-budget.sh"
stub_budget() {
    local tmp="$1"
    mkdir -p "$tmp/scripts/lib"
    cp "$GHB_LIB_SRC" "${GHB_LIB_SRC%/*}/gh-quota.sh" "${GHB_LIB_SRC%/*}/prim.sh" "$tmp/scripts/lib/"
    [ -n "${2:-}" ] && echo "$(( $(date +%s) + $2 ))" > "$tmp/exhausted"
    cat > "$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
D="$(dirname "$0")/.."
case " $* " in
    *" -i "*)
        if [ -f "$D/exhausted" ] && [ ! -f "$D/woke" ]; then rem=0; rst=$(cat "$D/exhausted"); else rem=5000; rst=$(( $(date +%s) + 3000 )); fi
        printf 'HTTP/2.0 200 OK\r\nX-Ratelimit-Remaining: %s\r\nX-Ratelimit-Reset: %s\r\n\r\n{}\n' "$rem" "$rst"
        [ "$rem" -gt 0 ] || exit 1
        exit 0 ;;
esac
for a in "$@"; do [ "$a" = "--head" ] && exit 0; done
exit 1
STUB
    cat > "$tmp/bin/sleep" <<'STUB'
#!/usr/bin/env bash
D="$(dirname "$0")/.."
# A short sleep is a timeout wrapper's poll (the macOS fallback `timeout` sleeps
# the whole bound): run it for real, or the bounded ls-remote reads as timed out.
case "$1" in
    ''|*[!0-9]*) ;;
    *) if [ "$1" -lt 30 ]; then PATH="${PATH#"$(dirname "$0")":}" exec sleep "$1"; fi ;;
esac
echo "$1" >> "$D/sleeps.log"
touch "$D/woke"
STUB
    chmod +x "$tmp/bin/gh" "$tmp/bin/sleep"
}
biggest_sleep() { sort -n "$1/sleeps.log" 2>/dev/null | tail -1; }

make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_check_ci "$tmp" 0; stub_budget "$tmp" 40
run_clear "$tmp" 0 "9a exhausted budget, reset inside the bound -> waits, then clears (exit 0)"
b=$(biggest_sleep "$tmp")
if [ "${b:-0}" -ge 30 ] 2>/dev/null; then pass; else fail "9a slept toward the reset (biggest sleep '${b:-none}', want >= 30)"; fi
if marker_exists "$tmp"; then fail "9a: marker should be GONE after the wait"; else pass; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_check_ci "$tmp" 0; stub_budget "$tmp" 100
CLEAR_REVIEW_MARKER_BUDGET_WAIT=30 run_clear "$tmp" 16 "9b reset beyond the bound -> exit 16 (rc meaning unchanged)"
if marker_exists "$tmp"; then pass; else fail "9b: marker must REMAIN"; fi
if [ ! -s "$tmp/sleeps.log" ]; then pass; else fail "9b: must not sleep past the bound"; fi
if grep -q 'reason=graphql-budget-exhausted' "$tmp/.git/clear-cr-marker.log" 2>/dev/null; then pass; else fail "9b: audit line names graphql-budget-exhausted"; fi
if grepq "$LAST_CLEAR_OUT" -F 'under the floor of 500 points'; then pass; else fail "9b: the refusal names the floor of 500 gates stop at: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_check_ci "$tmp" 0; stub_budget "$tmp" ""
rm -f "$tmp/scripts/lib/gh-quota.sh"
run_clear "$tmp" 16 "9d the budget library does not load -> exit 16"
if marker_exists "$tmp"; then pass; else fail "9d: marker must REMAIN"; fi
if grep -q 'reason=graphql-budget-lib-unloadable' "$tmp/.git/clear-cr-marker.log" 2>/dev/null; then pass; else fail "9d: audit line names graphql-budget-lib-unloadable"; fi
if grepq "$LAST_CLEAR_OUT" -F 'cannot load' && ! grepq "$LAST_CLEAR_OUT" -E 'budget exhausted|under the floor'; then pass; else fail "9d: the refusal names the library that did not load, not a spent budget: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_check_ci "$tmp" 0; stub_budget "$tmp" 200
CLEAR_REVIEW_MARKER_BUDGET_WAIT='' CLEAR_CR_MARKER_BUDGET_WAIT=30 run_clear "$tmp" 0 "9b-old: CLEAR_CR_MARKER_BUDGET_WAIT is ignored -> waits under the default bound, clears (exit 0)"
b=$(biggest_sleep "$tmp")
if [ "${b:-0}" -ge 100 ] 2>/dev/null; then pass; else fail "9b-old slept toward the reset (biggest sleep '${b:-none}', want >= 100, above the old name's 30)"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"; write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_check_ci "$tmp" 0; stub_budget "$tmp" ""
run_clear "$tmp" 0 "9c healthy budget -> exit 0"
if [ ! -s "$tmp/sleeps.log" ]; then pass; else fail "9c: healthy budget must not sleep"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(avail_reason "${sha:0:8}" critic-panel unavailable certify-refused)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "10a certify-refused row + another lane's avail ok at the same SHA -> exit 14"
if marker_exists "$tmp"; then pass; else fail "10a: marker must REMAIN"; fi
if grepq "$LAST_CLEAR_OUT" -F 'certify-refused'; then pass; else fail "10a: refusal must name certify-refused: $LAST_CLEAR_OUT"; fi
if grep -q 'reason=panel-certify-refused' "$tmp/.git/clear-cr-marker.log" 2>/dev/null; then pass; else fail "10a: audit line names panel-certify-refused"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(avail_reason deadbeef critic-panel unavailable certify-refused)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "10c certify-refused row at ANOTHER head does not hold this SHA -> exit 0"
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(avail_reason "${sha:0:8}" codex unavailable record-failed)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "10e ok then record-failed for the same model at the same SHA -> exit 14"
if marker_exists "$tmp"; then pass; else fail "10e: marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(avail_reason "${sha:0:8}" glm unavailable record-failed)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "10f record-failed for ANOTHER model does not void this model's ok -> exit 0"
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_reason deadbeef codex unavailable record-failed)" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "10g record-failed at ANOTHER head does not void the ok -> exit 0"
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
_real_node="$(command -v node)"
printf '#!/usr/bin/env bash\ncase "$*" in *"JSON.parse(s).certifyRefused"*) exit 1 ;; esac\nexec "%s" "$@"\n' "$_real_node" > "$tmp/bin/node"
chmod +x "$tmp/bin/node"
run_clear "$tmp" 14 "10d certify-refused extraction failure fails closed -> exit 14"
if marker_exists "$tmp"; then pass; else fail "10d: marker must REMAIN"; fi
if grep -q 'reason=certify-refused-unreadable' "$tmp/.git/clear-cr-marker.log" 2>/dev/null; then pass; else fail "10d: audit line names certify-refused-unreadable"; fi
rm -rf "$tmp"

review_b() {
    local t="$1" p="$2" c="${3:-}" m
    git -C "$t" add -A >/dev/null 2>&1
    git -C "$t" commit -qm "A: reviewed head" >/dev/null 2>&1
    sha=$(git -C "$t" rev-parse --verify refs/heads/feat/x)
    if [ "$p" = merge ]; then
        m=$({ git -C "$t" ls-tree main; printf '100644 blob %s\tmain-side.txt\n' "$(printf 'm\n' | git -C "$t" hash-object -w --stdin)"; } | git -C "$t" mktree)
        m=$(git -C "$t" commit-tree -p main -m "main moves on" "$m" </dev/null)
        git -C "$t" update-ref refs/heads/main "$m" && git -C "$t" update-ref refs/remotes/origin/main "$m"
        git -C "$t" merge -q --no-ff --no-edit main >/dev/null 2>&1
    else
        mkdir -p "$t/$(dirname "$p")"
        printf '%s\n' "$c" >> "$t/$p"
        git -C "$t" add "$p" >/dev/null 2>&1
        git -C "$t" commit -qm "fix: $p" >/dev/null 2>&1
    fi
    git -C "$t" push -q origin feat/x >/dev/null 2>&1
    B=$(git -C "$t" rev-parse --verify refs/heads/feat/x)
    [ "$B" != "$sha" ] || fail "review_b: the delta commit did not advance the branch past the reviewed head"
    write_marker "$t" "$B"
    mkdir -p "$t/.git/cr-review-rounds/feat"
    printf '%s\n' "$sha" > "$t/.git/cr-review-rounds/feat/x.head"
}

make_repo || exit 1
review_b "$tmp" merge
write_ledger "$tmp" "$(avail_ok "$sha")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "11a a clean merge of main into the reviewed head clears at gate 3 -> exit 0"
if marker_exists "$tmp"; then fail "11a: marker must be cleared"; else pass; fi
if grepq "$LAST_CLEAR_OUT" -F 'reviewed head'; then pass; else fail "11a: the clearance must name the reviewed head: $LAST_CLEAR_OUT"; fi
n=$(jq -R -r --arg h "$B" 'fromjson? | select(.head == $h and .status == "ok") | .head' "$tmp/.git/cr-critic-scores.jsonl" | wc -l | tr -d ' ')
if [ "$n" -ge 1 ]; then pass; else fail "11a: the cleared head must carry a status=ok ledger row (ready-check item 4), got $n"; fi
if grep -qF "$sha" < <(grep -F "\"head\":\"$B\"" "$tmp/.git/cr-critic-scores.jsonl"); then pass; else fail "11a: the row must name the reviewed head it inherits from"; fi
rm -rf "$tmp"

make_repo || exit 1
review_b "$tmp" scripts/cr/test-x.sh "exit 0"
write_ledger "$tmp" "$(avail_ok "$sha")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "11a2 a test-only commit after the review needs its own review -> exit 14"
if marker_exists "$tmp"; then pass; else fail "11a2: marker must REMAIN"; fi
_11a2_rc=0; grep -qF "\"head\":\"$B\"" "$tmp/.git/cr-critic-scores.jsonl" || _11a2_rc=$?
if [ "$_11a2_rc" -eq 1 ]; then pass; else fail "11a2: a refused test-only head must get no ledger row (grep rc=$_11a2_rc)"; fi
rm -rf "$tmp"

make_repo || exit 1
review_b "$tmp" f.txt "echo changed behaviour"
write_ledger "$tmp" "$(avail_ok "$sha")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "11b non-trivial unreviewed delta is still refused -> exit 14"
if marker_exists "$tmp"; then pass; else fail "11b: marker must REMAIN"; fi
_11b_rc=0; grep -qF "\"head\":\"$B\"" "$tmp/.git/cr-critic-scores.jsonl" || _11b_rc=$?
if [ "$_11b_rc" -eq 1 ]; then pass; else fail "11b: a refused non-trivial head must get no ledger row (grep rc=$_11b_rc)"; fi
rm -rf "$tmp"

make_repo || exit 1
review_b "$tmp" merge
write_ledger "$tmp" "$(avail_ok "$sha")" "$(finding "$sha" crit "")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "11c a blocking finding at the reviewed head still refuses -> exit 15"
rm -rf "$tmp"

make_repo || exit 1
review_b "$tmp" merge
write_ledger "$tmp" "$(avail_ok "$sha")" "$(avail_bad "$B")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "11d a head with its own ledger rows is judged on them -> exit 14"
rm -rf "$tmp"

make_repo || exit 1
review_b "$tmp" merge
rm -f "$tmp/.git/cr-review-rounds/feat/x.head"
write_ledger "$tmp" "$(avail_ok "$sha")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "11e no counted round head recorded -> exit 14"
rm -rf "$tmp"

make_repo || exit 1
review_b "$tmp" scripts/cr/clear-review-marker.sh "# a comment only delta"
write_ledger "$tmp" "$(avail_ok "$sha")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "11f comment-only delta in a non-test script is refused -> exit 14"
if marker_exists "$tmp"; then pass; else fail "11f: marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
review_b "$tmp" merge
rm -f "$tmp/.git/cr-review-rounds/feat/x.head"
printf '%s\n' "$sha" > "$tmp/real-head"
ln -s "$tmp/real-head" "$tmp/.git/cr-review-rounds/feat/x.head"
write_ledger "$tmp" "$(avail_ok "$sha")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "11g a symlinked round head file is refused -> exit 14"
rm -rf "$tmp"

make_repo || exit 1
review_b "$tmp" merge
printf '%s\n' "${sha:0:7}" > "$tmp/.git/cr-review-rounds/feat/x.head"
write_ledger "$tmp" "$(avail_ok "$sha")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "11h a short round head is refused -> exit 14"
rm -rf "$tmp"
make_repo || exit 1
review_b "$tmp" merge
printf '%s\n' "zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz" > "$tmp/.git/cr-review-rounds/feat/x.head"
write_ledger "$tmp" "$(avail_ok "$sha")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 14 "11h a non-hex round head is refused -> exit 14"
rm -rf "$tmp"

stub_judge_go() {
    local t="$1"
    mv "$t/scripts/cr/review-round.sh" "$t/scripts/cr/review-round.real.sh"
    # shellcheck disable=SC2016  # the $-refs belong to the stub script being written
    printf '#!/usr/bin/env bash\nif [ "${1:-}" = judge-go ]; then printf "%%s\\n" "jTEST/GO"; exit 0; fi\nexec bash "${BASH_SOURCE[0]%%/*}/review-round.real.sh" "$@"\n' > "$t/scripts/cr/review-round.sh"
}

make_repo || exit 1
review_b "$tmp" f.txt "echo the fix"
stub_judge_go "$tmp"
write_ledger "$tmp" "$(avail_ok "$sha")" "$(finding "$sha" imp fixed)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "12a judge-go clears a fixed Important at the reviewed head -> exit 0"
if marker_exists "$tmp"; then fail "12a: marker must be cleared"; else pass; fi
if grep -qF 'source=judge:jTEST/GO' < <(grep -F ' JUDGE-GO ' "$tmp/.git/clear-cr-marker.log"); then pass; else fail "12a: the audit must carry the JUDGE-GO line with the judge qid"; fi
if grep -qF 'codex-1' < <(grep -F 'FIXED-UNDER-JUDGE-GO' "$tmp/.git/clear-cr-marker.log"); then pass; else fail "12a: the audit must name the fixed finding the judge GO covered"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "$sha")" "$(finding "$sha" imp fixed)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "12b a fixed Important without judge-go still refuses -> exit 15"
if marker_exists "$tmp"; then pass; else fail "12b: marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
review_b "$tmp" f.txt "echo the fix"
stub_judge_go "$tmp"
write_ledger "$tmp" "$(avail_ok "$sha")" "$(finding "$sha" imp "")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "12c judge-go plus an unadjudicated Important still refuses -> exit 15"
if marker_exists "$tmp"; then pass; else fail "12c: marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
review_b "$tmp" f.txt "echo the fix"
stub_judge_go "$tmp"
write_ledger "$tmp" "$(avail_ok "$sha")" "$(finding "$sha" imp agreed)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "12d judge-go plus an agreed-not-fixed Important still refuses -> exit 15"
rm -rf "$tmp"

make_repo || exit 1
review_b "$tmp" scripts/cr/test-x.sh "echo renamed"
stub_judge_go "$tmp"
write_ledger "$tmp" "$(avail_ok "$sha")" "$(finding "$sha" imp fixed)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "12e judge-go on a test-only tip clears a fixed Important -> exit 0"
if marker_exists "$tmp"; then fail "12e: marker must be cleared"; else pass; fi
if grep -qF 'source=judge:jTEST/GO' < <(grep -F ' JUDGE-GO ' "$tmp/.git/clear-cr-marker.log"); then pass; else fail "12e: the audit must carry the JUDGE-GO line with the judge qid"; fi
rm -rf "$tmp"

make_repo || exit 1
review_b "$tmp" merge
write_ledger "$tmp" "$(avail_ok "$sha")" "$(finding "$sha" imp fixed)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "12e2 a clean merge of main plus a fixed Important without judge-go still refuses -> exit 15"
if marker_exists "$tmp"; then pass; else fail "12e2: marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
review_b "$tmp" f.txt "echo the fix"
fix_sha="$B"
printf '%s\n' "echo after the fix" >> "$tmp/f.txt"
git -C "$tmp" commit -qam "fix: later" >/dev/null 2>&1
git -C "$tmp" push -q origin feat/x >/dev/null 2>&1
T=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
if [ "$T" != "$fix_sha" ] && git -C "$tmp" merge-base --is-ancestor "$fix_sha" "$T" && git -C "$tmp" merge-base --is-ancestor "$sha" "$fix_sha"; then pass; else fail "12f: fixture must be reviewed head, then fix, then tip"; fi
write_marker "$tmp" "$T"
stub_judge_go "$tmp"
write_ledger "$tmp" "$(avail_ok "$sha")" "$(finding "$sha" imp fixed)"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "12f judge-go at a tip past the fix commit clears a fixed Important -> exit 0"
if marker_exists "$tmp"; then fail "12f: marker must be cleared"; else pass; fi
rm -rf "$tmp"

make_repo || exit 1
review_b "$tmp" merge
write_ledger "$tmp" "$(avail_ok "$sha")" "$(printf '{"kind":"judge-go","ts":"2026-11-29T00:00:00Z","branch":"feat/x","head":"%s","status":"ok","source":"judge:jTEST/GO"}' "$B")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "12g a judge-go row at the tip recorded first does not stop the clean-merge clear -> exit 0"
if marker_exists "$tmp"; then fail "12g: marker must be cleared"; else pass; fi
rm -rf "$tmp"

make_repo || exit 1
review_b "$tmp" f.txt "echo the fix"
write_ledger "$tmp" "$(avail_ok "$sha")" "$(finding "$sha" imp "")"
run_clear "$tmp" 15 "13a an unruled Important at the reviewed head refuses under the assumed GO -> exit 15" --check-findings --tip "$B" --assume-go feat/x
if grepq "$LAST_CLEAR_OUT" -F 'codex-1'; then pass; else fail "13a: the refusal must name the finding: $LAST_CLEAR_OUT"; fi
run_clear "$tmp" 0 "13a2 the same ledger without the assumed GO reads the tip's own rows -> exit 0" --check-findings --tip "$B" feat/x
rm -rf "$tmp"

make_repo || exit 1
review_b "$tmp" f.txt "echo the fix"
write_ledger "$tmp" "$(avail_ok "$sha")" "$(finding "$sha" imp disproved)"
run_clear "$tmp" 0 "13b a disproved Important passes under the assumed GO -> exit 0" --check-findings --tip "$B" --assume-go feat/x
write_ledger "$tmp" "$(avail_ok "$sha")" "$(printf '{"kind":"finding","head":"%s","model":"codex","finding_id":"codex-1","severity":"imp","file":"a.sh","line":1,"verdict":"deferred","deferred_to":"%s","reason":"out of scope"}' "$sha" "${_TK}1")"
run_clear "$tmp" 0 "13b2 a tracked deferral passes under the assumed GO -> exit 0" --check-findings --tip "$B" --assume-go feat/x
write_ledger "$tmp" "$(avail_ok "$sha")" "$(finding "$sha" imp deferred)"
run_clear "$tmp" 15 "13b3 a bare deferral still blocks under the assumed GO -> exit 15" --check-findings --tip "$B" --assume-go feat/x
rm -rf "$tmp"

make_repo || exit 1
review_b "$tmp" f.txt "echo the fix"
write_ledger "$tmp" "$(avail_ok "$sha")" "$(finding "$sha" imp fixed)"
run_clear "$tmp" 0 "13c a fixed Important at the reviewed head passes under the assumed GO -> exit 0" --check-findings --tip "$B" --assume-go feat/x
rm -rf "$tmp"
make_repo || exit 1
write_ledger "$tmp" "$(avail_ok "$sha")" "$(finding "$sha" imp fixed)"
run_clear "$tmp" 15 "13c2 a fixed Important at the tip itself, with no judge GO, refuses -> exit 15" --check-findings --tip "$sha" feat/x
rm -rf "$tmp"

make_repo || exit 1
write_ledger "$tmp" "$(avail_ok "$sha")" "$(finding "$sha" sug "")"
run_clear "$tmp" 0 "13d a code-located suggestion with no verdict does not hold the PR -> exit 0" --check-findings --tip "$sha" feat/x
write_ledger "$tmp" "$(avail_ok "$sha")" "$(finding "$sha" sug "" | sed 's|"file":"a.sh"|"file":"(general)"|')"
run_clear "$tmp" 14 "13d1 an unlocated suggestion with no verdict refuses -> exit 14" --check-findings --tip "$sha" feat/x
write_ledger "$tmp" "$(avail_ok "$sha")" "$(finding "$sha" sug agreed)"
run_clear "$tmp" 0 "13d2 a suggestion with a verdict passes -> exit 0" --check-findings --tip "$sha" feat/x
printf '%s\n' 'not json' >> "$tmp/.git/cr-critic-scores.jsonl"
run_clear "$tmp" 14 "13d3 a malformed ledger line refuses (an unknown verdict is not a clean one) -> exit 14" --check-findings --tip "$sha" feat/x
rm -rf "$tmp"

make_repo || exit 1
review_b "$tmp" scripts/cr/test-x.sh "echo renamed"
write_ledger "$tmp" "$(avail_ok "$sha")" "$(finding "$sha" crit "")"
run_clear "$tmp" 15 "13e a blocking finding at the reviewed head of a test-only delta refuses -> exit 15" --check-findings --tip "$B" feat/x
rm -rf "$tmp"

make_repo || exit 1
review_b "$tmp" f.txt "echo the fix"
write_ledger "$tmp" "$(avail_ok "$sha")" "$(finding "$sha" imp "")"
before=$(cksum < "$tmp/.git/cr-critic-scores.jsonl")
run_clear "$tmp" 15 "13f the read-only run refuses the 4611 shape -> exit 15" --check-findings --tip "$B" --assume-go feat/x
after=$(cksum < "$tmp/.git/cr-critic-scores.jsonl")
if [ "$before" = "$after" ]; then pass; else fail "13f: the ledger must be byte-identical after a check"; fi
if marker_exists "$tmp"; then pass; else fail "13f: the marker must remain"; fi
if [ ! -e "$tmp/.git/clear-cr-marker.log" ]; then pass; else fail "13f: a check must write no audit line"; fi
rm -rf "$tmp"

make_repo || exit 1
write_ledger "$tmp" "$(avail_ok "$sha")"
run_clear "$tmp" 10 "13g --check-findings without --tip is a usage error -> exit 10" --check-findings feat/x
run_clear "$tmp" 10 "13g2 --tip without --check-findings is a usage error -> exit 10" --tip "$sha" feat/x
run_clear "$tmp" 10 "13g3 --assume-go without --check-findings is a usage error -> exit 10" --assume-go feat/x
run_clear "$tmp" 10 "13g4 --check-findings with --dry-run is a usage error -> exit 10" --check-findings --tip "$sha" --dry-run feat/x
run_clear "$tmp" 10 "13g5 a short --tip is a usage error -> exit 10" --check-findings --tip "${sha:0:12}" feat/x
run_clear "$tmp" 0 "13g6 a head this repository does not hold is read in the ledger by name when the branch has no round head -> exit 0" --check-findings --tip 0000000000000000000000000000000000000000 feat/x
mkdir -p "$tmp/.git/cr-review-rounds/feat"
printf '%s\n' "$sha" > "$tmp/.git/cr-review-rounds/feat/x.head"
run_clear "$tmp" 12 "13g7 the same head with a recorded round head refuses (the review head cannot be chosen) -> exit 12" --check-findings --tip 0000000000000000000000000000000000000000 feat/x
run_clear "$tmp" 0 "13g8 a clean ledger passes -> exit 0" --check-findings --tip "$sha" feat/x
rm -rf "$tmp"

make_repo || exit 1
review_b "$tmp" f.txt "echo the fix"
stub_judge_go "$tmp"
write_ledger "$tmp" "$(avail_ok "$sha")" "$(finding "$sha" imp "")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "13h the merge-time clear refuses the 4611 shape -> exit 15"
run_clear "$tmp" 15 "13h2 the GO-time check refuses the same ledger -> exit 15" --check-findings --tip "$B" --assume-go feat/x
write_ledger "$tmp" "$(avail_ok "$sha")" "$(finding "$sha" imp disproved)"
run_clear "$tmp" 0 "13h3 the GO-time check passes the ruled ledger -> exit 0" --check-findings --tip "$B" --assume-go feat/x
run_clear "$tmp" 0 "13h4 the merge-time clear passes the ruled ledger -> exit 0"
rm -rf "$tmp"

bfinding() { printf '{"kind":"finding","branch":"feat/x","head":"%s","model":"codex","finding_id":"codex-1","severity":"%s","file":"a.sh","line":1,"verdict":"%s"}' "$1" "$2" "$3"; }
make_repo || exit 1
review_b "$tmp" f.txt "echo the fix"
write_ledger "$tmp" "$(avail_ok "$sha")" "$(avail_ok "$B")" "$(bfinding "$sha" imp "")"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
before=$(cksum < "$tmp/.git/cr-critic-scores.jsonl"); lines_before=$(wc -l < "$tmp/.git/cr-critic-scores.jsonl")
run_clear "$tmp" 14 "13i the GO-time check refuses what gate 4c refuses -> exit 14" --check-findings --tip "$B" feat/x
check_out="$LAST_CLEAR_OUT"
if [ "$(cksum < "$tmp/.git/cr-critic-scores.jsonl")" = "$before" ] && [ "$(wc -l < "$tmp/.git/cr-critic-scores.jsonl")" = "$lines_before" ]; then pass; else fail "13i: the check must leave the ledger byte-identical with no new line"; fi
if [ ! -e "$tmp/.git/clear-cr-marker.log" ]; then pass; else fail "13i: a check must write no audit line"; fi
run_clear "$tmp" 14 "13i3 the merge-time clear refuses the same ledger at gate 4c -> exit 14"
merge_out="$LAST_CLEAR_OUT"
check_line=$(printf '%s\n' "$check_out" | grep -F 'still-open codex-1@' || true)
merge_line=$(printf '%s\n' "$merge_out" | grep -F 'still-open codex-1@' || true)
if [ -n "$check_line" ] && [ "$check_line" = "$merge_line" ]; then pass; else fail "13i: one verdict - the reason line must be the same (check: '$check_line' merge: '$merge_line')"; fi
rm -rf "$tmp"
make_repo || exit 1
review_b "$tmp" f.txt "echo the fix"
write_ledger "$tmp" "$(avail_ok "$sha")" "$(avail_ok "$B")" "$(bfinding "$sha" imp disproved)"
before=$(cksum < "$tmp/.git/cr-critic-scores.jsonl")
run_clear "$tmp" 0 "13i4 a ruled finding at the earlier head passes the GO-time check -> exit 0" --check-findings --tip "$B" feat/x
run_clear "$tmp" 0 "13i5 and under the assumed GO -> exit 0" --check-findings --tip "$B" --assume-go feat/x
if [ "$(cksum < "$tmp/.git/cr-critic-scores.jsonl")" = "$before" ]; then pass; else fail "13i4: the check must leave the ledger byte-identical"; fi
rm -rf "$tmp"

make_repo || exit 1
write_ledger "$tmp" "$(avail_ok "$sha")"
_real_node="$(command -v node)"
printf '#!/usr/bin/env bash\nprintf "start\\n" >> "%s/node.count"\nexec "%s" "$@"\n' "$tmp" "$_real_node" > "$tmp/bin/node"
chmod +x "$tmp/bin/node"
: > "$tmp/node.count"
run_clear "$tmp" 0 "13k --check-findings on a tip this repository does not hold exits 0" --check-findings --tip 0000000000000000000000000000000000000001 feat/x
_k_starts=$(wc -l < "$tmp/node.count")
if [ "$((_k_starts + 0))" -eq 3 ]; then pass; else fail "13k: --check-findings must start node 3 times (panel read, ledger reader, one field read), got $_k_starts"; fi
rm -rf "$tmp"

_ref_verdict_js() {
    case "$1" in
        responders) _js='()=>console.log(String(JSON.parse(s).responders))' ;;
        non_claude_responders) _js='()=>console.log(String(JSON.parse(s).nonClaudeResponders))' ;;
        other_family_responders) _js='()=>console.log(String(JSON.parse(s).otherFamilyResponders))' ;;
        blocking) _js='()=>console.log(JSON.parse(s).blocking.join(" "))' ;;
        malformed) _js='()=>console.log(String(JSON.parse(s).malformed))' ;;
        deferred) _js='()=>console.log((JSON.parse(s).deferred||[]).join(" "))' ;;
        fixed_under_go) _js='()=>console.log((JSON.parse(s).fixedUnderGo||[]).join(" "))' ;;
        applied_amends) _js='()=>console.log((JSON.parse(s).applied||[]).join(" "))' ;;
        unadjudicated_count) _js='()=>console.log(String((JSON.parse(s).unadjudicated||[]).length))' ;;
        missing_sweep) _js='()=>{const m=JSON.parse(s).missingSweep;if(Array.isArray(m))console.log("ok "+m.join(" "));}' ;;
        certify_refused) _js='()=>{const c=JSON.parse(s).certifyRefused;if(typeof c==="boolean")console.log(c?"1":"0");}' ;;
        floor_fallback_eligible) _js='()=>console.log(String(JSON.parse(s).floorFallbackEligible?1:0))' ;;
        exhausted_lanes) _js='()=>console.log((JSON.parse(s).exhaustedLanes||[]).join(" "))' ;;
    esac
}
_ref_field() {
    { _ref_val="$(printf '%s' "$2" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",'"$1"')' 2>/dev/null)"; } 2>/dev/null
}
_13l_names="responders non_claude_responders other_family_responders blocking malformed deferred fixed_under_go applied_amends unadjudicated_count missing_sweep certify_refused floor_fallback_eligible exhausted_lanes"
_13l_docs=(
    '{"responders":0,"nonClaudeResponders":false,"otherFamilyResponders":"a=b","malformed":"-n","deferred":["x\ny","z\n\n"],"fixedUnderGo":["a\u0000b"],"applied":[" lead","trail "],"unadjudicated":[1,2],"missingSweep":"str","certifyRefused":5,"floorFallbackEligible":false,"exhaustedLanes":["--flag","a=b"]}'
    '{"responders":" 3 ","nonClaudeResponders":"\n","otherFamilyResponders":2,"blocking":["-x","a=b"],"malformed":0,"deferred":[],"fixedUnderGo":["f\n"],"applied":[],"unadjudicated":[],"missingSweep":["m1\n","m2"],"certifyRefused":true,"floorFallbackEligible":1,"exhaustedLanes":[]}'
    '{"blocking":[],"missingSweep":[],"certifyRefused":false,"floorFallbackEligible":null,"malformed":"  ","responders":"\n\n"}'
    '{"blocking":"str","deferred":"str","unadjudicated":"str"}'
    '{}'
    'null'
    'not json'
)
make_repo || exit 1
unset -f _cr_fields_verdict
sed -n '/^_cr_fields_verdict() {$/,/^}$/p' "$CLEAR" > "$tmp/cr-fields.sh"
# shellcheck disable=SC1091
. "$tmp/cr-fields.sh"
if ! declare -F _cr_fields_verdict >/dev/null; then
    fail "13l: no _cr_fields_verdict function in clear-review-marker.sh (nothing to extract)"
else
    _13l_i=0
    for _13l_doc in "${_13l_docs[@]}"; do
        _13l_i=$((_13l_i + 1))
        _cr_fields_verdict <<<"$_13l_doc"
        _13l_bad=""
        for _13l_n in $_13l_names; do
            _ref_verdict_js "$_13l_n"
            _ref_field "$_js" "$_13l_doc"
            _13l_v="F_$_13l_n"; _13l_got="${!_13l_v}"
            if [ "$_13l_got" != "$_ref_val" ]; then
                _13l_bad="$_13l_bad $_13l_n(got '$_13l_got', want '$_ref_val')"
            fi
        done
        if [ -z "$_13l_bad" ]; then pass; else fail "13l document $_13l_i: variables differ from the per-field snippets:$_13l_bad"; fi
    done
fi
rm -rf "$tmp"

mf_case() {
    make_repo || exit 1
    git -C "$tmp" commit -qm "scaffold" >/dev/null 2>&1
    git -C "$tmp" branch -f main feat/x
    mkdir -p "$tmp/src" && printf '# keep the lock order stable\necho a\n' > "$tmp/src/a.sh"
    git -C "$tmp" add src/a.sh && git -C "$tmp" commit -qm "A: reviewed head" -- src/a.sh
    sha=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
    git -C "$tmp" checkout -q main
    mkdir -p "$tmp/src" && printf '# main keeps its own reason\necho m\n' > "$tmp/src/m.sh"
    git -C "$tmp" add src/m.sh && git -C "$tmp" commit -qm "main: m" -- src/m.sh
    git -C "$tmp" update-ref refs/remotes/origin/main refs/heads/main
    git -C "$tmp" checkout -q feat/x
    git -C "$tmp" merge -q --no-ff --no-edit main >/dev/null 2>&1 || fail "mf_case: merge-forward"
    if [ -n "${1:-}" ]; then
        printf '%b' "$1" > "$tmp/src/b.sh"
        git -C "$tmp" add src/b.sh && git -C "$tmp" commit -qm "branch: b" -- src/b.sh
    fi
    git -C "$tmp" push -q origin feat/x >/dev/null 2>&1
    B=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
    write_marker "$tmp" "$B" full "" "" "$_cm_ts"
    mkdir -p "$tmp/.git/cr-review-rounds/feat"
    printf '%s\n' "$sha" > "$tmp/.git/cr-review-rounds/feat/x.head"
    stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
}
CM_ANCHOR_SELF=1

mf_case
write_ledger "$tmp" "$(avail_ok "$sha")" "$(avail_ok "$B")" "$(_cm_row feat/x "$sha" ok 1)"
run_clear "$tmp" 0 "14a a comments row at A covers B when A..B only merges main's commented lines -> exit 0"
rm -rf "$tmp"

mf_case
write_ledger "$tmp" "$(avail_ok "$sha")" "$(_cm_row feat/x "$sha" ok 1)"
run_clear "$tmp" 0 "14b a clean merge-forward tip with no rows of its own is gated at the reviewed head -> exit 0"
if grep -qF "trivial-descendant of reviewed head $sha" < <(grep -F "\"head\":\"$B\"" "$tmp/.git/cr-critic-scores.jsonl"); then pass; else fail "14b: the cleared tip must carry a row naming the reviewed head"; fi
rm -rf "$tmp"

mf_case '# a branch reason\necho b\n'
write_ledger "$tmp" "$(avail_ok "$sha")" "$(avail_ok "$B")" "$(_cm_row feat/x "$sha" ok 1)"
run_clear "$tmp" 0 "14c a branch-authored comment beside a merge-forward needs no comments row -> exit 0"
rm -rf "$tmp"

mf_case 'echo b\n'
write_ledger "$tmp" "$(avail_ok "$sha")" "$(_cm_row feat/x "$sha" ok 1)"
run_clear "$tmp" 14 "14d a branch-authored change beside a merge-forward is not carried -> exit 14"
_14d_rc=0; grep -qF "\"head\":\"$B\"" "$tmp/.git/cr-critic-scores.jsonl" || _14d_rc=$?
if [ "$_14d_rc" -eq 1 ]; then pass; else fail "14d: a refused tip must get no ledger row (grep rc=$_14d_rc)"; fi
rm -rf "$tmp"

_disp_row() { printf '{"kind":"amend","ts":"2026-12-01T10:31:00Z","branch":"feat/x","target_head":"%s","finding_id":"cr-drift-0123456789ab","artifact":"diff","perspective":"off","set":{"disposition":"%s"},"reason":"disposition recorded by chief","source":"chief","attest":[],"pr":1,"head":"%s","mac":"00"}' "$1" "$2" "$3"; }

mf_case
write_ledger "$tmp" "$(avail_ok "$sha")" "$(_cm_row feat/x "$sha" ok 1)" "$(_disp_row "$sha" "drift:disproved" "$B")"
run_clear "$tmp" 0 "14e a chief drift ruling at a clean merge-forward tip keeps the carry -> exit 0"
_14e_rows=$(grep -F "\"head\":\"$B\"" "$tmp/.git/cr-critic-scores.jsonl")
if grep -qF "trivial-descendant of reviewed head $sha" <<<"$_14e_rows"; then pass; else fail "14e: the cleared tip must carry a row naming the reviewed head"; fi
rm -rf "$tmp"

mf_case
write_ledger "$tmp" "$(avail_ok "$sha")" "$(_cm_row feat/x "$sha" ok 1)" "$(_disp_row "$sha" "fix-here" "$B")"
run_clear "$tmp" 0 "14f a chief fix-here record at a clean merge-forward tip keeps the carry -> exit 0"
rm -rf "$tmp"

mf_case
write_ledger "$tmp" "$(avail_ok "$sha")" "$(_cm_row feat/x "$sha" ok 1)" \
    "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"f1","severity":"imp","file":"a.sh","line":1,"verdict":"agreed"}' "$B")"
run_clear "$tmp" 14 "14g-control a finding row at a merge-forward tip is its own review and blocks the carry -> exit 14"
rm -rf "$tmp"

mf_case
write_ledger "$tmp" "$(avail_ok "$sha")" "$(_cm_row feat/x "$sha" ok 1)" \
    "$(printf '{"kind":"amend","ts":"2026-12-01T10:31:00Z","branch":"feat/x","target_head":"%s","finding_id":"f1","set":{"verdict":"fixed"},"reason":"x","head":"%s"}' "$sha" "$B")"
run_clear "$tmp" 14 "14h-control a verdict amend at a merge-forward tip is not a disposition row and blocks the carry -> exit 14"
rm -rf "$tmp"

mf_case
write_ledger "$tmp" "$(avail_ok "$sha")" "$(_cm_row feat/x "$sha" ok 1)" \
    "$(printf '{"kind":"amend","ts":"2026-12-01T10:31:00Z","branch":"feat/x","target_head":"%s","finding_id":"f1","set":{"disposition":"fix-here","verdict":"fixed"},"reason":"x","head":"%s"}' "$sha" "$B")"
run_clear "$tmp" 14 "14i-control an amend setting a disposition and a verdict is not a pure disposition row and blocks the carry -> exit 14"
rm -rf "$tmp"

mfc_case() {
    make_repo || exit 1
    git -C "$tmp" commit -qm "scaffold" >/dev/null 2>&1
    printf 'l1\nl2\nl3\nl4\nl5\n' > "$tmp/c.txt"
    git -C "$tmp" add c.txt && git -C "$tmp" commit -qm "scaffold c" -- c.txt
    git -C "$tmp" branch -f main feat/x
    sed 's/^l2$/L2/' "$tmp/c.txt" > "$tmp/c.new" && mv "$tmp/c.new" "$tmp/c.txt"
    git -C "$tmp" commit -qam "A: reviewed head"
    sha=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
    git -C "$tmp" checkout -q main
    case "$1" in
        next) sed 's/^l4$/L4/' "$tmp/c.txt" > "$tmp/c.new" && mv "$tmp/c.new" "$tmp/c.txt" && git -C "$tmp" commit -qam "main: next to the PR hunk" ;;
        own) sed 's/^l2$/L2/' "$tmp/c.txt" > "$tmp/c.new" && mv "$tmp/c.new" "$tmp/c.txt" && git -C "$tmp" commit -qam "main: the PR's own change" ;;
        clash) sed 's/^l2$/M2/' "$tmp/c.txt" > "$tmp/c.new" && mv "$tmp/c.new" "$tmp/c.txt" && git -C "$tmp" commit -qam "main: a clashing change" ;;
        rename) git -C "$tmp" mv c.txt d.txt && git -C "$tmp" commit -qm "main: rename" ;;
        pick) printf 'fix\n' > "$tmp/fix.txt" && git -C "$tmp" add fix.txt && git -C "$tmp" commit -qm "main: fix" ;;
        keep) git -C "$tmp" rm -q c.txt && git -C "$tmp" commit -qm "main: delete c" ;;
    esac
    mfc_main=$(git -C "$tmp" rev-parse main)
    git -C "$tmp" update-ref refs/remotes/origin/main "$mfc_main"
    git -C "$tmp" checkout -q feat/x
    [ "$1" != pick ] || git -C "$tmp" cherry-pick "$mfc_main" >/dev/null 2>&1 || fail "mfc_case: cherry-pick"
    if [ "$1" = keep ] || [ "$1" = clash ]; then
        git -C "$tmp" merge -q --no-ff --no-edit main >/dev/null 2>&1
        [ "$1" != clash ] || git -C "$tmp" checkout -q --ours c.txt || fail "mfc_case: clash ours"
        { git -C "$tmp" add c.txt && git -C "$tmp" commit -q --no-edit >/dev/null 2>&1; } || fail "mfc_case: keep ours"
    else
        git -C "$tmp" merge -q --no-ff --no-edit main >/dev/null 2>&1 || fail "mfc_case $1: merge"
    fi
    git -C "$tmp" push -q origin feat/x >/dev/null 2>&1
    B=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
    write_marker "$tmp" "$B" full "" "" "$_cm_ts"
    mkdir -p "$tmp/.git/cr-review-rounds/feat"
    printf '%s\n' "$sha" > "$tmp/.git/cr-review-rounds/feat/x.head"
    stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
    write_ledger "$tmp" "$(avail_ok "$sha")"
}
for mfc_kind in next own rename; do
    mfc_case "$mfc_kind"
    run_clear "$tmp" 0 "merge-carried-cases ($mfc_kind): the marker carries the merge of main at the reviewed head -> exit 0"
    case "$LAST_CLEAR_OUT" in *"only merges"*"cleanly into the reviewed head"*) pass ;; *) fail "merge-carried-cases ($mfc_kind): the carry names the clean merge (got: $LAST_CLEAR_OUT)" ;; esac
    rm -rf "$tmp"
done

mfc_case keep
run_clear "$tmp" 14 "13392 a modify/delete conflict resolved by hand is no clean merge of main -> exit 14"
rm -rf "$tmp"
mfc_case pick
run_clear "$tmp" 14 "13392 a cherry-pick after the reviewed head is no clean merge of main -> exit 14"
rm -rf "$tmp"

pre_push_unpublished() {
    git -C "$tmp" push -q origin main >/dev/null 2>&1 || fail "push main"
    git -C "$tmp" push -qf origin "$sha:refs/heads/feat/x" >/dev/null 2>&1 || fail "publish only the reviewed head"
}
for mfc_kind in next own rename; do
    mfc_case "$mfc_kind"; pre_push_unpublished
    run_clear "$tmp" 0 "pre-push ($mfc_kind): an unpushed clean merge of main at the reviewed head certifies -> exit 0" --pre-push
    case "$LAST_CLEAR_OUT" in *"only merges"*"cleanly into the reviewed head"*) pass ;; *) fail "pre-push ($mfc_kind): the carry names the clean merge (got: $LAST_CLEAR_OUT)" ;; esac
    rm -rf "$tmp"
done
mfc_case keep; pre_push_unpublished
run_clear "$tmp" 14 "13392 pre-push: a modify/delete conflict resolved by hand is not carried -> exit 14" --pre-push
rm -rf "$tmp"
mfc_case pick; pre_push_unpublished
run_clear "$tmp" 14 "13392 pre-push: a cherry-pick after the reviewed head is not carried -> exit 14" --pre-push
rm -rf "$tmp"
mfc_case clash; pre_push_unpublished
run_clear "$tmp" 14 "pre-push: a hand-resolved conflict in the merge is not carried -> exit 14" --pre-push
rm -rf "$tmp"
mf_case 'echo b\n'; pre_push_unpublished
write_ledger "$tmp" "$(avail_ok "$sha")" "$(_cm_row feat/x "$sha" ok 1)"
run_clear "$tmp" 14 "pre-push: a code edit on top of the clean merge is not carried -> exit 14" --pre-push
rm -rf "$tmp"
mf_case; pre_push_unpublished
write_ledger "$tmp" "$(avail_ok "$sha")" "$(_cm_row feat/x "$sha" ok 1)"
run_clear "$tmp" 0 "pre-push: the commented clean merge certifies before its push -> exit 0" --pre-push
rm -rf "$tmp"
CM_ANCHOR_SELF=

legacy_gate_text() {
    printf '%s\n' "$1" | sed -E 's/[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(Z|[+-][0-9]{2}:?[0-9]{2})/<TS>/g'
}
for legacy_slot in codex coderabbit; do
    make_repo || exit 1
    write_marker "$tmp" "$sha"
    stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
    write_ledger "$tmp" "$(avail_reason "$sha" "$legacy_slot" ok)"
    legacy_home="$tmp/legacy-home"
    mkdir -p "$legacy_home/.config/himmel"
    printf '%064d\n' 1 > "$legacy_home/.config/himmel/go-hmac.key"
    HOME="$legacy_home" run_clear "$tmp" 0 "C4 legacy $legacy_slot, before lineage" --dry-run
    legacy_clear=$(legacy_gate_text "$LAST_CLEAR_OUT")
    HOME="$legacy_home" CR_LEDGER="$tmp/.git/cr-critic-scores.jsonl" bash "$LEDGER_APPEND" lineage \
        --branch feat/x --kind-of model --family google --model gemini-4-neon --source t3:fixture --actor launcher >/dev/null || exit 1
    legacy_want=0
    [ "$legacy_slot" != coderabbit ] || legacy_want=14
    HOME="$legacy_home" run_clear "$tmp" "$legacy_want" "C4 legacy $legacy_slot, with lineage" --dry-run
    stamped_clear=$(legacy_gate_text "$LAST_CLEAR_OUT")
    if [ "$legacy_slot" = coderabbit ]; then
        case "$stamped_clear" in *"writer family 'google'"*) pass ;; *) fail "C4 $legacy_slot: the refusal names the writer family" ;; esac
    elif [ "$stamped_clear" = "$legacy_clear" ]; then
        pass
    else
        fail "C4 changed the key-unset gate output for $legacy_slot"
        printf 'before:\n%s\nafter:\n%s\n' "$legacy_clear" "$stamped_clear" >&2
    fi
    rm -rf "$tmp"
done

family_repo() {
    make_repo || return 1
    local lib="$SCRIPT_DIR/../lib" policy=""
    mkdir -p "$tmp/scripts/guardrails" "$tmp/home/.himmel" "$tmp/home/.config/himmel" || return 1
    cp "$lib/model-family.cjs" "$lib/critics-config.sh" "$lib/resolve-node.sh" "$lib/load-dotenv.sh" "$lib/pair-scope.sh" "$lib/go-gate.sh" "$lib/git-clean.sh" "$tmp/scripts/lib/" || return 1
    cp "$SCRIPT_DIR/blast-scope.cjs" "$SCRIPT_DIR/critic-pair.cjs" "$SCRIPT_DIR/finding-fingerprint.js" "$tmp/scripts/cr/" || return 1
    cp "$SCRIPT_DIR/../guardrails/lib.sh" "$tmp/scripts/guardrails/lib.sh" || return 1
    printf '{"panel":[{"slug":"codex","provider":"openai-codex","mode":"hard"}],"standby":[{"slug":"gemini","provider":"google"}]}\n' \
        > "$tmp/scripts/cr/critics.json"
    printf '%064d\n' 1 > "$tmp/home/.config/himmel/go-hmac.key"
    [ -z "${1:-}" ] || policy="\"CR_IMPL_FAMILY_SINCE\":\"$1\""
    [ -z "${2:-}" ] || policy="$policy${policy:+,}\"CR_REQUIRE_CROSS_MODEL\":\"$2\""
    [ -z "${3:-}" ] || policy="$policy${policy:+,}\"CR_FLOOR_FALLBACK\":\"$3\""
    printf '{"policy":{%s}}\n' "$policy" > "$tmp/home/.himmel/config.json"
    write_marker "$tmp" "$sha"
    stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
}
family_row() {
    local fam
    fam=$(node "$tmp/scripts/lib/model-family.cjs" family "$4" 2>/dev/null) || fam=unknown
    HOME="$tmp/home" CR_LEDGER="$tmp/.git/cr-critic-scores.jsonl" bash "$tmp/scripts/cr/ledger-append.sh" lineage \
        --branch feat/x --kind-of "$1" --family "$fam" --model "$4" --source "$2" --actor "$3" >/dev/null \
        || fail "family_row $1 $2 $4 did not append"
}
family_stamp() { family_row model "$1" launcher "$2"; }
family_void() { family_row void "$1" chief "$2"; }
family_slot() { printf '{"kind":"avail","head":"%s","model":"%s","status":"ok","responding_model":"%s"}' "$sha" "$1" "$2"; }
family_clear() { local t="$1"; shift; HOME="$t/home" run_clear "$t" "$@"; }
family_refuses() {
    family_clear "$1" 14 "$2"
    if marker_exists "$1" && grepq "$LAST_CLEAR_OUT" -F "$3"; then pass; else fail "$2: marker must remain with [$3]"; fi
}
family_clears() {
    family_clear "$1" 0 "$2"
    if marker_exists "$1"; then fail "$2: marker should be gone"; elif grepq "$LAST_CLEAR_OUT" -F "$3"; then pass; else fail "$2: output lacks [$3]"; fi
}
gate_text() {
    printf '%s\n' "$1" | sed -E "s/[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(Z|[+-][0-9]{2}:?[0-9]{2})/<TS>/g; s#$tmp#<TMP>#g; s/$sha/<SHA>/g; s/${sha:0:8}/<SHA8>/g"
}
golden_check() {
    local name="$1" want="$2" got
    got=$(gate_text "$LAST_CLEAR_OUT")
    if [ "$got" = "$want" ]; then pass; else fail "$name differs from the base text"; printf 'want:\n%s\ngot:\n%s\n' "$want" "$got" >&2; fi
}
golden_for() {
    local cleared='<TS> clear-cr-marker CLEARED branch=feat/x sha=<SHA> responders=1 comments=retired
clear-cr-marker: CR clean — marker cleared for feat/x (<SHA8>). Safe to gh pr create.'
    case "$1" in
        codex|coderabbit) printf '%s' "$cleared" ;;
        hermes-refused) printf '%s' "clear-cr-marker: implementer family 'hermes' is recorded for feat/x but no 'avail ... ok' responder of another family exists at <SHA8> — run a cross-family critic (hermes/codex work routes to a Claude critic), then re-run.
<TS> clear-cr-marker REFUSED reason=no-cross-family branch=feat/x sha=<SHA> impl_family=hermes responders=1" ;;
        hermes-codex) printf '%s' '<TS> clear-cr-marker CLEARED branch=feat/x sha=<SHA> responders=1 comments=retired
clear-cr-marker: CR clean — marker cleared for feat/x (<SHA8>). Safe to gh pr create.' ;;
    esac
}

family_repo 2020-01-01 1 || exit 1
write_ledger "$tmp" "$(family_slot codex gemini-4-carbon)"
family_stamp t3:fixture gemini-4-neon
family_refuses "$tmp" "C1 google author, google responder" "reason=no-cross-model author=google"
rm -rf "$tmp"

for flag in 1 ""; do
    family_repo 2020-01-01 "$flag" || exit 1
    write_ledger "$tmp" "$(family_slot gemini gemini-4-carbon)"
    family_stamp t3:fixture gpt-6.2-sol
    family_clears "$tmp" "C2 openai author, gemini slot responder (flag=${flag:-unset})" "responder=google"
    rm -rf "$tmp"
done

family_repo 2020-01-01 1 || exit 1
write_ledger "$tmp" "$(family_slot codex gpt-6.2-sol)"
family_stamp t3:fixture gpt-6.2-sol
family_refuses "$tmp" "C3 openai author, openai responder" "reason=no-cross-model author=openai"
rm -rf "$tmp"

for slot in codex coderabbit; do
    family_repo "" || exit 1
    write_ledger "$tmp" "$(avail_reason "$sha" "$slot" ok)"
    family_stamp t3:fixture gemini-4-neon
    if [ "$slot" = coderabbit ]; then
        family_refuses "$tmp" "C4 key unset, google lineage, $slot-only head" "writer family 'google'"
    else
        family_clear "$tmp" 0 "C4 key unset, google lineage, $slot-only head"
        if marker_exists "$tmp"; then fail "C4 $slot-only head: marker should be gone"; else pass; fi
        golden_check "C4 $slot-only head" "$(golden_for "$slot")"
    fi
    rm -rf "$tmp"
done

family_set() { HOME="$tmp/home" bash "$tmp/scripts/cr/set-impl-family.sh" "$@" --worktree "$tmp" >/dev/null 2>&1; }
family_positional() { (cd "$tmp" && HOME="$tmp/home" bash "$tmp/scripts/cr/set-impl-family.sh" "$1" feat/x); }
forge_last() {
    sed -E "\$ s/\"actor\":\"[a-z]+\"/\"actor\":\"$1\"/" "$tmp/.git/cr-critic-scores.jsonl" > "$tmp/forged.jsonl" \
        && mv "$tmp/forged.jsonl" "$tmp/.git/cr-critic-scores.jsonl"
}

family_repo 2020-01-01 || exit 1
git -C "$tmp" push -q origin main
write_ledger "$tmp" "$(avail_reason "$sha" codex ok)"
family_refuses "$tmp" "C5 key before the merge-base, no lineage" "reason=no-impl-family"
if grepq "$LAST_CLEAR_OUT" -F -- "--author none"; then pass; else fail "C5 refusal must name the chief act"; fi
rm -rf "$tmp"

family_repo 2099-12-31 || exit 1
git -C "$tmp" push -q origin main
write_ledger "$tmp" "$(avail_reason "$sha" codex ok)"
family_positional hermes || fail "C5 old unstamped branch must accept an unmapped positional family"
if [ -f "$tmp/.git/cr-impl-family/feat/x" ] && grep -Fxq hermes "$tmp/.git/cr-impl-family/feat/x"; then
    pass
else
    fail "C5 old unstamped branch must retain the legacy family record"
fi
family_clear "$tmp" 0 "C5 key after the merge-base, no lineage"
if grepq "$LAST_CLEAR_OUT" -F "mode=family"; then fail "C5 a legacy branch must not clear in family mode"; else pass; fi
rm -rf "$tmp"

family_repo 2020-01-01 || exit 1
write_ledger "$tmp" "$(avail_reason "$sha" codex ok)"
family_refuses "$tmp" "C5 no origin default branch" "reason=cut-date-unknown"
rm -rf "$tmp"

family_repo 2026-12-1 || exit 1
write_ledger "$tmp" "$(avail_reason "$sha" codex ok)"
family_refuses "$tmp" "C5 malformed key" "reason=cutover-key-invalid"
rm -rf "$tmp"

family_repo 2030-01-01 || exit 1
git -C "$tmp" push -q origin main
write_ledger "$tmp" "$(avail_reason "$sha" codex ok)"
family_clear "$tmp" 0 "C5c legacy branch before the merge-forward" --dry-run
git -C "$tmp" checkout -q main
GIT_AUTHOR_DATE=2031-01-01T00:00:00Z GIT_COMMITTER_DATE=2031-01-01T00:00:00Z git -C "$tmp" commit -q --allow-empty -m later
git -C "$tmp" push -q origin main
git -C "$tmp" checkout -q feat/x
git -C "$tmp" merge -q --no-edit main
git -C "$tmp" push -q origin feat/x
sha=$(git -C "$tmp" rev-parse HEAD)
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_reason "$sha" codex ok)"
family_refuses "$tmp" "C5c merged-forward past the key" "reason=no-impl-family"
rm -rf "$tmp"

for c6 in codex floor gemini; do
    family_repo 2020-01-01 1 || exit 1
    case "$c6" in
        codex) write_ledger "$tmp" "$(family_slot codex gpt-6.2-sol)" ;;
        floor) write_ledger "$tmp" "$(avail_ok_floor "$sha")" ;;
        gemini) write_ledger "$tmp" "$(family_slot gemini gemini-4-carbon)" ;;
    esac
    family_stamp t3:a claude-opus-5-5
    family_stamp t3:b gpt-6.2-sol
    if [ "$c6" = gemini ]; then
        family_clears "$tmp" "C6 anthropic and openai authors, gemini slot" "responder=google"
    else
        family_refuses "$tmp" "C6 anthropic and openai authors, $c6 only" "reason=no-cross-model author=anthropic,openai"
    fi
    rm -rf "$tmp"
done

family_repo 2020-01-01 1 || exit 1
write_ledger "$tmp" "$(family_slot gemini gemini-4-carbon)"
family_stamp t3:good gpt-6.2-sol
family_stamp t3:forged claude-opus-5-5
forge_last chief2
family_refuses "$tmp" "C7 forged row beside a valid one" "reason=impl-family-unverified"
family_void t3:forged claude-opus-5-5
family_clears "$tmp" "C7 a void of the forged source and model releases the branch" "responder=google"
rm -rf "$tmp"

family_repo 2020-01-01 1 || exit 1
write_ledger "$tmp" "$(family_slot gemini gemini-4-carbon)"
family_stamp t3:forged gpt-6.2-sol
forge_last chief2
family_refuses "$tmp" "C7 a forged row alone holds the branch" "reason=impl-family-unverified"
rm -rf "$tmp"

family_repo 2020-01-01 1 || exit 1
write_ledger "$tmp" "$(family_slot gemini gemini-4-carbon)"
family_stamp t3:good gpt-6.2-sol
family_stamp t3:forged claude-opus-5-5
forge_last chief2
family_void t3:forged claude-opus-5-5
forge_last sweep
family_refuses "$tmp" "C7b a void whose mac fails retires nothing" "reason=impl-family-unverified"
rm -rf "$tmp"

family_repo 2020-01-01 1 || exit 1
write_ledger "$tmp" "$(family_slot codex gpt-6.2-sol)"
rc=0; family_set --model auto --source t3:x --actor launcher || rc=$?
if [ "$rc" -eq 10 ]; then pass; else fail "C8 --model auto must exit 10, got $rc"; fi
family_refuses "$tmp" "C8 an unknown author model" "reason=impl-family-unknown"
rm -rf "$tmp"

family_repo 2020-01-01 1 || exit 1
write_ledger "$tmp" "$(family_slot codex gpt-6.2-sol)"
ledger_file="$tmp/.git/cr-critic-scores.jsonl"
family_set --model gemini-4-neon --source t3:x --actor launcher || fail "C8 initial writer call must succeed"
rc=0; family_set --model auto --source t3:x --actor launcher || rc=$?
[ "$rc" -eq 10 ] || fail "C8 intervening unknown model must exit 10, got $rc"
earlier_rows=$(grep '"kind":"lineage"' "$ledger_file")
family_set --model gemini-4-neon --source t3:x --actor launcher || fail "C8 replacement writer call must succeed"
family_set --model gemini-4-neon --source t3:x --actor launcher || fail "C8 repeated writer call must succeed"
if [ "$(grep -c '"kind":"lineage"' "$ledger_file")" -eq 3 ]; then pass; else fail "C8 Y, auto, Y must leave three rows and a repeat none"; fi
if [ "$(grep '"kind":"lineage"' "$ledger_file" | head -n 2)" = "$earlier_rows" ]; then pass; else fail "C8 earlier rows must stay byte-identical"; fi
family_clears "$tmp" "C8 Y, auto, Y clears" "responder=openai"
rm -rf "$tmp"

for author in claude-opus-5-5 gpt-6.2-sol; do
    family_repo 2020-01-01 1 claude-only || exit 1
    write_floor_artifact "$tmp" "$sha"
    write_ledger "$tmp" "$(avail_ok_floor "${sha:0:8}")" "$(avail_reason "${sha:0:8}" codex unavailable quota-5h)"
    family_stamp t3:x "$author"
    if [ "$author" = claude-opus-5-5 ]; then
        family_clears "$tmp" "C9 anthropic author, codex quota, valid floor" "responder=floor"
    else
        family_refuses "$tmp" "C9 openai author, same fixture" "reason=no-cross-family"
    fi
    rm -rf "$tmp"
done

family_repo 2020-01-01 1 || exit 1
write_ledger "$tmp" \
    '{"kind":"avail","head":"'"$sha"'","model":"claude","status":"ok","responding_model":"claude-opus-5-5"}' \
    '{"kind":"avail","head":"'"$sha"'","model":"claude","status":"ok","responding_model":"claude-opus-5-5","detail":"trivial-descendant of reviewed head '"$sha"' (carried by clear-cr-marker)"}'
family_stamp t3:x gpt-6.2-sol
family_refuses "$tmp" "C10 openai author, worker claude ok and a carry row" "reason=no-cross-model author=openai"
rm -rf "$tmp"

family_repo "" || exit 1
family_positional hermes || fail "C11 key unset must accept the legacy positional family"
write_ledger "$tmp" "$(avail_reason "$sha" hermes-x ok)"
family_clear "$tmp" 14 "C11 key unset, hermes record, hermes-x responder"
golden_check "C11 hermes-x refusal" "$(golden_for hermes-refused)"
rm -rf "$tmp"

family_repo "" || exit 1
write_impl_family "$tmp" hermes
write_ledger "$tmp" "$(avail_reason "$sha" codex ok)"
family_clear "$tmp" 0 "C11 key unset, hermes record, codex responder"
golden_check "C11 codex clear" "$(golden_for hermes-codex)"
rm -rf "$tmp"

family_repo 2020-01-01 1 claude-only || exit 1
write_floor_artifact "$tmp" "$sha" "" unsigned
write_ledger "$tmp" "$(avail_ok_floor "${sha:0:8}")" "$(avail_reason "${sha:0:8}" codex unavailable quota-5h)"
family_stamp t3:x claude-opus-5-5
family_refuses "$tmp" "C12a anthropic author, floor without provenance" "no valid provenance"
rm -rf "$tmp"

family_repo 2020-01-01 1 claude-only || exit 1
write_floor_artifact "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok_floor "${sha:0:8}")" "$(avail_reason "${sha:0:8}" codex unavailable quota-5h)"
family_stamp t3:x gpt-6.2-sol
family_refuses "$tmp" "C12b openai author, floor with provenance" "reason=no-cross-family"
rm -rf "$tmp"

family_repo 2020-01-01 1 || exit 1
write_ledger "$tmp" "$(family_slot codex gpt-6.2-sol)"
family_set --author none --source t3:x --actor chief || fail "C13 author-none writer call must succeed"
family_clears "$tmp" "C13 --author none and a codex slot row" "author=none"
rm -rf "$tmp"

family_repo 2020-01-01 1 || exit 1
write_ledger "$tmp" "$(family_slot codex gpt-6.2-sol)"
family_stamp t3:x gpt-6.2-sol
family_stamp t3:x gemini-4-neon
family_void t3:x gemini-4-neon
family_refuses "$tmp" "C13 a void of the google model leaves openai" "reason=no-cross-model author=openai"
rm -rf "$tmp"

for d1_flag in 1 ""; do
    family_repo 2020-01-01 "$d1_flag" || exit 1
    write_ledger "$tmp" "$(family_slot gemini gemini-4-carbon)"
    family_stamp t3:antigravity gemini-4-neon
    if [ "$d1_flag" = 1 ]; then
        family_refuses "$tmp" "D1 antigravity-authored gemini branch, gemini critic (flag=1)" "reason=no-cross-model author=google"
    else
        family_clear "$tmp" 14 "D1 antigravity-authored gemini branch, gemini critic (flag unset) must not clear"
    fi
    rm -rf "$tmp"
done

family_repo 2020-01-01 1 || exit 1
write_ledger "$tmp" "$(family_slot gemini gemini-4-carbon)"
family_stamp t3:antigravity claude-opus-5-5
family_clears "$tmp" "D2 antigravity branch authored on a claude model clears via a gemini critic" "responder=google"
rm -rf "$tmp"

family_repo 2020-01-01 1 || exit 1
write_ledger "$tmp" "$(family_slot gemini gemini-4-carbon)"
family_stamp t3:codex gpt-6.2-sol
d3_rows="$(grep -cF claude "$tmp/.git/cr-critic-scores.jsonl")"; d3_rc=$?
if [ -s "$tmp/.git/cr-critic-scores.jsonl" ] && [ "$d3_rc" -eq 1 ] && [ "$d3_rows" = 0 ]; then pass; else fail "D3 fixture must be readable and hold no claude row"; fi
family_clears "$tmp" "D3 codex-authored branch clears via a gemini critic with claude absent" "responder=google"
rm -rf "$tmp"

family_repo 2020-01-01 1 || exit 1
write_ledger "$tmp" "$(family_slot gemini gemini-4-carbon)"
family_stamp t3:antigravity gemini-4-neon
family_stamp t3:codex gpt-6.2-sol
family_refuses "$tmp" "D4 an antigravity google author stays a blocking author beside a codex author" "reason=no-cross-model author=google,openai"
rm -rf "$tmp"

family_repo 2020-01-01 1 || exit 1
write_ledger "$tmp" "$(family_slot codex gpt-6.2-sol)"
family_stamp t3:x gpt-6.2-sol
family_void t3:x gpt-6.2-sol
family_refuses "$tmp" "C13b a void alone leaves no author" "reason=no-impl-family"
family_stamp t3:x gpt-6.2-sol
family_refuses "$tmp" "C13b a re-stamp after the void counts" "reason=no-cross-model author=openai"
rm -rf "$tmp"

family_repo 2020-01-01 1 || exit 1
write_ledger "$tmp" "$(family_slot codex gemini-4-neon)" "$(family_slot codex gpt-6.2-sol)"
family_stamp t3:x gpt-6.2-sol
family_refuses "$tmp" "the latest slot response replaces earlier acceptance" "reason=no-cross-model author=openai"
rm -rf "$tmp"

family_repo 2020-01-01 1 || exit 1
family_positional codex || fail "C14 key set must accept a mapped positional family"
write_ledger "$tmp" "$(family_slot codex gpt-6.2-sol)"
family_stamp t3:x claude-opus-5-5
family_refuses "$tmp" "C14 record codex plus lineage anthropic" "reason=no-cross-model author=anthropic,openai"
rm -rf "$tmp"

family_repo 2020-01-01 1 || exit 1
family_stamp t3:x claude-opus-5-5
rc=0
family_positional hermes || rc=$?
if [ "$rc" -eq 10 ] && [ ! -e "$tmp/.git/cr-impl-family/feat/x" ]; then
    pass
else
    fail "an unmapped positional family must exit 10 without writing after cutover, got $rc"
fi
rm -rf "$tmp"

family_repo 2020-01-01 1 || exit 1
write_ledger "$tmp" "$(avail_reason "$sha" codex ok)"
rm "$tmp/scripts/lib/model-family.cjs"
family_refuses "$tmp" "C15 key set, module missing" "reason=family-module"
rm -rf "$tmp"

family_repo "" || exit 1
write_ledger "$tmp" "$(avail_reason "$sha" codex ok)"
rm "$tmp/scripts/lib/model-family.cjs"
family_clear "$tmp" 0 "C15 key unset, module missing"
golden_check "C15 key unset" "$(golden_for codex)"
rm -rf "$tmp"

family_repo 2020-01-01 1 || exit 1
write_ledger "$tmp" "$(family_slot gemini-advisory gemini-4-carbon)"
family_stamp t3:x gpt-6.2-sol
family_refuses "$tmp" "C16 cross-family responder from a non-slot row" "reason=no-cross-model author=openai"
rm -rf "$tmp"

PAIR_KIT=$(fixture_mktemp_dir) || exit 1
cat > "$PAIR_KIT/cfp.sh" <<'EOS'
#!/usr/bin/env bash
slug=""; model=""; verify="-"
while [ $# -gt 0 ]; do
    case "$1" in
        --slug) slug="$2"; shift 2 ;;
        --model) model="$2"; shift 2 ;;
        --verify-file) verify="$2"; shift 2 ;;
        *) shift ;;
    esac
done
kind=review; [ "$verify" = - ] || kind=verify
[ "$kind" = verify ] || cat > /dev/null
mode=ok
for kv in ${FM_BEHAV:-}; do
    case "${kv%%=*}" in "$slug"|"$slug@$model") mode="${kv#*=}" ;; esac
done
case "$mode" in
    quota5) echo "Error: Usage limit reached for the past 5 hours" >&2; exit 1 ;;
    exhaust) echo "Error: You exceeded your current quota" >&2; exit 1 ;;
    longq) echo "critic-first-pass.sh: gemini-api launcher refused: insufficient balance" >&2; exit 1 ;;
    auth) echo "Error: 401 Unauthorized: not logged in" >&2; exit 1 ;;
    timeout) exit 124 ;;
esac
if [ "$kind" = verify ]; then
    node -e 'for (const f of JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")).findings) console.log("CONFIRM " + f.id)' "$verify"
    exit 0
fi
if [ -f "$FM_OUT/$slug.txt" ]; then cat "$FM_OUT/$slug.txt"; exit 0; fi
printf '# %s First-Pass Review\n\n## Critical Issues (0 found)\n\n## Important Issues (0 found)\n\n## Suggestions (0 found)\n' "$slug"
EOS
cat > "$PAIR_KIT/la-wrap.sh" <<'EOS'
#!/usr/bin/env bash
if [ "$1" = "${LA_FAIL:-none}" ]; then echo "la-wrap: injected $1 failure" >&2; exit 1; fi
exec bash "$LA_REAL" "$@"
EOS
printf '#!/usr/bin/env bash\nexit 0\n' > "$PAIR_KIT/alert.sh"
chmod +x "$PAIR_KIT/cfp.sh" "$PAIR_KIT/la-wrap.sh" "$PAIR_KIT/alert.sh"

PAIR_FLOOR='"claude_floor":{"slug":"claude","model":"claude-opus-5-5","provider":"claude-subscription","effort":"medium","when":"codex-exhausted"}'
PAIR_CODEX='{"slug":"codex","model":"gpt-6.2-sol","provider":"openai-codex","route_provider":"openai-codex","tier":"paid","effort":"high","mode":"hard","required":true}'
PAIR_GEM_BASE='"slug":"gemini-api","model":"gemini-4-neon","provider":"gemini-api","route_provider":"gemini-api","max_budget_usd":1,"origin_nwo":"yotamleo-org/himmel"'
pair_reg() {
    local scope=""
    [ "$1" = none ] || scope="\"pair_scope\":\"$1\","
    printf '{%s,%s"panel":[%s,{"slug":"coderabbit","provider":"github-app","mode":"best-effort"}],"standby":[{%s%s}]}' \
        "$PAIR_FLOOR" "$scope" "$PAIR_CODEX" "$PAIR_GEM_BASE" "$2"
}
PAIR_ROLES=',"standby_reserve_usd":25,"roles":["standby","pair"]'
REG_BOTH=$(pair_reg blast "$PAIR_ROLES")
REG_NOPAIR=$(pair_reg blast "")
REG_ALL=$(pair_reg all "$PAIR_ROLES")
REG_NOKEY=$(pair_reg none "$PAIR_ROLES")
REG_GEMPAIR=$(pair_reg blast ',"standby_reserve_usd":25,"roles":["pair"]')
REG_CHAIN=$(pair_reg blast "$PAIR_ROLES,\"fallback_models\":[\"gemini-4-flash\"],\"fallback_provider\":\"gemini-api\",\"fallback_trigger\":\"any\"")

PAIR_TPL=$(fixture_mktemp_dir) || exit 1
(
    fixture_enter_git_init_dir "$PAIR_TPL" || exit 1
    git init -q -b main .
    git config user.email t@t.t; git config user.name t
    mkdir -p scripts/hooks scripts/ci docs
    for d in cr lib guardrails lint; do cp -R "$SCRIPT_DIR/../$d" scripts/ || exit 1; done
    cp "$SCRIPT_DIR/../ci/ci-trust-paths.txt" scripts/ci/ || exit 1
    find scripts -name 'test-*' -delete
    awk 'BEGIN { for (i = 1; i <= 100; i++) printf "guard_step_%d() { return 0; }\n", i }' > scripts/hooks/guard.sh
    printf 'doc\n' > docs/a.md
    git add -A
    git commit -qm init
    git init -q --bare .git/test-origin.git
    git remote add origin https://github.com/yotamleo-org/himmel.git
    git remote set-url --push origin .git/test-origin.git
) >/dev/null 2>&1 || { echo "FAIL: pair template build failed" >&2; exit 1; }

pair_repo() {
    local reg="$1" kind="${2:-scope}" author="${3:-claude-opus-5-5}" floor="${4:-}" policy='"CR_IMPL_FAMILY_SINCE":"2020-01-01"'
    tmp=$(fixture_mktemp_dir) || return 1
    cp -R "$PAIR_TPL"/. "$tmp"/ || return 1
    (
        cd "$tmp" || exit 1
        printf '%s\n' "$reg" > scripts/cr/critics.json
        git commit -qam registry --allow-empty
        git update-ref refs/remotes/origin/main HEAD
        git push -q origin main
        git checkout -qb feat/x
        if [ "$kind" = docs ]; then
            printf 'doc two\n' > docs/a.md; git commit -qam docs
        else
            awk 'NR == 3 { print "guard_step_3() { return 1; }"; next } { print }' scripts/hooks/guard.sh > g.tmp && mv g.tmp scripts/hooks/guard.sh
            git commit -qam early
            awk 'NR == 90 { print "guard_step_90() { return 1; }"; next } { print }' scripts/hooks/guard.sh > g.tmp && mv g.tmp scripts/hooks/guard.sh
            git commit -qam later
        fi
        git push -q origin feat/x
    ) >/dev/null 2>&1 || { echo "FAIL: pair fixture build failed" >&2; return 1; }
    sha=$(git -C "$tmp" rev-parse HEAD)
    mkdir -p "$tmp/bin" "$tmp/home/.himmel" "$tmp/home/.config/himmel" "$tmp/.out"
    printf '%064d\n' 1 > "$tmp/home/.config/himmel/go-hmac.key"
    [ -z "$floor" ] || policy="$policy,\"CR_FLOOR_FALLBACK\":\"$floor\""
    printf '{"policy":{%s}}\n' "$policy" > "$tmp/home/.himmel/config.json"
    write_marker "$tmp" "$sha"
    stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
    family_stamp t3:pair "$author"
    HOME="$tmp/home" append_ledger "$tmp" "pair preflight row" preflight --branch feat/x --head "$sha" --duration-secs 1
    HOME="$tmp/home" append_ledger "$tmp" "pair blast row" blast --branch feat/x --head "$sha" --duration-secs 1
}
pair_panel() {
    local diff
    diff=$(git -C "$tmp" diff HEAD~1 HEAD)
    PANEL_RC=0
    ( cd "$tmp" && env -u CR_LEDGER HOME="$tmp/home" HIMMEL_REPO="$tmp" PATH="$tmp/bin:$PATH" \
        CRITIC_PANEL_TIERS=paid CR_TRIVIALITY_OVERRIDE=full CR_TARGET_PR=4242 \
        CRITIC_FIRST_PASS="$PAIR_KIT/cfp.sh" CRITIC_LEDGER_APPEND="$PAIR_KIT/la-wrap.sh" LA_REAL="$tmp/scripts/cr/ledger-append.sh" \
        FM_OUT="$tmp/.out" CRITICS_LOCAL_JSON="$tmp/no-overlay.json" BRIDGE_ROOT="$tmp/.bridge" \
        HIMMEL_CONSOLE_NAME=pair-test CR_CRITIC_ALERT_CMD="$PAIR_KIT/alert.sh" \
        bash "$tmp/scripts/cr/critic-panel.sh" <<< "$diff" ) > "$tmp/.panel.out" 2> "$tmp/.panel.err" || PANEL_RC=$?
}
pair_review() { printf '# %s First-Pass Review\n\n%s\n' "$1" "$2" > "$tmp/.out/$1.txt"; }
pair_led() {
    H="$sha" node -e '
      const fs = require("fs"), f = process.argv[1], H = process.env.H;
      let r = fs.readFileSync(f, "utf8").split("\n").filter(Boolean).map(JSON.parse);
      const pair = r.filter((o) => o.kind === "pair").pop();
      eval(process.argv[2]);
      fs.writeFileSync(f, r.map((o) => JSON.stringify(o)).join("\n") + "\n");' "$tmp/.git/cr-critic-scores.jsonl" "$1" \
        || fail "pair_led: $1"
}
pair_result() {
    local got
    got=$(node -e '
      const r = require("fs").readFileSync(process.argv[1], "utf8").split("\n").filter(Boolean).map(JSON.parse);
      const p = r.filter((o) => o.kind === "pair").pop() || {};
      console.log(p.result + " " + (p.reason || "-"));' "$tmp/.git/cr-critic-scores.jsonl")
    if [ "$got" = "$2" ]; then pass; else fail "$1: the panel wrote [$got] want [$2] (rc=$PANEL_RC)"; sed 's/^/    panel: /' "$tmp/.panel.err" >&2; fi
}
pair_clear() { write_marker "$tmp" "$sha"; HOME="$tmp/home" CM_ANCHOR_SELF=1 run_clear "$tmp" "$@"; }
pair_out_has() {
    local name="$1" want; shift
    for want in "$@"; do
        if grepq "$LAST_CLEAR_OUT" -F -- "$want"; then pass; else fail "$name: output lacks [$want]"; echo "    out: $LAST_CLEAR_OUT" >&2; fi
    done
}
pair_refuses() {
    local name="$1"; shift
    pair_clear 14 "$name"
    pair_out_has "$name" "reason=pair-missing" "$@"
}
pair_clears() {
    local name="$1"; shift
    pair_clear 0 "$name"
    pair_out_has "$name" "$@"
}
pair_orphan() {
    local old="$sha"
    sha=$(git -C "$tmp" commit-tree "$(git -C "$tmp" rev-parse "$old^{tree}")" -m orphan)
    git -C "$tmp" reset -q --soft "$sha"
    git -C "$tmp" push -qf origin feat/x >/dev/null 2>&1
    sed "s/$old/$sha/g" "$tmp/.git/cr-critic-scores.jsonl" > "$tmp/led.tmp" && mv "$tmp/led.tmp" "$tmp/.git/cr-critic-scores.jsonl"
}
pair_codex_only() {
    printf '{"kind":"avail","branch":"feat/x","head":"%s","model":"codex","status":"ok","responding_model":"gpt-6.2-sol"}\n' "$sha" >> "$tmp/.git/cr-critic-scores.jsonl"
}

pair_repo "$REG_BOTH" || exit 1
pair_codex_only
pair_refuses "QG1 a guard head with one family refuses" "scope=blast state=missing" "re-run the panel"
rm -rf "$tmp"

pair_repo "$REG_BOTH" || exit 1
pair_panel
pair_result "QG2 fixture" "met -"
MET_LEDGER="$PAIR_KIT/met.jsonl"; cp "$tmp/.git/cr-critic-scores.jsonl" "$MET_LEDGER"; MET_SHA="$sha"
pair_clears "QG2 a met pair clears and is audited" "CLEARED branch=feat/x" "pair=met:google,openai"

for qg4 in slot voided model noattempt stale; do
    cp "$MET_LEDGER" "$tmp/.git/cr-critic-scores.jsonl"
    case "$qg4" in
        slot) pair_led 'pair.slot_sha256 = "0".repeat(64)'; why="slot-changed" ;;
        voided) pair_led 'r.push({kind:"avail",branch:"feat/x",head:H,model:"gemini-api",status:"unavailable",reason:"record-failed"})'; why=second-avail-not-ok ;;
        model) pair_led 'pair.second.responding_model = "gemini-4-carbon"'; why=second-responding-model-mismatch ;;
        noattempt) pair_led 'r = r.filter((o) => !(o.kind === "attempt" && o.model === "gemini-api"))'; why=second-no-attempt ;;
        stale) pair_led 'r.filter((o) => o.kind === "avail" && o.model === "gemini-api").forEach((o) => { o.responding_model = "gemini-4-carbon"; })'; why="" ;;
    esac
    if [ -n "$why" ]; then
        pair_refuses "QG4 $qg4" "state=incomplete why=$why" "re-run the panel"
    else
        pair_clears "QG4 a stale avail model is never identity evidence" "pair=met:google,openai"
    fi
done

for qg11 in other-branch older-head moved-base; do
    cp "$MET_LEDGER" "$tmp/.git/cr-critic-scores.jsonl"
    case "$qg11" in
        other-branch) pair_led 'pair.branch = "feat/other"'; pair_refuses "QG11 another branch" "state=incomplete why=pair-row-other-branch" ;;
        older-head) pair_led 'pair.head = "a".repeat(40)'; pair_refuses "QG11 an older head" "state=missing" ;;
        moved-base)
            git -C "$tmp" update-ref refs/remotes/origin/main HEAD~1
            pair_refuses "QG11 a moved merge base" "state=incomplete why=base-changed" ;;
    esac
done
rm -rf "$tmp"

pair_repo "$REG_BOTH" || exit 1
pair_panel
mkdir -p "$tmp/.git/cr-advisory/feat"
q8_old=$(git -C "$tmp" rev-parse HEAD~1)
q8_side=$(git -C "$tmp" commit-tree "$(git -C "$tmp" rev-parse 'HEAD^{tree}')" -m elsewhere)
q8_row() { printf '{"head":"%s","slug":"codex","finding_id":"%s","file":"scripts/hooks/guard.sh","line":%s,"text":"- [%s]: %s [scripts/hooks/guard.sh:%s]","key":"%s"}\n' "$1" "$2" "$3" "$2" "$4" "$3" "$5"; }
{
    q8_row "$sha" codex-7 7 "sug at the tip" k7
    q8_row "$q8_old" codex-8 8 "sug at an ancestor" k8
    q8_row "$sha" codex-11 7 "sug repeating a key" k7
    echo 'not json'
    q8_row "$q8_side" codex-9 9 "sug elsewhere" k9
} > "$tmp/.git/cr-advisory/feat/x.jsonl"
pair_clears "QG8 the withheld suggestions print after the clear" "Withheld suggestions (advisory, after clear):" "## Suggestions (2 found)" \
    "- [codex-7]: sug at the tip [scripts/hooks/guard.sh:7]" "- [codex-8]: sug at an ancestor [scripts/hooks/guard.sh:8]"
if grepq "$LAST_CLEAR_OUT" -F "codex-9" || grepq "$LAST_CLEAR_OUT" -F "codex-11"; then fail "QG8 prints a non-ancestor or repeated row"; else pass; fi
rm -rf "$tmp"

pair_repo "$REG_NOPAIR" || exit 1
pair_panel
pair_result "QG3 fixture" "degraded one-family"
pair_clears "QG3 a one-family degrade clears" "pair=degraded:one-family"
rm -rf "$tmp"

pair_repo "$REG_BOTH" || exit 1
FM_BEHAV="gemini-api=auth" pair_panel
pair_result "QG4 degrade fixture" "degraded members-failed"
DEG_LEDGER="$PAIR_KIT/deg.jsonl"; cp "$tmp/.git/cr-critic-scores.jsonl" "$DEG_LEDGER"
pair_led 'pair.candidates = []'
pair_refuses "QG4 a degrade row omitting a candidate" "state=incomplete why=candidates-mismatch"
cp "$DEG_LEDGER" "$tmp/.git/cr-critic-scores.jsonl"
pair_led 'r.filter((o) => o.kind === "attempt" && o.model === "gemini-api").forEach((o) => { o.status = "timeout"; })'
pair_refuses "QG4 a candidate whose attempt timed out" "state=incomplete why=outcome-mismatch"
cp "$DEG_LEDGER" "$tmp/.git/cr-critic-scores.jsonl"
pair_orphan
pair_refuses "QG5 a degrade row never satisfies a refused scope" "scope=refused" "why=no-base" "diagnose no-base"
rm -rf "$tmp"

mkdir -p "$PAIR_KIT/a-missing" "$PAIR_KIT/a-garbage/scripts/lib" "$PAIR_KIT/a-fails/scripts/lib"
printf 'echo nonsense\n' > "$PAIR_KIT/a-garbage/scripts/lib/pair-scope.sh"
printf 'echo single off\nexit 3\n' > "$PAIR_KIT/a-fails/scripts/lib/pair-scope.sh"
pair_repo "$REG_BOTH" docs || exit 1
cp "$tmp/.git/cr-critic-scores.jsonl" "$tmp/led.clean"
for qg6_rows in one-family met; do
    for qg6 in relative missing garbage fails unset-removed; do
        cp "$tmp/led.clean" "$tmp/.git/cr-critic-scores.jsonl"
        if [ "$qg6_rows" = met ]; then sed "s/$MET_SHA/$sha/g" "$MET_LEDGER" >> "$tmp/.git/cr-critic-scores.jsonl"; else pair_codex_only; fi
        write_marker "$tmp" "$sha"
        case "$qg6" in
            relative) HIMMEL_REPO=rel HOME="$tmp/home" run_clear "$tmp" 14 "QG6 $qg6 ($qg6_rows)" ;;
            unset-removed)
                mv "$tmp/scripts/lib/pair-scope.sh" "$tmp/pair-scope.moved"
                HOME="$tmp/home" run_clear "$tmp" 14 "QG6 $qg6 ($qg6_rows)"
                mv "$tmp/pair-scope.moved" "$tmp/scripts/lib/pair-scope.sh" ;;
            *) HIMMEL_REPO="$PAIR_KIT/a-$qg6" HOME="$tmp/home" run_clear "$tmp" 14 "QG6 $qg6 ($qg6_rows)" ;;
        esac
        pair_out_has "QG6 $qg6 ($qg6_rows)" "reason=pair-missing scope=refused" "why=anchor-unavailable" "diagnose anchor-unavailable"
    done
done
rm -rf "$tmp"

pair_repo "$REG_BOTH" || exit 1
pair_codex_only
cp "$tmp/.git/cr-critic-scores.jsonl" "$tmp/led.clean"
printf '{"kind":"pair","branch":"feat/x","head":"%s","run":"%032d","scope":"blast","result":"incomplete","reason":"pair-row-disabled"}\n' "$sha" 1 >> "$tmp/.git/cr-critic-scores.jsonl"
pair_refuses "QG6 an incomplete pair-row-disabled record" "why=pair-row-disabled" "diagnose pair-row-disabled"
cp "$tmp/led.clean" "$tmp/.git/cr-critic-scores.jsonl"
printf '%s\n' "$REG_NOKEY" > "$tmp/nokey.json"
printf '{"pair_scope":null,"standby":[{"slug":"gemini-api","drop":true}]}\n' > "$tmp/overlay.json"
CRITICS_BASE_JSON="$tmp/nokey.json" pair_refuses "QG14 CRITICS_BASE_JSON cannot switch the pair off" "scope=blast state=missing"
CRITICS_JSON="$tmp/nokey.json" pair_refuses "QG14 CRITICS_JSON cannot switch the pair off" "scope=blast state=missing"
CRITICS_LOCAL_JSON="$tmp/overlay.json" pair_refuses "QG14 an overlay cannot switch the pair off" "scope=blast state=missing"
write_marker "$tmp" "$sha"
HOME="$tmp/home" CM_ANCHOR_SELF=1 run_clear "$tmp" 0 "QG9 --check-findings ignores the pair" --check-findings --tip "$sha" feat/x
if grepq "$LAST_CLEAR_OUT" -F "pair"; then fail "QG9 --check-findings mentions the pair"; else pass; fi
printf '{"kind":"pair","branch":"feat/x","head":"%s","result":"met"}\n' "$sha" > "$tmp/pair.row"
grep -v '"kind":"avail"' "$tmp/.git/cr-critic-scores.jsonl" > "$tmp/led.tmp"
cat "$tmp/led.tmp" "$tmp/pair.row" > "$tmp/.git/cr-critic-scores.jsonl"
pair_clear 14 "QG10 a pair row is never a responder"
pair_out_has "QG10" "reason=no-responders"
rm -rf "$tmp"

pair_repo "$REG_ALL" || exit 1
pair_panel
pair_result "QG13 fixture" "met -"
cp "$tmp/.git/cr-critic-scores.jsonl" "$tmp/led.clean"
pair_clears "QG13 a refused scope with a met pair on its base clears" "pair=met:google,openai"
pair_led 'pair.base = "1".repeat(40)'
pair_refuses "QG13 a met row on another base" "scope=refused state=incomplete why=base-changed"
cp "$tmp/led.clean" "$tmp/.git/cr-critic-scores.jsonl"
pair_orphan
pair_refuses "QG13 an orphan head with a met row" "scope=refused" "why=no-base"
rm -rf "$tmp"

pair_floor_fixture() {
    pair_repo "$REG_GEMPAIR" scope claude-opus-5-5 "$1" || return 1
    FM_BEHAV="codex=quota5 gemini-api=longq" pair_panel
    pair_result "QG12 fixture" "degraded floor-only"
    write_floor_artifact "$tmp" "$sha"
    printf '{"kind":"avail","branch":"feat/x","head":"%s","model":"claude-floor","status":"ok"}\n' "$sha" >> "$tmp/.git/cr-critic-scores.jsonl"
}
pair_floor_fixture claude-only || exit 1
pair_clears "QG12 a floor-only degrade clears through the accepted floor" "via=claude-floor" "pair=degraded:floor-only"
pair_led 'r.push({kind:"attempt",branch:"feat/x",head:H,model:"gemini-api",run:pair.run,dispatch:pair.candidates.find((c) => c.slug === "gemini-api").dispatch_sha256,status:"stopped",reason:"panel-deadline"})'
pair_refuses "QG12 a stopped candidate chain under an accepted floor" "state=incomplete"
rm -rf "$tmp"
pair_floor_fixture "" || exit 1
pair_clear 14 "QG12 the floor branch refuses first without CR_FLOOR_FALLBACK"
pair_out_has "QG12 no fallback" "reason=no-cross-model"
rm -rf "$tmp"

PAIR_CRIT='## Critical Issues (1 found)
- [x-1]: lone crit about guard_check_fn missing null check [scripts/hooks/guard.sh:40]

## Important Issues (0 found)

## Suggestions (0 found)'
PAIR_IMP='## Critical Issues (0 found)

## Important Issues (1 found)
- [x-1]: imp about guard_check_fn off by one [scripts/hooks/guard.sh:60]

## Suggestions (0 found)'
PAIR_SUG='## Critical Issues (0 found)

## Important Issues (0 found)

## Suggestions (1 found)
- [x-1]: sug lone about the naming [scripts/hooks/guard.sh:70]'
pair_ids() {
    node -e 'require("fs").readFileSync(process.argv[1], "utf8").split("\n").filter(Boolean).map(JSON.parse)
      .filter((o) => o.kind === "finding" && o.head === process.argv[2] && o.verdict === "").forEach((o) => console.log(o.finding_id))' "$tmp/.git/cr-critic-scores.jsonl" "$sha"
}
pair_disprove() {
    local id
    for id in $(pair_ids); do
        HOME="$tmp/home" append_ledger "$tmp" "disprove $id" amend --branch feat/x --head "$sha" --id "$id" --set verdict=disproved --set reason_code=wrong --reason "scripts/hooks/guard.sh:1 the fixture line disproves it"
    done
}
pair_blocks() {
    pair_clear "$1" "$2"
    pair_out_has "$2" "$3"
}

pair_repo "$REG_BOTH" || exit 1
pair_review codex "$PAIR_SUG"
pair_panel
pair_result "QE1a fixture" "met -"
pair_clears "QE1a only withheld suggestions are open" "Withheld suggestions (advisory, after clear):" "sug lone about the naming"
rm -rf "$tmp"
for qe1 in crit imp; do
    pair_repo "$REG_BOTH" || exit 1
    if [ "$qe1" = crit ]; then pair_review codex "$PAIR_CRIT"; else pair_review codex "$PAIR_IMP"; pair_review gemini-api "$PAIR_IMP"; fi
    pair_panel
    pair_result "QE1 $qe1 fixture" "met -"
    pair_blocks 15 "QE1 an open $qe1 refuses at gate 4" "blocking finding(s)"
    pair_disprove
    pair_clears "QE1 the $qe1 with a verdict clears" "pair=met:google,openai"
    rm -rf "$tmp"
done
pair_repo "$REG_BOTH" || exit 1
q1_old=$(printf 'b%.0s' $(seq 1 40))
HOME="$tmp/home" append_ledger "$tmp" "QE1d prior finding" finding --branch feat/old --head "$q1_old" --model codex --id codex-9 --severity sug \
    --file scripts/hooks/guard.sh --line 70 --text "- [codex-9]: sug lone about the naming [scripts/hooks/guard.sh:70]"
HOME="$tmp/home" append_ledger "$tmp" "QE1d prior escape" amend --branch feat/old --head "$q1_old" --id codex-9 --set fu_class=escape --reason "escaped before"
pair_review codex "$PAIR_SUG"
pair_panel
pair_blocks 14 "QE1d an escape-class sug refuses at gate 4c" "still-open codex-1@${sha:0:8} (unadjudicated)"
pair_disprove
pair_clears "QE1d the escape sug with a verdict clears" "pair=met:google,openai"
rm -rf "$tmp"

pair_merge() {
    mkdir -p "$tmp/mg"
    cat > "$tmp/mg/gh" <<'EOS'
#!/usr/bin/env bash
case "$*" in *headRefName*) echo '{"headRefName":"feat/x","author":{"login":"t"},"baseRefOid":"'"${MG_BASE:-}"'"}' ;; *) echo '{}' ;; esac
EOS
    chmod +x "$tmp/mg/gh"
    MERGE_RC=0
    MERGE_OUT=$(cd "$tmp" && env -u CR_LEDGER HOME="$tmp/home" HIMMEL_REPO="$tmp" PATH="$tmp/mg:$PATH" CRITICS_LOCAL_JSON="$tmp/no-overlay.json" \
        bash -c ". \"\$1/scripts/lib/review-merge-gate.sh\" && cr_reviewer_gate 42 \"\$2\" o/r" _ "$tmp" "$sha" 2>&1) || MERGE_RC=$?
}
pair_merge_has() {
    pair_merge
    if grepq "$MERGE_OUT" -F -- "$2"; then pass; else fail "$1: merge gate lacks [$2] (rc=$MERGE_RC)"; echo "    out: $MERGE_OUT" >&2; fi
}

pair_repo "$REG_BOTH" || exit 1
pair_panel
pair_merge_has "QE2 a met pair on the merge gate" "NOTE: k=2 met (google,openai)"
rm -rf "$tmp"
pair_repo "$REG_BOTH" || exit 1
FM_BEHAV="gemini-api=timeout" pair_panel
pair_merge_has "QE2 a timed-out candidate holds" "HOLD: k=2 pair not met"
rm -rf "$tmp"

for qe3 in pair-fail finding-fail model-change avail-fail; do
    reg="$REG_BOTH"; [ "$qe3" != model-change ] || reg="$REG_CHAIN"
    pair_repo "$reg" || exit 1
    pair_panel
    pair_result "QE3 $qe3 run 1" "met -"
    pair_review codex "$PAIR_CRIT"
    case "$qe3" in
        pair-fail)
            LA_FAIL=pair pair_panel
            pair_blocks 15 "QE3 $qe3 run 2's crit blocks" "blocking finding(s)"
            pair_disprove ;;
        finding-fail)
            LA_FAIL=finding pair_panel
            pair_clear 14 "QE3 $qe3 voids run 1"
            pair_out_has "QE3 $qe3 voids run 1" "reason=no-responders"
            pair_merge_has "QE3 $qe3 holds the merge" "HOLD: k=2 pair not met"
            rm -rf "$tmp"
            continue ;;
        model-change)
            rm -f "$tmp/.out/codex.txt"
            FM_BEHAV="gemini-api@gemini-4-neon=exhaust" LA_FAIL=pair pair_panel ;;
        avail-fail)
            rm -f "$tmp/.out/codex.txt"
            LA_FAIL=avail pair_panel ;;
    esac
    pair_clears "QE3 $qe3 run 1's certificate still clears" "pair=met:google,openai"
    pair_merge_has "QE3 $qe3 merge gate" "NOTE: k=2 met (google,openai)"
    rm -rf "$tmp"
done

pair_reviewed() {
    pair_repo "$REG_BOTH" || exit 1
    pair_panel
    pair_result "$1 fixture" "met -"
    mkdir -p "$tmp/.git/cr-review-rounds/feat"
    printf '%s\n' "$sha" > "$tmp/.git/cr-review-rounds/feat/x.head"
}
pair_merge_main() {
    (
        cd "$tmp" || exit 1
        git checkout -q main && printf 'main moved\n' > docs/m.md && git add docs/m.md && git commit -qm moved \
            && git push -q origin main && git update-ref refs/remotes/origin/main HEAD && git checkout -q feat/x \
            && git merge -q --no-ff --no-edit main && git push -q origin feat/x
    ) >/dev/null 2>&1 || { fail "pair_merge_main"; return 1; }
    sha=$(git -C "$tmp" rev-parse HEAD)
    MG_BASE=$(git -C "$tmp" rev-parse origin/main); export MG_BASE
}
pair_edit() {
    (
        cd "$tmp" || exit 1
        awk 'NR == 50 { print "guard_step_50() { return 1; }"; next } { print }' scripts/hooks/guard.sh > g.tmp && mv g.tmp scripts/hooks/guard.sh \
            && git commit -qam edit && git push -q origin feat/x
    ) >/dev/null 2>&1 || { fail "pair_edit"; return 1; }
    sha=$(git -C "$tmp" rev-parse HEAD)
}

pair_reviewed CM1
pair_merge_main
pair_merge_has "CM1 a met pair still counts on the merge gate after a clean merge of main" "NOTE: k=2 met (google,openai)"
pair_clears "CM1 a met pair still clears after a clean merge of main" "pair=met:google,openai"
pair_merge_has "CM1 the merge gate still counts the pair from the carry row" "NOTE: k=2 met (google,openai)"
printf '{"kind":"avail","branch":"feat/x","head":"%s","model":"codex","status":"ok","responding_model":"gpt-6.2-sol"}\n' "$sha" >> "$tmp/.git/cr-critic-scores.jsonl"
pair_merge_has "CM6 a fresh review after the carry row ends the carry" "HOLD: k=2 pair not met"
rm -rf "$tmp"

pair_reviewed CM2
pair_merge_main
pair_edit
pair_merge_has "CM2 the edit alone stops automatic carry" "HOLD: k=2 pair not met"
pair_codex_only
pair_merge_has "CM2 a real edit after the merge holds the merge" "HOLD: k=2 pair not met"
pair_refuses "CM2 a real edit after the merge asks for two reviews again" "state=missing"
rm -rf "$tmp"
unset MG_BASE

pair_reviewed CM3
pair_edit
mv "$tmp/scripts/cr/review-round.sh" "$tmp/scripts/cr/review-round.real.sh"
cat > "$tmp/scripts/cr/review-round.sh" <<'EOS'
#!/usr/bin/env bash
if [ "${1:-}" = judge-go ]; then
    common=$(git rev-parse --path-format=absolute --git-common-dir) || exit 5
    printf '{"kind":"judge-go","ts":"2026-01-01T00:00:00Z","branch":"%s","head":"%s","status":"ok","source":"judge:jTEST/GO"}\n' "$3" "$5" >> "$common/cr-critic-scores.jsonl" || exit 5
    printf 'jTEST/GO\n'
    exit 0
fi
exec bash "${BASH_SOURCE[0]%/*}/review-round.real.sh" "$@"
EOS
pair_clears "CM3 a judge GO after the two reviews keeps the pair" "pair=met:google,openai"
pair_merge_has "CM3 the merge gate keeps the pair from the judge-GO carry row" "NOTE: k=2 met (google,openai)"
grep -v '"kind":"judge-go"' "$tmp/.git/cr-critic-scores.jsonl" > "$tmp/no-go.jsonl" && mv "$tmp/no-go.jsonl" "$tmp/.git/cr-critic-scores.jsonl"
if grep -qF '(carried by clear-cr-marker)' "$tmp/.git/cr-critic-scores.jsonl"; then pass; else fail "CM3 the carry row is still there without the GO"; fi
pair_merge_has "CM3 the same carry row without a confirmable judge GO is refused" "HOLD: k=2 pair not met"
rm -rf "$tmp"

pair_reviewed CM4
pair_merge_main
printf '{"kind":"pair","branch":"feat/x","head":"%s","run":"%032d","scope":"blast","result":"incomplete","reason":"members-timeout"}\n' "$sha" 1 >> "$tmp/.git/cr-critic-scores.jsonl"
pair_merge_has "CM4 a failed pair at the merged head is not replaced by the older one" "HOLD: k=2 pair not met"
pair_clear 14 "CM4 the failed pair prevents marker clearance"
pair_out_has "CM4 the refusal is that the tip has its own round with no critic" "no critic responded at"
if marker_exists "$tmp"; then pass; else fail "CM4 the marker must remain"; fi
rm -rf "$tmp"

for late in incomplete truncated review; do
    pair_reviewed "CM5 $late"
    pair_merge_main
    late_row='{"kind":"pair","branch":"feat/x","head":"'"$sha"'","result":'
    if [ "$late" = incomplete ]; then
        late_row=$late_row'"incomplete","reason":"members-timeout"}'
        why=members-timeout
    else
        why=config-error
    fi
    merge_want="state incomplete: $why" clear_want="state=incomplete why=$why"
    if [ "$late" = review ]; then
        late_row='{"kind":"avail","branch":"feat/x","head":"'"$sha"'","model":"codex","status":"ok","responding_model":"gpt-6.2-sol"}'
        merge_want="HOLD: k=2 pair not met" clear_want="state=missing"
    fi
    printf '%s\n' "$late_row" > "$tmp/.git/late-pair"
    cat >> "$tmp/scripts/cr/critic-pair.cjs" <<'JS'
if (require.main === module && process.argv[2] === "context") {
  fs.appendFileSync(".git/cr-critic-scores.jsonl", fs.readFileSync(".git/late-pair"));
}
JS
    late_ledger="$tmp/.git/cr-critic-scores.jsonl"
    cp "$late_ledger" "$tmp/.git/before-pair" || exit 1
    pair_merge_has "CM5 $late during merge" "$merge_want"
    if [ "$MERGE_RC" = 1 ]; then pass; else fail "CM5 $late merge exit $MERGE_RC"; fi
    if grep -Fxq "$late_row" "$late_ledger"; then pass; else fail "CM5 $late merge injection"; fi
    cp "$tmp/.git/before-pair" "$late_ledger" || exit 1
    pair_refuses "CM5 $late during clear" "$clear_want"
    if grep -Fxq "$late_row" "$late_ledger"; then pass; else fail "CM5 $late clear injection"; fi
    rm -rf "$tmp"
done
unset MG_BASE

CM_ANCHOR_SELF=1
ledger_hash() { git hash-object --no-filters "$tmp/.git/cr-critic-scores.jsonl"; }
same_ledger() { local now; if now=$(ledger_hash) && [ -n "$_h" ] && [ "$now" = "$_h" ]; then pass; else fail "$1: the ledger changed or could not be hashed"; fi; }
out_has() { if grepq "$LAST_CLEAR_OUT" -F -- "$2"; then pass; else fail "$1: missing [$2]: $LAST_CLEAR_OUT"; fi; }
out_count() { if [ "$(grep -cF -- "$2" <<< "$LAST_CLEAR_OUT")" -eq "$3" ]; then pass; else fail "$1: [$2] must appear $3 time(s): $LAST_CLEAR_OUT"; fi; }
out_has_not() { if grepq "$LAST_CLEAR_OUT" -F -- "$2"; then fail "$1: unexpected [$2]: $LAST_CLEAR_OUT"; else pass; fi; }
gap_fixture() {
    make_repo || exit 1
    _r1="${sha:0:8}"
    cm_commit "$tmp" src/a.sh "$_CM_CODE" || fail "gap_fixture: cm_commit"
    (cd "$tmp" && site_files && git commit -qm "sites" -- a.sh b.sh c.sh && git push -q origin feat/x) >/dev/null 2>&1 || fail "gap_fixture: sites"
    sha=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
    write_marker "$tmp" "$sha" full "" "" "$_cm_ts"
    _f_old=$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"r1-agreed","severity":"imp","file":"a.sh","line":1,"verdict":"agreed","fingerprint":"fp-r1"}' "$_r1")
    _f_tip=$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"tip-1","severity":"sug","file":"","line":0,"verdict":"disproved"}' "$sha")
    write_sweeps "$tmp" "SWEEP [r1-agreed@$_r1] class=unquoted path :: sites=a.sh:1, b.sh:4"
    stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
}

gap_fixture
write_sweeps "$tmp"
write_ledger "$tmp" "$_f_old" "${_f_tip/disproved/}" "$(avail_ok "$sha")"
_h=$(ledger_hash)
run_clear "$tmp" 14 "14-all sweep, verdict and comments row missing -> exit 14"
out_has "14-all sweep" "REFUSED reason=missing-variant-sweep"
out_has "14-all verdict" "REFUSED reason=unadjudicated-findings"
out_has_not "14-all comments" "reason=missing-comment-review"
out_count "14-all one remedy per gap" "REFUSED reason=" 2
same_ledger "14-all"
write_ledger "$tmp" "$_f_old" "${_f_tip/disproved/}" "$(avail_ok "$sha")" \
    "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"blk-1","severity":"crit","file":"a.sh","line":1,"verdict":"agreed"}' "$sha")"
_h=$(ledger_hash)
run_clear "$tmp" 15 "15-all a blocker wins over the other gaps -> exit 15"
out_has "15-all blocker" "REFUSED reason=blocking-findings"
out_has "15-all sweep" "REFUSED reason=missing-variant-sweep"
out_has "15-all verdict" "REFUSED reason=unadjudicated-findings"
out_has_not "15-all comments" "reason=missing-comment-review"
same_ledger "15-all"
if marker_exists "$tmp"; then pass; else fail "15-all: marker must REMAIN"; fi
rm -rf "$tmp"

gap_fixture
write_ledger "$tmp" "$_f_old" "$_f_tip" "$(avail_ok "$sha")" "$(_cm_row feat/x "$sha" ok 1)"
_h=$(ledger_hash)
run_clear "$tmp" 0 "ro-dry dry-run with a promotable row -> exit 0" --dry-run
same_ledger "ro-dry"
git -C "$tmp" push -q origin main >/dev/null 2>&1 || fail "ro-pre: push main"
run_clear "$tmp" 0 "ro-pre pre-push with a promotable row -> exit 0" --pre-push
same_ledger "ro-pre"
write_ledger "$tmp" "${_f_old/:\"agreed\"/:\"\"}" "$_f_tip" "$(avail_ok "$sha")" "$(_cm_row feat/x "$sha" ok 1)"
_h=$(ledger_hash)
run_clear "$tmp" 14 "ro-open dry-run with an unadjudicated earlier-round row -> exit 14" --dry-run
out_has "ro-open" "REFUSED reason=unadjudicated-earlier-round"
same_ledger "ro-open"
rm -rf "$tmp"

mf_case
write_ledger "$tmp" "$(avail_ok "$sha")" "$(_cm_row feat/x "$sha" ok 1)"
_h=$(ledger_hash)
run_clear "$tmp" 0 "ro-mf dry-run at a merge-forward tip -> exit 0" --dry-run
same_ledger "ro-mf"
rm -rf "$tmp"

gap_fixture
write_ledger "$tmp" "$_f_old" "$_f_tip" "$(avail_ok "$sha")" "$(_cm_row feat/x "$sha" ok 1)"
_h=$(ledger_hash)
stub_gh "$tmp" 7 "$sha"; stub_check_ci "$tmp" 1
run_clear "$tmp" 16 "ro-ci red check-ci with a promotable row -> exit 16"
same_ledger "ro-ci"
stub_gh "$tmp" 7 "0000000000000000000000000000000000000000"; stub_check_ci "$tmp" 0
run_clear "$tmp" 16 "ro-head PR head mismatch with a promotable row -> exit 16"
same_ledger "ro-head"
stub_gh "$tmp" 7 "$sha"
SHARED_BRANCH_LOCK_NS=himmel-cr-marker bash "$tmp/scripts/lib/shared-branch-lock.sh" \
    acquire "$tmp" feat/x pre-push-writer >/dev/null 2>&1 || fail "ro-lock: acquire"
export REVIEW_MARKER_LOCK_WAIT_SECONDS=1
run_clear "$tmp" 13 "ro-lock held marker lock with a promotable row -> exit 13"
unset REVIEW_MARKER_LOCK_WAIT_SECONDS
same_ledger "ro-lock"
SHARED_BRANCH_LOCK_NS=himmel-cr-marker bash "$tmp/scripts/lib/shared-branch-lock.sh" \
    release "$tmp" feat/x >/dev/null 2>&1 || fail "ro-lock: release"
run_clear "$tmp" 0 "ro-ok the same ledger clears once every check passes -> exit 0"
if grep -qF 'Promoted from agreed' "$tmp/.git/cr-critic-scores.jsonl"; then pass; else fail "ro-ok: the clear must write the promotion"; fi
rm -rf "$tmp"
CM_ANCHOR_SELF=

unset CR_REQUIRE_CROSS_MODEL CR_FLOOR_FALLBACK CR_SINGLE_FAMILY
single_repo() {
    make_repo || return 1
    mkdir -p "$tmp/home/.himmel" "$tmp/home/.config/himmel" || return 1
    cp "$SCRIPT_DIR/../lib/load-dotenv.sh" "$tmp/scripts/lib/" || return 1
    printf '%s\n' "$1" > "$tmp/home/.himmel/config.json"
    write_marker "$tmp" "$sha"
    stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
}
single_artifact() {
    local t="$1" head="$2" model="$3" fam="$4" base hash art
    git -C "$t" push -q origin main >/dev/null 2>&1
    base=$(git -C "$t" rev-parse --verify refs/heads/main)
    hash=$(git -C "$t" -c core.abbrev=10 diff --no-color --no-ext-diff "$base...$head" | git -C "$t" hash-object --stdin)
    mkdir -p "$t/.git/cr-floor"
    art="$t/.git/cr-floor/$head.json"
    printf '{"schema":2,"head":"%s","base":"%s","diff_hash":"%s","session_id":"00000000-0000-4000-8000-000000000001","dispatch_id":"00000000-0000-4000-8000-0000000000d1","model":"%s","family":"%s","same_model":true,"context_free":true,"findings":[]}\n' \
        "$head" "$base" "$hash" "$model" "$fam" > "$art"
    printf '{"id":"00000000-0000-4000-8000-0000000000d1","status":"completed","outcome":{"is_error":false,"session_id":"00000000-0000-4000-8000-000000000001"}}\n' > "$t/floor-row.json"
    node "$FLOOR_MJS" sign "$art" "$t/floor-row.json" > "$art.signed" && mv "$art.signed" "$art"
}
single_row() { printf '{"kind":"avail","head":"%s","model":"%s","status":"ok"}' "${sha:0:8}" "$1"; }
single_clear() { local t="$1"; shift; HOME="$t/home" run_clear "$t" "$@"; }
single_log() { cat "$tmp/.git/clear-cr-marker.log" 2>/dev/null; }

for _sf in gemini codex; do
    single_repo "{\"policy\":{\"CR_SINGLE_FAMILY\":\"$_sf\"}}" || exit 1
    single_artifact "$tmp" "$sha" "$_sf-floor" "$_sf"
    write_ledger "$tmp" "$(single_row "$_sf-floor")"
    single_clear "$tmp" 14 "sf-nodispatcher-$_sf a $_sf-labelled artifact signed with the shared floor key is refused -> exit 14"
    if marker_exists "$tmp" && grepq "$LAST_CLEAR_OUT" -F "no isolated headless $_sf floor dispatcher"; then pass; else fail "sf-nodispatcher-$_sf: must refuse naming the missing dispatcher: $LAST_CLEAR_OUT"; fi
    rm -rf "$tmp"
done

# shellcheck disable=SC2043
for _sf in claude; do
    single_repo "{\"policy\":{\"CR_SINGLE_FAMILY\":\"$_sf\"}}" || exit 1
    single_artifact "$tmp" "$sha" "$_sf-floor" "$_sf"
    write_ledger "$tmp" "$(single_row "$_sf-floor")"
    single_clear "$tmp" 0 "sf-$_sf CR_SINGLE_FAMILY=$_sf with an exact-HEAD signed $_sf-floor artifact -> exit 0"
    if marker_exists "$tmp"; then fail "sf-$_sf: marker should be GONE"; else pass; fi
    if grepq "$(single_log)" -F "via=$_sf-floor same_model=1"; then pass; else fail "sf-$_sf: audit line must carry via=$_sf-floor same_model=1"; fi
    if grepq "$LAST_CLEAR_OUT" -F "DECLARED SINGLE-FAMILY FLOOR ($_sf)"; then pass; else fail "sf-$_sf: output must name the declared floor: $LAST_CLEAR_OUT"; fi
    rm -rf "$tmp"
done

single_repo '{"policy":{"CR_FLOOR_FALLBACK":"gemini-only"}}' || exit 1
single_artifact "$tmp" "$sha" gemini-floor gemini
write_ledger "$tmp" "$(single_row gemini-floor)"
single_clear "$tmp" 14 "sf-fb-gemini CR_FLOOR_FALLBACK=gemini-only is a declared gemini family, and no gemini dispatcher exists -> exit 14"
rm -rf "$tmp"

single_repo '{"policy":{"CR_FLOOR_FALLBACK":"codex-only"}}' || exit 1
single_artifact "$tmp" "$sha" gemini-floor gemini
write_ledger "$tmp" "$(single_row gemini-floor)"
single_clear "$tmp" 14 "sf-fb-codex declared codex but the artifact is gemini-floor -> exit 14"
if marker_exists "$tmp" && grepq "$LAST_CLEAR_OUT" -F "labelled"; then pass; else fail "sf-fb-codex: marker must remain, naming the label: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

single_repo '{"policy":{"CR_SINGLE_FAMILY":"gemini"}}' || exit 1
single_artifact "$tmp" "$sha" claude-floor claude
write_ledger "$tmp" "$(single_row claude-floor)"
single_clear "$tmp" 14 "sf-mismatch declared gemini with a claude-floor artifact -> exit 14"
if marker_exists "$tmp" && grepq "$LAST_CLEAR_OUT" -F "labelled"; then pass; else fail "sf-mismatch: must refuse on the label: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

single_repo '{"policy":{"CR_SINGLE_FAMILY":"gemini"}}' || exit 1
single_artifact "$tmp" "$sha" claude-floor claude
jq -c '.model = "gemini-floor" | .family = "gemini"' "$tmp/.git/cr-floor/$sha.json" > "$tmp/relabel.json" && mv "$tmp/relabel.json" "$tmp/.git/cr-floor/$sha.json"
write_ledger "$tmp" "$(single_row gemini-floor)"
single_clear "$tmp" 14 "sf-relabel a claude artifact relabelled gemini after signing -> exit 14"
if marker_exists "$tmp" && grepq "$LAST_CLEAR_OUT" -F "signature does not verify"; then pass; else fail "sf-relabel: the stamp must fail: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

single_repo '{"policy":{"CR_SINGLE_FAMILY":"codex"}}' || exit 1
single_artifact "$tmp" "$sha" codex-floor codex
mv "$tmp/.git/cr-floor/$sha.json" "$tmp/.git/cr-floor/0000000000000000000000000000000000000000.json"
write_ledger "$tmp" "$(single_row codex-floor)"
single_clear "$tmp" 14 "sf-stale the only artifact is for another head -> exit 14"
if marker_exists "$tmp" && grepq "$LAST_CLEAR_OUT" -F "no floor artifact"; then pass; else fail "sf-stale: must name the missing artifact: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

single_repo '{"policy":{"CR_SINGLE_FAMILY":"codex"}}' || exit 1
single_artifact "$tmp" "$sha" codex-floor codex
jq -c '.head = "0000000000000000000000000000000000000000"' "$tmp/.git/cr-floor/$sha.json" > "$tmp/stale.json" && mv "$tmp/stale.json" "$tmp/.git/cr-floor/$sha.json"
write_ledger "$tmp" "$(single_row codex-floor)"
single_clear "$tmp" 14 "sf-stale-head an artifact whose head field is stale -> exit 14"
if marker_exists "$tmp" && grepq "$LAST_CLEAR_OUT" -F "names head"; then pass; else fail "sf-stale-head: must name the stale head: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

single_repo '{"policy":{"CR_REQUIRE_CROSS_MODEL":"1"}}' || exit 1
single_artifact "$tmp" "$sha" claude-floor claude
write_ledger "$tmp" "$(single_row claude-floor)"
single_clear "$tmp" 14 "sf-none nothing declared, cross-model required, a floor artifact present -> exit 14"
rm -rf "$tmp"

single_repo '{"policy":{"CR_SINGLE_FAMILY":"gpt","CR_REQUIRE_CROSS_MODEL":"1"}}' || exit 1
single_artifact "$tmp" "$sha" claude-floor claude
write_ledger "$tmp" "$(single_row claude-floor)"
single_clear "$tmp" 14 "sf-invalid an unrecognised CR_SINGLE_FAMILY never relaxes the gate -> exit 14"
if marker_exists "$tmp"; then pass; else fail "sf-invalid: marker must remain"; fi
rm -rf "$tmp"

single_repo '{"policy":{"CR_REQUIRE_CROSS_MODEL":"1"}}' || exit 1
single_artifact "$tmp" "$sha" claude-floor claude
write_ledger "$tmp" "$(single_row claude-floor)" "$(avail_reason "${sha:0:8}" codex unavailable quota)"
CR_SINGLE_FAMILY=claude CR_FLOOR_FALLBACK=claude-only single_clear "$tmp" 14 "sf-env process env cannot declare a family or a fallback -> exit 14"
rm -rf "$tmp"

single_repo '{"policy":{"CR_REQUIRE_CROSS_MODEL":"1","CR_FLOOR_FALLBACK":"claude-only"}}' || exit 1
single_artifact "$tmp" "$sha" claude-floor claude
write_ledger "$tmp" "$(single_row claude-floor)" "$(avail_reason "${sha:0:8}" codex unavailable quota)"
single_clear "$tmp" 0 "sf-fallback claude-only keeps the exhaustion-unlocked floor -> exit 0"
if grepq "$LAST_CLEAR_OUT" -F "FLOOR-FALLBACK" || grepq "$(single_log)" -F "claude-only-floor-accepted"; then pass; else fail "sf-fallback: must take the legacy fallback branch: $LAST_CLEAR_OUT"; fi
if grepq "$LAST_CLEAR_OUT" -F "DECLARED SINGLE-FAMILY"; then fail "sf-fallback: must not be reported as a declared family"; else pass; fi
rm -rf "$tmp"

single_repo '{"policy":{"CR_REQUIRE_CROSS_MODEL":"1","CR_FLOOR_FALLBACK":"claude-only"}}' || exit 1
single_artifact "$tmp" "$sha" claude-floor claude
write_ledger "$tmp" "$(single_row claude-floor)" "$(avail_ok "${sha:0:8}")"
single_clear "$tmp" 0 "sf-fallback-codex claude-only fallback with a live codex responder still clears cross-model -> exit 0"
if grepq "$(single_log)" -F "via=cross-model"; then pass; else fail "sf-fallback-codex: must clear via the cross-model responder"; fi
rm -rf "$tmp"

single_repo '{"policy":{"CR_REQUIRE_CROSS_MODEL":"1","CR_FLOOR_FALLBACK":"claude-only"}}' || exit 1
single_artifact "$tmp" "$sha" claude-floor claude
write_ledger "$tmp" "$(single_row claude-floor)"
single_clear "$tmp" 14 "sf-fallback-silent claude-only fallback with no exhausted lane still refuses -> exit 14"
rm -rf "$tmp"

single_repo '{"policy":{"CR_REQUIRE_CROSS_MODEL":"1"}}' || exit 1
write_ledger "$tmp" "$(single_row gemini-floor)" "$(single_row codex-floor)"
single_clear "$tmp" 14 "sf-bare-row a bare gemini-floor / codex-floor ok row is no cross-model responder -> exit 14"
if marker_exists "$tmp"; then pass; else fail "sf-bare-row: marker must remain"; fi
rm -rf "$tmp"

single_repo '{"policy":{"CR_REQUIRE_CROSS_MODEL":"1","CR_FLOOR_FALLBACK":"claude-only"}}' || exit 1
single_artifact "$tmp" "$sha" gemini-floor gemini
write_ledger "$tmp" "$(single_row claude-floor)" "$(avail_reason "${sha:0:8}" codex unavailable quota)"
single_clear "$tmp" 14 "sf-fallback-label the claude-only fallback refuses a gemini-labelled artifact -> exit 14"
if marker_exists "$tmp" && grepq "$LAST_CLEAR_OUT" -F "labelled"; then pass; else fail "sf-fallback-label: must refuse on the label: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

single_repo '{"policy":{"CR_SINGLE_FAMILY":"claude"}}' || exit 1
mkdir -p "$tmp/.git/cr-impl-family/feat"
printf 'claude\n' > "$tmp/.git/cr-impl-family/feat/x"
single_artifact "$tmp" "$sha" claude-floor claude
write_ledger "$tmp" "$(single_row claude-floor)"
single_clear "$tmp" 0 "sf-impl declared claude with an implementer family of claude -> exit 0"
rm -rf "$tmp"

single_repo '{"policy":{"CR_REQUIRE_CROSS_MODEL":"0"}}' || exit 1
mkdir -p "$tmp/.git/cr-impl-family/feat"
printf 'claude\n' > "$tmp/.git/cr-impl-family/feat/x"
single_artifact "$tmp" "$sha" claude-floor claude
write_ledger "$tmp" "$(single_row claude-floor)"
single_clear "$tmp" 14 "sf-impl-control nothing declared with an implementer family of claude and no other family -> exit 14"
rm -rf "$tmp"

single_repo '{"policy":{"CR_REQUIRE_CROSS_MODEL":"0"}}' || exit 1
mkdir -p "$tmp/.git/cr-impl-family/feat"
printf 'claude\n' > "$tmp/.git/cr-impl-family/feat/x"
single_artifact "$tmp" "$sha" gemini-floor gemini
write_ledger "$tmp" "$(single_row gemini-floor)"
single_clear "$tmp" 14 "sf-impl-floor-row a gemini-floor ok row is no other-family responder for the legacy gate on a claude branch -> exit 14"
rm -rf "$tmp"

single_repo '{"policy":{"CR_SINGLE_FAMILY":"claude"}}' || exit 1
single_artifact "$tmp" "$sha" claude-floor claude
write_ledger "$tmp" "$(single_row codex)"
single_clear "$tmp" 14 "sf-floor-no-ledger declared claude, signed artifact but no claude-floor avail ok row in the ledger -> exit 14"
if marker_exists "$tmp" && grepq "$LAST_CLEAR_OUT" -F "no 'avail ... ok' row for claude-floor"; then pass; else fail "sf-floor-no-ledger: must name the missing ledger row: $LAST_CLEAR_OUT"; fi
rm -rf "$tmp"

single_repo '{"policy":{"CR_SINGLE_FAMILY":"claude"}}' || exit 1
single_artifact "$tmp" "$sha" claude-floor claude
write_ledger "$tmp" "$(single_row codex)" "$(single_row claude-floor)" "$(avail_reason "${sha:0:8}" claude-floor unavailable record-failed)"
single_clear "$tmp" 14 "sf-floor-record-failed declared claude, claude-floor ok row invalidated by record-failed -> exit 14"
rm -rf "$tmp"

make_repo || exit 1
st_home() { mkdir -p "$tmp/home/.himmel" && printf '{"station":{"id":"%s"}}\n' "$1" > "$tmp/home/.himmel/config.json"; }
floor_tool() { (cd "$tmp" && HOME="$tmp/home" CR_FLOOR_KEY_DIR="$tmp/keys-$1" node "$tmp/scripts/cr/claude-floor.mjs" "${@:2}"); }
st_home mac-mini; floor_tool mac init-key >/dev/null || fail "torn-import: foreign key"
st_home overlord; mkdir -p "$tmp/keys-ov/trusted" && cp "$tmp/keys-mac/signing.pub" "$tmp/keys-ov/trusted/mac-mini.pub"
for _m in codex glm qwen; do
    printf '{"kind":"avail","branch":"feat/x","head":"%s","model":"%s","status":"ok","station_id":"mac-mini"}\n' "$sha" "$_m"
done > "$tmp/mac-ledger.jsonl"
st_home mac-mini; floor_tool mac bundle-export "$sha" feat/x "$tmp/mac-ledger.jsonl" "$tmp/three.bundle" >/dev/null 2>&1 || fail "torn-import: export"
st_home overlord
_real="$tmp/.git/cr-critic-scores.jsonl"
_row1=$(jq -r '.rows[0]' "$tmp/three.bundle"); _cut=$(( ${#_row1} + 10 ))
import_at() { LAST_IMPORT_RC=0; ( export HIMMEL_TEST_FIXTURE=1 CR_IMPORT_FAULT="$1"; unset CR_LEDGER; floor_tool ov bundle-import "$tmp/three.bundle" ) >/dev/null 2>&1 || LAST_IMPORT_RC=$?; }
expect_import() { import_at "$1"; if [ "$LAST_IMPORT_RC" -eq "$2" ]; then pass; else fail "torn-import: $3 (expected rc=$2, got $LAST_IMPORT_RC)"; fi; }
findings_check() { HOME="$tmp/home" run_clear "$tmp" "$1" "torn-import: $2" --check-findings --tip "$sha" feat/x; }
strict_parse() { node -e 'require("fs").readFileSync(process.argv[1],"utf8").split("\n").filter(Boolean).forEach(JSON.parse)' "$1" 2>/dev/null; }
reset_import() { rm -rf "$tmp/.git/cr-station" "$_real"; : > "$_real"; }
reset_import
expect_import "append:$_cut" 6 "a cut inside row two"
findings_check 14 "a torn row blocks the reader"
if strict_parse "$_real"; then fail "torn-import: the torn ledger must not parse"; else pass; fi
expect_import "" 0 "simple recovery"
findings_check 0 "the recovered ledger reads"
if strict_parse "$_real"; then pass; else fail "torn-import: simple recovery must parse"; fi
reset_import
expect_import "append:$_cut" 6 "a second cut"
expect_import "append:5" 6 "first short recovery"
expect_import "append:5" 6 "second short recovery"
expect_import "" 0 "full recovery"
findings_check 0 "the twice-cut ledger reads"
if strict_parse "$_real"; then pass; else fail "torn-import: full recovery must parse"; fi
rm -rf "$tmp"

pushback_row() { printf '{"kind":"finding","branch":"feat/x","head":"%s","model":"codex","finding_id":"codex-pb","severity":"%s","file":"a.sh","line":1,"verdict":"pushback","reason_code":"wrong","reason":"%s"}' "$1" "$2" "$3"; }

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(pushback_row "${sha:0:8}" imp 'scripts/cr/x.sh:42 already guards it')"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "evidence-backed pushback on an imp finding still refuses → exit 15"
if grepq "$LAST_CLEAR_OUT" -F 'awaits a judge'; then pass; else fail "imp pushback: refusal must route to a judge: $LAST_CLEAR_OUT"; fi
if grepq "$LAST_CLEAR_OUT" -F 'PUSHBACK without evidence'; then fail "imp pushback with evidence must not be called unsubstantiated: $LAST_CLEAR_OUT"; else pass; fi
if marker_exists "$tmp"; then pass; else fail "imp pushback: marker must REMAIN"; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(pushback_row "${sha:0:8}" crit 'this is just wrong')"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 15 "pushback with no counter-proof on a crit finding → exit 15"
if grepq "$LAST_CLEAR_OUT" -F 'PUSHBACK without evidence'; then pass; else fail "unsubstantiated pushback: refusal must say so: $LAST_CLEAR_OUT"; fi
if grepq "$LAST_CLEAR_OUT" -F 'awaits a judge'; then fail "unsubstantiated pushback must not route to a judge: $LAST_CLEAR_OUT"; else pass; fi
rm -rf "$tmp"

make_repo || exit 1
write_marker "$tmp" "$sha"
write_ledger "$tmp" "$(avail_ok "${sha:0:8}")" "$(pushback_row "${sha:0:8}" sug 'scripts/cr/x.sh:42 already guards it')"
stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
run_clear "$tmp" 0 "evidence-backed pushback on a sug finding clears → exit 0"
rm -rf "$tmp"

writer_case() {
    local name="$1" want="$2" text="$3" author
    family_repo "" "${W_REQ:-}" "${W_FB:-}" || exit 1
    write_ledger "$tmp" "${@:5}"
    for author in $4; do family_stamp "t3:$author" "$author"; done
    if [ "$want" = 0 ]; then family_clears "$tmp" "$name" "$text"; else family_refuses "$tmp" "$name" "$text"; fi
}
sha_slot() { family_slot "$1" "$2"; }
sha=$TEMPLATE_SHA
W_GPT=gpt-6.2-sol W_OPUS=claude-opus-5-5 W_BOTH="claude-opus-5-5 gpt-6.2-sol"
W_C="$(sha_slot codex gpt-6.2-sol)" W_A="$(sha_slot claude claude-opus-5-5)" W_G="$(sha_slot gemini gemini-4-carbon)"
writer_case "Wa gpt writer, codex only" 14 "writer family 'openai'" "$W_GPT" "$W_C"; rm -rf "$tmp"
writer_case "Wb gpt writer, codex and claude" 0 "CR clean" "$W_GPT" "$W_C" "$W_A"; rm -rf "$tmp"
writer_case "Wc claude writer, codex" 0 "CR clean" "$W_OPUS" "$W_C"; rm -rf "$tmp"
writer_case "Wd no record, codex" 0 "CR clean" "" "$W_C"; rm -rf "$tmp"
writer_case "We gemini writer, gemini only" 14 "writer family 'google'" gemini-4-neon "$W_G"; rm -rf "$tmp"
writer_case "We2 gemini writer, codex" 0 "CR clean" gemini-4-neon "$W_G" "$W_C"; rm -rf "$tmp"
writer_case "Wf2 claude and gpt writers, codex only" 0 "CR clean" "$W_BOTH" "$W_C"; rm -rf "$tmp"
writer_case "Wf3 claude and gpt writers, claude only" 14 "writer family 'anthropic'" "$W_BOTH" "$W_A"; rm -rf "$tmp"
W_REQ=1 writer_case "Wi1 claude writer, claude only, requirement on" 14 "no non-Claude" "$W_OPUS" "$W_A"; rm -rf "$tmp"
writer_case "Wj a review withdrawn by record-failed does not count" 14 "writer family 'openai'" "$W_GPT" "$W_C" "$W_A" "$(avail_reason "$sha" claude unavailable record-failed)"; rm -rf "$tmp"
writer_case "Wm claude-only install, requirement off" 0 "CR clean" "$W_OPUS" "$W_A"; rm -rf "$tmp"
writer_case "Wm2 a skip row and CodeRabbit are no answer" 0 "CR clean" "$W_OPUS" "$W_A" "$(avail_reason "$sha" codex unavailable critic-skipped)" "$(avail_reason "$sha" coderabbit ok)"; rm -rf "$tmp"
writer_case "Wm3 a codex timeout is an answer" 14 "writer family 'anthropic'" "$W_OPUS" "$W_A" "$(avail_reason "$sha" codex unavailable timeout)"; rm -rf "$tmp"
writer_case "Wn unknown writer model" 14 "impl-family-unverified" auto "$W_C"; rm -rf "$tmp"

family_repo "" || exit 1
write_ledger "$tmp" "$W_C"
family_stamp t3:fixture gpt-6.2-sol
family_void t3:fixture gpt-6.2-sol
family_clears "$tmp" "Wv a voided writer is no writer" "CR clean"
rm -rf "$tmp"

family_repo "" || exit 1
write_ledger "$tmp" "$W_C"
family_stamp t3:fixture gpt-6.2-sol
sed -E 's/"lineage_mac":"[0-9a-f]{64}"/"lineage_mac":"0000000000000000000000000000000000000000000000000000000000000000"/' \
    "$tmp/.git/cr-critic-scores.jsonl" > "$tmp/forged.jsonl" && mv "$tmp/forged.jsonl" "$tmp/.git/cr-critic-scores.jsonl"
family_refuses "$tmp" "Wh unsigned gpt row, codex" "signature does not verify: source=t3:fixture model=gpt-6.2-sol"
rm -rf "$tmp"

family_repo "" || exit 1
mkdir -p "$tmp/.git/cr-impl-family/feat"; printf 'codex\n' > "$tmp/.git/cr-impl-family/feat/x"
write_ledger "$tmp" "$W_C"
family_stamp t3:a claude-opus-5-5
family_stamp t3:b gpt-6.2-sol
family_clears "$tmp" "Wk two writers, record file codex, codex reading" "CR clean"
rm -rf "$tmp"

stand_in() {
    local name="$1" want="$2" text="$3" art="$4" author
    family_repo "" "${W_REQ:-}" "${W_FB-claude-only}" || exit 1
    case "$art" in
        signed) write_floor_artifact "$tmp" "$sha" ;;
        unsigned) write_floor_artifact "$tmp" "$sha" "" unsigned ;;
    esac
    write_ledger "$tmp" "$(avail_ok_floor "$sha")" "$(avail_reason "$sha" codex unavailable quota-5h)" "${@:6}"
    for author in $5; do family_stamp "t3:$author" "$author"; done
    if [ "$want" = 0 ]; then
        family_clears "$tmp" "$name" "$text"
    else
        family_clear "$tmp" "$want" "$name"
        if marker_exists "$tmp" && grepq "$LAST_CLEAR_OUT" -F "$text"; then pass; else fail "$name: marker must remain with [$text]"; fi
    fi
    rm -rf "$tmp"
}
for required in 1 ""; do
    W_REQ=$required stand_in "Wg claude writer on the stand-in (flag=${required:-unset})" 0 "CR clean" signed "$W_OPUS"
    W_REQ=$required stand_in "Wg2 gpt writer on the stand-in (flag=${required:-unset})" 0 "CR clean" signed "$W_GPT"
    W_REQ=$required stand_in "Wg3 both writers on the stand-in (flag=${required:-unset})" 0 "codex(reason=quota-5h)" signed "$W_BOTH"
done
stand_in "Wg4 beside a CodeRabbit ok row" 0 "CR clean" signed "$W_BOTH" "$(avail_reason "$sha" coderabbit ok)"
stand_in "Wg5 a lane failed on a timeout" 14 "writer family 'anthropic'" signed "$W_OPUS" "$(avail_reason "$sha" gemini unavailable timeout)"
stand_in "Wg6 no stand-in artifact" 14 "writer family 'openai'" missing "$W_GPT"
stand_in "Wg7 unsigned stand-in" 14 "writer family 'openai'" unsigned "$W_GPT"
stand_in "Wg8 an unsettled stand-in finding" 15 "cf-1" signed "$W_GPT" \
    "$(printf '{"kind":"finding","head":"%s","model":"claude-floor","finding_id":"cf-1","severity":"imp","file":"a.sh","line":1,"verdict":""}' "$TEMPLATE_SHA")"
W_FB='' stand_in "Wg9 without the fallback setting" 14 "CR_FLOOR_FALLBACK" signed "$W_OPUS"

single_repo '{"policy":{"CR_SINGLE_FAMILY":"claude"}}' || exit 1
printf '%064d\n' 1 > "$tmp/home/.config/himmel/go-hmac.key"
single_artifact "$tmp" "$sha" claude-floor claude
write_ledger "$tmp" "$(single_row claude-floor)"
HOME="$tmp/home" CR_LEDGER="$tmp/.git/cr-critic-scores.jsonl" bash "$LEDGER_APPEND" lineage --branch feat/x --kind-of model \
    --family openai --model gpt-6.2-sol --source t3:fixture --actor launcher >/dev/null 2>&1 || fail "Ws lineage row"
single_clear "$tmp" 0 "Ws declared single family with a gpt writer row -> exit 0"
rm -rf "$tmp"

stub_judge_go_at() {
    local t="$1" at="$2"
    mv "$t/scripts/cr/review-round.sh" "$t/scripts/cr/review-round.real.sh"
    # shellcheck disable=SC2016  # the $-refs belong to the stub script being written
    printf '#!/usr/bin/env bash\nif [ "${1:-}" = judge-go ]; then case " $* " in *" --head %s "*) echo jTEST/GO; exit 0 ;; *) echo "review-round: no judge GO at this head" >&2; exit 8 ;; esac; fi\nexec bash "${BASH_SOURCE[0]%%/*}/review-round.real.sh" "$@"\n' "$at" > "$t/scripts/cr/review-round.sh"
}
floor_case() {
    make_repo || exit 1
    review_b "$tmp" "$1" "echo the fix"
    case "$2" in
        tip) stub_judge_go_at "$tmp" "$B" ;;
        reviewed) stub_judge_go_at "$tmp" "$sha" ;;
        none) ;;
    esac
    [ "$3" = no ] || write_floor_artifact "$tmp" "$sha"
    write_ledger "$tmp" "$(avail_ok_floor "$sha")" "$(avail_reason "$sha" codex unavailable quota)"
    stub_gh "$tmp" ""; stub_check_ci "$tmp" 0
}
floor_refused() {
    local name="$1" head="$2"
    if marker_exists "$tmp"; then pass; else fail "$name: marker must REMAIN"; fi
    if grepq "$LAST_CLEAR_OUT" -F "no floor artifact at" && grepq "$LAST_CLEAR_OUT" -F "cr-floor/$head.json"; then pass; else
        fail "$name: the refusal must name the artifact asked for ($head): $LAST_CLEAR_OUT"; fi
}
export CR_REQUIRE_CROSS_MODEL=1 CR_FLOOR_FALLBACK=claude-only

floor_case f.txt tip yes
run_clear "$tmp" 0 "14a judge GO at the tip + floor artifact at the reviewed head -> exit 0"
if marker_exists "$tmp"; then fail "14a: marker must be cleared"; else pass; fi
rm -rf "$tmp"

floor_case merge none yes
run_clear "$tmp" 14 "14b no judge GO: a merge tip still needs its own floor artifact -> exit 14"
floor_refused 14b "$B"
rm -rf "$tmp"

floor_case f.txt none yes
run_clear "$tmp" 14 "14c no judge GO: a fix commit after the reviewed head is refused -> exit 14"
if marker_exists "$tmp"; then pass; else fail "14c: marker must REMAIN"; fi
rm -rf "$tmp"

floor_case merge reviewed yes
run_clear "$tmp" 14 "14d a judge GO at another head does not move the floor artifact -> exit 14"
floor_refused 14d "$B"
rm -rf "$tmp"

floor_case f.txt tip no
run_clear "$tmp" 14 "14e judge GO at the tip but no floor artifact at the reviewed head -> exit 14"
floor_refused 14e "$sha"
rm -rf "$tmp"

unset CR_REQUIRE_CROSS_MODEL CR_FLOOR_FALLBACK

single_repo '{"policy":{"CR_SINGLE_FAMILY":"claude"}}' || exit 1
review_b "$tmp" f.txt "echo the fix"
stub_judge_go_at "$tmp" "$B"
single_artifact "$tmp" "$sha" claude-floor claude
write_ledger "$tmp" "$(single_row claude-floor)"
single_clear "$tmp" 0 "14f declared single family + judge GO at the tip + artifact at the reviewed head -> exit 0"
if marker_exists "$tmp"; then fail "14f: marker should be GONE"; else pass; fi
rm -rf "$tmp"

echo
echo "clear-cr-marker: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
