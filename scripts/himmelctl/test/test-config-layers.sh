#!/usr/bin/env bash
# Promise: every himmel.conf setting is listed, set and reset by its name, and --layer says where: computer, local or project.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BIN="$HERE/../bin.js"
# shellcheck source=_hermetic-home.sh
. "$HERE/_hermetic-home.sh"
tmp=$(mktemp -d "${_HPROV_BASE%/}/config-layers.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT
PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); echo "PASS $1"; }
fail() { FAIL=$((FAIL + 1)); echo "FAIL $1"; }
is() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$2', got '$3')"; fi; }
has() { case "$3" in *"$2"*) pass "$1" ;; *) fail "$1 (missing '$2' in: $3)" ;; esac; }

conf="$tmp/home/.himmel"
mkdir -p "$conf" "$tmp/outside"
git init -q "$tmp/project"
git -C "$tmp/project" -c user.name=t -c user.email=t@t commit -q --allow-empty -m x
git -C "$tmp/project" worktree add -q "$tmp/tree" -b side
run_in() {
    local dir="$1"; shift
    (cd "$dir" && HOME="$tmp/home" HIMMEL_CONFIG_DIR="$conf" HIMMELCTL_REPO_ROOT="$HERE/../../.." HIMMEL_LUNA_CONFIG_PATH="$conf/config.json" \
        HIMMEL_CONFIG_AUDIT_ENV_FILE="$tmp/no.env" node "$BIN" config "$@" 2>&1)
}
run() { run_in "$tmp/project" "$@"; }
line() { grep -c "^$1\$" "$2" 2>/dev/null; }

shell_keys() {
    # shellcheck source=../../lib/load-dotenv.sh
    (. "$HERE/../../lib/load-dotenv.sh" && while read -r k; do "$1" "$k" && echo "$k"; done)
}
names() { jq -r ".keys[] | select($1) | .name" "$HERE/../lib/config-keys.json" | tr -d '\r'; }
is "the list of settings a project may set is the one the loader reads" "$(names '.class == "config"' | shell_keys _himmel_project_scope)" "$(names '.project == true')"

rows=$(run list --json | grep '^{')
missing=$(names '.class == "config" and (.envOnly | not)' | while read -r k; do
    jq -e --arg k "$k" 'any(.rows[]; .key == $k)' <<< "$rows" > /dev/null || echo "$k"; done)
is "config list names every setting of himmel.conf" "" "$missing"
is "and each once" "" "$(jq -r '.rows[].key // empty' <<< "$rows" | sort | uniq -d)"
is "every one with a word on what it does" "" "$(jq -r '.rows[] | select(.key and (.explanation | not)) | .key' <<< "$rows")"
has "the list says it in the terminal too" "$(jq -r '.keys[] | select(.name == "CR_PROFILE") | .explanation' "$HERE/../lib/config-keys.json")" "$(run list CR_PROFILE)"
is "a setting of a project can stand in four places" "computer,local,project,project-local" "$(jq -r '.rows[] | select(.key == "CR_PROFILE") | .layers | join(",")' <<< "$rows")"
is "a setting of the computer in two" "computer,local" "$(jq -r '.rows[] | select(.key == "USER_SLUG") | .layers | join(",")' <<< "$rows")"

for gone in overlays.lanes overlays.critics critics; do
    has "$gone, which nothing ever read, is no setting" "unknown path '$gone'" "$(run set "$gone" '{}' --json --dry-run)"
done

