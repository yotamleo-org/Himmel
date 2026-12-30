#!/usr/bin/env bash
# test-himmel-update-drift.sh — himmel-update's installer-drift pass.
# `himmel-update.sh --only drift` runs `himmelctl status --json`, converges the
# allow-listed items (pre-commit-hooks) via `himmelctl ensure --items <id> --yes`,
# and prints everything it cannot converge (credentials, leaked url.*.insteadOf,
# ...) in a loud DRIFT block. `--only drift-check` is the read-only twin.
#
# Fully sandboxed: scratch HOME, a throwaway clone (all git via `git -C`), and a
# STUB himmelctl (HIMMEL_DRIFT_CTL) whose "installed hooks" are files in a
# fixture dir — nothing touches the real primary, ~/.claude or .git/hooks.
#
# Bash 3.2 compatible.

# shellcheck disable=SC2015 # assert_pass/assert_fail always return 0
set -uo pipefail
export HERMES_HOME=/nonexistent/hermes

SCRIPT="$(cd "$(dirname "$0")" && pwd)/himmel-update.sh"
[ -f "$SCRIPT" ] || { echo "FAIL: $SCRIPT not found" >&2; exit 1; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/test-himmel-update-drift.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT

export USERPROFILE=''
export HOME="$TMP/home"
export CLAUDE_CONFIG_DIR="$TMP/no-claude-config"
export HIMMELCTL_CACHE_DIR="$TMP/himmelctl-cache"
export CODEX_HOME="$TMP/codex-home"
export XDG_CACHE_HOME="$TMP/xdg-cache"
mkdir -p "$HOME" "$HIMMELCTL_CACHE_DIR" "$XDG_CACHE_HOME/qmd" || exit 1
unset HIMMEL_UPDATE_CHANNEL
export GIT_CONFIG_GLOBAL="$TMP/gitconfig-global" GIT_CONFIG_NOSYSTEM=1

pass=0
fail=0
assert_pass() { pass=$((pass + 1)); echo "  PASS: $1"; }
assert_fail() { fail=$((fail + 1)); echo "  FAIL: $1"; }

CLONE="$TMP/clone"
mkdir -p "$CLONE/scripts/guardrails" "$CLONE/scripts/lib" || exit 1
src_scripts="$(dirname "$SCRIPT")"
if ! { cp "$SCRIPT" "$CLONE/scripts/himmel-update.sh" \
    && cp "$src_scripts/guardrails/lib.sh"        "$CLONE/scripts/guardrails/lib.sh" \
    && cp "$src_scripts/lib/cadence-format.sh"    "$CLONE/scripts/lib/cadence-format.sh" \
    && cp "$src_scripts/lib/load-dotenv.sh"       "$CLONE/scripts/lib/load-dotenv.sh" \
    && cp "$src_scripts/lib/resolve-bun.sh"        "$CLONE/scripts/lib/resolve-bun.sh" \
    && cp "$src_scripts/lib/claude-version.sh"        "$CLONE/scripts/lib/claude-version.sh" \
    && cp "$src_scripts/lib/update-channel.sh"        "$CLONE/scripts/lib/update-channel.sh" \
    && cp "$src_scripts/lib/plugin-cache-drift.sh"        "$CLONE/scripts/lib/plugin-cache-drift.sh" \
    && git init --quiet "$CLONE"; }; then
    echo "FAIL: mock clone setup" >&2
    exit 1
fi

FIX="$TMP/fix"
mkdir -p "$FIX/hooks" || exit 1
export FIX
CTL="$TMP/ctl.sh"
cat > "$CTL" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  status)
    if [ -f "$FIX/bad-recheck" ] && [ -s "$FIX/ensure.log" ]; then echo "not json"; exit 0; fi
    if [ -f "$FIX/empty-recheck" ] && [ -s "$FIX/ensure.log" ]; then echo "{}"; exit 0; fi
    items=""
    if [ ! -f "$FIX/hooks/pre-commit" ]; then
      items='{"id":"pre-commit-hooks","kind":"hook","desired":true,"actual":"degraded","severity":"degraded","detail":"missing hook type(s): pre-commit"}'
    fi
    if [ ! -f "$FIX/no-cred" ]; then
      [ -n "$items" ] && items="$items,"
      items="$items"'{"id":"luna-sources","kind":"vault","desired":true,"actual":"degraded","severity":"red","detail":"1 unhealthy (fix credentials/config on the source itself): youtube-playwright: auth-or-cookie-expired"}'
    fi
    if [ -f "$FIX/qmd-drift" ]; then
      [ -n "$items" ] && items="$items,"
      items="$items"'{"id":"qmd-index","kind":"vault","desired":true,"actual":"degraded","severity":"degraded","detail":"2/3 collections registered (missing: skills)"}'
    fi
    if [ -f "$FIX/hermes-drift" ]; then
      [ -n "$items" ] && items="$items,"
      items="$items"'{"id":"hermes-checkout","kind":"dep","desired":true,"actual":"degraded","severity":"red","detail":"hermes checkout broken"},{"id":"hermes-lanes","kind":"lane","desired":true,"actual":"degraded","severity":"red","detail":"hermes resolver broken"}'
    fi
    if [ -f "$FIX/project" ]; then
      [ -n "$items" ] && items="$items,"
      items="$items"'{"id":"wiring-pretooluse","desired":true,"actual":null,"severity":"red","detail":"missing wiring"}'
      items=$(node -e 'console.log(JSON.parse(process.argv[1]).map(i => JSON.stringify({...i, project: process.argv[2]})).join(","))' "[$items]" "$(cat "$FIX/project")")
    fi
    gone=""
    if [ -f "$FIX/gone" ]; then gone=',"gone":["/x/old app"]'; fi
    printf '{"schemaVersion":1,"items":[%s]%s}\n' "$items" "$gone" ;;
  ensure)
    echo "$*" >> "$FIX/ensure.log"
    pwd -P >> "$FIX/ensure.pwd"
    case "$*" in *pre-commit-hooks*) : > "$FIX/hooks/pre-commit" ;; esac
    # The real qmd flow registers collections via `qmd collection add`.
    case "$*" in *qmd-index*) qmd collection add skills; rm -f "$FIX/qmd-drift" ;; esac ;;
