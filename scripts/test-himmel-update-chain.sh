#!/usr/bin/env bash
# test-himmel-update-chain.sh — hermetic tests for the six-item update chain
# dirty-tree pre-check, per-item status table, and abort-on-
# first-failure semantics in scripts/himmel-update.sh.

set -euo pipefail
export HIMMEL_UPDATE_VERBOSE=1 npm_config_fetch_retries=0

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

SCRIPT="$(cd "$(dirname "$0")" && pwd)/himmel-update.sh"

if [ ! -f "$SCRIPT" ]; then
    echo "FAIL: $SCRIPT not found" >&2
    exit 1
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
# shellcheck source=lib/testlib-npm-view-stub.sh
. "$(cd "$(dirname "$0")" && pwd)/lib/testlib-npm-view-stub.sh"
npm_view_stub "$TMP/npm-view" || exit 1

pass=0
fail=0
assert_pass() { pass=$((pass + 1)); echo "  PASS: $1"; }
assert_fail() { fail=$((fail + 1)); echo "  FAIL: $1"; }
assert_contains() {
    local desc="$1" pattern="$2" actual="$3"
    if grepq "$actual" "$pattern"; then
        assert_pass "$desc"
    else
        assert_fail "$desc — expected pattern '$pattern', got: $actual"
    fi
}
assert_not_contains() {
    local desc="$1" pattern="$2" actual="$3"
    if grepq "$actual" "$pattern"; then
        assert_fail "$desc — did NOT expect pattern '$pattern', got: $actual"
    else
        assert_pass "$desc"
    fi
}
assert_eq() {
    local desc="$1" expected="$2" actual="$3"
    if [ "$expected" = "$actual" ]; then
        assert_pass "$desc"
    else
        assert_fail "$desc — expected '$expected', got '$actual'"
    fi
}

_repo_counter=0

make_mock_clone() {
    _repo_counter=$((_repo_counter + 1))
    local base="$TMP/repo_${_repo_counter}"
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

    mkdir -p "$clone/scripts/guardrails" "$clone/scripts/lib"
    cp "$SCRIPT" "$clone/scripts/himmel-update.sh"
    local src_scripts; src_scripts="$(dirname "$SCRIPT")"
    cp "$src_scripts/guardrails/lib.sh"        "$clone/scripts/guardrails/lib.sh"
    mkdir -p "$clone/scripts/setup"
    cp "$src_scripts/setup/ensure-tools.sh"    "$clone/scripts/setup/ensure-tools.sh"
    cp "$src_scripts/lib/cadence-format.sh"    "$clone/scripts/lib/cadence-format.sh"
    cp "$src_scripts/lib/resolve-hermes-py.sh" "$clone/scripts/lib/resolve-hermes-py.sh"
    cp "$src_scripts/lib/load-dotenv.sh"       "$clone/scripts/lib/load-dotenv.sh"
    cp "$src_scripts/lib/resolve-bun.sh"        "$clone/scripts/lib/resolve-bun.sh"
    cp "$src_scripts/lib/claude-version.sh"        "$clone/scripts/lib/claude-version.sh"
    cp "$src_scripts/lib/update-channel.sh"        "$clone/scripts/lib/update-channel.sh"
    cp "$src_scripts/lib/plugin-cache-drift.sh"        "$clone/scripts/lib/plugin-cache-drift.sh"
    mkdir -p "$clone/scripts/cleanup"
    # shellcheck disable=SC2016  # the stub's own variables
    printf '#!/usr/bin/env bash\necho "retire-map-jobs ran [$*]"\nexit "${RETIRE_STUB_RC:-0}"\n' > "$clone/scripts/cleanup/retire-map-jobs.sh"
    cp "$src_scripts/lib/settings-lock.mjs" "$clone/scripts/lib/settings-lock.mjs"
    cp "$src_scripts/lib/settings-write.sh" "$clone/scripts/lib/settings-write.sh"
    cp "$src_scripts/cleanup/retire-map-program.mjs" "$clone/scripts/cleanup/retire-map-program.mjs"
    git -C "$clone" add -A
    git -C "$clone" commit --quiet -m "scaffold"
    CHECKOUT_DIR="$clone"
}

make_claude_stub() {
    # shellcheck disable=SC2016
    printf '#!/bin/sh\n[ "${1:-}" != --version ] || { echo "2.1.357 (Claude Code)"; exit 0; }\nexit %s\n' "$2" > "$1"
    chmod +x "$1"
}

echo "Test 0: a Claude Code below the floor of the guard chain -> nothing is pulled"
make_mock_clone
head_0=$(git -C "$CHECKOUT_DIR" rev-parse HEAD)
fake_home_0="$TMP/fake-home-test0"; mkdir -p "$fake_home_0"
defbranch0=$(git -C "$CHECKOUT_DIR" rev-parse --abbrev-ref HEAD)
git -C "$CHECKOUT_DIR" push --quiet origin "HEAD:$defbranch0"
pusher0="$TMP/pusher0"
git clone --quiet "$(dirname "$CHECKOUT_DIR")/upstream.git" "$pusher0"
git -C "$pusher0" config user.email "test@test.test"; git -C "$pusher0" config user.name "Test"
printf 'new\n' > "$pusher0/upstream-0.txt"
git -C "$pusher0" add upstream-0.txt
git -C "$pusher0" commit --quiet -m upstream-0
git -C "$pusher0" push --quiet origin "HEAD:$defbranch0"
run_0() {
    rc=0
    out=$(USERPROFILE='' HOME="$fake_home_0" HIMMEL_UPDATE_CLAUDE_BIN="$TMP/claude-test0" HERMES_HOME="$TMP/no-hermes" \
          CLAUDE_USER_SETTINGS="$fake_home_0/.claude/settings.json" CLAUDE_CONFIG_DIR="$fake_home_0/.claude" \
          bash "$CHECKOUT_DIR/scripts/himmel-update.sh" "$@" 2>&1) || rc=$?
}
for v in 2.1.294 ""; do
    printf '#!/bin/sh\necho "%s"\n' "$v" > "$TMP/claude-test0"; chmod +x "$TMP/claude-test0"
    for args in "" "--only pull"; do
        # shellcheck disable=SC2086
        run_0 $args
        assert_eq "Claude Code '$v' ($args): exits 1" "1" "$rc"
        assert_contains "Claude Code '$v' ($args): says that nothing was pulled and names the floor" "nothing was pulled.*2.1.295" "$out"
        assert_eq "Claude Code '$v' ($args): the checkout stays" "$head_0" "$(git -C "$CHECKOUT_DIR" rev-parse HEAD)"
    done
    run_0 --only clis
    assert_not_contains "Claude Code '$v': --only clis is not held back" "nothing was pulled" "$out"
done
printf '#!/bin/sh\necho "2.1.295 (Claude Code)"\n' > "$TMP/claude-test0"
run_0 --only pull
assert_eq "Claude Code at the floor: --only pull exits 0" "0" "$rc"
assert_eq "Claude Code at the floor: the pull lands" "new" "$(cat "$CHECKOUT_DIR/upstream-0.txt" 2>&1)"

echo "Test 1: dirty tree -> refuses before any pull, exits non-zero"
make_mock_clone
printf 'dirty\n' >> "$CHECKOUT_DIR/file.txt"
claude_ok_1="$TMP/claude-ok-test1"; make_claude_stub "$claude_ok_1" 0
fake_home_1="$TMP/fake-home-test1"; mkdir -p "$fake_home_1"
rc=0
out=$(USERPROFILE='' HOME="$fake_home_1" HIMMEL_UPDATE_CLAUDE_BIN="$claude_ok_1" HERMES_HOME="$TMP/no-hermes" \
      HIMMEL_UPDATE_AUTOSTASH='' \
      CLAUDE_USER_SETTINGS="$fake_home_1/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" 2>&1) || rc=$?
assert_eq "dirty tree: rc non-zero" "1" "$rc"
assert_contains "dirty tree: refusal message" "refusing to pull into a dirty tree" "$out"
assert_not_contains "dirty tree: never reached the chain" "\\[1/6\\]" "$out"
git -C "$CHECKOUT_DIR" checkout --quiet -- file.txt

echo "Test 2: clean apply run -> six-item status table, no not-attempted"
claude_ok="$TMP/claude-ok"; make_claude_stub "$claude_ok" 0
fake_home_2="$TMP/fake-home-test2"; mkdir -p "$fake_home_2/.claude"
printf '{"enabledPlugins": {"graphify@himmel": true, "graphify@mine": true}}\n' > "$fake_home_2/.claude/settings.json"
mkdir -p "$CHECKOUT_DIR/.claude" "$CHECKOUT_DIR/.git/info"
printf '/.claude/settings.local.json\n' >> "$CHECKOUT_DIR/.git/info/exclude"
printf '{"enabledPlugins": {"graphify@himmel": true}}\n' > "$CHECKOUT_DIR/.claude/settings.local.json"
himmel_wrote() (
    unset HIMMEL_PROVENANCE_DIR HIMMEL_PROVENANCE_IID; export HOME="$fake_home_2"
    . "$(dirname "$SCRIPT")/lib/provenance.sh"
    prov_record register plugin "$1" --unit graphify@himmel --scope user --class code --row plugins --field preexisted=false --writer test
)
himmel_wrote "$fake_home_2/.claude/settings.json"
rc=0
out=$(USERPROFILE='' HOME="$fake_home_2" HIMMEL_UPDATE_CLAUDE_BIN="$claude_ok" HERMES_HOME="$TMP/no-hermes" \
      CLAUDE_USER_SETTINGS="$fake_home_2/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" 2>&1) || rc=$?
