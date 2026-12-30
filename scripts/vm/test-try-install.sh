#!/usr/bin/env bash
# Promise: try-install.sh is red on an install that stops halfway, green on one that refuses cleanly, and --check says whether the install files of a head were tried; no sandbox is started.
# Usage: bash scripts/vm/test-try-install.sh
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="${HIMMEL_TMP_ROOT:-$HOME/himmel_tmp}"
mkdir -p "$ROOT" || exit 1
WORK="$(mktemp -d "$ROOT/try-install-test.XXXXXX")" || exit 1
trap 'rm -rf "$WORK"' EXIT
export HOME="$WORK/home" TMPDIR="$WORK" GIT_CONFIG_NOSYSTEM=1
unset GIT_CONFIG_GLOBAL
mkdir -p "$HOME" "$WORK/bin"
printf '[user]\n\tname = t\n\temail = t@example.invalid\n[init]\n\tdefaultBranch = main\n' >"$HOME/.gitconfig"

fails=0 passes=0
row() {
    local text="$1"; shift
    if "$@"; then echo "PASS $text"; passes=$((passes + 1)); else echo "FAIL $text"; printf '%s\n' "${out:-}" | sed 's/^/    /'; fails=$((fails + 1)); fi
}
has() { grep -qF -- "$1" <<<"$out"; }
lacks() { ! has "$1"; }

cat >"$WORK/bin/npm" <<'STUB'
#!/usr/bin/env bash
while [ $# -gt 1 ]; do [ "$1" != --prefix ] || dir="$2"; shift; done
mkdir -p "$dir/node_modules/.bin"
cat >"$dir/node_modules/.bin/claude" <<CLAUDE
#!/usr/bin/env bash
case "\$1" in --version) echo "${1##*@} (Claude Code)" ;; plugin) cat "\$HOME/.claude/plugins" "\$PWD/.claude/plugins" 2>/dev/null ;; esac
CLAUDE
chmod +x "$dir/node_modules/.bin/claude"
STUB
chmod +x "$WORK/bin/npm"

TREE="$WORK/tree"
mkdir -p "$TREE/scripts" "$TREE/docs/setup"
printf '{"enabledPlugins":{"himmel-ops@himmel":true},"onDemandPlugins":{},"extraKnownMarketplaces":{}}\n' >"$TREE/docs/setup/settings-template.json"

guest() {
    cat >"$TREE/scripts/adopt.sh"
    out="$(cd "$TREE" && PATH="$WORK/bin:$PATH" bash "$HERE/try-install-guest.sh" "$@" 2>&1)"; rc=$?
}

guest account-current account-old account-silent project-old <<'ADOPT'
v="$(claude --version)"
case "$v" in stable*) ;; *) echo "ERROR: Claude Code is too old or unreadable" >&2; exit 1 ;; esac
mkdir -p "$HOME/.claude" && echo himmel-ops@himmel >"$HOME/.claude/plugins"
case "$*" in *--target*)
    t="${*: -2:1}"; mkdir -p "$t/.claude" && echo '{"enabledPlugins":{"himmel-ops@himmel":true}}' >"$t/.claude/settings.json" && git -C "$t" add -A && git -C "$t" commit -qm install --allow-empty ;;
esac
ADOPT
row "guest: an installer that refuses before it changes anything is green" test "$rc" -eq 0
row "guest: the old Claude Code was used for the first run" has "INFO account-old: first run exit 1"
row "guest: the version-less Claude Code was used for the first run" has "INFO account-silent: first run exit 1"
row "guest: the current Claude Code installs at once" has "PASS account-current: a first run that succeeds brings himmel-ops"

guest account-old <<'ADOPT'
mkdir -p "$HOME/.claude" && echo '{}' >"$HOME/.claude/settings.json"
case "$(claude --version)" in stable*) echo himmel-ops@himmel >"$HOME/.claude/plugins" ;; *) exit 1 ;; esac
ADOPT
row "guest: an install that stops halfway is red" test "$rc" -eq 1
row "guest: it names what the stopped run wrote" has "FAIL account-old: a first run that stops has changed nothing: home/.claude/settings.json and himmel-ops missing"

