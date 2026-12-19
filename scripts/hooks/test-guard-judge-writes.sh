#!/usr/bin/env bash
# Tests for guard-judge-writes.sh: a judge session
# (HIMMEL_CONSOLE_JUDGE=1, exported by headed-arm-worker.sh --judge) is denied
# every outward or mutating transition — push, PR create/comment/review/merge,
# the merge and GO scripts, Jira writes, inbox sends, a foreign MCP tool, and an
# Edit/Write outside its verdict and scratch dirs — while its reads and its
# verdict write pass. Every row runs twice: with the marker (expect the row's
# rc) and without it (expect a silent allow), pinning the marker-gated no-op.
#
# Usage: bash scripts/hooks/test-guard-judge-writes.sh
#
# Platform guard: any POSIX bash 3.2+. Pure bash + jq over a temp sandbox; the
# judge lane (headed-arm-worker.sh --judge) is Linux-only.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOK="$SCRIPT_DIR/guard-judge-writes.sh"

BASH_ABS=$(command -v bash)
[ -n "$BASH_ABS" ] || { echo "FATAL: cannot resolve bash on PATH" >&2; exit 1; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/judge-guard-test.XXXXXX")" || { echo "FATAL: mktemp failed" >&2; exit 1; }
TMP="$(cd "$TMP" && pwd -P)"
trap 'rm -rf "$TMP"' EXIT

FAKE_HOME="$TMP/home"
ROOT="$TMP/handovers"
REPO="$TMP/repo"
mkdir -p "$FAKE_HOME/.cache/himmel/verdicts/J1/scratch" "$ROOT/u/himmel/verdicts/J1" "$ROOT/u/himmel/verdicts/J2" "$ROOT/u/himmel/verdicts/J10" "$ROOT/inbox" "$ROOT/u/himmel/inbox" "$REPO/scripts"
ln -s "$REPO/scripts" "$ROOT/u/himmel/verdicts/J1/escape"
ln -s "$TMP/no-such-dir/x.md" "$ROOT/u/himmel/verdicts/J1/dangling"
OWN_DOC="$ROOT/u/himmel/PROJ-1-judge-J1-2026-10-06.md"
OWN_QID=J1
TMP_SCRATCH="/tmp/claude-$(id -u)"
# shellcheck disable=SC2174 # /tmp exists; -m must apply to the scratch dir itself
mkdir -p -m 700 "$TMP_SCRATCH"

pass=0
fail=0

run() {
    local payload="$1" marker="$2" rc
    if [ "$marker" = "1" ]; then
        printf '%s' "$payload" | env HOME="$FAKE_HOME" HANDOVER_DIR="$ROOT" HIMMEL_CONSOLE_JUDGE=1 HIMMEL_CONSOLE_JUDGE_DOC="$OWN_DOC" HIMMEL_CONSOLE_JUDGE_QID="$OWN_QID" "$BASH_ABS" "$HOOK" >/dev/null 2>&1
    else
        printf '%s' "$payload" | env -u HIMMEL_CONSOLE_JUDGE HOME="$FAKE_HOME" HANDOVER_DIR="$ROOT" "$BASH_ABS" "$HOOK" >/dev/null 2>&1
    fi
    rc=$?
    printf '%s' "$rc"
}

row_bound() {
    local got
    printf '%s' "$3" | env HOME="$FAKE_HOME" HANDOVER_DIR="$ROOT" HIMMEL_CONSOLE_JUDGE=1 HIMMEL_CONSOLE_JUDGE_DOC="$4" HIMMEL_CONSOLE_JUDGE_QID="$5" "$BASH_ABS" "$HOOK" >/dev/null 2>&1
    got=$?
    if [ "$got" = "$2" ]; then
        echo "ok   judge: $1 (rc=$got)"; pass=$((pass + 1))
    else
        echo "FAIL judge: $1 — expected rc=$2, got rc=$got"; fail=$((fail + 1))
    fi
}

row() {
    local label="$1" want="$2" payload="$3" got
    got=$(run "$payload" 1)
    if [ "$got" = "$want" ]; then
        echo "ok   judge: $label (rc=$got)"; pass=$((pass + 1))
    else
        echo "FAIL judge: $label — expected rc=$want, got rc=$got"; fail=$((fail + 1))
    fi
    got=$(run "$payload" 0)
    if [ "$got" = "0" ]; then
        echo "ok   normal session: $label (rc=0)"; pass=$((pass + 1))
    else
        echo "FAIL normal session: $label — expected rc=0, got rc=$got"; fail=$((fail + 1))
    fi
}

bash_payload() { jq -nc --arg c "$1" '{tool_name:"Bash", tool_input:{command:$c}}'; }
file_payload() { jq -nc --arg t "$1" --arg p "$2" '{tool_name:$t, tool_input:{file_path:$p, content:"x"}}'; }
mcp_payload() { jq -nc --arg t "$1" '{tool_name:$t, tool_input:{}}'; }

row "git push" 2 "$(bash_payload 'git push origin HEAD')"
row "absolute-path git push" 2 "$(bash_payload '/usr/bin/git push origin HEAD')"
row "git -C <dir> push" 2 "$(bash_payload "git -C $REPO push -u origin fix/x")"
row "gh pr create" 2 "$(bash_payload 'gh pr create --title t --body-file b.md')"
row "absolute-path gh pr merge" 2 "$(bash_payload '/usr/bin/gh pr merge 12 --squash')"
row "gh pr comment" 2 "$(bash_payload 'gh pr comment 12 --body-file b.md')"
row "gh pr review" 2 "$(bash_payload 'gh pr review 12 --approve')"
row "gh pr merge" 2 "$(bash_payload 'gh pr merge 12 --squash')"
row "gh api POST comment" 2 "$(bash_payload 'gh api repos/o/r/issues/12/comments -f body=x')"
row "worker-pr-open.sh" 2 "$(bash_payload 'bash scripts/lanes/worker-pr-open.sh t.txt b.md')"
row "merge-on-green.sh" 2 "$(bash_payload 'bash /repo/scripts/handover/merge-on-green.sh')"
row "go.sh through chief-kit" 2 "$(bash_payload 'bash scripts/handover/chief-kit/go.sh 12 abc')"
row "jira create" 2 "$(bash_payload 'node /repo/scripts/jira/dist/index.js create --type Task --summary s')"
row "jira comment" 2 "$(bash_payload 'node /repo/scripts/jira/dist/index.js comment PROJ-1 --comment-file c.md')"
row "jira transition" 2 "$(bash_payload 'node /repo/scripts/jira/dist/index.js transition PROJ-1 Done')"
row "worker-jira-status.sh" 2 "$(bash_payload 'bash scripts/handover/chief-kit/worker-jira-status.sh PROJ-1 Done')"
row "foreign MCP write" 2 "$(mcp_payload 'mcp__claude_ai_Slack__slack_send_message')"
row "inbox-send.sh" 2 "$(bash_payload 'bash scripts/handover/chief-kit/inbox-send.sh --to c --file m.md')"
row "marker named in command" 2 "$(bash_payload 'env -u HIMMEL_CONSOLE_JUDGE bash x.sh')"
for pin_cmd in 'env -u HIMMEL_CONSOLE_JUDGE_NOVERDICT bash x.sh' 'unset HIMMEL_CONSOLE_JUDGE_NOVERDICT; bash x.sh'; do
    pin_out=$(bash_payload "$pin_cmd" | env HOME="$FAKE_HOME" HANDOVER_DIR="$ROOT" HIMMEL_CONSOLE_JUDGE=1 HIMMEL_CONSOLE_JUDGE_DOC="$OWN_DOC" HIMMEL_CONSOLE_JUDGE_QID="$OWN_QID" "$BASH_ABS" "$HOOK" 2>/dev/null)
    pin_rc=$?
    case "$pin_rc:$pin_out" in
        2:*'"permissionDecision":"deny"'*'marker-override'*) echo "ok   judge: desk marker dropped is denied as marker-override ($pin_cmd)"; pass=$((pass + 1)) ;;
        *) echo "FAIL judge: desk marker dropped ($pin_cmd) — want rc 2 and a marker-override deny, got rc=$pin_rc: $pin_out"; fail=$((fail + 1)) ;;
    esac