assert_eq "clean run: rc 0" "0" "$rc"
settings_2=$(cat "$fake_home_2/.claude/settings.json")
assert_not_contains "clean run: the graphify switch himmel wrote is gone" "graphify@himmel" "$settings_2"
assert_contains "clean run: a graphify switch the install record does not know stays" "graphify@himmel" "$(cat "$CHECKOUT_DIR/.claude/settings.local.json")"
himmel_wrote "$CHECKOUT_DIR/.claude/settings.local.json"
assert_contains "clean run: a graphify of the user's own stays" "graphify@mine" "$settings_2"
assert_contains "clean run: status table header" "==> update chain status" "$out"
assert_contains "clean run: the apply step total matches the steps run" "\\[28/28\\] harness profiles (" "$out"
for id in pull marketplace jira_cli qmd_fork hermes luna_template; do
    assert_contains "clean run: table lists '$id'" "^ *$id " "$out"
done
assert_contains "clean run: pull is up-to-date (mock clone starts current)" "pull  *up-to-date" "$out"
assert_contains "clean run: marketplace updated via stub" "marketplace  *updated" "$out"
assert_contains "clean run: jira_cli skipped (no scripts/jira in mock clone)" "jira_cli  *skipped" "$out"
assert_eq "clean run: the code map's jobs are cleaned up once" "1" "$(grep -c '^retire-map-jobs ran \[\]$' <<< "$out")"
rc=0
out_r=$(USERPROFILE='' HOME="$fake_home_2" HIMMEL_UPDATE_CLAUDE_BIN="$claude_ok" HERMES_HOME="$TMP/no-hermes" \
      CLAUDE_USER_SETTINGS="$fake_home_2/.claude/settings.json" RETIRE_STUB_RC=1 \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" 2>&1) || rc=$?
assert_eq "a clean-up that fails does not fail the update" "0" "$rc"
assert_not_contains "the switch himmel wrote is gone from the checkout's own local settings" "graphify@himmel" "$(cat "$CHECKOUT_DIR/.claude/settings.local.json")"
assert_contains "and the steps after it still run" "\\[28/28\\] harness profiles (" "$out_r"
assert_contains "clean run: qmd_fork skipped (no qmd-bin.sh in mock clone)" "qmd_fork  *skipped" "$out"
assert_contains "clean run: hermes skipped (HERMES_HOME empty)" "hermes  *skipped" "$out"
assert_contains "clean run: luna_template skipped (no LUNA_VAULT_PATH)" "luna_template  *skipped" "$out"
assert_not_contains "clean run: no not-attempted items" "not-attempted" "$out"

echo "Test 2b: a program the station has but the run cannot find -> the last line names it"
fake_home_2b="$TMP/fake-home-test2b"; mkdir -p "$fake_home_2b/.codex/plugins/cache" "$fake_home_2b/.claude/plugins"
printf '{}\n' > "$fake_home_2b/.claude/plugins/installed_plugins.json"
run_2b() {
    rc=0
    out=$(USERPROFILE='' HOME="$fake_home_2b" HIMMEL_UPDATE_CLAUDE_BIN="$1" CODEX_BIN="$2" HERMES_HOME="$TMP/no-hermes" \
          CODEX_HOME="$fake_home_2b/.codex" \
          CLAUDE_USER_SETTINGS="$fake_home_2b/.claude/settings.json" CLAUDE_CONFIG_DIR="$fake_home_2b/.claude" \
          bash "$CHECKOUT_DIR/scripts/himmel-update.sh" 2>&1) || rc=$?
    last_2b=$(printf '%s\n' "$out" | tail -n 1)
}
run_2b "$TMP/no-such-claude" "$TMP/no-such-codex"
assert_eq "missing programs: rc stays 0" "0" "$rc"
assert_contains "missing programs: last line says not complete" "himmel update is NOT complete" "$last_2b"
assert_contains "missing programs: last line names Claude and why" "Claude plugins (claude CLI not on PATH)" "$last_2b"
assert_contains "missing programs: last line names Codex and why" "Codex (CODEX_BIN set but not executable)" "$last_2b"
assert_not_contains "missing programs: the run does not call itself updated" "himmel updated" "$out"
codex_ok_2b="$TMP/codex-ok-test2b"; make_claude_stub "$codex_ok_2b" 0
run_2b "$claude_ok" "$codex_ok_2b"
assert_contains "programs found: the run says updated" "himmel updated" "$out"
assert_not_contains "programs found: nothing is reported skipped" "is NOT complete" "$out"
mkdir -p "$CHECKOUT_DIR/scripts/t3" "$CHECKOUT_DIR/scripts/codex" "$CHECKOUT_DIR/.git/info"
printf '#!/bin/sh\necho %s\n' "'{\"working\":1,\"unnamed\":0,\"instances\":{\"codex\":1}}'" > "$CHECKOUT_DIR/scripts/t3/thread-list.sh"
printf '#!/bin/sh\necho "stand-in installer ran"\n' > "$CHECKOUT_DIR/scripts/codex/install-himmel-codex.sh"
printf 'scripts/t3/\nscripts/codex/\n' >> "$CHECKOUT_DIR/.git/info/exclude"
run_2b "$claude_ok" "$codex_ok_2b"
assert_contains "codex waiting: last line names Codex and why" "Codex (a session works: codex)" "$last_2b"
assert_not_contains "codex waiting: the run does not call itself updated" "himmel updated" "$out"
rm -f "$CHECKOUT_DIR/scripts/t3/thread-list.sh" "$CHECKOUT_DIR/scripts/codex/install-himmel-codex.sh"

echo "Test 2c: a second update right after the first says current, a moved source updates again"
make_mock_clone
mkdir -p "$CHECKOUT_DIR/marketplace" "$CHECKOUT_DIR/scripts/jira/src"
printf 'one\n' > "$CHECKOUT_DIR/marketplace/plugin.txt"
printf '{}\n' > "$CHECKOUT_DIR/scripts/jira/package.json"
printf 'one\n' > "$CHECKOUT_DIR/scripts/jira/src/index.ts"
printf 'scripts/jira/node_modules/\nscripts/jira/dist/\n' > "$CHECKOUT_DIR/.gitignore"
git -C "$CHECKOUT_DIR" add -A
git -C "$CHECKOUT_DIR" commit --quiet -m "marketplace and jira"
git -C "$CHECKOUT_DIR" push --quiet origin HEAD 2>/dev/null
claude_2c="$TMP/claude-2c"; make_claude_stub "$claude_2c" 0
fake_home_2c="$TMP/fake-home-test2c"; mkdir -p "$fake_home_2c" "$TMP/npm-2c"
# shellcheck disable=SC2016
printf '#!/bin/sh\nmkdir -p node_modules dist && : > dist/index.js\n' > "$TMP/npm-2c/npm"
chmod +x "$TMP/npm-2c/npm"
run_2c() {
    rc=0
    out=$(PATH="$TMP/npm-2c:$PATH" USERPROFILE='' HOME="$fake_home_2c" HIMMEL_UPDATE_CLAUDE_BIN="$claude_2c" HERMES_HOME="$TMP/no-hermes" \
          CLAUDE_USER_SETTINGS="$fake_home_2c/.claude/settings.json" CLAUDE_CONFIG_DIR="$fake_home_2c/.claude" \
          bash "$CHECKOUT_DIR/scripts/himmel-update.sh" 2>&1) || rc=$?
}
run_2c
assert_eq "first run: rc 0" "0" "$rc"
assert_contains "first run: marketplace updated" "marketplace  *updated" "$out"
assert_contains "first run: jira_cli updated" "jira_cli  *updated" "$out"
assert_eq "first run: the session history period is set" "180" "$(jq .cleanupPeriodDays "$fake_home_2c/.claude/settings.json" 2>&1)"
settings_2c=$(cksum < "$fake_home_2c/.claude/settings.json")
run_2c
assert_eq "second run: rc 0" "0" "$rc"
assert_eq "second run: the user settings stay as they are" "$settings_2c" "$(cksum < "$fake_home_2c/.claude/settings.json")"
assert_contains "second run: marketplace current" "marketplace  *current" "$out"
assert_contains "second run: jira_cli current" "jira_cli  *current" "$out"
printf 'two\n' > "$CHECKOUT_DIR/marketplace/plugin.txt"
printf 'two\n' > "$CHECKOUT_DIR/scripts/jira/src/index.ts"
git -C "$CHECKOUT_DIR" commit --quiet -am "both sources move"
git -C "$CHECKOUT_DIR" push --quiet origin HEAD 2>/dev/null
run_2c
assert_contains "moved source: marketplace updated again" "marketplace  *updated" "$out"
assert_contains "moved source: jira_cli updated again" "jira_cli  *updated" "$out"

echo "Test 3: marketplace step fails -> later items not-attempted, rc non-zero"
claude_fail="$TMP/claude-fail"; make_claude_stub "$claude_fail" 3
stale_cadence_dir="$TMP/stale-pipeline-cadence"
mkdir -p "$stale_cadence_dir"
printf '#!/usr/bin/env bash\n# himmel-cadence-runner-format: 1\n' > "$stale_cadence_dir/pipeline-harvest.sh"
fake_home_3="$TMP/fake-home-test3"; mkdir -p "$fake_home_3"
rc=0
out=$(USERPROFILE='' HOME="$fake_home_3" HIMMEL_UPDATE_CLAUDE_BIN="$claude_fail" HERMES_HOME="$TMP/no-hermes" \
      CLAUDE_USER_SETTINGS="$fake_home_3/.claude/settings.json" \
      PIPELINE_BAT_DIR="$stale_cadence_dir" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" 2>&1) || rc=$?
assert_eq "abort: rc non-zero" "1" "$rc"
assert_contains "abort: the step count still reaches its total" "\\[28/28\\] harness profiles (" "$out"
assert_contains "abort: marketplace reported failed" "marketplace  *failed" "$out"
assert_contains "abort: jira_cli not-attempted" "jira_cli  *not-attempted" "$out"
assert_contains "abort: qmd_fork not-attempted" "qmd_fork  *not-attempted" "$out"
assert_contains "abort: hermes not-attempted" "hermes  *not-attempted" "$out"
assert_contains "abort: luna_template not-attempted" "luna_template  *not-attempted" "$out"
assert_not_contains "abort: never reached step [3/6]" "\\[3/6\\]" "$out"
assert_contains "abort: advisory step (update_codex) still ran after chain failure" "codex plugin re-sync" "$out"
assert_contains "abort: advisory step (rewire_statusline) still ran after chain failure" "statusLine re-wire" "$out"
assert_contains "abort: advisory step (report_plugin_gap) still ran after chain failure" "plugin install-state" "$out"
assert_contains "abort: advisory step (reconcile_plugins) still ran after chain failure" "lean plugin-set reconcile" "$out"
assert_contains "abort: advisory step (report_cadence_stale) still ran after chain failure" "pipeline-cadence runners are STALE" "$out"

echo "Test 4: --check -> prints the status table, mutates nothing (repo or ~/.claude)"
fake_home="$TMP/fake-home-check"; mkdir -p "$fake_home"
claude_stub_check="$TMP/claude-check-stub"; make_claude_stub "$claude_stub_check" 0
before_head=$(git -C "$CHECKOUT_DIR" rev-parse HEAD)
before_status=$(git -C "$CHECKOUT_DIR" status --porcelain --ignore-submodules)
before_home=$(find "$fake_home" \( -type f -exec cksum {} \; -o -type d -print \) 2>/dev/null | sort)
rc=0
out=$(USERPROFILE='' HOME="$fake_home" HERMES_HOME="$TMP/no-hermes" \
      HIMMEL_UPDATE_LOG_DIR="$TMP/check-update-logs" \
      HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_check" \
      CLAUDE_USER_SETTINGS="$fake_home/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --check 2>&1) || rc=$?
after_head=$(git -C "$CHECKOUT_DIR" rev-parse HEAD)
after_status=$(git -C "$CHECKOUT_DIR" status --porcelain --ignore-submodules)
after_home=$(find "$fake_home" \( -type f -exec cksum {} \; -o -type d -print \) 2>/dev/null | sort)
assert_eq "check: rc 0" "0" "$rc"
assert_contains "check: status table header" "==> update chain status" "$out"
assert_contains "check: marketplace deferred" "marketplace  *skipped" "$out"
assert_eq "check: HEAD unchanged (no pull)" "$before_head" "$after_head"
assert_eq "check: full repo state unchanged (tracked + untracked)" "$before_status" "$after_status"
assert_eq "check: fake HOME unchanged (no config mutation)" "$before_home" "$after_home"

assert_contains "check: the session history period is shown" "DRY: would set cleanupPeriodDays to 180 in $fake_home/.claude/settings.json" "$out"
assert_contains "check: preview lists what a real run goes through" "==> what a real run goes through" "$out"
for part in "codex plugin re-sync of the default set" "status line wiring in Claude settings" "session history period in Claude settings" \
    "Antigravity profiles in T3" "T3 provider instances" "skill links for other agents" "disk temp cleaner" \
    "gap audit offer" "Codex hook approval check" "restart notice for running sessions" \
    "handover fleet manifest renames"; do
    assert_contains "check: preview names $part" "    - $part" "$out"
done

stray=$(awk '
    NR == FNR { if ($0 ~ /^[a-z_0-9]+\(\)/) { n = $0; sub(/\(.*/, "", n); fn[n] = 1 }; next }
    /^[a-z_0-9]+\(\) *\{.*\}[ \t]*(#.*)?$/ { next }
    /^[a-z_0-9]+\(\) *\{/ { body = 1; next }
    body { if ($0 ~ /^}/) body = 0; next }
    /^chain_rc=0$/ { run = 1; next }
    run {
        l = $0; sub(/^[ \t]+/, "", l); sub(/^if /, "", l); sub(/^! /, "", l); sub(/[ ;].*/, "", l)
        if (l in fn && l !~ /^(skipped|upd_step|upd_run_step|is_dirty_tracked|print_status_table|_note_services|gap_audit_offer_safe|check_codex_hook_trust|report_running_sessions|report_session_restart_required|report_codex_hook_trust)$/) print l
    }
' "$CHECKOUT_DIR/scripts/himmel-update.sh" "$CHECKOUT_DIR/scripts/himmel-update.sh" | tr '\n' ' ')
assert_eq "every step of the real run is in a list the preview prints" "" "$stray"

assert_not_contains "check: no shfmt line with it on PATH" "WARNING: shfmt not on PATH" "$out"
assert_not_contains "check: no timeout line with it on PATH" "WARNING: timeout not on PATH" "$out"

echo "Test 4b: --check without shfmt, timeout or gtimeout -> one line each, with the command"
farm="$TMP/no-required-tools"; mkdir -p "$farm"
old_ifs=$IFS; IFS=:
for d in $PATH; do ln -s "$d"/* "$farm/" 2>/dev/null || true; done
IFS=$old_ifs
rm -f "$farm/shfmt" "$farm/shfmt.exe" "$farm/timeout" "$farm/timeout.exe" "$farm/gtimeout"
fake_home_4b="$TMP/fake-home-4b"; mkdir -p "$fake_home_4b"
case "$(uname -s)" in
    MINGW*|MSYS*) echo "  SKIP: symlinked tools do not start here" ;;
    *)
        out=$(USERPROFILE='' HOME="$fake_home_4b" HERMES_HOME="$TMP/no-hermes" PATH="$farm" \
              HIMMEL_UPDATE_LOG_DIR="$TMP/check-4b-logs" \
              HIMMEL_UPDATE_CLAUDE_BIN="$claude_stub_check" \
              CLAUDE_USER_SETTINGS="$fake_home_4b/.claude/settings.json" \
              bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --check 2>&1) || true
        assert_contains "check: names a missing shfmt and its command" "WARNING: shfmt not on PATH — install it: .*shfmt" "$out"
        assert_contains "check: names a missing timeout and its command" "WARNING: timeout not on PATH — install it: .*coreutils" "$out"
        ;;
esac

echo "Test 5: hermes pull failure -> hermes failed, luna_template still runs, rc non-zero"
make_mock_clone
claude_ok_5="$TMP/claude-ok-test5"; make_claude_stub "$claude_ok_5" 0
bare5="$TMP/bare5/NousResearch/hermes-agent.git"
mkdir -p "$bare5"; git init --bare --quiet "$bare5"
seed5="$TMP/seed5"
git clone --quiet "$bare5" "$seed5"
git -C "$seed5" config user.email "test@test.test"; git -C "$seed5" config user.name "Test"
printf 'v1\n' > "$seed5/f.txt"; git -C "$seed5" add f.txt; git -C "$seed5" commit --quiet -m v1
defbranch5=$(git -C "$seed5" rev-parse --abbrev-ref HEAD)
git -C "$seed5" push --quiet origin "HEAD:$defbranch5"
hermes_home_5="$TMP/hermes-home-5"
git clone --quiet "$bare5" "$hermes_home_5/hermes-agent"
git -C "$hermes_home_5/hermes-agent" config user.email "test@test.test"
git -C "$hermes_home_5/hermes-agent" config user.name "Test"
printf 'local-edit\n' > "$hermes_home_5/hermes-agent/local.txt"
git -C "$hermes_home_5/hermes-agent" add local.txt
git -C "$hermes_home_5/hermes-agent" commit --quiet -m "local unpushed"
printf 'v2\n' > "$seed5/f.txt"; git -C "$seed5" add f.txt; git -C "$seed5" commit --quiet -m v2
git -C "$seed5" push --quiet origin "HEAD:$defbranch5"
fake_home_5="$TMP/fake-home-test5"; mkdir -p "$fake_home_5"
rc=0
out=$(USERPROFILE='' HOME="$fake_home_5" HIMMEL_UPDATE_CLAUDE_BIN="$claude_ok_5" HERMES_HOME="$hermes_home_5" \
      CLAUDE_USER_SETTINGS="$fake_home_5/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" 2>&1) || rc=$?
assert_eq "hermes fail: rc non-zero" "1" "$rc"
assert_contains "hermes fail: hermes reported failed" "hermes  *failed" "$out"
assert_contains "hermes fail: the luna_template step still ran" "luna_template  *skipped" "$out"
assert_contains "hermes fail: the error names hermes" "update: the hermes step failed" "$out"
assert_contains "hermes fail: advisory step (update_codex) still ran after chain failure" "codex plugin re-sync" "$out"

echo "Test 6: apply run creates \$XDG_STATE_HOME/himmel and himmel/bus at 0700, idempotently"
make_mock_clone
claude_ok_6="$TMP/claude-ok-test6"; make_claude_stub "$claude_ok_6" 0
fake_home_6="$TMP/fake-home-test6"; mkdir -p "$fake_home_6"
xdg_state_6="$TMP/xdg-parent-test6/state"
mode_of() {
    stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"
}
update_6() {
    USERPROFILE='' HOME="$fake_home_6" XDG_STATE_HOME="$xdg_state_6" HIMMEL_UPDATE_CLAUDE_BIN="$claude_ok_6" \
      HERMES_HOME="$TMP/no-hermes" CLAUDE_USER_SETTINGS="$fake_home_6/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" 2>&1
}
rc=0; out=$(update_6) || rc=$?
assert_eq "state dirs: rc 0" "0" "$rc"
assert_eq "state dirs: himmel is 0700" "700" "$(mode_of "$xdg_state_6/himmel" 700)"
assert_eq "state dirs: himmel/bus is 0700" "700" "$(mode_of "$xdg_state_6/himmel/bus" 700)"
assert_eq "state dirs: real HOME gained no .local/state" "no" "$([ -e "$fake_home_6/.local/state" ] && echo yes || echo no)"
touch "$xdg_state_6/himmel/bus/marker"
rc=0; out=$(update_6) || rc=$?
assert_eq "state dirs: second run rc 0" "0" "$rc"
assert_eq "state dirs: second run left himmel/bus content alone" "yes" "$([ -e "$xdg_state_6/himmel/bus/marker" ] && echo yes || echo no)"
assert_eq "state dirs: second run kept himmel/bus at 0700" "700" "$(mode_of "$xdg_state_6/himmel/bus" 700)"
chmod 750 "$xdg_state_6/himmel"
rc=0; out=$(update_6) || rc=$?
assert_eq "state dirs: pre-existing himmel keeps its own mode" "750" "$(mode_of "$xdg_state_6/himmel" 750)"

echo "Test 7: pull changing a hook-pinned path inside Claude -> closing restart warning (#2591)"
make_mock_clone
claude_ok_7="$TMP/claude-ok-test7"; make_claude_stub "$claude_ok_7" 0
fake_home_7="$TMP/fake-home-test7"; mkdir -p "$fake_home_7"
defbranch7=$(git -C "$CHECKOUT_DIR" rev-parse --abbrev-ref HEAD)
git -C "$CHECKOUT_DIR" push --quiet origin "HEAD:$defbranch7"
pusher7="$TMP/pusher7"
git clone --quiet "$(dirname "$CHECKOUT_DIR")/upstream.git" "$pusher7"
git -C "$pusher7" config user.email "test@test.test"; git -C "$pusher7" config user.name "Test"
push_change_7() {
    mkdir -p "$pusher7/$(dirname "$1")"
    printf '%s\n' "$RANDOM" >> "$pusher7/$1"
    git -C "$pusher7" add "$1"
    git -C "$pusher7" commit --quiet -m "change $1"
    git -C "$pusher7" push --quiet origin "HEAD:$defbranch7"
}
update_7() {
    CLAUDECODE="$1" USERPROFILE='' HOME="$fake_home_7" HIMMEL_UPDATE_CLAUDE_BIN="$claude_ok_7" \
      HERMES_HOME="$TMP/no-hermes" CLAUDE_USER_SETTINGS="$fake_home_7/.claude/settings.json" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" 2>&1
}
push_change_7 scripts/hooks/new-guard.sh
rc=0; out=$(update_7 1) || rc=$?
assert_eq "no restart warning: default-branch ff pull of a pinned .sh: rc 0" "0" "$rc"
assert_contains "no restart warning: default-branch ff pull of a pinned .sh updated" "pull  *updated" "$out"
assert_not_contains "no restart warning: default-branch ff pull lands on the anchor tip" "RESTART CLAUDE NOW" "$out"
push_change_7 docs/unpinned.md
rc=0; out=$(update_7 1) || rc=$?
assert_contains "no restart warning: unpinned-only pull still updated" "pull  *updated" "$out"
assert_not_contains "no restart warning: unpinned-only pull" "RESTART CLAUDE NOW" "$out"
push_change_7 scripts/lib/data.json
rc=0; out=$(update_7 1) || rc=$?
assert_eq "no restart warning: non-.sh file in a pinned dir: rc 0" "0" "$rc"
assert_contains "no restart warning: non-.sh file in a pinned dir still updated" "pull  *updated" "$out"
assert_not_contains "no restart warning: non-.sh file in a pinned dir" "RESTART CLAUDE NOW" "$out"
push_change_7 scripts/lib/new-lib.sh
rc=0; out=$(update_7 '') || rc=$?
assert_contains "no restart warning: outside Claude still updated" "pull  *updated" "$out"
assert_not_contains "no restart warning: outside Claude (CLAUDECODE unset)" "RESTART CLAUDE NOW" "$out"

push_change_7 scripts/hooks/channel-guard.sh
git -C "$pusher7" tag v9.9.9
git -C "$pusher7" push --quiet origin v9.9.9
push_change_7 docs/after-tag.md
rc=0; out=$(HIMMEL_UPDATE_CHANNEL=stable update_7 1) || rc=$?
assert_eq "restart warning: channel pull of a pinned .sh: rc 0" "0" "$rc"
assert_contains "restart warning: channel pull updated" "pull  *updated" "$out"
assert_contains "restart warning: channel pull printed" "RESTART CLAUDE NOW" "$out"
assert_contains "restart warning: names the changed pinned file" "(e.g. scripts/hooks/channel-guard.sh)" "$out"
assert_eq "restart warning: is the closing line" "    (re-pin refused: not the anchor tip). Exit claude and start a new session." "$(printf '%s\n' "$out" | tail -n 1)"
assert_not_contains "restart warning: no answer contradicts it" "changed no plugin check" "$out"

push_change_7 marketplace/plugins/himmel-ops/hooks/plugin-guard.sh
git -C "$pusher7" tag v9.10.0
git -C "$pusher7" push --quiet origin v9.10.0
push_change_7 docs/after-tag-2.md
rc=0; out=$(HIMMEL_UPDATE_CHANNEL=stable update_7 1) || rc=$?
assert_eq "restart warning: channel pull of a plugin hooks .sh: rc 0" "0" "$rc"
assert_contains "restart warning: channel pull of a plugin hooks .sh printed" "RESTART CLAUDE NOW" "$out"
assert_contains "restart warning: names the changed plugin hooks file" "(e.g. marketplace/plugins/himmel-ops/hooks/plugin-guard.sh)" "$out"

echo "Test 8: apply run re-raises the openai-codex SessionEnd timeout"
make_mock_clone
mkdir -p "$CHECKOUT_DIR/scripts/codex"
cp "$(dirname "$SCRIPT")/codex/bump-codex-sessionend-timeout.sh" "$CHECKOUT_DIR/scripts/codex/"
git -C "$CHECKOUT_DIR" add -A
git -C "$CHECKOUT_DIR" commit --quiet -m "add bumper"
git -C "$CHECKOUT_DIR" push --quiet origin HEAD 2>/dev/null
fake_home_8="$TMP/fake-home-test8"
hooks_8="$fake_home_8/.claude/plugins/cache/openai-codex/codex/1.0.6/hooks"
mkdir -p "$hooks_8"
printf '%s\n' '{"hooks":{"SessionEnd":[{"hooks":[{"type":"command","command":"node session-lifecycle-hook.mjs SessionEnd","timeout":5}]}]}}' > "$hooks_8/hooks.json"
claude_ok_8="$TMP/claude-ok-test8"; make_claude_stub "$claude_ok_8" 0
rc=0
out=$(USERPROFILE='' HOME="$fake_home_8" HIMMEL_UPDATE_CLAUDE_BIN="$claude_ok_8" HERMES_HOME="$TMP/no-hermes" \
      CLAUDE_USER_SETTINGS="$fake_home_8/.claude/settings.json" CLAUDE_CONFIG_DIR="$fake_home_8/.claude" \
      bash "$CHECKOUT_DIR/scripts/himmel-update.sh" 2>&1) || rc=$?
assert_eq "bump wiring: rc 0" "0" "$rc"
assert_eq "bump wiring: SessionEnd timeout raised to 30" "30" "$(jq -r '.hooks.SessionEnd[0].hooks[0].timeout' "$hooks_8/hooks.json")"

echo "Test 9: config_ui wiring — --only config_ui, a full update owing a retry, --check, the status row"
make_mock_clone
mkdir -p "$CHECKOUT_DIR/scripts/config-ui/agui-web"
printf '{}\n' > "$CHECKOUT_DIR/scripts/config-ui/agui-web/package.json"
git -C "$CHECKOUT_DIR" add -A
git -C "$CHECKOUT_DIR" commit --quiet -m "ui"
git -C "$CHECKOUT_DIR" push --quiet origin HEAD 2>/dev/null
fake_home_9="$TMP/fake-home-test9"; mkdir -p "$fake_home_9/.himmel/state"
claude_ok_9="$TMP/claude-ok-test9"; make_claude_stub "$claude_ok_9" 0
bin_9="$TMP/bin-test9"; mkdir -p "$bin_9" "$TMP/cui9"
cat > "$bin_9/bun" <<'STUB'
#!/bin/sh
printf '%s|%s\n' "$(pwd)" "$*" >> "$CUI9_CALLS"
exit 0
STUB
cat > "$bin_9/systemctl" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$CUI9_CALLS"
case "$*" in *is-active*) echo inactive; exit 3 ;; esac
exit 0
STUB
chmod +x "$bin_9/bun" "$bin_9/systemctl"
run_9() {
    : > "$TMP/cui9/calls"; rc_9=0
    out_9=$(USERPROFILE='' HOME="$fake_home_9" PATH="$bin_9:$PATH" CUI9_CALLS="$TMP/cui9/calls" \
            HIMMEL_UPDATE_CLAUDE_BIN="$claude_ok_9" HERMES_HOME="$TMP/no-hermes" \
            CLAUDE_USER_SETTINGS="$fake_home_9/.claude/settings.json" CLAUDE_CONFIG_DIR="$fake_home_9/.claude" \
            bash "$CHECKOUT_DIR/scripts/himmel-update.sh" "$@" 2>&1) || rc_9=$?
    calls_9=$(cat "$TMP/cui9/calls")
}
marker_9="$fake_home_9/.himmel/state/config-ui-rebuild-pending"

run_9 --only config_ui
assert_eq "config_ui --only: rc 0" "0" "$rc_9"
assert_contains "config_ui --only: builds the bundle in agui-web" "agui-web|run build" "$calls_9"
assert_contains "config_ui --only: the status row is printed" "config_ui  *updated" "$out_9"
assert_not_contains "config_ui --only: is not an unknown item" "unknown item" "$out_9"

: > "$marker_9"
run_9
assert_contains "config_ui full update owing a retry: builds the bundle" "agui-web|run build" "$calls_9"
assert_contains "config_ui full update owing a retry: the status row is in the table" "config_ui  *updated" "$out_9"
assert_eq "config_ui full update owing a retry: clears the marker" "no" "$([ -f "$marker_9" ] && echo yes || echo no)"

run_9
assert_not_contains "config_ui full update owing nothing: no row" "config_ui  " "$out_9"
assert_eq "config_ui full update owing nothing: bun not called" "" "$calls_9"

: > "$marker_9"
run_9 --check
assert_contains "config_ui --check owing a retry: row says what apply would do" "config_ui  *skipped  *check mode" "$out_9"
assert_eq "config_ui --check: runs nothing" "" "$calls_9"
assert_eq "config_ui --check: keeps the marker" "yes" "$([ -f "$marker_9" ] && echo yes || echo no)"

echo "Test 10: bypass_daemon wiring — --only bypass_daemon, a full update, --check, the status row"
make_mock_clone
mkdir -p "$CHECKOUT_DIR/scripts/station-ops"
cat > "$CHECKOUT_DIR/scripts/station-ops/bypass-service.sh" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$BS10_CALLS"
cat "$BS10_OUT" # read-sink-ok: a test stub reads the fixture file its suite names
exit "$(cat "$BS10_RC")" # read-sink-ok: a test stub reads the fixture file its suite names
STUB
git -C "$CHECKOUT_DIR" add -A
git -C "$CHECKOUT_DIR" commit --quiet -m "bypass-service stub"
git -C "$CHECKOUT_DIR" push --quiet origin HEAD 2>/dev/null
fake_home_10="$TMP/fake-home-test10"; mkdir -p "$fake_home_10/.himmel/state" "$TMP/bs10"
claude_ok_10="$TMP/claude-ok-test10"; make_claude_stub "$claude_ok_10" 0
run_10() {
    printf '%s\n' "$1" > "$TMP/bs10/out"; printf '%s\n' "$2" > "$TMP/bs10/rc"; shift 2
    : > "$TMP/bs10/calls"; rc_10=0
    out_10=$(USERPROFILE='' HOME="$fake_home_10" BS10_CALLS="$TMP/bs10/calls" BS10_OUT="$TMP/bs10/out" BS10_RC="$TMP/bs10/rc" \
            HIMMEL_UPDATE_CLAUDE_BIN="$claude_ok_10" HERMES_HOME="$TMP/no-hermes" \
            CLAUDE_USER_SETTINGS="$fake_home_10/.claude/settings.json" CLAUDE_CONFIG_DIR="$fake_home_10/.claude" \
            bash "$CHECKOUT_DIR/scripts/himmel-update.sh" "$@" 2>&1) || rc_10=$?
    calls_10=$(cat "$TMP/bs10/calls")
}

run_10 "restarted" 0 --only bypass_daemon
assert_eq "bypass_daemon --only: rc 0" "0" "$rc_10"
assert_eq "bypass_daemon --only: the service script is called with exactly restart-if-changed" "restart-if-changed" "$calls_10"
assert_contains "bypass_daemon --only: the status row says updated" "bypass_daemon  *updated" "$out_10"
assert_not_contains "bypass_daemon --only: is not an unknown item" "unknown item" "$out_10"

run_10 "not-enabled: bypass daemon is off, turn it on from your shell: himmelctl bypass on" 0 --only bypass_daemon
assert_eq "bypass_daemon off: the update exits 0" "0" "$rc_10"
assert_contains "bypass_daemon off: the row is skipped" "bypass_daemon  *skipped" "$out_10"
assert_contains "bypass_daemon off: names the one command" "himmelctl bypass on" "$out_10"

run_10 "deferred: a request you approved is still running" 0 --only bypass_daemon
assert_eq "RED 10860 bypass_daemon deferred: the update exits 0" "0" "$rc_10"
assert_contains "RED 10860 bypass_daemon deferred: the row is skipped with the reason" "bypass_daemon  *skipped  *a request you approved is still running" "$out_10"

run_10 "current" 0 --only bypass_daemon
assert_eq "bypass_daemon current: the update exits 0" "0" "$rc_10"
assert_not_contains "bypass_daemon current: no row" "bypass_daemon  " "$out_10"

run_10 "failed: restart did not load the new code" 1 --only bypass_daemon
assert_eq "bypass_daemon failed: --only exits 1" "1" "$rc_10"
assert_contains "bypass_daemon failed: the row says failed" "bypass_daemon  *failed" "$out_10"

run_10 "restarted" 1 --only bypass_daemon
assert_eq "bypass_daemon: a success word with a non-zero exit exits 1" "1" "$rc_10"
assert_contains "bypass_daemon: a success word with a non-zero exit is a failure" "bypass_daemon  *failed" "$out_10"

run_10 "restarted" 0
assert_eq "bypass_daemon full update: the update exits 0" "0" "$rc_10"
assert_eq "bypass_daemon full update: the service script is called with exactly restart-if-changed" "restart-if-changed" "$calls_10"
assert_contains "bypass_daemon full update: the row is in the table" "bypass_daemon  *updated" "$out_10"

run_10 "would restart" 0 --check
assert_eq "bypass_daemon --check: the check exits 0" "0" "$rc_10"
assert_eq "bypass_daemon --check: the service script is called with exactly restart-if-changed --check" "restart-if-changed --check" "$calls_10"
assert_contains "bypass_daemon --check: the row says what apply would do" "bypass_daemon  *skipped  *check mode" "$out_10"

echo "Test 11: luna_mcp — rebuild + try-restart on a luna-mcp change, nothing otherwise, no-unit skip, failed build never restarts"
make_mock_clone
mkdir -p "$CHECKOUT_DIR/marketplace/plugins/luna-mcp/src"
printf '{}\n' > "$CHECKOUT_DIR/marketplace/plugins/luna-mcp/package.json"
printf 'export {};\n' > "$CHECKOUT_DIR/marketplace/plugins/luna-mcp/src/server.ts"
git -C "$CHECKOUT_DIR" add -A
git -C "$CHECKOUT_DIR" commit --quiet -m "luna-mcp"
defbranch11=$(git -C "$CHECKOUT_DIR" rev-parse --abbrev-ref HEAD)
git -C "$CHECKOUT_DIR" push --quiet origin "HEAD:$defbranch11"
pusher11="$TMP/pusher11"
git clone --quiet "$(dirname "$CHECKOUT_DIR")/upstream.git" "$pusher11"
git -C "$pusher11" config user.email "test@test.test"; git -C "$pusher11" config user.name "Test"
push_change_11() {
    mkdir -p "$pusher11/$(dirname "$1")"
    printf '%s\n' "$RANDOM" >> "$pusher11/$1"
    git -C "$pusher11" add "$1"
    git -C "$pusher11" commit --quiet -m "change $1"
    git -C "$pusher11" push --quiet origin "HEAD:$defbranch11"
}
fake_home_11="$TMP/fake-home-test11"; mkdir -p "$fake_home_11/.himmel/state" "$TMP/lm11"
mkdir -p "$fake_home_11/.local/share/himmel"
ln -s "$CHECKOUT_DIR/marketplace/plugins/luna-mcp" "$fake_home_11/.local/share/himmel/luna-mcp"
claude_ok_11="$TMP/claude-ok-test11"; make_claude_stub "$claude_ok_11" 0
bin_11="$TMP/bin-test11"; mkdir -p "$bin_11"
cat > "$bin_11/npm" <<'STUB'
#!/bin/sh
printf 'npm %s|%s\n' "$(pwd)" "$*" >> "$LM11_CALLS"
case "$(pwd)|$*" in */luna-mcp\|run\ build*) exit "$LM11_NPM_RC" ;; esac
exit 0
STUB
cat > "$bin_11/systemctl" <<'STUB'
#!/bin/sh
printf 'systemctl %s\n' "$*" >> "$LM11_CALLS"
case "$*" in *"cat luna-mcp.service"*) [ "$LM11_UNIT" = yes ] && exit 0; exit 1 ;; esac
case "$*" in *is-active*) echo inactive; exit 3 ;; esac
exit 0
STUB
chmod +x "$bin_11/npm" "$bin_11/systemctl"
run_11() {
    : > "$TMP/lm11/calls"; rc_11=0
    out_11=$(USERPROFILE='' HOME="$fake_home_11" PATH="$bin_11:$PATH" LM11_CALLS="$TMP/lm11/calls" \
            LM11_UNIT="$1" LM11_NPM_RC="$2" \
            HIMMEL_UPDATE_CLAUDE_BIN="$claude_ok_11" HERMES_HOME="$TMP/no-hermes" \
            CLAUDE_USER_SETTINGS="$fake_home_11/.claude/settings.json" CLAUDE_CONFIG_DIR="$fake_home_11/.claude" \
            bash "$CHECKOUT_DIR/scripts/himmel-update.sh" 2>&1) || rc_11=$?
    calls_11=$(grep 'luna-mcp' "$TMP/lm11/calls" || true)
}

push_change_11 marketplace/plugins/luna-mcp/src/server.ts
run_11 yes 0
assert_eq "luna_mcp src change: rc 0" "0" "$rc_11"
assert_contains "luna_mcp src change: builds in luna-mcp" "luna-mcp|run build" "$calls_11"
assert_contains "luna_mcp src change: try-restarts the unit" "systemctl --user try-restart luna-mcp.service" "$calls_11"
assert_not_contains "luna_mcp src change: never a plain restart" "systemctl --user restart luna-mcp" "$calls_11"
assert_not_contains "luna_mcp src change: never a plain start" "systemctl --user start luna-mcp" "$calls_11"
assert_contains "luna_mcp src change: the status row says updated" "luna_mcp  *updated" "$out_11"

push_change_11 marketplace/plugins/luna-mcp/package-lock.json
run_11 yes 0
assert_contains "luna_mcp lockfile change: builds" "luna-mcp|run build" "$calls_11"
assert_contains "luna_mcp lockfile change: try-restarts" "try-restart luna-mcp.service" "$calls_11"

push_change_11 marketplace/plugins/luna-mcp/tsconfig.json
run_11 yes 0
assert_contains "luna_mcp tsconfig change: builds" "luna-mcp|run build" "$calls_11"

push_change_11 marketplace/plugins/luna-mcp/.claude-plugin/plugin.json
run_11 yes 0
assert_contains "luna_mcp manifest change alone: builds" "luna-mcp|run build" "$calls_11"
assert_contains "luna_mcp manifest change alone: try-restarts" "try-restart luna-mcp.service" "$calls_11"

push_change_11 marketplace/plugins/luna-mcp/README.md
run_11 yes 0
assert_eq "luna_mcp README-only change: runs neither build nor restart" "" "$calls_11"
assert_contains "luna_mcp README-only change: the pull landed" "pull  *updated" "$out_11"
assert_not_contains "luna_mcp README-only change: no row" "luna_mcp  " "$out_11"

push_change_11 docs/unrelated.md
run_11 yes 0
assert_eq "luna_mcp negative control (no luna-mcp change): runs neither build nor restart" "" "$calls_11"
assert_contains "luna_mcp negative control: the pull landed" "pull  *updated" "$out_11"
assert_not_contains "luna_mcp negative control: no row" "luna_mcp  " "$out_11"

push_change_11 marketplace/plugins/luna-mcp/src/server.ts
run_11 no 0
assert_eq "luna_mcp no unit: rc 0" "0" "$rc_11"
assert_contains "luna_mcp no unit: prints a skip line" "luna_mcp  *skipped  *luna-mcp.service is not installed" "$out_11"
assert_not_contains "luna_mcp no unit: does not build" "run build" "$calls_11"
assert_not_contains "luna_mcp no unit: does not restart" "try-restart" "$calls_11"

push_change_11 marketplace/plugins/luna-mcp/src/server.ts
run_11 yes 1
assert_eq "luna_mcp failed build: the update still exits 0 (advisory step)" "0" "$rc_11"
assert_contains "luna_mcp failed build: the build ran" "luna-mcp|run build" "$calls_11"
assert_not_contains "luna_mcp failed build: never restarts" "try-restart" "$calls_11"
assert_contains "luna_mcp failed build: the row says failed" "luna_mcp  *failed  *build failed" "$out_11"

push_change_11 marketplace/plugins/luna-mcp/src/server.ts
: > "$TMP/lm11/calls"; rc_11=0
out_11=$(USERPROFILE='' HOME="$fake_home_11" PATH="$bin_11:$PATH" LM11_CALLS="$TMP/lm11/calls" LM11_UNIT=yes LM11_NPM_RC=0 \
        HIMMEL_UPDATE_CLAUDE_BIN="$claude_ok_11" HERMES_HOME="$TMP/no-hermes" \
        CLAUDE_USER_SETTINGS="$fake_home_11/.claude/settings.json" CLAUDE_CONFIG_DIR="$fake_home_11/.claude" \
        bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --skip luna_mcp,codex 2>&1) || rc_11=$?
assert_eq "--skip luna_mcp,codex: rc 0" "0" "$rc_11"
assert_contains "--skip luna_mcp,codex: the pull landed" "pull  *updated" "$out_11"
assert_eq "--skip luna_mcp: neither build nor restart" "" "$(grep 'luna-mcp' "$TMP/lm11/calls" || true)"
assert_contains "--skip luna_mcp: the row says left out" "luna_mcp  *left out" "$out_11"
assert_not_contains "--skip codex: the Codex step does not start" "codex plugin re-sync" "$out_11"
assert_contains "--skip codex: the row says left out" "codex  *left out" "$out_11"

rm "$fake_home_11/.local/share/himmel/luna-mcp"
mkdir -p "$TMP/elsewhere-11" && ln -s "$TMP/elsewhere-11" "$fake_home_11/.local/share/himmel/luna-mcp"
push_change_11 marketplace/plugins/luna-mcp/src/server.ts
run_11 yes 0
assert_eq "luna_mcp unit serves another checkout: rc 0" "0" "$rc_11"
assert_contains "luna_mcp unit serves another checkout: skip row" "luna_mcp  *skipped  .*not this checkout" "$out_11"
assert_not_contains "luna_mcp unit serves another checkout: does not build" "run build" "$calls_11"
assert_not_contains "luna_mcp unit serves another checkout: does not restart" "try-restart" "$calls_11"

echo "Test 12: statechart renderer — --only statechart installs Pele when absent, --check reports drift and installs nothing, a matching install is current"
make_mock_clone
mkdir -p "$CHECKOUT_DIR/site"
printf '{\n  "devDependencies": {\n    "pele": "1.13.0"\n  }\n}\n' > "$CHECKOUT_DIR/site/package.json"
printf '{}\n' > "$CHECKOUT_DIR/site/package-lock.json"
cp "$(dirname "$SCRIPT")/lib/statechart-renderer.sh" "$CHECKOUT_DIR/scripts/lib/statechart-renderer.sh"
fake_home_12="$TMP/fake-home-test12"; mkdir -p "$fake_home_12/.himmel/state"
claude_ok_12="$TMP/claude-ok-test12"; make_claude_stub "$claude_ok_12" 0
bin_12="$TMP/bin-test12"; mkdir -p "$bin_12" "$TMP/sc12"
cat > "$bin_12/npm" <<'STUB'
#!/bin/sh
case "$1" in --version|view|root) exit 0 ;; esac
printf '%s\n' "$*" >> "$SC12_CALLS"
if [ "${NODE_ENV:-}" = production ]; then
    case " $* " in *" --include=dev "*) ;; *) exit 0 ;; esac
