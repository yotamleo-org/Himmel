#!/usr/bin/env bash
# test-himmel-update-check.sh — hermetic cases for the --check (read-only) and
# --plugins-check / --only paths of scripts/himmel-update.sh,

set -euo pipefail

SCRIPT="$(cd "$(dirname "$0")" && pwd)/himmel-update.sh"

if [ ! -f "$SCRIPT" ]; then
    echo "FAIL: $SCRIPT not found" >&2
    exit 1
fi

TMP="$(mktemp -d "${TMPDIR:-/tmp}/himmel-update-check.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT
# shellcheck source=lib/testlib-npm-view-stub.sh
. "$(cd "$(dirname "$0")" && pwd)/lib/testlib-npm-view-stub.sh"
npm_view_stub "$TMP/npm-view" || exit 1

export HIMMELCTL_CACHE_DIR="$TMP/himmelctl-cache"
mkdir -p "$HIMMELCTL_CACHE_DIR"
echo '{"targets":{"user":{"items":{"wiring-statusline":{"enabled":true,"overrides":{}},"claude-plugins-pluginSet":{"enabled":true,"overrides":{}}}}}}' > "$HIMMELCTL_CACHE_DIR/state.json"
unset HIMMEL_UPDATE_CHANNEL

export HOME="$TMP/suite-home"
export CLAUDE_CONFIG_DIR="$TMP/suite-no-claude-config"
export CLAUDE_BIN="$TMP/not-installed" HIMMEL_UPDATE_CLAUDE_BIN="$TMP/not-installed"
export CODEX_BIN="$TMP/not-installed"
mkdir -p "$HOME/.claude"
REAL_NPM="$(command -v npm 2>/dev/null || true)"
if [ -n "$REAL_NPM" ]; then
    mkdir -p "$TMP/npm-shim" || exit 1
    cat > "$TMP/npm-shim/npm" <<NPM || exit 1
#!/bin/sh
[ "\$1" = view ] && exit 1
exec $(printf '%q' "$REAL_NPM") "\$@"
NPM
    chmod +x "$TMP/npm-shim/npm" || exit 1
    export PATH="$TMP/npm-shim:$PATH"
fi

# shellcheck source=lib/himmel-update-fixtures.sh
. "$(cd "$(dirname "$0")" && pwd)/lib/himmel-update-fixtures.sh"

make_repo_behind() {
    local n="${1:-1}"
    _repo_counter=$((_repo_counter + 1))
    local base="$TMP/repo_${n}_${_repo_counter}"
    local bare="$base/upstream.git"
    local clone="$base/checkout"
    mkdir -p "$bare" "$clone"

    git init --bare --quiet "$bare"
    git init --quiet "$clone"
    git -C "$clone" config user.email "test@test.test"
    git -C "$clone" config user.name "Test"
    git -C "$clone" remote add origin "$bare"
    printf 'init\n' > "$clone/file.txt"
    git -C "$clone" add file.txt
    git -C "$clone" commit --quiet -m "init"

    local defbranch
    defbranch=$(git -C "$clone" rev-parse --abbrev-ref HEAD)
    git -C "$clone" push --quiet origin "HEAD:$defbranch" 2>/dev/null
    git -C "$clone" branch --quiet --set-upstream-to="origin/$defbranch" "$defbranch" 2>/dev/null || \
        git -C "$clone" branch --quiet -u "origin/$defbranch" "$defbranch" 2>/dev/null || true

    if [ "$n" -gt 0 ]; then
        local work="$base/work"
        git clone --quiet "$bare" "$work" 2>/dev/null
        git -C "$work" config user.email "test@test.test"
        git -C "$work" config user.name "Test"
        local i
        for i in $(seq 1 "$n"); do
            printf '%s\n' "upstream-commit-$i" > "$work/file.txt"
            git -C "$work" add file.txt
            git -C "$work" commit --quiet -m "upstream $i"
        done
        git -C "$work" push --quiet origin "$defbranch" 2>/dev/null
    fi

    mkdir -p "$clone/scripts"
    cp "$SCRIPT" "$clone/scripts/himmel-update.sh"
    local src_scripts; src_scripts="$(dirname "$SCRIPT")"
    mkdir -p "$clone/scripts/guardrails" "$clone/scripts/lib"
    cp "$src_scripts/guardrails/lib.sh"      "$clone/scripts/guardrails/lib.sh"
    cp "$src_scripts/lib/cadence-format.sh"  "$clone/scripts/lib/cadence-format.sh"
    cp "$src_scripts/lib/load-dotenv.sh"       "$clone/scripts/lib/load-dotenv.sh"
    cp "$src_scripts/lib/resolve-bun.sh"        "$clone/scripts/lib/resolve-bun.sh"
    cp "$src_scripts/lib/claude-version.sh"        "$clone/scripts/lib/claude-version.sh"
    cp "$src_scripts/lib/update-channel.sh"        "$clone/scripts/lib/update-channel.sh"
    cp "$src_scripts/lib/plugin-cache-drift.sh"        "$clone/scripts/lib/plugin-cache-drift.sh"
    CHECKOUT_DIR="$clone"
}
if [ "${1:-}" = "--selftest-hermetic" ]; then
    make_repo_behind 2
    bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --check 2>&1
    exit $?
fi

echo "== suite hermeticity =="
STATION_DIR="$TMP/station-profile"
mkdir -p "$STATION_DIR"
printf '{"channel":"stable"}\n' > "$STATION_DIR/install-profile.json"
station="$(HIMMELCTL_CACHE_DIR="$STATION_DIR" bash "$0" --selftest-hermetic)"; station_rc=$?
clean="$(bash "$0" --selftest-hermetic)"; clean_rc=$?
if [ "$station_rc" -eq 0 ] && [ "$clean_rc" -eq 0 ] && grepq "$station" 'behind:   2' && grepq "$clean" 'behind:   2'; then
    assert_pass "suite is hermetic to a station install profile"
else
    assert_fail "suite is hermetic to a station install profile (station_rc=$station_rc clean_rc=$clean_rc station='$station' clean='$clean')"
fi

echo "Test 1: --check behind=2 → reports count + /himmel-ops:himmel-update"
make_repo_behind 2
out=$(bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --check 2>&1) || true
assert_contains "behind=2: behind count reported" "behind:   2" "$out"
assert_contains "behind=2: points at /himmel-ops:himmel-update" "/himmel-ops:himmel-update" "$out"
assert_contains "behind=2: references himmel-update.sh" "scripts/himmel-update.sh" "$out"

echo "Test 2: --check behind=0 → reports up to date"
make_repo_behind 0
mkdir -p "$CHECKOUT_DIR/scripts/cleanup"
printf '#!/usr/bin/env bash\necho "retire-map-jobs ran [$*]"\n' > "$CHECKOUT_DIR/scripts/cleanup/retire-map-jobs.sh"
out=$(bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --check 2>&1) || true
assert_contains "behind=0: behind count is 0" "behind:   0" "$out"
assert_contains "behind=0: up to date message" "up to date" "$out"
assert_contains "off a terminal the first step prints one plain line" "\\[1/25\\] checkout (" "$out"
assert_contains "the step total matches the steps run" "\\[25/25\\] cron runners (" "$out"
assert_contains "--check only previews the clean-up of the code map's jobs" "retire-map-jobs ran \\[--check\\]" "$out"
git -C "$CHECKOUT_DIR" worktree add --quiet -b linked --track "$CHECKOUT_DIR-wt" "origin/$(git -C "$CHECKOUT_DIR" rev-parse --abbrev-ref HEAD)"
cp -R "$CHECKOUT_DIR/scripts" "$CHECKOUT_DIR-wt/"
out=$(bash "$CHECKOUT_DIR-wt/scripts/himmel-update.sh" --check -v 2>&1) || true
assert_contains "a linked worktree leaves the code map's jobs alone and says why" "scheduled jobs of the code map: skipped (run from a linked worktree" "$out"
assert_eq "a linked worktree does not start the clean-up" "0" "$(grep -c 'retire-map-jobs ran' <<< "$out")"

