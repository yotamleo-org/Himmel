#!/usr/bin/env bash
# Promise: the install and the doctor say in plain words when nothing at GitHub keeps a change with a red test out of the main branch of a project, name the page for it, and never write at GitHub.
set -uo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=scripts/lib/himmel-tmp.sh
. "$root/scripts/lib/himmel-tmp.sh"
# shellcheck source=scripts/himmelctl/test/_hermetic-home.sh
. "$root/scripts/himmelctl/test/_hermetic-home.sh"
work="$(himmel_tmp_mkdir test-main-branch)" || { echo "FAIL - mktemp"; exit 1; }
trap 'rm -rf "$work"' EXIT

fails=0
ok() { echo "  PASS  $1"; }
bad() { echo "  FAIL  $1: $(head -c 400 "$work/out")"; fails=$((fails+1)); }

mkdir -p "$work/bin" "$work/github" "$work/project" "$work/local"
git init -q -b main "$work/project" && git -C "$work/project" remote add origin https://github.com/someone/thing.git && git -C "$work/project" remote add upstream https://github.com/parent/thing.git || exit 1
git init -q -b main "$work/local" || exit 1
cat > "$work/bin/gh" <<'S'
#!/usr/bin/env bash
at="$GITHUB_STANDIN"
echo "$*" >> "$at/../asked"
[ ! -f "$at/signed-out" ] || { echo "To get started with GitHub CLI, please run:  gh auth login" >&2; exit 4; }
case "$*" in
  "repo view someone/thing --json "*) echo '{"nameWithOwner":"someone/thing","defaultBranchRef":{"name":"main"}}' ;;
  "api repos/someone/thing/branches/main") cat "$at/branch" ;;
  "api repos/someone/thing/rules/branches/main?per_page=100")
    [ ! -f "$at/free" ] || { echo "gh: Upgrade to GitHub Pro or make this repository public to enable this feature. (HTTP 403)" >&2; exit 1; }
    cat "$at/rules" ;;
  *) echo "gh: not in the stand-in: $*" >&2; exit 9 ;;
esac
S
printf '#!/bin/sh\necho "2.1.400 (Claude Code)"\n' > "$work/bin/claude"
for tool in t3 gitleaks shfmt; do printf '#!/bin/sh\nexit 0\n' > "$work/bin/$tool"; done
chmod 755 "$work/bin/"*
export PATH="$work/bin:$PATH" GITHUB_STANDIN="$work/github" HIMMELCTL_CACHE_DIR="$work/cache"

fresh() {
  rm -f "$work/github/"*
  echo '[]' > "$work/github/rules"
  echo '{"protection":{"enabled":false,"required_status_checks":{"contexts":[],"checks":[]}}}' > "$work/github/branch"
}
doctor() { HOME="$work/home" bash "$root/scripts/himmel-doctor.sh" --root "$root" --no-color --only C158 > "$work/out" 2>&1; }
says() { if grep -qF -- "$2" "$work/out"; then ok "$1"; else bad "$1"; fi; }
open="Your main branch (main) is not protected: a change with a red test can be merged."
page="To change it: https://github.com/someone/thing/settings/rules"

mkdir -p "$work/home" "$work/cache" "$work/launchers" "$work/fixture/scripts"
git init -q "$work/fixture" && printf '.env\n' > "$work/fixture/.gitignore"
for s in adopt setup uninstall; do printf '#!/usr/bin/env bash\nexit 0\n' > "$work/fixture/scripts/$s.sh"; done
chmod 755 "$work/fixture/scripts/"*.sh
install() {
  ( cd "$work/project" && HOME="$work/home" CLAUDE_CONFIG_DIR="$work/home/.claude" HIMMELCTL_BIN_DIR="$work/launchers" HIMMEL_LUNA_CONFIG_PATH="$work/cache/luna-config.json" HIMMEL_PROVENANCE_DIR="$work/cache/records" HIMMELCTL_REPO_ROOT="$work/fixture" HIMMELCTL_UI_HANDOFF=0 python3 "$root/scripts/himmelctl/test/pty-run.py" 120 node "$root/scripts/himmelctl/bin.js" install --scope project ) > "$work/out" 2>&1
}

fresh
doctor; says "without a project the doctor has nothing to say" "OK   C158-project-main"
install; says "the install says that the main branch is not protected, and names the page" "$open $page"
echo '[{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"tests"}]}}]' > "$work/github/rules"
install; if grep -qE 'not protected|No check is required' "$work/out"; then bad "the install speaks although GitHub waits for a check"; else ok "where GitHub waits for a check the install says nothing"; fi

for p in project local; do node "$root/scripts/himmelctl/lib/state.js" add-target "$work/$p" > "$work/out" 2>&1 || bad "$p is not on the list"; done
doctor; says "the doctor sees a rule that waits for a check" "OK   C158-project-main: in 1 of your projects"
if grep -qF 'local:' "$work/out"; then bad "a project that is not on GitHub is named"; else ok "a project that is not on GitHub is left out"; fi
fresh
doctor; says "the doctor names the project that is not protected, and the page" "INFO C158-project-main: project: $open $page"
echo '[{"type":"pull_request"}]' > "$work/github/rules"
doctor; says "a rule that waits for no check is told apart" "project: No check is required on your main branch (main): a change with a red test can be merged. $page"
echo '[{"type":"workflows","parameters":{}}]' > "$work/github/rules"
doctor; says "a required workflow counts as a check" "OK   C158-project-main: in 1 of your projects"
fresh; echo '{"protection":{"enabled":true,"required_status_checks":{"contexts":["tests"]}}}' > "$work/github/branch"
doctor; says "the older kind of protection counts too" "OK   C158-project-main: in 1 of your projects"
fresh; : > "$work/github/free"
doctor; says "a private project without a paid plan is told why" "$open GitHub offers this for private projects only with a paid plan."
fresh; : > "$work/github/signed-out"
doctor; says "without a sign-in it says that it could not ask, not that all is well" "GitHub could not be asked about the main branch"
if grep -vE '^(repo view someone/thing --json |api repos/)' "$work/asked" || grep -qE ' (-X|--method|-f|-F|--field|--raw-field|--input)' "$work/asked"; then bad "something else than a reading call went to GitHub"; else ok "GitHub was only read"; fi

[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
echo "ALL PASS"
