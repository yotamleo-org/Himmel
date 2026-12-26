#!/usr/bin/env bash
# test-arm-resume-proxy.sh -- regression test for the
# HIMMEL_HEADROOM_PROXY arm-time flag added to
# scripts/handover/arm-resume.sh + scripts/lib/headroom-proxy.sh.
#
# Kept SEPARATE from the (already large) test-arm-resume.sh, same rationale
# as test-arm-resume-queue-lock.sh: this ticket's surface stays
# independently reviewable. Shares the same stubbing conventions (PATH-
# stubbed schtasks/atq/at so no real scheduler job is ever created; a
# throwaway WORKSPACE_TRUST_CONFIG/SKILL_TELEMETRY_DIR so no operator state
# is touched) and the same OSTYPE-override trick test-arm-resume.sh's
# mac_env() uses (S4/macOS block) to exercise the POSIX at/crontab code
# paths from a Windows/Git-Bash runner: a bash child process HONORS an
# inherited/exported OSTYPE even though it looks like a bash-internal
# variable (verified empirically before relying on it here).
#
# Everything below runs under --dry-run: touches no real scheduler, no real
# ~/.headroom-venv, no real network. bash-3.2-safe, ASCII-only.
#
# mode-marker lines, absolute-curl
# baking, metachar escaping proof, lib fail-open, cygpath-failure, and the
# curl-missing arm-time deactivation.
#
# Usage: bash scripts/handover/test-arm-resume-proxy.sh
# Exit:  0 = all pass, 1 = one or more failures.
set -uo pipefail
export HEADED_ARM_CPUSLICE=off

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ARM="$SCRIPT_DIR/arm-resume.sh"
LIB="$SCRIPT_DIR/../lib/headroom-proxy.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
. "$SCRIPT_DIR/../lib/fleet-slots-shield.sh"
fleet_slots_shield "$TMP" || exit 1
export ARM_RESUME_LOG_DIR="$TMP/arm-logs"
export CADENCE_USAGE_CACHE="$TMP/bank-cache.json" CLAUDE_USAGE_CACHE="$TMP/bank-cache.json"

export SKILL_TELEMETRY_DIR="$TMP/telemetry"
export WORKSPACE_TRUST_CONFIG="$TMP/claude-trust.json"
export HIMMEL_FLOW_RUNS_LEDGER="$TMP/flow-runs.jsonl"
unset HIMMEL_HEADROOM_PROXY HEADROOM_BIN 2>/dev/null || true

FAILED=0
assert_rc() {
    local label="$1" expected="$2" actual="$3"
    if [ "$actual" = "$expected" ]; then
        echo "PASS $label (rc=$actual)"
    else
        echo "FAIL $label -- expected rc=$expected, got rc=$actual"
        FAILED=$((FAILED + 1))
    fi
}
assert_contains() {
    local label="$1" needle="$2" haystack="$3"
    case "$haystack" in
        *"$needle"*) echo "PASS $label" ;;
        *) echo "FAIL $label -- output missing: $needle"
           printf '%s\n' "$haystack" | head -8 | sed 's/^/    got: /'
           FAILED=$((FAILED + 1)) ;;
    esac
}
assert_not_contains() {
    local label="$1" needle="$2" haystack="$3"
    case "$haystack" in
        *"$needle"*) echo "FAIL $label -- output unexpectedly contains: $needle"; FAILED=$((FAILED + 1)) ;;
        *) echo "PASS $label" ;;
    esac
}

WORK_REPO="$TMP/work-repo"
mkdir -p "$WORK_REPO"
git init -q "$WORK_REPO"
HANDOVER_DIR="$TMP/statedocs/handovers"
mkdir -p "$HANDOVER_DIR"
git init -q "$TMP/statedocs"
future_time() { python3 -c 'import datetime; print((datetime.datetime.now()+datetime.timedelta(minutes=30)).strftime("%H:%M"))'; }

