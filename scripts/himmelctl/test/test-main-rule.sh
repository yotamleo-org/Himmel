#!/usr/bin/env bash
# Promise: himmelctl main-rule names the checks that ran on every one of the last merged pull requests, sets the rule at GitHub only after a yes in the user's own terminal, leaves a rule of the user alone, and says plainly when GitHub offers none.
set -uo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=scripts/lib/himmel-tmp.sh
. "$root/scripts/lib/himmel-tmp.sh"
# shellcheck source=scripts/himmelctl/test/_hermetic-home.sh
. "$root/scripts/himmelctl/test/_hermetic-home.sh"
work="$(himmel_tmp_mkdir test-main-rule)" || { echo "FAIL - mktemp"; exit 1; }
trap 'rm -rf "$work"' EXIT

fails=0
ok() { echo "  PASS  $1"; }
bad() { echo "  FAIL  $1: $(head -c 400 "$work/out")"; fails=$((fails+1)); }

mkdir -p "$work/bin" "$work/github" "$work/project" "$work/local"
git init -q -b main "$work/project" && git -C "$work/project" remote add origin https://github.com/someone/thing.git || exit 1
git init -q -b main "$work/local" || exit 1
cat > "$work/bin/gh" <<'S'
#!/usr/bin/env bash
at="$GITHUB_STANDIN"
case "$*" in
  "repo view"*) [ ! -f "$at/empty" ] || { echo '{"nameWithOwner":"someone/thing","defaultBranchRef":null,"viewerPermission":"ADMIN"}'; exit 0; }
    printf '{"nameWithOwner":"someone/thing","defaultBranchRef":{"name":"main"},"viewerPermission":"%s"}\n' "$(cat "$at/permission")" ;;
  *"/rules/branches/main?"*)
    [ ! -f "$at/free" ] || { echo "gh: Upgrade to GitHub Pro or make this repository public to enable this feature. (HTTP 403)" >&2; exit 1; }
    jq -c '[.[].rules[]]' "$at/rulesets" ;;
  *"/branches/main") echo '{"protection":{"enabled":false,"required_status_checks":{"contexts":'"$(jq -c '[.[].rules[] | select(.type == "required_status_checks").parameters.required_status_checks[].context]' "$at/rulesets")"'}}}' ;;
  *"-X POST"*"/rulesets"*) jq -c --slurpfile old "$at/rulesets" '$old[0] + [. + {id: 7}]' > "$at/new" && mv "$at/new" "$at/rulesets"; echo '{}' ;;
  *"-X DELETE"*"/rulesets/7") jq -c 'map(select(.id != 7))' "$at/rulesets" > "$at/new" && mv "$at/new" "$at/rulesets" ;;
  *"/rulesets?includes_parents=false"*) cat "$at/rulesets" ;;
  *"/pulls?"*) cat "$at/pulls" ;;
  *"/check-runs"*) all="$*"; sha="${all#*commits/}"; cat "$at/runs-${sha%%/*}" ;;
  *"/status") echo '{"statuses":[]}' ;;
  *) echo "gh: not in the stand-in: $*" >&2; exit 9 ;;
esac
S
printf '#!/bin/sh\necho "2.1.400 (Claude Code)"\n' > "$work/bin/claude"
for tool in t3 gitleaks shfmt; do printf '#!/bin/sh\nexit 0\n' > "$work/bin/$tool"; done
chmod 755 "$work/bin/"*
export PATH="$work/bin:$PATH" GITHUB_STANDIN="$work/github"