echo "Test 3: --plugins-check → classifies installed / shadowed / missing"
make_repo_behind 0
PFIX="$TMP/plugins_fix"
mkdir -p "$PFIX"
cat > "$PFIX/marketplace.json" <<'JSON'
{ "name": "himmel", "plugins": [ {"name":"a"}, {"name":"b"}, {"name":"c"} ] }
JSON
cat > "$PFIX/installed.json" <<'JSON'
{ "version": 1, "plugins": { "a@himmel": [], "b@ext-market": [], "z@himmel": [] } }
JSON
out=$(HIMMEL_MARKETPLACE_JSON="$PFIX/marketplace.json" \
      HIMMEL_INSTALLED_PLUGINS_JSON="$PFIX/installed.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --plugins-check 2>&1) || true
assert_contains "gap: counts 1/3 from @himmel" "1/3 @himmel plugins installed" "$out"
assert_contains "gap: missing 'c' → install hint" "claude plugin install c@himmel" "$out"
assert_contains "gap: shadowed 'b' names the foreign market" "b@ext-market" "$out"
assert_contains "gap: shadowed section points at migrate script" "migrate-plugin-to-himmel.sh" "$out"

echo "Test 4: --plugins-check → all installed from @himmel reports clean"
cat > "$PFIX/installed-all.json" <<'JSON'
{ "version": 1, "plugins": { "a@himmel": [], "b@himmel": [], "c@himmel": [] } }
JSON
out=$(HIMMEL_MARKETPLACE_JSON="$PFIX/marketplace.json" \
      HIMMEL_INSTALLED_PLUGINS_JSON="$PFIX/installed-all.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --plugins-check 2>&1) || true
assert_contains "no readable version: says so with the number" "3/3 @himmel plugins installed, 3 not compared (no version to read): a b c." "$out"

printf '{ "name": "himmel", "plugins": [ { "name": "a", "version": "1.0.0" }, { "name": "b", "version": "1.0.0" }, { "name": "c", "version": "2.0.0" } ] }\n' > "$PFIX/marketplace-versions.json"
printf '{ "version": 2, "plugins": { "a@himmel": [ { "scope": "user", "version": "1.0.0" } ], "b@himmel": [ { "scope": "user", "version": "1.0.0" } ], "c@himmel": [ { "scope": "user", "version": "2.0.0" } ] } }\n' > "$PFIX/installed-current.json"
printf '{ "version": 2, "plugins": { "a@himmel": [ { "scope": "user", "version": "1.0.0" } ], "b@himmel": [ { "scope": "user", "version": "1.0.0" } ], "c@himmel": [ { "scope": "user", "version": "1.0.0" } ] } }\n' > "$PFIX/installed-behind.json"
plugins_line() {
    HIMMEL_MARKETPLACE_JSON="$PFIX/marketplace-versions.json" HIMMEL_INSTALLED_PLUGINS_JSON="$1" \
        bash "$CHECKOUT_DIR/scripts/himmel-update.sh" "${@:2}" 2>&1 || true
}
out=$(plugins_line "$PFIX/installed-current.json" --plugins-check)
assert_contains "all current: says none is older" "3/3 @himmel plugins installed, none older than the checkout." "$out"
out=$(plugins_line "$PFIX/installed-behind.json" --plugins-check)
assert_contains "one behind: installed and behind are two numbers" "3/3 @himmel plugins installed, 1 behind the checkout: c(1.0.0->2.0.0)." "$out"
out=$(plugins_line "$PFIX/installed-behind.json" --only plugins)
assert_contains "one behind: the status row says behind, not up-to-date" "plugins        behind" "$out"
out=$(HIMMEL_MARKETPLACE_JSON="$PFIX/marketplace.json" HIMMEL_INSTALLED_PLUGINS_JSON="$PFIX/installed-current.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --plugins-check 2>&1) || true
assert_contains "checkout names no version: counted as not compared" "3/3 @himmel plugins installed, 3 not compared (no version to read): a b c." "$out"

echo "Test 5: rewire_statusline → migrates only existing himmel statusLine wiring"
REAL_ROOT="$(cd "$(dirname "$SCRIPT")/.." && pwd)"
REAL_ROOT_FWD="${REAL_ROOT//\\//}"
EXPECTED_HUD_JS="$REAL_ROOT_FWD/marketplace/plugins/claude-hud/dist/index.js"
EXPECTED_HUD_CMD="[ -f \"$EXPECTED_HUD_JS\" ] && exec node \"$EXPECTED_HUD_JS\" || true"

run_rewire_statusline() {
    local p="$1"
    (
        set -euo pipefail
        # shellcheck disable=SC1090
        HIMMEL_UPDATE_LIB=1 . "$SCRIPT"
        CLAUDE_USER_SETTINGS="$p" rewire_statusline
    )
}

printf '%s' '{"statusLine":{"type":"command","command":"bash \"C:/old/himmel/scripts/where-are-we/statusline.sh\""},"env":{"KEEP":"1"},"theme":"dark"}' > "$TMP/sl-old.json"
if run_rewire_statusline "$TMP/sl-old.json" >/dev/null 2>&1; then
    assert_pass "rewire old bash bar: rc 0"
else
    assert_fail "rewire old bash bar: rc non-zero"
fi
assert_eq "rewire old bash bar: hud command" "$EXPECTED_HUD_CMD" "$(jq -r '.statusLine.command' "$TMP/sl-old.json")"
assert_eq "rewire old bash bar: hud env gate" "1" "$(jq -r '.env.CLAUDE_HUD_ALLOW_EXTRA_CMD' "$TMP/sl-old.json")"
assert_eq "rewire old bash bar: preserves env sibling" "1" "$(jq -r '.env.KEEP' "$TMP/sl-old.json")"
assert_eq "rewire old bash bar: preserves theme" "dark" "$(jq -r '.theme' "$TMP/sl-old.json")"

printf '%s' '{"statusLine":{"type":"command","command":"bash \"C:/old/himmel/scripts/statusline/bin/statusline.sh\""}}' > "$TMP/sl-vendored.json"
if run_rewire_statusline "$TMP/sl-vendored.json" >/dev/null 2>&1; then
    assert_pass "rewire old vendored bar: rc 0"
else
    assert_fail "rewire old vendored bar: rc non-zero"
fi
assert_eq "rewire old vendored bar: hud command" "$EXPECTED_HUD_CMD" "$(jq -r '.statusLine.command' "$TMP/sl-vendored.json")"

printf '%s' '{"statusLine":{"type":"command","command":"bash /opt/mine.sh"}}' > "$TMP/sl-custom.json"
cp "$TMP/sl-custom.json" "$TMP/sl-custom.before"
if run_rewire_statusline "$TMP/sl-custom.json" >/dev/null 2>&1; then
    assert_pass "rewire custom statusLine: rc 0"
else
    assert_fail "rewire custom statusLine: rc non-zero"
fi
if cmp -s "$TMP/sl-custom.before" "$TMP/sl-custom.json"; then
    assert_pass "rewire custom statusLine: unchanged"
else
    assert_fail "rewire custom statusLine: changed unexpectedly"
fi

printf '%s' '{"theme":"dark"}' > "$TMP/sl-none.json"
cp "$TMP/sl-none.json" "$TMP/sl-none.before"
if run_rewire_statusline "$TMP/sl-none.json" >/dev/null 2>&1; then
    assert_pass "rewire no statusLine: rc 0"
else
    assert_fail "rewire no statusLine: rc non-zero"
fi
if cmp -s "$TMP/sl-none.before" "$TMP/sl-none.json"; then
    assert_pass "rewire no statusLine: unchanged"
else
    assert_fail "rewire no statusLine: changed unexpectedly"
fi

if run_rewire_statusline "$TMP/sl-missing.json" >/dev/null 2>&1; then
    assert_pass "rewire absent settings: rc 0"
else
    assert_fail "rewire absent settings: rc non-zero"
fi
if [ ! -e "$TMP/sl-missing.json" ]; then
    assert_pass "rewire absent settings: file not created"
else
    assert_fail "rewire absent settings: file created unexpectedly"
fi

printf '%s' '{"statusLine":' > "$TMP/sl-invalid.json"
cp "$TMP/sl-invalid.json" "$TMP/sl-invalid.before"
if run_rewire_statusline "$TMP/sl-invalid.json" >/dev/null 2>&1; then
    assert_pass "rewire invalid JSON: rc 0"
else
    assert_fail "rewire invalid JSON: rc non-zero"
fi
if cmp -s "$TMP/sl-invalid.before" "$TMP/sl-invalid.json"; then
    assert_pass "rewire invalid JSON: unchanged"
else
    assert_fail "rewire invalid JSON: changed unexpectedly"
fi

cp "$TMP/sl-old.json" "$TMP/sl-old.once"
if run_rewire_statusline "$TMP/sl-old.json" >/dev/null 2>&1; then
    assert_pass "rewire idempotent second run: rc 0"
else
    assert_fail "rewire idempotent second run: rc non-zero"
fi
if cmp -s "$TMP/sl-old.once" "$TMP/sl-old.json"; then
    assert_pass "rewire idempotent second run: unchanged"
else
    assert_fail "rewire idempotent second run: changed unexpectedly"
fi

export HIMMEL_USER_SCOPE_INSTALL=1
echo "Test 6: update_codex → skips when codex absent/unprovisioned, re-syncs when provisioned"

run_update_codex() {
    (
        set -euo pipefail
        # shellcheck disable=SC1090
        HIMMEL_UPDATE_LIB=1 . "$SCRIPT"
        update_codex "$1"
    )
}

CODEX_STUB="$TMP/codex-stub"
printf '#!/bin/sh\nexit 0\n' > "$CODEX_STUB"
chmod +x "$CODEX_STUB"

rc=0
out=$(CODEX_BIN="$TMP/no-such-codex" run_update_codex apply 2>&1) || rc=$?
assert_eq "update_codex codex-absent: rc 0" "0" "$rc"
assert_contains "update_codex codex-absent: skip notice" "skip: CODEX_BIN set but not executable" "$out"

rc=0
out=$(CODEX_BIN="$CODEX_STUB" CODEX_HOME="$TMP/codex-empty" run_update_codex apply 2>&1) || rc=$?
assert_eq "update_codex cache-absent: rc 0" "0" "$rc"
assert_contains "update_codex cache-absent: skip notice" "no codex plugin cache" "$out"

CODEX_HOME_C="$TMP/codex-present"
CACHE_C="$CODEX_HOME_C/plugins/cache/ext-desc/hooks"
mkdir -p "$CACHE_C"
cat > "$CACHE_C/hooks.json" <<'JSON'
{ "description": "ext plugin", "hooks": { "Stop": [ { "hooks": [ { "type": "command", "command": "echo hi" } ] } ] } }
JSON
rc=0
out=$(CODEX_BIN="$CODEX_STUB" CODEX_HOME="$CODEX_HOME_C" run_update_codex apply 2>&1) || rc=$?
assert_eq "update_codex provisioned: rc 0" "0" "$rc"
if jq -e 'has("description")' "$CACHE_C/hooks.json" >/dev/null 2>&1; then
    assert_pass "update_codex provisioned: external hooks.json left untouched"
else
    assert_fail "update_codex provisioned: external hooks.json was rewritten"
fi
assert_eq "update_codex provisioned: hooks block preserved" "echo hi" "$(jq -r '.hooks.Stop[0].hooks[0].command' "$CACHE_C/hooks.json")"

cat > "$CACHE_C/hooks.json" <<'JSON'
{ "description": "ext plugin", "hooks": { "Stop": [ { "hooks": [ { "type": "command", "command": "echo hi" } ] } ] } }
JSON
rc=0
out=$(CODEX_BIN="$CODEX_STUB" CODEX_HOME="$CODEX_HOME_C" run_update_codex check 2>&1) || rc=$?
assert_eq "update_codex check: rc 0" "0" "$rc"
assert_contains "update_codex check: advisory notice" "codex provisioned" "$out"
if jq -e 'has("description")' "$CACHE_C/hooks.json" >/dev/null 2>&1; then
    assert_pass "update_codex check: read-only (description left in place)"
else
    assert_fail "update_codex check: MUTATED cache in read-only mode"
fi

mkdir -p "$CODEX_HOME_C/plugins/cache/himmel/telegram-himmel/0.0.1" \
         "$CODEX_HOME_C/plugins/cache/himmel/luna-correlate/0.0.2" \
         "$CODEX_HOME_C/plugins/cache/himmel/handover/0.0.3"
tg_want=$(jq -r .version "$(dirname "$SCRIPT")/../marketplace/plugins/telegram-himmel/.claude-plugin/plugin.json")
lc_want=$(jq -r .version "$(dirname "$SCRIPT")/../marketplace/plugins/luna-correlate/.claude-plugin/plugin.json")
out=$(CODEX_BIN="$CODEX_STUB" CODEX_HOME="$CODEX_HOME_C" run_update_codex check 2>&1) || true
assert_contains "codex outside the set: named with both versions" "outside the default set, not refreshed: telegram-himmel installed 0.0.1, checkout $tg_want" "$out"
assert_contains "codex outside the set: the second one too" "outside the default set, not refreshed: luna-correlate installed 0.0.2, checkout $lc_want" "$out"
case "$out" in
    *"not refreshed: handover"*) assert_fail "codex default set: listed as outside" ;;
    *) assert_pass "codex default set: not listed as outside" ;;
esac
out=$(CODEX_BIN="$TMP/no-such-codex" CODEX_HOME="$CODEX_HOME_C" run_update_codex check 2>&1) || true
assert_contains "codex program missing: outside plugins are still named" "not refreshed: telegram-himmel installed 0.0.1" "$out"

echo "Test 6b: update_codex apply waits while a Codex session works, or when that cannot be told"

CW="$TMP/codex-wait"
mkdir -p "$CW/root/scripts/codex" "$CW/root/scripts/t3" "$CW/t3/userdata"
printf '#!/usr/bin/env bash\necho ran >> %q\n' "$CW/installer.log" > "$CW/root/scripts/codex/install-himmel-codex.sh"
printf '%s\n' '{"providerInstances":{"claudeAgent_one":{"driver":"claudeAgent"},"mine":{"driver":"codex"}}}' > "$CW/t3/userdata/settings.json"

codex_wait_case() {
    local name="$1" answer="$2" answer_rc="$3" want="$4" text="$5" got="runs" out rc=0
    rm -f "$CW/installer.log"
    printf '#!/usr/bin/env bash\necho %q\nexit %s\n' "$answer" "$answer_rc" > "$CW/root/scripts/t3/thread-list.sh"
    out=$(
        set -euo pipefail
        # shellcheck disable=SC1090
        HIMMEL_UPDATE_LIB=1 . "$SCRIPT"
        ROOT="$CW/root"
        CODEX_BIN="$CODEX_STUB" CODEX_HOME="$CODEX_HOME_C" T3CODE_HOME="$CW/t3" update_codex apply 2>&1
    ) || rc=$?
    [ -f "$CW/installer.log" ] || got="waits"
    assert_eq "$name: rc 0" "0" "$rc"
    assert_eq "$name: the installer" "$want" "$got"
    [ -z "$text" ] || assert_contains "$name: says why" "$text" "$out"
}

echo "Test 6c: a project install leaves Codex's own settings alone, unless Himmel's plugins are there already"
mkdir -p "$CW/root/scripts/lib"
cp "$(dirname "$SCRIPT")/lib/user-scope-install.sh" "$CW/root/scripts/lib/"
cp "$(dirname "$SCRIPT")/codex/himmel-plugin-set.conf" "$CW/root/scripts/codex/"
CODEX_HOME_C="$TMP/codex-project"
mkdir -p "$CODEX_HOME_C/plugins/cache/ext-desc"
idle='{"working":0,"unnamed":0,"instances":{}}'
unset HIMMEL_USER_SCOPE_INSTALL
codex_wait_case "project install, a foreign plugin in Codex" "$idle" 0 waits "installed in projects only"
export HIMMEL_USER_SCOPE_INSTALL=1
codex_wait_case "user-wide install, a foreign plugin in Codex" "$idle" 0 runs ""
unset HIMMEL_USER_SCOPE_INSTALL
mkdir -p "$CODEX_HOME_C/plugins/cache/himmel/himmel-ops"
codex_wait_case "project install, only an empty folder of Himmel's in Codex" "$idle" 0 waits "installed in projects only"
printf '[plugins."himmel-ops@himmel"]\nenabled = true\n' > "$CODEX_HOME_C/config.toml"
codex_wait_case "project install, Himmel's plugins in Codex's settings but their files lost" "$idle" 0 runs ""
rm "$CODEX_HOME_C/config.toml"
mkdir -p "$CODEX_HOME_C/plugins/cache/himmel/himmel-ops/1.0.0"
codex_wait_case "project install, Himmel's plugins in Codex" "$idle" 0 runs ""
rm "$CW/root/scripts/lib/user-scope-install.sh" "$CW/root/scripts/codex/himmel-plugin-set.conf"
CODEX_HOME_C="$TMP/codex-present"

codex_wait_case "no working session" '{"working":0,"unnamed":0,"instances":{}}' 0 runs "outside T3 is not seen"
codex_wait_case "a working Claude session" '{"working":1,"unnamed":0,"instances":{"claudeAgent_one":1}}' 0 runs ""
codex_wait_case "a working built-in Codex session" '{"working":1,"unnamed":0,"instances":{"codex":1}}' 0 waits "a session works: codex"
codex_wait_case "a working Codex session by another name" '{"working":1,"unnamed":0,"instances":{"mine":1}}' 0 waits "a session works: mine"
codex_wait_case "a working session of an unknown profile" '{"working":1,"unnamed":0,"instances":{"gone":1}}' 0 waits "a session works: gone"
codex_wait_case "a working session with no profile" '{"working":1,"unnamed":1,"instances":{}}' 0 waits "names no profile"
codex_wait_case "an answer that cannot be read" 'no database' 4 waits "cannot be told"
codex_wait_case "an answer that is not the census" 'nonsense' 0 waits "cannot be told"
codex_wait_case "a working session nobody can name" '{"working":1,"unnamed":0,"instances":{}}' 0 waits "cannot be told"

echo "Test 7: dirty tree — .env HIMMEL_UPDATE_AUTOSTASH=1 flips refuse → autostash"
make_repo_behind 1
printf 'local-dirty-edit\n' > "$CHECKOUT_DIR/file.txt"

out=$(env -u HIMMEL_UPDATE_AUTOSTASH bash "$CHECKOUT_DIR/scripts/himmel-update.sh" 2>&1) || true
assert_contains "dirty + no opt-in: refuses to pull" "refusing to pull into a dirty tree" "$out"

printf 'HIMMEL_UPDATE_AUTOSTASH=1\n' > "$CHECKOUT_DIR/.env"
th7_home="$TMP/th7-home"; mkdir -p "$th7_home/.claude"
rc=0
out=$(env -u HIMMEL_UPDATE_AUTOSTASH HOME="$th7_home" \
      CLAUDE_USER_SETTINGS="$th7_home/.claude/settings.json" \
      CLAUDE_CONFIG_DIR="$TMP/th7-no-claude-config" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" 2>&1) || rc=$?
assert_contains "dirty + .env opt-in: autostashes (not refuses)" "autostashing local changes" "$out"
if [ -n "$(git -C "$CHECKOUT_DIR" stash list 2>/dev/null)" ]; then
    assert_pass "dirty + .env opt-in: pull ran with --autostash (stash entry created)"
else
    assert_fail "dirty + .env opt-in: no stash entry — pull did NOT get --autostash"
fi
if grepq "$out" -E "autostash (active|reapply conflicted)"; then
    assert_pass "dirty + .env opt-in: autostash-only pull detail"
else
    assert_fail "dirty + .env opt-in: autostash-only pull detail — got: $out"
fi
if [ "$rc" -ne 0 ]; then
    assert_pass "dirty + .env opt-in: chain aborts non-zero on the conflicted reapply"
else
    assert_fail "dirty + .env opt-in: expected non-zero exit, got 0"
fi

make_repo_behind 1
printf 'local-dirty-edit\n' > "$CHECKOUT_DIR/file.txt"
printf 'HIMMEL_UPDATE_AUTOSTASH=1\n' > "$CHECKOUT_DIR/.env"
out=$(HIMMEL_UPDATE_AUTOSTASH=0 bash "$CHECKOUT_DIR/scripts/himmel-update.sh" 2>&1) || true
assert_contains "live 0 overrides .env 1: refuses to pull" "refusing to pull into a dirty tree" "$out"
echo "Test 7b: a concurrent fetch's extra FETCH_HEAD line does not break the pull"
REAL_GIT_7B="$(command -v git)"
SHIM_7B="$TMP/shim7b"; mkdir -p "$SHIM_7B"
cat > "$SHIM_7B/git" <<EOF7B
#!/usr/bin/env bash
"$REAL_GIT_7B" "\$@"; rc=\$?
if [ "\${1:-}" = fetch ]; then
    gd="\$("$REAL_GIT_7B" rev-parse --absolute-git-dir)"
    printf '%s\t\tbranch side of other\n' "\$("$REAL_GIT_7B" rev-parse HEAD)" >> "\$gd/FETCH_HEAD"
fi
exit \$rc
EOF7B
chmod +x "$SHIM_7B/git"
for f in "$("$REAL_GIT_7B" --exec-path)"/*; do [ "${f##*/}" = git ] || ln -sf "$f" "$SHIM_7B/${f##*/}"; done
make_repo_behind 1
th7b_home="$TMP/th7b-home"; mkdir -p "$th7b_home/.claude"
rc=0
(cd "$CHECKOUT_DIR" && GIT_EXEC_PATH="$SHIM_7B" PATH="$SHIM_7B:$PATH" git pull --ff-only >/dev/null 2>"$TMP/ctl7b.err") || rc=$?
assert_eq "7b control: plain 'git pull --ff-only' fails under the injected race" "128" "$rc"
assert_contains "7b control: with the multiple-branches error" "multiple branches" "$(cat "$TMP/ctl7b.err")"
UP7B="$(git -C "$CHECKOUT_DIR" rev-parse "@{upstream}")"
rc=0
out=$(GIT_EXEC_PATH="$SHIM_7B" PATH="$SHIM_7B:$PATH" HOME="$th7b_home" \
      CLAUDE_USER_SETTINGS="$th7b_home/.claude/settings.json" CLAUDE_CONFIG_DIR="$TMP/th7b-no-claude-config" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --only pull 2>&1) || rc=$?
assert_eq "7b: --only pull under the injected race: rc 0" "0" "$rc"
assert_eq "7b: the checkout holds upstream's tip" "$UP7B" "$(git -C "$CHECKOUT_DIR" rev-parse HEAD)"

echo "Test 7f: a version that changes an approved Codex hook entry is held before the pull"
codex_entry_case() {
    local what="$1" approved="$2" changed="$3" accept="$4" channel="$5" want="$6" before after rc=0 work home
    make_repo_behind 1
    work="$(dirname "$CHECKOUT_DIR")/work"; home="$(dirname "$CHECKOUT_DIR")/home"
    mkdir -p "$work/.codex" "$home/.claude" "$home/.codex"
    if [ "$changed" = yes ]; then printf '{"hooks":{}}\n' > "$work/.codex/hooks.json"; else printf 'before 60 Bash: a.sh\n' > "$work/.codex/hook-chains.conf"; fi
    git -C "$work" add .codex && git -C "$work" commit --quiet -m "codex" && git -C "$work" tag v0.1.0 && git -C "$work" push --quiet --tags origin HEAD 2>/dev/null
    case "$approved" in
        yes) printf '[hooks.state."%s/.codex/hooks.json:pre_tool_use:0:0"]\ntrusted_hash = "sha256:1"\n' "$CHECKOUT_DIR" ;;
        windows) printf '%s\n' '[hooks.state."C:\\Users\\u\\himmel\\.codex\\hooks.json:pre_tool_use:0:0"]' 'trusted_hash = "sha256:1"' ;;
        *) printf 'model = "m"\n' ;;
    esac > "$home/.codex/config.toml"
    before="$(git -C "$CHECKOUT_DIR" rev-parse HEAD)"
    out=$(env -u CODEX_HOME HOME="$home" CLAUDE_USER_SETTINGS="$home/.claude/settings.json" CLAUDE_CONFIG_DIR="$home/none" \
          HIMMEL_UPDATE_CHANNEL="$channel" HIMMEL_UPDATE_CODEX_APPROVE="$accept" \
          bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --only pull 2>&1) || rc=$?
    after="$(git -C "$CHECKOUT_DIR" rev-parse HEAD)"
    if [ "$want" = held ]; then
        assert_eq "7f $what: rc 1" 1 "$rc"
        assert_eq "7f $what: nothing is pulled" "$before" "$after"
        assert_contains "7f $what: says what to do" "nothing was pulled.*HIMMEL_UPDATE_CODEX_APPROVE=1.*/hooks" "$out"
    else
        assert_eq "7f $what: rc 0" 0 "$rc"
        assert_eq "7f $what: pulled" "$(git -C "$work" rev-parse HEAD)" "$after"
    fi
}
codex_entry_case "approved entry changes" yes yes "" "" held
codex_entry_case "approved entry changes, Windows path" windows yes "" "" held
codex_entry_case "approved entry changes, release channel" yes yes "" stable held
codex_entry_case "approved entry changes, the person will approve" yes yes 1 "" pulled
codex_entry_case "only the list of checks changes" yes no "" "" pulled
codex_entry_case "nothing approved in Codex" no yes "" "" pulled
make_repo_behind 0
home="$(dirname "$CHECKOUT_DIR")/home"; mkdir -p "$home/.claude" "$home/.codex" "$CHECKOUT_DIR/.codex"
printf '[hooks.state."%s/.codex/hooks.json:pre_tool_use:0:0"]\n' "$CHECKOUT_DIR" > "$home/.codex/config.toml"
printf '{"hooks":{}}\n' > "$CHECKOUT_DIR/.codex/hooks.json"
git -C "$CHECKOUT_DIR" add .codex && git -C "$CHECKOUT_DIR" commit --quiet -m "own entry"
rc=0
out=$(env -u CODEX_HOME HOME="$home" CLAUDE_USER_SETTINGS="$home/.claude/settings.json" CLAUDE_CONFIG_DIR="$home/none" \
      HIMMEL_UPDATE_CHANNEL="" bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --only pull 2>&1) || rc=$?
