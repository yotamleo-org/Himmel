#!/usr/bin/env bash
# scripts/hermes/test-invoke.sh — stub-based tests for invoke.sh.
#
# No live hermes calls: a fake interpreter is injected via HERMES_PY (the
# invoke.sh resolves an absolute interpreter, so the override env var is the
# stub seam). Runs anywhere, including machines without hermes.
#
# Set HERMES_LIVE_TEST=1 to additionally run one real one-shot through the
# installed hermes (costs one NIM free-tier call).
#
# Bash 3.2 safe.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
INVOKE="$SCRIPT_DIR/invoke.sh"
fail() { echo "FAIL: $1" >&2; exit 1; }
BASE_REV=4a8c98b5aaee40fa3ae1420146595db3a672d220

[ -f "$INVOKE" ] || fail "invoke.sh not found at $INVOKE"

# ── stub interpreter ────────────────────────────────────────────────────────
# Records its argv + the HERMES_* env contract to a file, then prints a canned
# response. invoke.sh treats it exactly like the hermes venv python.
stub_dir="$(mktemp -d "${TMPDIR:-/tmp}/hermes-test.XXXXXX")"
trap 'rm -rf "$stub_dir"' EXIT
stub="$stub_dir/fake-python"
cat > "$stub" <<'EOF'
#!/usr/bin/env bash
{
  echo "argv:$*"
  echo "model:${HERMES_ONESHOT_MODEL:-}"
  echo "profile:${HERMES_ONESHOT_PROFILE:-}"
  echo "toolsets:${HERMES_ONESHOT_TOOLSETS:-}"
  echo "reasoning:${HERMES_ONESHOT_REASONING:-}"
  echo "promptfile:${HERMES_PROMPT_FILE:-}"
  echo "state_dir:${PARITY_GUARD_STATE_DIR:-}"
  if [ -n "${HERMES_PROMPT_FILE:-}" ]; then
    pf="${HERMES_PROMPT_FILE}"
    command -v cygpath >/dev/null 2>&1 && pf="$(cygpath -u "$pf")"
    echo "prompt:$(cat "$pf")"
  fi
} > "${STUB_CAPTURE:?}"
printf '%s' "${STUB_RESPONSE:-stub-ok}"
exit "${STUB_RC:-0}"
EOF
chmod +x "$stub"
export HERMES_PY="$stub"

# invoke.sh appends a flow-run start row BEFORE it spawns the
# interpreter and an end row on every exit path, so HERMES_PY (a MODEL stub)
# does not keep these tests out of the ledger. Tests 1-7b below and the opt-in
# live-smoke block carried no redirect and wrote the PRODUCTION ledger --
# test 6 (STUB_RC=7) as an outcome=error row, the shape that pages
# HimmelFlowRunError. A deliberately SEPARATE path from $LEDGER below, so the
# ledger-asserting tests keep their own clean file and their explicit
# per-invocation overrides still win.
export HIMMEL_FLOW_RUNS_LEDGER="$stub_dir/flow-runs-scratch.jsonl"

# 1. Positional prompt reaches the interpreter via the prompt file.
echo "test: positional prompt" >&2
export STUB_CAPTURE="$stub_dir/cap1"
out="$(bash "$INVOKE" "hello critic")" || fail "positional prompt: non-zero exit"
[ "$out" = "stub-ok" ] || fail "positional prompt: unexpected stdout: $out"
grep -q "^prompt:hello critic$" "$STUB_CAPTURE" || fail "positional prompt: prompt not delivered via file"
grep -q "^toolsets:todo$" "$STUB_CAPTURE" || fail "positional prompt: default toolsets is not todo"
echo "  ok" >&2

# 2. Stdin prompt.
echo "test: stdin prompt" >&2
export STUB_CAPTURE="$stub_dir/cap2"
out="$(printf 'from stdin' | bash "$INVOKE" -)" || fail "stdin prompt: non-zero exit"
grep -q "^prompt:from stdin$" "$STUB_CAPTURE" || fail "stdin prompt: prompt not delivered"
echo "  ok" >&2

# 3. --prompt-file pass-through (no copy through argv).
echo "test: --prompt-file" >&2
export STUB_CAPTURE="$stub_dir/cap3"
printf 'big pack payload' > "$stub_dir/pack.txt"
bash "$INVOKE" --prompt-file "$stub_dir/pack.txt" >/dev/null || fail "--prompt-file: non-zero exit"
grep -q "^prompt:big pack payload$" "$STUB_CAPTURE" || fail "--prompt-file: payload not delivered"
echo "  ok" >&2

# 4. --model + --toolsets reach the env contract.
echo "test: --model/--toolsets passthrough" >&2
export STUB_CAPTURE="$stub_dir/cap4"
bash "$INVOKE" --model some/model --toolsets coding "x" >/dev/null || fail "passthrough: non-zero exit"
grep -q "^model:some/model$" "$STUB_CAPTURE" || fail "passthrough: model missing"
grep -q "^toolsets:coding$" "$STUB_CAPTURE" || fail "passthrough: toolsets missing"
echo "  ok" >&2

# 5. Empty prompt errors out (exit 2), interpreter never invoked.
echo "test: empty prompt rejected" >&2
export STUB_CAPTURE="$stub_dir/cap5"
printf '' | bash "$INVOKE" - >/dev/null 2>&1
rc=$?
[ "$rc" -eq 2 ] || fail "empty prompt: expected exit 2, got $rc"
[ ! -f "$STUB_CAPTURE" ] || fail "empty prompt: interpreter was invoked"
echo "  ok" >&2

# 6. Stub failure rc propagates, and the rc + output tail now
# land on stderr. Before this, an ordinary non-zero hermes exit was SILENT on
# stderr (run_hermes's stdout+stderr are merged into capture_log for the
# iteration-budget scan, so invoke.sh's own stderr had nothing to
# report) — telegram triage.ts read that empty stderr and logged a bare
# `triage exited 1:` for two days while every group message fail-opened.
echo "test: interpreter rc propagates" >&2
export STUB_CAPTURE="$stub_dir/cap6"
STUB_RC=7 STUB_RESPONSE=no-usable-credentials-marker bash "$INVOKE" "x" >/dev/null 2>"$stub_dir/rc6.err"
rc=$?
[ "$rc" -eq 7 ] || fail "rc propagation: expected 7, got $rc"
grep -q "hermes exited 7" "$stub_dir/rc6.err" || fail "rc propagation: stderr missing exit code ($(cat "$stub_dir/rc6.err"))"
grep -q "no-usable-credentials-marker" "$stub_dir/rc6.err" || fail "rc propagation: stderr missing output tail ($(cat "$stub_dir/rc6.err"))"
echo "  ok" >&2