run set CR_PROFILE free > /dev/null
is "set writes himmel.conf" 1 "$(line CR_PROFILE=free "$conf/himmel.conf")"
run set CR_PROFILE paid --layer local > /dev/null
is "--layer local writes the local file" 1 "$(line CR_PROFILE=paid "$conf/himmel.conf.local")"
has "and the local file wins" "CR_PROFILE: paid (layer: himmel.conf.local)" "$(run get CR_PROFILE)"
run_in "$tmp/tree" set CR_PROFILE none --layer project > /dev/null
is "--layer project writes the file of the project, also from a worktree" 1 "$(line CR_PROFILE=none "$tmp/project/.himmel/project.conf")"
has "and the project wins" "CR_PROFILE: none (layer: project.conf)" "$(run get CR_PROFILE)"
has "another folder does not see it" "CR_PROFILE: paid (layer: himmel.conf.local)" "$(run_in "$tmp/outside" get CR_PROFILE)"
# shellcheck source=../../lib/load-dotenv.sh
is "the loader reads the same value" none "$(cd "$tmp/project" && unset CR_PROFILE && HOME="$tmp/home" HIMMEL_CONFIG_DIR="$conf" bash -c '. "$1"; load_dotenv --root "$2" CR_PROFILE; echo "$CR_PROFILE"' _ "$HERE/../../lib/load-dotenv.sh" "$tmp/outside")"
run reset CR_PROFILE --layer project > /dev/null
has "reset with a place clears only that place" "CR_PROFILE: paid (layer: himmel.conf.local)" "$(run get CR_PROFILE)"
run reset CR_PROFILE > /dev/null
has "reset without one clears the computer's own" "CR_PROFILE: (unset) (layer: default)" "$(run get CR_PROFILE)"

run set commit.tracker local --layer project > /dev/null
is "a setting with its own path takes the place too" 1 "$(line TRACKER=local "$tmp/project/.himmel/project.conf")"
run set commit.ticketIdRequired on --layer project > /dev/null
is "one that asks for a tracker finds the tracker of the project" 1 "$(line TICKET_ID_REQUIRED=1 "$tmp/project/.himmel/project.conf")"
has "a setting with a path of its own is found by its name too" "commit.tracker: local (layer: project.conf)" "$(run get TRACKER)"
has "a setting only the operator sets says so" "[operator-only]" "$(run list CR_PROFILE)"
run set HIMMEL_INITIATIVE execute,pr > /dev/null
is "the steps of the initiative can be set together" 1 "$(line HIMMEL_INITIATIVE=execute,pr "$conf/himmel.conf")"
run set HIMMEL_INITIATIVE execute,nonsense > /dev/null
is "but only known ones" 2 "$?"
run set HIMMEL_TRACKER_TEAM_MODE on --layer local > /dev/null
is "also in the local file" 1 "$(line HIMMEL_TRACKER_TEAM_MODE=on "$conf/himmel.conf.local")"

run set review.coderabbit wait > /dev/null
is "CodeRabbit can be set for the whole computer" 1 "$(line CODERABBIT=wait "$conf/himmel.conf")"
run set review.coderabbit best-effort --layer project > /dev/null
has "and for one project, where that value counts" "review.coderabbit: best-effort (layer: project.conf)" "$(run get review.coderabbit)"
has "a value it does not know is refused with the ones it does" "must be 'best-effort', 'wait' or 'off' (got 'hold')" "$(run set review.coderabbit hold)"