assert_eq "7f an own commit changes the entry, nothing new to pull: rc 0" 0 "$rc"
assert_eq "7f an own commit changes the entry: not held" 0 "$(grep -c 'nothing was pulled' <<< "$out")"

echo "Test 7d: one update is enough: the updater of the new version does the steps after the pull"
new_updater() {
    make_repo_behind 0
    local work="$CHECKOUT_DIR-work" branch
    branch="$(git -C "$CHECKOUT_DIR" rev-parse --abbrev-ref HEAD)"
    git -C "$CHECKOUT_DIR" add scripts
    git -C "$CHECKOUT_DIR" commit --quiet -m "the version that is installed"
    git -C "$CHECKOUT_DIR" push --quiet origin "HEAD:$branch" 2>/dev/null
    OLD_SHA="$(git -C "$CHECKOUT_DIR" rev-parse HEAD)"
    git clone --quiet "$(git -C "$CHECKOUT_DIR" remote get-url origin)" "$work" 2>/dev/null
    python3 - "$work/scripts/himmel-update.sh" "$1" <<'PY'
import sys
path, kind = sys.argv[1:]
text = open(path).read()
if kind == "broken":
    text = "if then\n"
else:
    step = 'brand_new_step() { echo "the new step ran, left out [$UPD_SKIP], verbose $UPD_VERBOSE, from ${PULL_HEAD_BEFORE:-}, terminal $UPD_TTY_OUT"; %s; }\n' % ("exit 7" if kind == "failing" else ":")
    text = text.replace("UPD_TAIL=(\n", step + 'UPD_TAIL=(\n    "hard|-|brand_new_step|the step only the new version has"\n', 1)
open(path, "w").write(text)
PY
    git -C "$work" -c user.email=t@example.invalid -c user.name=T commit --quiet -am "the new version"
    git -C "$work" push --quiet origin "HEAD:$branch" 2>/dev/null
}
new_updater good
rc=0; out=$(bash "$CHECKOUT_DIR/scripts/himmel-update.sh" -v --skip telegram,tools 2>&1) || rc=$?
assert_eq "the one update ends with 0" "0" "$rc"
assert_contains "it does the step only the new version has, with the same options and the version before" "the new step ran, left out \[telegram tools\], verbose 1, from $OLD_SHA" "$out"
assert_eq "it does that step once" "1" "$(grep -c 'the new step ran' <<< "$out")"
assert_contains "the status row still names both versions" "pull  *updated  *$OLD_SHA -> " "$out"
assert_contains "the chain counts on after the pull" "==> \[2/5\]" "$out"
assert_eq "the checkout is pulled once" "1" "$(grep -c '==> \[1/5\]' <<< "$out")"
out=$(bash "$CHECKOUT_DIR/scripts/himmel-update.sh" 2>&1) || true
assert_eq "an update that moves nothing hands over nothing" "0" "$(grep -c '==> the updater of the new version' <<< "$out")"
new_updater good
out=$(bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --check 2>&1) || true
assert_eq "--check hands over nothing" "0" "$(grep -cE '==> the updater of the new version|the new step ran' <<< "$out")"
assert_eq "--check moves nothing" "$OLD_SHA" "$(git -C "$CHECKOUT_DIR" rev-parse HEAD)"
printf 'mine\n' > "$CHECKOUT_DIR/file.txt"
rc=0; out=$(HIMMEL_UPDATE_AUTOSTASH=1 bash "$CHECKOUT_DIR/scripts/himmel-update.sh" 2>&1) || rc=$?
assert_eq "changes of the user's own that autostash brought back do not stop the new updater" "0" "$rc"
assert_contains "and the new step runs" "the new step ran" "$out"
assert_eq "and the changes are still there" "mine" "$(cat "$CHECKOUT_DIR/file.txt")"
new_updater good
out=$(TERM=dumb HIMMEL_UPDATE_INTERACTIVE=0 python3 -I -c 'import pty, sys; pty.spawn(sys.argv[1:])' \
    bash "$CHECKOUT_DIR/scripts/himmel-update.sh" -vvv </dev/null 2>&1) || true
assert_contains "at a terminal the new updater knows it, so a step that asks there still asks" "the new step ran, .* terminal 1" "$out"
for kind in broken failing; do
    new_updater "$kind"
    rc=0; out=$(bash "$CHECKOUT_DIR/scripts/himmel-update.sh" 2>&1) || rc=$?
    if [ "$rc" -ne 0 ]; then assert_pass "a $kind new updater fails the run"; else assert_fail "a $kind new updater ended with 0: $out"; fi
    assert_contains "a $kind new updater: the run says it is not complete and names the command" "NOT complete: .* then run: bash $CHECKOUT_DIR/scripts/himmel-update.sh" "$out"
done

echo "Test 7c: diverged branch still fails with the unchanged detail"
make_repo_behind 1
git -C "$CHECKOUT_DIR" commit --quiet --allow-empty -m "local-only"
rc=0
out=$(HOME="$th7b_home" \
      CLAUDE_USER_SETTINGS="$th7b_home/.claude/settings.json" CLAUDE_CONFIG_DIR="$TMP/th7b-no-claude-config" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --only pull 2>&1) || rc=$?
assert_eq "7c: diverged: rc non-zero" "1" "$([ "$rc" -ne 0 ] && echo 1 || echo 0)"
assert_contains "7c: diverged: git's own refusal" "Not possible to fast-forward" "$out"
assert_contains "7c: diverged: the unchanged detail" "pull was not a fast-forward" "$out"

echo "Test 8: unset channel → --check output unchanged (no 'channel:' line)"
make_repo_channel
channel_tag_here "v0.1.0"
out=$(bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --check 2>&1) || true
if grepq "$out" "^channel:"; then
    assert_fail "unset channel: --check must not print a 'channel:' line"
else
    assert_pass "unset channel: --check has no 'channel:' line"
fi
assert_contains "unset channel: plain branch/upstream report still runs" "upstream:" "$out"

