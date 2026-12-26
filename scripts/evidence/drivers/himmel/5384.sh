#!/usr/bin/env bash
# evidence: a Luna vault upgrade removes a retired Windows script that is unchanged from a shipped version, and keeps an edited one, also when git is told not to watch the file; the commit check accepts the three root rule files as they are, refuses a hand edit to one copy of the shared rules and refuses a GEMINI.md that no longer sends the reader to AGENTS.md.
# mutate: templates/luna-second-brain/scripts/upgrade.sh::retired_ps1_shipped "$rel" && git -C "$VAULT_DIR" rm -q
# not-shown: a live vault, the other 42 shipped versions, an untracked, linked or unreadable copy, and bash 3.2
# not-shown: the size limits of the check, and whether an agent follows the rules (https://github.com/yotamleo-org/Himmel)
# verify: fix
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup: $1"; exit 2; }

src="$PWD"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY
w="$(mktemp -d "${TMPDIR:?}/ev-5384.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

gate() {
    bash "$src/scripts/hooks/check-agents-md-fresh.sh" > "$w/out" 2>&1
    rc=$?
    sed 's/^/   /' "$w/out"
}

rule_files() (
    git init -q "$w/repo" || setup "no scratch repository"
    cp "$src/AGENTS.md" "$src/CLAUDE.md" "$src/GEMINI.md" "$w/repo/" || fail "a root rule file is missing"
    cd "$w/repo" || setup "no scratch folder"
    touch .himmel-dev
    git add AGENTS.md CLAUDE.md GEMINI.md || setup "the rule files were not staged"

    echo "1. the three files as they are"
    gate
    [ "$rc" -eq 0 ] || fail "the files of this version are refused"

    echo "2. one copy of the shared rules edited by hand"
    awk '{ print } $0 == "<!-- shared-rules:start -->" { print "An extra rule in one copy only." }' CLAUDE.md > "$w/edited" || setup "no edit"
    cp "$w/edited" CLAUDE.md || setup "the edit was not written"
    git add CLAUDE.md || setup "the edit was not staged"
    gate
    [ "$rc" -eq 1 ] || fail "two different copies of the shared rules are not refused"
    cp "$src/CLAUDE.md" CLAUDE.md || setup "CLAUDE.md was not restored"
    git add CLAUDE.md || setup "CLAUDE.md was not restaged"

    echo "3. GEMINI.md without the pointer"
    echo '# Gemini rules' > GEMINI.md
    git add GEMINI.md || setup "GEMINI.md was not staged"
    gate
    [ "$rc" -eq 1 ] || fail "a GEMINI.md that does not name AGENTS.md is not refused"
)