fresh() {
  rm -f "$work/github/"*
  echo ADMIN > "$work/github/permission"
  echo '[]' > "$work/github/rulesets"
  echo '[{"merged_at":"2026-12-02T00:00:00Z","head":{"sha":"a"}},{"merged_at":null,"head":{"sha":"closed"}},{"merged_at":"2026-12-01T00:00:00Z","head":{"sha":"b"}}]' > "$work/github/pulls"
  echo '{"check_runs":[{"name":"tests","app":{"id":15368}},{"name":"only sometimes","app":{"id":15368}}]}' > "$work/github/runs-a"
  echo '{"check_runs":[{"name":"tests","app":{"id":15368}}]}' > "$work/github/runs-b"
}
rule() { ( cd "${at:-$work/project}" && node "$root/scripts/himmelctl/bin.js" main-rule "$@" </dev/null ) > "$work/out" 2>&1; }
in_terminal() {
  ( cd "$work/project" && PTY_INPUT="$1
" HIMMELCTL_OPERATOR_PROC="$root/scripts/himmelctl/test/fixtures/operator-proc-clean" python3 "$root/scripts/himmelctl/test/pty-run.py" 60 node "$root/scripts/himmelctl/bin.js" main-rule "$2" ) > "$work/out" 2>&1
}
says() { if grep -qF -- "$2" "$work/out"; then ok "$1"; else bad "$1"; fi; }
rules() { jq length "$work/github/rulesets"; }

fresh
rule
says "the check that ran every time is named" "pull requests: tests"
if grep -q 'only sometimes' "$work/out"; then bad "a check that runs only sometimes would block changes"; else ok "a check that runs only sometimes is left out"; fi
if rule set; then bad "without a terminal the rule is set"; else says "without a terminal it is refused" "only you can set or remove"; fi
if [ "$(rules)" = 0 ]; then ok "and GitHub is as before"; else bad "GitHub changed without a yes"; fi
in_terminal n set
if [ "$(rules)" = 0 ]; then ok "a no changes nothing"; else bad "a no set the rule"; fi
in_terminal y set
if jq -e '.[0] | .enforcement == "active" and (.conditions.ref_name.include == ["refs/heads/main"]) and ([.rules[].type] == ["pull_request", "required_status_checks"]) and (.rules[1].parameters.required_status_checks == [{"context": "tests", "integration_id": 15368}])' "$work/github/rulesets" >/dev/null; then ok "a yes sets the rule for exactly that check"; else bad "the rule after a yes"; fi
rule
if [ "$(head -n 1 "$work/out")" = "GitHub refuses a change to main while one of these is red: tests" ]; then ok "then it says that GitHub refuses, and names each check once"; else bad "what it says after the yes"; fi
in_terminal y set
if [ "$(rules)" = 1 ]; then ok "a second time sets no second rule"; else bad "a second rule"; fi
if rule remove; then bad "without a terminal the rule is removed"; else ok "without a terminal it is not removed"; fi
in_terminal y remove
if [ "$(rules)" = 0 ]; then ok "it can be taken out again"; else bad "the rule stays"; fi

fresh
echo '[{"id":3,"name":"mine","rules":[{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"own"}]}}]}]' > "$work/github/rulesets"
in_terminal y set
if [ "$(jq -c '[.[].name]' "$work/github/rulesets")" = '["mine"]' ]; then ok "a rule of the user stays alone"; else bad "the user's rule"; fi
in_terminal y remove
says "and is not removed" "A rule of your own stays"

fresh
echo '[{"id":7,"name":"Himmel: checks before the main branch","rules":[]}]' > "$work/github/rulesets"
rule; says "a rule of ours that was switched off at GitHub is named, not blamed on missing rights" "is there but not in force"

fresh
jq -c '[{"merged_at":"2020-01-01T00:00:00Z","head":{"sha":"old"}}] + [range(5) | {"merged_at":"2026-12-0\(. + 1)T00:00:00Z","head":{"sha":"a"}}]' <<< null > "$work/github/pulls"
echo '{"check_runs":[{"name":"retired","app":null}]}' > "$work/github/runs-old"
rule; says "an old change that somebody touched lately does not count" "pull requests: only sometimes, tests"
fresh; : > "$work/github/empty"
if rule; then bad "a repository without a branch"; else says "a repository without a branch gets a sentence, no crash" "has no branch yet"; fi

mkdir -p "$work/home" "$work/cache" "$work/launchers" "$work/fixture/scripts"
git init -q "$work/fixture" && printf '.env\n' > "$work/fixture/.gitignore"
for s in adopt setup uninstall; do printf '#!/usr/bin/env bash\nexit 0\n' > "$work/fixture/scripts/$s.sh"; done
chmod 755 "$work/fixture/scripts/"*.sh
himmelctl_in_fixture() {
  ( cd "$work/project" && PTY_INPUT="$1
" HOME="$work/home" CLAUDE_CONFIG_DIR="$work/home/.claude" HIMMELCTL_CACHE_DIR="$work/cache" HIMMELCTL_BIN_DIR="$work/launchers" HIMMEL_LUNA_CONFIG_PATH="$work/cache/luna-config.json" HIMMEL_PROVENANCE_DIR="$work/cache/records" HIMMELCTL_REPO_ROOT="$work/fixture" HIMMELCTL_UI_HANDOFF=0 HIMMELCTL_OPERATOR_PROC="$root/scripts/himmelctl/test/fixtures/operator-proc-clean" python3 "$root/scripts/himmelctl/test/pty-run.py" 120 node "$root/scripts/himmelctl/bin.js" "${@:2}" ) > "$work/out" 2>&1
}
fresh
himmelctl_in_fixture y install --scope project
says "the documented install asks in the user's own terminal" "GitHub has a Merge button. Shall Himmel lock it while a test is red? Then nobody can merge a change with a red test by accident, not even you. Every change then goes through a pull request. You can unlock it at any time."
if [ "$(rules)" = 1 ]; then ok "and a yes there sets the rule"; else bad "the yes at the install"; fi
HIMMELCTL_CACHE_DIR="$work/cache" node "$root/scripts/himmelctl/lib/state.js" add-target "$work/project" > "$work/out" 2>&1 || bad "the project is not on the list"
himmelctl_in_fixture "" uninstall --yes
says "taking Himmel off the computer says where the rule can be taken out" "To take it out: https://github.com/someone/thing/settings/rules"

fresh; : > "$work/github/free"
if rule; then says "a private project on the free plan gets a sentence" "only with a paid plan"; else bad "the free plan is an error"; fi
fresh; echo '{"check_runs":[]}' > "$work/github/runs-a"
rule; says "without checks it says what is missing" "nothing that GitHub could wait for"
fresh; echo WRITE > "$work/github/permission"
in_terminal y set; says "who is no admin is told so" "Only an admin"
if [ "$(rules)" = 0 ]; then ok "and nothing is set"; else bad "set without the right"; fi
at="$work/local" rule; says "a project that is not on GitHub is told so" "not on GitHub"

[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
echo "ALL PASS"