echo "Test 9: channel=stable, only -pre.N tags exist → no stable release yet"
make_repo_channel
channel_tag_here "v0.1.0-pre.1"
rc=0
out=$(HIMMEL_UPDATE_CHANNEL=stable bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --check 2>&1) || rc=$?
assert_eq "stable, no stable tag: --check rc 0" "0" "$rc"
assert_contains "stable, no stable tag: exact message" "no stable release yet — nothing to follow" "$out"

echo "Test 10: channel=stable, HEAD behind v0.1.0 → --check reports behind, apply detaches"
make_repo_channel
INIT_SHA=$(git -C "$CHECKOUT_DIR" rev-parse HEAD)
channel_commit "work before release"
channel_tag_here "v0.1.0"
channel_commit "post-release change"
git -C "$CHECKOUT_DIR" reset --quiet --hard "$INIT_SHA"
out=$(HIMMEL_UPDATE_CHANNEL=stable bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --check 2>&1) || true
assert_contains "stable behind: exact wording" "behind stable v0.1.0 (at" "$out"
rc=0
out=$(HIMMEL_UPDATE_CHANNEL=stable bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --only pull 2>&1) || rc=$?
assert_eq "stable behind: apply rc 0" "0" "$rc"
assert_eq "stable behind: HEAD lands on the tag" "v0.1.0" "$(git -C "$CHECKOUT_DIR" describe --tags)"
assert_eq "stable behind: HEAD is detached" "HEAD" "$(git -C "$CHECKOUT_DIR" rev-parse --abbrev-ref HEAD)"

echo "Test 11: channel=pre → detaches at the highest -pre.N tag"
make_repo_channel
channel_tag_here "v0.1.0"
channel_commit "pre release work"
channel_tag_here "v0.2.0-pre.1"
BEHIND_SHA=$(git -C "$CHECKOUT_DIR" rev-parse --short HEAD^)
git -C "$CHECKOUT_DIR" reset --quiet --hard "$BEHIND_SHA"
rc=0
out=$(HIMMEL_UPDATE_CHANNEL=pre bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --only pull 2>&1) || rc=$?
assert_eq "pre channel: apply rc 0" "0" "$rc"
assert_eq "pre channel: HEAD lands on the -pre.N tag" "v0.2.0-pre.1" "$(git -C "$CHECKOUT_DIR" describe --tags)"

echo "Test 12: pre.10 outranks pre.9 (numeric, not lexical, ordering)"
make_repo_channel
channel_tag_here "v0.1.0-pre.9"
channel_tag_here "v0.1.0-pre.10"
resolved=$(run_channel_lib '_channel_resolve_tag pre')
assert_eq "pre.10 vs pre.9: highest resolves to pre.10" "v0.1.0-pre.10" "$resolved"
max_ba=$(run_channel_lib '_channel_tag_max v0.1.0-pre.9 v0.1.0-pre.10')
max_ab=$(run_channel_lib '_channel_tag_max v0.1.0-pre.10 v0.1.0-pre.9')
assert_eq "_channel_tag_max(pre.9, pre.10) picks pre.10" "v0.1.0-pre.10" "$max_ba"
assert_eq "_channel_tag_max(pre.10, pre.9) picks pre.10" "v0.1.0-pre.10" "$max_ab"

# shellcheck disable=SC2050 # deliberately constant: proving lexical compare is wrong
if [[ "v0.1.0-pre.9" > "v0.1.0-pre.10" ]]; then
    assert_pass "RED control: lexical string compare picks the WRONG winner (pre.9 > pre.10)"
else
    assert_fail "RED control: expected lexical compare to be wrong here — fixture no longer demonstrates the bug class"
fi

echo "Test 13: HEAD ahead of the resolved tag → 'not behind — leaving as-is', no mutation"
make_repo_channel
channel_tag_here "v0.1.0"
channel_commit "local work past the release"
AHEAD_SHA=$(git -C "$CHECKOUT_DIR" rev-parse HEAD)
out=$(HIMMEL_UPDATE_CHANNEL=stable bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --check 2>&1) || true
assert_contains "never-downgrade: check reports leaving as-is" "not behind — leaving as-is" "$out"
rc=0
out=$(HIMMEL_UPDATE_CHANNEL=stable bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --only pull 2>&1) || rc=$?
assert_eq "never-downgrade: apply rc 0" "0" "$rc"
assert_eq "never-downgrade: HEAD unchanged (no downgrade to v0.1.0)" "$AHEAD_SHA" "$(git -C "$CHECKOUT_DIR" rev-parse HEAD)"

echo "Test 14: channel apply refuses a dirty checkout, even with HIMMEL_UPDATE_AUTOSTASH=1"
make_repo_channel
INIT_SHA=$(git -C "$CHECKOUT_DIR" rev-parse HEAD)
channel_commit "work before release"
channel_tag_here "v0.1.0"
channel_commit "post-release change"
git -C "$CHECKOUT_DIR" reset --quiet --hard "$INIT_SHA"
BEHIND_SHA="$INIT_SHA"
printf 'local-dirty-edit\n' > "$CHECKOUT_DIR/file.txt"
rc=0
out=$(HIMMEL_UPDATE_CHANNEL=stable bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --only pull 2>&1) || rc=$?
assert_contains "channel dirty: refuses" "uncommitted changes" "$out"
assert_eq "channel dirty: HEAD unchanged" "$BEHIND_SHA" "$(git -C "$CHECKOUT_DIR" rev-parse HEAD)"
rc=0
out=$(HIMMEL_UPDATE_AUTOSTASH=1 HIMMEL_UPDATE_CHANNEL=stable bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --only pull 2>&1) || rc=$?
assert_contains "channel dirty + AUTOSTASH=1: still refuses (autostash doesn't apply to switch --detach)" "uncommitted changes" "$out"
assert_eq "channel dirty + AUTOSTASH=1: HEAD still unchanged" "$BEHIND_SHA" "$(git -C "$CHECKOUT_DIR" rev-parse HEAD)"
git -C "$CHECKOUT_DIR" restore file.txt 2>/dev/null || true

echo "Test 14b: the update puts back a lock file that only npm changed, and keeps every change of the user's own"
lock_now() { git -C "$CHECKOUT_DIR" status --porcelain --untracked-files=no; }
for channel in stable ""; do
    make_repo_channel
    mkdir -p "$CHECKOUT_DIR/scripts/jira"
    LOCK="$CHECKOUT_DIR/scripts/jira/package-lock.json"
    lock_write() { jq --indent 2 -n "{packages:{\"node_modules/a\":$1,\"node_modules/b\":{version:\"1.0.0\"}}}" > "$LOCK"; }
    lock_write '{version:"1.0.0",libc:["glibc"],peer:true}'
    git -C "$CHECKOUT_DIR" add -f scripts/jira/package-lock.json && git -C "$CHECKOUT_DIR" commit --quiet -m "a lock file"
    LOCK_SHA=$(git -C "$CHECKOUT_DIR" rev-parse HEAD)
    channel_commit "the release"
    channel_tag_here "v0.1.0"
    NEW_SHA=$(git -C "$CHECKOUT_DIR" rev-parse HEAD)
    git -C "$CHECKOUT_DIR" push --quiet origin HEAD:refs/heads/lock-main
    git -C "$CHECKOUT_DIR" fetch --quiet origin lock-main:refs/remotes/origin/lock-main
    git -C "$CHECKOUT_DIR" switch --quiet -c lock-main "$LOCK_SHA"
    git -C "$CHECKOUT_DIR" branch --quiet --set-upstream-to=origin/lock-main
    label="channel '${channel:-none}'"
    lock_update() { HIMMEL_UPDATE_CHANNEL="$channel" bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --only pull 2>&1; }

    lock_kept() {
        local before; before=$(git -C "$CHECKOUT_DIR" diff)
        rc=0; out=$(lock_update) || rc=$?
        assert_eq "$label, $1: refused" "1" "$rc"
        assert_eq "$label, $1: the change is kept" "$before" "$(git -C "$CHECKOUT_DIR" diff)"
    }
    lock_write '{version:"1.0.0",libc:["musl"],peer:true}'
    lock_kept "another value of libc"
    lock_write '{version:"1.0.0",libc:["glibc"],peer:true,optional:true}'
    lock_kept "an added line"
    printf '{"packages":{"node_modules/a":{"version":"1.0.0"},"node_modules/b":{"version":"1.0.0"}}}\n' > "$LOCK"
    lock_kept "another layout of the file"
    lock_write '{version:"1.0.0"}' && chmod +x "$LOCK"
    lock_kept "another file mode"
    chmod -x "$LOCK"

    lock_write '{version:"2.0.0"}'
    rc=0; out=$(lock_update) || rc=$?
    assert_eq "$label, own version in the lock file: refused" "1" "$rc"
    assert_contains "$label, own version: names the one command" "restore --staged --worktree -- scripts/jira/package-lock.json" "$out"
    assert_contains "$label, own version: the change is kept" '2.0.0' "$(cat "$LOCK")"

    lock_write '{version:"1.0.0"}'
    git -C "$CHECKOUT_DIR" add -f scripts/jira/package-lock.json
    rc=0; out=$(lock_update) || rc=$?
    assert_eq "$label, lock file already staged: refused" "1" "$rc"
    git -C "$CHECKOUT_DIR" restore --staged scripts/jira/package-lock.json
    printf 'mine\n' >> "$CHECKOUT_DIR/file.txt"
    rc=0; out=$(lock_update) || rc=$?
    assert_eq "$label, a second changed file: refused" "1" "$rc"
    assert_eq "$label, a second changed file: both changes are kept" "$(printf ' M file.txt\n M scripts/jira/package-lock.json')" "$(lock_now)"
    git -C "$CHECKOUT_DIR" restore file.txt

    rc=0; out=$(lock_update) || rc=$?
    assert_eq "$label, only npm's change: the update goes through" "0" "$rc"
    assert_contains "$label, only npm's change: says what it did" "it held nothing of yours" "$out"
    assert_eq "$label, only npm's change: at the new version" "$NEW_SHA" "$(git -C "$CHECKOUT_DIR" rev-parse HEAD)"
    assert_eq "$label, only npm's change: nothing is changed any more" "" "$(lock_now)"
done

echo "Test 15: HIMMEL_UPDATE_CHANNEL env overrides the profile's channel"
make_repo_channel
channel_tag_here "v0.1.0"
PROFILE_DIR="$TMP/th15-profile"
mkdir -p "$PROFILE_DIR"
printf '{"channel":"pre"}\n' > "$PROFILE_DIR/install-profile.json"
out=$(HIMMELCTL_CACHE_DIR="$PROFILE_DIR" bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --check 2>&1) || true
assert_contains "profile alone: channel=pre picked up" "channel:  pre" "$out"
out=$(HIMMELCTL_CACHE_DIR="$PROFILE_DIR" HIMMEL_UPDATE_CHANNEL=stable bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --check 2>&1) || true
assert_contains "env overrides profile: channel=stable wins" "channel:  stable" "$out"

echo "Test 16: channel --check never moves HEAD, even when behind"
make_repo_channel
BEHIND_SHA=$(git -C "$CHECKOUT_DIR" rev-parse HEAD)
channel_commit "work before release"
channel_tag_here "v0.1.0"
channel_commit "post-release change"
git -C "$CHECKOUT_DIR" reset --quiet --hard "$BEHIND_SHA"
out=$(HIMMEL_UPDATE_CHANNEL=stable bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --check 2>&1) || true
assert_contains "channel --check behind: fixture actually reports behind" "behind stable v0.1.0 (at" "$out"
HIMMEL_UPDATE_CHANNEL=stable bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --check >/dev/null 2>&1 || true
HIMMEL_UPDATE_CHANNEL=stable bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --check >/dev/null 2>&1 || true
assert_eq "channel --check: HEAD unchanged after two runs" "$BEHIND_SHA" "$(git -C "$CHECKOUT_DIR" rev-parse HEAD)"
assert_eq "channel --check: still attached (not detached)" "$CHECKOUT_ORIG_BRANCH" "$(git -C "$CHECKOUT_DIR" rev-parse --abbrev-ref HEAD)"

echo "Test 17: profile channel — malformed JSON and non-string values fail loud, null/absent stay silently unset"
make_repo_channel
channel_tag_here "v0.1.0"
PROFILE_DIR="$TMP/th17-profile"
mkdir -p "$PROFILE_DIR"
printf '{"channel":false}\n' > "$PROFILE_DIR/install-profile.json"
rc=0
out=$(HIMMELCTL_CACHE_DIR="$PROFILE_DIR" bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --check 2>&1) || rc=$?
assert_eq "profile channel:false: rc 2" "2" "$rc"
assert_contains "profile channel:false: invalid channel message" "invalid channel" "$out"
printf '{ not valid json' > "$PROFILE_DIR/install-profile.json"
rc=0
out=$(HIMMELCTL_CACHE_DIR="$PROFILE_DIR" bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --check 2>&1) || rc=$?
assert_eq "profile malformed JSON: rc 2" "2" "$rc"
assert_contains "profile malformed JSON: not valid JSON message" "not valid JSON" "$out"
printf '{"channel":null}\n' > "$PROFILE_DIR/install-profile.json"
rc=0
out=$(HIMMELCTL_CACHE_DIR="$PROFILE_DIR" bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --check 2>&1) || rc=$?
assert_eq "profile channel:null: rc 0 (treated as unset)" "0" "$rc"