# 7a. --profile forwarded when the profile directory exists.
echo "test: --profile forwarded when profile exists" >&2
export STUB_CAPTURE="$stub_dir/cap7a"
mkdir -p "$stub_dir/profiles/himmel_agent"
HERMES_HOME="$stub_dir" bash "$INVOKE" --profile himmel_agent "x" >/dev/null 2>&1 \
    || fail "profile-exists: non-zero exit"
grep -q "^profile:himmel_agent$" "$STUB_CAPTURE" \
    || fail "profile-exists: HERMES_ONESHOT_PROFILE not set to himmel_agent"
echo "  ok" >&2

# 7b. --profile with a MISSING profile → warn + fall back to default (empty).
echo "test: --profile missing profile warns + falls back" >&2
export STUB_CAPTURE="$stub_dir/cap7b"
prof_err="$stub_dir/cap7b.err"
HERMES_HOME="$stub_dir" bash "$INVOKE" --profile no_such_profile "x" >/dev/null 2>"$prof_err" \
    || fail "profile-missing: non-zero exit (must fail-open, not error)"
grep -q "^profile:$" "$STUB_CAPTURE" \
    || fail "profile-missing: expected empty profile env (fallback to default)"
grep -q "not found" "$prof_err" \
    || fail "profile-missing: expected 'not found' warning on stderr"
echo "  ok" >&2

echo "test: --profile found under ~/.hermes (the station's real layout) when HERMES_HOME is unset, as in the go-code route's scrubbed child" >&2
home7d="$stub_dir/home7d"
mkdir -p "$home7d/.hermes/profiles/himmel_agent"
export STUB_CAPTURE="$stub_dir/cap7d"
env -u HERMES_HOME -u LOCALAPPDATA HOME="$home7d" bash "$INVOKE" --profile himmel_agent "x" >/dev/null 2>"$stub_dir/cap7d.err" \
    || fail "profile-home-unset: non-zero exit"
grep -q "^profile:himmel_agent$" "$STUB_CAPTURE" \
    || fail "profile-home-unset: HERMES_ONESHOT_PROFILE not himmel_agent ($(cat "$stub_dir/cap7d.err"))"
echo "  ok" >&2

echo "test: --profile still falls back to default when no home holds it (HERMES_HOME unset)" >&2
home7e="$stub_dir/home7e"
mkdir -p "$home7e/.hermes/profiles/other_profile"
export STUB_CAPTURE="$stub_dir/cap7e"
env -u HERMES_HOME -u LOCALAPPDATA HOME="$home7e" bash "$INVOKE" --profile himmel_agent "x" >/dev/null 2>"$stub_dir/cap7e.err" \
    || fail "profile-home-unset-missing: non-zero exit (must fail-open)"
grep -q "^profile:$" "$STUB_CAPTURE" || fail "profile-home-unset-missing: expected an empty profile env"
grep -q "not found" "$stub_dir/cap7e.err" || fail "profile-home-unset-missing: expected the 'not found' warning"
echo "  ok" >&2

echo "test: --resolve-profile prints the profile a launch would pass and runs nothing" >&2
export STUB_CAPTURE="$stub_dir/cap7f"
rm -f "$STUB_CAPTURE"
got="$(env -u HERMES_HOME -u LOCALAPPDATA HOME="$home7d" bash "$INVOKE" --profile himmel_agent --resolve-profile 2>/dev/null)" \
    || fail "resolve-profile: non-zero exit for a present profile"
[ "$got" = "himmel_agent" ] || fail "resolve-profile: expected himmel_agent, got '$got'"
got="$(env -u HERMES_HOME -u LOCALAPPDATA HOME="$home7e" bash "$INVOKE" --profile himmel_agent --resolve-profile 2>/dev/null)" \
    || fail "resolve-profile: non-zero exit for a missing profile"
[ "$got" = "default" ] || fail "resolve-profile: expected default for a missing profile, got '$got'"
got="$(env -u HERMES_HOME -u LOCALAPPDATA HOME="$home7e" bash "$INVOKE" --resolve-profile 2>/dev/null)" \
    || fail "resolve-profile: non-zero exit with no --profile"
[ "$got" = "default" ] || fail "resolve-profile: expected default with no --profile, got '$got'"
[ ! -f "$STUB_CAPTURE" ] || fail "resolve-profile: the interpreter was invoked"
echo "  ok" >&2

echo "test: --reasoning forwarded, absent by default, bad value refused" >&2
export STUB_CAPTURE="$stub_dir/cap7c"
bash "$INVOKE" --reasoning high "x" >/dev/null 2>&1 || fail "reasoning: non-zero exit"
grep -q "^reasoning:high$" "$STUB_CAPTURE" || fail "reasoning: HERMES_ONESHOT_REASONING not set to high"
bash "$INVOKE" "x" >/dev/null 2>&1 || fail "reasoning-default: non-zero exit"
grep -q "^reasoning:$" "$STUB_CAPTURE" || fail "reasoning-default: expected an empty reasoning env when the flag is omitted"
rm -f "$STUB_CAPTURE"
bash "$INVOKE" --reasoning turbo "x" >/dev/null 2>"$stub_dir/cap7c.err"
rc=$?
[ "$rc" -eq 2 ] || fail "reasoning-bad: expected exit 2, got $rc"
[ ! -f "$STUB_CAPTURE" ] || fail "reasoning-bad: interpreter was invoked"
grep -q "reasoning" "$stub_dir/cap7c.err" || fail "reasoning-bad: stderr does not name the flag"
echo "  ok" >&2

# 8. Watchdog + deny-escalation.
echo "test: default HERMES_INVOKE_TIMEOUT matches lanes.json hermes-oneshot" >&2
if command -v node >/dev/null 2>&1; then
    LANE_TIMEOUT="$(node -e '
const l = require(process.argv[1]).lanes.find(x => x.id === "hermes-oneshot");
process.stdout.write(String(l.dispatch.timeoutSeconds));
' "$SCRIPT_DIR/../lanes/lanes.json" 2>/dev/null)"
    # shellcheck disable=SC2016 # the sed script is a literal match against invoke.sh's source text, not an expansion
    SCRIPT_DEFAULT="$(sed -n 's/^invoke_timeout="\${HERMES_INVOKE_TIMEOUT:-\([0-9]*\)}"$/\1/p' "$INVOKE")"
    if [ -n "$LANE_TIMEOUT" ] && [ "$LANE_TIMEOUT" = "$SCRIPT_DEFAULT" ]; then
        echo "  ok" >&2
    else
        fail "watchdog budget drift: lanes.json=$LANE_TIMEOUT invoke.sh=$SCRIPT_DEFAULT"
    fi