make_handover() {
    local path="$HANDOVER_DIR/handover-$RANDOM.md"
    {
        printf -- '---\n'
        printf 'session_kind: test\n'
        printf 'resume_cwd: %s\n' "$WORK_REPO"
        printf -- '---\n'
        printf '# Test handover\n'
    } > "$path"
    printf '%s' "$path"
}

SCHED_STUB="$TMP/sched-stub"
mkdir -p "$SCHED_STUB"
cat > "$SCHED_STUB/schtasks" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
cat > "$SCHED_STUB/atq" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
cat > "$SCHED_STUB/at" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
cat > "$SCHED_STUB/powershell" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
cat > "$SCHED_STUB/claude" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$SCHED_STUB/schtasks" "$SCHED_STUB/atq" "$SCHED_STUB/at" "$SCHED_STUB/claude" "$SCHED_STUB/powershell"

HO=$(make_handover)
out=$(PATH="$SCHED_STUB:$PATH" bash "$ARM" --time "$(future_time)" --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "T1 flag-off dry-run exits 0" 0 "$rc"
assert_not_contains "T1 no ANTHROPIC_BASE_URL" "ANTHROPIC_BASE_URL" "$out"
assert_not_contains "T1 no livez check" "livez" "$out"
assert_not_contains "T1 no HEADROOM_OFFLINE" "HEADROOM_OFFLINE" "$out"
assert_not_contains "T1 no mode marker" "mode=" "$out"
assert_not_contains "T1 no detached proxy start" 'cmd /c "' "$out"

HO=$(make_handover)
out=$(HIMMEL_HEADROOM_PROXY=1 PATH="$SCHED_STUB:$PATH" bash "$ARM" --time "$(future_time)" --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "T2 flag-on dry-run exits 0" 0 "$rc"
assert_contains "T2 livez check present" "-s -m 5 http://127.0.0.1:8787/livez" "$out"
assert_contains "T2 proxy --port 8787 invoked" "proxy --port 8787" "$out"
assert_contains "T2 log path present" '.headroom-proxy.log' "$out"
assert_contains "T2 mode=proxied marker baked in" "mode=proxied" "$out"
assert_contains "T2 mode=bare-fallback marker baked in" "mode=bare-fallback" "$out"
assert_contains "T2 marker carries the arm identity" "arm=HIMMEL-Resume-" "$out"
assert_contains "T2 default headroom bin path baked in" "headroom-venv" "$out"
case "${OSTYPE:-$(uname -s 2>/dev/null)}" in
    msys*|cygwin*|win32*|MINGW*)
        assert_contains "T2 detached start line present" 'start "" /b cmd /c "' "$out"
        assert_contains "T2 ANTHROPIC_BASE_URL set" 'set "ANTHROPIC_BASE_URL=http://127.0.0.1:8787"' "$out"
        assert_contains "T2 HEADROOM_OFFLINE set" 'set "HEADROOM_OFFLINE=1"' "$out"
        assert_contains "T2 errorlevel gate present" "if errorlevel 1 (" "$out"
        assert_contains "T2 fail-open else branch present" ") else (" "$out"
        EXPECTED_CURL_WIN=$(cygpath -w "$(command -v curl)")
        assert_contains "T2 absolute curl path baked in" "\"$EXPECTED_CURL_WIN\" -s -m 5" "$out"
        ;;
    *)
        assert_contains "T2 ANTHROPIC_BASE_URL exported inline" "ANTHROPIC_BASE_URL=http://127.0.0.1:8787" "$out"
        assert_contains "T2 HEADROOM_OFFLINE exported inline" "HEADROOM_OFFLINE=1" "$out"
        EXPECTED_CURL_POSIX=$(printf '%q' "$(command -v curl)")
        assert_contains "T2 absolute curl path baked in" "$EXPECTED_CURL_POSIX -s -m 5" "$out"
        ;;