guest project-old <<'ADOPT'
target="${*: -2:1}"
case "$(claude --version)" in stable*) ;; *) echo x >"$target/.gitignore"; exit 1 ;; esac
mkdir -p "$HOME/.claude" && echo himmel-ops@himmel >"$HOME/.claude/plugins"
echo "  .gitignore already had uncommitted edits, so the install is not auto-committed (it would sweep them in)."
ADOPT
row "guest: a project left uncommitted by the second run is red" test "$rc" -eq 1
row "guest: it shows the file and the installer's own words" has "FAIL project-old: the second run leaves nothing uncommitted in the project: ?? .gitignore already had uncommitted edits"

guest account-old <<'ADOPT'
echo "ENOSPC: no space left on device"; exit 1
ADOPT
row "guest: a full disk is no verdict" test "$rc" -eq 3
guest account-current <<'ADOPT'
echo "ENOSPC: no space left on device"; ln -s /nowhere/log "$HOME/../run2.log"; exit 1
ADOPT
row "guest: a full disk is no verdict when the second log could not be made" test "$rc" -eq 3
guest account-current <<'ADOPT'
echo "fatal: unable to access the marketplace: Could not resolve host: github.com"; exit 1
ADOPT
row "guest: a failed network is no verdict" test "$rc" -eq 3
guest account-current account-old <<'ADOPT'
case "$HOME" in *account-current*) echo ETIMEDOUT; exit 1 ;; esac
case "$(claude --version)" in stable*) ;; *) echo x >"$HOME/left"; exit 1 ;; esac
echo "ETIMEDOUT, trying again"; mkdir -p "$HOME/.claude"; echo himmel-ops@himmel >"$HOME/.claude/plugins"
ADOPT
row "guest: a red stays red beside a retry that worked and a case without a verdict" test "$rc" -eq 1
row "guest: the other case says that it has no verdict" has "NO VERDICT account-current"
guest account-old <<'ADOPT'
case "$(claude --version)" in stable*) mkdir -p "$HOME/.claude" && echo himmel-ops@himmel >"$HOME/.claude/plugins" ;; *) ln -s /nowhere "$HOME/link"; touch -t 202001010000 "$HOME/hook"; exit 1 ;; esac
ADOPT
row "guest: a link and a file with an old date count as written" has "2 files written"
guest project-current <<'ADOPT'
mkdir -p "$HOME/.claude" && echo himmel-ops@himmel >"$HOME/.claude/plugins"; rm -rf "${*: -2:1}/.git"
ADOPT
row "guest: a project whose git no longer answers is red" has "FAIL project-current: the second run leaves nothing uncommitted in the project: git status failed"
guest account-older <<<''
row "guest: an unknown case is a usage error" test "$rc" -eq 2
guest account-old account-old <<<''
row "guest: a case named twice is a usage error" test "$rc" -eq 2
row "guest: it names the case given twice" has "case named twice: account-old"

mkdir -p "$HOME/try-install" && echo mine >"$HOME/try-install/keep"
guest account-current <<'ADOPT'
mkdir -p "$HOME/.claude" && echo himmel-ops@himmel >"$HOME/.claude/plugins"
ADOPT
row "guest: a folder it did not make is left alone" test -f "$HOME/try-install/keep"
guest account-old <<'ADOPT'
case "$(claude --version)" in stable*) mkdir -p "$HOME/.claude" && echo himmel-ops@himmel >"$HOME/.claude/plugins" ;; *) echo "Could not resolve host: github.com"; exit 1 ;; esac
ADOPT
row "guest: a failed network is no verdict when the retry works" test "$rc" -eq 3
guest account-old <<'ADOPT'
case "$(claude --version)" in stable*) mkdir -p "$HOME/.claude" && echo himmel-ops@himmel >"$HOME/.claude/plugins" ;; *) rm docs/setup/settings-template.json; exit 1 ;; esac
ADOPT
row "guest: a first run that deletes a file is red" test "$rc" -eq 1
row "guest: it names the deleted file" has "deleted: himmel/docs/setup/settings-template.json"
guest project-current <<'ADOPT'
t="${*: -2:1}"
mkdir -p "$t/.claude" && echo himmel-ops@himmel >"$t/.claude/plugins" && echo '{"enabledPlugins":{"himmel-ops@himmel":true}}' >"$t/.claude/settings.json" && git -C "$t" add -A && git -C "$t" commit -qm install --allow-empty
ADOPT
row "guest: a project's own plugin is looked for in the project" test "$rc" -eq 0
guest project-current <<'ADOPT'
mkdir -p "$HOME/.claude" && echo himmel-ops@himmel >"$HOME/.claude/plugins"
ADOPT
row "guest: an account install does not pass as a project install" test "$rc" -eq 1
row "guest: it says that the project does not enable himmel-ops" has "FAIL project-current: the project itself enables himmel-ops"