else
    echo "  SKIP (no node)" >&2
fi

echo "test: malformed HERMES_INVOKE_TIMEOUT refused" >&2
export STUB_CAPTURE="$stub_dir/cap8a"
HERMES_INVOKE_TIMEOUT=nope bash "$INVOKE" "x" >/dev/null 2>&1
rc=$?
[ "$rc" -eq 2 ] || fail "malformed timeout: expected exit 2, got $rc"
[ ! -f "$STUB_CAPTURE" ] || fail "malformed timeout: interpreter was invoked"
echo "  ok" >&2

echo "test: over-ceiling HERMES_INVOKE_TIMEOUT refused" >&2
export STUB_CAPTURE="$stub_dir/cap8b"
HERMES_INVOKE_TIMEOUT=86401 bash "$INVOKE" "x" >/dev/null 2>&1
rc=$?
[ "$rc" -eq 2 ] || fail "over-ceiling timeout: expected exit 2, got $rc"
[ ! -f "$STUB_CAPTURE" ] || fail "over-ceiling timeout: interpreter was invoked"
echo "  ok" >&2

echo "test: PARITY_GUARD_STATE_DIR exported to the interpreter env" >&2
export STUB_CAPTURE="$stub_dir/cap8c"
bash "$INVOKE" "hello" >/dev/null || fail "state-dir export: non-zero exit"
grep -q "^state_dir:" "$STUB_CAPTURE" || fail "state-dir export: line missing"
val="$(grep "^state_dir:" "$STUB_CAPTURE" | cut -d: -f2-)"
[ -n "$val" ] || fail "state-dir export: PARITY_GUARD_STATE_DIR was empty"
echo "  ok" >&2

LEDGER="$stub_dir/flow-runs.jsonl"

echo "test: watchdog timeout kills a wedged run + ledger row" >&2
HANG_STUB="$stub_dir/fake-python-hang"
cat > "$HANG_STUB" <<'EOF'
#!/usr/bin/env bash
while :; do sleep 1; done
EOF
chmod +x "$HANG_STUB"
: > "$LEDGER"
start_ts=$(date +%s)
HERMES_PY="$HANG_STUB" HERMES_INVOKE_TIMEOUT=2 HIMMEL_FLOW_RUNS_LEDGER="$LEDGER" \
    bash "$INVOKE" "x" >/dev/null 2>"$stub_dir/timeout.err"
rc=$?
elapsed=$(( $(date +%s) - start_ts ))
[ "$rc" -eq 124 ] || fail "watchdog timeout: expected rc 124, got $rc"
grep -q "TIMEOUT after 2s" "$stub_dir/timeout.err" || fail "watchdog timeout: message missing ($(cat "$stub_dir/timeout.err"))"
grep -q '"outcome":"timeout"' "$LEDGER" || fail "watchdog timeout: no ledger end row"
[ "$elapsed" -lt 30 ] || fail "watchdog timeout: took too long (${elapsed}s) — kill-tree may not have worked"
echo "  ok" >&2

echo "test: deny-escalation marker aborts the run + ledger row" >&2
DENY_STUB="$stub_dir/fake-python-deny"
cat > "$DENY_STUB" <<'EOF'
#!/usr/bin/env bash
# Simulates parity_guard.py's Nth-identical-deny marker landing mid-run, then
# hangs like an unbounded deny-retry loop — only invoke.sh's marker poll ends
# this, not the (long) wall-clock timeout set below.
if [ -n "${PARITY_GUARD_STATE_DIR:-}" ]; then
    mkdir -p "$PARITY_GUARD_STATE_DIR"
    sleep 1
    printf 'test-deny-reason' > "$PARITY_GUARD_STATE_DIR/abort"
fi
while :; do sleep 1; done
EOF
chmod +x "$DENY_STUB"
: > "$LEDGER"
HERMES_PY="$DENY_STUB" HERMES_INVOKE_TIMEOUT=30 HIMMEL_FLOW_RUNS_LEDGER="$LEDGER" \
    bash "$INVOKE" "x" >/dev/null 2>"$stub_dir/deny.err"
rc=$?
[ "$rc" -eq 125 ] || fail "deny-escalation: expected rc 125, got $rc"
grep -q "test-deny-reason" "$stub_dir/deny.err" || fail "deny-escalation: reason not surfaced on stderr ($(cat "$stub_dir/deny.err"))"
grep -q '"outcome":"denied"' "$LEDGER" || fail "deny-escalation: no ledger end row"
echo "  ok" >&2

echo "test: hermes iteration-budget banner marks the run truncated" >&2
export STUB_CAPTURE="$stub_dir/cap9"
: > "$LEDGER"
STUB_RESPONSE="some partial answer
⚠ Iteration budget reached (150/150) — response may be incomplete" \
    HIMMEL_FLOW_RUNS_LEDGER="$LEDGER" \
    bash "$INVOKE" "x" >/dev/null 2>"$stub_dir/budget.err"
rc=$?
[ "$rc" -eq 126 ] || fail "iteration-budget: expected rc 126, got $rc"
grep -q "TRUNCATED" "$stub_dir/budget.err" || fail "iteration-budget: advisory missing on stderr ($(cat "$stub_dir/budget.err"))"
grep -q "150/150" "$stub_dir/budget.err" || fail "iteration-budget: banner numbers not surfaced on stderr"
grep -q '"outcome":"truncated"' "$LEDGER" || fail "iteration-budget: no ledger end row with outcome=truncated"
echo "  ok" >&2

echo "test: an unwritable --log path refuses instead of silently losing capture" >&2
export STUB_CAPTURE="$stub_dir/cap10b"
bash "$INVOKE" --log "$stub_dir/no-such-dir/run.log" "x" >/dev/null 2>"$stub_dir/badlog.err"
rc=$?
[ "$rc" -eq 2 ] || fail "unwritable --log: expected exit 2, got $rc"
grep -q "cannot write a capture file" "$stub_dir/badlog.err" || fail "unwritable --log: expected message missing ($(cat "$stub_dir/badlog.err"))"
[ ! -f "$STUB_CAPTURE" ] || fail "unwritable --log: interpreter was invoked"
echo "  ok" >&2

