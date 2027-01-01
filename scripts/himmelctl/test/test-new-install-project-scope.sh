#!/usr/bin/env bash
# test-new-install-project-scope.sh: a new computer installs per project; a user-scope computer behaves as before.
# Promise: a new computer gets user-scope wiring, or an existing user-scope computer changes.
set -uo pipefail

repo_root=$(git rev-parse --show-toplevel)
. "$repo_root/scripts/himmelctl/test/_hermetic-home.sh"
unset HIMMEL_USER_SCOPE_INSTALL
wizard="$repo_root/scripts/himmelctl/bin.js"
detect="$repo_root/scripts/lib/user-scope-install.sh"

fail() { echo "FAIL: $1" >&2; exit 1; }
node_bin=$(command -v node) || fail "node required"

work=$(mktemp -d -t new-install-scope.XXXXXX) || exit 1
trap 'command rm -rf -- "$work"' EXIT

run_detect() { HOME="$1" HIMMELCTL_CACHE_DIR="$1/.claude/himmel" CLAUDE_CONFIG_DIR="$1/.claude" bash "$detect"; }

mkdir -p "$work/new" "$work/record/.claude/himmel" "$work/wired/.claude" "$work/project/.claude/himmel" "$work/broken/.claude"
printf '{"scope":"user"}\n' >"$work/record/.claude/himmel/install-profile.json"
printf '{"env":{"HIMMEL_REPO":"/x/himmel"}}\n' >"$work/wired/.claude/settings.json"
printf '{"scope":"project"}\n' >"$work/project/.claude/himmel/install-profile.json"
printf '{"model":"x"}\n' >"$work/project/.claude/settings.json"
printf 'not json\n' >"$work/broken/.claude/settings.json"

mkdir -p "$work/ownline/.claude"
printf '{"statusLine":{"command":"bash /h/.claude/scripts/statusline.sh"}}\n' >"$work/ownline/.claude/settings.json"
for h in new project ownline; do
  rc=0; run_detect "$work/$h" || rc=$?
  [ "$rc" -eq 1 ] || fail "detect $h: want 1 (new), got $rc"
done
mkdir -p "$work/armed/.claude" "$work/hud/.claude"
printf '{"hooks":{"PreToolUse":[{"hooks":[{"command":"bash /x/scripts/hooks/auto-arm-on-cap.sh"}]}]}}\n' >"$work/armed/.claude/settings.json"
printf '{"statusLine":{"command":"exec node /x/marketplace/plugins/claude-hud/dist/index.js"}}\n' >"$work/hud/.claude/settings.json"
for h in record wired broken armed hud; do
  rc=0; run_detect "$work/$h" || rc=$?
  [ "$rc" -eq 0 ] || fail "detect $h: want 0 (existing), got $rc"
done
rc=0; HOME="$work/wired" HIMMELCTL_CACHE_DIR="$work/new/.claude/himmel" CLAUDE_CONFIG_DIR="$work/new/.claude" bash "$detect" || rc=$?
[ "$rc" -eq 0 ] || fail "a user-wide install seen from an agent with a settings folder of its own: want 0, got $rc"
rc=0; HOME="$work/broken" HIMMELCTL_CACHE_DIR="$work/project/.claude/himmel" CLAUDE_CONFIG_DIR="$work/project/.claude" bash "$detect" || rc=$?
[ "$rc" -eq 1 ] || fail "a project install beside a broken settings file that is not in use: want 1, got $rc"
echo "ok: detection"

mkdir -p "$work/adopter"
git -C "$work/adopter" init -q
install_in() {
  local home="$1"; shift
  ( cd "$work/adopter" && HOME="$home" HIMMELCTL_CACHE_DIR="$home/.claude/himmel" \
      HIMMEL_LUNA_CONFIG_PATH="$home/luna-config.json" \
      CLAUDE_CONFIG_DIR="$home/.claude" HIMMELCTL_INTERACTIVE=0 "$node_bin" "$wizard" install --dry-run "$@" </dev/null 2>&1 )
}

rc=0; out=$(install_in "$work/new" --scope user) || rc=$?
[ "$rc" -eq 2 ] || fail "new computer, --scope user: want 2, got $rc: $out"
grep -q 'a new install is per project' <<<"$(tr '[:upper:]' '[:lower:]' <<<"$out")" || fail "no clear refusal: $out"
echo "ok: --scope user refused on a new computer"

rc=0; out=$(install_in "$work/record" --scope user) || rc=$?
[ "$rc" -eq 0 ] || fail "existing computer, --scope user: want 0, got $rc: $out"
echo "ok: --scope user unchanged on a user-scope computer"