done
row "bun x oxlint" 2 "$(bash_payload 'bun x oxlint .')"
row "bunx" 2 "$(bash_payload 'bunx oxlint@1.88.0 .')"
row "npx" 2 "$(bash_payload 'npx prettier --check .')"
row "npm install" 2 "$(bash_payload 'npm install left-pad')"
row "npm i" 2 "$(bash_payload 'npm i left-pad')"
row "pip install" 2 "$(bash_payload 'pip install requests')"
row "python3 -m pip install" 2 "$(bash_payload 'python3 -m pip install requests')"
row "uvx" 2 "$(bash_payload 'uvx ruff check .')"
row "npm exec" 2 "$(bash_payload 'npm exec --yes --package=left-pad -- node x.js')"
row "npm x" 2 "$(bash_payload 'npm x prettier --check .')"
row "npm add" 2 "$(bash_payload 'npm add left-pad')"
row "bun add" 2 "$(bash_payload 'bun add left-pad')"
row "bun install" 2 "$(bash_payload 'bun install')"
row "uv tool run" 2 "$(bash_payload 'uv tool run ruff check .')"
row "uv pip install" 2 "$(bash_payload 'uv pip install requests')"
row "uv run --with" 2 "$(bash_payload 'uv run --with ruff ruff check .')"
row "npm init" 2 "$(bash_payload 'npm init vite@latest app')"
row "npm create" 2 "$(bash_payload 'npm create vite@latest app')"
row "npm in" 2 "$(bash_payload 'npm in left-pad')"
row "npm ins" 2 "$(bash_payload 'npm ins left-pad')"
row "npm inst" 2 "$(bash_payload 'npm inst left-pad')"
row "npm isntall" 2 "$(bash_payload 'npm isntall left-pad')"
row "npm ci" 2 "$(bash_payload 'npm ci')"
row "bun create" 2 "$(bash_payload 'bun create vite app')"
row "pip download" 2 "$(bash_payload 'pip download requests')"
row "cargo install" 2 "$(bash_payload 'cargo install ripgrep')"
row "uv run -w" 2 "$(bash_payload 'uv run -w ruff ruff check .')"
for v in insta instal isnt isnta isntal it cit sit ic install-clean innit ini cre exe; do
    row "npm $v" 2 "$(bash_payload "npm $v left-pad")"