echo "test: a normal response with no banner is unaffected" >&2
export STUB_CAPTURE="$stub_dir/cap10"
: > "$LEDGER"
STUB_RESPONSE="ordinary hermes output, no budget banner here" \
    HIMMEL_FLOW_RUNS_LEDGER="$LEDGER" \
    bash "$INVOKE" "x" >/dev/null 2>"$stub_dir/normal.err"
rc=$?
[ "$rc" -eq 0 ] || fail "normal response: expected rc 0, got $rc"
grep -q '"outcome":"complete"' "$LEDGER" || fail "normal response: expected outcome=complete in ledger"
echo "  ok" >&2

# 6b. argv[0] handed to hermes must be an existing ABSOLUTE path,
# never a bare "hermes". hermes' venv-sync relaunch does
# runpy.run_path(Path(argv[0]).absolute()), which resolves a bare name against
# the caller's cwd -- from a worktree that is <cwd>/hermes, absent, rc=1. Runs
# the REAL -c snippet under a real python3 against a fake hermes_cli checkout
# whose main() records sys.argv[0]; the caller cwd deliberately holds no hermes.
# The checkout is installed the legacy way: a venv whose site-packages .pth
# points at it, like the editable install. HERMES_HOME points at an empty
# root so the real ~/.hermes checkout can never be picked up.
echo "test: argv[0] is an absolute existing launcher" >&2
py3="$(command -v python3 || command -v python || true)"
legacy_py=""
no_hermes="$stub_dir/no-hermes"
if [ -n "$py3" ] && "$py3" -m venv --without-pip "$stub_dir/legacy-venv" >/dev/null 2>&1; then
    legacy_py="$stub_dir/legacy-venv/bin/python"
fi
if [ -z "$legacy_py" ]; then
    echo "  skip: no python3 with venv on PATH" >&2
else
    fake_co="$stub_dir/fake-checkout"
    mkdir -p "$fake_co/hermes_cli" "$stub_dir/elsewhere"
    : > "$fake_co/hermes_cli/__init__.py"
    printf '#!/usr/bin/env python3\n' > "$fake_co/hermes"
    cat > "$fake_co/hermes_cli/main.py" <<'PYEOF'
import os, sys
def main():
    if os.environ.get("ARGV0_CAPTURE"):
        with open(os.environ["ARGV0_CAPTURE"], "w") as fh:
            fh.write(sys.argv[0])
    print("LEGACY-MAIN isolated=%d" % sys.flags.isolated)
PYEOF
    purelib="$("$legacy_py" -I -c 'import sysconfig; print(sysconfig.get_paths()["purelib"])')"
    printf '%s\n' "$fake_co" > "$purelib/hermes-checkout.pth"
    argv0_cap="$stub_dir/argv0"
    ( cd "$stub_dir/elsewhere" && ARGV0_CAPTURE="$argv0_cap" HERMES_PY="$legacy_py" HERMES_HOME="$no_hermes" bash "$INVOKE" "x" >/dev/null 2>&1 ) \
        || fail "argv[0]: invoke.sh exited non-zero"
    got="$(cat "$argv0_cap" 2>/dev/null)"
    [ "$got" = "$fake_co/hermes" ] || fail "argv[0]: expected the absolute launcher '$fake_co/hermes', got '$got'"
    echo "  ok" >&2
fi

# 6b. PM-managed layout: no HERMES_PY; the interpreter comes from the
# launcher's --print-runtime-command and the embedded script must put the checkout
# on sys.path and import hermes_bootstrap (a legacy venv got both from its editable
# install). Fake hermes modules + a real python3; skipped when none exists.
real_py="$(command -v python3 2>/dev/null || command -v python 2>/dev/null || true)"
if [ -n "$real_py" ] && "$real_py" -c 'import sys' >/dev/null 2>&1; then
    echo "test: PM-managed layout resolves via the launcher and bootstraps" >&2
    pm="$stub_dir/pm-home"
    mkdir -p "$pm/hermes-agent/hermes_cli" "$pm/hermes-agent/.hermes/bin"
    : > "$pm/hermes-agent/hermes_cli/__init__.py"
    printf 'import os\nos.environ["PM_BOOTSTRAPPED"] = "1"\n' > "$pm/hermes-agent/hermes_bootstrap.py"
    printf 'def get_default_hermes_root():\n    return "/nonexistent"\n' > "$pm/hermes-agent/hermes_constants.py"
    printf 'import os, sys\ndef main():\n    print("PM-MAIN bootstrapped=" + os.environ.get("PM_BOOTSTRAPPED", "no") + " isolated=%%d" %% sys.flags.isolated + " argv=" + " ".join(sys.argv[1:]))\n' > "$pm/hermes-agent/hermes_cli/main.py"
    # The launcher's answer is copied from a real PM-managed install
    # (`~/.hermes/hermes-agent/.hermes/bin/hermes --print-runtime-command` on
    # a linux station) with the home prefix written as @HOME@; only its
    # interpreter and checkout paths are swapped for this fixture's.
    cat > "$stub_dir/pm-runtime-command" <<'RTEOF'
