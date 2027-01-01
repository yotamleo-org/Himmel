#!/usr/bin/env bash
# test-adopt-guard-optin.sh — himmel-guard is recommended but off by default (RL1):
# --with-guard-plugin enables it only in the project's settings.local.json, a user's
# "false" survives re-runs; the wizard derives --with-qmd/--with-jira for operator only.

# shellcheck disable=SC2154 # the fixture, sourced below, assigns work/adopt/pchome and the rest
set -uo pipefail
trap 'exit $?' ERR

repo_root=$(git rev-parse --show-toplevel)
# shellcheck source=_hermetic-home.sh
# shellcheck disable=SC1091
. "$repo_root/scripts/himmelctl/test/_hermetic-home.sh"
# shellcheck source=../../lib/adopt-test-fixture.sh
# shellcheck disable=SC1091
. "$repo_root/scripts/lib/adopt-test-fixture.sh"

guard_key='.enabledPlugins["himmel-guard@himmel"]'
local_guard() { jq -r "$guard_key"' | if . == null then "ABSENT" else tostring end' "$1/.claude/settings.local.json" 2>/dev/null || echo NOFILE; }
user_snapshot() {
  local h="$1" f
  for f in "$h/.claude/settings.json" "$CLAUDE_CONFIG_DIR/settings.json"; do
    if [ -f "$f" ]; then printf '%s\n' "$f"; cat "$f"; else printf '%s absent\n' "$f"; fi
  done
}
g_adopt() {
  local h="$1" t="$2"; shift 2
  PATH="$work/bin:$native_free_path" HOME="$h" bash "$adopt" --profile core --scope project --target "$t" "$@" 2>&1
}

gh_home="$work/guard-home"; mkdir -p "$gh_home"
gt="$work/guard-default"; mkdir -p "$gt"; HOME="$gh_home" git -C "$gt" init -q
out=$(g_adopt "$gh_home" "$gt") || fail "default: adopt exited non-zero: $out"
[ "$(local_guard "$gt")" != "true" ] || fail "default: himmel-guard enabled without --with-guard-plugin"
[ "$(jq -r "$guard_key"' // "ABSENT"' "$gt/.claude/settings.json")" != "true" ] \
  || fail "default: himmel-guard enabled in the shared settings.json"
grepq "$(cat "$work/plugins-installed")" -F 'himmel-guard@himmel' && fail "default: himmel-guard was installed"
echo "ok: a default install leaves himmel-guard disabled"

before=$(user_snapshot "$gh_home")
out=$(g_adopt "$gh_home" "$gt" --with-guard-plugin) || fail "flag: adopt exited non-zero: $out"
[ "$(local_guard "$gt")" = "true" ] || fail "flag: himmel-guard not enabled in settings.local.json: $out"
[ "$(jq -r "$guard_key"' // "ABSENT"' "$gt/.claude/settings.json")" != "true" ] \
  || fail "flag: himmel-guard written to the shared settings.json"
[ "$(user_snapshot "$gh_home")" = "$before" ] || fail "flag: the user-scope settings.json changed"
grepq "$(cat "$work/plugins-installed")" -F -x 'himmel-guard@himmel' \
  || fail "flag: himmel-guard marked enabled but never installed"
echo "ok: --with-guard-plugin installs it and enables it at project-local scope; user settings unchanged"

jq "$guard_key"' = false' "$gt/.claude/settings.local.json" > "$work/g.json" && mv "$work/g.json" "$gt/.claude/settings.local.json"
out=$(g_adopt "$gh_home" "$gt") || fail "re-run: adopt exited non-zero: $out"
[ "$(local_guard "$gt")" = "false" ] || fail "re-run: a user-disabled himmel-guard was switched back on (got $(local_guard "$gt")): $(cat "$gt/.claude/settings.local.json")"
out=$(g_adopt "$gh_home" "$gt" --with-guard-plugin) || fail "re-run flag: adopt exited non-zero: $out"
[ "$(local_guard "$gt")" = "false" ] || fail "re-run flag: a user-disabled himmel-guard was switched back on"
grepq "$out" -F 'himmel-guard: left disabled' || fail "re-run flag: no left-disabled note: $out"
echo "ok: re-running the install leaves a user-disabled himmel-guard disabled"