esac
exit 0
STUB
chmod +x "$CTL"

run_update() {
    RC=0
    OUT="$(cd "$CLONE" && HIMMEL_DRIFT_CTL="$CTL" PATH="/usr/bin:/bin:$PATH" \
        bash scripts/himmel-update.sh --only "$1" 2>&1)" || RC=$?
}
reset_fix() { rm -rf "$XDG_CACHE_HOME/qmd/embed-swap.lock"; rm -f "$FIX/qmd-drift" "$FIX/gone" "$FIX/project" "$FIX/ensure.pwd" "$FIX/qmd.log" "$FIX/hooks/pre-commit" "$FIX/ensure.log" "$FIX/no-cred" "$FIX/bad-recheck" "$FIX/empty-recheck" "$FIX/hermes-drift"; }

echo "drift pass: allow-listed item converges, credential red is reported"
reset_fix
run_update drift
[ "$RC" -eq 0 ] && assert_pass "drift apply exits 0" || assert_fail "drift apply rc=$RC: $OUT"
[ -f "$FIX/hooks/pre-commit" ] && assert_pass "missing pre-commit hook converged" || assert_fail "hook not converged: $OUT"
grep -q -- '--items pre-commit-hooks --yes' "$FIX/ensure.log" 2>/dev/null \
    && assert_pass "ensure called with --items pre-commit-hooks --yes" || assert_fail "ensure call missing/wrong: $(cat "$FIX/ensure.log" 2>/dev/null)"
if grep -q 'luna-sources' "$FIX/ensure.log" 2>/dev/null; then assert_fail "ensure must never be asked to fix luna-sources"; else assert_pass "credential item never handed to ensure"; fi
grep -qi 'converged.*pre-commit-hooks' <<< "$OUT" && assert_pass "output reports pre-commit-hooks converged" || assert_fail "no converged line: $OUT"
grep -q 'DRIFT' <<< "$OUT" && grep -q 'luna-sources' <<< "$OUT" \
    && assert_pass "credential red printed in the DRIFT block" || assert_fail "no DRIFT/luna-sources: $OUT"