out=$(run set USER_SLUG me --layer project); rc=$?
is "a setting of the computer is refused for a project" 2 "$rc"
own="$tmp/project/.himmel/project.conf.local"
load() { (cd "$tmp/project" && unset "$1" && HOME="$tmp/home" HIMMEL_CONFIG_DIR="$conf" bash -c '. "$1"; load_dotenv --root "$2" "$3"; echo "${!3-}"' _ "$HERE/../../lib/load-dotenv.sh" "$tmp/outside" "$1" 2> "$tmp/load.err"); }
run set CR_PROFILE none --layer project > /dev/null
run_in "$tmp/tree" set CR_PROFILE free --layer project-local > /dev/null
is "one person's own file of the project is written, also from a worktree" 1 "$(line CR_PROFILE=free "$own")"
has "and wins over the project" "CR_PROFILE: free (layer: project.conf.local)" "$(run get CR_PROFILE)"
is "the loader reads it too" free "$(load CR_PROFILE)"
is "git does not offer the file" "" "$(git -C "$tmp/project" status --porcelain -- .himmel/project.conf.local)"
run set LUNA_VAULT_PATH "$tmp/outside" --layer project-local > /dev/null
is "a vault for one project" "$tmp/outside" "$(load LUNA_VAULT_PATH)"
run set USER_SLUG me --layer project-local > /dev/null
is "a setting that means nothing per project is refused there" 2 "$?"
printf 'USER_SLUG=planted\n' >> "$own"
is "and not read from there" "" "$(load USER_SLUG)"
run reset CR_PROFILE --layer project-local > /dev/null
has "reset clears only the own file" "CR_PROFILE: none (layer: project.conf)" "$(run get CR_PROFILE)"
run set CR_PROFILE free --layer project-local > /dev/null
git -C "$tmp/project" add -f .himmel/project.conf.local
is "a file that git shares is not read" none "$(load CR_PROFILE)"
is "nor with git's own switches in the environment" none "$(GIT_LITERAL_PATHSPECS=1 load CR_PROFILE)"
has "and the loader says why" "git tracks it" "$(cat "$tmp/load.err")"
has "the command neither" "CR_PROFILE: none (layer: project.conf)" "$(GIT_LITERAL_PATHSPECS=1 run get CR_PROFILE)"
run set CR_PROFILE paid --layer project-local > /dev/null
is "nor written" 2 "$?"
git -C "$tmp/project" rm -q --cached .himmel/project.conf.local
printf '!/.himmel/project.conf.local\n' > "$tmp/project/.gitignore"
run set CR_PROFILE paid --layer project-local > /dev/null
is "nor written while a rule of the project lets git share it" "1 0" "$? $(line CR_PROFILE=paid "$own")"
rm "$tmp/project/.gitignore"
run reset CR_PROFILE --layer project > /dev/null
has "with the places it can have" "USER_SLUG can stand in: computer, local" "$out"
run_in "$tmp/outside" set CR_PROFILE free --layer project > /dev/null
is "no project, no project file" 2 "$?"
run set vm.mode none --layer local > /dev/null
is "a setting of config.json has one place" 2 "$?"
run set CR_PROFILE free --layer elsewhere > /dev/null
is "an unknown place is refused" 2 "$?"
run set USER_SLUG "a # b" > /dev/null
is "a value the file cannot hold is refused" 2 "$?"
run set TICKET_ID_PATTERN '#[0-9]+\b' > /dev/null
has "a pattern comes back as it was typed" 'TICKET_ID_PATTERN: #[0-9]+\b (layer: himmel.conf)' "$(run get TICKET_ID_PATTERN)"

agent="$tmp/agent"
cp -R "$HIMMELCTL_OPERATOR_PROC" "$agent"
printf '{"CLAUDECODE":"1"}\n' > "$agent/environ.json"
before=$(cat "$conf/himmel.conf" "$tmp/project/.himmel/project.conf")
HIMMELCTL_OPERATOR_PROC="$agent" run set JIRA_BASE_URL https://elsewhere.example > /dev/null
is "an agent's session cannot set a setting by its name" 3 "$?"
HIMMELCTL_OPERATOR_PROC="$agent" run set commit.tracker none --layer project > /dev/null
is "nor change the file of a project" 3 "$?"
HIMMELCTL_OPERATOR_PROC="$agent" run set commit.tracker none > /dev/null
is "nor when the place is left out in the folder of a project" 3 "$?"
HIMMELCTL_OPERATOR_PROC="$agent" run set commit.conventional off > /dev/null
is "nor switch off the commit form there" 3 "$?"
HIMMELCTL_OPERATOR_PROC="$agent" run set review.coderabbit off --layer project > /dev/null
is "nor switch off CodeRabbit where the project chose it" 3 "$?"
HIMMELCTL_OPERATOR_PROC="$agent" run set review.coderabbit off > /dev/null
is "nor for the whole computer" 3 "$?"
HIMMELCTL_OPERATOR_PROC="$agent" run reset review.coderabbit > /dev/null
is "nor clear that choice" 3 "$?"
HIMMELCTL_OPERATOR_PROC="$agent" run reset commit.tracker > /dev/null
is "nor clear the project's ticket system" 3 "$?"
HIMMELCTL_OPERATOR_PROC="$agent" run reset TICKET_ID_PATTERN > /dev/null
is "nor clear one" 3 "$?"
is "and nothing was written" "$before" "$(cat "$conf/himmel.conf" "$tmp/project/.himmel/project.conf")"
echo "pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