rc=0; out=$(install_in "$work/new" --default-scope user) || rc=$?
[ "$rc" -eq 0 ] || fail "new computer, --default-scope user: want 0, got $rc: $out"
grep -q 'scope=project' <<<"$out" || fail "new computer must plan a project install: $out"
echo "ok: a new computer plans a project install"

bash_bin=$(command -v bash)
mkdir -p "$work/nojq"
rc=0; HOME="$work/new" HIMMEL_USER_SCOPE_INSTALL=0 "$bash_bin" "$detect" || rc=$?
[ "$rc" -eq 1 ] || fail "seam 0: want 1, got $rc"
rc=0; HOME="$work/new" HIMMEL_USER_SCOPE_INSTALL=1 "$bash_bin" "$detect" || rc=$?
[ "$rc" -eq 0 ] || fail "seam 1: want 0, got $rc"
rc=0; PATH="$work/nojq" HOME="$work/new" "$bash_bin" "$detect" || rc=$?
[ "$rc" -eq 0 ] || fail "no jq: want 0 (treated as existing), got $rc"
echo "ok: the seam and a missing jq"

jq '.scope = "user"' "$repo_root/docs/setup/profiles/adopter-project.install-profile.json" >"$work/user-profile.json" || fail "profile fixture"
rc=0; out=$(install_in "$work/new" --from-profile "$work/user-profile.json") || rc=$?
[ "$rc" -eq 2 ] || fail "new computer, user-scope profile: want 2, got $rc: $out"
grep -q 'A new install is per project' <<<"$out" || fail "user-scope profile: no clear refusal: $out"
echo "ok: a user-scope profile is refused on a new computer"

ctl_in() {
  local home="$1" dir="$2"; shift 2
  ( cd "$dir" && HOME="$home" HIMMELCTL_CACHE_DIR="$home/.claude/himmel" \
      HIMMEL_LUNA_CONFIG_PATH="$home/luna-config.json" \
      CLAUDE_CONFIG_DIR="$home/.claude" HIMMELCTL_INTERACTIVE=0 "$node_bin" "$wizard" "$@" </dev/null 2>&1 )
}
mkdir -p "$work/sset/.claude/himmel"
cp "$repo_root/docs/setup/profiles/adopter-project.install-profile.json" "$work/sset/.claude/himmel/install-profile.json"
rc=0; out=$(ctl_in "$work/sset" "$work/adopter" scope set user) || rc=$?
[ "$rc" -eq 2 ] || fail "new computer, scope set user: want 2, got $rc: $out"
grep -q 'A new install is per project' <<<"$out" || fail "scope set user: no clear refusal: $out"
echo "ok: scope set user is refused on a new computer"

rc=0; out=$(ctl_in "$work/new" "$repo_root" install --dry-run) || rc=$?
[ "$rc" -eq 1 ] || fail "new computer, inside the himmel clone: want 1, got $rc: $out"
grep -q 'cd <your-project>' <<<"$out" || fail "the refusal must lead into the user's own project: $out"
echo "ok: the himmel clone is not a project target on a new computer"

# shellcheck disable=SC1091
. "$repo_root/scripts/lib/hermetic-path.sh"
no_agents=$(scrub_path "$PATH" claude codex)
mkdir -p "$work/tools" "$work/codex" "$work/noclaude"
for t in node npm git jq python3; do ln -s "$(command -v "$t")" "$work/tools/$t"; done
printf '#!/bin/sh\nexit 0\n' >"$work/codex/codex"; chmod +x "$work/codex/codex"

rc=0; out=$(PATH="$work/tools:$no_agents" ctl_in "$work/noclaude" "$work/adopter" install) || rc=$?
[ "$rc" -eq 1 ] || fail "claude missing: want 1, got $rc: $out"
grep -q 'Nothing was installed' <<<"$out" || fail "claude missing: no clear sentence: $out"
[ ! -e "$work/noclaude/.claude/settings.json" ] && [ ! -e "$work/adopter/.claude" ] || fail "claude missing: something was written"
echo "ok: claude missing stops before writing"

rc=0; out=$(PATH="$work/codex:$work/tools:$no_agents" ctl_in "$work/noclaude" "$work/adopter" install) || rc=$?
grep -q 'installing for Codex' <<<"$out" || fail "claude missing with codex: want the note, got rc=$rc: $out"
grep -q 'requires --from-profile' <<<"$out" || fail "claude missing with codex: the run must get past the check, got rc=$rc: $out"
echo "ok: claude missing with codex goes on"