drift_block="$(printf '%s\n' "$OUT" | sed -n '/DRIFT/,$p')"
if grep -q 'pre-commit-hooks' <<< "$drift_block"; then assert_fail "converged item still listed as drift"; else assert_pass "converged item absent from DRIFT block"; fi

echo "a row of a recorded install is converged and remedied inside that project"
reset_fix
mkdir -p "$TMP/my app" || exit 1
( cd "$TMP/my app" && pwd -P ) > "$FIX/project"
run_update drift
[ "$(cat "$FIX/ensure.pwd" 2>/dev/null)" = "$(cat "$FIX/project")" ] \
    && assert_pass "ensure runs inside the project" || assert_fail "ensure ran in: $(cat "$FIX/ensure.pwd" 2>/dev/null)"
grep -qF "remedy: cd $(printf '%q' "$(cat "$FIX/project")") && himmelctl status --items wiring-pretooluse  (then: himmelctl ensure --items wiring-pretooluse)" <<< "$OUT" \
    && assert_pass "the project remedy quotes the path" || assert_fail "no project remedy: $OUT"
grep -qF 'remedy: ensure cannot fix credentials' <<< "$OUT" \
    && assert_pass "credential failures keep the manual remedy" || assert_fail "no credential remedy: $OUT"
grep -qF "$(cat "$FIX/project"): 1 unhealthy" <<< "$OUT" \
    && assert_pass "the row names the project" || assert_fail "project not named: $OUT"

echo "a control character in a project path never selects another directory"
reset_fix
printf '%s\tother\n' "$TMP/my app" > "$FIX/project"
run_update drift
[ ! -s "$FIX/ensure.log" ] && grep -qF 'invalid project path' <<< "$OUT" \
    && assert_pass "unsafe project row reported without ensure" || assert_fail "unsafe project handling: $OUT"

echo "a recorded project that is gone is named"
reset_fix
: > "$FIX/hooks/pre-commit"; : > "$FIX/no-cred"; : > "$FIX/gone"
run_update drift
grep -qF 'not checked: the recorded project /x/old app is gone' <<< "$OUT" \
    && assert_pass "the gone project is named" || assert_fail "gone project not named: $OUT"

echo "drift-check: read-only twin reports, changes nothing"
reset_fix
run_update drift-check
[ "$RC" -eq 0 ] && assert_pass "drift-check exits 0" || assert_fail "drift-check rc=$RC: $OUT"
[ ! -f "$FIX/hooks/pre-commit" ] && assert_pass "hook NOT created in check mode" || assert_fail "check mode mutated the hooks dir"
[ ! -s "$FIX/ensure.log" ] && assert_pass "ensure NOT called in check mode" || assert_fail "ensure called in check mode: $(cat "$FIX/ensure.log")"
grep -qi 'would converge.*pre-commit-hooks' <<< "$OUT" && assert_pass "check says it would converge pre-commit-hooks" || assert_fail "no would-converge line: $OUT"

echo "hermes rows: never shown, on --check or on a full run, while another red row is"
reset_fix
: > "$FIX/hermes-drift"
: > "$FIX/hooks/pre-commit"
STUBS="$TMP/cli-stubs"; mkdir -p "$STUBS"
for t in claude codex npm bun uv sudo crontab systemctl; do
    printf '#!/bin/sh\nexit 0\n' > "$STUBS/$t"; chmod +x "$STUBS/$t"