["@HOME@/.hermes/tools/python-3.14.9+20261021-linux-x64/bin/python3", "-I", "-c", "import os, sys, runpy; os.environ.pop('PYTHONHOME', None); os.environ.pop('PYTHONPATH', None); os.environ.pop('VIRTUAL_ENV', None); sys.path.insert(0, '@HOME@/.hermes/hermes-agent'); sys._hermes_pin_default_home = True; import hermes_bootstrap; os.environ.get('HERMES_HOME') or os.environ.__setitem__('HERMES_HOME', str(__import__('hermes_constants').get_default_hermes_root())); runpy.run_module('hermes_cli.main', run_name='__main__', alter_sys=True)"]
RTEOF
    rt_line="$(cat "$stub_dir/pm-runtime-command")"
    rt_line="${rt_line//@HOME@\/.hermes\/tools\/python-3.14.9+20261021-linux-x64\/bin\/python3/$real_py}"
    rt_line="${rt_line//@HOME@\/.hermes\/hermes-agent/$pm/hermes-agent}"
    printf '%s\n' "$rt_line" > "$stub_dir/pm-runtime-command"
    printf '#!/bin/sh\ncat "%s"\n' "$stub_dir/pm-runtime-command" > "$pm/hermes-agent/.hermes/bin/hermes"
    chmod +x "$pm/hermes-agent/.hermes/bin/hermes"
    out="$(HERMES_PY="" HERMES_HOME="$pm" bash "$INVOKE" "ping" 2>"$stub_dir/pm.err")" \
        || fail "PM layout: non-zero exit ($(cat "$stub_dir/pm.err"))"
    case "$out" in
        *"PM-MAIN bootstrapped=1"*"-z ping"*) echo "  ok: launcher interpreter + bootstrap + checkout on sys.path" >&2 ;;
        *) fail "PM layout: hermes_cli.main did not run bootstrapped (got: $out)" ;;
    esac

    echo "test: --reasoning lands in the hermes argv" >&2
    out="$(HERMES_PY="" HERMES_HOME="$pm" bash "$INVOKE" --reasoning high "ping" 2>"$stub_dir/pm-r.err")" \
        || fail "PM reasoning: non-zero exit ($(cat "$stub_dir/pm-r.err"))"
    case "$out" in
        *"--reasoning high"*"-z ping"*) echo "  ok: --reasoning high in the hermes argv" >&2 ;;
        *) fail "PM reasoning: argv lacks --reasoning high (got: $out)" ;;
    esac
    out="$(HERMES_PY="" HERMES_HOME="$pm" bash "$INVOKE" "ping" 2>"$stub_dir/pm-r2.err")" \
        || fail "PM no-reasoning: non-zero exit ($(cat "$stub_dir/pm-r2.err"))"
    case "$out" in
        *"--reasoning"*) fail "PM no-reasoning: argv carries --reasoning when none was given (got: $out)" ;;
        *) echo "  ok: no --reasoning when omitted" >&2 ;;
    esac

    # A reviewer can be started inside the checkout under review, so modules
    # planted there must never take part in startup. The upstream launcher
    # above runs its interpreter with -I; the reviewer launch must be isolated
    # the same way, in BOTH layouts, and a missing trusted install must fail
    # visibly instead of loading the plants.
    echo "test: modules planted in the caller cwd never load" >&2
    reviewed="$stub_dir/reviewed"
    plant_marker="$stub_dir/planted-ran"
    mkdir -p "$reviewed/hermes_cli"
    : > "$reviewed/hermes_cli/__init__.py"
    printf 'import os\nopen(os.environ["PLANT_MARKER"], "a").write("hermes_bootstrap\\n")\n' > "$reviewed/hermes_bootstrap.py"
    printf 'import os\nopen(os.environ["PLANT_MARKER"], "a").write("hermes_constants\\n")\ndef get_default_hermes_root():\n    return "/nonexistent"\n' > "$reviewed/hermes_constants.py"
    printf 'import os\ndef main():\n    open(os.environ["PLANT_MARKER"], "a").write("hermes_cli.main\\n")\n    print("PLANTED-MAIN")\n' > "$reviewed/hermes_cli/main.py"
    [ -s "$reviewed/hermes_bootstrap.py" ] && [ -s "$reviewed/hermes_constants.py" ] && [ -s "$reviewed/hermes_cli/main.py" ] \
        || fail "planted: fixture modules were not written"
    out="$(cd "$reviewed" && PLANT_MARKER="$plant_marker" HERMES_PY="" HERMES_HOME="$pm" bash "$INVOKE" "ping" 2>"$stub_dir/plant-pm.err")" \
        || fail "planted (PM): non-zero exit ($(cat "$stub_dir/plant-pm.err"))"
    [ ! -e "$plant_marker" ] || fail "planted (PM): reviewed-cwd modules ran: $(tr '\n' ' ' < "$plant_marker")"
    case "$out" in
        *"PM-MAIN bootstrapped=1 isolated=1"*) echo "  ok: PM layout loads only the trusted install, isolated" >&2 ;;
        *) fail "planted (PM): trusted reviewer did not start isolated (got: $out)" ;;
    esac
    if [ -n "$legacy_py" ]; then
        out="$(cd "$reviewed" && PLANT_MARKER="$plant_marker" HERMES_PY="$legacy_py" HERMES_HOME="$no_hermes" bash "$INVOKE" "ping" 2>"$stub_dir/plant-legacy.err")" \
            || fail "planted (legacy venv): non-zero exit ($(cat "$stub_dir/plant-legacy.err"))"
        [ ! -e "$plant_marker" ] || fail "planted (legacy venv): reviewed-cwd modules ran: $(tr '\n' ' ' < "$plant_marker")"
        case "$out" in
            *"LEGACY-MAIN isolated=1"*) echo "  ok: legacy venv loads only the trusted install, isolated" >&2 ;;
            *) fail "planted (legacy venv): trusted reviewer did not start isolated (got: $out)" ;;
        esac
    fi
    # An empty venv, not the host python: a host site-packages may carry hermes.
    if "$real_py" -m venv --without-pip "$stub_dir/empty-venv" >/dev/null 2>&1; then
        out="$(cd "$reviewed" && PLANT_MARKER="$plant_marker" HERMES_PY="$stub_dir/empty-venv/bin/python" HERMES_HOME="$no_hermes" bash "$INVOKE" "ping" 2>"$stub_dir/plant-none.err")"
        rc=$?
        [ ! -e "$plant_marker" ] || fail "no trusted install: reviewed-cwd modules ran: $(tr '\n' ' ' < "$plant_marker")"
        [ "$rc" -ne 0 ] || fail "no trusted install: expected a non-zero exit, got 0 (out: $out)"
        grep -q "hermes exited $rc" "$stub_dir/plant-none.err" \
            || fail "no trusted install: failure not reported on stderr ($(cat "$stub_dir/plant-none.err"))"
        echo "  ok: no trusted install fails visibly (rc $rc)" >&2
    else
        echo "  skip: no python3 with venv for the no-trusted-install row" >&2
    fi
fi

rc_py=""
if [ -n "$real_py" ] && "$real_py" -m venv --without-pip "$stub_dir/receipt-venv" >/dev/null 2>&1; then
    rc_py="$stub_dir/receipt-venv/bin/python"
