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
bare=$work/bare
mkdir -p "$bare" "$work/tools" "$work/git" "$work/t3" "$work/bare-home"
for d in /usr/bin /bin /usr/sbin /sbin; do ln -s "$d"/* "$bare/" 2>/dev/null || true; done
for t in t3 git jq gitleaks shfmt claude codex agy gemini grok; do rm -f "$bare/$t"; done
for t in node npm jq python3; do ln -s "$(command -v "$t")" "$work/tools/$t"; done
for t in gitleaks shfmt; do printf '#!/bin/sh\nexit 0\n' >"$work/tools/$t"; chmod +x "$work/tools/$t"; done
ln -s "$(command -v git)" "$work/git/git"
mkdir "$work/node"; for t in node npm python3; do ln -s "$(command -v "$t")" "$work/node/$t"; done
for t in t3 claude codex agy gemini grok; do mkdir -p "$work/$t"; printf '#!/bin/sh\necho "2.1.400 (Claude Code)"\n' >"$work/$t/$t"; chmod +x "$work/$t/$t"; done
no_agents=$work/t3:$work/git:$(scrub_path "$PATH" claude codex)
agent_line='an agent: Claude Code (https://claude.com/claude-code), Codex (https://developers.openai.com/codex/cli), Gemini (https://antigravity.google/product/antigravity-cli) or Grok (https://docs.x.ai/build/overview)'
if [ "$(uname -s)" = Darwin ]; then git_line='git (xcode-select --install)'; else git_line='git (https://git-scm.com/downloads)'; fi
bare_ctl() { local path="$1"; shift; ( T3CODE_HOME="${T3_PLACES-$work/bare-home/.t3}" PATH="$path:${TOOLS-$work/tools}:$bare" ctl_in "$work/bare-home" "$work/adopter" "$@" ); }

stops_without() {
  local label="$1" path="$2" want="$3"
  rc=0; out=$(bare_ctl "$path" install --scope project) || rc=$?
  [ "$rc" -eq 1 ] || fail "$label: want 1, got $rc: $out"
  grep -qF "Nothing was installed. Install $want; then open a new terminal and run the same command again." <<<"$out" || fail "$label: no clear sentence: $out"
  ! grep -qE 'preflight OK|missing required tools' <<<"$out" || fail "$label: the stop comes after other steps: $out"
  [ -z "$(find "$work/bare-home" -type f)" ] && [ -z "$(git -C "$work/adopter" status --porcelain)" ] || fail "$label: something was written"
  echo "ok: $label stops before writing"
}
stops_without "T3 Code missing" "$work/git:$work/claude" "T3 Code (https://t3.codes)"
stops_without "git missing" "$work/t3:$work/claude" "$git_line"
stops_without "every agent missing" "$work/t3:$work/git" "$agent_line"
stops_without "all missing" "$work/tools" "T3 Code (https://t3.codes), and $git_line, and $agent_line"
if [ "$(uname -s)" = Darwin ]; then line='brew install'; else line='sudo apt-get install -y'; fi
mkdir "$work/pkg"; for t in brew apt-get; do printf '#!/bin/sh\nexit 9\n' >"$work/pkg/$t"; chmod +x "$work/pkg/$t"; done
TOOLS=$work/git stops_without "T3 Code and three programs missing" "$work/claude:$work/pkg:$work/node" "T3 Code (https://t3.codes), and jq gitleaks shfmt ($line jq gitleaks shfmt)"
for t in gitleaks shfmt; do
  mkdir "$work/no-$t"; cp -P "$work/tools/"* "$work/no-$t/"; rm "$work/no-$t/$t"
  TOOLS=$work/no-$t stops_without "only $t missing" "$work/t3:$work/git:$work/claude:$work/pkg" "$t ($line $t)"
done

jq '.cadences.graphmap = "armed"' "$repo_root/docs/setup/profiles/adopter-project.install-profile.json" >"$work/own-profile.json" || fail "own profile fixture"
cp "$work/own-profile.json" "$work/own-profile.before"
rc=0; out=$(bare_ctl "$work/git:$work/claude" install --from-profile "$work/own-profile.json") || rc=$?
if [ "$rc" -ne 1 ] || ! grep -qF 'Nothing was installed. Install T3 Code' <<<"$out"; then fail "T3 Code missing, own profile: want the stop, got $rc: $out"; fi
cmp -s "$work/own-profile.json" "$work/own-profile.before" || fail "T3 Code missing: the user's own profile file was changed"
echo "ok: the stop leaves the user's own profile file alone"

rc=0; out=$(bare_ctl "$work/git" install --scope project --dry-run) || rc=$?
[ "$rc" -eq 0 ] || fail "preview with parts missing: want 0, got $rc: $out"
grep -qF "Install T3 Code (https://t3.codes), and $agent_line;" <<<"$out" || fail "preview with parts missing: no clear sentence: $out"
echo "ok: the preview says it and shows the plan"
rc=0; out=$(bare_ctl "$work/t3:$work/claude" install --scope project --dry-run) || rc=$?
grep -qF "Install $git_line;" <<<"$out" || fail "preview without git: no clear sentence: $out"
grep -q '^derived:' <<<"$out" || fail "preview without git: no plan, rc=$rc: $out"
echo "ok: the preview without git says it and shows the plan"

goes_on() {
  rc=0; out=$(bare_ctl "$2" install) || rc=$?
  grep -q 'requires --from-profile' <<<"$out" || fail "$1: the run must get past the check, got rc=$rc: $out"
  ! grep -q 'Himmel needs' <<<"$out" || fail "$1: the sentence must not come: $out"
  echo "ok: $1 is enough"
}
for t in claude codex agy gemini grok; do goes_on "T3 Code, git and only $t" "$work/t3:$work/git:$work/$t"; done
mkdir "$work/bare-home/.t3"
goes_on "the folder of T3 Code that T3CODE_HOME names, git and only codex" "$work/git:$work/codex"
T3_PLACES='' goes_on "the folder of T3 Code, git and only codex" "$work/git:$work/codex"
rmdir "$work/bare-home/.t3"
mkdir -p "$work/bare-home/Applications/T3 Code (Beta).app"
T3_PLACES='' goes_on "the app of T3 Code on a Mac, never opened, git and only codex" "$work/git:$work/codex"
rmdir "$work/bare-home/Applications/T3 Code (Beta).app" "$work/bare-home/Applications"

mkdir -p "$work/mac" "$work/apple/usr/bin"
printf '#!/bin/sh\necho Darwin\n' >"$work/mac/uname"
cat >"$work/mac/xcode-select" <<'E'
#!/bin/sh
[ -n "$APPLE" ] && echo "$APPLE"
E
cat >"$work/stand-ins.sh" <<'E'
git() { echo "git $*" >>"$CALLED"; }
python3() { echo "python3 $*" >>"$CALLED"; }
E
chmod +x "$work/mac/uname" "$work/mac/xcode-select"
for t in git python3; do [ -x "/usr/bin/$t" ] || fail "/usr/bin/$t required"; ln -s "/usr/bin/$t" "$work/apple/usr/bin/$t"; done
printf '%s\n' "Object.defineProperty(process, 'platform', { value: 'darwin' });" >"$work/darwin.js"
mac_path=$work/pkg:$work/t3:$work/claude:$work/mac:/usr/bin
without_apple() ( export CALLED="$work/called" BASH_ENV="$work/stand-ins.sh"; "$@" )
not_called() { [ ! -e "$work/called" ] || fail "$1: started Apple's stand-in: $(cat "$work/called")"; }
for APPLE in "" "$work/gone"; do
  export APPLE
  for preview in "" --dry-run; do
    label="a Mac without Apple's tools, folder '${APPLE##*/}' $preview"
    rc=0; out=$(NODE_OPTIONS="-r $work/darwin.js" without_apple bare_ctl "$mac_path" install --scope project ${preview:+"$preview"}) || rc=$?
    if [ "$rc" -ne 1 ] || ! grep -qF 'Nothing was installed. Install git (xcode-select --install), and python3 (brew install python3);' <<<"$out"; then fail "$label: want the stop, got $rc: $out"; fi
    not_called "$label"
  done
  for hooks in "" --only-hooks; do
    label="adopt.sh $hooks on a Mac without Apple's tools"
    rc=0; out=$(PATH="$mac_path:$work/tools:$bare" HOME="$work/bare-home" CLAUDE_CONFIG_DIR="" without_apple bash "$repo_root/scripts/adopt.sh" --profile core --scope project --target "$work/adopter" ${hooks:+"$hooks"} 2>&1 </dev/null) || rc=$?
    want='git python3'; [ -z "$hooks" ] || want=git
    if [ "$rc" -ne 1 ] || ! grep -qx "ERROR: missing required tools: $want" <<<"$out" || ! grep -qF 'xcode-select --install' <<<"$out"; then fail "$label: want the stop, got $rc: $out"; fi
    not_called "$label"
  done