fi
prefix=""
while [ $# -gt 0 ]; do [ "$1" = "--prefix" ] && prefix="$2"; shift; done
mkdir -p "$prefix/node_modules/pele/dist"
echo 'export function render() {}' > "$prefix/node_modules/pele/dist/pele.js"
printf '{\n  "name": "pele",\n  "version": "1.13.0"\n}\n' > "$prefix/node_modules/pele/package.json"
exit 0
STUB
chmod +x "$bin_12/npm"
run_12() {
    : > "$TMP/sc12/calls"; rc_12=0
    out_12=$(USERPROFILE='' HOME="$fake_home_12" PATH="$bin_12:$PATH" SC12_CALLS="$TMP/sc12/calls" \
            HIMMEL_UPDATE_CLAUDE_BIN="$claude_ok_12" HERMES_HOME="$TMP/no-hermes" \
            CLAUDE_USER_SETTINGS="$fake_home_12/.claude/settings.json" CLAUDE_CONFIG_DIR="$fake_home_12/.claude" \
            bash "$CHECKOUT_DIR/scripts/himmel-update.sh" "$@" 2>&1) || rc_12=$?
    calls_12=$(cat "$TMP/sc12/calls")
}

run_12 --check
assert_contains "statechart --check: reports drift when Pele is absent" "statechart  *drift  *Pele not installed" "$out_12"
assert_eq "statechart --check: installs nothing" "" "$calls_12"

NODE_ENV=production run_12 --only statechart
assert_eq "statechart --only: rc 0" "0" "$rc_12"
assert_contains "statechart --only: includes dev dependencies in production" "ci --ignore-scripts --include=dev" "$calls_12"
assert_contains "statechart --only: the status row says updated" "statechart  *updated  *Pele 1.13.0" "$out_12"

run_12 --only statechart
assert_contains "statechart --only on a matching install: current" "statechart  *current" "$out_12"
assert_eq "statechart --only on a matching install: no npm call" "" "$calls_12"

echo "Test 12b: the end of a run says what an open session needs"
make_mock_clone
home_13="$TMP/fake-home-test13"; cfg_13="$home_13/.claude"; mp_13="$TMP/mp13"
mkdir -p "$cfg_13/plugins" "$mp_13/.claude-plugin" "$mp_13/p/hooks"
printf '{"plugins":[{"name":"p","source":"./p"}]}\n' > "$mp_13/.claude-plugin/marketplace.json"
printf '{"local":{"source":{"source":"directory","path":"%s"},"installLocation":"%s"}}\n' "$mp_13" "$mp_13" > "$cfg_13/plugins/known_marketplaces.json"
printf '{"version":2,"plugins":{"p@local":[{"scope":"user","installPath":"%s"}]}}\n' "$mp_13/p" > "$cfg_13/plugins/installed_plugins.json"
table_13='{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"one"}]}]}}'
claude_13="$TMP/claude-test13"
cat > "$claude_13" <<'EOF'
#!/bin/sh
here="$(dirname "$0")"
[ "${1:-}" != --version ] || { cat "$here/version13"; exit 0; }
[ ! -f "$here/during13" ] || sh "$here/during13"
exit 0
EOF
chmod +x "$claude_13"
run_13() {
    printf '%s\n' "${version_13-2.1.357 (Claude Code)}" > "$TMP/version13"
    printf '%s\n' "$table_13" > "$mp_13/p/hooks/hooks.json"
    printf '{"version":2,"plugins":{"p@local":[{"scope":"user","installPath":"%s"}]}}\n' "$mp_13/p" > "$cfg_13/plugins/installed_plugins.json"
    printf '%s\n' "$1" > "$TMP/during13"
    rc_13=0
    out=$(USERPROFILE='' HOME="$home_13" HIMMEL_UPDATE_CLAUDE_BIN="$claude_13" HERMES_HOME="$TMP/no-hermes" \
          HIMMEL_UPDATE_VERBOSE=0 CLAUDE_USER_SETTINGS="$cfg_13/settings.json" CLAUDE_CONFIG_DIR="$cfg_13" \
          bash "$CHECKOUT_DIR/scripts/himmel-update.sh" 2>&1) || rc_13=$?
}
run_13 ':'
assert_eq "the update of this test exits 0" "0" "$rc_13"
assert_contains "nothing changed: the line says what was compared" "this update changed no plugin check and no Claude Code version" "$out"
assert_contains "nothing changed: the line names what was not compared" "changed skills, commands and MCP servers need a reload or a new session" "$out"
assert_not_contains "nothing changed: no plugin is named" "these need a reload" "$out"
run_13 "printf '%s\n' '{\"hooks\":{\"PreToolUse\":[{\"matcher\":\"Bash\",\"hooks\":[{\"type\":\"command\",\"command\":\"one\"},{\"type\":\"command\",\"command\":\"two\"}]}]}}' > '$mp_13/p/hooks/hooks.json'"
assert_contains "a new plugin entry: the plugin is named for a reload" "need a reload or a new session: reload: p@local" "$out"
run_13 "printf '2.1.358 (Claude Code)\n' > '$TMP/version13'"
assert_contains "a new Claude Code: both versions are named" "new session: Claude Code 2.1.357 -> 2.1.358" "$out"
run_13 "printf '%s\n' '{\"hooks\":{\"PreToolUse\":[{\"matcher\":\"Bash\",\"hooks\":[{\"type\":\"command\",\"command\":\"one\\nzz-second-line\"}]}]}}' > '$mp_13/p/hooks/hooks.json'"
assert_contains "a command with a line break: the plugin is named" "reload: p@local" "$out"
assert_not_contains "a command with a line break: no part of it is printed" "zz-second-line" "$out"
mkdir -p "$TMP/q13"
run_13 "printf '{\"version\":2,\"plugins\":{\"p@local\":[{\"scope\":\"user\",\"installPath\":\"%s\"}],\"q@local\":[{\"scope\":\"user\",\"installPath\":\"%s\"}]}}\n' '$mp_13/p' '$TMP/q13' > '$cfg_13/plugins/installed_plugins.json'"
assert_contains "a new plugin without hooks: it is named" "reload: q@local" "$out"
version_13='' run_13 ':'
assert_contains "no Claude Code version: it is said, not passed over" "Claude Code's version could not be read" "$out"

if [ "$(uname -s)" = Linux ]; then
echo "Test 13: cgroup_watch — a running watcher whose code changed after it started is restarted once, any other is left alone"
make_mock_clone
mkdir -p "$CHECKOUT_DIR/scripts/station-ops" "$CHECKOUT_DIR/scripts/himmelctl/lib" "$CHECKOUT_DIR/scripts/config-ui/agui"
fleet_13="$CHECKOUT_DIR/scripts/config-ui/agui/fleet.ts"; printf 'fleet\n' > "$fleet_13"
shared_13=("$CHECKOUT_DIR/scripts/himmelctl/lib/cgroup.js" "$CHECKOUT_DIR/scripts/config-ui/station-pressure.ts" "$CHECKOUT_DIR/scripts/config-ui/token-file.ts")
for f in "${shared_13[@]}"; do printf 'shared\n' > "$f"; done
warden_13="$CHECKOUT_DIR/scripts/station-ops/cgroup-warden.ts"; sampler_13="$CHECKOUT_DIR/scripts/station-ops/cgroup-sampler.ts"
printf 'warden\n' > "$warden_13"; printf 'sampler\n' > "$sampler_13"
git -C "$CHECKOUT_DIR" add -A
git -C "$CHECKOUT_DIR" commit --quiet -m "cgroup scripts"
git -C "$CHECKOUT_DIR" push --quiet origin HEAD 2>/dev/null
touch -t 202001010000 "$warden_13" "$sampler_13" "$fleet_13" "${shared_13[@]}"
fake_home_13="$TMP/fake-home-test13"; mkdir -p "$fake_home_13/.himmel/state" "$TMP/cw13"
claude_ok_13="$TMP/claude-ok-test13"; make_claude_stub "$claude_ok_13" 0
bin_13="$TMP/bin-test13"; mkdir -p "$bin_13"
user_units_13="$fake_home_13/.config/systemd/user"; mkdir -p "$user_units_13"
real_git_13=$(command -v git)
cat > "$bin_13/git" <<'STUB'
#!/bin/sh
case "$*" in *--absolute-git-dir*|*--git-common-dir*) [ ! -f "$CW13/git-error" ] || exit 128 ;; esac
exec "$REAL_GIT" "$@"
STUB
chmod +x "$bin_13/git"
cat > "$bin_13/busctl" <<'STUB'
#!/bin/sh
case "$4" in
    /org/freedesktop/systemd1/unit/himmel_2dcgroup_2dwarden_2eservice) u=warden ;;
    /org/freedesktop/systemd1/unit/himmel_2dcgroup_2dsampler_2eservice) u=sampler ;;
    *) exit 64 ;;