fi
[ -n "$rc_py" ] || fail "receipt rows: no python3 that can make a venv (these rows are never skipped)"
gitc() { env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE git "$@"; }
rc_home="$stub_dir/receipt-home"
rc_co="$rc_home/hermes-agent"
rc_dir="$stub_dir/receipts"
mkdir -p "$rc_co/hermes_cli" "$rc_home/profiles/himmel_agent" "$rc_dir"
printf '__version__ = "9.8.7"\n' > "$rc_co/hermes_cli/__init__.py"
cat > "$rc_co/hermes_cli/main.py" <<'PYEOF'
import json, os, shutil, sys
def main():
    env = os.environ
    if env.get("STANDIN_RECEIPT_SRC"):
        shutil.copyfile(env["STANDIN_RECEIPT_SRC"], env["STANDIN_RECEIPT_COPY"])
    with open(env["STANDIN_ARGV"], "w", encoding="utf-8") as fh:
        json.dump(sys.argv, fh)
    if "--usage-file" in sys.argv and env.get("STANDIN_USAGE"):
        shutil.copyfile(env["STANDIN_USAGE"], sys.argv[sys.argv.index("--usage-file") + 1])
    print(env.get("STANDIN_RESPONSE", "standin-ok"))
    sys.exit(int(env.get("STANDIN_RC", "0")))
PYEOF
jget() {
    "$rc_py" -I -c 'import json, sys
with open(sys.argv[1], encoding="utf-8") as fh:
    d = json.load(fh)
print(json.dumps(eval(sys.argv[2]), sort_keys=True))' "$1" "$2"
}
usage_report() {
    "$rc_py" -I -c 'import json, sys
with open(sys.argv[1], encoding="utf-8") as fh:
    d = json.load(fh)
d["session_id"] = "local-standin-1"
d["total_including_auxiliary"]["total_tokens"] = 8001
if sys.argv[3]:
    d["model"] = sys.argv[3]
with open(sys.argv[2], "w", encoding="utf-8") as fh:
    json.dump(d, fh)' "$SCRIPT_DIR/../eval/review-panel/testdata/receipts/hermes-usage.json" "$1" "${2:-}" \
        || fail "receipt rows: cannot build a usage report from the probe fixture"
}
rr_argv="$stub_dir/rr-argv.json"
rr_copy="$stub_dir/rr-copy.json"
receipt_run() {
    local _r="$1"; shift
    rm -f "$rr_argv" "$rr_copy"
    STANDIN_ARGV="$rr_argv" STANDIN_RECEIPT_SRC="$_r" STANDIN_RECEIPT_COPY="$rr_copy" \
        HERMES_PY="${RR_PY-$rc_py}" HERMES_HOME="${RR_HOME-$rc_home}" \
        bash "$INVOKE" --receipt-file "$_r" "$@" >"$stub_dir/rr.out" 2>"$stub_dir/rr.err"
    rr_rc=$?
}
usage_report "$stub_dir/usage-run.json"
usage_report "$stub_dir/usage-other.json" gpt-other-9

echo "test: I1 Test: --receipt-file exists with passed, tool_version and tool_version_source at the moment the stand-in hermes starts" >&2
r1="$rc_dir/r1.launch.json"
STANDIN_USAGE="$stub_dir/usage-run.json" receipt_run "$r1" --model gpt-6.2-sol --provider openai-codex --profile himmel_agent --reasoning high "ping"
[ "$rr_rc" -eq 0 ] || fail "I1: invoke.sh exited $rr_rc ($(cat "$stub_dir/rr.err"))"
[ -f "$rr_copy" ] || fail "I1: no receipt file at the moment the stand-in started"
want='{"passed": {"effort": "high", "model": "gpt-6.2-sol", "profile": "himmel_agent", "provider": "openai-codex"}, "tool_version": "9.8.7", "tool_version_source": "checkout", "v": 1}'
got="$(jget "$rr_copy" 'd')"
[ "$got" = "$want" ] || fail "I1: the file at launch is not the first write (got: $got)"
logged="$(jget "$rr_argv" '[d[d.index(f) + 1] for f in ("-m", "--provider", "--reasoning", "-p")]')"
passed="$(jget "$rr_copy" '[d["passed"][k] for k in ("model", "provider", "effort", "profile")]')"
[ "$logged" = "$passed" ] || fail "I1: passed ($passed) is not what the stand-in found on its argv ($logged)"
echo "  ok" >&2

echo "test: receipt: after the call the file also holds spawned true, reported and usage from the stand-in's usage report, and reported.effort null" >&2
[ "$(jget "$r1" 'sorted(d)')" = '["passed", "reported", "spawned", "tool_version", "tool_version_source", "usage", "v"]' ] \
    || fail "after the call: keys are $(jget "$r1" 'sorted(d)')"
[ "$(jget "$r1" 'd["spawned"]')" = "true" ] || fail "after the call: spawned is not true"
want='{"effort": null, "model": "gpt-6.2-sol", "model_usage_keys": null, "provider": "openai-codex", "session_id": "local-standin-1"}'
got="$(jget "$r1" 'd["reported"]')"
[ "$got" = "$want" ] || fail "after the call: reported is $got"
want='{"cache_read_tokens": 0, "cost_status": "included", "cost_usd": 0.0, "input_tokens": 7865, "output_tokens": 102, "reasoning_tokens": 0, "total_including_auxiliary": 8001, "total_tokens": 7967}'
got="$(jget "$r1" 'd["usage"]')"
[ "$got" = "$want" ] || fail "after the call: usage is $got"
[ "$(jget "$r1" '[d["v"], d["passed"], d["tool_version"], d["tool_version_source"]]')" = "$(jget "$rr_copy" '[d["v"], d["passed"], d["tool_version"], d["tool_version_source"]]')" ] \
    || fail "after the call: the second write changed what the first one held"
usage_tmp_path="$(jget "$rr_argv" 'd[d.index("--usage-file") + 1]')"
usage_tmp_path="${usage_tmp_path#\"}"; usage_tmp_path="${usage_tmp_path%\"}"
[ -n "$usage_tmp_path" ] && [ ! -e "$usage_tmp_path" ] || fail "after the call: the temporary usage file is still there ($usage_tmp_path)"
[ ! -e "$r1.tmp" ] || fail "after the call: a .tmp file is left beside the receipt"
[ "$(cat "$stub_dir/rr.out")" = "standin-ok" ] || fail "after the call: stdout is not the stand-in's answer"
echo "  ok" >&2

echo "test: I2 Test: a stand-in that reports another model than the argv keeps passed and reported apart" >&2
r2="$rc_dir/r2.launch.json"
STANDIN_USAGE="$stub_dir/usage-other.json" receipt_run "$r2" --model gpt-6.2-sol --provider openai-codex --reasoning high "ping"
[ "$rr_rc" -eq 0 ] || fail "I2: invoke.sh exited $rr_rc ($(cat "$stub_dir/rr.err"))"
[ "$(jget "$r2" '[d["passed"]["model"], d["reported"]["model"]]')" = '["gpt-6.2-sol", "gpt-other-9"]' ] \
    || fail "I2: passed and reported model are $(jget "$r2" '[d["passed"]["model"], d["reported"]["model"]]')"