rc=0
out=$(PATH="$work/bin:$native_free_path" HOME="$gh_home" bash "$adopt" --profile core --scope user \
  --target "$work/ign-guard" --with-guard-plugin 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "user scope: --with-guard-plugin should be a usage error (rc=$rc): $out"
echo "ok: --with-guard-plugin is refused outside project scope"

pt="$gh_home/guard-prov"; pt_ledger="$gh_home/prov"; mkdir -p "$pt"; HOME="$gh_home" git -C "$pt" init -q
out=$(HIMMEL_PROVENANCE_DIR="$pt_ledger" g_adopt "$gh_home" "$pt" --with-guard-plugin) || fail "provenance: adopt exited non-zero: $out"
jq -es --arg p "$(cd -P "$pt" && pwd)/.claude/settings.local.json" \
  'any(.[]; .path == $p and .kind == "json-key" and .unit == "/enabledPlugins/himmel-guard@himmel"
     and .manifest_row == "project-settings" and .pre.state == "absent")' \
  "$pt_ledger/provenance.jsonl" >/dev/null || fail "provenance: no json-key record for /enabledPlugins/himmel-guard@himmel"
out=$(cd "$pt" && PATH="$work/bin:$native_free_path" HOME="$gh_home" HIMMEL_PROVENANCE_DIR="$pt_ledger" \
  bash "$repo_root/scripts/uninstall.sh" --yes --skip-tasks --skip-plugins </dev/null 2>&1) \
  || fail "provenance: uninstall exited non-zero: $out"
[ "$(local_guard "$pt")" != "true" ] || fail "provenance: uninstall left himmel-guard enabled: $out"
echo "ok: the enablement is recorded and uninstall removes it"

jq "$guard_key"' = false' "$gt/.claude/settings.local.json" > "$work/g.json" && mv "$work/g.json" "$gt/.claude/settings.local.json"
out=$(g_adopt "$gh_home" "$gt" --with-guard-plugin --dry-run) || fail "dry-run: adopt exited non-zero: $out"
grepq "$out" -F 'himmel-guard: left disabled' || fail "dry-run: a user-disabled himmel-guard is not reported: $out"
echo "ok: --dry-run reports a user-disabled himmel-guard as left disabled"

st="$work/guard-link"; mkdir -p "$st/link-dest"; HOME="$gh_home" git -C "$st" init -q
ln -s link-dest "$st/.claude"
if [ -L "$st/.claude" ]; then
  out=$(g_adopt "$gh_home" "$st" --with-guard-plugin) || true
  grepq "$out" -F 'himmel-guard: not enabled' || fail "symlink: no refusal: $out"
  [ "$(local_guard "$st")" != "true" ] || fail "symlink: himmel-guard written through the link"
  echo "ok: a symlinked .claude is not written for himmel-guard"
fi

nt="$work/optin-note"; mkdir -p "$nt" "$work/qmd-none" "$work/qmd-have"; HOME="$gh_home" git -C "$nt" init -q
printf 'collections:\n  himmel:\n    path: /x\n' > "$work/qmd-have/index.yml"
out=$(QMD_CONFIG_DIR="$work/qmd-none" g_adopt "$gh_home" "$nt") || fail "note: fresh adopt exited non-zero: $out"
grepq "$out" -E 'add --with-(qmd|jira)' && fail "note: printed with no existing qmd or jira install: $out"
mkdir -p "$real_jira_dist"; : > "$real_jira_dist/index.js"
out=$(QMD_CONFIG_DIR="$work/qmd-have" g_adopt "$gh_home" "$nt") || fail "note: bare re-run exited non-zero: $out"
grepq "$out" -F 'add --with-qmd' || fail "note: bare re-run did not name --with-qmd: $out"
grepq "$out" -F 'add --with-jira' || fail "note: bare re-run did not name --with-jira: $out"
grepq "$out" -F 'Wiring qmd search' && fail "note: bare re-run wired qmd without --with-qmd: $out"
grepq "$out" -F 'Building jira CLI' && fail "note: bare re-run built jira without --with-jira: $out"
out=$(QMD_CONFIG_DIR="$work/qmd-have" g_adopt "$gh_home" "$nt" --with-qmd --with-jira --dry-run) || fail "note: flagged re-run exited non-zero: $out"
grepq "$out" -E 'add --with-(qmd|jira)' && fail "note: printed although the flags were passed: $out"
rm -rf "$real_jira_dist"
echo "ok: a bare re-run names an existing qmd or jira opt-in and leaves it alone"