done
echo "ok: on a Mac without Apple's tools git and python3 are named and not started"
APPLE=$work/apple NODE_OPTIONS="-r $work/darwin.js" goes_on "a Mac with Apple's tools" "$mac_path"
unset APPLE

mkdir -p "$work/bare-home/.claude/himmel"
cp "$repo_root/docs/setup/profiles/adopter-project.install-profile.json" "$work/bare-home/.claude/himmel/install-profile.json"
rc=0; out=$(TOOLS=$work/git bare_ctl "$work/claude" install) || rc=$?
if ! grep -q 'missing required tools' <<<"$out" || grep -q 'Himmel needs' <<<"$out"; then fail "an earlier install without jq must not be taken for a new one (rc=$rc): $out"; fi
echo "ok: an earlier install without jq is asked for jq only"
rm "$work/bare-home/.claude/himmel/install-profile.json"
HOME="$work/bare-home" HIMMELCTL_CACHE_DIR="$work/bare-home/.claude/himmel" "$node_bin" "$repo_root/scripts/himmelctl/lib/state.js" add-target "$work/adopter" >/dev/null || fail "cannot record the project"
goes_on "a project that already has Himmel, without T3 Code," "$work/git:$work/codex"
printf 'broken' >"$work/bare-home/.claude/himmel/state.json"
rc=0; out=$(bare_ctl "$work/git:$work/codex" install --scope project) || rc=$?
if [ "$rc" -ne 1 ] || ! grep -qF 'Nothing was installed. Install T3 Code' <<<"$out"; then fail "an unreadable list of projects: want the stop, got $rc: $out"; fi
echo "ok: an unreadable list of projects does not hide the sentence"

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