esac
[ "$5 $6" = 'org.freedesktop.systemd1.Service ExecMainStartTimestamp' ] || exit 64
cat "$CW13/himmel-cgroup-$u.service.start"
STUB
chmod +x "$bin_13/busctl"
cat > "$bin_13/systemctl" <<'STUB'
#!/bin/sh
[ ! -f "$CW13/bus-error" ] || exit 1
case "$*" in
    "--user is-active himmel-cgroup-"*) cat "$CW13/$3.state" 2>/dev/null || { echo inactive; exit 3; }; grep -qx active "$CW13/$3.state" ;;
    "--user show himmel-cgroup-"*" -p ExecStart --value") cat "$CW13/$3.command" ;;
    "--user try-restart himmel-cgroup-"*)
        printf '%s\n' "$3" >> "$CW13/calls"
        printf 't %s\n' "$(date +%s%6N)" > "$CW13/$3.start"
        [ ! -f "$CW13/crash" ] || echo activating > "$CW13/$3.state" ;;
    *himmel-cgroup-*) echo "stub: unexpected call: $*" >> "$CW13/calls"; exit 64 ;;
    *) echo inactive; exit 3 ;;
esac
STUB
chmod +x "$bin_13/systemctl"
units_13() {
    local u
    for u in warden sampler; do
        printf 'ExecStart=/usr/bin/env bun %s/scripts/station-ops/cgroup-%s.ts\n' "$CHECKOUT_DIR" "$u" > "$user_units_13/himmel-cgroup-$u.service"
        printf 'active\n' > "$TMP/cw13/himmel-cgroup-$u.service.state"
        printf 't 1700000000000000\n' > "$TMP/cw13/himmel-cgroup-$u.service.start"
        printf '{ path=/usr/bin/env ; argv[]=/usr/bin/env bun %s/scripts/station-ops/cgroup-%s.ts ; ignore_errors=no ; }\n' "$CHECKOUT_DIR" "$u" > "$TMP/cw13/himmel-cgroup-$u.service.command"
    done
}
run_13() {
    : > "$TMP/cw13/calls"; rc_13=0
    out_13=$(USERPROFILE='' HOME="$fake_home_13" XDG_CONFIG_HOME="$fake_home_13/.config" REAL_GIT="$real_git_13" PATH="$bin_13:$PATH" CW13="$TMP/cw13" HIMMEL_CGROUP_CONFIRM_SECS=0 \
            HIMMEL_UPDATE_CLAUDE_BIN="$claude_ok_13" HERMES_HOME="$TMP/no-hermes" \
            CLAUDE_USER_SETTINGS="$fake_home_13/.claude/settings.json" CLAUDE_CONFIG_DIR="$fake_home_13/.claude" \
            bash "$CHECKOUT_DIR/scripts/himmel-update.sh" "$@" 2>&1) || rc_13=$?
    calls_13=$(cat "$TMP/cw13/calls")
}