echo "Test 18: profile channel — jq unavailable and a non-object JSON root both fail loud"
make_repo_channel
channel_tag_here "v0.1.0"
PROFILE_DIR="$TMP/th18-profile"
mkdir -p "$PROFILE_DIR"
printf '{"channel":"stable"}\n' > "$PROFILE_DIR/install-profile.json"
NO_JQ_BIN="$TMP/th18-no-jq-bin"
mkdir -p "$NO_JQ_BIN"
saved_ifs="$IFS"
IFS=':'
for d in $PATH; do
    IFS="$saved_ifs"
    [ -d "$d" ] || continue
    for f in "$d"/*; do
        [ -e "$f" ] || continue
        bn=$(basename "$f")
        [ "$bn" = "jq" ] && continue
        [ -e "$NO_JQ_BIN/$bn" ] && continue
        ln -s "$f" "$NO_JQ_BIN/$bn" 2>/dev/null || true
    done
    IFS=':'
done
IFS="$saved_ifs"
rc=0
out=$(PATH="$NO_JQ_BIN" HIMMELCTL_CACHE_DIR="$PROFILE_DIR" bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --check 2>&1) || rc=$?
assert_eq "profile exists, jq missing: rc 2" "2" "$rc"
assert_contains "profile exists, jq missing: message names jq" "jq is not installed" "$out"
printf '[]' > "$PROFILE_DIR/install-profile.json"
rc=0
out=$(HIMMELCTL_CACHE_DIR="$PROFILE_DIR" bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --check 2>&1) || rc=$?
assert_eq "profile is a JSON array, not object: rc 2" "2" "$rc"
assert_contains "profile is a JSON array: not a valid JSON object message" "not a valid JSON object" "$out"

echo "Test 19: malformed profile channel does not abort --plugins-check or an unrelated --only item"
make_repo_channel
PROFILE_DIR="$TMP/th19-profile"
mkdir -p "$PROFILE_DIR"
printf '{"channel":false}\n' > "$PROFILE_DIR/install-profile.json"
rc=0
out=$(HIMMELCTL_CACHE_DIR="$PROFILE_DIR" bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --plugins-check 2>&1) || rc=$?
assert_eq "malformed channel: --plugins-check still exits 0" "0" "$rc"
rc=0
out=$(HIMMELCTL_CACHE_DIR="$PROFILE_DIR" bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --only pull 2>&1) || rc=$?
assert_eq "malformed channel: --only pull (the item that DOES need it) still fails" "1" "$rc"
assert_contains "malformed channel: --only pull failure names the channel problem" "invalid channel" "$out"

echo "Test 20: a stray local-only tag (never pushed to origin) is not a channel candidate"
make_repo_channel
INIT_SHA=$(git -C "$CHECKOUT_DIR" rev-parse HEAD)
channel_commit "work before release"
channel_tag_here "v0.1.0"
git -C "$CHECKOUT_DIR" tag "v9.9.9"
git -C "$CHECKOUT_DIR" reset --quiet --hard "$INIT_SHA"
out=$(HIMMEL_UPDATE_CHANNEL=stable bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --check 2>&1)
assert_contains "stray local tag: resolves to the origin tag, not the local-only one" "behind stable v0.1.0" "$out"
case "$out" in
    *v9.9.9*) fail=$((fail + 1)); echo "  FAIL: stray local tag: v9.9.9 must not appear in --check output" ;;
    *) pass=$((pass + 1)); echo "  PASS: stray local tag: v9.9.9 must not appear in --check output" ;;
esac
rc=0
out=$(HIMMEL_UPDATE_CHANNEL=stable bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --only pull 2>&1) || rc=$?
assert_eq "stray local tag: apply rc 0" "0" "$rc"
landed=$(git -C "$CHECKOUT_DIR" rev-parse HEAD)
expected=$(git -C "$CHECKOUT_DIR" rev-parse "refs/tags/v0.1.0^{commit}")
assert_eq "stray local tag: HEAD lands on the origin tag's commit, not v9.9.9" "$expected" "$landed"

echo "Test 21: an ANNOTATED release tag resolves to its commit, not its tag-object id"
make_repo_channel
INIT_SHA=$(git -C "$CHECKOUT_DIR" rev-parse HEAD)
channel_commit "work before annotated release"
channel_annotated_tag_here "v0.1.0"
git -C "$CHECKOUT_DIR" reset --quiet --hard "$INIT_SHA"
out=$(HIMMEL_UPDATE_CHANNEL=stable bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --check 2>&1)
assert_contains "annotated tag: --check reports behind" "behind stable v0.1.0" "$out"
rc=0
out=$(HIMMEL_UPDATE_CHANNEL=stable bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --only pull 2>&1) || rc=$?
assert_eq "annotated tag: apply rc 0" "0" "$rc"
landed=$(git -C "$CHECKOUT_DIR" rev-parse HEAD)
expected=$(git -C "$CHECKOUT_DIR" rev-parse "refs/tags/v0.1.0^{commit}")
assert_eq "annotated tag: HEAD lands on the peeled commit" "$expected" "$landed"
out=$(HIMMEL_UPDATE_CHANNEL=stable bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --check 2>&1)
assert_contains "annotated tag: second check reports up to date, not 'ahead'" "up to date — at stable v0.1.0" "$out"

echo "Test 22: origin ls-remote failure (network blip after fetch succeeds) fails loud, not 'no release yet'"
make_repo_channel
INIT_SHA=$(git -C "$CHECKOUT_DIR" rev-parse HEAD)
channel_commit "work before release"
channel_tag_here "v0.1.0"
git -C "$CHECKOUT_DIR" reset --quiet --hard "$INIT_SHA"
REAL_GIT=$(command -v git)
LSREMOTE_FAIL_BIN="$TMP/th22-git-shim"
mkdir -p "$LSREMOTE_FAIL_BIN"
cat > "$LSREMOTE_FAIL_BIN/git" <<SHIM
#!/usr/bin/env bash
if [ "\$1" = "ls-remote" ]; then
    exit 1
fi
exec "$REAL_GIT" "\$@"
SHIM
chmod +x "$LSREMOTE_FAIL_BIN/git"
rc=0
out=$(PATH="$LSREMOTE_FAIL_BIN:$PATH" HIMMEL_UPDATE_CHANNEL=stable bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --check 2>&1) || rc=$?
assert_eq "ls-remote failure: --check fails loud (rc 1)" "1" "$rc"
assert_contains "ls-remote failure: names the query failure" "could not query origin" "$out"
case "$out" in
    *"no stable release yet"*) fail=$((fail + 1)); echo "  FAIL: ls-remote failure: must not be misreported as 'no stable release yet'" ;;
    *) pass=$((pass + 1)); echo "  PASS: ls-remote failure: must not be misreported as 'no stable release yet'" ;;
esac

echo "Test 23: git status failure inside is_dirty_tracked fails safe — refuses to pull, not silently proceeds"
make_repo_behind 0
REAL_GIT=$(command -v git)
TH23_STUB="$TMP/th23-git-stub"
mkdir -p "$TH23_STUB"
cat > "$TH23_STUB/git" <<SHIM
#!/usr/bin/env bash
if [ "\$1" = "-C" ] && [ "\$3" = "status" ] && [ "\$4" = "--porcelain" ] && [ "\$5" = "--untracked-files=no" ]; then
    exit 128
fi
exec "$REAL_GIT" "\$@"
SHIM
chmod +x "$TH23_STUB/git"
hash -r
resolved_git=$(PATH="$TH23_STUB:$PATH" command -v git)
assert_eq "git-status-fails: stub is the git resolved on PATH" "$TH23_STUB/git" "$resolved_git"
head_before=$(git -C "$CHECKOUT_DIR" rev-parse HEAD)
th23_home="$TMP/th23-home"; mkdir -p "$th23_home/.claude"
rc=0
out=$(PATH="$TH23_STUB:$PATH" HOME="$th23_home" \
      CLAUDE_USER_SETTINGS="$th23_home/.claude/settings.json" \
      CLAUDE_CONFIG_DIR="$TMP/th23-no-claude-config" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" 2>&1) || rc=$?
assert_eq "git-status-fails: refuses (rc 1), not a silent pass-through" "1" "$rc"
assert_contains "git-status-fails: warns on stderr naming the dir" "is_dirty_tracked: git status failed in $CHECKOUT_DIR" "$out"
assert_contains "git-status-fails: refuses to pull into a dirty tree" "refusing to pull into a dirty tree" "$out"
head_after=$(git -C "$CHECKOUT_DIR" rev-parse HEAD)
assert_eq "git-status-fails: HEAD unchanged — never pulled" "$head_before" "$head_after"
NG_STUB="$TMP/ng-stubbin"; mkdir -p "$NG_STUB"
cat > "$NG_STUB/curl" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${STUB_CURL_LOG:-/dev/null}"
case "${STUB_CURL_MODE:-ok}" in
    ok)       printf '{\n  "tag_name": "%s"\n}\n200' "${STUB_CURL_TAG:-v9.9.9}" ;;
    notfound) printf '{"message":"Not Found"}\n404' ;;
    ratelim)  printf '{"message":"API rate limit exceeded"}\n403' ;;
    netfail)  exit 6 ;;
esac
STUB
chmod +x "$NG_STUB/curl"

_ng_counter=0
make_nongit_install() {
    _ng_counter=$((_ng_counter + 1))
    NG="${2:-$TMP/ng_$_ng_counter}"
    mkdir -p "$NG/scripts"
    cp "$SCRIPT" "$NG/scripts/himmel-update.sh"
    cp -R "$(dirname "$SCRIPT")/guardrails" "$NG/scripts/guardrails"
    cp -R "$(dirname "$SCRIPT")/lib" "$NG/scripts/lib"
    [ -z "$1" ] || printf '%s\n' "$1" > "$NG/VERSION"
    NGS="$NG/scripts/himmel-update.sh"
}
run_ng() {
    local envs=()
    while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do envs+=("$1"); shift; done
    shift
    rc=0
    out=$(env PATH="$NG_STUB:$PATH" ${envs[@]+"${envs[@]}"} bash "$NGS" "$@" 2>&1) || rc=$?
}

echo "Test 24: non-git --check, newer release published → says so, names the packaged route, exits 0"
make_nongit_install "0.3.0"
NGLOG="$TMP/ng24.log"; : > "$NGLOG"
run_ng STUB_CURL_LOG="$NGLOG" STUB_CURL_TAG=v0.4.0 -- --check
assert_eq "non-git --check newer: rc 0" "0" "$rc"
assert_contains "non-git --check newer: names the installed version" "0\.3\.0" "$out"
assert_contains "non-git --check newer: names the latest release" "v0\.4\.0" "$out"
assert_contains "non-git --check newer: says it is not a git checkout" "not a git checkout" "$out"
assert_contains "non-git --check newer: names the Arch route" "packaging/aur/PKGBUILD and run makepkg -si" "$out"
assert_contains "non-git --check newer: names the tarball route" "tarball" "$out"
assert_contains "non-git --check newer: asked only the fixed releases URL" "https://api.github.com/repos/yotamleo-org/Himmel/releases/latest" "$(cat "$NGLOG")"
if grepq "$out" "up to date"; then assert_fail "non-git --check newer: must not say 'up to date'"; else assert_pass "non-git --check newer: does not say 'up to date'"; fi

echo "Test 25: non-git --check, already on the latest release → up to date"
make_nongit_install "0.4.0"
run_ng STUB_CURL_TAG=v0.4.0 -- --dry-run
assert_eq "non-git --dry-run current: rc 0" "0" "$rc"
assert_contains "non-git --dry-run current: reports up to date" "up to date" "$out"

echo "Test 26: non-git --check, the release check FAILED → distinguishable from 'up to date', still exit 0"
for mode in netfail ratelim; do
    make_nongit_install "0.3.0"
    run_ng STUB_CURL_MODE=$mode -- --check
    assert_eq "non-git --check $mode: rc 0 (non-blocking)" "0" "$rc"
    assert_contains "non-git --check $mode: says the check could not run" "could not check" "$out"
    if grepq "$out" "up to date"; then assert_fail "non-git --check $mode: a failed check must NOT read as 'up to date'"; else assert_pass "non-git --check $mode: a failed check does not read as 'up to date'"; fi
done
make_nongit_install "0.3.0"; run_ng STUB_CURL_MODE=netfail -- --check
assert_contains "non-git --check netfail: names the reason" "network" "$out"
make_nongit_install "0.3.0"; run_ng STUB_CURL_MODE=ratelim -- --check
assert_contains "non-git --check ratelim: names the reason" "http-403" "$out"
make_nongit_install "0.3.0"; run_ng STUB_CURL_MODE=notfound -- --check
assert_contains "non-git --check 404: says no release is published (definite answer)" "no release" "$out"
make_nongit_install ""; run_ng STUB_CURL_TAG=v0.4.0 -- --check
assert_eq "non-git --check, no VERSION file: rc 0" "0" "$rc"
assert_contains "non-git --check, no VERSION file: says so" "VERSION" "$out"

echo "Test 27: non-git real update / --only pull → refuse (rc 1), name both routes, touch no network"
for args in "" "--only pull"; do
    make_nongit_install "0.3.0"
    NGLOG="$TMP/ng27.log"; : > "$NGLOG"
    # shellcheck disable=SC2086  # $args is a fixed literal, intentionally split
    run_ng STUB_CURL_LOG="$NGLOG" STUB_CURL_TAG=v0.4.0 -- $args
    assert_eq "non-git update '$args': refuses (rc 1)" "1" "$rc"
    assert_contains "non-git update '$args': says it is not a git checkout" "not a git checkout" "$out"
    assert_contains "non-git update '$args': names the Arch route" "packaging/aur/PKGBUILD and run makepkg -si" "$out"
    assert_contains "non-git update '$args': names the tarball route" "tarball" "$out"
    assert_eq "non-git update '$args': refusal made no network call" "0" "$(wc -l < "$NGLOG" | tr -d ' ')"
    if grepq "$out" "git pull"; then assert_fail "non-git update '$args': must not run or advertise a git pull"; else assert_pass "non-git update '$args': no git pull"; fi
done

echo "Test 28: non-git install NESTED inside another git repo never pulls the enclosing repo"
make_repo_behind 1
PARENT_BEFORE=$(git -C "$CHECKOUT_DIR" rev-parse HEAD)
make_nongit_install "0.3.0" "$CHECKOUT_DIR/vendor/himmel"
run_ng -- --only pull
assert_eq "nested --only pull: refuses (rc 1)" "1" "$rc"
run_ng --
assert_eq "nested full update: refuses (rc 1)" "1" "$rc"
assert_eq "nested: the enclosing repo's HEAD did not move" "$PARENT_BEFORE" "$(git -C "$CHECKOUT_DIR" rev-parse HEAD)"

echo "Test 29: the git-checkout path is unchanged (and never talks about a non-git install)"
make_repo_behind 1
rc=0
out=$(bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --check 2>&1) || rc=$?
assert_eq "git checkout --check: rc 0" "0" "$rc"
assert_contains "git checkout --check: still reports the behind count" "behind:   1" "$out"
if grepq "$out" "not a git checkout"; then assert_fail "git checkout --check: must not claim to be a non-git install"; else assert_pass "git checkout --check: no non-git wording"; fi
make_nongit_install "0.3.0"
run_ng -- --plugins-check
assert_eq "non-git --plugins-check: still exits 0 (no git needed)" "0" "$rc"

echo "Test 30: himmel-update.sh carries no Jira id"
scan_rc=0
hits=$(grep -nE 'HIMMEL-[0-9]+' "$SCRIPT") || scan_rc=$?
ids="$hits"
if [ "$scan_rc" -gt 1 ]; then assert_fail "Jira id scan could not read himmel-update.sh (grep rc=$scan_rc)"
elif [ -z "$ids" ]; then assert_pass "no Jira id in himmel-update.sh"
else assert_fail "Jira id left in himmel-update.sh: $ids"; fi

echo "Test 31: update_config_ui → rebuilds the UI bundle and restarts himmel-ui.service only when the pulled range touched scripts/config-ui"
CUI_BIN="$TMP/cui-bin"; mkdir -p "$CUI_BIN"
cat > "$CUI_BIN/bun" <<'STUB'
#!/bin/sh
printf '%s|%s\n' "$(pwd)" "$*" >> "$CUI_LOG"
if [ "$1 $2" = "run build" ] && [ "${CUI_BUILD_FAIL:-}" = "1" ]; then echo "error: build exploded" >&2; exit 1; fi
exit 0
STUB
cat > "$CUI_BIN/systemctl" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$CUI_LOG"
case "$*" in
    *restart*) [ "${CUI_RESTART_FAIL:-}" = "1" ] && exit 1; exit 0 ;;
    *is-active*)
        st="${CUI_SVC_STATE:-active}"
        # CUI_SVC_DIES_AT=<k>: answers active until the k-th is-active call after the restart, then activating (dies at second k-1 of the window)
        if [ -n "${CUI_SVC_DIES_AT:-}" ] && grep -q restart "$CUI_LOG"; then
            k=$(( $(cat "$CUI_LOG.n" 2>/dev/null || echo 0) + 1 )); echo "$k" > "$CUI_LOG.n"
            [ "$k" -ge "$CUI_SVC_DIES_AT" ] && st=activating
        fi
        # CUI_SVC_AFTER: what the unit answers once it has been restarted (a server that dies on start)
        if [ -n "${CUI_SVC_AFTER:-}" ] && grep -q restart "$CUI_LOG"; then st="$CUI_SVC_AFTER"; fi
        [ "$st" = "silent" ] && exit 1; echo "$st"; [ "$st" = "active" ]; exit $? ;;
esac
exit 0
STUB
cat > "$CUI_BIN/curl" <<'STUB'
#!/bin/sh
printf 'curl %s\n' "$*" >> "$CUI_LOG"
[ "${CUI_CURL_FAIL:-}" = "1" ] && exit 22
exit 0
STUB
chmod +x "$CUI_BIN/bun" "$CUI_BIN/systemctl" "$CUI_BIN/curl"
CUI_UNITS="$TMP/cui-units"; mkdir -p "$CUI_UNITS"
printf '[Service]\nExecStart=/usr/bin/bun /x/scripts/config-ui/server.ts --service --port 47391\n' > "$CUI_UNITS/himmel-ui.service"

make_cui_repo() {
    _repo_counter=$((_repo_counter + 1))
    CUI_REPO="$TMP/cui_repo_${_repo_counter}"
    mkdir -p "$CUI_REPO/scripts/config-ui/agui-web" "$CUI_REPO/docs"
    git init --quiet "$CUI_REPO"
    git -C "$CUI_REPO" config user.email "test@test.test"
    git -C "$CUI_REPO" config user.name "Test"
    printf '{}\n' > "$CUI_REPO/scripts/config-ui/agui-web/package.json"
    printf 'v1\n' > "$CUI_REPO/docs/a.md"
    git -C "$CUI_REPO" add -A; git -C "$CUI_REPO" commit --quiet -m one
    CUI_BEFORE=$(git -C "$CUI_REPO" rev-parse HEAD)
    printf 'v2\n' > "$CUI_REPO/$1"
    git -C "$CUI_REPO" add -A; git -C "$CUI_REPO" commit --quiet -m two
}

run_cui() {
    local mode="$1"; shift
    CUI_LOG="$TMP/cui-log-$_repo_counter"; : > "$CUI_LOG"; rm -f "$CUI_LOG.n"
    cui_rc=0
    cui_out=$(
        set -euo pipefail
        unset CUI_BUILD_FAIL CUI_SVC_STATE CUI_RESTART_FAIL CUI_SVC_AFTER CUI_NO_BUN CUI_ROOT CUI_CURL_FAIL CUI_SVC_DIES_AT HIMMELCTL_SYSTEMD_USER_UNIT_DIR
        export CUI_LOG PATH="$CUI_BIN:$PATH" HIMMEL_UI_CONFIRM_SECS=1
        # shellcheck disable=SC2163  # kv holds NAME=value; exporting the expansion is the point
        for kv in "$@"; do export "$kv"; done
        # shellcheck disable=SC1090
        HIMMEL_UPDATE_LIB=1 . "$SCRIPT"
        # shellcheck disable=SC2329  # replaces the sourced resolve_bun; update_config_ui calls it
        [ "${CUI_NO_BUN:-}" = "1" ] && resolve_bun() { return 1; }
        ROOT="${CUI_ROOT:-$CUI_REPO}"; cd "$ROOT"
        # shellcheck disable=SC2034  # read by update_config_ui from the sourced script
        PULL_HEAD_BEFORE="$CUI_BEFORE"
        rc=0; update_config_ui "$mode" || rc=$?
        echo "STATUS=${STATUS_config_ui:-} DETAIL=${DETAIL_config_ui:-}"
        exit "$rc"
    ) 2>&1 || cui_rc=$?
    cui_log=$(cat "$CUI_LOG")
}

assert_contains "config_ui lock file: format 1, because Bun 1.3 refuses format 2 and the page is built with the Bun the user has" '"lockfileVersion": 1,' \
    "$(cat "$(dirname "$SCRIPT")/config-ui/agui-web/bun.lock")"

make_cui_repo scripts/config-ui/agui-web/index.html
run_cui apply
assert_eq "config_ui changed: rc 0" "0" "$cui_rc"
assert_contains "config_ui changed: installs deps in agui-web" "agui-web|install --frozen-lockfile" "$cui_log"
assert_contains "config_ui changed: builds the bundle" "agui-web|run build" "$cui_log"
assert_contains "config_ui changed: restarts the service" "restart himmel-ui.service" "$cui_log"
assert_contains "config_ui changed: row says updated" "STATUS=updated" "$cui_out"
assert_eq "config_ui changed: clears the start limit right before the restart" "reset-failed,restart" \
    "$(grep -E 'reset-failed|restart' <<< "$cui_log" | sed -e 's/--user //' -e 's/ himmel-ui.service//' | paste -sd, -)"

make_cui_repo scripts/config-ui/server.ts
run_cui apply
assert_contains "config_ui server.ts changed: restarts the service" "restart himmel-ui.service" "$cui_log"

make_cui_repo docs/a.md
run_cui apply
assert_eq "config_ui unchanged: rc 0" "0" "$cui_rc"
assert_eq "config_ui unchanged: bun and systemctl not called" "" "$cui_log"
assert_contains "config_ui unchanged: no status row" "STATUS= " "$cui_out"

make_cui_repo scripts/config-ui/agui-web/index.html
run_cui apply CUI_SVC_STATE=inactive
assert_eq "config_ui no service: rc 0" "0" "$cui_rc"
assert_contains "config_ui no service: still builds the bundle" "agui-web|run build" "$cui_log"
if grepq "$cui_log" "restart"; then assert_fail "config_ui no service: must not restart"; else assert_pass "config_ui no service: no restart"; fi
assert_contains "config_ui no service: row says updated" "STATUS=updated" "$cui_out"

make_cui_repo scripts/config-ui/server.ts
run_cui apply CUI_SVC_STATE=failed
assert_contains "config_ui failed unit: restarts it" "restart himmel-ui.service" "$cui_log"

make_cui_repo docs/a.md
CUI_BEFORE=$(git -C "$CUI_REPO" rev-parse HEAD)
run_cui force
assert_eq "config_ui force: rc 0" "0" "$cui_rc"
assert_contains "config_ui force: builds with an empty range" "agui-web|run build" "$cui_log"
assert_contains "config_ui force: restarts the service" "restart himmel-ui.service" "$cui_log"

make_cui_repo scripts/config-ui/server.ts
run_cui apply CUI_SVC_STATE=silent
assert_eq "config_ui silent systemctl: rc 1" "1" "$cui_rc"
assert_contains "config_ui silent systemctl: row says failed" "STATUS=failed" "$cui_out"
assert_eq "config_ui silent systemctl: keeps the retry marker" "yes" "$([ -f "$HOME/.himmel/state/config-ui-rebuild-pending" ] && echo yes || echo no)"
if grepq "$cui_log" "restart"; then assert_fail "config_ui silent systemctl: must not claim a restart"; else assert_pass "config_ui silent systemctl: no restart"; fi
rm -f "$HOME/.himmel/state/config-ui-rebuild-pending"

make_cui_repo scripts/config-ui/agui-web/index.html
run_cui apply CUI_BUILD_FAIL=1
assert_eq "config_ui build fails: rc 1" "1" "$cui_rc"
if grepq "$cui_log" "restart"; then assert_fail "config_ui build fails: must not restart the service"; else assert_pass "config_ui build fails: service not restarted"; fi
assert_contains "config_ui build fails: prints the build error" "build exploded" "$cui_out"
assert_contains "config_ui build fails: row says failed" "STATUS=failed" "$cui_out"
assert_contains "config_ui build fails: row says the service was left running" "left running" "$cui_out"
assert_eq "config_ui build fails: leaves the retry marker" "yes" "$([ -f "$HOME/.himmel/state/config-ui-rebuild-pending" ] && echo yes || echo no)"

CUI_BEFORE=$(git -C "$CUI_REPO" rev-parse HEAD)
run_cui apply
assert_eq "config_ui retry after failure: rc 0" "0" "$cui_rc"
assert_contains "config_ui retry after failure: builds the bundle" "agui-web|run build" "$cui_log"
assert_contains "config_ui retry after failure: restarts the service" "restart himmel-ui.service" "$cui_log"
assert_eq "config_ui retry after failure: clears the retry marker" "no" "$([ -f "$HOME/.himmel/state/config-ui-rebuild-pending" ] && echo yes || echo no)"

make_cui_repo scripts/config-ui/agui-web/index.html
git init --bare --quiet "$CUI_REPO.git"
git -C "$CUI_REPO" remote add origin "$CUI_REPO.git"
git -C "$CUI_REPO" push --quiet -u origin HEAD:main 2>/dev/null
git -C "$CUI_REPO" reset --quiet --hard "$CUI_BEFORE"
git -C "$CUI_REPO" branch --quiet -u origin/main
run_cui check
assert_eq "config_ui check mode: rc 0" "0" "$cui_rc"
assert_eq "config_ui check mode: bun and systemctl not called" "" "$cui_log"
assert_contains "config_ui check mode: reports what apply would do" "would rebuild" "$cui_out"

make_cui_repo docs/a.md
mkdir -p "$HOME/.himmel/state"; : > "$HOME/.himmel/state/config-ui-rebuild-pending"
run_cui check
assert_contains "config_ui check mode: reports a pending retry" "would rebuild" "$cui_out"
rm -f "$HOME/.himmel/state/config-ui-rebuild-pending"

make_cui_repo scripts/config-ui/server.ts
rm -f "$HOME/.himmel/state/config-ui-rebuild-pending"
run_cui apply CUI_RESTART_FAIL=1
assert_eq "config_ui restart fails: rc 1" "1" "$cui_rc"
assert_contains "config_ui restart fails: row says failed" "STATUS=failed" "$cui_out"
assert_contains "config_ui restart fails: row names the restart" "restart himmel-ui.service failed" "$cui_out"
assert_eq "config_ui restart fails: keeps the retry marker" "yes" "$([ -f "$HOME/.himmel/state/config-ui-rebuild-pending" ] && echo yes || echo no)"
rm -f "$HOME/.himmel/state/config-ui-rebuild-pending"

make_cui_repo scripts/config-ui/server.ts
mkdir -p "$HOME/.himmel/state"; : > "$HOME/.himmel/state/config-ui-rebuild-pending"
run_cui apply CUI_NO_BUN=1
assert_eq "config_ui never set up, bun missing: rc 0" "0" "$cui_rc"
assert_contains "config_ui never set up, bun missing: row says skipped" "STATUS=skipped DETAIL=not set up here" "$cui_out"
assert_eq "config_ui never set up, bun missing: an old retry marker goes" "no" "$([ -f "$HOME/.himmel/state/config-ui-rebuild-pending" ] && echo yes || echo no)"

make_cui_repo scripts/config-ui/server.ts
mkdir -p "$TMP/cui-own-units"; : > "$TMP/cui-own-units/himmel-ui.service"
run_cui apply CUI_NO_BUN=1 HIMMELCTL_SYSTEMD_USER_UNIT_DIR="$TMP/cui-own-units"
assert_eq "config_ui service there, bun missing: rc 1" "1" "$cui_rc"
assert_contains "config_ui service there, bun missing: row says failed" "STATUS=failed" "$cui_out"
rm -f "$HOME/.himmel/state/config-ui-rebuild-pending"

make_cui_repo scripts/config-ui/server.ts
mkdir "$CUI_REPO/scripts/config-ui/agui-web/dist"
run_cui apply CUI_NO_BUN=1
assert_eq "config_ui bun missing: rc 1" "1" "$cui_rc"
assert_contains "config_ui bun missing: row says failed" "STATUS=failed" "$cui_out"
assert_contains "config_ui bun missing: row says bun is missing" "bun not on PATH" "$cui_out"
assert_eq "config_ui bun missing: keeps the retry marker" "yes" "$([ -f "$HOME/.himmel/state/config-ui-rebuild-pending" ] && echo yes || echo no)"
rm -f "$HOME/.himmel/state/config-ui-rebuild-pending"

make_cui_repo scripts/config-ui/server.ts
run_cui apply CUI_SVC_AFTER=activating
assert_eq "config_ui unit dies after the restart: rc 1" "1" "$cui_rc"
assert_contains "config_ui unit dies after the restart: row says failed" "STATUS=failed" "$cui_out"
assert_contains "config_ui unit dies after the restart: row says it did not stay up" "did not stay up" "$cui_out"
assert_eq "config_ui unit dies after the restart: keeps the retry marker" "yes" "$([ -f "$HOME/.himmel/state/config-ui-rebuild-pending" ] && echo yes || echo no)"
rm -f "$HOME/.himmel/state/config-ui-rebuild-pending"

make_cui_repo docs/a.md
CUI_BEFORE=$(git -C "$CUI_REPO" rev-parse HEAD)
mkdir -p "$CUI_REPO/scripts/config-ui/agui-web/dist"
rm -f "$HOME/.himmel/state/config-ui-built-tree"
run_cui apply
assert_eq "config_ui stale dist: rc 0" "0" "$cui_rc"
assert_contains "config_ui stale dist: rebuilds with an empty range" "agui-web|run build" "$cui_log"
assert_contains "config_ui stale dist: restarts the service" "restart himmel-ui.service" "$cui_log"
assert_eq "config_ui stale dist: records the built tree" "$(git -C "$CUI_REPO" rev-parse HEAD:scripts/config-ui)" "$(cat "$HOME/.himmel/state/config-ui-built-tree")"
run_cui apply
assert_eq "config_ui built tree matches: bun and systemctl not called" "" "$cui_log"
run_cui check
assert_eq "config_ui built tree matches: check mode says nothing" "" "$cui_log"
rm -f "$HOME/.himmel/state/config-ui-built-tree"
run_cui check
assert_contains "config_ui stale dist: check mode reports it" "would rebuild" "$cui_out"

make_cui_repo scripts/config-ui/server.ts
git -C "$CUI_REPO" worktree add --quiet "$CUI_REPO-wt" HEAD 2>/dev/null
run_cui apply CUI_ROOT="$CUI_REPO-wt"
assert_eq "config_ui linked worktree: rc 0" "0" "$cui_rc"
assert_eq "config_ui linked worktree: bun and systemctl not called" "" "$cui_log"
assert_contains "config_ui linked worktree: row says why" "linked worktree" "$cui_out"

make_cui_repo scripts/config-ui/server.ts
printf '.' > "$CUI_REPO/.git/commondir"
run_cui apply
assert_eq "config_ui primary with .git/commondir: rc 0" "0" "$cui_rc"
if grepq "$cui_out" "linked worktree"; then assert_fail "config_ui primary with .git/commondir: must not read as a linked worktree"; else assert_pass "config_ui primary with .git/commondir: not read as a linked worktree"; fi
assert_contains "config_ui primary with .git/commondir: builds the bundle" "agui-web|run build" "$cui_log"
assert_contains "config_ui primary with .git/commondir: restarts the service" "restart himmel-ui.service" "$cui_log"
git -C "$CUI_REPO" worktree add --quiet "$CUI_REPO-wt" HEAD 2>/dev/null
run_cui apply CUI_ROOT="$CUI_REPO-wt"
assert_eq "config_ui worktree of a commondir primary: rc 0" "0" "$cui_rc"
assert_eq "config_ui worktree of a commondir primary: bun and systemctl not called" "" "$cui_log"
assert_contains "config_ui worktree of a commondir primary: row says why" "linked worktree" "$cui_out"

make_cui_repo scripts/config-ui/server.ts
run_cui apply HIMMELCTL_SYSTEMD_USER_UNIT_DIR="$CUI_UNITS"
assert_eq "config_ui http ok: rc 0" "0" "$cui_rc"
assert_contains "config_ui http ok: asks the unit's port" "curl .*http://127.0.0.1:47391/agui/" "$cui_log"
assert_contains "config_ui http ok: the loopback never goes through a proxy" "curl .*--noproxy 127.0.0.1" "$cui_log"
if grepq "$cui_out" "HTTP not checked"; then assert_fail "config_ui http ok: row must not say HTTP was not checked"; else assert_pass "config_ui http ok: row has no unchecked note"; fi
make_cui_repo scripts/config-ui/server.ts
run_cui apply HIMMELCTL_SYSTEMD_USER_UNIT_DIR="$CUI_UNITS" CUI_CURL_FAIL=1
assert_eq "config_ui http fails: rc 1" "1" "$cui_rc"
assert_contains "config_ui http fails: row says failed" "STATUS=failed" "$cui_out"
assert_contains "config_ui http fails: row says the port gave no answer" "no HTTP answer on 127.0.0.1:47391" "$cui_out"
assert_eq "config_ui http fails: keeps the retry marker" "yes" "$([ -f "$HOME/.himmel/state/config-ui-rebuild-pending" ] && echo yes || echo no)"
rm -f "$HOME/.himmel/state/config-ui-rebuild-pending"
make_cui_repo scripts/config-ui/server.ts
run_cui apply
assert_eq "config_ui no port: rc 0" "0" "$cui_rc"
assert_contains "config_ui no port: row says updated" "STATUS=updated" "$cui_out"
assert_contains "config_ui no port: row says HTTP was not checked" "HTTP not checked, the unit file names no port" "$cui_out"

make_cui_repo scripts/config-ui/server.ts
run_cui apply CUI_SVC_DIES_AT=2 HIMMEL_UI_CONFIRM_SECS=3
assert_eq "config_ui dies at second 2: rc 1" "1" "$cui_rc"
assert_contains "config_ui dies at second 2: row says it did not stay up" "did not stay up" "$cui_out"
assert_eq "config_ui dies at second 2: keeps the retry marker" "yes" "$([ -f "$HOME/.himmel/state/config-ui-rebuild-pending" ] && echo yes || echo no)"
rm -f "$HOME/.himmel/state/config-ui-rebuild-pending"

echo "Test 32: report_qmd_daemon_restart recycles a stale qmd server and prints the manual block only on failure"
make_repo_channel
QSTUB="$CHECKOUT_DIR/marketplace/plugins/qmd/scripts/ensure-qmd-daemon.sh"
QARGS="$TMP/qmd-ensure-args"
mkdir -p "$(dirname "$QSTUB")"
stub_ensure() {
    rm -f "$QARGS"
    printf '#!/usr/bin/env bash\necho "$*" > "%s"\nexit %s\n' "$QARGS" "$1" > "$QSTUB"
}
stub_ensure 0
# shellcheck disable=SC2016  # the snippet expands inside run_channel_lib
out=$(run_channel_lib 'QMD_DAEMON_RESTART_PENDING=1; QMD_FORK_BUILD_STAMP=/fork/.himmel-build-ok; report_qmd_daemon_restart; echo "PENDING_AFTER=$QMD_DAEMON_RESTART_PENDING"' 2>&1)
assert_eq "32a: the repo ensure script gets --recycle-if-stale and the build stamp" "--recycle-if-stale /fork/.himmel-build-ok" "$(cat "$QARGS" 2>/dev/null)"
assert_contains "32a: a successful recycle clears the pending flag in the same shell" "PENDING_AFTER=0" "$out"
assert_contains "32a: success: says the qmd server was restarted" "restarted" "$out"
case "$out" in *"restart REQUIRED"*|*pkill*) assert_fail "32a: success must not print the manual block, got: $out" ;; *) assert_pass "26a: success prints no manual block" ;; esac

stub_ensure 1
# shellcheck disable=SC2016  # the snippet expands inside run_channel_lib
out=$(run_channel_lib 'QMD_DAEMON_RESTART_PENDING=1; QMD_FORK_BUILD_STAMP=/fork/.himmel-build-ok; report_qmd_daemon_restart; echo "PENDING_AFTER=$QMD_DAEMON_RESTART_PENDING"' 2>&1)
assert_contains "32b: a failed recycle keeps the pending flag" "PENDING_AFTER=1" "$out"
assert_contains "32b: a failed recycle prints the manual block" "qmd daemon restart REQUIRED" "$out"
assert_contains "32b: …with the scoped stop command" "pkill -f 'qmd.*mcp.*--http'" "$out"

stub_ensure 10
# shellcheck disable=SC2016  # the snippet expands inside run_channel_lib
out=$(run_channel_lib 'QMD_DAEMON_RESTART_PENDING=1; QMD_FORK_BUILD_STAMP=/fork/.himmel-build-ok; report_qmd_daemon_restart; echo "PENDING_AFTER=$QMD_DAEMON_RESTART_PENDING"' 2>&1)
assert_contains "32e: an opted-out qmd keeps the pending flag" "PENDING_AFTER=1" "$out"
assert_contains "32e: an opted-out qmd says the restart was skipped" "skipped" "$out"
case "$out" in *"new build is serving"*|*"restart REQUIRED"*) assert_fail "32e: opt-out must not claim success or print the manual block, got: $out" ;; *) assert_pass "32e: opt-out prints no success line and no manual block" ;; esac

stub_ensure 0
out=$(run_channel_lib 'unset QMD_DAEMON_RESTART_PENDING; report_qmd_daemon_restart' 2>&1)
assert_empty_out() { if [ -z "$2" ]; then assert_pass "$1"; else assert_fail "$1 — got: $2"; fi; }
assert_empty_out "32c: nothing pending: silent" "$out"
if [ ! -f "$QARGS" ]; then assert_pass "32c: nothing pending: the ensure script is not run"; else assert_fail "32c: the ensure script ran with nothing pending"; fi

rm -f "$QSTUB"
out=$(run_channel_lib 'QMD_DAEMON_RESTART_PENDING=1; QMD_FORK_BUILD_STAMP=/fork/.himmel-build-ok; report_qmd_daemon_restart' 2>&1)
assert_contains "32d: the repo ensure script missing: manual block" "qmd daemon restart REQUIRED" "$out"

echo "Test 33: qmd_daemon_serving recognises a token-protected qmd server and keeps no-listener distinct"
make_repo_channel
QDIR="$CHECKOUT_DIR/marketplace/plugins/qmd/scripts"
mkdir -p "$QDIR"
cp "$(dirname "$SCRIPT")/../marketplace/plugins/qmd/scripts/qmd-auth-headers.sh" "$QDIR/qmd-auth-headers.sh"
QBIN="$TMP/qmd-curl-bin"
mkdir -p "$QBIN"
cat > "$QBIN/curl" <<'EOF2'
#!/usr/bin/env bash
[ "${QSTUB_DEAD:-0}" != 1 ] || exit 7
want_code=0; last=""
for a in "$@"; do [ "$a" = "-w" ] && want_code=1; last="$a"; done
cfg=""
case "$*" in *"-K -"*) cfg="$(cat)" ;; esac
case "$last" in */health) ;; *) [ -z "${QSTUB_CFGLOG:-}" ] || printf '%s' "$cfg" > "$QSTUB_CFGLOG"; [ -z "${QSTUB_ARGVLOG:-}" ] || printf '%s\n' "$*" > "$QSTUB_ARGVLOG" ;; esac
case "$last" in
  */health)
    if [ -n "${QSTUB_HEALTH:-}" ]; then printf '%s' "$QSTUB_HEALTH"; else printf '%s' '{"status":"ok","uptime":3}'; fi
    exit 0 ;;