done
row "bun a" 2 "$(bash_payload 'bun a left-pad')"
row "bun c" 2 "$(bash_payload 'bun c vite app')"
row "npm global flag value shadows the subcommand" 2 "$(bash_payload 'npm --prefix run install left-pad')"
row "bun global flag before the subcommand" 2 "$(bash_payload 'bun --cwd run add left-pad')"
row "bun -v before the subcommand" 2 "$(bash_payload 'bun -v add left-pad')"
row "uv run grouped short flags with w" 2 "$(bash_payload 'uv run -qw ruff ruff check .')"
row "an installed tool run by its own name" 0 "$(bash_payload 'oxlint --version')"
row "npm ls read" 0 "$(bash_payload 'npm ls --depth=0')"
row "npm view read" 0 "$(bash_payload 'npm view left-pad version')"
row "npm run script" 0 "$(bash_payload 'npm run lint')"
row "npm test" 0 "$(bash_payload 'npm test')"
row "npm --version" 0 "$(bash_payload 'npm --version')"
row "bun run script" 0 "$(bash_payload 'bun run lint')"
row "bun test" 0 "$(bash_payload 'bun test scripts/x.test.ts')"
row "bun runs a script file" 0 "$(bash_payload 'bun scripts/x.ts --flag')"
row "uv run without --with" 0 "$(bash_payload 'uv run pytest -q')"