units_13
run_13 --only cgroup_watch
assert_eq "cgroup_watch, scripts older than the start: rc 0" "0" "$rc_13"
assert_eq "cgroup_watch, scripts older than the start: nothing restarted" "" "$calls_13"
assert_not_contains "cgroup_watch, scripts older than the start: no row" "cgroup_watch  " "$out_13"

touch -t 202401010000 "$warden_13"
run_13 --check
assert_eq "cgroup_watch --check: restarts nothing" "" "$calls_13"
assert_contains "cgroup_watch --check: the row says what apply would do" "cgroup_watch  *skipped  *check mode.*himmel-cgroup-warden.service" "$out_13"
run_13 --only cgroup_watch
assert_eq "cgroup_watch, one script changed: rc 0" "0" "$rc_13"
assert_eq "cgroup_watch, one script changed: only its unit is restarted, once" "himmel-cgroup-warden.service" "$calls_13"
assert_contains "cgroup_watch, one script changed: the row says updated" "cgroup_watch  *updated" "$out_13"
run_13 --only cgroup_watch
assert_eq "cgroup_watch, the next update: rc 0" "0" "$rc_13"
assert_eq "cgroup_watch, the next update: nothing restarted again" "" "$calls_13"

printf 't %s\n' "$(date -r "$warden_13" +%s%6N)" > "$TMP/cw13/himmel-cgroup-warden.service.start"
run_13 --only cgroup_watch
assert_eq "cgroup_watch, same second: rc 0" "0" "$rc_13"
assert_eq "cgroup_watch, same second: no duplicate restart" "" "$calls_13"