esac

(
    # shellcheck source=../lib/headroom-proxy.sh
    # shellcheck disable=SC1090,SC1091
    . "$LIB"
    ENVDIR="$TMP/envunit"
    mkdir -p "$ENVDIR"
    printf 'HIMMEL_HEADROOM_PROXY=1\n' > "$ENVDIR/.env"
    if _headroom_proxy_env_file_active "$ENVDIR"; then echo "PASS T3a plain =1 activates"; else echo "FAIL T3a plain =1"; fi
    printf 'export HIMMEL_HEADROOM_PROXY=1\n' > "$ENVDIR/.env"
    if _headroom_proxy_env_file_active "$ENVDIR"; then echo "PASS T3a export-prefixed =1 activates"; else echo "FAIL T3a export prefix"; fi
    printf 'HIMMEL_HEADROOM_PROXY=0\n' > "$ENVDIR/.env"
    if _headroom_proxy_env_file_active "$ENVDIR"; then echo "FAIL T3a =0 must NOT activate"; else echo "PASS T3a =0 stays inactive"; fi
    printf '# comment\n\nOTHER=1\nHIMMEL_HEADROOM_PROXY=1\n' > "$ENVDIR/.env"
    if _headroom_proxy_env_file_active "$ENVDIR"; then echo "PASS T3a comments/blank lines/other vars tolerated"; else echo "FAIL T3a mixed content"; fi
    printf 'HIMMEL_HEADROOM_PROXY=1\r\n' > "$ENVDIR/.env"
    if _headroom_proxy_env_file_active "$ENVDIR"; then echo "PASS T3a CRLF-terminated .env tolerated"; else echo "FAIL T3a CRLF .env"; fi
    rm -f "$ENVDIR/.env"
    if _headroom_proxy_env_file_active "$ENVDIR"; then echo "FAIL T3a missing .env must NOT activate"; else echo "PASS T3a missing .env stays inactive"; fi
) | while IFS= read -r line; do
    echo "$line"
    case "$line" in FAIL*) : > "$TMP/t3a-failed" ;; esac
done
[ -f "$TMP/t3a-failed" ] && FAILED=$((FAILED + 1))