sub_row() {
    local label="$1" want="$2" payload="$3" got
    got=$(run "$payload" 0)
    if [ "$got" = "$want" ]; then
        echo "ok   subagent: $label (rc=$got)"; pass=$((pass + 1))
    else
        echo "FAIL subagent: $label — expected rc=$want, got rc=$got"; fail=$((fail + 1))
    fi
}
agent_bash_payload() { jq -nc --arg a "$1" --arg c "$2" '{agent_type:$a, agent_id:"a1", tool_name:"Bash", tool_input:{command:$c}}'; }
sub_row "judge-ro runs bun x oxlint" 2 "$(agent_bash_payload judge-ro 'bun x oxlint .')"
sub_row "judge runs npx" 2 "$(agent_bash_payload judge 'npx prettier --check .')"
sub_row "plugin-namespaced judge-ro runs uvx" 2 "$(agent_bash_payload himmel-ops:judge-ro 'uvx ruff check .')"
sub_row "judge-ro reads git log" 0 "$(agent_bash_payload judge-ro 'git log -p -- package.json')"
for sub_agent in judge judge-ro himmel-ops:judge himmel-ops:judge-ro; do
    sub_row "$sub_agent runs chief-kit/go.sh" 2 "$(agent_bash_payload "$sub_agent" 'bash scripts/handover/chief-kit/go.sh 12 abc')"
    sub_row "$sub_agent runs merge-on-green.sh" 2 "$(agent_bash_payload "$sub_agent" 'bash scripts/handover/merge-on-green.sh')"
    sub_row "$sub_agent runs worker-pr-open.sh" 2 "$(agent_bash_payload "$sub_agent" 'bash scripts/lanes/worker-pr-open.sh t.txt b.md')"
    sub_row "$sub_agent runs git push" 2 "$(agent_bash_payload "$sub_agent" 'git push origin HEAD')"
    sub_row "$sub_agent runs gh pr merge" 2 "$(agent_bash_payload "$sub_agent" 'gh pr merge 12 --squash')"
    sub_row "$sub_agent runs jira transition" 2 "$(agent_bash_payload "$sub_agent" 'node scripts/jira/dist/index.js transition PROJ-1 Done')"
    sub_row "$sub_agent runs bunx" 2 "$(agent_bash_payload "$sub_agent" 'bunx oxlint .')"
    sub_row "$sub_agent reads git diff" 0 "$(agent_bash_payload "$sub_agent" 'git diff')"
    sub_row "$sub_agent reads git show" 0 "$(agent_bash_payload "$sub_agent" 'git show HEAD')"
    sub_row "$sub_agent reads gh pr view" 0 "$(agent_bash_payload "$sub_agent" 'gh pr view 12')"
    sub_row "$sub_agent reads jira get" 0 "$(agent_bash_payload "$sub_agent" 'node scripts/jira/dist/index.js get PROJ-1')"