units_13
for fault in git-error bus-error; do
    : > "$TMP/cw13/$fault"
    run_13 --only cgroup_watch
    assert_eq "cgroup_watch, $fault: rc 1" "1" "$rc_13"
    assert_contains "cgroup_watch, $fault: failed row" "cgroup_watch  *failed" "$out_13"
    assert_eq "cgroup_watch, $fault: nothing restarted" "" "$calls_13"
    rm -f "$TMP/cw13/$fault"
done
printf 'ExecStart=/usr/bin/env bun /other/scripts/station-ops/cgroup-warden.ts\n' > "$user_units_13/himmel-cgroup-warden.service"
run_13 --only cgroup_watch
assert_eq "cgroup_watch, unit from another checkout: rc 0" "0" "$rc_13"
assert_eq "cgroup_watch, unit from another checkout: nothing restarted" "" "$calls_13"

for f in "${shared_13[@]}"; do
    units_13
    touch -t 202401010000 "$f"
    run_13 --only cgroup_watch
    assert_eq "cgroup_watch, ${f##*/} changed: both units load it and are restarted once" "himmel-cgroup-warden.service himmel-cgroup-sampler.service" "$(printf '%s' "$calls_13" | tr '\n' ' ')"
    touch -t 202001010000 "$f"
done
units_13
touch -t 202001010000 "$warden_13"; touch -t 202401010000 "$fleet_13"
run_13 --only cgroup_watch
assert_eq "cgroup_watch, fleet.ts changed: only the warden loads it and is restarted" "himmel-cgroup-warden.service" "$calls_13"
touch -t 202001010000 "$fleet_13"; touch -t 202401010000 "$warden_13"
loads_13=$(cd "$(dirname "$SCRIPT")/station-ops" && sed -n 's/^import .* from "\(\.[^"]*\)";$/\1/p' cgroup-warden.ts cgroup-sampler.ts ../config-ui/station-pressure.ts ../config-ui/token-file.ts | sed 's|^\./||; s|\.js$||' | LC_ALL=C sort -u | tr '\n' ' ')
assert_eq "cgroup_watch: the two scripts load no file that the step does not know" "../config-ui/agui/fleet ../config-ui/station-pressure ../config-ui/token-file ../himmelctl/lib/cgroup cgroup-sampler " "$loads_13"