done
printf '#!/bin/sh\necho "9.9.9 (Claude Code)"\n' > "$STUBS/claude"
git init --bare --quiet "$TMP/hermes-rows.git"
git -C "$CLONE" -c user.email=t@t.t -c user.name=t commit --quiet --allow-empty -m hermes-rows
git -C "$CLONE" remote add origin "$TMP/hermes-rows.git"
git -C "$CLONE" push --quiet -u origin HEAD 2>/dev/null
for mode in --check ""; do
    RC=0; OUT="$(cd "$CLONE" && HIMMEL_DRIFT_CTL="$CTL" HIMMEL_UPDATE_CLAUDE_BIN="$STUBS/claude" PATH="$STUBS:/usr/bin:/bin:$PATH" \
        bash scripts/himmel-update.sh ${mode:+"$mode"} -v 2>&1)" || RC=$?
    [ "$RC" -eq 0 ] && assert_pass "${mode:-full run}: exits 0" || assert_fail "${mode:-full run} rc=$RC: $OUT"
    grep -q 'luna-sources' <<< "$OUT" && assert_pass "${mode:-full run}: the other red row is shown" || assert_fail "${mode:-full run} rc=$RC: no luna-sources row: $OUT"
    if grep -qi 'hermes' <<< "$OUT"; then assert_fail "${mode:-full run}: output names hermes: $(grep -i hermes <<< "$OUT")"; else assert_pass "${mode:-full run}: nothing names hermes"; fi
done
git -C "$CLONE" remote remove origin
echo "full check: the status read started early still reaches the drift step"
reset_fix
git init --bare --quiet "$TMP/early.git"
git -C "$CLONE" -c user.email=t@t.t -c user.name=t commit --quiet --allow-empty -m early
git -C "$CLONE" remote add origin "$TMP/early.git"
git -C "$CLONE" push --quiet -u origin HEAD 2>/dev/null
RC=0; OUT="$(cd "$CLONE" && HIMMEL_DRIFT_CTL="$CTL" PATH="/usr/bin:/bin:$PATH" bash scripts/himmel-update.sh --check -v 2>&1)" || RC=$?
git -C "$CLONE" remote remove origin
grep -qi 'would converge.*pre-commit-hooks' <<< "$OUT" && assert_pass "full check reports the drifted item" || assert_fail "full check lost the drift rows: $OUT"
if grep -q 'status --json unavailable' <<< "$OUT"; then assert_fail "full check claims status unavailable: $OUT"; else assert_pass "full check read the status"; fi

echo "credential-only red: reported, never 'fixed'"
reset_fix
: > "$FIX/hooks/pre-commit"
run_update drift
[ ! -s "$FIX/ensure.log" ] && assert_pass "no ensure call when only a credential red exists" || assert_fail "ensure called: $(cat "$FIX/ensure.log")"
if grep -qi 'converged' <<< "$OUT"; then assert_fail "claims convergence with nothing converged: $OUT"; else assert_pass "no convergence claim"; fi
grep -q 'luna-sources' <<< "$OUT" && grep -q 'DRIFT' <<< "$OUT" && assert_pass "credential red in DRIFT block" || assert_fail "missing from DRIFT: $OUT"

echo "clean state: no DRIFT block"
reset_fix
: > "$FIX/hooks/pre-commit"; : > "$FIX/no-cred"
run_update drift
if grep -q 'DRIFT' <<< "$OUT"; then assert_fail "DRIFT block on a clean state: $OUT"; else assert_pass "no DRIFT block when nothing is drifted"; fi

echo "leaked url.*.insteadOf in the local config: WARN with the unset command, config untouched"
git -C "$CLONE" config --local url.x.insteadOf y
for item in drift drift-check; do
    reset_fix; : > "$FIX/hooks/pre-commit"; : > "$FIX/no-cred"
    run_update "$item"
    grep -q 'url.x.insteadof' <<< "$OUT" && assert_pass "$item: WARN names the leaked key" || assert_fail "$item: no insteadof WARN: $OUT"
    grep -q 'config --local --unset-all url.x.insteadof' <<< "$OUT" && assert_pass "$item: prints the unset remedy" || assert_fail "$item: no unset remedy: $OUT"
    [ "$(git -C "$CLONE" config --local --get url.x.insteadOf)" = "y" ] && assert_pass "$item: config left untouched" || assert_fail "$item: config was modified"