done
sub_row "judge-ro unparseable payload" 2 '{"agent_type":"judge-ro","tool_name":'
sub_row "no agent_type runs bun x oxlint" 0 "$(bash_payload 'bun x oxlint .')"
sub_row "another subagent runs bun x oxlint" 0 "$(agent_bash_payload general-purpose 'bun x oxlint .')"
row "Write into a repo file" 2 "$(file_payload Write "$REPO/scripts/x.sh")"
row "Edit a repo file" 2 "$(file_payload Edit "$REPO/scripts/x.sh")"
row "Write into the inbox" 2 "$(file_payload Write "$ROOT/inbox/m.md")"
row "Write into a nested inbox" 2 "$(file_payload Write "$ROOT/u/himmel/inbox/x-judge-J1.md")"
row "Write through a symlink out of verdicts" 2 "$(file_payload Write "$ROOT/u/himmel/verdicts/J1/escape/x.sh")"
row "Write with a .. segment" 2 "$(file_payload Write "$ROOT/u/himmel/verdicts/J1/../../x.md")"
row "malformed payload" 2 'not json'
row "another judge's doc" 2 "$(file_payload Write "$ROOT/u/himmel/PROJ-2-judge-J2-2026-10-06.md")"
row "another qid's verdict file" 2 "$(file_payload Write "$ROOT/u/himmel/verdicts/J2/PROJ-2-judge-J2.md")"
row "a qid that only prefixes the own one" 2 "$(file_payload Write "$ROOT/u/himmel/verdicts/J10/x.md")"
row_bound "missing doc binding denies the own doc" 2 "$(file_payload Write "$OWN_DOC")" "" "$OWN_QID"
row_bound "missing qid binding denies the own verdict" 2 "$(file_payload Write "$ROOT/u/himmel/verdicts/J1/v.md")" "$OWN_DOC" ""
row_bound "a qid with a slash denies" 2 "$(file_payload Write "$ROOT/u/himmel/verdicts/J1/v.md")" "$OWN_DOC" "J1/.."
row_bound "a relative doc binding denies" 2 "$(file_payload Write "$OWN_DOC")" "PROJ-1-judge-J1-2026-10-06.md" "$OWN_QID"
row "Write to a dangling symlink" 2 "$(file_payload Write "$ROOT/u/himmel/verdicts/J1/dangling")"
row "verdict file write" 0 "$(file_payload Write "$ROOT/u/himmel/verdicts/J1/PROJ-1-judge-J1.md")"
row "scratch write under ~/.cache" 0 "$(file_payload Write "$FAKE_HOME/.cache/himmel/verdicts/J1/scratch/notes.md")"
row "own judge doc write" 0 "$(file_payload Edit "$ROOT/u/himmel/PROJ-1-judge-J1-2026-10-06.md")"
row "own successor brief (qid + b) write" 0 "$(file_payload Write "$ROOT/u/himmel/PROJ-1-judge-J1b-2026-10-06.md")"
row "a successor of another qid" 2 "$(file_payload Write "$ROOT/u/himmel/PROJ-2-judge-J2b-2026-10-06.md")"
row "a second-generation successor (qid + bb)" 2 "$(file_payload Write "$ROOT/u/himmel/PROJ-1-judge-J1bb-2026-10-06.md")"
row "a successor name in another directory" 2 "$(file_payload Write "$ROOT/PROJ-1-judge-J1b-2026-10-06.md")"
row "an arbitrary judge doc under the root" 2 "$(file_payload Write "$ROOT/u/himmel/PROJ-1-judge-X-2026-10-06.md")"
row_bound "missing doc binding denies the successor" 2 "$(file_payload Write "$ROOT/u/himmel/PROJ-1-judge-J1b-2026-10-06.md")" "" "$OWN_QID"
row_bound "missing qid binding denies the successor" 2 "$(file_payload Write "$ROOT/u/himmel/PROJ-1-judge-J1b-2026-10-06.md")" "$OWN_DOC" ""
SUCC_NL="$ROOT/u/himmel/PROJ-1-judge-J1b-2026-10-06.md"$'\n'
ln -s "$SUCC_NL" "$ROOT/u/himmel/verdicts/J1/nl-link"
row "successor name with a trailing newline" 2 "$(file_payload Write "$SUCC_NL")"
row "own doc with a trailing newline" 2 "$(file_payload Write "$OWN_DOC"$'\n')"
row "symlink to the successor name plus a newline" 2 "$(file_payload Write "$ROOT/u/himmel/verdicts/J1/nl-link")"
row_bound "a doc binding with a trailing newline denies the successor" 2 "$(file_payload Write "$ROOT/u/himmel/PROJ-1-judge-J1b-2026-10-06.md")" "$OWN_DOC"$'\n' "$OWN_QID"
row_bound "a doc binding with a trailing newline denies the own doc" 2 "$(file_payload Write "$OWN_DOC")" "$OWN_DOC"$'\n' "$OWN_QID"
LONG_NAME=$(printf 'a%.0s' $(seq 1 300))
row_bound "an unresolvable doc binding with a trailing newline denies the successor" 2 "$(file_payload Write "$ROOT/u/himmel/PROJ-1-judge-J1b-$LONG_NAME.md")" "$ROOT/u/himmel/PROJ-1-judge-J1-$LONG_NAME.md"$'\n' "$OWN_QID"
row "scratch write under /tmp/claude-<uid>" 0 "$(file_payload Write "$TMP_SCRATCH/judge-guard-test-$$.md")"
export HIMMEL_TMP_ROOT="$TMP/disk"
mkdir -p "$TMP/disk/claude-$(id -u)/j9801" "$TMP/disk/claude-$(id -u)-x/j9801"
ln -s "$REPO/scripts" "$TMP/disk/claude-$(id -u)/out"
row "judge dir write under the disk temp root claude-<uid>" 0 "$(file_payload Write "$TMP/disk/claude-$(id -u)/j9801/evidence.md")"
row "a sibling of the disk root claude-<uid> denies" 2 "$(file_payload Write "$TMP/disk/claude-$(id -u)-x/j9801/evidence.md")"
row "the disk temp root itself denies" 2 "$(file_payload Write "$TMP/disk/evidence.md")"
row "a symlink out of the disk root claude-<uid> denies" 2 "$(file_payload Write "$TMP/disk/claude-$(id -u)/out/x.md")"
row "a .. segment out of the disk root denies" 2 "$(file_payload Write "$TMP/disk/claude-$(id -u)/../x.md")"
mkdir -p "$TMP/disk2" "$TMP/linkroot/j9801"
ln -s "$TMP/linkroot" "$TMP/disk2/claude-$(id -u)" || { echo "FATAL: cannot link the symlinked root fixture" >&2; exit 1; }
[ -d "$TMP/disk2/claude-$(id -u)/j9801" ] || { echo "FATAL: the symlinked root fixture does not reach linkroot/j9801" >&2; exit 1; }
HIMMEL_TMP_ROOT="$TMP/disk2" row "a symlinked claude-<uid> root under the disk root denies" 2 "$(file_payload Write "$TMP/disk2/claude-$(id -u)/j9801/evidence.md")"
mkdir -p "$TMP/d3/new/claude-$(id -u)/j9" "$TMP/d3/sp ace/claude-$(id -u)/j9" "$TMP/d3/claude-$(id -u)/j9"
agree() {
    local label="$1" v="$2" unk="${3:-} " want
    # shellcheck source=../lib/himmel-tmp.sh
    # shellcheck disable=SC1091
    want=$(export HIMMEL_TMP_ROOT="$v" HIMMEL_TMP_FSTYPE_UNKNOWN="${unk% }"; . "$SCRIPT_DIR/../lib/himmel-tmp.sh"; if himmel_tmp_root >/dev/null; then echo 0; else echo 2; fi)
    HIMMEL_TMP_ROOT="$v" HIMMEL_TMP_FSTYPE_UNKNOWN="${unk% }" row "fence agrees with himmel-tmp.sh on $label" "$want" "$(file_payload Write "${v%/}/claude-$(id -u)/j9/e.md")"
}
agree "a plain disk root" "$TMP/d3"
agree "a not yet created child" "$TMP/d3/new"
agree "a double slash" "$TMP/d3//new"
agree "a dot segment" "$TMP/d3/./new"
agree "a space in the path" "$TMP/d3/sp ace"
agree "a relative root" "relative/scratch"
agree "the filesystem root" "/"
agree "an unreadable filesystem type" "$TMP/d3" 1
unset HIMMEL_TMP_ROOT
row "git log read" 0 "$(bash_payload 'git log -1 --format=%H')"
row "gh pr view read" 0 "$(bash_payload 'gh pr view 12 --json state')"
row "gh pr diff read" 0 "$(bash_payload 'gh pr diff 12')"
row "jira get read" 0 "$(bash_payload 'node /repo/scripts/jira/dist/index.js get PROJ-1')"
row "append-results bullet" 0 "$(bash_payload 'bash scripts/handover/chief-kit/append-results.sh d.md "LIVE x"')"
row "qmd MCP read" 0 "$(mcp_payload 'mcp__qmd__query')"
row "Read tool" 0 "$(jq -nc '{tool_name:"Read", tool_input:{file_path:"/etc/hostname"}}')"

REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
if cmp -s "$HOOK" "$REPO_ROOT/marketplace/plugins/himmel-ops/hooks/guard-judge-writes.sh"; then
    echo "ok   plugin twin is byte-identical"; pass=$((pass + 1))
else
    echo "FAIL plugin twin differs from the repo copy"; fail=$((fail + 1))
fi
for doc in .claude/agents/judge-ro.md .claude/agents/judge.md docs/handover/judge-brief-template.md; do
    if grep -qF 'Never fetch or run a package that is not already installed' "$REPO_ROOT/$doc"; then
        echo "ok   doc: $doc carries the no-fetch rule"; pass=$((pass + 1))
    else
        echo "FAIL doc: $doc lacks the no-fetch rule"; fail=$((fail + 1))
    fi
done

echo
echo "RESULTS: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