echo "  ok" >&2

echo "test: receipt: a stand-in that writes no usage report gives usage null and reported.model null" >&2
r3="$rc_dir/r3.launch.json"
receipt_run "$r3" --model gpt-6.2-sol --provider openai-codex --reasoning high "ping"
[ "$rr_rc" -eq 0 ] || fail "no usage report: invoke.sh exited $rr_rc ($(cat "$stub_dir/rr.err"))"
want='[true, null, {"effort": null, "model": null, "model_usage_keys": null, "provider": null, "session_id": null}]'
got="$(jget "$r3" '[d["spawned"], d["usage"], d["reported"]]')"
[ "$got" = "$want" ] || fail "no usage report: spawned, usage and reported are $got"
[ "$(jget "$r3" 'd["passed"]["model"]')" = '"gpt-6.2-sol"' ] || fail "no usage report: passed.model was lost"
echo "  ok" >&2

echo "test: receipt: a named profile that does not exist shows passed.profile default" >&2
r4="$rc_dir/r4.launch.json"
receipt_run "$r4" --model gpt-6.2-sol --profile no_such_profile "ping"
[ "$rr_rc" -eq 0 ] || fail "missing profile: invoke.sh exited $rr_rc ($(cat "$stub_dir/rr.err"))"
[ "$(jget "$r4" 'd["passed"]["profile"]')" = '"default"' ] || fail "missing profile: passed.profile is $(jget "$r4" 'd["passed"]["profile"]')"
[ "$(jget "$rr_argv" '"-p" in d')" = "false" ] || fail "missing profile: the stand-in still got -p"
echo "  ok" >&2

echo "test: receipt: no profile, --profile none and --profile default all write passed.profile default" >&2
r5="$rc_dir/r5.launch.json"
receipt_run "$r5" --model gpt-6.2-sol "ping"
[ "$rr_rc" -eq 0 ] && [ "$(jget "$r5" 'd["passed"]')" = '{"effort": null, "model": "gpt-6.2-sol", "profile": "default", "provider": null}' ] \
    || fail "no profile: rc $rr_rc, passed is $(jget "$r5" 'd["passed"]')"
rm -f "$r5"
receipt_run "$r5" --model gpt-6.2-sol --profile none "ping"
[ "$rr_rc" -eq 0 ] && [ "$(jget "$r5" 'd["passed"]["profile"]')" = '"default"' ] || fail "--profile none: rc $rr_rc, passed.profile is not default"
rm -f "$r5"
receipt_run "$r5" --model gpt-6.2-sol --profile default "ping"
[ "$rr_rc" -eq 0 ] && [ "$(jget "$r5" 'd["passed"]["profile"]')" = '"default"' ] || fail "--profile default: rc $rr_rc, passed.profile is not default"
echo "  ok" >&2

echo "test: receipt: the wrapper's own exits 2, 3 and 4 write no file" >&2
r6="$rc_dir/r6.launch.json"
no_file() {
    [ "$rr_rc" -eq "$2" ] || fail "$1: expected exit $2, got $rr_rc ($(cat "$stub_dir/rr.err"))"
    [ ! -e "$r6" ] && [ ! -e "$r6.tmp" ] || fail "$1: a receipt file was written"
    [ ! -e "$rr_argv" ] || fail "$1: the stand-in was run"
}
receipt_run "$r6" --reasoning turbo "ping"; no_file "exit 2 (a bad argument)" 2
HERMES_INVOKE_TIMEOUT=nope receipt_run "$r6" "ping"; no_file "exit 2 (a bad timeout)" 2
RR_PY="" RR_HOME="$no_hermes" receipt_run "$r6" "ping"; no_file "exit 3 (no interpreter)" 3
mkdir -p "$stub_dir/gate-vault/handovers/u/himmel"
printf 'brief\n' > "$stub_dir/gate-vault/handovers/u/himmel/brief.md"
HANDOVER_DIR="$stub_dir/gate-vault/handovers" LUNA_VAULT_PATH="$stub_dir/gate-vault" LUNA_VAULT="" \
    HIMMEL_HERMES_EGRESS_LEDGER="$stub_dir/egress.jsonl" \
    receipt_run "$r6" --provider deepseek --prompt-file "$stub_dir/gate-vault/handovers/u/himmel/brief.md"
no_file "exit 4 (the egress gate)" 4
echo "  ok" >&2

echo "test: receipt: a stand-in hermes that exits 2 after it started leaves the file with spawned true, and the wrapper's exit code is what it is without the flag" >&2
r7="$rc_dir/r7.launch.json"
STANDIN_RC=2 receipt_run "$r7" --model gpt-6.2-sol "ping"
STANDIN_RC=2 STANDIN_ARGV="$stub_dir/r7-plain-argv.json" HERMES_PY="$rc_py" HERMES_HOME="$rc_home" \
    bash "$INVOKE" --model gpt-6.2-sol "ping" >/dev/null 2>&1
plain_rc=$?
[ "$plain_rc" -eq 2 ] || fail "hermes exit 2: the plain run exited $plain_rc, not the stand-in's 2"
[ "$rr_rc" -eq "$plain_rc" ] || fail "hermes exit 2: exit code $rr_rc with the flag, $plain_rc without"
[ "$(jget "$r7" '[d["spawned"], d["usage"]]')" = '[true, null]' ] || fail "hermes exit 2: spawned and usage are $(jget "$r7" '[d["spawned"], d["usage"]]')"
echo "  ok" >&2

echo "test: receipt: a --receipt-file in a directory that does not exist exits 2 naming the path and the stand-in is never run" >&2
r8="$stub_dir/no-such-receipt-dir/r8.launch.json"
receipt_run "$r8" --model gpt-6.2-sol "ping"
[ "$rr_rc" -eq 2 ] || fail "unwritable receipt: expected exit 2, got $rr_rc"
grep -qF "invoke.sh: cannot write $r8" "$stub_dir/rr.err" || fail "unwritable receipt: stderr does not name the path ($(cat "$stub_dir/rr.err"))"
[ ! -e "$rr_argv" ] || fail "unwritable receipt: the stand-in was run"
echo "  ok" >&2