mkdir -p "$work/onlycodex" "$work/codexproject"
git -C "$work/codexproject" init -q -b main
git -C "$work/codexproject" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m first
rc=0; out=$(PATH="$work/codex:$work/tools:$no_agents" ctl_in "$work/onlycodex" "$work/codexproject" install --scope project --without-search) || rc=$?
[ "$rc" -eq 0 ] || fail "an install with codex only: want 0, got $rc: $out"
for f in .claude/settings.json .claude.json; do
  [ ! -e "$work/onlycodex/$f" ] || fail "an install with codex only made Claude Code's own file ~/$f: $(cat "$work/onlycodex/$f")"
done
rc=0; out=$(PATH="$work/codex:$work/tools:$no_agents" ctl_in "$work/onlycodex" "$work/codexproject" status) || rc=$?
grep -q '^0 red, 0 degraded' <<<"$out" || fail "status with codex only shows faults (rc=$rc): $(grep -E '^(red|degraded) |red,' <<<"$out")"
echo "ok: an install with codex only leaves Claude Code's files alone and status shows no fault"
rc=0; out=$(PATH="$work/codex:$work/tools:$no_agents" HOME="$work/onlycodex" CLAUDE_CONFIG_DIR="" bash "$repo_root/scripts/adopt.sh" --profile luna --scope project --target "$work/codexvault" 2>&1 </dev/null) || rc=$?
[ "$rc" -eq 0 ] && [ -d "$work/codexvault" ] || fail "a second brain with codex only: want 0 and a vault, got $rc: $out"
[ ! -e "$work/onlycodex/.claude/settings.json" ] || fail "a second brain with codex only made ~/.claude/settings.json"
printf '{"left":"over"}\n' >"$work/onlycodex/.claude.json"
rc=0; out=$(PATH="$work/codex:$work/tools:$no_agents" ctl_in "$work/onlycodex" "$work/codexproject" install --scope project --without-search) || rc=$?
[ "$rc" -eq 0 ] && [ "$(cat "$work/onlycodex/.claude.json")" = '{"left":"over"}' ] || fail "an install without claude changed a leftover ~/.claude.json (rc=$rc): $(cat "$work/onlycodex/.claude.json")"
echo "ok: a second brain and a leftover ~/.claude.json stay without Claude Code's files too"