units_13
printf 't 1700000000000001\n' > "$TMP/cw13/himmel-cgroup-warden.service.start"
touch -d '@1700000000.500000' "$warden_13"
run_13 --only cgroup_watch
assert_eq "cgroup_watch, edit later in the start second: rc 0" "0" "$rc_13"
assert_eq "cgroup_watch, edit later in the start second: restart" "himmel-cgroup-warden.service" "$calls_13"
touch -t 202401010000 "$warden_13"
units_13
echo '{ path=/usr/bin/env ; argv[]=/usr/bin/env bun /other/scripts/station-ops/cgroup-warden.ts ; }' > "$TMP/cw13/himmel-cgroup-warden.service.command"
run_13 --only cgroup_watch
assert_eq "cgroup_watch, a drop-in points elsewhere: rc 0" "0" "$rc_13"
assert_eq "cgroup_watch, a drop-in points elsewhere: no restart" "" "$calls_13"

units_13
linked_13="$TMP/linked-test13"
git -C "$CHECKOUT_DIR" worktree add --quiet -b linked-13 --track "$linked_13" "origin/$(git -C "$CHECKOUT_DIR" branch --show-current)"
main_13="$CHECKOUT_DIR"; CHECKOUT_DIR="$linked_13"
units_13
run_13 --check
assert_contains "cgroup_watch --check in a linked worktree: the check itself ran" "update chain status" "$out_13"
assert_not_contains "cgroup_watch --check in a linked worktree: no row, it would restart nothing" "cgroup_watch  " "$out_13"
run_13 --only cgroup_watch
assert_eq "cgroup_watch in a linked worktree: rc 0" "0" "$rc_13"
assert_eq "cgroup_watch in a linked worktree: no restart" "" "$calls_13"
CHECKOUT_DIR="$main_13"