esac
case "$cfg" in *"Bearer good-token"*) printf '%s' '{"result":{"serverInfo":{"name":"qmd"}}}'; exit 0 ;; esac
[ "$want_code" -eq 0 ] || printf 401
exit 0
EOF2
chmod +x "$QBIN/curl"
printf 'good-token\n' > "$TMP/qmd-token-good"; chmod 600 "$TMP/qmd-token-good"
printf 'old-token\n' > "$TMP/qmd-token-old"; chmod 600 "$TMP/qmd-token-old"
qserving() {
    run_channel_lib "PATH=\"$QBIN:\$PATH\"; $1 qmd_daemon_serving && echo yes || echo no" 2>/dev/null
}
assert_eq "33a: a server that wants the bearer token and gets the right one counts as serving" "yes" "$(qserving "export QMD_HTTP_AUTH_FILE=$TMP/qmd-token-good;")"
assert_eq "33b: a stale token (401 plus qmd's own /health) still counts as serving" "yes" "$(qserving "export QMD_HTTP_AUTH_FILE=$TMP/qmd-token-old;")"
assert_eq "33c: no token file at all (401 plus qmd's own /health) still counts as serving" "yes" "$(qserving "export QMD_HTTP_AUTH_FILE=$TMP/qmd-token-none;")"
assert_eq "33d: nothing listening is not serving" "no" "$(qserving "export QSTUB_DEAD=1 QMD_HTTP_AUTH_FILE=$TMP/qmd-token-good;")"
assert_eq "33e: a 401 whose /health is not qmd's is not serving" "no" "$(qserving "export QSTUB_HEALTH=OK QMD_HTTP_AUTH_FILE=$TMP/qmd-token-old;")"
rm -f "$TMP/qmd-cfglog"
qserving "export QSTUB_CFGLOG=$TMP/qmd-cfglog QMD_MCP_URL=http://qmd.example.invalid:8181/mcp QMD_HTTP_AUTH_FILE=$TMP/qmd-token-good;" >/dev/null
if [ -f "$TMP/qmd-cfglog" ] && ! grep -q 'Bearer' "$TMP/qmd-cfglog"; then
    assert_pass "33f: a non-loopback QMD_MCP_URL gets no Authorization header"