done
git -C "$CLONE" config --local --unset-all url.x.insteadOf
reset_fix; : > "$FIX/hooks/pre-commit"; : > "$FIX/no-cred"
run_update drift
if grep -qi 'insteadof' <<< "$OUT"; then assert_fail "insteadof WARN with no leak: $OUT"; else assert_pass "no insteadof WARN on a clean config"; fi

echo "codex plugin registration drift (startup-health plugin-unregistered)"
mkdir -p "$CLONE/scripts/codex" "$TMP/stubbin" || exit 1
printf '#!/bin/sh\nexit 0\n' > "$TMP/stubbin/codex"; chmod +x "$TMP/stubbin/codex"
cat > "$CLONE/scripts/codex/startup-health.sh" <<'STUB'
#!/usr/bin/env bash
if [ -f "$FIX/codex-nologs" ]; then echo "startup-health: no codex logs" >&2; exit 2; fi
if [ -f "$FIX/codex-unchecked" ]; then echo "WARN plugin-presence-unchecked: cannot read the plugin set"; exit 1; fi
if [ -f "$FIX/codex-degraded" ]; then echo "WARN hook-failure: ignoring hooks"; exit 1; fi
if [ -f "$FIX/codex-registered" ]; then exit 0; fi
if [ -f "$FIX/codex-broken" ]; then echo "boom"; exit 3; fi
echo "WARN plugin-unregistered: handover@himmel missing"; exit 1
STUB
cat > "$CLONE/scripts/codex/install-himmel-codex.sh" <<'STUB'
#!/usr/bin/env bash
echo install >> "$FIX/codex-install.log"
if [ -f "$FIX/codex-install-breaks" ]; then : > "$FIX/codex-broken"; else : > "$FIX/codex-registered"; fi
STUB
mkdir -p "$CLONE/scripts/t3" || exit 1
cat > "$CLONE/scripts/t3/thread-list.sh" <<'STUB'
#!/usr/bin/env bash
if [ -f "$FIX/codex-busy" ]; then echo '{"working":1,"unnamed":0,"instances":{"codex":1}}'; exit 0; fi
echo '{"working":0,"unnamed":0,"instances":{}}'
STUB
reset_fix; : > "$FIX/hooks/pre-commit"; : > "$FIX/no-cred"; rm -f "$FIX/codex-registered" "$FIX/codex-install.log"; : > "$FIX/codex-busy"
RC=0; OUT="$(cd "$CLONE" && HIMMEL_DRIFT_CTL="$CTL" PATH="$TMP/stubbin:/usr/bin:/bin:$PATH" bash scripts/himmel-update.sh --only drift 2>&1)" || RC=$?
[ ! -f "$FIX/codex-install.log" ] && assert_pass "a working Codex session: codex installer not run by the drift repair" || assert_fail "the drift repair ran the codex installer beside a working session: $OUT"
grep -q 'a session works: codex' <<< "$OUT" && assert_pass "a working Codex session: the drift repair says why it waits" || assert_fail "no waiting note: $OUT"
reset_fix; : > "$FIX/hooks/pre-commit"; : > "$FIX/no-cred"; rm -f "$FIX/codex-registered" "$FIX/codex-install.log" "$FIX/codex-busy"
RC=0; OUT="$(cd "$CLONE" && HIMMEL_DRIFT_CTL="$CTL" PATH="$TMP/stubbin:/usr/bin:/bin:$PATH" bash scripts/himmel-update.sh --only drift-check 2>&1)" || RC=$?
[ ! -f "$FIX/codex-install.log" ] && assert_pass "check: codex installer not run" || assert_fail "check ran the codex installer"
grep -q 'plugin-unregistered' <<< "$OUT" && assert_pass "check: reports the unregistered plugin" || assert_fail "check: no codex finding: $OUT"
RC=0; OUT="$(cd "$CLONE" && HIMMEL_DRIFT_CTL="$CTL" PATH="$TMP/stubbin:/usr/bin:/bin:$PATH" bash -c 'HIMMEL_UPDATE_LIB=1 . scripts/himmel-update.sh; UPD_SKIP=codex; report_drift check' 2>&1)" || RC=$?
grep -q 'asked for with --skip codex' <<< "$OUT" && ! grep -q 'would run scripts/codex/install-himmel-codex.sh' <<< "$OUT" && assert_pass "check with --skip codex: says the installer is left out" || assert_fail "check with --skip codex: $OUT"
RC=0; OUT="$(cd "$CLONE" && HIMMEL_DRIFT_CTL="$CTL" PATH="$TMP/stubbin:/usr/bin:/bin:$PATH" bash scripts/himmel-update.sh --only drift 2>&1)" || RC=$?
[ -f "$FIX/codex-install.log" ] && assert_pass "apply: ran install-himmel-codex.sh" || assert_fail "apply did not run the codex installer: $OUT"
if grep -q 'DRIFT' <<< "$OUT"; then assert_fail "converged codex registration still in DRIFT: $OUT"; else assert_pass "apply: codex drift converged, no DRIFT block"; fi