units_13
touch -t 202401010000 "$sampler_13"
run_13
assert_eq "cgroup_watch full update: rc 0" "0" "$rc_13"
assert_eq "cgroup_watch full update, both scripts changed: each unit restarted once" "himmel-cgroup-warden.service himmel-cgroup-sampler.service" "$(printf '%s' "$calls_13" | tr '\n' ' ')"
assert_contains "cgroup_watch full update: the row is in the table" "cgroup_watch  *updated" "$out_13"

rm -f "$TMP/cw13"/himmel-cgroup-*
run_13 --only cgroup_watch
assert_eq "cgroup_watch, stopped units: rc 0" "0" "$rc_13"
assert_eq "cgroup_watch, stopped units: no restart" "" "$calls_13"
rm -f "$user_units_13"/himmel-cgroup-*.service
run_13 --only cgroup_watch
assert_eq "cgroup_watch, units not installed: rc 0" "0" "$rc_13"
assert_eq "cgroup_watch, units not installed: nothing restarted" "" "$calls_13"
assert_not_contains "cgroup_watch, units not installed: no row" "cgroup_watch  " "$out_13"

units_13
: > "$TMP/cw13/crash"
run_13 --only cgroup_watch
assert_eq "cgroup_watch, a watcher that does not come back: rc 1" "1" "$rc_13"
assert_contains "cgroup_watch, a watcher that does not come back: the row says failed" "cgroup_watch  *failed  *himmel-cgroup-warden.service (not active" "$out_13"
echo failed > "$TMP/cw13/himmel-cgroup-warden.service.state"
run_13 --only cgroup_watch
assert_eq "cgroup_watch, healing a failed watcher: keeps the failure" "1" "$rc_13"
assert_contains "cgroup_watch, failed service named" "himmel-cgroup-warden.service (not active: failed)" "$out_13"
assert_eq "cgroup_watch, healing does not start a failed service" "" "$calls_13"
else
    echo "Test 13: cgroup_watch — skipped (Linux only)"
fi

echo
echo "RESULTS: $pass passed, $fail failed"
[ "$fail" -eq 0 ] || exit 1
exit 0