else
    assert_fail "33f: a non-loopback QMD_MCP_URL gets no Authorization header (cfg log: $(cat "$TMP/qmd-cfglog" 2>/dev/null || echo missing))"
fi
rm -f "$TMP/qmd-cfglog"
qserving "export QSTUB_CFGLOG=$TMP/qmd-cfglog QMD_MCP_URL=http://127.0.0.1:8181/mcp QMD_HTTP_AUTH_FILE=$TMP/qmd-token-good;" >/dev/null
if grep -q 'Bearer good-token' "$TMP/qmd-cfglog" 2>/dev/null; then
    assert_pass "33g: control: a loopback QMD_MCP_URL gets the Authorization header"
else
    assert_fail "33g: control: a loopback QMD_MCP_URL gets the Authorization header"
fi
rm -f "$TMP/qmd-argvlog"
qserving "export QSTUB_ARGVLOG=$TMP/qmd-argvlog QMD_MCP_URL=http://127.0.0.1:8181/mcp QMD_HTTP_AUTH_FILE=$TMP/qmd-token-good;" >/dev/null
assert_contains "33h: the token-bearing probe never goes through a proxy" "noproxy [*] -g -K" "$(cat "$TMP/qmd-argvlog" 2>/dev/null)"
rm -f "$TMP/qmd-argvlog"
qserving "export QSTUB_ARGVLOG=$TMP/qmd-argvlog QMD_MCP_URL='http://{a@localhost:8181/,evil.example/}/mcp' QMD_HTTP_AUTH_FILE=$TMP/qmd-token-good;" >/dev/null
assert_contains "33i: a brace URL reaches the token-bearing probe unexpanded (-g, curl config skipped)" "^-q .* -g " "$(cat "$TMP/qmd-argvlog" 2>/dev/null)"
assert_contains "33i: the brace URL itself is passed whole" "http://{a@localhost:8181/,evil.example/}/mcp" "$(cat "$TMP/qmd-argvlog" 2>/dev/null)"
rm -f "$TMP/qmd-argvlog"
qserving "export QSTUB_ARGVLOG=$TMP/qmd-argvlog QMD_MCP_URL=http://127.0.0.1:8181/mcp QMD_HTTP_AUTH_FILE=$TMP/qmd-token-good;" >/dev/null
assert_contains "33j: control: an ordinary loopback URL is passed unchanged" "http://127.0.0.1:8181/mcp" "$(cat "$TMP/qmd-argvlog" 2>/dev/null)"