mkdir -p "$work/fakeroot" "$work/status" "$work/qmdcfg"
printf 'collections:\n  himmel:\n    path: /x\n' >"$work/qmdcfg/index.yml"
severities() {
  local scope="$1" tracker="$2" root="$3" qmdcfg="$4"
  ( cd "$work/adopter" && HOME="$work/status" HIMMELCTL_CACHE_DIR="$work/status/cache" \
      HIMMELCTL_REPO_ROOT="$root" QMD_CONFIG_DIR="$qmdcfg" "$node_bin" -e '
const { statusReport } = require(process.argv[1]);
const manifest = JSON.parse(require("fs").readFileSync(process.argv[2], "utf8"));
const [scope, tracker] = process.argv.slice(3);
const answers = { role: "adopter", tier: "standard", scope, vault: { mode: "none", path: "" }, handover: { mode: "inline", path: "" }, pluginSet: "lean", lanes: [], alwaysOn: false };
if (tracker) answers.commitRules = { tracker };
const r = statusReport({ manifest, scope, targetPath: process.cwd(), answers, itemIds: ["jira-cli-dist-build", "qmd-binary", "qmd-daemon"] });
console.log(r.items.map((i) => i.id + "=" + i.severity).join(" "));
' "$repo_root/scripts/himmelctl/lib/status-report.js" "$repo_root/scripts/install/manifest.json" "$scope" "$tracker" )
}

got=$(severities project '' "$work/fakeroot" "$work/nojq")
[ "$got" = 'jira-cli-dist-build=n/a qmd-binary=n/a qmd-daemon=n/a' ] || fail "starter, nothing chosen: got $got"
echo "ok: a part a starter install did not choose is no red"
got=$(severities project jira "$work/fakeroot" "$work/nojq")
[[ "$got" == 'jira-cli-dist-build=red '* ]] || fail "starter with the jira tracker: want red, got $got"
echo "ok: a chosen Jira with no built CLI stays red"
mkdir -p "$work/bunbin"; printf '#!/bin/sh\nexit 0\n' >"$work/bunbin/bun"; chmod +x "$work/bunbin/bun"
got=$(PATH="$work/bunbin:$PATH" severities project '' "$repo_root" "$work/qmdcfg")
[[ "$got" == *'qmd-binary='* && "$got" != *'qmd-binary=n/a'* ]] || fail "starter with the himmel collection: qmd must still be checked, got $got"
echo "ok: a chosen qmd search is still checked"

mkdir -p "$work/fakeroot/scripts/install"
cp "$repo_root/scripts/install/manifest.json" "$work/fakeroot/scripts/install/manifest.json"
rc=0; out=$(HIMMELCTL_REPO_ROOT="$work/fakeroot" ctl_in "$work/sset" "$work/adopter" ensure --items jira-cli-dist-build --dry-run) || rc=$?
[[ "$out" != *'nothing to converge'* && "$out" == *'jira-cli-dist-build'* ]] \
  || fail "ensure --items on a missing part must not report success: rc=$rc: $out"
echo "ok: a part named to ensure is converged, chosen or not"

mkdir -p "$work/short/.claude" "$work/seen/.claude/himmel"
cp "$repo_root/docs/setup/profiles/adopter-project.install-profile.json" "$work/seen/.claude/himmel/install-profile.json"
asked() {
  local home="$1"; shift
  ( cd "$work/adopter" && HOME="$home" HIMMELCTL_CACHE_DIR="$home/.claude/himmel" \
      HIMMEL_LUNA_CONFIG_PATH="$home/luna-config.json" \
      CLAUDE_CONFIG_DIR="$home/.claude" HIMMELCTL_INTERACTIVE=1 "$node_bin" "$wizard" install --dry-run "$@" </dev/null 2>&1 )
}
questions() { grep -oE '(^|> )\? ' <<<"$1" | wc -l; }

out=$(asked "$work/short") || fail "new computer, plain install: $out"
[ "$(questions "$out")" -eq 6 ] || fail "new computer: want 6 questions, got $(questions "$out"): $out"
for q in '? profile' '? vault' '? do you keep a personal/medical vault' '? walk through secrets' '? write these commit rules' '? enable himmel-guard'; do
  grep -qF "$q" <<<"$out" || fail "new computer: the real choice '$q' was not asked"
done
grep -q 'left at the default (.*handover, lanes, always-on' <<<"$out" || fail "new computer: the defaults are not listed: $out"
grep -q 'install --ask-all' <<<"$out" || fail "new computer: no command to be asked everything: $out"
echo "ok: a new computer is asked six questions and told what was defaulted"

out=$(asked "$work/short" --ask-all) || fail "--ask-all: $out"
[ "$(questions "$out")" -gt 40 ] || fail "--ask-all: want every question, got $(questions "$out")"
grep -q 'left at the default' <<<"$out" && fail "--ask-all: nothing is defaulted unasked"
echo "ok: --ask-all asks everything"

out=$(asked "$work/seen") || fail "installed before: $out"
[ "$(questions "$out")" -gt 40 ] || fail "installed before: want every question, got $(questions "$out")"
out=$(HIMMEL_USER_SCOPE_INSTALL=1 asked "$work/short") || fail "user-scope computer: $out"
[ "$(questions "$out")" -gt 40 ] || fail "user-scope computer: want every question, got $(questions "$out")"
echo "ok: a computer that already has himmel is asked as before"

profile="$work/seen/.claude/himmel/install-profile.json"
jq '.qmd = false' "$profile" > "$work/disabled.json" || fail "cannot set search choice"
cp "$work/disabled.json" "$profile" || fail "cannot record search choice"
out=$(install_in "$work/seen" --scope project) || fail "repeat install: $out"
[[ "$out" == *'"qmd": false'* && "$out" != *--with-qmd* && "$out" != *--with-bun* ]] || fail "lost opt-out: $out"
out=$(install_in "$work/seen" --scope project --with-search) || fail "explicit search: $out"
[[ "$out" == *--with-qmd*--with-bun* ]] || fail "explicit search selection ignored: $out"
jq '.qmd = true' "$work/disabled.json" > "$profile" || fail "cannot record the chosen search"
out=$(install_in "$work/seen" --scope project) || fail "repeat install with search: $out"
[[ "$out" == *--with-qmd*--with-bun* ]] || fail "a re-run dropped the search an earlier install chose: $out"
rc=0
out=$(ctl_in "$work/seen" "$work/adopter" status --without-search) || rc=$?
[[ "$rc" = 2 && "$out" == *"--without-search is not valid"* ]] || fail "status accepted install flag: $out"
echo "ok: install remembers search choices and respects explicit overrides"