node_bin=$(PATH="$saved_path" command -v node) || fail "node required"
wiz="$repo_root/scripts/himmelctl/bin.js"
wfix="$work/wiz-fixture"; mkdir -p "$wfix/scripts"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s/adopt-calls.log"\nexit 0\n' "$wfix" > "$wfix/scripts/adopt.sh"
cp "$wfix/scripts/adopt.sh" "$wfix/scripts/setup.sh"
chmod +x "$wfix/scripts/adopt.sh" "$wfix/scripts/setup.sh"
wcwd="$work/wiz-cwd"; mkdir -p "$wcwd"
HIMMELCTL_BIN_DIR="$work/wiz-bin"; export HIMMELCTL_BIN_DIR
export HIMMELCTL_BASH=bash
wpath="$work/bin:$(scrub_path "$saved_path" graphify)"
run_wiz() {
  local h="$1" inter="$2"; shift 2
  mkdir -p "$h"
  ( cd "$wcwd" && PATH="$wpath" HOME="$h" HIMMELCTL_CACHE_DIR="$h.cache" \
    HIMMEL_LUNA_CONFIG_PATH="$h.cache/luna-config.json" HIMMELCTL_INTERACTIVE="$inter" \
    HIMMELCTL_REPO_ROOT="$wfix" "$node_bin" "$wiz" install --dry-run "$@" 2>&1 )
}
profile_json() {
  printf '{"schemaVersion":2,"profile":"%s","devOverlay":%s,"scope":"%s","vault":{"mode":"none","path":""},"handover":{"mode":"inline","path":""},"pluginSet":"lean","lanes":[],"lanesMeaningful":true,"alwaysOn":false%s}\n' "$1" "$2" "$3" "$4" > "$5"
}

out=$(run_wiz "$work/wh-yes" 0 </dev/null) || fail "wizard default (non-interactive): exited non-zero: $out"
grepq "$out" -E 'derived:.*adopt\.sh' || fail "wizard default (non-interactive): no derived adopt.sh line: $out"
grepq "$out" -F -- '--with-guard-plugin' && fail "wizard default (non-interactive): derived --with-guard-plugin: $out"
echo "ok: a default non-interactive starter install leaves himmel-guard unticked"

out=$(run_wiz "$work/wh-int" 1 </dev/null) || fail "wizard interactive: exited non-zero: $out"
grepq "$out" -F 'himmel-guard (recommended)' || fail "wizard interactive: no recommended himmel-guard step: $out"
grepq "$out" -E 'himmel-guard \(recommended\).*\(default: no\)' || fail "wizard interactive: the step is not unticked by default: $out"
grepq "$out" -F -- '--with-guard-plugin' && fail "wizard interactive: an all-default run derived --with-guard-plugin: $out"
echo "ok: the wizard shows himmel-guard (recommended), unticked"

profile_json starter false project ',"guardPlugin":true' "$work/p-guard.json"
out=$(run_wiz "$work/wh-pg" 0 --from-profile "$work/p-guard.json" </dev/null) || fail "guardPlugin profile: exited non-zero: $out"
grepq "$out" -E 'derived:.*adopt\.sh.* --with-guard-plugin' || fail "guardPlugin profile: no --with-guard-plugin derived: $out"
profile_json starter false user ',"guardPlugin":true' "$work/p-guard-user.json"
out=$(run_wiz "$work/wh-pgu" 0 --from-profile "$work/p-guard-user.json" </dev/null) || fail "guardPlugin user profile: exited non-zero: $out"
grepq "$out" -F -- '--with-guard-plugin' && fail "guardPlugin user profile: derived --with-guard-plugin at user scope: $out"
profile_json starter false project ',"guardPlugin":"yes"' "$work/p-guard-bad.json"
rc=0
out=$(run_wiz "$work/wh-pgb" 0 --from-profile "$work/p-guard-bad.json" </dev/null) || rc=$?
[ "$rc" -eq 2 ] || fail "guardPlugin non-boolean: expected rc 2 (got $rc): $out"
echo "ok: a ticked himmel-guard derives --with-guard-plugin, project scope only"