echo "codex: health failing without a plugin verdict after install is not a fix claim"
reset_fix; : > "$FIX/hooks/pre-commit"; : > "$FIX/no-cred"; rm -f "$FIX/codex-registered" "$FIX/codex-install.log" "$FIX/codex-broken"; : > "$FIX/codex-install-breaks"
RC=0; OUT="$(cd "$CLONE" && HIMMEL_DRIFT_CTL="$CTL" PATH="$TMP/stubbin:/usr/bin:/bin:$PATH" bash scripts/himmel-update.sh --only drift 2>&1)" || RC=$?
if grep -q 'converged codex' <<< "$OUT"; then assert_fail "claimed codex converged on an unverifiable health run: $OUT"; else assert_pass "no codex convergence claim when health is unverifiable"; fi
grep -q 'not verified' <<< "$OUT" && assert_pass "unverified codex state is reported" || assert_fail "no not-verified note: $OUT"
if grep -q 'no unconverged drift' <<< "$OUT"; then assert_fail "unverified codex state concluded no drift: $OUT"; else assert_pass "unverified codex state stays in the DRIFT block"; fi
rm -f "$FIX/codex-install-breaks" "$FIX/codex-broken"

echo "codex: an indeterminate initial health result is listed, a degraded-but-registered one is not"
for mode in codex-nologs codex-unchecked; do
    for item in drift drift-check; do
        reset_fix; : > "$FIX/hooks/pre-commit"; : > "$FIX/no-cred"; rm -f "$FIX/codex-install.log"; : > "$FIX/$mode"
        RC=0; OUT="$(cd "$CLONE" && HIMMEL_DRIFT_CTL="$CTL" PATH="$TMP/stubbin:/usr/bin:/bin:$PATH" bash scripts/himmel-update.sh --only "$item" 2>&1)" || RC=$?
        [ ! -f "$FIX/codex-install.log" ] && assert_pass "$mode/$item: installer not run on an unknown state" || assert_fail "$mode/$item: ran the installer on an unknown state"
        grep -q 'DRIFT' <<< "$OUT" && grep -q 'codex registration indeterminate' <<< "$OUT" \
            && assert_pass "$mode/$item: indeterminate codex state in the DRIFT block" || assert_fail "$mode/$item: indeterminate state not surfaced: $OUT"
        if grep -q 'no unconverged drift' <<< "$OUT"; then assert_fail "$mode/$item: concluded no drift: $OUT"; else assert_pass "$mode/$item: no 'no unconverged drift'"; fi
        rm -f "$FIX/$mode"
    done
done
reset_fix; : > "$FIX/hooks/pre-commit"; : > "$FIX/no-cred"; rm -f "$FIX/codex-install.log"; : > "$FIX/codex-degraded"
RC=0; OUT="$(cd "$CLONE" && HIMMEL_DRIFT_CTL="$CTL" PATH="$TMP/stubbin:/usr/bin:/bin:$PATH" bash scripts/himmel-update.sh --only drift 2>&1)" || RC=$?
if grep -q 'DRIFT' <<< "$OUT"; then assert_fail "unrelated degraded signal produced a DRIFT block: $OUT"; else assert_pass "unrelated degraded signal adds no drift noise"; fi
[ ! -f "$FIX/codex-install.log" ] && assert_pass "degraded-but-registered: installer not run" || assert_fail "degraded-but-registered ran the installer"
rm -f "$FIX/codex-degraded"