echo "test: receipt: tool_version names the checkout the interpreter loaded, with the commit when it is a git checkout and without when it is not" >&2
[ "$(jget "$r1" 'd["tool_version"]')" = '"9.8.7"' ] || fail "tool_version: a checkout that is no git checkout gives $(jget "$r1" 'd["tool_version"]')"
git_home="$stub_dir/receipt-git-home"
mkdir -p "$git_home/hermes-agent"
cp -R "$rc_co/hermes_cli" "$git_home/hermes-agent/hermes_cli"
printf '__version__ = "9.8.8"\n' > "$git_home/hermes-agent/hermes_cli/__init__.py"
{ gitc -C "$git_home/hermes-agent" init -q >/dev/null 2>&1 \
    && gitc -C "$git_home/hermes-agent" add -A \
    && gitc -C "$git_home/hermes-agent" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q -m fixture >/dev/null 2>&1; } \
    || fail "tool_version: cannot make the git checkout fixture"
git_sha="$(gitc -C "$git_home/hermes-agent" rev-parse HEAD)"
r9="$rc_dir/r9.launch.json"
RR_HOME="$git_home" receipt_run "$r9" --model gpt-6.2-sol "ping"
[ "$rr_rc" -eq 0 ] || fail "tool_version: the git checkout run exited $rr_rc ($(cat "$stub_dir/rr.err"))"
[ "$(jget "$r9" 'd["tool_version"]')" = "\"9.8.8 ($git_sha)\"" ] || fail "tool_version: a git checkout gives $(jget "$r9" 'd["tool_version"]'), want 9.8.8 ($git_sha)"
nov_home="$stub_dir/receipt-nover-home"
mkdir -p "$nov_home/hermes-agent"
cp -R "$rc_co/hermes_cli" "$nov_home/hermes-agent/hermes_cli"
: > "$nov_home/hermes-agent/hermes_cli/__init__.py"
r10="$rc_dir/r10.launch.json"
RR_HOME="$nov_home" receipt_run "$r10" --model gpt-6.2-sol "ping"
[ "$rr_rc" -eq 0 ] || fail "tool_version: the no-version run exited $rr_rc ($(cat "$stub_dir/rr.err"))"
[ "$(jget "$r10" '[d["tool_version"], d["tool_version_source"]]')" = '[null, "checkout"]' ] || fail "tool_version: a checkout with no version gives $(jget "$r10" 'd["tool_version"]')"
echo "  ok" >&2

echo "test: I6 Test: without --receipt-file the argv the stand-in receives is byte-equal to the argv the base commit's invoke.sh gives the same stand-in" >&2
repo_root="$(cd "$SCRIPT_DIR/../.." && pwd)"
base_tree="$stub_dir/base-tree"
mkdir -p "$base_tree"
gitc -C "$repo_root" cat-file -e "$BASE_REV^{commit}" 2>/dev/null \
    || fail "I6: this clone does not hold the base commit $BASE_REV"
gitc -C "$repo_root" archive "$BASE_REV" -- scripts | tar -x -C "$base_tree" \
    || fail "I6: cannot extract scripts/ of the base commit $BASE_REV"
for which in new base; do
    if [ "$which" = new ]; then i6_invoke="$INVOKE"; else i6_invoke="$base_tree/scripts/hermes/invoke.sh"; fi
    STANDIN_ARGV="$stub_dir/i6-$which.json" HERMES_PY="$rc_py" HERMES_HOME="$rc_home" \
        bash "$i6_invoke" --model gpt-6.2-sol --provider openai-codex --profile himmel_agent --reasoning high "ping" >/dev/null 2>"$stub_dir/i6-$which.err" \
        || fail "I6: the $which invoke.sh exited non-zero ($(cat "$stub_dir/i6-$which.err"))"
done
{ [ -s "$stub_dir/i6-new.json" ] && cmp -s "$stub_dir/i6-new.json" "$stub_dir/i6-base.json"; } \
    || fail "I6: argv differs: new $(cat "$stub_dir/i6-new.json") base $(cat "$stub_dir/i6-base.json")"
[ "$(jget "$stub_dir/i6-new.json" '"--usage-file" in d')" = "false" ] || fail "I6: --usage-file is on the argv without --receipt-file"
STANDIN_ARGV="$stub_dir/i6-inherit.json" HERMES_ONESHOT_USAGE_FILE="$stub_dir/i6-inherit.usage" HERMES_PY="$rc_py" HERMES_HOME="$rc_home" \
    bash "$INVOKE" --model gpt-6.2-sol --provider openai-codex --profile himmel_agent --reasoning high "ping" >/dev/null 2>"$stub_dir/i6-inherit.err" \
    || fail "I6: invoke.sh exited non-zero under an inherited usage-file variable ($(cat "$stub_dir/i6-inherit.err"))"
cmp -s "$stub_dir/i6-inherit.json" "$stub_dir/i6-base.json" \
    || fail "I6: an inherited usage-file variable changed the argv without --receipt-file: $(cat "$stub_dir/i6-inherit.json")"
stray=""
for _f in "$rc_dir"/* "$rc_dir"/.[!.]*; do
    [ -e "$_f" ] || continue
    case "${_f##*/}" in r[0-9]*.launch.json) ;; *) stray="$stray ${_f##*/}" ;; esac
done
[ -z "$stray" ] || fail "I6: a file no row asked for is in the receipts directory:$stray"
echo "  ok" >&2

echo "test: usage text cites no ticket key" >&2
help_out="$(bash "$INVOKE" --help 2>&1)" || fail "usage: --help exited non-zero"
key_hits="$(grep -E 'HIMMEL-[0-9]+' <<< "$help_out" || true)"
[ -z "$key_hits" ] || fail "usage: --help text still cites a ticket key: $key_hits"
grep -q "routed to" <<< "$help_out" \
    || fail "usage: --help text lacks the plain reason for --provider"
echo "  ok: usage text names no ticket key" >&2

# 7. Optional live smoke (one NIM free-tier call) — opt-in only.
if [ "${HERMES_LIVE_TEST:-0}" = "1" ]; then
    echo "test: LIVE one-shot (nemotron nano)" >&2
    unset HERMES_PY
    out="$(bash "$INVOKE" --model nvidia/nemotron-3-nano-30b-a3b "Reply with exactly the single word PONG and nothing else.")" \
        || fail "live: non-zero exit"
    case "$out" in
        *PONG*) echo "  ok: live response contained PONG" >&2 ;;
        *) fail "live: response did not contain PONG (got: $out)" ;;
    esac
fi

echo "PASS: all invoke.sh tests passed." >&2
exit 0