out=$(run_wiz "$work/wh-st" 0 </dev/null) || fail "new starter: exited non-zero: $out"
grepq "$out" -F -- '--with-qmd' && fail "new starter: local search derived unasked: $out"
grepq "$out" -E 'to add it: run the same install command again with --with-search$' || fail "new starter: no line that says how to add the search: $out"
out=$(run_wiz "$work/wh-yes" 0 --with-search </dev/null) || fail "--with-search: exited non-zero: $out"
grepq "$out" -E 'derived:.*adopt\.sh.* --with-qmd --with-bun' || fail "--with-search: local search not derived: $out"
grepq "$out" -F 'is not set up' && fail "--with-search: still said to be missing: $out"
rc=0; out=$(run_wiz "$work/wh-both" 0 --with-search --without-search </dev/null) || rc=$?
[ "$rc" -eq 2 ] || fail "--with-search --without-search: expected rc 2 (got $rc): $out"
grepq "$out" -F -- '--with-jira' && fail "new starter derived --with-jira: $out"
profile_json starter false project ',"qmd":false' "$work/p-noqmd.json"
out=$(run_wiz "$work/wh-nq" 0 --from-profile "$work/p-noqmd.json" </dev/null) || fail "starter said no: exited non-zero: $out"
grepq "$out" -F -- '--with-qmd' && fail "starter said no to local search: derived --with-qmd: $out"
out=$(run_wiz "$work/wh-ws" 0 --without-search </dev/null) || fail "--without-search: exited non-zero: $out"
grepq "$out" -F -- '--with-qmd' && fail "--without-search: derived --with-qmd: $out"
out=$(run_wiz "$work/wh-sc" 0 --scope project </dev/null) || fail "--scope project: exited non-zero: $out"
grepq "$out" -F -- '--with-qmd' && fail "--scope project: local search derived unasked: $out"
mkdir -p "$work/wh-old.cache"; grep -v '"qmd"' "$repo_root/docs/setup/profiles/adopter-project.install-profile.json" > "$work/wh-old.cache/install-profile.json"
out=$(run_wiz "$work/wh-old" 0 --scope project </dev/null) || fail "earlier install: exited non-zero: $out"
grepq "$out" -F -- '--with-qmd' && fail "a re-run on an earlier install added local search: $out"
for s in project user; do
  out=$(run_wiz "$work/wh-$s" 0 --scope "$s" </dev/null) || fail "--scope $s: exited non-zero: $out"
  grepq "$out" -F -- '--with-qmd' && fail "--scope $s: local search derived unasked: $out"
  out=$(run_wiz "$work/wh-$s-yes" 0 --scope "$s" --with-search </dev/null) || fail "--scope $s --with-search: exited non-zero: $out"
  grepq "$out" -E 'derived:.*adopt\.sh.* --with-qmd --with-bun' || fail "--scope $s --with-search: local search not derived: $out"
  out=$(run_wiz "$work/wh-$s-no" 0 --scope "$s" --without-search </dev/null) || fail "--scope $s --without-search: exited non-zero: $out"
  grepq "$out" -F -- '--with-qmd' && fail "--scope $s --without-search: derived --with-qmd: $out"
done
echo "ok: a new starter install sets up local search only when the user asks for it"
profile_json operator true project '' "$work/p-op.json"
out=$(run_wiz "$work/wh-op" 0 --from-profile "$work/p-op.json" </dev/null) || fail "operator profile: exited non-zero: $out"
grepq "$out" -E 'derived:.*adopt\.sh.* --with-qmd --with-jira' || fail "operator profile: no --with-qmd --with-jira derived: $out"
echo "ok: the operator profile derives --with-qmd --with-jira"

profile_json luna false project '' "$work/p-luna.json"
out=$(run_wiz "$work/wh-luna" 0 --from-profile "$work/p-luna.json" </dev/null) || fail "luna profile: exited non-zero: $out"
grepq "$out" -E 'derived:.*adopt\.sh.* --with-qmd' || fail "luna profile: no --with-qmd derived: $out"
grepq "$out" -F -- '--with-jira' && fail "luna profile: derived --with-jira without tracker=jira: $out"
profile_json starter false project ',"commitRules":{"tracker":"jira","ticketIdRequired":true}' "$work/p-jira.json"
out=$(run_wiz "$work/wh-jira" 0 --from-profile "$work/p-jira.json" </dev/null) || fail "tracker=jira profile: exited non-zero: $out"
grepq "$out" -E 'derived:.*adopt\.sh.* --with-jira' || fail "tracker=jira profile: no --with-jira derived: $out"
grepq "$out" -F -- '--with-qmd' && fail "tracker=jira profile: derived --with-qmd: $out"
echo "ok: luna derives --with-qmd and tracker=jira derives --with-jira"