cat >"$WORK/pool" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$@" >"$TI_LOG"
echo '{"type":"stdout","data":"case output\n"}'
[ ! -f "$TI_EDIT" ] || cat "$TI_EDIT" >scripts/adopt.sh
exit "$(cat "$TI_RC")"
STUB
export TRY_INSTALL_POOL="$WORK/pool" TI_LOG="$WORK/log" TI_RC="$WORK/rc" TI_EDIT="$WORK/edit"
REPO="$WORK/repo"
git init -q "$REPO" && mkdir -p "$REPO/scripts/machine-setup" "$REPO/docs"
echo a >"$REPO/scripts/adopt.sh"
echo a >"$REPO/scripts/machine-setup/install-plugins.sh"
echo a >"$REPO/docs/x.md"
git -C "$REPO" add -A && git -C "$REPO" commit -qm base
git -C "$REPO" worktree add -q -b feat/x "$WORK/wt"
cd "$WORK/wt" || exit 1

host() { : >"$TI_LOG"; out="$(bash "$HERE/try-install.sh" "$@" 2>&1)"; rc=$?; }
sent() { grep -qxF -- "$1" "$TI_LOG"; }
commit() { git add -A && git commit -qm "$1"; }
check_head() { out="$(bash "$HERE/try-install.sh" --check main HEAD 2>&1)"; rc=$?; }

echo b >docs/x.md; commit docs
check_head
row "check: silent when no install file changed" test -z "$out"

echo b >scripts/adopt.sh
echo "not for git" >private.txt
echo 0 >"$TI_RC"
host --billed
row "host: green says how long it took" grep -qE "^try-install: GREEN after [0-9]+\.[0-9] min$" <<<"$out"
row "host: green exits 0" test "$rc" -eq 0
row "host: the sandbox gets the caller's worktree and consent" test "$(sed -n '1,8p' "$TI_LOG" | tr '\n' ' ')" = "run --billed --type default --wait-secs 600 --worktree $WORK/wt "
row "host: the sandbox output is shown as plain text" grep -qxF "case output" <<<"$out"
row "host: the worktree's own index is left alone" test -z "$(git diff --cached --name-only)"
blob="$(git hash-object private.txt)"
row "host: an untracked file does not get into the git store" test "$(git cat-file -t "$blob" 2>&1)" != blob
row "host: no scratch folder is left" test -z "$(ls -d "$WORK"/prim.* 2>/dev/null)"
rm private.txt
commit install
check_head
row "check: a run on the uncommitted edits counts for the commit of them" has "TRIED, green"
cd docs && check_head && cd ..
row "check: the same answer from a subfolder" has "TRIED, green"
echo t >scripts/machine-setup/test-install-plugins.sh; echo t >scripts/uninstall.sh; commit "test and uninstaller"
check_head
row "check: a later commit of files the recipe does not run keeps it" has "TRIED, green"
echo c >scripts/machine-setup/install-plugins.sh; commit "install again"
check_head
row "check: a later install edit is not tried" has "NOT TRIED"
row "check: it names the file and what to type" has "first scripts/adopt.sh). Run: bash scripts/vm/try-install.sh --billed"
row "check: it never fails the caller" test "$rc" -eq 0

echo 125 >"$TI_RC"; host --billed
row "host: a sandbox that could not run it is no verdict" test "$rc" -eq 3
check_head
row "check: no verdict is not a try" has "NOT TRIED"
echo 1 >"$TI_RC"; host --billed project-old
row "host: some cases only are not recorded" has "not recorded"
row "host: the named case is sent" sent project-old
host --billed
row "host: red exits 1" test "$rc" -eq 1
check_head
row "check: a red run is told as red" has "TRIED, RED"
echo 0 >"$TI_RC"; host --billed
check_head
row "check: the last run counts" has "TRIED, green"
row "check: green is not also red" lacks "RED"
echo d >"$TI_EDIT"; host --billed
row "host: an install file edited during the run is not recorded" has "not recorded: the install files changed"
host
sent --billed; row "host: without --billed no consent is sent" test $? -ne 0
host --keep
row "host: an unknown option is a usage error" test "$rc" -eq 2

echo "try-install: $passes passed, $fails failed"
[ "$fails" -eq 0 ]
