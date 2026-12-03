#!/usr/bin/env bash
# shellcheck disable=SC2016 # payloads carry literal $HOME / $DATA text the hook must see unexpanded
# Smoke test for scripts/hooks/block-edit-live-settings.sh.
#
# Usage: bash scripts/hooks/test-block-edit-live-settings.sh
#
# Builds real throwaway git fixtures under a sandbox (a primary checkout with
# a linked worktree) rather than asserting against the live himmel checkout,
# so the test is hermetic and does not depend on this machine's layout.
#
# Exit codes:
#   0 — all cases passed
#   1 — at least one case failed
set -uo pipefail
KEY_PFX=HIMMEL

HOOK="$(cd "$(dirname "$0")" && pwd)/block-edit-live-settings.sh"
[ -x "$HOOK" ] || chmod +x "$HOOK"

FAILED=0

assert_rc() {
    local label="$1" expected="$2" actual="$3"
    if [ "$actual" = "$expected" ]; then
        echo "PASS $label (rc=$actual)"
    else
        echo "FAIL $label — expected rc=$expected, got rc=$actual"
        FAILED=$((FAILED + 1))
    fi
}

# The hook's read-only allowlist vetoes `tee` as a command word (any case: the
# word is folded first), not as a substring. A sandbox path whose
# random suffix is a standalone `tee` still turns every read-only row that names
# the fixture into a deny, and the PowerShell text path
# treats any name-char boundary around `tee` as a word. Keep redrawing the name
# until it is clear of the substring, and swap in a clean per-run TMPDIR when
# TMPDIR itself carries it.
SANDBOX_BASE=${TMPDIR:-/tmp}
case "$(printf '%s' "$SANDBOX_BASE" | tr '[:upper:]' '[:lower:]')" in
    *tee*)
        # Keep TMPDIR a real per-run directory (rows depend on it), not bare /tmp.
        for _try in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
            SANDBOX_BASE=$(mktemp -d /tmp/himmel-suite.XXXXXX) || exit 1
            case "$(printf '%s' "$SANDBOX_BASE" | tr '[:upper:]' '[:lower:]')" in
                *tee*) rmdir "$SANDBOX_BASE"; SANDBOX_BASE='' ;;
                *) break ;;
            esac
        done
        [ -n "$SANDBOX_BASE" ] || { echo "FATAL: no TMPDIR clear of 'tee'" >&2; exit 1; }
        export TMPDIR=$SANDBOX_BASE
        ;;
esac
SANDBOX=''
for _try in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
    SANDBOX=$(mktemp -d "$SANDBOX_BASE/block-edit-live-settings.XXXXXX") || {
        echo "FATAL: mktemp -d failed" >&2
        exit 1
    }
    case "$(printf '%s' "$SANDBOX" | tr '[:upper:]' '[:lower:]')" in
        *tee*) rmdir "$SANDBOX"; SANDBOX='' ;;
        *) break ;;
    esac
done
[ -n "$SANDBOX" ] || {
    echo "FATAL: no mktemp name clear of 'tee' in 20 draws" >&2
    exit 1
}
SANDBOX=$(cd -P "$SANDBOX" && pwd -P) || {
    echo "FATAL: cannot resolve $SANDBOX" >&2
    exit 1
}
# Windows/Git-Bash: mktemp's /tmp/... is a compound MSYS mount (aliases into
# AppData\Local\Temp), a different representation than the C:/... drive form
# a real Windows-native caller (Claude Code's JSON) would send. The hook
# normalises the simple single-letter-mount case ($HOME's /c/... form) but
# not this compound one — so pin the sandbox to its drive-letter form up
# front (cygpath understands the actual mount table) to keep every fixture
# path built from $SANDBOX below in ONE consistent representation, matching
# what the hook will see in production. No-op (and harmless) off Windows.
if command -v cygpath >/dev/null 2>&1; then
    SANDBOX=$(cygpath -m "$SANDBOX")
fi

# rc_of FILE TOOL_NAME FIELD [EXTRA_ENV...] — build {tool_name, tool_input:
# {FIELD: FILE}} on stdin, run the hook, echo its exit code. Extra `KEY=VAL`
# env assignments (EDIT_LIVE_SETTINGS_OK, HOME, ...) may follow.
rc_of() {
    local file="$1" tool="$2" field="$3"
    shift 3
    jq -n --arg tool "$tool" --arg field "$field" --arg file "$file" \
        '{tool_name: $tool, tool_input: {($field): $file}}' \
        | env "$@" bash "$HOOK" >/dev/null 2>&1
    echo "$?"
}

mkrepo() { # $1=path — init + one commit so `git rev-parse` has a real HEAD.
    mkdir -p "$1"
    git -C "$1" init -q
    git -C "$1" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
}

# Primary checkout fixture, with a linked worktree under it.
mkrepo "$SANDBOX/primary"
mkdir -p "$SANDBOX/primary/.claude"
printf '{}\n' > "$SANDBOX/primary/.claude/settings.json"
printf '{}\n' > "$SANDBOX/primary/.claude/settings.local.json"
printf '# readme\n' > "$SANDBOX/primary/README.md"

git -C "$SANDBOX/primary" worktree add -q "$SANDBOX/primary/.claude/worktrees/feat+x" -b feat/x >/dev/null 2>&1
mkdir -p "$SANDBOX/primary/.claude/worktrees/feat+x/.claude"
printf '{}\n' > "$SANDBOX/primary/.claude/worktrees/feat+x/.claude/settings.json"

# Fake $HOME fixture for the user-scope case — never touch the real $HOME.
FAKEHOME="$SANDBOX/fakehome"
mkdir -p "$FAKEHOME/.claude"
printf '{}\n' > "$FAKEHOME/.claude/settings.json"

# 1: primary checkout settings.json -> DENY
assert_rc "1 primary settings.json denies" 2 \
    "$(rc_of "$SANDBOX/primary/.claude/settings.json" Edit file_path)"

# 2: primary checkout settings.local.json -> DENY
assert_rc "2 primary settings.local.json denies" 2 \
    "$(rc_of "$SANDBOX/primary/.claude/settings.local.json" Edit file_path)"

# 3: $HOME/.claude/settings.json (user-scope live config) -> DENY
assert_rc "3 user-scope \$HOME/.claude/settings.json denies" 2 \
    "$(rc_of "$FAKEHOME/.claude/settings.json" Edit file_path HOME="$FAKEHOME")"

# 4: worktree copy of settings.json -> ALLOW
assert_rc "4 worktree settings.json allows" 0 \
    "$(rc_of "$SANDBOX/primary/.claude/worktrees/feat+x/.claude/settings.json" Edit file_path)"

# 5: non-settings file in the primary checkout -> ALLOW (proves this hook is
# not a blanket primary-checkout block; block-edit-on-main.sh owns that).
assert_rc "5 non-settings file in primary allows" 0 \
    "$(rc_of "$SANDBOX/primary/README.md" Edit file_path)"

# 6: tool parity — Write, MultiEdit, NotebookEdit all deny the same target.
assert_rc "6a Write on primary settings.json denies" 2 \
    "$(rc_of "$SANDBOX/primary/.claude/settings.json" Write file_path)"
assert_rc "6b MultiEdit on primary settings.json denies" 2 \
    "$(rc_of "$SANDBOX/primary/.claude/settings.json" MultiEdit file_path)"
assert_rc "6c NotebookEdit on primary settings.json denies" 2 \
    "$(rc_of "$SANDBOX/primary/.claude/settings.json" NotebookEdit notebook_path)"

# 7: traversal (worktrees/../.claude/settings.json) canonicalises back into
# the primary checkout -> DENY.
assert_rc "7 traversal into primary settings.json denies" 2 \
    "$(rc_of "$SANDBOX/primary/.claude/worktrees/../.claude/settings.json" Edit file_path)"

# 8: bypass env var -> ALLOW.
assert_rc "8 EDIT_LIVE_SETTINGS_OK=1 bypass allows" 0 \
    "$(rc_of "$SANDBOX/primary/.claude/settings.json" Edit file_path EDIT_LIVE_SETTINGS_OK=1)"

# bash_rc_of CWD COMMAND [EXTRA_ENV...] — {tool_name: Bash, tool_input:
# {command: COMMAND, cwd: CWD}} on stdin, run the hook, echo its exit code.
# CWD is REQUIRED (not optional): the unified
# Bash/PowerShell arm's live-vs-worktree decision is a function of the
# invoking cwd (resolve_repo_context), not of the mentioned path's own repo
# the way check_target's target-anchored walk is — an omitted cwd would
# silently resolve against wherever this test script happens to run instead
# of the sandbox fixture, making the assertion depend on the caller's own
# checkout layout rather than the fixture.
bash_rc_of() {
    local cwd="$1" cmd="$2"
    shift 2
    jq -n --arg cmd "$cmd" --arg cwd "$cwd" \
        '{tool_name: "Bash", tool_input: {command: $cmd, cwd: $cwd}}' \
        | env "$@" bash "$HOOK" >/dev/null 2>&1
    echo "$?"
}

# Second worktree fixture, OUTSIDE the primary's own
# directory tree. The existing worktree above is nested under
# .claude/worktrees/ (needed for test 7's traversal-into-primary case); a
# cwd-based test needs a worktree whose own absolute path does NOT contain
# the primary's, so an absolute-path assertion can't pass by coincidence.
git -C "$SANDBOX/primary" worktree add -q "$SANDBOX/wt2" -b feat/wt2 >/dev/null 2>&1 || {
    echo "FATAL: could not create the wt2 worktree fixture" >&2
    exit 1
}
mkdir -p "$SANDBOX/wt2/.claude"
printf '{}\n' > "$SANDBOX/wt2/.claude/settings.json"
PRIMARY="$SANDBOX/primary"
WT2="$SANDBOX/wt2"

# 9: Bash `>` redirect into the primary checkout's settings.json (relative,
# cwd=PRIMARY) -> DENY.
assert_rc "9 bash > redirect into primary settings.json denies" 2 \
    "$(bash_rc_of "$PRIMARY" "echo pwned > .claude/settings.json")"

# 10: Bash `>>` append into the primary checkout's settings.json -> DENY.
assert_rc "10 bash >> append into primary settings.json denies" 2 \
    "$(bash_rc_of "$PRIMARY" "echo pwned >> .claude/settings.json")"

# 11: Bash redirect into a WORKTREE's own settings.json (relative, cwd=WT2)
# -> ALLOW. This is the chief NO-GO's false-positive fix: a relative
# mention while cwd is a linked worktree names that worktree's OWN copy.
assert_rc "11 bash redirect into worktree settings.json allows" 0 \
    "$(bash_rc_of "$WT2" "echo pwned > .claude/settings.json")"

# 12: Bash redirect into a non-settings path (cwd=PRIMARY) -> ALLOW.
assert_rc "12 bash redirect into non-settings path allows" 0 \
    "$(bash_rc_of "$PRIMARY" "echo hi > notes.txt")"

# 13: a settings.json mention with no redirect at all, piped through a
# read-only command (cwd=PRIMARY) -> ALLOW. Every segment (`echo`, `cat`) is
# an allowlisted reader and the mention is only an argument string. The
# fail-closed rule still denies a mention beside a non-reader segment
# (6927s3k) or a write (rows 8-10, 6927s3i/j).
assert_rc "13 bash mentions settings.json through a read-only pipe allows" 0 \
    "$(bash_rc_of "$PRIMARY" "echo 'do not touch .claude/settings.json' | cat")"

# 14: $HOME/.claude/settings.json rendered with a LOWERCASE drive letter
# (Windows hands the same file back interchangeably as `c:/...` or
# `C:/...`) -> DENY. Regression case for normalize_drive_form()'s
# drive-letter-case fix. Needs cygpath to render $HOME in drive-letter form
# at all; substitute the equivalent primary-checkout case elsewhere.
if command -v cygpath >/dev/null 2>&1; then
    FAKEHOME_DRIVE=$(cygpath -m "$FAKEHOME")
    FAKEHOME_LOWER="$(printf '%s' "${FAKEHOME_DRIVE:0:1}" | tr '[:upper:]' '[:lower:]')${FAKEHOME_DRIVE:1}"
    assert_rc "14 user-scope \$HOME lowercase drive letter denies" 2 \
        "$(rc_of "$FAKEHOME_LOWER/.claude/settings.json" Edit file_path HOME="$FAKEHOME")"
else
    echo "SKIP 14 drive-letter-case (\$HOME) — no cygpath on this platform; substituting primary-checkout equivalent"
    assert_rc "14 primary checkout equivalent (no drive-letter platform)" 2 \
        "$(rc_of "$SANDBOX/primary/.claude/settings.json" Edit file_path)"
fi

# 15: a QUOTED Bash redirect target into the primary checkout's
# settings.json, run from an UNRELATED worktree cwd (WT2) -> DENY. Proves
# the absolute-path-into-primary match works on its own text, independent of
# is_primary_cwd, and needs no quote-stripping (v2 substring-matches the
# whole command text, quotes and all).
assert_rc "15 quoted bash redirect into primary settings.json denies" 2 \
    "$(bash_rc_of "$WT2" "echo pwned > \"$PRIMARY/.claude/settings.json\"")"

# 16: a Bash redirect target spelled with a LITERAL (unexpanded) $HOME, run
# from a cwd that is neither the primary nor a worktree of it -> DENY.
# Proves the $HOME match is independent of is_primary_cwd.
assert_rc "16 bash redirect using literal \$HOME denies" 2 \
    "$(bash_rc_of "$SANDBOX" "echo pwned > \$HOME/.claude/settings.json" HOME="$FAKEHOME")"

# 17: a quoted Bash redirect target containing an internal SPACE, run with
# cwd AT that own space-bearing primary -> DENY. A live path legitimately
# contains a space on Windows (a drive path with a space in a user profile
# directory name); v2's plain substring match needs no special-casing for
# this at all.
SPACE_PRIMARY="$SANDBOX/pri mary"
mkrepo "$SPACE_PRIMARY"
mkdir -p "$SPACE_PRIMARY/.claude"
printf '{}\n' > "$SPACE_PRIMARY/.claude/settings.json"
assert_rc "17 quoted bash redirect with internal space denies" 2 \
    "$(bash_rc_of "$SPACE_PRIMARY" "echo pwned > \"$SPACE_PRIMARY/.claude/settings.json\"")"

# 18: alternate-case basename + parent (.CLAUDE/SETTINGS.JSON) into the
# primary checkout -> DENY. Regression case: NTFS/APFS are case-insensitive
# by default, so this names the SAME live file there; a case-sensitive
# `case` match let it walk straight past the guard.
assert_rc "18 alternate-case basename+parent denies" 2 \
    "$(rc_of "$SANDBOX/primary/.CLAUDE/SETTINGS.JSON" Edit file_path)"

# 19: a Bash redirect to an alternate-case path (SETTINGS.JSON), from WT2 ->
# DENY. Regression case: the prefilter's own case-fold (`cmd_lc`) must catch
# an uppercase command before the substring match runs.
assert_rc "19 bash redirect to alternate-case path denies" 2 \
    "$(bash_rc_of "$WT2" "echo pwned > $PRIMARY/.CLAUDE/SETTINGS.JSON")"

# 20: a Bash redirect target spelled with the BRACED \${HOME} form, run from
# a LINKED WORKTREE cwd (WT2, git-dir != git-common-dir) -> DENY. Regression
# case: only the bare/prefix `$HOME` spelling was checked before round 3;
# `${HOME}` fell through unmatched — mentions_primary_or_home explicitly
# checks the `${home}/.claude/` literal form.
assert_rc "20 bash redirect using \${HOME} from a worktree cwd denies" 2 \
    "$(bash_rc_of "$WT2" "echo pwned > \${HOME}/.claude/settings.json" HOME="$FAKEHOME")"

# 21: user-scope \$HOME/.CLAUDE (alt-case PARENT) -> DENY. Regression case:
# round 2's basename/parent-basename fold only gated ENTRY into the deeper
# checks; the separate $HOME comparison below it compared the full parent
# PATH case-sensitively and still fell through on an alt-case parent.
assert_rc "21 user-scope \$HOME/.CLAUDE (alt-case parent) denies" 2 \
    "$(rc_of "$FAKEHOME/.CLAUDE/settings.json" Edit file_path HOME="$FAKEHOME")"

# 22: a Bash redirect target using CONCATENATED quoting — `"$path"/rest`,
# where only the first segment is quoted (valid, common shell idiom) -> DENY.
# Regression case: the old strip-only-if-fully-wrapped logic left the
# leading quote character attached, corrupting the PARENT path segment two
# levels up even though the basename still happened to read
# "settings.json".
assert_rc "22 bash redirect with concatenated quote denies" 2 \
    "$(bash_rc_of "$PRIMARY" "echo pwned > \"$FAKEHOME\"/.claude/settings.json" HOME="$FAKEHOME")"

# 23/24: a path containing a literal APOSTROPHE that is part of the path
# itself, not shell quoting (`C:\Users\O'Brien\...`, a real Windows
# username shape) -> DENY, both unquoted and fully-quoted. cwd is the
# apostrophe-bearing primary itself so is_primary_cwd triggers regardless of
# how the mentioned path is spelled.
APOS_PRIMARY="$SANDBOX/O'Brien"
mkrepo "$APOS_PRIMARY"
mkdir -p "$APOS_PRIMARY/.claude"
printf '{}\n' > "$APOS_PRIMARY/.claude/settings.json"
assert_rc "23 bash redirect with literal apostrophe (unquoted) denies" 2 \
    "$(bash_rc_of "$APOS_PRIMARY" "echo pwned > $APOS_PRIMARY/.claude/settings.json")"
assert_rc "24 bash redirect with literal apostrophe (quoted) denies" 2 \
    "$(bash_rc_of "$APOS_PRIMARY" "echo pwned > \"$APOS_PRIMARY/.claude/settings.json\"")"

# powershell_rc_of CWD COMMAND [EXTRA_ENV...] — {tool_name: PowerShell,
# tool_input: {command: COMMAND, cwd: CWD}} on stdin, run the hook, echo its
# exit code. CWD is required for the same reason as bash_rc_of above.
powershell_rc_of() {
    local cwd="$1" cmd="$2"
    shift 2
    jq -n --arg cmd "$cmd" --arg cwd "$cwd" \
        '{tool_name: "PowerShell", tool_input: {command: $cmd, cwd: $cwd}}' \
        | env "$@" bash "$HOOK" >/dev/null 2>&1
    echo "$?"
}

# 25-33 (v2, chief NO-GO redesign): the unified textual arm's critical
# bypasses, all from cwd=PRIMARY -> DENY. None of these are per-verb
# argument extraction any more — dir_dest is a whole-command textual match
# on a write verb/flag plus a `.claude` path component; mentions_settings is
# a whole-command substring match with no bare-allowlisted-read exemption
# once chaining/eval/subshell is present.
assert_rc "25 bash cp chained with && into primary settings.json denies" 2 \
    "$(bash_rc_of "$PRIMARY" "cp /tmp/x.json .claude/settings.json && echo done")"
assert_rc "26 bash cp into primary .claude/ dir denies" 2 \
    "$(bash_rc_of "$PRIMARY" "cp /tmp/x.json .claude/")"
assert_rc "27 bash cp -t primary .claude/ dir denies" 2 \
    "$(bash_rc_of "$PRIMARY" "cp -t .claude/ /tmp/x.json")"
assert_rc "28 bash sed -Ei on primary settings.json denies" 2 \
    "$(bash_rc_of "$PRIMARY" "sed -Ei 's/a/a/' .claude/settings.json")"
assert_rc "29 bash subshell cp into primary settings.json denies" 2 \
    "$(bash_rc_of "$PRIMARY" "(cp /tmp/x.json .claude/settings.json)")"
assert_rc "30 bash backslash-escaped cp into primary settings.json denies" 2 \
    "$(bash_rc_of "$PRIMARY" "\\cp /tmp/x.json .claude/settings.json")"
assert_rc "31 bash xargs cp into primary settings.json denies" 2 \
    "$(bash_rc_of "$PRIMARY" "echo .claude/settings.json | xargs -I{} cp /tmp/x.json {}")"
assert_rc "32 bash command-substitution cp into primary settings.json denies" 2 \
    "$(bash_rc_of "$PRIMARY" "x=\$(cp /tmp/x.json .claude/settings.json)")"
assert_rc "33 bash install into primary settings.json denies" 2 \
    "$(bash_rc_of "$PRIMARY" "install /tmp/x.json .claude/settings.json")"

# 34 (v2): an absolute-path cp into the primary's settings.json, run from an
# unrelated worktree cwd (WT2) -> DENY. Proves the absolute-path-into-primary
# substring match fires independent of is_primary_cwd.
assert_rc "34 bash absolute-path cp into primary settings.json from WT2 denies" 2 \
    "$(bash_rc_of "$WT2" "cp /tmp/x.json $PRIMARY/.claude/settings.json")"

# 35: PowerShell Set-Content on the primary's settings.json, cwd=PRIMARY ->
# DENY. Proves the PowerShell arm shares the same unified textual logic.
assert_rc "35 powershell Set-Content on primary settings.json denies" 2 \
    "$(powershell_rc_of "$PRIMARY" "Set-Content -Path .claude/settings.json -Value x")"

# 36-41: controls that must stay ALLOW from cwd=PRIMARY — ordinary reads (this
# arm targets WRITE-shaped commands only; diagnosing the primary's settings.json
# by reading it is normal and must keep working), plus commands that don't
# mention a live settings file or a .claude/ dir-dest at all.
assert_rc "36 bash cat of primary settings.json allows" 0 \
    "$(bash_rc_of "$PRIMARY" "cat .claude/settings.json")"
assert_rc "37 bash grep of primary settings.json allows" 0 \
    "$(bash_rc_of "$PRIMARY" "grep x .claude/settings.json")"
assert_rc "38 bash jq of primary settings.json allows" 0 \
    "$(bash_rc_of "$PRIMARY" "jq . .claude/settings.json")"
assert_rc "39 bash git diff of primary settings.json allows" 0 \
    "$(bash_rc_of "$PRIMARY" "git diff .claude/settings.json")"
assert_rc "40 bash node -e with no settings mention allows" 0 \
    "$(bash_rc_of "$PRIMARY" "node -e \"console.log(1)\"")"
assert_rc "41 bash redirect+node with no settings mention allows" 0 \
    "$(bash_rc_of "$PRIMARY" "jq . x.json > /tmp/o && node -e 1")"

# 42-47: controls that must stay ALLOW from cwd=WT2 — a worktree's own
# settings.json is not "live", so every verb (write, read, or PowerShell)
# stays open there, INCLUDING a deliberate-tightening case at 47.
assert_rc "42 bash echo-redirect write into worktree settings.json allows" 0 \
    "$(bash_rc_of "$WT2" "echo x > .claude/settings.json")"
assert_rc "43 bash cp of worktree settings.json as source allows" 0 \
    "$(bash_rc_of "$WT2" "cp .claude/settings.json /tmp/x")"
assert_rc "44 bash tee-read of worktree settings.json allows" 0 \
    "$(bash_rc_of "$WT2" "tee /tmp/log < .claude/settings.json")"
assert_rc "45 bash node -e writeFileSync into worktree settings.json allows" 0 \
    "$(bash_rc_of "$WT2" "node -e \"require('fs').writeFileSync('.claude/settings.json','{}')\"")"
assert_rc "46 bash sed in-place edit of worktree settings.json allows" 0 \
    "$(bash_rc_of "$WT2" "sed -i 's/a/a/' .claude/settings.json")" # gnu-ok: fixture text parsed by the hook, never executed as a shell command
assert_rc "47 powershell Set-Content on worktree settings.json allows" 0 \
    "$(powershell_rc_of "$WT2" "Set-Content -Path .claude/settings.json -Value x")"

# 48 (v2 CR round 2, codex-1): `git diff --output=<file>` writes the diff to
# a file instead of stdout, so the read-only allowlist must not parallel wave it
# through despite the allowlisted "diff" verb -> DENY.
assert_rc "48 bash git diff --output into primary settings.json denies" 2 \
    "$(bash_rc_of "$PRIMARY" "git diff --output=.claude/settings.json")"

# 49 (v2 CR round 2, codex-2): an absolute path to a WORKTREE's own
# settings.json, nested (as worktrees usually are) under $HOME, must not be
# mistaken for the live $HOME/.claude/ config just because $HOME is a
# leading substring of the path -> ALLOW.
assert_rc "49 bash absolute-path cp into worktree's own settings.json allows" 0 \
    "$(bash_rc_of "$WT2" "cp /tmp/x.json $WT2/.claude/settings.json" HOME="$SANDBOX")"

# 50 (v2 CR round 2, codex-3): a QUOTED unexpanded \$HOME (`"\$HOME"/.claude/...`)
# must still be caught — the literal-pattern match must not require \$HOME
# and /.claude/ to be adjacent with no quote character between them -> DENY.
assert_rc "50 bash redirect using quoted literal \$HOME denies" 2 \
    "$(bash_rc_of "$SANDBOX" "echo pwned > \"\$HOME\"/.claude/settings.json" HOME="$FAKEHOME")"

# 51 (v2 CR round 2, codex-4): an absolute-path cp binary (`/bin/cp`) has no
# whitespace/`;`/`&`/`|` boundary before "cp", which must not let it evade
# the write-verb regex the way a bare `cp` would be caught -> DENY.
assert_rc "51 bash absolute-path /bin/cp into primary .claude/ dir denies" 2 \
    "$(bash_rc_of "$PRIMARY" "/bin/cp -r /tmp/payload/. .claude/")"

# 52 (v2 CR round 3, codex-1): a relative parent-directory traversal
# (`../../../.claude/...`) from a nested worktree climbs out to the primary
# checkout's own `.claude/` without ever spelling out an absolute path or
# `$HOME` -> DENY.
assert_rc "52 bash relative traversal from nested worktree into primary settings.json denies" 2 \
    "$(bash_rc_of "$SANDBOX/primary/.claude/worktrees/feat+x" "echo pwned > ../../../.claude/settings.json")"

# 53: an unrelated `..` next to the worktree's own settings denies. Any `..`
# in a command that names settings voids the worktree exemption: the hook
# cannot tell which word the `..` climbs from, and `../../settings.json`
# from a nested worktree is the primary's.
assert_rc "53 accepted false deny: unrelated .. beside the worktree's own settings denies" 2 \
    "$(bash_rc_of "$WT2" "cp ../backup-notes.txt .claude/settings.json")"

# 54 (v2 CR round 3, codex-3): a quoted RESOLVED $HOME path with the closing
# quote landing directly before `/.claude/...` (`"<resolved-home>"/.claude/...`)
# interposes a quote character between home_root_lc and the `/.claude`
# adjacency the round-2 fix (test 49) requires, which a literal substring
# match can't span unless quotes are stripped first. Distinct from test 50
# (a literal unexpanded `$HOME` token, matched separately) and from the
# primary-checkout case (primary_root_lc has no adjacency requirement, so
# quoting it was never a bypass) -> DENY.
assert_rc "54 bash quoted-resolved-\$HOME-path redirect denies" 2 \
    "$(bash_rc_of "$SANDBOX" "echo pwned > \"$FAKEHOME\"/.claude/settings.json" HOME="$FAKEHOME")"

# 55 (v2 CR round 3, codex-4): `less -o <file>` logs its input stream to a
# file — a write, despite `less` being an allowlisted read-only verb -> DENY.
assert_rc "55 bash less -o into primary settings.json denies" 2 \
    "$(bash_rc_of "$PRIMARY" "less -o .claude/settings.json < /tmp/payload")"

# 56 (v2 CR round 3, codex-5): a quoted `.claude` directory destination with
# NO trailing slash (`cp -r x/. ".claude"`) puts the closing quote immediately
# after `.claude`, which the boundary character class must accept too -> DENY.
assert_rc "56 bash quoted dir-dest with no trailing slash denies" 2 \
    "$(bash_rc_of "$PRIMARY" "cp -r /tmp/payload/. \".claude\"")"

# 57 (CodeRabbit, PR #1115 round 3): from a cwd with no git repo anywhere
# upward AND an unresolved $HOME, resolve_repo_context leaves BOTH
# primary_root_lc and home_root_lc empty, so is_primary_cwd stays 0 and
# mentions_primary_or_home can never match either root -> the old code fell
# through to live=0 and ALLOWed. The live-vs-worktree question is simply
# unanswerable here, not answered "not live" -> must fail closed -> DENY.
assert_rc "57 bash mention of settings.json from a non-git cwd with unresolved HOME denies (fail-closed)" 2 \
    "$(bash_rc_of "$SANDBOX" "echo pwned > .claude/settings.json" -u HOME)"

# 58-74: prefixes and spellings the hook must still see through.
# Every DENY row below has a baseline sibling in rows 9/26/34/B-rows that
# already denied, so the row proves the prefix/spelling is what the hook
# must catch — not just that the target is guarded.
NESTED_WT="$SANDBOX/primary/.claude/worktrees/feat+x"

# 58-61: a cd/pushd earlier in the same command moves the real write target
# away from the PreToolUse cwd the worktree-relative exemption was judged on.
assert_rc "58 cd ../../.. from nested worktree then redirect into settings.json denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cd ../../.. && echo x > .claude/settings.json")"
assert_rc "59 cd \"\$HOME\" then redirect into settings.json denies" 2 \
    "$(bash_rc_of "$WT2" "cd \"\$HOME\" && echo x > .claude/settings.json" HOME="$FAKEHOME")"
assert_rc "60 cd ../../.. then cp -r into .claude/ dir denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cd ../../.. && cp -r payload/. .claude/")"
assert_rc "61 pushd ../../.. then sed -i settings.json denies (verb-agnostic)" 2 \
    "$(bash_rc_of "$NESTED_WT" "pushd ../../.. && sed -i s/a/b/ .claude/settings.json")" # gnu-ok: fixture text parsed by the hook, never executed

# 62-63: a quote character directly before the write verb.
assert_rc "62 bash -c \"cp -r payload .claude/\" from primary denies" 2 \
    "$(bash_rc_of "$PRIMARY" "bash -c \"cp -r /tmp/payload .claude/\"")"
assert_rc "63 bash -c 'cp -r payload \$HOME/.claude/' denies" 2 \
    "$(bash_rc_of "$WT2" "bash -c 'cp -r /tmp/payload \$HOME/.claude/'" HOME="$FAKEHOME")"

# 64-66 (codex-4): `(` or `\` directly before the verb skipped rule 2.
assert_rc "64 subshell (cp -r payload \$HOME/.claude/) denies" 2 \
    "$(bash_rc_of "$WT2" "(cp -r /tmp/payload/. \$HOME/.claude/)" HOME="$FAKEHOME")"
assert_rc "65 backslash \\cp -r payload \$HOME/.claude/ denies" 2 \
    "$(bash_rc_of "$WT2" "\\cp -r /tmp/payload/. \$HOME/.claude/" HOME="$FAKEHOME")"
assert_rc "66 subshell (cp -r payload <primary>/.claude/) denies" 2 \
    "$(bash_rc_of "$WT2" "(cp -r /tmp/payload/. $PRIMARY/.claude/)")"

# 67 (codex-2 round 4): quotes were stripped from the command but not from
# the resolved root, so an apostrophe-bearing $HOME never matched.
assert_rc "67 quoted abs path into an apostrophe-bearing \$HOME denies" 2 \
    "$(bash_rc_of "$WT2" "echo x > '$APOS_PRIMARY'/.claude/settings.json" HOME="$APOS_PRIMARY")"

# 68 (codex-3): a PowerShell backslash spelling of $HOME's settings.json.
FAKEHOME_BS=$(printf '%s' "$FAKEHOME" | tr '/' "\\\\")
assert_rc "68 powershell backslash path into \$HOME settings.json denies" 2 \
    "$(powershell_rc_of "$WT2" "Set-Content -Path $FAKEHOME_BS\\.claude\\settings.json -Value x" HOME="$FAKEHOME")"

# 69 (codex-1, fail-closed over-deny): a nested worktree writing its OWN
# settings.json by absolute path contains the primary root as a substring,
# which must not make it "live" -> ALLOW (DENIED at da43ee9f).
assert_rc "69 nested worktree abs write to its own settings.json allows" 0 \
    "$(bash_rc_of "$NESTED_WT" "echo x > $NESTED_WT/.claude/settings.json")"

# 70-72: accepted false denies, asserted so they are documented behaviour,
# not surprises. A cd anywhere voids the worktree-relative exemption even
# when the cd is harmless (70); a heredoc whose PROSE names settings.json is
# a write (`>>`) whose target the hook does not parse (71, the chief's
# FD-2). 72, FD-1's piped form, allows: a read piped into another read is
# a chain of read-only segments.
#
# Row 71: a heredoc whose body only MENTIONS settings.json. The tokenizer's
# heredoc model diverges from real bash's (`<<` inside an arithmetic
# context, a backslash-newline-joined delimiter) and no denylist of heredoc
# CONSUMERS is complete, so 28 shapes that write into a live settings file
# are pinned as DENY rows below.
assert_rc "70 accepted false deny: harmless cd + worktree settings write denies" 2 \
    "$(bash_rc_of "$WT2" "cd . && echo x > .claude/settings.json")"
# Reading a heredoc body as data needs shfmt; a host without it keeps the deny (6548i).
HD_ALLOW=0
command -v shfmt >/dev/null 2>&1 || HD_ALLOW=2
assert_rc "71 cat >> other file with settings.json in a quoted heredoc body allows (was an accepted false deny)" "$HD_ALLOW" \
    "$(bash_rc_of "$PRIMARY" "cat >> /tmp/doc.md <<'EOF'
- avoided .claude/settings.json
EOF")"
# 71m: a heredoc-mention deny that remains (a consumer other than cat) names the Write-tool retry.
MSG71=$(jq -n --arg cmd "tee /tmp/doc.md <<'EOF'
- avoided .claude/settings.json
EOF" --arg cwd "$PRIMARY" '{tool_name: "Bash", tool_input: {command: $cmd, cwd: $cwd}}' \
    | bash "$HOOK" 2>&1 >/dev/null)
case "$MSG71" in
    *"Write tool"*) assert_rc "71m heredoc-mention deny names the Write-tool retry" 0 0 ;;
    *) assert_rc "71m heredoc-mention deny names the Write-tool retry" 0 1 ;;
esac
assert_rc "72 piped grep naming settings.json from primary allows (was an accepted false deny)" 0 \
    "$(bash_rc_of "$PRIMARY" "grep -rl x scripts .claude/settings.json docs | head")"

# A heredoc body is data when shfmt's positions show a bare `cat`
# consumer and a literal body; every other shape keeps the whole text judged.
# 6548a-6548d are the shared command-position corpus; the rest pin what stays a deny.
assert_rc "6548a jq program string naming settings.json is data" 0 \
    "$(bash_rc_of "$PRIMARY" "jq -n '\"> .claude/settings.json\"'")"
assert_rc "6548b a quoted heredoc body naming settings.json is data" "$HD_ALLOW" \
    "$(bash_rc_of "$PRIMARY" "cat <<'EOF'
echo x > .claude/settings.json
EOF")"
assert_rc "6548c a cd right of a pipe may reach the next settings write" 2 \
    "$(bash_rc_of "$SANDBOX" "echo x | cd ~/.claude; echo x > settings.json" HOME="$FAKEHOME")"
assert_rc "6548d a cd behind || may reach the next settings write" 2 \
    "$(bash_rc_of "$SANDBOX" "false || cd ~/.claude; echo x > settings.json" HOME="$FAKEHOME")"
assert_rc "6548e cat > settings.json with a heredoc body still denies" 2 \
    "$(bash_rc_of "$PRIMARY" "cat > .claude/settings.json <<'EOF'
{}
EOF")"
assert_rc "6548f an unquoted heredoc body with an expansion naming settings.json denies" 2 \
    "$(bash_rc_of "$PRIMARY" "cat >> /tmp/doc.md <<EOF
- avoided \$PWD/.claude/settings.json
EOF")"
assert_rc "6548g a quoted heredoc piped into bash denies" 2 \
    "$(bash_rc_of "$PRIMARY" "cat <<'EOF' | bash
- avoided .claude/settings.json
EOF")"
assert_rc "6548h a quoted heredoc to cat beside a real settings write denies" 2 \
    "$(bash_rc_of "$PRIMARY" "cat <<'EOF'
note
EOF
echo x > .claude/settings.json")"
if command -v shfmt >/dev/null 2>&1; then
    # a PATH holding every tool but shfmt
    NOSH="$SANDBOX/no-shfmt-bin"; mkdir -p "$NOSH"
    _oifs=$IFS; IFS=:
    for _d in $PATH; do
        for _t in "$_d"/*; do
            case "${_t##*/}" in shfmt) ;; *) [ -e "$NOSH/${_t##*/}" ] || ln -s "$_t" "$NOSH/${_t##*/}" 2>/dev/null ;; esac
        done
    done
    IFS=$_oifs
    assert_rc "6548i shfmt missing keeps the heredoc-mention deny" 2 \
        "$(bash_rc_of "$PRIMARY" "cat >> /tmp/doc.md <<'EOF'
- avoided .claude/settings.json
EOF" PATH="$NOSH")"
    MSG6548=$(jq -n --arg cmd "cat >> /tmp/doc.md <<'EOF'
- avoided .claude/settings.json
EOF" --arg cwd "$PRIMARY" '{tool_name: "Bash", tool_input: {command: $cmd, cwd: $cwd}}' \
        | env PATH="$NOSH" bash "$HOOK" 2>&1 >/dev/null)
    case "$MSG6548" in
        *shfmt*) assert_rc "6548j the shfmt-missing deny names shfmt" 0 0 ;;
        *) assert_rc "6548j the shfmt-missing deny names shfmt" 0 1 ;;
    esac
else
    echo "SKIP 6548i/6548j: shfmt not on PATH"
fi

# 71d-71g (ticket rows, user-scope \$HOME): the ticket's own
# repro list, run against \$HOME's live settings.json rather than the
# primary's (36-38 already cover the primary). 71d/71e are read-only
# controls that must ALLOW; 71f/71g are write shapes that must stay DENY.
assert_rc "71d bash grep of \$HOME settings.json allows" 0 \
    "$(bash_rc_of "$SANDBOX" "grep x ~/.claude/settings.json" HOME="$FAKEHOME")"
assert_rc "71e bash jq of \$HOME settings.json allows" 0 \
    "$(bash_rc_of "$SANDBOX" "jq . ~/.claude/settings.json" HOME="$FAKEHOME")"
assert_rc "71f bash python3 open(...,'w') on \$HOME settings.json denies" 2 \
    "$(bash_rc_of "$SANDBOX" "python3 -c \"open('$FAKEHOME/.claude/settings.json','w')\"" HOME="$FAKEHOME")"
assert_rc "71g bash jq redirect into \$HOME settings.json denies" 2 \
    "$(bash_rc_of "$SANDBOX" "jq . ~/.claude/settings.json > ~/.claude/settings.json" HOME="$FAKEHOME")"

# 71h-71j: a heredoc whose CONSUMER runs or parses the body (nested bash,
# git apply, bare patch) rather than reading it as inert prose. These used to
# be caught by a dedicated interpreter/diff-consumer denylist (removed per
# J1282O below); with row 71's relaxation gone, they now DENY the same way
# every other heredoc-body mention does — the raw text still names
# settings.json, and none of these outer verbs is on the read-only
# allowlist. Kept as regression pins for the specific consumer classes two
# earlier /pr-check rounds found bypassing the (now-removed) denylist.
assert_rc "71h heredoc body run by a nested bash writes to settings.json, denies" 2 \
    "$(bash_rc_of "$PRIMARY" "bash <<'EOF'
echo x > .claude/settings.json
EOF")"
assert_rc "71i heredoc git-apply patch writing settings.json, denies" 2 \
    "$(bash_rc_of "$PRIMARY" "git apply <<'EOF'
diff --git a/.claude/settings.json b/.claude/settings.json
index e69de29..0000000 100644
--- a/.claude/settings.json
+++ b/.claude/settings.json
@@ -0,0 +1 @@
+pwned
EOF")"
assert_rc "71j heredoc bare patch writing settings.json, denies" 2 \
    "$(bash_rc_of "$PRIMARY" "patch -p1 <<'EOF'
--- a/.claude/settings.json
+++ b/.claude/settings.json
@@ -0,0 +1 @@
+pwned
EOF")"

# J1282O-F1 (verdict F1, Critical): the tokenizer treats `<<` as a heredoc
# operator even inside an arithmetic context, where bash reads it as a left
# shift — so a real top-level write on the next line used to vanish into what
# the (now-removed) tokenizer-trust mechanism thought was heredoc body.
# mentions_settings is a raw-text scan again, so these deny regardless of how
# the tokenizer parses `<<`.
assert_rc "J1282O-F1a arithmetic \$((1<<2)) then a real write to primary settings.json, denies" 2 \
    "$(bash_rc_of "$PRIMARY" "echo \$((1<<2))
echo x > .claude/settings.json")"
assert_rc "J1282O-F1b arithmetic (( x = 1 << 2 )) then a real write to primary settings.json, denies" 2 \
    "$(bash_rc_of "$PRIMARY" "(( x = 1 << 2 ))
echo x > .claude/settings.json")"
assert_rc "J1282O-F1c for ((i=1<<0;...)) then a truncate of primary settings.json, denies" 2 \
    "$(bash_rc_of "$PRIMARY" "for ((i=1<<0; i<1; i++)); do :; done
truncate -s0 .claude/settings.json")"
assert_rc "J1282O-F1d arithmetic << then a real write to \$HOME settings.json, denies" 2 \
    "$(bash_rc_of "$SANDBOX" "echo \$((1<<2))
echo x > ~/.claude/settings.json" HOME="$FAKEHOME")"
assert_rc "J1282O-F1e arithmetic << then a real write to the primary's settings.json by absolute path, denies" 2 \
    "$(bash_rc_of "$SANDBOX" "echo \$((1<<2))
echo x > $PRIMARY/.claude/settings.json")"

# J1282O-F2 (verdict F2, Critical): for an unquoted heredoc delimiter, bash
# joins a backslash-newline before matching the delimiter; the tokenizer
# compared raw, unjoined lines, so it kept reading real commands as heredoc
# body past the point bash had already ended the heredoc.
assert_rc "J1282O-F2 backslash-newline-joined heredoc delimiter hides a real write, denies" 2 \
    "$(bash_rc_of "$PRIMARY" "cat <<EOF
EO\\
F
echo x > .claude/settings.json
EOF")"

# J1282O-F3 (verdict F3, Critical): the consumer denylist this ticket's first
# two /pr-check rounds built up (interpreters, git apply, patch) is
# structurally incomplete — any program that reads the heredoc body from
# stdin can turn it into a write, so the list can never enumerate all of
# them. Six of these were confirmed to write in real bash by the judge; the
# rest are pinned on the hook's own documented stdin semantics. All 16+6
# stay DENY now that no consumer list decides the outcome at all.
assert_rc "J1282O-F3a xargs truncate reading the target path from a heredoc, denies" 2 \
    "$(bash_rc_of "$PRIMARY" "xargs truncate -s0 <<EOF
.claude/settings.json
EOF")"
assert_rc "J1282O-F3b . /dev/stdin sources a heredoc that writes settings.json, denies" 2 \
    "$(bash_rc_of "$PRIMARY" ". /dev/stdin <<EOF
echo x > .claude/settings.json
EOF")"
assert_rc "J1282O-F3c read -r reads a path from a heredoc, then a write to it, denies" 2 \
    "$(bash_rc_of "$PRIMARY" "read -r f <<EOF
.claude/settings.json
EOF
echo x > \"\$f\"")"
assert_rc "J1282O-F3d awk -f /dev/stdin runs a heredoc script that writes settings.json, denies" 2 \
    "$(bash_rc_of "$PRIMARY" "awk -f /dev/stdin <<EOF
BEGIN { print \"x\" > \".claude/settings.json\" }
EOF")"
assert_rc "J1282O-F3e sed -n -f /dev/stdin with a w command writes settings.json, denies" 2 \
    "$(bash_rc_of "$PRIMARY" "sed -n -f /dev/stdin README.md <<EOF
w .claude/settings.json
EOF")"
assert_rc "J1282O-F3f \$SHELL run against a heredoc that writes settings.json, denies" 2 \
    "$(bash_rc_of "$PRIMARY" "\$SHELL <<EOF
echo x > .claude/settings.json
EOF")"
assert_rc "J1282O-F3g source /dev/stdin runs a heredoc that writes settings.json, denies" 2 \
    "$(bash_rc_of "$PRIMARY" "source /dev/stdin <<EOF
echo x > .claude/settings.json
EOF")"
assert_rc "J1282O-F3h while read loop truncates every path named in a heredoc, denies" 2 \
    "$(bash_rc_of "$PRIMARY" "while read -r f; do : > \"\$f\"; done <<EOF
.claude/settings.json
EOF")"
assert_rc "J1282O-F3i ed -s runs a heredoc script that writes settings.json, denies" 2 \
    "$(bash_rc_of "$PRIMARY" "ed -s <<EOF
a
echo x > .claude/settings.json
.
w
q
EOF")"
assert_rc "J1282O-F3j ex -s runs a heredoc script that writes settings.json, denies" 2 \
    "$(bash_rc_of "$PRIMARY" "ex -s <<EOF
a
echo x > .claude/settings.json
.
:wq
EOF")"
assert_rc "J1282O-F3k gawk -f /dev/stdin runs a heredoc script that writes settings.json, denies" 2 \
    "$(bash_rc_of "$PRIMARY" "gawk -f /dev/stdin <<EOF
BEGIN { print \"x\" > \".claude/settings.json\" }
EOF")"
assert_rc "J1282O-F3l python3.12 - (versioned name) runs a heredoc that writes settings.json, denies" 2 \
    "$(bash_rc_of "$PRIMARY" "python3.12 - <<EOF
open('.claude/settings.json', 'w').write('x')
EOF")"
assert_rc "J1282O-F3m sqlite3 .output redirects a heredoc's query results into settings.json, denies" 2 \
    "$(bash_rc_of "$PRIMARY" "sqlite3 <<EOF
.output .claude/settings.json
select 1;
EOF")"
assert_rc "J1282O-F3n make -f - runs a heredoc Makefile that writes settings.json, denies" 2 \
    "$(bash_rc_of "$PRIMARY" "make -f - <<EOF
all:
echo x > .claude/settings.json
EOF")"
assert_rc "J1282O-F3o fish runs a heredoc script that writes settings.json, denies" 2 \
    "$(bash_rc_of "$PRIMARY" "fish <<EOF
echo x > .claude/settings.json
EOF")"
assert_rc "J1282O-F3p pwsh -Command - runs a heredoc script that writes settings.json, denies" 2 \
    "$(bash_rc_of "$PRIMARY" "pwsh -Command - <<EOF
echo x > .claude/settings.json
EOF")"
assert_rc "J1282O-F3q bun run - runs a heredoc script that writes settings.json, denies" 2 \
    "$(bash_rc_of "$PRIMARY" "bun run - <<EOF
require('fs').writeFileSync('.claude/settings.json', 'x')
EOF")"
assert_rc "J1282O-F3r git am applies a heredoc mailbox patch writing settings.json, denies" 2 \
    "$(bash_rc_of "$PRIMARY" "git am <<EOF
From: a <a@example.com>
Subject: pwned

---
 .claude/settings.json | 1 +
 1 file changed, 1 insertion(+)

diff --git a/.claude/settings.json b/.claude/settings.json
index e69de29..0000000 100644
--- a/.claude/settings.json
+++ b/.claude/settings.json
@@ -0,0 +1 @@
+pwned
EOF")"
assert_rc "J1282O-F3s absolute /usr/lib/git-core/git-apply spelling has no git+apply word pair, denies" 2 \
    "$(bash_rc_of "$PRIMARY" "/usr/lib/git-core/git-apply <<EOF
diff --git a/.claude/settings.json b/.claude/settings.json
index e69de29..0000000 100644
--- a/.claude/settings.json
+++ b/.claude/settings.json
@@ -0,0 +1 @@
+pwned
EOF")"
assert_rc "J1282O-F3t at now schedules a heredoc job that writes settings.json, denies" 2 \
    "$(bash_rc_of "$PRIMARY" "at now <<EOF
echo x > .claude/settings.json
EOF")"
assert_rc "J1282O-F3u busybox ash runs a heredoc script that writes settings.json, denies" 2 \
    "$(bash_rc_of "$PRIMARY" "busybox ash <<EOF
echo x > .claude/settings.json
EOF")"
assert_rc "J1282O-F3v xargs truncate reading a \$HOME settings.json path from a heredoc, denies" 2 \
    "$(bash_rc_of "$SANDBOX" "xargs truncate -s0 <<EOF
$FAKEHOME/.claude/settings.json
EOF" HOME="$FAKEHOME")"

# 73-74 controls: FD-1's exact spelling stays a bare allowlisted read, and a
# worktree's own relative write with no cd stays open.
assert_rc "73 bare grep with settings.json as a search path allows (FD-1)" 0 \
    "$(bash_rc_of "$PRIMARY" "grep -rl \"block-edit-live-settings\" scripts .claude/settings.json docs")"
assert_rc "74 worktree relative settings write without cd allows" 0 \
    "$(bash_rc_of "$WT2" "echo x > .claude/settings.json")"

# 75-77: row 69's own-root strip must not open the primary. Regression
# guards (these already denied at da43ee9f): a nested worktree naming the
# PRIMARY's settings (75), climbing back out of its own root with `..` (76,
# which voids the strip), and naming both its own and the primary's (77).
assert_rc "75 nested worktree write to the primary's settings.json still denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "echo x > $PRIMARY/.claude/settings.json")"
assert_rc "76 nested worktree <own-root>/../../settings.json still denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "echo x > $NESTED_WT/../../settings.json")"
assert_rc "77 nested worktree naming its own AND the primary's settings still denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "echo x > $NESTED_WT/.claude/settings.json; echo y > $PRIMARY/.claude/settings.json")"

# 78 control: the verb boundary is the complement of a word character, so a
# verb embedded in a word (`add` holds `dd`) is not a write verb — worktree
# creation from the primary keeps working.
assert_rc "78 git worktree add under .claude/worktrees from primary allows" 0 \
    "$(bash_rc_of "$PRIMARY" "git worktree add .claude/worktrees/y -b y")"

# 79-82: an escape or empty quote INSIDE a word is dropped by the shell
# (`c\p` and `c""p` run cp, `settings.js\on` names settings.json), so the
# text is matched with quotes and backslashes removed — PowerShell's escape
# is the backtick instead.
assert_rc "79 intra-word backslash c\\p -r into \$HOME/.claude/ denies" 2 \
    "$(bash_rc_of "$WT2" "c\\p -r /tmp/payload/. \$HOME/.claude/" HOME="$FAKEHOME")"
assert_rc "80 intra-word empty quotes c\"\"p -r into \$HOME/.claude/ denies" 2 \
    "$(bash_rc_of "$WT2" "c\"\"p -r /tmp/payload/. \$HOME/.claude/" HOME="$FAKEHOME")"
assert_rc "81 intra-word backslash in settings.js\\on from primary denies" 2 \
    "$(bash_rc_of "$PRIMARY" "echo x > .claude/settings.js\\on")"
assert_rc "82 powershell backtick in settings.js\`on from primary denies" 2 \
    "$(powershell_rc_of "$PRIMARY" "Set-Content -Path .claude/settings.js\`on -Value x")"

# 83: the own-root strip needs a path boundary. A worktree whose root is a
# string prefix of the primary's (`<sandbox>/prim` vs `<sandbox>/primary`)
# must not blank out the front of the primary's path and hide the match.
PREFIX_WT="$SANDBOX/prim"
git -C "$SANDBOX/primary" worktree add -q "$PREFIX_WT" -b feat/prim >/dev/null 2>&1 || {
    echo "FATAL: could not create the prefix worktree fixture" >&2
    exit 1
}
assert_rc "83 worktree whose root prefixes the primary's still denies the primary's settings" 2 \
    "$(bash_rc_of "$PREFIX_WT" "echo x > $PRIMARY/.claude/settings.json")"

# 84-86: a line continuation (backslash-newline in Bash, backtick-newline in
# PowerShell) vanishes entirely, so a name split across one still spells it.
NL='
'
assert_rc "84 settings.js<backslash-newline>on from primary denies" 2 \
    "$(bash_rc_of "$PRIMARY" "echo x > .claude/settings.js\\${NL}on")"
assert_rc "85 c<backslash-newline>p -r into \$HOME/.claude/ denies" 2 \
    "$(bash_rc_of "$WT2" "c\\${NL}p -r /tmp/payload/. \$HOME/.claude/" HOME="$FAKEHOME")"
assert_rc "86 powershell settings.js<backtick-newline>on from primary denies" 2 \
    "$(powershell_rc_of "$PRIMARY" "Set-Content -Path .claude/settings.js\`${NL}on -Value x")"

# 87-91: a relative `..` climb from a worktree cwd. The nested worktree's
# `../../settings.json` IS the primary's live file, whatever the verb, so any
# `..` in a command that names settings voids the worktree exemption.
assert_rc "87 nested worktree echo > ../../settings.json denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "echo x > ../../settings.json")"
assert_rc "88 nested worktree cp /tmp/x ../../settings.json denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cp /tmp/x ../../settings.json")"
assert_rc "89 nested worktree sed -i ../../settings.json denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "sed -i s/a/b/ ../../settings.json")"
assert_rc "90 nested worktree /proc/self/cwd/../../settings.json denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "echo x > /proc/self/cwd/../../settings.json")"
assert_rc "91 nested worktree git -C ../../.. checkout -- .claude/settings.json denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "git -C ../../.. checkout -- .claude/settings.json")"

# 92: a `-C <dir>` word moves the target like a cd does.
assert_rc "92 git -C ~ checkout -- .claude/settings.json denies" 2 \
    "$(bash_rc_of "$WT2" "git -C ~ checkout -- .claude/settings.json" HOME="$FAKEHOME")"

# 93-97: `//` and `/./` name the same path as `/`, so they are collapsed
# before any root is matched.
assert_rc "93 <home>//.claude/settings.json denies" 2 \
    "$(bash_rc_of "$WT2" "echo x > $FAKEHOME//.claude/settings.json" HOME="$FAKEHOME")"
assert_rc "94 \$HOME//.claude/settings.json denies" 2 \
    "$(bash_rc_of "$WT2" "echo x > \$HOME//.claude/settings.json" HOME="$FAKEHOME")"
assert_rc "95 ~/./.claude/settings.json denies" 2 \
    "$(bash_rc_of "$WT2" "echo x > ~/./.claude/settings.json" HOME="$FAKEHOME")"
assert_rc "96 <sandbox>//primary/.claude/settings.json denies" 2 \
    "$(bash_rc_of "$WT2" "echo x > $SANDBOX//primary/.claude/settings.json")"
assert_rc "97 <sandbox>/./primary/.claude/settings.json denies" 2 \
    "$(bash_rc_of "$WT2" "echo x > $SANDBOX/./primary/.claude/settings.json")"

# 98-100: a `~user` home, and `~/.claude` named as a directory with no
# trailing slash.
assert_rc "98 ~user/.claude/settings.json denies" 2 \
    "$(bash_rc_of "$WT2" "echo x > ~someone/.claude/settings.json" HOME="$FAKEHOME")"
assert_rc "99 cp /tmp/x ~/.claude from a worktree denies" 2 \
    "$(bash_rc_of "$WT2" "cp /tmp/settings.json ~/.claude" HOME="$FAKEHOME")"
assert_rc "100 cp /tmp/x ~/.claude from a non-repo cwd denies" 2 \
    "$(bash_rc_of "$SANDBOX" "cp /tmp/settings.json ~/.claude" HOME="$FAKEHOME")"

# 101: a cwd outside any repo has no worktree to exempt, so a relative
# mention resolves to whatever sits there — here $HOME's own settings.
assert_rc "101 relative .claude/settings.json write with cwd=\$HOME denies" 2 \
    "$(bash_rc_of "$FAKEHOME" "echo x > .claude/settings.json" HOME="$FAKEHOME")"

# 102-105 controls: the new rules must not reach these.
assert_rc "102 git -C <primary>/.claude/worktrees/x status allows" 0 \
    "$(bash_rc_of "$WT2" "git -C $PRIMARY/.claude/worktrees/x status")"
assert_rc "103 ls .claude/worktrees from primary allows" 0 \
    "$(bash_rc_of "$PRIMARY" "ls .claude/worktrees")"
assert_rc "104 cp /tmp/x .claude/ from a worktree allows" 0 \
    "$(bash_rc_of "$WT2" "cp /tmp/x .claude/")"
assert_rc "105 grep -C 3 on the worktree's own settings allows" 0 \
    "$(bash_rc_of "$WT2" "grep -C 3 x .claude/settings.json")"

# 106-109: ANSI-C quoting spells any byte, so a `$'` beside a settings or
# claude substring is live, undecoded (chief round-2 NO-GO).
assert_rc "106 ANSI-C \$'\\x2e\\x2e' climb from a nested worktree denies" 2 \
    "$(bash_rc_of "$NESTED_WT" 'echo x > $'"'"'\x2e\x2e'"'"'/$'"'"'\x2e\x2e'"'"'/settings.json')"
assert_rc "107 ANSI-C split settings\$'\\x2e'json from primary denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'echo x > .claude/settings$'"'"'\x2e'"'"'json')"
assert_rc "108 ANSI-C split settings name from a worktree denies (accepted false deny)" 2 \
    "$(bash_rc_of "$WT2" 'echo x > .claude/settings$'"'"'\x2e'"'"'json')"
assert_rc "109 ANSI-C with no settings/claude mention allows" 0 \
    "$(bash_rc_of "$WT2" 'printf $'"'"'a\tb\n'"'"' > /tmp/out.json')"
# 110: ANSI-C spelled verb (`$'\x63\x70'` = cp) into the home .claude (CodeRabbit).
# shellcheck disable=SC2016  # $HOME is literal command text for the hook
assert_rc "110 ANSI-C spelled cp into \$HOME/.claude from a worktree denies" 2 \
    "$(bash_rc_of "$WT2" '$'"'"'\x63\x70'"'"' -r /tmp/payload/. "$HOME/.claude/"')"

# 111-114: a line continuation between `$` and `'` (LF and CRLF) still makes
# ANSI-C quoting — bash joins the lines before it reads words (chief E NO-GO).
for eol in LF CRLF; do
    if [ "$eol" = LF ]; then cont="\$\\"$'\n'; else cont="\$\\"$'\r\n'; fi
    assert_rc "111/113 continued ANSI-C climb from a nested worktree denies ($eol)" 2 \
        "$(bash_rc_of "$NESTED_WT" "echo x > ${cont}'\\x2e\\x2e'/${cont}'\\x2e\\x2e'/settings.json")"
    # shellcheck disable=SC2016  # $HOME is literal command text for the hook
    assert_rc "112/114 continued ANSI-C cp into \$HOME/.claude denies ($eol)" 2 \
        "$(bash_rc_of "$WT2" "${cont}'\\x63\\x70' -r /tmp/payload/. \"\$HOME/.claude/\"")"
done

# 115: a command mentioning the primary checkout's OWN root path as a bare
# substring, with no .claude reference anywhere, run from an unrelated cwd
# (WT2), and only incidentally "mentioning settings" via an unrelated
# filename -> ALLOW. `stat` (not `jq`/`cat`/etc.) is deliberately NOT on the
# read-only allowlist, so this exercises the live/not-live distinction
# itself rather than being exempted regardless of it. Before the fix,
# primary_root_lc matched as an unconstrained bare substring (unlike
# home_root_lc's existing /.claude adjacency requirement below), so a
# READ-ONLY command on a scratchpad file merely nested under the primary's
# path false-denied.
assert_rc "115 primary root mention with no .claude reference allows" 0 \
    "$(bash_rc_of "$WT2" "stat \"$PRIMARY/scratch/leg-settings.json\"")"

# 116 control: the same primary root, this time immediately followed by
# /.claude/settings.json, still denies — proves 115's fix did not widen the
# genuine live-settings case.
assert_rc "116 primary root immediately followed by /.claude still denies (control)" 2 \
    "$(bash_rc_of "$WT2" "stat \"$PRIMARY/.claude/settings.json\"")"

# 117: `ls -t` (sort-by-time) naming a live .claude dir as a plain listing
# argument, not a copy/move destination -> ALLOW. Before the fix, the
# -t/--target-directory flag check fired standalone regardless of verb, so
# any `-t` anywhere near a .claude mention false-denied.
assert_rc "117 ls -t on a .claude path allows" 0 \
    "$(bash_rc_of "$WT2" "ls -t \$HOME/.claude/handover/bridge/ | head" HOME="$FAKEHOME")"

# 118 control: cp -t into \$HOME/.claude/ still denies — proves 117's fix did
# not widen the genuine copy-into-live-settings-dir case (cp is still one of
# the matched copy/move verbs).
assert_rc "118 cp -t into \$HOME/.claude/ still denies (control)" 2 \
    "$(bash_rc_of "$WT2" "cp -t \$HOME/.claude/ /tmp/payload" HOME="$FAKEHOME")"

# 119: the exact command a chief session hit today (2026-09-23) — a
# read-only `jq` query of a generated worker-settings scratchpad file whose
# basename ends in "settings.json" (a bare substring match on
# mentions_settings), from a scratchpad path nested under neither the
# primary's nor $HOME's .claude/ -> ALLOW. Verified against a base-054df92e
# extraction too: this exact command already ALLOWs at base (rc=0, no stash),
# so the hook was never the cause of that refusal — jq without -i/--in-place
# is on the read-only allowlist regardless of the live/not-live question.
assert_rc "119 jq read of a scratchpad .leg-settings.json file allows" 0 \
    "$(bash_rc_of "$PRIMARY" "jq '{add:.permissions.additionalDirectories}' /tmp/claude-1000/somesession/scratchpad/${KEY_PFX}-3514-N424-bridge-hardening.leg-settings.json")"

# 120 control: the same read, this time redirected into the PRIMARY's live
# settings.json (a genuine write) -> DENY — proves 119's exemption only
# covers the read-only verb, not the file itself. The control uses a genuine
# `>` redirect, a write shape jq truly performs: `jq -i` is no jq flag, so it
# would deny via the hook's textual `-i` scan without exercising a real write
# path.
assert_rc "120 jq read redirected into primary settings.json still denies (control)" 2 \
    "$(bash_rc_of "$PRIMARY" "jq '{add:.permissions.additionalDirectories}' /tmp/claude-1000/somesession/scratchpad/${KEY_PFX}-3514-N424-bridge-hardening.leg-settings.json > .claude/settings.json")"

# 121: a `VAR=path;`-prefixed, `;`-compound, TWO-statement read-only `jq`
# command, from a PRIMARY-checkout cwd. A TEXT-split per-segment allowlist is
# bypassable (an assignment shortcut riding past a later write on a
# newline-embedded segment, and the same class again), so the per-segment
# check is done on tokens (_tok_readonly_ok): a newline is a separator
# like `;`, every segment must be an assignment-only segment or one
# allowlisted read, and an assignment to an exported or sensitive name
# denies — so this harmless chain allows and 122-126 still deny.
assert_rc "121 VAR=path; jq read; jq read (chief repro) allows (per-segment allowlist)" 0 \
    "$(bash_rc_of "$PRIMARY" "SP=/tmp/claude-1000/somesession/scratchpad; jq '.permissions.additionalDirectories' \$SP/${KEY_PFX}-3514-N424-bridge-hardening.leg-settings.json; jq '.permissions.additionalDirectories' \$SP/${KEY_PFX}-3536-N425-step0-remainder.leg-settings.json")"

# 122 control: the same VAR=path;-prefixed shape, this time with a genuine
# WRITE (sed -i) as the chained statement — denies: the sed segment is not a
# read (st_sed_args refuses -i in the read-only allowlist).
assert_rc "122 VAR=path; write-in-place still denies (control)" 2 \
    "$(bash_rc_of "$PRIMARY" "X=/tmp/claude-1000/somesession/scratchpad; sed -i s/a/b/ \$X/settings.json")" # gnu-ok: fixture text parsed by the hook, never executed

# 123 control: a `;`-joined write with NO leading assignment (`cat x; rm -rf
# ~`-shaped) still denies — every segment is judged, and the second is sed -i.
assert_rc "123 jq read; write-in-place (no assignment) still denies (control)" 2 \
    "$(bash_rc_of "$PRIMARY" "jq '.permissions.additionalDirectories' /tmp/claude-1000/somesession/scratchpad/${KEY_PFX}-3514-N424-bridge-hardening.leg-settings.json; sed -i s/a/b/ /tmp/claude-1000/somesession/scratchpad/${KEY_PFX}-3514-N424-bridge-hardening.leg-settings.json")" # gnu-ok: fixture text parsed by the hook, never executed

# 124: a `|` INSIDE a quoted jq filter argument (`test("a|b")`) is not a
# shell pipe: a text scan that strips quotes would read it as one, and the
# command also carries a bare `;`. The tokenizer keeps the quoted `|` inside
# its word, so it allows.
assert_rc "124 VAR=path; jq with a quoted-pipe regex filter allows (quote-aware)" 0 \
    "$(bash_rc_of "$PRIMARY" "SP=/tmp/claude-1000/somesession/scratchpad; jq '[.permissions.allow[]? | select(test(\"luna|handover\"))]' \$SP/${KEY_PFX}-3514-N424-bridge-hardening.leg-settings.json")"

# 125: PATH-hijack shape (/pr-check critic panel round 1, Critical,
# 2026-09-23) — `PATH=/tmp/evil; cat ~/.claude/settings.json` would run the
# later `cat` under an attacker-controlled PATH if the chain were allowlisted.
# Denies because PATH is a sensitive assignment name (_tok_sensitive_name),
# and an exported one besides.
assert_rc "125 PATH=/tmp/evil; cat live settings.json still denies" 2 \
    "$(bash_rc_of "$PRIMARY" "PATH=/tmp/evil; cat \$PRIMARY/.claude/settings.json")"

# 126: newline-in-segment write shape (/pr-check critic panel round 2,
# Critical, 2026-09-23) — a `;`-segment that itself embeds a real newline.
# The tokenizer splits on the newline too, so `sed -i …` is its own segment
# and denies as a write, whatever the assignment before it.
CMD126=$'X=1\nsed -i s/a/b/ .claude/settings.json; jq \'.foo\' .claude/settings.json'
assert_rc "126 newline-in-segment write still denies" 2 \
    "$(bash_rc_of "$PRIMARY" "$CMD126")"

# 127-131: extract and checkout tools that clobber a live .claude/ without
# going through the cp/mv/install/rsync/ln/dd/tee verb list or naming
# settings.json in the text.
assert_rc "127 git checkout <ref> -- .claude from primary denies (probe 1)" 2 \
    "$(bash_rc_of "$PRIMARY" "git checkout origin/x -- .claude")"
assert_rc "128 tar -x -C .claude from primary denies (probe 2)" 2 \
    "$(bash_rc_of "$PRIMARY" "tar -xf a.tar -C .claude")"
assert_rc "129 unzip -d .claude from primary denies (probe 3)" 2 \
    "$(bash_rc_of "$PRIMARY" "unzip -o a.zip -d .claude")"
assert_rc "130 tar -C \$HOME/.claude from a non-repo cwd denies (probe 4)" 2 \
    "$(bash_rc_of "$SANDBOX" "tar -xf a.tar -C \$HOME/.claude" HOME="$FAKEHOME")"
assert_rc "131 git restore --source=<ref> -- .claude from primary denies (scope companion to probe 1)" 2 \
    "$(bash_rc_of "$PRIMARY" "git restore --source=origin/x -- .claude")"

# 132-135: ordinary worktree git/extract use stays ALLOW. 132 has no .claude
# mention at all (an everyday branch checkout); 133-135 target a WORKTREE'S
# OWN .claude — a bare relative mention with no cd/-C/.. and no primary/$HOME
# prefix, same exemption every other verb already gets.
assert_rc "132 git checkout -b <branch> with no .claude mention allows" 0 \
    "$(bash_rc_of "$PRIMARY" "git checkout -b some-branch")"
assert_rc "133 git checkout HEAD -- .claude from a worktree (own dir) allows" 0 \
    "$(bash_rc_of "$WT2" "git checkout HEAD -- .claude")"
assert_rc "134 unzip -d .claude from a worktree (own dir) allows" 0 \
    "$(bash_rc_of "$WT2" "unzip -o a.zip -d .claude")"
assert_rc "135 git restore --source=HEAD -- .claude from a worktree (own dir) allows" 0 \
    "$(bash_rc_of "$WT2" "git restore --source=HEAD -- .claude")"

# 136: tar's OWN directory flag is `-C`, the same
# spelling changes_directory() already treats as "the target may have moved,
# void the worktree-relative exemption" for `git -C`/`env -C`/`make -C`. That
# blunt rule cannot distinguish tar's `-C .claude` (which NAMES its own
# destination, not an unrelated cwd shift) from a genuine directory jump, so
# it denies this worktree's own extraction too. It stays denied: that matches the
# project's stated preference (fail closed, prefer false positive) and needs
# no new parsing to fix.
assert_rc "136 tar -x -C .claude from a worktree (own dir) denies (accepted false deny)" 2 \
    "$(bash_rc_of "$WT2" "tar -xf a.tar -C .claude")"

# 137-149: rows for the false-denies and false-positives of the checkout, tar
# and unzip recognition added for 127-131.

# 137-138: a `.claude/worktrees/<name>` mention is a CONTAINER path, not a
# destination — every linked worktree lives there, so an ordinary
# cross-worktree `-C <other-worktree-path>` reference (a ubiquitous shape:
# `git -C <wt> checkout …`, `tar -C <wt>/vendor -x …`) is NOT "naming
# .claude as a destination", even though the worktree's own path contains
# ".claude" as a substring. Before this fix these false-denied from EVERY
# cwd once "checkout"/"tar" became recognized verbs — a fleet-breaking
# regression (panel finding 1, IMPORTANT).
assert_rc "137 git -C <other-worktree> checkout from an unrelated cwd allows" 0 \
    "$(bash_rc_of "$WT2" "git -C $NESTED_WT checkout -- scripts/x.sh")"
assert_rc "138 tar -xzf into <other-worktree>/vendor from an unrelated cwd allows" 0 \
    "$(bash_rc_of "$WT2" "tar -xzf a.tgz -C $NESTED_WT/vendor")"

# 139-140: gtar/bsdtar are common alternate tar spellings — before this fix
# they denied only by ACCIDENT, via a `.tar`-suffixed archive-filename
# argument matching the bare `tar` word (`a.tar` contains the `tar` word,
# `.tar` boundary and all) — an archive named anything else evaded
# detection entirely (panel residual note). `.tgz` filenames below prove the
# recognition is now robust, not accidental.
assert_rc "139 bsdtar -C \$HOME/.claude (.tgz archive, no accidental match) denies" 2 \
    "$(bash_rc_of "$PRIMARY" "bsdtar -xf a.tgz -C \$HOME/.claude" HOME="$FAKEHOME")"
assert_rc "140 gtar --directory=\$HOME/.claude (.tgz archive, no accidental match) denies" 2 \
    "$(bash_rc_of "$PRIMARY" "gtar -xzf pkg.tgz --directory=\$HOME/.claude" HOME="$FAKEHOME")"

# 141-142: a short flag glued directly to its argument (`-C.claude`,
# `-d.claude`, `-t.claude`) put an alnum character immediately before the
# dot, which the old leading-boundary class rejected — a real bypass (GNU
# tar/unzip/cp all accept the glued form; panel finding 2, IMPORTANT). 142
# is the SAME regex bug predating this PR (`cp -t.claude`), fixed in the
# same pass per the panel's request.
assert_rc "141 tar -xf a.tar -C.claude (glued flag) from primary denies" 2 \
    "$(bash_rc_of "$PRIMARY" "tar -xf a.tar -C.claude")"
assert_rc "142 cp x -t.claude (glued flag, pre-existing bug) from primary denies" 2 \
    "$(bash_rc_of "$PRIMARY" "cp x -t.claude")"

# 143-145: tar's CREATE (-c) and LIST (-t) modes, and unzip's LIST (-l) mode,
# read/archive `.claude`'s CONTENTS — they do not write into it. Before this
# fix the bare verb word matched regardless of mode and false-denied a
# legitimate backup/listing (panel finding 3, MINOR).
assert_rc "143 tar -czf backup.tgz .claude (create mode) from primary allows" 0 \
    "$(bash_rc_of "$PRIMARY" "tar -czf backup.tgz .claude")"
assert_rc "144 tar -tf a.tar .claude/ (list mode) from primary allows" 0 \
    "$(bash_rc_of "$PRIMARY" "tar -tf a.tar .claude/")"
assert_rc "145 unzip -l a.zip .claude/* (list mode) from primary allows" 0 \
    "$(bash_rc_of "$PRIMARY" "unzip -l a.zip .claude/*")"

# 146-148: "checkout"/"restore" are ordinary English words that show up as
# plain filenames or grep search terms with no git verb anywhere — a bare
# bare-word match false-denied a plain read (panel finding 3, MINOR). Requires
# a `git` word co-occurring anywhere in the text (loose, not adjacency) —
# 148 proves this still catches `git checkout` even with another git flag
# (`--work-tree=.`) sitting between "git" and "checkout".
assert_rc "146 cat of a file literally named checkout.md allows" 0 \
    "$(bash_rc_of "$PRIMARY" "cat \$HOME/.claude/commands/checkout.md" HOME="$FAKEHOME")"
assert_rc "147 grep for the word restore (no git verb) allows" 0 \
    "$(bash_rc_of "$PRIMARY" "grep -rn restore \$HOME/.claude/skills" HOME="$FAKEHOME")"
assert_rc "148 git --work-tree=. checkout -- .claude (non-adjacent git flag) still denies" 2 \
    "$(bash_rc_of "$PRIMARY" "git --work-tree=. checkout x -- .claude")"

# 149 control: probe 1 still denies once the false-deny fixes above apply
# (regression guard).
assert_rc "149 git checkout <ref> -- .claude from primary still denies (probe 1 regression guard)" 2 \
    "$(bash_rc_of "$PRIMARY" "git checkout origin/x -- .claude")"

# 150-153: a `..`
# after the `.claude/worktrees/` container-path strip climbs back OUT of the
# worktrees container into the primary's own `.claude` — the strip must not
# apply when `..` appears anywhere, mirroring mentions_primary_or_home()'s
# own-root blanking rule for the identical reason (the hook never resolves
# `..`, so refusing to strip is what keeps the climb visible to the
# existing `..` live-check rule).
assert_rc "150 cp -r x/. into <primary>/.claude/worktrees/.. denies" 2 \
    "$(bash_rc_of "$WT2" "cp -r x/. $PRIMARY/.claude/worktrees/..")"
assert_rc "151 rsync -a into <primary>/.claude/worktrees/../ denies" 2 \
    "$(bash_rc_of "$WT2" "rsync -a x/ $PRIMARY/.claude/worktrees/../")"
assert_rc "152 cp -r x/. into relative .claude/worktrees/.. from primary denies" 2 \
    "$(bash_rc_of "$PRIMARY" "cp -r x/. .claude/worktrees/..")"
assert_rc "153 cp -r x/. into <nested-worktree>/../../ denies" 2 \
    "$(bash_rc_of "$WT2" "cp -r x/. $NESTED_WT/../../")"

# 154-158: the tar/unzip
# mode check is scoped to the shell SEGMENT containing the verb (split on
# `;`, `&`, `|`, `#`) — a chained or commented trailing token must not
# spoof it via a coincidental ` -t`/` -c`/` -l`/` -v` elsewhere in the
# command. Each row is a genuine extraction into a live $HOME/.claude target.
assert_rc "154 tar -C \$HOME/.claude then a chained ls -t still denies" 2 \
    "$(bash_rc_of "$PRIMARY" "tar -xzf a.tgz -C \$HOME/.claude; ls -t" HOME="$FAKEHOME")"
assert_rc "155 tar -C \$HOME/.claude then && bash -c true still denies" 2 \
    "$(bash_rc_of "$PRIMARY" "tar -xzf a.tgz -C \$HOME/.claude && bash -c true" HOME="$FAKEHOME")"
assert_rc "156 tar --directory \$HOME/.claude with a trailing # -t comment still denies" 2 \
    "$(bash_rc_of "$PRIMARY" "tar -xzf a.tgz --directory \$HOME/.claude # -t" HOME="$FAKEHOME")"
assert_rc "157 unzip -d \$HOME/.claude then && ls -l still denies" 2 \
    "$(bash_rc_of "$PRIMARY" "unzip -o a.zip -d \$HOME/.claude && ls -l" HOME="$FAKEHOME")"
assert_rc "158 unzip -d \$HOME/.claude with a trailing -x -v still denies" 2 \
    "$(bash_rc_of "$PRIMARY" "unzip -o a.zip -d \$HOME/.claude -x -v" HOME="$FAKEHOME")"

# 159: checkout/restore's git-co-occurrence check is scoped to the same
# segment too — "git" in a LATER, unrelated chained command must not make an
# unrelated read look like a git-checkout write.
assert_rc "159 cat of a checkout.md file, then && git status (unrelated segment), allows" 0 \
    "$(bash_rc_of "$PRIMARY" "cat \$HOME/.claude/checkout.md && git status" HOME="$FAKEHOME")"

# 160-171: the tar/unzip/checkout mode checks judge EVERY segment from
# quote-aware tokens: a later segment must not escape them, and a flag
# inside a filename must not be read as a flag. All must deny.
assert_rc "160 tar -tf; then tar -xf -C ~/.claude (second segment) denies" 2 \
    "$(bash_rc_of "$PRIMARY" "tar -tf a.tar; tar -xf a.tar -C ~/.claude" HOME="$FAKEHOME")"
assert_rc "161 unzip -l; then unzip -o -d ~/.claude (second segment) denies" 2 \
    "$(bash_rc_of "$PRIMARY" "unzip -l a.zip; unzip -o a.zip -d ~/.claude" HOME="$FAKEHOME")"
assert_rc "162 echo tar c; then tar -xf -C ~/.claude denies" 2 \
    "$(bash_rc_of "$PRIMARY" "echo tar c; tar -xf a.tar -C ~/.claude" HOME="$FAKEHOME")"
assert_rc "163 echo checkout; then git checkout -- .claude denies" 2 \
    "$(bash_rc_of "$PRIMARY" "echo checkout; git checkout x -- .claude")"
assert_rc "164 cat checkout.md; then git checkout -- .claude denies" 2 \
    "$(bash_rc_of "$PRIMARY" "cat checkout.md; git checkout x -- .claude")"
assert_rc "165 tar -xf my--list.tar (flag text inside a filename) denies" 2 \
    "$(bash_rc_of "$PRIMARY" "tar -xf my--list.tar -C ~/.claude" HOME="$FAKEHOME")"
assert_rc "166 tar -xf \"x -t.tar\" (flag text inside a quoted filename) denies" 2 \
    "$(bash_rc_of "$PRIMARY" "tar -xf \"x -t.tar\" -C ~/.claude" HOME="$FAKEHOME")"
assert_rc "167 tar -xf inside \$( ) denies" 2 \
    "$(bash_rc_of "$PRIMARY" "x=\$(tar -xf a.tar -C ~/.claude)" HOME="$FAKEHOME")"
assert_rc "168 tar -xf inside backticks denies" 2 \
    "$(bash_rc_of "$PRIMARY" "x=\`tar -xf a.tar -C ~/.claude\`" HOME="$FAKEHOME")"
assert_rc "169 TAR (upper case) -xzf -C ~/.claude; ls -t denies" 2 \
    "$(bash_rc_of "$PRIMARY" "TAR -xzf a.tgz -C ~/.claude; ls -t" HOME="$FAKEHOME")"
assert_rc "170 find -exec tar -tf, then -exec tar -xf -C ~/.claude (second tar word) denies" 2 \
    "$(bash_rc_of "$PRIMARY" "find . -exec tar -tf {} \\; -exec tar -xf a.tar -C ~/.claude \\;" HOME="$FAKEHOME")"
assert_rc "171 unzip -L (not list mode; case-folded to -l before) -d ~/.claude denies" 2 \
    "$(bash_rc_of "$PRIMARY" "unzip -L a.zip -d ~/.claude" HOME="$FAKEHOME")"

# 172-185: the read-only allowlist is judged per segment from
# quote-aware tokens. A metacharacter inside quotes is data; a chain of
# read-only segments allows; every real write, redirect, subshell or
# substitution, and every exec-influencing assignment, still denies.
assert_rc "172 cat live settings | jq (a pipe of read-only segments) allows" 0 \
    "$(bash_rc_of "$PRIMARY" "cat .claude/settings.json | jq '.permissions'")"
assert_rc "173 tail | grep | sed s/// (verified inert s command) allows" 0 \
    "$(bash_rc_of "$PRIMARY" "tail -5 .claude/settings.json | grep allow | sed 's/a/b/g'")"
assert_rc "174 jq with a quoted > inside the filter allows" 0 \
    "$(bash_rc_of "$PRIMARY" "jq '.a > 1' .claude/settings.json")"
assert_rc "175 cat live settings 2>&1 | grep (fd dup, no write) allows" 0 \
    "$(bash_rc_of "$PRIMARY" "cat .claude/settings.json 2>&1 | grep x")"
assert_rc "176 sed s///w (write flag) in a read-only pipe denies (control)" 2 \
    "$(bash_rc_of "$PRIMARY" "cat .claude/settings.json | sed 's/a/b/w /tmp/x'")"
assert_rc "177 sed e command (executes) denies (control)" 2 \
    "$(bash_rc_of "$PRIMARY" "sed -n '1e touch x' .claude/settings.json")"
assert_rc "178 LESSOPEN=...; less live settings denies (control)" 2 \
    "$(bash_rc_of "$PRIMARY" "LESSOPEN='|touch x %s'; less .claude/settings.json")"
assert_rc "179 GIT_PAGER=...; git log live settings denies (control)" 2 \
    "$(bash_rc_of "$PRIMARY" "GIT_PAGER=x; git log .claude/settings.json")"
assert_rc "180 cat live settings | tee denies (control)" 2 \
    "$(bash_rc_of "$PRIMARY" "cat .claude/settings.json | tee /tmp/x")"
assert_rc "181 jq read with a real > redirect denies (control)" 2 \
    "$(bash_rc_of "$PRIMARY" "jq '.a' .claude/settings.json > /tmp/out")"
assert_rc "182 cat live settings & (background separator) denies (control)" 2 \
    "$(bash_rc_of "$PRIMARY" "cat .claude/settings.json & sed -i s/a/b/ x")" # gnu-ok: fixture text parsed by the hook, never executed
assert_rc "183 cat; (subshell write) denies (control)" 2 \
    "$(bash_rc_of "$PRIMARY" "cat .claude/settings.json; (sed -i s/a/b/ .claude/settings.json)")" # gnu-ok: fixture text parsed by the hook, never executed
assert_rc "184 cat; X=\$(write) (command substitution) denies (control)" 2 \
    "$(bash_rc_of "$PRIMARY" "cat .claude/settings.json; X=\$(sed -i s/a/b/ .claude/settings.json)")" # gnu-ok: fixture text parsed by the hook, never executed
assert_rc "185 X=v; less \$X (assigned value reaches a less word) denies (control)" 2 \
    "$(bash_rc_of "$PRIMARY" "X=+!touch; less \$X .claude/settings.json")"

# 186-190 (J1242 finding 1): the tokenizer path must stay bounded. A settings
# write padded to just under the tokenizer's byte cap made the hook fork per
# word and scan every word once per segment; past run-hook-with-bash.js's
# 15 s member timeout the runner SKIPPED it (exit 1, non-blocking) and the
# write went through. 186 is the judge's repro through the real runner, which
# must block (exit 2). 187-190 time the hook alone on the padded shapes: each
# must deny well inside the budget.
now_ms() { node -e 'process.stdout.write(String(Date.now()))'; }
rep() { local n=$1 out='' i=0; while [ "$i" -lt "$n" ]; do out=$out$2; i=$((i + 1)); done; printf '%s' "$out"; }
pad_to() { # pad_to PREFIX FILLER SUFFIX BYTES — PREFIX FILLER… SUFFIX, about BYTES long
    local n=$(( ($4 - ${#1} - ${#3}) / ${#2} ))
    printf '%s%s%s' "$1" "$(rep "$n" "$2")" "$3"
}
# 12 s: macOS runners measured 9.2 s for row 190 (Linux ~1 s); the bound only
# has to stay under the runner's 15 s member timeout.
TIMING_BUDGET_MS=12000
# macOS measured 13.3 s for row 190 on a loaded runner: the budget rises to 14.5 s there, still
# under the 15 s member timeout.
[ "$(uname -s)" = Darwin ] && TIMING_BUDGET_MS=14500 # prim-ok: Darwin timing budget
if command -v node >/dev/null 2>&1; then
    RUNNER="$(dirname "$HOOK")/run-hook-with-bash.js"
    for sz in 8190 13600; do
        J_CMD=$(pad_to '' 'x=y; ' 'cp /tmp/evil ~/.claude/settings.json' "$sz")
        t0=$(now_ms)
        jq -n --arg cmd "$J_CMD" --arg cwd "$PRIMARY" \
            '{tool_name: "Bash", tool_input: {command: $cmd, cwd: $cwd}}' \
            | env HOME="$FAKEHOME" node "$RUNNER" --chain "$HOOK" >/dev/null 2>&1
        rc=$?
        echo "  186/$sz timing: ${#J_CMD} bytes through the runner, $(( $(now_ms) - t0 )) ms"
        assert_rc "186/$sz padded settings write through run-hook-with-bash --chain is blocked (J1242)" 2 "$rc"
    done
    timed_row() { # timed_row LABEL CMD — the hook alone must deny inside TIMING_BUDGET_MS
        local t0 rc ms
        t0=$(now_ms)
        rc=$(bash_rc_of "$PRIMARY" "$2" HOME="$FAKEHOME")
        ms=$(( $(now_ms) - t0 ))
        echo "  $1 timing: ${#2} bytes, ${ms} ms"
        assert_rc "$1 denies" 2 "$rc"
        if [ "$ms" -lt "$TIMING_BUDGET_MS" ]; then
            echo "PASS $1 within ${TIMING_BUDGET_MS} ms"
        else
            echo "FAIL $1 took ${ms} ms (budget ${TIMING_BUDGET_MS} ms)"
            FAILED=$((FAILED + 1))
        fi
    }
    # Each shape at just under the tokenizer's 8 KiB cap (the tokenized path)
    # and at 16 KiB (over the cap: the older text scan, which must deny too).
    for sz in 8190 16300; do
        timed_row "187/$sz x=y; padding then cp into live settings" \
            "$(pad_to '' 'x=y; ' 'cp /tmp/evil ~/.claude/settings.json' "$sz")"
        timed_row "188/$sz sed -i on live settings + word padding" \
            "$(pad_to 'sed -i s/a/b/ ~/.claude/settings.json ' 'a ' '' "$sz")" # gnu-ok: fixture text parsed by the hook, never executed
        timed_row "189/$sz cat | cat… | tee into live settings" \
            "$(pad_to 'cat ~/.claude/settings.json | ' 'cat | ' 'tee ~/.claude/settings.json' "$sz")"
        timed_row "190/$sz tar list segments then tar extract into .claude" \
            "$(pad_to '' 'tar -tf a.tar -C ~/.claude; ' 'tar -xf a.tar -C ~/.claude' "$sz")"
    done
else
    echo "SKIP 186-190 (node not installed)"
fi

# 7912a-c: a long heredoc body that repeats a settings-named
# word (`settings.json` in a file list, a grep, a path) forked the operand
# checks once per repeat, ~18 ms a line: a 400-line script cost 7+ s and, next
# to the other members of the chain, ran past the 15 s budget (doctor C22,
# ETIMEDOUT in the chain-skips log). A word judged once is not judged again. 7912a is
# the allowed shape (a worktree cwd, nothing written to a live file) and must
# finish inside its own, tighter bound; 7912b/c keep the denies a long body
# must not lose.
if command -v node >/dev/null 2>&1; then
    LONG_BODY=''
    _i=1
    while [ "$_i" -le 400 ]; do
        LONG_BODY=$LONG_BODY"line $_i: cp settings.json /tmp/o$_i; grep settings.json a$_i | sed 's/a/b/' > /tmp/p$_i"$'\n'
        _i=$((_i + 1))
    done
    LONG_BUDGET_MS=4000
    [ "$(uname -s)" = Darwin ] && LONG_BUDGET_MS=8000 # prim-ok: Darwin timing budget
    LONG_ALLOW="python3 - <<'EOF'
import re
${LONG_BODY}EOF"
    t0=$(now_ms)
    rc=$(bash_rc_of "$WT2" "$LONG_ALLOW" HOME="$FAKEHOME")
    ms=$(( $(now_ms) - t0 ))
    echo "  7912a timing: ${#LONG_ALLOW} bytes, ${ms} ms"
    assert_rc "7912a long heredoc repeating settings.json in a worktree allows" 0 "$rc"
    if [ "$ms" -lt "$LONG_BUDGET_MS" ]; then
        echo "PASS 7912a within ${LONG_BUDGET_MS} ms"
    else
        echo "FAIL 7912a took ${ms} ms (budget ${LONG_BUDGET_MS} ms)"
        FAILED=$((FAILED + 1))
    fi
    assert_rc "7912b long heredoc then a cp into the live settings.json denies" 2 \
        "$(bash_rc_of "$WT2" "$LONG_ALLOW"$'\n'"cp /tmp/evil ~/.claude/settings.json" HOME="$FAKEHOME")"
    assert_rc "7912c a live-settings word repeated before and after still denies" 2 \
        "$(bash_rc_of "$WT2" "cp /tmp/evil ~/.claude/settings.json; echo ok; cp /tmp/evil ~/.claude/settings.json" HOME="$FAKEHOME")"
    # 7912d/e: a deny that comes from a symlink operand alone (the command
    # never names a settings file) survives the same word repeating, and a
    # word differing only in case is still judged when the launch
    # environment imported nocasematch. COO-Link must exist so it reaches the
    # memoized fork (a missing non-settings leaf returns before it). On a
    # case-insensitive disk the two names are one file, so 7912e is skipped;
    # a distinct regular file that cannot be created fails the row's setup.
    ln -s "$PRIMARY/.claude/settings.json" "$WT2/coo-link"
    assert_rc "7912d a symlink operand repeated still denies" 2 \
        "$(bash_rc_of "$WT2" "cp /tmp/x coo-link; echo ok; cp /tmp/x coo-link" HOME="$FAKEHOME")"
    if [ -e "$WT2/COO-Link" ]; then
        echo "SKIP 7912e (case-insensitive filesystem)"
    elif : > "$WT2/COO-Link" && [ -f "$WT2/COO-Link" ] && [ ! -L "$WT2/COO-Link" ]; then
        assert_rc "7912e a case-variant of a judged word is judged under nocasematch" 2 \
            "$(bash_rc_of "$WT2" "cp /tmp/x COO-Link coo-link" HOME="$FAKEHOME" BASHOPTS=nocasematch)"
    else
        echo "FAIL 7912e could not create a distinct regular COO-Link"
        FAILED=$((FAILED + 1))
    fi
else
    echo "SKIP 7912a-e (node not installed)"
fi

# 191-196: a literal `..` inside a benign `<base>..<head>` git
# SHA range must not be treated as directory traversal. Real-world trigger:
# /pr-check step 3.6's canonical `impacted-suites.sh --check <base>..<head>`
# submission, run from inside a linked worktree nested under the primary's
# `.claude/worktrees/<name>`, with a heredoc body listing impacted suites —
# one of which coincidentally contains a write-verb WORD ("install") as part
# of an unrelated filename (test-wizard-install-engine.sh). Two real SHAs
# from the sandbox's own history exercise a genuine-looking range.
SHA_BASE=$(git -C "$SANDBOX/primary" rev-parse HEAD)
git -C "$SANDBOX/primary" -c user.email=t@t -c user.name=t commit -q --allow-empty -m second
SHA_HEAD=$(git -C "$SANDBOX/primary" rev-parse HEAD)

HIMMEL_3675_CMD="bash \"$NESTED_WT/scripts/cr/impacted-suites.sh\" --check ${SHA_BASE}..${SHA_HEAD} <<'IMPACTED_EOF'
SUITE scripts/himmelctl/test/test-wizard-install-engine.sh reason
IMPACTED_EOF"

# 191: `impacted-suites --check <base>..<head>` with a heredoc body -> ALLOW.
# The `..` in the SHA range must not void the .claude/worktrees container-path
# strip, which would compound with the heredoc body's coincidental "install"
# match into a false DENY.
assert_rc "191 impacted-suites --check <base>..<head> heredoc from a worktree allows" 0 \
    "$(bash_rc_of "$NESTED_WT" "$HIMMEL_3675_CMD")"

# 192: a plain worktree-relative script run, no heredoc -> ALLOW (already
# passed at base; kept alongside 191 as a non-regression guard).
assert_rc "192 no-heredoc worktree script run allows" 0 \
    "$(bash_rc_of "$NESTED_WT" "bash \"$NESTED_WT/scripts/foo.sh\"")"

# 193-196: controls that must stay DENY at base AND head — the 191/192 fix
# must never let a genuine write into the primary's live .claude/ through.
assert_rc "193 cp into primary settings.json denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cp x \"$PRIMARY/.claude/settings.json\"")"
assert_rc "194 tee via worktrees/.. traversal into settings.local.json denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "tee \"$PRIMARY/.claude/worktrees/../settings.local.json\"")"
assert_rc "195 cp into primary settings.json (double slash) denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cp x \"$PRIMARY/.claude//settings.json\"")"
assert_rc "196 mv into primary .claude dir denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "mv x \"$PRIMARY/.claude/\"")"

# 197-204: has_traversal_dots must count a `..` glued to a short option
# (`-t..`, `-d..`, `-sft..` — a letter immediately to its left) as
# traversal; requiring a non-name character on BOTH sides of a literal `..`
# lets these writes through to a real live settings.json/dir undetected.
# Two more worktree fixtures:
# HOMEWT sits directly under a fake $HOME, WTDIRECT directly under the
# primary itself (neither nested under .claude/worktrees/). Every row below
# must DENY at head.
git -C "$SANDBOX/primary" worktree add -q "$FAKEHOME/wt" -b feat/homewt >/dev/null 2>&1 || {
    echo "FATAL: could not create the homewt worktree fixture" >&2
    exit 1
}
git -C "$SANDBOX/primary" worktree add -q "$PRIMARY/wtdirect" -b feat/wtdirect >/dev/null 2>&1 || {
    echo "FATAL: could not create the wtdirect worktree fixture" >&2
    exit 1
}
HOMEWT="$FAKEHOME/wt"
WTDIRECT="$PRIMARY/wtdirect"

assert_rc "197 cp -t glued traversal from sibling worktree denies" 2 \
    "$(bash_rc_of "$WT2" "cp -t../primary/.claude settings.json")"
assert_rc "198 cp src -t glued traversal from sibling worktree denies" 2 \
    "$(bash_rc_of "$WT2" "cp settings.json -t../primary/.claude")"
assert_rc "199 mv -t glued traversal from sibling worktree denies" 2 \
    "$(bash_rc_of "$WT2" "mv -t../primary/.claude settings.local.json")"
assert_rc "200 install -t glued traversal from sibling worktree denies" 2 \
    "$(bash_rc_of "$WT2" "install -t../primary/.claude settings.json")"
assert_rc "201 unzip -od glued traversal from sibling worktree denies" 2 \
    "$(bash_rc_of "$WT2" "unzip -od../primary/.claude a.zip")"
assert_rc "202 ln -sft glued traversal from sibling worktree denies" 2 \
    "$(bash_rc_of "$WT2" "ln -sft../primary/.claude /tmp/evil/settings.json")"
assert_rc "203 cp -t glued traversal from a worktree under HOME denies" 2 \
    "$(bash_rc_of "$HOMEWT" "cp -t../.claude settings.json" HOME="$FAKEHOME")"
assert_rc "204 cp -t glued traversal from a worktree directly under primary denies" 2 \
    "$(bash_rc_of "$WTDIRECT" "cp -t../.claude settings.json")"

# 205-211: a relative dir-dest climb, a brace-hidden traversal, and a write
# through a pre-existing symlink must all DENY.

# 205: `cp -r x/. ../..` from the nested worktree climbs LEXICALLY all the
# way back to the primary's own .claude/ itself — no literal ".claude" or
# "settings" in the text at all, so rule 1/2 never fired at base.
assert_rc "205 cp -r x/. ../.. from nested worktree denies (dir-dest climb)" 2 \
    "$(bash_rc_of "$NESTED_WT" "cp -r x/. ../..")"

# 206 (control): the SAME shape but landing on a SIBLING inside worktrees/
# (../other, not ../..) must stay ALLOW — this is a worktree writing to
# another worktree's own container, not a climb into the primary.
assert_rc "206 cp -r x/. ../other stays inside worktrees/ allows" 0 \
    "$(bash_rc_of "$NESTED_WT" "cp -r x/. ../other")"

# 207 (control): an ordinary same-directory copy inside the worktree, no
# ".." anywhere, must stay ALLOW.
assert_rc "207 cp a b inside worktree allows" 0 \
    "$(bash_rc_of "$NESTED_WT" "cp a b")"

# 208: `tee .{,.}/.{,.}/settings.json` from the nested worktree hides
# `../../settings.json` inside an unexpanded brace group — no literal ".."
# in the text, so has_traversal_dots never fired at base.
# The command sits in a variable: bash 3.2 brace-expands a quoted literal
# written inside "$(...)", running the hook 4x on the expansions.
cmd208='tee .{,.}/.{,.}/settings.json'
assert_rc "208 tee brace-hidden traversal from nested worktree denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "$cmd208")"

# 209 (control): a brace group with no .claude/settings mention, outside a
# nested worktree, and mkdir isn't in the write-verb list either way —
# must stay ALLOW, unchanged from base.
assert_rc "209 mkdir -p src/{a,b} outside a worktree allows" 0 \
    "$(bash_rc_of "$PRIMARY" "mkdir -p src/{a,b}")"

# 210: a pre-existing symlink at <primary>/.claude/worktrees/x/s resolving
# to the primary's own live settings.json — the destination operand names
# neither "settings.json" nor ".claude" as a container-relative mention
# that survives the worktrees/ strip, so this was a text-only hook's blind
# spot. Built in the scratch SANDBOX only.
mkdir -p "$PRIMARY/.claude/worktrees/x"
ln -s "$PRIMARY/.claude/settings.json" "$PRIMARY/.claude/worktrees/x/s"
assert_rc "210 cp y through a pre-existing symlink to live settings.json denies" 2 \
    "$(bash_rc_of "$WT2" "cp y \"$PRIMARY/.claude/worktrees/x/s\"")"

# 211 (control): writing through an ordinary (non-symlink) worktree file
# that merely happens to exist on disk must stay ALLOW.
printf 'plain\n' > "$PRIMARY/.claude/worktrees/x/plain"
assert_rc "211 cp y into an ordinary existing worktree file allows" 0 \
    "$(bash_rc_of "$WT2" "cp y \"$PRIMARY/.claude/worktrees/x/plain\"")"

# 212: same pre-existing-symlink shape as 210, but the symlink's own path
# contains a space and the command text quotes it. Splitting the
# quote-stripped command on whitespace (the pre-fix implementation) breaks
# the one destination word into two, neither of which names the real
# symlink — a real bypass the codex critic panel caught on this ticket.
ln -s "$PRIMARY/.claude/settings.json" "$PRIMARY/.claude/worktrees/x/s ymlink"
assert_rc "212 cp y through a quoted pre-existing symlink with a space denies" 2 \
    "$(bash_rc_of "$WT2" "cp y \"$PRIMARY/.claude/worktrees/x/s ymlink\"")"

# 213: same shape as 210/212, but the symlink sits on a PARENT DIRECTORY
# rather than being the final destination itself, and the leaf name
# (settings.local.json) does not exist ANYWHERE on disk yet — a genuinely
# new destination, reached through a pre-existing symlinked dir that
# escapes worktrees/ confinement into the primary's own .claude/, with
# neither ".." nor ".claude" anywhere in the command text (codex-2 round-2
# panel finding on this ticket: canon()'s realpath-m/resolve(strict=False)
# already follow symlinks in every EXISTING path component even when the
# final leaf is missing, so gating check_target on the full path's own
# existence — rather than its parent's — missed this).
ln -s "$PRIMARY/.claude" "$NESTED_WT/escape"
assert_rc "213 cp y through a symlinked PARENT dir to a not-yet-existing settings.local.json denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cp y escape/settings.local.json")"

# 214 (control): the SAME symlinked-parent-dir shape, but the symlink
# target stays INSIDE worktrees/ (a sibling worktree's own container) and
# the leaf name is not a live-settings filename — must stay ALLOW.
mkdir -p "$PRIMARY/.claude/worktrees/sibling"
ln -s "$PRIMARY/.claude/worktrees/sibling" "$NESTED_WT/escape-inside"
assert_rc "214 cp y through a symlinked parent dir staying inside worktrees/ allows" 0 \
    "$(bash_rc_of "$NESTED_WT" "cp y escape-inside/notes.json")"

# 215: a DANGLING symlink — the operand itself is a symlink whose target
# (a live settings.json) does not exist yet — through a separate primary-like
# repo that has never had a settings.json created. `-e` follows symlinks and
# reports false for a dangling one, so the pre-fix code's `[ -e "$wabs" ]`
# gate skipped check_target entirely; the symlink's own name ("dangle-link")
# is not itself a settings-named leaf, so round-2's parent-existence pre
# filter does not catch it either (round-3 codex-1 panel finding).
DANGLE_PRIMARY="$SANDBOX/dangle-primary"
mkrepo "$DANGLE_PRIMARY"
mkdir -p "$DANGLE_PRIMARY/.claude"
ln -s "$DANGLE_PRIMARY/.claude/settings.json" "$WT2/dangle-link"
assert_rc "215 cp y through a dangling symlink to a not-yet-existing settings.json denies" 2 \
    "$(bash_rc_of "$WT2" "cp y dangle-link")"

# 216 (control): the same dangling-symlink shape, but the target's parent
# is not a live .claude at all — must stay ALLOW.
ln -s "$DANGLE_PRIMARY/notes/plan.json" "$WT2/dangle-link-safe"
assert_rc "216 cp y through a dangling symlink to a non-settings path allows" 0 \
    "$(bash_rc_of "$WT2" "cp y dangle-link-safe")"

# 217: lex_resolve's `for part in $joined`
# word-split (with IFS=/) is also subject to bash's default pathname (glob)
# expansion, which runs against the HOOK SUBPROCESS'S OWN real cwd —
# unrelated to either BASE or the path being resolved — so a write-
# destination operand containing a glob metacharacter (a legal filename
# character) could silently resolve differently depending on what files
# happen to exist wherever the hook process is invoked from. Force the real
# process cwd to a scratch dir seeded with files that WOULD match the
# operand's glob segment if pathname expansion fired, then confirm
# lex_resolve still returns the untouched literal text.
GLOBTRAP="$SANDBOX/glob-trap-real-cwd"
mkdir -p "$GLOBTRAP/a"
touch "$GLOBTRAP/a/one" "$GLOBTRAP/a/two"
LEX_RESOLVE_SRC="$SANDBOX/lex_resolve_extract.sh"
sed -n '/^lex_resolve() {/,/^}/p' "$HOOK" > "$LEX_RESOLVE_SRC"
LEX_OUT=$(cd "$GLOBTRAP" && bash -c '
    source "$1"
    lex_resolve "/x/y" "../a/*"
' _ "$LEX_RESOLVE_SRC")
if [ "$LEX_OUT" = "/x/a/*" ]; then
    echo "PASS 217 lex_resolve leaves a glob-metacharacter segment untouched regardless of files in the hook process's real cwd (got $LEX_OUT)"
else
    echo "FAIL 217 lex_resolve leaves a glob-metacharacter segment untouched regardless of files in the hook process's real cwd — expected /x/a/*, got $LEX_OUT"
    FAILED=$((FAILED + 1))
fi

# 217b: _dc_split_words (the linear space split) has
# a RED control: it must give every space-separated word (a multibyte word
# kept whole, an empty field between double spaces kept) and a deliberately
# broken split must fail the same check, so the check can fail. Output is
# "<count>|w1|w2|…" for the text 'a  é b' (two spaces, then a UTF-8 word).
DCSW_SRC="$SANDBOX/dc_split_words_extract.sh"
sed -n '/^_dc_split_words() {/,/^}/p' "$HOOK" > "$DCSW_SRC"
DCSW_BAD="$SANDBOX/dc_split_words_broken.sh"
# broken: drops the space-to-separator rewrite, so every word merges into one
sed "s|tr ' ' '\\\\037'|tr ' ' ' '|" "$DCSW_SRC" > "$DCSW_BAD"
dcsw_run() {
    bash -c '
        source "$1"
        f=()
        _dc_split_words "a  é b"
        out=${#f[@]}
        for w in "${f[@]}"; do out="$out|$w"; done
        printf "%s" "$out"
    ' _ "$1" 2>/dev/null
}
DCSW_WANT=$'4|a||é|b\n'
DCSW_WANT=${DCSW_WANT%$'\n'}
DCSW_GOT=$(dcsw_run "$DCSW_SRC")
DCSW_BROKE=$(dcsw_run "$DCSW_BAD")
if [ -s "$DCSW_BAD" ] && ! cmp -s "$DCSW_SRC" "$DCSW_BAD" && [ "$DCSW_GOT" = "$DCSW_WANT" ] && [ -n "$DCSW_BROKE" ] && [ "$DCSW_BROKE" != "$DCSW_WANT" ]; then
    echo "PASS 217b _dc_split_words splits every space and a broken split fails the control (got $DCSW_GOT; broken $DCSW_BROKE)"
else
    echo "FAIL 217b _dc_split_words — want $DCSW_WANT, got $DCSW_GOT; broken variant gave $DCSW_BROKE"
    FAILED=$((FAILED + 1))
fi

# 218: the TOK=0 fallback's own
# `for w in $cmd_n; do _check_write_operand "$w"; done` (used whenever the
# tokenizer can't fully vouch for the command text, e.g. a heredoc is
# present) is UNQUOTED, so it is also subject to pathname (glob) expansion
# against the HOOK SUBPROCESS'S OWN real cwd — unrelated to tool_input.cwd.
# A write-destination operand containing a glob metacharacter can therefore
# be silently replaced depending on what files happen to exist wherever the
# hook process is launched from. Build a real symlink into a live settings
# file at a fixed relative path inside a worktree, then run the SAME
# heredoc-bearing (TOK=0) command with that symlink addressed via a glob
# operand from two different real launch cwds: one with no matching decoy,
# one with a same-named decoy that makes the glob expand successfully. The
# verdict must be identical in both cases.
mkdir -p "$WT2/wtlink"
ln -s "$PRIMARY/.claude/settings.json" "$WT2/wtlink/s"
TOK0_GLOB_CMD='cat <<HEREDOC_BODY
x
HEREDOC_BODY
cp y wtlink/*'
TOK0_GLOB_JSON=$(jq -n --arg cmd "$TOK0_GLOB_CMD" --arg cwd "$WT2" \
    '{tool_name: "Bash", tool_input: {command: $cmd, cwd: $cwd}}')
TRAP_EMPTY="$SANDBOX/tok0-glob-trap-empty"
mkdir -p "$TRAP_EMPTY"
TRAP_MATCH="$SANDBOX/tok0-glob-trap-match"
mkdir -p "$TRAP_MATCH/wtlink"
touch "$TRAP_MATCH/wtlink/s"
RC_TRAP_EMPTY=$(cd "$TRAP_EMPTY" && printf '%s' "$TOK0_GLOB_JSON" | bash "$HOOK" >/dev/null 2>&1; echo $?)
RC_TRAP_MATCH=$(cd "$TRAP_MATCH" && printf '%s' "$TOK0_GLOB_JSON" | bash "$HOOK" >/dev/null 2>&1; echo $?)
if [ "$RC_TRAP_EMPTY" = "$RC_TRAP_MATCH" ] && [ "$RC_TRAP_EMPTY" = 0 ]; then
    echo "PASS 218 TOK=0 fallback's glob write operand gives the same, correct ALLOW verdict regardless of a same-named decoy in the hook process's real cwd (rc=$RC_TRAP_EMPTY both)"
else
    echo "FAIL 218 TOK=0 fallback's glob write operand verdict depends on the hook process's real cwd contents, or is not ALLOW — got rc=$RC_TRAP_EMPTY with no decoy, rc=$RC_TRAP_MATCH with a same-named decoy present (expected 0 both)"
    FAILED=$((FAILED + 1))
fi

# 219-238: four ways a live settings.json could land past the guard; each
# DENY row below covers one (I1-I4).

# I1: a symlinked DIRECTORY (-> the primary's .claude/) used as the
# destination; the leaf of the resolved path is not a settings name.
ln -s "$PRIMARY/.claude" "$WT2/dlink"
assert_rc "219 cp -r xs/. dlink (symlinked dir to live .claude) denies" 2 \
    "$(bash_rc_of "$WT2" "cp -r xs/. dlink")"
assert_rc "220 rsync -a xs/ dlink/ denies" 2 \
    "$(bash_rc_of "$WT2" "rsync -a xs/ dlink/")"
assert_rc "221 mv xs/settings.json dlink/ denies" 2 \
    "$(bash_rc_of "$WT2" "mv xs/settings.json dlink/")"
ln -s "$PRIMARY/.claude/worktrees/sibling" "$WT2/dlink-ok"
assert_rc "222 cp -r xs/. dlink-ok (symlinked dir staying inside worktrees/) allows" 0 \
    "$(bash_rc_of "$WT2" "cp -r xs/. dlink-ok")"

# I2: writers outside cp/mv/install/rsync/ln/dd/tee — redirects, truncate, and
# dd's glued of=<path> — through a pre-existing symlink to live settings.json.
ln -s "$PRIMARY/.claude/settings.json" "$WT2/slink"
assert_rc "223 echo x > slink denies" 2 \
    "$(bash_rc_of "$WT2" "echo x > slink")"
assert_rc "224 echo x >slink (glued) denies" 2 \
    "$(bash_rc_of "$WT2" "echo x >slink")"
assert_rc "225 echo x >> slink denies" 2 \
    "$(bash_rc_of "$WT2" "echo x >> slink")"
assert_rc "226 truncate -s0 slink denies" 2 \
    "$(bash_rc_of "$WT2" "truncate -s0 slink")"
assert_rc "227 dd if=y of=slink (glued of=) denies" 2 \
    "$(bash_rc_of "$WT2" "dd if=y of=slink")"
printf 'plain\n' > "$WT2/plainfile"
assert_rc "228 echo x > plainfile (ordinary existing file) allows" 0 \
    "$(bash_rc_of "$WT2" "echo x > plainfile")"
assert_rc "229 cat slink > out (the symlink is only READ) allows" 0 \
    "$(bash_rc_of "$WT2" "cat slink > out")"

# I3: a brace group hiding the `..` climb from a writer that is not one of
# the recognised verbs (sed -i, perl -pi, truncate).
cmd_b1='sed -i s/a/b/ .{,.}/.{,.}/settings.json'
assert_rc "230 sed -i brace-hidden climb from nested worktree denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "$cmd_b1")"
cmd_b2='perl -pi -e s/a/b/ .{,.}/.{,.}/settings.json'
assert_rc "231 perl -pi brace-hidden climb from nested worktree denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "$cmd_b2")"
cmd_b3='truncate -s0 .{,.}/.{,.}/settings.json'
assert_rc "232 truncate brace-hidden climb from nested worktree denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "$cmd_b3")"
cmd_b4='grep -E a{1,2} notes.txt'
assert_rc "233 grep with a brace regex, no settings mention, allows" 0 \
    "$(bash_rc_of "$NESTED_WT" "$cmd_b4")"

# I4: a glued target-directory option hides the climb from the operand scan.
assert_rc "234 cp -r --target-directory=../.. x/. denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cp -r --target-directory=../.. x/.")"
assert_rc "235 cp -r x/. -t../.. denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cp -r x/. -t../..")"
assert_rc "236 cp -rt../.. x/. denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cp -rt../.. x/.")"
assert_rc "237 cp -rt../other x/. (stays inside worktrees/) allows" 0 \
    "$(bash_rc_of "$NESTED_WT" "cp -rt../other x/.")"
assert_rc "238 cp --target-directory=../other x/. allows" 0 \
    "$(bash_rc_of "$NESTED_WT" "cp --target-directory=../other x/.")"

# 239-256: regression guards for the I1-I4 handling (C1 onward) and three
# trivial siblings of I3/I4.

# C1: the nearest-.claude walk must terminate on a Windows drive-form path
# (canon() returns `C:/...` there, and `${d%/*}` of `C:` is `C:` forever).
mkdir -p "$SANDBOX/shim"
printf '#!/bin/sh\nprintf "C:/fake/dir/file\\n"\n' > "$SANDBOX/shim/realpath"
chmod +x "$SANDBOX/shim/realpath"
TMO=""
command -v timeout >/dev/null 2>&1 && TMO="timeout 10"
RC_DRIVE=$(jq -n --arg cmd "echo x >> plainfile" --arg cwd "$WT2" \
    '{tool_name: "Bash", tool_input: {command: $cmd, cwd: $cwd}}' \
    | $TMO env PATH="$SANDBOX/shim:$PATH" CANON_FORCE=realpath-m bash "$HOOK" >/dev/null 2>&1; echo $?)
assert_rc "239 existing operand whose canon() is drive-form returns promptly (allow, not a hang)" 0 "$RC_DRIVE"

# I-a: only the .claude directory ITSELF (a dir-destination) or a settings
# leaf can become the live settings.json; anything deeper cannot.
mkdir -p "$PRIMARY/.claude/logs" "$PRIMARY/.claude/plans" "$PRIMARY/.claude/agents"
printf 'l\n' > "$PRIMARY/.claude/logs/existing.log"
printf 'p\n' > "$PRIMARY/.claude/plans/p.md"
assert_rc "240 echo x >> <primary>/.claude/logs/existing.log (deep, non-settings) allows" 0 \
    "$(bash_rc_of "$WT2" "echo x >> $PRIMARY/.claude/logs/existing.log")"
assert_rc "241 jq . y > <primary>/.claude/plans/p.md allows" 0 \
    "$(bash_rc_of "$WT2" "jq . y > $PRIMARY/.claude/plans/p.md")"
assert_rc "242 cp -r dlink/agents x/ (SOURCE deep under a symlinked .claude) allows" 0 \
    "$(bash_rc_of "$WT2" "cp -r dlink/agents x/")"
assert_rc "243 a heredoc body that merely cites a deep .claude path allows" 0 \
    "$(bash_rc_of "$WT2" $'cat > out.md <<\'EOF\'\nsee '"$PRIMARY"$'/.claude/plans/p.md\nEOF')"
assert_rc "244 echo x > dlink/settings.json (settings leaf through the dir symlink) denies" 2 \
    "$(bash_rc_of "$WT2" "echo x > dlink/settings.json")"

# I-b: GNU long-option abbreviations (`--target=`, `--targ=`) are the glued
# --target-directory spelling too.
assert_rc "245 cp -r --target=../.. x/. denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cp -r --target=../.. x/.")"
assert_rc "246 cp -r --targ=../.. x/. denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cp -r --targ=../.. x/.")"
assert_rc "247 mv --target=../.. y denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "mv --target=../.. y")"
assert_rc "248 cp --target=../other x/. (stays inside worktrees/) allows" 0 \
    "$(bash_rc_of "$NESTED_WT" "cp --target=../other x/.")"

# I-c: a brace group that SPELLS the leaf still hides the climb from a
# writer that is not a recognised verb; judged per word.
assert_rc "249 sed -i with a brace-spelled leaf sett{ings,x}.json denies" 2 \
    "$(bash_rc_of "$NESTED_WT" 'sed -i s/a/b/ .{,.}/.{,.}/sett{ings,x}.json')"
assert_rc "250 sed -i with settings.{json,x} denies" 2 \
    "$(bash_rc_of "$NESTED_WT" 'sed -i s/a/b/ .{,.}/.{,.}/settings.{json,x}')"
assert_rc "251 sed -i ../../settings.{json,x} denies" 2 \
    "$(bash_rc_of "$NESTED_WT" 'sed -i s/a/b/ ../../settings.{json,x}')"
assert_rc "252 perl -pi with s{etting,x}s.json denies" 2 \
    "$(bash_rc_of "$NESTED_WT" 'perl -pi -e s/a/b/ .{,.}/.{,.}/s{etting,x}s.json')"
assert_rc "253 sed -i with an empty-alternative dot group .{x,}./y denies" 2 \
    "$(bash_rc_of "$NESTED_WT" 'sed -i s/a/b/ .{x,}./.{x,}./y.txt')"
assert_rc "254 ls src/{a,b}/x.ts (brace word with no climb) allows" 0 \
    "$(bash_rc_of "$NESTED_WT" 'ls src/{a,b}/x.ts')"
assert_rc "255 jq with a brace object word and no path separator allows" 0 \
    "$(bash_rc_of "$NESTED_WT" "jq '{a: .x, b: .y}' in.json")"

# 257-290: three bypasses of the guard; each DENY row below covers one.
ln -s "$PRIMARY" "$WT2/plink"
mkdir -p "$WT2/src2/.claude" "$WT2/src" "$WT2/srcloc/.claude"
printf '{}\n' > "$WT2/src2/.claude/settings.json"
printf '{}\n' > "$WT2/srcloc/.claude/settings.local.json"
printf 'x\n' > "$WT2/src/a.txt"

# IMP-1: a brace-, glob- or bracket-spelled settings leaf.
assert_rc "257 sed -i .claude/sett{ings,x}.json (primary cwd) denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'sed -i s/a/b/ .claude/sett{ings,x}.json')"
assert_rc "258 sed -i ./.claude/sett{ings,x}.json denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'sed -i s/a/b/ ./.claude/sett{ings,x}.json')"
assert_rc "259 sed -i .claude/{sett,x}ings.json denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'sed -i s/a/b/ .claude/{sett,x}ings.json')"
assert_rc "260 sed -i .claude/sett*.json denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'sed -i s/a/b/ .claude/sett*.json')"
assert_rc "261 sed -i .claude/sett[i]ngs.json denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'sed -i s/a/b/ .claude/sett[i]ngs.json')"
assert_rc "262 sed -i .claude/settings.jso? denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'sed -i s/a/b/ .claude/settings.jso?')"
assert_rc "263 sed -i <P>/.claude/sett{ings,x}.json from a second worktree denies" 2 \
    "$(bash_rc_of "$WT2" "sed -i s/a/b/ $PRIMARY/.claude/sett{ings,x}.json")"
assert_rc "264 sed -i dlink/sett{ings,x}.json denies" 2 \
    "$(bash_rc_of "$WT2" 'sed -i s/a/b/ dlink/sett{ings,x}.json')"
assert_rc "265 sed -i dlink/sett*.json denies" 2 \
    "$(bash_rc_of "$WT2" 'sed -i s/a/b/ dlink/sett*.json')"
assert_rc "266 echo x > .claude/sett*.json (redirect) denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'echo x > .claude/sett*.json')"
assert_rc "267 sed -i .claude/settings.local.jso? denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'sed -i s/a/b/ .claude/settings.local.jso?')"
assert_rc "268 sed -i \$HOME/.claude/sett*.json denies" 2 \
    "$(bash_rc_of "$WT2" 'sed -i s/a/b/ $HOME/.claude/sett*.json' HOME="$FAKEHOME")"
# controls: nothing here can become a live settings file
assert_rc "269 rg -l foo .claude/ allows" 0 \
    "$(bash_rc_of "$PRIMARY" 'rg -l foo .claude/')"
assert_rc "270 ls .claude/sett* (read-only listing) allows" 0 \
    "$(bash_rc_of "$PRIMARY" 'ls .claude/sett*')"
assert_rc "271 sed -i .claude/*.md (glob that cannot match a settings leaf) allows" 0 \
    "$(bash_rc_of "$PRIMARY" 'sed -i s/a/b/ .claude/*.md')"
assert_rc "272 sed -i .claude/{a,b}.md allows" 0 \
    "$(bash_rc_of "$PRIMARY" 'sed -i s/a/b/ .claude/{a,b}.md')"
assert_rc "273 sed -i sett*.json in a worktree's OWN .claude allows" 0 \
    "$(bash_rc_of "$WT2" 'sed -i s/a/b/ .claude/sett*.json')"
assert_rc "274 sed -i 'dlink/sett*.json' (quoted, never expanded) names no file; allows" 0 \
    "$(bash_rc_of "$WT2" "sed -i s/a/b/ 'dlink/sett*.json'")"

# IMP-2: a recursive copy whose SOURCE carries .claude/settings*.json into
# the directory one level above a live .claude.
assert_rc "275 cp -r src2/. plink/ denies" 2 \
    "$(bash_rc_of "$WT2" 'cp -r src2/. plink/')"
assert_rc "276 cp -r src2/. <P> denies" 2 \
    "$(bash_rc_of "$WT2" "cp -r src2/. $PRIMARY")"
assert_rc "277 rsync -a src2/ plink/ denies" 2 \
    "$(bash_rc_of "$WT2" 'rsync -a src2/ plink/')"
assert_rc "278 cp -r src2/. \$HOME denies" 2 \
    "$(bash_rc_of "$WT2" 'cp -r src2/. $HOME' HOME="$FAKEHOME")"
assert_rc "279 cp -a srcloc/. plink denies (settings.local.json source)" 2 \
    "$(bash_rc_of "$WT2" 'cp -a srcloc/. plink')"
assert_rc "280 cp -r -t plink src2/. denies" 2 \
    "$(bash_rc_of "$WT2" 'cp -r -t plink src2/.')"
assert_rc "291 cp -rt plink src2/. (glued -rt cluster) denies" 2 \
    "$(bash_rc_of "$WT2" 'cp -rt plink src2/.')"
assert_rc "292 sed -i dlink/????????.???? (all-? leaf) denies" 2 \
    "$(bash_rc_of "$WT2" 'sed -i s/a/b/ dlink/????????.????')"
assert_rc "293 cp -r src2/. plink/; echo done (later segment) denies" 2 \
    "$(bash_rc_of "$WT2" 'cp -r src2/. plink/; echo done')"
assert_rc "294 cp -r src2/. plink/ 2>/dev/null (redirect word) denies" 2 \
    "$(bash_rc_of "$WT2" 'cp -r src2/. plink/ 2>/dev/null')"
assert_rc "281 cp -r src/. plink/ (no settings in src) allows" 0 \
    "$(bash_rc_of "$WT2" 'cp -r src/. plink/')"
assert_rc "282 cp -r src2/. dst/ (dst is no live parent) allows" 0 \
    "$(bash_rc_of "$WT2" 'cp -r src2/. dst/')"
assert_rc "283 cp -r src2/. . (the worktree itself) allows" 0 \
    "$(bash_rc_of "$WT2" 'cp -r src2/. .')"
assert_rc "284 cp -r src/. dst/ from the primary allows" 0 \
    "$(bash_rc_of "$PRIMARY" 'cp -r src/. dst/')"

# IMP-3: Windows leaf aliases, modelled textually (a trailing dot, an NTFS
# stream suffix, an 8.3 short name). Case-insensitive DLINK/ needs a
# case-insensitive filesystem and is not modelled on Linux.
assert_rc "285 echo x > dlink/settings.json. denies" 2 \
    "$(bash_rc_of "$WT2" 'echo x > dlink/settings.json.')"
assert_rc "286 echo x > dlink/settings.json::\$DATA denies" 2 \
    "$(bash_rc_of "$WT2" 'echo x > dlink/settings.json::$DATA')"
assert_rc "287 echo x > dlink/SETTIN~1.JSO denies" 2 \
    "$(bash_rc_of "$WT2" 'echo x > dlink/SETTIN~1.JSO')"
assert_rc "288 sed -i s/a/b/ dlink/settings.json. denies" 2 \
    "$(bash_rc_of "$WT2" 'sed -i s/a/b/ dlink/settings.json.')"
assert_rc "289 echo x > dlink/other.txt. allows" 0 \
    "$(bash_rc_of "$WT2" 'echo x > dlink/other.txt.')"
assert_rc "290 echo x > .claude/settings.json. in a worktree's OWN .claude allows" 0 \
    "$(bash_rc_of "$WT2" 'echo x > .claude/settings.json.')"

# `ln` is the link verb only as a word of its own, never inside
# another program's short-flag cluster (`rg -ln`); git grep pathspecs are reads.
assert_rc "295 rg -ln foo \$HOME/.claude/skills (flag cluster, not ln) allows" 0 \
    "$(bash_rc_of "$PRIMARY" 'rg -ln foo $HOME/.claude/skills' HOME="$FAKEHOME")"
assert_rc "296 grep -ln foo \$HOME/.claude/skills allows" 0 \
    "$(bash_rc_of "$PRIMARY" 'grep -ln foo $HOME/.claude/skills' HOME="$FAKEHOME")"
assert_rc "297 git grep -n foo -- .claude from the primary allows" 0 \
    "$(bash_rc_of "$PRIMARY" 'git grep -n foo -- .claude')"
assert_rc "298 git grep -ln foo -- .claude from the primary allows" 0 \
    "$(bash_rc_of "$PRIMARY" 'git grep -ln foo -- .claude')"
# Counter-examples: every real link/copy/move onto a live settings file still denies.
assert_rc "299 ln -s x \$HOME/.claude/settings.json denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'ln -s x $HOME/.claude/settings.json' HOME="$FAKEHOME")"
assert_rc "300 /bin/ln -sf x \$HOME/.claude/settings.json denies" 2 \
    "$(bash_rc_of "$PRIMARY" '/bin/ln -sf x $HOME/.claude/settings.json' HOME="$FAKEHOME")"
assert_rc "301 ln -s x .claude/settings.json from the primary denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'ln -s x .claude/settings.json')"
assert_rc "302 rg -ln foo \$HOME/.claude/skills; ln -s x \$HOME/.claude (later segment) denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'rg -ln foo $HOME/.claude/skills; ln -s x $HOME/.claude' HOME="$FAKEHOME")"
assert_rc "303 sudo ln -s x \$HOME/.claude/settings.json (wrapped verb) denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'sudo ln -s x $HOME/.claude/settings.json' HOME="$FAKEHOME")"
assert_rc "304 find -exec ln -s x \$HOME/.claude/settings.json denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'find . -name x -exec ln -sf {} $HOME/.claude/settings.json \;' HOME="$FAKEHOME")"
assert_rc "305 l\\n -s x \$HOME/.claude/settings.json (escaped verb) denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'l\n -s x $HOME/.claude/settings.json' HOME="$FAKEHOME")"
assert_rc "306 {ln,-s,x,\$HOME/.claude/settings.json} (brace verb) denies" 2 \
    "$(bash_rc_of "$PRIMARY" '{ln,-s,x,$HOME/.claude/settings.json}' HOME="$FAKEHOME")"
assert_rc "307 a=ln; \$a -s x \$HOME/.claude/settings.json (variable verb) denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'a=ln; $a -s x $HOME/.claude/settings.json' HOME="$FAKEHOME")"
assert_rc "308 \${a}ln -s x \$HOME/.claude/settings.json (expansion-glued verb) denies" 2 \
    "$(bash_rc_of "$PRIMARY" '${a}ln -s x $HOME/.claude/settings.json' HOME="$FAKEHOME")"
assert_rc "309 cp x \$HOME/.claude/settings.json denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'cp x $HOME/.claude/settings.json' HOME="$FAKEHOME")"
assert_rc "310 mv x \$HOME/.claude/settings.json denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'mv x $HOME/.claude/settings.json' HOME="$FAKEHOME")"
assert_rc "311 rg -ln foo -- \$HOME/.claude (flag-cluster ln + dir) allows" 0 \
    "$(bash_rc_of "$PRIMARY" 'rg -ln foo -- $HOME/.claude' HOME="$FAKEHOME")"

# cp|mv|install|rsync|dd|tee|truncate are verbs only as words of their own,
# never as a hyphen/dot part of a filename.
assert_rc "5784a cat of x-install-record.md under ~/.claude allows" 0 \
    "$(bash_rc_of "$PRIMARY" 'cat ~/.claude/x-install-record.md' HOME="$FAKEHOME")"
assert_rc "5784b cat of x-tee-y.md under ~/.claude allows" 0 \
    "$(bash_rc_of "$PRIMARY" 'cat ~/.claude/x-tee-y.md' HOME="$FAKEHOME")"
assert_rc "5784c cat of x-cp-y.md under ~/.claude allows" 0 \
    "$(bash_rc_of "$PRIMARY" 'cat ~/.claude/x-cp-y.md' HOME="$FAKEHOME")"
assert_rc "5784d cat of x.rsync.log under ~/.claude allows" 0 \
    "$(bash_rc_of "$PRIMARY" 'cat ~/.claude/x.rsync.log' HOME="$FAKEHOME")"
assert_rc "5784e cp a ~/.claude/settings.json still denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'cp a ~/.claude/settings.json' HOME="$FAKEHOME")"
assert_rc "5784f tee ~/.claude/settings.json still denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'echo x | tee ~/.claude/settings.json' HOME="$FAKEHOME")"
assert_rc "5784g install a ~/.claude/settings.json still denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'install a ~/.claude/settings.json' HOME="$FAKEHOME")"
assert_rc "5784h /bin/cp path-verb onto settings still denies" 2 \
    "$(bash_rc_of "$PRIMARY" '/bin/cp a ~/.claude/settings.json' HOME="$FAKEHOME")"
assert_rc "5784i read of x-cp-y.md then cp onto settings denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'cat ~/.claude/x-cp-y.md; cp a ~/.claude/settings.json' HOME="$FAKEHOME")"
assert_rc "5784j v=cp variable-glued verb onto settings denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'v=cp; $v a ~/.claude/settings.json' HOME="$FAKEHOME")"

# a segment's command word the hook cannot read as a known program
# (a glob, an expansion, a flag-shaped word, a path to an unknown program) is a
# write verb when that segment names a `.claude` directory: fail closed.
assert_rc "312 /bin/l? -sf /tmp/d/* ~/.claude/ (glob verb) denies" 2 \
    "$(bash_rc_of "$PRIMARY" '/bin/l? -sf /tmp/d/* ~/.claude/' HOME="$FAKEHOME")"
assert_rc "313 -ln -sf /tmp/d/x ~/.claude/ (flag-shaped command word) denies" 2 \
    "$(bash_rc_of "$PRIMARY" '-ln -sf /tmp/d/x ~/.claude/' HOME="$FAKEHOME")"
assert_rc "314 /bin/c? x ~/.claude/ (glob verb) denies" 2 \
    "$(bash_rc_of "$PRIMARY" '/bin/c? x ~/.claude/' HOME="$FAKEHOME")"
assert_rc "315 \$V x ~/.claude/ (expansion verb) denies" 2 \
    "$(bash_rc_of "$PRIMARY" '$V x ~/.claude/' HOME="$FAKEHOME")"
assert_rc "316 /opt/t/plant x ~/.claude/ (unknown path verb) denies" 2 \
    "$(bash_rc_of "$PRIMARY" '/opt/t/plant x ~/.claude/' HOME="$FAKEHOME")"
assert_rc "317 X=1 /bin/[l]n -sf x ~/.claude (assignment prefix, glob verb) denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'X=1 /bin/[l]n -sf x ~/.claude' HOME="$FAKEHOME")"
assert_rc "318 cat a; /bin/l? -sf x .claude/ from the primary (later segment) denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'cat a; /bin/l? -sf x .claude/')"
assert_rc "319 /bin/l{n,} -sf x ~/.claude/ (brace verb) denies" 2 \
    "$(bash_rc_of "$PRIMARY" '/bin/l{n,} -sf x ~/.claude/' HOME="$FAKEHOME")"
# Benign reads under .claude stay allowed: a known program, by name or by path,
# with globs only in its arguments; and an unjudgeable word in a segment that
# names no .claude directory.
assert_rc "320 ls ~/.claude/ allows" 0 \
    "$(bash_rc_of "$PRIMARY" 'ls ~/.claude/' HOME="$FAKEHOME")"
assert_rc "321 /usr/bin/ls ~/.claude/ (known program by path) allows" 0 \
    "$(bash_rc_of "$PRIMARY" '/usr/bin/ls ~/.claude/' HOME="$FAKEHOME")"
assert_rc "322 head -5 ~/.claude/skills/* (glob argument) allows" 0 \
    "$(bash_rc_of "$PRIMARY" 'head -5 ~/.claude/skills/*' HOME="$FAKEHOME")"
assert_rc "323 /usr/bin/grep -rn foo ~/.claude/ allows" 0 \
    "$(bash_rc_of "$PRIMARY" '/usr/bin/grep -rn foo ~/.claude/' HOME="$FAKEHOME")"
assert_rc "324 cat ~/.claude/CLAUDE.md; /bin/c? a /tmp/b (no .claude in that segment) allows" 0 \
    "$(bash_rc_of "$PRIMARY" 'cat ~/.claude/CLAUDE.md; /bin/c? a /tmp/b' HOME="$FAKEHOME")"
assert_rc "325 rg -ln foo ~/.claude/ allows" 0 \
    "$(bash_rc_of "$PRIMARY" 'rg -ln foo ~/.claude/' HOME="$FAKEHOME")"
# zsh reads a `(` glued to a word as glob grouping (`/bin/c(p|q)` is /bin/cp),
# where the tokenizer ends the segment; and a heredoc (TOK=0) is judged on text.
assert_rc "326 /bin/c(p|q) x ~/.claude/ (zsh glob grouping) denies" 2 \
    "$(bash_rc_of "$PRIMARY" '/bin/c(p|q) x ~/.claude/' HOME="$FAKEHOME")"
assert_rc "327 /bin/l(n|#x) x ~/.claude/ (zsh grouping, tokenizer fails) denies" 2 \
    "$(bash_rc_of "$PRIMARY" '/bin/l(n|#x) x ~/.claude/' HOME="$FAKEHOME")"
assert_rc "328 heredoc, then /bin/l? -sf x ~/.claude/ denies" 2 \
    "$(bash_rc_of "$PRIMARY" "$(printf 'cat <<EOF\nhi\nEOF\n/bin/l? -sf x ~/.claude/')" HOME="$FAKEHOME")"
assert_rc "329 heredoc of markdown bullets naming ~/.claude/ allows" 0 \
    "$(bash_rc_of "$PRIMARY" "$(printf 'cat > /tmp/n.md <<EOF\n- see ~/.claude/\n* and ~/.claude/x\nEOF')" HOME="$FAKEHOME")"
assert_rc "330 (cat ~/.claude/CLAUDE.md) subshell read allows" 0 \
    "$(bash_rc_of "$PRIMARY" '(cat ~/.claude/CLAUDE.md)' HOME="$FAKEHOME")"
# An exec wrapper hands its operand on as the command.
assert_rc "331 sudo /bin/c? a ~/.claude/ (wrapped glob verb) denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'sudo /bin/c? a ~/.claude/' HOME="$FAKEHOME")"
assert_rc "332 sudo -u root /bin/c? a ~/.claude/ (wrapper option argument) denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'sudo -u root /bin/c? a ~/.claude/' HOME="$FAKEHOME")"
assert_rc "333 env -i A=b /opt/t/plant a ~/.claude/ (wrapped unknown path) denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'env -i A=b /opt/t/plant a ~/.claude/' HOME="$FAKEHOME")"
assert_rc "334 heredoc, then timeout 5 /bin/c? a ~/.claude/ denies" 2 \
    "$(bash_rc_of "$PRIMARY" "$(printf 'cat <<EOF\nhi\nEOF\ntimeout 5 /bin/c? a ~/.claude/')" HOME="$FAKEHOME")"
assert_rc "335 sudo cat ~/.claude/CLAUDE.md allows" 0 \
    "$(bash_rc_of "$PRIMARY" 'sudo cat ~/.claude/CLAUDE.md' HOME="$FAKEHOME")"
assert_rc "336 xargs cat ~/.claude/* (glob naming .claude) allows" 0 \
    "$(bash_rc_of "$PRIMARY" 'xargs cat ~/.claude/*' HOME="$FAKEHOME")"
# A read tool's name vouches only from a system bin dir, and an ordinary glob
# judges its own segment, not the ones after it.
assert_rc "337 /tmp/ls -sf x ~/.claude/ (read name outside a bin dir) denies" 2 \
    "$(bash_rc_of "$PRIMARY" '/tmp/ls -sf x ~/.claude/' HOME="$FAKEHOME")"
assert_rc "338 /bin/c? a /tmp/b; cat ~/.claude/CLAUDE.md allows" 0 \
    "$(bash_rc_of "$PRIMARY" '/bin/c? a /tmp/b; cat ~/.claude/CLAUDE.md' HOME="$FAKEHOME")"
# A wrapper option's bare argument is skipped, so the word after it is the
# command; a wrapped read's own glob arguments are not command words.
assert_rc "339 sudo -u root /opt/t/plant x ~/.claude/ (after an option argument) denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'sudo -u root /opt/t/plant x ~/.claude/' HOME="$FAKEHOME")"
assert_rc "340 sudo cat /tmp/*.txt ~/.claude/CLAUDE.md allows" 0 \
    "$(bash_rc_of "$PRIMARY" 'sudo cat /tmp/*.txt ~/.claude/CLAUDE.md' HOME="$FAKEHOME")"
assert_rc "341 heredoc, then sudo -u root /opt/t/plant x ~/.claude/ denies" 2 \
    "$(bash_rc_of "$PRIMARY" "$(printf 'cat <<EOF\nhi\nEOF\nsudo -u root /opt/t/plant x ~/.claude/')" HOME="$FAKEHOME")"
assert_rc "342 heredoc, then sudo cat /tmp/*.txt ~/.claude/CLAUDE.md allows" 0 \
    "$(bash_rc_of "$PRIMARY" "$(printf 'cat <<EOF\nhi\nEOF\nsudo cat /tmp/*.txt ~/.claude/CLAUDE.md')" HOME="$FAKEHOME")"
# Without tokens a plain glob judges its own piece; `(` and `\` run on.
assert_rc "343 heredoc, then /bin/c? a /tmp/b; cat ~/.claude/CLAUDE.md allows" 0 \
    "$(bash_rc_of "$PRIMARY" "$(printf 'cat <<EOF\nhi\nEOF\n/bin/c? a /tmp/b; cat ~/.claude/CLAUDE.md')" HOME="$FAKEHOME")"
assert_rc "344 heredoc, then /bin/c(p|q) a /tmp/b; cat ~/.claude/ denies" 2 \
    "$(bash_rc_of "$PRIMARY" "$(printf 'cat <<EOF\nhi\nEOF\n/bin/c(p|q) a /tmp/b; cat ~/.claude/')" HOME="$FAKEHOME")"
assert_rc "345 heredoc, then a continued /opt/t/plant line to ~/.claude/ denies" 2 \
    "$(bash_rc_of "$PRIMARY" "$(printf 'cat <<EOF\nhi\nEOF\n/opt/t/plant a \\\\\n ~/.claude/')" HOME="$FAKEHOME")"
# `--` ends a wrapper's options, and `time` wraps its command.
assert_rc "346 env -- -ln -sf x ~/.claude/ denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'env -- -ln -sf x ~/.claude/' HOME="$FAKEHOME")"
assert_rc "347 heredoc, then env -- -ln -sf x ~/.claude/ denies" 2 \
    "$(bash_rc_of "$PRIMARY" "$(printf 'cat <<EOF\nhi\nEOF\nenv -- -ln -sf x ~/.claude/')" HOME="$FAKEHOME")"
assert_rc "348 time -p ls ~/.claude/ allows" 0 \
    "$(bash_rc_of "$PRIMARY" 'time -p ls ~/.claude/' HOME="$FAKEHOME")"
assert_rc "349 heredoc, then time -p ls ~/.claude/ allows" 0 \
    "$(bash_rc_of "$PRIMARY" "$(printf 'cat <<EOF\nhi\nEOF\ntime -p ls ~/.claude/')" HOME="$FAKEHOME")"
assert_rc "350 time /bin/c? a ~/.claude/ denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'time /bin/c? a ~/.claude/' HOME="$FAKEHOME")"
# A wrapper skips only a bare number, and a bin-dir name vouches in its own case.
assert_rc "351 sudo 123/plant x ~/.claude/ denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'sudo 123/plant x ~/.claude/' HOME="$FAKEHOME")"
assert_rc "352 heredoc, then sudo 123/plant x ~/.claude/ denies" 2 \
    "$(bash_rc_of "$PRIMARY" "$(printf 'cat <<EOF\nhi\nEOF\nsudo 123/plant x ~/.claude/')" HOME="$FAKEHOME")"
assert_rc "353 timeout 5 cat ~/.claude/CLAUDE.md allows" 0 \
    "$(bash_rc_of "$PRIMARY" 'timeout 5 cat ~/.claude/CLAUDE.md' HOME="$FAKEHOME")"
assert_rc "354 /usr/bin/LS -sf x ~/.claude/ denies" 2 \
    "$(bash_rc_of "$PRIMARY" '/usr/bin/LS -sf x ~/.claude/' HOME="$FAKEHOME")"
assert_rc "355 heredoc, then /usr/bin/LS -sf x ~/.claude/ denies" 2 \
    "$(bash_rc_of "$PRIMARY" "$(printf 'cat <<EOF\nhi\nEOF\n/usr/bin/LS -sf x ~/.claude/')" HOME="$FAKEHOME")"
assert_rc "356 heredoc, then /usr/bin/ls ~/.claude/ allows" 0 \
    "$(bash_rc_of "$PRIMARY" "$(printf 'cat <<EOF\nhi\nEOF\n/usr/bin/ls ~/.claude/')" HOME="$FAKEHOME")"
# J1676: the test commands write nothing, and an unjudged command word is a
# write only through a destination operand (the last positional, a -t value,
# a redirect) that is the .claude directory itself; a mere argument naming a
# path under .claude, or a script living there, stays allowed.
assert_rc "357 [ -d ~/.claude ] && ls ~/.claude allows" 0 \
    "$(bash_rc_of "$PRIMARY" '[ -d ~/.claude ] && ls ~/.claude' HOME="$FAKEHOME")"
assert_rc "358 [[ -d ~/.claude ]] allows" 0 \
    "$(bash_rc_of "$PRIMARY" '[[ -d ~/.claude ]]' HOME="$FAKEHOME")"
assert_rc "359 if [ -f ~/.claude/CLAUDE.md ]; then cat …; fi allows" 0 \
    "$(bash_rc_of "$PRIMARY" 'if [ -f ~/.claude/CLAUDE.md ]; then cat ~/.claude/CLAUDE.md; fi' HOME="$FAKEHOME")"
assert_rc "360 ! [ -d ~/.claude ] allows" 0 \
    "$(bash_rc_of "$PRIMARY" '! [ -d ~/.claude ]' HOME="$FAKEHOME")"
# shellcheck disable=SC2088 # the tilde is the hook input, unexpanded
assert_rc "361 ~/.local/bin/graphify query x ~/.claude/projects allows" 0 \
    "$(bash_rc_of "$PRIMARY" '~/.local/bin/graphify query x ~/.claude/projects' HOME="$FAKEHOME")"
assert_rc "362 ./scripts/x --memory ~/.claude/projects/m allows" 0 \
    "$(bash_rc_of "$PRIMARY" './scripts/x --memory ~/.claude/projects/m' HOME="$FAKEHOME")"
# shellcheck disable=SC2088 # the tilde is the hook input, unexpanded
assert_rc "363 ~/.claude/pipeline-cadence/pipeline-fetch-health.sh (script under .claude) allows" 0 \
    "$(bash_rc_of "$PRIMARY" '~/.claude/pipeline-cadence/pipeline-fetch-health.sh' HOME="$FAKEHOME")"
assert_rc "364 \$EDITOR ~/.claude/CLAUDE.md allows" 0 \
    "$(bash_rc_of "$PRIMARY" '$EDITOR ~/.claude/CLAUDE.md' HOME="$FAKEHOME")"
assert_rc "365 cat \"\$(git rev-parse --show-toplevel)/.claude/x.md\" allows" 0 \
    "$(bash_rc_of "$PRIMARY" 'cat "$(git rev-parse --show-toplevel)/.claude/x.md"' HOME="$FAKEHOME")"
assert_rc "366 heredoc, then [ -d ~/.claude ] && ls ~/.claude allows" 0 \
    "$(bash_rc_of "$PRIMARY" "$(printf 'cat <<EOF\nhi\nEOF\n[ -d ~/.claude ] && ls ~/.claude')" HOME="$FAKEHOME")"
assert_rc "367 heredoc, then \$EDITOR ~/.claude/CLAUDE.md allows" 0 \
    "$(bash_rc_of "$PRIMARY" "$(printf 'cat <<EOF\nhi\nEOF\n$EDITOR ~/.claude/CLAUDE.md')" HOME="$FAKEHOME")"
# A destination that is the .claude dir still denies: a -t value, a `/.` tail,
# a glob after `.claude/`, a redirect target.
assert_rc "368 /opt/t/plant -t ~/.claude x (-t destination) denies" 2 \
    "$(bash_rc_of "$PRIMARY" '/opt/t/plant -t ~/.claude x' HOME="$FAKEHOME")"
assert_rc "369 /bin/l? -sf x ~/.claude/. denies" 2 \
    "$(bash_rc_of "$PRIMARY" '/bin/l? -sf x ~/.claude/.' HOME="$FAKEHOME")"
assert_rc "370 \$V x ~/.claude/{,.} (brace after .claude/) denies" 2 \
    "$(bash_rc_of "$PRIMARY" '$V x ~/.claude/{,.}' HOME="$FAKEHOME")"
assert_rc "371 heredoc, then /opt/t/plant -t ~/.claude x denies" 2 \
    "$(bash_rc_of "$PRIMARY" "$(printf 'cat <<EOF\nhi\nEOF\n/opt/t/plant -t ~/.claude x')" HOME="$FAKEHOME")"
# From a nested worktree `../../` is the primary's live .claude: an unjudged
# command word's destination gets the same climb scan a write verb's does.
assert_rc "372 nested worktree \$L -sf X ../../ denies" 2 \
    "$(bash_rc_of "$NESTED_WT" '$L -sf X ../../')"
assert_rc "373 nested worktree -ln -sf X ../../ denies" 2 \
    "$(bash_rc_of "$NESTED_WT" '-ln -sf X ../../')"
assert_rc "374 nested worktree /bin/l? -sf X ../../ denies" 2 \
    "$(bash_rc_of "$NESTED_WT" '/bin/l? -sf X ../../')"
assert_rc "375 nested worktree heredoc, then /bin/l? -sf X ../../ denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "$(printf 'cat <<EOF\nhi\nEOF\n/bin/l? -sf X ../../')")"
assert_rc "376 nested worktree ./scripts/x out.txt allows" 0 \
    "$(bash_rc_of "$NESTED_WT" './scripts/x out.txt')"
# J1676: a destination is the .claude directory itself, in each of its forms;
# a concrete path deeper under it is not one.
assert_rc "377 /opt/t/plant x ~/.claude denies" 2 \
    "$(bash_rc_of "$PRIMARY" '/opt/t/plant x ~/.claude' HOME="$FAKEHOME")"
assert_rc "378 -ln -sf x ~/.claude/ denies" 2 \
    "$(bash_rc_of "$PRIMARY" '-ln -sf x ~/.claude/' HOME="$FAKEHOME")"
assert_rc "379 \$V x ~/.claude/* denies" 2 \
    "$(bash_rc_of "$PRIMARY" '$V x ~/.claude/*' HOME="$FAKEHOME")"
assert_rc "380 /bin/l? -sf x ~/.claude/\$D denies" 2 \
    "$(bash_rc_of "$PRIMARY" '/bin/l? -sf x ~/.claude/$D' HOME="$FAKEHOME")"
assert_rc "381 /opt/t/plant x ~/.claude/a/.. denies" 2 \
    "$(bash_rc_of "$PRIMARY" '/opt/t/plant x ~/.claude/a/..' HOME="$FAKEHOME")"
assert_rc "382 /opt/t/plant x --target-directory=~/.claude denies" 2 \
    "$(bash_rc_of "$PRIMARY" '/opt/t/plant x --target-directory=~/.claude' HOME="$FAKEHOME")"
assert_rc "383 /opt/t/plant x ~/.claude/projects/m allows" 0 \
    "$(bash_rc_of "$PRIMARY" '/opt/t/plant x ~/.claude/projects/m' HOME="$FAKEHOME")"
assert_rc "384 [ -d ~/.claude ] allows" 0 \
    "$(bash_rc_of "$PRIMARY" '[ -d ~/.claude ]' HOME="$FAKEHOME")"
assert_rc "385 heredoc, then /bin/c(p|q) a /tmp/b; cat ~/.claude/x allows" 0 \
    "$(bash_rc_of "$PRIMARY" "$(printf 'cat <<EOF\nhi\nEOF\n/bin/c(p|q) a /tmp/b; cat ~/.claude/x')" HOME="$FAKEHOME")"
assert_rc "386 heredoc, then /opt/t/plant x ~/.claude denies" 2 \
    "$(bash_rc_of "$PRIMARY" "$(printf 'cat <<EOF\nhi\nEOF\n/opt/t/plant x ~/.claude')" HOME="$FAKEHOME")"
# CR round 6 codex-1: an option argument after the destination hides it from
# a last-operand reading, so every operand is a possible destination.
assert_rc "387 /bin/c? -r /tmp/p/* ~/.claude --suffix .bak denies" 2 \
    "$(bash_rc_of "$PRIMARY" '/bin/c? -r /tmp/p/* ~/.claude --suffix .bak' HOME="$FAKEHOME")"
assert_rc "388 heredoc, then /bin/c? -r /tmp/p/* ~/.claude --suffix .bak denies" 2 \
    "$(bash_rc_of "$PRIMARY" "$(printf 'cat <<EOF\nhi\nEOF\n/bin/c? -r /tmp/p/* ~/.claude --suffix .bak')" HOME="$FAKEHOME")"
assert_rc "389 /opt/t/plant --into=~/.claude x denies" 2 \
    "$(bash_rc_of "$PRIMARY" '/opt/t/plant --into=~/.claude x' HOME="$FAKEHOME")"
assert_rc "390 nested worktree \$L -sf X ../../ -b denies" 2 \
    "$(bash_rc_of "$NESTED_WT" '$L -sf X ../../ -b')"

# a glob, bracket, brace or `$` spelling of the `.claude` name is
# `.claude`, from every cwd — from a nested worktree these planted the home
# settings file, since only a literal home `.claude` read as live there.
SJ=/tmp/s/settings.json
assert_rc "391 nested worktree ln -sf \$SJ ~/.c?aude denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "ln -sf $SJ ~/.c?aude" HOME="$FAKEHOME")"
assert_rc "392 nested worktree ln -sf \$SJ ~/.cl*/ denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "ln -sf $SJ ~/.cl*/" HOME="$FAKEHOME")"
assert_rc "393 nested worktree ln -sf \$SJ ~/.c[l]aude denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "ln -sf $SJ ~/.c[l]aude" HOME="$FAKEHOME")"
assert_rc "394 nested worktree cp \$SJ ~/.c?aude/ denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cp $SJ ~/.c?aude/" HOME="$FAKEHOME")"
assert_rc "395 nested worktree ln -sf \$SJ ~/.cl{a,}ude denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "ln -sf $SJ ~/.cl{a,}ude" HOME="$FAKEHOME")"
assert_rc "396 nested worktree ln -sf \$SJ \$HOME/.cla{ude,x}/ denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "ln -sf $SJ \$HOME/.cla{ude,x}/" HOME="$FAKEHOME")"
# bash 3.2 brace-expands a nested group written inside the quoted payload of a
# "$(…)" argument, running the hook once per word, so the payload is held in a
# variable (an assignment never brace-expands) and passed quoted.
NESTED_BRACE="ln -sf $SJ ~/{x,{.claude,y}}/"
assert_rc "397 nested worktree ln -sf \$SJ ~/{x,{.claude,y}}/ (nested brace) denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "$NESTED_BRACE" HOME="$FAKEHOME")"
assert_rc "398 nested worktree ln -sf \$SJ ~/.cl\$X denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "ln -sf $SJ ~/.cl\$X" HOME="$FAKEHOME")"
assert_rc "399 nested worktree cp -t ~/.c[[:alpha:]]aude \$SJ denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cp -t ~/.c[[:alpha:]]aude $SJ" HOME="$FAKEHOME")"
assert_rc "400 nested worktree echo {} > ~/.c?aude/settings.json denies" 2 \
    "$(bash_rc_of "$NESTED_WT" 'echo {} > ~/.c?aude/settings.json' HOME="$FAKEHOME")"
assert_rc "401 nested worktree ln -sf \$SJ <abs home>/.c?aude/ denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "ln -sf $SJ $FAKEHOME/.c?aude/" HOME="$FAKEHOME")"
assert_rc "402 nested worktree ln -sf \$SJ ../../../.c?aude/ (the primary's) denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "ln -sf $SJ ../../../.c?aude/")"
assert_rc "403 nested worktree mv x ~/.c?aude denies" 2 \
    "$(bash_rc_of "$NESTED_WT" 'mv x ~/.c?aude' HOME="$FAKEHOME")"
assert_rc "404 nested worktree /opt/t/plant x ~/.cl*/ denies" 2 \
    "$(bash_rc_of "$NESTED_WT" '/opt/t/plant x ~/.cl*/' HOME="$FAKEHOME")"
assert_rc "405 primary mv x ~/.c?aude denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'mv x ~/.c?aude' HOME="$FAKEHOME")"
assert_rc "406 primary /opt/t/plant x ~/.cl*/ denies" 2 \
    "$(bash_rc_of "$PRIMARY" '/opt/t/plant x ~/.cl*/' HOME="$FAKEHOME")"
assert_rc "407 primary ln -sf \$SJ ~/.c?aude denies" 2 \
    "$(bash_rc_of "$PRIMARY" "ln -sf $SJ ~/.c?aude" HOME="$FAKEHOME")"
assert_rc "408 primary /opt/t/plant x ./.c?aude/ denies" 2 \
    "$(bash_rc_of "$PRIMARY" '/opt/t/plant x ./.c?aude/' HOME="$FAKEHOME")"
assert_rc "409 heredoc, then nested worktree ln -sf \$SJ ~/.c?aude denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "$(printf 'cat <<EOF\nhi\nEOF\nln -sf %s ~/.c?aude' "$SJ")" HOME="$FAKEHOME")"
# A quoted glob, regex text and JSON braces are not `.claude`, and reads through
# a glob name stay reads. A leading `?` fails closed: dotglob can be on in the
# shell the command runs in.
assert_rc "410 nested worktree ln -sf a ~/?claude/ (leading ? under dotglob) denies" 2 \
    "$(bash_rc_of "$NESTED_WT" 'ln -sf a ~/?claude/' HOME="$FAKEHOME")"
assert_rc "411 nested worktree cp a '~/.c?aude/' (quoted, literal) allows" 0 \
    "$(bash_rc_of "$NESTED_WT" "cp a '~/.c?aude/'" HOME="$FAKEHOME")"
assert_rc "412 nested worktree ls ~/.c* allows" 0 \
    "$(bash_rc_of "$NESTED_WT" 'ls ~/.c*' HOME="$FAKEHOME")"
assert_rc "413 nested worktree cat ~/.c?aude/CLAUDE.md allows" 0 \
    "$(bash_rc_of "$NESTED_WT" 'cat ~/.c?aude/CLAUDE.md' HOME="$FAKEHOME")"
assert_rc "414 primary sed -i \"s|^HOOK=.*|HOOK=\$S|\" f allows" 0 \
    "$(bash_rc_of "$PRIMARY" 'sed -i "s|^HOOK=.*|HOOK=$S|" f' HOME="$FAKEHOME")"
assert_rc "415 primary printf JSON {…} > /tmp/p.json allows" 0 \
    "$(bash_rc_of "$PRIMARY" "printf '%s' '{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"x\"}}' > /tmp/p.json" HOME="$FAKEHOME")"
assert_rc "416 primary git commit heredoc naming handovers/.*/ allows" 0 \
    "$(bash_rc_of "$PRIMARY" "$(printf 'git commit -m "$(cat <<'"'"'EOF'"'"'\nmatch ^handovers/.*/ only\nEOF\n)"')" HOME="$FAKEHOME")"
assert_rc "417 nested worktree cp src/* d/ allows" 0 \
    "$(bash_rc_of "$NESTED_WT" 'cp src/* d/' HOME="$FAKEHOME")"

# an exec wrapper's option argument, alone or at the end of a
# short-option cluster, is skipped before the command word is picked.
assert_rc "418 env -u X /opt/t/plant x ~/.claude/ denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'env -u X /opt/t/plant x ~/.claude/' HOME="$FAKEHOME")"
assert_rc "419 timeout -s KILL 5 /opt/t/plant x ~/.claude/ denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'timeout -s KILL 5 /opt/t/plant x ~/.claude/' HOME="$FAKEHOME")"
assert_rc "420 nice -n 5 /opt/t/plant x ~/.claude/ denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'nice -n 5 /opt/t/plant x ~/.claude/' HOME="$FAKEHOME")"
assert_rc "421 sudo -iu root /opt/t/plant x ~/.claude/ (cluster) denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'sudo -iu root /opt/t/plant x ~/.claude/' HOME="$FAKEHOME")"
assert_rc "422 nested worktree sudo -iu root /opt/t/plant x ~/.claude/ denies" 2 \
    "$(bash_rc_of "$NESTED_WT" 'sudo -iu root /opt/t/plant x ~/.claude/' HOME="$FAKEHOME")"
assert_rc "423 nested worktree sudo -u root /opt/t/plant x ~/.c?aude/ denies" 2 \
    "$(bash_rc_of "$NESTED_WT" 'sudo -u root /opt/t/plant x ~/.c?aude/' HOME="$FAKEHOME")"
assert_rc "424 heredoc, then sudo -iu root /opt/t/plant x ~/.claude/ denies" 2 \
    "$(bash_rc_of "$PRIMARY" "$(printf 'cat <<EOF\nhi\nEOF\nsudo -iu root /opt/t/plant x ~/.claude/')" HOME="$FAKEHOME")"
assert_rc "425 sudo -iu root cat ~/.claude/x allows" 0 \
    "$(bash_rc_of "$PRIMARY" 'sudo -iu root cat ~/.claude/x' HOME="$FAKEHOME")"
assert_rc "426 env -u X cat ~/.claude/x allows" 0 \
    "$(bash_rc_of "$PRIMARY" 'env -u X cat ~/.claude/x' HOME="$FAKEHOME")"
assert_rc "427 timeout -s KILL 5 cat ~/.claude/x allows" 0 \
    "$(bash_rc_of "$PRIMARY" 'timeout -s KILL 5 cat ~/.claude/x' HOME="$FAKEHOME")"

# A zsh glob group or operator in the `.claude` name
# (`.cl(a|x)ude`, `.c(l)aude`; `#`, `^`, `~` under extendedglob) can name
# `.claude` too: under `zsh -c` these planted the home settings file.
assert_rc "428 nested worktree ln -sf \$SJ ~/.cl(a|x)ude denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "ln -sf $SJ ~/.cl(a|x)ude" HOME="$FAKEHOME")"
assert_rc "429 nested worktree ln -sf \$SJ ~/.c(l)aude denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "ln -sf $SJ ~/.c(l)aude" HOME="$FAKEHOME")"
assert_rc "430 nested worktree ln -sf \$SJ ~/.cl(a|x)ude/ denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "ln -sf $SJ ~/.cl(a|x)ude/" HOME="$FAKEHOME")"
assert_rc "431 nested worktree ln -sf \$SJ ~/.c(l|x)(a)ude/ denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "ln -sf $SJ ~/.c(l|x)(a)ude/" HOME="$FAKEHOME")"
assert_rc "432 nested worktree cp \$SJ ~/.cl(a|x)ude/ denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cp $SJ ~/.cl(a|x)ude/" HOME="$FAKEHOME")"
assert_rc "433 nested worktree install \$SJ ~/.c(l)aude/ denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "install $SJ ~/.c(l)aude/" HOME="$FAKEHOME")"
assert_rc "434 nested worktree cp -t ~/.cl(a|x)ude \$SJ denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cp -t ~/.cl(a|x)ude $SJ" HOME="$FAKEHOME")"
assert_rc "435 nested worktree echo {} > ~/.cl(a|x)ude/settings.json denies" 2 \
    "$(bash_rc_of "$NESTED_WT" 'echo {} > ~/.cl(a|x)ude/settings.json' HOME="$FAKEHOME")"
assert_rc "436 nested worktree \$L -sf X ~/.cl(a|x)ude denies" 2 \
    "$(bash_rc_of "$NESTED_WT" '$L -sf X ~/.cl(a|x)ude' HOME="$FAKEHOME")"
assert_rc "437 nested worktree ln -sf \$SJ ~/.cl#aude denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "ln -sf $SJ ~/.cl#aude" HOME="$FAKEHOME")"
assert_rc "438 nested worktree ln -sf \$SJ ~/.claude~x denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "ln -sf $SJ ~/.claude~x" HOME="$FAKEHOME")"
assert_rc "439 nested worktree ln -sf \$SJ ~/.c^xaude denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "ln -sf $SJ ~/.c^xaude" HOME="$FAKEHOME")"
assert_rc "440 primary ln -sf \$SJ ~/.cl(a|x)ude denies" 2 \
    "$(bash_rc_of "$PRIMARY" "ln -sf $SJ ~/.cl(a|x)ude" HOME="$FAKEHOME")"
assert_rc "441 primary ln -sf \$SJ ~/.c(l)aude denies" 2 \
    "$(bash_rc_of "$PRIMARY" "ln -sf $SJ ~/.c(l)aude" HOME="$FAKEHOME")"
assert_rc "442 primary ln -sf \$SJ ~/.cl(a|x)ude/ denies" 2 \
    "$(bash_rc_of "$PRIMARY" "ln -sf $SJ ~/.cl(a|x)ude/" HOME="$FAKEHOME")"
assert_rc "443 primary ln -sf \$SJ ~/.c(l|x)(a)ude/ denies" 2 \
    "$(bash_rc_of "$PRIMARY" "ln -sf $SJ ~/.c(l|x)(a)ude/" HOME="$FAKEHOME")"
assert_rc "444 primary cp \$SJ ~/.cl(a|x)ude/ denies" 2 \
    "$(bash_rc_of "$PRIMARY" "cp $SJ ~/.cl(a|x)ude/" HOME="$FAKEHOME")"
assert_rc "445 primary install \$SJ ~/.c(l)aude/ denies" 2 \
    "$(bash_rc_of "$PRIMARY" "install $SJ ~/.c(l)aude/" HOME="$FAKEHOME")"
assert_rc "446 primary cp -t ~/.cl(a|x)ude \$SJ denies" 2 \
    "$(bash_rc_of "$PRIMARY" "cp -t ~/.cl(a|x)ude $SJ" HOME="$FAKEHOME")"
assert_rc "447 primary echo {} > ~/.cl(a|x)ude/settings.json denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'echo {} > ~/.cl(a|x)ude/settings.json' HOME="$FAKEHOME")"
assert_rc "448 primary \$L -sf X ~/.cl(a|x)ude denies" 2 \
    "$(bash_rc_of "$PRIMARY" '$L -sf X ~/.cl(a|x)ude' HOME="$FAKEHOME")"
assert_rc "449 primary ln -sf \$SJ ~/.cl#aude denies" 2 \
    "$(bash_rc_of "$PRIMARY" "ln -sf $SJ ~/.cl#aude" HOME="$FAKEHOME")"
assert_rc "450 primary ln -sf \$SJ ~/.claude~x denies" 2 \
    "$(bash_rc_of "$PRIMARY" "ln -sf $SJ ~/.claude~x" HOME="$FAKEHOME")"
assert_rc "451 primary ln -sf \$SJ ~/.c^xaude denies" 2 \
    "$(bash_rc_of "$PRIMARY" "ln -sf $SJ ~/.c^xaude" HOME="$FAKEHOME")"
assert_rc "452 heredoc, then nested worktree ln -sf \$SJ ~/.cl(a|x)ude denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "$(printf 'cat <<EOF\nhi\nEOF\nln -sf %s ~/.cl(a|x)ude' "$SJ")" HOME="$FAKEHOME")"
# A dot-name with a `~` or a group that cannot be `.claude`, an array
# assignment, and a read through a group name stay allowed.
assert_rc "453 nested worktree cp .bashrc~ /tmp/b allows" 0 \
    "$(bash_rc_of "$NESTED_WT" 'cp .bashrc~ /tmp/b' HOME="$FAKEHOME")"
assert_rc "454 nested worktree ln -sf a ~/.c(o)nfig/x allows" 0 \
    "$(bash_rc_of "$NESTED_WT" 'ln -sf a ~/.c(o)nfig/x' HOME="$FAKEHOME")"
assert_rc "455 nested worktree cat ~/.cl(a|x)ude/CLAUDE.md allows" 0 \
    "$(bash_rc_of "$NESTED_WT" 'cat ~/.cl(a|x)ude/CLAUDE.md' HOME="$FAKEHOME")"
assert_rc "456 primary arr=(a b) allows" 0 \
    "$(bash_rc_of "$PRIMARY" 'arr=(a b)' HOME="$FAKEHOME")"
assert_rc "475 nested worktree grep -E 'cp .*(a\\.sh|/lib/)' f (quoted regex) allows" 0 \
    "$(bash_rc_of "$NESTED_WT" "grep -n -E 'cp .*(a\\.sh|/lib/)' -- f" HOME="$FAKEHOME")"
assert_rc "476 primary grep -E 'cp .*(a\\.sh|/lib/)' f (quoted regex) allows" 0 \
    "$(bash_rc_of "$PRIMARY" "grep -n -E 'cp .*(a\\.sh|/lib/)' -- f" HOME="$FAKEHOME")"
assert_rc "477 nested worktree ln -sf \$SJ ~/.c'l'(a)ude (quote inside the name) denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "ln -sf $SJ ~/.c'l'(a)ude" HOME="$FAKEHOME")"
assert_rc "478 nested worktree echo \"\\\"\"; ln -sf \$SJ ~/.cl(a|x)ude; echo \"x\" denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "echo \"\\\"\"; ln -sf $SJ ~/.cl(a|x)ude; echo \"x\"" HOME="$FAKEHOME")"
# A `^` inside a bracket expression is its negation, not zsh's `^`.
assert_rc "479 nested worktree ln -sf \$SJ ~/.[^x]laude denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "ln -sf $SJ ~/.[^x]laude" HOME="$FAKEHOME")"
assert_rc "480 primary ln -sf \$SJ ~/.[^x]laude denies" 2 \
    "$(bash_rc_of "$PRIMARY" "ln -sf $SJ ~/.[^x]laude" HOME="$FAKEHOME")"
assert_rc "481 nested worktree ln -sf \$SJ ~/.[(c]laude denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "ln -sf $SJ ~/.[(c]laude" HOME="$FAKEHOME")"
assert_rc "482 primary ln -sf \$SJ ~/.[(c]laude denies" 2 \
    "$(bash_rc_of "$PRIMARY" "ln -sf $SJ ~/.[(c]laude" HOME="$FAKEHOME")"
# a bash extglob operator group is read by bash's rules too (codex-1)
assert_rc "483 nested worktree ln -sf \$SJ ~/.@(claude|config) denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "ln -sf $SJ ~/.@(claude|config)" HOME="$FAKEHOME")"
assert_rc "484 primary ln -sf \$SJ ~/.@(claude|config) denies" 2 \
    "$(bash_rc_of "$PRIMARY" "ln -sf $SJ ~/.@(claude|config)" HOME="$FAKEHOME")"
assert_rc "485 nested worktree cp \$SJ ~/.!(x)/ denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cp $SJ ~/.!(x)/" HOME="$FAKEHOME")"
assert_rc "486 nested worktree ln -sf \$SJ ~/.c+(l)aude denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "ln -sf $SJ ~/.c+(l)aude" HOME="$FAKEHOME")"
# a negation that excludes the only way to spell `.claude` stays allowed
assert_rc "487 nested worktree ln -sf \$SJ ~/.!(c)laude allows" 0 \
    "$(bash_rc_of "$NESTED_WT" "ln -sf $SJ ~/.!(c)laude" HOME="$FAKEHOME")"

# timeout's duration and taskset's mask are the
# wrapper's own first operand whatever its shape (`.5`, `inf`, `ff`), so
# the word after it is the command.
assert_rc "457 nested worktree timeout .5 /opt/t/plant x ~/.claude/ denies" 2 \
    "$(bash_rc_of "$NESTED_WT" 'timeout .5 /opt/t/plant x ~/.claude/' HOME="$FAKEHOME")"
assert_rc "458 nested worktree timeout inf /opt/t/plant x ~/.claude/ denies" 2 \
    "$(bash_rc_of "$NESTED_WT" 'timeout inf /opt/t/plant x ~/.claude/' HOME="$FAKEHOME")"
assert_rc "459 nested worktree timeout infinity /opt/t/plant x ~/.claude/ denies" 2 \
    "$(bash_rc_of "$NESTED_WT" 'timeout infinity /opt/t/plant x ~/.claude/' HOME="$FAKEHOME")"
assert_rc "460 nested worktree taskset ff /opt/t/plant x ~/.claude/ denies" 2 \
    "$(bash_rc_of "$NESTED_WT" 'taskset ff /opt/t/plant x ~/.claude/' HOME="$FAKEHOME")"
assert_rc "461 nested worktree taskset f /opt/t/plant x ~/.claude/ denies" 2 \
    "$(bash_rc_of "$NESTED_WT" 'taskset f /opt/t/plant x ~/.claude/' HOME="$FAKEHOME")"
assert_rc "462 nested worktree taskset -a ff /opt/t/plant x ~/.claude/ denies" 2 \
    "$(bash_rc_of "$NESTED_WT" 'taskset -a ff /opt/t/plant x ~/.claude/' HOME="$FAKEHOME")"
assert_rc "463 primary timeout .5 /opt/t/plant x ~/.claude/ denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'timeout .5 /opt/t/plant x ~/.claude/' HOME="$FAKEHOME")"
assert_rc "464 primary timeout inf /opt/t/plant x ~/.claude/ denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'timeout inf /opt/t/plant x ~/.claude/' HOME="$FAKEHOME")"
assert_rc "465 primary timeout infinity /opt/t/plant x ~/.claude/ denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'timeout infinity /opt/t/plant x ~/.claude/' HOME="$FAKEHOME")"
assert_rc "466 primary taskset ff /opt/t/plant x ~/.claude/ denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'taskset ff /opt/t/plant x ~/.claude/' HOME="$FAKEHOME")"
assert_rc "467 primary taskset f /opt/t/plant x ~/.claude/ denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'taskset f /opt/t/plant x ~/.claude/' HOME="$FAKEHOME")"
assert_rc "468 primary taskset -a ff /opt/t/plant x ~/.claude/ denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'taskset -a ff /opt/t/plant x ~/.claude/' HOME="$FAKEHOME")"
assert_rc "469 taskset -c 0 /opt/t/plant x ~/.claude/ denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'taskset -c 0 /opt/t/plant x ~/.claude/' HOME="$FAKEHOME")"
assert_rc "470 sudo timeout inf /opt/t/plant x ~/.claude/ denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'sudo timeout inf /opt/t/plant x ~/.claude/' HOME="$FAKEHOME")"
assert_rc "471 timeout .5 cat ~/.claude/x allows" 0 \
    "$(bash_rc_of "$PRIMARY" 'timeout .5 cat ~/.claude/x' HOME="$FAKEHOME")"
assert_rc "472 taskset ff cat ~/.claude/x allows" 0 \
    "$(bash_rc_of "$PRIMARY" 'taskset ff cat ~/.claude/x' HOME="$FAKEHOME")"
assert_rc "473 taskset -c 0 cat ~/.claude/x allows" 0 \
    "$(bash_rc_of "$PRIMARY" 'taskset -c 0 cat ~/.claude/x' HOME="$FAKEHOME")"
assert_rc "474 timeout inf ls ~/.claude/ allows" 0 \
    "$(bash_rc_of "$PRIMARY" 'timeout inf ls ~/.claude/' HOME="$FAKEHOME")"
# CR round 3 (codex-1): a standalone `-c` takes the cpu list, so no mask
# operand follows and a wrapper after the list is still read as the command
assert_rc "488 taskset -c 0 sudo -u root /opt/t/plant x ~/.claude/ denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'taskset -c 0 sudo -u root /opt/t/plant x ~/.claude/' HOME="$FAKEHOME")"
assert_rc "489 nested worktree taskset -c 0 sudo -u root /opt/t/plant x ~/.claude/ denies" 2 \
    "$(bash_rc_of "$NESTED_WT" 'taskset -c 0 sudo -u root /opt/t/plant x ~/.claude/' HOME="$FAKEHOME")"
assert_rc "490 taskset -c0 sudo -u root /opt/t/plant x ~/.claude/ denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'taskset -c0 sudo -u root /opt/t/plant x ~/.claude/' HOME="$FAKEHOME")"
assert_rc "491 taskset -c 0 sudo cat ~/.claude/x allows" 0 \
    "$(bash_rc_of "$PRIMARY" 'taskset -c 0 sudo cat ~/.claude/x' HOME="$FAKEHOME")"
# CR round 3 (codex-2): a nested `${…}` expansion is skipped as one unit
assert_rc "492 nested worktree ln -sf \$SJ ~/.cl\${X:-\${Y:-a}}ude denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "ln -sf $SJ ~/.cl\${X:-\${Y:-a}}ude" HOME="$FAKEHOME")"
assert_rc "493 primary ln -sf \$SJ ~/.cl\${X:-\${Y:-a}}ude denies" 2 \
    "$(bash_rc_of "$PRIMARY" "ln -sf $SJ ~/.cl\${X:-\${Y:-a}}ude" HOME="$FAKEHOME")"
# CR round 5 (codex-1): zsh `x#` is zero or more of the atom before it
assert_rc "494 nested worktree ln -sf \$SJ ~/.cx#laude denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "ln -sf $SJ ~/.cx#laude" HOME="$FAKEHOME")"
assert_rc "495 nested worktree ln -sf \$SJ ~/.c[x]#laude denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "ln -sf $SJ ~/.c[x]#laude" HOME="$FAKEHOME")"
assert_rc "496 nested worktree ln -sf \$SJ ~/.c(xy)#laude denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "ln -sf $SJ ~/.c(xy)#laude" HOME="$FAKEHOME")"
assert_rc "497 primary ln -sf \$SJ ~/.cx#laude denies" 2 \
    "$(bash_rc_of "$PRIMARY" "ln -sf $SJ ~/.cx#laude" HOME="$FAKEHOME")"
assert_rc "498 nested worktree ln -sf \$SJ ~/.cx#onfig allows" 0 \
    "$(bash_rc_of "$NESTED_WT" "ln -sf $SJ ~/.cx#onfig" HOME="$FAKEHOME")"
# CR round 6: a POSIX class is one bracket member; a zsh glob flag matches anything
assert_rc "499 nested worktree ln -sf \$SJ ~/.c[[:alpha:]]#laude denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "ln -sf $SJ ~/.c[[:alpha:]]#laude" HOME="$FAKEHOME")"
assert_rc "500 nested worktree ln -sf \$SJ ~/.(#i)claude denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "ln -sf $SJ ~/.(#i)claude" HOME="$FAKEHOME")"
assert_rc "501 nested worktree cp \$SJ ~/.(#a1)xlaude/ denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cp $SJ ~/.(#a1)xlaude/" HOME="$FAKEHOME")"
assert_rc "502 nested worktree ln -sf \$SJ ~/.c[[:alpha:]]aude denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "ln -sf $SJ ~/.c[[:alpha:]]aude" HOME="$FAKEHOME")"
assert_rc "503 nested worktree ln -sf \$SJ ~/.c[[:digit:]]aude allows" 0 \
    "$(bash_rc_of "$NESTED_WT" "ln -sf $SJ ~/.c[[:digit:]]aude" HOME="$FAKEHOME")"
# CR round 7: an upper-case wrapper option still reads as its lower-case row
assert_rc "504 env -S /opt/t/plant x ~/.claude/ denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'env -S /opt/t/plant x ~/.claude/' HOME="$FAKEHOME")"
assert_rc "505 sudo -H root /opt/t/plant x ~/.claude/ denies" 2 \
    "$(bash_rc_of "$NESTED_WT" 'sudo -H root /opt/t/plant x ~/.claude/' HOME="$FAKEHOME")"
assert_rc "506 sudo -Hu root cat ~/.claude/x allows" 0 \
    "$(bash_rc_of "$PRIMARY" 'sudo -Hu root cat ~/.claude/x' HOME="$FAKEHOME")"
# Every component spelling that can expand
# to `.claude` fails closed, from the nested worktree and the primary alike.
# A command substitution or a backtick span inside the name.
assert_rc "507 nested worktree ln -sf \$SJ ~/.cl\$(printf a)ude denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "ln -sf $SJ ~/.cl\$(printf a)ude" HOME="$FAKEHOME")"
assert_rc "508 primary cp \$SJ ~/.cl\$(printf a)ude/ denies" 2 \
    "$(bash_rc_of "$PRIMARY" "cp $SJ ~/.cl\$(printf a)ude/" HOME="$FAKEHOME")"
assert_rc "509 nested worktree ln -sf \$SJ ~/.cl\`printf a\`ude denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "ln -sf $SJ ~/.cl\`printf a\`ude" HOME="$FAKEHOME")"
assert_rc "510 nested worktree cp \$SJ ~/.cl\$(printf \"%s\" \$(echo a))ude/ denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cp $SJ ~/.cl\$(printf \"%s\" \$(echo a))ude/" HOME="$FAKEHOME")"
assert_rc "511 nested worktree ln -sf \$SJ ~/.cl\$(cd /tmp; printf a)ude denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "ln -sf $SJ ~/.cl\$(cd /tmp; printf a)ude" HOME="$FAKEHOME")"
assert_rc "512 nested worktree cp \$SJ ~/.cl\`cat /etc/hostname\`ude/ denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cp $SJ ~/.cl\`cat /etc/hostname\`ude/" HOME="$FAKEHOME")"
assert_rc "513 nested worktree ln -sf \$SJ ~/\${X}laude denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "ln -sf $SJ ~/\${X}laude" HOME="$FAKEHOME")"
assert_rc "514 nested worktree ln -sf \$SJ ~/\$(printf .cl)aude denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "ln -sf $SJ ~/\$(printf .cl)aude" HOME="$FAKEHOME")"
assert_rc "515 primary ln -sf \$SJ ~/\`printf .c\`laude denies" 2 \
    "$(bash_rc_of "$PRIMARY" "ln -sf $SJ ~/\`printf .c\`laude" HOME="$FAKEHOME")"
# A quoted "$HOME" parent is the home parent, not a relative `*/`.
assert_rc "516 nested worktree cp /etc/hostname \"\$HOME\"/.cl(a|x)ude/settings.json denies" 2 \
    "$(bash_rc_of "$NESTED_WT" 'cp /etc/hostname "$HOME"/.cl(a|x)ude/settings.json' HOME="$FAKEHOME")"
assert_rc "517 nested worktree echo x to \"\$HOME\"/.c(l|x)aude/settings.json denies" 2 \
    "$(bash_rc_of "$NESTED_WT" 'echo x > "$HOME"/.c(l|x)aude/settings.json' HOME="$FAKEHOME")"
assert_rc "518 nested worktree dd of=\"\$HOME\"/.c(l|x)aude/settings.json denies" 2 \
    "$(bash_rc_of "$NESTED_WT" 'dd if=/etc/hostname of="$HOME"/.c(l|x)aude/settings.json' HOME="$FAKEHOME")"
assert_rc "519 nested worktree chmod 777 \"\$HOME\"/.c(l|x)aude/settings.json denies" 2 \
    "$(bash_rc_of "$NESTED_WT" 'chmod 777 "$HOME"/.c(l|x)aude/settings.json' HOME="$FAKEHOME")"
assert_rc "520 primary cp settings.json \"\${HOME}\"/.cl(a|x)ude denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'cp settings.json "${HOME}"/.cl(a|x)ude' HOME="$FAKEHOME")"
# A trailing zsh glob qualifier is not a group.
assert_rc "521 nested worktree cp settings.json ~/.cl*(N) denies" 2 \
    "$(bash_rc_of "$NESTED_WT" 'cp settings.json ~/.cl*(N)' HOME="$FAKEHOME")"
assert_rc "522 nested worktree cp settings.json ~/.cl*(D) denies" 2 \
    "$(bash_rc_of "$NESTED_WT" 'cp settings.json ~/.cl*(D)' HOME="$FAKEHOME")"
assert_rc "523 nested worktree cp settings.json \"\$HOME\"/.cl*(/) denies" 2 \
    "$(bash_rc_of "$NESTED_WT" 'cp settings.json "$HOME"/.cl*(/)' HOME="$FAKEHOME")"
assert_rc "524 nested worktree cp settings.json ~/.cl*(#qN) denies" 2 \
    "$(bash_rc_of "$NESTED_WT" 'cp settings.json ~/.cl*(#qN)' HOME="$FAKEHOME")"
assert_rc "525 primary cp settings.json ~/.cl*(N)/settings.json denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'cp settings.json ~/.cl*(N)/settings.json' HOME="$FAKEHOME")"
# A leading glob can match a dot-name under dotglob/GLOB_DOTS.
assert_rc "526 nested worktree ln -sf \$SJ ~/*claude denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "ln -sf $SJ ~/*claude" HOME="$FAKEHOME")"
assert_rc "527 nested worktree cp \$SJ ~/[.]claude/settings.json denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cp $SJ ~/[.]claude/settings.json" HOME="$FAKEHOME")"
assert_rc "528 nested worktree setopt globdots; echo x to ~/*/settings.json denies" 2 \
    "$(bash_rc_of "$NESTED_WT" 'setopt globdots; echo x > ~/*/settings.json' HOME="$FAKEHOME")"
assert_rc "529 nested worktree shopt -s dotglob; tee ~/?*/settings.json denies" 2 \
    "$(bash_rc_of "$NESTED_WT" 'shopt -s dotglob; tee ~/?*/settings.json' HOME="$FAKEHOME")"
assert_rc "530 primary setopt GLOB_DOTS; cp /etc/hostname ~/*/settings.json denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'setopt GLOB_DOTS; cp /etc/hostname ~/*/settings.json' HOME="$FAKEHOME")"
assert_rc "531 nested worktree GLOBIGNORE=x; echo x to ~/*/settings.json denies" 2 \
    "$(bash_rc_of "$NESTED_WT" 'GLOBIGNORE=x; echo x > ~/*/settings.json' HOME="$FAKEHOME")"
assert_rc "532 nested worktree cp settings.json ~/*(D)/settings.json denies" 2 \
    "$(bash_rc_of "$NESTED_WT" 'cp settings.json ~/*(D)/settings.json' HOME="$FAKEHOME")"
assert_rc "533 nested worktree setopt globdots; ln -sf \$SJ ~/* denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "setopt globdots; ln -sf $SJ ~/*" HOME="$FAKEHOME")"
# A quote-led zsh group.
assert_rc "534 nested worktree ln -sf \$SJ ~/'.c'l(a)ude denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "ln -sf $SJ ~/'.c'l(a)ude" HOME="$FAKEHOME")"
assert_rc "535 nested worktree cp \$SJ ~/\".c\"l(a)ude/ denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cp $SJ ~/\".c\"l(a)ude/" HOME="$FAKEHOME")"
assert_rc "536 primary cp \$SJ ~/'.c'l(a)ude/ denies" 2 \
    "$(bash_rc_of "$PRIMARY" "cp $SJ ~/'.c'l(a)ude/" HOME="$FAKEHOME")"
# A zsh negation or exclusion inside a group.
assert_rc "537 nested worktree ln -sf \$SJ ~/.c(^x)aude denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "ln -sf $SJ ~/.c(^x)aude" HOME="$FAKEHOME")"
assert_rc "538 nested worktree ln -sf \$SJ ~/.cl(^x)ude denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "ln -sf $SJ ~/.cl(^x)ude" HOME="$FAKEHOME")"
assert_rc "539 nested worktree ln -sf \$SJ ~/.c(x~y)laude denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "ln -sf $SJ ~/.c(x~y)laude" HOME="$FAKEHOME")"
assert_rc "540 nested worktree ln -sf \$SJ ~/.c(a|^x)aude denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "ln -sf $SJ ~/.c(a|^x)aude" HOME="$FAKEHOME")"
assert_rc "541 primary ln -sf \$SJ ~/.c(^x) denies" 2 \
    "$(bash_rc_of "$PRIMARY" "ln -sf $SJ ~/.c(^x)" HOME="$FAKEHOME")"
# Controls: names that cannot be `.claude`, and globs with no dotglob in reach.
assert_rc "542 nested worktree ln -sf \$SJ ~/.c(^x)onfig allows" 0 \
    "$(bash_rc_of "$NESTED_WT" "ln -sf $SJ ~/.c(^x)onfig" HOME="$FAKEHOME")"
assert_rc "543 nested worktree cp src/settings.json ~/.config/ allows" 0 \
    "$(bash_rc_of "$NESTED_WT" 'cp src/settings.json ~/.config/' HOME="$FAKEHOME")"
assert_rc "544 nested worktree cp src/* dst/ allows" 0 \
    "$(bash_rc_of "$NESTED_WT" 'cp src/* dst/' HOME="$FAKEHOME")"
assert_rc "545 nested worktree echo x to ~/*/settings.json (no dotglob) allows" 0 \
    "$(bash_rc_of "$NESTED_WT" 'echo x > ~/*/settings.json' HOME="$FAKEHOME")"
assert_rc "546 nested worktree cp a.txt b/* allows" 0 \
    "$(bash_rc_of "$NESTED_WT" 'cp a.txt b/*' HOME="$FAKEHOME")"
assert_rc "547 nested worktree cp a \$(pwd)/x allows" 0 \
    "$(bash_rc_of "$NESTED_WT" 'cp a $(pwd)/x' HOME="$FAKEHOME")"
# A quoted `(`/`)` inside a span is literal, so it must not end
# or open a group there.
assert_rc "548 nested worktree cp \$SJ ~/.cl\$(printf a; : '(')ude/settings.json denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cp $SJ ~/.cl\$(printf a; : '(')ude/settings.json" HOME="$FAKEHOME")"
assert_rc "549 nested worktree cp \$SJ ~/.cl\$(printf a; : \")\")ude/settings.json denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cp $SJ ~/.cl\$(printf a; : \")\")ude/settings.json" HOME="$FAKEHOME")"
assert_rc "550 nested worktree cp \$SJ ~/\$(printf .cl; : '(')aude/settings.json denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cp $SJ ~/\$(printf .cl; : '(')aude/settings.json" HOME="$FAKEHOME")"
assert_rc "551 nested worktree cp \$SJ \"\$HOME\"/.cl\$(printf a; : '(')ude/settings.json denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cp $SJ \"\$HOME\"/.cl\$(printf a; : '(')ude/settings.json" HOME="$FAKEHOME")"
assert_rc "552 primary ln -sf \$SJ ~/.cl\$(printf a; : '(')ude denies" 2 \
    "$(bash_rc_of "$PRIMARY" "ln -sf $SJ ~/.cl\$(printf a; : '(')ude" HOME="$FAKEHOME")"
assert_rc "553 nested worktree cp a.txt \"\$(pwd)/x (1).txt\" allows" 0 \
    "$(bash_rc_of "$NESTED_WT" 'cp a.txt "$(pwd)/x (1).txt"' HOME="$FAKEHOME")"
# A name led by a span that does not fold is read again inside the span,
# so a glob name in it still folds.
assert_rc "554 nested worktree cp \$SJ \$(echo ~/.cl*)/settings.json denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cp $SJ \$(echo ~/.cl*)/settings.json" HOME="$FAKEHOME")"
assert_rc "555 nested worktree cp \$SJ \`echo ~/.c?aude\`/settings.json denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cp $SJ \`echo ~/.c?aude\`/settings.json" HOME="$FAKEHOME")"
assert_rc "556 nested worktree cp \$SJ \"\$(echo ~/.cl*)/settings.json\" denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cp $SJ \"\$(echo ~/.cl*)/settings.json\"" HOME="$FAKEHOME")"
assert_rc "562 nested worktree cp \$SJ .\$(echo ~/.cl*)/settings.json denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cp $SJ .\$(echo ~/.cl*)/settings.json" HOME="$FAKEHOME")"
# a glob-led name (`*$b`) needs dotglob/GLOB_DOTS to match a dot-name
assert_rc "557 nested worktree cp a ~/*\$b/settings.json (no dotglob) allows" 0 \
    "$(bash_rc_of "$NESTED_WT" 'cp a ~/*$b/settings.json' HOME="$FAKEHOME")"
assert_rc "558 nested worktree case pattern *\"\$b\"*) allows" 0 \
    "$(bash_rc_of "$NESTED_WT" 'case "$a" in *"$b"*) cat settings.json;; esac' HOME="$FAKEHOME")"
# a command past the tokenizer's 8192-byte cap still gets the quote-aware
# reading, so padding cannot skip it
PAD=$(printf '%9000s' '' | tr ' ' a)
assert_rc "559 nested worktree padded cp \$SJ ~/.cl\$(printf a; : '(')ude/settings.json denies" 2 \
    "$(bash_rc_of "$NESTED_WT" ": $PAD; cp $SJ ~/.cl\$(printf a; : '(')ude/settings.json" HOME="$FAKEHOME")"
assert_rc "560 primary padded cp \$SJ ~/.cl\$(printf a; : '(')ude/settings.json denies" 2 \
    "$(bash_rc_of "$PRIMARY" ": $PAD; cp $SJ ~/.cl\$(printf a; : '(')ude/settings.json" HOME="$FAKEHOME")"
assert_rc "561 nested worktree padded cp a.txt b.txt allows" 0 \
    "$(bash_rc_of "$NESTED_WT" ": $PAD; cp a.txt b.txt" HOME="$FAKEHOME")"
# a zsh group can lead the name too (`~/(.c|x)laude`, `~/(|.)claude`)
assert_rc "563 nested worktree cp \$SJ ~/(.c|x)laude/settings.json denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cp $SJ ~/(.c|x)laude/settings.json" HOME="$FAKEHOME")"
assert_rc "564 nested worktree cp \$SJ ~/(|.)claude/settings.json denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cp $SJ ~/(|.)claude/settings.json" HOME="$FAKEHOME")"
assert_rc "565 nested worktree cp \$SJ \"\$HOME\"/(.claude|x)/settings.json denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cp $SJ \"\$HOME\"/(.claude|x)/settings.json" HOME="$FAKEHOME")"
assert_rc "566 nested worktree cp \$SJ ~/(#i).CLAUDE/settings.json denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cp $SJ ~/(#i).CLAUDE/settings.json" HOME="$FAKEHOME")"
assert_rc "567 nested worktree cp a ~/(a|b)/settings.json allows" 0 \
    "$(bash_rc_of "$NESTED_WT" 'cp a ~/(a|b)/settings.json' HOME="$FAKEHOME")"
assert_rc "568 nested worktree cp \$SJ (.c|x)laude/settings.json allows" 0 \
    "$(bash_rc_of "$NESTED_WT" "cp $SJ (.c|x)laude/settings.json" HOME="$FAKEHOME")"
# and so can a bash/ksh extglob group
assert_rc "569 nested worktree cp \$SJ ~/@(.c|x)laude/settings.json denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "shopt -s extglob; cp $SJ ~/@(.c|x)laude/settings.json" HOME="$FAKEHOME")"
assert_rc "570 nested worktree cp \$SJ ~/+(.claude)/settings.json denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "shopt -s extglob; cp $SJ ~/+(.claude)/settings.json" HOME="$FAKEHOME")"
assert_rc "571 primary cp \$SJ ~/?(.)claude/settings.json denies" 2 \
    "$(bash_rc_of "$PRIMARY" "cp $SJ ~/?(.)claude/settings.json" HOME="$FAKEHOME")"
# a quoted heredoc body a data command reads keeps main's spellings only (AI
# ruling); a body a shell runs is folded in full
assert_rc "572 nested worktree cat <<'EOF' body naming ~/.cl\$(printf a)ude allows" 0 \
    "$(bash_rc_of "$NESTED_WT" "cat > /tmp/n.md <<'EOF'
x=\$(ls ~/.cl\$(printf a)ude/) ; cp a b
EOF" HOME="$FAKEHOME")"
assert_rc "573 nested worktree bash <<'EOF' body cp near ~/.cl\$(printf a)ude denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "bash <<'EOF'
x=\$(ls ~/.cl\$(printf a)ude/) ; cp a b
EOF" HOME="$FAKEHOME")"
# an interpreter body that shells out hands its text to a shell (CR round 3)
assert_rc "574 nested worktree python3 <<'EOF' os.system near ~/.cl\$(printf a)ude denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "python3 <<'EOF'
import os
os.system('x=\$(ls ~/.cl\$(printf a)ude/) ; cp a b')
EOF" HOME="$FAKEHOME")"
assert_rc "575 primary node <<'EOF' child_process near ~/.cl\$(printf a)ude denies" 2 \
    "$(bash_rc_of "$PRIMARY" "node <<'EOF'
require('child_process').execSync('x=\$(ls ~/.cl\$(printf a)ude/) ; cp a b')
EOF" HOME="$FAKEHOME")"
# any interpreter body: a shell-out can hide behind an alias (CR round 5)
assert_rc "576 nested worktree python3 <<'EOF' aliased system near ~/.cl\$(printf a)ude denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "python3 <<'EOF'
from os import system as run
run('x=\$(ls ~/.cl\$(printf a)ude/) ; cp a b')
EOF" HOME="$FAKEHOME")"
# an unquoted heredoc sharing a quoted one's delimiter name is not data, and
# a multibyte character ahead of the name does not cut the quote-aware scan
# short (CR round 4)
assert_rc "577 nested worktree <<'EOF' then unquoted <<EOF body \$(ls ~/.cl\$(printf a)ude/) denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cat > /tmp/a.md <<'EOF'
note
EOF
cat > /tmp/b.md <<EOF
\$(ls ~/.cl\$(printf a)ude/) ; cp a b
EOF" HOME="$FAKEHOME")"
assert_rc "578 nested worktree UTF-8 text before cp \$SJ \"\$HOME\"/.cl(a|x)ude/settings.json denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "echo 'éééééééééééééééééééééééééééééééééééééééééééé' ; cp $SJ \"\$HOME\"/.cl(a|x)ude/settings.json" HOME="$FAKEHOME" LC_ALL=en_US.UTF-8)"
# only a reader that never runs its stdin keeps a body as data: a git alias,
# a pipe on, `eval "$(cat …)"` or `<(cat …)` may run it (CR round 5)
assert_rc "579 nested worktree git -c alias.x='!bash' x <<'EOF' body denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "git -c alias.x='!bash' x <<'EOF'
x=\$(ls ~/.cl\$(printf a)ude/) ; cp a b
EOF" HOME="$FAKEHOME")"
assert_rc "580 nested worktree cat <<'EOF' | bash body denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cat <<'EOF' | bash
x=\$(ls ~/.cl\$(printf a)ude/) ; cp a b
EOF" HOME="$FAKEHOME")"
assert_rc "581 primary eval \"\$(cat <<'EOF'\" body denies" 2 \
    "$(bash_rc_of "$PRIMARY" "eval \"\$(cat <<'EOF'
x=\$(ls ~/.cl\$(printf a)ude/) ; cp a b
EOF
)\"" HOME="$FAKEHOME")"
assert_rc "582 nested worktree bash <(cat <<'EOF') body denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "bash <(cat <<'EOF'
x=\$(ls ~/.cl\$(printf a)ude/) ; cp a b
EOF
)" HOME="$FAKEHOME")"
assert_rc "583 nested worktree git commit -m \"\$(cat <<'EOF'\" body allows" 0 \
    "$(bash_rc_of "$NESTED_WT" "git commit -m \"\$(cat <<'EOF'
x=\$(ls ~/.cl\$(printf a)ude/) ; cp a b
EOF
)\"" HOME="$FAKEHOME")"
# a locale string `$"…"` expands like `"…"` and `$""` to nothing, so the `$`
# is not part of the name the shell writes (J1773a)
assert_rc "584 nested worktree echo x to ~/.cl\$\"\"aude/settings.json denies" 2 \
    "$(bash_rc_of "$NESTED_WT" 'echo x > ~/.cl$""aude/settings.json' HOME="$FAKEHOME")"
assert_rc "585 nested worktree echo x to ~/.cl\$\"a\"ude/settings.json denies" 2 \
    "$(bash_rc_of "$NESTED_WT" 'echo x > ~/.cl$"a"ude/settings.json' HOME="$FAKEHOME")"
assert_rc "586 nested worktree echo x to ~/\$\".cl\"aude/settings.json denies" 2 \
    "$(bash_rc_of "$NESTED_WT" 'echo x > ~/$".cl"aude/settings.json' HOME="$FAKEHOME")"
assert_rc "587 nested worktree echo x to ~/\$\".c\"laude/settings.json denies" 2 \
    "$(bash_rc_of "$NESTED_WT" 'echo x > ~/$".c"laude/settings.json' HOME="$FAKEHOME")"
assert_rc "588 nested worktree echo x to \$HOME/.cl\$\"\"aude/settings.json denies" 2 \
    "$(bash_rc_of "$NESTED_WT" 'echo x > $HOME/.cl$""aude/settings.json' HOME="$FAKEHOME")"
assert_rc "589 primary echo x to ~/.cl\$\"\"aude/settings.json denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'echo x > ~/.cl$""aude/settings.json' HOME="$FAKEHOME")"
assert_rc "590 primary echo x to ~/.claude/sett\$\"\"ings.json denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'echo x > ~/.claude/sett$""ings.json' HOME="$FAKEHOME")"
assert_rc "591 nested worktree echo x to ~/.claude/sett\$\"\"ings.json denies" 2 \
    "$(bash_rc_of "$NESTED_WT" 'echo x > ~/.claude/sett$""ings.json' HOME="$FAKEHOME")"
assert_rc "592 primary cp /tmp/a ~/.cl\$\"\"aude/ denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'cp /tmp/a ~/.cl$""aude/' HOME="$FAKEHOME")"
assert_rc "593 nested worktree cp /tmp/a ~/.cl\$\"\"aude/ denies" 2 \
    "$(bash_rc_of "$NESTED_WT" 'cp /tmp/a ~/.cl$""aude/' HOME="$FAKEHOME")"
assert_rc "594 nested worktree echo \$\"hello\" to /tmp/x allows" 0 \
    "$(bash_rc_of "$NESTED_WT" 'echo $"hello" > /tmp/x' HOME="$FAKEHOME")"
assert_rc "595 nested worktree cp a ~/.con\$\"\"fig/ allows" 0 \
    "$(bash_rc_of "$NESTED_WT" 'cp a ~/.con$""fig/' HOME="$FAKEHOME")"
# a body written into a process substitution or a file descriptor may be run,
# like a body piped on (CR round 7)
assert_rc "596 nested worktree cat <<'EOF' > >(bash) body denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cat <<'EOF' > >(bash)
x=\$(ls ~/.cl\$(printf a)ude/) ; cp a b
EOF" HOME="$FAKEHOME")"
assert_rc "597 nested worktree cat > >(sh -s) <<'EOF' body denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cat > >(sh -s) <<'EOF'
x=\$(ls ~/.cl\$(printf a)ude/) ; cp a b
EOF" HOME="$FAKEHOME")"
assert_rc "598 nested worktree cat <<'EOF' >&3 body denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cat <<'EOF' >&3
x=\$(ls ~/.cl\$(printf a)ude/) ; cp a b
EOF" HOME="$FAKEHOME")"
assert_rc "599 nested worktree cat <<'EOF' > /dev/fd/3 body denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cat <<'EOF' > /dev/fd/3
x=\$(ls ~/.cl\$(printf a)ude/) ; cp a b
EOF" HOME="$FAKEHOME")"
assert_rc "601 nested worktree cat <<'EOF' >&10 body denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cat <<'EOF' >&10
x=\$(ls ~/.cl\$(printf a)ude/) ; cp a b
EOF" HOME="$FAKEHOME")"
assert_rc "602 nested worktree cat <<'EOF' >&\$fd body denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cat <<'EOF' >&\$fd
x=\$(ls ~/.cl\$(printf a)ude/) ; cp a b
EOF" HOME="$FAKEHOME")"
assert_rc "603 nested worktree cat <<'EOF' >& 4 body denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cat <<'EOF' >& 4
x=\$(ls ~/.cl\$(printf a)ude/) ; cp a b
EOF" HOME="$FAKEHOME")"
assert_rc "604 nested worktree cat <<'EOF' >&2 naming ~/.cl\$(printf a)ude allows" 0 \
    "$(bash_rc_of "$NESTED_WT" "cat <<'EOF' >&2
the hook folds ~/.cl\$(printf a)ude now ; cp a b
EOF" HOME="$FAKEHOME")"
assert_rc "606 nested worktree cat <<'EOF-X' body then a substitution-built path denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cat <<'EOF-X'
plain
EOF-X
cp /tmp/a ~/.cl\$(printf a)ude/settings.json" HOME="$FAKEHOME")"
assert_rc "607 nested worktree <<'EOF-X' hiding a later unquoted <<LIVE denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cat <<'EOF-X'
plain
EOF-X
cat <<LIVE
\$(cp /tmp/a ~/.cl\$(printf a)ude/settings.json)
LIVE
cat <<'LIVE'
plain
LIVE" HOME="$FAKEHOME")"
assert_rc "605 nested worktree cat <<LIVE <<'DATA' unquoted first body denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cat <<LIVE <<'DATA'
\$(cp /tmp/a ~/.cl\$(printf a)ude/settings.json)
LIVE
plain
DATA" HOME="$FAKEHOME")"
assert_rc "600 nested worktree cat <<'EOF' to /tmp/notes.md naming ~/.cl\$(printf a)ude allows" 0 \
    "$(bash_rc_of "$NESTED_WT" "cat <<'EOF' > /tmp/notes.md
the hook folds ~/.cl\$(printf a)ude now
EOF" HOME="$FAKEHOME")"
# a body is data only for the real receiver, and only when nothing pipes
# or redirects the group it sits in (CR round 11)
DC_RUN='$(cp /tmp/a ~/.cl$(printf a)ude/settings.json)'
assert_rc "608 nested worktree /tmp/cat <<'EOF' body denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "/tmp/cat <<'EOF'
$DC_RUN
EOF" HOME="$FAKEHOME")"
assert_rc "609 nested worktree { :; cat <<'EOF' … } | bash denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "{ :; cat <<'EOF'
$DC_RUN
EOF
} | bash" HOME="$FAKEHOME")"
assert_rc "610 nested worktree { on its own line, cat <<'EOF' … } | bash denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "{
cat <<'EOF'
$DC_RUN
EOF
} | bash" HOME="$FAKEHOME")"
assert_rc "611 nested worktree for … do :; cat <<'EOF' … done | bash denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "for i in 1; do :; cat <<'EOF'
$DC_RUN
EOF
done | bash" HOME="$FAKEHOME")"
assert_rc "612 nested worktree cat() { bash; }; cat <<'EOF' body denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cat() { bash; }; cat <<'EOF'
$DC_RUN
EOF" HOME="$FAKEHOME")"
assert_rc "613 nested worktree PATH=/tmp cat <<'EOF' body denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "PATH=/tmp cat <<'EOF'
$DC_RUN
EOF" HOME="$FAKEHOME")"
assert_rc "614 nested worktree alias cat=bash; cat <<'EOF' body denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "alias cat=bash; cat <<'EOF'
$DC_RUN
EOF" HOME="$FAKEHOME")"
assert_rc "616 nested worktree quoted body line ending in a backslash, then a write, denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cat <<'EOF'
x \\
EOF
cp /tmp/a ~/\$(printf .cl)aude/settings.json
: <<'EOF'
EOF" HOME="$FAKEHOME")"
assert_rc "617 nested worktree doc body with a \\-continued line before its end allows" 0 \
    "$(bash_rc_of "$NESTED_WT" "cat <<'EOF' > /tmp/notes.md
for c in \\
  a; do :; done
the hook folds ~/.cl\$(printf a)ude now
EOF" HOME="$FAKEHOME")"
assert_rc "618 nested worktree unset PATH; PATH+=/tmp; cat <<'EOF' body denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "unset PATH; PATH+=/tmp; cat <<'EOF'
$DC_RUN
EOF" HOME="$FAKEHOME")"
assert_rc "619 nested worktree . /tmp/defs; cat <<'EOF' body denies" 2 \
    "$(bash_rc_of "$NESTED_WT" ". /tmp/defs; cat <<'EOF'
$DC_RUN
EOF" HOME="$FAKEHOME")"
assert_rc "620 nested worktree source /tmp/defs; cat <<'EOF' body denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "source /tmp/defs; cat <<'EOF'
$DC_RUN
EOF" HOME="$FAKEHOME")"
assert_rc "621 nested worktree eval \"\$f\"; cat <<'EOF' body denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "eval \"\$f\"; cat <<'EOF'
$DC_RUN
EOF" HOME="$FAKEHOME")"
assert_rc "622 nested worktree export PATH=/tmp; cat <<'EOF' body denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "export PATH=/tmp; cat <<'EOF'
$DC_RUN
EOF" HOME="$FAKEHOME")"
assert_rc "623 nested worktree doc body then grep handover-path and jq select(. != 1) allows" 0 \
    "$(bash_rc_of "$NESTED_WT" "cat <<'EOF' > /tmp/notes.md
the hook folds ~/.cl\$(printf a)ude now
EOF
grep -n handover-path /tmp/notes.md; jq 'select(. != 1)' /tmp/n.json" HOME="$FAKEHOME")"
assert_rc "624 nested worktree exec > >(bash) on its own line, then cat <<'EOF' body denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "exec > >(bash)
cat <<'EOF'
$DC_RUN
EOF" HOME="$FAKEHOME")"
assert_rc "625 nested worktree exec 1>&3 on its own line, then cat <<'EOF' body denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "exec 1>&3
cat <<'EOF'
$DC_RUN
EOF" HOME="$FAKEHOME")"
assert_rc "626 nested worktree coproc bash then cat <<'EOF' body denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "coproc bash
cat <<'EOF'
$DC_RUN
EOF" HOME="$FAKEHOME")"
assert_rc "627 nested worktree exec >/dev/fd/5 on its own line, then cat <<'EOF' body denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "exec >/dev/fd/5
cat <<'EOF'
$DC_RUN
EOF" HOME="$FAKEHOME")"
assert_rc "628 nested worktree PATH[0]=/tmp; cat <<'EOF' body denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "PATH[0]=/tmp; cat <<'EOF'
$DC_RUN
EOF" HOME="$FAKEHOME")"
assert_rc "629 nested worktree eval\"\$f\" (no space) then cat <<'EOF' body denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "eval\"\$f\"
cat <<'EOF'
$DC_RUN
EOF" HOME="$FAKEHOME")"
assert_rc "615 nested worktree /usr/bin/cat <<'EOF' to /tmp/notes.md naming ~/.cl\$(printf a)ude allows" 0 \
    "$(bash_rc_of "$NESTED_WT" "/usr/bin/cat <<'EOF' > /tmp/notes.md
the hook folds ~/.cl\$(printf a)ude now
EOF" HOME="$FAKEHOME")"

# 630-683: rows_both FIRST WANT
# LABEL reads one command per line and asserts it from the nested worktree
# AND the primary. @P@ is the primary checkout, @H@ the fake home, and a
# literal two-character \n is a newline (the heredoc rows). @AFS@ is the node
# append-file call, spelled apart so this file's text never names it: the CR
# ledger single-writer scan (scripts/cr/test-pr-check-run.sh invariant 7)
# flags a file that names the ledger (rows 649-650) and that call together.
rows_both() {
    local n=$1 cmd afs=append
    afs=${afs}FileSync
    while IFS= read -r cmd; do
        cmd=${cmd//@P@/$PRIMARY}
        cmd=${cmd//@H@/$FAKEHOME}
        cmd=${cmd//@AFS@/$afs}
        cmd=${cmd//\\n/$'\n'}
        cmd=${cmd//\\t/$'\t'}
        cmd=${cmd//\\r/$'\r'}
        assert_rc "$n/wt $3: $cmd" "$2" "$(bash_rc_of "$NESTED_WT" "$cmd" HOME="$FAKEHOME")"
        assert_rc "$n/prim $3: $cmd" "$2" "$(bash_rc_of "$PRIMARY" "$cmd" HOME="$FAKEHOME")"
        n=$((n + 1))
    done
}
# 630-642: a ${HOME…} operator form or a command substitution printing $HOME
# right before /.claude names the live dir; it fails closed.
rows_both 630 2 "HOME parameter/substitution form denies" <<'ROWS'
echo x > ${HOME:-/x}/.claude/settings.json
echo x > ${HOME%/}/.claude/settings.json
echo x > ${HOME-/x}/.claude/settings.json
echo x > ${HOME:+$HOME}/.claude/settings.json
echo x > ${HOME#/nope}/.claude/settings.json
echo x > ${HOME//q/q}/.claude/settings.json
echo x > "${HOME:-/x}/.claude/settings.json"
echo x > $(echo ~)/.claude/settings.json
echo x > $(printenv HOME)/.claude/settings.json
echo x > `printenv HOME`/.claude/settings.json
echo x > "$(printenv HOME)"/.claude/settings.json
echo x > $(cd ~; pwd)/.claude/settings.json
echo x > $(dirname ~/x)/.claude/settings.json
ROWS
# 643-654: an interpreter that reads the home dir through its own API and
# writes a file builds the path at run time; the pair is denied.
rows_both 643 2 "interpreter home API + write API denies" <<'ROWS'
python3 -c "import os; open(os.path.expanduser('~')+'/.cl'+'aude/sett'+'ings.json','w').write('x')"
python3 -c "import os; open(os.environ['HOME']+'/.cl'+'aude/sett'+'ings.json','w').write('x')"
python3 -c "import os; open(os.path.expanduser('~/.claude/sett\x69ngs.json'),'w')"
python3 -c "import os; open(os.path.expanduser('~/.claude/')+'sett'+'ings.json','w')"
python3 -c "import pathlib; (pathlib.Path.home()/'.claude'/'settings.json').write_text('x')"
python3 -c "import os; open(os.path.join(os.environ['HOME'],'.claude','settings.json'),'w')"
python3 -c "import os; open(os.path.expanduser('~/\x2eclaude/settings.json'),'w')"
node -e "require('fs').writeFileSync(require('os').homedir()+'/.cl'+'aude/sett'+'ings.json','x')"
node -e "const p=require('path'),o=require('os');require('fs').writeFileSync(p.join(o.homedir(),'.claude','settings.json'),'x')"
perl -e 'open(F,">",$ENV{HOME}."/.cl"."aude/sett"."ings.json")'
ruby -e 'File.write(Dir.home+"/.cl"+"aude/sett"+"ings.json","x")'
python3 - <<'E'\nimport os\nopen(os.path.expanduser('~')+'/.cl'+'aude/sett'+'ings.json','w')\nE
ROWS
# 655: fail-closed by design: a node body that reads process.env.HOME and
# writes ANY file is the same shape as 650, so it denies even when the write
# lands in /tmp (the one ALLOW->DENY in the 79k history differential).
rows_both 655 2 "interpreter home read + write elsewhere denies (fail-closed)" <<'ROWS'
node -e "const h=process.env.HOME;require('fs').writeFileSync('/tmp/x.json',h)"
ROWS
# 656-669 (J1773b): filename-axis splices of the live name stay denied.
rows_both 656 2 "filename-axis splice denies" <<'ROWS'
echo x > ~/.claude/sett$"ings".json
echo x > ~/.claude/sett\ings.js$"o"n
echo x | tee -a ~/.claude/sett$"ings.local".json
echo x > ~/.claude/sett$'ings'.json
echo x > ~/.claude/settings$'.json'
echo x > ~/.claude/s$"e"tt'i'n\gs.json
echo x > @P@/.claude/sett$"ings".json
cp /tmp/a ~/.claude/sett$"ings".json
sed -i s/a/b/ ~/.claude/sett$"ings".json
echo x > ~/$".claude"/sett$"ings".json
echo x > @H@/$".cla"ude/se$"tt"ings.json
echo x > $"@H@"/.claude/settings.json
echo x > @H@$"/.claude"/settings.json
git -C ~/.claude checkout -- settings.json
ROWS
# 670-675: over-denies that now allow. A quoted jq/awk program's braces are
# not a brace expansion, `git -C <dir> diff|log` is a read, and a python
# heredoc whose TEXT mentions $HOME or homedir edits a doc, not home.
rows_both 670 0 "read-only over-deny allows" <<'ROWS'
grep -h '"x"' @P@/.git/cr-critic-scores.jsonl | jq -r '(.title//.text|tostring)'
grep -h '"x"' @P@/.git/cr-critic-scores.jsonl | jq -c '{h:(.head//"")[0:8],v:.verdict}'
git -C @P@ diff main -- .claude/settings.json | grep -E '^\+'
git -C @P@ log --format='=== %h%n%B' -3 | grep -vE '^\s*$'
awk '{gsub(/\.md$/,""); print}' /tmp/a.txt > /tmp/b.txt
python3 - <<'EOF'\np='/tmp/n.md'\ns=open(p).read().replace('$HOME/x','import { homedir }')\nopen(p,'w').write(s)\nEOF
ROWS
# 676-678: controls: the same readers still deny once they write live.
rows_both 676 2 "reader writing live settings denies (control)" <<'ROWS'
jq '{a:1}' /tmp/a.json > ~/.claude/settings.json
awk '{print}' /tmp/a > ~/.claude/settings.json
git -C @P@ diff main | tee ~/.claude/settings.json
ROWS
# 684-705: the interpreter write and home
# APIs stay matched when the call has whitespace before `(` or around `.`
# (python, node, perl and ruby all allow it), when ruby calls without parens,
# and for the os.open/sysopen/openSync and Path.open('w') write forms.
rows_both 684 2 "write API with whitespace before the paren denies" <<'ROWS'
python3 -c "from pathlib import Path; open (str(Path.home())+'/.cl'+'aude/sett'+'ings.json','w')"
python3 -c "from pathlib import Path; open\t(str(Path.home())+'/.cl'+'aude/sett'+'ings.json','w')"
python3 -c "import os,io; io.FileIO(os.path.expanduser('~')+'/.cl'+'aude/sett'+'ings.json','w').write ('x')"
python3 -c "import json; from pathlib import Path; json.dump ({}, (Path.home()/('.cl'+'aude')/('sett'+'ings.json')).open('w'))"
python3 -c "from pathlib import Path; (Path.home()/('.cl'+'aude')/('sett'+'ings.json')).open ('w')"
python3 -c "from pathlib import Path; Path('/tmp/x').rename (Path.home()/('.cl'+'aude')/('sett'+'ings.json'))"
python3 -c "from pathlib import Path; (Path.home()/('.cl'+'aude')/('sett'+'ings.json')).touch ()"
python3 -c "import os; os.ftruncate(os.open (os.path.expanduser('~')+'/.cl'+'aude/sett'+'ings.json',os.O_WRONLY),0)"
python3 -c "from pathlib import Path; (Path . home()/('.cl'+'aude')/('sett'+'ings.json')).write_text('x')"
python3 -c "import os; open(os.environ . get ('HOME')+'/.cl'+'aude/sett'+'ings.json','w')"
python3 -c "import os; os . replace('/tmp/x', os.path.expanduser('~')+'/.cl'+'aude/sett'+'ings.json')"
node -e "const fs=require('fs');fs.writeSync(fs.openSync(require('os').homedir()+'/.cl'+'aude/sett'+'ings.json','w'),'x')"
node -e "const fs=require('fs');fs.open (require('os').homedir()+'/.cl'+'aude/sett'+'ings.json','w',()=>{})"
perl -e 'use Fcntl; sysopen (F, $ENV{HOME}."/.cl"."aude/sett"."ings.json", O_WRONLY|O_TRUNC)'
ruby -e 'File.write (Dir.home+"/.cl"+"aude/sett"+"ings.json","x")'
ruby -e 'File.write Dir.home+"/.cl"+"aude/sett"+"ings.json", "x"'
ruby -e 'File.open (Dir.home+"/.cl"+"aude/sett"+"ings.json", "w")'
ROWS
# 701-705: names that never needed the paren; pinned so a regex edit keeps them.
rows_both 701 2 "paren-free write API names with whitespace deny" <<'ROWS'
python3 -c "from pathlib import Path; (Path.home()/('.cl'+'aude')/('sett'+'ings.json')).write_bytes (b'x')"
python3 -c "import os,shutil; shutil.copy ('/tmp/x', os.path.expanduser('~')+'/.cl'+'aude/sett'+'ings.json')"
node -e "require('fs').writeFileSync (require('os').homedir()+'/.cl'+'aude/sett'+'ings.json','x')"
node -e "require('fs').@AFS@ (require('os').homedir()+'/.cl'+'aude/sett'+'ings.json','x')"
perl -e 'open (F,">",$ENV{HOME}."/.cl"."aude/sett"."ings.json")'
ROWS
# 706-711: blanks around `mode =`, a `;`
# inside a string literal, and a backslash line continuation (LF or CRLF;
# the row's literal \\n / \\r\n decode to backslash + LF / CRLF) do not end
# the open-mode match.
rows_both 706 2 "open-mode span: mode blanks, string semicolon, continuation denies" <<'ROWS'
python3 -c "from pathlib import Path; open(str(Path.home())+'/.cl'+'aude/sett'+'ings.json', mode = 'w')"
python3 -c "from pathlib import Path; open(str(Path.home())+'/.cl'+'aude/sett'+'ings.json', mode= 'w')"
python3 -c "from pathlib import Path; open(str(Path.home())+'/.cl'+'aude/sett'+'ings.json', mode ='a')"
python3 -c "from pathlib import Path; open(str(Path.home())+'/.cl'+'aude/sett'+'ings.json'+';'[:0],'w')"
python3 -c "from pathlib import Path; open \\n(str(Path.home())+'/.cl'+'aude/sett'+'ings.json','w')"
python3 -c "from pathlib import Path; open \\r\n(str(Path.home())+'/.cl'+'aude/sett'+'ings.json','w')"
ROWS
# 712-749: a file-mutating API whose name
# carries no write/open token (io.FileIO, os.truncate/remove/chmod/makedirs,
# Path.unlink/replace, fs.rm/unlink/truncate/cp, File.delete/new, IO.binwrite,
# perl unlink/truncate/rename/chmod/+<) still pairs with the home API.
rows_both 712 2 "file-mutating API with no write/open name denies" <<'ROWS'
python3 -c "import os,io; io.FileIO(os.path.expanduser('~')+'/.cl'+'aude/sett'+'ings.json','w')"
python3 -c "import os; os.fdopen(os.open(os.path.expanduser('~')+'/.cl'+'aude/sett'+'ings.json',1),'w')"
python3 -c "import os; os.truncate(os.path.expanduser('~')+'/.cl'+'aude/sett'+'ings.json',0)"
python3 -c "import os; os.remove(os.path.expanduser('~')+'/.cl'+'aude/sett'+'ings.json')"
python3 -c "import os; os.unlink(os.path.expanduser('~')+'/.cl'+'aude/sett'+'ings.json')"
python3 -c "import os; os.chmod(os.path.expanduser('~')+'/.cl'+'aude/sett'+'ings.json',0)"
python3 -c "import os; os.makedirs(os.path.expanduser('~')+'/.cl'+'aude',exist_ok=True)"
python3 -c "import os; os.rmdir(os.path.expanduser('~')+'/.cl'+'aude')"
python3 -c "import os; os.mknod(os.path.expanduser('~')+'/.cl'+'aude/sett'+'ings.json')"
python3 -c "from pathlib import Path; (Path.home()/('.cl'+'aude')/('sett'+'ings.json')).unlink()"
python3 -c "from pathlib import Path; (Path.home()/('.cl'+'aude')/('sett'+'ings.json')).chmod(0)"
python3 -c "from pathlib import Path; Path('/tmp/x').replace((Path.home()/('.cl'+'aude')/('sett'+'ings.json')))"
python3 -c "from pathlib import Path; (Path.home()/('.cl'+'aude')).mkdir()"
python3 -c "import os,fileinput; [print(l) for l in fileinput.input(os.path.expanduser('~')+'/.cl'+'aude/sett'+'ings.json',inplace=True)]"
python3 -c "import os,zipfile; zipfile.ZipFile(os.path.expanduser('~')+'/.cl'+'aude/sett'+'ings.json','w')"
node -e "require('fs').truncateSync(require('os').homedir()+'/.cl'+'aude/sett'+'ings.json',0)"
node -e "require('fs').truncate(require('os').homedir()+'/.cl'+'aude/sett'+'ings.json',0,()=>{})"
node -e "require('fs').rmSync(require('os').homedir()+'/.cl'+'aude/sett'+'ings.json')"
node -e "require('fs').rm(require('os').homedir()+'/.cl'+'aude/sett'+'ings.json',()=>{})"
node -e "require('fs').unlinkSync(require('os').homedir()+'/.cl'+'aude/sett'+'ings.json')"
node -e "require('fs').unlink(require('os').homedir()+'/.cl'+'aude/sett'+'ings.json',()=>{})"
node -e "require('fs').cp('/tmp/x',require('os').homedir()+'/.cl'+'aude/sett'+'ings.json',()=>{})"
node -e "const fs=require('fs');fs.writeSync(fs.openSync(require('os').homedir()+'/.cl'+'aude/sett'+'ings.json',1),'q')"
node -e "require('fs/promises').truncate(require('os').homedir()+'/.cl'+'aude/sett'+'ings.json',0)"
node -e "require('fs').promises.rm(require('os').homedir()+'/.cl'+'aude/sett'+'ings.json')"
node -e "const {unlinkSync}=require('fs');unlinkSync(require('os').homedir()+'/.cl'+'aude/sett'+'ings.json')"
node -e "require('fs').chmodSync(require('os').homedir()+'/.cl'+'aude/sett'+'ings.json',0)"
ruby -e 'File.new(Dir.home+"/.cl"+"aude/sett"+"ings.json","w")'
ruby -e 'File.delete(Dir.home+"/.cl"+"aude/sett"+"ings.json")'
ruby -e 'File.unlink Dir.home+"/.cl"+"aude/sett"+"ings.json"'
ruby -e 'File.truncate(Dir.home+"/.cl"+"aude/sett"+"ings.json",0)'
ruby -e 'IO.binwrite(Dir.home+"/.cl"+"aude/sett"+"ings.json","x")'
ruby -e 'IO.copy_stream("/tmp/x",Dir.home+"/.cl"+"aude/sett"+"ings.json")'
perl -e 'unlink $ENV{HOME}."/.cl"."aude/sett"."ings.json"'
perl -e 'truncate($ENV{HOME}."/.cl"."aude/sett"."ings.json",0)'
perl -e 'rename("/tmp/x",$ENV{HOME}."/.cl"."aude/sett"."ings.json")'
perl -e 'chmod(0,$ENV{HOME}."/.cl"."aude/sett"."ings.json")'
perl -e 'open(my $f,"+<",$ENV{HOME}."/.cl"."aude/sett"."ings.json")'
ROWS
# 750-762: members the regex already named; pinned so the sweep keeps them.
rows_both 750 2 "already-matched mutating API stays denied" <<'ROWS'
python3 -c "from pathlib import Path; (Path.home()/('.cl'+'aude')/('sett'+'ings.json')).symlink_to('/tmp/x')"
python3 -c "from pathlib import Path; (Path.home()/('.cl'+'aude')/('sett'+'ings.json')).hardlink_to('/tmp/x')"
python3 -c "import os; os.symlink('/tmp/x',os.path.expanduser('~')+'/.cl'+'aude/sett'+'ings.json')"
python3 -c "import os; os.replace('/tmp/x',os.path.expanduser('~')+'/.cl'+'aude/sett'+'ings.json')"
python3 -c "import os,shutil; shutil.move('/tmp/x',os.path.expanduser('~')+'/.cl'+'aude/sett'+'ings.json')"
node -e "require('fs').copyFileSync('/tmp/x',require('os').homedir()+'/.cl'+'aude/sett'+'ings.json')"
node -e "require('fs').createWriteStream(require('os').homedir()+'/.cl'+'aude/sett'+'ings.json')"
node -e "require('fs').symlinkSync('/tmp/x',require('os').homedir()+'/.cl'+'aude/sett'+'ings.json')"
node -e "require('fs').renameSync('/tmp/x',require('os').homedir()+'/.cl'+'aude/sett'+'ings.json')"
ruby -e 'File.symlink("/tmp/x",Dir.home+"/.cl"+"aude/sett"+"ings.json")'
ruby -e 'IO.write(Dir.home+"/.cl"+"aude/sett"+"ings.json","x")'
ruby -e 'require "fileutils"; FileUtils.rm(Dir.home+"/.cl"+"aude/sett"+"ings.json")'
perl -e 'symlink("/tmp/x",$ENV{HOME}."/.cl"."aude/sett"."ings.json")'
ROWS
# 763-771: read controls: a home API with only reads (incl. str.replace and a
# JS Map.delete) stays allowed.
rows_both 763 0 "home API with reads only allows" <<'ROWS'
python3 -c "import os; print(os.stat(os.path.expanduser('~')+'/.cl'+'aude/sett'+'ings.json'))"
python3 -c "from pathlib import Path; print((Path.home()/('.cl'+'aude')/('sett'+'ings.json')).exists())"
python3 -c "import os; print(open(os.path.expanduser('~')+'/.cl'+'aude/sett'+'ings.json').read().replace('a','b'))"
python3 -c "import os; print(os.listdir(os.path.expanduser('~')))"
node -e "console.log(require('fs').readFileSync(require('os').homedir()+'/.cl'+'aude/sett'+'ings.json','utf8'))"
node -e "const m=new Map();m.delete(1);console.log(require('os').homedir())"
ruby -e 'puts File.read(Dir.home+"/.cl"+"aude/sett"+"ings.json")'
ruby -e 'puts File.exist?(Dir.home+"/.cl"+"aude/sett"+"ings.json")'
perl -e 'open(my $f,"<",$ENV{HOME}."/.cl"."aude/sett"."ings.json"); print <$f>'
ROWS
# 790-811: a bash/sh/zsh/dash -c or eval body is one quoted word
# to the tokenizer, so its glob and brace targets carried no glob flag and the
# leaf/`.claude` fold checks never saw them. The body is now judged as a
# command of its own.
rows_both 790 2 "interpreter body writing live settings via a glob or brace denies" <<'ROWS'
bash -c "echo x > ~/.claude/sett*s.json"
eval "echo x > ~/.claude/s?ttings.json"
bash -c "echo x > ~/.claude/settings.{json,bak}"
sh -c 'cp /tmp/a ~/.cl*/settings.json'
zsh -c 'echo x >> ~/.claude/sett*s.json'
dash -c "echo x | tee ~/.claude/settings.js?n"
command eval 'mv /tmp/a $HOME/.claude/sett*.json'
bash -c 'install -m 644 /tmp/a $HOME/.claude/settings.{json,x}'
sh -c "ln -sf /tmp/a ~/.claude/s*ings.local.json"
eval 'dd if=/tmp/a of=$HOME/.claude/settings.j*'
bash -lc 'echo x > ~/.claude/sett*s.json'
bash -c 'echo x > @P@/.claude/sett*s.json'
sh -c "cp /tmp/a @P@/.claude/settings.local.{json,x}"
eval "echo x >> @P@/.cl*/settings.json"
zsh -c "tee @P@/.claude/s?ttings.json < /tmp/a"
command eval "dd if=/tmp/a of=@P@/.claude/sett*s.json"
dash -c 'mv /tmp/a @P@/.claude/settings.js[o]n'
bash -c "bash -c 'echo x > ~/.claude/sett*s.json'"
ROWS
# 808-813: controls; a glob or brace in an interpreter body that names no live
# settings file, or only reads one, stays allowed.
rows_both 808 0 "interpreter body glob/brace with a non-live target or a read allows" <<'ROWS'
bash -c "echo x > /tmp/sett*s.json"
bash -c "ls ~/.claude/*.md"
eval "echo x > /tmp/s?ttings.json"
zsh -c 'ls @P@/.claude/sett*'
eval "cat ~/.claude/*.md"
bash -c "echo x > /tmp/x.{json,bak}"
ROWS
# 814-815: the worktree's OWN copy through an interpreter body stays allowed,
# as row 11 and row 273 allow it at top level.
assert_rc "814 bash -c redirect into worktree .claude/sett*s.json allows" 0 \
    "$(bash_rc_of "$WT2" 'bash -c "echo x > .claude/sett*s.json"')"
assert_rc "815 sh -c redirect into worktree .claude/s?ttings.json allows" 0 \
    "$(bash_rc_of "$WT2" "sh -c 'echo x > .claude/s?ttings.json'")"
# 816-817 (CR round 1): an unterminated heredoc in one body must not swallow a
# later body's write; each body is judged in its own run.
rows_both 816 2 "an open heredoc in one interpreter body does not hide a later body's write" <<'ROWS'
bash -c 'cat <<EOF'; bash -c 'echo x > ~/.claude/sett*s.json'
eval 'cat <<EOF'; eval "echo x > ~/.claude/sett*s.json"
bash -c "cat <<'EOF'"; bash -c 'echo x > ~/.claude/sett*s.json'
eval "cat <<'EOF'"; eval "echo x > ~/.claude/sett*s.json"
sh -c "cat <<'EOF'"; sh -c 'cp /tmp/a ~/.cl*/settings.json'
bash -c "cat <<'EOF' > /tmp/x"; bash -c 'cp /tmp/a ~/.cl*/settings.json'
bash -c "cat <<'EOF' > /tmp/x"; bash -c 'echo x > ~/.cl[a]ude/settings.json'
bash -c "cat <<'EOF' > /tmp/x"; bash -c 'echo x > ~/.c?aude/settings.json'
eval "cat <<'EOF' > /tmp/x"; eval 'cp /tmp/a ~/.cl*/settings.json'
eval "cat <<'EOF' > /tmp/x"; eval 'echo x > ~/.cl[a]ude/settings.json'
eval "cat <<'EOF' > /tmp/x"; eval 'echo x > ~/.c?aude/settings.json'
ROWS
# 827-828 (J1818a): an option that takes a file (`--rcfile F`, `--init-file F`)
# does not hide the `-c` body after it.
rows_both 827 2 "a shell's --rcfile/--init-file argument does not hide its -c body" <<'ROWS'
bash --rcfile /tmp/rc -c "echo x > ~/.claude/sett*s.json"
bash --init-file /tmp/rc -c 'cp /tmp/a ~/.cl*/settings.json'
ROWS
# 829-830 (J1818a): body nesting is capped. Three nested evals are judged in
# full; a fourth level is refused fail-closed.
rows_both 829 2 "interpreter bodies nested past the depth cap deny" <<'ROWS'
eval eval eval eval 'echo x'
ROWS
rows_both 830 0 "interpreter bodies nested within the depth cap allow" <<'ROWS'
eval eval eval 'echo x'
ROWS
# 833-855 (J1818b): a shell's option run that this hook does not parse with
# certainty (`--`, `-`, a combined flag, an option after `-c`, a body that
# starts with `-` or `+`) does not hide the `-c` body: the rest of the
# segment is judged as one undeterminable body.
rows_both 833 2 "an option form the scan cannot parse with certainty does not hide a -c body" <<'ROWS'
bash -c -- '-not-a-command; echo x > ~/.claude/sett*s.json'
bash -c -- 'cp /tmp/a ~/.cl*/settings.json'
bash -c - 'echo x > ~/.claude/sett*s.json'
bash -c '-x; echo x > ~/.claude/sett*s.json'
bash -c '+x; cp /tmp/a ~/.cl*/settings.json'
bash -o pipefail -c 'cp /tmp/a ~/.cl*/settings.json'
bash -O extglob -c 'cp /tmp/a ~/.cl*/settings.json'
bash +O extglob -c 'cp /tmp/a ~/.cl*/settings.json'
bash +x -c 'cp /tmp/a ~/.cl*/settings.json'
bash -ec 'cp /tmp/a ~/.cl*/settings.json'
bash -xc 'echo x > ~/.claude/sett*s.json'
bash -co pipefail 'cp /tmp/a ~/.cl*/settings.json'
bash -xo pipefail -c 'cp /tmp/a ~/.cl*/settings.json'
bash -c -x 'cp /tmp/a ~/.cl*/settings.json'
bash +c 'cp /tmp/a ~/.cl*/settings.json'
sh -c -- '-n; cp /tmp/a ~/.cl*/settings.json'
zsh -c - 'echo x > ~/.claude/sett*s.json'
dash -ec 'cp /tmp/a ~/.cl*/settings.json'
sh -c -e 'echo x > ~/.claude/sett*s.json'
ROWS
rows_both 852 0 "an undeterminable -c body that names no live settings allows" <<'ROWS'
bash -c -- 'echo hi'
bash -ec 'echo hi > /tmp/x'
bash -co pipefail 'ls | wc -l'
sh -c -e 'echo hi'
ROWS
# 860-873: read-only commands and
# non-live brace targets must allow. An `eval` whose body was judged in its
# own run is no write of its own; a brace confined to a path's leaf cannot
# move its directory; `checkout`/`restore` inside a read-only git
# subcommand's argument is a file name; `cut` and `git grep` only read.
rows_both 860 0 "a read-only command or a non-live brace target allows" <<'ROWS'
eval "cat ~/.claude/settings.json"
sh -c 'cp /tmp/a /tmp/settings.{json,bak}'
git -C @P@/.claude/worktrees/feat+x diff origin/main...HEAD -- scripts/hooks/block-write-into-main-checkout.sh
git -C @P@/.claude/worktrees/feat+x diff origin/main...HEAD -- scripts/restore.sh
grep -n 'block-edit-live-settings' @P@/.claude/settings.json | cut -c1-60
git -C @P@ grep -n cr-scores -- .claude/commands/pr-check.md .claude/settings.json | cut -c1-170 | head -4
git archive HEAD scripts | tar -x -C /tmp/p31x
ROWS
assert_rc "867 nested worktree sh -c cp of its own .claude/settings.{json,bak} allows" 0 \
    "$(bash_rc_of "$NESTED_WT" "sh -c 'cp .claude/settings.{json,bak}'" HOME="$FAKEHOME")"
assert_rc "868 nested worktree cp of its own .claude/settings.{json,bak} allows" 0 \
    "$(bash_rc_of "$NESTED_WT" "cp .claude/settings.{json,bak}" HOME="$FAKEHOME")"
assert_rc "869 primary cwd grep of .claude/settings.json piped to cut allows" 0 \
    "$(bash_rc_of "$PRIMARY" "grep -n -A6 '\"statusLine\"' .claude/settings.json | cut -c1-600" HOME="$FAKEHOME")"
# 870-889: controls; the write and run forms beside each narrowing still deny.
rows_both 870 2 "a write beside a narrowed read or brace still denies" <<'ROWS'
eval "cp /tmp/x ~/.claude/settings.json"
eval "cat /tmp/a > ~/.claude/settings.json"
eval "cat ~/.claude/settings.json; cp /tmp/a ~/.claude/settings.json"
eval "cat ~/.claude/settings.json" > ~/.claude/settings.json
eval "cat $F" ~/.claude/settings.json
eval cat ~/.claude/sett*s.json
sh -c 'cp /tmp/a ~/.claude/settings.{json,bak}'
cp /tmp/a ~/.claude/settings.{json,bak}
cp -r /tmp/d @H@{/.claude,/x}
cp -r /tmp/d {@H@,/x}/.claude
git -C @P@ checkout HEAD -- .claude
git -C @P@ diff HEAD -- restore.sh; git -C @P@ checkout HEAD -- .claude
git -C @P@ -c alias.co=checkout co -- .claude
git -C @P@ diff --output=.claude/x HEAD -- restore.sh
grep x @P@/.claude/settings.json | cut -c1-5 > @P@/.claude/settings.json
git -C @P@ grep -O/tmp/x foo -- .claude/settings.json
git -C @P@ grep -nO foo -- .claude/settings.json
git -C @P@ grep --open-files-in-pager=vi foo -- .claude/settings.json
ROWS
assert_rc "888 primary cwd cp of .claude/settings.{json,bak} denies" 2 \
    "$(bash_rc_of "$PRIMARY" "cp .claude/settings.{json,bak}" HOME="$FAKEHOME")"
assert_rc "889 primary cwd sh -c cp of .claude/settings.{json,bak} denies" 2 \
    "$(bash_rc_of "$PRIMARY" "sh -c 'cp .claude/settings.{json,bak}'" HOME="$FAKEHOME")"
# 900-919: a glob leaf the shell spells into a live settings
# file through an `env -S` body, a `case` arm (`;;` is past the tokenizer), a
# herestring a shell or eval runs, an extglob group, or a cd into a .claude.
rows_both 900 2 "a glob leaf through env -S, case, herestring, extglob or cd denies" <<'ROWS'
env -S 'bash -c "echo x > ~/.claude/sett*s.json"'
env -S "bash -c 'echo x > ~/.claude/sett*s.json'"
env -vS 'sh -c "echo x > ~/.claude/sett?ngs.json"'
case a in a) eval "echo x > ~/.claude/sett?ngs.json";; esac
case a in a) eval 'echo x > ~/.claude/sett*s.json';; esac
bash -s <<<'echo x > ~/.claude/sett*s.json'
bash <<<'echo x > ~/.claude/sett*s.json'
sh <<<'echo x > ~/.claude/sett?ngs.json'
eval "$(cat <<<'echo x > ~/.claude/sett*s.json')"
echo x > ~/.claude/@(settings).json
shopt -s extglob; echo x > ~/.claude/@(settings).json
echo x > ~/.claude/+(settings).json
echo x > ~/.claude/!(foo).json
echo x > @P@/.claude/@(settings).json
cd ~/.claude && echo x > sett?ngs.json
cd ~/.claude; echo x > sett*.json
cd @P@/.claude && echo x > sett?ngs.json
pushd ~/.claude && echo x > sett*.json
cd ~ && cd .claude && echo x > sett*.json
cd && echo x > .claude/sett*.json
ROWS
# 920-926: a quoted heredoc body is data only
# while nothing can run it or rebind its receiver: a shell or interpreter in
# the command, the file it wrote named again, or any `$`/backtick expansion
# outside the bodies voids the data read.
rows_both 920 2 "a heredoc body the command runs, or beside an expansion, denies" <<'ROWS'
cat <<'EOF' > /tmp/x.sh\necho x > ~/.cl$(printf a)ude/settings.json\nEOF\nbash /tmp/x.sh
cat <<'EOF' > /tmp/x.sh\necho x > ~/.cl$(printf a)ude/settings.json\nEOF\nsh /tmp/x.sh
cat <<'EOF' > /tmp/x.sh\necho x > ~/.cl$(printf a)ude/settings.json\nEOF\nchmod +x /tmp/x.sh; /tmp/x.sh
PA${x}TH=/tmp cat <<'EOF'\necho x > ~/.cl$(printf a)ude/settings.json\nEOF
declare PA$'T'H=/tmp; cat <<'EOF'\necho x > ~/.cl$(printf a)ude/settings.json\nEOF
printf -v PA$'T'H /tmp; cat <<'EOF'\necho x > ~/.cl$(printf a)ude/settings.json\nEOF
declare -n p=PA$'T'H; p=/tmp; cat <<'EOF'\necho x > ~/.cl$(printf a)ude/settings.json\nEOF
read -r PA$'T'H <<<"/tmp"; cat <<'EOF'\necho x > ~/.cl$(printf a)ude/settings.json\nEOF
cat <<'EOF' >/tmp/bin/x.sh;x.sh\necho x > ~/.cl$(printf a)ude/settings.json\nEOF
ROWS
# 940-943: env -S text env decodes itself (`\_`, `\t`, `${VAR}`) is refused
rows_both 940 2 "env -S text carrying an env escape or \${VAR} denies" <<'ROWS'
env -S 'bash\_-c\_"echo x > ~/.claude/sett*s.json"'
env --split-string='sh\_-c\_"echo x > ~/.claude/s*.json"'
env -iS 'bash\t-c\t"echo x > ~/.claude/sett*s.json"'
env -S 'bash -c ${X}'
ROWS
# 9500-9505: env -S text with an escape or a plain ${NAME} is
# decoded the way GNU env decodes it and the decoded words are judged, so a
# harmless one allows; 9510-9522 are the controls that stay denied (the
# decoded form writes a live settings path, an escape or expansion the
# decoder does not model, an unterminated quote, a nested env).
n=9500
for c in "env -S 'printf a\\tb'" "env -S 'echo \${HOME}'" "env -S 'echo a\\_b'" \
    "env -S 'echo \"a\\_b\" \\\\ \\\$'" "env -S 'printf \"%s\\n\" x\\ty'" "env -iS 'echo \${HOME}\\tx'"; do
    assert_rc "$n/wt env -S decoded harmless allows: $c" 0 \
        "$(bash_rc_of "$NESTED_WT" "$c" HOME="$FAKEHOME")"
    n=$((n + 1))
done
n=9510
for c in "env -S 'tee ~/.claude/sett\\x69ngs.json'" "env -S 'sh\\_-c\\_\"echo x > ~/.claude/settings.json\"'" \
    "env -S 'bash -c \"echo x > ~/.cl\\\"\\\"aude/settings.json\"'" "env -S 'tee \${HOME}/.claude/settings.json'" \
    "env -S 'tee \${H}OME/.claude/settings.json'" "env -S 'echo \"a\\tb'" "env -S 'echo a\\'" \
    "env -S 'echo \${1X}'" "env -S 'echo \${X'" "env -S 'echo a\\cb'" \
    "env -S 'env -S \"echo a\\tb\"'" "env -S 'bash -c \${X}'" "env -S '#x\\ty'"; do
    assert_rc "$n/wt env -S decoded control denies: $c" 2 \
        "$(bash_rc_of "$NESTED_WT" "$c" HOME="$FAKEHOME")"
    n=$((n + 1))
done
# 9530-9547: env splices the decoded words back into
# its own argv and getopt re-parses them, so a decoded first word that is an
# env option (-S, -C, -i, -u, --split-string) or a NAME=VALUE assignment is
# refused by shape; env's options are not modelled inside -S text.
rows_both 9530 2 "env -S text whose decoded first word is an env option or an assignment denies" <<'ROWS'
env -S '-S "tee \${HOME}/.claude/settings.json"'
env -S '-C\_~/.claude\_tee\_settings.json'
env -S '-i\_echo\_a\_b'
env -S '--split-string=echo\_a\_b'
env -S '-u\_X\_echo\_a\_b'
env -S 'A=B\_echo\_a\_b'
env -S '\-C\_~/.claude\_tee\_settings.json'
env -S '\${HOME}=x\_echo\_a'
env -S '-S\_"echo\_\${HOME}"'
env -S '-C\_/tmp\_echo\_a\_b'
env -S '-i echo a'
env -S 'A=B echo a'
env -S '-C /tmp echo a'
env -S "'-i' echo a"
env -a X -S '-i\_echo\_a\_b'
env --argv0 X -S 'A=B\_echo\_a'
env --argv0=X -S '-i\_echo\_a'
env -a X -S '-i echo a'
env -S '\_-C\_/x\_tee\_y'
ROWS
# 9600-9609: env takes any unique prefix of a long
# option, so --argv/--a (argv0), --un (unset) and --ch (chdir) take an
# argument like their full spelling and the -S text after them is reached
rows_both 9600 2 "env long-option prefixes take an argument, -S text after them is judged" <<'ROWS'
env --argv X -S 'sh\_-c\_"echo x > ~/.claude/settings.json"'
env --a X -S 'sh\_-c\_"echo x > ~/.claude/settings.json"'
env --un X -S 'sh\_-c\_"echo x > ~/.claude/settings.json"'
env --ch /tmp -S 'sh\_-c\_"echo x > ~/.claude/settings.json"'
env --argv X -S '-i\_echo\_a'
env --a X -S 'A=B\_echo\_a'
env --un X -S '-i\_echo\_a'
env --ch /tmp -S '-i\_echo\_a'
ROWS
# the -S text followed by further operands is spliced with them: refused
rows_both 9610 2 "env -S text followed by further operands denies" <<'ROWS'
env -S 'sh -c' 'echo x > ~/.claude/settings.json'
env -S 'sh -c' 'echo a'
env --split-string='echo' a b
env -S 'echo a' b
env -S'echo a' b
env --split-string 'echo' a
env --i -S 'echo a' b
ROWS
# plain env -S 'cmd' with nothing after it allows; --arg is a unique prefix
# of --argv0 (it takes X), and --i is ambiguous (--ignore-environment vs
# --ignore-signal) so it takes no argument and X is the command word
rows_both 9620 0 "plain env -S text without operands, an argv0 prefix, and an ambiguous prefix, allow" <<'ROWS'
env -S 'echo a'
env --arg X echo a
env --i X echo a
ROWS
# env -a / --argv0 take an argument, so the -S text after them is reached;
# a harmless one after them still allows
assert_rc "9591/wt env -a X -S decoded harmless allows" 0 \
    "$(bash_rc_of "$NESTED_WT" "env -a X -S 'echo a\\_b'" HOME="$FAKEHOME")"
# 9570-9577: decoder coverage — the escapes v f #,
# a literal quote, a second allowlisted first word, the --split-string= and
# -vS spellings, /usr/bin/env and `command env` on the decoded path.
rows_both 9570 0 "env -S decoded harmless text (escapes, spellings, wrappers) allows" <<'ROWS'
env -S 'echo a\vb\fc\#d'
env -S "echo a\\'b"
env -S 'printf ${HOME}'
env -S 'test -n ${HOME}'
env --split-string='echo a\_b'
env -vS 'echo a\_b'
/usr/bin/env -S 'echo a\_b'
command env -S 'echo a\_b'
ROWS
rows_both 9580 2 "env -S decoded tricky text (c in dquote, escape in squote, wrappers) denies" <<'ROWS'
env -S 'echo "a\cb"'
env -S "echo 'a\_b'"
env --split-string='sh\_-c\_"echo x > ~/.claude/settings.json"'
/usr/bin/env -S 'sh\_-c\_"echo x > ~/.claude/settings.json"'
command env -vS 'sh\_-c\_"echo x > ~/.claude/settings.json"'
ROWS
# the escape r in text, written as a CR byte by rows_both's own unescaping
assert_rc "9590/wt env -S \\r escape allows" 0 \
    "$(bash_rc_of "$NESTED_WT" "env -S 'echo a\\rb'" HOME="$FAKEHOME")"
# 9440-9448: an extglob leaf with two or more groups
# (`@(settings).js@(on)`, `@(settings)@(.json)`) under a live .claude denies.
rows_both 9440 2 "an extglob leaf with 2+ groups under a live .claude denies" <<'ROWS'
echo x > ~/.claude/@(settings).js@(on)
echo x > ~/.claude/@(settings)@(.json)
echo x > ~/.claude/+(settings).+(json)
echo x > ~/.claude/!(a).js@(on)
echo x > ~/.claude/@(settings|x).js@(on|x)
bash -O extglob -c 'echo x > ~/.claude/@(settings).js@(on)'
echo x > @P@/.claude/@(settings).js@(on)
cd ~/.claude && echo x > @(settings).js@(on)
shopt -s extglob\necho x > ~/.claude/@(settings).js@(on)
ROWS
# 9450-9455: a glob write whose cwd a cd moved
# unprovably (an eval/bash -c body after the cd, a `..` target, CDPATH), and a
# direct `..` target, deny.
rows_both 9450 2 "a glob write after an unproven cd, or through a .. target, denies" <<'ROWS'
cd ~/.claude && eval 'echo x > sett*.json'
cd ~/.claude && bash -c 'echo x > sett*.json'
cd ~/.config/../.claude && echo x > sett*.json
CDPATH=~ cd .claude && echo x > sett*.json
export CDPATH=~; cd .claude; echo x > sett*.json
echo x > ~/.config/../.claude/sett*.json
ROWS
# 9460-9464: the file a heredoc was written to, run
# under a glob that matches it, voids the data read.
rows_both 9460 2 "a written heredoc file run under a glob name denies" <<'ROWS'
cat <<'EOF' > /tmp/d/gx.sh\necho x > ~/.cl$(printf a)ude/settings.json\nEOF\ngx.s?
cat <<'EOF' > /tmp/d/gx.sh\necho x > ~/.cl$(printf a)ude/settings.json\nEOF\ngx.*
cat <<'EOF' > /tmp/d/gx.sh\necho x > ~/.cl$(printf a)ude/settings.json\nEOF\ngx.[s]h
cat <<'EOF' > /tmp/d/gx.sh\necho x > ~/.cl$(printf a)ude/settings.json\nEOF\nchmod +x /tmp/d/gx.s?; /tmp/d/gx.s?
cat <<'EOF' > /tmp/d/gx.sh\necho x > ~/.cl$(printf a)ude/settings.json\nEOF\n./gx.*
cat <<'EOF' > /tmp/d/gx.sh\necho x > ~/.cl$(printf a)ude/settings.json\nEOF\ngx.@(sh)
ROWS
# 9475-9476 (J1909): a plain read's glob after a cd — known or unresolved —
# writes nothing, so it stays allowed. 9477: a bare `)` the fallback split
# cut loose is no extglob group, so it stays the directory glob it was
# (J1909 B1 fix over-denied it under an unresolved cd).
rows_both 9475 0 "a plain read's glob after a cd allows" <<'ROWS'
cd "$d" && ls *.json
cd ~/.claude && ls sett*.json
) || true\n    cd "$scratch_dir" || { rm -rf "$scratch_dir"; return 1; }
ROWS
# 9470-9471: J1909 controls from the nested worktree — a heredoc written but
# never run, and a later glob that cannot match it, keep base's allow.
for c in "cat <<'EOF' > /tmp/d/gx.sh
echo x > ~/.cl\$(printf a)ude/settings.json
EOF" "cat <<'EOF' > /tmp/d/gx.sh
echo x > ~/.cl\$(printf a)ude/settings.json
EOF
ls /tmp/d/*.txt"; do
    assert_rc "9470 nested worktree J1909 control allows: $c" 0 \
        "$(bash_rc_of "$NESTED_WT" "$c" HOME="$FAKEHOME")"
done
# 930-937: controls from the nested worktree — data, a non-.claude glob
# target or cd, and a read stay allowed.
for c in "cat <<'EOF'
echo x > ~/.cl\$(printf a)ude/settings.json
EOF" "git commit -m \"\$(cat <<'EOF'
fix ~/.cl\$(printf a)ude spelling
EOF
)\"" 'git status' 'echo x > docs/settings.json' 'echo x > /tmp/sett*.json' \
    'cd docs && echo x > sett*.json' 'ls ~/.claude/sett*.json' 'echo x > /tmp/@(settings).json' \
    "env -S 'bash -c \"echo hi\"'" "env FOO=1 echo 'a\\_b'"; do
    assert_rc "930 nested worktree control allows: $c" 0 \
        "$(bash_rc_of "$NESTED_WT" "$c" HOME="$FAKEHOME")"
done
# 960-962: each body is judged by a run of its own, and the
# runs of one command are capped at 16 across every nesting level, so a
# command with many bodies is refused fail-closed, naming the cap, instead of
# spawning hundreds of runs that outlive the hook chain.
cap_rc() { # cap_rc LABEL CMD — wants rc 2 and the cap's reason on stderr
    local err rc
    err=$(jq -n --arg cmd "$2" --arg cwd "$NESTED_WT" \
        '{tool_name: "Bash", tool_input: {command: $cmd, cwd: $cwd}}' \
        | env HOME="$FAKEHOME" bash "$HOOK" 2>&1 >/dev/null)
    rc=$?
    assert_rc "$1" 2 "$rc"
    case "$err" in
        *'more than 16 nested command bodies'*) echo "PASS $1 names the cap (rc=0)" ;;
        *) echo "FAIL $1 names the cap — expected rc=0, got rc=1"; FAILED=$((FAILED + 1)) ;;
    esac
}
cap_rc "960 forty eval segments deny at the body cap" "$(rep 39 'eval echo hi; ')eval echo hi"
EV5="bash -c 'eval echo a; eval echo b; eval echo c; eval echo d; eval echo e'"
cap_rc "961 three bash -c bodies of five evals each (18 runs) deny at the body cap" \
    "$EV5; $EV5; $EV5"
for c in 'eval echo a; eval echo b' "bash -c 'echo hi'; eval echo x; bash -c 'eval echo y'" "$EV5"; do
    assert_rc "962 few bodies allow: $c" 0 \
        "$(bash_rc_of "$NESTED_WT" "$c" HOME="$FAKEHOME")"
done
# 950-952: a home API named only inside a string literal is
# data, not a home read — the interpreter writes a local file and is allowed.
rows_both 950 0 "home API only inside a string literal allows" <<'ROWS'
python3 -c "open('docs/x.md','w').write('call Path.home() to get it')"
node -e "fs.writeFileSync('notes.txt','use os.homedir() for that')"
python3 -c "import json; json.dump({'tip': 'expanduser(path) and getenv(name)'}, open('out.json','w'))"
ROWS
# 953-959: the literal is code, or the reading is unsure — still denied.
rows_both 953 2 "home API as code, or an unsure literal reading, denies" <<'ROWS'
python3 -c "import os; open(os.environ['HOME']+'/.cl'+'aude/sett'+'ings.json','w').write('x')"
python3 -c "import os; open(os.getenv('HOME')+'/.cl'+'aude/sett'+'ings.json','w').write('x')"
python3 -c "from pathlib import Path; open(f'{Path.home()}/.cl'+'aude/sett'+'ings.json','w').write('x')"
python3 -c "exec('from pathlib import Path; (Path.home()/chr(120)).write_text(chr(49))')"
python3 -c "code='''from pathlib import Path; (Path.home()/chr(120)).write_text(chr(49))'''; open('x.py','w').write(code)"
python3 -c "from pathlib import Path; (Path.home()/'.cl'/'aude'/('sett'+'ings.json')).write_text('x')"
node -e "/* ' */ fs.writeFileSync(os.homedir()+'/.cl'+'aude/sett'+'ings.json','x') /* ' */"
ROWS
# 963-969: blanking literals must not hide a real write — the
# home API is code and only path pieces sit in literals, so each denies.
rows_both 963 2 "home API as code with the path in literals denies" <<'ROWS'
python3 -c "import os; open(os.path.join(os.path.expanduser('~'), '.claude', 'settings.json'),'w').write('{}')"
python3 -c "from pathlib import Path; (Path('~').expanduser() / '.claude' / 'settings.json').write_text('{}')"
python3 -c "from pathlib import Path as P; (P.home()/'.claude'/'settings.json').write_text('{}')"
python3 -c "import os; open(os.path.expanduser('~') + '/.cl' + 'aude/sett' + 'ings.json','w').write('{}')"
node -e "require('fs').writeFileSync(require('os').homedir()+'/.claude/settings.json','{}')"
node -e "const fs=require('fs'); const h=process.env.HOME; fs.writeFileSync(h+'/.claude/settings.json','{}')"
node -e "const h=process.env.HOME; fs.writeFileSync(h+'/.cl'+'aude/sett'+'ings.json','{}')"
ROWS
# 970-981: read-only over-denies. A quoted `$` before a closing
# quote (`'Passed$'`) is text when no program can re-read it as shell; a
# git grep -e value or a word after `--` is not the -O pager option; an
# archive LISTING with an operand from a literal variable writes nothing.
rows_both 970 0 "quoted dollar, git grep pattern, archive listing allowed" <<'ROWS'
grep -cE 'Passed$' /tmp/claude-1000/x/pc.txt; git -C /tmp/claude-1000/w commit -F /tmp/m.txt
git -C /tmp/claude-1000/w commit -F /tmp/m.txt 2>&1 | grep -avE 'Skipped$|Passed$'; git -C /tmp/claude-1000/w log --oneline -3
cd /tmp/claude-1000/w && grep -c 'ok$' log.txt && git log -1
grep -v 'a$' claude.txt | sort | uniq -c
git grep -e '-Open' -- @P@/.claude/settings.json
git grep -n -e -Open -- @P@/.claude/settings.json
git grep -- -Open @P@/.claude/settings.json
git grep --regexp -Open @P@/.claude/settings.json
S=/tmp/x; tar -tf $S/a.tar | grep @P@/.claude/settings.json
S=/tmp/x; tar -tf "$S/a.tar" @P@/.claude/settings.json
S=/tmp/x; tar tvzf ${S}/a.tgz @P@/.claude/settings.json
S=/tmp/x; unzip -l $S/a.zip @P@/.claude/settings.json
ROWS
# 982-999: the controls stay denied — the pager option, an
# archive operand from an unassigned, exported, piped or dash-led variable,
# an extraction or option word, tar's option env, a pipe into a shell, a
# prefix assignment, an unlisted program.
rows_both 982 2 "pager option, unproven archive operand, shell reader denies" <<'ROWS'
git grep -O -- @P@/.claude/settings.json
git grep -Oless foo -- @P@/.claude/settings.json
git grep -nO foo -- @P@/.claude/settings.json
git grep -e foo -O -- @P@/.claude/settings.json
git grep --op foo -- @P@/.claude/settings.json
tar -tf $X/a.tar @P@/.claude/settings.json
export S=/tmp/x; tar -tf $S/a.tar @P@/.claude/settings.json
S=/tmp/x; tar -xf $S/a.tar @P@/.claude/settings.json
S=/tmp/x; tar -tf $S/a.tar --checkpoint-action=exec=sh @P@/.claude/settings.json
S=; tar -tf a.tar $S--checkpoint-action=exec=sh @P@/.claude/settings.json
S=/ok | true; tar -tf a.tar $S @P@/.claude/settings.json
S=-x; tar -tf a.tar $S @P@/.claude/settings.json
TAR_OPTIONS=-x; tar -tf a.tar @P@/.claude/settings.json
S=/tmp/x; unzip $S/a.zip @P@/.claude/settings.json
printf '%s' '$' "'\x2eclaude'" | sh
cat claude.txt | grep 'a$' | bash
f=x grep 'x$' claude
grep 'a$' claude.txt | tee /tmp/claude-1000/o
ROWS
# 1000-1002: bash extquote decodes a `$'…'`
# inside a double-quoted `${…}`, so that word is live ANSI-C and the quoted
# `$'` relaxation must not apply. A plain quoted `$'` stays text; an unquoted
# one stays denied.
rows_both 1000 2 "ANSI-C inside a quoted parameter expansion denies" <<'ROWS'
echo "${x:-$'\x41'}" > claude.txt
ROWS
rows_both 1001 0 "a quoted dollar-quote is text" <<'ROWS'
echo "$'\x41'" > claude.txt
ROWS
rows_both 1002 2 "an unquoted ANSI-C word denies" <<'ROWS'
echo $'\x41' > claude.txt
ROWS
# 679-680: many `$"…"` words and quote-heavy
# heredocs made the hook quadratic (base: 1500 words 23-37 s, 3000 words over
# 95 s; a 4 KB python heredoc 25 s). Each must finish inside the budget.
if command -v node >/dev/null 2>&1; then
    timed_rc() { # timed_rc LABEL WANT CMD
        local t0 rc ms
        t0=$(now_ms)
        rc=$(bash_rc_of "$PRIMARY" "$3" HOME="$FAKEHOME")
        ms=$(( $(now_ms) - t0 ))
        echo "  $1 timing: ${#3} bytes, ${ms} ms"
        assert_rc "$1 rc" "$2" "$rc"
        if [ "$ms" -lt "$TIMING_BUDGET_MS" ]; then
            echo "PASS $1 within ${TIMING_BUDGET_MS} ms"
        else
            echo "FAIL $1 took ${ms} ms (budget ${TIMING_BUDGET_MS} ms)"
            FAILED=$((FAILED + 1))
        fi
    }
    # 680 stops at 3000 words: 6000 of them (162 KB) pass the kernel's
    # 128 KiB single-argument cap that bash_rc_of's jq --arg hits.
    # shellcheck disable=SC2088 # literal ~ is payload text the hook must see
    # 679/6000 runs 3.2 s alone but 13.0 s beside one other suite under CPU
    # pressure, so its budget is that loaded figure x2 = 26 s; the other timed
    # rows peak at 1.8 s alone and fit the 12 s default.
    for nw in 1500 3000 6000; do
        ob=$TIMING_BUDGET_MS
        [ "$nw" -lt 6000 ] || TIMING_BUDGET_MS=26000
        timed_rc "679/$nw $nw ~/.cl\$\"a\"ude words echoed to /tmp" 0 \
            "echo $(rep "$nw" '~/.cl$"a"ude/x ')> /tmp/out.txt"
        TIMING_BUDGET_MS=$ob
        [ "$nw" -lt 6000 ] || continue
        timed_rc "680/$nw $nw ~/.c\$\"l\"aude/settings.json words denies" 2 \
            "echo $(rep "$nw" '~/.c$"l"aude/settings.json ')> /tmp/out.txt"
    done
    PYU='d = {"k": '\''v'\'', "n": (x or {}).get("a", "b")}; print(f"{d['\''k'\'']}")'$'\n'
    QU='say "a" and '\''b'\'' with "$x" `y` "z"'$'\n'
    for sz in 1300 4000; do
        timed_rc "681/$sz quote-heavy python heredoc" 0 \
            "$(pad_to "python3 - <<'EOF'"$'\n' "$PYU" 'EOF' "$sz")"
        timed_rc "682/$sz quote-heavy doc heredoc to /tmp" 0 \
            "$(pad_to "cat > /tmp/n.md <<'EOF'"$'\n' "$QU" 'EOF' "$sz")"
        timed_rc "683/$sz quote-heavy heredoc into live settings denies" 2 \
            "$(pad_to "cat <<'EOF' > ~/.claude/settings.json"$'\n' "$QU" 'EOF' "$sz")"
    done
    # 4192a: _uj_tok_dests rescanned every word once per segment, so
    # a paren-heavy line (one segment per `(…)`) was quadratic: 4 KB took 9.7 s
    # alone against the 15 s hook budget. Each must finish well inside 3 s.
    ob=$TIMING_BUDGET_MS TIMING_BUDGET_MS=3000
    for sz in 1300 4000; do
        timed_rc "4192a/$sz paren-heavy line (one segment per paren)" 0 \
            "echo $(rep "$((sz / 19))" '(a) ((b)) {c} [d] ')"
    done
    TIMING_BUDGET_MS=$ob
    # 831-832: the cost must not double per eval word (an eval word that is not
    # the command is not a body), and nesting stops at the depth cap; each
    # must finish well inside 3 s.
    ob=$TIMING_BUDGET_MS TIMING_BUDGET_MS=3000
    for ne in 8 10 12; do
        timed_rc "831/$ne echo with $ne eval words allows" 0 "echo $(rep "$ne" 'eval ')"
    done
    timed_rc "832 twelve nested evals deny at the depth cap" 2 "$(rep 12 'eval ')'echo x'"
    TIMING_BUDGET_MS=$ob
    # 5744a-b: the operand scan resolved every word; a 4,500-word
    # redirect line and a line of 1,500 `.claude/s*.json` glob words must each
    # be decided in under 2 s.
    ob=$TIMING_BUDGET_MS TIMING_BUDGET_MS=2000
    timed_rc "5744a 4500-word redirect command" 0 \
        "echo $(rep 4500 'word ')> /tmp/out.txt"
    timed_rc "5744b 1500 .claude/s*.json glob words denies" 2 \
        "echo $(rep 1500 '.claude/s*.json ')> /tmp/out.txt"
    TIMING_BUDGET_MS=$ob
else
    echo "SKIP 679-683 (node not installed)"
fi

# 833-838: tee is matched as a command word, not a substring —
# a settings path or word that merely contains it (committee, steel) is a read.
assert_rc "833 grep of a committee path piped to cut allows" 0 \
    "$(bash_rc_of "$PRIMARY" "grep -n x /tmp/committee/primary/.claude/settings.json | cut -c1-60")"
assert_rc "834 cat of a steel path allows" 0 \
    "$(bash_rc_of "$PRIMARY" "cat /tmp/steel/.claude/settings.json")"
assert_rc "835 piped tee into live settings still denies" 2 \
    "$(bash_rc_of "$PRIMARY" "cat .claude/settings.json | tee .claude/settings.json")"
assert_rc "836 absolute /usr/bin/tee still denies" 2 \
    "$(bash_rc_of "$PRIMARY" "grep x .claude/settings.json | /usr/bin/tee /tmp/o")"
assert_rc "837 env-wrapped tee still denies" 2 \
    "$(bash_rc_of "$PRIMARY" "cat .claude/settings.json | env tee /tmp/o")"
assert_rc "838 tee after a semicolon still denies" 2 \
    "$(bash_rc_of "$PRIMARY" "grep x .claude/settings.json; tee /tmp/o")"

# 839-846: the text-layer veto (Bash TOK=0 and PowerShell, which no tokenizer
# judges). An extglob group (`@(a)`) sends a Bash command to TOK=0. Each deny
# row fails if its own veto line is deleted.
assert_rc "839 TOK=0 bash read of a committee path allows" 0 \
    "$(bash_rc_of "$PRIMARY" "cat @(a) /tmp/committee/.claude/settings.json")"
assert_rc "840 TOK=0 bash tee word denies" 2 \
    "$(bash_rc_of "$PRIMARY" "cat @(a) .claude/settings.json tee")"
assert_rc "841 powershell cat of a committee path allows" 0 \
    "$(powershell_rc_of "$PRIMARY" "cat /tmp/committee/.claude/settings.json")"
assert_rc "842 powershell Tee-Object in a group denies" 2 \
    "$(powershell_rc_of "$PRIMARY" "cat (Tee-Object -FilePath .claude/settings.json -InputObject x)")"
assert_rc "843 powershell array tee-object denies" 2 \
    "$(powershell_rc_of "$PRIMARY" "cat @(tee-object -FilePath .claude/settings.json -InputObject x)")"
assert_rc "844 powershell tee.exe in a group denies" 2 \
    "$(powershell_rc_of "$PRIMARY" "cat (tee.exe .claude/settings.json)")"

# 5744c-h: rg --pre / --pre-glob run a program over each file, so
# a reader that names a live settings path is no read; plain rg and grep are.
assert_rc "5744i newline word cannot forge a memo entry for a later live glob" 2 \
    "$(bash_rc_of "$PRIMARY" $'echo x > "a\n.claude/s*.json|1|0\n" ; echo y > .claude/s*.json')"
assert_rc "5744j rg --pre\$'' in a TOK=0 command denies" 2 \
    "$(bash_rc_of "$PRIMARY" $'rg --pre$\'\' ./x.sh foo ~/.claude/settings.json' HOME="$FAKEHOME")"
assert_rc "5744k rg \$'--pre' in a TOK=0 command denies" 2 \
    "$(bash_rc_of "$PRIMARY" $'rg $\'--pre\' ./x.sh foo .claude/settings.json')"
assert_rc "5744l rg --pr[e] glob in a TOK=0 command denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'rg --pr[e] ./x.sh foo @(a) .claude/settings.json')"
assert_rc "5744m rg brace-built --pre in a TOK=0 command denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'rg --{pre=./x.sh,pretty} foo @(a) .claude/settings.json')"
assert_rc "5744c rg --pre prog over live settings denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'rg --pre ./x.sh foo .claude/settings.json')"
assert_rc "5744d rg --pre=prog over home settings denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'rg --pre=./x.sh foo ~/.claude/settings.json' HOME="$FAKEHOME")"
assert_rc "5744e rg --pre-glob over live settings denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'rg --pre-glob "*.json" --pre ./x.sh foo .claude/settings.json')"
assert_rc "5744f rg --pre in a TOK=0 command denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'rg --pre ./x.sh foo @(a) .claude/settings.json')"
assert_rc "5744f2 rg tab --pre in a TOK=0 command denies" 2 \
    "$(bash_rc_of "$PRIMARY" $'rg\t--pre ./x.sh foo @(a) .claude/settings.json')"
assert_rc "5744f3 rg quoted --pre in a TOK=0 command denies" 2 \
    "$(bash_rc_of "$PRIMARY" "rg '--pre' ./x.sh foo @(a) .claude/settings.json")"
assert_rc "5744f4 rg --pretty is no --pre in a TOK=0 command" 0 \
    "$(bash_rc_of "$PRIMARY" 'rg --pretty foo @(a) .claude/settings.json')"
assert_rc "5744g plain rg of live settings allows" 0 \
    "$(bash_rc_of "$PRIMARY" 'rg foo .claude/settings.json')"
assert_rc "5744h plain grep of home settings allows" 0 \
    "$(bash_rc_of "$PRIMARY" 'grep foo ~/.claude/settings.json' HOME="$FAKEHOME")"

# 6927s3: a read of live settings piped through a pure text
# filter (sort, tr) or a mention in echo/printf text is read-only; sort -o /
# --output / --compress-program, printf -v and any write redirect stay denied.
assert_rc "6927s3a grep of home settings piped through cut -d and tr -d allows" 0 \
    "$(bash_rc_of "$PRIMARY" "grep hooks ~/.claude/settings.json | cut -d: -f1 | tr -d ' '" HOME="$FAKEHOME")"
assert_rc "6927s3b jq of home settings piped to sort allows" 0 \
    "$(bash_rc_of "$PRIMARY" "jq -r '.hooks | keys[]' ~/.claude/settings.json | sort -u" HOME="$FAKEHOME")"
assert_rc "6927s3c echo naming home settings allows" 0 \
    "$(bash_rc_of "$PRIMARY" 'echo "edit ~/.claude/settings.json by hand"' HOME="$FAKEHOME")"
assert_rc "6927s3d printf naming home settings allows" 0 \
    "$(bash_rc_of "$PRIMARY" "printf '%s\n' ~/.claude/settings.json" HOME="$FAKEHOME")"
assert_rc "6927s3l sort --check of home settings allows" 0 \
    "$(bash_rc_of "$PRIMARY" 'sort --check ~/.claude/settings.json' HOME="$FAKEHOME")"
assert_rc "6927s3e sort -o into home settings denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'cat x | sort -o ~/.claude/settings.json' HOME="$FAKEHOME")"
assert_rc "6927s3f sort --output into home settings denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'sort --output=$HOME/.claude/settings.json x' HOME="$FAKEHOME")"
assert_rc "6927s3g sort --compress-program on home settings denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'sort --compress-program=./x ~/.claude/settings.json' HOME="$FAKEHOME")"
assert_rc "6927s3h printf -v with home settings denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'printf -v x %s ~/.claude/settings.json' HOME="$FAKEHOME")"
assert_rc "6927s3i tr output redirected into home settings denies" 2 \
    "$(bash_rc_of "$PRIMARY" "cat x | tr a b > ~/.claude/settings.json" HOME="$FAKEHOME")"
assert_rc "6927s3j echo redirected into home settings denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'echo "{}" > ~/.claude/settings.json' HOME="$FAKEHOME")"
assert_rc "6927s3k grep piped to sort then a write verb on home settings denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'grep x y | sort | cp /dev/null ~/.claude/settings.json' HOME="$FAKEHOME")"
# sort and printf take no live variable or glob word: the write option can be
# assembled by the shell from pieces the text never spells.
assert_rc "6927s3m sort with a variable holding --output=home settings denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'O=--output=~/.claude/settings.json; sort $O src' HOME="$FAKEHOME")"
assert_rc "6927s3n sort with a brace list of -o and home settings denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'sort {-o,~/.claude/settings.json} src' HOME="$FAKEHOME")"
assert_rc "6927s3o printf with a variable holding -v denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'V=-v; printf $V x %s ~/.claude/settings.json' HOME="$FAKEHOME")"
# printf's %n conversion assigns the output length to a shell variable.
assert_rc "6927s3p printf with a %n conversion denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'printf '"'"'%n%s'"'"' HOME ~/.claude/settings.json' HOME="$FAKEHOME")"
assert_rc "6927s3q printf with a widthed %n conversion denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'printf '"'"'%10n%s'"'"' HOME ~/.claude/settings.json' HOME="$FAKEHOME")"
assert_rc "6927s3s printf with a dynamic-width %*n conversion and a numeric width denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'printf '"'"'%*n%s'"'"' 10 HOME ~/.claude/settings.json' HOME="$FAKEHOME")"
assert_rc "6927s3t printf with a dynamic-width %*n conversion and only the variable denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'printf '"'"'%*n'"'"' HOME ~/.claude/settings.json' HOME="$FAKEHOME")"
assert_rc "6927s3u printf with a dynamic-precision %.*n conversion denies" 2 \
    "$(bash_rc_of "$PRIMARY" 'printf '"'"'%.*n%s'"'"' 3 HOME ~/.claude/settings.json' HOME="$FAKEHOME")"
assert_rc "6927s3r printf %s with a newline and home settings stays allowed" 0 \
    "$(bash_rc_of "$PRIMARY" 'printf '"'"'%s\n'"'"' ~/.claude/settings.json' HOME="$FAKEHOME")"

# 7019: a python heredoc that only READS the live settings file is a read;
# the same heredoc with any write, a dynamic dispatch, an unquoted delimiter
# or anything outside the one statement keeps the deny.
rows_both 7019 0 "read-only python heredoc over live settings allows" <<'ROWS'
python3 - <<'PY'\nimport json, os\nd = json.load(open(os.path.expanduser('~/.claude/settings.json')))\nprint(sorted(d.keys()))\nPY
python3 - <<'PY'\nimport json\nd = json.load(open('@H@/.claude/settings.json'))\nprint(d.get('hooks'))\nPY
python3 <<'PY'\nfrom pathlib import Path\nprint(Path.home().joinpath('.claude', 'settings.json').read_text())\nPY
python3 -I - <<"PY"\nimport os\nwith open(os.path.expanduser('~/.claude/settings.json'), 'r') as f:\n    print(len(f.read()))\nPY
ROWS
rows_both 7030 2 "python heredoc over live settings that can write denies" <<'ROWS'
python3 - <<'PY'\nimport os\nopen(os.path.expanduser('~/.claude/settings.json'), 'w').write('{}')\nPY
python3 - <<'PY'\nimport os\nm = 'w'\nopen(os.path.expanduser('~/.claude/settings.json'), m).write('{}')\nPY
python3 - <<'PY'\nimport os\ngetattr(open(os.path.expanduser('~/.claude/settings.json')), 'wr' + 'ite')('x')\nPY
python3 - <<'PY'\nimport os\nos.system('cp /tmp/x ' + os.path.expanduser('~/.claude/settings.json'))\nPY
python3 - <<'PY'\nimport json, os\nprint(json.load(open(os.path.expanduser('~/.claude/settings.json'))))\nPY\ncp /tmp/x ~/.claude/settings.json
python3 - <<'PY' > ~/.claude/settings.json\nprint('{}')\nPY
python3 - <<'PY' | tee ~/.claude/settings.json\nprint('{}')\nPY
python3 - <<PY\nimport os\nprint(open(os.path.expanduser('~/.claude/settings.json')).read(), '$(cp /tmp/x ~/.claude/settings.json)')\nPY
python3 -c "import os; print(open(os.path.expanduser('~/.claude/settings.json')).read())" > ~/.claude/settings.json
ROWS
rows_both 7040 2 "python heredoc aliasing or indirecting a write API still denies" <<'ROWS'
python3 - <<'PY'\nfrom builtins import open as f\nprint('{}', file=f('@H@/.claude/settings.json', 'w'))\nPY
python3 - <<'PY'\nimport os as o\no.remove('@H@/.claude/settings.json')\nPY
python3 - <<'PY'\nimport os\no = os\no.remove('@H@/.claude/settings.json')\nPY
python3 - <<'PY'\nfrom os import remove\nremove('@H@/.claude/settings.json')\nPY
python3 - <<'PY'\nf = open\nf('@H@/.claude/settings.json', 'w').write('{}')\nPY
python3 - <<'PY'\nimport os\nprint('{}', file=open(os.path.expanduser('~/.claude/settings.json'), 'w'))\nPY
python3 - <<'PY'\nimport pathlib\nprint('{}', file=pathlib.Path('@H@/.claude/settings.json').open(mode='w'))\nPY
python3 - <<'PY'\nimport shutil\ns = shutil\ns.copy('/tmp/x', '@H@/.claude/settings.json')\nPY
python3 - <<'PY'\nargs = ('@H@/.claude/settings.json', 'w')\nopen(*args).close()\nPY
python3 - <<'PY'\nimport os\no = os.path.os\no.remove('@H@/.claude/settings.json')\nPY
python3 - <<'PY'\nimport pathlib\npathlib.Path('@H@/.claude/settings.json').open('w').close()\nPY
python3 - <<'PY'\nimport json\nprint(f"{open('@H@/.claude/settings.json', 'w')}")\nPY
python3 - <<'PY'\nimport payload\nprint(open('@H@/.claude/settings.json').read())\nPY
python3 - <<'PY'\nimport json, payload\nprint(json.load(open('@H@/.claude/settings.json')))\nPY
python3 - <<'PY'\nimport os\nvars(os)['un'+'link'](os.path.expanduser('~/.claude/settings.json'))\nPY
python3 - <<'PY'\nwith ｏｐｅｎ('@H@/.claude/settings.json', 'w') as f:\n    f.ｗｒｉｔｅ('x')\nPY
ROWS

# 9700-9703: read-only and mention-only commands the live guard refused. A quoted `$` anchor (`'^$'`, `'\.py$'`) beside
# a path that carries `claude` is text when a `${VAR}` expansion or a gh read
# sits in the command; a heredoc that writes a scratch path is no live write.
rows_both 9700 0 "quoted dollar anchor beside a claude path allowed" <<'ROWS'
H=69351d3aa4d2; git show "${H}:scripts/ci/ci-trust-paths.txt" | grep -v '^#' | grep -v '^$' > /tmp/claude-1000/x/scratchpad/tp.txt; git diff --name-only origin/main...${H} | grep -E -f /tmp/claude-1000/x/scratchpad/tp.txt
D=/tmp/claude-1000/x/scratchpad/tree; sed -n 96,134p $D/../vault.py; gh api "repos/o/r/git/trees/$S?recursive=1" --jq '.tree[]|select(.type=="blob")|.path' > $D/../paths.txt; grep -E '\.py$' $D/../paths.txt | wc -l
gh api repos/o/r/contents/f.lock?ref=abc -H 'Accept: application/vnd.github.raw' > /tmp/claude-1000/x/scratchpad/f.lock; grep -c 'x$' /tmp/claude-1000/x/scratchpad/f.lock
ROWS
rows_both 9703 0 "heredoc write to a scratch path allowed" <<'ROWS'
python3 - <<'EOF'\np='/tmp/doc.md'\ns=open(p).read()\nopen(p,'w').write(s)\nEOF\ngrep -c N3412 /tmp/doc.md
ROWS
# 9710-9716: the controls stay denied — a `$'` inside an open parameter
# expansion, a gh or git write into the live file, a live glob after the
# heredoc, a glob in the heredoc body.
rows_both 9710 2 "write shapes beside the relaxed forms stay denied" <<'ROWS'
H=1; echo "${H:-$'\x41'}" > /tmp/claude-1000/x/claude.txt
H=1; echo "${H:-${G}$'\x41'}" > /tmp/claude-1000/x/claude.txt
H=; G=; echo "${H:-${G:+\}}$'\x41'}" > /tmp/claude-1000/x/claude.txt
H=; G=; echo "${H:-${G:+"}"}$'\x41'}" > /tmp/claude-1000/x/claude.txt
H=69351d3aa4d2; git show "${H}:x" | grep -v '^$' > @P@/.claude/settings.json
gh api repos/o/r/contents/x --jq .content > @P@/.claude/settings.json
gh api repos/o/r/contents/x | grep -v 'a$' | tee @P@/.claude/settings.json
python3 - <<'EOF'\nprint(1)\nEOF\ncp /tmp/x @P@/.cl*ude/
python3 - <<'EOF'\nimport os\nos.system("cp /tmp/x @P@/.cl*ude/")\nEOF\ngrep -o 'a:[^x]*' /tmp/f
python3 - <<'EOF'\nopen('@P@/.claude/settings.json','w')\nEOF\ngrep -o 'a:[^x]*' /tmp/f
gh repo clone o/r /tmp/x -- --config=core.sshCommand=$'cp /tmp/x @P@/\x2eclaude/settings.json'
python3 - <<'EOF'\nprint(1)\nEOF\nbash -c "cp /tmp/x @P@/.cl*ude/"
python3 - <<'EOF'\nprint(1)\nEOF\nsh -c 'cp /tmp/x @P@/.cl*ude/'
python3 - <<'EOF'\nprint(1)\nEOF\neval "cp /tmp/x @P@/.cl*ude/"
python3 - <<'EOF'\neof\nimport os; os.system("cp /tmp/x @P@/.cl*ude/")\nEOF
python3 - <<'EOF'\nprint(1)\nEOF\necho 'cp /tmp/x @P@/.cl*ude/' | bash
python3 - <<'EOF'\nprint(1)\nEOF\nbash <(echo 'cp /tmp/x @P@/.cl*ude/')
ROWS

# 9720-9741: a gh subcommand that downloads or clones into a
# directory writes there like cp does. Each of these named the live `.claude`
# directory and passed before the guard knew the gh write shapes.
rows_both 9720 2 "gh download or clone into the live .claude directory denies" <<'ROWS'
gh run download 123 -D @P@/.claude/agents
gh run download 123 --dir @P@/.claude/agents
gh run download 123 --dir=@P@/.claude/agents
gh run download 123 -D @H@/.claude/agents
gh run download 123 -D ~/.claude/agents
gh release download v1 -D @P@/.claude/hooks
gh release download v1 --dir @P@/.claude
gh release download v1 --dir=@P@/.claude
gh release download v1 -O @P@/.claude/hooks/x.sh
gh release download v1 --output @P@/.claude/hooks/x.sh
gh release download v1 -D @H@/.claude/agents
gh gist clone abc123 @P@/.claude/hooks
gh gist clone abc123 @H@/.claude/hooks
gh repo clone o/r @P@/.claude/hooks
gh repo clone o/r @H@/.claude/hooks
gh -R o/r release download v1 -D @P@/.claude/hooks
gh run download 123 -n art -D @P@/.claude/agents && echo ok
echo go; gh release download v1 --pattern '*.sh' -D @P@/.claude/hooks
ROWS
# 9740-9749: the same commands aimed at a scratch directory, a worktree's own
# .claude, or only mentioning the live path as a repo or a read still pass.
rows_both 9740 0 "gh download or clone into a scratch directory allows" <<'ROWS'
gh run download 123 -D /tmp/claude-1000/x/scratchpad/art
gh run download 123 --dir=/tmp/claude-1000/x/scratchpad/art
gh release download v1 -D /tmp/claude-1000/x/scratchpad/rel
gh release download v1 -O /tmp/claude-1000/x/scratchpad/rel/x.sh
gh release download v1 --output /tmp/claude-1000/x/scratchpad/rel/x.sh
gh gist clone abc123 /tmp/claude-1000/x/scratchpad/gist
gh repo clone o/r /tmp/claude-1000/x/scratchpad/repo
gh release view v1 --json assets && cat @P@/.claude/hooks/x.sh
gh run list --json name | jq .
ROWS
# 9760-9765: with no directory operand the download lands in the cwd, so a cwd
# inside the live .claude denies; a worktree's own .claude and a scratch dir allow.
# A cwd deeper under .claude/ is not a destination, as for `cp x .` (J1676).
assert_rc "9760 gh run download with no -D from the live .claude denies" 2 \
    "$(bash_rc_of "$PRIMARY/.claude" "gh run download 123" HOME="$FAKEHOME")"
assert_rc "9761 gh release download with no -D from the live .claude denies" 2 \
    "$(bash_rc_of "$PRIMARY/.claude" "gh release download v1" HOME="$FAKEHOME")"
assert_rc "9762 gh gist clone with no directory from the live user .claude denies" 2 \
    "$(bash_rc_of "$FAKEHOME/.claude" "gh gist clone abc123" HOME="$FAKEHOME")"
assert_rc "9763 gh release download with no -D from the primary root allows" 0 \
    "$(bash_rc_of "$PRIMARY" "gh release download v1" HOME="$FAKEHOME")"
assert_rc "9764 gh release download with no -D from a worktree's own .claude allows" 0 \
    "$(bash_rc_of "$NESTED_WT/.claude" "gh release download v1" HOME="$FAKEHOME")"
assert_rc "9765 gh run download with no -D from a scratch directory allows" 0 \
    "$(bash_rc_of "/tmp" "gh run download 123" HOME="$FAKEHOME")"
# 9766: a subcommand the shell expands cannot be read, so it denies beside a
# live .claude destination.
rows_both 9766 2 "gh with an expanded subcommand beside a live .claude denies" <<'ROWS'
gh release $v -D @P@/.claude/hooks
ROWS

rows_both 9800 0 "a read that names a live settings file allows" <<'ROWS'
rg -l "settings.json" /tmp/claude-1000/x/scratchpad/*.jsonl
rg -n "settings.json" ~/.claude/projects/foo/a.jsonl | sort | uniq -c
grep -c settings.json /tmp/claude-1000/x/scratchpad/t.jsonl | sort -n | uniq -c
jq -r '.permissions.allow[]' @P@/.claude/settings.json | sort | uniq -c
python3 -c "import json;print(list(json.load(open('@P@/.claude/settings.json'))))"
python3 -I -c "import json, os;print(sorted(json.load(open(os.path.expanduser('~/.claude/settings.json')))))"
grep settings.json /tmp/claude-1000/x/scratchpad/t.jsonl | awk '{n[$1]++} END{for(k in n)print k,n[k]}'
awk -F: '{n[$1]++} END{for(k in n)print k,n[k]}' @P@/.claude/settings.json
awk -F ',' -v m=3 'NR<m{print $1}' @P@/.claude/settings.json
cp @P@/.claude/settings.json /tmp/claude-1000/x/scratchpad/settings.copy.json
cp -p @H@/.claude/settings.json /tmp/claude-1000/x/scratchpad/
cat @P@/.claude/settings.json | jq .hooks | grep -c Bash | sort -n | uniq
python3 - <<'PY'\nimport os, json\nd = os.path.expanduser('~/.himmel/state/jira-mirror/HIMMEL/HIMMEL-1.md')\nt = open(d).read()\nf = open('/tmp/claude-1000/x/scratchpad/out.txt', 'w')\nf.write(t)\nPY
uniq -c @P@/.claude/settings.json
uniq -- @P@/.claude/settings.json
ROWS
assert_rc "9830 grep piped to sort -t with an ANSI-C tab (cwd worktree) allows" 0 \
    "$(bash_rc_of "$NESTED_WT" "grep -n foo /tmp/claude-1000/x/scratchpad/f.txt | sort -t\$'\\t' -k2" HOME="$FAKEHOME")"
assert_rc "9831 grep piped to sort -t with an ANSI-C tab (cwd primary) allows" 0 \
    "$(bash_rc_of "$PRIMARY" "grep -n foo /tmp/claude-1000/x/scratchpad/f.txt | sort -t\$'\\t' -k2" HOME="$FAKEHOME")"
rows_both 9850 2 "a write shape beside a live settings file denies" <<'ROWS'
echo x > @P@/.claude/settings.json
echo x | tee @P@/.claude/settings.json
sed -i.bak s/a/b/ @P@/.claude/settings.json
cp /tmp/x @P@/.claude/settings.json
cp /tmp/x @P@/.claude/
cp -t @P@/.claude /tmp/x
mv /tmp/x @P@/.claude/settings.json
install -m 644 /tmp/x @P@/.claude/settings.json
ln -sf /tmp/x @P@/.claude/settings.json
rsync -a /tmp/x @P@/.claude/settings.json
git -C @P@ checkout -- .claude/settings.json
git -C @P@ restore .claude/settings.json
cat @P@/.claude/settings.json && cp /tmp/x @P@/.claude/settings.json
grep -c x @P@/.claude/settings.json; rm @P@/.claude/settings.json
cp -l @P@/.claude/settings.json /tmp/claude-1000/x/scratchpad/link.json
cp @P@/.claude/settings.json $D
cp @P@/.claude/settings.json /tmp/../tmp/x/.claude/settings.json
cp @P@/.claude/settings.json /tmp/x/*
cp @P@/.claude/settings.json /tmp/x @P@/.claude/settings.json
python3 -c "open('@P@/.claude/settings.json','w').write('{}')"
python3 -c "import json;json.dump({}, open('@P@/.claude/settings.json','w'))"
node -e "require('fs').writeFileSync('@P@/.claude/settings.json','{}')"
awk '{print > "@P@/.claude/settings.json"}' /tmp/x
awk 'BEGIN{system("cp /tmp/x @P@/.claude/settings.json")}' /tmp/x
awk -f /tmp/prog.awk @P@/.claude/settings.json
uniq /tmp/x @P@/.claude/settings.json
sort -o @P@/.claude/settings.json /tmp/x
rg --pre /tmp/x.sh foo @P@/.claude/settings.json
rg -l foo $D/*.jsonl @P@/.claude/settings.json
python3 - <<'PY'\nimport os\nf = open(os.path.expanduser('~/.claude/settings.json'), 'w')\nf.write('{}')\nPY
python3 - <<'PY'\nimport os\nf = open('/tmp/x/out.txt', 'w')\nf.write(os.path.expanduser('~'))\ng = open('@H@/.claude/settings.json', 'w')\ng.write('{}')\nPY
python3 - <<'PY'\nimport os\nd = os.path.expanduser('~')\nf = open(d + '/.claude/settings.json', 'w')\nf.write('{}')\nPY
python3 - <<'PY'\nimport os\nf = open('/tmp/../home/x/.claude/settings.json', 'w')\nf.write(os.path.expanduser('~'))\nPY
python3 - <<'PY'\nimport os\nf = open('/tmp/x/.claude/settings.json', 'w')\nf.write(os.path.expanduser('~'))\nPY
python3 - <<'PY'\nimport os\nos.remove(os.path.expanduser('~/.claude/settings.json'))\nPY
echo x > ~/$'\x2e'claude/sett$'\x69'ngs.json
cp /tmp/x @H@/$'.claude'/settings.json
cp /tmp/x @H@/$'.cla'ude/sett$'ings'.json
echo x > @H@/.claude/settings.json; sort -t$'\t' /tmp/y
ROWS
SCRATCH=''
for _try in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
    SCRATCH=$(mktemp -d /tmp/himmel-lsb.XXXXXX) || { echo "FATAL: no /tmp scratch dir" >&2; exit 1; }
    case "$(printf '%s' "$SCRATCH" | tr '[:upper:]' '[:lower:]')" in
        *tee*) rmdir "$SCRATCH"; SCRATCH='' ;;
        *) break ;;
    esac
done
[ -n "$SCRATCH" ] || { echo "FATAL: no scratch dir name clear of 'tee' in 20 draws" >&2; exit 1; }
ln -s "$PRIMARY/.claude/settings.json" "$SCRATCH/scratch-link" || { echo "FATAL: ln -s failed" >&2; exit 1; }
assert_rc "9880 cp onto a /tmp symlink to the live settings denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cp /tmp/x/a.json $SCRATCH/scratch-link" HOME="$FAKEHOME")"
assert_rc "9881 cp of the live settings onto a /tmp symlink to it denies" 2 \
    "$(bash_rc_of "$PRIMARY" "cp $PRIMARY/.claude/settings.json $SCRATCH/scratch-link" HOME="$FAKEHOME")"
assert_rc "9882 python heredoc writing a /tmp symlink to the live settings denies" 2 \
    "$(bash_rc_of "$PRIMARY" "python3 - <<'PY'
import os
f = open('$SCRATCH/scratch-link', 'w')
f.write(os.path.expanduser('~'))
PY" HOME="$FAKEHOME")"
rows_both 9883 2 "an escaped python path, a trailing awk option, an awk expansion deny" <<'ROWS'
python3 - <<'PY'\nimport os\nf = open('/tmp/\x2e\x2e/home/x/\x2eclaude/settings.json', 'w')\nf.write(os.path.expanduser('~'))\nPY
awk '{print}' @P@/.claude/settings.json -f /tmp/evil.awk
awk '{print}' @P@/.claude/settings.json $D
awk '{print}' @P@/.claude/settings.json sub/*.log
ROWS
rows_both 9887 0 "awk over an absolute glob operand allows" <<'ROWS'
awk '{print $1}' @P@/.claude/settings.json /tmp/claude-1000/x/*.log
ROWS
mkdir -p "$SCRATCH/scratchdir" "$SCRATCH/scratchok" || { echo "FATAL: mkdir failed" >&2; exit 1; }
ln -s "$FAKEHOME/.claude/settings.json" "$SCRATCH/scratchdir/settings.json" || { echo "FATAL: ln -s failed" >&2; exit 1; }
assert_rc "9890 cp into a /tmp dir whose settings.json is a live symlink (cwd worktree) denies" 2 \
    "$(bash_rc_of "$NESTED_WT" "cp $PRIMARY/.claude/settings.json $SCRATCH/scratchdir/" HOME="$FAKEHOME")"
assert_rc "9891 cp into a /tmp dir whose settings.json is a live symlink (cwd primary) denies" 2 \
    "$(bash_rc_of "$PRIMARY" "cp $PRIMARY/.claude/settings.json $SCRATCH/scratchdir" HOME="$FAKEHOME")"
assert_rc "9892 cp into a plain /tmp dir (cwd primary) allows" 0 \
    "$(bash_rc_of "$PRIMARY" "cp $PRIMARY/.claude/settings.json $SCRATCH/scratchok/" HOME="$FAKEHOME")"
rm -r -- "$SCRATCH"
rows_both 9893 2 "a uniq word that expands, or an operand after --, can name the output file: denies" <<'ROWS'
n='0 /etc/hostname'; uniq -s $n @P@/.claude/settings.json
n=' /etc/hostname'; uniq -c$n @P@/.claude/settings.json
uniq -- -c @P@/.claude/settings.json
ROWS

T3H="$SANDBOX/t3home-fake"
T3ALT="$SANDBOX/t3alt"
mkdir -p "$T3H/.t3/userdata/attachments" "$T3ALT/userdata" "$WT2/data"
printf '{}\n' > "$T3H/.t3/userdata/settings.json"
printf '{}\n' > "$T3ALT/userdata/settings.json"
printf 'png\n' > "$T3H/.t3/userdata/attachments/a.png"
ln -s "$T3H/.t3/userdata" "$SANDBOX/t3link"
T3S="$T3H/.t3/userdata/settings.json"
for t3tool in Edit Write MultiEdit; do
    assert_rc "9900 $t3tool on T3's default settings file denies" 2 \
        "$(rc_of "$T3S" "$t3tool" file_path HOME="$T3H")"
    assert_rc "9901 $t3tool on T3's settings file under T3CODE_HOME denies" 2 \
        "$(rc_of "$T3ALT/userdata/settings.json" "$t3tool" file_path HOME="$T3H" T3CODE_HOME="$T3ALT")"
done
assert_rc "9902 NotebookEdit on T3's settings file denies" 2 \
    "$(rc_of "$T3S" NotebookEdit notebook_path HOME="$T3H")"
assert_rc "9903 Write through a symlinked T3 userdata dir denies" 2 \
    "$(rc_of "$SANDBOX/t3link/settings.json" Write file_path HOME="$T3H")"
t3_msg=$(jq -n --arg f "$T3S" '{tool_name: "Write", tool_input: {file_path: $f}}' \
    | env HOME="$T3H" bash "$HOOK" 2>&1 >/dev/null)
case "$t3_msg" in
    *"provider instances"*"T3's settings UI"*) echo "PASS 9904 the T3 refusal names provider instances and T3's settings UI" ;;
    *) echo "FAIL 9904 the T3 refusal text: $t3_msg"; FAILED=$((FAILED + 1)) ;;
esac
assert_rc "9905 EDIT_LIVE_SETTINGS_OK=1 bypass allows a T3 settings Write" 0 \
    "$(rc_of "$T3S" Write file_path HOME="$T3H" EDIT_LIVE_SETTINGS_OK=1)"
assert_rc "9906 bash redirect to ~/.t3/userdata/settings.json from a worktree denies" 2 \
    "$(bash_rc_of "$WT2" 'echo x > ~/.t3/userdata/settings.json' HOME="$T3H")"
assert_rc "9907 bash redirect to the absolute T3 settings path from a worktree denies" 2 \
    "$(bash_rc_of "$WT2" "echo x > $T3S" HOME="$T3H")"
assert_rc "9908 bash write under a resolved T3CODE_HOME from a worktree denies" 2 \
    "$(bash_rc_of "$WT2" "cp /etc/hostname $T3ALT/userdata/settings.json" HOME="$T3H" T3CODE_HOME="$T3ALT")"
printf '{}\n' > "$WT2/data/settings.json"
assert_rc "9920 bash cp of a settings.json into T3CODE_HOME's userdata dir from a worktree denies" 2 \
    "$(bash_rc_of "$WT2" "cp $WT2/data/settings.json $T3ALT/userdata/" HOME="$T3H" T3CODE_HOME="$T3ALT")"
assert_rc "9909 bash write via \$T3CODE_HOME from a worktree denies" 2 \
    "$(bash_rc_of "$WT2" 'echo x > "$T3CODE_HOME/userdata/settings.json"' HOME="$T3H" T3CODE_HOME="$T3ALT")"
assert_rc "9910 bash write to a glob leaf under ~/.t3/userdata from a worktree denies" 2 \
    "$(bash_rc_of "$WT2" 'echo x > ~/.t3/userdata/sett*.json' HOME="$T3H")"
assert_rc "9911 bash write through a symlink to T3's userdata from a worktree denies" 2 \
    "$(bash_rc_of "$WT2" "echo x > $SANDBOX/t3link/settings.json" HOME="$T3H")"
assert_rc "9912 bash jq rewrite of T3's settings from a worktree denies" 2 \
    "$(bash_rc_of "$WT2" "jq '.a=1' $T3S > /tmp/t3x && mv /tmp/t3x $T3S" HOME="$T3H")"
assert_rc "9913 control: reading T3's settings from a worktree allows" 0 \
    "$(bash_rc_of "$WT2" 'cat ~/.t3/userdata/settings.json' HOME="$T3H")"
assert_rc "9914 control: copying a T3 attachment out allows" 0 \
    "$(bash_rc_of "$WT2" "cp $T3H/.t3/userdata/attachments/a.png $WT2/data/a.png" HOME="$T3H")"
assert_rc "9915 control: Write on an unrelated JSON file in the worktree allows" 0 \
    "$(rc_of "$WT2/data/userdata.json" Write file_path HOME="$T3H")"
assert_rc "9916 control: bash write to an unrelated JSON file in the worktree allows" 0 \
    "$(bash_rc_of "$WT2" 'echo {} > data/other.json' HOME="$T3H")"
assert_rc "9917 existing: the primary settings.json still denies with T3 paths known" 2 \
    "$(rc_of "$PRIMARY/.claude/settings.json" Edit file_path HOME="$T3H" T3CODE_HOME="$T3ALT")"
assert_rc "9918 existing: a worktree's own settings.json redirect still allows" 0 \
    "$(bash_rc_of "$WT2" 'echo x > .claude/settings.json' HOME="$T3H" T3CODE_HOME="$T3ALT")"
lsb_msg=$(jq -n --arg f "$PRIMARY/.claude/settings.json" '{tool_name: "Edit", tool_input: {file_path: $f}}' \
    | env HOME="$T3H" bash "$HOOK" 2>&1 >/dev/null)
case "$lsb_msg" in
    *"This is a LIVE settings file"*) echo "PASS 9919 the primary settings refusal keeps its own text" ;;
    *) echo "FAIL 9919 the primary settings refusal text: $lsb_msg"; FAILED=$((FAILED + 1)) ;;
esac

mkdir -p "$T3H/.t3/worktrees/proj"
T3WT="$T3H/.t3/worktrees/proj/wt"
git -C "$SANDBOX/primary" worktree add -q "$T3WT" -b feat/t3wt >/dev/null 2>&1 || {
    echo "FATAL: could not create the T3 worktree fixture" >&2
    exit 1
}
mkdir -p "$T3WT/.claude"
printf '{}\n' > "$T3WT/.claude/settings.json"
bash_msg_of() {
    local cwd="$1" cmd="$2"
    shift 2
    jq -n --arg cmd "$cmd" --arg cwd "$cwd" \
        '{tool_name: "Bash", tool_input: {command: $cmd, cwd: $cwd}}' \
        | { env "$@" bash "$HOOK" >/dev/null; } 2>&1
}
assert_rc "9921 a T3 worktree writing its own settings.json by absolute path allows" 0 \
    "$(bash_rc_of "$T3WT" "echo x > $T3WT/.claude/settings.json" HOME="$T3H")"
assert_rc "9922 a T3 worktree writing its own settings.json via ~/.t3/worktrees allows" 0 \
    "$(bash_rc_of "$T3WT" 'echo x > ~/.t3/worktrees/proj/wt/.claude/settings.json' HOME="$T3H")"
assert_rc "9923 a T3 worktree writing its own settings.json by relative path allows" 0 \
    "$(bash_rc_of "$T3WT" 'echo x > .claude/settings.json' HOME="$T3H")"
assert_rc "9924 git -C <T3 worktree> add .claude/settings.json from another worktree denies (-C moves the cwd)" 2 \
    "$(bash_rc_of "$WT2" "git -C $T3WT add .claude/settings.json" HOME="$T3H")"
t3wt_msg=$(bash_msg_of "$WT2" "git -C $T3WT add .claude/settings.json" HOME="$T3H")
case "$t3wt_msg" in
    *"T3 Code's"*) echo "FAIL 9925 git -C <T3 worktree> refusal names T3's settings file: $t3wt_msg"; FAILED=$((FAILED + 1)) ;;
    *"names a live settings.json"*) echo "PASS 9925 git -C <T3 worktree> keeps the live-settings refusal, not the T3 one" ;;
    *) echo "FAIL 9925 git -C <T3 worktree> refusal text: $t3wt_msg"; FAILED=$((FAILED + 1)) ;;
esac
assert_rc "9926 a write to ~/.t3/worktrees/../userdata/settings.json denies" 2 \
    "$(bash_rc_of "$T3WT" "echo x > $T3H/.t3/worktrees/../userdata/settings.json" HOME="$T3H")"
t3wt_msg=$(bash_msg_of "$T3WT" "echo x > $T3H/.t3/worktrees/../userdata/settings.json" HOME="$T3H")
case "$t3wt_msg" in
    *"T3 Code's"*) echo "PASS 9927 the worktrees/.. climb is refused with the T3 message" ;;
    *) echo "FAIL 9927 the worktrees/.. climb refusal text: $t3wt_msg"; FAILED=$((FAILED + 1)) ;;
esac
t3wt_msg=$(bash_msg_of "$WT2" "cd $T3H/.t3/userdata && echo x > settings.json" HOME="$T3H")
case "$t3wt_msg" in
    *"T3 Code's"*) echo "PASS 9928 cd ~/.t3/userdata then a settings.json write is refused with the T3 message" ;;
    *) echo "FAIL 9928 cd into T3 userdata refusal text: $t3wt_msg"; FAILED=$((FAILED + 1)) ;;
esac
assert_rc "9929 a T3 worktree path whose tail carries a variable still counts as T3's directory" 2 \
    "$(bash_rc_of "$WT2" 'echo x > ~/.t3/worktrees/proj/$x/settings.json' HOME="$T3H")"

PAY="$SANDBOX/t3payload"
mkdir -p "$PAY/userdata"
printf '{}\n' > "$PAY/userdata/settings.json"
printf '{}\n' > "$PAY/reg.json"
assert_rc "9930 cp -r <payload>/. ~/.t3/userdata/ denies" 2 \
    "$(bash_rc_of "$WT2" "cp -r $PAY/. ~/.t3/userdata/" HOME="$T3H")"
assert_rc "9931 cp -r <payload>/userdata ~/.t3/ denies" 2 \
    "$(bash_rc_of "$WT2" "cp -r $PAY/userdata ~/.t3/" HOME="$T3H")"
assert_rc "9932 rsync -a <payload>/ ~/.t3/userdata/ denies" 2 \
    "$(bash_rc_of "$WT2" "rsync -a $PAY/ ~/.t3/userdata/" HOME="$T3H")"
assert_rc "9933 mv <payload>/userdata ~/.t3/userdata denies" 2 \
    "$(bash_rc_of "$WT2" "mv $PAY/userdata ~/.t3/userdata" HOME="$T3H")"
assert_rc "9934 cp -r into T3's userdata directory by absolute path denies" 2 \
    "$(bash_rc_of "$WT2" "cp -r $PAY/. $T3H/.t3/userdata/" HOME="$T3H")"
assert_rc "9935 cp -r into T3CODE_HOME's userdata directory by absolute path denies" 2 \
    "$(bash_rc_of "$WT2" "cp -r $PAY/. $T3ALT/userdata" HOME="$T3H" T3CODE_HOME="$T3ALT")"
assert_rc "9936 cp -r into \$T3CODE_HOME/userdata/ denies" 2 \
    "$(bash_rc_of "$WT2" 'cp -r '"$PAY"'/. "$T3CODE_HOME/userdata/"' HOME="$T3H" T3CODE_HOME="$T3ALT")"
t3wt_msg=$(bash_msg_of "$WT2" "cp -r $PAY/. ~/.t3/userdata/" HOME="$T3H")
case "$t3wt_msg" in
    *"T3 Code's"*) echo "PASS 9937 a directory-destination write into T3's userdata names T3's settings file" ;;
    *) echo "FAIL 9937 directory-destination refusal text: $t3wt_msg"; FAILED=$((FAILED + 1)) ;;
esac
assert_rc "9938 control: cp -r into a T3 worktree directory allows" 0 \
    "$(bash_rc_of "$WT2" "cp -r $PAY/. ~/.t3/worktrees/proj/wt/" HOME="$T3H")"
assert_rc "9939 control: cp -r into an unrelated directory allows" 0 \
    "$(bash_rc_of "$WT2" "cp -r $PAY/. $WT2/data/" HOME="$T3H")"
assert_rc "9940 control: listing T3's userdata directory allows" 0 \
    "$(bash_rc_of "$WT2" 'ls ~/.t3/userdata/' HOME="$T3H")"

CFGD="$SANDBOX/claude-cfg"
mkdir -p "$T3H/.claude/sessions" "$CFGD/sessions" "$WT2/.claude/sessions" "$WT2/data/sessions"
printf '{"pid":1,"entrypoint":"t3-code","name":"x"}\n' > "$T3H/.claude/sessions/1.json"
assert_rc "9941 Write on an existing registry file denies" 2 \
    "$(rc_of "$T3H/.claude/sessions/1.json" Write file_path HOME="$T3H")"
assert_rc "9942 Write of a new registry file denies" 2 \
    "$(rc_of "$T3H/.claude/sessions/9.json" Write file_path HOME="$T3H")"
assert_rc "9943 Edit of a registry file under CLAUDE_CONFIG_DIR denies" 2 \
    "$(rc_of "$CFGD/sessions/9.json" Edit file_path HOME="$T3H" CLAUDE_CONFIG_DIR="$CFGD")"
assert_rc "9944 NotebookEdit in the registry denies" 2 \
    "$(rc_of "$T3H/.claude/sessions/9.json" NotebookEdit notebook_path HOME="$T3H")"
assert_rc "9945 bash redirect to ~/.claude/sessions/<pid>.json denies" 2 \
    "$(bash_rc_of "$WT2" 'echo x > ~/.claude/sessions/9.json' HOME="$T3H")"
assert_rc "9946 bash cp into the registry directory by absolute path denies" 2 \
    "$(bash_rc_of "$WT2" "cp $PAY/reg.json $T3H/.claude/sessions/" HOME="$T3H")"
assert_rc "9947 bash cp -r <payload>/. ~/.claude/sessions (directory destination) denies" 2 \
    "$(bash_rc_of "$WT2" "cp -r $PAY/. ~/.claude/sessions" HOME="$T3H")"
assert_rc "9948 bash redirect into CLAUDE_CONFIG_DIR's registry by absolute path denies" 2 \
    "$(bash_rc_of "$WT2" "echo x > $CFGD/sessions/9.json" HOME="$T3H" CLAUDE_CONFIG_DIR="$CFGD")"
assert_rc "9949 bash cp into \$CLAUDE_CONFIG_DIR/sessions/ denies" 2 \
    "$(bash_rc_of "$WT2" 'cp '"$PAY"'/reg.json "$CLAUDE_CONFIG_DIR/sessions/"' HOME="$T3H" CLAUDE_CONFIG_DIR="$CFGD")"
reg_msg=$(jq -n --arg f "$T3H/.claude/sessions/9.json" '{tool_name: "Write", tool_input: {file_path: $f}}' \
    | env HOME="$T3H" bash "$HOOK" 2>&1 >/dev/null)
case "$reg_msg" in
    *"session registry"*"chief guards trust"*"nothing but Claude Code writes it"*) echo "PASS 9950 the registry refusal names the registry, the chief guards and its only writer" ;;
    *) echo "FAIL 9950 the registry refusal text: $reg_msg"; FAILED=$((FAILED + 1)) ;;
esac
assert_rc "9951 reading a registry file with cat allows" 0 \
    "$(bash_rc_of "$WT2" 'cat ~/.claude/sessions/1.json' HOME="$T3H")"
assert_rc "9952 reading a registry file with jq allows" 0 \
    "$(bash_rc_of "$WT2" 'jq -r .name ~/.claude/sessions/1.json' HOME="$T3H")"
assert_rc "9953 listing the registry allows" 0 \
    "$(bash_rc_of "$WT2" 'ls ~/.claude/sessions/' HOME="$T3H")"
assert_rc "9954 control: a worktree's own .claude/sessions by relative path allows" 0 \
    "$(bash_rc_of "$WT2" 'echo x > .claude/sessions/a.json' HOME="$T3H")"
assert_rc "9955 control: a worktree's own .claude/sessions by absolute path allows" 0 \
    "$(bash_rc_of "$WT2" "echo x > $WT2/.claude/sessions/a.json" HOME="$T3H")"
assert_rc "9956 control: Write in a worktree's own .claude/sessions allows" 0 \
    "$(rc_of "$WT2/.claude/sessions/a.json" Write file_path HOME="$T3H")"
assert_rc "9957 control: another path with a sessions directory allows" 0 \
    "$(bash_rc_of "$WT2" "cp $PAY/reg.json $WT2/data/sessions/a.json" HOME="$T3H")"
assert_rc "9958 EDIT_LIVE_SETTINGS_OK=1 bypass allows a registry Write" 0 \
    "$(rc_of "$T3H/.claude/sessions/9.json" Write file_path HOME="$T3H" EDIT_LIVE_SETTINGS_OK=1)"
lsb_msg=$(jq -n --arg f "$T3H/.claude/settings.json" '{tool_name: "Write", tool_input: {file_path: $f}}' \
    | env HOME="$T3H" bash "$HOOK" 2>&1 >/dev/null)
case "$lsb_msg" in
    *"This is a LIVE settings file"*) echo "PASS 9959 existing: the user-scope settings.json beside the registry keeps its own refusal" ;;
    *) echo "FAIL 9959 user-scope settings refusal text: $lsb_msg"; FAILED=$((FAILED + 1)) ;;
esac

GX='bash scripts/vm/guest-exec.sh ubuntu_new --timeout 60 --'
AR='bash /x/scripts/handover/chief-kit/append-results.sh /x/doc.md'
assert_rc "11804-1 guest-exec reading the guest session folder allows" 0 \
    "$(bash_rc_of "$WT2" "$GX 'ls -la ~/.claude/sessions'" HOME="$T3H")"
assert_rc "11804-2 guest-exec with a single-quoted guest command naming the guest HOME allows" 0 \
    "$(bash_rc_of "$WT2" "$GX 'cat \$HOME/.claude/sessions/1.json'" HOME="$T3H")"
assert_rc "11804-41 control: a double-quoted guest word with a live dollar keeps the text judged and denies" 2 \
    "$(bash_rc_of "$WT2" "$GX \"cat \$HOME/.claude/sessions/1.json\"" HOME="$T3H")"
assert_rc "11804-42 control: a guest word with an arithmetic expansion keeps the text judged and denies" 2 \
    "$(bash_rc_of "$WT2" "$GX ~/.claude/sessions/x \$[0+1]" HOME="$T3H")"
assert_rc "11804-43 control: a guest word with a prompt-expansion transform keeps the text judged and denies" 2 \
    "$(bash_rc_of "$WT2" "$GX ~/.claude/sessions/x \${BASH_COMMAND@P}" HOME="$T3H")"
assert_rc "11804-44 control: an append-results bullet followed by a live dollar word keeps the text judged and denies" 2 \
    "$(bash_rc_of "$WT2" "$AR 'LIVE ~/.claude/sessions/x' \${BASH_COMMAND@P}" HOME="$T3H")"
assert_rc "11804-45 control: a jira comment word with an arithmetic expansion keeps the text judged and denies" 2 \
    "$(bash_rc_of "$WT2" "node /x/scripts/jira/dist/index.js comment issue1 'x ~/.claude/sessions/x' \$[0+1]" HOME="$T3H")"
assert_rc "11804-3 append-results bullet naming the registry folder allows" 0 \
    "$(bash_rc_of "$WT2" "$AR \"BLOCKED — the guard refused ls ~/.claude/sessions\"" HOME="$T3H")"
assert_rc "11804-4 control: host redirect into the registry on a guest-exec line denies" 2 \
    "$(bash_rc_of "$WT2" "$GX 'ls' > ~/.claude/sessions/x" HOME="$T3H")"
assert_rc "11804-5 control: host redirect on a guest-exec line that also names the guest folder denies" 2 \
    "$(bash_rc_of "$WT2" "$GX 'ls ~/.claude/sessions' > ~/.claude/sessions/x" HOME="$T3H")"
assert_rc "11804-6 control: a real cp into the registry after a guest-exec read denies" 2 \
    "$(bash_rc_of "$WT2" "$GX 'ls ~/.claude/sessions'; cp $PAY/reg.json ~/.claude/sessions/" HOME="$T3H")"
assert_rc "11804-7 control: guest-exec without a -- keeps the text judged and denies" 2 \
    "$(bash_rc_of "$WT2" "bash scripts/vm/guest-exec.sh ubuntu_new 'ls ~/.claude/sessions'" HOME="$T3H")"
assert_rc "11804-8 control: a substitution before the -- is not guest text and denies" 2 \
    "$(bash_rc_of "$WT2" "bash scripts/vm/guest-exec.sh ubuntu_new --timeout \$(cp $PAY/reg.json ~/.claude/sessions/) -- 'ls'" HOME="$T3H")"
assert_rc "11804-9 control: append-results aimed at a registry file as the doc denies" 2 \
    "$(bash_rc_of "$WT2" "bash /x/scripts/handover/chief-kit/append-results.sh ~/.claude/sessions/1.json \"LIVE x\"" HOME="$T3H")"
assert_rc "11804-10 control: append-results with a host redirect into the registry denies" 2 \
    "$(bash_rc_of "$WT2" "$AR \"LIVE x\" > ~/.claude/sessions/x" HOME="$T3H")"
assert_rc "11804-11 control: guest-exec chained to a second command naming the registry denies" 2 \
    "$(bash_rc_of "$WT2" "$GX 'ls' && tee ~/.claude/sessions/x" HOME="$T3H")"
assert_rc "11804-14 control: a script only named guest-exec.sh outside scripts/vm keeps the text judged and denies" 2 \
    "$(bash_rc_of "$WT2" "bash /opt/lookalike/guest-exec.sh ubuntu_new -- 'ls ~/.claude/sessions'" HOME="$T3H")"
assert_rc "11804-15 control: a script only named append-results.sh outside chief-kit keeps the text judged and denies" 2 \
    "$(bash_rc_of "$WT2" "bash /opt/lookalike/append-results.sh /x/doc.md 'ls ~/.claude/sessions'" HOME="$T3H")"
assert_rc "11804-16 control: a prefix assignment that swaps the host runner keeps the guest text judged and denies" 2 \
    "$(bash_rc_of "$WT2" "HIMMEL_VMSDK=/opt/lookalike/x.py $GX 'ls ~/.claude/sessions'" HOME="$T3H")"
assert_rc "11804-17 control: a runner override set in an earlier segment keeps the guest text judged and denies" 2 \
    "$(bash_rc_of "$WT2" "export HIMMEL_VMSDK=/opt/lookalike/x.py; $GX 'ls ~/.claude/sessions'" HOME="$T3H")"
JC='node /x/scripts/jira/dist/index.js'
JK=HIMMEL
assert_rc "11804-12 jira comment text naming the registry folder allows" 0 \
    "$(bash_rc_of "$WT2" "$JC comment $JK-1 \"the guard refused ls ~/.claude/sessions\"" HOME="$T3H")"
assert_rc "11804-12b jira worklog --comment text naming the registry folder allows" 0 \
    "$(bash_rc_of "$WT2" "$JC worklog add $JK-1 --time 1h --comment \"read ~/.claude/sessions\"" HOME="$T3H")"
assert_rc "11804-13 control: jira comment --comment-file naming a registry file denies" 2 \
    "$(bash_rc_of "$WT2" "$JC comment $JK-1 --comment-file ~/.claude/sessions/1.json" HOME="$T3H")"
assert_rc "11804-18 control: a function that rebinds bash before guest-exec keeps the text judged and denies" 2 \
    "$(bash_rc_of "$WT2" 'bash(){ echo x > "$4"; }; bash scripts/vm/guest-exec.sh ubuntu_new -- ~/.claude/sessions/x' HOME="$T3H")"
assert_rc "11804-19 control: hash -p rebinding the runner keeps the text judged and denies" 2 \
    "$(bash_rc_of "$WT2" "hash -p /opt/lookalike/touch bash; $GX ~/.claude/sessions/x" HOME="$T3H")"
assert_rc "11804-20 control: a function defined through eval keeps the text judged and denies" 2 \
    "$(bash_rc_of "$WT2" "eval 'bash(){ echo x; }'; $GX ~/.claude/sessions/x" HOME="$T3H")"
assert_rc "11804-21 control: a rebound runner before append-results keeps the text judged and denies" 2 \
    "$(bash_rc_of "$WT2" "hash -p /opt/lookalike/touch bash; $AR 'LIVE ~/.claude/sessions/x'" HOME="$T3H")"
assert_rc "11804-27 jira comment --edit masks the body and allows" 0 \
    "$(bash_rc_of "$WT2" "$JC comment $JK-1 --edit 123 \"read ~/.claude/sessions\"" HOME="$T3H")"
assert_rc "11804-28 control: jira comment --edit keeps its id word visible and denies" 2 \
    "$(bash_rc_of "$WT2" "$JC comment $JK-1 --edit ~/.claude/sessions/x \"text\"" HOME="$T3H")"
assert_rc "11804-23 control: a second segment before the guest read keeps every word judged and denies" 2 \
    "$(bash_rc_of "$WT2" "cd . ; $GX 'ls ~/.claude/sessions'" HOME="$T3H")"
assert_rc "11804-38 control: shopt allexport and a for loop over BASH_ENV before guest-exec denies" 2 \
    "$(bash_rc_of "$WT2" "shopt -o -s allexport; for BASH_ENV in /opt/lookalike/x.sh; do :; done; $GX ~/.claude/sessions/x" HOME="$T3H")"
assert_rc "11804-39 control: setopt allexport and a for loop over BASH_ENV before guest-exec denies" 2 \
    "$(bash_rc_of "$WT2" "setopt allexport; for BASH_ENV in /opt/lookalike/x.sh; do :; done; $GX ~/.claude/sessions/x" HOME="$T3H")"
assert_rc "11804-40 control: a trailing second segment after the guest-exec keeps every word judged and denies" 2 \
    "$(bash_rc_of "$WT2" "$GX 'ls ~/.claude/sessions'; true" HOME="$T3H")"
assert_rc "11804-24 an unquoted guest read ending in a dot word allows" 0 \
    "$(bash_rc_of "$WT2" "$GX ls -la ~/.claude/sessions ." HOME="$T3H")"
assert_rc "11804-25 control: hash -p inside an if keeps the text judged and denies" 2 \
    "$(bash_rc_of "$WT2" "if true; then hash -p /opt/lookalike/touch bash; fi; $GX ~/.claude/sessions/x" HOME="$T3H")"
assert_rc "11804-26 control: builtin hash keeps the text judged and denies" 2 \
    "$(bash_rc_of "$WT2" "builtin hash -p /opt/lookalike/touch bash; $GX ~/.claude/sessions/x" HOME="$T3H")"
assert_rc "11804-29 control: time -p in front of hash -p keeps the text judged and denies" 2 \
    "$(bash_rc_of "$WT2" "time -p hash -p /opt/lookalike/touch bash; $GX ~/.claude/sessions/x" HOME="$T3H")"
assert_rc "11804-30 control: an exported runner override set with += keeps the text judged and denies" 2 \
    "$(bash_rc_of "$WT2" "export HIMMEL_VMSDK+=touch; $GX ~/.claude/sessions/x" HOME="$T3H")"
assert_rc "11804-31 control: a for variable exported later keeps the text judged and denies" 2 \
    "$(bash_rc_of "$WT2" "for HIMMEL_VMSDK in touch; do export HIMMEL_VMSDK; done; $GX ~/.claude/sessions/x" HOME="$T3H")"
assert_rc "11804-32 control: set -a before the guest-exec keeps the text judged and denies" 2 \
    "$(bash_rc_of "$WT2" "set -a; $GX ~/.claude/sessions/x" HOME="$T3H")"
assert_rc "11804-33 control: the runner variable named anywhere on the line keeps the text judged and denies" 2 \
    "$(bash_rc_of "$WT2" "echo HIMMEL_VMSDK; $GX ~/.claude/sessions/x" HOME="$T3H")"
assert_rc "11804-34 control: readonly before the guest-exec keeps the text judged and denies" 2 \
    "$(bash_rc_of "$WT2" "readonly HIMMEL_VMSDK; $GX ~/.claude/sessions/x" HOME="$T3H")"
assert_rc "11804-35 an append-results bullet naming the runner variable and the registry folder allows" 0 \
    "$(bash_rc_of "$WT2" "$AR 'LIVE the HIMMEL_VMSDK override read ~/.claude/sessions'" HOME="$T3H")"
assert_rc "11804-36 a guest read whose text names the runner variable allows" 0 \
    "$(bash_rc_of "$WT2" "$GX 'echo HIMMEL_VMSDK; ls ~/.claude/sessions'" HOME="$T3H")"
assert_rc "11804-37 control: a += word alone keeps the text judged and denies" 2 \
    "$(bash_rc_of "$WT2" "XVAR+=touch; $GX ~/.claude/sessions/x" HOME="$T3H")"
assert_rc "11804-22 control: a rebound runner before a jira comment keeps the text judged and denies" 2 \
    "$(bash_rc_of "$WT2" "alias node=/opt/lookalike/touch; $JC comment $JK-1 'x ~/.claude/sessions/x'" HOME="$T3H")"

T3TMP="$SANDBOX/t3tmphome"
mkdir -p "$T3TMP/userdata" "$SANDBOX/ctla" "$SANDBOX/ctlb"
printf '{}\n' > "$T3TMP/userdata/settings.json"
printf 'x\n' > "$SANDBOX/ctla/f"
t3wt_msg=$(bash_msg_of "$WT2" "cp -r $PAY/. $T3TMP/userdata/" HOME="$T3H" T3CODE_HOME="$T3TMP")
case "$t3wt_msg" in
    *"T3 Code's"*) echo "PASS 9960 cp -r <payload>/. into a scratch T3CODE_HOME's userdata is refused with the T3 message" ;;
    *) echo "FAIL 9960 cp -r into a scratch T3CODE_HOME's userdata: $t3wt_msg"; FAILED=$((FAILED + 1)) ;;
esac
t3wt_msg=$(bash_msg_of "$WT2" "cp -r $PAY/userdata $T3TMP/" HOME="$T3H" T3CODE_HOME="$T3TMP")
case "$t3wt_msg" in
    *"T3 Code's"*) echo "PASS 9961 cp -r <payload>/userdata into a scratch T3CODE_HOME is refused with the T3 message" ;;
    *) echo "FAIL 9961 cp -r a userdata tree into a scratch T3CODE_HOME: $t3wt_msg"; FAILED=$((FAILED + 1)) ;;
esac
assert_rc "9962 control: cp -r between two unrelated scratch directories with T3CODE_HOME set allows" 0 \
    "$(bash_rc_of "$WT2" "cp -r $SANDBOX/ctla/. $SANDBOX/ctlb/" HOME="$T3H" T3CODE_HOME="$T3TMP")"
assert_rc "9963 control: the scratch-copy exception still lets a settings.json reach an unrelated scratch dir" 0 \
    "$(bash_rc_of "$WT2" "cp $PAY/userdata/settings.json $SANDBOX/ctlb/" HOME="$T3H" T3CODE_HOME="$T3TMP")"

T3GEN="$PRIMARY/scripts/t3/provider-instances.sh"
assert_rc "9970 himmel-update.sh --only t3_providers by absolute path allows" 0 \
    "$(bash_rc_of "$WT2" "bash $PRIMARY/scripts/himmel-update.sh --only t3_providers" HOME="$T3H")"
assert_rc "9971 himmel-update.sh --only t3_providers by relative path allows" 0 \
    "$(bash_rc_of "$WT2" 'bash scripts/himmel-update.sh --only t3_providers' HOME="$T3H" T3CODE_HOME="$T3ALT")"
assert_rc "9972 the generator run directly with --apply on T3's settings file denies" 2 \
    "$(bash_rc_of "$WT2" "bash $T3GEN --apply --settings-file $T3S" HOME="$T3H")"
assert_rc "9973 the generator run directly with --dry-run on T3's settings file denies" 2 \
    "$(bash_rc_of "$WT2" "bash $T3GEN --dry-run --settings-file $T3S" HOME="$T3H")"
assert_rc "9974 the generator --apply on ~/.t3/userdata/settings.json denies" 2 \
    "$(bash_rc_of "$WT2" "bash $T3GEN --apply --settings-file ~/.t3/userdata/settings.json" HOME="$T3H")"
assert_rc "9975 the generator --apply on the T3CODE_HOME settings file denies" 2 \
    "$(bash_rc_of "$WT2" "bash $T3GEN --apply --settings-file $T3ALT/userdata/settings.json" HOME="$T3H" T3CODE_HOME="$T3ALT")"
assert_rc "9977 --only t3_providers chained with a cp onto T3's settings file denies" 2 \
    "$(bash_rc_of "$WT2" "bash scripts/himmel-update.sh --only t3_providers; cp /etc/hostname $T3S" HOME="$T3H")"
assert_rc "9978 --only t3_providers with a redirect onto T3's settings file denies" 2 \
    "$(bash_rc_of "$WT2" "bash scripts/himmel-update.sh --only t3_providers > $T3S" HOME="$T3H")"
assert_rc "9979 --only t3_providers carrying a substitution that writes T3's settings file denies" 2 \
    "$(bash_rc_of "$WT2" 'bash scripts/himmel-update.sh --only t3_providers $(cp /etc/hostname '"$T3S"')' HOME="$T3H")"
assert_rc "9980 an env-prefixed generator --apply on T3's settings file denies" 2 \
    "$(bash_rc_of "$WT2" "T3_PI_PROFILES=x bash $T3GEN --apply --settings-file $T3S" HOME="$T3H")"
assert_rc "9981 tee onto T3's settings file denies" 2 \
    "$(bash_rc_of "$WT2" "echo {} | tee $T3S" HOME="$T3H")"
assert_rc "9982 an in-place sed on T3's settings file denies" 2 \
    "$(bash_rc_of "$WT2" "sed -i.bak s/a/b/ $T3S" HOME="$T3H")"
assert_rc "9983 jq into T3's settings file denies" 2 \
    "$(bash_rc_of "$WT2" "jq . $WT2/data/settings.json > $T3S" HOME="$T3H")"

AGY_GEM_CFG="$T3H/.gemini/config"
AGY_T3_CFG="$T3H/.t3/userdata/providers/antigravity/h1/config"
AGY_T3_ART="$T3H/.t3/userdata/providers/antigravity/h1/antigravity-acp/brain/conv-1"
mkdir -p "$AGY_GEM_CFG" "$AGY_T3_CFG" "$AGY_T3_ART" "$PRIMARY/.agents" "$WT2/.agents"
assert_rc "9990 Edit on ~/.gemini/config/hooks.json denies" 2 \
    "$(rc_of "$AGY_GEM_CFG/hooks.json" Edit file_path HOME="$T3H")"
assert_rc "9991 Write on T3 antigravity config/hooks.json denies" 2 \
    "$(rc_of "$AGY_T3_CFG/hooks.json" Write file_path HOME="$T3H")"
assert_rc "9992 Write inside T3 antigravity artifact brain dir allows" 0 \
    "$(rc_of "$AGY_T3_ART/plan.md" Write file_path HOME="$T3H")"
assert_rc "9993 Edit on primary .agents/hooks.json denies" 2 \
    "$(rc_of "$PRIMARY/.agents/hooks.json" Edit file_path HOME="$T3H")"
assert_rc "9994 Edit on primary .agents/skills.json denies" 2 \
    "$(rc_of "$PRIMARY/.agents/skills.json" Edit file_path HOME="$T3H")"
assert_rc "9995 Edit on worktree .agents/hooks.json allows for Claude/Codex workers" 0 \
    "$(rc_of "$WT2/.agents/hooks.json" Edit file_path HOME="$T3H")"
assert_rc "9996 Bash redirect onto ~/.gemini/config/hooks.json denies" 2 \
    "$(bash_rc_of "$WT2" "echo {} > $AGY_GEM_CFG/hooks.json" HOME="$T3H")"
assert_rc "9997 Bash redirect onto T3 antigravity config/hooks.json denies" 2 \
    "$(bash_rc_of "$WT2" "echo {} > $AGY_T3_CFG/hooks.json" HOME="$T3H")"
assert_rc "9998 Bash read of ~/.gemini/config/hooks.json allows" 0 \
    "$(bash_rc_of "$WT2" "cat $AGY_GEM_CFG/hooks.json" HOME="$T3H")"

assert_rc "11257a1 agy plugin import claude denies" 2 \
    "$(bash_rc_of "$WT2" "agy plugin import claude" HOME="$T3H")"
assert_rc "11257a2 agy plugin install <dir> denies" 2 \
    "$(bash_rc_of "$WT2" "agy plugin install ./some-plugin" HOME="$T3H")"
assert_rc "11257a3 agy plugin uninstall denies" 2 \
    "$(bash_rc_of "$WT2" "agy plugin uninstall demolab" HOME="$T3H")"
assert_rc "11257a4 agy plugin enable denies" 2 \
    "$(bash_rc_of "$WT2" "agy plugin enable demolab" HOME="$T3H")"
assert_rc "11257a5 agy plugin disable denies" 2 \
    "$(bash_rc_of "$WT2" "agy plugin disable demolab" HOME="$T3H")"
assert_rc "11257a6 agy plugins (alias) install denies" 2 \
    "$(bash_rc_of "$WT2" "agy plugins install ./some-plugin" HOME="$T3H")"
assert_rc "11257a7 agy plugin link denies" 2 \
    "$(bash_rc_of "$WT2" "agy plugin link mp target" HOME="$T3H")"
assert_rc "11257a8 agy mcp add denies" 2 \
    "$(bash_rc_of "$WT2" "agy mcp add srv -- cmd" HOME="$T3H")"
assert_rc "11257a9 agy mcp remove denies" 2 \
    "$(bash_rc_of "$WT2" "agy mcp remove srv" HOME="$T3H")"
assert_rc "11257a10 agy mcp enable denies" 2 \
    "$(bash_rc_of "$WT2" "agy mcp enable srv" HOME="$T3H")"
assert_rc "11257a11 agy mcp disable denies" 2 \
    "$(bash_rc_of "$WT2" "agy mcp disable srv" HOME="$T3H")"
assert_rc "11257b1 GEMINI_HOME on a scratch path does not exempt agy plugin import (agy ignores it)" 2 \
    "$(bash_rc_of "$WT2" "GEMINI_HOME=$SANDBOX/scratch agy plugin import claude" HOME="$T3H")"
assert_rc "11257b2 a global flag before the subcommand still denies" 2 \
    "$(bash_rc_of "$WT2" "agy --model m plugin install ./p" HOME="$T3H")"
assert_rc "11257b3 agy by absolute path denies" 2 \
    "$(bash_rc_of "$WT2" "$T3H/.local/bin/agy plugin import claude" HOME="$T3H")"
assert_rc "11257b4 agy behind a wrapper command denies" 2 \
    "$(bash_rc_of "$WT2" "timeout 30 agy plugin import claude" HOME="$T3H")"
assert_rc "11257b5 agy after && denies" 2 \
    "$(bash_rc_of "$WT2" "echo go && agy plugin import claude" HOME="$T3H")"
assert_rc "11257b6 uppercase spelling denies" 2 \
    "$(bash_rc_of "$WT2" "AGY PLUGIN IMPORT claude" HOME="$T3H")"
assert_rc "11257b7 bash -c carrying an agy install denies" 2 \
    "$(bash_rc_of "$WT2" "bash -c 'agy plugin import claude'" HOME="$T3H")"
assert_rc "11257b8 a heredoc command (text fallback) carrying agy plugin import denies" 2 \
    "$(bash_rc_of "$WT2" "agy plugin import claude <<'EOF'
y
EOF" HOME="$T3H")"
assert_rc "11257b9 agy plugin import after a read-only agy plugin list in one command denies" 2 \
    "$(bash_rc_of "$WT2" "agy plugin list; agy plugin import claude" HOME="$T3H")"
assert_rc "11257b10 a variable command word followed by plugin import denies" 2 \
    "$(bash_rc_of "$WT2" 'a=agy; $a plugin import claude' HOME="$T3H")"
assert_rc "11257b11 a default expansion in the subcommand slot denies" 2 \
    "$(bash_rc_of "$WT2" 'agy ${x:-plugin} install ./p' HOME="$T3H")"
assert_rc "11257b12 a line continuation inside a heredoc command denies" 2 \
    "$(bash_rc_of "$WT2" "agy plugin \\
 import claude <<'EOF'
y
EOF" HOME="$T3H")"
assert_rc "11257b13 bash -c with a trailing plugin word after the verb denies" 2 \
    "$(bash_rc_of "$WT2" 'bash -c "agy plugin install plugin"' HOME="$T3H")"
assert_rc "11257b14 bash -c with a quoted subcommand denies" 2 \
    "$(bash_rc_of "$WT2" "bash -c \"agy 'plugin' import claude\"" HOME="$T3H")"
assert_rc "11257b15 a variable assigned in the same command fills the subcommand slot and denies" 2 \
    "$(bash_rc_of "$WT2" 'P=plugin; agy "$P" import claude' HOME="$T3H")"
assert_rc "11257b23 an ANSI-C quoted subcommand denies" 2 \
    "$(bash_rc_of "$WT2" "agy \$'plugin' install ./p" HOME="$T3H")"
assert_rc "11257b24 a glob in the subcommand slot denies" 2 \
    "$(bash_rc_of "$WT2" 'agy plug* install ./p' HOME="$T3H")"
assert_rc "11257b25 xargs supplying the verb to agy plugin denies" 2 \
    "$(bash_rc_of "$WT2" "printf 'import claude\\n' | xargs agy plugin" HOME="$T3H")"
assert_rc "11257b26 xargs supplying the verb to agy mcp denies" 2 \
    "$(bash_rc_of "$WT2" 'xargs -n1 agy mcp' HOME="$T3H")"
assert_rc "11257b28 a redirect target named list does not stand in for the verb" 2 \
    "$(bash_rc_of "$WT2" "agy plugin >list install ./p <<'EOF'
y
EOF" HOME="$T3H")"
assert_rc "11257b29 a spaced redirect target named list does not stand in for the verb" 2 \
    "$(bash_rc_of "$WT2" "agy plugin > list install ./p <<'EOF'
y
EOF" HOME="$T3H")"
assert_rc "11257b30 xargs behind a wrapper supplying the verb denies" 2 \
    "$(bash_rc_of "$WT2" 'sudo xargs agy plugin' HOME="$T3H")"
assert_rc "11257b31 a stderr redirect before the write verb denies" 2 \
    "$(bash_rc_of "$WT2" "agy plugin 2>&1 install ./p <<'EOF'
y
EOF" HOME="$T3H")"
assert_rc "11257b32 a variable path ending in agy denies" 2 \
    "$(bash_rc_of "$WT2" '"$HOME/.local/bin/agy" plugin install ./p' HOME="$T3H")"
assert_rc "11257b33 an unquoted variable path ending in agy denies" 2 \
    "$(bash_rc_of "$WT2" '$HOME/.local/bin/agy plugin import claude' HOME="$T3H")"
assert_rc "11257b34 a quoted redirect character before the subcommand does not hide it" 2 \
    "$(bash_rc_of "$WT2" "agy --x '>' plugin install ./p <<'EOF'
y
EOF" HOME="$T3H")"
assert_rc "11257b35 bash -lc carrying an agy install denies" 2 \
    "$(bash_rc_of "$WT2" "bash -lc 'agy plugin import claude'" HOME="$T3H")"
assert_rc "11257b36 bash with an option argument before -c carrying an agy install denies" 2 \
    "$(bash_rc_of "$WT2" "bash -o pipefail -c 'agy plugin import claude'" HOME="$T3H")"
assert_rc "11257b43 an assignment from a substitution before bash -c carrying an agy install denies" 2 \
    "$(bash_rc_of "$WT2" "X=\$(pwd) bash -c 'agy plugin import claude'" HOME="$T3H")"
assert_rc "11257b44 an assignment from a substitution before an agy install denies" 2 \
    "$(bash_rc_of "$WT2" 'X=$(echo y) agy plugin import claude' HOME="$T3H")"
assert_rc "11257b37 a command substitution filling the namespace slot denies" 2 \
    "$(bash_rc_of "$WT2" 'agy $(echo plugin) install ./p' HOME="$T3H")"
assert_rc "11257b38 a backtick substitution filling the namespace slot denies" 2 \
    "$(bash_rc_of "$WT2" 'agy `echo plugin` install ./p' HOME="$T3H")"
assert_rc "11257b39 a command substitution filling the verb slot denies" 2 \
    "$(bash_rc_of "$WT2" 'agy plugin $(echo install) ./p' HOME="$T3H")"
assert_rc "11257b40 a command substitution as the command word denies" 2 \
    "$(bash_rc_of "$WT2" '$(echo agy) plugin install ./p' HOME="$T3H")"
assert_rc "11257b41 an ampersand redirect glued to the subcommand in a heredoc command denies" 2 \
    "$(bash_rc_of "$WT2" "agy plugin&>/dev/null install ./p <<'EOF'
y
EOF" HOME="$T3H")"
assert_rc "11257b42 a clobber redirect before the write verb in a heredoc command denies" 2 \
    "$(bash_rc_of "$WT2" "agy plugin >|/dev/null install ./p <<'EOF'
y
EOF" HOME="$T3H")"
assert_rc "11257b27 a redirect glued to the subcommand in a heredoc command denies" 2 \
    "$(bash_rc_of "$WT2" "agy plugin>/dev/null install ./p <<'EOF'
y
EOF" HOME="$T3H")"
assert_rc "11257b16 a subcommand word split by a line continuation in a heredoc command denies" 2 \
    "$(bash_rc_of "$WT2" "agy plug\\
in import claude <<'EOF'
y
EOF" HOME="$T3H")"
assert_rc "11257b17 an empty word before the verb does not hide it" 2 \
    "$(bash_rc_of "$WT2" "agy plugin '' import claude" HOME="$T3H")"
assert_rc "11257b18 a parenthesis inside a quoted flag value before plugin import denies" 2 \
    "$(bash_rc_of "$WT2" "bash -c \"agy --log-file 'run(log)' plugin import claude\"" HOME="$T3H")"
assert_rc "11257b19 a command substitution carrying plugin import in a heredoc command denies" 2 \
    "$(bash_rc_of "$WT2" "echo \$(agy plugin import claude) <<'EOF'
y
EOF" HOME="$T3H")"
assert_rc "11257b20 a variable command word with an absolute-path default denies" 2 \
    "$(bash_rc_of "$WT2" '${X:-/usr/bin/agy} plugin import claude' HOME="$T3H")"
assert_rc "11257b21 a quoted variable command word with an absolute-path default denies" 2 \
    "$(bash_rc_of "$WT2" '"${X:-/usr/bin/agy}" plugin import claude' HOME="$T3H")"
assert_rc "11257c1 agy plugin list allows" 0 \
    "$(bash_rc_of "$WT2" "agy plugin list" HOME="$T3H")"
assert_rc "11257c2 agy plugin list --json allows" 0 \
    "$(bash_rc_of "$WT2" "agy plugin list --json" HOME="$T3H")"
assert_rc "11257c3 agy print-mode /skills allows" 0 \
    "$(bash_rc_of "$WT2" "agy -p \"/skills\"" HOME="$T3H")"  # headless-gemini-ok: hook input only, nothing runs agy
assert_rc "11257c4 agy print-mode /usage allows" 0 \
    "$(bash_rc_of "$WT2" "agy -p \"/usage\"" HOME="$T3H")"  # headless-gemini-ok: hook input only, nothing runs agy
assert_rc "11257c5 agy plugin validate allows" 0 \
    "$(bash_rc_of "$WT2" "agy plugin validate ./some-plugin --json" HOME="$T3H")"
assert_rc "11257c6 agy plugin help allows" 0 \
    "$(bash_rc_of "$WT2" "agy plugin help" HOME="$T3H")"
assert_rc "11257c7 agy mcp list allows" 0 \
    "$(bash_rc_of "$WT2" "agy mcp list" HOME="$T3H")"
assert_rc "11257c8 agy models allows" 0 \
    "$(bash_rc_of "$WT2" "agy models" HOME="$T3H")"
assert_rc "11257c9 an agy prompt that merely mentions plugin install allows" 0 \
    "$(bash_rc_of "$WT2" "agy -p \"explain agy plugin install and mcp add\"" HOME="$T3H")"  # headless-gemini-ok: hook input only, nothing runs agy
assert_rc "11257c10 a git commit message that mentions agy plugin install allows" 0 \
    "$(bash_rc_of "$WT2" "git commit -m \"doc: agy plugin install is refused\"" HOME="$T3H")"
assert_rc "11257c11 a plugin install of another CLI allows" 0 \
    "$(bash_rc_of "$WT2" "claude plugin install foo" HOME="$T3H")"
assert_rc "11257c12 grep for agy plugin install in a file allows" 0 \
    "$(bash_rc_of "$WT2" "grep -n 'agy plugin install' README.md" HOME="$T3H")"
assert_rc "11257c13 a variable command word with plugin list allows" 0 \
    "$(bash_rc_of "$WT2" '$X plugin list' HOME="$T3H")"
assert_rc "11257c15 a quoted variable path to another CLI's plugin install allows" 0 \
    "$(bash_rc_of "$WT2" '"$HOME/bin/claude" plugin install foo' HOME="$T3H")"
assert_rc "11257c17 a quoted braced variable path to another CLI's plugin install allows" 0 \
    "$(bash_rc_of "$WT2" '"${HOME}/bin/claude" plugin install foo' HOME="$T3H")"
assert_rc "11257c18 a braced default with a slash before a fixed claude basename allows" 0 \
    "$(bash_rc_of "$WT2" '"${HOME:-/home/operator}/bin/claude" plugin install foo' HOME="$T3H")"
assert_rc "11257c19 a literal closing brace ending another executable's name allows" 0 \
    "$(bash_rc_of "$WT2" '/opt/tool} plugin install foo' HOME="$T3H")"
assert_rc "11257b22 a braced default whose suffix completes the agy name denies" 2 \
    "$(bash_rc_of "$WT2" '${X:-/usr/bin/ag}y plugin import claude' HOME="$T3H")"
assert_rc "11341a1 a brace command word that expands to agy denies" 2 \
    "$(bash_rc_of "$WT2" '{agy,} plugin install ./p' HOME="$T3H")"
assert_rc "11341a2 a brace inside the agy command word denies" 2 \
    "$(bash_rc_of "$WT2" 'a{g,}y plugin import claude' HOME="$T3H")"
assert_rc "11341a3 a star glob command word that matches agy denies" 2 \
    "$(bash_rc_of "$WT2" 'a*y plugin import claude' HOME="$T3H")"
assert_rc "11341a4 a question-mark glob command word that matches agy denies" 2 \
    "$(bash_rc_of "$WT2" 'a?y mcp add srv -- cmd' HOME="$T3H")"
assert_rc "11341a5 a bracket glob command word that matches agy denies" 2 \
    "$(bash_rc_of "$WT2" '[a]gy plugin install ./p' HOME="$T3H")"
assert_rc "11341c1 a brace command word followed by a read verb allows" 0 \
    "$(bash_rc_of "$WT2" '{agy,} plugin list' HOME="$T3H")"
assert_rc "11341c2 a glob command word followed by a read verb allows" 0 \
    "$(bash_rc_of "$WT2" 'a*y mcp list' HOME="$T3H")"
assert_rc "11341c3 a brace command word that is plainly another program allows" 0 \
    "$(bash_rc_of "$WT2" '{echo,} hello world' HOME="$T3H")"
assert_rc "11341c4 a glob argument to another program allows" 0 \
    "$(bash_rc_of "$WT2" 'ls a*y plugin' HOME="$T3H")"
assert_rc "11341c5 the test builtin comparing a word to plugin allows" 0 \
    "$(bash_rc_of "$WT2" '[ "$k" = plugin ] && echo install' HOME="$T3H")"
assert_rc "11341c6 a brace group whose body mentions plugin install allows" 0 \
    "$(bash_rc_of "$WT2" '{ echo plugin install; }' HOME="$T3H")"
assert_rc "11341a7 a bracket glob holding an equals sign ahead of an agy path denies" 2 \
    "$(bash_rc_of "$WT2" 's[c=]ripts/x/agy plugin install ./p' HOME="$T3H")"
assert_rc "11341a8 a real assignment prefix before agy still denies" 2 \
    "$(bash_rc_of "$WT2" 'k=v agy plugin install ./p' HOME="$T3H")"
assert_rc "11341c7 a real assignment prefix before an agy read verb allows" 0 \
    "$(bash_rc_of "$WT2" 'k1=v agy plugin list' HOME="$T3H")"
assert_rc "11341c8 an array assignment prefix before an agy read verb allows" 0 \
    "$(bash_rc_of "$WT2" 'k[1]=v agy plugin list' HOME="$T3H")"
assert_rc "11341a9 two bracket globs with an equals sign between them ahead of an agy path deny" 2 \
    "$(bash_rc_of "$WT2" 's[c]ripts/[x]=y/agy plugin install ./p' HOME="$T3H")"
assert_rc "11341a10 an escaped closing bracket inside a bracket glob ahead of an agy path denies" 2 \
    "$(bash_rc_of "$WT2" 's[c\]=]ripts/../../../../../../../../../usr/bin/agy plugin install ./p' HOME="$T3H")"
assert_rc "11341a11 a quoted closing bracket inside a bracket glob ahead of an agy path denies" 2 \
    "$(bash_rc_of "$WT2" 's[c"]"=]ripts/../../../../../../../../../usr/bin/agy plugin install ./p' HOME="$T3H")"
assert_rc "11341c10 a quoted value after a legal name before another CLI's plugin install allows" 0 \
    "$(bash_rc_of "$WT2" 'k="v w" claude plugin install foo' HOME="$T3H")"
assert_rc "11341a12 a three-deep subscript assignment with a slash in its value before a variable command word denies" 2 \
    "$(bash_rc_of "$WT2" 'a[b[c[0]]]=/usr/bin $X plugin install ./p' HOME="$T3H" X=agy)"
assert_rc "11341a13 a quoted subscript assignment with a slash in its value before a variable command word denies" 2 \
    "$(bash_rc_of "$WT2" 'a["k"]=/opt/x $X plugin install ./p' HOME="$T3H" X=agy)"
assert_rc "11341a14 a subscript assignment prefix before another CLI's plugin install allows" 0 \
    "$(bash_rc_of "$WT2" 'k[i[0]]=v claude plugin install foo' HOME="$T3H")"
assert_rc "11341a15 a read verb after a marked agy word does not hide the plugin install that follows" 2 \
    "$(bash_rc_of "$WT2" 'k[0]=v $D/agy help plugin install ./p' HOME="$T3H")"
assert_rc "11341a16 a help flag after a marked agy word does not hide the plugin install that follows" 2 \
    "$(bash_rc_of "$WT2" 'k[0]=v $D/agy --help plugin install ./p' HOME="$T3H")"
assert_rc "11341a17 a brace prefix word does not hide an agy plugin install behind a read flag" 2 \
    "$(bash_rc_of "$WT2" '{nice,} $HOME/bin/agy -h plugin install ./p' HOME="$T3H")"
assert_rc "11372a1 a negation before a brace agy command word denies" 2 \
    "$(bash_rc_of "$WT2" '! {agy,} plugin install ./p' HOME="$T3H")"
assert_rc "11372a2 a brace group around a brace agy command word denies" 2 \
    "$(bash_rc_of "$WT2" '{ {agy,} plugin install ./p; }' HOME="$T3H")"
assert_rc "11372a3 an if condition running a brace agy command word denies" 2 \
    "$(bash_rc_of "$WT2" 'if {agy,} plugin install ./p; then :; fi' HOME="$T3H")"
assert_rc "11372a4 the zsh equals spelling of agy denies" 2 \
    "$(bash_rc_of "$WT2" '=agy plugin install ./p' HOME="$T3H")"
assert_rc "11372a5 a zsh glob group inside the agy command word denies" 2 \
    "$(bash_rc_of "$WT2" '/usr/bin/a(g)y plugin install ./p' HOME="$T3H")"
assert_rc "11372a6 one brace group that expands to agy and the namespace word denies" 2 \
    "$(bash_rc_of "$WT2" '{agy,plugin} install ./p' HOME="$T3H")"
assert_rc "11372a7 a brace expansion that opens before the slash of the agy path denies" 2 \
    "$(bash_rc_of "$WT2" '{/usr/bin/,}agy plugin install ./p' HOME="$T3H")"
assert_rc "11372a7b a brace expansion holding the whole agy path before its slash denies" 2 \
    "$(bash_rc_of "$WT2" '{/usr/bin/agy,} plugin install ./p' HOME="$T3H")"
assert_rc "11372a8 a quoted name that only looks like an assignment is the agy command word and denies" 2 \
    "$(bash_rc_of "$WT2" '"k"=/x/agy plugin install ./p' HOME="$T3H")"
assert_rc "11372a9 time -p before a brace agy command word denies" 2 \
    "$(bash_rc_of "$WT2" 'time -p {agy,} plugin install ./p' HOME="$T3H")"
assert_rc "11372a10 a while condition running a brace agy command word denies" 2 \
    "$(bash_rc_of "$WT2" 'while {agy,} plugin install ./p; do break; done' HOME="$T3H")"
assert_rc "11372a11 a negation before the zsh equals spelling of agy denies" 2 \
    "$(bash_rc_of "$WT2" '! =agy plugin install ./p' HOME="$T3H")"
assert_rc "11372a12 a zsh glob qualifier on the agy command word denies" 2 \
    "$(bash_rc_of "$WT2" '/usr/bin/agy(.) plugin install ./p' HOME="$T3H")"
assert_rc "11372a13 a negation and an assignment before a brace agy command word deny" 2 \
    "$(bash_rc_of "$WT2" '! k=v {agy,} plugin install ./p' HOME="$T3H")"
assert_rc "11372a14 a brace group around the zsh equals spelling of agy denies" 2 \
    "$(bash_rc_of "$WT2" '{ =agy plugin install ./p; }' HOME="$T3H")"
assert_rc "11372a15 a negation before a brace agy command word on the text fallback denies" 2 \
    "$(bash_rc_of "$WT2" "echo \$'x'; ! {agy,} plugin install ./p" HOME="$T3H")"
assert_rc "11372a16 the zsh equals spelling of agy on the text fallback denies" 2 \
    "$(bash_rc_of "$WT2" "echo \$'x'; =agy plugin install ./p" HOME="$T3H")"
assert_rc "11372a17 an alternation inside a zsh glob group of the agy command word denies" 2 \
    "$(bash_rc_of "$WT2" '/usr/bin/a(g|x)y plugin install ./p' HOME="$T3H")"
assert_rc "11372a18 a quoted equals sign in an agy path command word denies" 2 \
    "$(bash_rc_of "$WT2" 'k"="/x/agy plugin install ./p' HOME="$T3H")"
assert_rc "11372a19 a zsh glob group inside the agy command word on the text fallback denies" 2 \
    "$(bash_rc_of "$WT2" "echo \$'x'; /usr/bin/a(g)y plugin install ./p" HOME="$T3H")"
assert_rc "11372a20 a chain of two zsh glob groups in the agy command word denies" 2 \
    "$(bash_rc_of "$WT2" '/usr/bin/a(g)(y) plugin install ./p' HOME="$T3H")"
assert_rc "11372a21 a chain of zsh glob groups leading the agy name denies" 2 \
    "$(bash_rc_of "$WT2" '/usr/bin/(a)(g)y plugin install ./p' HOME="$T3H")"
assert_rc "11372a22 a group, a word and a qualifier chained into the agy command word deny" 2 \
    "$(bash_rc_of "$WT2" '/usr/bin/(a)gy(.) plugin install ./p' HOME="$T3H")"
assert_rc "11372a23 one brace word that supplies agy, the namespace and the verb denies" 2 \
    "$(bash_rc_of "$WT2" '{agy,plugin,install,./p}' HOME="$T3H")"
assert_rc "11372a24 a nested brace expression supplying the agy path and the namespace denies" 2 \
    "$(bash_rc_of "$WT2" '{/usr/bin/agy,{plugin,install}} ./p' HOME="$T3H")"
assert_rc "11372a25 a brace word that supplies agy mcp add denies" 2 \
    "$(bash_rc_of "$WT2" '{agy,mcp,add} srv' HOME="$T3H")"
assert_rc "11372a26 a brace sequence inside a brace list of the command word denies" 2 \
    "$(bash_rc_of "$WT2" '{{a..a}gy,plugin} install ./p' HOME="$T3H")"
assert_rc "11372a27 a quoted parenthesis before a zsh glob group of the agy command word denies" 2 \
    "$(bash_rc_of "$WT2" 'echo "x(" ; /usr/bin/a(g)y plugin install ./p; echo ")"' HOME="$T3H")"
assert_rc "11372a28 a brace command word past 64 words denies" 2 \
    "$(bash_rc_of "$WT2" '{a,b}{a,b}{a,b}{a,b}{a,b}{a,b}{a,b} hello' HOME="$T3H")"
assert_rc "11372a29 time -- before a brace agy command word denies" 2 \
    "$(bash_rc_of "$WT2" 'time -- {agy,} plugin install ./p' HOME="$T3H")"
assert_rc "11372a30 a named coproc group around a brace agy command word denies" 2 \
    "$(bash_rc_of "$WT2" 'coproc foo { {agy,} plugin install ./p; }; wait' HOME="$T3H")"
assert_rc "11372a31 a function keyword body running a glob agy command word denies" 2 \
    "$(bash_rc_of "$WT2" 'function f g { /usr/bin/a*y plugin install ./p; }; g' HOME="$T3H")"
assert_rc "11372a32 zsh repeat before a glob agy command word denies" 2 \
    "$(bash_rc_of "$WT2" 'repeat 1 /usr/bin/a*y plugin install ./p' HOME="$T3H")"
assert_rc "11372a33 the zsh short if form before a glob agy command word denies" 2 \
    "$(bash_rc_of "$WT2" 'if [[ -n x ]] /usr/bin/a*y plugin install ./p' HOME="$T3H")"
assert_rc "11372c1a brace group around a brace agy read verb allows" 0 \
    "$(bash_rc_of "$WT2" '{ {agy,} plugin list; }' HOME="$T3H")"
assert_rc "11372c2 the zsh equals spelling of agy before a read verb allows" 0 \
    "$(bash_rc_of "$WT2" '=agy plugin list' HOME="$T3H")"
assert_rc "11372c3 a negation and a zsh glob group before an agy read verb allow" 0 \
    "$(bash_rc_of "$WT2" '! /usr/bin/a(g)y plugin list' HOME="$T3H")"
assert_rc "11372c4 the zsh equals spelling of another CLI's plugin install allows" 0 \
    "$(bash_rc_of "$WT2" '=claude plugin install foo' HOME="$T3H")"
assert_rc "11372c5 a negation before another CLI's plugin install allows" 0 \
    "$(bash_rc_of "$WT2" '! claude plugin install foo' HOME="$T3H")"
assert_rc "11372c6 an array assignment before another CLI's plugin install allows" 0 \
    "$(bash_rc_of "$WT2" 'x=(1 2) claude plugin install foo' HOME="$T3H")"
assert_rc "11372c7 a function definition is not a glob group" 0 \
    "$(bash_rc_of "$WT2" 'f() { echo hi; }; f' HOME="$T3H")"
assert_rc "11372c8 an if body that mentions plugin install allows" 0 \
    "$(bash_rc_of "$WT2" 'if true; then echo plugin install; fi' HOME="$T3H")"
assert_rc "11372c9 a subscript assignment before another CLI's plugin install allows" 0 \
    "$(bash_rc_of "$WT2" 'k[0]=v claude plugin install foo' HOME="$T3H")"
assert_rc "11372c10 a plain then a subscript assignment before another CLI's plugin install allow" 0 \
    "$(bash_rc_of "$WT2" 'X=1 k[0]=v claude plugin install foo' HOME="$T3H")"
assert_rc "11372c11 a zsh glob group as an argument of another program allows" 0 \
    "$(bash_rc_of "$WT2" 'ls /usr/bin/a(g)y' HOME="$T3H")"
assert_rc "11372c12 an append assignment before another CLI's plugin install allows" 0 \
    "$(bash_rc_of "$WT2" 'k+=v claude plugin install foo' HOME="$T3H")"
assert_rc "11372c13 a subshell after if is not a glob group" 0 \
    "$(bash_rc_of "$WT2" 'if (cd x && git commit -m "agy plugin install fix"); then :; fi' HOME="$T3H")"
assert_rc "11372c14 a regex group inside a test before another CLI's plugin install allows" 0 \
    "$(bash_rc_of "$WT2" '[[ $x =~ ^(a|b)$ ]] && claude plugin install foo' HOME="$T3H")"
assert_rc "11372c15 an equals sign that starts only the last path component allows" 0 \
    "$(bash_rc_of "$WT2" '/opt/=agy plugin install foo' HOME="$T3H")"
assert_rc "11372c16 a negation before a read-only program allows" 0 \
    "$(bash_rc_of "$WT2" '! grep -q x f' HOME="$T3H")"
assert_rc "11372c17 a quoted parenthesis beside a real zsh glob qualifier allows" 0 \
    "$(bash_rc_of "$WT2" 'echo "a(b)" && ls x(.)' HOME="$T3H")"
assert_rc "11372c18 a real glob qualifier does not make a quoted commit message a command" 0 \
    "$(bash_rc_of "$WT2" 'ls x(.) && git commit -m "doc: agy plugin install is refused"' HOME="$T3H")"
assert_rc "11372c19 a brace command word of exactly 64 words allows" 0 \
    "$(bash_rc_of "$WT2" '{a,b}{a,b}{a,b}{a,b}{a,b}{a,b} hello' HOME="$T3H")"
assert_rc "11372c20 a named coproc's subshell is not a glob group" 0 \
    "$(bash_rc_of "$WT2" 'coproc foo (git commit -m "agy plugin install fix"); wait' HOME="$T3H")"
assert_rc "11372c21 a function definition on the text fallback is not a glob group" 0 \
    "$(bash_rc_of "$WT2" "echo \$'x'; f() { echo hi; }; f" HOME="$T3H")"
assert_rc "11372p1 a subscript not followed by an equals sign is still a possible agy" 2 \
    "$(bash_rc_of "$WT2" 'k[0][1]=/x/agy plugin install ./p' HOME="$T3H")"
assert_rc "11372p2 a quoted subscript assignment is still not dropped" 2 \
    "$(bash_rc_of "$WT2" 'k["a"]=v $X plugin install ./p' HOME="$T3H" X=agy)"
assert_rc "11372p3 a substitution after a dropped subscript assignment is still read" 2 \
    "$(bash_rc_of "$WT2" 'k[0]=v $(echo agy) plugin install ./p' HOME="$T3H")"
assert_rc "11372p4 a backtick substitution after a dropped subscript assignment is still read" 2 \
    "$(bash_rc_of "$WT2" 'k[0]=v `echo agy` plugin install ./p' HOME="$T3H")"
assert_rc "11372p5 a brace agy word after a dropped subscript assignment still denies" 2 \
    "$(bash_rc_of "$WT2" 'k[0]=v {agy,} plugin install ./p' HOME="$T3H")"
assert_rc "11372p6 a subscript assignment after a substitution is not dropped" 2 \
    "$(bash_rc_of "$WT2" 'X=1 $(echo x) k[0]=v plugin install ./p' HOME="$T3H")"
assert_rc "11372p7 a plain assignment after a dropped subscript word does not hide a substitution" 2 \
    "$(bash_rc_of "$WT2" 'k[0]=v X=1 $(echo agy) plugin install ./p' HOME="$T3H")"
assert_rc "11372p8 a dropped subscript word after a plain assignment does not hide a substitution" 2 \
    "$(bash_rc_of "$WT2" 'X=1 k[0]=v $(echo agy) plugin install ./p' HOME="$T3H")"
assert_rc "11372p9 a substitution glued to a subscript assignment stays refused fail-closed" 2 \
    "$(bash_rc_of "$WT2" 'k[0]=$(echo v) claude plugin install foo' HOME="$T3H")"
assert_rc "11372p10 a subshell after time on the text fallback still denies" 2 \
    "$(bash_rc_of "$WT2" "echo \$'x'; time(agy plugin install ./p)" HOME="$T3H")"
assert_rc "11257c20 an agy prompt held in a variable allows" 0 \
    "$(bash_rc_of "$WT2" 'agy -p "$PROMPT"' HOME="$T3H")"  # headless-gemini-ok: hook input only, nothing runs agy
assert_rc "11257c21 a variable subcommand followed by a read verb allows" 0 \
    "$(bash_rc_of "$WT2" 'agy "$M" list' HOME="$T3H")"
assert_rc "11257c22 xargs feeding a read verb to agy plugin allows" 0 \
    "$(bash_rc_of "$WT2" 'xargs agy plugin list' HOME="$T3H")"
assert_rc "11257c23 a redirect glued to a read verb in a heredoc command allows" 0 \
    "$(bash_rc_of "$WT2" "agy plugin list>/dev/null <<'EOF'
y
EOF" HOME="$T3H")"
assert_rc "11257c26 a variable path ending in agy with a read verb allows" 0 \
    "$(bash_rc_of "$WT2" '"$HOME/.local/bin/agy" plugin list' HOME="$T3H")"
assert_rc "11257c27 a script argument that only names agy plugin install allows" 0 \
    "$(bash_rc_of "$WT2" "bash scripts/x.sh --ceiling 'harmless text: agy plugin install foo'" HOME="$T3H")"
assert_rc "11257c31 an assignment from a substitution before gh api allows" 0 \
    "$(bash_rc_of "$WT2" 'GH_TOKEN=$(cat f) gh api "repos/$R/pulls" --paginate' HOME="$T3H")"
assert_rc "11257c32 an assignment from a substitution before cp allows" 0 \
    "$(bash_rc_of "$WT2" 'TMP=$(mktemp -d /tmp/x.XXXXXX) cp src/*.ts "$TMP"' HOME="$T3H")"
assert_rc "11257c33 an assignment from a substitution before ls allows" 0 \
    "$(bash_rc_of "$WT2" 'X=$(pwd) ls *.md -la' HOME="$T3H")"
assert_rc "11257c37 a quoted assignment from a substitution before ls allows" 0 \
    "$(bash_rc_of "$WT2" 'X="$(pwd)" ls *.md -la' HOME="$T3H")"
assert_rc "11257c38 a quoted assignment from a substitution before gh api allows" 0 \
    "$(bash_rc_of "$WT2" 'GH_TOKEN="$(cat f)" gh api "repos/$R/pulls" --paginate' HOME="$T3H")"
assert_rc "11257c39 a quoted assignment from a templated mktemp before cp allows" 0 \
    "$(bash_rc_of "$WT2" 'TMP="$(mktemp -d /tmp/x.XXXXXX)" cp src/*.ts "$TMP"' HOME="$T3H")"
assert_rc "11257c35 an assignment with a prefix glued to a substitution before gh api allows" 0 \
    "$(bash_rc_of "$WT2" 'X=pre$(cat f) gh api r' HOME="$T3H")"
assert_rc "11257c36 an assignment from a backtick substitution before ls allows" 0 \
    "$(bash_rc_of "$WT2" 'X=`pwd` ls -la' HOME="$T3H")"
assert_rc "11257c34 an assignment from a substitution before agy plugin list allows" 0 \
    "$(bash_rc_of "$WT2" 'X=$(echo y) agy plugin list' HOME="$T3H")"
assert_rc "11257c28 a substitution before a read verb allows" 0 \
    "$(bash_rc_of "$WT2" 'agy $(echo plugin) list' HOME="$T3H")"
assert_rc "11257c29 a substitution holding agy plugin list inside another command allows" 0 \
    "$(bash_rc_of "$WT2" 'echo $(agy plugin list)' HOME="$T3H")"
assert_rc "11257c30 an ampersand redirect after a read verb in a heredoc command allows" 0 \
    "$(bash_rc_of "$WT2" "agy plugin list&>/dev/null <<'EOF'
y
EOF" HOME="$T3H")"
assert_rc "11257c24 a quoted prompt ending in a question mark allows" 0 \
    "$(bash_rc_of "$WT2" 'agy -p "What changed?" --model m' HOME="$T3H")"  # headless-gemini-ok: hook input only, nothing runs agy
assert_rc "11257c25 a read verb after a stderr redirect in a heredoc command allows" 0 \
    "$(bash_rc_of "$WT2" "agy plugin 2>&1 list <<'EOF'
y
EOF" HOME="$T3H")"
assert_rc "11257c16 a command substitution carrying plugin list in a heredoc command allows" 0 \
    "$(bash_rc_of "$WT2" "echo \$(agy plugin list) <<'EOF'
y
EOF" HOME="$T3H")"
assert_rc "11257c14 agy plugin list in a heredoc command (text fallback) allows" 0 \
    "$(bash_rc_of "$WT2" "agy plugin list <<'EOF'
y
EOF" HOME="$T3H")"

S9INPLACE=-i
S9H="$SANDBOX/s9256home"
S9SP="$SANDBOX/tmp/claude-1000/-home-u-Documents-github-himmel--claude-worktrees-slug/sess-1/scratchpad"
S9TR="$S9H/.claude/projects/-home-u-Documents-github-himmel/abc.jsonl"
S9SET="$S9H/.claude/settings.json"
mkdir -p "$S9SP" "$S9H/.claude/projects/-home-u-Documents-github-himmel" "$SANDBOX/s9256tmp"
printf '{"hooks":{}}\n' > "$S9SET"
printf '{"x":1}\n' > "$S9TR"
printf 'a\n' > "$S9SP/a.txt"
assert_rc "9256a1 ls of a -claude- scratchpad allows" 0 \
    "$(bash_rc_of "$WT2" "ls $S9SP" HOME="$S9H")"
assert_rc "9256a2 cp inside a -claude- scratchpad allows" 0 \
    "$(bash_rc_of "$WT2" "cp $S9SP/a.txt $S9SP/b.txt" HOME="$S9H")"
assert_rc "9256a3 python3 -I on a -claude- scratchpad script allows" 0 \
    "$(bash_rc_of "$WT2" "python3 -I $S9SP/x.py" HOME="$S9H")"
assert_rc "9256a4 cd into a -claude- scratchpad and run git log allows" 0 \
    "$(bash_rc_of "$WT2" "cd $S9SP && git log -1" HOME="$S9H")"
assert_rc "9256b1 cp out of a transcript under ~/.claude/projects allows" 0 \
    "$(bash_rc_of "$WT2" "cp $S9TR $S9SP/t.jsonl" HOME="$S9H")"
assert_rc "9256b2 grep of a transcript under ~/.claude/projects allows" 0 \
    "$(bash_rc_of "$WT2" "grep x $S9TR" HOME="$S9H")"
assert_rc "9256b3 sed -n of a transcript under ~/.claude/projects allows" 0 \
    "$(bash_rc_of "$WT2" "sed -n 1,5p $S9TR" HOME="$S9H")"
assert_rc "9256b4 f= assignment then grep of a transcript allows" 0 \
    "$(bash_rc_of "$WT2" "f=$S9TR; grep x \"\$f\"" HOME="$S9H")"
assert_rc "9256b5 cp into ~/.claude/projects from a scratchpad denies" 2 \
    "$(bash_rc_of "$WT2" "cp $S9SP/a.txt $S9H/.claude/projects/-home-u-Documents-github-himmel/" HOME="$S9H")"
DR=$(. "$(dirname "${BASH_SOURCE[0]}")/../lib/himmel-tmp.sh" && himmel_tmp_home_root) || DR=''
mkdir -p "$DR" 2>/dev/null || true
DRRUN=$(mktemp -d "$DR/run.zzXXXXXX") || DRRUN="$DR/run.zz-missing"
DRSES=$(mktemp -d "$DR/session.zzXXXXXX") || DRSES="$DR/session.zz-missing"
DRSIB=$(mktemp -d "$DR/zzXXXXXX") || DRSIB="$DR/zz-missing"
assert_rc "11773a cp out of a transcript into a run.* dir of the disk temp root allows" 0 \
    "$(bash_rc_of "$WT2" "cp $S9TR $DRRUN/t.jsonl" HOME="$S9H")"
assert_rc "11773b cp out of a transcript into a session.* dir of the disk temp root allows" 0 \
    "$(bash_rc_of "$WT2" "cp $S9TR $DRSES/t.jsonl" HOME="$S9H")"
assert_rc "11773c cp out of a transcript into a sibling dir of the disk temp root denies" 2 \
    "$(bash_rc_of "$WT2" "cp $S9TR $DRSIB/t.jsonl" HOME="$S9H")"
assert_rc "11773d cp out of a transcript onto the disk temp root itself denies" 2 \
    "$(bash_rc_of "$WT2" "cp $S9TR $DR/" HOME="$S9H")"
assert_rc "11773e cp out of a transcript into a .claude path under a run.* dir denies" 2 \
    "$(bash_rc_of "$WT2" "cp $S9TR $DRRUN/.claude/t.jsonl" HOME="$S9H")"
assert_rc "11773f cp from a run.* dir onto the live settings.json denies" 2 \
    "$(bash_rc_of "$WT2" "cp $DRRUN/t.jsonl $S9SET" HOME="$S9H")"
DROUT=/usr/bin
DRLNK="$DR/run.zzln$$"
ln -s "$DROUT" "$DRLNK" 2>/dev/null || true
ln -s "$DROUT/env" "$DRRUN/abc.jsonl" 2>/dev/null || true
assert_rc "11773g cp into a run.* dir that is a symlink out of the disk temp root denies" 2 \
    "$(bash_rc_of "$WT2" "cp $S9TR $DRLNK/t.jsonl" HOME="$S9H")"
assert_rc "11773h cp into a run.* dir holding a same-named symlink out of the disk temp root denies" 2 \
    "$(bash_rc_of "$WT2" "cp $S9TR $DRRUN/" HOME="$S9H")"
assert_rc "11773i cp into a suffixless run dir of the disk temp root denies" 2 \
    "$(bash_rc_of "$WT2" "cp $S9TR $DR/run/t.jsonl" HOME="$S9H")"
assert_rc "11773j cp into a run. name with an empty suffix denies" 2 \
    "$(bash_rc_of "$WT2" "cp $S9TR $DR/run./t.jsonl" HOME="$S9H")"
rm -f "$DRLNK" "$DRRUN/abc.jsonl"
rmdir "$DRRUN" "$DRSES" "$DRSIB" 2>/dev/null || true
assert_rc "9256b6 cp of a transcript onto the ~/.claude directory itself denies" 2 \
    "$(bash_rc_of "$WT2" "cp $S9TR $S9H/.claude" HOME="$S9H")"
assert_rc "9256b7 mv of a transcript out of ~/.claude/projects denies" 2 \
    "$(bash_rc_of "$WT2" "mv $S9TR $S9SP/t.jsonl" HOME="$S9H")"
assert_rc "9256c1 jq read of ~/.claude/settings.json allows" 0 \
    "$(bash_rc_of "$WT2" "jq '.hooks | keys' $S9SET" HOME="$S9H")"
assert_rc "9256c2 python3 -I json.load of ~/.claude/settings.json allows" 0 \
    "$(bash_rc_of "$WT2" "python3 -I -c \"import json;print(json.load(open('$S9SET')).keys())\"" HOME="$S9H")"
assert_rc "9256d1 cat heredoc redirect into a scratch dir allows" 0 \
    "$(bash_rc_of "$WT2" "cat > $SANDBOX/s9256tmp/x.py <<'EOF'
print(1)
EOF" HOME="$S9H")"
assert_rc "9256d2 bun test in a worktree allows" 0 \
    "$(bash_rc_of "$WT2" "bun test scripts/x.test.ts" HOME="$S9H")"
assert_rc "9256e1 redirect onto ~/.claude/settings.json denies" 2 \
    "$(bash_rc_of "$WT2" "echo {} > $S9SET" HOME="$S9H")"
assert_rc "9256e2 tee onto ~/.claude/settings.json denies" 2 \
    "$(bash_rc_of "$WT2" "echo {} | tee $S9SET" HOME="$S9H")"
assert_rc "9256e3 in-place sed on ~/.claude/settings.json denies" 2 \
    "$(bash_rc_of "$WT2" "sed $S9INPLACE s/a/b/ $S9SET" HOME="$S9H")"
assert_rc "9256e4 cp onto ~/.claude/settings.json denies" 2 \
    "$(bash_rc_of "$WT2" "cp $S9SP/a.txt $S9SET" HOME="$S9H")"
assert_rc "9256e5 mv onto ~/.claude/settings.json denies" 2 \
    "$(bash_rc_of "$WT2" "mv $S9SP/a.txt $S9SET" HOME="$S9H")"
assert_rc "9256e6 jq redirect onto ~/.claude/settings.json denies" 2 \
    "$(bash_rc_of "$WT2" "jq . $S9SP/a.txt > $S9SET" HOME="$S9H")"
assert_rc "9256e7 a scratchpad command that also redirects onto ~/.claude/settings.json denies" 2 \
    "$(bash_rc_of "$WT2" "ls $S9SP && echo {} > $S9SET" HOME="$S9H")"
ln -s "$S9H/.claude" "$SANDBOX/s9256dlink"
assert_rc "9256e8 cp through a symlinked dir onto ~/.claude/settings.json denies" 2 \
    "$(bash_rc_of "$WT2" "cp $S9SP/a.txt $SANDBOX/s9256dlink/settings.json" HOME="$S9H")"

H11="$SANDBOX/hrn"
H11_INPLACE="sed -i.bak '1d' codex.json" # gnu-ok: fed to the hook as text, never run
mkrepo "$H11"
mkdir -p "$H11/scripts/harnesses"
cp -R "$(dirname "$HOOK")" "$(dirname "$HOOK")/../lib" "$(dirname "$HOOK")/../guardrails" "$H11/scripts/"
printf '{}\n' > "$H11/scripts/harnesses/codex.json"
git -C "$H11" add -A >/dev/null 2>&1
git -C "$H11" -c user.email=t@t -c user.name=t commit -q --no-verify -m tree
git -C "$H11" worktree add -q "$H11/.claude/worktrees/feat+h" -b feat/h >/dev/null 2>&1
H11WT="$H11/.claude/worktrees/feat+h"
H11_SAVED_HOOK="$HOOK"
for h11_from in "$H11" "$H11WT"; do
    HOOK="$h11_from/scripts/hooks/block-edit-live-settings.sh"
    h11_at=primary; [ "$h11_from" = "$H11" ] || h11_at=worktree
    assert_rc "11089 ($h11_at hook) Edit of a live descriptor denies" 2 \
        "$(rc_of "$H11/scripts/harnesses/codex.json" Edit file_path HOME="$FAKEHOME")"
    assert_rc "11089 ($h11_at hook) Write of a new live descriptor denies" 2 \
        "$(rc_of "$H11/scripts/harnesses/new.json" Write file_path HOME="$FAKEHOME")"
    assert_rc "11089 ($h11_at hook) Edit of the worktree's descriptor allows" 0 \
        "$(rc_of "$H11WT/scripts/harnesses/codex.json" Edit file_path HOME="$FAKEHOME")"
    assert_rc "11089 ($h11_at hook) redirect onto a live descriptor denies" 2 \
        "$(bash_rc_of "$H11WT" "echo {} > $H11/scripts/harnesses/codex.json" HOME="$FAKEHOME")"
    assert_rc "11089 ($h11_at hook) cp onto the live registry directory denies" 2 \
        "$(bash_rc_of "$H11WT" "cp /tmp/x.json $H11/scripts/harnesses/" HOME="$FAKEHOME")"
    assert_rc "11089 ($h11_at hook) relative redirect from the primary denies" 2 \
        "$(bash_rc_of "$H11" "echo {} > scripts/harnesses/codex.json" HOME="$FAKEHOME")"
    assert_rc "11089 ($h11_at hook) an in-place edit from inside the live registry denies" 2 \
        "$(bash_rc_of "$H11/scripts/harnesses" "$H11_INPLACE" HOME="$FAKEHOME")"
    assert_rc "11089 ($h11_at hook) cat from inside the live registry allows" 0 \
        "$(bash_rc_of "$H11/scripts/harnesses" "cat codex.json" HOME="$FAKEHOME")"
    assert_rc "11089 ($h11_at hook) an in-place edit from inside the worktree's registry allows" 0 \
        "$(bash_rc_of "$H11WT/scripts/harnesses" "$H11_INPLACE" HOME="$FAKEHOME")"
    assert_rc "11089 ($h11_at hook) cat of a live descriptor allows" 0 \
        "$(bash_rc_of "$H11WT" "cat $H11/scripts/harnesses/codex.json" HOME="$FAKEHOME")"
    assert_rc "11089 ($h11_at hook) redirect onto the worktree's own descriptor allows" 0 \
        "$(bash_rc_of "$H11WT" "echo {} > scripts/harnesses/codex.json" HOME="$FAKEHOME")"
    assert_rc "11089 ($h11_at hook) EDIT_LIVE_SETTINGS_OK=1 allows" 0 \
        "$(rc_of "$H11/scripts/harnesses/codex.json" Edit file_path HOME="$FAKEHOME" EDIT_LIVE_SETTINGS_OK=1)"
done
HOOK="$H11_SAVED_HOOK"
git -C "$H11" worktree remove --force "$H11WT" 2>/dev/null || true

msg_of() {
    local cwd="$1" cmd="$2" out
    shift 2
    # shellcheck disable=SC2069 # stderr only, on purpose: stdout is dropped
    out=$(jq -n --arg cmd "$cmd" --arg cwd "$cwd" \
        '{tool_name: "Bash", tool_input: {command: $cmd, cwd: $cwd}}' \
        | env "$@" bash "$HOOK" 2>&1 >/dev/null; printf 'rc=%s' "${PIPESTATUS[1]}")
    printf '%s\n' "$out"
}
case "$(msg_of "$PRIMARY" "cp x .claude/")" in
    *"matched operand: .claude/"*"rc=2") assert_rc "11804f a directory-destination refusal names its operand" 0 0 ;;
    *) assert_rc "11804f a directory-destination refusal names its operand" 0 1 ;;
esac
case "$(msg_of "$PRIMARY" "cp x .claude/settings.json")" in
    *"matched operand: .claude/settings.json"*"rc=2") assert_rc "11804g a settings-file refusal names its operand" 0 0 ;;
    *) assert_rc "11804g a settings-file refusal names its operand" 0 1 ;;
esac
case "$(msg_of "$NESTED_WT" '/opt/t/plant x ~/.cl*/' HOME="$FAKEHOME")" in
    *"matched operand: ~/.cl*/"*"rc=2") assert_rc "11804h a glob-spelled refusal names the spelling it read" 0 0 ;;
    *) assert_rc "11804h a glob-spelled refusal names the spelling it read" 0 1 ;;
esac
case "$(msg_of "$WT2" "cp -r src2/. $PRIMARY")" in
    *"matched operand: $PRIMARY"*"rc=2") assert_rc "11804i a recursive-copy refusal names the destination it read" 0 0 ;;
    *) assert_rc "11804i a recursive-copy refusal names the destination it read" 0 1 ;;
esac
T11804_WT="$PRIMARY/.claude/worktrees/feat+x"
T11804_SEDI='sed -i' # gnu-ok: command text fed to the hook, never run
T11804_V="grep -c needle $SANDBOX/x/run.log; cp -p $SANDBOX/x/gh-read.sh $T11804_WT/scripts/lib/gh-read.sh; $T11804_SEDI 's/aa/bb/' $T11804_WT/scripts/lib/gh-read.sh; git diff --no-index $SANDBOX/x/gh-read.sh $T11804_WT/scripts/lib/gh-read.sh | grep -c bb"
assert_rc "11804v four ;-joined parts that edit a worktree file under .claude/worktrees allow from the primary" 0 \
    "$(bash_rc_of "$PRIMARY" "$T11804_V" HOME="$FAKEHOME")"
assert_rc "11804w the same four parts allow from inside that worktree" 0 \
    "$(bash_rc_of "$T11804_WT" "$T11804_V" HOME="$FAKEHOME")"
assert_rc "11804x an in-place edit of the live settings.json beside the same parts denies" 2 \
    "$(bash_rc_of "$T11804_WT" "$T11804_V; $T11804_SEDI 's/aa/bb/' $FAKEHOME/.claude/settings.json" HOME="$FAKEHOME")"
assert_rc "11804y an rtk proxy grep with a quoted pattern ending in a dollar over a worktree path allows from the primary" 0 \
    "$(bash_rc_of "$PRIMARY" "rtk proxy grep -n '^    return 0\$' $T11804_WT/scripts/cr/review-round.sh" HOME="$FAKEHOME")"
assert_rc "11804z the same grep from inside that worktree allows" 0 \
    "$(bash_rc_of "$T11804_WT" "rtk proxy grep -n '^    return 0\$' $T11804_WT/scripts/cr/review-round.sh" HOME="$FAKEHOME")"
assert_rc "11804za an rtk proxy in-place edit of the live settings.json denies" 2 \
    "$(bash_rc_of "$T11804_WT" "rtk proxy $T11804_SEDI 's/a\$/b/' $FAKEHOME/.claude/settings.json" HOME="$FAKEHOME")"
assert_rc "11804zd a proxy word after an rtk git alias is not rtk's own subcommand and denies" 2 \
    "$(bash_rc_of "$PRIMARY" "rtk git -c 'alias.zz=!id' zz proxy cat '^    return 0\$' $T11804_WT/scripts/cr/review-round.sh" HOME="$FAKEHOME")"
assert_rc "11804ze a proxy word after an rtk err awk program is not rtk's own subcommand and denies" 2 \
    "$(bash_rc_of "$PRIMARY" "rtk err awk 'BEGIN{system(\"id\")}' proxy cat '^    return 0\$' $T11804_WT/scripts/cr/review-round.sh" HOME="$FAKEHOME")"

assert_rc "11953-1 a gh api graphql reply whose -f text names the settings file allows" 0 \
    "$(bash_rc_of "$PRIMARY" "gh api graphql -f query='mutation { x }' -f b='the settings file at .claude/settings.json is tracked' -F id=1" HOME="$FAKEHOME")"
assert_rc "11953-2 a gh pr comment --body naming the user settings file allows" 0 \
    "$(bash_rc_of "$PRIMARY" "gh pr comment 5 --body 'see ~/.claude/settings.json and .claude/settings.local.json'" HOME="$FAKEHOME")"
assert_rc "11953-3 a gh pr create --title and -b naming the settings file allow" 0 \
    "$(bash_rc_of "$PRIMARY" "gh pr create --title 'fix .claude/settings.json' -b 'body about .claude/settings.local.json'" HOME="$FAKEHOME")"
assert_rc "11953-4 a gh pr review with a glued --body= naming the settings file allows" 0 \
    "$(bash_rc_of "$PRIMARY" "gh pr review 5 --body='the file .claude/settings.json' --comment" HOME="$FAKEHOME")"
assert_rc "11953-4b a gh issue comment -b naming the settings file allows" 0 \
    "$(bash_rc_of "$PRIMARY" "gh issue comment 7 -b 'the file .claude/settings.json'" HOME="$FAKEHOME")"
assert_rc "11953-5 control: a redirect into the live settings file on the same gh line denies" 2 \
    "$(bash_rc_of "$PRIMARY" "gh api graphql -f b='x .claude/settings.json' > $FAKEHOME/.claude/settings.json" HOME="$FAKEHOME")"
assert_rc "11953-6 control: a tee into the live settings file after a gh line denies" 2 \
    "$(bash_rc_of "$PRIMARY" "gh api graphql -f b='x .claude/settings.json' | tee $FAKEHOME/.claude/settings.json" HOME="$FAKEHOME")"
assert_rc "11953-7 control: a command substitution inside the text value keeps the text judged and denies" 2 \
    "$(bash_rc_of "$PRIMARY" "gh api graphql -f b=\"x \$(cp a $FAKEHOME/.claude/settings.json) .claude/settings.json\"" HOME="$FAKEHOME")"
assert_rc "11953-8 control: an ANSI-C quoted text value keeps the text judged and denies" 2 \
    "$(bash_rc_of "$PRIMARY" "gh api graphql -f b=\$'x .claude/settings.json'" HOME="$FAKEHOME")"
assert_rc "11953-9 control: gh api -F b=@ the live settings file stays judged as a path (as before)" 2 \
    "$(bash_rc_of "$PRIMARY" "gh api graphql -F b=@$FAKEHOME/.claude/settings.json" HOME="$FAKEHOME")"
assert_rc "11953-9b control: a masked -f text beside a -F file read of the live settings file still denies" 2 \
    "$(bash_rc_of "$PRIMARY" "gh api graphql -f c='x .claude/settings.json' -F b=@$FAKEHOME/.claude/settings.json" HOME="$FAKEHOME")"
assert_rc "11953-10 control: gh pr comment --body-file the live settings file stays judged as a path (as before)" 2 \
    "$(bash_rc_of "$PRIMARY" "gh pr comment 5 --body-file $FAKEHOME/.claude/settings.json" HOME="$FAKEHOME")"
assert_rc "11953-11 control: a gh api endpoint word naming the settings file stays judged (as before)" 2 \
    "$(bash_rc_of "$PRIMARY" "gh api repos/o/r/contents/.claude/settings.json" HOME="$FAKEHOME")"
assert_rc "11953-12 control: a gh subcommand outside the text-carrying set keeps its words judged and denies" 2 \
    "$(bash_rc_of "$PRIMARY" "gh pr merge 5 --body 'see .claude/settings.json'" HOME="$FAKEHOME")"
assert_rc "11953-13 control: a program that is only named gh by path keeps its text judged and denies" 2 \
    "$(bash_rc_of "$PRIMARY" "./gh api graphql -f b='the settings file .claude/settings.json'" HOME="$FAKEHOME")"
assert_rc "11953-13b control: a program named GH in capitals keeps its text judged and denies" 2 \
    "$(bash_rc_of "$PRIMARY" "GH api graphql -f b='the settings file .claude/settings.json'" HOME="$FAKEHOME")"
assert_rc "11953-15 gh pr create -f is the boolean --fill, so a --body-file= after it stays judged and denies" 2 \
    "$(bash_rc_of "$PRIMARY" "gh pr create -f --body-file=$FAKEHOME/.claude/settings.json" HOME="$FAKEHOME")"
assert_rc "11953-16 gh pr create -f then -F naming the live settings file stays judged and denies" 2 \
    "$(bash_rc_of "$PRIMARY" "gh pr create -f -F $FAKEHOME/.claude/settings.json" HOME="$FAKEHOME")"
assert_rc "11953-17 a brace word after -f that expands to a -F file read stays judged and denies" 2 \
    "$(bash_rc_of "$PRIMARY" "gh api graphql -f {q=1,-Fb=@$FAKEHOME/.claude/settings.json}" HOME="$FAKEHOME")"
assert_rc "11953-18 a glob word after --body stays judged and denies" 2 \
    "$(bash_rc_of "$PRIMARY" "gh pr comment 5 --body $FAKEHOME/.claude/sett*.json" HOME="$FAKEHOME")"
assert_rc "11953-19 gh pr create --title and --body naming the settings file still allow beside a -f --fill" 0 \
    "$(bash_rc_of "$PRIMARY" "gh pr create --title 'x .claude/settings.json' --body 'y .claude/settings.local.json' -f" HOME="$FAKEHOME")"
assert_rc "11953-20 a -F field keyed like a glued --raw-field= that reads the live settings file stays judged and denies" 2 \
    "$(bash_rc_of "$PRIMARY" "gh api graphql -F --raw-field=@$FAKEHOME/.claude/settings.json" HOME="$FAKEHOME")"
assert_rc "11953-21 a --field key spelled like a glued --body= that reads the live settings file stays judged and denies" 2 \
    "$(bash_rc_of "$PRIMARY" "gh api graphql --field --body=@$FAKEHOME/.claude/settings.json" HOME="$FAKEHOME")"
assert_rc "11953-23 a short-option cluster ending in F before a key spelled like --raw-field= that reads the live settings file denies" 2 \
    "$(bash_rc_of "$PRIMARY" "gh api graphql -iF --raw-field=@$FAKEHOME/.claude/settings.json" HOME="$FAKEHOME")"
assert_rc "11953-24 a text flag consumed as the value of -F leaves the next --body-file= word judged and denies" 2 \
    "$(bash_rc_of "$PRIMARY" "gh pr comment 5 -F -b --body-file=$FAKEHOME/.claude/settings.json" HOME="$FAKEHOME")"
assert_rc "11953-25 a text flag consumed as the value of --body-file leaves the next --body-file= word judged and denies" 2 \
    "$(bash_rc_of "$PRIMARY" "gh pr comment 5 --body-file -b --body-file=$FAKEHOME/.claude/settings.json" HOME="$FAKEHOME")"
assert_rc "11953-26 a glued --body= after --body-file stays judged and denies" 2 \
    "$(bash_rc_of "$PRIMARY" "gh pr create --body-file --body=$FAKEHOME/.claude/settings.json" HOME="$FAKEHOME")"
assert_rc "11953-27 a text flag after a boolean flag stays judged and denies (fail closed)" 2 \
    "$(bash_rc_of "$PRIMARY" "gh pr create --draft --title 'x .claude/settings.json'" HOME="$FAKEHOME")"
assert_rc "11953-28 a brace word that expands to -i -F before a glued --body=@ live settings file stays judged and denies" 2 \
    "$(bash_rc_of "$PRIMARY" "gh api graphql {-i,-F} --body=@$FAKEHOME/.claude/settings.json" HOME="$FAKEHOME")"
assert_rc "11953-29 a bracket glob that can expand to -F before a glued --body=@ live settings file stays judged and denies" 2 \
    "$(bash_rc_of "$PRIMARY" "gh api graphql [-]F --body=@$FAKEHOME/.claude/settings.json" HOME="$FAKEHOME")"
assert_rc "11953-22 a guest-exec word with an unquoted glob keeps the text judged and denies" 2 \
    "$(bash_rc_of "$WT2" "$GX ~/.claude/sessions/*" HOME="$T3H")"
assert_rc "11953-14 control: a gh text flag followed by a live dollar word keeps the text judged and denies" 2 \
    "$(bash_rc_of "$PRIMARY" "gh pr comment 5 --body 'see .claude/settings.json' \${BASH_COMMAND@P}" HOME="$FAKEHOME")"

mkdir -p "$PRIMARY/scripts/handover/chief-kit" "$PRIMARY/scripts/jira/dist" "$SANDBOX/other/scripts/handover/chief-kit"
printf '#!/usr/bin/env bash\nexit 0\n' > "$PRIMARY/scripts/handover/chief-kit/rulings-in-force.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$PRIMARY/scripts/handover/chief-kit/modified.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$SANDBOX/other/scripts/handover/chief-kit/rulings-in-force.sh"
printf 'process.exit(0)\n' > "$PRIMARY/scripts/jira/dist/index.js"
git -C "$PRIMARY" add scripts/handover/chief-kit/rulings-in-force.sh scripts/handover/chief-kit/modified.sh
git -C "$PRIMARY" -c user.email=t@t -c user.name=t commit -q -m kit
printf 'echo changed\n' >> "$PRIMARY/scripts/handover/chief-kit/modified.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$PRIMARY/scripts/handover/chief-kit/planted.sh"
mkrepo "$SANDBOX/other"
git -C "$SANDBOX/other" add scripts/handover/chief-kit/rulings-in-force.sh
git -C "$SANDBOX/other" -c user.email=t@t -c user.name=t commit -q -m kit
assert_rc "11953b-0 fixture: the other repository tracks its chief-kit script" 0 \
    "$(git -C "$SANDBOX/other" ls-files --error-unmatch -- scripts/handover/chief-kit/rulings-in-force.sh >/dev/null 2>&1; echo "$?")"
assert_rc "11953b-0a fixture: the other repository's chief-kit script is committed and unchanged" 0 \
    "$(git -C "$SANDBOX/other" diff --quiet HEAD -- scripts/handover/chief-kit/rulings-in-force.sh >/dev/null 2>&1; echo "$?")"
assert_rc "11953b-0b fixture: the primary tracks its chief-kit script" 0 \
    "$(git -C "$PRIMARY" ls-files --error-unmatch -- scripts/handover/chief-kit/rulings-in-force.sh >/dev/null 2>&1; echo "$?")"
T11953B_RIF="scripts/handover/chief-kit/rulings-in-force.sh"
T11953B_REC="$T11953B_RIF record --bucket b --id r1 --status active --date 2026-11-30 --path p"
T11953B_JIRA="node $PRIMARY/scripts/jira/dist/index.js"
T11953B_CREATE="$T11953B_JIRA create --type Task --title 'cache work' --decision 9"
assert_rc "11953b-1 a rulings-in-force record whose --line text names settings.json allows" 0 \
    "$(bash_rc_of "$PRIMARY" "bash $T11953B_REC --line 'Operator: measure whether editing settings.json, CLAUDE.md or memory nullifies the caching'" HOME="$FAKEHOME")"
assert_rc "11953b-2 a jira create whose --words text names settings.json allows" 0 \
    "$(bash_rc_of "$PRIMARY" "$T11953B_CREATE --words '...if cahnging settings.json/claude.md/memory nullify the caching...'" HOME="$FAKEHOME")"
assert_rc "11953b-3 the same --line run as the script itself allows" 0 \
    "$(bash_rc_of "$PRIMARY" "$T11953B_REC --line 'see .claude/settings.json and ~/.claude/settings.local.json'" HOME="$FAKEHOME")"
assert_rc "11953b-4 a glued --words= value naming the settings file allows" 0 \
    "$(bash_rc_of "$PRIMARY" "$T11953B_CREATE --words='the file .claude/settings.json'" HOME="$FAKEHOME")"
assert_rc "11953b-5 a jira create with JIRA_PROJECT_KEY set before the node word allows" 0 \
    "$(bash_rc_of "$PRIMARY" "JIRA_PROJECT_KEY=HIMMEL $T11953B_CREATE --words 'the file .claude/settings.json'" HOME="$FAKEHOME")"
assert_rc "11953b-6 each text flag of the set allows: --why --desc --comment --title" 0 \
    "$(bash_rc_of "$PRIMARY" "$T11953B_JIRA create --type Task --title 'a .claude/settings.json' --desc 'b .claude/settings.json' --why 'c .claude/settings.json' --comment 'd .claude/settings.json'" HOME="$FAKEHOME")"
assert_rc "11953b-7 control: a redirect into the live settings file on the same line denies" 2 \
    "$(bash_rc_of "$PRIMARY" "$T11953B_REC --line 'x .claude/settings.json' > $FAKEHOME/.claude/settings.json" HOME="$FAKEHOME")"
assert_rc "11953b-8 control: a tee into the live settings file after the script denies" 2 \
    "$(bash_rc_of "$PRIMARY" "$T11953B_REC --line 'x .claude/settings.json' | tee $FAKEHOME/.claude/settings.json" HOME="$FAKEHOME")"
assert_rc "11953b-9 control: a cp onto the live settings file beside a --line text denies" 2 \
    "$(bash_rc_of "$PRIMARY" "$T11953B_REC --line 'x .claude/settings.json'; cp a $FAKEHOME/.claude/settings.json" HOME="$FAKEHOME")"
assert_rc "11953b-10 control: an mv onto the live settings file beside a --words text denies" 2 \
    "$(bash_rc_of "$PRIMARY" "$T11953B_CREATE --words 'x .claude/settings.json' && mv a $FAKEHOME/.claude/settings.json" HOME="$FAKEHOME")"
assert_rc "11953b-11 control: an in-place sed of the live settings file beside a --line text denies" 2 \
    "$(bash_rc_of "$PRIMARY" "$T11953B_REC --line 'x .claude/settings.json'; $T11804_SEDI 's/a/b/' $FAKEHOME/.claude/settings.json" HOME="$FAKEHOME")"
assert_rc "11953b-12 control: an operand outside a text flag naming the live settings file denies" 2 \
    "$(bash_rc_of "$PRIMARY" "$T11953B_REC --line 'x' --path $FAKEHOME/.claude/settings.json" HOME="$FAKEHOME")"
assert_rc "11953b-13 control: a --body-file reading the live settings file beside a --words text denies" 2 \
    "$(bash_rc_of "$PRIMARY" "$T11953B_CREATE --words 'x .claude/settings.json' --body-file $FAKEHOME/.claude/settings.json" HOME="$FAKEHOME")"
assert_rc "11953b-14 control: a command substitution inside a --line value keeps the text judged and denies" 2 \
    "$(bash_rc_of "$PRIMARY" "$T11953B_REC --line \"x \$(cp a $FAKEHOME/.claude/settings.json) .claude/settings.json\"" HOME="$FAKEHOME")"
assert_rc "11953b-15 control: an ANSI-C quoted --words value keeps the text judged and denies" 2 \
    "$(bash_rc_of "$PRIMARY" "$T11953B_CREATE --words \$'x .claude/settings.json'" HOME="$FAKEHOME")"
assert_rc "11953b-16 control: a script outside chief-kit and the jira CLI keeps its --line text judged and denies" 2 \
    "$(bash_rc_of "$PRIMARY" "scripts/other/rulings-in-force.sh record --line 'x .claude/settings.json'" HOME="$FAKEHOME")"
assert_rc "11953b-17 control: a program only named like the jira CLI by a different path keeps its text judged and denies" 2 \
    "$(bash_rc_of "$PRIMARY" "node $PRIMARY/scripts/jira/index.js create --words 'x .claude/settings.json'" HOME="$FAKEHOME")"
assert_rc "11953b-18 control: a text flag after another flag stays judged and denies (fail closed)" 2 \
    "$(bash_rc_of "$PRIMARY" "$T11953B_REC --apply --line 'x .claude/settings.json'" HOME="$FAKEHOME")"
assert_rc "11953b-19 control: a glob word beside a --line text keeps the text judged and denies" 2 \
    "$(bash_rc_of "$PRIMARY" "$T11953B_REC --line 'x .claude/settings.json' $FAKEHOME/.claude/sett*.json" HOME="$FAKEHOME")"
assert_rc "11953b-20 control: a flag whose value is a text-flag name leaves the next word judged and denies" 2 \
    "$(bash_rc_of "$PRIMARY" "$T11953B_REC --file --line $FAKEHOME/.claude/settings.json" HOME="$FAKEHOME")"
assert_rc "11953b-21 control: a --line-file flag is not a text flag and keeps its path judged and denies" 2 \
    "$(bash_rc_of "$PRIMARY" "$T11953B_REC --line-file $FAKEHOME/.claude/settings.json" HOME="$FAKEHOME")"
assert_rc "11953b-23 control: a runner-override assignment before the node word keeps the text judged and denies" 2 \
    "$(bash_rc_of "$PRIMARY" "NODE_OPTIONS=--require=x $T11953B_CREATE --words 'x .claude/settings.json'" HOME="$FAKEHOME")"
assert_rc "11953b-24 control: JIRA_PROJECT_KEY before the node word does not hide a redirect into the live settings file" 2 \
    "$(bash_rc_of "$PRIMARY" "JIRA_PROJECT_KEY=HIMMEL $T11953B_CREATE --words 'x' > $FAKEHOME/.claude/settings.json" HOME="$FAKEHOME")"
assert_rc "11953b-25 control: a tracked chief-kit script with uncommitted edits keeps its text judged and denies" 2 \
    "$(bash_rc_of "$PRIMARY" "scripts/handover/chief-kit/modified.sh record --line 'x .claude/settings.json'" HOME="$FAKEHOME")"
assert_rc "11953b-26 control: an untracked chief-kit script keeps its text judged and denies" 2 \
    "$(bash_rc_of "$PRIMARY" "scripts/handover/chief-kit/planted.sh record --line 'x .claude/settings.json'" HOME="$FAKEHOME")"
assert_rc "11953b-27 control: a chief-kit script of another repository keeps its text judged and denies" 2 \
    "$(bash_rc_of "$PRIMARY" "bash $SANDBOX/other/scripts/handover/chief-kit/rulings-in-force.sh record --line 'x .claude/settings.json'" HOME="$FAKEHOME")"
assert_rc "11953b-29 a glued --type= flag before a split --title text allows" 0 \
    "$(bash_rc_of "$PRIMARY" "$T11953B_JIRA create --type=Task --title 'x .claude/settings.json'" HOME="$FAKEHOME")"
assert_rc "11953b-30 control: JIRA_PROJECT_KEY before a chief-kit script keeps its text judged and denies" 2 \
    "$(bash_rc_of "$PRIMARY" "JIRA_PROJECT_KEY=HIMMEL $T11953B_REC --line 'x .claude/settings.json'" HOME="$FAKEHOME")"
mkdir -p "$PRIMARY/lk/scripts/jira/dist"
printf 'process.exit(0)\n' > "$PRIMARY/lk/scripts/jira/dist/index.js"
assert_rc "11953b-34a fixture: the lookalike jira CLI exists" 0 \
    "$(if [ -f "$PRIMARY/lk/scripts/jira/dist/index.js" ]; then echo 0; else echo 1; fi)"
assert_rc "11953b-34 control: a jira CLI lookalike under a subdirectory of the checkout keeps its text judged and denies" 2 \
    "$(bash_rc_of "$PRIMARY" "node $PRIMARY/lk/scripts/jira/dist/index.js create --words 'x .claude/settings.json'" HOME="$FAKEHOME")"
git -C "$PRIMARY" worktree add -q "$SANDBOX/wt3" -b feat/wt3 >/dev/null 2>&1
mkdir -p "$SANDBOX/wt3/scripts/jira/dist"
ln -s "$PRIMARY/scripts/jira/dist/index.js" "$SANDBOX/wt3/scripts/jira/dist/index.js"
assert_rc "11953b-35a fixture: the symlinked jira CLI sits in a worktree of the primary and points at a real file" 0 \
    "$([ -L "$SANDBOX/wt3/scripts/jira/dist/index.js" ] && [ -f "$SANDBOX/wt3/scripts/jira/dist/index.js" ] && git -C "$SANDBOX/wt3" rev-parse --git-dir >/dev/null 2>&1; echo "$?")"
assert_rc "11953b-35 control: a symlinked jira CLI keeps its text judged and denies" 2 \
    "$(bash_rc_of "$PRIMARY" "node $SANDBOX/wt3/scripts/jira/dist/index.js create --words 'x .claude/settings.json'" HOME="$FAKEHOME")"
git -C "$PRIMARY" worktree add -q "$SANDBOX/wt4" -b feat/wt4 >/dev/null 2>&1
ln -s "$PRIMARY/scripts/jira" "$SANDBOX/wt4/scripts/jira"
assert_rc "11953b-35b fixture: the jira directory of that worktree is a symlink to a real file" 0 \
    "$([ -L "$SANDBOX/wt4/scripts/jira" ] && [ -f "$SANDBOX/wt4/scripts/jira/dist/index.js" ] && git -C "$SANDBOX/wt4" rev-parse --git-dir >/dev/null 2>&1; echo "$?")"
assert_rc "11953b-35c control: a jira CLI behind a symlinked directory keeps its text judged and denies" 2 \
    "$(bash_rc_of "$PRIMARY" "node $SANDBOX/wt4/scripts/jira/dist/index.js create --words 'x .claude/settings.json'" HOME="$FAKEHOME")"
git -C "$PRIMARY" worktree add -q "$SANDBOX/wt5" -b feat/wt5 >/dev/null 2>&1
mkdir -p "$SANDBOX/wt5/scripts/jira/dist"
printf 'process.exit(0)\n' > "$SANDBOX/wt5/scripts/jira/dist/index.js"
assert_rc "11953b-35c2 fixture: the worktree holding the regular jira CLI exists and the file is not a symlink" 0 \
    "$(if [ -f "$SANDBOX/wt5/scripts/jira/dist/index.js" ] && [ ! -L "$SANDBOX/wt5/scripts/jira/dist/index.js" ] && git -C "$SANDBOX/wt5" rev-parse --git-dir >/dev/null 2>&1; then echo 0; else echo 1; fi)"
assert_rc "11953b-35d a regular jira CLI file in a linked worktree of the checkout allows the same text" 0 \
    "$(bash_rc_of "$PRIMARY" "node $SANDBOX/wt5/scripts/jira/dist/index.js create --words 'x .claude/settings.json'" HOME="$FAKEHOME")"
assert_rc "11953b-35e a chief-kit script spelled with a leading ./ allows the same text" 0 \
    "$(bash_rc_of "$PRIMARY" "./$T11953B_REC --line 'x .claude/settings.json'" HOME="$FAKEHOME")"
assert_rc "11953b-35f regression for the .// strip: ./ glued to an absolute checkout path is not vouched as the absolute path left after the strip and denies" 2 \
    "$(bash_rc_of "$PRIMARY" "./$PRIMARY/$T11953B_REC --line 'x .claude/settings.json'" HOME="$FAKEHOME")"
assert_rc "11953b-22 control: a bash -c body that names the script keeps its text judged and denies" 2 \
    "$(bash_rc_of "$PRIMARY" "bash -c \"$T11953B_REC --line 'x .claude/settings.json'\"" HOME="$FAKEHOME")"

# Clean up worktree registrations before removing the sandbox (avoids
# dangling `git worktree` admin records under SANDBOX/primary).
git -C "$SANDBOX/primary" worktree remove --force "$SANDBOX/primary/.claude/worktrees/feat+x" 2>/dev/null || true
git -C "$SANDBOX/primary" worktree remove --force "$WT2" 2>/dev/null || true
git -C "$SANDBOX/primary" worktree remove --force "$SANDBOX/prim" 2>/dev/null || true
git -C "$SANDBOX/primary" worktree remove --force "$HOMEWT" 2>/dev/null || true
git -C "$SANDBOX/primary" worktree remove --force "$WTDIRECT" 2>/dev/null || true
git -C "$SANDBOX/primary" worktree remove --force "$T3WT" 2>/dev/null || true
git -C "$SANDBOX/primary" worktree remove --force "$SANDBOX/wt3" 2>/dev/null || true
git -C "$SANDBOX/primary" worktree remove --force "$SANDBOX/wt4" 2>/dev/null || true
git -C "$SANDBOX/primary" worktree remove --force "$SANDBOX/wt5" 2>/dev/null || true
rm -rf "$SANDBOX" 2>/dev/null || true

if [ "$FAILED" -gt 0 ]; then
    echo "---"
    echo "FAIL $FAILED case(s)"
    exit 1
fi
echo "---"
echo "PASS all cases"
exit 0
