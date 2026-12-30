#!/usr/bin/env bash
# Hermetic cases for himmel-update.sh --rebuild-stale: stub tools on PATH, a sandboxed HOME, a throwaway checkout.
# Usage: bash scripts/test-himmel-update-rebuild-stale.sh
# Promise: --rebuild-stale rebuilds only stale components, never pulls, and never stamps a build from a revision it did not start on.
set -uo pipefail

SCRIPT="$(cd "$(dirname "$0")" && pwd)/himmel-update.sh"
[ -f "$SCRIPT" ] || { echo "FAIL: $SCRIPT not found" >&2; exit 1; }

# shellcheck source=lib/himmel-tmp.sh
TMP="$(. "$(dirname "$0")/lib/himmel-tmp.sh" && himmel_tmp_mkdir himmel-update-rebuild-stale)" || exit 1
trap 'rm -rf "$TMP"' EXIT

unset CLAUDE_CONFIG_DIR CODEX_HOME HERMES_HOME HIMMEL_HOME HIMMEL_CONFIG_DIR XDG_CONFIG_HOME XDG_STATE_HOME \
    HIMMEL_UPDATE_CHANNEL HIMMEL_UPDATE_AUTOSTASH HIMMEL_UPDATE_LOG_DIR HIMMEL_UPDATE_VERBOSE HIMMEL_UPDATE_NO_SUDO \
    HIMMELCTL_CACHE_DIR HIMMELCTL_SYSTEMD_USER_UNIT_DIR HIMMEL_MARKETPLACE_JSON HIMMEL_INSTALLED_PLUGINS_JSON \
    HIMMEL_UPDATE_LIB HIMMEL_UPDATE_LOGGING CLAUDECODE NO_COLOR FORCE_COLOR RS_MOVE_HEAD RS_BUN_FAIL PS_ROWS
export USERPROFILE=''

# shellcheck source=lib/himmel-update-fixtures.sh
. "$(cd "$(dirname "$0")" && pwd)/lib/himmel-update-fixtures.sh"

RS_BIN="$TMP/bin"; mkdir -p "$RS_BIN"
cat > "$RS_BIN/logged-tool" <<'STUB'
#!/bin/sh
printf '%s|%s|%s\n' "$(basename "$0")" "$(pwd)" "$*" >> "$RS_CALLS"
case "$(basename "$0") $*" in
    "npm install --silent"|"npm run build --silent"|"bun install --frozen-lockfile"|"bun run build"|"claude plugin marketplace update himmel") ;;
    "systemctl --user is-active himmel-ui.service"|"systemctl --user reset-failed himmel-ui.service"|"systemctl --user restart himmel-ui.service") ;;
    "curl "*) ;;
    *) echo "stub: unexpected call: $(basename "$0") $*" >&2; exit 64 ;;