ENVROOT="$TMP/envfallback"
mkdir -p "$ENVROOT/scripts/handover" "$ENVROOT/scripts/lib"
cp "$ARM" "$ENVROOT/scripts/handover/arm-resume.sh"
cp "$SCRIPT_DIR"/../lib/*.sh "$ENVROOT/scripts/lib/"
cp "$SCRIPT_DIR"/../lib/*.mjs "$SCRIPT_DIR"/../lib/supported-models.cjs "$SCRIPT_DIR"/../lib/policy-home.cjs "$ENVROOT/scripts/lib/"
cp "$LIB" "$ENVROOT/scripts/lib/headroom-proxy.sh"
cp -R "$SCRIPT_DIR/../lanes" "$ENVROOT/scripts/lanes"
ln -s "$(cd "$SCRIPT_DIR/../guardrails" && pwd)" "$ENVROOT/scripts/guardrails"
ln -s "$(cd "$SCRIPT_DIR/../hooks" && pwd)" "$ENVROOT/scripts/hooks"
cp "$SCRIPT_DIR/../chokepoints.json" "$ENVROOT/scripts/chokepoints.json"
mkdir -p "$ENVROOT/scripts/models"
cp "$SCRIPT_DIR/../models/prompt-targets.json" "$ENVROOT/scripts/models/prompt-targets.json"

printf 'HIMMEL_HEADROOM_PROXY=1\n' > "$ENVROOT/.env"
HO=$(make_handover)
out=$(env -u HIMMEL_HEADROOM_PROXY PATH="$SCHED_STUB:$PATH" \
    bash "$ENVROOT/scripts/handover/arm-resume.sh" --time "$(future_time)" --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "T3b .env fallback dry-run exits 0" 0 "$rc"
assert_contains "T3b .env fallback activates the proxy lines" "-s -m 5 http://127.0.0.1:8787/livez" "$(printf '%s' "$out" | tr -d '\134')"

HO=$(make_handover)
out=$(HIMMEL_HEADROOM_PROXY=0 PATH="$SCHED_STUB:$PATH" \
    bash "$ENVROOT/scripts/handover/arm-resume.sh" --time "$(future_time)" --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "T3c process-env=0 dry-run exits 0" 0 "$rc"
assert_not_contains "T3c process-env=0 overrides a truthy .env (stays inactive)" "livez" "$out"

HO=$(make_handover)
out=$(HIMMEL_HEADROOM_PROXY='' PATH="$SCHED_STUB:$PATH" \
    bash "$ENVROOT/scripts/handover/arm-resume.sh" --time "$(future_time)" --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "T3d set-but-empty process env dry-run exits 0" 0 "$rc"
assert_not_contains "T3d set-but-empty env does NOT fall through to .env" "livez" "$out"

CUSTOM_HB="$TMP/custom bin/headroom.exe"
mkdir -p "$TMP/custom bin"
case "${OSTYPE:-$(uname -s 2>/dev/null)}" in
    msys*|cygwin*|win32*|MINGW*) EXPECTED_HB=$(cygpath -w "$CUSTOM_HB") ;;
    *)                           EXPECTED_HB=$(printf '%q' "$CUSTOM_HB") ;;
esac
HO=$(make_handover)
out=$(HIMMEL_HEADROOM_PROXY=1 HEADROOM_BIN="$CUSTOM_HB" PATH="$SCHED_STUB:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "T4 HEADROOM_BIN override dry-run exits 0" 0 "$rc"
assert_contains "T4 custom headroom bin path baked into launcher" "$EXPECTED_HB" "$out"
assert_not_contains "T4 default headroom-venv path NOT used" "headroom-venv" "$out"
assert_contains "T4 arm-time WARN for a missing/non-exec HEADROOM_BIN" "not found/executable" "$out"

MBIN_DIR="$TMP/hea%dr&om"
mkdir -p "$MBIN_DIR"
MBIN="$MBIN_DIR/headroom.exe"
HO=$(make_handover)
out=$(HIMMEL_HEADROOM_PROXY=1 HEADROOM_BIN="$MBIN" PATH="$SCHED_STUB:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "T4b metachar HEADROOM_BIN dry-run exits 0" 0 "$rc"
case "${OSTYPE:-$(uname -s 2>/dev/null)}" in
    msys*|cygwin*|win32*|MINGW*)
        assert_contains "T4b percent doubled for CMD" 'hea%%dr' "$out"
        assert_contains "T4b ampersand caret-escaped for CMD" '^&om' "$out"
        ;;
    *)
        EXPECTED_MBIN=$(printf '%q' "$MBIN")
        assert_contains "T4b metachar path %q-quoted for sh" "$EXPECTED_MBIN" "$out"
        ;;
esac

MACBIN="$TMP/macbin"; mkdir -p "$MACBIN"
printf '#!/bin/sh\nexit 0\n' > "$MACBIN/claude"; chmod +x "$MACBIN/claude"
printf '#!/bin/sh\necho "at MUST NOT be called on macOS" >&2; exit 1\n' > "$MACBIN/at"; chmod +x "$MACBIN/at"
printf '#!/bin/sh\nexit 0\n' > "$MACBIN/atq"; chmod +x "$MACBIN/atq"
cat > "$MACBIN/crontab" <<'EOF'
#!/bin/sh
case "$1" in
  -l) exit 0 ;;
  -)  cat > /dev/null ;;
  *)  exit 0 ;;
esac
EOF
chmod +x "$MACBIN/crontab"
mac_env() { env PATH="$MACBIN:$PATH" OSTYPE="darwin23" "$@"; }

EXPECTED_CURL_Q=$(printf '%q' "$(command -v curl)")

HO=$(make_handover)
out=$(mac_env env HIMMEL_HEADROOM_PROXY=1 bash "$ARM" --time "$(future_time)" --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "T5a macOS/crontab flag-on dry-run exits 0" 0 "$rc"
assert_contains "T5a crontab entry" "crontab entry" "$out"
assert_contains "T5a absolute curl path in livez check" "$EXPECTED_CURL_Q -s -m 5 http://127.0.0.1:8787/livez" "$out"
assert_contains "T5a ANTHROPIC_BASE_URL inline-exported" "ANTHROPIC_BASE_URL=http://127.0.0.1:8787" "$out"
assert_contains "T5a HEADROOM_OFFLINE inline-exported" "HEADROOM_OFFLINE=1" "$out"
assert_contains "T5a proxy started detached in background" "proxy --port 8787" "$out"
assert_contains "T5a mode=proxied marker baked in" "mode=proxied" "$out"
assert_contains "T5a mode=bare-fallback marker baked in" "mode=bare-fallback" "$out"
assert_contains "T5a marker timestamp is fire-time (literal date sub)" 'arm=HIMMEL-Resume-' "$out"

HO=$(make_handover)
out=$(mac_env bash "$ARM" --time "$(future_time)" --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "T5b macOS/crontab flag-off dry-run exits 0" 0 "$rc"
assert_not_contains "T5b no ANTHROPIC_BASE_URL" "ANTHROPIC_BASE_URL" "$out"
assert_not_contains "T5b no livez check" "livez" "$out"
assert_not_contains "T5b no HEADROOM_OFFLINE" "HEADROOM_OFFLINE" "$out"
assert_not_contains "T5b no mode marker" "mode=" "$out"

LINBIN="$TMP/linbin"; mkdir -p "$LINBIN"
printf '#!/bin/sh\nexit 0\n' > "$LINBIN/atq"; chmod +x "$LINBIN/atq"
printf '#!/bin/sh\ncat >/dev/null\nexit 0\n' > "$LINBIN/at"; chmod +x "$LINBIN/at"
lin_env() { env PATH="$LINBIN:$PATH" OSTYPE="linux-gnu" "$@"; }

HO=$(make_handover)
out=$(lin_env env HIMMEL_HEADROOM_PROXY=1 bash "$ARM" --time "$(future_time)" --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "T6a linux/at flag-on dry-run exits 0" 0 "$rc"
assert_contains "T6a at -t heredoc" "would at -t" "$out"
assert_contains "T6a absolute curl path in livez check" "$EXPECTED_CURL_Q -s -m 5 http://127.0.0.1:8787/livez" "$out"
assert_contains "T6a if-curl gate present" "if $EXPECTED_CURL_Q -s -m 5" "$out"
assert_contains "T6a ANTHROPIC_BASE_URL inline-exported" "ANTHROPIC_BASE_URL=http://127.0.0.1:8787" "$out"
assert_contains "T6a HEADROOM_OFFLINE inline-exported" "HEADROOM_OFFLINE=1" "$out"
assert_contains "T6a proxy started detached in background" "proxy --port 8787" "$out"
assert_contains "T6a mode=proxied marker baked in" "mode=proxied" "$out"
assert_contains "T6a mode=bare-fallback marker baked in" "mode=bare-fallback" "$out"

HO=$(make_handover)
out=$(lin_env bash "$ARM" --time "$(future_time)" --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "T6b linux/at flag-off dry-run exits 0" 0 "$rc"
assert_not_contains "T6b no ANTHROPIC_BASE_URL" "ANTHROPIC_BASE_URL" "$out"
assert_not_contains "T6b no livez check" "livez" "$out"
assert_not_contains "T6b no HEADROOM_OFFLINE" "HEADROOM_OFFLINE" "$out"
assert_not_contains "T6b no mode marker" "mode=" "$out"

POSIX_HB="$TMP/head room/hea&droom"
mkdir -p "$TMP/head room"
EXPECTED_POSIX_HB=$(printf '%q' "$POSIX_HB")
HO=$(make_handover)
out=$(lin_env env HIMMEL_HEADROOM_PROXY=1 HEADROOM_BIN="$POSIX_HB" \
    bash "$ARM" --time "$(future_time)" --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "T6c linux/at metachar HEADROOM_BIN dry-run exits 0" 0 "$rc"
assert_contains "T6c at heredoc bakes the %q-quoted bin" "$EXPECTED_POSIX_HB proxy --port 8787" "$out"
HO=$(make_handover)
out=$(mac_env env HIMMEL_HEADROOM_PROXY=1 HEADROOM_BIN="$POSIX_HB" \
    bash "$ARM" --time "$(future_time)" --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "T6c macOS/crontab metachar HEADROOM_BIN dry-run exits 0" 0 "$rc"
assert_contains "T6c crontab entry bakes the %q-quoted bin" "$EXPECTED_POSIX_HB proxy --port 8787" "$out"

LIBFAIL="$TMP/libfail"
mkdir -p "$LIBFAIL/scripts/handover" "$LIBFAIL/scripts/lib"
cp "$ARM" "$LIBFAIL/scripts/handover/arm-resume.sh"
cp "$SCRIPT_DIR"/../lib/*.sh "$LIBFAIL/scripts/lib/"
cp "$SCRIPT_DIR"/../lib/*.mjs "$SCRIPT_DIR"/../lib/supported-models.cjs "$SCRIPT_DIR"/../lib/policy-home.cjs "$LIBFAIL/scripts/lib/"
cp -R "$SCRIPT_DIR/../lanes" "$LIBFAIL/scripts/lanes"
ln -s "$(cd "$SCRIPT_DIR/../guardrails" && pwd)" "$LIBFAIL/scripts/guardrails"
ln -s "$(cd "$SCRIPT_DIR/../hooks" && pwd)" "$LIBFAIL/scripts/hooks"
cp "$SCRIPT_DIR/../chokepoints.json" "$LIBFAIL/scripts/chokepoints.json"
mkdir -p "$LIBFAIL/scripts/models"
cp "$SCRIPT_DIR/../models/prompt-targets.json" "$LIBFAIL/scripts/models/prompt-targets.json"
rm -f "$LIBFAIL/scripts/lib/headroom-proxy.sh"
printf 'HIMMEL_HEADROOM_PROXY=1\n' > "$LIBFAIL/.env"
HO=$(make_handover)
out=$(env -u HIMMEL_HEADROOM_PROXY PATH="$SCHED_STUB:$PATH" \
    bash "$LIBFAIL/scripts/handover/arm-resume.sh" --time "$(future_time)" --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "T7a absent lib: arm still works (rc 0)" 0 "$rc"
assert_contains "T7a absent lib: source-failure WARN emitted" "headroom-proxy lib failed to load" "$out"
assert_not_contains "T7a absent lib: truthy .env fallback disabled" "livez" "$out"
HO=$(make_handover)
out=$(HIMMEL_HEADROOM_PROXY=1 PATH="$SCHED_STUB:$PATH" \
    bash "$LIBFAIL/scripts/handover/arm-resume.sh" --time "$(future_time)" --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "T7b absent lib + process env: arm exits 0" 0 "$rc"
assert_contains "T7b absent lib + process env: proxy lines present" "livez" "$out"
printf 'if [ broken\nthen (\n' > "$LIBFAIL/scripts/lib/headroom-proxy.sh"
HO=$(make_handover)
out=$(env -u HIMMEL_HEADROOM_PROXY PATH="$SCHED_STUB:$PATH" \
    bash "$LIBFAIL/scripts/handover/arm-resume.sh" --time "$(future_time)" --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "T7c broken lib: arm still works (rc 0)" 0 "$rc"
assert_contains "T7c broken lib: source-failure WARN emitted" "headroom-proxy lib failed to load" "$out"
assert_not_contains "T7c broken lib: truthy .env fallback disabled" "livez" "$out"

case "${OSTYPE:-$(uname -s 2>/dev/null)}" in
    msys*|cygwin*|win32*|MINGW*)
        REAL_CYGPATH=$(command -v cygpath)
        CYGFAIL_STUB="$TMP/cygfail-stub"
        mkdir -p "$CYGFAIL_STUB"
        {
            printf '#!/usr/bin/env bash\n'
            printf 'if [ "$#" -eq 4 ] || [ "$#" -eq 2 ]; then exec "%s" "$@"; fi\n' "$REAL_CYGPATH"
            printf 'echo "stub cygpath: refused" >&2\n'
            printf 'exit 1\n'
        } > "$CYGFAIL_STUB/cygpath"
        chmod +x "$CYGFAIL_STUB/cygpath"
        T8_TMPDIR="$TMP/t8-tmp"
        mkdir -p "$T8_TMPDIR"
        HO=$(make_handover)
        out=$(TMPDIR="$T8_TMPDIR" HIMMEL_HEADROOM_PROXY=1 PATH="$CYGFAIL_STUB:$SCHED_STUB:$PATH" \
            bash "$ARM" --time "$(future_time)" --handover "$HO" --dry-run 2>&1)
        rc=$?
        assert_rc "T8 cygpath failure on headroom conversion exits 4" 4 "$rc"
        assert_contains "T8 ERR names the failed conversion" "cygpath -w failed converting" "$out"
        if find "$T8_TMPDIR" -name 'himmel-resume.*.bat' 2>/dev/null | grep -q .; then
            echo "FAIL T8 leftover temp .bat not cleaned up"
            FAILED=$((FAILED + 1))
        else
            echo "PASS T8 no leftover temp .bat"
        fi
        ;;
    *)
        echo "SKIP T8 (cygpath failure path is Windows-only)"
        ;;
esac

PY3BIN=$(command -v python3 2>/dev/null || true)
NOCURL="$TMP/nocurl"; mkdir -p "$NOCURL"
for _f in /usr/bin/* /bin/*; do
    [ "${_f##*/}" = curl ] || ln -sf "$_f" "$NOCURL/${_f##*/}" 2>/dev/null
done
BASH_ABS=$(command -v bash)
RESTRICTED_PATH="$SCHED_STUB:$NOCURL"
[ -n "$PY3BIN" ] && [ ! -e "$NOCURL/python3" ] && RESTRICTED_PATH="$RESTRICTED_PATH:$(dirname "$PY3BIN")"
NODEBIN=$(command -v node 2>/dev/null || true)
[ -n "$NODEBIN" ] && [ ! -e "$NOCURL/node" ] && RESTRICTED_PATH="$RESTRICTED_PATH:$(dirname "$NODEBIN")"
if env PATH="$RESTRICTED_PATH" "$BASH_ABS" -c 'command -v curl' >/dev/null 2>&1; then
    echo "SKIP T9 (curl still resolvable on the restricted PATH; cannot fake a curl-less arm here)"
else
    HO=$(make_handover)
    out=$(env PATH="$RESTRICTED_PATH" HIMMEL_HEADROOM_PROXY=1 \
        "$BASH_ABS" "$ARM" --time "$(future_time)" --handover "$HO" --dry-run 2>&1)
    rc=$?
    assert_rc "T9 curl-missing arm still exits 0" 0 "$rc"
    assert_contains "T9 arm-time WARN about missing curl" "curl not on PATH" "$out"
    assert_not_contains "T9 launcher emitted WITHOUT the proxy block" "/livez" "$out"
    assert_not_contains "T9 no mode marker without the proxy block" "mode=" "$out"
fi

CS_BASH=""
for _b in /usr/bin/bash /bin/bash; do [ -x "$_b" ] && { CS_BASH="$_b"; break; }; done
CS="$TMP/cs"
mkdir -p "$CS/cg/user.slice/user-$UID.slice/user@$UID.service"
printf '%s\n' "cpuset cpu io memory pids" > "$CS/cg/user.slice/user-$UID.slice/user@$UID.service/cgroup.controllers"
printf '#!%s\nprintf "%%s\\n" "$*" >> "%s/busctl-calls"\nexit 0\n' "$CS_BASH" "$CS" > "$CS/busctl"
# shellcheck disable=SC2016  # the stub's $ expands when the stub runs
printf '#!%s\nprintf "x\\n" >> "%s/timeout-calls"\nwhile [ "${1:-}" = -k ]; do shift 3; done\nexec "$@"\n' "$CS_BASH" "$CS" > "$CS/timeout"
chmod 755 "$CS/busctl" "$CS/timeout"
CS_SD="$(cd -P "$(dirname "$ARM")" && pwd -P)"
CS_WRAP="$CS_SD/fleet-slice-exec.sh"

NOAT="$TMP/noat"; mkdir -p "$NOAT"
for _f in /usr/bin/* /bin/*; do
    case "${_f##*/}" in at|atq|atrm|batch|crontab|claude) ;; *) ln -sf "$_f" "$NOAT/${_f##*/}" 2>/dev/null ;; esac
done
CS_LINBIN="$TMP/cs-linbin"; mkdir -p "$CS_LINBIN"
cp "$MACBIN/claude" "$MACBIN/atq" "$MACBIN/crontab" "$CS_LINBIN/"
ln -sf "$(command -v python3)" "$NOAT/python3"
ln -sf "$(command -v node)" "$NOAT/node"
ln -sf "$(command -v jq)" "$NOAT/jq"
CS_CLAUDE_Q=$(printf '%q' "$CS_LINBIN/claude")
HO=$(make_handover)
out=$(env -u HEADED_ARM_CPUSLICE HEADED_ARM_BUSCTL="$CS/busctl" HEADED_ARM_TIMEOUT="$CS/timeout" HEADED_ARM_CGROUP_ROOT="$CS/cg" \
    PATH="$CS_LINBIN:$NOAT" OSTYPE=linux-gnu HIMMEL_HEADROOM_PROXY=1 bash "$ARM" --time "$(future_time)" --handover "$HO" --dry-run --no-automerge 2>&1)
rc=$?
assert_rc "CS1 a Linux proxied crontab dry-run exits 0" 0 "$rc"
assert_contains "CS1 the proxied tail opens with the _himmel_fleet definition" "_himmel_fleet() { if [ -r $CS_WRAP ]; then $CS_BASH -p $CS_WRAP $CS/busctl $CS/timeout " "$out"
assert_contains "CS1 the proxied call goes through _himmel_fleet" "HEADROOM_OFFLINE=1 _himmel_fleet $CS_CLAUDE_Q " "$out"
assert_eq() { if [ "$3" = "$2" ]; then echo "PASS $1"; else echo "FAIL $1 -- expected [$2], got [$3]"; FAILED=$((FAILED + 1)); fi; }
assert_eq "CS1 both claude calls (proxied and bare fallback) go through _himmel_fleet" "2" "$(printf '%s\n' "$out" | grep -o "_himmel_fleet $CS_CLAUDE_Q" | grep -c .)"
assert_not_contains "CS1 no claude call bypasses the function" "; $CS_CLAUDE_Q " "$out"

if [ "$FAILED" -gt 0 ]; then
    echo "---"
    echo "FAIL $FAILED case(s)"
    exit 1
fi
echo "---"
echo "PASS all cases"
exit 0