shipped() {
    cat <<'PS1'
﻿<#
.SYNOPSIS
  Content-preserving vault/template upgrade — PowerShell twin.

.DESCRIPTION
  Windows entry point for the vault upgrade. The upgrade engine is upgrade.sh
  (bash): it needs git merge-file (3-way _CLAUDE.md merge), sha256sum, and a
  working python (upgrade.sh resolves python3 -> python -> py; on Windows
  `python3` is the non-functional Microsoft Store stub, so `python`/`py` are
  used) — the same toolchain every other himmel hook already requires. Rather
  than maintain a second, drifting implementation of the merge/classification
  logic, this twin locates Git Bash and runs upgrade.sh with the same arguments.

.PARAMETER Args
  Forwarded verbatim to upgrade.sh: --template-dir DIR, --vault-dir DIR,
  --dry-run, --yes.

.EXAMPLE
  pwsh scripts/upgrade.ps1 --dry-run
  pwsh scripts/upgrade.ps1 --template-dir C:\src\himmel\templates\luna-second-brain --yes
#>
[CmdletBinding()]
param(
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$Args
)

$ErrorActionPreference = 'Stop'
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$upgradeSh = Join-Path $scriptDir 'upgrade.sh'

if (-not (Test-Path -LiteralPath $upgradeSh)) {
    Write-Error "upgrade.ps1: cannot find upgrade.sh next to this script at $upgradeSh"
    exit 2
}

# Locate GIT BASH specifically. A bare `bash` on PATH is often the WSL stub
# (C:\Windows\System32\bash.exe), which can't see C:/... paths — so prefer the
# Git for Windows install, then bash derived from the `git` command, and only
# fall back to a PATH `bash` last.
$bash = $null
$cands = @(
    "$env:ProgramFiles\Git\bin\bash.exe",
    "${env:ProgramFiles(x86)}\Git\bin\bash.exe",
    "$env:LOCALAPPDATA\Programs\Git\bin\bash.exe"
)
$gitCmd = (Get-Command git -ErrorAction SilentlyContinue).Source
if ($gitCmd) {
    # git.exe is at <GitRoot>\cmd\git.exe; bash is at <GitRoot>\bin\bash.exe.
    $gitRoot = Split-Path -Parent (Split-Path -Parent $gitCmd)
    $cands += (Join-Path $gitRoot 'bin\bash.exe')
}
foreach ($cand in $cands) {
    if ($cand -and (Test-Path -LiteralPath $cand)) { $bash = $cand; break }
}
if (-not $bash) {
    $pathBash = (Get-Command bash -ErrorAction SilentlyContinue).Source
    if ($pathBash -and $pathBash -notmatch 'System32') { $bash = $pathBash }
}
if (-not $bash) {
    Write-Error "upgrade.ps1: Git Bash not found. Install Git for Windows (it provides bash + sha256sum + git), or run 'bash scripts/upgrade.sh' directly."
    exit 2
}

# Git Bash mangles Windows backslash paths in argv; forward-slash form
# (C:/Users/...) is accepted by bash and by the engine's cd/find. Convert the
# script path and every forwarded arg (path values like --template-dir C:\...).
$shArgs = @($upgradeSh.Replace('\', '/'))
foreach ($a in $Args) { $shArgs += $a.Replace('\', '/') }

& $bash @shArgs
exit $LASTEXITCODE
PS1
}

vault_upgrade() (
    export HOME="$w/home" GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t
    t="$w/template"
    v="$w/vault"
    mkdir -p "$HOME" "$t/marketplace/.claude-plugin" "$t/docs" "$v/scripts" || setup "no fixture folders"
    printf '{"metadata":{"version":"1.0.0"}}\n' > "$t/marketplace/.claude-plugin/marketplace.json"
    printf '# guide\n' > "$t/docs/guide.md"
    printf '{"version":"0.9.0"}\n' > "$v/.vault-template.json"

    shipped > "$v/scripts/upgrade.ps1"
    [ "$(git hash-object --no-filters "$v/scripts/upgrade.ps1")" = bb301e3c42d9bace0bf3cec2292ae64fefe2fd9d ] || setup "the script is not the shipped one"
    { shipped; printf '\n# local edit\n'; } > "$w/kept"
    cp "$w/kept" "$v/scripts/setup.ps1" || setup "no edited script"
    shipped > "$v/scripts/test-vault-sweeper.ps1"
    { git init -q "$v" && git -C "$v" add -A && git -C "$v" commit -qm seed; } || setup "no vault commit"
    git -C "$v" update-index --assume-unchanged scripts/test-vault-sweeper.ps1 || setup "the flag was not set"
    cp "$w/kept" "$v/scripts/test-vault-sweeper.ps1" || setup "no hidden edit"

    echo "4. a vault upgrade with one unchanged and two edited retired scripts"
    bash "$src/templates/luna-second-brain/scripts/upgrade.sh" --template-dir "$t" --vault-dir "$v" --yes > "$w/up" 2>&1
    rc=$?
    echo "   exit code $rc"
    [ "$rc" -eq 0 ] || fail "the upgrade does not finish"
    [ ! -e "$v/scripts/upgrade.ps1" ] || fail "the unchanged retired script is still there"
    listed="$(git -C "$v" ls-files scripts/upgrade.ps1)" || setup "the vault's index cannot be read"
    [ -z "$listed" ] || fail "git still tracks the removed script"
    echo "   the unchanged script is gone"
    cmp -s "$w/kept" "$v/scripts/setup.ps1" || fail "an edited script is not kept"
    cmp -s "$w/kept" "$v/scripts/test-vault-sweeper.ps1" || fail "an edit git does not watch is not kept"
    grep -q 'scripts/setup.ps1 .*kept' "$w/up" || fail "the kept script is not named"
    echo "   both edited scripts are kept, and the plan names them"
)

rule_files || exit $?
vault_upgrade || exit $?
echo "EVIDENCE-CLAIM holds"