echo "malformed status after ensure: prior drift rows are kept, no convergence claim"
reset_fix; : > "$FIX/bad-recheck"
run_update drift
if grep -qi 'converged pre-commit-hooks' <<< "$OUT"; then assert_fail "claimed convergence on a failed re-check: $OUT"; else assert_pass "no convergence claim on a failed re-check"; fi
grep -q 're-check after ensure failed' <<< "$OUT" && assert_pass "re-check failure reported" || assert_fail "no re-check failure note: $OUT"
grep -q 'luna-sources' <<< "$OUT" && assert_pass "earlier drift rows survive the failed re-check" || assert_fail "drift rows lost: $OUT"
rm -f "$FIX/bad-recheck"

echo "structurally invalid status ({}) after ensure is a failed re-check, not an empty drift list"
reset_fix; : > "$FIX/empty-recheck"
run_update drift
if grep -q 'converged pre-commit-hooks' <<< "$OUT"; then assert_fail "claimed convergence on a {} re-check: $OUT"; else assert_pass "no convergence claim on a {} re-check"; fi
grep -q 'luna-sources' <<< "$OUT" && assert_pass "drift rows survive a {} re-check" || assert_fail "drift rows lost on {}: $OUT"
rm -f "$FIX/empty-recheck"

echo "qmd-index drift (skills collection missing) converges via ensure, never embeds"
mkdir -p "$TMP/qmdbin" || exit 1
cat > "$TMP/qmdbin/qmd" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$FIX/qmd.log"
STUB
chmod +x "$TMP/qmdbin/qmd"
run_update_qmd() {
    RC=0
    OUT="$(cd "$CLONE" && HIMMEL_DRIFT_CTL="$CTL" PATH="$TMP/qmdbin:/usr/bin:/bin:$PATH" \
        bash scripts/himmel-update.sh --only "$1" 2>&1)" || RC=$?
}
qmd_clean() { reset_fix; : > "$FIX/hooks/pre-commit"; : > "$FIX/no-cred"; : > "$FIX/qmd-drift"; }
qmd_clean
run_update_qmd drift
grep -q -- '--items qmd-index --yes' "$FIX/ensure.log" 2>/dev/null \
    && assert_pass "ensure called with --items qmd-index --yes" || assert_fail "qmd-index not handed to ensure: $OUT"
grep -q 'converged qmd-index' <<< "$OUT" && assert_pass "output reports qmd-index converged" || assert_fail "no converged line: $OUT"
if grep -q 'DRIFT' <<< "$OUT"; then assert_fail "converged qmd-index still in a DRIFT block: $OUT"; else assert_pass "no DRIFT block after convergence"; fi
if grep -Eq '^(embed|update)' "$FIX/qmd.log" 2>/dev/null; then assert_fail "convergence ran qmd embed/update: $(cat "$FIX/qmd.log")"; else assert_pass "convergence made no qmd embed/update call"; fi

qmd_clean
run_update_qmd drift-check
[ ! -s "$FIX/ensure.log" ] && assert_pass "check: ensure not called" || assert_fail "check called ensure"
grep -q 'would converge qmd-index' <<< "$OUT" && assert_pass "check: would converge qmd-index" || assert_fail "check: no would-converge line: $OUT"

echo "an embed-model swap in progress keeps qmd-index in the DRIFT block"
for item in drift drift-check; do
    qmd_clean
    mkdir -p "$XDG_CACHE_HOME/qmd/embed-swap.lock"
    echo swap > "$XDG_CACHE_HOME/qmd/embed-swap.lock/role"; echo "$$" > "$XDG_CACHE_HOME/qmd/embed-swap.lock/pid"
    run_update_qmd "$item"
    [ ! -s "$FIX/ensure.log" ] && assert_pass "$item: ensure not called during a swap" || assert_fail "$item: ensure ran during a swap: $(cat "$FIX/ensure.log")"
    [ ! -s "$FIX/qmd.log" ] && assert_pass "$item: no qmd call during a swap" || assert_fail "$item: qmd called during a swap"
    grep -q 'DRIFT' <<< "$OUT" && grep -q 'qmd-index' <<< "$OUT" && grep -qi 'swap' <<< "$OUT" \
        && assert_pass "$item: qmd-index listed in DRIFT with the swap reason" || assert_fail "$item: swap drift not surfaced: $OUT"