echo "Test 34: update_antigravity_backstop vanilla default, opt-in check/apply, skip-when-absent"
AGY_HOME="$TMP/agy-home"
AGY_T3="$TMP/agy-t3"
AGY_CONF="$TMP/agy-conf"
mkdir -p "$AGY_HOME" "$AGY_CONF" "$AGY_T3/userdata/providers/antigravity/h1/config"
agy_run() { HOME="$AGY_HOME" T3CODE_HOME="$AGY_T3" HIMMEL_CONFIG_DIR="$AGY_CONF" HIMMEL_PRIMARY_ROOT="$REAL_ROOT" bash -c 'HIMMEL_UPDATE_LIB=1 . "$1"; ROOT="$2"; update_antigravity_backstop "$3"' _ "$SCRIPT" "$REAL_ROOT" "$1" 2>&1; }
agy_def="$(agy_run apply)"
assert_contains "34a: with no opt-in marker apply is SKIPPED" "SKIPPED" "$agy_def"
if [ ! -e "$AGY_T3/userdata/providers/antigravity/h1/config/hooks.json" ] && [ ! -e "$AGY_HOME/.gemini/config/hooks.json" ]; then
    assert_pass "34b: with no opt-in marker nothing is written"
else
    assert_fail "34b: vanilla default wrote a hooks.json"
fi
# shellcheck source=scripts/lib/sha256-bin.sh
# shellcheck disable=SC1091
AGY_PROF="$AGY_T3/userdata/providers/antigravity/$(. "$REAL_ROOT/scripts/lib/sha256-bin.sh"; printf %s antigravity_worker | sha256_hex -)/config"
mkdir -p "$AGY_PROF"
printf '{"himmel-antigravity-backstop":{"PreToolUse":[{"matcher":"run_command"}]}}\n' > "$AGY_PROF/hooks.json"
agy_run apply >/dev/null
if grep -q 'antigravity-hook-adapter' "$AGY_PROF/hooks.json" && [ ! -e "$AGY_HOME/.gemini" ]; then
    assert_pass "34b2: with no opt-in marker apply refreshes a Himmel profile home and leaves ~/.gemini alone"
else
    assert_fail "34b2: a stale Himmel profile home was not refreshed, or ~/.gemini was written"
fi
AGY_H1="$AGY_T3/userdata/providers/antigravity/h1/config/hooks.json"
printf '{"my-own-hook":{},"himmel-antigravity-backstop":{"PreToolUse":[{"matcher":"run_command"}]}}\n' > "$AGY_H1"
agy_run apply >/dev/null
agy_first="$(cat "$AGY_H1")"
agy_run apply >/dev/null
if grep -q 'antigravity-hook-adapter' "$AGY_H1" && grep -q 'my-own-hook' "$AGY_H1" \
    && [ "$(cat "$AGY_H1")" = "$agy_first" ] && [ ! -e "$AGY_HOME/.gemini" ]; then
    assert_pass "34b3: two updates refresh a hook that is only in an account folder, and leave ~/.gemini alone"
else
    assert_fail "34b3: a hook only in an account folder was left stale, or more was written"
fi
rm -f "$AGY_H1"
: > "$AGY_CONF/agy-global-backstop"
agy_chk="$(agy_run check)"
assert_contains "34c: opted in, check mode prints WOULD UPDATE without writing" "WOULD UPDATE" "$agy_chk"
if [ ! -e "$AGY_T3/userdata/providers/antigravity/h1/config/hooks.json" ]; then
    assert_pass "34d: check mode does not mutate T3 hooks.json"
else
    assert_fail "34d: check mode unexpectedly wrote T3 hooks.json"
fi
agy_app="$(agy_run apply)"
assert_contains "34e: opted in, apply mode installs backstop hooks.json" "CHANGED" "$agy_app"
if [ -f "$AGY_T3/userdata/providers/antigravity/h1/config/hooks.json" ] && [ -f "$AGY_HOME/.gemini/config/hooks.json" ]; then
    assert_pass "34f: apply mode wrote both T3 and ~/.gemini hooks.json"
else
    assert_fail "34f: apply mode missing expected hooks.json files"
fi
AGY_EMPTY_HOME="$TMP/agy-empty-home"
AGY_EMPTY_T3="$TMP/agy-empty-t3"
mkdir -p "$AGY_EMPTY_HOME" "$AGY_EMPTY_T3"
agy_skip="$(HOME="$AGY_EMPTY_HOME" T3CODE_HOME="$AGY_EMPTY_T3" PATH="/usr/bin:/bin" bash -c 'HIMMEL_UPDATE_LIB=1 . "$1"; ROOT="$2"; update_antigravity_backstop apply' _ "$SCRIPT" "$REAL_ROOT" 2>&1)"
if [ -z "$agy_skip" ] && [ ! -e "$AGY_EMPTY_HOME/.gemini/config/hooks.json" ]; then
    assert_pass "34g: skips cleanly when no T3 antigravity dir, ~/.gemini, or agy is present"
else
    assert_fail "34g: expected clean skip when antigravity is absent (out=$agy_skip)"
fi

PB="$TMP/projects-behind"; mkdir -p "$PB/himmel/scripts/himmelctl/lib" "$PB/cache"
cp "$REAL_ROOT/scripts/himmelctl/lib/"*.js "$PB/himmel/scripts/himmelctl/lib/"
cat > "$PB/himmel/scripts/adopt.sh" <<'STUB'
case "$*" in
    *--dry-run*) [ ! -f broken ] || exit 1; [ ! -f old ] || echo "  would replace scripts/worktree.sh (backed up to x)"; [ ! -f lacks ] || echo "  would add scripts/new.sh" ;;
    *) echo "$*" >> "$(dirname "$0")/ran"; rm -f old lacks; : > renewed ;;
esac
STUB
for p in current behind "new file" dirty broken; do
    mkdir -p "$PB/$p/scripts/hooks"; : > "$PB/$p/scripts/hooks/check-commit-msg.sh"
    case "$p" in behind|dirty) : > "$PB/$p/old" ;; "new file") : > "$PB/$p/lacks" ;; broken) : > "$PB/$p/broken" ;; esac
    git -C "$PB/$p" init -q; git -C "$PB/$p" add -A; git -C "$PB/$p" -c user.name=t -c user.email=t@example.invalid commit -qm one
    HIMMELCTL_CACHE_DIR="$PB/cache" node "$REAL_ROOT/scripts/himmelctl/lib/state.js" add-target "$PB/$p" >/dev/null
done
mkdir "$PB/gone"; git -C "$PB/gone" init -q; HIMMELCTL_CACHE_DIR="$PB/cache" node "$REAL_ROOT/scripts/himmelctl/lib/state.js" add-target "$PB/gone" >/dev/null; rm -r "$PB/gone"
echo mine > "$PB/dirty/mine.txt"
behind_run() {
    HIMMELCTL_CACHE_DIR="$PB/cache" UPD_PROJECTS="$1" bash -c 'HIMMEL_UPDATE_LIB=1 . "$1"; ROOT="$2"; report_projects_behind' _ "$SCRIPT" "$PB/himmel" 2>&1
}
pb_out=$(behind_run "")
assert_contains "projects behind: the changed copy is named with its line" "cd $PB/behind && bash $PB/himmel/scripts/adopt.sh --profile core --scope project" "$pb_out"
assert_contains "projects behind: a missing copy counts, and a space in the folder is quoted" "cd $PB/new.*file && bash" "$pb_out"
assert_contains "projects behind: the one command for all" "himmel-update.sh --projects" "$pb_out"
assert_contains "projects behind: a failed preview is named" "not checked: $PB/broken" "$pb_out"
if grepq "$pb_out" -E "/(current|gone)"; then assert_fail "projects behind: a current or a gone project is named: $pb_out"; else assert_pass "projects behind: current and gone projects are not named"; fi
assert_eq "projects behind: nothing was run in a project" "no" "$([ -e "$PB/himmel/scripts/ran" ] && echo yes || echo no)"
pb_out=$(behind_run 1)
assert_contains "--projects: a clean project is renewed" "renewed: $PB/behind" "$pb_out"
assert_contains "--projects: uncommitted work is left alone" "left alone: $PB/dirty" "$pb_out"
assert_contains "--projects: the one left alone keeps its line" "cd $PB/dirty && bash" "$pb_out"
assert_eq "--projects: the adopter ran in the two clean projects only" "2 yes yes no" "$(grep -c . "$PB/himmel/scripts/ran") $(for p in behind "new file" dirty; do [ -e "$PB/$p/renewed" ] && echo yes || echo no; done | paste -sd' ' -)"
rm "$PB/dirty/old" "$PB/broken/broken"
assert_eq "projects behind: all current, no line" "" "$(behind_run "")"

help_rc=0; help_out=$(bash "$SCRIPT" --help 2>&1) || help_rc=$?
assert_eq "--help exits 0" "0" "$help_rc"
assert_contains "--help prints the usage line" "Usage: " "$help_out"
assert_eq "--help prints no t13b-ok marker" "0" "$(printf '%s\n' "$help_out" | grep -c 't13b-ok')"

echo
echo "RESULTS: $pass passed, $fail failed"
[ "$fail" -eq 0 ] || exit 1
exit 0