engine="$repo_root/scripts/himmelctl/lib/install-engine.js"
eroot="$work/engine-root"; ehome="$work/engine-home"; mkdir -p "$eroot/scripts" "$ehome"
adopt_args() {
  ANSWERS="$1" ITEM="${2:-adopt-a}" ENGINE="$engine" EROOT="$eroot" EHOME="$ehome" "$node_bin" -e '
    const { planInstall } = require(process.env.ENGINE);
    const plan = planInstall([{ id: process.env.ITEM, deps: [], install: { type: "adopt" } }], {
      repoRoot: process.env.EROOT, scope: process.env.ESCOPE || "project", profile: "core", targetPath: "/t",
      env: { HOME: process.env.EHOME }, answers: JSON.parse(process.env.ANSWERS) });
    console.log(plan[0].args.slice(1).join(" "));'
}
base='--profile core --scope project --target /t'
want_args() {
  local got; got=$(adopt_args "$2" "${4:-adopt-a}") || fail "engine $1: planInstall failed"
  [ "$got" = "$base$3" ] || fail "engine $1: want '$base$3', got '$got'"
}
want_args "fresh starter" '{"profile":"starter"}' ''
want_args operator '{"profile":"operator"}' ' --with-qmd --with-jira'
want_args luna '{"profile":"luna"}' ' --with-qmd'
want_args "starter yes" '{"profile":"starter","qmd":true}' ' --with-qmd --with-bun'
want_args "starter no" '{"profile":"starter","qmd":false}' ''
want_args tracker '{"profile":"starter","commitRules":{"tracker":"jira"}}' ' --with-jira'
want_args only-hooks '{"profile":"operator"}' ' --only-hooks' pre-commit-hooks
mkdir -p "$ehome/.config/qmd"
printf 'collections:\n  other:\n    path: /x\n' > "$ehome/.config/qmd/index.yml"
want_args "unrelated qmd collection" '{"profile":"starter"}' ''
printf 'collections:\n  himmel:\n    path: /x\n' > "$ehome/.config/qmd/index.yml"
want_args "existing qmd opt-in" '{"profile":"starter"}' ' --with-qmd'
rm -f "$ehome/.config/qmd/index.yml"
mkdir -p "$eroot/scripts/jira/dist"; : > "$eroot/scripts/jira/dist/index.js"
want_args "existing jira build" '{"profile":"starter"}' ' --with-jira'
echo "ok: the reconciler's adopt call carries the configured or installed opt-ins, a fresh starter none"
rm -f "$eroot/scripts/jira/dist/index.js"

lost=""
guard_on='{"profile":"starter","scope":"project","guardPlugin":true}'
engine_guard() {
  local got; got=$(ESCOPE="$1" adopt_args "$2" "${4:-adopt-a}") || fail "engine guard: planInstall failed"
  [ "$got" = "--profile core --scope $1 --target /t$3" ] || lost="$lost [$5: $got]"
}
engine_guard project "$guard_on" ' --with-guard-plugin' adopt-a ensure
engine_guard project '{"profile":"starter","scope":"user","guardPlugin":true}' ' --with-guard-plugin' adopt-a "scope set project"
engine_guard user "$guard_on" '' adopt-a "scope set user"
engine_guard project "$guard_on" ' --only-hooks' pre-commit-hooks only-hooks

mroot="$work/migrate-root"; mkdir -p "$mroot/scripts/install" "$mroot/docs/setup"
cp "$repo_root/scripts/install/manifest.json" "$mroot/scripts/install/"
cp -R "$repo_root/scripts/lib" "$mroot/scripts/lib"
cp "$repo_root/docs/setup/settings-template.json" "$mroot/docs/setup/"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" > "%s/args"\n' "$mroot" > "$mroot/scripts/adopt.sh"
ANSWERS="$guard_on" MROOT="$mroot" MIGRATE="$repo_root/scripts/himmelctl/lib/migrate-scopes.js" "$node_bin" -e '
  require(process.env.MIGRATE).run(["--adopt", "/t"], { root: process.env.MROOT, answers: () => JSON.parse(process.env.ANSWERS) })
    .then((rc) => process.exit(rc));' || fail "migrate-scopes --adopt: exited non-zero"
grepq "$(cat "$mroot/args")" -F -- '--with-guard-plugin' || lost="$lost [migrate-scopes --adopt: $(cat "$mroot/args")]"

wcwd="$work/wiz-main"; mkdir -p "$wcwd"; git -C "$wcwd" init -q -b main
out=$(run_wiz "$work/wh-main" 0 --from-profile "$work/p-guard.json" </dev/null) || fail "guard on main: wizard failed: $out"
cmd=$(grep -E -- '--commit-install' <<< "$out") || fail "guard on main: no --commit-install command: $out"
grepq "$cmd" -F -- '--with-guard-plugin' || lost="$lost [commit on main: $cmd]"

[ -z "$lost" ] || fail "a ticked himmel-guard is wrong on a re-adopt path:$lost"
echo "ok: every re-adopt path keeps a ticked himmel-guard at project scope only"

echo "PASS"