done
echo "a stale swap lock (dead holder) does not block convergence"
qmd_clean
mkdir -p "$XDG_CACHE_HOME/qmd/embed-swap.lock"
echo swap > "$XDG_CACHE_HOME/qmd/embed-swap.lock/role"; echo 2999999 > "$XDG_CACHE_HOME/qmd/embed-swap.lock/pid"
run_update_qmd drift
grep -q 'converged qmd-index' <<< "$OUT" && assert_pass "stale lock: qmd-index converged" || assert_fail "stale lock blocked convergence: $OUT"
reset_fix

echo "morning-report cadence: armed once, never twice, never over an operator disarm"
mkdir -p "$CLONE/scripts/handover" "$TMP/mr-ho" "$TMP/mr-runner" || exit 1
cp "$src_scripts/handover/morning-report-cadence.sh" "$CLONE/scripts/handover/morning-report-cadence.sh"
cp "$src_scripts/lib/test-run-guard" "$src_scripts/lib/git-clean.sh" "$src_scripts/lib/crontab-locked-rmw.sh" "$src_scripts/lib/prim.sh" "$src_scripts/lib/canon-path.sh" "$CLONE/scripts/lib/"
MRTAB="$TMP/mr-tab"; : > "$MRTAB"
# shellcheck disable=SC2016  # the stub's own ${1:-} stays literal
printf '#!/usr/bin/env bash\nif [ "${1:-}" = "-l" ]; then cat "%s"; else cat > "%s"; fi\n' "$MRTAB" "$MRTAB" > "$TMP/mr-crontab"
chmod +x "$TMP/mr-crontab"
mr_update() {
    reset_fix; : > "$FIX/hooks/pre-commit"; : > "$FIX/no-cred"
    RC=0; OUT="$(cd "$CLONE" && HIMMEL_DRIFT_CTL="$CTL" PATH="/usr/bin:/bin:$PATH" HANDOVER_DIR="$TMP/mr-ho" \
        MORNINGREPORT_CRONTAB="$TMP/mr-crontab" MORNINGREPORT_RUNNER_DIR="$TMP/mr-runner" \
        bash scripts/himmel-update.sh --only "$1" 2>&1)" || RC=$?
}
mr_rows() { grep -c '# HIMMEL-MorningReport' "$MRTAB"; }
mr_update drift-check
[ "$(mr_rows)" -eq 0 ] && assert_pass "check: no cron row written" || assert_fail "check wrote a cron row"
grep -q 'would run: bash scripts/handover/morning-report-cadence.sh arm --auto' <<< "$OUT" && assert_pass "check: says it would arm" || assert_fail "check: no would-arm line: $OUT"
mr_update drift
[ "$(mr_rows)" -eq 1 ] && assert_pass "apply on a never-armed machine arms one row" || assert_fail "apply left $(mr_rows) rows: $OUT"
mr_update drift
[ "$(mr_rows)" -eq 1 ] && assert_pass "second apply adds no second row" || assert_fail "second apply left $(mr_rows) rows: $OUT"
HANDOVER_DIR="$TMP/mr-ho" MORNINGREPORT_CRONTAB="$TMP/mr-crontab" MORNINGREPORT_RUNNER_DIR="$TMP/mr-runner" \
    bash "$CLONE/scripts/handover/morning-report-cadence.sh" disarm >/dev/null 2>&1 || true
mr_update drift
[ "$(mr_rows)" -eq 0 ] && assert_pass "apply after an operator disarm does not re-arm" || assert_fail "apply re-armed over a disarm: $OUT"

echo ""
echo "Results: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