esac
[ "$(basename "$0")" != bun ] || { [ "$1 $2" = "run build" ] && [ "${RS_BUN_FAIL:-}" = "1" ] && { echo "error: build exploded" >&2; exit 1; }; }
[ -z "${RS_MOVE_HEAD:-}" ] || [ "$(basename "$0") $1 $2" != "npm run build" ] || {
    printf 'jira v3\n' > "$RS_MOVE_HEAD/scripts/jira/src/index.ts"
    git -C "$RS_MOVE_HEAD" add -f scripts/jira/src/index.ts && git -C "$RS_MOVE_HEAD" commit -q -m three || exit 1
}
[ -z "${RS_SEE_LOCK:-}" ] || [ "$(basename "$0") $*" != "bun run build" ] || cp "$HOME/.himmel/state/config-ui/write.lock" "$RS_SEE_LOCK" 2>/dev/null
[ "$(basename "$0")" != systemctl ] || case "$*" in *is-active*) echo active ;; esac
exit 0
STUB
for tool in bun npm systemctl curl claude; do cp "$RS_BIN/logged-tool" "$RS_BIN/$tool"; done
rm -f "$RS_BIN/logged-tool"
cat > "$RS_BIN/ps" <<'STUB'
#!/bin/sh
[ -z "${PS_ROWS:-}" ] || printf '%s\n' "$PS_ROWS"
exit 0
STUB
chmod +x "$RS_BIN"/*
mkdir -p "$TMP/proc"

SRC_SCRIPTS="$(dirname "$SCRIPT")"
_n=0

make_rs_repo() {
    _n=$((_n + 1))
    RS_BASE="$TMP/case_$_n"
    CHECKOUT_DIR="$RS_BASE/checkout"
    RS_HOME="$RS_BASE/home"
    mkdir -p "$CHECKOUT_DIR" "$RS_HOME"
    git init --quiet "$CHECKOUT_DIR"
    git -C "$CHECKOUT_DIR" config user.email "test@test.test"
    git -C "$CHECKOUT_DIR" config user.name "Test"
    mkdir -p "$CHECKOUT_DIR/scripts/config-ui/agui-web" "$CHECKOUT_DIR/scripts/jira/src" \
        "$CHECKOUT_DIR/scripts/station-ops" "$CHECKOUT_DIR/marketplace" "$CHECKOUT_DIR/.git/info"
    printf 'scripts/\n' >> "$CHECKOUT_DIR/.git/info/exclude"
    printf 'readme v1\n' > "$CHECKOUT_DIR/README.md"
    printf '{}\n' > "$CHECKOUT_DIR/scripts/config-ui/agui-web/package.json"
    printf 'server v1\n' > "$CHECKOUT_DIR/scripts/config-ui/server.ts"
    printf '{}\n' > "$CHECKOUT_DIR/scripts/jira/package.json"
    printf 'jira v1\n' > "$CHECKOUT_DIR/scripts/jira/src/index.ts"
    printf '{}\n' > "$CHECKOUT_DIR/marketplace/plugin.json"
    mkdir -p "$CHECKOUT_DIR/scripts/himmelctl/lib" "$CHECKOUT_DIR/scripts/hooks"
    printf '{"flags":[]}\n' > "$CHECKOUT_DIR/scripts/himmelctl/lib/bypass-flags.json"
    printf 'lib v1\n' > "$CHECKOUT_DIR/scripts/hooks/t3-maintainer-lib.sh"
    printf '{}\n' > "$CHECKOUT_DIR/scripts/jira/tsconfig.json"
    cat > "$CHECKOUT_DIR/scripts/station-ops/bypass-service.sh" <<'SVC'
#!/bin/sh
if [ "$2" = "--check" ]; then
    [ ! -f "$HOME/bypass-check-fail" ] || { echo "failed: cannot reach the service manager"; exit 1; }
    [ -f "$HOME/bypass-stale" ] && echo "would restart the unit (script changed)" || echo "current"
    exit 0
fi
printf '%s\n' "bypass-service|$*" >> "$RS_CALLS"
echo "restarted the unit"
SVC
    git -C "$CHECKOUT_DIR" add -f -A
    git -C "$CHECKOUT_DIR" commit --quiet -m one
    printf 'readme v2\n' > "$CHECKOUT_DIR/README.md"
    printf 'server v2\n' > "$CHECKOUT_DIR/scripts/config-ui/server.ts"
    printf 'jira v2\n' > "$CHECKOUT_DIR/scripts/jira/src/index.ts"
    printf '{"v":2}\n' > "$CHECKOUT_DIR/marketplace/plugin.json"
    git -C "$CHECKOUT_DIR" add -f -A
    git -C "$CHECKOUT_DIR" commit --quiet -m two
    mkdir -p "$CHECKOUT_DIR/scripts/guardrails" "$CHECKOUT_DIR/scripts/lib"
    cp "$SCRIPT" "$CHECKOUT_DIR/scripts/himmel-update.sh"
    cp "$SRC_SCRIPTS/guardrails/lib.sh" "$CHECKOUT_DIR/scripts/guardrails/lib.sh"
    for lib in prim cadence-format resolve-hermes-py load-dotenv resolve-bun claude-version update-channel plugin-cache-drift; do
        cp "$SRC_SCRIPTS/lib/$lib.sh" "$CHECKOUT_DIR/scripts/lib/$lib.sh"
    done
    mkdir -p "$CHECKOUT_DIR/scripts/config-ui/agui-web/dist" "$CHECKOUT_DIR/scripts/jira/dist"
    printf 'built\n' > "$CHECKOUT_DIR/scripts/config-ui/agui-web/dist/index.html"
    printf 'built\n' > "$CHECKOUT_DIR/scripts/jira/dist/index.js"
    mkdir -p "$RS_HOME/.himmel/state"
    for m in config-ui-built-tree jira_cli-built-tree marketplace-built-tree; do
        printf 'old\n' > "$RS_HOME/.himmel/state/$m"
    done
}

run_rs() {
    rs_calls="$RS_BASE/calls.log"; : > "$rs_calls"
    rs_rc=0
    rs_out=$(
        cd "$CHECKOUT_DIR" && env HOME="$RS_HOME" RS_CALLS="$rs_calls" PATH="$RS_BIN:$PATH" \
            HIMMEL_UPDATE_CLAUDE_BIN="$RS_BIN/claude" HIMMEL_UPDATE_PROC_ROOT="$TMP/proc" HIMMEL_UI_CONFIRM_SECS=1 \
            "$@" bash scripts/himmel-update.sh -vvv --no-color --rebuild-stale 2>&1
    ) || rs_rc=$?
    rs_log=$(cat "$rs_calls")
}

none_called() { [ -z "$(grep -E "$1" <<< "$rs_log" || true)" ]; }

echo "Test 1: dirty checkout, HEAD ahead of every build — all four components rebuild, the dirty file is untouched, nothing is pulled or stashed"
make_rs_repo
printf 'my local edit\n' > "$CHECKOUT_DIR/README.md"
head_before=$(git -C "$CHECKOUT_DIR" rev-parse HEAD)
status_before=$(git -C "$CHECKOUT_DIR" status --porcelain --untracked-files=no)
touch "$RS_HOME/bypass-stale"
run_rs
assert_eq "dirty tree: rc 0" "0" "$rs_rc"
assert_contains "config_ui: builds the bundle" "bun|.*agui-web|run build" "$rs_log"
assert_contains "config_ui: restarts himmel-ui.service" "systemctl|.*|--user restart himmel-ui.service" "$rs_log"
assert_contains "jira_cli: builds" "npm|.*scripts/jira|run build" "$rs_log"
assert_contains "bypass_daemon: restarted through its service script" "bypass-service|restart-if-changed" "$rs_log"
assert_contains "marketplace: re-synced" "claude|.*|plugin marketplace update himmel" "$rs_log"
assert_eq "README edit is byte-identical" "my local edit" "$(cat "$CHECKOUT_DIR/README.md")"
assert_eq "git status unchanged (the edit is still uncommitted, nothing else dirty)" "$status_before" "$(git -C "$CHECKOUT_DIR" status --porcelain --untracked-files=no)"
assert_eq "HEAD did not move" "$head_before" "$(git -C "$CHECKOUT_DIR" rev-parse HEAD)"
assert_eq "no stash was made" "" "$(git -C "$CHECKOUT_DIR" stash list)"
assert_eq "config-ui built-tree stamped to HEAD" "$(git -C "$CHECKOUT_DIR" rev-parse HEAD:scripts/config-ui)" "$(cat "$RS_HOME/.himmel/state/config-ui-built-tree")"
assert_eq "jira built-tree stamped (no longer 'old')" "0" "$(grep -c '^old$' "$RS_HOME/.himmel/state/jira_cli-built-tree" || true)"
assert_eq "marketplace built-tree stamped to HEAD" "$(git -C "$CHECKOUT_DIR" rev-parse HEAD:marketplace)" "$(cat "$RS_HOME/.himmel/state/marketplace-built-tree")"

echo "Test 2: a second run finds everything current and does nothing"
rm -f "$RS_HOME/bypass-stale"
run_rs
assert_eq "second run: rc 0" "0" "$rs_rc"
assert_eq "second run: no build, restart or sync call" "" "$rs_log"
assert_contains "second run: rows say current" "config_ui  *current" "$rs_out"

echo "Test 3: uncommitted edits under scripts/config-ui — config_ui is deferred, the others still rebuild"
make_rs_repo
printf 'unsaved server work\n' > "$CHECKOUT_DIR/scripts/config-ui/server.ts"
run_rs
assert_eq "dirty config-ui: rc 0" "0" "$rs_rc"
if none_called 'bun\||himmel-ui.service'; then assert_pass "dirty config-ui: no bundle build, no restart"; else assert_fail "dirty config-ui: touched the UI: $rs_log"; fi
assert_contains "dirty config-ui: row says deferred" "config_ui  *deferred  *uncommitted edits under scripts/config-ui" "$rs_out"
assert_contains "dirty config-ui: jira still rebuilds" "npm|.*scripts/jira|run build" "$rs_log"
assert_eq "dirty config-ui: the edit is intact" "unsaved server work" "$(cat "$CHECKOUT_DIR/scripts/config-ui/server.ts")"
assert_eq "dirty config-ui: built-tree not stamped" "old" "$(cat "$RS_HOME/.himmel/state/config-ui-built-tree")"

echo "Test 4: a running review panel defers the whole run"
make_rs_repo
run_rs PS_ROWS="4242 bash /x/scripts/cr/critic-panel.sh --branch feat/x"
assert_eq "panel running: rc 0 (a deferral is not a failure)" "0" "$rs_rc"
assert_contains "panel running: says deferred and names the panel" "deferred: .*review panel still running: pid 4242 critic-panel.sh" "$rs_out"
assert_eq "panel running: nothing built, restarted or synced" "" "$rs_log"
assert_eq "panel running: nothing stamped" "old" "$(cat "$RS_HOME/.himmel/state/jira_cli-built-tree")"

echo "Test 5: a live Config UI action (write lock held by a running process) defers the run; a dead owner's lock does not"
make_rs_repo
mkdir -p "$RS_HOME/.himmel/state/config-ui"
printf '%s tok\n' "$$" > "$RS_HOME/.himmel/state/config-ui/write.lock"
run_rs
assert_eq "live lock: rc 0" "0" "$rs_rc"
assert_contains "live lock: says a Config UI action is running" "deferred: a Config UI action is running" "$rs_out"
assert_eq "live lock: nothing built or restarted" "" "$rs_log"
sleep 0 & dead_pid=$!; wait "$dead_pid"
printf '%s tok\n' "$dead_pid" > "$RS_HOME/.himmel/state/config-ui/write.lock"
run_rs
assert_contains "dead owner's lock: proceeds and builds" "bun|.*agui-web|run build" "$rs_log"

if command -v flock >/dev/null 2>&1; then
    echo "Test 5b: a second rebuild waits for the one that runs"
    make_rs_repo
    mkdir -p "$RS_HOME/.himmel/state"
    flock "$RS_HOME/.himmel/state/rebuild-stale.flock" sh -c "sleep 8; : > '$RS_BASE/released'" &
    holder=$!
    sleep 1
    run_rs
    assert_eq "second rebuild: waited for the first" "yes" "$([ -f "$RS_BASE/released" ] && echo yes || echo no)"
    assert_eq "second rebuild: rc 0" "0" "$rs_rc"
    wait "$holder"
fi

echo "Test 5c: a running rebuild holds the Config UI write lock and frees it afterwards"
make_rs_repo
run_rs RS_SEE_LOCK="$RS_BASE/seen-lock"
assert_eq "rebuild: write lock held during the build" "yes" "$([ -s "$RS_BASE/seen-lock" ] && echo yes || echo no)"
assert_eq "rebuild: write lock freed afterwards" "no" "$([ -e "$RS_HOME/.himmel/state/config-ui/write.lock" ] && echo yes || echo no)"

echo "Test 6: a failing bundle build is reported, the other components still run, rc 1"
make_rs_repo
run_rs RS_BUN_FAIL=1
assert_eq "bun build fails: rc 1" "1" "$rs_rc"
assert_contains "bun build fails: config_ui row says failed" "config_ui  *failed" "$rs_out"
assert_contains "bun build fails: jira still rebuilt" "npm|.*scripts/jira|run build" "$rs_log"
if none_called 'restart himmel-ui.service'; then assert_pass "bun build fails: the service is not restarted onto a broken build"; else assert_fail "bun build fails: restarted anyway"; fi
assert_eq "bun build fails: retry marker left for the next run" "yes" "$([ -f "$RS_HOME/.himmel/state/config-ui-rebuild-pending" ] && echo yes || echo no)"

echo "Test 7: a dirty jira source is never built from or stamped"
make_rs_repo
printf 'jira unsaved\n' >> "$CHECKOUT_DIR/scripts/jira/src/index.ts"
run_rs
assert_contains "dirty jira: deferred" "jira_cli  *deferred" "$rs_out"
if none_called 'npm\|'; then assert_pass "dirty jira: no npm call"; else assert_fail "dirty jira: built from uncommitted source"; fi
assert_eq "dirty jira: not stamped" "old" "$(cat "$RS_HOME/.himmel/state/jira_cli-built-tree")"

echo "Test 8: a linked worktree and a non-git install are left alone"
make_rs_repo
git -C "$CHECKOUT_DIR" worktree add --quiet -b wt-branch "$RS_BASE/linked" >/dev/null 2>&1
mkdir -p "$RS_BASE/linked/scripts/guardrails" "$RS_BASE/linked/scripts/lib"
cp "$CHECKOUT_DIR/scripts/himmel-update.sh" "$RS_BASE/linked/scripts/"
cp "$CHECKOUT_DIR/scripts/guardrails/lib.sh" "$RS_BASE/linked/scripts/guardrails/"
cp "$CHECKOUT_DIR"/scripts/lib/*.sh "$RS_BASE/linked/scripts/lib/"
CHECKOUT_DIR="$RS_BASE/linked"; run_rs
assert_eq "linked worktree: rc 0" "0" "$rs_rc"
assert_contains "linked worktree: skipped with the reason" "linked worktree" "$rs_out"
assert_eq "linked worktree: nothing called" "" "$rs_log"
make_rs_repo
rm -rf "$CHECKOUT_DIR/.git"
run_rs
assert_eq "non-git install: rc 0" "0" "$rs_rc"
assert_contains "non-git install: points at himmelctl update" "not a git checkout" "$rs_out"
assert_eq "non-git install: nothing called" "" "$rs_log"

echo "Test 9: the normal update's own jira and marketplace builds stamp too, so --rebuild-stale does not redo them"
make_rs_repo
rs9_rc=0
rs9_out=$(
    cd "$CHECKOUT_DIR" && env HOME="$RS_HOME" RS_CALLS="$RS_BASE/calls9.log" PATH="$RS_BIN:$PATH" HIMMEL_UPDATE_CLAUDE_BIN="$RS_BIN/claude" HIMMEL_UPDATE_LIB=1 \
        bash -c '. scripts/himmel-update.sh; update_jira_cli apply >/dev/null; update_marketplace apply >/dev/null; echo done' 2>&1
) || rs9_rc=$?
assert_eq "normal-chain builders: rc 0" "0" "$rs9_rc"
assert_contains "normal-chain builders: ran" "done" "$rs9_out"
assert_eq "normal chain stamped jira" "0" "$(grep -c '^old$' "$RS_HOME/.himmel/state/jira_cli-built-tree" || true)"
assert_eq "normal chain stamped marketplace" "$(git -C "$CHECKOUT_DIR" rev-parse HEAD:marketplace)" "$(cat "$RS_HOME/.himmel/state/marketplace-built-tree")"

echo "Test 10: --help documents the mode"
help_out=$(bash "$SCRIPT" --help 2>&1) || true
assert_contains "--help lists --rebuild-stale" "  --rebuild-stale  " "$help_out"

echo "Test 11: HEAD moves while a component builds — the build is not stamped as current, the next run redoes it"
make_rs_repo
run_rs RS_MOVE_HEAD="$CHECKOUT_DIR"
assert_eq "moved-HEAD run: rc 0" "0" "$rs_rc"
assert_eq "jira stamp is not written for a build that started before the move" "1" "$(grep -c '^old$' "$RS_HOME/.himmel/state/jira_cli-built-tree" || true)"
run_rs
assert_contains "next run rebuilds jira" "npm|.*scripts/jira|run build" "$rs_log"
assert_eq "next run stamps the new tree" "0" "$(grep -c '^old$' "$RS_HOME/.himmel/state/jira_cli-built-tree" || true)"
run_rs
assert_eq "the run after that has nothing to do" "" "$rs_log"

echo "Test 12: an uncommitted edit to any file the bypass launcher refuses to start on defers its restart"
for f in scripts/himmelctl/lib/bypass-flags.json scripts/hooks/t3-maintainer-lib.sh scripts/station-ops/bypass-service.sh; do
    make_rs_repo
    touch "$RS_HOME/bypass-stale"
    printf 'unsaved\n' >> "$CHECKOUT_DIR/$f"
    run_rs
    assert_contains "edited $f: the bypass row says deferred" "bypass_daemon  *deferred" "$rs_out"
    if none_called 'bypass-service\|restart-if-changed'; then assert_pass "edited $f: the launcher is not restarted"; else assert_fail "edited $f: restarted onto an edited input"; fi
done

echo "Test 13: the Jira compiler configuration is a build input"
make_rs_repo
run_rs
assert_eq "tsconfig: first run rc 0" "0" "$rs_rc"
printf '{"compilerOptions":{"strict":true}}\n' > "$CHECKOUT_DIR/scripts/jira/tsconfig.json"
git -C "$CHECKOUT_DIR" add -f scripts/jira/tsconfig.json
git -C "$CHECKOUT_DIR" commit --quiet -m tsconfig
run_rs
assert_contains "a committed tsconfig change alone rebuilds jira" "npm|.*scripts/jira|run build" "$rs_log"
make_rs_repo
printf '{"unsaved":true}\n' > "$CHECKOUT_DIR/scripts/jira/tsconfig.json"
run_rs
assert_contains "an edited tsconfig defers the jira build" "jira_cli  *deferred" "$rs_out"
if none_called 'npm\|'; then assert_pass "an edited tsconfig: no npm call"; else assert_fail "an edited tsconfig: built from it"; fi

echo "Test 14: a new untracked source file under a component's paths defers its build"
make_rs_repo
printf 'dist/\n' > "$CHECKOUT_DIR/.git/info/exclude"
printf 'export {}\n' > "$CHECKOUT_DIR/scripts/jira/src/new-command.ts"
run_rs
assert_contains "untracked jira source: deferred" "jira_cli  *deferred" "$rs_out"
if none_called 'npm\|'; then assert_pass "untracked jira source: no npm call"; else assert_fail "untracked jira source: built from it"; fi
assert_eq "untracked jira source: not stamped" "old" "$(cat "$RS_HOME/.himmel/state/jira_cli-built-tree")"

echo "Test 15: a bypass launcher check that fails is a failure, never a current component"
make_rs_repo
touch "$RS_HOME/bypass-check-fail"
run_rs
assert_eq "failed bypass check: rc 1" "1" "$rs_rc"
assert_contains "failed bypass check: the row says failed with the reason" "bypass_daemon  *failed  *cannot reach the service manager" "$rs_out"
if none_called 'bypass-service\|restart-if-changed'; then assert_pass "failed bypass check: nothing restarted"; else assert_fail "failed bypass check: restarted"; fi
assert_contains "failed bypass check: the other components still rebuilt" "npm|.*scripts/jira|run build" "$rs_log"

echo "Test 16: the tool stub refuses a call the updater never makes"
stub_rc=0; RS_CALLS="$TMP/stub-calls.log" "$RS_BIN/npm" run build --silent -- --noEmit >/dev/null 2>&1 || stub_rc=$?
assert_eq "npm stub: an extra build argument is refused" "64" "$stub_rc"
stub_rc=0; RS_CALLS="$TMP/stub-calls.log" "$RS_BIN/bun" run build --watch >/dev/null 2>&1 || stub_rc=$?
assert_eq "bun stub: an extra build argument is refused" "64" "$stub_rc"

echo
echo "RESULTS: ${pass:-0} passed, ${fail:-0} failed"
[ "${fail:-0}" -eq 0 ] || exit 1
exit 0
